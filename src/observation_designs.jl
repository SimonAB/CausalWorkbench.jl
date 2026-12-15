# SPDX-License-Identifier: MIT

const _OBSERVATION_DESIGN_ORDER = (
    :random_per_visit,
    :common_panel,
    :preferential_positive,
    :mnar_violation,
)

_design_logistic(x::Real) = inv(1.0 + exp(-Float64(x)))

function _validate_design_summary_inputs(n::Int, visits::Int, budget::Int, budget_mode::Symbol)
    n > 0 || throw(ArgumentError("n must be positive."))
    visits >= 2 || throw(ArgumentError("visits must be at least 2 (baseline plus follow-up)."))
    budget >= 0 || throw(ArgumentError("budget must be non-negative."))
    budget_mode in (:expected, :exact) ||
        throw(ArgumentError("budget_mode must be :expected or :exact."))
    followup_visits = visits - 1
    if budget_mode === :exact
        per_followup = round(Int, budget / followup_visits)
        per_followup <= n ||
            throw(ArgumentError("Exact follow-up sample size $per_followup exceeds cohort size n=$n."))
    end
    return followup_visits
end

function _validate_design_selection(designs)
    selected = collect(Symbol, designs)
    for d in selected
        d in _OBSERVATION_DESIGN_ORDER ||
            throw(ArgumentError("Unknown observation design :$d; choose from $(_OBSERVATION_DESIGN_ORDER)."))
    end
    return selected
end

"""
    observation_design_summary(; n=100, visits=5, budget=200, budget_mode=:expected)

Summarise the sampling geometry, expected paired follow-up observations, and
inference eligibility for passive measurement designs over `n` subjects and
`visits` scheduled visits (baseline observed in all `n` subjects, plus `budget`
additional follow-up reference tests across `visits - 1` follow-up visits).

Returns a `NamedTuple` keyed by `:random_per_visit`, `:common_panel`,
`:preferential_positive`, and `:mnar_violation`.

- `:random_per_visit`: independent selection at each follow-up visit. With
  marginal probability ``p = \\min(1, \\mathrm{expected\\_per\\_followup} / n)``,
  any two follow-up visits share ``n p^2`` expected paired observations (25.0
  for `n = 100`, `budget = 200`, `visits = 5`).
- `:common_panel`: one selection event at baseline kept across all follow-up
  visits, giving ``n p`` expected paired observations (50.0 for `n = 100`,
  `budget = 200`, `visits = 5`). Because a single panel selection induces
  dependence across a subject's follow-ups, repeated visit-wise weighting is
  blocked (`inference_supported = false`).
- `:preferential_positive`: sequential MAR selection favouring retesting after a
  recorded positive, calibrated to match `budget` in expectation while clamping
  recording probabilities to ``[0.05, 0.95]``. Expected pair counts depend on
  disease dynamics and pilot calibration (`nothing`).
- `:mnar_violation`: unrecorded current infection alters true recording
  (`+1.5 * y_true` in the logit) while working probabilities omit it,
  violating sequential MAR (`mar_violated = true`).

When `budget_mode === :exact`, fixed-size sampling without replacement induces
between-subject dependence, so `inference_supported = false` for every design
until design-aware variance estimation is implemented.
"""
function observation_design_summary(;
    n::Int = 100,
    visits::Int = 5,
    budget::Int = 200,
    budget_mode::Symbol = :expected,
)
    followup_visits = _validate_design_summary_inputs(n, visits, budget, budget_mode)
    expected_per_followup = budget / followup_visits
    p_marginal = budget_mode === :exact ?
        min(1.0, round(Int, expected_per_followup) / n) :
        min(1.0, expected_per_followup / n)
    positivity_ok = 0.0 < p_marginal < 1.0

    summaries = map(_OBSERVATION_DESIGN_ORDER) do design
        expected_pairs = if design === :random_per_visit
            n * p_marginal^2
        elseif design === :common_panel
            n * p_marginal
        else
            nothing
        end
        mar_violated = design === :mnar_violation

        inference_supported, note = if budget_mode === :exact
            false,
            "Exact budget mode samples fixed counts without replacement, inducing between-subject dependence; restricted to design summaries until design-aware variance estimation exists."
        elseif design === :common_panel
            false,
            "Common panel uses a single selection event at baseline across all follow-ups; repeated visit-wise weighting is blocked."
        elseif design === :random_per_visit && !positivity_ok
            false,
            "Independent per-visit sampling requires expected follow-up probability strictly between 0 and 1 for positivity."
        elseif design === :random_per_visit
            true,
            "Independent Bernoulli recording per follow-up visit; repeated visit-wise weighting is supported under sequential MAR."
        elseif design === :preferential_positive
            true,
            "Sequential MAR preferential retesting after a recorded positive, pilot-calibrated to budget with probabilities clamped to [0.05, 0.95]."
        else
            true,
            "Deliberate MNAR violation: true recording depends on unrecorded current infection (+1.5 * y_true), omitted from working probabilities (mar_violated = true)."
        end

        (;
            design,
            budget_mode,
            n,
            visits,
            followup_budget = budget,
            expected_per_followup,
            expected_pairs_between_followups = expected_pairs,
            inference_supported,
            mar_violated,
            note,
        )
    end
    return NamedTuple{_OBSERVATION_DESIGN_ORDER}(summaries)
