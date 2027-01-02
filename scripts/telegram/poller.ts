import { readFile, writeFile, rename, mkdir, readdir, unlink, stat, realpath, readlink, mkdtemp, copyFile, rm, open, appendFile } from "node:fs/promises";
import { existsSync, readFileSync, rmSync, constants } from "node:fs";
import { basename, dirname, isAbsolute, join, sep } from "node:path";
import { pathToFileURL } from "node:url";
import { homedir, tmpdir } from "node:os";
import { currentNs, hostNsFile } from "../jira/src/release/fence-ancestry";
import { appendLine, appendOutboxLine, atomicWrite, bridgeRoot, chatSession, ensureSession, openChat, settleModes, readMeta, writeMeta, sessionDir, peekNewLines, commitCursorPos, repairCursorBeyondEof, truncateFullyConsumed, rotateConsumedLedger, type Meta, type OnCursorReset } from "./bus";
import { classify, isTicketKey, type Route } from "./router";
import { ROUTE_GROUPS, groupChat, othersMayAsk, readBotProject, type BotProject } from "./routes";
import { rememberSeen } from "./seen";
import { routeToConsole, routeApprove, staleConsoleCommand, consoleReplyTarget, consoleInboxPath, rememberSent, indexOwedReceipt, sentSince, owedSendReceipt, owedReceiptSnapshot, withOwedOutboxLock, makeChiefTap, sendWaiting, noteLockdown, kindChat, readRoutes, loadClassTable, resolveKind, spoolMonitor, type OwedReceipt, type ConsoleRouteGate, type ConsoleReplyFn } from "./chief-route";
import { dispatchReplyChat, dispatchChiefInbox, dispatchClip, refuseProfile, replyGroupOf, spawnClip, toDefaultChief, type ClipRun, type ReplyChatDeps } from "./reply-chat";
import { archiveOldContext, capNote, contextBlock, forwardPath, loadProfiles, profileFor, recordTurns, takeForwards, UNPROFILED_TURNS, type Profile, type Turn } from "./profiles";
import { dispatchAutoAction, describeEnabledOps, KNOWN_OPS, CONFIRM_OPS, BREAK_GLASS_OPS, appendAuditLine, type RunScriptFn, type AuditFields } from "./auto-action";
import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import { getUpdates, getMe, sendMessage, sendDocument, sendChatAction, answerCallbackQuery, getFile, downloadFile, redactChatId, setMessageReaction } from "./telegram-api";
import { installTimestampedLogging } from "./log-timestamp";
import { lockdownEnabled } from "./lockdown";
import { botKey, botName, firstAccessPath, firstEnvPath, readBots, warnFirstBot } from "./bots";
import { resolveSecretsAsync } from "../lib/resolve-secrets.mjs";
import { cwdForChat, GROUP_ANONYMOUS_BOT_ID, isAllowed, isGroupAllowed, isOperatorIdentity, loadAccess, operatorChatId, requireMentionForChat, vaultForChat, type Access } from "./gate";
import { runSession, buildPrompt, isLegacyBridgeChat, BASH_BIN, NO_MODEL, REPO_ROOT, type BridgeSpawn, type RunObserver, type BusPaths, type PermissionMode, type PromptContext } from "./run";
import { transcribe } from "./transcribe";
import { makeAfkSudoGate, makeAfkSudoCallback, makeAfkSudoPrompts, dispatchAfkCallbacks, operatorIdFromConfig, noticeChatFromConfig, assertSudoChatNotReplyChat, helperInstalled, spawnHelper } from "./afk-sudo-route";
import { makeConfigRestoreGate, configRestoreEnrolled, spawnConfigRestore, runConfigWatch } from "./config-restore-route";
import { checkStaleHeartbeats, censusSessionAlive, DEFAULT_STALE_MS, type AlertedState, type AlertFn } from "./chief-heartbeat-watch";
import { scanSkillCosts } from "../lanes/skill-cost.mjs";
import { bridgeKeysAsync } from "../lib/resolve-secrets.mjs";

export const lockedNow = (root: string): boolean => lockdownEnabled(root);

const redactGroupIds = (s: string): string => s.replace(/(group|chat)_(-?\d+)/g, (_m, kind, id) => `${kind}_${redactChatId(Number(id))}`);
const logRedacted = (msg: string): void => console.error(redactGroupIds(msg));

const RETRY_MS = Number(process.env.TELEGRAM_RETRY_MS ?? 15 * 60 * 1000);

export type Inbound = { from: number; chat_id: number; text: string; ts: number; update_id: number; sender_chat?: number; reply_to_message_id?: number; reply_to_bot?: boolean; reply_to_text?: string; message_id?: number; forwarded: boolean; caption: boolean; image_path?: string; document_path?: string; document_name?: string; voice_path?: string; voice?: true };
export type AllowFn = (fromId: number, chatId: number) => boolean;
export type FetchImageFn = (file_id: string, update_id: number) => Promise<string | null>;
export type FetchDocFn = (file_id: string, update_id: number, file_name: string) => Promise<string | null>;
export type NotifyDocFailFn = (chatId: number, name: string) => Promise<void>;
export type FetchVoiceFn = (file_id: string, update_id: number, chat_id: number) => Promise<string | { transcript: string; path: string } | null>;

export function makeFetchVoice(deps: {
  getFile: (file_id: string) => Promise<string | null>;
  download: (file_path: string, dest: string) => Promise<boolean>;
  transcribe: (path: string) => Promise<string | null>;
  sendFail: (chat_id: number) => Promise<void>;
  attachmentsDir: string;
}): FetchVoiceFn {
  return async (file_id, update_id, chat_id) => {
    const fail = async (): Promise<null> => {
      try { await deps.sendFail(chat_id); }
      catch (e) { console.error(`[poller] transcription-failure reply could not be delivered for update ${update_id}: ${e}`); }
      return null;
    };
    try {
      const fp = await deps.getFile(file_id);
      if (!fp) return fail();
      await mkdir(deps.attachmentsDir, { recursive: true });
      const dest = join(deps.attachmentsDir, `${update_id}${safeExt(fp, ".oga")}`);
      if (!(await deps.download(fp, dest))) return fail();
      const transcript = (await deps.transcribe(dest))?.trim() || null;
      if (transcript) return { transcript, path: dest };
      await unlink(dest).catch((e: NodeJS.ErrnoException) => {
        if (e.code !== "ENOENT") console.error(`[poller] oga cleanup failed for ${dest}: ${e.code ?? e}`);
      });
      return fail();
    } catch (e) {
      console.error(`[poller] voice pipeline threw for update ${update_id}: ${e}`);
      return fail();
    }
  };
}

export function safeExt(file_path: string, fallback = ".jpg"): string {
  const dot = file_path.lastIndexOf(".");
  const ext = dot > 0 ? file_path.slice(dot) : "";
  return /^\.[A-Za-z0-9]+$/.test(ext) ? ext : fallback;
}

export function makeAllow(access: Access): AllowFn {
  return (fromId, chatId) => (chatId > 0 && isAllowed(access, fromId)) || isGroupAllowed(access, chatId, fromId);
}

export async function loadOffset(root: string): Promise<number> {
  try { return Number(await readFile(join(root, "offset"), "utf8")) || 0; } catch { return 0; }
}
async function saveOffset(root: string, off: number): Promise<void> {
  const p = join(root, "offset"); const tmp = p + ".tmp";
  await writeFile(tmp, String(off), "utf8"); await rename(tmp, p);
}

type PendingMedia = {
  rec: Omit<Inbound, "image_path" | "document_path">;
  p: Promise<string | null>;
  pathField: "image_path" | "document_path";
  onMissing?: (rec: Omit<Inbound, "image_path" | "document_path">) => Promise<void>;
};

type MsgCtx = {
  u: any; m: any; chatId: number; fromId: number; senderChat: number | undefined;
  photo: any; voice: any; doc: any; caption: string; forwarded: boolean;
};

function acceptMessage(u: any, allow: AllowFn): MsgCtx | null {
  const m = u.message ?? u.channel_post;
  if (!m) return null;
  if (m.is_automatic_forward === true) return null;
  const chatId = m.chat?.id;
  if (chatId == null) return null;
  const photo = Array.isArray(m.photo) && m.photo.length ? m.photo[m.photo.length - 1] : null;
  const voice = m.voice ?? m.audio ?? null;
  const doc = m.document ?? null;
  const hasText = typeof m.text === "string" && m.text.trim() !== "";
  if (!hasText && !photo && !voice && !doc) return null;
  const fromId = m.from?.id ?? m.sender_chat?.id ?? 0;
  const senderChat = m.sender_chat?.id;
  if (!allow(fromId, chatId)) {
    if (chatId < 0) console.error(`[poller] gated out chat ${chatId} (add to groups in access.json to allow)`);
    return null;
  }
  const caption = typeof m.caption === "string" ? m.caption.trim() : "";
  const forwarded = !!(m.forward_origin ?? m.forward_date ?? m.forward_from ?? m.forward_from_chat ?? m.forward_sender_name);
  return { u, m, chatId, fromId, senderChat, photo, voice, doc, caption, forwarded };
}

function baseRecord(c: MsgCtx, text: string, caption: boolean, extra: object = {}): Inbound {
  const { m } = c, replyText = replyToBotText(m);
  return { from: c.fromId, chat_id: c.chatId, text, ts: m.date ?? 0, update_id: c.u.update_id, ...extra, forwarded: c.forwarded, caption, ...(c.senderChat != null ? { sender_chat: c.senderChat } : {}),
    ...(Number.isSafeInteger(m.message_id) && m.message_id > 0 ? { message_id: m.message_id } : {}),
    ...(Number.isSafeInteger(m.reply_to_message?.message_id) && m.reply_to_message.message_id > 0 ? { reply_to_message_id: m.reply_to_message.message_id } : {}),
    ...(m.reply_to_message?.from?.is_bot === true ? { reply_to_bot: true } : {}),
    ...(replyText ? { reply_to_text: replyText } : {}),
  };
}

async function voiceRecord(c: MsgCtx, fetchVoice?: FetchVoiceFn): Promise<Inbound | null> {
  if (!fetchVoice) return null;
  let heard: Awaited<ReturnType<FetchVoiceFn>> = null;
  try { heard = await fetchVoice(c.voice.file_id, c.u.update_id, c.chatId); }
  catch (e) { console.error(`[poller] voice transcription failed for update ${c.u.update_id}: ${e}`); }
  const transcript = typeof heard === "string" ? heard : heard?.transcript;
  let text: string;
  if (!transcript) {
    if (!c.caption) return null;
    text = c.caption + "\n[voice transcript unavailable]";
  } else {
    text = (c.caption ? c.caption + "\n" : "") + "[voice transcript] " + transcript;
  }
  return baseRecord(c, text, true, { voice: true, ...(typeof heard === "object" && heard ? { voice_path: heard.path } : {}) });
}

function documentMedia(c: MsgCtx, fetchDoc: FetchDocFn, notifyDocFail?: NotifyDocFailFn): PendingMedia {
  const docName = typeof c.doc.file_name === "string" ? c.doc.file_name : "file";
  const text = c.caption || `[document: ${docName}]`;
  const downloadP = fetchDoc(c.doc.file_id, c.u.update_id, docName)
    .catch((e: unknown) => { console.error(`[poller] document download failed for update ${c.u.update_id}: ${e}`); return null; });
  return {
    rec: baseRecord(c, text, true, { document_name: docName }),
    p: downloadP,
    pathField: "document_path",
    onMissing: notifyDocFail ? (rec) => notifyDocFail(rec.chat_id, rec.document_name ?? "file") : undefined,
  };
}

function photoMedia(c: MsgCtx, fetchImage: FetchImageFn): PendingMedia {
  const text = c.caption || "[photo]";
  const downloadP = fetchImage(c.photo.file_id, c.u.update_id)
    .catch((e: unknown) => { console.error(`[poller] photo download failed for update ${c.u.update_id}: ${e}`); return null; });
  return { rec: baseRecord(c, text, true), p: downloadP, pathField: "image_path" };
}

function plainRecord(c: MsgCtx): Inbound {
  const { m, photo, doc } = c;
  const text = photo ? (c.caption || "[photo]")
             : doc ? (c.caption || `[document: ${typeof doc.file_name === "string" ? doc.file_name : "file"}]`)
             : m.text;
  return baseRecord(c, text, !!(photo || doc));
}

const REPLY_TEXT_MAX = 200;
function replyToBotText(m: any): string | undefined {
  const quoted = m.reply_to_message;
  if (quoted?.from?.is_bot !== true || typeof quoted.text !== "string") return undefined;
  return quoted.text.split("\n", 1)[0].trim().slice(0, REPLY_TEXT_MAX) || undefined;
}

async function flushPendingMedia(root: string, pendingMedia: PendingMedia[]): Promise<void> {
  if (pendingMedia.length === 0) return;
  const results = await Promise.all(pendingMedia.map((pm) => pm.p));
  for (let i = 0; i < pendingMedia.length; i++) {
    const { rec, pathField, onMissing } = pendingMedia[i];
    const path = results[i] ?? undefined;
    await appendLine(join(root, "inbound.jsonl"), JSON.stringify({ ...rec, ...(path ? { [pathField]: path } : {}) }));
    if (!path && onMissing) {
      try { await onMissing(rec); }
      catch (e) { logRedacted(`[poller] doc-fail notice could not be delivered for chat ${redactChatId(rec.chat_id)}: ${e}`); }
    }
  }
}

export type IngestMark = (m: any) => void;
export const SEEN_REACTION = "👀";
export const SEEN_NOTE = "👀 received";
const READ_REACTION = "👍";
const ACK_NOTE = "👍 read";
export const UNSUPPORTED_NOTE = "⚠️ this kind of message is not passed on; send it as text, voice, photo or file.";

const SERVICE_FIELDS = [
  "new_chat_members", "left_chat_member", "new_chat_title", "new_chat_photo", "delete_chat_photo", "group_chat_created", "supergroup_chat_created", "channel_chat_created",
  "message_auto_delete_timer_changed", "migrate_to_chat_id", "migrate_from_chat_id", "pinned_message", "successful_payment", "refunded_payment", "users_shared", "chat_shared",
  "connected_website", "write_access_allowed", "passport_data", "proximity_alert_triggered", "boost_added", "chat_background_set", "forum_topic_created", "forum_topic_edited",
  "forum_topic_closed", "forum_topic_reopened", "general_forum_topic_hidden", "general_forum_topic_unhidden", "giveaway_created", "giveaway_completed", "video_chat_scheduled",
  "video_chat_started", "video_chat_ended", "video_chat_participants_invited", "web_app_data", "checklist_tasks_done", "checklist_tasks_added", "gift", "unique_gift", "direct_message_price_changed",
  "paid_message_price_changed", "suggested_post_approved", "suggested_post_approval_failed", "suggested_post_declined", "suggested_post_paid", "suggested_post_refunded",
];

export function makeMark(d: { allow: AllowFn; operator: () => number | null; chiefChat: (chat: number) => boolean; react: (chat: number, messageId: number, emoji: string) => Promise<boolean>; say: (chat: number, text: string, replyTo: number) => Promise<unknown> }): IngestMark {
  const seen = async (chat: number, id: number) => {
    if (!await d.react(chat, id, SEEN_REACTION)) await d.say(chat, SEEN_NOTE, id);
  };
  return (m) => {
    const chat = m?.chat?.id, id = m?.message_id, from = m?.from?.id;
    if (!Number.isSafeInteger(chat) || !Number.isSafeInteger(id) || id <= 0) return;
    if (from !== d.operator() || m.sender_chat !== undefined || m.is_automatic_forward === true || !d.allow(from, chat) || !d.chiefChat(chat)) return;
    const carried = (typeof m.text === "string" && m.text.trim() !== "") || m.photo || m.voice || m.audio || m.document;
    if (!carried && SERVICE_FIELDS.some((k) => m[k] !== undefined)) return;
    const sent = carried ? seen(chat, id) : d.say(chat, UNSUPPORTED_NOTE, id);
    void sent.catch((e) => logRedacted(`[poller] mark not sent for chat ${redactChatId(chat)}: ${e}`));
  };
}

export async function ingestUpdates(root: string, updates: any[], allow: AllowFn = () => true, fetchImage?: FetchImageFn, fetchVoice?: FetchVoiceFn, fetchDoc?: FetchDocFn, notifyDocFail?: NotifyDocFailFn, mark?: IngestMark): Promise<void> {
  await mkdir(root, { recursive: true, mode: 0o700 });
  const offset = await loadOffset(root);
  let maxId = offset - 1;
  const ready: Inbound[] = [];
  const pendingMedia: PendingMedia[] = [];
  const fresh = updates.filter((u) => typeof u.update_id === "number" && u.update_id >= offset);
  if (mark) for (const u of fresh) mark(u.message ?? u.channel_post);
  try { await rememberSeen(root, fresh); } catch (e) { logRedacted(`[poller] the list of who wrote was not saved: ${e}`); }
  for (const u of fresh) {
    maxId = Math.max(maxId, u.update_id);
    const c = acceptMessage(u, allow);
    if (!c) continue;
    if (c.voice) {
      const rec = await voiceRecord(c, fetchVoice);
      if (rec) ready.push(rec);
    } else if (c.doc && fetchDoc) pendingMedia.push(documentMedia(c, fetchDoc, notifyDocFail));
    else if (c.photo && fetchImage) pendingMedia.push(photoMedia(c, fetchImage));
    else ready.push(plainRecord(c));
  }
  for (const rec of ready) {
    await appendLine(join(root, "inbound.jsonl"), JSON.stringify(rec));
  }
  await flushPendingMedia(root, pendingMedia);
  if (maxId >= offset) await saveOffset(root, maxId + 1);
}

