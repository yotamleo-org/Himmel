import { readFile, writeFile, rename, mkdir, readdir, unlink, stat, realpath, readlink, mkdtemp, copyFile, rm, open, appendFile } from "node:fs/promises";
import { existsSync, readFileSync, constants } from "node:fs";
import { basename, dirname, isAbsolute, join, sep } from "node:path";
import { pathToFileURL } from "node:url";
import { homedir, tmpdir } from "node:os";
import { currentNs, hostNsFile } from "../jira/src/release/fence-ancestry";
import { appendLine, appendOutboxLine, atomicWrite, bridgeRoot, ensureSession, readMeta, writeMeta, sessionDir, readNewLines, peekNewLines, commitCursorPos, repairCursorBeyondEof, truncateFullyConsumed, rotateConsumedLedger, type Meta, type OnCursorReset } from "./bus";
import { classify, isTicketKey, type Route } from "./router";
import { groupChat } from "./routes";
import { routeToConsole, routeFleetCommand, routeApprove, staleConsoleCommand, consoleReplyTarget, consoleInboxPath, rememberSent, indexOwedReceipt, sentSince, owedSendReceipt, owedReceiptSnapshot, withOwedOutboxLock, makeChiefTap, kindChat, copyToAlerts, readRoutes, loadClassTable, type OwedReceipt, type ConsoleRouteGate, type ConsoleReplyFn } from "./chief-route";
import { dispatchReplyChat, dispatchChiefInbox, dispatchClip, refuseProfile, replyGroupOf, spawnClip, toDefaultChief, type ClipRun, type ReplyChatDeps } from "./reply-chat";
import { archiveOldContext, capNote, contextBlock, forwardPath, loadProfiles, profileFor, recordTurns, takeForwards, type Profile, type Turn } from "./profiles";
import { dispatchAutoAction, describeEnabledOps, KNOWN_OPS, CONFIRM_OPS, BREAK_GLASS_OPS, appendAuditLine, type RunScriptFn, type AuditFields } from "./auto-action";
import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import { getUpdates, getMe, sendMessage, sendDocument, sendChatAction, answerCallbackQuery, getFile, downloadFile, redactChatId } from "./telegram-api";
import { installTimestampedLogging } from "./log-timestamp";
import { lockdownEnabled } from "./lockdown";
import { cwdForChat, isAllowed, isGroupAllowed, isOperatorIdentity, loadAccess, operatorChatId, requireMentionForChat, vaultForChat, type Access } from "./gate";
import { runSession, buildPrompt, isLegacyBridgeChat, BASH_BIN, REPO_ROOT, type BridgeSpawn, type BusPaths, type PermissionMode, type PromptContext } from "./run";
import { classifyForSpawn, type TriageVerdict, type TriageModelOverride, type ModelOverride } from "./triage";
import { transcribe } from "./transcribe";
import { makeAfkSudoGate, makeAfkSudoCallback, makeAfkSudoPrompts, dispatchAfkCallbacks, operatorIdFromConfig, helperInstalled, spawnHelper } from "./afk-sudo-route";
import { makeConfigRestoreGate, configRestoreEnrolled, spawnConfigRestore, runConfigWatch } from "./config-restore-route";
import { checkStaleHeartbeats, censusSessionAlive, DEFAULT_STALE_MS, type AlertedState, type AlertFn } from "./chief-heartbeat-watch";
// resolve the bridge's own plugin profile per dispatch (lever-b)
// instead of a hardcoded `undefined` (no --settings
// => full operator ~/.claude injected into every cold bridge run, unlean).
// Entry-point inventory (RULING 2): auto-action.ts spawns no
// claude, and hermes is dormant with no plugin-profile seam, the bridge
// dispatch below is the ONLY wired entry point. It resolves via
// the fresh-import loader (resolveTelegramProfileSettings), never spawn-glm's
// static import of plugin-profiles.mjs.
import { scanSkillCosts } from "../lanes/skill-cost.mjs";

// Poller logs are captured into vault notes, so no raw chat id may reach one
// (telegram-api.ts redacts the same way). Chat ids go through redactChatId;
// logRedacted also scrubs the group_<chat_id> session name, including
// inside a caught exception's message or path.
const redactGroupIds = (s: string): string => s.replace(/group_(-?\d+)/g, (_m, id) => `group_${redactChatId(Number(id))}`);
const logRedacted = (msg: string): void => console.error(redactGroupIds(msg));

// Retry backoff for a capped session (ms). On a cap, settle retry_at = now + RETRY_MS
// so deliverAllPending's isRetryDue re-runs the session later instead of re-spawning a
// bounded `claude` against a usage-capped account every poll cycle.
const RETRY_MS = Number(process.env.TELEGRAM_RETRY_MS ?? 15 * 60 * 1000);

// from: sender user id; for anonymous channel posts the sender_chat (channel) id, or 0.
// image_path: local path of a downloaded photo, absent for text messages.
// document_path/document_name: local path + original filename of a downloaded
// document attachment, e.g. a PDF; absent for non-document messages.
// Invariant: document_path is only ever present alongside document_name (set as
// a pair); document_name without document_path means the download failed and the
// message degraded to caption-only forwarding.
// forwarded/caption: always explicit booleans, never optional, they
// gate the privileged `/arm` auto-command. `forwarded` = any Telegram forward marker
// present (the injection-refuse signal). `caption` = the text came from a media caption
// or voice transcript, NOT a genuinely typed m.text. Both fail toward "not a typed
// command" so an undefined-deserialized value can never fail OPEN.
export type Inbound = { from: number; chat_id: number; text: string; ts: number; update_id: number; sender_chat?: number; reply_to_message_id?: number; reply_to_bot?: boolean; reply_to_text?: string; message_id?: number; forwarded: boolean; caption: boolean; image_path?: string; document_path?: string; document_name?: string };
export type AllowFn = (fromId: number, chatId: number) => boolean;
// Downloads a photo by file_id, returns the local path (null on failure).
export type FetchImageFn = (file_id: string, update_id: number) => Promise<string | null>;
// Downloads a document by file_id (file_name preserves the extension for Read),
// returns the local path (null on failure).
export type FetchDocFn = (file_id: string, update_id: number, file_name: string) => Promise<string | null>;
// Tells the operator their document couldn't be downloaded. Unlike
// a silently-degraded photo, a dropped document also loses its vault-filing
// clause downstream (run.ts buildPrompt only fires when document_path is present),
// so the operator would otherwise get a caption-only reply with no sign the file
// dropped, the bridge's "never a silent drop" rule (cf. voice) applies here too.
export type NotifyDocFailFn = (chatId: number, name: string) => Promise<void>;
// Downloads + transcribes a voice/audio message, returns the TRANSCRIPT.
// Convention (enforced by makeFetchVoice, the one production implementation):
// never throws; null = failure AND the chat was already told, so ingest can skip
// the update without breaking the "never a silent drop" acceptance.
export type FetchVoiceFn = (file_id: string, update_id: number, chat_id: number) => Promise<string | null>;

// Build the production FetchVoiceFn. Wraps EVERY exit in the
// explicit "couldn't transcribe" reply (CR: a thrown getFile, network error /
// the FILE_FETCH_TIMEOUT_MS abort in telegram-api.ts, used to escape before the reply was sent = the
// silent drop the ticket forbids). sendFail failures are logged with context,
// never thrown: the reply is best-effort, the skip must still happen.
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
      // Empty/whitespace counts as failure HERE, not just in transcribe()
      // (CR: a custom transcribe returning "" would slip past `??` reply-less,
      // then be dropped by ingest's falsy check, the silent drop, again).
      const transcript = (await deps.transcribe(dest))?.trim() || null;
      // Source .oga has no downstream consumer after transcription
      // (unlike photos which may be re-read by the session). Unlink here instead of
      // letting attachments/ accumulate dead-weight audio files. Fold into the attachments
      // GC pass if more nuanced lifecycle is needed later.
      await unlink(dest).catch((e: NodeJS.ErrnoException) => {
        if (e.code !== "ENOENT") console.error(`[poller] oga cleanup failed for ${dest}: ${e.code ?? e}`);
      });
      return transcript ?? fail();
    } catch (e) {
      console.error(`[poller] voice pipeline threw for update ${update_id}: ${e}`);
      return fail();
    }
  };
}

// Telegram controls file_path, so the extension it implies is attacker-shaped:
// allow only a plain alphanumeric suffix (no `/` subpaths, no `?`, invalid in
// NTFS filenames), else fall back (.jpg for photos, caller overrides for voice).
// Keeps dest strictly inside attachments/.
export function safeExt(file_path: string, fallback = ".jpg"): string {
  const dot = file_path.lastIndexOf(".");
  const ext = dot > 0 ? file_path.slice(dot) : "";
  return /^\.[A-Za-z0-9]+$/.test(ext) ? ext : fallback;
}

// The composed ingest gate. The DM worker is scoped to positive chat_ids: an
// allowFrom sender posting in a NON-allowed group must NOT open it (the reply
// would land in that group). Telegram DM chat_id == sender user id, so DMs
// from an allowFrom sender still pass. Group/channel chats pass only via the
// groups allowlist (with its optional per-group allowFrom).
export function makeAllow(access: Access): AllowFn {
  return (fromId, chatId) => (chatId > 0 && isAllowed(access, fromId)) || isGroupAllowed(access, chatId, fromId);
}

export async function loadOffset(root: string): Promise<number> {
  try { return Number(await readFile(join(root, "offset"), "utf8")) || 0; } catch { return 0; }
}
async function saveOffset(root: string, off: number): Promise<void> {
  const p = join(root, "offset"); const tmp = p + ".tmp";
  await writeFile(tmp, String(off), "utf8"); await rename(tmp, p);   // atomic
}

// Append-then-confirm: durably append accepted inbound, THEN advance offset.
// Updates with update_id < current offset are already confirmed → skipped (dedup).
// photo and document downloads both start concurrently
// across the batch instead of serializing inside the loop; each inbox entry is
// written once its download resolves (image_path/document_path points to an
// existing file). The offset still advances last, durability beats latency,
// and FILE_FETCH_TIMEOUT_MS in telegram-api.ts already bounds how long the
// batch can take. Photo and document share one media
// pending list/write loop; one media
// descriptor since the only real difference is which field the resolved path
// lands in, and whether a failed download also notifies the operator.
type PendingMedia = {
  rec: Omit<Inbound, "image_path" | "document_path">;
  p: Promise<string | null>;
  pathField: "image_path" | "document_path";
  // Only documents notify on a failed download; a failed photo
  // download degrades silently to caption-only forwarding.
  onMissing?: (rec: Omit<Inbound, "image_path" | "document_path">) => Promise<void>;
};

// One accepted Telegram message after the media-less / allow gates.
type MsgCtx = {
  u: any; m: any; chatId: number; fromId: number; senderChat: number | undefined;
  photo: any; voice: any; doc: any; caption: string; forwarded: boolean;
};

// Gate one update: null = skip it (no message, automatic forward, no chat,
// media-less, or gated out).
function acceptMessage(u: any, allow: AllowFn): MsgCtx | null {
  const m = u.message ?? u.channel_post;                 // channel posts arrive as channel_post
  if (!m) return null;
  if (m.is_automatic_forward === true) return null;      // drop linked-group duplicates
  const chatId = m.chat?.id;
  if (chatId == null) return null;
  // photos arrive as an array of sizes, smallest→largest, take the largest
  const photo = Array.isArray(m.photo) && m.photo.length ? m.photo[m.photo.length - 1] : null;
  // voice notes (m.voice) and audio files (m.audio) both carry a file_id
  const voice = m.voice ?? m.audio ?? null;
  // document attachments, PDFs and other files. Mutually
  // exclusive with photo/voice on a single Telegram message.
  const doc = m.document ?? null;
  const hasText = typeof m.text === "string" && m.text.trim() !== "";
  // drop text-less, media-less updates (service messages, joins, stickers),
  // they would otherwise spawn a bounded run answering an empty prompt
  if (!hasText && !photo && !voice && !doc) return null;
  // channel posts have no `from` (anonymous), fall back to sender_chat (the channel itself)
  const fromId = m.from?.id ?? m.sender_chat?.id ?? 0;
  // PRESERVED, not just used as the fromId fallback:
  // for an on-behalf-of-chat message this is the chat Telegram says the post
  // actually represents, and the anonymous-admin operator floor checks it
  // against the destination chat. Undefined for an ordinary user post.
  const senderChat = m.sender_chat?.id;
  if (!allow(fromId, chatId)) {                          // gated out (offset still advances in the caller)
    // log non-DM rejects so the operator can discover a new group/channel chat_id
    // (deliberately RAW: the id is the thing to copy into access.json)
    if (chatId < 0) console.error(`[poller] gated out chat ${chatId} (add to groups in access.json to allow)`);
    return null;
  }
  const caption = typeof m.caption === "string" ? m.caption.trim() : "";
  // forwarded: any Telegram forward marker. forward_origin is the
  // authoritative modern field; the rest are deprecated back-compat. (is_automatic_forward
  // posts are already dropped above.) Presence => forwarded, the safe side.
  const forwarded = !!(m.forward_origin ?? m.forward_date ?? m.forward_from ?? m.forward_from_chat ?? m.forward_sender_name);
  return { u, m, chatId, fromId, senderChat, photo, voice, doc, caption, forwarded };
}

// Inbound record skeleton shared by every branch; `extra` lands between
// update_id and forwarded (document_name), `tail` after sender_chat.
function baseRecord(c: MsgCtx, text: string, caption: boolean, extra: object = {}, tail: object = {}): Inbound {
  return { from: c.fromId, chat_id: c.chatId, text, ts: c.m.date ?? 0, update_id: c.u.update_id, ...extra, forwarded: c.forwarded, caption, ...(c.senderChat != null ? { sender_chat: c.senderChat } : {}), ...tail };
}

// Voice / audio: transcribe, then forward. null = drop the update.
async function voiceRecord(c: MsgCtx, fetchVoice?: FetchVoiceFn): Promise<Inbound | null> {
  // transcription not wired → drop like other unsupported media (stickers)
  if (!fetchVoice) return null;
  let transcript: string | null = null;
  // defensive only: makeFetchVoice never throws (it owns the "couldn't
  // transcribe" reply on every exit); a custom fetchVoice that does throw
  // degrades to a logged skip
  try { transcript = await fetchVoice(c.voice.file_id, c.u.update_id, c.chatId); }
  catch (e) { console.error(`[poller] voice transcription failed for update ${c.u.update_id}: ${e}`); }
  // null = failure; makeFetchVoice already replied "couldn't transcribe"
  // to the chat (acceptance: explicit error, not a silent drop).
  // Hardening: if there was a caption, forward it so the operator
  // context is preserved even when the audio couldn't be transcribed.
  // UX note: caption-with-failed-voice produces two outputs, the error notice
  // (from makeFetchVoice) and then a claude run on the caption text. This is
  // intentional: the caption carries independent context worth processing.
  let text: string;
  if (!transcript) {
    if (!c.caption) return null;
    text = c.caption + "\n[voice transcript unavailable]";
  } else {
    text = (c.caption ? c.caption + "\n" : "") + "[voice transcript] " + transcript;
  }
  // caption:true, a voice transcript is never a typed command (auto-ineligible).
  return baseRecord(c, text, true);
}

// Document (e.g. PDF), same concurrent, time-bounded download as photos.
function documentMedia(c: MsgCtx, fetchDoc: FetchDocFn, notifyDocFail?: NotifyDocFailFn): PendingMedia {
  const docName = typeof c.doc.file_name === "string" ? c.doc.file_name : "file";
  const text = c.caption || `[document: ${docName}]`;
  const downloadP = fetchDoc(c.doc.file_id, c.u.update_id, docName)
    .catch((e: unknown) => { console.error(`[poller] document download failed for update ${c.u.update_id}: ${e}`); return null; });
  return {
    rec: baseRecord(c, text, true, { document_name: docName }),
    p: downloadP,
    pathField: "document_path",
    // Failed download (null) degrades to caption-only forwarding. Tell the
    // operator so a dropped PDF isn't a silent no-op.
    onMissing: notifyDocFail ? (rec) => notifyDocFail(rec.chat_id, rec.document_name ?? "file") : undefined,
  };
}

function photoMedia(c: MsgCtx, fetchImage: FetchImageFn): PendingMedia {
  // Start the download immediately (after allow gate) but do NOT await it here,
  // downloads run concurrently across the batch; each one is
  // already time-bounded by FILE_FETCH_TIMEOUT_MS in telegram-api.ts.
  const text = c.caption || "[photo]";
  const downloadP = fetchImage(c.photo.file_id, c.u.update_id)
    .catch((e: unknown) => { console.error(`[poller] photo download failed for update ${c.u.update_id}: ${e}`); return null; });
  return { rec: baseRecord(c, text, true), p: downloadP, pathField: "image_path" };
}

// Plain text, or photo/document with no fetch fn wired (forward caption text only).
function plainRecord(c: MsgCtx): Inbound {
  const { m, photo, doc } = c;
  const text = photo ? (c.caption || "[photo]")
             : doc ? (c.caption || `[document: ${typeof doc.file_name === "string" ? doc.file_name : "file"}]`)
             : m.text;
  const replyText = replyToBotText(m);
  // caption:true iff the text came from a media caption (photo/doc present), else it
  // is a genuinely typed m.text (caption:false), the only auto-command-eligible shape.
  return baseRecord(c, text, !!(photo || doc), {}, {
    ...(Number.isSafeInteger(m.message_id) && m.message_id > 0 ? { message_id: m.message_id } : {}),
    ...(Number.isSafeInteger(m.reply_to_message?.message_id) && m.reply_to_message.message_id > 0 ? { reply_to_message_id: m.reply_to_message.message_id } : {}),
    ...(m.reply_to_message?.from?.is_bot === true ? { reply_to_bot: true } : {}),
    ...(replyText ? { reply_to_text: replyText } : {}),
  });
}

const REPLY_TEXT_MAX = 200;
function replyToBotText(m: any): string | undefined {
  const quoted = m.reply_to_message;
  if (quoted?.from?.is_bot !== true || typeof quoted.text !== "string") return undefined;
  return quoted.text.split("\n", 1)[0].trim().slice(0, REPLY_TEXT_MAX) || undefined;
}

// Await photo/document downloads concurrently, then write their inbox
// entries. The resolved path is only set when the download actually
// succeeded (consumer contract); a failed download degrades to caption-only
// forwarding, with documents also notifying the operator,
// best-effort: a notify failure is logged, never thrown (the
// inbox append already happened).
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

