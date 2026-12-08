// Postgres (PGlite) fixture for
// supabase/migrations/202612080001_push_delivery_log_and_self_test.sql
// applied on top of 202612010001_push_notifications.sql.
// Run: deno test -A tools/deployment/tests/push_delivery_log_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assert, assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";

const FIRST = new URL("../../../supabase/migrations/202612010001_push_notifications.sql", import.meta.url);
const FOLLOW_UP = new URL(
  "../../../supabase/migrations/202612080001_push_delivery_log_and_self_test.sql",
  import.meta.url,
);
const A = "00000000-0000-4000-8000-00000000000a";
const B = "00000000-0000-4000-8000-00000000000b";
const C = "00000000-0000-4000-8000-00000000000c";
const NOBODY = "00000000-0000-4000-8000-0000000000dd"; // signed in, no profile row yet
const TOKEN_B = "b".repeat(58) + "0b1e55";
const URL_OK = "https://sreojqqqhdzkfsrbvlpl.supabase.co/functions/v1/push-dispatch";

const BASE = `
create role anon; create role authenticated; create role service_role;
create schema auth;
create function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
create table public.profiles(id uuid primary key, username text, is_banned boolean default false,
  dm_policy text default 'requests', is_private boolean default false);
create table public.messages(id uuid primary key default gen_random_uuid(), sender_id uuid not null,
  receiver_id uuid not null, body text not null, is_read boolean default false,
  created_at timestamptz default now());
create table public.notifications(id uuid primary key default gen_random_uuid(), user_id uuid not null,
  actor_id uuid not null, actor_name text, actor_avatar text, type text not null, message text not null,
  is_read boolean default false, created_at timestamptz default now(), post_id uuid);
create table public.dm_requests(requester_id uuid, target_id uuid, status text default 'pending',
  created_at timestamptz default now(), primary key(requester_id, target_id));
create table public.follows(follower_id uuid, following_id uuid);
create table public.follow_requests(requester_id uuid, target_id uuid);
create table public.blocks(blocker_id uuid, blocked_id uuid);
create function public.social_pair_blocked(a uuid, b uuid) returns boolean language sql stable as
  $$ select exists(select 1 from blocks where (blocker_id=a and blocked_id=b) or (blocker_id=b and blocked_id=a)) $$;
create function public.social_active() returns boolean language sql stable as $$ select true $$;
create function public.can_view_author(p uuid) returns boolean language sql stable as $$ select true $$;
create schema net;
create table net.calls(id serial primary key, url text, body jsonb, timeout_ms integer);
create function net.http_post(url text, body jsonb default '{}', params jsonb default '{}',
  headers jsonb default '{}', timeout_milliseconds integer default 5000) returns bigint
language plpgsql as $$ begin
  insert into net.calls(url, body, timeout_ms) values (url, body, timeout_milliseconds); return 1; end $$;
insert into public.profiles(id, username) values
  ('${A}', 'alice'), ('${B}', 'bat'), ('${C}', 'chimeg');
`;

/** `before` runs between the two migrations (data that the follow-up repairs). */
async function setup(before = ""): Promise<PGlite> {
  const db = new PGlite();
  await db.exec(BASE);
  await db.exec((await Deno.readTextFile(FIRST)).replace(/create extension if not exists pg_net;\n/, ""));
  if (before) await db.exec(before);
  await db.exec(await Deno.readTextFile(FOLLOW_UP));
  await db.exec("grant usage on schema public to anon, authenticated, service_role");
  return db;
}

async function as<T>(db: PGlite, user: string | null, role: string, fn: () => Promise<T>) {
  await db.exec(`set role ${role}`);
  await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [user ?? ""]);
  try {
    return await fn();
  } finally {
    await db.exec("reset role");
  }
}

const enable = (db: PGlite, extra = "") =>
  db.exec(`update admin_private.push_config set enabled = true, dispatch_url = '${URL_OK}' ${extra}`);

const register = (db: PGlite, user = B, token = TOKEN_B) =>
  as(db, user, "authenticated", () => db.query(`select public.register_push_token($1, 'production')`, [token]));

async function message(db: PGlite, from = A, to = B, read = false, age = "0 minutes") {
  const r = await db.query<{ id: string }>(
    `insert into public.messages(sender_id, receiver_id, body, is_read, created_at)
     values ($1, $2, 'hi', $3, now() - $4::interval) returning id`, [from, to, read, age]);
  return r.rows[0].id;
}

async function claim(db: PGlite, kind: string, id: string) {
  const r = await as(db, null, "service_role", () =>
    db.query<{ c: Record<string, unknown> | null }>(`select public.push_claim($1, $2::uuid) as c`, [kind, id]));
  return r.rows[0].c;
}

