(() => {
  const FL = a => (Array.isArray(a) ? a.flat(5) : []).filter(p => p && p.title && p.link);
  let ver = null;
  function theme(s) {
    const r = document.documentElement.style;
    [["primary", "--walnut"], ["dark", "--espresso"], ["accent", "--caramel"]].forEach(([k, v]) => s[k] && r.setProperty(v, s[k]));
  }
  function text(s) {
    const set = (sel, t) => { const e = $(sel); if (e && t) e.textContent = t; };
    if (s.siteTitle) { document.title = s.siteTitle; set("h1", s.siteTitle); }
    set(".brand-badge", s.badge); set("header p", s.tagline); set(".welcome-kicker", s.kicker);
    set(".welcome-sub", s.welcomeSub); set("#foot-brand", s.footer);
    if (s.welcome) { const h = [...s.welcome.toUpperCase()].map((c, i) => `<span style="--i:${i}">${esc(c)}</span>`).join(""); $("#word-ink").innerHTML = h; $("#word-foam").innerHTML = h; }
  }
  const vis = () => PROJECTS.filter(p => !p.hidden && p.status !== "draft");
  function tabs() {
    const tags = [...new Set(vis().map(p => p.tag || "Idea"))];
    const items = [["all", "All Projects"], ["type:standalone", "Standalone Pages"], ["type:backend", "Backend & Full-Stack"], ...tags.map(t => ["tag:" + t, t])];
    $(".tabs").innerHTML = items.map(([f, l]) => `<button role="tab" data-filter="${esc(f)}" aria-selected="${f === activeFilter}">${esc(l)}</button>`).join("");
  }
  $(".tabs").addEventListener("click", e => {
    const b = e.target.closest("button[data-filter]"); if (!b) return;
    activeFilter = b.dataset.filter; tabs(); render();
  });
  window.render = function () {
    const all = vis();
    countTo($("#stat-all"), all.length);
    countTo($("#stat-standalone"), all.filter(p => p.type === "standalone").length);
    countTo($("#stat-backend"), all.filter(p => p.type === "backend").length);
    const f = activeFilter;
    const ok = p => f === "all" || f === p.type || (f.startsWith("type:") && p.type === f.slice(5)) || (f.startsWith("tag:") && (p.tag || "Idea") === f.slice(4));
    const rows = all.filter(p => ok(p) && (!query || `${p.title} ${p.summary} ${p.tag} ${p.link}`.toLowerCase().includes(query)))
      .sort((a, b) => !!b.pinned - !!a.pinned);
    $("#grid").innerHTML = rows.length ? rows.map(p => {
      const b = p.type === "backend";
      return `<article class="card"><div><div class="card-head"><span class="pill ${b ? "backend" : "standalone"}">${b ? "Backend / Server" : "Standalone Page"}</span>
<span class="card-tag">${isNew(p) ? '<b class="new">NEW</b>' : ""}${p.status === "beta" ? '<b class="new">BETA</b>' : ""}${p.pinned ? "★ " : ""}${esc(p.tag || "Idea")}</span></div>
<h3>${esc((p.emoji ? p.emoji + " " : "") + p.title)}</h3><p>${esc(p.summary || "")}</p></div>
<div style="display:grid;gap:10px"><div class="route-box" title="${esc(p.link)}">${esc(p.link.replace(/^\.\//, "/"))}</div>
<div class="card-actions"><a class="open-link" data-id="${esc(p.id || "")}" href="${esc(p.link)}" target="_blank" rel="noopener">Open Project ↗</a>
<button class="copy-btn" type="button" data-copy="${esc(p.link)}">Copy Link</button></div></div></article>`;
    }).join("") : `<div class="empty-state"><h3>No matching projects found</h3><p>Try clearing your search filter or check back soon for new ideas.</p></div>`;
  };
  async function pull(first) {
    try {
      let d, r = await fetch("/api/public", { cache: "no-store" });
      if (r.ok) d = await r.json();
      else { d = { projects: await (await fetch("/projects.json", { cache: "no-cache" })).json(), settings: {}, v: "static" }; }
      if (!first && d.v === ver) return;
      ver = d.v; PROJECTS = FL(d.projects); const s = d.settings || {};
      theme(s); text(s); tabs(); render();
      if (first && s.intro === "off") finishIntro();
    } catch (e) { if (first) { tabs(); render(); } }
  }
  document.addEventListener("click", e => {
    const a = e.target.closest("a.open-link[data-id]");
    if (a && a.dataset.id) try { navigator.sendBeacon("/api/hit", JSON.stringify({ id: a.dataset.id })); } catch (x) {}
  });
  document.addEventListener("visibilitychange", () => { if (!document.hidden) pull(); });
  setInterval(() => { if (!document.hidden) pull(); }, 30000);
  pull(true);
})();
