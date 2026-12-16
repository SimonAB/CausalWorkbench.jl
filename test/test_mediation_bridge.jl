using Test, CausalWorkbench, DAGMakie, Random, DataFrames

@testset "Interventional mediation from a named graph" begin
    s = DAGState(; graph_kind = :dag)
    for id in ("A", "M", "Y", "W")
        apply_command!(s, AddNode(NodeID(id), id))
    end
    for (u, v) in (("A", "M"), ("M", "Y"), ("A", "Y"), ("W", "M"), ("W", "Y"))
        apply_command!(s, AddEdge(NodeID(u), NodeID(v)))
    end
    apply_command!(s, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))
    rng = MersenneTwister(86)
    A, W, e, v = eachcol(randn(rng, 500, 4))
    M = A + W + e
    df = DataFrame(; A, W, marker = M, Y = A + 2M + W + v)
    fit(m; kw...) = estimate_from_workbench(s, df; estimator = :mediation, mediator = m, kw...)
    @test fit(nothing).status == :blocked
    @test fit(:W).status == :blocked
    @test fit(:M).missing_nodes == ["M"]
    @test fit(:M; column_map = Dict(:M => :A)).status == :blocked
    res = fit(:M; column_map = Dict(:M => :marker))
    @test res.status == :estimated
    @test res.adjustment_cols == [:W]
    @test res.estimate == res.te
    @test res.nie ≈ 1 atol = 0.25
    @test res.te ≈ res.nde + res.nie
    @test isnothing(res.se)
    replay = Module()
    Core.eval(replay, :(df = $df))
    @test Core.eval(replay, Meta.parseall(res.code)) == (; res.nde, res.nie, res.te)
    apply_command!(s, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")], estimand = :direct)))
    labelled = DataFrame(; A, W, M = ifelse.(M .> 0, "high", "low"), Y = A + (M .> 0) + W + v)
    csv = "A,W,M,Y\n" * join((join(row, ",") for row in eachrow(labelled)), "\n")
    uploaded = CausalWorkbench._parse_csv_text(csv)
    @test eltype(uploaded.M) == String
    @test eltype(uploaded.A) == Float64
    wire = workbench_data_payload(s, uploaded; estimator = :mediation, mediator = :M)
    @test wire.error === nothing
    @test wire.falsification === nothing
    @test wire.estimation.status == "estimated"
    @test wire.estimation.estimate == wire.estimation.nde
    @test wire.estimation.te ≈ wire.estimation.nde + wire.estimation.nie
    @test wire.estimation.nde ≈ 0.5 atol = 0.15
    apply_command!(s, AddEdge(NodeID("A"), NodeID("W")))
    @test fit(:M; column_map = Dict(:M => :marker)).status == :blocked
end