export async function ingestUpdates(root: string, updates: any[], allow: AllowFn = () => true, fetchImage?: FetchImageFn, fetchVoice?: FetchVoiceFn, fetchDoc?: FetchDocFn, notifyDocFail?: NotifyDocFailFn): Promise<void> {
  await mkdir(root, { recursive: true, mode: 0o700 });
  const offset = await loadOffset(root);
  let maxId = offset - 1;
  // Inbox entries ready to append immediately (no pending download).
  const ready: Inbound[] = [];
  // Photo + document updates: download started concurrently; inbox write happens after offset advance.
  const pendingMedia: PendingMedia[] = [];
  for (const u of updates) {
    if (typeof u.update_id !== "number" || u.update_id < offset) continue;   // dedup already-seen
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
  // Write all non-photo inbox entries.
  for (const rec of ready) {
    await appendLine(join(root, "inbound.jsonl"), JSON.stringify(rec));
  }
  await flushPendingMedia(root, pendingMedia);
  // Append-then-confirm preserved: the offset advances only after every accepted
  // inbound is durably in the inbox (a crash mid-batch re-delivers, never loses).
  // Concurrency (not an early offset) is the fix; each download is
  // already time-bounded at the API layer, so this await cannot hang unbounded.
  if (maxId >= offset) await saveOffset(root, maxId + 1);
}

// repair a beyond-EOF cursor BEFORE ingestUpdates appends
// this tick's messages, not after. ingestUpdates appends to inbound.jsonl;
// repairing after that append resets the cursor to the POST-append EOF,
// so the very messages just appended land BELOW the repaired cursor and
// are dropped along with the genuinely-lost ones. Repairing first means
// the tick's own appends land ABOVE the repaired cursor and are read
// normally by readNewLines below. readNewLines still calls this itself
// too (defence in depth), after a pre-ingest repair it just finds
// nothing left to repair.
//
// Extracted to a named, exported function so the
// ordering is a real seam a test can pin: calling repairCursorBeyondEof and
// ingestUpdates separately from a test (as bus.test.ts's ordering tests do)
// does not protect the poller's actual call site, moving the two lines in
// main() back below ingestUpdates would leave those tests green. The test
// for THIS function, in poller.test.ts, is what pins the production ordering.
export async function repairThenIngest(root: string, updates: any[], allow: AllowFn, fetchImage?: FetchImageFn, fetchVoice?: FetchVoiceFn, fetchDoc?: FetchDocFn, notifyDocFail?: NotifyDocFailFn, onCursorReset?: OnCursorReset): Promise<void> {
  await repairCursorBeyondEof(join(root, "inbound.jsonl"), join(root, "inbound.jsonl.cursor"), onCursorReset);
  await rotateConsumedLedger(join(root, "inbound.jsonl"), join(root, "inbound.jsonl.cursor"));
  await ingestUpdates(root, updates, allow, fetchImage, fetchVoice, fetchDoc, notifyDocFail);
}

export type DeliveredMsg = { from: number; chat_id: number; text: string; ts?: number; sender_chat?: number; reply_to_message_id?: number; reply_to_bot?: boolean; reply_to_text?: string; message_id?: number; forwarded?: boolean; caption?: boolean; image_path?: string; document_path?: string; document_name?: string; update_id?: number };

// True when the session inbox already holds a line stamped with this update_id:
// the record was enqueued before a crash stopped the inbound cursor ack, so the
// replay must not enqueue (or spawn) it a second time. With tailBytes only the
// end of the file is read: an unmarked enqueue is always the inbox's last line.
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

// Highest update_id already enqueued, persisted at the bridge root as "<id> <epoch ms>"
// so it survives the session inbox being consumed and truncated. A corrupt,
// missing or stale marker reads as undefined and the caller falls back to the
// full inbox check. Stale after a day: Telegram restarts update_id at a random
// value once a bot has been idle for a week, and a replay only follows a restart.
const HANDLED_HW_MAX_AGE_MS = 24 * 3600 * 1000;
const HANDLED_HW_INBOX_TAIL_BYTES = 64 * 1024;
async function readHandledHighWater(hwFile: string): Promise<number | undefined> {
  let raw = ""; try { raw = await readFile(hwFile, "utf8"); } catch { return undefined; }
  const m = /^(\d+) (\d+)$/.exec(raw.trim());
  if (!m) return undefined;
  const id = Number(m[1]), at = Number(m[2]);
  return Number.isSafeInteger(id) && Number.isSafeInteger(at) && Date.now() - at < HANDLED_HW_MAX_AGE_MS ? id : undefined;
}

// Append the message to the session inbox unless this update_id was already
// handled: at or below the persisted high-water mark, or still in the inbox.
// Returns false (nothing appended) for a replay.
async function appendInboxOnce(inboxFile: string, hwFile: string, line: string, msg: DeliveredMsg, fromOperator: boolean): Promise<boolean> {
  const id = msg.update_id;
  const hw = typeof id === "number" ? await readHandledHighWater(hwFile) : undefined;
  if (typeof id === "number" && hw !== undefined && id <= hw) return false;
  if (await inboxHasUpdate(inboxFile, id, hw === undefined ? undefined : HANDLED_HW_INBOX_TAIL_BYTES)) return false;
  await appendLine(inboxFile, JSON.stringify({ text: line, from: msg.from, ts: msg.ts ?? 0, ...(fromOperator ? { operator: true } : {}), ...(typeof id === "number" ? { update_id: id } : {}), ...(msg.image_path ? { image_path: msg.image_path } : {}), ...(msg.document_path ? { document_path: msg.document_path, document_name: msg.document_name } : {}) }));
  if (typeof id === "number") { try { await atomicWrite(hwFile, id + " " + Date.now()); } catch (e) { console.error("[poller] could not persist handled-update high-water mark: " + e); await unlink(hwFile).catch(() => {}); } }
  return true;
}
export type RunFn = (session: string, modelOverride?: ModelOverride) => Promise<void>;
// fromOperator selects the classifier's prompt framing,
// operator framing must not be told to a shared group's ordinary
// members, whose chatter is what the triage gate exists to filter.
export type TriageFn = (text: string, sessionLabel?: string, fromOperator?: boolean) => Promise<TriageVerdict>;
// Is this sender the operator (the GLOBAL allowFrom identity, the same one
// AutoGate.authorize uses), as opposed to some other member of a shared group?
// Kept a separate dep from AutoGate rather than reusing its authorize: the
// triage floor below is what keeps an operator message out of the drop path,
// and it must not silently die if the /arm surface is ever disabled or rewired.
// Takes the CHAT as well as the sender: an anonymous group-admin
// post carries GroupAnonymousBot instead of the operator's real id, so identity
// there is only decidable relative to the chat it was posted in. See
// gate.ts isOperatorIdentity for the rule.
export type OperatorFn = (fromId: number, chatId: number, senderChatId?: number) => boolean;

// Auto-command gate. `fire` is FIRE-AND-FORGET so a slow arm never
// blocks the ingest loop; `enabledOps` is parsed from TELEGRAM_AUTO_ACTIONS (empty by
// default ⇒ inert). `authorize(from, chat_id)` is the SELF-SUFFICIENT auth check: the
// SENDER must be the allowlisted operator (global allowFrom) AND the chat must be
// allowlisted (a DM or an allowlisted group). This authorizes `/arm` from the operator
// in a DM or an allowlisted group (groups carry distinct per-group context), refuses a
// non-operator member of a shared group, and does NOT depend on the upstream ingest
// gate as the chat-scope check (defense-in-depth, CR S1). Wired only in main(); absent
// in unit tests that don't exercise /arm.
export type AutoFire = (msg: DeliveredMsg, route: Extract<Route, { kind: "auto" }>) => void;
// afkSudo: the AFK sudo approve/deny route (afk-sudo-route.ts); true = consumed.
// configRestore: the /config backups|restore route (config-restore-route.ts); true = consumed.
export type AutoGate = { enabledOps: Set<string>; authorize: (from: number, chat_id: number) => boolean; fire: AutoFire; afkSudo?: (msg: DeliveredMsg) => boolean; configRestore?: (msg: DeliveredMsg) => boolean; peerReply?: (msg: DeliveredMsg) => Promise<boolean> };
// Under lockdown the line is not consumed: it falls through to the lockdown policy, which drops it.
// The MFA routes (afk sudo, config restore) run first; true = consumed.
const mfaRouteConsumed = (root: string, auto: AutoGate | undefined, msg: DeliveredMsg): boolean =>
  !lockdownEnabled(root) && (auto?.afkSudo?.(msg) === true || auto?.configRestore?.(msg) === true);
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
  if (chat === null || msg.chat_id !== chat || msg.from !== chat || lockdownEnabled(d.root)) return false;
  await d.reply(chat, PEER_MOVED_LINE);
  return true;
};

// Single-threaded dispatch: the poller calls handleInbound serially, so the
// "status === running" in-flight check needs no atomic CAS.
// isOperator defaults to "nobody is the operator" so every existing caller keeps
// the pure triage-gate behaviour; main() is the one production wiring.
// A LEADING `model:<value>` tag pins the bounded run's model (spec
// §3.A.5). Anchored at the start, so "model railway question" and "use
// model:sonnet please" are prose, not tags. The key is case-insensitive; the
// VALUE is strict, an unrecognised one is reported back rather than silently
// ignored, because a typo'd tag that reads as prose is indistinguishable from a
// tag that worked. The tag is consumed either way: the session never sees it.
const MODEL_VALUES = new Set<ModelOverride>(["opus", "sonnet", "haiku"]);
export function parseModelTag(text: string): { model: ModelOverride | null; rest: string; unknown: boolean } {
  const m = /^model:\s*(\S+)\s*/i.exec(text);
  if (!m) return { model: null, rest: text, unknown: false };
  const val = m[1].toLowerCase() as ModelOverride;
  const rest = text.slice(m[0].length);
  return MODEL_VALUES.has(val) ? { model: val, rest, unknown: false } : { model: null, rest, unknown: true };
}

// notifyChat: out-of-band reply channel for the DISPATCHER's own
// notices, things the session cannot report because they are decided before it
// spawns. Optional; unwired callers simply get no notice.
export type NotifyChatFn = (chatId: number, text: string) => Promise<void>;

// handleInbound's run seam carries the `explicit` flag through to the coalescer.
// A plain RunFn is still assignable (fewer parameters), so every existing caller
// and test stub is unaffected.
export type InboundRunFn = (session: string, modelOverride?: ModelOverride, explicit?: boolean) => Promise<void>;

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

// requireMention: does THIS chat's access.json group entry opt into
// @mention-only mode (gate.ts GroupPolicy.requireMention)? Defaults to "no
// group requires it" so every existing caller/test keeps today's behaviour;
// main() is the one production wiring, over the loaded Access.
export type RequireMentionFn = (chatId: number) => boolean;

// Does `text` @mention `botUsername` (case-insensitive, anywhere)? Telegram
// usernames are alnum/underscore, so a word-char is excluded on BOTH sides:
// trailing to stop `@foobot2` false-matching a mention of `@foobot`, leading
// (CR codex-2) to stop email-like embeds (`user@foobot`) reading as a mention.
// No message-entities check here, DeliveredMsg carries no entities field
// (poller.ts never asked getUpdates for them); a regex over the text is what
// the require-mention feature asked for as the fallback and is all there currently is to check.
// Telegram's standard command addressing (`/cmd@botusername`) is also
// accepted, the leading boundary above would
// otherwise reject it too, since the char before `@` is a word char.
export function mentionsBot(text: string, botUsername: string): boolean {
  const escaped = botUsername.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const bare = new RegExp(`(?<![A-Za-z0-9_])@${escaped}(?![A-Za-z0-9_])`, "i");
  const cmd = new RegExp(`(?<![A-Za-z0-9_])/[A-Za-z0-9_]+@${escaped}(?![A-Za-z0-9_])`, "i");
  return bare.test(text) || cmd.test(text);
}

// The journal record as handleInbound takes it; main() delivers every record through this.
export const inboundToDelivered = (i: Inbound): DeliveredMsg => ({ from: i.from, chat_id: i.chat_id, text: i.text, ts: i.ts, sender_chat: i.sender_chat, reply_to_message_id: i.reply_to_message_id, reply_to_bot: i.reply_to_bot, reply_to_text: i.reply_to_text, message_id: i.message_id, forwarded: i.forwarded, caption: i.caption, image_path: i.image_path, document_path: i.document_path, document_name: i.document_name, update_id: i.update_id });

// Under lockdown a button tap is dropped before the AFK sudo gate sees it.
export const afkTapUnlessLocked = <T>(root: string, tap: (t: T) => boolean) => (t: T): boolean => !lockdownEnabled(root) && tap(t);

