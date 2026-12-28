// Makes the shared addresses that public.shared_media() asked for
// (202612280102_shared_media.sql). The database calls it without a session: a
// call names nothing, and only signs what the database itself has noted.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.118.0";

const HOUR = 3600;

export interface Dependencies {
  wanted(): Promise<{ bucket: string; name: string }[]>;
  /** The address of each file from "/object/sign/" on; null when there is no such file. */
  sign(bucket: string, names: string[], seconds: number): Promise<Record<string, string | null>>;
  made(bucket: string, addresses: Record<string, string | null>, expires: Date): Promise<void>;
  now(): number;
}

export async function handle(req: Request, deps: Dependencies): Promise<Response> {
  if (req.method !== "POST") return new Response(null, { status: 405 });
  const byBucket = Map.groupBy(await deps.wanted(), (file) => file.bucket);
  const expires = new Date(deps.now() + HOUR * 1000);
  await Promise.all([...byBucket].map(async ([bucket, files]) =>
    deps.made(bucket, await deps.sign(bucket, files.map((file) => file.name), HOUR), expires)
  ));
  return new Response(null, { status: 204 });
}

export function liveDependencies(): Dependencies {
  const db = createClient(
    Deno.env.get("SUPABASE_URL") ?? "",
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
    { auth: { persistSession: false, autoRefreshToken: false } },
  );
  return {
    async wanted() {
      const { data, error } = await db.rpc("shared_media_wanted");
      if (error) throw new Error("wanted_failed");
      return data;
    },
    async sign(bucket, names, seconds) {
      const { data, error } = await db.storage.from(bucket).createSignedUrls(names, seconds);
      if (error) throw new Error("sign_failed");
      return Object.fromEntries(data.map((file, i) => {
        const url = file.signedUrl ?? "", start = url.indexOf("/object/sign/");
        return [file.path ?? names[i], start < 0 ? null : url.slice(start)];
      }));
    },
    async made(bucket, addresses, expires) {
      const { error } = await db.rpc("shared_media_made", {
        p_bucket: bucket, p_made: addresses, p_expires: expires.toISOString(),
      });
      if (error) throw new Error("made_failed");
    },
    now: Date.now,
  };
}
