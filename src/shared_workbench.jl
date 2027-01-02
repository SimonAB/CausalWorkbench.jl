# SPDX-License-Identifier: MIT

"""
    save_room(path::AbstractString, state::DAGState) -> String

Persist a `DAGState` (semantics, layout, orthogonal metadata, edges with lags,
and query roles/estimand) as JSON to `path`.
"""
function save_room(path::AbstractString, state::DAGState)
    payload = (;
        version = 1,
        graph_kind = string(state.semantics.graph_kind),
        nodes = [
            (;
                id = id.value,
                label = state.semantics.nodes[id].label,
                node_type = string(state.semantics.nodes[id].node_type),
                position = [state.layout[id][1], state.layout[id][2]],
                metadata = _serialise_node_metadata(state.semantics.nodes[id].metadata),
            ) for id in state.semantics.order
        ],
        edges = [
            (;
                src = e.src.value,
                dst = e.dst.value,
                type = string(e.edge_type),
                lag = e.lag,
            ) for e in state.semantics.edges
        ],
        query = (;
            exposure = [id.value for id in state.query.exposure],
            outcome = [id.value for id in state.query.outcome],
            conditioning = [id.value for id in state.query.conditioning],
            latent = [id.value for id in state.query.latent],
            intervention_preview = [id.value for id in state.query.intervention_preview],
            estimand = string(state.query.estimand),
        ),
    )
    tmp = string(path, ".tmp")
    write(tmp, Bonito.JSON.json(_sanitise_json(payload)))
    mv(tmp, path; force = true)
    return String(path)
end

_serialise_meta_value(v::NodeMechanism) = Dict{String, Any}(
    "intercept" => v.intercept,
    "noise_sd" => v.noise_sd,
    "link" => string(v.link),
    "weights" => Dict(string(wk) => wv for (wk, wv) in v.weights),
)
_serialise_meta_value(::CausalDynamics.PointwiseSupport) = "pointwise"
_serialise_meta_value(::CausalDynamics.GlobalSupport) = "global"
_serialise_meta_value(::CausalDynamics.FromOnsetSupport) = "from_onset"
_serialise_meta_value(v::CausalDynamics.ReferentSpec) = string(v.id)
_serialise_meta_value(v::Symbol) = string(v)
_serialise_meta_value(v::Tuple) = Any[_serialise_meta_value(x) for x in v]
_serialise_meta_value(v::AbstractVector) = Any[_serialise_meta_value(x) for x in v]
_serialise_meta_value(v::Union{Real, AbstractString, Bool, Nothing}) = v
_serialise_meta_value(v) = string(v)

function _serialise_node_metadata(meta::AbstractDict)
    out = Dict{String, Any}()
    for (k, v) in meta
        out[string(k)] = _serialise_meta_value(v)
        v isa CausalDynamics.FromOnsetSupport && (out["onset_time"] = v.onset)
    end
    return out
end

