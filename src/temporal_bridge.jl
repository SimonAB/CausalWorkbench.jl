# SPDX-License-Identifier: MIT

function _parse_onset(onset_raw)
    onset = if onset_raw isa Integer && !(onset_raw isa Bool)
        (typemin(Int) <= onset_raw <= typemax(Int)) || throw(ArgumentError(
            "Invalid onset_time $(repr(onset_raw)); integer out of Int range.",
        ))
        Int(onset_raw)
    elseif onset_raw isa AbstractString
        parsed = tryparse(Int, strip(onset_raw))
        parsed === nothing && throw(ArgumentError(
            "Invalid onset_time $(repr(onset_raw)); expected a non-negative integer.",
        ))
        parsed
    else
        throw(ArgumentError(
            "Invalid onset_time $(repr(onset_raw)); expected a non-negative integer.",
        ))
    end
    onset >= 0 || throw(ArgumentError(
        "Invalid onset_time $(repr(onset_raw)); expected a non-negative integer.",
    ))
    return onset
end

"""
    _parse_support(meta::AbstractDict) -> TemporalSupport

Parse orthogonal `temporal_support` (and optional `onset_time`) from node
metadata without inventing multiplicity from ontology or glyph shape.
"""
function _parse_support(meta::AbstractDict)
    raw = get(meta, :temporal_support, :pointwise)
    raw isa CausalDynamics.TemporalSupport && return raw
    sym = if raw isa Symbol
        raw
    elseif raw isa AbstractString
        Symbol(lowercase(strip(raw)))
    else
        throw(ArgumentError(
            "Unsupported temporal_support $(repr(raw)); expected :pointwise, :global, or :from_onset.",
        ))
    end
    if sym === :pointwise
        return CausalDynamics.PointwiseSupport()
    elseif sym === :global
        return CausalDynamics.GlobalSupport()
    elseif sym === :from_onset
        onset = _parse_onset(get(meta, :onset_time, 0))
        return CausalDynamics.FromOnsetSupport(onset)
    end
    throw(ArgumentError(
        "Unsupported temporal_support $(repr(raw)); expected :pointwise, :global, or :from_onset.",
    ))
end

function _parse_value_rep(meta::AbstractDict)
    raw = get(meta, :value_representation, :unspecified)
    raw isa Symbol && return raw
    raw isa AbstractString || throw(ArgumentError(
        "Unsupported value_representation $(repr(raw)); expected a Symbol or String.",
    ))
    s = strip(raw)
    return isempty(s) ? :unspecified : Symbol(lowercase(s))
end

function _parse_referent(meta::AbstractDict)
    raw = get(meta, :referent_id, nothing)
    raw === nothing && return nothing
    raw isa CausalDynamics.ReferentSpec && return raw
    if raw isa Symbol
        s = strip(string(raw))
        return isempty(s) ? nothing : CausalDynamics.ReferentSpec(Symbol(s))
    elseif raw isa AbstractString
        s = strip(raw)
        return isempty(s) ? nothing : CausalDynamics.ReferentSpec(Symbol(s))
    end
    throw(ArgumentError(
        "Invalid referent_id $(repr(raw)); expected a Symbol, String, or nothing.",
    ))
end

"""
    to_temporal_spec(state::DAGState) -> TemporalDAGSpec

Convert a `DAGMakie.DAGState` (using node `metadata` for orthogonal
`temporal_support`, `value_representation`, and `referent_id`, and directed
edge `lag`s) into a `CausalDynamics.TemporalDAGSpec`.
"""
function to_temporal_spec(state::DAGState)
    nodes = CausalDynamics.TemporalNodeSpec[]
    for id in state.semantics.order
        node = state.semantics.nodes[id]
        support = _parse_support(node.metadata)
        vrep = _parse_value_rep(node.metadata)
        referent = _parse_referent(node.metadata)
        push!(nodes, CausalDynamics.TemporalNodeSpec(
            Symbol(id.value);
            temporal_support = support,
            value_representation = vrep,
            referent = referent,
        ))
    end
    edges = CausalDynamics.LaggedEdge[]
    for edge in state.semantics.edges
        edge.edge_type === Directed || continue
        lag = something(edge.lag, 0)
        push!(edges, CausalDynamics.LaggedEdge(
            Symbol(edge.src.value), Symbol(edge.dst.value), lag,
        ))
    end
    return CausalDynamics.TemporalDAGSpec(; nodes, edges)
