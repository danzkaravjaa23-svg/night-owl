// Run: deno test -A tools/deployment/tests/message_unsend_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const MIGRATION = new URL("../../../supabase/migrations/202612090006_message_unsend.sql", import.meta.url);
const A = "00000000-0000-4000-8000-00000000000a", B = "00000000-0000-4000-8000-00000000000b";
const M = "00000000-0000-4000-8000-0000000000c1";
const BASE = `
create role anon; create role authenticated; create schema auth;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated; grant execute on function auth.uid() to anon, authenticated;
create table public.messages(id uuid primary key, sender_id uuid, receiver_id uuid, body text);
alter table public.messages enable row level security;
insert into public.messages values ('${M}','${A}','${B}','hi');
grant usage on schema public to anon, authenticated;`;
Deno.test("only the sender can unsend a message", async () => {
  const db = new PGlite(); await db.exec(BASE); await db.exec(await Deno.readTextFile(MIGRATION));
  const unsend = async (u: string) => {
    await db.exec("set role authenticated"); await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [u]);
    try { return await db.query("select public.unsend_message($1::uuid)", [M]); } finally { await db.exec("reset role"); }
  };
  await assertRejects(() => unsend(B), Error, "Not allowed");
  await unsend(A);
  assertEquals((await db.query("select 1 from public.messages")).rows.length, 0);
  await assertRejects(() => unsend(A), Error, "Not allowed");
});
