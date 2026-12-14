// SPDX-License-Identifier: MIT
function mountDynamicPanel(root, source, request) {
  const live = request !== null;
  const ns = "http://www.w3.org/2000/svg";
  const views = {process:"Process",split:"Time intervals",marginal:"Marginalised",sampled:"Visits"};
  const modes = {graph:"Graph",compare:"Compare paths",proof:"Proof"};
  const steps = {exchange_action:"Exchange action and observation", delete_action:"Delete the action",
    delete_weight_action:"Delete the action from the weighting law",total_probability:"Apply total probability"};
  let data, selected, mode = "graph", view = "process", step = 0, pending = "", nonce = 0;
  const drafts = new Map();
  root.classList.add("cw-dynamic");
  function el(tag, text, parent, cls) {
    const e = document.createElement(tag);
    if (text !== undefined) e.textContent = text;
    if (cls) e.className = cls;
    parent.append(e);
    return e;
  }
  function svg(parent, tag, attrs, text) {
    const e = document.createElementNS(ns,tag);
    for (const [k,v] of Object.entries(attrs)) e.setAttribute(k,v);
    if (text !== undefined) e.textContent = text;
    parent.append(e);
    return e;
  }
  function button(parent, title, fn, cls) {
    const b = el("button",title,parent,cls);
    b.type = "button";
    b.onclick = fn;
    return b;
  }
  const human = s => String(s).replaceAll("_"," ");
  const format = x => Number(x).toLocaleString("en-GB",{maximumSignificantDigits:4});
  function details(parent,title,value) {
    const d = el("details",undefined,parent);
    el("summary",title,d);
    if (value != null) el("pre",typeof value === "string" ? value : JSON.stringify(value,null,2),d);
    return d;
  }
  function field(parent,label,key,initial,options) {
    const row = el("label",label,parent,"cw-field");
    const input = el(options ? "select" : "input",undefined,row);
    if (options) for (const option of options) input.add(new Option(option,option));
    else { input.type="number"; input.step="any"; input.required=true; }
    const current = drafts.get(key) ?? initial;
    input.value = options && !options.includes(current) ? options[0] : current;
    input.oninput = () => drafts.set(key,input.value);
    return input;
  }
  function send(action,args={}) {
    if (pending) return;
    pending = action;
    root.setAttribute("aria-busy","true");
    root.querySelector(".cw-progress").textContent = "Working in Julia…";
    request.notify(JSON.stringify({action,seq:++nonce,...args}));
  }
  function choose(next) {
    mode=next;
    render();
    root.querySelector('.cw-modes [aria-pressed="true"]').focus({preventScroll:true});
  }
  function renderGraph(parent,check,representation=view) {
    const graph = data.views[representation];
    const report = check?.input?.domain?.graph_hash === graph.fingerprint ? check.separation : null;
    const nodes = [...graph.nodes], edges = [...graph.edges,...graph.bidirected];
    if (report && check.rule !== 1) {
      for (const target of check.input.actions) {
        const dest=nodes.find(n=>n.label===target);
        if (!dest) continue;
        nodes.push({index:nodes.length+1,label:"do("+target+")",referent:"regime "+target,regime:true});
        edges.push({src:nodes.length,dst:dest.index,kind:"regime"});
      }
    }
    const frame=el("div",undefined,parent,"cw-graph");
    const compact=nodes.length<=2;
    const diagram=svg(frame,"svg",{viewBox:compact?"0 66 560 128":"0 0 560 260",role:"group","aria-label":views[representation]+" graph"});
    const make=(tag,attrs,text)=>svg(diagram,tag,attrs,text);
    const pos=new Map(nodes.map((n,i)=>[n.index,[280-(nodes.length===1?0:compact?152:205)*Math.cos(i*2*Math.PI/nodes.length),
      130+96*Math.sin(i*2*Math.PI/nodes.length)]]));
      function arrow(x,y,dx,dy,colour){
        const bx=x-10*dx,by=y-10*dy;
        make('polygon',{points:[x+','+y,(bx-4*dy)+','+(by+4*dx),(bx+4*dy)+','+(by-4*dx)].join(' '),fill:colour});
      }
      for(const e of edges){
        const a=pos.get(e.src), b=pos.get(e.dst);
        if(!a||!b)continue;
        const length=Math.hypot(b[0]-a[0],b[1]-a[1]);
        if(!length)continue;
        const dx=(b[0]-a[0])/length,dy=(b[1]-a[1])/length;
        const shared=e.kind==='bidirected';
        const offset=shared ? -11 : edges.some(r=>r.src===e.dst&&r.dst===e.src&&r.kind==='directed') ? 6 : 0;
        const x1=a[0]+22*dx-offset*dy,y1=a[1]+22*dy+offset*dx;
        const x2=b[0]-22*dx-offset*dy,y2=b[1]-22*dy+offset*dx;
        const active=report?.edges.some(w=>shared ? w.from_head&&w.to_head&&[w.from,w.to].includes(e.src)&&[w.from,w.to].includes(e.dst) :
          !w.from_head&&w.from===e.src&&w.to===e.dst||!w.to_head&&w.to===e.src&&w.from===e.dst);
        const colour=active?'var(--cw-amber)':shared?'var(--cw-purple)':'var(--cw-soft)';
        make('line',{x1,y1,x2,y2,stroke:colour,'stroke-width':active?3:1.4,'stroke-dasharray':shared?'4 3':'none'});
        arrow(x2,y2,dx,dy,colour);
        if(shared)arrow(x1,y1,-dx,-dy,colour);
      }
    for (const n of nodes) {
      const [x,y]=pos.get(n.index);
      const active=selected===n.referent;
      const group=make("g",{role:"button",tabindex:0,"aria-label":n.label,
        "aria-pressed":String(active),class:"cw-vertex"});
      svg(group,"circle",{cx:x,cy:y,r:22,fill:active?"var(--cw-tint)":report?.walk.includes(n.index)?
        "var(--cw-wash)":"var(--cw-paper)",stroke:active?"var(--cw-accent)":"var(--cw-soft)",
        "stroke-width":active?3:1.5,"stroke-dasharray":n.regime?"4 3":"none"});
      svg(group,"title",{},n.label);
      const long=n.label.length>5;
      svg(group,"text",{x,y:y+5,"text-anchor":"middle","font-weight":650,
        fill:"var(--cw-ink)","font-size":long?12:15},long?n.label.slice(0,4)+"…":n.label);
      group.onclick=()=>{
        selected=active?null:n.referent;
        parent.replaceChildren();
        renderGraph(parent,check,representation);
        parent.querySelectorAll(".cw-vertex")[n.index-1]?.focus({preventScroll:true});
      };
      group.onkeydown=e=>{if(e.key==="Enter"||e.key===" "){e.preventDefault();group.onclick();}};
    }
    if (check && !report) {
      el("p","This view differs from the graph checked by the rule.",parent,"cw-note cw-caution");
    }
    if (report) {
      const labels=ids=>ids.map(i=>nodes[i-1]?.label||i).join(" · ");
      el("p",report.separated?"σ-separated on the checked graph":"Open walk through "+labels(report.walk),
        parent,report.separated?"cw-note":"cw-note cw-caution");
      const triples=[...report.triples,...report.blocked_triples];
      if (triples.length) {
        const why=details(parent,"Why this walk opens or closes");
        for(const t of triples) el("p",labels(t.vertices)+" — "+human(t.reason),why);
      }
    }
    const match=nodes.filter(n=>n.referent===selected);
    el("p",match.length?"Selected "+match.map(n=>n.label).join(", "):
      "Select a node to follow it across views.",parent,"cw-muted");
    if (graph.bidirected.length) el("p","Dashed links show possible shared input.",parent,"cw-muted");
    if (mode==="graph") {
      const components=graph.components.filter(c=>c.length>1);
      for(const component of components)
        el("p","Feedback group · "+component.map(i=>nodes[i-1].label).join(", "),parent,"cw-note");
      const table=el("table",undefined,parent,"cw-mechanisms");
      const row=el("tr",undefined,el("thead",undefined,table));
      for(const title of ["Process","Initial","Parents","Drivers"]) el("th",title,row);
      const body=el("tbody",undefined,table);
      for(const m of data.model.mechanisms) {
        const tr=el("tr",undefined,body);
        const drivers=[...m.drivers,...Object.keys(m.jumps)];
        for(const v of [m.name,format(m.initial),m.parents.join(", "),drivers.join(", ")]) el("td",v||"—",tr);
        if (match.some(n=>!n.regime && graph.nodes[n.index-1] && n.referent===(m.temporal.referent_id||m.name)))
          tr.className="cw-selected";
      }
      details(parent,"Full model specification",data.model);
    }
  }
  function compare(parent) {
    const sim=data.intervention;
    if (live) {
      const form=el("form",undefined,parent,"cw-actions");
      const target=field(form,"Hold constant","pin",sim?.pins?.[0]?.variable||data.query?.intervention[0],data.model.names);
      const value=field(form,"Value","value",sim?.pins?.[0]?.value??1);
      const run=el("button","Compare paths",form,"cw-primary");
      run.type="submit";
      form.onsubmit=e=>{e.preventDefault();send("simulate",{target:target.value,value:value.valueAsNumber});};
    }
    if (!sim) {
      el("p",live?"Choose a process and a value to compare paths under the same random inputs.":
        "No comparison was saved for this model.",parent,"cw-muted");
      return;
    }
    const {factual:f,alternative:a}=sim;
    el("p",sim.coupling,parent,"cw-muted");
    const legend=el("div",undefined,parent,"cw-key");
    el("span","Factual",legend);
    el("span",sim.pins?.length?sim.pins.map(p=>p.variable+" = "+format(p.value)).join(", "):"Alternative",legend);
    f.names.forEach((name,i)=>{
      const fs=f.values[i],as=a.values[i];
      const box=el("div",undefined,parent,"cw-trace");
      const head=el("div",undefined,box,"cw-row");
      el("strong",name,head);
      el("span","Final difference  "+format(as.at(-1)-fs.at(-1)),head,"cw-muted");
      let lo=Infinity,hi=-Infinity;
      for(const series of [fs,as]) for(const x of series){lo=Math.min(lo,x);hi=Math.max(hi,x);}
      if(lo===hi){lo-=0.5;hi+=0.5;}
      const chart=svg(box,"svg",{viewBox:"0 0 460 125",role:"img","aria-label":
        name+" at the end, factual "+format(fs.at(-1))+", alternative "+format(as.at(-1))});
      for(const [y,v] of [[12,hi],[95,lo]]){
        svg(chart,"line",{x1:62,x2:444,y1:y,y2:y,stroke:"var(--cw-line)"});
        svg(chart,"text",{x:55,y:y+4,"text-anchor":"end"},format(v));
      }
      svg(chart,"text",{x:62,y:117},"t = "+format(f.t[0]));
      svg(chart,"text",{x:444,y:117,"text-anchor":"end"},format(f.t.at(-1)));
      for(const [series,times,colour,dash] of [[fs,f.t,"var(--cw-soft)","none"],[as,a.t,"var(--cw-accent)","6 3"]]) {
        const points=series.map((v,j)=>(62+382*times[j]/times.at(-1))+","+(95-83*(v-lo)/(hi-lo))).join(" ");
        svg(chart,"polyline",{points,fill:"none",stroke:colour,"stroke-width":2,"stroke-dasharray":dash});
      }
    });
    details(parent,"Solver diagnostics",{factual:f.diagnostics,alternative:a.diagnostics});
  }
  function expression(term) {
    if(term.factors) return term.factors.map(expression).join(" × ");
    if(term.integrand) return "∫ "+expression(term.integrand)+" d"+expression(term.measure);
    if(term.joint) return "Marginalise "+term.variables.join(", ")+" from "+expression(term.joint);
    const conditions=[...term.actions.map(x=>"do("+x+")"), ...term.given];
    return "P("+term.outcomes.join(", ")+(conditions.length?" | "+conditions.join(", "):"")+")";
  }
  function proof(parent) {
    let validate;
    const saved=data.proof, rule=data.rule_check, query=data.query;
    if (live && data.model.names.length>1) {
      const form=el("form",undefined,parent,"cw-actions");
      const names=data.model.names;
      const target=field(form,"Intervene on","target",query?.intervention[0]??names[0],names);
      const outcome=field(form,"Outcome","outcome",query?.outcome[0]??names.at(-1),names);
      const apply=el("button","Set effect",form);
      apply.type="submit";
      const hint=el("p","",parent,"cw-muted");
      hint.setAttribute("role","status");
      validate=()=>{
        const changed=!query || target.value!==(query.intervention[0]??names[0]) || outcome.value!==(query.outcome[0]??names.at(-1));
        const invalid=target.value===outcome.value;
        const simple=query && query.intervention.length===1 && query.outcome.length===1 &&
          !query.conditioning.length && !query.interval && query.value==null;
        hint.textContent=invalid?"Choose two different processes.":changed?
          "Apply this choice with “Set effect” before checking it.":!simple?"Set effect replaces the current query with a whole-process effect.":"";
        hint.hidden=!hint.textContent;
        for(const b of parent.querySelectorAll(".cw-proof-controls button"))
          b.disabled=changed || (b.dataset.replay==="true" && !saved?.formula);
        apply.disabled=invalid || (!changed && simple);
        apply.title=invalid?"Choose two different processes":!changed&&simple?"Current effect":"Set a new whole-process query and invalidate the old proof";
      }
      target.onchange=outcome.onchange=validate;
      validate();
      form.onsubmit=e=>{e.preventDefault();if(!apply.disabled)send("query",{outcome:outcome.value,intervention:target.value});};
    }
    if (!query) {
      el("p","Set an effect before checking a rule.",parent,"cw-muted");
      return;
    }
    const scope=query.interval?" · ["+query.interval.join(", ")+")":"";
    const given=query.conditioning.length?" given "+query.conditioning.join(", "):"";
    el("strong","Effect of "+query.intervention.join(", ")+" on "+query.outcome.join(", ")+given+scope,parent);
    if (live) {
      const actions=el("div",undefined,parent,"cw-actions cw-proof-controls");
      button(actions,"Search",()=>send("search"),"cw-primary");
      const replay=button(actions,"Replay proof",()=>send("replay"));
      replay.dataset.replay="true";
      replay.disabled=!saved?.formula;
      const checks=el("div",undefined,parent,"cw-actions cw-proof-controls");
      el("span","Check",checks,"cw-muted");
      for(const n of [1,2,3]) {
        const b=button(checks,"Rule "+n,()=>send("rule",{rule:n}));
        b.title=["","Insert or delete observations","Exchange action and observation","Insert or delete actions"][n];
        b.setAttribute("aria-pressed",String(rule?.rule===n));
      }
    }
    validate?.();
    if(rule) {
      el("p","Rule "+rule.rule+(rule.passed?" passes subject to its premises.":" fails for this effect."),
        parent,rule.passed?"cw-note":"cw-note cw-caution");
      details(parent,"Rule check and premises",rule);
    }
    if(data.stale) el("p","Saved proof is stale. Search again after changes.",parent,"cw-note cw-caution");
    if(!saved&&!rule&&!data.stale) el("p","Search for a derivation or check a single rule.",parent,"cw-muted");
    if(saved) {
      const status=data.evidence_status;
      const statusLine=el("div",undefined,parent,"cw-row");
      el("strong","Saved derivation",statusLine);
      el("span",human(status),statusLine,"cw-badge cw-"+status);
      if(saved.formula) el("p",expression(saved.initial)+" → "+expression(saved.formula),parent,"cw-expression");
      if (!saved.formula) el("p","No derivation found · "+human(saved.reason),parent,"cw-muted");
      if(status==="conditional") el("p","This derivation depends on outstanding premises. It cannot authorise estimation.",parent,"cw-muted");
      if(saved.steps.length) {
        const select=el("select",undefined,parent,"cw-step");
        select.setAttribute("aria-label","Derivation step");
        saved.steps.forEach((s,i)=>select.add(new Option((i+1)+" · "+(steps[s.rule]||human(s.rule)),String(i))));
        select.value=String(step);
        select.disabled=!!rule;
        select.onchange=()=>{step=Number(select.value);render();root.querySelector(".cw-step").focus({preventScroll:true});};
        if(rule) el("p","Replay the saved proof to inspect its steps on the graph.",parent,"cw-muted");
      }
    }
    const current=rule||saved?.steps[step]?.check;
    if(current) {
      const checkedView=Object.keys(data.views).find(k=>data.views[k].fingerprint===current.input.domain.graph_hash);
      if(checkedView) {
        renderGraph(el("div",undefined,parent),current,checkedView);
      } else el("p","The checked graph is outside the displayed partition.",parent,"cw-note cw-caution");
      el("p",current.theorem,parent,"cw-muted");
    }
    if (!saved) return;
    const obligations=saved.certificate.obligations;
    if(obligations.length)el("strong","Premises · "+obligations.filter(o=>o.state!=="established").length+" outstanding",parent);
    obligations.forEach((item,i)=>{
      const box=details(parent,human(item.key));
      el("span",item.state,box.firstElementChild,"cw-badge cw-"+item.state);
      el("p",item.justification,box);
      if(item.source)el("p",item.source,box,"cw-muted");
      if(Object.keys(item.scope).length)details(box,"Scope",item.scope);
      if(live&&item.state==="unresolved"){
        const form=el("form",undefined,box);
        const note=el("textarea",undefined,el("label","Why this assumption applies",form,"cw-field"));
        const reference=el("input",undefined,el("label","Source or protocol",form,"cw-field"));
        note.required=reference.required=true;
        const key="premise"+i;
        [note.value,reference.value]=drafts.get(key)||["",""];
        form.oninput=()=>drafts.set(key,[note.value,reference.value]);
        el("button","Record assumption and invalidate proof",form,"cw-primary").type="submit";
        form.onsubmit=e=>{e.preventDefault();send("assume",{index:i+1,justification:note.value,source:reference.value});};
      }
    });
    if(saved.steps.length)details(parent,"Step and probability expressions",saved.steps[step]);
    details(parent,"Replay certificate",data.replay);
  }
  function download(filename,text,mime) {
    const a=document.createElement("a");
    a.href=URL.createObjectURL(new Blob([text],{type:mime}));
    a.download=filename;
    a.click();
    setTimeout(()=>URL.revokeObjectURL(a.href),1000);
  }
  function render() {
    root.replaceChildren();
    const header=el("div",undefined,root,"cw-row");
    el("h3","Dynamic causal models",header);
    el("span",live?"Live Julia":"Precomputed",header,"cw-badge");
    const bar=el("div",undefined,root,"cw-modes");
    bar.setAttribute("role","group");
    bar.setAttribute("aria-label","Path analysis");
    for(const [id,title] of Object.entries(modes)) {
      const b=button(bar,title,()=>choose(id));
      b.setAttribute("aria-pressed",String(mode===id));
    }
    const progress=el("div",data.error||"",root,"cw-progress");
    progress.setAttribute("role",data.error?"alert":"status");
    step=Math.min(step,Math.max(0,(data.proof?.steps.length||1)-1));
    if(mode==="graph") {
      if(!data.views[view])view="process";
      const row=el("div",undefined,root,"cw-row");
      const select=el("select",undefined,row);
      select.setAttribute("aria-label","Graph representation");
      for(const [k,label] of Object.entries(views)) if(data.views[k]) select.add(new Option(label,k));
      select.value=view;
      const count=el("span","",row,"cw-muted");
      const graph=el("div",undefined,root);
      select.onchange=()=>{
        view=select.value;
        graph.replaceChildren();
        count.textContent=data.views[view].nodes.length+" nodes · t = "+data.model.tspan.join(" … ");
        renderGraph(graph,null);
      };
      select.onchange();
    } else if(mode==="compare") compare(root);
    else proof(root);
    const code=details(root,"Julia and proof record",data.julia_code||"Supply the model construction code in Julia to enable script export.");
    if(!live)el("p",data.execution,code,"cw-muted");
    const exports=el("div",undefined,code,"cw-actions");
    if(data.julia_code) button(exports,"Download Julia",()=>download("dynamic-model.jl",data.julia_code,"text/plain"));
    button(exports,"Download proof record",()=>download("dynamic-proof.json",JSON.stringify(data,null,2),"application/json"));
  }
  function update(raw) {
    const next=typeof raw==="string"?JSON.parse(raw):raw;
    if(data && next.revision!==data.revision) {
      drafts.clear();
      step=0;
      selected=null;
    }
    const focus=root.contains(document.activeElement) ? document.activeElement : null;
    const action=pending;
    pending="";
    root.removeAttribute("aria-busy");
    data=next;
    render();
    if(focus && focus.tagName==="BUTTON") {
      const match=[...root.querySelectorAll("button")].find(b=>b.textContent===focus.textContent &&
        b.type===focus.type && !b.disabled);
      (match||root.querySelector('.cw-modes [aria-pressed="true"]'))?.focus({preventScroll:true});
    }
    if(action&&!data.error) {
      const result={query:"Effect updated",assume:"Assumption recorded",replay:"Replay checked",search:"Search complete",
        rule:"Rule checked",simulate:"Paths compared"}[action];
      root.querySelector(".cw-progress").textContent=result;
    }
  }
  if(live){source.on(update);update(source.value);}else update(source);
}
