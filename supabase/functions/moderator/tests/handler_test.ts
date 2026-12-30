// Run: deno test -A supabase/functions/moderator/tests
import { assert, assertEquals } from "jsr:@std/assert@1.0.13";
import { type Check, type Dependencies, handle } from "../handler.ts";

const ID = "00000000-0000-4000-8000-000000000001";
const CHAT = -100;
const check = (more: Partial<Check> = {}): Check => ({
  id: ID, kind: "post", tries: 1, reported: false, reasons: [], people: 0, child: false, ask: true, show: true,
  author: "bat", text: "a <b> & c", files: [], ...more });

function world(more: Partial<Dependencies> = {}, checks: Check[] = [check()]) {
  // deno-lint-ignore no-explicit-any
  const sent: [string, any][] = [], judged: unknown[] = [], noted: unknown[] = [];
  const deps: Dependencies = {
    secret: "s3cret", webhook: "https://ref.supabase.co/functions/v1/moderator",
    wanted: () => Promise.resolve(checks),
    link: (_, name) => Promise.resolve(name.includes("gone") ? null : `https://sign/${name}`),
    judge: (input) => { judged.push(input); return Promise.resolve({ flagged: true, scores: { sexual: 0.93, hate: 0.1 } }); },
    found: (id, seen, label) => { noted.push([id, seen, label]); return Promise.resolve({ tell: true, held: true }); },
    told: (id, message) => { noted.push(["told", id, message]); return Promise.resolve(); },
    decide: (id, message, decision, by) => { noted.push([id, message, decision, by]); return Promise.resolve({ state: "done", decision, by }); },
    chat: () => Promise.resolve(CHAT),
    seenChat: (...chat) => { noted.push(chat); return Promise.resolve(); },
    telegram: (method, body) => { sent.push([method, body]); return Promise.resolve({ ok: true, result: { message_id: 7 } }); },
    ...more };
  const call = (body: unknown, secret?: string) => handle(new Request("https://x.test", { method: "POST", body: JSON.stringify(body),
    headers: secret === undefined ? {} : { "x-telegram-bot-api-secret-token": secret } }), deps);
  const press = (data: string, message: Record<string, unknown> = { text: "🚩 Пост · @bat\nГомдол: спам" }, chat = CHAT) =>
    call({ callback_query: { id: "q", data, from: { first_name: "Bold" }, message: { message_id: 7, chat: { id: chat }, ...message } } }, "s3cret");
  return { sent, judged, noted, call, press };
}

Deno.test("words and pictures are scored one picture at a time, the worst one is shown", async () => {
  const w = world({ judge: (input) => Promise.resolve({ flagged: false, scores: { violence: JSON.stringify(input).includes("2.jpg") ? 0.8 : 0.1 } }) },
    [check({ files: ["1.jpg", "gone.jpg", "2.jpg"].map((name) => ({ bucket: "posts", name })) })]);
  assertEquals((await w.call({})).status, 204);
  const [method, body] = w.sent[0];
  assertEquals([method, body.photo, body.has_spoiler, body.chat_id], ["sendPhoto", "https://sign/2.jpg", true, CHAT]);
  assert(body.caption.includes("🤖 <b>Пост</b> · @bat") && body.caption.includes("AI: хүчирхийлэл 80%") && body.caption.includes("⏸"));
  assert(body.caption.includes("«a &lt;b&gt; &amp; c»"));
  assertEquals(w.noted, [[ID, { flagged: false, scores: { violence: 0.8 } }, "AI: хүчирхийлэл 80% — бусдаас түр нуусан"], ["told", ID, 7]]);
  assertEquals(body.reply_markup.inline_keyboard.flat().map((b: { callback_data: string }) => b.callback_data), [`remove:${ID}`, `keep:${ID}`, `sure:${ID}`]);
});

