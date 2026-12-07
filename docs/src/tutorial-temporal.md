# Follow an intervention through time

## Specify the model and intervention

Suppose a treatment intensity `A` reduces a host's parasite burden index `Y`,
and some burden carries over to the next occasion. Use this synthetic model to
ask how much burden would differ at the third transition under a sustained
treatment intensity of `2` compared with the natural assignment of `0`. The
index and coefficients are illustrative, with no calibration to field data.

The baseline is ``t=0`` and the first transition is ``t=1``. At baseline the
model assigns ``Y_0 = 2 - 0.25 A_0``. At subsequent occasions it assigns
``Y_t=2+0.5Y_{t-1}-0.25A_t``. A hard intervention replaces the equation for ``A_t``
from its onset onwards. The burden mechanism then uses the new treatment and
the resulting burden history. [Pearl (1995)](https://doi.org/10.1093/biomet/82.4.669)

## Build and unroll the graph

### Represent the lag

Prefer time-indexed DAGMakie `@dag` endpoints: `A(t) → Y(t)` is same-step
(`lag = 0`) and `Y(t) → Y(t+1)` is carry-over (`lag = 1`). Positive lags upgrade
`graph_kind` to `:digraph`. Each variable still needs an explicit pointwise
`temporal_support` declaration; unrolling through `T = 3` then creates four
nodes per variable. After unrolling, lagged edges always point forward in time.
Low-level `AddEdge(...; lag = …)` remains available.

```@example temporal-tutorial
using CausalWorkbench, DAGMakie
nothing # hide
```

```@example temporal-tutorial
# `@dag` must not share an `@example` block with `using` (macro expansion
# happens before imports in Documenter). Timed endpoints need DAGMakie ≥ 0.4.1.
state = @dag begin
    A(t) → Y(t)
    Y(t) → Y(t+1)
    exposure = A
    outcome = Y
end
A, Y = NodeID("A"), NodeID("Y")
apply_command!(state, SetNodeMetadata(A, Dict(
    :temporal_support => :pointwise,
    :mechanism => NodeMechanism(; noise_sd = 0.0),
)))
apply_command!(state, SetNodeMetadata(Y, Dict(
    :temporal_support => :pointwise,
    :mechanism => NodeMechanism(;
        intercept = 2.0, weights = Dict(:A => -0.25, :Y => 0.5), noise_sd = 0.0,
    ),
)))
empty!(state.history.undo)
nothing # hide
```

### Check the time-indexed graph

```@example temporal-tutorial
T = 3
graph = workbench_temporal_payload(state, T)
@assert graph.error === nothing
@assert length(graph.nodes) == 8 && length(graph.edges) == 7
(nodes = length(graph.nodes), edges = length(graph.edges))
```

The seven edges are four same-time treatment effects and three carry-over
effects. See [Unrolling and querying in CausalDynamics](https://simonab.github.io/CausalDynamics.jl/dev/api/time_graphs/#Unrolling-and-querying)
for the underlying representation. For static figures, see the
[DAGMakie causal-diagram tutorial](https://simonab.github.io/DAGMakie.jl/dev/tutorial-causal-diagrams/).

## Simulate and check the contrast

```@example temporal-tutorial
intervention = ExecutableIntervention(:do, :A, 0, 2.0)
sim = simulate_workbench(state, T; intervention, n_draws = 1, seed = 42)
burden = only(filter(series -> series.variable == "Y", sim.series))
@assert burden.times == collect(0:T)
@assert burden.obs_mean == [2.0, 3.0, 3.5, 3.75]
@assert burden.cf_mean == [1.5, 2.25, 2.625, 2.8125]
@assert sim.ate_at_T == -0.9375
(natural = burden.obs_mean, intervention = burden.cf_mean, contrast_at_T = sim.ate_at_T)
```

At ``t=3`` the simulated burden index is ``0.9375`` units lower under treatment.
The first drop is half a unit. At each transition, another half-unit drop is
added and half the preceding difference carries over. With zero noise, the
model implies the same contrast for every unit. To delay treatment to the first
transition, set the third argument of `ExecutableIntervention` to `1`.

## Revise the same model in a live session

The authored `state` can be passed directly to Studio. A live session can edit
arrows, metadata and mechanism parameters and run new simulations; the offline
widget below selects among results computed at build time.

```julia
using Bonito
server = dag_studio(state; temporal = true)
# After exploring the model:
close(server)
```

Try changing the carry-over coefficient from `0.5` to `0` and predict the
terminal contrast before simulating. With the original coefficients restored,
delay intervention to the first transition and compare with the Julia call
above. A new graph or mechanism describes a different model; regenerate any
static export intended to show it.

### Inspect an exact unrolling

When an analysis already supplies an unrolled graph, use its dedicated adapter
rather than interpreting it as a rolled template. This preserves exactly the
represented occasions and edges and does not add executable mechanisms.

```@example temporal-tutorial
using CausalDynamics, Graphs
specification = to_temporal_spec(state)
unrolled = unroll_temporal_dag(specification, T)
inspection = from_temporal_unrolling(unrolled;
    exposure = (:A, 0), outcome = (:Y, T))
@assert nv(derive_graph(inspection).graph) == nv(unrolled.graph)
@assert ne(derive_graph(inspection).graph) == ne(unrolled.graph)
(nodes = nv(unrolled.graph), edges = ne(unrolled.graph))
```

In a live session, `dag_studio(unrolled)` opens this exact graph. Use
`horizon_builder = h -> unroll_temporal_dag(specification, h)` when the intended
horizon change is precisely this specification's unrolling. Window-specific
baseline edges or omitted prebaseline states require a builder that preserves
those declarations; see the [session guide](guide.md).

## Explore the offline widget

Set the dose to `0` and compare the two burden trajectories. At dose `2`, trace
the treatment and carry-over edges in the unrolled graph. The horizon slider
changes the graph displayed above the trajectories. The curves always span
the maximum horizon, `3`. Grey shows the natural mean, blue the intervention
mean, and the dashed line the intervention trajectory for one unit. The blue
and dashed lines coincide in this noise-free example.

```@example temporal-tutorial
widget = export_quarto_widget(state; horizons = 0:T, deltas = [0.0, 1.0, 2.0],
    intervention_kind = :do, n_draws = 1, seed = 42,
    title = "Sustained intervention and carry-over")
Base.HTML(widget) # hide
```

The graph and trajectory data were computed by Julia at build time. See the
[export guide](guide.md#Export-an-offline-widget) and
[export contract](@ref offline-widget-export) to reproduce the widget.
For estimation with observed data, start by specifying the observational
assumptions and target policy. See the [CausalTargeted policy tutorial](https://simonab.github.io/CausalTargeted.jl/dev/tutorial-policy/).