end

function _simulate_latent_surveillance(n::Int, visits::Int, seed::Int, noise::Float64)
    rng = Random.MersenneTwister(seed)
    times = collect(0:(visits - 1))
    cdm = CausalDynamics.DiscreteTimeCDM(
        [:risk, :infection, :error];
        initialise = r -> begin
            risk = Float64(rand(r) < 0.5)
            infection = Float64(rand(r) < 0.10 + 0.20 * risk)
            (; risk, infection, error = randn(r))
        end,
        sample_noise = (r, state, j) -> (u = rand(r), error = randn(r)),
        step = (state, j, innovation, intervention) -> begin
            p = 0.12 + 0.18 * state.risk + 0.52 * state.infection
            (; risk = state.risk, infection = Float64(innovation.u < p), error = innovation.error)
        end,
    )
    bridge = CausalDynamics.ObservationBridge(
        Dict(:risk => :risk);
        measure = (state, j) -> (y = state.infection, x = state.infection + noise * state.error),
    )
    panel = CausalDynamics.simulate_observed_panel(
        cdm, n, visits;
        bridge, rng,
        baseline = [:risk], timed = [:y, :x],
    )
    # Draw sampling uniforms immediately after the CDM trajectories so that
    # subjects, latent innovations, instrument errors, and sampling uniforms are
    # strictly paired across designs, noise levels, and calibration shifts.
    U_visit = rand(rng, n, visits)
    U_panel = rand(rng, n)

    outcomes = [Symbol(:y, j) for j in 1:visits]
    oracle = reduce(hcat, (Float64.(panel.data[y]) for y in outcomes))
    risk = Float64.(panel.data[:risk])
    X = reduce(hcat, (Float64.(panel.data[Symbol(:x, j)]) for j in 1:visits))

    truth = Float64[0.20]
    for _ in 2:visits
        push!(truth, 0.21 + 0.52 * last(truth))
    end
    return (; times, oracle, risk, X, U_visit, U_panel, truth)
end

function _sequential_preferential_schedule(
    offset::Float64,
    risk::AbstractVector{Float64},
    oracle::AbstractMatrix{Float64},
    U_visit::AbstractMatrix{Float64},
    budget::Int,
    budget_mode::Symbol;
    mnar::Bool = false,
)
    n, visits = size(oracle)
    P_work = ones(Float64, n, visits)
    observed = trues(n, visits)
    lag_cols = [zeros(Float64, n) for _ in 1:(visits - 1)]
    per_followup = budget_mode === :exact ? round(Int, budget / (visits - 1)) : 0

    for j in 2:visits
        lag = Float64.(observed[:, j - 1] .& (oracle[:, j - 1] .== 1.0))
        lag_cols[j - 1] .= lag
        eta_work = offset .- 0.6 .+ 0.7 .* risk .+ 1.1 .* lag
        p_work = clamp.(_design_logistic.(eta_work), 0.05, 0.95)
        P_work[:, j] .= p_work
        p_true = if mnar
            clamp.(_design_logistic.(eta_work .+ 1.5 .* view(oracle, :, j)), 0.05, 0.95)
        else
            p_work
        end
        if budget_mode === :expected
            observed[:, j] .= view(U_visit, :, j) .< p_true
        else
            obs_j = falses(n)
            if per_followup > 0
                # Efraimidis-Spirakis weighted key using paired uniforms U_visit:
                # smaller U gives smaller (-log(1 - U)) / p_true, matching U < p_true.
                keys = (-log.(max.(1.0 .- view(U_visit, :, j), 1e-12))) ./ p_true
                obs_j[partialsortperm(keys, 1:per_followup)] .= true
            end
            observed[:, j] .= obs_j
        end
    end
    expected_total = sum(view(P_work, :, 2:visits))
    return (; P_work, observed, lag_cols, expected_total)
end

