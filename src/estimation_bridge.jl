# SPDX-License-Identifier: MIT

"""
    estimate_from_workbench(state::DAGState, df::DataFrame;
        shift_delta=0.5, column_map=Dict(), folds=3,
        learners_outcome=(:glm,), learners_trt=(:glm,), seed=42)

Gate cross-fitted `CausalTargeted.jl` LMTP estimation behind a valid
`DAGMakie.evaluate_query` / `CausalDynamics.IdentificationResult` certificate.

Refuses estimation (returning `status = :blocked`) when:
- the total effect is not identified via backdoor or covariate adjustment,
- the exposure, outcome, or any node in the minimal adjustment set is unmapped,
- any mapped column contains `Missing` values (silent coercion is forbidden).
"""
function estimate_from_workbench(
    state::DAGState,
    df::DataFrames.DataFrame;
    shift_delta::Real = 0.5,
    column_map::AbstractDict = Dict{NodeID, Symbol}(),
    folds::Int = 3,
    learners_outcome = (:glm,),
    learners_trt = (:glm,),
    seed::Int = 42,
)
    shift_delta isa Bool && throw(ArgumentError("shift_delta must be numeric, not Bool."))
    δ = Float64(shift_delta)
    isfinite(δ) || throw(ArgumentError("shift_delta must be finite."))
    2 <= folds <= DataFrames.nrow(df) || throw(ArgumentError("folds must lie in 2:$(DataFrames.nrow(df))."))

    # 1. Certificate gate: require a valid backdoor / covariate-adjustment identification
    q = DAGMakie.evaluate_query(state)
    if q.status !== :identified || !(q.strategy in (:backdoor, :covariate_adjustment))
        reason = isempty(q.diagnostics) ?
            "Estimation blocked: effect is not identified via backdoor or covariate adjustment (status=$(q.status), strategy=$(q.strategy))." :
            "Estimation blocked: " * join(q.diagnostics, " ")
        return (;
            status = :blocked,
            reason,
            strategy = q.strategy,
            certificate = q.certificate,
            missing_nodes = String[],
            adjustment_cols = Symbol[],
            shift_delta = δ,
            estimate = nothing,
            se = nothing,
            ci_low = nothing,
            ci_high = nothing,
            relative_ess = nothing,
            positivity_warning = false,
            code = "",
        )
    end

    # 2. Strict column binding (refuses silent Missing -> Float64 coercion)
    bound = bind_data_columns(state, df; column_map)
    exp_id = only(state.query.exposure)
    out_id = only(state.query.outcome)
    adj_ids = isempty(q.adjustment_sets) ? NodeID[] : first(q.adjustment_sets)

    required_ids = vcat([exp_id, out_id], adj_ids)
    missing_ids = [id for id in required_ids if !haskey(bound.mapped, id)]
    if !isempty(missing_ids)
        missing_names = [state.semantics.nodes[id].label for id in missing_ids]
        return (;
            status = :blocked,
            reason = "Estimation blocked: required variable(s) not mapped in dataset: " * join(missing_names, ", ") * ".",
            strategy = q.strategy,
            certificate = q.certificate,
            missing_nodes = [id.value for id in missing_ids],
            adjustment_cols = Symbol[],
            shift_delta = δ,
            estimate = nothing,
            se = nothing,
            ci_low = nothing,
            ci_high = nothing,
            relative_ess = nothing,
            positivity_warning = false,
            code = "",
        )
    end

    trt_col = bound.mapped[exp_id]
    out_col = bound.mapped[out_id]
    adj_cols = Symbol[bound.mapped[id] for id in adj_ids]

    # Build a clean Float64 DataFrame from the validated bound columns only
    clean_cols = Pair{Symbol, Vector{Float64}}[]
    seen = Set{Symbol}()
    col_pos = Dict(id => i for (i, id) in enumerate(bound.ids))
    for id in required_ids
        c = bound.mapped[id]
        c in seen && continue
        push!(seen, c)
        push!(clean_cols, c => copy(view(bound.matrix, :, col_pos[id])))
    end
    clean_df = DataFrames.DataFrame(clean_cols...)

    # 3. Screen positivity / relative ESS via CausalTargeted.screen_feasible_additive_shifts
    a_vals = clean_df[!, trt_col]
    sd_a = std(a_vals)
    L, U = extrema(a_vals)
    if !(sd_a > 0 && U > L)
        return (;
            status = :blocked,
            reason = "Estimation blocked: exposure column :$trt_col has zero variation.",
            strategy = q.strategy,
            certificate = q.certificate,
            missing_nodes = String[],
            adjustment_cols = adj_cols,
            shift_delta = δ,
            estimate = nothing,
            se = nothing,
            ci_low = nothing,
            ci_high = nothing,
            relative_ess = nothing,
            positivity_warning = false,
            code = "",
        )
    end

    feas_pol = CausalTargeted.feasible_additive_shift_policy(L, U; sd_scale = 1.0)
    rel_ess = if !iszero(δ)
        screen = CausalTargeted.screen_feasible_additive_shifts(
            clean_df, trt_col;
            baseline = adj_cols,
            policy = feas_pol,
            deltas = [δ],
            min_fraction_shifted = 0.0,
            min_relative_ess = 0.0,
            folds = folds,
            learners_trt = learners_trt,
            rng = Random.MersenneTwister(seed),
        )
        Float64(only(screen.relative_ess))
    else
        1.0
    end
    positivity_warning = isnan(rel_ess) || rel_ess < 0.5

    # 4. Run cross-fitted LMTP additive shift via CausalTargeted.run_lmtp_grid
    grid = CausalTargeted.run_lmtp_grid(
        clean_df, trt_col, out_col;
        baseline = adj_cols,
        deltas = [δ],
        folds = folds,
        learners_outcome = learners_outcome,
        learners_trt = learners_trt,
        stratify_by = nothing,
        simultaneous = false,
        parallel = false,
        positivity = false,
        policy = feas_pol,
        weight_truncation = false,
        rng = Random.MersenneTwister(seed),
    )
    row = first(DataFrames.eachrow(grid))
    code = to_estimation_julia_code(
        trt_col, out_col, adj_cols, δ;
        folds, learners_outcome, learners_trt, seed,
        bounds = (Float64(L), Float64(U)),
    )

    return (;
        status = :estimated,
        reason = positivity_warning ?
            "Positivity warning: relative ESS is low ($(isnan(rel_ess) ? "NaN" : round(rel_ess; digits = 3))); interpret shifted estimate cautiously." :
            "Estimated under validated $(q.strategy) certificate.",
        strategy = q.strategy,
        certificate = q.certificate,
        missing_nodes = String[],
        adjustment_cols = adj_cols,
        shift_delta = δ,
        estimate = Float64(row.est),
        se = Float64(row.se),
        ci_low = Float64(row.lwr),
        ci_high = Float64(row.upr),
        relative_ess = rel_ess,
        positivity_warning,
        code,
    )
