// The UI login: POST /api/login checks the operator's password against the scrypt hash in the OS keyring (key HIMMEL_UI_LOGIN,
// through scripts/lib/himmel-secrets; a stub secret-tool here, never the real keyring) and answers with an HttpOnly,
// SameSite=Strict session cookie; /api/* takes that cookie or the launch token. A pre-keyring ~/.himmel/state/ui-login is a
// one-shot fallback that moves into the keyring. The password is made at run time and must never reach a response, the audit
// line, the keyring item or a file.
import { test, expect, afterEach } from "bun:test";
import { randomBytes, randomUUID, scryptSync } from "node:crypto";
import { spawnSync } from "node:child_process";
import { appendFileSync, chmodSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { startServer } from "../server";
import { STALE_LINK } from "../public/nav.js";
import { SESSION_IDLE_MS, SESSION_MAX_MS, readLogin, writeLogin } from "../login";
import { KEYRING_TOOL, stubHostKeyring as stubKeyring } from "./keyring-stub";

const STUB = join(import.meta.dir, "stub-himmelctl.js");
const TOKEN = "t".repeat(64);
const USER = "operator";
const KEY = "HIMMEL_UI_LOGIN";
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

const secret = () => "pw-" + randomBytes(12).toString("hex");

function loginLine(user: string, password: string): string {
  const salt = randomBytes(16).toString("hex");
  return JSON.stringify({ user, salt, hash: scryptSync(password, salt, 64).toString("hex") });
}
function writeLegacy(path: string, line: string): void {
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, line + "\n", { mode: 0o600 });
  chmodSync(path, 0o600);
}

