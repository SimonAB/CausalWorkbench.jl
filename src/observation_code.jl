# SPDX-License-Identifier: MIT

# Construct literals from data, never from a string of Julia supplied by the user.
# In particular, a CSV header may contain spaces, quotes or interpolation syntax.
_obs_col(s) = "Symbol(" * repr(String(s)) * ")"
_obs_cols(xs) = "Symbol[" * join(_obs_col.(xs), ", ") * "]"
_obs_design(xs) = "[" * join(_obs_cols.(xs), ", ") * "]"

function _obs_target_code(target)
    target isa CausalTargeted.VisitMeans && return "VisitMeans()"
    target isa CausalTargeted.VisitMeanChange &&
        return "VisitMeanChange($(target.from), $(target.to))"
    if _is_pair_transition_target(target)
        length(target.pairs) == 1 &&
            return "VisitPairTransition($(target.pairs[1][1]), $(target.pairs[1][2]))"
        pairs_code = "[" * join(["($(s), $(t))" for (s, t) in target.pairs], ", ") * "]"
        return "VisitPairTransition($pairs_code)"
    elseif _is_conditional_acquisition_target(target)
        return "ConditionalAcquisition($(target.from), $(target.to))"
    end
    target isa CausalTargeted.LongitudinalLinearModel &&
        return "LongitudinalLinearModel($(_obs_design(target.designs)))"
    target isa CausalTargeted.PairwiseSlope &&
        return "PairwiseSlope($(_obs_cols(target.covariates)); bandwidth = $(repr(target.bandwidth)))"
    throw(ArgumentError("Unsupported longitudinal target."))
end

"""
    to_observation_julia_code(binding; method=:wov, level=0.95, correction=:none,
                              experimental=false, conditional_means=Symbol[])

Return Julia source for a descriptive longitudinal fit on a local table named
`df`. Supply matrix-valued known probabilities separately as
`recording_probabilities`, in the original subject and visit order. Neither
subject records nor probability matrices appear in the source. Reconstruct the
column mapping and specification, validate them and store the direct
CausalTargeted fit in `result`. Experimental DR methods require explicit
opt-in and externally supplied conditional-mean columns.
"""
function to_observation_julia_code(binding; method::Symbol = :wov, level::Real = 0.95,
        correction::Symbol = :none, experimental::Bool = false, conditional_means = Symbol[])
    return _observation_code(binding; method, level, correction, experimental, conditional_means)
end

function _observation_code(binding; method, level, correction, experimental, conditional_means,
        probability_columns = nothing)
    spec = binding.spec
    isnothing(spec) && throw(ArgumentError("Bind a longitudinal specification before exporting a fit."))
    dr = method in (:dr_va_ppi_f, :dr_va_ppi_m)
    dr || method in (:wov, :va_ppi_f, :va_ppi_m) || throw(ArgumentError("Unknown observation method."))
    0 < level < 1 || throw(ArgumentError("The interval level must lie between zero and one."))
    correction in (:none, :df, :md) || throw(ArgumentError("Unknown correction."))
    if dr
        experimental && spec.target isa CausalTargeted.LongitudinalLinearModel &&
            all(g -> length(g) == 1, spec.visit_sets) &&
            length(conditional_means) == length(spec.times) ||
            throw(ArgumentError("DR requires opt-in, a singleton linear model and one external mean per visit."))
    end
    model = spec.observation
    setup = ""
    if model isa CausalTargeted.LogisticObservation
        observation = "LogisticObservation($(_obs_design(model.histories)))"
    elseif model.probabilities isa AbstractVector
        observation = "KnownObservation($(_obs_cols(model.probabilities)))"
    elseif !isnothing(probability_columns)
        cols = [isnothing(c) ? "ones(size(df, 1))" : "df[!, $(_obs_col(c))]" for c in probability_columns]
        observation = "KnownObservation(Float64.(hcat(" * join(cols, ", ") * ")))"
    else
        setup = "# Supply recording_probabilities in the same row and visit order as df.\n"
        observation = "KnownObservation(recording_probabilities)"
    end
    masks = spec.masks isa Symbol ? repr(spec.masks) : repr([collect(m) for m in spec.masks])
    mapping = sort!(collect(binding.node_map); by = p -> (first(p)[2], first(p)[1].value))
    entries = ["    (NodeID($(repr(node.value))), $(repr(t))) => $(_obs_col(col))," for ((node,t),col) in mapping]
    indicators = join(["$(repr(t)) => $(_obs_col(c))" for (t,c) in sort!(collect(binding.indicators); by = first)], ", ")
    fit = dr ? "run_dr_longitudinal_ppi" : "run_longitudinal_ppi"
    variant = dr ? (method === :dr_va_ppi_f ? :va_ppi_f : :va_ppi_m) : method
    extra = dr ? ", conditional_means = $(_obs_cols(conditional_means))" : ""
    return """
    using CausalTargeted, CausalWorkbench, DAGMakie
    # Descriptive target. Assess sequential MAR, positivity and prediction leakage separately.
    $(setup)spec = LongitudinalPPISpec(;
        outcomes = $(_obs_cols(spec.outcomes)), predictions = $(_obs_cols(spec.predictions)),
        times = $(repr(spec.times)), structurally_observed = $(repr(spec.structurally_observed)),
        target = $(_obs_target_code(spec.target)), observation = $observation,
        visit_sets = $(repr(spec.visit_sets)), masks = $masks, provenance = $(repr(spec.provenance)))
    node_map = Dict(
    $(join(entries, "\n"))
    )
    bound = bind_observations(df, spec; id = $(_obs_col(binding.id)), node_map,
        indicators = Dict($indicators))
    result = $fit(bound.data, bound.spec; method = $(repr(variant)),
        level = $(repr(Float64(level))), correction = $(repr(correction))$extra)
    """
end
