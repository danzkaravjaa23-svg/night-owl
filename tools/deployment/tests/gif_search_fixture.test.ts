// Run: deno test -A tools/deployment/tests/gif_search_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";

const words = String.raw`regexp_replace(body_text, '^((Пост|Профайл|Газар) хуваалцлаа): \S+$', '\1')`;
Deno.test("a GIF is only named in its notice; the key has the form of one", async () => {
  const db = new PGlite();
  await db.exec(`create table public.app_release(platform text primary key); insert into public.app_release values ('ios');
    create table said(body_text text);
    create function public.push_claim(text, uuid) returns text language sql as $f$ select ${words} from said $f$;
    create function public.push_claim_group(uuid) returns text language sql as $f$ select ${words} from said $f$;`);
  const sql = await Deno.readTextFile(new URL("../../../supabase/migrations/202612300102_gif_search.sql", import.meta.url));
  await db.exec(sql); await db.exec(sql);
  for (const [body, notice] of [["GIF: https://giphy.com/gifs/abc#200x113", "GIF"], ["Пост хуваалцлаа: https://x/#/post/1", "Пост хуваалцлаа"], ["GIF үзээрэй: https://x", "GIF үзээрэй: https://x"]]) {
    await db.query("delete from said"); await db.query("insert into said values ($1)", [body]);
    assertEquals((await db.query("select public.push_claim('message', null) a, public.push_claim_group(null) b")).rows, [{ a: notice, b: notice }]);
  }
  await db.exec(`update public.app_release set giphy_key = '${"a".repeat(32)}'`);
  await assertRejects(() => db.exec("update public.app_release set giphy_key = 'https://x'"));
});
