export async function onRequest({ env, params }) {
  const h = env.HUB ? await env.HUB.get("page:" + params.slug) : null;
  if (h == null) return new Response("Page not found", { status: 404, headers: { "content-type": "text/plain; charset=utf-8" } });
  return new Response(h, { headers: { "content-type": "text/html; charset=utf-8", "cache-control": "public, max-age=10", "x-content-type-options": "nosniff" } });
}