export async function repairThenIngest(root: string, updates: any[], allow: AllowFn, fetchImage?: FetchImageFn, fetchVoice?: FetchVoiceFn, fetchDoc?: FetchDocFn, notifyDocFail?: NotifyDocFailFn, onCursorReset?: OnCursorReset, mark?: IngestMark): Promise<void> {
  await repairCursorBeyondEof(join(root, "inbound.jsonl"), join(root, "inbound.jsonl.cursor"), onCursorReset);
  await rotateConsumedLedger(join(root, "inbound.jsonl"), join(root, "inbound.jsonl.cursor"));
  await ingestUpdates(root, updates, allow, fetchImage, fetchVoice, fetchDoc, notifyDocFail, mark);
}

export type DeliveredMsg = { from: number; chat_id: number; text: string; ts?: number; sender_chat?: number; reply_to_message_id?: number; reply_to_bot?: boolean; reply_to_text?: string; message_id?: number; forwarded?: boolean; caption?: boolean; image_path?: string; document_path?: string; document_name?: string; voice_path?: string; voice?: true; update_id?: number };

async function inboxHasUpdate(inboxFile: string, updateId: number | undefined, tailBytes?: number): Promise<boolean> {
  if (typeof updateId !== "number") return false;
  let buf = "";
  try {
    if (tailBytes === undefined) buf = await readFile(inboxFile, "utf8");
    else {
      const fh = await open(inboxFile, "r");
      try {
        const size = (await fh.stat()).size, len = Math.min(size, tailBytes), b = Buffer.alloc(len);
        await fh.read(b, 0, len, size - len);
        buf = b.toString("utf8");
      } finally { await fh.close(); }
    }
  } catch { return false; }
  for (const ln of buf.split("\n")) if (ln.includes('"update_id"')) { try { if (JSON.parse(ln).update_id === updateId) return true; } catch {} }
  return false;
}

const HANDLED_HW_MAX_AGE_MS = 24 * 3600 * 1000;
const HANDLED_HW_INBOX_TAIL_BYTES = 64 * 1024;
async function readHandledHighWater(hwFile: string): Promise<number | undefined> {
  let raw = ""; try { raw = await readFile(hwFile, "utf8"); } catch { return undefined; }
  const m = /^(\d+) (\d+)$/.exec(raw.trim());
  if (!m) return undefined;
  const id = Number(m[1]), at = Number(m[2]);
  return Number.isSafeInteger(id) && Number.isSafeInteger(at) && Date.now() - at < HANDLED_HW_MAX_AGE_MS ? id : undefined;
}

async function appendInboxOnce(inboxFile: string, hwFile: string, line: string, msg: DeliveredMsg, fromOperator: boolean, fromOwner = false): Promise<boolean> {
  const id = msg.update_id;
  const hw = typeof id === "number" ? await readHandledHighWater(hwFile) : undefined;
  if (typeof id === "number" && hw !== undefined && id <= hw) return false;
  if (await inboxHasUpdate(inboxFile, id, hw === undefined ? undefined : HANDLED_HW_INBOX_TAIL_BYTES)) return false;
  await appendLine(inboxFile, JSON.stringify({ text: line, from: msg.from, ts: msg.ts ?? 0, ...(fromOperator ? { operator: true } : {}), ...(fromOwner ? { owner: true } : {}), ...(typeof id === "number" ? { update_id: id } : {}), ...(msg.image_path ? { image_path: msg.image_path } : {}), ...(msg.document_path ? { document_path: msg.document_path, document_name: msg.document_name } : {}) }));
  if (typeof id === "number") { try { await atomicWrite(hwFile, id + " " + Date.now()); } catch (e) { console.error("[poller] could not persist handled-update high-water mark: " + e); await unlink(hwFile).catch(() => {}); } }
  return true;
}
export type ModelOverride = "haiku" | "sonnet" | "opus";
export type RunFn = (session: string, modelOverride?: ModelOverride) => Promise<void>;
export type OperatorFn = (fromId: number, chatId: number, senderChatId?: number) => boolean;
/** The owner is whose subscription pays for the answers: the first person of the first bot, also when a further bot is made for somebody else. */
export type WhoAsks = { isOwner: OperatorFn; othersMayAsk: () => boolean };
const EVERYBODY_ASKS: WhoAsks = { isOwner: () => false, othersMayAsk: () => true };
/** The bot's list as every right of the operator reads it: only the owner stands in it, unless others may ask. */
export const rightsList = (owner: number | null, access: Access, mayAsk: () => boolean = othersMayAsk): Access =>
  mayAsk() ? access : { ...access, allowFrom: owner !== null && isAllowed(access, owner) ? [String(owner)] : [] };
export function whoAsks(owner: number | null, access: Access, mayAsk: () => boolean = othersMayAsk): WhoAsks {
  const onlyOwner = rightsList(owner, access, () => false);
  return { othersMayAsk: mayAsk, isOwner: (from, chat, senderChat) => (owner !== null && from === owner) || (from === GROUP_ANONYMOUS_BOT_ID && isOperatorIdentity(onlyOwner, from, chat, senderChat)) };
}

export type AutoFire = (msg: DeliveredMsg, route: Extract<Route, { kind: "auto" }>) => void;
export type AutoGate = { enabledOps: Set<string>; authorize: (from: number, chat_id: number) => boolean; fire: AutoFire; afkSudo?: (msg: DeliveredMsg) => boolean; configRestore?: (msg: DeliveredMsg) => boolean; peerReply?: (msg: DeliveredMsg) => Promise<boolean> };
const mfaRouteConsumed = (root: string, auto: AutoGate | undefined, msg: DeliveredMsg): boolean => {
  if (lockedNow(root)) return false;
  const gated = msg.caption === true ? { ...msg, reply_to_message_id: undefined, reply_to_bot: undefined, reply_to_text: undefined } : msg;
  return auto?.afkSudo?.(gated) === true || auto?.configRestore?.(gated) === true;
};
const takenBeforeRouting = async (root: string, auto: AutoGate | undefined, msg: DeliveredMsg, consoleRoute?: ConsoleRouteGate): Promise<boolean> => {
  if (mfaRouteConsumed(root, auto, msg)) { await noteHeldChiefReply(root, msg, consoleRoute); return true; }
  return (await auto?.peerReply?.(msg)) === true;
};

const HELD_REPLY_NOTE = "the operator replied to your message, but a code gate of the bridge (afk-sudo or /config restore) took the reply, so its text is not shown. If it held words for you, ask the operator to resend only those words, never a nonce or a code (those go only to the flow that asked for them), once no afk-sudo prompt is waiting, with a number in it prefixed by text:";
async function noteHeldChiefReply(root: string, msg: DeliveredMsg, consoleRoute?: ConsoleRouteGate): Promise<void> {
  if (msg.reply_to_message_id == null || !consoleRoute?.authorize(msg.from, msg.chat_id)) return;
  try {
    const name = await consoleReplyTarget(root, msg.chat_id, msg.reply_to_message_id);
    if (name) await routeToConsole(root, { from: msg.from, chat_id: msg.chat_id, reply_to_message_id: msg.reply_to_message_id }, { kind: "console", name, text: HELD_REPLY_NOTE, thread: true }, (chat, text, n) => consoleRoute.reply(chat, text, n, msg.message_id));
  } catch (e) { logRedacted(`[poller] held-reply note not delivered: ${e}`); }
}

const PEER_NOTIFY_LINE1_RE = /^peer [a-z0-9][a-z0-9-]{0,31} · /;
export const PEER_MOVED_LINE = "peer messages now arrive in your chat with the peer bridge bot: reply there; nothing was sent";
export const makeLegacyPeerReply = (d: { root: string; operatorChat(): number | null; reply(chat: number, text: string): Promise<void> }) => async (msg: DeliveredMsg): Promise<boolean> => {
  if (msg.reply_to_bot !== true || msg.caption === true || msg.text.trimStart().startsWith("/") || !PEER_NOTIFY_LINE1_RE.test(msg.reply_to_text ?? "")) return false;
  const chat = d.operatorChat();
  if (chat === null || msg.chat_id !== chat || msg.from !== chat || lockedNow(d.root)) return false;
  await d.reply(chat, PEER_MOVED_LINE);
  return true;
};

const MODEL_VALUES = new Set<ModelOverride>(["opus", "sonnet", "haiku"]);
export function parseModelTag(text: string): { model: ModelOverride | null; rest: string; unknown: boolean } {
  const m = /^model:\s*(\S+)\s*/i.exec(text);
  if (!m) return { model: null, rest: text, unknown: false };
  const val = m[1].toLowerCase() as ModelOverride;
  const rest = text.slice(m[0].length);
  return MODEL_VALUES.has(val) ? { model: val, rest, unknown: false } : { model: null, rest, unknown: true };
}

export type NotifyChatFn = (chatId: number, text: string) => Promise<void>;

export type InboundRunFn = (session: string, modelOverride?: ModelOverride) => Promise<void>;

export type ChatRoutes = { reply: (msg: DeliveredMsg) => Promise<boolean>; noModel?: (msg: DeliveredMsg) => Promise<boolean> };
export async function routeInbound(msg: DeliveredMsg, chatRoutes: ChatRoutes, inbound: (msg: DeliveredMsg) => Promise<void>): Promise<void> {
  if (await chatRoutes.reply(msg)) return;
  if (await chatRoutes.noModel?.(msg)) return;
  await inbound(msg);
}

export type NoModelRouteDeps = { root: string; auto: AutoGate; consoleRoute: ConsoleRouteGate; replyDeps: ReplyChatDeps; profileOf: (chat: number) => Profile | null; vaultOf: (chat: number) => string | null; clip: ClipRun };
export function makeNoModelRoute(d: NoModelRouteDeps): (msg: DeliveredMsg) => Promise<boolean> {
  return async (msg) => {
    const p = d.profileOf(msg.chat_id);
    if (!p || p.handler === "run") return false;
    if (await takenBeforeRouting(d.root, d.auto, msg, d.consoleRoute)) {
      try { await d.replyDeps.gate.reply(msg.chat_id, "⚠️ held: a line with a code in it is never saved or sent to a chief. An afk-sudo approval goes in your private chat with the bot.", undefined, msg.message_id); }
      catch (e) { d.replyDeps.log(`[profile-chat] notice not delivered: ${e}`); }
      return true;
    }
    if (p.handler === "chief-inbox") await dispatchChiefInbox(d.replyDeps, msg);
    else if (p.handler === "clip") await dispatchClip(d.replyDeps, msg, d.vaultOf(msg.chat_id), d.clip);
    else await refuseProfile(d.replyDeps, msg, p.name);
    return true;
  };
}

export type RequireMentionFn = (chatId: number) => boolean;

export function mentionsBot(text: string, botUsername: string): boolean {
  const escaped = botUsername.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const bare = new RegExp(`(?<![A-Za-z0-9_])@${escaped}(?![A-Za-z0-9_])`, "i");
  const cmd = new RegExp(`(?<![A-Za-z0-9_])/[A-Za-z0-9_]+@${escaped}(?![A-Za-z0-9_])`, "i");
  return bare.test(text) || cmd.test(text);
}

export const inboundToDelivered = (i: Inbound): DeliveredMsg => ({ from: i.from, chat_id: i.chat_id, text: i.text, ts: i.ts, sender_chat: i.sender_chat, reply_to_message_id: i.reply_to_message_id, reply_to_bot: i.reply_to_bot, reply_to_text: i.reply_to_text, message_id: i.message_id, forwarded: i.forwarded, caption: i.caption, image_path: i.image_path, document_path: i.document_path, document_name: i.document_name, voice_path: i.voice_path, voice: i.voice, update_id: i.update_id });

export const afkTapUnlessLocked = <T>(root: string, tap: (t: T) => boolean) => (t: T): boolean => !lockedNow(root) && tap(t);

async function handleConsolePolicy(root: string, msg: DeliveredMsg, route: Route, tagged: boolean, fromOperator: boolean, consoleRoute?: ConsoleRouteGate, auto?: AutoGate, notifyChat?: NotifyChatFn): Promise<boolean> {
  const eligible = !tagged && consoleRoute && consoleRoute.authorize(msg.from, msg.chat_id) && msg.caption === false && !msg.forwarded;
  const reply: ConsoleReplyFn = (chat, text, name) => consoleRoute!.reply(chat, text, name, msg.message_id);
  if (route.kind === "lockdown" && consoleRoute?.authorize(msg.from, msg.chat_id) && msg.caption === false && !msg.forwarded) {
    await mkdir(root, { recursive: true });
    await atomicWrite(join(root, "lockdown"), "locked\n");
    noteLockdown(root);
    await reply(msg.chat_id, "lockdown enabled — all Telegram agent dispatch dropped until reset at the station.");
    return true;
  }
  if (lockedNow(root)) {
    if (consoleRoute) { if (consoleRoute.authorize(msg.from, msg.chat_id)) await reply(msg.chat_id, "locked, reset at the station"); }
    else if (notifyChat && fromOperator) await notifyChat(msg.chat_id, "locked, reset at the station");
    return true;
  }
  if (route.kind === "consoles" && !tagged && consoleRoute?.authorize(msg.from, msg.chat_id) && !msg.forwarded && msg.caption === true) {
    await reply(msg.chat_id, staleConsoleCommand(msg.ts) ? "⚠️ stale, resend — nothing was queued." : "⚠️ /chiefs must be a typed message, not a caption — nothing was sent.");
    return true;
  }
  if (["removed", "lockdown", "console", "consoles", "approve"].includes(route.kind) && !eligible) return true;
  if (route.kind === "removed") {
    await reply(msg.chat_id, `⚠️ ${route.verb} was removed — nothing was sent. Write to the chief: /chief <words>.`);
    return true;
  }
  const threadName = eligible && (route.kind === "chat" || route.kind === "followup") && !msg.text.trimStart().startsWith("/") && msg.reply_to_message_id != null
    ? await consoleReplyTarget(root, msg.chat_id, msg.reply_to_message_id) : null;
  const typedAuto = !tagged && route.kind === "auto" && auto?.authorize(msg.from, msg.chat_id) && msg.caption === false && !msg.forwarded;
  if ((eligible && (["console", "consoles", "approve"].includes(route.kind) || threadName) || typedAuto) && staleConsoleCommand(msg.ts)) {
    if (consoleRoute) await reply(msg.chat_id, "⚠️ stale, resend — nothing was queued.");
    else if (notifyChat) await notifyChat(msg.chat_id, "⚠️ stale, resend — nothing was queued.");
    return true;
  }
  if (!eligible) return false;
  if (route.kind === "approve") {
    await routeApprove(msg, route, consoleRoute);
    return true;
  }
  if (route.kind === "auto" && route.op === "launch-bypass-worker") {
    await appendAuditLine(root)({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, time: route.time, rc: 19, result: "refused-legacy-bypass" });
    await reply(msg.chat_id, "Telegram hook-bypass launch refused — start hook workers at the station.");
    return true;
  }
  if (route.kind === "console" || route.kind === "consoles") {
    await routeToConsole(root, msg, route, reply);
    return true;
  }
  if (threadName) {
    await routeToConsole(root, msg, { kind: "console", name: threadName, text: msg.text, thread: true }, reply);
    return true;
  }
  return false;
}

async function sayOnlyOwner(root: string, session: string, msg: DeliveredMsg, notifyChat?: NotifyChatFn): Promise<void> {
  const told = join(sessionDir(root, session), "only-owner.told");
  if (!notifyChat || msg.from <= 0 || existsSync(told)) return;
  try {
    await notifyChat(msg.chat_id, `I answer only the owner of this computer.${msg.chat_id < 0 ? " What others write here I read along when the owner asks me something." : ""}`);
    await atomicWrite(told, "");
  } catch (e) { logRedacted(`[poller] the note about who is answered could not be delivered for chat ${redactChatId(msg.chat_id)}: ${e}`); }
}

async function handleStop(root: string, msg: DeliveredMsg, ticket: string, fromOperator: boolean, notifyChat?: NotifyChatFn): Promise<void> {
  if (!fromOperator) {
    if (notifyChat) {
      try { await notifyChat(msg.chat_id, "stop is operator-only"); }
      catch (e) { logRedacted(`[poller] stop refusal could not be delivered for chat ${redactChatId(msg.chat_id)}: ${e}`); }
    }
    return;
  }
  const meta = await readMeta(root, ticket);
  const stoppable = !!meta && meta.status !== "failed" && (meta.status === "running" || (await peekPending(root, ticket)).count > 0);
  if (!stoppable) {
    if (notifyChat) {
      try { await notifyChat(msg.chat_id, `nothing running for ${ticket}`); }
      catch (e) { logRedacted(`[poller] stop notice could not be delivered for chat ${redactChatId(msg.chat_id)}: ${e}`); }
    }
    return;
  }
  await appendLine(join(sessionDir(root, ticket), "stop"), String(msg.ts ?? 0));
}

async function handleMemberTicketRoute(root: string, msg: DeliveredMsg, route: Extract<Route, { ticket: string }>, notifyChat?: NotifyChatFn): Promise<void> {
  const existing = route.kind === "followup" ? await readMeta(root, route.ticket) : null;
  if (route.kind !== "followup" || !existing) {
    if (notifyChat) {
      try { await notifyChat(msg.chat_id, "work on is operator-only"); }
      catch (e) { logRedacted(`[poller] ticket-route refusal could not be delivered for chat ${redactChatId(msg.chat_id)}: ${e}`); }
    }
    return;
  }
  await appendInboxOnce(join(sessionDir(root, route.ticket), "inbox.jsonl"), join(root, "handled-update.hw"), route.text, msg, false);
}

async function startedInOtherPrivateChat(root: string, msg: DeliveredMsg, ticket: string, notifyChat?: NotifyChatFn): Promise<boolean> {
  const home = (await readMeta(root, ticket))?.chat_id;
  if (home === undefined || home < 0 || msg.chat_id < 0 || home === msg.chat_id) return false;
  try { await notifyChat?.(msg.chat_id, `${ticket} was started in another chat and is answered there, so this was not passed on`); }
  catch (e) { logRedacted(`[poller] the note about ${ticket} could not be delivered for chat ${redactChatId(msg.chat_id)}: ${e}`); }
  return true;
}

