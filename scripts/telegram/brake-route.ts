import { accessSync, closeSync, constants, lstatSync, openSync, readFileSync, readSync, statSync } from "node:fs";
import { spawn as nodeSpawn } from "node:child_process";
import { join } from "node:path";
import { operatorChatId, type Access } from "./gate";
import type { AuditFields } from "./auto-action";
import type { BrakeClaim } from "./router";

export type SpawnResult = { code: number | null; stdout: string; stderr: string; timedOut: boolean };
export type SpawnFn = (argv: string[], opts: { stdin?: string; timeoutMs: number; maxOutBytes?: number }) => Promise<SpawnResult>;
export type BrakeMsg = { from: number; chat_id: number; text: string; ts?: number; update_id?: number; forwarded?: boolean; caption?: boolean };
export type BrakeDeps = {
  access: () => Access | null;
  botUsername: () => string | null;
  spawn: SpawnFn;
  nowMs: () => number;
  reply: (chat: number, text: string) => Promise<void>;
  audit: (f: AuditFields) => Promise<void>;
  repoRoot: string;
};

const SOFT_HALT_BOUND_MS = 30_000;
const SNAPSHOT_BOUND_MS = 10_000;
const SNAPSHOT_MAX_BYTES = 8 * 1024 * 1024;
const ACTION_BOUND_MS = 60_000;
const TXN_BOUND_MS = 15_000;
const MAX_REPLY = 3500;
const AT_MOST_ONCE = "at-most-once: if the bridge crashes after the claim, this command is lost; resend it";
const USAGE = "usage: /brake [text] · /kill [reason] then /kill confirm <code> · /resume <receipt-id> then /resume confirm <code>";

export const makeSpawn = (env: NodeJS.ProcessEnv = process.env): SpawnFn => (argv, opts) => new Promise((resolve) => {
  let out = "", err = "", done = false;
  const finish = (r: SpawnResult) => { if (!done) { done = true; resolve(r); } };
  let child;
  try { child = nodeSpawn(argv[0], argv.slice(1), { stdio: ["pipe", "pipe", "pipe"], env }); }
  catch (e) { finish({ code: null, stdout: "", stderr: String(e), timedOut: false }); return; }
  const cap = opts.maxOutBytes ?? 65536;
  child.stdout.on("data", (d) => { if (out.length < cap) out += String(d).slice(0, cap - out.length); });
  child.stderr.on("data", (d) => { if (err.length < 65536) err += String(d).slice(0, 65536 - err.length); });
  child.on("error", (e) => finish({ code: null, stdout: out, stderr: err + String(e), timedOut: false }));
  child.on("close", (code) => finish({ code, stdout: out, stderr: err, timedOut: false }));
  child.stdin.on("error", () => {});
  child.stdin.end(opts.stdin ?? "");
  const timer = setTimeout(() => finish({ code: null, stdout: out, stderr: err, timedOut: true }), opts.timeoutMs);
  if (typeof timer.unref === "function") timer.unref();
});

export const defaultSpawn: SpawnFn = makeSpawn();

const executor = (repoRoot: string) => join(repoRoot, "scripts", "mission-control", "emergency-brake.py");
const py = (repoRoot: string, ...args: string[]) => ["python3", "-I", executor(repoRoot), ...args];

type Txn = { rc: number | null; json: any; stderr: string };
async function txn(root: string, deps: BrakeDeps, op: Record<string, unknown>): Promise<Txn> {
  const r = await deps.spawn(py(deps.repoRoot, "bridge-txn", "--root", root), { stdin: JSON.stringify(op), timeoutMs: TXN_BOUND_MS });
  let json: any = null;
  const line = r.stdout.trim().split("\n").pop() ?? "";
  try { json = JSON.parse(line); } catch { json = null; }
  return { rc: r.timedOut ? null : r.code, json, stderr: r.stderr };
}

const txnFailure = (t: Txn): string => {
  if (t.rc === 4) return "busy, retry";
  if (t.json?.code === "BRIDGE_STATE_UNCERTAIN" || /BRIDGE_STATE_UNCERTAIN/.test(t.stderr)) return "brake transaction log unreadable; use the station";
  return "could not complete; retry";
};

