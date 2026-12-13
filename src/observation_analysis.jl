# SPDX-License-Identifier: MIT

# Convert model times to Julia positions exactly once, at the browser boundary.
function _visit_position(times, t)
    j = findfirst(==(_parse_float_field(t, "Model time")), times)
    isnothing(j) && throw(ArgumentError("Choose a time present in the visit mapping."))
    return j
end

function _analysis_columns(config, name, visits)
    values = get(config, name, nothing)
    values isa AbstractVector && length(values) == visits ||
        throw(ArgumentError("Supply $name for all $visits visits in time order."))
    return values
end

function _column_names(xs)
    xs isa AbstractVector && all(x -> x isa AbstractString && !isempty(x), xs) ||
        throw(ArgumentError("Select column names from the loaded table."))
    return Symbol[Symbol(x) for x in xs]
end

function _analysis_observation(view, config)
    T = length(view.times)
    source = get(config, "probability_source", "")
    if source == "logistic"
        histories = _column_names.(_analysis_columns(config, "histories", T))
        return CausalTargeted.LogisticObservation(histories), nothing
    end
    source == "known" || throw(ArgumentError("Choose known or fitted recording probabilities."))
    cols = Union{Nothing,Symbol}[]
    P = ones(length(view.ids), T)
    for (j, name) in enumerate(_analysis_columns(config, "probabilities", T))
        if j in view.structurally_observed && name == ""
            push!(cols, nothing)
        else
            name isa AbstractString && !isempty(name) ||
                throw(ArgumentError("Select a recording probability column at time $(view.times[j])."))
            col = Symbol(name)
            _require_observation_predictor(view.data, col, "Probability", view.times[j])
            P[:, j] .= view.data[!, col]
            push!(cols, col)
        end
    end
    return CausalTargeted.KnownObservation(P), cols
end

function _pair_question(view, a, b, acquisition)
    first_visit, last_visit = view.outcomes[[a,b]]
    for col in (first_visit, last_visit)
        all(x -> ismissing(x) || x in (0,1), view.data[!, col]) ||
            throw(ArgumentError("Transition questions require binary reference outcomes."))
    end
    pair = map(view.data[!,first_visit], view.data[!,last_visit]) do x, y
        ismissing(x) && return "Initial status unknown"
        acquisition && x == 1 && return "Initially positive, outside the denominator"
        ismissing(y) && return acquisition ? "Initially negative, follow-up missing" : "Follow-up missing"
        return x == 0 && y == 1 ? "Observed negative to positive" : "Observed pair without acquisition"
    end
    diagnostics = (; assumptions = ["Both reference results must belong to the same subject."],
        checks = ["$(count(view.mask.observed[:,a] .& view.mask.observed[:,b])) observed pairs."],
        unresolved = ["Eligibility only. This panel does not estimate transition probabilities."])
    return (; pair, groups = [view.times[[a,b]]], diagnostics, methods = [], support = [],
        probability_source = nothing, probabilities = nothing, eligibility = [], patterns = [], error = nothing)
end

