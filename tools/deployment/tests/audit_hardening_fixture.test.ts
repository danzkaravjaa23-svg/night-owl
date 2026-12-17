// Run: deno test -A tools/deployment/tests/audit_hardening_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assert, assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const MIGRATION = new URL("../../../supabase/migrations/202612190001_audit_hardening.sql", import.meta.url);
const id = (n: number) => `00000000-0000-4000-8000-0000000000${(16 + n).toString(16)}`;
// Two friends, a private person, and somebody who follows the private one.
const [ANA, BAT, PRIV, FAN] = [1, 2, 3, 4].map(id);
const POST = id(31), EVENT = id(32), GROUP = id(33), COMMENT = id(34);
const BASE = `
create role anon; create role authenticated; create schema auth;
create table auth.users(id uuid primary key, email text, raw_user_meta_data jsonb default '{}');
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth, public to anon, authenticated; grant execute on function auth.uid() to anon, authenticated;
create table public.profiles(id uuid primary key references auth.users(id) on delete cascade, username text unique, avatar_url text, full_name text,
  is_banned boolean default false, is_admin boolean default false, is_private boolean default false, last_seen_at timestamptz,
  followers_count int default 0, following_count int default 0, posts_count int default 0, created_at timestamptz);
create table public.posts(id uuid primary key default gen_random_uuid(), user_id uuid, likes_count int default 0, comments_count int default 0);
create table public.comments(id uuid primary key default gen_random_uuid(), post_id uuid, user_id uuid, body text, likes_count int default 0, created_at timestamptz default now());
create table public.venues(id uuid primary key default gen_random_uuid(), name text, rating numeric default 0, review_count int default 0, checkin_count int default 0);
create table public.stories(id uuid primary key default gen_random_uuid(), user_id uuid, caption text, view_count int default 0,
  created_at timestamptz default now(), expires_at timestamptz default now() + interval '24 hours');
create table public.events(id uuid primary key default gen_random_uuid(), title text, organizer_id uuid, attendee_count int default 0);
create table public.event_rsvps(event_id uuid, user_id uuid, status text default 'going', primary key(event_id, user_id));
create table public.live_streams(id uuid primary key default gen_random_uuid(), user_id uuid, viewer_count int default 0);
create table public.group_messages(id uuid primary key default gen_random_uuid(), group_id uuid, sender_id uuid, body text, created_at timestamptz default now());
create table public.messages(id uuid primary key default gen_random_uuid(), sender_id uuid, receiver_id uuid, body text, is_read boolean not null default false,
  reply_to uuid, created_at timestamptz default now());
create table public.notifications(id uuid primary key default gen_random_uuid(), user_id uuid, actor_id uuid, actor_name text, type text, message text, post_id uuid,
  created_at timestamptz default now());
create table public.follows(id uuid primary key default gen_random_uuid(), follower_id uuid, following_id uuid, unique(follower_id, following_id));
create table public.likes(post_id uuid, user_id uuid, primary key(post_id, user_id));
create table public.comment_likes(comment_id uuid, user_id uuid, primary key(comment_id, user_id));
create table public.chat_state(user_id uuid, partner_id uuid, hidden_at timestamptz);
${["dm_requests(target_id uuid)", "follow_requests(requester_id uuid, target_id uuid)", "group_members(user_id uuid)", "live_comments(user_id uuid)", "place_collections(user_id uuid)",
  "saved_posts(post_id uuid)", "story_likes(user_id uuid)", "venue_reviews(user_id uuid)", "message_reactions(user_id uuid)", "instant_views(viewer_id uuid)",
  "dm_chat_state(partner_id uuid)", "dm_pinned_messages(message_id uuid, user_high uuid)", "dm_message_hides(message_id uuid)", "story_hides(viewer_id uuid)",
  "user_mutes(muted_id uuid)", "saved_collection_posts(user_id uuid)"].map((t) => `create table public.${t};`).join("\n")}
create function public.my_chat_state() returns table(partner_id uuid, hidden_at timestamptz) language sql stable security definer as $$
  select partner_id, hidden_at from public.chat_state where user_id = auth.uid() $$;
create function public.is_admin() returns boolean language sql stable security definer as $$
  select exists(select 1 from public.profiles where id = auth.uid() and is_admin) $$;
create function public.story_hidden_from_me(p uuid) returns boolean language sql stable as $$ select false $$;
create function public.can_view_author(p_author uuid) returns boolean language sql stable security definer as $$
  select exists(select 1 from public.profiles p where p.id = p_author and (p.id = auth.uid() or not p.is_private
    or exists(select 1 from public.follows f where f.follower_id = auth.uid() and f.following_id = p.id))) $$;
create function public.update_likes_count() returns trigger language plpgsql security definer as $$ begin
  update posts set likes_count = likes_count + case when tg_op = 'INSERT' then 1 else -1 end where id = coalesce(new.post_id, old.post_id); return null; end $$;
create function public.increment_viewer(p uuid) returns void language sql security definer as $$ select $$;
create trigger on_like after insert or delete on public.likes for each row execute function public.update_likes_count();
create function public.handle_new_user() returns trigger language plpgsql security definer as $$ begin return new; end $$;
create function public.push_claim(p_kind text, p_id uuid) returns text language plpgsql as $$ declare kind_type text := p_kind; begin
  return case when kind_type in ('follow', 'follow_request') then '/creator/' else '/notifications' end; end $$;
create function public.create_like_notification() returns trigger language plpgsql as $$ begin return new; end $$;
create function public.create_comment_like_notification() returns trigger language plpgsql as $$ begin return new; end $$;
create function public.create_follow_notification() returns trigger language plpgsql as $$ begin return new; end $$;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();
create trigger on_like_notify after insert on public.likes for each row execute function public.create_like_notification();
create trigger on_comment_like_notify after insert on public.comment_likes for each row execute function public.create_comment_like_notification();
create trigger on_follow_notify after insert on public.follows for each row execute function public.create_follow_notification();
insert into auth.users(id, email) values ('${ANA}','ana@a.mn'), ('${BAT}','bat@a.mn'), ('${PRIV}','priv@a.mn'), ('${FAN}','fan@a.mn');
insert into public.profiles(id, username, is_private) values ('${ANA}','ana',false), ('${BAT}','Old Name',false), ('${PRIV}','priv',true), ('${FAN}','fan',false);
insert into public.posts(id, user_id) values ('${POST}','${ANA}'); insert into public.comments(id, post_id, user_id, body) values ('${COMMENT}','${POST}','${ANA}','hi');
insert into public.events(id, title, attendee_count) values ('${EVENT}','Party', 7); insert into public.event_rsvps values ('${EVENT}','${ANA}','going'), ('${EVENT}','${FAN}','interested');
alter table public.follows enable row level security; create policy seen on public.follows for select using (true); create policy put on public.follows for insert with check (true);
alter table public.live_streams enable row level security; create policy seen on public.live_streams for select using (true); create policy put on public.live_streams for insert with check (true);
grant select, insert, update, delete on all tables in schema public to anon, authenticated;`;

