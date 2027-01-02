# SPDX-License-Identifier: MIT

"""
    CausalWorkbench

Interactive causal modelling workbench for *Causal Dynamics of Complex Systems*,
mounting `DAGMakie.jl`'s browser DAG Studio alongside `CausalDynamics.jl`
temporal unrolling, executable shared-`U` counterfactual simulation, data
falsification, certificate-gated `CausalTargeted.jl` estimation, zero-server
Quarto HTML widgets, and a local JSON-RPC 2.0 / MCP agent command bus.
"""
module CausalWorkbench

using DAGMakie
using CausalDynamics
using CausalInference
using CausalTargeted
import CausalMediation
using DataFrames
using Graphs
using LinearAlgebra
using Random
using Statistics
using Bonito: Bonito, DOM, Observable, @js_str, on

include("temporal_bridge.jl")
include("simulation_bridge.jl")
include("data_bridge.jl")
include("estimation_bridge.jl")
include("mediation_bridge.jl")
include("temporal_panel.jl")
include("simulation_panel.jl")
include("data_panel.jl")
include("observation_bridge.jl")
include("observation_estimation.jl")
include("observation_code.jl")
include("observation_analysis.jl")
include("observation_panel.jl")
include("observation_designs.jl")
include("observation_export.jl")
include("uncertainty_bridge.jl")
include("quarto_export.jl")
include("dynamic_panel.jl")
export DynamicWorkbenchSession, dynamic_model_payload, dynamic_model_command!, dynamic_model_panel, export_dynamic_widget
include("mcp_bridge.jl")
include("terminal_qr.jl")
include("shared_workbench.jl")
include("project_script.jl")
include("project_panel.jl")

function __init__()
    DAGMakie._STUDIO_ENHANCER[] = _workbench_dag_studio
    return nothing
end

export to_temporal_spec, from_temporal_spec, from_temporal_unrolling, unroll_state, diagnose_longitudinal_query
export to_temporal_julia_code, workbench_temporal_payload
export NodeMechanism, ExecutableIntervention, simulate_workbench
export workbench_simulation_payload
export bind_observations, observation_payload, to_observation_julia_code
export observation_design_summary, simulate_observation_designs
export compare_observation_designs, evaluate_observation_designs_mc
export export_observation_widget, write_observation_widget
export bind_data_columns, implied_independences, test_implications
export estimate_from_workbench, to_estimation_julia_code, workbench_data_payload
export export_quarto_widget, write_quarto_widget
export WorkbenchAgentSession, register_uncertainty!, mcp_tool_schemas, handle_jsonrpc, serve_mcp_stdio
export workbench_uncertainty_summary, compare_policies_workbench, workbench_trajectory_bands
export workbench_uncertainty_payload, to_uncertainty_julia_code
export SharedWorkbenchRoom, SharedWorkbenchHandle, save_room, load_room
export dispatch_shared_command!, shared_workbench, share_workbench
export qr_matrix, terminal_qr, print_terminal_qr, qr_svg
export temporal_panel, simulation_panel, data_panel, workbench_drawer_panel
export enable_temporal_feedback!, causal_workbench, dag_studio
export CDCS_DAG_BEGIN, CDCS_DAG_END, dag_script_filename, to_project_julia_code
export save_dag_script, load_dag_script, load_workbench_file
export dag_templates, dag_template, canvas_status_summary, project_script_panel

using PrecompileTools: @setup_workload, @compile_workload

@setup_workload begin
    @compile_workload begin
        _s = DAGState(; graph_kind = :digraph)
        apply_command!(_s, AddNode(NodeID("A"), "Treatment"; position = (0.0, 1.5),
            metadata = Dict(:temporal_support => :pointwise, :value_representation => :event)))
        apply_command!(_s, AddNode(NodeID("Y"), "Burden"; position = (2.0, 1.5),
            metadata = Dict(:temporal_support => :pointwise, :value_representation => :state)))
        apply_command!(_s, AddEdge(NodeID("A"), NodeID("Y"); lag = 0))
        apply_command!(_s, AddEdge(NodeID("Y"), NodeID("A"); lag = 1))
        apply_command!(_s, SetQuery(DAGQuery(exposure = [NodeID("A")], outcome = [NodeID("Y")])))
        unroll_state(_s, 2)
        simulate_workbench(_s, 2; n_draws = 16, seed = 1)
        workbench_temporal_payload(_s, 2)
    end
end

end # module
