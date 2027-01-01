import { test, expect, afterEach } from "bun:test";
import { appendFileSync, chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { stubKeyring } from "./keyring-stub";
const KP = "HIMMEL";

const TOKEN = "t".repeat(64);
const SECRET = "kr-only-" + "q7x2".repeat(2);
const stops: (() => void)[] = [];
let dir = "";
afterEach(() => { while (stops.length) stops.pop()!(); if (dir) rmSync(dir, { recursive: true, force: true }); dir = ""; });

function hangable(k: ReturnType<typeof stubKeyring>) {
  const bin = join(dir, "kbin");
  const delayed = (tool: string, only = "true") => {
    const file = join(bin, tool);
    writeFileSync(file, readFileSync(file, "utf8").replace("\n", `\nif ${only}; then\n[ -e "$KSTUB_STORE.hang" ] && exec sleep 30\nif [ -e "$KSTUB_STORE.slow" ]; then s="$(cat "$KSTUB_STORE.slow")"; rm -f "$KSTUB_STORE.slow"; sleep "\${s:-2}"; fi\nfi\n`));
  };
  delayed("secret-tool");
  if (process.platform === "darwin") delayed("security", '[ "$1" = find-generic-password ]');
  return { hang: () => writeFileSync(`${k.store}.hang`, ""), release: () => rmSync(`${k.store}.hang`, { force: true }), slow: (seconds = "") => writeFileSync(`${k.store}.slow`, seconds) };
}

function boot(now?: () => number, extra: Record<string, string> = {}, setup?: (d: string) => Record<string, string>, serverOpts: Record<string, unknown> = {}) {
  dir = mkdtempSync(join(tmpdir(), "cfgui-rs-"));
  const home = join(dir, "home"), cad = join(dir, "cad"), state = join(dir, "state"), argv = join(dir, "argv"), root = join(dir, "root");
  for (const d of [home, state, root]) mkdirSync(d, { recursive: true });
  for (const c of ["scripts/luna/qmd-cadence.sh"]) { mkdirSync(join(cad, c, ".."), { recursive: true }); copyFileSync(join(import.meta.dir, "stub-cadence.sh"), join(cad, c)); }
  writeFileSync(argv, "");
  const k = stubKeyring(dir);
  const h = hangable(k);
  const env = { PATH: process.env.PATH, HOME: home, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-recorder.js"), HIMMEL_REPORT_CADENCE_ROOT: cad,
    STUB_ARGV: argv, STUB_STATE: state, CONFIG_UI_IDLE_MS: "60000", ...k.env, HIMMEL_SECRETS_KEYRING: "", FIRECRAWL_API_KEY: "", HIMMELCTL_SUDO_PASSWORD: "", STUB_LEAK: SECRET, GATE: join(dir, "gate"), ...(setup?.(dir) ?? {}), ...extra };
  const s = startServer({ port: 0, token: TOKEN, env, root, now, onIdle: () => {}, ...serverOpts } as never);
  stops.push(() => s.stop());
  const get = (path: string) => fetch(`http://127.0.0.1:${s.port}${path}`, { headers: { "X-Himmel-Token": TOKEN } });
  const preview = () => fetch(`http://127.0.0.1:${s.port}/api/preview`, {
    method: "POST", body: JSON.stringify({ action: "cadence.arm", target: "qmd" }),
    headers: { "X-Himmel-Token": TOKEN, Origin: `http://127.0.0.1:${s.port}`, "Content-Type": "application/json" },
  });
  const run = (previewId: string) => fetch(`http://127.0.0.1:${s.port}/api/run`, {
    method: "POST", body: JSON.stringify({ previewId, action: "cadence.arm", target: "qmd", consent: "qmd" }),
    headers: { "X-Himmel-Token": TOKEN, Origin: `http://127.0.0.1:${s.port}`, "Content-Type": "application/json" },
  });
  const post = (path: string, body: unknown = {}) => fetch(`http://127.0.0.1:${s.port}${path}`, {
    method: "POST", body: JSON.stringify(body),
    headers: { "X-Himmel-Token": TOKEN, Origin: `http://127.0.0.1:${s.port}`, "Content-Type": "application/json" },
  });
  return { k, h, get, post, preview, run, gate: join(dir, "gate") };
}

test("a keyring that hangs does not stall another request: the second answers while the read is pending", async () => {
  const b = boot();
  b.k.put("FIRECRAWL_API_KEY", SECRET);
  b.h.hang();
  const t0 = Date.now();
  const first = b.get("/api/projects");
  const second = await b.get("/api/projects");
  expect(second.status).toBe(503);
  expect(Date.now() - t0).toBeLessThan(5_000);
  expect((await first).status).toBe(503);
});

test("the first answer after the start, store answering after 3 s", async () => {
  const b = boot();
  b.k.put("FIRECRAWL_API_KEY", SECRET);
  b.h.slow("3");
  expect(await (await b.preview()).text()).not.toContain(SECRET);
});

test("the first answer after the start, store read timing out", async () => {
  let t = Date.now();
  const b = boot(() => t, { HIMMEL_SECRETS_TIMEOUT_MS: "1000" });
  b.k.put("FIRECRAWL_API_KEY", SECRET);
  b.h.hang();
  const refused = await b.preview();
  expect(refused.status).toBe(503);
  expect(refused.headers.get("retry-after")).toBe("2");
  const why = await refused.text();
  expect(why).toContain("the secrets read failed");
  expect(why).not.toContain(SECRET);
  b.h.release();
  t += 6_000;
  await masked(await b.preview());
});

test("an .env that is there but cannot be read gives no answer", async () => {
  if (process.getuid?.() === 0) return;
  const b = boot();
  writeFileSync(join(dir, "root", ".env"), "FIRECRAWL_API_KEY=made-up\n", { mode: 0o000 });
  expect((await b.preview()).status).toBe(503);
});

test("a timed-out read refuses the page and does not shrink the list: a value masked once stays masked", async () => {
  let t = Date.now();
  const b = boot(() => t, { HIMMEL_SECRETS_TIMEOUT_MS: "1000" });
  b.k.put("FIRECRAWL_API_KEY", SECRET);
  const ok = await (await b.preview()).text();
  expect(ok).toContain("plan: qmd-cadence");
  expect(ok).not.toContain(SECRET);
  b.h.hang();
  t += 6_000;
  const t0 = Date.now();
  const refused = await b.preview();
  expect(Date.now() - t0).toBeLessThan(5_000);
  expect(refused.status).toBe(503);
  expect(await refused.text()).toContain("could not be read again");
  b.h.release();
  writeFileSync(b.k.store, "");
  t += 6_000;
  await masked(await b.preview());
});

for (const path of ["/api/projects", "/api/feed"]) {
  test(`${path}: a page read during a failed re-read is refused, so a newly listed value is never shown`, async () => {
    let t = Date.now();
    const b = boot(() => t, { HIMMEL_SECRETS_TIMEOUT_MS: "1000" });
    expect((await b.get(path)).status).toBeLessThan(500);
    writeFileSync(join(dir, "root", ".env"), "FIRECRAWL_API_KEY=made-up-new-value\n");
    b.h.hang();
    t += 6_000;
    const refused = await b.get(path);
    expect(refused.status).toBe(503);
    expect(await refused.text()).not.toContain("made-up-new-value");
  });
}

test("a page read during a slow re-read waits for it and masks a newly listed value", async () => {
  let t = Date.now();
  const b = boot(() => t);
  expect(await (await b.preview()).text()).toContain(SECRET);
  b.k.put("FIRECRAWL_API_KEY", SECRET);
  b.h.slow("2");
  t += 6_000;
  await masked(await b.preview());
});

const WORDED = "made-up-listed-value";
for (const [where, place] of [
  ["the .env", (b: ReturnType<typeof boot>) => { writeFileSync(join(dir, "root", ".env"), `BITBUCKET_EMAIL=${WORDED}\n`); }],
  ["the keyring", (b: ReturnType<typeof boot>) => { b.k.put("BITBUCKET_EMAIL", WORDED); }],
  ["the Telegram bridge's .env", () => { mkdirSync(join(dir, "home", ".claude", "channels", "telegram"), { recursive: true }); writeFileSync(join(dir, "home", ".claude", "channels", "telegram", ".env"), `TELEGRAM_BOT_TOKEN=${WORDED}\n`); }],
  ["the MCP secret folder", () => { mkdirSync(join(dir, "home", ".config", "himmel", "mcp-secrets", "made-up"), { recursive: true }); writeFileSync(join(dir, "home", ".config", "himmel", "mcp-secrets", "made-up", "BITBUCKET_EMAIL"), `${WORDED}\n`); }],
  ["himmel.conf", () => { mkdirSync(join(dir, "home", ".himmel"), { recursive: true }); writeFileSync(join(dir, "home", ".himmel", "himmel.conf"), `TELEGRAM_CHAT_ID=${WORDED}\n`); }],
] as const) {
  test(`a listed secret is masked whatever its name or store: ${where}`, async () => {
    let t = Date.now();
    const b = boot(() => t, { STUB_LEAK: WORDED, BITBUCKET_EMAIL: "" });
    expect(await (await b.preview()).text()).toContain(WORDED);
    place(b);
    t += 6_000;
    const text = await (await b.preview()).text();
    expect(text).toContain("‹redacted›");
    expect(text).not.toContain(WORDED);
  });
}

test("a listed secret held only in the environment is masked whatever its name", async () => {
  const b = boot(undefined, { STUB_LEAK: WORDED, ubuntu_vm_pass: WORDED });
  const text = await (await b.preview()).text();
  expect(text).toContain("‹redacted›");
  expect(text).not.toContain(WORDED);
});

for (const [where, path] of [
  ["the Telegram bridge's .env", [".claude", "channels", "telegram", ".env"]],
  ["a key in the MCP secret folder", [".config", "himmel", "mcp-secrets", "made-up", "BITBUCKET_EMAIL"]],
  ["himmel.conf", [".himmel", "himmel.conf"]],
] as const) {
  test(`${where} that cannot be read gives no answer`, async () => {
    if (process.getuid?.() === 0) return;
    const b = boot(undefined, {}, (d) => {
      mkdirSync(join(d, "home", ...path.slice(0, -1)), { recursive: true });
      writeFileSync(join(d, "home", ...path), "made-up\n", { mode: 0o000 });
      return {};
    });
    const res = await b.get("/api/projects");
    expect(res.status).toBe(503);
    expect(await res.text()).toContain("the secrets read failed");
  });
}

test("an export line keeps the Status page's Jira link address from the first answer on", async () => {
  const address = "https://made-up.example.test";
  const b = boot(undefined, { JIRA_BASE_URL: address }, (d) => {
    writeFileSync(join(d, "root", ".env"), `export JIRA_BASE_URL=${address}\n`);
    return {};
  });
  const res = await b.get("/api/status");
  expect(res.status).toBe(200);
  expect((await res.json() as { jiraBase: string }).jiraBase).toBe(address);
});

test("the Status page keeps its Jira link address from the first answer on", async () => {
  const address = "https://made-up.example.test";
  const b = boot(undefined, { JIRA_BASE_URL: address });
  const res = await b.get("/api/status");
  expect(res.status).toBe(200);
  expect((await res.json() as { jiraBase: string }).jiraBase).toBe(address);
});

test("an MCP secret folder keeps the Status page's Jira link address from the first answer on", async () => {
  const address = "https://made-up.example.test";
  const b = boot(undefined, { JIRA_BASE_URL: address }, (d) => {
    mkdirSync(join(d, "home", ".config", "himmel", "mcp-secrets", "made-up"), { recursive: true });
    writeFileSync(join(d, "home", ".config", "himmel", "mcp-secrets", "made-up", "JIRA_BASE_URL"), `${address}\n`);
    return {};
  });
  const res = await b.get("/api/status");
  expect(res.status).toBe(200);
  expect((await res.json() as { jiraBase: string }).jiraBase).toBe(address);
});

test("the Setup page keeps a Telegram group id readable from the first answer on", async () => {
  const id = "-1001234567890";
  const b = boot(undefined, { TELEGRAM_CHAT_ID: id }, (d) => {
    mkdirSync(join(d, "home", ".himmel"), { recursive: true });
    writeFileSync(join(d, "home", ".himmel", "config.json"), JSON.stringify({ telegram: { chats: { "needs-you": { id: Number(id), state: "reply" } } } }));
    return {};
  });
  const res = await b.get("/api/setup");
  expect(res.status).toBe(200);
  const state = await res.json() as { telegram: { groups: { group: string; id: string }[] } };
  expect(state.telegram.groups.find((g) => g.group === "needs-you")?.id).toBe(id);
});

test("a value stored while the list is reused is masked from the next response after the list expires", async () => {
  let t = Date.now();
  const b = boot(() => t);
  expect(await (await b.preview()).text()).toContain(SECRET);
  b.k.put("FIRECRAWL_API_KEY", SECRET);
  t += 6_000;
  const pt = await (await b.preview()).text();
  expect(pt).toContain("plan: qmd-cadence");
  expect(pt).not.toContain(SECRET);
});

test("a value stored while a slow read is in flight is masked from the next response", async () => {
  let t = Date.now();
  const b = boot(() => t);
  const { previewId } = await (await b.preview()).json() as { previewId: string };
  b.h.slow("1");
  t += 6_000;
  const early = b.preview();
  await until(() => !existsSync(`${b.k.store}.slow`));
  writeFileSync(join(dir, "root", ".env"), `FIRECRAWL_API_KEY=${SECRET}\n`);
  expect((await early).status).toBe(200);
  const ran = await b.run(previewId);
  expect(ran.status).toBe(200);
  const rt = await ran.text();
  expect(rt).toContain("qmd-cadence");
  expect(rt).not.toContain(SECRET);
});

test("a value stored in the keyring is masked in the response of the run that stored it, though the keyring read is slow", async () => {
  const b = boot();
  const { previewId } = await (await b.preview()).json() as { previewId: string };
  b.k.put("FIRECRAWL_API_KEY", SECRET);
  b.h.slow();
  const ran = await b.run(previewId);
  expect(ran.status).toBe(200);
  const rt = await ran.text();
  expect(rt).toContain("qmd-cadence");
  expect(rt).not.toContain(SECRET);
});

test("a hung keyring read ends at the resolver timeout, so a run that waits for a fresh list is refused in time", async () => {
  const b = boot(undefined, { HIMMEL_SECRETS_TIMEOUT_MS: "1000" });
  const { previewId } = await (await b.preview()).json() as { previewId: string };
  b.h.hang();
  const t0 = Date.now();
  const ran = await b.run(previewId);
  expect(ran.status).toBe(503);
  expect(await ran.text()).toContain("the request may have gone through");
  expect(Date.now() - t0).toBeLessThan(8_000);
});

test("HIMMEL_SECRETS_TIMEOUT_MS is taken only as a positive integer up to 2147483647; else the 10 s timeout", async () => {
  const { timeoutMs } = await import("../../lib/resolve-secrets.mjs");
  const of = (v?: string) => timeoutMs(v === undefined ? {} : { HIMMEL_SECRETS_TIMEOUT_MS: v });
  expect([of(), of("-1"), of("0"), of("1.5"), of("abc"), of("Infinity"), of("2147483648")]).toEqual(Array(7).fill(10000));
  expect([of("1000"), of("2147483647")]).toEqual([1000, 2147483647]);
});

test("resolveSecretsAsync serves the same names as resolveSecrets and leaves the event loop running", async () => {
  dir = mkdtempSync(join(tmpdir(), "cfgui-rs-"));
  const k = stubKeyring(dir);
  k.put("FIRECRAWL_API_KEY", SECRET);
  const env = { ...k.env, HIMMEL_SECRETS_KEYRING: "", FIRECRAWL_API_KEY: "" };
  const lib = await import("../../lib/resolve-secrets.mjs");
  const root = join(dir, "root");
  mkdirSync(root);
  const sync = lib.resolveSecrets(root, ["FIRECRAWL_API_KEY", "NOT_HELD"], env);
  let ticks = 0;
  const timer = setInterval(() => { ticks++; }, 5);
  const viaAsync = await (lib as unknown as { resolveSecretsAsync: (r: string, n: string[], e: Record<string, string>) => Promise<Record<string, string>> }).resolveSecretsAsync(root, ["FIRECRAWL_API_KEY", "NOT_HELD"], env);
  clearInterval(timer);
  expect(sync).toEqual({ FIRECRAWL_API_KEY: SECRET });
  expect(viaAsync).toEqual(sync);
  expect(ticks).toBeGreaterThan(0);
});

test("a key store that does not answer in time counts as unread", async () => {
  dir = mkdtempSync(join(tmpdir(), "cfgui-rs-"));
  const k = stubKeyring(dir);
  hangable(k).hang();
  writeFileSync(join(dir, "kbin", "busctl"), '#!/usr/bin/env bash\n[ -e "$KSTUB_STORE.silent" ] && exec sleep 30\necho "b false"\n');
  const lib = await import("../../lib/resolve-secrets.mjs");
  const root = join(dir, "root");
  mkdirSync(root);
  const failures = async (store: string) => {
    const failed: number[] = [];
    await lib.resolveSecretsAsync(root, ["FIRECRAWL_API_KEY"], { ...k.env, KSTUB_STORE: store, HIMMEL_SECRETS_KEYRING: "", FIRECRAWL_API_KEY: "" }, (s: number) => failed.push(s));
    return failed;
  };
  const noSuchName = join(dir, "empty.tsv"), silent = join(dir, "silent.tsv");
  writeFileSync(noSuchName, "");
  writeFileSync(`${silent}.silent`, "");
  writeFileSync(`${silent}.hang`, "");
  expect(await Promise.all([failures(k.store), failures(silent), failures(noSuchName)])).toEqual([[3], [3], []]);
});

function breakLookups(bin: string) {
  for (const tool of ["secret-tool", "security"].filter((t) => existsSync(join(bin, t)))) {
    renameSync(join(bin, tool), join(bin, `${tool}.ok`));
    writeFileSync(join(bin, tool), `#!/usr/bin/env bash\ncase "$1" in lookup|find-generic-password) [ -e "$KSTUB_STORE.broken" ] && { echo "${tool}: the store failed" >&2; exit 1; } ;; esac\nexec "$(dirname "$0")/${tool}.ok" "$@"\n`);
    chmodSync(join(bin, tool), 0o755);
  }
}

test("a lookup that fails counts as unread; a name nobody holds does not, and a value on two lines is served whole", async () => {
  dir = mkdtempSync(join(tmpdir(), "cfgui-rs-"));
  const k = stubKeyring(dir);
  breakLookups(join(dir, "kbin"));
  const lib = await import("../../lib/resolve-secrets.mjs");
  const root = join(dir, "root"), creds = join(dir, "creds");
  mkdirSync(root);
  mkdirSync(creds);
  writeFileSync(join(creds, "FIRECRAWL_API_KEY"), "first\nsecond");
  const failures = async (store: string, extra: Record<string, string> = {}) => {
    const failed: number[] = [];
    await lib.resolveSecretsAsync(root, ["FIRECRAWL_API_KEY"], { ...k.env, KSTUB_STORE: store, HIMMEL_SECRETS_KEYRING: "", FIRECRAWL_API_KEY: "", CREDENTIALS_DIRECTORY: "", ...extra }, (s: number) => failed.push(s));
    return failed;
  };
  const empty = join(dir, "empty.tsv"), broken = join(dir, "broken.tsv");
  writeFileSync(empty, "");
  writeFileSync(broken, "");
  writeFileSync(`${broken}.broken`, "");
  expect(await failures(empty)).toEqual([]);
  expect(await failures(broken)).toEqual([3]);
  expect(await failures(empty, { CREDENTIALS_DIRECTORY: creds })).toEqual([]);
  expect(await lib.resolveSecretsAsync(root, ["FIRECRAWL_API_KEY"], { ...k.env, KSTUB_STORE: empty, HIMMEL_SECRETS_KEYRING: "", FIRECRAWL_API_KEY: "", CREDENTIALS_DIRECTORY: creds })).toEqual({ FIRECRAWL_API_KEY: "first\nsecond" });
  expect(await failures(empty, { FIRECRAWL_API_KEY: "first\nsecond" })).toEqual([]);
  chmodSync(join(creds, "FIRECRAWL_API_KEY"), 0o000);
  if (process.getuid?.() !== 0) expect(await failures(empty, { CREDENTIALS_DIRECTORY: creds })).toEqual([3]);
});

test("the pages wait and say why when a lookup fails", async () => {
  const b = boot(undefined, {}, (d) => {
    breakLookups(join(d, "kbin"));
    return {};
  });
  writeFileSync(`${b.k.store}.broken`, "");
  const refused = await b.get("/api/projects");
  expect(refused.status).toBe(503);
  expect(await refused.text()).toContain("the secrets read failed");
});

test("a locked key store does not block the pages, and every answer says it was not read", async () => {
  let t = Date.now();
  const b = boot(() => t);
  writeFileSync(`${b.k.store}.locked`, "");
  const locked = await b.get("/api/projects");
  expect(locked.status).toBe(200);
  expect(locked.headers.get("x-himmel-key-store")).toBe("unread");
  rmSync(`${b.k.store}.locked`);
  t += 6_000;
  const open = await b.get("/api/projects");
  expect(open.status).toBe(200);
  expect(open.headers.get("x-himmel-key-store")).toBe("read");
});

test("after a locked store, a later read that fails still says the store was not read", async () => {
  let t = Date.now();
  const b = boot(() => t, {}, (d) => {
    breakLookups(join(d, "kbin"));
    return {};
  });
  writeFileSync(`${b.k.store}.locked`, "");
  expect((await b.get("/api/projects")).headers.get("x-himmel-key-store")).toBe("unread");
  rmSync(`${b.k.store}.locked`);
  writeFileSync(`${b.k.store}.broken`, "");
  t += 6_000;
  const failed = await b.get("/api/projects");
  expect(failed.status).toBe(503);
  expect(failed.headers.get("x-himmel-key-store")).toBe("unread");
});

for (const file of ["public/app.js", "agui-web/src/main.tsx"]) {
  test(`${file}: the unread notice stays when a later answer says the store was read`, async () => {
    const src = readFileSync(join(import.meta.dir, "..", file), "utf8");
    const from = src.indexOf("const plainFetch"), to = src.indexOf("\nfunction showNotReady");
    expect(from).toBeGreaterThan(-1);
    expect(to).toBeGreaterThan(from);
    const code = new Bun.Transpiler({ loader: "ts" }).transformSync(src.slice(from, to));
    const shown: { id?: string }[] = [];
    const find = (id: string) => shown.find((el) => el.id === id) ?? null;
    const document = {
      getElementById: find,
      createElement: () => {
        const el = { setAttribute: () => {}, remove: () => { shown.splice(shown.indexOf(el), 1); } } as { id?: string; setAttribute: () => void; remove: () => void };
        return el;
      },
      body: { prepend: (el: { id?: string }) => { shown.unshift(el); } },
    };
    let state = "unread";
    const window = { fetch: async () => new Response("{}", { headers: { "x-himmel-key-store": state } }) };
    new Function("window", "document", "$", code)(window, document, (s: string) => find(s.slice(1)));
    await window.fetch();
    expect(shown.map((el) => el.id)).toEqual(["key-store-unread"]);
    state = "read";
    await window.fetch();
    expect(shown.map((el) => el.id)).toEqual(["key-store-unread"]);
  });
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const until = async (f: () => boolean, ms = 8_000) => { const end = Date.now() + ms; while (!f()) { if (Date.now() > end) throw new Error("until: timed out"); await sleep(25); } };
const GATED_NODE = (out: string) => `const fs = require("fs"), g = process.env.GATE; fs.writeFileSync(g + ".started", "");\nconst t = setInterval(() => { if (!fs.existsSync(g + ".open")) return; clearInterval(t); ${out} }, 25);\n`;
const GATED_SH = (out: string) => `touch "$GATE.started"\nwhile [ ! -e "$GATE.open" ]; do sleep 0.05; done\n${out}\n`;
const script = (name: string, body: string) => { const p = join(dir, name); mkdirSync(join(p, ".."), { recursive: true }); writeFileSync(p, body); chmodSync(p, 0o755); return p; };
const MASK = "‹redacted›";
const storing = (name: string, fn: () => Promise<void>, skip = false) => (skip ? test.skip : test)(name, fn, 30_000);

async function whileStored<T>(b: ReturnType<typeof boot>, start: () => Promise<T>): Promise<T> {
  const { previewId } = await (await b.preview()).json() as { previewId: string };
  const reader = start();
  await until(() => existsSync(`${b.gate}.started`));
  b.k.put("FIRECRAWL_API_KEY", SECRET);
  b.h.slow();
  const ran = b.run(previewId);
  await until(() => !existsSync(`${b.k.store}.slow`));
  writeFileSync(`${b.gate}.open`, "");
  const answer = await reader;
  expect((await ran).status).toBe(200);
  return answer;
}
const masked = async (r: Response) => { expect(r.status).toBe(200); const t = await r.text(); expect(t).toContain(MASK); expect(t).not.toContain(SECRET); };

storing("a feed waiter's answer masks a value stored while its report ran", async () => {
  const feed = () => ({ CONFIG_UI_HIMMELCTL: script("feed-gated.js", `if (process.argv[2] !== "report" || process.argv.includes("--items")) require(${JSON.stringify(join(import.meta.dir, "stub-recorder.js"))});\nelse {\n${GATED_NODE('process.stdout.write(JSON.stringify({ schema: "himmel-config-feed/1", rows: [{ id: "x", title: "t " + process.env.STUB_LEAK }], seq: 1 }) + "\\n");')}}\n`) });
  const b = boot(undefined, {}, feed, { feedWaitMs: 10_000 });
  await masked(await whileStored(b, () => b.get("/api/feed")));
});

storing("the verify doctor's answer masks a value stored while the doctor ran", async () => {
  const doctor = () => ({ HIMMEL_REPORT_DOCTOR: script("doctor-gated.sh", GATED_SH(`echo '{"sev":"WARN","id":"C4","msg":"token '"$STUB_LEAK"' soon","remedy":""}'\necho "Summary: 0 FAIL  1 WARN  0 INFO" >&2\nexit 0`)) });
  const b = boot(undefined, {}, doctor);
  await masked(await whileStored(b, () => b.post("/api/setup/verify")));
});

storing("the stage history's answer masks a value stored while the Jira read ran", async () => {
  const jira = (d: string) => {
    mkdirSync(join(d, "home", ".himmel", "state", "jira-mirror", "HIMMEL"), { recursive: true });
    return { CONFIG_UI_JIRA_CLI: script("jira-gated.js", GATED_NODE('console.log(JSON.stringify([{ created: "2026-10-27T09:00:00.000+0000", author: { displayName: process.env.STUB_LEAK }, items: [{ field: "status", fromString: "To Do", toString: "In Progress" }] }]));')) };
  };
  const b = boot(undefined, {}, jira);
  await masked(await whileStored(b, () => b.get(`/api/roadmap/history?key=${KP}-2`)));
});

storing("the drift refresh's answer masks a value stored while the check ran", async () => {
  const drift = (d: string) => {
    const mirror = join(d, "home", ".himmel", "state", "jira-mirror", "HIMMEL");
    mkdirSync(mirror, { recursive: true });
    const file = join(d, "focus-drift.txt");
    writeFileSync(file, `VERSION-DRIFT ${KP}-6691 Done in v1.1.4, current v1.1.3 | writer=release-manager | fix=jira release request v1.1.3\nsdrift=1:abc\n`);
    return { HIMMEL_FOCUS_DRIFT: file, HIMMEL_JIRA_MIRROR: mirror, CONFIG_UI_DRIFT_CHECK: script("drift-gated.sh", GATED_SH(`echo 'sdrift=1:'"$STUB_LEAK"`)) };
  };
  const b = boot(undefined, {}, drift);
  await masked(await whileStored(b, () => b.post("/api/board/drift-refresh")));
});

storing("the roll-up's answer masks a value stored while its job probe ran", async () => {
  const rollup = (d: string) => {
    const file = join(d, "weekly.jsonl");
    writeFileSync(file, JSON.stringify({ kind: "week", key: SECRET, partial: false, since: "a", until: "b", delta: { merges: null, cost_eq_per_ticket: null, red_main: null }, merges: 10, cost_eq_per_ticket: 100, red_main: 1 }) + "\n");
    script(join("cad", "scripts", "eval", "rollup-cadence.sh"), GATED_SH("echo ARMED"));
    return { WEEKLY_ROLLUP_FILE: file };
  };
  const b = boot(undefined, {}, rollup);
  await masked(await whileStored(b, () => b.get("/api/rollup")));
});

const RUN = "0b6e1c2a-3f4d-4e5f-8a9b-0c1d2e3f4a5b";
const MSG = "msg_01AbCdEfGhIjKlMnOpQrStUvWxYz0123";
async function journalWhileStored(): Promise<string> {
  const lines = readFileSync(join(import.meta.dir, "fixtures", "agui", "happy-path.jsonl"), "utf8").split("\n").filter(Boolean);
  const b = boot(undefined, {}, (d) => {
    mkdirSync(join(d, "home", ".claude", "projects", "-proj"), { recursive: true });
    writeFileSync(join(d, "home", ".claude", "projects", "-proj", `${RUN}.jsonl`), lines.slice(0, 2).join("\n") + "\n");
    return {};
  }, { aguiPollMs: 20, aguiIdleMs: 60_000, aguiMaxMs: 60_000 });
  const res = await b.get(`/api/agui/${RUN}`);
  expect(res.status).toBe(200);
  const reader = res.body!.getReader(), dec = new TextDecoder();
  let text = "";
  const { previewId } = await (await b.preview()).json() as { previewId: string };
  b.k.put("FIRECRAWL_API_KEY", SECRET);
  b.h.slow();
  const ran = b.run(previewId);
  await until(() => !existsSync(`${b.k.store}.slow`));
  appendFileSync(join(dir, "home", ".claude", "projects", "-proj", `${RUN}.jsonl`), lines.slice(2, 4).join("\n").replace("Listing the root.", `Seen ${SECRET} here`).replaceAll("a-text-1", MSG) + "\n");
  const end = Date.now() + 8_000;
  while (!text.includes("Seen ") && Date.now() < end) {
    const n = await Promise.race([reader.read(), sleep(end - Date.now()).then(() => null)]);
    if (!n || n.done) break;
    text += dec.decode(n.value, { stream: true });
  }
  await reader.cancel();
  expect((await ran).status).toBe(200);
  return text;
}

storing("the journal stream masks a chunk written while a stored value is still being read in", async () => {
  const text = await journalWhileStored();
  expect(text).toContain(`Seen ${MASK} here`);
  expect(text).not.toContain(SECRET);
});

storing("an open journal stream keeps a long message id after the list changed", async () => {
  const text = await journalWhileStored();
  expect(text).toContain(`"messageId":"${MSG}"`);
  expect(text).toContain(`Seen ${MASK} here`);
});

storing("the fleet answer keeps a thread id and still masks a value stored while the T3 list was read", async () => {
  const THREAD = "9d2b7c1e-5a3f-4c8d-b6e0-1f2a3b4c5d6e";
  const fleet = (d: string) => ({ CONFIG_UI_T3_THREADS: script("t3-gated.sh", `#!/bin/sh\n${GATED_SH(`printf '{"threads":[{"threadId":"${THREAD}","title":"t %s","state":"running"}],"owned":[]}' "$STUB_LEAK"`)}`) });
  const b = boot(undefined, {}, fleet, { fleetScript: "/bin/true" });
  const t = await (await whileStored(b, () => b.get("/api/agui/fleet"))).text();
  expect(t).toContain(`"threadId":"${THREAD}"`);
  expect(t).toContain(MASK);
  expect(t).not.toContain(SECRET);
});

const enforcesModes = process.getuid?.() !== 0;
storing("a run that fails after it started still invalidates the list: a value its child stored is masked in the next response", async () => {
  const stateDir = (d: string) => join(d, "home", ".himmel", "state", "config-ui");
  const b = boot(undefined, {}, (d) => { mkdirSync(stateDir(d), { recursive: true }); writeFileSync(join(stateDir(d), "actions.jsonl"), ""); return { STUB_RO_DIR: stateDir(d) }; });
  const { previewId } = await (await b.preview()).json() as { previewId: string };
  b.k.put("FIRECRAWL_API_KEY", SECRET);
  try {
    const ran = await b.run(previewId);
    expect(ran.status).toBe(500);
  } finally { chmodSync(stateDir(dir), 0o755); rmSync(join(stateDir(dir), "write.lock"), { force: true }); }
  const next = await (await b.preview()).text();
  expect(next).toContain("plan: qmd-cadence");
  expect(next).not.toContain(SECRET);
}, !enforcesModes);

const CAD_SCRIPT = join("cad", "scripts", "luna", "qmd-cadence.sh");
const GATED_CHILD = ['#!/usr/bin/env bash', '[ "${2:-}" = "--dry-run" ] && exit 0', 'touch "$GATE.started"', 'while [ ! -e "$GATE.open" ]; do sleep 0.05; done', 'exit 0', ''].join("\n");
const leakyFeed = () => ({ CONFIG_UI_HIMMELCTL: script("feed-leak.js", `if (process.argv[2] !== "report" || process.argv.includes("--items")) require(${JSON.stringify(join(import.meta.dir, "stub-recorder.js"))});\nelse process.stdout.write(JSON.stringify({ schema: "himmel-config-feed/1", rows: [{ id: "x", title: "t " + process.env.STUB_LEAK }], seq: 1 }) + "\\n");\n`) });
const BRIEF_WORKER = `${KP}-5968-N2368-agui-fleet-board-2026-10-16`;
const briefDoc = (d: string) => {
  const bucket = join(d, "handovers", "op", "himmel");
  mkdirSync(bucket, { recursive: true });
  writeFileSync(join(bucket, `${BRIEF_WORKER}.md`), `data: a first line\nthe second line holds ${SECRET} here\n`);
  return { HANDOVER_DIR: join(d, "handovers") };
};
async function answerDuringSlowChild(store: boolean, path = "/api/feed"): Promise<string> {
  const b = boot(undefined, {}, (d) => ({ ...leakyFeed(), ...briefDoc(d) }));
  script(CAD_SCRIPT, GATED_CHILD);
  expect((await b.get("/api/projects")).status).toBe(200);
  const { previewId } = await (await b.preview()).json() as { previewId: string };
  const ran = b.run(previewId);
  await until(() => existsSync(`${b.gate}.started`));
  try {
    if (store) b.k.put("FIRECRAWL_API_KEY", SECRET);
    const page = await b.get(path);
    expect(page.status).toBe(200);
    return await page.text();
  } finally {
    writeFileSync(`${b.gate}.open`, "");
    expect((await ran).status).toBe(200);
  }
}
storing("a page answer that ends while a slow child has stored a value masks it", async () => {
  const t = await answerDuringSlowChild(true);
  expect(t).toContain(MASK);
  expect(t).not.toContain(SECRET);
});
storing("a page answer during a child that stores nothing is left as it is", async () => {
  const t = await answerDuringSlowChild(false);
  expect(t).toContain(SECRET);
  expect(t).not.toContain(MASK);
});

storing("a brief that starts with data: has a stored value masked on a line that does not", async () => {
  const text = await answerDuringSlowChild(true, `/api/agui/brief?worker=${BRIEF_WORKER}`);
  expect(text).toContain("a first line");
  expect(text).toContain(MASK);
  expect(text).not.toContain(SECRET);
});

test("an answer to a caller who is not signed in says nothing about the key store", async () => {
  const b = boot();
  const signed = await b.get("/api/projects");
  expect(signed.headers.get("x-himmel-key-store")).toBe("read");
  const origin = new URL(signed.url).origin;
  const open = await fetch(`${origin}/api/login`, { method: "POST", body: "{}", headers: { Origin: origin, "Content-Type": "application/json" } });
  expect(open.headers.get("x-himmel-key-store")).toBeNull();
});

storing("a slow older read does not undo what a newer read said about the key store", async () => {
  let t = Date.now();
  const b = boot(() => t);
  script(CAD_SCRIPT, GATED_CHILD);
  const { previewId } = await (await b.preview()).json() as { previewId: string };
  const ran = b.run(previewId);
  await until(() => existsSync(`${b.gate}.started`));
  t += 6_000;
  const left = `${b.k.store}.left`;
  for (const tool of ["secret-tool", "security"].filter((n) => existsSync(join(dir, "kbin", n)))) {
    const bin = join(dir, "kbin", tool);
    renameSync(bin, `${bin}.now`);
    writeFileSync(bin, `#!/usr/bin/env bash\ncase "$1" in lookup|find-generic-password) n="$(cat "$KSTUB_STORE.left" 2>/dev/null)"; if [ "\${n:-0}" -gt 0 ]; then echo "$((n - 1))" >"$KSTUB_STORE.left"; sleep 5; fi ;; esac\nexec "$(dirname "$0")/${tool}.now" "$@"\n`);
    chmodSync(bin, 0o755);
  }
  writeFileSync(left, "1");
  const older = b.get("/api/projects");
  await until(() => readFileSync(left, "utf8").trim() === "0");
  writeFileSync(`${b.k.store}.locked`, "");
  writeFileSync(`${b.gate}.open`, "");
  expect((await ran).status).toBe(200);
  expect((await older).status).toBe(200);
  expect((await b.get("/api/projects")).headers.get("x-himmel-key-store")).toBe("unread");
});

storing("an answer that began while the store was unread stays unread though a later read succeeds", async () => {
  let t = Date.now();
  const doctor = () => ({ HIMMEL_REPORT_DOCTOR: script("doctor-held.sh", GATED_SH(`echo "Summary: 0 FAIL  0 WARN  0 INFO" >&2\nexit 0`)) });
  const b = boot(() => t, {}, doctor);
  writeFileSync(`${b.k.store}.locked`, "");
  const held = b.post("/api/setup/verify");
  await until(() => existsSync(`${b.gate}.started`));
  rmSync(`${b.k.store}.locked`);
  t += 6_000;
  await b.get("/api/projects");
  await sleep(3_000);
  expect((await b.get("/api/projects")).headers.get("x-himmel-key-store")).toBe("read");
  writeFileSync(`${b.gate}.open`, "");
  expect((await held).headers.get("x-himmel-key-store")).toBe("unread");
});