"""
    load_room(path::AbstractString) -> DAGState

Load a persisted JSON room file created by [`save_room`](@ref) back into a
validated `DAGState`.
"""
function load_room(path::AbstractString)
    raw = Bonito.JSON.parse(read(path, String))
    raw isa AbstractDict || throw(ArgumentError("Room file must contain a JSON object."))
    gk = Symbol(string(get(raw, "graph_kind", "digraph")))
    state = DAGState(; graph_kind = gk)

    for nd in get(raw, "nodes", Any[])
        id = NodeID(string(nd["id"]))
        label = string(nd["label"])
        nt = something(DAGMakie._parse_enum(NodeType, string(get(nd, "node_type", "Observed"))), Observed)
        pos_raw = get(nd, "position", [0.0, 0.0])
        pos = (Float64(pos_raw[1]), Float64(pos_raw[2]))
        meta = Dict{Symbol, Any}()
        for (k, v) in get(nd, "metadata", Dict{String, Any}())
            ks = Symbol(k)
            if ks === :mechanism && v isa AbstractDict
                meta[ks] = _parse_mechanism(Dict(:mechanism => v))
            elseif ks === :unmeasured_prebaseline && v isa AbstractVector
                meta[ks] = Tuple{Symbol, Int}[
                    (Symbol(item[1]), Int(item[2])) for item in v
                    if item isa AbstractVector && length(item) == 2
                ]
            elseif ks in (:temporal_support, :value_representation, :referent_id) && v isa AbstractString
                sv = strip(v)
                isempty(sv) || (meta[ks] = Symbol(sv))
            else
                meta[ks] = v
            end
        end
        apply_command!(state, AddNode(id, label; node_type = nt, position = pos, metadata = meta))
    end

    for e in get(raw, "edges", Any[])
        et = something(DAGMakie._parse_enum(EdgeType, string(get(e, "type", "Directed"))), Directed)
        lag = get(e, "lag", nothing)
        lag_val = lag === nothing ? nothing : Int(lag)
        apply_command!(state, AddEdge(NodeID(string(e["src"])), NodeID(string(e["dst"])); edge_type = et, lag = lag_val))
    end

    qraw = get(raw, "query", Dict{String, Any}())
    ids_of(k) = [NodeID(string(v)) for v in get(qraw, k, Any[])]
    est = Symbol(string(get(qraw, "estimand", "total")))
    apply_command!(state, SetQuery(DAGQuery(
        ids_of("exposure"), ids_of("outcome"), ids_of("conditioning"),
        ids_of("latent"), ids_of("intervention_preview"), est,
    )))
    empty!(state.history.undo)
    empty!(state.history.redo)
    return state
end

"""
    SharedWorkbenchRoom(state; data=nothing, persist_path=nothing, token=nothing)

Multi-client collaborative room holding one shared `DAGMakie` `StudioSession`
and broadcasting accepted edits to every connected browser tab in real time.
"""
mutable struct SharedWorkbenchRoom
    studio::Any
    data::Union{Nothing, DataFrames.DataFrame}
    persist_path::Union{Nothing, String}
    token::Union{Nothing, String}
    subscribers::Dict{String, Observable{String}}
    connected_count::Observable{Int}
    lock::ReentrantLock
end

function SharedWorkbenchRoom(
    state::DAGState = DAGState(; graph_kind = :digraph);
    data::Union{Nothing, DataFrames.DataFrame} = nothing,
    persist_path::Union{Nothing, AbstractString} = nothing,
    token::Union{Nothing, AbstractString} = nothing,
)
    ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)
    ext === nothing && throw(ArgumentError("Load Bonito before creating a SharedWorkbenchRoom."))
    seed = if persist_path !== nothing && isfile(persist_path)
        load_room(persist_path)
    else
        deepcopy(state)
    end
    studio = ext.StudioSession(seed)
    p = persist_path === nothing ? nothing : String(persist_path)
    t = token === nothing || isempty(strip(String(token))) ? nothing : strip(String(token))
    return SharedWorkbenchRoom(studio, data, p, t, Dict{String, Observable{String}}(), Observable(0), ReentrantLock())
end

function _register_subscriber!(room::SharedWorkbenchRoom, client_id::String, responses::Observable{String})
    lock(room.lock) do
        room.subscribers[client_id] = responses
        room.connected_count[] = length(room.subscribers)
    end
    return nothing
end

function _unregister_subscriber!(room::SharedWorkbenchRoom, client_id::String)
    lock(room.lock) do
        delete!(room.subscribers, client_id)
        room.connected_count[] = length(room.subscribers)
    end
    return nothing
end

function _check_room_token(room::SharedWorkbenchRoom, request)
    room.token === nothing && return true
    request === nothing && return false
    target = hasproperty(request, :target) ? String(request.target) : string(request)
    qidx = findfirst('?', target)
    qidx === nothing && return false
    for part in split(target[qidx+1:end], '&')
        kv = split(part, '='; limit = 2)
        length(kv) == 2 || continue
        kv[1] == "token" && kv[2] == room.token && return true
    end
    return false
end

