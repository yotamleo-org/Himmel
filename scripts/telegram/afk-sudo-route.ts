import { existsSync, readFileSync } from "node:fs";
import { GROUP_ANONYMOUS_BOT_ID, isAllowed, isOperatorIdentity, type Access } from "./gate";
import { classify } from "./router";

export const AFK_SUDO_HELPER = "/usr/local/libexec/himmel/afk-sudo";
const LINE = /^\s*(approve|deny)\s+([a-z2-7]{8})\b(.*)$/is;
const MALFORMED = /^\s*approve\s+\S+\s.*(?<!\d)\d{3}[ -]?\d{3}(?!\d)/is;

export type AfkSudoLine = { verb: "approve" | "deny"; id: string; code: string };
export type AfkSudoMsg = { from: number; chat_id: number; text: string; sender_chat?: number; forwarded?: boolean; caption?: boolean; reply_to_message_id?: number; reply_to_bot?: boolean; reply_to_text?: string };
export type AfkSudoTap = { callback_id: string; from: number; chat_id: number; data: string };
export type HelperRun = (args: string[], stdin: string) => Promise<{ code: number; stdout: string }>;
export type AfkSudoDeps = {
  access: () => Access;
  installed: () => boolean;
  runHelper: HelperRun;
  reply: (chat_id: number, text: string, markup?: object) => Promise<void>;
  log: (line: string) => void;
  sudoChat?: () => number | null;
};
export type AfkSudoCallbackDeps = AfkSudoDeps & {
  operatorId: () => number | null;
  prompt: (chat_id: number, text: string) => Promise<number | null>;
  answer: (callback_id: string, text: string) => Promise<void>;
  replyChat?: (chat_id: number) => boolean;
};

const TOMBSTONE_MS = 3_600_000;
export type PromptVerb = "approve" | "deny";
export type AfkSudoPrompt = { id: string; verb: PromptVerb; expired: boolean; used: boolean };
export type AfkSudoPrompts = {
  add: (chat_id: number, message_id: number, id: string, verb?: PromptVerb) => void;
  get: (chat_id: number, message_id: number) => AfkSudoPrompt | null;
  use: (chat_id: number, message_id: number) => void;
  live: (chat_id: number) => string[];
};
export function makeAfkSudoPrompts(now: () => number = Date.now, ttlMs = 150_000): AfkSudoPrompts {
  const m = new Map<string, { id: string; verb: PromptVerb; at: number; used: boolean }>();
  const key = (c: number, p: number) => `${c}:${p}`;
  return {
    add(c, p, id, verb = "approve") {
      for (const [k, v] of m) if (now() - v.at > TOMBSTONE_MS) m.delete(k);
      m.set(key(c, p), { id, verb, at: now(), used: false });
    },
    get(c, p) {
      const v = m.get(key(c, p));
      return v ? { id: v.id, verb: v.verb, expired: now() - v.at > ttlMs, used: v.used } : null;
    },
    use(c, p) { const v = m.get(key(c, p)); if (v) v.used = true; },
    live(c) {
      const ids = new Set<string>();
      for (const [k, v] of m) if (k.startsWith(`${c}:`) && v.verb === "approve" && !v.used && now() - v.at <= ttlMs) ids.add(v.id);
      return [...ids];
    },
  };
}

export function parseAfkSudo(text: string): AfkSudoLine | null {
  const m = LINE.exec(text);
  if (!m) return null;
  return { verb: m[1].toLowerCase() as "approve" | "deny", id: m[2].toLowerCase(), code: m[3].replace(/\s+/g, "") };
}

function eligible(deps: AfkSudoDeps, msg: AfkSudoMsg, inSudoChat = true): boolean {
  const sudoChat = inSudoChat ? (deps.sudoChat ?? noticeChatFromConfig)() : null;
  return msg.forwarded === false && msg.caption === false
    && String(msg.from) !== String(GROUP_ANONYMOUS_BOT_ID) && msg.sender_chat === undefined
    && (msg.chat_id === msg.from || (sudoChat !== null && msg.chat_id === sudoChat)) && isAllowed(deps.access(), msg.from);
}

