# SPDX-License-Identifier: MIT

const _STATUS_BADGE_COLORS = Dict{Symbol, String}(
    :ok => "#0f766e",
    :warn => "#b45309",
    :error => "#b91c1c",
    :neutral => "#475569",
)

_status_badge_color(level::Symbol) = get(_STATUS_BADGE_COLORS, level, "#475569")

function _clean_optional_text(s::Union{Nothing, AbstractString})
    s === nothing && return nothing
    cleaned = strip(String(s))
    return isempty(cleaned) ? nothing : cleaned
end

function _resolve_script_filename(;
    project::Union{Nothing, AbstractString} = nothing,
    name::Union{Nothing, AbstractString} = nothing,
    script_path::Union{Nothing, AbstractString} = nothing,
)
    bound = _clean_optional_text(script_path)
    bound !== nothing && return basename(bound)
    return dag_script_filename(; project = project, name = name)
end

function _project_panel_payload(
    state::DAGState;
    project::Union{Nothing, AbstractString} = nothing,
    name::Union{Nothing, AbstractString} = nothing,
    dir::AbstractString = ".",
    script_path::Union{Nothing, AbstractString} = nothing,
    save_status::Union{Nothing, AbstractString} = nothing,
    save_error::Union{Nothing, AbstractString} = nothing,
)
    summary = canvas_status_summary(state)
    color = _status_badge_color(summary.level)
    proj_str = something(_clean_optional_text(project), "")
    name_str = something(_clean_optional_text(name), "")
    bound_str = _clean_optional_text(script_path)
    filename = _resolve_script_filename(; project = project, name = name, script_path = script_path)
    return (;
        status = (;
            level = string(summary.level),
            label = summary.label,
            detail = summary.detail,
            color = color,
        ),
        templates = [(; id = string(k), label = v) for (k, v) in dag_templates()],
        project = proj_str,
        name = name_str,
        dir = String(dir),
        script_path = bound_str,
        filename = filename,
        save_status = save_status === nothing ? nothing : String(save_status),
        save_error = save_error === nothing ? nothing : String(save_error),
    )
end

function _apply_template_to_studio!(studio, kind::Symbol)
    ext = Base.get_extension(DAGMakie, :DAGMakieBonitoExt)
    ext === nothing && throw(ArgumentError("Load Bonito before loading templates into a studio graph."))
    return lock(studio.lock) do
        new_state = dag_template(kind)
        apply_command!(studio.state, ext.ImportGraph(new_state))
        return ext.studio_snapshot(studio)
    end
end

function _handle_project_panel_action!(
    studio,
    responses::Observable{String},
    raw::AbstractString;
    dir::AbstractString = ".",
    script_path::Union{Nothing, AbstractString} = nothing,
    project_ref::Base.RefValue{String} = Ref(""),
    name_ref::Base.RefValue{String} = Ref(""),
    last_sem_rev::Base.RefValue{Int} = Ref(studio.state.semantic_revision),
)
    msg = Bonito.JSON.parse(raw)
    msg isa AbstractDict || throw(ArgumentError("Project panel action must be a JSON object."))
    action = string(get(msg, "action", ""))
    if haskey(msg, "project")
        project_ref[] = string(something(msg["project"], ""))
    end
    if haskey(msg, "name")
        name_ref[] = string(something(msg["name"], ""))
    end

    if action == "sync_names"
        state_snap = lock(studio.lock) do
            deepcopy(studio.state)
        end
        return _project_panel_payload(
            state_snap;
            project = project_ref[],
            name = name_ref[],
            dir = dir,
            script_path = script_path,
        )
    elseif action == "load_template"
        kind_raw = strip(string(get(msg, "kind", "")))
        isempty(kind_raw) && throw(ArgumentError("Select a template before loading."))
        kind = Symbol(kind_raw)
        snap = _apply_template_to_studio!(studio, kind)
        last_sem_rev[] = studio.state.semantic_revision
        responses[] = Bonito.JSON.json((; imported = true, snapshot = snap))
        tpl_label = kind_raw
        for (k, lbl) in dag_templates()
            if k === kind
                tpl_label = lbl
                break
            end
        end
        state_snap = lock(studio.lock) do
            deepcopy(studio.state)
        end
        return _project_panel_payload(
            state_snap;
            project = project_ref[],
            name = name_ref[],
            dir = dir,
            script_path = script_path,
            save_status = "Loaded template: $tpl_label",
        )
    elseif action == "save_script"
        bound = _clean_optional_text(script_path)
        proj = _clean_optional_text(project_ref[])
        dag_name = _clean_optional_text(name_ref[])
        state_snap = lock(studio.lock) do
            deepcopy(studio.state)
        end
        saved = save_dag_script(
            state_snap;
            path = bound,
            dir = dir,
            project = proj,
            name = dag_name,
        )
        return _project_panel_payload(
            state_snap;
            project = project_ref[],
            name = name_ref[],
            dir = dir,
            script_path = script_path,
            save_status = "Saved $saved",
        )
    else
        throw(ArgumentError("Unknown project panel action $(repr(action))."))
    end
