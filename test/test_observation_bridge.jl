# SPDX-License-Identifier: MIT

import CausalTargeted

@testset "Wide observation binding" begin
    data = DataFrame(
        animal = ["a", "c", "b", "d"],
        y0 = [0, 1, 0, 1],
        y1 = [missing, 1, 0, missing],
        y2 = [1, missing, 1, 0],
        x0 = [0.2, 0.7, 0.4, 0.8],
        x1 = [0.7, 0.8, 0.3, 0.2],
        x2 = [0.8, 0.4, 0.7, 0.3],
        score0 = [0.1, 0.9, 0.2, 0.8],
        score1 = [0.6, 0.9, 0.2, 0.1],
        score2 = [0.7, 0.3, 0.8, 0.2],
        r1 = [false, true, true, false],
        r2 = [1, 0, 1, 1],
        p0 = ones(4),
        p1 = fill(0.5, 4),
        p2 = fill(0.75, 4),
    )
    initial = copy(data)
    id = :animal
    times = [0, 1, 3]
    outcomes = [:y0, :y1, :y2]
    predictions = [:score0, :score1, :score2]
    structurally_observed = [1]
    indicators = Dict(1 => :r1, 3 => :r2)
    node_map = Dict(
        (NodeID("outcome"), time) => outcome for (time, outcome) in zip(times, outcomes)
    )
    for (time, x, score) in zip(times, [:x0, :x1, :x2], predictions)
        node_map[(NodeID("instrument"), time)] = x
        node_map[(NodeID("analysis-only score"), time)] = score
    end
    metadata = (; id, node_map, times, outcomes, predictions, structurally_observed, indicators)
    binding = bind_observations(data; metadata...)
    @test binding.spec === nothing
    @test binding.visit_sets === nothing
    @test !binding.estimation_available
    @test binding.estimation_message isa String
    @test binding.mask isa ObservationMask
    @test binding.mask.time_indexed
    @test binding.mask.columns == outcomes
    @test binding.mask.observed == Bool[1 0 1; 1 1 0; 1 1 1; 1 0 1]
    @test binding.ids == data.animal
    @test binding.times == times
    @test binding.auxiliary == Dict((NodeID("instrument"), time) => x
        for (time, x) in zip(times, [:x0, :x1, :x2]))
    @test isequal(binding.data, data)
    @test isequal(initial, data)
    @test binding.data.y1 !== data.y1
    @test ismissing(binding.data.y1[1])
    @test binding.data.y2[1] == 1

    @test_throws ArgumentError bind_observations(data[[1, 1], :]; metadata...)
    invalid_id = copy(data)
    invalid_id.animal[1] = " "
    @test_throws ArgumentError bind_observations(invalid_id; metadata...)
    invalid_id.animal = [1, 2, Inf, 4]
    @test_throws ArgumentError bind_observations(invalid_id; metadata...)
    @test_throws ArgumentError bind_observations(select(data, Not(:x1)); metadata...)
    @test_throws ArgumentError bind_observations(data; merge(metadata, (; times = [0, 1, 1]))...)
    @test_throws ArgumentError bind_observations(data; merge(metadata, (; structurally_observed = [1, 2]))...)
    @test_throws ArgumentError bind_observations(data; merge(metadata, (; id = :unknown))...)
    @test_throws ArgumentError bind_observations(data; merge(metadata, (;
        node_map = filter(pair -> last(pair) != :y1, node_map)))...)
    unavailable = copy(data)
    unavailable.score1 = [missing, 0.9, 0.2, 0.1]
    @test_throws ArgumentError bind_observations(unavailable; metadata...)

    inconsistent = copy(data)
    inconsistent.r1[1] = true
    inconsistent.r2[2] = 1
    error = try
        bind_observations(inconsistent; metadata...)
    catch err
        err
    end
    @test error isa ArgumentError
    @test occursin(":r1 disagrees with outcome :y1 at model time 1", sprint(showerror, error))
    @test occursin(":r2 disagrees with outcome :y2 at model time 3", sprint(showerror, error))

    graph = DAGState()
    apply_command!(graph, AddNode(NodeID("outcome"), "Outcome"; position = (0.0, 0.0)))
    @test bind_data_columns(graph, data; column_map = Dict(NodeID("outcome") => :y0)).n == 4
    @test_throws ArgumentError bind_data_columns(graph, data;
        column_map = Dict(NodeID("outcome") => :y1))

    if isdefined(CausalTargeted, :LongitudinalPPISpec)
        spec_metadata = (; times, outcomes, predictions, structurally_observed, provenance = :synthetic)
        known = CausalTargeted.KnownObservation([:p0, :p1, :p2])
        spec = CausalTargeted.LongitudinalPPISpec(; spec_metadata...,
            observation = known, target = CausalTargeted.VisitMeanChange(1, 3))
        bound = bind_observations(data, spec; id, node_map, indicators)
        @test bound.estimation_available
        @test bound.estimation_message === nothing
        @test bound.visit_sets == [[1], [2], [3]]
        @test bound.spec.provenance === :synthetic
        @test bound.spec.target.to == 3
        @test bound.spec.observation.probabilities == [:p0, :p1, :p2]
        @test bound.spec.times !== spec.times
        @test isequal(bound.data, initial)

        bad_probability = copy(data)
        bad_probability.p0[1] = 0.8
        @test_throws ArgumentError bind_observations(bad_probability, spec; id, node_map, indicators)
        bad_probability.p0[1] = 1
        bad_probability.p1[1] = 0
        @test_throws ArgumentError bind_observations(bad_probability, spec; id, node_map, indicators)
        @test_throws ArgumentError bind_observations(select(data, Not(:p1)), spec; id, node_map, indicators)
        matrix_spec = CausalTargeted.LongitudinalPPISpec(; spec_metadata...,
            observation = CausalTargeted.KnownObservation(Matrix(data[:, [:p0, :p1, :p2]])))
        @test bind_observations(data, matrix_spec; id, node_map, indicators).estimation_available
        @test_throws ArgumentError bind_observations(data[1:2, :], matrix_spec; id, node_map, indicators)

        history = CausalTargeted.LogisticObservation([[:ignored_at_baseline], [:x0], [:r1, :x1]])
        spec = CausalTargeted.LongitudinalPPISpec(; spec_metadata..., observation = history)
        @test bind_observations(data, spec; id, node_map, indicators).spec.observation.histories ==
            history.histories
        unavailable = copy(data)
        unavailable.x1 = [missing, 0.8, 0.3, 0.2]
        @test_throws ArgumentError bind_observations(unavailable, spec; id, node_map, indicators)
        future = CausalTargeted.LogisticObservation([Symbol[], [:y2], Symbol[]])
        spec = CausalTargeted.LongitudinalPPISpec(; spec_metadata..., observation = future)
        @test_throws ArgumentError bind_observations(data, spec; id, node_map, indicators)
        pop!(spec.observation.histories)
        @test_throws ArgumentError bind_observations(data, spec; id, node_map, indicators)
        design = CausalTargeted.LongitudinalLinearModel([[:x0], [:x1], [:x2]])
        spec = CausalTargeted.LongitudinalPPISpec(; spec_metadata..., observation = known, target = design)
        @test_throws ArgumentError bind_observations(unavailable, spec; id, node_map, indicators)
        pop!(spec.target.designs)
        @test_throws ArgumentError bind_observations(data, spec; id, node_map, indicators)
    end
end
