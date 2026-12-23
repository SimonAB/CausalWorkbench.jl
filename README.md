# CausalWorkbench.jl

[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.24897293.svg)](https://doi.org/10.5281/zenodo.24897293)
[![Docs](https://img.shields.io/badge/docs-dev-blue.svg)](https://simonab.github.io/CausalWorkbench.jl/dev/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

Part of the [Causal Dynamics of Complex Systems (CDCS)](https://simonab.github.io/cdcs/) Julia package ecosystem. An early draft of [*Causal Dynamics of Complex Systems*](https://simonab.github.io/causal-dynamics-book/) uses the packages as a pedagogical implementation.

CausalWorkbench extends DAGMakie's browser DAG Studio with temporal unrolling, shared-input simulation, observation workflows, data falsification, and certificate-gated estimation. Loading the package extends `dag_studio`. Session setup, shared rooms, and the API live in the [documentation](https://simonab.github.io/CausalWorkbench.jl/dev/).

> On the Julia **General** registry (`Pkg.add("CausalWorkbench")`). Requires Julia **1.13+**.

## Installation

```julia
using Pkg
Pkg.add("CausalWorkbench")
```

Development tip of `main`:

```julia
Pkg.add(url="https://github.com/SimonAB/CausalWorkbench.jl.git")
```

API changes are listed in [CHANGELOG.md](CHANGELOG.md).

## Quick start

```julia
using DAGMakie, CausalDynamics, CausalWorkbench, Bonito

state = @dag begin
    G(t) → L(t) → Y(t)
    A(t) → L(t)
    A(t) → Y(t)
    Y(t) → L(t+1)
    exposure = A
    outcome = Y
end

server = dag_studio(state; port = 8091, horizon = 3)
```

The [temporal tutorial](https://simonab.github.io/CausalWorkbench.jl/dev/tutorial-temporal/) builds this graph with the node metadata used by the workbench. Shared rooms are described in [Self-hosted rooms](https://simonab.github.io/CausalWorkbench.jl/dev/shared_rooms/).

## Documentation

- [Documenter site](https://simonab.github.io/CausalWorkbench.jl/dev/)
- [User guide](https://simonab.github.io/CausalWorkbench.jl/dev/guide/)
- [Temporal tutorial](https://simonab.github.io/CausalWorkbench.jl/dev/tutorial-temporal/)
- [Observations](https://simonab.github.io/CausalWorkbench.jl/dev/observations/)
- [Case studies](https://simonab.github.io/CausalWorkbench.jl/dev/showcases/)
- [References](https://simonab.github.io/CausalWorkbench.jl/dev/references/)
- [CDCS book](https://simonab.github.io/causal-dynamics-book/)

## License

MIT License — see [LICENSE](LICENSE).

## Citation

See [CITATION.cff](CITATION.cff) (DOI: [10.5281/zenodo.24897293](https://doi.org/10.5281/zenodo.24897293)).
