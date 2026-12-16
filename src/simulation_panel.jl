# SPDX-License-Identifier: MIT

function _cfg_get(config::AbstractDict, key::String, default)
    haskey(config, key) && return config[key]
    skey = Symbol(key)
    haskey(config, skey) && return config[skey]
    return default
end

function _parse_int_field(val, name::String)
    val isa Bool && throw(ArgumentError("$name must be an integer, not Bool."))
    if val isa Integer
        (typemin(Int) <= val <= typemax(Int)) ||
            throw(ArgumentError("$name is out of Int range: $(repr(val))."))
        return Int(val)
    elseif val isa AbstractString
        parsed = tryparse(Int, strip(val))
        parsed === nothing && throw(ArgumentError("$name could not be parsed as Int: $(repr(val))."))
        return parsed
    end
    throw(ArgumentError("$name must be an integer, got $(typeof(val))."))
end

function _parse_simulation_action(config::AbstractDict, default_var::Union{Symbol, Nothing})
    kind_raw = _cfg_get(config, "kind", "none")
    kind_raw isa Union{Symbol, AbstractString} ||
        throw(ArgumentError("kind must be a String or Symbol, got $(typeof(kind_raw))."))
    kind = Symbol(lowercase(strip(string(kind_raw))))
    var_raw = _cfg_get(config, "variable", "")
    var_raw isa Union{Symbol, AbstractString} ||
        throw(ArgumentError("variable must be a String or Symbol, got $(typeof(var_raw))."))
    var_str = default_var === nothing ? string(var_raw) : strip(string(var_raw))
    var = if !isempty(var_str)
        Symbol(var_str)
    elseif kind === :none
        something(default_var, :_)
    elseif default_var !== nothing
        default_var
    else
        throw(ArgumentError("variable is required for an executable action."))
    end
    onset = _parse_int_field(_cfg_get(config, "onset_time", 0), "onset_time")
    value = _parse_float_field(_cfg_get(config, "value", 0.0), "value")
    return ExecutableIntervention(kind, var, onset, value)
end

_simulation_action_payload(iv) = (;
    kind = string(iv.kind), variable = string(iv.variable),
    onset_time = iv.onset_time, value = iv.value,
)

function _simulation_julia_code(state, sim, schedule)
    io = IOBuffer()
    println(io, "using CausalWorkbench")
    try
        print(io, DAGMakie.to_julia_code(state))
    catch err
        err isa ArgumentError || rethrow()
        println(io, "# Supply the original Workbench DAGState as `state` before running.")
    end
    println(io, "actions = ExecutableIntervention[")
    for action in schedule
        println(io, "    ExecutableIntervention(", repr(action.kind), ", ",
            repr(action.variable), ", ", action.onset_time, ", ", repr(action.value), "),")
    end
    println(io, "]")
    println(io, "simulation = simulate_workbench(state, ", sim.horizon,
        "; intervention = actions, n_draws = ", sim.n_draws,
        ", seed = ", sim.seed, ", unit_idx = ", sim.unit_idx, ")")
    return String(take!(io))
end

