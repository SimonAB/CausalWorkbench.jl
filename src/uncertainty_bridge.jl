# SPDX-License-Identifier: MIT

import Distributions

function _validate_uncertainty_level(level::Real)
    (level isa Real && !(level isa Bool) && isfinite(level) && 0.0 < Float64(level) < 1.0) ||
        throw(ArgumentError("Confidence/credible level must lie strictly between 0 and 1, got $level."))
    return Float64(level)
end

function _sanitise_uncertainty_value(x)
    x === nothing && return nothing
    x isa Bool && return x
    if x isa AbstractFloat
        return isfinite(x) ? Float64(x) : nothing
    elseif x isa Integer
        return x isa BigInt ? string(x) : Int(x)
    elseif x isa Real
        xf = Float64(x)
        return isfinite(xf) ? xf : nothing
    elseif x isa Symbol
        return string(x)
    elseif x isa AbstractString
        return String(x)
    elseif x isa NamedTuple
        return Dict{String, Any}(string(k) => _sanitise_uncertainty_value(v) for (k, v) in pairs(x))
    elseif x isa AbstractDict
        return Dict{String, Any}(string(k) => _sanitise_uncertainty_value(v) for (k, v) in x)
    elseif x isa AbstractVector
        return [_sanitise_uncertainty_value(v) for v in x]
    elseif x isa Tuple
        return [_sanitise_uncertainty_value(v) for v in x]
    elseif x isa AbstractMatrix
        return [[_sanitise_uncertainty_value(x[i, j]) for j in axes(x, 2)] for i in axes(x, 1)]
    end
    return string(x)
end

function _serialise_uncertainty_dict(x)
    x === nothing && return Dict{String, Any}()
    if x isa NamedTuple
        return Dict{String, Any}(string(k) => _sanitise_uncertainty_value(v) for (k, v) in pairs(x))
    elseif x isa AbstractDict
        return Dict{String, Any}(string(k) => _sanitise_uncertainty_value(v) for (k, v) in x)
    end
    throw(ArgumentError("Expected NamedTuple or AbstractDict, got $(typeof(x))."))
end

function _interval_interpretation(u::CausalDynamics.JointUncertainty, available::Bool)
    available || return "unavailable"
    kind = u.metadata.kind
    if kind === :posterior
        return "posterior_credible"
    elseif kind === :sampling
        return "sampling_confidence"
    elseif kind === :predictive
        return "predictive_interval"
    end
    return string(kind)
end

function _normalise_confidence_sets(confidence_sets)
    confidence_sets === nothing && return (; confidence_set = nothing, topology = "unavailable")
    pieces = Vector{Vector{Union{Nothing, Float64}}}()
    for pair in confidence_sets
        (pair isa Tuple || pair isa AbstractVector) && length(pair) == 2 ||
            throw(ArgumentError("Confidence set interval must be a 2-element (lo, hi) pair."))
        a, b = _workbench_confidence_pair(pair[1], pair[2])
        push!(pieces, Union{Nothing, Float64}[a, b])
    end
    topology = if isempty(pieces)
        "empty"
    elseif length(pieces) > 1
        "disconnected"
    else
        lo, hi = pieces[1]
        (lo === nothing || hi === nothing) ? "unbounded" : "bounded"
    end
    return (; confidence_set = pieces, topology)
end

function _correlation_matrix_json(cov, se::Vector{Float64})
    p = length(se)
    has_zero = any(==(0.0), se)
    if !has_zero
        C = Matrix{Float64}(undef, p, p)
        @inbounds for j in 1:p, i in 1:p
            if i == j
                C[i, j] = 1.0
            else
                C[i, j] = clamp(Float64(cov[i, j]) / (se[i] * se[j]), -1.0, 1.0)
            end
        end
        return C
    end
    C = Matrix{Union{Nothing, Float64}}(nothing, p, p)
    @inbounds for j in 1:p, i in 1:p
        if i == j
            C[i, j] = 1.0
        elseif se[i] > 0.0 && se[j] > 0.0
            C[i, j] = clamp(Float64(cov[i, j]) / (se[i] * se[j]), -1.0, 1.0)
        else
            C[i, j] = nothing
        end
    end
    return C
