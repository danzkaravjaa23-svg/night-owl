// Run: deno test -A tools/deployment/tests/message_reactions_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const MIGRATION = new URL("../../../supabase/migrations/202612090003_message_reactions.sql", import.meta.url);
const A = "00000000-0000-4000-8000-00000000000a", B = "00000000-0000-4000-8000-00000000000b",
  C = "00000000-0000-4000-8000-00000000000c", M = "00000000-0000-4000-8000-0000000000f1";
const BASE = `
create role anon; create role authenticated; create schema auth;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated; grant execute on function auth.uid() to anon, authenticated;
create table public.profiles(id uuid primary key);
create table public.messages(id uuid primary key, sender_id uuid, receiver_id uuid);
create table public.blocks(a uuid, b uuid);
create function public.social_active() returns boolean language sql stable as $$ select true $$;
create function public.social_pair_blocked(x uuid, y uuid) returns boolean language sql stable as
  $$ select exists(select 1 from blocks where (a=x and b=y) or (a=y and b=x)) $$;
insert into public.profiles values ('${A}'),('${B}'),('${C}');
insert into public.messages values ('${M}','${A}','${B}');
grant usage on schema public to anon, authenticated;`;
async function setup() { const db = new PGlite(); await db.exec(BASE); await db.exec(await Deno.readTextFile(MIGRATION)); return db; }
async function as<T>(db: PGlite, user: string | null, fn: () => Promise<T>, role = "authenticated") {
  await db.exec(`set role ${role}`); await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [user ?? ""]);
  try { return await fn(); } finally { await db.exec("reset role"); }
}
const react = (db: PGlite, u: string | null, e: string | null) => as(db, u, () => db.query("select public.react_to_message($1::uuid, $2)", [M, e]));
const list = (db: PGlite, u: string, partner: string) => as(db, u, async () =>
  (await db.query<{ user_id: string; emoji: string }>("select user_id, emoji from public.conversation_reactions($1::uuid) order by user_id", [partner])).rows);

Deno.test("both participants react, change and remove; outsiders cannot", async () => {
  const db = await setup();
  await react(db, B, "❤️"); await react(db, A, "😂"); await react(db, B, "👍");
  assertEquals(await list(db, A, B), [{ user_id: A, emoji: "😂" }, { user_id: B, emoji: "👍" }]);
  assertEquals(await list(db, C, A), [], "a third person sees nothing");
  await assertRejects(() => react(db, C, "❤️"), Error, "Not allowed");
  await assertRejects(() => react(db, A, "🍕"), Error, "Invalid reaction");
  await assertRejects(() => react(db, null, "❤️"), Error);
  await react(db, B, null);
  assertEquals(await list(db, B, A), [{ user_id: A, emoji: "😂" }]);
});
Deno.test("a block stops reacting and hides reactions; tables are not readable", async () => {
  const db = await setup();
  await react(db, B, "❤️");
  await db.exec(`insert into public.blocks values ('${A}','${B}')`);
  await assertRejects(() => react(db, A, "😂"), Error, "Not allowed");
  assertEquals(await list(db, A, B), []);
  await assertRejects(() => as(db, A, () => db.query("select * from public.message_reactions")));
  await db.exec(`delete from public.messages`);
  assertEquals((await db.query("select * from public.message_reactions")).rows.length, 0, "removed with the message");
});
