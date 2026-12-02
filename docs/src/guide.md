# User Guide

## 1. One entry point: `dag_studio(...)`

Loading `CausalWorkbench` alongside `DAGMakie` and `Bonito` registers an
enhancer hook so `dag_studio(...)` dispatches cleanly on what you pass:

| Call | Behaviour |
| --- | --- |
| `dag_studio()` | Static DAG Studio with a collapsed **Temporal unrolling & simulation** toggle right above **Graph code**. |
| `dag_studio(state; temporal = true)` | Opens with the Temporal, Simulation, and Data/LMTP panels expanded. |
| `dag_studio(spec::TemporalDAGSpec; horizon = 3)` | Converts a `CausalDynamics.TemporalDAGSpec` via `from_temporal_spec` and opens the full workbench. |
| `dag_studio(state, df::DataFrame)` | Opens with data falsification and certificate-gated `CausalTargeted.jl` LMTP estimation bound to `df`. |
| `dag_studio(state; share = :funnel)` | Starts a live multi-editor room behind Tailscale Funnel with an auto-generated `?token=` URL. |

## 2. Live temporal toggle & feedback promotion

When starting from a plain static `:dag`:

1. Flip **Temporal unrolling & simulation** on or off at any time without
   restarting the server.
2. If you draw a cycle, self-loop, or lagged edge (`lag >= 1`) while in `:dag`
   mode, an inline prompt offers a one-click action (**Add as lag-1 feedback**)
   that runs [`enable_temporal_feedback!`](@ref) atomically with full
   undo/redo history.
3. Removing all lagged/cyclic feedback edges automatically demotes an
   auto-promoted `:digraph` back to `:dag`, immediately restoring static
   Pearlian identification, MathML, and causal-path highlighting.

## 3. Sharing a live room over Tailscale

```julia
using DAGMakie, CausalWorkbench, Bonito

room = dag_studio(
    state;
    share = :funnel,                 # :funnel (public HTTPS), :serve (tailnet only), or :local
    token = :auto,                   # generates a ?token= secret (or pass a custom string)
    persist_path = "lab_room.json",  # auto-saved on every edit and reloaded on restart
)
println(room.url)

# Stops both the Julia Bonito server and `tailscale funnel --https=443 off`:
close(room)
```

## 4. Exporting zero-server Quarto widgets

```julia
using CausalWorkbench

write_quarto_widget(
    "host_parasite_widget.html",
    state;
    horizons = 0:4,
    deltas = [-1.0, 0.0, 1.0],
    title = "Host–Parasite Feedback",
)
```

Embed the generated HTML directly in Quarto chapters with no running Julia
server required.
