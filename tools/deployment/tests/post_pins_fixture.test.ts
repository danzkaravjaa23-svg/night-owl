// Run: deno test -A tools/deployment/tests/post_pins_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const MIGRATION = new URL("../../../supabase/migrations/202612090004_post_pins.sql", import.meta.url);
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
Deno.test("owner pins up to three posts; others cannot; unpin and delete clean up", async () => {
  const db = new PGlite(); await db.exec(BASE); await db.exec(await Deno.readTextFile(MIGRATION));
  const as = async <T>(u: string, fn: () => Promise<T>) => {
    await db.exec("set role authenticated"); await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [u]);
    try { return await fn(); } finally { await db.exec("reset role"); }
  };
  const pin = (u: string, n: number, on = true) => as(u, () => db.query("select public.set_post_pin($1::uuid, $2)", [post(n), on]));
  const ids = async () => (await as(B, () => db.query<{ id: string }>("select public.pinned_post_ids($1::uuid) as id", [A]))).rows.length;
  await pin(A, 1); await pin(A, 2); await pin(A, 3); await pin(A, 3);
  assertEquals(await ids(), 3);
  await assertRejects(() => pin(A, 4), Error, "Pin limit");
  await assertRejects(() => pin(B, 5), Error, "Not allowed");
  await pin(A, 1, false); await pin(A, 4);
  assertEquals(await ids(), 3);
  await db.exec(`delete from public.posts where id = '${post(4)}'`);
  assertEquals(await ids(), 2);
  await assertRejects(() => as(B, () => db.query("select * from public.post_pins")));
});
