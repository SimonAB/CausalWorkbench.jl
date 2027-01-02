# SPDX-License-Identifier: MIT

const CDCS_DAG_BEGIN = "# === BEGIN CDCS DAG ==="
const CDCS_DAG_END = "# === END CDCS DAG ==="

function _slugify_script_part(s::Union{Nothing, AbstractString})
    s === nothing && return ""
    cleaned = lowercase(strip(String(s)))
    cleaned = replace(cleaned, r"\.jl$" => "")
    cleaned = replace(cleaned, r"[^a-z0-9]+" => "_")
    return String(strip(cleaned, '_'))
end

"""
    dag_script_filename(; project=nothing, name=nothing) -> String

Build a slugified `.jl` filename from optional `project` and `name` strings.
"""
function dag_script_filename(;
    project::Union{Nothing, AbstractString} = nothing,
    name::Union{Nothing, AbstractString} = nothing,
)
    p = _slugify_script_part(project)
    n = _slugify_script_part(name)
    if !isempty(p) && !isempty(n)
        return "$(p)_$(n).jl"
    elseif !isempty(p)
        return "$(p)_dag_01.jl"
    elseif !isempty(n)
        return "$(n).jl"
    else
        return "dag_01.jl"
    end
end

function _is_temporal_script_state(state::DAGState)
    state.semantics.graph_kind === :digraph && return true
    any(edge -> something(edge.lag, 0) != 0, state.semantics.edges) && return true
    return any(node -> haskey(node.metadata, :temporal_support), values(state.semantics.nodes))
end

function _selection_node_symbols(state::DAGState)
    excluded = union(Set(state.query.exposure), Set(state.query.outcome))
    syms = Symbol[]
    for id in state.semantics.order
        id in excluded && continue
        nd = state.semantics.nodes[id]
        if get(nd.metadata, :selection, false) === true || id == NodeID("S")
            push!(syms, Symbol(id.value))
        end
    end
    return unique!(syms)
end

function _dag_code_body(state::DAGState)
    code = try
        DAGMakie.to_julia_code(state; target = :dag)
    catch err
        err isa ArgumentError || rethrow()
        DAGMakie.to_julia_code(state; target = :dagmakie)
    end
    return String(rstrip(code, '\n'))
end

function _fenced_dag_block(state::DAGState)
    return string(CDCS_DAG_BEGIN, "\n", _dag_code_body(state), "\n", CDCS_DAG_END)
end

function _find_dag_fence(text::AbstractString)
    r1 = findfirst(CDCS_DAG_BEGIN, text)
    r1 === nothing && return nothing
    search_from = nextind(text, last(r1))
    search_from <= ncodeunits(text) || return nothing
    r2 = findnext(CDCS_DAG_END, text, search_from)
    r2 === nothing && return nothing
    return (r1, r2)
end