end

const _PROJECT_PANEL_CSS = """
.cw-project-panel {
    background: var(--cw-paper, #ffffff);
    color: var(--cw-ink, #192f40);
    border: 1px solid var(--cw-line, #d9e2e7);
    border-radius: 14px;
    padding: 14px 18px;
    box-shadow: var(--cw-shadow, 0 3px 14px #142b4010, 0 1px 2px #142b4007);
    font: 13px/1.45 system-ui, sans-serif;
    display: flex;
    flex-direction: column;
    gap: 10px;
    min-width: 0;
}
.cw-workspace .cw-project-panel {
    grid-column: 1 / -1;
    background: var(--cw-paper);
    border: 1px solid var(--cw-line);
    border-radius: 14px;
    padding: 14px 18px;
}
.cw-project-status-row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 12px;
}
.cw-project-pill {
    display: inline-flex;
    align-items: center;
    padding: 3px 10px;
    border-radius: 999px;
    font-size: 12px;
    font-weight: 650;
    letter-spacing: 0.01em;
    color: #ffffff;
    white-space: nowrap;
}
.cw-project-detail {
    color: var(--cw-soft, #536878);
    font-size: 12.5px;
}
.cw-project-controls {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 12px;
}
.cw-project-group {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    min-width: 0;
}
.cw-project-group label,
.cw-project-preview-label {
    color: var(--cw-soft, #536878);
    font-size: 12px;
    font-weight: 600;
    white-space: nowrap;
}
.cw-project-panel :is(input[type="text"], select, button) {
    font: 500 13px/1.35 system-ui, sans-serif;
    border: 1px solid var(--cw-border, #b7c7d0);
    color: var(--cw-ink, #192f40);
    background: var(--cw-paper, #ffffff);
    border-radius: 7px;
    padding: 6px 10px;
    min-height: 32px;
}
.cw-project-panel .cw-project-save-btn {
    color: #ffffff;
    background: #0f766e;
    border-color: #0f766e;
    font-weight: 650;
}
.cw-project-panel .cw-project-save-btn:hover:not(:disabled) {
    background: #0d5c56;
    border-color: #0d5c56;
    color: #ffffff;
}
.cw-project-filename {
    font: 600 12px/1.35 ui-monospace, SFMono-Regular, Menlo, monospace;
    background: var(--cw-inset, #f6f9fa);
    border: 1px solid var(--cw-line, #d9e2e7);
    border-radius: 6px;
    padding: 4px 8px;
    color: var(--cw-ink, #192f40);
}
.cw-project-save-status {
    font-size: 12.5px;
    font-weight: 500;
}
.cw-project-save-status[data-kind="ok"] {
    color: #0f766e;
}
.cw-project-save-status[data-kind="error"] {
    color: #b91c1c;
}
"""

