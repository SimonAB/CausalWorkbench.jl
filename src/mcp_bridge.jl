# SPDX-License-Identifier: MIT

"""
    WorkbenchAgentSession(state=DAGState(; graph_kind=:digraph); data=nothing)

Thread-safe stateful session backing the local JSON-RPC 2.0 / MCP command bus.
Every mutation passes through `DAGMakie.apply_command!` with atomic validation
and full undo/redo history.
"""
mutable struct WorkbenchAgentSession
    state::DAGState
    data::Union{Nothing, DataFrames.DataFrame}
    lock::ReentrantLock
end

WorkbenchAgentSession(
    state::DAGState = DAGState(; graph_kind = :digraph);
    data::Union{Nothing, DataFrames.DataFrame} = nothing,
) = WorkbenchAgentSession(deepcopy(state), data, ReentrantLock())

"""
    mcp_tool_schemas() -> Vector{NamedTuple}

Return MCP-compatible tool descriptors for the Causal Workbench command bus.
"""
function mcp_tool_schemas()
    return [
        (; name = "get_state", description = "Return the current DAGState nodes, edges, query, and revisions.",
           inputSchema = Dict("type" => "object", "properties" => Dict())),
        (; name = "add_node", description = "Add a node with immutable ID, label, optional position and metadata.",
           inputSchema = Dict("type" => "object", "required" => ["id", "label"])),
        (; name = "remove_node", description = "Remove a node and its incident edges.",
           inputSchema = Dict("type" => "object", "required" => ["id"])),
        (; name = "move_node", description = "Update node canvas position without advancing semantic_revision.",
           inputSchema = Dict("type" => "object", "required" => ["id", "position"])),
        (; name = "rename_node", description = "Rename a node's display label and update its NodeID across edges, layout, and query roles.",
           inputSchema = Dict("type" => "object", "required" => ["id", "label"])),
        (; name = "set_node_metadata", description = "Set orthogonal temporal/mechanism metadata on a node.",
           inputSchema = Dict("type" => "object", "required" => ["id", "metadata"])),
        (; name = "add_edge", description = "Add a directed (optional lag) or bidirected edge.",
           inputSchema = Dict("type" => "object", "required" => ["src", "dst"])),
        (; name = "remove_edge", description = "Remove an edge by endpoints, type, and lag.",
           inputSchema = Dict("type" => "object", "required" => ["src", "dst"])),
        (; name = "set_query", description = "Set exposure, outcome, conditioning, latent, intervention_preview, and estimand.",
           inputSchema = Dict("type" => "object")),
        (; name = "undo", description = "Undo the last accepted command.",
           inputSchema = Dict("type" => "object")),
        (; name = "redo", description = "Redo the last undone command.",
           inputSchema = Dict("type" => "object")),
        (; name = "evaluate_query", description = "Run Pearlian identification (total, direct, or indirect effect) on the current state.",
           inputSchema = Dict("type" => "object")),
        (; name = "unroll", description = "Unroll the temporal graph over t = 0:horizon via CausalDynamics.",
           inputSchema = Dict("type" => "object", "properties" => Dict("horizon" => Dict("type" => "integer")))),
        (; name = "simulate", description = "Run deterministic observational/interventional/counterfactual simulation.",
           inputSchema = Dict("type" => "object")),
        (; name = "test_implications", description = "Test implied d-separations against the attached DataFrame.",
           inputSchema = Dict("type" => "object")),
        (; name = "estimate", description = "Run certificate-gated CausalTargeted LMTP estimation on the attached DataFrame.",
           inputSchema = Dict("type" => "object")),
    ]
end

function _state_summary(state::DAGState)
    return (;
        graph_kind = string(state.semantics.graph_kind),
        revision = state.revision,
        semantic_revision = state.semantic_revision,
        nodes = [
            (;
                id = id.value,
                label = state.semantics.nodes[id].label,
                position = [state.layout[id][1], state.layout[id][2]],
                metadata = Dict(string(k) => string(v) for (k, v) in state.semantics.nodes[id].metadata),
            ) for id in state.semantics.order
        ],
        edges = [
            (; src = e.src.value, dst = e.dst.value, type = string(e.edge_type), lag = e.lag)
            for e in state.semantics.edges
        ],
        query = (;
            exposure = [id.value for id in state.query.exposure],
            outcome = [id.value for id in state.query.outcome],
            conditioning = [id.value for id in state.query.conditioning],
            latent = [id.value for id in state.query.latent],
            intervention_preview = [id.value for id in state.query.intervention_preview],
            estimand = string(state.query.estimand),
        ),
        can_undo = !isempty(state.history.undo),
        can_redo = !isempty(state.history.redo),
    )
