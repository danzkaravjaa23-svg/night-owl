// Postgres (PGlite) fixture for supabase/migrations/202612010001_push_notifications.sql
// as it stands after the follow-up 202612080001 (which re-creates push_claim).
// Run: deno test -A tools/deployment/tests/push_notifications_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import {
  assert,
  assertEquals,
  assertRejects,
} from "jsr:@std/assert@1.0.13";

const MIGRATION = new URL(
  "../../../supabase/migrations/202612010001_push_notifications.sql",
  import.meta.url,
);
const FOLLOW_UP = new URL(
  "../../../supabase/migrations/202612080001_push_delivery_log_and_self_test.sql",
  import.meta.url,
);
const A = "00000000-0000-4000-8000-00000000000a"; // sender / actor
const B = "00000000-0000-4000-8000-00000000000b"; // recipient
const C = "00000000-0000-4000-8000-00000000000c"; // someone else
const POST = "00000000-0000-4000-8000-0000000000aa";
const TOKEN_B = "b".repeat(64);
const URL_OK = "https://sreojqqqhdzkfsrbvlpl.supabase.co/functions/v1/push-dispatch";

const BASE = `
create role anon; create role authenticated; create role service_role;
create schema auth;
create function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
create table public.profiles(id uuid primary key, username text, is_banned boolean default false,
  dm_policy text default 'requests');
create table public.messages(id uuid primary key default gen_random_uuid(), sender_id uuid not null,
  receiver_id uuid not null, body text not null, is_read boolean default false,
  created_at timestamptz default now());
create table public.notifications(id uuid primary key default gen_random_uuid(), user_id uuid not null,
  actor_id uuid not null, actor_name text, actor_avatar text, type text not null, message text not null,
  is_read boolean default false, created_at timestamptz default now(), post_id uuid);
create table public.dm_requests(requester_id uuid, target_id uuid, status text default 'pending',
  created_at timestamptz default now(), primary key(requester_id, target_id));
create table public.blocks(blocker_id uuid, blocked_id uuid);
create function public.social_pair_blocked(a uuid, b uuid) returns boolean language sql stable as
  $$ select exists(select 1 from blocks where (blocker_id=a and blocked_id=b) or (blocker_id=b and blocked_id=a)) $$;
create schema net;
create table net.calls(id serial primary key, url text, body jsonb);
create table net.fail(on_ boolean);
create function net.http_post(url text, body jsonb default '{}', params jsonb default '{}',
  headers jsonb default '{}', timeout_milliseconds integer default 5000) returns bigint
language plpgsql as $$ begin
  if exists(select 1 from net.fail where on_) then raise exception 'pg_net down'; end if;
  insert into net.calls(url, body) values (url, body); return 1; end $$;
insert into public.profiles(id, username) values
  ('${A}', 'alice'), ('${B}', 'bat'), ('${C}', 'chimeg');
`;