function runVerb(deps: AfkSudoDeps, verb: "approve" | "deny" | "lockdown", id: string, code: string, from: number, chat_id: number): void {
  const who = ["--from", String(from), "--chat", String(chat_id)];
  const args = verb === "lockdown" ? [verb, ...who, ...(code ? ["--with-nonce"] : [])] : [verb, id, ...who];
  void deps.runHelper(args, code ? `${code}\n` : "")
    .then((res) => {
      const first = res.stdout.split("\n")[0]?.trim() || `exit ${res.code}`;
      const said = verb === "approve" && res.code === 0 && first.startsWith("result=ran ")
        ? "approved; the result comes from the notice bot"
        : verb === "approve" && first.startsWith("result=replay")
          ? "that code was already used, so nothing ran and the request is still pending. Wait for the next code (it changes every 30 seconds), tap Approve again and reply with the nonce and the new code."
          : verb === "deny" && first.startsWith("result=locked")
            ? `three wrong nonces were sent for this request, so a deny now also needs a current code: deny ${id} <nonce> <code>. Nothing ran; the request is still pending.`
          : verb === "lockdown" && res.code === 0 && first.startsWith("result=lockdown-nonce-sent")
            ? "nothing is switched off yet. The notice bot sent a lockdown nonce: send /afk-lockdown <that nonce> within 2 minutes."
            : first;
      return deps.reply(chat_id, `${res.code === 0 ? "✅" : "⚠️"} afk-sudo ${verb}${id && ` ${id}`}: ${said}`);
    })
    .catch((e) => deps.log(`[afk-sudo] ${verb} ${id} failed: ${e}`));
}

const LOCKDOWN = /^\s*\/afk-lockdown(?:@\w+)?(?=\s|$)(.*)$/is;
const LOCKDOWN_NONCE = /^[0-9A-Za-z]{8}$/;

function lockdown(deps: AfkSudoDeps, msg: AfkSudoMsg, rest: string): true {
  if (!eligible(deps, msg, false)) {
    deps.log("[afk-sudo] lockdown refused: not a typed message in the operator's private chat");
    return true;
  }
  const nonce = rest.trim();
  if (nonce !== "" && !LOCKDOWN_NONCE.test(nonce)) {
    void deps.reply(msg.chat_id, "⚠️ afk-sudo: /afk-lockdown takes nothing, or the 8-character lockdown nonce from the notice bot; nothing ran").catch(() => {});
    return true;
  }
  runVerb(deps, "lockdown", "", nonce, msg.from, msg.chat_id);
  return true;
}

