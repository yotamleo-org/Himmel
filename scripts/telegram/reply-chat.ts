import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { isAllowed, operatorChatId, type Access } from "./gate";
import { consoleReplyTarget, routeApprove, routeToConsole, staleConsoleCommand, type ConsoleReplyFn, type ConsoleRouteGate } from "./chief-route";
import { ROUTE_GROUPS, groupChat, type RouteGroup, type Routes } from "./routes";
import { classify } from "./router";
import { CODE_PLACEHOLDER, screenSudoCode, type SudoCodeScreen } from "./afk-sudo-route";

export type ReplyChatMsg = { from: number; chat_id: number; text: string; ts?: number; sender_chat?: number; reply_to_message_id?: number; reply_to_bot?: boolean; reply_to_text?: string; message_id?: number; forwarded?: boolean; caption?: boolean };

export function replyGroupOf(chat: number, access: Access | null, routes: Routes): RouteGroup | null {
  const policy = Object.prototype.hasOwnProperty.call(access?.groups ?? {}, String(chat)) ? access!.groups![String(chat)] : undefined;
  if (policy?.mode !== "reply") return null;
  return ROUTE_GROUPS.find((g) => routes.chats[g]?.state === "reply" && groupChat(routes.chats[g], access, g).chat === chat) ?? null;
}

export const isOperatorTyped = (access: Access | null, msg: ReplyChatMsg): boolean => {
  const op = operatorChatId(access);
  return op !== null && msg.from === op && isAllowed(access, msg.from) && msg.forwarded === false && msg.caption === false && msg.sender_chat === undefined;
};

const CHIEF_ALIAS = /^chief:[A-Za-z0-9_.-]+$/i;

export async function toDefaultChief(root: string, chief: string | null, msg: { from: number; chat_id: number; reply_to_message_id?: number; reply_to_text?: string }, text: string, reply: ConsoleReplyFn): Promise<void> {
  if (!chief) {
    try { await reply(msg.chat_id, "⚠️ this line names no chief and telegram.default_chief is not set in ~/.himmel/config.json — nothing was sent."); } catch {}
    return;
  }
  const route = CHIEF_ALIAS.test(chief) ? { kind: "console" as const, name: "", text: `${chief} ${text}` } : { kind: "console" as const, name: chief, text, thread: true };
  await routeToConsole(root, msg, route, reply);
}

export type ReplyChatDeps = { root: string; access: () => Access | null; routes: () => Routes; gate: ConsoleRouteGate; locked: () => boolean; log: (line: string) => void };

export async function dispatchReplyChat(d: ReplyChatDeps, msg: ReplyChatMsg, group: RouteGroup): Promise<void> {
  const access = d.access();
  if (!isOperatorTyped(access, msg)) { d.log(`[reply-chat] ${group}: a message not typed by the operator was ignored`); return; }
  if (d.locked() || group === "go-grants") return;
  const reply: ConsoleReplyFn = (chat, text, name) => d.gate.reply(chat, text, name, msg.message_id);
  const say = async (text: string) => { try { await reply(msg.chat_id, text); } catch (e) { d.log(`[reply-chat] notice not delivered: ${e}`); } };
  if (staleConsoleCommand(msg.ts)) { await say("⚠️ stale, resend — nothing was queued."); return; }
  const route = classify(msg.text);
  if (route.kind === "approve") { await routeApprove(msg, route, d.gate, { replyChat: true }); return; }
  const screen = screenSudoCode(msg.text);
  if (screen.hold) { await say("⚠️ held: a line with a code in it never goes to a chief; nothing was sent. An afk-sudo approval goes in your private chat with the bot."); return; }
  if (msg.text.trimStart().startsWith("/")) { await say("⚠️ a command does not run in a reply group; nothing was sent. Send it in your private chat with the bot."); return; }
  await toRepliedOrDefault(d, withScreenedText(msg, screen), reply);
  await sayRedacted(say, screen);
}

const withScreenedText = (msg: ReplyChatMsg, screen: Extract<SudoCodeScreen, { hold: false }>): ReplyChatMsg => screen.masked.length === 0 ? msg : { ...msg, text: screen.text };
const sayRedacted = async (say: (text: string) => Promise<void>, screen: Extract<SudoCodeScreen, { hold: false }>): Promise<void> => {
  if (screen.masked.length > 0) await say(`⚠️ held ${screen.masked.join(", ")}: it could be a code, so it was replaced with ${CODE_PLACEHOLDER}.`);
};

async function toRepliedOrDefault(d: ReplyChatDeps, msg: ReplyChatMsg, reply: ConsoleReplyFn): Promise<void> {
  const name = msg.reply_to_message_id != null ? await consoleReplyTarget(d.root, msg.chat_id, msg.reply_to_message_id) : null;
  if (name) { await routeToConsole(d.root, msg, { kind: "console", name, text: msg.text, thread: true }, reply); return; }
  await toDefaultChief(d.root, d.routes().defaultChief, msg, msg.text, reply);
}

