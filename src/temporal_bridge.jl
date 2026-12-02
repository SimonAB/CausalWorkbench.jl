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
        apply_command!(state, AddEdge(NodeID(string(e.parent)), NodeID(string(e.child)); lag = e.lag))
    end
    empty!(state.history.undo)
    empty!(state.history.redo)
    return state
end

"""
    diagnose_longitudinal_query(unrolling, exposure_var, t_exp, outcome_var, t_out)

Evaluate longitudinal identification on a `CausalDynamics.TemporalUnrolling`
for `exposure_var[t_exp] → outcome_var[t_out]`, explicitly detecting
time-varying confounders affected by prior exposure (treatment–confounder
feedback).
"""
function diagnose_longitudinal_query(
    unrolling::CausalDynamics.TemporalUnrolling,
    exposure_var::Symbol,
    t_exp::Int,
    outcome_var::Symbol,
    t_out::Int,
)
    g = unrolling.graph
    diagnostics = String[]
    feedback_nodes = Tuple{Symbol, Int}[]

    # Detect time-varying confounders L[t] affected by earlier A[t1] (t1 < t)
    # that simultaneously confound a later A[t2] (t <= t2 <= t_out) and Y[t_out].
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

    point_adj = CausalDynamics.temporal_backdoor_adjustment_nodes(
        unrolling, exposure_var, t_exp, outcome_var, t_out,
    )
    point_labels = point_adj === nothing ? String[] :
        [t === nothing ? string(v) : string(v, "[", t, "]") for (v, t) in point_adj]

    return (;
        exposure = (exposure_var, t_exp),
        outcome = (outcome_var, t_out),
        has_treatment_confounder_feedback = !isempty(feedback_nodes),
        feedback_nodes,
        point_adjustment = point_labels,
        point_identifiable = point_adj !== nothing,
        strategy = isempty(feedback_nodes) ?
            (point_adj !== nothing ? :temporal_backdoor : :not_identified) :
            :sequential_g_methods,
        diagnostics,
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
            longitudinal = diagnose_longitudinal_query(unrolling, exp_var, t_exp, out_var, t_out)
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
