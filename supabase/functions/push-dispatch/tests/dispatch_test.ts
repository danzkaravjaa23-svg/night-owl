// Run: deno test -A supabase/functions/push-dispatch/tests/dispatch_test.ts
import { assert, assertEquals, assertThrows } from "jsr:@std/assert@1.0.13";
import { ApnsClient, ApnsConfigurationError, apnsConfiguration, tokenIsGone } from "../apns.ts";
import { apnsPayload, type Claim, type Dependencies, handle } from "../dispatch.ts";

const TOKEN = "a".repeat(64);
const SENDER = "00000000-0000-4000-8000-00000000000a";
const ID = "00000000-0000-4000-8000-0000000000f1";

async function testKey(): Promise<{ pem: string; publicKey: CryptoKey }> {
  const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
  let binary = "";
  for (const b of der) binary += String.fromCharCode(b);
  const pem = `-----BEGIN PRIVATE KEY-----\n${btoa(binary).match(/.{1,64}/g)!.join("\n")}\n-----END PRIVATE KEY-----`;
  return { pem, publicKey: pair.publicKey };
}

function fromBase64url(value: string): Uint8Array<ArrayBuffer> {
  const padded = value.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - value.length % 4) % 4);
  const binary = atob(padded);
  const out = new Uint8Array(new ArrayBuffer(binary.length));
  for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i);
  return out;
}

function request(body: unknown, method = "POST") {
  return new Request("https://example.test/functions/v1/push-dispatch", {
    method,
    body: method === "POST" ? JSON.stringify(body) : undefined,
    headers: { "Content-Type": "application/json" },
  });
}

const claim: Claim = {
  title: "alice",
  body: "Орой уулзах уу?",
  route: `/dm/${SENDER}`,
  thread: "dm:a:b",
  tokens: [{ token: TOKEN, environment: "production" }, { token: "c".repeat(64), environment: "development" }],
};

function deps(over: Partial<Dependencies> = {}, log: string[] = []): Dependencies {
  return {
    claim: (kind, id) => {
      log.push(`claim ${kind} ${id}`);
      return Promise.resolve(claim);
    },
    dropToken: (token) => {
      log.push(`drop ${token.slice(0, 4)}`);
      return Promise.resolve();
    },
    send: (token, environment) => {
      log.push(`send ${token.slice(0, 4)} ${environment}`);
      return Promise.resolve({ status: 200 });
    },
    ...over,
  };
}

Deno.test("signs an ES256 provider token Apple can verify, and reuses it", async () => {
  const { pem, publicKey } = await testKey();
  let now = 1_800_000_000_000;
  const seen: { url: string; headers: Headers; body: string }[] = [];
  const fetcher: typeof fetch = (input, init) => {
    seen.push({ url: String(input), headers: new Headers(init?.headers), body: String(init?.body) });
    return Promise.resolve(new Response(null, { status: 200 }));
  };
  const client = new ApnsClient(
    { teamId: "DAVM2JZ4NN", keyId: "ABCDE12345", privateKey: pem, topic: "com.nightowl.ub.nightOwlUb" },
    fetcher,
    () => now,
  );
  assertEquals((await client.send(TOKEN, "production", { aps: {} })).status, 200);
  now += 10 * 60 * 1000;
  await client.send(TOKEN, "development", { aps: {} });
  assertEquals(seen[0].url, `https://api.push.apple.com/3/device/${TOKEN}`);
  assertEquals(seen[1].url, `https://api.sandbox.push.apple.com/3/device/${TOKEN}`);
  assertEquals(seen[0].headers.get("apns-topic"), "com.nightowl.ub.nightOwlUb");
  assertEquals(seen[0].headers.get("apns-push-type"), "alert");
  const jwt = seen[0].headers.get("authorization")!.replace("bearer ", "");
  assertEquals(seen[1].headers.get("authorization"), `bearer ${jwt}`, "token reused within 50 minutes");
  const [h, c, s] = jwt.split(".");
  assertEquals(JSON.parse(new TextDecoder().decode(fromBase64url(h))), { alg: "ES256", kid: "ABCDE12345" });
  assertEquals(JSON.parse(new TextDecoder().decode(fromBase64url(c))), { iss: "DAVM2JZ4NN", iat: 1_800_000_000 });
  assert(await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, publicKey, fromBase64url(s),
    new TextEncoder().encode(`${h}.${c}`)));
  now += 45 * 60 * 1000;
  await client.send(TOKEN, "production", { aps: {} });
  assert(seen[2].headers.get("authorization") !== `bearer ${jwt}`, "renewed after 50 minutes");
});