async function openForLine(root: string, msg: DeliveredMsg, asked: string, own: boolean, route: Route, mayAsk: boolean): Promise<{ session: string; meta: Meta }> {
  let session = asked, meta: Meta | null;
  if (own) ({ session, meta } = await openChat(root, msg.chat_id));
  else { await ensureSession(root, session); meta = await readMeta(root, session); }
  if (meta && !(meta.status === "failed" && mayAsk)) return { session, meta };
  meta = meta ? { ...meta, status: "idle", fail_count: null }
    : { chat_id: msg.chat_id, status: "idle", last_run_pid: null, last_run_at: null, task_name: route.kind === "dispatch" ? route.ticket : null, retry_at: null };
  await writeMeta(root, session, meta);
  return { session, meta };
}

export async function handleInbound(root: string, msg: DeliveredMsg, run: InboundRunFn, auto?: AutoGate, isOperator: OperatorFn = () => false, notifyChat?: NotifyChatFn, requireMention: RequireMentionFn = () => false, botUsername?: string | null, consoleRoute?: ConsoleRouteGate, who: WhoAsks = EVERYBODY_ASKS): Promise<void> {
  if (await takenBeforeRouting(root, auto, msg, consoleRoute)) return;
  const fromOperator = isOperator(msg.from, msg.chat_id, msg.sender_chat);
  const fromOwner = who.isOwner(msg.from, msg.chat_id, msg.sender_chat);
  const mayAsk = fromOwner || who.othersMayAsk();
  const NO_TAG = { model: null as ModelOverride | null, rest: msg.text, unknown: false };
  const tag = fromOperator ? parseModelTag(msg.text) : NO_TAG;
  const tagged = tag.model !== null || tag.unknown;
  const route = classify(tag.rest, botUsername);
  const ownSession = await chatSession(root, msg.chat_id);
  const asked = "ticket" in route ? route.ticket : ownSession;
  if (msg.chat_id < 0 && botUsername && requireMention(msg.chat_id) && !mentionsBot(msg.text, botUsername)) {
    logRedacted(`[poller] require-mention drop for ${asked}`);
    return;
  }
  if (await handleConsolePolicy(root, msg, route, tagged, fromOperator, consoleRoute, auto, notifyChat)) return;
  if (route.kind === "control") {
    if (route.verb === "stop" && "ticket" in route) {
      await handleStop(root, msg, route.ticket, fromOperator, notifyChat);
    }
    return;
  }
  const opEnabled = auto && (auto.enabledOps.has(route.kind === "auto" ? route.op : "")
    || (route.kind === "auto" && route.op === "confirm" && [...CONFIRM_OPS].some((op) => auto.enabledOps.has(op))));
  if (!tagged && route.kind === "auto" && auto && auto.authorize(msg.from, msg.chat_id) && msg.caption === false && opEnabled) {
    auto.fire(msg, route);
    return;
  }
  if (tag.unknown && notifyChat) {
    try { await notifyChat(msg.chat_id, `unknown model tag — using the default model (valid: opus, sonnet, haiku)`); }
    catch (e) { logRedacted(`[poller] unknown-model-tag notice could not be delivered for chat ${redactChatId(msg.chat_id)}: ${e}`); }
  }
  if ("ticket" in route && await startedInOtherPrivateChat(root, msg, route.ticket, notifyChat)) return;
  if ("ticket" in route && !fromOperator) { await handleMemberTicketRoute(root, msg, route, notifyChat); return; }
  const { session, meta } = await openForLine(root, msg, asked, asked === ownSession, route, mayAsk);
  const line = route.kind === "followup" ? route.text : tag.rest;
  if (!(await appendInboxOnce(join(sessionDir(root, session), "inbox.jsonl"), join(root, "handled-update.hw"), line, msg, fromOperator, fromOwner))) { logRedacted("[poller] update " + msg.update_id + " already handled for " + session + " — replay skipped"); return; }
  if (!mayAsk) { await sayOnlyOwner(root, session, msg, notifyChat); return; }
  if (meta.status === "idle" || meta.status === "done") {
    try {
      await run(session, tag.model ?? undefined);
    } catch (e) {
      logRedacted(`[poller] dispatch after enqueue failed for ${session} — message is durable, deliverAllPending will re-serve it: ${e}`);
    }
  }
}

function auditResult(op: string, rc: number): string {
  if (op === "restart") {
    switch (rc) {
      case 0:  return "restarting";
      case 20: return "restart-unsupported";
      default: return "error";
    }
  }
  if (op === "launch-bypass-worker") return "error";
  if (BREAK_GLASS_OPS.has(op)) return rc === 0 ? "break-glass-ok" : rc === 19 ? "refused-agent" : "error";
  if (op === "cr-grant-delta") {
    if (rc === 15) return "head-moved";
    return rc === 0 ? "delta-granted" : "error";
  }
  if (op === "merge-public") {
    switch (rc) {
      case 0:  return "merged";
      case 12: return "no-open-pr";
      case 15: return "head-moved";
      case 16: return "not-green";
      default: return "error";
    }
  }
  switch (rc) {
    case 0:  return "armed";
    case 3:  return "no-match";
    case 4:  return "ambiguous";
    case 5:  return "already-armed";
    default: return "error";
  }
}

export type RestartFn = (rung: string) => Promise<{ rc: number; message: string }>;

export type AutoCommandDeps = {
  runScript: RunScriptFn;
  reply: (chat_id: number, text: string) => Promise<void>;
  audit: (f: AuditFields) => Promise<void>;
  restart?: RestartFn;
  now?: () => number;
  enabledOps?: Set<string>;
};

export const CONFIRM_TTL_MS = 5 * 60_000;
type PendingConfirm = { code: string; chat_id: number; user: number; op: string; arg: string; time: string; expires: number; rule?: string };
const pendingPath = (root: string) => join(root, "break-glass-pending.json");

const RULE_SHOWN_PREFIX = " → ";
function allowRuleText(id: string): string | null {
  let rule: unknown;
  try {
    const reg = process.env.BREAK_GLASS_ALLOW_REGISTRY || join(REPO_ROOT, "scripts", "telegram", "allow-rules.json");
    rule = (JSON.parse(readFileSync(reg, "utf8")) as Record<string, unknown>)[id];
  } catch { rule = undefined; }
  // eslint-disable-next-line no-control-regex
  if (typeof rule !== "string" || rule === "" || /[\u0000-\u001f\u007f-\u009f\u2028\u2029]/.test(rule) || !rule.isWellFormed() || rule.includes("\ufffd")) return null;
  return `${RULE_SHOWN_PREFIX}${rule}`;
}

async function issueConfirm(root: string, msg: DeliveredMsg, route: { op: string; arg: string; time: string }, now: number): Promise<{ code: string; rule: string }> {
  const code = randomBytes(4).toString("hex");
  const p: PendingConfirm = { code, chat_id: msg.chat_id, user: msg.from, op: route.op, arg: route.arg, time: route.time, expires: now + CONFIRM_TTL_MS };
  if (route.op === "allow-rule") p.rule = allowRuleText(route.arg) ?? undefined;
  await mkdir(root, { recursive: true });
  const tmp = `${pendingPath(root)}.${randomBytes(4).toString("hex")}.tmp`;
  await writeFile(tmp, JSON.stringify(p), { encoding: "utf8", mode: 0o600 });
  await rename(tmp, pendingPath(root));
  return { code, rule: p.rule ?? "" };
}

async function takeConfirm(root: string): Promise<PendingConfirm | null> {
  const taken = `${pendingPath(root)}.${randomBytes(4).toString("hex")}.taken`;
  try { await rename(pendingPath(root), taken); }
  catch (e) { if ((e as NodeJS.ErrnoException).code === "ENOENT") return null; throw e; }
  try { return JSON.parse(await readFile(taken, "utf8")) as PendingConfirm; }
  catch { return null; }
  finally { await unlink(taken).catch(() => {}); }
}

function confirmMatches(p: PendingConfirm | null, msg: DeliveredMsg, code: string, now: number): p is PendingConfirm {
  if (!p || typeof p.code !== "string" || p.code.length !== code.length) return false;
  if (p.chat_id !== msg.chat_id || p.user !== msg.from || !(now <= p.expires)) return false;
  return timingSafeEqual(Buffer.from(p.code), Buffer.from(code)) && CONFIRM_OPS.has(p.op);
}

export async function handleAutoCommand(root: string, msg: DeliveredMsg, route: Extract<Route, { kind: "auto" }>, deps: AutoCommandDeps): Promise<void> {
  const nowMs = deps.now ?? (() => Date.now());
  const reply = async (text: string) => {
    try { await deps.reply(msg.chat_id, text); }
    catch (e) { logRedacted(`[poller] auto-action reply could not be delivered for chat ${redactChatId(msg.chat_id)}: ${e}`); }
  };
  if (msg.forwarded === true) {
    await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: true, op: route.op, arg: route.arg, time: route.time, rc: -1, result: "refused-forwarded" });
    await reply("⚠️ forwarded commands are not executed");
    return;
  }
  if ((BREAK_GLASS_OPS.has(route.op) || route.op === "confirm") && msg.chat_id !== msg.from) {
    if (route.op === "confirm") await takeConfirm(root);
    await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, time: route.time, rc: -1, result: "refused-group" });
    await reply("⚠️ break-glass ops run only in your private chat with the bot; nothing ran");
    return;
  }
  if (route.op === "restart") {
    if (!deps.restart) {
      await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, time: route.time, rc: 20, result: auditResult(route.op, 20) });
      await reply("⚠️ restart is not wired in this poller build");
      return;
    }
    if (route.arg === "full") {
      const refused = await deps.restart(route.arg);
      await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, time: route.time, rc: refused.rc, result: auditResult(route.op, refused.rc) });
      await reply(refused.message);
      return;
    }
    await reply("♻️ restarting the Telegram bridge");
    await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, time: route.time, rc: 0, result: auditResult(route.op, 0) });
    const out = await deps.restart(route.arg);
    if (out.rc !== 0) {
      await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, time: route.time, rc: out.rc, result: auditResult(route.op, out.rc) });
      await reply(out.message);
    }
    return;
  }
  if (CONFIRM_OPS.has(route.op)) {
    if (route.op === "allow-rule" && allowRuleText(route.arg) === null) {
      await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, time: route.time, rc: -1, result: "confirm-refused" });
      await reply(`⚠️ allow-rule ${route.arg}: no reviewed rule for this id (or the registry is unreadable). No confirm code issued.`);
      return;
    }
    const { code, rule: ruleShown } = await issueConfirm(root, msg, route, nowMs());
    await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, time: route.time, rc: 0, result: "confirm-issued" });
    await reply(`🔐 ${route.op}${route.arg !== "-" ? ` ${route.arg}` : ""}${route.op === "allow-rule" ? ruleShown : ""}: send /confirm ${code} within 5 minutes to run it. Any other /confirm cancels it.`);
    return;
  }
  if (route.op === "confirm") {
    const p = await takeConfirm(root);
    if (!confirmMatches(p, msg, route.arg, nowMs()) || !deps.enabledOps?.has(p.op)
        || (p.op === "allow-rule" && p.rule !== allowRuleText(p.arg))) {
      await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: p?.op ?? "confirm", arg: p?.arg ?? "-", time: p?.time ?? "-", rc: -1, result: "confirm-refused" });
      await reply("⚠️ confirm refused — no matching pending command (wrong, expired or already used). Nothing ran; send the command again for a new code.");
      return;
    }
    const time = p.op === "allow-rule" && p.rule
      ? createHash("sha256").update(p.rule.slice(RULE_SHOWN_PREFIX.length), "utf8").digest("hex")
      : p.time;
    route = { kind: "auto", op: p.op as "revert-main", arg: p.arg, time };
  }
  const res = await dispatchAutoAction({ runScript: deps.runScript }, route);
  await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, resolved: res.resolved, backups: res.backups, time: route.time, rc: res.rc, result: auditResult(route.op, res.rc) });
  await reply(res.message);
}

export function makeRestart(deps: { exit?: (code: number) => never } = {}): RestartFn {
  const exit = deps.exit ?? ((code: number) => process.exit(code));
  return async (rung: string) => {
    if (rung !== "full") {
      console.error("[poller] /restart: exiting 0 — the supervisor will respawn the poller");
      exit(0);
      return { rc: 0, message: "" };
    }
    return { rc: 20, message: "⚠️ `/restart full` is not supported here; use `/restart` (poller bounce) or restart the bridge manually" };
  };
}

export type RunResult = { code: number; capped: boolean; blocked?: boolean; timedOut?: boolean; pid: number; tail?: string };
export type Runner = () => Promise<RunResult>;
export type NowFn = () => string;

export async function runAndSettle(root: string, session: string, run: Runner, now: NowFn = () => new Date().toISOString(), retryAt: NowFn = now): Promise<RunResult> {
  let meta = await readMeta(root, session);
  if (!meta) return run();
  meta = { ...meta, status: "running", last_run_at: now() };
  await writeMeta(root, session, meta);
  const res = await run();
  const unsuccessful = res.capped || res.code !== 0;
  if (res.blocked)       meta = { ...meta, status: "failed", retry_at: null, fail_count: null, last_run_pid: res.pid };
  else if (unsuccessful) meta = { ...meta, status: "capped", retry_at: retryAt(), last_run_pid: res.pid };
  else                   meta = { ...meta, status: "idle", retry_at: null, last_run_pid: null };
  await writeMeta(root, session, meta);
  return res;
}

export type SendFn = (chat_id: number, text: string, replyToMessageId?: number, markup?: object, format?: boolean) => Promise<void | number>;

export type SendDocFn = (chat_id: number, path: string, caption?: string, expectSha256?: string, signCopy?: boolean) => Promise<boolean>;
export const SIGN_COPY_KIND = "spec-cc";
export const MAX_DOC_BYTES = 50 * 1024 * 1024;

export const SEND_FILE_VIA = "send-file";
const PAGE_TYPE = /\.(html?|md|markdown)$/i;
const untaggedPageRefusal = (path: string): string | null => PAGE_TYPE.test(path)
  ? `⚠️ ${basename(path)} was not sent: a spec or plan page reaches the operator only through the chief's send-file, which checks its critics first. A bridge report goes as .txt, .pdf, .png, .csv or .json, or as plain text.`
  : null;

type OwedOut = { console: string; request_id: string; text: string; request_hash: string; reply_to_message_id?: number; markup?: object; format?: boolean; fallback_chat?: unknown; fallback_group?: unknown };
const OWED_DM_FALLBACK_AFTER = 3;
function fallbackDm(out: { fallback_chat?: unknown }, react?: ReactDeps): number | null {
  const dm = out.fallback_chat;
  if (typeof dm !== "number" || !Number.isSafeInteger(dm) || dm <= 0) return null;
  if (react?.allowed(dm)) return dm;
  logRedacted("[poller] a group fallback was skipped: its chat is not one the bridge allows");
  return null;
}

async function sendOwedPart(root: string, chat: number, out: OwedOut, retryPath: string,
  receipt: (id: string, hash: string) => Promise<number | null>, receivedThisPass: Set<string>, send: SendFn, react?: ReactDeps): Promise<boolean> {
  try {
    let received = await receipt(out.request_id, out.request_hash);
    if (received === null) {
      const part = Number(out.request_id.split('-')[1]);
      const prior = out.request_id.replace(/-[0-9]+$/, `-${part - 1}`);
      if (part > 0 && !receivedThisPass.has(prior) && await receipt(prior, out.request_hash) === null) return false;
      const retry = JSON.parse(await readFile(retryPath, "utf8").catch((e: NodeJS.ErrnoException) => { if (e.code === "ENOENT") return "{}"; throw e; }));
      if (!retry || typeof retry !== 'object' || Array.isArray(retry) ||
          !Number.isInteger(retry.attempts ?? 0) || (retry.attempts ?? 0) < 0 || (retry.attempts ?? 0) > 7 ||
          !Number.isFinite(retry.next ?? 0) || (retry.next ?? 0) < 0) throw new Error('invalid retry state: ' + retryPath);
      if (Date.now() >= (retry.next ?? 0)) {
        const attempts = Math.min(7, (retry.attempts ?? 0) + 1);
        await atomicWrite(retryPath, JSON.stringify({ attempts, next: Date.now() + Math.min(1800000, 30000 * 2 ** (attempts - 1)) }));
        try {
          const id = await send(chat, out.text, out.reply_to_message_id, out.markup, out.format === true);
          if (typeof id === "number" && Number.isSafeInteger(id) && id > 0) {
            await rememberSent(root, chat, id, { console: out.console, kind: "chief-reply", text: out.text, requestId: out.request_id, requestHash: out.request_hash });
            received = id;
          }
        } catch (e) { logRedacted("[poller] owed send pending " + out.request_id + ": " + e); }
        const dm = received === null && attempts >= OWED_DM_FALLBACK_AFTER && chat < 0 ? fallbackDm(out, react) : null;
        if (dm !== null) {
          const group = typeof out.fallback_group === "string" && /^[a-z][a-z0-9-]{0,31}$/.test(out.fallback_group) ? out.fallback_group : "routed";
          const text = `(the ${group} group did not take this) ${out.text}`;
          try {
            const id = await send(dm, text, undefined, undefined, out.format === true);
            if (typeof id === "number" && Number.isSafeInteger(id) && id > 0) {
              await rememberSent(root, dm, id, { console: out.console, kind: "chief-ask", text });
              await indexOwedReceipt(root, chat, id, out.console, out.request_id, out.request_hash);
              received = id;
            }
          } catch (e) { logRedacted("[poller] owed fallback send pending " + out.request_id + ": " + e); }
        }
      }
    }
    if (received === null) return false;
    receivedThisPass.add(out.request_id);
    await unlink(retryPath).catch((e: NodeJS.ErrnoException) => { if (e.code !== "ENOENT") throw e; });
    return true;
  } catch (e) {
    logRedacted('[poller] owed request needs reconciliation ' + out.request_id + ': ' + e);
    return false;
  }
}

const groupNameOf = (out: { fallback_group?: unknown }): string =>
  typeof out.fallback_group === "string" && /^[a-z][a-z0-9-]{0,31}$/.test(out.fallback_group) ? out.fallback_group : "routed";

