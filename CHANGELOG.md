# Changelog

All notable changes to CausalWorkbench.jl will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.3.8] - 2027-01-02

### Added

- **Stage-1 canvas-to-script workflow** (`src/project_script.jl`, `src/project_panel.jl`):
  - `causal_workbench(; template, project, name, dir, script_path, qr)` and `causal_workbench(path)` for launching from a starter template or loading `.jl`, `.json`, or `.tldr` files (`load_workbench_file`).
  - Fenced script export and round-trip loading (`to_project_julia_code`, `save_dag_script`, `load_dag_script`, `dag_script_filename`) that preserve hand-written Julia code outside `# === BEGIN CDCS DAG ===` / `# === END CDCS DAG ===` (`CDCS_DAG_BEGIN`, `CDCS_DAG_END`).
  - Six starter ecological DAG templates (`dag_templates()`, `dag_template(kind)`), live identifiability badge summaries (`canvas_status_summary`), and `project_script_panel`.
- **Top-bar UX and Share link popover** (`src/temporal_panel.jl`, `assets/workbench_drawer.js`, `assets/workspace.css`):
  - `Templates` dropdown, `Analysis tools` toggle (collapsed by default in `causal_workbench` and plain static `dag_studio()`), `Go to tools ↓` jump button on narrow screens when tools are open, and `Theme` selector (`System`, `Light`, `Dark`).
  - **Share link** popover always resolving to the public URL, with **Copy link**, mobile native **Share…**, inline scannable QR code (`qr_svg`), and **Save QR (PNG)** / **Save QR (SVG)**.
- **Zero-dependency QR code encoder & renderer** (`src/terminal_qr.jl`):
  - `qr_matrix`, `terminal_qr`, `print_terminal_qr`, and `qr_svg` (ISO/IEC 18004 Byte mode, Level L, Versions 1–10).
  - Auto-prints a scannable terminal QR code in `share_workbench(..., qr = :auto)` when sharing remotely via Tailscale Serve or Funnel, and supports `qr = true` in `causal_workbench`.

## [0.3.7]

- Distinguish measured-data identification from unrestricted adjustment involving latent variables. Require the corrected trajectory batch identifiers in CausalDynamics.

## [0.3.6] - 2026-12-25

### Added

- `diagnose_longitudinal_query(::TemporalUnrolling, ::TemporalEffectQuery; ...)` method dispatching `CausalDynamics.TemporalEffectQuery` objects directly onto the unrolled longitudinal identification diagnostics.

### Changed

- Expose configurable `max_path_nodes = 40` and `max_path_edges = 160` (defaulting to `max(160, 4 * max_path_nodes)`) in `diagnose_longitudinal_query` and forward them to `DAGMakie.evaluate_query` so medium-sized biological temporal DAGs retain causal and biasing edge lists.

## [0.3.5] - 2026-12-23

### Added

- Uncertainty propagation bridge (`src/uncertainty_bridge.jl`) integrating `CausalDynamics.JointUncertainty`:
  - `workbench_uncertainty_summary` (VP10.01) exposing estimate, variance, SE, normal intervals, `interval_interpretation`, `available_components`, zero-variance-safe `correlations`, `numerical_precision` via `mean_mcse`, merged `approximation_diagnostics`, and `confidence_set_topology` preserving `_workbench_confidence_pair` JSON bounds.
  - `compare_policies_workbench` (VP10.02) consuming joint multi-policy `JointUncertainty` for contrast variances via `contrast_uncertainty`, while preserving exploratory point rankings, keeping automatic recommendations out of scope, and explicitly refusing contrast variance for unavailable or separate marginal policy inputs.
  - `workbench_trajectory_bands` (VP10.03) computing pointwise and simultaneous sup-t trajectory bands plus aligned paired trajectory difference bands when `paired_reference` shares `context.pairing` and row `ids`.
  - `workbench_uncertainty_payload` and `to_uncertainty_julia_code` (VP10.04) exporting structured provenance and reproducible `CausalDynamics` Julia code, wired into `WorkbenchAgentSession` (`register_uncertainty!`) and the `inspect_uncertainty` / `compare_policies` MCP JSON-RPC tools with exact Julia/JSON parity.

