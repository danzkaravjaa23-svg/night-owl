// Run: deno test -A tools/deployment/tests/places_fixes_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const MIGRATION = new URL("../../../supabase/migrations/202612230102_places_fixes.sql", import.meta.url);
const id = (n: number) => `00000000-0000-4000-8000-0000000000${(16 + n).toString(16)}`;
// An owner with a private profile, two guests, a third person and an admin.
const [OWNER, ANA, BAT, ZAYA, ADMIN] = [1, 2, 3, 4, 5].map(id);
const BAR = id(31), CAFE = id(32), PARTY = id(33), SHOW = id(34);
const BASE = `
create role anon; create role authenticated; create schema auth;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth, public to anon, authenticated; grant execute on function auth.uid() to anon, authenticated;
create table public.profiles(id uuid primary key, username text, is_banned boolean default false, is_admin boolean default false, is_private boolean default false);
create table public.follows(follower_id uuid, following_id uuid);
create table public.blocks(blocker_id uuid, blocked_id uuid);
create table public.venues(id uuid primary key, owner_id uuid, name text not null, venue_type text, address text, district text, lat double precision, lng double precision,
  cover_url text, phone text, description text, checkin_count int default 0);
create table public.venue_catalog(ref text primary key, venue_id uuid unique references public.venues(id) on delete cascade, name text not null, venue_type text, address text,
  district text, lat double precision, lng double precision, cover_url text, phone text, reviewed_at timestamptz, reviewed_by uuid);
create table public.pilot_venues(venue_ref text primary key);
create table public.checkins(user_id uuid, venue_id uuid, audience text not null default 'self', expires_at timestamptz);
create table public.venue_reviews(id uuid primary key default gen_random_uuid(), venue_id uuid, user_id uuid, rating int, comment text, photos text[] not null default '{}');
create table public.events(id uuid primary key, venue_id uuid, organizer_id uuid, title text);
create function public.is_admin() returns boolean language sql stable security definer as $$ select exists(select 1 from public.profiles where id = auth.uid() and is_admin) $$;
create function public.social_pair_blocked(a uuid, b uuid) returns boolean language sql stable security definer as $$
  select exists(select 1 from public.blocks where (blocker_id = a and blocked_id = b) or (blocker_id = b and blocked_id = a)) $$;
revoke all on function public.social_pair_blocked(uuid, uuid) from public;
create function public.can_view_author(p_author uuid) returns boolean language sql stable security definer as $$
  select exists(select 1 from public.profiles p where p.id = p_author and (p.id = auth.uid() or (not coalesce(p.is_banned, false) and not public.social_pair_blocked(auth.uid(), p.id)
    and (not p.is_private or exists(select 1 from public.follows f where f.follower_id = auth.uid() and f.following_id = p.id))))) $$;
create function public.sync_venue_catalog() returns trigger language plpgsql security definer as $$ begin
  insert into public.venue_catalog(ref, venue_id, name, address, cover_url) values (new.id::text, new.id, new.name, new.address, new.cover_url)
    on conflict(ref) do update set name = excluded.name, address = excluded.address, cover_url = excluded.cover_url; return new; end $$;
create trigger sync_venue_catalog after insert or update on public.venues for each row execute function public.sync_venue_catalog();
alter table public.checkins enable row level security; create policy own on public.checkins for select using (user_id = auth.uid());
alter table public.venue_reviews enable row level security; create policy seen on public.venue_reviews for select using (true);
create policy own on public.venue_reviews for insert with check (user_id = auth.uid());
alter table public.events enable row level security; create policy seen on public.events for select using (true);
grant select, insert, update, delete on all tables in schema public to authenticated; grant select on all tables in schema public to anon;
insert into public.profiles(id, username, is_private, is_admin) values ('${OWNER}','owner',true,false), ('${ANA}','ana',false,false), ('${BAT}','bat',false,false),
  ('${ZAYA}','zaya',false,false), ('${ADMIN}','admin',false,true);
insert into public.venues(id, owner_id, name) values ('${BAR}','${OWNER}','Bar'), ('${CAFE}','${ZAYA}','Cafe');
insert into public.events values ('${PARTY}','${BAR}','${OWNER}','Party'), ('${SHOW}','${CAFE}','${BAT}','Show');
insert into public.venue_reviews(venue_id, user_id, rating) values ('${BAR}','${ANA}',5), ('${BAR}','${BAT}',1);`;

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
  const seen = async (u: string | null, sql: string) => (await as(u, sql)).map((r) => Object.values(r)[0]);
  return { db, as, one, seen };
}

