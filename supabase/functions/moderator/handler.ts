// The AI sorts, a person decides (202612300101_ai_moderator.sql). Two callers:
//   * the database, without a session: a call names nothing, and only what the
//     database itself has noted is looked at;
//   * Telegram, with a secret made from the bot's token: the buttons under a
//     message in the one group that is bound.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.118.0";

export type Judged = { flagged: boolean; scores: Record<string, number> };
export type Check = {
  id: string; kind: string; tries: number; reported: boolean; reasons: string[]; people: number;
  child: boolean; ask: boolean; show: boolean; author: string | null; text: string;
  files: { bucket: string; name: string }[];
};
type Answer = { state: "done" | "decided" | "changed" | "gone" | "admin"; decision?: string; by?: string };
// deno-lint-ignore no-explicit-any
type Json = Record<string, any>;

export interface Dependencies {
  secret: string;
  wanted(): Promise<Check[]>;
  /** An address of the file for ten minutes; null when there is no such file. */
  link(bucket: string, name: string): Promise<string | null>;
  /** null: there is no key for the AI. */
  judge(input: Json[]): Promise<Judged | null>;
  found(id: string, judged: Judged | null, label: string | null): Promise<{ tell: boolean; held: boolean }>;
  told(id: string, message: number): Promise<void>;
  decide(id: string, message: number, decision: string, by: string): Promise<Answer>;
  chat(): Promise<number | null>;
  seenChat(chat: number, title: string, was?: number): Promise<void>;
  telegram(method: string, body: Json): Promise<Json>;
  webhook: string;
}

const KINDS: Record<string, string> = {
  post: "Пост", story: "Story", comment: "Сэтгэгдэл", review: "Газрын сэтгэгдэл", note: "Note", collection: "Цуглуулга",
  user: "Профайл", message: "Хувийн мессеж", group_message: "Бүлгийн мессеж", event: "Эвент", venue: "Газар",
};
const REMOVABLE = ["post", "story", "comment", "review", "note", "collection"];
const REASONS: Record<string, string> = {
  spam: "спам", harassment: "дарамт, доромжлол", nudity: "нүцгэн, садар", violence: "хүчирхийлэл", hate: "үзэн ядалт",
  self_harm: "өөртөө хор хүргэх", exploitation: "мөлжлөг", restricted_goods: "хориотой бараа", child_safety: "хүүхдийн аюулгүй байдал",
  false_info: "худал мэдээлэл", ip: "оюуны өмч", impersonation: "бусдын дүрээр", underage: "насанд хүрээгүй", other: "бусад",
};
const SEEN: Record<string, string> = {
  "sexual": "садар самуун", "sexual/minors": "хүүхэдтэй холбоотой садар", "harassment": "дарамт, доромжлол",
  "harassment/threatening": "заналхийлэл", "hate": "үзэн ядалт", "hate/threatening": "үзэн ядалт, заналхийлэл",
  "illicit": "хууль бус үйлдэл", "illicit/violent": "зэвсэг, хүчирхийллийн заавар", "self-harm": "өөртөө хор хүргэх",
  "self-harm/intent": "өөртөө хор хүргэх", "self-harm/instructions": "өөртөө хор хүргэх", "violence": "хүчирхийлэл",
  "violence/graphic": "хүнд хүчирхийлэл",
};
const DECIDED: Record<string, string> = { keep: "✅ Үлдээсэн", remove: "🗑 Хассан", ban: "⛔️ Бүртгэлийг хаасан" };

const plain = (text: string) => text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
const button = (text: string, data: string) => ({ text, callback_data: data });
const buttons = (kind: string, id: string) => ({
  inline_keyboard: REMOVABLE.includes(kind)
    ? [[button("🗑 Хасах", `remove:${id}`), button("✅ Үлдээх", `keep:${id}`)], [button("⛔️ Бүртгэлийг хаах", `sure:${id}`)]]
    : [[button("✅ Зөрчилгүй", `keep:${id}`), button("⛔️ Бүртгэлийг хаах", `sure:${id}`)]],
});

/** What the AI is surest of: "садар самуун 93%". */
export function strongest(judged: Judged | null): string | null {
  const top = Object.entries(judged?.scores ?? {}).sort((a, b) => b[1] - a[1])[0];
  return top ? `${SEEN[top[0]] ?? top[0]} ${Math.round(top[1] * 100)}%` : null;
}

/** The words first with one picture, then each picture alone: one picture a request. */
async function look(check: Check, deps: Dependencies): Promise<{ judged: Judged | null; picture: string | null }> {
  if (!check.ask) return { judged: null, picture: null };
  const links = (await Promise.all(check.files.map((f) => deps.link(f.bucket, f.name)))).filter((l) => l !== null);
  const words = check.text.trim() ? [{ type: "text", text: check.text }] : [];
  const image = (url: string) => ({ type: "image_url", image_url: { url } });
  const inputs = links.length ? links.map((l, i) => i ? [image(l)] : [...words, image(l)]) : words.length ? [words] : [];
  const each = await Promise.all(inputs.map((input) => deps.judge(input)));
  let judged: Judged | null = null, picture = links[0] ?? null, most = -1;
  each.forEach((one, i) => {
    if (!one) return;
    judged ??= { flagged: false, scores: {} };
    judged.flagged ||= one.flagged;
    for (const [name, score] of Object.entries(one.scores)) judged.scores[name] = Math.max(judged.scores[name] ?? 0, score);
    const top = Math.max(...Object.values(one.scores));
    if (links[i] && top > most) [most, picture] = [top, links[i]];
  });
  return { judged, picture };
}

