# CausalWorkbench.jl

```@raw html
<div class="cdcs-suite-banner">
  <div class="cdcs-suite-top">
    <span class="cdcs-suite-kicker">CDCS Suite · Julia General Registry</span>
    <div class="cdcs-badges">
      <span class="cdcs-badge cdcs-badge-interactive">Interactive</span>
      <span class="cdcs-badge cdcs-badge-structural">Structural</span>
      <span class="cdcs-badge cdcs-badge-dynamical">Dynamical</span>
      <span class="cdcs-badge cdcs-badge-observable">Observable</span>
    </div>
  </div>
  <p><strong>CausalWorkbench.jl</strong> is part of the <a href="https://simonab.github.io/cdcs/">CDCS</a> suite of Julia packages for causal inference in dynamical and complex systems. It extends <code>DAGMakie.jl</code>'s browser Graph Studio (<code>dag_studio</code>) with temporal unrolling, shared-<code>U</code> simulation, six estimation routes, Quarto widgets, and an MCP agent bus.</p>
  <div class="cdcs-suite-links">
    <a class="cdcs-suite-portal" href="https://simonab.github.io/cdcs/">CDCS Portal →</a>
    <a href="https://simonab.github.io/CausalDynamics.jl/dev/">CausalDynamics.jl</a>
    <a href="https://simonab.github.io/CausalTargeted.jl/dev/">CausalTargeted.jl</a>
    <a href="https://simonab.github.io/CausalMediation.jl/dev/">CausalMediation.jl</a>
    <a href="https://simonab.github.io/DAGMakie.jl/dev/">DAGMakie.jl</a>
    <a href="https://simonab.github.io/causal-dynamics-book/">CDCS Book</a>
  </div>
</div>

<div class="cdcs-install-box">
  <div class="cdcs-install-header"><span>Julia REPL · Install</span><span>Julia 1.13+</span></div>
  <pre><code>using Pkg; Pkg.add("CausalWorkbench")</code></pre>
</div>
```

```@raw html
<div class="cdcs-card-grid">
  <div class="cdcs-card">
    <span class="cdcs-card-kicker">Tutorial</span>
    <div class="cdcs-card-title">Follow an intervention through time</div>
```

Build a lagged graph, check a trajectory against its equations, and explore it live in a browser.

[Start the tutorial →](tutorial-temporal.md)

```@raw html
  </div>
  <div class="cdcs-card">
    <span class="cdcs-card-kicker">User Guide</span>
    <div class="cdcs-card-title">Live Studio &amp; Quarto exports</div>
```

Configure live browser sessions, shared rooms, estimation routes, and self-contained HTML widgets.

[Read the user guide →](guide.md)

```@raw html
  </div>
  <div class="cdcs-card">
    <span class="cdcs-card-kicker">Reference</span>
    <div class="cdcs-card-title">API &amp; Observations</div>
```

Inspect the [API reference](api.md) and [Observation &amp; Measurement](observations.md) workflows.

```@raw html
  </div>
</div>
```

## Role in the CDCS strata

`CausalWorkbench.jl` serves as the **cross-stratum interactive lens** over the CDCS ecosystem. Inside a single `dag_studio(...)` session, it unites **Structural** `@dag` editing and d-separation falsification, **Dynamical** temporal unrolling and shared-`U` trajectory sparklines, and **Observable** certificate-gated LMTP estimation. When inspecting pre-unrolled temporal graphs, it preserves the exact unrolled structure rather than re-unrolling generically and surfaces `unmeasured_prebaseline` warnings alongside the graph. For the conceptual treatment of strata and Pearl's causal hierarchy, see [*Causal Dynamics of Complex Systems*](https://simonab.github.io/causal-dynamics-book/) and the [Strata × PCH × Packages](https://github.com/SimonAB/causal-dynamics-book/blob/main/packages/DESIGN_PRINCIPLES.md#strata--pch--packages) map.

## Workbench capabilities

The workbench provides:

- **Live Temporal Unrolling** (`CausalDynamics.jl` bridge): interactive
  horizon scrubber (``t = 0 \dots T``), orthogonal temporal metadata
  (`temporal_support`, `value_representation`, `referent_id`), longitudinal
  feedback diagnostics, and live one-click promotion from static `:dag` to
  `:digraph` feedback graphs.
- **Executable Dynamics & Shared-``U`` Counterfactuals**: structural equations
  (`NodeMechanism`), hard `do(·)` and LMTP shift interventions
  (`ExecutableIntervention`), non-descendant invariance, and Tufte
  small-multiple sparklines.
- **[Observation & Measurement](observations.md)** links a selected animal to the graph, compares descriptive VA-PPI estimates and shows how each record contributes.
- **Data Falsification & Certificate-Gated Estimation**: strict `Missing`
  refusal, QR partial-correlation Fisher-``z`` testable-implication tests with
  BH-FDR adjustment, and certificate-gated `CausalTargeted.jl` LMTP estimation.
- **Zero-Server Quarto Widgets**: self-contained interactive HTML/SVG/JS
  exports (`export_quarto_widget`, `write_quarto_widget`) for books and papers.
- **Stage-1 Canvas-to-Script Workflow**: launch from a starter ecological
  template or existing `.jl`, `.json`, or `.tldr` file (`causal_workbench`,
  `dag_templates`, `load_workbench_file`), inspect live identifiability
  status (`canvas_status_summary`), and save standalone Julia scripts
  (`save_dag_script`, `to_project_julia_code`) that preserve hand-written code
  outside the `# === BEGIN/END CDCS DAG ===` fence.
- **Live Multi-Editor Sharing & QR Codes**: shared Bonito rooms (`SharedWorkbenchRoom`)
  with automatic Tailscale Funnel / Serve integration, `?token=` access
  guards, a browser **Share link** popover (copy, native share, inline QR,
  PNG/SVG download), and zero-dependency terminal QR printing
  (`print_terminal_qr`, `qr = :auto` in `share_workbench`).
- **Local MCP / JSON-RPC 2.0 Agent Bus**: 16-tool command interface
  (`WorkbenchAgentSession`, `serve_mcp_stdio`) for scriptable and
  agent-assisted causal modelling.

An early draft of *Causal Dynamics of Complex Systems* uses the packages as a
pedagogical implementation.

## Quick start

```julia
using DAGMakie, CausalWorkbench, Bonito

# Launch the Stage-1 workbench with starter templates and fenced .jl script export:
srv = causal_workbench(; template = :recapture_selection, project = "Apodemus", name = "Recapture")

# Or start directly with a clean static DAG Studio:
# srv = dag_studio()
```