"""
    to_project_julia_code(state::DAGState; project=nothing, name=nothing,
        include_identification=true, include_estimation_scaffold=true) -> String

Emit a standalone, runnable Julia script defining `state` inside a fenced
`BEGIN/END CDCS DAG` block that downstream scripts can `include(...)`.
"""
function to_project_julia_code(
    state::DAGState;
    project::Union{Nothing, AbstractString} = nothing,
    name::Union{Nothing, AbstractString} = nothing,
    include_identification::Bool = true,
    include_estimation_scaffold::Bool = true,
)
    io = IOBuffer()
    println(io, "# CausalWorkbench DAG script")
    if project !== nothing && !isempty(strip(String(project)))
        println(io, "# Project: ", strip(String(project)))
    end
    if name !== nothing && !isempty(strip(String(name)))
        println(io, "# DAG: ", strip(String(name)))
    end
    println(io, "# Downstream analysis scripts can `include(...)` this file to load `state`.")
    println(io, "# Edits outside the `BEGIN/END CDCS DAG` fence are preserved when re-saving from CausalWorkbench.")
    println(io)
    println(io, "using DAGMakie, CausalDynamics")
    include_estimation_scaffold && println(io, "# using CausalTargeted")
    println(io)
    println(io, _fenced_dag_block(state))

    has_query = length(state.query.exposure) == 1 && length(state.query.outcome) == 1
    sel_nodes = _selection_node_symbols(state)
    has_bidirected = any(e -> e.edge_type === Bidirected, state.semantics.edges)
    is_temporal = _is_temporal_script_state(state)
    emitted_selection_cert = false

    if include_identification
        println(io)
        if has_query
            exp_sym = Symbol(only(state.query.exposure).value)
            out_sym = Symbol(only(state.query.outcome).value)
            if is_temporal
                println(io, "# Temporal identification check (unroll over horizon T via CausalDynamics / CausalWorkbench)")
                println(io, "# unrolled = CausalWorkbench.unroll_state(state, 2)")
                println(io, "query_result = DAGMakie.evaluate_query(state)")
            else
                println(io, "# Identification check for ", exp_sym, " -> ", out_sym)
                println(io, "query_result = DAGMakie.evaluate_query(state)")
                if !has_bidirected && state.semantics.graph_kind === :dag
                    println(io, "_cd_graph = DAGMakie.derive_graph(state).graph")
                    println(io, "_cd_names = Dict(i => Symbol(id.value) for (i, id) in enumerate(state.semantics.order))")
                    println(io, "id_result = CausalDynamics.identify(_cd_graph, TotalEffectQuery(", repr(exp_sym), ", ", repr(out_sym), "); node_names = _cd_names)")
                    if !isempty(sel_nodes)
                        println(io, "selection_cert = CausalDynamics.certify_selection(_cd_graph, _cd_names, ", repr(exp_sym), ", ", repr(out_sym), ", ", repr(sel_nodes), "; adjustment = id_result.adjustment)")
                        emitted_selection_cert = true
                    end
                end
            end
        else
            println(io, "# Identification check: set exposure and outcome on `state` first, e.g.:")
            println(io, "# apply_command!(state, SetQuery(DAGQuery(exposure = [NodeID(\"A\")], outcome = [NodeID(\"Y\")])))")
            println(io, "# query_result = DAGMakie.evaluate_query(state)")
        end
    end

    if include_estimation_scaffold
        trt_sym = has_query ? Symbol(only(state.query.exposure).value) : :A
        out_sym = has_query ? Symbol(only(state.query.outcome).value) : :Y
        println(io)
        println(io, "# --- CausalTargeted estimation scaffold (uncomment and supply `df::DataFrame`) ---")
        println(io, "# using CausalTargeted")
        if !emitted_selection_cert
            sel_arg = isempty(sel_nodes) ? "Symbol[]" : repr(sel_nodes)
            println(io, "# _cd_graph = DAGMakie.derive_graph(state).graph")
            println(io, "# _cd_names = Dict(i => Symbol(id.value) for (i, id) in enumerate(state.semantics.order))")
            println(io, "# selection_cert = CausalDynamics.certify_selection(_cd_graph, _cd_names, ", repr(trt_sym), ", ", repr(out_sym), ", ", sel_arg, "; adjustment = Symbol[])")
        end
        println(io, "# plan = plan_selection_estimation(", repr(trt_sym), ", ", repr(out_sym), ", Symbol.(names(df)), selection_cert)")
        println(io, "# est = run_estimation_plan(df, plan; arm_hi = 1, arm_ref = 0, levels = [0, 1])")
    end

    return String(take!(io))
end

