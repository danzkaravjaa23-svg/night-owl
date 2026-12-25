// Run: deno test -A tools/deployment/tests/feathers_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assert, assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const MIGRATION = new URL("../../../supabase/migrations/202612180001_feathers.sql", import.meta.url);
const LOGINS = new URL("../../../supabase/migrations/202612260101_staff_login.sql", import.meta.url);
const id = (n: number) => `00000000-0000-4000-8000-0000000000${(16 + n).toString(16)}`;
// An old member; two new friends; an admin; a doorman; someone blocked; banned.
const [ANA, BAT, SARA, ADMIN, DOOR, BLOCKED, BANNED] = [1, 2, 3, 4, 5, 6, 7].map(id);
const CLUB = id(31), BAR = id(32);
const BASE = `
create role anon; create role authenticated; create schema auth;
create table auth.users(id uuid primary key, created_at timestamptz);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated; grant execute on function auth.uid() to anon, authenticated;
create table public.profiles(id uuid primary key references auth.users(id) on delete cascade, username text, avatar_url text, is_banned boolean default false, is_admin boolean default false);
create table public.venues(id uuid primary key, name text);
create table public.venue_catalog(ref text primary key, venue_id uuid references public.venues(id), name text not null);
create table public.posts(id uuid primary key default gen_random_uuid(), user_id uuid references public.profiles(id) on delete cascade, media_url text,
  venue_ref text references public.venue_catalog(ref), moderation_status text default 'approved', created_at timestamptz default now());
create table public.stories(id uuid primary key default gen_random_uuid(), user_id uuid references public.profiles(id) on delete cascade, media_url text,
  venue_ref text references public.venue_catalog(ref), moderation_status text default 'approved', view_count int default 0,
  created_at timestamptz default now(), expires_at timestamptz default now() + interval '1 day');
create table public.notifications(id uuid primary key default gen_random_uuid(), user_id uuid, actor_id uuid, actor_name text, type text, message text);
create table public.admin_audit_log(id uuid primary key default gen_random_uuid(), actor_id uuid, actor_username text, action text not null,
  target_type text not null, target_id text not null, reason text not null check (char_length(btrim(reason)) between 3 and 1000));
create function public.social_pair_blocked(a uuid, b uuid) returns boolean language sql stable as $$ select '${BLOCKED}' in (a, b) $$;
create function public.social_active() returns boolean language sql stable security definer as $$
  select exists(select 1 from public.profiles where id = auth.uid() and not is_banned) $$;
create function public.is_admin() returns boolean language sql stable security definer as $$
  select exists(select 1 from public.profiles where id = auth.uid() and is_admin) $$;
insert into auth.users values ('${ANA}', now() - interval '90 days'), ('${BAT}', now() - interval '1 hour'), ('${SARA}', now() - interval '2 days'),
  ('${ADMIN}', now() - interval '99 days'), ('${DOOR}', now() - interval '50 days'), ('${BLOCKED}', now() - interval '50 days'), ('${BANNED}', now() - interval '50 days');
insert into public.profiles(id, username, is_banned, is_admin) values ('${ANA}','ana',false,false),('${BAT}','bat',false,false),('${SARA}','sara',false,false),
  ('${ADMIN}','boss',false,true),('${DOOR}','door',false,false),('${BLOCKED}','blocked',false,false),('${BANNED}','banned',true,false);
insert into public.venues values ('${CLUB}','Sugar Lounge'),('${BAR}','Other Bar');
insert into public.venue_catalog values ('${CLUB}','${CLUB}','Sugar Lounge'),('${BAR}','${BAR}','Other Bar');
grant usage on schema public to anon, authenticated;
-- PGlite has no pgcrypto: the shape of bcrypt, not its strength.
create schema extensions;
create function extensions.gen_salt(text, int) returns text language sql volatile as $$ select '$2a$' || left(md5(random()::text), 8) $$;
create function extensions.crypt(p text, salt text) returns text language sql immutable as $$ select left(salt, 12) || md5(left(salt, 12) || p) $$;`;