async function queueGroupFallback(root: string, out: { text?: string; kind?: unknown; fallback_chat?: unknown; fallback_group?: unknown; fallback_console?: unknown }, messageId: unknown, react?: ReactDeps): Promise<void> {
  if (typeof messageId === "number") return;
  const dm = fallbackDm(out, react);
  if (dm === null) return;
  const text = `(the ${groupNameOf(out)} group did not take this) ${out.text ?? ""}`;
  await replyViaOutbox(root, dm, text, typeof out.fallback_console === "string" ? out.fallback_console : undefined, undefined, undefined, undefined, undefined, true, undefined, typeof out.kind === "string" ? out.kind : undefined);
}

// A warning the operator's own chat does not take would reach nobody, so the monitoring chat hears that there is one. Its words stay out and are kept in a file here: they may hold a code or something private.
async function monitorInstead(root: string, chat: number, out: { text?: string; kind?: unknown; fallback_chat?: unknown }): Promise<void> {
  if (typeof out.kind !== "string" || out.fallback_chat !== undefined || ["chief-reply", "monitor-chat-down"].includes(out.kind)) return;
  if (resolveKind(await loadClassTable(), out.kind)?.class !== "escalate" || chat !== operatorChatId(await loadAccess())) return;
  await spoolMonitor(root, `The private chat did not confirm a message of the kind ${out.kind}. Its text is in unconfirmed.jsonl in the bridge's folder.`, out.kind);
  await appendFile(join(root, "unconfirmed.jsonl"), `${JSON.stringify({ at: new Date().toISOString(), kind: out.kind, text: out.text ?? "" })}\n`, { mode: 0o600 })
    .catch((e) => logRedacted("[poller] the words of an unconfirmed warning could not be kept: " + e));
}

const GROUP_SEND_TRIES = 3;
type GroupOut = { text?: string; kind?: unknown; console?: string; reply_to_message_id?: number; markup?: object; format?: boolean; fallback_chat?: unknown; fallback_group?: unknown; fallback_console?: unknown };
async function sendRerouted(root: string, chat: number, out: GroupOut, send: SendFn, sleep: (ms: number) => Promise<void>, react?: ReactDeps): Promise<void | number> {
  if ("reaction" in out) return sendReaction(out, chat, send, react);
  if (fallbackDm(out, react) === null) return send(chat, out.text ?? "", out.reply_to_message_id, out.markup, out.format === true);
  let cause = "";
  for (let attempt = 1; attempt <= GROUP_SEND_TRIES; attempt++) {
    try {
      const id = await send(chat, out.text ?? "", out.reply_to_message_id, out.markup, out.format === true);
      if (typeof id === "number") return id;
      cause ||= "send returned no message id (delivery unconfirmed)";
    } catch (e) { cause = e instanceof Error ? e.message : String(e); }
    if (attempt < GROUP_SEND_TRIES) await sleep(1000 * 2 ** (attempt - 1));
  }
  const group = groupNameOf(out);
  const why = cause.replace(/\s+/g, " ").slice(0, 200);
  logRedacted(`[poller] group:${group} send failed after ${GROUP_SEND_TRIES} tries: ${why} (chat=${redactChatId(chat)})`);
  const kind = typeof out.kind === "string" && /^[a-z][a-z0-9-]{0,31}$/.test(out.kind) ? out.kind : "unclassified";
  await appendFile(join(root, "route.log"), `${new Date().toISOString()} ${kind} undelivered group:${group} ${GROUP_SEND_TRIES} ${redactGroupIds(why)}\n`)
    .catch((e) => logRedacted("[poller] route log not written: " + e));
  return undefined;
}

function parseOutboxRow(ln: string, pos: number, file: string): any {
  let v: any = null;
  try { v = JSON.parse(ln); } catch { return null; }
  if (typeof v === "object" && v !== null && "reaction" in v) return { reaction: v.reaction, message_id: v.message_id, ...("chat" in v ? { chat: v.chat } : {}) };
  const sendable = typeof v === "object" && v !== null && !Array.isArray(v)
    && (v.request_id !== undefined || v.request_hash !== undefined || v.text == null || typeof v.text === "string");
  if (sendable) return v;
  logRedacted("[poller] outbox row skipped: not a row the bridge can send, at byte " + pos + " of " + file);
  return null;
}

export async function mayReceive(chat: number): Promise<boolean> {
  const access = await loadAccess();
  if (chat > 0) return isAllowed(access, chat);
  if (Object.prototype.hasOwnProperty.call(access.groups ?? {}, String(chat))) return true;
  const { chats } = readRoutes();
  return ROUTE_GROUPS.some((g) => groupChat(chats[g], access, g).chat === chat);
}

const heldAt = new Map<string, number>();
function noteHeld(file: string, pos: number, session: string): void {
  if (heldAt.get(file) === pos) return;
  heldAt.set(file, pos);
  logRedacted(`[poller] a message for ${session} is held at byte ${pos}: its chat may not receive messages now`);
}

export type ReactDeps = { mayReceive?: (chat: number) => Promise<boolean>; allowed: (chat: number) => boolean; send: (chat: number, messageId: number, emoji: string) => Promise<boolean> };
async function sendReaction(row: { reaction?: unknown; chat?: unknown; message_id?: unknown }, chat: number, send: SendFn, react?: ReactDeps): Promise<void> {
  const { reaction: emoji, message_id: id } = row;
  if ("chat" in row || emoji !== READ_REACTION || typeof id !== "number" || !Number.isSafeInteger(id) || id <= 0 || !react?.allowed(chat)) {
    logRedacted("[poller] a reaction row was dropped: malformed, or it names a chat, or its own chat is not one the bridge allows");
    return;
  }
  try {
    if (!await react.send(chat, id, READ_REACTION)) await send(chat, ACK_NOTE, id);
  } catch (e) { logRedacted(`[poller] reaction not sent for chat ${redactChatId(chat)}: ${e}`); }
}

async function dropOldMarkers(root: string, s: string, start: number): Promise<string[] | null> {
  const listed = await readdir(sessionDir(root, s)).catch((e: unknown) => { logRedacted("[poller] outbox markers unreadable, reclaim skipped for " + s + ": " + e); return null; });
  for (const n of listed ?? []) {
    const marker = /^outbox\.jsonl\.sent-(\d+)$/.exec(n);
    if (marker && Number(marker[1]) < start) await unlink(join(sessionDir(root, s), n)).catch((e: NodeJS.ErrnoException) => { if (e.code !== "ENOENT") throw e; });
  }
  return listed;
}

async function sendIfAllowed(out: { fallback_chat?: unknown } | null, chat: number, toChat: SendFn, react?: ReactDeps): Promise<SendFn | null> {
  if (!out || !react?.mayReceive) return toChat;
  const may = react.mayReceive, dm = out.fallback_chat;
  const own = await may(chat);
  if (!own && !(typeof dm === "number" && react.allowed(dm) && await may(dm))) return null;
  return async (to, ...rest) => (to === chat ? own : await may(to)) ? toChat(to, ...rest) : undefined;
}

export async function flushOutboxes(root: string, toChat: SendFn, sendDoc?: SendDocFn, sleep: (ms: number) => Promise<void> = (ms) => Bun.sleep(ms), react?: ReactDeps): Promise<void> {
  let names: string[] = [];
  try { names = await readdir(join(root, "sessions")); } catch { return; }
  for (const s of names) {
    try {
      const meta = await readMeta(root, s);
      if (!meta) continue;
      const file = join(sessionDir(root, s), "outbox.jsonl");
      const curFile = file + ".cursor";
      let start = 0; try { start = Number(await readFile(curFile, "utf8")) || 0; } catch {}
      let buf = ""; try { buf = await readFile(file, "utf8"); } catch { continue; }
      const listed = await dropOldMarkers(root, s, start);
      if (start >= Buffer.byteLength(buf, "utf8")) { if (listed) await withOwedOutboxLock(root, () => truncateFullyConsumed(file, curFile)); continue; }
      const slice = Buffer.from(buf, "utf8").subarray(start).toString("utf8");
      const lastNl = slice.lastIndexOf("\n");
      if (lastNl < 0) continue;
      const complete = slice.slice(0, lastNl);
      let pos = start;
      let blocked = false;
      let snapshot: Promise<Map<string, OwedReceipt>> | undefined;
      const receipt = (id: string, hash: string) => owedSendReceipt(root, meta.chat_id, id, hash,
        () => (snapshot ??= owedReceiptSnapshot(root, meta.chat_id)));
      const receivedThisPass = new Set<string>();
      for (const ln of complete.split("\n")) {
        const bytes = Buffer.byteLength(ln + "\n", "utf8");
        const rowStart = pos;
        if (ln.trim()) {
          const out: { text?: string; kind?: unknown; console?: string; request_id?: string; request_hash?: string; reply_to_message_id?: number; markup?: object; format?: boolean; document_path?: string; caption?: string; via?: unknown; sha256?: unknown; fallback_chat?: unknown; fallback_group?: unknown; fallback_console?: unknown } | null = parseOutboxRow(ln, pos, file);
          const send = await sendIfAllowed(out, meta.chat_id, toChat, react);
          if (!send) { noteHeld(file, pos, s); break; }
          if (out && (out.request_id !== undefined || out.request_hash !== undefined)) {
            if (!(typeof out.console === "string" && consoleInboxPath(root, out.console) && typeof out.request_id === "string" && /^[a-f0-9]{64}-[0-9]+$/.test(out.request_id)
                && typeof out.request_hash === "string" && /^[a-f0-9]{64}$/.test(out.request_hash) && typeof out.text === "string")) {
              blocked = true;
              logRedacted("[poller] owed row needs reconciliation at byte " + pos + " of " + file);
              pos += bytes;
              continue;
            }
            const retryPath = file + ".retry-" + out.request_id;
            if (!await sendOwedPart(root, meta.chat_id, out as OwedOut, retryPath, receipt, receivedThisPass, send, react)) blocked = true;
            pos += bytes;
            if (!blocked) await atomicWrite(curFile, String(pos));
            continue;
          }
          const sentPath = file + '.sent-' + pos;
          const sentHash = createHash('sha256').update(ln).digest('hex');
          const alreadySent = await readFile(sentPath, 'utf8').catch((e: NodeJS.ErrnoException) => { if (e.code === 'ENOENT') return ''; throw e; });
          if (alreadySent && alreadySent !== sentHash) {
            blocked = true;
            logRedacted('[poller] outbox completion needs reconciliation ' + sentPath);
            pos += bytes;
            continue;
          }
          if (!alreadySent) {
          if (out && typeof out.document_path === "string") {
            if (typeof out.text === "string" && out.text) await send(meta.chat_id, out.text, out.reply_to_message_id, out.markup);
            const tagged = out.via === SEND_FILE_VIA && typeof out.sha256 === "string";
            const refusal = tagged ? null : untaggedPageRefusal(out.document_path);
            if (refusal) await send(meta.chat_id, refusal);
            else {
              const signCopy = tagged && out.kind === SIGN_COPY_KIND && meta.chat_id < 0 && s === `group_${meta.chat_id}`;
              const ok = (signCopy || (!s.startsWith("group_") && meta.chat_id > 0)) && sendDoc ? await sendDoc(meta.chat_id, out.document_path, typeof out.caption === "string" ? out.caption : undefined, tagged ? out.sha256 : undefined, signCopy) : false;
              if (!ok) await send(meta.chat_id, `⚠️ couldn't send the file ${basename(out.document_path)} — it may be outside the send folder, missing, over 50 MB, changed since send-file queued it, sent from a group, or refused by Telegram.`);
            }
          } else if (out) {
            const messageId = await sendRerouted(root, meta.chat_id, out, send, sleep, react);
            if (typeof messageId === "number") await rememberSent(root, meta.chat_id, messageId, { console: out.console, kind: typeof out.kind === "string" ? out.kind : undefined, text: out.text ?? "" });
            await queueGroupFallback(root, out, messageId, react);
            if (typeof messageId !== "number") await monitorInstead(root, meta.chat_id, out);
          }
          if (blocked) await atomicWrite(sentPath, sentHash);
          }
        }
        pos += bytes;
        if (!blocked) {
          await atomicWrite(curFile, String(pos));
          if (ln.trim()) await unlink(file + '.sent-' + rowStart).catch((e: NodeJS.ErrnoException) => { if (e.code !== 'ENOENT') throw e; });
        }
      }
    } catch (e) { logRedacted("[poller] flush failed for " + s + ": " + e); continue; }
  }
}

export async function reconcile(root: string, isAlive: (pid: number) => boolean): Promise<void> {
  const dir = join(root, "sessions");
  let names: string[] = [];
  try { names = await readdir(dir); } catch { return; }
  for (const s of names) {
    const m = await readMeta(root, s);
    if (m && m.status === "running" && (m.last_run_pid == null || !isAlive(m.last_run_pid))) {
      await writeMeta(root, s, { ...m, status: "idle", last_run_pid: null });
    }
  }
}

export async function handleBatch(
  fresh: Inbound[],
  handle: (rec: Inbound) => Promise<void>,
  onDrop?: (rec: Inbound, err: unknown) => void,
  ack?: (index: number) => Promise<void>,
): Promise<void> {
  for (const [idx, rec] of fresh.entries()) {
    try {
      if (typeof rec === "object" && rec !== null) await handle(rec);
    } catch (e) {
      logRedacted(`[poller] handleInbound failed for update ${rec.update_id} chat ${redactChatId(rec.chat_id)} — record dropped, batch continues: ${e}`);
      if (onDrop) {
        try {
          const r: unknown = onDrop(rec, e);
          if (r && typeof (r as Promise<unknown>).catch === "function") {
            (r as Promise<unknown>).catch((e2) =>
              console.error(`[poller] drop notice rejected for update ${rec.update_id}: ${e2}`));
          }
        } catch (e2) { console.error(`[poller] drop notice could not be raised for update ${rec.update_id}: ${e2}`); }
      }
    }
    if (ack) {
      try { await ack(idx); }
      catch (e) { console.error(`[poller] inbound cursor ack failed after update ${rec.update_id} — record will be re-delivered and deduped: ${e}`); }
    }
  }
}

export async function ingestBatch(root: string, handle: (rec: Inbound) => Promise<void>, onDrop?: (rec: Inbound, err: unknown) => void, onCursorReset?: OnCursorReset): Promise<void> {
  const cursorFile = join(root, "inbound.jsonl.cursor");
  const { records, ends, start, consumed } = await peekNewLines<Inbound>(join(root, "inbound.jsonl"), cursorFile, onCursorReset);
  await handleBatch(records, handle, onDrop, (i) => commitCursorPos(cursorFile, ends[i]));
  if (consumed > (ends.length ? ends[ends.length - 1] : start)) await commitCursorPos(cursorFile, consumed);
}

export function guarded(task: () => Promise<void>): () => void {
  let inFlight = false;
  return () => {
    if (inFlight) return;
    inFlight = true;
    task().catch((e) => { console.error("[poller] guarded task failed: " + e); }).finally(() => { inFlight = false; });
  };
}

export function makeDrain(task: () => Promise<void>): { kick: () => Promise<void>; busy: () => boolean } {
  let busy = false, again = false, current = Promise.resolve();
  const run = async () => {
    do {
      again = false;
      try { await task(); } catch (e) { logRedacted("[poller] inbound drain failed: " + e); }
    } while (again);
    busy = false;
  };
  return {
    kick: () => { if (busy) again = true; else { busy = true; current = run(); } return current; },
    busy: () => busy,
  };
}

export async function deliverAllPending(root: string, runFn: (session: string) => Promise<unknown>, now: Date, sessions: () => Promise<string[]>, isHeld: (s: string) => boolean = () => false): Promise<void> {
  for (const s of await sessions()) {
    const m = await readMeta(root, s);
    if (!m) continue;
    if (m.status === "capped" && !isRetryDue(m, now)) continue;
    if (m.status === "failed") continue;
    if (isHeld(s)) continue;
    await runFn(s);
  }
}

export function isRetryDue(meta: Meta, now: Date): boolean {
  return meta.status === "capped" && !!meta.retry_at && new Date(meta.retry_at).getTime() <= now.getTime();
}

const isAlive = (pid: number) => { try { process.kill(pid, 0); return true; } catch { return false; } };

export async function peekPending(root: string, session: string): Promise<{ count: number; nextPos: number }> {
  const sd = sessionDir(root, session);
  const inbox = join(sd, "inbox.jsonl");
  const curFile = inbox + ".consumed";
  const pendingFile = join(sd, "inbox.pending.jsonl");
  let start = 0; try { start = Number(await readFile(curFile, "utf8")) || 0; } catch {}
  let buf = ""; try { buf = await readFile(inbox, "utf8"); } catch { await atomicWrite(pendingFile, ""); return { count: 0, nextPos: start }; }
  if (start >= Buffer.byteLength(buf, "utf8")) { await atomicWrite(pendingFile, ""); return { count: 0, nextPos: start }; }
  const slice = Buffer.from(buf, "utf8").subarray(start).toString("utf8");
  const lastNl = slice.lastIndexOf("\n");
  if (lastNl < 0) { await atomicWrite(pendingFile, ""); return { count: 0, nextPos: start }; }
  const complete = slice.slice(0, lastNl);
  const nextPos = start + Buffer.byteLength(complete + "\n", "utf8");
  const lines = complete.split("\n").filter((l) => l.trim());
  await atomicWrite(pendingFile, lines.join("\n") + (lines.length ? "\n" : ""));
  return { count: lines.length, nextPos };
}

const READ_ALONG_LINES = 100;
/** Nobody may be answered yet: the lines wait for the owner's next question, the newest ones only. */
async function keepReadAlong(root: string, session: string, count: number, nextPos: number): Promise<void> {
  if (count <= 2 * READ_ALONG_LINES) return;
  const lines = (await readFile(join(sessionDir(root, session), "inbox.pending.jsonl"), "utf8")).split("\n").filter((l) => l.trim());
  await commitPending(root, session, nextPos - Buffer.byteLength(lines.slice(-READ_ALONG_LINES).join("\n") + "\n", "utf8"));
}

