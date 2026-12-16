# SPDX-License-Identifier: MIT

using Test
using DAGMakie
using CausalDynamics
using CausalTargeted
using CausalWorkbench
using DataFrames
using Random
using Statistics
import Bonito

@testset "CausalWorkbench Extended (Multi-estimator, Design-aware Variance, Multi-node Interventions)" begin
    function call_mcp_estimate(session::WorkbenchAgentSession, arguments::Dict)
        raw = handle_jsonrpc(session, Bonito.JSON.json((;
            jsonrpc = "2.0",
            id = 1,
            method = "tools/call",
            params = Dict("name" => "estimate", "arguments" => arguments),
        )))
        return Bonito.JSON.parse(raw)
    end

    @testset "1. Multi-estimator dispatch & MCP estimate" begin
        @testset "discrete_lmtp: identified recovery & blocked refusal" begin
            dag = DAGState(; graph_kind = :dag)
            for id in ("Z", "A", "Y")
                apply_command!(dag, AddNode(NodeID(id), id))
            end
            apply_command!(dag, AddEdge(NodeID("Z"), NodeID("A")))
            apply_command!(dag, AddEdge(NodeID("Z"), NodeID("Y")))
            apply_command!(dag, AddEdge(NodeID("A"), NodeID("Y")))
            apply_command!(dag, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

            rng = MersenneTwister(101)
            n = 500
            Z = randn(rng, n)
            pA = 1.0 ./ (1.0 .+ exp.(-(0.6 .* Z)))
            A = Float64.(rand(rng, n) .< pA)
            Y = 1.5 .* A .+ 0.9 .* Z .+ 0.4 .* randn(rng, n)
            df = DataFrame(Z = Z, A = A, Y = Y)

            res = estimate_from_workbench(
                dag, df;
                estimator = :discrete_lmtp,
                treat_val = 1,
                control_val = 0,
            )
            @test res.status === :estimated
            @test res.estimator === :discrete_lmtp
            @test res.strategy === :backdoor
            @test res.certificate !== nothing
            @test res.adjustment_cols == [:Z]
            @test isapprox(res.estimate, 1.5; atol = 0.20)
            @test isfinite(res.se) && res.se > 0.0
            @test res.ci_low < res.estimate < res.ci_high
            @test Meta.parseall(res.code) isa Expr
            @test occursin("run_discrete_lmtp_contrast", res.code)

            mod = Module()
            Core.eval(mod, :(df = $df))
            Core.eval(mod, Meta.parseall(res.code))
            @test isapprox(mod.result.estimate, res.estimate; atol = 1e-10)
            @test isapprox(mod.result.se, res.se; atol = 1e-10)

            sess = WorkbenchAgentSession(dag; data = df)
            mcp_resp = call_mcp_estimate(sess, Dict("estimator" => "discrete_lmtp", "treat_val" => 1, "control_val" => 0))
            @test !haskey(mcp_resp, "error")
            sc = mcp_resp["result"]["structuredContent"]
            @test sc["status"] == "estimated"
            @test sc["estimator"] == "discrete_lmtp"
            @test isapprox(sc["estimate"], res.estimate; atol = 1e-10)

            absent_arm = estimate_from_workbench(dag, df; estimator = :discrete_lmtp, treat_val = 2)
            @test absent_arm.status === :blocked
            @test occursin("both requested treatment levels", absent_arm.reason)
            overlap = estimate_from_workbench(dag, df; estimator = :discrete_lmtp, column_map = Dict(:Y => :A))
            @test overlap.status === :blocked
            @test occursin("distinct dataset columns", overlap.reason)

            preview = deepcopy(dag)
            apply_command!(preview, SetQuery(DAGQuery(
                exposure = [NodeID("A")], outcome = [NodeID("Y")], intervention_preview = [NodeID("A")],
            )))
            @test estimate_from_workbench(preview, df; estimator = :discrete_lmtp).status === :blocked
            @test estimate_from_workbench(preview, df; estimator = :iv_2sls).status === :blocked

            # Blocked bow-hedge graph refusal
            bow = DAGState(; graph_kind = :dag)
            apply_command!(bow, AddNode(NodeID("A"), "A"))
            apply_command!(bow, AddNode(NodeID("Y"), "Y"))
            apply_command!(bow, AddEdge(NodeID("A"), NodeID("Y")))
            apply_command!(bow, AddEdge(NodeID("A"), NodeID("Y"); edge_type = Bidirected))
            apply_command!(bow, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

            blk = estimate_from_workbench(bow, select(df, :A, :Y); estimator = :discrete_lmtp)
            @test blk.status === :blocked
            @test blk.estimate === nothing
            @test blk.se === nothing
            @test blk.code == ""

            mcp_blk = call_mcp_estimate(WorkbenchAgentSession(bow; data = select(df, :A, :Y)), Dict("estimator" => "discrete_lmtp"))
            @test mcp_blk["result"]["structuredContent"]["status"] == "blocked"
            @test mcp_blk["result"]["structuredContent"]["code"] == ""
        end

        @testset "iv_2sls: identified recovery & blocked refusal" begin
            iv_dag = DAGState(; graph_kind = :dag)
            for id in ("Z", "A", "Y")
                apply_command!(iv_dag, AddNode(NodeID(id), id))
            end
            apply_command!(iv_dag, AddEdge(NodeID("Z"), NodeID("A")))
            apply_command!(iv_dag, AddEdge(NodeID("A"), NodeID("Y")))
            apply_command!(iv_dag, AddEdge(NodeID("A"), NodeID("Y"); edge_type = Bidirected))
            apply_command!(iv_dag, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

            rng = MersenneTwister(202)
            n = 600
            U = randn(rng, n)
            Z = randn(rng, n)
            A = 0.9 .* Z .+ 0.7 .* U .+ 0.4 .* randn(rng, n)
            Y = 2.0 .* A .+ 0.8 .* U .+ 0.4 .* randn(rng, n)
            df = DataFrame(Z = Z, A = A, Y = Y)

            res = estimate_from_workbench(iv_dag, df; estimator = :iv_2sls, instrument = :Z)
            @test res.status === :estimated
            @test res.estimator === :iv_2sls
            @test res.strategy === :instrumental_variable
            @test res.certificate !== nothing && res.certificate.identifiable
            @test isapprox(res.estimate, 2.0; atol = 0.15)
            @test isfinite(res.se) && res.se > 0.0
            @test res.ci_low < res.estimate < res.ci_high
            @test Meta.parseall(res.code) isa Expr
            @test occursin("run_iv_estimator", res.code)

            # Auto-discovery when instrument=nothing
            res_auto = estimate_from_workbench(iv_dag, df; estimator = :iv_2sls)
            @test res_auto.status === :estimated
            @test isapprox(res_auto.estimate, res.estimate; atol = 1e-12)

            mod = Module()
            Core.eval(mod, :(df = $df))
            Core.eval(mod, Meta.parseall(res.code))
            @test isapprox(mod.result.estimate, res.estimate; atol = 1e-10)

            sess = WorkbenchAgentSession(iv_dag; data = df)
            mcp_resp = call_mcp_estimate(sess, Dict("estimator" => "iv_2sls", "instrument" => "Z"))
            @test !haskey(mcp_resp, "error")
            sc = mcp_resp["result"]["structuredContent"]
            @test sc["status"] == "estimated"
            @test sc["estimator"] == "iv_2sls"
            @test isapprox(sc["estimate"], res.estimate; atol = 1e-10)

            if hasproperty(mod.result, :confidence_set)
                @test sc["confidence_set_method"] == "anderson_rubin_hc1"
                @test length(sc["confidence_set"]) == 1
                @test only(res.confidence_set)[1] < 2 < only(res.confidence_set)[2]

                # Exactly orthogonal columns leave the reduced form test defined.
                weak = DataFrame(Z = repeat([-1., -1., 1., 1.], 30),
                    A = repeat([-1., 1., -1., 1.], 30))
                weak.Y = weak.Z + 2weak.A + 0.2 .* weak.Z .* weak.A
                wire = workbench_data_payload(iv_dag, weak; estimator = :iv_2sls, instrument = :Z)
                @test wire.estimation.wald_status == :unavailable
                @test isnothing(wire.estimation.estimate)
                @test isnothing(wire.estimation.ci_low)
                tails = Bonito.JSON.parse(Bonito.JSON.json(wire.estimation.confidence_set))
                @test length(tails) == 2
                @test isnothing(first(tails)[1]) && isnothing(last(tails)[2])
            else
                # CausalTargeted 0.9.5 supplies only the Wald interval.
                @test isnothing(res.confidence_set)
                @test isnothing(sc["confidence_set_method"])
            end

            # Exclusion-restriction violation (Z -> Y) must block
            bad_iv = deepcopy(iv_dag)
            apply_command!(bad_iv, AddEdge(NodeID("Z"), NodeID("Y")))
            blk = estimate_from_workbench(bad_iv, df; estimator = :iv_2sls, instrument = :Z)
            @test blk.status === :blocked
            @test blk.estimate === nothing
            @test blk.se === nothing
            @test blk.code == ""

            mcp_blk = call_mcp_estimate(WorkbenchAgentSession(bad_iv; data = df), Dict("estimator" => "iv_2sls", "instrument" => "Z"))
            @test mcp_blk["result"]["structuredContent"]["status"] == "blocked"
            @test mcp_blk["result"]["structuredContent"]["code"] == ""
        end

        @testset "frontdoor: identified recovery & blocked refusal" begin
            fd_dag = DAGState(; graph_kind = :dag)
            for id in ("A", "M", "Y")
                apply_command!(fd_dag, AddNode(NodeID(id), id))
            end
            apply_command!(fd_dag, AddEdge(NodeID("A"), NodeID("M")))
            apply_command!(fd_dag, AddEdge(NodeID("M"), NodeID("Y")))
            apply_command!(fd_dag, AddEdge(NodeID("A"), NodeID("Y"); edge_type = Bidirected))
            apply_command!(fd_dag, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

            rng = MersenneTwister(303)
            n = 700
            U = randn(rng, n)
            pA = 1.0 ./ (1.0 .+ exp.(-(0.7 .* U)))
            A = Float64.(rand(rng, n) .< pA)
            M = 0.8 .* A .+ 0.5 .* randn(rng, n)
            Y = 1.5 .* M .+ 0.8 .* U .+ 0.4 .* randn(rng, n)
            df = DataFrame(A = A, M = M, Y = Y)

            res = estimate_from_workbench(fd_dag, df; estimator = :frontdoor, mediator = :M)
            @test res.status === :estimated
            @test res.estimator === :frontdoor
            @test res.strategy === :frontdoor
            @test res.certificate !== nothing && res.certificate.identifiable
            @test isapprox(res.estimate, 1.2; atol = 0.25)
            if hasproperty(run_frontdoor_estimator(df, :Y, :A, :M), :score_diagnostics)
                @test res.inference_status === :available
                @test isfinite(res.se) && res.se > 0.0
                @test res.ci_low < res.estimate < res.ci_high
            else
                @test res.inference_status === :unchecked_score
                @test isnothing(res.se) && isnothing(res.ci_low) && isnothing(res.ci_high)
            end
            @test Meta.parseall(res.code) isa Expr
            @test occursin("run_frontdoor_estimator", res.code)

            # The bridge must never expose a Wald interval for a modified score.
            guarded = estimate_from_workbench(fd_dag, DataFrame(; A, M = 2A, Y);
                estimator = :frontdoor, mediator = :M)
            if res.inference_status === :unchecked_score
                @test guarded.inference_status === :unchecked_score
            else
                @test guarded.inference_status === :modified_score
                @test guarded.score_diagnostics.scale == 1
            end
            @test isnothing(guarded.ci_low) && isnothing(guarded.se)

            conditioned = deepcopy(fd_dag)
            apply_command!(conditioned, AddNode(NodeID("X"), "Other"))
            apply_command!(conditioned, SetQuery(DAGQuery(
                exposure = [NodeID("A")], outcome = [NodeID("Y")], conditioning = [NodeID("X")],
            )))
            blocked = estimate_from_workbench(conditioned, df; estimator = :frontdoor, mediator = :M)
            @test blocked.status === :blocked
            @test occursin("unconditioned query", blocked.reason)

            # Auto-discovery when mediator=nothing
            res_auto = estimate_from_workbench(fd_dag, df; estimator = :frontdoor)
            @test res_auto.status === :estimated
            @test isapprox(res_auto.estimate, res.estimate; atol = 1e-12)

            mod = Module()
            Core.eval(mod, :(df = $df))
            Core.eval(mod, Meta.parseall(res.code))
            @test isapprox(mod.result.estimate, res.estimate; atol = 1e-10)

            sess = WorkbenchAgentSession(fd_dag; data = df)
            mcp_resp = call_mcp_estimate(sess, Dict("estimator" => "frontdoor", "mediator" => "M"))
            @test !haskey(mcp_resp, "error")
            sc = mcp_resp["result"]["structuredContent"]
            @test sc["status"] == "estimated"
            @test sc["estimator"] == "frontdoor"
            @test isapprox(sc["estimate"], res.estimate; atol = 1e-10)

            # Direct edge A -> Y violates frontdoor criterion and must block
            bad_fd = deepcopy(fd_dag)
            apply_command!(bad_fd, AddEdge(NodeID("A"), NodeID("Y")))
            blk = estimate_from_workbench(bad_fd, df; estimator = :frontdoor, mediator = :M)
            @test blk.status === :blocked
            @test blk.estimate === nothing
            @test blk.se === nothing
            @test blk.code == ""

            mcp_blk = call_mcp_estimate(WorkbenchAgentSession(bad_fd; data = df), Dict("estimator" => "frontdoor", "mediator" => "M"))
            @test mcp_blk["result"]["structuredContent"]["status"] == "blocked"
            @test mcp_blk["result"]["structuredContent"]["code"] == ""
        end

        @testset "proximal_2sls: identified recovery & blocked refusal" begin
            prox_dag = DAGState(; graph_kind = :dag)
            apply_command!(prox_dag, AddNode(NodeID("U"), "U"; node_type = Latent))
            for id in ("Z", "W", "A", "Y")
                apply_command!(prox_dag, AddNode(NodeID(id), id))
            end
            apply_command!(prox_dag, AddEdge(NodeID("U"), NodeID("Z")))
            apply_command!(prox_dag, AddEdge(NodeID("U"), NodeID("W")))
            apply_command!(prox_dag, AddEdge(NodeID("U"), NodeID("A")))
            apply_command!(prox_dag, AddEdge(NodeID("U"), NodeID("Y")))
            apply_command!(prox_dag, AddEdge(NodeID("Z"), NodeID("A")))
            apply_command!(prox_dag, AddEdge(NodeID("A"), NodeID("Y")))
            apply_command!(prox_dag, SetQuery(DAGQuery(
                exposure = [NodeID("A")],
                outcome = [NodeID("Y")],
                latent = [NodeID("U")],
            )))

            rng = MersenneTwister(404)
            n = 700
            U = randn(rng, n)
            Z = 0.8 .* U .+ 0.5 .* randn(rng, n)
            W = 0.9 .* U .+ 0.5 .* randn(rng, n)
            pA = 1.0 ./ (1.0 .+ exp.(-(0.6 .* U .+ 0.7 .* Z)))
            A = Float64.(rand(rng, n) .< pA)
            Y = 1.8 .* A .+ 1.2 .* U .+ 0.4 .* randn(rng, n)
            df = DataFrame(Z = Z, W = W, A = A, Y = Y)

            res = estimate_from_workbench(prox_dag, df; estimator = :proximal_2sls, nce = :Z, nco = :W)
            @test res.status === :estimated
            @test res.estimator === :proximal_2sls
            @test res.strategy === :proximal_bridge
            @test res.certificate !== nothing && res.certificate.identifiable
            @test isapprox(res.estimate, 1.8; atol = 0.25)
            @test isfinite(res.se) && res.se > 0.0
            @test res.ci_low < res.estimate < res.ci_high
            @test Meta.parseall(res.code) isa Expr
            @test occursin("run_proximal_gformula", res.code)

            mod = Module()
            Core.eval(mod, :(df = $df))
            Core.eval(mod, Meta.parseall(res.code))
            @test isapprox(mod.result.estimate, res.estimate; atol = 1e-10)

            sess = WorkbenchAgentSession(prox_dag; data = df)
            mcp_resp = call_mcp_estimate(sess, Dict("estimator" => "proximal_2sls", "nce" => "Z", "nco" => "W"))
            @test !haskey(mcp_resp, "error")
            sc = mcp_resp["result"]["structuredContent"]
            @test sc["status"] == "estimated"
            @test sc["estimator"] == "proximal_2sls"
            @test isapprox(sc["estimate"], res.estimate; atol = 1e-10)

            # Violating NCE independence (Z -> Y) must block
            bad_prox = deepcopy(prox_dag)
            apply_command!(bad_prox, AddEdge(NodeID("Z"), NodeID("Y")))
            blk = estimate_from_workbench(bad_prox, df; estimator = :proximal_2sls, nce = :Z, nco = :W)
            @test blk.status === :blocked
            @test blk.estimate === nothing
            @test blk.se === nothing
            @test blk.code == ""

            mcp_blk = call_mcp_estimate(WorkbenchAgentSession(bad_prox; data = df),
                Dict("estimator" => "proximal_2sls", "nce" => "Z", "nco" => "W"))
            @test mcp_blk["result"]["structuredContent"]["status"] == "blocked"
            @test mcp_blk["result"]["structuredContent"]["code"] == ""

            # Invalid estimator throws ArgumentError / JSON-RPC -32602
            @test_throws ArgumentError estimate_from_workbench(prox_dag, df; estimator = :bogus)
            bad_mcp = call_mcp_estimate(sess, Dict("estimator" => "bogus"))
            @test haskey(bad_mcp, "error")
            @test bad_mcp["error"]["code"] == -32602
        end
    end

    @testset "2. Design-aware variance for :exact and :common_panel" begin
        sim_exact = simulate_observation_designs(; n = 100, budget = 200, seed = 813, budget_mode = :exact)
        sim_exp = simulate_observation_designs(; n = 100, budget = 200, seed = 813, budget_mode = :expected)

        # Default design_aware=false preserves Stage D blocking
        cmp_exact_default = compare_observation_designs(sim_exact)
        @test cmp_exact_default.scenarios[:random_per_visit].status === :blocked
        @test cmp_exact_default.scenarios[:common_panel].status === :blocked

        cmp_exp_default = compare_observation_designs(sim_exp)
        @test cmp_exp_default.scenarios[:common_panel].status === :blocked

        # design_aware=true unlocks :exact :random_per_visit with SRSWOR FPC
        for meth in (:wov, :va_ppi_f)
            cmp_exact_da = compare_observation_designs(sim_exact; method = meth, design_aware = true)
            rpv = cmp_exact_da.scenarios[:random_per_visit]
            @test rpv.status === :ok
            @test rpv.variance_method === :srswor_fpc
            @test rpv.empirical_coverage === nothing
            @test length(rpv.estimates) == 5
            @test length(rpv.se) == 5
            @test all(isfinite, rpv.estimates)
            @test all(isfinite, rpv.se)
            @test all(rpv.ci_lower .<= rpv.estimates .<= rpv.ci_upper)

            sc_rpv = sim_exact.scenarios[:random_per_visit]
            m = 50
            n = 100
            for t in 2:5
                obs_t = view(sc_rpv.mask.observed, :, t)
                y_obs = Float64.(sc_rpv.data[obs_t, sc_rpv.outcomes[t]])
                if meth === :wov
                    variance = (1 - m / n) * var(y_obs) / m
                else
                    pred_all = sc_rpv.data[!, sc_rpv.predictions[t]]
                    pred_obs = pred_all[obs_t]
                    λ = cov(y_obs, pred_obs) / var(pred_obs)
                    σ² = var(y_obs .- λ .* pred_obs) * (m - 1) / (m - 2)
                    slope_factor = (mean(pred_all) - mean(pred_obs))^2 / ((m - 1) * var(pred_obs))
                    variance = σ² * ((1 - m / n) / m + slope_factor)
                end
                @test rpv.se[t] > 0.0
                @test rpv.se[t]^2 ≈ variance
            end

            # :common_panel under :exact
            cp_exact = cmp_exact_da.scenarios[:common_panel]
            @test cp_exact.status === :ok
            @test cp_exact.variance_method === :single_selection_panel
            @test cp_exact.empirical_coverage === nothing
            @test all(isfinite, cp_exact.estimates)
            @test all(isfinite, cp_exact.se)
            @test all(>(0), cp_exact.se[2:5])
            @test all(cp_exact.ci_lower .<= cp_exact.estimates .<= cp_exact.ci_upper)

            # :preferential_positive and :mnar_violation remain :blocked under :exact
            @test cmp_exact_da.scenarios[:preferential_positive].status === :blocked
            @test cmp_exact_da.scenarios[:mnar_violation].status === :blocked

            # The Bernoulli panel is an SRSWOR conditional on its realised size.
            cmp_exp_da = compare_observation_designs(sim_exp; method = meth, design_aware = true)
            cp_exp = cmp_exp_da.scenarios[:common_panel]
            @test cp_exp.status === :ok
            @test cp_exp.variance_method === :single_selection_panel
            @test cp_exp.empirical_coverage === nothing
            @test all(isfinite, cp_exp.estimates)
            @test iszero(cp_exp.se[1])
            @test all(>(0), cp_exp.se[2:end])
            @test all(cp_exp.ci_lower .<= cp_exp.estimates .<= cp_exp.ci_upper)
            sc = sim_exp.scenarios[:common_panel]
            observed = view(sc.mask.observed, :, 2)
            m, n = count(observed), length(observed)
            y = Float64.(sc.data[observed, sc.outcomes[2]])
            d = cp_exp.interval_diagnostics[2]
            @test d.fpc ≈ 1 - m / n
            @test d.residual_df == m - (meth === :wov ? 1 : 2)
            if meth === :wov
                @test cp_exp.se[2]^2 ≈ (1 - m / n) * var(y) / m
            else
                pred = sc.data[observed, sc.predictions[2]]
                λ = cov(y, pred) / var(pred)
                σ² = var(y .- λ .* pred) * (m - 1) / (m - 2)
                @test cp_exp.se[2]^2 ≈ σ² * ((1 - m / n) / m + d.slope_variance_factor)
            end
            unsupported_correction = compare_observation_designs(
                sim_exp; method = meth, design_aware = true, correction = :df,
            )
            @test unsupported_correction.scenarios[:common_panel].status === :blocked
        end
    end

    @testset "3. Multi-node / multi-time interventions in simulate_workbench" begin
        hp = DAGState(; graph_kind = :digraph)
        apply_command!(hp, AddNode(NodeID("G"), "Genotype"; metadata = Dict(
            :temporal_support => :global,
            :value_representation => :attribute,
            :mechanism => NodeMechanism(; intercept = 0.2, noise_sd = 0.4, link = :linear),
        )))
        apply_command!(hp, AddNode(NodeID("A"), "Treatment"; metadata = Dict(
            :mechanism => NodeMechanism(; intercept = 0.0, noise_sd = 0.3, link = :linear),
        )))
        apply_command!(hp, AddNode(NodeID("L"), "Immune"; metadata = Dict(
            :mechanism => NodeMechanism(; intercept = 0.0, weights = Dict(:G => 0.5, :A => 0.6, :Y => 0.3), noise_sd = 0.25, link = :linear),
        )))
        apply_command!(hp, AddNode(NodeID("Y"), "Burden"; metadata = Dict(
            :mechanism => NodeMechanism(; intercept = 0.0, weights = Dict(:A => 0.8, :L => 0.5), noise_sd = 0.25, link = :linear),
        )))
        apply_command!(hp, AddEdge(NodeID("G"), NodeID("L"); lag = 0))
        apply_command!(hp, AddEdge(NodeID("A"), NodeID("L"); lag = 0))
        apply_command!(hp, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
        apply_command!(hp, AddEdge(NodeID("L"), NodeID("Y"); lag = 0))
        apply_command!(hp, AddEdge(NodeID("Y"), NodeID("L"); lag = 1))
        apply_command!(hp, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

        iv_a = ExecutableIntervention(:shift, :A, 1, 1.0)
        iv_l = ExecutableIntervention(:shift, :L, 2, -0.5)
        sim_single = simulate_workbench(hp, 3; intervention = iv_a, n_draws = 120, seed = 42, unit_idx = 5)
        sim_multi = simulate_workbench(hp, 3; intervention = [iv_a, iv_l], n_draws = 120, seed = 42, unit_idx = 5)

        @test_throws ArgumentError simulate_workbench(
            hp, 3; intervention = ExecutableIntervention(:do, :unknown, 0, 1.0),
        )
        late_global = simulate_workbench(hp, 3; intervention = ExecutableIntervention(:do, :G, 1, 2.0))
        @test iszero(late_global.ate_at_T)

        by_var(s) = Dict(entry.variable => entry for entry in s.series)
        sv_single = by_var(sim_single)
        sv_multi = by_var(sim_multi)

        # Exact shared-U non-descendant invariance for Genotype G
        sG = sv_multi["G"]
        @test sG.invariant == true
        @test sG.max_abs_diff == 0.0
        @test sG.unit_cf == sG.unit_obs
        @test sG.cf_mean == sG.obs_mean

        # Simultaneous shift on A (t >= 1) and L (t >= 2)
        sA = sv_multi["A"]
        @test sA.unit_cf[1] == sA.unit_obs[1]
        @test isapprox(sA.unit_cf[2:4] .- sA.unit_obs[2:4], [1.0, 1.0, 1.0]; atol = 1e-12)
        @test isapprox(sA.cf_mean[2:4] .- sA.obs_mean[2:4], [1.0, 1.0, 1.0]; atol = 1e-12)

        sL_single = sv_single["L"]
        sL_multi = sv_multi["L"]
        # Before L's onset_time (t = 0, 1), multi matches single A-only intervention identically
        @test sL_multi.unit_cf[1:2] == sL_single.unit_cf[1:2]
        @test sL_multi.cf_mean[1:2] == sL_single.cf_mean[1:2]
        # At L's onset_time (t = 2), exact -0.5 shift relative to single A-only counterfactual under shared U
        @test isapprox(sL_multi.unit_cf[3] - sL_single.unit_cf[3], -0.5; atol = 1e-12)
        @test isapprox(sL_multi.cf_mean[3] - sL_single.cf_mean[3], -0.5; atol = 1e-12)
        # Downstream outcome Y diverges at t >= 2 due to L's shift
        @test sv_multi["Y"].unit_cf[1:2] == sv_single["Y"].unit_cf[1:2]
        @test sv_multi["Y"].unit_cf[3] != sv_single["Y"].unit_cf[3]
        @test sim_multi.ate_at_T != sim_single.ate_at_T

        # Same-variable multi-time schedule: do(A = 1.0) at t >= 1, updated to do(A = 2.5) at t >= 3
        sim_sched = simulate_workbench(
            hp, 3;
            intervention = [
                ExecutableIntervention(:do, :A, 1, 1.0),
                ExecutableIntervention(:do, :A, 3, 2.5),
            ],
            n_draws = 50,
            seed = 42,
        )
        sA_sched = by_var(sim_sched)["A"]
        @test sA_sched.cf_mean[1] == sA_sched.obs_mean[1]
        @test sA_sched.cf_mean[2] == 1.0
        @test sA_sched.cf_mean[3] == 1.0
        @test sA_sched.cf_mean[4] == 2.5
    end
end
