import { writeFile } from "node:fs/promises";
import { basename } from "node:path";
import { splitParts } from "./chief-route";

const API = (t: string, m: string) => `https://api.telegram.org/bot${t}/${m}`;
type F = typeof fetch;

const esc = (s: string): string => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");

function isCodeAlone(s: string): boolean {
  if (/\n/.test(s) || /[.!?]$/.test(s)) return false;
  if (!/\s/.test(s)) return /\d/.test(s);
  return /^[a-z.\/~$]/.test(s) && !/,\s/.test(s) && !/\*\*[^*]+\*\*/.test(s) && /[*_`$|&;<>=\\]/.test(s);
}

function code(s: string): string {
  return s.split(/(`[^`\n]+`)/).map((seg, i) => i % 2 === 1 ? `<code>${esc(seg.slice(1, -1))}</code>` : esc(seg)).join("");
}

function inline(line: string): string {
  let out = "";
  let last = 0;
  for (const m of line.matchAll(/`[^`\n]+`|\*\*(?:[^*\n`]|`[^`\n]*`)+\*\*/g)) {
    const t = m[0];
    out += esc(line.slice(last, m.index)) + (t[0] === "`" ? `<code>${esc(t.slice(1, -1))}</code>` : `<b>${code(t.slice(2, -2))}</b>`);
    last = m.index + t.length;
  }
  return out + esc(line.slice(last));
}

