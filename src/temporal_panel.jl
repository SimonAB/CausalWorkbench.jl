# SPDX-License-Identifier: MIT

const WORKBENCH_ASSETS = joinpath(dirname(@__DIR__), "assets")

"""
    workbench_temporal_payload(state::DAGState, T::Int) -> NamedTuple

Build a JSON-serialisable snapshot of the temporal unrolling at horizon `T`,
including longitudinal diagnostics and runnable `CausalDynamics` Julia code.
"""
function workbench_temporal_payload(state::DAGState, T::Int)
    try
        unrolled = unroll_state(state, T)
        code = to_temporal_julia_code(state, T)
        return (;
            horizon = T,
            nodes = unrolled.nodes,
            edges = unrolled.edges,
            longitudinal = unrolled.longitudinal,
            diagnostics = unrolled.diagnostics,
            code,
            error = nothing,
        )
    catch err
        err isa ArgumentError || rethrow()
        msg = sprint(showerror, err)
        if occursin("acyclic", msg)
            msg *= " Feedback edges require lag ≥ 1 — select 'Directed (lag 1)' in the toolbar before drawing the reverse edge."
        end
        return (;
            horizon = T,
            nodes = NamedTuple[],
            edges = NamedTuple[],
            longitudinal = nothing,
            diagnostics = String[],
            code = "",
            error = msg,
        )
    end
end

"""
    temporal_panel(initial_horizon::Int = 3)

Return a `DAGMakie` studio side-panel constructor rendering the live
Time-Scrubber, orthogonal temporal metadata inspector, longitudinal
diagnostics, and `CausalDynamics` Julia code drawer.
"""
function temporal_panel(initial_horizon::Int = 3)
    0 <= initial_horizon <= 20 || throw(ArgumentError("initial_horizon must lie in 0:20."))
    script = Bonito.JSCode([Bonito.JSString(read(joinpath(WORKBENCH_ASSETS, "temporal_panel.js"), String))])
    style = read(joinpath(WORKBENCH_ASSETS, "temporal_panel.css"), String)
    return function (session, studio, commands, responses)
        horizon = Observable(initial_horizon)
        last_sem_rev = Ref(studio.state.semantic_revision)
        payload = Observable(Bonito.JSON.json(workbench_temporal_payload(studio.state, initial_horizon)))
        refresh() = begin
            last_sem_rev[] = studio.state.semantic_revision
            payload[] = Bonito.JSON.json(workbench_temporal_payload(studio.state, horizon[]))
        end
        on(session, horizon) do _
            refresh()
        end
        on(session, responses) do _
            studio.state.semantic_revision == last_sem_rev[] && return
            refresh()
        end
        host = DOM.div()
        Bonito.onload(session, host, js"""
            (element) => {
                $(script)
                mountTemporalPanel(element, $(horizon), $(payload), $(commands), $(responses));
            }
        """)
        return DOM.div(DOM.style(style), host)
    end
end

"""
    _EnableFeedbackEdge(src, dst, lag)

Internal `DAGMakie.Command` that atomically promotes a `:dag` state to
`:digraph` and adds a directed lagged edge `src → dst` with `lag ≥ 1`,
preserving full undo/redo history.
"""
struct _EnableFeedbackEdge <: DAGMakie.Command
    src::NodeID
    dst::NodeID
    lag::Int
end

function DAGMakie._apply!(snapshot::DAGMakie.DAGSnapshot, cmd::_EnableFeedbackEdge)
    sem = snapshot.semantics
    haskey(sem.nodes, cmd.src) || throw(ArgumentError("Unknown node ID $(repr(cmd.src.value))."))
    haskey(sem.nodes, cmd.dst) || throw(ArgumentError("Unknown node ID $(repr(cmd.dst.value))."))
    cmd.lag >= 1 || throw(ArgumentError("Feedback edge lag must be ≥ 1, got $(cmd.lag)."))
    edges = copy(sem.edges)
    exists = any(e -> e.edge_type === Directed && e.src == cmd.src && e.dst == cmd.dst &&
                      something(e.lag, 0) == cmd.lag, edges)
    if !exists
        push!(edges, DAGEdgeState(cmd.src, cmd.dst, Directed, cmd.lag, Dict{Symbol, Any}()))
    elseif sem.graph_kind === :digraph
        return DAGMakie.NO_DAG_CHANGE
    end
    snapshot.semantics = DAGMakie.DAGSemantics(:digraph, copy(sem.nodes), copy(sem.order), edges)
    return DAGMakie.DAGChange(true, false, false)
