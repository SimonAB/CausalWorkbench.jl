# SPDX-License-Identifier: MIT
"""
    DynamicWorkbenchSession(model; partition=[], retained=[], observation_times=[], query=nothing, julia_code="")

Hold an experimental dynamic model and its inspected representations, simulation
and checked proof. `julia_code` is the explicit model-construction script used
for export; Julia closures cannot be reconstructed from printed values.
"""
mutable struct DynamicWorkbenchSession
    model::Any
    partition::Vector{Float64}
    retained::Vector{Symbol}
    observation_times::Vector{Float64}
    query::Any
    proof::Any
    simulation::Any
    rule_check::Any
    revision::UInt
    proof_revision::UInt
    julia_code::String
    obligations::Vector{Any}
    simulation_code::String
end
function DynamicWorkbenchSession(model; partition=[], retained=[], observation_times=[], query=nothing, julia_code="")
    isdefined(CausalDynamics, :path_graph) || throw(ArgumentError("This CausalDynamics version has no dynamic model API."))
    return DynamicWorkbenchSession(model, Float64.(partition), Symbol.(retained),
        Float64.(observation_times), query, nothing, nothing, nothing, 0, 0, String(julia_code), Any[], "")
end

_dynamic_call(name, args...; kwargs...) = isdefined(CausalDynamics, name) ?
    getproperty(CausalDynamics, name)(args...; kwargs...) :
    throw(ArgumentError("CausalDynamics.$name is unavailable in this version."))

# Public-field records retain evidence and theorem details without serialising closures.
function _dynamic_record(x)
    x === nothing && return nothing
    x isa UInt64 && return string(x)
    x isa Union{AbstractString,Number,Bool} && return x
    x isa Symbol && return String(x)
    x isa Function && return string(x)
    x isa Union{AbstractArray,Tuple} && return [_dynamic_record(v) for v in x]
    x isa AbstractDict && return Dict(string(k)=>_dynamic_record(v) for (k,v) in x)
    return Dict(string(k)=>_dynamic_record(getproperty(x,k)) for k in propertynames(x))
end

function _dynamic_script(s, stale)
    isempty(s.julia_code) && return ""
    io = IOBuffer()
    println(io, s.julia_code)
    println(io, "using CausalDynamics, Random")
    println(io, "partition = ", repr(s.partition), "\nretained = ", repr(s.retained),
            "\nobservation_times = ", repr(s.observation_times))
    if s.query !== nothing
        q = s.query
        println(io, "query = PathEffectQuery(outcome=", repr(q.outcome),
                ", intervention=", repr(q.intervention), ", conditioning=", repr(q.conditioning),
                ", interval=", repr(q.interval), ", value=", repr(q.value), ")")
        println(io, "obligations = PathObligation[]")
        for o in s.obligations
            println(io, "push!(obligations, PathObligation(", repr(o.key), "; state=", repr(o.state),
                    ", justification=", repr(o.justification), ", source=", repr(o.source),
                    ", scope=", repr(o.scope), "))")
        end
        if !stale && s.proof !== nothing
            println(io, "proof = derive_do_formula(model, query; obligations)")
            println(io, "certificate = replay_derivation(model, proof; obligations)")
        end
    end
    print(io, s.simulation_code)
    return String(take!(io))
end

function _dynamic_graph_record(pg)
    components = strongly_connected_components(pg.directed)
    return (; kind=string(pg.kind), fingerprint=string(pg.fingerprint),
        nodes=[(; index=i, label=string(pg.labels[i]), referent=string(something(n.referent_id,n.name)),
            representation=string(n.value_representation)) for (i,n) in enumerate(pg.nodes)],
        edges=[(; src=src(e), dst=dst(e), kind="directed") for e in edges(pg.directed)],
        bidirected=[(; src=a,dst=b,kind="bidirected") for (a,b) in pg.bidirected], components)
end

