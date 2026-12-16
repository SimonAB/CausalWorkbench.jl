# SPDX-License-Identifier: MIT

# Keep graphical roles separate from data column names. In particular, a
# mediator–outcome common cause need not be in the total-effect adjustment set.
function _estimate_mediation(state, df; mediator, column_map, δ, folds, learners_outcome, seed)
    block(reason; kwargs...) = _blocked_estimation_result(;
        reason, estimator = :mediation, strategy = :mediation_interventional,
        shift_delta = δ, kwargs...)
    cd = _build_causal_dynamics_graph(state)
    cd.ok || return block(cd.reason)
    isempty(cd.latent_indices) || return block("Mediation requires a fully observed DAG without bidirected edges.")
    mediator === nothing && return block("Name one mediator on the exposure–outcome path.")
    mid = _resolve_workbench_node(state, mediator)
    mid === nothing && return block("Unknown mediator $mediator.")
    x, y = cd.exposure, cd.outcome
    mid in (x, y) && return block("Choose a mediator distinct from exposure and outcome.")
    g = cd.graph
    a, m, b = (cd.id_to_idx[id] for id in (x, mid, y))
    Graphs.has_path(g, a, m) && Graphs.has_path(g, m, b) ||
        return block("The mediator must lie on a directed exposure–outcome path.")
    q = CausalDynamics.MediationQuery(cd.node_names[a], cd.node_names[b], [cd.node_names[m]])
    cert = CausalDynamics.identify(g, q; node_names = cd.node_names)
    # The simple browser model does not fit post-treatment covariate histories.
    parents = union(Graphs.inneighbors(g, a), Graphs.inneighbors(g, m), Graphs.inneighbors(g, b))
    baseline = [cd.ids[i] for i in parents if i != a && i != m]
    issubset(state.query.conditioning, baseline) ||
        return block("For mediation, condition only on baseline parents of the exposure, mediator or outcome."; certificate = cert)
    if !isempty(cert.moc) || any(id -> Graphs.has_path(g, a, cd.id_to_idx[id]), baseline)
        return block("Post-treatment adjustment requires a separate mediation model. Use CausalMediation with an explicit intermediate history."; certificate = cert)
    end
    ids = [x, mid, y, baseline...]
    bound = _graph_columns(state, df, column_map)
    absent = [id.value for id in ids if !haskey(bound.mapped, id)]
    isempty(absent) || return block("Map every required mediation column."; certificate = cert, missing_nodes = absent)
    _overlapping_estimation_columns(bound, ids) &&
        return block("Each mediation role needs a distinct data column."; certificate = cert)
    cols = [bound.mapped[id] for id in ids]
    trt, med, out = cols
    adj = cols[4:end]
    2 <= folds <= DataFrames.nrow(df) || throw(ArgumentError("Invalid mediation fold count."))
    for col in cols
        raw = df[!, col]
        col == med && all(v -> v isa AbstractString, raw) && continue
        all(v -> v isa Real && !(v isa Bool) && isfinite(v), raw) ||
            throw(ArgumentError("Expected complete finite numeric data in $col, or string labels for the mediator."))
    end
    for col in (trt, med)
        all(==(first(df[!, col])), df[!, col]) &&
            return block("Column $col has no variation."; certificate = cert)
    end

    # Fit with mapped column names so the exported call can use the original df.
    spec = CausalMediation.MediationSpec(trt, out; mediators = [med], covariates = adj)
    fit = CausalMediation.run_mediation(spec, df; deltas = [δ], estimator = :plugin,
        folds, learners = learners_outcome, rng = MersenneTwister(seed),
        parallel = false, stratify_by = nothing)
    (; nde, nie, te) = fit.estimates
    all(isfinite, (nde, nie, te)) ||
        return block("Mediation fit unavailable ($(fit.se.inference_status)). Check support and model fit."; certificate = cert)
    code = """
    import CausalMediation, Random
    spec = CausalMediation.MediationSpec($(repr(trt)), $(repr(out)); mediators = $(repr([med])), covariates = $(repr(adj)))
    fit = CausalMediation.run_mediation(spec, df; deltas = [$δ], estimator = :plugin,
        folds = $folds, learners = $(repr(learners_outcome)), rng = Random.MersenneTwister($seed),
        parallel = false, stratify_by = nothing)
    fit.estimates
    """
    target = state.query.estimand
    estimate = target === :direct ? nde : target === :indirect ? nie : te
    return (; status = :estimated, estimator = :mediation, strategy = cert.strategy,
        certificate = cert, missing_nodes = String[], adjustment_cols = adj, shift_delta = δ,
        estimate, nde, nie, te, inference_status = fit.se.inference_status,
        se = nothing, ci_low = nothing, ci_high = nothing, relative_ess = nothing,
        positivity_warning = false, code,
        reason = "Interventional $target effect of a bounded shift. Plug-in estimates only. Check overlap and model assumptions.")
end