end

"""
    from_temporal_spec(spec::TemporalDAGSpec) -> DAGState

Convert a `CausalDynamics.TemporalDAGSpec` into a `DAGMakie.DAGState`
(`graph_kind = :digraph`) with orthogonal temporal metadata preserved and a
clean default layout.
"""
function from_temporal_spec(spec::CausalDynamics.TemporalDAGSpec)
    state = DAGState(; graph_kind = :digraph)
    n = length(spec.nodes)
    for (i, nd) in enumerate(spec.nodes)
        meta = Dict{Symbol, Any}(:value_representation => nd.value_representation)
        if nd.temporal_support isa CausalDynamics.PointwiseSupport
            meta[:temporal_support] = :pointwise
        elseif nd.temporal_support isa CausalDynamics.GlobalSupport
            meta[:temporal_support] = :global
        elseif nd.temporal_support isa CausalDynamics.FromOnsetSupport
            meta[:temporal_support] = :from_onset
            meta[:onset_time] = nd.onset_time
        else
            meta[:temporal_support] = nd.temporal_support
        end
        nd.referent !== nothing && (meta[:referent_id] = nd.referent.id)
        x = Float64((i - 1) * 2.0)
        y = Float64(isodd(i) ? 2.5 : 1.5)
        apply_command!(state, AddNode(NodeID(string(nd.name)), string(nd.name); position = (x, y), metadata = meta))
    end
    for e in spec.edges
        edge_lag = e.lag == 0 ? nothing : e.lag
        apply_command!(state, AddEdge(NodeID(string(e.parent)), NodeID(string(e.child)); lag = edge_lag))
    end
    empty!(state.history.undo)
    empty!(state.history.redo)
    return state
end

function _unmeasured_prebaseline(unrolling::CausalDynamics.TemporalUnrolling)
    raw = hasproperty(unrolling, :unmeasured_prebaseline) ? unrolling.unmeasured_prebaseline : Tuple{Symbol, Int}[]
    return Tuple{Symbol, Int}[(Symbol(v), Int(t)) for (v, t) in raw]
end

function _unmeasured_prebaseline(state::DAGState)
    entries = Set{Tuple{Symbol, Int}}()
    for nd in values(state.semantics.nodes)
        raw = get(nd.metadata, :unmeasured_prebaseline, nothing)
        raw === nothing && continue
        if raw isa AbstractVector
            for item in raw
                if (item isa Tuple || item isa AbstractVector) && length(item) == 2
                    push!(entries, (Symbol(item[1]), Int(item[2])))
                end
            end
        end
    end
    return sort!(collect(entries); by = x -> (x[2], String(x[1])))
end

function _unrolling_horizon(state::DAGState)
    for nd in values(state.semantics.nodes)
        h = get(nd.metadata, :unrolling_horizon, nothing)
        h isa Integer && !(h isa Bool) && return Int(h)
    end
    return nothing
end

function _extract_unrolled_query(state::DAGState)
    function _spec_of(id::NodeID)
        nd = get(state.semantics.nodes, id, nothing)
        nd === nothing && return nothing
        var = get(nd.metadata, :temporal_variable, nothing)
        var === nothing && return nothing
        t = get(nd.metadata, :temporal_time, nothing)
        return t === nothing ? Symbol(var) : (Symbol(var), Int(t))
    end
    exp = isempty(state.query.exposure) ? nothing : _spec_of(first(state.query.exposure))
    out = isempty(state.query.outcome) ? nothing : _spec_of(first(state.query.outcome))
    lat = Any[s for s in (_spec_of(id) for id in state.query.latent) if s !== nothing]
    cond = Any[s for s in (_spec_of(id) for id in state.query.conditioning) if s !== nothing]
    return (; exposure = exp, outcome = out, latent = lat, conditioning = cond)
end

