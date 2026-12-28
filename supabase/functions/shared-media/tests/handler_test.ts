// Run: deno test -A supabase/functions/shared-media/tests
import { assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
import { type Dependencies, handle } from "../handler.ts";

const post = () => new Request("https://x.test", { method: "POST", body: "{}" });

Deno.test("each bucket is signed once, for an hour, and a missing file is noted too", async () => {
  const made: unknown[] = [];
  const deps: Dependencies = {
    wanted: () => Promise.resolve([{ bucket: "posts", name: "a/1.jpg" }, { bucket: "avatars", name: "a/me.jpg" }, { bucket: "posts", name: "a/gone.jpg" }]),
    sign: (bucket, names, seconds) => Promise.resolve(Object.fromEntries(names.map((name) =>
      [name, name.includes("gone") ? null : `/object/sign/${bucket}/${name}?token=${seconds}`]))),
    made: (bucket, addresses, expires) => { made.push([bucket, addresses, expires.getTime()]); return Promise.resolve(); },
    now: () => 1000,
  };
  assertEquals((await handle(post(), deps)).status, 204);
  assertEquals(made, [
    ["posts", { "a/1.jpg": "/object/sign/posts/a/1.jpg?token=3600", "a/gone.jpg": null }, 3_601_000],
    ["avatars", { "a/me.jpg": "/object/sign/avatars/a/me.jpg?token=3600" }, 3_601_000],
  ]);
  assertEquals((await handle(new Request("https://x.test"), deps)).status, 405);
  // A failed signing notes nothing: the files stay asked for.
  made.length = 0;
  await assertRejects(() => handle(post(), { ...deps, sign: () => Promise.reject(new Error("sign_failed")) }));
  assertEquals(made, []);
});
