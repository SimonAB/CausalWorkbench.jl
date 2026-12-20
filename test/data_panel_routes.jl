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

@testset "Confidence-set parity across Julia, MCP, and data_panel.js" begin
    iv_dag = DAGState(; graph_kind = :dag)
    for id in ("Z", "A", "Y")
        apply_command!(iv_dag, AddNode(NodeID(id), id))
    end
    apply_command!(iv_dag, AddEdge(NodeID("Z"), NodeID("A")))
    apply_command!(iv_dag, AddEdge(NodeID("A"), NodeID("Y")))
    apply_command!(iv_dag, AddEdge(NodeID("A"), NodeID("Y"); edge_type = Bidirected))
    apply_command!(iv_dag, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

    # 1. Real IV data yielding an unbounded all-real Anderson–Rubin set
    all_real_df = DataFrame(
        Z = repeat([-1.0, -1.0, 1.0, 1.0], 30),
        A = repeat([-1.0, 1.0, -1.0, 1.0], 30),
        Y = repeat([-1.0, 1.0, -1.0, 1.0], 30) .+ 0.1 .* repeat([-1.0, 1.0, -1.0, 1.0], 30),
    )
    fit_all_real = estimate_from_workbench(iv_dag, all_real_df; estimator = :iv_2sls, instrument = :Z)
    @test fit_all_real.status === :estimated
    @test fit_all_real.wald_status === :unavailable
    @test fit_all_real.confidence_set == [(-Inf, Inf)]
    @test fit_all_real.confidence_set_reason === nothing

    panel_all_real = Bonito.JSON.parse(Bonito.JSON.json(
        workbench_data_payload(iv_dag, all_real_df; estimator = :iv_2sls, instrument = :Z),
    ))
    mcp_all_real = Bonito.JSON.parse(handle_jsonrpc(
        WorkbenchAgentSession(iv_dag; data = all_real_df),
        Bonito.JSON.json((;
            jsonrpc = "2.0",
            id = 1,
            method = "tools/call",
            params = Dict("name" => "estimate", "arguments" => Dict("estimator" => "iv_2sls", "instrument" => "Z")),
        )),
    ))["result"]["structuredContent"]

    for field in ("status", "estimator", "confidence_set", "confidence_set_method",
                  "confidence_level", "confidence_set_reason", "wald_status", "inference_status")
        @test panel_all_real["estimation"][field] == mcp_all_real[field]
    end
    @test panel_all_real["estimation"]["confidence_set"] == Any[Any[nothing, nothing]]

    # 1b. Real IV data yielding disjoint tails across Julia, panel JSON, MCP JSON, and data_panel.js
    disjoint_df = DataFrame(
        Z = repeat([-1.0, -1.0, 1.0, 1.0], 30),
        A = repeat([-1.0, 1.0, -1.0, 1.0], 30),
    )
    disjoint_df.Y = disjoint_df.Z .+ 2.0 .* disjoint_df.A .+ 0.2 .* disjoint_df.Z .* disjoint_df.A
    fit_disjoint_real = estimate_from_workbench(iv_dag, disjoint_df; estimator = :iv_2sls, instrument = :Z)
    @test fit_disjoint_real.status === :estimated
    @test fit_disjoint_real.wald_status === :unavailable
    @test length(fit_disjoint_real.confidence_set) == 2
    @test fit_disjoint_real.confidence_set[1][1] == -Inf && fit_disjoint_real.confidence_set[2][2] == Inf

    panel_disjoint_real = Bonito.JSON.parse(Bonito.JSON.json(
        workbench_data_payload(iv_dag, disjoint_df; estimator = :iv_2sls, instrument = :Z),
    ))
    mcp_disjoint_real = Bonito.JSON.parse(handle_jsonrpc(
        WorkbenchAgentSession(iv_dag; data = disjoint_df),
        Bonito.JSON.json((;
            jsonrpc = "2.0",
            id = 2,
            method = "tools/call",
            params = Dict("name" => "estimate", "arguments" => Dict("estimator" => "iv_2sls", "instrument" => "Z")),
        )),
    ))["result"]["structuredContent"]
    for field in ("status", "estimator", "confidence_set", "confidence_set_method",
                  "confidence_level", "confidence_set_reason", "wald_status", "inference_status")
        @test panel_disjoint_real["estimation"][field] == mcp_disjoint_real[field]
    end

    # 2. _workbench_uncertainty parity for disjoint tails, empty, unbounded, and unavailable sets
    disjoint_est = (;
        confidence_set = [(-Inf, 0.00001), (0.00002, Inf)],
        confidence_set_method = :anderson_rubin_hc1,
        confidence_level = 0.95,
        wald_status = :weak_instrument,
    )
    empty_est = (;
        confidence_set = Tuple{Float64, Float64}[],
        confidence_set_method = :anderson_rubin_hc1,
        confidence_level = 0.95,
        wald_status = :available,
    )
    unbounded_est = (;
        confidence_set = [(-Inf, Inf)],
        confidence_set_method = :anderson_rubin_hc1,
        confidence_level = 0.95,
        wald_status = :unavailable,
    )
    unavailable_est = (;
        confidence_set = nothing,
        confidence_set_method = nothing,
        confidence_level = nothing,
        confidence_set_reason = "Update CausalTargeted for Anderson–Rubin inference.",
        wald_status = :unavailable,
    )

    u_disjoint = CausalWorkbench._workbench_uncertainty(disjoint_est)
    @test u_disjoint.confidence_set == [(nothing, 0.00001), (0.00002, nothing)]
    @test u_disjoint.confidence_set_reason === nothing
    @test Bonito.JSON.parse(Bonito.JSON.json(u_disjoint))["confidence_set"] ==
          Any[Any[nothing, 0.00001], Any[0.00002, nothing]]

    u_empty = CausalWorkbench._workbench_uncertainty(empty_est)
    @test isempty(u_empty.confidence_set)
    @test Bonito.JSON.parse(Bonito.JSON.json(u_empty))["confidence_set"] == Any[]

    u_unbounded = CausalWorkbench._workbench_uncertainty(unbounded_est)
    @test u_unbounded.confidence_set == [(nothing, nothing)]
    @test Bonito.JSON.parse(Bonito.JSON.json(u_unbounded))["confidence_set"] == Any[Any[nothing, nothing]]

    u_unavailable = CausalWorkbench._workbench_uncertainty(unavailable_est)
    @test u_unavailable.confidence_set === nothing
    @test u_unavailable.confidence_set_reason == "Update CausalTargeted for Anderson–Rubin inference."
    j_unavailable = Bonito.JSON.parse(Bonito.JSON.json(u_unavailable))
    @test j_unavailable["confidence_set"] === nothing
    @test j_unavailable["confidence_set_reason"] == "Update CausalTargeted for Anderson–Rubin inference."

    @test_throws ArgumentError CausalWorkbench._workbench_uncertainty((; confidence_set = [(NaN, 1.0)]))
    @test_throws ArgumentError CausalWorkbench._workbench_uncertainty((; confidence_set = [(Inf, 1.0)]))
    @test_throws ArgumentError CausalWorkbench._workbench_uncertainty((; confidence_set = [(0.0, -Inf)]))
    @test_throws ArgumentError CausalWorkbench._workbench_uncertainty((; confidence_set = [(2.0, 1.0)]))

    # 3. Single-process Node.js DOM verification of data_panel.js and syntax check of data_panel.html
    if Sys.which("node") !== nothing
        data_panel_js = joinpath(dirname(@__DIR__), "assets", "data_panel.js")
        data_panel_html = joinpath(dirname(@__DIR__), "test", "data_panel.html")

        html_src = read(data_panel_html, String)
        m_script = match(r"<script>\n(.*?)\n</script>"s, html_src)
        @test m_script !== nothing

        base_wire = Dict{String, Any}(
            "has_data" => true,
            "falsification" => Dict("falsified" => false, "n_tested" => 0, "n_violated" => 0, "n" => 120, "alpha" => 0.05, "tests" => Any[]),
            "falsification_error" => nothing,
            "error" => nothing,
        )
        base_est = Dict{String, Any}(
            "status" => "estimated",
            "estimator" => "iv_2sls",
            "strategy" => "instrumental_variable",
            "missing_nodes" => String[],
            "adjustment_cols" => String[],
            "shift_delta" => nothing,
            "estimate" => nothing,
            "se" => nothing,
            "ci_low" => nothing,
            "ci_high" => nothing,
            "wald_status" => "unavailable",
            "inference_status" => "available",
            "confidence_set_method" => "anderson_rubin_hc1",
            "confidence_level" => 0.95,
            "confidence_set_reason" => nothing,
            "relative_ess" => nothing,
            "positivity_warning" => false,
            "reason" => "No unique 2SLS estimate. Use the Anderson–Rubin confidence set. The Wald interval is withheld.",
            "code" => "result = run_iv_estimator(df, :Y, :A, :Z)",
        )

        disjoint_payload = Bonito.JSON.json(merge(base_wire, Dict(
            "estimation" => merge(base_est, Dict("confidence_set" => Any[Any[nothing, 0.00001], Any[0.00002, nothing]])),
        )))
        narrow_payload = Bonito.JSON.json(merge(base_wire, Dict(
            "estimation" => merge(base_est, Dict(
                "estimate" => 1.000015,
                "se" => 0.00001,
                "ci_low" => 1.00001,
                "ci_high" => 1.00002,
                "wald_status" => "available",
                "confidence_set" => Any[Any[nothing, 1.00001], Any[1.00002, nothing]],
            )),
        )))
        adjacent_three_payload = Bonito.JSON.json(merge(base_wire, Dict(
            "estimation" => merge(base_est, Dict(
                "confidence_set" => Any[Any[1e12, 1e12 + 0.0001220703125], Any[1e12 + 0.004, 2e12]],
            )),
        )))
        empty_payload = Bonito.JSON.json(merge(base_wire, Dict(
            "estimation" => merge(base_est, Dict("confidence_set" => Any[])),
        )))
        unbounded_panel_payload = Bonito.JSON.json(panel_all_real)
        unbounded_mcp_payload = Bonito.JSON.json(merge(base_wire, Dict("estimation" => mcp_all_real)))
        disjoint_real_panel_payload = Bonito.JSON.json(panel_disjoint_real)
        disjoint_real_mcp_payload = Bonito.JSON.json(merge(base_wire, Dict("estimation" => mcp_disjoint_real)))
        unavailable_payload = Bonito.JSON.json(merge(base_wire, Dict(
            "estimation" => merge(base_est, Dict(
                "confidence_set" => nothing,
                "confidence_set_method" => nothing,
                "confidence_level" => nothing,
                "confidence_set_reason" => "Update CausalTargeted for Anderson–Rubin inference.",
                "reason" => "No unique 2SLS estimate. Wald interval withheld. Update CausalTargeted for Anderson–Rubin inference.",
            )),
        )))
        non_iv_payload = Bonito.JSON.json(merge(base_wire, Dict(
            "estimation" => merge(base_est, Dict(
                "estimator" => "lmtp_grid",
                "strategy" => "backdoor",
                "shift_delta" => 0.5,
                "estimate" => 0.75,
                "se" => 0.1,
                "ci_low" => 0.55,
                "ci_high" => 0.95,
                "wald_status" => nothing,
                "confidence_set" => nothing,
                "confidence_set_method" => nothing,
                "confidence_level" => nothing,
                "confidence_set_reason" => nothing,
                "reason" => "Estimated under validated backdoor certificate.",
            )),
        )))

        driver = """
        const fs = require("fs");
        const vm = require("vm");
        const assert = (cond, msg) => { if (!cond) throw new Error(msg); };
        function makeEl(tag) {
            const el = {
                tagName: tag.toUpperCase(),
                children: [],
                className: "",
                hidden: false,
                disabled: false,
                value: "",
                _text: "",
                attributes: {},
                classList: { add(...cls) { el.className = [el.className, ...cls].filter(Boolean).join(" "); } },
                append(...items) {
                    for (const item of items) {
                        el.children.push(typeof item === "string" ? { textContent: item, children: [] } : item);
                    }
                },
                replaceChildren(...items) { el.children = []; el.append(...items); },
                setAttribute(k, v) { el.attributes[k] = String(v); },
                addEventListener() {},
                reportValidity() { return true; },
                get textContent() {
                    return el.children.length ? el.children.map(c => c.textContent).join("\\n") : el._text;
                },
                set textContent(v) { el._text = v === undefined || v === null ? "" : String(v); el.children = []; },
            };
            return el;
        }
        global.document = { createElement: makeEl };
        vm.runInThisContext(fs.readFileSync(process.argv[2], "utf8"), { filename: "data_panel.js" });
        new vm.Script(fs.readFileSync(process.argv[4], "utf8"), { filename: "data_panel.html" });
        const payloads = JSON.parse(fs.readFileSync(process.argv[3], "utf8"));
        const host = makeEl("div");
        let publish;
        mountDataPanel(host, { notify() {} }, {
            value: JSON.stringify({ has_data: false, falsification: null, estimation: null, error: null }),
            on(fn) { publish = fn; },
        });
        const estBox = () => host.children[5];

        publish(payloads.disjoint);
        const disjointText = estBox().textContent;
        assert(disjointText.includes("95% Anderson–Rubin set (−∞, 0.00001] ∪ [0.00002, +∞)"),
            "Disjoint gap hidden: " + disjointText);
        assert(!disjointText.includes("0.0000]") && !disjointText.includes("[0.0000,"),
            "Disjoint endpoints collapsed to 4 decimals: " + disjointText);

        publish(payloads.narrow);
        const narrowText = estBox().textContent;
        assert(narrowText.includes("95% CI [1.00001, 1.00002]"),
            "Narrow Wald CI endpoints collapsed: " + narrowText);
        assert(narrowText.includes("(−∞, 1.00001] ∪ [1.00002, +∞)"),
            "Disjoint tails near 1.0 collapsed: " + narrowText);

        publish(payloads.adjacent_three);
        const adjText = estBox().textContent;
        assert(adjText.includes("[" + (1e12).toPrecision(17) + ", " + (1e12 + 0.0001220703125).toPrecision(17) + "]"),
            "Three-value formatDistinct downgraded precision: " + adjText);

        publish(payloads.empty);
        assert(estBox().textContent.includes("95% Anderson–Rubin set ∅ (all candidates rejected)"),
            "Empty set mismatch: " + estBox().textContent);

        publish(payloads.unbounded_panel);
        const panelUnboundedText = estBox().textContent;
        assert(panelUnboundedText.includes("95% Anderson–Rubin set (−∞, +∞)"),
            "Panel unbounded set mismatch: " + panelUnboundedText);

        publish(payloads.unbounded_mcp);
        assert(estBox().textContent === panelUnboundedText,
            "MCP vs panel unbounded mismatch");

        publish(payloads.disjoint_real_panel);
        const realDisjointText = estBox().textContent;
        assert(realDisjointText.includes("95% Anderson–Rubin set (−∞, ") && realDisjointText.includes("] ∪ ["),
            "Live disjoint tails mismatch: " + realDisjointText);
        publish(payloads.disjoint_real_mcp);
        assert(estBox().textContent === realDisjointText,
            "MCP vs panel disjoint tails mismatch");

        publish(payloads.unavailable);
        const unavailableText = estBox().textContent;
        assert(estBox().className.includes("cw-diag-warn"), "Unavailable set missing warn class");
        assert(unavailableText.includes("Anderson–Rubin set unavailable: Update CausalTargeted for Anderson–Rubin inference."),
            "Unavailable set reason mismatch: " + unavailableText);
        assert(unavailableText.split("Update CausalTargeted for Anderson–Rubin inference.").length === 2,
            "Duplicate cs_reason in unavailable display: " + unavailableText);

        publish(payloads.non_iv);
        assert(!estBox().textContent.includes("Anderson–Rubin"),
            "Unexpected Anderson–Rubin status for non-IV estimator: " + estBox().textContent);
        """

        mktempdir() do tmpdir
            driver_path = joinpath(tmpdir, "driver.js")
            payloads_path = joinpath(tmpdir, "payloads.json")
            html_script_path = joinpath(tmpdir, "html_test.js")
            write(driver_path, driver)
            write(html_script_path, m_script.captures[1])
            write(payloads_path, Bonito.JSON.json(Dict(
                "disjoint" => disjoint_payload,
                "narrow" => narrow_payload,
                "adjacent_three" => adjacent_three_payload,
                "empty" => empty_payload,
                "unbounded_panel" => unbounded_panel_payload,
                "unbounded_mcp" => unbounded_mcp_payload,
                "disjoint_real_panel" => disjoint_real_panel_payload,
                "disjoint_real_mcp" => disjoint_real_mcp_payload,
                "unavailable" => unavailable_payload,
                "non_iv" => non_iv_payload,
            )))
            @test success(`node $driver_path $data_panel_js $payloads_path $html_script_path`)
        end
    end
end