end

function _dispatch_tool(session::WorkbenchAgentSession, name::AbstractString, args::AbstractDict)
    state = session.state
    if name == "get_state"
        return _state_summary(state)
    elseif name == "add_node"
        id = NodeID(string(args["id"]))
        label = string(args["label"])
        pos_raw = get(args, "position", [0.0, 0.0])
        pos = (Float64(pos_raw[1]), Float64(pos_raw[2]))
        meta = haskey(args, "metadata") ? Dict{Symbol, Any}(Symbol(k) => v for (k, v) in args["metadata"]) : Dict{Symbol, Any}()
        diff = apply_command!(state, AddNode(id, label; position = pos, metadata = meta))
        return (; diff = (; revision = diff.revision, semantic_revision = diff.semantic_revision), state = _state_summary(state))
    elseif name == "remove_node"
        diff = apply_command!(state, RemoveNode(NodeID(string(args["id"]))))
        return (; diff = (; revision = diff.revision, semantic_revision = diff.semantic_revision), state = _state_summary(state))
    elseif name == "move_node"
        pos = args["position"]
        diff = apply_command!(state, MoveNode(NodeID(string(args["id"])), (Float64(pos[1]), Float64(pos[2]))))
        return (; diff = (; revision = diff.revision, semantic_revision = diff.semantic_revision), state = _state_summary(state))
    elseif name == "rename_node"
        diff = apply_command!(state, RenameNode(NodeID(string(args["id"])), string(args["label"])))
        return (; diff = (; revision = diff.revision, semantic_revision = diff.semantic_revision), state = _state_summary(state))
    elseif name == "set_node_metadata"
        meta = args["metadata"]
        meta isa AbstractDict || throw(ArgumentError("metadata must be a JSON object."))
        diff = apply_command!(state, SetNodeMetadata(NodeID(string(args["id"])), meta))
        return (; diff = (; revision = diff.revision, semantic_revision = diff.semantic_revision), state = _state_summary(state))
    elseif name == "add_edge"
        et_str = string(get(args, "type", "Directed"))
        et = et_str == "Bidirected" ? Bidirected : et_str == "Directed" ? Directed :
            throw(ArgumentError("Unknown edge type \"$et_str\"."))
        lag = get(args, "lag", nothing)
        lag_val = lag === nothing ? nothing : Int(lag)
        diff = apply_command!(state, AddEdge(NodeID(string(args["src"])), NodeID(string(args["dst"])); edge_type = et, lag = lag_val))
        return (; diff = (; revision = diff.revision, semantic_revision = diff.semantic_revision), state = _state_summary(state))
    elseif name == "remove_edge"
        et_str = string(get(args, "type", "Directed"))
        et = et_str == "Bidirected" ? Bidirected : et_str == "Directed" ? Directed :
            throw(ArgumentError("Unknown edge type \"$et_str\"."))
        lag = get(args, "lag", nothing)
        lag_val = lag === nothing ? nothing : Int(lag)
        diff = apply_command!(state, RemoveEdge(NodeID(string(args["src"])), NodeID(string(args["dst"])); edge_type = et, lag = lag_val))
        return (; diff = (; revision = diff.revision, semantic_revision = diff.semantic_revision), state = _state_summary(state))
    elseif name == "set_query"
        ids_of(key, fallback) = haskey(args, key) ? [NodeID(string(v)) for v in args[key]] : fallback
        est_raw = haskey(args, "estimand") ? Symbol(string(args["estimand"])) : state.query.estimand
        q = DAGQuery(
            ids_of("exposure", state.query.exposure),
            ids_of("outcome", state.query.outcome),
            ids_of("conditioning", state.query.conditioning),
            ids_of("latent", state.query.latent),
            ids_of("intervention_preview", state.query.intervention_preview),
            est_raw,
        )
        diff = apply_command!(state, SetQuery(q))
        return (; diff = (; revision = diff.revision, semantic_revision = diff.semantic_revision), state = _state_summary(state))
    elseif name == "undo"
        diff = apply_command!(state, Undo())
        return (; diff = (; revision = diff.revision, semantic_revision = diff.semantic_revision), state = _state_summary(state))
    elseif name == "redo"
        diff = apply_command!(state, Redo())
        return (; diff = (; revision = diff.revision, semantic_revision = diff.semantic_revision), state = _state_summary(state))
    elseif name == "evaluate_query"
        r = DAGMakie.evaluate_query(state)
        return (;
            status = string(r.status),
            identification_status = string(r.identification_status),
            strategy = string(r.strategy),
            adjustment_sets = [[id.value for id in s] for s in r.adjustment_sets],
            mediators = [id.value for id in r.mediators],
            instruments = [id.value for id in r.instruments],
            diagnostics = r.diagnostics,
            d_separated = r.d_separated,
        )
    elseif name == "unroll"
        h = Int(get(args, "horizon", 3))
        return workbench_temporal_payload(state, h)
    elseif name == "simulate"
        h = Int(get(args, "horizon", 3))
        return workbench_simulation_payload(state, h, args)
    elseif name == "test_implications"
        session.data === nothing && throw(ArgumentError("No DataFrame attached to this WorkbenchAgentSession."))
        α = Float64(get(args, "alpha", 0.05))
        return test_implications(state, session.data; alpha = α)
    elseif name == "estimate"
        session.data === nothing && throw(ArgumentError("No DataFrame attached to this WorkbenchAgentSession."))
        δ = Float64(get(args, "shift_delta", 0.5))
        est = estimate_from_workbench(state, session.data; shift_delta = δ)
        return (;
            status = string(est.status),
            reason = est.reason,
            strategy = string(est.strategy),
            missing_nodes = est.missing_nodes,
            adjustment_cols = string.(est.adjustment_cols),
            shift_delta = est.shift_delta,
            estimate = est.estimate,
            se = est.se,
            ci_low = est.ci_low,
            ci_high = est.ci_high,
            relative_ess = est.relative_ess,
            positivity_warning = est.positivity_warning,
            code = est.code,
        )
    end
    throw(ArgumentError("Unknown workbench tool \"$name\"."))
