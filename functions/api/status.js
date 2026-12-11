export async function onRequest(context) {
  const payload = {
    ok: true,
    service: "Ideas & Projects Hub Edge API",
    timestamp: new Date().toISOString(),
    colo: context.request.cf?.colo || "EDGE",
    message: "Cloudflare Pages Function is live and connected!"
  };

  return new Response(JSON.stringify(payload, null, 2), {
    headers: {
      "content-type": "application/json; charset=UTF-8",
      "access-control-allow-origin": "*"
    }
  });
}