type Json = Record<string, unknown>;
async function open() {
  const db = new PGlite(); await db.exec(BASE);
  // Twice: a migration that stopped half way can be run again.
  for (const file of [MIGRATION, LOGINS]) for (let i = 0; i < 2; i++) await db.exec(await Deno.readTextFile(file));
  const as = async <T>(u: string, fn: () => Promise<T>) => {
    await db.exec("set role authenticated"); await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [u]);
    try { return await fn(); } finally { await db.exec("reset role"); await db.exec("select set_config('request.jwt.claim.sub', '', false)"); }
  };
  const call = async <T = Json>(u: string, fn: string, ...args: unknown[]) => (await as(u, () =>
    db.query<{ v: T }>(`select public.${fn}(${args.map((_, i) => `$${i + 1}`).join(", ")}) as v`, args))).rows[0].v;
  const total = async (u: string) => (await call(u, "my_feathers")).total as number;
  const partner = async (ref = CLUB) => { await call(ADMIN, "admin_set_feather_venue", ref, true); };
  const code = async (u = ADMIN, ref = CLUB) => (await call(u, "feather_venue_code", ref)).code as string;
  const told = async (u: string) => (await db.query<{ m: string }>("select message as m from public.notifications where user_id = $1 and type = 'feather' order by message", [u])).rows.map((r) => r.m);
  // The friend opens the app on another day.
  const dayPasses = () => db.exec("update public.feather_days set day = day - 1");
  return { db, as, call, total, partner, code, told, dayPasses };
}

Deno.test("a friend counts after three different days, once", async () => {
  const { call, total, told, dayPasses, db } = await open();
  assertEquals((await call(BAT, "my_feathers")).can_name_inviter, true);
  assertEquals(await call<string>(BAT, "name_my_inviter", "  @ANA "), "ok");
  assertEquals((await call(BAT, "my_feathers")).can_name_inviter, false);
  assertEquals(await call<string>(BAT, "name_my_inviter", "sara"), "already");
  for (let i = 0; i < 4; i++) await call(BAT, "feathers_seen"); // the same day, many times
  assertEquals(await total(ANA), 0);
  await dayPasses(); await call(BAT, "feathers_seen");
  assertEquals(await total(ANA), 0);
  await dayPasses(); await call(BAT, "feathers_seen");
  assertEquals(await total(ANA), 1000);
  assertEquals(await total(BAT), 0); // only the one who invited
  await dayPasses(); await call(BAT, "feathers_seen");
  assertEquals(await total(ANA), 1000);
  assertEquals(await told(ANA), ["bat идэвхтэй боллоо. Танд 1,000 өд нэмэгдлээ", "bat таны урилгаар нэгдлээ"]);
  const mine = await call(ANA, "my_feathers");
  assertEquals(mine.waiting, 1000);
  assertEquals(mine.friends, [{ id: BAT, username: "bat", avatar_url: null, done: true, missed: false }]);
  assertEquals((mine.entries as Json[]).map((e) => [e.kind, e.amount, e.friend, e.voided]), [["invite", 1000, "bat", false]]);
  // The days are not kept longer than needed.
  assertEquals((await db.query("select * from public.feather_days")).rows.length, 0);
  await db.exec("update public.feather_entries set available_at = now() - interval '1 minute'");
  assertEquals((await call(ANA, "my_feathers")).waiting, 0);
});

Deno.test("who cannot be named, and who cannot name anybody", async () => {
  const { call, db } = await open();
  const name = (u: string, who: string) => call<string>(u, "name_my_inviter", who);
  assertEquals(await name(BAT, "bat"), "self");
  assertEquals(await name(BAT, "nobody"), "not_found");
  assertEquals(await name(BAT, ""), "not_found");
  assertEquals(await name(BAT, "banned"), "not_found");
  assertEquals(await name(BAT, "blocked"), "not_found");
  assertEquals(await name(SARA, "bat"), "newer"); // bat joined after sara
  assertEquals(await name(BAT, "sara"), "ok");
  assertEquals(await name(SARA, "bat"), "newer"); // and not back and forth
  assertEquals(await name(ANA, "boss"), "late");
  assertEquals((await call(ANA, "my_feathers")).can_name_inviter, false);
  await assertRejects(() => name(BANNED, "ana"), Error, "Not signed in");
  await db.exec("update public.feather_rules set enabled = false");
  assertEquals(await name(SARA, "ana"), "off");
});

