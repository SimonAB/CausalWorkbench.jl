# SPDX-License-Identifier: MIT

@testset "Observation designs under a budget" begin
    @testset "Finite-cohort interval eligibility and slope uncertainty" begin
        function interval(x, y, sample; method = :va_ppi_f, level = 0.95)
            observed = falses(length(y), 1)
            observed[sample, 1] .= true
            scenario = (;
                mask = (; observed), data = DataFrame(; x, y),
                outcomes = [:y], predictions = [:x],
                realised_followup_cost = length(sample), expected_pairs_between_followups = 0,
                mar_violated = false,
            )
            return CausalWorkbench._design_aware_visit_means(scenario, :common_panel, method, level)
        end

        x = [0.0, 1.0, 2.0, 3.0, 9.0]
        y = [0.0, 2.0, 3.0, missing, missing]
        fit = interval(x, y, 1:3)
        diagnostic = only(fit.interval_diagnostics)
        @test fit.status === :ok
        @test only(fit.estimates) ≈ 14 / 3
        @test diagnostic.interval_method === :linear_prediction_t
        @test diagnostic.residual_df == 1
        @test diagnostic.slope_variance_factor ≈ 2
        @test only(fit.se)^2 ≈ (1 / 6) * ((1 - 3 / 5) / 3 + 2)
        @test (only(fit.ci_upper) - only(fit.estimates)) / only(fit.se) ≈ 12.7062 rtol = 1e-5
        @test interval(1e-9 .* x, y, 1:3; method = :va_ppi_m).se ≈ fit.se
        @test interval(UInt.(9 .- x), y, 1:3).se ≈ fit.se
        @test interval(x, y, 1:3; level = prevfloat(1.0)).status === :ok

        undersized = interval(x, y, 1:2)
        @test undersized.status === :blocked
        @test undersized.ci_lower === nothing
        @test only(undersized.interval_diagnostics).residual_df == 0
        @test occursin("positive residual degrees of freedom", undersized.reason)

        rank_deficient = interval([0.0, 0, 0, 2, 3], y, 1:3)
        @test rank_deficient.status === :blocked
        @test occursin("no variation in sampled predictions", rank_deficient.reason)
        extrapolation = interval(x, [0.0, 1, 2, missing, missing], 1:3)
        @test extrapolation.status === :blocked
        @test occursin("no estimable residual variation", extrapolation.reason)

        constant = interval(fill(0.3, 5), y, 1:2)
        wov = interval(x, y, 1:2; method = :wov)
        @test constant.se == wov.se
        @test only(constant.interval_diagnostics).interval_method === :intercept_only_t
        @test only(wov.interval_diagnostics).residual_df == 1
        @test only(wov.se)^2 ≈ 0.6
        @test (only(wov.ci_upper) - only(wov.estimates)) / only(wov.se) ≈ 12.7062 rtol = 1e-5
        @test interval(x, fill(0.1, 5), 1:3; method = :wov).status === :blocked
        @test interval(x, y, 1:0).status === :blocked

        census = interval([missing], [2.0], 1:1)
        @test census.status === :ok
        @test census.estimates == census.ci_lower == census.ci_upper == [2.0]
        @test only(census.se) == 0
        @test only(census.interval_diagnostics).interval_method === :census
        @test only(census.interval_diagnostics).residual_df === nothing
        @test only(census.interval_diagnostics).score_range_coverage == 1.0
        @test only(census.interval_diagnostics).curvature_warning === false
        @test only(census.interval_diagnostics).warning_reason === nothing
        @test only(constant.interval_diagnostics).score_range_coverage == 1.0
        @test only(constant.interval_diagnostics).curvature_warning === false
        @test only(constant.interval_diagnostics).warning_reason === nothing
        @test only(wov.interval_diagnostics).score_range_coverage == 1.0
        @test only(wov.interval_diagnostics).curvature_warning === false
        @test only(wov.interval_diagnostics).warning_reason === nothing

        @testset "Score range coverage and quadratic curvature diagnostics" begin
            # Well-covered linear homoskedastic cohort
            x_lin = collect(range(-2.0, 2.0; length = 20))
            y_lin = 1.0 .+ 2.0 .* x_lin .+ 0.2 .* [(-1)^i * (i % 3 - 1) for i in 1:20]
            lin_sample = [1, 3, 6, 8, 11, 13, 16, 18, 20]
            fit_lin = interval(x_lin, y_lin, lin_sample)
            diag_lin = only(fit_lin.interval_diagnostics)
            @test fit_lin.status === :ok
            @test diag_lin.interval_method === :linear_prediction_t
            @test diag_lin.score_range_coverage >= 0.75
            @test diag_lin.curvature_warning === false
            @test diag_lin.warning_reason === nothing

            # Narrow sampled score range (lower half of cohort scores only)
            narrow_sample = 1:10
            fit_narrow = interval(x_lin, y_lin, narrow_sample)
            diag_narrow = only(fit_narrow.interval_diagnostics)
            @test fit_narrow.status === :ok
            @test diag_narrow.score_range_coverage < 0.75
            @test diag_narrow.score_range_coverage ≈ (x_lin[10] - x_lin[1]) / (x_lin[end] - x_lin[1])
            @test diag_narrow.curvature_warning === true
            @test diag_narrow.warning_reason isa String && !isempty(diag_narrow.warning_reason)

            # Quadratic curvature across full score range (y = x^2 + small noise)
            noise_small = 0.02 .* [(-1)^i for i in 1:20]
            y_quad = x_lin .^ 2 .+ noise_small
            fit_quad = interval(x_lin, y_quad, lin_sample)
            diag_quad = only(fit_quad.interval_diagnostics)
            @test fit_quad.status === :ok
            @test diag_quad.score_range_coverage >= 0.75
            @test diag_quad.curvature_warning === true
            @test diag_quad.warning_reason isa String && !isempty(diag_quad.warning_reason)
            # Preserves the linear-prediction interval (does not replace estimator)
            @test diag_quad.interval_method === :linear_prediction_t
            @test diag_quad.residual_df == length(lin_sample) - 2

            # Scale and shift invariance of diagnostics
            fit_quad_scaled = interval(1e-6 .* x_lin .+ 50.0, 100.0 .* y_quad .- 3.0, lin_sample)
            diag_quad_scaled = only(fit_quad_scaled.interval_diagnostics)
            @test diag_quad_scaled.score_range_coverage ≈ diag_quad.score_range_coverage
            @test diag_quad_scaled.curvature_warning === true

            # m == 4 quadratic curvature (threshold > 0.75) vs linear
            x_m4 = [-2.0, -0.5, 0.5, 2.0, 2.0]
            y_m4_quad = x_m4 .^ 2 .+ [0.01, -0.01, 0.01, -0.01, 0.0]
            fit_m4_quad = interval(x_m4, y_m4_quad, 1:4)
            @test only(fit_m4_quad.interval_diagnostics).curvature_warning === true
            @test only(fit_m4_quad.interval_diagnostics).warning_reason isa String

            # Two distinct sampled score values at m == 4 cannot identify curvature
            x_2lev = [0.0, 0.0, 1.0, 1.0, 1.0]
            y_2lev = [0.0, 0.2, 1.0, 1.3, 1.1]
            fit_2lev = interval(x_2lev, y_2lev, 1:4)
            @test fit_2lev.status === :ok
            @test only(fit_2lev.interval_diagnostics).curvature_warning === false
            @test only(fit_2lev.interval_diagnostics).warning_reason === nothing
        end

        sim = simulate_observation_designs(; n = 12, budget = 8, budget_mode = :exact)
        comparison = compare_observation_designs(sim; method = :va_ppi_f, design_aware = true)
        for design in (:random_per_visit, :common_panel)
            result = comparison.scenarios[design]
            @test result.status === :blocked
            @test result.estimates === nothing
            @test result.interval_diagnostics[1].interval_method === :census
            @test all(d -> d.residual_df == 0 && d.status === :blocked,
                result.interval_diagnostics[2:end])
        end
    end

    @testset "Input validation" begin
        @test_throws ArgumentError observation_design_summary(; n = 0)
        @test_throws ArgumentError observation_design_summary(; visits = 1)
        @test_throws ArgumentError observation_design_summary(; budget = -1)
        @test_throws ArgumentError observation_design_summary(; budget_mode = :invalid)
        @test_throws ArgumentError observation_design_summary(; n = 20, visits = 5, budget = 100, budget_mode = :exact)

        @test_throws ArgumentError simulate_observation_designs(; n = 0)
        @test_throws ArgumentError simulate_observation_designs(; budget = -5)
        @test_throws ArgumentError simulate_observation_designs(; noise = -0.1)
        @test_throws ArgumentError simulate_observation_designs(; calibration_shift = NaN)
        @test_throws ArgumentError simulate_observation_designs(; budget_mode = :unknown)
        @test_throws ArgumentError simulate_observation_designs(; designs = (:random_per_visit, :bogus))

        @test_throws ArgumentError evaluate_observation_designs_mc(; n_reps = 0)
        @test_throws ArgumentError evaluate_observation_designs_mc(; method = :unknown)
        @test_throws ArgumentError evaluate_observation_designs_mc(; level = 1.0)
    end

    @testset "Design summary and expected pair counts" begin
        exp_summary = observation_design_summary(; n = 100, visits = 5, budget = 200, budget_mode = :expected)
        @test exp_summary.random_per_visit.expected_per_followup == 50.0
        @test exp_summary.random_per_visit.expected_pairs_between_followups == 25.0
        @test exp_summary.random_per_visit.inference_supported
        @test !exp_summary.random_per_visit.mar_violated

        @test exp_summary.common_panel.expected_per_followup == 50.0
        @test exp_summary.common_panel.expected_pairs_between_followups == 50.0
        @test !exp_summary.common_panel.inference_supported
        @test !exp_summary.common_panel.mar_violated

        @test exp_summary.preferential_positive.expected_pairs_between_followups === nothing
        @test exp_summary.preferential_positive.inference_supported
        @test !exp_summary.preferential_positive.mar_violated

        @test exp_summary.mnar_violation.expected_pairs_between_followups === nothing
        @test exp_summary.mnar_violation.inference_supported
        @test exp_summary.mnar_violation.mar_violated

        exact_summary = observation_design_summary(; n = 100, visits = 5, budget = 200, budget_mode = :exact)
        @test exact_summary.random_per_visit.expected_pairs_between_followups == 25.0
        @test exact_summary.common_panel.expected_pairs_between_followups == 50.0
        for entry in values(exact_summary)
            @test !entry.inference_supported
            @test occursin("without replacement", entry.note)
        end
    end

    @testset "Paired cohort invariance, reproducibility, and independent perturbations" begin
        sim_a = simulate_observation_designs(; n = 100, budget = 200, seed = 813, pilot_seed = 913)
        sim_b = simulate_observation_designs(; n = 100, budget = 200, seed = 813, pilot_seed = 913)
        sim_other = simulate_observation_designs(; n = 100, budget = 200, seed = 814, pilot_seed = 913)
        sim_pilot = simulate_observation_designs(; n = 100, budget = 200, seed = 813, pilot_seed = 914)

        @test sim_a.times == collect(0:4)
        @test length(sim_a.truth) == 5
        @test size(sim_a.oracle) == (100, 5)
        @test sim_a.oracle == sim_b.oracle
        @test sim_a.oracle != sim_other.oracle
        @test sim_a.oracle == sim_pilot.oracle

        for d in (:random_per_visit, :common_panel, :preferential_positive, :mnar_violation)
            sc_a = sim_a.scenarios[d]
            sc_b = sim_b.scenarios[d]
            @test isequal(sc_a.data, sc_b.data)
            @test sc_a.mask.observed == sc_b.mask.observed
            @test sc_a.realised_followup_cost == sc_b.realised_followup_cost

            # Baseline visit is measured in all animals.
            @test all(sc_a.mask.observed[:, 1])

            # Observed outcomes strictly equal the unchanged latent oracle wherever recorded.
            for j in 1:5
                obs_j = sc_a.mask.observed[:, j]
                @test sc_a.data[obs_j, sc_a.outcomes[j]] == sim_a.oracle[obs_j, j]
                @test all(ismissing, sc_a.data[.!obs_j, sc_a.outcomes[j]])
            end

            # Cross-design pairing: instrument readings and scores match across passive designs.
            @test sc_a.data.risk == sim_a.scenarios[:random_per_visit].data.risk
            for j in 1:5
                @test sc_a.data[!, Symbol(:x, j)] == sim_a.scenarios[:random_per_visit].data[!, Symbol(:x, j)]
                @test sc_a.data[!, sc_a.predictions[j]] == sim_a.scenarios[:random_per_visit].data[!, Symbol(:pred, j)]
            end
        end

        # Independent pilot seed changes preferential calibration without disturbing oracle or random_per_visit.
        @test isequal(sim_a.scenarios[:random_per_visit].data, sim_pilot.scenarios[:random_per_visit].data)
        @test sim_a.scenarios[:preferential_positive].data.p2 != sim_pilot.scenarios[:preferential_positive].data.p2

        # Positivity bounds and MNAR working-probability ignorance.
        pref = sim_a.scenarios[:preferential_positive]
        mnar = sim_a.scenarios[:mnar_violation]
        @test !pref.mar_violated
        @test mnar.mar_violated
        for j in 2:5
            pj = pref.data[!, pref.probabilities[j]]
            @test all(p -> 0.05 <= p <= 0.95, pj)
        end
        @test mnar.data.p2 == pref.data.p2
        @test mnar.mask.observed != pref.mask.observed

        # Independent noise and calibration_shift leave oracle and recording masks intact.
        sim_noise = simulate_observation_designs(; n = 100, budget = 200, seed = 813, pilot_seed = 913, noise = 1.4)
        sim_shift = simulate_observation_designs(; n = 100, budget = 200, seed = 813, pilot_seed = 913, calibration_shift = 0.8)

        @test sim_noise.oracle == sim_a.oracle
        @test sim_shift.oracle == sim_a.oracle
        for d in (:random_per_visit, :common_panel, :preferential_positive, :mnar_violation)
            @test sim_noise.scenarios[d].mask.observed == sim_a.scenarios[d].mask.observed
            @test sim_shift.scenarios[d].mask.observed == sim_a.scenarios[d].mask.observed
            @test sim_noise.scenarios[d].data.x2 != sim_a.scenarios[d].data.x2
            @test sim_shift.scenarios[d].data.x2 == sim_a.scenarios[d].data.x2
            @test all(sim_shift.scenarios[d].data.pred2 .> sim_a.scenarios[d].data.pred2)
        end
    end

    @testset "Exact budget mode and common panel blocking" begin
        sim_exact = simulate_observation_designs(; n = 100, budget = 200, seed = 813, budget_mode = :exact)
        rpv = sim_exact.scenarios[:random_per_visit]
        cp = sim_exact.scenarios[:common_panel]
        @test rpv.realised_followup_cost == 200
        @test cp.realised_followup_cost == 200
        @test vec(sum(rpv.mask.observed; dims = 1)) == [100, 50, 50, 50, 50]
        @test vec(sum(cp.mask.observed; dims = 1)) == [100, 50, 50, 50, 50]
        @test cp.mask.observed[:, 2] == cp.mask.observed[:, 3] == cp.mask.observed[:, 4] == cp.mask.observed[:, 5]
        @test rpv.mask.observed[:, 2] != rpv.mask.observed[:, 3]

        for sc in values(sim_exact.scenarios)
            @test !sc.inference_supported
        end

        cmp_exact = compare_observation_designs(sim_exact)
        for res in values(cmp_exact.scenarios)
            @test res.status === :blocked
            @test res.estimates === nothing
            @test res.empirical_coverage === nothing
            @test res.reason isa String
        end

        sim_exp = simulate_observation_designs(; n = 100, budget = 200, seed = 813, budget_mode = :expected)
        cmp_exp = compare_observation_designs(sim_exp; method = :va_ppi_f, level = 0.95)
        @test cmp_exp.scenarios[:common_panel].status === :blocked
        @test cmp_exp.scenarios[:common_panel].estimates === nothing
        @test cmp_exp.scenarios[:common_panel].empirical_coverage === nothing
        @test cmp_exp.scenarios[:common_panel].expected_pairs_between_followups == 50.0

        for d in (:random_per_visit, :preferential_positive, :mnar_violation)
            res = cmp_exp.scenarios[d]
            @test res.status === :ok
            @test length(res.estimates) == 5
            @test length(res.se) == 5
            @test length(res.ci_lower) == 5
            @test length(res.ci_upper) == 5
            @test length(res.ess) == 5
            @test length(res.max_weight) == 5
            @test all(isfinite, res.estimates)
            @test all(>(0), res.se)
            @test res.realised_followup_cost == sim_exp.scenarios[d].realised_followup_cost
            @test res.empirical_coverage === nothing
        end

        for alt_method in (:wov, :va_ppi_m)
            cmp_alt = compare_observation_designs(sim_exp; method = alt_method, correction = :df)
            @test cmp_alt.scenarios[:common_panel].status === :blocked
            @test cmp_alt.scenarios[:random_per_visit].status === :ok
            @test cmp_alt.scenarios[:random_per_visit].empirical_coverage === nothing
        end

        zero_summary = observation_design_summary(; n = 100, visits = 5, budget = 0, budget_mode = :expected)
        @test !zero_summary.random_per_visit.inference_supported
        @test zero_summary.random_per_visit.expected_pairs_between_followups == 0.0

        @test_throws ArgumentError compare_observation_designs(sim_exp; target = :unknown)
        @test_throws ArgumentError compare_observation_designs(sim_exp; target = :pair_transition, from = 3, to = 2)
        @test_throws ArgumentError compare_observation_designs(sim_exp; target = :conditional_acquisition, from = 2, to = 6)

        if isdefined(CausalTargeted, :VisitPairTransition) && isdefined(CausalTargeted, :ConditionalAcquisition)
            @testset "Transition and conditional acquisition targets" begin
                sim_exp_pair = simulate_observation_designs(; n = 300, budget = 600, seed = 813, budget_mode = :expected)
                for (tgt_sym, expected_label, support_len) in (
                    (:pair_transition, "Pr(Y[1]=0, Y[2]=1)", 1),
                    (:conditional_acquisition, "Pr(Y[2]=1 | Y[1]=0)", 2),
                )
                    cmp_exp_t = compare_observation_designs(sim_exp_pair; target = tgt_sym, from = 2, to = 3)
                    @test cmp_exp_t.target === tgt_sym
                    @test length(cmp_exp_t.truth) == 1
                    @test 0.0 < cmp_exp_t.truth[1] < 1.0
                    @test cmp_exp_t.scenarios[:common_panel].status === :blocked
                    @test cmp_exp_t.scenarios[:common_panel].estimates === nothing
                    @test cmp_exp_t.scenarios[:common_panel].empirical_coverage === nothing

                    for d in (:random_per_visit, :preferential_positive, :mnar_violation)
                        res = cmp_exp_t.scenarios[d]
                        @test res.status === :ok
                        @test length(res.estimates) == 1
                        @test length(res.se) == 1
                        @test length(res.ci_lower) == 1
                        @test length(res.ci_upper) == 1
                        @test length(res.ess) == support_len
                        @test length(res.max_weight) == support_len
                        @test length(res.contributing) == support_len
                        @test isfinite(only(res.estimates))
                        @test only(res.se) > 0
                        @test res.empirical_coverage === nothing
                        @test res.payload.parameter_labels == [expected_label]
                    end

                    for alt_method in (:wov, :va_ppi_m)
                        cmp_alt_t = compare_observation_designs(sim_exp_pair; method = alt_method,
                            correction = :df, target = tgt_sym, from = 2, to = 3)
                        @test cmp_alt_t.scenarios[:common_panel].status === :blocked
                        @test cmp_alt_t.scenarios[:random_per_visit].status === :ok
                        @test length(cmp_alt_t.scenarios[:random_per_visit].estimates) == 1
                    end

                    cmp_exact_t = compare_observation_designs(sim_exact; target = tgt_sym, from = 2, to = 3)
                    for res in values(cmp_exact_t.scenarios)
                        @test res.status === :blocked
                        @test res.estimates === nothing
                        @test res.empirical_coverage === nothing
                    end
                end
            end
        end
    end

    @testset "Monte Carlo evaluation and unsupported refusal" begin
        mc_exact = evaluate_observation_designs_mc(;
            n_reps = 4, n = 100, budget = 200, budget_mode = :exact,
            designs = (:random_per_visit, :common_panel),
        )
        for d in (:random_per_visit, :common_panel)
            @test mc_exact.scenarios[d].status === :unsupported
            @test mc_exact.scenarios[d].empirical_coverage === nothing
            @test mc_exact.scenarios[d].bias === nothing
        end

        mc = evaluate_observation_designs_mc(;
            n_reps = 6, n = 100, budget = 200, seed = 813, pilot_seed = 913,
            budget_mode = :expected, method = :va_ppi_f,
            designs = (:random_per_visit, :common_panel, :preferential_positive, :mnar_violation),
        )
        @test mc.scenarios[:common_panel].status === :unsupported
        @test mc.scenarios[:common_panel].empirical_coverage === nothing
        @test mc.scenarios[:common_panel].bias === nothing

        for d in (:random_per_visit, :preferential_positive, :mnar_violation)
            res = mc.scenarios[d]
            @test res.status === :ok
            @test res.failed_fits isa Int
            @test res.successful_fits + res.failed_fits == 6
            @test length(res.bias) == 5
            @test length(res.rmse) == 5
            @test length(res.empirical_coverage) == 5
            @test length(res.bias_mcse) == 5
            @test length(res.coverage_mcse) == 5
            @test all(isfinite, res.bias)
            @test all(x -> isfinite(x) && x >= 0, res.rmse)
            @test all(c -> 0.0 <= c <= 1.0, res.empirical_coverage)
            @test all(x -> isfinite(x) && x >= 0, res.bias_mcse)
            @test all(x -> isfinite(x) && x >= 0, res.coverage_mcse)
            @test res.mean_realised_followup_cost > 0
            @test res.mar_violated == (d === :mnar_violation)
        end
    end
end