function _calibrate_preferential_offset(
    n::Int,
    budget::Int,
    pilot_seed::Int;
    visits::Int = 5,
    n_pilot::Int = max(n, 2000),
)
    pilot = _simulate_latent_surveillance(n_pilot, visits, pilot_seed, 0.0)
    target_per_animal = budget / n
    eval_per_animal(off) = _sequential_preferential_schedule(
        off, pilot.risk, pilot.oracle, pilot.U_visit, budget, :expected; mnar = false,
    ).expected_total / n_pilot

    lo, hi = -20.0, 20.0
    f_lo = eval_per_animal(lo)
    f_hi = eval_per_animal(hi)
    target_per_animal <= f_lo && return lo
    target_per_animal >= f_hi && return hi
    for _ in 1:50
        mid = 0.5 * (lo + hi)
        if eval_per_animal(mid) < target_per_animal
            lo = mid
        else
            hi = mid
        end
    end
    return 0.5 * (lo + hi)
end

function _build_design_scenario(
    design::Symbol,
    cohort,
    budget::Int,
    budget_mode::Symbol,
    calibration_shift::Float64,
    preferential_offset::Float64,
    summary_entry,
)
    n, visits = size(cohort.oracle)
    outcomes = [Symbol(:y, j) for j in 1:visits]
    predictions = [Symbol(:pred, j) for j in 1:visits]
    probabilities = [Symbol(:p, j) for j in 1:visits]

    P = ones(Float64, n, visits)
    observed = trues(n, visits)
    lag_cols = [zeros(Float64, n) for _ in 1:(visits - 1)]

    if design === :random_per_visit
        p_target = budget_mode === :exact ?
            min(1.0, round(Int, budget / (visits - 1)) / n) :
            min(1.0, budget / ((visits - 1) * n))
        per_followup = budget_mode === :exact ? round(Int, budget / (visits - 1)) : 0
        for j in 2:visits
            P[:, j] .= p_target
            if budget_mode === :expected
                observed[:, j] .= view(cohort.U_visit, :, j) .< p_target
            else
                obs_j = falses(n)
                if per_followup > 0
                    obs_j[partialsortperm(view(cohort.U_visit, :, j), 1:per_followup)] .= true
                end
                observed[:, j] .= obs_j
            end
            lag_cols[j - 1] .= Float64.(observed[:, j - 1] .& (cohort.oracle[:, j - 1] .== 1.0))
        end
    elseif design === :common_panel
        p_target = budget_mode === :exact ?
            min(1.0, round(Int, budget / (visits - 1)) / n) :
            min(1.0, budget / ((visits - 1) * n))
        panel_obs = if budget_mode === :expected
            cohort.U_panel .< p_target
        else
            per_followup = round(Int, budget / (visits - 1))
            sel = falses(n)
            if per_followup > 0
                sel[partialsortperm(cohort.U_panel, 1:per_followup)] .= true
            end
            sel
        end
        for j in 2:visits
            P[:, j] .= p_target
            observed[:, j] .= panel_obs
            lag_cols[j - 1] .= Float64.(observed[:, j - 1] .& (cohort.oracle[:, j - 1] .== 1.0))
        end
    else
        sched = _sequential_preferential_schedule(
            preferential_offset, cohort.risk, cohort.oracle, cohort.U_visit,
            budget, budget_mode; mnar = (design === :mnar_violation),
        )
        P .= sched.P_work
        observed .= sched.observed
        lag_cols = sched.lag_cols
    end

    data = DataFrame(animal = collect(1:n), risk = copy(cohort.risk))
    histories = Vector{Symbol}[]
    for j in 1:visits
        xj = Symbol(:x, j)
        x_vals = copy(view(cohort.X, :, j))
        data[!, xj] = x_vals
        data[!, predictions[j]] = _design_logistic.(3.0 .* (x_vals .- 0.25) .+ calibration_shift)
        data[!, probabilities[j]] = copy(view(P, :, j))
        if j == 1
            push!(histories, Symbol[])
        else
            lag = Symbol(:recorded_positive, j - 1)
            data[!, lag] = lag_cols[j - 1]
            if design in (:preferential_positive, :mnar_violation)
                push!(histories, [:risk, lag])
            else
                push!(histories, Symbol[])
            end
        end
        data[!, outcomes[j]] = CausalDynamics.apply_observation_mask(
            view(cohort.oracle, :, j), view(observed, :, j),
        )
    end

    mask = CausalDynamics.observation_mask(
        Dict(y => data[!, y] for y in outcomes);
        columns = outcomes, time_indexed = true,
    )
    realised_followup_cost = Int(sum(view(mask.observed, :, 2:visits)))

    node_map = Dict{Tuple{NodeID, Float64}, Symbol}()
    for (j, t) in enumerate(cohort.times)
        tf = Float64(t)
        node_map[(NodeID("Y"), tf)] = outcomes[j]
        node_map[(NodeID("X"), tf)] = Symbol(:x, j)
        node_map[(NodeID("analysis:prediction"), tf)] = predictions[j]
    end

    positivity_ok = all(j -> all(p -> 0.0 < p < 1.0, view(P, :, j)), 2:visits)
    binding = if isdefined(CausalTargeted, :LongitudinalPPISpec) && positivity_ok
        spec = CausalTargeted.LongitudinalPPISpec(;
            outcomes, predictions, times = cohort.times,
            structurally_observed = [1],
            target = CausalTargeted.VisitMeans(),
            observation = CausalTargeted.KnownObservation(probabilities),
            provenance = :synthetic,
        )
        bind_observations(data, spec; id = :animal, node_map)
    else
        bind_observations(
            data; id = :animal, node_map, times = cohort.times,
            outcomes, predictions, structurally_observed = [1],
        )
    end

    inference_supported = summary_entry.inference_supported && binding.estimation_available

    return (;
        design,
        budget_mode,
        data,
        outcomes,
        predictions,
        probabilities,
        histories,
        mask,
        realised_followup_cost,
        expected_pairs_between_followups = summary_entry.expected_pairs_between_followups,
        inference_supported,
        mar_violated = summary_entry.mar_violated,
        binding,
        note = summary_entry.note,
    )