function _rebuild_unrolled_state(
    horizon_builder::Function,
    h::Int,
    current_state::DAGState;
    initial_query = nothing,
)
    u_new = horizon_builder(h)
    u_new isa CausalDynamics.TemporalUnrolling || throw(ArgumentError(
        "horizon_builder($h) must return a CausalDynamics.TemporalUnrolling, got $(typeof(u_new)).",
    ))
    q = _extract_unrolled_query(current_state)
    exp_spec = q.exposure !== nothing ? q.exposure : (initial_query === nothing ? nothing : initial_query.exposure)
    out_spec = q.outcome !== nothing ? q.outcome : (initial_query === nothing ? nothing : initial_query.outcome)
    lat_specs = !isempty(q.latent) ? q.latent : (initial_query === nothing ? Any[] : initial_query.latent)
    cond_specs = !isempty(q.conditioning) ? q.conditioning : (initial_query === nothing ? Any[] : initial_query.conditioning)

    _in_unrolling(v::Tuple{Symbol, Union{Nothing, Int}}) = haskey(u_new.node_index, v)
    _in_unrolling(v::Symbol) = haskey(u_new.node_index, (v, nothing))
    _in_unrolling(::Nothing) = false

    return from_temporal_unrolling(
        u_new;
        exposure = _in_unrolling(exp_spec) ? exp_spec : nothing,
        outcome = _in_unrolling(out_spec) ? out_spec : nothing,
        latent = Any[v for v in lat_specs if _in_unrolling(v)],
        conditioning = Any[v for v in cond_specs if _in_unrolling(v)],
    )
end

"""
    from_temporal_unrolling(unrolling::CausalDynamics.TemporalUnrolling;
        exposure=nothing, outcome=nothing, latent=Symbol[], conditioning=Symbol[]) -> DAGState

Convert an exact pre-unrolled `CausalDynamics.TemporalUnrolling` into a static
`:dag` `DAGState`, preserving exact node/edge identity, single-node attributes,
baseline exceptions, `unmeasured_prebaseline` warnings (when available in
`CausalDynamics >= 0.8.0`), and query mappings without fabricating executable
mechanisms or re-unrolling from a stationary lag template.
"""
function from_temporal_unrolling(
    unrolling::CausalDynamics.TemporalUnrolling;
    exposure::Union{Nothing, Tuple{Symbol, Union{Nothing, Int}}, Symbol} = nothing,
    outcome::Union{Nothing, Tuple{Symbol, Union{Nothing, Int}}, Symbol} = nothing,
    latent::AbstractVector = Any[],
    conditioning::AbstractVector = Any[],
)
    state = DAGState(; graph_kind = :dag)
    spec_by_name = Dict(nd.name => nd for nd in unrolling.spec.nodes)
    var_order = Dict(nd.name => i for (i, nd) in enumerate(unrolling.spec.nodes))
    idx_to_id = Vector{NodeID}(undef, length(unrolling.index_node))
    prebaseline = _unmeasured_prebaseline(unrolling)

    latent_set = Set(latent)
    cond_set = Set(conditioning)
    lat_ids = NodeID[]
    cond_ids = NodeID[]

    for (idx, (var, t)) in enumerate(unrolling.index_node)
        label = CausalDynamics.temporal_node_label(unrolling, idx)
        nid = NodeID(label)
        idx_to_id[idx] = nid
        nd = get(spec_by_name, var, nothing)
        meta = Dict{Symbol, Any}(
            :pre_unrolled => true,
            :unrolling_horizon => unrolling.T,
            :temporal_variable => var,
            :temporal_time => t,
        )
        !isempty(prebaseline) && (meta[:unmeasured_prebaseline] = copy(prebaseline))
        if nd !== nothing
            meta[:value_representation] = nd.value_representation
            if nd.temporal_support isa CausalDynamics.PointwiseSupport
                meta[:temporal_support] = :pointwise
            elseif nd.temporal_support isa CausalDynamics.GlobalSupport
                meta[:temporal_support] = :global
            elseif nd.temporal_support isa CausalDynamics.FromOnsetSupport
                meta[:temporal_support] = :from_onset
                meta[:onset_time] = nd.onset_time
            else
                meta[:temporal_support] = nd.temporal_support
            end
            nd.referent !== nothing && (meta[:referent_id] = nd.referent.id)
        end
        col = t === nothing ? 0.0 : Float64(t)
        row = Float64(get(var_order, var, idx))
        apply_command!(state, AddNode(nid, label; position = (col * 2.5, row * 1.6), metadata = meta))
        if (var in latent_set) || ((var, t) in latent_set)
            push!(lat_ids, nid)
        end
        if (var in cond_set) || ((var, t) in cond_set)
            push!(cond_ids, nid)
        end
    end

    for e in Graphs.edges(unrolling.graph)
        apply_command!(state, AddEdge(idx_to_id[Graphs.src(e)], idx_to_id[Graphs.dst(e)]))
    end

    _resolve_unrolled_query(spec_val) = if spec_val === nothing
        nothing
    elseif spec_val isa Tuple{Symbol, Union{Nothing, Int}}
        haskey(unrolling.node_index, spec_val) ? idx_to_id[unrolling.node_index[spec_val]] :
            throw(ArgumentError("unrolled node $(spec_val) not found in TemporalUnrolling"))
    elseif spec_val isa Symbol
        haskey(unrolling.node_index, (spec_val, nothing)) ? idx_to_id[unrolling.node_index[(spec_val, nothing)]] :
            throw(ArgumentError("single node :$(spec_val) not found in TemporalUnrolling; pass (:$spec_val, t) for pointwise nodes"))
    end

    exp_id = _resolve_unrolled_query(exposure)
    out_id = _resolve_unrolled_query(outcome)
    if exp_id !== nothing || out_id !== nothing || !isempty(cond_ids) || !isempty(lat_ids)
        apply_command!(state, SetQuery(DAGQuery(
            exposure = exp_id === nothing ? NodeID[] : [exp_id],
            outcome = out_id === nothing ? NodeID[] : [out_id],
            conditioning = cond_ids,
            latent = lat_ids,
        )))
    end

    empty!(state.history.undo)
    empty!(state.history.redo)
    return state
