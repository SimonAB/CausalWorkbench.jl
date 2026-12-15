# SPDX-License-Identifier: MIT

const _OBSERVATION_METHODS = (:wov, :va_ppi_f, :va_ppi_m)
const _EXPERIMENTAL_OBSERVATION_METHODS = (:dr_va_ppi_f, :dr_va_ppi_m)

function _observation_remedy(error, method)
    if occursin("This CausalTargeted version", error)
        return "Use a compatible CausalTargeted release for this diagnostic or estimator."
    elseif occursin(r"constant response indicator|separation|observation model at visit|logistic fit", error)
        return "Check for a visit with a constant recording indicator or sparse history patterns. " *
               "Simplify the history model with scientific justification, or supply valid known recording probabilities."
    elseif occursin("prediction columns", error)
        return "Map a fully observed external prediction for every visit, or use WOV."
    elseif occursin("conditional mean", lowercase(error))
        return "Supply one external conditional-mean column per visit, using the outcome at visits recorded by design."
    elseif occursin("singleton visits", error)
        return "Use a longitudinal linear model with singleton visit sets for experimental DR-VA-PPI."
    elseif occursin(r"mask|optional visits", error)
        return "Check which masks retain observations made by design. Consider the minimal mask or prespecify supported patterns."
    elseif occursin(r"leverage|df correction", error)
        return "Inspect the number of subjects and the fitted design before selecting an uncertainty correction."
    elseif occursin("denominator", error)
        return "Ensure at least one observed subject is initially negative at the conditioning visit."
    elseif occursin(r"singular|unidentified|support|root", error)
        return method in (:va_ppi_m, :dr_va_ppi_m) ?
            "Inspect the exact-pattern counts and target design. If relevant patterns are empty, consider F or WOV." :
            "Inspect recorded counts and the target design. Collect records for unsupported visits or simplify the target with scientific justification."
    end
    return "Review the visit mappings, recording model and target specification."
end

function _observation_attempt(f, method)
    try
        return (; result = f(), error = nothing, remedy = nothing)
    catch err
        err isa ArgumentError || rethrow()
        error = sprint(showerror, err)
        return (; result = nothing, error, remedy = _observation_remedy(error, method))
    end
end

function _observation_fit(data, spec, method; level, correction, conditional_means)
    if method in _EXPERIMENTAL_OBSERVATION_METHODS
        isdefined(CausalTargeted, :run_dr_longitudinal_ppi) ||
            throw(ArgumentError("This CausalTargeted version lacks experimental DR-VA-PPI."))
        spec.target isa CausalTargeted.LongitudinalLinearModel &&
            all(group -> length(group) == 1, spec.visit_sets) ||
            throw(ArgumentError("Experimental DR-VA-PPI requires a linear model with singleton visits."))
        length(conditional_means) == length(spec.times) ||
            throw(ArgumentError("Supply one conditional mean per visit."))
        for (j, column) in pairs(conditional_means)
            j in spec.structurally_observed && continue
            hasproperty(data, column) ||
                throw(ArgumentError("Conditional mean column :$column is absent at model time $(spec.times[j])."))
            _require_observation_predictor(data, column, "Conditional mean", spec.times[j])
        end
        method = method === :dr_va_ppi_f ? :va_ppi_f : :va_ppi_m
        fit = CausalTargeted.run_dr_longitudinal_ppi(data, spec; conditional_means, method, level, correction)
    else
        fit = CausalTargeted.run_longitudinal_ppi(data, spec; method, level, correction)
    end
    return (; fit.method, fit.estimate, fit.covariance, fit.se, fit.ci_lower, fit.ci_upper,
        fit.ic, fit.wov, fit.contrasts, fit.augmentation, fit.diagnostics)
end

function _observation_probabilities(data, spec, R)
    # Public fits report probability ranges. Use the engine's recording model
    # to retrieve the underlying subject values, including logistic estimates.
    isdefined(CausalTargeted, :_ppi_observation) ||
        throw(ArgumentError("This CausalTargeted version does not expose subject-level recording probabilities."))
    p, _ = CausalTargeted._ppi_observation(data, spec, R, ones(size(R, 1)))
    source = spec.observation isa CausalTargeted.KnownObservation ? :known : :estimated
    return (; source, values = copy(p))
end

function _observation_patterns(spec)
    # Match the engine's admissible pattern enumeration and order exactly.
    isdefined(CausalTargeted, :_ppi_masks) ||
        throw(ArgumentError("This CausalTargeted version does not expose the admissible recording masks."))
    return CausalTargeted._ppi_masks(spec)
end

function _observation_eligibility(R, sets, masks)
    subjects = axes(R, 1)
    observed = BitMatrix([all(t -> R[i, t], group) for i in subjects, group in sets])
    filtered, missing_exact = map((true, false)) do use_filtered
        map(masks) do mask
            reference = BitMatrix([
                isempty(mask[j]) ||
                    all(k -> (use_filtered && !mask[j][k]) || R[i, sets[j][k]] == mask[j][k],
                        eachindex(mask[j]))
                for i in subjects, j in eachindex(sets)
            ])
            # The engine assigns unit weight to both auxiliary roots for a
            # visit set where this mask does not apply (Li et al., eq. 6).
            mask_observed = observed .| reshape(isempty.(mask), 1, :)
            (; mask, observed = mask_observed, reference)
        end
    end
    return (; observed, filtered, missing_exact)
