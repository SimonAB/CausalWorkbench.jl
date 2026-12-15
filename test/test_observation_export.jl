# SPDX-License-Identifier: MIT

import CausalTargeted

@testset "Observation Quarto export and privacy boundary" begin
    n = 40
    rng = MersenneTwister(411)
    x = collect(range(-1.0, 1.0; length = n))
    r1 = .!iszero.((1:n) .% 3)
    r2 = .!iszero.((1:n) .% 4)
    times = [0.0, 2.0, 5.0]
    outcomes = [:y0, :y1, :y2]
    predictions = [:score0, :score1, :score2]
    structurally_observed = [1]

    sentinel_id = "PRIVATE_SUBJECT_SENTINEL_991"
    sentinel_path_csv = "/private/apodemus/secret_cohort.csv"
    sentinel_path_home = "~/apodemus_private/cohort_extract.parquet"
    sentinel_path_rel = "restricted_cohort_dump.tsv"

    ids = [i == 1 ? sentinel_id : "PRIVATE_SUBJ_$i" for i in 1:n]
    y0 = Int.(rand(rng, n) .< 0.45)
    y1 = [r1[i] ? Int(rand(rng) < 0.5) : missing for i in 1:n]
    y2 = [r2[i] ? Int(rand(rng) < 0.55) : missing for i in 1:n]
    df = DataFrame(
        animal = ids,
        x = x,
        secret_source = fill(sentinel_path_csv, n),
        y0 = y0,
        y1 = y1,
        y2 = y2,
        score0 = 0.2 .+ 0.35 .* y0 .+ 0.1 .* randn(rng, n),
        score1 = 0.3 .+ 0.2 .* x .+ 0.1 .* randn(rng, n),
        score2 = 0.35 .+ 0.15 .* x .+ 0.1 .* randn(rng, n),
        p0 = ones(n),
        p1 = fill(2 / 3, n),
        p2 = fill(0.75, n),
    )
    node_map = Dict{Tuple{NodeID, Float64}, Symbol}(
        (NodeID("Y"), times[1]) => outcomes[1],
        (NodeID("Y"), times[2]) => outcomes[2],
        (NodeID("Y"), times[3]) => outcomes[3],
        (NodeID("analysis:prediction"), times[1]) => predictions[1],
        (NodeID("analysis:prediction"), times[2]) => predictions[2],
        (NodeID("analysis:prediction"), times[3]) => predictions[3],
        (NodeID("X"), times[2]) => :x,
    )

    @testset "Strict privacy sanitiser" begin
        raw_payload = (;
            method = :wov,
            subjects = [sentinel_id, "PRIVATE_SUBJ_2"],
            ids = [sentinel_id],
            subject_ids = [sentinel_id],
            rows = [(; id = sentinel_id, y0 = 1)],
            data = df,
            influence = [0.11, -0.11],
            influences = [[0.2, -0.2]],
            contributions = [0.05, -0.05],
            subject_contributions = Dict(sentinel_id => 0.3),
            ic = ones(n, 2),
            probabilities = (; source = :known, values = fill(0.7, n, 3)),
            eligibility = (;
                observed = trues(n, 3),
                filtered = [(; mask = [BitVector([true])], observed = trues(n, 3), reference = trues(n, 3))],
                missing_exact = [(; mask = [BitVector([true])], observed = trues(n, 3), reference = falses(n, 3))],
            ),
            metadata = Dict(
                "file" => sentinel_path_csv,
                "home_extract" => sentinel_path_home,
                "rel_dump" => sentinel_path_rel,
                "notes" => "Imported from $sentinel_path_csv",
                "safe_url" => "https://arxiv.org/html/2612.15781v1",
                "safe_label" => "WOV / VA-PPI-F",
            ),
            diagnostics = (;
                declared_assumptions = ["Sequential MAR given observed history."],
                checks = (; subjects = n, recorded = [n, count(r1), count(r2)]),
                unresolved_questions = ["Are histories sufficient?"],
            ),
        )
        sanitised = CausalWorkbench._sanitise_observation_public_payload(raw_payload)
        json_str = Bonito.JSON.json(sanitised)
        for sentinel in (sentinel_id, "PRIVATE_SUBJ_2", sentinel_path_csv, sentinel_path_home, sentinel_path_rel)
            @test !occursin(sentinel, json_str)
        end
        @test !hasproperty(sanitised, :subjects)
        @test !hasproperty(sanitised, :ids)
        @test !hasproperty(sanitised, :subject_ids)
        @test !hasproperty(sanitised, :rows)
        @test !hasproperty(sanitised, :data)
        @test !hasproperty(sanitised, :influence)
        @test !hasproperty(sanitised, :influences)
        @test !hasproperty(sanitised, :contributions)
        @test !hasproperty(sanitised, :subject_contributions)
        @test !hasproperty(sanitised, :ic)
        @test !hasproperty(sanitised.probabilities, :values)
        @test sanitised.probabilities.source == "known"
        @test length(sanitised.probabilities.ranges) == 3
        @test sanitised.eligibility.subjects == n
        @test sanitised.eligibility.observed_counts == [n, n, n]
        @test sanitised.diagnostics.checks.subjects == n
        @test sanitised.metadata["safe_url"] == "https://arxiv.org/html/2612.15781v1"
        @test sanitised.metadata["safe_label"] == "WOV / VA-PPI-F"
    end

    if isdefined(CausalTargeted, :LongitudinalPPISpec)
        spec_known = CausalTargeted.LongitudinalPPISpec(;
            outcomes,
            predictions,
            times,
            structurally_observed,
            observation = CausalTargeted.KnownObservation([:p0, :p1, :p2]),
            target = CausalTargeted.VisitMeans(),
            provenance = :synthetic,
        )
        binding_known = bind_observations(df, spec_known; id = :animal, node_map)

        spec_logistic = CausalTargeted.LongitudinalPPISpec(;
            outcomes,
            predictions,
            times,
            structurally_observed,
            observation = CausalTargeted.LogisticObservation([Symbol[], [:x], [:x]]),
            target = CausalTargeted.VisitMeanChange(1, 3),
            provenance = :synthetic,
        )
        binding_logistic = bind_observations(df, spec_logistic; id = :animal, node_map)

        @testset "Widget export from bindings and precomputed scenarios" begin
            payload_known = observation_payload(binding_known; method = :va_ppi_f)
            precomputed = [
                (
                    name = "Known recording",
                    binding = binding_known,
                    payload = payload_known,
                    design_summary = (; budget_mode = :expected, expected_pairs = 25),
                    method = :va_ppi_f,
                    seed = 813,
                    subjects = [sentinel_id],
                    ids = [sentinel_id],
                    influence = [1.23, -1.23],
                    metadata = Dict("csv_path" => sentinel_path_csv, "dump" => sentinel_path_home),
                ),
                (
                    name = "Logistic change",
                    binding = binding_logistic,
                    method = :wov,
                    seed = 914,
                    metadata = Dict("notes" => "Source $sentinel_path_rel"),
                ),
            ]
            html = export_observation_widget(
                precomputed;
                title = "Cohort Surveillance </script><script>alert(1)",
                seed = 813,
                method = :va_ppi_f,
            )

            # Zero sentinel leakage anywhere in HTML or embedded JSON
            for sentinel in (sentinel_id, "PRIVATE_SUBJ_", sentinel_path_csv, sentinel_path_home, sentinel_path_rel)
                @test !occursin(sentinel, html)
            end

            # Disabled live-session controls, scenario/method selectors, diagnostics headings
            @test occursin("disabled=\"disabled\"", html)
            @test occursin("Import CSV (requires live Julia session)", html)
            @test occursin("Run custom recording model (requires live Julia session)", html)
            @test occursin("data-role=\"scenario-select\"", html)
            @test occursin("data-role=\"method-select\"", html)
            @test occursin("Declared assumptions", html)
            @test occursin("Checks on these records", html)
            @test occursin("Unresolved questions", html)
            @test occursin("Reproducible Julia code", html)

            m_data = match(r"const data = (\{.*?\});\n"s, html)
            @test m_data !== nothing
            json_payload = m_data.captures[1]
            @test !occursin("</script>", lowercase(json_payload))
            parsed = Bonito.JSON.parse(json_payload)
            @test parsed["seed"] == 813
            @test parsed["requested_method"] == "va_ppi_f"
            @test haskey(parsed["package_versions"], "CausalWorkbench")
            @test haskey(parsed["package_versions"], "CausalDynamics")
            @test haskey(parsed["package_versions"], "CausalTargeted")
            @test length(parsed["scenarios"]) == 2
            sc1 = parsed["scenarios"][1]
            @test sc1["name"] == "Known recording"
            @test sc1["times"] == [0.0, 2.0, 5.0]
            @test sc1["mask_summary"]["subjects"] == n
            @test !isempty(sc1["mappings"]["node_map"])
            @test !haskey(sc1, "subjects")
            @test !haskey(sc1, "ids")
            @test !haskey(sc1, "influence")
            @test !haskey(sc1["payload"]["comparisons"]["va_ppi_f"]["result"], "ic")
            @test !haskey(sc1["payload"]["probabilities"], "values")

            # JS syntax check with node if available
            m_script = match(r"<script>\n(.*?)\n</script>"s, html)
            @test m_script !== nothing
            if Sys.which("node") !== nothing
                mktemp() do js_path, js_io
                    write(js_io, m_script.captures[1])
                    close(js_io)
                    @test success(`node --check $js_path`)
                end
            end

            # Execute exported Julia code in a clean Module and verify parity
            exported_code = sc1["julia_code"]
            @test Meta.parseall(exported_code) isa Expr
            @test occursin("CausalWorkbench", exported_code)
            @test occursin("CausalDynamics", exported_code)
            @test occursin("CausalTargeted", exported_code)
            @test occursin("seed = 813", exported_code)
            clean_mod = Module()
            Core.eval(clean_mod, :(df = $df))
            Base.include_string(clean_mod, exported_code)
            @test clean_mod.result.estimate ≈ payload_known.result.estimate
            @test clean_mod.result.se ≈ payload_known.result.se

            # Single binding & Vector of Pair inputs & write_observation_widget
            html_single = export_observation_widget(binding_known; seed = 42)
            @test occursin("cw-obs-q-", html_single)
            @test !occursin(sentinel_id, html_single)
            @test !occursin(sentinel_path_csv, html_single)

            html_pairs = export_observation_widget(["Baseline" => binding_known, "Change" => binding_logistic])
            @test occursin("Baseline", html_pairs)
            @test occursin("Change", html_pairs)

            mktemp() do out_path, io
                close(io)
                ret = write_observation_widget(out_path, ["Known" => binding_known]; seed = 17)
                @test ret == out_path
                @test isfile(out_path)
                written = read(out_path, String)
                @test occursin("cw-obs-q-", written)
                @test !occursin(sentinel_id, written)
            end

            @test_throws ArgumentError export_observation_widget(Any[])
            @test_throws ArgumentError export_observation_widget(binding_known; level = 1.5)
            @test_throws ArgumentError export_observation_widget(binding_known; correction = :bogus)
        end
    end
end
