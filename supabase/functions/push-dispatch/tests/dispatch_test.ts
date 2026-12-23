// Run: deno test -A supabase/functions/push-dispatch/tests/dispatch_test.ts
import { assert, assertEquals, assertThrows } from "jsr:@std/assert@1.0.13";
import { ApnsClient, ApnsConfigurationError, apnsConfiguration, tokenIsGone } from "../apns.ts";
import { apnsPayload, type Claim, type Dependencies, type DeviceResult, handle } from "../dispatch.ts";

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
    record: () => Promise.resolve(),
    wait: () => Promise.resolve(), // no real 500 ms pauses in tests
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

Deno.test("a key that cannot be parsed fails every send without calling Apple", async () => {
  let calls = 0;
  const fetcher: typeof fetch = () => {
    calls++;
    return Promise.resolve(new Response(null, { status: 200 }));
  };
  for (const privateKey of ["k", "-----BEGIN PRIVATE KEY-----\nbm90IGEga2V5\n-----END PRIVATE KEY-----"]) {
    const client = new ApnsClient(
      { teamId: "DAVM2JZ4NN", keyId: "ABCDE12345", privateKey, topic: "com.nightowl.ub.nightOwlUb" },
      fetcher,
    );
    const recorded: DeviceResult[] = [];
    await handle(request({ kind: "message", id: ID }), deps({
      claim: () => Promise.resolve({ ...claim, tokens: [claim.tokens[0]] }),
      send: (token, environment, payload) => client.send(token, environment, payload),
      record: (_kind, _id, results) => {
        recorded.push(...results);
        return Promise.resolve();
      },
    }));
    assertEquals([recorded[0].status, recorded[0].reason], [0, "key"], privateKey.slice(0, 12));
  }
  assertEquals(calls, 0);
});

Deno.test("an expired provider token can be dropped so the next send signs a new one", async () => {
  const { pem } = await testKey();
  let now = 1_800_000_000_000;
  const auth: string[] = [];
  const client = new ApnsClient(
    { teamId: "DAVM2JZ4NN", keyId: "ABCDE12345", privateKey: pem, topic: "com.nightowl.ub.nightOwlUb" },
    (_input, init) => {
      auth.push(new Headers(init?.headers).get("authorization")!);
      return Promise.resolve(new Response(null, { status: 200 }));
    },
    () => now,
  );
  await client.send(TOKEN, "production", {});
  now += 1000;
  client.resetProviderToken();
  await client.send(TOKEN, "production", {});
  assert(auth[0] !== auth[1]);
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
  assertEquals(sentTo.filter((t) => t === "cccc"), ["cccc"], "the failing device did not stop the next one");
  assertEquals(sentTo.filter((t) => t === "aaaa").length, 2, "the unreachable device got exactly one retry");
});

Deno.test("accepts the self-test kind and nothing else new", async () => {
  const log: string[] = [];
  assertEquals((await handle(request({ kind: "test", id: ID }), deps({}, log))).status, 202);
  assertEquals(log[0], `claim test ${ID}`);
  assertEquals((await handle(request({ kind: "tests", id: ID }), deps({}, log))).status, 400);
});

Deno.test("records Apple's answer per device without the token or the text", async () => {
  const recorded: { kind: string; id: string; results: DeviceResult[] }[] = [];
  const lines: string[] = [];
  const response = await handle(request({ kind: "message", id: ID }), deps({
    send: (token) =>
      Promise.resolve(token === TOKEN ? { status: 200 } : { status: 403, reason: "InvalidProviderToken" }),
    record: (kind, id, results) => {
      recorded.push({ kind, id, results });
      return Promise.resolve();
    },
    log: (line) => lines.push(line),
  }));
  assertEquals([response.status, await response.text()], [202, "{}"]);
  assertEquals(recorded, [{
    kind: "message",
    id: ID,
    results: [
      { tail: "aaaaaa", environment: "production", status: 200, reason: undefined, attempts: 1 },
      { tail: "cccccc", environment: "development", status: 403, reason: "InvalidProviderToken", attempts: 1 },
    ],
  }]);
  assertEquals(lines.length, 1);
  const line = JSON.parse(lines[0]);
  assertEquals([line.fn, line.kind, line.id, line.claimed, line.recorded], ["push-dispatch", "message", ID, true, true]);
  for (const text of [lines[0], JSON.stringify(recorded)]) {
    assert(!text.includes(TOKEN), "full device token must never be logged");
    assert(!text.includes("c".repeat(64)));
    assert(!text.includes("Орой"), "message text must never be logged");
    assert(!text.includes("alice"));
  }
});

