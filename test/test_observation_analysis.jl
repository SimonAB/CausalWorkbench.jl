# SPDX-License-Identifier: MIT

import CausalTargeted

@testset "Observation analysis in the local drawer" begin
    state = DAGState()
    apply_command!(state, AddNode(NodeID("Y"), "Reference"))
    rng = MersenneTwister(98)
    n = 90
    df = DataFrame(animal = ["private-id-$i" for i in 1:n], x = randn(rng,n))
    times = [0, 2, 5]
    for j in 1:3
        y = rand(rng,n) .< 0.4
        df[!, Symbol(:y,j)] = [j == 1 || rand(rng) < 0.7 ? Int(v) : missing for v in y]
        df[!, Symbol(:s,j)] = 0.1 .+ 0.45 .* y .+ 0.3 .* rand(rng,n)
        df[!, Symbol(:p,j)] = fill(j == 1 ? 1.0 : 0.7,n)
        df[!, Symbol(:m,j)] = fill(0.4,n)
    end
    initial = copy(df)
    source = Ref{Any}((; table = df, raw = nothing))
    mappings = [(; time, outcome = "y$j", outcome_node = "Y", prediction = "s$j",
        structural = j == 1) for (j,time) in enumerate(times)]
    config = (; target = "visit_mean", from = 2, to = 5, level = 0.9, correction = "df",
        probability_source = "known", probabilities = ["", "p2", "p3"],
        histories = [String[], ["x"], ["x"]], covariates = String[],
        designs = [["x"], ["x"], ["x"]], conditional_means = ["", "m2", "m3"])
    function analyse(; kwargs...)
        request = (; seq = 18, op = "estimate", id = "animal", mappings,
            analysis = merge(config, (; kwargs...)))
        response = CausalWorkbench._observation_response!(source, state,
            Bonito.JSON.parse(Bonito.JSON.json(request)))
        @test isnothing(response.error)
        @test response.semantic_revision == state.semantic_revision
        @test length(response.result.subjects) == n
        @test !isempty(Bonito.JSON.json(response))
        return response.analysis
    end
    @test length(analyse(target = "transition").pair) == n
    @test isempty(analyse(target = "acquisition").methods)
    @test !isnothing(analyse(target = "acquisition", to = 0).error)
    if isdefined(CausalTargeted, :LongitudinalPPISpec)
        function replay(method; table = df)
            @test !occursin("private-id", method.code)
            mod = Module()
            Core.eval(mod, :(df = $table))
            Base.include_string(mod, method.code)
        end
        known = analyse()
        @test isnothing(known.error)
        @test length(known.methods) == 5
        @test length(known.probabilities) == n
        @test known.probabilities[1] == [1.0, 0.7, 0.7]
        @test known.groups == [[0], [2], [5]]
        @test known.support[3].n == count(!ismissing, df.y3)
        @test length(known.patterns) == 1
        @test isempty(known.methods[1].reference_support)
        @test first(known.methods[2].reference_support).n == n
        @test first(known.methods[3].reference_support).n == count(ismissing, df.y2)
        @test first(known.methods[3].reference_support).group == 2
        @test all(i -> known.eligibility[i][3].filtered &&
            known.eligibility[i][3].missing_exact == ismissing(df.y3[i]), 1:n)
        for method in known.methods[1:3]
            @test method.status == "ok"
            direct = replay(method)
            est = only(method.estimates)
            @test est.estimate ≈ direct.estimate[3]
            @test est.influence ≈ direct.ic[:,3]
            @test est.lower ≈ direct.ci_lower[3]
            @test est.upper ≈ direct.ci_upper[3]
            @test est.ess ≈ direct.diagnostics.support[3].effective_n
            @test method.covariance[3] ≈ direct.covariance[3,:]
            @test length(method.covariance_labels) == 3
        end
        change = analyse(target = "visit_mean_change", probability_source = "logistic")
        fit = replay(change.methods[2])
        @test fit.spec.target.from == 2 && fit.spec.target.to == 3
        @test only(change.methods[2].estimates).se ≈ only(fit.se)
        @test !isnothing(analyse(probabilities = ["", "p2", "absent"]).error)
        @test !isnothing(analyse(to = 77).error)
        linear = analyse(target = "linear", dr = true)
        @test length(linear.methods) == 7
        for method in linear.methods[4:5]
            @test method.status == "ok"
            @test replay(method).estimate ≈ getproperty.(method.estimates, :estimate)
        end
        slope = analyse(target = "pairwise_slope", bandwidth = 0.8)
        @test slope.groups == [[0,2],[0,5],[2,5]]
        @test length(slope.patterns) >= 3
        @test replay(first(slope.methods)).spec.target.bandwidth == 0.8
        # A column name is data even when it looks like a Julia expression.
        odd = Symbol("a \"\$x\"; error(1)")
        renamed = rename(df, :y1 => odd)
        spec = CausalTargeted.LongitudinalPPISpec(; outcomes = [odd, :y2, :y3],
            observation = CausalTargeted.KnownObservation([:p1,:p2,:p3]),
            structurally_observed = [1], times, masks = [[0]])
        node_map = Dict((NodeID("R"), t) => c for (t,c) in zip(times, spec.outcomes))
        bound = bind_observations(renamed, spec; id = :animal, node_map)
        code = to_observation_julia_code(bound)
        @test replay((; code); table = renamed).spec.outcomes[1] == odd
        @test_throws ArgumentError to_observation_julia_code(bound; method = :dr_va_ppi_m)
        matrix = Matrix(df[:, [:p1, :p2, :p3]])
        spec_matrix = CausalTargeted.LongitudinalPPISpec(; spec.outcomes,
            observation = CausalTargeted.KnownObservation(matrix),
            structurally_observed = [1], times)
        via_matrix = bind_observations(renamed, spec_matrix; id = :animal, node_map)
        source_code = to_observation_julia_code(via_matrix)
        @test occursin("KnownObservation(recording_probabilities)", source_code)
        @test !occursin("0.7", source_code)
        context = Module()
        Core.eval(context, :(df = $renamed))
        Core.eval(context, :(recording_probabilities = $matrix))
        @test Base.include_string(context, source_code).estimate ≈
            observation_payload(via_matrix).result.estimate
        constant = copy(df)
        for col in [:s1,:s2,:s3]
            constant[!,col] .= 0.5
        end
        source[] = (; table = constant, raw = nothing)
        redundant = analyse()
        @test any(contains("no independent prediction contrast"), redundant.diagnostics.checks)
        @test only(redundant.methods[2].estimates).se ≈ only(redundant.methods[1].estimates).se
    else
        @test occursin("0.9.2", analyse().error)
    end
    @test isequal(initial, df)
end
