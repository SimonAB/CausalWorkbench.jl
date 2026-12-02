# CausalWorkbench.jl — Design Principles

`CausalWorkbench.jl` is the interactive orchestration layer of the CDCS
[Causal Workbench RFC](../CAUSAL_WORKBENCH_RFC.md).

## Core invariants

1. **Delegate all causal logic to Julia:** `DAGMakie.DAGState` is the canonical
   graph state; `CausalDynamics.jl` owns temporal unrolling and longitudinal
   identification; `DAGMakie` + `CairoMakie` owns static publication figures.
2. **Orthogonal temporal semantics:** node multiplicity is determined solely by
   `temporal_support` and `graph_kind`. Glyphs follow `value_representation`
   (`:interval_summary` → rounded rectangle). Referent identity and optional
   `ontological_character` live on `ReferentSpec`, never on nodes.
3. **Honest longitudinal diagnostics:** time-varying confounders affected by
   prior exposure are flagged explicitly rather than silently passed to static
   backdoor adjustment.
4. **Reproducible by default:** every unrolled horizon and temporal declaration
   exports runnable `CausalDynamics` + `DAGMakie` Julia code.
