// Run: deno test -A tools/deployment/tests/live_followers_notice_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
// story_open_to, the rule of who may watch, comes from here.
const STORY = new URL("../../../supabase/migrations/202612170001_story_mentions_and_edits.sql", import.meta.url);
const MIGRATION = new URL("../../../supabase/migrations/202612210001_live_followers_notice.sql", import.meta.url);
const TITLE = new URL("../../../supabase/migrations/202612230007_live_title_default.sql", import.meta.url);
const id = (n: number) => `00000000-0000-4000-8000-0000000000${(16 + n).toString(16)}`;
// The host, and who follows them: a fan, one who muted their posts, one who
// muted their stories, one they hide stories from, one blocked, one banned.
// The stranger follows nobody.
const [HOST, FAN, POSTS, STORIES, HIDDEN, BLOCKED, BANNED, STRANGER] = [1, 2, 3, 4, 5, 6, 7, 8].map(id);
const BASE = `
create role anon; create role authenticated; create schema auth;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth, public to anon, authenticated; grant execute on function auth.uid() to anon, authenticated;
create table public.profiles(id uuid primary key, username text, is_private boolean default false, is_banned boolean default false);
create table public.follows(follower_id uuid, following_id uuid, primary key(follower_id, following_id));
create table public.story_hides(owner_id uuid, viewer_id uuid);
create table public.user_mutes(user_id uuid, muted_id uuid, mute_posts boolean default false, mute_stories boolean default false);
create table public.stories(id uuid primary key, user_id uuid, mentions uuid[], moderation_status text, expires_at timestamptz);
create table public.notifications(id uuid primary key default gen_random_uuid(), user_id uuid, actor_id uuid, actor_name text,
  type text, message text, is_read boolean default false, created_at timestamptz default now(), post_id uuid);
create table public.live_streams(id uuid primary key default gen_random_uuid(), user_id uuid, title text not null, is_live boolean default false,
  viewer_count int default 0, started_at timestamptz, ended_at timestamptz, room_name text, last_heartbeat_at timestamptz);
create function public.social_pair_blocked(a uuid, b uuid) returns boolean language sql stable as $$ select '${BLOCKED}' in (a, b) $$;
-- 100 followers in the app; one is enough here.
create function public.can_go_live() returns boolean language sql stable security definer as $$
  select exists(select 1 from public.follows where following_id = auth.uid()) $$;
insert into public.profiles(id, username, is_banned) values ('${HOST}','host',false),('${FAN}','fan',false),('${POSTS}','posts',false),
  ('${STORIES}','stories',false),('${HIDDEN}','hidden',false),('${BLOCKED}','blocked',false),('${BANNED}','banned',true),('${STRANGER}','stranger',false);
insert into public.follows select id, '${HOST}' from public.profiles where id not in ('${HOST}', '${STRANGER}');
insert into public.user_mutes values ('${POSTS}','${HOST}',true,false),('${STORIES}','${HOST}',false,true);
insert into public.story_hides values ('${HOST}','${HIDDEN}');`;

type Row = Record<string, unknown>;
async function open() {
  const db = new PGlite(); await db.exec(BASE); await db.exec(await Deno.readTextFile(STORY));
  // Twice: a migration that stopped half way can be run again.
  for (const file of [MIGRATION, MIGRATION, TITLE, TITLE]) await db.exec(await Deno.readTextFile(file));
  const as = async (u: string | null, sql: string): Promise<Row[]> => {
    await db.exec(u ? "set role authenticated" : "set role anon"); await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [u ?? ""]);
    try { return (await db.query<Row>(sql)).rows; } finally { await db.exec("reset role"); await db.exec("select set_config('request.jwt.claim.sub', '', false)"); }
  };
  const start = async () => (await as(HOST, "select public.start_live() r"))[0].r as { id: string; room: string };
  const told = async () => (await db.query<{ u: string }>(
    "select p.username as u from public.notifications n join public.profiles p on p.id = n.user_id where n.type = 'live' order by 1")).rows.map((r) => r.u);
  return { db, as, start, told };
}

Deno.test("a live tells the followers who may watch it", async () => {
  const { db, start, told } = await open();
  const live = await start();
  assertEquals(live.room, `live_${live.id}`);
  assertEquals(await told(), ["fan", "posts"]);
  assertEquals((await db.query("select distinct actor_id, actor_name, message from public.notifications")).rows,
    [{ actor_id: HOST, actor_name: "host", message: "host live эхлүүллээ" }]);
});

Deno.test("a live needs no title, also where the table wants one", async () => {
  const { db, start } = await open();
  await start();
  assertEquals((await db.query("select title, is_live from public.live_streams")).rows, [{ title: "Live", is_live: true }]);
  // A server without the column, or with a default of its own, stays as it is.
  await db.exec("alter table public.live_streams alter column title set default 'Mine'");
  await db.exec(await Deno.readTextFile(TITLE));
  await start();
  assertEquals((await db.query("select title from public.live_streams where is_live")).rows, [{ title: "Mine" }]);
  await db.exec("alter table public.live_streams drop column title");
  await db.exec(await Deno.readTextFile(TITLE));
  await start();
});

Deno.test("once an hour: starting again rings nobody twice", async () => {
  const { db, start, told } = await open();
  const first = await start();
  await start();
  assertEquals(await told(), ["fan", "posts"]);
  assertEquals((await db.query(`select is_live from public.live_streams where id = '${first.id}'`)).rows, [{ is_live: false }]);
  // The host may rewrite their own lives (the old app did); the hour holds.
  await db.exec("update public.live_streams set started_at = now() - interval '2 hours'");
  await start();
  assertEquals(await told(), ["fan", "posts"]);
  // An hour later they hear of the next one.
  await db.exec("update public.notifications set created_at = now() - interval '61 minutes'");
  await start();
  assertEquals(await told(), ["fan", "fan", "posts", "posts"]);
});

Deno.test("at most 5000 people per live", async () => {
  const { db, start } = await open();
  await db.exec(`insert into public.profiles(id, username) select gen_random_uuid(), 'many' || n from generate_series(1, 5000) n;
    insert into public.follows select id, '${HOST}' from public.profiles where username like 'many%';`);
  await start();
  assertEquals((await db.query<{ n: number }>("select count(*)::int n from public.notifications where type = 'live'")).rows[0].n, 5000);
});

Deno.test("nobody without the right starts a live or rings anybody", async () => {
  const { as, told } = await open();
  await assertRejects(() => as(STRANGER, "select public.start_live()"), Error, "Live needs at least 100 followers");
  await assertRejects(() => as(null, "select public.start_live()"), Error, "permission denied");
  assertEquals(await told(), []);
});