end

function _format_unrolled_node(var::Symbol, t::Union{Nothing, Int}, label_map::AbstractDict{Symbol, String})
    base = get(label_map, var, string(var))
    return t === nothing ? base : string(base, "[", t, "]")
end

function _evaluate_unrolled_estimand(
    unrolling::CausalDynamics.TemporalUnrolling,
    x_idx::Int,
    y_idx::Int;
    estimand::Symbol = :total,
    conditioning::AbstractVector{Symbol} = Symbol[],
    latent::AbstractVector{Symbol} = Symbol[],
    intervention_preview::AbstractVector{Symbol} = Symbol[],
    label_map::AbstractDict{Symbol, String} = Dict{Symbol, String}(),
    max_path_nodes::Int = 40,
    max_path_edges::Int = max(160, 4 * max_path_nodes),
)
    u_state = DAGState(; graph_kind = :dag)
    idx_to_label = Dict{String, String}()
    cond_ids = NodeID[]
    lat_ids = NodeID[]
    prev_ids = NodeID[]
    cond_set = Set(conditioning)
    lat_set = Set(latent)
    prev_set = Set(intervention_preview)

    for (idx, (var, t)) in enumerate(unrolling.index_node)
        uid = NodeID("u_$idx")
        lbl = _format_unrolled_node(var, t, label_map)
        idx_to_label[uid.value] = lbl
        apply_command!(u_state, AddNode(uid, lbl))
        if idx != x_idx && idx != y_idx
            var in cond_set && push!(cond_ids, uid)
            var in lat_set && push!(lat_ids, uid)
        elseif var in lat_set
            push!(lat_ids, uid)
        end
        var in prev_set && push!(prev_ids, uid)
    end
    for e in Graphs.edges(unrolling.graph)
        apply_command!(u_state, AddEdge(NodeID("u_$(Graphs.src(e))"), NodeID("u_$(Graphs.dst(e))")))
    end
    apply_command!(u_state, SetQuery(DAGQuery(
        exposure = [NodeID("u_$x_idx")],
        outcome = [NodeID("u_$y_idx")],
        conditioning = cond_ids,
        latent = lat_ids,
        intervention_preview = prev_ids,
        estimand = estimand,
    )))

    qres = DAGMakie.evaluate_query(u_state; max_path_nodes, max_path_edges)
    parse_idx(id::NodeID) = parse(Int, SubString(id.value, 3))
    to_pairs(edges) = [(parse_idx(s), parse_idx(d)) for (s, d, _) in edges]
    return (;
        estimand = string(estimand),
        estimand_status = string(qres.status),
        estimand_strategy = string(qres.strategy),
        adjustment_sets = [[get(idx_to_label, id.value, id.value) for id in aset] for aset in qres.adjustment_sets],
        mediators = [get(idx_to_label, id.value, id.value) for id in qres.mediators],
        estimand_diagnostics = collect(String, qres.diagnostics),
        causal_edges = to_pairs(qres.causal_edges),
        biasing_edges = to_pairs(qres.biasing_edges),
        blocked_edges = to_pairs(qres.blocked_edges),
        open_edges = to_pairs(qres.open_edges),
    )
