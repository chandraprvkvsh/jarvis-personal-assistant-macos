enum WebPage {
    static func html(token: String) -> String {
        template.replacingOccurrences(of: "__TOKEN__", with: token)
    }
    static let template = """
    <!doctype html>
    <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Jarvis</title>
    <style>
      :root { color-scheme: light dark; --bg:#f4f5fb; --panel:#ffffff; --line:#dfe1ef; --text:#1a1c33; --dim:#5f6385; --accent:#3f4bc0; --on-accent:#ffffff; --me:#e9ebfa; --jv:#eef8f5; --jv-line:#c4e6dc; --nag:#fff4e5; --nag-line:#efcf9c; --field:#fbfbfe; --yellow:#a98600; --orange:#c2650c; --red:#c93232; }
      @media (prefers-color-scheme: dark) { :root { --bg:#0e1022; --panel:#171a33; --line:#2b2f55; --text:#e7e9fa; --dim:#969bc4; --accent:#98a4ff; --on-accent:#12142b; --me:#262a52; --jv:#132f33; --jv-line:#24544f; --nag:#2e2115; --nag-line:#6b4a1e; --field:#111329; --yellow:#e6c635; --orange:#f08a2d; --red:#ef5b5b; } }
      * { box-sizing: border-box; }
      body { margin:0; font:15px/1.45 -apple-system, "SF Pro Text", Helvetica, Arial, sans-serif; background:var(--bg); color:var(--text); }
      header { display:flex; align-items:center; gap:12px; padding:14px 20px; border-bottom:1px solid var(--line); }
      header svg { width:30px; height:30px; flex:none; }
      header h1 { font-size:16px; margin:0; font-weight:600; } header span { color:var(--dim); font-size:13px; margin-left:auto; }
      main { display:grid; grid-template-columns: 1.3fr 1fr; gap:16px; padding:16px 20px; max-width:1100px; margin:0 auto; }
      @media (max-width: 800px) { main { grid-template-columns: 1fr; } }
      section { background:var(--panel); border:1px solid var(--line); border-radius:12px; padding:14px; }
      h2 { font-size:12px; text-transform:uppercase; letter-spacing:.08em; color:var(--dim); margin:0 0 10px; font-weight:600; }
      #log { height:380px; overflow:auto; display:flex; flex-direction:column; gap:8px; }
      .me { align-self:flex-end; background:var(--me); padding:8px 12px; border-radius:12px 12px 2px 12px; max-width:85%; }
      .jv { align-self:flex-start; background:var(--jv); border:1px solid var(--jv-line); padding:8px 12px; border-radius:12px 12px 12px 2px; max-width:90%; }
      .nag { align-self:flex-start; background:var(--nag); border:1px solid var(--nag-line); padding:8px 12px; border-radius:12px; max-width:90%; }
      form { display:flex; gap:8px; margin-top:12px; }
      input[type=text] { flex:1; padding:10px 12px; border-radius:10px; border:1px solid var(--line); background:var(--field); color:var(--text); font:inherit; }
      button { padding:10px 16px; border-radius:10px; border:0; background:var(--accent); color:var(--on-accent); font-weight:600; cursor:pointer; }
      ul { list-style:none; margin:0; padding:0; } li { display:flex; gap:10px; align-items:center; padding:8px 0; border-bottom:1px solid var(--line); }
      li:last-child { border-bottom:0; } .dot { width:9px; height:9px; border-radius:50%; flex:none; } .due { margin-left:auto; color:var(--dim); font-size:13px; white-space:nowrap; }
      input:focus-visible, button:focus-visible { outline:2px solid var(--accent); outline-offset:2px; }
      .done { color:var(--dim); text-decoration:line-through; } .empty { color:var(--dim); } .hint { color:var(--dim); font-size:13px; margin-top:8px; }
    </style></head>
    <body>
    <header><svg viewBox="0 0 32 32" aria-hidden="true"><rect width="32" height="32" rx="8" fill="#3f4bc0"/><path d="M20 13v7a5 5 0 0 1-10 0" fill="none" stroke="#fff" stroke-width="3.6" stroke-linecap="round"/><circle cx="20" cy="7" r="2.4" fill="#5ee6c5"/></svg><h1>Jarvis</h1><span id="status">connecting</span></header>
    <main>
      <section><h2>Talk to Jarvis</h2><div id="log"></div>
        <form id="f"><input id="in" type="text" autocomplete="off" placeholder="remind me to send the invoice at 5 and the board deck by Friday" autofocus><button>Send</button></form>
        <div class="hint">Try: "I sent the invoice", "snooze it for 20 minutes", "what's due today", "remember that my dentist is Dr Rao", "be nice to me", "undo".</div></section>
      <section><h2>Open tasks</h2><ul id="open"></ul><h2 style="margin-top:18px">Done</h2><ul id="done"></ul>
        <h2 style="margin-top:18px">What I remember</h2><ul id="mem"></ul></section>
    </main>
    <script>
    const TOKEN = "__TOKEN__";
    const $ = s => document.querySelector(s);
    const colors = {"0":"var(--accent)","1":"var(--yellow)","2":"var(--orange)","3":"var(--red)"};
    let lastNagId = -1, lastRender = "";
    function add(cls, text) { const d = document.createElement("div"); d.className = cls; d.textContent = text; $("#log").appendChild(d); $("#log").scrollTop = 1e9; }
    function fmt(iso) { if (!iso) return "no deadline"; const d = new Date(iso); return (d < new Date() ? "overdue: " : "") + d.toLocaleString([], {weekday:"short", day:"numeric", month:"short", hour:"numeric", minute:"2-digit"}); }
    const OLD = "This page is out of date: open the new address that jarvisd printed.";
    async function api(path, body) {
      const r = await fetch(path, {method: body ? "POST" : "GET", headers: {"X-JR-Token": TOKEN, "Content-Type": "application/json"}, body: body ? JSON.stringify(body) : undefined});
      if (!r.ok) throw Object.assign(new Error("HTTP " + r.status), {status: r.status}); return r.json();
    }
    function render(s) {
      const sig = JSON.stringify([s.tasks, s.memories]); if (sig === lastRender) return; lastRender = sig;
      $("#mem").replaceChildren(...s.memories.map(m => { const li = document.createElement("li"); li.textContent = m; return li; }));
      if (!s.memories.length) $("#mem").innerHTML = '<li class="empty">Nothing yet. Say "remember that ...".</li>';
      const open = s.tasks.filter(t => t.status === "open").sort((a,b) => (a.due||"9").localeCompare(b.due||"9"));
      const done = s.tasks.filter(t => t.status === "done").slice(-5).reverse();
      $("#open").replaceChildren(...open.map(t => { const li = document.createElement("li");
        li.innerHTML = '<span class="dot" style="background:' + (colors[t.level]||colors["0"]) + '"></span><span></span><span class="due"></span>';
        li.children[1].textContent = t.title; li.children[2].textContent = fmt(t.due); return li; }));
      if (!open.length) $("#open").innerHTML = '<li class="empty">Nothing open. Suspicious.</li>';
      $("#done").replaceChildren(...done.map(t => { const li = document.createElement("li"); li.className = "done"; li.textContent = t.title; return li; }));
    }
    async function poll() {
      try { const s = await api("/api/state"); $("#status").textContent = s.model ? "local model online" : "rules only (no model)";
        render(s); for (const n of s.nags.filter(n => n.id > lastNagId)) { add("nag", n.line); lastNagId = n.id; }
        if (s.scheduler === false) $("#status").textContent += " (reminders handled by another Jarvis process)";
      } catch (e) { $("#status").textContent = e.status === 401 ? OLD
        : e.status === 503 ? "jarvisd is running but cannot read its data right now; the lists below may be old"
        : e.status ? "jarvisd answered with error " + e.status : "disconnected: is jarvisd still running?"; }
    }
    $("#f").addEventListener("submit", async e => { e.preventDefault(); const t = $("#in").value.trim(); if (!t) return; $("#in").value = "";
      add("me", t); try { const r = await api("/api/utter", {text: t}); for (const l of r.lines) add("jv", l); await poll(); } catch (err) {
        if (err.status === 400) { $("#in").value = t; add("jv", "That is too long (1000 characters at most). Nothing was saved."); }
        else add("jv", err.status === 401 ? OLD : "I could not reach the backend."); } });
    add("jv", "At your service. Tell me what you need to do, and I will make sure you do it."); poll(); setInterval(poll, 2000);
    </script></body></html>
    """
}