function boot(o: { password?: string | null; noIdle?: boolean; readOnly?: boolean; legacy?: boolean; service?: boolean; locked?: boolean; envLogin?: string; extra?: Record<string, string> } = {}) {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-"));
  const home = join(dir, "home"), root = join(dir, "root"), project = join(dir, "project");
  for (const d of [home, root, project]) mkdirSync(d);
  const password = o.password === undefined ? secret() : o.password;
  const loginFile = join(home, ".himmel", "state", "ui-login");
  const k = stubKeyring(dir);
  if (password !== null) { if (o.legacy) writeLegacy(loginFile, loginLine(USER, password)); else k.put(KEY, loginLine(USER, password)); }
  let t = 1_000_000;
  const env: Record<string, string | undefined> = { ...k.env, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000", HOME: home };
  if (o.locked) env.KSTUB_LOCKED = "true";
  if (o.envLogin !== undefined) env[KEY] = o.envLogin;
  Object.assign(env, o.extra);
  const tokenFile = join(home, ".himmel", "state", "ui-token"), onFile = randomBytes(32).toString("hex");
  if (o.service) writeLegacy(tokenFile, onFile);
  const start = (x: { readOnly?: boolean } = {}) => startServer({ port: 0, token: TOKEN, tokenFromFile: o.service, root, projectRoot: project, noIdle: o.noIdle, readOnly: o.readOnly, onIdle: () => {}, now: () => t, env, fleetScript: "/bin/true", ...x });
  const s = start(), sessionsFile = join(home, ".himmel", "state", "ui-sessions");
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  /** What a server that starts now says to the cookie. */
  const afterRestart = async (cookie: string, x: { readOnly?: boolean } = {}, headers: Record<string, string> = {}) => {
    const next = start(x);
    try { return (await fetch(`http://127.0.0.1:${next.port}/api/feed`, { headers: { cookie, ...headers } })).status; } finally { next.stop(); }
  };
  const base = `http://127.0.0.1:${s.port}`;
  const post = (path: string, body: unknown, headers: Record<string, string> = {}) => fetch(base + path, {
    method: "POST", headers: { "content-type": "application/json", origin: base, ...headers }, body: JSON.stringify(body),
  });
  const login = (user: string, pw: string) => post("/api/login", { user, password: pw });
  const logout = (cookie: string) => post("/api/logout", {}, { cookie });
  const feed = (headers: Record<string, string> = {}) => fetch(base + "/api/feed", { headers });
  const audit = () => { const f = join(home, ".himmel", "state", "config-ui", "actions.jsonl"); return existsSync(f) ? readFileSync(f, "utf8") : ""; };
  return { s, tokenFile, startValue: o.service ? onFile : TOKEN, afterRestart, sessionsFile, base, home, project, loginFile, k, env, password: password ?? "", post, login, logout, feed, audit, advance: (ms: number) => { t += ms; } };
}

const tabValue = expect.stringMatching(/^[0-9a-f]{64}$/);
const cookieOf = (r: Response) => (r.headers.get("set-cookie") ?? "").split(";")[0];

test("without a session or the token /api/ is 401, and a made-up cookie does not count", async () => {
  const b = boot();
  expect((await b.feed()).status).toBe(401);
  expect((await b.feed({ cookie: "himmel_session=" + "a".repeat(64) })).status).toBe(401);
});

test("the right password answers with an HttpOnly, SameSite=Strict cookie of at most seven days that opens /api/", async () => {
  const b = boot();
  const r = await b.login(USER, b.password);
  expect(r.status).toBe(200);
  const set = r.headers.get("set-cookie") ?? "";
  expect(set).toMatch(/^himmel_session=[0-9a-f]{64};/);
  expect(set).toContain("HttpOnly");
  expect(set).toContain("SameSite=Strict");
  expect(set).toContain("Path=/");
  const age = Number(/Max-Age=(\d+)/.exec(set)?.[1]);
  expect(age).toBeGreaterThan(0);
  expect(age).toBeLessThanOrEqual(7 * 24 * 3600);
  expect(await r.text()).not.toContain(b.password);
  expect((await b.feed({ cookie: cookieOf(r) })).status).toBe(200);
});

test("GET /api/fleet-token answers a valid same-origin session only, never the launch token alone, a made-up cookie or a foreign origin", async () => {
  const b = boot();
  const ask = (headers: Record<string, string>) => fetch(b.base + "/api/fleet-token", { headers });
  for (const refused of [{}, { "x-himmel-token": TOKEN }, { cookie: "himmel_session=" + "a".repeat(64) }]) expect((await ask(refused)).status).toBe(401);
  const c = cookieOf(await b.login(USER, b.password));
  const r = await ask({ cookie: c });
  expect(r.status).toBe(200);
  expect(await r.json()).toEqual({ token: tabValue });
  expect(r.headers.get("cache-control")).toBe("no-store");
  expect((await ask({ cookie: c, origin: "http://evil.example" })).status).toBe(403);
  expect((await fetch(b.base + "/api/fleet-token", { method: "POST", headers: { cookie: c, "content-type": "application/json", origin: b.base }, body: "{}" })).status).toBe(405);
  expect((await b.logout(c)).status).toBe(200);
  expect((await ask({ cookie: c })).status).toBe(401);
});

test("a new password ends every earlier sign-in, in an open tab too, also over a restart", async () => {
  const b = boot({ noIdle: true }), c = cookieOf(await b.login(USER, b.password));
  const { token } = await (await fetch(b.base + "/api/fleet-token", { headers: { cookie: c } })).json();
  const tab = { cookie: c, "x-himmel-token": token };
  expect((await b.feed(tab)).status).toBe(200);
  writeLogin(b.loginFile, USER, secret(), { env: b.env });
  for (const headers of [tab, { cookie: c }, { "x-himmel-token": token }]) expect([Object.keys(headers), (await b.feed(headers)).status]).toEqual([Object.keys(headers), 401]);
  expect(await b.afterRestart(c, {}, tab)).toBe(401);
});

test("after a new password, nothing from before it is accepted", async () => {
  for (const service of [false, true]) {
    const b = boot({ noIdle: true, service }), before = { "x-himmel-token": b.startValue };
    const c = cookieOf(await b.login(USER, b.password));
    expect([service, (await b.feed(before)).status]).toEqual([service, 200]);
    writeLogin(b.loginFile, USER, secret(), { env: b.env });
    expect([service, (await b.feed(before)).status, (await b.feed({ cookie: c })).status]).toEqual([service, 401, 401]);
    if (service) expect(await b.afterRestart(c, {}, before)).toBe(401);
  }
});

test("the sign-in with the new password works at once, and so does what the service hands out now", async () => {
  for (const service of [false, true]) {
    const b = boot({ noIdle: true, service }), next = secret();
    writeLogin(b.loginFile, USER, next, { env: b.env });
    const r = await b.login(USER, next);
    expect([service, r.status, (await b.feed({ cookie: cookieOf(r) })).status]).toEqual([service, 200, 200]);
    if (service) expect((await b.feed({ "x-himmel-token": readFileSync(b.tokenFile, "utf8").trim() })).status).toBe(200);
  }
});

test("the first login set from the setup page keeps that window open", async () => {
  const b = boot({ password: null });
  writeLogin(b.loginFile, USER, secret(), { createOnly: true, env: b.env });
  expect((await b.feed({ "x-himmel-token": b.startValue })).status).toBe(200);
});

/** Opens the live view of a made-up run, does `between`, and gives what arrives from then on until a later line or the end. */
async function liveView(b: ReturnType<typeof boot>, headers: Record<string, string>, between: () => unknown) {
  const run = randomUUID(), file = join(b.home, ".claude", "projects", "-made-up", `${run}.jsonl`);
  const say = (content: string) => appendFileSync(file, JSON.stringify({ type: "user", promptId: content, uuid: content, sessionId: run, timestamp: new Date().toISOString(), message: { role: "user", content } }) + "\n");
  mkdirSync(dirname(file), { recursive: true });
  say("first-line");
  const r = await fetch(`${b.base}/api/agui/${run}`, { headers });
  expect(r.status).toBe(200);
  const reader = r.body!.getReader(), dec = new TextDecoder();
  const until = async (word: string) => {
    for (let text = ""; ;) {
      const { done, value } = await reader.read();
      if (done) return { ended: true, arrived: text.includes(word) };
      text += dec.decode(value, { stream: true });
      if (text.includes(word)) return { ended: false, arrived: true };
    }
  };
  expect(await until("first-line")).toEqual({ ended: false, arrived: true });
  await between();
  say("later-line");
  const got = await until("later-line");
  await reader.cancel();
  return got;
}

test("14318: a new password ends a live view that is open, and without one it goes on", async () => {
  const b = boot({ noIdle: true });
  for (const headers of [{ cookie: cookieOf(await b.login(USER, b.password)) }, { "x-himmel-token": b.startValue }]) expect(await liveView(b, headers, () => {})).toEqual({ ended: false, arrived: true });
  const cookie = cookieOf(await b.login(USER, b.password));
  expect(await liveView(b, { cookie }, () => writeLogin(b.loginFile, USER, secret(), { env: b.env }))).toEqual({ ended: true, arrived: false });
});

test("14318: a live view opened with the old sign-in while the new password is being saved ends too", async () => {
  const b = boot({ noIdle: true }), cookie = cookieOf(await b.login(USER, b.password)), hold = `${b.k.store}.hold`;
  writeFileSync(hold, "");
  const code = `import { writeLogin } from ${JSON.stringify(join(import.meta.dir, "../login"))}; writeLogin(process.env.LOGIN_FILE, ${JSON.stringify(USER)}, process.env.NEW_PASSWORD);`;
  const child = Bun.spawn([process.execPath, "-e", code], { env: { ...b.env, LOGIN_FILE: b.loginFile, NEW_PASSWORD: secret() } });
  try {
    await until(() => existsSync(`${b.k.store}.held`) || child.exitCode !== null, 20_000);
    expect(existsSync(`${b.k.store}.held`)).toBe(true);
    expect(await liveView(b, { cookie }, async () => { rmSync(hold); expect(await child.exited).toBe(0); })).toEqual({ ended: true, arrived: false });
  } finally { rmSync(hold, { force: true }); child.kill(); }
});

test("14318: setting the very first login keeps an open live view", async () => {
  const b = boot({ password: null, noIdle: true });
  expect(await liveView(b, { "x-himmel-token": b.startValue }, () => writeLogin(b.loginFile, USER, secret(), { createOnly: true, env: b.env }))).toEqual({ ended: false, arrived: true });
});

test("a token file that goes away or appears ends no window, and brings none back after a new password", async () => {
  const b = boot({ noIdle: true }), before = { "x-himmel-token": b.startValue };
  writeLegacy(b.tokenFile, randomBytes(32).toString("hex"));
  expect((await b.feed(before)).status).toBe(200);
  rmSync(b.tokenFile);
  expect((await b.feed(before)).status).toBe(200);
  writeLogin(b.loginFile, USER, secret(), { env: b.env });
  rmSync(b.tokenFile);
  expect((await b.feed(before)).status).toBe(401);
});

test("Fleet works for a signed-in tab, also over a restart, and again after the next sign-in", async () => {
  const b = boot({ noIdle: true }), c = cookieOf(await b.login(USER, b.password));
  const { token } = await (await fetch(b.base + "/api/fleet-token", { headers: { cookie: c } })).json();
  const fleet = async (cookie: string) => (await fetch(b.base + "/api/agui/fleet", { headers: { cookie, "x-himmel-token": token } })).status;
  expect(await fleet(c)).toBe(200);
  expect(await b.afterRestart(c, {}, { "x-himmel-token": token })).toBe(200);
  await b.logout(c);
  expect(await fleet(c)).toBe(401);
  expect(await fleet(cookieOf(await b.login(USER, b.password)))).toBe(200);
});

test("the launch token still opens /api/ next to the login", async () => {
  const b = boot();
  expect((await b.feed({ "x-himmel-token": TOKEN })).status).toBe(200);
});

test("a wrong password or user is 401 and sets no cookie", async () => {
  const b = boot();
  for (const [u, p] of [[USER, secret()], ["someone", b.password], ["", ""]]) {
    const r = await b.login(u, p);
    expect(r.status).toBe(401);
    expect(r.headers.get("set-cookie")).toBeNull();
  }
});

test("after five failures the login is rate-limited with Retry-After, even for the right password, until the window passes", async () => {
  const b = boot();
  for (let i = 0; i < 5; i++) expect((await b.login(USER, secret())).status).toBe(401);
  const r = await b.login(USER, b.password);
  expect(r.status).toBe(429);
  expect(Number(r.headers.get("retry-after"))).toBeGreaterThan(0);
  expect(r.headers.get("set-cookie")).toBeNull();
  b.advance(15 * 60 * 1000 + 1);
  expect((await b.login(USER, b.password)).status).toBe(200);
});

test("logout ends the session and clears the cookie", async () => {
  const b = boot();
  const c = cookieOf(await b.login(USER, b.password));
  const out = await b.post("/api/logout", {}, { cookie: c });
  expect(out.status).toBe(200);
  expect(out.headers.get("set-cookie") ?? "").toContain("Max-Age=0");
  expect((await b.feed({ cookie: c })).status).toBe(401);
});

test("a logout that is not JSON is 415 and leaves the session alive", async () => {
  const b = boot();
  const c = cookieOf(await b.login(USER, b.password));
  const out = await b.post("/api/logout", {}, { cookie: c, "content-type": "text/plain" });
  expect(out.status).toBe(415);
  expect(out.headers.get("set-cookie")).toBeNull();
  expect((await b.feed({ cookie: c })).status).toBe(200);
});

test("a session ends after 12 hours without use, and use extends it", async () => {
  expect([SESSION_IDLE_MS, SESSION_MAX_MS]).toEqual([12 * 3_600_000, 168 * 3_600_000]);
  const b = boot();
  const c = cookieOf(await b.login(USER, b.password));
  for (let i = 0; i < 3; i++) {
    b.advance(SESSION_IDLE_MS - 1);
    expect((await b.feed({ cookie: c })).status).toBe(200);
  }
  b.advance(SESSION_IDLE_MS);
  expect((await b.feed({ cookie: c })).status).toBe(401);
  b.advance(-SESSION_IDLE_MS);
  expect((await b.feed({ cookie: c })).status).toBe(401);
});

test("a session ends seven days after the login, however much it is used", async () => {
  const b = boot();
  const c = cookieOf(await b.login(USER, b.password)), step = SESSION_MAX_MS / 28;
  for (let i = 1; i < 28; i++) {
    b.advance(step);
    expect((await b.feed({ cookie: c })).status).toBe(200);
  }
  b.advance(step);
  expect((await b.feed({ cookie: c })).status).toBe(401);
});

test("the always-on service still knows a session after a restart, for as long as it would have lasted", async () => {
  const b = boot({ noIdle: true });
  const c = cookieOf(await b.login(USER, b.password));
  expect(await b.afterRestart(c)).toBe(200);
  b.advance(SESSION_IDLE_MS - 1);
  expect((await b.feed({ cookie: c })).status).toBe(200);
  b.advance(SESSION_IDLE_MS - 1);
  expect(await b.afterRestart(c)).toBe(200);
  b.advance(1 + SESSION_IDLE_MS);
  expect(await b.afterRestart(c)).toBe(401);
  expect(await b.afterRestart("himmel_session=" + "a".repeat(64))).toBe(401);
});

test("the session file is private and holds nothing that logs somebody in", async () => {
  const b = boot({ noIdle: true });
  const c = cookieOf(await b.login(USER, b.password)), raw = readFileSync(b.sessionsFile, "utf8");
  expect(statSync(b.sessionsFile).mode & 0o777).toBe(0o600);
  const [key] = Object.keys(JSON.parse(raw)), login = JSON.parse(b.k.get(KEY)!);
  for (const value of [c.split("=")[1], b.password, login.hash, login.salt, TOKEN]) expect(raw).not.toContain(value);
  expect(await b.afterRestart(`himmel_session=${key}`)).toBe(401);
});

test("a log out and a new password hold after a restart too", async () => {
  const out = boot({ noIdle: true }), c = cookieOf(await out.login(USER, out.password));
  await out.logout(c);
  expect(await out.afterRestart(c)).toBe(401);
  const b = boot({ noIdle: true }), old = cookieOf(await b.login(USER, b.password));
  writeLogin(b.loginFile, USER, secret(), { env: b.env });
  expect(await b.afterRestart(old)).toBe(401);
});

test("a log out holds after a restart even when the session file cannot be replaced", async () => {
  const b = boot({ noIdle: true }), c = cookieOf(await b.login(USER, b.password));
  mkdirSync(`${b.sessionsFile}.${process.pid}.tmp`);
  await b.logout(c);
  expect(existsSync(b.sessionsFile)).toBe(false);
  expect(await b.afterRestart(c)).toBe(401);
});

test.skipIf(process.getuid?.() === 0)("a log out that the file cannot record says so, and the next request of anybody records it", async () => {
  const b = boot({ noIdle: true }), c = cookieOf(await b.login(USER, b.password)), dir = join(b.sessionsFile, "..");
  chmodSync(dir, 0o500);
  try {
    const out = await b.logout(c);
    expect([out.status, (await out.json()).error]).toEqual([500, expect.stringContaining("a restart may accept the old session")]);
    expect(out.headers.get("set-cookie") ?? "").toContain("Max-Age=0");
    expect((await b.feed({ cookie: c })).status).toBe(401);
    expect(await b.afterRestart(c)).toBe(200);
    expect((await b.logout(c)).status).toBe(500);
  } finally { chmodSync(dir, 0o700); }
  expect((await b.feed()).status).toBe(401);
  expect(await b.afterRestart(c)).toBe(401);
});

test("a session file that others can read, a link, a damaged one or one from the future logs nobody in, and a new login works", async () => {
  const b = boot({ noIdle: true }), c = cookieOf(await b.login(USER, b.password)), good = readFileSync(b.sessionsFile, "utf8"), elsewhere = join(b.home, "elsewhere");
  const [[key, entry]] = Object.entries(JSON.parse(good)) as [string, { start: number; used: number; login: string }][];
  const put = (text: string) => { rmSync(b.sessionsFile, { force: true }); writeFileSync(b.sessionsFile, text, { mode: 0o600 }); };
  for (const text of [good, JSON.stringify({ ["0".repeat(64)]: { ...entry, used: entry.used + 1e9 }, [key]: entry })]) {
    put(text);
    expect(await b.afterRestart(c)).toBe(200);
  }
  for (const text of ["", "{", "null", "[1]", JSON.stringify({ [key]: { ...entry, used: "now" } }), JSON.stringify({ [key]: { ...entry, used: entry.used + 1e9 } }), JSON.stringify({ [key]: { ...entry, start: entry.start + 1 } })]) {
    put(text);
    expect([text, await b.afterRestart(c)]).toEqual([text, 401]);
  }
  put(good);
  chmodSync(b.sessionsFile, 0o640);
  expect(await b.afterRestart(c)).toBe(401);
  writeFileSync(elsewhere, good, { mode: 0o600 });
  rmSync(b.sessionsFile);
  symlinkSync(elsewhere, b.sessionsFile);
  expect(await b.afterRestart(c)).toBe(401);
  expect(await b.afterRestart(cookieOf(await b.login(USER, b.password)))).toBe(200);
  expect(lstatSync(b.sessionsFile).isFile()).toBe(true);
  expect(readFileSync(elsewhere, "utf8")).toBe(good);
});

test("a locked keyring lets no session in, and the session works again once it is open", async () => {
  const b = boot({ noIdle: true }), c = cookieOf(await b.login(USER, b.password));
  b.env.KSTUB_LOCKED = "true";
  expect((await b.feed({ cookie: c })).status).toBe(401);
  expect(await b.afterRestart(c)).toBe(401);
  delete b.env.KSTUB_LOCKED;
  expect((await b.feed({ cookie: c })).status).toBe(200);
});

test("only the always-on service keeps sessions: another server writes no file, and a read-only one lets nobody in by it", async () => {
  const b = boot();
  await b.login(USER, b.password);
  expect(existsSync(b.sessionsFile)).toBe(false);
  const service = boot({ noIdle: true }), c = cookieOf(await service.login(USER, service.password));
  expect(await service.afterRestart(c, { readOnly: true })).toBe(401);
});

test("setting the login again ends the sessions opened under the old one", async () => {
  const b = boot();
  const c = cookieOf(await b.login(USER, b.password));
  writeLogin(b.loginFile, USER, secret(), { env: b.env });
  expect((await b.feed({ cookie: c })).status).toBe(401);
});

test("a login from a foreign origin is refused before the password is checked", async () => {
  const b = boot();
  expect((await b.post("/api/login", { user: USER, password: b.password }, { origin: "http://evil.test" })).status).toBe(403);
});

test("with no login set the login answers 404 and says how to set one", async () => {
  const b = boot({ password: null });
  const r = await b.login(USER, "anything");
  expect(r.status).toBe(404);
  expect(await r.text()).toContain(`bun ${join(import.meta.dir, "..", "server.ts")} --set-login`);
});

test("in service mode a logged-in session may save a secret, the launch token alone may not", async () => {
  const b = boot({ noIdle: true });
  const value = "e2e-canary-" + randomBytes(12).toString("hex");
  const body = { name: "JIRA_API_TOKEN", value, op: "set" };
  const byToken = await b.post("/api/setup/secret", body, { "x-himmel-token": TOKEN });
  expect(byToken.status).toBe(403);
  const c = cookieOf(await b.login(USER, b.password));
  const bySession = await b.post("/api/setup/secret", body, { cookie: c });
  expect(bySession.status).toBe(200);
  expect(await bySession.text()).not.toContain(value);
  expect(b.audit()).not.toContain(value);
  expect(b.audit()).not.toContain(b.password);
});

test("/api/mode says in a header whether the caller holds a session, and only to a caller the server already lets in", async () => {
  const b = boot({ noIdle: true });
  const mode = (headers: Record<string, string>) => fetch(b.base + "/api/mode", { headers });
  const byToken = await mode({ "x-himmel-token": TOKEN });
  expect(byToken.status).toBe(200);
  expect(byToken.headers.get("x-himmel-session")).toBe("0");
  expect(await byToken.json()).toEqual({ readOnly: false });
  const c = cookieOf(await b.login(USER, b.password));
  expect((await mode({ "x-himmel-token": TOKEN, cookie: c })).headers.get("x-himmel-session")).toBe("1");
  expect((await mode({ cookie: c })).headers.get("x-himmel-session")).toBe("1");
  for (const refused of [{}, { cookie: "himmel_session=" + "a".repeat(64) }, { "x-himmel-token": "wrong" }]) {
    const r = await mode(refused);
    expect(r.status).toBe(401);
    expect(r.headers.get("x-himmel-session")).toBeNull();
  }
});

test("13824: /api/mode reads no secret, however old the last read is", async () => {
  const b = boot({ noIdle: true, extra: { HIMMEL_SECRETS_KEYRING: "" } });
  const ask = (path: string) => fetch(b.base + path, { headers: { "x-himmel-token": TOKEN } });
  expect((await ask("/api/projects")).status).toBe(200);
  const tool = join(b.home, "..", "kbin", KEYRING_TOOL), seen = `${b.k.store}.calls`;
  writeFileSync(tool, readFileSync(tool, "utf8").replace("\n", '\necho x >> "$KSTUB_STORE.calls"\n'));
  b.advance(60_000);
  expect((await ask("/api/mode")).status).toBe(200);
  expect(existsSync(seen)).toBe(false);
  await ask("/api/projects");
  expect(existsSync(seen)).toBe(true);
});

test("the login hash is stored in the keyring, never the password, and no login file is written", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-vault-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const k = stubKeyring(dir), f = join(dir, "state", "ui-login"), pw = secret();
  writeLogin(f, USER, pw, { env: { ...k.env, HIMMEL_CONFIG_DIR: join(dir, "conf") } });
  const item = k.get(KEY);
  expect(item).not.toBeNull();
  expect(item).not.toContain(pw);
  expect(JSON.parse(item!)).toMatchObject({ user: USER, salt: expect.stringMatching(/^[0-9a-f]+$/), hash: expect.stringMatching(/^[0-9a-f]{128}$/) });
  expect(existsSync(f)).toBe(false);
  expect(readLogin(f, k.env)?.user).toBe(USER);
});