"""
    save_dag_script(state::DAGState; path=nothing, dir=".", project=nothing, name=nothing,
        preserve_custom_code=true, include_identification=true, include_estimation_scaffold=true) -> String

Atomically save `state` as a project Julia script. When `preserve_custom_code` is
`true` and `target` already exists with valid `CDCS_DAG_BEGIN`/`CDCS_DAG_END`
markers, only the fenced DAG block is replaced so user code outside the fence is
preserved.
"""
function save_dag_script(
    state::DAGState;
    path::Union{Nothing, AbstractString} = nothing,
    dir::AbstractString = ".",
    project::Union{Nothing, AbstractString} = nothing,
    name::Union{Nothing, AbstractString} = nothing,
    preserve_custom_code::Bool = true,
    include_identification::Bool = true,
    include_estimation_scaffold::Bool = true,
)
    target = if path !== nothing && !isempty(strip(String(path)))
        String(path)
    else
        joinpath(String(dir), dag_script_filename(; project, name))
    end
    mkpath(dirname(abspath(target)))

    content = nothing
    if preserve_custom_code && isfile(target)
        existing = read(target, String)
        fence = _find_dag_fence(existing)
        if fence !== nothing
            r1, r2 = fence
            prefix = first(r1) == 1 ? "" : existing[1:prevind(existing, first(r1))]
            suffix = last(r2) == ncodeunits(existing) ? "" : existing[nextind(existing, last(r2)):end]
            content = string(prefix, _fenced_dag_block(state), suffix)
        end
    end
    if content === nothing
        content = to_project_julia_code(
            state;
            project,
            name,
            include_identification,
            include_estimation_scaffold,
        )
    end

    tmp = string(target, ".tmp.", getpid())
    write(tmp, content)
    mv(tmp, target; force = true)
    return target
end

"""
    load_dag_script(path::AbstractString) -> DAGState

Load a `DAGState` from a Julia script created by [`save_dag_script`](@ref) or
`DAGMakie.to_julia_code`. When `CDCS_DAG_BEGIN` and `CDCS_DAG_END` appear in
order, only the fenced code between them is parsed.
"""
function load_dag_script(path::AbstractString)
    text = read(path, String)
    fence = _find_dag_fence(text)
    source = if fence !== nothing
        r1, r2 = fence
        start_idx = nextind(text, last(r1))
        stop_idx = prevind(text, first(r2))
        start_idx > stop_idx ? "" : text[start_idx:stop_idx]
    else
        text
    end
    return DAGMakie.from_julia_code(source)
end

"""
    load_workbench_file(path::AbstractString) -> DAGState

Load a `DAGState` from `.json` ([`load_room`](@ref)), `.tldr`
(`DAGMakie.from_tldraw`), or `.jl` ([`load_dag_script`](@ref)).
"""
function load_workbench_file(path::AbstractString)
    ext = lowercase(splitext(String(path))[2])
    if ext == ".json"
        return load_room(path)
    elseif ext == ".tldr"
        return DAGMakie.from_tldraw(Bonito.JSON.parse(read(path, String)))
    else
        return load_dag_script(path)
    end
end

const _DAG_TEMPLATES = Pair{Symbol, String}[
    :blank => "Blank canvas",
    :confounded => "Confounded observational study",
    :recapture_selection => "Field trial with recapture selection [S]",
    :longitudinal => "Longitudinal treatment-confounder feedback",
    :mediation => "Direct & indirect mediation",
    :interference => "Cluster partial interference",
]

"""
    dag_templates() -> Vector{Pair{Symbol, String}}

Return ordered `(id => label)` pairs for starter ecological DAG templates.
"""
dag_templates() = copy(_DAG_TEMPLATES)

function _build_template_state(
    nodes::AbstractVector,
    edges::AbstractVector,
    query::DAGQuery;
    graph_kind::Symbol = :dag,
)
    state = DAGState(; graph_kind)
    for (id, pos, meta) in nodes
        apply_command!(state, AddNode(NodeID(id), id; position = pos, metadata = meta))
    end
    for (src, dst, lag) in edges
        apply_command!(state, AddEdge(NodeID(src), NodeID(dst); lag))
    end
    apply_command!(state, SetQuery(query))
    empty!(state.history.undo)
    empty!(state.history.redo)
    return state
end

