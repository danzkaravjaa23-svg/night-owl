// Run: deno test -A tools/deployment/tests/people_fixes_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
const read = (path: string) => Deno.readTextFile(new URL(`../../../${path}`, import.meta.url));
const id = (n: number) => `00000000-0000-4000-8000-0000000000${(16 + n).toString(16)}`;
// Sara writes the post; Tuya's profile is private and Sara does not follow it.
const [SARA, ANNA, BOLD, TUYA, ADMIN] = [1, 2, 3, 4, 5].map(id);
const POST = id(31), PRIVATE_POST = id(32);
// The real rules of 202610160001 on its own fixture, then what later
// migrations added and these functions read.
const LATER = `
alter table public.posts add column moderation_status text not null default 'approved';
alter table public.comments add column parent_id uuid references public.comments(id) on delete cascade,
  add column moderation_status text not null default 'approved';
create table public.notifications(id uuid primary key default gen_random_uuid(), user_id uuid, actor_id uuid, actor_name text,
  type text, message text, post_id uuid, created_at timestamptz default now(), seq bigint generated always as identity);
create table public.user_mutes(user_id uuid, muted_id uuid, mute_posts boolean, mute_stories boolean);
grant select on public.user_mutes to authenticated;
create schema admin_private; create schema if not exists account_private;
-- 202612230102
create function account_private.hidden_people() returns setof uuid language sql stable security definer as $$
  select id from public.profiles where is_banned union all select blocked_id from public.blocks where blocker_id = auth.uid()
  union all select blocker_id from public.blocks where blocked_id = auth.uid() $$;
grant execute on function account_private.hidden_people() to anon, authenticated;
create table admin_private.ugc_report_holds(kind text, target_id uuid, previously_published boolean);
create function public.is_admin() returns boolean language sql stable security definer as $$ select public.social_admin() $$;
create function public.create_comment_notification() returns trigger language plpgsql as $$ begin return new; end $$;
create trigger on_comment_notify after insert or update of moderation_status on public.comments
  for each row execute function public.create_comment_notification();
insert into public.profiles(id, username, full_name, is_private, is_admin) values ('${SARA}','sara','Сараа',false,false),
  ('${ANNA}','anna','Анна',false,false), ('${BOLD}','bold.b','Болд',false,false), ('${TUYA}','tuya','Туяа',true,false), ('${ADMIN}','boss','Админ',false,true);
insert into public.posts(id, user_id, caption) values ('${POST}','${SARA}','hi'), ('${PRIVATE_POST}','${TUYA}','mine');`;

type Row = Record<string, unknown>;
async function open() {
  const db = new PGlite();
  await db.exec(await read("tools/deployment/tests/social_discovery_fixture.sql"));
  await db.exec(await read("supabase/migrations/202610160001_social_discovery.sql"));
  await db.exec(LATER);
  // Twice: a migration that stopped half way can be run again.
  for (let i = 0; i < 2; i++) await db.exec(await read("supabase/migrations/202612230103_people_fixes.sql"));
  const as = async (u: string | null, sql: string): Promise<Row[]> => {
    await db.exec(u ? "set role authenticated" : "set role anon"); await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [u ?? ""]);
    try { return (await db.query<Row>(sql)).rows; } finally { await db.exec("reset role"); await db.exec("select set_config('request.jwt.claim.sub', '', false)"); }
  };
  let n = 0;
  // Writes a comment under Sara's post and gives back its id.
  const say = async (who: string, body: string, parent: string | null = null, { post = POST, status = "approved" } = {}) => {
    const comment = id(100 + n++);
    await db.query("insert into public.comments(id, user_id, post_id, body, parent_id, moderation_status) values ($1, $2, $3, $4, $5, $6)", [comment, who, post, body, parent, status]);
    return comment;
  };
  // The notices since the last call: who was told, and what.
  const told = async () => (await db.query<Row>(`with gone as (delete from public.notifications returning *)
    select p.username || ' <- ' || n.type || ': ' || n.message as t from gone n join public.profiles p on p.id = n.user_id order by n.seq`)).rows.map((r) => r.t);
  return { db, as, say, told };
}

Deno.test("a blocked person does not find who blocked them; the other one still does", async () => {
  const { db, as } = await open();
  await db.exec(`insert into public.blocks values ('${ANNA}','${BOLD}')`);
  const finds = async (u: string | null) => (await as(u, `select username from public.profiles where id in ('${ANNA}','${BOLD}') order by 1`)).map((r) => r.username);
  assertEquals(await finds(BOLD), ["bold.b"]);
  assertEquals(await finds(ANNA), ["anna", "bold.b"]); // to undo it there
  assertEquals(await finds(ADMIN), ["anna", "bold.b"]);
  assertEquals(await finds(null), ["anna", "bold.b"]);
});