function _analyse_observations(view, config)
    target = config["target"]
    T = length(view.times)
    to = target in ("visit_mean", "visit_mean_change", "transition", "acquisition") ?
        _visit_position(view.times, config["to"]) : nothing
    if target in ("visit_mean_change", "transition", "acquisition")
        from = _visit_position(view.times, config["from"])
        from < to || throw(ArgumentError("Choose a start time before the end time."))
        target == "visit_mean_change" || return _pair_question(view, from, to, target == "acquisition")
    end
    isdefined(CausalTargeted, :run_longitudinal_ppi) ||
        throw(ArgumentError("Use CausalTargeted 0.9.2 or later for longitudinal inference."))
    estimand = if target == "visit_mean"
        CausalTargeted.VisitMeans()
    elseif target == "visit_mean_change"
        CausalTargeted.VisitMeanChange(from, to)
    elseif target == "linear"
        CausalTargeted.LongitudinalLinearModel(_column_names.(_analysis_columns(config, "designs", T)))
    elseif target == "pairwise_slope"
        bandwidth = _parse_float_field(get(config, "bandwidth", 0.75), "Bandwidth")
        CausalTargeted.PairwiseSlope(_column_names(get(config, "covariates", [])); bandwidth)
    else
        throw(ArgumentError("Choose a supported descriptive target."))
    end
    observation, probability_columns = _analysis_observation(view, config)
    provenance = get(config, "provenance", "external")
    provenance in ("external", "synthetic") || throw(ArgumentError("Declare prediction provenance."))
    spec = CausalTargeted.LongitudinalPPISpec(; view.outcomes, view.predictions,
        view.times, view.structurally_observed, observation, target = estimand, provenance = Symbol(provenance))
    binding = bind_observations(view.data, spec; view.id, view.node_map, view.indicators)
    experimental = get(config, "dr", false) === true
    conditional_means = Symbol[]
    if experimental
        target == "linear" || throw(ArgumentError("Experimental DR requires a linear model."))
        for (j, name) in enumerate(_analysis_columns(config, "conditional_means", T))
            if j in view.structurally_observed
                push!(conditional_means, view.outcomes[j])
            else
                name isa AbstractString && !isempty(name) ||
                    throw(ArgumentError("Select an external conditional mean at time $(view.times[j])."))
                push!(conditional_means, Symbol(name))
            end
        end
    end
    level = _parse_float_field(get(config, "level", 0.95), "Interval level")
    fix = get(config, "correction", "none")
    fix in ("none", "df", "md") || throw(ArgumentError("Choose a supported covariance correction."))
    options = (; level, correction = Symbol(fix), experimental, conditional_means)
    payload = observation_payload(binding; method = :wov, options...)
    selected = target == "visit_mean" ? to : nothing
    return _analysis_wire(binding, payload, selected, probability_columns, options)
end

const _OBS_METHOD_LABELS = (wov = "WOV", va_ppi_f = "VA-PPI-F", va_ppi_m = "VA-PPI-M",
    dr_va_ppi_f = "Experimental DR-VA-PPI-F", dr_va_ppi_m = "Experimental DR-VA-PPI-M",
    complete_case = "Complete cases", naive_substitution = "Naive substitution")

function _estimate_name(spec, j)
    target = spec.target
    target isa CausalTargeted.VisitMeans && return "Mean at t = $(spec.times[j])"
    target isa CausalTargeted.VisitMeanChange &&
        return "Mean change from t = $(spec.times[target.from]) to t = $(spec.times[target.to])"
    j == 1 && return "Intercept"
    columns = target isa CausalTargeted.PairwiseSlope ? [target.covariates[j-1]] :
        unique([names[j-1] for names in target.designs])
    return "Coefficient for " * join(columns, ", ")
end

# Bonito's JSON encoding of matrices is column-oriented. The panel explicitly
# indexes subjects first, including for a single subject or a single visit.
_obs_rows(A) = [collect(row) for row in eachrow(A)]

