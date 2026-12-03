# Interactive Temporal DAG Case Studies

Three reproducible case studies from [*Causal Dynamics of Complex Systems*](https://simonab.github.io/causal-dynamics-book/) use `CausalWorkbench.jl` alongside `CausalDynamics.jl` to unroll discrete-time causal models, check transition edge parity between `workbench_temporal_payload` and `unroll_temporal_dag`, and open each temporal specification in `dag_studio(...)` for interactive horizon scrubbing.

Each launch snippet below runs from the CDCS repository root in an interactive Julia session started with `julia --project=. --threads=1 -i` (the showcase scripts include `scripts/ensure_packages.jl` to load the local workspace packages).

## Sugihara et al. (2012): Direct Coupling vs Shared Latent Driver

**Primary citation:** Sugihara, G., May, R., Ye, H., Hsieh, C., Deyle, E., Fogarty, M., & Munch, S. (2012). Detecting causality in complex ecosystems. *Science*, *338*(6106), 496–500. [doi:10.1126/science.1227079](https://doi.org/10.1126/science.1227079).

The showcase in `scripts/showcases/sugihara/intervention.jl` constructs two `DiscreteTimeCDM` models whose factual ``(x, y)`` trajectories agree to machine precision (``4.44 \times 10^{-16}`` over ``n = 320`` steps) by rotating two independent standard normal innovations:

- **Direct coupling (`intervention_graph(true)`):** ``X_{t-1}`` enters ``Y_t`` directly alongside ``\text{Residual}_{t-1}`` and autoregressive memory ``Y_{t-1} \to Y_t``. Under a unit pulse intervention ``\operatorname{do}(x_{160} \mathrel{+}= 1)``, `CausalDynamics.counterfactual` recovers the analytic lag-1 response ``0.560``, decaying as ``0.56 \times 0.45^{k-1}``.
- **Shared latent driver (`intervention_graph(false)`):** an unobserved driver ``U`` enters ``X_t`` contemporaneously (``U_t \to X_t``) and ``Y_{t+1}`` at lag 1 (``U_{t-1} \to Y_t``), with autoregressive memory ``Y_{t-1} \to Y_t`` and no causal edge from ``X`` to ``Y``. Under ``\operatorname{do}(x_{160} \mathrel{+}= 1)``, the counterfactual response is ``0.000`` at every lag even though observational Granger causality and convergent cross mapping cannot separate the two models.

`scripts/showcases/sugihara/temporal_figure.jl` extracts the ``t = 1 \to t = 2`` transitions via `CausalWorkbench.workbench_temporal_payload(state, 2)` and verifies exact edge-set equality against `CausalDynamics.unroll_temporal_dag(spec, 2)`.

![Observationally equivalent direct-coupling and shared-latent-driver temporal transitions from Sugihara et al. (2012)](assets/showcases/sugihara_temporal_graphs.svg)

Launch either specification in `CausalWorkbench`:

```julia
include("scripts/showcases/sugihara/intervention.jl")
CausalWorkbench.dag_studio(intervention_graph(false); horizon=3)
# Or inspect the direct-coupling model:
# CausalWorkbench.dag_studio(intervention_graph(true); horizon=3)
```

## Miguel & Kremer (2004): Helminth Transmission and School Attendance

**Primary citation:** Miguel, E., & Kremer, M. (2004). Worms: identifying impacts on education and health in the presence of treatment externalities. *Econometrica*, *72*(1), 159–217. [doi:10.1111/j.1468-0262.2004.00481.x](https://doi.org/10.1111/j.1468-0262.2004.00481.x). Companion replication audit and archive: Aiken et al. (2015), [doi:10.1093/ije/dyv127](https://doi.org/10.1093/ije/dyv127); Harvard Dataverse v2.1, [doi:10.7910/DVN/28038](https://doi.org/10.7910/DVN/28038).

The showcase in `scripts/showcases/miguel_kremer/cdm.jl` embeds parameters from the Primary School Deworming Project (PSDP) in western Kenya into a semi-annual (6-month step) `TemporalDAGSpec` (`entity = :school`) and `DiscreteTimeCDM` calibrated to `52.0%` baseline moderate-to-heavy helminth prevalence and `75.0%` school participation:

- **Assigned and latent nodes:** local mass drug administration (`:mda_local`), neighbouring 0–3 km mass drug administration (`:mda_near`), latent environmental egg reservoir (`:reservoir`), school infection prevalence (`:infection`), and school participation (`:attendance`).
- **Feedback edges:** lagged neighbourhood treatment, prior reservoir, and prior infection update ``\text{reservoir}_t``; local treatment and current reservoir drive ``\text{infection}_t`` alongside ``\text{infection}_{t-1} \to \text{infection}_t``; and current infection plus ``\text{attendance}_{t-1}`` determine ``\text{attendance}_t``.

Over 5 years (`horizon = 10`, 2,000 paired shared-``U`` trajectories), a single Year-1 pulse exhibits `+9.66` percentage points of prevalence rebound between Year 1 and Year 5, whereas coordinated biannual treatment yields `-32.01` percentage points lower prevalence and `+10.72` percentage points higher attendance at Year 5 than uncoordinated annual local treatment. `scripts/showcases/miguel_kremer/temporal_figure.jl` verifies exact edge parity between `CausalWorkbench.workbench_temporal_payload(state, 2)` and `CausalDynamics.unroll_temporal_dag(spec, 2)`.

![Two-slice semi-annual helminth transmission and school attendance transition from Miguel & Kremer (2004)](assets/showcases/miguel_kremer_temporal_graph.svg)

Launch the temporal graph in `CausalWorkbench`:

```julia
include("scripts/showcases/miguel_kremer/cdm.jl")
CausalWorkbench.dag_studio(miguel_kremer_temporal_spec(); horizon=3)
```

## Bracho-Estévanez et al. (2026): Migratory Bird Seed Dispersal

**Primary citation:** Bracho-Estévanez, C. A., González-Moreno, P., Onrubia, A., Rösner, S., Morales, J. M., & González-Varo, J. P. (2026). Migrant frugivorous birds assist plants in tracking climate change: a first spatially explicit approach. *Journal of Ecology*, *114*(11), e70483. [doi:10.1111/1365-2745.70483](https://doi.org/10.1111/1365-2745.70483). Companion movement and retention study and archive: Bracho-Estévanez et al. (2025), [doi:10.1098/rspb.2025.1545](https://doi.org/10.1098/rspb.2025.1545); Figshare v1, [doi:10.6084/m9.figshare.31190359.v1](https://doi.org/10.6084/m9.figshare.31190359.v1).

The showcase in `scripts/showcases/morales/cdm.jl` models timed seed ingestion during songbird migration using `TemporalDAGSpec(; entity = :bird, ...)` and `DiscreteTimeCDM`:

- **Mixed temporal supports:** three `GlobalSupport()` attribute nodes (`:departure_step`, `:retention_steps`, and the intervened `:ingestion_time`) enter pointwise state and event nodes (`:position`, `:ingested_at`, `:deposited`, and `:deposition_location`).
- **Step ordering:** movement precedes ingestion within each step (`departure_step -> position -> ingested_at` at lag 0), ingestion state persists across steps (`ingested_at -> ingested_at` at lag 1), retention duration triggers deposition (`ingested_at -> deposited` at lag 1, `retention_steps -> deposited` at lag 0), and current position together with deposition determines `deposition_location`.

Across 20,000 paired draws of departure and retention (8,936 eligible at the stopover for both schedules), delaying ingestion from step 1 to step 2 increases deposition away from the stopover by step 12 from `45.8%` to `60.8%` (`+14.97` percentage points, paired Monte Carlo standard error `0.42` percentage points). `scripts/showcases/morales/temporal_figure.jl` checks full edge parity between `CausalWorkbench.workbench_temporal_payload(state, 2)` and `CausalDynamics.unroll_temporal_dag(spec, 2)` before rendering the ``t = 1 \to t = 2`` transition.

![One-step migratory seed ingestion, bird movement, and deposition transition from Bracho-Estévanez et al. (2026)](assets/showcases/morales_temporal_graph.svg)

Launch the temporal graph in `CausalWorkbench`:

```julia
include("scripts/showcases/morales/cdm.jl")
CausalWorkbench.dag_studio(morales_temporal_spec(); horizon=3)
```