export function message(check: Check, judged: Judged | null, held: boolean): string {
  const lines = [`${check.child ? "🚨" : check.reported ? "🚩" : "🤖"} <b>${KINDS[check.kind] ?? check.kind}</b>` +
    (check.show && check.author ? ` · @${plain(check.author)}` : "")];
  if (check.reported) {
    lines.push(`Гомдол: ${check.reasons.map((r) => REASONS[r] ?? plain(r)).join("; ")}` + (check.people > 1 ? ` (${check.people} хүн)` : ""));
  }
  const top = strongest(judged);
  if (top) lines.push(`AI: ${top}`);
  if (held) lines.push("⏸ Таныг шийдтэл бусдаас нуусан");
  if (check.show && check.text.trim()) lines.push("", `«${plain([...check.text.trim()].slice(0, 300).join(""))}»`);
  if (!check.show) lines.push("", "Агуулгыг нь энд харуулахгүй: аппын Админ самбар › Мэдээллүүд хэсгээс үзнэ үү.");
  return lines.join("\n");
}

async function tell(check: Check, text: string, picture: string | null, chat: number, deps: Dependencies): Promise<number> {
  const rest = { chat_id: chat, parse_mode: "HTML", reply_markup: buttons(check.kind, check.id) };
  if (check.show && picture) {
    const sent = await deps.telegram("sendPhoto", { ...rest, photo: picture, caption: text, has_spoiler: true });
    if (sent.ok) return sent.result.message_id;
  }
  const sent = await deps.telegram("sendMessage", { ...rest, text });
  if (!sent.ok) throw new Error("telegram_failed");
  return sent.result.message_id;
}

async function work(deps: Dependencies): Promise<void> {
  const checks = await deps.wanted();
  if (!checks.length) return;
  const chat = await deps.chat();
  for (const check of checks) {
    try {
      const seen = await look(check, deps).catch((error) => {
        // A report is told on the third try even if the AI is not there.
        if (!check.reported || check.tries < 3) throw error;
        return { judged: null, picture: null };
      });
      const top = strongest(seen.judged);
      const { tell: worth, held } = await deps.found(check.id, seen.judged, top && `AI: ${top} — бусдаас түр нуусан`);
      if (!worth) continue;
      if (chat === null) throw new Error("no_group");
      await deps.told(check.id, await tell(check, message(check, seen.judged, held), seen.picture, chat, deps));
    } catch (error) {
      console.error(JSON.stringify({ fn: "moderator", error: code(error) })); // it is tried again
    }
  }
}

async function pressed(query: Json, deps: Dependencies): Promise<void> {
  const answer = (text = "") => deps.telegram("answerCallbackQuery", { callback_query_id: query.id, text });
  const at = { chat_id: query.message?.chat?.id, message_id: query.message?.message_id };
  const [act, id] = String(query.data ?? "").split(":");
  if (!at.chat_id || at.chat_id !== await deps.chat() || !/^[0-9a-f-]{36}$/.test(id ?? "")) return void await answer();
  const text: string = query.message.text ?? query.message.caption ?? "";
  const heading = text.split("\n")[0].split(" · ")[0];
  const kind = Object.keys(KINDS).find((k) => heading.endsWith(KINDS[k])) ?? "user";

  if (act === "sure" || act === "back") {
    const markup = act === "back" ? buttons(kind, id)
      : { inline_keyboard: [[button("Тийм, бүртгэлийг хаа", `ban:${id}`), button("Болих", `back:${id}`)]] };
    await deps.telegram("editMessageReplyMarkup", { ...at, reply_markup: markup });
    return void await answer();
  }
  if (!["keep", "remove", "ban"].includes(act)) return void await answer();
  const by = String(query.from?.first_name ?? "?");
  const done = await deps.decide(id, at.message_id, act, by);
  if (done.state === "changed") return void await answer("Энэ зүйл өөрчлөгдсөн. Шинэ мессежээс нь шийднэ үү.");
  if (done.state === "admin") return void await answer("Админы бүртгэлийг хааж болохгүй.");
  const end = done.state === "gone" ? "Зохиогч нь аль хэдийн устгасан" : `${DECIDED[done.decision ?? act]} · ${done.by ?? by}`;
  // Once decided, neither the words nor the picture stay in the group.
  if (query.message.photo && (await deps.telegram("deleteMessage", at)).ok) {
    await deps.telegram("sendMessage", { chat_id: at.chat_id, text: `${heading}\n${end}` });
  } else {
    await deps.telegram(query.message.photo ? "editMessageCaption" : "editMessageText",
      { ...at, [query.message.photo ? "caption" : "text"]: `${heading}\n${end}` });
  }
  await answer(done.state === "decided" ? "Өмнө нь шийдсэн байна" : "");
}

