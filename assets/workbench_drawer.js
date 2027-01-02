// SPDX-License-Identifier: MIT
// Collapsible Temporal Workbench drawer controller + lag/cycle smart triggers.

function mountWorkbenchDrawer(root, initialOpen, feedbackReqObs, drawerToggleObs, commandsObs, responsesObs, templateObs = null) {
    if (!root) return;
    const bar = root.querySelector(".cw-drawer-bar");
    const templateSelect = bar ? bar.querySelector(".cw-template-select") : null;
    const toggle = root.querySelector(".cw-drawer-toggle");
    const togglePill = root.querySelector(".cw-toggle-pill");
    const statusBadge = root.querySelector(".cw-drawer-status");
    const shareWrap = root.querySelector(".cw-share-wrap");
    const shareBtn = root.querySelector(".cw-share-btn");
    const sharePopover = root.querySelector(".cw-share-popover");
    const shareUrlInput = root.querySelector(".cw-share-url-input");
    const shareCopyBtn = root.querySelector(".cw-share-copy");
    const shareNativeBtn = root.querySelector(".cw-share-native");
    const shareQr = root.querySelector(".cw-share-qr");
    const shareQrActions = root.querySelector(".cw-share-qr-actions");
    const shareSavePngBtn = root.querySelector(".cw-share-save-png");
    const shareSaveSvgBtn = root.querySelector(".cw-share-save-svg");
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
    let templateSeq = 0;

    function layoutEl() {
        return root.closest(".dag-workbench-layout");
    }

    const layout = layoutEl();
    const uid = "cw-" + Math.random().toString(36).slice(2);
    const tools = [
        ["paths", "Paths", "Dynamic models and path proofs", "M3 16C8 16 7 5 12 5S16 16 21 16M3 8C9 8 12 19 21 5"],
        ["time", "Time", "Unroll the graph over time", "M3 12h18m-17-4v8m8-11v14m8-11v8"],
        ["simulate", "Simulate", "Compare interventions with a shared baseline", "M3 18h18M3 14l5-6 5 4 7-9M3 5l6 8 5 2 6-4"],
        ["data", "Data", "Check the graph and estimate effects", "M3 4h18v16H3zM3 9h18M3 14h18M10 9v11"],
        ["records", "Records", "Map visits, measurements and missing records", "M5 5h14v16H5zM9 3h6v4H9zM9 12h6m-6 4h4"],
    ];
    const tabs = document.createElement("div");
    tabs.className = "cw-tabs";
    tabs.setAttribute("role","tablist");
    tabs.setAttribute("aria-label","Analysis tools");
    body.prepend(tabs);
    body.id = uid;
    toggle.setAttribute("aria-controls",uid);
    const buttons = new Map();
    function selectTool(name, focus=false) {
        for(const [id, {tab,pane}] of buttons) {
            const selected = name === id;
            tab.setAttribute("aria-selected",String(selected));
            tab.tabIndex = selected ? 0 : -1;
            pane.hidden = !selected;
            if (selected && focus) tab.focus();
        }
    }
    for(const [id,title,description,d] of tools) {
        const pane = body.querySelector(".cw-tool-"+id);
        if(!pane) continue;
        const tab = document.createElement("button");
        tab.type="button";
        tab.title=description;
        tab.id=uid+"-tab-"+id;
        pane.id=uid+"-"+id;
        tab.setAttribute("role","tab");
        tab.setAttribute("aria-controls",pane.id);
        pane.setAttribute("role","tabpanel");
        pane.setAttribute("aria-labelledby",tab.id);
        pane.tabIndex=0;
        const ns="http://www.w3.org/2000/svg";
        const icon=document.createElementNS(ns,"svg"), path=document.createElementNS(ns,"path");
        icon.setAttribute("viewBox","0 0 24 24");
        icon.setAttribute("aria-hidden","true");
        path.setAttribute("d",d);
        icon.append(path);
        tab.append(icon,title);
        tab.onclick=()=>selectTool(id);
        tab.onkeydown=e=>{
            const ids=[...buttons.keys()], i=ids.indexOf(id);
            const to={ArrowRight:(i+1)%ids.length,ArrowLeft:(i+ids.length-1)%ids.length,Home:0,End:ids.length-1}[e.key];
            if(to===undefined) return;
            e.preventDefault();
            selectTool(ids[to],true);
        };
        tabs.append(tab);
        buttons.set(id,{tab,pane});
    }
    body.id=uid+"-body";
    toggle?.setAttribute("aria-controls",body.id);
    selectTool(buttons.has("paths")?"paths":root.classList.contains("cw-has-data")?"data":"time");

    let jumpBtn = null;
    if(layout) {
        layout.classList.add("cw-workspace");
        const title=document.createElement("strong");
        title.className="cw-title";
        title.textContent="Causal Workbench";
        const theme=document.createElement("select");
        theme.className="cw-theme-select";
        theme.setAttribute("aria-label","Colour theme");
        const placeholder=new Option("Theme","",true,true);
        placeholder.disabled=true;
        placeholder.hidden=true;
        theme.add(placeholder);
        for(const name of ["System","Light","Dark"]) theme.add(new Option(name,name.toLowerCase()));
        theme.onchange=()=>{ if(theme.value) layout.dataset.theme=theme.value; };
        const jump=document.createElement("button");
        jump.type="button";
        jump.className="cw-jump";
        jump.textContent="Go to tools ↓";
        jump.hidden=!isOpen;
        jump.onclick=()=>{
            applyOpenState(true,true);
            tabs.querySelector('[aria-selected="true"]').focus();
            tabs.scrollIntoView({block:"start"});
        };
        jumpBtn=jump;
        bar.prepend(title);
        const controls=bar.querySelector(".cw-drawer-controls") || bar;
        const shareWrapEl=controls.querySelector(".cw-share-wrap");
        if(shareWrapEl) {
            controls.insertBefore(jump,shareWrapEl);
        } else {
            controls.append(jump);
        }
        controls.append(theme);
        layout.prepend(bar,nudge);
    }
    // Bind the existing grid labels even when a panel is mounted after the drawer.
    let fieldIndex=0;
    function bindLabels() {
        for(const label of body.querySelectorAll(".cw-form-grid > label:not([for])")) {
            const next=label.nextElementSibling;
            const input=next?.matches("select,input,textarea")?next:next?.querySelector("input,select,textarea");
            if(!input) continue;
            if(!input.id) input.id=uid+"-field-"+(++fieldIndex);
            label.htmlFor=input.id;
        }
    }
    bindLabels();
    new MutationObserver(changes=>{
        if(changes.some(change=>[...change.addedNodes].some(n=>n.nodeType===1 &&
            (n.matches("label,.cw-form-grid") || n.querySelector("label"))))) bindLabels();
    }).observe(body,{childList:true,subtree:true});

    function applyOpenState(open, notifyServer) {
        isOpen = Boolean(open);
        if (toggle) toggle.checked = isOpen;
        if (togglePill) togglePill.classList.toggle("cw-toggle-pill-active", isOpen);
        if (jumpBtn) jumpBtn.hidden = !isOpen;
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

    if (templateSelect) {
        templateSelect.addEventListener("change", () => {
            const kind = templateSelect.value;
            if (kind && templateObs) {
                templateObs.notify(JSON.stringify({ template: kind, seq: ++templateSeq }));
            }
            templateSelect.value = "";
        });
    }

    if (shareBtn) {
        const copyTarget = shareCopyBtn || shareBtn;
        const defaultCopyLabel = copyTarget.textContent || (shareCopyBtn ? "Copy link" : "Share link");
        let resetTimer = null;

        function resolveShareUrl() {
            const fromBtn = shareBtn.dataset && shareBtn.dataset.shareUrl ? shareBtn.dataset.shareUrl.trim() : "";
            const fromWrap = shareWrap && shareWrap.dataset && shareWrap.dataset.shareUrl ? shareWrap.dataset.shareUrl.trim() : "";
            return fromBtn || fromWrap || window.location.href;
        }

        if (shareUrlInput) {
            shareUrlInput.value = resolveShareUrl();
            shareUrlInput.addEventListener("focus", () => shareUrlInput.select());
            shareUrlInput.addEventListener("click", () => shareUrlInput.select());
        }

        if (shareQr && !shareQr.querySelector("svg") && shareQr.dataset.qrSvg) {
            try {
                const doc = new DOMParser().parseFromString(shareQr.dataset.qrSvg, "image/svg+xml");
                const parsedSvg = doc && doc.documentElement;
                if (parsedSvg && parsedSvg.nodeName.toLowerCase() === "svg" && !doc.querySelector("parsererror")) {
                    shareQr.replaceChildren(document.importNode(parsedSvg, true));
                } else {
                    shareQr.innerHTML = shareQr.dataset.qrSvg;
                }
            } catch (_) {
                shareQr.innerHTML = shareQr.dataset.qrSvg;
            }
        }
        const hasQrSvg = Boolean(shareQr && shareQr.querySelector("svg"));
        if (shareQr) shareQr.hidden = !hasQrSvg;
        if (shareQrActions) shareQrActions.hidden = !hasQrSvg;

        function setSharePopoverOpen(open) {
            if (!sharePopover) return;
            const next = Boolean(open);
            if (next && shareUrlInput) {
                shareUrlInput.value = resolveShareUrl();
            }
            sharePopover.hidden = !next;
            shareBtn.setAttribute("aria-expanded", String(next));
        }

        function showCopiedFeedback() {
            if (resetTimer !== null) {
                clearTimeout(resetTimer);
            }
            copyTarget.textContent = "Copied!";
            copyTarget.classList.add("cw-share-copied");
            copyTarget.setAttribute("data-copied", "true");
            resetTimer = setTimeout(() => {
                copyTarget.textContent = defaultCopyLabel;
                copyTarget.classList.remove("cw-share-copied");
                copyTarget.removeAttribute("data-copied");
                resetTimer = null;
            }, 2000);
        }

        function fallbackCopyText(text) {
            if (!document.body) return false;
            const ta = document.createElement("textarea");
            ta.value = text;
            ta.setAttribute("readonly", "");
            ta.style.position = "fixed";
            ta.style.top = "-9999px";
            ta.style.left = "-9999px";
            ta.style.opacity = "0";
            document.body.appendChild(ta);
            ta.focus();
            ta.select();
            if (typeof ta.setSelectionRange === "function") {
                ta.setSelectionRange(0, text.length);
            }
            let ok = false;
            try {
                ok = document.execCommand("copy");
            } catch (_) {
                ok = false;
            }
            document.body.removeChild(ta);
            if (typeof copyTarget.focus === "function") {
                copyTarget.focus({ preventScroll: true });
            }
            return ok;
        }

        async function copyUrlToClipboard(url) {
            if (navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
                try {
                    await navigator.clipboard.writeText(url);
                    showCopiedFeedback();
                    return;
                } catch (_) {
                    // Fall back to hidden-textarea copy for non-HTTPS/restricted contexts
                }
            }
            if (fallbackCopyText(url)) {
                showCopiedFeedback();
            }
        }

        function downloadBlob(blob, filename) {
            const url = URL.createObjectURL(blob);
            const link = document.createElement("a");
            link.href = url;
            link.download = filename;
            link.style.display = "none";
            document.body.appendChild(link);
            link.click();
            document.body.removeChild(link);
            setTimeout(() => URL.revokeObjectURL(url), 1000);
        }

        function getQrSvgMarkup() {
            const svgEl = shareQr ? shareQr.querySelector("svg") : null;
            if (!svgEl) return null;
            return new XMLSerializer().serializeToString(svgEl);
        }

        shareBtn.addEventListener("click", async () => {
            if (sharePopover) {
                setSharePopoverOpen(sharePopover.hidden);
                return;
            }
            await copyUrlToClipboard(resolveShareUrl());
        });

        if (shareCopyBtn) {
            shareCopyBtn.addEventListener("click", async () => {
                await copyUrlToClipboard(resolveShareUrl());
            });
        }

        if (shareNativeBtn) {
            const hasNativeShare = typeof navigator !== "undefined" && typeof navigator.share === "function";
            shareNativeBtn.hidden = !hasNativeShare;
            if (hasNativeShare) {
                shareNativeBtn.addEventListener("click", async () => {
                    try {
                        await navigator.share({
                            title: document.title || "Causal Workbench",
                            url: resolveShareUrl(),
                        });
                    } catch (_) {
                        // Ignore user dismissal of native share sheet
                    }
                });
            }
        }

        if (shareSaveSvgBtn) {
            shareSaveSvgBtn.addEventListener("click", () => {
                const svgMarkup = getQrSvgMarkup();
                if (!svgMarkup) return;
                downloadBlob(
                    new Blob([svgMarkup], { type: "image/svg+xml;charset=utf-8" }),
                    "causal_workbench_qr.svg",
                );
            });
        }

        if (shareSavePngBtn) {
            shareSavePngBtn.addEventListener("click", () => {
                const svgMarkup = getQrSvgMarkup();
                if (!svgMarkup) return;
                const svgUrl = URL.createObjectURL(new Blob([svgMarkup], { type: "image/svg+xml;charset=utf-8" }));
                const img = new Image();
                img.onload = () => {
                    try {
                        const size = 512;
                        const canvas = document.createElement("canvas");
                        canvas.width = size;
                        canvas.height = size;
                        const ctx = canvas.getContext("2d");
                        if (!ctx) return;
                        ctx.fillStyle = "#ffffff";
                        ctx.fillRect(0, 0, size, size);
                        ctx.imageSmoothingEnabled = false;
                        ctx.drawImage(img, 0, 0, size, size);
                        if (typeof canvas.toBlob === "function") {
                            canvas.toBlob((pngBlob) => {
                                if (pngBlob) downloadBlob(pngBlob, "causal_workbench_qr.png");
                            }, "image/png");
                        } else {
                            const link = document.createElement("a");
                            link.href = canvas.toDataURL("image/png");
                            link.download = "causal_workbench_qr.png";
                            link.style.display = "none";
                            document.body.appendChild(link);
                            link.click();
                            document.body.removeChild(link);
                        }
                    } finally {
                        URL.revokeObjectURL(svgUrl);
                    }
                };
                img.onerror = () => {
                    URL.revokeObjectURL(svgUrl);
                };
                img.src = svgUrl;
            });
        }

        if (sharePopover) {
            const onDocClick = (e) => {
                if (!shareWrap || !shareWrap.isConnected) {
                    document.removeEventListener("click", onDocClick);
                    return;
                }
                if (!sharePopover.hidden && !shareWrap.contains(e.target)) {
                    setSharePopoverOpen(false);
                }
            };
            const onDocKeydown = (e) => {
                if (!shareWrap || !shareWrap.isConnected) {
                    document.removeEventListener("keydown", onDocKeydown);
                    return;
                }
                if (e.key === "Escape" && !sharePopover.hidden) {
                    setSharePopoverOpen(false);
                    if (typeof shareBtn.focus === "function") {
                        shareBtn.focus({ preventScroll: true });
                    }
                }
            };
            document.addEventListener("click", onDocClick);
            document.addEventListener("keydown", onDocKeydown);
        }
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
            selectTool("time");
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
                selectTool("time");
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
