import { afterAll, expect, setDefaultTimeout, test } from "bun:test";
import { watch, chmodSync, closeSync, copyFileSync, existsSync, openSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { spawn as nodeSpawn, spawnSync, type ChildProcess } from "node:child_process";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { brakeDerivedState, brakeTelegramLocked, makeSpawn, routeBrake, type BrakeDeps, type BrakeMsg, type SpawnFn, type SpawnResult } from "./brake-route";
import { BASH_BIN } from "./run";
import { brakeClaim } from "./router";
import type { AuditFields } from "./auto-action";

setDefaultTimeout(120_000);
const REPO = join(import.meta.dir, "..", "..");
const OPERATOR = 1001;
const made: string[] = [];
let NS: { pid: number; proc: ChildProcess } | null | undefined;
afterAll(() => { NS?.proc.kill("SIGTERM"); for (const d of made) rmSync(d, { recursive: true, force: true }); });

function hermeticNs(): { pid: number } | null {
  if (NS !== undefined) return NS;
  NS = null;
  if (spawnSync("unshare", ["--user", "--map-root-user", "--pid", "--fork", "--mount-proc", "true"], { stdio: "ignore", timeout: 15_000, killSignal: "SIGKILL" }).status !== 0) return null;
  const proc = nodeSpawn("unshare", ["--user", "--map-root-user", "--pid", "--fork", "--mount-proc", "--kill-child", "sleep", "3600"], { stdio: "ignore" });
  let pid = 0;
  for (let i = 0; i < 50 && !pid; i++) {
    pid = Number(spawnSync("pgrep", ["-P", String(proc.pid)], { encoding: "utf8" }).stdout.trim().split("\n")[0]) || 0;
    if (!pid) Bun.sleepSync(100);
  }
  if (!pid || spawnSync("nsenter", ["-t", String(pid), "-U", "-m", "-p", "--preserve-credentials", "--", "true"], { stdio: "ignore", timeout: 15_000, killSignal: "SIGKILL" }).status !== 0) { proc.kill("SIGTERM"); return null; }
  NS = { pid, proc };
  return NS;
}
const nsArgv = (argv: string[]): string[] => { const ns = hermeticNs(); return ns ? ["nsenter", "-t", String(ns.pid), "-U", "-m", "-p", "--preserve-credentials", "--", ...argv] : argv; };
const skipNoNs = (row: string): boolean => { if (hermeticNs()) return false; console.log(`SKIP hermetic-ns-unavailable ${row}`); return true; };

const GIT_ENV = { GIT_AUTHOR_NAME: "t", GIT_AUTHOR_EMAIL: "t@example.invalid", GIT_COMMITTER_NAME: "t", GIT_COMMITTER_EMAIL: "t@example.invalid", GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_SYSTEM: "/dev/null" };
const COPIES = ["scripts/mission-control/emergency-brake.py", "scripts/lib/brake-gate.sh", "scripts/lib/chokepoint-seam-guard.sh", "scripts/lib/forge.sh", "scripts/lib/prim.sh", "scripts/lib/redact.sh", "scripts/lib/timeout-bin.sh", "scripts/t3/t3-send.sh", "scripts/t3/thread-list.sh"];
const MERGE_FILES = ["scripts/handover/merge-on-green.sh", "scripts/handover/chief-kit/go.sh", "scripts/handover/chief-kit/auto-go.sh", "scripts/handover/chief-kit/go-batch.sh", "scripts/handover/pr-merge.sh", "scripts/handover/merge-fork-pr.sh", "scripts/merge-public-on-green.sh", "scripts/cr/dependabot-go.sh"];

export type Call = { argv: string[]; stdin?: string; timeoutMs: number; maxOutBytes?: number };

class Fx {
  root = mkdtempSync(join(tmpdir(), "brake-route-"));
  home = join(this.root, "home");
  bridge = join(this.root, "bridge");
  ud = join(this.root, "t3");
  stub = join(this.root, "t3stub");
  chk = join(this.root, "checkout");
  cp = join(this.home, ".himmel/state/cp");
  env: NodeJS.ProcessEnv;
  calls: Call[] = [];
  replies: { chat: number; text: string }[] = [];
  audits: AuditFields[] = [];
  now = Date.now();
  access: { allowFrom: string[] } = { allowFrom: [String(OPERATOR), "1002"] };
  botName: string | null = null;
  hook: ((argv: string[], opts: { stdin?: string; timeoutMs: number }) => Promise<SpawnResult | undefined>) | null = null;

  constructor() {
    made.push(this.root);
    for (const d of [this.home, this.bridge, this.ud, this.stub, join(this.root, "bin"), join(this.root, "tmp")]) mkdirSync(d, { recursive: true });
    for (const f of COPIES) { mkdirSync(dirname(join(this.chk, f)), { recursive: true }); copyFileSync(join(REPO, f), join(this.chk, f)); }
    for (const f of MERGE_FILES) { mkdirSync(dirname(join(this.chk, f)), { recursive: true }); writeFileSync(join(this.chk, f), "#!/usr/bin/env bash\nsleep 300 & wait\n"); }
    const t3 = join(this.root, "bin", "t3stub");
    writeFileSync(t3, '#!/bin/sh\ncase "$1 $2" in "thread list") cat "$T3STUB_DIR/threads.json" 2>/dev/null || echo "[]";; esac\nexit 0\n');
    chmodSync(t3, 0o755);
    writeFileSync(join(this.stub, "threads.json"), "[]");
    writeFileSync(join(this.ud, "server-runtime.json"), JSON.stringify({ pid: hermeticNs() ? 1 : process.pid, ownerId: "fx" }));
    const g = (...a: string[]) => spawnSync("git", ["-C", this.chk, ...a], { env: { ...process.env, ...GIT_ENV } });
    g("init", "-q", "-b", "main"); g("add", "-A"); g("commit", "-q", "-m", "fixture");
    this.env = { HOME: this.home, BRIDGE_ROOT: this.bridge, T3_USERDATA: this.ud, CP_STATE_DIR: this.cp, PATH: `${join(this.root, "bin")}:/usr/local/bin:/usr/bin:/bin`, TMPDIR: join(this.root, "tmp"), LC_ALL: "C",
      T3_SEND_BIN: t3, T3STUB_DIR: this.stub, T3_SEND_LEDGER: join(this.root, "ledger.jsonl"), T3_SEND_LOCKDIR: join(this.root, "locks"), T3_SEND_DB: join(this.root, "no.sqlite"), T3_SEND_PROJECT: this.chk, ...GIT_ENV };
  }

  real: SpawnFn = (argv, opts) => makeSpawn(this.env)(nsArgv(argv), opts);
  spawn: SpawnFn = async (argv, opts) => {
    this.calls.push({ argv, stdin: opts.stdin, timeoutMs: opts.timeoutMs, maxOutBytes: opts.maxOutBytes });
    const over = this.hook ? await this.hook(argv, opts) : undefined;
    return over ?? this.real(argv, opts);
  };
  deps = (): BrakeDeps => ({ access: () => this.access, botUsername: () => this.botName, spawn: this.spawn, nowMs: () => this.now, repoRoot: this.chk,
    reply: async (chat, text) => { this.replies.push({ chat, text }); }, audit: async (f) => { this.audits.push(f); } });
  msg = (update_id: number, text: string, over: Partial<BrakeMsg> = {}): BrakeMsg => ({ from: OPERATOR, chat_id: OPERATOR, text, ts: Math.floor(this.now / 1000), update_id, forwarded: false, caption: false, ...over });
  async say(update_id: number, text: string, over: Partial<BrakeMsg> = {}): Promise<string> {
    const m = this.msg(update_id, text, over);
    const claim = brakeClaim(m.text, this.botName);
    if (!claim) throw new Error(`not claimed: ${text}`);
    const before = this.replies.length;
    await routeBrake(this.bridge, m, claim, this.deps());
    return this.replies.slice(before).map((r) => r.text).join("\n");
  }
  codeFrom = (text: string): string => /confirm ([0-9a-f]{8})/.exec(text)![1];
  pending = (): string[] => { try { return readdirSync(join(this.bridge, "brake-pending")).filter((n) => n.endsWith(".json")).sort((x, y) => parseInt(x) - parseInt(y)); } catch { return []; } };
  actions = (verb: string): Call[] => this.calls.filter((c) => c.argv[3] === verb);
  txns = (op?: string): any[] => this.calls.filter((c) => c.argv[3] === "bridge-txn").map((c) => JSON.parse(c.stdin ?? "{}")).filter((o) => !op || o.op === op);
  state = (): string => brakeDerivedState({ HOME: this.home });
  eb = (...args: string[]): SpawnResult & { json: any } => {
    const p = spawnSync("python3", ["-I", join(this.chk, "scripts/mission-control/emergency-brake.py"), ...args], { env: this.env, encoding: "utf8" });
    let json: any = null; try { json = JSON.parse((p.stdout ?? "").trim().split("\n").pop() ?? ""); } catch { json = null; }
    return { code: p.status, stdout: p.stdout ?? "", stderr: p.stderr ?? "", timedOut: false, json };
  };
  pendingDoc = (n: number): any => JSON.parse(readFileSync(join(this.bridge, "brake-pending", `${n}.json`), "utf8"));
  async hardKill(base = 100): Promise<string> {
    const k = await this.say(base, "/kill drill");
    const out = await this.say(base + 1, `/kill confirm ${this.codeFrom(k)}`);
    return out;
  }
  receiptId = (): string => JSON.parse(readFileSync(join(this.cp, "HALT.json"), "utf8")).id;
}
const fx = () => new Fx();

test("TK1: /brake claims the update, then runs soft-halt with the telegram actor and a 30 s bound", async () => {
  const f = fx();
  const reply = await f.say(7, "/brake hold merges now");
  expect(f.calls[0].argv.slice(3, 5)).toEqual(["bridge-txn", "--root"]);
  expect(JSON.parse(f.calls[0].stdin!)).toMatchObject({ op: "claim", update_id: 7 });
  const sh = f.calls[1];
  expect(sh.argv).toEqual(["python3", "-I", join(f.chk, "scripts/mission-control/emergency-brake.py"), "soft-halt", "--source", "telegram", "--actor", `telegram:${OPERATOR}`]);
  expect(JSON.parse(sh.stdin!)).toEqual({ message: "hold merges now", pause_launches: true, hold_merges: true });
  expect(sh.timeoutMs).toBe(30000);
  expect(reply).toMatch(/soft halt brk-1-\d{8}T\d{6}Z-[0-9a-f]{4}/);
  expect(reply).toContain("Tier 1 probes");
  expect(reply).toContain("Not gated:");
  expect(f.state()).toBe("soft:1:1:1");
});

const RID = "brk-1-20261207T120000Z-ab12";
const FORMS: Record<string, string> = { brake: "/brake x", kill: "/kill why", "kill-confirm": "/kill confirm 0a1b2c3d", resume: `/resume ${RID}`, "resume-confirm": "/resume confirm 0a1b2c3d" };
const MALFORMED: Record<string, string> = { brake: "/brake@x y", kill: "/kill confirm", "kill-confirm": "/kill confirm ZZ", resume: "/resume nonsense", "resume-confirm": "/resume confirm" };
const MALFORMED_CONFIRMS = new Set(["kill", "kill-confirm", "resume-confirm"]);

test("TK2: every form x every ineligible variant spawns nothing, audits once, replies only for group, tagged and malformed", async () => {
  const VARIANTS: Record<string, (f: Fx, form: string) => { text: string; over: Partial<BrakeMsg> }> = {
    forwarded: (_f, t) => ({ text: t, over: { forwarded: true } }),
    captioned: (_f, t) => ({ text: t, over: { caption: true } }),
    group: (_f, t) => ({ text: t, over: { chat_id: -100123 } }),
    "second-allowFrom": (_f, t) => ({ text: t, over: { from: 1002, chat_id: 1002 } }),
    "unknown-sender": (_f, t) => ({ text: t, over: { from: 4242, chat_id: 4242 } }),
    old: (f, t) => ({ text: t, over: { ts: Math.floor(f.now / 1000) - 61 } }),
    future: (f, t) => ({ text: t, over: { ts: Math.floor(f.now / 1000) + 6 } }),
    tagged: (_f, t) => ({ text: `model: opus ${t}`, over: {} }),
    malformed: (_f, t) => ({ text: t, over: {} }),
  };
  for (const form of Object.keys(FORMS)) {
    for (const [name, mk] of Object.entries(VARIANTS)) {
      const f = fx();
      f.hook = async (argv, opts) => {
        if (argv[3] !== "bridge-txn") return { code: 0, stdout: "stub", stderr: "", timedOut: false };
        const op = JSON.parse(opts.stdin ?? "{}").op;
        return { code: 0, stdout: JSON.stringify(op === "claim" ? { ok: true, outcome: "claimed" } : { ok: false, outcome: "invalid" }), stderr: "", timedOut: false };
      };
      const { text, over } = mk(f, name === "malformed" ? MALFORMED[form] : FORMS[form]);
      const reply = await f.say(50, text, over);
      const tag = `${form}/${name}`;
      const ops = f.txns().map((o) => o.op);
      if (name === "malformed" && MALFORMED_CONFIRMS.has(form)) {
        expect(ops, tag).toEqual(["claim", "confirm"]);
        expect(f.txns("confirm")[0].malformed, tag).toBe(true);
      } else expect(f.calls.length, tag).toBe(0);
      expect(f.audits.length, tag).toBe(1);
      if (name === "group") expect(reply, tag).toBe("private chat only");
      else if (name === "tagged") expect(reply, tag).toBe("no model tag on brake verbs");
      else if (name === "malformed") expect(reply, tag).toMatch(/^usage:/);
      else expect(reply, tag).toBe("");
    }
  }
});

test("TK3: /kill issues a 0600 pending file bound to the snapshot digest; failures issue no code", async () => {
  const f = fx();
  const reply = await f.say(10, "/kill why");
  const pend = join(f.bridge, "brake-pending", "10.json");
  expect(statSync(pend).mode & 0o777).toBe(0o600);
  const doc = f.pendingDoc(10);
  expect(Object.keys(doc).sort()).toEqual(["chat", "code_sha256", "digest", "issued_boot_id", "issued_uptime_ms", "kind", "reason", "receipt", "update_id", "user", "v"]);
  expect(doc).toMatchObject({ v: 1, update_id: 10, kind: "kill", chat: OPERATOR, user: OPERATOR, reason: "why" });
  expect(f.calls.find((c) => c.argv.includes("snapshot"))!.timeoutMs).toBe(10000);
  const code = f.codeFrom(reply);
  expect(readFileSync(pend, "utf8")).not.toContain(code);
  expect(reply).toContain("designated:");
  expect(reply).toContain("signals:");
  expect(reply).toContain("chief verification:");
  expect(reply).toContain("Not gated:");
  expect(reply).toContain(`/kill confirm ${code} within 60 s`);
  expect(reply).toContain("at-most-once");

  const g = fx();
  g.hook = async (argv) => (argv.includes("snapshot") ? { code: 4, stdout: "", stderr: "BRAKE-ERR LOCK_BUSY", timedOut: false } : undefined);
  expect(await g.say(10, "/kill")).toBe("cannot compute blast; not issued");
  expect(g.pending()).toEqual([]);
  const h = fx();
  h.hook = async (argv, opts) => (argv[3] === "bridge-txn" && JSON.parse(opts.stdin ?? "{}").op === "issue" ? { code: 4, stdout: '{"ok":false,"code":"LOCK_BUSY"}', stderr: "", timedOut: false } : undefined);
  expect(await h.say(10, "/kill")).toBe("busy, retry");
  const i = fx();
  i.hook = async (argv, opts) => (argv[3] === "bridge-txn" && JSON.parse(opts.stdin ?? "{}").op === "issue" ? { code: 3, stdout: '{"ok":false,"code":"COULD_NOT_COMPLETE"}', stderr: "", timedOut: false } : undefined);
  expect(await i.say(10, "/kill")).toBe("could not complete; retry");
  const j = fx();
  mkdirSync(j.bridge, { recursive: true });
  writeFileSync(join(j.bridge, "brake-txn.jsonl"), 'not json\n{"t":"commit","txn":"x"}\n');
  expect(await j.say(10, "/kill")).toBe("brake transaction log unreadable; use the station");
  expect(j.pending()).toEqual([]);
});

test("TK4: the 60 s window is measured on uptime and boot, not the wall clock", async () => {
  const f = fx();
  const shift = (n: number, ms: number, boot?: string) => { const p = join(f.bridge, "brake-pending", `${n}.json`); const d = JSON.parse(readFileSync(p, "utf8")); d.issued_uptime_ms -= ms; if (boot) d.issued_boot_id = boot; writeFileSync(p, JSON.stringify(d)); };
  let c = f.codeFrom(await f.say(10, "/kill a"));
  shift(10, 61000);
  expect(await f.say(11, `/kill confirm ${c}`)).toMatch(/^refused/);
  expect(f.actions("hard-kill").length).toBe(0);
  expect(existsSync(join(f.bridge, "brake-pending", "consumed", "10.json"))).toBe(true);
  c = f.codeFrom(await f.say(12, "/kill b"));
  shift(12, 1000);
  expect(await f.say(13, `/kill confirm ${c}`)).not.toMatch(/^refused/);
  expect(f.actions("hard-kill").length).toBe(1);
  const g = fx();
  c = g.codeFrom(await g.say(10, "/kill a"));
  g.now -= 3600_000;
  expect(await g.say(11, `/kill confirm ${c}`)).not.toMatch(/^refused/);
  expect(g.actions("hard-kill").length).toBe(1);
  const h = fx();
  c = h.codeFrom(await h.say(10, "/kill a"));
  const p = join(h.bridge, "brake-pending", "10.json"); const d = JSON.parse(readFileSync(p, "utf8")); d.issued_boot_id = "other-boot"; writeFileSync(p, JSON.stringify(d));
  expect(await h.say(11, `/kill confirm ${c}`)).toMatch(/^refused/);
  expect(h.actions("hard-kill").length).toBe(0);
});

const consumed = (f: Fx, n: number) => existsSync(join(f.bridge, "brake-pending", "consumed", `${n}.json`));

test("TK5: a wrong code, or an eligible malformed confirm, consumes the code (kill and resume)", async () => {
  for (const verb of ["kill", "resume"] as const) {
    for (const bad of [`/${verb} confirm ffffffff`, `/${verb} confirm ZZ`]) {
      const f = fx();
      const code = f.codeFrom(await f.say(10, verb === "kill" ? "/kill a" : `/resume ${RID}`));
      expect(code).not.toBe("ffffffff");
      const out = await f.say(11, bad);
      expect(out, bad).toMatch(/^(refused|usage)/);
      expect(consumed(f, 10), bad).toBe(true);
      expect(await f.say(12, `/${verb} confirm ${code}`), bad).toBe("refused: no pending code");
      expect(f.actions("hard-kill").length + f.actions("resume").length, bad).toBe(0);
    }
  }
});

test("TK8: refused confirms: nothing issued before it, kind mismatch, another user", async () => {
  const a = fx();
  const ca = a.codeFrom(await a.say(10, "/kill a"));
  expect(await a.say(5, `/kill confirm ${ca}`)).toBe("refused: no pending code");
  expect(a.pending()).toEqual(["10.json"]);
  expect(a.actions("hard-kill").length).toBe(0);
  const b = fx();
  const cb = b.codeFrom(await b.say(10, `/resume ${RID}`));
  expect(await b.say(11, `/kill confirm ${cb}`)).toMatch(/^refused/);
  expect(consumed(b, 10)).toBe(true);
  expect(b.actions("hard-kill").length).toBe(0);
  const c = fx();
  const cc = c.codeFrom(await c.say(10, "/kill a"));
  c.access = { allowFrom: ["1002"] };
  expect(await c.say(11, `/kill confirm ${cc}`, { from: 1002, chat_id: 1002 })).toMatch(/^refused/);
  expect(c.actions("hard-kill").length).toBe(0);
});

test("TK9: a malformed pending file is refused, consumed and starts no action", async () => {
  const mutate: Record<string, (d: any) => string> = {
    "bad json": () => "not json{",
    "wrong type": (d) => JSON.stringify({ ...d, issued_uptime_ms: "soon" }),
    "wrong kind type": (d) => JSON.stringify({ ...d, kind: 7 }),
  };
  for (const [name, fn] of Object.entries(mutate)) {
    const f = fx();
    const code = f.codeFrom(await f.say(10, "/kill a"));
    const p = join(f.bridge, "brake-pending", "10.json");
    writeFileSync(p, fn(JSON.parse(readFileSync(p, "utf8"))));
    const out = await f.say(11, `/kill confirm ${code}`);
    expect(out, name).toMatch(/^(refused|could not complete)/);
    expect(f.actions("hard-kill").length, name).toBe(0);
    if (name !== "wrong type") expect(consumed(f, 10), name).toBe(true);
  }
});

test("TK11: no code reaches an audit line or the transaction log; break-glass is a separate slot; no designate or clear argv", async () => {
  const f = fx();
  mkdirSync(f.bridge, { recursive: true });
  const bg = join(f.bridge, "break-glass-pending.json");
  writeFileSync(bg, '{"keep":"me"}');
  const codes: string[] = [];
  codes.push(f.codeFrom(await f.say(10, "/kill a")));
  await f.say(11, `/kill confirm ${codes[0]}`);
  const out = await f.hardKill(20);
  expect(out.length).toBeGreaterThan(0);
  codes.push(f.codeFrom(await f.say(30, `/resume ${f.receiptId()}`)));
  await f.say(31, `/resume confirm ${codes[1]}`);
  const blob = JSON.stringify(f.audits) + readFileSync(join(f.bridge, "brake-txn.jsonl"), "utf8");
  for (const c of codes) expect(blob).not.toContain(c);
  expect(readFileSync(bg, "utf8")).toBe('{"keep":"me"}');
  const src = readFileSync(join(import.meta.dir, "brake-route.ts"), "utf8");
  expect(src).not.toMatch(/"designate"|"clear"/);
  const g = fx();
  mkdirSync(g.bridge, { recursive: true });
  const before = readFileSync(bg, "utf8");
  const code = g.codeFrom(await g.say(10, "/kill a"));
  writeFileSync(join(g.bridge, "break-glass-pending.json"), before);
  void code;
  expect(g.pending()).toEqual(["10.json"]);
});

test("TK12: hard-kill carries --expect-digest from the pending file; a run past 60 s is reported running and not killed", async () => {
  const f = fx();
  const code = f.codeFrom(await f.say(10, "/kill a"));
  const digest = f.pendingDoc(10).digest;
  await f.say(11, `/kill confirm ${code}`);
  const hk = f.actions("hard-kill")[0];
  expect(hk.argv.slice(3)).toEqual(["hard-kill", "--source", "telegram", "--actor", `telegram:${OPERATOR}`, "--expect-digest", digest]);
  expect(hk.timeoutMs).toBe(60000);
  const g = fx();
  g.hook = async (argv) => (argv[3] === "hard-kill" ? { code: null, stdout: "", stderr: "", timedOut: true } : undefined);
  const c2 = g.codeFrom(await g.say(10, "/kill a"));
  expect(await g.say(11, `/kill confirm ${c2}`)).toMatch(/running/);
  const marker = join(g.root, "still-ran");
  let w: ReturnType<typeof watch> | undefined;
  const appeared = new Promise<void>((resolve) => {
    w = watch(g.root, () => { if (existsSync(marker)) resolve(); });
  });
  try {
    const r = await makeSpawn(process.env)(["sh", "-c", 'sleep 1; echo done > "$1"', "sh", marker], { timeoutMs: 50 });
    expect(r.timedOut).toBe(true);
    await appeared;
    expect(existsSync(marker)).toBe(true);
  } finally {
    w?.close();
  }
});

const readDir = (p: string): string[] => { try { return readdirSync(p).sort(); } catch { return []; } };

test("TK10: a valid /resume confirm mints the token before the resume spawn, relays the five checks, then retires the token", async () => {
  if (skipNoNs("TK10")) return;
  const f = fx();
  await f.hardKill(10);
  expect(f.state()).toBe("hard");
  const rid = f.receiptId();
  let seen: any = null;
  f.hook = async (argv) => {
    if (argv[3] === "resume") seen = { files: readDir(join(f.cp, "brake-auth")), doc: JSON.parse(readFileSync(join(f.cp, "brake-auth", `${rid}.json`), "utf8")) };
    return undefined;
  };
  const code = f.codeFrom(await f.say(30, `/resume ${rid}`));
  const out = await f.say(31, `/resume confirm ${code}`);
  const spawnArgv = f.actions("resume")[0].argv.slice(3);
  expect(seen.files).toEqual([`${rid}.json`]);
  expect(Object.keys(seen.doc).sort()).toEqual(["gen", "issued_boot_id", "issued_uptime_ms", "receipt", "token_id", "update_id", "v"]);
  expect(spawnArgv).toEqual(["resume", "--receipt", rid, "--telegram-token", seen.doc.token_id]);
  expect(out.split("\n").filter((l) => /^check [1-5] /.test(l)).length).toBe(5);
  expect(f.txns("retire")).toEqual([{ op: "retire", receipt: rid, token_id: seen.doc.token_id }]);
  expect(readDir(join(f.cp, "brake-auth"))).toEqual([`${rid}.used-${seen.doc.token_id}`]);
  expect(f.state()).toBe("none");
});

test("TK18: a resume still running past its bound keeps its token (no retire while the child runs)", async () => {
  if (skipNoNs("TK18")) return;
  const f = fx();
  await f.hardKill(10);
  const rid = f.receiptId();
  f.hook = async (argv) => (argv[3] === "resume" ? { code: null, stdout: "", stderr: "", timedOut: true } : undefined);
  const code = f.codeFrom(await f.say(30, `/resume ${rid}`));
  const out = await f.say(31, `/resume confirm ${code}`);
  expect(out).toContain("running");
  expect(f.txns("retire")).toEqual([]);
  expect(readDir(join(f.cp, "brake-auth")).some((n) => n === `${rid}.json`)).toBe(true);
});

test("TK19: a blast text past the reply cap is clipped before the confirm code, never after it", async () => {
  const f = fx();
  const lines = Array.from({ length: 200 }, (_, i) => `process ${i} ${"x".repeat(60)}`);
  f.hook = async (argv) => {
    if (argv[3] === "status") return { code: 0, stdout: JSON.stringify({ lines }), stderr: "", timedOut: false };
    return undefined;
  };
  const out = await f.say(10, "/kill");
  const small = await fx().say(10, "/kill");
  expect(out.length).toBeLessThanOrEqual(3500);
  expect(out).toMatch(/send \/kill confirm [0-9a-f]{8} within 60 s/);
  expect(out.split("\n").pop()).toBe(small.split("\n").pop());
});

test("TK20: a malformed confirm whose transaction fails says so and does not claim the code was consumed", async () => {
  const f = fx();
  f.hook = async (argv, opts) => (argv[3] === "bridge-txn" && JSON.parse(opts.stdin ?? "{}").op === "confirm" ? { code: 4, stdout: '{"ok":false,"code":"LOCK_BUSY"}', stderr: "BRAKE-ERR LOCK_BUSY", timedOut: false } : undefined);
  const out = await f.say(10, "/kill confirm zz");
  expect(out).toContain("busy, retry");
  expect(out).toContain("a pending code may still be valid");
});

test("TK21: /kill reads the blast status before it issues the code, so the 60 s window starts after the slow reads", async () => {
  const f = fx();
  await f.say(10, "/kill");
  const at = (pred: (c: Call) => boolean) => f.calls.findIndex(pred);
  const status = at((c) => c.argv[3] === "status");
  const issue = at((c) => c.argv[3] === "bridge-txn" && JSON.parse(c.stdin ?? "{}").op === "issue");
  expect(status).toBeGreaterThanOrEqual(0);
  expect(issue).toBeGreaterThan(status);
});

test("TK22: the snapshot read is not truncated at the default stdout cap", async () => {
  const f = fx();
  await f.say(10, "/kill");
  expect(f.calls.find((c) => c.argv.includes("snapshot"))!.maxOutBytes).toBe(8 * 1024 * 1024);

  const script = [process.execPath, "-e", "process.stdout.write(JSON.stringify({ pad: \"x\".repeat(200000), digest: \"d\" }))"];
  const capped = await makeSpawn(process.env)(script, { timeoutMs: 10_000 });
  const whole = await makeSpawn(process.env)(script, { timeoutMs: 10_000, maxOutBytes: 8 * 1024 * 1024 });
  expect(() => JSON.parse(capped.stdout.trim())).toThrow();
  expect(JSON.parse(whole.stdout.trim()).digest).toBe("d");
});

test("TK23: an oversized PAUSE sentinel is broken, not read whole; MERGE_FREEZE appearing late is still seen", () => {
  const f = fx();
  expect(f.eb("soft-halt", "--source", "telegram", "--actor", "telegram:1001").code).toBe(0);
  expect(f.state()).toMatch(/^soft/);
  const id = f.receiptId();
  writeFileSync(join(f.cp, "PAUSE"), `${id}\n` + "p".repeat(1 << 20));
  expect(f.state()).toBe("broken");
  writeFileSync(join(f.cp, "PAUSE"), `${id}\n`);
  expect(f.state()).toMatch(/^soft/);
  writeFileSync(join(f.cp, "MERGE_FREEZE"), "x\n");
  expect(f.state()).toBe("broken");
});

const CHILD = `
import { routeBrake, makeSpawn } from ${JSON.stringify(join(import.meta.dir, "brake-route.ts"))};
import { brakeClaim } from ${JSON.stringify(join(import.meta.dir, "router.ts"))};
const cfg = JSON.parse(process.env.CHILD_CFG);
const calls = [];
const real = makeSpawn(cfg.env);
const spawn = (argv, o) => { calls.push(argv.slice(3)); return real(cfg.ns ? ["nsenter", "-t", String(cfg.ns), "-U", "-m", "-p", "--preserve-credentials", "--", ...argv] : argv, o); };
const replies = [];
const msg = { from: 1001, chat_id: 1001, text: cfg.text, ts: Math.floor(Date.now() / 1000), update_id: cfg.update_id, forwarded: false, caption: false };
await routeBrake(cfg.bridge, msg, brakeClaim(cfg.text, null), { access: () => ({ allowFrom: ["1001"] }), botUsername: () => null, spawn, nowMs: () => Date.now(), reply: async (_c, t) => { replies.push(t); }, audit: async () => {}, repoRoot: cfg.chk });
console.log(JSON.stringify({ calls, replies }));
`;
type ChildOut = { calls: string[][]; replies: string[] };
const runChild = (f: Fx, update_id: number, text: string): Promise<ChildOut> => new Promise((resolve, reject) => {
  const cfg = { env: f.env, ns: hermeticNs()?.pid ?? 0, bridge: f.bridge, chk: f.chk, text, update_id };
  const p = nodeSpawn("bun", ["-e", CHILD], { env: { ...process.env, CHILD_CFG: JSON.stringify(cfg) }, stdio: ["ignore", "pipe", "pipe"] });
  let out = "", err = "";
  p.stdout!.on("data", (d) => { out += d; });
  p.stderr!.on("data", (d) => { err += d; });
  p.on("close", (code) => { try { resolve(JSON.parse(out.trim().split("\n").pop()!)); } catch { reject(new Error(`child rc=${code}: ${err.slice(-400)}`)); } });
});
const txnLog = (f: Fx): any[] => readFileSync(join(f.bridge, "brake-txn.jsonl"), "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l));

test("TK6: concurrent consumers: one hard-kill, one resume token, update id decides the selected code, the log is one total order", async () => {
  const a = fx();
  const ca = a.codeFrom(await a.say(10, "/kill a"));
  const outs = await Promise.all([runChild(a, 12, `/kill confirm ${ca}`), runChild(a, 13, `/kill confirm ${ca}`)]);
  expect(outs.flatMap((o) => o.calls).filter((c) => c[0] === "hard-kill").length).toBe(1);
  expect(outs.filter((o) => o.replies.some((r) => /^refused/.test(r))).length).toBe(1);
  expect(a.state()).toBe("hard");

  const b = fx();
  const cb = b.codeFrom(await b.say(10, `/resume ${RID}`));
  const outsB = await Promise.all([runChild(b, 12, `/resume confirm ${cb}`), runChild(b, 13, `/resume confirm ${cb}`)]);
  expect(outsB.flatMap((o) => o.calls).filter((c) => c[0] === "resume").length).toBe(1);
  expect(readDir(join(b.cp, "brake-auth")).filter((n) => n.includes(".stale-") || n.includes(".used-")).length).toBe(1);

  const c = fx();
  const c10 = c.codeFrom(await c.say(10, "/kill a"));
  const c11 = c.codeFrom(await c.say(11, `/resume ${RID}`));
  expect(await c.say(12, `/resume confirm ${c11}`)).not.toBe("");
  expect(c.actions("resume").length).toBe(1);
  expect(await c.say(13, `/kill confirm ${c10}`)).toBe("refused: no pending code");
  expect(existsSync(join(c.bridge, "brake-pending", "superseded", "10.json"))).toBe(true);
  expect(c.actions("hard-kill").length).toBe(0);

  const d = fx();
  const d11 = d.codeFrom(await d.say(11, "/kill a"));
  d.codeFrom(await d.say(9, "/kill late"));
  expect(d.pending()).toEqual(["9.json", "11.json"]);
  expect(await d.say(12, `/kill confirm ${d11}`)).not.toMatch(/^refused/);
  expect(existsSync(join(d.bridge, "brake-pending", "superseded", "9.json"))).toBe(true);
  const log = txnLog(d);
  for (let i = 0; i < log.length; i += 2) {
    expect(log[i].t).toBe("intent");
    expect(log[i + 1]).toMatchObject({ t: "commit", txn: log[i].txn });
  }
  expect(log.filter((r) => r.t === "intent").map((r) => `${r.op}:${r.update_id}`)).toEqual(["claim:11", "issue:11", "claim:9", "issue:9", "claim:12", "confirm:12"]);
});

test("TK7: an update acts once, in the same process or another; an old /brake replayed after a newer /kill is dropped", async () => {
  const f = fx();
  await f.say(5, "/brake first");
  const before = f.calls.length;
  await f.say(5, "/brake first");
  expect(f.calls.length - before).toBe(1);
  expect(f.audits.at(-1)!.result).toBe("replay");
  const other = await runChild(f, 5, "/brake first");
  expect(other.calls.map((c) => c[0])).toEqual(["bridge-txn"]);
  expect(other.replies).toEqual([]);

  const g = fx();
  await g.say(5, "/brake first");
  const code = g.codeFrom(await g.say(6, "/kill a"));
  await g.say(7, `/kill confirm ${code}`);
  const halt = readFileSync(join(g.cp, "HALT.json"), "utf8");
  const pend = readDir(join(g.bridge, "brake-pending"));
  const n = g.actions("soft-halt").length;
  await g.say(5, "/brake first");
  expect(g.actions("soft-halt").length).toBe(n);
  expect(readFileSync(join(g.cp, "HALT.json"), "utf8")).toBe(halt);
  expect(readDir(join(g.bridge, "brake-pending"))).toEqual(pend);
  expect(g.audits.at(-1)!.result).toBe("replay");
});

test("TK15: a crash between claim and action loses the command (at-most-once); a redelivery is a replay", async () => {
  const f = fx();
  f.hook = async (argv) => { if (argv[3] === "soft-halt") throw new Error("crash after claim"); return undefined; };
  await expect(f.say(10, "/brake x")).rejects.toThrow("crash after claim");
  f.hook = null;
  const n = f.calls.length;
  await f.say(10, "/brake x");
  expect(f.calls.length - n).toBe(1);
  expect(f.audits.at(-1)!.result).toBe("replay");
  expect(f.state()).toBe("none");
  expect(readFileSync(join(import.meta.dir, "README.md"), "utf8")).toMatch(/at-most-once/i);
});

test("TK16: the claim floor rises through the route and cannot be lowered by another instance", async () => {
  const f = fx();
  mkdirSync(join(f.bridge, "brake-claims"), { recursive: true });
  for (let i = 1; i <= 1001; i++) writeFileSync(join(f.bridge, "brake-claims", String(i)), "");
  await f.say(2000, "/brake x");
  const floorFile = join(f.bridge, "brake-claims", ".floor");
  const floor = readFileSync(floorFile, "utf8");
  expect(Number(floor.trim())).toBeGreaterThan(400);
  f.now -= 7200_000;
  const n = f.calls.length;
  await f.say(400, "/brake y");
  expect(f.calls.length - n).toBe(1);
  expect(f.audits.at(-1)!.result).toBe("replay");
  const other = await runChild(f, 100, "/brake z");
  expect(other.calls.map((c) => c[0])).toEqual(["bridge-txn"]);
  expect(readFileSync(floorFile, "utf8")).toBe(floor);
});

test("TK17: token lifecycle through the route: rejected then fresh, fresh in progress, ownership", async () => {
  if (skipNoNs("TK17")) return;
  const a = fx();
  await a.hardKill(10);
  const rid = a.receiptId();
  writeFileSync(join(a.chk, ".git", "index.lock"), "");
  let code = a.codeFrom(await a.say(30, `/resume ${rid}`));
  const refused = await a.say(31, `/resume confirm ${code}`);
  expect(refused).toMatch(/REFUSED/);
  expect(a.state()).toBe("hard");
  const staleOne = readDir(join(a.cp, "brake-auth"));
  expect(staleOne.length).toBe(1);
  expect(staleOne[0]).toContain(".stale-");
  rmSync(join(a.chk, ".git", "index.lock"));
  code = a.codeFrom(await a.say(32, `/resume ${rid}`));
  expect(await a.say(33, `/resume confirm ${code}`)).toMatch(/RESUMED/);
  expect(a.actions("resume").length).toBe(2);
  expect(a.state()).toBe("none");

  const b = fx();
  await b.hardKill(10);
  const brid = b.receiptId();
  let enter = 0;
  const gates: (() => void)[] = [];
  const entered: (() => void)[] = [];
  const enteredP = [0, 1].map(() => new Promise<void>((r) => entered.push(r)));
  b.hook = async (argv) => { if (argv[3] === "resume") { entered[enter++](); await new Promise<void>((r) => gates.push(r)); } return undefined; };
  const cA = b.codeFrom(await b.say(40, `/resume ${brid}`));
  const pA = b.say(41, `/resume confirm ${cA}`);
  await enteredP[0];
  const tokenA = readDir(join(b.cp, "brake-auth"));
  expect(tokenA).toEqual([`${brid}.json`]);
  const idA = JSON.parse(readFileSync(join(b.cp, "brake-auth", `${brid}.json`), "utf8")).token_id;
  const cB = b.codeFrom(await b.say(42, `/resume ${brid}`));
  expect(await b.say(43, `/resume confirm ${cB}`)).toBe("refused: resume in progress; retry after 60 s");
  expect(enter).toBe(1);
  expect(JSON.parse(readFileSync(join(b.cp, "brake-auth", `${brid}.json`), "utf8")).token_id).toBe(idA);

  const tp = join(b.cp, "brake-auth", `${brid}.json`);
  const doc = JSON.parse(readFileSync(tp, "utf8")); doc.issued_uptime_ms -= 61000; writeFileSync(tp, JSON.stringify(doc));
  const cB2 = b.codeFrom(await b.say(44, `/resume ${brid}`));
  const pB = b.say(45, `/resume confirm ${cB2}`);
  await enteredP[1];
  const idB = JSON.parse(readFileSync(tp, "utf8")).token_id;
  expect(idB).not.toBe(idA);
  gates[0]();
  await pA;
  expect(txnLog(b).some((r) => r.t === "commit" && r.outcome === "retire-mismatch")).toBe(true);
  expect(JSON.parse(readFileSync(tp, "utf8")).token_id).toBe(idB);
  gates[1]();
  expect(await pB).toMatch(/RESUMED/);
  expect(b.state()).toBe("none");
});

test("TK13: the TypeScript evaluator agrees with the shared corpus, including foreign-uid trees", () => {
  const dir = mkdtempSync(join(tmpdir(), "brake-corpus-"));
  made.push(dir);
  const em = spawnSync(BASH_BIN, [join(REPO, "scripts/lib/test-brake-gate.sh"), "--emit-corpus", dir], { encoding: "utf8", timeout: 60_000, killSignal: "SIGKILL" });
  expect(em.status).toBe(0);
  const FOREIGN: Record<string, string> = { "foreign-halt": "HALT.json", "foreign-pause": "PAUSE", "foreign-hard-sentinel": "PAUSE", "foreign-hard-receipt-pause": "MERGE_FREEZE" };
  const names = readdirSync(dir).sort();
  expect(names.length).toBeGreaterThan(20);
  const foreign: string[] = [];
  for (const n of names) {
    const exp = JSON.parse(readFileSync(join(dir, n, "expected.json"), "utf8"));
    const home = join(dir, n, "home");
    if (FOREIGN[n]) { foreign.push(n); continue; }
    expect(brakeDerivedState({ HOME: home }), n).toBe(exp.state);
    expect(brakeTelegramLocked({ HOME: home }), n).toBe(exp.state === "hard" || exp.state === "broken");
    if (exp.telegram_locked !== undefined) expect(brakeTelegramLocked({ HOME: home }), n).toBe(exp.telegram_locked);
  }
  const code = `import { chownSync } from "node:fs"; import { join } from "node:path"; import { brakeDerivedState } from ${JSON.stringify(join(import.meta.dir, "brake-route.ts"))};
const cfg = JSON.parse(process.env.FOREIGN_CFG); const out = {};
for (const [n, file] of Object.entries(cfg.trees)) { const home = join(cfg.dir, n, "home"); chownSync(join(home, ".himmel/state/cp", file), 1, 1); out[n] = brakeDerivedState({ HOME: home }); }
console.log(JSON.stringify(out));`;
  const outFile = join(dir, "foreign.out");
  const fd = openSync(outFile, "w");
  const r = spawnSync("unshare", ["--user", "--map-root-user", "--map-auto", process.execPath, "-e", code], { stdio: ["ignore", fd, "ignore"], timeout: 20_000, killSignal: "SIGKILL", env: { ...process.env, FOREIGN_CFG: JSON.stringify({ dir, trees: FOREIGN }) } });
  closeSync(fd);
  const line = readFileSync(outFile, "utf8").trim().split("\n").pop() ?? "";
  if (r.status !== 0 || !line.startsWith("{")) { console.log(`SKIP foreign-uid-unavailable TK13 (omitted ${foreign.length})`); return; }
  const got = JSON.parse(line);
  for (const n of foreign) expect(got[n], n).toBe(JSON.parse(readFileSync(join(dir, n, "expected.json"), "utf8")).state);
});

test("PB9: through routeInbound with the real executor: release unlocks the poller; the independent flag is never touched", async () => {
  if (skipNoNs("PB9")) return;
  const { routeInbound } = await import("./poller");
  const { lockdownEnabled } = await import("./lockdown");
  for (const withFlag of [false, true]) {
    const f = fx();
    mkdirSync(f.bridge, { recursive: true });
    const flag = join(f.bridge, "lockdown");
    if (withFlag) writeFileSync(flag, "locked\n");
    const inboundCalls: string[] = [];
    const hook = { botUsername: () => null, route: (m: any, c: any) => routeBrake(f.bridge, m, c, f.deps()) };
    let uid = 500;
    const send = async (text: string) => {
      const before = f.replies.length;
      await routeInbound({ from: OPERATOR, chat_id: OPERATOR, text, ts: Math.floor(f.now / 1000), update_id: uid++, forwarded: false, caption: false } as any, { reply: async () => false }, async (m) => { inboundCalls.push(m.text); }, hook);
      return f.replies.slice(before).map((r) => r.text).join("\n");
    };
    const flagBytes = () => (existsSync(flag) ? readFileSync(flag, "utf8") : null);
    const k = await send("/kill drill");
    await send(`/kill confirm ${f.codeFrom(k)}`);
    expect(brakeTelegramLocked({ HOME: f.home })).toBe(true);
    const rid = f.receiptId();
    writeFileSync(join(f.chk, ".git", "index.lock"), "");
    expect(await send(`/resume confirm ${f.codeFrom(await send(`/resume ${rid}`))}`)).toMatch(/REFUSED/);
    expect(f.state()).toBe("hard");
    expect(brakeTelegramLocked({ HOME: f.home })).toBe(true);
    rmSync(join(f.chk, ".git", "index.lock"));
    expect(await send(`/resume confirm ${f.codeFrom(await send(`/resume ${rid}`))}`)).toMatch(/RESUMED/);
    expect(f.state()).toBe("none");
    expect(brakeTelegramLocked({ HOME: f.home })).toBe(false);
    expect(lockdownEnabled(f.bridge)).toBe(withFlag);
    expect(flagBytes()).toBe(withFlag ? "locked\n" : null);
    expect(inboundCalls).toEqual([]);
  }
});

test("PB11: the poller marker makes the executor tag the Telegram lock observed, and not active once the poller exits", async () => {
  const { writeBrakeAwareMarker } = await import("./poller");
  const f = fx();
  const lockLine = (r: { json: any }): string => (r.json.lines as string[]).find((l) => l.startsWith("Telegram lock:"))!;
  expect(lockLine(f.eb("status", "--json"))).toContain("[not active: no brake-aware poller]");
  expect(await writeBrakeAwareMarker(f.bridge)).toBe(true);
  expect(statSync(join(f.bridge, "brake-aware.json")).mode & 0o777).toBe(0o600);
  expect(lockLine(f.eb("status", "--json"))).toContain(`[observed: poller ${process.pid} is brake-aware; other consumers not verified]`);
  const g = fx();
  const code = `import { writeBrakeAwareMarker } from ${JSON.stringify(join(import.meta.dir, "poller.ts"))}; await writeBrakeAwareMarker(process.env.MARK_ROOT);`;
  const r = spawnSync("bun", ["-e", code], { env: { ...process.env, MARK_ROOT: g.bridge }, encoding: "utf8" });
  expect(r.status).toBe(0);
  expect(existsSync(join(g.bridge, "brake-aware.json"))).toBe(true);
  expect(lockLine(g.eb("status", "--json"))).toContain("[not active: no brake-aware poller]");
});

test("TK14: the route writes no brake state: no fs write call and no brake state path in brake-route.ts", () => {
  const src = readFileSync(join(import.meta.dir, "brake-route.ts"), "utf8");
  expect(src).not.toMatch(/writeFile|appendFile|\brename|unlink|\bmkdir|atomicWrite|\brm\(|copyFile|symlink|\blink\(/);
  expect(src).not.toMatch(/brake-claims|brake-pending|brake-auth|\.floor|brake-txn\.jsonl/);
  expect(src).toContain('"bridge-txn"');
  const f = fx();
  void f;
});
