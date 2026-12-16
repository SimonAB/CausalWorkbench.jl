# SPDX-License-Identifier: MIT

# Abramowitz & Stegun (7.1.26) approximation to erfc(|x|), max error < 1.5e-7.
function _normal_two_sided_p(z::Float64)
    isnan(z) && return NaN
    isinf(z) && return 0.0
    x = abs(z) / sqrt(2.0)
    t = 1.0 / (1.0 + 0.3275911 * x)
    poly = t * (0.254829592 + t * (-0.284496736 + t * (1.421413741 + t * (-1.453152027 + t * 1.061405429))))
    return clamp(poly * exp(-x * x), 0.0, 1.0)
end

function _bh_adjust(pvals::Vector{Float64})
    m = length(pvals)
    m == 0 && return Float64[]
    order = sortperm(pvals)
    q = Vector{Float64}(undef, m)
    running = 1.0
    for rank in m:-1:1
        idx = order[rank]
        p = pvals[idx]
        if isnan(p)
            q[idx] = NaN
        else
            val = min(running, p * m / rank)
            running = val
            q[idx] = clamp(val, 0.0, 1.0)
        end
    end
    return q
end

function _graph_columns(state, df, column_map)
    col_names = Set(Symbol.(DataFrames.names(df)))

    explicit = Dict{NodeID, Symbol}()
    for (k, v) in column_map
        nid = k isa NodeID ? k : NodeID(string(k))
        explicit[nid] = Symbol(v)
    end

    latent = Set(state.query.latent)
    for nd in values(state.semantics.nodes)
        nd.node_type === Latent && push!(latent, nd.id)
    end

    mapped = Dict{NodeID, Symbol}()
    unmapped = NodeID[]
    for id in state.semantics.order
        id in latent && continue
        nd = state.semantics.nodes[id]
        col = if haskey(explicit, id)
            c = explicit[id]
            c in col_names || throw(ArgumentError("Mapped column :$c for node $(id.value) not found in DataFrame."))
            c
        elseif Symbol(id.value) in col_names
            Symbol(id.value)
        elseif Symbol(nd.label) in col_names
            Symbol(nd.label)
        else
            nothing
        end

        if col === nothing
            push!(unmapped, id)
            continue
        end

        mapped[id] = col
    end
    return (; mapped, unmapped)
end

"""
    bind_data_columns(state::DAGState, df::DataFrame; column_map=Dict{NodeID,Symbol}())

Bind observed `NodeID`s in `state` to numeric columns in `df`. Refuses silent
`Missing` → `Float64` coercion, boolean columns, and non-finite values.
"""
function bind_data_columns(
    state::DAGState,
    df::DataFrames.DataFrame;
    column_map::AbstractDict = Dict{NodeID, Symbol}(),
)
    n = DataFrames.nrow(df)
    n >= 4 || throw(ArgumentError("Dataset must contain at least 4 rows, got $n."))
    (; mapped, unmapped) = _graph_columns(state, df, column_map)
    cols_vec = Vector{Vector{Float64}}()
    mapped_ids = NodeID[]

    for id in state.semantics.order
        haskey(mapped, id) || continue
        col = mapped[id]
        raw = df[!, col]
        if any(ismissing, raw)
            throw(ArgumentError(
                "Column :$col contains missing values; apply an explicit missingness policy " *
                "(e.g. CausalTargeted.handle_missing_data) before falsification or estimation — " *
                "silent Missing → Float64 coercion is forbidden.",
            ))
        end
        if !all(x -> x isa Real && !(x isa Bool) && isfinite(Float64(x)), raw)
            throw(ArgumentError("Column :$col must contain finite numeric (non-Bool) values."))
        end
        push!(mapped_ids, id)
        push!(cols_vec, Float64[Float64(x) for x in raw])
    end

    mat = isempty(cols_vec) ? zeros(Float64, n, 0) : reduce(hcat, cols_vec)
    return (; mapped, unmapped, ids = mapped_ids, matrix = mat, n)
end