end

"""
    workbench_uncertainty_summary(u::CausalDynamics.JointUncertainty;
        level=0.95, numerical_precision=nothing,
        approximation_diagnostics=nothing, confidence_sets=nothing)

Summarise a `CausalDynamics.JointUncertainty` object into a JSON-serialisable
`NamedTuple` exposing estimates, variances, standard errors, normal-quantile
intervals at `level`, `interval_interpretation`, `available_components`,
`correlations` (using `nothing` on off-diagonals for degenerate zero-variance
coordinates), `numerical_precision`, merged `approximation_diagnostics`, and
`confidence_set_topology` preserving `_workbench_confidence_pair` semantics.
"""
function workbench_uncertainty_summary(
    u::CausalDynamics.JointUncertainty;
    level::Real = 0.95,
    numerical_precision = nothing,
    approximation_diagnostics = nothing,
    confidence_sets = nothing,
)
    lvl = _validate_uncertainty_level(level)
    cov = CausalDynamics.joint_covariance(u)
    comp = CausalDynamics.uncertainty_components(u)
    avail = (u.status === :available && cov !== nothing)

    labels = String.(u.labels)
    estimate = Float64.(u.estimate)

    variance = avail ? Float64[max(0.0, Float64(cov[i, i])) for i in eachindex(estimate)] : nothing
    se = avail ? sqrt.(variance) : nothing
    z_crit = Distributions.quantile(Distributions.Normal(), 1.0 - (1.0 - lvl) / 2.0)
    lower = avail ? estimate .- z_crit .* se : nothing
    upper = avail ? estimate .+ z_crit .* se : nothing
    correlations = avail ? _correlation_matrix_json(cov, se) : nothing

    interp = _interval_interpretation(u, avail)
    available_components = (;
        kind = string(comp.kind),
        source = string(comp.source),
        status = string(comp.status),
        iid = Bool(comp.iid),
        n = Int(comp.n),
        context = _serialise_uncertainty_dict(comp.context),
    )

    num_prec = if numerical_precision !== nothing
        _sanitise_uncertainty_value(numerical_precision)
    else
        mcse = CausalDynamics.mean_mcse(u)
        (;
            available = mcse !== nothing,
            mean_mcse = mcse === nothing ? nothing : Float64.(mcse),
        )
    end

    diag_base = _serialise_uncertainty_dict(u.metadata.diagnostics)
    diag_extra = _serialise_uncertainty_dict(approximation_diagnostics)
    merged_diagnostics = merge(diag_base, diag_extra)

    cs = _normalise_confidence_sets(confidence_sets)

    return (;
        labels,
        estimate,
        variance,
        se,
        lower,
        upper,
        level = lvl,
        interval_interpretation = interp,
        available_components,
        correlations,
        numerical_precision = num_prec,
        approximation_diagnostics = merged_diagnostics,
        confidence_set = cs.confidence_set,
        confidence_set_topology = cs.topology,
        status = string(u.status),
        available = avail,
    )
end

function _policy_point_ranking(labels::Vector{String}, estimates::Vector{Float64}, ses)
    order = sortperm(estimates; rev = true)
    return [
        (;
            rank = r,
            policy = labels[idx],
            estimate = estimates[idx],
            se = ses === nothing ? nothing : ses[idx],
            available = ses !== nothing && ses[idx] !== nothing,
        )
        for (r, idx) in enumerate(order)
    ]
end

