# SPDX-License-Identifier: MIT

import CausalTargeted

@testset "Read-only MCP observation operations" begin
    # Backward compatibility of WorkbenchAgentSession constructors
    s_empty = WorkbenchAgentSession()
    @test s_empty.data === nothing
    @test s_empty.observation_binding === nothing

    # Tool schemas include observation_support and observation_estimate
    schemas = mcp_tool_schemas()
    schema_names = Set(s.name for s in schemas)
    @test "observation_support" in schema_names
    @test "observation_estimate" in schema_names

    # Clean JSON-RPC error when no observation_binding is attached
    for tool_name in ("observation_support", "observation_estimate")
        resp = Bonito.JSON.parse(handle_jsonrpc(
            s_empty,
            Bonito.JSON.json((;
                jsonrpc = "2.0",
                id = 1,
                method = "tools/call",
                params = Dict("name" => tool_name, "arguments" => Dict()),
            )),
        ))
        @test haskey(resp, "error")
        @test resp["error"]["code"] == -32602
        @test occursin("observation_binding", resp["error"]["message"])
    end

    n = 36
    rng = MersenneTwister(512)
    x = collect(range(-1.0, 1.0; length = n))
    r1 = .!iszero.((1:n) .% 3)
    r2 = .!iszero.((1:n) .% 4)
    times = [0.0, 1.0, 3.0]
    outcomes = [:y0, :y1, :y2]
    predictions = [:score0, :score1, :score2]
    structurally_observed = [1]

    sentinel_id = "PRIVATE_SUBJECT_SENTINEL_991"
    sentinel_path = "/private/apodemus/secret_cohort.csv"
    df = DataFrame(
        animal = [i == 1 ? sentinel_id : "PRIVATE_ANIMAL_$i" for i in 1:n],
        x = x,
        secret_file = fill(sentinel_path, n),
        y0 = Int.(isodd.(1:n)),
        y1 = [r1[i] ? Int(i % 5 < 2) : missing for i in 1:n],
        y2 = [r2[i] ? Int(i % 7 < 3) : missing for i in 1:n],
        score0 = 0.5 .+ 0.15 .* x,
        score1 = 0.4 .+ 0.20 .* x,
        score2 = 0.4 .+ 0.12 .* cos.(1:n),
        p0 = ones(n),
        p1 = 0.65 .+ 0.10 .* x,
        p2 = fill(0.75, n),
    )
    node_map = Dict{Tuple{NodeID, Float64}, Symbol}(
        (NodeID("outcome"), t) => c for (t, c) in zip(times, outcomes)
    )
    for (t, c) in zip(times, predictions)
        node_map[(NodeID("analysis:prediction"), t)] = c
    end

    # Record-only binding works for observation_support and returns structured message for observation_estimate
    record_only = bind_observations(df; id = :animal, node_map, times, outcomes, predictions, structurally_observed)
    sess_rec = WorkbenchAgentSession(; observation_binding = record_only)
    sup_rec_raw = handle_jsonrpc(sess_rec, Bonito.JSON.json((;
        jsonrpc = "2.0", id = 2, method = "tools/call",
        params = Dict("name" => "observation_support", "arguments" => Dict()),
    )))
    @test !occursin(sentinel_id, sup_rec_raw)
    @test !occursin(sentinel_path, sup_rec_raw)
    @test !occursin("PRIVATE_ANIMAL_", sup_rec_raw)
    sup_rec = Bonito.JSON.parse(sup_rec_raw)["result"]["structuredContent"]
    @test sup_rec["estimation_available"] == false
    @test sup_rec["mask_summary"]["subjects"] == n
    @test sup_rec["mask_summary"]["recorded"] == [n, count(r1), count(r2)]

    if isdefined(CausalTargeted, :LongitudinalPPISpec)
        spec = CausalTargeted.LongitudinalPPISpec(;
            outcomes,
            predictions,
            times,
            structurally_observed,
            observation = CausalTargeted.KnownObservation([:p0, :p1, :p2]),
            target = CausalTargeted.VisitMeanChange(1, 3),
            provenance = :synthetic,
        )
        bound = bind_observations(df, spec; id = :animal, node_map)
        session = WorkbenchAgentSession(DAGState(; graph_kind = :digraph); data = df, observation_binding = bound)

        # tools/list includes both observation tools
        list_resp = Bonito.JSON.parse(handle_jsonrpc(
            session,
            Bonito.JSON.json((; jsonrpc = "2.0", id = 10, method = "tools/list", params = Dict())),
        ))
        listed_names = Set(t["name"] for t in list_resp["result"]["tools"])
        @test "observation_support" in listed_names
        @test "observation_estimate" in listed_names

        # observation_support
        sup_raw = handle_jsonrpc(session, Bonito.JSON.json((;
            jsonrpc = "2.0", id = 11, method = "tools/call",
            params = Dict("name" => "observation_support", "arguments" => Dict()),
        )))
        for s in (sentinel_id, "PRIVATE_ANIMAL_", sentinel_path)
            @test !occursin(s, sup_raw)
        end
        sup_resp = Bonito.JSON.parse(sup_raw)
        @test !haskey(sup_resp, "error")
        sup = sup_resp["result"]["structuredContent"]
        @test sup["estimation_available"] == true
        @test sup["times"] == times
        @test sup["mask_summary"]["subjects"] == n
        @test sup["mask_summary"]["recorded"] == [n, count(r1), count(r2)]
        @test !haskey(sup["probabilities"], "values")
        @test sup["probabilities"]["source"] == "known"
        @test length(sup["probabilities"]["ranges"]) == 3
        @test sup["eligibility"]["subjects"] == n
        @test sup["eligibility"]["observed_counts"] == [n, count(r1), count(r2)]
        @test !haskey(sup, "ids")
        @test !haskey(sup, "data")

        # observation_estimate parity + privacy
        est_raw = handle_jsonrpc(session, Bonito.JSON.json((;
            jsonrpc = "2.0", id = 12, method = "tools/call",
            params = Dict(
                "name" => "observation_estimate",
                "arguments" => Dict("method" => "va_ppi_f", "level" => 0.90, "correction" => "df"),
            ),
        )))
        for s in (sentinel_id, "PRIVATE_ANIMAL_", sentinel_path)
            @test !occursin(s, est_raw)
        end
        est_resp = Bonito.JSON.parse(est_raw)
        @test !haskey(est_resp, "error")
        est = est_resp["result"]["structuredContent"]
        live = observation_payload(bound; method = :va_ppi_f, level = 0.90, correction = :df)

        @test est["method"] == "va_ppi_f"
        @test est["level"] ≈ 0.90
        @test est["correction"] == "df"
        @test est["result"]["estimate"] ≈ live.result.estimate
        @test est["result"]["se"] ≈ live.result.se
        @test est["result"]["ci_lower"] ≈ live.result.ci_lower
        @test est["result"]["ci_upper"] ≈ live.result.ci_upper
        @test !haskey(est["result"], "ic")
        @test !haskey(est["result"], "influence")
        @test !haskey(est["comparisons"]["wov"]["result"], "ic")
        @test !haskey(est["comparisons"]["va_ppi_f"]["result"], "ic")
        @test !haskey(est["comparisons"]["va_ppi_m"]["result"], "ic")
        @test !haskey(est["probabilities"], "values")
        @test est["eligibility"]["subjects"] == n
        @test est["diagnostics"]["checks"]["subjects"] == n

        # Invalid arguments return JSON-RPC -32602
        bad_resp = Bonito.JSON.parse(handle_jsonrpc(session, Bonito.JSON.json((;
            jsonrpc = "2.0", id = 13, method = "tools/call",
            params = Dict("name" => "observation_estimate", "arguments" => Dict("method" => "invalid_method")),
        ))))
        @test haskey(bad_resp, "error")
        @test bad_resp["error"]["code"] == -32602
    end
end
