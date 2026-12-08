// Entry point only: see dispatch.ts for the handler and why it is safe to call
// without a user session (gateway JWT check is off for this function).
import { type Dependencies, handle, json, liveDependencies } from "./dispatch.ts";

let deps: Dependencies | undefined;
Deno.serve(async (req) => {
  try {
    deps ??= liveDependencies();
    return await handle(req, deps);
  } catch (error) {
    // Our own fixed codes only (claim_failed, apns_not_configured): no text
    // from Apple, the database or the request ever reaches the log.
    const code = error instanceof Error && /^[a-z_]{1,40}$/.test(error.message) ? error.message : "unexpected";
    console.error(JSON.stringify({ fn: "push-dispatch", error: code }));
    return json({ error: "dispatch_failed" }, 500);
  }
});