"""
    workbench_simulation_payload(state::DAGState, T::Int, config::AbstractDict) -> NamedTuple

Run `simulate_workbench` from a JSON-friendly configuration. Set `actions` to an
ordered array of objects with `kind`, `variable`, `onset_time` and `value`.
An empty array compares the observational regime with itself. Legacy top-level
action fields still specify a single action when `actions` is absent. Optional
simulation settings are `unit_idx`, `n_draws` and `seed`.
"""
function workbench_simulation_payload(
    state::DAGState,
    T::Int,
    config::AbstractDict = Dict{String, Any}(),
)
    targets = [(; id = string(id.value), label = state.semantics.nodes[id].label)
        for id in state.semantics.order]
    try
        default_var = !isempty(state.query.exposure) ? Symbol(first(state.query.exposure).value) :
            (!isempty(state.semantics.order) ? Symbol(first(state.semantics.order).value) : :_)
        raw_schedule = _cfg_get(config, "actions", missing)
        if ismissing(raw_schedule)
            intervention = _parse_simulation_action(config, default_var)
            schedule = [intervention]
        else
            raw_schedule isa AbstractVector || throw(ArgumentError("actions must be an array."))
            schedule = ExecutableIntervention[]
            for (index, action) in enumerate(raw_schedule)
                action isa AbstractDict || throw(ArgumentError("Action $index must be an object."))
                push!(schedule, _parse_simulation_action(action, nothing))
            end
            intervention = schedule
        end
        unit_idx = _parse_int_field(_cfg_get(config, "unit_idx", 1), "unit_idx")
        n_draws = _parse_int_field(_cfg_get(config, "n_draws", 250), "n_draws")
        seed = _parse_int_field(_cfg_get(config, "seed", 42), "seed")

        sim = simulate_workbench(state, T; intervention, n_draws, seed, unit_idx)
        return (;
            horizon = sim.horizon,
            n_draws = sim.n_draws,
            seed = sim.seed,
            unit_idx = sim.unit_idx,
            intervention = _simulation_action_payload(
                isempty(schedule) ? ExecutableIntervention() : first(schedule)),
            actions = _simulation_action_payload.(schedule),
            julia_code = _simulation_julia_code(state, sim, schedule),
            targets,
            series = sim.series,
            ate_at_T = sim.ate_at_T,
            unit_effect_at_T = sim.unit_effect_at_T,
            error = nothing,
        )
    catch err
        err isa ArgumentError || rethrow()
        return (;
            horizon = T,
            n_draws = 0,
            seed = 42,
            unit_idx = 1,
            intervention = (; kind = "none", variable = "", onset_time = 0, value = 0.0),
            actions = NamedTuple[],
            julia_code = nothing,
            targets,
            series = NamedTuple[],
            ate_at_T = nothing,
            unit_effect_at_T = nothing,
            error = sprint(showerror, err),
        )
    end
end

"""
    simulation_panel(initial_horizon::Int = 3)

Return a `DAGMakie` studio side-panel constructor rendering executable
`do(·)` / LMTP shift schedules, shared-`U` unit counterfactuals, and
small-multiple sparklines per variable.
"""
function simulation_panel(initial_horizon::Int = 3)
    0 <= initial_horizon <= 20 || throw(ArgumentError("initial_horizon must lie in 0:20."))
    script = Bonito.JSCode([Bonito.JSString(read(joinpath(WORKBENCH_ASSETS, "simulation_panel.js"), String))])
    return function (session, studio, commands, responses)
        sim_config = Observable(Bonito.JSON.json(Dict(
            "horizon" => initial_horizon,
            "actions" => isempty(studio.state.semantics.order) ? [] : [Dict(
                "kind" => "do",
                "variable" => first(isempty(studio.state.query.exposure) ?
                    studio.state.semantics.order : studio.state.query.exposure).value,
                "onset_time" => 0,
                "value" => 1.0,
            )],
            "unit_idx" => 1,
        )))
        last_sem_rev = Ref(studio.state.semantic_revision)
        sim_payload = Observable(Bonito.JSON.json(
            workbench_simulation_payload(studio.state, initial_horizon, Bonito.JSON.parse(sim_config[]))
        ))
        refresh() = begin
            last_sem_rev[] = studio.state.semantic_revision
            cfg = Bonito.JSON.parse(sim_config[])
            h_raw = get(cfg, "horizon", initial_horizon)
            T = h_raw isa Integer && !(h_raw isa Bool) ? Int(h_raw) : initial_horizon
            sim_payload[] = Bonito.JSON.json(workbench_simulation_payload(studio.state, T, cfg))
        end
        on(session, sim_config) do _
            refresh()
        end
        on(session, responses) do _
            studio.state.semantic_revision == last_sem_rev[] && return
            refresh()
        end
        host = DOM.div()
        Bonito.onload(session, host, js"""
            (element) => {
                $(script)
                mountSimulationPanel(element, $(sim_config), $(sim_payload));
            }
        """)
        return host
    end
end
