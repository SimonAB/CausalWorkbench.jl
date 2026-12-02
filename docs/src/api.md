# API Reference

## Module

```@docs
CausalWorkbench
```

## Temporal unrolling bridge

```@docs
to_temporal_spec
from_temporal_spec
unroll_state
diagnose_longitudinal_query
to_temporal_julia_code
workbench_temporal_payload
enable_temporal_feedback!
```

## Executable dynamics & counterfactual simulation

```@docs
NodeMechanism
ExecutableIntervention
simulate_workbench
workbench_simulation_payload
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

## Zero-server Quarto export & MCP agent bus

```@docs
export_quarto_widget
write_quarto_widget
WorkbenchAgentSession
mcp_tool_schemas
handle_jsonrpc
serve_mcp_stdio
```