const record = (db: PGlite, kind: string, id: string, results: unknown) =>
  as(db, null, "service_role", () =>
    db.query(`select public.push_record($1, $2::uuid, $3::jsonb)`, [kind, id, JSON.stringify(results)]));

async function logRows(db: PGlite) {
  return (await db.query<{ kind: string; row_id: string; token_tail: string | null; environment: string | null;
    status: number; reason: string | null; attempts: number }>(
    `select kind, row_id, token_tail, environment, status, reason, attempts
       from admin_private.push_log order by id`)).rows;
}

async function requestTest(db: PGlite, user: string | null = B) {
  const r = await as(db, user, "authenticated", () =>
    db.query<{ r: { ok: boolean; id?: string; devices?: number; reason?: string } }>(
      "select public.request_push_test() as r"));
  return r.rows[0].r;
}

async function testResult(db: PGlite, id: string, user = B) {
  const r = await as(db, user, "authenticated", () =>
    db.query<{ r: { state: string; results: { status: number; reason: string | null }[] } }>(
      "select public.push_test_result($1::uuid) as r", [id]));
  return r.rows[0].r;
}

Deno.test("push_record keeps Apple's answer, cleans odd input and prunes after 30 days", async () => {
  const db = await setup();
  const id = await message(db);
  await db.exec(`insert into admin_private.push_log(kind, row_id, status, created_at)
                 values ('message', '${id}', 200, now() - interval '31 days')`);
  await record(db, "message", id, [
    { tail: "0b1e55", environment: "production", status: 200, attempts: 1 },
    { tail: "ZZZZZZ", environment: "moon", status: 403, reason: "InvalidProviderToken", attempts: 2 },
    { tail: "0b1e55", environment: "production", status: "9999", reason: "has spaces!", attempts: 99 },
  ]);
  assertEquals(await logRows(db), [
    { kind: "message", row_id: id, token_tail: "0b1e55", environment: "production", status: 200, reason: null, attempts: 1 },
    { kind: "message", row_id: id, token_tail: null, environment: null, status: 403, reason: "InvalidProviderToken", attempts: 2 },
    { kind: "message", row_id: id, token_tail: "0b1e55", environment: "production", status: 0, reason: null, attempts: 1 },
  ], "the 31-day-old row is gone; unsafe values are dropped, not stored");
  await record(db, "message", id, Array.from({ length: 25 }, () => ({ status: 200 })));
  assertEquals((await logRows(db)).length, 13, "at most 10 rows per call");
  for (const bad of [{ status: 200 }, "text", null]) await record(db, "message", id, bad);
  await record(db, "bogus", id, [{ status: 200 }]);
  assertEquals((await logRows(db)).length, 13, "non-arrays and unknown kinds are ignored");
});

Deno.test("only the service role can write the log; nobody else can read it", async () => {
  const db = await setup();
  const id = await message(db);
  for (const role of ["anon", "authenticated"]) {
    await assertRejects(() => as(db, A, role, () =>
      db.query(`select public.push_record('message', $1::uuid, '[{"status":200}]'::jsonb)`, [id])));
    await assertRejects(() => as(db, A, role, () => db.query("select * from admin_private.push_log")));
    await assertRejects(() => as(db, A, role, () => db.query("select * from public.push_tests")));
    await assertRejects(() => as(db, A, role, () => db.query("select * from public.push_device_state")));
    await assertRejects(() => as(db, A, role, () => db.query(`select public.push_claim_test($1::uuid)`, [id])));
  }
  assertEquals(await logRows(db), []);
});

Deno.test("a claimed row that is skipped says why; a sent one leaves the log to the function", async () => {
  const db = await setup();
  await enable(db, ", max_per_sender_hour = 1");
  const noDevice = await message(db, A, C);
  assertEquals(await claim(db, "message", noDevice), null);
  await register(db);
  const sent = await message(db);
  assert(await claim(db, "message", sent));
  const limited = await message(db);
  assertEquals(await claim(db, "message", limited), null);
  await db.exec(`update admin_private.push_config set max_per_sender_hour = 30;
                 insert into public.blocks values ('${B}', '${A}')`);
  const blocked = await message(db);
  assertEquals(await claim(db, "message", blocked), null);
  await db.exec(`delete from public.blocks; update public.profiles set is_banned = true where id = '${A}'`);
  const banned = await message(db);
  assertEquals(await claim(db, "message", banned), null);
  assertEquals((await logRows(db)).map((r) => [r.row_id, r.status, r.reason]), [
    [noDevice, 0, "no_device"],
    [limited, 0, "rate_limited"],
    [blocked, 0, "blocked"],
    [banned, 0, "banned"],
  ]);
  // Stale, repeated and disabled claims were never claimed, so they log nothing.
  assertEquals(await claim(db, "message", sent), null);
  assertEquals(await claim(db, "message", await message(db, A, B, false, "1 hour")), null);
  assertEquals((await logRows(db)).length, 4);
});

