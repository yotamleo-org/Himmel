// Reply chats: a group listed in access.json with "mode": "reply" whose telegram.chats entry says
// "state": "reply". The poller hands every message there to dispatchReplyChat before any other
// route, so no /go, /push, /halt, console command or bounded run fires in one. Only the operator's
// own typed message counts: never an anonymous admin, a forward, a caption or a voice transcript.
//
// A reply to a line a chief sent goes to that chief's inbox, word for word, with no model. Any
// other line goes to telegram.default_chief, never to "the newest chief". The go-grants chat is
// read by bypass-launchd.sh from the inbound journal, so nothing here forwards it.
import { isAllowed, operatorChatId, type Access } from "./gate";
import { consoleReplyTarget, routeApprove, routeToConsole, staleConsoleCommand, type ConsoleReplyFn, type ConsoleRouteGate } from "./chief-route";
import { ROUTE_GROUPS, groupChat, type RouteGroup, type Routes } from "./routes";
import { classify } from "./router";
import { holdsSudoCode } from "./afk-sudo-route";

export type ReplyChatMsg = { from: number; chat_id: number; text: string; ts?: number; sender_chat?: number; reply_to_message_id?: number; reply_to_bot?: boolean; reply_to_text?: string; message_id?: number; forwarded?: boolean; caption?: boolean };

export function replyGroupOf(chat: number, access: Access | null, routes: Routes): RouteGroup | null {
  const policy = Object.prototype.hasOwnProperty.call(access?.groups ?? {}, String(chat)) ? access!.groups![String(chat)] : undefined;
  if (policy?.mode !== "reply") return null;
  return ROUTE_GROUPS.find((g) => routes.chats[g]?.state === "reply" && groupChat(routes.chats[g], access).chat === chat) ?? null;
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
  if (holdsSudoCode(msg.text)) { await say("⚠️ held: a line with a code in it never goes to a chief; nothing was sent. An afk-sudo approval goes in your private chat with the bot."); return; }
  if (msg.text.trimStart().startsWith("/")) { await say("⚠️ a command does not run in a reply group; nothing was sent. Send it in your private chat with the bot."); return; }
  const name = msg.reply_to_message_id != null ? await consoleReplyTarget(d.root, msg.chat_id, msg.reply_to_message_id) : null;
  if (name) { await routeToConsole(d.root, msg, { kind: "console", name, text: msg.text, thread: true }, reply); return; }
  await toDefaultChief(d.root, d.routes().defaultChief, msg, msg.text, reply);
}
