// Run: deno test -A tools/deployment/tests/post_pins_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const MIGRATION = new URL("../../../supabase/migrations/202612090007_post_grid_hidden.sql", import.meta.url);
const A = "00000000-0000-4000-8000-00000000000a", B = "00000000-0000-4000-8000-00000000000b";
const post = (n: number) => `00000000-0000-4000-8000-0000000000${(16 + n).toString(16)}`;
const BASE = `
create role anon; create role authenticated; create schema auth;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated; grant execute on function auth.uid() to anon, authenticated;
create table public.profiles(id uuid primary key);
create table public.posts(id uuid primary key, user_id uuid);
insert into public.profiles values ('${A}'),('${B}');
insert into public.posts select ('00000000-0000-4000-8000-0000000000' || to_hex(16 + n))::uuid, '${A}' from generate_series(1,5) n;
grant usage on schema public to anon, authenticated;`;
Deno.test("owner hides a post from the main grid; others cannot", async () => {
  const db = new PGlite(); await db.exec(BASE); await db.exec(await Deno.readTextFile(MIGRATION));
  const as = async <T>(u: string, fn: () => Promise<T>) => {
    await db.exec("set role authenticated"); await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [u]);
    try { return await fn(); } finally { await db.exec("reset role"); }
  };
  const hide = (u: string, n: number, on = true) => as(u, () => db.query("select public.set_post_grid_hidden($1::uuid, $2)", [post(n), on]));
  const ids = async () => (await as(B, () => db.query("select public.grid_hidden_post_ids($1::uuid) as id", [A]))).rows.length;
  await hide(A, 1); await hide(A, 1); await hide(A, 2);
  assertEquals(await ids(), 2);
  await assertRejects(() => hide(B, 3), Error, "Not allowed");
  await hide(A, 1, false);
  assertEquals(await ids(), 1);
  await db.exec(`delete from public.posts where id = '${post(2)}'`);
  assertEquals(await ids(), 0);
  await assertRejects(() => as(B, () => db.query("select * from public.post_grid_hidden")));
});