test("with the hash only in the keyring, no session is 401, a wrong password is 401 and then rate-limited, the right one logs in", async () => {
  const b = boot();
  expect(existsSync(b.loginFile)).toBe(false);
  expect((await b.feed()).status).toBe(401);
  for (let i = 0; i < 5; i++) expect((await b.login(USER, secret())).status).toBe(401);
  expect((await b.login(USER, b.password)).status).toBe(429);
  b.advance(15 * 60 * 1000 + 1);
  const r = await b.login(USER, b.password);
  expect(r.status).toBe(200);
  expect((await b.feed({ cookie: cookieOf(r) })).status).toBe(200);
});

test("a pre-keyring login file is read once with a deprecation notice, moved into the keyring and removed", async () => {
  const seen: string[] = [];
  const orig = console.error;
  console.error = (...a: unknown[]) => { seen.push(a.join(" ")); };
  cleanups.push(() => { console.error = orig; });
  const b = boot({ legacy: true });
  const line = readFileSync(b.loginFile, "utf8").trim();
  expect(b.k.get(KEY)).toBeNull();
  const r = await b.login(USER, b.password);
  expect(r.status).toBe(200);
  expect(b.k.get(KEY)).toBe(line);
  expect(existsSync(b.loginFile)).toBe(false);
  const notice = seen.filter((m) => /deprecated/i.test(m));
  expect(notice.length).toBe(1);
  expect(notice[0]).toContain(b.loginFile);
  expect(notice[0]).not.toContain(JSON.parse(line).hash);
  expect((await b.login(USER, b.password)).status).toBe(200);
  expect(seen.filter((m) => /deprecated/i.test(m)).length).toBe(1);
});