"""
    dispatch_shared_command!(room::SharedWorkbenchRoom, client_id::String, raw::AbstractString)

Apply a studio JSON command to the shared `room` and broadcast accepted state
snapshots to all other connected clients. Stale-revision rejections include the
current snapshot so lagging tabs resync automatically.
"""
function dispatch_shared_command!(room::SharedWorkbenchRoom, client_id::String, raw::AbstractString)
    ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)
    reply, broadcast_json, peers = lock(room.lock) do
        res = ext.studio_request(room.studio, raw)
        if hasproperty(res, :error)
            # Attach latest snapshot so a client with a stale revision resyncs cleanly.
            snap = hasproperty(res, :snapshot) && res.snapshot !== nothing ?
                res.snapshot : ext.studio_snapshot(room.studio)
            synced = merge(res, (; snapshot = snap))
            return synced, nothing, Tuple{String, Observable{String}}[]
        elseif hasproperty(res, :snapshot) && res.snapshot !== nothing
            room.persist_path !== nothing && save_room(room.persist_path, room.studio.state)
            bcast = Bonito.JSON.json((;
                snapshot = res.snapshot,
                diff = hasproperty(res, :diff) ? res.diff : nothing,
            ))
            others = [(cid, obs) for (cid, obs) in room.subscribers if cid != client_id]
            return res, bcast, others
        end
        return res, nothing, Tuple{String, Observable{String}}[]
    end

    origin = lock(room.lock) do
        get(room.subscribers, client_id, nothing)
    end
    origin !== nothing && (origin[] = Bonito.JSON.json(reply))
    if broadcast_json !== nothing
        for (_, peer_obs) in peers
            try
                peer_obs[] = broadcast_json
            catch
                # Ignore disconnected peer; session close cleans up subscribers.
            end
        end
    end
    return reply
end

function _with_room_broadcast!(
    f,
    room::SharedWorkbenchRoom,
    origin_client_id::AbstractString,
)
    ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)
    snap, peers, origin = lock(room.lock) do
        f(room.studio.state)
        room.persist_path !== nothing && save_room(room.persist_path, room.studio.state)
        s = ext.studio_snapshot(room.studio)
        p = [(cid, obs) for (cid, obs) in room.subscribers if cid != origin_client_id]
        o = get(room.subscribers, origin_client_id, nothing)
        (s, p, o)
    end
    payload = Bonito.JSON.json((; snapshot = snap, broadcast = true))
    origin !== nothing && (origin[] = Bonito.JSON.json((; snapshot = snap)))
    for (_, peer_obs) in peers
        try
            peer_obs[] = payload
        catch
        end
    end
    return snap
end

function _apply_shared_feedback!(
    room::SharedWorkbenchRoom,
    client_id::AbstractString,
    src::NodeID,
    dst::NodeID,
    lag::Int,
)
    return _with_room_broadcast!(room, client_id) do state
        enable_temporal_feedback!(state, src, dst; lag = lag)
    end
end

_broadcast_shared_snapshot!(room::SharedWorkbenchRoom, client_id::AbstractString) =
    _with_room_broadcast!(Returns(nothing), room, client_id)

function _demote_shared_to_dag!(
    room::SharedWorkbenchRoom,
    client_id::AbstractString,
)
    changed = lock(room.lock) do
        _demote_to_dag_in_place!(room.studio.state)
    end
    changed || return false
    _broadcast_shared_snapshot!(room, client_id)
    return true
end