end

"""
    handle_jsonrpc(session::WorkbenchAgentSession, raw::AbstractString) -> String

Handle one JSON-RPC 2.0 / MCP request string against `session` and return the
JSON-RPC 2.0 response string. Supports `initialize`, `tools/list`, `tools/call`,
and direct tool method names.
"""
function handle_jsonrpc(session::WorkbenchAgentSession, raw::AbstractString)
    req_id = nothing
    try
        msg = Bonito.JSON.parse(raw)
        msg isa AbstractDict || throw(ArgumentError("JSON-RPC request must be an object."))
        req_id = get(msg, "id", nothing)
        method = string(get(msg, "method", ""))
        isempty(method) && throw(ArgumentError("Missing JSON-RPC method."))
        params = get(msg, "params", Dict{String, Any}())
        params isa AbstractDict || throw(ArgumentError("JSON-RPC params must be an object."))

        result = lock(session.lock) do
            if method == "initialize"
                return (;
                    protocolVersion = "2024-11-05",
                    capabilities = (; tools = Dict{String, Any}()),
                    serverInfo = (; name = "CausalWorkbench.jl", version = "0.1.0"),
                )
            elseif method == "tools/list"
                return (; tools = mcp_tool_schemas())
            elseif method == "tools/call"
                tool_name = string(get(params, "name", ""))
                tool_args = get(params, "arguments", Dict{String, Any}())
                tool_args isa AbstractDict || throw(ArgumentError("tools/call arguments must be an object."))
                out = _sanitise_json(_dispatch_tool(session, tool_name, tool_args))
                return (; content = [(; type = "text", text = Bonito.JSON.json(out))], structuredContent = out)
            else
                return _sanitise_json(_dispatch_tool(session, method, params))
            end
        end
        return Bonito.JSON.json((; jsonrpc = "2.0", id = req_id, result = _sanitise_json(result)))
    catch err
        code = err isa ArgumentError || err isa KeyError ? -32602 : -32603
        message = sprint(showerror, err)
        return Bonito.JSON.json((; jsonrpc = "2.0", id = req_id, error = (; code, message)))
    end
end

"""
    serve_mcp_stdio(session::WorkbenchAgentSession; input=stdin, output=stdout)

Run a newline-delimited JSON-RPC 2.0 / MCP stdio loop for `session`.
"""
function serve_mcp_stdio(session::WorkbenchAgentSession; input::IO = stdin, output::IO = stdout)
    for line in eachline(input)
        s = strip(line)
        isempty(s) && continue
        println(output, handle_jsonrpc(session, s))
        flush(output)
    end
    return nothing
end
