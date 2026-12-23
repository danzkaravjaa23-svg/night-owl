// Postgres (PGlite) fixture for supabase/migrations/202612090001_instants.sql
// and 202612230105_instant_open_again.sql.
// Run: deno test -A tools/deployment/tests/instants_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assert, assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";

const MIGRATIONS = ["202612090001_instants", "202612230105_instant_open_again", "202612230105_instant_open_again"]
  .map((name) => new URL(`../../../supabase/migrations/${name}.sql`, import.meta.url));
const A = "00000000-0000-4000-8000-00000000000a"; // sender
const B = "00000000-0000-4000-8000-00000000000b"; // mutual friend
const C = "00000000-0000-4000-8000-00000000000c"; // follows A, not followed back
const D = "00000000-0000-4000-8000-00000000000d"; // stranger

const BASE = `
create role anon; create role authenticated; create role service_role;
create schema auth;
create function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
create table public.profiles(id uuid primary key, username text, avatar_url text, is_banned boolean default false);
create table public.follows(follower_id uuid, following_id uuid);
create table public.blocks(blocker_id uuid, blocked_id uuid);
create table admin_flags(active boolean default true);
insert into admin_flags values (true);
create function public.social_active() returns boolean language sql stable as $$ select active from admin_flags $$;
create function public.social_pair_blocked(a uuid, b uuid) returns boolean language sql stable as
  $$ select exists(select 1 from blocks where (blocker_id=a and blocked_id=b) or (blocker_id=b and blocked_id=a)) $$;
insert into public.profiles(id, username) values ('${A}','alice'),('${B}','bat'),('${C}','chimeg'),('${D}','dorj');
insert into public.follows values ('${A}','${B}'),('${B}','${A}'),('${C}','${A}');
grant usage on schema public to anon, authenticated;
`;

// A small but valid-sized payload (the server checks size, not image format).
const IMAGE = btoa(String.fromCharCode(...new Uint8Array(4000).map((_, i) => i % 251)));

async function setup() {
  const db = new PGlite();
  await db.exec(BASE);
  for (const file of MIGRATIONS) await db.exec(await Deno.readTextFile(file));
  return db;
}

async function as<T>(db: PGlite, user: string | null, fn: () => Promise<T>, role = "authenticated") {
  await db.exec(`set role ${role}`);
  await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [user ?? ""]);
  try {
    return await fn();
  } finally {
    await db.exec("reset role");
  }
}

const send = (db: PGlite, user = A, image = IMAGE, mime = "image/jpeg") =>
  as(db, user, async () =>
    (await db.query<{ id: string }>("select public.send_instant($1, $2) as id", [image, mime])).rows[0].id);

const inbox = (db: PGlite, user: string) =>
  as(db, user, async () =>
    (await db.query<{ id: string; user_id: string; username: string }>("select * from public.instant_inbox()")).rows);

const open = (db: PGlite, user: string, id: string) =>
  as(db, user, async () =>
    (await db.query<{ r: Record<string, string> | null }>("select public.open_instant($1::uuid) as r", [id])).rows[0].r);

Deno.test("only mutual followers see an instant, and each opens it once", async () => {
  const db = await setup();
  const id = await send(db);
  assertEquals((await inbox(db, B)).map((r) => [r.id, r.username]), [[id, "alice"]]);
  assertEquals(await inbox(db, C), [], "a one-way follower does not get it");
  assertEquals(await inbox(db, D), [], "a stranger does not get it");
  assertEquals(await open(db, C, id), null);
  assertEquals(await open(db, D, id), null);

  const first = await open(db, B, id);
  assertEquals(first?.image, IMAGE, "the photo comes back intact");
  assertEquals([first?.mime, first?.user_id], ["image/jpeg", A]);
  assertEquals(await inbox(db, B), [], "opened instants leave the inbox");
  assertEquals((await open(db, B, id))?.image, IMAGE, "an answer that was lost can be asked for again");
  assertEquals([await open(db, C, id), await open(db, D, id)], [null, null], "by the same person only");
  await db.exec(`update public.instant_views set seen_at = now() - interval '3 minutes'`);
  assertEquals(await open(db, B, id), null, "a second open later gets nothing");

  const mine = await as(db, A, async () =>
    (await db.query<{ id: string; views: number }>("select id, views from public.my_instants()")).rows);
  assertEquals(mine, [{ id, views: 1 }]);
  assert(await open(db, A, id), "the sender can always look at their own instant");
});

Deno.test("blocks, bans, expiry and a paused community hide instants", async () => {
  const db = await setup();
  const id = await send(db);
  await db.exec(`insert into public.blocks values ('${B}', '${A}')`);
  assertEquals(await inbox(db, B), []);
  assertEquals(await open(db, B, id), null);
  await db.exec(`delete from public.blocks; update public.profiles set is_banned = true where id = '${A}'`);
  assertEquals(await inbox(db, B), []);
  await db.exec(`update public.profiles set is_banned = false; update admin_flags set active = false`);
  assertEquals(await inbox(db, B), []);
  await db.exec(`update admin_flags set active = true; update public.instants set expires_at = now() - interval '1 minute'`);
  assertEquals(await inbox(db, B), []);
  assertEquals(await open(db, B, id), null, "expired");
  assertEquals((await db.query("select * from public.instant_views")).rows.length, 0);
});

Deno.test("sending checks size, type, sign-in and a daily limit; expired rows are pruned", async () => {
  const db = await setup();
  await assertRejects(() => send(db, A, "AAAA"), Error, "Invalid instant");
  await assertRejects(() => send(db, A, "not base64 !!"), Error, "Invalid instant");
  await assertRejects(() => send(db, A, IMAGE, "image/gif"), Error, "Invalid instant");
  await assertRejects(() => send(db, A, "A".repeat(960000)), Error, "Invalid instant");
  await assertRejects(() => as(db, null, () => db.query("select public.send_instant($1,'image/jpeg')", [IMAGE])), Error);
  await db.exec(`update public.profiles set is_banned = true where id = '${D}'`);
  await assertRejects(() => send(db, D), Error, "Not allowed");

  await db.query(`insert into public.instants(user_id, image, mime, created_at, expires_at)
    values ($1, decode($2,'base64'), 'image/jpeg', now() - interval '2 days', now() - interval '1 day')`, [B, IMAGE]);
  for (let i = 0; i < 30; i++) await send(db);
  await assertRejects(() => send(db), Error, "Slow down");
  assertEquals((await db.query("select * from public.instants where user_id = $1", [B])).rows.length, 0,
    "expired instants were deleted");
});

Deno.test("clients cannot read the tables or helpers directly", async () => {
  const db = await setup();
  await send(db);
  for (const role of ["anon", "authenticated"]) {
    await assertRejects(() => as(db, B, () => db.query("select * from public.instants"), role));
    await assertRejects(() => as(db, B, () => db.query("select * from public.instant_views"), role));
    await assertRejects(() => as(db, B, () => db.query(`select public.instant_pair_allowed('${A}','${B}')`), role));
  }
  await assertRejects(() => as(db, B, () => db.query("select * from public.instant_inbox()"), "anon"));
});

Deno.test("deleting an account removes its instants and views", async () => {
  const db = await setup();
  const id = await send(db);
  await open(db, B, id);
  await db.exec(`delete from public.profiles where id = '${A}'`);
  assertEquals((await db.query("select * from public.instants")).rows.length, 0);
  assertEquals((await db.query("select * from public.instant_views")).rows.length, 0);
});
