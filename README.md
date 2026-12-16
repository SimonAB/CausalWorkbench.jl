# CausalWorkbench.jl

[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.24897293.svg)](https://doi.org/10.5281/zenodo.24897293)

Part of the [Causal Dynamics of Complex Systems (CDCS)](https://simonab.github.io/cdcs/) Julia package ecosystem.

Interactive causal modelling workbench for [*Causal Dynamics of Complex Systems*](https://simonab.github.io/causal-dynamics-book/), mounting `DAGMakie.jl`'s browser DAG Studio beside `CausalDynamics.jl` temporal unrolling and longitudinal identification diagnostics.

## Capabilities (Phases 2–4)

- **[Dynamic causal models](docs/src/dynamic-models.md)** opens the Paths tab
  for graph transformations, shared-input path comparisons and conditional
  proofs. Graph code preserves trajectory metadata in readable `@dag` exports.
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
- **[Observation & Measurement](docs/src/observations.md)** links intermittent
  records to the graph, compares WOV and VA-PPI fits and shows subject-level
  influence, recording probabilities and support. Use `bind_observations`,
  `observation_payload` and `to_observation_julia_code` for the Julia workflow.
  Descriptive estimation requires CausalTargeted 0.9.2 or later. DR-VA-PPI is
  experimental and requires explicit opt-in.
- **Data falsification & graph-guided estimation (`bind_data_columns`,
  `implied_independences`, `test_implications`, `estimate_from_workbench`,
  `data_panel`):** CSV upload or `data = df` binding (refusing silent
  `Missing` → `Float64` coercion), automated Fisher-z partial-correlation
  testing of all implied d-separations with Benjamini–Hochberg FDR adjustment,
  and a browser selector for additive shifts, discrete contrasts, instrumental
  variables, frontdoor and proximal estimation through CausalTargeted, plus
  interventional effects through CausalMediation. Each route exports Julia code.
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

See the [Self-Hosted Rooms & Tailscale](https://simonab.github.io/CausalWorkbench.jl/dev/shared_rooms/) guide ([source](docs/src/shared_rooms.md)) for mode comparisons (`:local`, `:serve`, `:funnel`), Tailscale prerequisites, `proxy_url` reverse-proxy setup, and security notes.

## Quick start

The example below builds a rolled host–parasite feedback graph (`Genotype → ImmuneState ↔ Burden`, with `Treatment → ImmuneState` and `Treatment → Burden`) with biological structural mechanisms and launches the workbench at `http://127.0.0.1:8091`:

```julia
using DAGMakie, CausalDynamics, CausalWorkbench, Bonito

# Time-indexed `@dag` sets edge lags; node support / value_representation stay explicit.
state = @dag begin
    G(t) → L(t) → Y(t)
    A(t) → L(t)
    A(t) → Y(t)
    Y(t) → L(t+1)
    exposure = A
    outcome = Y
end
apply_command!(state, SetNodeMetadata(NodeID("G"), Dict(
    :temporal_support => :global, :value_representation => :attribute, :referent_id => :host)))
apply_command!(state, SetNodeMetadata(NodeID("A"), Dict(
    :temporal_support => :pointwise, :value_representation => :event)))
apply_command!(state, SetNodeMetadata(NodeID("L"), Dict(
    :temporal_support => :pointwise, :value_representation => :state)))
apply_command!(state, SetNodeMetadata(NodeID("Y"), Dict(
    :temporal_support => :pointwise, :value_representation => :interval_summary)))
apply_command!(state, MoveNode(NodeID("G"), (0.0, 3.0)))
apply_command!(state, MoveNode(NodeID("A"), (0.0, 1.5)))
apply_command!(state, MoveNode(NodeID("L"), (2.0, 2.5)))
apply_command!(state, MoveNode(NodeID("Y"), (4.0, 1.5)))
empty!(state.history.undo)

server = dag_studio(state; port = 8091, horizon = 3)
# Or share live over Tailscale HTTPS:
#   live = dag_studio(state; share = :funnel, horizon = 3)
#   close(live)  # stops both Bonito and Tailscale Funnel
```

From a script (outside an interactive REPL), add `wait(Condition())` at the end
to keep the server running until `Ctrl-C`.

## Reproducible case studies

CDCS showcases verify `CausalWorkbench.jl` temporal unrolling (`workbench_temporal_payload`) against `CausalDynamics.unroll_temporal_dag` and open each model in `dag_studio(...)` for interactive horizon scrubbing. See the [Case Studies](https://simonab.github.io/CausalWorkbench.jl/dev/showcases/) page ([source](docs/src/showcases.md)) for diagrams, citations, and launch commands.

| Study | Temporal structure | Workbench role | CDCS script |
| --- | --- | --- | --- |
| Sugihara et al. (2012) ([doi:10.1126/science.1227079](https://doi.org/10.1126/science.1227079)) | Observationally matched direct coupling (`X(t-1) -> Y(t)`) vs shared latent driver (`U(t) -> X(t)`, `U(t-1) -> Y(t)`) | Unrolls and verifies `t = 1 -> 2` transitions; lets readers scrub the structural difference behind divergent `do(X_t)` responses | `scripts/showcases/sugihara/intervention.jl` |
| Miguel & Kremer (2004) ([doi:10.1111/j.1468-0262.2004.00481.x](https://doi.org/10.1111/j.1468-0262.2004.00481.x)) | Semi-annual helminth transmission, latent environmental reservoir, spatial MDA spillover, and school attendance | Unrolls 6-month feedback edges (`Reservoir`, `Infection`, `Attendance`) with verified `CausalDynamics` edge parity | `scripts/showcases/miguel_kremer/cdm.jl` |

## License

MIT © Simon A. Babayan

## Citation

If you use `CausalWorkbench.jl` in academic work, please cite [`CITATION.cff`](CITATION.cff) (DOI: [10.5281/zenodo.24897293](https://doi.org/10.5281/zenodo.24897293)).
| Hernán & Robins NHEFS | Annual smoking cessation (`quit`) and body weight | Verifies `t = 1 -> 2` cessation–weight edges; sustained quit vs pulse schedules under shared `U` | `scripts/showcases/nhefs/cdm.jl` |
