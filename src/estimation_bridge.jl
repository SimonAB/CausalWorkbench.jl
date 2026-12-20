# SPDX-License-Identifier: MIT

const _WORKBENCH_ESTIMATORS = (:lmtp_grid, :discrete_lmtp, :iv_2sls, :frontdoor, :proximal_2sls, :mediation)

function _blocked_estimation_result(;
    reason::AbstractString,
    strategy::Symbol,
    certificate = nothing,
    missing_nodes::Vector{String} = String[],
    adjustment_cols::Vector{Symbol} = Symbol[],
    shift_delta::Union{Nothing, Float64} = nothing,
    estimator::Symbol = :lmtp_grid,
)
    return (;
        status = :blocked,
        estimator,
        reason,
        strategy,
        certificate,
        missing_nodes,
        adjustment_cols,
        shift_delta,
        estimate = nothing,
        se = nothing,
        ci_low = nothing,
        ci_high = nothing,
        relative_ess = nothing,
        positivity_warning = false,
        code = "",
    )
end

function _resolve_workbench_node(state::DAGState, sym::Symbol)
    direct = NodeID(string(sym))
    haskey(state.semantics.nodes, direct) && return direct
    for id in state.semantics.order
        Symbol(state.semantics.nodes[id].label) == sym && return id
    end
    return nothing
end

function _build_causal_dynamics_graph(state::DAGState)
    length(state.query.exposure) == 1 && length(state.query.outcome) == 1 ||
        return (; ok = false, reason = "Select one exposure and one outcome.")
    exposure = only(state.query.exposure)
    outcome = only(state.query.outcome)
    exposure != outcome ||
        return (; ok = false, reason = "Choose distinct exposure and outcome nodes.")
    state.semantics.graph_kind === :dag ||
        return (; ok = false, reason = "Identification requires a directed acyclic graph.")
    if any(edge -> something(edge.lag, 0) != 0, state.semantics.edges) ||
            any(node -> haskey(node.metadata, :temporal_support), values(state.semantics.nodes))
        return (; ok = false, reason = "Temporal identification requires a temporal model and query.")
    end

    latent_ids = Set(state.query.latent)
    for nd in values(state.semantics.nodes)
        nd.node_type === Latent && push!(latent_ids, nd.id)
    end
    if exposure in latent_ids || outcome in latent_ids || any(in(latent_ids), state.query.conditioning)
        return (; ok = false, reason = "Exposure, outcome, and conditioning nodes must be observed.")
    end
    if exposure in state.query.conditioning || outcome in state.query.conditioning
        return (; ok = false, reason = "Conditioning must exclude the exposure and outcome.")
    end

    (; graph, id_to_idx) = DAGMakie.derive_graph(state)
    ids = state.semantics.order
    node_names = Dict{Int, Symbol}(i => Symbol(id.value) for (i, id) in enumerate(ids))
    latent_indices = Set{Int}(id_to_idx[id] for id in latent_ids)
    latent_syms = Symbol[Symbol(id.value) for id in ids if id in latent_ids]

    for edge in state.semantics.edges
        edge.edge_type === DAGMakie.Bidirected || continue
        Graphs.add_vertex!(graph)
        u = Graphs.nv(graph)
        Graphs.add_edge!(graph, u, id_to_idx[edge.src])
        Graphs.add_edge!(graph, u, id_to_idx[edge.dst])
        push!(latent_indices, u)
        u_sym = Symbol("__latent_bidirected_", u)
        node_names[u] = u_sym
        push!(latent_syms, u_sym)
    end

    return (;
        ok = true,
        reason = "",
        graph,
        id_to_idx,
        ids,
        node_names,
        latent_ids,
        latent_indices,
        latent_syms,
        exposure,
        outcome,
    )
end

function _estimation_frame(bound, required_ids::Vector{NodeID}; graph_names::Bool = false)
    col_pos = Dict(id => i for (i, id) in enumerate(bound.ids))
    cols = [
        (graph_names ? Symbol(id.value) : bound.mapped[id]) =>
            copy(view(bound.matrix, :, col_pos[id]))
        for id in required_ids
    ]
    return DataFrames.DataFrame(cols; copycols = false)
end

function _overlapping_estimation_columns(bound, ids)
    return !allunique(bound.mapped[id] for id in ids)