// Closed chief verbs never fall through to an agent; lockdown also closes
// ordinary chat and the auto path. Keep the policy together before dispatch.
async function handleConsolePolicy(root: string, msg: DeliveredMsg, route: Route, tagged: boolean, fromOperator: boolean, consoleRoute?: ConsoleRouteGate, auto?: AutoGate, notifyChat?: NotifyChatFn): Promise<boolean> {
  const eligible = !tagged && consoleRoute && consoleRoute.authorize(msg.from, msg.chat_id) && msg.caption === false && !msg.forwarded;
  const reply: ConsoleReplyFn = (chat, text, name) => consoleRoute!.reply(chat, text, name, msg.message_id);
  if (route.kind === "lockdown" && consoleRoute?.authorize(msg.from, msg.chat_id) && msg.caption === false && !msg.forwarded) {
    await mkdir(root, { recursive: true });
    await atomicWrite(join(root, "lockdown"), "locked\n");
    await reply(msg.chat_id, "lockdown enabled — all Telegram agent dispatch dropped until reset at the station.");
    return true;
  }
  // Any entry, even a dangling symlink, locks; reset is station-local.
  if (lockdownEnabled(root)) {
    // Station policy: every sender stays blocked, but only the
    // operator is told why; nonoperators in a shared group get silence.
    if (consoleRoute) { if (consoleRoute.authorize(msg.from, msg.chat_id)) await reply(msg.chat_id, "locked, reset at the station"); }
    else if (notifyChat && fromOperator) await notifyChat(msg.chat_id, "locked, reset at the station");
    return true;
  }
  if (["fleet", "fleet-malformed", "lockdown", "console", "consoles", "approve"].includes(route.kind) && !eligible) return true;
  if (route.kind === "fleet-malformed") {
    await reply(msg.chat_id, "⚠️ malformed fleet command — nothing was queued. Use /go, /push or /halt with one label of 1–64 letters, digits, _ . or - (no ..).");
    return true;
  }
  const threadName = eligible && (route.kind === "chat" || route.kind === "followup") && !msg.text.trimStart().startsWith("/") && msg.reply_to_message_id != null
    ? await consoleReplyTarget(root, msg.chat_id, msg.reply_to_message_id) : null;
  const typedAuto = !tagged && route.kind === "auto" && auto?.authorize(msg.from, msg.chat_id) && msg.caption === false && !msg.forwarded;
  if ((eligible && (["fleet", "console", "consoles", "approve"].includes(route.kind) || threadName) || typedAuto) && staleConsoleCommand(msg.ts)) {
    if (consoleRoute) await reply(msg.chat_id, "⚠️ stale, resend — nothing was queued.");
    else if (notifyChat) await notifyChat(msg.chat_id, "⚠️ stale, resend — nothing was queued.");
    return true;
  }
  if (!eligible) return false;
  if (route.kind === "fleet") {
    await routeFleetCommand(root, msg, route, consoleRoute);
    return true;
  }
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

// OPERATOR-ONLY: an allow-listed group without a per-group allowFrom admits every
// member, and `stop` halts a running ticket session. status/sessions stay open:
// they are no-ops in handleInbound and reply with nothing.
async function handleStop(root: string, msg: DeliveredMsg, ticket: string, fromOperator: boolean, notifyChat?: NotifyChatFn): Promise<void> {
  if (!fromOperator) {
    if (notifyChat) {
      try { await notifyChat(msg.chat_id, "stop is operator-only"); }
      catch (e) { logRedacted(`[poller] stop refusal could not be delivered for chat ${redactChatId(msg.chat_id)}: ${e}`); }
    }
    return;
  }
  // A marker is consumed only by a turn that has work; on anything else it would eat the next message.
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

// OPERATOR-ONLY: an allow-listed group without a per-group allowFrom admits every
// member, so a ticket route from a non-operator must not create a session, spawn
// a run or un-park a failed one. A member may only append an untrusted follow-up
// to a session that already exists; makeRunFn declines to spawn on pending lines
// that carry no operator marker.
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

export async function handleInbound(root: string, msg: DeliveredMsg, run: InboundRunFn, auto?: AutoGate, triage: TriageFn = (text, sessionLabel, fromOperator) => classifyForSpawn(text, { sessionLabel, fromOperator }), isOperator: OperatorFn = () => false, notifyChat?: NotifyChatFn, requireMention: RequireMentionFn = () => false, botUsername?: string | null, consoleRoute?: ConsoleRouteGate): Promise<void> {
  // OPERATOR-ONLY (CR codex-adv-3). The tag is an operator instruction, and the
  // surrounding code treats it as one, but an allow-listed group WITHOUT a
  // per-group `allowFrom` admits every member, so any member could prepend
  // `model:opus` and override triage's haiku cost control, spending the
  // operator's reserved quota. Resolved ONCE here and reused by the triage floor
  // below, so the two can never disagree on who the sender is. For a
  // non-operator the tag is not parsed at all: the text stays verbatim and
  // routes as ordinary prose, which is the conservative direction (a
  // `model:`-prefixed message from a member is answered, just not re-modelled).
  // An afk-sudo approve/deny line is consumed before anything else can queue it,
  // so its TOTP code never reaches an inbox or a run.
  if (await takenBeforeRouting(root, auto, msg, consoleRoute)) return;
  const fromOperator = isOperator(msg.from, msg.chat_id, msg.sender_chat);
  const NO_TAG = { model: null as ModelOverride | null, rest: msg.text, unknown: false };
  const tag = fromOperator ? parseModelTag(msg.text) : NO_TAG;
  const tagged = tag.model !== null || tag.unknown;
  const route = classify(tag.rest, botUsername);
  // Non-DM chats (negative chat_id = group/channel) get their own session keyed
  // by chat_id so meta.chat_id pins replies to that chat, not the operator DM.
  // "_" not ":", the session id is an NTFS directory name.
  // Hoisted ahead of the control/auto branches below: the
  // require-mention gate needs `session` for its log line and must run before
  // BOTH of them, a pure derivation, so moving it costs nothing.
  const chatSession = msg.chat_id < 0 ? `group_${msg.chat_id}` : "__chat__";
  // A non-eligible auto-command (group / caption / disabled-op) routes as chat.
  const session = (route.kind === "chat" || route.kind === "auto" || route.kind === "console") ? chatSession : ("ticket" in route ? route.ticket : chatSession);
  // REQUIRE-MENTION GATE. access.json's per-group `requireMention`
  // flag (gate.ts GroupPolicy) opts a group into @mention-only mode. The
  // grow-tent groups share their chat with luna_grow_bot (a hermes gateway)
  // and a message not addressed to THIS bot by @mention is not ours to answer.
  // Absolute and blanket: placed before the control-verb and auto-command
  // branches AND before the triage call and the operator floor
  // further down, the floor exists to protect the OPERATOR's own chatter
  // from triage misclassification, not to rescue a message aimed at a
  // different bot. An unmentioned /arm in a require_mention group is also
  // dropped by this (acceptable: those commands aren't used in tent groups).
  // Fails OPEN when the bot's own username could not be resolved at startup
  // (botUsername falsy), every group behaves exactly as before rather than
  // silently going quiet everywhere. Mirrors the triage-gate drop semantics:
  // dropped permanently, nothing written to inbox.jsonl.
  if (msg.chat_id < 0 && botUsername && requireMention(msg.chat_id) && !mentionsBot(msg.text, botUsername)) {
    logRedacted(`[poller] require-mention drop for ${session}`);
    return;
  }
  if (await handleConsolePolicy(root, msg, route, tagged, fromOperator, consoleRoute, auto, notifyChat)) return;
  // control verbs act directly; minimal handling for v2.2 (status/sessions/stop)
  if (route.kind === "control") {
    if (route.verb === "stop" && "ticket" in route) {
      await handleStop(root, msg, route.ticket, fromOperator, notifyChat);
    }
    return; // status/sessions reporting is wired in the main loop (replies via outbox)
  }
  // Auto-command: a message AUTHORIZED by auto.authorize(from, chat_id),
  // the sender is the allowlisted operator (global allowFrom) AND the chat is
  // allowlisted (DM or allowlisted group); a non-operator member of a shared group is
  // refused (fix C1), that is genuinely TYPED (caption===false, a media-caption/voice
  // /arm is refused, fix C2) and an ENABLED op is invoked DIRECTLY by the trusted bridge,
  // the agent never sees it. The forwarded-refuse decision lives in handleAutoCommand.
  // Any condition false ⇒ falls through to ordinary (powerless) chat below (so a
  // non-operator/caption/disabled-op /arm is just chat).
  // `!tagged`: the auto gate's safety rests on a WHOLE-message match
  // by the operator. Consuming a leading tag and then matching the remainder
  // would turn `model:x /arm …` into an accepted /arm, quietly widening what
  // counts as a whole message. A tagged auto-command falls through to ordinary
  // chat instead. The tag is an agent-routing hint, never an entry to the
  // trusted path.
  // `/confirm` is not an op of its own: it is live while any
  // confirm-coded op is enabled, and it can only run what that op issued.
  const opEnabled = auto && (auto.enabledOps.has(route.kind === "auto" ? route.op : "")
    || (route.kind === "auto" && route.op === "confirm" && [...CONFIRM_OPS].some((op) => auto.enabledOps.has(op))));
  if (!tagged && route.kind === "auto" && auto && auto.authorize(msg.from, msg.chat_id) && msg.caption === false && opEnabled) {
    auto.fire(msg, route);
    return;
  }
  // CHEAP TRIAGE GATE, runs BEFORE the message is enqueued. The
  // session id is a pure derivation (above), so the gate needs no session I/O.
  // On ignore/ack the message is DROPPED PERMANENTLY: nothing is written to
  // inbox.jsonl, the consumed cursor never moves, and a later deliverAllPending
  // has nothing to resurrect, triage is truthful rather than a no-op (the prior
  // order appended the line first, so the main loop's unconditional
  // deliverAllPending re-spawned the "ignored" chatter in the same poll tick).
  // Deliberate tradeoff: chatter triaged away is dropped, not delayed; a crash
  // mid-triage loses only that one piece of chatter, and the classifier is
  // fail-open (any error → spawn-high) so a real failure still enqueues + spawns.
  // An unknown tag is reported by the DISPATCHER, not the session: the session
  // never sees the tag (it is stripped below), so it cannot report a rejection
  // it has no knowledge of. Best-effort, a failed notice must not cost the
  // message, which is still processed on the default model.
  if (tag.unknown && notifyChat) {
    try { await notifyChat(msg.chat_id, `unknown model tag — using the default model (valid: opus, sonnet, haiku)`); }
    catch (e) { logRedacted(`[poller] unknown-model-tag notice could not be delivered for chat ${redactChatId(msg.chat_id)}: ${e}`); }
  }
  let modelOverride: ModelOverride | undefined;
  if (msg.chat_id < 0 && (route.kind === "chat" || route.kind === "auto") && process.env.TELEGRAM_TRIAGE !== "off") {
    // fromOperator is resolved ONCE at the top of this function and used by the
    // classifier's framing, the floor, AND the model-tag gate, they must agree
    // on who the sender is.
    const verdict = await triage(tag.rest, session, fromOperator);
    // OPERATOR FLOOR. The drop above is for shared-group CHATTER;
    // The triage gate exists to cut resource spam, never to filter the operator. When
    // the sender IS the operator this is a message addressed to the agent, so an
    // ignore/ack is a misclassification that costs the message with no trace,
    // exactly the incident: `try again..` and `didn't understand the cosmetic
    // item…` classified `ignore`, and `why didn't we got an answer on last
    // messagE?` classified `ack`, i.e. the complaint about the drop was eaten by
    // the same drop. Floored, not overridden: verdicts at or above spawn-low are
    // untouched, so the classifier still picks cheap-vs-full model as before.
    // SCOPE, precisely: this removes the TRIAGE drop. Crash durability is
    // ingestBatch's job: it advances inbound.jsonl.cursor only after this handler
    // returns, so a crash before the inbox append re-delivers the record.
    // Logged when it fires (panel CR glm-1): a rescue is exactly as invisible as
    // the drop it replaces, and "why did this spawn?" is the question the next
    // triage misclassification will be debugged from. Same stream as the drop
    // line below, so the supervisor log shows both sides of the gate.
    const operatorFloor = fromOperator && (verdict === "ignore" || verdict === "ack");
    const floored: TriageVerdict = operatorFloor ? "spawn-low" : verdict;
    if (operatorFloor) logRedacted(`[poller] triage ${verdict} → spawn-low (operator floor) for ${session}`);
    switch (floored) {
      case "ignore":
      case "ack":
        logRedacted(`[poller] triage ${verdict}: dropped (never enqueued) for ${session}`);
        return;
      case "spawn-low":
        modelOverride = "haiku";
        break;
      case "spawn-high":
        break;
      // exhaustive (mirrors noticeText): a future 5th verdict is a compile error,
      // not a silent fall-through that spawns untriaged.
      default:
        return ((_: never) => { throw new Error(`unhandled triage verdict: ${String(_)}`); })(floored);
    }
  }
  if ("ticket" in route && !fromOperator) { await handleMemberTicketRoute(root, msg, route, notifyChat); return; }
  const { created } = await ensureSession(root, session);
  let meta = await readMeta(root, session);
  if (created || !meta) {
    meta = { chat_id: msg.chat_id, status: "idle", last_run_pid: null, last_run_at: null,
             task_name: route.kind === "dispatch" ? route.ticket : null, retry_at: null };
    await writeMeta(root, session, meta);
  } else if (meta.status === "failed") {
    // a NEW operator message un-parks a retry-capped session
    meta = { ...meta, status: "idle", fail_count: null };
    await writeMeta(root, session, meta);
  }
  // PRECEDENCE: an explicit operator tag > triage's override >
  // the TELEGRAM_CLAUDE_MODEL default. Applied after triage so the tag wins;
  // triage's cheap-model verdict is a cost heuristic, the tag is an instruction.
  if (tag.model) modelOverride = tag.model;
  // `tag.rest`, not msg.text: the tag is dispatcher syntax, so the session must
  // not see it (it would read as part of the request, and on an unknown tag it
  // would be a stale instruction the run cannot act on).
  const line = route.kind === "followup" ? route.text : tag.rest;
  if (!(await appendInboxOnce(join(sessionDir(root, session), "inbox.jsonl"), join(root, "handled-update.hw"), line, msg, fromOperator))) { logRedacted("[poller] update " + msg.update_id + " already handled for " + session + " — replay skipped"); return; }
  // Everything above this line can throw BEFORE the append, and handleBatch's
  // drop notice ("could not be queued, please resend") is truthful for those.
  // The dispatch below is AFTER the message is durable, so its failure must not
  // escape wearing that label (CR coderabbit-1): telling the operator to resend
  // an already-enqueued message manufactures a duplicate. Reachable, not
  // theoretical, with TELEGRAM_BATCH_QUIET_MS=0 the coalescer awaits dispatch
  // inline, so a rejection propagates straight out of here. deliverAllPending
  // is the existing recovery path for exactly this: the line is in the inbox.
  if (meta.status === "idle" || meta.status === "done") {
    try {
      await run(session, modelOverride, !!tag.model);
    } catch (e) {
      logRedacted(`[poller] dispatch after enqueue failed for ${session} — message is durable, deliverAllPending will re-serve it: ${e}`);
    }
  }
}

// Map the auto-action.sh exit code to an audit result label. OP-AWARE:
// merge-public relays merge-public-on-green.sh's OWN rc
// space (0=merged, 12=no-open-pr, 15=head-moved, 16=not-green), which is disjoint
// from arm-resume's, so an irreversible successful public merge is logged as
// `merged`, not the arm-specific `armed`, and its refusal states keep their
// meaning for forensic/result-keyed queries.
function auditResult(op: string, rc: number): string {
  // restart has its own two-value space: it either got far enough to
  // fire (0) or it did not. There is no "succeeded" beyond that, by the time a
  // restart has actually happened this process is gone and cannot log anything.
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
  switch (rc) {   // arm-resume
    case 0:  return "armed";
    case 3:  return "no-match";
    case 4:  return "ambiguous";
    case 5:  return "already-armed";
    default: return "error";
  }
}

// restart: invoked AFTER the ack has been appended + audited, because
// it takes down the transport that would deliver them. Returns the fire result; it
// does not return at all on the rung-1 happy path (the process exits).
export type RestartFn = (rung: string) => Promise<{ rc: number; message: string }>;

export type AutoCommandDeps = {
  runScript: RunScriptFn;
  reply: (chat_id: number, text: string) => Promise<void>;
  audit: (f: AuditFields) => Promise<void>;
  restart?: RestartFn;
  now?: () => number;   // ms clock for the break-glass confirm expiry (tests inject it)
  // The ops enabled NOW: /confirm refuses a pending op that was disabled since
  // its code was issued (the pending file outlives a restart). Absent = none.
  enabledOps?: Set<string>;
};

// Break-glass confirm codes. One pending challenge per bridge
// root, bound to the chat and the operator that asked, valid 5 minutes. A new
// op replaces it. Any /confirm consumes it first (rename, read, unlink), so a
// wrong code burns it and a right one can never run twice.
export const CONFIRM_TTL_MS = 5 * 60_000;
type PendingConfirm = { code: string; chat_id: number; user: number; op: string; arg: string; time: string; expires: number; rule?: string };
const pendingPath = (root: string) => join(root, "break-glass-pending.json");

// The exact rule text the /allow-rule id resolves to, shown in the confirm prompt
// so the operator approves the text, not just an id. Same registry
// and validity test as break-glass.sh (a string with no control characters: the
// Unicode Cc class plus U+2028/U+2029, an explicit set on both sides), but
// read with JSON.parse: a registry it rejects (BOM, two documents) or an id with
// no valid rule returns null and NO confirm code is issued, so the shell's more
// lenient jq read never resolves a rule the operator did not see. A rule with a
// lone surrogate is refused too (jq reads it as U+FFFD, JSON.parse keeps it), and
// on /confirm the shell is handed the sha256 of the approved text and refuses a
// registry whose text differs.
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
  // The text the operator is shown is the text the code approves.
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

// The auto-command flow. Run FIRE-AND-FORGET off the ingest loop (via
// the gate's `fire`) so a slow `--time smart` arm can't stall polling. A FORWARDED /arm
// is refused + audited (the injection kill-switch, `root` reserved for future use);
// otherwise the bridge invokes auto-action.sh and relays the result. Every attempt,
// executed OR refused, is audited.
export async function handleAutoCommand(root: string, msg: DeliveredMsg, route: Extract<Route, { kind: "auto" }>, deps: AutoCommandDeps): Promise<void> {
  const nowMs = deps.now ?? (() => Date.now());
  // The AUDIT is the security event and is written FIRST; the operator reply is
  // best-effort and must NEVER swallow the audit (CR I1: a reply-delivery failure
  // after a successful privileged arm would otherwise leave no durable record).
  const reply = async (text: string) => {
    try { await deps.reply(msg.chat_id, text); }
    catch (e) { logRedacted(`[poller] auto-action reply could not be delivered for chat ${redactChatId(msg.chat_id)}: ${e}`); }
  };
  if (msg.forwarded === true) {
    await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: true, op: route.op, arg: route.arg, time: route.time, rc: -1, result: "refused-forwarded" });
    await reply("⚠️ forwarded commands are not executed");
    return;
  }
  // Break-glass ops and their /confirm are DM-only (judge ruling): a
  // private chat is the one where chat_id === from. A group /confirm still burns
  // the pending code, so a code seen in a group can never be replayed.
  if ((BREAK_GLASS_OPS.has(route.op) || route.op === "confirm") && msg.chat_id !== msg.from) {
    if (route.op === "confirm") await takeConfirm(root);
    await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, time: route.time, rc: -1, result: "refused-group" });
    await reply("⚠️ break-glass ops run only in your private chat with the bot; nothing ran");
    return;
  }
  // restart is executed IN THIS PROCESS, not by auto-action.sh: rung 1
  // must exit the caller. For rung 1 ORDERING IS LOAD-BEARING: ack, then audit, THEN fire. The reply is an
  // outbox APPEND (durable on disk); the running poller never gets to flush it,
  // because firing is exactly what kills the transport. The respawned poller drains
  // outbox.jsonl on its next tick, so the operator sees the ack a second or two
  // later. Fire first and the operator watches the bridge go silent with no
  // confirmation it heard them.
  if (route.op === "restart") {
    if (!deps.restart) {
      await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, time: route.time, rc: 20, result: auditResult(route.op, 20) });
      await reply("⚠️ restart is not wired in this poller build");
      return;
    }
    // `/restart full` has no executor: report its refusal, never ack a restart
    // that is not happening.
    if (route.arg === "full") {
      const refused = await deps.restart(route.arg);
      await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, time: route.time, rc: refused.rc, result: auditResult(route.op, refused.rc) });
      await reply(refused.message);
      return;
    }
    await reply("♻️ restarting the Telegram bridge");
    await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, time: route.time, rc: 0, result: auditResult(route.op, 0) });
    const out = await deps.restart(route.arg);
    // Only reached when the fire FAILED (a successful rung 1 never returns).
    // Surface the rc rather than leaving the operator with an ack and a bridge
    // that never went away, a silent no-op here is indistinguishable from a
    // slow restart.
    if (out.rc !== 0) {
      await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, time: route.time, rc: out.rc, result: auditResult(route.op, out.rc) });
      await reply(out.message);
    }
    return;
  }
  // Break-glass: a confirm-coded op only issues a code here; the
  // code is never audited. `/confirm` runs the op the code was issued for.
  if (CONFIRM_OPS.has(route.op)) {
    if (route.op === "allow-rule" && allowRuleText(route.arg) === null) {
      await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, time: route.time, rc: -1, result: "confirm-refused" });
      await reply(`⚠️ allow-rule ${route.arg}: no reviewed rule for this id (or the registry is unreadable). No confirm code issued.`);
      return;
    }
    const { code, rule: ruleShown } = await issueConfirm(root, msg, route, nowMs());
    await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, time: route.time, rc: 0, result: "confirm-issued" });
    await reply(`🔐 ${route.op}${route.arg !== "-" ? ` ${route.arg}` : ""}${route.op === "allow-rule" ? ruleShown : ""}${route.time === "bypass" ? " --hook-bypass" : ""}: send /confirm ${code} within 5 minutes to run it. Any other /confirm cancels it.`);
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
    // allow-rule: the executor is bound to the exact text the operator approved;
    // the time slot, unused by this op, carries its sha256.
    const time = p.op === "allow-rule" && p.rule
      ? createHash("sha256").update(p.rule.slice(RULE_SHOWN_PREFIX.length), "utf8").digest("hex")
      : p.time;
    route = { kind: "auto", op: p.op as "revert-main", arg: p.arg, time };
  }
  const res = await dispatchAutoAction({ runScript: deps.runScript }, route);
  await deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: false, op: route.op, arg: route.arg, resolved: res.resolved, backups: res.backups, time: route.time, rc: res.rc, result: auditResult(route.op, res.rc) });
  await reply(res.message);
}

// The real restart executor. Injected into handleAutoCommand so the
// unit tests never bounce anything.
//
// Rung 1, exit 0. supervisor.ts's main() loop respawns the poller immediately and
// rewrites the pidfile; a >5s run resets its immediate-crash counter, so a healthy
// bridge never walks toward POLLER_MAX_FAILS. This picks up anything re-read from
// a FILE at startup (that includes TELEGRAM_AUTO_ACTIONS) but NOT
// a changed User-scope env var: the respawn inherits the supervisor's environment,
// frozen when the operator's shell launched it.
//
// `/restart full` (rung 2) has no executor on any platform: it answers rc 20
// (restart-unsupported) and the operator restarts the bridge by hand.
export function makeRestart(deps: { exit?: (code: number) => never } = {}): RestartFn {
  const exit = deps.exit ?? ((code: number) => process.exit(code));
  return async (rung: string) => {
    if (rung !== "full") {
      console.error("[poller] /restart: exiting 0 — the supervisor will respawn the poller");
      exit(0);
      return { rc: 0, message: "" };   // unreachable in prod; keeps the type honest for tests
    }
    return { rc: 20, message: "⚠️ `/restart full` is not supported here; use `/restart` (poller bounce) or restart the bridge manually" };
  };
}

// tail: last chunk of the run's stdout+stderr, persisted to run.log
// blocked: the run failed because the API blocked the model's OUTPUT under the
// content-filtering policy (deterministic, retrying replays the same block).
export type RunResult = { code: number; capped: boolean; blocked?: boolean; timedOut?: boolean; pid: number; tail?: string };
export type Runner = () => Promise<RunResult>;
export type NowFn = () => string;   // ISO timestamp (injected for tests / resume-slot in prod)

