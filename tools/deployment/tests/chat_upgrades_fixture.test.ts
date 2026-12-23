// Run: deno test -A tools/deployment/tests/chat_upgrades_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const MIGRATION = new URL("../../../supabase/migrations/202612100001_chat_upgrades.sql", import.meta.url);
// send_chat_message was written anew since; the test holds its present form.
const FIXES = new URL("../../../supabase/migrations/202612230104_chat_fixes.sql", import.meta.url);
const A = "00000000-0000-4000-8000-00000000000a", B = "00000000-0000-4000-8000-00000000000b", C = "00000000-0000-4000-8000-00000000000c";
const S1 = "00000000-0000-4000-8000-0000000000d1";
const BASE = `
create role anon; create role authenticated; create schema auth; create schema storage;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated; grant execute on function auth.uid() to anon, authenticated;
create table storage.buckets(id text primary key, name text, public boolean, file_size_limit bigint, allowed_mime_types text[]);
create table storage.objects(bucket_id text, name text, primary key(bucket_id, name));
alter table storage.objects enable row level security;
grant usage on schema storage to authenticated; grant select, insert on storage.objects to authenticated;
create table public.profiles(id uuid primary key, username text, avatar_url text, is_banned boolean default false);
create table public.messages(id uuid primary key default gen_random_uuid(), sender_id uuid, receiver_id uuid, body text not null,
  is_read boolean, created_at timestamptz default now(), note_text text, story_media_url text);
create table public.dm_requests(requester_id uuid, target_id uuid, primary key(requester_id, target_id));
create table public.stories(id uuid primary key, user_id uuid);
create table public.story_views(id uuid primary key default gen_random_uuid(), story_id uuid, viewer_id uuid, viewed_at timestamptz default now());
create function public.social_active() returns boolean language sql stable as $$ select true $$;
create function public.get_relationship(p uuid) returns jsonb language sql stable as $$
  select jsonb_build_object('dm_state', case when p = '${C}' then 'blocked' else 'accepted' end, 'can_message', p <> '${C}') $$;
insert into public.profiles(id, username) values ('${A}','a'),('${B}','b'),('${C}','c');
insert into public.stories values ('${S1}', '${A}');
insert into public.story_views(story_id, viewer_id) values ('${S1}','${B}'),('${S1}','${B}'),('${S1}','${A}');
grant usage on schema public to anon, authenticated;`;
Deno.test("photos, replies, chat state and story viewers", async () => {
  const db = new PGlite(); await db.exec(BASE); await db.exec(await Deno.readTextFile(MIGRATION));
  await db.exec((await Deno.readTextFile(FIXES)).match(/create or replace function public\.send_chat_message[\s\S]*?\$\$;/)![0]);
  const as = async <T>(u: string, fn: () => Promise<T>) => {
    await db.exec("set role authenticated"); await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [u]);
    try { return await fn(); } finally { await db.exec("reset role"); }
  };
  const send = (u: string, to: string, body: string, media: string | null = null, reply: string | null = null) =>
    as(u, async () => (await db.query<{ id: string }>("select public.send_chat_message($1::uuid,$2,$3,$4::uuid) as id", [to, body, media, reply])).rows[0].id);
  // Upload: own folder only.
  await as(A, () => db.query("insert into storage.objects values ('chat', $1)", [`${A}/p1.jpg`]));
  await assertRejects(() => as(A, () => db.query("insert into storage.objects values ('chat', $1)", [`${B}/x.jpg`])));
  // Photo message: someone else's path is refused; an empty body gets a label.
  await assertRejects(() => send(B, A, "", `${A}/p1.jpg`), Error, "Photo unavailable");
  const photo = await send(A, B, "", `${A}/p1.jpg`);
  assertEquals((await db.query<{ body: string }>("select body from public.messages where id=$1", [photo])).rows[0].body, "📷 Зураг");
  // Read: the receiver can read the photo, a third person cannot.
  const reads = async (u: string) => (await as(u, () => db.query("select 1 from storage.objects where bucket_id='chat' and name=$1", [`${A}/p1.jpg`]))).rows.length;
  assertEquals(await reads(B), 1); assertEquals(await reads(C), 0);
  // Reply must be in the same chat; blocked state refuses.
  const reply = await send(B, A, "nice", null, photo);
  assertEquals((await db.query<{ r: string }>("select reply_to as r from public.messages where id=$1", [reply])).rows[0].r, photo);
  await assertRejects(() => send(B, C, "x"), Error, "Message unavailable");
  await assertRejects(() => send(A, B, "x", null, "00000000-0000-4000-8000-0000000000ff"), Error, "Reply unavailable");
  // Pin (max 3) and hide; a new message does not bring the older ones back.
  await as(B, () => db.query("select public.set_chat_state($1::uuid, true)", [A]));
  let st = (await as(B, () => db.query<{ pinned_at: string; hidden_at: string }>("select * from public.my_chat_state()"))).rows;
  assertEquals(st.length, 1);
  await as(B, () => db.query("select public.set_chat_state($1::uuid, null, true)", [A]));
  st = (await as(B, () => db.query<{ pinned_at: string; hidden_at: string }>("select * from public.my_chat_state()"))).rows;
  assertEquals([st[0].pinned_at, st[0].hidden_at !== null], [null, true]);
  await send(A, B, "hello again");
  assertEquals((await as(B, () => db.query<{ hidden_at: string }>("select * from public.my_chat_state()"))).rows[0].hidden_at, st[0].hidden_at);
  // Story viewers: owner only, deduplicated, without the owner.
  const viewers = (await as(A, () => db.query<{ username: string }>("select * from public.story_viewers($1::uuid)", [S1]))).rows;
  assertEquals(viewers.map((v) => v.username), ["b"]);
  await assertRejects(() => as(B, () => db.query("select * from public.story_viewers($1::uuid)", [S1])), Error, "Not allowed");
  await assertRejects(() => as(B, () => db.query("select * from public.dm_chat_state")));
});
