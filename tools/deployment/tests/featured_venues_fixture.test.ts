// Run: deno test -A tools/deployment/tests/featured_venues_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const MIGRATION = new URL("../../../supabase/migrations/202612090009_featured_venues.sql", import.meta.url);
const ADMIN = "00000000-0000-4000-8000-00000000000a", USER = "00000000-0000-4000-8000-00000000000b";
const V1 = "00000000-0000-4000-8000-0000000000c1", V2 = "00000000-0000-4000-8000-0000000000c2";
const BASE = `
create role anon; create role authenticated; create schema auth;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated; grant execute on function auth.uid() to anon, authenticated;
create table public.profiles(id uuid primary key, is_admin boolean default false);
create table public.venues(id uuid primary key, owner_id uuid, name text, venue_type text, description text, address text, district text,
  phone text, cover_url text, open_time text, close_time text, lat double precision, lng double precision,
  moderation_status text not null default 'pending', created_at timestamptz default now());
create function public.is_admin() returns boolean language sql stable security definer as $$ select exists(select 1 from public.profiles where id = auth.uid() and is_admin) $$;
insert into public.profiles values ('${ADMIN}', true), ('${USER}', false);
insert into public.venues(id, name, moderation_status) values ('${V1}', 'Approved place', 'approved'), ('${V2}', 'Pending place', 'pending');
grant usage on schema public to anon, authenticated;`;
Deno.test("only admins feature approved venues; everyone reads the list", async () => {
  const db = new PGlite(); await db.exec(BASE); await db.exec(await Deno.readTextFile(MIGRATION));
  const as = async <T>(u: string, fn: () => Promise<T>) => {
    await db.exec("set role authenticated"); await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [u]);
    try { return await fn(); } finally { await db.exec("reset role"); }
  };
  const feature = (u: string, v: string, on = true) => as(u, () => db.query("select public.set_featured_venue($1::uuid, $2, $3)", [v, on, "Lounge"]));
  const list = async () => (await as(USER, () => db.query<{ name: string }>("select * from public.featured_venues_list()"))).rows;
  await assertRejects(() => feature(USER, V1), Error, "Admins only");
  await assertRejects(() => feature(ADMIN, V2), Error, "Venue must be approved");
  await feature(ADMIN, V1); await feature(ADMIN, V1);
  assertEquals((await list()).map((r) => r.name), ["Approved place"]);
  await assertRejects(() => as(USER, () => db.query("select * from public.admin_venues_for_featuring()")), Error, "Admins only");
  assertEquals((await as(ADMIN, () => db.query("select * from public.admin_venues_for_featuring()"))).rows.length, 2);
  await db.exec(`update public.venues set moderation_status = 'pending' where id = '${V1}'`);
  assertEquals((await list()).length, 0);
  await db.exec(`update public.venues set moderation_status = 'approved' where id = '${V1}'`);
  await feature(ADMIN, V1, false);
  assertEquals((await list()).length, 0);
  await assertRejects(() => as(USER, () => db.query("select * from public.featured_venues")));
});