const clip = (s: string, max = MAX_REPLY): string => (s.length > max ? s.slice(0, max - 2) + "\n…" : s);
const failText = (r: SpawnResult): string => {
  if (r.timedOut) return "running; check /mission or status shortly (the run was not interrupted)";
  const out = r.stdout.trim();
  if (out) return out;
  const err = /BRAKE-ERR (\S+)(?: (.*))?/.exec(r.stderr);
  return err ? `refused ${err[1]}${err[2] ? `: ${err[2]}` : ""}` : `failed rc ${r.code}`;
};

type Ctx = {
  root: string; msg: BrakeMsg; claim: BrakeClaim; deps: BrakeDeps; actor: string;
  base: { update_id: number; chat: number; user: number };
  audit: (rc: number, result: string) => Promise<void>;
  say: (text: string) => Promise<void>;
};

const lastJson = (stdout: string): any => { try { return JSON.parse(stdout.trim().split("\n").pop() ?? ""); } catch { return null; } };

async function refuseIneligible(msg: BrakeMsg, claim: BrakeClaim, deps: BrakeDeps, audit: Ctx["audit"], say: Ctx["say"]): Promise<boolean> {
  const op = operatorChatId(deps.access());
  if (op === null || msg.from !== op) { await audit(1, "refused-ineligible"); return true; }
  if (msg.chat_id < 0) { await audit(1, "refused-group"); await say("private chat only"); return true; }
  const age = deps.nowMs() / 1000 - (msg.ts ?? Number.NaN);
  const stale = !(Number.isFinite(age) && age >= -5 && age <= 60);
  if (msg.chat_id !== msg.from || msg.forwarded === true || msg.caption === true || stale) { await audit(1, "refused-ineligible"); return true; }
  if (claim.tagged) { await audit(1, "refused-tagged"); await say("no model tag on brake verbs"); return true; }
  if (typeof msg.update_id !== "number" || !Number.isInteger(msg.update_id)) { await audit(1, "refused-no-update-id"); return true; }
  return false;
}

export async function routeBrake(root: string, msg: BrakeMsg, claim: BrakeClaim, deps: BrakeDeps): Promise<void> {
  const audit: Ctx["audit"] = (rc, result) => deps.audit({ chat_id: msg.chat_id, user: msg.from, forwarded: msg.forwarded === true, op: "brake", arg: claim.kind, time: "-", rc, result });
  const say: Ctx["say"] = async (text) => { try { await deps.reply(msg.chat_id, clip(text)); } catch { return; } };
  if (await refuseIneligible(msg, claim, deps, audit, say)) return;
  const c: Ctx = { root, msg, claim, deps, actor: `telegram:${msg.from}`, base: { update_id: msg.update_id!, chat: msg.chat_id, user: msg.from }, audit, say };
  if (claim.kind === "brake-malformed") { await routeMalformed(c, claim); return; }
  const claimed = await txn(root, deps, { op: "claim", update_id: c.base.update_id });
  if (claimed.json?.outcome === "replay") { await audit(1, "replay"); return; }
  if (claimed.json?.outcome !== "claimed") { await audit(3, "claim-failed"); await say(txnFailure(claimed)); return; }
  if (claim.kind === "brake") await doBrake(c, claim.text);
  else if (claim.kind === "kill") await doKillIssue(c, claim.reason);
  else if (claim.kind === "resume") await doResumeIssue(c, claim.receipt);
  else await doConfirm(c, claim.kind === "kill-confirm" ? "kill" : "resume", claim.code);
}

async function routeMalformed(c: Ctx, claim: Extract<BrakeClaim, { kind: "brake-malformed" }>): Promise<void> {
  if (claim.confirm) {
    const k = await txn(c.root, c.deps, { op: "claim", update_id: c.base.update_id });
    if (k.json?.outcome === "replay") { await c.audit(1, "replay"); return; }
    const consumed = k.json?.outcome === "claimed" ? await txn(c.root, c.deps, { op: "confirm", ...c.base, kind: claim.verb, code: "", malformed: true }) : k;
    if (consumed.rc !== 0 || consumed.json === null) { await c.audit(3, "malformed-confirm-failed"); await c.say(`${txnFailure(consumed)}\na pending code may still be valid; ${USAGE}`); return; }
  }
  await c.audit(1, "refused-malformed");
  await c.say(USAGE);
}