type Row = Record<string, unknown>;
async function open() {
  const db = new PGlite(); await db.exec(BASE);
  // Twice: a migration that stopped half way can be run again.
  for (let i = 0; i < 2; i++) await db.exec(await Deno.readTextFile(MIGRATION));
  const as = async (u: string | null, sql: string): Promise<Row[]> => {
    await db.exec(u ? "set role authenticated" : "set role anon"); await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [u ?? ""]);
    try { return (await db.query<Row>(sql)).rows; } finally { await db.exec("reset role"); await db.exec("select set_config('request.jwt.claim.sub', '', false)"); }
  };
  const one = async (sql: string) => (await db.query<Row>(sql)).rows[0];
  return { db, as, one };
}

Deno.test("counts cannot be written by a phone, only by the server", async () => {
  const { as, one } = await open();
  await as(ANA, `update public.profiles set followers_count = 9999, following_count = 1, posts_count = 5, full_name = 'Ana' where id = '${ANA}'`);
  assertEquals(await one(`select followers_count f, following_count g, posts_count p, full_name n from public.profiles where id = '${ANA}'`), { f: 0, g: 0, p: 0, n: "Ana" });
  await as(ANA, `insert into public.posts(user_id, likes_count, comments_count) values ('${ANA}', 500, 500)`);
  await as(ANA, `insert into public.comments(post_id, user_id, body, likes_count) values ('${POST}', '${ANA}', 'x', 500)`);
  await as(ANA, `insert into public.venues(name, rating, review_count, checkin_count) values ('Bar', 5, 900, 900)`);
  await as(ANA, `insert into public.stories(user_id, view_count) values ('${ANA}', 900)`);
  await as(ANA, `insert into public.events(title, attendee_count) values ('Mine', 900)`);
  await as(ANA, `insert into public.live_streams(user_id, viewer_count) values ('${ANA}', 900)`);
  assertEquals(await one(`select (select max(likes_count + comments_count) from public.posts) p, (select max(likes_count) from public.comments) c,
    (select max(rating + review_count + checkin_count)::int from public.venues) v, (select max(view_count) from public.stories) s,
    (select max(attendee_count) from public.events where title = 'Mine') e, (select max(viewer_count) from public.live_streams) l`), { p: 0, c: 0, v: 0, s: 0, e: 0, l: 0 });
  await as(BAT, `insert into public.likes values ('${POST}', '${BAT}')`);
  assertEquals((await one(`select likes_count n from public.posts where id = '${POST}'`)).n, 1);
  await as(ANA, `update public.posts set likes_count = 77 where id = '${POST}'`);
  assertEquals((await one(`select likes_count n from public.posts where id = '${POST}'`)).n, 1);
});

