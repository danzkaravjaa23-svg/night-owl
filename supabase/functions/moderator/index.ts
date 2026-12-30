// Entry point; the logic and its rules are in handler.ts.
import { code, type Dependencies, handle, liveDependencies } from "./handler.ts";

let deps: Dependencies | undefined;
Deno.serve(async (req) => {
  try {
    deps ??= await liveDependencies();
    return await handle(req, deps);
  } catch (error) {
    console.error(JSON.stringify({ fn: "moderator", error: code(error) }));
    return new Response(null, { status: 500 });
  }
});