Deno.test("a friend who comes too late, or leaves, brings nothing", async () => {
  const { call, total, db, dayPasses } = await open();
  await call(BAT, "name_my_inviter", "ana");
  await db.exec("update public.feather_invites set created_at = now() - interval '31 days'");
  for (let i = 0; i < 3; i++) { await dayPasses(); await call(BAT, "feathers_seen"); }
  assertEquals(await total(ANA), 0);
  assertEquals(((await call(ANA, "my_feathers")).friends as Json[])[0].missed, true);
  await call(SARA, "name_my_inviter", "ana");
  for (let i = 0; i < 2; i++) { await dayPasses(); await call(SARA, "feathers_seen"); }
  assertEquals(await total(ANA), 1000);
  await db.query("delete from auth.users where id = $1", [SARA]);
  assertEquals(await total(ANA), 0);
  const entry = ((await call(ANA, "my_feathers")).entries as Json[])[0];
  assertEquals([entry.voided, entry.friend], [true, null]);
});

Deno.test("monthly limits: one person's friends, and everybody together", async () => {
  const { call, total, db, dayPasses } = await open();
  await db.exec("update public.feather_rules set invites_per_month = 1, friend_days = 1");
  assertEquals(await call<string>(BAT, "name_my_inviter", "ana"), "ok"); // counts the first day at once
  assertEquals(await total(ANA), 1000);
  await call(SARA, "name_my_inviter", "ana");
  assertEquals(await total(ANA), 1000);
  // Next month the friend opens the app again and it counts.
  await db.exec("update public.feather_entries set day = day - 40");
  await dayPasses(); await call(SARA, "feathers_seen");
  assertEquals(await total(ANA), 2000);
  const two = await open(); await two.partner();
  await two.db.exec("update public.feather_rules set month_budget = 700");
  assertEquals((await two.call(BAT, "enter_feather_code", await two.code())).status, "ok");
  assertEquals((await two.call(SARA, "enter_feather_code", await two.code())).status, "full");
  assertEquals(await two.total(SARA), 0);
});

Deno.test("the code at the place: once a night, this minute's or the last one's", async () => {
  const { call, total, partner, code, db } = await open();
  await partner();
  const good = await code();
  assert(/^\d{6}$/.test(good));
  assertEquals(await call(BAT, "enter_feather_code", ` ${good.slice(0, 3)} ${good.slice(3)} `),
    { status: "ok", amount: 500, content: 0, venue: "Sugar Lounge" });
  assertEquals(await total(BAT), 500);
  assertEquals((await call(BAT, "my_feathers")).visited, true);
  assertEquals((await call(BAT, "enter_feather_code", good)).status, "already");
  await db.exec("update public.feather_entries set day = day - 1, ref = (day - 1)::text");
  assertEquals((await call(BAT, "enter_feather_code", await code())).status, "ok");
  assertEquals(await total(BAT), 1000);
  const old = async (back: number) => (await db.query<{ c: string }>(
    "select public.feather_code(secret, floor(extract(epoch from clock_timestamp()) / 60)::bigint - $1) as c from public.feather_venues", [back])).rows[0].c;
  assertEquals((await call(SARA, "enter_feather_code", await old(3))).status, "wrong");
  assertEquals((await call(SARA, "enter_feather_code", "")).status, "wrong");
  assertEquals((await call(SARA, "enter_feather_code", await old(1))).status, "ok");
  await db.exec("update public.feather_venues set active = false");
  await assertRejects(() => code(), Error, "Staff only");
  assertEquals((await call(ANA, "enter_feather_code", await old(0))).status, "wrong");
});

Deno.test("every code is six digits and they differ", async () => {
  const { db } = await open();
  const rows = (await db.query<{ c: string }>("select public.feather_code(gen_random_uuid(), n) as c from generate_series(1, 3000) n")).rows.map((r) => r.c);
  assert(rows.every((c) => /^\d{6}$/.test(c)));
  assert(new Set(rows).size > 2950);
});

