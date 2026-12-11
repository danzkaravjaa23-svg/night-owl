// livekit-token: a short-lived LiveKit access token for one room.
//
// The app sends {kind, id} with the user's Supabase session. Whether that
// person may join is decided by public.livekit_grant(kind, id), called here
// AS THE USER (their JWT), so the database rules for lives and calls apply:
//   live_host  - their own live, while they have 100+ followers;
//   live_view  - a live they may see (privacy, hidden story/live, blocks);
//   call       - the caller from the start, the callee once they answered.
// Secrets (LIVEKIT_API_KEY, LIVEKIT_API_SECRET) never leave this function.
// Responses never echo tokens of anyone else or any secret.

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const KINDS = new Set(["live_host", "live_view", "call"]);
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function json(body: Record<string, unknown>, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

function base64url(bytes: Uint8Array): string {
  let text = "";
  for (const b of bytes) text += String.fromCharCode(b);
  return btoa(text).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/** HS256 JWT, as LiveKit's server SDKs make it. */
export async function signToken(claims: Record<string, unknown>, secret: string): Promise<string> {
  const encoder = new TextEncoder();
  const head = base64url(encoder.encode(JSON.stringify({ alg: "HS256", typ: "JWT" })));
  const body = base64url(encoder.encode(JSON.stringify(claims)));
  const key = await crypto.subtle.importKey(
    "raw", encoder.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signature = await crypto.subtle.sign("HMAC", key, encoder.encode(`${head}.${body}`));
  return `${head}.${body}.${base64url(new Uint8Array(signature))}`;
}

export interface Grant {
  room: string;
  publish: boolean;
  identity: string;
  name: string;
}

export interface Dependencies {
  config(): { apiKey: string; apiSecret: string; url: string } | null;
  /** livekit_grant(kind, id) with the caller's Authorization header. */
  grant(authorization: string, kind: string, id: string): Promise<Grant | null>;
  now(): number; // seconds
}

export async function handle(req: Request, deps: Dependencies): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  const authorization = req.headers.get("Authorization") ?? "";
  if (!/^Bearer \S+$/.test(authorization)) return json({ error: "sign_in_required" }, 401);
  let kind: unknown, id: unknown;
  try {
    const text = await req.text();
    if (text.length > 1024) return json({ error: "bad_request" }, 400);
    ({ kind, id } = JSON.parse(text));
  } catch {
    return json({ error: "bad_request" }, 400);
  }
  if (typeof kind !== "string" || !KINDS.has(kind) || typeof id !== "string" || !UUID.test(id)) {
    return json({ error: "bad_request" }, 400);
  }
  const config = deps.config();
  if (!config) return json({ error: "not_configured" }, 503);
  let grant: Grant | null;
  try {
    grant = await deps.grant(authorization, kind, id);
  } catch {
    return json({ error: "unavailable" }, 502);
  }
  if (!grant || typeof grant.room !== "string" || !grant.room) return json({ error: "not_allowed" }, 403);
  const now = deps.now();
  const ttl = kind === "call" ? 2 * 3600 : 4 * 3600;
  const token = await signToken({
    iss: config.apiKey,
    sub: grant.identity,
    name: grant.name,
    nbf: now - 10,
    exp: now + ttl,
    video: {
      room: grant.room,
      roomJoin: true,
      canPublish: grant.publish === true,
      canPublishData: true,
      canSubscribe: true,
    },
  }, config.apiSecret);
  return json({ url: config.url, token, room: grant.room });
}

export const liveDependencies: Dependencies = {
  config() {
    const apiKey = Deno.env.get("LIVEKIT_API_KEY") ?? "";
    const apiSecret = Deno.env.get("LIVEKIT_API_SECRET") ?? "";
    const url = Deno.env.get("LIVEKIT_URL") ?? "";
    if (!apiKey || !apiSecret || !/^wss:\/\/[^\s/]+/.test(url)) return null;
    return { apiKey, apiSecret, url };
  },
  async grant(authorization, kind, id) {
    const base = Deno.env.get("SUPABASE_URL") ?? "";
    const anon = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
    const response = await fetch(`${base}/rest/v1/rpc/livekit_grant`, {
      method: "POST",
      headers: { apikey: anon, Authorization: authorization, "Content-Type": "application/json" },
      body: JSON.stringify({ p_kind: kind, p_id: id }),
      signal: AbortSignal.timeout(10000),
    });
    if (response.status >= 500) throw new Error("database unavailable");
    if (!response.ok) return null;
    return await response.json() as Grant;
  },
  now: () => Math.floor(Date.now() / 1000),
};