Deno.test("who is going to an event is counted", async () => {
  const { as, one } = await open();
  const going = async () => (await one(`select attendee_count n from public.events where id = '${EVENT}'`)).n;
  assertEquals(await going(), 1); // was 7, only Ana said she is going
  await as(BAT, `insert into public.event_rsvps values ('${EVENT}', '${BAT}', 'going')`);
  assertEquals(await going(), 2);
  await as(BAT, `update public.event_rsvps set status = 'interested' where user_id = '${BAT}'`);
  assertEquals(await going(), 1);
  await as(ANA, `delete from public.event_rsvps where user_id = '${ANA}'`);
  assertEquals(await going(), 0);
});

Deno.test("dates: a story lives a day, nothing is from the future", async () => {
  const { as, one } = await open();
  await as(ANA, `insert into public.stories(user_id, created_at, expires_at) values ('${ANA}', now() + interval '9 days', now() + interval '400 days')`);
  const day = `select bool_and(expires_at between now() + interval '23 hours' and now() + interval '25 hours' and created_at <= now()) ok from public.stories`;
  assertEquals((await one(day)).ok, true);
  await as(ANA, `update public.stories set expires_at = now() + interval '400 days', created_at = now() + interval '1 day', caption = 'x'`);
  assertEquals((await one(day)).ok, true);
  assertEquals((await one("select caption from public.stories")).caption, "x");
  await as(ANA, `insert into public.comments(post_id, user_id, body, created_at) values ('${POST}', '${ANA}', 'later', now() + interval '1 year')`);
  await as(ANA, `insert into public.group_messages(group_id, sender_id, body, created_at) values ('${GROUP}', '${ANA}', 'later', now() + interval '1 year')`);
  assertEquals((await one(`select (select bool_and(created_at <= now()) from public.comments) and (select bool_and(created_at <= now()) from public.group_messages) ok`)).ok, true);
});

Deno.test("group messages: length and pace", async () => {
  const { as } = await open();
  const send = (body: string, n = 1) => as(ANA, `insert into public.group_messages(group_id, sender_id, body) select '${GROUP}', '${ANA}', ${body} from generate_series(1, ${n})`);
  await send("repeat('a', 4000)");
  await assertRejects(() => send("repeat('a', 4001)"), Error, "Invalid message");
  await assertRejects(() => send("'   '"), Error, "Invalid message");
  for (let i = 0; i < 29; i++) await send("'x'");
  await assertRejects(() => send("'x'"), Error, "Slow down");
});

Deno.test("usernames: small letters, one person each, old ones may stay", async () => {
  const { as, one } = await open();
  const name = (u: string, n: string) => as(u, `update public.profiles set username = '${n}' where id = '${u}'`);
  await assertRejects(() => name(FAN, "ANA"), Error, "unique");
  for (const bad of ["ab", "a b<c>", "x".repeat(21), "ана"]) await assertRejects(() => name(FAN, bad), Error, "Invalid username");
  await name(FAN, " Fan_1.x ");
  assertEquals((await one(`select username u from public.profiles where id = '${FAN}'`)).u, "fan_1.x");
  await as(BAT, `update public.profiles set full_name = 'Bat' where id = '${BAT}'`); // "Old Name" breaks the rule
  assertEquals(await one(`select username u, full_name n from public.profiles where id = '${BAT}'`), { u: "Old Name", n: "Bat" });
});

Deno.test("everybody can sign up, also with a name that is taken", async () => {
  const { db, one } = await open();
  const join = async (n: number, email: string | null, meta = "{}") => {
    await db.query("insert into auth.users(id, email, raw_user_meta_data) values ($1, $2, $3)", [id(n), email, meta]);
    return (await one(`select username u from public.profiles where id = '${id(n)}'`)).u as string;
  };
  const placeholder = /^(?=.*\d[a-z])[a-z0-9]{10}$/; // UserProfile.isPlaceholderUsername
  assertEquals(await join(10, "Dorj.B+x@a.mn"), "dorj.bx");
  for (const [n, email] of [[11, "ana@other.mn"], [12, "ANA@third.mn"], [13, "x@a.mn"], [14, null], [15, "дорж@a.mn"]] as const) {
    const got = await join(n, email); assert(placeholder.test(got), got);
  }
  assertEquals(await join(16, "q@a.mn", '{"username":"Chosen"}'), "chosen");
  assertEquals((await join(17, `${"long".repeat(9)}@a.mn`)).length, 20);
});