function _shared_workbench_app(
    room::SharedWorkbenchRoom;
    horizon::Int = 3,
    title::AbstractString = "Shared Causal Workbench",
    initial_open::Bool = false,
    share_url::Union{Nothing, AbstractString} = nothing,
)
    ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)
    js_paths = isdefined(ext, :studio_js_assets) ?
        ext.studio_js_assets() :
        [joinpath(ext.ASSETS, "scm_notation.js"), joinpath(ext.ASSETS, "studio.js")]
    script = Bonito.JSCode([Bonito.JSString(join(read.(js_paths, String), "\n"))])
    style = read(joinpath(ext.ASSETS, "studio.css"), String)
    drawer = workbench_drawer_panel(;
        horizon = horizon,
        data = room.data,
        initial_open = initial_open,
        room = room,
        share_url = share_url,
    )

    return Bonito.App(; title = String(title)) do session, request
        if !_check_room_token(room, request)
            return DOM.div(
                DOM.h2("Access token required"),
                DOM.p("Append ?token=<room-token> to the URL to join this shared Causal Workbench session.");
                style = "font-family:system-ui,sans-serif;max-width:520px;margin:4rem auto;padding:1.5rem;border:1px solid #b6c2ce;border-radius:8px;color:#24303d;",
            )
        end

        client_id = string(session.id)
        commands = Observable("")
        init_snapshot = lock(room.lock) do
            ext.studio_snapshot(room.studio)
        end
        responses = Observable(Bonito.JSON.json((; snapshot = init_snapshot)))
        _register_subscriber!(room, client_id, responses)

        on(session, commands) do raw
            isempty(raw) && return
            dispatch_shared_command!(room, client_id, raw)
        end
        on(session.on_close) do closed
            closed && _unregister_subscriber!(room, client_id)
        end

        presence_text = map(n -> n == 1 ? "Live shared room · 1 editor connected" : "Live shared room · $n editors connected", room.connected_count)
        banner = DOM.div(
            presence_text;
            class = "cw-presence",
        )

        host = DOM.div()
        Bonito.onload(session, host, js"""
            (element) => {
                $(script)
                mountStudio(element, $(commands), $(responses));
            }
        """)

        right_col = drawer(session, room.studio, commands, responses)
        return DOM.div(
            DOM.style(style),
            banner,
            DOM.div(host, right_col; class = initial_open ? "dag-workbench-layout" : "dag-workbench-layout cw-collapsed"),
        )
    end
end

"""
    shared_workbench(state_or_room; port=8091, horizon=3, data=nothing,
        proxy_url=nothing, token=nothing, persist_path=nothing,
        title="Shared Causal Workbench") -> Bonito.Server

Serve a live multi-editor Causal Workbench where all connected browser tabs
share one validated `DAGState` and receive real-time broadcasts on every edit.

Set `proxy_url = "https://<host>.<tailnet>.ts.net"` when exposing through
Tailscale Funnel/Serve or Cloudflare Tunnel so remote WebSockets use `wss://`.
Pass `token` to require `?token=<token>` on incoming URLs, and `persist_path`
to auto-save/reload the room JSON across restarts.
"""
function shared_workbench(
    room::SharedWorkbenchRoom;
    port::Int = 8091,
    horizon::Int = 3,
    proxy_url::Union{Nothing, AbstractString} = nothing,
    title::AbstractString = "Shared Causal Workbench",
)
    1 <= port <= 65535 || throw(ArgumentError("port must lie in 1:65535."))
    suffix = room.token === nothing ? "" : "/?token=$(room.token)"
    share_url = proxy_url === nothing ? "http://127.0.0.1:$port$suffix" : rstrip(String(proxy_url), '/') * suffix
    app = _shared_workbench_app(room; horizon, title, share_url)
    # Bonito treats "" as "use local listen URL"; `nothing` crashes in join_url/rstrip.
    purl = proxy_url === nothing ? "" : rstrip(String(proxy_url), '/')
    return Bonito.Server(app, "127.0.0.1", port; proxy_url = purl)
end

function shared_workbench(
    state::DAGState = DAGState(; graph_kind = :digraph);
    port::Int = 8091,
    horizon::Int = 3,
    data::Union{Nothing, DataFrames.DataFrame} = nothing,
    proxy_url::Union{Nothing, AbstractString} = nothing,
    token::Union{Nothing, AbstractString} = nothing,
    persist_path::Union{Nothing, AbstractString} = nothing,
    title::AbstractString = "Shared Causal Workbench",
)
    room = SharedWorkbenchRoom(state; data, persist_path, token)
    return shared_workbench(room; port, horizon, proxy_url, title)
end