end

function _simulate_observation_designs_internal(;
    n::Int,
    budget::Int,
    seed::Int,
    pilot_seed::Int,
    noise::Float64,
    calibration_shift::Float64,
    budget_mode::Symbol,
    designs,
    preferential_offset::Union{Nothing, Float64} = nothing,
)
    visits = 5
    _validate_design_summary_inputs(n, visits, budget, budget_mode)
    isfinite(noise) && noise >= 0 || throw(ArgumentError("noise must be finite and non-negative."))
    isfinite(calibration_shift) || throw(ArgumentError("calibration_shift must be finite."))
    selected = _validate_design_selection(designs)

    summary = observation_design_summary(; n, visits, budget, budget_mode)
    cohort = _simulate_latent_surveillance(n, visits, seed, noise)

    need_offset = any(d -> d in (:preferential_positive, :mnar_violation), selected)
    offset = if preferential_offset !== nothing
        preferential_offset
    elseif need_offset
        _calibrate_preferential_offset(n, budget, pilot_seed; visits)
    else
        0.0
    end

    scenarios = Dict{Symbol, NamedTuple}()
    for d in selected
        scenarios[d] = _build_design_scenario(
            d, cohort, budget, budget_mode, calibration_shift, offset, getproperty(summary, d),
        )
    end

    return (;
        seed,
        pilot_seed,
        n,
        visits,
        budget,
        budget_mode,
        noise,
        calibration_shift,
        times = cohort.times,
        truth = cohort.truth,
        oracle = cohort.oracle,
        scenarios,
    )
end

"""
    simulate_observation_designs(; n=100, budget=200, seed=813, pilot_seed=913,
        noise=0.7, calibration_shift=0.0, budget_mode=:expected,
        designs=(:random_per_visit, :common_panel, :preferential_positive, :mnar_violation))

Simulate paired measurement designs over 5 scheduled visits (`times = 0:4`) on a
single latent cohort generated once from `MersenneTwister(seed)`. Baseline
(`t = 0`) is recorded in all `n` animals; `budget` controls follow-up reference
tests across visits `t = 1:4`.

Latent infection states, underlying instrument noise draws, and sampling
uniforms (`U_visit`, `U_panel`) are generated once and shared across all
passive designs, while `noise` (instrument error SD) and `calibration_shift`
(additive logit shift in ``\\widehat{Y}_{it} = \\operatorname{logistic}(3(X_{it} - 0.25) + \\Delta)``)
vary independently without altering the latent `oracle` outcomes.

For `:preferential_positive`, the recording intercept is calibrated via
bisection on an independent pilot cohort (`MersenneTwister(pilot_seed)`) so
expected follow-up tests match `budget`, with probabilities clamped to
``[0.05, 0.95]``. For `:mnar_violation`, ``+1.5 Y_{it}`` is added to the true
recording logit while working probability columns omit ``Y_{it}``.
"""
function simulate_observation_designs(;
    n::Int = 100,
    budget::Int = 200,
    seed::Int = 813,
    pilot_seed::Int = 913,
    noise::Float64 = 0.7,
    calibration_shift::Float64 = 0.0,
    budget_mode::Symbol = :expected,
    designs = _OBSERVATION_DESIGN_ORDER,
)
    return _simulate_observation_designs_internal(;
        n, budget, seed, pilot_seed, noise, calibration_shift, budget_mode, designs,
    )
