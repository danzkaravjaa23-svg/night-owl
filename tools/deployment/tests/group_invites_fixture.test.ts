// Run: deno test -A tools/deployment/tests/group_invites_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const MIGRATION = new URL("../../../supabase/migrations/202612190002_group_invites.sql", import.meta.url);
const id = (n: number) => `00000000-0000-4000-8000-0000000000${(16 + n).toString(16)}`;
// The maker of the groups, somebody who follows them, a stranger, somebody
// they chat with by an accepted request, and a second stranger.
const [MAKER, FAN, STR, CHAT, OTHER] = [1, 2, 3, 4, 5].map(id);
const BASE = `
create role anon; create role authenticated; create schema auth;
create table auth.users(id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
create function auth.role() returns text language sql stable as $$ select nullif(current_setting('request.jwt.claim.role', true), '') $$;
grant usage on schema auth, public to anon, authenticated; grant execute on function auth.uid(), auth.role() to anon, authenticated;
create table public.profiles(id uuid primary key references auth.users(id) on delete cascade, username text unique, full_name text, avatar_url text, is_banned boolean default false);
create table public.follows(follower_id uuid, following_id uuid, primary key(follower_id, following_id));
create table public.dm_requests(requester_id uuid, target_id uuid, status text default 'pending');
create table public.blocks(blocker_id uuid, blocked_id uuid, primary key(blocker_id, blocked_id));
create table public.group_chats(id uuid primary key default gen_random_uuid(), name text not null, created_by uuid references public.profiles(id) on delete set null, created_at timestamptz default now());
create table public.group_members(group_id uuid not null references public.group_chats(id) on delete cascade, user_id uuid not null references public.profiles(id) on delete cascade,
  joined_at timestamptz default now(), primary key(group_id, user_id));
create table public.notifications(id uuid primary key default gen_random_uuid(), user_id uuid, actor_id uuid, actor_name text, type text, message text, created_at timestamptz default now());
create function public.social_active() returns boolean language sql stable security definer as $$
  select exists(select 1 from public.profiles where id = auth.uid() and not coalesce(is_banned, false)) $$;
create function public.social_group_member(p_group uuid) returns boolean language sql stable security definer as $$
  select public.social_active() and exists(select 1 from public.group_members m where m.group_id = p_group and m.user_id = auth.uid()) $$;
create function public.social_pair_blocked(a uuid, b uuid) returns boolean language sql stable security definer as $$
  select exists(select 1 from public.blocks where (blocker_id = a and blocked_id = b) or (blocker_id = b and blocked_id = a)) $$;
create function public.social_group_can_add(p_group uuid, p_user uuid) returns boolean language sql stable security definer as $$
  select public.social_group_member(p_group) and exists(select 1 from public.group_chats g where g.id = p_group and g.created_by = auth.uid()) $$;
create function public.create_group(p_name text, p_member_ids uuid[]) returns uuid language sql security definer as $$ select null::uuid $$;
alter table public.group_members enable row level security;
create policy gm_insert on public.group_members for insert with check (auth.uid() = user_id or exists(select 1 from public.group_chats c where c.id = group_id and c.created_by = auth.uid()));
create policy hosted_group_members_add on public.group_members as restrictive for insert to authenticated with check (public.social_group_can_add(group_id, user_id));
create policy hosted_group_members_read on public.group_members for select to authenticated using (public.social_group_member(group_id));
grant select, insert, update, delete on all tables in schema public to authenticated;
insert into auth.users(id) values ('${MAKER}'), ('${FAN}'), ('${STR}'), ('${CHAT}'), ('${OTHER}');
insert into public.profiles(id, username, full_name) values ('${MAKER}','maker','Maker M'), ('${FAN}','fan',null), ('${STR}','stranger',null), ('${CHAT}','chat',null), ('${OTHER}','other',null);
insert into public.follows values ('${FAN}','${MAKER}'), ('${MAKER}','${STR}');
insert into public.dm_requests values ('${CHAT}','${MAKER}','accepted'), ('${OTHER}','${MAKER}','pending');`;

type Row = Record<string, unknown>;
async function open() {
  const db = new PGlite(); await db.exec(BASE);
  // Twice: a migration that stopped half way can be run again.
  for (let i = 0; i < 2; i++) await db.exec(await Deno.readTextFile(MIGRATION));
  const as = async (u: string | null, sql: string): Promise<Row[]> => {
    await db.exec(u ? "set role authenticated" : "set role anon");
    await db.query(`select set_config('request.jwt.claim.sub', $1, false), set_config('request.jwt.claim.role', $2, false)`, [u ?? "", u ? "authenticated" : "anon"]);
    try { return (await db.query<Row>(sql)).rows; } finally {
      await db.exec("reset role"); await db.exec("select set_config('request.jwt.claim.sub', '', false), set_config('request.jwt.claim.role', '', false)");
    }
  };
  const one = async (sql: string) => (await db.query<Row>(sql)).rows[0];
  const list = async (sql: string) => (await db.query<Row>(sql)).rows.map((r) => Object.values(r)[0]);
  const group = async (who: string[], name = "Party") => (await as(MAKER, `select public.create_group('${name}', array['${who.join("','")}']::uuid[]) g`))[0].g as string;
  const members = (g: string) => list(`select p.username from public.group_members m join public.profiles p on p.id = m.user_id where m.group_id = '${g}' order by 1`);
  const invited = (g: string) => list(`select p.username || ':' || i.status from public.group_invites i join public.profiles p on p.id = i.user_id where i.group_id = '${g}' order by 1`);
  return { db, as, one, list, group, members, invited };
}

