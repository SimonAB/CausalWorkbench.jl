# SPDX-License-Identifier: MIT

function _escape_script_json(s::AbstractString)
    # Prevent premature </script> closing inside inline HTML <script> tags.
    return replace(s, "</" => "<\\/")
end

function _sanitise_json(x)
    if x isa AbstractFloat
        return isfinite(x) ? Float64(x) : nothing
    elseif x isa NamedTuple
        return NamedTuple{keys(x)}(map(_sanitise_json, values(x)))
    elseif x isa AbstractDict
        return Dict(k => _sanitise_json(v) for (k, v) in x)
    elseif x isa AbstractVector
        return [_sanitise_json(v) for v in x]
    elseif x isa Tuple
        return [_sanitise_json(v) for v in x]
    end
    return x
end

"""
    export_quarto_widget(state::DAGState; horizons=0:4, deltas=-1.0:0.5:1.0,
        intervention_kind=:shift, n_draws=200, seed=42,
        title="Interactive Causal Workbench") -> String

Build a self-contained, zero-server HTML/SVG/JS widget embedding precomputed
`CausalDynamics` temporal unrollings across `horizons` and precomputed
shared-`U` trajectory sparklines across `deltas`. Safe to embed multiple times
in static Quarto HTML chapters without any Julia server or external CDN.
"""
function export_quarto_widget(
    state::DAGState;
    horizons = 0:4,
    deltas = -1.0:0.5:1.0,
    intervention_kind::Symbol = :shift,
    n_draws::Int = 200,
    seed::Int = 42,
    title::AbstractString = "Interactive Causal Workbench",
)
    hs = sort!(unique(Int.(collect(horizons))))
    isempty(hs) && throw(ArgumentError("horizons must contain at least one integer."))
    all(h -> 0 <= h <= 20, hs) || throw(ArgumentError("all horizons must lie in 0:20."))
    ds = Float64.(collect(deltas))
    isempty(ds) && throw(ArgumentError("deltas must contain at least one shift value."))
    all(isfinite, ds) || throw(ArgumentError("all deltas must be finite."))
    intervention_kind in (:do, :shift) ||
        throw(ArgumentError("intervention_kind must be :do or :shift, got $(repr(intervention_kind))."))

    unrollings = Dict{String, Any}()
    for h in hs
        unrollings[string(h)] = _sanitise_json(workbench_temporal_payload(state, h))
    end

    sim_horizon = maximum(hs)
    exp_var = isempty(state.query.exposure) ?
        (isempty(state.semantics.order) ? :_ : Symbol(first(state.semantics.order).value)) :
        Symbol(first(state.query.exposure).value)

    simulations = Dict{String, Any}()
    for (i, d) in enumerate(ds)
        iv = ExecutableIntervention(intervention_kind, exp_var, 0, d)
        sim = simulate_workbench(state, sim_horizon; intervention = iv, n_draws, seed, unit_idx = 1)
        simulations[string(i)] = _sanitise_json((;
            delta = d,
            horizon = sim.horizon,
            n_draws = sim.n_draws,
            ate_at_T = sim.ate_at_T,
            unit_effect_at_T = sim.unit_effect_at_T,
            series = sim.series,
        ))
    end

    widget_id = "cw-q-" * string(hash((title, hs, ds, state.semantic_revision, seed)), base = 16)
    julia_snippet = to_temporal_julia_code(state, sim_horizon)
    bundle = _sanitise_json((;
        title = String(title),
        horizons = hs,
        deltas = ds,
        intervention_kind = string(intervention_kind),
        exposure = isempty(state.query.exposure) ? nothing : first(state.query.exposure).value,
        outcome = isempty(state.query.outcome) ? nothing : first(state.query.outcome).value,
        unrollings,
        simulations,
        julia_code = julia_snippet,
    ))
    json_str = _escape_script_json(Bonito.JSON.json(bundle))

    return """
<div id="$(widget_id)" class="cw-quarto-widget" style="border:1px solid #b6c2ce;border-radius:8px;padding:14px 16px;background:#fff;color:#24303d;font:14px/1.45 system-ui,sans-serif;max-width:860px;margin:1rem auto;">
  <div style="display:flex;justify-content:space-between;align-items:baseline;flex-wrap:wrap;gap:8px;margin-bottom:8px;">
    <strong style="font-size:15px;color:#1f3a52;">$(replace(String(title), "<" => "&lt;", ">" => "&gt;"))</strong>
    <span style="font-size:12px;color:#5b6978;">Offline precomputed widget · CausalWorkbench.jl</span>
  </div>
  <div style="display:flex;flex-wrap:wrap;gap:14px;align-items:center;padding:8px 10px;background:#f8fafc;border:1px solid #d5dde5;border-radius:6px;margin-bottom:10px;">
    <label style="display:inline-flex;align-items:center;gap:8px;font-weight:600;color:#1f3a52;">
      <span data-role="h-label">Horizon T = $(maximum(hs))</span>
      <input data-role="h-slider" type="range" min="0" max="$(length(hs) - 1)" step="1" value="$(length(hs) - 1)" />
    </label>
    <label style="display:inline-flex;align-items:center;gap:8px;font-weight:600;color:#1f3a52;">
      <span data-role="d-label">$(intervention_kind === :do ? "do(X)" : "Shift δ") = $(ds[cld(length(ds), 2)])</span>
      <input data-role="d-slider" type="range" min="0" max="$(length(ds) - 1)" step="1" value="$(cld(length(ds), 2) - 1)" />
    </label>
  </div>
  <svg data-role="svg" viewBox="0 0 640 260" style="width:100%;height:260px;border:1px solid #d5dde5;border-radius:6px;background:#f8fafc;display:block;"></svg>
  <div data-role="diag" style="margin:8px 0;padding:8px 10px;border-radius:6px;background:#f1f5f9;border-left:3px solid #356183;font-size:13px;"></div>
  <div data-role="sparks" style="display:grid;grid-template-columns:repeat(auto-fit,minmax(175px,1fr));gap:8px;margin:8px 0;"></div>
  <details style="margin-top:8px;">
    <summary style="cursor:pointer;font-weight:600;color:#1f3a52;">Open in local Julia</summary>
    <pre data-role="code" style="margin:6px 0 0;padding:8px;background:#f8fafc;border:1px solid #d5dde5;border-radius:6px;overflow:auto;font-size:12px;"></pre>
  </details>
</div>
<script>
(function(){
  const root = document.getElementById("$(widget_id)");
  if (!root) return;
  const data = $(json_str);
  const ns = "http://www.w3.org/2000/svg";
  const svgEl = (t, a={}) => { const e = document.createElementNS(ns, t); for (const [k,v] of Object.entries(a)) e.setAttribute(k, v); return e; };
  const sub = t => String(t).replace(/[0-9]/g, d => "₀₁₂₃₄₅₆₇₈₉"[d]);
  const hSlider = root.querySelector('[data-role="h-slider"]');
  const dSlider = root.querySelector('[data-role="d-slider"]');
  const hLabel = root.querySelector('[data-role="h-label"]');
  const dLabel = root.querySelector('[data-role="d-label"]');
  const canvas = root.querySelector('[data-role="svg"]');
  const diag = root.querySelector('[data-role="diag"]');
  const sparks = root.querySelector('[data-role="sparks"]');
  root.querySelector('[data-role="code"]').textContent = data.julia_code || "";

  function renderUnroll() {
    const T = data.horizons[parseInt(hSlider.value, 10)];
    hLabel.textContent = "Horizon T = " + T;
    const u = data.unrollings[String(T)];
    canvas.replaceChildren();
    if (!u || u.error) { diag.textContent = u?.error || "Unavailable"; return; }
    const nodes = u.nodes || [], edges = u.edges || [];
    const maxY = Math.max(...nodes.map(n => n.y), 1);
    const sx = x => 90 + (T > 0 ? (x / T) * 510 : 255);
    const sy = y => 230 - (maxY > 0 ? (y / maxY) * 185 : 92);
    const pos = new Map(nodes.map(n => [n.index, {x: sx(n.x), y: sy(n.y), n}]));
    for (let t = 0; t <= T; t++) {
      const th = svgEl("text", {x: sx(t), y: 18, "text-anchor": "middle", fill: "#5b6978", "font-size": "11", "font-weight": "600"});
      th.textContent = "t = " + t;
      canvas.append(th);
    }
    for (const e of edges) {
      const a = pos.get(e.src), b = pos.get(e.dst);
      if (!a || !b) continue;
      canvas.append(svgEl("line", {x1: a.x, y1: a.y, x2: b.x, y2: b.y, stroke: "#485464", "stroke-width": "1.4"}));
    }
    for (const n of nodes) {
      const p = pos.get(n.index);
      const g = svgEl("g", {transform: `translate(\${p.x} \${p.y})`});
      const fill = n.variable === data.exposure ? "#d9e8f3" : n.variable === data.outcome ? "#f5dfde" : "#fff";
      const stroke = n.variable === data.exposure ? "#245a85" : n.variable === data.outcome ? "#96394c" : "#485464";
      if (n.glyph === "rounded_rect") g.append(svgEl("rect", {x: -16, y: -11, width: 32, height: 22, rx: 5, fill, stroke, "stroke-width": "1.6"}));
      else g.append(svgEl("circle", {r: 13, fill, stroke, "stroke-width": "1.6"}));
      const lbl = svgEl("text", {y: 4, "text-anchor": "middle", "font-size": "10", "font-weight": "600", fill: "#24303d"});
      lbl.textContent = n.time === null ? n.variable : n.variable + sub(n.time);
      g.append(lbl);
      canvas.append(g);
    }
    const msgs = [];
    if (u.longitudinal?.has_treatment_confounder_feedback) msgs.push("Sequential g-methods required (treatment–confounder feedback).");
    for (const m of u.diagnostics || []) msgs.push(m);
    diag.textContent = msgs.length ? msgs.join(" ") : "Unrolled over t = 0 … " + T + ".";
  }

  function renderSim() {
    const idx = parseInt(dSlider.value, 10);
    const d = data.deltas[idx];
    dLabel.textContent = (data.intervention_kind === "do" ? "do(X)" : "Shift δ") + " = " + d;
    const sim = data.simulations[String(idx + 1)];
    sparks.replaceChildren();
    if (!sim) return;
    for (const s of sim.series || []) {
      const card = document.createElement("div");
      card.style.cssText = "border:1px solid #d5dde5;border-radius:6px;padding:6px 8px;background:#f8fafc;";
      const head = document.createElement("div");
      head.style.cssText = "display:flex;justify-content:space-between;font-size:12px;margin-bottom:4px;";
      const nameEl = document.createElement("strong");
      nameEl.textContent = String(s.label);
      const badgeEl = document.createElement("span");
      badgeEl.textContent = s.invariant ? "Invariant" : ("Δmax " + Number(s.max_abs_diff).toFixed(2));
      head.append(nameEl, badgeEl);
      const sp = svgEl("svg", {viewBox: "0 0 200 60", style: "width:100%;height:60px;display:block;"});
      const vals = [...s.obs_mean, ...s.cf_mean, ...s.unit_cf];
      let lo = Math.min(...vals), hi = Math.max(...vals);
      if (hi - lo < 1e-6) { lo -= 1; hi += 1; }
      const nT = s.times.length;
      const px = i => nT > 1 ? 10 + (i / (nT - 1)) * 180 : 100;
      const py = v => 52 - ((v - lo) / (hi - lo)) * 44;
      const poly = a => a.map((v, i) => px(i).toFixed(1) + "," + py(v).toFixed(1)).join(" ");
      if (nT > 1) {
        sp.append(svgEl("polyline", {points: poly(s.obs_mean), fill: "none", stroke: "#64748b", "stroke-width": "1.6"}));
        sp.append(svgEl("polyline", {points: poly(s.cf_mean), fill: "none", stroke: "#245a85", "stroke-width": "2"}));
        sp.append(svgEl("polyline", {points: poly(s.unit_cf), fill: "none", stroke: "#c2410c", "stroke-width": "1.5", "stroke-dasharray": "4 2"}));
      }
      card.append(head, sp);
      sparks.append(card);
    }
  }

  hSlider.addEventListener("input", renderUnroll);
  dSlider.addEventListener("input", renderSim);
  renderUnroll();
  renderSim();
})();
</script>
"""
end

"""
    write_quarto_widget(path, state; kwargs...) -> String

Write the self-contained zero-server Quarto HTML widget to `path` and return
`path`.
"""
function write_quarto_widget(path::AbstractString, state::DAGState; kwargs...)
    html = export_quarto_widget(state; kwargs...)
    write(path, html)
    return String(path)
end
