# Changelog

All notable changes to CausalWorkbench.jl will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- Quick-start and temporal tutorial prefer time-indexed DAGMakie `@dag`
  (`A(t) → Y(t)`, `Y(t) → Y(t+1)`) for edge lags; node support / mechanisms
  remain explicit `SetNodeMetadata` declarations.
- Docs CI pins CausalDynamics `v0.7.0` / DAGMakie `v0.4.1` / CausalTargeted
  `v0.6.1` via `docs/Project.toml` `[sources]` (General still lags those tips),
  and splits `using` from `@dag` in Documenter `@example` blocks so the macro
  is in scope.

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
