// Run: deno test -A tools/deployment/tests/admin_second_step_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const MIGRATION = new URL("../../../supabase/migrations/202612280101_admin_second_step.sql", import.meta.url);
const id = (n: number) => `00000000-0000-4000-8000-00000000000${n}`;
const [PLAIN, PHONE, HALF, PERSON, BANNED] = [1, 2, 3, 4, 5].map(id);
const BASE = `
create role anon; create role authenticated; create schema auth; create schema account_private;
create function auth.jwt() returns jsonb language sql stable as $$ select nullif(current_setting('request.jwt.claims', true), '')::jsonb $$;
create function auth.uid() returns uuid language sql stable as $$ select (auth.jwt() ->> 'sub')::uuid $$;
grant usage on schema auth, public, account_private to anon, authenticated;
create table auth.mfa_factors(id uuid primary key default gen_random_uuid(), user_id uuid, status text);
create table public.profiles(id uuid primary key, is_admin boolean default false, is_banned boolean default false);
create function public.social_active() returns boolean language sql stable as $$ select auth.uid() is not null $$;
insert into public.profiles values ('${PLAIN}',true,false),('${PHONE}',true,false),('${HALF}',true,false),('${PERSON}',false,false),('${BANNED}',true,true);
insert into auth.mfa_factors(user_id, status) values ('${PHONE}','verified'),('${HALF}','unverified'),('${PERSON}','verified'),('${BANNED}','verified');`;

Deno.test("admin rights need the code once it was switched on", async () => {
  const db = new PGlite(); await db.exec(BASE);
  const sql = await Deno.readTextFile(MIGRATION);
  await db.exec(sql); await db.exec(sql);
  const admin = async (sub: string | null, aal?: string) => {
    await db.query("select set_config('request.jwt.claims', $1, false)", [sub ? JSON.stringify({ sub, aal }) : ""]);
    await db.exec(sub ? "set role authenticated" : "set role anon");
    try { return (await db.query<{ is_admin: boolean }>("select public.is_admin()")).rows[0].is_admin; } finally { await db.exec("reset role"); }
  };
  assertEquals(await admin(PLAIN, "aal1"), true); // never switched it on
  assertEquals(await admin(PHONE, "aal1"), false); // the password alone
  assertEquals(await admin(PHONE), false); // a token that does not say
  assertEquals(await admin(PHONE, "aal2"), true);
  assertEquals(await admin(HALF, "aal1"), true); // began and did not finish
  assertEquals(await admin(PERSON, "aal2"), false);
  assertEquals(await admin(BANNED, "aal2"), false);
  assertEquals(await admin(null), false);
  await db.exec("set role authenticated");
  await assertRejects(() => db.query("select account_private.second_step_passed()"));
});
