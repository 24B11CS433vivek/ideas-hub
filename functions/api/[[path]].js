// Ideas Hub admin API (Cloudflare Pages Function).
// The public site is 100% static. Only /admin talks to this file.
// Env vars (Cloudflare > Pages > Settings > Variables and Secrets):
//   ADMIN_PASSWORD (secret)  GH_TOKEN (secret)  GH_REPO ("user/repo")  GH_BRANCH (optional, default "main")

const enc = new TextEncoder();
const COOKIE = "hub_s", TTL = 12 * 3600;
const J = (obj, status = 200, headers = {}) => new Response(JSON.stringify(obj), {
  status, headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", ...headers }
});
const sleep = ms => new Promise(r => setTimeout(r, ms));

/* ---------- auth: HMAC-signed session cookie, no storage needed ---------- */
const b64u = buf => btoa(String.fromCharCode(...new Uint8Array(buf))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
async function hmac(key, msg) {
  const k = await crypto.subtle.importKey("raw", enc.encode(key), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return b64u(await crypto.subtle.sign("HMAC", k, enc.encode(msg)));
}
async function same(a, b) { // constant-time compare via HMAC digests
  const [x, y] = await Promise.all([hmac("cmp", a), hmac("cmp", b)]);
  let d = x.length ^ y.length;
  for (let i = 0; i < x.length; i++) d |= x.charCodeAt(i) ^ y.charCodeAt(i);
  return d === 0;
}
const sessKey = env => env.ADMIN_PASSWORD + "|hub-session"; // changing the password logs everyone out
async function makeToken(env) {
  const exp = String(Math.floor(Date.now() / 1000) + TTL);
  return exp + "." + await hmac(sessKey(env), exp);
}
async function isAdmin(request, env) {
  const m = (request.headers.get("cookie") || "").match(/(?:^|;\s*)hub_s=([^;]+)/);
  if (!m) return false;
  const [exp, sig] = m[1].split(".");
  if (!exp || !sig || +exp < Date.now() / 1000) return false;
  return same(sig, await hmac(sessKey(env), exp));
}
const cookie = (v, age) => `${COOKIE}=${v}; HttpOnly; Secure; SameSite=Strict; Path=/; Max-Age=${age}`;

/* ---------- GitHub contents API ---------- */
const branch = env => env.GH_BRANCH || "main";
const ghUrl = (env, p) => `https://api.github.com/repos/${env.GH_REPO}/contents/${p}`;
const ghHead = env => ({
  Authorization: `Bearer ${env.GH_TOKEN}`, Accept: "application/vnd.github+json",
  "User-Agent": "ideas-hub-admin", "X-GitHub-Api-Version": "2022-11-28"
});
async function ghGet(env, p) {
  const r = await fetch(`${ghUrl(env, p)}?ref=${branch(env)}`, { headers: ghHead(env) });
  if (r.status === 404) return null;
  if (!r.ok) throw new Error("GitHub " + r.status + " (check GH_TOKEN / GH_REPO)");
  return r.json();
}
async function ghPut(env, p, b64, message) {
  const cur = await ghGet(env, p);
  const r = await fetch(ghUrl(env, p), {
    method: "PUT", headers: { ...ghHead(env), "content-type": "application/json" },
    body: JSON.stringify({ message, content: b64, branch: branch(env), ...(cur && !Array.isArray(cur) ? { sha: cur.sha } : {}) })
  });
  if (!r.ok) throw new Error("GitHub " + r.status + " " + (await r.text()).slice(0, 160));
}
async function ghDel(env, p, message) {
  const cur = await ghGet(env, p);
  if (!cur || Array.isArray(cur)) return;
  const r = await fetch(ghUrl(env, p), {
    method: "DELETE", headers: { ...ghHead(env), "content-type": "application/json" },
    body: JSON.stringify({ message, sha: cur.sha, branch: branch(env) })
  });
  if (!r.ok) throw new Error("GitHub " + r.status);
}
const textToB64 = s => {
  const bytes = enc.encode(s); let bin = "";
  for (let i = 0; i < bytes.length; i += 8192) bin += String.fromCharCode(...bytes.subarray(i, i + 8192));
  return btoa(bin);
};
const b64ToText = b => new TextDecoder().decode(Uint8Array.from(atob(b.replace(/\s/g, "")), c => c.charCodeAt(0)));

/* ---------- validation ---------- */
function clean(list) {
  if (!Array.isArray(list) || list.length > 300) throw new Error("Invalid project list");
  const s = (v, n) => String(v ?? "").trim().slice(0, n);
  return list.map((p, i) => {
    const title = s(p.title, 80), link = s(p.link, 300);
    if (!title) throw new Error("A project has no name");
    if (!/^(\.\/|\/|https?:\/\/)/.test(link)) throw new Error(`Bad link on "${title}" (use ./pages/x.html, /path or https://…)`);
    return {
      id: s(p.id, 60) || "p" + Date.now() + i, title, summary: s(p.summary, 300),
      type: p.type === "backend" ? "backend" : "standalone", link,
      tag: s(p.tag, 30) || "Idea", added: s(p.added, 10), hidden: !!p.hidden
    };
  });
}
const SLUG = /^[a-z0-9][a-z0-9-]{0,48}$/;

async function legacy({ request, env, params }) {
  const route = [].concat(params.path || []).join("/");
  const method = request.method;
  if (!env.ADMIN_PASSWORD) return J({ error: "ADMIN_PASSWORD is not set in Cloudflare" }, 503);

  if (method !== "GET") { // CSRF guard on top of SameSite=Strict
    const o = request.headers.get("origin");
    if (o && new URL(o).host !== new URL(request.url).host) return J({ error: "Bad origin" }, 403);
  }

  if (route === "login" && method === "POST") {
    await sleep(700); // slows brute force; add a Cloudflare rate-limit rule for /api/login too
    const { password = "" } = await request.json().catch(() => ({}));
    if (!(await same(String(password), env.ADMIN_PASSWORD))) return J({ error: "Wrong password" }, 401);
    return J({ ok: true }, 200, { "set-cookie": cookie(await makeToken(env), TTL) });
  }
  if (route === "logout") return J({ ok: true }, 200, { "set-cookie": cookie("", 0) });
  if (!(await isAdmin(request, env))) return J({ error: "Unauthorized" }, 401);
  if (route === "me") return J({ ok: true, github: !!(env.GH_TOKEN && env.GH_REPO) });
  if (!env.GH_TOKEN || !env.GH_REPO) return J({ error: "github-not-configured" }, 501);

  try {
    if (route === "projects" && method === "GET") {
      const f = await ghGet(env, "projects.json");
      return J({ projects: f ? JSON.parse(b64ToText(f.content)) : [] });
    }
    if (route === "projects" && method === "PUT") {
      const { projects } = await request.json();
      await ghPut(env, "projects.json", textToB64(JSON.stringify(clean(projects), null, 2) + "\n"), "hub: update projects");
      return J({ ok: true });
    }
    if (route === "upload" && method === "POST") {
      const { slug, content } = await request.json();
      if (!SLUG.test(slug || "")) return J({ error: "Bad file name (a-z, 0-9, dashes)" }, 400);
      if (typeof content !== "string" || content.length > 7_000_000) return J({ error: "File too large (max ~5 MB)" }, 400);
      await ghPut(env, `pages/${slug}.html`, content, `hub: upload pages/${slug}.html`);
      return J({ ok: true, link: `./pages/${slug}.html` });
    }
    if (route === "page" && method === "DELETE") {
      const slug = new URL(request.url).searchParams.get("slug") || "";
      if (!SLUG.test(slug)) return J({ error: "Bad file name" }, 400);
      await ghDel(env, `pages/${slug}.html`, `hub: remove pages/${slug}.html`);
      return J({ ok: true });
    }
  } catch (e) { return J({ error: e.message }, 502); }
  return J({ error: "Not found" }, 404);
}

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
