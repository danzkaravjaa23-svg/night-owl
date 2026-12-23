import { assertEquals } from "jsr:@std/assert@1";
import { type Dependencies, describeConfig, handle, readConfig, signToken } from "../handler.ts";

const config = {
  apiKey: "APIfixture", apiSecret: "fixture-secret-of-enough-length", url: "wss://fixture.livekit.cloud",
  cleaned: { apiKey: false, apiSecret: false, url: false },
};
const id = "11111111-2222-3333-4444-555555555555";

function deps(over: Partial<Dependencies> = {}): Dependencies & { asked: string[] } {
  const asked: string[] = [];
  return {
    asked,
    config: () => config,
    grant: async (authorization, kind, target) => {
      asked.push(`${authorization} ${kind} ${target}`);
      return { room: `call_${target}`, publish: true, identity: "user-1", name: "night_owl" };
    },
    roomToClear: async () => null,
    remove: async () => 200,
    now: () => 1_800_000_000,
    isProjectAdmin: (req) => req.headers.get("apikey") === "project-secret",
    probe: async () => ({ status: 200, message: "ok" }),
    shape: () => describeConfig(() => undefined),
    ...over,
  };
}

function request(body: unknown, auth = "Bearer user-jwt"): Request {
  return new Request("https://fixture/livekit-token", {
    method: "POST",
    headers: auth ? { Authorization: auth } : {},
    body: JSON.stringify(body),
  });
}

function decode(part: string) {
  return JSON.parse(atob(part.replace(/-/g, "+").replace(/_/g, "/")));
}

Deno.test("a granted call gets a signed token for its room only", async () => {
  const d = deps();
  const response = await handle(request({ kind: "call", id }), d);
  assertEquals(response.status, 200);
  const body = await response.json();
  assertEquals(body.url, config.url);
  assertEquals(d.asked, [`Bearer user-jwt call ${id}`]);
  const [head, claims, signature] = body.token.split(".");
  assertEquals(decode(head), { alg: "HS256", typ: "JWT" });
  const payload = decode(claims);
  assertEquals(payload.iss, config.apiKey);
  assertEquals(payload.sub, "user-1");
  assertEquals(payload.exp - payload.nbf, 2 * 3600 + 10);
  assertEquals(payload.video, {
    room: `call_${id}`, roomJoin: true, canPublish: true, canPublishData: true, canSubscribe: true,
  });
  // The signature is HMAC-SHA256 over head.claims with the secret.
  const again = await signToken(payload, config.apiSecret);
  assertEquals(again.split(".")[2], signature);
  // Nothing secret goes back.
  assertEquals(JSON.stringify(body).includes(config.apiSecret), false);
});

Deno.test("a viewer cannot publish", async () => {
  const d = deps({
    grant: async () => ({ room: "live_x", publish: false, identity: "u", name: "n" }),
  });
  const body = await (await handle(request({ kind: "live_view", id }), d)).json();
  assertEquals(decode(body.token.split(".")[1]).video.canPublish, false);
});

Deno.test("a blocked viewer is taken out of the host's own room, and of no other", async () => {
  const user = "99999999-2222-3333-4444-555555555555";
  const asked: unknown[] = [];
  const d = deps({
    roomToClear: async (...args) => (asked.push(args), "live_x"),
    remove: async (_config, token, room, identity) => (asked.push([decode(token.split(".")[1]).video, room, identity]), 404),
  });
  const response = await handle(request({ kind: "live_remove", id, user }), d);
  assertEquals([response.status, await response.json()], [200, { removed: true }]);
  assertEquals(asked, [["Bearer user-jwt", id, user], [{ roomAdmin: true, room: "live_x" }, "live_x", user]]);
  // Not their live, no such person, and LiveKit does not answer.
  const never = () => { throw new Error("must not be called"); };
  assertEquals((await handle(request({ kind: "live_remove", id, user }), deps({ remove: never }))).status, 403);
  assertEquals((await handle(request({ kind: "live_remove", id }), deps({ roomToClear: never }))).status, 400);
  assertEquals((await handle(request({ kind: "live_remove", id, user }), deps({ roomToClear: async () => "r", remove: async () => 500 }))).status, 502);
});

Deno.test("refusals", async () => {
  assertEquals((await handle(request({ kind: "call", id }, ""), deps())).status, 401);
  assertEquals((await handle(request({ kind: "admin", id }), deps())).status, 400);
  assertEquals((await handle(request({ kind: "call", id: "x" }), deps())).status, 400);
  assertEquals((await handle(request({ kind: "call", id }), deps({ grant: async () => null }))).status, 403);
  assertEquals((await handle(request({ kind: "call", id }), deps({ config: () => null }))).status, 503);
  assertEquals((await handle(request({ kind: "call", id }), deps({
    grant: () => Promise.reject(new Error("down")),
  }))).status, 502);
  assertEquals((await handle(new Request("https://fixture", { method: "GET" }), deps())).status, 405);
});

