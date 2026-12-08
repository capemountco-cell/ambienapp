import { createFileRoute } from "@tanstack/react-router";

// Same-origin proxy to Musie's Supabase Edge Functions, so the browser needs no CORS. The
// functions hold the OpenAI and YouTube keys; the browser only ever has its anonymous device token.
const FUNCTIONS = "https://qxicmbqqyedtggaowvrr.supabase.co/functions/v1";

async function forward({ request, params }: { request: Request; params: { _splat?: string } }) {
  const path = "/" + (params._splat ?? "");
  const fn = path.startsWith("/friends") || path === "/now-playing" ? "musie-friends" : "musie-api";
  const url = new URL(request.url);
  const headers = new Headers({ accept: "application/json" });
  const token = request.headers.get("x-musie-token");
  if (token) headers.set("x-musie-token", token);
  const ip = request.headers.get("cf-connecting-ip") ?? request.headers.get("x-forwarded-for")?.split(",")[0]?.trim();
  if (ip) headers.set("x-forwarded-for", ip);
  const hasBody = request.method !== "GET" && request.method !== "HEAD";
  if (hasBody) headers.set("content-type", "application/json");
  const upstream = await fetch(`${FUNCTIONS}/${fn}${path}${url.search}`, {
    method: request.method,
    headers,
    body: hasBody ? await request.text() : null,
  });
  return new Response(upstream.body, {
    status: upstream.status,
    headers: { "content-type": upstream.headers.get("content-type") ?? "application/json", "cache-control": "no-store" },
  });
}

export const Route = createFileRoute("/api/musie/$")({
  server: { handlers: { GET: forward, POST: forward, DELETE: forward } },
});
