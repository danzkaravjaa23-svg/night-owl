// Run: deno test -A tools/deployment/tests/ai_moderator_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assert, assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const MIGRATION = new URL("../../../supabase/migrations/202612300101_ai_moderator.sql", import.meta.url);
const id = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const [AGREED, OLD, CLOSED, ADMIN] = [1, 2, 3, 4].map(id);
const pic = (who: string, name: string, bucket = "posts") => `https://x/storage/v1/object/public/${bucket}/${who}/${name}`;
const BASE = `
create role anon; create role authenticated; create role service_role;
create schema auth; create schema admin_private; create schema net; create schema cron;
create table auth.users(id uuid primary key, raw_user_meta_data jsonb);
create table public.profiles(id uuid primary key, username text, is_private boolean default false, is_admin boolean default false, is_banned boolean default false);
insert into auth.users values ('${AGREED}','{"community_rules_version":"2026-12-30"}'),('${OLD}','{"community_rules_version":"2026-11-03"}'),
  ('${CLOSED}','{"community_rules_version":"2027-01-01"}'),('${ADMIN}','{"community_rules_version":"not-accepted"}');
insert into public.profiles values ('${AGREED}','bat',false,false),('${OLD}','old',false,false),('${CLOSED}','closed',true,false),('${ADMIN}','boss',false,true);
create table public.posts(id uuid primary key, user_id uuid, caption text, media_url text, media_urls text[], likes integer default 0,
  moderation_status text default 'approved', moderation_version uuid default gen_random_uuid(), moderation_submitted_at timestamptz);
create table public.stories(id uuid primary key, user_id uuid, caption text, media_url text, close_friends boolean default false,
  moderation_status text default 'approved', moderation_version uuid default gen_random_uuid(), moderation_submitted_at timestamptz);
create table public.comments(id uuid primary key, user_id uuid, post_id uuid, body text,
  moderation_status text default 'approved', moderation_version uuid default gen_random_uuid(), moderation_submitted_at timestamptz);
create table public.reports(id uuid primary key default gen_random_uuid(), reporter_id uuid default gen_random_uuid(), target_type text, target_id uuid,
  target_author_id uuid, reason text, status text default 'pending', target_snapshot jsonb default '{}', created_at timestamptz default now());
create table public.admin_audit_log(actor_id uuid, actor_username text, action text, target_type text, target_id text, reason text);
create table admin_private.ugc_report_holds(kind text, target_id uuid, report_count integer not null default 0, report_held_at timestamptz,
  reports_cleared_at timestamptz, previously_published boolean not null default false, rejected_at timestamptz,
  updated_at timestamptz not null default clock_timestamp(), primary key(kind, target_id));
create function public.ugc_owned_media_path(v text, b text) returns text language sql as
  $$ select substring(v from '/object/public/' || b || '/(.+)$') $$;
create function public.admin_console_review_queue(text, text, integer, integer) returns jsonb language sql as
  $$ select jsonb_agg(case when h.report_held_at is not null then 'Хэрэглэгчид мэдээлсэн' end) from admin_private.ugc_report_holds h $$;
create table admin_private.push_config(singleton boolean primary key default true, dispatch_url text);
insert into admin_private.push_config(dispatch_url) values ('https://ref.supabase.co/functions/v1/push-dispatch');
create table net.calls(url text);
create function net.http_post(url text, body jsonb, headers jsonb, timeout_milliseconds integer) returns bigint
  language sql as $$ insert into net.calls values (url); select 1::bigint $$;
create function cron.schedule(text, text, text) returns bigint language sql as 'select 1::bigint';`;

async function start() {
  const db = new PGlite(); await db.exec(BASE);
  const sql = await Deno.readTextFile(MIGRATION);
  await db.exec(sql); await db.exec(sql); // safe to run twice
  // deno-lint-ignore no-explicit-any
  const server = async (call: string, values: unknown[] = []): Promise<any> => {
    await db.exec("set role service_role");
    try { return (await db.query<{ r: unknown }>(`select public.${call} r`, values)).rows[0].r; } finally { await db.exec("reset role"); }
  };
  // deno-lint-ignore no-explicit-any
  const one = async (query: string): Promise<any> => (await db.query<{ r: unknown }>(query)).rows[0]?.r;
  const status = (table: string, n: number) => one(`select moderation_status r from public.${table} where id = '${id(n)}'`);
  const on = () => db.exec("update admin_private.moderator_config set enabled = true, chat_id = -5");
  return { db, server, one, status, on };
}

