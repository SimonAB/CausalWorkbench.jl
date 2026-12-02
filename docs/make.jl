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
        assets = String[],
    ),
    pages = [
        "Home" => "index.md",
        "User Guide" => "guide.md",
        "API Reference" => "api.md",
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
