# User Guide

## Choose a live session or a static export

Use [the temporal tutorial](tutorial-temporal.md) to see both a Julia model and
its browser widget. Open a Studio session to edit a graph, change mechanisms or
run new simulations. Export a static widget for a reader who needs to explore a
defined range of horizons and interventions in a browser.

## Open a Studio session

Loading `CausalWorkbench` alongside `DAGMakie` and `Bonito` registers an
enhancer hook so `dag_studio(...)` dispatches cleanly on what you pass:

| Call | Behaviour |
| --- | --- |
| `dag_studio()` | Opens the graph canvas with **Analysis tools** collapsed. |
| `dag_studio(state; temporal = true)` | Opens **Analysis tools** on **Time**. |
| `dag_studio(spec::TemporalDAGSpec; horizon = 3)` | Converts a `CausalDynamics.TemporalDAGSpec` via `from_temporal_spec` and opens the full workbench. |
| `dag_studio(u::TemporalUnrolling; horizon_builder = nothing)` | Opens an exact pre-unrolled `:dag` via `from_temporal_unrolling` without generic re-unrolling or fabricated mechanisms; surfaces `unmeasured_prebaseline` warnings and invokes `horizon_builder(h)` when supplied. |
| `dag_studio(state, df::DataFrame)` | Opens with data falsification and certificate-gated `CausalTargeted.jl` LMTP estimation bound to `df`. |
| `dag_studio(state; share = :funnel)` | Starts a live multi-editor room behind Tailscale Funnel with an auto-generated `?token=` URL. |

### Choose a tool

Use **Analysis tools** in the top bar to show or hide the tools alongside the
graph. The colour selector follows your system by default. On a narrow screen,
**Go to tools** moves focus below the canvas.

**Time** shows the unrolled graph. **Simulate** compares a unit under two
regimes. **Data** checks the graph against observations and opens first when
you supply a data frame. **Records** maps visits and measurements in local
sessions and stays out of shared rooms. A [dynamic model](dynamic-models.md)
opens on **Paths**.

Select a tab or use the left and right arrow keys on the tab strip. Home and
End move to the first and last available tools. Switching tabs preserves
the inputs in each panel.

### Edit temporal structure and feedback

When starting from a plain static `:dag`:

1. Switch **Analysis tools** on or off at any time without
   restarting the server.
2. If you draw a cycle, self-loop, or lagged edge (`lag >= 1`) while in `:dag`
   mode, an inline prompt offers a one-click action (**Add as lag-1 feedback**)
   that runs [`enable_temporal_feedback!`](@ref) atomically with full
   undo/redo history.
3. Removing all lagged/cyclic feedback edges automatically demotes an
   auto-promoted `:digraph` back to `:dag`, immediately restoring static
   Pearlian identification, MathML, and causal-path highlighting.

### Share a live room over Tailscale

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

See [Self-Hosted Collaborative Rooms & Tailscale](shared_rooms.md) for mode
comparisons, Tailscale setup, custom reverse proxies (`proxy_url`), and security
guidance.

## Export an offline widget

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

Embed the generated HTML in a Quarto chapter or another static HTML page. The
export computes one graph per requested horizon and one simulation per requested
intervention value. The graph slider chooses a precomputed unrolling. Every
trajectory spans the largest horizon in the export. To change the equations,
intervention onset or simulation grid, update the Julia model and export again.
See the [export contract](api.md#offline-widget-export).

## Interpret a simulated intervention

In the [temporal tutorial](tutorial-temporal.md), a hard intervention replaces
the treatment assignment from its onset onward. A shift instead adds a value to
the assignment evaluated along the policy history. Both trajectories use the
same exogenous draws. The contrast therefore describes the implications of the
specified structural model. See [Pearl (1995)](https://doi.org/10.1093/biomet/82.4.669).

To estimate a policy contrast from observations, specify the observed-data
estimand and its identification assumptions before choosing an estimator. For
treatment followed over time, treatment can change later confounders, and those
confounders can affect subsequent treatment. See [Robins (1986)](https://doi.org/10.1016/0270-0255(86)90088-6)
and the [CausalTargeted policy tutorial](https://simonab.github.io/CausalTargeted.jl/dev/tutorial-policy/)
for an introductory estimation workflow.

## Dynamic causal models

See [Dynamic causal models](dynamic-models.md) for the experimental live panel,
shared-noise comparisons and static proof records.
