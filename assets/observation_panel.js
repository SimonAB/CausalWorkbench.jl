/* SPDX-License-Identifier: MIT */
function mountObservationPanel(host, reqObs, payloadObs) {
    function element(tag, text, className) {
        const el = document.createElement(tag);
        if (text !== undefined) el.textContent = text;
        if (className) el.className = className;
        return el;
    }

    function button(label, type = "button") {
        const control = element("button", label);
        control.type = type;
        return control;
    }

    function label(text, control) {
        const wrapper = element("label", undefined, "cw-observation-field");
        wrapper.append(element("span", text), control);
        return wrapper;
    }

    function maths(parts, spoken, hat = false) {
        const ns = "http://www.w3.org/1998/Math/MathML";
        const math = document.createElementNS(ns, "math");
        math.setAttribute("aria-label", spoken);
        const annotation = document.createElementNS(ns, parts.length === 3 ? "msubsup" : "msub");
        parts.forEach((part, index) => {
            const token = document.createElementNS(ns, "mi");
            token.textContent = part;
            if (part === "rec") token.setAttribute("mathvariant", "normal");
            if (hat && index === 0) {
                const mover = document.createElementNS(ns, "mover");
                const accent = document.createElementNS(ns, "mo");
                mover.setAttribute("accent", "true");
                accent.textContent = "^";
                mover.append(token, accent);
                annotation.append(mover);
            } else {
                annotation.append(token);
            }
        });
        math.append(annotation);
        return math;
    }

    host.classList.add("cw-panel", "cw-observation-panel");
    const header = element("div", undefined, "cw-header");
    header.append(
        element("h3", "Observation & Measurement"),
        element("p", "Load wide CSV records with one row per subject. Map scheduled visits in increasing model time.", "cw-subtitle"),
    );
    const notation = element("p", undefined, "cw-subtitle");
    notation.append(
        maths(["Y", "it", "rec"], "Reference result for subject i at visit t"),
        " is the recorded reference result for subject i at visit t. ",
        maths(["R", "it"], "Recording indicator for subject i at visit t"),
        " is 1 when the result is recorded and 0 when it is missing.",
    );
    header.append(notation);

    const upload = element("div", undefined, "cw-observation-actions");
    const fileInput = element("input");
    fileInput.type = "file";
    fileInput.accept = ".csv,text/csv";
    const clear = button("Clear records");
    clear.hidden = true;
    upload.append(label("Wide CSV", fileInput), clear);

    const form = element("form", undefined, "cw-section cw-observation-form");
    form.hidden = true;
    const idSelect = element("select");
    idSelect.required = true;
    const visitFields = element("div", undefined, "cw-observation-visits");
    const controls = element("div", undefined, "cw-observation-actions");
    const add = button("Add visit");
    const bind = button("Validate mapping", "submit");
    controls.append(add, bind);
    form.append(
        element("h4", "Column mapping"),
        label("Subject ID column", idSelect),
        visitFields,
        controls,
    );

    const feedback = element("p", undefined, "cw-diag");
    feedback.setAttribute("role", "status");
    feedback.hidden = true;
    const results = element("div", undefined, "cw-observation-results");
    const notice = element("p", undefined, "cw-subtitle");
    notice.hidden = true;
    host.append(header, upload, form, feedback, results, notice);

    let columns = [];
    let nodes = [];
    let nextSeq = 0;
    let pending = null;
    let fileRead = 0;
    let reading = false;
    let capabilities = {};
    let semanticRevision;
    let recordView = null;
    const visits = [];
    const mappingRows = () => visits.map(({ fields }) => ({
        time: fields.time.valueAsNumber,
        outcome_node: fields.outcome_node.value,
        outcome: fields.outcome.value,
        auxiliary_node: fields.auxiliary_node.value,
        auxiliary: fields.auxiliary.value,
        prediction: fields.prediction.value,
        indicator: fields.indicator.value,
        structural: fields.structural.checked,
    }));

    const selectFields = [
        ["outcome_node", "Outcome graph node", "nodes", true],
        ["outcome", "Recorded outcome column", "columns", true],
        ["auxiliary_node", "Auxiliary graph node", "nodes", false],
        ["auxiliary", "Auxiliary measurement column", "columns", false],
        ["prediction", "Prediction column", "columns", false],
        ["indicator", "Recording indicator column", "columns", false],
    ];

    function options(select, choices, selected = select.value) {
        const placeholder = element("option", select.required ? "Choose…" : "None");
        placeholder.value = "";
        select.replaceChildren(placeholder);
        for (const { value, text } of choices) {
            const option = element("option", text);
            option.value = value;
            select.append(option);
        }
        if (selected && !choices.some(({ value }) => value === selected)) {
            const unavailable = element("option", `${selected} (unavailable)`);
            unavailable.value = selected;
            select.append(unavailable);
        }
        select.value = selected;
    }

    function updateChoices() {
        const columnChoices = columns.map(column => ({ value: column, text: column }));
        const nodeChoices = nodes.map(node => ({
            value: node.id,
            text: node.label === node.id ? node.id : `${node.label} (${node.id})`,
        }));
        const choices = { columns: columnChoices, nodes: nodeChoices };
        options(idSelect, columnChoices);
        for (const { fields } of visits) {
            for (const [key, , source] of selectFields) options(fields[key], choices[source]);
        }
    }

    function numberVisits() {
        visits.forEach((visit, index) => {
            visit.legend.textContent = `Visit ${index + 1}`;
            visit.remove.hidden = visits.length === 1;
            visit.remove.setAttribute("aria-label", `Remove visit ${index + 1}`);
        });
    }

    function addVisit(modelTime) {
        const box = element("fieldset");
        const legend = element("legend");
        const layout = element("div", undefined, "cw-observation-fields");
        const fields = {};
        const time = element("input");
        time.type = "number";
        time.step = "any";
        time.required = true;
        time.value = modelTime;
        fields.time = time;
        layout.append(label("Model time", time));

        for (const [key, caption, , required] of selectFields) {
            const select = element("select");
            select.required = required;
            fields[key] = select;
            layout.append(label(caption, select));
        }

        const structural = element("input");
        structural.type = "checkbox";
        fields.structural = structural;
        const remove = button("Remove visit");
        const visit = { legend, fields, remove };
        box.append(legend, layout, label("Observed by design", structural), remove);
        visitFields.append(box);
        visits.push(visit);
        remove.addEventListener("click", () => {
            const index = visits.indexOf(visit);
            visits.splice(index, 1);
            box.remove();
            numberVisits();
            mappingChanged();
            visits[Math.min(index, visits.length - 1)].fields.time.focus();
        });
        return time;
    }

    function showStatus(message, warning = false) {
        feedback.hidden = !message;
        feedback.textContent = message;
        feedback.classList.toggle("cw-diag-warn", warning);
    }

    function updateAvailability() {
        form.hidden = reading || pending?.op === "load" || pending?.op === "clear" || columns.length === 0;
        clear.hidden = columns.length === 0 && !fileInput.value && !reading;
        bind.disabled = pending?.op === "bind";
    }

    function graphSelection(visits = []) {
        host.dispatchEvent(new CustomEvent("cw-observation-selection", {
            bubbles: true,
            detail: { visits, semantic_revision: semanticRevision },
        }));
    }

    function clearRecords() {
        recordView = null;
        results.replaceChildren();
        graphSelection();
    }

    function mappingChanged() {
        const hadResult = Boolean(recordView);
        const wasValidating = pending?.op === "bind" || pending?.op === "estimate";
        if (wasValidating) pending = null;
        clearRecords();
        showStatus(hadResult || wasValidating ? "Mapping changed. Validate the mapping to view records." : "");
        updateAvailability();
    }

    function request(op, fields = {}, fileError = null) {
        const seq = ++nextSeq;
        pending = { op, seq, fileError };
        if (op === "estimate") {
            reqObs.notify(JSON.stringify({ seq, op, ...fields }));
            return;
        }
        clearRecords();
        const messages = {
            load: "Reading CSV columns…",
            bind: "Validating the observation mapping…",
            clear: "Clearing records…",
        };
        showStatus(messages[op]);
        updateAvailability();
        reqObs.notify(JSON.stringify({ seq, op, ...fields }));
    }

    form.addEventListener("input", mappingChanged);
    form.addEventListener("submit", event => {
        event.preventDefault();
        if (pending?.op === "bind" || form.hidden) return;
        const mappings = mappingRows();
        if (mappings.some(({ time }, index) => index > 0 && time <= mappings[index - 1].time)) {
            showStatus("Enter strictly increasing model times.", true);
            return;
        }
        const incompleteAuxiliary = mappings.find(({ auxiliary_node, auxiliary }) => Boolean(auxiliary_node) !== Boolean(auxiliary));
        if (incompleteAuxiliary) {
            showStatus(`Choose both an auxiliary graph node and a measurement column at t = ${incompleteAuxiliary.time}, or leave both empty.`, true);
            return;
        }
        request("bind", { id: idSelect.value, mappings });
    });

    add.addEventListener("click", () => {
        const previous = visits.at(-1).fields.time.valueAsNumber;
        const time = addVisit(Number.isFinite(previous) ? previous + 1 : "");
        numberVisits();
        updateChoices();
        mappingChanged();
        time.focus();
    });

    fileInput.addEventListener("change", async () => {
        const file = fileInput.files?.[0];
        if (!file) return;
        const read = ++fileRead;
        pending = null;
        reading = true;
        clearRecords();
        showStatus("Opening CSV…");
        updateAvailability();
        let csv;
        try {
            csv = await file.text();
        } catch (err) {
            if (read !== fileRead) return;
            reading = false;
            request("clear", {}, `Could not open the CSV. ${err.message}`);
            return;
        }
        if (read !== fileRead) return;
        reading = false;
        request("load", { csv });
    });

    clear.addEventListener("click", () => {
        ++fileRead;
        reading = false;
        fileInput.value = "";
        request("clear");
        fileInput.focus();
    });

    const stateLabels = {
        observed: "Recorded",
        missing: "Missing reference result",
        structural: "Observed by design",
    };

    function tableWithHeader(caption, headings) {
        const table = element("table");
        const row = element("tr");
        headings.forEach(heading => {
            const cell = element("th");
            cell.scope = "col";
            const content = Array.isArray(heading) ? heading : [heading];
            cell.append(...content);
            row.append(cell);
        });
        const head = element("thead");
        head.append(row);
        const body = element("tbody");
        table.append(element("caption", caption), head, body);
        return { table, body };
    }

    function scrollable(table, caption) {
        const scroller = element("div", undefined, "cw-observation-table");
        scroller.tabIndex = 0;
        scroller.setAttribute("role", "region");
        scroller.setAttribute("aria-label", caption);
        scroller.append(table);
        return scroller;
    }

    function choice(entries, selected) {
        const select = element("select");
        for (const [value, text] of entries) {
            const option = element("option", text);
            option.value = value;
            select.append(option);
        }
        select.value = selected ?? entries[0][0];
        return select;
    }

    function numeric(value, min, max, step = "any") {
        const input = element("input");
        input.type = "number";
        input.value = value;
        input.min = min;
        input.max = max;
        input.step = step;
        input.required = true;
        return input;
    }

    function columnPicker(multiple = false) {
        const select = element("select");
        if (multiple) {
            select.multiple = true;
            select.size = Math.min(columns.length, 4);
        } else {
            select.append(element("option", "Choose…"));
            select.firstChild.value = "";
        }
        columns.forEach(column => {
            const option = element("option", column);
            option.value = column;
            select.append(option);
        });
        return select;
    }

    function shown(field, visible, required = false) {
        field.hidden = !visible;
        for (const control of field.querySelectorAll("input, select")) {
            control.disabled = !visible;
            control.required = visible && required;
        }
    }

    function analysisForm(times, mappings, update, run) {
        const canExperimental = Boolean(capabilities.can_dr);
        const editor = element("form", undefined, "cw-section cw-observation-form");
        const targets = [["visit_mean", "Mean at one visit (prevalence for a binary outcome)"]];
        if (times.length > 1) {
            targets.push(
                ["visit_mean_change", "Change in marginal means"],
                ["transition", "Negative-to-positive transition eligibility"],
                ["acquisition", "Acquisition among initially negative subjects"],
            );
        }
        targets.push(["linear", "Longitudinal linear regression"]);
        if (times.length > 1) targets.push(["pairwise_slope", "Smoothed median regression of within-subject slopes"]);
        const target = choice(targets);
        const timeChoices = times.map(time => [String(time), `t = ${time}`]);
        const from = choice(timeChoices);
        const to = choice(timeChoices, String(times.at(-1)));
        const fromField = label("From visit", from);
        const toField = label("Target visit", to);
        const targetFields = element("div", undefined, "cw-observation-fields");
        targetFields.append(label("Descriptive target", target), fromField, toField);

        const source = choice([["known", "Known probabilities from columns"], ["logistic", "Fitted logistic recording model"]]);
        const level = numeric(0.95, 0.001, 0.999);
        const correction = choice([
            ["none", "None"],
            ["df", "Degrees of freedom"],
            ["md", "Mancl–DeRouen (linear estimating equations)"],
        ]);
        const provenance = choice([["external", "Externally trained"], ["synthetic", "Simulated"]]);
        const bandwidth = numeric(0.75, 0.000001, "");
        const bandwidthField = label("Slope bandwidth", bandwidth);
        const covariates = columnPicker(true);
        const covariateField = label("Subject-level slope covariates", covariates);
        const probabilityNote = element("p", undefined, "cw-subtitle");
        const options = element("div", undefined, "cw-observation-fields");
        options.append(
            label("Recording probabilities", source),
            label("Confidence level", level),
            label("Uncertainty correction", correction),
            label("Prediction provenance", provenance),
            bandwidthField, covariateField,
        );

        const dr = element("input");
        dr.type = "checkbox";
        const experiment = element("div", undefined, "cw-observation-experiment");
        const drNotes = element("p", undefined, "cw-subtitle");
        drNotes.append(
            "Use external conditional means defined on the same pre-recording information as both the true and working recording models. With misspecified recording probabilities, the conditional means must be correct and masked prediction scores must be conditionally centred. ",
            referenceLink("Theorem 2 and Supplement S3.9", "https://arxiv.org/html/2612.15781v1"),
        );
        experiment.append(label("Enable experimental DR-VA-PPI", dr), drNotes);

        const perVisit = element("div", undefined, "cw-observation-visits");
        const visitModels = times.map((time, index) => {
            const box = element("fieldset");
            const fields = element("div", undefined, "cw-observation-fields");
            const probability = columnPicker();
            const history = columnPicker(true);
            const design = columnPicker(true);
            const conditionalMean = columnPicker();
            const probabilityField = label("Known probability column", probability);
            const historyField = label("Pre-recording history columns", history);
            const designField = label("Linear model covariates", design);
            const conditionalField = label("External conditional mean column", conditionalMean);
            fields.append(probabilityField, historyField, designField, conditionalField);
            box.append(element("legend", `t = ${time}${mappings[index].structural ? " · observed by design" : ""}`), fields);
            perVisit.append(box);
            return { box, probability, probabilityField, history, historyField, design, designField, conditionalMean, conditionalField };
        });
        const model = element("div");
        model.append(options, probabilityNote, experiment, perVisit);
        const note = element("p", undefined, "cw-subtitle");
        const equationButton = button("Compare estimates", "submit");
        editor.append(element("h4", "Estimation and eligibility"), targetFields, note, model, equationButton);

        const chosenColumns = select => Array.from(select.selectedOptions, option => option.value);
        function configuration() {
            return {
                target: target.value,
                from: Number(from.value),
                to: Number(to.value),
                level: level.valueAsNumber,
                correction: correction.value,
                probability_source: source.value,
                probabilities: visitModels.map(visit => visit.probability.disabled ? "" : visit.probability.value),
                histories: visitModels.map(visit => visit.history.disabled ? [] : chosenColumns(visit.history)),
                designs: visitModels.map(visit => visit.design.disabled ? [] : chosenColumns(visit.design)),
                covariates: covariates.disabled ? [] : chosenColumns(covariates),
                conditional_means: visitModels.map(visit => visit.conditionalMean.disabled ? "" : visit.conditionalMean.value),
                provenance: provenance.value,
                bandwidth: bandwidth.valueAsNumber,
                dr: dr.checked && !dr.disabled,
            };
        }

        function refreshForm() {
            const pair = target.value === "transition" || target.value === "acquisition";
            const change = target.value === "visit_mean_change";
            const slope = target.value === "pairwise_slope";
            const linear = target.value === "linear";
            const known = source.value === "known";
            const canDR = canExperimental && linear && provenance.value === "external";
            shown(fromField, pair || change);
            shown(toField, pair || change || target.value === "visit_mean");
            from.setCustomValidity((pair || change) && Number(from.value) >= Number(to.value)
                ? "Choose a starting visit before the target visit." : "");
            shown(bandwidthField, slope);
            shown(covariateField, slope);
            correction.querySelector('option[value="md"]').disabled = slope;
            if (slope && correction.value === "md") correction.value = "none";
            shown(experiment, canDR);
            drNotes.hidden = !dr.checked;
            probabilityNote.textContent = known
                ? "Supply the probability of recording at each visit along each subject’s realised history."
                : "Choose numeric columns available before recording. Leaving a visit’s history empty fits an intercept-only model.";
            visitModels.forEach((visit, index) => {
                const optional = !mappings[index].structural;
                const useDR = canDR && dr.checked && optional;
                shown(visit.probabilityField, !pair && optional && known, true);
                shown(visit.historyField, !pair && optional && !known);
                shown(visit.designField, linear);
                shown(visit.conditionalField, useDR, true);
                visit.box.hidden = pair || (!optional && !linear);
            });
            model.hidden = pair;
            note.textContent = pair
                ? "Inspect which subjects can contribute an observed pair."
                : change ? "Each marginal mean can use subjects with a result at that visit. The interval uses their joint covariance."
                : linear ? "Selected covariates enter in CSV order. Columns in the same position in each visit’s selection share a coefficient." : "";
            note.hidden = !note.textContent;
            equationButton.textContent = pair ? "Check pair eligibility" : "Compare estimates";
        }

        // A committed selection can arrive as change alone. Standard controls
        // usually send both events, so invalidate a fit only once per edit.
        let lastConfiguration;
        function reviseAnalysis() {
            refreshForm();
            const next = configuration();
            const signature = JSON.stringify(next);
            if (signature === lastConfiguration) return;
            lastConfiguration = signature;
            update(next);
        }
        editor.addEventListener("input", reviseAnalysis);
        editor.addEventListener("change", reviseAnalysis);
        editor.addEventListener("submit", event => {
            event.preventDefault();
            run(configuration());
        });
        refreshForm();
        return { editor, configuration, equationButton };
    }

    function referenceLink(text, href) {
        const link = element("a", text);
        link.href = href;
        link.target = "_blank";
        link.rel = "noopener noreferrer";
        return link;
    }

    const numberFormatter = new Intl.NumberFormat("en-GB", { maximumSignificantDigits: 5 });
    const format = value => Number.isFinite(value) ? numberFormatter.format(value) : "—";
    const visitSetLabel = group => group.map(time => `t = ${time}`).join(", ");

    function appendCells(body, values) {
        const row = element("tr");
        const heading = element("th", values[0]);
        heading.scope = "row";
        row.append(heading, ...values.slice(1).map(value => element("td", value)));
        body.append(row);
    }

    function renderComparison(analysis, config, destination, inspector, inspect) {
        destination.replaceChildren();
        if (analysis.error) destination.append(element("p", analysis.error, "cw-diag cw-diag-warn"));
        if (analysis.pair) {
            destination.append(element("p", "Pair eligibility is shown beside each subject’s target visit. Select a subject to inspect their records.", "cw-subtitle"));
        }
        const methods = analysis.methods ?? [];
        const inspected = [];
        if (methods.length) {
            const title = `Descriptive estimates and ${format(100 * config.level)}% intervals`;
            const benchmarkTitle = "Benchmarks of the supplied records";
            const comparison = tableWithHeader(title, [
                "Method and parameter", "Estimate", "SE", "Lower bound", "Upper bound", "Contributors", "Maximum weight",
                "Effective sample size", "Contrast rank", "Redundant columns",
            ]);
            const benchmark = tableWithHeader(benchmarkTitle, ["Method and parameter", "Estimate", "Contributors"]);
            for (const method of methods) {
                if (method.status !== "ok") {
                    const failure = element("div", undefined, "cw-diag cw-diag-warn");
                    failure.append(element("strong", `${method.label} unavailable`), element("div", method.error));
                    if (method.remedy) failure.append(element("div", method.remedy));
                    destination.append(failure);
                    continue;
                }
                for (const estimate of method.estimates) {
                    const title = `${method.label} · ${estimate.label}`;
                    if (method.method === "complete_case" || method.method === "naive_substitution") {
                        appendCells(benchmark.body, [title, format(estimate.estimate), format(estimate.n)]);
                        continue;
                    }
                    appendCells(comparison.body, [
                        title, format(estimate.estimate), format(estimate.se), format(estimate.lower),
                        format(estimate.upper), format(estimate.n), format(estimate.max_weight), format(estimate.ess),
                        format(estimate.rank), estimate.redundant?.length ? estimate.redundant.join(", ") : "—",
                    ]);
                    if (Array.isArray(estimate.influence)) inspected.push({ title, estimate });
                }
            }
            if (comparison.body.children.length) destination.prepend(scrollable(comparison.table, title));
            if (benchmark.body.children.length) destination.append(scrollable(benchmark.table, benchmarkTitle));
            if (inspected.length) {
                const picker = choice(inspected.map(({ title }, index) => [String(index), title]));
                const choose = () => inspect(inspected[Number(picker.value)]);
                picker.addEventListener("change", choose);
                inspector.append(label("Estimate to inspect", picker));
                choose();
            }
            destination.append(element("p", "WOV weights observed contributions. VA-PPI-F uses the filtered reference group and VA-PPI-M uses the matching missing pattern. For one visit, F uses predictions from all subjects as its reference and M uses the weighted group missing the result.", "cw-subtitle"));
        }

        if (analysis.support?.length) {
            const title = "Observed contribution support by visit set";
            const support = tableWithHeader(title, ["Visit set", "Contributors", "Maximum weight", "Effective sample size"]);
            analysis.support.forEach((entry, index) => appendCells(support.body, [
                visitSetLabel(analysis.groups[index]), format(entry.n), format(entry.max_weight), format(entry.ess),
            ]));
            destination.append(scrollable(support.table, title));
        }

        const referenceRows = methods.flatMap(method => (method.reference_support ?? []).map(entry => [
            method.label, String(entry.mask), visitSetLabel(analysis.groups[entry.group - 1]),
            format(entry.n), format(entry.max_weight), format(entry.ess),
        ]));
        if (referenceRows.length) {
            const title = "Reference support by method and mask";
            const details = element("details", undefined, "cw-section");
            const support = tableWithHeader(title, [
                "Method", "Mask", "Visit set", "Contributors", "Maximum weight", "Effective sample size",
            ]);
            referenceRows.forEach(row => appendCells(support.body, row));
            details.append(element("summary", title), scrollable(support.table, title));
            destination.append(details);
        }

        if (analysis.diagnostics) {
            const diagnostics = element("div", undefined, "cw-section cw-observation-diagnostics");
            for (const [key, title] of [
                ["assumptions", "Declared assumptions"], ["checks", "Checks on these records"], ["unresolved", "Unresolved questions"],
            ]) {
                const list = element("ul");
                for (const item of analysis.diagnostics[key] ?? []) list.append(element("li", item));
                if (key === "unresolved") {
                    const item = element("li");
                    item.append(referenceLink("Finite-sample validation and limitations", "https://github.com/SimonAB/causal-dynamics-book/blob/main/scripts/stress_harness/PPI_VALIDATION.md"));
                    list.append(item);
                }
                if (list.children.length) diagnostics.append(element("h4", title), list);
            }
            destination.append(diagnostics);
        }

        for (const method of methods) {
            if (method.covariance?.length > 1) {
                const details = element("details", undefined, "cw-section");
                const title = `${method.label} joint covariance`;
                const labels = method.covariance_labels ?? method.estimates.map(estimate => estimate.label);
                const matrix = tableWithHeader(title, ["Parameter", ...labels]);
                method.covariance.forEach((row, index) => appendCells(matrix.body, [labels[index], ...row.map(format)]));
                details.append(element("summary", title), scrollable(matrix.table, title));
                destination.append(details);
            }
            if (!method.code) continue;
            const details = element("details", undefined, "cw-section");
            const title = `Julia code for ${method.label}`;
            const code = element("textarea", undefined, "cw-code");
            code.value = method.code;
            code.rows = 7;
            code.readOnly = true;
            details.append(element("summary", title), label("Reproduce this estimate", code));
            destination.append(details);
        }
    }

    function showResult({ subjects, times }) {
        const title = "Recording by subject and visit";
        const matrix = tableWithHeader(title, ["Subject", ...times.map(time => `t = ${time}`)]);
        const details = element("div", undefined, "cw-observation-details");
        details.setAttribute("aria-live", "polite");
        const comparison = element("div", undefined, "cw-observation-comparison");
        const inspector = element("div", undefined, "cw-observation-fields cw-observation-inspector");
        inspector.hidden = true;
        const analysisStatus = element("p", undefined, "cw-subtitle");
        analysisStatus.setAttribute("role", "status");
        analysisStatus.hidden = true;
        const mappings = mappingRows();
        const hasAuxiliary = mappings.some(visit => visit.auxiliary);
        const hasPrediction = mappings.some(visit => visit.prediction);
        const hasAnalysis = Boolean(capabilities.can_estimate);
        let current = null;
        let methodEstimate = null;
        let selected = -1;
        let patternIndex = 0;
        let config;

        function eligibilityFor(subjectIndex) {
            return current?.patterns?.[patternIndex]?.eligibility?.[subjectIndex] ?? current?.eligibility?.[subjectIndex];
        }

        function targetTimes() {
            if (!config) return [];
            switch (config.target) {
                case "visit_mean": return [config.to];
                case "visit_mean_change":
                case "transition":
                case "acquisition": return config.from < config.to ? [config.from, config.to] : [];
                default: return times;
            }
        }

        function showGraph(active) {
            const subject = subjects[selected];
            const eligibility = eligibilityFor(selected);
            let pairReady = null;
            if (current?.pair && subject) {
                const from = subject.visits[times.indexOf(config.from)];
                const to = subject.visits[times.indexOf(config.to)];
                pairReady = from.status !== "missing" && to.status !== "missing" &&
                    (config.target !== "acquisition" || from.record === 0 || from.record === false);
            }
            graphSelection(mappings.map((mapping, index) => {
                const selectedVisit = active.includes(mapping.time);
                const groupEligibility = current?.groups?.flatMap((group, j) =>
                    group.includes(mapping.time) && eligibility?.[j] ? [eligibility[j].observed] : []);
                const eligible = pairReady ?? (groupEligibility?.length ? groupEligibility.some(Boolean) : null);
                return {
                    time: mapping.time,
                    outcome_node: mapping.outcome_node,
                    auxiliary_node: mapping.auxiliary_node,
                    status: subject?.visits[index].status ?? (mapping.structural ? "structural" : null),
                    returned: subject?.visits[index].returned ?? false,
                    selected: selectedVisit,
                    eligible: selectedVisit ? eligible : null,
                };
            }));
        }

        function showSubject() {
            if (selected === -1) return;
            const subject = subjects[selected];
            const headings = [
                "Model time",
                ["Reference result ", maths(["Y", "it", "rec"], "Y sub i t superscript rec")],
                ["Recording indicator ", maths(["R", "it"], "R sub i t")],
            ];
            if (hasAuxiliary) headings.push(["Auxiliary measurement ", maths(["X", "it"], "X sub i t")]);
            if (hasPrediction) headings.push(["Prediction ", maths(["Y", "it"], "Y hat sub i t", true)]);
            const probabilities = current?.probabilities?.[selected];
            if (probabilities) {
                const known = (current.probability_source ?? config.probability_source) === "known";
                headings.push(known
                    ? ["Known recording probability ", maths(["p", "it"], "p sub i t")]
                    : ["Fitted recording probability ", maths(["p", "it"], "p hat sub i t", true)]);
            }
            const caption = `Measurements for subject ${subject.id}`;
            const tableDetails = tableWithHeader(caption, headings);
            subject.visits.forEach((visit, index) => {
                const values = [String(times[index]), visit.record ?? "Missing", visit.indicator ?? (visit.status === "missing" ? 0 : 1)];
                if (hasAuxiliary) values.push(mappings[index].auxiliary ? visit.auxiliary ?? "Missing" : "Unmapped");
                if (hasPrediction) values.push(mappings[index].prediction ? visit.prediction ?? "Missing" : "Unmapped");
                if (probabilities) values.push(format(probabilities[index]));
                appendCells(tableDetails.body, values);
            });
            details.replaceChildren(scrollable(tableDetails.table, caption));
            if (current?.pair) details.append(element("p", current.pair[selected], "cw-diag"));
            if (methodEstimate) {
                const value = methodEstimate.estimate.influence[selected];
                details.append(element("p", `Influence on ${methodEstimate.title} = ${format(value)}`, "cw-diag"));
            }
            const eligibility = eligibilityFor(selected);
            if (eligibility?.length && !current?.pair) {
                const title = "Eligibility for this subject";
                const table = tableWithHeader(title, ["Visit set", "Observed contribution", "Filtered reference (F)", "Exact missing reference (M)"]);
                const eligibilityLabel = value => value == null ? "—" : value ? "Eligible" : "Ineligible";
                for (const [index, entry] of eligibility.entries()) {
                    const mask = current.patterns?.[patternIndex]?.mask?.[index];
                    const augmented = mask?.some(retained => !retained);
                    appendCells(table.body, [
                        visitSetLabel(current.groups[index]), eligibilityLabel(entry.observed),
                        eligibilityLabel(augmented ? entry.filtered : null),
                        eligibilityLabel(augmented ? entry.missing_exact : null),
                    ]);
                }
                details.append(scrollable(table.table, title));
            }
        }

        const subjectRows = subjects.map((subject, index) => {
            const row = element("tr");
            const heading = element("th");
            heading.scope = "row";
            const control = button(String(subject.id));
            control.setAttribute("aria-label", `Measurements for subject ${subject.id}`);
            control.setAttribute("aria-pressed", "false");
            control.addEventListener("click", () => {
                subjectRows[selected]?.control.setAttribute("aria-pressed", "false");
                selected = index;
                control.setAttribute("aria-pressed", "true");
                showSubject();
                showGraph(targetTimes());
            });
            heading.append(control);
            row.append(heading);
            const cells = subject.visits.map(visit => {
                const cell = element("td", stateLabels[visit.status], `cw-observation-${visit.status}`);
                if (visit.returned) cell.append(element("small", "Recording resumed"));
                const tag = element("small", undefined, "cw-observation-eligibility");
                tag.hidden = true;
                cell.append(tag);
                row.append(cell);
                return { cell, tag };
            });
            matrix.body.append(row);
            return { control, cells };
        });

        function showTarget() {
            const active = targetTimes();
            const headings = matrix.table.tHead.rows[0].cells;
            times.forEach((time, index) => {
                const highlighted = active.includes(time);
                headings[index + 1].classList.toggle("cw-observation-target", highlighted);
                headings[index + 1].textContent = `t = ${time}${highlighted ? " · target" : ""}`;
            });
            subjectRows.forEach(({ cells }, subjectIndex) => {
                const eligibility = eligibilityFor(subjectIndex);
                cells.forEach(({ cell, tag }, index) => {
                    const time = times[index];
                    const highlighted = active.includes(time);
                    cell.classList.toggle("cw-observation-target", highlighted);
                    let text = "";
                    if (highlighted && current?.pair && time === config.to) {
                        text = current.pair[subjectIndex];
                    } else if (highlighted && eligibility?.length) {
                        const eligible = current.groups.some((group, j) => group.includes(time) && eligibility[j]?.observed);
                        text = config.target === "pairwise_slope"
                            ? eligible ? "Eligible in a pair" : "No eligible observed pair"
                            : eligible ? "Observed contribution" : "No observed contribution";
                    }
                    tag.textContent = text;
                    tag.hidden = !tag.textContent;
                });
            });
            showSubject();
            showGraph(active);
        }

        const analysisControls = hasAnalysis ? analysisForm(times, mappings, next => {
            if (pending?.op === "estimate") pending = null;
            config = next;
            receive(null);
        }, next => {
            config = next;
            receive(null);
            analysisStatus.hidden = false;
            analysisStatus.textContent = "Checking the selected target…";
            analysisControls.equationButton.disabled = true;
            request("estimate", { id: idSelect.value, mappings, analysis: config });
        }) : null;
        config = analysisControls?.configuration();

        function receive(analysis) {
            current = analysis;
            methodEstimate = null;
            patternIndex = 0;
            if (analysisControls) analysisControls.equationButton.disabled = false;
            analysisStatus.textContent = analysis?.error ? "Analysis unavailable. The validated records are still displayed." : analysis ? "Analysis updated." : "";
            analysisStatus.hidden = !analysisStatus.textContent;
            comparison.replaceChildren();
            inspector.replaceChildren();
            if (analysis) {
                renderComparison(analysis, config, comparison, inspector, selectedEstimate => {
                    methodEstimate = selectedEstimate;
                    showSubject();
                });
                if (analysis.patterns?.length > 1) {
                    const picker = choice(analysis.patterns.map(({ mask }, index) => {
                        const descriptions = mask.map((rule, group) => {
                            const omitted = analysis.groups[group].filter((_, j) => !rule[j]);
                            return omitted.length ? `omit ${visitSetLabel(omitted)}` : "retain all";
                        });
                        return [String(index), `${index + 1} · ${descriptions.join(" / ")}`];
                    }));
                    picker.addEventListener("change", () => {
                        patternIndex = Number(picker.value);
                        showTarget();
                    });
                    inspector.append(label("Prediction mask to inspect", picker));
                }
            }
            inspector.hidden = inspector.childElementCount === 0;
            showTarget();
        }

        results.replaceChildren(
            ...(analysisControls ? [analysisControls.editor, analysisStatus] : []),
            element("p", "Select a subject to see their measurements across visits.", "cw-subtitle"),
            scrollable(matrix.table, title),
            inspector,
            details,
            comparison,
        );
        if (analysisControls) showTarget();
        return { receive };
    }

    function render(raw) {
        if (!raw) return;
        const payload = JSON.parse(raw);
        if (payload.seq !== 0 && payload.seq !== pending?.seq) return;
        const graphUpdate = payload.seq === 0;
        semanticRevision = payload.semantic_revision ?? semanticRevision;
        if (graphUpdate && (pending?.op === "bind" || pending?.op === "estimate")) pending = null;
        if (graphUpdate && pending) {
            nodes = payload.nodes;
            updateChoices();
            return;
        }
        const responseTo = pending;
        pending = null;
        columns = payload.columns;
        nodes = payload.nodes;
        capabilities = { can_estimate: payload.can_estimate, can_dr: payload.can_dr };
        updateChoices();
        updateAvailability();
        notice.textContent = payload.notice ?? "";
        notice.hidden = !payload.notice;
        if (responseTo?.op === "estimate" && recordView) {
            recordView.receive(payload.analysis ?? { error: payload.error ?? "Analysis unavailable." });
            return;
        }
        clearRecords();

        if (payload.error || responseTo?.fileError) {
            showStatus(payload.error || responseTo.fileError, true);
        } else if (payload.result) {
            const { subjects, times } = payload.result;
            showStatus(`Validated ${subjects.length} ${subjects.length === 1 ? "subject" : "subjects"} across ${times.length} ${times.length === 1 ? "visit" : "visits"}.`);
            recordView = showResult(payload.result);
        } else if (columns.length > 0 && !reading) {
            showStatus(responseTo?.op === "load" ? "Choose the subject ID and map each visit." : "Validate the mapping against the current graph.");
        } else if (!reading) {
            showStatus("");
        }
    }

    addVisit(0);
    numberVisits();
    payloadObs.on(render);
    render(payloadObs.value);
}
