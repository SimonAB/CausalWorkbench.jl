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

### Compare estimates and inspect contributions

For a larger example, consider 120 animals tested at baseline and sampled
again at time 1. The regular pattern below makes the counts easy to verify.
The probabilities are illustrative. This example checks the calculation and
does not establish the validity of the sampling design.

```@example records
i = 1:120
x = sin.(i)
tested = i .% 3 .!= 0
df = DataFrame(animal = i, y0 = Int.(isodd.(i)),
    y1 = ifelse.(tested, Int.(x .> 0.3), missing),
    x1 = x, score0 = fill(0.5, length(i)), score1 = (x .+ 1) ./ 2,
    p0 = ones(length(i)), p1 = fill(2/3, length(i)))
node_map = Dict(
    (NodeID("record"), 0) => :y0, (NodeID("record"), 1) => :y1,
    (NodeID("instrument"), 1) => :x1,
    (NodeID("analysis:prediction"), 0) => :score0,
    (NodeID("analysis:prediction"), 1) => :score1)
design = LongitudinalPPISpec(; outcomes = [:y0, :y1],
    predictions = [:score0, :score1], structurally_observed = [1],
    observation = KnownObservation([:p0, :p1]), provenance = :synthetic)
study = bind_observations(df, design; id = :animal, node_map)
comparison = observation_payload(study; method = :va_ppi_f)
@assert comparison.error === nothing
@assert comparison.result.diagnostics.support[2].contributing == 80
[(name, fit.result.estimate[2], fit.result.se[2])
 for (name, fit) in pairs(comparison.comparisons)]
```

Run `causal_workbench(state; data = df)` locally and map these columns in
**Observation & Measurement**. Select the mean at time 1 and choose `p1` as
the known follow-up probability. Compare the estimates and select animal 3.
Its test is missing. Which equations can still use its instrument reading?

```@example records
e = comparison.eligibility
(; recorded = e.observed[3, 2], filtered = only(e.filtered).reference[3, 2],
   exact_missing = only(e.missing_exact).reference[3, 2],
   influence = comparison.result.ic[3, 2])
```

