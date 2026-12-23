// livekit-token: a short-lived LiveKit access token for one room.
//
// The app sends {kind, id} with the user's Supabase session. Whether that
// person may join is decided by public.livekit_grant(kind, id), called here
// AS THE USER (their JWT), so the database rules for lives and calls apply:
//   live_host  - their own live, while they have 100+ followers;
//   live_view  - a live they may see (privacy, hidden story/live, blocks);
//   call       - the caller from the start, the callee once they answered.
// {kind: "live_remove", id, user} takes somebody the host has blocked out of
// the host's own live; public.live_room_to_clear decides, again as the user.
// Secrets (LIVEKIT_API_KEY, LIVEKIT_API_SECRET) never leave this function.
// Responses never echo tokens of anyone else or any secret.
//
// {kind: "health"} with the project's secret key (dashboard "Test" > "Add
// secret key") asks LiveKit to list rooms with the stored key and secret and
// reports whether LiveKit accepted them, plus the cleaned LIVEKIT_URL (not a
// secret: every client gets it). Pasted values are trimmed of spaces, line
// breaks, quotes and a trailing slash, which a dashboard copy often adds.

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const KINDS = new Set(["live_host", "live_view", "call", "live_remove"]);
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

export interface LiveKitConfig {
  apiKey: string;
  apiSecret: string;
  url: string;
  /** Which values needed cleaning (spaces, line breaks, quotes, slash). */
  cleaned: { apiKey: boolean; apiSecret: boolean; url: boolean };
}