"""
    dynamic_model_payload(session)

Return serialisable model, representation, intervention and proof views. Proofs
are replayed against the current model before display; stale proofs are hidden.
"""
function dynamic_model_payload(s::DynamicWorkbenchSession)
    views = Dict{String,Any}("process"=>_dynamic_graph_record(_dynamic_call(:path_graph,s.model)))
    for (key, action, argument) in (("split",:time_split,s.partition),
        ("sampled",:subsample,s.observation_times), ("marginal",:marginalise,isempty(s.retained) ? Symbol[] : setdiff(s.model.names,s.retained)))
        isempty(argument) && continue
        views[key] = _dynamic_graph_record(_dynamic_call(:path_graph,_dynamic_call(action,s.model,argument)))
    end
    stale = s.proof !== nothing && (s.proof_revision != s.revision ||
        (s.proof.query.interval === nothing && s.proof.initial.domain.graph_hash !=
            _dynamic_call(:path_graph,s.model).fingerprint))
    replay = s.proof === nothing || stale ? nothing : _dynamic_call(:replay_derivation,s.model,s.proof; obligations=s.obligations)
    return (; revision=s.revision, model=_dynamic_record(s.model), views, query=_dynamic_record(s.query), assumptions=_dynamic_record(s.obligations),
        intervention=_dynamic_record(s.simulation), proof=stale ? nothing : _dynamic_record(s.proof),
        rule_check=_dynamic_record(s.rule_check), replay=_dynamic_record(replay), evidence_status=replay === nothing ? "unverified" : string(_dynamic_call(:certificate_status,replay)), stale, julia_code=_dynamic_script(s,stale),
        execution="New numerical execution requires a live Julia session.")
end

"""
    dynamic_model_command!(session, action; kwargs...)

Delegate `:search`, `:rule`, `:replay` and shared-noise `:simulate` to
CausalDynamics. `:update` replaces a model or partition and invalidates proofs.
"""
function dynamic_model_command!(s::DynamicWorkbenchSession, action::Symbol; kwargs...)
    if action === :update
        haskey(kwargs,:model) && (s.julia_code = get(kwargs,:julia_code,""))
        s.model = get(kwargs,:model,s.model)
        s.partition = Float64.(get(kwargs,:partition,s.partition))
        s.retained = Symbol.(get(kwargs,:retained,s.retained))
        s.observation_times = Float64.(get(kwargs,:observation_times,s.observation_times))
        s.query = get(kwargs,:query,s.query)
        s.revision += 1
        s.simulation = nothing
        s.simulation_code = ""
        s.rule_check = nothing
        empty!(s.obligations)
    elseif action === :assume
        s.proof !== nothing && s.proof_revision == s.revision ||
            throw(ArgumentError("Search again before documenting a premise."))
        item = s.proof.certificate.obligations[kwargs[:index]]
        evidence = _dynamic_call(:PathObligation,item.key; state=:assumed, scope=item.scope,
                                 justification=kwargs[:justification], source=kwargs[:source])
        filter!(o -> !(o.key == item.key && o.scope == item.scope), s.obligations)
        push!(s.obligations,evidence)
        s.revision += 1
        s.rule_check = nothing
    elseif action === :search
        options = (; obligations=s.obligations, kwargs...)
        proof = _dynamic_call(:derive_do_formula,s.model,s.query; options...)
        s.obligations = Any[options.obligations...]
        s.proof = proof
        s.rule_check = nothing
        s.proof_revision = s.revision
    elseif action === :rule
        s.rule_check = _dynamic_call(:check_do_rule,s.model,s.query,kwargs[:rule]; obligations=s.obligations)
        return s.rule_check
    elseif action === :replay
        s.proof === nothing && throw(ArgumentError("No proof is available."))
        s.proof_revision == s.revision || throw(ArgumentError("Proof is stale; repeat the derivation."))
        s.rule_check = nothing
        return _dynamic_call(:replay_derivation,s.model,s.proof; obligations=s.obligations)
    elseif action === :simulate
        seed = get(kwargs,:seed,37)
        options = get(kwargs,:solver_kwargs,(;))
        factual = _dynamic_call(:solve_dscm,s.model; merge((rng=MersenneTwister(seed),),options)...)
        alternative = _dynamic_call(:solve_dscm,s.model; replay=factual.replay,
            interventions=get(kwargs,:interventions,()),get(kwargs,:solver_kwargs,(;))...)
        actions = get(kwargs,:interventions,())
        s.simulation_code = if isempty(options) && actions isa Tuple &&
                all(a -> a isa CausalDynamics.DoPin, actions)
            pins = join(["do_pin($(repr(a.variable)), $(repr(a.value)))" for a in actions], ", ")
            "factual = solve_dscm(model; rng=MersenneTwister($(repr(seed))))\n" *
            "alternative = solve_dscm(model; replay=factual.replay, interventions=[$pins])"
        else
            get(kwargs,:simulation_code,"# Supply the intervention and solver options to reproduce this comparison.")
        end
        pins = actions isa Tuple || actions isa AbstractVector ?
            [(; variable=string(a.variable), value=a.value) for a in actions if a isa CausalDynamics.DoPin] : []
        s.simulation = (; pins, factual=(; t=factual.t,values=[collect(row) for row in eachrow(factual.values)],names=factual.names,diagnostics=factual.diagnostics),
            alternative=(;t=alternative.t,values=[collect(row) for row in eachrow(alternative.values)],names=alternative.names,diagnostics=alternative.diagnostics),
            coupling="Shared replayable exogenous randomness")
    else
        throw(ArgumentError("Unknown dynamic model action: $action"))
    end
    return dynamic_model_payload(s)