**WOV** weights recorded results. **VA-PPI-F** compares the weighted prediction
equation among recorded subjects with the equation among all subjects at this
visit. **VA-PPI-M** uses the weighted missing group as its reference. For
pairs, inspect each mask separately. The matrix marks which measurements are
available. The subject's influence describes the fitted estimate's sensitivity
to that subject's weight. It is neither an imputed result nor a causal effect.
See [Li, Chen and Wu, §3 and Corollary 1](https://arxiv.org/html/2612.15781v1).

The complete-case benchmark restricts the analysis to subjects recorded at
all target visits. For a change it uses the two endpoints. Naive substitution
fills missing results with predictions in a temporary table. These are point
comparisons. To estimate a change, use `VisitMeanChange(1, 2)` so that the
joint fit accounts for covariance. In Julia, `VisitPairTransition` and
`ConditionalAcquisition` are directly supported by [`bind_observations`](@ref),
[`observation_payload`](@ref), and [`to_observation_julia_code`](@ref) for
joint transition and conditional acquisition estimation; in the interactive
Studio drawer, acquisition queries continue to report eligibility only, where
an initially positive animal lies outside the denominator even if both
reference results are present.

### Read the diagnostics

- **Declared assumptions** include independent subjects, sequential missingness
  at random for the entire outcome trajectory and positivity. For fitted
  recording probabilities, use only information available before the
  recording decision. An empty history gives an intercept-only logistic fit.
- **Checks on these records** include contributing counts, maximum weights,
  effective sample sizes and contrast rank. A constant score adds no information.
  A zero-rank contrast can leave the WOV estimate and uncertainty intact.
  An unsupported reference equation can instead prevent a fit. Inspect the
  relevant visit set before simplifying its model.
- **Unresolved questions** include prediction leakage and dependence on an
  unrecorded outcome. Good numerical support cannot establish the recording
  assumptions.

To reproduce the fitted result, evaluate the following source in a session
with `df` available. Code generated from a specification with a probability
matrix also requires `recording_probabilities` in the same row and visit order.

```@example records
println(to_observation_julia_code(study; method = :va_ppi_f))
```

### Experimental double robustness

For a singleton `LongitudinalLinearModel`, opt in with
`experimental = true`, `method = :dr_va_ppi_f` or `:dr_va_ppi_m` and a
`conditional_means` vector naming the external conditional means at each visit.
A structural visit uses its recorded outcome. The conditional means and
prediction scores serve distinct purposes. With misspecified recording
probabilities the means must be correct, the true and working recording
models must condition on common information, and the masked prediction score
must be conditionally centred at its population root. See
[Li, Chen and Wu, Theorem 2 and Supplement §S3.9](https://arxiv.org/html/2612.15781v1).
The [validation study](https://github.com/SimonAB/causal-dynamics-book/blob/main/scripts/stress_harness/PPI_VALIDATION.md)
found finite-sample bias with miscalibrated scores even under correct
recording probabilities. Treat this option as experimental.

### Compare measurement designs under a budget

Before collecting records, compare how alternative testing schedules allocate
reference tests across visits. Consider ``n = 100`` animals observed over
``5`` scheduled visits, where baseline (``t = 0``) is recorded in every animal
and a budget of ``200`` additional reference tests is distributed across the
four follow-ups:

- **Independent random panels** select an expected ``50`` animals independently
  at each follow-up, yielding ``25`` expected paired reference results between
  any two follow-up visits.
- **A common panel** selects ``50`` animals once and retests the same panel at
  all follow-ups, yielding ``50`` paired results but no newly sampled animals
  after the first follow-up. Because panel membership is set by a single
  selection event, subsequent testing is deterministic given the first draw;
  `CausalWorkbench` blocks repeated visit-wise inverse-probability weighting for
  this design because its inclusion probability belongs to the sampled panel as
  a whole rather than independent visit-wise draws.
- **Preferential retesting** increases follow-up testing after a recorded
  positive, calibrated on an independent pilot so positivity is preserved and
  realised cost matches the target budget in expectation.

Use `observation_design_summary` to inspect expected counts and pairwise
overlap before running a simulation. Setting `budget_mode = :exact` models
sampling a predetermined count without replacement at each follow-up.
Without-replacement draws induce dependence between subjects. The default
visit-wise inference requires independent subjects and is available for the
supported Bernoulli designs (`budget_mode = :expected`). The finite-cohort
option below handles exact-budget independent visits and common panels.

```julia
using CausalWorkbench

summary = observation_design_summary(; n = 100, visits = 5, budget = 200,
    budget_mode = :expected)
sim = simulate_observation_designs(; n = 100, budget = 200, seed = 813,
    pilot_seed = 913, noise = 0.7, calibration_shift = 0.0,
    budget_mode = :expected)
cohort = compare_observation_designs(sim; method = :va_ppi_f, level = 0.95,
    correction = :none)
mc = evaluate_observation_designs_mc(; n_reps = 200, n = 100, budget = 200,
    seed = 813)
```

`simulate_observation_designs` holds subjects, latent innovations, instrument
errors, and sampling uniforms constant across comparable scenarios while
allowing instrument noise, score calibration, and recording dependence
(including an MNAR scenario as a deliberate violation) to vary independently.
`compare_observation_designs` returns single-cohort point estimates and
interval bounds; it never reports an empirical coverage rate for a single
cohort or an unsupported design, because coverage, bias, and RMSE are
properties of repeated sampling. Pass `target = :pair_transition` or
`target = :conditional_acquisition` (with `from` and `to` visit indices) to
compare `VisitPairTransition` and `ConditionalAcquisition` across supported
designs while continuing to block `:common_panel` and `:exact` budgets. Use
`evaluate_observation_designs_mc` to report repeated-simulation bias, RMSE,
empirical coverage, Monte Carlo uncertainty, and failed-fit counts.

For pointwise means in the realised finite cohort, pass
`compare_observation_designs(sim; method = :wov, design_aware = true)`. This
enables simple random sampling without replacement for exact independent visits
and for common panels under either budget mode. An expected-budget common panel
uses the same formula conditional on its realised size. At a visit with `m`
sampled subjects out of `n`, the variance estimate is the sample variance divided
by `m`, multiplied by the finite-population correction `1 - m/n`. The WOV
interval uses a Student t reference with `m - 1` degrees of freedom. Its
coverage for a given finite cohort is approximate. See [Cochran,
*Sampling Techniques*, 3rd ed., Chapter 2](https://www.wiley.com/en-us/Sampling+Techniques%2C+3rd+Edition-p-9780471162407).

With a score available for every cohort member, both `:va_ppi_f` and
`:va_ppi_m` select the same regression-adjusted calculation in this path.
Let ``\bar x_s`` and ``\bar x_N`` be the sampled and cohort-wide score means,
and let ``\widehat\beta`` and ``\mathrm{SSE}`` be the slope and residual sum
of squares from regressing sampled outcomes on scores with an intercept.
The adjusted mean is ``\bar y_s+\widehat\beta(\bar x_N-\bar x_s)``. Its
estimated prediction error variance is

```math
\frac{\mathrm{SSE}}{m-2}
\left[\frac{1-m/n}{m}
+\frac{(\bar x_N-\bar x_s)^2}{\sum_{i\in s}(x_i-\bar x_s)^2}\right].
```

The second term in brackets accounts for slope uncertainty when the sample
and cohort score means differ. The Student t reference has `m - 2` residual
degrees of freedom. It follows from a model with a linear conditional mean
and independent, homoskedastic Gaussian outcome errors given the cohort scores
and sampled set. For binary outcomes the interval is a working approximation.
When the conditional mean curves or error variance changes with the score,
the Student interval can miss the cohort mean too often, especially with
five to ten observations. A few subjects with extreme scores can have a
large influence on the fitted slope. Curvature can also bias the adjusted
mean. Refitting after each deletion may widen the interval while leaving
that bias unchanged.

For a small panel, compare observed and cohort score ranges and inspect
residuals against scores. If the sample omits a region where the response
might curve, record the extrapolation and assess coverage under plausible
response laws before using the interval to guide a decision. A variance
estimate that is accurate on average can still accompany frequent misses
in one tail. Check both tails separately.
See [Royall and Cumberland (1981), *JASA* 76, 924–930](https://doi.org/10.1080/01621459.1981.10477742)
and [the derivation in their proceedings paper, §2.1, Eq. (2.2)](https://www.asasrms.org/Proceedings/papers/1979_030.pdf).

Inspect `interval_diagnostics` for the interval method, sample size,
residual degrees of freedom and contribution from slope uncertainty. For
`:linear_prediction_t` visits, `interval_diagnostics` also records
`score_range_coverage` (the fraction of the full cohort score range
``[\min x, \max x]`` spanned by the sampled scores), `curvature_warning`,
and `warning_reason`. The diagnostic flags `curvature_warning = true` without
replacing the linear-prediction interval when `score_range_coverage < 0.75`
(substantial extrapolation beyond the sampled score range) or when ``m \ge 4``
and a prespecified quadratic term in the centred, scaled sampled scores explains
a large share of the linear residuals (``R^2_{\mathrm{quad}} > 0.75`` at
``m = 4`` or ``R^2_{\mathrm{quad}} > 0.50`` for ``m \ge 5``). Non-adjusted and
census visits keep `score_range_coverage = 1.0`, `curvature_warning = false`, and
`warning_reason = nothing`. A cohort-wide
constant score uses the unadjusted calculation. In a partial sample, regression
adjustment requires at least three observations and variation in sampled scores.
The unadjusted calculation requires at least two observations. If any visit
has insufficient support or no estimable residual variation, the comparison
returns `status = :blocked` and the reason. A fully observed visit, including a
one-subject cohort, directly determines its cohort mean and has zero sampling
variance. The table's `truth` field contains the generating population mean.
Intervals are marginal by visit. Common-panel selection induces covariance
between visits, so this path accepts only single-visit means with
`correction = :none`. Joint targets and repeated-simulation coverage still
require their own design-aware calculations.

### Export offline widgets and read-only MCP summaries

Embed precomputed synthetic comparisons in static Quarto pages or reports with
`export_observation_widget` and `write_observation_widget`:

```julia
html = export_observation_widget(scenarios; title = "Longitudinal surveillance",
    seed = 813)
write_observation_widget("observation_widget.html", scenarios;
    title = "Longitudinal surveillance", seed = 813)
```

The exported HTML displays the available synthetic scenarios and method choices,
disables controls that require a live Julia session, and includes reproducible
Julia source carrying model times, column mappings, masks, assumptions, seed,
package versions, and the requested method.

For automated inspection in a local session, attach a validated binding via
`WorkbenchAgentSession(; observation_binding = bound)` to expose the read-only
MCP tools `observation_support` and `observation_estimate`. Both route through
the same validated observation pipeline as `observation_payload` and return
aggregate diagnostics and estimates only. Static widgets, shared rooms, and MCP
responses enforce a strict privacy boundary: raw subject records, subject
identifiers, individual influence values, and private file paths are excluded.
