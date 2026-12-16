# SPDX-License-Identifier: MIT

@testset "Browser simulation action schedules" begin
    state = DAGState(; graph_kind = :digraph)
    for name in ("A", "B")
        apply_command!(state, AddNode(NodeID(name), name; metadata = Dict(
            :mechanism => NodeMechanism(; noise_sd = 0),
        )))
    end
    actions = [
        Dict("kind" => "do", "variable" => "A", "onset_time" => 0, "value" => 2),
        Dict("kind" => "shift", "variable" => "B", "onset_time" => 1, "value" => 3),
        Dict("kind" => "do", "variable" => "A", "onset_time" => 2, "value" => 4),
        Dict("kind" => "do", "variable" => "A", "onset_time" => 2, "value" => 5),
    ]
    config = Dict("actions" => actions, "seed" => 8, "n_draws" => 12, "unit_idx" => 2)
    payload = workbench_simulation_payload(state, 3, config)
    @test payload.error === nothing
    @test length(payload.actions) == 4
    @test payload.series[1].unit_cf == [2, 2, 5, 5]
    @test payload.series[2].unit_cf == [0, 3, 3, 3]

    exported = Base.include_string(Module(gensym(:SimulationExport)), payload.julia_code)
    @test exported.series == payload.series
    @test (exported.seed, exported.n_draws, exported.unit_idx) == (8, 12, 2)

    baseline = workbench_simulation_payload(state, 3, Dict("actions" => []))
    @test baseline.error === nothing
    @test isempty(baseline.actions)
    @test all(s -> s.invariant, baseline.series)

    for invalid in (nothing, "do", [nothing], [Dict("kind" => "do", "variable" => "gone")])
        @test workbench_simulation_payload(state, 3, Dict("actions" => invalid)).error !== nothing
    end
    legacy = workbench_simulation_payload(state, 3, first(actions))
    @test legacy.error === nothing
    @test legacy.intervention == only(legacy.actions)
end
