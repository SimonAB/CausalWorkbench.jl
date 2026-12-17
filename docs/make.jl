# SPDX-License-Identifier: MIT

using Documenter
using CausalWorkbench

makedocs(
    sitename = "CausalWorkbench.jl",
    authors = "Simon A. Babayan",
    modules = [CausalWorkbench],
    format = Documenter.HTML(
        prettyurls = get(ENV, "CI", nothing) == "true",
        canonical = "https://simonab.github.io/CausalWorkbench.jl",
        assets = ["assets/cdcs.css"],
        example_size_threshold = 65_536,
    ),
    pages = [
        "Home" => "index.md",
        "Tutorial" => "tutorial-temporal.md",
        "Intermittent observations" => "observations.md",
        "User Guide" => "guide.md",
        "Dynamic causal models" => "dynamic-models.md",
        "Self-Hosted Rooms & Tailscale" => "shared_rooms.md",
        "Case Studies" => "showcases.md",
        "API Reference" => "api.md",
        "References" => "references.md",
    ],
    checkdocs = :exports,
    warnonly = false,
)

if get(ENV, "CI", nothing) == "true"
    deploydocs(
        repo = "github.com/SimonAB/CausalWorkbench.jl.git",
        devbranch = "main",
        push_preview = true,
    )
end
