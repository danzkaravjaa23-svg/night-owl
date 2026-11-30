// Entry point only: see dispatch.ts for the handler and why it is safe to call
// without a user session (gateway JWT check is off for this function).
import { type Dependencies, handle, json, liveDependencies } from "./dispatch.ts";

let deps: Dependencies | undefined;
Deno.serve(async (req) => {
  try {
    deps ??= liveDependencies();
    return await handle(req, deps);
  } catch {
    return json({ error: "dispatch_failed" }, 500);
  }
});