Deno.test("guessing stops after eight tries an hour", async () => {
  const { call, partner, code, db } = await open(); await partner();
  for (let i = 0; i < 8; i++) assertEquals((await call(BAT, "enter_feather_code", "12345")).status, "wrong");
  assertEquals((await call(BAT, "enter_feather_code", await code())).status, "slow");
  assertEquals((await call(SARA, "enter_feather_code", await code())).status, "ok");
  await db.exec("update public.feather_tries set tried_at = now() - interval '61 minutes'");
  assertEquals((await call(BAT, "enter_feather_code", await code())).status, "ok");
});

Deno.test("staff show the code and do not collect it themselves", async () => {
  const { call, partner, code, db } = await open(); await partner();
  await assertRejects(() => code(DOOR), Error, "Staff only");
  await call(ADMIN, "admin_set_feather_staff", CLUB, DOOR, true);
  const seen = await call(DOOR, "feather_venue_code", CLUB);
  assertEquals(seen.name, "Sugar Lounge");
  assert((seen.seconds as number) >= 1 && (seen.seconds as number) <= 60);
  assertEquals((await call(DOOR, "my_feathers")).partners, [{ ref: CLUB, name: "Sugar Lounge", staff: true }]);
  assertEquals((await call(BAT, "my_feathers")).partners, [{ ref: CLUB, name: "Sugar Lounge", staff: false }]);
  assertEquals((await call(DOOR, "enter_feather_code", seen.code)).status, "staff");
  await call(ADMIN, "admin_set_feather_staff", CLUB, DOOR, false);
  await assertRejects(() => code(DOOR), Error, "Staff only");
  // What they saw does not work any more.
  assertEquals((await call(BAT, "enter_feather_code", seen.code)).status, "wrong");
  assertEquals((await db.query("select 1 from public.admin_audit_log")).rows.length, 3);
});

Deno.test("staff sign in with the name and password of their place, for twelve hours", async () => {
  const { call, partner, code, db } = await open(); await partner();
  const signIn = (u: string, name: string, password: string) => call(u, "feather_staff_sign_in", name, password);
  await assertRejects(() => call(DOOR, "admin_make_feather_login", CLUB, "sugar"), Error, "Admins only");
  for (const [ref, name] of [[BAR, "bar"], [CLUB, "x"], [CLUB, "Шар шувуу"]]) {
    await assertRejects(() => call(ADMIN, "admin_make_feather_login", ref, name), Error, "Unavailable");
  }
  const made = await call(ADMIN, "admin_make_feather_login", CLUB, " Sugar ") as { name: string; password: string };
  assertEquals(made.name, "sugar");
  assert(/^[a-hjkmnp-z2-9]{5}-[a-hjkmnp-z2-9]{5}$/.test(made.password), made.password);
  const kept = JSON.stringify((await db.query("select * from public.feather_logins")).rows) +
    JSON.stringify((await db.query("select * from public.admin_audit_log")).rows);
  assert(!kept.includes(made.password) && !kept.includes(made.password.replace("-", "")), "the password is not kept");

  assertEquals(await signIn(DOOR, "sugar", "wrong"), { status: "wrong" });
  assertEquals(await signIn(DOOR, "nobody", made.password), { status: "wrong" });
  await assertRejects(() => code(DOOR), Error, "Staff only");
  // As it is typed on a phone.
  assertEquals(await signIn(DOOR, "Sugar ", made.password.replace("-", " ").toUpperCase()), { status: "ok", ref: CLUB, name: "Sugar Lounge" });
  const seen = await call(DOOR, "feather_venue_code", CLUB);
  assert(new Date(seen.until as string).getTime() > Date.now() + 11 * 3600e3);
  assertEquals((await call(ADMIN, "feather_venue_code", CLUB)).until, null);
  const place = () => call(ADMIN, "admin_feathers").then((all) => (all.venues as Json[])[0]);
  assertEquals([(await place()).login, (await place()).on_shift, (await place()).staff], ["sugar", 1, []]);

  // After the shift: no code, and no feathers for the night they worked.
  await call(DOOR, "feather_staff_sign_out", CLUB);
  await assertRejects(() => code(DOOR), Error, "Staff only");
  assertEquals((await call(DOOR, "enter_feather_code", await code())).status, "staff");
  await db.exec("update public.feather_staff set until = now() - interval '13 hours'");
  assertEquals((await call(DOOR, "enter_feather_code", await code())).status, "ok");
});

