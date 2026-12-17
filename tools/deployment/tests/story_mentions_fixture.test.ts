// Run: deno test -A tools/deployment/tests/story_mentions_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const MIGRATION = new URL("../../../supabase/migrations/202612170001_story_mentions_and_edits.sql", import.meta.url);
const id = (n: number) => `00000000-0000-4000-8000-0000000000${(16 + n).toString(16)}`;
// The author; a follower; a stranger; someone blocked; someone hidden from; banned.
const [ANA, BAT, SARA, BLOCKED, HIDDEN, BANNED] = [1, 2, 3, 4, 5, 6].map(id);
const S1 = id(21), S2 = id(22), S3 = id(23), OLD = id(24), V1 = id(31);
const BASE = `
create role anon; create role authenticated; create schema auth;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated; grant execute on function auth.uid() to anon, authenticated;
create table public.profiles(id uuid primary key, username text, is_private boolean default false, is_banned boolean default false);
create table public.follows(follower_id uuid, following_id uuid);
create table public.story_hides(owner_id uuid, viewer_id uuid);
create table public.venue_catalog(ref text primary key, venue_id uuid, name text);
create table public.stories(id uuid primary key, user_id uuid references public.profiles(id), media_url text, caption text,
  venue_id uuid, venue_ref text, mentions uuid[] default '{}', moderation_status text default 'approved',
  view_count int default 0, expires_at timestamptz default now() + interval '1 day');
create table public.notifications(id uuid primary key default gen_random_uuid(), user_id uuid, actor_id uuid, actor_name text,
  type text, message text, is_read boolean default false, created_at timestamptz default now(), post_id uuid);
create function public.social_pair_blocked(a uuid, b uuid) returns boolean language sql stable as $$ select '${BLOCKED}' in (a, b) $$;
create function public.social_active() returns boolean language sql stable as $$ select auth.uid() is not null $$;
insert into public.profiles(id, username, is_banned) values ('${ANA}','ana',false),('${BAT}','bat',false),('${SARA}','sara',false),
  ('${BLOCKED}','blocked',false),('${HIDDEN}','hidden',false),('${BANNED}','banned',true);
insert into public.follows values ('${BAT}','${ANA}');
insert into public.story_hides values ('${ANA}','${HIDDEN}');
insert into public.venue_catalog values ('${V1}','${V1}','Sugar Lounge'),('osm:node:1',null,'Other');
grant usage on schema public to anon, authenticated;`;

async function open() {
  const db = new PGlite(); await db.exec(BASE); await db.exec(await Deno.readTextFile(MIGRATION));
  // Twice: a migration that stopped half way can be run again.
  await db.exec(await Deno.readTextFile(MIGRATION));
  const as = async <T>(u: string, fn: () => Promise<T>) => {
    await db.exec("set role authenticated"); await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [u]);
    try { return await fn(); } finally { await db.exec("reset role"); }
  };
  const told = async (story: string) => (await db.query<{ u: string }>(
    "select p.username as u from public.notifications n join public.profiles p on p.id = n.user_id where n.story_id = $1 and n.type = 'mention' order by 1", [story])).rows.map((r) => r.u);
  const add = (story: string, people: string[], status = "approved") => db.query(
    "insert into public.stories(id, user_id, mentions, moderation_status) values ($1, $2, $3::uuid[], $4)", [story, ANA, `{${people.join(",")}}`, status]);
  const edit = async (u: string, story: string, caption: string | null, venue: string | null, people: string[]) => (await as(u, () =>
    db.query<{ s: string }>("select public.edit_story($1, $2, $3, $4::uuid[]) as s", [story, caption, venue, `{${people.join(",")}}`]))).rows[0].s;
  return { db, as, told, add, edit };
}

Deno.test("only people who can open the story hear about it, once", async () => {
  const { db, told, add } = await open();
  await add(S1, [BAT, SARA, BAT, ANA, BLOCKED, HIDDEN, BANNED]);
  assertEquals(await told(S1), ["bat", "sara"]);
  // A private author: only the follower can see it.
  await db.exec(`update public.profiles set is_private = true where id = '${ANA}'`);
  await add(S2, [BAT, SARA]);
  assertEquals(await told(S2), ["bat"]);
  await db.exec(`update public.stories set view_count = 5 where id = '${S1}'`);
  assertEquals(await told(S1), ["bat", "sara"]);
  await db.exec(`delete from public.stories where id = '${S1}'`);
  assertEquals(await told(S1), []);
});

Deno.test("a held story tells nobody until it is let through", async () => {
  const { db, told, add } = await open();
  await add(S3, [BAT], "pending");
  assertEquals(await told(S3), []);
  await db.exec(`update public.stories set moderation_status = 'approved' where id = '${S3}'`);
  assertEquals(await told(S3), ["bat"]);
});

Deno.test("at most 20 people per story", async () => {
  const { db, told, add } = await open();
  await db.exec("insert into public.profiles(id, username) select gen_random_uuid(), 'many' || n from generate_series(1, 30) n");
  const many = (await db.query<{ id: string }>("select id from public.profiles where username like 'many%'")).rows.map((r) => r.id);
  await add(S1, many);
  assertEquals((await told(S1)).length, 20);
});

Deno.test("the author changes words, place and people; nobody else can", async () => {
  const { db, told, add, edit } = await open();
  await add(S1, [BAT]);
  assertEquals(await edit(ANA, S1, "  Шинэ үг  ", V1, [SARA, BAT, SARA, ANA]), "approved");
  const row = async () => (await db.query<Record<string, unknown>>(`select caption, venue_ref, venue_id, mentions from public.stories where id = '${S1}'`)).rows[0];
  assertEquals(await row(), { caption: "Шинэ үг", venue_ref: V1, venue_id: V1, mentions: [SARA, BAT] });
  assertEquals(await told(S1), ["bat", "sara"]); // bat is not told twice
  await edit(ANA, S1, "", null, []);
  assertEquals(await row(), { caption: null, venue_ref: null, venue_id: null, mentions: [] });
  // Tagging the same person again does not ring again.
  await edit(ANA, S1, null, "osm:node:1", [BAT]);
  assertEquals(await told(S1), ["bat", "sara"]);
  await assertRejects(() => edit(BAT, S1, "x", null, []), Error, "Story unavailable");
  await assertRejects(() => edit(ANA, S1, "x", "osm:none", []), Error, "Venue unavailable");
  await assertRejects(() => edit(ANA, S1, "x".repeat(601), null, []), Error, "Too long");
  await db.query("insert into public.stories(id, user_id, expires_at) values ($1, $2, now() - interval '1 minute')", [OLD, ANA]);
  await assertRejects(() => edit(ANA, OLD, "x", null, []), Error, "Story unavailable");
});

Deno.test("the app cannot call the helpers, or anything without an account", async () => {
  const { db, as, add } = await open();
  await add(S1, []);
  await assertRejects(() => as(ANA, () => db.query("select public.story_open_to($1, $2)", [ANA, BAT])), Error, "permission denied");
  await db.exec("set role anon");
  await assertRejects(() => db.query("select public.edit_story($1)", [S1]), Error, "permission denied");
  await db.exec("reset role");
});
