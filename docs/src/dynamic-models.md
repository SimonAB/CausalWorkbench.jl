## Dynamic causal models

The experimental dynamic panel inspects a supplied CausalDynamics model. It
keeps solvability, numerical accuracy, process identification and identification
from records distinct. Its graph transformations and proofs are delegated to
CausalDynamics; the Workbench does not infer support conditions from diagrams.

In **Paths**, start with **Graph**. Select a process, then switch to a time
partition or visit graph to follow its referent. The table describes the
original mechanisms. **Compare paths** shows the factual and intervention
trajectories with distinct line styles and reports their difference at the
final time.

In **Proof**, choose the intervention and outcome, then select **Set effect**
to replace the current query. **Search** looks for a short derivation.
Checking a single rule reports its result separately from the saved
derivation. Use **Replay proof** to return to the steps. Expand an outstanding
premise to inspect its scope. Recording an assumption invalidates the saved
proof. Search again to see the conditional result. A static export lets the
reader inspect the saved evidence without running new calculations.

```julia
using CausalDynamics, CausalWorkbench
model = dscm_example()
query = PathEffectQuery(outcome=:P, intervention=:I)
session = DynamicWorkbenchSession(model; partition=[0, last(model.tspan)/2, last(model.tspan)],
    observation_times=[0, last(model.tspan)], retained=[:P, :I, :N], query,
    julia_code="using CausalDynamics\nmodel = dscm_example()")
dynamic_model_command!(session, :search)
html = export_dynamic_widget(session)
```

Mount `dynamic_model_panel(session)` beside the graph using the Studio `panels`
keyword, or pass `dynamic_model=session` to `workbench_drawer_panel`. The four
views expose mechanisms and evidence, representations linked by referent,
shared-noise path comparisons, and proof steps. Use `:simulate` with
`interventions=(do_pin(:I, 1.0),)` for a live comparison. This comparison is
conditional on the supplied generative coupling and does not perform abduction.

Use `dynamic_model_command!(session, :update; model=new_model)` after changing
mechanisms or assumptions. Partition, query and Studio semantic edits also
invalidate existing proofs. Direct mutation outside this API must be followed
by `:update`. Replaying a stale proof is refused. A conditional proof retains
its outstanding obligations and does not grant permission to estimate.

For a successful conditional derivation, expand an unresolved premise in
**Proof**, state why it applies and cite its source. Recording the assumption
invalidates the previous result. Search again to see it marked as assumed.
For example, given a conditional proof with at least one unresolved premise,
the equivalent Julia command is

```julia
dynamic_model_command!(session, :assume; index=1,
    justification="The model class is stipulated for this comparison",
    source="Study protocol, model specification")
dynamic_model_command!(session, :search)
```

The index refers to the obligations of the current proof. The live form
can record an assumption, never promote it to established evidence.
A rule check refers to the proposed step and can fail even when another
derivation succeeds. Select **Replay proof** to return to the saved derivation.

The static export permits inspection of precomputed graphs and proof steps,
including theorem references and replay evidence; it does not execute new
numerical solutions. Download its JSON record for audit. Supply the model's
construction script in `julia_code`: arbitrary Julia closures cannot be
reconstructed from JSON. Recreate the session and call `:replay` in Julia for an
independent mathematical check. **Download Julia** includes the supplied
construction script, query and evidence, and reconstructs the default seeded
pin comparison. For custom solver options or policies pass a corresponding
`simulation_code` to `:simulate`. Run exported scripts only after inspecting
the supplied construction code.

The path-level interpretation follows Boeken and Mooij's
[dynamic structural causal models](https://arxiv.org/html/2406.01161v4) and
[extended causal SDE treatment](https://arxiv.org/html/2607.12140v3), with the
hypotheses and absolute-continuity obligations recorded by CausalDynamics.
