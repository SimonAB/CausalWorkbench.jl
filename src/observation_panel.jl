# SPDX-License-Identifier: MIT

# The panel keeps its own source. A failed CSV replacement must invalidate the
# old rows, without changing the table used for falsification or LMTP.
function _observation_view(state, df, request)
    rows = get(request, "mappings", nothing)
    rows isa AbstractVector && !isempty(rows) ||
        throw(ArgumentError("Map at least one visit."))
    id = Symbol(request["id"])
    times = Float64[]
    outcomes, predictions = Symbol[], Symbol[]
    indicators = Dict{Float64,Symbol}()
    structural = Int[]
    mapping = Dict{Tuple{NodeID,Float64},Symbol}()
    auxiliaries = Union{Nothing,Symbol}[]

    function assign(node, t, column)
        haskey(mapping, (node, t)) &&
            throw(ArgumentError("Choose distinct nodes for the roles at time $t."))
        mapping[(node, t)] = column
    end
    function graph_node(row, key)
        node = NodeID(get(row, key, ""))
        haskey(state.semantics.nodes, node) ||
            throw(ArgumentError("Node $(node.value) is absent from the current graph."))
        return node
    end
    for (j, row) in enumerate(rows)
        t = _parse_float_field(get(row, "time", nothing), "Visit time")
        push!(times, t)
        outcome = Symbol(row["outcome"])
        push!(outcomes, outcome)
        assign(graph_node(row, "outcome_node"), t, outcome)
        get(row, "structural", false) === true && push!(structural, j)
        indicator = get(row, "indicator", "")
        isempty(indicator) || (indicators[t] = Symbol(indicator))
        auxiliary = get(row, "auxiliary", "")
        push!(auxiliaries, isempty(auxiliary) ? nothing : Symbol(auxiliary))
        if !isempty(auxiliary)
            assign(graph_node(row, "auxiliary_node"), t, Symbol(auxiliary))
        end
        prediction = get(row, "prediction", "")
        if !isempty(prediction)
            push!(predictions, Symbol(prediction))
            # A calculated score has no corresponding vertex in the process graph.
            assign(NodeID("analysis:prediction"), t, Symbol(prediction))
        end
        roles = filter(!isempty, [string(id), string(outcome), indicator, auxiliary, prediction])
        allunique(roles) || throw(ArgumentError("Assign distinct columns to each role at time $t."))
    end
    binding = bind_observations(df; id, node_map = mapping, times, outcomes, predictions,
        structurally_observed = structural, indicators)
    observed = binding.mask.observed
    function visit(i, j)
        present = observed[i, j]
        status = j in structural ? "structural" : present ? "observed" : "missing"
        returned = j > 1 && present && !observed[i, j - 1]
        record = present ? df[i, outcomes[j]] : nothing
        auxiliary = isnothing(auxiliaries[j]) ? nothing : coalesce(df[i, auxiliaries[j]], nothing)
        prediction = isempty(predictions) ? nothing : df[i, predictions[j]]
        return (; status, returned, record, auxiliary, prediction, indicator = Int(present))
    end
    subjects = [(; id = string(subject), visits = [visit(i, j) for j in eachindex(times)])
                for (i, subject) in enumerate(binding.ids)]
    return (; subjects, times), binding
end

function _observation_response!(source, state, request)
    seq = get(request, "seq", 0)
    nodes = [(; id = id.value, label = state.semantics.nodes[id].label) for id in state.semantics.order]
    result = analysis = error = nothing
    try
        op = get(request, "op", "refresh")
        if op == "load"
            source[] = nothing
            raw = request["csv"]
            table = _parse_csv_text(raw; min_rows = 1)
            source[] = (; table, raw)
        elseif op == "clear"
            source[] = nothing
        elseif op in ("bind", "estimate")
            isnothing(source[]) && throw(ArgumentError("Load a table before mapping visits."))
            table, raw = source[]
            # Numeric-looking identifiers such as 001 and 1 must stay distinct.
            df = isnothing(raw) ? table : _parse_csv_text(raw; text_column = Symbol(request["id"]), min_rows = 1)
            result, view = _observation_view(state, df, request)
            if op == "estimate"
                # A failed recording model must leave the bound records visible.
                try
                    analysis = _analyse_observations(view, request["analysis"])
                catch err
                    err isa Union{ArgumentError,KeyError} || rethrow()
                    analysis = (; error = sprint(showerror, err))
                end
            end
        elseif op != "refresh"
            throw(ArgumentError("Unknown observation request."))
        end
    catch err
        err isa Union{ArgumentError,KeyError} || rethrow()
        error = sprint(showerror, err)
    end
    columns = isnothing(source[]) ? String[] : names(source[].table)
    notice = isdefined(CausalTargeted, :run_longitudinal_ppi) ? nothing :
        "This view displays records. Longitudinal estimation in Julia requires CausalTargeted 0.9.2 or later."
    return (; seq, nodes, columns, result, error, notice, analysis, state.semantic_revision,
        can_estimate = isdefined(CausalTargeted, :run_longitudinal_ppi),
        can_dr = isdefined(CausalTargeted, :run_dr_longitudinal_ppi))
end

function _observation_panel(data; standalone = false)
    script = Bonito.JSCode([Bonito.JSString(read(joinpath(WORKBENCH_ASSETS, "observation_panel.js"), String))])
    return function (session, studio, commands, responses)
        source = Ref{Any}(isnothing(data) ? nothing : (; table = data, raw = nothing))
        revision = Ref(studio.state.semantic_revision)
        request = Observable("{}")
        respond(req) = Bonito.JSON.json(_observation_response!(source, studio.state, req))
        payload = Observable(respond(Dict()))
        on(session, request) do raw
            payload[] = respond(Bonito.JSON.parse(raw))
        end
        on(session, responses) do _
            revision[] == studio.state.semantic_revision && return
            revision[] = studio.state.semantic_revision
            payload[] = respond(Dict())
        end
        host = DOM.div()
        Bonito.onload(session, host, js"""
            (element) => {
                $(script)
                mountObservationPanel(element, $(request), $(payload));
            }
        """)
        standalone || return host
        return DOM.div(DOM.style(read(joinpath(WORKBENCH_ASSETS, "temporal_panel.css"), String)), host)
    end
end
