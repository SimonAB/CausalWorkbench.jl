# CausalWorkbench.jl

**CausalWorkbench.jl** is the interactive causal modelling workbench for
*Causal Dynamics of Complex Systems*. It extends `DAGMakie.jl`'s browser
Graph Studio (`dag_studio`).

How does an intervention change a trajectory when effects carry over between
occasions? Start with [Follow an intervention through time](tutorial-temporal.md) to build
a lagged graph, check a trajectory against its equations and explore it in a
browser. The [user guide](guide.md) covers live Studio sessions and static
exports. The [API reference](api.md) specifies the model and widget interfaces.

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
- **Data Falsification & Certificate-Gated Estimation**: strict `Missing`
  refusal, QR partial-correlation Fisher-``z`` testable-implication tests with
  BH-FDR adjustment, and certificate-gated `CausalTargeted.jl` LMTP estimation.
- **Zero-Server Quarto Widgets**: self-contained interactive HTML/SVG/JS
  exports (`export_quarto_widget`, `write_quarto_widget`) for books and papers.
- **Live Multi-Editor Sharing**: shared Bonito rooms (`SharedWorkbenchRoom`)
  with automatic Tailscale Funnel / Serve integration and `?token=` access
  guards.
- **Local MCP / JSON-RPC 2.0 Agent Bus**: 16-tool command interface
  (`WorkbenchAgentSession`, `serve_mcp_stdio`) for scriptable and
  agent-assisted causal modelling.

An early draft of *Causal Dynamics of Complex Systems* uses the packages as a
pedagogical implementation.

## Quick start

```julia
using DAGMakie, CausalWorkbench, Bonito

# Start with a clean static DAG Studio and open the Temporal panel.
srv = dag_studio()
```
