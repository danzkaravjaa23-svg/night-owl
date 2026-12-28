// Run: deno test -A tools/deployment/tests/read_blocked_chats_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals } from "jsr:@std/assert@1.0.13";
const DIR = new URL("../../../supabase/migrations/", import.meta.url);
const MIGRATION = await Deno.readTextFile(new URL("202612280103_read_blocked_chats.sql", DIR));
const id = (n: number) => `00000000-0000-4000-8000-00000000000${n}`;
// Ana blocked Bat; Dorj blocked nobody; Ana and Sara blocked each other.
const [ANA, BAT, DORJ, SARA] = [1, 2, 3, 4].map(id);
const HEART = id(9);
const BASE = `
create role anon; create role authenticated; create schema auth; create schema account_private;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth, public to anon, authenticated;
create table public.profiles(id uuid primary key, username text, avatar_url text, last_seen_at timestamptz default now(), is_banned boolean);
create table public.messages(id uuid primary key default gen_random_uuid(), sender_id uuid, receiver_id uuid, body text, is_read boolean default false, created_at timestamptz default now());
create table public.message_reactions(message_id uuid, user_id uuid, emoji text);
create table public.blocks(blocker_id uuid, blocked_id uuid);
create function public.my_chat_state() returns table(partner_id uuid, hidden_at timestamptz) language sql stable as $$ select null::uuid, null::timestamptz where false $$;
create function public.social_active() returns boolean language sql stable as $$ select auth.uid() is not null $$;
create function account_private.my_blocked() returns setof uuid language sql stable security definer as $$
  select blocked_id from public.blocks where blocker_id = auth.uid() union all select blocker_id from public.blocks where blocked_id = auth.uid() $$;
create function account_private.who_blocked_me() returns setof uuid language sql stable security definer as $$ select blocker_id from public.blocks where blocked_id = auth.uid() $$;
grant select on all tables in schema public to authenticated;
alter table public.messages enable row level security; alter table public.blocks enable row level security; alter table public.profiles enable row level security;
create policy mine on public.messages for select using (auth.uid() in (sender_id, receiver_id));
create policy social_messages_read on public.messages as restrictive for select to anon, authenticated
  using ((case when sender_id = auth.uid() then receiver_id else sender_id end) not in (select account_private.my_blocked()));
create policy mine on public.blocks for select using (blocker_id = auth.uid());
create policy seen on public.profiles for select using (id not in (select account_private.who_blocked_me()));
insert into public.profiles(id, username) values ('${ANA}','ana'), ('${BAT}','bat'), ('${DORJ}','dorj'), ('${SARA}','sara');
insert into public.messages(id, sender_id, receiver_id, body) values ('${HEART}','${BAT}','${ANA}','from bat');
insert into public.messages(sender_id, receiver_id, body) values ('${DORJ}','${ANA}','from dorj'), ('${SARA}','${ANA}','from sara');
insert into public.message_reactions values ('${HEART}','${ANA}','❤️');
insert into public.blocks values ('${ANA}','${BAT}'), ('${ANA}','${SARA}'), ('${SARA}','${ANA}');`;

Deno.test("who blocked goes on reading the chat, who was blocked does not", async () => {
  const db = new PGlite(); await db.exec(BASE);
  const as = async (u: string, sql: string) => {
    await db.exec("set role authenticated"); await db.query("select set_config('request.jwt.claim.sub', $1, false)", [u]);
    try { return (await db.query<Record<string, unknown>>(sql)).rows; } finally { await db.exec("reset role"); }
  };
  const bodies = async (u: string) => (await as(u, "select body from public.messages order by body")).map((r) => r.body);
  assertEquals(await bodies(ANA), ["from dorj"]);
  await db.exec(MIGRATION); await db.exec(MIGRATION);
  assertEquals(await bodies(ANA), ["from bat", "from dorj"]);
  assertEquals(await bodies(BAT), []);
  assertEquals(await bodies(SARA), []);
  // In the list, never as unread nor as being here now.
  const list = "select partner_username n, unread_count::int u, partner_last_seen_at is not null here from public.dm_conversations() order by 1";
  assertEquals(await as(ANA, list), [{ n: "bat", u: 0, here: false }, { n: "dorj", u: 1, here: true }]);
  assertEquals(await as(BAT, list), []);
  assertEquals((await as(ANA, "select public.unread_dm_count() c"))[0].c, 1);
  assertEquals((await as(ANA, `select emoji from public.conversation_reactions('${BAT}')`)).length, 1);
  assertEquals((await as(BAT, `select emoji from public.conversation_reactions('${ANA}')`)).length, 0);
  // Taken back: what waited is unread again.
  await db.exec(`delete from public.blocks where blocked_id = '${BAT}'`);
  assertEquals((await as(ANA, "select public.unread_dm_count() c"))[0].c, 2);
  assertEquals((await as(BAT, `select emoji from public.conversation_reactions('${ANA}')`)).length, 1);
});