test("a pre-keyring login file still logs in when the keyring is locked, and stays where it is", async () => {
  const b = boot({ legacy: true, locked: true });
  expect((await b.login(USER, b.password)).status).toBe(200);
  expect(existsSync(b.loginFile)).toBe(true);
  expect(b.k.get(KEY)).toBeNull();
});

test("a locked keyring with no login file is a 500 that says so, never a 404 that invites setting a login", async () => {
  const b = boot({ password: null, locked: true });
  const r = await b.login(USER, "anything");
  expect(r.status).toBe(500);
  expect(await r.text()).toMatch(/keyring/i);
});

test("the process env never overrides the keyring item, and never stands in for a missing one", async () => {
  const b = boot({ envLogin: loginLine(USER, "env-" + secret()) });
  expect((await b.login(USER, b.password)).status).toBe(200);
  const none = boot({ password: null, envLogin: loginLine(USER, "env-" + secret()) });
  expect((await none.login(USER, "anything")).status).toBe(404);
});

test("a pre-keyring login file that is a symlink or readable by others is refused", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-file-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const k = stubKeyring(dir);
  const real = join(dir, "real"), link = join(dir, "link");
  writeLegacy(real, loginLine(USER, secret()));
  symlinkSync(real, link);
  expect(() => readLogin(link, k.env)).toThrow(/symlink/);
  chmodSync(real, 0o644);
  expect(() => readLogin(real, k.env)).toThrow(/mode 600/);
});

test("a keyring lookup that errors while the login exists is a 500, never a 404 that invites setting a login", async () => {
  const b = boot({ password: null, extra: { KSTUB_LOOKUP_FAIL: "1" } });
  b.k.put(KEY, loginLine(USER, "stored-" + secret()));
  const r = await b.login(USER, "anything");
  expect(r.status).toBe(500);
  expect(await r.text()).toMatch(/keyring/i);
});

test("a keyring that cannot even be searched is an error, not an empty answer", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-search-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const k = stubKeyring(dir);
  expect(() => readLogin(join(dir, "ui-login"), { ...k.env, KSTUB_LOOKUP_FAIL: "1", KSTUB_SEARCH_FAIL: "1" })).toThrow(/keyring/i);
});

test("a lookup error with no item stored is still just no login: a clean search is the proof of empty", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-empty-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const k = stubKeyring(dir);
  expect(readLogin(join(dir, "ui-login"), { ...k.env, KSTUB_LOOKUP_FAIL: "1" })).toBeNull();
});

test("create-only refuses, and leaves the item, when the keyring lookup errors", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-create-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const k = stubKeyring(dir), line = loginLine(USER, secret());
  k.put(KEY, line);
  expect(() => writeLogin(join(dir, "ui-login"), USER, secret(), { createOnly: true, env: { ...k.env, KSTUB_LOOKUP_FAIL: "1" } })).toThrow();
  expect(k.get(KEY)).toBe(line);
});

test("a pre-keyring file stays when the keyring does not hold the login after the move", async () => {
  const b = boot({ legacy: true, extra: { KSTUB_STORE_NOOP: "1" } });
  const line = readFileSync(b.loginFile, "utf8").trim();
  expect((await b.login(USER, b.password)).status).toBe(200);
  expect(b.k.get(KEY)).toBeNull();
  expect(readFileSync(b.loginFile, "utf8").trim()).toBe(line);
});

test("setting the login keeps a pre-keyring file when the keyring does not hold the new login afterwards", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-set-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const k = stubKeyring(dir), f = join(dir, "ui-login"), line = loginLine(USER, secret());
  writeLegacy(f, line);
  expect(() => writeLogin(f, USER, secret(), { env: { ...k.env, KSTUB_STORE_NOOP: "1", HIMMEL_CONFIG_DIR: join(dir, "conf") } })).toThrow(/did not return/);
  expect(readFileSync(f, "utf8").trim()).toBe(line);
});

test("setting the login says so when the old login file cannot be removed, since it would serve the old password again", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-stuck-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const k = stubKeyring(dir), f = join(dir, "ui-login");
  mkdirSync(f);
  expect(() => writeLogin(f, USER, secret(), { env: { ...k.env, HIMMEL_CONFIG_DIR: join(dir, "conf") } })).toThrow(/could not be removed/);
});

test("a secret-tool that exits 1 with nothing printed on an empty search still means no login", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-rc1-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const k = stubKeyring(dir), env = { ...k.env, KSTUB_LOOKUP_FAIL: "1", KSTUB_SEARCH_RC1: "1" };
  expect(readLogin(join(dir, "ui-login"), env)).toBeNull();
  k.put(KEY, loginLine(USER, secret()));
  expect(() => readLogin(join(dir, "ui-login"), env)).toThrow(/keyring/i);
});