Deno.test("retries once on a throw, 5xx or 429, never on a permanent answer", async () => {
  const cases: { first: unknown; attempts: number; status: number; reason?: string }[] = [
    { first: { status: 503 }, attempts: 2, status: 200 },
    { first: { status: 429, reason: "TooManyRequests" }, attempts: 2, status: 200 },
    { first: new Error("connection reset"), attempts: 2, status: 200 },
    { first: { status: 400, reason: "BadTopic" }, attempts: 1, status: 400, reason: "BadTopic" },
    { first: { status: 410, reason: "Unregistered" }, attempts: 1, status: 410, reason: "Unregistered" },
    { first: { status: 403, reason: "InvalidProviderToken" }, attempts: 1, status: 403, reason: "InvalidProviderToken" },
  ];
  for (const c of cases) {
    let calls = 0;
    let waited = 0;
    const recorded: DeviceResult[] = [];
    await handle(request({ kind: "notification", id: ID }), deps({
      claim: () => Promise.resolve({ ...claim, tokens: [claim.tokens[0]] }),
      send: () => {
        calls++;
        if (calls > 1) return Promise.resolve({ status: 200 });
        return c.first instanceof Error ? Promise.reject(c.first) : Promise.resolve(c.first as { status: number });
      },
      wait: () => {
        waited++;
        return Promise.resolve();
      },
      record: (_kind, _id, results) => {
        recorded.push(...results);
        return Promise.resolve();
      },
    }));
    assertEquals(calls, c.attempts, JSON.stringify(c.first));
    assertEquals(waited, c.attempts - 1);
    assertEquals([recorded[0].status, recorded[0].reason, recorded[0].attempts], [c.status, c.reason, c.attempts]);
  }
});

Deno.test("an expired provider token is renewed before the single retry", async () => {
  let renewed = 0;
  let calls = 0;
  const recorded: DeviceResult[] = [];
  await handle(request({ kind: "message", id: ID }), deps({
    claim: () => Promise.resolve({ ...claim, tokens: [claim.tokens[0]] }),
    send: () => Promise.resolve(++calls === 1 ? { status: 403, reason: "ExpiredProviderToken" } : { status: 200 }),
    renewProviderToken: () => {
      renewed++;
    },
    record: (_kind, _id, results) => {
      recorded.push(...results);
      return Promise.resolve();
    },
  }));
  assertEquals([calls, renewed, recorded[0].status, recorded[0].attempts], [2, 1, 200, 2]);
});

Deno.test("failures that never reached Apple are named: key, timeout, network", async () => {
  const named = async (error: Error) => {
    const recorded: DeviceResult[] = [];
    let calls = 0;
    await handle(request({ kind: "test", id: ID }), deps({
      claim: () => Promise.resolve({ ...claim, tokens: [claim.tokens[0]] }),
      send: () => {
        calls++;
        return Promise.reject(error);
      },
      record: (_kind, _id, results) => {
        recorded.push(...results);
        return Promise.resolve();
      },
    }));
    return [recorded[0].status, recorded[0].reason, calls];
  };
  assertEquals(await named(new ApnsConfigurationError("apns_not_configured")), [0, "key", 1], "a bad key is not retried");
  assertEquals(await named(new DOMException("expected valid PKCS#8 data", "DataError")), [0, "key", 1]);
  assertEquals(await named(new DOMException("timed out", "TimeoutError")), [0, "timeout", 2]);
  assertEquals(await named(new TypeError("error sending request")), [0, "network", 2]);
});