Deno.test("a new password, or none, ends every shift; staff by hand stay", async () => {
  const { call, partner, code, db } = await open(); await partner();
  const make = async () => (await call(ADMIN, "admin_make_feather_login", CLUB, "sugar") as { password: string }).password;
  const signIn = async (u: string, password: string) => (await call(u, "feather_staff_sign_in", "sugar", password)).status;
  const first = await make();
  assertEquals(await signIn(DOOR, first), "ok");
  const seen = await code(DOOR), second = await make();
  await assertRejects(() => code(DOOR), Error, "Staff only");
  assertEquals((await call(BAT, "enter_feather_code", seen)).status, "wrong");
  assertEquals([await signIn(DOOR, first), await signIn(DOOR, second)], ["wrong", "ok"]);
  // By hand in the middle of a shift: for good, whatever happens to the login.
  await call(ADMIN, "admin_set_feather_staff", CLUB, DOOR, true);
  assertEquals(await signIn(DOOR, second), "ok");
  assertEquals((await db.query("select until from public.feather_staff")).rows, [{ until: null }]);
  await call(ADMIN, "admin_drop_feather_login", CLUB);
  await code(DOOR);
  assertEquals(await signIn(SARA, second), "wrong");
  // A place that is switched off lets nobody in.
  const third = await make(); await call(ADMIN, "admin_set_feather_venue", CLUB, false);
  assertEquals(await signIn(SARA, third), "wrong");
  // Two places cannot have the same name; guessing stops.
  await partner(); await partner(BAR);
  await assertRejects(() => call(ADMIN, "admin_make_feather_login", BAR, "sugar"), Error, "unique");
  for (let i = 0; i < 6; i++) assertEquals(await signIn(SARA, "guess"), "wrong");
  assertEquals(await signIn(SARA, third), "slow");
});

Deno.test("a story or post from the place counts on a night they were there", async () => {
  const { call, total, partner, code, db } = await open(); await partner();
  const post = async (u: string, venue: string | null, media: string | null = "a.jpg", status = "approved", table = "posts") => (await db.query<{ id: string }>(
    `insert into public.${table}(user_id, venue_ref, media_url, moderation_status) values ($1, $2, $3, $4) returning id`, [u, venue, media, status])).rows[0].id;
  await post(BAT, CLUB); // not there yet
  assertEquals(await total(BAT), 0);
  assertEquals((await call(BAT, "enter_feather_code", await code())).content, 200); // the one from before counts now
  assertEquals(await total(BAT), 700);
  await post(BAT, CLUB, "b.jpg", "approved", "stories");
  assertEquals(await total(BAT), 700); // once a night
  // Sara: text only, another place, held for review, then let through, then taken down.
  await call(SARA, "enter_feather_code", await code());
  await post(SARA, CLUB, null); await post(SARA, BAR); await post(SARA, null);
  const held = await post(SARA, CLUB, "c.jpg", "pending");
  assertEquals(await total(SARA), 500);
  await db.query("update public.posts set moderation_status = 'approved' where id = $1", [held]);
  assertEquals(await total(SARA), 700);
  await db.query("update public.posts set venue_ref = $2 where id = $1", [held, BAR]);
  assertEquals(await total(SARA), 500);
  // A new one the same night may take its place; deleting it takes the feathers back.
  const story = await post(SARA, CLUB, "d.mp4", "approved", "stories");
  assertEquals(await total(SARA), 700);
  await db.query("update public.stories set view_count = 9 where id = $1", [story]);
  await db.query("delete from public.stories where id = $1", [story]);
  assertEquals(await total(SARA), 500);
  const ran = await post(SARA, CLUB, "e.mp4", "approved", "stories");
  await db.query("update public.stories set expires_at = now() - interval '1 minute' where id = $1", [ran]);
  await db.query("delete from public.stories where id = $1", [ran]);
  assertEquals(await total(SARA), 700); // it ran its 24 hours
});

