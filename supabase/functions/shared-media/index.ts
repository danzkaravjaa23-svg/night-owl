// Entry point; the logic and its rules are in handler.ts.
import { type Dependencies, handle, liveDependencies } from "./handler.ts";

let deps: Dependencies | undefined;
Deno.serve(async (req) => {
  try {
    deps ??= liveDependencies();
    return await handle(req, deps);
  } catch (error) {
    const code = error instanceof Error && /^[a-z_]{1,40}$/.test(error.message) ? error.message : "unexpected";
    console.error(JSON.stringify({ fn: "shared-media", error: code }));
    return new Response(null, { status: 500 });
  }
});
