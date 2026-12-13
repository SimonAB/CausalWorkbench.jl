## A missed test followed by a return

One animal misses a reference test at the first follow-up. The instrument still
provides a reading. When the animal returns at the next visit, which records
can we use?

Let ``Y_{it}`` denote infection before testing and ``R_{it}`` indicate whether
we recorded a result. The reference record ``Y^{\mathrm{rec}}_{it}`` contains
``Y_{it}`` when ``R_{it}=1`` and is missing otherwise. The reading ``X_{it}``
and the score ``\widehat Y_{it}`` calculated from it have different roles.
A score can be available when the reference result is missing.

### Inspect the records in Julia

Use one row per animal. Here the suffixes refer to model time, starting at
zero. The baseline visit occupies position 1 in Julia. Recording at baseline
is guaranteed by the sampling design.

```@example records
using CausalWorkbench, DAGMakie, DataFrames

records = DataFrame(
    animal = ["A", "B", "C"],
    y0 = [0, 0, 0], y1 = [missing, 1, 0], y2 = [1, missing, 0],
    x1 = [0.73, 0.84, 0.12], r1 = [0, 1, 1],
)
columns = Dict((NodeID("record"), t) => Symbol(:y, t) for t in 0:2)
columns[(NodeID("instrument"), 1)] = :x1
panel = bind_observations(records; id = :animal, node_map = columns,
    times = 0:2, outcomes = [:y0, :y1, :y2], indicators = Dict(1 => :r1),
    structurally_observed = [1])
@assert ismissing(records.y1[1]) && panel.ids == records.animal
panel.mask.observed
```

The first row reads `true, false, true`. Animal A contributes a reference
result at time 2. We cannot establish whether infection occurred between
times 1 and 2. The instrument reading alone cannot settle that question.

```@example records
seen = panel.mask.observed
(; recorded_at_two = count(seen[:, 3]),
   recorded_at_both_follow_ups = count(seen[:, 2] .& seen[:, 3]))
```

### Inspect the same records in Studio

```@example records
state = DAGState()
apply_command!(state, AddNode(NodeID("record"), "Reference result"))
apply_command!(state, AddNode(NodeID("instrument"), "Instrument"))
nothing # hide
```

Run `server = causal_workbench(state; data = records)` locally. In
**Observation & Measurement**, choose `animal` as the identifier. Add visits
0, 1 and 2, map the reference node to `y0`, `y1`, `y2` respectively and mark
baseline as observed by design. At time 1 select the instrument node and
`x1`, then supply `r1` as the recording indicator. Inspect A's return.
Change the indicator to `y0` and check which visit fails validation.
Close the session with `close(server)`.

The panel also accepts simple comma-separated files with a header and
unquoted fields. Empty fields, `NA`, `null` and `missing` denote absent
values. Only the local drawer shows individual records. Editing a mapping
or changing the graph clears the previous result. The separate falsification
and LMTP analyses retain their complete-data requirements.

### Declare a recording model

With CausalTargeted 0.9.2 or later, pass a `LongitudinalPPISpec` to
[`bind_observations`](@ref). The probabilities below describe an illustrative
design in which each follow-up has a one-half chance of recording. They are
specified by design, independently of the three realised rows.

```@example records
using CausalTargeted
spec = LongitudinalPPISpec(; outcomes = panel.outcomes, times = panel.times,
    structurally_observed = [1], observation = KnownObservation(
        [1.0 0.5 0.5; 1.0 0.5 0.5; 1.0 0.5 0.5]))
bound = bind_observations(records, spec; id = :animal, node_map = columns)
@assert bound.mask.observed == seen
bound.visit_sets
```

For a marginal mean, each visit supplies its own set. A joint transition
requires both outcomes for the same animal. If you supply predictions, map
every score column to an analysis identifier such as
`(NodeID("analysis:prediction"), t)` outside the graph. Binding checks the
columns and the recording indicators. It neither fits an estimator nor
establishes sequential missingness at random, positivity in the population
or the absence of prediction leakage. See
[Li, Chen and Wu (2026), §§2–4](https://arxiv.org/html/2612.15781v1).