async function heard(update: Json, deps: Dependencies): Promise<void> {
  if (update.callback_query) return await pressed(update.callback_query, deps);
  const said = update.message ?? update.my_chat_member;
  if (!said?.chat || !["group", "supergroup"].includes(said.chat.type)) return;
  const title = String(said.chat.title ?? "");
  if (said.migrate_to_chat_id) return await deps.seenChat(said.migrate_to_chat_id, title, said.chat.id);
  if (await deps.chat() !== null) return;
  await deps.seenChat(said.chat.id, title);
  if (update.my_chat_member?.new_chat_member?.status !== "left") {
    await deps.telegram("sendMessage", { chat_id: said.chat.id, text: "🦉 Night Owl-ийн модератор бэлэн. Энэ группыг холбохыг хүлээж байна." });
  }
}

export async function handle(req: Request, deps: Dependencies): Promise<Response> {
  if (req.method !== "POST") return new Response(null, { status: 405 });
  const secret = req.headers.get("x-telegram-bot-api-secret-token");
  if (secret !== null) {
    if (!same(secret, deps.secret)) return new Response(null, { status: 403 });
    await heard(await req.json(), deps);
    return new Response(null, { status: 200 });
  }
  const asked = await req.json().catch(() => ({}));
  if (asked?.setup === true) {
    // Always the same address and secret: whoever calls it changes nothing.
    const set = await deps.telegram("setWebhook",
      { url: deps.webhook, secret_token: deps.secret, allowed_updates: ["message", "my_chat_member", "callback_query"] });
    return Response.json({ telegram: set.ok === true, ai: await deps.judge([{ type: "text", text: "hello" }]).then((j) => j !== null, () => false) });
  }
  await work(deps);
  return new Response(null, { status: 204 });
}

/** Compares without telling, by its time, how much was right. */
function same(a: string, b: string): boolean {
  let other = a.length ^ b.length;
  for (let i = 0; i < b.length; i++) other |= (a.charCodeAt(i) || 0) ^ b.charCodeAt(i);
  return other === 0;
}

/** Our own fixed codes only: no text of a service, of a person or a token. */
export const code = (error: unknown) =>
  error instanceof Error && /^[a-z_]{1,40}$/.test(error.message) ? error.message : "unexpected";

export async function liveDependencies(): Promise<Dependencies> {
  const url = Deno.env.get("SUPABASE_URL") ?? "", bot = Deno.env.get("MODERATOR_BOT_TOKEN") ?? "", ai = Deno.env.get("OPENAI_API_KEY");
  if (!bot) throw new Error("no_bot");
  const db = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", { auth: { persistSession: false, autoRefreshToken: false } });
  const ask = async (name: string, values: Json = {}) => {
    const { data, error } = await db.rpc(name, values);
    if (error) throw new Error(`${name}_failed`);
    return data;
  };
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(bot), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode("night-owl-moderator")));
  return {
    secret: [...mac].map((b) => b.toString(16).padStart(2, "0")).join(""),
    webhook: `${url}/functions/v1/moderator`,
    wanted: () => ask("moderator_wanted"),
    async link(bucket, name) {
      const { data } = await db.storage.from(bucket).createSignedUrl(name, 600);
      return data?.signedUrl ?? null;
    },
    async judge(input) {
      if (!ai) return null;
      const res = await fetch("https://api.openai.com/v1/moderations", {
        method: "POST", signal: AbortSignal.timeout(20000),
        headers: { "Content-Type": "application/json", Authorization: `Bearer ${ai}` },
        body: JSON.stringify({ model: "omni-moderation-latest", input }),
      }).catch(() => null);
      const one = res?.ok ? (await res.json()).results?.[0] : null;
      if (!one) throw new Error("ai_failed");
      return { flagged: one.flagged === true, scores: one.category_scores ?? {} };
    },
    found: (id, judged, label) =>
      ask("moderator_found", { p_id: id, p_flagged: judged?.flagged ?? null, p_scores: judged?.scores ?? null, p_label: label }),
    told: (id, message) => ask("moderator_told", { p_id: id, p_message: message }),
    decide: (id, message, decision, by) => ask("moderator_decide", { p_id: id, p_message: message, p_decision: decision, p_by: by }),
    chat: () => ask("moderator_chat"),
    seenChat: (chat, title, was) => ask("moderator_seen_chat", { p_chat: chat, p_title: title, p_was: was ?? null }),
    async telegram(method, body) {
      const res = await fetch(`https://api.telegram.org/bot${bot}/${method}`, {
        method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body), signal: AbortSignal.timeout(20000),
      }).catch(() => null); // its text could hold the token
      return await res?.json().catch(() => null) ?? { ok: false };
    },
  };
}
