#!/usr/bin/env bash
# Ideas Hub upgrade: real-time KV storage, autosave admin, settings, hosted pages, live public site.
# Run from inside the Vivekk project folder:  bash hub-upgrade.sh
set -e
[ -f admin.html ] && [ -d functions/api ] || { echo "Run this inside your Vivekk folder"; exit 1; }
mkdir -p functions/p

# 1) Fix the broken (nested) projects.json: static fallback
cat > projects.json <<'JSON_FIX'
[
  {"id":"vi-sem-syllabus","title":"Data Engineering","summary":"Interactive 6-subject tracker with liquid-fill coffee cups, unit checklists, topic search and print mode.","type":"standalone","link":"./pages/syllabus.html","tag":"Academics","added":"2026-12-01","hidden":false},
  {"id":"cloud-status-api","title":"Cloud Edge Status API","summary":"Live serverless endpoint running inside this same repository via Cloudflare Pages Functions.","type":"backend","link":"./api/status","tag":"Backend API","added":"2026-12-01","hidden":false}
]
JSON_FIX

# 2) Backend: keep old handler as fallback, add KV real-time API on top
F='functions/api/[[path]].js'
if ! grep -q 'async function legacy' "$F"; then
sed -i 's/^export async function onRequest(/async function legacy(/' "$F"
cat >> "$F" <<'JS_API'

