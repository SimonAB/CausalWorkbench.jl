# Package boundaries

**Design principles:** [DESIGN.md](DESIGN.md) · [shared](../DESIGN_PRINCIPLES.md) · [RFC](../CAUSAL_WORKBENCH_RFC.md)

## CausalWorkbench.jl (this package)

- Interactive browser workbench mounting `DAGMakie`'s 60fps SVG studio alongside
  modular CDCS side panels (temporal unrolling, executable mechanisms, data
  falsification, certified estimation).
- Pure-Julia bridges between `DAGMakie.DAGState` metadata and
  `CausalDynamics.jl` (`TemporalNodeSpec`, `TemporalDAGSpec`,
  `unroll_temporal_dag`, longitudinal identification diagnostics).
- Reproducible `CausalDynamics` + `DAGMakie` (`dagplot_temporal`) Julia code
  export.

## Out of scope

- Reimplementing graphical identification, temporal unrolling, or estimation
  algorithms (delegated to `CausalDynamics.jl`, `CausalTargeted.jl`,
  `CausalMediation.jl`).
- Replacing `DAGMakie.jl` as the static/publication plotting engine.
- Silent `Missing` → `Float64` coercion or inventing temporal multiplicity from
  node ontology or glyph shape.
