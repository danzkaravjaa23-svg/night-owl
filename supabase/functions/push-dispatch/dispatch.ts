// push-dispatch: sends one APNs alert for a new message, notification or
// self-test, and for a ringing call also a PushKit VoIP push to the phones
// that ring calls through CallKit (build 16+; those phones get no alert).
//
// Called by the push_dispatch_enqueue() trigger through pg_net with only
// {kind, id}. All decisions (once-only claim, freshness, rate limit, blocks,
// bans, request privacy, alert text, recipient tokens) happen inside the
// service-role-only SQL function public.push_claim, so a repeated or forged
// call can never produce a second or different push. Gateway JWT checks are
// off for this function only (see supabase/config.toml); the trigger has no
// user session. Responses never echo tokens or message text.
//
// Apple's answer for every device is written to admin_private.push_log
// through public.push_record (status, reason, last 6 token characters) and
// printed as one JSON line, so delivery can be verified. The HTTP answer to
// the unauthenticated caller stays a constant 202 {}.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.118.0";
import {
  ApnsClient,
  apnsConfiguration,
  ApnsConfigurationError,
  type ApnsEnvironment,
  type ApnsResult,
  type PushType,
  tokenIsGone,
} from "./apns.ts";

export interface Claim {
  title: string;
  body: string;
  route: string;
  thread: string;
  /**
   * [reply] is this phone's ticket for one answer on the notice itself,
   * [badge] the number for the app's icon there.
   */
  tokens: { token: string; environment: ApnsEnvironment; reply?: string | null; badge?: number | null }[];
  /** VoIP tokens for a call that still rings (with [call]). */
  voip?: { token: string; environment: ApnsEnvironment }[];
  call?: { id: string; caller: string; caller_id: string; video: boolean } | null;
}

/** What happened for one device. Never contains the token or any text. */
export interface DeviceResult {
  tail: string; // last 6 hex characters of the device token
  environment: ApnsEnvironment;
  status: number; // Apple's HTTP status; 0 = nothing reached Apple
  reason?: string; // Apple's reason, or "network" | "timeout" | "key"
  attempts: number;
}

export interface Dependencies {
  claim(kind: string, id: string): Promise<Claim | null>;
  dropToken(token: string): Promise<void>;
  send(
    token: string,
    environment: ApnsEnvironment,
    payload: unknown,
    pushType?: PushType,
  ): ReturnType<ApnsClient["send"]>;
  record(kind: string, id: string, results: DeviceResult[]): Promise<void>;
  /** Forget the cached provider token (Apple answered ExpiredProviderToken). */
  renewProviderToken?(): void | Promise<void>;
  wait?(milliseconds: number): Promise<void>;
  log?(line: string): void;
}

const KINDS = new Set(["message", "notification", "test", "group_message"]);
/** One person has 10 phones at most; a group message goes to all its members. */
const MAX_GROUP_PHONES = 200;
const RETRY_DELAY_MS = 500;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ROUTE = /^\/(dm|post|creator|group)\/[0-9a-f-]{36}$|^\/notifications$/;

