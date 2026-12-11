import { assertEquals } from "jsr:@std/assert@1";
import { type Dependencies, handle, signToken } from "../handler.ts";

const config = { apiKey: "APIfixture", apiSecret: "fixture-secret-of-enough-length", url: "wss://fixture.livekit.cloud" };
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
    now: () => 1_800_000_000,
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