Deno.test("whoever reads the post reads its comments, also those of a private person", async () => {
  const { db, as, say } = await open();
  await say(TUYA, "from Tuya"); await say(BOLD, "from Bold"); await say(TUYA, "own", null, { post: PRIVATE_POST });
  const reads = async (u: string | null) => (await as(u, "select body from public.comments order by 1")).map((r) => r.body);
  assertEquals(await reads(SARA), ["from Bold", "from Tuya"]);
  assertEquals(await reads(null), ["from Bold", "from Tuya"]);
  assertEquals(await reads(TUYA), ["from Bold", "from Tuya", "own"]);
  await db.exec(`insert into public.blocks values ('${ANNA}','${BOLD}')`);
  assertEquals([await reads(ANNA), await reads(BOLD)], [["from Tuya"], ["from Bold", "from Tuya"]]);
  await db.exec(`update public.profiles set is_banned = true where id = '${TUYA}'`);
  assertEquals([await reads(SARA), await reads(TUYA)], [["from Bold"], ["from Bold", "from Tuya", "own"]]);
});

Deno.test("an answer tells the one answered, the author of the post and who is named", async () => {
  const { db, say, told } = await open();
  const first = await say(ANNA, "Сайхан байна");
  assertEquals(await told(), ["sara <- comment: anna таны постод сэтгэгдэл бичлээ"]);
  await say(BOLD, "@anna тийм ээ", first);
  assertEquals(await told(), ["anna <- comment: bold.b таны сэтгэгдэлд хариуллаа", "sara <- comment: bold.b таны постод сэтгэгдэл бичлээ"]);
  // The last answer of the talk: Anna under her own comment.
  await say(ANNA, "@bold.b баярлалаа.", first);
  assertEquals(await told(), ["sara <- comment: anna таны постод сэтгэгдэл бичлээ", "bold.b <- mention: anna таныг сэтгэгдэлдээ дурдлаа"]);
  // The author of the post answers; nobody hears of their own words.
  await say(SARA, "@anna @sara", first);
  assertEquals(await told(), ["anna <- comment: sara таны сэтгэгдэлд хариуллаа"]);
  // Not from somebody Anna blocked, who still sees Sara's answer under hers.
  await db.exec(`insert into public.blocks values ('${ANNA}','${BOLD}')`);
  await say(BOLD, "@sara hello", first);
  assertEquals(await told(), ["sara <- comment: bold.b таны постод сэтгэгдэл бичлээ"]);
});

Deno.test("names: who can open the post, once each, the first ten", async () => {
  const { db, say, told } = await open();
  await db.exec(`insert into public.profiles(id, username) select gen_random_uuid(), 'many' || n from generate_series(1, 12) n`);
  await say(SARA, "@Bold.b, @bold.b. mail@anna.mn @nobody (@anna)");
  assertEquals(await told(), ["bold.b <- mention: sara таныг сэтгэгдэлдээ дурдлаа", "anna <- mention: sara таныг сэтгэгдэлдээ дурдлаа"]);
  await say(SARA, Array.from({ length: 12 }, (_, i) => `@many${i + 1}`).join(" "));
  assertEquals((await told()).length, 10);
  // Under the post of a private person only their followers hear of it.
  await db.exec(`insert into public.follows values ('${ANNA}','${TUYA}')`);
  await say(TUYA, "@anna @bold.b", null, { post: PRIVATE_POST });
  assertEquals(await told(), ["anna <- mention: tuya таныг сэтгэгдэлдээ дурдлаа"]);
  await db.exec(`insert into public.blocks values ('${ANNA}','${SARA}')`);
  await say(SARA, "@anna");
  assertEquals(await told(), []);
  // A held comment tells nobody until it is let through.
  const held = await say(BOLD, "@tuya", null, { status: "pending" });
  assertEquals(await told(), []);
  await db.query("update public.comments set moderation_status = 'approved' where id = $1", [held]);
  assertEquals(await told(), ["sara <- comment: bold.b таны постод сэтгэгдэл бичлээ", "tuya <- mention: bold.b таныг сэтгэгдэлдээ дурдлаа"]);
});

Deno.test("a caption tells the people named in it once, when it can be seen", async () => {
  const { db, told } = await open();
  await db.exec(`insert into public.posts(user_id, caption) values ('${SARA}', 'With @anna')`);
  assertEquals(await told(), ["anna <- mention: sara таныг постдоо дурдлаа"]);
  await db.exec(`insert into public.posts(id, user_id, caption, moderation_status) values ('${id(41)}','${SARA}','@bold.b','pending')`);
  assertEquals(await told(), []);
  await db.exec(`update public.posts set moderation_status = 'approved' where id = '${id(41)}'`);
  await db.exec(`update public.posts set moderation_status = 'approved' where id = '${id(41)}'`);
  assertEquals(await told(), ["bold.b <- mention: sara таныг постдоо дурдлаа"]);
});

Deno.test("the feed carries the author's own name; the helpers are not for the app", async () => {
  const { as } = await open();
  const [{ f }] = await as(BOLD, `select f from public.get_discovery_feed() f where f->>'id' = '${POST}'`);
  assertEquals((f as Row).profiles, { id: SARA, username: "sara", full_name: "Сараа", avatar_url: null, is_verified: false });
  await assertRejects(() => as(BOLD, "select account_private.who_blocked_me()"), Error, "permission denied");
  await assertRejects(() => as(BOLD, `select public.notify_mentioned('${POST}','${SARA}','@anna','x','{}')`), Error, "permission denied");
});