end

"""
    estimate_from_workbench(state::DAGState, df::DataFrame;
        shift_delta=0.5, column_map=Dict(), folds=3,
        learners_outcome=(:glm,), learners_trt=(:glm,), seed=42,
        estimator=:lmtp_grid, instrument=nothing, mediator=nothing,
        nce=nothing, nco=nothing, treat_val=1, control_val=0)

Gate `CausalTargeted.jl` and `CausalMediation.jl` estimation behind a valid `CausalDynamics` / `DAGMakie`
identification certificate. Supports:
- `:lmtp_grid` (default): backdoor/covariate-adjustment cross-fitted LMTP additive shift
- `:discrete_lmtp`: backdoor/covariate-adjustment cross-fitted discrete static contrast
- `:iv_2sls`: `InstrumentalVariableQuery`-certified 2SLS (`run_iv_estimator`)
- `:mediation`: interventional direct and indirect plug-in estimates for one named mediator
- `:frontdoor`: `FrontdoorQuery`-certified frontdoor EIF (`run_frontdoor_estimator`)
- `:proximal_2sls`: `ProximalQuery`-certified proximal linear bridge (`run_proximal_gformula`)

Refuses estimation (returning `status = :blocked`) when identification fails,
the graph is in intervention preview or a direct or indirect query uses a non-mediation estimator.
Required nodes must map to distinct columns. Invalid data, including mapped columns
containing `missing`, raise `ArgumentError`. The IV and proximal routes additionally
rely on the statistical assumptions of their linear models.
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
    estimator::Symbol = :lmtp_grid,
    instrument::Union{Nothing, Symbol} = nothing,
    mediator::Union{Nothing, Symbol} = nothing,
    nce::Union{Nothing, Symbol} = nothing,
    nco::Union{Nothing, Symbol} = nothing,
    treat_val = 1,
    control_val = 0,
)
    estimator in _WORKBENCH_ESTIMATORS || throw(ArgumentError(
        "Unsupported estimator :$estimator; choose from $(_WORKBENCH_ESTIMATORS).",
    ))
    if !isempty(state.query.intervention_preview) || (estimator !== :mediation && state.query.estimand !== :total)
        return _blocked_estimation_result(;
            reason = "Estimation requires the observational graph and a total-effect query.",
            strategy = :unsupported_model_class, estimator,
        )
    end

    δ = if estimator in (:lmtp_grid, :mediation)
        shift_delta isa Bool && throw(ArgumentError("shift_delta must be numeric, not Bool."))
        val = Float64(shift_delta)
        isfinite(val) || throw(ArgumentError("shift_delta must be finite."))
        val
    else
        0.0
    end
    t_val, c_val = if estimator in (:discrete_lmtp, :proximal_2sls)
        all(x -> x isa Real && !(x isa Bool) && isfinite(Float64(x)), (treat_val, control_val)) ||
            throw(ArgumentError("treat_val and control_val must be finite real numbers."))
        t, c = Float64(treat_val), Float64(control_val)
        t != c || throw(ArgumentError("treat_val and control_val must differ."))
        t, c
    else
        1.0, 0.0
    end

    if estimator === :mediation
        return _estimate_mediation(state, df; mediator, column_map, δ, folds, learners_outcome, seed)
    elseif estimator in (:lmtp_grid, :discrete_lmtp)
        2 <= folds <= DataFrames.nrow(df) || throw(ArgumentError("folds must lie in 2:$(DataFrames.nrow(df))."))
        return _estimate_backdoor_workbench(
            state, df;
            estimator, δ, column_map, folds, learners_outcome, learners_trt, seed,
            t_val, c_val,
        )
    elseif estimator === :iv_2sls
        return _estimate_iv_workbench(state, df; column_map, instrument)
    elseif estimator === :frontdoor
        return _estimate_frontdoor_workbench(state, df; column_map, mediator)
    else
        return _estimate_proximal_workbench(state, df; column_map, nce, nco, t_val, c_val)
    end
end

function _estimate_backdoor_workbench(
    state::DAGState,
    df::DataFrames.DataFrame;
    estimator::Symbol,
    δ::Float64,
    column_map::AbstractDict,
    folds::Int,
    learners_outcome,
    learners_trt,
    seed::Int,
    t_val::Float64,
    c_val::Float64,
)
    delta_out = estimator === :lmtp_grid ? δ : nothing

    # 1. Certificate gate: require a valid backdoor / covariate-adjustment identification
    q = DAGMakie.evaluate_query(state)
    if q.status !== :identified || !(q.strategy in (:backdoor, :covariate_adjustment))
        reason = isempty(q.diagnostics) ?
            "Estimation blocked: effect is not identified via backdoor or covariate adjustment (status=$(q.status), strategy=$(q.strategy))." :
            "Estimation blocked: " * join(q.diagnostics, " ")
        return _blocked_estimation_result(;
            reason, strategy = q.strategy, certificate = q.certificate,
            shift_delta = delta_out, estimator,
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
        return _blocked_estimation_result(;
            reason = "Estimation blocked: required variable(s) not mapped in dataset: " * join(missing_names, ", ") * ".",
            strategy = q.strategy, certificate = q.certificate,
            missing_nodes = [id.value for id in missing_ids],
            shift_delta = delta_out, estimator,
        )
    end

    trt_col = bound.mapped[exp_id]
    out_col = bound.mapped[out_id]
    adj_cols = Symbol[bound.mapped[id] for id in adj_ids]
    if _overlapping_estimation_columns(bound, required_ids)
        return _blocked_estimation_result(;
            reason = "Estimation blocked: required nodes must map to distinct dataset columns.",
            strategy = q.strategy, certificate = q.certificate, estimator, shift_delta = delta_out,
        )
    end
    clean_df = _estimation_frame(bound, required_ids)

    a_vals = clean_df[!, trt_col]
    sd_a = std(a_vals)
    L, U = extrema(a_vals)
    if !(sd_a > 0 && U > L)
        return _blocked_estimation_result(;
            reason = "Estimation blocked: exposure column :$trt_col has zero variation.",
            strategy = q.strategy, certificate = q.certificate,
            adjustment_cols = adj_cols, shift_delta = delta_out, estimator,
        )
    end

    if estimator === :discrete_lmtp
        levels_obs = sort!(unique(a_vals))
        if length(levels_obs) > 12
            return _blocked_estimation_result(;
                reason = "Estimation blocked: discrete_lmtp requires a discrete exposure with at most 12 distinct values (got $(length(levels_obs))).",
                strategy = q.strategy, certificate = q.certificate,
                adjustment_cols = adj_cols, shift_delta = nothing, estimator,
            )
        end
        if !(t_val in levels_obs && c_val in levels_obs)
            return _blocked_estimation_result(;
                reason = "Estimation blocked: both requested treatment levels must occur in the dataset.",
                strategy = q.strategy, certificate = q.certificate,
                adjustment_cols = adj_cols, estimator,
            )
        end
        arm_hi, arm_ref, levels_vec = t_val, c_val, levels_obs
        res = CausalTargeted.run_discrete_lmtp_contrast(
            clean_df, trt_col, out_col;
            arm_hi = arm_hi,
            arm_ref = arm_ref,
            levels = levels_vec,
            baseline = adj_cols,
            folds = folds,
            rng = Random.MersenneTwister(seed),
            learners_outcome = learners_outcome,
            learners_trt = learners_trt,
            weight_truncation = false,
        )
        positivity_warning = !res.positivity.ok || !isfinite(res.se)
        code = _to_discrete_lmtp_code(
            trt_col, out_col, adj_cols, arm_hi, arm_ref, levels_vec;
            folds, learners_outcome, learners_trt, seed,
        )
        return (;
            status = :estimated,
            estimator,
            reason = positivity_warning ?
                "Positivity warning: discrete arm support is incomplete under $(q.strategy); SE/CI unavailable." :
                "Estimated discrete contrast under validated $(q.strategy) certificate.",
            strategy = q.strategy,
            certificate = q.certificate,
            missing_nodes = String[],
            adjustment_cols = adj_cols,
            shift_delta = nothing,
            estimate = Float64(res.estimate),
            se = Float64(res.se),
            ci_low = Float64(res.lower),
            ci_high = Float64(res.upper),
            relative_ess = nothing,
            positivity_warning,
            code,
        )
    end

    # 3. Screen positivity / relative ESS via CausalTargeted.screen_feasible_additive_shifts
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
        estimator,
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

function _estimate_iv_workbench(
    state::DAGState,
    df::DataFrames.DataFrame;
    column_map::AbstractDict,
    instrument::Union{Nothing, Symbol},
)
    cd = _build_causal_dynamics_graph(state)
    cd.ok || return _blocked_estimation_result(;
        reason = "Estimation blocked: " * cd.reason,
        strategy = :instrumental_variable,
        estimator = :iv_2sls,
    )

    exp_id = cd.exposure
    out_id = cd.outcome
    cond_ids = collect(state.query.conditioning)
    cond_set = Set{Int}(cd.id_to_idx[id] for id in cond_ids)
    x_idx = cd.id_to_idx[exp_id]
    y_idx = cd.id_to_idx[out_id]

    inst_id = if instrument === nothing
        cand = [
            v for v in CausalDynamics.find_instruments(cd.graph, x_idx, y_idx; conditioning = cond_set)
            if !(v in cd.latent_indices) && v <= length(cd.ids)
        ]
        isempty(cand) ? nothing : cd.ids[first(sort!(cand))]
    else
        _resolve_workbench_node(state, instrument)
    end

    if inst_id === nothing
        msg = instrument === nothing ?
            "Estimation blocked: no valid observed instrumental variable found in the graph." :
            "Estimation blocked: instrument :$instrument is not a node in the graph."
        return _blocked_estimation_result(;
            reason = msg, strategy = :instrumental_variable, estimator = :iv_2sls,
        )
    end
    if inst_id in cd.latent_ids
        return _blocked_estimation_result(;
            reason = "Estimation blocked: instrument $(inst_id.value) is marked latent.",
            strategy = :instrumental_variable, estimator = :iv_2sls,
        )
    end

    exp_sym = Symbol(exp_id.value)
    out_sym = Symbol(out_id.value)
    inst_sym = Symbol(inst_id.value)
    cond_syms = Symbol[Symbol(id.value) for id in cond_ids]

    iv_query = CausalDynamics.InstrumentalVariableQuery(
        exp_sym, out_sym;
        instrument = inst_sym,
        conditioning = isempty(cond_syms) ? nothing : cond_syms,
    )
    cert = CausalDynamics.identify(cd.graph, iv_query; node_names = cd.node_names)
    if !(cert.identifiable && cert.identification_status === :identified && cert.strategy === :instrumental_variable)
        return _blocked_estimation_result(;
            reason = "Estimation blocked: :$inst_sym is not a valid instrumental variable for $exp_sym -> $out_sym.",
            strategy = cert.strategy, certificate = cert, estimator = :iv_2sls,
        )
    end

    bound = bind_data_columns(state, df; column_map)
    required_ids = vcat([exp_id, out_id, inst_id], cond_ids)
    missing_ids = [id for id in required_ids if !haskey(bound.mapped, id)]
    if !isempty(missing_ids)
        missing_names = [state.semantics.nodes[id].label for id in missing_ids]
        return _blocked_estimation_result(;
            reason = "Estimation blocked: required variable(s) not mapped in dataset: " * join(missing_names, ", ") * ".",
            strategy = cert.strategy, certificate = cert,
            missing_nodes = [id.value for id in missing_ids], estimator = :iv_2sls,
        )
    end

    trt_col = bound.mapped[exp_id]
    out_col = bound.mapped[out_id]
    inst_col = bound.mapped[inst_id]
    adj_cols = Symbol[bound.mapped[id] for id in cond_ids]
    if _overlapping_estimation_columns(bound, required_ids)
        return _blocked_estimation_result(;
            reason = "Estimation blocked: required nodes must map to distinct dataset columns.",
            strategy = cert.strategy, certificate = cert, estimator = :iv_2sls,
        )
    end
    est_df = _estimation_frame(bound, required_ids; graph_names = true)

    if std(est_df[!, exp_sym]) == 0.0 || std(est_df[!, inst_sym]) == 0.0
        return _blocked_estimation_result(;
            reason = "Estimation blocked: exposure or instrument has zero variance.",
            strategy = cert.strategy, certificate = cert,
            adjustment_cols = adj_cols, estimator = :iv_2sls,
        )
    end

    res = CausalTargeted.run_iv_estimator(
        est_df, out_sym, exp_sym, inst_sym;
        covariates = cond_syms,
        identification = cert,
    )
    code = _to_iv_code(out_col, trt_col, inst_col, adj_cols)
    # Older CausalTargeted releases can supply only the Wald result.
    wald = get(res, :wald_status, res.weak_instrument_warning ? :weak_instrument : :available)
    sets = get(res, :confidence_set, nothing)
    cs_reason = get(res, :confidence_set_reason, nothing)
    if isnothing(sets) && isnothing(cs_reason)
        cs_reason = "Update CausalTargeted for Anderson–Rubin inference."
    end
    reason = if wald === :available
        "Estimated via 2SLS under the instrumental-variable certificate." *
        (isnothing(sets) ? " Anderson–Rubin confidence set unavailable: $(cs_reason)" : "")
    else
        warning = wald === :unavailable ? "No unique 2SLS estimate." : "Weak instrument (first-stage F = $(round(res.first_stage_f; digits = 2)))."
        warning * (isnothing(sets) ? " Wald interval withheld. $(cs_reason)" :
            " Use the Anderson–Rubin confidence set. The Wald interval is withheld.")
    end

    return (;
        status = :estimated,
        estimator = :iv_2sls,
        reason,
        strategy = cert.strategy,
        certificate = cert,
        missing_nodes = String[],
        adjustment_cols = adj_cols,
        shift_delta = nothing,
        estimate = ismissing(res.estimate) ? nothing : Float64(res.estimate),
        se = wald === :available ? res.se : nothing,
        ci_low = wald === :available ? res.ci_lower : nothing,
        ci_high = wald === :available ? res.ci_upper : nothing,
        wald_status = wald,
        inference_status = isnothing(sets) ? wald : :available,
        confidence_set = sets,
        confidence_set_method = get(res, :confidence_set_method, nothing),
        confidence_level = get(res, :confidence_level, nothing),
        confidence_set_reason = cs_reason,
        relative_ess = nothing,
        positivity_warning = false,
        code,
    )
end

function _estimate_frontdoor_workbench(
    state::DAGState,
    df::DataFrames.DataFrame;
    column_map::AbstractDict,
    mediator::Union{Nothing, Symbol},
)
    if !isempty(state.query.conditioning)
        return _blocked_estimation_result(;
            reason = "Estimation blocked: the frontdoor certificate only supports an unconditioned query.",
            strategy = :frontdoor, estimator = :frontdoor,
        )
    end
    cd = _build_causal_dynamics_graph(state)
    cd.ok || return _blocked_estimation_result(;
        reason = "Estimation blocked: " * cd.reason,
        strategy = :frontdoor,
        estimator = :frontdoor,
    )

    exp_id = cd.exposure
    out_id = cd.outcome
    x_idx = cd.id_to_idx[exp_id]
    y_idx = cd.id_to_idx[out_id]

    med_id = if mediator === nothing
        candidates = CausalDynamics.find_frontdoor_mediators(cd.graph, x_idx, y_idx)
        idx = findfirst(m -> only(m) <= length(cd.ids) && !(only(m) in cd.latent_indices), candidates)
        idx === nothing ? nothing : cd.ids[only(candidates[idx])]
    else
        _resolve_workbench_node(state, mediator)
    end

    if med_id === nothing
        msg = mediator === nothing ?
            "Estimation blocked: no valid observed singleton frontdoor mediator found in the graph." :
            "Estimation blocked: mediator :$mediator is not a node in the graph."
        return _blocked_estimation_result(;
            reason = msg, strategy = :frontdoor, estimator = :frontdoor,
        )
    end
    if med_id in cd.latent_ids
        return _blocked_estimation_result(;
            reason = "Estimation blocked: mediator $(med_id.value) is marked latent.",
            strategy = :frontdoor, estimator = :frontdoor,
        )
    end

    exp_sym = Symbol(exp_id.value)
    out_sym = Symbol(out_id.value)
    med_sym = Symbol(med_id.value)

    fd_query = CausalDynamics.FrontdoorQuery(exp_sym, out_sym; mediators = [med_sym])
    cert = CausalDynamics.identify(cd.graph, fd_query; node_names = cd.node_names)
    med_verified = cert.identifiable &&
        cert.identification_status === :identified &&
        cert.strategy === :frontdoor &&
        (med_sym in Symbol.(cert.mediators))
    if !med_verified
        return _blocked_estimation_result(;
            reason = "Estimation blocked: :$med_sym does not satisfy Pearl's frontdoor criterion for $exp_sym -> $out_sym.",
            strategy = cert.strategy, certificate = cert, estimator = :frontdoor,
        )
    end

    bound = bind_data_columns(state, df; column_map)
    required_ids = [exp_id, out_id, med_id]
    missing_ids = [id for id in required_ids if !haskey(bound.mapped, id)]
    if !isempty(missing_ids)
        missing_names = [state.semantics.nodes[id].label for id in missing_ids]
        return _blocked_estimation_result(;
            reason = "Estimation blocked: required variable(s) not mapped in dataset: " * join(missing_names, ", ") * ".",
            strategy = cert.strategy, certificate = cert,
            missing_nodes = [id.value for id in missing_ids], estimator = :frontdoor,
        )
    end

    trt_col = bound.mapped[exp_id]
    out_col = bound.mapped[out_id]
    med_col = bound.mapped[med_id]
    adj_cols = Symbol[]
    if _overlapping_estimation_columns(bound, required_ids)
        return _blocked_estimation_result(;
            reason = "Estimation blocked: required nodes must map to distinct dataset columns.",
            strategy = cert.strategy, certificate = cert, estimator = :frontdoor,
        )
    end
    est_df = _estimation_frame(bound, required_ids; graph_names = true)

    if std(est_df[!, exp_sym]) == 0.0 || std(est_df[!, med_sym]) == 0.0
        return _blocked_estimation_result(;
            reason = "Estimation blocked: exposure or mediator has zero variance.",
            strategy = cert.strategy, certificate = cert,
            adjustment_cols = adj_cols, estimator = :frontdoor,
        )
    end

    res = CausalTargeted.run_frontdoor_estimator(
        est_df, out_sym, exp_sym, med_sym;
        identification = cert,
    )
    code = _to_frontdoor_code(out_col, trt_col, med_col, adj_cols)

    status = get(res, :inference_status, :unchecked_score)
    available = status === :available
    return (;
        status = :estimated,
        estimator = :frontdoor,
        inference_status = status,
        score_diagnostics = get(res, :score_diagnostics, nothing),
        gaussian_ratio_index = get(res, :gaussian_ratio_index, nothing),
        reason = available ? "Estimated via the frontdoor criterion." :
            status === :unstable_density_ratio ? "The fitted Gaussian derivative weight lacks a finite second moment. Ordinary interval withheld." :
            status === :modified_score ? "Numerical safeguards changed the frontdoor score. Check overlap. Ordinary interval withheld." :
            status === :degenerate_score ? "The frontdoor influence score is degenerate (zero variance). Ordinary interval withheld." :
            "Score diagnostics unavailable. Update CausalTargeted for frontdoor inference.",
        strategy = cert.strategy,
        certificate = cert,
        missing_nodes = String[],
        adjustment_cols = adj_cols,
        shift_delta = nothing,
        estimate = Float64(res.estimate),
        se = available ? res.se : nothing,
        ci_low = available ? res.ci_lower : nothing,
        ci_high = available ? res.ci_upper : nothing,
        relative_ess = nothing,
        positivity_warning = status in (:modified_score, :unstable_density_ratio),
        code,
    )
end

function _estimate_proximal_workbench(
    state::DAGState,
    df::DataFrames.DataFrame;
    column_map::AbstractDict,
    nce::Union{Nothing, Symbol},
    nco::Union{Nothing, Symbol},
    t_val::Float64,
    c_val::Float64,
)
    cd = _build_causal_dynamics_graph(state)
    cd.ok || return _blocked_estimation_result(;
        reason = "Estimation blocked: " * cd.reason,
        strategy = :proximal_bridge,
        estimator = :proximal_2sls,
    )

    if nce === nothing || nco === nothing
        return _blocked_estimation_result(;
            reason = "Estimation blocked: proximal_2sls requires both nce and nco node symbols.",
            strategy = :proximal_bridge, estimator = :proximal_2sls,
        )
    end

    exp_id = cd.exposure
    out_id = cd.outcome
    cond_ids = collect(state.query.conditioning)
    nce_id = _resolve_workbench_node(state, nce)
    nco_id = _resolve_workbench_node(state, nco)

    if nce_id === nothing || nco_id === nothing
        return _blocked_estimation_result(;
            reason = "Estimation blocked: nce (:$nce) or nco (:$nco) is not a node in the graph.",
            strategy = :proximal_bridge, estimator = :proximal_2sls,
        )
    end
    if nce_id in cd.latent_ids || nco_id in cd.latent_ids
        return _blocked_estimation_result(;
            reason = "Estimation blocked: negative controls nce and nco must be observed nodes.",
            strategy = :proximal_bridge, estimator = :proximal_2sls,
        )
    end
    core_ids = [exp_id, out_id, nce_id, nco_id]
    if length(unique(core_ids)) < 4 || !isdisjoint(Set(core_ids), Set(cond_ids))
        return _blocked_estimation_result(;
            reason = "Estimation blocked: treatment, outcome, nce, nco, and conditioning covariates must be distinct nodes.",
            strategy = :proximal_bridge, estimator = :proximal_2sls,
        )
    end

    exp_sym = Symbol(exp_id.value)
    out_sym = Symbol(out_id.value)
    nce_sym = Symbol(nce_id.value)
    nco_sym = Symbol(nco_id.value)
    cond_syms = Symbol[Symbol(id.value) for id in cond_ids]

    pq = CausalDynamics.ProximalQuery(
        exp_sym, out_sym, nce_sym, nco_sym;
        covariates = isempty(cond_syms) ? nothing : cond_syms,
        latent = isempty(cd.latent_syms) ? nothing : cd.latent_syms,
    )
    cert = CausalDynamics.identify(cd.graph, pq; node_names = cd.node_names)
    if !(cert.identifiable && cert.identification_status === :identified && cert.strategy === :proximal_bridge)
        return _blocked_estimation_result(;
            reason = "Estimation blocked: proximal identification criteria failed (" * join(string.(cert.assumptions), ", ") * ").",
            strategy = cert.strategy, certificate = cert, estimator = :proximal_2sls,
        )
    end

    bound = bind_data_columns(state, df; column_map)
    required_ids = vcat(core_ids, cond_ids)
    missing_ids = [id for id in required_ids if !haskey(bound.mapped, id)]
    if !isempty(missing_ids)
        missing_names = [state.semantics.nodes[id].label for id in missing_ids]
        return _blocked_estimation_result(;
            reason = "Estimation blocked: required variable(s) not mapped in dataset: " * join(missing_names, ", ") * ".",
            strategy = cert.strategy, certificate = cert,
            missing_nodes = [id.value for id in missing_ids], estimator = :proximal_2sls,
        )
    end

    trt_col = bound.mapped[exp_id]
    out_col = bound.mapped[out_id]
    nce_col = bound.mapped[nce_id]
    nco_col = bound.mapped[nco_id]
    adj_cols = Symbol[bound.mapped[id] for id in cond_ids]
    if _overlapping_estimation_columns(bound, required_ids)
        return _blocked_estimation_result(;
            reason = "Estimation blocked: required nodes must map to distinct dataset columns.",
            strategy = cert.strategy, certificate = cert, estimator = :proximal_2sls,
        )
    end
    est_df = _estimation_frame(bound, required_ids; graph_names = true)

    res = CausalTargeted.run_proximal_gformula(
        est_df, out_sym, exp_sym, nce_sym, nco_sym;
        covariates = cond_syms,
        treat_val = t_val,
        control_val = c_val,
        identification = cert,
    )
    code = _to_proximal_code(out_col, trt_col, nce_col, nco_col, adj_cols, t_val, c_val)

    return (;
        status = :estimated,
        estimator = :proximal_2sls,
        reason = "Estimated via proximal 2SLS linear bridge under validated proximal certificate.",
        strategy = cert.strategy,
        certificate = cert,
        missing_nodes = String[],
        adjustment_cols = adj_cols,
        shift_delta = nothing,
        estimate = Float64(res.estimate),
        se = Float64(res.se),
        ci_low = Float64(res.ci_lower),
        ci_high = Float64(res.ci_upper),
        relative_ess = nothing,
        positivity_warning = false,
        code,
    )
end

function _to_discrete_lmtp_code(
    trt::Symbol, outcome::Symbol, baseline::Vector{Symbol},
    arm_hi, arm_ref, levels::Vector{Float64};
    folds::Int, learners_outcome, learners_trt, seed::Int,
)
    io = IOBuffer()
    println(io, "using CausalTargeted, DataFrames, Random")
    println(io)
    println(io, "result = run_discrete_lmtp_contrast(")
    println(io, "    df, ", repr(trt), ", ", repr(outcome), ";")
    println(io, "    arm_hi = ", repr(arm_hi), ",")
    println(io, "    arm_ref = ", repr(arm_ref), ",")
    println(io, "    levels = ", repr(levels), ",")
    println(io, "    baseline = ", repr(baseline), ",")
    println(io, "    folds = ", folds, ",")
    println(io, "    learners_outcome = ", repr(learners_outcome), ",")
    println(io, "    learners_trt = ", repr(learners_trt), ",")
    println(io, "    weight_truncation = false,")
    println(io, "    rng = MersenneTwister(", seed, "),")
    println(io, ")")
    return String(take!(io))
end

function _to_iv_code(outcome::Symbol, trt::Symbol, instrument::Symbol, covariates::Vector{Symbol})
    io = IOBuffer()
    println(io, "using CausalTargeted, DataFrames")
    println(io)
    println(io, "result = run_iv_estimator(")
    println(io, "    df, ", repr(outcome), ", ", repr(trt), ", ", repr(instrument), ";")
    println(io, "    covariates = ", repr(covariates), ",")
    println(io, ")")
    return String(take!(io))
end

function _to_frontdoor_code(outcome::Symbol, trt::Symbol, mediator::Symbol, covariates::Vector{Symbol})
    io = IOBuffer()
    println(io, "using CausalTargeted, DataFrames")
    println(io)
    println(io, "result = run_frontdoor_estimator(")
    println(io, "    df, ", repr(outcome), ", ", repr(trt), ", ", repr(mediator), ";")
    println(io, "    covariates = ", repr(covariates), ",")
    println(io, ")")
    return String(take!(io))
end

function _to_proximal_code(
    outcome::Symbol, trt::Symbol, nce::Symbol, nco::Symbol,
    covariates::Vector{Symbol}, treat_val::Float64, control_val::Float64,
)
    io = IOBuffer()
    println(io, "using CausalTargeted, DataFrames")
    println(io)
    println(io, "result = run_proximal_gformula(")
    println(io, "    df, ", repr(outcome), ", ", repr(trt), ", ", repr(nce), ", ", repr(nco), ";")
    println(io, "    covariates = ", repr(covariates), ",")
    println(io, "    treat_val = ", repr(treat_val), ",")
    println(io, "    control_val = ", repr(control_val), ",")
    println(io, ")")
    return String(take!(io))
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


function _workbench_confidence_pair(lo, hi)
    function parse_end(x, is_lower::Bool)
        x === nothing && return nothing
        x isa Real && !(x isa Bool) || throw(ArgumentError("Confidence set bound must be real or nothing, got $(typeof(x))."))
        xf = Float64(x)
        isnan(xf) && throw(ArgumentError("Confidence set bound cannot be NaN."))
        if isinf(xf)
            (is_lower ? xf < 0 : xf > 0) || throw(ArgumentError("Invalid infinite confidence set bound $xf."))
            return nothing
        end
        return xf
    end
    a = parse_end(lo, true)
    b = parse_end(hi, false)
    if a !== nothing && b !== nothing && a > b
        throw(ArgumentError("Confidence set interval has lower bound $a > upper bound $b."))
    end
    return (a, b)
end

# JSON null denotes an open end in an interval pair. The outer null means
# no set was computed, whereas [] means the test rejected every candidate.
function _workbench_uncertainty(est)
    pieces = get(est, :confidence_set, nothing)
    return (;
        confidence_set = isnothing(pieces) ? nothing : [_workbench_confidence_pair(a, b) for (a, b) in pieces],
        confidence_set_method = get(est, :confidence_set_method, nothing),
        confidence_level = get(est, :confidence_level, nothing),
        confidence_set_reason = get(est, :confidence_set_reason, nothing),
        wald_status = get(est, :wald_status, nothing),
        score_diagnostics = get(est, :score_diagnostics, nothing),
        gaussian_ratio_index = get(est, :gaussian_ratio_index, nothing),
    )
end