const _PROJECT_PANEL_JS = """
function mountProjectScriptPanel(root, payloadObs, actionObs) {
    if (!root) return;
    const pill = root.querySelector(".cw-project-pill");
    const detailEl = root.querySelector(".cw-project-detail");
    const templateSel = root.querySelector(".cw-project-template");
    const loadBtn = root.querySelector(".cw-project-load-btn");
    const projectInput = root.querySelector(".cw-project-input");
    const nameInput = root.querySelector(".cw-project-dag-input");
    const filenameEl = root.querySelector(".cw-project-filename");
    const saveBtn = root.querySelector(".cw-project-save-btn");
    const saveStatusEl = root.querySelector(".cw-project-save-status");

    let seq = 0;
    let boundScriptPath = "";

    function slugifyPart(s) {
        if (!s) return "";
        const cleaned = String(s).trim().toLowerCase().replace(/\\.jl\$/, "").replace(/[^a-z0-9]+/g, "_");
        return cleaned.replace(/^_+|_+\$/g, "");
    }

    function computeFilename(project, name, scriptPath) {
        if (scriptPath && String(scriptPath).trim() !== "") {
            const norm = String(scriptPath).replace(/\\\\/g, "/");
            const parts = norm.split("/");
            return parts[parts.length - 1] || "dag_01.jl";
        }
        const p = slugifyPart(project);
        const n = slugifyPart(name);
        if (p && n) return p + "_" + n + ".jl";
        if (p) return p + "_dag_01.jl";
        if (n) return n + ".jl";
        return "dag_01.jl";
    }

    function updateFilenamePreview() {
        if (!filenameEl) return;
        const proj = projectInput ? projectInput.value : "";
        const dag = nameInput ? nameInput.value : "";
        filenameEl.textContent = computeFilename(proj, dag, boundScriptPath);
    }

    function render(raw) {
        if (!raw) return;
        let data;
        try {
            data = JSON.parse(raw);
        } catch (_) {
            return;
        }
        if (typeof data.script_path === "string") {
            boundScriptPath = data.script_path;
        } else if (data.script_path === null) {
            boundScriptPath = "";
        }
        if (data.status && pill) {
            pill.textContent = data.status.label || "";
            pill.dataset.level = data.status.level || "neutral";
            pill.title = data.status.detail || "";
            pill.style.background = data.status.color || "#475569";
            pill.style.color = "#ffffff";
        }
        if (data.status && detailEl) {
            detailEl.textContent = data.status.detail || "";
        }
        if (projectInput && document.activeElement !== projectInput && typeof data.project === "string") {
            projectInput.value = data.project;
        }
        if (nameInput && document.activeElement !== nameInput && typeof data.name === "string") {
            nameInput.value = data.name;
        }
        if (filenameEl && typeof data.filename === "string") {
            if (document.activeElement === projectInput || document.activeElement === nameInput) {
                updateFilenamePreview();
            } else {
                filenameEl.textContent = data.filename;
            }
            if (boundScriptPath) {
                filenameEl.title = boundScriptPath;
            } else if (typeof data.dir === "string") {
                filenameEl.title = data.dir === "." ? data.filename : data.dir + "/" + data.filename;
            }
        }
        if (saveStatusEl) {
            if (data.save_error) {
                saveStatusEl.textContent = data.save_error;
                saveStatusEl.dataset.kind = "error";
            } else if (data.save_status) {
                saveStatusEl.textContent = data.save_status;
                saveStatusEl.dataset.kind = "ok";
            } else {
                saveStatusEl.textContent = "";
                delete saveStatusEl.dataset.kind;
            }
        }
    }

    function sendAction(payload) {
        if (!actionObs) return;
        actionObs.notify(JSON.stringify(Object.assign({}, payload, { seq: ++seq })));
    }

    if (projectInput) {
        projectInput.addEventListener("input", updateFilenamePreview);
        projectInput.addEventListener("change", () => {
            sendAction({
                action: "sync_names",
                project: projectInput.value,
                name: nameInput ? nameInput.value : "",
            });
        });
    }
    if (nameInput) {
        nameInput.addEventListener("input", updateFilenamePreview);
        nameInput.addEventListener("change", () => {
            sendAction({
                action: "sync_names",
                project: projectInput ? projectInput.value : "",
                name: nameInput.value,
            });
        });
    }
    if (loadBtn && templateSel) {
        loadBtn.addEventListener("click", () => {
            sendAction({
                action: "load_template",
                kind: templateSel.value,
                project: projectInput ? projectInput.value : "",
                name: nameInput ? nameInput.value : "",
            });
        });
    }
    if (saveBtn) {
        saveBtn.addEventListener("click", () => {
            sendAction({
                action: "save_script",
                project: projectInput ? projectInput.value : "",
                name: nameInput ? nameInput.value : "",
            });
        });
    }

    render(payloadObs.value);
    payloadObs.on(render);
}
"""