"""
    dag_template(kind::Symbol) -> DAGState

Construct a starter `DAGState` for one of the templates in [`dag_templates`](@ref).
"""
function dag_template(kind::Symbol)
    if kind === :blank
        return DAGState(; graph_kind = :dag)
    elseif kind === :confounded
        return _build_template_state(
            [
                ("Z", (0.0, 2.0), Dict{Symbol, Any}()),
                ("A", (-1.8, 0.0), Dict{Symbol, Any}()),
                ("Y", (1.8, 0.0), Dict{Symbol, Any}()),
            ],
            [
                ("Z", "A", nothing),
                ("Z", "Y", nothing),
                ("A", "Y", nothing),
            ],
            DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")]),
        )
    elseif kind === :recapture_selection
        return _build_template_state(
            [
                ("Z", (0.0, 2.0), Dict{Symbol, Any}()),
                ("A", (-2.0, 0.0), Dict{Symbol, Any}()),
                ("Y", (2.0, 0.0), Dict{Symbol, Any}()),
                ("S", (0.0, -1.8), Dict{Symbol, Any}(:selection => true)),
            ],
            [
                ("Z", "A", nothing),
                ("Z", "Y", nothing),
                ("A", "Y", nothing),
                ("Z", "S", nothing),
                ("A", "S", nothing),
            ],
            DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")]),
        )
    elseif kind === :longitudinal
        return _build_template_state(
            [
                ("G", (-2.2, 2.0), Dict{Symbol, Any}(:temporal_support => :global, :value_representation => :attribute)),
                ("A", (0.0, 0.0), Dict{Symbol, Any}(:temporal_support => :pointwise, :value_representation => :event)),
                ("L", (0.0, 2.0), Dict{Symbol, Any}(:temporal_support => :pointwise, :value_representation => :state)),
                ("Y", (2.2, 0.0), Dict{Symbol, Any}(:temporal_support => :pointwise, :value_representation => :state)),
            ],
            [
                ("G", "L", 0),
                ("L", "A", 0),
                ("L", "Y", 0),
                ("A", "L", 1),
                ("A", "Y", 1),
            ],
            DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")]);
            graph_kind = :digraph,
        )
    elseif kind === :mediation
        return _build_template_state(
            [
                ("Z", (0.0, 2.2), Dict{Symbol, Any}()),
                ("A", (-2.0, 0.0), Dict{Symbol, Any}()),
                ("M", (0.0, 0.9), Dict{Symbol, Any}()),
                ("Y", (2.0, 0.0), Dict{Symbol, Any}()),
            ],
            [
                ("Z", "A", nothing),
                ("Z", "M", nothing),
                ("Z", "Y", nothing),
                ("A", "M", nothing),
                ("M", "Y", nothing),
                ("A", "Y", nothing),
            ],
            DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")]),
        )
    elseif kind === :interference
        return _build_template_state(
            [
                ("C", (0.0, 2.2), Dict{Symbol, Any}()),
                ("A1", (-2.0, 0.8), Dict{Symbol, Any}()),
                ("A2", (-2.0, -0.8), Dict{Symbol, Any}()),
                ("Y1", (2.0, 0.8), Dict{Symbol, Any}()),
                ("Y2", (2.0, -0.8), Dict{Symbol, Any}()),
            ],
            [
                ("C", "A1", nothing),
                ("C", "A2", nothing),
                ("C", "Y1", nothing),
                ("C", "Y2", nothing),
                ("A1", "Y1", nothing),
                ("A1", "Y2", nothing),
                ("A2", "Y1", nothing),
                ("A2", "Y2", nothing),
            ],
            DAGQuery(exposure = [NodeID("A1")], outcome = [NodeID("Y1")]),
        )
    end
    valid = join((string(":", k) for (k, _) in _DAG_TEMPLATES), ", ")
    throw(ArgumentError("Unknown DAG template :$kind; choose from $valid."))
end

function _status_tuple(level::Symbol, label::AbstractString, detail::AbstractString)
    return (level = level, label = String(label), detail = String(detail))
end

function _format_id_list(ids::AbstractVector{NodeID})
    isempty(ids) && return "∅"
    return "{" * join((id.value for id in ids), ", ") * "}"
end