"""
    implied_independences(state::DAGState) -> Vector{NamedTuple}

Enumerate every testable d-separation implied by a `:dag` `state` among
observed nodes (finding an inclusion-minimal observed separating set for each
non-adjacent pair `(x, y)`).
"""
function implied_independences(state::DAGState)
    state.semantics.graph_kind === :dag ||
        throw(ArgumentError("Testable d-separation implications require a :dag state."))
    (; graph, id_to_idx) = derive_graph(state)
    ids = state.semantics.order
    latent = Set(id_to_idx[id] for id in state.query.latent)
    for nd in values(state.semantics.nodes)
        nd.node_type === Latent && push!(latent, id_to_idx[nd.id])
    end
    for edge in state.semantics.edges
        edge.edge_type === Bidirected || continue
        Graphs.add_vertex!(graph)
        u = Graphs.nv(graph)
        Graphs.add_edge!(graph, u, id_to_idx[edge.src])
        Graphs.add_edge!(graph, u, id_to_idx[edge.dst])
        push!(latent, u)
    end
    observed = sort!(collect(setdiff(Set(1:length(ids)), latent)))
    observed_set = Set(observed)
    label_of(idx) = state.semantics.nodes[ids[idx]].label

    results = NamedTuple[]
    for a_pos in 1:length(observed)-1
        x = observed[a_pos]
        for b_pos in a_pos+1:length(observed)
            y = observed[b_pos]
            if Graphs.has_edge(graph, x, y) || Graphs.has_edge(graph, y, x)
                continue
            end
            # Check if x and y share a direct latent bidirected common cause
            if any(u -> u in latent && Graphs.has_edge(graph, u, x) && Graphs.has_edge(graph, u, y),
                   Graphs.inneighbors(graph, x))
                continue
            end
            anc_xy = union(Set([x, y]), CausalDynamics.get_ancestors(graph, Set([x, y])))
            z_star = setdiff(intersect(anc_xy, observed_set), Set([x, y]))
            CausalDynamics.d_separated(graph, x, y, z_star) || continue

            # Greedily prune z_star to inclusion-minimal
            pruned = copy(z_star)
            for v in sort!(collect(z_star); rev = true)
                cand = setdiff(pruned, (v,))
                if CausalDynamics.d_separated(graph, x, y, cand)
                    delete!(pruned, v)
                end
            end
            z_sorted = sort!(collect(pruned))
            z_ids = NodeID[ids[v] for v in z_sorted]
            stmt = if isempty(z_sorted)
                "$(label_of(x)) ⊥ $(label_of(y))"
            else
                "$(label_of(x)) ⊥ $(label_of(y)) | {" * join([label_of(v) for v in z_sorted], ", ") * "}"
            end
            push!(results, (; x = ids[x], y = ids[y], conditioning = z_ids, statement = stmt))
        end
    end
    return results
end

function _partial_corr_test(x::AbstractVector{Float64}, y::AbstractVector{Float64}, Z::AbstractMatrix{Float64})
    n = length(x)
    k = size(Z, 2)
    dof = n - k - 3
    dof >= 1 || return (; r = NaN, z = NaN, p_value = NaN, dof)

    X_design = hcat(ones(Float64, n), Z)
    F = LinearAlgebra.qr(X_design)
    rx = x .- X_design * (F \ x)
    ry = y .- X_design * (F \ y)
    nx = LinearAlgebra.norm(rx)
    ny = LinearAlgebra.norm(ry)
    if nx <= 1e-12 || ny <= 1e-12
        return (; r = 0.0, z = 0.0, p_value = 1.0, dof)
    end
    r = clamp(LinearAlgebra.dot(rx, ry) / (nx * ny), -0.999999999, 0.999999999)
    z = 0.5 * log((1.0 + r) / (1.0 - r)) * sqrt(Float64(dof))
    p = _normal_two_sided_p(z)
    return (; r, z, p_value = p, dof)
end

"""
    test_implications(state::DAGState, df::DataFrame; column_map=Dict(), alpha=0.05)

Test every d-separation implied by `state` against `df` using partial
correlation Fisher-z tests with Benjamini–Hochberg FDR adjustment (`q_value`).
Refuses silent `Missing` coercion.
"""
function test_implications(
    state::DAGState,
    df::DataFrames.DataFrame;
    column_map::AbstractDict = Dict{NodeID, Symbol}(),
    alpha::Real = 0.05,
)
    alpha isa Bool && throw(ArgumentError("alpha must be numeric, not Bool."))
    α = Float64(alpha)
    (0.0 < α < 1.0) || throw(ArgumentError("alpha must lie in (0, 1), got $α."))

    bound = bind_data_columns(state, df; column_map)
    implications = implied_independences(state)
    col_pos = Dict(id => i for (i, id) in enumerate(bound.ids))

    raw_rows = NamedTuple[]
    skipped = String[]
    for imp in implications
        needed = vcat([imp.x, imp.y], imp.conditioning)
        if any(id -> !haskey(col_pos, id), needed)
            push!(skipped, imp.statement)
            continue
        end
        xv = view(bound.matrix, :, col_pos[imp.x])
        yv = view(bound.matrix, :, col_pos[imp.y])
        Zmat = isempty(imp.conditioning) ?
            zeros(Float64, bound.n, 0) :
            bound.matrix[:, [col_pos[z] for z in imp.conditioning]]
        res = _partial_corr_test(xv, yv, Zmat)
        push!(raw_rows, (;
            x = imp.x.value,
            y = imp.y.value,
            conditioning = [z.value for z in imp.conditioning],
            statement = imp.statement,
            partial_r = res.r,
            z_stat = res.z,
            p_value = res.p_value,
            dof = res.dof,
        ))
    end

    pvals = Float64[row.p_value for row in raw_rows]
    qvals = _bh_adjust(pvals)
    tests = [
        merge(row, (; q_value = qvals[i], violated = (!isnan(qvals[i]) && qvals[i] < α)))
        for (i, row) in enumerate(raw_rows)
    ]
    n_violated = count(t -> t.violated, tests)
    return (;
        n = bound.n,
        alpha = α,
        mapped = Dict(id.value => string(col) for (id, col) in bound.mapped),
        unmapped = [id.value for id in bound.unmapped],
        tests,
        skipped,
        n_tested = length(tests),
        n_violated,
        falsified = n_violated > 0,
    )
end
