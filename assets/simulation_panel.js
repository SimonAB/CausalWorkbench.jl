/* SPDX-License-Identifier: MIT */
function mountSimulationPanel(host, configObs, payloadObs, studioResponses) {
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
        html("h3", "Simulate an intervention"),
        html("p", "Compare the same unit under two regimes using shared exogenous draws. Preview do(·) on the canvas shows only the graphical change.", "cw-subtitle"),
    );

    const cfg = JSON.parse(configObs.value || "{}");
    const form = html("div", undefined, "cw-form-grid");

    const kindSelect = html("select");
    for (const [label, val] of [
        ["Observational baseline (none)", "none"],
        ["Hard intervention do(X = v)", "do"],
        ["LMTP additive shift (X + δ)", "shift"],
    ]) {
        const opt = html("option", label);
        opt.value = val;
        kindSelect.append(opt);
    }
    kindSelect.value = cfg.kind || "do";

    const varSelect = html("select");
    const onsetInput = html("input");
    onsetInput.type = "number";
    onsetInput.min = "0";
    onsetInput.max = "20";
    onsetInput.value = String(cfg.onset_time ?? 0);

    const valRow = html("div", undefined, "cw-val-row");
    const valSlider = html("input", undefined, "cw-scrubber");
    valSlider.type = "range";
    valSlider.min = "-2.0";
    valSlider.max = "2.0";
    valSlider.step = "0.1";
    valSlider.value = String(cfg.value ?? 1.0);
    const valReadout = html("span", Number(valSlider.value).toFixed(1), "cw-val-readout");
    valRow.append(valSlider, valReadout);

    const unitInput = html("input");
    unitInput.type = "number";
    unitInput.min = "1";
    unitInput.max = "250";
    unitInput.value = String(cfg.unit_idx ?? 1);

    const horizonInput = html("input");
    horizonInput.type = "number";
    horizonInput.min = "1";
    horizonInput.max = "20";
    horizonInput.value = String(cfg.horizon ?? 3);

    form.append(
        html("label", "Intervention"), kindSelect,
        html("label", "Target variable"), varSelect,
        html("label", "Start time"), onsetInput,
        html("label", "Value / shift δ"), valRow,
        html("label", "Unit number"), unitInput,
        html("label", "Horizon T"), horizonInput,
    );

    function syncIntervention() {
        for(const control of [varSelect,onsetInput,valSlider]) control.disabled=kindSelect.value==="none";
        valReadout.hidden=kindSelect.value==="none";
    }
    kindSelect.addEventListener("change",syncIntervention);
    syncIntervention();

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
    host.append(header, form, summaryBar, legend, grid);

    let debounceTimer = null;
    function pushConfig() {
        clearTimeout(debounceTimer);
        debounceTimer = setTimeout(() => {
            configObs.notify(JSON.stringify({
                horizon: parseInt(horizonInput.value || "3", 10),
                kind: kindSelect.value,
                variable: varSelect.value,
                onset_time: parseInt(onsetInput.value || "0", 10),
                value: parseFloat(valSlider.value || "0"),
                unit_idx: parseInt(unitInput.value || "1", 10),
            }));
        }, 45);
    }

    valSlider.addEventListener("input", () => {
        valReadout.textContent = Number(valSlider.value).toFixed(1);
        pushConfig();
    });
    for (const el of [kindSelect, varSelect, onsetInput, unitInput, horizonInput]) {
        el.addEventListener("change", pushConfig);
    }

    function syncVars(raw) {
        if (!raw) return;
        const msg = JSON.parse(raw);
        if (!msg.snapshot) return;
        const nodes = msg.snapshot.nodes || [];
        const prev = varSelect.value || cfg.variable;
        varSelect.replaceChildren();
        for (const n of nodes) {
            const opt = html("option", n.label);
            opt.value = n.id;
            varSelect.append(opt);
        }
        if (prev && nodes.some(n => n.id === prev)) varSelect.value = prev;
        else if (msg.snapshot.query?.exposure?.[0]) varSelect.value = msg.snapshot.query.exposure[0];
    }

    function renderSim(raw) {
        if (!raw) return;
        const payload = JSON.parse(raw);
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

    studioResponses.on(syncVars);
    if (studioResponses.value) syncVars(studioResponses.value);
    payloadObs.on(renderSim);
    if (payloadObs.value) renderSim(payloadObs.value);
}
