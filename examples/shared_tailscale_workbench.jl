# SPDX-License-Identifier: MIT
# Launch a live multi-editor Causal Workbench with automatic Tailscale Funnel/Serve:
#
#   CW_TOKEN="lab-2026" julia --project=. --threads=auto \
#     packages/CausalWorkbench.jl/examples/shared_tailscale_workbench.jl
#
# Optional env vars:
#   CW_PORT      (default: 8091)
#   CW_SHARE     (:funnel / :serve / :local; default: funnel)
#   CW_TOKEN     (optional ?token= access guard; default: auto-generated)
#   CW_ROOM_FILE (default: <tempdir>/cdcs_shared_room.json)

using DAGMakie, CausalDynamics, CausalWorkbench, Bonito

port = parse(Int, get(ENV, "CW_PORT", "8091"))
share = Symbol(get(ENV, "CW_SHARE", "funnel"))
token = haskey(ENV, "CW_TOKEN") ? ENV["CW_TOKEN"] : :auto
persist_path = get(ENV, "CW_ROOM_FILE", joinpath(tempdir(), "cdcs_shared_room.json"))

# Seed state used if `persist_path` does not yet exist.
seed = DAGState(; graph_kind = :digraph)
apply_command!(seed, AddNode(NodeID("G"), "Genotype"; position = (0.0, 3.0),
    metadata = Dict(
        :temporal_support => :global,
        :value_representation => :attribute,
        :referent_id => :host,
    )))
apply_command!(seed, AddNode(NodeID("A"), "Treatment"; position = (0.0, 1.5),
    metadata = Dict(
        :temporal_support => :pointwise,
        :value_representation => :event,
    )))
apply_command!(seed, AddNode(NodeID("L"), "ImmuneState"; position = (2.0, 2.5),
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
apply_command!(seed, AddNode(NodeID("Y"), "Burden"; position = (4.0, 1.5),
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
apply_command!(seed, AddEdge(NodeID("G"), NodeID("L"); lag = 0))
apply_command!(seed, AddEdge(NodeID("A"), NodeID("L"); lag = 0))
apply_command!(seed, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
apply_command!(seed, AddEdge(NodeID("L"), NodeID("Y"); lag = 0))
apply_command!(seed, AddEdge(NodeID("Y"), NodeID("L"); lag = 1))
apply_command!(seed, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))

room = dag_studio(
    seed;
    port = port,
    horizon = 3,
    share = share,
    token = token,
    persist_path = persist_path,
)
println(room)
println("Press Ctrl-C to stop (automatically disables Tailscale Funnel/Serve).")
try
    wait(Condition())
finally
    close(room)
end
