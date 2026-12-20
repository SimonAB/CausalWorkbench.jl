/* SPDX-License-Identifier: MIT */
function mountDataPanel(host, reqObs, payloadObs) {
    const html = (tag, text, cls) => {
        const el = document.createElement(tag);
        if (text !== undefined) el.textContent = text;
        if (cls) el.className = cls;
        return el;
    };

    host.classList.add("cw-panel", "cw-data-panel");
    const header = html("div", undefined, "cw-header");
    header.append(
        html("h3", "Check the graph and estimate effects"),
        html("p", "Test the conditional independences implied by the graph. Estimation requires an identification certificate for the selected method.", "cw-subtitle"),
    );

    const form = html("div", undefined, "cw-form-grid");
    const fileInput = html("input");
    fileInput.type = "file";
    fileInput.accept = ".csv,text/csv";

    const methods = {
        lmtp_grid: "LMTP additive shift",
        discrete_lmtp: "Discrete LMTP contrast",
        iv_2sls: "Instrumental variable (2SLS)",
        frontdoor: "Frontdoor",
        proximal_2sls: "Proximal (2SLS)",
        mediation: "Interventional mediation",
    };
    const estimator = html("select");
    for (const [value, title] of Object.entries(methods)) {
        const option = html("option", title);
        option.value = value;
        estimator.append(option);
    }

    const fields = [];
    function field(key, title, initial, routes = [], required = false) {
        const label = html("label", title);
        const input = html("input");
        input.type = typeof initial === "number" ? "number" : "text";
        if (input.type === "number") input.step = "any";
        input.value = initial;
        input.required = required;
        form.append(label, input);
        fields.push({ key, label, input, routes });
        return input;
    }
    form.append(html("label", "Dataset (CSV)"), fileInput, html("label", "Estimator"), estimator);
    field("shift_delta", "Treatment shift δ", 0.5, ["lmtp_grid", "mediation"], true);
    field("instrument", "Instrument node (optional)", "", ["iv_2sls"]);
    field("mediator", "Frontdoor mediator node (optional)", "", ["frontdoor"]);
    field("mediator", "Mediator node", "", ["mediation"], true);
    field("nce", "Negative control exposure node", "", ["proximal_2sls"], true);
    field("nco", "Negative control outcome node", "", ["proximal_2sls"], true);
    field("treat_val", "Treatment value", 1, ["discrete_lmtp", "proximal_2sls"], true);
    field("control_val", "Control value", 0, ["discrete_lmtp", "proximal_2sls"], true);
    const alphaInput = field("alpha", "FDR α", 0.05, [], true);
    alphaInput.min = "0.001";
    alphaInput.max = "0.5";

    const assumptions = html("p", "Select the exposure and outcome under a total, direct or indirect query. Interventional mediation requires control of confounding for the exposure–outcome, exposure–mediator and mediator–outcome relationships, positivity under the shift, and correct working models. It returns plug-in point estimates.", "cw-subtitle");
    function showEstimatorFields() {
        for (const { label, input, routes } of fields) {
            const inactive = routes.length > 0 && !routes.includes(estimator.value);
            label.hidden = input.hidden = input.disabled = inactive;
        }
        assumptions.hidden = estimator.value !== "mediation";
    }
    estimator.addEventListener("change", showEstimatorFields);
    showEstimatorFields();

    let lastCsv = "";
    const runBtn = html("button", "Run checks and estimation");
    runBtn.type = "button";
    const sendReq = () => {
        const req = { csv: lastCsv, estimator: estimator.value };
        for (const { key, input } of fields) {
            if (input.disabled) continue;
            if (!input.reportValidity()) return;
            req[key] = input.type === "number" ? input.valueAsNumber : input.value.trim();
        }
        reqObs.notify(JSON.stringify(req));
    };
    fileInput.addEventListener("change", () => {
        const file = fileInput.files?.[0];
        if (!file) return;
        runBtn.disabled = true;
        file.text().then(txt => {
            if (fileInput.files[0] !== file) return;
            if (!txt.trim()) throw Error("The selected CSV is empty.");
            lastCsv = txt;
            runBtn.disabled = false;
            sendReq();
        }).catch(err => {
            if (fileInput.files[0] === file) {
                lastCsv = "";
                render(JSON.stringify({error:err.message}));
            }
        });
    });
    runBtn.addEventListener("click", sendReq);

    const falsBox = html("div", undefined, "cw-diag");
    const estBox = html("div", undefined, "cw-diag");
    const codeDrawer = html("details", undefined, "cw-section");
    codeDrawer.append(html("summary", "Julia estimation code"));
    const codeArea = html("textarea", undefined, "cw-code");
    codeArea.rows = 10;
    codeArea.readOnly = true;
    codeDrawer.append(codeArea);

    falsBox.setAttribute("role","status");
    estBox.setAttribute("role","status");
    codeArea.setAttribute("aria-label","Julia estimation code");
    host.append(header, form, assumptions, runBtn, falsBox, estBox, codeDrawer);

    const formatFixed = (value, digits = 4) => {
        if (!Number.isFinite(value)) return "n/a";
        const clean = value === 0 ? 0 : value;
        if (clean !== 0 && (Math.abs(clean) >= 1e12 || Math.abs(clean) < 1e-10)) {
            return clean.toExponential(Math.max(1, digits - 1));
        }
        let d = digits;
        if (clean !== 0) {
            while (d < 15 && Number(clean.toFixed(d)) === 0) d += 1;
            if (d >= 15 && Number(clean.toFixed(d)) === 0) {
                return clean.toExponential(Math.max(1, digits - 1));
            }
        }
        return clean.toFixed(d);
    };
    const formatDistinct = (values, baseDigits = 4) => {
        const unique = [...new Set(values.filter(Number.isFinite).map(v => (v === 0 ? 0 : v)))].sort((a, b) => a - b);
        const digitsByVal = new Map(unique.map(v => [v, baseDigits]));
        const precByVal = new Map();
        for (const v of unique) {
            if (v !== 0 && Math.abs(v) < 1e12 && Math.abs(v) >= 1e-10) {
                let d = baseDigits;
                while (d < 15 && Number(v.toFixed(d)) === 0) d += 1;
                digitsByVal.set(v, d);
            }
        }
        for (let i = 0; i + 1 < unique.length; i++) {
            const a = unique[i];
            const b = unique[i + 1];
            let d = Math.max(digitsByVal.get(a), digitsByVal.get(b));
            while (d < 15 && formatFixed(a, d) === formatFixed(b, d)) d += 1;
            if (formatFixed(a, d) === formatFixed(b, d)) {
                let p = 15;
                while (p <= 17 && a.toPrecision(p) === b.toPrecision(p)) p += 1;
                precByVal.set(a, Math.max(precByVal.get(a) || 0, p));
                precByVal.set(b, Math.max(precByVal.get(b) || 0, p));
            } else {
                digitsByVal.set(a, Math.max(digitsByVal.get(a), d));
                digitsByVal.set(b, Math.max(digitsByVal.get(b), d));
            }
        }
        const formatted = new Map();
        for (const v of unique) {
            formatted.set(v, precByVal.has(v) ? v.toPrecision(precByVal.get(v)) : formatFixed(v, digitsByVal.get(v)));
        }
        return v => Number.isFinite(v) ? formatted.get(v === 0 ? 0 : v) : "n/a";
    };
    const format = (value, digits = 4) => formatFixed(value, digits);

    function render(raw) {
        if (!raw) return;
        const p = JSON.parse(raw);
        falsBox.replaceChildren();
        estBox.replaceChildren();
        codeArea.value = "";
        codeDrawer.hidden = true;
        runBtn.disabled = !p.has_data && !lastCsv;

        if (p.error) {
            falsBox.className = "cw-diag cw-diag-warn";
            falsBox.append(html("div", "Data validation error", "cw-diag-badge"), html("div", p.error));
            estBox.hidden = true;
            return;
        }
        if (!p.has_data) {
            falsBox.className = "cw-diag";
            falsBox.textContent = "Choose a CSV to run the first check automatically, or supply a data frame when opening the Workbench.";
            estBox.hidden = true;
            return;
        }
        estBox.hidden = false;
        if (p.falsification_error) {
            falsBox.className = "cw-diag cw-diag-warn";
            falsBox.append(html("div", "Graph check unavailable", "cw-diag-badge"), html("div", p.falsification_error));
        } else if (p.falsification) {
            const f = p.falsification;
            falsBox.className = f.falsified ? "cw-diag cw-diag-warn" : "cw-diag";
            falsBox.append(html("div",
                f.falsified
                    ? `Graph falsified: ${f.n_violated} / ${f.n_tested} implied d-separations violated (FDR α = ${f.alpha})`
                    : !f.n_tested ? "The graph implies no testable independences for these data."
                    : `Testable implications: 0 / ${f.n_tested} violated (n = ${f.n})`,
                "cw-diag-badge"
            ));
            const ul = html("ul");
            for (const t of f.tests || []) {
                const tag = t.violated ? "✗ VIOLATED" : "✓ ok";
                ul.append(html("li", `${tag}: ${t.statement}  (r = ${format(t.partial_r, 3)}, q = ${format(t.q_value, 3)})`));
            }
            falsBox.append(ul);
        } else {
            falsBox.className = "cw-diag";
            falsBox.textContent = "Static d-separation falsification applies to :dag graphs.";
        }

        const e = p.estimation;
        if (e) {
            if (e.status === "blocked") {
                estBox.className = "cw-diag cw-diag-warn";
                estBox.append(html("div", "Estimation blocked by certificate gate", "cw-diag-badge"), html("div", e.reason));
            } else {
                const setUnavailable = (e.confidence_set === null || e.confidence_set === undefined) &&
                    Boolean(e.confidence_set_reason || e.estimator === "iv_2sls");
                estBox.className = e.positivity_warning || (e.wald_status && e.wald_status !== "available") || setUnavailable
                    ? "cw-diag cw-diag-warn" : "cw-diag";
                const shift = e.shift_delta === null ? "" : ` (δ = ${e.shift_delta})`;
                estBox.append(html("div", `${methods[e.estimator]}${shift}`, "cw-diag-badge"));
                if (e.estimator === "mediation") {
                    estBox.append(
                        html("div", `Direct = ${format(e.nde)} · Indirect = ${format(e.nie)} · Total = ${format(e.te)}`),
                        html("div", "Plug-in point estimates"),
                    );
                } else {
                    let uncertainty = "";
                    if (Number.isFinite(e.se) && Number.isFinite(e.ci_low) && Number.isFinite(e.ci_high)) {
                        const fmtCi = formatDistinct([e.ci_low, e.ci_high]);
                        uncertainty = ` (SE = ${format(e.se)}, 95% CI [${fmtCi(e.ci_low)}, ${fmtCi(e.ci_high)}])`;
                    }
                    estBox.append(html("div", `Estimate = ${format(e.estimate)}${uncertainty}`));
                }
                const levelPrefix = Number.isFinite(e.confidence_level) ? `${Math.round(100 * e.confidence_level)}% ` : "";
                if (Array.isArray(e.confidence_set)) {
                    const fmtSet = formatDistinct(e.confidence_set.flat());
                    const pieces = e.confidence_set.map(([lo, hi]) =>
                        (lo === null || lo === -Infinity ? "(−∞" : "[" + fmtSet(lo)) + ", " +
                        (hi === null || hi === Infinity ? "+∞)" : fmtSet(hi) + "]"));
                    estBox.append(html("div", `${levelPrefix}Anderson–Rubin set ` +
                        (pieces.join(" ∪ ") || "∅ (all candidates rejected)")));
                } else if (setUnavailable) {
                    const why = e.confidence_set_reason || e.reason || "No confidence set was computed.";
                    estBox.append(html("div", `${levelPrefix}Anderson–Rubin set unavailable: ${why}`));
                }
                const adjustment = `Adjustment {${(e.adjustment_cols || []).join(", ")}}`;
                const ess = Number.isFinite(e.relative_ess) ? ` · Relative ESS = ${format(e.relative_ess, 3)}` : "";
                estBox.append(html("div", adjustment + ess));
                let reasonText = e.reason || "";
                if (setUnavailable) {
                    if (e.confidence_set_reason && reasonText.includes(e.confidence_set_reason)) {
                        const prefixed = `Anderson–Rubin confidence set unavailable: ${e.confidence_set_reason}`;
                        reasonText = reasonText.replace(prefixed, "").replace(e.confidence_set_reason, "").trim();
                    } else if (!e.confidence_set_reason) {
                        reasonText = "";
                    }
                }
                if (reasonText) estBox.append(html("div", reasonText));
                codeArea.value = e.code || "";
                codeDrawer.hidden = !codeArea.value;
            }
        }
    }

    payloadObs.on(render);
    if (payloadObs.value) render(payloadObs.value);
}
