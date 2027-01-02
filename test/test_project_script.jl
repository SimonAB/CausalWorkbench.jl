# SPDX-License-Identifier: MIT

using Test
using DAGMakie
using CausalDynamics
using CausalWorkbench
using Sockets
import Bonito

_edge_tuples(s) = [(e.src, e.dst, e.edge_type, e.lag, e.metadata) for e in s.semantics.edges]

@testset "Stage-1 Project Script Workflow" begin
    @testset "dag_script_filename slugification rules" begin
        @test dag_script_filename() == "dag_01.jl"
        @test dag_script_filename(project = nothing, name = nothing) == "dag_01.jl"
        @test dag_script_filename(project = "   ", name = "---") == "dag_01.jl"
        @test dag_script_filename(project = "Apodemus Field Study") == "apodemus_field_study_dag_01.jl"
        @test dag_script_filename(name = "Recapture-Selection.jl") == "recapture_selection.jl"
        @test dag_script_filename(name = "Model.JL") == "model.jl"
        @test dag_script_filename(
            project = "  Apodemus (2026)! ",
            name = "__Nematode_Burden__.jl",
        ) == "apodemus_2026_nematode_burden.jl"
        @test dag_script_filename(project = "proj.jl", name = "sub") == "proj_sub.jl"
    end

    @testset "Fenced markers and to_project_julia_code" begin
        @test CDCS_DAG_BEGIN == "# === BEGIN CDCS DAG ==="
        @test CDCS_DAG_END == "# === END CDCS DAG ==="

        sel_state = dag_template(:recapture_selection)
        code = to_project_julia_code(sel_state; project = "Apodemus", name = "Recapture")
        @test occursin("# Project: Apodemus", code)
        @test occursin("# DAG: Recapture", code)
        @test occursin("include(...)", code)
        @test occursin("using DAGMakie, CausalDynamics", code)
        @test occursin("# using CausalTargeted", code)
        @test occursin(CDCS_DAG_BEGIN, code)
        @test occursin(CDCS_DAG_END, code)
        @test occursin("DAGMakie.evaluate_query(state)", code)
        @test occursin("CausalDynamics.certify_selection", code)
        @test occursin("plan_selection_estimation", code)
        @test occursin("run_estimation_plan", code)
        @test Meta.parseall(code) isa Expr

        # Generated script executes cleanly via include(...) in a fresh module
        mktempdir() do tmpdir
            p = joinpath(tmpdir, "runnable.jl")
            write(p, code)
            sandbox = Module(:ProjectScriptEvalSandbox)
            Base.include(sandbox, p)
            sb_state = Base.invokelatest(getproperty, sandbox, :state)
            sb_id = Base.invokelatest(getproperty, sandbox, :id_result)
            sb_cert = Base.invokelatest(getproperty, sandbox, :selection_cert)
            @test sb_state isa DAGState
            @test Set(id.value for id in sb_state.semantics.order) == Set(["Z", "A", "Y", "S"])
            @test sb_id.identifiable == true
            @test sb_cert.recoverable == true
            @test sb_cert.status === :recoverable_adjusted
        end

        # Unset query emits helpful comment and omits identification call
        blank_code = to_project_julia_code(dag_template(:blank))
        @test !occursin("# Project:", blank_code)
        @test !occursin("# DAG:", blank_code)
        @test occursin("set exposure and outcome", blank_code)
        @test Meta.parseall(blank_code) isa Expr

        # Toggle flags
        bare_code = to_project_julia_code(
            sel_state;
            include_identification = false,
            include_estimation_scaffold = false,
        )
        @test !occursin("DAGMakie.evaluate_query", bare_code)
        @test !occursin("plan_selection_estimation", bare_code)
        @test !occursin("CausalTargeted", bare_code)
        @test Meta.parseall(bare_code) isa Expr

        # Direct estimand and intervention preview stay in @dag syntax on DAGMakie >= 0.5.7,
        # and fall back cleanly to :dagmakie on earlier 0.5.x releases.
        direct_state = deepcopy(dag_template(:mediation))
        apply_command!(direct_state, SetQuery(DAGQuery(
            exposure = [NodeID("A")],
            outcome = [NodeID("Y")],
            intervention_preview = [NodeID("A")],
            estimand = :direct,
        )))
        direct_code = to_project_julia_code(direct_state)
        @test Meta.parseall(direct_code) isa Expr
        @test occursin(CDCS_DAG_BEGIN, direct_code)
        @test occursin(CDCS_DAG_END, direct_code)
        if pkgversion(DAGMakie) >= v"0.5.7"
            @test occursin("@dag begin", direct_code)
            @test occursin("estimand = :direct", direct_code)
            @test occursin("intervention_preview = A", direct_code)
            @test !occursin("AddNode", direct_code)
        else
            @test occursin("AddNode", direct_code)
        end

        # Non-@dag-capable state (e.g. edge metadata) falls back cleanly to :dagmakie
        edge_meta_state = deepcopy(dag_template(:mediation))
        apply_command!(edge_meta_state, AddNode(NodeID("W"), "W"))
        apply_command!(edge_meta_state, AddEdge(NodeID("W"), NodeID("Y");
            metadata = Dict(:mechanism => :linear)))
        edge_meta_code = to_project_julia_code(edge_meta_state)
        @test Meta.parseall(edge_meta_code) isa Expr
        @test occursin(CDCS_DAG_BEGIN, edge_meta_code)
        @test occursin(CDCS_DAG_END, edge_meta_code)
        @test occursin("AddNode", edge_meta_code)
    end

    @testset "save_dag_script, custom-code preservation, and load_dag_script" begin
        mktempdir() do tmpdir
            nested_dir = joinpath(tmpdir, "study", "dags")
            s1 = dag_template(:confounded)
            out_path = save_dag_script(
                s1;
                dir = nested_dir,
                project = "Wood Mouse",
                name = "Baseline",
            )
            @test out_path == joinpath(nested_dir, "wood_mouse_baseline.jl")
            @test isfile(out_path)
            @test !any(f -> occursin(".tmp", f), readdir(nested_dir))

            loaded1 = load_dag_script(out_path)
            @test loaded1.semantics.order == s1.semantics.order
            @test _edge_tuples(loaded1) == _edge_tuples(s1)
            @test loaded1.layout == s1.layout
            @test loaded1.query.exposure == s1.query.exposure
            @test loaded1.query.outcome == s1.query.outcome

            # Add custom user code outside the fence and re-save a modified DAG
            original_text = read(out_path, String)
            custom_header = "# CUSTOM TOP COMMENT\nconst USER_FACTOR = 42\n\n"
            custom_footer = "\n# CUSTOM BOTTOM ANALYSIS\nconst N_NODES_CHECK = length(state.semantics.order)\n"
            write(out_path, custom_header * original_text * custom_footer)

            s2 = deepcopy(s1)
            apply_command!(s2, AddNode(NodeID("W"), "W"; position = (3.5, 1.5)))
            apply_command!(s2, AddEdge(NodeID("W"), NodeID("Y")))
            save_dag_script(s2; path = out_path, preserve_custom_code = true)

            updated_text = read(out_path, String)
            @test startswith(updated_text, custom_header)
            @test endswith(updated_text, custom_footer)
            @test occursin("USER_FACTOR = 42", updated_text)
            @test occursin("N_NODES_CHECK = length(state.semantics.order)", updated_text)

            loaded2 = load_dag_script(out_path)
            @test NodeID("W") in loaded2.semantics.order
            @test loaded2.layout[NodeID("W")] == (3.5, 1.5)

            # Explicit preserve_custom_code = false replaces the full file
            save_dag_script(s2; path = out_path, preserve_custom_code = false, project = "Wood Mouse", name = "Reset")
            reset_text = read(out_path, String)
            @test !occursin("USER_FACTOR", reset_text)
            @test !occursin("N_NODES_CHECK", reset_text)
            @test occursin("# DAG: Reset", reset_text)

            # Reversed markers are treated as invalid fence and replaced cleanly
            reversed_path = joinpath(tmpdir, "reversed.jl")
            write(reversed_path, "$(CDCS_DAG_END)\n# stray\n$(CDCS_DAG_BEGIN)\n")
            save_dag_script(s1; path = reversed_path, preserve_custom_code = true)
            @test !occursin("# stray", read(reversed_path, String))
            @test load_dag_script(reversed_path).semantics.order == s1.semantics.order

            # load_dag_script also parses unfenced DAGMakie.to_julia_code scripts
            plain_path = joinpath(tmpdir, "plain.jl")
            write(plain_path, DAGMakie.to_julia_code(s1; target = :dag))
            plain_loaded = load_dag_script(plain_path)
            @test plain_loaded.semantics.order == s1.semantics.order
            @test plain_loaded.query.exposure == s1.query.exposure
        end
    end

    @testset "load_workbench_file (.jl, .json, .tldr)" begin
        mktempdir() do tmpdir
            s = dag_template(:mediation)

            jl_path = save_dag_script(s; path = joinpath(tmpdir, "med.jl"))
            s_jl = load_workbench_file(jl_path)
            @test s_jl.semantics.order == s.semantics.order
            @test _edge_tuples(s_jl) == _edge_tuples(s)

            json_path = save_room(joinpath(tmpdir, "med.json"), s)
            s_json = load_workbench_file(json_path)
            @test s_json.semantics.order == s.semantics.order
            @test _edge_tuples(s_json) == _edge_tuples(s)
            @test s_json.query.exposure == s.query.exposure

            tldr_path = joinpath(tmpdir, "med.tldr")
            records = DAGMakie.to_tldraw(s)
            write(tldr_path, Bonito.JSON.json(Dict("records" => records)))
            s_tldr = load_workbench_file(tldr_path)
            @test s_tldr.semantics.order == s.semantics.order
            @test length(s_tldr.semantics.edges) == length(s.semantics.edges)
            @test s_tldr.query.exposure == s.query.exposure
        end
    end

    @testset "Starter ecological DAG templates" begin
        entries = dag_templates()
        @test entries == Pair{Symbol, String}[
            :blank => "Blank canvas",
            :confounded => "Confounded observational study",
            :recapture_selection => "Field trial with recapture selection [S]",
            :longitudinal => "Longitudinal treatment-confounder feedback",
            :mediation => "Direct & indirect mediation",
            :interference => "Cluster partial interference",
        ]

        mktempdir() do tmpdir
            for (i, (kind, _)) in enumerate(entries)
                st = dag_template(kind)
                @test st isa DAGState
                @test isempty(st.history.undo)
                @test isempty(st.history.redo)

                p = save_dag_script(st; path = joinpath(tmpdir, "tpl_$(i).jl"))
                rt = load_dag_script(p)
                @test rt.semantics.graph_kind === st.semantics.graph_kind
                @test rt.semantics.order == st.semantics.order
                @test _edge_tuples(rt) == _edge_tuples(st)
                @test rt.layout == st.layout
                @test rt.query.exposure == st.query.exposure
                @test rt.query.outcome == st.query.outcome
            end
        end

        @test_throws ArgumentError dag_template(:unknown_template)
    end

    @testset "canvas_status_summary" begin
        StatusT = NamedTuple{(:level, :label, :detail), Tuple{Symbol, String, String}}

        # Neutral when exposure/outcome not set
        blank_status = canvas_status_summary(dag_template(:blank))
        @test blank_status isa StatusT
        @test blank_status.level === :neutral
        @test blank_status.label == "Set exposure & outcome"
        @test occursin("Right-click", blank_status.detail)

        # Partial query (exposure only) -> neutral
        partial = deepcopy(dag_template(:confounded))
        apply_command!(partial, SetQuery(DAGQuery(exposure = [NodeID("A")])))
        @test canvas_status_summary(partial).level === :neutral

        # Multiple exposures -> warn
        multi = deepcopy(dag_template(:confounded))
        apply_command!(multi, SetQuery(DAGQuery(
            exposure = [NodeID("Z"), NodeID("A")],
            outcome = [NodeID("Y")],
        )))
        @test canvas_status_summary(multi).level === :warn

        # Exposure == outcome -> error
        same = deepcopy(dag_template(:confounded))
        apply_command!(same, SetQuery(DAGQuery(
            exposure = [NodeID("A")],
            outcome = [NodeID("A")],
        )))
        @test canvas_status_summary(same).level === :error

        # Static identified templates -> ok
        for kind in (:confounded, :recapture_selection, :mediation, :interference)
            st = canvas_status_summary(dag_template(kind))
            @test st isa StatusT
            @test st.level === :ok
            @test !isempty(st.label)
            @test !isempty(st.detail)
        end

        # Longitudinal feedback template -> warn (sequential g-methods required)
        long_status = canvas_status_summary(dag_template(:longitudinal))
        @test long_status isa StatusT
        @test long_status.level === :warn
        @test occursin("g-methods", lowercase(long_status.label))

        # Temporal graph without feedback -> ok
        simple_temp = DAGState(; graph_kind = :digraph)
        apply_command!(simple_temp, AddNode(NodeID("L"), "L"; metadata = Dict(:temporal_support => :pointwise)))
        apply_command!(simple_temp, AddNode(NodeID("A"), "A"; metadata = Dict(:temporal_support => :pointwise)))
        apply_command!(simple_temp, AddNode(NodeID("Y"), "Y"; metadata = Dict(:temporal_support => :pointwise)))
        apply_command!(simple_temp, AddEdge(NodeID("L"), NodeID("A"); lag = 0))
        apply_command!(simple_temp, AddEdge(NodeID("L"), NodeID("Y"); lag = 0))
        apply_command!(simple_temp, AddEdge(NodeID("A"), NodeID("Y"); lag = 1))
        apply_command!(simple_temp, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))
        @test canvas_status_summary(simple_temp).level === :ok

        # Conditioning on a mediator -> warn
        overcontrol = deepcopy(dag_template(:mediation))
        apply_command!(overcontrol, SetQuery(DAGQuery(
            exposure = [NodeID("A")],
            outcome = [NodeID("Y")],
            conditioning = [NodeID("M")],
        )))
        @test canvas_status_summary(overcontrol).level === :warn

        # IV-only graph (Z -> A -> Y, A <-> Y) -> warn
        iv = DAGState(; graph_kind = :dag)
        for id in ("Z", "A", "Y")
            apply_command!(iv, AddNode(NodeID(id), id))
        end
        apply_command!(iv, AddEdge(NodeID("Z"), NodeID("A")))
        apply_command!(iv, AddEdge(NodeID("A"), NodeID("Y")))
        apply_command!(iv, AddEdge(NodeID("A"), NodeID("Y"); edge_type = Bidirected))
        apply_command!(iv, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))
        @test canvas_status_summary(iv).level === :warn

        # Bow hedge (A -> Y, A <-> Y) -> error
        bow = DAGState(; graph_kind = :dag)
        apply_command!(bow, AddNode(NodeID("A"), "A"))
        apply_command!(bow, AddNode(NodeID("Y"), "Y"))
        apply_command!(bow, AddEdge(NodeID("A"), NodeID("Y")))
        apply_command!(bow, AddEdge(NodeID("A"), NodeID("Y"); edge_type = Bidirected))
        apply_command!(bow, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))
        bow_status = canvas_status_summary(bow)
        @test bow_status isa StatusT
        @test bow_status.level === :error
    end

    @testset "project_script_panel and reactive helpers" begin
        @test CausalWorkbench._status_badge_color(:ok) == "#0f766e"
        @test CausalWorkbench._status_badge_color(:warn) == "#b45309"
        @test CausalWorkbench._status_badge_color(:error) == "#b91c1c"
        @test CausalWorkbench._status_badge_color(:neutral) == "#475569"

        @test CausalWorkbench._resolve_script_filename() == "dag_01.jl"
        @test CausalWorkbench._resolve_script_filename(project = "Apodemus", name = "Trial") == "apodemus_trial.jl"
        @test CausalWorkbench._resolve_script_filename(
            project = "Apodemus",
            name = "Trial",
            script_path = "/tmp/study/custom_bound.jl",
        ) == "custom_bound.jl"

        mktempdir() do tmpdir
            ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)
            session = Bonito.Session(Bonito.NoConnection(); asset_server = Bonito.NoServer())
            commands, responses, studio = ext.studio_observables(session, dag_template(:blank))

            panel_fn = project_script_panel(; project = "Apodemus", name = "Trial", dir = tmpdir)
            @test panel_fn isa Function
            dom = panel_fn(session, studio, commands, responses)
            @test dom !== nothing

            html = repr(MIME("text/html"), dom)
            @test occursin("Set exposure &#38; outcome", html) || occursin("Set exposure &amp; outcome", html)
            @test occursin("#475569", html)
            @test occursin("apodemus_trial.jl", html)
            @test occursin("Load template", html)
            @test occursin("Save .jl Script", html)
            for (kind, _) in dag_templates()
                @test occursin("value=\"$(kind)\"", html)
            end
            @test occursin("Confounded observational study", html)
            @test occursin("Cluster partial interference", html)

            # Mutating studio via studio_request triggers the panel's responses listener cleanly
            req_add = Bonito.JSON.json(Dict(
                "version" => 1,
                "request" => 1,
                "revision" => studio.state.revision,
                "op" => "add_node",
                "id" => "X",
                "label" => "X",
                "position" => [0.0, 0.0],
            ))
            commands[] = req_add
            @test haskey(studio.state.semantics.nodes, NodeID("X"))

            # Bound script_path preview
            bound_path = joinpath(tmpdir, "explicit_model.jl")
            bound_panel = project_script_panel(; script_path = bound_path)
            bound_dom = bound_panel(session, studio, commands, responses)
            @test occursin("explicit_model.jl", repr(MIME("text/html"), bound_dom))

            # Reactive helpers: sync_names -> load_template -> save_script
            proj_ref = Ref("Apodemus")
            name_ref = Ref("Trial")
            last_sem_rev = Ref(studio.state.semantic_revision)

            synced = CausalWorkbench._handle_project_panel_action!(
                studio,
                responses,
                Bonito.JSON.json(Dict("action" => "sync_names", "project" => "Wood Mouse", "name" => "Nematode"));
                dir = tmpdir,
                project_ref = proj_ref,
                name_ref = name_ref,
                last_sem_rev = last_sem_rev,
            )
            @test synced.filename == "wood_mouse_nematode.jl"
            @test synced.status.level == "neutral"

            loaded_payload = CausalWorkbench._handle_project_panel_action!(
                studio,
                responses,
                Bonito.JSON.json(Dict("action" => "load_template", "kind" => "confounded"));
                dir = tmpdir,
                project_ref = proj_ref,
                name_ref = name_ref,
                last_sem_rev = last_sem_rev,
            )
            @test loaded_payload.status.level == "ok"
            @test loaded_payload.status.color == "#0f766e"
            @test studio.state.semantics.order == dag_template(:confounded).semantics.order
            resp_msg = Bonito.JSON.parse(responses[])
            @test resp_msg["imported"] == true
            @test last_sem_rev[] == studio.state.semantic_revision

            saved_payload = CausalWorkbench._handle_project_panel_action!(
                studio,
                responses,
                Bonito.JSON.json(Dict("action" => "save_script", "project" => "Wood Mouse", "name" => "Nematode"));
                dir = tmpdir,
                project_ref = proj_ref,
                name_ref = name_ref,
                last_sem_rev = last_sem_rev,
            )
            expected_file = joinpath(tmpdir, "wood_mouse_nematode.jl")
            @test isfile(expected_file)
            @test saved_payload.save_status == "Saved $expected_file"
            @test load_dag_script(expected_file).semantics.order == studio.state.semantics.order

            # Saving with explicit script_path writes directly to script_path
            bound_saved = CausalWorkbench._handle_project_panel_action!(
                studio,
                responses,
                Bonito.JSON.json(Dict("action" => "save_script", "project" => "Ignored", "name" => "Ignored"));
                dir = tmpdir,
                script_path = bound_path,
                project_ref = proj_ref,
                name_ref = name_ref,
                last_sem_rev = last_sem_rev,
            )
            @test isfile(bound_path)
            @test bound_saved.filename == "explicit_model.jl"
            @test bound_saved.save_status == "Saved $bound_path"

            @test_throws ArgumentError CausalWorkbench._handle_project_panel_action!(
                studio,
                responses,
                Bonito.JSON.json(Dict("action" => "load_template", "kind" => "nonexistent"));
                dir = tmpdir,
                project_ref = proj_ref,
                name_ref = name_ref,
                last_sem_rev = last_sem_rev,
            )

            close(session)
            @test isempty(Bonito.Observables.listeners(commands))
            @test isempty(Bonito.Observables.listeners(responses))
        end
    end

    @testset "resolve_workbench_launch_state and causal_workbench entry points" begin
        mktempdir() do tmpdir
            src_state = dag_template(:recapture_selection)

            # .jl
            jl_path = save_dag_script(src_state; path = joinpath(tmpdir, "study.jl"))
            from_jl = CausalWorkbench.resolve_workbench_launch_state(jl_path)
            @test from_jl.semantics.order == src_state.semantics.order
            @test _edge_tuples(from_jl) == _edge_tuples(src_state)

            # .json
            json_path = save_room(joinpath(tmpdir, "study.json"), src_state)
            from_json = CausalWorkbench.resolve_workbench_launch_state(json_path)
            @test from_json.semantics.order == src_state.semantics.order
            @test _edge_tuples(from_json) == _edge_tuples(src_state)

            # .tldr
            tldr_path = joinpath(tmpdir, "study.tldr")
            write(tldr_path, Bonito.JSON.json(Dict("records" => DAGMakie.to_tldraw(src_state))))
            from_tldr = CausalWorkbench.resolve_workbench_launch_state(tldr_path)
            @test from_tldr.semantics.order == src_state.semantics.order
            @test length(from_tldr.semantics.edges) == length(src_state.semantics.edges)

            # Missing path -> blank :digraph (or template when specified)
            missing_path = joinpath(tmpdir, "does_not_exist.jl")
            from_missing = CausalWorkbench.resolve_workbench_launch_state(missing_path)
            @test from_missing.semantics.graph_kind === :digraph
            @test isempty(from_missing.semantics.nodes)

            from_missing_tpl = CausalWorkbench.resolve_workbench_launch_state(missing_path; template = :mediation)
            @test from_missing_tpl.semantics.order == dag_template(:mediation).semantics.order

            # State + template keyword (applies only when state is empty)
            empty_st = DAGState(; graph_kind = :digraph)
            resolved_tpl = CausalWorkbench.resolve_workbench_launch_state(empty_st; template = :confounded)
            @test resolved_tpl.semantics.order == dag_template(:confounded).semantics.order

            nonempty_st = dag_template(:mediation)
            resolved_keep = CausalWorkbench.resolve_workbench_launch_state(nonempty_st; template = :confounded)
            @test resolved_keep.semantics.order == nonempty_st.semantics.order

            @test_throws ArgumentError CausalWorkbench.resolve_workbench_launch_state(empty_st; template = :not_a_template)

            # Launch & close causal_workbench servers cleanly
            function free_port()
                srv = Sockets.listen(Sockets.IPv4("127.0.0.1"), 0)
                p = Int(Sockets.getsockname(srv)[2])
                close(srv)
                return p
            end

            srv_tpl = causal_workbench(; port = free_port(), template = :confounded, project = "Apodemus", name = "Trial", dir = tmpdir)
            try
                @test srv_tpl isa Bonito.Server
            finally
                close(srv_tpl)
            end

            srv_path = causal_workbench(jl_path; port = free_port())
            try
                @test srv_path isa Bonito.Server
            finally
                close(srv_path)
            end

            srv_new = causal_workbench(missing_path; port = free_port())
            try
                @test srv_new isa Bonito.Server
            finally
                close(srv_new)
            end
        end
    end
end
