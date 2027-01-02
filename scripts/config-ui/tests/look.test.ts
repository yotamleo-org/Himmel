// Promise: the sign-in for a look reads the page's answers and changes nothing, and nobody gets in with it while the operator has it off.
import { afterEach, expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { LOOK_MS, mintLook } from "../look";
import { startServer } from "../server";

const TOKEN = "t".repeat(64), STUB = join(import.meta.dir, "stub-himmelctl.js"), RUN = "0f0e0d0c-1111-4222-8333-444455556666";
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

function boot(on: boolean | null = true) {
  const home = mkdtempSync(join(tmpdir(), "ui-look-")), count = join(home, "checks-started"), clock = { ahead: 0, on: !!on };
  mkdirSync(join(home, ".claude/projects/p"), { recursive: true });
  writeFileSync(join(home, ".claude/projects/p", `${RUN}.jsonl`), JSON.stringify({ type: "user", message: { role: "user", content: "a private sentence" } }) + "\n");
  const env = { PATH: process.env.PATH, HOME: home, CONFIG_UI_HIMMELCTL: STUB, STUB_FEED_COUNT: count, CONFIG_UI_IDLE_MS: "60000", HIMMEL_SECRETS_KEYRING: "off", HANDOVER_DIR: join(home, "none"), T3CODE_HOME: join(home, "none"), HIMMEL_JIRA_MIRROR: join(home, "none") };
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root: home, projectRoot: home, env, fleetScript: "/bin/true", ...(on === null ? {} : { lookOn: () => clock.on }), now: () => Date.now() + clock.ahead });
  cleanups.push(() => { s.stop(); rmSync(home, { recursive: true, force: true }); });
  const base = `http://127.0.0.1:${s.port}`;
  const ask = (path: string, key: string, init: RequestInit = {}) => fetch(base + path, { ...init, headers: { origin: base, "content-type": "application/json", "x-himmel-token": key } });
  return { home, env, count, clock, ask, dir: join(home, ".himmel/state/ui-look") };
}

test("the key is nowhere on the disk: the file has rights 600, is named after the key's hash and is gone when the look ends", () => {
  const b = boot(), look = mintLook(b.env), [name, ...more] = readdirSync(b.dir);
  expect(more).toEqual([]);
  expect(name).toBe(createHash("sha256").update(look.key).digest("hex"));
  expect(statSync(join(b.dir, name)).mode & 0o777).toBe(0o600);
  expect(readFileSync(join(b.dir, name), "utf8")).toMatch(/^\d+$/);
  look.end();
  expect(readdirSync(b.dir)).toEqual([]);
});

test("it reads the page's answers, and the page knows that it can only look", async () => {
  const b = boot(), { key } = mintLook(b.env);
  expect(await (await b.ask("/api/mode", key)).json()).toEqual({ readOnly: true });
  for (const path of ["/api/setup", "/api/review-gate", "/api/status", "/api/agui/fleet?part=chiefs"]) expect([path, (await b.ask(path, key)).status]).toEqual([path, 200]);
});

test("every change is refused on the server, also on an address no route knows", async () => {
  const b = boot(), { key } = mintLook(b.env);
  for (const method of ["POST", "PUT", "PATCH", "DELETE"]) {
    for (const path of ["/api/settings", "/api/setup/secret", "/api/setup/account", "/api/run", "/api/rebuild-stale", "/api/review-gate", "/api/new-one"]) {
      expect([method, path, (await b.ask(path, key, { method, body: "{}" })).status]).toEqual([method, path, 403]);
    }
  }
});

test("the conversations of agents, their notes and whatever starts a program are refused; the operator's own key still reads them", async () => {
  const b = boot(), { key } = mintLook(b.env);
  for (const path of [`/api/agui/${RUN}`, `/api/agui/${RUN.toUpperCase()}`, "/api/agui/fleet", "/api/agui/brief?worker=x", "/api/agui/board?console=x", "/api/judges/paper?id=x", "/api/setup/remote", "/api/status?part=ticket&t=X-1", "/api/status?part=history&t=X-1", "/api/tool-inventory?rescan=1", "/api/new-one"]) {
    const r = await b.ask(path, key);
    expect([path, r.status]).toEqual([path, 403]);
    expect(await r.text()).toBe("this sign-in may only look");
  }
  const own = await b.ask(`/api/agui/${RUN}`, TOKEN);
  expect(own.status).toBe(200);
  await own.body?.cancel();
});

test("asking for the report starts no check", async () => {
  const b = boot(), { key } = mintLook(b.env);
  expect((await b.ask("/api/feed?refresh=1", key)).status).toBe(502);
  expect(existsSync(b.count)).toBe(false);
});

test("it is off as long as nobody switched it on", async () => {
  const b = boot(null), { key } = mintLook(b.env);
  expect((await b.ask("/api/mode", key)).status).toBe(401);
});

test("nobody gets in while it is off, after its time, with an ended or a made-up key, or through a file others can read or with a longer time", async () => {
  const b = boot(), status = async (key: string) => (await b.ask("/api/mode", key)).status;
  const look = mintLook(b.env), file = join(b.dir, readdirSync(b.dir)[0]);
  expect(await status(look.key)).toBe(200);
  b.clock.on = false;
  expect(await status(look.key)).toBe(401);
  b.clock.on = true;
  expect(await status("a".repeat(64))).toBe(401);
  expect(await status("../ui-token")).toBe(401);
  chmodSync(file, 0o644);
  expect(await status(look.key)).toBe(401);
  chmodSync(file, 0o600);
  b.clock.ahead = LOOK_MS + 1_000;
  expect(await status(look.key)).toBe(401);
  b.clock.ahead = 0;
  writeFileSync(file, String(Date.now() + 10 * LOOK_MS));
  expect(await status(look.key)).toBe(401);
  writeFileSync(file, String(Date.now() + LOOK_MS / 2));
  expect(await status(look.key)).toBe(200);
  look.end();
  expect(await status(look.key)).toBe(401);
});