// Run one bounded session run and settle meta. Three outcomes:
//   * BLOCKED (content-filter) -> park status=failed directly, no retry_at,
//     fail_count cleared. The block is deterministic (every retry replays the same blocked
//     output), so it parks immediately as "failed" in ONE settle write, it never transits
//     the transient "capped" back-off (which would mislabel it + invite the pointless retry
//     loop). A NEW operator message un-parks it via handleInbound's failed->idle reset.
//   * UNsuccessful, not blocked (cap OR non-zero exit, incl. timeout=-1 / crash) -> back
//     off: status=capped + retry_at. Treating any non-zero exit like a cap is what keeps the
//     message durable, the caller commits the inbox cursor only on a successful run, so a
//     crashed/timed-out run leaves it uncommitted and `deliverAllPending` re-runs the same
//     pending at retry_at instead of dropping it (the "capped" status doubles as the generic
//     back-off state). (Re-running on still-queued inbox is the MAIN LOOP's job, not here.)
//   * Successful (clean exit, no cap, no block) -> idle.
// `retryAt` defaults to `now` (a pure settle timestamp for tests); prod passes now + RETRY_MS
// so an unsuccessful run backs off instead of re-spawning immediately.
export async function runAndSettle(root: string, session: string, run: Runner, now: NowFn = () => new Date().toISOString(), retryAt: NowFn = now): Promise<RunResult> {
  let meta = await readMeta(root, session);
  if (!meta) return run();   // defensive; shouldn't happen (session created before RUN)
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

// Send-then-commit: send each complete outbox line, advance the byte-cursor only
// AFTER the send resolves (at-least-once on crash). Per-chat throttle is the caller's job.
// An outbox line may carry document_path (+ caption) instead of text; it is
// delivered through sendDoc (sendDocument in prod) to the session's own chat. A document
// that cannot be delivered (no sender, missing/oversize file, Bot API refusal) is told to
// the chat as a text notice (never a silent drop), and the cursor still advances.
// `expectSha256`: the digest send-file recorded; the sender refuses the file unless the bytes it holds match.
export type SendDocFn = (chat_id: number, path: string, caption?: string, expectSha256?: string, signCopy?: boolean) => Promise<boolean>;
export const SIGN_COPY_KIND = "spec-cc";
export const MAX_DOC_BYTES = 50 * 1024 * 1024;

// Operator decision 700: a spec or plan page reaches the operator only through the chief's
// send-file, which checks the critic first and then queues a line tagged `via: "send-file"` with the sha256
// of the file it copied. A tagged line goes only if the bytes the document sender holds have that sha256
// (makeSendDoc compares them before the upload). An untagged line goes unless the file is a page type;
// the bridge sends a report as .txt, .pdf, .png, .csv, .json or plain text.
export const SEND_FILE_VIA = "send-file";
const PAGE_TYPE = /\.(html?|md|markdown)$/i;
const untaggedPageRefusal = (path: string): string | null => PAGE_TYPE.test(path)
  ? `⚠️ ${basename(path)} was not sent: a spec or plan page reaches the operator only through the chief's send-file, which checks its critics first. A bridge report goes as .txt, .pdf, .png, .csv or .json, or as plain text.`
  : null;

type OwedOut = { console: string; request_id: string; text: string; request_hash: string; reply_to_message_id?: number; markup?: object; format?: boolean; fallback_chat?: unknown; fallback_group?: unknown };
const OWED_DM_FALLBACK_AFTER = 3;
async function sendOwedPart(root: string, chat: number, out: OwedOut, retryPath: string,
  receipt: (id: string, hash: string) => Promise<number | null>, receivedThisPass: Set<string>, send: SendFn): Promise<boolean> {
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
        const dm = out.fallback_chat;
        if (received === null && attempts >= OWED_DM_FALLBACK_AFTER && typeof dm === "number" && Number.isSafeInteger(dm) && dm > 0 && chat < 0) {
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

async function queueGroupFallback(root: string, out: { text?: string; fallback_chat?: unknown; fallback_group?: unknown; fallback_console?: unknown }, messageId: unknown): Promise<void> {
  const dm = out.fallback_chat;
  if (typeof messageId === "number" || typeof dm !== "number" || !Number.isSafeInteger(dm) || dm <= 0) return;
  const text = `(the ${groupNameOf(out)} group did not take this) ${out.text ?? ""}`;
  await replyViaOutbox(root, dm, text, typeof out.fallback_console === "string" ? out.fallback_console : undefined, undefined, undefined, undefined, undefined, true);
}

const GROUP_SEND_TRIES = 3;
type GroupOut = { text?: string; kind?: unknown; console?: string; reply_to_message_id?: number; markup?: object; format?: boolean; fallback_chat?: unknown; fallback_group?: unknown; fallback_console?: unknown };
async function sendRerouted(root: string, chat: number, out: GroupOut, send: SendFn, sleep: (ms: number) => Promise<void>): Promise<void | number> {
  const dm = out.fallback_chat;
  if (typeof dm !== "number" || !Number.isSafeInteger(dm) || dm <= 0) return send(chat, out.text ?? "", out.reply_to_message_id, out.markup, out.format === true);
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

export async function flushOutboxes(root: string, send: SendFn, sendDoc?: SendDocFn, sleep: (ms: number) => Promise<void> = (ms) => Bun.sleep(ms)): Promise<void> {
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
      const listed = await readdir(sessionDir(root, s)).catch((e: unknown) => { logRedacted("[poller] outbox markers unreadable, reclaim skipped for " + s + ": " + e); return null; });
      for (const n of listed ?? []) {
        const marker = /^outbox\.jsonl\.sent-(\d+)$/.exec(n);
        if (marker && Number(marker[1]) < start) await unlink(join(sessionDir(root, s), n)).catch((e: NodeJS.ErrnoException) => { if (e.code !== "ENOENT") throw e; });
      }
      if (start >= Buffer.byteLength(buf, "utf8")) { if (listed) await withOwedOutboxLock(root, () => truncateFullyConsumed(file, curFile)); continue; }   // fully sent → reclaim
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
          let out: { text?: string; kind?: unknown; console?: string; request_id?: string; request_hash?: string; reply_to_message_id?: number; markup?: object; format?: boolean; document_path?: string; caption?: string; via?: unknown; sha256?: unknown; fallback_chat?: unknown; fallback_group?: unknown; fallback_console?: unknown } | null = null;
          try { out = JSON.parse(ln); } catch {}
          if (out && (out.request_id !== undefined || out.request_hash !== undefined)) {
            if (!(typeof out.console === "string" && consoleInboxPath(root, out.console) && typeof out.request_id === "string" && /^[a-f0-9]{64}-[0-9]+$/.test(out.request_id)
                && typeof out.request_hash === "string" && /^[a-f0-9]{64}$/.test(out.request_hash) && typeof out.text === "string")) {
              blocked = true;
              logRedacted("[poller] owed row needs reconciliation at byte " + pos + " of " + file);
              pos += bytes;
              continue;
            }
            const retryPath = file + ".retry-" + out.request_id;
            if (!await sendOwedPart(root, meta.chat_id, out as OwedOut, retryPath, receipt, receivedThisPass, send)) blocked = true;
            pos += bytes;
            if (!blocked) await atomicWrite(curFile, String(pos));
            continue;
          }
          // Sparse completion markers let ordinary rows pass an owed failure
          // without resending them on every pass through the retained prefix.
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
            const messageId = await sendRerouted(root, meta.chat_id, out, send, sleep);
            if (typeof messageId === "number") await rememberSent(root, meta.chat_id, messageId, { console: out.console, kind: typeof out.kind === "string" ? out.kind : undefined, text: out.text ?? "" });
            await queueGroupFallback(root, out, messageId);
          }
          if (blocked) await atomicWrite(sentPath, sentHash);
          }
        }
        pos += bytes;
        if (!blocked) {
          await atomicWrite(curFile, String(pos));       // commit only the settled prefix
          if (ln.trim()) await unlink(file + '.sent-' + rowStart).catch((e: NodeJS.ErrnoException) => { if (e.code !== 'ENOENT') throw e; });
        }
      }
    } catch (e) { logRedacted("[poller] flush failed for " + s + ": " + e); continue; }
  }
}

// On poller start: any session marked running whose pid is dead -> reset to idle so it can re-RUN.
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