Deno.test("only what is public and agreed to is looked at, and once", async () => {
  const { db, server, one, on } = await start();
  await db.exec(`insert into public.posts(id,user_id,caption) values ('${id(10)}','${AGREED}','before')`);
  assertEquals(await one("select count(*)::int r from admin_private.moderator_checks"), 0); // switched off
  await on();
  await db.exec(`
    insert into public.posts(id,user_id,caption,media_url,media_urls) values
      ('${id(11)}','${AGREED}','hi','${pic(AGREED, "a.jpg")}',array['${pic(AGREED, "a.jpg")}','${pic(AGREED, "b.MP4")}']),
      ('${id(12)}','${OLD}','has not agreed',null,null), ('${id(13)}','${CLOSED}','closed',null,null), ('${id(14)}','${ADMIN}','x',null,null);
    insert into public.stories(id,user_id,close_friends) values ('${id(21)}','${AGREED}',true);
    insert into public.comments(id,user_id,post_id,body) values ('${id(31)}','${AGREED}','${id(13)}','under a closed one'),('${id(32)}','${AGREED}','${id(11)}','open');
    insert into public.posts(id,user_id,moderation_status) values ('${id(15)}','${AGREED}','pending');`);
  assertEquals(await one("select distinct url r from net.calls"), "https://ref.supabase.co/functions/v1/moderator");
  const found = await server("moderator_wanted()");
  assertEquals(found.map((c: { kind: string }) => c.kind).sort(), ["comment", "post"]);
  const post = found.find((c: { kind: string }) => c.kind === "post");
  assertEquals([post.ask, post.show, post.reported, post.author, post.text], [true, true, false, "bat", "hi"]);
  assertEquals(post.files.map((f: { name: string }) => f.name).sort(), [`${AGREED}/a.jpg`, `${AGREED}/b.MP4.thumb.jpg`]);
  assertEquals(await server("moderator_wanted()"), []); // somebody is at it

  // Nothing wrong: nothing is kept. A like asks nothing, an edit does.
  assertEquals(await server("moderator_found($1,false,$2,null)", [post.id, { sexual: 0.1 }]), { tell: false, held: false });
  await db.exec(`update public.posts set likes = 1 where id = '${id(11)}'`);
  assertEquals(await one("select count(*)::int r from admin_private.moderator_checks where kind = 'post'"), 0);
  await db.exec(`update public.posts set caption = 'new', moderation_version = gen_random_uuid() where id = '${id(11)}'`);
  assertEquals((await server("moderator_wanted()")).map((c: { text: string }) => c.text), ["new"]);
});

Deno.test("what the AI is almost sure of waits unseen; a person puts it back or removes it", async () => {
  const { db, server, one, status, on } = await start();
  await on();
  const flag = async (n: number, scores: Record<string, number>) => {
    await db.exec(`insert into public.posts(id,user_id,caption) values ('${id(n)}','${AGREED}','x')`);
    const [check] = await server("moderator_wanted()");
    const told = await server("moderator_found($1,true,$2,'AI: садар самуун 95%')", [check.id, scores]);
    await server("moderator_told($1,$2)", [check.id, n]);
    return { check: check.id, held: told.held };
  };
  const mild = await flag(11, { harassment: 0.97 }); // not one of the grave kinds
  assertEquals([mild.held, await status("posts", 11)], [false, "approved"]);
  const grave = await flag(12, { sexual: 0.95 });
  assertEquals([grave.held, await status("posts", 12)], [true, "pending"]);
  assert(JSON.stringify(await one("select public.admin_console_review_queue('all','pending',0,30) r")).includes("садар самуун 95%"));

  const decide = (check: string, message: number, what: string) => server("moderator_decide($1,$2,$3,'Bold')", [check, message, what]);
  assertEquals(await decide(grave.check, 99, "keep"), { state: "changed" }); // the button of an older message
  assertEquals(await decide(grave.check, 12, "keep"), { state: "done", decision: "keep", by: "Bold" });
  assertEquals([await status("posts", 12), await one(`select report_held_at is null and previously_published r from admin_private.ugc_report_holds where target_id='${id(12)}'`)], ["approved", true]);
  assertEquals(await decide(grave.check, 12, "remove"), { state: "decided", decision: "keep", by: "Bold" });

  await decide(mild.check, 11, "remove");
  assertEquals([await status("posts", 11), await one(`select rejected_at is not null r from admin_private.ugc_report_holds where target_id='${id(11)}'`)], ["rejected", true]);
  assertEquals((await db.query("select actor_id, actor_username, action, target_type from public.admin_audit_log order by action")).rows, [
    { actor_id: null, actor_username: "Telegram: Bold", action: "approved_content", target_type: "post" },
    { actor_id: null, actor_username: "Telegram: Bold", action: "rejected_content", target_type: "post" }]);

  const gone = await flag(13, { sexual: 0.7 });
  await db.exec(`delete from public.posts where id = '${id(13)}'`);
  assertEquals(await decide(gone.check, 13, "remove"), { state: "gone" });
});