test("a lookup killed before it answers is an error, and create-only stores nothing", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-killed-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const k = stubKeyring(dir), env = { ...k.env, KSTUB_LOOKUP_FAIL: "1", KSTUB_SEARCH_KILL: "1" };
  expect(() => writeLogin(join(dir, "ui-login"), USER, secret(), { createOnly: true, env })).toThrow(/could not be searched/);
  expect(k.get(KEY)).toBeNull();
});

test.if(process.platform === "darwin")("a Keychain lookup that hangs times out as an error, and create-only stores nothing", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-hang-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const k = stubKeyring(dir), env = { ...k.env, KSTUB_LOOKUP_FAIL: "1", KSTUB_SEARCH_HANG: "1" };
  expect(() => writeLogin(join(dir, "ui-login"), USER, secret(), { createOnly: true, env })).toThrow(/could not be searched/);
  expect(k.get(KEY)).toBeNull();
});

test("with no keyring tool on the PATH there is no keyring here, so no login", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-notool-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const k = stubKeyring(dir), bin = join(dir, "bare");
  mkdirSync(bin);
  for (const t of ["bash", "uname", "git"]) symlinkSync(Bun.which(t)!, join(bin, t));
  expect(Bun.which(KEYRING_TOOL, { PATH: bin })).toBeNull();
  expect(readLogin(join(dir, "ui-login"), { ...k.env, PATH: bin })).toBeNull();
});

test("no such item is no login, and create-only then sets the first one", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-first-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const k = stubKeyring(dir), f = join(dir, "ui-login"), env = { ...k.env, HIMMEL_CONFIG_DIR: join(dir, "conf") };
  expect(readLogin(f, env)).toBeNull();
  writeLogin(f, USER, secret(), { createOnly: true, env });
  expect(readLogin(f, env)?.user).toBe(USER);
});

test.if(process.platform === "darwin")("a Mac with no login keychain file has no keyring, so the tool is not asked", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-nokc-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const k = stubKeyring(dir), env = { ...k.env, HOME: join(dir, "bare"), KSTUB_SEARCH_FAIL: "1" };
  mkdirSync(env.HOME);
  expect(readLogin(join(dir, "ui-login"), env)).toBeNull();
});

test.if(process.platform === "darwin")("a Keychains folder that may not be entered is an error, not a missing keyring", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-noentry-"));
  const k = stubKeyring(dir), env = { ...k.env, HOME: join(dir, "shut") }, folder = join(env.HOME, "Library", "Keychains");
  mkdirSync(folder, { recursive: true });
  chmodSync(folder, 0o000);
  cleanups.push(() => { chmodSync(folder, 0o700); rmSync(dir, { recursive: true, force: true }); });
  expect(() => readLogin(join(dir, "ui-login"), env)).toThrow(/could not be searched/);
});

test("a project-scoped item of the checkout the server runs in never shadows the user-scope login", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-cwd-"));
  const cwd = process.cwd();
  cleanups.push(() => { process.chdir(cwd); rmSync(dir, { recursive: true, force: true }); });
  const repo = join(dir, "repo");
  mkdirSync(repo);
  expect(spawnSync("git", ["init", "-q", repo]).status).toBe(0);
  const k = stubKeyring(dir);
  k.put(KEY, loginLine(USER, secret()));
  k.putProject(KEY, loginLine("shadow", secret()), realpathSync(repo));
  process.chdir(repo);
  expect(readLogin(join(dir, "ui-login"), k.env)?.user).toBe(USER);
});