export async function commitPending(root: string, session: string, nextPos: number): Promise<void> {
  await atomicWrite(join(sessionDir(root, session), "inbox.jsonl.consumed"), String(nextPos));
}

const FAILED_RUN: RunResult = { code: -1, capped: false, blocked: false, pid: -1 };
export function withDeadline(p: Promise<RunResult>, ms: number): Promise<RunResult> {
  return new Promise((resolve) => {
    const t = setTimeout(() => resolve(FAILED_RUN), ms);
    p.then((r) => { clearTimeout(t); resolve(r); },
           (e) => { clearTimeout(t); console.error("[poller] run rejected: " + e); resolve(FAILED_RUN); });
  });
}

const RUN_DEADLINE_MS = Number(process.env.RUN_TIMEOUT_MS ?? 30 * 60 * 1000) + 60 * 1000;

export type NotifyKind = "cap" | "transient" | "giveup" | "blocked" | "stopped" | "no-model";
export type NotifyFn = (session: string, retryAt: string, kind: NotifyKind) => Promise<void>;
export function noticeText(kind: NotifyKind, when: string, maxRetries: number): string {
  switch (kind) {
    case "giveup":    return `❌ gave up after ${maxRetries} failed runs — your message is still queued. Reply here to retry, or handle it from the terminal (see run.log in the session dir).`;
    case "blocked":   return `⛔ a reply was blocked by the content-filter policy (this is NOT a usage cap). Retrying won't help — the same output is blocked each time. Your message is still queued; investigate from the terminal (see run.log in the session dir).`;
    case "stopped":   return `🛑 stopped by operator — the queued work for this session was dropped.`;
    case "cap":       return `⏳ hit the usage cap — your message is queued, retrying ~${when}.`;
    case "transient": return `⏳ a run failed transiently (e.g. server overload) — your message is queued, retrying ~${when}. This is NOT a usage cap.`;
    case "no-model":  return `⏳ the run did not start: the router named no model — your message is queued, retrying ~${when}. See run.log in the session dir.`;
    default:          return ((_: never) => { throw new Error(`unhandled notify kind: ${String(_)}`); })(kind);
  }
}
const MAX_RETRIES = Number(process.env.TELEGRAM_MAX_RETRIES ?? 3);
export type VaultForFn = (chatId: number) => string | null;
export type CwdForFn = (chatId: number) => string | null;

export function hasReadOnlyFloor(cwd: string): boolean {
  let parsed: any;
  try { parsed = JSON.parse(readFileSync(join(cwd, ".claude", "settings.json"), "utf8")); }
  catch { return false; }
  const pre = parsed?.hooks?.PreToolUse;
  if (!Array.isArray(pre) || pre.length === 0) return false;
  for (const entry of pre) {
    const matcher = entry?.matcher;
    const isWildcardMatcher = matcher === "*" || matcher === "**";
    if (typeof matcher === "string" && matcher && !isWildcardMatcher && !/\bBash\b/.test(matcher)) continue;
    for (const h of (Array.isArray(entry?.hooks) ? entry.hooks : [])) {
      if (h?.type !== "command" || typeof h?.command !== "string") continue;
      const script = h.command.split(/\s+/).find((t: string) => /\.(py|sh|mjs|cjs|js|ts)$/.test(t));
      if (script && existsSync(isAbsolute(script) ? script : join(cwd, script))) return true;
    }
  }
  return false;
}
const TELEGRAM_PROFILE = "telegram";

type PluginProfilesModule = typeof import("../lanes/plugin-profiles.mjs");
const pluginProfilesModuleCache = new Map<string, Promise<PluginProfilesModule>>();
const pluginProfilesTempDirs = new Map<string, string>();
let pluginProfilesExitHook = false;
export function removePluginProfilesTempDirs(): void {
  for (const dir of pluginProfilesTempDirs.values()) {
    try { rmSync(dir, { recursive: true, force: true }); } catch (err) { console.error(`[poller] could not remove ${dir}: ${err}`); }
  }
  pluginProfilesTempDirs.clear();
  pluginProfilesModuleCache.clear();
}
function removePluginProfilesTempDirsOnExit(): void {
  if (pluginProfilesExitHook) return;
  pluginProfilesExitHook = true;
  process.once("exit", removePluginProfilesTempDirs);
  process.once("SIGTERM", () => process.exit(143));
  process.once("SIGINT", () => process.exit(130));
}
const PLUGIN_PROFILES_LAZY_GRAPH = ["skill-listing.mjs", "role-requires.mjs", "skill-cost.mjs", "../lib/is-main.mjs"];
export async function loadPluginProfilesModule(modulePath: string = join(REPO_ROOT, "scripts", "lanes", "plugin-profiles.mjs")): Promise<PluginProfilesModule> {
  const mtimeMs = (await stat(modulePath)).mtimeMs;
  const siblings: [string, number][] = [];
  for (const name of PLUGIN_PROFILES_LAZY_GRAPH) {
    const st = await stat(join(dirname(modulePath), name)).catch(() => null);
    if (st) siblings.push([name, st.mtimeMs]);
  }
  const cacheKey = `${modulePath}@${mtimeMs}` + siblings.map(([n, m]) => `+${n}@${m}`).join("");
  let cached = pluginProfilesModuleCache.get(cacheKey);
  if (!cached) {
    cached = (async () => {
      const wanted = process.env.TMPDIR || process.env.HIMMEL_TMP_ROOT || join(homedir(), "himmel_tmp");
      const tmpRoot = await mkdir(wanted, { recursive: true, mode: 0o700 }).then(() => wanted, () => tmpdir());
      const dir = await mkdtemp(join(tmpRoot, "plugin-profiles-cachebust-"));
      pluginProfilesTempDirs.set(cacheKey, dir);
      removePluginProfilesTempDirsOnExit();
      const lanes = join(dir, "lanes");
      const dest = join(lanes, `plugin-profiles.${mtimeMs}.mjs`);
      await mkdir(lanes);
      await copyFile(modulePath, dest);
      for (const [name] of siblings) {
        const to = join(lanes, name);
        await mkdir(dirname(to), { recursive: true });
        await copyFile(join(dirname(modulePath), name), to);
      }
      return import(pathToFileURL(dest).href) as Promise<PluginProfilesModule>;
    })().catch((err) => {
      pluginProfilesModuleCache.delete(cacheKey);
      const dir = pluginProfilesTempDirs.get(cacheKey);
      pluginProfilesTempDirs.delete(cacheKey);
      if (dir) void rm(dir, { recursive: true, force: true });
      throw err;
    });
    pluginProfilesModuleCache.set(cacheKey, cached);
    void cached.then(() => {
      for (const [key, dir] of pluginProfilesTempDirs) {
        if (key === cacheKey || !key.startsWith(`${modulePath}@`)) continue;
        pluginProfilesTempDirs.delete(key);
        pluginProfilesModuleCache.delete(key);
        void rm(dir, { recursive: true, force: true });
      }
    });
  }
  return cached;
}

async function resolveTelegramMcpConfig(cwd: string, lanesDir: string): Promise<string | undefined> {
  const { loadRegistry, validateRegistry, mcpServersForProfile, collectMcpServerDefs } = await loadPluginProfilesModule(join(lanesDir, "plugin-profiles.mjs"));
  const registry = loadRegistry(join(lanesDir, "plugin-profiles.json"));
  const errors = validateRegistry(registry);
  if (errors.length) throw new Error(`plugin-profiles: registry invalid:\n  - ${errors.join("\n  - ")}`);
  const names = mcpServersForProfile(registry, TELEGRAM_PROFILE);
  if (names === undefined) return undefined;
  const cfg = collectMcpServerDefs(names, {
    homeConfigPath: join(homedir(), ".claude.json"),
    repoMcpPath: join(cwd, ".mcp.json"),
    marketplaceDir: join(REPO_ROOT, "marketplace", "plugins"),
  });
  return JSON.stringify(cfg);
}

async function resolveTelegramProfileSettings(cwd: string, lanesDir: string): Promise<string | undefined> {
  const mod = await loadPluginProfilesModule(join(lanesDir, "plugin-profiles.mjs"));
  await mod.loadListingLib();
  const configDir = process.env.CLAUDE_CONFIG_DIR || join(homedir(), ".claude");
  const settings = mod.resolveProfileByName(TELEGRAM_PROFILE, {
    installed: mod.readEnabledPluginIds(homedir(), cwd, process.env.CLAUDE_CONFIG_DIR),
    skillEntries: scanSkillCosts({ cwd, configDir }).entries,
    configDir, cwd,
  }, join(lanesDir, "plugin-profiles.json"));
  return settings === null ? undefined : JSON.stringify(settings);
}

export type ProfileRunDeps = { profileOf?: (chat: number | null) => Profile | null; preflight?: () => Promise<string>; project?: () => BotProject; othersMayAsk?: () => boolean };
type ProfileRun = { profile: Profile | null; memory?: boolean; skip: boolean; ctx?: PromptContext; outboxBefore: number; startedAt: number; inTurns: Turn[]; operatorWords: string[] };

async function prepareProfileRun(root: string, sd: string, session: string, chat: number | null, deps: ProfileRunDeps): Promise<ProfileRun> {
  const found = deps.profileOf?.(chat) ?? null;
  const outboxBefore = await stat(join(sd, "outbox.jsonl")).then((s) => s.size, () => 0);
  const base = { outboxBefore, startedAt: Date.now(), inTurns: [], operatorWords: [] };
  if (found && found.handler !== "run") return { ...base, profile: null, skip: true };
  if (!found && isTicketKey(session)) return { ...base, profile: null, skip: false };
  await archiveOldContext(root, sd, session);
  const lines = (await readFile(join(sd, "inbox.pending.jsonl"), "utf8").catch(() => "")).split("\n").flatMap((l) => {
    try { const o = JSON.parse(l); return typeof o.text === "string" ? [o as { text: string; operator?: boolean }] : []; } catch { return []; }
  });
  const block = await contextBlock(sd, found ?? { turns: UNPROFILED_TURNS });
  return {
    ...base, profile: found, memory: !found, skip: false,
    ctx: { profile: found?.name ?? "unprofiled", rules: found?.rules ?? [], ...block, ...(found?.forward ? { forward: forwardPath(sd) } : {}) },
    inTurns: lines.map((l) => ({ who: "in" as const, text: l.text })),
    operatorWords: lines.filter((l) => l.operator === true).map((l) => l.text),
  };
}

const BANK_HELD = new Set(["SKIPPED-BANK", "SKIPPED-FLEET"]);
async function profileRunGate(pr: ProfileRun, deps: ProfileRunDeps): Promise<RunResult | null> {
  if (pr.skip) return { code: 0, capped: false, pid: 0, tail: "this chat's profile runs no model" };
  const verdict = deps.preflight ? await deps.preflight() : "PROCEED";
  return BANK_HELD.has(verdict) ? { code: 1, capped: true, pid: 0, tail: `usage preflight: ${verdict}; the run waits` } : null;
}

async function runReplies(root: string, sd: string, chat: number | null, pr: ProfileRun): Promise<Turn[]> {
  const file = join(sd, "outbox.jsonl");
  const size = await stat(file).then((s) => s.size, () => 0);
  const texts = size >= pr.outboxBefore
    ? (await readFile(file).catch(() => Buffer.alloc(0))).subarray(pr.outboxBefore).toString("utf8").split("\n").flatMap((l) => { try { const o = JSON.parse(l); return typeof o.text === "string" && o.text ? [o.text as string] : []; } catch { return []; } })
    : chat === null ? [] : (await sentSince(root, chat, pr.startedAt)).map((r) => r.text);
  return texts.map((text) => ({ who: "out" as const, text }));
}

async function finishProfileRun(root: string, sd: string, chat: number | null, pr: ProfileRun, ok: boolean): Promise<void> {
  if (!pr.profile) {
    if (!pr.memory || !ok) return;
    await recordTurns(sd, [...pr.inTurns, ...await runReplies(root, sd, chat, pr)], UNPROFILED_TURNS);
    await capNote(sd);
    return;
  }
  const forwards = pr.profile.forward ? await takeForwards(sd) : [];
  if (!ok) return;
  await recordTurns(sd, [...pr.inTurns, ...await runReplies(root, sd, chat, pr)], pr.profile.turns);
  await capNote(sd);
  const op = operatorChatId(await loadAccess().catch(() => null));
  if (!forwards.length || chat === null || op === null || !pr.operatorWords.length) return;
  const why = forwards.map((f) => f.why).filter(Boolean).join("; ");
  await toDefaultChief(root, readRoutes().defaultChief, { from: op, chat_id: chat }, `[front-desk, not operator] ${pr.operatorWords.join("\n")}${why ? `\n(front desk: ${why})` : ""}`, (c, t, n) => replyViaOutbox(root, c, t, n));
}

export const usagePreflight = async (): Promise<string> => {
  const p = Bun.spawn([BASH_BIN, join(REPO_ROOT, "scripts", "lib", "usage-preflight.sh")], { stdin: "ignore", stdout: "pipe", stderr: "ignore" });
  const timer = setTimeout(() => p.kill(), 60_000);
  const out = await new Response(p.stdout).text().finally(() => clearTimeout(timer));
  await p.exited;
  return out.trim().split("\n").at(-1)?.trim() || "PROCEED";
};

function runTarget(session: string, parked: Awaited<ReturnType<typeof readMeta>>, repoCwd: string, vaultFor?: VaultForFn, cwdFor?: CwdForFn, access?: Access | null) {
  const vault = (vaultFor && parked ? vaultFor(parked.chat_id) : null) || null;
  const configuredCwd = (cwdFor && parked ? cwdFor(parked.chat_id) : null) || null;
  const groupPolicy = access?.groups?.[String(parked?.chat_id)];
  const cwdRejected = !!cwdFor && !configuredCwd && Object.prototype.hasOwnProperty.call(groupPolicy ?? {}, "cwd");
  const routeRefused = cwdRejected || (!!configuredCwd && !hasReadOnlyFloor(configuredCwd));
  if (routeRefused) logRedacted(`[poller] cwd route REFUSED for ${session}: ${cwdRejected ? `${JSON.stringify(groupPolicy?.cwd)} is not an absolute path` : `'${configuredCwd}' has no verifiable read-only floor (a .claude/settings.json registering a PreToolUse hook whose script exists)`} — the route is dropped and the session runs in the himmel checkout with no bypass (check the access.json cwd path)`);
  const routedCwd = routeRefused ? null : configuredCwd;
  let sessionCwd: string, permissionMode: PermissionMode | undefined,
      extraEnv: Record<string, string> | undefined, filingVault: string | null;
  if (routedCwd) {
    sessionCwd = routedCwd;
    permissionMode = "dontAsk";
    extraEnv = { HERMES_BOUNDED_RUN: "1", GGS_ROLE: "readonly" };
    filingVault = null;
  } else if (routeRefused) {
    sessionCwd = repoCwd;
    permissionMode = undefined;
    extraEnv = undefined;
    filingVault = null;
  } else {
    sessionCwd = vault ?? repoCwd;
    permissionMode = vault ? "dontAsk" : undefined;
    extraEnv = undefined;
    filingVault = vault;
  }
  return { sessionCwd, permissionMode, extraEnv, filingVault, routedCwd };
}

function privateProject(session: string, chat: number | null, legacy: boolean, access: Access | null | undefined, read?: () => BotProject): BotProject {
  const found = chat !== null && chat === operatorChatId(access) && !isTicketKey(session) ? read?.() : undefined;
  const project = found?.path && legacy ? { path: null, problem: "this chat is listed in telegram.bridgeLegacyChats, where nothing keeps the project read-only" } : found;
  if (project?.problem) logRedacted(`[poller] telegram.project not used for ${session}: ${project.problem}`);
  return project ?? { path: null, problem: null };
}

