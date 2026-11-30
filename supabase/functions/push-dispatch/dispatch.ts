// push-dispatch: sends one APNs alert for a new message or notification.
//
// Called by the push_dispatch_enqueue() trigger through pg_net with only
// {kind, id}. All decisions (once-only claim, freshness, rate limit, blocks,
// bans, request privacy, alert text, recipient tokens) happen inside the
// service-role-only SQL function public.push_claim, so a repeated or forged
// call can never produce a second or different push. Gateway JWT checks are
// off for this function only (see supabase/config.toml); the trigger has no
// user session. Responses never echo tokens or message text.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.118.0";
import { ApnsClient, apnsConfiguration, type ApnsEnvironment, tokenIsGone } from "./apns.ts";

export interface Claim {
  title: string;
  body: string;
  route: string;
  thread: string;
  tokens: { token: string; environment: ApnsEnvironment }[];
}

export interface Dependencies {
  claim(kind: string, id: string): Promise<Claim | null>;
  dropToken(token: string): Promise<void>;
  send(token: string, environment: ApnsEnvironment, payload: unknown): ReturnType<ApnsClient["send"]>;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ROUTE = /^\/(dm|post|creator)\/[0-9a-f-]{36}$|^\/notifications$/;

export function json(body: Record<string, unknown>, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

export function apnsPayload(claim: Claim) {
  return {
    aps: {
      alert: { title: claim.title.slice(0, 80), body: claim.body.slice(0, 200) },
      // Copied into Library/Sounds by the app on launch (AppDelegate.swift).
      sound: "night_owl_chime.wav",
      "thread-id": claim.thread.slice(0, 120),
    },
    route: ROUTE.test(claim.route) ? claim.route : "/notifications",
  };
}

export async function handle(req: Request, deps: Dependencies): Promise<Response> {
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  const length = req.headers.get("Content-Length");
  if (length !== null && (!/^\d+$/.test(length) || Number(length) > 1024)) {
    return json({ error: "invalid_request" }, 400);
  }
  let input: Record<string, unknown>;
  try {
    const text = await req.text();
    if (text.length > 1024) return json({ error: "invalid_request" }, 400);
    input = JSON.parse(text);
  } catch {
    return json({ error: "invalid_request" }, 400);
  }
  const kind = input?.kind;
  const id = input?.id;
  if ((kind !== "message" && kind !== "notification") || typeof id !== "string" || !UUID.test(id)) {
    return json({ error: "invalid_request" }, 400);
  }

  // The caller is unauthenticated (database trigger), so every accepted
  // request gets the same answer: nothing about devices or delivery leaks.
  const accepted = () => json({}, 202);
  const claim = await deps.claim(kind, id);
  if (!claim || !Array.isArray(claim.tokens) || claim.tokens.length === 0) return accepted();

  const payload = apnsPayload(claim);
  await Promise.all(claim.tokens.slice(0, 10).map(async ({ token, environment }) => {
    try {
      const result = await deps.send(token, environment, payload);
      if (result.status !== 200 && tokenIsGone(result)) await deps.dropToken(token);
    } catch {
      // One unreachable device must not stop the others.
    }
  }));
  return accepted();
}

export function liveDependencies(): Dependencies {
  const url = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const db = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const apns = new ApnsClient(apnsConfiguration((name) => Deno.env.get(name)));
  return {
    async claim(kind, id) {
      const { data, error } = await db.rpc("push_claim", { p_kind: kind, p_id: id });
      if (error) throw new Error("claim_failed");
      return (data as Claim | null) ?? null;
    },
    async dropToken(token) {
      await db.rpc("push_drop_token", { p_token: token });
    },
    send: (token, environment, payload) => apns.send(token, environment, payload),
  };
}