function _find_tailscale_bin()
    candidates = String[]
    mac_bin = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
    isfile(mac_bin) && push!(candidates, mac_bin)
    path_bin = Sys.which("tailscale")
    if path_bin !== nothing && !(path_bin in candidates)
        push!(candidates, path_bin)
    end
    isempty(candidates) && return nothing
    for bin in candidates
        try
            if success(pipeline(`$bin status --json`; stdout = devnull, stderr = devnull))
                return bin
            end
        catch
        end
    end
    return first(candidates)
end

function _tailscale_dns_name(bin::AbstractString)
    raw = read(`$bin status --json`, String)
    parsed = Bonito.JSON.parse(raw)
    self_info = get(parsed, "Self", Dict{String, Any}())
    dns = rstrip(string(get(self_info, "DNSName", "")), '.')
    isempty(dns) && throw(ArgumentError("Tailscale DNSName is empty; enable MagicDNS in your Tailscale Admin Console."))
    return dns
end

_random_room_token() = "cdcs-" * string(rand(UInt32); base = 16, pad = 8)

"""
    SharedWorkbenchHandle

Handle returned by [`share_workbench`](@ref), holding the running Bonito
`server`, shared `room`, `url`, and Tailscale `mode` (`:local`, `:serve`, or
`:funnel`). Call `close(handle)` to stop both the Julia server and the
Tailscale proxy cleanly.
"""
mutable struct SharedWorkbenchHandle
    server::Any
    room::SharedWorkbenchRoom
    url::String
    local_url::String
    port::Int
    mode::Symbol
    tailscale_bin::Union{Nothing, String}
    closed::Bool
end

function Base.show(io::IO, h::SharedWorkbenchHandle)
    status = h.closed ? "closed" : "running"
    print(io, "SharedWorkbenchHandle($status, mode=:$(h.mode), url=$(repr(h.url)))")
end

"""
    close(handle::SharedWorkbenchHandle)

Shut down the Bonito server and disable the Tailscale Funnel/Serve proxy if
active. Safe to call multiple times.
"""
function Base.close(h::SharedWorkbenchHandle)
    h.closed && return nothing
    h.closed = true
    try
        close(h.server)
    catch
    end
    if h.tailscale_bin !== nothing && h.mode in (:funnel, :serve)
        sub = h.mode === :funnel ? "funnel" : "serve"
        try
            run(pipeline(`$(h.tailscale_bin) $sub --https=443 off`; stdout = devnull, stderr = devnull))
        catch
        end
    end
    return nothing
end

