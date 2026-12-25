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
    const fence = /^(`{3,})(.*)$/.exec(lines[i]);
    if (fence) {
      const rest = fence[2];
      const closer = new RegExp(`^\`{${fence[1].length},}\\s*$`);
      let j = i + 1;
      const closeAt = lines.findIndex((l, k) => k > i && closer.test(l));
      const body: string[] = rest && !(closeAt > 0 && /^[A-Za-z0-9_+#.-]+$/.test(rest)) ? [rest] : [];
      while (j < lines.length && !closer.test(lines[j])) body.push(lines[j++]);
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
const GETUPDATES_ABORT_MARGIN_MS = 10_000;
export class TelegramApiError extends Error {
  constructor(message: string, readonly code: number) { super(message); this.name = "TelegramApiError"; }
}
export async function getUpdates(token: string, offset: number, timeout = 30, f: F = fetch, abortMarginMs = GETUPDATES_ABORT_MARGIN_MS): Promise<any[]> {
  const res = await f(API(token, "getUpdates") + `?offset=${offset}&timeout=${timeout}`,
    { signal: AbortSignal.timeout(timeout * 1000 + abortMarginMs) });
  const j: any = await res.json();
  if (!j.ok) throw new TelegramApiError(`getUpdates not ok: ${j.description ?? res.status}`, Number.isSafeInteger(j.error_code) ? j.error_code : res.status);
  return j.result ?? [];
}
export async function getMe(token: string, f: F = fetch): Promise<string | null> {
  try {
    const res = await f(API(token, "getMe"), { signal: AbortSignal.timeout(10_000) });
    const j: any = await res.json().catch(() => ({}));
    if (!j.ok || typeof j.result?.username !== "string") return null;
    return j.result.username;
  } catch { return null; }
}
export async function sendChatAction(token: string, chat_id: number, f: F = fetch): Promise<void> {
  try {
    await f(API(token, "sendChatAction"), { method: "POST",
      headers: { "content-type": "application/json" }, body: JSON.stringify({ chat_id, action: "typing" }) });
  } catch {}
}

export async function answerCallbackQuery(token: string, callback_query_id: string, text: string, f: F = fetch): Promise<void> {
  try {
    await f(API(token, "answerCallbackQuery"), { method: "POST",
      headers: { "content-type": "application/json" }, body: JSON.stringify({ callback_query_id, text }) });
  } catch {}
}

export async function setMessageReaction(token: string, chat_id: number, message_id: number, emoji: string, f: F = fetch): Promise<boolean> {
  try {
    const res = await f(API(token, "setMessageReaction"), { method: "POST", signal: AbortSignal.timeout(10_000),
      headers: { "content-type": "application/json" }, body: JSON.stringify({ chat_id, message_id, reaction: [{ type: "emoji", emoji }] }) });
    const j: any = await res.json().catch(() => ({}));
    if (res.ok && j?.ok === true) return true;
    console.error(`[telegram] setMessageReaction ${res.status} chat=${redactChatId(chat_id)}: ${j?.description ?? ""}`);
  } catch { console.error(`[telegram] setMessageReaction transport failure chat=${redactChatId(chat_id)}`); }
  return false;
}

export const redactChatId = (chat_id: number): string => {
  const digits = String(chat_id).replace(/^-/, "");
  return digits.length > 2 ? `***${digits.slice(-2)}` : "***";
};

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
      console.error(`[telegram] sendMessage transport failure chat=${redactChatId(chat_id)}`);
      return false;
    }
    if (r.code === 429) { if (attempt < 4) await sleep((r.retryAfter ?? 1) * 1000); continue; }
    if (html !== null && r.code === 400 && /can't parse entities/i.test(String(r.description ?? ""))) { html = null; continue; }
    if (r.kind === "permanent") {
      console.error(`[telegram] sendMessage ${r.code} chat=${redactChatId(chat_id)}: ${r.description ?? ""}`);
      return false;
    }
    if (attempt < 4) await sleep(1000);
  }
  console.error(`[telegram] sendMessage gave up after retries chat=${redactChatId(chat_id)}`);
  return false;
}
const DOC_UPLOAD_TIMEOUT_MS = 120_000;
const CAPTION_LIMIT = 1024;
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
    try { bytes = await Bun.file(source).arrayBuffer(); }
    catch { console.error(`[telegram] sendDocument cannot read the file chat=${redactChatId(chat_id)}`); return false; }
  } else ({ name, bytes } = source);
  const [head, rest] = captionParts(caption);
  for (let attempt = 0; attempt < 5; attempt++) {
    const form = new FormData();
    form.set("chat_id", String(chat_id));
    if (head) form.set("caption", head);
    form.set("document", new File([bytes], name));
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
const FILE_FETCH_TIMEOUT_MS = 30_000;
export async function getFile(token: string, file_id: string, f: F = fetch): Promise<string | null> {
  const res = await f(API(token, "getFile") + `?file_id=${encodeURIComponent(file_id)}`, { signal: AbortSignal.timeout(FILE_FETCH_TIMEOUT_MS) });
  const j: any = await res.json().catch(() => ({}));
  if (!j.ok || !j.result?.file_path) { console.error(`[telegram] getFile not ok: ${j.description ?? res.status}`); return null; }
  return j.result.file_path;
}
export async function downloadFile(token: string, file_path: string, dest: string, f: F = fetch): Promise<boolean> {
  try {
    const res = await f(`https://api.telegram.org/file/bot${token}/${file_path}`, { signal: AbortSignal.timeout(FILE_FETCH_TIMEOUT_MS) });
    if (!res.ok) { console.error(`[telegram] file download ${res.status} for ${file_path}`); return false; }
    await writeFile(dest, Buffer.from(await res.arrayBuffer()));
    return true;
  } catch (e) { console.error(`[telegram] file download failed for ${file_path}: ${e}`); return false; }
}
