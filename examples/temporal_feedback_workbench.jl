# SPDX-License-Identifier: MIT
# Launch the two-pane Causal Workbench on a host–parasite feedback graph
# (Genotype → ImmuneState ↔ Burden, with Treatment → ImmuneState and Treatment → Burden):
#   julia --project=. packages/CausalWorkbench.jl/examples/temporal_feedback_workbench.jl

using DAGMakie, CausalDynamics, CausalWorkbench, Bonito

state = DAGState(; graph_kind = :digraph)
apply_command!(state, AddNode(NodeID("G"), "Genotype"; position = (0.0, 3.0),
    metadata = Dict(
        :temporal_support => :global,
        :value_representation => :attribute,
        :referent_id => :host,
    )))
apply_command!(state, AddNode(NodeID("A"), "Treatment"; position = (0.0, 1.5),
    metadata = Dict(
        :temporal_support => :pointwise,
        :value_representation => :event,
    )))
apply_command!(state, AddNode(NodeID("L"), "ImmuneState"; position = (2.0, 2.5),
    metadata = Dict(
        :temporal_support => :pointwise,
        :value_representation => :state,
        :mechanism => NodeMechanism(
            intercept = 0.2,
            weights = Dict(:G => 0.4, :A => 0.5, :Y => 0.6),
            noise_sd = 0.3,
            link = :linear,
        ),
    )))
apply_command!(state, AddNode(NodeID("Y"), "Burden"; position = (4.0, 1.5),
    metadata = Dict(
        :temporal_support => :pointwise,
        :value_representation => :interval_summary,
        :mechanism => NodeMechanism(
            intercept = 1.5,
            weights = Dict(:A => -0.8, :L => -0.7),
            noise_sd = 0.3,
            link = :softplus,
        ),
    )))

apply_command!(state, AddEdge(NodeID("G"), NodeID("L"); lag = 0))
apply_command!(state, AddEdge(NodeID("A"), NodeID("L"); lag = 0))
apply_command!(state, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
apply_command!(state, AddEdge(NodeID("L"), NodeID("Y"); lag = 0))
apply_command!(state, AddEdge(NodeID("Y"), NodeID("L"); lag = 1))
apply_command!(state, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

server = dag_studio(state; port = 8091, horizon = 3)
println("Causal Workbench ready at http://127.0.0.1:8091 (Ctrl-C to stop)")
wait(Condition())
