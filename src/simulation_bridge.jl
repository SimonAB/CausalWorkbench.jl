# SPDX-License-Identifier: MIT

"""
    NodeMechanism(; intercept=0.0, weights=Dict{Symbol,Float64}(), noise_sd=0.35, link=:linear)

Parametric structural mechanism attached to a variable in `DAGState` metadata
for deterministic observational, interventional (`do`), and shared-`U`
counterfactual simulation. Supported links: `:linear`, `:tanh`, `:softplus`.
"""
struct NodeMechanism
    intercept::Float64
    weights::Dict{Symbol, Float64}
    noise_sd::Float64
    link::Symbol

    function NodeMechanism(
        intercept::Real,
        weights::AbstractDict,
        noise_sd::Real,
        link::Symbol,
    )
        intercept isa Bool && throw(ArgumentError("intercept must be numeric, not Bool."))
        noise_sd isa Bool && throw(ArgumentError("noise_sd must be numeric, not Bool."))
        b0 = Float64(intercept)
        sd = Float64(noise_sd)
        isfinite(b0) || throw(ArgumentError("intercept must be finite."))
        (isfinite(sd) && sd >= 0.0) || throw(ArgumentError("noise_sd must be finite and ≥ 0."))
        link in (:linear, :tanh, :softplus) ||
            throw(ArgumentError("link must be :linear, :tanh, or :softplus, got $(repr(link))."))
        w = Dict{Symbol, Float64}()
        for (k, v) in weights
            v isa Bool && throw(ArgumentError("weight for :$k must be numeric, not Bool."))
            fv = Float64(v)
            isfinite(fv) || throw(ArgumentError("weight for :$k must be finite."))
            w[Symbol(k)] = fv
        end
        return new(b0, w, sd, link)
    end
end

NodeMechanism(;
    intercept::Real = 0.0,
    weights::AbstractDict = Dict{Symbol, Float64}(),
    noise_sd::Real = 0.35,
    link::Symbol = :linear,
) = NodeMechanism(intercept, weights, noise_sd, link)

function DAGMakie._julia_literal(m::NodeMechanism)
    entries = sort!(collect(m.weights); by = first)
    pairs = ["$(repr(k)) => $(repr(v))" for (k, v) in entries]
    return "CausalWorkbench.NodeMechanism(; intercept=$(repr(m.intercept)), weights=Dict{Symbol,Float64}($(join(pairs, ", "))), noise_sd=$(repr(m.noise_sd)), link=$(repr(m.link)))"
end

function _parse_float_field(val, name::String)
    val isa Bool && throw(ArgumentError("$name must be numeric, not Bool."))
    if val isa Real
        f = Float64(val)
    elseif val isa AbstractString
        f = tryparse(Float64, strip(val))
        f === nothing && throw(ArgumentError("$name could not be parsed as Float64: $(repr(val))."))
    else
        throw(ArgumentError("$name must be numeric, got $(typeof(val))."))
    end
    isfinite(f) || throw(ArgumentError("$name must be finite."))
    return f
end

function _parse_mechanism(meta::AbstractDict)
    raw = get(meta, :mechanism, nothing)
    raw === nothing && return NodeMechanism()
    raw isa NodeMechanism && return raw
    if raw isa AbstractDict
        intercept = haskey(raw, :intercept) ? _parse_float_field(raw[:intercept], "intercept") :
            haskey(raw, "intercept") ? _parse_float_field(raw["intercept"], "intercept") : 0.0
        noise_sd = haskey(raw, :noise_sd) ? _parse_float_field(raw[:noise_sd], "noise_sd") :
            haskey(raw, "noise_sd") ? _parse_float_field(raw["noise_sd"], "noise_sd") : 0.35
        link_raw = haskey(raw, :link) ? raw[:link] : get(raw, "link", :linear)
        link = link_raw isa Symbol ? link_raw :
            link_raw isa AbstractString ? Symbol(lowercase(strip(link_raw))) :
            throw(ArgumentError("link must be Symbol or String."))
        weights_raw = haskey(raw, :weights) ? raw[:weights] : get(raw, "weights", Dict{Symbol, Float64}())
        weights_raw isa AbstractDict || throw(ArgumentError("weights must be a dictionary."))
        weights = Dict{Symbol, Float64}()
        for (k, v) in weights_raw
            weights[Symbol(k)] = _parse_float_field(v, "weight[:$k]")
        end
        return NodeMechanism(intercept, weights, noise_sd, link)
    end
    throw(ArgumentError("Unsupported mechanism specification of type $(typeof(raw))."))