"""
    share_workbench(state = DAGState(; graph_kind = :digraph);
        mode = :funnel, port = 8091, horizon = 3, data = nothing,
        token = :auto, persist_path = nothing, title = "Shared Causal Workbench",
        qr = :auto)
        -> SharedWorkbenchHandle

One-call launcher to start a collaborative Causal Workbench and optionally
expose it over HTTPS via Tailscale directly from Julia:
- `mode = :funnel`: public HTTPS via `tailscale funnel --bg <port>` (collaborators need no Tailscale; auto-generates a `?token=` guard by default).
- `mode = :serve`: private HTTPS via `tailscale serve --bg <port>` (tailnet members only).
- `mode = :local`: local-only `http://127.0.0.1:<port>` (no Tailscale required).
- `qr`: `:auto` prints a terminal QR code for `public_url` whenever Tailscale proxying is active (`:serve` or `:funnel`), or pass `true`/`false` explicitly.

Call `close(handle)` to switch both the server and Tailscale off cleanly.
"""
function share_workbench(
    state::DAGState = DAGState(; graph_kind = :digraph);
    mode::Symbol = :funnel,
    port::Int = 8091,
    horizon::Int = 3,
    data::Union{Nothing, DataFrames.DataFrame} = nothing,
    token::Union{Nothing, Symbol, AbstractString} = :auto,
    persist_path::Union{Nothing, AbstractString} = nothing,
    title::AbstractString = "Shared Causal Workbench",
    qr::Union{Bool, Symbol} = :auto,
)
    mode in (:local, :serve, :funnel) ||
        throw(ArgumentError("mode must be :local, :serve, or :funnel, got $(repr(mode))."))
    qr === :auto || qr isa Bool ||
        throw(ArgumentError("qr must be a Bool or :auto, got $(repr(qr))."))
    resolved_token = if token === :auto
        mode === :funnel ? _random_room_token() : nothing
    elseif token === nothing
        nothing
    else
        s = strip(String(token))
        isempty(s) ? nothing : s
    end

    ts_bin = nothing
    proxy_url = nothing
    if mode in (:serve, :funnel)
        ts_bin = _find_tailscale_bin()
        ts_bin === nothing && throw(ArgumentError(
            "Tailscale CLI not found. Install Tailscale (e.g. `brew install --cask tailscale`) or use `mode = :local`.",
        ))
        dns = _tailscale_dns_name(ts_bin)
        proxy_url = "https://" * dns
    end

    room = SharedWorkbenchRoom(state; data, persist_path, token = resolved_token)
    server = shared_workbench(room; port, horizon, proxy_url, title)

    if ts_bin !== nothing
        sub = mode === :funnel ? "funnel" : "serve"
        try
            run(`$ts_bin $sub --bg $port`)
        catch err
            try; close(server); catch; end
            rethrow(err)
        end
    end

    suffix = resolved_token === nothing ? "" : "/?token=$resolved_token"
    local_url = "http://127.0.0.1:$port$suffix"
    public_url = proxy_url === nothing ? local_url : proxy_url * suffix
    handle = SharedWorkbenchHandle(server, room, public_url, local_url, port, mode, ts_bin, false)
    atexit(() -> close(handle))
    println("Shared Causal Workbench ready ($mode):")
    println("  URL:   ", public_url)
    proxy_url !== nothing && println("  Local: ", local_url)
    println("  Stop:  close(handle)")
    if (qr === :auto ? (proxy_url !== nothing) : Bool(qr))
        println("  QR code (scan to open):")
        print_terminal_qr(public_url)
    end
    return handle
end

function _is_temporal_state(state::DAGState)
    state.semantics.graph_kind === :digraph && return true
    any(e -> something(e.lag, 0) != 0, state.semantics.edges) && return true
    return any(nd -> haskey(nd.metadata, :temporal_support) || haskey(nd.metadata, :mechanism),
               values(state.semantics.nodes))
end

function _workbench_active_panels(
    state::DAGState;
    panels = Function[],
    horizon::Union{Nothing, Int} = nothing,
    temporal::Union{Nothing, Bool} = nothing,
    pre_unrolled::Bool = false,
    horizon_builder::Union{Nothing, Function} = nothing,
    data::Union{Nothing, DataFrames.DataFrame} = nothing,
    initial_query = nothing,
    share_url::Union{Nothing, AbstractString} = nothing,
)
    is_pre_unrolled = pre_unrolled || any(
        n -> get(n.metadata, :pre_unrolled, false) === true,
        values(state.semantics.nodes),
    )

    h = something(horizon, _unrolling_horizon(state), 3)
    show_temporal = if is_pre_unrolled
        false
    else
        temporal === nothing ? (horizon !== nothing || _is_temporal_state(state)) : temporal
    end
    show_data = data !== nothing
    initial_open = show_temporal || show_data

    if !isempty(panels)
        return panels, initial_open
    elseif is_pre_unrolled
        pre_panels = Function[]
        if horizon_builder !== nothing || !isempty(_unmeasured_prebaseline(state))
            push!(pre_panels, _pre_unrolled_panel(;
                initial_horizon = h,
                horizon_builder = horizon_builder,
                initial_query = initial_query === nothing ? _extract_unrolled_query(state) : initial_query,
            ))
        end
        show_data && push!(pre_panels, data_panel(data), _observation_panel(data; standalone = true))
        return pre_panels, initial_open
    else
        return Function[workbench_drawer_panel(; horizon = h, data = data, initial_open = initial_open, share_url = share_url)], initial_open
    end
end