Deno.test("what may not leave does not: a child, a chat, somebody who has not agreed", async () => {
  const w = world({}, [check({ kind: "message", reported: true, reasons: ["child_safety"], people: 1, child: true, ask: false, show: false, text: "SECRET", files: [{ bucket: "posts", name: "1.jpg" }] }),
    check({ kind: "message", reported: true, reasons: ["harassment"], people: 2, show: false, text: "SECRET" })]);
  await w.call({});
  assertEquals(w.judged, [[{ type: "text", text: "SECRET" }]]); // only the second one, with its agreement
  assertEquals(w.sent.map(([m]) => m), ["sendMessage", "sendMessage"]);
  assert(!JSON.stringify(w.sent).includes("SECRET") && !JSON.stringify(w.sent).includes("@bat"));
  assert(w.sent[0][1].text.startsWith("🚨") && w.sent[1][1].text.includes("(2 хүн)"));
});

Deno.test("without the AI a post waits, and a report is told on its third try", async () => {
  const judge = () => Promise.reject(new Error("ai_failed"));
  let w = world({ judge }, [check({ tries: 4 }), check({ reported: true, tries: 2 })]);
  await w.call({});
  assertEquals([w.sent, w.noted], [[], []]);
  w = world({ judge }, [check({ reported: true, tries: 3 })]);
  await w.call({});
  assertEquals([w.sent.length, w.noted[0]], [1, [ID, null, null]]);
  // No key at all: reports are told at once, without a score.
  w = world({ judge: () => Promise.resolve(null) }, [check({ reported: true })]);
  await w.call({});
  assert(!w.sent[0][1].text.includes("AI:"));
  // Telegram did not take it: not noted as told, so it comes again.
  w = world({ telegram: () => Promise.resolve({ ok: false }) });
  await w.call({});
  assertEquals(w.noted.length, 1);
});

Deno.test("a button works in the bound group only; closing an account asks twice", async () => {
  const w = world();
  assertEquals((await w.call({ callback_query: {} }, "wrong!")).status, 403);
  await w.press(`remove:${ID}`, undefined, -999);
  await w.press("remove:nonsense");
  assertEquals([w.noted, w.sent.map(([m]) => m)], [[], ["answerCallbackQuery", "answerCallbackQuery"]]);
  w.sent.length = 0;
  await w.press(`sure:${ID}`);
  assertEquals(w.noted, []);
  assertEquals(w.sent[0][1].reply_markup.inline_keyboard[0].map((b: { callback_data: string }) => b.callback_data), [`ban:${ID}`, `back:${ID}`]);
  await w.press(`back:${ID}`);
  assertEquals(w.sent[2][1].reply_markup.inline_keyboard.length, 2);
  w.sent.length = 0;
  await w.press(`ban:${ID}`);
  assertEquals(w.noted, [[ID, 7, "ban", "Bold"]]);
  assertEquals(w.sent[0], ["editMessageText", { chat_id: CHAT, message_id: 7, text: "🚩 Пост\n⛔️ Бүртгэлийг хаасан · Bold" }]);
  // A picture goes with its message once decided.
  w.sent.length = 0;
  await w.press(`keep:${ID}`, { caption: "🤖 Story · @bat", photo: [{}] });
  assertEquals(w.sent.map(([m]) => m), ["deleteMessage", "sendMessage", "answerCallbackQuery"]);
  assertEquals(w.sent[1][1].text, "🤖 Story\n✅ Үлдээсэн · Bold");
});

Deno.test("a group is only noted, never bound by itself; setting up twice changes nothing", async () => {
  const added = { my_chat_member: { chat: { id: -5, type: "group", title: "Admins" }, new_chat_member: { status: "member" } } };
  let w = world({ chat: () => Promise.resolve(null) });
  await w.call(added, "s3cret");
  assertEquals([w.noted, w.sent[0][1].chat_id], [[[-5, "Admins"]], -5]);
  w = world();
  await w.call(added, "s3cret");
  assertEquals([w.noted, w.sent], [[], []]); // one is bound: a stranger's group hears nothing
  await w.call({ message: { chat: { id: -100, type: "group", title: "Admins" }, migrate_to_chat_id: -1001 } }, "s3cret");
  assertEquals(w.noted, [[-1001, "Admins", -100]]);
  const res = await w.call({ setup: true });
  assertEquals(await res.json(), { telegram: true, ai: true });
  assertEquals(w.sent[0], ["setWebhook", { url: "https://ref.supabase.co/functions/v1/moderator", secret_token: "s3cret", allowed_updates: ["message", "my_chat_member", "callback_query"] }]);
});