Deno.test("pasted values are cleaned: spaces, line breaks, quotes, https, trailing slash", () => {
  const env: Record<string, string> = {
    LIVEKIT_API_KEY: " APIabc\n", LIVEKIT_API_SECRET: "\"s3cr3t\"", LIVEKIT_URL: "https://night-owl-1a2b.livekit.cloud/\n",
  };
  const got = readConfig((name) => env[name]);
  assertEquals(got?.apiKey, "APIabc");
  assertEquals(got?.apiSecret, "s3cr3t");
  assertEquals(got?.url, "wss://night-owl-1a2b.livekit.cloud");
  assertEquals(got?.cleaned, { apiKey: true, apiSecret: true, url: true });
  // A line break with more text after it: the URL is the first part.
  const pasted = readConfig((name) => ({ LIVEKIT_API_KEY: "k", LIVEKIT_API_SECRET: "s", LIVEKIT_URL: "wss://night-owl-1a2b.livekit.cloud\nAPIxyz" } as Record<string, string>)[name]);
  assertEquals(pasted?.url, "wss://night-owl-1a2b.livekit.cloud");
  assertEquals(pasted?.cleaned.url, true);
  const clean = readConfig((name) => ({ LIVEKIT_API_KEY: "k", LIVEKIT_API_SECRET: "s", LIVEKIT_URL: "wss://a.livekit.cloud" } as Record<string, string>)[name]);
  assertEquals(clean?.cleaned, { apiKey: false, apiSecret: false, url: false });
  // Unusable values are not configured at all.
  for (const bad of ["", "wss://", "wss://no-dot", "wss://night-owl- 1a2b.livekit.cloud", "ws://a.livekit.cloud", "wss://a.livekit.cloud/path", "wss://a b.livekit.cloud"]) {
    assertEquals(readConfig((name) => ({ LIVEKIT_API_KEY: "k", LIVEKIT_API_SECRET: "s", LIVEKIT_URL: bad } as Record<string, string>)[name]), null, bad);
  }
  assertEquals(readConfig((name) => ({ LIVEKIT_API_KEY: "k k", LIVEKIT_API_SECRET: "s", LIVEKIT_URL: "wss://a.livekit.cloud" } as Record<string, string>)[name]), null);
});

function healthRequest(apikey?: string): Request {
  return new Request("https://fixture/livekit-token", {
    method: "POST",
    headers: apikey ? { apikey } : {},
    body: JSON.stringify({ kind: "health" }),
  });
}

Deno.test("health: only the project secret key, reports LiveKit's answer and no secret", async () => {
  let probed = "";
  const d = deps({
    probe: async (_config, token) => {
      probed = token;
      return { status: 401, message: "invalid API key" };
    },
  });
  assertEquals((await handle(healthRequest(), d)).status, 401);
  assertEquals((await handle(healthRequest("someone-else"), d)).status, 403);
  assertEquals((await handle(request({ kind: "health" }), d)).status, 403);
  const response = await handle(healthRequest("project-secret"), d);
  assertEquals(response.status, 200);
  const body = await response.json();
  assertEquals(body.configured, true);
  assertEquals(body.url, config.url);
  assertEquals(body.livekit, { status: 401, message: "invalid API key" });
  const claims = decode(probed.split(".")[1]);
  assertEquals(claims.iss, config.apiKey);
  assertEquals(claims.video, { roomList: true });
  assertEquals(claims.exp - claims.nbf, 70);
  assertEquals(JSON.stringify(body).includes(config.apiSecret), false);
  assertEquals(JSON.stringify(body).includes(probed), false);
  const missing = await (await handle(healthRequest("project-secret"), deps({ config: () => null }))).json();
  assertEquals(missing.configured, false);
  assertEquals(missing.shape.url.present, false);
});

Deno.test("describeConfig names the problem without the secret", () => {
  const env: Record<string, string> = {
    LIVEKIT_API_KEY: "APIabc", LIVEKIT_API_SECRET: "top secret value", LIVEKIT_URL: "wss://night-owl-1a2b.livekit.cloud/rtc",
  };
  const shape = describeConfig((name) => env[name]);
  assertEquals(shape.url, { present: true, scheme: "wss", whitespaceInside: false, hasPath: true, hostLooksValid: true, host: "night-owl-1a2b.livekit.cloud", firstPartUsable: false });
  assertEquals(shape.apiKey, { present: true, length: 6, startsWithAPI: true, whitespaceInside: false });
  assertEquals(shape.apiSecret, { present: true, length: 16, whitespaceInside: true });
  assertEquals(JSON.stringify(shape).includes("top secret"), false);
  // Only LiveKit hosts are named.
  assertEquals(describeConfig((n) => ({ LIVEKIT_URL: "wss://example.com" } as Record<string, string>)[n]).url.host, undefined);
});
