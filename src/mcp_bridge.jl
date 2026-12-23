# SPDX-License-Identifier: MIT

"""
    WorkbenchAgentSession(state=DAGState(; graph_kind=:digraph);
        data=nothing, observation_binding=nothing,
        uncertainty_objects=Dict{String, Any}())

Thread-safe stateful session backing the local JSON-RPC 2.0 / MCP command bus.
Every mutation passes through `DAGMakie.apply_command!` with atomic validation
and full undo/redo history. Optionally holds a DataFrame `data`, a validated
`observation_binding` from [`bind_observations`](@ref) for read-only aggregate
observation inspection, and named `CausalDynamics.JointUncertainty` objects in
`uncertainty_objects` (via [`register_uncertainty!`](@ref)).
"""
mutable struct WorkbenchAgentSession
    state::DAGState
    data::Union{Nothing, DataFrames.DataFrame}
    observation_binding::Any
    uncertainty_objects::Dict{String, Any}
    lock::ReentrantLock
end

function WorkbenchAgentSession(
    state::DAGState = DAGState(; graph_kind = :digraph);
    data::Union{Nothing, DataFrames.DataFrame} = nothing,
    observation_binding::Any = nothing,
    uncertainty_objects::AbstractDict{<:AbstractString, <:Any} = Dict{String, Any}(),
)
    objs = Dict{String, Any}(string(k) => v for (k, v) in uncertainty_objects)
    return WorkbenchAgentSession(deepcopy(state), data, observation_binding, objs, ReentrantLock())
end

"""
    register_uncertainty!(session::WorkbenchAgentSession, name::AbstractString,
        u::CausalDynamics.JointUncertainty)

Register a named `CausalDynamics.JointUncertainty` object on `session` for
inspection via the `inspect_uncertainty` and `compare_policies` MCP tools.
"""
function register_uncertainty!(
    session::WorkbenchAgentSession,
    name::AbstractString,
    u::CausalDynamics.JointUncertainty,
)
    key = strip(string(name))
    isempty(key) && throw(ArgumentError("Uncertainty object name cannot be empty."))
    lock(session.lock) do
        session.uncertainty_objects[key] = u
    end
    return session
