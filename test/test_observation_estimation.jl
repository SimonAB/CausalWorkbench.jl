# SPDX-License-Identifier: MIT

import CausalTargeted

@testset "Observation estimation and contributions" begin
    n = 36
    ids = collect(1:n)
    x = collect(range(-1.0, 1.0; length = n))
    r1 = .!iszero.(ids .% 3)
    r2 = .!iszero.(ids .% 4)
    times = [0, 1, 3]
    outcomes = [:y0, :y1, :y2]
    predictions = [:score0, :score1, :score2]
    structurally_observed = [1]
    id = :animal
    data = DataFrame(animal = ids, x = x,
        y0 = Int.(isodd.(ids)),
        y1 = ifelse.(r1, Int.(ids .% 5 .< 2), missing),
        y2 = ifelse.(r2, Int.(ids .% 7 .< 3), missing),
        score0 = 0.5 .+ 0.15 .* x, score1 = 0.4 .+ 0.20 .* x,
        score2 = 0.4 .+ 0.12 .* cos.(ids),
        p0 = ones(n), p1 = 0.65 .+ 0.10 .* x, p2 = fill(0.75, n))
    original = copy(data)
    node_map = Dict((NodeID(node), time) => column
        for (node, columns) in (("outcome", outcomes), ("analysis:prediction", predictions))
        for (time, column) in zip(times, columns))

    @testset "Data view without estimation" begin
        binding = bind_observations(data; id, node_map, times, outcomes, predictions, structurally_observed)
        payload = observation_payload(binding)
        @test payload.result === nothing
        @test payload.error isa String
        @test payload.comparisons.va_ppi_f.error isa String
        @test payload.benchmarks === nothing
        @test payload.diagnostics.checks.recorded == [n, count(r1), count(r2)]
    end

    if isdefined(CausalTargeted, :LongitudinalPPISpec)
        metadata = (; outcomes, predictions, times, structurally_observed)
        known = CausalTargeted.KnownObservation([:p0, :p1, :p2])
        fitted = CausalTargeted.LogisticObservation([Symbol[], [:x], [:x]])

        @testset "Direct parity and return after a missed visit" begin
            for (observation, source) in ((known, :known), (fitted, :estimated))
                target = CausalTargeted.VisitMeanChange(1, 3)
                spec = CausalTargeted.LongitudinalPPISpec(; metadata..., observation, target)
                binding = bind_observations(data, spec; id, node_map)
                payload = observation_payload(binding; method = :va_ppi_f, level = 0.90, correction = :df)
                @test payload.descriptive
                @test payload.error === nothing
                @test payload.probabilities.source === source
                @test payload.probabilities.values[:, 1] == ones(n)
                @test payload.result === payload.comparisons.va_ppi_f.result
                for method in (:wov, :va_ppi_f, :va_ppi_m)
                    direct = CausalTargeted.run_longitudinal_ppi(data, spec; method, level = 0.90, correction = :df)
                    comparison = getproperty(payload.comparisons, method)
                    @test comparison.error === nothing
                    fit = comparison.result
                    for field in (:estimate, :covariance, :se, :ci_lower, :ci_upper, :ic)
                        @test getproperty(fit, field) == getproperty(direct, field)
                    end
                    @test fit.diagnostics.rank == direct.diagnostics.rank
                    @test fit.diagnostics.support == direct.diagnostics.support
                    @test fit.diagnostics.probability_ranges == map(extrema, eachcol(payload.probabilities.values))
                end
                @test payload.eligibility.observed[3, :] == Bool[1, 0, 1]
                @test all(payload.eligibility.filtered[1].reference[:, 2])
                @test payload.eligibility.missing_exact[1].reference[:, 2] == .!r1
                @test payload.eligibility.missing_exact[1].reference[:, 3] == .!r2
                @test payload.benchmarks.complete_case.contributing == count(r2)
                @test payload.benchmarks.complete_case.estimate ≈
                    [(sum(skipmissing(data.y2)) - sum(data.y0[r2])) / count(r2)]
                @test payload.benchmarks.naive_substitution.contributing == n
                @test payload.benchmarks.naive_substitution.estimate ≈
                    [(sum(coalesce.(data.y2, data.score2)) - sum(data.y0)) / n]
                @test isequal(binding.data, original)
            end
            @test isequal(data, original)
        end

        @testset "Rank zero and unsupported reference patterns" begin
            spec = CausalTargeted.LongitudinalPPISpec(; metadata..., observation = known)
            constant = copy(data)
            for column in predictions
                constant[!, column] .= 1
            end
            binding = bind_observations(constant, spec; id, node_map)
            payload = observation_payload(binding; method = :va_ppi_m)
            wov = payload.comparisons.wov.result
            for method in (:va_ppi_f, :va_ppi_m)
                fit = getproperty(payload.comparisons, method).result
                @test fit.diagnostics.rank == 0
                @test !isempty(fit.diagnostics.null_columns)
                @test fit.estimate == wov.estimate
                @test fit.se == wov.se
            end

            all_recorded = copy(data)
            all_recorded.y1 = coalesce.(data.y1, 0)
            binding = bind_observations(all_recorded, spec; id, node_map)
            payload = observation_payload(binding; method = :va_ppi_m)
            @test payload.result === nothing
            @test payload.error isa String
            @test occursin("exact-pattern", payload.remedy)
            @test payload.comparisons.wov.error === nothing
            @test payload.comparisons.va_ppi_f.error === nothing
            @test !any(payload.eligibility.missing_exact[1].reference[:, 2])

            disjoint = copy(data)
            disjoint.y2 = ifelse.(r1, missing, Int.(ids .% 7 .< 3))
            disjoint.p1 = Any[data.p1...]
            binding = bind_observations(disjoint, spec; id, node_map)
            payload = observation_payload(binding)
            @test payload.result !== nothing
            @test payload.probabilities.values[:, 2] == data.p1
            @test payload.benchmarks.complete_case.estimate === nothing
            @test payload.benchmarks.complete_case.contributing == 0
            @test occursin("at least two subjects", payload.benchmarks.complete_case.error)
            @test payload.benchmarks.naive_substitution.contributing == n
        end

        @testset "Recording model failure and unavailable predictions" begin
            separated = copy(data)
            separated.separates_recording = Int.(r1)
            logistic = CausalTargeted.LogisticObservation([Symbol[], [:separates_recording], [:x]])
            spec = CausalTargeted.LongitudinalPPISpec(; metadata..., observation = logistic)
            binding = bind_observations(separated, spec; id, node_map)
            payload = observation_payload(binding)
            @test payload.result === nothing
            @test payload.probabilities === nothing
            @test payload.diagnostics.checks.probability_error isa String
            @test occursin("history", payload.remedy)
            @test payload.eligibility.observed[:, 2] == r1
            @test payload.benchmarks.complete_case.error === nothing

            unavailable = copy(separated)
            unavailable.score1 = ifelse.(r1, data.score1, missing)
            @test_throws ArgumentError bind_observations(unavailable, spec; id, node_map)
        end

        @testset "Non-adjacent visit pairs" begin
            target = CausalTargeted.PairwiseSlope()
            spec = CausalTargeted.LongitudinalPPISpec(; metadata..., observation = known, target)
            binding = bind_observations(data, spec; id, node_map)
            payload = observation_payload(binding)
            @test spec.visit_sets == [[1, 2], [1, 3], [2, 3]]
            @test payload.eligibility.observed[3, :] == Bool[0, 1, 0]
            @test payload.result.diagnostics.support[2].contributing == count(r2)
            for (j, pattern) in pairs(payload.eligibility.filtered)
                @test vec(sum(pattern.reference; dims = 1)) ==
                    [s.contributing for s in payload.comparisons.va_ppi_f.result.diagnostics.mask_support[j].reference]
            end
            for (j, pattern) in pairs(payload.eligibility.missing_exact)
                @test vec(sum(pattern.reference; dims = 1)) ==
                    [s.contributing for s in payload.comparisons.va_ppi_m.result.diagnostics.mask_support[j].reference]
            end
        end

        @testset "Opt-in DR-VA-PPI" begin
            target = CausalTargeted.LongitudinalLinearModel([[:x], [:x], [:x]])
            spec = CausalTargeted.LongitudinalPPISpec(; metadata..., observation = known, target)
            binding = bind_observations(data, spec; id, node_map)
            blocked = observation_payload(binding; method = :dr_va_ppi_f)
            @test blocked.result === nothing
            @test !hasproperty(blocked.comparisons, :dr_va_ppi_f)
            @test occursin("experimental", blocked.error)
            conditional_means = [:y0, :x, :x]
            payload = observation_payload(binding; method = :dr_va_ppi_f, experimental = true, conditional_means)
            for (augmented, method) in ((:dr_va_ppi_f, :va_ppi_f), (:dr_va_ppi_m, :va_ppi_m))
                direct = CausalTargeted.run_dr_longitudinal_ppi(data, spec; conditional_means, method)
                result = getproperty(payload.comparisons, augmented).result
                @test result.estimate == direct.estimate
                @test result.covariance == direct.covariance
                @test result.ic == direct.ic
                @test result.diagnostics.correction_roots == direct.diagnostics.correction_roots
            end
            invalid = observation_payload(binding; method = :dr_va_ppi_f, experimental = true,
                conditional_means = [:y0, :not_mapped, :x])
            @test occursin("external conditional-mean column", invalid.remedy)
            @test invalid.comparisons.wov.error === nothing
        end

        if isdefined(CausalTargeted, :VisitPairTransition) && isdefined(CausalTargeted, :ConditionalAcquisition)
            @testset "Transition and conditional acquisition parity and code export" begin
                cc_rows = r1 .& r2
                naive_y1 = Float64.(coalesce.(data.y1, data.score1))
                naive_y2 = Float64.(coalesce.(data.y2, data.score2))
                targets = (
                    (
                        target = CausalTargeted.VisitPairTransition(2, 3),
                        sets = [[2, 3]],
                        labels = ["Pr(Y[1]=0, Y[3]=1)"],
                        code_token = "VisitPairTransition(2, 3)",
                        cc_est = [sum((1 .- data.y1[cc_rows]) .* data.y2[cc_rows]) / count(cc_rows)],
                        naive_est = [sum((1 .- naive_y1) .* naive_y2) / n],
                    ),
                    (
                        target = CausalTargeted.VisitPairTransition([(1, 2), (2, 3)]),
                        sets = [[1, 2], [2, 3]],
                        labels = ["Pr(Y[0]=0, Y[1]=1)", "Pr(Y[1]=0, Y[3]=1)"],
                        code_token = "VisitPairTransition([(1, 2), (2, 3)])",
                        cc_est = [
                            sum((1 .- data.y0[cc_rows]) .* data.y1[cc_rows]) / count(cc_rows),
                            sum((1 .- data.y1[cc_rows]) .* data.y2[cc_rows]) / count(cc_rows),
                        ],
                        naive_est = [
                            sum((1 .- data.y0) .* naive_y1) / n,
                            sum((1 .- naive_y1) .* naive_y2) / n,
                        ],
                    ),
                    (
                        target = CausalTargeted.ConditionalAcquisition(2, 3),
                        sets = [[2, 3], [2]],
                        labels = ["Pr(Y[3]=1 | Y[1]=0)"],
                        code_token = "ConditionalAcquisition(2, 3)",
                        cc_est = [sum((1 .- data.y1[cc_rows]) .* data.y2[cc_rows]) / sum(1 .- data.y1[cc_rows])],
                        naive_est = [sum((1 .- naive_y1) .* naive_y2) / sum(1 .- naive_y1)],
                    ),
                )
                for case in targets
                    for observation in (known, fitted)
                        spec = CausalTargeted.LongitudinalPPISpec(; metadata..., observation, target = case.target)
                        binding = bind_observations(data, spec; id, node_map)
                        @test binding.visit_sets == case.sets
                        payload = observation_payload(binding; method = :va_ppi_f, level = 0.90, correction = :df)
                        @test payload.error === nothing
                        @test payload.parameter_labels == case.labels
                        for method in (:wov, :va_ppi_f, :va_ppi_m)
                            direct = CausalTargeted.run_longitudinal_ppi(data, spec; method, level = 0.90, correction = :df)
                            comparison = getproperty(payload.comparisons, method)
                            @test comparison.error === nothing
                            fit = comparison.result
                            for field in (:estimate, :covariance, :se, :ci_lower, :ci_upper, :ic)
                                @test getproperty(fit, field) == getproperty(direct, field)
                            end
                            @test fit.diagnostics.rank == direct.diagnostics.rank
                            @test fit.diagnostics.support == direct.diagnostics.support
                        end
                        @test payload.benchmarks.complete_case.contributing == count(cc_rows)
                        @test payload.benchmarks.complete_case.estimate ≈ case.cc_est
                        @test payload.benchmarks.naive_substitution.contributing == n
                        @test payload.benchmarks.naive_substitution.estimate ≈ case.naive_est

                        code = to_observation_julia_code(binding; method = :va_ppi_f, level = 0.90, correction = :df)
                        @test Meta.parseall(code) isa Expr
                        @test occursin(case.code_token, code)
                        mod = Module()
                        Core.eval(mod, :(df = $(copy(data))))
                        replayed = Base.include_string(mod, code)
                        @test replayed.estimate == payload.result.estimate
                        @test replayed.se == payload.result.se
                    end
                end

                zero_den = copy(data)
                zero_den.y0 .= 1
                bad_spec = CausalTargeted.LongitudinalPPISpec(; metadata..., observation = known,
                    target = CausalTargeted.ConditionalAcquisition(1, 3))
                bad_payload = observation_payload(bind_observations(zero_den, bad_spec; id, node_map))
                @test bad_payload.result === nothing
                @test occursin("initially negative", bad_payload.remedy)
                @test isequal(data, original)
            end
        end
    end
end