Deno.test("a new group: who welcomes it joins, a stranger is asked", async () => {
  const { as, one, group, members, invited } = await open();
  const g = await group([FAN, STR, CHAT, OTHER]);
  // Fan follows the maker, Chat accepted their request. The maker following
  // the stranger, or the other one's unanswered request, is no yes.
  assertEquals(await members(g), ["chat", "fan", "maker"]);
  assertEquals(await invited(g), ["other:pending", "stranger:pending"]);
  assertEquals(await one(`select type, message, actor_name from public.notifications where user_id = '${STR}'`),
    { type: "group_invite", message: "maker таныг «Party» группт урьлаа", actor_name: "maker" });
  assertEquals((await one(`select count(*)::int n from public.notifications where user_id in ('${FAN}', '${CHAT}')`)).n, 0);
  // Only strangers: the group exists with its maker alone until one says yes.
  const alone = await group([STR], "Two");
  assertEquals(await members(alone), ["maker"]);
  // The same person within a day: a row in the list, no second notice.
  assertEquals((await one(`select count(*)::int n from public.notifications where user_id = '${STR}'`)).n, 1);
  assertEquals((await as(STR, "select group_name from public.my_group_invites()")).map((r) => r.group_name).sort(), ["Party", "Two"]);
});

Deno.test("the invited one sees who asks and answers", async () => {
  const { as, group, members, invited } = await open();
  const g = await group([FAN, STR, OTHER]);
  assertEquals(await as(STR, "select group_id, group_name, inviter_id, inviter_username, inviter_full_name, member_count from public.my_group_invites()"),
    [{ group_id: g, group_name: "Party", inviter_id: MAKER, inviter_username: "maker", inviter_full_name: "Maker M", member_count: 2 }]);
  assertEquals(await as(FAN, "select * from public.my_group_invites()"), []);
  // Not a member yet: the group's people cannot be read.
  assertEquals(await as(STR, `select user_id from public.group_members where group_id = '${g}'`), []);
  assertEquals((await as(STR, `select public.respond_group_invite('${g}', true) r`))[0].r, "joined");
  assertEquals(await members(g), ["fan", "maker", "stranger"]);
  assertEquals(await as(STR, "select * from public.my_group_invites()"), []);
  await assertRejects(() => as(STR, `select public.respond_group_invite('${g}', true)`), Error, "Invite not found");
  // A no closes it: asking again changes nothing and tells nobody.
  assertEquals((await as(OTHER, `select public.respond_group_invite('${g}', false) r`))[0].r, "declined");
  assertEquals(await as(OTHER, "select * from public.my_group_invites()"), []);
  assertEquals((await as(MAKER, `select public.add_group_members('${g}', array['${OTHER}']::uuid[]) r`))[0].r, { added: 0, invited: 0 });
  assertEquals(await invited(g), ["other:declined"]);
  await assertRejects(() => as(OTHER, `select public.respond_group_invite('${g}', true)`), Error, "Invite not found");
  await assertRejects(() => as(FAN, `select public.respond_group_invite('${g}', true)`), Error, "Invite not found");
  await assertRejects(() => as(null, `select public.respond_group_invite('${g}', true)`), Error, "permission denied");
});

Deno.test("adding later: only the maker, and the same rule", async () => {
  const { db, as, group, members, invited } = await open();
  const g = await group([FAN]);
  const add = (u: string, who: string[]) => as(u, `select public.add_group_members('${g}', '{${who.join(",")}}'::uuid[]) r`).then((r) => r[0].r);
  await assertRejects(() => add(FAN, [CHAT]), Error, "Not allowed");
  await assertRejects(() => add(STR, [STR]), Error, "Not allowed");
  assertEquals(await add(MAKER, [CHAT, STR, FAN, MAKER]), { added: 1, invited: 1 });
  assertEquals(await members(g), ["chat", "fan", "maker"]);
  assertEquals(await invited(g), ["stranger:pending"]);
  assertEquals(await add(MAKER, [STR]), { added: 0, invited: 0 });
  // The maker sees whom they wait for; nobody else does.
  assertEquals((await as(MAKER, `select username from public.group_invited('${g}')`)).map((r) => r.username), ["stranger"]);
  assertEquals(await as(FAN, `select username from public.group_invited('${g}')`), []);
  // Once the stranger follows the maker, adding them needs no answer.
  await db.exec(`insert into public.follows values ('${STR}', '${MAKER}')`);
  assertEquals(await add(MAKER, [STR]), { added: 1, invited: 0 });
  assertEquals(await invited(g), []);
  await assertRejects(() => add(MAKER, []), Error, "Valid member IDs");
  await assertRejects(() => add(MAKER, [id(99)]), Error, "unavailable");
});