end

"""
    to_estimation_julia_code(trt, outcome, baseline, delta; folds, learners_outcome, learners_trt, seed) -> String

Emit runnable `CausalTargeted.jl` Julia code reproducing the certified LMTP
additive-shift estimate.
"""
function to_estimation_julia_code(
    trt::Symbol,
    outcome::Symbol,
    baseline::Vector{Symbol},
    delta::Float64;
    folds::Int = 3,
    learners_outcome = (:glm,),
    learners_trt = (:glm,),
    seed::Int = 42,
    bounds::Union{Nothing, Tuple{Float64, Float64}} = nothing,
)
    io = IOBuffer()
    println(io, "using CausalTargeted, DataFrames, Random")
    println(io)
    println(io, "# Certified backdoor adjustment set: ", repr(baseline))
    if bounds === nothing
        println(io, "L, U = extrema(df[!, ", repr(trt), "])")
    else
        println(io, "L, U = ", bounds[1], ", ", bounds[2])
    end
    println(io, "policy = feasible_additive_shift_policy(L, U; sd_scale = 1.0)")
    println(io, "result = run_lmtp_grid(")
    println(io, "    df, ", repr(trt), ", ", repr(outcome), ";")
    println(io, "    baseline = ", repr(baseline), ",")
    println(io, "    deltas = [", delta, "],")
    println(io, "    folds = ", folds, ",")
    println(io, "    learners_outcome = ", repr(learners_outcome), ",")
    println(io, "    learners_trt = ", repr(learners_trt), ",")
    println(io, "    stratify_by = nothing,")
    println(io, "    simultaneous = false,")
    println(io, "    parallel = false,")
    println(io, "    positivity = false,")
    println(io, "    policy = policy,")
    println(io, "    weight_truncation = false,")
    println(io, "    rng = MersenneTwister(", seed, "),")
    println(io, ")")
    return String(take!(io))
end