Deno.test("a failing log write never changes the answer or stops the push", async () => {
  const lines: string[] = [];
  const sent: string[] = [];
  const response = await handle(request({ kind: "message", id: ID }), deps({
    send: (token) => {
      sent.push(token.slice(0, 4));
      return Promise.resolve({ status: 200 });
    },
    record: () => Promise.reject(new Error("record_failed")),
    log: (line) => lines.push(line),
  }));
  assertEquals([response.status, await response.text()], [202, "{}"]);
  assertEquals(sent, ["aaaa", "cccc"]);
  assertEquals(JSON.parse(lines[0]).recorded, false);
});

Deno.test("an unclaimed row is logged as such and nothing is recorded", async () => {
  const lines: string[] = [];
  let recorded = 0;
  await handle(request({ kind: "notification", id: ID }), deps({
    claim: () => Promise.resolve(null),
    record: () => {
      recorded++;
      return Promise.resolve();
    },
    log: (line) => lines.push(line),
  }));
  assertEquals(recorded, 0);
  assertEquals(JSON.parse(lines[0]), { fn: "push-dispatch", kind: "notification", id: ID, claimed: false });
});

Deno.test("responses never echo message text or tokens", async () => {
  const text = await (await handle(request({ kind: "message", id: ID }), deps())).text();
  assert(!text.includes("Орой"));
  assert(!text.includes(TOKEN));
});

// ── Calls through CallKit (VoIP pushes) ─────────────────────────────────────
const CALL = "00000000-0000-4000-8000-0000000000c1";
const callClaim: Claim = {
  ...claim,
  thread: "call",
  tokens: [{ token: "c".repeat(64), environment: "production" }],
  voip: [{ token: "d".repeat(64), environment: "production" }],
  call: { id: CALL, caller: "alice", caller_id: SENDER, video: true },
};

Deno.test("a ringing call goes to VoIP tokens as a VoIP push, alerts as alerts", async () => {
  const sent: { token: string; type?: string; payload: unknown }[] = [];
  let recorded: DeviceResult[] = [];
  const response = await handle(
    request({ kind: "notification", id: ID }),
    deps({
      claim: () => Promise.resolve(callClaim),
      send: (token, _environment, payload, pushType) => {
        sent.push({ token: token.slice(0, 1), type: pushType, payload });
        return Promise.resolve({ status: 200 });
      },
      record: (_kind, _id, results) => {
        recorded = results;
        return Promise.resolve();
      },
    }),
  );
  assertEquals(response.status, 202);
  assertEquals(sent.map((s) => `${s.token} ${s.type}`).sort(), ["c alert", "d voip"]);
  const voip = sent.find((s) => s.type === "voip")!.payload as { call: Record<string, unknown> };
  assertEquals(voip.call, { id: CALL, caller: "alice", caller_id: SENDER, video: true });
  assertEquals(recorded[0].reason, "voip_ok");
});

Deno.test("a call with only VoIP tokens is still sent", async () => {
  const sent: string[] = [];
  await handle(
    request({ kind: "notification", id: ID }),
    deps({
      claim: () => Promise.resolve({ ...callClaim, tokens: [] }),
      send: (_token, _environment, _payload, pushType) => {
        sent.push(pushType ?? "alert");
        return Promise.resolve({ status: 200 });
      },
    }),
  );
  assertEquals(sent, ["voip"]);
});

Deno.test("no VoIP push without a readable call", async () => {
  const sent: string[] = [];
  await handle(
    request({ kind: "notification", id: ID }),
    deps({
      claim: () => Promise.resolve({ ...callClaim, call: { ...callClaim.call!, id: "not-a-uuid" } }),
      send: (_token, _environment, _payload, pushType) => {
        sent.push(pushType ?? "alert");
        return Promise.resolve({ status: 200 });
      },
    }),
  );
  assertEquals(sent, ["alert"]);
});

Deno.test("APNs VoIP pushes use the .voip topic and expire with the ring", async () => {
  const { pem } = await testKey();
  let headers: Headers | undefined;
  const client = new ApnsClient(
    apnsConfiguration((name) =>
      ({ APNS_TEAM_ID: "ABCDE12345", APNS_KEY_ID: "KEY1234567", APNS_PRIVATE_KEY: pem, APNS_TOPIC: "com.example.app" })[
        name
      ]
    ),
    (_url, init) => {
      headers = new Headers(init?.headers);
      return Promise.resolve(new Response(null, { status: 200 }));
    },
    () => 1_000_000,
  );
  await client.send(TOKEN, "production", { call: {} }, "voip");
  assertEquals(headers?.get("apns-topic"), "com.example.app.voip");
  assertEquals(headers?.get("apns-push-type"), "voip");
  assertEquals(headers?.get("apns-expiration"), String(1000 + 45));
});