"""
    compare_policies_workbench(u::CausalDynamics.JointUncertainty; level=0.95)
    compare_policies_workbench(policies::AbstractVector{<:CausalDynamics.JointUncertainty}; level=0.95)

Compare policies while preserving exploratory point rankings and keeping
utilities, risk preferences, and automatic recommendations out of scope.

When given a single joint multi-policy `JointUncertainty` with available
covariance, computes all pairwise contrasts via `CausalDynamics.contrast_uncertainty`.
When covariance is unavailable or when given a vector of separate marginal
`JointUncertainty` objects, explicitly refuses contrast variances instead of
manufacturing zero cross-policy covariance.
"""
function compare_policies_workbench(u::CausalDynamics.JointUncertainty; level::Real = 0.95)
    lvl = _validate_uncertainty_level(level)
    cov = CausalDynamics.joint_covariance(u)
    avail = (u.status === :available && cov !== nothing)

    labels = String.(u.labels)
    estimates = Float64.(u.estimate)
    p = length(labels)
    ses = avail ? Float64[sqrt(max(0.0, Float64(cov[i, i]))) for i in 1:p] : nothing
    z_crit = Distributions.quantile(Distributions.Normal(), 1.0 - (1.0 - lvl) / 2.0)

    point_ranking = _policy_point_ranking(labels, estimates, ses)
    contrasts = NamedTuple[]
    unavailable_reason = avail ? "" :
        "joint covariance unavailable (status: $(u.status)); contrast variance cannot be calculated"

    for i in 1:(p - 1), j in (i + 1):p
        if avail
            w_vals = ntuple(k -> k == i ? 1.0 : (k == j ? -1.0 : 0.0), p)
            weights = NamedTuple{Tuple(u.labels)}(w_vals)
            c = CausalDynamics.contrast_uncertainty(
                u,
                weights;
                label = Symbol(u.labels[i], :_minus_, u.labels[j]),
            )
            c_cov = CausalDynamics.joint_covariance(c)
            c_avail = (c.status === :available && c_cov !== nothing)
            if c_avail
                var_ij = max(0.0, Float64(c_cov[1, 1]))
                se_ij = sqrt(var_ij)
                est_ij = Float64(c.estimate[1])
                corr_ij = (ses[i] > 0.0 && ses[j] > 0.0) ?
                    clamp(Float64(cov[i, j]) / (ses[i] * ses[j]), -1.0, 1.0) : nothing
                push!(contrasts, (;
                    policy_a = labels[i],
                    policy_b = labels[j],
                    estimate = est_ij,
                    variance = var_ij,
                    se = se_ij,
                    lower = est_ij - z_crit * se_ij,
                    upper = est_ij + z_crit * se_ij,
                    correlation = corr_ij,
                    contrast_variance_available = true,
                    reason = "",
                ))
            else
                push!(contrasts, (;
                    policy_a = labels[i],
                    policy_b = labels[j],
                    estimate = estimates[i] - estimates[j],
                    variance = nothing,
                    se = nothing,
                    lower = nothing,
                    upper = nothing,
                    correlation = nothing,
                    contrast_variance_available = false,
                    reason = "contrast covariance unavailable (status: $(c.status))",
                ))
            end
        else
            push!(contrasts, (;
                policy_a = labels[i],
                policy_b = labels[j],
                estimate = estimates[i] - estimates[j],
                variance = nothing,
                se = nothing,
                lower = nothing,
                upper = nothing,
                correlation = nothing,
                contrast_variance_available = false,
                reason = unavailable_reason,
            ))
        end
    end

    return (;
        input_mode = "joint",
        level = lvl,
        point_ranking,
        ranking_role = "exploratory_point_ranking",
        automatic_recommendation = "out_of_scope",
        interval_interpretation = _interval_interpretation(u, avail),
        contrast_variance_available = avail,
        reason = unavailable_reason,
        contrasts,
    )
end

const _MARGINAL_CONTRAST_REFUSAL =
    "absent cross-policy covariance; contrast variance cannot be calculated from marginal inputs alone"