Deno.test("an owner learns how many are there now, and nobody's name", async () => {
  const { db, as } = await open();
  await db.exec(`insert into public.checkins(user_id, venue_id, expires_at) values ('${ANA}','${BAR}',now() + interval '4 hours'), ('${BAT}','${BAR}',now() + interval '1 hour'),
    ('${ZAYA}','${BAR}',now() - interval '1 minute'), ('${ADMIN}','${CAFE}',now() + interval '1 hour')`);
  const guests = async (u: string) => (await as(u, "select public.my_venue_guests() n"))[0].n;
  assertEquals(await guests(OWNER), 2);
  assertEquals(await guests(ZAYA), 1);
  assertEquals(await guests(ANA), 0);
  assertEquals(await as(OWNER, "select * from public.checkins"), []);
  await assertRejects(() => as(null, "select public.my_venue_guests()"), Error, "permission denied");
});

Deno.test("the moderator gets the photos of a review", async () => {
  const { as, one } = await open();
  const fields = `public.ugc_public_fields('venue_reviews', '{"id": 1, "user_id": 2, "rating": 4, "comment": "x", "photos": ["a.jpg"]}')`;
  assertEquals((await one(`select ${fields} f`)).f, { rating: 4, comment: "x", photos: ["a.jpg"] });
  assertEquals((await one(`select public.ugc_public_fields('comments', '{"body": "x", "photos": ["a.jpg"]}') f`)).f, { body: "x" });
  await assertRejects(() => as(ANA, `select ${fields}`), Error, "permission denied");
});

Deno.test("what an admin corrected stays until the owner changes the place", async () => {
  const { db, one } = await open();
  const listed = () => one(`select address, phone, cover_url, reviewed_at is not null checked, (select count(*)::int from public.pilot_venues) pilot from public.venue_catalog where ref = '${BAR}'`);
  await db.exec(`update public.venue_catalog set address = 'Right street 1', cover_url = 'admin.jpg', reviewed_at = now() where ref = '${BAR}'; insert into public.pilot_venues values ('${BAR}')`);
  await db.exec(`update public.venues set checkin_count = checkin_count + 1, description = 'New words' where id = '${BAR}'`);
  assertEquals(await listed(), { address: "Right street 1", phone: null, cover_url: "admin.jpg", checked: true, pilot: 1 });
  await db.exec(`update public.venues set address = 'Owner street 2', phone = '88217108' where id = '${BAR}'`);
  assertEquals(await listed(), { address: "Owner street 2", phone: "88217108", cover_url: null, checked: false, pilot: 0 });
  // A new place is listed as before.
  await db.exec(`insert into public.venues(id, owner_id, name, address) values ('${id(35)}', '${ANA}', 'New', 'Street 3')`);
  assertEquals((await one(`select address a from public.venue_catalog where ref = '${id(35)}'`)).a, "Street 3");
});

Deno.test("reviews and events of blocked and banned people are gone, both ways", async () => {
  const { db, as, seen } = await open();
  const reviews = (u: string | null) => seen(u, "select p.username from public.venue_reviews r join public.profiles p on p.id = r.user_id order by 1");
  const events = (u: string | null) => seen(u, "select title from public.events order by 1");
  // An organizer with a private profile still invites everybody.
  assertEquals(await reviews(null), ["ana", "bat"]); assertEquals(await events(null), ["Party", "Show"]);
  await db.exec(`insert into public.blocks values ('${ANA}', '${BAT}')`);
  assertEquals(await reviews(ANA), ["ana"]); assertEquals(await events(ANA), ["Party"]);
  assertEquals(await reviews(BAT), ["bat"]); assertEquals(await events(BAT), ["Party", "Show"]);
  assertEquals(await reviews(ZAYA), ["ana", "bat"]);
  await db.exec(`update public.profiles set is_banned = true where id in ('${BAT}', '${OWNER}')`);
  for (const u of [null, ZAYA]) { assertEquals(await reviews(u), ["ana"]); assertEquals(await events(u), []); }
  // The banned one keeps their own, the admin sees everything.
  assertEquals(await events(BAT), ["Show"]); assertEquals(await reviews(ADMIN), ["ana", "bat"]); assertEquals(await events(ADMIN), ["Party", "Show"]);
  // Writing answers with the row, which must be readable: also for a private person.
  assertEquals((await as(OWNER, `insert into public.venue_reviews(venue_id, user_id, rating) values ('${CAFE}', '${OWNER}', 3) returning rating`))[0].rating, 3);
});

Deno.test("an organizer takes back their own event, nobody else's", async () => {
  const { as } = await open();
  const cancel = (u: string, event: string) => as(u, `delete from public.events where id = '${event}' returning title`).then((r) => r.map((x) => x.title));
  assertEquals(await cancel(ANA, PARTY), []);
  assertEquals(await cancel(OWNER, SHOW), []);
  assertEquals(await cancel(OWNER, PARTY), ["Party"]);
});