## [0.3.4] - 2026-12-22

### Added

- Finite-cohort `interval_diagnostics` include `score_range_coverage`,
  `curvature_warning`, and `warning_reason` to flag narrow sampled score
  coverage (`< 0.75`) or strong quadratic residual curvature while preserving
  the linear-prediction interval and restriction.

### Documentation

- Clarify the limits of finite-cohort Student intervals under curvature and
  unequal prediction errors, including bias and one-sided coverage failures.

## [0.3.3] - 2026-12-20

### Changed

- Regression-adjusted finite-cohort intervals account for slope uncertainty
  and residual degrees of freedom, using the exact Cauchy complementary
  quantile `cospi(p) / sinpi(p)` at `residual_df == 1`. Inspect
  `interval_diagnostics` by visit. Two distinct sampled predictions leave
  no residual degrees of freedom for a fitted line. A census still gives
  the exact cohort mean.
- Require `CausalTargeted` `0.9.6` and `CausalMediation` `0.3.8`.
- The data panel and MCP bridge preserve empty, disconnected and unbounded
  Anderson–Rubin sets when supplied by CausalTargeted. Workbench withholds
  weak or undefined Wald intervals and reports why frontdoor uncertainty
  is unavailable when score checks fail or the installed estimator lacks
  diagnostics.
- `assets/data_panel.js` now uses adaptive decimal endpoint precision
  (`formatFixed` and `formatDistinct`) so narrow intervals and narrow gaps
  between disjoint tails (such as `0.00001` and `0.00002`) remain distinct
  rather than collapsing under fixed four-decimal rounding.
- `estimation_bridge.jl` and `assets/data_panel.js` propagate
  `confidence_set_reason` when an Anderson–Rubin confidence set is unavailable.
- `estimation_bridge.jl` explicitly withholds ordinary frontdoor uncertainty
  and propagates the explanatory reason when `inference_status === :degenerate_score`.

## [0.3.2] - 2026-12-16

### Added

- Expose six estimation routes in the data panel and Julia bridge (`:lmtp_shift`, `:iv_2sls`, `:frontdoor`, `:proximal_2sls`, `:did_2x2`, and direct/indirect/total interventional mediation through `CausalMediation`).
- Joint multi-node intervention schedules in the simulation panel and Julia replay (`simulate_workbench`).
- Design-aware variance estimation (`design_aware = true`) for `:exact` and `:common_panel` observation designs.

### Changed

- Require `CausalDynamics` `0.10.2`, `CausalTargeted` `0.9.5`, and `CausalMediation` `0.3.7`.

## [0.3.1] - 2026-12-15

### Added

- Budget measurement-design comparisons (`observation_design_summary`, `simulate_observation_designs`, `compare_observation_designs`, `evaluate_observation_designs_mc`), blocking unsupported exact-budget and common-panel visit-wise weighting.
- Offline precomputed observation Quarto widgets (`export_observation_widget`, `write_observation_widget`) and read-only aggregate MCP tools (`observation_support`, `observation_estimate`) with privacy sanitisation excluding raw records, subject IDs, individual influences, and private paths.
- Support for `CausalTargeted.VisitPairTransition` and `CausalTargeted.ConditionalAcquisition` in observation binding, estimation, Julia code export, and budget design comparisons.

## [0.3.0] - 2026-12-14

### Added

- Switch between analysis tools without losing inputs. The graph canvas and tools share a responsive layout, keyboard navigation and a system, light or dark colour scheme.
- Inspect nonlinear dynamic models, compare paths under shared inputs and check or replay conditional derivations in the [dynamic model panel](docs/src/dynamic-models.md).
- Graph code uses DAGMakie 0.5 to retain trajectory metadata and directed graph semantics in readable Julia exports.

## 0.2.2 - 2026-12-13

### Added

- Compare WOV and VA-PPI estimates, inspect subject influence and recording support, and export reproducible Julia analyses. DR-VA-PPI requires explicit opt-in.
- Inspect intermittent records in the local Observation & Measurement panel and bind wide subject tables with `bind_observations`.