/* ================= v2: real-time storage on Cloudflare KV (binding name: HUB) ================= */
const bad = (m, s = 400) => Object.assign(new Error(m), { s });
const S2 = (v, n) => String(v ?? "").trim().slice(0, n);
function norm(list) {
  if (!Array.isArray(list)) throw bad("Invalid project list");
  const seen = new Set();
  return list.flat(5).filter(p => p && typeof p === "object").slice(0, 500).map((p, i) => {
    const title = S2(p.title, 80), link = S2(p.link, 300);
    if (!title) throw bad("A project has no name");
    if (!/^(\.\/|\/|https?:\/\/)/.test(link)) throw bad(`Bad link on "${title}" (use ./pages/x.html, /path or https://…)`);
    let id = S2(p.id, 60) || "p" + Date.now().toString(36) + i;
    while (seen.has(id)) id += "x"; seen.add(id);
    return { id, title, summary: S2(p.summary, 300), type: p.type === "backend" ? "backend" : "standalone", link,
      tag: S2(p.tag, 30) || "Idea", emoji: S2(p.emoji, 4), status: ["live", "beta", "draft"].includes(p.status) ? p.status : "live",
      pinned: !!p.pinned, added: S2(p.added, 10), hidden: !!p.hidden };
  });
}
const TXT = { siteTitle: 80, badge: 60, tagline: 200, kicker: 40, welcome: 14, welcomeSub: 120, footer: 120 };
function normS(s) {
  s = s && typeof s === "object" ? s : {}; const o = {};
  for (const k in TXT) if (S2(s[k], TXT[k])) o[k] = S2(s[k], TXT[k]);
  for (const k of ["primary", "dark", "accent"]) if (/^#[0-9a-fA-F]{6}$/.test(s[k] || "")) o[k] = s[k];
  o.intro = s.intro === "off" ? "off" : "on";
  return o;
}
async function seed({ request, env }) {
  try { return norm(await (await env.ASSETS.fetch(new URL("/projects.json", request.url))).json()); } catch (e) { return []; }
}
const shown = a => a.filter(p => !p.hidden && p.status !== "draft");

export async function onRequest(ctx) {
  const { request, env, params } = ctx, m = request.method, route = [].concat(params.path || []).join("/");
  if (!env.HUB) return legacy(ctx);
  if (m !== "GET") {
    const o = request.headers.get("origin");
    if (o && new URL(o).host !== new URL(request.url).host) return J({ error: "Bad origin" }, 403);
  }
  try {
    if (route === "public" && m === "GET") {
      const raw = await env.HUB.get("pub");
      return new Response(raw || JSON.stringify({ projects: shown(await seed(ctx)), settings: {}, v: "seed" }),
        { headers: { "content-type": "application/json; charset=utf-8", "cache-control": "public, max-age=5" } });
    }
    if (route === "hit" && m === "POST") {
      const { id } = await request.json().catch(() => ({}));
      if (typeof id === "string" && id && id.length <= 60) {
        const h = (await env.HUB.get("hits", "json")) || {};
        if (h[id] || Object.keys(h).length < 600) { h[id] = (h[id] || 0) + 1; await env.HUB.put("hits", JSON.stringify(h)); }
      }
      return new Response(null, { status: 204 });
    }
    if (route === "login" || route === "logout") return legacy(ctx);
    if (!env.ADMIN_PASSWORD) return J({ error: "ADMIN_PASSWORD is not set in Cloudflare" }, 503);
    if (!(await isAdmin(request, env))) return J({ error: "Unauthorized" }, 401);
    if (route === "me") return J({ ok: true, kv: true });
    const getD = async () => (await env.HUB.get("data", "json")) || { projects: await seed(ctx), settings: {} };
    if (route === "data" && m === "GET") {
      const d = await getD();
      return J({ projects: d.projects || [], settings: d.settings || {}, hits: (await env.HUB.get("hits", "json")) || {} });
    }
    if (route === "data" && m === "PUT") {
      const b = await request.json().catch(() => { throw bad("Bad request"); }), cur = await getD();
      const P = b.projects ? norm(b.projects) : cur.projects, S = b.settings ? normS(b.settings) : cur.settings || {};
      await Promise.all([
        env.HUB.put("data", JSON.stringify({ projects: P, settings: S })),
        env.HUB.put("pub", JSON.stringify({ projects: shown(P), settings: S, v: Date.now() }))
      ]);
      return J({ ok: true });
    }
    if (route === "page") {
      const slug = new URL(request.url).searchParams.get("slug") || "";
      if (!SLUG.test(slug)) throw bad("Bad page name (a-z, 0-9, dashes)");
      if (m === "GET") { const c = await env.HUB.get("page:" + slug); return c == null ? J({ error: "Page not found" }, 404) : J({ content: c }); }
      if (m === "DELETE") { await env.HUB.delete("page:" + slug); return J({ ok: true }); }
      if (m === "PUT") {
        const { content } = await request.json().catch(() => ({}));
        if (typeof content !== "string" || !content.trim() || content.length > 5e6) throw bad("HTML is empty or over 5 MB");
        await env.HUB.put("page:" + slug, content);
        return J({ ok: true, link: "/p/" + slug });
      }
    }
  } catch (e) { return J({ error: e.message }, e.s || 500); }
  return J({ error: "Not found" }, 404);
}
JS_API
fi

# 3) Serve pages hosted in KV at /p/<name> (instant, no redeploy)
cat > 'functions/p/[slug].js' <<'JS_PAGE'
export async function onRequest({ env, params }) {
  const h = env.HUB ? await env.HUB.get("page:" + params.slug) : null;
  if (h == null) return new Response("Page not found", { status: 404, headers: { "content-type": "text/plain; charset=utf-8" } });
  return new Response(h, { headers: { "content-type": "text/html; charset=utf-8", "cache-control": "public, max-age=10", "x-content-type-options": "nosniff" } });
}
JS_PAGE

# 4) Public site: live layer (dynamic tabs, settings, colours, polling, click counts)
cat > hub-live.js <<'JS_LIVE'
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
JS_LIVE
grep -q 'hub-live.js' index.html || {
  sed -i 's|^load().then(render);$|/* data is loaded live by hub-live.js */|' index.html
  sed -i 's|</body>|<script src="/hub-live.js"></script>\n</body>|' index.html
}

# 5) Admin panel (keeps your existing look; autosave, settings, page editor, backup)
if ! grep -q 'id="st"' admin.html; then
sed '/<\/style>/,$d' admin.html > /tmp/admin.new
cat >> /tmp/admin.new <<'ADMIN_BODY'
#st{font-family:var(--mono);font-size:.78rem;color:var(--soft)}
.sw{display:flex;gap:8px;margin-bottom:18px;flex-wrap:wrap}.sw .btn[aria-pressed=true]{background:var(--walnut);color:#fff}
textarea.code{font-family:var(--mono);font-size:.78rem;min-height:150px}
.chk{display:flex;align-items:center;gap:8px}.chk input{width:auto}
input[type=color]{padding:2px;height:42px}
</style>
</head>
<body>
<section id="login" hidden>
  <form class="box" id="login-form" autocomplete="on">
    <h1>Control Room</h1>
    <label>Password <input type="password" id="pw" autocomplete="current-password" required autofocus></label>
    <div class="err" id="login-err" role="alert"></div>
    <button class="btn pri" type="submit" id="login-btn">Enter</button>
  </form>
</section>
<main class="wrap" id="app" hidden>
  <div class="bar">
    <div><h1>Control Room</h1></div>
    <div>
      <span id="st">Loading…</span>
      <a class="btn" href="/" target="_blank" style="text-decoration:none">View site</a>
      <button class="btn" id="exp" type="button">Backup</button>
      <button class="btn" id="imp" type="button">Restore</button>
      <input type="file" id="impf" accept=".json" hidden>
      <button class="btn" id="logout" type="button">Log out</button>
    </div>
  </div>
  <div class="note" id="nokv" hidden><b>Real-time storage is not connected yet.</b> Cloudflare Dashboard &gt; Workers &amp; Pages &gt; ideas-hub &gt; Settings &gt; Bindings &gt; Add &gt; KV namespace. Variable name <b>HUB</b>, pick (or create) a namespace, save, then redeploy.</div>
  <div id="main" hidden>
    <div class="sw"><button class="btn" data-t="p" aria-pressed="true">Projects</button><button class="btn" data-t="s" aria-pressed="false">Site settings</button></div>
    <div id="tab-p">
      <section class="box">
        <h2 id="form-title">Add a project</h2>
        <form id="pform">
          <div class="fgrid">
            <label>Name <input id="f-title" required maxlength="80" placeholder="e.g. Game Zone"></label>
            <label>Category <input id="f-tag" list="tags" maxlength="30" value="Utility"><datalist id="tags"></datalist></label>
            <label>Icon (emoji, optional) <input id="f-emoji" maxlength="4" placeholder="🎮"></label>
            <label>Status <select id="f-status"><option value="live">Live</option><option value="beta">Beta (badge)</option><option value="draft">Draft (not public)</option></select></label>
            <label>Type <select id="f-type"><option value="standalone">Standalone page</option><option value="backend">Backend / server project</option></select></label>
            <label>Source <select id="f-src"><option value="page">Host an HTML page here (instant)</option><option value="link">Use an existing path or URL</option></select></label>
            <label class="full" id="w-file">Load .html file <input type="file" id="f-file" accept=".html,.htm,text/html"></label>
            <label class="full" id="w-html">Page HTML (paste or edit) <textarea class="code" id="f-html" spellcheck="false" placeholder="<!DOCTYPE html>…"></textarea></label>
            <label class="full" id="w-link" hidden>Path or URL <input id="f-link" maxlength="300" placeholder="./pages/game.html  or  https://my-api.example.com"></label>
            <label class="full">Short description <textarea id="f-sum" rows="2" maxlength="300" required></textarea></label>
            <label class="chk full"><input type="checkbox" id="f-pin"> Pin to top (featured)</label>
          </div>
          <div class="err" id="f-err" role="alert"></div>
          <div class="acts"><button class="btn pri" type="submit" id="f-go">Publish</button><button class="btn" type="button" id="f-cancel" hidden>Cancel edit</button></div>
        </form>
      </section>
      <section class="box">
        <h2>Your projects <span id="count" style="font-family:var(--mono);font-weight:500;color:var(--soft)"></span></h2>
        <label style="margin-bottom:14px"><input id="q" type="search" placeholder="Search your projects"></label>
        <ul id="list"></ul>
      </section>
    </div>
    <div id="tab-s" hidden>
      <section class="box">
        <h2>Site settings <span style="font-weight:400;font-size:.8rem">(saved instantly, blank = default)</span></h2>
        <div class="fgrid" id="sform"></div>
        <div class="acts"><button class="btn" type="button" id="s-reset">Reset to defaults</button></div>
      </section>
    </div>
  </div>
</main>
<script>
const $ = s => document.querySelector(s);
const esc = s => String(s).replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
const slugify = s => s.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 48);
let D = { projects: [], settings: {}, hits: {} }, editing = null, timer, saving = false, again = false, pending = false;
const FIELDS = [["siteTitle", "Site title", "Hosted Ideas & Apps"], ["badge", "Badge text", "☕ Idea Lab & Project Directory"], ["tagline", "Tagline", "Small useful ideas, shipped as standalone pages and full-stack builds."],
  ["kicker", "Welcome kicker", "Ideas & Live Builds"], ["welcome", "Welcome word (max 14)", "WELCOME"], ["welcomeSub", "Welcome sub-text", "Standalone tools & full-stack experiments in one place."],
  ["footer", "Footer text", "Hosted on Cloudflare Pages"], ["primary", "Primary colour", "#7a4a27", "color"], ["dark", "Dark colour", "#35200f", "color"], ["accent", "Accent colour", "#b9814c", "color"]];

async function api(path, opt = {}) {
  const r = await fetch("/api/" + path, { credentials: "same-origin", ...opt, headers: { "content-type": "application/json" } });
  let d = {}; try { d = await r.json(); } catch (e) { throw new Error("API not reachable (is KV bound and the site redeployed?)"); }
  if (!r.ok) throw Object.assign(new Error(d.error || "Error " + r.status), { status: r.status });
  return d;
}
const st = (m, badc) => { const e = $("#st"); e.textContent = m; e.style.color = badc ? "#a3261a" : ""; };
function toast(msg) { const t = document.createElement("div"); t.className = "toast"; t.textContent = msg; document.body.appendChild(t); setTimeout(() => t.remove(), 3200); }

/* ---------- autosave: every change goes live in about a second ---------- */
function queue() { pending = true; st("Saving…"); clearTimeout(timer); timer = setTimeout(flush, 700); }
async function flush() {
  if (saving) { again = true; return; }
  saving = true; pending = false;
  try { await api("data", { method: "PUT", body: JSON.stringify({ projects: D.projects, settings: D.settings }) }); st("All changes saved ✓ live now"); }
  catch (e) {
    if (e.status === 401) return location.reload();
    if (e.status && e.status < 500) st("Not saved: " + e.message, 1);
    else { st("Save failed, retrying…", 1); pending = true; timer = setTimeout(flush, 4000); }
  }
  saving = false; if (again) { again = false; queue(); }
}
window.addEventListener("beforeunload", e => { if (pending || saving) { e.preventDefault(); e.returnValue = ""; } });

/* ---------- session ---------- */
async function boot() {
  try {
    const me = await api("me"); $("#login").hidden = true; $("#app").hidden = false;
    if (!me.kv) return ($("#nokv").hidden = false);
    D = await api("data"); D.projects = D.projects || []; D.settings = D.settings || {}; D.hits = D.hits || {};
    $("#main").hidden = false; draw(); drawSettings(); syncSrc(); st("All changes saved ✓");
  } catch (e) { $("#login").hidden = false; $("#app").hidden = true; if (e.status !== 401) $("#login-err").textContent = e.message; }
}
$("#login-form").addEventListener("submit", async e => {
  e.preventDefault(); $("#login-err").textContent = ""; $("#login-btn").disabled = true;
  try { await api("login", { method: "POST", body: JSON.stringify({ password: $("#pw").value }) }); $("#pw").value = ""; await boot(); }
  catch (err) { $("#login-err").textContent = err.message; }
  $("#login-btn").disabled = false;
});
$("#logout").addEventListener("click", async () => { await api("logout", { method: "POST" }).catch(() => {}); location.reload(); });
document.querySelectorAll(".sw button").forEach(b => b.addEventListener("click", () => {
  document.querySelectorAll(".sw button").forEach(x => x.setAttribute("aria-pressed", x === b));
  $("#tab-p").hidden = b.dataset.t !== "p"; $("#tab-s").hidden = b.dataset.t !== "s";
}));

/* ---------- list ---------- */
function draw() {
  const q = $("#q").value.trim().toLowerCase();
  $("#count").textContent = `(${D.projects.length})`;
  $("#tags").innerHTML = [...new Set(D.projects.map(p => p.tag))].map(t => `<option value="${esc(t)}">`).join("");
  $("#list").innerHTML = D.projects.map((p, i) => ({ p, i })).filter(({ p }) => !q || `${p.title} ${p.tag} ${p.summary} ${p.link}`.toLowerCase().includes(q))
    .map(({ p, i }) => `<li class="row ${p.hidden || p.status === "draft" ? "off" : ""}">
      <div class="info"><b>${esc(p.emoji || "")} ${esc(p.title)}${p.pinned ? " ★" : ""}</b><small>${p.type} · ${p.status} · ${esc(p.tag)} · ${esc(p.link)} · ${D.hits[p.id] || 0} opens${p.hidden ? " · hidden" : ""}</small></div>
      <div class="ctl" data-i="${i}"><button data-a="up">Up</button><button data-a="down">Down</button><button data-a="pin">${p.pinned ? "Unpin" : "Pin"}</button>
      <button data-a="hide">${p.hidden ? "Show" : "Hide"}</button><button data-a="dup">Copy</button><button data-a="edit">Edit</button><button class="del" data-a="del">Delete</button></div></li>`).join("") || "<li>No projects found.</li>";
}
$("#q").addEventListener("input", draw);
$("#list").addEventListener("click", async e => {
  const b = e.target.closest("button[data-a]"); if (!b) return;
  const L = D.projects, i = +b.parentElement.dataset.i, a = b.dataset.a, p = L[i];
  if (a === "up" && i > 0) [L[i - 1], L[i]] = [L[i], L[i - 1]];
  else if (a === "down" && i < L.length - 1) [L[i + 1], L[i]] = [L[i], L[i + 1]];
  else if (a === "pin") p.pinned = !p.pinned;
  else if (a === "hide") p.hidden = !p.hidden;
  else if (a === "dup") L.splice(i + 1, 0, { ...p, id: p.id + "-copy-" + Date.now().toString(36), title: p.title + " (copy)", hidden: true });
  else if (a === "edit") return startEdit(i);
  else if (a === "del") {
    if (!confirm(`Delete "${p.title}" from the site?`)) return;
    const m = /^\/p\/([a-z0-9-]+)$/.exec(p.link);
    if (m && confirm(`Also delete the hosted page "${m[1]}"?`)) await api("page?slug=" + m[1], { method: "DELETE" }).catch(x => toast(x.message));
    L.splice(i, 1);
  } else return;
  draw(); queue();
});

/* ---------- form ---------- */
const syncSrc = () => { const pg = $("#f-src").value === "page"; $("#w-file").hidden = $("#w-html").hidden = !pg; $("#w-link").hidden = pg; };
$("#f-src").addEventListener("change", syncSrc);
$("#f-file").addEventListener("change", async e => {
  const f = e.target.files[0]; if (!f) return;
  $("#f-html").value = await f.text(); if (!$("#f-title").value) $("#f-title").value = f.name.replace(/\.html?$/i, "");
});
async function startEdit(i) {
  const p = D.projects[i]; editing = i; $("#form-title").textContent = "Edit project";
  $("#f-title").value = p.title; $("#f-tag").value = p.tag; $("#f-emoji").value = p.emoji || ""; $("#f-status").value = p.status || "live";
  $("#f-type").value = p.type; $("#f-sum").value = p.summary; $("#f-pin").checked = !!p.pinned; $("#f-link").value = p.link; $("#f-html").value = "";
  const m = /^\/p\/([a-z0-9-]+)$/.exec(p.link); $("#f-src").value = m ? "page" : "link"; syncSrc();
  $("#f-go").textContent = "Update"; $("#f-cancel").hidden = false; $("#pform").scrollIntoView({ behavior: "smooth", block: "center" });
  if (m) try { $("#f-html").value = (await api("page?slug=" + m[1])).content; } catch (e) { toast(e.message); }
}
function resetForm() {
  editing = null; $("#pform").reset(); $("#f-tag").value = "Utility"; syncSrc();
  $("#form-title").textContent = "Add a project"; $("#f-go").textContent = "Publish"; $("#f-cancel").hidden = true;
}
$("#f-cancel").addEventListener("click", resetForm);
$("#pform").addEventListener("submit", async e => {
  e.preventDefault(); const err = $("#f-err"); err.textContent = ""; $("#f-go").disabled = true;
  try {
    const title = $("#f-title").value.trim(), o = editing != null ? D.projects[editing] : {}; let link = $("#f-link").value.trim();
    if ($("#f-src").value === "page") {
      const html = $("#f-html").value; if (!html.trim()) throw new Error("Paste HTML or load a file");
      const m = /^\/p\/([a-z0-9-]+)$/.exec(o.link || ""), slug = m ? m[1] : slugify(title);
      if (!slug) throw new Error("Give the project a name using letters or numbers");
      if (!m && D.projects.some(p => p.link === "/p/" + slug) && !confirm(`Page "${slug}" already exists. Replace it?`)) throw new Error("Cancelled");
      st("Publishing page…"); link = (await api("page?slug=" + slug, { method: "PUT", body: JSON.stringify({ content: html }) })).link;
    } else if (!/^(\.\/|\/|https?:\/\/)/.test(link)) throw new Error("Use ./pages/x.html, /path or https://…");
    const entry = { id: o.id || (slugify(title) || "p") + "-" + Date.now().toString(36), title, summary: $("#f-sum").value.trim(), type: $("#f-type").value, link,
      tag: $("#f-tag").value.trim() || "Idea", emoji: $("#f-emoji").value.trim(), status: $("#f-status").value, pinned: $("#f-pin").checked,
      added: o.added || new Date().toISOString().slice(0, 10), hidden: !!o.hidden };
    if (editing != null) D.projects[editing] = entry; else D.projects.unshift(entry);
    resetForm(); draw(); queue();
  } catch (ex) { st(pending ? "Saving…" : "All changes saved ✓"); if (ex.message !== "Cancelled") err.textContent = ex.message; }
  $("#f-go").disabled = false;
});

/* ---------- settings ---------- */
function drawSettings() {
  $("#sform").innerHTML = FIELDS.map(([k, l, d, t]) => `<label class="${t ? "" : "full"}">${l}<input data-k="${k}" type="${t || "text"}" placeholder="${esc(d)}" value="${esc(D.settings[k] || (t ? d : ""))}"></label>`).join("")
    + `<label>Welcome animation<select data-k="intro"><option value="on">On</option><option value="off">Off (instant)</option></select></label>`;
  $("#sform [data-k=intro]").value = D.settings.intro === "off" ? "off" : "on";
}
$("#sform").addEventListener("input", e => { const k = e.target.dataset.k; if (k) { D.settings[k] = e.target.value; queue(); } });
$("#s-reset").addEventListener("click", () => { if (confirm("Reset all site settings to defaults?")) { D.settings = {}; drawSettings(); queue(); } });

/* ---------- backup / restore ---------- */
$("#exp").addEventListener("click", () => {
  const a = document.createElement("a"); a.download = "ideas-hub-backup-" + new Date().toISOString().slice(0, 10) + ".json";
  a.href = URL.createObjectURL(new Blob([JSON.stringify({ projects: D.projects, settings: D.settings }, null, 2)], { type: "application/json" })); a.click();
});
$("#imp").addEventListener("click", () => $("#impf").click());
$("#impf").addEventListener("change", async e => {
  try {
    const j = JSON.parse(await e.target.files[0].text()), pr = Array.isArray(j) ? j : j.projects;
    if (!Array.isArray(pr) || !confirm(`Replace everything with ${pr.flat(5).length} projects from this file?`)) return;
    D.projects = pr.flat(5); if (j.settings) D.settings = j.settings; draw(); drawSettings(); queue();
  } catch (x) { toast("Not a valid backup file"); }
  e.target.value = "";
});
boot();
</script>
</body>
</html>
ADMIN_BODY
cp /tmp/admin.new admin.html
fi

echo "Done. Now: git add -A && git commit -m 'v2 realtime' && git push"
