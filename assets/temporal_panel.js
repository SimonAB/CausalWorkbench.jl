/* SPDX-License-Identifier: MIT */
function mountTemporalPanel(host, horizonObs, payloadObs, studioCommands, studioResponses) {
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

    host.classList.add("cw-panel");

    // Clear header explaining how the two panes relate
    const header = html("div", undefined, "cw-header");
    header.append(
        html("h3", "Unrolled temporal graph (t = 0 … T)"),
        html("p", "Edit structure on the left; scrub the time horizon below to inspect unrolled dynamics and longitudinal identification.", "cw-subtitle"),
    );

    // Horizon scrubber
    const scrubBar = html("div", undefined, "cw-scrubber-bar");
    const scrubLabel = html("span", "", "cw-scrubber-label");
    const slider = html("input", undefined, "cw-scrubber");
    slider.type = "range";
    slider.min = "0";
    slider.max = "10";
    slider.step = "1";
    slider.value = String(horizonObs.value ?? 3);
    slider.setAttribute("aria-label", "Temporal unrolling horizon T");
    const updateScrubLabel = t => { scrubLabel.textContent = "Horizon T = " + t + "  (t = 0 … " + t + ")"; };
    updateScrubLabel(slider.value);
    slider.addEventListener("input", () => {
        const t = parseInt(slider.value, 10);
        updateScrubLabel(t);
        horizonObs.notify(t);
    });
    scrubBar.append(scrubLabel, slider);

    // Unrolled SVG canvas
    const canvas = svg("svg", { viewBox: "0 0 640 310", class: "cw-svg", role: "img", "aria-label": "Unrolled temporal DAG" });
    const defs = svg("defs");
    const arrowId = "cw-arrow-" + crypto.randomUUID();
    for (const [colour, suffix] of [
        ["#485464", "regular"],
        ["#2a7f62", "causal"],
        ["#ad344c", "open"],
        ["#977653", "blocked"],
    ]) {
        const marker = svg("marker", { id: arrowId + "-" + suffix, viewBox: "0 0 10 10", refX: 9, refY: 5, markerWidth: 6, markerHeight: 6, orient: "auto" });
        marker.append(svg("path", { d: "M 0 0 L 10 5 L 0 10 z", fill: colour }));
        defs.append(marker);
    }
    const guideGroup = svg("g");
    const edgeGroup = svg("g");
    const nodeGroup = svg("g");
    canvas.append(defs, guideGroup, edgeGroup, nodeGroup);

    // Compact legend for unrolled glyphs & roles
    const legend = html("div", undefined, "cw-legend");
    const swatch = (shape, cls, text) => {
        const item = html("span", undefined, "cw-legend-item");
        const icon = svg("svg", { viewBox: "0 0 18 18", width: "15", height: "15", "aria-hidden": "true" });
        if (shape === "rect") {
            icon.append(svg("rect", { x: 2, y: 4, width: 14, height: 10, rx: 3, ry: 3, class: "cw-node-rect " + cls }));
        } else {
            icon.append(svg("circle", { cx: 9, cy: 9, r: 6, class: "cw-node-circle " + cls }));
        }
        item.append(icon, html("span", text));
        return item;
    };
    legend.append(
        swatch("circle", "cw-node-exposure", "Exposure"),
        swatch("circle", "cw-node-outcome", "Outcome"),
        swatch("circle", "cw-node-feedback", "Feedback confounder"),
        swatch("rect", "", "Interval summary"),
        swatch("circle", "cw-node-global", "Single-node support"),
    );

    // Structured longitudinal diagnostics card
    const diagBox = html("div", undefined, "cw-diag");

    // Labelled temporal inspector
    const inspector = html("details", undefined, "cw-section");
    inspector.open = true;
    inspector.append(html("summary", "Node temporal properties"));
    const form = html("div", undefined, "cw-form-grid");

    const nodeSelect = html("select");
    const supportSelect = html("select");
    for (const [label, val] of [["Pointwise (one node per t)", "pointwise"], ["Global (single shared node)", "global"], ["From onset (single node from t₀)", "from_onset"]]) {
        const opt = html("option", label);
        opt.value = val;
        supportSelect.append(opt);
    }
    const onsetLabel = html("label", "Onset time t₀");
    const onsetInput = html("input");
    onsetInput.type = "number";
    onsetInput.min = "0";
    onsetInput.max = "20";
    onsetInput.value = "0";

    const repSelect = html("select");
    for (const [label, val] of [
        ["Unspecified", "unspecified"],
        ["State (point value)", "state"],
        ["Event (occurrence)", "event"],
        ["Attribute (baseline)", "attribute"],
        ["Trajectory", "trajectory"],
        ["Interval summary (rounded rect)", "interval_summary"],
    ]) {
        const opt = html("option", label);
        opt.value = val;
        repSelect.append(opt);
    }
    const refInput = html("input");
    refInput.type = "text";
    refInput.placeholder = "e.g. host, cohort (optional)";

    form.append(
        html("label", "Variable"), nodeSelect,
        html("label", "Temporal support"), supportSelect,
        onsetLabel, onsetInput,
        html("label", "Value representation"), repSelect,
        html("label", "Referent ID"), refInput,
    );
    const applyBtn = html("button", "Apply temporal settings");
    applyBtn.type = "button";
    inspector.append(form, applyBtn);

    // Code drawer
    const codeDrawer = html("details", undefined, "cw-section");
    codeDrawer.append(html("summary", "CausalDynamics Julia code"));
    const codeArea = html("textarea", undefined, "cw-code");
    codeArea.rows = 10;
    codeArea.readOnly = true;
    codeDrawer.append(codeArea);

    host.append(header, scrubBar, canvas, legend, diagBox, inspector, codeDrawer);

    let latestSnapshot = null;
    let seq = 10000;

    function syncInspectorFromSnapshot() {
        if (!latestSnapshot) return;
        const prev = nodeSelect.value;
        nodeSelect.replaceChildren();
        for (const n of latestSnapshot.nodes || []) {
            const opt = html("option", n.label);
            opt.value = n.id;
            nodeSelect.append(opt);
        }
        if (prev && (latestSnapshot.nodes || []).some(n => n.id === prev)) nodeSelect.value = prev;
        loadSelectedNodeMeta();
    }

    function loadSelectedNodeMeta() {
        if (!latestSnapshot) return;
        const node = (latestSnapshot.nodes || []).find(n => n.id === nodeSelect.value);
        const meta = node?.metadata || {};
        supportSelect.value = meta.temporal_support || "pointwise";
        onsetInput.value = meta.onset_time ?? "0";
        const hideOnset = supportSelect.value !== "from_onset";
        onsetLabel.hidden = hideOnset;
        onsetInput.hidden = hideOnset;
        repSelect.value = meta.value_representation || "unspecified";
        refInput.value = meta.referent_id || "";
    }

    nodeSelect.addEventListener("change", loadSelectedNodeMeta);
    supportSelect.addEventListener("change", () => {
        const hideOnset = supportSelect.value !== "from_onset";
        onsetLabel.hidden = hideOnset;
        onsetInput.hidden = hideOnset;
    });
    applyBtn.addEventListener("click", () => {
        if (!latestSnapshot || !nodeSelect.value) return;
        const metadata = {
            temporal_support: supportSelect.value,
            value_representation: repSelect.value,
        };
        if (supportSelect.value === "from_onset") {
            metadata.onset_time = parseInt(onsetInput.value || "0", 10);
        }
        if (refInput.value.trim()) {
            metadata.referent_id = refInput.value.trim();
        }
        studioCommands.notify(JSON.stringify({
            version: 1,
            request: ++seq,
            revision: latestSnapshot.revision,
            op: "set_node_metadata",
            id: nodeSelect.value,
            metadata,
        }));
    });

    const subDigits = t => String(t).replace(/[0-9]/g, d => "₀₁₂₃₄₅₆₇₈₉"[d]);

    function computeShortSymbols(rowsByVar) {
        const entries = [...rowsByVar.entries()].map(([id, info]) => {
            const clean = (info.display || id).replace(/\s+/g, "");
            return { id, clean: clean || id, len: 1 };
        });
        for (let iter = 0; iter < 32; iter++) {
            const groups = new Map();
            for (const e of entries) {
                const key = e.clean.slice(0, e.len).toLowerCase();
                if (!groups.has(key)) groups.set(key, []);
                groups.get(key).push(e);
            }
            let changed = false;
            for (const group of groups.values()) {
                if (group.length <= 1) continue;
                for (const e of group) {
                    if (e.len < e.clean.length) {
                        e.len += 1;
                        changed = true;
                    }
                }
            }
            if (!changed) break;
        }
        const symbols = new Map();
        const used = new Map();
        for (const e of entries) {
            let sym = e.clean.slice(0, e.len);
            const count = used.get(sym.toLowerCase()) || 0;
            used.set(sym.toLowerCase(), count + 1);
            if (count > 0) sym = sym + (count + 1);
            symbols.set(e.id, sym);
        }
        return symbols;
    }

    function renderPayload(raw) {
        if (!raw) return;
        const payload = JSON.parse(raw);
        guideGroup.replaceChildren();
        edgeGroup.replaceChildren();
        nodeGroup.replaceChildren();
        diagBox.replaceChildren();

        if (payload.error) {
            diagBox.className = "cw-diag cw-diag-warn";
            diagBox.append(html("div", "Unrolling error", "cw-diag-badge"), html("div", payload.error));
            codeArea.value = "";
            return;
        }

        const nodes = payload.nodes || [];
        const edges = payload.edges || [];
        const T = payload.horizon ?? 0;
        const feedbackKeys = new Set(
            (payload.longitudinal?.feedback_nodes || []).map(([v, t]) => v + "[" + t + "]")
        );
        const expVar = latestSnapshot?.query?.exposure?.[0] || null;
        const outVar = latestSnapshot?.query?.outcome?.[0] || null;

        // Distinct rows (by variable) and time columns 0..T
        const rowsByVar = new Map();
        for (const n of nodes) {
            if (!rowsByVar.has(n.variable)) {
                const snapNode = (latestSnapshot?.nodes || []).find(sn => sn.id === n.variable);
                rowsByVar.set(n.variable, { y: n.y, display: snapNode?.label || n.variable });
            }
        }

        const width = 640, height = 310;
        const leftMargin = 104, rightMargin = 38, topMargin = 38, bottomMargin = 26;
        const maxX = Math.max(T, 1);
        const maxY = Math.max(...nodes.map(n => n.y), 1);
        const sx = x => leftMargin + (T > 0 ? (x / maxX) * (width - leftMargin - rightMargin) : (width - leftMargin - rightMargin) / 2);
        const sy = y => height - bottomMargin - (maxY > 0 ? (y / maxY) * (height - topMargin - bottomMargin) : (height - topMargin - bottomMargin) / 2);

        // Draw time column guides and headers (t = 0 .. T)
        for (let t = 0; t <= T; t++) {
            const gx = sx(t);
            guideGroup.append(svg("line", { x1: gx, y1: topMargin - 10, x2: gx, y2: height - bottomMargin + 10, class: "cw-time-guide" }));
            const th = svg("text", { x: gx, y: 18, "text-anchor": "middle", class: "cw-time-label" });
            th.textContent = "t = " + t;
            guideGroup.append(th);
        }

        // Draw left-margin variable row labels
        for (const [, info] of rowsByVar) {
            const gy = sy(info.y);
            const rl = svg("text", { x: leftMargin - 18, y: gy + 4, "text-anchor": "end", class: "cw-row-label" });
            rl.textContent = info.display;
            guideGroup.append(rl);
        }

        const pos = new Map();
        for (const n of nodes) pos.set(n.index, { x: sx(n.x), y: sy(n.y), node: n });

        const r = 15;
        const pointToSegDist = (px, py, ax, ay, bx, by) => {
            const vx = bx - ax, vy = by - ay;
            const l2 = vx * vx + vy * vy;
            if (l2 === 0) return Math.hypot(px - ax, py - ay);
            const t = Math.max(0, Math.min(1, ((px - ax) * vx + (py - ay) * vy) / l2));
            return Math.hypot(px - (ax + t * vx), py - (ay + t * vy));
        };

        const edgeClassMap = new Map();
        const longitPaths = payload.longitudinal;
        if (longitPaths) {
            for (const [kind, cls] of [
                ["blocked_edges", "blocked"],
                ["biasing_edges", "open"],
                ["causal_edges", "causal"],
            ]) {
                for (const [s, d] of longitPaths[kind] || []) {
                    edgeClassMap.set(s + "->" + d, cls);
                }
            }
        }

        for (const e of edges) {
            const a = pos.get(e.src), b = pos.get(e.dst);
            if (!a || !b) continue;
            const dx = b.x - a.x, dy = b.y - a.y;
            const len = Math.hypot(dx, dy) || 1;
            const ux = dx / len, uy = dy / len;

            // Check if any intermediate node obstructs the straight segment a -> b
            let obstructed = false;
            for (const [idx, p] of pos) {
                if (idx === e.src || idx === e.dst) continue;
                if (pointToSegDist(p.x, p.y, a.x, a.y, b.x, b.y) < r + 7) {
                    obstructed = true;
                    break;
                }
            }

            let d;
            if (obstructed) {
                const sameCol = Math.abs(dx) < 2;
                let nx, ny, bow;
                if (sameCol) {
                    // Downward skips bow right, upward skips bow left (scaled by vertical span)
                    const span = Math.abs(a.node.y - b.node.y);
                    const dir = dy > 0 ? 1 : -1;
                    nx = dir;
                    ny = 0;
                    bow = 22 + Math.min(span, 4) * 9;
                } else {
                    // Diagonal edges that clip a node arc gently above the line
                    nx = -uy;
                    ny = ux;
                    if (ny > 0) { nx = -nx; ny = -ny; }
                    bow = Math.max(26, len * 0.14);
                }
                const cx = (a.x + b.x) / 2 + nx * bow;
                const cy = (a.y + b.y) / 2 + ny * bow;
                const sdx = cx - a.x, sdy = cy - a.y, sl = Math.hypot(sdx, sdy) || 1;
                const edx = cx - b.x, edy = cy - b.y, el = Math.hypot(edx, edy) || 1;
                const x1 = a.x + (sdx / sl) * (r + 1), y1 = a.y + (sdy / sl) * (r + 1);
                const x2 = b.x + (edx / el) * (r + 3), y2 = b.y + (edy / el) * (r + 3);
                d = `M ${x1} ${y1} Q ${cx} ${cy} ${x2} ${y2}`;
            } else {
                const x1 = a.x + ux * (r + 1), y1 = a.y + uy * (r + 1);
                const x2 = b.x - ux * (r + 3), y2 = b.y - uy * (r + 3);
                d = `M ${x1} ${y1} L ${x2} ${y2}`;
            }
            const roleStyle = edgeClassMap.get(e.src + "->" + e.dst) || "regular";
            const edgeCls = roleStyle === "regular" ? "cw-edge" : "cw-edge cw-edge-" + roleStyle;
            edgeGroup.append(svg("path", {
                d,
                class: edgeCls,
                "marker-end": `url(#${arrowId}-${roleStyle})`,
            }));
        }

        const shortSymMap = computeShortSymbols(rowsByVar);

        for (const n of nodes) {
            const p = pos.get(n.index);
            const g = svg("g", { transform: `translate(${p.x} ${p.y})` });
            const isFeedback = n.time !== null && feedbackKeys.has(n.variable + "[" + n.time + "]");
            const extra = [
                n.variable === expVar ? "cw-node-exposure" : "",
                n.variable === outVar ? "cw-node-outcome" : "",
                isFeedback ? "cw-node-feedback" : "",
                n.is_single_node ? "cw-node-global" : "",
            ].filter(Boolean).join(" ");

            if (n.glyph === "rounded_rect") {
                g.append(svg("rect", {
                    x: -18, y: -13, width: 36, height: 26, rx: 6, ry: 6,
                    class: "cw-node-rect " + extra,
                }));
            } else {
                g.append(svg("circle", {
                    r: r,
                    class: "cw-node-circle " + extra,
                }));
            }
            const sym = shortSymMap.get(n.variable) || n.variable;
            const shortLbl = n.time === null ? sym : sym + subDigits(n.time);
            const lbl = svg("text", { y: 4, "text-anchor": "middle", "font-size": "11", "font-weight": "600", fill: "#24303d" });
            lbl.textContent = shortLbl;
            const title = svg("title");
            title.textContent = n.label + " (" + n.value_representation + ")";
            g.append(title, lbl);
            nodeGroup.append(g);
        }

        // Structured diagnostics card
        const longit = payload.longitudinal;
        const list = html("ul");
        if (longit) {
            const estKind = longit.estimand || "total";
            const estLabel = estKind === "direct" ? "Controlled direct effect"
                : estKind === "indirect" ? "Natural indirect effect"
                : "Total effect";
            const expText = longit.exposure[0] + subDigits(longit.exposure[1]);
            const outText = longit.outcome[0] + subDigits(longit.outcome[1]);
            const isWarn = longit.has_treatment_confounder_feedback || longit.estimand_status === "not_identifiable";
            diagBox.className = isWarn ? "cw-diag cw-diag-warn" : "cw-diag";

            if (longit.has_treatment_confounder_feedback) {
                diagBox.append(html("div", estLabel + " · Sequential g-methods required (treatment–confounder feedback)", "cw-diag-badge"));
            } else if (longit.estimand_status === "identified") {
                diagBox.append(html("div", estLabel + " (" + expText + " → " + outText + ") · Identified", "cw-diag-badge"));
            } else if (longit.estimand_status === "not_identifiable") {
                diagBox.append(html("div", estLabel + " (" + expText + " → " + outText + ") · Not identifiable", "cw-diag-badge"));
            } else {
                diagBox.append(html("div", estLabel + " (" + expText + " → " + outText + ")", "cw-diag-badge"));
            }

            // Estimand-specific adjustment set / mediator summary on the unrolled DAG
            const adjSets = longit.adjustment_sets || [];
            const meds = longit.mediators || [];
            if (longit.estimand_status === "identified") {
                const adjText = adjSets.length && adjSets[0].length ? "{" + adjSets[0].join(", ") + "}" : "∅";
                if (estKind === "direct") {
                    list.append(html("li",
                        "Controlled direct effect " + expText + " → " + outText +
                        " (strategy: " + (longit.estimand_strategy || "direct") + "): adjustment set " + adjText +
                        (meds.length ? "; mediators held constant: {" + meds.join(", ") + "}." : ".")
                    ));
                } else if (estKind === "indirect") {
                    list.append(html("li",
                        "Natural indirect effect " + expText + " → " + outText +
                        (meds.length ? " through {" + meds.join(", ") + "}" : "") +
                        (adjSets.length && adjSets[0].length ? " adjusting for " + adjText : " (no baseline adjustment needed)") + "."
                    ));
                } else {
                    list.append(html("li",
                        "Single-timepoint total effect " + expText + " → " + outText +
                        ": minimal adjustment set " + adjText + "."
                    ));
                }
            } else if (longit.point_identifiable && estKind === "total") {
                const adjText = longit.point_adjustment.length ? "{" + longit.point_adjustment.join(", ") + "}" : "∅";
                list.append(html("li",
                    "Single-timepoint total effect " + expText + " → " + outText +
                    ": backdoor adjustment set " + adjText + "."
                ));
            }
            for (const d of longit.estimand_diagnostics || []) list.append(html("li", d));
            for (const d of payload.diagnostics || []) list.append(html("li", d));
        } else {
            diagBox.className = "cw-diag";
            diagBox.append(html("div", "Select an exposure and outcome", "cw-diag-badge"));
            list.append(html("li", "Click a node on the left canvas and mark one Exposure and one Outcome to evaluate longitudinal identification."));
            for (const d of payload.diagnostics || []) list.append(html("li", d));
        }
        diagBox.append(list);
        codeArea.value = payload.code || "";
    }

    studioResponses.on(raw => {
        if (!raw) return;
        const msg = JSON.parse(raw);
        if (msg.snapshot) {
            latestSnapshot = msg.snapshot;
            syncInspectorFromSnapshot();
            if (payloadObs.value) renderPayload(payloadObs.value);
        }
    });
    if (studioResponses.value) {
        const initMsg = JSON.parse(studioResponses.value);
        if (initMsg.snapshot) {
            latestSnapshot = initMsg.snapshot;
            syncInspectorFromSnapshot();
        }
    }

    payloadObs.on(renderPayload);
    if (payloadObs.value) renderPayload(payloadObs.value);
}
