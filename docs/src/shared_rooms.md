# Self-Hosted Collaborative Rooms & Tailscale

`CausalWorkbench.jl` supports live, multi-editor causal modelling rooms directly
from Julia via [`SharedWorkbenchRoom`](@ref), [`share_workbench`](@ref),
[`shared_workbench`](@ref), and `dag_studio(...; share = ...)`.

## Why self-hosted rooms?

- **Zero cloud lock-in and full data sovereignty:** Bonito binds strictly to
  `127.0.0.1` on your own workstation or lab server. Unreleased causal DAGs,
  structural equations (`NodeMechanism`), and any bound `DataFrame` remain in
  your local Julia process rather than being uploaded to a third-party diagramming
  service.
- **Live multi-editor synchronisation:** [`SharedWorkbenchRoom`](@ref) holds a
  single `DAGMakie` `StudioSession` guarded by a `ReentrantLock`. Every accepted
  edit (adding or moving nodes, adding lagged edges, promoting `:dag` to
  `:digraph`, or updating query roles) is broadcast immediately to all
  connected browser tabs, while the header banner displays the live editor
  count. If a collaborator submits an edit against a stale `revision`,
  [`dispatch_shared_command!`](@ref) rejects it and returns the latest snapshot
  so the lagging tab resynchronises automatically.
- **Atomic JSON persistence (`persist_path`):** Passing `persist_path` writes
  the graph, layout, orthogonal temporal metadata, mechanisms, edge lags, and
  query roles atomically via [`save_room`](@ref) (writing a `.tmp` file and
  renaming it) after every accepted edit, and reloads the room via
  [`load_room`](@ref) on restart.

## Comparing the sharing modes

`dag_studio(state; share = ...)` accepts `:none` (the default single-user
studio), `:local`, `:serve`, or `:funnel`:

| Mode | Audience | Network exposure | Prerequisites | Auth token (`token = :auto`) |
| --- | --- | --- | --- | --- |
| `:local` | You (or SSH port-forwarding) | Loopback only (`http://127.0.0.1:<port>`) | None | `nothing` (no token required) |
| `:serve` | Members of your private Tailscale tailnet | Private HTTPS (`https://<host>.<tailnet>.ts.net`) via `tailscale serve --bg <port>` | Tailscale signed in, MagicDNS + HTTPS Certificates enabled | `nothing` (tailnet identity gates access) |
| `:funnel` | External collaborators, workshops, reviewers (no Tailscale or Julia needed) | Public HTTPS (`https://<host>.<tailnet>.ts.net/?token=...`) via `tailscale funnel --bg <port>` | Tailscale signed in, MagicDNS + HTTPS Certificates + Funnel enabled | Auto-generated random token (`"cdcs-xxxxxxxx"`) |

`share_workbench(state; mode = ...)` uses the same three modes (`:local`,
`:serve`, `:funnel`), defaulting to `mode = :funnel` and `port = 8091` (whereas
`dag_studio` defaults to `port = 8090`).

## Step-by-step Tailscale setup

### 1. Install and sign in to Tailscale