"""
    project_script_panel(; project = nothing, name = nothing, dir = ".",
        script_path = nothing)

Return a `DAGMakie` studio panel constructor providing:
- A live [`canvas_status_summary`](@ref) badge reacting to canvas edits.
- A starter template selector (`dag_templates()`) and **Load template** button.
- Optional **Project** and **DAG name** inputs with live filename preview.
- A **Save .jl Script** button writing a fenced project Julia script via
  [`save_dag_script`](@ref).
"""
function project_script_panel(;
    project::Union{Nothing, AbstractString} = nothing,
    name::Union{Nothing, AbstractString} = nothing,
    dir::AbstractString = ".",
    script_path::Union{Nothing, AbstractString} = nothing,
)
    script = Bonito.JSCode([Bonito.JSString(_PROJECT_PANEL_JS)])
    return function (session, studio, commands, responses)
        project_ref = Ref(something(_clean_optional_text(project), ""))
        name_ref = Ref(something(_clean_optional_text(name), ""))
        last_sem_rev = Ref(studio.state.semantic_revision)

        initial_payload = _project_panel_payload(
            studio.state;
            project = project_ref[],
            name = name_ref[],
            dir = dir,
            script_path = script_path,
        )
        payload_obs = Observable(Bonito.JSON.json(initial_payload))
        action_obs = Observable("")

        on(session, responses) do _
            studio.state.semantic_revision == last_sem_rev[] && return
            last_sem_rev[] = studio.state.semantic_revision
            state_snap = lock(studio.lock) do
                deepcopy(studio.state)
            end
            payload_obs[] = Bonito.JSON.json(_project_panel_payload(
                state_snap;
                project = project_ref[],
                name = name_ref[],
                dir = dir,
                script_path = script_path,
            ))
        end

        on(session, action_obs) do raw
            isempty(raw) && return
            try
                updated = _handle_project_panel_action!(
                    studio,
                    responses,
                    raw;
                    dir = dir,
                    script_path = script_path,
                    project_ref = project_ref,
                    name_ref = name_ref,
                    last_sem_rev = last_sem_rev,
                )
                payload_obs[] = Bonito.JSON.json(updated)
            catch err
                err isa Union{ArgumentError, SystemError, Base.IOError} || rethrow()
                state_snap = lock(studio.lock) do
                    deepcopy(studio.state)
                end
                payload_obs[] = Bonito.JSON.json(_project_panel_payload(
                    state_snap;
                    project = project_ref[],
                    name = name_ref[],
                    dir = dir,
                    script_path = script_path,
                    save_error = sprint(showerror, err),
                ))
            end
        end

        tpl_id = "cw-tpl-" * string(hash(session); base = 16)
        proj_id = "cw-proj-" * string(hash(session); base = 16)
        dag_id = "cw-dag-" * string(hash(session); base = 16)

        status_row = DOM.div(
            DOM.span(
                initial_payload.status.label;
                class = "cw-project-pill",
                title = initial_payload.status.detail,
                style = "background:$(initial_payload.status.color);color:#ffffff;",
            ),
            DOM.span(initial_payload.status.detail; class = "cw-project-detail");
            class = "cw-project-status-row",
        )

        template_options = [DOM.option(lbl; value = string(k)) for (k, lbl) in dag_templates()]
        template_group = DOM.div(
            DOM.label("Template"; var"for" = tpl_id),
            DOM.select(template_options...; id = tpl_id, class = "cw-project-template"),
            DOM.button("Load template"; type = "button", class = "cw-project-load-btn");
            class = "cw-project-group",
        )

        project_group = DOM.div(
            DOM.label("Project"; var"for" = proj_id),
            DOM.input(;
                type = "text",
                id = proj_id,
                class = "cw-project-input",
                value = initial_payload.project,
                placeholder = "optional",
            );
            class = "cw-project-group",
        )

        dag_group = DOM.div(
            DOM.label("DAG name"; var"for" = dag_id),
            DOM.input(;
                type = "text",
                id = dag_id,
                class = "cw-project-dag-input",
                value = initial_payload.name,
                placeholder = "optional",
            );
            class = "cw-project-group",
        )

        file_title = initial_payload.script_path !== nothing ?
            initial_payload.script_path :
            (initial_payload.dir == "." ? initial_payload.filename : joinpath(initial_payload.dir, initial_payload.filename))

        save_group = DOM.div(
            DOM.span("File"; class = "cw-project-preview-label"),
            DOM.code(initial_payload.filename; class = "cw-project-filename", title = file_title),
            DOM.button("Save .jl Script"; type = "button", class = "cw-project-save-btn"),
            DOM.span(""; class = "cw-project-save-status", var"aria-live" = "polite");
            class = "cw-project-group",
        )

        controls_row = DOM.div(
            template_group,
            project_group,
            dag_group,
            save_group;
            class = "cw-project-controls",
        )

        panel = DOM.div(
            DOM.style(_PROJECT_PANEL_CSS),
            status_row,
            controls_row;
            class = "cw-panel cw-project-panel",
        )

        Bonito.onload(session, panel, js"""
            (element) => {
                $(script)
                mountProjectScriptPanel(element, $(payload_obs), $(action_obs));
            }
        """)

        return panel
    end