Deno.test("rejects malformed device tokens without calling Apple", async () => {
  const { pem } = await testKey();
  let calls = 0;
  const client = new ApnsClient({ teamId: "DAVM2JZ4NN", keyId: "ABCDE12345", privateKey: pem, topic: "a.b.c" },
    () => {
      calls++;
      return Promise.resolve(new Response(null));
    });
  assertEquals((await client.send("../../evil", "production", {})).reason, "BadDeviceToken");
  assertEquals(calls, 0);
});

Deno.test("configuration must be complete and well-formed", () => {
  const env = (values: Record<string, string>) => (name: string) => values[name];
  assertThrows(() => apnsConfiguration(env({})), ApnsConfigurationError);
  assertThrows(() => apnsConfiguration(env({ APNS_TEAM_ID: "x", APNS_KEY_ID: "ABCDE12345", APNS_PRIVATE_KEY: "k", APNS_TOPIC: "a.b" })),
    ApnsConfigurationError);
  const ok = apnsConfiguration(env({ APNS_TEAM_ID: "DAVM2JZ4NN", APNS_KEY_ID: "ABCDE12345", APNS_PRIVATE_KEY: "k", APNS_TOPIC: "com.nightowl.ub.nightOwlUb" }));
  assertEquals(ok.topic, "com.nightowl.ub.nightOwlUb");
});

Deno.test("tokenIsGone only for permanent failures", () => {
  assert(tokenIsGone({ status: 410, reason: "Unregistered" }));
  assert(tokenIsGone({ status: 400, reason: "BadDeviceToken" }));
  assert(!tokenIsGone({ status: 429, reason: "TooManyRequests" }));
  assert(!tokenIsGone({ status: 500 }));
  assert(!tokenIsGone({ status: 403, reason: "InvalidProviderToken" }));
});

Deno.test("payload carries alert, chime, thread and only a safe route", () => {
  const p = apnsPayload(claim);
  assertEquals(p.aps.alert, { title: "alice", body: "Орой уулзах уу?" });
  assertEquals(p.aps.sound, "night_owl_chime.wav");
  assertEquals(p.route, `/dm/${SENDER}`);
  assertEquals(apnsPayload({ ...claim, route: "https://evil.example" }).route, "/notifications");
  assertEquals(apnsPayload({ ...claim, route: "/dm/../../x" }).route, "/notifications");
});

Deno.test("handle validates input before claiming", async () => {
  const log: string[] = [];
  for (const body of [{}, { kind: "message" }, { kind: "x", id: ID }, { kind: "message", id: "1; drop" }]) {
    assertEquals((await handle(request(body), deps({}, log))).status, 400);
  }
  assertEquals((await handle(request(null, "GET"), deps({}, log))).status, 405);
  const big = new Request("https://example.test", { method: "POST", body: "x".repeat(2000) });
  assertEquals((await handle(big, deps({}, log))).status, 400);
  assertEquals(log, []);
});

Deno.test("sends to every device and drops tokens Apple rejects permanently", async () => {
  const log: string[] = [];
  const response = await handle(request({ kind: "message", id: ID }), deps({
    send: (token, environment) => {
      log.push(`send ${token.slice(0, 4)} ${environment}`);
      return Promise.resolve(token === TOKEN ? { status: 200 } : { status: 410, reason: "Unregistered" });
    },
  }, log));
  assertEquals(response.status, 202);
  assertEquals(await response.json(), {});
  assertEquals(log, [`claim message ${ID}`, "send aaaa production", "send cccc development", "drop cccc"]);
});

Deno.test("nothing to send when the claim is empty; one failing device does not stop others", async () => {
  const empty = await handle(request({ kind: "notification", id: ID }), deps({ claim: () => Promise.resolve(null) }));
  assertEquals([empty.status, await empty.text()], [202, "{}"]);
  const sentTo: string[] = [];
  const flaky = await handle(request({ kind: "message", id: ID }), deps({
    send: (token) => {
      sentTo.push(token.slice(0, 4));
      return token === TOKEN ? Promise.reject(new Error("network")) : Promise.resolve({ status: 200 });
    },
  }));
  assertEquals([flaky.status, await flaky.text()], [202, "{}"], "same answer whatever happened");
  assertEquals(sentTo, ["aaaa", "cccc"], "the failing device did not stop the next one");
});

Deno.test("responses never echo message text or tokens", async () => {
  const text = await (await handle(request({ kind: "message", id: ID }), deps())).text();
  assert(!text.includes("Орой"));
  assert(!text.includes(TOKEN));
});
