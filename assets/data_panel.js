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
        html("h3", "Check the graph and estimate a shift"),
        html("p", "Test the conditional independences implied by the graph. Estimation of a treatment shift requires an identification certificate.", "cw-subtitle"),
    );

    const form = html("div", undefined, "cw-form-grid");
    const fileInput = html("input");
    fileInput.type = "file";
    fileInput.accept = ".csv,text/csv";

    const deltaInput = html("input");
    deltaInput.type = "number";
    deltaInput.step = "0.1";
    deltaInput.value = "0.5";

    const alphaInput = html("input");
    alphaInput.type = "number";
    alphaInput.step = "0.01";
    alphaInput.min = "0.001";
    alphaInput.max = "0.5";
    alphaInput.value = "0.05";

    form.append(
        html("label", "Dataset (CSV)"), fileInput,
        html("label", "LMTP shift δ"), deltaInput,
        html("label", "FDR α"), alphaInput,
    );

    let lastCsv = "";
    const runBtn = html("button", "Run checks and estimation");
    runBtn.type = "button";
    deltaInput.required = alphaInput.required = true;
    const sendReq = () => {
        if (!deltaInput.reportValidity() || !alphaInput.reportValidity()) return;
        reqObs.notify(JSON.stringify({
            csv: lastCsv,
            shift_delta: parseFloat(deltaInput.value || "0.5"),
            alpha: parseFloat(alphaInput.value || "0.05"),
        }));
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
    codeDrawer.append(html("summary", "CausalTargeted Julia code"));
    const codeArea = html("textarea", undefined, "cw-code");
    codeArea.rows = 10;
    codeArea.readOnly = true;
    codeDrawer.append(codeArea);

    falsBox.setAttribute("role","status");
    estBox.setAttribute("role","status");
    codeArea.setAttribute("aria-label","CausalTargeted Julia code");
    host.append(header, form, runBtn, falsBox, estBox, codeDrawer);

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

        if (p.falsification) {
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
                ul.append(html("li", `${tag}: ${t.statement}  (r = ${Number(t.partial_r).toFixed(3)}, q = ${Number(t.q_value).toFixed(3)})`));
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
                estBox.className = e.positivity_warning ? "cw-diag cw-diag-warn" : "cw-diag";
                estBox.append(
                    html("div", `Certified LMTP shift (δ = ${e.shift_delta}) via ${e.strategy}`, "cw-diag-badge"),
                    html("div", `Estimate = ${Number(e.estimate).toFixed(4)}  (SE = ${Number(e.se).toFixed(4)}, 95% CI [${Number(e.ci_low).toFixed(4)}, ${Number(e.ci_high).toFixed(4)}])`),
                    html("div", `Adjustment: {${(e.adjustment_cols || []).join(", ")}}  ·  Relative ESS = ${e.relative_ess !== null ? Number(e.relative_ess).toFixed(3) : "n/a"}`),
                );
                if (e.positivity_warning) estBox.append(html("div", e.reason));
                codeArea.value = e.code || "";
                codeDrawer.hidden = !codeArea.value;
            }
        }
    }

    payloadObs.on(render);
    if (payloadObs.value) render(payloadObs.value);
}
