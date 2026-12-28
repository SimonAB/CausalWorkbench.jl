# SPDX-License-Identifier: MIT

using Test
using CausalWorkbench
using CausalDynamics
using LinearAlgebra
using Random
using Statistics
import Bonito

@testset "VP10.01–04: Uncertainty propagation bridge & MCP parity" begin
    ctx_sampling = (population = :cohort_a, conditioning = :marginal, unit = :subject, pairing = :fit_1)
    ctx_posterior = (population = :cohort_a, conditioning = :observed, unit = :subject, pairing = :mcmc_1)

    @testset "VP10.01: workbench_uncertainty_summary" begin
        cov_mat = [4.0 1.2; 1.2 1.0]
        u_post = joint_uncertainty(
            [:alpha, :beta],
            [2.0, -0.5];
            kind = :posterior,
            context = ctx_posterior,
            covariance = cov_mat,
            diagnostics = (; sampler = :nuts, rhat_max = 1.01),
        )
        s_post = workbench_uncertainty_summary(
            u_post;
            level = 0.90,
            approximation_diagnostics = (; ess_min = 420),
            confidence_sets = [(0.5, 1.5)],
        )
        @test s_post.labels == ["alpha", "beta"]
        @test s_post.estimate ≈ [2.0, -0.5]
        @test s_post.variance ≈ [4.0, 1.0]
        @test s_post.se ≈ [2.0, 1.0]
        @test s_post.interval_interpretation == "posterior_credible"
        @test s_post.available == true
        @test s_post.status == "available"
        @test s_post.available_components.kind == "posterior"
        @test s_post.available_components.source == "analytic"
        @test s_post.available_components.status == "available"
        @test s_post.available_components.iid == false
        @test s_post.available_components.n == 0
        @test s_post.available_components.context["population"] == "cohort_a"
        @test s_post.correlations ≈ [1.0 0.6; 0.6 1.0]
        @test s_post.approximation_diagnostics["sampler"] == "nuts"
        @test s_post.approximation_diagnostics["rhat_max"] ≈ 1.01
        @test s_post.approximation_diagnostics["ess_min"] == 420
        @test s_post.confidence_set_topology == "bounded"
        @test s_post.confidence_set == [[0.5, 1.5]]
        @test s_post.lower[1] ≈ 2.0 - 1.6448536269514722 * 2.0 atol = 1e-6
        @test s_post.upper[1] ≈ 2.0 + 1.6448536269514722 * 2.0 atol = 1e-6
        @test s_post.numerical_precision.available == false
        @test s_post.numerical_precision.mean_mcse === nothing
        @test !isempty(Bonito.JSON.json(s_post))

        # Sampling + IID draws -> mean_mcse populated
        rng = MersenneTwister(101)
        draws = randn(rng, 200, 2) .+ [1.0 3.0]
        u_iid = joint_uncertainty(
            [:x, :y],
            nothing;
            kind = :sampling,
            context = ctx_sampling,
            source = :draws,
            rows = draws,
            ids = collect(1:200),
            iid = true,
            retain = true,
        )
        s_iid = workbench_uncertainty_summary(u_iid)
        @test s_iid.interval_interpretation == "sampling_confidence"
        @test s_iid.numerical_precision.available == true
        @test s_iid.numerical_precision.mean_mcse ≈ mean_mcse(u_iid)
        @test s_iid.available_components.iid == true
        @test s_iid.available_components.n == 200

        # Predictive + fallback kind + custom numerical_precision
        u_pred = joint_uncertainty([:y], [0.4]; kind = :predictive, context = ctx_sampling, covariance = fill(0.25, 1, 1))
        @test workbench_uncertainty_summary(u_pred).interval_interpretation == "predictive_interval"
        u_filt = joint_uncertainty([:x], [0.4]; kind = :filtering, context = ctx_sampling, covariance = fill(0.25, 1, 1))
        s_filt = workbench_uncertainty_summary(u_filt; numerical_precision = (; mcse = [0.002], method = "pf"))
        @test s_filt.interval_interpretation == "filtering"
        @test s_filt.numerical_precision["mcse"] ≈ [0.002]
        @test s_filt.numerical_precision["method"] == "pf"

        # Unavailable & refused statuses
        u_unk = joint_uncertainty([:a, :b], [1.0, 2.0]; kind = :sampling, context = ctx_sampling)
        @test u_unk.status === :unknown_covariance
        s_unk = workbench_uncertainty_summary(u_unk)
        @test s_unk.available == false
        @test s_unk.status == "unknown_covariance"
        @test s_unk.interval_interpretation == "unavailable"
        @test s_unk.variance === nothing
        @test s_unk.se === nothing
        @test s_unk.lower === nothing
        @test s_unk.upper === nothing
        @test s_unk.correlations === nothing
        @test s_unk.confidence_set_topology == "unavailable"
        @test s_unk.confidence_set === nothing

        u_ref = joint_uncertainty([:a, :b], [1.0, 2.0]; kind = :sampling, context = ctx_sampling, status = :blocked)
        s_ref = workbench_uncertainty_summary(u_ref)
        @test s_ref.available == false
        @test s_ref.status == "blocked"
        @test s_ref.interval_interpretation == "unavailable"
        @test s_ref.variance === nothing
        @test s_ref.correlations === nothing

        # Degenerate zero-variance coordinate
        u_deg = joint_uncertainty(
            [:const, :noisy],
            [1.0, 2.5];
            kind = :sampling,
            context = ctx_sampling,
            covariance = [0.0 0.0; 0.0 4.0],
        )
        s_deg = workbench_uncertainty_summary(u_deg)
        @test s_deg.available == true
        @test s_deg.variance == [0.0, 4.0]
        @test s_deg.se == [0.0, 2.0]
        @test s_deg.lower[1] == 1.0 && s_deg.upper[1] == 1.0
        @test s_deg.correlations[1, 1] == 1.0
        @test s_deg.correlations[2, 2] == 1.0
        @test s_deg.correlations[1, 2] === nothing
        @test s_deg.correlations[2, 1] === nothing
        @test Bonito.JSON.parse(Bonito.JSON.json(s_deg))["correlations"] ==
              Any[Any[1.0, nothing], Any[nothing, 1.0]]

        # Confidence-set topologies & _workbench_confidence_pair JSON parity
        @test workbench_uncertainty_summary(u_post; confidence_sets = nothing).confidence_set_topology == "unavailable"
        s_empty = workbench_uncertainty_summary(u_post; confidence_sets = Tuple{Float64, Float64}[])
        @test s_empty.confidence_set_topology == "empty"
        @test isempty(s_empty.confidence_set)
        @test Bonito.JSON.parse(Bonito.JSON.json(s_empty))["confidence_set"] == Any[]

        s_unb = workbench_uncertainty_summary(u_post; confidence_sets = [(-Inf, Inf)])
        @test s_unb.confidence_set_topology == "unbounded"
        @test s_unb.confidence_set == [[nothing, nothing]]
        @test Bonito.JSON.parse(Bonito.JSON.json(s_unb))["confidence_set"] == Any[Any[nothing, nothing]]

        s_half = workbench_uncertainty_summary(u_post; confidence_sets = [(-Inf, 0.25)])
        @test s_half.confidence_set_topology == "unbounded"
        @test s_half.confidence_set == [[nothing, 0.25]]

        s_disc = workbench_uncertainty_summary(u_post; confidence_sets = [(-Inf, 0.00001), (0.00002, Inf)])
        @test s_disc.confidence_set_topology == "disconnected"
        @test s_disc.confidence_set == [[nothing, 0.00001], [0.00002, nothing]]
        @test Bonito.JSON.parse(Bonito.JSON.json(s_disc))["confidence_set"] ==
              Any[Any[nothing, 0.00001], Any[0.00002, nothing]]

        @test_throws ArgumentError workbench_uncertainty_summary(u_post; level = 1.0)
        @test_throws ArgumentError workbench_uncertainty_summary(u_post; level = true)
        @test_throws ArgumentError workbench_uncertainty_summary(u_post; confidence_sets = [(NaN, 1.0)])
        @test_throws ArgumentError workbench_uncertainty_summary(u_post; confidence_sets = [(2.0, 1.0)])
    end

    @testset "VP10.02: compare_policies_workbench" begin
        # Joint multi-policy JointUncertainty
        Σ = [1.0 0.8 0.2; 0.8 1.0 0.1; 0.2 0.1 0.5]
        u_joint = joint_uncertainty(
            [:treat_low, :treat_high, :control],
            [1.4, 2.1, 0.6];
            kind = :sampling,
            context = ctx_sampling,
            covariance = Σ,
        )
        cmp_joint = compare_policies_workbench(u_joint; level = 0.95)
        @test cmp_joint.input_mode == "joint"
        @test cmp_joint.ranking_role == "exploratory_point_ranking"
        @test cmp_joint.automatic_recommendation == "out_of_scope"
        @test cmp_joint.contrast_variance_available == true
        @test [r.policy for r in cmp_joint.point_ranking] == ["treat_high", "treat_low", "control"]
        @test [r.rank for r in cmp_joint.point_ranking] == [1, 2, 3]
        @test length(cmp_joint.contrasts) == 3

        # Check exact agreement with CausalDynamics.contrast_uncertainty
        c_lh = cmp_joint.contrasts[1]
        ref_lh = contrast_uncertainty(u_joint, (treat_low = 1.0, treat_high = -1.0, control = 0.0))
        @test c_lh.policy_a == "treat_low" && c_lh.policy_b == "treat_high"
        @test c_lh.estimate ≈ ref_lh.estimate[1]
        @test c_lh.variance ≈ joint_covariance(ref_lh)[1, 1]
        @test c_lh.se ≈ sqrt(joint_covariance(ref_lh)[1, 1])
        @test c_lh.correlation ≈ 0.8
        @test c_lh.contrast_variance_available == true
        @test c_lh.reason == ""

        # Joint unavailable/refused preserves exploratory ranking and marks contrast variance unavailable
        u_joint_ref = joint_uncertainty(
            [:treat_low, :treat_high, :control],
            [1.4, 2.1, 0.6];
            kind = :sampling,
            context = ctx_sampling,
            status = :refused,
        )
        cmp_ref = compare_policies_workbench(u_joint_ref)
        @test cmp_ref.ranking_role == "exploratory_point_ranking"
        @test cmp_ref.automatic_recommendation == "out_of_scope"
        @test [r.policy for r in cmp_ref.point_ranking] == ["treat_high", "treat_low", "control"]
        @test cmp_ref.contrast_variance_available == false
        @test occursin("refused", cmp_ref.reason)
        @test all(c -> !c.contrast_variance_available && c.variance === nothing && c.se === nothing, cmp_ref.contrasts)

        # Separate marginal policies: NEVER infer zero covariance
        p1 = joint_uncertainty([:policy_a], [1.2]; kind = :sampling, context = ctx_sampling, covariance = fill(0.25, 1, 1))
        p2 = joint_uncertainty([:policy_b], [2.5]; kind = :sampling, context = ctx_sampling, covariance = fill(0.36, 1, 1))
        p3 = joint_uncertainty([:policy_c], [0.8]; kind = :sampling, context = ctx_sampling)
        cmp_marg = compare_policies_workbench([p1, p2, p3])
        @test cmp_marg.input_mode == "marginal_collection"
        @test cmp_marg.ranking_role == "exploratory_point_ranking"
        @test cmp_marg.automatic_recommendation == "out_of_scope"
        @test [r.policy for r in cmp_marg.point_ranking] == ["policy_b", "policy_a", "policy_c"]
        @test cmp_marg.point_ranking[1].se ≈ 0.6
        @test cmp_marg.point_ranking[3].se === nothing
        @test cmp_marg.contrast_variance_available == false
        @test cmp_marg.reason == "absent cross-policy covariance; contrast variance cannot be calculated from marginal inputs alone"
        @test length(cmp_marg.contrasts) == 3
        for c in cmp_marg.contrasts
            @test c.contrast_variance_available == false
            @test c.variance === nothing
            @test c.se === nothing
            @test c.lower === nothing
            @test c.upper === nothing
            @test c.reason == "absent cross-policy covariance; contrast variance cannot be calculated from marginal inputs alone"
        end
    end

    @testset "VP10.03: workbench_trajectory_bands" begin
        rng = MersenneTwister(2026)
        n_draws = 800
        T = 5
        ids = collect(1:n_draws)
        # Correlated latent trajectories for reference and treated
        base = cumsum(0.4 .* randn(rng, n_draws, T); dims = 2)
        treated = base .+ 0.75 .+ 0.1 .* randn(rng, n_draws, T)
        labels_t = [Symbol("t", t) for t in 0:(T - 1)]

        u_ctrl = joint_uncertainty(
            labels_t,
            nothing;
            kind = :posterior,
            context = ctx_posterior,
            source = :draws,
            rows = base,
            ids = ids,
            retain = true,
            iid = true,
        )
        u_trt = joint_uncertainty(
            labels_t,
            nothing;
            kind = :posterior,
            context = ctx_posterior,
            source = :draws,
            rows = treated,
            ids = ids,
            retain = true,
            iid = true,
        )

        bands = workbench_trajectory_bands(u_trt; times = [0.0, 1.0, 2.0, 3.0, 4.0], level = 0.95)
        @test bands.pointwise_available == true
        @test bands.simultaneous_available == true
        @test bands.band_source == "retained_draws"
        @test bands.interval_interpretation == "posterior_credible"
        @test bands.sup_t_critical > bands.z_crit
        @test all(bands.simultaneous_upper .> bands.pointwise_upper)
        @test all(bands.simultaneous_lower .< bands.pointwise_lower)
        @test bands.paired_effect_available == false
        @test bands.paired_effect === nothing

        # Analytic covariance path (Gaussian draws)
        u_analytic = joint_uncertainty(
            labels_t,
            Float64.(u_trt.estimate);
            kind = :sampling,
            context = ctx_sampling,
            covariance = Matrix(joint_covariance(u_trt)),
        )
        bands_gauss = workbench_trajectory_bands(u_analytic; n_sim = 2000, rng = MersenneTwister(99))
        @test bands_gauss.pointwise_available == true
        @test bands_gauss.simultaneous_available == true
        @test bands_gauss.band_source == "gaussian_covariance"
        @test bands_gauss.sup_t_critical > bands_gauss.z_crit
        @test all(bands_gauss.simultaneous_upper .> bands_gauss.pointwise_upper)

        # Paired trajectory effect uncertainty
        bands_paired = workbench_trajectory_bands(u_trt; paired_reference = u_ctrl)
        @test bands_paired.paired_effect_available == true
        pe = bands_paired.paired_effect
        @test pe.available == true
        @test pe.pointwise_available == true
        @test pe.simultaneous_available == true
        @test pe.sup_t_critical > pe.z_crit
        @test all(x -> isapprox(x, 0.75; atol = 0.05), pe.estimate)
        # Paired SE is much smaller than marginal treated SE due to shared base trajectory
        @test all(pe.se .< bands_paired.se)

        # Equal RNG seeds reproduce rows but each rollout receives a distinct
        # draw-batch identity. Pairing within one rollout is valid; pairing
        # across independently produced batches is refused.
        rollout_step(state, arm, θ, k, step_rng) = state + arm + randn(step_rng)
        batch_a = simulate_counterfactual_trajectories(
            _ -> 0.0, 0.0, [:control => 0.0, :treated => 1.0];
            horizon = 2, step_fn = rollout_step, n_draws = 40,
            rng = MersenneTwister(719),
        )
        batch_b = simulate_counterfactual_trajectories(
            _ -> 0.0, 0.0, [:control => 0.0, :treated => 1.0];
            horizon = 2, step_fn = rollout_step, n_draws = 40,
            rng = MersenneTwister(719),
        )
        treated_a = batch_a.trajectories[:treated]
        control_a = batch_a.trajectories[:control]
        treated_b = batch_b.trajectories[:treated]
        @test treated_a.rows == treated_b.rows
        @test batch_a.metadata.draw_batch != batch_b.metadata.draw_batch
        same_batch = workbench_trajectory_bands(treated_a; paired_reference = control_a, n_sim = 40)
        separate_batch = workbench_trajectory_bands(treated_a; paired_reference = treated_b, n_sim = 40)
        @test same_batch.paired_effect_available === true
        @test separate_batch.paired_effect_available === false
        @test occursin("draw_batch", separate_batch.paired_effect.reason)

        # Refusal cases for paired_reference
        # 1. Marginal / unretained rows
        bands_unret = workbench_trajectory_bands(u_trt; paired_reference = u_analytic)
        @test bands_unret.paired_effect_available == false
        @test occursin("retained", bands_unret.paired_effect.reason)

        # 2. Unaligned IDs
        u_ctrl_rev = joint_uncertainty(
            labels_t,
            nothing;
            kind = :posterior,
            context = ctx_posterior,
            source = :draws,
            rows = base,
            ids = reverse(ids),
            retain = true,
            iid = true,
        )
        bands_unaligned = workbench_trajectory_bands(u_trt; paired_reference = u_ctrl_rev)
        @test bands_unaligned.paired_effect_available == false
        @test occursin("unaligned", bands_unaligned.paired_effect.reason)

        # 3. Missing/mismatched pairing
        u_ctrl_diff_pair = joint_uncertainty(
            labels_t,
            nothing;
            kind = :posterior,
            context = (population = :cohort_a, conditioning = :observed, unit = :subject, pairing = :other_fit),
            source = :draws,
            rows = base,
            ids = ids,
            retain = true,
            iid = true,
        )
        bands_bad_pair = workbench_trajectory_bands(u_trt; paired_reference = u_ctrl_diff_pair)
        @test bands_bad_pair.paired_effect_available == false
        @test occursin("pairing", bands_bad_pair.paired_effect.reason)

        # 3b. Incompatible context fields (population, conditioning, horizon), iid, and independent_draws
        u_ctrl_diff_pop = joint_uncertainty(
            labels_t, nothing; kind = :posterior,
            context = merge(ctx_posterior, (population = :cohort_b,)),
            source = :draws, rows = base, ids = ids, retain = true, iid = true,
        )
        bands_bad_pop = workbench_trajectory_bands(u_trt; paired_reference = u_ctrl_diff_pop)
        @test bands_bad_pop.paired_effect_available == false
        @test occursin("population", bands_bad_pop.paired_effect.reason)

        u_ctrl_diff_cond = joint_uncertainty(
            labels_t, nothing; kind = :posterior,
            context = merge(ctx_posterior, (conditioning = :unconditional,)),
            source = :draws, rows = base, ids = ids, retain = true, iid = true,
        )
        bands_bad_cond = workbench_trajectory_bands(u_trt; paired_reference = u_ctrl_diff_cond)
        @test bands_bad_cond.paired_effect_available == false
        @test occursin("conditioning", bands_bad_cond.paired_effect.reason)

        u_ctrl_diff_iid = joint_uncertainty(
            labels_t, nothing; kind = :posterior, context = ctx_posterior,
            source = :draws, rows = base, ids = ids, retain = true, iid = false,
        )
        bands_bad_iid = workbench_trajectory_bands(u_trt; paired_reference = u_ctrl_diff_iid)
        @test bands_bad_iid.paired_effect_available == false
        @test occursin("iid", bands_bad_iid.paired_effect.reason)

        ctx_ind = merge(ctx_posterior, (noise_coupling = :independent_draws,))
        u_ind_a = joint_uncertainty(labels_t, nothing; kind = :posterior, context = ctx_ind,
            source = :draws, rows = u_trt.rows, ids = ids, retain = true, iid = true)
        u_ind_b = joint_uncertainty(labels_t, nothing; kind = :posterior, context = ctx_ind,
            source = :draws, rows = base, ids = ids, retain = true, iid = true)
        bands_ind = workbench_trajectory_bands(u_ind_a; paired_reference = u_ind_b)
        @test bands_ind.paired_effect_available == false
        @test occursin("independent_draws", bands_ind.paired_effect.reason)

        # 4. Unavailable trajectory uncertainty
        u_unavail = joint_uncertainty(labels_t, zeros(T); kind = :sampling, context = ctx_sampling, status = :blocked)
        bands_unavail = workbench_trajectory_bands(u_unavail)
        @test bands_unavail.pointwise_available == false
        @test bands_unavail.simultaneous_available == false
        @test bands_unavail.band_source == "unavailable"
        @test occursin("blocked", bands_unavail.reason)
    end

    @testset "VP10.04: Payload, reproducible Julia code & MCP parity" begin
        rng = MersenneTwister(7)
        draws = randn(rng, 120, 3) .+ [0.5 1.2 1.9]
        ids = collect(1:120)
        u_sup = joint_uncertainty(
            [:t0, :t1, :t2],
            nothing;
            kind = :posterior,
            context = ctx_posterior,
            source = :draws,
            rows = draws,
            ids = ids,
            retain = true,
            iid = true,
            diagnostics = (; rhat_max = 1.005),
        )
        u_ref_traj = joint_uncertainty(
            [:t0, :t1, :t2],
            nothing;
            kind = :posterior,
            context = ctx_posterior,
            source = :draws,
            rows = draws .- 0.4,
            ids = ids,
            retain = true,
            iid = true,
        )
        u_unk = joint_uncertainty([:a, :b], [1.0, 2.0]; kind = :sampling, context = ctx_sampling)
        u_blk = joint_uncertainty([:a, :b], [1.0, 2.0]; kind = :sampling, context = ctx_sampling, status = :blocked)
        u_deg = joint_uncertainty([:c, :n], [1.0, 2.0]; kind = :sampling, context = ctx_sampling, covariance = [0.0 0.0; 0.0 2.25])

        # Reproducible Julia code syntax & sandbox evaluation across all variants
        sandbox = Module(:UncertaintyCodeSandbox)
        Core.eval(sandbox, :(using CausalDynamics, LinearAlgebra, Statistics))
        for u_case in (u_sup, u_unk, u_blk, u_deg)
            code = to_uncertainty_julia_code(u_case; level = 0.90)
            parsed = Meta.parseall(code)
            @test parsed isa Expr
            @test occursin("joint_uncertainty", code)
            @test occursin("joint_covariance", code)
            @test occursin("uncertainty_components", code)
            for stmt in parsed.args
                stmt isa Expr && stmt.head === :using && continue
                Core.eval(sandbox, stmt)
            end
            u_eval = Core.eval(sandbox, :u)
            @test u_eval.status === u_case.status
            @test u_eval.estimate ≈ u_case.estimate
        end

        # Register in WorkbenchAgentSession and verify MCP schema + exact JSON parity
        session = WorkbenchAgentSession()
        register_uncertainty!(session, "supported", u_sup)
        register_uncertainty!(session, "ref_traj", u_ref_traj)
        register_uncertainty!(session, "unavailable", u_unk)
        register_uncertainty!(session, "refused", u_blk)
        register_uncertainty!(session, "degenerate", u_deg)

        p1 = joint_uncertainty([:p1], [1.2]; kind = :sampling, context = ctx_sampling, covariance = fill(0.25, 1, 1))
        p2 = joint_uncertainty([:p2], [2.4]; kind = :sampling, context = ctx_sampling, covariance = fill(0.49, 1, 1))
        register_uncertainty!(session, "pol_1", p1)
        register_uncertainty!(session, "pol_2", p2)

        list_resp = Bonito.JSON.parse(handle_jsonrpc(session, Bonito.JSON.json((;
            jsonrpc = "2.0", id = 1, method = "tools/list", params = Dict(),
        ))))
        tool_names = Set(t["name"] for t in list_resp["result"]["tools"])
        @test "inspect_uncertainty" in tool_names
        @test "compare_policies" in tool_names

        function call_mcp(tool_name, arguments, id)
            raw = handle_jsonrpc(session, Bonito.JSON.json((;
                jsonrpc = "2.0",
                id = id,
                method = "tools/call",
                params = Dict("name" => tool_name, "arguments" => arguments),
            )))
            resp = Bonito.JSON.parse(raw)
            @test !haskey(resp, "error")
            return resp["result"]["structuredContent"]
        end

        # 1. Exact Julia/browser/MCP parity for supported (with trajectory bands, paired ref, confidence sets, diagnostics)
        jl_sup = workbench_uncertainty_payload(
            u_sup;
            level = 0.90,
            approximation_diagnostics = (; ess_min = 300),
            confidence_sets = [(-Inf, 0.00001), (0.00002, Inf)],
            include_trajectory_bands = true,
            times = [0.0, 1.0, 2.0],
            paired_reference = u_ref_traj,
        )
        mcp_sup = call_mcp("inspect_uncertainty", Dict(
            "name" => "supported",
            "level" => 0.90,
            "approximation_diagnostics" => Dict("ess_min" => 300),
            "confidence_sets" => Any[Any[nothing, 0.00001], Any[0.00002, nothing]],
            "include_trajectory_bands" => true,
            "times" => [0.0, 1.0, 2.0],
            "paired_reference" => "ref_traj",
        ), 2)
        @test Bonito.JSON.parse(Bonito.JSON.json(jl_sup)) == mcp_sup
        @test mcp_sup["provenance"]["package"] == "CausalWorkbench"
        @test mcp_sup["provenance"]["julia_version"] == string(VERSION)
        @test mcp_sup["summary"]["confidence_set_topology"] == "disconnected"
        @test mcp_sup["trajectory_bands"]["paired_effect_available"] == true

        # 2. Exact parity for unavailable, refused, and degenerate
        for (reg_name, expected_status) in (("unavailable", "unknown_covariance"), ("refused", "blocked"), ("degenerate", "available"))
            u_obj = session.uncertainty_objects[reg_name]
            jl_p = workbench_uncertainty_payload(u_obj; include_trajectory_bands = true)
            mcp_p = call_mcp("inspect_uncertainty", Dict("name" => reg_name, "include_trajectory_bands" => true), 3)
            @test Bonito.JSON.parse(Bonito.JSON.json(jl_p)) == mcp_p
            @test mcp_p["summary"]["status"] == expected_status
        end

        # 3. Exact parity for compare_policies (joint and marginal)
        jl_cmp_joint = compare_policies_workbench(u_sup; level = 0.95)
        mcp_cmp_joint = call_mcp("compare_policies", Dict("name" => "supported", "level" => 0.95), 4)
        @test Bonito.JSON.parse(Bonito.JSON.json(jl_cmp_joint)) == mcp_cmp_joint

        jl_cmp_marg = compare_policies_workbench([p1, p2]; level = 0.95)
        mcp_cmp_marg = call_mcp("compare_policies", Dict("names" => ["pol_1", "pol_2"], "level" => 0.95), 5)
        @test Bonito.JSON.parse(Bonito.JSON.json(jl_cmp_marg)) == mcp_cmp_marg
        @test mcp_cmp_marg["contrast_variance_available"] == false
        @test mcp_cmp_marg["automatic_recommendation"] == "out_of_scope"

        # 4. Invalid MCP inputs return JSON-RPC -32602
        bad_name = Bonito.JSON.parse(handle_jsonrpc(session, Bonito.JSON.json((;
            jsonrpc = "2.0", id = 6, method = "tools/call",
            params = Dict("name" => "inspect_uncertainty", "arguments" => Dict("name" => "missing_obj")),
        ))))
        @test bad_name["error"]["code"] == -32602

        bad_both = Bonito.JSON.parse(handle_jsonrpc(session, Bonito.JSON.json((;
            jsonrpc = "2.0", id = 7, method = "tools/call",
            params = Dict("name" => "compare_policies", "arguments" => Dict("name" => "supported", "names" => ["pol_1"])),
        ))))
        @test bad_both["error"]["code"] == -32602
    end
end
