# SPDX-License-Identifier: MIT

using Test
using DAGMakie
using CausalWorkbench
using DataFrames
import Bonito

@testset "Data panel estimator routing" begin
    dag = DAGState(; graph_kind = :dag)
    for label in ("A", "M", "Y")
        apply_command!(dag, AddNode(NodeID(label), label))
    end
    data = DataFrame(A = [0.0, 1.0, 2.0, 3.0], M = [1.0, 0.0, 2.0, 3.0], Y = [0.0, 1.0, 3.0, 2.0])
    default = workbench_data_payload(dag, data)
    @test default.estimation.estimator == "lmtp_grid"

    for estimator in (:discrete_lmtp, :iv_2sls, :frontdoor, :proximal_2sls, :mediation)
        payload = workbench_data_payload(dag, data; estimator, mediator = :M)
        wire = Bonito.JSON.parse(Bonito.JSON.json(payload))
        @test wire["error"] === nothing
        @test wire["estimation"]["estimator"] == string(estimator)
        @test wire["estimation"]["status"] == "blocked"
        @test wire["estimation"]["estimate"] === nothing
    end

    data.M = ["one", "two", "one", "two"]
    payload = workbench_data_payload(dag, data; estimator = :mediation, mediator = :M)
    @test payload.falsification === nothing
    @test payload.falsification_error isa String
    @test payload.estimation.status == "blocked"
end