// Drive ONE ingest batch, isolating each record.
// A throw escaping this loop would kill the poller (the main loop wraps only
// getUpdates in a catch) AND take every LATER record of the batch with it. Those
// later records include operator messages that never reached the triage floor.
// handleInbound's own I/O is the reachable thrower here
// (ensureSession / writeMeta / appendLine, EPERM, ENOSPC, EISDIR); triage
// itself is fail-open. Losing ONE record loudly beats losing the rest silently.
// A dropped record is still acked (see below), so a persistent fault cannot
// re-deliver the same record forever.
// onDrop makes the drop VISIBLE instead of merely survivable.
// Containing the throw traded a loud crash-loop for a quiet one: before, a
// persistent session-storage fault killed the poller over and over, which at
// least LOOKED broken; contained, it would consume and discard batch after batch
// while the bridge looked healthy, the precise failure signature this ticket
// exists to kill. So a drop tells the chat it happened. main() wires onDrop to a
// DIRECT Telegram send rather than the session outbox, precisely so the notice
// shares no state with the I/O whose failure it is reporting. onDrop's own
// failure is caught and logged: a notice that cannot be delivered must not
// abort the batch and strand the records behind it.
// onDrop is FIRE-AND-FORGET BY SIGNATURE, it returns void and is never awaited.
// The notice goes over the network, and sendMessage
// retries up to 5x honouring Telegram's UNCAPPED retry_after; awaiting it here
// would let one rate-limited chat stall every later record in a batch the cursor
// has already consumed, and a restart while blocked would lose them for good.
// Declaring it void puts that guarantee in the seam instead of in the caller's
// good behaviour: a notifier that never settles cannot block the loop, because
// the loop does not wait for it. Same reason AutoGate.fire is fire-and-forget.
// `ack(i)` runs after record i was handled OR dropped (a drop is loud and
// final, so it must not wedge the cursor), never before: that ordering is what
// makes ingest at-least-once. A failed ack is logged and the loop continues; the
// record is simply re-delivered next pass and the inbox update_id check absorbs it.
export async function handleBatch(
  fresh: Inbound[],
  handle: (rec: Inbound) => Promise<void>,
  onDrop?: (rec: Inbound, err: unknown) => void,
  ack?: (index: number) => Promise<void>,
): Promise<void> {
  for (const [idx, rec] of fresh.entries()) {
    try {
      await handle(rec);
    } catch (e) {
      // update_id is the replay key: without it the log names no
      // specific message, so a post-mortem cannot tell WHICH message was lost.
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

// One ingest pass with a per-record cursor: peek, handle each record, and move
// inbound.jsonl.cursor to the end of that record only once it is handled. A crash
// mid-batch re-delivers the unacked suffix on the next pass. Lines that are not
// records (blank, unparseable) are committed with the batch tail.
export async function ingestBatch(root: string, handle: (rec: Inbound) => Promise<void>, onDrop?: (rec: Inbound, err: unknown) => void, onCursorReset?: OnCursorReset): Promise<void> {
  const cursorFile = join(root, "inbound.jsonl.cursor");
  const { records, ends, start, consumed } = await peekNewLines<Inbound>(join(root, "inbound.jsonl"), cursorFile, onCursorReset);
  await handleBatch(records, handle, onDrop, (i) => commitCursorPos(cursorFile, ends[i]));
  if (consumed > (ends.length ? ends[ends.length - 1] : start)) await commitCursorPos(cursorFile, consumed);
}

// Overlap guard: drops a call if a prior invocation is still in flight.
// Ensures at-most-one concurrent execution; errors are logged so a reject can't wedge the flag.
export function guarded(task: () => Promise<void>): () => void {
  let inFlight = false;
  return () => {
    if (inFlight) return;   // drop overlapping call
    inFlight = true;
    task().catch((e) => { console.error("[poller] guarded task failed: " + e); }).finally(() => { inFlight = false; });
  };
}

// Per-tick delivery scan: for every session, run any pending inbox lines via
// runFn: telegram backlog, IPC bus-send (T6), or a due-capped retry. A capped
// session is SKIPPED until its retry_at passes, so the cap backoff holds;
// every other session is run (runFn no-ops when nothing is pending).
// isHeld: a session whose burst is still inside its quiet window
// is SKIPPED here. Without this the coalescer would be pointless, handleInbound
// appends the line and holds the dispatch, then this scan, running later in the
// SAME tick, would fire the run immediately and split the burst exactly as
// before. The hold is bounded (max-hold cap), and the coalescer releases it on
// an accepted dispatch, so a session can never be skipped here indefinitely.
// A DEFERRED dispatch is re-held on purpose (see flushDue) so the burst's model
// override survives the retry, that keeps the session skipped here for as long
// as the dispatcher is refusing it, which is precisely while a run for it is
// already in flight or the concurrency cap is full. Both clear on their own, and
// the coalescer retries every tick, so it is still bounded.
export async function deliverAllPending(root: string, runFn: (session: string) => Promise<unknown>, now: Date, sessions: () => Promise<string[]>, isHeld: (s: string) => boolean = () => false): Promise<void> {
  for (const s of await sessions()) {
    const m = await readMeta(root, s);
    if (!m) continue;
    if (m.status === "capped" && !isRetryDue(m, now)) continue;
    if (m.status === "failed") continue;   // retry cap exhausted, only a new message un-parks
    if (isHeld(s)) continue;               // burst still landing, the coalescer owns this dispatch
    await runFn(s);
  }
}

// Pure: a capped session is due for retry once its retry_at timestamp has passed.
export function isRetryDue(meta: Meta, now: Date): boolean {
  return meta.status === "capped" && !!meta.retry_at && new Date(meta.retry_at).getTime() <= now.getTime();
}

const isAlive = (pid: number) => { try { process.kill(pid, 0); return true; } catch { return false; } };

// Peek-then-commit for inbox consumption (mirrors the outbox send-then-commit).
// peekPending writes the new (unconsumed) inbox lines into a fresh inbox.pending.jsonl
// the run will read, WITHOUT advancing the consumed cursor, and returns the count plus
// the byte position to commit. A capped/failed run that never commits can re-peek the
// SAME pending instead of losing it. Poller-owned cursor: inbox.jsonl.consumed.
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

// Commit the consumed cursor AFTER a clean run, so the peeked pending is now consumed.
export async function commitPending(root: string, session: string, nextPos: number): Promise<void> {
  await atomicWrite(join(sessionDir(root, session), "inbox.jsonl.consumed"), String(nextPos));
}

// Build the runFn the poller uses to spawn a bounded COLD `claude` run per session and
// settle it (not a warm stdin-pipe primitive, which never
// drove a turn: interactive `claude` only processes + replies at EOF, never on a newline
// written to a still-open stdin pipe). Each run reads ONLY the pending slice
// (peekPending's inbox.pending.jsonl), never the whole inbox; stdin is closed (EOF) so the
// child does one turn, appends its reply to outbox.jsonl, and exits. buildPrompt passes
// context.md so a cold reply still carries prior-turn continuity. The consumed cursor
// commits ONLY after a SUCCESSFUL run (clean exit, no cap); an unsuccessful run (cap OR
// non-zero exit / timeout / crash) does NOT commit, so the retry loop re-peeks the SAME
// pending and reprocesses it instead of losing those messages. After a successful run,
// drain by re-running, terminates when peekPending returns 0 (then reclaims the
// fully-consumed inbox). runImpl is injected so the spawn/settle/commit logic
// is unit-testable without launching a real claude.
// Hard deadline wrapper. runSession's own 30-min timer used to fail
// to settle (bare p.kill() leaves the claude tree alive on Windows → p.exited
// never resolves → session stuck "running", observed live 2026-06-10, DM wedged
// ~1.5h). The PRIMARY fix is run.ts killTree (taskkill /T on timeout); this race
// is the settle BACKSTOP: a hung OR throwing runImpl resolves unsuccessful
// (code -1) at the deadline so runAndSettle backs the session off (capped +
// retry_at) and the pending stays uncommitted. Residual window:
// if BOTH the tree-kill and the child's exit fail, an orphan could overlap the
// post-retry_at re-run of the same session, accepted: taskkill /T /F makes that
// double failure remote, and the overlap is bounded to one stale outbox append.
const FAILED_RUN: RunResult = { code: -1, capped: false, blocked: false, pid: -1 };
export function withDeadline(p: Promise<RunResult>, ms: number): Promise<RunResult> {
  return new Promise((resolve) => {
    // no unref: bun's unref'd timers can fail to fire (hung `bun test` observed);
    // the timer is always cleared when the run settles, so it never holds the loop
    const t = setTimeout(() => resolve(FAILED_RUN), ms);
    p.then((r) => { clearTimeout(t); resolve(r); },
           (e) => { clearTimeout(t); console.error("[poller] run rejected: " + e); resolve(FAILED_RUN); });
  });
}

// Default deadline: the child's own timeout + a minute of grace for clean settle.
const RUN_DEADLINE_MS = Number(process.env.RUN_TIMEOUT_MS ?? 30 * 60 * 1000) + 60 * 1000;

// notify: called once per BACKOFF EPISODE when a run settles
// unsuccessful, kind "cap" for a genuine usage cap (CAP_SENTINELS in run.ts),
// kind "transient" for any other non-zero exit (server overload, timeout, crash),
// and with kind "giveup" once when the retry cap parks the session. The
// cap/transient split keeps the notice honest: a 529 Overloaded must not read as
// a quota cap (transient mislabeled as cap). main
// wires it to a direct poller-side sendMessage so the chat is told instead of
// going silent. A clean run ends the episode. The episode set is in-memory: a
// bridge restart may re-notice once, harmless.
export type NotifyKind = "cap" | "transient" | "giveup" | "blocked" | "stopped";
export type NotifyFn = (session: string, retryAt: string, kind: NotifyKind) => Promise<void>;
// noticeText: the operator-facing notice string per kind. Pure +
// exported so the cap-vs-transient honesty (a 529 must say "NOT a usage cap",
// never the cap wording) is unit-testable, and the `never` default makes a new
// kind that forgets its notice a COMPILE error, not a silent transient mislabel
// (the very class this notice split exists to kill). `when` is the pre-rendered
// retry time; `maxRetries` only used by the giveup wording.
export function noticeText(kind: NotifyKind, when: string, maxRetries: number): string {
  switch (kind) {
    case "giveup":    return `❌ gave up after ${maxRetries} failed runs — your message is still queued. Reply here to retry, or handle it from the terminal (see run.log in the session dir).`;
    case "blocked":   return `⛔ a reply was blocked by the content-filter policy (this is NOT a usage cap). Retrying won't help — the same output is blocked each time. Your message is still queued; investigate from the terminal (see run.log in the session dir).`;
    case "stopped":   return `🛑 stopped by operator — the queued work for this session was dropped.`;
    case "cap":       return `⏳ hit the usage cap — your message is queued, retrying ~${when}.`;
    case "transient": return `⏳ a run failed transiently (e.g. server overload) — your message is queued, retrying ~${when}. This is NOT a usage cap.`;
    default:          return ((_: never) => { throw new Error(`unhandled notify kind: ${String(_)}`); })(kind);
  }
}
// Retry cap: a shipping-class ask that exceeds the bounded-run
// deadline would otherwise loop forever (kill → 15-min backoff → re-peek the
// SAME pending → restart from scratch, observed live: "ship 241+249" died at
// the 30-min deadline repeatedly). After maxRetries consecutive failures the
// session parks as status=failed: deliverAllPending stops offering it; the
// pending stays uncommitted (nothing lost); a NEW operator message un-parks it
// (handleInbound resets fail_count), the operator decides retry vs terminal.
const MAX_RETRIES = Number(process.env.TELEGRAM_MAX_RETRIES ?? 3);
// vaultFor: resolves the Obsidian-vault path a session's documents
// are filed into, from its meta.chat_id (gate.vaultForChat over loaded access).
// Optional, when absent or it returns null, the prompt carries no file-into-vault clause.
export type VaultForFn = (chatId: number) => string | null;
// cwdFor: resolves the REPO a session spawns in, from its meta.chat_id
// (gate.cwdForChat over loaded access). Optional, absent or null means the
// session keeps the himmel checkout, exactly as before.
export type CwdForFn = (chatId: number) => string | null;

// ATTEST THE READ-ONLY FLOOR BEFORE GRANTING BYPASS (CR codex-adv-1).
// A cwd route pairs `bypassPermissions` with the target repo's OWN default-deny
// PreToolUse hook, that hook is the entire read-only floor, because himmel's
// auto-approve hook does not load outside the himmel checkout. If the target has
// no `.claude/settings.json`, there is no floor and bypass would run
// Telegram-driven prompts with unrestricted host permissions. The pairing is
// currently an assumption held only in prose, and prose does not enforce.
//
// This is a FAIL-CLOSED sanity check on operator config, not a sandbox: it
// catches a stale, mistyped, or moved path, a settings file emptied or broken by
// an edit, and a hook script deleted out from under its registration. It does not
// defend against an operator who points `cwd` at a repo whose hook deliberately
// allows everything, the trust model there is still "the operator wrote this
// file", the same one `vault` has relied on all along.
//
// BE PRECISE ABOUT WHAT IS ATTESTED: a mere existence
// check was not enough, `{}` passed it, so an emptied or malformed settings file
// read as a floor and granted bypass with nothing enforcing it. What is verified
// here is that a PreToolUse hook is REGISTERED and that the script it names is
// on disk. What cannot be verified without executing it is that the hook actually
// DENIES anything; that remains an operator-config trust assumption, deliberately
// not overclaimed.
export function hasReadOnlyFloor(cwd: string): boolean {
  let parsed: any;
  try { parsed = JSON.parse(readFileSync(join(cwd, ".claude", "settings.json"), "utf8")); }
  catch { return false; }                       // missing, unreadable, or malformed → no floor
  const pre = parsed?.hooks?.PreToolUse;
  if (!Array.isArray(pre) || pre.length === 0) return false;
  for (const entry of pre) {
    // The matcher must actually cover Bash (CR codex-2). Without this, an
    // UNRELATED registration (a hook matching only `Task`, say) counted as the
    // floor and unlocked bypass over the tool that matters. Bash is the minimum
    // because it is the tool a bounded GGS session runs hactl through, and the
    // one an injected prompt would reach for. An absent matcher means "all
    // tools" in the Claude Code contract, so it passes.
    // "*" / "**" are documented match-ALL wildcards and cover
    // Bash by definition, same as an absent matcher.
    const matcher = entry?.matcher;
    const isWildcardMatcher = matcher === "*" || matcher === "**";
    if (typeof matcher === "string" && matcher && !isWildcardMatcher && !/\bBash\b/.test(matcher)) continue;
    for (const h of (Array.isArray(entry?.hooks) ? entry.hooks : [])) {
      if (h?.type !== "command" || typeof h?.command !== "string") continue;
      // The command is a shell line ("python .claude/hooks/guard.py"); the script
      // is the first token that looks like one. A registration naming a script
      // that is NOT on disk is a dead hook, worse than no hook, because it reads
      // as configured.
      const script = h.command.split(/\s+/).find((t: string) => /\.(py|sh|mjs|cjs|js|ts)$/.test(t));
      if (script && existsSync(isAbsolute(script) ? script : join(cwd, script))) return true;
    }
  }
  return false;
}
// the bridge's own lean plugin profile, see plugin-profiles.json's
// "telegram" entry for the full enable/mcpServers rationale (obsidian-triage
// covers the Telegram content workload; telegram-himmel and
// luna-correlate are deliberately excluded; qmd is the sole mcpServers entry).
const TELEGRAM_PROFILE = "telegram";

// poller.ts used to statically import plugin-profiles.mjs ONCE
// at process startup (the ESM module cache), while loadRegistry() re-reads
// plugin-profiles.json fresh on every call below, so a merge changing BOTH
// files together left a long-running bridge validating NEW json with a
// STALE validator, failing every dispatch with "registry invalid" (or worse,
// silently accepting something the new schema disallows) until an operator
// restarted it, with nothing telling them. Fix: re-import the module fresh
// per dispatch, cache-busted on the FILE'S OWN mtime (not wall-clock) so the
// cache only grows on a real on-disk change, never per-request, and every
// function (loadRegistry/validateRegistry/mcpServersForProfile/
// collectMcpServerDefs) comes from the SAME fresh import, so they can never
// drift out of sync with each other. plugin-profiles.mjs's STATIC local import is
// ../lib/env-alias.mjs (-> is-main.mjs); its LAZY local graph (loadListingLib() ->
// skill-listing.mjs -> role-requires.mjs + skill-cost.mjs) is needed because
// the dispatch's --settings resolution (opts.skillEntries) is
// routed through here too, so the copy sits in a lanes/ dir and every file of that
// graph is copied to its own relative path beside it (the relative imports must
// resolve), and their mtimes join the cache key.
//
// A `?v=<mtime>` query-string on the specifier does NOT bust Bun's dynamic
// import() cache (measured: two imports of the same path differing only by
// query string return the SAME module object), so a stale-mtime key would
// silently never re-import. Instead, on a cache miss, copy the module's
// CURRENT bytes to a uniquely-named file and import that, a genuinely
// distinct path forces a genuinely fresh module every time the source file's
// mtime changes.
type PluginProfilesModule = typeof import("../lanes/plugin-profiles.mjs");
const pluginProfilesModuleCache = new Map<string, Promise<PluginProfilesModule>>();
// cacheKey -> its cachebust tmp dir, so a later successful import for the SAME
// modulePath can clean up the now-unreachable prior one (otherwise every distinct mtime leaks its tmp dir for the bridge's lifetime).
const pluginProfilesTempDirs = new Map<string, string>();
// plugin-profiles.mjs's local import graph, relative to its dir, copied beside it
// when present (a single-file fixture has none), see the lazy-graph note above.
const PLUGIN_PROFILES_LAZY_GRAPH = ["skill-listing.mjs", "role-requires.mjs", "skill-cost.mjs", "../lib/env-alias.mjs", "../lib/is-main.mjs"];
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
      const dir = await mkdtemp(join(tmpdir(), "plugin-profiles-cachebust-"));
      pluginProfilesTempDirs.set(cacheKey, dir);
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
      // A failed copy/import must NOT stick, evict the
      // rejected promise so the next dispatch retries instead of replaying
      // this same failure until modulePath's mtime happens to change again.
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

// Resolves the telegram profile's mcpServers allowlist (["qmd"]) into a
// --mcp-config JSON payload, mirroring resolveProfileSettings's --settings
// convention (an inline JSON string, not a file path, the claude CLI accepts
// both). undefined when the profile declares no allowlist at all (distinct
// from an explicit [], which would still apply --strict-mcp-config with zero
// servers). Throws on an invalid registry, exactly like resolveProfileByName.
async function resolveTelegramMcpConfig(cwd: string, lanesDir: string): Promise<string | undefined> {
  const { loadRegistry, validateRegistry, mcpServersForProfile, collectMcpServerDefs } = await loadPluginProfilesModule(join(lanesDir, "plugin-profiles.mjs"));
  // The copied module runs from a tmp dir, so its own SCRIPT_DIR-relative
  // REGISTRY default resolves to nothing there, pass the real json path
  // explicitly (loadRegistry accepts one) rather than relying on that default.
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

// the bridge's --settings payload, resolved through the SAME
// fresh-import loader as resolveTelegramMcpConfig. It used to go through
// spawn-glm's resolveProfileSettings, whose plugin-profiles.mjs is a STATIC
// import: after worker-e2e was added to both files, the running
// bridge validated the new json with its startup-time validator and failed
// every AI TODO dispatch until a restart. Same output as resolveProfileSettings
// (no overlay, the live plugin universe as the deny-by-default baseline, the
// skill scan for skillOverrides); only the module is fresh.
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

export type ProfileRunDeps = { profileOf?: (chat: number | null) => Profile | null; preflight?: () => Promise<string> };
type ProfileRun = { profile: Profile | null; skip: boolean; ctx?: PromptContext; outboxBefore: number; startedAt: number; inTurns: Turn[]; operatorWords: string[] };

async function prepareProfileRun(root: string, sd: string, session: string, chat: number | null, deps: ProfileRunDeps): Promise<ProfileRun> {
  const found = deps.profileOf?.(chat) ?? null;
  const outboxBefore = await stat(join(sd, "outbox.jsonl")).then((s) => s.size, () => 0);
  const base = { outboxBefore, startedAt: Date.now(), inTurns: [], operatorWords: [] };
  if (!found) return { ...base, profile: null, skip: false };
  if (found.handler !== "run") return { ...base, profile: null, skip: true };
  await archiveOldContext(root, sd, session);
  const lines = (await readFile(join(sd, "inbox.pending.jsonl"), "utf8").catch(() => "")).split("\n").flatMap((l) => {
    try { const o = JSON.parse(l); return typeof o.text === "string" ? [o as { text: string; operator?: boolean }] : []; } catch { return []; }
  });
  const block = await contextBlock(sd, found);
  return {
    ...base, profile: found, skip: false,
    ctx: { profile: found.name, rules: found.rules, ...block, ...(found.forward ? { forward: forwardPath(sd) } : {}) },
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
  if (!pr.profile) return;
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

export function makeRunFn(root: string, repoCwd: string, runImpl: (prompt: string, cwd: string, permissionMode?: PermissionMode, lane?: undefined, modelOverride?: string, settings?: string, observe?: undefined, extraEnv?: Record<string, string>, mcpConfig?: string, bridgeSpawn?: BridgeSpawn) => Promise<RunResult> = runSession, deadlineMs: number = RUN_DEADLINE_MS, notify?: NotifyFn, maxRetries: number = MAX_RETRIES, vaultFor?: VaultForFn, isHeld: (s: string) => boolean = () => false, cwdFor?: CwdForFn, lanesDir: string = join(REPO_ROOT, "scripts", "lanes"), access?: Access | null, legacyFor: (chat: number | null) => boolean = isLegacyBridgeChat, profileRun: ProfileRunDeps = {}): RunFn {
  const retryAt = () => new Date(Date.now() + RETRY_MS).toISOString();
  const noticed = new Set<string>();
  const safeNotify = async (session: string, retryAtIso: string, kind: NotifyKind) => {
    if (!notify) return;
    try { await notify(session, retryAtIso, kind); }
    catch (e) { logRedacted("[poller] " + kind + " notify failed for " + session + ": " + e); }
  };
  // A ticket session acts only on operator lines (buildPrompt); true when any
  // pending line past the first `skip` carries the operator marker.
  const pendingHasOperatorLine = async (sd: string, skip: number): Promise<boolean> => {
    const pending = await readFile(join(sd, "inbox.pending.jsonl"), "utf8");
    return pending.split("\n").filter((l) => l.trim()).slice(skip).some((l) => { try { return JSON.parse(l).operator === true; } catch { return false; } });
  };
  const pendingAllOperator = async (sd: string): Promise<boolean> => {
    const lines = (await readFile(join(sd, "inbox.pending.jsonl"), "utf8")).split("\n").filter((l) => l.trim());
    return lines.length > 0 && lines.every((l) => { try { return JSON.parse(l).operator === true; } catch { return false; } });
  };
  const runOnce = async (session: string, modelOverride?: ModelOverride): Promise<void> => {
    if (lockdownEnabled(root)) return;
    const sd = sessionDir(root, session);
    const parked = await readMeta(root, session);
    if (parked?.status === "failed") {                          // retry cap exhausted, wait for a new message
      // a stop on a parked session still consumes its marker and the queued work, or it would eat the operator's retry
      if (existsSync(join(sd, "stop"))) {
        await unlink(join(sd, "stop")).catch(() => {});
        await commitPending(root, session, (await peekPending(root, session)).nextPos);
      }
      return;
    }
    const { count, nextPos } = await peekPending(root, session);
    if (count === 0) {                                          // inbox fully consumed → reclaim
      const inbox = join(sd, "inbox.jsonl");
      await truncateFullyConsumed(inbox, inbox + ".consumed");
      await unlink(join(sd, "stop")).catch(() => {});           // a stop with nothing to stop is moot
      return;
    }
    // STOP MARKER: handleStop writes <session>/stop; honoured here, at
    // the top of every turn, so it also covers the self-drain between spawns below.
    // Consumed with the queued work: the operator said stop, nothing re-runs it.
    const settleStopped = async () => {
      await unlink(join(sd, "stop")).catch(() => {});
      await commitPending(root, session, (await peekPending(root, session)).nextPos);   // fresh peek: lines queued since the turn began are stopped too
      const m = await readMeta(root, session);
      if (m) await writeMeta(root, session, { ...m, status: "idle", retry_at: null, fail_count: null });
      noticed.delete(session);
      await safeNotify(session, "", "stopped");
    };
    if (existsSync(join(sd, "stop"))) { await settleStopped(); return; }
    // A queued member follow-up is no reason to spawn: it waits for the operator's next line.
    const isTicket = isTicketKey(session);
    if (isTicket && !(await pendingHasOperatorLine(sd, 0))) return;
    // `|| null` normalizes a falsy vault ("" from a blank access.json `vault:`) to
    // null, so the nullish-coalescing `?? repoCwd` below stays coherent with the
    // truthy `vault ?` checks (an empty string would otherwise spawn in cwd "" with
    // no bypass and no file-into-vault clause, an incoherent posture).
    const vault = (vaultFor && parked ? vaultFor(parked.chat_id) : null) || null;
    // Same `|| null` normalization as vault: a blank access.json `cwd:` must read
    // as "unset", not as a spawn in cwd "".
    const configuredCwd = (cwdFor && parked ? cwdFor(parked.chat_id) : null) || null;
    // FAIL CLOSED when the target has no read-only floor (CR codex-adv-1): refuse
    // the route rather than grant bypass with nothing enforcing it.
    const routeRefused = !!configuredCwd && !hasReadOnlyFloor(configuredCwd);
    if (routeRefused) logRedacted(`[poller] cwd route REFUSED for ${session}: '${configuredCwd}' has no verifiable read-only floor (a .claude/settings.json registering a PreToolUse hook whose script exists) — the route is dropped and the session runs in the himmel checkout with no bypass (check the access.json cwd path)`);
    const routedCwd = routeRefused ? null : configuredCwd;
    // spawn the session in the chat's vault cwd when one is configured,
    // so the vault's own .claude/hooks load (e.g. a medical PHI-egress floor). The
    // Jira-CLI path stays on repoCwd (himmel), `dist/` only exists there. Vault
    // sessions get bypassPermissions because himmel's auto-approve hook isn't loaded
    // under the vault cwd; the vault's hooks still enforce containment.
    // a cwd-routed chat (the GGS grow tents) spawns in that REPO instead,
    // read-only. Same bypass rationale, himmel's auto-approve hook isn't loaded
    // there either, with the repo's own default-deny PreToolUse hook as the floor,
    // keyed on the markers below. The cwd route wins over the vault for the spawn
    // dir AND suppresses the filing clause: `defaultVault` is pinned live, so
    // `vault` is non-null for every chat and would otherwise re-attach Obsidian
    // filing instructions to a code repo (spec §3.A.1).
    //
    // A REFUSED route gets its OWN branch, and that is load-bearing.
    // Simply nulling routedCwd fell through to the vault
    // branch below, and `defaultVault` is pinned live, so a refused TENT route
    // would have spawned in the LUNA VAULT, with bypassPermissions AND the
    // Obsidian filing clause re-attached. A misconfigured grow-tent path would
    // have put a Telegram-driven session inside the personal vault: strictly
    // worse than the missing floor it was refusing. Fail closed to the himmel
    // checkout with no bypass and no filing instead.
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
    const paths: BusPaths = { inbox: join(sd, "inbox.pending.jsonl"), outbox: join(sd, "outbox.jsonl"), context: join(sd, "context.md"), cwd: repoCwd, sessionCwd };
    // the profile itself (TELEGRAM_PROFILE's enable list) is the
    // BRIDGE's own fixed lean set, independent of which cwd/vault this dispatch
    // routes into, but the deny-by-default baseline (opts.installed) must be
    // discovered from sessionCwd, not repoCwd (CR codex-1): resolveTelegramProfileSettings
    // widens the deny-by-default set with whatever is enabled in the passed
    // cwd's OWN settings ancestry. When routedCwd/vault sends this spawn into a
    // directory other than the himmel checkout (grow-tent repo, luna vault),
    // discovering off repoCwd would miss plugins enabled only in THAT
    // directory's settings, leaving them unmentioned in the injected map and
    // free to inherit "enabled" from Claude Code's own resolution for the
    // actual session cwd, defeating deny-by-default for exactly the routed
    // spawns that most need it.
    const settings = await resolveTelegramProfileSettings(sessionCwd, lanesDir);
    const mcpConfig = await resolveTelegramMcpConfig(repoCwd, lanesDir);
    const chat = parked?.chat_id ?? null;
    const pr = await prepareProfileRun(root, sd, session, chat, profileRun);
    // A legacy chat (telegram.bridgeLegacyChats) spawns as it did before the envelope.
    const legacy = legacyFor(chat);
    const spawnMode = legacy && permissionMode === "dontAsk" ? "bypassPermissions" : permissionMode;
    if (lockdownEnabled(root)) return;
    let lockedAtSpawn = false;
    let stoppedAtSpawn = false;
    const res = await runAndSettle(root, session, async () => {
      if (existsSync(join(sd, "stop"))) { stoppedAtSpawn = true; return Promise.resolve({ code: 0, capped: false, pid: 0, tail: "stopped by operator" }); }
      // Settlement performs async I/O too: recheck immediately before spawn.
      // Not a content-filter block and no agent ran: code 0 settles the session
      // back to idle with its pending lines uncommitted.
      if (lockdownEnabled(root)) { lockedAtSpawn = true; return Promise.resolve({ code: 0, capped: false, pid: 0, tail: "locked, reset at the station" }); }
      const held = await profileRunGate(pr, profileRun);
      if (held) return held;
      // The grant reads the pending snapshot the run reads: the meta is `running` by now, so handleStop no longer re-peeks it.
      const releaseWrite = chat !== null && chat === operatorChatId(access) && await pendingAllOperator(sd);
      const bridgeSpawn: BridgeSpawn = { session, chat, routed: !!routedCwd, releaseWrite, legacy, profile: pr.profile ?? undefined };
      return withDeadline(runImpl(buildPrompt(session, paths, filingVault, !!routedCwd, parked?.chat_id, pr.ctx), sessionCwd, spawnMode, undefined, modelOverride, settings, undefined, { ...(extraEnv ?? {}), HIMMEL_BRIDGE_CHAT: String(chat ?? ""), ...(legacy ? { HIMMEL_BRIDGE_LEGACY: "1" } : {}) }, mcpConfig, bridgeSpawn), deadlineMs);
    }, undefined, retryAt);
    // run.log: persist the run's output tail. Before this, a dead
    // run's stdout/stderr vanished and failures were undebuggable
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
      // Content-filter block: runAndSettle already parked this run as
      // "failed" directly (never transiting the transient "capped" back-off, so no
      // pointless MAX_RETRIES climb). Here we only end the backoff episode + send an
      // ACCURATE notice. The pending stays uncommitted (re-peekable); a NEW operator
      // message un-parks it via handleInbound's failed→idle reset, like the retry-cap park.
      noticed.delete(session);
      await safeNotify(session, "", "blocked");
      return;
    }
    if (res.code === 0 && !res.capped) {
      noticed.delete(session);                                  // clean run ends the backoff episode
      const m = await readMeta(root, session);
      if (m?.fail_count) await writeMeta(root, session, { ...m, fail_count: null });
      await commitPending(root, session, nextPos);
      // Self-drain: a clean run immediately re-runs to pick up anything that
      // landed WHILE it was running, so a mid-run message does not wait for the
      // next poll tick.
      //
      // But it is the third consumer of the pending lines, and the only one that
      // was never given the isHeld guard the other two have (deliverAllPending
      // takes it; the coalescer's own dispatch carries the model). That gap
      // leaked the burst model (second codex pass): lines
      // arriving mid-run are held by the coalescer with their resolved override,
      // and this drain would consume them first (with no override at all)
      // before the dispatcher cleared in-flight and the coalescer-owned retry
      // could run. The held burst then ran on the DEFAULT model, which is the
      // same silent cost regression the re-hold above exists to prevent, just
      // reached by a different path.
      //
      // Skipping while held is not a delay: the coalescer flushes on its own
      // timer (bounded by maxHoldMs), and its dispatch lands after this run's
      // promise settles and clears in-flight, so the lines run with the model
      // the burst actually resolved to. Guarding all three consumers closes the
      // set; there is no fourth reader of the pending slice.
      if (!isHeld(session)) await runOnce(session);
      return;
    }
    // unsuccessful (cap OR non-zero exit / timeout / crash) → do NOT commit; the
    // pending stays re-peekable. Count the failure; park at the cap.
    const m = await readMeta(root, session);
    if (!m) return;
    const fails = (m.fail_count ?? 0) + 1;
    if (fails >= maxRetries) {
      // A message that arrived DURING this final failing run must
      // not be stranded under the park, re-peek; growth = the operator spoke,
      // treat it as an un-park (same semantics as handleInbound's failed reset)
      const again = await peekPending(root, session);
      if (again.count > count && (!isTicket || await pendingHasOperatorLine(sd, count))) {
        await writeMeta(root, session, { ...m, status: "idle", fail_count: null });
        noticed.delete(session);
        return;
      }
      await writeMeta(root, session, { ...m, status: "failed", fail_count: fails, retry_at: null });
      noticed.delete(session);                                  // episode bookkeeping follows the persisted reset
      await safeNotify(session, "", "giveup");
    } else {
      await writeMeta(root, session, { ...m, fail_count: fails });
      if (!noticed.has(session)) {                              // first failure of an episode → tell the chat
        noticed.add(session);
        // genuine cap vs generic transient failure (529, timeout, crash), keep the notice honest
        await safeNotify(session, m.retry_at ?? "", res.capped ? "cap" : "transient");
      }
    }
  };
  return runOnce;
}

// Typing signal: for every session currently in flight, fire the
// injected action with its chat_id (main wires sendChatAction). Runs on its own
// short timer so the chat shows "typing…" while a bounded child works.
export async function signalTyping(root: string, isInFlight: (s: string) => boolean, sessions: () => Promise<string[]>, action: (chat_id: number) => Promise<void>): Promise<void> {
  for (const s of await sessions()) {
    if (!isInFlight(s)) continue;
    const m = await readMeta(root, s);
    if (m) { try { await action(m.chat_id); } catch {} }
  }
}

// --- Concurrent per-session dispatch ---
// The main loop used to AWAIT every bounded run inline, so one long run blocked
// getUpdates ingest and every other session. The dispatcher fires runs without
// the caller awaiting them: per-session serialization via an in-memory in-flight
// set (the CAS the single-threaded loop relied on), plus a global cap so
// concurrent claude children can't burn the Max quota in parallel. An over-cap
// or overlapping dispatch is a NO-OP, deliverAllPending re-offers every pending
// session each tick, so deferred sessions are picked up when a slot frees.
// Returns whether the run was ACCEPTED. The two no-op paths (already in flight,
// global cap reached) are not failures, but the caller has to be able to tell
// them apart from an accepted run: a deferred dispatch carries state (the
// coalesced model override) that is lost unless whoever holds it keeps it.
export type Dispatcher = ((session: string, modelOverride?: ModelOverride) => Promise<boolean>)
  & { inFlightCount: () => number; isInFlight: (s: string) => boolean };
// a run that THROWS (a setup failure before the worker spawns,
// e.g. "registry invalid") leaves the session idle with its pending intact, so
// the next tick re-dispatches it and fails the same way, forever, with only a
// log line each time. After this many identical failures in a row for one
// session, the operator is told ONCE; the streak (and the alert) re-arms on a
// clean run or on a different error.
// A delivery that throws is retried on the next identical failure.
export const DISPATCH_FAIL_ALERT_AFTER = 5;
export type RepeatedFailureAlert = (session: string, error: string, count: number) => Promise<void> | void;
export function makeDispatcher(runFn: RunFn, cap: number = positiveEnvInt(process.env.TELEGRAM_MAX_CONCURRENT_RUNS, 2), onRepeatedFailure?: RepeatedFailureAlert, alertAfter: number = DISPATCH_FAIL_ALERT_AFTER): Dispatcher {
  const inFlight = new Set<string>();
  const streaks = new Map<string, { error: string; count: number; alerted: boolean }>();
  // `modelOverride` must be declared AND forwarded. Dispatcher is RunFn, which
  // takes it, but the `as Dispatcher` cast below silences the arity mismatch,
  // so a one-parameter dispatch type-checks while dropping the argument on the
  // floor. That is exactly how burst coalescing lost it: flushDue computes the
  // strongest model across the burst, passes it here, and it went nowhere.
  const dispatch = (async (session: string, modelOverride?: ModelOverride): Promise<boolean> => {
    if (inFlight.has(session)) return false;      // per-session serialization
    if (inFlight.size >= cap) return false;       // cap reached, next tick retries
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
        // mark the alert delivered only on success, so a throwing
        // delivery is retried on the next identical failure instead of lost.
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

// --- Burst coalescing ---
// Messages sent in close proximity (especially a bulk of attachments) used to
// land as N cold runs answering N fragments of one intent. Runs were already
// serialized per session and peekPending already takes the whole unconsumed
// slice, so the machinery to batch existed; what was missing is a QUIET PERIOD.
// Two things split a burst:
//   - intra-tick: the main loop dispatched on the FIRST line of a tick, so lines
//     2..N were appended after the run had already peeked and got re-offered as
//     a second cold run. (Dispatching after the ingest loop fixes that alone.)
//   - cross-tick: getUpdates returns as soon as updates exist, so a phone
//     sending 3 PDFs usually produces 2-3 separate ticks. Only a timer fixes it.
//
// So this wraps the dispatcher: a request RECORDS intent instead of firing, and
// the hold is released once the session has been quiet for quietMs, or once
// maxHoldMs has elapsed since the first message, so a steady trickle can never
// starve the session (that cap still applies).
//
// Flushing is driven by an explicit `flushDue(now)` rather than per-session
// setTimeout: it is deterministic to test, leaks no timers, and matches the
// typing/outbox timers this file already runs. It CANNOT be driven off the main
// loop's tick, that blocks in a 30s long-poll, which would stretch a 4s window
// to 30s, so main wires it to its own short interval.
//
// Auto-ops (/arm, /mergepub, /restart) never reach here: handleInbound fires
// them and returns before the run call, so a privileged op is never buffered.
// That is asserted by test, not just by reading.
// `explicit` marks a modelOverride the OPERATOR typed as a `model:`
// tag, as opposed to one triage derived. Only the coalescer needs the
// distinction (it decides which of a burst's models survives), so it stays off
// RunFn, whose callers have no such choice to express.
export type BurstCoalescer = ((session: string, modelOverride?: ModelOverride, explicit?: boolean) => Promise<void>) & {
  isHolding: (s: string) => boolean;
  holdingCount: () => number;
  flushDue: (nowMs: number) => Promise<void>;
};

// Env numbers are operator-supplied: a typo must not silently disable the cap
// (NaN comparisons are always false, which would hold a burst forever).
//
// The empty/whitespace guard is load-bearing:
// Number("") is 0, NOT NaN, and 0 is a MEANINGFUL value here (it disables
// coalescing). So `TELEGRAM_BATCH_QUIET_MS=` (set but empty, which is what a
// commented-out or half-edited .env line produces) would have silently turned
// burst coalescing OFF while looking configured, instead of falling back to the
// default. An empty value is absence, not a request for zero.
function positiveEnvMs(raw: string | undefined, fallback: number): number {
  if (raw === undefined || raw.trim() === "") return fallback;
  const n = Number(raw);
  return Number.isFinite(n) && n >= 0 ? n : fallback;
}

// A concurrency cap is a positive INTEGER, and unlike the millisecond periods
// above, 0 is not a meaningful setting here. It is a stall. Both malformed
// shapes fail, in opposite and equally bad directions:
//   TELEGRAM_MAX_CONCURRENT_RUNS=   -> Number("") is 0 -> cap 0 -> EVERY dispatch
//     defers. The coalescer re-holds, deliverAllPending skips held sessions, and
//     the bridge goes quiet while looking configured.
//   TELEGRAM_MAX_CONCURRENT_RUNS=tow -> NaN -> `inFlight.size >= NaN` is always
//     false, so the cap is silently REMOVED and unbounded claude children run in
//     parallel, precisely what the cap exists to prevent, and it burns the Max
//     quota rather than merely stalling.
// A fractional value is rejected too: "2.5" is not a number of concurrent runs.
// Same contract as the interval periods, malformed means default, and an empty
// value is absence rather than a request for zero.
//
// The bound at the TOP matters as much as the one at the bottom, and for the
// same reason intervalEnvMs carries a ceiling: a fat-fingered value with a few
// extra digits is a typo, not a request. `Number()` alone cannot see the
// difference (Number("1e6") is 1000000 and Number.isInteger says yes), so an
// exponent or an over-long digit string would restore precisely the unbounded
// parallelism the cap exists to prevent, while looking configured. Hence a
// strict decimal parse (no exponent, no hex, no sign, no separators) plus a
// ceiling. The ceiling is a fat-finger guardrail, NOT a tuning limit: every run
// is a claude child process, so a machine wanting more than this many in
// parallel has a different problem than a misread env var.
const MAX_CONCURRENT_RUNS = 64;
function positiveEnvInt(raw: string | undefined, fallback: number): number {
  if (raw === undefined) return fallback;
  const t = raw.trim();
  if (!/^[0-9]+$/.test(t)) return fallback;   // also rejects "" , "1e6", "0x10", "+5", "2.5", "-1", "NaN"
  const n = Number(t);
  return n >= 1 && n <= MAX_CONCURRENT_RUNS ? n : fallback;
}

// Interval PERIODS. Same operator-typo hazard as
// above, worse consequence: setInterval clamps a 0/NaN period to ~1ms, so an
// unvalidated value does not fall back to the default, it spins the sweep at
// a thousand ticks a second. positiveEnvMs already turns ""/NaN/negative into
// the fallback, but it PERMITS 0, which is meaningful for a quiet WINDOW
// (0 disables coalescing) and never for a timer.
//
// So a period under 1ms falls back, it does NOT floor to 1 (codex-adv round).
// The public-CR patch proposed `Math.max(1, positiveEnvMs(…))`, which keeps the
// worst case intact: `TELEGRAM_FLUSH_MS=0` would still be a 1ms hot loop
// hammering the Telegram API and the outbox sweep, just spelled differently.
// Nothing here reads 0 as "disable the timer" (the timers are unconditional)
// so there is no operator intent to honour, only a bad value to reject. That
// makes sub-1ms exactly like "" and NaN: absence, and absence means default.
//
// The UPPER bound is the same hazard wearing the opposite disguise (verified on bun 1.3.14): setInterval keeps its delay in a signed
// 32-bit int, so anything above 2147483647 does not become a long interval,
// it warns TimeoutOverflowWarning and is set to 1. A fat-fingered env value
// with a few extra digits therefore lands on the SAME 1ms hot loop as `=0`.
// Both ends fall back rather than clamp, for the same reason: an
// out-of-range period is a typo, and a typo means default.
// A FRACTIONAL period falls back too. Not because it is a
// new hot-loop class — setInterval truncates, so 1.5 becomes 1, which is no
// worse than the 1 this function already permits outright, but because
// silently truncating is the one input shape that did not follow the contract
// the rest of the function states: a period that is not a whole millisecond is
// malformed, and malformed means default. Without it "0.4" fell back while
// "1.5" was quietly accepted and rounded, which is a distinction no operator
// could predict.
const MAX_INTERVAL_MS = 2_147_483_647;   // setInterval's signed-32-bit ceiling
export function intervalEnvMs(raw: string | undefined, fallback: number): number {
  const ms = positiveEnvMs(raw, fallback);
  return Number.isInteger(ms) && ms >= 1 && ms <= MAX_INTERVAL_MS ? ms : fallback;
}

// Burst WINDOWS (public-CR round: the one env class here that never got a
// ceiling). positiveEnvMs alone accepts any finite non-negative value, so
// `TELEGRAM_BATCH_MAX_HOLD_MS=300000000` (a fat-fingered 30000 with four extra
// digits) parks a burst for three and a half DAYS. That is exactly the
// starvation the max-hold cap exists to prevent, arriving through the cap's own
// setting. positiveEnvInt and intervalEnvMs both grew ceilings for this reason;
// the windows were the gap.
//
// Unlike intervalEnvMs, 0 stays LEGAL and is not a typo: quietMs=0 is the
// documented escape hatch back to dispatch-per-message (see makeBurstCoalescer),
// and maxHoldMs=0 flushes on the next tick. So this floors at 0, not 1.
//
// The ceiling is a fat-finger guardrail, not a tuning limit, 10 minutes is far
// past any window that leaves a chat bridge feeling responsive (the defaults are
// 4s and 30s), while still catching the extra-digit class the finding names. A
// deployment that genuinely wants a longer hold is asking for a different
// product, not a bigger number.
const MAX_WINDOW_MS = 600_000;   // 10 minutes
export function windowEnvMs(raw: string | undefined, fallback: number): number {
  const ms = positiveEnvMs(raw, fallback);
  return Number.isInteger(ms) && ms >= 0 && ms <= MAX_WINDOW_MS ? ms : fallback;
}

// `dispatch` returns `false` when it DEFERRED the run (Dispatcher). A plain RunFn
// returning Promise<void> is still accepted, `undefined` is not `false`, so it
// reads as "accepted", which is the right default for a caller that cannot defer.
export function makeBurstCoalescer(
  dispatch: (session: string, modelOverride?: ModelOverride) => Promise<boolean | void>,
  opts: { quietMs?: number; maxHoldMs?: number; now?: () => number } = {},
): BurstCoalescer {
  // Default 4s, NOT 5 minutes: this is the general
  // assistant chat, where a 5-minute hold would make normal conversation feel
  // dead. A link-triage group that wants minutes raises it per-deployment.
  const quietMs = opts.quietMs ?? windowEnvMs(process.env.TELEGRAM_BATCH_QUIET_MS, 4000);
  const maxHoldMs = opts.maxHoldMs ?? windowEnvMs(process.env.TELEGRAM_BATCH_MAX_HOLD_MS, 30000);
  const nowFn = opts.now ?? (() => Date.now());
  type Hold = { firstAt: number; lastAt: number; model?: ModelOverride; explicit?: boolean };
  const holds = new Map<string, Hold>();

  const request = (async (session: string, modelOverride?: ModelOverride, explicit = false): Promise<void> => {
    // quietMs=0 disables coalescing entirely, an explicit escape hatch back to
    // the old dispatch-per-message behaviour.
    if (quietMs <= 0) { await dispatch(session, modelOverride); return; }
    const t = nowFn();
    const cur = holds.get(session);
    if (cur) {
      cur.lastAt = t;
      // Keep the STRONGEST model seen in the burst: a burst triaged spawn-low
      // then spawn-high must not run as haiku because the cheap line arrived
      // first. undefined (spawn-high) outranks an explicit downgrade.
      //
      // An OPERATOR tag is exempt. The rule above exists to undo a
      // TRIAGE downgrade; applied to `model:sonnet`, it would silently discard a
      // choice the operator typed the moment any untagged line joined the burst,
      // and a burst is the normal shape of chat. An explicit tag later in the
      // burst still replaces an earlier one (last tag wins).
      if (explicit) { cur.model = modelOverride; cur.explicit = true; }
      else if (modelOverride === undefined && !cur.explicit) cur.model = undefined;
    } else {
      holds.set(session, { firstAt: t, lastAt: t, model: modelOverride, explicit });
    }
  }) as BurstCoalescer;

  request.isHolding = (s: string) => holds.has(s);
  request.holdingCount = () => holds.size;
  request.flushDue = async (nowMs: number): Promise<void> => {
    for (const [session, h] of [...holds.entries()]) {
      const quietElapsed = nowMs - h.lastAt >= quietMs;
      const cappedOut = nowMs - h.firstAt >= maxHoldMs;
      if (!quietElapsed && !cappedOut) continue;
      // Drop the hold BEFORE dispatching, then RE-HOLD if the dispatch was
      // deferred (session already in flight, or the global cap reached).
      //
      // The re-hold is the load-bearing part. Letting the
      // hold stay dropped falls back on deliverAllPending re-offering the
      // session (the pre-existing safety net), but that net calls `runFn(s)`
      // with NO model override and never re-triages, so a deferred spawn-low
      // burst came back as a DEFAULT-model run. That is a silent cost
      // regression, and it bit exactly under load, when the cap is what caused
      // the deferral in the first place. Keeping the hold keeps `h.model` with
      // it, and flushDue retries on the next tick because the hold is already
      // past due. deliverAllPending skips a held session, so ownership stays
      // here rather than being split, which is the point: only the holder
      // still knows what model the burst resolved to.
      holds.delete(session);
      // Isolate per-session failures: one session's
      // dispatch throwing must not abort the sweep and delay every OTHER
      // already-due session to the next tick. A THROW deliberately does not
      // re-hold, the safety net takes it, as before. Re-holding a dispatch
      // that throws every tick would spin forever on the same session.
      try {
        if (await dispatch(session, h.model) === false) {
          // MERGE, never overwrite. The hold
          // was deleted before the await, so a message arriving DURING it finds
          // no hold and starts a fresh one. Blindly re-setting the snapshot
          // would drop that message's contribution, and in the dangerous
          // direction: a spawn-high line landing mid-await would be clobbered
          // back to the snapshot's "haiku", which is exactly the downgrade the
          // strongest-model rule exists to prevent. It would also rewind
          // lastAt, making the burst look quiet sooner than it is and splitting
          // it. Same arithmetic as the request() path above, applied to both
          // halves: strongest model wins, widest window wins.
          const cur = holds.get(session);
          if (!cur) {
            holds.set(session, h);
          } else {
            cur.firstAt = Math.min(cur.firstAt, h.firstAt);   // max-hold measures from the true burst start
            cur.lastAt = Math.max(cur.lastAt, h.lastAt);      // quiet window measures from the newest line
            // EXPLICIT state merges too (CR codex-adv-2). Without this, the
            // strongest-model rule below silently downgrades an operator tag on
            // the deferred path: an explicit `sonnet` hold plus one untagged
            // message arriving DURING the awaited dispatch retried on the
            // default model, reachable exactly when the concurrency cap is what
            // caused the deferral. `cur` is the NEWER hold (h was snapshotted
            // before the await), so it wins when both are explicit; an older
            // explicit tag otherwise survives later untagged input; the
            // strongest-model rule applies only when neither is explicit.
            if (cur.explicit) { /* newer explicit tag wins, keep cur.model */ }
            else if (h.explicit) { cur.model = h.model; cur.explicit = true; }
            else if (h.model === undefined || cur.model === undefined) cur.model = undefined;
          }
        }
      } catch (e) {
        logRedacted(`[poller] burst flush failed for ${session}: ${e}`);
      }
    }
  };
  return request;
}

// In-loop watchdog: a session stuck status=running that THIS poller
// is not actually running (crashed previous incarnation, or a settle that never
// happened) is reset to idle so deliverAllPending can re-run its pending, no
// bridge restart needed. The in-memory in-flight set is the liveness truth;
// startup reconcile() (pid-based) still covers the cross-process cold start.
export async function sweepStuckRunning(root: string, isInFlight: (s: string) => boolean, sessions: () => Promise<string[]>): Promise<void> {
  for (const s of await sessions()) {
    if (isInFlight(s)) continue;
    const m = await readMeta(root, s);
    if (m && m.status === "running") await writeMeta(root, s, { ...m, status: "idle", last_run_pid: null });
  }
}

// Default retention window: 7 days. Long enough to never delete an in-flight
// (unconsumed) attachment (unprocessed messages are retried within minutes)
// while bounding disk growth to ~0.5-1 GB/year at moderate photo+voice volume.
// Only a finite POSITIVE number overrides the default: empty string and NaN
// fall through, and a negative value would flip the cutoff into the future
// (sweeping everything) while Math.min would turn the daily timer into a
// tight loop, so it must be rejected here, not downstream.
export function resolveRetentionMs(raw: string | undefined): number {
  const n = Number(raw);
  return Number.isFinite(n) && n > 0 ? n : 7 * 24 * 60 * 60 * 1000;
}
export const ATTACHMENT_RETENTION_MS = resolveRetentionMs(process.env.TELEGRAM_ATTACHMENT_RETENTION_MS);

// Age-based GC for the attachments/ directory.
// Deletes files whose mtime is older than `maxAgeMs`. Only files at the
// top level of `dir` are swept, no subdirectories. Errors on individual
// files are logged and skipped so a single bad entry never aborts the sweep.
export async function sweepAttachments(dir: string, maxAgeMs: number = ATTACHMENT_RETENTION_MS): Promise<number> {
  let entries: string[];
  try { entries = await readdir(dir); } catch { return 0; }   // dir absent → nothing to sweep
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

// Bridge config file. Until now the ONLY key ever read out of
// ~/.claude/channels/telegram/.env was TELEGRAM_BOT_TOKEN, while the shipped docs
// told operators to set TELEGRAM_AUTO_ACTIONS there too, so a correctly-edited
// .env enabled nothing and `/mergepub` silently routed as chat, twice. Every
// other knob is still process.env-only and stays that way; these two keys are the
// ones the docs point at the file for.
//
// The parsed values are returned as an explicit config object and NOT merged into
// process.env: the auto-action child inherits the poller env wholesale (see
// runScript below), and widening that surface from a config file is not something
// this ticket needs.
export const BRIDGE_ENV_KEYS = ["TELEGRAM_BOT_TOKEN", "TELEGRAM_AUTO_ACTIONS", "TELEGRAM_MONITOR_BOT_TOKEN", "TELEGRAM_MONITOR_CHAT_ID"] as const;
export type BridgeEnvKey = (typeof BRIDGE_ENV_KEYS)[number];

// Strips ONE layer of matching surrounding quotes. dotenv-style files quote
// values routinely, and an unstripped `"arm-resume"` is not a known op token,
// it would parse to the empty set, which is the exact silent-nothing this ticket
// exists to kill.
function unquote(v: string): string {
  const m = v.match(/^(['"])(.*)\1$/);
  return m ? m[2] : v;
}

// Duplicate-key precedence, line by line. The two keys need OPPOSITE rules, and
// picking one for both is wrong in a way that bites:
//
//   TELEGRAM_BOT_TOKEN, FIRST NON-EMPTY wins (the rule
//     scripts/lib/load-dotenv.sh:62-76 already implements). onboard-telegram.{sh,ps1}
//     scaffolds a literal empty `TELEGRAM_BOT_TOKEN=` placeholder, so an operator who
//     APPENDED the real token instead of editing the placeholder has a working bridge
//     today; letting the empty first line win would abort startup and take the whole
//     bridge down on upgrade. An empty assignment must never mask a real one.
//
//   TELEGRAM_AUTO_ACTIONS, LAST assignment wins, empty included. This is a
//     CAPABILITY flag, so the failure that matters is the opposite one: with
//     first-wins, `TELEGRAM_AUTO_ACTIONS=merge-public` followed by an appended
//     ``, `off`, or narrower value would leave the public-merge capability live
//     while the operator believes they revoked it. Editing by appending is exactly
//     the habit the token rule above accommodates, so duplicates are realistic.
//     Last-wins makes the file behave the way an operator reading it top-to-bottom
//     expects, and fails toward LESS capability.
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
    // first-non-empty keys: a value that already won is never replaced
    if (!LAST_ASSIGNMENT_WINS.has(key) && out[key]) continue;
    out[key] = val;
  }
  return out;
}

// A real process env var still WINS over the file, the launching shell is the
// more specific scope, and that is the precedence the rest of the bridge assumes.
//
// Only TELEGRAM_AUTO_ACTIONS accepts a process-env override. TELEGRAM_BOT_TOKEN is
// deliberately FILE-ONLY, exactly as loadToken() was originally.
//
// The reason is specific, not conservatism: this repo runs a SECOND bot. The
// HIMMEL_JIRA_NUDGE SessionEnd relay reads `TELEGRAM_BOT_TOKEN` from the repo
// `.env` (see the jira-nudge block in .env.example), which is a different
// credential from the poller's. Letting the process env win would mean that
// launching the bridge from any shell that had sourced the repo `.env`
// authenticates the poller AS THE RELAY BOT, a deaf bridge, or two consumers
// competing for the same getUpdates offset, depending on which token it grabbed.
// The dedicated bridge file is the only correct source for that credential.
//
// For TELEGRAM_AUTO_ACTIONS the override is the point, and an EMPTY value counts:
// `TELEGRAM_AUTO_ACTIONS=` in the launching shell is the one-run kill switch, so
// treating it as "unset" would leave the file's `merge-public` live, a fail-OPEN
// on the privileged direction.
const PROCESS_OVERRIDABLE: ReadonlySet<BridgeEnvKey> = new Set<BridgeEnvKey>(["TELEGRAM_AUTO_ACTIONS"]);

// `source` records WHERE each effective value came from, so a startup warning can
// point the operator at the thing they actually have to edit. Reporting the file
// path for a value the process env supplied would send them to fix the wrong
// place, they would edit the file, restart, and the process value would win again.
export type BridgeEnvSource = "process env" | "file";
export type LoadedBridgeEnv = Partial<Record<BridgeEnvKey, string>> & {
  path: string;
  source: Partial<Record<BridgeEnvKey, BridgeEnvSource>>;
};

export async function loadBridgeEnv(): Promise<LoadedBridgeEnv> {
  const envPath = process.env.TELEGRAM_ENV ?? join(homedir(), ".claude", "channels", "telegram", ".env");
  const fromFile = parseBridgeEnv(await readFile(envPath, "utf8"));
  const merged: Partial<Record<BridgeEnvKey, string>> = { ...fromFile };
  const source: Partial<Record<BridgeEnvKey, BridgeEnvSource>> = {};
  for (const key of BRIDGE_ENV_KEYS) if (fromFile[key] !== undefined) source[key] = "file";
  for (const key of BRIDGE_ENV_KEYS) {
    if (!PROCESS_OVERRIDABLE.has(key)) continue;
    const live = process.env[key];
    if (live === undefined) continue;
    merged[key] = live;          // "" included, the kill switch
    source[key] = "process env";
  }
  if (!merged.TELEGRAM_BOT_TOKEN) throw new Error("TELEGRAM_BOT_TOKEN not found in " + envPath);
  return { ...merged, path: envPath, source };
}

// Where to tell the operator to go for a given key's EFFECTIVE value.
export function bridgeEnvOrigin(env: LoadedBridgeEnv, key: BridgeEnvKey): string {
  return env.source[key] === "process env" ? "the poller's process env" : env.path;
}

async function sessionsList(root: string): Promise<string[]> {
  try { return await readdir(join(root, "sessions")); } catch { return []; }
}

export type NoticeFallback = { chat: number; group: string; console?: string };
export async function replyViaOutbox(root: string, chat_id: number, text: string, consoleName?: string, replyToMessageId?: number, markup?: object, requestId?: string, requestHash?: string, format?: boolean, fallback?: NoticeFallback, kind?: string): Promise<void> {
  await appendOutboxLine(root, chat_id, { text, ...(kind ? { kind } : {}), ...(format ? { format: true } : {}),...(consoleName ? { console: consoleName } : {}), ...(requestId ? { request_id: requestId, request_hash: requestHash } : {}), ...(Number.isSafeInteger(replyToMessageId) && replyToMessageId! > 0 ? { reply_to_message_id: replyToMessageId } : {}), ...(markup ? { markup } : {}), ...(fallback ? { fallback_chat: fallback.chat, fallback_group: fallback.group, ...(fallback.console ? { fallback_console: fallback.console } : {}) } : {}) });
}

type NoticeDeps = Awaited<ReturnType<typeof noticeDeps>>;
const noticeDeps = async () => ({ table: await loadClassTable(), access: await loadAccess(), routes: readRoutes() });
const queueNotice = async (root: string, dm: number, to: ReturnType<typeof kindChat>, text: string, kind: string, deps: NoticeDeps): Promise<void> => {
  await replyViaOutbox(root, to.chat, text, undefined, undefined, undefined, undefined, undefined, undefined, to.group ? { chat: dm, group: to.group } : undefined);
  await copyToAlerts(root, kind, dm, text, deps);
};

export function makeHeartbeatAlert(root: string, dm: () => number | null, route: typeof kindChat): AlertFn {
  return async (name, ageSec) => {
    const chat = dm(), kindChat = route;
    if (chat === null) { console.error(`[poller] console ${name}'s wait heartbeat is stale (${ageSec}s) but there is no operator chat to alert`); return; }
    const text = `⚠️ chief "${name}"'s wait heartbeat has been stale for ${ageSec}s while its session is still running — the background waiter may have been silently killed. Check it.`;
    const deps = await noticeDeps();
    await queueNotice(root, chat, kindChat("chief-heartbeat-stale", chat, text, deps), text, "chief-heartbeat-stale", deps);
  };
}
export function makeRepeatedFailureAlert(root: string, dm: () => number | null, route: typeof kindChat): RepeatedFailureAlert {
  return async (session, error, count) => {
    const chat = dm(), kindChat = route;
    if (chat === null) { logRedacted(`[poller] ${session} failed ${count}x with the same error but there is no operator chat to alert`); return; }
    const text = `⚠️ bridge: every dispatch for ${session} has failed ${count} times in a row with the same error, and it keeps retrying:\n${error}\nIf this names plugin-profiles or another module, restart-bridge.sh may clear it; check the poller log.`;
    const deps = await noticeDeps();
    await queueNotice(root, chat, kindChat("bridge-dispatch-failed", chat, text, deps), text, "bridge-dispatch-failed", deps);
  };
}

export type MonitorSendFn = (text: string) => Promise<boolean>;
export type MonitorCfg = { send: MonitorSendFn | null; reason: string; operatorChat: number | null };
type MonitorDeps = { f?: typeof fetch; sleep?: (ms: number) => Promise<void>; mkSignal?: (ms: number) => AbortSignal };

const MONITOR_FETCH_MS = 10_000;
const MONITOR_SLEEP_CAP_MS = 1000;
const MONITOR_SEND_GAP_MS = 3000;         // a group takes about 20 messages a minute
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
  if (info.type !== "group" && info.type !== "supergroup") return refuse("not a group");   // a channel's id is negative like a group's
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
    await queueNotice(root, chat, kindChat("monitor-chat-down", chat, text, deps), text, "monitor-chat-down", deps);
  }
  catch (e) { monitorLastNoticeAt.delete(root); await unlink(marker).catch(() => {}); throw e; }
}

export async function flushMonitor(root: string, send: MonitorSendFn | null, nowMs: number, opts: { operatorChat?: number | null; reason?: string } = {}): Promise<void> {
  const dir = join(root, "monitor");
  const file = join(dir, "outbox.jsonl"), curFile = file + ".cursor", stateFile = join(dir, "state");
  const peeked = await peekNewLines<{ text?: unknown; at?: unknown }>(file, curFile);
  const lines = peeked.records.map((r, i) => ({ text: typeof r.text === "string" ? r.text : "", at: Number.isFinite(Date.parse(String(r.at))) ? Date.parse(String(r.at)) : 0, end: peeked.ends[i] })).filter((l) => l.text);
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

export function startFlushTimers(d: { root: string; send: SendFn; sendDoc?: SendDocFn; flushMs: number; monitorMs: number; monitor: () => MonitorCfg | null; now?: () => number }): () => void {
  const outboxTick = guarded(() => flushOutboxes(d.root, d.send, d.sendDoc));
  const flushTimer = setInterval(outboxTick, d.flushMs); // t13b-ok: the outbox flush timer in the existing poller process, no new service
  const monitorTimer = setInterval(guarded(async () => { const m = d.monitor(); if (m) await flushMonitor(d.root, m.send, (d.now ?? Date.now)(), m); }), d.monitorMs); // t13b-ok: the monitoring flush's own timer in the existing poller process, no new service
  for (const t of [flushTimer, monitorTimer]) if (typeof t.unref === "function") t.unref();
  return () => { clearInterval(flushTimer); clearInterval(monitorTimer); };
}

// Queue a local file for the chat; flushOutboxes sends it via sendDocument. The line is tagged with
// `via` and the file's sha256 so flushOutboxes can tell it from a page the bridge queued by hand.
export async function sendFileViaOutbox(root: string, chat_id: number, document_path: string, caption?: string, kind?: string): Promise<void> {
  const sha256 = createHash("sha256").update(await readFile(document_path)).digest("hex");
  await appendOutboxLine(root, chat_id, { document_path, via: SEND_FILE_VIA, sha256, ...(kind ? { kind } : {}), ...(caption ? { caption } : {}) });
}

// The poller-side document sender. The poller reads files outside any tool-permission
// hook, so it ships only what sits under <bridge root>/outgoing (where send-file copies
// its files): the real path must be inside that directory's real path, the path itself
// must not be a symlink, and the file must be regular and within the Bot API's 50 MB.
export const makeSendDoc = (token: string, root: string, operatorChat: number | null, upload: typeof sendDocument = sendDocument, beforeOpen?: () => Promise<void>, specCopyChat?: () => number | null): SendDocFn => async (chat, path, caption, expectSha256, signCopy) => {
  const toSpecGroup = signCopy === true && expectSha256 !== undefined && chat < 0 && chat === (specCopyChat?.() ?? null);
  if (!isAbsolute(path) || operatorChat === null || (chat !== operatorChat && !toSpecGroup)) return false;
  let bytes: Buffer;
  let name: string;
  try {
    const base = await realpath(join(root, "outgoing"));
    if (!(await realpath(path)).startsWith(base + sep)) return false;   // cheap refusal before anything is opened
    // Open once (a final-component symlink is refused; O_NONBLOCK so a FIFO cannot hang the poller),
    // then ask where the HELD descriptor lives, not where the name resolves now: on Linux that is
    // /proc/self/fd/<n>, which a swapped parent directory cannot change. Elsewhere the path is
    // resolved again and must land inside outgoing on the very inode we hold (a swap that survives
    // that needs a hard link into outgoing). The bytes sent are the descriptor's, never a re-open.
    await beforeOpen?.();   // test seam: lets a test swap a parent directory between the check and the open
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
  if (expectSha256 !== undefined && createHash("sha256").update(bytes).digest("hex") !== expectSha256) return false;   // not the bytes send-file checked
  return upload(token, chat, { name, bytes: bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer }, caption);
};

// --- getUpdates outage handling ---
// Before this, a non-ok getUpdates response (e.g. a Telegram-API-side Bad
// Gateway storm) returned [] silently and the main loop's catch (the ONLY
// place that slept) was never reached, so the loop re-hit the API every tick
// with zero delay for as long as the outage lasted. getUpdates now throws on
// non-ok (telegram-api.ts), routing it through the same catch as a network
// error; these two pure helpers decide how long to back off and when a
// still-ongoing outage is loud enough to need a log marker.

// Grows 1s -> 2s -> 4s ... capped at 30s across consecutive getUpdates
// failures; the caller resets to 0 on the next successful call, so a healthy
// poll never carries residual delay from a past outage.
export function getUpdatesBackoffMs(consecutiveFails: number): number {
  if (consecutiveFails <= 0) return 0;
  return Math.min(30_000, 1000 * 2 ** (consecutiveFails - 1));
}

// How long getUpdates has to be failing continuously before the outage is
// worth a loud log line (constant, not env-tunable, this is a fixed
// observability threshold, not an operator-facing knob).
export const OUTAGE_ALERT_AFTER_MS = 5 * 60 * 1000;

// Pure + testable without real timers. `outageStartedAt` is the ms timestamp of
// the first consecutive failure in the current episode; `lastAlertAt` is null
// until the first alert fires. True once the outage has run >= OUTAGE_ALERT_AFTER_MS
// AND (no alert has fired yet OR a full interval has passed since the last one),
// so a stuck outage keeps re-announcing itself at a bounded rate (a later reader
// can see it was still down, not just that it once was) instead of alerting once
// and going silent for the rest of the outage.
export function shouldAlertOutage(now: number, outageStartedAt: number, lastAlertAt: number | null): boolean {
  if (now - outageStartedAt < OUTAGE_ALERT_AFTER_MS) return false;
  return lastAlertAt === null || now - lastAlertAt >= OUTAGE_ALERT_AFTER_MS;
}

export async function main(): Promise<void> {
  installTimestampedLogging();
  await writeHostNs().catch((e) => console.error(`[poller] could not write the operator fence's host-ns: ${e}; operator verbs refuse until it exists`));
  const root = bridgeRoot();
  await writePollerEpoch(root).catch((e) => console.error(`[poller] could not write or clear poller-epoch: ${e}; fix the bridge root and restart`));
  const repoCwd = process.env.HIMMEL_REPO ?? process.cwd();
  const bridgeEnv = await loadBridgeEnv();
  const token = bridgeEnv.TELEGRAM_BOT_TOKEN!;
  const access = await loadAccess();
  const allow = makeAllow(access);
  // require-mention gate needs the bridge's own username to recognize a
  // mention. Resolved at startup, not per-message, best effort:
  // a failed lookup fails OPEN (every group behaves exactly as before)
  // rather than the bridge refusing to start. A transient startup failure is
  // retried on an unref'd timer (CR codex-1) so one flaky getMe cannot
  // disable mention gating for the whole process lifetime; the 1913-area
  // handleInbound wiring closes over this `let`, so a late resolve takes
  // effect on the next inbound message with no restart.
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
  // cap/transient/giveup/blocked notice: poller-side direct
  // send, works exactly when the claude layer can't run (quota cap), so failure
  // is never silent. Text per kind lives in the exported pure noticeText().
  const notify: NotifyFn = async (session, retryAt, kind) => {
    const m = await readMeta(root, session);
    if (!m) return;
    const when = retryAt ? retryAt.slice(11, 16) + " UTC" : "soon";
    await sendMessage(token, m.chat_id, noticeText(kind, when, MAX_RETRIES));
  };
  // documents sent to a chat are filed into the vault resolved from access.json
  const vaultFor: VaultForFn = (chatId) => vaultForChat(access, chatId);
  // a chat with an access.json `cwd` spawns its bounded run in that repo
  const cwdFor: CwdForFn = (chatId) => cwdForChat(access, chatId);
  // runFn -> dispatch -> coalesce -> isHolding -> runFn is a cycle, so the
  // hold predicate is late-bound. It reads false until `coalesce` exists a few
  // lines below, which is correct: nothing can be held before the coalescer is
  // constructed, and no run can have started either.
  let isHeldRef: (s: string) => boolean = () => false;
  const profiles = loadProfiles();
  const profileOf = (chat: number | null) => profileFor(chat, access, readRoutes(), profiles);
  const runFn = makeRunFn(root, repoCwd, undefined, undefined, notify, undefined, vaultFor, (s) => isHeldRef(s), cwdFor, undefined, access, undefined, { profileOf, preflight: usagePreflight });
  // a session failing the same way DISPATCH_FAIL_ALERT_AFTER times
  // in a row tells the operator's DM once (outbox-routed, like the heartbeat
  // alert below), instead of retrying silently forever.
  const repeatedFailureAlert = makeRepeatedFailureAlert(root, () => operatorChatId(access), kindChat);
  const dispatch = makeDispatcher(runFn, undefined, repeatedFailureAlert);
  await reconcile(root, isAlive);
  // photo downloads land in a shared root-level attachments/ (named by update_id,
  // unique + dedup-stable); the session is only routed later, in handleInbound
  const attachmentsDir = join(root, "attachments");
  // Attachments GC: sweep on startup, then once per day.
  // Age-based (default 7 days) so in-flight attachments are never touched.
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
  // voice → download + whisper.cpp transcript. Every failure path
  // replies an explicit error to the chat, acceptance: never a silent drop.
  const fetchVoice = makeFetchVoice({
    getFile: (id) => getFile(token, id),
    download: (fp, dest) => downloadFile(token, fp, dest),
    transcribe,
    sendFail: (chat) => sendMessage(token, chat, "⚠️ couldn't transcribe your voice note — try again or send it as text."),
    attachmentsDir,
  });
  // document/PDF download. Mirrors fetchImage, but preserves the
  // original filename's extension (so the Read tool detects PDFs), the
  // server-side file_path is the fallback. Telegram getFile caps at ~20MB; a
  // larger file resolves null here and degrades to caption-only forwarding.
  const fetchDoc: FetchDocFn = async (file_id, update_id, file_name) => {
    const fp = await getFile(token, file_id);
    if (!fp) return null;
    await mkdir(attachmentsDir, { recursive: true });
    const dest = join(attachmentsDir, `${update_id}${safeExt(file_name, safeExt(fp, ".pdf"))}`);
    return (await downloadFile(token, fp, dest)) ? dest : null;
  };
  // never-a-silent-drop notice for a document we couldn't download.
  // "may exceed", fetchDoc returns null identically for the ~20MB getFile cap, a
  // 4xx, or a timeout, so the notice can't assert a single cause.
  const notifyDocFail: NotifyDocFailFn = async (chatId, name) => {
    await sendMessage(token, chatId, `⚠️ couldn't download "${name}" (it may exceed Telegram's ~20MB limit) — I forwarded your caption only.`);
  };
  const send: SendFn = async (chat, text, replyTo, markup, format) => {
    let messageId: number | undefined;
    await sendMessage(token, chat, text, undefined, undefined, id => { messageId = id; }, replyTo, markup, format);
    return messageId;
  };
  // inbound.jsonl's cursor is ROOT-scoped, not chat-scoped, so a
  // "your messages were dropped" notice has no originating chat to reply into.
  // It goes to the operator's own DM: in a DM Telegram's chat_id IS the sender
  // id, so the global allowFrom identity (the same one isOperatorIdentity
  // trusts) is that chat. No allowlist configured → log-only, exactly as the
  // prolonged-outage notice degrades.
  const operatorChat = operatorChatId(access);
  const onCursorReset: OnCursorReset = async ({ file, cursor, size }) => {
    if (operatorChat === null) return;
    const gap = cursor - size;
    // "may not have been" (CR codex-2): the offset gap cannot establish
    // delivery status. A cursor past EOF also happens when an OLDER file is
    // restored over one whose lines were all processed first, those messages
    // WERE delivered. Asserting a loss would push the operator into resending
    // work that already ran.
    await send(operatorChat, `⚠️ bridge inbox recovery: the read cursor was at byte ${cursor} but ${file} is only ${size} bytes — the file shrank underneath it. Anything in the ~${gap} bytes between them is no longer on disk and may not have been delivered. I have reset the cursor to ${size}; please resend anything you did not get an answer to.`);
  };
  // Remote auto-actions: the trusted bridge parses a structured `/arm`
  // and invokes auto-action.sh DIRECTLY. The agent is never in the trust path. Inert
  // unless TELEGRAM_AUTO_ACTIONS enables an op (default OFF). `runScript` spawns the
  // privileged script argv-array (no shell string, fix I2) with cwd=repoCwd. The child
  // INHERITS the full bridge env BY DESIGN ("inherit the system", the operator
  // requirement): arm-resume.sh needs .env/HANDOVER_DIR/PATH/py-armor, and anticipated
  // future ops need more (file-ticket → Jira token, run-named-skill → ANTHROPIC), so a
  // secret denylist is wrong here. The env is NOT an attacker surface: the child is
  // himmel's own trusted script and the /arm arg is passed as validated positional args,
  // never into env. We strip only TELEGRAM_BOT_TOKEN (+ TELEGRAM_OWN_POLLER), the one
  // credential the arm path demonstrably never needs (fix M3). The arm runs
  // FIRE-AND-FORGET (autoFire) so a slow `--time smart` arm never stalls the ingest loop.
  // Read from the bridge .env (with a real process env var still winning),
  // this used to be process.env ONLY, so the documented .env location
  // was inert. The describe* wrapper also makes a configured-but-inert value say so
  // at startup instead of looking identical to "off".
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
  // authorize = operator-identity (global allowFrom) AND chat-allowlisted (makeAllow):
  // the operator in a DM or an allowlisted group arms; a non-operator group member or a
  // non-allowlisted chat is refused. Self-sufficient, re-asserts the chat gate (CR S1).
  const afkSudoDeps = { access: () => access, installed: helperInstalled, runHelper: spawnHelper, reply: (chat: number, text: string, markup?: object) => replyViaOutbox(root, chat, text, undefined, undefined, markup), log: logRedacted };
  const afkPrompts = makeAfkSudoPrompts();
  const afkSudo = makeAfkSudoGate(afkSudoDeps, afkPrompts);
  // Approve / Deny buttons on the request DM. The Approve tap only sends a ForceReply prompt.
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
  const configRestore = makeConfigRestoreGate({ access: () => access, enrolled: configRestoreEnrolled, run: spawnConfigRestore, reply: (chat: number, text: string) => replyViaOutbox(root, chat, text), log: logRedacted });
  const peerReply = makeLegacyPeerReply({ root, operatorChat: () => operatorChatId(access), reply: (chat, text) => replyViaOutbox(root, chat, text) });
  const autoGate: AutoGate = { enabledOps, authorize: (from, chat_id) => isAllowed(access, from) && allow(from, chat_id), fire: autoFire, afkSudo, configRestore, peerReply };
  // Operator -> chief routing. Same authorize as /arm, global
  // allowFrom sender AND an allowed chat, so the gate is unchanged; the ack rides
  // the per-chat outbox like every other bridge reply.
  const consoleGate: ConsoleRouteGate = { authorize: autoGate.authorize, reply: (chat, text, name, replyTo) => replyViaOutbox(root, chat, text, name, replyTo) };
  const replyDeps: ReplyChatDeps = { root, access: () => access, routes: readRoutes, gate: consoleGate, locked: () => lockdownEnabled(root), log: logRedacted };
  const chatRoutes: ChatRoutes = {
    reply: async (msg) => {
      const group = msg.chat_id < 0 ? replyGroupOf(msg.chat_id, access, readRoutes()) : null;
      if (!group) return false;
      await dispatchReplyChat(replyDeps, msg, group);
      return true;
    },
    noModel: makeNoModelRoute({ root, auto: autoGate, consoleRoute: consoleGate, replyDeps, profileOf, vaultOf: (chat) => vaultForChat(access, chat), clip: spawnClip }),
  };
  // "Send to chief" / "Choose chief" buttons: same authorize as a typed /chief.
  const chiefTap = makeChiefTap({
    root,
    authorize: autoGate.authorize,
    prompt: async (chat, text) => {
      let mid: number | null = null;
      const ok = await sendMessage(token, chat, text, undefined, undefined, (m) => { mid = m; }, undefined, { force_reply: true, input_field_placeholder: "Your message for the chief" });
      return ok ? mid : null;
    },
    picker: (chat, text, markup) => sendMessage(token, chat, text, undefined, undefined, undefined, undefined, markup),
    answer: (id, text) => answerCallbackQuery(token, id, text),
  });
  // Burst coalescing: handleInbound requests through this instead
  // of dispatching per message, so a burst becomes ONE run.
  const coalesce = makeBurstCoalescer(dispatch);
  isHeldRef = coalesce.isHolding;   // closes the runFn -> dispatch -> coalesce cycle declared above
  // Its own short timer, the main loop below blocks in a 30s long-poll, so
  // driving the flush from the tick would stretch a 4s quiet window to 30s.
  const BATCH_TICK_MS = intervalEnvMs(process.env.TELEGRAM_BATCH_TICK_MS, 500);
  const batchTimer = setInterval(guarded(() => coalesce.flushDue(Date.now())), BATCH_TICK_MS);
  if (typeof batchTimer.unref === "function") batchTimer.unref();
  // typing indicator while a session's bounded child works, and
  // while a burst is being held: during the quiet window nothing
  // is in flight, so without this the operator gets several seconds of dead
  // silence after sending, which reads as "the bridge is down", the opposite
  // of the reassurance this indicator exists to give.
  const TYPING_MS = intervalEnvMs(process.env.TELEGRAM_TYPING_MS, 4000);
  const isBusy = (s: string) => dispatch.isInFlight(s) || coalesce.isHolding(s);
  const typingTimer = setInterval(guarded(() => signalTyping(root, isBusy, () => sessionsList(root), (chat) => sendChatAction(token, chat))), TYPING_MS);
  if (typeof typingTimer.unref === "function") typingTimer.unref();
  // Flush outboxes on an independent ~1s timer so a bounded run's reply lands without
  // waiting up to 30s for the next long-poll to complete (T4). A cold child is a separate
  // process that appends to outbox.jsonl as it works, so the concurrent flush still earns
  // its keep. The flush path touches only outbox files; the run path touches only
  // inbox/meta/pending, disjoint, so the timer adds no shared-file race.
  const FLUSH_MS = intervalEnvMs(process.env.TELEGRAM_FLUSH_MS, 1000);
  const MONITOR_FLUSH_MS = 3000;
  let monitorCfg: MonitorCfg | null = null;
  startFlushTimers({ root, send, sendDoc: makeSendDoc(token, root, operatorChat, undefined, undefined, () => groupChat(readRoutes().chats["spec-copy"], access, "spec-copy").chat), flushMs: FLUSH_MS, monitorMs: MONITOR_FLUSH_MS, monitor: () => monitorCfg });
  startMonitoringCheck({ check: () => checkMonitoring(bridgeEnv), apply: (m) => { monitorCfg = { send: m.send, reason: m.reason, operatorChat }; } });
  // Stale chief-waiter heartbeat alert. chief-wait.sh
  // rewrites consoles/<name>.md.wait on every poll; a gap past
  // HEARTBEAT_STALE_MS while the chief's own session is still alive means
  // its background waiter may have died silently (an unreproduced
  // harness low-memory kill), a SIGKILL alone re-invokes the chief, so
  // this alert only fires for the silent case. heartbeatAlerted persists
  // across ticks so a stale episode alerts exactly once until re-armed.
  const HEARTBEAT_STALE_MS = intervalEnvMs(process.env.TELEGRAM_HEARTBEAT_STALE_MS, DEFAULT_STALE_MS);
  const HEARTBEAT_CHECK_MS = intervalEnvMs(process.env.TELEGRAM_HEARTBEAT_CHECK_MS, 60_000);
  const heartbeatAlerted: AlertedState = new Map();
  const heartbeatAlert = makeHeartbeatAlert(root, () => operatorChat, kindChat);
  const heartbeatTimer = setInterval(guarded(() => checkStaleHeartbeats(root, Date.now(), HEARTBEAT_STALE_MS, heartbeatAlerted, censusSessionAlive, heartbeatAlert)), HEARTBEAT_CHECK_MS); // t13b-ok: unref'd periodic check in the existing poller process, no new service
  if (typeof heartbeatTimer.unref === "function") heartbeatTimer.unref();
  // The station config watcher: a deleted, truncated or key-losing config
  // file alerts within one pass; config-audit.sh sends the alerts, a failure only logs.
  const configWatchTimer = setInterval(guarded(() => runConfigWatch(logRedacted)), 60_000); // t13b-ok: unref'd periodic check in the existing poller process, no new service
  if (typeof configWatchTimer.unref === "function") configWatchTimer.unref();
  // Outage tracking across loop iterations: consecutive getUpdates
  // failures drive the backoff, outageStartedAt/lastOutageAlertAt drive the
  // rate-limited log marker. All three reset together on the next clean call.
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
      // a poll-loop heartbeat, printed on EVERY successful getUpdates,
      // including a quiet one with zero new updates, which never touches the offset
      // file (ingestUpdates only rewrites it when maxId advances). Without this,
      // "poller alive but neither appending nor advancing the offset" is invisible:
      // bridgeProcs>=1 and conflictLines==0 were BOTH true for the entire 2026-08-03
      // ~16h wedge. the bridge restart's verify step and watchdog treat this line (or
      // the offset file actually advancing) as the real liveness proof.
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
        // Log-only: no non-Telegram operator-alert path (e.g. a
        // PushNotification/hermes hook) exists in this repo to raise this on,
        // and Telegram itself is exactly what's down, so this can't alert
        // through it either. The recovery line above closes the span for a
        // later reader of this (now timestamped) log.
        console.error(`[poller] *** PROLONGED OUTAGE: getUpdates has been failing continuously since ${new Date(outageStartedAt).toISOString()} (~${downMin}min) ***`);
      }
      await Bun.sleep(backoffMs);
      continue;
    }
    // Button taps are not messages: ingest skips them, and they advance the offset like any update.
    dispatchAfkCallbacks(updates, afkTapUnlessLocked(root, (t) => afkTap(t) || chiefTap(t)));
    // Ordering: see repairThenIngest's own comment for why
    // the repair must run before the ingest append, not after.
    await repairThenIngest(root, updates, allow, fetchImage, fetchVoice, fetchDoc, notifyDocFail, onCursorReset);
    // fresh records are peeked and acked one at a time inside ingestBatch below
    // Per-BATCH, so it resets every poll tick: a chat whose fault persists is
    // re-notified on the next batch rather than silenced for the session.
    const notifiedChats = new Set<number>();
    // dispatch (not runFn) everywhere: runs fire WITHOUT blocking this loop,
    // ingest keeps polling while bounded children work
    // coalesce (not dispatch): each inbound RECORDS intent, so a same-tick burst
    // is one run even before the quiet window elapses, the intra-tick race the
    // ticket calls near-free to close.
    // isOperator = global allowFrom identity: a per-group
    // allowFrom member is an ordinary group member and stays fully triaged,
    // plus the anonymous-admin substitute id in a group that opted in via
    // `trustAnonymousAdmins`, which is the only form the
    // operator's own posts take in a group he has "Remain anonymous" on for.
    // handleBatch, not a bare for-await: one record's I/O failure must not take
    // the rest of the already-consumed batch with it.
    await ingestBatch(
      root,
      (i) => routeInbound(inboundToDelivered(i), chatRoutes, (m) => handleInbound(root, m, coalesce, autoGate, undefined, (from, chat_id, sender_chat) => isOperatorIdentity(access, from, chat_id, sender_chat), (chatId, text) => sendMessage(token, chatId, text).then(() => undefined), requireMentionFor, botUsername, consoleGate)),
      // sendMessage, NOT replyViaOutbox: the outbox is
      // written INTO the same session directory whose failure caused the drop,
      // so on an unwritable session it fails too, and the bridge would then eat
      // that chat's messages indefinitely with nothing but supervisor.log to show
      // for it, staying alive because the root inbound log is still fine. A
      // direct send shares no state with the session, so the one failure that
      // matters most is exactly the one it can still report.
      (i) => {
        // ONE notice per chat per batch (CR coderabbit-2). The failure this
        // reports is usually per-SESSION and persistent (an unwritable session
        // directory fails for every message to that chat), so a naive
        // notice-per-record turns a broken chat into a burst of identical alerts,
        // which is the resource spam the triage gate exists to prevent, aimed at the
        // operator. Every dropped record is still logged individually below.
        if (notifiedChats.has(i.chat_id)) {
          logRedacted(`[poller] drop notice suppressed (chat already notified this batch) for update ${i.update_id} chat ${redactChatId(i.chat_id)}`);
          return;
        }
        notifiedChats.add(i.chat_id);
        // The boolean IS the error channel: sendMessage returns false on a
        // permanent 4xx, a transport failure, or exhausted retries rather than
        // throwing (telegram-api.ts), so ignoring it would let the visibility
        // guarantee fail silently, the exact shape of this whole ticket.
        void sendMessage(token, i.chat_id, `⚠️ Your last message could not be queued (update ${i.update_id}) and was NOT answered — please resend. Details in supervisor.log.`)
          .then((ok) => { if (!ok) logRedacted(`[poller] drop notice UNDELIVERED for update ${i.update_id} chat ${redactChatId(i.chat_id)} — this log is now the only record of the drop`); })
          .catch((e) => { console.error(`[poller] drop notice threw for update ${i.update_id}: ${e}`); });
      },
      onCursorReset,
    );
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