## 0.2.1 - 2026-12-12

### Changed

- Require Julia 1.13+, CausalDynamics 0.9, and CausalTargeted 0.9.
- Derive implied independences with CausalDynamics `d_separated` /
  `get_ancestors` rather than CausalInference primitives.

## 0.2.0 - 2026-12-07

### Added

- **Exact-unrolled DAG mode (`from_temporal_unrolling`, `dag_studio(::TemporalUnrolling)`):**
  opens pre-unrolled `CausalDynamics.TemporalUnrolling` graphs directly as
  static `:dag` states without generic re-unrolling or fabricated simulation
  mechanisms (#1).
- **Pre-baseline surfacing & `horizon_builder` panel:** surfaces
  `unmeasured_prebaseline` warnings in Studio (backward-compatible with
  `CausalDynamics 0.7.1` and `0.8.0`) and wires `horizon_builder(h)` into a
  dedicated pre-unrolled Bonito panel (`assets/pre_unrolled_panel.js`).

## 0.1.1 - 2026-12-06

### Changed

- Refactored `shared_workbench.jl`: multiple-dispatch metadata serialisation,
  shared `_with_room_broadcast!` helper, `DAGMakie._parse_enum` reuse, and loading
  `scm_notation.js` + `studio.js` via `DAGMakieBonitoExt.studio_js_assets()`.
- Quick-start and temporal tutorial prefer time-indexed DAGMakie `@dag`
  (`A(t) → Y(t)`, `Y(t) → Y(t+1)`) for edge lags; node support / mechanisms
  remain explicit `SetNodeMetadata` declarations.
- Widened compat for `CausalDynamics` `0.7` and `DAGMakie` `0.4.7`.

### Fixed

- Normalised `proxy_url = nothing` to `""` for Bonito in `shared_workbench`.
- Updated the feedback-export invariant test for `DAGMakie` `@dag` timed syntax.

## 0.1.0 - 2026-12-02

### Added

- Unified `dag_studio(...)` multiple-dispatch entry point extending `DAGMakie.jl`
  for `TemporalDAGSpec`, `(DAGState, DataFrame)`, `SharedWorkbenchRoom`, and
  `share = :local / :serve / :funnel`.
- Live collapsible **Temporal unrolling & simulation** drawer
  (`workbench_drawer_panel`), auto-opening on `lag ≥ 1`, one-click `:dag` →
  `:digraph` feedback promotion (`enable_temporal_feedback!`) with full undo/redo,
  and automatic demotion back to `:dag` once feedback/lagged edges are removed.
- Temporal unrolling bridge (`to_temporal_spec`, `from_temporal_spec`,
  `unroll_state`, `diagnose_longitudinal_query`, `to_temporal_julia_code`) with
  live Time-Scrubber, orthogonal temporal metadata inspector, and obstacle-avoiding
  Bézier routing.
- Executable structural equations (`NodeMechanism`, `ExecutableIntervention`,
  `simulate_workbench`) with shared-`U` unit counterfactuals, non-descendant
  invariance, and Tufte small-multiple sparklines.
- Strict `Missing`-refusal data binding (`bind_data_columns`), QR partial-correlation
  Fisher-z testable-implication falsification with BH-FDR (`implied_independences`,
  `test_implications`), and certificate-gated `CausalTargeted.jl` LMTP estimation
  (`estimate_from_workbench`, `to_estimation_julia_code`).
- Zero-server self-contained Quarto HTML/SVG/JS widgets (`export_quarto_widget`,
  `write_quarto_widget`).
- Local 16-tool JSON-RPC 2.0 / MCP command bus (`WorkbenchAgentSession`,
  `mcp_tool_schemas`, `handle_jsonrpc`, `serve_mcp_stdio`).
- Real-time multi-editor collaboration (`SharedWorkbenchRoom`,
  `SharedWorkbenchHandle`, `save_room`, `load_room`, `shared_workbench`,
  `share_workbench`) with automatic Tailscale Funnel / Serve integration and
  `?token=` access guards.
