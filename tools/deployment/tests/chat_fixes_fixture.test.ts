// Run: deno test -A tools/deployment/tests/chat_fixes_fixture.test.ts
import { readdirSync, readFileSync } from "node:fs";
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const DIR = new URL("../../../supabase/migrations/", import.meta.url);
const text = (file: string) => readFileSync(new URL(file, DIR), "utf8");
const MIGRATION = text("202612230003_chat_fixes.sql");
// What it is applied on: the requests of 202612160001.
const REQUESTS = text("202612160001_requests_story_stickers_instants.sql")
  .split("-- ── Message requests ──")[1].split("-- ── End of message requests ──")[0];
/** A function as the server has it after every migration: a later one that
 * writes it anew has to keep what is tested here. */
const newest = (name: string) =>
  readdirSync(DIR).sort().flatMap((file) =>
    text(file).match(new RegExp(`create or replace function public\\.${name}\\([\\s\\S]*?\\$(function)?\\$;`, "g")) ?? []
  ).at(-1)!;

const id = (n: number) => `00000000-0000-4000-8000-0000000000${(16 + n).toString(16)}`;
// The founder; a tester who follows him; a stranger; a moderator; somebody
// whose answer he declined.
const [FOUNDER, TESTER, STRANGER, MOD, DECLINED] = [1, 2, 3, 4, 5].map(id);
const GROUP = id(20), PHOTO = `${TESTER}/1.jpg`, CLIP = `${TESTER}/2.mp4`, VOICE = `${TESTER}/3.m4a`;
const BASE = `
create role anon; create role authenticated; create schema auth; create schema storage;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth, storage, public to anon, authenticated; grant execute on function auth.uid() to anon, authenticated;
create table public.profiles(id uuid primary key, username text, dm_policy text default 'requests', is_private boolean default false,
  is_banned boolean default false, is_admin boolean default false);
create table public.messages(id uuid primary key default gen_random_uuid(), sender_id uuid, receiver_id uuid, body text not null, is_read boolean default false,
  created_at timestamptz default now(), note_text text, story_media_url text, venue_ref text, media_path text, reply_to uuid);
create table public.dm_requests(requester_id uuid, target_id uuid, status text default 'pending', created_at timestamptz default now(), primary key(requester_id, target_id));
create table public.follows(follower_id uuid, following_id uuid); create table public.follow_requests(requester_id uuid, target_id uuid);
create table public.dm_chat_state(user_id uuid, partner_id uuid, hidden_at timestamptz, primary key(user_id, partner_id));
create table public.group_members(group_id uuid, user_id uuid);
create table public.group_messages(id uuid primary key default gen_random_uuid(), group_id uuid, sender_id uuid, body text, media_path text);
create table public.reports(id uuid primary key default gen_random_uuid(), reporter_id uuid, target_type text, target_id uuid, target_author_id uuid, target_snapshot jsonb);
create table public.venue_catalog(ref text);
create table storage.objects(bucket_id text, name text, primary key(bucket_id, name));
create function public.social_active() returns boolean language sql stable as $$ select true $$;
create function public.social_pair_blocked(a uuid, b uuid) returns boolean language sql stable as $$ select false $$;
create function public.can_view_author(p uuid) returns boolean language sql stable as $$ select true $$;
create function public.social_media_readable(b text, n text) returns boolean language sql stable as $$ select true $$;
create function public.is_admin() returns boolean language sql stable security definer as $$ select exists(select 1 from public.profiles where id = auth.uid() and is_admin) $$;
create function public.chat_media_readable(p_name text) returns boolean language sql stable as $$ select false $$;
create function public.ugc_report_capture() returns trigger language plpgsql as $$ begin return new; end $$;
create trigger ugc_report_capture before insert on public.reports for each row execute function public.ugc_report_capture();
grant select, insert, update on all tables in schema public to authenticated; grant select on storage.objects to authenticated;
alter table public.messages enable row level security; create policy seen on public.messages for select using (auth.uid() in (sender_id, receiver_id));
alter table public.group_messages enable row level security; create policy seen on public.group_messages for select
  using (exists(select 1 from public.group_members g where g.group_id = group_messages.group_id and g.user_id = auth.uid()));
alter table storage.objects enable row level security; create policy chat_media_read on storage.objects for select to authenticated
  using (bucket_id = 'chat' and public.chat_media_readable(name));
insert into public.profiles(id, username) values ('${FOUNDER}','founder'), ('${TESTER}','tester'), ('${STRANGER}','stranger'), ('${MOD}','mod'), ('${DECLINED}','declined');
update public.profiles set is_admin = true where username = 'mod';
insert into public.follows values ('${TESTER}', '${FOUNDER}');
insert into storage.objects values ('chat', '${PHOTO}'), ('chat', '${CLIP}'), ('chat', '${CLIP}.thumb.jpg'), ('chat', '${VOICE}');
insert into public.group_members values ('${GROUP}', '${FOUNDER}'), ('${GROUP}', '${TESTER}');`;