end

"""
    dynamic_model_panel(session)

Return a live studio panel for the four linked dynamic causal model views.
"""
function dynamic_model_panel(s::DynamicWorkbenchSession)
    script = Bonito.JSCode([Bonito.JSString(read(joinpath(WORKBENCH_ASSETS,"dynamic_panel.js"),String))])
    return function (session, studio, commands, responses)
        payload = Observable(Bonito.JSON.json(dynamic_model_payload(s)))
        request = Observable("")
        last_revision = Ref(studio.state.semantic_revision)
        on(session,responses) do _
            if studio.state.semantic_revision != last_revision[]
                last_revision[] = studio.state.semantic_revision
                dynamic_model_command!(s,:update)
                payload[] = Bonito.JSON.json(dynamic_model_payload(s))
            end
        end
        on(session,request) do raw
            isempty(raw) && return
            try
                msg = Bonito.JSON.parse(raw)
                action = Symbol(msg["action"])
                if action === :query
                    q = _dynamic_call(:PathEffectQuery; outcome=Symbol(msg["outcome"]), intervention=Symbol(msg["intervention"]))
                    dynamic_model_command!(s,:update;query=q)
                elseif action === :assume
                    dynamic_model_command!(s,:assume; index=Int(msg["index"]),
                        justification=String(msg["justification"]),source=String(msg["source"]))
                elseif action === :rule
                    dynamic_model_command!(s,:rule;rule=Int(msg["rule"]))
                elseif action === :simulate
                    iv = _dynamic_call(:do_pin,Symbol(msg["target"]),Float64(msg["value"]))
                    dynamic_model_command!(s,action;interventions=(iv,))
                elseif action in (:search,:replay)
                    dynamic_model_command!(s,action)
                else
                    throw(ArgumentError("Unknown panel action"))
                end
                payload[] = Bonito.JSON.json(dynamic_model_payload(s))
            catch err
                payload[] = Bonito.JSON.json((;dynamic_model_payload(s)...,error=sprint(showerror,err)))
            end
        end
        host = DOM.div()
        Bonito.onload(session,host,js"""(element)=> { $(script); mountDynamicPanel(element,$(payload),$(request)); }""")
        return DOM.div(DOM.style(read(joinpath(WORKBENCH_ASSETS,"workspace.css"),String)), host)
    end
end

"""
    export_dynamic_widget(session)

Return self-contained HTML for inspection of precomputed representations and
proof steps. The embedded record preserves conditional and discharged evidence;
new computation requires the live Julia panel.
"""
function export_dynamic_widget(s::DynamicWorkbenchSession)
    data = _escape_script_json(Bonito.JSON.json(dynamic_model_payload(s)))
    script = read(joinpath(WORKBENCH_ASSETS,"dynamic_panel.js"),String)
    css = read(joinpath(WORKBENCH_ASSETS,"workspace.css"),String)
    return "<style>" * css * "</style><div class=\"cw-dynamic-static\"></div><script>(function(){const root=document.currentScript.previousElementSibling;" *
        script * "; mountDynamicPanel(root," * data * ",null);})();</script>"
end

"""
    causal_workbench(session::DynamicWorkbenchSession; port=8091)

Launch the live dynamic model panel in the existing Workbench drawer. The graph
canvas is an inspection view; editing its structure invalidates the proof and
does not silently rewrite executable mechanisms.
"""
function causal_workbench(s::DynamicWorkbenchSession; port::Int=8091)
    pg = _dynamic_call(:path_graph,s.model)
    state = DAGState(;graph_kind=:digraph)
    for (i,label) in enumerate(pg.labels)
        node = pg.nodes[i]
        apply_command!(state,AddNode(NodeID(string(label)),string(label);
            position=(Float64(i),0.0),metadata=Dict(:referent_id=>node.referent_id,
                :value_representation=>node.value_representation)))
    end
    for e in edges(pg.directed)
        apply_command!(state,AddEdge(NodeID(string(pg.labels[src(e)])),NodeID(string(pg.labels[dst(e)]));lag=0))
    end
    drawer = workbench_drawer_panel(;initial_open=true,dynamic_model=s)
    return dag_studio(state;port,panels=[drawer],title="Dynamic causal models")
end