test("a credentials directory never serves the login either", () => {
  const dir = mkdtempSync(join(tmpdir(), "ui-login-creds-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const k = stubKeyring(dir), creds = join(dir, "creds");
  mkdirSync(creds);
  writeFileSync(join(creds, KEY), loginLine("credsuser", secret()));
  expect(readLogin(join(dir, "ui-login"), { ...k.env, CREDENTIALS_DIRECTORY: creds })).toBeNull();
  k.put(KEY, loginLine(USER, secret()));
  expect(readLogin(join(dir, "ui-login"), { ...k.env, CREDENTIALS_DIRECTORY: creds })?.user).toBe(USER);
});

const PUBLIC = join(import.meta.dir, "../public");
const until = async (seen: () => boolean, ms = 5000) => { for (const end = Date.now() + ms; !seen() && Date.now() < end;) await new Promise((r) => setTimeout(r, 10)); };
const NAME = "JIRA_API_TOKEN";

type Spy = { urls: string[]; bodies: { url: string; body: string }[]; store: string[]; logs: string[]; cookies: string[]; replaced: string[]; history: string[]; went: string[]; tabStorage: Map<string, string> };

function browser(base: string, lagMode = 0, alsoAnswer: string[] = []) {
  let jar = "";
  const spy: Spy = { urls: [], bodies: [], store: [], logs: [], cookies: [], replaced: [], history: [], went: [], tabStorage: new Map() };
  const real = globalThis.fetch;
  let open = 0, opened = 0;
  const answered = new Set(["/api/mode", "/api/setup/secret", "/api/login", "/api/logout", "/api/fleet-token", ...alsoAnswer]);
  const fetchStub = async (url: string, init: { headers?: Record<string, string>; body?: unknown } = {}) => {
    const path = String(url).split("?")[0];
    spy.urls.push(String(url));
    if (init.body !== undefined) spy.bodies.push({ url: path, body: String(init.body) });
    if (!answered.has(path)) return new Promise<Response>(() => {});
    const awaited = !(path === "/api/mode" && lagMode);
    if (awaited) { open++; opened++; }
    try {
      const r = await real(base + url, { ...init, headers: { ...init.headers, origin: base, ...(jar ? { cookie: jar } : {}) } });
      if (path === "/api/mode" && lagMode) await new Promise((res) => setTimeout(res, lagMode));
      const set = r.headers.get("set-cookie");
      if (set) jar = /Max-Age=0/.test(set) ? "" : set.split(";")[0];
      return new Response((await r.text()) || null, r);
    } finally { if (awaited) open--; }
  };
  const quiet = async () => {
    let calm = 0, last = -1;
    await until(() => { calm = open === 0 && opened === last ? calm + 1 : 0; last = opened; return calm >= 5; });
  };
  return { spy, fetchStub, quiet, hasSession: () => jar !== "" };
}

const runPage = (src: string, names: Record<string, unknown>) => void new Function(...Object.keys(names), src)(...Object.values(names));
const recorder = (spy: Spy) => ({
  localStorage: { setItem: (k: string, v: string) => spy.store.push(`${k}=${v}`) },
  sessionStorage: { getItem: (k: string) => spy.tabStorage.get(k) ?? null, removeItem: (k: string) => void spy.tabStorage.delete(k), setItem: (k: string, v: string) => { spy.tabStorage.set(k, v); spy.store.push(`${k}=${v}`); } },
  console: { log: (...a: unknown[]) => spy.logs.push(a.join(" ")), warn: (...a: unknown[]) => spy.logs.push(a.join(" ")), error: (...a: unknown[]) => spy.logs.push(a.join(" ")), info: (...a: unknown[]) => spy.logs.push(a.join(" ")), debug: (...a: unknown[]) => spy.logs.push(a.join(" ")) },
});

const DATA_STUBS: Record<string, unknown> = {
  reviewGateDraft: () => [], verdict: () => ({ cls: "off", word: "No data" }), parseView: () => ({ mode: "project", project: null, tab: "broken", row: null }),
  projectVerdict: () => ({ word: "All clear" }), chiefLiveFor: () => undefined, toolHealthLoader: () => ({}), driftSince: () => null, pinsFromSearch: () => [],
  togglePin: () => ({ pins: [], msg: "" }), newUi: () => ({ project: null, section: null, draft: {} }), changesOf: () => ({}), undoOf: () => ({}), saveSettings: async () => ({}), apiRolesDraft: () => null, fleetDot: () => ({ cls: "off", title: "" }),
  healthDot: () => ({ cls: "off", title: "" }), navLinks: () => [], parseLanding: () => null, landingPage: (p: string) => p, barControls: () => ({ set() {}, read() {}, stop() {} }),
};

async function onPage(b: ReturnType<typeof browser>, hash: string, run: (p: { main: () => string; top: () => string; status: () => string; readOnly: () => boolean; staleLink: () => unknown; fire: (type: string, target: unknown) => boolean }) => Promise<void>) {
  const full = readFileSync(join(PUBLIC, "app.js"), "utf8");
  const importLine = /^import\s*\{([^}]*)\}\s*from\s*["'][^"']+["'];?\s*$/gm;
  const src = full.replace(importLine, "");
  const names = [...full.matchAll(importLine)].flatMap((m) => m[1].split(",").map((s) => s.trim().split(/\s+as\s+/).pop()!).filter(Boolean));
  const stubs: Record<string, unknown> = Object.fromEntries(names.map((n) => [n, () => ""]));
  Object.assign(stubs, DATA_STUBS, { STALE_LINK });
  const { renderConfigure } = await import(join(PUBLIC, "setup.js"));
  const secrets = [{ name: NAME, status: "unset", collect: "file", required: "optional", where: "keyring", group: "own" }];
  stubs.render = (_f: unknown, c: { msgs: Record<string, string> }) => renderConfigure(null, { tile: "secrets", setup: { account: null, secrets, commit: {}, choices: {} }, state: {}, msgs: c.msgs, verify: null });
  const els: Record<string, Record<string, unknown>> = {};
  const el = (k: string) => (els[k] ??= { textContent: "", innerHTML: "", hidden: false, dataset: {}, focus() {}, setSelectionRange() {}, setAttribute() {}, classList: { toggle() {}, add() {}, remove() {} } });
  const known = new Set(["#main", "#top", "#nav", "#where", "#pages", "#status", "#toast", "#read-only-banner", "#stale-link-banner"]);
  el("#stale-link-banner").hidden = true;
  const handlers: Record<string, ((e: unknown) => void)[]> = {};
  const doc = {
    querySelector: (s: string) => (known.has(s) ? el(s) : null), querySelectorAll: () => [], getElementById: (s: string) => el("#" + s), activeElement: null, body: { dataset: {} },
    addEventListener: (t: string, f: (e: unknown) => void) => void (handlers[t] ??= []).push(f),
    set cookie(v: string) { b.spy.cookies.push(v); }, get cookie() { return ""; },
  };
  const loc = { hash, pathname: "/", search: "", host: "x", assign: (u: string) => void b.spy.went.push(u) };
  stubs.parseLanding = (h: string) => { const m = /^#t=([^&]+)&page=(\w+)/.exec(h); return m ? { token: m[1], page: m[2] } : null; };
  const over = {
    ...stubs, ...recorder(b.spy), MutationObserver: class { observe() {} }, document: doc, fetch: b.fetchStub, addEventListener() {}, location: loc,
    history: { replaceState: (_a: unknown, _b: unknown, u: string) => { b.spy.history.push(u); loc.hash = u.includes("#") ? u.slice(u.indexOf("#")) : ""; } },
  };
  runPage(src, { ...over, setInterval: () => 0 });
  await b.quiet();
  await run({
    main: () => String(el("#main").innerHTML), top: () => String(el("#top").innerHTML), status: () => String(el("#status").textContent), readOnly: () => doc.body.dataset.readOnly === "1" && el("#read-only-banner").hidden === false, staleLink: () => (el("#stale-link-banner").hidden ? "" : el("#stale-link-banner").textContent),
    fire: (type, target) => { let prevented = false; for (const h of handlers[type] ?? []) h({ target, preventDefault() { prevented = true; }, stopPropagation() {} }); return prevented; },
  });
}

const saveEvent = (value: string) => {
  const input = { value };
  const form = { dataset: { name: NAME }, querySelector: () => input };
  return { input, target: { closest: (s: string) => (s === "[data-setup-form]" ? form : null) } };
};
const removeEvent = () => { const btn = { dataset: { act: "setup-remove", name: NAME }, getAttribute: () => null, closest: () => null }; return { closest: (s: string) => (s === "[data-act],[data-f]" ? btn : null) }; };
const clickEvent = (act: string) => { const btn = { dataset: { act }, getAttribute: () => null, closest: () => null }; return { closest: (s: string) => (s === "[data-act],[data-f]" ? btn : null) }; };

async function logIn(b: ReturnType<typeof browser>, search: string, user: string, password: string) {
  let submit: (e: unknown) => Promise<void> = async () => {};
  const form = { elements: { password: { value: password } }, addEventListener: (_t: string, f: (e: unknown) => Promise<void>) => void (submit = f) };
  const status = { textContent: "" };
  class Form { get(k: string) { return k === "user" ? user : password; } }
  const over = { ...recorder(b.spy), FormData: Form, fetch: b.fetchStub, document: { getElementById: (id: string) => (id === "login" ? form : status) }, location: { search, origin: "http://127.0.0.1", replace: (u: string) => b.spy.replaced.push(u) } };
  runPage(readFileSync(join(PUBLIC, "login.js"), "utf8"), over);
  await submit({ preventDefault() {} });
  return status.textContent;
}

let walked: Promise<{ spy: Spy; refused: string; refusedTop: string; href: string; replaced: string[]; backTop: string; backMain: string; stored: string; typed: string; password: string; cleared: boolean }> | null = null;
function walk() {
  return (walked ??= (async () => {
    const s = boot({ noIdle: true });
    const b = browser(s.base);
    const typed = "e2e-canary-" + randomBytes(12).toString("hex");
    let refused = "", refusedTop = "", cleared = false;
    await onPage(b, `#t=${TOKEN}&page=config`, async (p) => {
      const ev = saveEvent(typed);
      p.fire("submit", ev.target);
      await b.quiet();
      refused = p.main(); refusedTop = p.top(); cleared = ev.input.value === "";
    });
    const href = /href="(\/login[^"]*)"/.exec(refused)?.[1] ?? "";
    await logIn(b, href.includes("?") ? "?" + href.split("?")[1] : "", USER, s.password);
    let backTop = "", backMain = "";
    await onPage(b, "#/config", async (p) => {
      backTop = p.top();
      p.fire("submit", saveEvent(typed).target);
      await b.quiet();
      backMain = p.main();
    });
    const envFile = join(dirname(s.home), "root", ".env");
    const stored = (existsSync(envFile) ? readFileSync(envFile, "utf8") : "") + (s.k.get(NAME) ?? "");
    return { spy: b.spy, refused, refusedTop, href, replaced: b.spy.replaced, backTop, backMain, stored, typed, password: s.password, cleared };
  })());
}

test("a refused save offers a Log in button that leads back to Configure, and a save there then succeeds against the stub keyring", async () => {
  const w = await walk();
  expect(w.refused).toContain("log in to save a secret");
  expect(w.refused).toMatch(/<a class="btn primary" href="\/login\?next=%2F%23%2Fconfig" target="_blank" rel="noopener">Log in<\/a>/);
  expect(w.replaced).toEqual(["/#/config"]);
  expect(w.backMain).toContain("saved");
  expect(w.stored).toContain(w.typed);
});

test("the return path is limited to a path on this site: absolute, protocol-relative, backslash and scheme forms land on /", async () => {
  const s = boot({ noIdle: true });
  const off = ["https://evil.example/", "http://127.0.0.1.evil.example/", "//evil.example/x", "/\\evil.example", "\\\\evil.example", "\\/evil.example", "javascript:alert(1)", "/\t/evil.example", "/\n/evil.example", "evil.example", ""];
  for (const next of off) {
    const b = browser(s.base);
    await logIn(b, "?next=" + encodeURIComponent(next), USER, s.password);
    expect(b.spy.replaced, JSON.stringify(next)).toEqual(["/"]);
  }
  for (const next of ["/", "/#/config", "/#/config?tile=secrets"]) {
    const b = browser(s.base);
    await logIn(b, "?next=" + encodeURIComponent(next), USER, s.password);
    expect(b.spy.replaced, next).toEqual([next]);
  }
  const none = browser(s.base);
  await logIn(none, "", USER, s.password);
  expect(none.spy.replaced).toEqual(["/"]);
});

