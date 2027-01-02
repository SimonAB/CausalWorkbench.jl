# API Reference

## Module

```@docs
CausalWorkbench
```

## Temporal unrolling bridge

Studio graph nodes become `TemporalNodeSpec`s through `to_temporal_spec`. The
node metadata controls temporal support and representation, and directed edge
lags determine how occasions connect. `diagnose_longitudinal_query` also accepts
a `CausalDynamics.TemporalEffectQuery` directly and exposes `max_path_nodes = 40`
and `max_path_edges = 160` (forwarded to `DAGMakie.evaluate_query`) so
medium-sized temporal DAGs retain causal and biasing edge lists. For the core
types and indexing rules, see
[Unrolling and querying in CausalDynamics](https://simonab.github.io/CausalDynamics.jl/dev/api/time_graphs/#Unrolling-and-querying).

The `point_identifiable` and `point_adjustment` fields honour declared latent
nodes. The unrestricted graph-only calculation is exposed separately as
`unrestricted_point_identifiable` and `unrestricted_point_adjustment`.

```@docs
to_temporal_spec
from_temporal_spec
from_temporal_unrolling
unroll_state
diagnose_longitudinal_query
to_temporal_julia_code
workbench_temporal_payload
enable_temporal_feedback!
```

## Executable dynamics & counterfactual simulation

`simulate_workbench` takes a Studio `DAGState` and a horizon `T`. It returns
per-variable baseline and intervention summaries over their supported times.
With exactly one outcome selected, `ate_at_T` is the mean paired intervention
minus observational contrast at `T`, or at the single outcome node when that
node has no time index. The field is `nothing` when no such outcome node is
available. The seed governs the shared draws and `unit_idx` selects the
displayed unit. The [temporal tutorial](tutorial-temporal.md) checks this
contract with deterministic mechanisms. To combine two actions, pass for example
`intervention = [ExecutableIntervention(:shift, :A, 1, 0.5),
ExecutableIntervention(:do, :L, 2, 1.0)]` for a state containing `:A` and `:L`.
This shifts `:A` from the first transition and sets `:L` from the second.
The browser and MCP simulation payload also accepts multi-action `actions`
schedules (and falls back to top-level single-action fields when `actions` is
absent).

```@docs
NodeMechanism
ExecutableIntervention
simulate_workbench
workbench_simulation_payload
```

## Intermittent observations

```@docs
bind_observations
observation_payload
to_observation_julia_code
observation_design_summary
simulate_observation_designs
compare_observation_designs
evaluate_observation_designs_mc
export_observation_widget
write_observation_widget
```

## [Data falsification and certificate-gated estimation](@id workbench-estimation-api)

```@docs
bind_data_columns
implied_independences
test_implications
estimate_from_workbench
to_estimation_julia_code
workbench_data_payload
```

## Workbench panels & multi-editor sharing

```@docs
temporal_panel
simulation_panel
data_panel
workbench_drawer_panel
causal_workbench
SharedWorkbenchRoom
SharedWorkbenchHandle
save_room
load_room
dispatch_shared_command!
shared_workbench
share_workbench
```

## Stage-1 canvas-to-script workflow

[`causal_workbench`](@ref) launches the browser studio alongside
[`project_script_panel`](@ref), starter ecological templates
([`dag_templates`](@ref), [`dag_template`](@ref)), and live identifiability
status summaries ([`canvas_status_summary`](@ref)). Scripts exported via
[`to_project_julia_code`](@ref) and [`save_dag_script`](@ref) wrap the graph
definition between `CDCS_DAG_BEGIN` (`"# === BEGIN CDCS DAG ==="`) and
`CDCS_DAG_END` (`"# === END CDCS DAG ==="`) so re-saving preserves custom Julia
code outside the fence. [`load_workbench_file`](@ref) loads `.jl`, `.json`, and
`.tldr` files.

```@docs
dag_script_filename
to_project_julia_code
save_dag_script
load_dag_script
load_workbench_file
dag_templates
dag_template
canvas_status_summary
project_script_panel
```

## Terminal and SVG QR codes

Zero-dependency ISO/IEC 18004 Byte-mode Level L QR encoding (Versions 1–10) for
sharing `share_workbench(..., qr = :auto)` and `causal_workbench(...; qr = true)`
session URLs in the terminal and in the browser **Share link** popover.

```@docs
qr_matrix
terminal_qr
print_terminal_qr
qr_svg
```

## [Offline widget export](@id offline-widget-export)

The exporter accepts a nonempty grid of horizons in `0:20` and a nonempty grid
of finite intervention values. `:do` sets the selected exposure from baseline,
while `:shift` adds to its natural assignment under the policy. The simulation
horizon is the largest horizon in the grid. The returned string contains HTML,
the computed results and the browser code. [`write_quarto_widget`](@ref) writes
that string to a path. See [Export an offline widget](guide.md#Export-an-offline-widget)
and the live example in the [temporal tutorial](tutorial-temporal.md).

```@docs
export_quarto_widget
write_quarto_widget
```

## MCP agent bus

```@docs
WorkbenchAgentSession
mcp_tool_schemas
handle_jsonrpc
serve_mcp_stdio
```

## Joint uncertainty, policy comparison and trajectory bands

Inspect `CausalDynamics.JointUncertainty` objects with explicit interval
interpretation, available variance components, correlations, numerical
precision, approximation diagnostics and confidence-set topology.
[`compare_policies_workbench`](@ref) preserves exploratory point rankings while
showing explicitly when contrast variance cannot be calculated from marginal
inputs alone; utilities, risk preferences and automatic recommendations remain
out of scope. [`workbench_trajectory_bands`](@ref) computes pointwise and
simultaneous sup-t bands alongside paired trajectory effect uncertainty, while
keeping `DAGMakie.jl` responsible for visualisation only.

```@docs
workbench_uncertainty_summary
compare_policies_workbench
workbench_trajectory_bands
workbench_uncertainty_payload
to_uncertainty_julia_code
register_uncertainty!
```

## Experimental dynamic models

```@docs
DynamicWorkbenchSession
dynamic_model_payload
dynamic_model_command!
dynamic_model_panel
export_dynamic_widget
```