Deno.test("one notice a day for the same like or follow", async () => {
  const { db, as, one } = await open();
  const notices = async () => (await one("select count(*)::int n from public.notifications")).n;
  for (let i = 0; i < 3; i++) {
    await as(BAT, `insert into public.likes values ('${POST}', '${BAT}')`); await as(BAT, "delete from public.likes");
    await as(BAT, `insert into public.comment_likes values ('${COMMENT}', '${BAT}')`); await as(BAT, "delete from public.comment_likes");
    await as(BAT, `insert into public.follows(follower_id, following_id) values ('${BAT}', '${ANA}')`); await db.exec("delete from public.follows");
  }
  assertEquals(await notices(), 3);
  assertEquals((await db.query<Row>("select message m from public.notifications order by m")).rows.map((r) => r.m),
    ["Old Name таны постыг лайкласан", "Old Name таны сэтгэгдлийг лайкласан", "Old Name таныг дагаж эхэллээ"]);
  await as(FAN, `insert into public.likes values ('${POST}', '${FAN}')`);
  assertEquals(await notices(), 4); // another person
  await db.exec("update public.notifications set created_at = now() - interval '2 days'");
  await as(BAT, `insert into public.likes values ('${POST}', '${BAT}')`);
  assertEquals(await notices(), 5); // another day
});

Deno.test("a private person hears about a follow request", async () => {
  const { as, one } = await open();
  for (let i = 0; i < 2; i++) {
    await as(FAN, `insert into public.follow_requests values ('${FAN}', '${PRIV}')`); await as(FAN, "delete from public.follow_requests");
  }
  assertEquals(await one("select count(*)::int n, min(user_id::text) u, min(type) t, min(message) m from public.notifications"),
    { n: 1, u: PRIV, t: "follow_request", m: "fan таныг дагах хүсэлт илгээлээ" });
  assertEquals(await one(`select public.push_claim('follow', '${FAN}') f, public.push_claim('follow_request', '${FAN}') r`), { f: "/creator/", r: "/notifications" });
});

Deno.test("chats: unread per chat, and a deleted chat leaves the badge", async () => {
  const { db, as } = await open();
  await db.exec(`insert into public.messages(sender_id, receiver_id, body, is_read, created_at) values
    ('${BAT}','${ANA}','b1',true, now() - interval '5 minutes'), ('${BAT}','${ANA}','b2',false, now() - interval '4 minutes'),
    ('${BAT}','${ANA}','b3',false, now() - interval '3 minutes'), ('${ANA}','${FAN}','a1',false, now() - interval '2 minutes'),
    ('${FAN}','${ANA}','f1',false, now() - interval '9 minutes')`);
  const chats = async (u: string) => (await as(u, "select partner_username n, last_body b, unread_count::int c from public.dm_conversations()")).map((r) => [r.n, r.b, r.c]);
  const badge = async (u: string) => (await as(u, "select public.unread_dm_count() n"))[0].n;
  assertEquals(await chats(ANA), [["fan", "a1", 1], ["Old Name", "b3", 2]]);
  assertEquals(await chats(FAN), [["ana", "a1", 1]]);
  assertEquals(await badge(ANA), 3);
  await db.exec(`insert into public.chat_state values ('${ANA}','${BAT}', now() - interval '200 seconds')`);
  assertEquals((await chats(ANA))[1], ["Old Name", "b3", 1]); // only what came after
  await db.exec("update public.chat_state set hidden_at = now()");
  assertEquals(await badge(ANA), 1);
});

Deno.test("who a private person follows is for their followers", async () => {
  const { db, as } = await open();
  await db.exec(`insert into public.follows(follower_id, following_id) values ('${PRIV}','${ANA}'), ('${FAN}','${PRIV}'), ('${BAT}','${ANA}')`);
  const seen = async (u: string | null) => (await as(u, "select count(*)::int n from public.follows"))[0].n;
  assertEquals([await seen(PRIV), await seen(FAN), await seen(BAT), await seen(ANA), await seen(null)], [3, 3, 1, 2, 1]);
  await db.exec(`insert into public.live_streams(user_id) values ('${PRIV}'), ('${ANA}')`);
  const live = async (u: string | null) => (await as(u, "select count(*)::int n from public.live_streams"))[0].n;
  assertEquals([await live(FAN), await live(BAT), await live(null)], [2, 1, 1]);
});

Deno.test("guests only read, and unused functions are closed", async () => {
  const { as, one } = await open();
  await assertRejects(() => as(null, `update public.profiles set full_name = 'x'`), Error, "permission denied");
  await assertRejects(() => as(null, `insert into public.posts(user_id) values ('${ANA}')`), Error, "permission denied");
  assertEquals((await as(null, "select 1 from public.posts")).length, 1);
  await assertRejects(() => as(ANA, `select public.increment_viewer('${ANA}')`), Error, "permission denied");
  assertEquals((await one(`select proconfig::text c from pg_proc where proname = 'update_likes_count'`)).c, '{"search_path=public, pg_temp"}');
});