end

"""
    enable_temporal_feedback!(state::DAGState, src::NodeID, dst::NodeID; lag::Int = 1) -> StateDiff

Promote `state` to `graph_kind = :digraph` (if currently `:dag`) and add the
directed lagged feedback edge `src → dst` at `lag ≥ 1` as a single atomic,
undoable command.
"""
function enable_temporal_feedback!(state::DAGState, src::NodeID, dst::NodeID; lag::Int = 1)
    return apply_command!(state, _EnableFeedbackEdge(src, dst, lag))
end

function _is_acyclic_unlagged(state::DAGState)
    sem = state.semantics
    any(e -> something(e.lag, 0) > 0, sem.edges) && return false
    any(e -> e.src == e.dst, sem.edges) && return false
    n = length(sem.order)
    idx = Dict{NodeID, Int}(id => i for (i, id) in enumerate(sem.order))
    g = SimpleDiGraph(n)
    for e in sem.edges
        e.edge_type === Directed || continue
        u = get(idx, e.src, 0)
        v = get(idx, e.dst, 0)
        (u > 0 && v > 0) && add_edge!(g, u, v)
    end
    return !is_cyclic(g)
end

function _can_demote_to_dag(state::DAGState; allow_strip_support::Bool = false)
    _is_acyclic_unlagged(state) || return false
    state.semantics.graph_kind === :digraph && return true
    any(e -> e.lag == 0, state.semantics.edges) && return true
    if allow_strip_support
        return any(nd -> haskey(nd.metadata, :temporal_support), values(state.semantics.nodes))
    end
    return false
end

function _demote_to_dag_in_place!(
    state::DAGState;
    strip_temporal_support::Bool = false,
    stash::Union{Nothing, Dict{NodeID, Any}} = nothing,
)
    _can_demote_to_dag(state; allow_strip_support = strip_temporal_support) || return false
    sem = state.semantics
    new_nodes = copy(sem.nodes)
    changed = sem.graph_kind !== :dag
    new_edges = DAGEdgeState[]
    for e in sem.edges
        if e.lag == 0
            push!(new_edges, DAGEdgeState(e.src, e.dst, e.edge_type, nothing, copy(e.metadata)))
            changed = true
        else
            push!(new_edges, e)
        end
    end
    if strip_temporal_support
        for (nid, nd) in sem.nodes
            if haskey(nd.metadata, :temporal_support)
                stash !== nothing && (stash[nid] = nd.metadata[:temporal_support])
                m = copy(nd.metadata)
                delete!(m, :temporal_support)
                new_nodes[nid] = DAGMakie.DAGNodeSemantics(nd.id, nd.label, nd.node_type, m)
                changed = true
            end
        end
    end
    changed || return false
    state.semantics = DAGMakie.DAGSemantics(:dag, new_nodes, copy(sem.order), new_edges)
    state.semantic_revision += 1
    return true
end

function _restore_temporal_support_in_place!(state::DAGState, stash::Dict{NodeID, Any})
    isempty(stash) && return false
    sem = state.semantics
    new_nodes = copy(sem.nodes)
    changed = false
    for (nid, sup) in stash
        haskey(sem.nodes, nid) || continue
        nd = sem.nodes[nid]
        if !haskey(nd.metadata, :temporal_support)
            m = copy(nd.metadata)
            m[:temporal_support] = sup
            new_nodes[nid] = DAGMakie.DAGNodeSemantics(nd.id, nd.label, nd.node_type, m)
            changed = true
        end
    end
    empty!(stash)
    changed || return false
    state.semantics = DAGMakie.DAGSemantics(sem.graph_kind, new_nodes, copy(sem.order), copy(sem.edges))
    state.semantic_revision += 1
    return true
