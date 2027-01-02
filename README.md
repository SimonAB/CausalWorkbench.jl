# CausalWorkbench.jl

[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.24897293.svg)](https://doi.org/10.5281/zenodo.24897293)
[![Docs](https://img.shields.io/badge/docs-dev-blue.svg)](https://simonab.github.io/CausalWorkbench.jl/dev/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

Part of the [Causal Dynamics of Complex Systems (CDCS)](https://simonab.github.io/cdcs/) Julia package ecosystem. An early draft of [*Causal Dynamics of Complex Systems*](https://simonab.github.io/causal-dynamics-book/) uses the packages as a pedagogical implementation.

CausalWorkbench extends DAGMakie's browser DAG Studio with temporal unrolling, shared-input simulation, observation workflows, data falsification, certificate-gated estimation, a Stage-1 canvas-to-script workflow (`causal_workbench`), and zero-dependency QR code sharing. Loading the package extends `dag_studio`. Session setup, shared rooms, and the API live in the [documentation](https://simonab.github.io/CausalWorkbench.jl/dev/).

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

# Start from a starter ecological template or open/save a fenced .jl script:
server = causal_workbench(; template = :recapture_selection, project = "Apodemus", name = "Recapture")
# Or reopen an existing .jl, .json, or .tldr workbench file:
# server = causal_workbench("apodemus_recapture.jl")

# Or launch directly from an @dag state with temporal unrolling open:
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

In the browser top bar, switch starter graphs with **Templates**, toggle **Analysis tools**, pick a **Theme** (`System` / `Light` / `Dark`), or open **Share link** for a copyable URL and scannable QR code (downloadable as PNG/SVG). Remote rooms started with `share_workbench(...; qr = :auto)` also print a terminal QR code (`print_terminal_qr`). The [temporal tutorial](https://simonab.github.io/CausalWorkbench.jl/dev/tutorial-temporal/) builds the `@dag` example with node metadata, and shared rooms are described in [Self-hosted rooms](https://simonab.github.io/CausalWorkbench.jl/dev/shared_rooms/).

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
