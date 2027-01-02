// The UI login: one operator user whose password is kept as a scrypt hash in the OS keyring. The always-on service keeps its sessions in a file, as hashes.
import { spawnSync } from "node:child_process";
import { lstatSync, statSync, unlinkSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { createHash, randomBytes, scryptSync, timingSafeEqual } from "node:crypto";
import { readPrivateFile, writePrivateFile } from "./token-file";
import { testKeyringOff } from "../lib/resolve-secrets.mjs";

export const SESSION_COOKIE = "himmel_session";
const HOUR_MS = 60 * 60 * 1000;
export const SESSION_IDLE_MS = 12 * HOUR_MS;
export const SESSION_MAX_MS = 7 * 24 * HOUR_MS;
/** A restart may take a session for this much older than it is, never for younger. */
const SAVE_EVERY_MS = HOUR_MS / 6;
export const MAX_FAILS = 5;
export const FAIL_WINDOW_MS = 15 * 60 * 1000;
const KEYLEN = 64;
const HEX = /^[0-9a-f]+$/;
const LOGIN_ITEM = "HIMMEL_UI_LOGIN";
const SECRETS = resolve(import.meta.dir, "../lib/himmel-secrets");

export type Login = { user: string; salt: string; hash: string };
type Env = Record<string, string | undefined>;

export const LOGIN_EXISTS = "a login is already set";

function childEnv(env: Env, drop: string[] = []): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [k, v] of Object.entries(env)) if (v !== undefined && !drop.includes(k)) out[k] = v;
  if (testKeyringOff(env, true)) out.HIMMEL_SECRETS_KEYRING = "off";
  return out;
}

const CWD = "/";

function keychainHoldsItem(env: Env): boolean {
  const kc = resolve(CWD, `${env.HOME || "/nonexistent"}/Library/Keychains/login.keychain-db`);
  try { statSync(kc); } catch (e) {
    const code = (e as NodeJS.ErrnoException).code;
    if (code === "ENOENT" || code === "ENOTDIR") return false;
    throw new Error(`the keyring could not be searched, so the login cannot be read: ${code}`);
  }
  const r = spawnSync("security", ["find-generic-password", "-s", "himmel", "-a", LOGIN_ITEM, kc], { env: childEnv(env), cwd: CWD, stdio: "ignore", timeout: 3_000 });
  if ((r.error as NodeJS.ErrnoException | undefined)?.code === "ENOENT") return false;
  if (!r.error && r.status === 44) return false;
  if (r.error || r.status !== 0) throw new Error(`the keyring could not be searched, so the login cannot be read: ${r.error?.message ?? `exit ${r.status}`}`);
  return true;
}

function keyringHoldsItem(env: Env): boolean {
  if (env.HIMMEL_SECRETS_KEYRING === "off" || testKeyringOff(env, true)) return false;
  if (process.platform === "darwin") return keychainHoldsItem(env);
  const r = spawnSync("secret-tool", ["search", "--all", "service", "himmel", "key", LOGIN_ITEM, "scope", "user"], { env: childEnv(env), cwd: CWD, encoding: "utf8", timeout: 5_000 });
  if ((r.error as NodeJS.ErrnoException | undefined)?.code === "ENOENT") return false;
  const silentNoMatch = r.status === 1 && !r.stdout.trim() && !r.stderr.trim();
  if (r.error || (r.status !== 0 && !silentNoMatch)) throw new Error(`the keyring could not be searched, so the login cannot be read: ${r.error?.message ?? `exit ${r.status}`}`);
  return `${r.stdout}\n${r.stderr}`.split("\n").some((l) => l.trim() === `attribute.key = ${LOGIN_ITEM}`);
}

function vaultGet(env: Env): string | null {
  const r = spawnSync("bash", [SECRETS, "get", "--no-dotenv", LOGIN_ITEM], { env: childEnv(env, [LOGIN_ITEM, "CREDENTIALS_DIRECTORY"]), cwd: CWD, encoding: "utf8", timeout: 15_000 });
  if (r.error) throw new Error(`the keyring could not be read: ${r.error.message}`);
  if (r.status === 0) return r.stdout.slice(LOGIN_ITEM.length + 1).replace(/\n$/, "");
  if (r.status === 1 && /keyring (locked|did not answer)/.test(r.stderr)) throw new Error(`the keyring is locked or not answering, so the login cannot be read; unlock it and retry`);
  if (r.status === 1) {
    if (keyringHoldsItem(env)) throw new Error(`the keyring lookup failed although it holds a login, so the login cannot be read; retry`);
    return null;
  }
  throw new Error(`the keyring could not be read: ${r.stderr.trim() || `exit ${r.status}`}`);
}

