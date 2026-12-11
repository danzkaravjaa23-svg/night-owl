// Entry point; the logic and its rules are in handler.ts.
import { handle, liveDependencies } from "./handler.ts";

Deno.serve((req) => handle(req, liveDependencies));