end

const _OBSERVATION_DESIGN_TARGETS = (:visit_means, :pair_transition, :conditional_acquisition)

function _design_transition_truth(from::Int, to::Int)
    p0, p1 = 0.10, 0.30
    for _ in 2:from
        p0 = 0.12 + 0.52 * p0
        p1 = 0.12 + 0.18 + 0.52 * p1
    end
    q0, q1 = 0.0, 0.0
    for _ in (from + 1):to
        q0 = 0.12 + 0.52 * q0
        q1 = 0.12 + 0.18 + 0.52 * q1
    end
    joint = 0.5 * (1.0 - p0) * q0 + 0.5 * (1.0 - p1) * q1
    denom = 0.5 * (1.0 - p0) + 0.5 * (1.0 - p1)
    return joint, joint / denom
end

function _resolve_design_target(target::Symbol, from::Int, to::Int, sim)
    target in _OBSERVATION_DESIGN_TARGETS ||
        throw(ArgumentError("Unsupported target :$target; choose from $(_OBSERVATION_DESIGN_TARGETS)."))
    target === :visit_means && return nothing, sim.truth
    visits = length(sim.times)
    1 <= from < to <= visits ||
        throw(ArgumentError("Transition targets require 1 <= from < to <= $visits; got ($from, $to)."))
    target_sym = target === :pair_transition ? :VisitPairTransition : :ConditionalAcquisition
    isdefined(CausalTargeted, target_sym) ||
        throw(ArgumentError("Target :$target requires a compatible CausalTargeted checkout with $target_sym."))
    target_obj = getfield(CausalTargeted, target_sym)(from, to)
    joint, cond = _design_transition_truth(from, to)
    truth = Float64[target === :pair_transition ? joint : cond]
    return target_obj, truth
end

function _rebind_design_target(binding, target_obj)
    target_obj === nothing && return binding
    base_spec = binding.spec
    spec = CausalTargeted.LongitudinalPPISpec(;
        outcomes = base_spec.outcomes,
        predictions = base_spec.predictions,
        times = base_spec.times,
        structurally_observed = base_spec.structurally_observed,
        target = target_obj,
        observation = base_spec.observation,
        provenance = base_spec.provenance,
    )
    return bind_observations(
        binding.data, spec;
        id = binding.id,
        node_map = binding.node_map,
        indicators = binding.indicators,
    )
end