Deno.test("a report is told whatever the AI says; about children nothing leaves", async () => {
  const { db, server, one, status, on } = await start();
  await db.exec(`insert into public.posts(id,user_id,caption) values ('${id(11)}','${AGREED}','a'),('${id(12)}','${OLD}','b'),('${id(13)}','${CLOSED}','c'),('${id(14)}','${ADMIN}','d')`);
  await on();
  const report = (type: string, n: number, author: string, reason: string, said = "{}") =>
    db.exec(`insert into public.reports(target_type,target_id,target_author_id,reason,target_snapshot) values ('${type}','${id(n)}','${author}','${reason}','${said}')`);
  await report("post", 11, AGREED, "spam"); await report("post", 11, AGREED, "hate");
  await report("post", 12, OLD, "spam"); await report("post", 13, CLOSED, "spam"); await report("post", 14, ADMIN, "spam");
  await report("message", 50, AGREED, "harassment", '{"body":"words of a chat"}');
  await report("user", 1, AGREED, "underage", '{"body":"bio"}');
  // deno-lint-ignore no-explicit-any
  const found: any[] = await server("moderator_wanted()");
  const of = (kind: string, text: string) => { const c = found.find((c) => c.kind === kind && c.text === text); return [c.ask, c.show, c.child]; };
  assertEquals(found.length, 6);
  assertEquals(of("post", "a"), [true, true, false]);
  assertEquals(of("post", "b"), [false, false, false]);
  assertEquals(of("post", "c"), [true, false, false]);
  assertEquals(of("message", "words of a chat"), [true, false, false]);
  assertEquals(of("user", "bio"), [false, false, true]);
  const twice = found.find((c) => c.text === "a");
  assertEquals([twice.people, twice.reasons], [2, ["hate", "spam"]]);

  for (const [i, c] of found.entries()) {
    assertEquals((await server("moderator_found($1,null,null,null)", [c.id])).tell, true);
    await server("moderator_told($1,$2)", [c.id, i]);
  }
  await report("post", 11, AGREED, "other"); // told already
  assertEquals(await server("moderator_wanted()"), []);

  const at = (text: string) => found.findIndex((c) => c.text === text);
  const decide = (text: string, what: string) => server("moderator_decide($1,$2,$3,'Bold')", [found[at(text)].id, at(text), what]);
  assertEquals(await decide("d", "ban"), { state: "admin" });
  await assertRejects(() => decide("words of a chat", "remove"));
  await decide("b", "keep");
  assertEquals([await status("posts", 12), await one(`select status r from public.reports where target_id='${id(12)}'`)], ["approved", "reviewed"]);
  await decide("a", "ban");
  assertEquals([await status("posts", 11), await one(`select is_banned r from public.profiles where id='${AGREED}'`)], ["rejected", true]);
  assertEquals(await one(`select string_agg(distinct status, ',') r from public.reports where target_id='${id(11)}'`), "resolved");
});

Deno.test("nobody but the function may ask; a report is saved whatever breaks", async () => {
  const { db, server, one, on } = await start();
  await on();
  for (const role of ["anon", "authenticated"]) {
    await db.exec(`set role ${role}`);
    for (const call of ["moderator_wanted()", "moderator_chat()", `moderator_decide('${id(1)}',1,'keep','x')`, "moderator_seen_chat(1,'x')"]) {
      await assertRejects(() => db.query(`select public.${call}`));
    }
    await db.exec("reset role");
  }
  await server("moderator_seen_chat(-9,'Another group')");
  assertEquals(await server("moderator_chat()"), -5);
  await server("moderator_seen_chat(-100,'Admins',-5)"); // the bound group grew
  assertEquals(await server("moderator_chat()"), -100);
  await db.exec("drop table net.calls");
  await db.exec(`insert into public.reports(target_type,target_id,target_author_id,reason) values ('post','${id(11)}','${AGREED}','spam')`);
  assertEquals(await one("select count(*)::int r from public.reports"), 1);
});