"""
    canvas_status_summary(state::DAGState) -> NamedTuple{(:level, :label, :detail), Tuple{Symbol, String, String}}

Evaluate identifiability of `state` and return a concise status badge summary
with `level` in `(:neutral, :ok, :warn, :error)`.
"""
function canvas_status_summary(state::DAGState)::NamedTuple{(:level, :label, :detail), Tuple{Symbol, String, String}}
    q = state.query
    if isempty(q.exposure) || isempty(q.outcome)
        return _status_tuple(
            :neutral,
            "Set exposure & outcome",
            "Right-click or select exposure and outcome nodes to check identifiability.",
        )
    end
    if length(q.exposure) != 1 || length(q.outcome) != 1
        return _status_tuple(
            :warn,
            "Select single exposure & outcome",
            "Identifiability checks require exactly one exposure and one outcome node.",
        )
    end
    exposure = only(q.exposure)
    outcome = only(q.outcome)
    if exposure == outcome
        return _status_tuple(
            :error,
            "Exposure equals outcome",
            "Choose distinct exposure and outcome nodes.",
        )
    end

    if _is_temporal_script_state(state)
        return _temporal_status_summary(state)
    end

    res = DAGMakie.evaluate_query(state)
    if res.status === :identified
        cond_warning = any(
            d -> occursin("fails the", d) || occursin("overcontrol", d) || occursin("selection / case-control", d),
            res.diagnostics,
        )
        adj = isempty(res.adjustment_sets) ? "∅" : _format_id_list(first(res.adjustment_sets))
        if cond_warning
            detail = first(filter(
                d -> occursin("fails the", d) || occursin("overcontrol", d) || occursin("selection / case-control", d),
                res.diagnostics,
            ))
            return _status_tuple(:warn, "Identified (check conditioning)", detail)
        end
        detail = if res.strategy === :frontdoor
            "Identified via frontdoor; mediators: $(_format_id_list(res.mediators))."
        elseif res.strategy === :mediation_formula
            "Identified via mediation formula; adjustment: $adj; mediators: $(_format_id_list(res.mediators))."
        elseif res.strategy === :direct_zero || res.strategy === :indirect_zero
            "Identified ($(res.strategy)): zero structural effect."
        else
            "Identified via $(res.strategy); adjustment: $adj."
        end
        return _status_tuple(:ok, "Identified ($(res.strategy))", detail)
    elseif !isempty(res.instruments)
        inst = _format_id_list(res.instruments)
        return _status_tuple(
            :warn,
            "Instrument candidate $inst",
            "Not nonparametrically identified; instrumental-variable estimation requires exclusion and monotonicity.",
        )
    elseif res.status === :not_identifiable
        detail = isempty(res.diagnostics) ? "Effect is not identifiable in this graph." : first(res.diagnostics)
        return _status_tuple(:error, "Not identifiable", detail)
    else
        detail = isempty(res.diagnostics) ? "Effect could not be evaluated or identified." : first(res.diagnostics)
        return _status_tuple(:error, "Not identified", detail)
    end
end

function _temporal_status_summary(state::DAGState)
    try
        unrolled = unroll_state(state, 2)
        long = unrolled.longitudinal
        if long === nothing
            return _status_tuple(
                :warn,
                "Temporal model ready",
                "Exposure or outcome onset lies beyond t = 0:2; increase horizon to check.",
            )
        elseif long.has_treatment_confounder_feedback
            return _status_tuple(
                :warn,
                "Sequential g-methods required",
                "Treatment–confounder feedback detected over t = 0:2; static adjustment is biased.",
            )
        elseif long.point_identifiable || long.estimand_status == "identified"
            adj = isempty(long.point_adjustment) ? "∅" : "{" * join(long.point_adjustment, ", ") * "}"
            return _status_tuple(
                :ok,
                "Temporally identified",
                "Identified over t = 0:2; adjustment: $adj.",
            )
        else
            detail = isempty(long.diagnostics) ? "Not identified over t = 0:2." : first(long.diagnostics)
            return _status_tuple(:error, "Not identified", detail)
        end
    catch err
        err isa ArgumentError || rethrow()
        return _status_tuple(:error, "Temporal error", sprint(showerror, err))
    end
end