export function makeRunFn(root: string, repoCwd: string, runImpl: (prompt: string, cwd: string, permissionMode?: PermissionMode, lane?: undefined, modelOverride?: string, settings?: string, observe?: RunObserver, extraEnv?: Record<string, string>, mcpConfig?: string, bridgeSpawn?: BridgeSpawn) => Promise<RunResult> = runSession, deadlineMs: number = RUN_DEADLINE_MS, notify?: NotifyFn, maxRetries: number = MAX_RETRIES, vaultFor?: VaultForFn, isHeld: (s: string) => boolean = () => false, cwdFor?: CwdForFn, lanesDir: string = join(REPO_ROOT, "scripts", "lanes"), access?: Access | null, legacyFor: (chat: number | null) => boolean = isLegacyBridgeChat, profileRun: ProfileRunDeps = {}): RunFn {
  const retryAt = () => new Date(Date.now() + RETRY_MS).toISOString();
  const noticed = new Set<string>();
  const safeNotify = async (session: string, retryAtIso: string, kind: NotifyKind) => {
    if (!notify) return;
    try { await notify(session, retryAtIso, kind); }
    catch (e) { logRedacted("[poller] " + kind + " notify failed for " + session + ": " + e); }
  };
  const pendingHas = async (sd: string, mark: "operator" | "owner", skip: number): Promise<boolean> => {
    const pending = await readFile(join(sd, "inbox.pending.jsonl"), "utf8");
    return pending.split("\n").filter((l) => l.trim()).slice(skip).some((l) => { try { return JSON.parse(l)[mark] === true; } catch { return false; } });
  };
  const onlyOwnerAsks = () => !(profileRun.othersMayAsk ?? EVERYBODY_ASKS.othersMayAsk)();
  const somebodyMayAsk = async (sd: string, isTicket: boolean, skip: number): Promise<boolean> =>
    (!isTicket || await pendingHas(sd, "operator", skip)) && (!onlyOwnerAsks() || await pendingHas(sd, "owner", skip));
  const pendingAllOperator = async (sd: string): Promise<boolean> => {
    const lines = (await readFile(join(sd, "inbox.pending.jsonl"), "utf8")).split("\n").filter((l) => l.trim());
    return lines.length > 0 && lines.every((l) => { try { return JSON.parse(l).operator === true; } catch { return false; } });
  };
  const runOnce = async (session: string, modelOverride?: ModelOverride): Promise<void> => {
    if (lockedNow(root)) return;
    const sd = sessionDir(root, session);
    const parked = await readMeta(root, session);
    if (parked?.status === "failed") {
      if (existsSync(join(sd, "stop"))) {
        await unlink(join(sd, "stop")).catch(() => {});
        await commitPending(root, session, (await peekPending(root, session)).nextPos);
      }
      return;
    }
    const { count, nextPos } = await peekPending(root, session);
    if (count === 0) {
      const inbox = join(sd, "inbox.jsonl");
      await truncateFullyConsumed(inbox, inbox + ".consumed");
      await unlink(join(sd, "stop")).catch(() => {});
      return;
    }
    const settleStopped = async () => {
      await unlink(join(sd, "stop")).catch(() => {});
      await commitPending(root, session, (await peekPending(root, session)).nextPos);
      const m = await readMeta(root, session);
      if (m) await writeMeta(root, session, { ...m, status: "idle", retry_at: null, fail_count: null });
      noticed.delete(session);
      await safeNotify(session, "", "stopped");
    };
    if (existsSync(join(sd, "stop"))) { await settleStopped(); return; }
    const isTicket = isTicketKey(session);
    if (!(await somebodyMayAsk(sd, isTicket, 0))) { await keepReadAlong(root, session, count, nextPos); return; }
    const chat = parked?.chat_id ?? null;
    const legacy = legacyFor(chat);
    const project = privateProject(session, chat, legacy, access, profileRun.project);
    const { sessionCwd, permissionMode, extraEnv, filingVault, routedCwd } = project.path
      ? { sessionCwd: project.path, permissionMode: "dontAsk" as const, extraEnv: undefined, filingVault: null, routedCwd: project.path }
      : runTarget(session, parked, repoCwd, vaultFor, cwdFor, access);
    const paths: BusPaths = { inbox: join(sd, "inbox.pending.jsonl"), outbox: join(sd, "outbox.jsonl"), context: join(sd, "context.md"), cwd: repoCwd, sessionCwd };
    const settings = await resolveTelegramProfileSettings(sessionCwd, lanesDir);
    const mcpConfig = await resolveTelegramMcpConfig(repoCwd, lanesDir);
    const pr = await prepareProfileRun(root, sd, session, chat, profileRun);
    const spawnMode = legacy && permissionMode === "dontAsk" ? "bypassPermissions" : permissionMode;
    if (lockedNow(root)) return;
    let lockedAtSpawn = false;
    let stoppedAtSpawn = false;
    const cancelReason = () => {
      if (existsSync(join(sd, "stop"))) { stoppedAtSpawn = true; return "stopped by operator"; }
      if (lockedNow(root)) { lockedAtSpawn = true; return "locked, reset at the station"; }
    };
    const res = await runAndSettle(root, session, async () => {
      if (existsSync(join(sd, "stop"))) { stoppedAtSpawn = true; return Promise.resolve({ code: 0, capped: false, pid: 0, tail: "stopped by operator" }); }
      if (lockedNow(root)) { lockedAtSpawn = true; return Promise.resolve({ code: 0, capped: false, pid: 0, tail: "locked, reset at the station" }); }
      const held = await profileRunGate(pr, profileRun);
      if (held) return held;
      const releaseWrite = !botName() && chat !== null && chat === operatorChatId(access) && await pendingAllOperator(sd);
      if (lockedNow(root)) { lockedAtSpawn = true; return { code: 0, capped: false, pid: 0, tail: "locked, reset at the station" }; }
      const bridgeSpawn: BridgeSpawn = { session, chat, routed: !!routedCwd, releaseWrite, legacy, profile: pr.profile ?? undefined };
      return withDeadline(runImpl(buildPrompt(session, paths, filingVault, !!routedCwd, parked?.chat_id, pr.ctx, project.problem, onlyOwnerAsks()), sessionCwd, spawnMode, undefined, modelOverride, settings, { cancelReason }, { ...(extraEnv ?? {}), HIMMEL_BRIDGE_CHAT: String(chat ?? ""), ...(legacy ? { HIMMEL_BRIDGE_LEGACY: "1" } : {}) }, mcpConfig, bridgeSpawn), deadlineMs);
    }, undefined, retryAt);
    const logHead = `[${new Date().toISOString()}] session=${session} code=${res.code} capped=${res.capped} blocked=${res.blocked ?? false} pid=${res.pid}\n`;
    await atomicWrite(join(sd, "run.log"), logHead + (res.tail ?? "(no output captured — run hung or was killed at the deadline)") + "\n");
    await finishProfileRun(root, sd, chat, pr, res.code === 0 && !res.capped && !stoppedAtSpawn && !lockedAtSpawn);
    if (stoppedAtSpawn) { await settleStopped(); return; }
    if (lockedAtSpawn) {
      noticed.delete(session);
      logRedacted(`[poller] lockdown arrived before spawn for ${session}; no agent ran, pending left queued`);
      return;
    }
    if (res.blocked) {
      noticed.delete(session);
      await safeNotify(session, "", "blocked");
      return;
    }
    if (res.code === 0 && !res.capped) {
      noticed.delete(session);
      const m = await readMeta(root, session);
      if (m?.fail_count) await writeMeta(root, session, { ...m, fail_count: null });
      await commitPending(root, session, nextPos);
      if (!isHeld(session)) await runOnce(session);
      return;
    }
    const m = await readMeta(root, session);
    if (!m) return;
    const fails = (m.fail_count ?? 0) + 1;
    if (fails >= maxRetries) {
      const again = await peekPending(root, session);
      if (again.count > count && await somebodyMayAsk(sd, isTicket, count)) {
        await writeMeta(root, session, { ...m, status: "idle", fail_count: null });
        noticed.delete(session);
        return;
      }
      await writeMeta(root, session, { ...m, status: "failed", fail_count: fails, retry_at: null });
      noticed.delete(session);
      await safeNotify(session, "", "giveup");
    } else {
      await writeMeta(root, session, { ...m, fail_count: fails });
      if (!noticed.has(session)) {
        noticed.add(session);
        await safeNotify(session, m.retry_at ?? "", res.capped ? "cap" : res.tail === NO_MODEL ? "no-model" : "transient");
      }
    }
  };
  return runOnce;
}

export async function signalTyping(root: string, isInFlight: (s: string) => boolean, sessions: () => Promise<string[]>, action: (chat_id: number) => Promise<void>): Promise<void> {
  for (const s of await sessions()) {
    if (!isInFlight(s)) continue;
    const m = await readMeta(root, s);
    if (m) { try { await action(m.chat_id); } catch {} }
  }
}

export type Dispatcher = ((session: string, modelOverride?: ModelOverride) => Promise<boolean>)
  & { inFlightCount: () => number; isInFlight: (s: string) => boolean };
export const DISPATCH_FAIL_ALERT_AFTER = 5;
export type RepeatedFailureAlert = (session: string, error: string, count: number) => Promise<void> | void;
export function makeDispatcher(runFn: RunFn, cap: number = positiveEnvInt(process.env.TELEGRAM_MAX_CONCURRENT_RUNS, 2), onRepeatedFailure?: RepeatedFailureAlert, alertAfter: number = DISPATCH_FAIL_ALERT_AFTER): Dispatcher {
  const inFlight = new Set<string>();
  const streaks = new Map<string, { error: string; count: number; alerted: boolean }>();
  const dispatch = (async (session: string, modelOverride?: ModelOverride): Promise<boolean> => {
    if (inFlight.has(session)) return false;
    if (inFlight.size >= cap) return false;
    inFlight.add(session);
    runFn(session, modelOverride)
      .then(() => { streaks.delete(session); })
      .catch(async (e) => {
        logRedacted("[poller] dispatched run failed for " + session + ": " + e);
        const error = String(e);
        const prev = streaks.get(session);
        const same = prev?.error === error;
        const streak = { error, count: same ? prev.count + 1 : 1, alerted: same ? prev.alerted : false };
        streaks.set(session, streak);
        if (streak.count < alertAfter || streak.alerted || !onRepeatedFailure) return;
        try { await onRepeatedFailure(session, error, streak.count); streak.alerted = true; }
        catch (alertErr) { logRedacted("[poller] repeated-failure alert failed for " + session + ": " + alertErr); }
      })
      .finally(() => { inFlight.delete(session); });
    return true;
  }) as Dispatcher;
  dispatch.inFlightCount = () => inFlight.size;
  dispatch.isInFlight = (s: string) => inFlight.has(s);
  return dispatch;
}

export type BurstCoalescer = ((session: string, modelOverride?: ModelOverride) => Promise<void>) & {
  isHolding: (s: string) => boolean;
  holdingCount: () => number;
  flushDue: (nowMs: number) => Promise<void>;
};

function positiveEnvMs(raw: string | undefined, fallback: number): number {
  if (raw === undefined || raw.trim() === "") return fallback;
  const n = Number(raw);
  return Number.isFinite(n) && n >= 0 ? n : fallback;
}

const MAX_CONCURRENT_RUNS = 64;
function positiveEnvInt(raw: string | undefined, fallback: number): number {
  if (raw === undefined) return fallback;
  const t = raw.trim();
  if (!/^[0-9]+$/.test(t)) return fallback;
  const n = Number(t);
  return n >= 1 && n <= MAX_CONCURRENT_RUNS ? n : fallback;
}

const MAX_INTERVAL_MS = 2_147_483_647;
export function intervalEnvMs(raw: string | undefined, fallback: number): number {
  const ms = positiveEnvMs(raw, fallback);
  return Number.isInteger(ms) && ms >= 1 && ms <= MAX_INTERVAL_MS ? ms : fallback;
}

const MAX_WINDOW_MS = 600_000;
export function windowEnvMs(raw: string | undefined, fallback: number): number {
  const ms = positiveEnvMs(raw, fallback);
  return Number.isInteger(ms) && ms >= 0 && ms <= MAX_WINDOW_MS ? ms : fallback;
}

export function makeBurstCoalescer(
  dispatch: (session: string, modelOverride?: ModelOverride) => Promise<boolean | void>,
  opts: { quietMs?: number; maxHoldMs?: number; now?: () => number } = {},
): BurstCoalescer {
  const quietMs = opts.quietMs ?? windowEnvMs(process.env.TELEGRAM_BATCH_QUIET_MS, 4000);
  const maxHoldMs = opts.maxHoldMs ?? windowEnvMs(process.env.TELEGRAM_BATCH_MAX_HOLD_MS, 30000);
  const nowFn = opts.now ?? (() => Date.now());
  type Hold = { firstAt: number; lastAt: number; model?: ModelOverride };
  const holds = new Map<string, Hold>();

  const request = (async (session: string, modelOverride?: ModelOverride): Promise<void> => {
    if (quietMs <= 0) { await dispatch(session, modelOverride); return; }
    const t = nowFn();
    const cur = holds.get(session);
    if (cur) {
      cur.lastAt = t;
      if (modelOverride) cur.model = modelOverride;
    } else {
      holds.set(session, { firstAt: t, lastAt: t, model: modelOverride });
    }
  }) as BurstCoalescer;

  request.isHolding = (s: string) => holds.has(s);
  request.holdingCount = () => holds.size;
  request.flushDue = async (nowMs: number): Promise<void> => {
    for (const [session, h] of [...holds.entries()]) {
      const quietElapsed = nowMs - h.lastAt >= quietMs;
      const cappedOut = nowMs - h.firstAt >= maxHoldMs;
      if (!quietElapsed && !cappedOut) continue;
      holds.delete(session);
      try {
        if (await dispatch(session, h.model) === false) {
          const cur = holds.get(session);
          if (!cur) {
            holds.set(session, h);
          } else {
            cur.firstAt = Math.min(cur.firstAt, h.firstAt);
            cur.lastAt = Math.max(cur.lastAt, h.lastAt);
            cur.model ??= h.model;
          }
        }
      } catch (e) {
        logRedacted(`[poller] burst flush failed for ${session}: ${e}`);
      }
    }
  };
  return request;
}

export async function sweepStuckRunning(root: string, isInFlight: (s: string) => boolean, sessions: () => Promise<string[]>): Promise<void> {
  for (const s of await sessions()) {
    if (isInFlight(s)) continue;
    const m = await readMeta(root, s);
    if (m && m.status === "running") await writeMeta(root, s, { ...m, status: "idle", last_run_pid: null });
  }
}

export function resolveRetentionMs(raw: string | undefined): number {
  const n = Number(raw);
  return Number.isFinite(n) && n > 0 ? n : 7 * 24 * 60 * 60 * 1000;
}
export const ATTACHMENT_RETENTION_MS = resolveRetentionMs(process.env.TELEGRAM_ATTACHMENT_RETENTION_MS);

export async function sweepAttachments(dir: string, maxAgeMs: number = ATTACHMENT_RETENTION_MS): Promise<number> {
  let entries: string[];
  try { entries = await readdir(dir); } catch { return 0; }
  const cutoff = Date.now() - maxAgeMs;
  let removed = 0;
  for (const name of entries) {
    const p = join(dir, name);
    try {
      const s = await stat(p);
      if (!s.isFile()) continue;
      if (s.mtimeMs < cutoff) { await unlink(p); removed++; }
    } catch (e) { console.error(`[poller] sweep: skipped ${p}: ${e}`); }
  }
  return removed;
}

export const BRIDGE_ENV_KEYS = ["TELEGRAM_BOT_TOKEN", "TELEGRAM_AUTO_ACTIONS", "TELEGRAM_MONITOR_BOT_TOKEN", "TELEGRAM_MONITOR_CHAT_ID"] as const;
export type BridgeEnvKey = (typeof BRIDGE_ENV_KEYS)[number];

