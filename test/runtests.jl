# SPDX-License-Identifier: MIT

using Test
using DAGMakie
using CausalDynamics
using CausalWorkbench
using DataFrames
using Graphs
using Random
using Sockets
import Bonito

@testset "CausalWorkbench.jl" begin
    include("test_dynamic_panel.jl")
    include("test_observation_bridge.jl")
    include("test_observation_panel.jl")
    include("test_observation_analysis.jl")
    include("test_observation_estimation.jl")
    include("test_observation_designs.jl")
    include("test_observation_export.jl")
    include("test_mcp_observations.jl")
    include("test_workbench_extended.jl")
    include("test_mediation_bridge.jl")
    include("test_uncertainty_bridge.jl")
    include("data_panel_routes.jl")
    include("test_simulation_schedule.jl")
    include("test_project_script.jl")
    include("test_terminal_qr.jl")
    # Classic treatment-confounder feedback: A_t -> L_{t+1}, L_t -> A_t, L_t -> Y_t, A_t -> Y_{t+1}
    state = DAGState(; graph_kind = :digraph)
    apply_command!(state, AddNode(NodeID("G"), "Genotype"; position = (0.0, 3.0),
        metadata = Dict(:temporal_support => :global, :value_representation => :attribute, :referent_id => :host)))
    apply_command!(state, AddNode(NodeID("A"), "Treatment"; position = (0.0, 2.0),
        metadata = Dict(:temporal_support => :pointwise, :value_representation => :event)))
    apply_command!(state, AddNode(NodeID("L"), "ImmuneState"; position = (2.0, 2.0),
        metadata = Dict(:temporal_support => :pointwise, :value_representation => :state)))
    apply_command!(state, AddNode(NodeID("Y"), "Burden"; position = (4.0, 2.0),
        metadata = Dict(:temporal_support => :pointwise, :value_representation => :interval_summary)))
    apply_command!(state, AddEdge(NodeID("G"), NodeID("L"); lag = 0))
    apply_command!(state, AddEdge(NodeID("A"), NodeID("L"); lag = 1))
    apply_command!(state, AddEdge(NodeID("L"), NodeID("A"); lag = 0))
    apply_command!(state, AddEdge(NodeID("L"), NodeID("Y"); lag = 0))
    apply_command!(state, AddEdge(NodeID("A"), NodeID("Y"); lag = 1))
    apply_command!(state, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

    @testset "Exact parity with CausalDynamics.unroll_temporal_dag" begin
        spec = to_temporal_spec(state)
        ref = CausalDynamics.unroll_temporal_dag(spec, 3)
        res = unroll_state(state, 3)

        @test Graphs.nv(res.unrolling.graph) == Graphs.nv(ref.graph)
        @test Graphs.ne(res.unrolling.graph) == Graphs.ne(ref.graph)
        @test res.unrolling.index_node == ref.index_node
        @test length(res.nodes) == Graphs.nv(ref.graph)
        @test length(res.edges) == Graphs.ne(ref.graph)

        # Glyphs follow value_representation (:interval_summary => rounded_rect only)
        y_nodes = filter(n -> n.variable == "Y", res.nodes)
        l_nodes = filter(n -> n.variable == "L", res.nodes)
        g_nodes = filter(n -> n.variable == "G", res.nodes)
        @test length(g_nodes) == 1
        @test only(g_nodes).is_single_node
        @test all(n -> n.glyph == "rounded_rect", y_nodes)
        @test all(n -> n.glyph == "circle", l_nodes)
    end

    @testset "Longitudinal feedback diagnostics" begin
        res = unroll_state(state, 3)
        @test res.longitudinal !== nothing
        @test res.longitudinal.has_treatment_confounder_feedback
        @test res.longitudinal.strategy === :sequential_g_methods
        @test (:L, 1) in res.longitudinal.feedback_nodes
        @test any(contains("Treatment–confounder feedback"), res.diagnostics)
    end

    @testset "TemporalEffectQuery dispatch and 22-node path edge population" begin
        # 2 global nodes + 4 pointwise nodes over t = 0:4 => 22 nodes, > 32 edges
        spec22 = TemporalDAGSpec(
            nodes = [
                TemporalNodeSpec(:G; temporal_support = GlobalSupport()),
                TemporalNodeSpec(:B; temporal_support = FromOnsetSupport(0)),
                TemporalNodeSpec(:W),
                TemporalNodeSpec(:A),
                TemporalNodeSpec(:L),
                TemporalNodeSpec(:Y),
            ],
            edges = [
                LaggedEdge(:G, :L, 0),
                LaggedEdge(:B, :A, 0),
                LaggedEdge(:W, :A, 0),
                LaggedEdge(:W, :Y, 0),
                LaggedEdge(:L, :A, 0),
                LaggedEdge(:L, :Y, 0),
                LaggedEdge(:A, :Y, 0),
                LaggedEdge(:A, :L, 1),
                LaggedEdge(:L, :L, 1),
                LaggedEdge(:Y, :Y, 1),
            ],
        )
        u22 = unroll_temporal_dag(spec22, 4)
        @test Graphs.nv(u22.graph) == 22
        @test Graphs.ne(u22.graph) > 32

        q = CausalDynamics.TemporalEffectQuery(:A, :Y, 0, 4)
        res_q = diagnose_longitudinal_query(u22, q)
        res_pos = diagnose_longitudinal_query(u22, :A, 0, :Y, 4)

        @test res_q.exposure == res_pos.exposure
        @test res_q.outcome == res_pos.outcome
        @test res_q.causal_edges == res_pos.causal_edges
        @test res_q.biasing_edges == res_pos.biasing_edges
        @test res_q.open_edges == res_pos.open_edges
        @test res_q.blocked_edges == res_pos.blocked_edges
        @test !any(contains("Path display omitted"), res_q.estimand_diagnostics)
        @test !isempty(res_q.causal_edges)
        @test !isempty(res_q.open_edges)
        @test !isempty(res_q.blocked_edges)

        res_cond = diagnose_longitudinal_query(u22, q; conditioning = [:W, :L])
        @test !isempty(res_cond.blocked_edges)

        latent_spec = TemporalDAGSpec(
            nodes = [TemporalNodeSpec(:U), TemporalNodeSpec(:A), TemporalNodeSpec(:Y)],
            edges = [LaggedEdge(:U, :A, 0), LaggedEdge(:U, :Y, 0), LaggedEdge(:A, :Y, 0)],
        )
        latent_unrolling = unroll_temporal_dag(latent_spec, 0)
        latent_result = diagnose_longitudinal_query(
            latent_unrolling, :A, 0, :Y, 0; latent = [:U],
        )
        @test latent_result.point_identifiable === false
        @test isempty(latent_result.point_adjustment)
        @test latent_result.unrestricted_point_identifiable === true
        @test latent_result.unrestricted_point_adjustment == ["U[0]"]
        @test any(contains("declared latent node"), latent_result.diagnostics)

        measured_spec = TemporalDAGSpec(
            nodes = [TemporalNodeSpec(:U), TemporalNodeSpec(:W), TemporalNodeSpec(:A), TemporalNodeSpec(:Y)],
            edges = [
                LaggedEdge(:U, :A, 0), LaggedEdge(:U, :W, 0),
                LaggedEdge(:W, :Y, 0), LaggedEdge(:A, :Y, 0),
            ],
        )
        measured_unrolling = unroll_temporal_dag(measured_spec, 0)
        measured_result = diagnose_longitudinal_query(
            measured_unrolling, :A, 0, :Y, 0; latent = [:U],
        )
        @test measured_result.point_identifiable === true
        @test measured_result.point_adjustment == ["W[0]"]
        @test measured_result.unrestricted_point_adjustment == ["U[0]"]
    end

    @testset "Temporal Julia code export" begin
        code = to_temporal_julia_code(state, 2)
        @test occursin("TemporalDAGSpec", code)
        @test occursin("GlobalSupport()", code)
        @test occursin("value_representation = :interval_summary", code)
        @test occursin("ReferentSpec(:host)", code)
        @test occursin("dagplot_temporal(unrolling)", code)
        parsed = Meta.parseall(code)
        @test parsed isa Expr
    end

    @testset "SetNodeMetadata command + Bonito panel lifecycle" begin
        apply_command!(state, SetNodeMetadata(NodeID("L"), Dict(
            :temporal_support => :from_onset,
            :onset_time => 1,
            :value_representation => :state,
        )))
        res = unroll_state(state, 3)
        l_nodes = filter(n -> n.variable == "L", res.nodes)
        @test length(l_nodes) == 1
        @test only(l_nodes).is_single_node
        onset_payload = workbench_temporal_payload(state, 3)
        @test onset_payload.error === nothing
        @test occursin("FromOnsetSupport(1)", onset_payload.code)

        # Undo restores pointwise L
        apply_command!(state, Undo())
        @test count(n -> n.variable == "L", unroll_state(state, 3).nodes) == 4

        # JSON payload & Bonito session disposal
        payload = workbench_temporal_payload(state, 2)
        @test payload.error === nothing
        @test payload.horizon == 2
        @test !isempty(payload.code)

        ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)
        session = Bonito.Session(Bonito.NoConnection(); asset_server = Bonito.NoServer())
        commands, responses, studio = ext.studio_observables(session, state)
        panel_fn = temporal_panel(2)
        dom = panel_fn(session, studio, commands, responses)
        @test dom !== nothing
        close(session)
        @test isempty(Bonito.Observables.listeners(commands))
        @test isempty(Bonito.Observables.listeners(responses))
    end

    @testset "Edge-case matrix" begin
        code_sandbox = Module(:TemporalCodeSandbox)
        Core.eval(code_sandbox, :(using CausalDynamics, DAGMakie, CairoMakie))
        function eval_generated_code(code::AbstractString)
            expr = Meta.parseall(code)
            for stmt in expr.args
                stmt isa Expr && stmt.head === :using && continue
                Core.eval(code_sandbox, stmt)
            end
            return code_sandbox
        end

        @testset "1. Empty and single-node graphs at T=0 and T=3" begin
            empty_state = DAGState(; graph_kind = :digraph)
            one_state = DAGState(; graph_kind = :digraph)
            apply_command!(one_state, AddNode(NodeID("X"), "Solo"))

            for T in (0, 3)
                res0 = unroll_state(empty_state, T)
                @test isempty(res0.nodes)
                @test isempty(res0.edges)
                @test res0.longitudinal === nothing
                code0 = to_temporal_julia_code(empty_state, T)
                @test Meta.parseall(code0) isa Expr
                eval_generated_code(code0)
                p0 = workbench_temporal_payload(empty_state, T)
                @test p0.error === nothing
                @test isempty(p0.nodes)
                @test !isempty(Bonito.JSON.json(p0))

                res1 = unroll_state(one_state, T)
                @test length(res1.nodes) == T + 1
                @test isempty(res1.edges)
                code1 = to_temporal_julia_code(one_state, T)
                @test Meta.parseall(code1) isa Expr
                eval_generated_code(code1)
                p1 = workbench_temporal_payload(one_state, T)
                @test p1.error === nothing
                @test length(p1.nodes) == T + 1
            end
        end

        @testset "2. Plain static :dag with no metadata and no lags" begin
            dag_state = DAGState(; graph_kind = :dag)
            apply_command!(dag_state, AddNode(NodeID("L"), "Confounder"))
            apply_command!(dag_state, AddNode(NodeID("A"), "Exposure"))
            apply_command!(dag_state, AddNode(NodeID("Y"), "Outcome"))
            apply_command!(dag_state, AddEdge(NodeID("L"), NodeID("A")))
            apply_command!(dag_state, AddEdge(NodeID("L"), NodeID("Y")))
            apply_command!(dag_state, AddEdge(NodeID("A"), NodeID("Y")))
            apply_command!(dag_state, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

            for T in (0, 2)
                res = unroll_state(dag_state, T)
                @test length(res.nodes) == 3 * (T + 1)
                @test length(res.edges) == 3 * (T + 1)
                @test res.longitudinal !== nothing
                @test res.longitudinal.point_identifiable
                code = to_temporal_julia_code(dag_state, T)
                @test occursin("LaggedEdge(:A, :Y, 0)", code)
                eval_generated_code(code)
                p = workbench_temporal_payload(dag_state, T)
                @test p.error === nothing
                @test p.horizon == T
            end
        end

        function make_host_parasite_state()
            s = DAGState(; graph_kind = :digraph)
            for (id, lbl) in (("G", "Genotype"), ("A", "Treatment"), ("L", "Immune"), ("Y", "Burden"))
                apply_command!(s, AddNode(NodeID(id), lbl))
            end
            apply_command!(s, AddEdge(NodeID("G"), NodeID("L"); lag = 0))
            apply_command!(s, AddEdge(NodeID("A"), NodeID("L"); lag = 0))
            apply_command!(s, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
            apply_command!(s, AddEdge(NodeID("L"), NodeID("Y"); lag = 0))
            apply_command!(s, AddEdge(NodeID("Y"), NodeID("L"); lag = 1))
            apply_command!(s, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))
            return s
        end

        @testset "3. Host-parasite feedback with varied exposure supports at T=2" begin
            for (support_meta, expected_nodes, expected_edges) in [
                (Dict(:temporal_support => :pointwise), 12, 14),
                (Dict(:temporal_support => :global), 10, 14),
                (Dict(:temporal_support => FromOnsetSupport(0)), 10, 14),
                (Dict(:temporal_support => FromOnsetSupport(1)), 10, 12),
            ]
                hp = make_host_parasite_state()
                apply_command!(hp, SetNodeMetadata(NodeID("A"), support_meta))
                res = unroll_state(hp, 2)
                @test length(res.nodes) == expected_nodes
                @test length(res.edges) == expected_edges
                @test res.longitudinal !== nothing
                code = to_temporal_julia_code(hp, 2)
                @test Meta.parseall(code) isa Expr
                p = workbench_temporal_payload(hp, 2)
                @test p.error === nothing
                @test length(p.nodes) == expected_nodes
            end

            hp_late = make_host_parasite_state()
            apply_command!(hp_late, SetNodeMetadata(NodeID("A"), Dict(:temporal_support => FromOnsetSupport(5))))
            @test_throws ArgumentError unroll_state(hp_late, 2)
            @test Meta.parseall(to_temporal_julia_code(hp_late, 2)) isa Expr
            p_late = workbench_temporal_payload(hp_late, 2)
            @test p_late.error !== nothing
            @test occursin("exceeds unrolling horizon", p_late.error)
        end

        @testset "4. Outcome Y with FromOnsetSupport(2) and GlobalSupport" begin
            # On host-parasite feedback graph with Y -> L (lag 1) and L -> Y (lag 0):
            # T=1 fails onset > T; single-node Y at T=3 creates cycle L[t] -> Y -> L[t], failing cleanly.
            for (meta, T) in [
                (Dict(:temporal_support => FromOnsetSupport(2)), 1),
                (Dict(:temporal_support => FromOnsetSupport(2)), 3),
                (Dict(:temporal_support => GlobalSupport()), 3),
            ]
                hp = make_host_parasite_state()
                apply_command!(hp, SetNodeMetadata(NodeID("Y"), meta))
                @test_throws ArgumentError unroll_state(hp, T)
                @test Meta.parseall(to_temporal_julia_code(hp, T)) isa Expr
                p = workbench_temporal_payload(hp, T)
                @test p.error !== nothing
            end

            # Without the Y -> L feedback edge, single-node Y unrolls cleanly when onset <= T.
            acyclic_hp = DAGState(; graph_kind = :digraph)
            for (id, lbl) in (("G", "Genotype"), ("A", "Treatment"), ("L", "Immune"), ("Y", "Burden"))
                apply_command!(acyclic_hp, AddNode(NodeID(id), lbl))
            end
            apply_command!(acyclic_hp, AddEdge(NodeID("G"), NodeID("L"); lag = 0))
            apply_command!(acyclic_hp, AddEdge(NodeID("A"), NodeID("L"); lag = 0))
            apply_command!(acyclic_hp, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
            apply_command!(acyclic_hp, AddEdge(NodeID("L"), NodeID("Y"); lag = 0))
            apply_command!(acyclic_hp, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

            apply_command!(acyclic_hp, SetNodeMetadata(NodeID("Y"), Dict(:temporal_support => FromOnsetSupport(2))))
            @test_throws ArgumentError unroll_state(acyclic_hp, 1)
            @test workbench_temporal_payload(acyclic_hp, 1).error !== nothing
            res_y2 = unroll_state(acyclic_hp, 3)
            @test count(n -> n.variable == "Y", res_y2.nodes) == 1
            @test res_y2.longitudinal !== nothing
            @test occursin("FromOnsetSupport(2)", to_temporal_julia_code(acyclic_hp, 3))
            @test workbench_temporal_payload(acyclic_hp, 3).error === nothing

            apply_command!(acyclic_hp, SetNodeMetadata(NodeID("Y"), Dict(:temporal_support => GlobalSupport())))
            res_yg = unroll_state(acyclic_hp, 3)
            @test count(n -> n.variable == "Y", res_yg.nodes) == 1
            @test occursin("GlobalSupport()", to_temporal_julia_code(acyclic_hp, 3))
            @test workbench_temporal_payload(acyclic_hp, 3).error === nothing
        end

        @testset "5. String-valued JSON metadata via DAGMakieBonitoExt.studio_request" begin
            ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)
            s = DAGState(; graph_kind = :digraph)
            apply_command!(s, AddNode(NodeID("A"), "Exposure"))
            apply_command!(s, AddNode(NodeID("Y"), "Outcome"))
            apply_command!(s, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
            apply_command!(s, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

            studio = ext.StudioSession(s)
            req = Bonito.JSON.json(Dict(
                "version" => 1,
                "request" => 1,
                "revision" => studio.state.revision,
                "op" => "set_node_metadata",
                "id" => "Y",
                "metadata" => Dict(
                    "temporal_support" => "from_onset",
                    "onset_time" => "2",
                    "value_representation" => "interval_summary",
                    "referent_id" => "host",
                ),
            ))
            resp = ext.studio_request(studio, req)
            @test !haskey(resp, :error)

            res = unroll_state(studio.state, 3)
            y_nodes = filter(n -> n.variable == "Y", res.nodes)
            @test length(y_nodes) == 1
            @test only(y_nodes).x == 2.0
            @test only(y_nodes).glyph == "rounded_rect"
            @test only(y_nodes).value_representation == "interval_summary"
            @test only(y_nodes).is_single_node

            code = to_temporal_julia_code(studio.state, 3)
            @test occursin("FromOnsetSupport(2)", code)
            @test occursin("value_representation = :interval_summary", code)
            @test occursin("ReferentSpec(:host)", code)
            eval_generated_code(code)

            p = workbench_temporal_payload(studio.state, 3)
            @test p.error === nothing
            @test length(p.nodes) == 5
        end

        @testset "6. All 6 value_representation values" begin
            for vrep in (:unspecified, :state, :event, :attribute, :trajectory, :interval_summary)
                s = DAGState(; graph_kind = :digraph)
                apply_command!(s, AddNode(NodeID("X"), "X"; metadata = Dict(:value_representation => vrep)))
                res = unroll_state(s, 1)
                expected_glyph = vrep === :interval_summary ? "rounded_rect" : "circle"
                @test all(n -> n.glyph == expected_glyph, res.nodes)
                @test all(n -> n.value_representation == string(vrep), res.nodes)

                code = to_temporal_julia_code(s, 1)
                @test Meta.parseall(code) isa Expr
                if vrep !== :unspecified
                    @test occursin("value_representation = :$vrep", code)
                end

                p = workbench_temporal_payload(s, 1)
                @test p.error === nothing
                @test all(n -> n.glyph == expected_glyph, p.nodes)
            end
        end

        @testset "7. Valid and invalid horizons" begin
            s = DAGState(; graph_kind = :digraph)
            apply_command!(s, AddNode(NodeID("A"), "A"))
            apply_command!(s, AddNode(NodeID("Y"), "Y"))
            apply_command!(s, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
            apply_command!(s, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

            for T in (0, 1, 10)
                res = unroll_state(s, T)
                @test length(res.nodes) == 2 * (T + 1)
                @test Meta.parseall(to_temporal_julia_code(s, T)) isa Expr
                p = workbench_temporal_payload(s, T)
                @test p.error === nothing
                @test p.horizon == T
            end

            for T in (-1, 25)
                @test_throws ArgumentError unroll_state(s, T)
                @test_throws ArgumentError to_temporal_julia_code(s, T)
                p = workbench_temporal_payload(s, T)
                @test p.error !== nothing
                @test isempty(p.nodes)
            end
        end

        @testset "8. Bidirected edge produces diagnostic warning without crashing" begin
            s = DAGState(; graph_kind = :digraph)
            apply_command!(s, AddNode(NodeID("A"), "A"))
            apply_command!(s, AddNode(NodeID("Y"), "Y"))
            apply_command!(s, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
            apply_command!(s, AddEdge(NodeID("A"), NodeID("Y"); edge_type = Bidirected))
            apply_command!(s, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

            res = unroll_state(s, 2)
            @test any(contains("Bidirected edges are omitted"), res.diagnostics)
            code = to_temporal_julia_code(s, 2)
            @test Meta.parseall(code) isa Expr
            eval_generated_code(code)
            p = workbench_temporal_payload(s, 2)
            @test p.error === nothing
            @test any(contains("Bidirected edges are omitted"), p.diagnostics)
        end

        @testset "9. 0-lag cycle returns clean payload.error" begin
            s = DAGState(; graph_kind = :digraph)
            apply_command!(s, AddNode(NodeID("A"), "A"))
            apply_command!(s, AddNode(NodeID("L"), "L"))
            apply_command!(s, AddEdge(NodeID("A"), NodeID("L"); lag = 0))
            apply_command!(s, AddEdge(NodeID("L"), NodeID("A"); lag = 0))

            @test_throws ArgumentError unroll_state(s, 2)
            @test Meta.parseall(to_temporal_julia_code(s, 2)) isa Expr
            p = workbench_temporal_payload(s, 2)
            @test p.error !== nothing
            @test occursin("acyclic", p.error)
        end

        @testset "10. Invalid metadata returns clean payload.error" begin
            bad_metas = [
                Dict{Symbol, Any}(:temporal_support => :bogus),
                Dict{Symbol, Any}(:temporal_support => missing),
                Dict{Symbol, Any}(:temporal_support => 123),
                Dict{Symbol, Any}(:temporal_support => :from_onset, :onset_time => "abc"),
                Dict{Symbol, Any}(:temporal_support => :from_onset, :onset_time => ""),
                Dict{Symbol, Any}(:temporal_support => :from_onset, :onset_time => 1.5),
                Dict{Symbol, Any}(:temporal_support => :from_onset, :onset_time => true),
                Dict{Symbol, Any}(:temporal_support => :from_onset, :onset_time => -1),
                Dict{Symbol, Any}(:temporal_support => :from_onset, :onset_time => nothing),
                Dict{Symbol, Any}(:temporal_support => :from_onset, :onset_time => missing),
                Dict{Symbol, Any}(:temporal_support => :from_onset, :onset_time => BigInt(10)^30),
                Dict{Symbol, Any}(:value_representation => :bogus),
                Dict{Symbol, Any}(:value_representation => 123),
                Dict{Symbol, Any}(:referent_id => 123),
                Dict{Symbol, Any}(:referent_id => missing),
            ]
            for meta in bad_metas
                s = DAGState(; graph_kind = :digraph)
                apply_command!(s, AddNode(NodeID("A"), "A"; metadata = meta))
                @test_throws ArgumentError unroll_state(s, 2)
                @test_throws ArgumentError to_temporal_julia_code(s, 2)
                p = workbench_temporal_payload(s, 2)
                @test p.error !== nothing
                @test !isempty(p.error)
                @test !isempty(Bonito.JSON.json(p))
            end
        end
    end

    @testset "Executable dynamics & shared-U counterfactuals" begin
        function make_hp_sim_state(; g_global::Bool = true)
            s = DAGState(; graph_kind = :digraph)
            g_meta = g_global ? Dict(:temporal_support => :global, :value_representation => :attribute) :
                Dict{Symbol, Any}()
            apply_command!(s, AddNode(NodeID("G"), "Genotype"; metadata = g_meta))
            apply_command!(s, AddNode(NodeID("A"), "Treatment"))
            apply_command!(s, AddNode(NodeID("L"), "Immune"))
            apply_command!(s, AddNode(NodeID("Y"), "Burden"))
            apply_command!(s, AddEdge(NodeID("G"), NodeID("L"); lag = 0))
            apply_command!(s, AddEdge(NodeID("A"), NodeID("L"); lag = 0))
            apply_command!(s, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
            apply_command!(s, AddEdge(NodeID("L"), NodeID("Y"); lag = 0))
            apply_command!(s, AddEdge(NodeID("Y"), NodeID("L"); lag = 1))
            apply_command!(s, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))
            return s
        end

        series_by_var(sim) = Dict(s.variable => s for s in sim.series)

        @testset "1. Exact determinism" begin
            hp = make_hp_sim_state()
            iv = ExecutableIntervention(:do, :A, 1, 2.0)
            sim1 = simulate_workbench(hp, 3; intervention = iv, n_draws = 120, seed = 123, unit_idx = 7)
            sim2 = simulate_workbench(hp, 3; intervention = iv, n_draws = 120, seed = 123, unit_idx = 7)
            sim3 = simulate_workbench(hp, 3; intervention = iv, n_draws = 120, seed = 124, unit_idx = 7)

            @test sim1.ate_at_T === sim2.ate_at_T
            @test sim1.unit_effect_at_T === sim2.unit_effect_at_T
            @test length(sim1.series) == length(sim2.series)
            for (s1, s2) in zip(sim1.series, sim2.series)
                @test s1 == s2
            end
            @test sim1.ate_at_T != sim3.ate_at_T
        end

        @testset "2. Strict non-descendant invariance" begin
            for g_global in (true, false)
                hp = make_hp_sim_state(; g_global)
                sim = simulate_workbench(
                    hp, 3;
                    intervention = ExecutableIntervention(:do, :A, 1, 2.0),
                    n_draws = 150,
                    seed = 42,
                    unit_idx = 5,
                )
                sv = series_by_var(sim)

                sG = sv["G"]
                @test sG.invariant == true
                @test sG.max_abs_diff == 0.0
                @test sG.unit_cf == sG.unit_obs
                @test sG.cf_mean == sG.obs_mean

                for v in ("A", "L", "Y")
                    s = sv[v]
                    @test s.times == [0, 1, 2, 3]
                    @test s.unit_cf[1] == s.unit_obs[1]
                    @test s.cf_mean[1] == s.obs_mean[1]
                    @test all(s.unit_cf[2:end] .!= s.unit_obs[2:end])
                    @test !s.invariant
                    @test s.max_abs_diff > 0.0
                end
            end
        end

        @testset "3. Hard do vs LMTP shift vs :none" begin
            hp = make_hp_sim_state()

            sim_none = simulate_workbench(
                hp, 3;
                intervention = ExecutableIntervention(:none, :A, 0, 1.5),
                n_draws = 100,
                seed = 77,
            )
            @test sim_none.ate_at_T == 0.0
            @test sim_none.unit_effect_at_T == 0.0
            @test all(s -> s.invariant && s.max_abs_diff == 0.0 &&
                s.cf_mean == s.obs_mean && s.unit_cf == s.unit_obs, sim_none.series)

            sim_do = simulate_workbench(
                hp, 3;
                intervention = ExecutableIntervention(:do, :A, 1, 2.0),
                n_draws = 100,
                seed = 77,
            )
            sA_do = series_by_var(sim_do)["A"]
            @test sA_do.cf_mean[1] == sA_do.obs_mean[1]
            @test all(x -> x == 2.0, sA_do.cf_mean[2:end])
            @test all(x -> x == 2.0, sA_do.unit_cf[2:end])
            @test sim_do.ate_at_T > 0.0

            delta = 1.25
            sim_shift = simulate_workbench(
                hp, 3;
                intervention = ExecutableIntervention(:shift, :A, 1, delta),
                n_draws = 100,
                seed = 77,
            )
            sA_shift = series_by_var(sim_shift)["A"]
            @test sA_shift.cf_mean[1] == sA_shift.obs_mean[1]
            @test sA_shift.unit_cf[1] == sA_shift.unit_obs[1]
            @test isapprox(sA_shift.cf_mean[2:end] .- sA_shift.obs_mean[2:end], fill(delta, 3); atol = 1e-12)
            @test isapprox(sA_shift.unit_cf[2:end] .- sA_shift.unit_obs[2:end], fill(delta, 3); atol = 1e-12)
            @test sim_shift.ate_at_T > 0.0
        end

        @testset "4. Links (:linear, :tanh, :softplus) and noise_sd == 0.0 closed-form" begin
            s = DAGState(; graph_kind = :digraph)
            apply_command!(s, AddNode(NodeID("A"), "Treatment"; metadata = Dict(
                :mechanism => NodeMechanism(; intercept = 0.5, noise_sd = 0.0, link = :linear),
            )))
            apply_command!(s, AddNode(NodeID("L"), "Immune"; metadata = Dict(
                :mechanism => NodeMechanism(; intercept = -0.2, weights = Dict(:A => 1.5), noise_sd = 0.0, link = :tanh),
            )))
            apply_command!(s, AddNode(NodeID("Y"), "Burden"; metadata = Dict(
                :mechanism => Dict(
                    "intercept" => 0.1,
                    "weights" => Dict("A" => 0.4, "L" => 0.8),
                    "noise_sd" => 0.0,
                    "link" => "softplus",
                ),
            )))
            apply_command!(s, AddEdge(NodeID("A"), NodeID("L"); lag = 0))
            apply_command!(s, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
            apply_command!(s, AddEdge(NodeID("L"), NodeID("Y"); lag = 0))
            apply_command!(s, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

            sim = simulate_workbench(
                s, 2;
                intervention = ExecutableIntervention(:do, :A, 1, 2.0),
                n_draws = 25,
                seed = 11,
                unit_idx = 3,
            )
            sv = series_by_var(sim)

            a_obs = 0.5
            l_obs = tanh(-0.2 + 1.5 * a_obs)
            y_obs = log1p(exp(0.1 + 0.4 * a_obs + 0.8 * l_obs))

            a_cf = 2.0
            l_cf = tanh(-0.2 + 1.5 * a_cf)
            y_cf = log1p(exp(0.1 + 0.4 * a_cf + 0.8 * l_cf))

            @test sv["A"].obs_mean ≈ [a_obs, a_obs, a_obs]
            @test sv["A"].cf_mean ≈ [a_obs, a_cf, a_cf]
            @test sv["L"].obs_mean ≈ [l_obs, l_obs, l_obs]
            @test sv["L"].cf_mean ≈ [l_obs, l_cf, l_cf]
            @test sv["Y"].obs_mean ≈ [y_obs, y_obs, y_obs]
            @test sv["Y"].cf_mean ≈ [y_obs, y_cf, y_cf]
            @test sim.ate_at_T ≈ y_cf - y_obs
            @test sim.unit_effect_at_T ≈ y_cf - y_obs

            # Stochastic bounds for :tanh in (-1, 1) and :softplus strictly > 0
            s_stoch = DAGState(; graph_kind = :digraph)
            apply_command!(s_stoch, AddNode(NodeID("A"), "A"; metadata = Dict(
                :mechanism => NodeMechanism(; intercept = 0.0, noise_sd = 0.5, link = :linear),
            )))
            apply_command!(s_stoch, AddNode(NodeID("T"), "T"; metadata = Dict(
                :mechanism => NodeMechanism(; intercept = 0.0, weights = Dict(:A => 0.4), noise_sd = 0.4, link = :tanh),
            )))
            apply_command!(s_stoch, AddNode(NodeID("P"), "P"; metadata = Dict(
                :mechanism => NodeMechanism(; intercept = -0.3, weights = Dict(:T => 0.7), noise_sd = 0.5, link = :softplus),
            )))
            apply_command!(s_stoch, AddEdge(NodeID("A"), NodeID("T"); lag = 0))
            apply_command!(s_stoch, AddEdge(NodeID("T"), NodeID("P"); lag = 0))
            apply_command!(s_stoch, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("P")])))

            sim_stoch = simulate_workbench(
                s_stoch, 2;
                intervention = ExecutableIntervention(:shift, :A, 0, 0.5),
                n_draws = 200,
                seed = 99,
            )
            sv_stoch = series_by_var(sim_stoch)
            sT = sv_stoch["T"]
            for vals in (sT.obs_mean, sT.obs_q10, sT.obs_q90, sT.cf_mean, sT.cf_q10, sT.cf_q90, sT.unit_obs, sT.unit_cf)
                @test all(x -> -1.0 < x < 1.0, vals)
            end
            sP = sv_stoch["P"]
            for vals in (sP.obs_mean, sP.obs_q10, sP.obs_q90, sP.cf_mean, sP.cf_q10, sP.cf_q90, sP.unit_obs, sP.unit_cf)
                @test all(x -> x > 0.0, vals)
            end
        end

        @testset "5. Error handling" begin
            @test_throws ArgumentError NodeMechanism(; intercept = true)
            @test_throws ArgumentError NodeMechanism(; noise_sd = false)
            @test_throws ArgumentError NodeMechanism(; weights = Dict(:A => true))
            @test_throws ArgumentError NodeMechanism(; noise_sd = -0.1)
            @test_throws ArgumentError NodeMechanism(; link = :relu)

            @test_throws ArgumentError ExecutableIntervention(:bogus, :A, 0, 1.0)
            @test_throws ArgumentError ExecutableIntervention(:do, :A, -1, 1.0)
            @test_throws ArgumentError ExecutableIntervention(:do, :A, true, 1.0)
            @test_throws ArgumentError ExecutableIntervention(:do, :A, 0, true)

            hp = make_hp_sim_state()
            @test_throws ArgumentError simulate_workbench(hp, 2; n_draws = 0)
            @test_throws ArgumentError simulate_workbench(hp, 2; n_draws = 5001)
            @test_throws ArgumentError simulate_workbench(hp, 2; n_draws = 10, unit_idx = 0)
            @test_throws ArgumentError simulate_workbench(hp, 2; n_draws = 10, unit_idx = 11)

            bad_configs = [
                Dict{String, Any}("n_draws" => 0),
                Dict{String, Any}("n_draws" => 5001),
                Dict{String, Any}("n_draws" => true),
                Dict{String, Any}("n_draws" => 1.5),
                Dict{String, Any}("n_draws" => 10, "unit_idx" => 0),
                Dict{String, Any}("n_draws" => 10, "unit_idx" => 11),
                Dict{String, Any}("unit_idx" => false),
                Dict{String, Any}("onset_time" => -1),
                Dict{String, Any}("onset_time" => true),
                Dict{String, Any}("value" => true),
                Dict{String, Any}("kind" => "bogus"),
            ]
            for cfg in bad_configs
                p = workbench_simulation_payload(hp, 2, cfg)
                @test p.error !== nothing
                @test !isempty(p.error)
                @test isempty(p.series)
                @test !isempty(Bonito.JSON.json(p))
            end

            bad_mech_dicts = [
                Dict(:intercept => true),
                Dict(:noise_sd => true),
                Dict(:weights => Dict(:A => true)),
                Dict(:noise_sd => -0.5),
                Dict(:link => :unknown),
            ]
            for bm in bad_mech_dicts
                s_bad = DAGState(; graph_kind = :digraph)
                apply_command!(s_bad, AddNode(NodeID("A"), "A"; metadata = Dict(:mechanism => bm)))
                @test_throws ArgumentError simulate_workbench(s_bad, 1)
                p = workbench_simulation_payload(s_bad, 1, Dict{String, Any}())
                @test p.error !== nothing
                @test !isempty(p.error)
                @test !isempty(Bonito.JSON.json(p))
            end
        end

        @testset "6. Bonito simulation_panel(2) lifecycle" begin
            @test_throws ArgumentError simulation_panel(-1)
            @test_throws ArgumentError simulation_panel(21)

            hp = make_hp_sim_state()
            ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)
            session = Bonito.Session(Bonito.NoConnection(); asset_server = Bonito.NoServer())
            commands, responses, studio = ext.studio_observables(session, hp)
            panel_fn = simulation_panel(2)
            dom = panel_fn(session, studio, commands, responses)
            @test dom !== nothing
            @test !isempty(Bonito.Observables.listeners(responses))
            close(session)
            @test isempty(Bonito.Observables.listeners(commands))
            @test isempty(Bonito.Observables.listeners(responses))
        end
    end

    @testset "Phase 3: Data falsification & certified LMTP estimation" begin
        function make_phase3_dag(; include_zy::Bool = true)
            s = DAGState(; graph_kind = :dag)
            for (id, lbl) in (("I", "I"), ("Z", "Z"), ("X", "X"), ("Y", "Y"))
                apply_command!(s, AddNode(NodeID(id), lbl))
            end
            apply_command!(s, AddEdge(NodeID("I"), NodeID("X")))
            apply_command!(s, AddEdge(NodeID("Z"), NodeID("X")))
            include_zy && apply_command!(s, AddEdge(NodeID("Z"), NodeID("Y")))
            apply_command!(s, AddEdge(NodeID("X"), NodeID("Y")))
            apply_command!(s, SetQuery(DAGQuery(exposure = [NodeID("X")], outcome = [NodeID("Y")])))
            return s
        end

        true_dag = make_phase3_dag(; include_zy = true)
        bad_dag = make_phase3_dag(; include_zy = false)

        rng = MersenneTwister(123)
        n = 400
        I_vec = randn(rng, n)
        Z_vec = randn(rng, n)
        X_vec = 0.7 .* I_vec .+ 0.8 .* Z_vec .+ 0.6 .* randn(rng, n)
        Y_vec = 1.5 .* X_vec .+ 0.8 .* Z_vec .+ 0.5 .* randn(rng, n)
        df = DataFrame(I = I_vec, Z = Z_vec, X = X_vec, Y = Y_vec)

        @testset "1. Strict Missing & Bool refusal" begin
            df_miss = DataFrame(
                I = [0.1, -0.2, 0.3, -0.4],
                Z = [0.5, missing, -0.3, 0.2],
                X = [1.0, 2.0, 3.0, 4.0],
                Y = [2.0, 4.0, 6.0, 8.0],
            )
            err_miss = try
                bind_data_columns(true_dag, df_miss)
                nothing
            catch e
                e
            end
            @test err_miss isa ArgumentError
            @test occursin("Missing", err_miss.msg)
            @test_throws ArgumentError test_implications(true_dag, df_miss)
            @test_throws ArgumentError estimate_from_workbench(true_dag, df_miss)

            p_miss = workbench_data_payload(true_dag, df_miss)
            @test p_miss.has_data
            @test p_miss.falsification === nothing
            @test p_miss.estimation === nothing
            @test p_miss.error !== nothing
            @test occursin("Missing", p_miss.error)
            @test !isempty(Bonito.JSON.json(p_miss))

            df_bool = DataFrame(
                I = [0.1, -0.2, 0.3, -0.4],
                Z = [true, false, true, false],
                X = [1.0, 2.0, 3.0, 4.0],
                Y = [2.0, 4.0, 6.0, 8.0],
            )
            err_bool = try
                bind_data_columns(true_dag, df_bool)
                nothing
            catch e
                e
            end
            @test err_bool isa ArgumentError
            @test occursin("Bool", err_bool.msg)
            @test_throws ArgumentError test_implications(true_dag, df_bool)
            @test_throws ArgumentError estimate_from_workbench(true_dag, df_bool)

            p_bool = workbench_data_payload(true_dag, df_bool)
            @test p_bool.error !== nothing
            @test occursin("Bool", p_bool.error)
            @test !isempty(Bonito.JSON.json(p_bool))
        end

        @testset "2. Implied independences & synthetic falsification" begin
            imps_true = implied_independences(true_dag)
            @test length(imps_true) == 2
            @test any(imp -> Set([imp.x, imp.y]) == Set([NodeID("I"), NodeID("Z")]) && isempty(imp.conditioning), imps_true)
            @test any(imp -> Set([imp.x, imp.y]) == Set([NodeID("I"), NodeID("Y")]) &&
                Set(imp.conditioning) == Set([NodeID("X"), NodeID("Z")]), imps_true)

            fals_true = test_implications(true_dag, df)
            @test fals_true.n == n
            @test fals_true.n_tested == 2
            @test fals_true.n_violated == 0
            @test !fals_true.falsified
            @test isempty(fals_true.skipped)
            @test all(t -> !t.violated && t.q_value >= 0.05, fals_true.tests)

            imps_bad = implied_independences(bad_dag)
            @test any(imp -> Set([imp.x, imp.y]) == Set([NodeID("Z"), NodeID("Y")]) &&
                imp.conditioning == [NodeID("X")] && imp.statement == "Z ⊥ Y | {X}", imps_bad)

            fals_bad = test_implications(bad_dag, df)
            @test fals_bad.falsified
            @test fals_bad.n_violated >= 1
            @test any(t -> t.statement == "Z ⊥ Y | {X}" && t.violated, fals_bad.tests)
        end

        @testset "3. Certificate gate" begin
            bow = DAGState(; graph_kind = :dag)
            apply_command!(bow, AddNode(NodeID("X"), "X"))
            apply_command!(bow, AddNode(NodeID("Y"), "Y"))
            apply_command!(bow, AddEdge(NodeID("X"), NodeID("Y")))
            apply_command!(bow, AddEdge(NodeID("X"), NodeID("Y"); edge_type = Bidirected))
            apply_command!(bow, SetQuery(DAGQuery(exposure = [NodeID("X")], outcome = [NodeID("Y")])))

            res_bow = estimate_from_workbench(bow, select(df, :X, :Y))
            @test res_bow.status === :blocked
            @test res_bow.strategy === :bow_hedge
            @test res_bow.estimate === nothing
            @test res_bow.se === nothing
            @test res_bow.code == ""

            res_unz = estimate_from_workbench(true_dag, select(df, :I, :X, :Y))
            @test res_unz.status === :blocked
            @test "Z" in res_unz.missing_nodes
            @test res_unz.estimate === nothing
            @test res_unz.code == ""
        end

        @testset "4. Certified CausalTargeted.jl LMTP recovery" begin
            res = estimate_from_workbench(true_dag, df; shift_delta = 0.5)
            @test res.status === :estimated
            @test res.strategy === :backdoor
            @test res.certificate !== nothing
            @test res.adjustment_cols == [:Z]
            @test isapprox(res.estimate, 0.75; atol = 0.15)
            @test isfinite(res.se) && res.se > 0.0
            @test isfinite(res.ci_low) && isfinite(res.ci_high)
            @test res.ci_low < res.estimate < res.ci_high
            @test isfinite(res.relative_ess) && 0.0 < res.relative_ess <= 1.0
            @test Meta.parseall(res.code) isa Expr
            @test occursin("run_lmtp_grid", res.code)
            @test occursin("feasible_additive_shift_policy", res.code)

            mod = Module()
            Core.eval(mod, :(df = $df))
            Core.eval(mod, Meta.parseall(res.code))
            @test isapprox(only(mod.result.est), res.estimate; atol = 1e-10)
            @test isapprox(only(mod.result.se), res.se; atol = 1e-10)

            direct_code = to_estimation_julia_code(:X, :Y, [:Z], 0.5)
            @test Meta.parseall(direct_code) isa Expr
            @test occursin("extrema(df[!, :X])", direct_code)
        end

        @testset "5. workbench_data_payload + data_panel Bonito session disposal" begin
            p_empty = workbench_data_payload(true_dag, nothing)
            @test !p_empty.has_data
            @test p_empty.falsification === nothing
            @test p_empty.estimation === nothing
            @test p_empty.error === nothing
            @test !isempty(Bonito.JSON.json(p_empty))

            p_ok = workbench_data_payload(true_dag, df; shift_delta = 0.5, alpha = 0.05)
            @test p_ok.has_data
            @test p_ok.error === nothing
            @test !p_ok.falsification.falsified
            @test p_ok.estimation.status == "estimated"
            @test p_ok.estimation.adjustment_cols == ["Z"]
            @test isapprox(p_ok.estimation.estimate, 0.75; atol = 0.15)
            @test !isempty(Bonito.JSON.json(p_ok))

            ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)
            session = Bonito.Session(Bonito.NoConnection(); asset_server = Bonito.NoServer())
            commands, responses, studio = ext.studio_observables(session, true_dag)
            panel_fn = data_panel(df)
            dom = panel_fn(session, studio, commands, responses)
            @test dom !== nothing
            @test !isempty(Bonito.Observables.listeners(responses))
            close(session)
            @test isempty(Bonito.Observables.listeners(commands))
            @test isempty(Bonito.Observables.listeners(responses))
        end
    end

    @testset "Phase 4: Zero-server Quarto widgets & MCP command bus" begin
        @testset "1. Zero-server Quarto widget (export_quarto_widget & write_quarto_widget)" begin
            hp = DAGState(; graph_kind = :digraph)
            apply_command!(hp, AddNode(NodeID("G"), "Genotype";
                metadata = Dict(:temporal_support => :global, :value_representation => :attribute)))
            apply_command!(hp, AddNode(NodeID("A"), "Treatment";
                metadata = Dict(:temporal_support => :pointwise, :value_representation => :event)))
            apply_command!(hp, AddNode(NodeID("L"), "Immune";
                metadata = Dict(:temporal_support => :pointwise, :value_representation => :state)))
            apply_command!(hp, AddNode(NodeID("Y"), "Burden";
                metadata = Dict(:temporal_support => :pointwise, :value_representation => :interval_summary)))
            apply_command!(hp, AddEdge(NodeID("G"), NodeID("L"); lag = 0))
            apply_command!(hp, AddEdge(NodeID("A"), NodeID("L"); lag = 0))
            apply_command!(hp, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
            apply_command!(hp, AddEdge(NodeID("L"), NodeID("Y"); lag = 0))
            apply_command!(hp, AddEdge(NodeID("Y"), NodeID("L"); lag = 1))
            apply_command!(hp, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

            html = export_quarto_widget(
                hp;
                horizons = 0:3,
                deltas = [-1.0, 0.0, 1.0],
                intervention_kind = :shift,
                n_draws = 60,
                seed = 42,
                title = "Host–Parasite Feedback",
            )
            @test occursin("<div id=\"cw-q-", html)
            @test occursin("<svg", html)
            @test occursin("<script>", html)
            @test occursin("data-role=\"h-slider\"", html)
            @test occursin("data-role=\"d-slider\"", html)
            @test occursin("\"unrollings\"", html)
            @test occursin("\"simulations\"", html)
            @test occursin("\"horizons\":[0,1,2,3]", html)
            @test occursin("\"deltas\":[-1.0,0.0,1.0]", html)

            # Extract JSON payload and verify no unescaped </script>
            m_data = match(r"const data = (\{.*?\});\n"s, html)
            @test m_data !== nothing
            json_payload = m_data.captures[1]
            @test !occursin("</script>", lowercase(json_payload))
            parsed_data = Bonito.JSON.parse(json_payload)
            @test parsed_data["horizons"] == [0, 1, 2, 3]
            @test parsed_data["deltas"] == [-1.0, 0.0, 1.0]
            @test Set(keys(parsed_data["unrollings"])) == Set(["0", "1", "2", "3"])
            @test Set(keys(parsed_data["simulations"])) == Set(["1", "2", "3"])

            # Escaping </script> inside user-supplied title/labels
            hp_tricky = DAGState(; graph_kind = :digraph)
            apply_command!(hp_tricky, AddNode(NodeID("A"), "</script><script>alert(1)"))
            apply_command!(hp_tricky, AddNode(NodeID("Y"), "Y"))
            apply_command!(hp_tricky, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
            apply_command!(hp_tricky, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))
            html_tricky = export_quarto_widget(hp_tricky; horizons = 0:1, deltas = [0.0], title = "Bad </script> Title")
            m_tricky = match(r"const data = (\{.*?\});\n"s, html_tricky)
            @test m_tricky !== nothing
            @test !occursin("</script>", lowercase(m_tricky.captures[1]))
            @test !isempty(Bonito.JSON.parse(m_tricky.captures[1]))

            # Distinct DOM IDs for different titles (safe for multiple widgets per page)
            html2 = export_quarto_widget(
                hp;
                horizons = 0:3,
                deltas = [-1.0, 0.0, 1.0],
                intervention_kind = :shift,
                n_draws = 60,
                seed = 42,
                title = "Second Widget",
            )
            id1 = only(match(r"<div id=\"(cw-q-[0-9a-f]+)\"", html).captures)
            id2 = only(match(r"<div id=\"(cw-q-[0-9a-f]+)\"", html2).captures)
            @test id1 != id2

            # Inline <script> parses cleanly with node --check, and write_quarto_widget writes cleanly
            m_script = match(r"<script>\n(.*?)\n</script>"s, html)
            @test m_script !== nothing
            js_code = m_script.captures[1]
            if Sys.which("node") !== nothing
                mktemp() do js_path, js_io
                    write(js_io, js_code)
                    close(js_io)
                    @test success(`node --check $js_path`)
                end
            end

            mktemp() do html_path, html_io
                close(html_io)
                ret = write_quarto_widget(html_path, hp; horizons = 0:2, deltas = [0.0, 0.5], n_draws = 40)
                @test ret == html_path
                written = read(html_path, String)
                @test occursin("<div id=\"cw-q-", written)
                @test occursin("<script>", written)
            end

            # Invalid horizons / deltas / intervention_kind throw ArgumentError
            @test_throws ArgumentError export_quarto_widget(hp; horizons = Int[])
            @test_throws ArgumentError export_quarto_widget(hp; horizons = -1:2)
            @test_throws ArgumentError export_quarto_widget(hp; horizons = 0:21)
            @test_throws ArgumentError export_quarto_widget(hp; deltas = Float64[])
            @test_throws ArgumentError export_quarto_widget(hp; deltas = [NaN])
            @test_throws ArgumentError export_quarto_widget(hp; deltas = [Inf])
            @test_throws ArgumentError export_quarto_widget(hp; intervention_kind = :bogus)
        end

        @testset "2. Local JSON-RPC 2.0 / MCP command bus" begin
            rng = MersenneTwister(321)
            n = 350
            I_vec = randn(rng, n)
            Z_vec = randn(rng, n)
            X_vec = 0.7 .* I_vec .+ 0.8 .* Z_vec .+ 0.6 .* randn(rng, n)
            Y_vec = 1.4 .* X_vec .+ 0.8 .* Z_vec .+ 0.5 .* randn(rng, n)
            df = DataFrame(I = I_vec, Z = Z_vec, X = X_vec, Y = Y_vec)

            session = WorkbenchAgentSession(DAGState(; graph_kind = :dag); data = df)
            call_rpc(method, params = Dict{String, Any}(), id = 1) = Bonito.JSON.parse(
                handle_jsonrpc(session, Bonito.JSON.json((; jsonrpc = "2.0", id, method, params))),
            )
            call_tool(name, arguments = Dict{String, Any}(), id = 1) =
                call_rpc("tools/call", Dict("name" => name, "arguments" => arguments), id)

            # initialize
            init_resp = call_rpc("initialize", Dict{String, Any}(), 1)
            @test init_resp["jsonrpc"] == "2.0"
            @test init_resp["id"] == 1
            @test haskey(init_resp["result"], "protocolVersion")
            @test !isempty(init_resp["result"]["protocolVersion"])
            @test init_resp["result"]["serverInfo"]["name"] == "CausalWorkbench.jl"

            # tools/list
            list_resp = call_rpc("tools/list", Dict{String, Any}(), 2)
            tools = list_resp["result"]["tools"]
            schemas = mcp_tool_schemas()
            @test length(tools) == 20
            @test length(schemas) == 20
            for t in tools
                @test haskey(t, "name") && !isempty(t["name"])
                @test haskey(t, "description") && !isempty(t["description"])
                @test haskey(t, "inputSchema") && t["inputSchema"] isa AbstractDict
            end

            # Multi-step tools/call workflow: add_node x4 -> add_edge x4 -> set_query
            for (k, (id_str, pos)) in enumerate([
                ("I", [0.0, 1.0]), ("Z", [1.0, 2.0]), ("X", [1.0, 0.0]), ("Y", [3.0, 0.0]),
            ])
                r = call_tool("add_node", Dict("id" => id_str, "label" => id_str, "position" => pos), 10 + k)
                @test !haskey(r, "error")
                @test length(r["result"]["structuredContent"]["state"]["nodes"]) == k
            end

            for (k, (src, dst)) in enumerate([("Z", "X"), ("X", "Y"), ("Z", "Y"), ("I", "X")])
                r = call_tool("add_edge", Dict("src" => src, "dst" => dst), 20 + k)
                @test !haskey(r, "error")
                @test length(r["result"]["structuredContent"]["state"]["edges"]) == k
            end

            q_resp = call_tool("set_query", Dict("exposure" => ["X"], "outcome" => ["Y"]), 30)
            @test !haskey(q_resp, "error")
            @test q_resp["result"]["structuredContent"]["state"]["query"]["exposure"] == ["X"]
            @test q_resp["result"]["structuredContent"]["state"]["query"]["outcome"] == ["Y"]

            # evaluate_query
            eval_resp = call_tool("evaluate_query", Dict{String, Any}(), 31)
            @test !haskey(eval_resp, "error")
            eval_sc = eval_resp["result"]["structuredContent"]
            @test eval_sc["status"] == "identified"
            @test eval_sc["adjustment_sets"] == [["Z"]]

            # test_implications
            imp_resp = call_tool("test_implications", Dict("alpha" => 0.05), 32)
            @test !haskey(imp_resp, "error")
            imp_sc = imp_resp["result"]["structuredContent"]
            @test imp_sc["falsified"] == false
            @test imp_sc["n_tested"] == 2

            # estimate
            est_resp = call_tool("estimate", Dict("shift_delta" => 0.5), 33)
            @test !haskey(est_resp, "error")
            est_sc = est_resp["result"]["structuredContent"]
            @test est_sc["status"] == "estimated"
            @test est_sc["adjustment_cols"] == ["Z"]
            @test isapprox(est_sc["estimate"], 0.70; atol = 0.20)

            # Cycle-creating add_edge (Y -> X) returns JSON-RPC error -32602 and leaves state unchanged
            pre_rev = session.state.revision
            pre_sem_rev = session.state.semantic_revision
            pre_edges = length(session.state.semantics.edges)
            cyc_resp = call_tool("add_edge", Dict("src" => "Y", "dst" => "X"), 34)
            @test haskey(cyc_resp, "error")
            @test cyc_resp["error"]["code"] == -32602
            @test session.state.revision == pre_rev
            @test session.state.semantic_revision == pre_sem_rev
            @test length(session.state.semantics.edges) == pre_edges

            # undo / redo round-trip (reverts set_query, then restores it)
            undo_resp = call_tool("undo", Dict{String, Any}(), 35)
            @test !haskey(undo_resp, "error")
            undo_state = undo_resp["result"]["structuredContent"]["state"]
            @test isempty(undo_state["query"]["exposure"])
            @test isempty(undo_state["query"]["outcome"])
            @test undo_state["can_redo"] == true

            redo_resp = call_tool("redo", Dict{String, Any}(), 36)
            @test !haskey(redo_resp, "error")
            redo_state = redo_resp["result"]["structuredContent"]["state"]
            @test redo_state["query"]["exposure"] == ["X"]
            @test redo_state["query"]["outcome"] == ["Y"]
            @test redo_state["can_redo"] == false

            # serve_mcp_stdio over IOBuffer processes multiple newline-delimited requests cleanly
            stdio_session = WorkbenchAgentSession(DAGState(; graph_kind = :dag))
            reqs = [
                Bonito.JSON.json((; jsonrpc = "2.0", id = 101, method = "initialize", params = Dict())),
                Bonito.JSON.json((; jsonrpc = "2.0", id = 102, method = "tools/call",
                    params = Dict("name" => "add_node", "arguments" => Dict("id" => "A", "label" => "A")))),
                "",
                Bonito.JSON.json((; jsonrpc = "2.0", id = 103, method = "tools/call",
                    params = Dict("name" => "get_state", "arguments" => Dict()))),
            ]
            in_buf = IOBuffer(join(reqs, "\n") * "\n")
            out_buf = IOBuffer()
            @test serve_mcp_stdio(stdio_session; input = in_buf, output = out_buf) === nothing
            out_lines = filter(!isempty, split(String(take!(out_buf)), '\n'))
            @test length(out_lines) == 3
            r1, r2, r3 = Bonito.JSON.parse.(out_lines)
            @test r1["id"] == 101 && r1["result"]["serverInfo"]["name"] == "CausalWorkbench.jl"
            @test r2["id"] == 102 && length(r2["result"]["structuredContent"]["state"]["nodes"]) == 1
            @test r3["id"] == 103 && r3["result"]["structuredContent"]["nodes"][1]["id"] == "A"
        end
    end

    @testset "Shared multi-editor room & JSON persistence" begin
        mktempdir() do dir
            # 1. save_room / load_room round-trip
            src_state = DAGState(; graph_kind = :digraph)
            m_g = NodeMechanism(intercept = 0.25, noise_sd = 0.5, link = :linear)
            m_a = NodeMechanism(intercept = -0.1, weights = Dict(:G => 0.8), noise_sd = 0.4, link = :tanh)
            m_y = NodeMechanism(intercept = 0.3, weights = Dict(:A => 1.2, :G => -0.4), noise_sd = 0.25, link = :softplus)
            apply_command!(src_state, AddNode(NodeID("G"), "Genotype"; position = (0.0, 3.0),
                metadata = Dict(:temporal_support => :global, :value_representation => :attribute, :referent_id => :host, :mechanism => m_g)))
            apply_command!(src_state, AddNode(NodeID("A"), "Treatment"; position = (1.5, 2.0),
                metadata = Dict(:temporal_support => :pointwise, :value_representation => :event, :mechanism => m_a)))
            apply_command!(src_state, AddNode(NodeID("Y"), "Burden"; position = (3.5, 2.0),
                metadata = Dict(:temporal_support => :from_onset, :onset_time => 1, :value_representation => :interval_summary, :referent_id => :host, :mechanism => m_y)))
            apply_command!(src_state, AddNode(NodeID("U"), "Unmeasured"; node_type = Latent, position = (2.5, 4.0)))
            apply_command!(src_state, AddEdge(NodeID("G"), NodeID("A"); edge_type = Directed, lag = 0))
            apply_command!(src_state, AddEdge(NodeID("A"), NodeID("Y"); edge_type = Directed, lag = 1))
            apply_command!(src_state, AddEdge(NodeID("A"), NodeID("Y"); edge_type = Bidirected))
            apply_command!(src_state, SetQuery(DAGQuery(
                exposure = [NodeID("A")],
                outcome = [NodeID("Y")],
                conditioning = [NodeID("G")],
                latent = [NodeID("U")],
                intervention_preview = [NodeID("A")],
                estimand = :direct,
            )))

            room_file = joinpath(dir, "room.json")
            @test save_room(room_file, src_state) == room_file
            @test isfile(room_file)

            loaded = load_room(room_file)
            @test loaded.semantics.graph_kind === :digraph
            @test loaded.semantics.order == [NodeID("G"), NodeID("A"), NodeID("Y"), NodeID("U")]
            @test loaded.semantics.nodes[NodeID("G")].label == "Genotype"
            @test loaded.semantics.nodes[NodeID("U")].node_type === Latent
            @test loaded.layout[NodeID("A")] == (1.5, 2.0)
            @test loaded.layout[NodeID("Y")] == (3.5, 2.0)

            loaded_mg = loaded.semantics.nodes[NodeID("G")].metadata[:mechanism]
            loaded_ma = loaded.semantics.nodes[NodeID("A")].metadata[:mechanism]
            loaded_my = loaded.semantics.nodes[NodeID("Y")].metadata[:mechanism]
            @test loaded_mg isa NodeMechanism
            @test loaded_mg.intercept ≈ 0.25 && loaded_mg.noise_sd ≈ 0.5 && loaded_mg.link === :linear
            @test loaded_ma.link === :tanh && loaded_ma.weights == Dict(:G => 0.8)
            @test loaded_my.link === :softplus && loaded_my.weights == Dict(:A => 1.2, :G => -0.4)

            @test loaded.semantics.nodes[NodeID("G")].metadata[:temporal_support] === :global
            @test loaded.semantics.nodes[NodeID("G")].metadata[:value_representation] === :attribute
            @test loaded.semantics.nodes[NodeID("G")].metadata[:referent_id] === :host
            @test loaded.semantics.nodes[NodeID("Y")].metadata[:temporal_support] === :from_onset
            @test loaded.semantics.nodes[NodeID("Y")].metadata[:onset_time] == 1
            @test loaded.semantics.nodes[NodeID("Y")].metadata[:value_representation] === :interval_summary
            spec = to_temporal_spec(loaded)
            @test spec.nodes[1].temporal_support == CausalDynamics.GlobalSupport()
            @test spec.nodes[3].temporal_support == CausalDynamics.FromOnsetSupport(1)
            @test spec.nodes[3].value_representation === :interval_summary
            @test spec.nodes[3].referent == CausalDynamics.ReferentSpec(:host)

            @test length(loaded.semantics.edges) == 3
            e1, e2, e3 = loaded.semantics.edges
            @test e1.src == NodeID("G") && e1.dst == NodeID("A") && e1.edge_type === Directed && e1.lag == 0
            @test e2.src == NodeID("A") && e2.dst == NodeID("Y") && e2.edge_type === Directed && e2.lag == 1
            @test e3.src == NodeID("A") && e3.dst == NodeID("Y") && e3.edge_type === Bidirected && e3.lag === nothing

            @test loaded.query.exposure == [NodeID("A")]
            @test loaded.query.outcome == [NodeID("Y")]
            @test loaded.query.conditioning == [NodeID("G")]
            @test loaded.query.latent == [NodeID("U")]
            @test loaded.query.intervention_preview == [NodeID("A")]
            @test loaded.query.estimand === :direct

            # 2. Multi-client live broadcast + persist_path
            persist_path = joinpath(dir, "live_room.json")
            seed = DAGState(; graph_kind = :dag)
            apply_command!(seed, AddNode(NodeID("X"), "Exposure"; position = (0.0, 0.0)))
            room = SharedWorkbenchRoom(seed; persist_path = persist_path)
            @test room.connected_count[] == 0

            client_a = Bonito.Observable("")
            client_b = Bonito.Observable("")
            CausalWorkbench._register_subscriber!(room, "client_a", client_a)
            @test room.connected_count[] == 1
            CausalWorkbench._register_subscriber!(room, "client_b", client_b)
            @test room.connected_count[] == 2

            initial_rev = room.studio.state.revision
            add_cmd = Bonito.JSON.json((;
                version = 1,
                request = 1,
                revision = initial_rev,
                op = "add_node",
                id = "Y",
                label = "Outcome",
                position = [2.0, 0.0],
            ))
            reply = dispatch_shared_command!(room, "client_a", add_cmd)
            @test !hasproperty(reply, :error)
            @test hasproperty(reply, :snapshot)
            @test reply.snapshot.revision == initial_rev + 1

            msg_a = Bonito.JSON.parse(client_a[])
            msg_b = Bonito.JSON.parse(client_b[])
            @test msg_a["snapshot"]["revision"] == initial_rev + 1
            @test msg_b["snapshot"]["revision"] == initial_rev + 1
            @test any(nd -> nd["id"] == "Y" && nd["label"] == "Outcome", msg_a["snapshot"]["nodes"])
            @test any(nd -> nd["id"] == "Y" && nd["label"] == "Outcome", msg_b["snapshot"]["nodes"])

            @test isfile(persist_path)
            reloaded_live = load_room(persist_path)
            @test NodeID("Y") in reloaded_live.semantics.order
            @test reloaded_live.semantics.nodes[NodeID("Y")].label == "Outcome"
            @test reloaded_live.layout[NodeID("Y")] == (2.0, 0.0)

            reopened = SharedWorkbenchRoom(DAGState(; graph_kind = :dag); persist_path = persist_path)
            @test NodeID("Y") in reopened.studio.state.semantics.order

            # 3. Stale-revision auto-resync
            a_before = client_a[]
            stale_cmd = Bonito.JSON.json((;
                version = 1,
                request = 2,
                revision = initial_rev,
                op = "add_node",
                id = "Z",
                label = "StaleNode",
                position = [4.0, 0.0],
            ))
            stale_reply = dispatch_shared_command!(room, "client_b", stale_cmd)
            @test hasproperty(stale_reply, :error)
            @test hasproperty(stale_reply, :snapshot)
            @test stale_reply.snapshot !== nothing
            @test stale_reply.snapshot.revision == initial_rev + 1
            @test any(nd -> nd.id == "Y", stale_reply.snapshot.nodes)
            @test !any(nd -> nd.id == "Z", stale_reply.snapshot.nodes)

            resync_b = Bonito.JSON.parse(client_b[])
            @test haskey(resync_b, "error")
            @test haskey(resync_b, "snapshot")
            @test resync_b["snapshot"]["revision"] == initial_rev + 1
            @test any(nd -> nd["id"] == "Y", resync_b["snapshot"]["nodes"])
            @test client_a[] == a_before

            # 4. Token guard
            open_room = SharedWorkbenchRoom(DAGState(; graph_kind = :dag))
            @test CausalWorkbench._check_room_token(open_room, nothing)
            @test CausalWorkbench._check_room_token(open_room, (; target = "/"))

            guarded_room = SharedWorkbenchRoom(DAGState(; graph_kind = :dag); token = "secret123")
            @test CausalWorkbench._check_room_token(guarded_room, (; target = "/?token=secret123"))
            @test !CausalWorkbench._check_room_token(guarded_room, (; target = "/"))
            @test !CausalWorkbench._check_room_token(guarded_room, (; target = "/?token=wrong"))
            @test !CausalWorkbench._check_room_token(guarded_room, nothing)

            # 5. Presence count updates on unregister
            CausalWorkbench._unregister_subscriber!(room, "client_a")
            @test room.connected_count[] == 1
            CausalWorkbench._unregister_subscriber!(room, "client_b")
            @test room.connected_count[] == 0

            # 6. shared_workbench server construction & port validation
            @test_throws ArgumentError shared_workbench(room; port = 0)
            @test_throws ArgumentError shared_workbench(room; port = 70000)

            probe = Bonito.HTTPServer.Sockets.listen(Bonito.HTTPServer.Sockets.ip"127.0.0.1", 0)
            _, free_port = Bonito.HTTPServer.Sockets.getsockname(probe)
            close(probe)
            srv = shared_workbench(
                seed;
                port = Int(free_port),
                token = "secret123",
                proxy_url = "https://example.ts.net/",
            )
            try
                @test srv isa Bonito.Server
                @test srv.proxy_url == "https://example.ts.net"
            finally
                close(srv)
            end

            # 7. share_workbench one-call launcher (local mode + idempotent close)
            @test_throws ArgumentError share_workbench(seed; mode = :invalid)
            tok = CausalWorkbench._random_room_token()
            @test startswith(tok, "cdcs-") && length(tok) == 13
            probe2 = Bonito.HTTPServer.Sockets.listen(Bonito.HTTPServer.Sockets.ip"127.0.0.1", 0)
            _, free_port2 = Bonito.HTTPServer.Sockets.getsockname(probe2)
            close(probe2)
            handle = share_workbench(seed; mode = :local, port = Int(free_port2), token = "t1")
            @test handle isa SharedWorkbenchHandle
            @test handle.mode === :local
            @test handle.url == "http://127.0.0.1:$(Int(free_port2))/?token=t1"
            @test !handle.closed
            close(handle)
            @test handle.closed
            close(handle)
        end
    end

    @testset "Unified dag_studio multiple-dispatch API" begin
        function _next_free_port()
            probe = Bonito.HTTPServer.Sockets.listen(Bonito.HTTPServer.Sockets.ip"127.0.0.1", 0)
            _, p = Bonito.HTTPServer.Sockets.getsockname(probe)
            close(probe)
            return Int(p)
        end

        spec = CausalDynamics.TemporalDAGSpec(;
            nodes = [
                CausalDynamics.TemporalNodeSpec(:G;
                    temporal_support = CausalDynamics.GlobalSupport(),
                    value_representation = :attribute,
                    referent = CausalDynamics.ReferentSpec(:host)),
                CausalDynamics.TemporalNodeSpec(:A;
                    temporal_support = CausalDynamics.PointwiseSupport(),
                    value_representation = :event),
                CausalDynamics.TemporalNodeSpec(:Y;
                    temporal_support = CausalDynamics.FromOnsetSupport(1),
                    value_representation = :interval_summary,
                    referent = CausalDynamics.ReferentSpec(:host)),
            ],
            edges = [
                CausalDynamics.LaggedEdge(:G, :A, 0),
                CausalDynamics.LaggedEdge(:A, :Y, 1),
            ],
        )

        rt_state = from_temporal_spec(spec)
        @test rt_state isa DAGState
        @test rt_state.semantics.graph_kind === :digraph
        rt_spec = to_temporal_spec(rt_state)
        @test rt_spec.entity === spec.entity
        @test rt_spec.graph_kind == spec.graph_kind
        @test rt_spec.nodes == spec.nodes
        @test rt_spec.edges == spec.edges

        p1 = _next_free_port()
        srv_spec = dag_studio(spec; port = p1, horizon = 2)
        try
            @test srv_spec isa Bonito.Server
        finally
            close(srv_spec)
        end

        dag_state = DAGState(; graph_kind = :dag)
        apply_command!(dag_state, AddNode(NodeID("X"), "X"))
        apply_command!(dag_state, AddNode(NodeID("Y"), "Y"))
        apply_command!(dag_state, AddEdge(NodeID("X"), NodeID("Y")))
        apply_command!(dag_state, SetQuery(DAGQuery(exposure = [NodeID("X")], outcome = [NodeID("Y")])))
        df_studio = DataFrame(X = [1.0, 2.0, 3.0, 4.0], Y = [2.0, 4.0, 6.0, 8.0])

        panels_df, open_df = CausalWorkbench._workbench_active_panels(dag_state; data = df_studio)
        @test length(panels_df) == 1
        @test open_df

        p3 = _next_free_port()
        h = dag_studio(state; share = :local, port = p3, token = "t2")
        try
            @test h isa SharedWorkbenchHandle
            @test h.url == "http://127.0.0.1:$(p3)/?token=t2"
            @test !h.closed
        finally
            close(h)
        end
        @test h.closed == true

        @test_throws ArgumentError dag_studio(state; share = :bogus)
    end

    @testset "Live temporal drawer toggle & feedback promotion" begin
        # 1. Atomic :dag -> :digraph promotion with lag >= 1 feedback edge & undo/redo
        dag = DAGState(; graph_kind = :dag)
        apply_command!(dag, AddNode(NodeID("L"), "Immune"; position = (1.0, 2.0)))
        apply_command!(dag, AddNode(NodeID("Y"), "Burden"; position = (3.0, 2.0)))
        apply_command!(dag, AddEdge(NodeID("L"), NodeID("Y")))
        apply_command!(dag, SetQuery(DAGQuery(exposure = [NodeID("L")], outcome = [NodeID("Y")])))

        # Static :dag rejects cycle, self-loop, and positive lag
        @test_throws ArgumentError apply_command!(dag, AddEdge(NodeID("Y"), NodeID("L")))
        @test_throws ArgumentError apply_command!(dag, AddEdge(NodeID("L"), NodeID("L")))
        @test_throws ArgumentError apply_command!(dag, AddEdge(NodeID("Y"), NodeID("L"); lag = 1))

        # Validation on enable_temporal_feedback!
        @test_throws ArgumentError enable_temporal_feedback!(dag, NodeID("Y"), NodeID("L"); lag = 0)
        @test_throws ArgumentError enable_temporal_feedback!(dag, NodeID("MISSING"), NodeID("L"); lag = 1)
        @test dag.semantics.graph_kind === :dag

        # Atomic promotion + lag-1 feedback edge
        rev_before = dag.revision
        diff = enable_temporal_feedback!(dag, NodeID("Y"), NodeID("L"); lag = 1)
        @test diff.semantics_changed
        @test dag.revision == rev_before + 1
        @test dag.semantics.graph_kind === :digraph
        @test any(e -> e.src == NodeID("Y") && e.dst == NodeID("L") && e.lag == 1, dag.semantics.edges)
        @test dag.layout[NodeID("L")] == (1.0, 2.0)
        @test dag.query.exposure == [NodeID("L")]

        # Idempotent if called again on already-present edge in :digraph mode
        rev_after = dag.revision
        diff_dup = enable_temporal_feedback!(dag, NodeID("Y"), NodeID("L"); lag = 1)
        @test !diff_dup.semantics_changed
        @test dag.revision == rev_after

        # Full undo restores :dag and removes the feedback edge; redo restores it
        apply_command!(dag, Undo())
        @test dag.semantics.graph_kind === :dag
        @test !any(e -> e.src == NodeID("Y") && e.dst == NodeID("L"), dag.semantics.edges)
        apply_command!(dag, Redo())
        @test dag.semantics.graph_kind === :digraph
        @test any(e -> e.src == NodeID("Y") && e.dst == NodeID("L") && e.lag == 1, dag.semantics.edges)

        # Self-loop at lag 2 also works
        enable_temporal_feedback!(dag, NodeID("L"), NodeID("L"); lag = 2)
        @test any(e -> e.src == NodeID("L") && e.dst == NodeID("L") && e.lag == 2, dag.semantics.edges)

        # 2. Shared room feedback promotion broadcasts to peers & persists
        mktempdir() do tmpdir
            rpath = joinpath(tmpdir, "feedback_room.json")
            dag_shared = DAGState(; graph_kind = :dag)
            apply_command!(dag_shared, AddNode(NodeID("A"), "A"))
            apply_command!(dag_shared, AddNode(NodeID("B"), "B"))
            apply_command!(dag_shared, AddEdge(NodeID("A"), NodeID("B")))
            room = SharedWorkbenchRoom(dag_shared; persist_path = rpath)
            obs_a = Bonito.Observable("")
            obs_b = Bonito.Observable("")
            CausalWorkbench._register_subscriber!(room, "client-a", obs_a)
            CausalWorkbench._register_subscriber!(room, "client-b", obs_b)

            snap = CausalWorkbench._apply_shared_feedback!(room, "client-a", NodeID("B"), NodeID("A"), 1)
            @test room.studio.state.semantics.graph_kind === :digraph
            @test any(e -> e.src == NodeID("B") && e.dst == NodeID("A") && e.lag == 1, room.studio.state.semantics.edges)
            @test !isempty(obs_a[])
            @test !isempty(obs_b[])
            @test Bonito.JSON.parse(obs_b[])["broadcast"] == true
            @test isfile(rpath)
            reloaded = load_room(rpath)
            @test reloaded.semantics.graph_kind === :digraph
            @test any(e -> e.src == NodeID("B") && e.dst == NodeID("A") && e.lag == 1, reloaded.semantics.edges)
        end

        # 3. Collapsible workbench_drawer_panel + dag_studio(static; temporal=...)
        js_asset = joinpath(dirname(@__DIR__), "assets", "workbench_drawer.js")
        @test isfile(js_asset)
        @test occursin("mountWorkbenchDrawer", read(js_asset, String))

        ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)
        session = Bonito.Session(Bonito.NoConnection(); asset_server = Bonito.NoServer())
        commands, responses, studio = ext.studio_observables(session, DAGState(; graph_kind = :dag))
        drawer = workbench_drawer_panel(; horizon = 2, initial_open = false)
        dom = drawer(session, studio, commands, responses)
        @test dom !== nothing
        close(session)
        @test isempty(Bonito.Observables.listeners(commands))
        @test isempty(Bonito.Observables.listeners(responses))

        # Panel selection with explicit temporal=false / temporal=true
        panels_off, open_off = CausalWorkbench._workbench_active_panels(DAGState(; graph_kind = :dag); temporal = false)
        @test length(panels_off) == 1
        @test !open_off
        panels_on, open_on = CausalWorkbench._workbench_active_panels(DAGState(; graph_kind = :dag); temporal = true)
        @test length(panels_on) == 1
        @test open_on

        # 4. End-to-end reactive permutation test:
        #    static :dag -> cycle rejected -> feedback promotion -> remove_edge -> auto-demote to :dag
        #    -> verify trailing WebSocket-like listener receives :identified LAST -> undo/redo -> re-add
        seed_perm = DAGState(; graph_kind = :dag)
        apply_command!(seed_perm, AddNode(NodeID("A"), "Treatment"))
        apply_command!(seed_perm, AddNode(NodeID("L"), "Immune"))
        apply_command!(seed_perm, AddNode(NodeID("Y"), "Burden"))
        apply_command!(seed_perm, AddEdge(NodeID("A"), NodeID("L")))
        apply_command!(seed_perm, AddEdge(NodeID("L"), NodeID("Y")))
        apply_command!(seed_perm, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

        sess_p = Bonito.Session(Bonito.NoConnection(); asset_server = Bonito.NoServer())
        cmds_p, resps_p, studio_p = ext.studio_observables(sess_p, seed_perm)
        drawer_p = workbench_drawer_panel(; horizon = 3, initial_open = false)
        _ = drawer_p(sess_p, studio_p, cmds_p, resps_p)

        # Register a trailing listener AFTER drawer_p (same position as Bonito's WebSocket sync)
        delivered = String[]
        Bonito.on(sess_p, resps_p) do raw
            push!(delivered, raw)
        end

        # Step A: Attempt lag-0 cycle Y->L -> rejected, still :dag
        cmds_p[] = Bonito.JSON.json(Dict("version" => 1, "request" => 1, "revision" => studio_p.state.revision,
                                         "op" => "add_edge", "src" => "Y", "dst" => "L", "type" => "Directed"))
        last_a = Bonito.JSON.parse(delivered[end])
        @test haskey(last_a, "error")
        @test occursin("cycle", last_a["error"])
        @test studio_p.state.semantics.graph_kind === :dag

        # Step B: Promote via enable_temporal_feedback! + simulate auto_promoted via _demote_to_dag_in_place!
        # Test _can_demote_to_dag / _demote_to_dag_in_place! directly
        enable_temporal_feedback!(studio_p.state, NodeID("Y"), NodeID("L"); lag = 1)
        @test studio_p.state.semantics.graph_kind === :digraph
        @test !CausalWorkbench._can_demote_to_dag(studio_p.state)

        # Remove the lag-1 edge via studio command
        cmds_p[] = Bonito.JSON.json(Dict("version" => 1, "request" => 2, "revision" => studio_p.state.revision,
                                         "op" => "remove_edge", "src" => "Y", "dst" => "L", "type" => "Directed", "lag" => 1))
        @test CausalWorkbench._can_demote_to_dag(studio_p.state)
        @test CausalWorkbench._demote_to_dag_in_place!(studio_p.state)
        @test studio_p.state.semantics.graph_kind === :dag
        snap_after_demote = ext.studio_snapshot(studio_p)
        @test snap_after_demote.identification.status === :identified

        # Step C: Undo removal restores :digraph + lag-1 edge; second Undo restores original :dag
        cmds_p[] = Bonito.JSON.json(Dict("version" => 1, "request" => 3, "revision" => studio_p.state.revision, "op" => "undo"))
        @test studio_p.state.semantics.graph_kind === :digraph
        @test any(e -> e.src == NodeID("Y") && e.dst == NodeID("L") && e.lag == 1, studio_p.state.semantics.edges)

        cmds_p[] = Bonito.JSON.json(Dict("version" => 1, "request" => 4, "revision" => studio_p.state.revision, "op" => "undo"))
        @test studio_p.state.semantics.graph_kind === :dag
        @test !any(e -> e.src == NodeID("Y") && e.dst == NodeID("L"), studio_p.state.semantics.edges)
        @test Bonito.JSON.parse(delivered[end])["snapshot"]["identification"]["status"] == "identified"

        close(sess_p)

        # Step D: Shared room demotion broadcasts :identified to all peers
        mktempdir() do tmpdir
            rpath = joinpath(tmpdir, "demote_room.json")
            dag_s = DAGState(; graph_kind = :dag)
            apply_command!(dag_s, AddNode(NodeID("A"), "A"))
            apply_command!(dag_s, AddNode(NodeID("B"), "B"))
            apply_command!(dag_s, AddEdge(NodeID("A"), NodeID("B")))
            apply_command!(dag_s, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("B")])))
            room = SharedWorkbenchRoom(dag_s; persist_path = rpath)
            obs_a = Bonito.Observable("")
            obs_b = Bonito.Observable("")
            CausalWorkbench._register_subscriber!(room, "a", obs_a)
            CausalWorkbench._register_subscriber!(room, "b", obs_b)
            CausalWorkbench._apply_shared_feedback!(room, "a", NodeID("B"), NodeID("A"), 1)
            @test room.studio.state.semantics.graph_kind === :digraph
            # Cannot demote while lag-1 edge exists
            @test !CausalWorkbench._demote_shared_to_dag!(room, "a")
            # Remove lag-1 edge, then demote
            apply_command!(room.studio.state, RemoveEdge(NodeID("B"), NodeID("A"); edge_type = Directed, lag = 1))
            @test CausalWorkbench._demote_shared_to_dag!(room, "a")
            @test room.studio.state.semantics.graph_kind === :dag
            @test Bonito.JSON.parse(obs_b[])["snapshot"]["identification"]["status"] == "identified"
        end

        # 5. Unrolled temporal DAG evaluates Total, Controlled Direct, and Natural Indirect effects
        med_t = DAGState(; graph_kind = :digraph)
        apply_command!(med_t, AddNode(NodeID("G"), "Genotype";
            metadata = Dict(:temporal_support => :global, :value_representation => :attribute)))
        apply_command!(med_t, AddNode(NodeID("A"), "Treatment";
            metadata = Dict(:temporal_support => :pointwise, :value_representation => :event)))
        apply_command!(med_t, AddNode(NodeID("L"), "Immune";
            metadata = Dict(:temporal_support => :pointwise, :value_representation => :state)))
        apply_command!(med_t, AddNode(NodeID("Y"), "Burden";
            metadata = Dict(:temporal_support => :pointwise, :value_representation => :state)))
        apply_command!(med_t, AddEdge(NodeID("G"), NodeID("A"); lag = 0))
        apply_command!(med_t, AddEdge(NodeID("G"), NodeID("L"); lag = 0))
        apply_command!(med_t, AddEdge(NodeID("A"), NodeID("L"); lag = 0))
        apply_command!(med_t, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
        apply_command!(med_t, AddEdge(NodeID("L"), NodeID("Y"); lag = 0))

        for est in (:total, :direct, :indirect)
            apply_command!(med_t, SetQuery(DAGQuery(
                exposure = [NodeID("A")], outcome = [NodeID("Y")], estimand = est,
            )))
            u = unroll_state(med_t, 0)
            @test u.longitudinal !== nothing
            @test u.longitudinal.estimand == string(est)
            @test u.longitudinal.estimand_status == "identified"
            @test !isempty(u.longitudinal.causal_edges)
            if est in (:direct, :indirect)
                @test any(m -> occursin("Immune", m), u.longitudinal.mediators)
            end
        end

        # 6. Stash & restore :temporal_support when toggling temporal unrolling OFF / ON
        stash = Dict{NodeID, Any}()
        apply_command!(med_t, SetQuery(DAGQuery(
            exposure = [NodeID("A")], outcome = [NodeID("Y")], estimand = :direct,
        )))
        @test DAGMakie.evaluate_query(med_t).status === :unsupported
        @test CausalWorkbench._demote_to_dag_in_place!(med_t; strip_temporal_support = true, stash = stash)
        @test med_t.semantics.graph_kind === :dag
        @test !haskey(med_t.semantics.nodes[NodeID("G")].metadata, :temporal_support)
        @test DAGMakie.evaluate_query(med_t).status === :identified
        @test stash[NodeID("G")] === :global
        @test CausalWorkbench._restore_temporal_support_in_place!(med_t, stash)
        @test isempty(stash)
        @test med_t.semantics.nodes[NodeID("G")].metadata[:temporal_support] === :global

        # 7. Julia and DAGitty graph code export stay valid with NodeMechanism and across demotion
        code_t = DAGState(; graph_kind = :digraph)
        apply_command!(code_t, AddNode(NodeID("A"), "Treatment";
            metadata = Dict(:temporal_support => :pointwise)))
        apply_command!(code_t, AddNode(NodeID("Y"), "Burden";
            metadata = Dict(
                :temporal_support => :pointwise,
                :mechanism => NodeMechanism(intercept = 1.0, weights = Dict(:A => -0.5), noise_sd = 0.2, link = :softplus),
            )))
        apply_command!(code_t, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
        apply_command!(code_t, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

        # Julia export works even in :digraph mode with NodeMechanism metadata
        jl_digraph = to_julia_code(code_t)
        @test occursin("graph_kind=:digraph", jl_digraph)
        @test occursin("CausalWorkbench.NodeMechanism", jl_digraph)

        # Demoting to static :dag normalises lag=0 -> nothing and unlocks both Julia (:dag) and DAGitty export
        stash_code = Dict{NodeID, Any}()
        @test CausalWorkbench._demote_to_dag_in_place!(code_t; strip_temporal_support = true, stash = stash_code)
        @test all(e -> e.lag === nothing, code_t.semantics.edges)
        jl_dag = to_julia_code(code_t)
        @test occursin("graph_kind=:dag", jl_dag)
        dg_dag = to_dagitty(code_t)
        @test occursin("dag {", dg_dag)
        @test occursin("\"A\" -> \"Y\"", dg_dag)
    end

    @testset "Studio transition & export invariant matrix" begin
        ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)

        function _assert_snapshot_invariants(studio)
            snap = ext.studio_snapshot(studio)
            @test snap.julia.error === nothing
            @test !isempty(snap.julia.text)
            @test Meta.parseall(snap.julia.text) isa Expr
            if studio.state.semantics.graph_kind === :dag &&
               all(e -> something(e.lag, 0) == 0, studio.state.semantics.edges)
                @test snap.dagitty.error === nothing
                @test occursin("dag {", snap.dagitty.text)
                rt = from_dagitty(snap.dagitty.text)
                @test length(rt.semantics.order) == length(studio.state.semantics.order)
                @test length(rt.semantics.edges) == length(studio.state.semantics.edges)
            end
            return snap
        end

        # 1. Full lifecycle: rich temporal feedback demo -> remove lag -> demote -> all 3 estimands -> restore
        demo = DAGState(; graph_kind = :digraph)
        apply_command!(demo, AddNode(NodeID("G"), "Genotype"; position = (0.0, 3.0),
            metadata = Dict(:temporal_support => :global, :value_representation => :attribute, :referent_id => :host)))
        apply_command!(demo, AddNode(NodeID("A"), "Treatment"; position = (0.0, 1.5),
            metadata = Dict(:temporal_support => :pointwise, :value_representation => :event)))
        apply_command!(demo, AddNode(NodeID("L"), "Immune"; position = (2.0, 2.5),
            metadata = Dict(
                :temporal_support => :pointwise,
                :value_representation => :state,
                :mechanism => NodeMechanism(intercept = 0.2, weights = Dict(:G => 0.4, :A => 0.5, :Y => 0.6), noise_sd = 0.3, link = :linear),
            )))
        apply_command!(demo, AddNode(NodeID("Y"), "Burden"; position = (4.0, 1.5),
            metadata = Dict(
                :temporal_support => :pointwise,
                :value_representation => :interval_summary,
                :mechanism => NodeMechanism(intercept = 1.5, weights = Dict(:A => -0.8, :L => -0.7), noise_sd = 0.3, link = :softplus),
            )))
        apply_command!(demo, AddEdge(NodeID("G"), NodeID("A"); lag = 0))
        apply_command!(demo, AddEdge(NodeID("G"), NodeID("L"); lag = 0))
        apply_command!(demo, AddEdge(NodeID("A"), NodeID("L"); lag = 0))
        apply_command!(demo, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
        apply_command!(demo, AddEdge(NodeID("L"), NodeID("Y"); lag = 0))
        apply_command!(demo, AddEdge(NodeID("Y"), NodeID("L"); lag = 1))
        apply_command!(demo, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

        studio = ext.StudioSession(demo)
        snap0 = _assert_snapshot_invariants(studio)
        @test occursin("graph_kind=:digraph", snap0.julia.text)
        @test occursin("CausalWorkbench.NodeMechanism", snap0.julia.text)

        # Unrolled estimands across (:total, :direct, :indirect) x horizons 0:3
        for est in (:total, :direct, :indirect)
            apply_command!(studio.state, SetQuery(DAGQuery(
                exposure = [NodeID("A")], outcome = [NodeID("Y")], estimand = est,
            )))
            _assert_snapshot_invariants(studio)
            for T in 0:3
                u = unroll_state(studio.state, T)
                @test u.longitudinal !== nothing
                @test u.longitudinal.estimand == string(est)
                @test u.longitudinal.estimand_status in ("identified", "not_identifiable", "unsupported")
                @test Meta.parseall(to_temporal_julia_code(studio.state, T)) isa Expr
            end
        end

        # Conditioning, latent, and intervention_preview propagate cleanly to unrolling
        apply_command!(studio.state, SetQuery(DAGQuery(
            exposure = [NodeID("A")],
            outcome = [NodeID("Y")],
            conditioning = [NodeID("L")],
            latent = [NodeID("G")],
            intervention_preview = [NodeID("A")],
            estimand = :total,
        )))
        u_cond = unroll_state(studio.state, 2)
        @test u_cond.longitudinal !== nothing
        @test u_cond.longitudinal.estimand == "total"

        # Remove feedback edge, demote + stash supports -> static :dag + Julia + DAGitty + all 3 estimands work
        apply_command!(studio.state, RemoveEdge(NodeID("Y"), NodeID("L"); edge_type = Directed, lag = 1))
        stash = Dict{NodeID, Any}()
        @test CausalWorkbench._demote_to_dag_in_place!(studio.state; strip_temporal_support = true, stash = stash)
        @test studio.state.semantics.graph_kind === :dag
        @test all(e -> e.lag === nothing, studio.state.semantics.edges)
        for est in (:total, :direct, :indirect)
            apply_command!(studio.state, SetQuery(DAGQuery(
                exposure = [NodeID("A")], outcome = [NodeID("Y")], estimand = est,
            )))
            snap_s = _assert_snapshot_invariants(studio)
            @test occursin("graph_kind=:dag", snap_s.julia.text)
            @test snap_s.identification.status === :identified
        end

        # Restore stashed supports -> :global and :pointwise preserved & Julia export still valid
        @test CausalWorkbench._restore_temporal_support_in_place!(studio.state, stash)
        @test studio.state.semantics.nodes[NodeID("G")].metadata[:temporal_support] === :global
        _assert_snapshot_invariants(studio)

        # 2. All 5 TemporalSupport types survive from_temporal_spec -> to_julia_code cleanly
        spec_all = CausalDynamics.TemporalDAGSpec(;
            nodes = [
                CausalDynamics.TemporalNodeSpec(:G; temporal_support = CausalDynamics.GlobalSupport(), value_representation = :attribute),
                CausalDynamics.TemporalNodeSpec(:A; temporal_support = CausalDynamics.PointwiseSupport(), value_representation = :event),
                CausalDynamics.TemporalNodeSpec(:M; temporal_support = CausalDynamics.FromOnsetSupport(1), value_representation = :state),
                CausalDynamics.TemporalNodeSpec(:P; temporal_support = CausalDynamics.PointSupport(1), value_representation = :event),
                CausalDynamics.TemporalNodeSpec(:W; temporal_support = CausalDynamics.IntervalSupport(0, 1), value_representation = :interval_summary),
            ],
            edges = [
                CausalDynamics.LaggedEdge(:G, :A, 0),
                CausalDynamics.LaggedEdge(:A, :M, 0),
                CausalDynamics.LaggedEdge(:M, :W, 0),
                CausalDynamics.LaggedEdge(:P, :W, 0),
            ],
        )
        st_all = from_temporal_spec(spec_all)
        @test all(e -> e.lag === nothing, st_all.semantics.edges)
        jl_all = to_julia_code(st_all)
        @test Meta.parseall(jl_all) isa Expr
        @test occursin("CausalDynamics.IntervalSupport(0, 1)", jl_all)
        @test occursin("CausalDynamics.PointSupport(1)", jl_all)

        # 3. Repeated static -> feedback -> remove -> re-feedback round-trip preserves invariants
        cyc = DAGState(; graph_kind = :dag)
        apply_command!(cyc, AddNode(NodeID("X"), "X"))
        apply_command!(cyc, AddNode(NodeID("Y"), "Y"))
        apply_command!(cyc, AddEdge(NodeID("X"), NodeID("Y")))
        apply_command!(cyc, SetQuery(DAGQuery(exposure = [NodeID("X")], outcome = [NodeID("Y")])))
        st_cyc = ext.StudioSession(cyc)
        for iter in 1:3
            snap_dag = _assert_snapshot_invariants(st_cyc)
            @test snap_dag.identification.status === :identified
            enable_temporal_feedback!(st_cyc.state, NodeID("Y"), NodeID("X"); lag = 1)
            snap_fb = _assert_snapshot_invariants(st_cyc)
            @test occursin("Y(t) → X(t+1)", snap_fb.julia.text) || occursin("graph_kind=:digraph", snap_fb.julia.text)
            apply_command!(st_cyc.state, RemoveEdge(NodeID("Y"), NodeID("X"); edge_type = Directed, lag = 1))
            @test CausalWorkbench._demote_to_dag_in_place!(st_cyc.state)
        end
    end

    @testset "Exact-unrolled DAG mode (issue #1)" begin
        spec = TemporalDAGSpec(
            nodes = [
                TemporalNodeSpec(:A; temporal_support = FromOnsetSupport(0)),
                TemporalNodeSpec(:X),
                TemporalNodeSpec(:Y),
            ],
            edges = [LaggedEdge(:A, :Y, 0), LaggedEdge(:X, :Y, 1)],
        )
        u = unroll_temporal_dag(spec, 3)
        st = from_temporal_unrolling(u; exposure = :A, outcome = (:Y, 3), conditioning = [(:X, 1)])

        @test st.semantics.graph_kind === :dag
        @test length(st.semantics.nodes) == length(u.index_node)
        @test length(st.semantics.edges) == Graphs.ne(u.graph)
        @test st.query.exposure == [NodeID("A")]
        @test st.query.outcome == [NodeID("Y[3]")]
        @test NodeID("X[1]") in st.query.conditioning
        @test st.semantics.nodes[NodeID("A")].metadata[:temporal_support] === :from_onset
        @test st.semantics.nodes[NodeID("A")].metadata[:pre_unrolled] === true
        # Exact edges preserved; no fabricated mechanism
        edge_pairs = Set((e.src, e.dst) for e in st.semantics.edges)
        @test (NodeID("A"), NodeID("Y[2]")) in edge_pairs
        @test (NodeID("X[1]"), NodeID("Y[2]")) in edge_pairs
        @test !haskey(st.semantics.nodes[NodeID("Y[2]")].metadata, :mechanism)
        @test applicable(dag_studio, u)
    end

    @testset "Pre-baseline surfacing & horizon_builder callback (issue #5)" begin
        spec = TemporalDAGSpec(
            nodes = [
                TemporalNodeSpec(:A; temporal_support = FromOnsetSupport(0)),
                TemporalNodeSpec(:X),
                TemporalNodeSpec(:Y),
            ],
            edges = [LaggedEdge(:A, :Y, 0), LaggedEdge(:X, :Y, 1)],
        )
        u3 = unroll_temporal_dag(spec, 3)
        st3 = from_temporal_unrolling(u3; exposure = :A, outcome = (:Y, 3), conditioning = [(:X, 1)])

        # Empty vector when no unmeasured prebaseline variables exist
        @test CausalWorkbench._unmeasured_prebaseline(u3) == Tuple{Symbol, Int}[]
        @test CausalWorkbench._unmeasured_prebaseline(st3) == Tuple{Symbol, Int}[]
        @test !haskey(st3.semantics.nodes[NodeID("A")].metadata, :unmeasured_prebaseline)

        # Panel selection for pre-unrolled states: no stationary workbench_drawer_panel fallback
        panels_empty, _ = CausalWorkbench._workbench_active_panels(st3; pre_unrolled = true)
        @test isempty(panels_empty)

        builder_calls = Int[]
        hb = h -> begin
            push!(builder_calls, h)
            unroll_temporal_dag(spec, h)
        end
        panels_hb, _ = CausalWorkbench._workbench_active_panels(
            st3;
            pre_unrolled = true,
            horizon = 3,
            horizon_builder = hb,
        )
        @test length(panels_hb) == 1

        # Mount pre-unrolled panel in Bonito Session and drive horizon_obs
        ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)
        session = Bonito.Session(Bonito.NoConnection(); asset_server = Bonito.NoServer())
        commands, responses, studio = ext.studio_observables(session, st3)
        h_obs = Bonito.Observable(3)
        panel_fn = CausalWorkbench._pre_unrolled_panel(;
            initial_horizon = 3,
            horizon_builder = hb,
            initial_query = (; exposure = :A, outcome = (:Y, 3), latent = Any[], conditioning = Any[(:X, 1)]),
            horizon_obs = h_obs,
        )
        dom = panel_fn(session, studio, commands, responses)
        @test dom !== nothing

        delivered = String[]
        Bonito.on(session, responses) do raw
            push!(delivered, raw)
        end

        h_obs[] = 4
        @test builder_calls == [4]
        @test haskey(studio.state.semantics.nodes, NodeID("Y[4]"))
        @test haskey(studio.state.semantics.nodes, NodeID("X[4]"))
        @test studio.state.query.exposure == [NodeID("A")]
        @test studio.state.query.outcome == [NodeID("Y[3]")]
        @test NodeID("X[1]") in studio.state.query.conditioning
        last_msg = Bonito.JSON.parse(delivered[end])
        @test last_msg["imported"] == true
        @test any(n -> n["id"] == "Y[4]", last_msg["snapshot"]["nodes"])

        # Scrubbing below outcome time (h = 2) drops Y[3] cleanly, then scrubbing back to 3 restores it
        h_obs[] = 2
        @test !haskey(studio.state.semantics.nodes, NodeID("Y[3]"))
        @test studio.state.query.outcome == NodeID[]
        h_obs[] = 3
        @test haskey(studio.state.semantics.nodes, NodeID("Y[3]"))
        @test studio.state.query.outcome == [NodeID("Y[3]")]

        # Invalid horizon_builder return type yields ArgumentError cleanly
        @test_throws ArgumentError CausalWorkbench._apply_horizon_builder!(studio, _ -> :not_an_unrolling, 3)

        close(session)
        @test isempty(Bonito.Observables.listeners(commands))
        @test isempty(Bonito.Observables.listeners(responses))
        @test isempty(Bonito.Observables.listeners(h_obs))

        # Pre-baseline metadata surfacing + room round-trip + panel warning
        st_warn = deepcopy(st3)
        apply_command!(st_warn, SetNodeMetadata(NodeID("A"), merge(
            st_warn.semantics.nodes[NodeID("A")].metadata,
            Dict(:unmeasured_prebaseline => Tuple{Symbol, Int}[(:X, 0)]),
        )))
        @test CausalWorkbench._unmeasured_prebaseline(st_warn) == [(:X, 0)]
        warn_payload = CausalWorkbench._pre_unrolled_payload(st_warn, 3, false)
        @test warn_payload.unmeasured_prebaseline == ["X[0]"]
        @test !warn_payload.has_horizon_builder
        panels_warn, _ = CausalWorkbench._workbench_active_panels(st_warn; pre_unrolled = true)
        @test length(panels_warn) == 1

        mktempdir() do tmpdir
            rpath = joinpath(tmpdir, "prebaseline_room.json")
            save_room(rpath, st_warn)
            reloaded = load_room(rpath)
            @test CausalWorkbench._unmeasured_prebaseline(reloaded) == [(:X, 0)]
        end

        function _free_port_5()
            port, srv = Sockets.listenany(Sockets.localhost, 18120)
            close(srv)
            return Int(port)
        end
        p_hb = _free_port_5()
        srv_hb = dag_studio(u3; port = p_hb, exposure = :A, outcome = (:Y, 3), horizon_builder = hb)
        try
            @test srv_hb isa Bonito.Server
        finally
            close(srv_hb)
        end

        spec_pre = TemporalDAGSpec(
            nodes = [
                TemporalNodeSpec(:A; temporal_support = FromOnsetSupport(0)),
                TemporalNodeSpec(:X),
                TemporalNodeSpec(:Y),
            ],
            edges = [LaggedEdge(:X, :Y, 1)],
            baseline_edges = [LaggedEdge(:Y, :X, 0)],
            transition_edges = [LaggedEdge(:A, :Y, 0), LaggedEdge(:X, :Y, 0)],
        )
        u_pre = unroll_temporal_dag(spec_pre, 3; start_time = 1)
        @test u_pre.unmeasured_prebaseline == [(:X, 0)]
        st_pre = from_temporal_unrolling(u_pre; exposure = :A, outcome = (:Y, 3))
        @test st_pre.semantics.nodes[NodeID("A")].metadata[:unmeasured_prebaseline] == [(:X, 0)]
        @test CausalWorkbench._unmeasured_prebaseline(st_pre) == [(:X, 0)]

        # Exact horizon_builder preserves baseline/transition exceptions rather than stationary template
        pre_calls = Int[]
        hb_pre = h -> begin
            push!(pre_calls, h)
            unroll_temporal_dag(spec_pre, h; start_time = 1)
        end
        sess_pre = Bonito.Session(Bonito.NoConnection(); asset_server = Bonito.NoServer())
        cmds_pre, resps_pre, studio_pre = ext.studio_observables(sess_pre, st_pre)
        h_pre = Bonito.Observable(3)
        p_pre_fn = CausalWorkbench._pre_unrolled_panel(;
            initial_horizon = 3,
            horizon_builder = hb_pre,
            initial_query = (; exposure = :A, outcome = (:Y, 3), latent = Any[], conditioning = Any[]),
            horizon_obs = h_pre,
        )
        _ = p_pre_fn(sess_pre, studio_pre, cmds_pre, resps_pre)
        h_pre[] = 4
        @test pre_calls == [4]
        edges4 = Set((e.src, e.dst) for e in studio_pre.state.semantics.edges)
        @test (NodeID("Y[1]"), NodeID("X[1]")) in edges4
        @test !((NodeID("X[1]"), NodeID("Y[1]")) in edges4)
        @test !((NodeID("A"), NodeID("Y[1]")) in edges4)
        @test (NodeID("A"), NodeID("Y[4]")) in edges4
        @test (NodeID("X[3]"), NodeID("Y[4]")) in edges4
        @test CausalWorkbench._unmeasured_prebaseline(studio_pre.state) == [(:X, 0)]
        close(sess_pre)
    end
end