async function doBrake(c: Ctx, text: string): Promise<void> {
  const body = JSON.stringify({ message: text, pause_launches: true, hold_merges: true });
  const r = await c.deps.spawn(py(c.deps.repoRoot, "soft-halt", "--source", "telegram", "--actor", c.actor), { stdin: body, timeoutMs: SOFT_HALT_BOUND_MS });
  await c.audit(r.code ?? 3, r.code === 0 ? "soft-halt-ok" : "soft-halt-failed");
  await c.say(`${failText(r)}\n${AT_MOST_ONCE}`);
}

async function issueCode(c: Ctx, doc: Record<string, unknown>): Promise<string | null> {
  const issued = await txn(c.root, c.deps, { op: "issue", ...c.base, ...doc });
  if (issued.json?.outcome === "issued" && typeof issued.json.code === "string") return issued.json.code;
  const replay = issued.json?.outcome === "replay";
  await c.audit(3, replay ? "replay" : "issue-failed");
  if (!replay) await c.say(txnFailure(issued));
  return null;
}

async function doKillIssue(c: Ctx, reason: string): Promise<void> {
  const snap = await c.deps.spawn(py(c.deps.repoRoot, "snapshot", "--json"), { timeoutMs: SNAPSHOT_BOUND_MS, maxOutBytes: SNAPSHOT_MAX_BYTES });
  const sj = lastJson(snap.stdout);
  if (snap.code !== 0 || snap.timedOut || typeof sj?.digest !== "string") { await c.audit(3, "snapshot-failed"); await c.say("cannot compute blast; not issued"); return; }
  const st = await c.deps.spawn(py(c.deps.repoRoot, "status", "--json"), { timeoutMs: SNAPSHOT_BOUND_MS });
  const code = await issueCode(c, { kind: "kill", digest: sj.digest, reason });
  if (code === null) return;
  await c.audit(0, "kill-issued");
  const ask = `\nsend /kill confirm ${code} within 60 s\n${AT_MOST_ONCE}`;
  await c.say(`${clip(blastText(sj, lastJson(st.stdout)), MAX_REPLY - ask.length)}${ask}`);
}

async function doResumeIssue(c: Ctx, receipt: string): Promise<void> {
  const code = await issueCode(c, { kind: "resume", receipt, reason: "" });
  if (code === null) return;
  await c.audit(0, "resume-issued");
  await c.say(`resume ${receipt}: send /resume confirm ${code} within 60 s\n${AT_MOST_ONCE}`);
}

const confirmRefusal = (conf: Txn): string => {
  const out = conf.json?.outcome;
  if (conf.rc !== 0 && conf.json === null) return txnFailure(conf);
  if (out === "invalid") return "refused: the code is wrong, expired or for another command; it is consumed, start again";
  if (typeof out === "string") return out === "no pending code" ? "refused: no pending code" : `refused: ${out}`;
  return txnFailure(conf);
};

async function doConfirm(c: Ctx, kind: "kill" | "resume", code: string): Promise<void> {
  const conf = await txn(c.root, c.deps, { op: "confirm", ...c.base, kind, code, malformed: false });
  if (conf.json?.ok !== true) { await c.audit(1, "confirm-refused"); await c.say(confirmRefusal(conf)); return; }
  if (kind === "kill") { await doHardKill(c, String(conf.json.digest)); return; }
  await doResume(c, String(conf.json.receipt), typeof conf.json.token_id === "string" ? conf.json.token_id : null);
}

async function doHardKill(c: Ctx, digest: string): Promise<void> {
  const argv = py(c.deps.repoRoot, "hard-kill", "--source", "telegram", "--actor", c.actor, "--expect-digest", digest);
  const r = await c.deps.spawn(argv, { stdin: JSON.stringify({ reason: "telegram /kill confirm" }), timeoutMs: ACTION_BOUND_MS });
  const done = r.code === 0 || r.code === 5;
  await c.audit(r.code ?? 3, r.timedOut ? "hard-kill-running" : done ? "hard-kill-done" : "hard-kill-failed");
  await c.say(failText(r));
}