Install [Tailscale](https://tailscale.com/download) on the machine running
Julia:

- **macOS:** `brew install --cask tailscale` (or install the Tailscale macOS
  app). `CausalWorkbench.jl` checks
  `/Applications/Tailscale.app/Contents/MacOS/Tailscale` first and then
  `tailscale` on `PATH`.
- **Linux:** install via your package manager and run `sudo tailscale up`.

Verify from a shell that the daemon is connected and reports a MagicDNS name:

```sh
tailscale status --json
```

### 2. Enable MagicDNS, HTTPS Certificates, and Funnel

In the [Tailscale Admin Console](https://login.tailscale.com/admin/dns):

1. Enable **MagicDNS** and **HTTPS Certificates** (required for both `:serve`
   and `:funnel`).
2. For `:funnel`, ensure your tailnet ACL policy grants Funnel access to your
   node (Tailscale prompts you to enable Funnel in the Admin Console on first
   use if it is not yet enabled).

### 3. Launch a private lab room (`share = :serve`)

Use `:serve` when every collaborator is on your lab or institutional tailnet.
You can pass either a `DAGState` or a `CausalDynamics.TemporalDAGSpec`:

```julia
using DAGMakie, CausalDynamics, CausalWorkbench, Bonito

spec = TemporalDAGSpec(;
    nodes = [
        TemporalNodeSpec(:A; temporal_support = PointwiseSupport(), value_representation = :event),
        TemporalNodeSpec(:Y; temporal_support = PointwiseSupport(), value_representation = :state),
    ],
    edges = [
        LaggedEdge(:A, :Y, 0),
        LaggedEdge(:Y, :A, 1),
    ],
)

handle = dag_studio(
    spec;
    share = :serve,
    horizon = 3,
    port = 8091,
    persist_path = joinpath(homedir(), "lab_causal_room.json"),
)
```

Julia prints the private HTTPS link (`https://<host>.<tailnet>.ts.net`) and the
local loopback link (`http://127.0.0.1:8091`), returning a
[`SharedWorkbenchHandle`](@ref). Only devices signed in to your tailnet can
reach the HTTPS URL. To require a room token in addition to tailnet membership,
pass `token = "lab-secret"`.

### 4. Launch a public workshop link (`share = :funnel`)

Use `:funnel` when external collaborators or workshop participants do not have
Tailscale or Julia installed:

```julia
using DAGMakie, CausalWorkbench, Bonito

handle = dag_studio(
    state;
    share = :funnel,
    port = 8091,
    horizon = 3,
    token = :auto,   # default: generates a random "cdcs-xxxxxxxx" token
    persist_path = joinpath(homedir(), "workshop_room.json"),
)
println(handle.url)
```

With `token = :auto`, `CausalWorkbench.jl` generates a random token
(`"cdcs-xxxxxxxx"`) and prints the full invite link
`https://<host>.<tailnet>.ts.net/?token=cdcs-xxxxxxxx`. When proxying is active
(`:serve` or `:funnel`), `share_workbench(...; qr = :auto)` (the default) also
prints a zero-dependency Unicode QR code to the terminal via
[`print_terminal_qr`](@ref) (pass `qr = false` to suppress it, or `qr = true`
to print for `:local` as well). In the browser top bar, **Share link** always
opens the public URL popover with **Copy link**, mobile native **Share…**, an
inline scannable QR code ([`qr_svg`](@ref)), and **Save QR (PNG)** /
**Save QR (SVG)**. Collaborators open the link in any modern browser. You can
also supply a memorable secret via `token = "workshop-2026"`, or disable the
token check altogether with `token = nothing` (not recommended for public Funnel
links).

To attach an observational `DataFrame` for collaborative falsification and
LMTP estimation, pass `data = df` (or `dag_studio(state, df; share = :serve)`).

### 5. Running from a non-interactive script and teardown

In an interactive REPL, the server runs in the background while you keep working.
From a standalone script, block until `Ctrl-C` and ensure `close(handle)` runs in
`finally` (see `examples/shared_tailscale_workbench.jl`):

```julia
try
    wait(Condition())
finally
    close(handle)
end
```

Calling `close(handle)` is idempotent: it closes the Bonito HTTP/WebSocket
server and, for `:serve` or `:funnel`, runs `tailscale serve --https=443 off` or
`tailscale funnel --https=443 off`. `share_workbench` also registers an
`atexit(() -> close(handle))` hook so exiting Julia normally switches the proxy
off.

## Custom reverse proxies and `proxy_url`

If you expose a room through your own reverse proxy (such as Cloudflare Tunnel,
Caddy, Nginx, or a manually configured `tailscale serve` / `tailscale funnel`
rule) instead of letting `share_workbench` invoke the Tailscale CLI, use
[`shared_workbench`](@ref) or `dag_studio(...; share = :local, proxy_url = ...)`
with `proxy_url` set to your public HTTPS origin:

```julia
using DAGMakie, CausalWorkbench, Bonito

room = SharedWorkbenchRoom(
    state;
    persist_path = joinpath(homedir(), "custom_proxy_room.json"),
    token = "team-secret",
)
srv = shared_workbench(
    room;
    port = 8091,
    horizon = 3,
    proxy_url = "https://workbench.example.org",
)
```

Setting `proxy_url = "https://..."` tells Bonito to emit `wss://` WebSocket
addresses instead of `ws://127.0.0.1:8091`, preventing browsers from blocking
live updates as mixed content behind TLS termination.

Note two differences from `share_workbench`:

- `shared_workbench` defaults `token` to `nothing` (not `:auto`), so pass an
  explicit `token` string whenever exposing a room over a public tunnel.
- Calling `dag_studio(state; share = :local, proxy_url = "https://...")`
  returns a `Bonito.Server` directly rather than a [`SharedWorkbenchHandle`](@ref),
  and converts `token = :auto` to `nothing`.

## Troubleshooting & security notes

- **Close Funnel promptly when a session ends:** `:funnel` exposes port `443`
  of your machine's `ts.net` hostname to the public internet. Always run
  `close(handle)` when finished. If Julia was terminated forcefully (for example
  with `SIGKILL`) before `atexit` could run, inspect active proxies with
  `tailscale funnel status` (or `tailscale serve status`) and turn them off with:
  ```sh
  tailscale funnel --https=443 off
  tailscale serve --https=443 off
  ```
- **Token protection and rotation:** Incoming HTTP page requests are checked by
  `_check_room_token`, which requires `?token=<token>` to match `room.token`.
  Requests without the matching token receive an *"Access token required"* page
  without loading the studio or graph state. Treat the full URL (including
  `?token=...`) as a bearer secret. To rotate the token between sessions or
  invalidate previously connected browser tabs, call `close(handle)` and start a
  new handle with a fresh `token` pointing to the same `persist_path`.
- **Existing `persist_path` overrides the seed `state`:** When `persist_path`
  already exists on disk, `SharedWorkbenchRoom` reloads it via
  [`load_room`](@ref) and ignores the seed `state` argument. Delete or move the
  JSON file if you intend to start fresh from a modified Julia script.
- **Cohort data privacy:** When `data = df` is attached, the `DataFrame` stays
  in Julia memory on your host, but falsification tables, partial-correlation
  p-values, and LMTP estimates rendered in the drawer are visible to every
  authenticated editor in the room. Prefer `share = :serve` or `:local` over
  `:funnel` when working with sensitive or unpublished cohorts.
- **Firewall, ports, and concurrent rooms:** Bonito listens only on `127.0.0.1`
  (port must lie in `1:65535`), so no inbound OS firewall exceptions are needed
  for `:local`, `:serve`, or `:funnel`. If `8090` or `8091` is occupied, choose
  another port such as `port = 8092`. Because `:serve` and `:funnel` bind to
  `--https=443` on your machine's tailnet hostname, avoid running two Tailscale
  rooms simultaneously on the same host without a custom proxy path setup.
- **CLI and MagicDNS errors:**
  - *"Tailscale CLI not found"*: ensure `tailscale` is on `PATH` (or installed
    at `/Applications/Tailscale.app/Contents/MacOS/Tailscale` on macOS).
  - *"Tailscale DNSName is empty"*: enable **MagicDNS** in the Tailscale Admin
    Console and confirm `tailscale status --json` shows a non-empty `Self.DNSName`.