export function toTelegramHtml(text: string): string {
  const trimmed = text.trim();
  if (isCodeAlone(trimmed)) return `<code>${esc(trimmed)}</code>`;
  const lines = text.split("\n");
  const out: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    const oneLine = /^```(.+?)```\s*$/.exec(lines[i]);
    if (oneLine) {
      out.push(`<pre>${esc(oneLine[1])}</pre>`);
      continue;
    }
    if (/^```/.test(lines[i])) {
      const rest = lines[i].slice(3);
      let j = i + 1;
      const closeAt = lines.findIndex((l, k) => k > i && /^```\s*$/.test(l));
      const body: string[] = rest && !(closeAt > 0 && /^[A-Za-z0-9_+#.-]+$/.test(rest)) ? [rest] : [];
      while (j < lines.length && !/^```\s*$/.test(lines[j])) body.push(lines[j++]);
      out.push(`<pre>${esc(body.join("\n"))}</pre>`);
      i = j;
      continue;
    }
    const bullet = /^(\s*)[-*] (.*)$/.exec(lines[i]);
    out.push(bullet ? `${bullet[1]}• ${inline(bullet[2])}` : inline(lines[i]));
  }
  const first = lines[0];
  const next = lines[1];
  if (lines.length > 1 && first.trim() && first.length <= 100 && !/\*\*|`|^\s*[-*] /.test(first)
      && (next.trim() === "" || /^\s*([-*]|\d+\.) /.test(next))) out[0] = `<b>${out[0]}</b>`;
  return out.join("\n");
}
// A non-ok response (e.g. a Telegram-API-side Bad Gateway storm)
// THROWS instead of returning []. poller.ts's main loop already wraps getUpdates
// in a try/catch for network errors; folding the API-level failure into that same
// path lets it back off instead of hot-looping with zero delay, which is what a
// silent [] used to produce. An ok:true call still never throws (below). That
// path stays fail-open for a malformed result array.
//
// Client-side abort deadline.
// `timeout` above is only a QUERY PARAMETER telling Telegram how long to hold the
// connection open server-side; it does NOT bound the fetch itself. Without a
// client-side abort, a stalled transport (or a response whose body never
// completes) left `await f(...)` / `await res.json()` pending forever, no
// reject, so the catch/backoff above (and the outage marker) never
// fired, and the bridge went silently deaf while the process stayed alive and
// the supervisor saw nothing wrong. The deadline is set slightly LONGER than the
// server-side long-poll timeout, so a healthy long poll (which returns at or
// before `timeout` seconds, whether from an update arriving or Telegram's own
// timeout) is never cut short. Per the WHATWG fetch spec, aborting a signal
// aborts BOTH the in-flight request and, once headers have arrived, the response
// body stream, so this one signal covers res.json() too, the same pattern
// getFile/downloadFile below already use for FILE_FETCH_TIMEOUT_MS.
const GETUPDATES_ABORT_MARGIN_MS = 10_000;
export class TelegramApiError extends Error {
  constructor(message: string, readonly code: number) { super(message); this.name = "TelegramApiError"; }
}
export async function getUpdates(token: string, offset: number, timeout = 30, f: F = fetch, abortMarginMs = GETUPDATES_ABORT_MARGIN_MS): Promise<any[]> {
  const res = await f(API(token, "getUpdates") + `?offset=${offset}&timeout=${timeout}`,
    { signal: AbortSignal.timeout(timeout * 1000 + abortMarginMs) });
  const j: any = await res.json();
  if (!j.ok) throw new TelegramApiError(`getUpdates not ok: ${j.description ?? res.status}`, Number.isSafeInteger(j.error_code) ? j.error_code : res.status);
  return j.result ?? [];   // tolerate a malformed ok:true with no result array (never throw downstream)
}
// Resolve the bridge's own bot username: the require-mention gate
// needs it to recognize `@<botusername>` in group text. Best-effort, null on
// any failure (network, non-ok, malformed result), so the caller can fail
// open rather than the whole bridge refusing to start over a transient
// getMe hiccup.
export async function getMe(token: string, f: F = fetch): Promise<string | null> {
  try {
    const res = await f(API(token, "getMe"), { signal: AbortSignal.timeout(10_000) });
    const j: any = await res.json().catch(() => ({}));
    if (!j.ok || typeof j.result?.username !== "string") return null;
    return j.result.username;
  } catch { return null; }
}
// Best-effort "typing…" indicator. No retries, failures swallowed,
// a missed indicator is harmless; it must never disturb the poll loop.
export async function sendChatAction(token: string, chat_id: number, f: F = fetch): Promise<void> {
  try {
    await f(API(token, "sendChatAction"), { method: "POST",
      headers: { "content-type": "application/json" }, body: JSON.stringify({ chat_id, action: "typing" }) });
  } catch {}
}

// Best-effort ack of an inline-button tap (stops the client spinner, may show a
// toast). No retries, failures swallowed, like sendChatAction.
export async function answerCallbackQuery(token: string, callback_query_id: string, text: string, f: F = fetch): Promise<void> {
  try {
    await f(API(token, "answerCallbackQuery"), { method: "POST",
      headers: { "content-type": "application/json" }, body: JSON.stringify({ callback_query_id, text }) });
  } catch {}
}

// Redact chat_id for logs (CR public-474): it's a stable user/group identifier
// and these logs get captured into session notes committed to a vault. For
// longer ids, keeps the last 2 digits so repeated failures for the same chat
// can still be correlated without exposing the raw id.
export const redactChatId = (chat_id: number): string => {
  const digits = String(chat_id).replace(/^-/, "");
  return digits.length > 2 ? `***${digits.slice(-2)}` : "***";
};

// Returns whether Telegram actually ACCEPTED the message. The HTTP request
// succeeded AND the Bot API JSON reports `ok: true` (same success signal
// getUpdates/getFile validate; an HTTP 200 with `{ ok: false }` is NOT a
// delivery). A permanent 4xx drop or retry-exhaustion returns false rather
// than throwing, so best-effort callers can ignore it while a caller that must
// know delivery happened (e.g. luna-sync-alert's cooldown state) can gate on it.

export type SendOpts = { replyToMessageId?: number; replyMarkup?: object; noPreview?: boolean; timeoutMs?: number };
export type SendResult = { ok: true; messageId: number } | { ok: false; code: number | null; kind: "permanent" | "transient" | "not-sent" | "maybe-sent" };
type Attempt = SendResult & { retryAfter?: number; description?: string };
const NOT_SENT_CODES = new Set(["ECONNREFUSED", "ENOTFOUND", "EAI_AGAIN"]);

async function sendOnce(token: string, chat_id: number, text: string, o: SendOpts, f: F, signal?: AbortSignal, html = false): Promise<Attempt> {
  let res: Response;
  try {
    res = await f(API(token, "sendMessage"), { method: "POST", ...(signal ? { signal } : {}),
      headers: { "content-type": "application/json" }, body: JSON.stringify({ chat_id, text, ...(html ? { parse_mode: "HTML" } : {}), ...(Number.isSafeInteger(o.replyToMessageId) && o.replyToMessageId! > 0 ? { reply_parameters: { message_id: o.replyToMessageId, allow_sending_without_reply: true } } : {}), ...(o.replyMarkup ? { reply_markup: o.replyMarkup } : {}), ...(o.noPreview ? { link_preview_options: { is_disabled: true } } : {}) }) });
  } catch (e: any) {
    const code = e?.code ?? e?.cause?.code;
    return { ok: false, code: null, kind: typeof code === "string" && NOT_SENT_CODES.has(code) ? "not-sent" : "maybe-sent" };
  }
  const j: any = await res.json().catch(() => ({}));
  if (res.ok && j?.ok === true) return { ok: true, messageId: Number.isSafeInteger(j.result?.message_id) && j.result.message_id > 0 ? j.result.message_id : 0 };
  const permanent = res.status >= 400 && res.status < 500 && res.status !== 429;
  return { ok: false, code: res.status, kind: permanent ? "permanent" : "transient", retryAfter: j?.parameters?.retry_after, description: j?.description };
}

export async function sendMessageResult(token: string, chat_id: number, text: string, opts: SendOpts, f: F = fetch): Promise<SendResult> {
  const r = await sendOnce(token, chat_id, text, opts, f, AbortSignal.timeout(opts.timeoutMs ?? 15_000));
  return r.ok ? { ok: true, messageId: r.messageId } : { ok: false, code: r.code, kind: r.kind };
}

const TELEGRAM_MESSAGE_LIMIT = 4096;
export async function sendMessage(token: string, chat_id: number, text: string,
    f: F = fetch, sleep: (ms:number)=>Promise<void> = (ms)=>Bun.sleep(ms), receipt?: (messageId: number) => void, replyToMessageId?: number, replyMarkup?: object, format?: boolean): Promise<boolean> {
  if (text.length <= TELEGRAM_MESSAGE_LIMIT) return sendOneMessage(token, chat_id, text, f, sleep, receipt, replyToMessageId, replyMarkup, format);
  const parts = splitParts(text);
  for (let i = 0; i < parts.length; i++) {
    if (!await sendOneMessage(token, chat_id, parts[i], f, sleep, receipt, i === 0 ? replyToMessageId : undefined, i === parts.length - 1 ? replyMarkup : undefined, format)) return false;
  }
  return true;
}

async function sendOneMessage(token: string, chat_id: number, text: string,
    f: F, sleep: (ms:number)=>Promise<void>, receipt?: (messageId: number) => void, replyToMessageId?: number, replyMarkup?: object, format?: boolean): Promise<boolean> {
  let html = format ? toTelegramHtml(text) : null;
  for (let attempt = 0; attempt < 5; attempt++) {
    const r = await sendOnce(token, chat_id, html ?? text, { replyToMessageId, replyMarkup }, f, undefined, html !== null);
    if (r.ok) { if (r.messageId > 0) receipt?.(r.messageId); return true; }
    if (r.code === null) {
      // A lost response is indistinguishable from a failed send; retrying can duplicate alerts.
      console.error(`[telegram] sendMessage transport failure chat=${redactChatId(chat_id)}`);
      return false;
    }
    if (r.code === 429) { if (attempt < 4) await sleep((r.retryAfter ?? 1) * 1000); continue; }
    if (html !== null && r.code === 400 && /can't parse entities/i.test(String(r.description ?? ""))) { html = null; continue; }
    if (r.kind === "permanent") {
      console.error(`[telegram] sendMessage ${r.code} chat=${redactChatId(chat_id)}: ${r.description ?? ""}`);
      return false;
    }
    if (attempt < 4) await sleep(1000);                      // transient 5xx (or 2xx ok:false) → bounded retry (skip on last attempt, no retry follows)
  }
  console.error(`[telegram] sendMessage gave up after retries chat=${redactChatId(chat_id)}`);
  return false;
}
// Send a local file as a document (multipart; any file type, the Bot
// API caps uploads at 50 MB, the caller refuses an oversize file before it gets here).
// Same contract as sendMessage: true only on a Bot API ok:true, a permanent 4xx or
// retry exhaustion returns false, a lost response is NOT retried (it would duplicate).
const DOC_UPLOAD_TIMEOUT_MS = 120_000;
const CAPTION_LIMIT = 1024;
// A caption over the Bot API limit is cut at the last whitespace inside it; the rest goes as a follow-up message.
export function captionParts(caption: string | undefined): [string | undefined, string] {
  if (!caption || caption.length <= CAPTION_LIMIT) return [caption, ""];
  const head = caption.slice(0, CAPTION_LIMIT);
  const ws = head.search(/\s\S*$/);
  const end = ws > 0 ? ws : /[\uD800-\uDBFF]/.test(head[CAPTION_LIMIT - 1]) ? CAPTION_LIMIT - 1 : CAPTION_LIMIT;
  return [caption.slice(0, end), caption.slice(end).trimStart()];
}
export type DocSource = string | { name: string; bytes: ArrayBuffer };
export async function sendDocument(token: string, chat_id: number, source: DocSource, caption?: string,
    f: F = fetch, sleep: (ms:number)=>Promise<void> = (ms)=>Bun.sleep(ms), receipt?: (messageId: number) => void): Promise<boolean> {
  let bytes: ArrayBuffer;
  let name: string;
  if (typeof source === "string") {
    name = basename(source);
    try { bytes = await Bun.file(source).arrayBuffer(); }   // a file gone or unreadable since the caller's check is a refusal, never a throw
    catch { console.error(`[telegram] sendDocument cannot read the file chat=${redactChatId(chat_id)}`); return false; }
  } else ({ name, bytes } = source);   // bytes the caller already validated: no second open of a path that could be swapped
  const [head, rest] = captionParts(caption);
  for (let attempt = 0; attempt < 5; attempt++) {
    const form = new FormData();
    form.set("chat_id", String(chat_id));
    if (head) form.set("caption", head);
    form.set("document", new File([bytes], name));   // BunFile ignores the filename arg
    let res: Response;
    try {
      res = await f(API(token, "sendDocument"), { method: "POST", body: form, signal: AbortSignal.timeout(DOC_UPLOAD_TIMEOUT_MS) });
    } catch {
      console.error(`[telegram] sendDocument transport failure chat=${redactChatId(chat_id)}`);
      return false;
    }
    const j: any = await res.json().catch(() => ({}));
    if (res.ok && j?.ok === true) {
      if (Number.isSafeInteger(j.result?.message_id) && j.result.message_id > 0) receipt?.(j.result.message_id);
      if (rest && !(await sendMessage(token, chat_id, rest, f, sleep))) console.error(`[telegram] sendDocument caption overflow not delivered chat=${redactChatId(chat_id)}`);
      return true;
    }
    if (res.status === 429) { if (attempt < 4) await sleep((j?.parameters?.retry_after ?? 1) * 1000); continue; }
    if (res.status >= 400 && res.status < 500) {
      console.error(`[telegram] sendDocument ${res.status} chat=${redactChatId(chat_id)}: ${j?.description ?? ""}`);
      return false;
    }
    if (attempt < 4) await sleep(1000);
  }
  console.error(`[telegram] sendDocument gave up after retries chat=${redactChatId(chat_id)}`);
  return false;
}
// Bound on file-fetch calls: unlike getUpdates (long-poll bounds itself), a hung
// getFile/download would stall the single-threaded ingest loop indefinitely (CR).
const FILE_FETCH_TIMEOUT_MS = 30_000;
// Resolve a file_id to its server-side file_path. Null on any
// failure, caller decides whether to forward the message without the file.
export async function getFile(token: string, file_id: string, f: F = fetch): Promise<string | null> {
  const res = await f(API(token, "getFile") + `?file_id=${encodeURIComponent(file_id)}`, { signal: AbortSignal.timeout(FILE_FETCH_TIMEOUT_MS) });
  const j: any = await res.json().catch(() => ({}));
  if (!j.ok || !j.result?.file_path) { console.error(`[telegram] getFile not ok: ${j.description ?? res.status}`); return null; }
  return j.result.file_path;
}
// Download a resolved file_path to dest. False on failure (logged, never throws,
// a write error must degrade to caption-only forwarding, not bubble into ingest).
export async function downloadFile(token: string, file_path: string, dest: string, f: F = fetch): Promise<boolean> {
  try {
    const res = await f(`https://api.telegram.org/file/bot${token}/${file_path}`, { signal: AbortSignal.timeout(FILE_FETCH_TIMEOUT_MS) });
    if (!res.ok) { console.error(`[telegram] file download ${res.status} for ${file_path}`); return false; }
    await writeFile(dest, Buffer.from(await res.arrayBuffer()));
    return true;
  } catch (e) { console.error(`[telegram] file download failed for ${file_path}: ${e}`); return false; }
}
