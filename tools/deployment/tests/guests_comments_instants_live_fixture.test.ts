// Run: deno test -A tools/deployment/tests/guests_comments_instants_live_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const id = (n: number) => `00000000-0000-4000-8000-00000000000${n}`;
const [HOST, VIEWER, LIVE] = [1, 2, 3].map(id);
const BASE = `
create role anon; create role authenticated; create schema auth; create schema cron;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth, public to anon, authenticated;
create table cron.job(name text primary key, schedule text, command text);
create function cron.schedule(n text, s text, c text) returns bigint language sql as $$
  insert into cron.job values (n, s, c) on conflict (name) do update set command = excluded.command returning 1::bigint $$;
create table public.profiles(id uuid primary key, username text, is_banned boolean default false, is_admin boolean default false, last_seen_at timestamptz, fcm_token text);
create table public.comments(id serial, user_id uuid, body text, created_at timestamptz default now());
create table public.instants(id serial, expires_at timestamptz);
create table public.blocks(blocker_id uuid, blocked_id uuid);
create table public.live_streams(id uuid, user_id uuid, room_name text, is_live boolean);
create function public.social_pair_blocked(a uuid, b uuid) returns boolean language sql stable as $$
  select exists(select 1 from blocks where (blocker_id=a and blocked_id=b) or (blocker_id=b and blocked_id=a)) $$;
grant select on public.profiles to anon, authenticated; grant insert on public.comments to authenticated;
grant usage on sequence public.comments_id_seq to authenticated;
insert into public.profiles(id, username) values ('${HOST}', 'host'), ('${VIEWER}', 'viewer');
insert into public.live_streams values ('${LIVE}', '${HOST}', 'live_room', true);
insert into public.instants(expires_at) values (now() - interval '1 hour'), (now() + interval '1 hour');`;

async function open() {
  const db = new PGlite();
  await db.exec(BASE);
  // PGlite has no pg_cron; the schema above stands in for it.
  const sql = (await Deno.readTextFile(new URL("../../../supabase/migrations/202612230107_guests_comments_instants_live.sql", import.meta.url)))
    .replace("create extension if not exists pg_cron;", "");
  for (let i = 0; i < 2; i++) await db.exec(sql);
  const as = async (user: string | null, query: string) => {
    await db.query("select set_config('request.jwt.claim.sub', $1, false)", [user ?? ""]);
    await db.exec(`set role ${user ? "authenticated" : "anon"}`);
    try { return (await db.query<Record<string, unknown>>(query)).rows; } finally { await db.exec("reset role"); }
  };
  return { db, as };
}

Deno.test("a guest reads names, not who was here when or who runs the app", async () => {
  const { as } = await open();
  assertEquals((await as(null, "select id, username from public.profiles where not is_banned")).length, 2);
  for (const column of ["last_seen_at", "is_admin", "fcm_token", "*"]) {
    await assertRejects(() => as(null, `select ${column} from public.profiles`), Error, "permission denied");
  }
  assertEquals((await as(VIEWER, "select * from public.profiles")).length, 2);
});

Deno.test("thirty comments a minute, then a pause; others are not held up", async () => {
  const { db, as } = await open();
  const say = (who: string) => as(who, `insert into public.comments(user_id, body) values ('${who}', 'hi')`);
  for (let i = 0; i < 30; i++) await say(VIEWER);
  await assertRejects(() => say(VIEWER), Error, "Slow down");
  await say(HOST);
  await db.exec("update public.comments set created_at = now() - interval '2 minutes'");
  await say(VIEWER);
});

Deno.test("the hourly job, planned once, removes only photos whose day is over", async () => {
  const { db } = await open();
  const jobs = (await db.query<{ command: string }>("select command from cron.job")).rows;
  assertEquals(jobs.length, 1);
  await db.exec(jobs[0].command);
  assertEquals((await db.query("select id from public.instants")).rows, [{ id: 2 }]);
});

Deno.test("only the host of a running live, and only for a person they blocked", async () => {
  const { db, as } = await open();
  const room = async (me: string, user: string) => (await as(me, `select public.live_room_to_clear('${LIVE}', '${user}') as r`))[0].r;
  assertEquals(await room(HOST, VIEWER), null);
  await db.exec(`insert into public.blocks values ('${HOST}', '${VIEWER}')`);
  assertEquals(await room(HOST, VIEWER), "live_room");
  assertEquals(await room(VIEWER, HOST), null);
  await assertRejects(() => as(null, `select public.live_room_to_clear('${LIVE}', '${VIEWER}')`), Error, "permission denied");
  await db.exec("update public.live_streams set is_live = false");
  assertEquals(await room(HOST, VIEWER), null);
});