const OPCMD = /^\s*\/op(?:@\w+)?(?=\s|$)(.*)$/is;
const OP_NAME = /^[a-z][a-z0-9-]{0,30}$/;
const OP_PAIR = /^[a-z_]{1,20}=[^"]*$/;
const OP_MAX_PAIRS = 8;
const OP_MAX_LEN = 800;

export function parseOp(rest: string): { name: string; args: string[]; code?: string } | string {
  const text = rest.trim();
  if (text.length === 0) return "usage: /op <name> key=value ...";
  if (text.length > OP_MAX_LEN) return "the op line is too long";
  if ((text.match(/"/g)?.length ?? 0) % 2 !== 0) return "an unbalanced double quote";
  const words = (text.match(/(?:[^\s"]+|"[^"]*")+/g) ?? []).map((w) => w.replace(/"/g, ""));
  const code = words.length > 1 && /^\d{6}$/.test(words[words.length - 1]) ? words.pop() : undefined;
  const [name, ...args] = words;
  if (!OP_NAME.test(name ?? "")) return "the op name is not a-z, 0-9 and -";
  if (args.length > OP_MAX_PAIRS) return "too many parameters";
  const bad = args.find((a) => !OP_PAIR.test(a));
  if (bad !== undefined) return `"${bad.slice(0, 30)}" is not key=value`;
  return code === undefined ? { name, args } : { name, args, code };
}

function opRequest(deps: AfkSudoDeps, msg: AfkSudoMsg, rest: string): true {
  if (!eligible(deps, msg, false)) {
    deps.log("[afk-sudo] op refused: not a typed message in the operator's private chat");
    return true;
  }
  const p = parseOp(rest);
  if (typeof p === "string") {
    void deps.reply(msg.chat_id, `⚠️ afk-sudo op: ${p}, nothing ran`).catch(() => {});
    return true;
  }
  const proof = p.code === undefined ? [] : ["--proof"];
  void deps.runHelper(["op-request", "--session", "telegram-op", "--ticket", "operator", ...proof, "--", p.name, ...p.args],
    p.code === undefined ? "" : `${p.code}\n`)
    .then((res) => {
      const first = res.stdout.split("\n")[0]?.trim() || `exit ${res.code}`;
      const id = res.code === 0 && first.startsWith("result=pending ") ? /(?:^| )id=(\S+)/.exec(first)?.[1] : undefined;
      const markup = id === undefined ? null : afkApprovalKeyboard(id);
      const text = `${res.code === 0 ? "✅" : "⚠️"} afk-sudo op ${p.name}: ${first}`;
      return markup ? deps.reply(msg.chat_id, text, markup) : deps.reply(msg.chat_id, text);
    })
    .catch((e) => deps.log(`[afk-sudo] op ${p.name} failed: ${e}`));
  return true;
}

const CODE_REPLY = /^\s*([0-9A-Za-z]{4})\s*(\d{3})[\s-]?(\d{3})\s*$/;
const DENY_REPLY = /^\s*([0-9A-Za-z]{4})\s*(?:(\d{3})[\s-]?(\d{3}))?\s*$/;
const denyInput = (m: RegExpExecArray): string => (m[2] ? `${m[1]} ${m[2]}${m[3]}` : m[1]);
const BARE_CODE = /^\s*\d{6}\s*$/;
const NONCE_HINT = "4-character nonce from the notice bot's message";
const holdsId = (text: string, id: string): boolean => text.toLowerCase().split(/[^0-9a-z]+/).includes(id);
const idThenCode = (rest: string, id: string): boolean => new RegExp(`${id}\\d{6}$`, "i").test(rest);
const CODE_RUN = /(?<!\d)\d(?:[\s-]*\d){5}/u;
const CODE_ONLY = /^\d{6,7}$/u;
const TAP_PROMPT_FIRST_LINE = /^(?:Approve|Deny) [a-z2-7]{8}: reply to this message with the 4-character nonce/;
const CODE_FOR_PROMPT_LINE = /^Code for [a-z2-7]{8}:$/;
const PAIR_IN_TEXT = /(?<![0-9A-Za-z])[0-9A-Za-z]{4}\s*\d{3}[\s-]?\d{3}(?!\d)/;
const forgottenPromptReply = (msg: AfkSudoMsg): boolean => msg.reply_to_bot === true
  && (TAP_PROMPT_FIRST_LINE.test(msg.reply_to_text ?? "") || CODE_FOR_PROMPT_LINE.test(msg.reply_to_text ?? ""));
const holdWhilePromptWaits = (msg: AfkSudoMsg): boolean => msg.reply_to_bot !== true || PAIR_IN_TEXT.test(fold(msg.text));
const asciiDigit = (d: string): string => {
  let n = 0, cp = d.codePointAt(0)!;
  while (/\p{Nd}/u.test(String.fromCodePoint(cp - 1))) { cp--; n++; }
  return String(n % 10);
};
const fold = (text: string): string => text.normalize("NFKC").replace(/\p{Cf}/gu, "").replace(/\p{Nd}/gu, asciiDigit);
const wholeCode = (text: string): boolean => CODE_ONLY.test(fold(text).replace(/[\s\p{Z}\p{P}−]/gu, ""));
const pairCode = (text: string): boolean => CODE_REPLY.test(fold(text).replace(/[\s\p{P}]+$/u, ""));

function codeReply(deps: AfkSudoDeps, prompts: AfkSudoPrompts, msg: AfkSudoMsg, p: AfkSudoPrompt): true {
  if (!eligible(deps, msg)) {
    deps.log(`[afk-sudo] code reply for ${p.id} refused: not a typed message in the operator's private chat or the sudo chat`);
    return true;
  }
  const say = (text: string) => void deps.reply(msg.chat_id, text).catch(() => {});
  const tap = p.verb === "deny" ? "Deny" : "Approve";
  if (p.used) {
    say(`⚠️ afk-sudo: the prompt for ${p.id} was already used, nothing ran. If that request is still pending, tap ${tap} on it again for a new prompt; if it already ran or ended, nothing more is needed.`);
    return true;
  }
  if (p.expired) {
    say(`⚠️ afk-sudo: the prompt for ${p.id} expired, nothing ran. If that request is still pending, tap ${tap} on it again for a new prompt; if it already ran or ended, nothing more is needed.`);
    return true;
  }
  if (p.verb === "deny") {
    const n = DENY_REPLY.exec(msg.text);
    if (!n) {
      say(`⚠️ afk-sudo: a deny takes the ${NONCE_HINT} (with the 6-digit code after it only once the helper asks). Nothing ran; the prompt still waits.`);
      return true;
    }
    prompts.use(msg.chat_id, msg.reply_to_message_id!);
    runVerb(deps, "deny", p.id, denyInput(n), msg.from, msg.chat_id);
    return true;
  }
  const m = CODE_REPLY.exec(msg.text);
  if (!m) {
    const cause = wholeCode(msg.text)
      ? `that is the 6-digit code alone. Reply with the ${NONCE_HINT} first, then the code (<nonce> <code>)`
      : holdsId(msg.text, p.id)
        ? `that holds the request id. Reply with only the ${NONCE_HINT} and the 6-digit code (<nonce> <code>)`
        : `could not read that as a nonce and a code. Reply with the ${NONCE_HINT}, then the 6-digit code (<nonce> <code>)`;
    say(`⚠️ afk-sudo: ${cause}. Nothing ran; the prompt still waits.`);
    return true;
  }
  prompts.use(msg.chat_id, msg.reply_to_message_id!);
  runVerb(deps, "approve", p.id, `${m[1]} ${m[2]}${m[3]}`, msg.from, msg.chat_id);
  return true;
}

const isOutsidePrApprove = (text: string): boolean => classify(text).kind === "approve";

const CODE_WORD = /(?<![\p{L}\p{N}_])(?<![\p{L}\p{N}_]-)\d{3}[\s-]?\d{3}(?![\p{L}\p{N}_-])/u;
const PAIR_SCREEN = /(?<![0-9A-Za-z])(?:[0-9A-Za-z]{4}\s*|(?=[A-Za-z]{0,3}\d)[0-9A-Za-z]{4}-)\d{3}[\s-]?\d{3}(?!\d)/g;
const KEPT_WORD = /^[a-z]{4}\s+/;
const CODE_WORD_GLOBAL = new RegExp(CODE_WORD.source, `${CODE_WORD.flags}g`);
const NUMBER_LABEL = /(?:(?:^|[^\p{L}\p{N}\p{M}_]|(?<=[^\p{L}\p{N}\p{M}_])[\uFE0E\uFE0F])(?:pid|pr|decision) ?|#)$/iu;
export const CODE_PLACEHOLDER = "[number held]";

export type SudoCodeScreen = { hold: true } | { hold: false; text: string; masked: string[] };

export function screenSudoCode(text: string): SudoCodeScreen {
  if (parseAfkSudo(text) !== null || LOCKDOWN.test(text) || OPCMD.test(text) || MALFORMED.test(text) || wholeCode(text)) return { hold: true };
  let folded = "";
  const starts: number[] = [], ends: number[] = [];
  let at = 0;
  for (const ch of text) {
    const f = fold(ch);
    for (let i = 0; i < f.length; i++) { starts.push(at); ends.push(at + ch.length); }
    folded += f;
    at += ch.length;
  }
  const hits: { from: number; to: number; whole?: number }[] = [];
  for (const m of folded.matchAll(PAIR_SCREEN)) {
    const at0 = m.index!, to = at0 + m[0].length;
    const word = KEPT_WORD.exec(m[0]);
    const from = word ? at0 + word[0].length : at0;
    const clean = new RegExp(CODE_WORD.source, `${CODE_WORD.flags}y`);
    clean.lastIndex = from;
    hits.push(word && clean.test(folded) && clean.lastIndex === to ? { from, to, whole: at0 } : { from: at0, to });
  }
  const pairs = hits.map((h) => ({ from: h.whole ?? h.from, to: h.to }));
  for (const m of folded.matchAll(CODE_WORD_GLOBAL)) {
    const from = m.index!, to = from + m[0].length;
    if (pairs.some((h) => from < h.to && to > h.from) || NUMBER_LABEL.test(folded.slice(0, from))) continue;
    hits.push({ from, to });
  }
  if (hits.length === 0) return { hold: false, text, masked: [] };
  hits.sort((a, b) => a.from - b.from);
  const masked: string[] = [];
  let out = "", pos = 0;
  for (const h of hits) {
    out += text.slice(pos, starts[h.from]) + CODE_PLACEHOLDER;
    pos = ends[h.to - 1];
    masked.push(`••••${folded.slice(h.from, h.to).replace(/\D/g, "").slice(-2)}`);
  }
  out += text.slice(pos);
  if (out.split(CODE_PLACEHOLDER).join("").replace(/[\s\p{P}\p{Z}]/gu, "") === "") return { hold: true };
  let rest = "", at1 = 0;
  for (const h of hits) { rest += text.slice(at1, starts[h.whole ?? h.from]); at1 = ends[h.to - 1]; }
  rest += text.slice(at1);
  if (rest.replace(/[\s\p{P}\p{Z}]/gu, "") === "") return { hold: true };
  return { hold: false, text: out, masked };
}

export function makeAfkSudoGate(deps: AfkSudoDeps, prompts?: AfkSudoPrompts): (msg: AfkSudoMsg) => boolean {
  return (msg) => {
    if (!deps.installed()) return false;
    const lock = LOCKDOWN.exec(msg.text);
    if (lock) return lockdown(deps, msg, lock[1]);
    const opc = OPCMD.exec(msg.text);
    if (opc) return opRequest(deps, msg, opc[1]);
    const prompt = prompts && msg.reply_to_message_id != null ? prompts.get(msg.chat_id, msg.reply_to_message_id) : null;
    if (prompt) return codeReply(deps, prompts!, msg, prompt);
    const line = parseAfkSudo(msg.text);
    if (!line) {
      if (isOutsidePrApprove(msg.text)) return false;
      if (MALFORMED.test(msg.text)) {
        deps.log("[afk-sudo] approve with a malformed id consumed");
        if (eligible(deps, msg)) {
          void deps.reply(msg.chat_id, "⚠️ afk-sudo: the id is not 8 letters, nothing ran").catch(() => {});
        }
        return true;
      }
      if (forgottenPromptReply(msg) && eligible(deps, msg)) {
        void deps.reply(msg.chat_id, "⚠️ afk-sudo: that code prompt expired or is not known, nothing ran. If the request is still pending, tap Approve on it again or send: approve <request id> <nonce> <code>; if it already ran or ended, nothing more is needed.").catch(() => {});
        return true;
      }
      if (CODE_RUN.test(fold(msg.text)) && eligible(deps, msg)) {
        const waiting = prompts?.live(msg.chat_id) ?? [];
        if (waiting.length > 0 && holdWhilePromptWaits(msg)) {
          void deps.reply(msg.chat_id, `⚠️ afk-sudo: a code sent as a plain message is not taken, nothing ran. Reply to the "Approve ${waiting.join('" or "Approve ')}" prompt, or send: approve ${waiting.length === 1 ? waiting[0] : "<request id>"} <nonce> <code>`).catch(() => {});
          return true;
        }
      }
      if ((wholeCode(msg.text) || pairCode(msg.text))
        && isOperatorIdentity(deps.access(), msg.from, msg.chat_id, msg.sender_chat)) {
        void deps.reply(msg.chat_id, '⚠️ afk-sudo: held a code-shaped message; nothing ran. To approve, in your private chat with this bot (never in a group) send "approve <request id> <nonce> <code>" as one message, or tap Approve on the request there and reply to that prompt. To send a number as text, prefix it with "text:".').catch(() => deps.log("[afk-sudo] hold notice failed"));
        return true;
      }
      return false;
    }
    if (!eligible(deps, msg)) {
      deps.log(`[afk-sudo] ${line.verb} ${line.id} refused: not a typed message in the operator's private chat`);
      return true;
    }
    if (line.verb === "approve" && (/^\d{6}$/.test(fold(line.code)) || idThenCode(line.code, line.id))) {
      const form = `approve ${line.id} <nonce> <code>`;
      void deps.reply(msg.chat_id, /^\d{6}$/.test(fold(line.code))
        ? `⚠️ afk-sudo: approve needs the ${NONCE_HINT} before the code: ${form}. Nothing ran.`
        : `⚠️ afk-sudo: the request id is already in "approve ${line.id}"; after it send only the ${NONCE_HINT} and the code: ${form}. Nothing ran.`).catch(() => {});
      return true;
    }
    const denied = line.verb === "deny" ? DENY_REPLY.exec(line.code) : null;
    if (line.verb === "deny" && !denied) {
      void deps.reply(msg.chat_id, `⚠️ afk-sudo: deny needs the ${NONCE_HINT}: deny ${line.id} <nonce>. Nothing ran.`).catch(() => {});
      return true;
    }
    runVerb(deps, line.verb, line.id, denied ? denyInput(denied) : line.code, msg.from, msg.chat_id);
    return true;
  };
}

const BUTTON = /^afk:(approve|deny):([a-z2-7]{8})$/;
const REQUEST_ID = /^[a-z2-7]{8}$/;

export function afkApprovalKeyboard(id: string): object | null {
  if (!REQUEST_ID.test(id)) return null;
  return { inline_keyboard: [[{ text: "✅ Approve", callback_data: `afk:approve:${id}` }, { text: "❌ Deny", callback_data: `afk:deny:${id}` }]] };
}

export function makeAfkSudoCallback(deps: AfkSudoCallbackDeps, prompts: AfkSudoPrompts): (tap: AfkSudoTap) => boolean {
  const answer = (id: string, text: string) => void deps.answer(id, text).catch(() => {});
  return (tap) => {
    if (!deps.installed()) return false;
    const m = BUTTON.exec(tap.data);
    if (!m) return false;
    const verb = m[1] as "approve" | "deny";
    const id = m[2];
    const op = deps.operatorId();
    const sudoChat = (deps.sudoChat ?? noticeChatFromConfig)();
    const where = tap.chat_id === tap.from || tap.chat_id === sudoChat || deps.replyChat?.(tap.chat_id) === true;
    if (!where || !isAllowed(deps.access(), tap.from) || op === null || op !== tap.from) {
      deps.log(`[afk-sudo] ${verb} ${id} button refused: not the operator in their private chat, a reply group or the sudo chat`);
      answer(tap.callback_id, "Not authorized.");
      return true;
    }
    const text = verb === "deny"
      ? `Deny ${id}: reply to this message with the ${NONCE_HINT}. A wrong nonce leaves the request pending.`
      : `Approve ${id}: reply to this message with the ${NONCE_HINT}, then the 6-digit code (<nonce> <code>), not the request id. A wrong code with the right nonce ends the request; a wrong nonce leaves it pending until three wrong nonces have been sent; after that it ends the request.`;
    const want = verb === "deny" ? "the nonce" : "the code";
    const askIn = tap.chat_id === sudoChat ? tap.chat_id : tap.from;
    void deps.prompt(askIn, text)
      .then((mid) => {
        if (mid != null) prompts.add(askIn, mid, id, verb);
        answer(tap.callback_id, mid != null ? `Reply with ${want}` : `Could not ask for ${want}`);
      })
      .catch((e) => { deps.log(`[afk-sudo] ${verb} ${id} prompt failed: ${e}`); answer(tap.callback_id, `Could not ask for ${want}`); });
    return true;
  };
}

export function dispatchAfkCallbacks(updates: any[], tap: (t: AfkSudoTap) => boolean): void {
  for (const u of updates) {
    const cq = u?.callback_query;
    if (!cq || typeof cq.data !== "string" || typeof cq.id !== "string") continue;
    const from = cq.from?.id, chat_id = cq.message?.chat?.id;
    if (!Number.isSafeInteger(from) || !Number.isSafeInteger(chat_id)) continue;
    tap({ callback_id: cq.id, from, chat_id, data: cq.data });
  }
}

export const AFK_SUDO_CONFIG ="/etc/himmel/afk-sudo.json";
export function noticeChatFromConfig(path = AFK_SUDO_CONFIG): number | null {
  try {
    const n = JSON.parse(readFileSync(path, "utf8")).notice_chat_id;
    return typeof n === "number" && Number.isInteger(n) && n < 0 && n >= -1e15 && /^-[1-9][0-9]{0,15}$/.test(String(n)) ? n : null;
  } catch { return null; }
}
export function assertSudoChatNotReplyChat(sudoChat: number | null, access: { groups?: Record<string, { mode?: string } | undefined> } | null): void {
  if (sudoChat === null) return;
  if (access?.groups?.[String(sudoChat)]?.mode === "reply") {
    throw new Error(`afk-sudo config refused: sudo chat ${sudoChat} (notice_chat_id) is also configured as a reply chat in access.json groups; use a different chat for each`);
  }
}
export function operatorIdFromConfig(path = AFK_SUDO_CONFIG): number | null {
  try {
    const n = Number(JSON.parse(readFileSync(path, "utf8")).operator_id);
    return Number.isSafeInteger(n) ? n : null;
  } catch { return null; }
}

export const spawnHelper: HelperRun = async (args, stdin) => {
  const p = Bun.spawn(["sudo", "-n", AFK_SUDO_HELPER, ...args], {
    stdin: new Blob([stdin]), stdout: "pipe", stderr: "pipe", env: { PATH: "/usr/bin:/bin" },
  });
  const [stdout, code] = await Promise.all([new Response(p.stdout).text(), p.exited]);
  return { code, stdout };
};

export const helperInstalled = (): boolean => existsSync(AFK_SUDO_HELPER);
