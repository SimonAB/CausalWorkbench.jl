/* SPDX-License-Identifier: MIT */
function mountPreUnrolledPanel(host, horizonObs, payloadObs) {
    const html = (tag, text, cls) => {
        const el = document.createElement(tag);
        if (text !== undefined) el.textContent = text;
        if (cls) el.className = cls;
        return el;
    };

    host.classList.add("cw-panel");

    const header = html("div", undefined, "cw-header");
    const titleEl = html("h3", "Exact pre-unrolled temporal graph");
    const subtitleEl = html("p", "", "cw-subtitle");
    header.append(titleEl, subtitleEl);

    const scrubBar = html("div", undefined, "cw-scrubber-bar");
    const scrubLabel = html("span", "", "cw-scrubber-label");
    const slider = html("input", undefined, "cw-scrubber");
    slider.type = "range";
    slider.min = "0";
    slider.max = String(Math.max(20, Number(horizonObs.value ?? 3)));
    slider.step = "1";
    slider.value = String(horizonObs.value ?? 3);
    slider.setAttribute("aria-label", "Pre-unrolled horizon T");
    const updateScrubLabel = t => { scrubLabel.textContent = "Horizon T = " + t; };
    updateScrubLabel(slider.value);
    slider.addEventListener("input", () => {
        const t = parseInt(slider.value, 10);
        updateScrubLabel(t);
        horizonObs.notify(t);
    });
    scrubBar.append(scrubLabel, slider);

    const preWarnBox = html("div", undefined, "cw-diag cw-diag-warn");
    const errBox = html("div", undefined, "cw-diag cw-diag-warn");

    host.append(header, scrubBar, preWarnBox, errBox);

    function render(raw) {
        if (!raw) return;
        const p = JSON.parse(raw);

        const hasBuilder = Boolean(p.has_horizon_builder);
        scrubBar.hidden = !hasBuilder;
        subtitleEl.textContent = hasBuilder
            ? "Horizon changes invoke horizon_builder(h) to rebuild the exact CausalDynamics.TemporalUnrolling."
            : "Exact pre-unrolled DAG; pre-baseline nodes precede the observed window and are omitted from the graph.";

        if (p.horizon !== undefined && p.horizon !== null) {
            const hNum = Number(p.horizon);
            if (hNum > Number(slider.max)) slider.max = String(hNum);
            slider.value = String(hNum);
            updateScrubLabel(slider.value);
        }

        const pre = Array.isArray(p.unmeasured_prebaseline) ? p.unmeasured_prebaseline : [];
        preWarnBox.replaceChildren();
        if (pre.length > 0) {
            preWarnBox.hidden = false;
            preWarnBox.append(
                html("div", "Unmeasured pre-baseline states", "cw-diag-badge"),
                html("div",
                    "Pre-baseline lagged parent(s) fall before the observed window and are omitted as graph nodes: " +
                    pre.join(", ") +
                    ". Treat them as unmeasured pre-baseline confounders when assessing identification."
                ),
            );
        } else {
            preWarnBox.hidden = true;
        }

        errBox.replaceChildren();
        if (p.error) {
            errBox.hidden = false;
            errBox.append(
                html("div", "Horizon builder error", "cw-diag-badge"),
                html("div", String(p.error)),
            );
        } else {
            errBox.hidden = true;
        }
    }

    payloadObs.on(render);
    if (payloadObs.value) render(payloadObs.value);
}