test("a typed secret value reaches no URL, storage, log, cookie or address bar, only the save request body", async () => {
  const w = await walk();
  const v = w.typed;
  expect(w.cleared).toBe(true);
  expect(w.spy.bodies.filter((x) => x.body.includes(v)).map((x) => x.url)).toEqual(["/api/setup/secret", "/api/setup/secret"]);
  for (const [what, seen] of Object.entries({ urls: w.spy.urls, store: w.spy.store, logs: w.spy.logs, cookies: w.spy.cookies, history: w.spy.history, replaced: w.spy.replaced, links: [w.href, w.refused, w.refusedTop, w.backTop, w.backMain] })) {
    expect(seen.join("\n"), what).not.toContain(v);
  }
  expect(w.spy.bodies.map((x) => x.body).filter((x) => x.includes(w.password)).length).toBe(1);
  expect(w.spy.urls.join("\n")).not.toContain(w.password);
});

test("a read-only UI refuses every write, login and logout included, so its header offers neither", async () => {
  const s = boot({ noIdle: true, readOnly: true });
  const b = browser(s.base);
  await onPage(b, `#t=${TOKEN}&page=config`, async (p) => {
    await b.quiet();
    expect(p.readOnly()).toBe(true);
    expect(p.top()).not.toContain("login");
    expect(p.top()).not.toContain('data-act="logout"');
    expect(p.top()).not.toContain("/login");
  });
});

test("the header shows the login state: Log in while out, Log out while in, and Log out ends the session", async () => {
  const w = await walk();
  expect(w.refusedTop).toContain("not logged in");
  expect(w.refusedTop).toContain('href="/login?next=%2F%23%2Fconfig"');
  expect(w.backTop).toContain("logged in");
  expect(w.backTop).not.toContain("not logged in");
  expect(w.backTop).toContain('data-act="logout"');
  const s = boot({ noIdle: true });
  const b = browser(s.base);
  await logIn(b, "", USER, s.password);
  await onPage(b, "#/config", async (p) => {
    expect(p.top()).toContain('data-act="logout"');
    p.fire("click", clickEvent("logout"));
    await b.quiet();
    expect(b.hasSession()).toBe(false);
    expect(p.top()).toContain("not logged in");
    expect(p.top()).not.toContain('data-act="logout"');
  });
});

const linkEvent = (href: string) => ({ closest: (sel: string) => (sel === 'a[href^="/agui/"]' && href.startsWith("/agui/") ? { getAttribute: () => href } : null) });

test("a save refused with 401 (the session ended after the page loaded) offers Log in, flips the header, and says the value was cleared", async () => {
  const s = boot({ noIdle: true });
  const b = browser(s.base);
  await logIn(b, "", USER, s.password);
  await onPage(b, "#/config", async (p) => {
    expect(p.top()).toContain("logged in");
    expect(p.top()).not.toContain("not logged in");
    s.advance(SESSION_IDLE_MS);
    const ev = saveEvent("e2e-canary-" + randomBytes(8).toString("hex"));
    p.fire("submit", ev.target);
    await b.quiet();
    expect(ev.input.value).toBe("");
    expect(p.main()).toContain("what you typed was cleared");
    expect(p.main()).toMatch(/<a class="btn primary"[^>]* href="\/login\?next=%2F%23%2Fconfig"[^>]*>Log in<\/a>/);
    expect(p.top()).toContain("not logged in");
    expect(p.top()).toContain('href="/login?next=%2F%23%2Fconfig"');
  });
});

test("a tab loaded with no token and no session (a reload, a bookmark, after Log out) shows not logged in and Log in at load", async () => {
  const s = boot({ noIdle: true });
  const b = browser(s.base);
  await onPage(b, "#/config", async (p) => {
    expect(p.top()).toContain("not logged in");
    expect(p.top()).toMatch(/<a class="btn"[^>]* href="\/login\?next=%2F%23%2Fconfig"[^>]*>Log in<\/a>/);
    expect(p.top()).not.toContain('data-act="logout"');
  });
});

test("Log in opens in a new tab, so the working tab keeps its token and its next save succeeds on the cookie and flips the header", async () => {
  const s = boot({ noIdle: true });
  const b = browser(s.base, 400);
  await onPage(b, `#t=${TOKEN}&page=config`, async (p) => {
    p.fire("submit", saveEvent("first-try").target);
    await until(() => p.main().includes('target="_blank"') && p.top().includes("not logged in"));
    expect(p.main()).toMatch(/<a class="btn primary"[^>]*target="_blank"[^>]*rel="noopener"[^>]*>Log in<\/a>/);
    expect(p.top()).toMatch(/<a class="btn"[^>]*target="_blank"[^>]*rel="noopener"[^>]*>Log in<\/a>/);
    expect(p.top()).toContain("not logged in");
    await logIn(b, "", USER, s.password);
    p.fire("submit", saveEvent("second-try").target);
    await until(() => p.main().includes("saved") && !p.top().includes("not logged in"));
    expect(p.main()).toContain("saved");
    expect(p.top()).toContain("logged in");
    expect(p.top()).not.toContain("not logged in");
  });
});

test("14535: a config page opened with a refused key keeps saying how to open a new link", async () => {
  const s = boot({ noIdle: true });
  await onPage(browser(s.base, 0, ["/api/feed"]), "#t=stale-token&page=config", async (p) => {
    expect(p.staleLink()).toBe(`${STALE_LINK}.`);
  });
});

test("a token-less tab with no session says to log in, and never names the terminal URL; a tab with the token follows the link", async () => {
  const s = boot({ noIdle: true });
  const less = browser(s.base);
  await onPage(less, "#/config", async (p) => {
    expect(p.fire("click", linkEvent("/agui/#t="))).toBe(true);
    await less.quiet();
    expect(p.status()).toContain("log in");
    expect(p.status()).not.toContain("himmelctl ui");
    expect(p.fire("auxclick", linkEvent("/agui/#t="))).toBe(true);
    expect(p.fire("click", linkEvent("/other"))).toBe(false);
    expect(less.spy.went).toEqual([]);
  });
  const withToken = browser(s.base);
  await onPage(withToken, `#t=${TOKEN}&page=config`, async (p) => {
    expect(p.fire("click", linkEvent(`/agui/#t=${TOKEN}`))).toBe(false);
    expect(p.fire("auxclick", linkEvent(`/agui/#t=${TOKEN}`))).toBe(false);
  });
});

test("the launch token is kept for the tab: a reload with no fragment still follows the Fleet link, and the token reached no cookie, URL or log", async () => {
  const s = boot({ noIdle: true });
  const b = browser(s.base);
  await onPage(b, `#t=${TOKEN}&page=config`, async () => {});
  expect([...b.spy.tabStorage.values()]).toEqual([TOKEN]);
  await onPage(b, "#/config", async (p) => {
    expect(p.fire("click", linkEvent(`/agui/#t=${TOKEN}`))).toBe(false);
    expect(b.spy.urls.filter((u) => u.includes("/api/fleet-token")).length).toBe(1);
    expect([...b.spy.tabStorage.values()]).toEqual([TOKEN]);
  });
  for (const [what, seen] of Object.entries({ urls: b.spy.urls, cookies: b.spy.cookies, logs: b.spy.logs, history: b.spy.history })) expect(seen.join("\n"), what).not.toContain(TOKEN);
});

test("a kept token the server no longer knows is replaced on load when the tab has a valid session", async () => {
  const s = boot({ noIdle: true });
  const b = browser(s.base);
  await logIn(b, "", USER, s.password);
  b.spy.tabStorage.set("himmel.fleet-token", "stale0token");
  await onPage(b, "#/config", async () => {
    expect([...b.spy.tabStorage.values()]).toEqual([tabValue]);
  });
});

test("a tab with no token and a valid session asks the server for one on load, keeps it for the tab, and Fleet follows", async () => {
  const s = boot({ noIdle: true });
  const b = browser(s.base);
  await logIn(b, "", USER, s.password);
  await onPage(b, "#/config", async (p) => {
    expect(b.spy.urls.filter((u) => u.includes("/api/fleet-token")).length).toBe(1);
    const [value] = b.spy.tabStorage.values();
    expect(value).toEqual(tabValue);
    expect(p.fire("click", linkEvent(`/agui/#t=${value}`))).toBe(false);
    expect(b.spy.urls.join("\n")).not.toContain(value);
  });
});

