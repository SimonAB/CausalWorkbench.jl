/* SPDX-License-Identifier: MIT */
function mountSimulationPanel(host, configObs, payloadObs) {
    const ns = "http://www.w3.org/2000/svg";
    const html = (tag, text, cls) => {
        const el = document.createElement(tag);
        if (text !== undefined) el.textContent = text;
        if (cls) el.className = cls;
        return el;
    };
    const svg = (tag, attrs = {}) => {
        const el = document.createElementNS(ns, tag);
        for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, v);
        return el;
    };

    host.classList.add("cw-panel", "cw-sim-panel");
    const header = html("div", undefined, "cw-header");
    header.append(
        html("h3", "Simulate interventions"),
        html("p", "Compare the same unit under two regimes using shared exogenous draws. Preview do(·) on the canvas shows only the graphical change.", "cw-subtitle"),
    );

    const cfg = JSON.parse(configObs.value || "{}");
    const form = html("div", undefined, "cw-form-grid");

    const actionList = html("div");
    const addAction = html("button", "Add action");
    addAction.type = "button";
    const actionHint = html("p", "", "cw-subtitle");
    const actionRows = [];
    let targets = [];

    function syncTarget(select, variable) {
        select.replaceChildren();
        for (const target of targets) {
            const option = html("option", target.label);
            option.value = target.id;
            select.append(option);
        }
        if (variable && !targets.some(target => target.id === variable)) {
            const missing = html("option", variable + " (removed)");
            missing.value = variable;
            select.append(missing);
        }
        if (variable) select.value = variable;
    }

    function updateActions() {
        addAction.disabled = targets.length === 0;
        actionHint.textContent = actionRows.length === 0
            ? "No actions. Both regimes follow the same mechanisms."
            : "Actions persist from their start time. For one target, the latest start time wins. At equal start times, the last listed action wins.";
    }

    function appendAction(action) {
        const row = html("fieldset");
        const title = html("legend", "Action " + (actionRows.length + 1));
        const fields = html("div", undefined, "cw-form-grid");
        const kind = html("select");
        for (const [label, value] of [
            ["Hard intervention do(X = v)", "do"],
            ["LMTP additive shift (X + δ)", "shift"],
        ]) {
            const option = html("option", label);
            option.value = value;
            kind.append(option);
        }
        kind.value = action.kind;
        const target = html("select");
        syncTarget(target, action.variable);
        const onset = html("input");
        onset.type = "number";
        onset.min = "0";
        onset.value = String(action.onset_time);
        const value = html("input");
        value.type = "number";
        value.step = "any";
        value.value = String(action.value);
        const remove = html("button", "Remove action");
        remove.type = "button";
        const entry = { title, kind, target, onset, value };
        remove.addEventListener("click", () => {
            actionRows.splice(actionRows.indexOf(entry), 1);
            row.remove();
            actionRows.forEach((item, i) => { item.title.textContent = "Action " + (i + 1); });
            updateActions();
            pushConfig();
        });
        fields.append(
            html("label", "Intervention"), kind,
            html("label", "Target variable"), target,
            html("label", "Start time"), onset,
            html("label", "Value / shift δ"), value,
        );
        for (const input of [kind, target, onset, value]) {
            input.addEventListener("change", pushConfig);
        }
        row.append(title, fields, remove);
        actionRows.push(entry);
        actionList.append(row);
    }

    addAction.addEventListener("click", () => {
        const target = targets.find(node => !actionRows.some(row => row.target.value === node.id))
            || targets[0];
        appendAction({ kind: "do", variable: target.id, onset_time: 0, value: 1 });
        actionRows.at(-1).target.focus();
        updateActions();
        pushConfig();
    });

    const unitInput = html("input");
    unitInput.type = "number";
    unitInput.min = "1";
    unitInput.max = String(cfg.n_draws ?? 250);
    unitInput.value = String(cfg.unit_idx ?? 1);

    const horizonInput = html("input");
    horizonInput.type = "number";
    horizonInput.required = true;
    horizonInput.min = "0";
    horizonInput.max = "20";
    horizonInput.value = String(cfg.horizon ?? 3);

    form.append(
        html("label", "Unit number"), unitInput,
        html("label", "Horizon T"), horizonInput,
    );

    const code = html("details");
    code.append(html("summary", "Julia code"));
    const codeSource = html("pre");
    code.append(codeSource);
    code.hidden = true;

    const summaryBar = html("div", undefined, "cw-diag");
    const legend = html("div", undefined, "cw-legend");
    const lineSwatch = (colour, dash, text) => {
        const item = html("span", undefined, "cw-legend-item");
        const icon = svg("svg", { viewBox: "0 0 24 10", width: "22", height: "10", "aria-hidden": "true" });
        const attrs = { x1: 1, y1: 5, x2: 23, y2: 5, stroke: colour, "stroke-width": 2.2 };
        if (dash) attrs["stroke-dasharray"] = dash;
        icon.append(svg("line", attrs));
        item.append(icon, html("span", text));
        return item;
    };
    legend.append(
        lineSwatch("#64748b", "", "Observational mean"),
        lineSwatch("#245a85", "", "Interventional mean"),
        lineSwatch("#c2410c", "4 2", "Unit counterfactual"),
    );

    const grid = html("div", undefined, "cw-spark-grid");
    host.append(header, form, actionList, addAction, actionHint, summaryBar, legend, grid, code);

    let debounceTimer = null;
    function pushConfig() {
        if (!horizonInput.reportValidity()) return;
        code.hidden = true;
        clearTimeout(debounceTimer);
        debounceTimer = setTimeout(() => {
            configObs.notify(JSON.stringify({
                horizon: Number(horizonInput.value || cfg.horizon || 0),
                actions: actionRows.map(row => ({
                    kind: row.kind.value,
                    variable: row.target.value,
                    onset_time: row.onset.value,
                    value: row.value.value,
                })),
                unit_idx: unitInput.value,
                n_draws: cfg.n_draws ?? 250,
                seed: cfg.seed ?? 42,
            }));
        }, 45);
    }

    for (const input of [unitInput, horizonInput]) input.addEventListener("change", pushConfig);
    for (const action of cfg.actions || []) appendAction(action);
    updateActions();

    function renderSim(raw) {
        if (!raw) return;
        const payload = JSON.parse(raw);
        const nextTargets = payload.targets || [];
        if (JSON.stringify(nextTargets) !== JSON.stringify(targets)) {
            targets = nextTargets;
            for (const row of actionRows) syncTarget(row.target, row.target.value);
            updateActions();
        }
        code.hidden = !payload.julia_code;
        codeSource.textContent = payload.julia_code || "";
        grid.replaceChildren();
        summaryBar.replaceChildren();

        if (payload.error) {
            summaryBar.className = "cw-diag cw-diag-warn";
            summaryBar.textContent = payload.error;
            return;
        }
        summaryBar.className = "cw-diag";
        const ate = payload.ate_at_T;
        const ueff = payload.unit_effect_at_T;
        if (ate !== null && ate !== undefined) {
            const sign = v => (v >= 0 ? "+" : "") + v.toFixed(3);
            summaryBar.append(
                html("div", "Outcome effect at t = " + payload.horizon + " (" + payload.n_draws + " shared-U draws)", "cw-diag-badge"),
                html("div", "Population ΔE[Y] = " + sign(ate) + "   ·   Unit #" + payload.unit_idx + " counterfactual ΔY = " + sign(ueff)),
            );
        } else {
            summaryBar.textContent = "Mark an Outcome on the left canvas to read ΔE[Y] and unit counterfactual effects.";
        }

        for (const s of payload.series || []) {
            const card = html("div", undefined, "cw-spark-card");
            const top = html("div", undefined, "cw-spark-head");
            top.append(html("strong", s.label));
            const pill = s.invariant
                ? html("span", "Invariant", "cw-pill cw-pill-inv")
                : html("span", "Δmax " + s.max_abs_diff.toFixed(2), "cw-pill cw-pill-chg");
            top.append(pill);

            const W = 220, H = 74, px = 14, py = 10;
            const spark = svg("svg", { viewBox: `0 0 ${W} ${H}`, class: "cw-spark-svg", role: "img", "aria-label": s.label + " trajectory" });
            const allVals = [...s.obs_q10, ...s.obs_q90, ...s.cf_q10, ...s.cf_q90, ...s.unit_obs, ...s.unit_cf];
            let lo = Math.min(...allVals), hi = Math.max(...allVals);
            if (hi - lo < 1e-6) { lo -= 1; hi += 1; }
            const nT = s.times.length;
            const sx = i => nT > 1 ? px + (i / (nT - 1)) * (W - 2 * px) : W / 2;
            const sy = v => H - py - ((v - lo) / (hi - lo)) * (H - 2 * py);

            const poly = arr => arr.map((v, i) => `${sx(i).toFixed(1)},${sy(v).toFixed(1)}`).join(" ");
            if (nT > 1) {
                const ribbonPts = [
                    ...s.obs_q90.map((v, i) => `${sx(i).toFixed(1)},${sy(v).toFixed(1)}`),
                    ...s.obs_q10.slice().reverse().map((v, j) => `${sx(nT - 1 - j).toFixed(1)},${sy(v).toFixed(1)}`),
                ].join(" ");
                spark.append(svg("polygon", { points: ribbonPts, fill: "#cbd5e1", opacity: "0.45" }));
                spark.append(svg("polyline", { points: poly(s.obs_mean), fill: "none", stroke: "#64748b", "stroke-width": "1.8" }));
                spark.append(svg("polyline", { points: poly(s.cf_mean), fill: "none", stroke: "#245a85", "stroke-width": "2.1" }));
                spark.append(svg("polyline", { points: poly(s.unit_cf), fill: "none", stroke: "#c2410c", "stroke-width": "1.6", "stroke-dasharray": "4 2" }));
            } else if (nT === 1) {
                spark.append(svg("circle", { cx: sx(0), cy: sy(s.obs_mean[0]), r: 3.5, fill: "#64748b" }));
                spark.append(svg("circle", { cx: sx(0), cy: sy(s.cf_mean[0]), r: 3.5, fill: "#245a85" }));
            }
            card.append(top, spark);
            grid.append(card);
        }
    }

    payloadObs.on(renderSim);
    if (payloadObs.value) renderSim(payloadObs.value);
}