Deno.test("trouble with feathers never stops a post", async () => {
  const { call, partner, code, db } = await open(); await partner();
  await call(BAT, "enter_feather_code", await code());
  await db.exec("alter table public.feather_entries rename to broken");
  await db.query("insert into public.posts(user_id, venue_ref, media_url) values ($1, $2, 'x.jpg')", [BAT, CLUB]);
  assertEquals((await db.query("select 1 from public.posts")).rows.length, 1);
});

Deno.test("admins see it all, take back, and can switch it off", async () => {
  const { call, total, partner, code, db } = await open(); await partner();
  await call(BAT, "enter_feather_code", await code());
  const all = await call(ADMIN, "admin_feathers");
  assertEquals([all.enabled, all.month_given, all.people], [true, 500, 1]);
  assertEquals((all.venues as Json[])[0], { ref: CLUB, active: true, name: "Sugar Lounge", tonight: 1, month: 1, staff: [], login: null, on_shift: 0 });
  const entry = (all.entries as Json[])[0];
  assertEquals([entry.username, entry.kind, entry.venue], ["bat", "visit", "Sugar Lounge"]);
  await assertRejects(() => call(ADMIN, "admin_void_feathers", entry.id, " "), Error, "Reason needed");
  await call(ADMIN, "admin_void_feathers", entry.id, "Хуурамч");
  assertEquals(await total(BAT), 0);
  await assertRejects(() => call(ADMIN, "admin_void_feathers", entry.id, "Хуурамч"), Error, "Entry unavailable");
  await assertRejects(() => call(ADMIN, "admin_set_feather_venue", "osm:none", true), Error, "Venue unavailable");
  await call(ADMIN, "admin_set_feathers_enabled", false);
  assertEquals((await call(BAT, "enter_feather_code", await code())).status, "off");
  assertEquals((await call(BAT, "my_feathers")).enabled, false);
  const log = (await db.query<{ a: string }>("select action as a from public.admin_audit_log order by action")).rows.map((r) => r.a);
  assertEquals(log, ["feather_venue_on", "feathers_off", "void_feathers"]);
  for (const [fn, args] of [["admin_feathers", []], ["admin_void_feathers", [entry.id, "abc"]], ["admin_set_feather_venue", [BAR, true]],
    ["admin_set_feather_staff", [CLUB, BAT, true]], ["admin_set_feathers_enabled", [true]]] as [string, unknown[]][]) {
    await assertRejects(() => call(BAT, fn, ...args), Error, "Admins only");
  }
});

Deno.test("the app cannot give itself feathers or read the book", async () => {
  const { db, as } = await open();
  const attempts = ["select public.feather_award(auth.uid(), 'visit', 'x')", "select public.feather_content(auth.uid(), 'x', 'y')",
    "select public.feather_code(gen_random_uuid(), 1)", "select public.feather_can_show('x')", "select public.feather_audit('a','b','c','ddd')",
    "select * from public.feather_entries", "select * from public.feather_venues", "select * from public.feather_invites", "select * from public.feather_days",
    "select * from public.feather_rules", "update public.feather_rules set visit_amount = 9", "insert into public.feather_staff values ('x', auth.uid())",
    "select * from public.feather_tries", "select * from public.feather_logins", "select public.feather_end_shifts('x')",
    "select public.feather_password_key('x')"];
  for (const sql of attempts) await assertRejects(() => as(BAT, () => db.query(sql)), Error, "permission denied", sql);
  await db.exec("set role anon");
  for (const sql of ["my_feathers()", "feathers_seen()", "name_my_inviter('ana')", "enter_feather_code('1')", "feather_venue_code('x')", "admin_feathers()",
    "feather_staff_sign_in('a', 'b')", "feather_staff_sign_out('x')", "admin_make_feather_login('x', 'y')", "admin_drop_feather_login('x')"]) {
    await assertRejects(() => db.query(`select public.${sql}`), Error, "permission denied", sql);
  }
  await db.exec("reset role");
});
