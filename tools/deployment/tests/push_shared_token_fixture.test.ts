// Postgres (PGlite) fixture for supabase/migrations/202612230003_push_shared_token.sql.
// Run: deno test -A tools/deployment/tests/push_shared_token_fixture.test.ts
import { PGlite } from "npm:@electric-sql/pglite@0.2.17";
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";

const MIGRATION = new URL("../../../supabase/migrations/202612230003_push_shared_token.sql", import.meta.url);

Deno.test("the first token is kept for everybody, until it is old, refused or of another key", async () => {
  const db = new PGlite();
  await db.exec("create role anon; create role authenticated; create role service_role; create schema admin_private;");
  const sql = await Deno.readTextFile(MIGRATION);
  await db.exec(sql);
  await db.exec(sql); // can be run again
  const ask = async (key: string, offer?: string, refused?: string) =>
    (await db.query<{ t: string | null }>("select public.push_provider_token($1, $2, $3) t", [key, offer ?? null, refused ?? null]))
      .rows[0].t;
  assertEquals(await ask("K1"), null);
  assertEquals(await ask("K1", "a"), "a");
  assertEquals(await ask("K1", "b"), "a"); // signed at the same time: the first one wins
  assertEquals(await ask("K1"), "a");
  assertEquals(await ask("K1", undefined, "a"), null); // Apple refused it
  assertEquals(await ask("K1", "c", "a"), "c");
  assertEquals(await ask("K2"), null); // another signing key
  assertEquals(await ask("K2", "d"), "d");
  await db.exec("update admin_private.push_provider_token set issued_at = now() - interval '51 minutes'");
  assertEquals(await ask("K2"), null);
  assertEquals(await ask("K2", "e"), "e");
  for (const role of ["anon", "authenticated"]) {
    await db.exec(`set role ${role}`);
    await assertRejects(() => ask("K2"));
    await db.exec("reset role");
  }
  await db.close();
});