async function setup(): Promise<PGlite> {
  const db = new PGlite();
  await db.exec(BASE);
  const sql = (await Deno.readTextFile(MIGRATION))
    .replace(/create extension if not exists pg_net;\n/, ""); // pg_net is stubbed above
  await db.exec(sql);
  await db.exec(await Deno.readTextFile(FOLLOW_UP));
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

async function enable(db: PGlite, extra = "") {
  await db.exec(`update admin_private.push_config set enabled = true, dispatch_url = '${URL_OK}' ${extra}`);
}

async function registerB(db: PGlite) {
  await as(db, B, "authenticated", () =>
    db.query(`select public.register_push_token($1, 'production')`, [TOKEN_B]));
}

async function message(db: PGlite, body = "Сайн уу", from = A, to = B, age = "0 minutes") {
  const r = await db.query<{ id: string }>(
    `insert into public.messages(sender_id, receiver_id, body, created_at)
     values ($1, $2, $3, now() - $4::interval) returning id`, [from, to, body, age]);
  return r.rows[0].id;
}

async function claim(db: PGlite, kind: string, id: string) {
  const r = await as(db, null, "service_role", () =>
    db.query<{ c: Record<string, unknown> | null }>(`select public.push_claim($1, $2::uuid) as c`, [kind, id]));
  return r.rows[0].c;
}

Deno.test("disabled config dispatches and claims nothing", async () => {
  const db = await setup();
  await registerB(db);
  const id = await message(db);
  assertEquals((await db.query("select * from net.calls")).rows.length, 0);
  assertEquals(await claim(db, "message", id), null);
});

Deno.test("enabled trigger posts {kind,id}; claim returns text and tokens exactly once", async () => {
  const db = await setup();
  await enable(db);
  await registerB(db);
  const id = await message(db, "  Орой   уулзах уу?  ");
  const calls = (await db.query<{ url: string; body: { kind: string; id: string } }>(
    "select url, body from net.calls")).rows;
  assertEquals(calls.length, 1);
  assertEquals(calls[0].url, URL_OK);
  assertEquals(calls[0].body, { kind: "message", id });
  const c = await claim(db, "message", id);
  assertEquals(c?.title, "alice");
  assertEquals(c?.body, "Орой уулзах уу?");
  assertEquals(c?.route, `/dm/${A}`);
  assertEquals(c?.tokens, [{ token: TOKEN_B, environment: "production" }]);
  assertEquals(await claim(db, "message", id), null, "second claim must be empty");
});

Deno.test("message requests never show their text", async () => {
  const db = await setup();
  await enable(db);
  await registerB(db);
  await db.exec(`insert into public.dm_requests(requester_id, target_id) values ('${A}', '${B}')`);
  const c = await claim(db, "message", await message(db, "private words"));
  assertEquals(c?.body, "Танд мессежийн хүсэлт илгээлээ");
  assert(!JSON.stringify(c).includes("private words"));
});

Deno.test("blocked, banned, stale, tokenless and unknown kinds are skipped", async () => {
  const db = await setup();
  await enable(db);
  await registerB(db);
  assertEquals(await claim(db, "message", await message(db, "old", A, B, "1 hour")), null);
  assertEquals(await claim(db, "bogus", await message(db)), null);
  await db.exec(`insert into public.blocks values ('${B}', '${A}')`);
  assertEquals(await claim(db, "message", await message(db)), null);
  await db.exec(`delete from public.blocks; update public.profiles set is_banned = true where id = '${A}'`);
  assertEquals(await claim(db, "message", await message(db)), null);
  await db.exec(`update public.profiles set is_banned = false`);
  assertEquals(await claim(db, "message", await message(db, "hi", B, C)), null, "C has no device");
});

Deno.test("per-sender hourly limit stops a flood", async () => {
  const db = await setup();
  await enable(db, ", max_per_sender_hour = 2");
  await registerB(db);
  assert(await claim(db, "message", await message(db)));
  assert(await claim(db, "message", await message(db)));
  assertEquals(await claim(db, "message", await message(db)), null);
});

Deno.test("notifications: routes, self and message-type rows", async () => {
  const db = await setup();
  await enable(db);
  await registerB(db);
  const notif = async (type: string, msg: string, actor = A, post: string | null = POST) =>
    (await db.query<{ id: string }>(
      `insert into public.notifications(user_id, actor_id, actor_name, type, message, post_id)
       values ($1, $2, 'alice', $3, $4, $5) returning id`, [B, actor, type, msg, post])).rows[0].id;
  const like = await claim(db, "notification", await notif("comment", "alice таны постод сэтгэгдэл бичлээ"));
  assertEquals(like?.route, `/post/${POST}`);
  assertEquals(like?.body, "alice таны постод сэтгэгдэл бичлээ");
  const follow = await claim(db, "notification", await notif("follow", "started following you", A, null));
  assertEquals(follow?.route, `/creator/${A}`);
  assertEquals(follow?.body, "alice started following you");
  const before = (await db.query("select count(*)::int as n from net.calls")).rows[0] as { n: number };
  const dm = await notif("message", "dm");
  const self = await notif("like", "self", B);
  const after = (await db.query("select count(*)::int as n from net.calls")).rows[0] as { n: number };
  assertEquals(after.n, before.n, "message-type and self rows are never dispatched");
  assertEquals(await claim(db, "notification", dm), null);
  assertEquals(await claim(db, "notification", self), null);
  const marked = await db.query("select count(*)::int as n from public.notifications where push_sent_at is not null and type = 'message'");
  assertEquals((marked.rows[0] as { n: number }).n, 0, "message rows never count toward the activity limit");
});

Deno.test("tokens: validation, ownership moves, unregister and 10-device cap", async () => {
  const db = await setup();
  await assertRejects(() => as(db, B, "authenticated", () =>
    db.query(`select public.register_push_token('not-hex', 'production')`)));
  await assertRejects(() => as(db, null, "authenticated", () =>
    db.query(`select public.register_push_token($1, 'production')`, [TOKEN_B])));
  await registerB(db);
  await as(db, C, "authenticated", () =>
    db.query(`select public.register_push_token($1, 'development')`, [TOKEN_B]));
  const owner = await db.query<{ user_id: string; environment: string }>(
    "select user_id, environment from public.push_tokens");
  assertEquals(owner.rows, [{ user_id: C, environment: "development" }]);
  // Holding the token proves the device: it may drop it even signed out.
  await as(db, null, "anon", () => db.query(`select public.unregister_push_token($1)`, [TOKEN_B]));
  assertEquals((await db.query("select * from public.push_tokens")).rows.length, 0, "signed-out device dropped its token");
  for (let i = 0; i < 12; i++) {
    await as(db, B, "authenticated", () =>
      db.query(`select public.register_push_token($1, 'production')`, [i.toString(16).padStart(64, "0")]));
  }
  const count = await db.query<{ n: number }>(
    `select count(*)::int as n from public.push_tokens where user_id = '${B}'`);
  assertEquals(count.rows[0].n, 10);
});

Deno.test("clients cannot claim, read tokens or use the service-only drop", async () => {
  const db = await setup();
  await enable(db);
  await registerB(db);
  const id = await message(db);
  for (const role of ["anon", "authenticated"]) {
    await assertRejects(() => as(db, A, role, () =>
      db.query(`select public.push_claim('message', $1::uuid)`, [id])));
    await assertRejects(() => as(db, A, role, () => db.query("select * from public.push_tokens")));
    await assertRejects(() => as(db, A, role, () => db.query(`select public.push_drop_token($1)`, [TOKEN_B])));
  }
  assert(await claim(db, "message", id), "the row was not consumed by the refused calls");
});

Deno.test("a failing pg_net never blocks the insert; bad dispatch URLs are refused", async () => {
  const db = await setup();
  await enable(db);
  await db.exec("insert into net.fail values (true)");
  const id = await message(db);
  assert(id);
  await assertRejects(() =>
    db.exec(`update admin_private.push_config set dispatch_url = 'https://evil.example.com/functions/v1/push-dispatch'`));
});

Deno.test("unread badge counts unread incoming messages, not banned senders", async () => {
  const db = await setup();
  await db.exec("grant select on public.messages, public.profiles to authenticated");
  await message(db, "1"); await message(db, "2");
  await message(db, "x", C, B);
  await message(db, "mine", B, A);
  await db.exec(`update public.messages set is_read = true where body = '2'`);
  await db.exec(`update public.profiles set is_banned = true where id = '${C}'`);
  const r = await as(db, B, "authenticated", () => db.query<{ n: number }>("select public.unread_dm_count() as n"));
  assertEquals(r.rows[0].n, 1);
  await assertRejects(() => as(db, null, "anon", () => db.query("select public.unread_dm_count()")));
});