Deno.test("hourly limit counts only pushed messages the recipient has not read", async () => {
  const db = await setup();
  await enable(db, ", max_per_sender_hour = 3");
  await register(db);
  // An open conversation: every message is read right after it is pushed.
  for (let i = 0; i < 8; i++) {
    const id = await message(db);
    assert(await claim(db, "message", id), `read chat message ${i} is still pushed`);
    await db.query("update public.messages set is_read = true where id = $1", [id]);
  }
  // Someone away: unread pushes pile up and the flood stops at the limit.
  const outcomes: boolean[] = [];
  for (let i = 0; i < 5; i++) outcomes.push((await claim(db, "message", await message(db))) !== null);
  assertEquals(outcomes, [true, true, true, false, false]);
  assertEquals((await logRows(db)).filter((r) => r.reason === "rate_limited").length, 2);
});

Deno.test("self-test: own devices only, fixed text, once, three per ten minutes", async () => {
  const db = await setup();
  await assertRejects(() => requestTest(db, null), Error, "Not signed in");
  assertEquals(await requestTest(db), { ok: false, reason: "disabled" });
  await enable(db);
  assertEquals(await requestTest(db), { ok: false, reason: "no_device" });
  assertEquals((await db.query("select * from public.push_tests")).rows.length, 0);
  await register(db);
  await register(db, C, "c".repeat(64));

  const first = await requestTest(db);
  assertEquals([first.ok, first.devices], [true, 1]);
  const call = (await db.query<{ url: string; body: unknown; timeout_ms: number }>(
    "select url, body, timeout_ms from net.calls order by id desc limit 1")).rows[0];
  assertEquals(call, { url: URL_OK, body: { kind: "test", id: first.id }, timeout_ms: 15000 });

  assertEquals((await testResult(db, first.id!)).state, "pending");
  const claimed = await claim(db, "test", first.id!);
  assertEquals(claimed, {
    title: "Night Owl",
    body: "Туршилтын мэдэгдэл амжилттай ирлээ.",
    route: "/notifications",
    thread: "test",
    tokens: [{ token: TOKEN_B, environment: "production" }],
  }, "only the requester's own device");
  assertEquals(await claim(db, "test", first.id!), null, "a test is claimed once");
  assertEquals(await claim(db, "message", first.id!), null, "a test id is not a message id");

  assertEquals((await requestTest(db)).ok, true);
  assertEquals((await requestTest(db)).ok, true);
  assertEquals(await requestTest(db), { ok: false, reason: "rate_limited" });
  assertEquals((await requestTest(db, C)).ok, true, "the limit is per account");
  await db.exec("update public.push_tests set created_at = now() - interval '11 minutes'");
  assertEquals((await requestTest(db)).ok, true, "allowed again after ten minutes");
  await assertRejects(() => as(db, B, "anon", () => db.query("select public.request_push_test()")));
});

Deno.test("self-test result: pending, accepted, failed, and never someone else's", async () => {
  const db = await setup();
  await enable(db);
  await register(db);
  const ok = (await requestTest(db)).id!;
  await claim(db, "test", ok);
  await record(db, "test", ok, [{ tail: "0b1e55", environment: "production", status: 200, attempts: 1 }]);
  assertEquals(await testResult(db, ok), { state: "accepted", results: [{ status: 200, reason: null }] });

  const bad = (await requestTest(db)).id!;
  await claim(db, "test", bad);
  await record(db, "test", bad, [{ tail: "0b1e55", environment: "production", status: 403, reason: "InvalidProviderToken" }]);
  assertEquals(await testResult(db, bad),
    { state: "failed", results: [{ status: 403, reason: "InvalidProviderToken" }] });

  assertEquals((await testResult(db, ok, A)).state, "unknown", "another account learns nothing");
  assertEquals((await testResult(db, A)).state, "unknown");
  await assertRejects(() => as(db, null, "anon", () => db.query("select public.push_test_result($1::uuid)", [ok])));

  // The device went away between the request and the claim.
  const gone = (await requestTest(db)).id!;
  await db.exec("delete from public.push_tokens");
  assertEquals(await claim(db, "test", gone), null);
  assertEquals(await testResult(db, gone), { state: "failed", results: [{ status: 0, reason: "no_device" }] });

  // A stale test is never sent.
  await register(db);
  await db.exec("update public.push_tests set created_at = now() - interval '11 minutes'");
  const stale = (await requestTest(db)).id!;
  await db.query("update public.push_tests set created_at = now() - interval '1 hour' where id = $1", [stale]);
  assertEquals(await claim(db, "test", stale), null);
  assertEquals((await testResult(db, stale)).state, "pending");
});