async function doResume(c: Ctx, receipt: string, tokenId: string | null): Promise<void> {
  if (!tokenId) { await c.audit(3, "resume-no-token"); await c.say("could not complete; retry"); return; }
  let ran: SpawnResult | undefined;
  try {
    const r = ran = await c.deps.spawn(py(c.deps.repoRoot, "resume", "--receipt", receipt, "--telegram-token", tokenId), { timeoutMs: ACTION_BOUND_MS });
    await c.audit(r.code ?? 3, r.timedOut ? "resume-running" : r.code === 0 ? "resume-done" : "resume-refused");
    await c.say(failText(r));
  } finally {
    if (!ran?.timedOut) await txn(c.root, c.deps, { op: "retire", receipt, token_id: tokenId });
  }
}

const len = (v: unknown): number => (Array.isArray(v) ? v.length : 0);
function blastText(snap: any, status: any): string {
  const lines: string[] = [];
  lines.push(`KILL ALL blast: ${len(snap.confirmed)} confirmed process(es) in ${len(snap.roots)} root(s); spared ${len(snap.spared)}; protected ${len(snap.protected)}`);
  const chiefs: any[] = Array.isArray(snap.designation?.chiefs) ? snap.designation.chiefs : [];
  lines.push(chiefs.length ? `designated: ${chiefs.map((c) => `${c.key} thread ${c.threadId}`).join(", ")}` : "designated: none");
  lines.push(`signals: ${snap.signals?.enabled ? "on" : "off"}${snap.signals?.built ? "" : " (freeze-only build)"}`);
  const ch = snap.chiefs ?? {};
  lines.push(`chief verification: ${ch.code ?? "ok"}${ch.detail ? ` (${ch.detail})` : ""}`);
  lines.push(`completeness: ${snap.completeness}`);
  if (Array.isArray(status?.lines)) lines.push(...status.lines.map(String));
  else lines.push("Not gated: see status");
  return lines.join("\n");
}


const HALT_KEYS = ["actor", "escalated_from", "gen", "hold_merges", "id", "message", "pause_launches", "receipt", "source", "state", "tier", "ts", "v"];
const ID_RE = /^brk-([0-9]+)-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{4}$/;
const TS_RE = /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/;
const ACTOR_RE = /^(cli:[a-z0-9_.-]{1,64}|telegram:[0-9]{1,20})$/;

const isDirX = (p: string): boolean => { try { if (!statSync(p).isDirectory()) return false; accessSync(p, constants.X_OK); return true; } catch { return false; } };
const lst = (p: string) => { try { return lstatSync(p); } catch { return null; } };
const regularOwned = (p: string) => { const s = lst(p); return s !== null && s.isFile() && !s.isSymbolicLink() && s.uid === process.getuid?.(); };

function flatKeys(text: string): string[] | null {
  const keys: string[] = [];
  let depth = 0, expectKey = false, i = 0;
  while (i < text.length) {
    const c = text[i];
    if (c === '"') {
      let j = i + 1;
      while (j < text.length && text[j] !== '"') j += text[j] === "\\" ? 2 : 1;
      if (j >= text.length) return null;
      if (depth === 1 && expectKey) { try { keys.push(JSON.parse(text.slice(i, j + 1))); } catch { return null; } expectKey = false; }
      i = j + 1;
      continue;
    }
    if (c === "{" || c === "[") { depth++; if (depth > 1) return null; expectKey = c === "{"; }
    else if (c === "}" || c === "]") depth--;
    else if (c === "," && depth === 1) expectKey = true;
    i++;
  }
  return keys;
}