type Row = Record<string, unknown>;
/** [before] is what was there already when the migration comes. */
async function open(before = "") {
  const db = new PGlite(); await db.exec(BASE); await db.exec(REQUESTS);
  if (before) await db.exec(before);
  // Twice: a migration that stopped half way can be run again.
  for (let i = 0; i < 2; i++) await db.exec(MIGRATION);
  for (const name of ["get_relationship", "send_chat_message", "chat_media_readable", "ugc_report_capture"]) await db.exec(newest(name));
  const as = async (u: string | null, sql: string): Promise<Row[]> => {
    await db.exec(u ? "set role authenticated" : "set role anon"); await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [u ?? ""]);
    try { return (await db.query<Row>(sql)).rows; } finally { await db.exec("reset role"); await db.exec("select set_config('request.jwt.claim.sub', '', false)"); }
  };
  const list = async (sql: string) => (await db.query<Row>(sql)).rows.map((r) => Object.values(r)[0]);
  const state = async (me: string, to: string) => {
    const r = (await as(me, `select public.get_relationship('${to}') r`))[0].r as Row;
    return [r.dm_state, r.can_message];
  };
  const write = (me: string, to: string, body = "hi") => as(me, `select public.send_direct_message('${to}', '${body}')`);
  const requests = () => list("select p.username || ':' || r.status from public.dm_requests r join public.profiles p on p.id = r.requester_id order by 1");
  return { db, as, list, state, write, requests };
}

Deno.test("an answer to somebody who wrote first is an ordinary message", async () => {
  const { state, write, requests } = await open();
  assertEquals(await state(TESTER, FOUNDER), ["new", true]);
  // The tester follows him, so the founder may write without a request.
  await write(FOUNDER, TESTER);
  assertEquals(await state(TESTER, FOUNDER), ["accepted", true]);
  await write(TESTER, FOUNDER, "answer");
  assertEquals(await requests(), []);
  assertEquals(await state(FOUNDER, TESTER), ["accepted", true]);
  // Somebody nobody wrote to still asks first.
  await write(STRANGER, FOUNDER);
  assertEquals(await requests(), ["stranger:pending"]);
  assertEquals(await state(STRANGER, FOUNDER), ["requested", true]);
  assertEquals(await state(FOUNDER, STRANGER), ["incoming", false]);
  await assertRejects(() => write(FOUNDER, STRANGER), Error, "Message unavailable");
});

Deno.test("the pairs already stuck are let go; a decline stays one", async () => {
  const wrote = (from: string, to: string, hoursAgo = 0) =>
    `insert into public.messages(sender_id, receiver_id, body, created_at) values ('${from}', '${to}', 'x', now() - interval '${hoursAgo} hours');`;
  const asked = (from: string, status: string) =>
    `insert into public.dm_requests(requester_id, target_id, status, created_at) values ('${from}', '${FOUNDER}', '${status}', now() - interval '1 hour'); ${wrote(from, FOUNDER, 1)}`;
  const { db, state, requests } = await open(
    wrote(FOUNDER, TESTER, 2) + asked(TESTER, "pending") + wrote(FOUNDER, DECLINED, 2) + asked(DECLINED, "declined") + asked(STRANGER, "pending"));
  assertEquals(await requests(), ["declined:declined", "stranger:pending", "tester:accepted"]);
  assertEquals([await state(FOUNDER, TESTER), await state(TESTER, FOUNDER)], [["accepted", true], ["accepted", true]]);
  // He said no to the answer: it is not reopened by what he wrote before,
  // and their messages do not open it for him either.
  assertEquals([await state(DECLINED, FOUNDER), await state(FOUNDER, DECLINED)], [["requested", false], ["new", true]]);
  // Writing to them again does.
  await db.exec(wrote(FOUNDER, DECLINED));
  assertEquals(await state(DECLINED, FOUNDER), ["accepted", true]);
});

Deno.test("a deleted chat keeps its old messages hidden, whatever is sent next", async () => {
  const { as, list, write } = await open();
  await write(FOUNDER, TESTER);
  const hidden = "2026-12-01 00:00:00+00";
  await as(FOUNDER, `insert into public.dm_chat_state values ('${FOUNDER}', '${TESTER}', '${hidden}')`);
  await as(TESTER, `select public.send_chat_message('${FOUNDER}', '', '${PHOTO}')`);
  assertEquals(await list(`select hidden_at = '${hidden}' from public.dm_chat_state`), [true]);
  assertEquals(await list("select body from public.messages where media_path is not null"), ["📷 Зураг"]);
  await assertRejects(() => as(null, `select public.send_chat_message('${FOUNDER}', 'x')`), Error, "permission denied");
});

Deno.test("a moderator opens what was reported in a chat or a group, and nothing else", async () => {
  const { db, as } = await open();
  const files = async (u: string) => (await as(u, "select name from storage.objects order by 1")).map((r) => r.name);
  const [message, voice] = [id(31), id(32)];
  await db.exec(`insert into public.messages(id, sender_id, receiver_id, body, media_path) values ('${message}', '${TESTER}', '${FOUNDER}', 'clip', '${CLIP}');
    insert into public.group_messages(id, group_id, sender_id, body, media_path) values ('${voice}', '${GROUP}', '${TESTER}', 'voice', '${VOICE}')`);
  assertEquals(await files(MOD), []);
  assertEquals(await files(FOUNDER), [CLIP, `${CLIP}.thumb.jpg`, VOICE]);
  const report = (u: string, type: string, target: string) =>
    as(u, `insert into public.reports(reporter_id, target_type, target_id) values ('${u}', '${type}', '${target}')`);
  await report(FOUNDER, "message", message);
  assertEquals(await files(MOD), [CLIP, `${CLIP}.thumb.jpg`]);
  await report(FOUNDER, "group_message", voice);
  assertEquals(await files(MOD), [CLIP, `${CLIP}.thumb.jpg`, VOICE]);
  assertEquals(await files(STRANGER), []);
  // Only somebody in the group can report what is in it.
  await assertRejects(() => report(STRANGER, "group_message", voice), Error, "Report target unavailable");
});
