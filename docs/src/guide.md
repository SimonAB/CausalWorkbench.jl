# User Guide

## Choose a live session or a static export

Use [the temporal tutorial](tutorial-temporal.md) to see both a Julia model and
its browser widget. Open a Studio session to edit a graph, change mechanisms or
run new simulations. Export a static widget for a reader who needs to explore a
defined range of horizons and interventions in a browser.

## Estimate an effect from a graph

Choose a single exposure and outcome in the observational DAG. The Workbench
checks the graphical criterion for the selected estimator before fitting. The
certificate records what follows from the graph. The data still have to support
the contrast and the estimator's nuisance models.

| `estimator` | Target and fitting method |
|:--|:--|
| `:lmtp_grid` | Cross-fitted contrast for a feasible additive treatment shift, with backdoor adjustment and a relative effective sample size check. [Díaz et al. (2023)](https://doi.org/10.1080/01621459.2021.1955691). |
| `:discrete_lmtp` | Cross-fitted static contrast between observed `treat_val` and `control_val`, with backdoor adjustment and an arm support check. [Díaz et al. (2023)](https://doi.org/10.1080/01621459.2021.1955691). |
| `:iv_2sls` | Linear 2SLS slope with HC1 standard errors. A graphical IV certificate checks relevance and exclusion on the assumed graph. The panel reports the Anderson–Rubin confidence set and withholds the ordinary interval when the first stage is weak. [Brito and Pearl (2002)](https://escholarship.org/uc/item/0gj1b2nx). |
| `:mediation` | Interventional direct, indirect and total effects of a bounded additive shift via one observed mediator. [Díaz and Hejazi (2020)](https://doi.org/10.1111/rssb.12362). |
| `:frontdoor` | One-step frontdoor estimate for one observed mediator. A binary 0/1 exposure targets the static contrast. A continuous exposure targets an average causal derivative. The Workbench requires an empty conditioning set for this route. [Pearl (1995)](https://doi.org/10.1093/biomet/82.4.669), [Fulcher et al. (2020), Theorem 1 for binary treatment](https://doi.org/10.1111/rssb.12345). |
| `:proximal_2sls` | Contrast between `treat_val` and `control_val` under a linear outcome bridge. Declare the latent confounders and supply treatment- and outcome-inducing proxies as `nce` and `nco`. Identification additionally depends on bridge existence and proxy information. See [Tchetgen Tchetgen et al. (2024)](https://doi.org/10.1214/23-STS911) for the proximal bridge framework. |

An instrument or singleton frontdoor mediator can be selected by node ID or
label. Omitting it lets the Workbench choose a graphically eligible observed
node. The example below declares the instrument explicitly. The simulated
unmeasured common cause of treatment and outcome appears as a bidirected edge.

```@example certified-iv
using CausalWorkbench, DAGMakie, DataFrames, Random

state = DAGState(; graph_kind = :dag)
z, a, y = NodeID.(("Z", "A", "Y"))
for (id, label) in zip((z, a, y), ("Instrument", "Treatment", "Outcome"))
    apply_command!(state, AddNode(id, label))
end
apply_command!(state, AddEdge(z, a))
apply_command!(state, AddEdge(a, y))
apply_command!(state, AddEdge(a, y; edge_type = Bidirected))
apply_command!(state, SetQuery(DAGQuery(exposure = [a], outcome = [y])))

rng = MersenneTwister(202)
u, Z, εa, εy = (randn(rng, 600) for _ in 1:4)
A = 0.9 .* Z .+ 0.7 .* u .+ 0.4 .* εa
Y = 2 .* A .+ 0.8 .* u .+ 0.4 .* εy
df = DataFrame(; Z, A, Y)
fit = estimate_from_workbench(state, df; estimator = :iv_2sls, instrument = :Z)
@assert fit.status === :estimated
(; fit.estimate, fit.confidence_set, fit.wald_status, fit.reason)
```

The [Anderson–Rubin test](https://doi.org/10.1111/ectj.12015) asks which
effect sizes remain compatible with the instrument. A confidence set can
contain two disjoint tails or extend without bound. The browser displays
these regions separately, adapting decimal precision when endpoints would
otherwise collapse, and displays `confidence_set_reason` when a set is
unavailable. The JSON representation uses `null` for an infinite endpoint,
`[]` for an empty set and a single `null` for an unavailable set.
A near-zero first stage can leave the point estimate undefined.

For frontdoor estimation, a numerical bound on a probability, scale or
density ratio can change the estimated score. When this happens the panel
displays the point estimate and a warning. Inspect `score_diagnostics` in
Julia for the number of affected evaluations. When exposure and mediator
are continuous, the panel also withholds ordinary intervals if the Gaussian
derivative weight lacks a second moment under the fitted model. When the
centred frontdoor influence score is constant or numerically indistinguishable
from zero relative to the outcome scale (`inference_status = :degenerate_score`),
the Workbench likewise withholds the ordinary standard error and interval and
reports the reason (`The frontdoor influence score is degenerate (zero variance). Ordinary interval withheld.`).
See the [CausalTargeted design tutorial](https://simonab.github.io/CausalTargeted.jl/dev/tutorial-designs/)
for the calculation and the separate linear model.

See [the estimation API](@ref workbench-estimation-api)
for the call signature. The browser data panel and the `estimate` MCP tool
offer the same six routes. The panel shows the fields used by the chosen
estimator. Supply `column_map` in Julia if node IDs or labels differ from
column names. Keep the certificate with the exported code to record the
graph check. Each role needs a separate column with complete observations.

## Does the intervention act through a mediator?

Suppose a change in exposure affects a biomarker and the biomarker in turn
affects a response. Select **Interventional mediation** and give the mediator
node ID. For numeric columns the example below uses a continuous biomarker.
For named states such as `"low"` and `"high"`, CausalMediation sums over the
states. Use text labels in the CSV because numerical codes imply a continuous
scale. A text column prevents the separate partial-correlation diagnostic.

```@example mediation
using CausalWorkbench, DAGMakie, DataFrames, Random
state = DAGState(; graph_kind = :dag)
a, m, y = NodeID.(("A", "M", "Y"))
for id in (a, m, y)
    apply_command!(state, AddNode(id, id.value))
end
for (u, v) in ((a, m), (m, y), (a, y))
    apply_command!(state, AddEdge(u, v))
end
apply_command!(state, SetQuery(DAGQuery(exposure = [a], outcome = [y])))
rng = MersenneTwister(103)
A = randn(rng, 600)
M = A + randn(rng, 600)
df = DataFrame(; A, M, Y = A + 2M + randn(rng, 600))
fit = estimate_from_workbench(state, df; estimator = :mediation, mediator = :M,
                              shift_delta = 0.5)
@assert fit.status === :estimated
@assert fit.te ≈ fit.nde + fit.nie
(; fit.nde, fit.nie, fit.te, fit.adjustment_cols)
```

Away from the exposure bounds an increase of 0.5 adds 0.5 directly and
another 1 through the biomarker. Sampling variation and clamping at the
first and 99th percentiles change these values. The selected query determines
which component appears in `estimate`. All three are plug-in estimates.
The field names `nde` and `nie` here denote interventional contrasts.

The Workbench requires a fully observed DAG. It includes baseline parents
of the exposure, mediator and outcome, including common causes of the last
two that a total-effect adjustment set might omit. The graph cannot establish
overlap or the adequacy of the fitted models. For treatment-induced
mediator–outcome confounding, specify the intermediate history in
[CausalMediation](https://simonab.github.io/CausalMediation.jl/dev/).

## Open a Studio session

Loading `CausalWorkbench` alongside `DAGMakie` and `Bonito` registers an
enhancer hook so `dag_studio(...)` dispatches cleanly on what you pass, while
[`causal_workbench`](@ref) adds the Stage-1 project script bar and starter
ecological templates:

| Call | Behaviour |
| --- | --- |
| `causal_workbench(; template = :recapture_selection, project = "Apodemus", name = "Recapture")` | Launches on `port = 8091` with **Analysis tools** collapsed, the live identifiability badge, starter template loader, and **Save .jl Script** bar (`apodemus_recapture.jl`, or `dag_01.jl` by default). |
| `causal_workbench("apodemus_recapture.jl")` | Loads an existing `.jl` script (preserving custom code outside `# === BEGIN/END CDCS DAG ===` when re-saved), `.json` room, or `.tldr` file (`load_workbench_file`). Pass `qr = true` to print the local URL as a terminal QR code. |
| `dag_studio()` | Opens the graph canvas with **Analysis tools** collapsed. |
| `dag_studio(state; temporal = true)` | Opens **Analysis tools** on **Time**. |
| `dag_studio(spec::TemporalDAGSpec; horizon = 3)` | Converts a `CausalDynamics.TemporalDAGSpec` via `from_temporal_spec` and opens the full workbench. |
| `dag_studio(u::TemporalUnrolling; horizon_builder = nothing)` | Opens an exact pre-unrolled `:dag` via `from_temporal_unrolling` without generic re-unrolling or fabricated mechanisms; surfaces `unmeasured_prebaseline` warnings and invokes `horizon_builder(h)` when supplied. |
| `dag_studio(state, df::DataFrame)` | Opens with data falsification and certificate-gated `CausalTargeted.jl` LMTP estimation bound to `df`. |
| `dag_studio(state; share = :funnel)` | Starts a live multi-editor room behind Tailscale Funnel with an auto-generated `?token=` URL and terminal QR code (`qr = :auto`). |

### Top bar & choosing a tool

The top bar provides:

- **Templates** dropdown to load any of the six starter ecological DAGs from
  [`dag_templates`](@ref) (`:blank`, `:confounded`, `:recapture_selection`,
  `:longitudinal`, `:mediation`, `:interference`).
- **Analysis tools** toggle (collapsed by default in `causal_workbench` and
  plain static `dag_studio()`) to show or hide the tool drawer alongside the
  canvas.
- **Go to tools ↓** button on narrow screens (when **Analysis tools** is open)
  to jump straight to the active tool tab below the canvas.
- **Share link** popover always showing the public URL (with **Copy link**,
  mobile native **Share…** when supported, an inline scannable QR code via
  [`qr_svg`](@ref), and **Save QR (PNG)** / **Save QR (SVG)**).
- **Theme** selector (`System`, `Light`, `Dark`; follows your system by default).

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

## Simulate a joint intervention schedule

In the simulation panel, use **Add action** to target another variable or to
change an existing target's policy at a later time. Each action applies a hard
intervention or an additive shift from its start time. If several actions apply
to one variable, the one with the latest start time takes effect. The last
listed action wins when their start times coincide. Remove all actions to
compare the observational regime with itself.

The trajectories and outcome contrast reflect the whole schedule under shared
exogenous draws. Expand **Julia code** to reproduce the run with the same
schedule, horizon, seed, draw count and unit index. The script includes the
graph when its metadata can be exported. If the script asks for the original
`DAGState`, assign it to `state` before running the code.