end

_obs_time_label(t) = isinteger(t) ? string(Int(t)) : string(t)

function _observation_parameter_label(spec, j)
    target = spec.target
    target isa CausalTargeted.VisitMeans && return "Mean at t = $(spec.times[j])"
    target isa CausalTargeted.VisitMeanChange &&
        return "Mean change from t = $(spec.times[target.from]) to t = $(spec.times[target.to])"
    if _is_pair_transition_target(target)
        from, to = target.pairs[j]
        return "Pr(Y[$(_obs_time_label(spec.times[from]))]=0, Y[$(_obs_time_label(spec.times[to]))]=1)"
    elseif _is_conditional_acquisition_target(target)
        return "Pr(Y[$(_obs_time_label(spec.times[target.to]))]=1 | Y[$(_obs_time_label(spec.times[target.from]))]=0)"
    end
    j == 1 && return "Intercept"
    columns = target isa CausalTargeted.PairwiseSlope ? [target.covariates[j - 1]] :
        unique([names[j - 1] for names in target.designs])
    return "Coefficient for " * join(columns, ", ")
end

function _observation_parameter_labels(spec)
    spec === nothing && return String[]
    target = spec.target
    if target isa CausalTargeted.VisitMeans
        return [_observation_parameter_label(spec, j) for j in eachindex(spec.times)]
    elseif target isa CausalTargeted.VisitMeanChange
        return [_observation_parameter_label(spec, 1)]
    elseif _is_pair_transition_target(target)
        return [_observation_parameter_label(spec, j) for j in eachindex(target.pairs)]
    elseif _is_conditional_acquisition_target(target)
        return [_observation_parameter_label(spec, 1)]
    elseif target isa CausalTargeted.LongitudinalLinearModel
        n_coef = isempty(target.designs) ? 1 : length(first(target.designs)) + 1
        return [_observation_parameter_label(spec, j) for j in 1:n_coef]
    elseif target isa CausalTargeted.PairwiseSlope
        n_coef = length(target.covariates) + 1
        return [_observation_parameter_label(spec, j) for j in 1:n_coef]
    end
    return String[]
end

function _observation_benchmark(data, spec, mode)
    outcomes, times, target, visit_sets = spec.outcomes, spec.times, spec.target, spec.visit_sets
    if target isa CausalTargeted.VisitMeanChange
        positions = collect(minmax(target.from, target.to))
        outcomes, times = outcomes[positions], times[positions]
        from, to = target.from < target.to ? (1, 2) : (2, 1)
        target = CausalTargeted.VisitMeanChange(from, to)
        visit_sets = :auto
    elseif _is_pair_transition_target(target)
        positions = sort!(unique(Int[v for (s, t) in target.pairs for v in (s, t)]))
        outcomes, times = outcomes[positions], times[positions]
        remapped_pairs = Tuple{Int,Int}[
            (findfirst(==(s), positions), findfirst(==(t), positions))
            for (s, t) in target.pairs
        ]
        target = CausalTargeted.VisitPairTransition(remapped_pairs)
        visit_sets = :auto
    elseif _is_conditional_acquisition_target(target)
        positions = [target.from, target.to]
        outcomes, times = outcomes[positions], times[positions]
        target = CausalTargeted.ConditionalAcquisition(1, 2)
        visit_sets = :auto
    else
        positions = eachindex(outcomes)
    end
    if mode === :complete_case
        rows = DataFrames.completecases(data, outcomes)
        values = view(data, rows, :)
    else
        isempty(spec.predictions) &&
            return (; estimate = nothing, contributing = 0, error = "No predictions were mapped.")
        values = DataFrames.DataFrame(data; copycols = false)
        for (j, column) in zip(positions, outcomes)
            values[!, column] = coalesce.(data[!, column], data[!, spec.predictions[j]])
        end
    end
    contributing, visits = DataFrames.nrow(values), length(outcomes)
    benchmark = _observation_attempt(mode) do
        complete_spec = CausalTargeted.LongitudinalPPISpec(; outcomes, times, target, visit_sets,
            structurally_observed = 1:visits,
            observation = CausalTargeted.KnownObservation(ones(contributing, visits)))
        return CausalTargeted.run_longitudinal_ppi(values, complete_spec; method = :wov).estimate
    end
    return (; estimate = benchmark.result, contributing, benchmark.error)
end

