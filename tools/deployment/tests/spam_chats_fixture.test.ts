// Run: deno test -A tools/deployment/tests/spam_chats_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";

const id = (n: number) => `00000000-0000-0000-0000-${String(n).padStart(12, "0")}`;
Deno.test("a chat among the spam is quiet and not counted; taken back it is as any other", async () => {
  const db = new PGlite();
  await db.exec(`create role anon; create role authenticated; create schema auth;
    create function auth.uid() returns uuid language sql stable as $f$ select nullif(current_setting('t.me', true), '')::uuid $f$;
    create table public.dm_chat_state(user_id uuid, partner_id uuid, pinned_at timestamptz, hidden_at timestamptz,
      archived_at timestamptz, muted_at timestamptz, primary key (user_id, partner_id));
    create table public.group_chat_state(group_id uuid, user_id uuid, unread int default 0, muted_at timestamptz, primary key (group_id, user_id));
    create table public.messages(sender_id uuid, receiver_id uuid, is_read boolean default false, created_at timestamptz default now());
    create function public.social_group_member(g uuid) returns boolean language sql as $f$ select g = '${id(50)}' and auth.uid() is not null $f$;
    create function public.my_chat_state() returns table(partner_id uuid, hidden_at timestamptz) language sql as $f$ select partner_id, hidden_at from public.dm_chat_state $f$;
    create function public.unread_dm_count() returns integer language sql stable as $f$
      select count(*)::integer from public.messages m left join public.my_chat_state() s on s.partner_id = m.sender_id
       where m.receiver_id = auth.uid() and m.is_read = false and (s.hidden_at is null or m.created_at > s.hidden_at) $f$;`);
  await db.exec(`create function public.push_badge_count(p_user uuid) returns integer language sql stable as $f$
      select count(*)::integer from public.messages m left join public.dm_chat_state s on s.user_id = p_user and s.partner_id = m.sender_id
       where m.receiver_id = p_user and m.is_read = false and (s.hidden_at is null or m.created_at > s.hidden_at) $f$;
    create function public.push_claim_group(p_id uuid) returns jsonb language plpgsql as $f$
    declare actor uuid := '${id(2)}'; n int;
    begin
      select count(*) into n from (values ('${id(50)}'::uuid, '${id(1)}'::uuid)) m(group_id, user_id)
        left join public.group_chat_state s on s.group_id = m.group_id and s.user_id = m.user_id
       where m.group_id = p_id and m.user_id <> actor and (s.muted_at is null or true /* named with @ */);
      return to_jsonb(n);
    end $f$;
    insert into public.messages(sender_id, receiver_id) values ('${id(2)}', '${id(1)}'), ('${id(3)}', '${id(1)}');
    insert into public.dm_chat_state(user_id, partner_id, pinned_at) values ('${id(1)}', '${id(2)}', now());`);
  const sql = await Deno.readTextFile(new URL("../../../supabase/migrations/202701030101_spam_chats.sql", import.meta.url));
  await db.exec(sql); await db.exec(sql);
  const one = async (q: string) => (await db.query<{ v: unknown }>(`select ${q} v`)).rows[0].v;
  const counts = async () => [await one("public.unread_dm_count()"), await one(`public.push_badge_count('${id(1)}')`)];
  const state = () => db.query(`select pinned_at is not null p, archived_at is not null a, muted_at is not null m, spam_at is not null s from my_chat_state() where partner_id = '${id(2)}'`);

  await assertRejects(() => db.query(`select spam_chat('${id(2)}')`)); // nobody signed in
  await db.exec(`set t.me = '${id(1)}'`);
  await assertRejects(() => db.query(`select spam_chat('${id(1)}')`));
  assertEquals(await counts(), [2, 2]);
  await db.exec(`select spam_chat('${id(2)}')`);
  assertEquals((await state()).rows, [{ p: false, a: false, m: true, s: true }]);
  assertEquals(await counts(), [1, 1]);
  await db.exec(`select spam_chat('${id(2)}', false)`);
  assertEquals((await state()).rows, []); // as any other chat
  assertEquals(await counts(), [2, 2]);

  assertEquals(await one(`public.push_claim_group('${id(50)}')`), 1);
  await db.exec(`select spam_group('${id(50)}')`);
  assertEquals(await one(`public.push_claim_group('${id(50)}')`), 0); // also when named
  assertEquals(await one(`(select muted_at is not null and spam_at is not null from group_chat_state)`), true);
  await db.exec(`select spam_group('${id(50)}', false)`);
  assertEquals(await one(`public.push_claim_group('${id(50)}')`), 1);
  assertEquals(await one(`(select muted_at is null and spam_at is null from group_chat_state)`), true);
  await assertRejects(() => db.query(`select spam_group('${id(51)}')`)); // not my group
});
