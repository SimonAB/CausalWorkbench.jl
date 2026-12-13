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
    const notice = element("p", "This view validates and displays records. Estimation is unavailable here.", "cw-subtitle");
    host.append(header, upload, form, feedback, results, notice);

    let columns = [];
    let nodes = [];
    let nextSeq = 0;
    let pending = null;
    let fileRead = 0;
    let reading = false;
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

    function mappingChanged() {
        const hadResult = results.childElementCount > 0;
        const wasValidating = pending?.op === "bind";
        if (wasValidating) pending = null;
        results.replaceChildren();
        showStatus(hadResult || wasValidating ? "Mapping changed. Validate the mapping to view records." : "");
        updateAvailability();
    }

    function request(op, fields = {}, fileError = null) {
        const seq = ++nextSeq;
        pending = { op, seq, fileError };
        results.replaceChildren();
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
        results.replaceChildren();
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

    function showResult({ subjects, times }) {
        const title = "Recording by subject and visit";
        const matrix = tableWithHeader(title, ["Subject", ...times.map(time => `t = ${time}`)]);
        const details = element("div", undefined, "cw-observation-details");
        details.setAttribute("aria-live", "polite");
        let selected = null;
        const hasAuxiliary = visits.some(({ fields }) => fields.auxiliary.value);
        const hasPrediction = visits.some(({ fields }) => fields.prediction.value);

        function showSubject(subject, control) {
            selected?.setAttribute("aria-pressed", "false");
            selected = control;
            control.setAttribute("aria-pressed", "true");
            const headings = [
                "Model time",
                ["Reference result ", maths(["Y", "it", "rec"], "Y sub i t superscript rec")],
                ["Recording indicator ", maths(["R", "it"], "R sub i t")],
            ];
            if (hasAuxiliary) headings.push(["Auxiliary measurement ", maths(["X", "it"], "X sub i t")]);
            if (hasPrediction) headings.push(["Prediction ", maths(["Y", "it"], "Y hat sub i t", true)]);
            const caption = `Measurements for subject ${subject.id}`;
            const tableDetails = tableWithHeader(caption, headings);
            subject.visits.forEach((visit, index) => {
                const row = element("tr");
                const time = element("th", String(times[index]));
                time.scope = "row";
                row.append(time, element("td", visit.record ?? "Missing"), element("td", visit.indicator ?? (visit.status === "missing" ? 0 : 1)));
                if (hasAuxiliary) {
                    const value = visits[index].fields.auxiliary.value ? visit.auxiliary ?? "Missing" : "Unmapped";
                    row.append(element("td", value));
                }
                if (hasPrediction) {
                    const value = visits[index].fields.prediction.value ? visit.prediction ?? "Missing" : "Unmapped";
                    row.append(element("td", value));
                }
                tableDetails.body.append(row);
            });
            details.replaceChildren(scrollable(tableDetails.table, caption));
        }

        for (const subject of subjects) {
            const row = element("tr");
            const id = element("th");
            id.scope = "row";
            const select = button(String(subject.id));
            select.setAttribute("aria-label", `Measurements for subject ${subject.id}`);
            select.setAttribute("aria-pressed", "false");
            select.addEventListener("click", () => showSubject(subject, select));
            id.append(select);
            row.append(id);
            for (const visit of subject.visits) {
                const cell = element("td", stateLabels[visit.status], `cw-observation-${visit.status}`);
                if (visit.returned) cell.append(element("small", "Recording resumed"));
                row.append(cell);
            }
            matrix.body.append(row);
        }
        results.replaceChildren(
            element("p", "Select a subject to see their measurements across visits.", "cw-subtitle"),
            scrollable(matrix.table, title),
            details,
        );
    }

    function render(raw) {
        if (!raw) return;
        const payload = JSON.parse(raw);
        if (payload.seq !== 0 && payload.seq !== pending?.seq) return;
        const graphUpdate = payload.seq === 0;
        if (graphUpdate && pending?.op === "bind") pending = null;
        if (graphUpdate && pending) {
            nodes = payload.nodes;
            updateChoices();
            return;
        }
        const responseTo = pending;
        pending = null;
        columns = payload.columns;
        nodes = payload.nodes;
        updateChoices();
        updateAvailability();
        if (payload.notice) notice.textContent = payload.notice;
        results.replaceChildren();

        if (payload.error || responseTo?.fileError) {
            showStatus(payload.error || responseTo.fileError, true);
        } else if (payload.result) {
            const { subjects, times } = payload.result;
            showStatus(`Validated ${subjects.length} ${subjects.length === 1 ? "subject" : "subjects"} across ${times.length} ${times.length === 1 ? "visit" : "visits"}.`);
            showResult(payload.result);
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