function unquote(v: string): string {
  const m = v.match(/^(['"])(.*)\1$/);
  return m ? m[2] : v;
}

const LAST_ASSIGNMENT_WINS: ReadonlySet<BridgeEnvKey> = new Set<BridgeEnvKey>(["TELEGRAM_AUTO_ACTIONS"]);

export function parseBridgeEnv(txt: string): Partial<Record<BridgeEnvKey, string>> {
  const out: Partial<Record<BridgeEnvKey, string>> = {};
  const known = new Set<string>(BRIDGE_ENV_KEYS);
  for (const raw of txt.split("\n")) {
    const line = raw.replace(/\r$/, "");
    if (!line.trim() || line.trimStart().startsWith("#")) continue;
    const eq = line.indexOf("=");
    if (eq < 0) continue;
    const key = line.slice(0, eq).trim() as BridgeEnvKey;
    if (!known.has(key)) continue;
    const val = unquote(line.slice(eq + 1).trim());
    if (!LAST_ASSIGNMENT_WINS.has(key) && out[key]) continue;
    out[key] = val;
  }
  return out;
}

const PROCESS_OVERRIDABLE: ReadonlySet<BridgeEnvKey> = new Set<BridgeEnvKey>(["TELEGRAM_AUTO_ACTIONS"]);

export type BridgeEnvSource = "process env" | "file" | "keyring";
export type LoadedBridgeEnv = Partial<Record<BridgeEnvKey, string>> & {
  path: string;
  source: Partial<Record<BridgeEnvKey, BridgeEnvSource>>;
};

async function keyringBridgeKeys(hasToken: boolean, wait: boolean, retryMs: number): Promise<Partial<Record<BridgeEnvKey, string>>> {
  if (process.env.TELEGRAM_ENV) return {};
  for (let said = false; ; said = true) {
    let failed = false;
    const held: Partial<Record<BridgeEnvKey, string>> = await bridgeKeysAsync(["TELEGRAM_BOT_TOKEN", "TELEGRAM_MONITOR_BOT_TOKEN"], process.env, () => { failed = true; });
    if (held.TELEGRAM_BOT_TOKEN || hasToken || !failed) return held;
    const why = "the keyring is locked or does not answer, so the bot's key cannot be read";
    if (!wait) throw new Error(`${why}; unlock it, then try again`);
    if (!said) console.error(`[poller] ${why}; unlock it, the bridge waits for it`);
    await new Promise((r) => setTimeout(r, retryMs));
  }
}

/** The key of a further bot, from the key store. A key that another bot uses is refused: Telegram gives each message to one reader only. */
export async function loadBotEnv(bot: string, resolve: (root: string, names: string[]) => Promise<Record<string, string>> = resolveSecretsAsync): Promise<LoadedBridgeEnv> {
  const others = (readBots() ?? []).filter((name) => name !== bot);
  const keys = await resolve(REPO_ROOT, [bot, ...others].map(botKey));
  const token = keys[botKey(bot)];
  if (!token) throw new Error(`the bot ${bot} has no key that can be read; store it with: bash scripts/lib/himmel-secrets put ${botKey(bot)}`);
  const held: Partial<Record<BridgeEnvKey, string>> = process.env.TELEGRAM_ENV ? {} : await bridgeKeysAsync(["TELEGRAM_BOT_TOKEN"], process.env);
  const first = held.TELEGRAM_BOT_TOKEN ?? await readFile(firstEnvPath(), "utf8").then((t) => parseBridgeEnv(t).TELEGRAM_BOT_TOKEN, () => undefined);
  const same = token === first ? "your first bot" : others.find((name) => keys[botKey(name)] === token);
  if (same) throw new Error(`the bot ${bot} has the same key as ${same}; each bot needs a key of its own`);
  return { TELEGRAM_BOT_TOKEN: token, path: "the key store", source: {} };
}

export async function loadBridgeEnv({ wait = false, retryMs = 15_000 } = {}): Promise<LoadedBridgeEnv> {
  const bot = botName();
  if (bot) return loadBotEnv(bot);
  const envPath = firstEnvPath();
  const text = await readFile(envPath, "utf8").catch((e: NodeJS.ErrnoException) => { if (e.code === "ENOENT") return ""; throw e; });
  const fromFile = parseBridgeEnv(text);
  const held = await keyringBridgeKeys(!!fromFile.TELEGRAM_BOT_TOKEN, wait, retryMs);
  const merged: Partial<Record<BridgeEnvKey, string>> = { ...fromFile, ...held };
  const source: Partial<Record<BridgeEnvKey, BridgeEnvSource>> = {};
  for (const key of BRIDGE_ENV_KEYS) if (merged[key] !== undefined) source[key] = held[key] === undefined ? "file" : "keyring";
  for (const key of BRIDGE_ENV_KEYS) {
    if (!PROCESS_OVERRIDABLE.has(key)) continue;
    const live = process.env[key];
    if (live === undefined) continue;
    merged[key] = live;
    source[key] = "process env";
  }
  if (!merged.TELEGRAM_BOT_TOKEN) throw new Error("TELEGRAM_BOT_TOKEN not found in the keyring or in " + envPath);
  return { ...merged, path: envPath, source };
}

export function bridgeEnvOrigin(env: LoadedBridgeEnv, key: BridgeEnvKey): string {
  if (env.source[key] === "keyring") return "the keyring";
  return env.source[key] === "process env" ? "the poller's process env" : env.path;
}

async function sessionsList(root: string): Promise<string[]> {
  try { return await readdir(join(root, "sessions")); } catch { return []; }
}

export type NoticeFallback = { chat: number; group: string; console?: string };
export async function replyViaOutbox(root: string, chat_id: number, text: string, consoleName?: string, replyToMessageId?: number, markup?: object, requestId?: string, requestHash?: string, format?: boolean, fallback?: NoticeFallback, kind?: string): Promise<void> {
  await appendOutboxLine(root, chat_id, { text, ...(kind ? { kind } : {}), ...(format ? { format: true } : {}),...(consoleName ? { console: consoleName } : {}), ...(requestId ? { request_id: requestId, request_hash: requestHash } : {}), ...(Number.isSafeInteger(replyToMessageId) && replyToMessageId! > 0 ? { reply_to_message_id: replyToMessageId } : {}), ...(markup ? { markup } : {}), ...(fallback ? { fallback_chat: fallback.chat, fallback_group: fallback.group, ...(fallback.console ? { fallback_console: fallback.console } : {}) } : {}) });
}

const noticeDeps = async () => ({ table: await loadClassTable(), access: await loadAccess(), routes: readRoutes() });
const queueNotice = async (root: string, dm: number, to: ReturnType<typeof kindChat>, text: string, kind: string): Promise<void> => {
  await replyViaOutbox(root, to.chat, text, undefined, undefined, undefined, undefined, undefined, undefined, to.group ? { chat: dm, group: to.group } : undefined, kind);
};

export function makeHeartbeatAlert(root: string, dm: () => number | null, route: typeof kindChat): AlertFn {
  return async (name, ageSec) => {
    const chat = dm(), kindChat = route;
    if (chat === null) { console.error(`[poller] console ${name}'s wait heartbeat is stale (${ageSec}s) but there is no operator chat to alert`); return; }
    const text = `⚠️ chief "${name}"'s wait heartbeat has been stale for ${ageSec}s while its session is still running — the background waiter may have been silently killed. Check it.`;
    const deps = await noticeDeps();
    await queueNotice(root, chat, kindChat("chief-heartbeat-stale", chat, text, deps), text, "chief-heartbeat-stale");
  };
}
export function makeRepeatedFailureAlert(root: string, dm: () => number | null, route: typeof kindChat): RepeatedFailureAlert {
  return async (session, error, count) => {
    const chat = dm(), kindChat = route;
    if (chat === null) { logRedacted(`[poller] ${session} failed ${count}x with the same error but there is no operator chat to alert`); return; }
    const text = `⚠️ bridge: every dispatch for ${session} has failed ${count} times in a row with the same error, and it keeps retrying:\n${error}\nIf this names plugin-profiles or another module, restart-bridge.sh may clear it; check the poller log.`;
    const deps = await noticeDeps();
    await queueNotice(root, chat, kindChat("bridge-dispatch-failed", chat, text, deps), text, "bridge-dispatch-failed");
  };
}

export async function sendSpecDay(root: string, chat: number | null, now = new Date()): Promise<void> {
  const list = join(root, "consoles", "spec-day.tsv");
  const absent = (e: NodeJS.ErrnoException) => { if (e.code === "ENOENT") return ""; throw e; };
  const rows = (await readFile(list, "utf8").catch(absent)).split("\n").slice(0, -1);
  const sent = Number(await readFile(`${list}.sent`, "utf8").catch(absent)) || 0;
  const evening = new Date(now);
  evening.setHours(18, 0, 0, 0);
  if (evening > now) evening.setDate(evening.getDate() - 1);
  let end = sent;
  while (end < rows.length && Number(rows[end].split("\t")[0]) * 1000 < evening.getTime()) end++;
  if (end === sent || chat === null) return;
  const specs = [...new Set(rows.slice(sent, end).map((row) => { const [, title, keys] = row.split("\t"); return `- ${title} (${keys})`; }))];
  const text = `Signed under your standing approval, no action needed (${specs.length}):\n${specs.join("\n")}\nAsk the chief for any page.`;
  const deps = await noticeDeps();
  await queueNotice(root, chat, kindChat("spec-cc", chat, text, deps), text, "spec-cc");
  await atomicWrite(`${list}.sent`, String(end));
}

export type MonitorSendFn = (text: string) => Promise<boolean>;
export type MonitorCfg = { send: MonitorSendFn | null; reason: string; operatorChat: number | null };
type MonitorDeps = { f?: typeof fetch; sleep?: (ms: number) => Promise<void>; mkSignal?: (ms: number) => AbortSignal };

const MONITOR_FETCH_MS = 10_000;
const MONITOR_SLEEP_CAP_MS = 1000;
const MONITOR_SEND_GAP_MS = 3000;
const MONITOR_DOWN_AFTER_MAX_MS = 3_600_000;
const MONITOR_AGE_CAP_MS = 24 * 3_600_000;
const MONITOR_NOTICE_GAP_MS = 24 * 3_600_000;
const monitorLastSendAt = new Map<string, number>();
const monitorLastNoticeAt = new Map<string, number>();

const monitorFetch = (f: typeof fetch = fetch, mkSignal: (ms: number) => AbortSignal = (ms) => AbortSignal.timeout(ms)): typeof fetch =>
  ((input: any, init?: any) => f(input, { ...init, signal: mkSignal(MONITOR_FETCH_MS) })) as unknown as typeof fetch;

export function makeMonitorSend(token: string, chat: number, deps: MonitorDeps = {}): MonitorSendFn {
  const f = monitorFetch(deps.f, deps.mkSignal);
  const real = deps.sleep ?? ((ms: number) => Bun.sleep(ms));
  return (text) => sendMessage(token, chat, text, f, (ms) => real(Math.min(ms, MONITOR_SLEEP_CAP_MS)));
}

export function monitorDownAfterMs(env: Record<string, string | undefined> = process.env): number {
  if (env.HIMMEL_TEST_FIXTURE !== "1") return MONITOR_DOWN_AFTER_MAX_MS;
  const n = Number(env.TELEGRAM_MONITOR_DOWN_AFTER_MS);
  return Number.isFinite(n) && n > 0 ? Math.min(n, MONITOR_DOWN_AFTER_MAX_MS) : MONITOR_DOWN_AFTER_MAX_MS;
}

async function monitorGet(token: string, method: string, chat: string, f: typeof fetch): Promise<any | null> {
  try {
    const res = await f(`https://api.telegram.org/bot${token}/${method}?chat_id=${encodeURIComponent(chat)}`);
    const j: any = await res.json().catch(() => ({}));
    if (j?.ok === true) return j.result ?? null;
    console.error(`[poller] monitoring ${method} not ok: ${res.status}`);
  } catch (e) { console.error(`[poller] monitoring ${method} failed: ${(e as any)?.name ?? "error"}`); }
  return null;
}

export async function checkMonitoring(env: { TELEGRAM_BOT_TOKEN?: string; TELEGRAM_MONITOR_BOT_TOKEN?: string; TELEGRAM_MONITOR_CHAT_ID?: string }, deps: Pick<MonitorDeps, "f" | "mkSignal"> = {}): Promise<{ send: MonitorSendFn | null; reason: string; line: string; retry: boolean }> {
  const token = env.TELEGRAM_MONITOR_BOT_TOKEN, chat = env.TELEGRAM_MONITOR_CHAT_ID;
  if (!token || !chat) return { send: null, reason: "unset", line: "monitoring: unset", retry: false };
  const refuse = (reason: string, retry = false) => ({ send: null, reason, line: `monitoring: refused ${reason.replace(/^refused: /, "")}`, retry });
  if (token === env.TELEGRAM_BOT_TOKEN) return refuse("same bot as the bridge");
  const id = Number(chat);
  if (!Number.isSafeInteger(id) || id === 0) return refuse("refused: the chat id is not a number");
  const f = monitorFetch(deps.f, deps.mkSignal);
  const info = await monitorGet(token, "getChat", chat, f);
  if (!info) return refuse("refused: cannot read the chat", true);
  if (info.type !== "group" && info.type !== "supergroup") return refuse("not a group");
  const members = await monitorGet(token, "getChatMemberCount", chat, f);
  const title = String(info.title ?? "").replace(/\s+/g, " ").trim().slice(0, 80);
  return { send: makeMonitorSend(token, id, deps), reason: "ok", line: `monitoring: ok ${title} members=${typeof members === "number" ? members : "?"}`, retry: false };
}

const monitorChatDownText = (reason: string, n: number): string =>
  `The monitoring group is getting no messages (${reason}); ${n} are kept on the station. Blocks: routine monitoring only. Do: check the two monitoring lines in the bridge env file and that the monitoring bot is in its group, then restart the bridge`;

async function noteMonitorDown(root: string, dir: string, nowMs: number, chat: number, reason: string, pending: number): Promise<void> {
  const marker = join(dir, "chat-down");
  let last = monitorLastNoticeAt.get(root) ?? 0; try { last = Math.max(last, Number((await readFile(marker, "utf8")).trim()) * 1000 || 0); } catch {}
  if (last && nowMs - last < MONITOR_NOTICE_GAP_MS) return;
  monitorLastNoticeAt.set(root, nowMs);
  await atomicWrite(marker, `${Math.floor(nowMs / 1000)}\n`).catch(() => {});
  try {
    const text = monitorChatDownText(reason, pending);
    const deps = await noticeDeps();
    await queueNotice(root, chat, kindChat("monitor-chat-down", chat, text, deps), text, "monitor-chat-down");
  }
  catch (e) { monitorLastNoticeAt.delete(root); await unlink(marker).catch(() => {}); throw e; }
}

export async function flushMonitor(root: string, send: MonitorSendFn | null, nowMs: number, opts: { operatorChat?: number | null; reason?: string } = {}): Promise<void> {
  const dir = join(root, "monitor");
  const file = join(dir, "outbox.jsonl"), curFile = file + ".cursor", stateFile = join(dir, "state");
  const peeked = await peekNewLines<{ text?: unknown; at?: unknown }>(file, curFile);
  const lines = peeked.records.map((r, i) => ({ text: typeof r?.text === "string" ? r.text : "", at: Number.isFinite(Date.parse(String(r?.at))) ? Date.parse(String(r?.at)) : 0, end: peeked.ends[i] })).filter((l) => l.text);
  await mkdir(dir, { recursive: true });
  if (lines.length === 0) { await atomicWrite(stateFile, "ok\n"); return; }
  let oldest = lines[0].at;
  for (const l of lines) if (l.at < oldest) oldest = l.at;
  const why = send === null ? (opts.reason ?? "unset") : "refused: the send failed";
  const down = `down ${Math.floor(oldest / 1000)} ${why}\n`;
  if (nowMs - oldest >= monitorDownAfterMs() && opts.operatorChat != null) {
    try { await noteMonitorDown(root, dir, nowMs, opts.operatorChat, why, lines.length); }
    catch (e) { logRedacted(`[poller] monitor-chat-down notice failed: ${e}`); }
  }
  if (send === null) { await atomicWrite(stateFile, down); return; }
  const lastSend = monitorLastSendAt.get(root);
  if (lastSend !== undefined && nowMs >= lastSend && nowMs - lastSend < MONITOR_SEND_GAP_MS) return;
  let nOld = 0;
  while (nOld < lines.length && nowMs - lines[nOld].at > MONITOR_AGE_CAP_MS) nOld++;
  const next = nOld > 0 ? { text: `${nOld} older monitoring lines were kept on the station: ${file}`, end: lines[nOld - 1].end } : lines[0];
  monitorLastSendAt.set(root, nowMs);
  let ok = false;
  try { ok = (await send(next.text)) === true; } catch (e) { console.error(`[poller] monitoring send threw: ${(e as any)?.name ?? "error"}`); }
  if (!ok) { await atomicWrite(stateFile, down); return; }
  await commitCursorPos(curFile, next.end);
  await atomicWrite(stateFile, "ok\n");
}

export const monitoringRetryMs = (attempt: number): number => Math.min(3_600_000, 60_000 * 2 ** attempt);

export function startMonitoringCheck(d: { check: () => ReturnType<typeof checkMonitoring>; apply: (m: Awaited<ReturnType<typeof checkMonitoring>>) => void; schedule?: (fn: () => void, ms: number) => void }): void {
  const schedule = d.schedule ?? ((fn, ms) => { const t = setTimeout(fn, ms); if (typeof t.unref === "function") t.unref(); }); // t13b-ok: unref'd one-shot retry of the startup check, same shape as the getMe retry
  let lastLine = "", attempt = 0;
  const run = (): void => {
    void d.check().then((m) => {
      if (m.line !== lastLine) { console.error(`[poller] ${m.line}`); lastLine = m.line; }
      d.apply(m);
      if (m.retry) schedule(run, monitoringRetryMs(attempt++));
    }).catch((e) => console.error(`[poller] monitoring startup check failed: ${(e as any)?.name ?? "error"}`));
  };
  run();
}

export function startFlushTimers(d: { root: string; send: SendFn; sendDoc?: SendDocFn; flushMs: number; monitorMs: number; monitor: () => MonitorCfg | null; now?: () => number; react?: ReactDeps }): () => void {
  const outboxTick = guarded(() => flushOutboxes(d.root, d.send, d.sendDoc, undefined, d.react));
  const flushTimer = setInterval(outboxTick, d.flushMs); // t13b-ok: the outbox flush timer in the existing poller process, no new service
  const monitorTimer = setInterval(guarded(async () => { const m = d.monitor(); if (m) await flushMonitor(d.root, m.send, (d.now ?? Date.now)(), m); }), d.monitorMs); // t13b-ok: the monitoring flush's own timer in the existing poller process, no new service
  const waitingTimer = setInterval(guarded(async () => sendWaiting(d.root)), d.flushMs); // t13b-ok: retries the lines T3 did not take, in the existing poller process, no new service
  for (const t of [flushTimer, monitorTimer, waitingTimer]) if (typeof t.unref === "function") t.unref();
  return () => { clearInterval(flushTimer); clearInterval(monitorTimer); clearInterval(waitingTimer); };
}

export async function sendFileViaOutbox(root: string, chat_id: number, document_path: string, caption?: string, kind?: string): Promise<void> {
  const sha256 = createHash("sha256").update(await readFile(document_path)).digest("hex");
  await appendOutboxLine(root, chat_id, { document_path, via: SEND_FILE_VIA, sha256, ...(kind ? { kind } : {}), ...(caption ? { caption } : {}) });
}

export const makeSendDoc = (token: string, root: string, operatorChat: number | null, upload: typeof sendDocument = sendDocument, beforeOpen?: () => Promise<void>, specCopyChat?: () => number | null): SendDocFn => async (chat, path, caption, expectSha256, signCopy) => {
  const toSpecGroup = signCopy === true && expectSha256 !== undefined && chat < 0 && chat === (specCopyChat?.() ?? null);
  if (!isAbsolute(path) || operatorChat === null || (chat !== operatorChat && !toSpecGroup)) return false;
  let bytes: Buffer;
  let name: string;
  try {
    const base = await realpath(join(root, "outgoing"));
    if (!(await realpath(path)).startsWith(base + sep)) return false;
    await beforeOpen?.();
    const fh = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    try {
      const st = await fh.stat();
      const held = await readlink(`/proc/self/fd/${fh.fd}`).catch(() => null);
      const real = held ?? await realpath(path);
      if (!real.startsWith(base + sep) || !st.isFile() || st.size > MAX_DOC_BYTES) return false;
      if (held === null) { const at = await stat(real); if (st.dev !== at.dev || st.ino !== at.ino) return false; }
      bytes = await fh.readFile();
      name = basename(real);
    } finally { await fh.close(); }
  } catch { return false; }
  if (bytes.length > MAX_DOC_BYTES) return false;
  if (expectSha256 !== undefined && createHash("sha256").update(bytes).digest("hex") !== expectSha256) return false;
  return upload(token, chat, { name, bytes: bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer }, caption);
};

export function getUpdatesBackoffMs(consecutiveFails: number): number {
  if (consecutiveFails <= 0) return 0;
  return Math.min(30_000, 1000 * 2 ** (consecutiveFails - 1));
}

export const OUTAGE_ALERT_AFTER_MS = 5 * 60 * 1000;

export function shouldAlertOutage(now: number, outageStartedAt: number, lastAlertAt: number | null): boolean {
  if (now - outageStartedAt < OUTAGE_ALERT_AFTER_MS) return false;
  return lastAlertAt === null || now - lastAlertAt >= OUTAGE_ALERT_AFTER_MS;
}

export async function main(): Promise<void> {
  installTimestampedLogging();
  await writeHostNs().catch((e) => console.error(`[poller] could not write the operator fence's host-ns: ${e}; operator verbs refuse until it exists`));
  const root = bridgeRoot();
  await settleModes(root).catch((e) => console.error(`[poller] the modes of the bridge's files could not be set: ${e}`));
  await writePollerEpoch(root).catch((e) => console.error(`[poller] could not write or clear poller-epoch: ${e}; fix the bridge root and restart`));
  const repoCwd = process.env.HIMMEL_REPO ?? process.cwd();
  const bot = botName();
  const bridgeEnv = await loadBridgeEnv({ wait: true });
  const token = bridgeEnv.TELEGRAM_BOT_TOKEN!;
  const access = await loadAccess();
  const owner = operatorChatId(bot ? await loadAccess(firstAccessPath()) : access);
  const who = whoAsks(owner, access);
  const rights = () => rightsList(owner, access);
  const allow = makeAllow(access);
  assertSudoChatNotReplyChat(noticeChatFromConfig(), access);
  let botUsername = await getMe(token);
  if (!botUsername) {
    console.error(`[poller] could not resolve bot username via getMe — require_mention groups will NOT gate (failing open) until this succeeds; retrying every 60s`);
    const getMeRetry: ReturnType<typeof setInterval> = setInterval(() => {
      void getMe(token).then((u) => {
        if (!u) return;
        botUsername = u;
        clearInterval(getMeRetry);
        console.error(`[poller] bot username resolved on retry: @${u} — require_mention gating active`);
      });
    }, 60_000);
    if (typeof getMeRetry.unref === "function") getMeRetry.unref();
  }
  const requireMentionFor: RequireMentionFn = (chatId) => requireMentionForChat(access, chatId);
  const notify: NotifyFn = async (session, retryAt, kind) => {
    const m = await readMeta(root, session);
    if (!m) return;
    const when = retryAt ? retryAt.slice(11, 16) + " UTC" : "soon";
    await sendMessage(token, m.chat_id, noticeText(kind, when, MAX_RETRIES));
  };
  const vaultFor: VaultForFn = (chatId) => vaultForChat(access, chatId);
  const cwdFor: CwdForFn = (chatId) => cwdForChat(access, chatId);
  let isHeldRef: (s: string) => boolean = () => false;
  const profiles = loadProfiles();
  const profileOf = (chat: number | null) => profileFor(chat, access, readRoutes(), profiles);
  const runFn = makeRunFn(root, repoCwd, undefined, undefined, notify, undefined, vaultFor, (s) => isHeldRef(s), cwdFor, undefined, access, undefined, { profileOf, preflight: usagePreflight, project: readBotProject, othersMayAsk });
  const repeatedFailureAlert: RepeatedFailureAlert = bot
    ? (session, error, count) => warnFirstBot(`⚠️ your bot ${bot}: ${session} has failed ${count} times in a row with the same error, and it keeps retrying:\n${error}`)
    : makeRepeatedFailureAlert(root, () => operatorChatId(access), kindChat);
  const dispatch = makeDispatcher(runFn, undefined, repeatedFailureAlert);
  await reconcile(root, isAlive);
  const attachmentsDir = join(root, "attachments");
  const sweepFn = () => sweepAttachments(attachmentsDir).then((n) => { if (n > 0) console.error(`[poller] sweep: removed ${n} expired attachment(s)`); }).catch((e) => console.error(`[poller] sweep failed: ${e}`));
  void sweepFn();
  const sweepTimer = setInterval(sweepFn, Math.min(ATTACHMENT_RETENTION_MS, 24 * 60 * 60 * 1000));
  if (typeof sweepTimer.unref === "function") sweepTimer.unref();
  const fetchImage: FetchImageFn = async (file_id, update_id) => {
    const fp = await getFile(token, file_id);
    if (!fp) return null;
    await mkdir(attachmentsDir, { recursive: true });
    const dest = join(attachmentsDir, `${update_id}${safeExt(fp)}`);
    return (await downloadFile(token, fp, dest)) ? dest : null;
  };
  const fetchVoice = makeFetchVoice({
    getFile: (id) => getFile(token, id),
    download: (fp, dest) => downloadFile(token, fp, dest),
    transcribe,
    sendFail: (chat) => sendMessage(token, chat, "⚠️ couldn't transcribe your voice note — try again or send it as text."),
    attachmentsDir,
  });
  const fetchDoc: FetchDocFn = async (file_id, update_id, file_name) => {
    const fp = await getFile(token, file_id);
    if (!fp) return null;
    await mkdir(attachmentsDir, { recursive: true });
    const dest = join(attachmentsDir, `${update_id}${safeExt(file_name, safeExt(fp, ".pdf"))}`);
    return (await downloadFile(token, fp, dest)) ? dest : null;
  };
  const notifyDocFail: NotifyDocFailFn = async (chatId, name) => {
    await sendMessage(token, chatId, `⚠️ couldn't download "${name}" (it may exceed Telegram's ~20MB limit) — I forwarded your caption only.`);
  };
  const send: SendFn = async (chat, text, replyTo, markup, format) => {
    let messageId: number | undefined;
    await sendMessage(token, chat, text, undefined, undefined, id => { messageId = id; }, replyTo, markup, format);
    return messageId;
  };
  const operatorChat = operatorChatId(access);
  const onCursorReset: OnCursorReset = async ({ file, cursor, size }) => {
    if (operatorChat === null) return;
    const gap = cursor - size;
    await send(operatorChat, `⚠️ bridge inbox recovery: the read cursor was at byte ${cursor} but ${file} is only ${size} bytes — the file shrank underneath it. Anything in the ~${gap} bytes between them is no longer on disk and may not have been delivered. I have reset the cursor to ${size}; please resend anything you did not get an answer to.`);
  };
  const { ops: enabledOps, warning: autoActionsWarning } =
    describeEnabledOps(bridgeEnv.TELEGRAM_AUTO_ACTIONS, KNOWN_OPS);
  if (enabledOps.size > 0) console.error(`[poller] auto-actions enabled: ${[...enabledOps].join(",")}`);
  if (autoActionsWarning) console.error(`[poller] WARNING: ${autoActionsWarning} (set in ${bridgeEnvOrigin(bridgeEnv, "TELEGRAM_AUTO_ACTIONS")})`);
  const autoScript = join(import.meta.dir, "auto-action.sh");
  const runScript: RunScriptFn = async (op, arg, time) => {
    const env: Record<string, string> = { ...process.env } as Record<string, string>;
    delete env.TELEGRAM_BOT_TOKEN;
    delete env.TELEGRAM_OWN_POLLER;
    const p = Bun.spawn([BASH_BIN, autoScript, op, arg, time], { cwd: repoCwd, env, stdout: "pipe", stderr: "pipe" });
    const [stdout, stderr, code] = await Promise.all([
      new Response(p.stdout).text(),
      new Response(p.stderr).text(),
      p.exited,
    ]);
    return { code, stdout, stderr };
  };
  const auditFn = appendAuditLine(root);
  const restart = makeRestart();
  const autoFire: AutoFire = (msg, route) => {
    void handleAutoCommand(root, msg, route, { runScript, reply: (chat, text) => replyViaOutbox(root, chat, text), audit: auditFn, restart, enabledOps })
      .catch((e) => console.error(`[poller] auto-action failed for op ${route.op}: ${e}`));
  };
  const afkSudoDeps = { access: rights, installed: helperInstalled, runHelper: spawnHelper, reply: (chat: number, text: string, markup?: object) => replyViaOutbox(root, chat, text, undefined, undefined, markup), log: logRedacted };
  const afkPrompts = makeAfkSudoPrompts();
  const afkSudo = makeAfkSudoGate(afkSudoDeps, afkPrompts);
  const afkTap = makeAfkSudoCallback({
    ...afkSudoDeps,
    operatorId: () => operatorIdFromConfig(),
    prompt: async (chat, text) => {
      let mid: number | null = null;
      const ok = await sendMessage(token, chat, text, undefined, undefined, (m) => { mid = m; }, undefined, { force_reply: true, input_field_placeholder: "6-digit code" });
      return ok ? mid : null;
    },
    answer: (id, text) => answerCallbackQuery(token, id, text),
    replyChat: (chat) => chat < 0 && replyGroupOf(chat, access, readRoutes()) !== null,
  }, afkPrompts);
  const configRestore = makeConfigRestoreGate({ access: rights, enrolled: configRestoreEnrolled, run: spawnConfigRestore, reply: (chat: number, text: string) => replyViaOutbox(root, chat, text), log: logRedacted });
  const peerReply = makeLegacyPeerReply({ root, operatorChat: () => operatorChatId(access), reply: (chat, text) => replyViaOutbox(root, chat, text) });
  const autoGate: AutoGate = bot ? { enabledOps, authorize: () => false, fire: () => {} } : { enabledOps, authorize: (from, chat_id) => isAllowed(rights(), from) && allow(from, chat_id), fire: autoFire, afkSudo, configRestore, peerReply };
  const consoleGate: ConsoleRouteGate = { authorize: autoGate.authorize, reply: (chat, text, name, replyTo) => replyViaOutbox(root, chat, text, name, replyTo) };
  const replyDeps: ReplyChatDeps = { root, access: rights, routes: readRoutes, gate: consoleGate, locked: () => lockedNow(root), log: logRedacted };
  const chatRoutes: ChatRoutes = {
    reply: async (msg) => {
      const group = msg.chat_id < 0 ? replyGroupOf(msg.chat_id, access, readRoutes()) : null;
      if (!group) return false;
      await dispatchReplyChat(replyDeps, msg, group);
      return true;
    },
    noModel: makeNoModelRoute({ root, auto: autoGate, consoleRoute: consoleGate, replyDeps, profileOf, vaultOf: (chat) => vaultForChat(access, chat), clip: spawnClip }),
  };
  const chiefTap = makeChiefTap({
    root,
    authorize: autoGate.authorize,
    answer: (id, text) => answerCallbackQuery(token, id, text),
  });
  const coalesce = makeBurstCoalescer(dispatch);
  isHeldRef = coalesce.isHolding;
  const BATCH_TICK_MS = intervalEnvMs(process.env.TELEGRAM_BATCH_TICK_MS, 500);
  const batchTimer = setInterval(guarded(() => coalesce.flushDue(Date.now())), BATCH_TICK_MS);
  if (typeof batchTimer.unref === "function") batchTimer.unref();
  const TYPING_MS = intervalEnvMs(process.env.TELEGRAM_TYPING_MS, 4000);
  const isBusy = (s: string) => dispatch.isInFlight(s) || coalesce.isHolding(s);
  const typingTimer = setInterval(guarded(() => signalTyping(root, isBusy, () => sessionsList(root), (chat) => sendChatAction(token, chat))), TYPING_MS);
  if (typeof typingTimer.unref === "function") typingTimer.unref();
  const FLUSH_MS = intervalEnvMs(process.env.TELEGRAM_FLUSH_MS, 1000);
  const MONITOR_FLUSH_MS = 3000;
  let monitorCfg: MonitorCfg | null = null;
  const react = (chat: number, messageId: number, emoji: string) => setMessageReaction(token, chat, messageId, emoji);
  const allowedChat = (chat: number) => chat > 0 ? isAllowed(access, chat) : Object.prototype.hasOwnProperty.call(access.groups ?? {}, String(chat));
  const mark = makeMark({ allow, operator: () => operatorChatId(access), react, say: (chat, text, replyTo) => send(chat, text, replyTo),
    chiefChat: (chat) => chat > 0 || replyGroupOf(chat, access, readRoutes()) !== null || ["chief-inbox", "clip"].includes(profileOf(chat)?.handler ?? "") });
  startFlushTimers({ root, react: { mayReceive, allowed: allowedChat, send: react }, send, sendDoc: makeSendDoc(token, root, operatorChat, undefined, undefined, () => groupChat(readRoutes().chats["spec-copy"], access, "spec-copy").chat), flushMs: FLUSH_MS, monitorMs: MONITOR_FLUSH_MS, monitor: () => monitorCfg });
  if (!bot) startMonitoringCheck({ check: () => checkMonitoring(bridgeEnv), apply: (m) => { monitorCfg = { send: m.send, reason: m.reason, operatorChat }; } });
  const HEARTBEAT_STALE_MS = intervalEnvMs(process.env.TELEGRAM_HEARTBEAT_STALE_MS, DEFAULT_STALE_MS);
  const HEARTBEAT_CHECK_MS = intervalEnvMs(process.env.TELEGRAM_HEARTBEAT_CHECK_MS, 60_000);
  const heartbeatAlerted: AlertedState = new Map();
  const heartbeatAlert = makeHeartbeatAlert(root, () => operatorChat, kindChat);
  const heartbeatTimer = bot ? undefined : setInterval(guarded(() => checkStaleHeartbeats(root, Date.now(), HEARTBEAT_STALE_MS, heartbeatAlerted, censusSessionAlive, heartbeatAlert)), HEARTBEAT_CHECK_MS); // t13b-ok: unref'd periodic check in the existing poller process, no new service
  if (typeof heartbeatTimer?.unref === "function") heartbeatTimer.unref();
  const configWatchTimer = bot ? undefined : setInterval(guarded(() => runConfigWatch(logRedacted)), 60_000); // t13b-ok: unref'd periodic check in the existing poller process, no new service
  if (typeof configWatchTimer?.unref === "function") configWatchTimer.unref();
  const specDayTick = guarded(() => sendSpecDay(root, operatorChatId(access)));
  if (!bot) specDayTick();
  const specDayTimer = bot ? undefined : setInterval(specDayTick, 60_000); // t13b-ok: unref'd daily list check in the existing poller process, no new service
  if (typeof specDayTimer?.unref === "function") specDayTimer.unref();
  const drain = makeDrain(async () => {
    const notifiedChats = new Set<number>();
    await ingestBatch(
      root,
      (i) => routeInbound(inboundToDelivered(i), chatRoutes, (m) => handleInbound(root, m, coalesce, autoGate, (from, chat_id, sender_chat) => !bot && isOperatorIdentity(rights(), from, chat_id, sender_chat), (chatId, text) => sendMessage(token, chatId, text).then(() => undefined), requireMentionFor, botUsername, consoleGate, who)),
      (i) => {
        if (notifiedChats.has(i.chat_id)) {
          logRedacted(`[poller] drop notice suppressed (chat already notified this batch) for update ${i.update_id} chat ${redactChatId(i.chat_id)}`);
          return;
        }
        notifiedChats.add(i.chat_id);
        void sendMessage(token, i.chat_id, `⚠️ Your last message could not be queued (update ${i.update_id}) and was NOT answered — please resend. Details in supervisor.log.`)
          .then((ok) => { if (!ok) logRedacted(`[poller] drop notice UNDELIVERED for update ${i.update_id} chat ${redactChatId(i.chat_id)} — this log is now the only record of the drop`); })
          .catch((e) => { console.error(`[poller] drop notice threw for update ${i.update_id}: ${e}`); });
      },
      onCursorReset,
    );
  });
  let pollFails = 0;
  let outageStartedAt: number | null = null;
  let lastOutageAlertAt: number | null = null;
  for (;;) {
    const offset = await loadOffset(root);
    let updates: any[] = [];
    try {
      updates = await getUpdates(token, offset, 30);
      if (outageStartedAt !== null) {
        const downSec = Math.round((Date.now() - outageStartedAt) / 1000);
        console.error(`[poller] getUpdates recovered after ${pollFails} consecutive failure(s) — outage ran ~${downSec}s (started ${new Date(outageStartedAt).toISOString()})`);
      }
      console.error(`[poller] heartbeat: getUpdates ok (offset=${offset}, updates=${updates.length})`);
      pollFails = 0; outageStartedAt = null; lastOutageAlertAt = null;
    } catch (e) {
      pollFails++;
      if (outageStartedAt === null) outageStartedAt = Date.now();
      const backoffMs = getUpdatesBackoffMs(pollFails);
      console.error(`[poller] getUpdates failed (consecutive=${pollFails}, backoff=${backoffMs}ms): ${e}`);
      if (shouldAlertOutage(Date.now(), outageStartedAt, lastOutageAlertAt)) {
        lastOutageAlertAt = Date.now();
        const downMin = Math.round((Date.now() - outageStartedAt) / 60000);
        console.error(`[poller] *** PROLONGED OUTAGE: getUpdates has been failing continuously since ${new Date(outageStartedAt).toISOString()} (~${downMin}min) ***`);
      }
      await Bun.sleep(backoffMs);
      continue;
    }
    dispatchAfkCallbacks(updates, afkTapUnlessLocked(root, (t) => !bot && (afkTap(t) || chiefTap(t))));
    if (drain.busy()) await ingestUpdates(root, updates, allow, fetchImage, fetchVoice, fetchDoc, notifyDocFail, mark);
    else await repairThenIngest(root, updates, allow, fetchImage, fetchVoice, fetchDoc, notifyDocFail, onCursorReset, mark);
    void drain.kick();
    await deliverAllPending(root, dispatch, new Date(), () => sessionsList(root), coalesce.isHolding);
    await sweepStuckRunning(root, dispatch.isInFlight, () => sessionsList(root));
  }
}

export async function writeHostNs(path?: string, procRoot = "/proc"): Promise<boolean> {
  if (!existsSync(join(procRoot, "self", "ns"))) return false;
  const target = path ?? hostNsFile();
  await mkdir(dirname(target), { recursive: true });
  await atomicWrite(target, `${currentNs(procRoot)}\n`);
  return true;
}

export async function writePollerEpoch(root: string, epochFile = join(REPO_ROOT, "scripts", "telegram", "bridge-envelope-epoch.txt")): Promise<boolean> {
  let body = "";
  try { body = (await readFile(epochFile, "utf8")).trim(); } catch {}
  if (!/^\d+$/.test(body)) {
    await unlink(join(root, "poller-epoch")).catch((e) => { if (e?.code !== "ENOENT") throw e; });
    return false;
  }
  await mkdir(root, { recursive: true });
  await atomicWrite(join(root, "poller-epoch"), `${body}\n`);
  return true;
}

export async function runCli(argv: string[], hostNsPath?: string): Promise<boolean> {
  if (!argv.includes("--write-host-ns")) return false;
  if (await writeHostNs(hostNsPath)) console.error(`[poller] wrote ${hostNsPath ?? hostNsFile()}`);
  else console.error("[poller] --write-host-ns: no /proc on this host; the operator fence runs its env check alone");
  return true;
}

if (import.meta.main && !(await runCli(process.argv.slice(2)))) await main();