function compare_policies_workbench(
    policies::AbstractVector{<:CausalDynamics.JointUncertainty};
    level::Real = 0.95,
)
    lvl = _validate_uncertainty_level(level)
    !isempty(policies) || throw(ArgumentError("policies must be non-empty."))

    raw_labels = String[]
    estimates = Float64[]
    ses = Vector{Union{Nothing, Float64}}()
    for (idx, u) in enumerate(policies)
        length(u.labels) == 1 || throw(ArgumentError(
            "Each marginal policy JointUncertainty must have exactly 1 coordinate (policy $idx has $(length(u.labels))); " *
            "pass a single joint multi-policy JointUncertainty to compare_policies_workbench(u)."))
        push!(raw_labels, string(u.labels[1]))
        push!(estimates, Float64(u.estimate[1]))
        cov = CausalDynamics.joint_covariance(u)
        if u.status === :available && cov !== nothing
            push!(ses, sqrt(max(0.0, Float64(cov[1, 1]))))
        else
            push!(ses, nothing)
        end
    end

    labels = if allunique(raw_labels)
        raw_labels
    else
        ["$(lbl)#$idx" for (idx, lbl) in enumerate(raw_labels)]
    end

    point_ranking = _policy_point_ranking(labels, estimates, ses)
    contrasts = NamedTuple[]
    p = length(labels)
    for i in 1:(p - 1), j in (i + 1):p
        push!(contrasts, (;
            policy_a = labels[i],
            policy_b = labels[j],
            estimate = estimates[i] - estimates[j],
            variance = nothing,
            se = nothing,
            lower = nothing,
            upper = nothing,
            correlation = nothing,
            contrast_variance_available = false,
            reason = _MARGINAL_CONTRAST_REFUSAL,
        ))
    end

    return (;
        input_mode = "marginal_collection",
        level = lvl,
        point_ranking,
        ranking_role = "exploratory_point_ranking",
        automatic_recommendation = "out_of_scope",
        interval_interpretation = "unavailable",
        contrast_variance_available = false,
        reason = _MARGINAL_CONTRAST_REFUSAL,
        contrasts,
    )
end

function _validate_trajectory_times(times, p::Int)
    times === nothing && return Float64.(0:(p - 1))
    length(times) == p || throw(DimensionMismatch("times length $(length(times)) must match coordinate count $p."))
    out = Vector{Float64}(undef, p)
    for (i, t) in enumerate(times)
        (t isa Real && !(t isa Bool) && isfinite(t)) ||
            throw(ArgumentError("Trajectory time coordinate must be finite real, got $t."))
        out[i] = Float64(t)
    end
    return out
end