end

@inline function _apply_link(link::Symbol, η::Float64)
    if link === :linear
        return η
    elseif link === :tanh
        return tanh(η)
    else
        # Numerically stable softplus: log(1 + exp(η))
        return η > 30.0 ? η : log1p(exp(η))
    end
end

"""
    ExecutableIntervention(kind, variable, onset_time, value)

Executable intervention applied during dynamical simulation (distinct from
graphical `Preview do(·)` display surgery):
- `kind === :none`: observational baseline only
- `kind === :do`: hard intervention `do(variable[t] = value)` for all `t >= onset_time`
- `kind === :shift`: LMTP additive shift `variable[t] ← variable_nat[t] + value` for all `t >= onset_time`
"""
struct ExecutableIntervention
    kind::Symbol
    variable::Symbol
    onset_time::Int
    value::Float64

    function ExecutableIntervention(kind::Symbol, variable::Symbol, onset_time::Integer, value::Real)
        kind in (:none, :do, :shift) ||
            throw(ArgumentError("Intervention kind must be :none, :do, or :shift, got $(repr(kind))."))
        onset_time isa Bool && throw(ArgumentError("onset_time must be an integer, not Bool."))
        t0 = Int(onset_time)
        t0 >= 0 || throw(ArgumentError("onset_time must be ≥ 0, got $t0."))
        v = _parse_float_field(value, "value")
        return new(kind, variable, t0, v)
    end
end

ExecutableIntervention() = ExecutableIntervention(:none, :_, 0, 0.0)

function _active_intervention(ivs::Vector{ExecutableIntervention}, t::Int)
    best = nothing
    for iv in ivs
        iv.onset_time <= t || continue
        if best === nothing || iv.onset_time >= best.onset_time
            best = iv
        end
    end
    return best
end

