// Run: deno test -A tools/deployment/tests/shared_media_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const MIGRATION = new URL("../../../supabase/migrations/202612280102_shared_media.sql", import.meta.url);
const id = (n: number) => `00000000-0000-4000-8000-00000000000${n}`;
const [ME, OPEN, CLOSED, BLOCKER] = [1, 2, 3, 4].map(id);
const BASE = `
create role anon; create role authenticated; create role service_role;
create schema auth; create schema account_private; create schema admin_private; create schema net;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth, public to anon, authenticated, service_role;
create table public.profiles(id uuid primary key, is_private boolean not null default false);
insert into public.profiles values ('${ME}',false),('${OPEN}',false),('${CLOSED}',true),('${BLOCKER}',false);
create function public.social_media_readable(b text, n text) returns boolean language sql stable as
  $$ select n like '%.jpg' and n not like '%.thumb.jpg' and n not like '${BLOCKER}/%' $$;
create table admin_private.push_config(singleton boolean primary key default true, enabled boolean default true, dispatch_url text);
insert into admin_private.push_config(dispatch_url) values ('https://ref.supabase.co/functions/v1/push-dispatch');
create table net.calls(url text);
create function net.http_post(url text, body jsonb, headers jsonb, timeout_milliseconds integer) returns bigint
  language sql as $$ insert into net.calls values (url); select 1::bigint $$;`;

Deno.test("an address is shared with those who may see the file, and made once", async () => {
  const db = new PGlite(); await db.exec(BASE);
  const sql = await Deno.readTextFile(MIGRATION);
  await db.exec(sql); await db.exec(sql);
  const as = async <T>(role: string, sub: string, query: string, values: unknown[] = []) => {
    await db.query("select set_config('request.jwt.claim.sub', $1, false)", [sub]);
    await db.exec(`set role ${role}`);
    try { return (await db.query<T>(query, values)).rows; } finally { await db.exec("reset role"); }
  };
  const ask = (names: string[], bucket = "posts") =>
    as<{ name: string; address: string }>("authenticated", ME, "select * from public.shared_media($1, $2)", [bucket, names]);
  const wanted = async () => (await as<{ name: string }>("service_role", "", "select * from public.shared_media_wanted()")).map((r) => r.name).sort();
  const make = (made: Record<string, string | null>, minutes = 60) =>
    as("service_role", "", "select public.shared_media_made('posts', $1::jsonb, now() + make_interval(mins => $2))", [JSON.stringify(made), minutes]);
  const calls = async () => (await db.query<{ url: string }>("select url from net.calls")).rows.map((r) => r.url);

  const pic = `${OPEN}/1.jpg`, thumb = `${pic}.thumb.jpg`;
  // Not yet made; a closed account and one that blocks me are never noted.
  assertEquals(await ask([pic, pic, thumb, `${CLOSED}/1.jpg`, `${BLOCKER}/1.jpg`]), []);
  assertEquals(await wanted(), [pic, thumb]);
  assertEquals(await calls(), ["https://ref.supabase.co/functions/v1/shared-media"]);
  await ask([pic]); // already asked for in this minute
  assertEquals((await calls()).length, 1);

  await make({ [pic]: "/object/sign/posts/1?token=t", [thumb]: null });
  assertEquals(await ask([pic, thumb]), [{ name: pic, address: "/object/sign/posts/1?token=t" }]);
  assertEquals(await wanted(), []); // a file that is not there is not asked for again
  assertEquals((await calls()).length, 1);

  // Whoever loses the sight of the file gets the address no more.
  await db.exec(`update public.profiles set is_private = true where id = '${OPEN}'`);
  assertEquals(await ask([pic]), []);
  await db.exec(`update public.profiles set is_private = false where id = '${OPEN}'`);

  // Too little time left: asked for again, and not handed out.
  await make({ [pic]: "/object/sign/posts/1?token=t" }, 5);
  assertEquals(await ask([pic]), []);
  assertEquals(await wanted(), [pic]);

  assertEquals(await ask([pic], "stories"), []);
  assertEquals(await ask([pic], "chat"), []);
  await assertRejects(() => as("anon", "", "select * from public.shared_media('posts', array['x'])"));
  await assertRejects(() => as("authenticated", ME, "select * from public.shared_media_wanted()"));
  await assertRejects(() => as("authenticated", ME, "select public.shared_media_made('posts', '{}', now())"));
  await assertRejects(() => as("authenticated", ME, "select * from account_private.shared_media"));

  // No pg_net: pictures open all the same.
  await db.exec("drop table net.calls");
  assertEquals(await ask([`${OPEN}/2.jpg`]), []);
});