Deno.test("all copies of the function and all devices of a push use one provider token", async () => {
  const { pem } = await testKey();
  const config = { teamId: "DAVM2JZ4NN", keyId: "ABCDE12345", privateKey: pem, topic: "a.b.c" };
  const used = new Set<string>();
  const apple = ((_url: string, init: RequestInit) => {
    used.add((init.headers as Record<string, string>).authorization);
    return Promise.resolve(new Response(null, { status: 200 }));
  }) as typeof fetch;
  let clock = 1_800_000_000_000;
  // As push_provider_token() in the database: the first offer is kept.
  let kept: string | null = null;
  const shared = (offer?: string, refused?: string) => {
    if (kept === refused) kept = null;
    if (offer) kept ??= offer;
    return Promise.resolve(kept);
  };
  const one = new ApnsClient(config, apple, () => clock, shared);
  const two = new ApnsClient(config, apple, () => clock, shared);
  await Promise.all([one, one, one, two, two].map((client) => client.send(TOKEN, "production", {})));
  assertEquals(used.size, 1);

  // A copy that starts 30 minutes later takes it over, and renews it by its age.
  clock += 30 * 60_000;
  const three = new ApnsClient(config, apple, () => clock, shared);
  await three.send(TOKEN, "production", {});
  assertEquals(used.size, 1);
  clock += 25 * 60_000;
  kept = null; // the database lets go of it after 50 minutes
  await three.send(TOKEN, "production", {});
  assertEquals(used.size, 2);

  // Apple refused it: never offered again. Without the database: its own.
  clock += 1000;
  await three.resetProviderToken();
  await three.send(TOKEN, "production", {});
  assertEquals(used.size, 3);
  clock += 1000;
  const alone = new ApnsClient(config, apple, () => clock, () => Promise.reject(new Error("offline")));
  await Promise.all([alone.send(TOKEN, "production", {}), alone.send(TOKEN, "production", {})]);
  assertEquals(used.size, 4);
});

Deno.test("a group message reaches every member's phone and opens the group", async () => {
  const phones = Array.from({ length: 24 }, (_, i) => ({
    token: i.toString(16).padStart(64, "0"),
    environment: "production" as const,
  }));
  const route = `/group/${ID}`;
  const sent: string[] = [];
  const groupClaim = { ...claim, title: "Friday owls", body: "anna: where?", route, tokens: phones };
  await handle(
    request({ kind: "group_message", id: ID }),
    deps({
      claim: () => Promise.resolve(groupClaim),
      send: (token) => {
        sent.push(token);
        return Promise.resolve({ status: 200 });
      },
    }),
  );
  assertEquals(sent.length, 24);
  assertEquals(apnsPayload(groupClaim).route, route);
});

Deno.test("a message can be answered on the notice, with each phone's own ticket", async () => {
  const tickets = ["11111111-1111-4111-8111-111111111111", "not a ticket", null];
  const seen: { aps: { category?: string; badge?: number }; reply?: string }[] = [];
  await handle(
    request({ kind: "message", id: ID }),
    deps({
      claim: () =>
        Promise.resolve({
          ...claim,
          tokens: tickets.map((reply, i) => ({
            token: `${i}`.repeat(64),
            environment: "production",
            reply,
            badge: [3, 0, null][i],
          })),
        }),
      send: (_token, _environment, payload) => {
        seen.push(payload as typeof seen[number]);
        return Promise.resolve({ status: 200 });
      },
    }),
  );
  assertEquals(seen.map((p) => p.reply), [tickets[0], undefined, undefined]);
  assertEquals(seen.map((p) => p.aps.category), ["NIGHT_OWL_MESSAGE", undefined, undefined]);
  // Each phone's own number on the icon; none is said when it is not known.
  assertEquals(seen.map((p) => p.aps.badge), [3, 0, undefined]);
});