function _design_aware_visit_means(
    sc,
    design::Symbol,
    budget_mode::Symbol,
    method::Symbol,
    level::Float64,
)
    n, visits = size(sc.mask.observed)
    variance_method = design === :common_panel ? :single_selection_panel : :srswor_fpc
    alpha = 1.0 - level

    estimates = Vector{Float64}(undef, visits)
    se = Vector{Float64}(undef, visits)
    ci_lower = Vector{Float64}(undef, visits)
    ci_upper = Vector{Float64}(undef, visits)
    ess = Vector{Float64}(undef, visits)
    max_weight = Vector{Float64}(undef, visits)
    contributing = Vector{Int}(undef, visits)

    use_ppi = method in (:va_ppi_f, :va_ppi_m) && !isempty(sc.predictions)

    for t in 1:visits
        obs_t = view(sc.mask.observed, :, t)
        m_t = count(obs_t)
        if m_t < 2
            return (;
                design,
                status = :blocked,
                variance_method = nothing,
                reason = "Design-aware variance requires at least 2 observed subjects at visit $t (got $m_t).",
                realised_followup_cost = sc.realised_followup_cost,
                expected_pairs_between_followups = sc.expected_pairs_between_followups,
                mar_violated = sc.mar_violated,
                estimates = nothing,
                se = nothing,
                ci_lower = nothing,
                ci_upper = nothing,
                ess = nothing,
                max_weight = nothing,
                contributing = nothing,
                empirical_coverage = nothing,
                payload = nothing,
            )
        end

        y_col = sc.data[!, sc.outcomes[t]]
        y_obs = Float64[Float64(y_col[i]) for i in 1:n if obs_t[i]]
        pred_all = use_ppi ? Float64.(sc.data[!, sc.predictions[t]]) : zeros(Float64, n)
        pred_obs = pred_all[obs_t]
        p_t = Float64.(sc.data[!, sc.probabilities[t]])

        if budget_mode === :expected
            any(p -> !(0.0 < p <= 1.0), p_t) && return (;
                design,
                status = :blocked,
                variance_method = nothing,
                reason = "Design-aware Bernoulli panel variance requires positive recording probabilities at visit $t.",
                realised_followup_cost = sc.realised_followup_cost,
                expected_pairs_between_followups = sc.expected_pairs_between_followups,
                mar_violated = sc.mar_violated,
                estimates = nothing,
                se = nothing,
                ci_lower = nothing,
                ci_upper = nothing,
                ess = nothing,
                max_weight = nothing,
                contributing = nothing,
                empirical_coverage = nothing,
                payload = nothing,
            )
            w_raw = Float64[obs_t[i] ? 1.0 / p_t[i] : 0.0 for i in 1:n]
            w_mean = mean(w_raw)
            w_norm = w_raw ./ w_mean
            y_fill = Float64[obs_t[i] ? Float64(y_col[i]) : 0.0 for i in 1:n]
            λ = (use_ppi && m_t < n && var(pred_obs) > 1e-12) ?
                cov(y_obs, pred_obs) / var(pred_obs) : 0.0
            pred_bar = mean(pred_all)
            est_t = λ * pred_bar + mean(w_norm .* (y_fill .- λ .* pred_all))
            pred_dev = pred_all .- pred_bar
            ϕ = λ .* pred_dev .+ w_norm .* ((y_fill .- est_t) .- λ .* pred_dev)
            var_t = sum(abs2, ϕ) / (n * (n - 1))
            w_pos = w_norm[obs_t]
            sum_w = sum(w_pos)
            sum_w2 = sum(abs2, w_pos)
            ess[t] = sum_w2 > 0.0 ? (sum_w^2) / sum_w2 : 0.0
            max_weight[t] = maximum(w_pos)
        else
            # Exact-budget SRSWOR of size m_t out of n (finite-population FPC 1 - m_t / n)
            λ = (use_ppi && m_t < n && var(pred_obs) > 1e-12) ?
                cov(y_obs, pred_obs) / var(pred_obs) : 0.0
            est_t = mean(y_obs) - λ * (mean(pred_obs) - mean(pred_all))
            resid_obs = y_obs .- λ .* pred_obs
            s2_t = var(resid_obs; corrected = true)
            var_t = (1.0 - m_t / n) * s2_t / m_t
            ess[t] = Float64(m_t)
            max_weight[t] = n / m_t
        end

        se_t = sqrt(max(0.0, var_t))
        lwr_t, upr_t = CausalTargeted.wald_ci(est_t, se_t; alpha)
        estimates[t] = est_t
        se[t] = se_t
        ci_lower[t] = lwr_t
        ci_upper[t] = upr_t
        contributing[t] = m_t
    end

    return (;
        design,
        status = :ok,
        variance_method,
        reason = nothing,
        realised_followup_cost = sc.realised_followup_cost,
        expected_pairs_between_followups = sc.expected_pairs_between_followups,
        mar_violated = sc.mar_violated,
        estimates,
        se,
        ci_lower,
        ci_upper,
        ess,
        max_weight,
        contributing,
        empirical_coverage = nothing,
        payload = nothing,
    )
end