function vaultPut(env: Env, line: string): void {
  const r = spawnSync("bash", [SECRETS, "put", "--stdin", LOGIN_ITEM], { env: childEnv(env), cwd: CWD, input: line, encoding: "utf8", timeout: 15_000 });
  if (r.error) throw new Error(`the keyring could not be written: ${r.error.message}`);
  if (r.status !== 0) throw new Error(`the keyring could not be written: ${r.stderr.trim().replace(/^himmel-secrets: /, "") || `exit ${r.status}`}`);
}

function legacyExists(path: string): boolean {
  try { lstatSync(path); return true; } catch { return false; }
}
function removeLegacy(path: string): void {
  try { unlinkSync(path); } catch (e) {
    if ((e as NodeJS.ErrnoException).code === "ENOENT") return;
    throw new Error(`the login was stored in the keyring, but the old login file ${path} could not be removed (${(e as Error).message}); remove it by hand`);
  }
}

export function writeLogin(path: string, user: string, password: string, o: { createOnly?: boolean; env?: Env } = {}): void {
  if (!user || /[\s\x00-\x1f]/.test(user)) throw new Error("the user name must be non-empty with no spaces or control characters");
  if (password.length < 8) throw new Error("the password must be at least 8 characters");
  const env = o.env ?? process.env;
  const salt = randomBytes(16).toString("hex");
  const hash = scryptSync(password, salt, KEYLEN).toString("hex");
  if (o.createOnly && (vaultGet(env) !== null || legacyExists(path))) throw new Error(LOGIN_EXISTS);
  const line = JSON.stringify({ user, salt, hash });
  const endSignIns = () => { if (!o.createOnly) for (const f of ["ui-token", "ui-login-changed"]) writePrivateFile(join(dirname(path), f), `${randomBytes(32).toString("hex")}\n`); };
  endSignIns();
  vaultPut(env, line);
  endSignIns();
  if (vaultGet(env) !== line) throw new Error("the keyring did not return the login after writing it");
  removeLegacy(path);
}

function parse(raw: string, what: string): Login {
  let o: any;
  try { o = JSON.parse(raw); } catch { o = null; }
  if (typeof o?.user !== "string" || !HEX.test(o?.salt ?? "") || !HEX.test(o?.hash ?? "") || o.hash.length !== KEYLEN * 2) throw new Error(`${what} is malformed; set the login again`);
  return { user: o.user, salt: o.salt, hash: o.hash };
}

const noticed = new Set<string>();

function migrate(path: string, line: string, env: Env, keyringErr: Error | null): void {
  let why = keyringErr?.message ?? "";
  let moved = false;
  if (!keyringErr) {
    try {
      vaultPut(env, line);
      if (vaultGet(env) !== line) throw new Error("the keyring did not return the login after writing it");
      unlinkSync(path);
      moved = true;
    } catch (e) { why = (e as Error).message; }
  }
  if (!moved && noticed.has(path)) return;
  noticed.add(path);
  console.error(`himmelctl: ui: ${path} is deprecated; the login lives in the OS keyring (${LOGIN_ITEM}) now. ` +
    (moved ? "It was moved there and the file removed." : `It was not moved yet (${why}); it is tried again on the next read.`));
}

export function readLogin(path: string, env: Env = process.env): Login | null {
  let line: string | null = null;
  let keyringErr: Error | null = null;
  try { line = vaultGet(env); } catch (e) { keyringErr = e as Error; }
  if (line !== null) return parse(line, `the keyring item ${LOGIN_ITEM}`);
  const raw = readPrivateFile(path, "login file", "set the login again");
  if (raw === null) {
    if (keyringErr) throw keyringErr;
    return null;
  }
  const l = parse(raw.trim(), `login file ${path}`);
  migrate(path, raw.trim(), env, keyringErr);
  return l;
}

function matches(l: Login, user: string, password: string): boolean {
  const got = scryptSync(password, l.salt, KEYLEN);
  const a = Buffer.from(user), b = Buffer.from(l.user);
  const userOk = a.length === b.length && timingSafeEqual(a, b);
  return timingSafeEqual(got, Buffer.from(l.hash, "hex")) && userOk;
}

export type LoginResult = { status: 200; session: string } | { status: 401 | 404 | 500; error: string } | { status: 429; retryAfterS: number; error: string };

const ANY_USER = Symbol("any user");
const sha = (s: string) => createHash("sha256").update(s).digest("hex");
/** Times in ms. login is a hash of the stored login, so that a new password ends the session. */
type Session = { start: number; used: number; login: string };
const alive = (s: Session, t: number) => s.start <= t && t < s.start + SESSION_MAX_MS && t < s.used + SESSION_IDLE_MS;