export async function dispatchChiefInbox(d: ReplyChatDeps, msg: ReplyChatMsg): Promise<void> {
  if (!isOperatorTyped(d.access(), msg) || d.locked()) return;
  const reply: ConsoleReplyFn = (chat, text, name) => d.gate.reply(chat, text, name, msg.message_id);
  const say = async (text: string) => { try { await reply(msg.chat_id, text); } catch (e) { d.log(`[chief-inbox] notice not delivered: ${e}`); } };
  if (staleConsoleCommand(msg.ts)) { await say("⚠️ stale, resend — nothing was queued."); return; }
  const screen = screenSudoCode(msg.text);
  if (screen.hold) { await say("⚠️ held: a line with a code in it never goes to a chief; nothing was sent."); return; }
  const sent = withScreenedText(msg, screen);
  const route = classify(sent.text);
  if (route.kind === "console" || route.kind === "consoles") await routeToConsole(d.root, sent, route, reply);
  else await toRepliedOrDefault(d, sent, reply);
  await sayRedacted(say, screen);
}

export type ClipMsg = ReplyChatMsg & { update_id?: number; image_path?: string; document_path?: string; document_name?: string };
export type ClipRun = (args: string[], text: string) => Promise<{ code: number; out: string; title: string | null }>;

export async function dispatchClip(d: ReplyChatDeps, msg: ClipMsg, vault: string | null, clip: ClipRun): Promise<void> {
  const access = d.access();
  const op = operatorChatId(access);
  if (op === null || msg.from !== op || !isAllowed(access, msg.from) || msg.sender_chat !== undefined || d.locked()) return;
  const say = async (line: string) => { try { await d.gate.reply(msg.chat_id, line, undefined, msg.message_id); } catch (e) { d.log(`[clip] reply not delivered: ${e}`); } };
  const files = [msg.image_path, msg.document_path].filter((f): f is string => typeof f === "string" && f !== "");
  const raw = [msg.text, ...files.map((f) => `attachment: ${f}${f === msg.document_path && msg.document_name ? ` (${msg.document_name})` : ""}`)].filter(Boolean).join("\n");
  const screen = screenSudoCode(raw);
  if (screen.hold) { await say("⚠️ held: a line with a code in it is never saved as a clipping; nothing was filed. An afk-sudo approval goes in your private chat with the bot."); return; }
  const text = (screen.masked.length > 0 ? screen.text : raw) || "(an empty message)";
  const id = msg.message_id ?? msg.update_id;
  const args = ["--sender", String(msg.from), "--msg-id", String(id ?? Date.now()), "--ts", new Date((msg.ts ?? 0) * 1000).toISOString(), "--chat-id", String(msg.chat_id), ...(vault ? ["--vault", vault] : [])];
  const res = await clip(args, text);
  const line = res.code === 0
    ? (/skipped/.test(res.out) ? `already saved: ${res.title ?? "this message"}` : `saved: ${res.title ?? "this message"}`)
    : `⚠️ not saved: ${res.out.split("\n").find((l) => l.trim()) ?? `telegram-clip exited ${res.code}`}`;
  await say(line);
  await sayRedacted(say, screen);
}

const CLIP_TOOLS = join(import.meta.dir, "..", "..", "marketplace", "plugins", "obsidian-triage", "tools");
const CLIP_TIMEOUT_MS = 120_000;
export const spawnClip: ClipRun = async (args, text) => {
  const dir = await mkdtemp(join(tmpdir(), "telegram-clip-"));
  const file = join(dir, "text.txt");
  try {
    await writeFile(file, text, { mode: 0o600 });
    const p = Bun.spawn([process.execPath, join(CLIP_TOOLS, "telegram-clip.mjs"), ...args, "--text-file", file], { stdin: "ignore", stdout: "pipe", stderr: "pipe" });
    const timer = setTimeout(() => p.kill(), CLIP_TIMEOUT_MS);
    const [out, err, code] = await Promise.all([new Response(p.stdout).text(), new Response(p.stderr).text(), p.exited]).finally(() => clearTimeout(timer));
    let title: string | null = null;
    try {
      const lib = await import(join(CLIP_TOOLS, "lib", "telegram-clip.mjs"));
      const { type, source } = lib.classifyMessage({ text });
      title = String(lib.deriveTitle({ text, type, source }) || "") || null;
    } catch {}
    return { code, out: out + err, title };
  } finally { await rm(dir, { recursive: true, force: true }); }
};

export async function refuseProfile(d: ReplyChatDeps, msg: ReplyChatMsg, name: string): Promise<void> {
  if (!isOperatorTyped(d.access(), msg)) return;
  try { await d.gate.reply(msg.chat_id, `⚠️ this chat names the profile "${name}", which the bridge does not ship; nothing ran. Pick general, front-desk, chief-inbox or clip in ~/.himmel/config.json.`, undefined, msg.message_id); } catch {}
}