"""
    compare_observation_designs(sim; method=:va_ppi_f, level=0.95, correction=:none,
        target=:visit_means, from=2, to=3, design_aware=false)

Compare single-cohort estimation across all scenarios in `sim`. When
`design_aware = false` (default), scenarios with `inference_supported == false`
(such as `:common_panel` or `:exact` budget mode) are never weighted with
visit-wise estimators and instead return `status = :blocked` with
`estimates = nothing` and the blocking reason.

When `design_aware = true` and `target === :visit_means`:
- `:random_per_visit` with `budget_mode === :exact` uses the finite-population
  SRSWOR variance with FPC ``1 - m / n`` (`variance_method = :srswor_fpc`).
- `:common_panel` uses single-selection panel variance (`variance_method =
  :single_selection_panel`), with FPC ``1 - m / n`` for `budget_mode === :exact`
  or Bernoulli IPW panel variance for `budget_mode === :expected`.

Supported `target` values are `:visit_means` (`VisitMeans()`, default),
`:pair_transition` (`VisitPairTransition(from, to)`), and
`:conditional_acquisition` (`ConditionalAcquisition(from, to)`), where `from` and
`to` are 1-based visit indices with `1 <= from < to <= length(sim.times)`.

Supported scenarios delegate to [`observation_payload`](@ref) and report
single-cohort estimates, confidence intervals, standard errors, effective sample
sizes (`ess`), maximum weights (`max_weight`), and `realised_followup_cost`.
Single-cohort comparisons explicitly set `empirical_coverage = nothing`.
"""
function compare_observation_designs(
    sim;
    method::Symbol = :va_ppi_f,
    level::Float64 = 0.95,
    correction::Symbol = :none,
    target::Symbol = :visit_means,
    from::Int = 2,
    to::Int = 3,
    design_aware::Bool = false,
)
    method in _OBSERVATION_METHODS ||
        throw(ArgumentError("Unsupported method :$method; choose from $(_OBSERVATION_METHODS)."))
    0 < level < 1 || throw(ArgumentError("Choose a level strictly between zero and one."))
    correction in (:none, :df, :md) ||
        throw(ArgumentError("Unsupported correction :$correction; choose :none, :df, or :md."))
    target_obj, truth = _resolve_design_target(target, from, to, sim)

    results = Dict{Symbol, NamedTuple}()
    for (design, sc) in sim.scenarios
        if !sc.inference_supported
            if design_aware && target === :visit_means &&
                    (design === :common_panel || (design === :random_per_visit && sim.budget_mode === :exact))
                results[design] = _design_aware_visit_means(sc, design, sim.budget_mode, method, level)
                continue
            end
            results[design] = (;
                design,
                status = :blocked,
                variance_method = nothing,
                reason = sc.note,
                realised_followup_cost = sc.realised_followup_cost,
                expected_pairs_between_followups = sc.expected_pairs_between_followups,
                mar_violated = sc.mar_violated,
                estimates = nothing,
                se = nothing,
                ci_lower = nothing,
                ci_upper = nothing,
                ess = nothing,
                max_weight = nothing,
                contributing = nothing,
                empirical_coverage = nothing,
                payload = nothing,
            )
            continue
        end

        binding = _rebind_design_target(sc.binding, target_obj)
        payload = observation_payload(binding; method, level, correction)
        fit = payload.result
        if fit === nothing
            results[design] = (;
                design,
                status = :failed,
                variance_method = nothing,
                reason = payload.error,
                realised_followup_cost = sc.realised_followup_cost,
                expected_pairs_between_followups = sc.expected_pairs_between_followups,
                mar_violated = sc.mar_violated,
                estimates = nothing,
                se = nothing,
                ci_lower = nothing,
                ci_upper = nothing,
                ess = nothing,
                max_weight = nothing,
                contributing = nothing,
                empirical_coverage = nothing,
                payload,
            )
        else
            results[design] = (;
                design,
                status = :ok,
                variance_method = :influence_function,
                reason = nothing,
                realised_followup_cost = sc.realised_followup_cost,
                expected_pairs_between_followups = sc.expected_pairs_between_followups,
                mar_violated = sc.mar_violated,
                estimates = copy(fit.estimate),
                se = copy(fit.se),
                ci_lower = copy(fit.ci_lower),
                ci_upper = copy(fit.ci_upper),
                ess = Float64[s.effective_n for s in fit.diagnostics.support],
                max_weight = Float64[s.maximum_weight for s in fit.diagnostics.support],
                contributing = Int[s.contributing for s in fit.diagnostics.support],
                empirical_coverage = nothing,
                payload,
            )
        end
    end

    return (;
        method,
        level,
        correction,
        target,
        design_aware,
        times = sim.times,
        truth,
        scenarios = results,
    )
end