test("a token-less tab whose session began after it loaded gets a token on the Fleet click and goes to Fleet", async () => {
  const s = boot({ noIdle: true });
  const b = browser(s.base);
  await onPage(b, "#/config", async (p) => {
    await logIn(b, "", USER, s.password);
    expect(p.fire("click", linkEvent("/agui/#t="))).toBe(true);
    await b.quiet();
    expect(b.spy.went).toEqual([expect.stringMatching(/^\/agui\/#t=[0-9a-f]{64}$/)]);
  });
});

for (const writable of [true, false]) {
  test.skipIf(!writable && process.getuid?.() === 0)(`Log out clears the launch token when the session file ${writable ? "can" : "cannot"} be saved`, async () => {
    const s = boot({ noIdle: true }), b = browser(s.base);
    await logIn(b, "", USER, s.password);
    const fetchStub = b.fetchStub;
    let feedStatus = 0;
    b.fetchStub = async (url, init) => {
      if (url !== "/api/feed?refresh=1") return fetchStub(url, init);
      const response = await s.feed(init?.headers);
      feedStatus = response.status;
      return response;
    };
    await onPage(b, `#t=${TOKEN}&page=config`, async (p) => {
      expect([...b.spy.tabStorage.values()]).toEqual([TOKEN]);
      expect(p.top()).toContain('data-act="logout"');
      const dir = dirname(s.sessionsFile);
      if (!writable) chmodSync(dir, 0o500);
      try {
        p.fire("click", clickEvent("logout"));
        await b.quiet();
        expect(b.hasSession()).toBe(false);
        expect(b.spy.tabStorage.size).toBe(0);
        if (writable) expect(p.status()).toBe("");
        else expect(p.status()).toContain("a restart may accept the old session");
        p.fire("click", clickEvent("refresh-health"));
        await until(() => feedStatus !== 0);
        expect(feedStatus).toBe(401);
      } finally { if (!writable) chmodSync(dir, 0o700); }
    });
  });
}

test("Log out drops the tab's kept token: a reload then holds none, and the Fleet click says to log in", async () => {
  const s = boot({ noIdle: true });
  const b = browser(s.base);
  await logIn(b, "", USER, s.password);
  await onPage(b, "#/config", async (p) => {
    expect([...b.spy.tabStorage.values()]).toEqual([tabValue]);
    p.fire("click", clickEvent("logout"));
    await b.quiet();
    expect(b.hasSession()).toBe(false);
    expect([...b.spy.tabStorage.values()]).toEqual([]);
  });
  await onPage(b, "#/config", async (p) => {
    expect(p.fire("click", linkEvent(`/agui/#t=${TOKEN}`))).toBe(true);
    await b.quiet();
    expect(p.status()).toContain("log in");
    expect(b.spy.went).toEqual([]);
  });
});

test("a Fleet link that names a run keeps it when the tab's token is put in the fragment", async () => {
  const s = boot({ noIdle: true });
  const b = browser(s.base);
  await onPage(b, "#/config", async (p) => {
    await logIn(b, "", USER, s.password);
    expect(p.fire("click", linkEvent("/agui/#t=&run=r-1"))).toBe(true);
    await b.quiet();
    expect(b.spy.went).toEqual([expect.stringMatching(/^\/agui\/#t=[0-9a-f]{64}&run=r-1$/)]);
  });
});

test("a read-only server with no token: a refused save is a plain 403 and the row offers no Log in (the header's Log in is the accepted dead end: the server cannot say read-only to a caller it refuses)", async () => {
  const s = boot({ noIdle: true, readOnly: true });
  const b = browser(s.base);
  await onPage(b, "#/config", async (p) => {
    p.fire("submit", saveEvent("a-value").target);
    await b.quiet();
    expect(p.main()).toContain("(403)");
    expect(p.main()).not.toContain("/login");
    expect(p.main()).not.toContain("log in to save");
  });
});

test("the real setup.js paints the message the Log in button hangs on", async () => {
  const msg = /const NEEDS_LOGIN = "([^"]+)"/.exec(readFileSync(join(PUBLIC, "app.js"), "utf8"))![1];
  const { renderConfigure } = await import(join(PUBLIC, "setup.js"));
  const secrets = [{ name: NAME, status: "unset", collect: "file", required: "optional", where: "keyring", group: "own" }];
  const html = renderConfigure(null, { tile: "secrets", setup: { account: null, secrets, commit: {}, choices: {} }, state: {}, msgs: { [NAME]: msg }, verify: null });
  expect(html).toContain(`role="status">${msg}</span>`);
});

test("a remove refused for want of a session offers Log in and leaves the planted secret in the store; with a session the same remove works", async () => {
  const s = boot({ noIdle: true });
  const planted = "e2e-canary-" + randomBytes(12).toString("hex");
  const envFile = join(dirname(s.home), "root", ".env");
  writeFileSync(envFile, `${NAME}=${planted}\n`, { mode: 0o600 });
  const b = browser(s.base);
  await onPage(b, `#t=${TOKEN}&page=config`, async (p) => {
    p.fire("click", removeEvent());
    await b.quiet();
    expect(p.main()).toContain("log in to remove a secret; nothing was removed");
    expect(p.main()).not.toContain("log in to save");
    expect(p.main()).not.toContain("what you typed was cleared");
    expect(p.main()).toMatch(/<a class="btn primary" href="\/login\?next=%2F%23%2Fconfig" target="_blank" rel="noopener">Log in<\/a>/);
  });
  expect(readFileSync(envFile, "utf8")).toBe(`${NAME}=${planted}\n`);
  await logIn(b, "", USER, s.password);
  await onPage(b, "#/config", async (p) => {
    p.fire("click", removeEvent());
    await b.quiet();
    expect(p.main()).toContain(">removed<");
  });
  expect(readFileSync(envFile, "utf8")).not.toContain(planted);
});

test("a local-window server (where a login cannot exist) never offers Log in on a refused save or remove", async () => {
  const s = boot({ password: null });
  const b = browser(s.base);
  await onPage(b, "#t=wrong-token&page=config", async (p) => {
    p.fire("submit", saveEvent("a-value").target);
    await b.quiet();
    expect(p.main()).not.toContain("Log in");
    expect(p.main()).not.toContain("/login");
    p.fire("click", removeEvent());
    await b.quiet();
    expect(p.main()).not.toContain("Log in");
    expect(p.main()).not.toContain("/login");
  });
});

test("a tab holding a stale launch token, with a login configured, still offers Log in on a 401 after the session ends and flips the header to not logged in", async () => {
  const s = boot({ noIdle: true });
  const b = browser(s.base);
  await logIn(b, "", USER, s.password);
  await onPage(b, "#t=stale-token&page=config", async (p) => {
    expect(p.top()).toContain("logged in");
    expect(p.top()).not.toContain("not logged in");
    s.advance(SESSION_IDLE_MS);
    p.fire("submit", saveEvent("a-value").target);
    await b.quiet();
    expect(p.main()).toMatch(/<a class="btn primary"[^>]* href="\/login\?next=[^"]*"[^>]*>Log in<\/a>/);
    expect(p.top()).toContain("not logged in");
    p.fire("submit", saveEvent("a-value").target);
    await b.quiet();
    expect(p.main()).toMatch(/<a class="btn primary"[^>]* href="\/login\?next=[^"]*"[^>]*>Log in<\/a>/);
  });
});

test("a page run still open when the next one starts leaves the real globals in place", async () => {
  const g = globalThis as Record<string, unknown>;
  const names = ["fetch", "document", "location", "console"];
  const real = names.map((n) => g[n]);
  const hold = () => { let end!: () => void; const held = new Promise<void>((r) => (end = r)); return { held, end }; };
  const a = hold(), z = hold();
  const s = boot({ noIdle: true });
  const first = onPage(browser(s.base), "#/config", () => a.held);
  const second = onPage(browser(s.base), "#/config", () => z.held);
  a.end();
  await first;
  z.end();
  await second;
  names.forEach((n, i) => expect(g[n] === real[i], n).toBe(true));
});