"""
    simulate_workbench(state::DAGState, T::Int; intervention=ExecutableIntervention(),
        n_draws=200, seed=42, unit_idx=1)

Run deterministic observational, interventional, and shared-`U` counterfactual
(Abduction–Action–Prediction) simulations on the unrolled temporal DAG over
`t = 0:T`. Accepts a single `ExecutableIntervention` or a
`Vector{ExecutableIntervention}`. The most recent onset governs each variable
and the last entry wins ties. A single node with no time index is evaluated
once, at its support onset. Unknown targets are rejected. Nodes outside the
intervention targets and their descendants remain invariant under shared noise.
"""
function simulate_workbench(
    state::DAGState,
    T::Int;
    intervention::Union{ExecutableIntervention, AbstractVector{ExecutableIntervention}} = ExecutableIntervention(),
    n_draws::Int = 200,
    seed::Int = 42,
    unit_idx::Int = 1,
)
    1 <= n_draws <= 5000 || throw(ArgumentError("n_draws must lie in 1:5000, got $n_draws."))
    1 <= unit_idx <= n_draws || throw(ArgumentError("unit_idx must lie in 1:$n_draws, got $unit_idx."))

    unrolled = unroll_state(state, T)
    onsets = Dict(nd.name => nd.onset_time for nd in unrolled.spec.nodes)
    interventions_by_node = Dict{Symbol, Vector{ExecutableIntervention}}()
    schedule = intervention isa ExecutableIntervention ? (intervention,) : intervention
    for iv in schedule
        iv.kind === :none && continue
        haskey(onsets, iv.variable) || throw(ArgumentError("Unknown intervention target :$(iv.variable)."))
        push!(get!(() -> ExecutableIntervention[], interventions_by_node, iv.variable), iv)
    end
    unrolling = unrolled.unrolling
    g = unrolling.graph
    nv_g = Graphs.nv(g)
    nv_g == 0 && return (;
        horizon = T, n_draws, seed, unit_idx, intervention,
        series = NamedTuple[],
        ate_at_T = nothing,
        unit_effect_at_T = nothing,
    )

    mechs = Dict{Symbol, NodeMechanism}()
    labels = Dict{Symbol, String}()
    for id in state.semantics.order
        sym = Symbol(id.value)
        nd = state.semantics.nodes[id]
        mechs[sym] = _parse_mechanism(nd.metadata)
        labels[sym] = nd.label
    end

    order = Graphs.topological_sort_by_dfs(g)
    rng = Random.MersenneTwister(seed)
    U = randn(rng, n_draws, nv_g)

    obs = zeros(Float64, n_draws, nv_g)
    cf = zeros(Float64, n_draws, nv_g)

    for v in order
        var, t = unrolling.index_node[v]
        m = mechs[var]
        parents = Graphs.inneighbors(g, v)
        parent_weights = Tuple{Int, Float64}[
            (p, get(m.weights, unrolling.index_node[p][1], 0.5)) for p in parents
        ]
        ivs = get(interventions_by_node, var, nothing)
        active_iv = ivs === nothing ? nothing : _active_intervention(ivs, t === nothing ? onsets[var] : t)
        do_target = active_iv !== nothing && active_iv.kind === :do
        shift_target = active_iv !== nothing && active_iv.kind === :shift
        b0 = m.intercept
        sd = m.noise_sd
        lnk = m.link
        iv_val = active_iv === nothing ? 0.0 : active_iv.value

        @inbounds for i in 1:n_draws
            η_obs = b0
            η_cf = b0
            for (p, w) in parent_weights
                η_obs += w * obs[i, p]
                η_cf += w * cf[i, p]
            end
            u_iv = sd * U[i, v]
            obs[i, v] = _apply_link(lnk, η_obs + u_iv)
            if do_target
                cf[i, v] = iv_val
            elseif shift_target
                cf[i, v] = _apply_link(lnk, η_cf + u_iv) + iv_val
            else
                cf[i, v] = _apply_link(lnk, η_cf + u_iv)
            end
        end
    end

    # Summarise per variable across t = 0:T for sparklines and trajectory plots
    series = NamedTuple[]
    for nd in unrolled.spec.nodes
        var = nd.name
        ts = Int[]
        obs_mean = Float64[]
        obs_q10 = Float64[]
        obs_q90 = Float64[]
        cf_mean = Float64[]
        cf_q10 = Float64[]
        cf_q90 = Float64[]
        unit_obs = Float64[]
        unit_cf = Float64[]
        max_abs_diff = 0.0

        for t in 0:T
            idx = if CausalDynamics.is_single_node(nd)
                t >= nd.onset_time ? get(unrolling.node_index, (var, nothing), nothing) : nothing
            else
                get(unrolling.node_index, (var, t), nothing)
            end
            idx === nothing && continue
            ov = view(obs, :, idx)
            cv = view(cf, :, idx)
            push!(ts, t)
            push!(obs_mean, mean(ov))
            push!(obs_q10, quantile(ov, 0.10))
            push!(obs_q90, quantile(ov, 0.90))
            push!(cf_mean, mean(cv))
            push!(cf_q10, quantile(cv, 0.10))
            push!(cf_q90, quantile(cv, 0.90))
            push!(unit_obs, ov[unit_idx])
            push!(unit_cf, cv[unit_idx])
            d = maximum(i -> abs(cv[i] - ov[i]), eachindex(cv, ov))
            d > max_abs_diff && (max_abs_diff = d)
        end

        push!(series, (;
            variable = string(var),
            label = get(labels, var, string(var)),
            times = ts,
            obs_mean, obs_q10, obs_q90,
            cf_mean, cf_q10, cf_q90,
            unit_obs, unit_cf,
            invariant = max_abs_diff == 0.0,
            max_abs_diff,
        ))
    end

    ate_at_T = nothing
    unit_effect_at_T = nothing
    if length(state.query.outcome) == 1
        out_var = Symbol(only(state.query.outcome).value)
        out_key = haskey(unrolling.node_index, (out_var, T)) ? (out_var, T) :
            haskey(unrolling.node_index, (out_var, nothing)) ? (out_var, nothing) : nothing
        if out_key !== nothing
            y_idx = unrolling.node_index[out_key]
            ate_at_T = mean(view(cf, :, y_idx) .- view(obs, :, y_idx))
            unit_effect_at_T = cf[unit_idx, y_idx] - obs[unit_idx, y_idx]
        end
    end

    return (;
        horizon = T,
        n_draws,
        seed,
        unit_idx,
        intervention,
        series,
        ate_at_T,
        unit_effect_at_T,
    )
end