Deno.test("an older build writing members itself cannot add a stranger", async () => {
  const { as, group, members } = await open();
  const g = await group([FAN]);
  const put = (u: string, who: string) => as(u, `insert into public.group_members(group_id, user_id) values ('${g}', '${who}')`);
  await assertRejects(() => put(MAKER, STR), Error, "row-level security");
  await assertRejects(() => put(STR, STR), Error, "row-level security");
  await assertRejects(() => put(FAN, CHAT), Error, "row-level security");
  await put(MAKER, CHAT);
  assertEquals(await members(g), ["chat", "fan", "maker"]);
  await assertRejects(() => as(STR, `insert into public.group_invites(group_id, user_id, invited_by) values ('${g}', '${STR}', '${MAKER}')`), Error, "permission denied");
  await assertRejects(() => as(STR, "select * from public.group_invites"), Error, "permission denied");
});

Deno.test("blocks", async () => {
  const { db, as, group, members, invited } = await open();
  const g = await group([FAN, STR, OTHER]);
  // The invited one blocks the maker: the invitation is gone.
  await db.exec(`insert into public.blocks values ('${STR}', '${MAKER}')`);
  assertEquals(await invited(g), ["other:pending"]);
  await assertRejects(() => as(MAKER, `select public.add_group_members('${g}', array['${STR}']::uuid[])`), Error, "unavailable");
  await assertRejects(() => as(MAKER, `select public.create_group('X', array['${STR}']::uuid[])`), Error, "unavailable");
  // A member and the invited one have blocked each other: saying yes does
  // not put them into one room, and the invitation does not stay.
  await db.exec(`insert into public.blocks values ('${FAN}', '${OTHER}')`);
  assertEquals((await as(OTHER, `select public.respond_group_invite('${g}', true) r`))[0].r, "unavailable");
  assertEquals(await members(g), ["fan", "maker"]);
  assertEquals(await invited(g), []);
  // Nobody new may have a block with a member.
  await assertRejects(() => as(MAKER, `select public.add_group_members('${g}', array['${OTHER}']::uuid[])`), Error, "unavailable");
  // A banned inviter's invitations are not shown.
  const h = await group([CHAT, OTHER], "H");
  await db.exec(`update public.profiles set is_banned = true where id = '${MAKER}'`);
  assertEquals(await as(OTHER, "select * from public.my_group_invites()"), []);
  assertEquals(await invited(h), ["other:pending"]);
});

Deno.test("pace: at most 40 invitations an hour from one person", async () => {
  const { db, as, group } = await open();
  await db.exec(`insert into auth.users(id) select ('00000000-0000-4000-8000-0000000001' || lpad(n::text, 2, '0'))::uuid from generate_series(1, 45) n;
    insert into public.profiles(id, username) select ('00000000-0000-4000-8000-0000000001' || lpad(n::text, 2, '0'))::uuid, 'p' || n from generate_series(1, 45) n;`);
  const many = (from: number, to: number) => Array.from({ length: to - from + 1 }, (_, i) => `00000000-0000-4000-8000-0000000001${String(from + i).padStart(2, "0")}`);
  const g = await group(many(1, 39));
  assertEquals((await as(MAKER, `select public.add_group_members('${g}', array['${many(40, 40).join("','")}']::uuid[]) r`))[0].r, { added: 0, invited: 1 });
  await assertRejects(() => as(MAKER, `select public.add_group_members('${g}', array['${many(41, 41).join("','")}']::uuid[])`), Error, "Slow down");
  await assertRejects(() => group(many(41, 45), "More"), Error, "Slow down");
  // Followers are not invitations and still go in.
  assertEquals((await as(MAKER, `select public.add_group_members('${g}', array['${CHAT}']::uuid[]) r`))[0].r, { added: 1, invited: 0 });
  // An hour later the maker can invite again.
  await db.exec("update public.group_invites set created_at = now() - interval '61 minutes'");
  assertEquals((await as(MAKER, `select public.add_group_members('${g}', array['${many(41, 41).join("','")}']::uuid[]) r`))[0].r, { added: 0, invited: 1 });
});

Deno.test("a deleted account or group leaves nothing behind", async () => {
  const { db, group, invited, one } = await open();
  const g = await group([FAN, STR, OTHER]);
  await db.exec(`delete from auth.users where id = '${STR}'`);
  assertEquals(await invited(g), ["other:pending"]);
  await db.exec(`delete from public.group_chats where id = '${g}'`);
  assertEquals((await one("select count(*)::int n from public.group_invites")).n, 0);
});