end

"""
    workbench_drawer_panel(; horizon = 3, data = nothing, initial_open = false,
        room = nothing, dynamic_model = nothing, share_url = nothing)

Return a `DAGMakie` studio side-panel constructor that wraps the Temporal
Unrolling, Executable Simulation, Data/LMTP and local Observation & Measurement panels in a live-toggleable
drawer:

- Starts collapsed (`initial_open = false`) for static DAG sessions so the
  studio stays uncluttered until needed, and expanded (`initial_open = true`)
  for temporal or data-bound sessions.
- Auto-expands whenever a lagged edge (`lag ≥ 1`) is added.
- Displays a one-click nudge to promote `:dag` → `:digraph` and add a `lag ≥ 1`
  edge if the user draws a cycle, self-loop, or lagged edge in static `:dag`
  mode.
- Automatically demotes an auto-promoted `:digraph` back to `:dag` (restoring
  static Pearlian identification and MathML) once all lagged/cyclic edges are
  removed or when the drawer is toggled off on an acyclic unlagged graph.
"""
function workbench_drawer_panel(;
    horizon::Int = 3,
    data::Union{Nothing, DataFrames.DataFrame} = nothing,
    initial_open::Bool = false,
    room = nothing,
    dynamic_model = nothing,
    share_url::Union{Nothing, AbstractString} = nothing,
)
    0 <= horizon <= 20 || throw(ArgumentError("horizon must lie in 0:20."))
    resolved_share_url = if share_url === nothing
        nothing
    else
        cleaned = strip(String(share_url))
        isempty(cleaned) ? nothing : cleaned
    end
    qr_svg_str = if resolved_share_url === nothing
        nothing
    else
        try
            qr_svg(resolved_share_url)
        catch err
            err isa ArgumentError ? nothing : rethrow()
        end
    end
    t_panel = temporal_panel(horizon)
    s_panel = simulation_panel(horizon)
    d_panel = data_panel(data)
    # Participant records stay in the local session, outside room synchronisation.
    observation = isnothing(room) ? _observation_panel(data) : nothing
    drawer_script = Bonito.JSCode([Bonito.JSString(read(joinpath(WORKBENCH_ASSETS, "workbench_drawer.js"), String))])
    drawer_style = read(joinpath(WORKBENCH_ASSETS, "workspace.css"), String)

    return function (session, studio, commands, responses)
        ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)
        auto_promoted = Ref(false)
        syncing = Ref(false)
        stashed_supports = Dict{NodeID, Any}()

        function _maybe_sync_demote!(; force::Bool = false, defer_notify::Bool = false)
            syncing[] && return false
            (force || auto_promoted[]) || return false
            if room !== nothing
                changed = lock(room.lock) do
                    _demote_to_dag_in_place!(
                        room.studio.state;
                        strip_temporal_support = force,
                        stash = force ? stashed_supports : nothing,
                    )
                end
                changed || return false
                auto_promoted[] = false
                push_shared() = begin
                    syncing[] = true
                    try
                        _broadcast_shared_snapshot!(room, string(session.id))
                    finally
                        syncing[] = false
                    end
                end
                defer_notify ? (@async push_shared()) : push_shared()
                return true
            else
                snap = lock(studio.lock) do
                    _demote_to_dag_in_place!(
                        studio.state;
                        strip_temporal_support = force,
                        stash = force ? stashed_supports : nothing,
                    ) || return nothing
                    ext.studio_snapshot(studio)
                end
                snap === nothing && return false
                auto_promoted[] = false
                push_local() = begin
                    syncing[] = true
                    try
                        responses[] = Bonito.JSON.json((; snapshot = snap))
                    finally
                        syncing[] = false
                    end
                end
                defer_notify ? (@async push_local()) : push_local()
                return true
            end
        end

        function _maybe_restore_supports!()
            isempty(stashed_supports) && return false
            if room !== nothing
                changed = lock(room.lock) do
                    _restore_temporal_support_in_place!(room.studio.state, stashed_supports)
                end
                changed || return false
                syncing[] = true
                try
                    _broadcast_shared_snapshot!(room, string(session.id))
                finally
                    syncing[] = false
                end
                return true
            else
                snap = lock(studio.lock) do
                    _restore_temporal_support_in_place!(studio.state, stashed_supports) || return nothing
                    ext.studio_snapshot(studio)
                end
                snap === nothing && return false
                syncing[] = true
                try
                    responses[] = Bonito.JSON.json((; snapshot = snap))
                finally
                    syncing[] = false
                end
                return true
            end
        end

        # Register auto-demote BEFORE child panels so they always refresh with the final state;
        # defer_notify=true ensures Bonito's WebSocket sync receives the demoted :dag snapshot LAST.
        on(session, responses) do _
            _maybe_sync_demote!(; force = false, defer_notify = true)
        end

        feedback_req = Observable("")
        on(session, feedback_req) do raw
            isempty(raw) && return
            try
                msg = Bonito.JSON.parse(raw)
                src = NodeID(string(msg["src"]))
                dst = NodeID(string(msg["dst"]))
                lag = max(1, Int(get(msg, "lag", 1)))
                if room !== nothing
                    was_dag = lock(room.lock) do
                        room.studio.state.semantics.graph_kind === :dag
                    end
                    was_dag && (auto_promoted[] = true)
                    _apply_shared_feedback!(room, string(session.id), src, dst, lag)
                else
                    snap = lock(studio.lock) do
                        studio.state.semantics.graph_kind === :dag && (auto_promoted[] = true)
                        enable_temporal_feedback!(studio.state, src, dst; lag = lag)
                        ext.studio_snapshot(studio)
                    end
                    syncing[] = true
                    try
                        responses[] = Bonito.JSON.json((; snapshot = snap))
                    finally
                        syncing[] = false
                    end
                end
            catch err
                @warn "Failed to enable temporal feedback edge" exception = (err, catch_backtrace())
            end
        end

        drawer_toggle = Observable("")
        on(session, drawer_toggle) do raw
            isempty(raw) && return
            try
                msg = Bonito.JSON.parse(raw)
                if get(msg, "open", true) == false
                    _maybe_sync_demote!(; force = true)
                else
                    _maybe_restore_supports!()
                end
            catch err
                @warn "Failed to handle drawer toggle" exception = (err, catch_backtrace())
            end
        end

        template_obs = Observable("")
        on(session, template_obs) do raw
            isempty(raw) && return
            try
                msg = Bonito.JSON.parse(raw)
                kind_str = strip(string(get(msg, "template", "")))
                isempty(kind_str) && return
                kind = Symbol(kind_str)
                new_state = dag_template(kind)
                if room !== nothing
                    lock(room.lock) do
                        apply_command!(room.studio.state, ext.ImportGraph(new_state))
                    end
                    empty!(stashed_supports)
                    auto_promoted[] = false
                    syncing[] = true
                    try
                        _broadcast_shared_snapshot!(room, string(session.id))
                    finally
                        syncing[] = false
                    end
                else
                    snap = lock(studio.lock) do
                        apply_command!(studio.state, ext.ImportGraph(new_state))
                        ext.studio_snapshot(studio)
                    end
                    empty!(stashed_supports)
                    auto_promoted[] = false
                    syncing[] = true
                    try
                        responses[] = Bonito.JSON.json((; imported = true, snapshot = snap))
                    finally
                        syncing[] = false
                    end
                end
            catch err
                @warn "Failed to load DAG template" exception = (err, catch_backtrace())
            end
        end

        template_select = DOM.select(
            DOM.option("Templates"; value = "", disabled = true, selected = true, hidden = true),
            [DOM.option(lbl; value = String(k)) for (k, lbl) in dag_templates()]...;
            class = "cw-template-select",
            var"aria-label" = "Load DAG template",
        )

        toggle_input = if initial_open
            DOM.input(; type = "checkbox", class = "cw-drawer-toggle", checked = true)
        else
            DOM.input(; type = "checkbox", class = "cw-drawer-toggle")
        end

        toggle_class = initial_open ? "cw-toggle-pill cw-toggle-pill-active" : "cw-toggle-pill"
        share_btn_kwargs = resolved_share_url === nothing ?
            (; type = "button", class = "cw-share-btn", title = "Share canvas link & QR code",
               var"aria-expanded" = "false", var"aria-haspopup" = "dialog") :
            (; type = "button", class = "cw-share-btn", title = "Share canvas link & QR code",
               var"aria-expanded" = "false", var"aria-haspopup" = "dialog",
               var"data-share-url" = resolved_share_url)
        share_btn = DOM.button("Share link"; share_btn_kwargs...)
        share_url_input = DOM.input(;
            type = "text",
            class = "cw-share-url-input",
            readonly = true,
            value = something(resolved_share_url, ""),
            var"aria-label" = "Shareable URL",
        )
        share_actions = DOM.div(
            DOM.button("Copy link"; type = "button", class = "cw-share-copy"),
            DOM.button("Share…"; type = "button", class = "cw-share-native", hidden = true);
            class = "cw-share-actions",
        )
        share_qr_node = if qr_svg_str === nothing
            DOM.div(; class = "cw-share-qr", hidden = true)
        elseif isdefined(Bonito, :RawHTML)
            DOM.div(Bonito.RawHTML(qr_svg_str); class = "cw-share-qr")
        else
            DOM.div(; class = "cw-share-qr", var"data-qr-svg" = qr_svg_str)
        end
        share_qr_actions = if qr_svg_str === nothing
            DOM.div(
                DOM.button("Save QR (PNG)"; type = "button", class = "cw-share-save-png"),
                DOM.button("Save QR (SVG)"; type = "button", class = "cw-share-save-svg");
                class = "cw-share-qr-actions",
                hidden = true,
            )
        else
            DOM.div(
                DOM.button("Save QR (PNG)"; type = "button", class = "cw-share-save-png"),
                DOM.button("Save QR (SVG)"; type = "button", class = "cw-share-save-svg");
                class = "cw-share-qr-actions",
            )
        end
        share_popover = DOM.div(
            DOM.div("Share canvas"; class = "cw-share-popover-title"),
            share_url_input,
            share_actions,
            share_qr_node,
            share_qr_actions;
            class = "cw-share-popover",
            hidden = true,
            role = "dialog",
            var"aria-label" = "Share canvas",
        )
        share_wrap = if resolved_share_url === nothing
            DOM.div(share_btn, share_popover; class = "cw-share-wrap")
        else
            DOM.div(share_btn, share_popover; class = "cw-share-wrap", var"data-share-url" = resolved_share_url)
        end
        bar = DOM.div(
            DOM.div(
                template_select,
                DOM.label(
                    toggle_input,
                    DOM.span("Analysis tools");
                    class = toggle_class,
                ),
                DOM.span(initial_open ? "On" : "Off";
                    class = initial_open ? "cw-drawer-status cw-drawer-status-on" : "cw-drawer-status"),
                share_wrap;
                class = "cw-drawer-controls",
            );
            class = "cw-drawer-bar",
        )

        nudge = DOM.div(
            DOM.span(""; class = "cw-nudge-text"),
            DOM.button("Add as lag-1 feedback & open Temporal Unrolling";
                type = "button", class = "cw-nudge-action"),
            DOM.button("Dismiss"; type = "button", class = "cw-nudge-dismiss"),
            ; class = "cw-nudge", hidden = true,
        )

        # Keep every panel mounted so switching tools preserves inputs, local
        # records and the existing Bonito subscriptions.
        function tool(name, panel)
            DOM.div(panel(session, studio, commands, responses); class="cw-tool cw-tool-$name")
        end
        body_children = (
            (isnothing(dynamic_model) ? () : (tool("paths",dynamic_model_panel(dynamic_model)),))...,
            tool("time",t_panel), tool("simulate",s_panel), tool("data",d_panel),
            (isnothing(observation) ? () : (tool("records",observation),))...,
        )
        body = if initial_open
            DOM.div(body_children...; class = "cw-drawer-body")
        else
            DOM.div(body_children...; class = "cw-drawer-body", hidden = true)
        end

        drawer_class = initial_open ? "cw-drawer" : "cw-drawer cw-drawer-is-collapsed"
        isnothing(data) || (drawer_class *= " cw-has-data")
        wrapper = DOM.div(
            DOM.style(read(joinpath(WORKBENCH_ASSETS,"temporal_panel.css"),String)),
            DOM.style(drawer_style),
            bar,
            nudge,
            body;
            class = drawer_class,
        )

        Bonito.onload(session, wrapper, js"""
            (element) => {
                $(drawer_script)
                mountWorkbenchDrawer(element, $(initial_open), $(feedback_req), $(drawer_toggle), $(commands), $(responses), $(template_obs));
            }
        """)

        return wrapper
    end