function _workbench_dag_studio(
    state::DAGState;
    port::Int = 8090,
    panels = Function[],
    title::AbstractString = "Causal DAG Studio",
    horizon::Union{Nothing, Int} = nothing,
    temporal::Union{Nothing, Bool} = nothing,
    pre_unrolled::Bool = false,
    horizon_builder::Union{Nothing, Function} = nothing,
    initial_query = nothing,
    data::Union{Nothing, DataFrames.DataFrame} = nothing,
    share::Symbol = :none,
    token::Union{Nothing, Symbol, AbstractString} = :auto,
    persist_path::Union{Nothing, AbstractString} = nothing,
    proxy_url::Union{Nothing, AbstractString} = nothing,
    observation = nothing,
    observation_monochrome::Bool = false,
    qr::Union{Bool, Symbol} = :auto,
)
    share in (:none, :local, :serve, :funnel) ||
        throw(ArgumentError("share must be :none, :local, :serve, or :funnel, got $(repr(share))."))

    h = something(horizon, _unrolling_horizon(state), 3)
    active_panels, initial_open = _workbench_active_panels(
        state;
        panels, horizon, temporal, pre_unrolled, horizon_builder, data, initial_query,
        share_url = "http://127.0.0.1:$port",
    )

    if share !== :none
        isnothing(observation) || throw(ArgumentError("Observation overlays are local to one participant view. Open Studio with share = :none."))
        if proxy_url !== nothing && share === :local
            room = SharedWorkbenchRoom(state; data, persist_path, token = token === :auto ? nothing : token)
            return shared_workbench(room; port, horizon = h, proxy_url, title)
        end
        return share_workbench(
            state;
            mode = share,
            port,
            horizon = h,
            data,
            token,
            persist_path,
            title = title == "Causal DAG Studio" ? "Shared Causal Workbench" : title,
            qr,
        )
    end

    effective_title = (title == "Causal DAG Studio" && initial_open) ? "Causal Workbench" : title
    # Older DAGMakie versions accept the original keywords only.
    overlay = isnothing(observation) ? (;) : (; observation, observation_monochrome)
    return DAGMakie._dag_studio(Val(:bonito), state, port; panels = active_panels, title = effective_title, overlay...)
end

# Multiple-dispatch extensions on DAGMakie.dag_studio (zero piracy: dispatches on
# CausalDynamics.TemporalDAGSpec, DataFrames.DataFrame, and SharedWorkbenchRoom).
function DAGMakie.dag_studio(
    state::DAGState,
    data::DataFrames.DataFrame;
    kwargs...,
)
    return DAGMakie.dag_studio(state; data = data, kwargs...)
end

function DAGMakie.dag_studio(
    spec::CausalDynamics.TemporalDAGSpec;
    horizon::Int = 3,
    kwargs...,
)
    return DAGMakie.dag_studio(from_temporal_spec(spec); horizon = horizon, kwargs...)
end

function DAGMakie.dag_studio(
    unrolling::CausalDynamics.TemporalUnrolling;
    exposure::Union{Nothing, Tuple{Symbol, Union{Nothing, Int}}, Symbol} = nothing,
    outcome::Union{Nothing, Tuple{Symbol, Union{Nothing, Int}}, Symbol} = nothing,
    latent::AbstractVector = Any[],
    conditioning::AbstractVector = Any[],
    horizon::Int = unrolling.T,
    horizon_builder::Union{Nothing, Function} = nothing,
    kwargs...,
)
    state = from_temporal_unrolling(
        unrolling;
        exposure = exposure,
        outcome = outcome,
        latent = latent,
        conditioning = conditioning,
    )
    initial_query = (;
        exposure = exposure,
        outcome = outcome,
        latent = collect(Any, latent),
        conditioning = collect(Any, conditioning),
    )
    return DAGMakie.dag_studio(
        state;
        pre_unrolled = true,
        horizon = horizon,
        horizon_builder = horizon_builder,
        initial_query = initial_query,
        kwargs...,
    )
end

function DAGMakie.dag_studio(
    room::SharedWorkbenchRoom;
    port::Int = 8090,
    horizon::Int = 3,
    proxy_url::Union{Nothing, AbstractString} = nothing,
    title::AbstractString = "Shared Causal Workbench",
)
    return shared_workbench(room; port, horizon, proxy_url, title)
end