end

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
        (; name = "estimate", description = "Run certificate-gated CausalTargeted or CausalMediation estimation on the attached DataFrame (lmtp_grid, discrete_lmtp, iv_2sls, frontdoor, mediation, or proximal_2sls).",
           inputSchema = Dict("type" => "object", "properties" => Dict(
               "estimator" => Dict("type" => "string", "description" => "Estimator route: lmtp_grid (default), discrete_lmtp, iv_2sls, frontdoor, mediation, or proximal_2sls."),
               "shift_delta" => Dict("type" => "number", "description" => "Additive shift magnitude for lmtp_grid or mediation."),
               "instrument" => Dict("type" => "string", "description" => "Instrument node symbol for iv_2sls."),
               "mediator" => Dict("type" => "string", "description" => "Mediator node symbol for frontdoor or mediation."),
               "nce" => Dict("type" => "string", "description" => "Negative-control exposure node symbol for proximal_2sls."),
               "nco" => Dict("type" => "string", "description" => "Negative-control outcome node symbol for proximal_2sls."),
               "treat_val" => Dict("type" => "number", "description" => "Treatment arm value for discrete_lmtp / proximal_2sls."),
               "control_val" => Dict("type" => "number", "description" => "Reference arm value for discrete_lmtp / proximal_2sls."),
           ))),
        (; name = "observation_support", description = "Return aggregate observation support, mask counts, eligibility summary, and diagnostics for the attached observation_binding.",
           inputSchema = Dict("type" => "object", "properties" => Dict())),
        (; name = "observation_estimate", description = "Run validated longitudinal observation estimation (WOV / VA-PPI) on the attached observation_binding and return aggregate estimates and diagnostics.",
           inputSchema = Dict("type" => "object", "properties" => Dict(
               "method" => Dict("type" => "string", "description" => "Estimation method: wov, va_ppi_f, va_ppi_m, dr_va_ppi_f, or dr_va_ppi_m."),
               "level" => Dict("type" => "number", "description" => "Confidence interval level strictly between 0 and 1."),
               "correction" => Dict("type" => "string", "description" => "Covariance correction: none, df, or md."),
               "experimental" => Dict("type" => "boolean", "description" => "Opt-in flag for experimental DR-VA-PPI."),
               "conditional_means" => Dict("type" => "array", "items" => Dict("type" => "string"), "description" => "External conditional-mean column names per visit for experimental DR-VA-PPI."),
           ))),
        (; name = "inspect_uncertainty", description = "Inspect a registered JointUncertainty object, returning summary, interval interpretation, correlations, numerical precision, diagnostics, confidence-set topology, trajectory bands, provenance, and Julia code.",
           inputSchema = Dict("type" => "object", "properties" => Dict(
               "name" => Dict("type" => "string", "description" => "Registered uncertainty object name (optional when exactly one object is registered)."),
               "level" => Dict("type" => "number", "description" => "Confidence or credible interval level strictly between 0 and 1 (default 0.95)."),
               "numerical_precision" => Dict("type" => "object", "description" => "Optional numerical precision override object."),
               "approximation_diagnostics" => Dict("type" => "object", "description" => "Optional additional approximation diagnostics."),
               "confidence_sets" => Dict("type" => "array", "description" => "Optional confidence set interval pairs [[lo, hi], ...]."),
               "include_trajectory_bands" => Dict("type" => "boolean", "description" => "Include pointwise and simultaneous sup-t trajectory bands."),
               "times" => Dict("type" => "array", "items" => Dict("type" => "number"), "description" => "Optional time coordinates for trajectory bands."),
               "paired_reference" => Dict("type" => "string", "description" => "Optional registered reference JointUncertainty name for paired trajectory effect bands."),
               "n_sim" => Dict("type" => "integer", "description" => "Simulation draws for Gaussian sup-t bands (default 4000)."),
               "seed" => Dict("type" => "integer", "description" => "RNG seed for Gaussian sup-t bands (default 42)."),
           ))),
        (; name = "compare_policies", description = "Compare policies using a registered joint multi-policy JointUncertainty or a list of separate marginal JointUncertainty objects, preserving exploratory point rankings and refusing unbacked contrast variance.",
           inputSchema = Dict("type" => "object", "properties" => Dict(
               "name" => Dict("type" => "string", "description" => "Registered joint multi-policy JointUncertainty name."),
               "names" => Dict("type" => "array", "items" => Dict("type" => "string"), "description" => "Array of registered marginal policy JointUncertainty names."),
               "level" => Dict("type" => "number", "description" => "Confidence or credible interval level strictly between 0 and 1 (default 0.95)."),
           ))),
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
        delta_raw = get(args, "shift_delta", nothing)
        delta_raw isa Bool && throw(ArgumentError("shift_delta must be numeric, not Bool."))
        δ = delta_raw === nothing ? 0.5 : Float64(delta_raw)
        est_raw = get(args, "estimator", nothing)
        estimator = est_raw === nothing ? :lmtp_grid : Symbol(string(est_raw))
        opt_sym(k) = let v = get(args, k, nothing)
            v === nothing ? nothing : (v isa AbstractString && isempty(strip(v))) ? nothing : Symbol(string(v))
        end
        instrument = opt_sym("instrument")
        mediator = opt_sym("mediator")
        nce = opt_sym("nce")
        nco = opt_sym("nco")
        treat_val = something(get(args, "treat_val", nothing), 1)
        control_val = something(get(args, "control_val", nothing), 0)
        est = estimate_from_workbench(
            state, session.data;
            shift_delta = δ,
            estimator,
            instrument,
            mediator,
            nce,
            nco,
            treat_val,
            control_val,
        )
        return (;
            status = string(est.status),
            estimator = string(est.estimator),
            _workbench_uncertainty(est)...,
            reason = est.reason,
            strategy = string(est.strategy),
            missing_nodes = est.missing_nodes,
            adjustment_cols = string.(est.adjustment_cols),
            shift_delta = est.shift_delta,
            estimate = est.estimate,
            nde = get(est, :nde, nothing),
            nie = get(est, :nie, nothing),
            te = get(est, :te, nothing),
            inference_status = get(est, :inference_status, nothing),
            se = est.se,
            ci_low = est.ci_low,
            ci_high = est.ci_high,
            relative_ess = est.relative_ess,
            positivity_warning = est.positivity_warning,
            code = est.code,
        )
    elseif name == "observation_support"
        session.observation_binding === nothing &&
            throw(ArgumentError("No observation_binding attached to this WorkbenchAgentSession."))
        _is_observation_binding(session.observation_binding) ||
            throw(ArgumentError("Attached observation_binding is not a valid bind_observations result."))
        binding = session.observation_binding
        payload = observation_payload(binding)
        support = payload.result === nothing ? nothing : payload.result.diagnostics.support
        return _sanitise_observation_public_payload((;
            estimation_available = binding.estimation_available,
            estimation_message = binding.estimation_message,
            times = collect(Float64, binding.times),
            id_column = string(binding.id),
            outcomes = string.(binding.outcomes),
            predictions = string.(binding.predictions),
            structurally_observed = collect(Int, binding.structurally_observed),
            visit_sets = binding.visit_sets,
            mappings = _observation_mapping_summary(binding),
            mask_summary = _observation_mask_summary(binding),
            probabilities = payload.probabilities,
            eligibility = payload.eligibility,
            support,
            diagnostics = payload.diagnostics,
            package_versions = _observation_package_versions(),
        ))
    elseif name == "observation_estimate"
        session.observation_binding === nothing &&
            throw(ArgumentError("No observation_binding attached to this WorkbenchAgentSession."))
        _is_observation_binding(session.observation_binding) ||
            throw(ArgumentError("Attached observation_binding is not a valid bind_observations result."))
        m_raw = get(args, "method", nothing)
        method = Symbol(string(m_raw === nothing ? "wov" : m_raw))
        l_raw = get(args, "level", nothing)
        level = Float64(l_raw === nothing ? 0.95 : l_raw)
        c_raw = get(args, "correction", nothing)
        correction = Symbol(string(c_raw === nothing ? "none" : c_raw))
        e_raw = get(args, "experimental", nothing)
        experimental = Bool(e_raw === nothing ? false : e_raw)
        cm_raw = get(args, "conditional_means", nothing)
        cmeans_raw = cm_raw === nothing ? String[] : cm_raw
        cmeans_raw isa AbstractVector ||
            throw(ArgumentError("conditional_means must be an array of column names."))
        conditional_means = Symbol[Symbol(string(c)) for c in cmeans_raw]
        payload = observation_payload(
            session.observation_binding;
            method,
            level,
            correction,
            experimental,
            conditional_means,
        )
        return _sanitise_observation_public_payload((;
            payload...,
            package_versions = _observation_package_versions(),
        ))
    elseif name == "inspect_uncertainty"
        name_raw = get(args, "name", nothing)
        name_str = name_raw === nothing ? nothing : string(name_raw)
        u = _resolve_uncertainty_object(session, name_str)
        lvl_raw = get(args, "level", nothing)
        lvl_raw isa Bool && throw(ArgumentError("level must be numeric, not Bool."))
        level = lvl_raw === nothing ? 0.95 : Float64(lvl_raw)
        numerical_precision = get(args, "numerical_precision", nothing)
        approximation_diagnostics = get(args, "approximation_diagnostics", nothing)
        confidence_sets = get(args, "confidence_sets", nothing)
        inc_raw = get(args, "include_trajectory_bands", nothing)
        inc_raw !== nothing && !(inc_raw isa Bool) && throw(ArgumentError("include_trajectory_bands must be a Bool."))
        include_trajectory_bands = inc_raw === nothing ? false : inc_raw
        times = get(args, "times", nothing)
        nsim_raw = get(args, "n_sim", nothing)
        nsim_raw isa Bool && throw(ArgumentError("n_sim must be an integer, not Bool."))
        n_sim = nsim_raw === nothing ? 4000 : Int(nsim_raw)
        seed_raw = get(args, "seed", nothing)
        seed_raw isa Bool && throw(ArgumentError("seed must be an integer, not Bool."))
        seed = seed_raw === nothing ? 42 : Int(seed_raw)
        ref_raw = get(args, "paired_reference", nothing)
        paired_reference = ref_raw === nothing ? nothing : _resolve_uncertainty_object(session, string(ref_raw))
        return workbench_uncertainty_payload(
            u;
            level,
            numerical_precision,
            approximation_diagnostics,
            confidence_sets,
            times,
            include_trajectory_bands,
            n_sim,
            rng = MersenneTwister(seed),
            paired_reference,
        )
    elseif name == "compare_policies"
        lvl_raw = get(args, "level", nothing)
        lvl_raw isa Bool && throw(ArgumentError("level must be numeric, not Bool."))
        level = lvl_raw === nothing ? 0.95 : Float64(lvl_raw)
        name_raw = get(args, "name", nothing)
        names_raw = get(args, "names", nothing)
        name_raw !== nothing && names_raw !== nothing &&
            throw(ArgumentError("Specify either \"name\" or \"names\", not both."))
        if names_raw !== nothing
            names_raw isa AbstractVector ||
                throw(ArgumentError("\"names\" must be an array of registered uncertainty object names."))
            policies = CausalDynamics.JointUncertainty[
                _resolve_uncertainty_object(session, string(n)) for n in names_raw
            ]
            return compare_policies_workbench(policies; level)
        end
        name_str = name_raw === nothing ? nothing : string(name_raw)
        u = _resolve_uncertainty_object(session, name_str)
        return compare_policies_workbench(u; level)
    end
    throw(ArgumentError("Unknown workbench tool \"$name\"."))
end

function _resolve_uncertainty_object(session::WorkbenchAgentSession, name::Union{Nothing, AbstractString})
    objs = session.uncertainty_objects
    if name === nothing
        length(objs) == 1 || throw(ArgumentError(
            isempty(objs) ? "No uncertainty objects registered in this WorkbenchAgentSession." :
            "Multiple uncertainty objects registered; specify \"name\" ($(join(sort!(collect(keys(objs))), ", "))).",
        ))
        u = first(values(objs))
    else
        key = strip(string(name))
        haskey(objs, key) || throw(ArgumentError("Unknown uncertainty object \"$key\"."))
        u = objs[key]
    end
    u isa CausalDynamics.JointUncertainty ||
        throw(ArgumentError("Registered object is not a CausalDynamics.JointUncertainty."))
    return u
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
