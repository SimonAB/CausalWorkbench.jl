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

"""
    workbench_simulation_payload(state::DAGState, T::Int, config::AbstractDict) -> NamedTuple

Run `simulate_workbench` from a JSON-friendly `config` dict (`kind`, `variable`,
`onset_time`, `value`, `unit_idx`, `n_draws`, `seed`) and return a serialisable
payload (or clean `error` message).
"""
function workbench_simulation_payload(
    state::DAGState,
    T::Int,
    config::AbstractDict = Dict{String, Any}(),
)
    try
        kind_raw = _cfg_get(config, "kind", "none")
        kind_raw isa Union{Symbol, AbstractString} ||
            throw(ArgumentError("kind must be a String or Symbol, got $(typeof(kind_raw))."))
        kind = Symbol(lowercase(strip(string(kind_raw))))
        var_raw = _cfg_get(config, "variable", "")
        var_raw isa Union{Symbol, AbstractString} ||
            throw(ArgumentError("variable must be a String or Symbol, got $(typeof(var_raw))."))
        var_str = strip(string(var_raw))
        default_var = !isempty(state.query.exposure) ? Symbol(first(state.query.exposure).value) :
            (!isempty(state.semantics.order) ? Symbol(first(state.semantics.order).value) : :_)
        var = isempty(var_str) ? default_var : Symbol(var_str)
        onset = _parse_int_field(_cfg_get(config, "onset_time", 0), "onset_time")
        val = _parse_float_field(_cfg_get(config, "value", 0.0), "value")
        unit_idx = _parse_int_field(_cfg_get(config, "unit_idx", 1), "unit_idx")
        n_draws = _parse_int_field(_cfg_get(config, "n_draws", 250), "n_draws")
        seed = _parse_int_field(_cfg_get(config, "seed", 42), "seed")

        iv = ExecutableIntervention(kind, var, onset, val)
        sim = simulate_workbench(state, T; intervention = iv, n_draws, seed, unit_idx)
        return (;
            horizon = sim.horizon,
            n_draws = sim.n_draws,
            seed = sim.seed,
            unit_idx = sim.unit_idx,
            intervention = (;
                kind = string(iv.kind),
                variable = string(iv.variable),
                onset_time = iv.onset_time,
                value = iv.value,
            ),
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
`do(·)` / LMTP shift controls, shared-`U` unit counterfactuals, and Tufte
small-multiple sparklines per variable.
"""
function simulation_panel(initial_horizon::Int = 3)
    0 <= initial_horizon <= 20 || throw(ArgumentError("initial_horizon must lie in 0:20."))
    script = Bonito.JSCode([Bonito.JSString(read(joinpath(WORKBENCH_ASSETS, "simulation_panel.js"), String))])
    return function (session, studio, commands, responses)
        sim_config = Observable(Bonito.JSON.json(Dict(
            "horizon" => initial_horizon,
            "kind" => "do",
            "variable" => isempty(studio.state.query.exposure) ? "" : first(studio.state.query.exposure).value,
            "onset_time" => 0,
            "value" => 1.0,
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
                mountSimulationPanel(element, $(sim_config), $(sim_payload), $(responses));
            }
        """)
        return host
    end
end