"""
    observation_payload(binding; method=:wov, level=0.95, correction=:none,
        experimental=false, conditional_means=Symbol[])

Inspect descriptive longitudinal estimates and the records that contribute to
them. `binding` is the result of [`bind_observations`](@ref) with a
`CausalTargeted.LongitudinalPPISpec`. The three regular comparisons use
`:wov`, `:va_ppi_f` and `:va_ppi_m`. The selected fit is returned in
`result`; `comparisons` carries separate errors and remedies for each method.
Each fit includes subject influence rows `ic` in the binding's row order and
the CausalTargeted diagnostics for support and uncertainty.

Enable `experimental` and supply one external conditional-mean column per
visit to compare `:dr_va_ppi_f` and `:dr_va_ppi_m` for singleton linear models.
See [Li, Chen & Wu (2026), Theorem 2 and Supplement §S3.9](https://arxiv.org/html/2612.15781v1)
for the additional assumptions concerning prediction calibration and common
conditioning information.

The complete-case benchmark uses subjects recorded at every target visit
(the two endpoints for a change in means). The naive substitution benchmark
uses recorded values where available and fills the remaining gaps with
predictions in a temporary table. Both are point estimates for comparison.
The input binding stays unchanged. Subject-level probabilities, eligibility
and influence are intended for the local record view.
"""
function observation_payload(binding; method::Symbol = :wov, level::Real = 0.95,
        correction::Symbol = :none, experimental::Bool = false,
        conditional_means = Symbol[])
    is_dr = method in _EXPERIMENTAL_OBSERVATION_METHODS
    method in _OBSERVATION_METHODS || is_dr ||
        throw(ArgumentError("Unknown observation method $method."))
    0 < level < 1 || throw(ArgumentError("Choose a level strictly between zero and one."))
    correction in (:none, :df, :md) || throw(ArgumentError("Unknown uncertainty correction $correction."))

    (; data, spec, mask, estimation_available, estimation_message) = binding
    R = mask.observed
    probabilities = eligibility = benchmarks = nothing
    probability_error = probability_remedy = mask_error = mask_remedy = nothing
    methods = experimental ? (_OBSERVATION_METHODS..., _EXPERIMENTAL_OBSERVATION_METHODS...) : _OBSERVATION_METHODS
    declared_assumptions = String[]
    unresolved_questions = String[]
    if estimation_available
        append!(declared_assumptions, [
            "Subjects are independent and share the declared visit schedule.",
            "Recording is sequentially missing at random given observed history, with respect to the entire outcome trajectory.",
            "Recording and non-recording are both possible at each visit outside those recorded by design.",
        ])
        append!(unresolved_questions, [
            "Do the histories include the common causes of recording and the full outcome trajectory?",
            "Do the declared recording probabilities or the fitted recording model describe the actual recording process?",
        ])
        if !isempty(spec.predictions)
            push!(declared_assumptions, "The $(spec.provenance) prediction rule is available under every analysis mask.")
            push!(unresolved_questions, "Are prediction inputs available without information from the masked outcomes?")
        end
        if experimental
            push!(declared_assumptions, "DR-VA-PPI uses external conditional means. With misspecified probabilities it requires correct conditional means, common conditioning information for true and working probabilities, and a conditionally centred prediction score.")
            push!(unresolved_questions, "Finite-sample bias has been observed with miscalibrated predictions, even with correctly specified recording probabilities.")
        end

        recording_model = _observation_attempt(:wov) do
            _observation_probabilities(data, spec, R)
        end
        probabilities = recording_model.result
        probability_error, probability_remedy = recording_model.error, recording_model.remedy
        masks = if isempty(spec.predictions)
            Vector{BitVector}[]
        else
            patterns = _observation_attempt(:va_ppi_f) do
                _observation_patterns(spec)
            end
            mask_error, mask_remedy = patterns.error, patterns.remedy
            isnothing(patterns.result) ? Vector{BitVector}[] : patterns.result
        end
        eligibility = _observation_eligibility(R, spec.visit_sets, masks)
        benchmarks = (; complete_case = _observation_benchmark(data, spec, :complete_case),
            naive_substitution = _observation_benchmark(data, spec, :naive_substitution))
        conditional_means = collect(Symbol, conditional_means)
        attempts = map(methods) do comparison
            _observation_attempt(comparison) do
                _observation_fit(data, spec, comparison; level, correction, conditional_means)
            end
        end
    else
        attempts = map(methods) do _
            (; result = nothing, error = estimation_message,
                remedy = "Bind the records with a longitudinal PPI specification in a compatible CausalTargeted environment.")
        end
    end
    comparisons = NamedTuple{methods}(attempts)
    selected = if is_dr && !experimental
        (; result = nothing, error = "DR-VA-PPI is experimental.",
            remedy = "Enable the experimental analysis and supply external conditional means for a singleton linear model.")
    else
        getproperty(comparisons, method)
    end
    recorded = vec(sum(R; dims = 1))
    subjects = size(R, 1)
    checks = (; subjects, recorded, observation_rates = recorded ./ subjects, probability_error,
        probability_remedy, mask_error, mask_remedy)
    diagnostics = (; declared_assumptions, checks, unresolved_questions)
    parameter_labels = _observation_parameter_labels(spec)
    return (; method, level, correction, descriptive = true, experimental,
        parameter_labels, selected.result, comparisons, benchmarks, probabilities,
        eligibility, diagnostics, selected.error, selected.remedy)
end
