// Run: deno test -A tools/deployment/tests/reposts_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const MIGRATION = new URL("../../../supabase/migrations/202612090005_reposts.sql", import.meta.url);
const A = "00000000-0000-4000-8000-00000000000a", B = "00000000-0000-4000-8000-00000000000b",
  C = "00000000-0000-4000-8000-00000000000c", P = "00000000-0000-4000-8000-0000000000f1",
  HELD = "00000000-0000-4000-8000-0000000000f2", PRIV = "00000000-0000-4000-8000-0000000000f3";
const BASE = `
create role anon; create role authenticated; create schema auth;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated; grant execute on function auth.uid() to anon, authenticated;
create table public.profiles(id uuid primary key, is_private boolean default false);
create table public.posts(id uuid primary key, user_id uuid, media_url text, likes_count int default 0,
  moderation_status text default 'approved', created_at timestamptz default now());
create table public.blocks(a uuid, b uuid);
create function public.social_active() returns boolean language sql stable as $$ select true $$;
create function public.social_pair_blocked(x uuid, y uuid) returns boolean language sql stable as
  $$ select exists(select 1 from blocks where (a=x and b=y) or (a=y and b=x)) $$;
-- private authors are visible only to themselves in this fixture
create function public.can_view_author(u uuid) returns boolean language sql stable as
  $$ select exists(select 1 from profiles p where p.id=u and (not p.is_private or p.id=auth.uid())) $$;
insert into public.profiles values ('${A}', false),('${B}', false),('${C}', true);
insert into public.posts(id,user_id,moderation_status) values ('${P}','${A}','approved'),('${HELD}','${A}','pending'),('${PRIV}','${C}','approved');
grant usage on schema public to anon, authenticated;`;
Deno.test("repost toggles, respects visibility and never widens it", async () => {
  const db = new PGlite(); await db.exec(BASE); await db.exec(await Deno.readTextFile(MIGRATION));
  const as = async <T>(u: string | null, fn: () => Promise<T>, role = "authenticated") => {
    await db.exec(`set role ${role}`); await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [u ?? ""]);
    try { return await fn(); } finally { await db.exec("reset role"); }
  };
  const toggle = (u: string, p: string) => as(u, async () => (await db.query<{ r: boolean }>("select public.toggle_repost($1::uuid) r", [p])).rows[0].r);
  const of = (viewer: string | null, u: string) => as(viewer, async () =>
    (await db.query<{ id: string }>("select id from public.reposts_of($1::uuid)", [u])).rows.map((r) => r.id), viewer ? "authenticated" : "anon");
  assertEquals(await toggle(B, P), true);
  assertEquals(await of(A, B), [P]);
  assertEquals(await of(null, B), [P], "public repost of a public post");
  assertEquals((await as(B, () => db.query("select * from public.my_repost_ids()"))).rows.length, 1);
  await assertRejects(() => toggle(A, P), Error, "Not allowed"); // own post
  await assertRejects(() => toggle(B, HELD), Error, "Not allowed"); // not approved
  await assertRejects(() => toggle(B, PRIV), Error, "Not allowed"); // cannot see it
  // C reposts nothing visible to others: a private author's post stays private.
  await db.exec(`insert into public.post_reposts(post_id,user_id) values ('${PRIV}','${B}')`);
  assertEquals(await of(A, B), [P], "the private post does not leak through a repost");
  await db.exec(`insert into public.blocks values ('${A}','${B}')`);
  assertEquals(await of(B, B), [], "a blocked author's post is hidden from the reposter too");
  await db.exec("delete from public.blocks");
  assertEquals(await toggle(B, P), false);
  assertEquals(await of(A, B), []);
  await assertRejects(() => as(B, () => db.query("select * from public.post_reposts")));
});