function validHalt(buf: Buffer): { tier: string; hold: boolean; pause: boolean; id: string } | null {
  if (buf.length >= 3 && buf[0] === 0xef && buf[1] === 0xbb && buf[2] === 0xbf) return null;
  let text: string;
  try { text = new TextDecoder("utf-8", { fatal: true }).decode(buf); } catch { return null; }
  const scrub = text.replace(/\\\\/g, ".").replace(/\\u[dD][89abAB][0-9a-fA-F]{2}\\u[dD][c-fC-F][0-9a-fA-F]{2}/g, ".");
  if (/\\u[dD][89a-fA-F][0-9a-fA-F]{2}/.test(scrub)) return null;
  if (!/"v"\s*:\s*1\s*[,}]/.test(text) || !/"gen"\s*:\s*[1-9][0-9]*\s*[,}]/.test(text)) return null;
  const keys = flatKeys(text);
  if (!keys || keys.length !== HALT_KEYS.length || new Set(keys).size !== keys.length || [...keys].sort().join() !== HALT_KEYS.join()) return null;
  let o: any;
  try { o = JSON.parse(text); } catch { return null; }
  if (o === null || typeof o !== "object" || Array.isArray(o)) return null;
  const idm = typeof o.id === "string" ? ID_RE.exec(o.id) : null;
  if (o.v !== 1 || !Number.isInteger(o.gen) || o.gen < 1 || !idm || Number(idm[1]) !== o.gen) return null;
  const soft = o.tier === "soft" && o.state === "active";
  const hard = o.tier === "hard_kill" && (o.state === "freezing" || o.state === "frozen" || o.state === "releasing");
  if (!soft && !hard) return null;
  if (typeof o.ts !== "string" || !TS_RE.test(o.ts) || typeof o.actor !== "string" || !ACTOR_RE.test(o.actor)) return null;
  if (!((o.source === "cli" && o.actor.startsWith("cli:")) || (o.source === "telegram" && o.actor.startsWith("telegram:")))) return null;
  if (typeof o.message !== "string" || Buffer.byteLength(o.message) > 1000 || typeof o.pause_launches !== "boolean" || typeof o.hold_merges !== "boolean") return null;
  if (soft && !(o.receipt === null && o.escalated_from === null)) return null;
  if (hard && o.receipt !== o.id) return null;
  if (o.escalated_from !== null) {
    const em = typeof o.escalated_from === "string" ? ID_RE.exec(o.escalated_from) : null;
    if (!em || Number(em[1]) >= o.gen) return null;
  }
  return { tier: o.tier, hold: o.hold_merges, pause: o.pause_launches, id: o.id };
}

function closeQuietly(fd: number): void {
  try { closeSync(fd); } catch { return; }
}

function readBounded(path: string, max: number): Buffer | null {
  let fd: number;
  try { fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW); } catch { return null; }
  try {
    const buf = Buffer.alloc(max + 1);
    const n = readSync(fd, buf, 0, max + 1, 0);
    return n > max ? null : buf.subarray(0, n);
  } catch { return null; } finally { closeQuietly(fd); }
}

function observe(cp: string): string {
  const halt = join(cp, "HALT.json");
  const mfPath = join(cp, "MERGE_FREEZE");
  const pa = lst(join(cp, "PAUSE")) !== null;
  const hs = lst(halt);
  if (hs === null) return lst(mfPath) !== null || pa ? "broken" : "none";
  if (!hs.isFile() || hs.isSymbolicLink() || hs.uid !== process.getuid?.() || hs.size > 8192) return "broken";
  let c1: Buffer;
  try { c1 = readFileSync(halt); } catch { return "broken"; }
  if (c1.length !== hs.size) return "broken";
  const v = validHalt(c1);
  if (!v) return "broken";
  const again = (): boolean => { try { return readFileSync(halt).equals(c1); } catch { return false; } };
  if (v.tier === "hard_kill") return again() ? "hard" : "retry";
  let pausePresent = 0;
  if (pa) {
    const pp = join(cp, "PAUSE");
    if (!regularOwned(pp)) return "broken";
    const pc = readBounded(pp, 4096);
    if (pc === null || pc.toString("latin1") !== v.id + "\n") return "broken";
    pausePresent = 1;
  }
  if (!again()) return "retry";
  if (lst(mfPath) !== null) return "broken";
  return `soft:${v.hold ? 1 : 0}:${v.pause ? 1 : 0}:${pausePresent}`;
}

export function brakeDerivedState(env: { HOME?: string } = process.env): string {
  const home = env.HOME;
  if (!home || !isDirX(home)) return "broken";
  let p = home;
  for (const comp of [".himmel", "state", "cp"]) {
    const next = join(p, comp);
    if (lst(next) !== null) { p = next; continue; }
    return isDirX(p) ? "none" : "broken";
  }
  if (!isDirX(p)) return "broken";
  for (let attempt = 0; attempt < 3; attempt++) {
    const out = observe(p);
    if (out !== "retry") return out;
  }
  return "broken";
}

export const brakeTelegramLocked = (env: { HOME?: string } = process.env): boolean => {
  const s = brakeDerivedState(env);
  return s === "hard" || s === "broken";
};