end

function _pre_unrolled_payload(
    state::DAGState,
    horizon::Int,
    has_horizon_builder::Bool;
    error::Union{Nothing, String} = nothing,
)
    pre = _unmeasured_prebaseline(state)
    pre_labels = [string(v, "[", t, "]") for (v, t) in pre]
    return (;
        horizon,
        has_horizon_builder,
        unmeasured_prebaseline = pre_labels,
        error,
    )
end

function _apply_horizon_builder!(
    studio,
    horizon_builder::Function,
    h::Int;
    initial_query = nothing,
)
    ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)
    ext === nothing && throw(ArgumentError("Load Bonito before rebuilding a studio graph."))
    return lock(studio.lock) do
        new_state = _rebuild_unrolled_state(horizon_builder, h, studio.state; initial_query)
        apply_command!(studio.state, ext.ImportGraph(new_state))
        return ext.studio_snapshot(studio)
    end
end

function _pre_unrolled_panel(;
    initial_horizon::Int = 3,
    horizon_builder::Union{Nothing, Function} = nothing,
    initial_query = nothing,
    horizon_obs::Observable{Int} = Observable(initial_horizon),
)
    initial_horizon >= 0 || throw(ArgumentError("initial_horizon must be non-negative, got $initial_horizon."))
    script = Bonito.JSCode([Bonito.JSString(read(joinpath(WORKBENCH_ASSETS, "pre_unrolled_panel.js"), String))])
    style = read(joinpath(WORKBENCH_ASSETS, "temporal_panel.css"), String)
    return function (session, studio, commands, responses)
        last_sem_rev = Ref(studio.state.semantic_revision)
        payload = Observable(Bonito.JSON.json(
            _pre_unrolled_payload(studio.state, horizon_obs[], horizon_builder !== nothing)
        ))

        if horizon_builder !== nothing
            on(session, horizon_obs) do h
                try
                    snap = _apply_horizon_builder!(studio, horizon_builder, Int(h); initial_query)
                    last_sem_rev[] = studio.state.semantic_revision
                    payload[] = Bonito.JSON.json(_pre_unrolled_payload(studio.state, Int(h), true))
                    responses[] = Bonito.JSON.json((; imported = true, snapshot = snap))
                catch err
                    err isa ArgumentError || rethrow()
                    payload[] = Bonito.JSON.json(
                        _pre_unrolled_payload(studio.state, Int(h), true; error = sprint(showerror, err))
                    )
                end
            end
        end

        on(session, responses) do _
            studio.state.semantic_revision == last_sem_rev[] && return
            last_sem_rev[] = studio.state.semantic_revision
            payload[] = Bonito.JSON.json(
                _pre_unrolled_payload(studio.state, horizon_obs[], horizon_builder !== nothing)
            )
        end

        host = DOM.div()
        Bonito.onload(session, host, js"""
            (element) => {
                $(script)
                mountPreUnrolledPanel(element, $(horizon_obs), $(payload));
            }
        """)
        return DOM.div(DOM.style(style), host)
    end
end