end

"""
    diagnose_longitudinal_query(unrolling, exposure_var, t_exp, outcome_var, t_out;
        estimand = :total, conditioning = Symbol[], latent = Symbol[],
        intervention_preview = Symbol[], label_map = Dict{Symbol, String}())

Evaluate longitudinal identification on a `CausalDynamics.TemporalUnrolling`
for `exposure_var[t_exp] → outcome_var[t_out]` under `estimand` (`:total`,
`:direct`, or `:indirect`), explicitly detecting time-varying confounders
affected by prior exposure (treatment–confounder feedback) and computing
time-indexed adjustment sets, mediators, and causal/biasing/blocked paths on
the unrolled acyclic DAG.
"""
function diagnose_longitudinal_query(
    unrolling::CausalDynamics.TemporalUnrolling,
    exposure_var::Symbol,
    t_exp::Int,
    outcome_var::Symbol,
    t_out::Int;
    estimand::Symbol = :total,
    conditioning::AbstractVector{Symbol} = Symbol[],
    latent::AbstractVector{Symbol} = Symbol[],
    intervention_preview::AbstractVector{Symbol} = Symbol[],
    label_map::AbstractDict{Symbol, String} = Dict{Symbol, String}(),
    max_path_nodes::Int = 40,
    max_path_edges::Int = max(160, 4 * max_path_nodes),
)
    g = unrolling.graph
    diagnostics = String[]
    feedback_nodes = Tuple{Symbol, Int}[]

    # Detect time-varying confounders L[t] affected by earlier A[t1] (t1 < t)
    # that simultaneously confound a later A[t2] (t <= t2 <= t_out) and Y[t_out].
    x_idx = CausalDynamics.temporal_node(unrolling, exposure_var, t_exp)
    y_idx = CausalDynamics.temporal_node(unrolling, outcome_var, t_out)
    a_indices = [
        (t, CausalDynamics.temporal_node(unrolling, exposure_var, t))
        for t in 0:t_out
        if haskey(unrolling.node_index, (exposure_var, t))
    ]
    for (idx, (var, t)) in enumerate(unrolling.index_node)
        (var === exposure_var || var === outcome_var || t === nothing) && continue
        t <= t_out || continue
        affected_by_prior_a = any(a_t < t && Graphs.has_path(g, a_i, idx) for (a_t, a_i) in a_indices)
        affects_later_a = any(a_t >= t && Graphs.has_path(g, idx, a_i) for (a_t, a_i) in a_indices)
        affects_y = Graphs.has_path(g, idx, y_idx)
        if affected_by_prior_a && affects_later_a && affects_y
            push!(feedback_nodes, (var, t))
        end
    end

    if !isempty(feedback_nodes)
        labels = [string(v, "[", t, "]") for (v, t) in feedback_nodes]
        push!(diagnostics,
            "Treatment–confounder feedback detected via " * join(labels, ", ") *
            ": naive static backdoor adjustment is biased for joint regimes; use sequential g-methods (g-formula / LMTP / MSM).",
        )
    end

    unrestricted_point_adj = CausalDynamics.temporal_backdoor_adjustment_nodes(
        unrolling, exposure_var, t_exp, outcome_var, t_out,
    )
    latent_set = Set(latent)
    point_name((v, t)) = t === nothing ? string(v) : string(v, "[", t, "]")
    is_latent_node(node) = first(node) in latent_set || Symbol(point_name(node)) in latent_set
    unrestricted_point_labels = unrestricted_point_adj === nothing ? String[] :
        sort!(point_name.(collect(unrestricted_point_adj)))
    point_adj = unrestricted_point_adj
    if point_adj !== nothing && any(is_latent_node, point_adj)
        # With no selection nodes this is the ordinary backdoor search.
        # An eligible measured separator can lie beyond the latent parent.
        names = Dict(i => Symbol(point_name(node)) for (i, node) in enumerate(unrolling.index_node))
        forbidden = Symbol[names[i] for (i, node) in enumerate(unrolling.index_node) if is_latent_node(node)]
        point_adj = CausalDynamics.find_selection_adjustment(
            g, names, names[x_idx], names[y_idx], Symbol[]; forbidden,
        )
        point_labels = point_adj === nothing ? String[] : sort!(string.(point_adj))
    else
        point_labels = copy(unrestricted_point_labels)
    end
    if unrestricted_point_adj !== nothing && point_adj === nothing
        push!(diagnostics,
            "The unrestricted temporal backdoor set uses declared latent node(s); no measured-data backdoor set was certified.",
        )
    end

    eq = _evaluate_unrolled_estimand(
        unrolling, x_idx, y_idx;
        estimand, conditioning, latent, intervention_preview, label_map,
        max_path_nodes, max_path_edges,
    )

    return (;
        exposure = (exposure_var, t_exp),
        outcome = (outcome_var, t_out),
        has_treatment_confounder_feedback = !isempty(feedback_nodes),
        feedback_nodes,
        point_adjustment = point_labels,
        point_identifiable = point_adj !== nothing,
        unrestricted_point_adjustment = unrestricted_point_labels,
        unrestricted_point_identifiable = unrestricted_point_adj !== nothing,
        strategy = isempty(feedback_nodes) ?
            (point_adj !== nothing ? :temporal_backdoor : :not_identified) :
            :sequential_g_methods,
        diagnostics,
        estimand = eq.estimand,
        estimand_status = eq.estimand_status,
        estimand_strategy = eq.estimand_strategy,
        adjustment_sets = eq.adjustment_sets,
        mediators = eq.mediators,
        estimand_diagnostics = eq.estimand_diagnostics,
        causal_edges = eq.causal_edges,
        biasing_edges = eq.biasing_edges,
        blocked_edges = eq.blocked_edges,
        open_edges = eq.open_edges,
    )
