# API Reference

## Module

```@docs
CausalWorkbench
```

## Temporal unrolling bridge

Studio graph nodes become `TemporalNodeSpec`s through `to_temporal_spec`. The
node metadata controls temporal support and representation, and directed edge
lags determine how occasions connect. For the core types and indexing rules,
see [Unrolling and querying in CausalDynamics](https://simonab.github.io/CausalDynamics.jl/dev/api/time_graphs/#Unrolling-and-querying).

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
contract with deterministic mechanisms.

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
```

## Data falsification & certificate-gated estimation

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

## Experimental dynamic models

```@docs
DynamicWorkbenchSession
dynamic_model_payload
dynamic_model_command!
dynamic_model_panel
export_dynamic_widget
```
