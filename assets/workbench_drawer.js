// SPDX-License-Identifier: MIT
// Collapsible Temporal Workbench drawer controller + lag/cycle smart triggers.

function mountWorkbenchDrawer(root, initialOpen, feedbackReqObs, drawerToggleObs, commandsObs, responsesObs) {
    if (!root) return;
    const bar = root.querySelector(".cw-drawer-bar");
    const toggle = root.querySelector(".cw-drawer-toggle");
    const statusBadge = root.querySelector(".cw-drawer-status");
    const body = root.querySelector(".cw-drawer-body");
    const nudge = root.querySelector(".cw-nudge");
    const nudgeText = root.querySelector(".cw-nudge-text");
    const nudgeAction = root.querySelector(".cw-nudge-action");
    const nudgeDismiss = root.querySelector(".cw-nudge-dismiss");

    let isOpen = Boolean(initialOpen);
    let hadLaggedEdges = false;
    let lastAttemptedEdge = null;
    let pendingNudge = null;
    let nudgeSeq = 0;
    let toggleSeq = 0;

    function layoutEl() {
        return root.closest(".dag-workbench-layout");
    }

    // Keep the toggle bar and cycle nudge anchored consistently under the static DAG, above "Graph code"
    function anchorUnderStudio() {
        const layout = layoutEl();
        if (!layout) return;
        const studioHost = (typeof layout.querySelector === "function" && layout.querySelector(".dag-studio"))
            || (layout.firstElementChild && layout.firstElementChild !== root ? layout.firstElementChild : null);
        if (!studioHost) return;
        const codeDetails = typeof studioHost.querySelector === "function"
            ? (studioHost.querySelector(":scope > details.dag-studio-code-drawer")
                || studioHost.querySelector(":scope > details"))
            : null;
        if (codeDetails && codeDetails.parentNode === studioHost && typeof studioHost.insertBefore === "function") {
            if (bar) studioHost.insertBefore(bar, codeDetails);
            if (nudge) studioHost.insertBefore(nudge, codeDetails);
        } else if (typeof studioHost.append === "function") {
            if (bar) studioHost.append(bar);
            if (nudge) studioHost.append(nudge);
        }
    }
    anchorUnderStudio();
    if (typeof requestAnimationFrame === "function") {
        requestAnimationFrame(anchorUnderStudio);
    }

    function applyOpenState(open, notifyServer) {
        isOpen = Boolean(open);
        if (toggle) toggle.checked = isOpen;
        if (body) body.hidden = !isOpen;
        root.classList.toggle("cw-drawer-is-collapsed", !isOpen);
        const layout = layoutEl();
        if (layout) layout.classList.toggle("cw-collapsed", !isOpen);
        if (statusBadge) {
            statusBadge.textContent = isOpen ? "On" : "Off";
            statusBadge.classList.toggle("cw-drawer-status-on", isOpen);
        }
        if (pendingNudge && nudgeAction) {
            nudgeAction.textContent = isOpen
                ? `Add ${pendingNudge.src} → ${pendingNudge.dst} (lag ${pendingNudge.lag})`
                : `Add ${pendingNudge.src} → ${pendingNudge.dst} (lag ${pendingNudge.lag}) & open Temporal Unrolling`;
        }
        if (notifyServer && drawerToggleObs) {
            drawerToggleObs.notify(JSON.stringify({ open: isOpen, seq: ++toggleSeq }));
        }
    }

    function hideNudge() {
        pendingNudge = null;
        if (nudge) nudge.hidden = true;
    }

    function showNudge(src, dst, lag, reason) {
        pendingNudge = { src, dst, lag };
        if (nudgeText) nudgeText.textContent = reason;
        if (nudgeAction) {
            nudgeAction.textContent = isOpen
                ? `Add ${src} → ${dst} (lag ${lag})`
                : `Add ${src} → ${dst} (lag ${lag}) & open Temporal Unrolling`;
        }
        if (nudge) nudge.hidden = false;
    }

    if (toggle) {
        toggle.addEventListener("change", () => applyOpenState(toggle.checked, true));
    }

    if (nudgeDismiss) {
        nudgeDismiss.addEventListener("click", hideNudge);
    }

    if (nudgeAction) {
        nudgeAction.addEventListener("click", () => {
            if (!pendingNudge) return;
            const payload = JSON.stringify({
                src: pendingNudge.src,
                dst: pendingNudge.dst,
                lag: pendingNudge.lag,
                seq: ++nudgeSeq,
            });
            hideNudge();
            applyOpenState(true, false);
            feedbackReqObs.notify(payload);
        });
    }

    function handleCommand(raw) {
        if (!raw) return;
        try {
            const msg = JSON.parse(raw);
            if (msg && msg.op === "add_edge" && msg.src && msg.dst) {
                lastAttemptedEdge = {
                    src: String(msg.src),
                    dst: String(msg.dst),
                    type: String(msg.type || "Directed"),
                    lag: typeof msg.lag === "number" ? msg.lag : 0,
                };
            } else if (msg && msg.op !== "preview_edge") {
                lastAttemptedEdge = null;
            }
        } catch (_) {
            // Ignore non-JSON commands
        }
    }

    function handleResponse(raw) {
        if (!raw) return;
        let parsed;
        try {
            parsed = JSON.parse(raw);
        } catch (_) {
            return;
        }

        // Ignore hover preview responses so they don't clear or trigger nudges
        if (parsed && parsed.preview !== undefined && !parsed.snapshot) {
            return;
        }

        // Check for cycle / self-loop / positive-lag rejection in :dag mode
        if (parsed && typeof parsed.error === "string" && lastAttemptedEdge && lastAttemptedEdge.type === "Directed") {
            const err = parsed.error;
            const isCycle = /would introduce a cycle/i.test(err);
            const isSelfLoop = /edge from a node to itself/i.test(err);
            const isLagRejected = /Positive edge lags require/i.test(err);
            if (isCycle || isSelfLoop || isLagRejected) {
                const lag = lastAttemptedEdge.lag >= 1 ? lastAttemptedEdge.lag : 1;
                const reason = isLagRejected
                    ? `Lagged edge (${lastAttemptedEdge.src} → ${lastAttemptedEdge.dst}, lag ${lag}) requires temporal digraph mode.`
                    : isSelfLoop
                        ? `Self-loop (${lastAttemptedEdge.src} → ${lastAttemptedEdge.dst}) requires lag ≥ 1 in temporal digraph mode.`
                        : `Feedback cycle (${lastAttemptedEdge.src} → ${lastAttemptedEdge.dst}) requires lag ≥ 1 in temporal digraph mode.`;
                const attempted = lastAttemptedEdge;
                lastAttemptedEdge = null;
                showNudge(attempted.src, attempted.dst, lag, reason);
                return;
            }
        }

        // Clear any stale nudge / attempted edge once a command succeeds
        if (parsed && !parsed.error) {
            lastAttemptedEdge = null;
            hideNudge();
        }

        // Auto-open the temporal drawer the first time a lagged edge appears
        const edges = parsed && parsed.snapshot && Array.isArray(parsed.snapshot.edges)
            ? parsed.snapshot.edges
            : null;
        if (edges) {
            const hasLagged = edges.some((e) => typeof e.lag === "number" && e.lag >= 1);
            if (hasLagged && !hadLaggedEdges && !isOpen) {
                applyOpenState(true, false);
            }
            hadLaggedEdges = hasLagged;
        }
    }

    // Initialise state from current snapshot before subscribing
    handleResponse(responsesObs.value);
    applyOpenState(isOpen, false);

    commandsObs.on(handleCommand);
    responsesObs.on(handleResponse);
}