Deno.test("old tests are pruned when a new one is requested", async () => {
  const db = await setup();
  await enable(db);
  await register(db);
  await db.exec(`insert into public.push_tests(user_id, created_at) values ('${B}', now() - interval '8 days')`);
  await requestTest(db);
  assertEquals((await db.query("select * from public.push_tests")).rows.length, 1);
});

Deno.test("report_push_state: own row only, last writer wins, strict values", async () => {
  const db = await setup();
  const report = (user: string | null, platform: string, permission: string, build: string | null, role = "authenticated") =>
    as(db, user, role, () =>
      db.query("select public.report_push_state($1, $2, $3)", [platform, permission, build]));
  await report(B, "ios", "not_determined", "7");
  await report(B, "ios", "authorized", "8");
  await report(C, "ios", "denied", null);
  await report(NOBODY, "ios", "authorized", "8"); // no profile yet: ignored, no error
  const rows = (await db.query<{ user_id: string; permission: string; app_build: string | null }>(
    "select user_id, permission, app_build from public.push_device_state order by user_id")).rows;
  assertEquals(rows, [
    { user_id: B, permission: "authorized", app_build: "8" },
    { user_id: C, permission: "denied", app_build: null },
  ]);
  await assertRejects(() => report(B, "android", "authorized", "8"));
  await assertRejects(() => report(B, "ios", "maybe", "8"));
  await assertRejects(() => report(B, "ios", "authorized", "8; drop table"));
  await assertRejects(() => report(null, "ios", "authorized", "8"), Error, "Not signed in");
  await assertRejects(() => report(B, "ios", "authorized", "8", "anon"));
  await db.exec(`delete from public.profiles where id = '${C}'`);
  assertEquals((await db.query("select * from public.push_device_state")).rows.length, 1, "removed with the account");
});

Deno.test("message request: a pending incoming request shows before the follower shortcut", async () => {
  const db = await setup();
  const state = async (me: string, target: string) =>
    (await as(db, me, "authenticated", () =>
      db.query<{ r: { dm_state: string } }>("select public.get_relationship($1::uuid) as r", [target]))).rows[0].r.dm_state;
  // A follows B, B does not follow back, and A sent a first message.
  await db.exec(`insert into public.follows values ('${A}', '${B}');
                 insert into public.dm_requests(requester_id, target_id) values ('${A}', '${B}')`);
  assertEquals(await state(B, A), "incoming", "B must see Accept / Decline");
  assertEquals(await state(A, B), "requested");
  await db.exec(`update public.dm_requests set status = 'accepted'`);
  assertEquals([await state(B, A), await state(A, B)], ["accepted", "accepted"]);
  // Unchanged cases.
  await db.exec("delete from public.dm_requests");
  assertEquals(await state(B, A), "accepted", "someone who follows me can be messaged without a request");
  assertEquals(await state(A, B), "new");
  assertEquals(await state(A, A), "blocked");
  await db.exec(`update public.profiles set dm_policy = 'nobody' where id = '${B}'`);
  assertEquals(await state(A, B), "closed");
  await db.exec(`update public.profiles set dm_policy = 'everyone' where id = '${B}'`);
  assertEquals(await state(A, B), "accepted");
  await db.exec(`insert into public.dm_requests(requester_id, target_id) values ('${B}', '${A}')`);
  assertEquals(await state(A, B), "incoming", "also before the 'everyone' policy");
  await db.exec(`update public.dm_requests set status = 'declined'`);
  assertEquals(await state(B, A), "accepted", "A follows B, so B may still write; the decline stays hidden");
});

Deno.test("applying the follow-up accepts requests the recipient has already answered", async () => {
  const db = await setup(`
    insert into public.dm_requests(requester_id, target_id) values ('${A}', '${B}'), ('${A}', '${C}'), ('${C}', '${B}');
    update public.dm_requests set status = 'declined' where requester_id = '${C}';
    insert into public.messages(sender_id, receiver_id, body) values
      ('${A}', '${B}', 'first'), ('${B}', '${A}', 'reply'), ('${A}', '${C}', 'first'), ('${B}', '${C}', 'x');
  `);
  const rows = (await db.query<{ requester_id: string; target_id: string; status: string }>(
    "select requester_id, target_id, status from public.dm_requests order by requester_id, target_id")).rows;
  assertEquals(rows, [
    { requester_id: A, target_id: B, status: "accepted" }, // B replied
    { requester_id: A, target_id: C, status: "pending" }, // C never replied
    { requester_id: C, target_id: B, status: "declined" }, // a decline is never reopened
  ]);
});

Deno.test("applying the follow-up twice is harmless and sends nothing", async () => {
  const db = await setup();
  await db.exec(await Deno.readTextFile(FOLLOW_UP));
  assertEquals((await db.query("select * from net.calls")).rows.length, 0);
  assertEquals((await db.query("select enabled from admin_private.push_config")).rows, [{ enabled: false }]);
});
