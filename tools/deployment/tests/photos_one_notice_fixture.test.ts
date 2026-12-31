// Run: deno test -A tools/deployment/tests/photos_one_notice_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals } from "jsr:@std/assert@1.0.13";

const id = (n: number) => `00000000-0000-0000-0000-${String(n).padStart(12, "0")}`;
Deno.test("photos sent together ring once, words and the next minute ring again", async () => {
  const db = new PGlite();
  // push_claim marks what it tells of, as the real one does.
  await db.exec(`create role anon; create role authenticated; create schema admin_private;
    create table public.messages(id uuid primary key, sender_id uuid, receiver_id uuid, body text, media_path text,
      is_read boolean default false, created_at timestamptz default now(), push_sent_at timestamptz);
    create table public.group_messages(id uuid primary key, group_id uuid, sender_id uuid, body text, media_path text, created_at timestamptz default now());
    create table admin_private.group_push(message_id uuid primary key, created_at timestamptz default now());
    create function public.push_claim_test(uuid) returns jsonb language sql as $f$ select '{}'::jsonb $f$;
    create function public.push_claim(p_kind text, p_id uuid) returns jsonb language plpgsql as $f$
begin
  if p_kind = 'test' then return public.push_claim_test(p_id); end if;
  update public.messages set push_sent_at = now() where id = p_id;
  if p_kind = 'group_message' then insert into admin_private.group_push values (p_id); end if;
  return '{}'::jsonb;
end $f$;`);
  const sql = await Deno.readTextFile(new URL("../../../supabase/migrations/202612310101_photos_one_notice.sql", import.meta.url));
  await db.exec(sql); await db.exec(sql);
  const rings = async (kind: string, n: number) =>
    (await db.query<{ told: boolean }>("select public.push_claim($1, $2) is not null told", [kind, id(n)])).rows[0].told;
  const photo = "📷 Зураг";

  const dm = (n: number, body: string, path: string | null = "a/1.jpg", from = 1) =>
    db.query("insert into messages(id, sender_id, receiver_id, body, media_path) values ($1,$2,$3,$4,$5)", [id(n), id(from), id(9), body, path]);
  await dm(10, photo); assertEquals(await rings("message", 10), true);
  await dm(11, photo); assertEquals(await rings("message", 11), false);
  await dm(12, "🎬 Бичлэг", "a/2.mp4"); assertEquals(await rings("message", 12), false);
  await dm(13, "хараарай"); assertEquals(await rings("message", 13), true);
  await dm(14, "сайн уу", null); assertEquals(await rings("message", 14), true);
  await dm(15, photo, "b/1.jpg", 2); assertEquals(await rings("message", 15), true); // somebody else
  await db.exec("update messages set is_read = true");
  await dm(16, photo); assertEquals(await rings("message", 16), true); // the others were seen
  await db.exec("update messages set push_sent_at = push_sent_at - interval '2 minutes'");
  await dm(17, photo); assertEquals(await rings("message", 17), true);

  const group = (n: number, body: string, g = 5) =>
    db.query("insert into group_messages(id, group_id, sender_id, body, media_path) values ($1,$2,$3,$4,'a/1.jpg')", [id(n), id(g), id(1), body]);
  await group(20, photo); assertEquals(await rings("group_message", 20), true);
  await group(21, photo); assertEquals(await rings("group_message", 21), false);
  await group(22, "хараарай"); assertEquals(await rings("group_message", 22), true);
  await group(23, photo, 6); assertEquals(await rings("group_message", 23), true);
  assertEquals(await rings("test", 1), true);
});
