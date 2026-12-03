# CausalWorkbench.jl

Interactive causal modelling workbench for [*Causal Dynamics of Complex Systems*](https://simonab.github.io/causal-dynamics-book/), mounting `DAGMakie.jl`'s browser DAG Studio beside `CausalDynamics.jl` temporal unrolling and longitudinal identification diagnostics.

## Capabilities (Phases 2–4)

- **Temporal unrolling & Time-Scrubber (`unroll_state`, `temporal_panel`):**
  exposes `CausalDynamics.jl` orthogonal temporal fields (`temporal_support`,
  `value_representation`, `ReferentSpec`, edge lags), animates rolled feedback
  graphs over `t = 0..T` with obstacle-avoiding Bézier routing, highlights
  treatment–confounder feedback, and exports runnable `CausalDynamics` +
  `dagplot_temporal` Julia code.
- **Executable dynamics & shared-`U` counterfactuals (`NodeMechanism`,
  `ExecutableIntervention`, `simulate_workbench`, `simulation_panel`):**
  deterministic topological simulation (`:linear`, `:tanh`, `:softplus` links)
  supporting observational baselines, hard `do(X_t = v)` interventions, and
  LMTP additive shifts (`X_t + δ`), rendered as per-variable Tufte sparklines
  with strict non-descendant invariance badges and unit-level counterfactuals.
- **Data falsification & certified LMTP estimation (`bind_data_columns`,
  `implied_independences`, `test_implications`, `estimate_from_workbench`,
  `data_panel`):** CSV upload or `data = df` binding (refusing silent
  `Missing` → `Float64` coercion), automated Fisher-z partial-correlation
  testing of all implied d-separations with Benjamini–Hochberg FDR adjustment,
  and certificate-gated `CausalTargeted.jl` LMTP estimation with
  `screen_feasible_additive_shifts` relative-ESS positivity warnings and
  runnable Julia code export.
- **Zero-server Quarto widgets (`export_quarto_widget`, `write_quarto_widget`):**
  exports self-contained, zero-CDN HTML/SVG/JS widgets with precomputed
  unrollings and sparklines across horizon and shift grids for offline CDCS
  chapters.
- **Agent-native JSON-RPC 2.0 / MCP command bus (`WorkbenchAgentSession`,
  `mcp_tool_schemas`, `handle_jsonrpc`, `serve_mcp_stdio`):** exposes all 16
  validated graph, identification, temporal, simulation, falsification, and
  estimation tools over local stdio JSON-RPC with full undo/redo and atomic
  validation.

## One verb: `dag_studio(...)`

Loading `CausalWorkbench` automatically extends `DAGMakie.dag_studio` via
multiple dispatch:

- `dag_studio(state)` — opens the studio (auto-mounting Time-Scrubber &
  Executable Dynamics for `:digraph`/temporal states)
- `dag_studio(spec::TemporalDAGSpec; horizon = 3)` — opens directly from a
  `CausalDynamics.TemporalDAGSpec`
- `dag_studio(state, df::DataFrame)` — mounts Data Falsification & Certified
  LMTP Estimation
- `dag_studio(state; share = :funnel)` — starts a live multi-editor room over
  Tailscale HTTPS with auto-generated `?token=` (`:serve` for private tailnet,
  `:local` for localhost); `close(handle)` shuts down both Bonito and Tailscale

## Live multi-editor sharing (Tailscale)

1. Install [Tailscale](https://tailscale.com/download) (`brew install --cask tailscale` on macOS), sign in, and enable **MagicDNS + HTTPS + Funnel** in the Tailscale Admin Console.
2. Start a shared room directly from Julia:
   ```julia
   using DAGMakie, CausalWorkbench, Bonito

   live = dag_studio(
       state;
       share = :funnel,   # :funnel (public HTTPS + token), :serve (tailnet only), or :local
       port = 8091,
       horizon = 3,
       persist_path = joinpath(homedir(), "cdcs_shared_room.json"),
   )
   ```
3. Share the printed `https://<host>.<tailnet>.ts.net/?token=...` link with collaborators (no Tailscale or Julia needed on their side).
4. Run `close(live)` to stop both the Bonito server and Tailscale Funnel cleanly.

## Quick start

The example below builds a rolled host–parasite feedback graph (`Genotype → ImmuneState ↔ Burden`, with `Treatment → ImmuneState` and `Treatment → Burden`) with biological structural mechanisms and launches the workbench at `http://127.0.0.1:8091`:

```julia
using DAGMakie, CausalDynamics, CausalWorkbench, Bonito

state = DAGState(; graph_kind = :digraph)
apply_command!(state, AddNode(NodeID("G"), "Genotype"; position = (0.0, 3.0),
    metadata = Dict(
        :temporal_support => :global,
        :value_representation => :attribute,
        :referent_id => :host,
    )))
apply_command!(state, AddNode(NodeID("A"), "Treatment"; position = (0.0, 1.5),
    metadata = Dict(
        :temporal_support => :pointwise,
        :value_representation => :event,
    )))
apply_command!(state, AddNode(NodeID("L"), "ImmuneState"; position = (2.0, 2.5),
    metadata = Dict(
        :temporal_support => :pointwise,
        :value_representation => :state,
    )))
apply_command!(state, AddNode(NodeID("Y"), "Burden"; position = (4.0, 1.5),
    metadata = Dict(
        :temporal_support => :pointwise,
        :value_representation => :interval_summary,
    )))

apply_command!(state, AddEdge(NodeID("G"), NodeID("L"); lag = 0))
apply_command!(state, AddEdge(NodeID("A"), NodeID("L"); lag = 0))
apply_command!(state, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
apply_command!(state, AddEdge(NodeID("L"), NodeID("Y"); lag = 0))
apply_command!(state, AddEdge(NodeID("Y"), NodeID("L"); lag = 1))
apply_command!(state, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

server = dag_studio(state; port = 8091, horizon = 3)
# Or share live over Tailscale HTTPS:
#   live = dag_studio(state; share = :funnel, horizon = 3)
#   close(live)  # stops both Bonito and Tailscale Funnel
```

From a script (outside an interactive REPL), add `wait(Condition())` at the end
to keep the server running until `Ctrl-C`.

## Reproducible case studies

Three CDCS showcases verify `CausalWorkbench.jl` temporal unrolling (`workbench_temporal_payload`) against `CausalDynamics.unroll_temporal_dag` and open each model in `dag_studio(...)` for interactive horizon scrubbing. See the [Case Studies](https://simonab.github.io/CausalWorkbench.jl/dev/showcases/) page ([source](docs/src/showcases.md)) for diagrams, citations, and launch commands.

| Study | Temporal structure | Workbench role | CDCS script |
| --- | --- | --- | --- |
| Sugihara et al. (2012) ([doi:10.1126/science.1227079](https://doi.org/10.1126/science.1227079)) | Observationally matched direct coupling (`X(t-1) -> Y(t)`) vs shared latent driver (`U(t) -> X(t)`, `U(t-1) -> Y(t)`) | Unrolls and verifies `t = 1 -> 2` transitions; lets readers scrub the structural difference behind divergent `do(X_t)` responses | `scripts/showcases/sugihara/intervention.jl` |
| Miguel & Kremer (2004) ([doi:10.1111/j.1468-0262.2004.00481.x](https://doi.org/10.1111/j.1468-0262.2004.00481.x)) | Semi-annual helminth transmission, latent environmental reservoir, spatial MDA spillover, and school attendance | Unrolls 6-month feedback edges (`Reservoir`, `Infection`, `Attendance`) with verified `CausalDynamics` edge parity | `scripts/showcases/miguel_kremer/cdm.jl` |
| Bracho-Estévanez et al. (2026) ([doi:10.1111/1365-2745.70483](https://doi.org/10.1111/1365-2745.70483)) | Migratory seed dispersal combining `GlobalSupport()` timing inputs with pointwise movement, ingestion, and deposition | Unrolls mixed global-attribute and pointwise-state transitions and exposes step-by-step deposition in `dag_studio` | `scripts/showcases/morales/cdm.jl` |