end

"""
    resolve_workbench_launch_state(state_or_path = DAGState(; graph_kind = :digraph);
        template = nothing) -> DAGState

Resolve the initial `DAGState` for [`causal_workbench`](@ref) from either a
`DAGState` or a file path (`.jl`, `.json`, `.tldr`). When `template` is given
and the resolved state is empty (or the path does not yet exist), returns
[`dag_template`](@ref)`(template)`.
"""
function resolve_workbench_launch_state(
    state::DAGState = DAGState(; graph_kind = :digraph);
    template::Union{Nothing, Symbol} = nothing,
)
    if template !== nothing && isempty(state.semantics.nodes)
        return dag_template(template)
    end
    return state
end

function resolve_workbench_launch_state(
    path::AbstractString;
    template::Union{Nothing, Symbol} = nothing,
)
    if isfile(path)
        return load_workbench_file(path)
    elseif template !== nothing
        return dag_template(template)
    else
        return DAGState(; graph_kind = :digraph)
    end
end

"""
    causal_workbench(state::DAGState = DAGState(; graph_kind = :digraph);
        port = 8091, horizon = 3, data = nothing, template = nothing,
        project = nothing, name = nothing, dir = ".", script_path = nothing,
        qr = false)
    causal_workbench(path::AbstractString;
        port = 8091, horizon = 3, data = nothing, project = nothing, name = nothing,
        template = nothing, qr = false)

Launch the interactive Causal Workbench at `http://127.0.0.1:port`, mounting
`DAGMakie`'s 60fps SVG DAG Studio alongside the `CausalDynamics` temporal
unrolling, executable simulation, data/estimation, and project script panels.
When `qr = true`, prints the local URL and a terminal QR code to `stdout`.
Close with `close(server)`.
"""
function causal_workbench(
    state::DAGState = DAGState(; graph_kind = :digraph);
    port::Int = 8091,
    horizon::Int = 3,
    data::Union{Nothing, DataFrames.DataFrame} = nothing,
    template::Union{Nothing, Symbol} = nothing,
    project::Union{Nothing, AbstractString} = nothing,
    name::Union{Nothing, AbstractString} = nothing,
    dir::AbstractString = ".",
    script_path::Union{Nothing, AbstractString} = nothing,
    qr::Bool = false,
)
    launch_state = resolve_workbench_launch_state(state; template = template)
    drawer = workbench_drawer_panel(;
        horizon = horizon,
        data = data,
        initial_open = false,
        share_url = "http://127.0.0.1:$port",
    )
    project_panel = project_script_panel(;
        project = project,
        name = name,
        dir = dir,
        script_path = script_path,
    )
    server = dag_studio(
        launch_state;
        port = port,
        panels = [drawer, project_panel],
        title = "Causal Workbench",
    )
    if qr
        local_url = "http://127.0.0.1:$port"
        println("Causal Workbench ready:")
        println("  URL:   ", local_url)
        print_terminal_qr(local_url)
    end
    return server
end

function causal_workbench(
    path::AbstractString;
    port::Int = 8091,
    horizon::Int = 3,
    data::Union{Nothing, DataFrames.DataFrame} = nothing,
    project::Union{Nothing, AbstractString} = nothing,
    name::Union{Nothing, AbstractString} = nothing,
    template::Union{Nothing, Symbol} = nothing,
    qr::Bool = false,
)
    state = resolve_workbench_launch_state(path; template = template)
    return causal_workbench(
        state;
        port = port,
        horizon = horizon,
        data = data,
        project = project,
        name = name,
        dir = dirname(abspath(path)),
        script_path = path,
        qr = qr,
    )
end