"""
    evaluate_observation_designs_mc(; n_reps=20, n=100, budget=200, seed=813,
        pilot_seed=913, noise=0.7, calibration_shift=0.0, budget_mode=:expected,
        method=:va_ppi_f, level=0.95, correction=:none,
        designs=(:random_per_visit, :preferential_positive, :mnar_violation))

Evaluate repeated-simulation bias, RMSE, empirical interval coverage, Monte
Carlo standard errors (`bias_mcse`, `coverage_mcse`), mean realised follow-up
cost, and `failed_fits` across `n_reps` paired replications (`seed + r - 1`).

Unsupported designs (such as `:common_panel` or any design under
`budget_mode === :exact`) are refused cleanly with `status = :unsupported` and
`empirical_coverage = nothing`.
"""
function evaluate_observation_designs_mc(;
    n_reps::Int = 20,
    n::Int = 100,
    budget::Int = 200,
    seed::Int = 813,
    pilot_seed::Int = 913,
    noise::Float64 = 0.7,
    calibration_shift::Float64 = 0.0,
    budget_mode::Symbol = :expected,
    method::Symbol = :va_ppi_f,
    level::Float64 = 0.95,
    correction::Symbol = :none,
    designs = (:random_per_visit, :preferential_positive, :mnar_violation),
)
    n_reps > 0 || throw(ArgumentError("n_reps must be positive."))
    visits = 5
    _validate_design_summary_inputs(n, visits, budget, budget_mode)
    isfinite(noise) && noise >= 0 || throw(ArgumentError("noise must be finite and non-negative."))
    isfinite(calibration_shift) || throw(ArgumentError("calibration_shift must be finite."))
    method in _OBSERVATION_METHODS ||
        throw(ArgumentError("Unsupported method :$method; choose from $(_OBSERVATION_METHODS)."))
    0 < level < 1 || throw(ArgumentError("Choose a level strictly between zero and one."))
    correction in (:none, :df, :md) ||
        throw(ArgumentError("Unsupported correction :$correction; choose :none, :df, or :md."))
    selected = _validate_design_selection(designs)

    summary = observation_design_summary(; n, visits, budget, budget_mode)
    truth = Float64[0.20]
    for _ in 2:visits
        push!(truth, 0.21 + 0.52 * last(truth))
    end

    supported = Symbol[]
    results = Dict{Symbol, NamedTuple}()
    for d in selected
        entry = getproperty(summary, d)
        if !entry.inference_supported || !isdefined(CausalTargeted, :run_longitudinal_ppi)
            reason = !entry.inference_supported ? entry.note :
                "Estimation requires a compatible CausalTargeted checkout with longitudinal PPI support."
            results[d] = (;
                design = d,
                status = :unsupported,
                reason,
                n_reps,
                successful_fits = 0,
                failed_fits = 0,
                mean_realised_followup_cost = nothing,
                mar_violated = entry.mar_violated,
                bias = nothing,
                rmse = nothing,
                empirical_coverage = nothing,
                bias_mcse = nothing,
                coverage_mcse = nothing,
            )
        else
            push!(supported, d)
        end
    end

    if !isempty(supported)
        need_offset = any(d -> d in (:preferential_positive, :mnar_violation), supported)
        offset = need_offset ? _calibrate_preferential_offset(n, budget, pilot_seed; visits) : 0.0

        est_accum = Dict(d => Vector{Vector{Float64}}() for d in supported)
        cov_accum = Dict(d => Vector{BitVector}() for d in supported)
        costs = Dict(d => Float64[] for d in supported)
        failed = Dict(d => 0 for d in supported)

        for r in 1:n_reps
            sim_r = _simulate_observation_designs_internal(;
                n, budget, seed = seed + r - 1, pilot_seed, noise, calibration_shift,
                budget_mode, designs = supported, preferential_offset = offset,
            )
            for d in supported
                sc = sim_r.scenarios[d]
                push!(costs[d], Float64(sc.realised_followup_cost))
                if !sc.inference_supported
                    failed[d] += 1
                    continue
                end
                try
                    fit = CausalTargeted.run_longitudinal_ppi(
                        sc.data, sc.binding.spec; method, level, correction,
                    )
                    push!(est_accum[d], copy(fit.estimate))
                    push!(cov_accum[d], BitVector(fit.ci_lower .<= truth .<= fit.ci_upper))
                catch err
                    err isa ArgumentError || rethrow()
                    failed[d] += 1
                end
            end
        end

        for d in supported
            ests = est_accum[d]
            covs = cov_accum[d]
            k = length(ests)
            n_failed = failed[d]
            mean_cost = mean(costs[d])
            mar_violated = getproperty(summary, d).mar_violated
            if k == 0
                results[d] = (;
                    design = d,
                    status = :failed,
                    reason = "All $n_reps Monte Carlo fits failed.",
                    n_reps,
                    successful_fits = 0,
                    failed_fits = n_failed,
                    mean_realised_followup_cost = mean_cost,
                    mar_violated,
                    bias = nothing,
                    rmse = nothing,
                    empirical_coverage = nothing,
                    bias_mcse = nothing,
                    coverage_mcse = nothing,
                )
            else
                E = reduce(hcat, ests)       # visits x k
                C = reduce(hcat, covs)       # visits x k
                errs = E .- truth
                bias = vec(mean(errs; dims = 2))
                rmse = sqrt.(vec(mean(abs2, errs; dims = 2)))
                empirical_coverage = vec(mean(C; dims = 2))
                bias_mcse = k >= 2 ? vec(std(errs; dims = 2, corrected = true)) ./ sqrt(k) : fill(NaN, visits)
                coverage_mcse = sqrt.(empirical_coverage .* (1.0 .- empirical_coverage) ./ k)
                results[d] = (;
                    design = d,
                    status = :ok,
                    reason = nothing,
                    n_reps,
                    successful_fits = k,
                    failed_fits = n_failed,
                    mean_realised_followup_cost = mean_cost,
                    mar_violated,
                    bias,
                    rmse,
                    empirical_coverage,
                    bias_mcse,
                    coverage_mcse,
                )
            end
        end
    end

    return (;
        n_reps,
        n,
        visits,
        budget,
        budget_mode,
        seed,
        pilot_seed,
        noise,
        calibration_shift,
        method,
        level,
        correction,
        times = collect(0:(visits - 1)),
        truth,
        scenarios = results,
    )
end