function _analysis_wire(binding, payload, selected, probability_columns, options)
    spec = binding.spec
    groups = [spec.times[g] for g in spec.visit_sets]
    R = payload.eligibility.observed
    methods = NamedTuple[]
    base = payload.comparisons.wov.result
    support = isnothing(base) ?
        [(; n = count(col), ess = nothing, max_weight = nothing) for col in eachcol(R)] :
        [(; n = s.contributing, ess = s.effective_n, max_weight = s.maximum_weight) for s in base.diagnostics.support]
    indices(values) = isnothing(selected) ? eachindex(values) : (selected,)
    for (key, attempt) in pairs(payload.comparisons)
        fit = attempt.result
        meta = (; method = String(key), label = _OBS_METHOD_LABELS[key], attempt.error, attempt.remedy)
        if isnothing(fit)
            push!(methods, (; meta..., status = "error", estimates = [], covariance = nothing, code = nothing))
            continue
        end
        estimates = map(indices(fit.estimate)) do j
            # A change has two marginal support counts. Never label their
            # intersection as the sample size for the marginal contrast.
            s = isnothing(selected) ? (; n = nothing, ess = nothing, max_weight = nothing) : support[j]
            (; label = _estimate_name(spec, j), estimate = fit.estimate[j], se = fit.se[j],
                lower = fit.ci_lower[j], upper = fit.ci_upper[j], s...,
                rank = fit.diagnostics.rank, redundant = fit.diagnostics.null_columns,
                influence = fit.ic[:,j])
        end
        code = _observation_code(binding; method = key, probability_columns, options...)
        reference_support = [(; mask = k, group = j, n = s.contributing,
            ess = s.effective_n, max_weight = s.maximum_weight)
            for (k, pair) in enumerate(fit.diagnostics.mask_support)
            for (j, s) in enumerate(pair.reference) if !isempty(fit.diagnostics.masks[k][j])]
        push!(methods, (; meta..., status = "ok", estimates, reference_support,
            covariance = _obs_rows(fit.covariance),
            covariance_labels = [_estimate_name(spec, j) for j in eachindex(fit.estimate)], code))
    end
    for (key, bench) in pairs(payload.benchmarks)
        estimates = isnothing(bench.estimate) ? [] :
            [(; label = _estimate_name(spec, j), estimate = bench.estimate[j], n = bench.contributing,
                se = nothing, lower = nothing, upper = nothing, ess = nothing, max_weight = nothing,
                rank = nothing, redundant = Int[], influence = nothing) for j in indices(bench.estimate)]
        push!(methods, (; method = String(key), label = _OBS_METHOD_LABELS[key],
            status = isnothing(bench.error) ? "ok" : "error", estimates, bench.error,
            remedy = nothing, code = nothing, covariance = nothing))
    end
    function eligibility(f, m)
        return [[(; observed = R[i,j], filtered = !isnothing(f) && f.reference[i,j],
            missing_exact = !isnothing(m) && m.reference[i,j]) for j in axes(R, 2)] for i in axes(R, 1)]
    end
    patterns = [(; f.mask, eligibility = eligibility(f,m))
        for (f,m) in zip(payload.eligibility.filtered, payload.eligibility.missing_exact)]
    p = payload.probabilities
    probabilities = isnothing(p) ? nothing : _obs_rows(p.values)
    probability_source = spec.observation isa CausalTargeted.KnownObservation ? "known" : "logistic"
    d = payload.diagnostics
    c = d.checks
    checks = ["$(c.subjects) subjects. Recorded outcomes in visit order: $(join(c.recorded, ", "))."]
    for issue in (c.probability_error, c.probability_remedy, c.mask_error, c.mask_remedy)
        isnothing(issue) || push!(checks, issue)
    end
    for (key, attempt) in pairs(payload.comparisons)
        fit = attempt.result
        (isnothing(fit) || isempty(fit.contrasts)) && continue
        rank = fit.diagnostics.rank
        ncols = length(fit.contrasts)
        if iszero(rank)
            push!(checks, "$(_OBS_METHOD_LABELS[key]) has no independent prediction contrast. The base fit remains available.")
        elseif rank < ncols
            push!(checks, "$(_OBS_METHOD_LABELS[key]) has $rank independent contrasts among $ncols columns. The table lists individually null columns.")
        end
    end
    if !isnothing(selected)
        push!(checks, "The displayed visit is part of a joint fit. The complete-case benchmark requires every scheduled visit.")
    end
    diagnostics = (; assumptions = d.declared_assumptions, checks, unresolved = d.unresolved_questions)
    return (; groups, methods, probabilities, probability_source, support, patterns,
        eligibility = isempty(patterns) ? eligibility(nothing, nothing) : first(patterns).eligibility,
        diagnostics, error = nothing)
end