function clean(raw: string | undefined): string {
  let value = (raw ?? "").trim();
  if (value.length >= 2 && /^(["']).*\1$/s.test(value)) value = value.slice(1, -1).trim();
  return value;
}

/** Reads the three LIVEKIT_* values the way people paste them. */
export function readConfig(env: (name: string) => string | undefined): LiveKitConfig | null {
  const rawKey = env("LIVEKIT_API_KEY") ?? "";
  const rawSecret = env("LIVEKIT_API_SECRET") ?? "";
  const rawUrl = env("LIVEKIT_URL") ?? "";
  const apiKey = clean(rawKey);
  const apiSecret = clean(rawSecret);
  // A dashboard copy can bring a line break and the next line along; the URL
  // is the first part.
  let url = clean(rawUrl).split(/\s+/)[0].replace(/\/+$/, "");
  if (/^https:\/\//i.test(url)) url = "wss://" + url.slice(8);
  if (!apiKey || !apiSecret || /\s/.test(apiKey) || /\s/.test(apiSecret)) return null;
  if (!/^wss:\/\/[a-z0-9-]+(\.[a-z0-9-]+)+(:\d+)?$/i.test(url)) return null;
  return {
    apiKey, apiSecret, url,
    cleaned: { apiKey: apiKey !== rawKey, apiSecret: apiSecret !== rawSecret, url: url !== rawUrl },
  };
}

/** What is wrong with the stored values, without revealing any secret. */
export function describeConfig(env: (name: string) => string | undefined) {
  const key = clean(env("LIVEKIT_API_KEY"));
  const secret = clean(env("LIVEKIT_API_SECRET"));
  const url = clean(env("LIVEKIT_URL")).replace(/\/+$/, "");
  const scheme = (/^([a-z]+):\/\//i.exec(url)?.[1] ?? "none").toLowerCase();
  const rest = url.replace(/^[a-z]+:\/\//i, "");
  const host = rest.split(/[/?#]/)[0];
  const hostOk = /^[a-z0-9-]+(\.[a-z0-9-]+)+(:\d+)?$/i.test(host);
  return {
    url: {
      present: url !== "", scheme, whitespaceInside: /\s/.test(url),
      hasPath: rest.length > host.length, hostLooksValid: hostOk,
      // A host is not a secret (every client receives it); only shown when it is LiveKit's.
      host: hostOk && /\.livekit\.cloud(:\d+)?$/i.test(host) ? host : undefined,
      firstPartUsable: readConfig((name) => name === "LIVEKIT_URL" ? url : "x") !== null,
    },
    apiKey: { present: key !== "", length: key.length, startsWithAPI: key.startsWith("API"), whitespaceInside: /\s/.test(key) },
    apiSecret: { present: secret !== "", length: secret.length, whitespaceInside: /\s/.test(secret) },
  };
}

export interface Dependencies {
  config(): LiveKitConfig | null;
  /** describeConfig() of the stored values, for the health check. */
  shape(): ReturnType<typeof describeConfig>;
  /** livekit_grant(kind, id) with the caller's Authorization header. */
  grant(authorization: string, kind: string, id: string): Promise<Grant | null>;
  /** live_room_to_clear(id, user): the room, or null when it is not theirs to clear. */
  roomToClear(authorization: string, id: string, user: string): Promise<string | null>;
  now(): number; // seconds
  /** True when the request carries this project's secret (service) key. */
  isProjectAdmin(req: Request): boolean;
  /** Asks LiveKit's RoomService to list rooms with a server token. */
  probe(config: LiveKitConfig, token: string): Promise<{ status: number; message: string }>;
  /** LiveKit's RoomService.RemoveParticipant; its HTTP status. */
  remove(config: LiveKitConfig, token: string, room: string, identity: string): Promise<number>;
}

async function health(req: Request, deps: Dependencies): Promise<Response> {
  if (!deps.isProjectAdmin(req)) return json({ error: "not_allowed" }, 403);
  const config = deps.config();
  if (!config) return json({ configured: false, shape: deps.shape() });
  const now = deps.now();
  const token = await signToken({
    iss: config.apiKey, sub: "night-owl-health", nbf: now - 10, exp: now + 60,
    video: { roomList: true },
  }, config.apiSecret);
  let livekit: { status: number; message: string };
  try {
    livekit = await deps.probe(config, token);
  } catch (error) {
    livekit = { status: 0, message: String(error).slice(0, 160) };
  }
  return json({ configured: true, url: config.url, cleaned: config.cleaned, livekit });
}

async function removeViewer(authorization: string, id: string, user: string,
  config: LiveKitConfig, deps: Dependencies): Promise<Response> {
  try {
    const room = await deps.roomToClear(authorization, id, user);
    if (!room) return json({ error: "not_allowed" }, 403);
    const now = deps.now();
    const token = await signToken({
      iss: config.apiKey, sub: "night-owl-remove", nbf: now - 10, exp: now + 60,
      video: { roomAdmin: true, room },
    }, config.apiSecret);
    const status = await deps.remove(config, token, room, user);
    // 404: they had left already.
    return status === 200 || status === 404 ? json({ removed: true }) : json({ error: "unavailable" }, 502);
  } catch {
    return json({ error: "unavailable" }, 502);
  }
}

export async function handle(req: Request, deps: Dependencies): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  const authorization = req.headers.get("Authorization") ?? "";
  if (!/^Bearer \S+$/.test(authorization) && !req.headers.get("apikey")) {
    return json({ error: "sign_in_required" }, 401);
  }
  let kind: unknown, id: unknown, user: unknown;
  try {
    const text = await req.text();
    if (text.length > 1024) return json({ error: "bad_request" }, 400);
    ({ kind, id, user } = JSON.parse(text));
  } catch {
    return json({ error: "bad_request" }, 400);
  }
  if (kind === "health") return await health(req, deps);
  if (!/^Bearer \S+$/.test(authorization)) return json({ error: "sign_in_required" }, 401);
  if (typeof kind !== "string" || !KINDS.has(kind) || typeof id !== "string" || !UUID.test(id)) {
    return json({ error: "bad_request" }, 400);
  }
  const config = deps.config();
  if (!config) return json({ error: "not_configured" }, 503);
  if (kind === "live_remove") {
    if (typeof user !== "string" || !UUID.test(user)) return json({ error: "bad_request" }, 400);
    return await removeViewer(authorization, id, user, config, deps);
  }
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

/** One database function, called as the user. Null when it refuses. */
async function ask(authorization: string, name: string, args: Record<string, string>): Promise<unknown> {
  const response = await fetch(`${Deno.env.get("SUPABASE_URL") ?? ""}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: { apikey: Deno.env.get("SUPABASE_ANON_KEY") ?? "", Authorization: authorization, "Content-Type": "application/json" },
    body: JSON.stringify(args),
    signal: AbortSignal.timeout(10000),
  });
  if (response.status >= 500) throw new Error("database unavailable");
  return response.ok ? await response.json() : null;
}

/** One question to LiveKit's RoomService. */
const roomService = (config: LiveKitConfig, token: string, method: string, body: Record<string, string>) =>
  fetch(`https://${config.url.slice("wss://".length)}/twirp/livekit.RoomService/${method}`, {
    method: "POST",
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(10000),
  });

export const liveDependencies: Dependencies = {
  config() {
    return readConfig((name) => Deno.env.get(name));
  },
  shape() {
    return describeConfig((name) => Deno.env.get(name));
  },
  grant: async (authorization, kind, id) =>
    await ask(authorization, "livekit_grant", { p_kind: kind, p_id: id }) as Grant | null,
  roomToClear: async (authorization, id, user) =>
    await ask(authorization, "live_room_to_clear", { p_id: id, p_user: user }) as string | null,
  now: () => Math.floor(Date.now() / 1000),
  isProjectAdmin(req) {
    const keys = new Set<string>();
    const legacy = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (legacy) keys.add(legacy);
    try {
      const named = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}");
      for (const value of Object.values(named)) if (typeof value === "string" && value) keys.add(value);
    } catch { /* no new-style keys */ }
    const bearer = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/, "");
    const apikey = req.headers.get("apikey") ?? "";
    return [bearer, apikey].some((value) => value !== "" && keys.has(value));
  },
  async probe(config, token) {
    const response = await roomService(config, token, "ListRooms", {});
    const text = await response.text();
    return { status: response.status, message: response.ok ? "ok" : text.slice(0, 160) };
  },
  async remove(config, token, room, identity) {
    const response = await roomService(config, token, "RemoveParticipant", { room, identity });
    await response.body?.cancel();
    return response.status;
  },
};