end

"""
    diagnose_longitudinal_query(unrolling, query::CausalDynamics.TemporalEffectQuery; kwargs...)

Evaluate longitudinal identification for a `CausalDynamics.TemporalEffectQuery`
by forwarding to `diagnose_longitudinal_query(unrolling, query.treatment,
query.t_treat, query.outcome, query.t_outcome; kwargs...)`.
"""
function diagnose_longitudinal_query(
    unrolling::CausalDynamics.TemporalUnrolling,
    query::CausalDynamics.TemporalEffectQuery;
    kwargs...,
)
    treat = query.treatment isa AbstractString ? Symbol(query.treatment) : query.treatment
    out = query.outcome isa AbstractString ? Symbol(query.outcome) : query.outcome
    return diagnose_longitudinal_query(
        unrolling,
        treat,
        query.t_treat,
        out,
        query.t_outcome;
        kwargs...,
    )
end

"""
    unroll_state(state::DAGState, T::Int)

Unroll `state` over `t = 0:T` via `CausalDynamics.unroll_temporal_dag` and
return `(; spec, unrolling, nodes, edges, longitudinal)`. Each unrolled node
carries deterministic time-indexed coordinates (`column = t`, `row = variable`)
and `value_representation` (`:interval_summary` renders as a rounded rectangle).
"""
function unroll_state(state::DAGState, T::Int)
    0 <= T <= 20 || throw(ArgumentError("Horizon T must lie in 0:20, got $T."))
    spec = to_temporal_spec(state)
    unrolling = CausalDynamics.unroll_temporal_dag(spec, T)

    var_row = Dict(node.name => idx for (idx, node) in enumerate(spec.nodes))
    n_vars = length(spec.nodes)
    label_map = Dict(Symbol(id.value) => state.semantics.nodes[id].label for id in state.semantics.order)
    spec_map = Dict(node.name => node for node in spec.nodes)

    nodes = NamedTuple[]
    for (idx, (var, t)) in enumerate(unrolling.index_node)
        nd = spec_map[var]
        row = var_row[var]
        x = t === nothing ? Float64(nd.onset_time) : Float64(t)
        y = Float64(n_vars - row)
        base_label = get(label_map, var, string(var))
        display_label = t === nothing ? base_label : string(base_label, "[", t, "]")
        push!(nodes, (;
            index = idx,
            variable = string(var),
            time = t,
            label = display_label,
            x,
            y,
            value_representation = string(nd.value_representation),
            glyph = nd.value_representation === :interval_summary ? "rounded_rect" : "circle",
            is_single_node = CausalDynamics.is_single_node(nd),
        ))
    end

    edges = NamedTuple[]
    for e in Graphs.edges(unrolling.graph)
        s, d = Graphs.src(e), Graphs.dst(e)
        push!(edges, (;
            src = s,
            dst = d,
            role = string(CausalDynamics.temporal_edge_role(unrolling, s, d)),
        ))
    end

    diagnostics = String[]
    if any(e -> e.edge_type === Bidirected, state.semantics.edges)
        push!(diagnostics, "Bidirected edges are omitted from the directed temporal unrolling; represent unmeasured confounders as explicit latent nodes to inspect longitudinal confounding.")
    end

    longitudinal = nothing
    if length(state.query.exposure) == 1 && length(state.query.outcome) == 1
        exp_var = Symbol(only(state.query.exposure).value)
        out_var = Symbol(only(state.query.outcome).value)
        exp_spec = spec_map[exp_var]
        out_spec = spec_map[out_var]
        t_exp = exp_spec.onset_time
        t_out = T
        if t_exp <= T && out_spec.onset_time <= t_out
            cond_syms = [Symbol(id.value) for id in state.query.conditioning]
            lat_syms = Symbol[Symbol(id.value) for id in state.query.latent]
            for (nid, nd) in state.semantics.nodes
                nd.node_type === Latent && push!(lat_syms, Symbol(nid.value))
            end
            prev_syms = [Symbol(id.value) for id in state.query.intervention_preview]
            longitudinal = diagnose_longitudinal_query(
                unrolling, exp_var, t_exp, out_var, t_out;
                estimand = state.query.estimand,
                conditioning = cond_syms,
                latent = unique(lat_syms),
                intervention_preview = prev_syms,
                label_map = label_map,
            )
            append!(diagnostics, longitudinal.diagnostics)
        end
    end

    return (; spec, unrolling, nodes, edges, longitudinal, diagnostics)
