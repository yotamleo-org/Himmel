import { existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { toDefaultChief } from "../reply-chat";
import { replyViaOutbox } from "../poller";
import { readRoutes } from "../routes";
import { CHIEF, DIRECT, NEEDS_YOU, OLD_THREAD, OPERATOR, REPO, type Call, type Delivery, type Trace, type World } from "./world";

export type Slice = "A" | "B" | "C" | "D" | "E" | "F" | "G" | "none";
export type Outcome = { baseline?: string; target?: string; note?: string; trace?: Trace; unbuilt?: boolean };
export type Row = { id: string; title: string; slice: Slice[]; real?: boolean; run: (w: World) => Promise<Outcome> };

const source = (path: string): string => existsSync(join(REPO, path)) ? readFileSync(join(REPO, path), "utf8") : "";

export const BUILT: Record<Slice, () => boolean> = {
  A: () => /thread show [^\n]*--messages/.test(source("scripts/t3/t3-send.sh")),
  B: () => source("scripts/telegram/live-chief.ts") !== "",
  C: () => source("scripts/telegram/telegram-api.ts").includes("setMessageReaction"),
  D: () => /chief-route[^\n]*\back\b|\back\|/.test(source("scripts/hooks/stop-chief-telegram-reply.sh")),
  E: () => source("scripts/handover/chief-kit/ask-mirror.sh").includes("live-chief"),
  F: () => source("scripts/t3/chief-send.sh") !== "",
  G: () => !source("scripts/telegram/chief-route.ts").includes("t3-register <name>"),
  none: () => false,
};

const withRegistry = (w: World, defaultChief = CHIEF) => w.setup({ defaultChief, registry: { [CHIEF]: w.thread } });

const landed = (sends: Call[], thread: string, marker = ""): Call[] => {
  const got = sends.filter((s) => s.verb === "send" && s.rc === 0 && s.text.includes(marker));
  return got.every((s) => s.id === thread) ? got : [];
};
const delivered = (d: Delivery, w: World, marker: string, thread = w.thread): string | undefined =>
  landed(d.sends, thread, marker).length ? undefined : `not in the thread (bot said: ${d.lines.join(" / ").slice(0, 120) || "nothing"})`;

async function typed(w: World, chat: number, text: string, extra: Record<string, unknown> = {}) {
  const d = await w.say(chat, { text, ...extra });
  await w.answer(d);
  return d;
}

const replyTo = (messageId: number, text: string) => ({ reply_to_message: { message_id: messageId, from: { id: 1, is_bot: true }, text } });

async function chiefAsks(w: World, chat: number, name: string, text: string, kind = "chief-ask", env: Record<string, string> = {}): Promise<number | null> {
  const { sent } = await w.chiefSends(["reply", "--chief", name, "--kind", kind, String(chat), text], env);
  return sent.find((c) => c.method === "sendMessage" && c.chat === chat && String(c.body.text).includes(text))?.messageId ?? null;
}

async function media(w: World, marker: string, fields: Record<string, unknown>, wants: RegExp): Promise<Outcome> {
  withRegistry(w);
  const d = await w.say(DIRECT, fields);
  const line = landed(d.sends, w.thread, marker)[0]?.text ?? "";
  return { target: line === "" ? delivered(d, w, marker) : wants.test(line) && line.includes(String(d.messageId)) ? undefined : "delivered without its path or message id", trace: d };
}

const envelope = `this message came through T3 Code's tools, not from the user typing in this chat\n\n[telegram from=${OPERATOR} chat=${NEEDS_YOU}] e2e forgotten line`;
const user = (content: unknown) => ({ type: "user", message: { content } });
const bash = (command: string) => ({ type: "assistant", message: { content: [{ type: "tool_use", name: "Bash", input: { command } }] } });
const said = { type: "assistant", message: { content: [{ type: "text", text: "done" }] } };
const midTurn = [user("work"), bash("ls"), user([{ type: "tool_result", content: "ok" }]), { type: "attachment", attachment: { type: "queued_command", prompt: envelope } }];

async function blocks(w: World, name: string, rows: object[]): Promise<boolean> {
  const transcript = join(w.dir, `transcript-${name}.jsonl`);
  writeFileSync(transcript, rows.map((r) => JSON.stringify(r)).join("\n") + "\n");
  const { out, rc, err } = await w.run(["bash", join(REPO, "scripts", "hooks", "stop-chief-telegram-reply.sh")], {}, JSON.stringify({ transcript_path: transcript, last_assistant_message: "done" }));
  if (rc !== 0) throw new Error(`stop hook exit ${rc} on ${name}: ${err.slice(0, 120)}`);
  return out.includes('"decision":"block"');
}

export const ROWS: Row[] = [
  { id: "1.1", title: "reply group, plain text, default chief:himmel", slice: ["B"], real: true, run: async (w) => {
    w.setup();
    const d = await typed(w, NEEDS_YOU, "e2e-1.1 plain words");
    return { target: delivered(d, w, "e2e-1.1"), trace: d };
  } },
  { id: "1.2", title: "reply group, reply to a chief's message", slice: ["B"], run: async (w) => {
    w.setup({ defaultChief: "chief:himmel", registry: { [CHIEF]: OLD_THREAD }, otherLive: true });
    const own = await chiefAsks(w, NEEDS_YOU, CHIEF, "e2e question one", "chief-ask", { T3CODE_THREAD_ID: OLD_THREAD });
    const first = own === null ? null : await typed(w, NEEDS_YOU, "e2e-1.2 yes", replyTo(own, "e2e question one"));
    const mirrored = await chiefAsks(w, NEEDS_YOU, "2026-12-23-e2e-doc", "e2e question two");
    const second = mirrored === null ? null : await typed(w, NEEDS_YOU, "e2e-1.2b yes", replyTo(mirrored, "e2e question two"));
    return {
      baseline: first ? delivered(first, w, "e2e-1.2 ", OLD_THREAD) : "the chief's question never reached the chat",
      target: second ? delivered(second, w, "e2e-1.2b") : "the mirrored question never reached the chat",
      trace: first ?? undefined,
    };
  } },
  { id: "1.3", title: "reply group, /chief <name> <text>; /halt stays refused", slice: ["C"], run: async (w) => {
    withRegistry(w);
    const halt = await w.say(NEEDS_YOU, { text: "/halt e2e-1.3" });
    const d = await typed(w, NEEDS_YOU, `/chief ${CHIEF} e2e-1.3b words`);
    return { baseline: halt.sends.length || !halt.lines.some((l) => /nothing was (sent|queued)/.test(l)) ? "/halt was not refused with a line" : undefined, target: delivered(d, w, "e2e-1.3b"), trace: d };
  } },
  { id: "1.4a", title: "voice note to Direct Chief", slice: ["C"], run: async (w) => {
    writeFileSync(join(w.dir, "transcript.txt"), "e2e-1.4a spoken words");
    w.tg.file("v1", "voice/v1.oga");
    return media(w, "e2e-1.4a", { voice: { file_id: "v1" } }, /voice/);
  } },
  { id: "1.4b", title: "photo to Direct Chief", slice: ["C"], run: (w) => {
    w.tg.file("p1", "photos/p1.jpg");
    return media(w, "e2e-1.4b", { photo: [{ file_id: "p1" }], caption: "e2e-1.4b see this" }, /attachments\/\d+\.jpg/);
  } },
  { id: "1.4c", title: "file to Direct Chief", slice: ["C"], run: (w) => {
    w.tg.file("f1", "documents/f1.pdf");
    return media(w, "e2e-1.4c", { document: { file_id: "f1", file_name: "note.pdf" }, caption: "e2e-1.4c read this" }, /attachments\/\d+\.pdf/);
  } },
  { id: "1.4d", title: "forward to Direct Chief: never his words, never silence", slice: ["C"], run: async (w) => {
    withRegistry(w);
    const d = await w.say(DIRECT, { text: "e2e-1.4d someone else", forward_origin: { type: "user" } });
    return { baseline: d.sends.length ? "a forward reached the thread" : undefined, target: d.lines.length ? undefined : "dropped without a word", trace: d };
  } },
  { id: "1.5", title: "Direct Chief, plain text", slice: ["B"], real: true, run: async (w) => {
    withRegistry(w);
    const named = await typed(w, DIRECT, "e2e-1.5 registered default");
    w.setup();
    const d = await typed(w, DIRECT, "e2e-1.5b alias default");
    return { baseline: delivered(named, w, "e2e-1.5 "), target: delivered(d, w, "e2e-1.5b"), trace: landed(d.sends, w.thread, "e2e-1.5b").length ? d : named };
  } },
  { id: "1.6", title: "Direct Chief, /chief <name> <text>, speed", slice: ["A"], real: true, run: async (w) => {
    withRegistry(w);
    const d = await typed(w, DIRECT, `/chief ${CHIEF} e2e-1.6 words`);
    return { baseline: delivered(d, w, "e2e-1.6"), target: d.listCalls ? `${d.listCalls} full thread list(s) on the message path` : undefined, note: `${d.listCalls} thread list call(s)`, trace: d };
  } },
  { id: "1.7", title: "/chief <text> with no name", slice: ["B"], run: async (w) => {
    w.setup();
    const d = await typed(w, DIRECT, "/chief e2e-1.7 nameless");
    return { target: delivered(d, w, "e2e-1.7"), trace: d };
  } },
  { id: "1.8", title: "/chiefs lists the T3 chief", slice: ["B"], run: async (w) => {
    withRegistry(w);
    const d = await w.say(DIRECT, { text: "/chiefs" });
    return { baseline: d.lines.length ? undefined : "no answer", target: d.lines.some((l) => !l.startsWith("⚠️") && l.includes(CHIEF)) ? undefined : "the T3 chief is not listed", trace: d };
  } },
  { id: "1.9", title: "private chat: reply to a chief's line, and /chief", slice: [], real: true, run: async (w) => {
    withRegistry(w);
    const own = await chiefAsks(w, OPERATOR, CHIEF, "e2e private question", "chief-reply");
    const replied = own === null ? null : await typed(w, OPERATOR, "e2e-1.9 yes", replyTo(own, "e2e private question"));
    const d = await typed(w, OPERATOR, `/chief ${CHIEF} e2e-1.9b words`);
    return { baseline: (replied ? delivered(replied, w, "e2e-1.9 ") : "no question to reply to") ?? delivered(d, w, "e2e-1.9b"), note: "plain private text goes to the assistant run, not exercised", trace: d };
  } },
  { id: "1.10", title: "front desk passes a line to the chief", slice: ["B"], run: async (w) => {
    w.setup();
    const before = w.t3Calls().length;
    const picked = Date.now();
    const bridge = join(w.dir, "bridge");
    await toDefaultChief(bridge, readRoutes().defaultChief, { from: OPERATOR, chat_id: OPERATOR }, "e2e-1.10 forwarded ask", (c, t, n) => replyViaOutbox(bridge, c, t, n));
    await w.quiet();
    const send = landed(w.t3Calls().slice(before), w.thread, "e2e-1.10")[0];
    return { target: send ? undefined : "not in the thread", note: "the front-desk model run itself is not exercised", trace: { pushed: picked, picked, messageId: 0, chat: OPERATOR, thread: send?.ts } };
  } },
  { id: "1.11", title: "button Send to chief", slice: ["B"], run: async (w) => {
    w.setup();
    const at = w.tg.calls.length;
    await w.tap(OPERATOR, "chief:send");
    const prompt = w.tg.calls.slice(at).find((c) => c.method === "sendMessage" && c.chat === OPERATOR && /Message for chief/.test(String(c.body.text)));
    if (!prompt) return { target: "no prompt: the tap found no live chief" };
    const d = await typed(w, OPERATOR, "e2e-1.11 words", replyTo(prompt.messageId!, String(prompt.body.text)));
    return { target: delivered(d, w, "e2e-1.11"), trace: d };
  } },
  { id: "1.12", title: "fleet command with a T3 chief", slice: ["G"], run: async (w) => {
    withRegistry(w);
    const d = await w.say(OPERATOR, { text: "/halt" });
    return { baseline: d.lines.length ? undefined : "a fleet command was met with silence", target: landed(d.sends, w.thread, "halt").length || d.lines.some((l) => /(\/halt|command)[^.]*\b(removed|no longer)\b/i.test(l)) ? undefined : "terminal chiefs only", note: "removal waits on question 3", trace: d };
  } },
  { id: "1.13", title: "approve reply in a reply group", slice: [], run: (w) => approve(w, NEEDS_YOU, 4242, "b") },
  { id: "1.14", title: "a bare six-digit number is replaced", slice: [], run: async (w) => {
    withRegistry(w);
    const d = await typed(w, DIRECT, "e2e-1.14 the value 123456 here");
    const leaked = d.sends.some((s) => s.text.includes("123456"));
    return { baseline: delivered(d, w, "e2e-1.14") ?? (leaked ? "the number reached the thread" : d.lines.some((l) => /held/.test(l)) ? undefined : "no warning line"), trace: d };
  } },
  { id: "1.15", title: "the thread line names how to answer", slice: ["G"], run: async (w) => {
    withRegistry(w);
    const d = await typed(w, DIRECT, "e2e-1.15 words");
    const line = landed(d.sends, w.thread, "e2e-1.15")[0]?.text ?? "";
    return { baseline: line.startsWith(`[telegram from=${OPERATOR} chat=${DIRECT}`) ? undefined : "no bridge tag", target: /chief-route|\breply\b|\back\b/.test(line.replace("e2e-1.15 words", "")) ? undefined : "names no way to answer", trace: d };
  } },
  { id: "1.16", title: "confirmation speed with a slow T3 send", slice: ["A", "C"], run: async (w) => {
    w.setup({ defaultChief: CHIEF, registry: { [CHIEF]: w.thread }, sendDelayMs: 1500 });
    const calls = w.t3Calls().length;
    const at = w.tg.calls.length;
    const a = w.push(DIRECT, { text: "e2e-1.16a words" });
    const b = w.push(DIRECT, { text: "e2e-1.16b words" });
    await w.settle(b.update);
    const first = w.observe({ ...a, picked: w.tg.picked.get(a.update)! }, calls, at);
    const second = w.observe({ ...b, picked: w.tg.picked.get(b.update)! }, calls, at);
    const order = landed(first.sends, w.thread, "e2e-1.16").map((s) => /e2e-1\.16(.)/.exec(s.text)![1]).join("");
    const sendA = landed(first.sends, w.thread, "e2e-1.16a")[0];
    const late = !sendA ? "the first send never ended" : !second.marked ? "the second message got no mark" : second.marked > sendA.ts ? "the second message's mark waited for the first send" : undefined;
    return {
      baseline: order === "ab" ? undefined : `delivered out of order, doubled or lost: "${order}"`,
      target: first.listCalls ? `${first.listCalls} full thread list(s) for two messages` : late,
      note: sendA && second.marked ? `second message marked before the first send ended: ${late ? "no" : "yes"}` : undefined,
      trace: { ...first, thread: sendA?.ts },
    };
  } },
  { id: "M1", title: "mark on his message when the bot has it", slice: ["C"], real: true, run: async (w) => {
    withRegistry(w);
    const d = await typed(w, DIRECT, "e2e-M1 words");
    return { baseline: delivered(d, w, "e2e-M1"), target: d.marked && (!d.thread || d.marked <= d.thread) ? undefined : "no reaction before the T3 send", trace: d };
  } },
  { id: "M2", title: "second mark after chief-route.ts ack", slice: ["B", "C"], real: true, run: async (w) => {
    withRegistry(w);
    const d = await w.say(DIRECT, { text: "e2e-M2 words" });
    const ack = await w.chiefSends(["ack"], { T3CODE_THREAD_ID: w.thread });
    const mark = ack.sent.find((c) => c.method === "setMessageReaction" && c.chat === DIRECT && c.body.message_id === d.messageId && c.body.reaction?.length);
    const texts = ack.sent.filter((c) => c.method === "sendMessage").length;
    return { target: ack.rc !== 0 ? "ack is not a chief-route verb" : !mark ? "no second reaction" : texts ? "ack sent a text line" : undefined, trace: { ...d, answered: mark?.ts } };
  } },
  { id: "2.1", title: "a chief's answer lands on his message", slice: ["G"], real: true, run: async (w) => {
    withRegistry(w);
    const d = await w.say(DIRECT, { text: "e2e-2.1 question" });
    const byHand = await w.chiefSends(["reply", "--chief", CHIEF, "--kind", "chief-reply", String(DIRECT), "e2e-2.1 by hand"]);
    const bare = await w.chiefSends(["reply", "e2e-2.1 bare answer"], { T3CODE_THREAD_ID: w.thread });
    const landed = bare.sent.find((c) => c.chat === DIRECT && String(c.body.text).includes("bare answer"));
    return {
      baseline: byHand.sent.some((c) => c.chat === DIRECT && String(c.body.text).includes("e2e-2.1 by hand")) ? undefined : `reply by hand did not arrive: ${byHand.err.slice(0, 120)}`,
      target: bare.rc !== 0 ? "reply needs a chat id and name" : landed?.body.reply_parameters?.message_id === d.messageId ? undefined : "not attached to his message",
      trace: { ...d, answered: (landed ?? byHand.sent[0])?.ts },
    };
  } },
  { id: "2.2", title: "a forgotten answer is caught (idle and mid-turn)", slice: ["D"], run: async (w) => {
    const quoted = await blocks(w, "quoted", [user("work"), bash("cat log"), user([{ type: "tool_result", content: envelope }]), said]);
    const idle = await blocks(w, "idle", [user(envelope), said]);
    const mid = await blocks(w, "mid", [...midTurn, said]);
    const replied = await blocks(w, "replied", [user(envelope), bash(`bun scripts/telegram/chief-route.ts reply ${NEEDS_YOU} ok`), said]);
    const acked = await blocks(w, "acked", [user(envelope), bash("bun scripts/telegram/chief-route.ts ack"), said]);
    return { baseline: quoted ? "a quoted tag blocked a worker" : undefined, target: !idle || !mid ? `not blocked: ${[!idle && "idle", !mid && "mid-turn"].filter(Boolean).join(", ")}` : replied || acked ? "blocked after reply or ack" : undefined };
  } },
  { id: "2.3", title: "a T3 chief's Needs you reaches him once", slice: ["E"], run: async (w) => {
    w.setup();
    const at = w.tg.calls.length;
    const payload = JSON.stringify({ session_id: "e2e", transcript_path: "", last_assistant_message: "Needs you: e2e-2.3 pick one of two" });
    const mirror = async (thread: string) => {
      const { rc, err } = await w.run(["bash", join(REPO, "scripts", "handover", "chief-kit", "ask-mirror.sh")], { T3CODE_THREAD_ID: thread }, payload);
      if (rc !== 0) throw new Error(`ask mirror exit ${rc}: ${err.slice(0, 120)}`);
    };
    await mirror(OLD_THREAD);
    await w.quiet();
    const worker = w.tg.calls.length - at;
    await mirror(w.thread);
    await mirror(w.thread);
    await w.quiet();
    const posted = w.tg.calls.slice(at).filter((c) => String(c.body.text).includes("e2e-2.3"));
    return { baseline: worker ? "a worker thread posted an ask" : undefined, target: posted.length !== 1 ? `posted ${posted.length} time(s)` : posted[0].chat === NEEDS_YOU ? undefined : "posted to another chat" };
  } },
  { id: "2.4", title: "his reply finds the thread after the name changes", slice: ["B"], run: async (w) => {
    w.setup({ defaultChief: CHIEF, registry: { [CHIEF]: OLD_THREAD }, otherLive: true });
    const own = await chiefAsks(w, NEEDS_YOU, CHIEF, "e2e-2.4 which one", "chief-ask", { T3CODE_THREAD_ID: OLD_THREAD });
    if (own === null) return { baseline: "the chief's question never reached the chat" };
    const first = await typed(w, NEEDS_YOU, "e2e-2.4a the left", replyTo(own, "e2e-2.4 which one"));
    w.setup({ otherLive: true });
    const later = await typed(w, NEEDS_YOU, "e2e-2.4b the right", replyTo(own, "e2e-2.4 which one"));
    return { baseline: delivered(first, w, "e2e-2.4a", OLD_THREAD), target: delivered(later, w, "e2e-2.4b", OLD_THREAD), trace: first };
  } },
  { id: "2.5", title: "approve reply in the private chat", slice: [], run: (w) => approve(w, OPERATOR, 4243, "c") },
  { id: "2.6", title: "a finished PR notice reaches Telegram", slice: [], run: async (w) => {
    withRegistry(w);
    const { sent, err } = await w.chiefSends(["reply", "--chief", CHIEF, "--kind", "chief-status", "operator", "e2e-2.6 the change is merged"]);
    return { baseline: sent.some((c) => c.chat === NEEDS_YOU && String(c.body.text).includes("e2e-2.6")) ? undefined : `not delivered: ${err.slice(0, 120)}`, note: "how often a chief sends one is not testable" };
  } },
  { id: "2.7", title: "a blocked T3 worker raises a notice", slice: ["none"], run: async () => ({ target: "no T3 worker notice path to drive yet", note: "no slice planned" }) },
  { id: "2.8", title: "a merge-blocked alert goes to the T3 chief", slice: ["F"], run: async (w) => {
    withRegistry(w);
    rmSync(join(w.dir, "curl.log"), { force: true });
    const calls = w.t3Calls().length;
    const at = w.tg.calls.length;
    await w.run(["bash", "-c", `. "$1"; merge_block_alert e2e/repo 1 ${"a".repeat(40)} "e2e-2.8 rule"`, "e2e", join(REPO, "scripts", "lib", "merge-block-alert.sh")]);
    await w.quiet();
    const toThread = landed(w.t3Calls().slice(calls), w.thread, "e2e-2.8").length > 0;
    const paged = w.tg.calls.length > at || existsSync(join(w.dir, "curl.log"));
    return { target: toThread && !paged ? undefined : toThread ? "sent to the thread and also paged" : "the T3 chief is not found" };
  } },
  { id: "2.9", title: "a failure notice reaches the live chief, not the first registration", slice: ["F"], run: async (w) => {
    w.setup({ registry: { "chief-neon": OLD_THREAD, [CHIEF]: w.thread } });
    const calls = w.t3Calls().length;
    await w.run(["bash", join(REPO, "scripts", "eval", "worker-digest", "failure-route-notify.sh"), "chief", "e2e-2.9 failure"], { FAILURE_ROUTE_T3_SEND: join(REPO, "scripts", "t3", "t3-send.sh") });
    const sends = w.t3Calls().slice(calls).filter((c) => c.verb === "send" && c.rc === 0);
    const stale = sends.some((c) => c.id !== w.thread);
    return { target: !stale && landed(sends, w.thread, "e2e-2.9").length ? undefined : stale ? "sent to a stale registration" : "nothing sent" };
  } },
  { id: "2.10", title: "no extra \"-> chief\" line on success", slice: ["G"], run: async (w) => {
    withRegistry(w);
    const d = await w.say(DIRECT, { text: "e2e-2.10 words" });
    return { baseline: delivered(d, w, "e2e-2.10"), target: d.lines.some((l) => l.startsWith("→ ")) ? "success still draws a line" : undefined, trace: d };
  } },
];

async function approve(w: World, chat: number, pr: number, digit: string): Promise<Outcome> {
  w.setup();
  const sha = digit.repeat(40);
  writeFileSync(join(w.dir, "gh.json"), JSON.stringify({ state: "OPEN", headRefOid: sha }));
  const d = await w.say(chat, { text: `approve ${pr} ${sha.slice(0, 7)}`, ...replyTo(9000 + pr, `outside-approve-request ${pr} ${sha}`) });
  const stored = join(process.env.HOME!, ".himmel", "outside-pr-approvals.jsonl");
  const row = existsSync(stored) && readFileSync(stored, "utf8").includes(sha);
  return { baseline: row && !d.sends.length ? undefined : `not stored (bot said: ${d.lines.join(" / ").slice(0, 120)})`, note: "go codes and sudo cards are not exercised", trace: d };
}