function _compute_trajectory_bands_core(
    u::CausalDynamics.JointUncertainty,
    t_vec::Vector{Float64},
    lvl::Float64,
    n_sim::Int,
    rng::Random.AbstractRNG,
)
    cov = CausalDynamics.joint_covariance(u)
    avail = (u.status === :available && cov !== nothing)
    labels = String.(u.labels)
    estimate = Float64.(u.estimate)
    interp = _interval_interpretation(u, avail)

    if !avail
        return (;
            labels,
            times = t_vec,
            level = lvl,
            estimate,
            variance = nothing,
            se = nothing,
            pointwise_lower = nothing,
            pointwise_upper = nothing,
            z_crit = nothing,
            pointwise_available = false,
            simultaneous_lower = nothing,
            simultaneous_upper = nothing,
            sup_t_critical = nothing,
            simultaneous_available = false,
            interval_interpretation = interp,
            band_source = "unavailable",
            status = string(u.status),
            reason = "joint uncertainty unavailable (status: $(u.status))",
        )
    end

    p = length(estimate)
    variance = Float64[max(0.0, Float64(cov[i, i])) for i in 1:p]
    se = sqrt.(variance)
    z_crit = Distributions.quantile(Distributions.Normal(), 1.0 - (1.0 - lvl) / 2.0)
    pointwise_lower = estimate .- z_crit .* se
    pointwise_upper = estimate .+ z_crit .* se

    active = findall(>(0.0), se)
    band_source = "gaussian_covariance"
    sup_t_critical = if isempty(active)
        band_source = (u.rows !== nothing && u.metadata.source in (:draws, :bootstrap)) ?
            "retained_draws" : "gaussian_covariance"
        0.0
    elseif u.rows !== nothing && u.metadata.source in (:draws, :bootstrap)
        band_source = "retained_draws"
        R = u.rows
        n_rows = size(R, 1)
        col_means = vec(Statistics.mean(view(R, :, active); dims = 1))
        scores = Vector{Float64}(undef, n_rows)
        @inbounds for i in 1:n_rows
            m = 0.0
            for (k, j) in enumerate(active)
                z = abs(R[i, j] - col_means[k]) / se[j]
                z > m && (m = z)
            end
            scores[i] = m
        end
        max(z_crit, Float64(Statistics.quantile(scores, lvl)))
    else
        m = length(active)
        C_act = Matrix{Float64}(undef, m, m)
        @inbounds for b in 1:m, a in 1:m
            C_act[a, b] = Float64(cov[active[a], active[b]])
        end
        C_sym = 0.5 .* (C_act .+ C_act')
        E = LinearAlgebra.eigen(LinearAlgebra.Symmetric(C_sym))
        L = E.vectors * LinearAlgebra.Diagonal(sqrt.(max.(E.values, 0.0)))
        Z = randn(rng, m, n_sim)
        G = L * Z
        scores = Vector{Float64}(undef, n_sim)
        @inbounds for b in 1:n_sim
            mx = 0.0
            for k in 1:m
                z = abs(G[k, b]) / se[active[k]]
                z > mx && (mx = z)
            end
            scores[b] = mx
        end
        max(z_crit, Float64(Statistics.quantile(scores, lvl)))
    end

    simultaneous_lower = estimate .- sup_t_critical .* se
    simultaneous_upper = estimate .+ sup_t_critical .* se

    return (;
        labels,
        times = t_vec,
        level = lvl,
        estimate,
        variance,
        se,
        pointwise_lower,
        pointwise_upper,
        z_crit,
        pointwise_available = true,
        simultaneous_lower,
        simultaneous_upper,
        sup_t_critical,
        simultaneous_available = true,
        interval_interpretation = interp,
        band_source,
        status = string(u.status),
        reason = "",
    )
end

function _paired_trajectory_effect(
    u::CausalDynamics.JointUncertainty,
    ref::CausalDynamics.JointUncertainty,
    t_vec::Vector{Float64},
    lvl::Float64,
    n_sim::Int,
    rng::Random.AbstractRNG,
)
    refusal(msg) = (; available = false, reason = msg)

    if u.status !== :available || ref.status !== :available
        return refusal("paired trajectory effect unavailable: input status is not available (u: $(u.status), reference: $(ref.status))")
    end
    if length(u.labels) != length(ref.labels)
        return refusal("paired trajectory effect unavailable: coordinate lengths differ ($(length(u.labels)) vs $(length(ref.labels)))")
    end
    if u.rows === nothing || ref.rows === nothing
        return refusal("paired trajectory effect unavailable: retained paired draws are required on both inputs (absent cross-trajectory covariance)")
    end
    if u.metadata.source !== ref.metadata.source || u.metadata.kind !== ref.metadata.kind ||
       u.metadata.iid != ref.metadata.iid
        return refusal("paired trajectory effect unavailable: incompatible uncertainty kind, source, or iid flag")
    end
    if size(u.rows) != size(ref.rows)
        return refusal("paired trajectory effect unavailable: retained row dimensions differ ($(size(u.rows)) vs $(size(ref.rows)))")
    end
    p_u = get(u.metadata.context, :pairing, nothing)
    p_r = get(ref.metadata.context, :pairing, nothing)
    if p_u === nothing || ismissing(p_u) || p_r === nothing || ismissing(p_r) || !isequal(p_u, p_r)
        return refusal("paired trajectory effect unavailable: inputs do not share a valid context.pairing identifier")
    end
    ctx_u = Dict(k => v for (k, v) in pairs(u.metadata.context) if k !== :intervention)
    ctx_r = Dict(k => v for (k, v) in pairs(ref.metadata.context) if k !== :intervention)
    if !isequal(ctx_u, ctx_r)
        mismatched = sort([string(k) for k in union(keys(ctx_u), keys(ctx_r))
                           if !haskey(ctx_u, k) || !haskey(ctx_r, k) || !isequal(ctx_u[k], ctx_r[k])])
        return refusal("paired trajectory effect unavailable: incompatible context fields ($(join(mismatched, ", ")))")
    end
    if get(u.metadata.context, :noise_coupling, nothing) === :independent_draws
        return refusal("paired trajectory effect unavailable: independent_draws cannot establish cross-trajectory pairing")
    end
    if u.ids === nothing || ref.ids === nothing || !isequal(u.ids, ref.ids)
        return refusal("paired trajectory effect unavailable: row IDs are missing or unaligned")
    end

    diff_rows = u.rows .- ref.rows
    diff_est = Float64.(u.estimate .- ref.estimate)
    diff_labels = [Symbol(u.labels[i], :_minus_, ref.labels[i]) for i in eachindex(u.labels)]
    diff_u = CausalDynamics.joint_uncertainty(
        diff_labels,
        diff_est;
        kind = u.metadata.kind,
        context = u.metadata.context,
        source = u.metadata.source,
        rows = diff_rows,
        ids = u.ids,
        retain = true,
        iid = u.metadata.iid,
    )
    core = _compute_trajectory_bands_core(diff_u, t_vec, lvl, n_sim, rng)
    return (; available = core.pointwise_available && core.simultaneous_available, core...)
end

"""
    workbench_trajectory_bands(u::CausalDynamics.JointUncertainty;
        times=nothing, level=0.95, n_sim=4000,
        rng=MersenneTwister(42), paired_reference=nothing)

Compute pointwise normal intervals and simultaneous ``\\sup\\text{-}t`` bands for
a trajectory `JointUncertainty`. Uses retained draws when `u.rows` holds
`:draws` or `:bootstrap` replicates, or Gaussian draws from
`joint_covariance(u)` otherwise.

When `paired_reference` is supplied, validates aligned lengths, `ids`, and
shared `context.pairing`, computing paired difference bands from
`u.rows .- paired_reference.rows` or returning `paired_effect_available = false`
with an explicit reason if unaligned or marginal.
"""
function workbench_trajectory_bands(
    u::CausalDynamics.JointUncertainty;
    times = nothing,
    level::Real = 0.95,
    n_sim::Int = 4000,
    rng::Random.AbstractRNG = Random.MersenneTwister(42),
    paired_reference::Union{Nothing, CausalDynamics.JointUncertainty} = nothing,
)
    lvl = _validate_uncertainty_level(level)
    n_sim >= 2 || throw(ArgumentError("n_sim must be at least 2, got $n_sim."))
    t_vec = _validate_trajectory_times(times, length(u.labels))
    core = _compute_trajectory_bands_core(u, t_vec, lvl, n_sim, rng)

    if paired_reference === nothing
        return (;
            core...,
            paired_effect_available = false,
            paired_effect = nothing,
        )
    end

    pe = _paired_trajectory_effect(u, paired_reference, t_vec, lvl, n_sim, rng)
    return (;
        core...,
        paired_effect_available = pe.available,
        paired_effect = pe,
    )
end

"""
    to_uncertainty_julia_code(u::CausalDynamics.JointUncertainty; level=0.95) -> String

Emit reproducible Julia code reconstructing `u` and inspecting its covariance
and components via `CausalDynamics.joint_uncertainty`, `joint_covariance`,
and `uncertainty_components`.
"""
function to_uncertainty_julia_code(u::CausalDynamics.JointUncertainty; level::Real = 0.95)
    lvl = _validate_uncertainty_level(level)
    comp = CausalDynamics.uncertainty_components(u)
    cov = CausalDynamics.joint_covariance(u)
    io = IOBuffer()
    println(io, "using CausalDynamics")
    println(io, "using LinearAlgebra")
    println(io, "using Statistics")
    println(io)
    println(io, "labels = ", repr(u.labels))
    println(io, "estimate = ", repr(Float64.(u.estimate)))
    println(io, "context = ", repr(comp.context))
    if u.status === :available && cov !== nothing
        if comp.source !== :analytic
            println(io, "# Reconstructed from ", comp.source, " uncertainty (n = ", comp.n, ", iid = ", comp.iid, ")")
        end
        println(io, "covariance = ", repr(Matrix{Float64}(cov)))
        print(io, "u = joint_uncertainty(labels, estimate; kind = ", repr(comp.kind),
              ", context = context, source = :analytic, covariance = covariance")
        if !isempty(comp.diagnostics)
            print(io, ", diagnostics = ", repr(comp.diagnostics))
        end
        println(io, ")")
    elseif u.status === :unknown_covariance
        print(io, "u = joint_uncertainty(labels, estimate; kind = ", repr(comp.kind),
              ", context = context, source = :analytic")
        if !isempty(comp.diagnostics)
            print(io, ", diagnostics = ", repr(comp.diagnostics))
        end
        println(io, ")")
    else
        print(io, "u = joint_uncertainty(labels, estimate; kind = ", repr(comp.kind),
              ", context = context, status = ", repr(u.status))
        if !isempty(comp.diagnostics)
            print(io, ", diagnostics = ", repr(comp.diagnostics))
        end
        println(io, ")")
    end
    println(io)
    println(io, "cov = joint_covariance(u)")
    println(io, "components = uncertainty_components(u)")
    println(io, "mcse = mean_mcse(u)")
    println(io, "level = ", lvl)
    return String(take!(io))
end

"""
    workbench_uncertainty_payload(u::CausalDynamics.JointUncertainty;
        level=0.95, numerical_precision=nothing,
        approximation_diagnostics=nothing, confidence_sets=nothing,
        times=nothing, include_trajectory_bands=false,
        n_sim=4000, rng=MersenneTwister(42), paired_reference=nothing)

Wrap [`workbench_uncertainty_summary`](@ref), optional
[`workbench_trajectory_bands`](@ref), structured provenance, and reproducible
Julia code from [`to_uncertainty_julia_code`](@ref) into a JSON-serialisable
`NamedTuple` matching the MCP `inspect_uncertainty` response.
"""
function workbench_uncertainty_payload(
    u::CausalDynamics.JointUncertainty;
    level::Real = 0.95,
    numerical_precision = nothing,
    approximation_diagnostics = nothing,
    confidence_sets = nothing,
    times = nothing,
    include_trajectory_bands::Bool = false,
    n_sim::Int = 4000,
    rng::Random.AbstractRNG = Random.MersenneTwister(42),
    paired_reference::Union{Nothing, CausalDynamics.JointUncertainty} = nothing,
)
    summary = workbench_uncertainty_summary(
        u;
        level,
        numerical_precision,
        approximation_diagnostics,
        confidence_sets,
    )
    trajectory_bands = if include_trajectory_bands || times !== nothing || paired_reference !== nothing
        workbench_trajectory_bands(u; times, level, n_sim, rng, paired_reference)
    else
        nothing
    end
    provenance = (;
        package = "CausalWorkbench",
        causal_workbench_version = _package_version_string(CausalWorkbench),
        causal_dynamics_version = _package_version_string(CausalDynamics),
        julia_version = string(VERSION),
        status = string(u.status),
        kind = string(u.metadata.kind),
        source = string(u.metadata.source),
        context = _serialise_uncertainty_dict(u.metadata.context),
    )
    julia_code = to_uncertainty_julia_code(u; level)
    return (;
        summary,
        trajectory_bands,
        provenance,
        julia_code,
    )
end