function loadSessions(file: string, t: number): Map<string, Session> {
  try {
    const raw = readPrivateFile(file, "session file", "delete it"), out = new Map<string, Session>();
    if (raw === null) return out;
    for (const [key, s] of Object.entries(JSON.parse(raw) as Record<string, Session>)) {
      if (![s.start, s.used].every(Number.isFinite) || ![key, s.login].every((h) => /^[0-9a-f]{64}$/.test(h))) throw new Error(`session file ${file} is malformed; delete it`);
      if (s.used <= t && alive(s, t)) out.set(key, { start: s.start, used: s.used, login: s.login });
    }
    return out;
  } catch (e) {
    console.error(`himmelctl: ui: everybody has to log in again: ${e instanceof SyntaxError ? `session file ${file} is malformed; delete it` : (e as Error).message}`);
    return new Map();
  }
}

/** sessions: the file that keeps them over a restart, each under a hash of its cookie. Without it they are held in memory only. */
export function createAuth(path: string, now: () => number, env: Env = process.env, file: string | null = null) {
  const sessions = file ? loadSessions(file, now()) : new Map<string, Session>();
  let saved = now();
  let kept = true;
  /** False when the old file is still there, so that a restart may bring back a session that ended. */
  const save = (): boolean => {
    if (!file) return true;
    try { writePrivateFile(file, JSON.stringify(Object.fromEntries(sessions))); saved = now(); return (kept = true); } catch (e) {
      console.error(`himmelctl: ui: the sessions could not be kept: ${(e as Error).message}`);
      try { unlinkSync(file); return (kept = true); } catch (gone) { return (kept = (gone as NodeJS.ErrnoException).code === "ENOENT"); }
    }
  };
  const end = (key: string) => (sessions.delete(key) || !kept ? save() : true);
  let fails: number[] = [];
  const verify = (user: unknown, password: unknown): Login | Exclude<LoginResult, { status: 200 }> => {
    const t = now();
    fails = fails.filter((f) => t - f < FAIL_WINDOW_MS);
    if (fails.length >= MAX_FAILS) return { status: 429, retryAfterS: Math.ceil((fails[0] + FAIL_WINDOW_MS - t) / 1000), error: "too many failed logins; wait and retry" };
    let l: Login | null;
    try { l = readLogin(path, env); } catch (e) { return { status: 500, error: (e as Error).message }; }
    if (!l) return { status: 404, error: `no login is set; run \`bun ${join(import.meta.dir, "server.ts")} --set-login <user>\` from your own terminal` };
    const name = user === ANY_USER ? l.user : user;
    if (typeof name !== "string" || typeof password !== "string" || !matches(l, name, password)) {
      fails.push(t);
      return { status: 401, error: user === ANY_USER ? "wrong password" : "wrong user or password" };
    }
    fails = [];
    return l;
  };
  return {
    confirm(password: unknown): Exclude<LoginResult, { status: 200 }> | null {
      const l = verify(ANY_USER, password);
      return "status" in l ? l : null;
    },
    login(user: unknown, password: unknown): LoginResult {
      const l = verify(user, password), t = now();
      if ("status" in l) return l;
      for (const [k, s] of sessions) if (!alive(s, t)) sessions.delete(k);
      const id = randomBytes(32).toString("hex");
      sessions.set(sha(id), { start: t, used: t, login: sha(l.hash) });
      save();
      return { status: 200, session: id };
    },
    session(cookie: string | null): string | null {
      if (!kept) save();
      const id = sessionId(cookie);
      if (!id) return null;
      const key = sha(id), s = sessions.get(key), t = now();
      if (s === undefined) return null;
      let l: Login | null;
      try { l = readLogin(path, env); } catch { return null; }
      if (!alive(s, t) || !l || sha(l.hash) !== s.login) { end(key); return null; }
      s.used = t;
      if (t - saved >= SAVE_EVERY_MS) save();
      return id;
    },
    logout(cookie: string | null): boolean {
      const id = sessionId(cookie);
      return !id || end(sha(id));
    },
  };
}

function sessionId(cookie: string | null): string | null {
  for (const part of (cookie ?? "").split(";")) {
    const [k, v] = part.trim().split("=");
    if (k === SESSION_COOKIE && v && /^[0-9a-f]{64}$/.test(v)) return v;
  }
  return null;
}

export const sessionCookie = (id: string) => `${SESSION_COOKIE}=${id}; HttpOnly; SameSite=Strict; Path=/; Max-Age=${SESSION_MAX_MS / 1000}`;
export const clearedCookie = () => `${SESSION_COOKIE}=; HttpOnly; SameSite=Strict; Path=/; Max-Age=0`;