export function json(body: Record<string, unknown>, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

/** With [reply], iOS offers to answer on the notice (AppDelegate.swift). */
export function apnsPayload(claim: Claim, reply?: string | null, badge?: number | null) {
  const answerable = typeof reply === "string" && UUID.test(reply);
  return {
    aps: {
      alert: { title: claim.title.slice(0, 80), body: claim.body.slice(0, 200) },
      // Copied into Library/Sounds by the app on launch (AppDelegate.swift).
      sound: "night_owl_chime.wav",
      "thread-id": claim.thread.slice(0, 120),
      ...(answerable ? { category: "NIGHT_OWL_MESSAGE" } : {}),
      ...(Number.isInteger(badge) && badge! >= 0 ? { badge } : {}),
    },
    ...(answerable ? { reply } : {}),
    route: ROUTE.test(claim.route) ? claim.route : "/notifications",
  };
}

/** What the app's CallKit side reads (ios/Runner/AppDelegate.swift). */
export function voipPayload(call: NonNullable<Claim["call"]>) {
  return {
    call: {
      id: call.id,
      caller: String(call.caller ?? "").slice(0, 60),
      caller_id: call.caller_id,
      video: call.video === true,
    },
  };
}

function callOf(claim: Claim): NonNullable<Claim["call"]> | null {
  const call = claim.call;
  if (!call || typeof call !== "object") return null;
  if (typeof call.id !== "string" || !UUID.test(call.id)) return null;
  if (typeof call.caller_id !== "string" || !UUID.test(call.caller_id)) return null;
  return call;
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
  if (typeof kind !== "string" || !KINDS.has(kind) || typeof id !== "string" || !UUID.test(id)) {
    return json({ error: "invalid_request" }, 400);
  }

  // The caller is unauthenticated (database trigger), so every accepted
  // request gets the same answer: nothing about devices or delivery leaks.
  const accepted = () => json({}, 202);
  const log = (entry: Record<string, unknown>) => {
    try {
      deps.log?.(JSON.stringify({ fn: "push-dispatch", kind, id, ...entry }));
    } catch {
      // Logging is best effort.
    }
  };
  const claim = await deps.claim(kind, id);
  const alerts = claim && Array.isArray(claim.tokens) ? claim.tokens : [];
  const call = claim ? callOf(claim) : null;
  const voips = claim && call && Array.isArray(claim.voip) ? claim.voip : [];
  if (!claim || (alerts.length === 0 && voips.length === 0)) {
    // Not claimed, or claimed and skipped: push_claim logs the skip reason.
    log({ claimed: false });
    return accepted();
  }

  const callPayload = call ? voipPayload(call) : null;
  // VoIP results first: the log keeps 10 rows per push, and the call matters most.
  const results = await Promise.all([
    ...voips.slice(0, 5).map(async ({ token, environment }) => {
      const result = await deliver(deps, token, environment, callPayload, "voip");
      return { ...result, reason: `voip_${result.reason ?? "ok"}`.slice(0, 64) };
    }),
    ...alerts.slice(0, kind === "group_message" ? MAX_GROUP_PHONES : 10).map(({ token, environment, reply, badge }) =>
      deliver(deps, token, environment, apnsPayload(claim, reply, badge))
    ),
  ]);
  let recorded = true;
  try {
    await deps.record(kind, id, results);
  } catch {
    recorded = false; // The push itself is not affected.
  }
  log({ claimed: true, recorded, results });
  return accepted();
}

/** Why nothing reached Apple, from the error type only (never its text). */
function failureReason(error: unknown): string {
  const name = error instanceof Error ? error.name : "";
  if (name === "TimeoutError" || name === "AbortError") return "timeout";
  if (error instanceof ApnsConfigurationError || name === "DataError" || name === "InvalidCharacterError" ||
    name === "OperationError") {
    return "key"; // APNS_PRIVATE_KEY could not be parsed or used for signing
  }
  return "network";
}

/** Only failures that a second try can fix: never a 400, 410 or a bad key. */
function retryable(result: ApnsResult): boolean {
  if (result.status === 0) return result.reason !== "key";
  if (result.status === 429 || result.status >= 500) return true;
  return result.status === 403 && result.reason === "ExpiredProviderToken";
}

const sleep = (milliseconds: number) => new Promise<void>((resolve) => setTimeout(resolve, milliseconds));

/** One device: at most two attempts; one unreachable device never stops the others. */
async function deliver(
  deps: Dependencies,
  token: string,
  environment: ApnsEnvironment,
  payload: unknown,
  pushType: PushType = "alert",
): Promise<DeviceResult> {
  let last: ApnsResult = { status: 0, reason: "network" };
  let attempts = 0;
  while (attempts < 2) {
    attempts++;
    try {
      last = await deps.send(token, environment, payload, pushType);
    } catch (error) {
      last = { status: 0, reason: failureReason(error) };
    }
    if (attempts === 2 || !retryable(last)) break;
    if (last.status === 403) await deps.renewProviderToken?.();
    await (deps.wait ?? sleep)(RETRY_DELAY_MS);
  }
  if (last.status !== 200 && tokenIsGone(last)) {
    try {
      await deps.dropToken(token);
    } catch {
      // Apple will say so again on the next push.
    }
  }
  const tail = /^[0-9a-f]{6,}$/.test(token) ? token.slice(-6) : "";
  return { tail, environment, status: last.status, reason: last.reason, attempts };
}

export function liveDependencies(): Dependencies {
  const url = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const db = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const config = apnsConfiguration((name) => Deno.env.get(name));
  const apns = new ApnsClient(config, fetch, Date.now, async (offer, refused) => {
    const { data, error } = await db.rpc("push_provider_token", {
      p_key_id: config.keyId,
      p_jwt: offer ?? null,
      p_refused: refused ?? null,
    });
    return error ? null : data as string | null;
  });
  return {
    async claim(kind, id) {
      const { data, error } = await db.rpc("push_claim", { p_kind: kind, p_id: id });
      if (error) throw new Error("claim_failed");
      return (data as Claim | null) ?? null;
    },
    async dropToken(token) {
      await db.rpc("push_drop_token", { p_token: token });
    },
    send: (token, environment, payload, pushType) => apns.send(token, environment, payload, pushType),
    async record(kind, id, results) {
      const { error } = await db.rpc("push_record", { p_kind: kind, p_id: id, p_results: results });
      if (error) throw new Error("record_failed");
    },
    renewProviderToken: () => apns.resetProviderToken(),
    log: (line) => console.log(line),
  };
}
