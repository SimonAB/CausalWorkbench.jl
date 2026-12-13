# SPDX-License-Identifier: MIT

@testset "Local observation requests and graph changes" begin
    state = DAGState()
    apply_command!(state, AddNode(NodeID("Y"), "Infection"))
    apply_command!(state, AddNode(NodeID("X"), "Instrument"))
    revision = state.semantic_revision
    source = Ref{Any}(nothing)
    request(op; kwargs...) = CausalWorkbench._observation_response!(source, state,
        Bonito.JSON.parse(Bonito.JSON.json((; seq = 1, op, kwargs...))))
    csv = "id,y0,y1,y2,r1,x1,s0,s1,s2,private\n001,1,NA,0,0,0.7,1,0.6,0,a\n1,0,1,0,1,0.9,0,0.8,0,b"
    @test request("load"; csv).columns[1] == "id"
    mappings = [(; time = t, outcome = "y$t", outcome_node = "Y", structural = t == 0,
        indicator = t == 1 ? "r1" : "", auxiliary = t == 1 ? "x1" : "",
        auxiliary_node = "X", prediction = "s$t") for t in 0:2]
    response = request("bind"; id = "id", mappings)
    @test isnothing(response.error)
    @test isnothing(response.notice) == isdefined(CausalWorkbench.CausalTargeted, :run_longitudinal_ppi)
    @test response.result.times == [0, 1, 2]
    @test getproperty.(response.result.subjects, :id) == ["001", "1"]
    visits = first(response.result.subjects).visits
    @test getproperty.(visits, :status) == ["structural", "missing", "observed"]
    @test isnothing(visits[2].record) && visits[2].prediction == 0.6
    @test visits[2].auxiliary == 0.7 && visits[2].indicator == 0
    @test visits[3].returned && !last(response.result.subjects).visits[3].returned
    @test !occursin("private", Bonito.JSON.json(response.result))
    @test state.semantic_revision == revision
    @test isnothing(request("refresh").result)
    invalid = copy(mappings)
    invalid[2] = merge(mappings[2], (; outcome_node = "removed"))
    bad = request("bind"; id = "id", mappings = invalid)
    @test isnothing(bad.result) && occursin("removed", bad.error)
    @test !isnothing(request("load"; csv = "broken").error)
    @test isempty(request("refresh").columns)
    @test isnothing(request("bind"; id = "id", mappings).result)
    @test isempty(request("clear").columns)
    @test_throws ArgumentError CausalWorkbench._workbench_dag_studio(state;
        observation = Dict(NodeID("Y") => (; role = :outcome)), share = :local)
    ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)
    session = Bonito.Session(Bonito.NoConnection(); asset_server = Bonito.NoServer())
    commands, responses, studio = ext.studio_observables(session, state)
    panel = CausalWorkbench._observation_panel(nothing)
    @test panel(session, studio, commands, responses) !== nothing
    close(session)
    @test isempty(Bonito.Observables.listeners(responses))
end