end

function _format_support_expr(support::CausalDynamics.TemporalSupport)
    support isa CausalDynamics.PointwiseSupport && return "PointwiseSupport()"
    support isa CausalDynamics.GlobalSupport && return "GlobalSupport()"
    support isa CausalDynamics.FromOnsetSupport && return "FromOnsetSupport($(support.onset))"
    support isa CausalDynamics.PointSupport && return "PointSupport($(support.time))"
    support isa CausalDynamics.IntervalSupport &&
        return "IntervalSupport($(repr(support.start)), $(repr(support.stop)))"
    throw(ArgumentError("Unsupported TemporalSupport $(typeof(support)) in code export."))
end

DAGMakie._julia_literal(support::CausalDynamics.TemporalSupport) =
    "CausalDynamics." * _format_support_expr(support)

"""
    to_temporal_julia_code(state::DAGState, T::Int) -> String

Emit runnable Julia code reconstructing the `CausalDynamics.TemporalDAGSpec`,
unrolling it over `0:T`, and plotting it with `DAGMakie.dagplot_temporal`.
"""
function to_temporal_julia_code(state::DAGState, T::Int)
    0 <= T <= 20 || throw(ArgumentError("Horizon T must lie in 0:20, got $T."))
    spec = to_temporal_spec(state)
    io = IOBuffer()
    println(io, "using CausalDynamics, DAGMakie, CairoMakie")
    println(io)
    println(io, "spec = TemporalDAGSpec(")
    println(io, "    nodes = TemporalNodeSpec[")
    for nd in spec.nodes
        sup = _format_support_expr(nd.temporal_support)
        parts = ["temporal_support = $sup"]
        nd.value_representation !== :unspecified &&
            push!(parts, "value_representation = $(repr(nd.value_representation))")
        nd.referent !== nothing &&
            push!(parts, "referent = ReferentSpec($(repr(nd.referent.id)))")
        println(io, "        TemporalNodeSpec(", repr(nd.name), "; ", join(parts, ", "), "),")
    end
    println(io, "    ],")
    println(io, "    edges = LaggedEdge[")
    for e in spec.edges
        println(io, "        LaggedEdge(", repr(e.parent), ", ", repr(e.child), ", ", e.lag, "),")
    end
    println(io, "    ],")
    println(io, ")")
    println(io, "unrolling = unroll_temporal_dag(spec, ", T, ")")
    println(io, "fig, ax, p = dagplot_temporal(unrolling)")
    return String(take!(io))
end
