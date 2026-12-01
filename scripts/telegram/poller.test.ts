import { afterEach, beforeEach, expect, test } from "bun:test";
import { mkdtempSync, mkdirSync, writeFileSync, readdirSync, readFileSync, appendFileSync, existsSync, statSync, rmSync, readlinkSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { readNewLines, readMeta, writeMeta, ensureSession, appendLine, sessionDir } from "./bus";
import type { BridgeSpawn, PermissionMode } from "./run";
import { ingestUpdates, repairThenIngest, loadOffset, handleInbound, handleAutoCommand, replyViaOutbox, sendFileViaOutbox, runAndSettle, reconcile, flushOutboxes, isRetryDue, peekPending, commitPending, makeRunFn, makeAllow, makeDispatcher, makeFetchVoice, sweepStuckRunning, signalTyping, guarded, deliverAllPending, sweepAttachments, resolveRetentionMs, noticeText, parseBridgeEnv, loadBridgeEnv, bridgeEnvOrigin, makeRestart, makeBurstCoalescer, intervalEnvMs, windowEnvMs, handleBatch, ingestBatch, getUpdatesBackoffMs, shouldAlertOutage, OUTAGE_ALERT_AFTER_MS, parseModelTag, hasReadOnlyFloor, mentionsBot, loadPluginProfilesModule, inboundToDelivered, flushMonitor, startFlushTimers, startMonitoringCheck, monitorDownAfterMs, makeMonitorSend, checkMonitoring, type FetchImageFn } from "./poller";
import { readFile, writeFile, mkdir, utimes } from "node:fs/promises";
import { GROUP_ANONYMOUS_BOT_ID, isAllowed, isOperatorIdentity, vaultForChat } from "./gate";
import { describeEnabledOps, KNOWN_OPS } from "./auto-action";
import type { TriageVerdict } from "./triage";
import { makeConfigRestoreGate } from "./config-restore-route";

// sessions are keyed by ticket id; the message text must open with the same key as the session it targets
const k = (n: number) => `HIMMEL-${n}`;

const root = () => mkdtempSync(join(tmpdir(), "poller-"));
const allowAll = () => true;
const spawnHighTriage = async (): Promise<TriageVerdict> => "spawn-high";

// The triage gate is skipped entirely when TELEGRAM_TRIAGE=off, and that is a
// real User env var on the operator's box while a triage incident is mitigated.
// Inherited, it made every triage test below silently pass-through
// and still report green. Clear it so the suite tests the code, not the host.
// beforeEACH, not beforeAll (panel CR codex-1): the kill switch is exactly the
// kind of state a test sets and could fail to restore, and a once-per-file clear
// would let that leak forward and silently disable triage for every later test,
// re-creating the false-green this guard exists to prevent. Per-test is cheap.
beforeEach(() => { delete process.env.TELEGRAM_TRIAGE; });
// No row reads the station's own telegram.bridgeLegacyChats: makeRunFn's default legacyFor sees an empty himmel dir.
const priorConfDir = process.env.HIMMEL_CONFIG_DIR;
let confDir = "";
beforeEach(() => { confDir = mkdtempSync(join(tmpdir(), "poller-conf-")); process.env.HIMMEL_CONFIG_DIR = confDir; });
afterEach(() => {
  rmSync(confDir, { recursive: true, force: true });
  if (priorConfDir === undefined) delete process.env.HIMMEL_CONFIG_DIR; else process.env.HIMMEL_CONFIG_DIR = priorConfDir;
});

// --- retry cap + run.log ---

const freshMeta = (chat_id: number) => ({ chat_id, status: "idle" as const, last_run_pid: null, last_run_at: null, task_name: null, retry_at: null });

test("retry cap: after maxRetries consecutive failures the session parks as failed, giveup notified once, no further spawns", async () => {
  const r = root(); await ensureSession(r, "S");
  await writeMeta(r, "S", freshMeta(9));
  await appendLine(join(sessionDir(r, "S"), "inbox.jsonl"), JSON.stringify({ text: "ship it" }));
  let spawns = 0;
  const failing = async () => { spawns++; return { code: 1, capped: false, pid: 1 }; };
  const notices: string[] = [];
  const notify = async (_s: string, _r: string, kind: string) => { notices.push(kind); };
  const runFn = makeRunFn(r, "/repo", failing, 5000, notify, 3);
  await runFn("S"); await runFn("S"); await runFn("S");        // 3 failures = cap
  expect((await readMeta(r, "S"))?.status).toBe("failed");
  expect((await readMeta(r, "S"))?.fail_count).toBe(3);
  await runFn("S");                                            // parked → no spawn
  expect(spawns).toBe(3);
  expect(notices.filter((k) => k === "giveup").length).toBe(1);
  expect(notices.filter((k) => k === "transient").length).toBe(1);   // capped:false → transient, not cap (HIMMEL: first failure of the episode)
  expect((await peekPending(r, "S")).count).toBe(1);           // message preserved, not lost
});

test("content-filter block: parks failed on the FIRST failure (no retry climb), notifies kind 'blocked'", async () => {
  // A content-filter block is deterministic, every retry replays the same blocked
  // output. So it must park IMMEDIATELY as "failed" (not climb MAX_RETRIES under the
  // "capped" mislabel) and surface an accurate "blocked" notice, not "backoff".
  const r = root(); await ensureSession(r, "S");
  await writeMeta(r, "S", freshMeta(9));
  await appendLine(join(sessionDir(r, "S"), "inbox.jsonl"), JSON.stringify({ text: "trips the filter" }));
  let spawns = 0;
  const blockedRun = async () => { spawns++; return { code: 1, capped: false, blocked: true, pid: 1 }; };
  const notices: string[] = [];
  const notify = async (_s: string, _r: string, kind: string) => { notices.push(kind); };
  const runFn = makeRunFn(r, "/repo", blockedRun, 5000, notify, 3);
  await runFn("S");
  const m = await readMeta(r, "S");
  expect(m?.status).toBe("failed");                    // parked immediately, not "capped"
  expect(m?.fail_count ?? null).toBe(null);            // no retry climb
  expect(m?.retry_at).toBe(null);                      // no pointless backoff retry
  expect(spawns).toBe(1);                              // exactly ONE run, no 3× retry loop
  expect(notices).toEqual(["blocked"]);                // accurate notice, not "backoff"/"giveup"
  expect((await peekPending(r, "S")).count).toBe(1);   // message preserved (un-parkable by a new message)
});

test("content-filter block takes precedence over a simultaneous cap (blocked wins, parks failed not capped)", async () => {
  // Load-bearing ordering guard: if a run is BOTH capped and blocked, the deterministic
  // block must win, park failed immediately, NOT climb the capped/retry path. A future
  // reorder that let "capped" win would silently regress to the 3×-retry loop this fixes.
  const r = root(); await ensureSession(r, "S");
  await writeMeta(r, "S", freshMeta(9));
  await appendLine(join(sessionDir(r, "S"), "inbox.jsonl"), JSON.stringify({ text: "both flags set" }));
  let spawns = 0;
  const bothRun = async () => { spawns++; return { code: 1, capped: true, blocked: true, pid: 1 }; };
  const notices: string[] = [];
  const notify = async (_s: string, _r: string, kind: string) => { notices.push(kind); };
  await makeRunFn(r, "/repo", bothRun, 5000, notify, 3)("S");
  const m = await readMeta(r, "S");
  expect(m?.status).toBe("failed");        // blocked branch wins over the cap branch
  expect(m?.retry_at).toBe(null);          // not the capped back-off
  expect(spawns).toBe(1);                  // one run, no retry climb
  expect(notices).toEqual(["blocked"]);    // not "backoff"
});

test("transient non-zero exit (e.g. 529 Overloaded) notifies 'transient' not 'cap', and still backs off + retries", async () => {
  // Regression guard for the 529-mislabeled-as-cap bug: a run that exits non-zero
  // WITHOUT a genuine cap sentinel (capped:false) must surface the transient notice,
  // never the usage-cap one, while still backing off (status=capped is the shared
  // generic back-off state) and re-peeking the still-uncommitted pending.
  const r = root(); await ensureSession(r, "S");
  await writeMeta(r, "S", freshMeta(9));
  await appendLine(join(sessionDir(r, "S"), "inbox.jsonl"), JSON.stringify({ text: "5 X links" }));
  const overloaded = async () => ({ code: 1, capped: false, blocked: false, pid: 1, tail: "API Error: 529 Overloaded" });
  const notices: Array<[string, string]> = [];
  const notify = async (_s: string, retryAt: string, kind: string) => { notices.push([kind, retryAt]); };
  const runFn = makeRunFn(r, "/repo", overloaded, 5000, notify, 3);
  await runFn("S");
  const m = await readMeta(r, "S");
  expect(notices.map((n) => n[0])).toEqual(["transient"]);   // honest label, NOT "cap"
  expect(notices[0][1]).toBeTruthy();              // carries retry_at so the notice renders a real time
  expect(m?.status).toBe("capped");                // shared back-off state retained
  expect(m?.retry_at).toBeTruthy();                // retry scheduled
  expect(m?.fail_count).toBe(1);                   // counted toward the cap
  expect((await peekPending(r, "S")).count).toBe(1);   // pending preserved, re-peekable
});

test("noticeText: cap vs transient strings are honest (529 must not read as a usage cap)", () => {
  // The literal point of this test, assert the operator-facing wording, not just
  // the kind token. A future edit that swapped the two arms or dropped the disclaimer
  // would otherwise ship green.
  const cap = noticeText("cap", "01:49 UTC", 3);
  expect(cap).toContain("usage cap");
  expect(cap).not.toContain("NOT a usage cap");
  expect(cap).toContain("01:49 UTC");              // renders the retry time

  const transient = noticeText("transient", "01:49 UTC", 3);
  expect(transient).toContain("NOT a usage cap");  // the honest disclaimer
  expect(transient).toContain("transiently");
  expect(transient).toContain("01:49 UTC");

  expect(noticeText("giveup", "", 3)).toContain("gave up after 3 failed runs");
  expect(noticeText("blocked", "", 3)).toContain("content-filter policy");
});

test("genuine cap (capped:true) notifies 'cap'", async () => {
  const r = root(); await ensureSession(r, "S");
  await writeMeta(r, "S", freshMeta(9));
  await appendLine(join(sessionDir(r, "S"), "inbox.jsonl"), JSON.stringify({ text: "a" }));
  const cappedRun = async () => ({ code: 1, capped: true, pid: 1 });
  const notices: string[] = [];
  const notify = async (_s: string, _r: string, kind: string) => { notices.push(kind); };
  await makeRunFn(r, "/repo", cappedRun, 5000, notify, 3)("S");
  expect(notices).toEqual(["cap"]);                // genuine cap keeps the cap wording
});

test("retry cap: a message arriving DURING the final failing run prevents the park (no stranding)", async () => {
  const r = root(); await ensureSession(r, "S");
  await writeMeta(r, "S", { ...freshMeta(9), fail_count: 2 });
  await appendLine(join(sessionDir(r, "S"), "inbox.jsonl"), JSON.stringify({ text: "old" }));
  const failingWithArrival = async () => {
    await appendLine(join(sessionDir(r, "S"), "inbox.jsonl"), JSON.stringify({ text: "retry please (mid-run)" }));
    return { code: 1, capped: false, pid: 1 };
  };
  await makeRunFn(r, "/repo", failingWithArrival, 5000, undefined, 3)("S");   // would be the 3rd failure
  const m = await readMeta(r, "S");
  expect(m?.status).toBe("idle");              // NOT parked, new arrival un-parks
  expect(m?.fail_count ?? 0).toBe(0);
  expect((await peekPending(r, "S")).count).toBe(2);   // both messages re-runnable
});

test("a member follow-up arriving during a ticket session's final failing run keeps it parked as failed", async () => {
  const r = root(); const sd = sessionDir(r, "HIMMEL-7");
  await ensureSession(r, "HIMMEL-7");
  await writeMeta(r, "HIMMEL-7", { ...freshMeta(-50), fail_count: 2 });
  await appendLine(join(sd, "inbox.jsonl"), JSON.stringify({ text: "go", operator: true }));
  const failingWithMemberArrival = async () => {
    await appendLine(join(sd, "inbox.jsonl"), JSON.stringify({ text: "member nudge" }));
    return { code: 1, capped: false, pid: 1 };
  };
  await makeRunFn(r, "/repo", failingWithMemberArrival, 5000, undefined, 3)("HIMMEL-7");
  expect((await readMeta(r, "HIMMEL-7"))?.status).toBe("failed");
});

test("operator stop landing during pre-spawn setup also drops lines queued since the turn began", async () => {
  const r = root(); const sd = sessionDir(r, "HIMMEL-7");
  await ensureSession(r, "HIMMEL-7");
  await writeMeta(r, "HIMMEL-7", freshMeta(-50));
  await appendLine(join(sd, "inbox.jsonl"), JSON.stringify({ text: "go", operator: true }));
  const vaultFor = () => {                                      // runs after the turn's pending snapshot, before the spawn
    appendFileSync(join(sd, "inbox.jsonl"), JSON.stringify({ text: "late", operator: true }) + "\n");
    appendFileSync(join(sd, "stop"), "42\n");
    return null;
  };
  let spawns = 0;
  await makeRunFn(r, "/repo", async () => { spawns++; return { code: 0, capped: false, pid: 1 }; }, 5000, undefined, undefined, vaultFor)("HIMMEL-7");
  expect(spawns).toBe(0);
  expect((await peekPending(r, "HIMMEL-7")).count).toBe(0);
});

test("operator stop on an already-failed ticket session is consumed and cannot eat the retry", async () => {
  const r = root(); const sd = sessionDir(r, "HIMMEL-7");
  await ensureSession(r, "HIMMEL-7");
  await writeMeta(r, "HIMMEL-7", { ...freshMeta(-50), status: "failed", fail_count: 3 });
  await appendLine(join(sd, "inbox.jsonl"), JSON.stringify({ text: "old", operator: true }));
  await appendLine(join(sd, "stop"), "42");
  let spawns = 0;
  const runFn = makeRunFn(r, "/repo", async () => { spawns++; return { code: 0, capped: false, pid: 1 }; }, 5000);
  await runFn("HIMMEL-7");
  expect(readdirSync(sd)).not.toContain("stop");
  expect((await peekPending(r, "HIMMEL-7")).count).toBe(0);
  await writeMeta(r, "HIMMEL-7", freshMeta(-50));               // the operator's retry un-parks
  await appendLine(join(sd, "inbox.jsonl"), JSON.stringify({ text: "retry", operator: true }));
  await runFn("HIMMEL-7");
  expect(spawns).toBe(1);
});

test("retry cap: a clean run resets fail_count", async () => {
  const r = root(); await ensureSession(r, "S");
  await writeMeta(r, "S", freshMeta(9));
  await appendLine(join(sessionDir(r, "S"), "inbox.jsonl"), JSON.stringify({ text: "a" }));
  let mode: "fail" | "ok" = "fail";
  const runImpl = async () => mode === "fail" ? { code: 1, capped: false, pid: 1 } : { code: 0, capped: false, pid: 1 };
  const runFn = makeRunFn(r, "/repo", runImpl, 5000, undefined, 3);
  await runFn("S"); await runFn("S");                          // 2 failures
  expect((await readMeta(r, "S"))?.fail_count).toBe(2);
  mode = "ok";
  await runFn("S");                                            // clean → reset
  expect((await readMeta(r, "S"))?.fail_count ?? 0).toBe(0);
});

test("retry cap: a NEW operator message un-parks a failed session", async () => {
  const r = root(); const ran: string[] = [];
  await ensureSession(r, "__chat__");
  await writeMeta(r, "__chat__", { ...freshMeta(7), status: "failed", fail_count: 3 });
  await handleInbound(r, { from: 1, chat_id: 7, text: "try again" }, async (s) => { ran.push(s); });
  expect(ran).toEqual(["__chat__"]);                           // re-dispatched
  const m = await readMeta(r, "__chat__");
  expect(m?.status).not.toBe("failed");
  expect(m?.fail_count ?? 0).toBe(0);
});

test("deliverAllPending skips failed sessions (no auto-retry loop)", async () => {
  const r = root();
  await ensureSession(r, "DEAD");
  await writeMeta(r, "DEAD", { ...freshMeta(1), status: "failed", fail_count: 3 });
  await appendLine(join(sessionDir(r, "DEAD"), "inbox.jsonl"), JSON.stringify({ text: "x" }));
  const ran: string[] = [];
  await deliverAllPending(r, async (s) => { ran.push(s); }, new Date(), async () => ["DEAD"]);
  expect(ran).toEqual([]);
});

test("run.log: each settle persists the run's output tail; hung run writes a placeholder — HIMMEL-262", async () => {
  const r = root(); await ensureSession(r, "S");
  await writeMeta(r, "S", freshMeta(9));
  await appendLine(join(sessionDir(r, "S"), "inbox.jsonl"), JSON.stringify({ text: "a" }));
  const okRun = async () => ({ code: 0, capped: false, pid: 1, tail: "hello from claude" });
  await makeRunFn(r, "/repo", okRun, 5000)("S");
  const log1 = await readFile(join(sessionDir(r, "S"), "run.log"), "utf8");
  expect(log1).toContain("hello from claude");
  expect(log1).toContain("code=0");
  await appendLine(join(sessionDir(r, "S"), "inbox.jsonl"), JSON.stringify({ text: "b" }));
  const hung = () => new Promise<any>(() => {});
  await makeRunFn(r, "/repo", hung, 50)("S");                  // deadline fires
  const log2 = await readFile(join(sessionDir(r, "S"), "run.log"), "utf8");
  expect(log2).toContain("no output captured");
  expect(log2).toContain("code=-1");
});

// --- backoff notice + typing signal ---

test("backoff notice: one notify per backoff episode; success resets; next cap notifies again", async () => {
  const r = root(); await ensureSession(r, "S");
  await writeMeta(r, "S", { chat_id: 9, status: "idle", last_run_pid: null, last_run_at: null, task_name: null, retry_at: null });
  const notices: Array<[string, string]> = [];
  const notify = async (session: string, retryAt: string) => { notices.push([session, retryAt]); };
  let mode: "cap" | "ok" = "cap";
  const runImpl = async () => mode === "cap" ? { code: 1, capped: true, pid: 1 } : { code: 0, capped: false, pid: 1 };
  const runFn = makeRunFn(r, "/repo", runImpl, 5000, notify);
  await appendLine(join(sessionDir(r, "S"), "inbox.jsonl"), JSON.stringify({ text: "a" }));
  await runFn("S");                      // capped → notice #1
  await runFn("S");                      // still capped, same episode → NO new notice
  expect(notices.length).toBe(1);
  expect(notices[0][0]).toBe("S");
  expect(notices[0][1]).toBeTruthy();    // carries retry_at
  mode = "ok";
  await runFn("S");                      // clean run → episode resets
  mode = "cap";
  await appendLine(join(sessionDir(r, "S"), "inbox.jsonl"), JSON.stringify({ text: "b" }));
  await runFn("S");                      // new episode → notice #2
  expect(notices.length).toBe(2);
});

test("backoff notice: a notify that throws does not break the settle", async () => {
  const r = root(); await ensureSession(r, "S");
  await writeMeta(r, "S", { chat_id: 9, status: "idle", last_run_pid: null, last_run_at: null, task_name: null, retry_at: null });
  const badNotify = async () => { throw new Error("telegram down"); };
  const runFn = makeRunFn(r, "/repo", async () => ({ code: 1, capped: true, pid: 1 }), 5000, badNotify);
  await appendLine(join(sessionDir(r, "S"), "inbox.jsonl"), JSON.stringify({ text: "a" }));
  await runFn("S");                      // must not throw
  expect((await readMeta(r, "S"))?.status).toBe("capped");   // settle landed despite notify failure
});

test("signalTyping: fires action with chat_id for in-flight sessions only", async () => {
  const r = root();
  await ensureSession(r, "BUSY");
  await writeMeta(r, "BUSY", { chat_id: -50, status: "running", last_run_pid: null, last_run_at: null, task_name: null, retry_at: null });
  await ensureSession(r, "IDLE");
  await writeMeta(r, "IDLE", { chat_id: 7, status: "idle", last_run_pid: null, last_run_at: null, task_name: null, retry_at: null });
  const typed: number[] = [];
  await signalTyping(r, (s) => s === "BUSY", async () => ["BUSY", "IDLE"], async (chat) => { typed.push(chat); });
  expect(typed).toEqual([-50]);
});

// --- concurrent per-session dispatch + watchdog ---

test("dispatcher: same-session overlap dropped; re-dispatch after completion runs again", async () => {
  let started = 0; let resolveRun!: () => void;
  const runFn = (_s: string) => { started++; return new Promise<void>((res) => { resolveRun = res; }); };
  const d = makeDispatcher(runFn, 4);
  await d("A");                       // starts (in flight)
  await d("A");                       // overlap → dropped
  expect(started).toBe(1);
  resolveRun();
  for (let i = 0; i < 5; i++) await Promise.resolve();   // flush finally
  expect(d.inFlightCount()).toBe(0);
  await d("A");                       // re-dispatch after completion
  expect(started).toBe(2);
  resolveRun();
});

test("dispatcher: returns without awaiting the run (poller loop is not blocked)", async () => {
  let resolveRun!: () => void;
  const runFn = (_s: string) => new Promise<void>((res) => { resolveRun = res; });
  const d = makeDispatcher(runFn, 4);
  let returned = false;
  await d("SLOW").then(() => { returned = true; });
  expect(returned).toBe(true);        // dispatch resolved while the run is still in flight
  expect(d.isInFlight("SLOW")).toBe(true);
  resolveRun();
});

test("dispatcher: concurrency cap defers extra sessions; freed slot admits them", async () => {
  const resolvers: Record<string, () => void> = {};
  const runFn = (s: string) => new Promise<void>((res) => { resolvers[s] = res; });
  const d = makeDispatcher(runFn, 2);
  await d("A"); await d("B");
  await d("C");                       // over cap → deferred (no-op this tick)
  expect(d.inFlightCount()).toBe(2);
  expect(d.isInFlight("C")).toBe(false);
  resolvers["A"]();
  for (let i = 0; i < 5; i++) await Promise.resolve();
  await d("C");                       // next tick picks it up
  expect(d.isInFlight("C")).toBe(true);
  resolvers["B"](); resolvers["C"]();
});

// The cap was the one env read in this file still on the raw Number() pattern
// everything else was hardened away from. Both malformed shapes fail badly and
// in OPPOSITE directions: "" is 0, which stalls the bridge outright (every
// dispatch defers, the coalescer re-holds, deliverAllPending skips held
// sessions), while a typo is NaN, and `inFlight.size >= NaN` is always false,
// the cap silently disappears and unbounded runs go out in parallel.
test("dispatcher cap: malformed TELEGRAM_MAX_CONCURRENT_RUNS falls back to 2, never 0 or unbounded", async () => {
  const prev = process.env.TELEGRAM_MAX_CONCURRENT_RUNS;
  // Effective cap is observed, not asserted on an internal: fill it and see
  // where dispatch starts refusing.
  const effectiveCap = async (): Promise<number> => {
    const resolvers: Record<string, () => void> = {};
    const d = makeDispatcher((s: string) => new Promise<void>((res) => { resolvers[s] = res; }));
    let admitted = 0;
    for (let i = 0; i < 12; i++) if (await d("S" + i) === true) admitted++;
    Object.values(resolvers).forEach((r) => r());
    return admitted;
  };
  try {
    // The over-large shapes matter as much as the empty/NaN ones: Number("1e6")
    // is 1000000 and IS an integer, so a plain isInteger check would hand back
    // an effectively unbounded cap, the same failure as NaN, reached from the
    // other end. "65" is one past the ceiling; "0x10"/"+5" are non-decimal
    // shapes a lenient Number() would also accept.
    for (const bad of ["", "   ", "abc", "0", "-1", "2.5", "NaN",
                       "1e6", "999999999999", "65", "0x10", "+5"]) {
      process.env.TELEGRAM_MAX_CONCURRENT_RUNS = bad;
      expect(await effectiveCap()).toBe(2);          // default, not 0 (stall), not 12 (uncapped)
    }
    delete process.env.TELEGRAM_MAX_CONCURRENT_RUNS;
    expect(await effectiveCap()).toBe(2);            // absent -> default
    process.env.TELEGRAM_MAX_CONCURRENT_RUNS = "5";
    expect(await effectiveCap()).toBe(5);            // a valid value is still honoured
    process.env.TELEGRAM_MAX_CONCURRENT_RUNS = " 6 ";
    expect(await effectiveCap()).toBe(6);            // surrounding whitespace is not a typo
    process.env.TELEGRAM_MAX_CONCURRENT_RUNS = "64";
    expect(await effectiveCap()).toBe(12);           // at the ceiling: honoured, admits all 12 offered
  } finally {
    if (prev === undefined) delete process.env.TELEGRAM_MAX_CONCURRENT_RUNS;
    else process.env.TELEGRAM_MAX_CONCURRENT_RUNS = prev;
  }
});

test("dispatcher: a rejected run clears in-flight (no permanent wedge)", async () => {
  const runFn = (_s: string) => Promise.reject(new Error("boom"));
  const d = makeDispatcher(runFn, 4);
  await d("A");
  for (let i = 0; i < 5; i++) await Promise.resolve();
  expect(d.inFlightCount()).toBe(0);
  let ran = false;
  await makeDispatcher(async () => { ran = true; }, 4)("A");
  expect(ran).toBe(true);
});

test("makeRunFn: a HUNG runImpl settles capped at the deadline instead of sticking running", async () => {
  const r = root(); await ensureSession(r, "HUNG");
  await writeMeta(r, "HUNG", { chat_id: 5, status: "idle", last_run_pid: null, last_run_at: null, task_name: null, retry_at: null });
  await appendLine(join(sessionDir(r, "HUNG"), "inbox.jsonl"), JSON.stringify({ text: "hi" }));
  const hungRun = () => new Promise<{ code: number; capped: boolean; pid: number }>(() => {});   // never resolves
  await makeRunFn(r, "/repo", hungRun, 50)("HUNG");        // 50ms deadline
  const m = await readMeta(r, "HUNG");
  expect(m?.status).toBe("capped");                        // settled, not stuck running
  expect(m?.retry_at).toBeTruthy();
  expect((await peekPending(r, "HUNG")).count).toBe(1);    // message preserved for retry
});

test("makeRunFn: a THROWING runImpl settles capped (settle is not skipped on reject)", async () => {
  const r = root(); await ensureSession(r, "THROW");
  await writeMeta(r, "THROW", { chat_id: 5, status: "idle", last_run_pid: null, last_run_at: null, task_name: null, retry_at: null });
  await appendLine(join(sessionDir(r, "THROW"), "inbox.jsonl"), JSON.stringify({ text: "hi" }));
  const throwingRun = () => Promise.reject(new Error("spawn failed"));
  await makeRunFn(r, "/repo", throwingRun, 5000)("THROW");
  const m = await readMeta(r, "THROW");
  expect(m?.status).toBe("capped");
  expect((await peekPending(r, "THROW")).count).toBe(1);
});

test("sweepStuckRunning: resets a running session NOT in flight; leaves in-flight ones alone", async () => {
  const r = root();
  await ensureSession(r, "STUCK");
  await writeMeta(r, "STUCK", { chat_id: 1, status: "running", last_run_pid: 12345, last_run_at: null, task_name: null, retry_at: null });
  await ensureSession(r, "LIVE");
  await writeMeta(r, "LIVE", { chat_id: 2, status: "running", last_run_pid: null, last_run_at: null, task_name: null, retry_at: null });
  const sessions = async () => ["STUCK", "LIVE"];
  await sweepStuckRunning(r, (s) => s === "LIVE", sessions);
  expect((await readMeta(r, "STUCK"))?.status).toBe("idle");      // wedge healed in-loop
  expect((await readMeta(r, "LIVE"))?.status).toBe("running");    // genuinely in flight → untouched
});

test("ingest appends inbound then advances offset; dedups by update_id", async () => {
  const r = root();
  const upd = { update_id: 10, message: { chat:{id:1}, from:{id:1}, text:"hi" } };
  await ingestUpdates(r, [upd], allowAll);
  await ingestUpdates(r, [upd], allowAll);           // same update_id again → already confirmed, skip
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(1);
  expect(lines[0].update_id).toBe(10);
  expect(lines[0].chat_id).toBe(1);
  expect(await loadOffset(r)).toBe(11);              // offset = max update_id + 1
});

test("gate predicate rejects disallowed senders (not appended)", async () => {
  const r = root();
  await ingestUpdates(r, [{ update_id: 1, message: { chat:{id:9}, from:{id:9}, text:"x" } }], (id)=>id===1);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(0);
  expect(await loadOffset(r)).toBe(2);               // offset still advances past a rejected update (it's confirmed/seen)
});

// --- group + channel ingest ---

test("ingest passes chat_id to the gate so an allowed group accepts a non-allowlisted sender", async () => {
  const r = root();
  const allow = (fromId: number, chatId: number) => fromId === 1 || chatId === -50;
  await ingestUpdates(r, [
    { update_id: 1, message: { chat:{id:-50}, from:{id:9}, text:"from member" } },   // group allowed
    { update_id: 2, message: { chat:{id:-60}, from:{id:9}, text:"other group" } },   // neither → reject
  ], allow);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(1);
  expect(lines[0].chat_id).toBe(-50);
  expect(lines[0].from).toBe(9);
  expect(await loadOffset(r)).toBe(3);
});

test("makeAllow: the REAL composed gate — DM worker scoped to positive chat_ids", async () => {
  const access = { allowFrom: ["1"], groups: { "-50": {} } };
  const allow = makeAllow(access);
  expect(allow(1, 1)).toBe(true);       // allowFrom sender DM (chat_id == sender id)
  expect(allow(9, -50)).toBe(true);     // non-allowlisted member of an allowed group
  expect(allow(9, 7)).toBe(false);      // unknown sender DM
  expect(allow(9, -60)).toBe(false);    // unknown sender, non-allowed group
  expect(allow(1, -60)).toBe(false);    // allowFrom sender must NOT open a non-allowed group (reply would leak there)
  expect(allow(1, -50)).toBe(true);     // allowFrom sender in an allowed group
});

test("ingest drops text-less updates (service messages, stickers) — no empty bounded runs", async () => {
  const r = root();
  await ingestUpdates(r, [
    { update_id: 1, message: { chat:{id:-50}, from:{id:9}, new_chat_members:[{}] } },   // join service msg
    { update_id: 2, message: { chat:{id:-50}, from:{id:9}, text:"   " } },              // whitespace only
    { update_id: 3, message: { chat:{id:-50}, from:{id:9}, text:"real" } },
  ], allowAll);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(1);
  expect(lines[0].text).toBe("real");
  expect(await loadOffset(r)).toBe(4);
});

test("ingest accepts a channel_post (no from) when the chat is allowed; from falls back to sender_chat", async () => {
  const r = root();
  const allow = (_fromId: number, chatId: number) => chatId === -1001234;
  await ingestUpdates(r, [
    { update_id: 5, channel_post: { chat:{id:-1001234}, sender_chat:{id:-1001234}, text:"channel msg" } },
    { update_id: 6, channel_post: { chat:{id:-1009999}, text:"other channel" } },    // not allowed → reject
  ], allow);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(1);
  expect(lines[0].chat_id).toBe(-1001234);
  expect(lines[0].from).toBe(-1001234);              // sender_chat fallback
  expect(lines[0].text).toBe("channel msg");
  expect(await loadOffset(r)).toBe(7);               // offset advances past both (confirmed)
});

// bus.test.ts's ordering tests call
// repairCursorBeyondEof and appendLine/ingestUpdates directly. They pin the
// ordering PROPERTY, but do not exercise the poller's actual production call
// site, so moving main()'s two lines back below ingestUpdates would leave
// them green. This test calls repairThenIngest itself (the real seam main()
// calls), so it goes red if the repair is ever moved back below the ingest.
test("repairThenIngest: a stale beyond-EOF cursor is repaired BEFORE the tick's own ingest, preserving the ingested message", async () => {
  const r = root();
  const f = join(r, "inbound.jsonl"); const cur = f + ".cursor";
  await appendLine(f, JSON.stringify({ n: 1 }));
  const staleSize = Buffer.byteLength(await readFile(f, "utf8"), "utf8");
  await writeFile(cur, String(staleSize + 7000), "utf8");   // the shrink (stale cursor beyond EOF)

  const logs: string[] = [];
  const origError = console.error;
  console.error = (...args: unknown[]) => { logs.push(args.join(" ")); };
  try {
    await repairThenIngest(r, [{ update_id: 10, message: { chat:{id:1}, from:{id:1}, text:"hi" } }], allowAll);
  } finally { console.error = origError; }

  const lines = await readNewLines(f, cur);
  expect(lines.length).toBe(1);
  expect(lines[0].update_id).toBe(10);
  expect(lines[0].text).toBe("hi");
});

test("dispatch creates session, enqueues, sets chat_id; running session only enqueues", async () => {
  const r = root(); const ran: string[] = [];
  const fakeRun = async (s:string)=>{ ran.push(s); };
  const isOperator = (f: number) => f === 1;
  await handleInbound(r, { from:1, chat_id:7, text:"work on HIMMEL-5" }, fakeRun, undefined, undefined, isOperator);
  const m = await readMeta(r, "HIMMEL-5"); expect(m?.chat_id).toBe(7);
  expect(ran).toEqual(["HIMMEL-5"]);
  await writeMeta(r, "HIMMEL-5", { ...(m as any), status:"running", last_run_pid: 999999 });
  await handleInbound(r, { from:1, chat_id:7, text:`${k(5)}: more` }, fakeRun, undefined, undefined, isOperator);
  expect(ran).toEqual(["HIMMEL-5"]);   // no 2nd RUN while in-flight
});

test("stop <KEY>: a non-operator sender is refused and the session keeps running; the operator's stop lands", async () => {
  const r = root(); const notes: string[] = [];
  const isOperator = (from: number) => from === 5;
  const notifyChat = async (_chat: number, text: string) => { notes.push(text); };
  await ensureSession(r, "HIMMEL-5");
  await writeMeta(r, "HIMMEL-5", { ...freshMeta(-50), status: "running" });
  const stopFile = join(sessionDir(r, "HIMMEL-5"), "stop");
  const noRun = async () => {};
  await handleInbound(r, { from:9, chat_id:-50, text:"stop HIMMEL-5" }, noRun, undefined, undefined, isOperator, notifyChat);
  expect(readdirSync(sessionDir(r, "HIMMEL-5"))).not.toContain("stop");   // member's stop leaves the session alone
  expect(notes).toEqual(["stop is operator-only"]);                       // plain refusal reply
  await handleInbound(r, { from:5, chat_id:-50, text:"stop HIMMEL-5", ts: 42 }, noRun, undefined, undefined, isOperator, notifyChat);
  expect(readFileSync(stopFile, "utf8").trim()).toBe("42");               // operator stop still halts it
  expect(notes.length).toBe(1);
});

test("operator stop ends a running session within one turn", async () => {
  const r = root(); const sd = () => sessionDir(r, "HIMMEL-7"); const kinds: string[] = [];
  await ensureSession(r, "HIMMEL-7");
  await writeMeta(r, "HIMMEL-7", freshMeta(-50));
  await appendLine(join(sd(), "inbox.jsonl"), JSON.stringify({ text: "go", operator: true }));
  let spawns = 0;
  const run = async () => {
    spawns++;
    // the operator's stop lands mid-run, and a second line queues behind it
    await appendLine(join(sd(), "stop"), "42");
    await appendLine(join(sd(), "inbox.jsonl"), JSON.stringify({ text: "more", operator: true }));
    return { code: 0, capped: false, pid: 1 };
  };
  const notify = async (_s: string, _r: string, kind: string) => { kinds.push(kind); };
  await makeRunFn(r, "/repo", run, 5000, notify)("HIMMEL-7");
  expect(spawns).toBe(1);                                       // the self-drain turn never starts
  expect(kinds).toEqual(["stopped"]);                           // reported as stopped by operator
  expect((await readMeta(r, "HIMMEL-7"))?.status).toBe("idle");
  expect(readdirSync(sd())).not.toContain("stop");              // marker consumed
  expect((await peekPending(r, "HIMMEL-7")).count).toBe(0);     // queued work dropped, not re-run
});

test("operator stop on a failed ticket session, then work on it through handleInbound, runs the session", async () => {
  const r = root(); const notes: string[] = []; const ran: string[] = [];
  const isOperator = () => true;
  const notifyChat = async (_chat: number, text: string) => { notes.push(text); };
  await ensureSession(r, "HIMMEL-7");
  await writeMeta(r, "HIMMEL-7", { ...freshMeta(-50), status: "failed", fail_count: 3 });
  await handleInbound(r, { from: 5, chat_id: -50, text: "stop HIMMEL-7", ts: 42 }, async () => {}, undefined, undefined, isOperator, notifyChat);
  expect(readdirSync(sessionDir(r, "HIMMEL-7"))).not.toContain("stop");
  expect(notes).toEqual(["nothing running for HIMMEL-7"]);
  const prompts: string[] = [];
  const runFn = makeRunFn(r, "/repo", async (prompt) => { prompts.push(prompt); return { code: 0, capped: false, pid: 1 }; }, 5000);
  await handleInbound(r, { from: 5, chat_id: -50, text: `${k(7)}: retry` }, async (s) => { ran.push(s); await runFn(s); }, undefined, undefined, isOperator);
  expect(ran).toEqual(["HIMMEL-7"]);
  expect(prompts.length).toBe(1);
  expect(readdirSync(sessionDir(r, "HIMMEL-7"))).not.toContain("stop");
});

test("operator stop with no existing session leaves no session, and the next work on it is not dropped", async () => {
  const r = root(); const spawns: string[] = [];
  const isOperator = () => true;
  await handleInbound(r, { from: 5, chat_id: -50, text: "stop HIMMEL-8", ts: 42 }, async () => {}, undefined, undefined, isOperator);
  expect(await readMeta(r, "HIMMEL-8")).toBeNull();
  const runFn = makeRunFn(r, "/repo", async (prompt) => { spawns.push(prompt); return { code: 0, capped: false, pid: 1 }; }, 5000);
  await handleInbound(r, { from: 5, chat_id: -50, text: "work on HIMMEL-8" }, async (s) => { await runFn(s); }, undefined, undefined, isOperator);
  expect(spawns.length).toBe(1);
});

test("operator stop written before the first spawn prevents the spawn", async () => {
  const r = root(); const sd = sessionDir(r, "HIMMEL-7");
  await ensureSession(r, "HIMMEL-7");
  await writeMeta(r, "HIMMEL-7", freshMeta(-50));
  await appendLine(join(sd, "inbox.jsonl"), JSON.stringify({ text: "go", operator: true }));
  await appendLine(join(sd, "stop"), "42");
  let spawns = 0;
  await makeRunFn(r, "/repo", async () => { spawns++; return { code: 0, capped: false, pid: 1 }; }, 5000)("HIMMEL-7");
  expect(spawns).toBe(0);
});

test("non-operator work on <KEY> creates no session, spawns nothing, never un-parks a failed one", async () => {
  const r = root(); const ran: string[] = [];
  const isOperator = (from: number) => from === 5;
  const run = async (s: string) => { ran.push(s); };
  // 1. `work on` from a member: no session, no spawn
  await handleInbound(r, { from: 9, chat_id: -50, text: "work on HIMMEL-9" }, run, undefined, undefined, isOperator);
  expect(await readMeta(r, "HIMMEL-9")).toBeNull();
  // 2. `KEY: text` from a member with no session: still no session
  await handleInbound(r, { from: 9, chat_id: -50, text: `${k(9)}: do it` }, run, undefined, undefined, isOperator);
  expect(await readMeta(r, "HIMMEL-9")).toBeNull();
  // 3. a member's follow-up to a FAILED session: appended untrusted, parked stays parked, nothing spawns
  await ensureSession(r, "HIMMEL-8");
  await writeMeta(r, "HIMMEL-8", { ...freshMeta(-50), status: "failed", fail_count: 3 });
  await handleInbound(r, { from: 9, chat_id: -50, text: `${k(8)}: try again`, update_id: 1 }, run, undefined, undefined, isOperator);
  expect((await readMeta(r, "HIMMEL-8"))?.status).toBe("failed");
  expect((await readMeta(r, "HIMMEL-8"))?.fail_count).toBe(3);
  const lines = readFileSync(join(sessionDir(r, "HIMMEL-8"), "inbox.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l));
  expect(lines).toHaveLength(1);
  expect(lines[0].operator).toBeUndefined();                    // untrusted follow-up
  // 4. a member's follow-up to an IDLE session is appended but does not spawn
  await ensureSession(r, "HIMMEL-6");
  await writeMeta(r, "HIMMEL-6", freshMeta(-50));
  await handleInbound(r, { from: 9, chat_id: -50, text: `${k(6)}: hi` }, run, undefined, undefined, isOperator);
  expect(ran).toEqual([]);
  // 5. the operator still creates, spawns and un-parks
  await handleInbound(r, { from: 5, chat_id: -50, text: `${k(8)}: retry` }, run, undefined, undefined, isOperator);
  expect((await readMeta(r, "HIMMEL-8"))?.status).not.toBe("failed");
  await handleInbound(r, { from: 5, chat_id: -50, text: "work on HIMMEL-9" }, run, undefined, undefined, isOperator);
  expect(ran).toEqual(["HIMMEL-8", "HIMMEL-9"]);
});

test("a ticket session whose pending lines are all non-operator is not spawned by its runFn", async () => {
  const r = root(); const sd = sessionDir(r, "HIMMEL-6");
  await ensureSession(r, "HIMMEL-6");
  await writeMeta(r, "HIMMEL-6", freshMeta(-50));
  await appendLine(join(sd, "inbox.jsonl"), JSON.stringify({ text: "untrusted" }));
  let spawns = 0;
  const runFn = makeRunFn(r, "/repo", async () => { spawns++; return { code: 0, capped: false, pid: 1 }; }, 5000);
  await runFn("HIMMEL-6");
  expect(spawns).toBe(0);
  await appendLine(join(sd, "inbox.jsonl"), JSON.stringify({ text: "operator", operator: true }));
  await runFn("HIMMEL-6");
  expect(spawns).toBe(1);
});

test("chat routes to __chat__ session", async () => {
  const r = root(); const ran: string[] = [];
  await handleInbound(r, { from:1, chat_id:7, text:"hello" }, async (s:string)=>{ran.push(s);});
  expect(ran).toEqual(["__chat__"]);
});

// --- per-group session routing ---
// Non-DM chat (negative chat_id) gets its own session keyed by chat_id so
// meta.chat_id = the group/channel and replies route back there, not the DM.
// Key uses "_" not ":", the session id is an NTFS directory name.

test("group chat routes to its own group_<chat_id> session with meta.chat_id = the group", async () => {
  const r = root(); const ran: string[] = [];
  await handleInbound(r, { from:1, chat_id:-1009999999, text:"hello group" }, async (s:string)=>{ran.push(s);}, undefined, spawnHighTriage);
  expect(ran).toEqual(["group_-1009999999"]);
  const m = await readMeta(r, "group_-1009999999");
  expect(m?.chat_id).toBe(-1009999999);
});

test("group chat ignores cheap-triaged chatter without spawning", async () => {
  const r = root(); const ran: string[] = []; const triaged: string[] = [];
  await handleInbound(r, { from:1, chat_id:-50, text:"lol nice" },
    async (s:string) => { ran.push(s); },
    undefined,
    async (text): Promise<TriageVerdict> => { triaged.push(text); return "ignore"; });

  expect(triaged).toEqual(["lol nice"]);
  expect(ran).toEqual([]);
  // Gate runs BEFORE the enqueue: on `ignore` the session is
  // never materialized and nothing is written to the inbox. readMeta null ⇒ the
  // session dir was never created; the inbox read throwing ⇒ never enqueued.
  expect(await readMeta(r, "group_-50")).toBeNull();
  let inboxPresent = true;
  try { await readFile(join(sessionDir(r, "group_-50"), "inbox.jsonl"), "utf8"); } catch { inboxPresent = false; }
  expect(inboxPresent).toBe(false);
});

// Regression: an ignored group message must NOT be resurrected by
// the main loop's unconditional deliverAllPending (mirrors poller.ts ~905). The
// gate drops it before enqueue, so there is no inbox content and no session to
// deliver, zero runs across the sweep.
test("ignore verdict: deliverAllPending fires zero runs and finds no pending inbox", async () => {
  const r = root(); const ran: string[] = [];
  const ignoreTriage = async (): Promise<TriageVerdict> => "ignore";
  await handleInbound(r, { from:1, chat_id:-50, text:"lol nice" },
    async (s:string) => { ran.push(s); }, undefined, ignoreTriage);
  await deliverAllPending(r, async (s:string) => { ran.push(s); }, new Date(), () => sessionsList(r));

  expect(ran).toEqual([]);
  expect(await readMeta(r, "group_-50")).toBeNull();
});

test("ack verdict: deliverAllPending fires zero runs and finds no pending inbox", async () => {
  const r = root(); const ran: string[] = [];
  const ackTriage = async (): Promise<TriageVerdict> => "ack";
  await handleInbound(r, { from:1, chat_id:-50, text:"ok thanks" },
    async (s:string) => { ran.push(s); }, undefined, ackTriage);
  await deliverAllPending(r, async (s:string) => { ran.push(s); }, new Date(), () => sessionsList(r));

  expect(ran).toEqual([]);
  expect(await readMeta(r, "group_-50")).toBeNull();
});

// an ignored message is dropped even when the session is mid-run,
// the gate returns before appendLine, so a running session's inbox never grows
// with triaged-away chatter.
test("ignore verdict while session is running: chatter is not appended to the inbox", async () => {
  const r = root();
  await ensureSession(r, "group_-50");
  await writeMeta(r, "group_-50", { ...freshMeta(-50), status: "running" });
  await appendLine(join(sessionDir(r, "group_-50"), "inbox.jsonl"), JSON.stringify({ text: "real work" }));
  const ignoreTriage = async (): Promise<TriageVerdict> => "ignore";

  await handleInbound(r, { from:1, chat_id:-50, text:"more chatter" },
    async () => { throw new Error("run must not fire for ignored chatter"); }, undefined, ignoreTriage);

  // only the pre-existing line remains; the chatter was never enqueued
  expect((await peekPending(r, "group_-50")).count).toBe(1);
  expect((await readMeta(r, "group_-50"))?.status).toBe("running");
});

test("group chat spawn-low triage passes haiku as the run model override", async () => {
  const r = root(); const ran: any[] = [];
  await handleInbound(r, { from:1, chat_id:-50, text:"can you summarize this?" },
    async (session:string, modelOverride?: string) => { ran.push({ session, modelOverride }); },
    undefined,
    async (): Promise<TriageVerdict> => "spawn-low");

  expect(ran).toEqual([{ session: "group_-50", modelOverride: "haiku" }]);
});

// --- operator is never triaged away ---
// The incident: with the classifier live on Windows for the first time
// (after the bash-path bug that had fail-opened it was fixed), ordinary
// operator questions in the himmel-ops group classified as ignore/ack and were
// dropped PERMANENTLY, including `why didn't we got an answer on last messagE?`,
// the complaint about the message the same bug had already eaten. The triage gate's
// purpose was cutting resource spam in SHARED groups, never filtering the
// operator, so an operator message floors to spawn-low instead of dropping.

test("operator group message triaged `ignore` is floored to spawn-low, never dropped", async () => {
  const r = root(); const ran: any[] = [];
  await handleInbound(r, { from:5, chat_id:-50, text:"try again.." },
    async (session:string, modelOverride?: string) => { ran.push({ session, modelOverride }); },
    undefined,
    async (): Promise<TriageVerdict> => "ignore",
    (fromId) => fromId === 5);

  expect(ran).toEqual([{ session: "group_-50", modelOverride: "haiku" }]);
  // and it is durably enqueued, so a crash before the run still replays it
  expect((await peekPending(r, "group_-50")).count).toBe(1);
});

test("operator group message triaged `ack` is floored to spawn-low, never dropped", async () => {
  const r = root(); const ran: any[] = [];
  await handleInbound(r, { from:5, chat_id:-50, text:"why didn't we got an answer on last messagE?" },
    async (session:string, modelOverride?: string) => { ran.push({ session, modelOverride }); },
    undefined,
    async (): Promise<TriageVerdict> => "ack",
    (fromId) => fromId === 5);

  expect(ran).toEqual([{ session: "group_-50", modelOverride: "haiku" }]);
  expect((await peekPending(r, "group_-50")).count).toBe(1);
});

// The floor is a FLOOR, not an override: it lifts ignore/ack to spawn-low and
// leaves every verdict at or above it alone, so the classifier keeps deciding
// cheap-vs-full model for the operator exactly as before.
test("operator exemption is a floor: spawn-high keeps the full model", async () => {
  const r = root(); const ran: any[] = [];
  await handleInbound(r, { from:5, chat_id:-50, text:"rewrite the retry cap" },
    async (session:string, modelOverride?: string) => { ran.push({ session, modelOverride }); },
    undefined,
    async (): Promise<TriageVerdict> => "spawn-high",
    (fromId) => fromId === 5);

  expect(ran).toEqual([{ session: "group_-50", modelOverride: undefined }]);
});

// The triage gate must still do its job: a NON-operator member of a shared group is
// triaged exactly as before, so the exemption did not neuter the spam gate.
test("non-operator group chatter is still dropped when the exemption is wired", async () => {
  const r = root(); const ran: string[] = [];
  await handleInbound(r, { from:9, chat_id:-50, text:"lol nice" },
    async (s:string) => { ran.push(s); },
    undefined,
    async (): Promise<TriageVerdict> => "ignore",
    (fromId) => fromId === 5);

  expect(ran).toEqual([]);
  expect(await readMeta(r, "group_-50")).toBeNull();
});

// --- REQUIRE-MENTION GATE ---
// Grow-tent groups are shared with luna_grow_bot, which owns `/grow`. Rather
// than blocklist that one command, access.json opts the whole group into
// @mention-only mode (GroupPolicy.requireMention), a message that doesn't
// @mention THIS bot is dropped before triage and before the
// operator floor, which must not rescue a message aimed at a different bot.
const mentionOn = () => true;
const BOT = "luna_bridge_bot";

test("tent-group message without @mention from the OPERATOR is dropped before triage", async () => {
  const r = root(); const ran: string[] = []; const triaged: string[] = [];
  const logs: string[] = [];
  const origError = console.error;
  console.error = (...args: unknown[]) => { logs.push(args.join(" ")); };
  try {
    await handleInbound(r, { from:5, chat_id:-50, text:"/grow status?" },
      async (s:string) => { ran.push(s); },
      undefined,
      async (text): Promise<TriageVerdict> => { triaged.push(text); return "spawn-high"; },
      (fromId) => fromId === 5,
      undefined,
      mentionOn, BOT);
  } finally { console.error = origError; }

  expect(triaged).toEqual([]);
  expect(ran).toEqual([]);
  expect(await readMeta(r, "group_-50")).toBeNull();
  expect(logs.some((l) => l.includes("require-mention drop for group_***"))).toBe(true);
});

test("the same tent-group message WITH @mention reaches triage", async () => {
  const r = root(); const ran: any[] = []; const triaged: string[] = [];
  await handleInbound(r, { from:5, chat_id:-50, text:`@${BOT} status?` },
    async (session:string, modelOverride?: string) => { ran.push({ session, modelOverride }); },
    undefined,
    async (text): Promise<TriageVerdict> => { triaged.push(text); return "spawn-high"; },
    (fromId) => fromId === 5,
    undefined,
    mentionOn, BOT);

  expect(triaged).toEqual([`@${BOT} status?`]);
  expect(ran).toEqual([{ session: "group_-50", modelOverride: undefined }]);
});

test("a group WITHOUT require_mention is unaffected — triage runs regardless of mention", async () => {
  const r = root(); const ran: any[] = []; const triaged: string[] = [];
  await handleInbound(r, { from:1, chat_id:-50, text:"no mention here" },
    async (session:string, modelOverride?: string) => { ran.push({ session, modelOverride }); },
    undefined,
    async (text): Promise<TriageVerdict> => { triaged.push(text); return "spawn-high"; },
    undefined,
    undefined,
    () => false, BOT);

  expect(triaged).toEqual(["no mention here"]);
  expect(ran).toEqual([{ session: "group_-50", modelOverride: undefined }]);
});

test("a DM is unaffected by require_mention (chat_id >= 0 is out of scope)", async () => {
  const r = root(); const ran: any[] = []; const triaged: string[] = [];
  await handleInbound(r, { from:5, chat_id:5, text:"no mention here either" },
    async (session:string, modelOverride?: string) => { ran.push({ session, modelOverride }); },
    undefined,
    async (text): Promise<TriageVerdict> => { triaged.push(text); return "spawn-high"; },
    undefined,
    undefined,
    mentionOn, BOT);

  // DMs never hit the group-scoped triage gate at all, so a DM just routes as
  // ordinary chat straight through to the run, untouched either way.
  expect(triaged).toEqual([]);
  expect(ran).toEqual([{ session: "__chat__", modelOverride: undefined }]);
});

test("mentionsBot: word-char boundaries on both sides (CR codex-2)", () => {
  expect(mentionsBot(`hey @${BOT} status?`, BOT)).toBe(true);
  expect(mentionsBot(`@${BOT}`, BOT)).toBe(true);
  expect(mentionsBot(`@${BOT.toUpperCase()}`, BOT)).toBe(true);          // case-insensitive
  expect(mentionsBot(`@${BOT}2 hi`, BOT)).toBe(false);                   // trailing word-char = longer username
  expect(mentionsBot(`user@${BOT} hi`, BOT)).toBe(false);                // email-like embed is not a mention
  expect(mentionsBot(`(@${BOT})`, BOT)).toBe(true);                      // punctuation boundary still matches
  expect(mentionsBot(`/grow@${BOT} status?`, BOT)).toBe(true);           // Telegram command addressing
  expect(mentionsBot(`/grow@${BOT}2`, BOT)).toBe(false);                 // longer username still excluded
});

test("an unresolvable bot username fails OPEN to triage, never drops", async () => {
  const r = root(); const ran: any[] = []; const triaged: string[] = [];
  await handleInbound(r, { from:5, chat_id:-50, text:"status?" },
    async (session:string, modelOverride?: string) => { ran.push({ session, modelOverride }); },
    undefined,
    async (text): Promise<TriageVerdict> => { triaged.push(text); return "spawn-high"; },
    (fromId) => fromId === 5,
    undefined,
    mentionOn, undefined);   // botUsername unresolved

  expect(triaged).toEqual(["status?"]);
  expect(ran).toEqual([{ session: "group_-50", modelOverride: undefined }]);
});

// A record that throws used to kill the poller and take every LATER record
// with it. That is how an operator message could be lost without ever reaching
// the floor above.
const inbound = (text: string, update_id: number, from = 5) =>
  ({ from, chat_id: -50, text, ts: 0, update_id, forwarded: false, caption: false });

test("handleBatch isolates a throwing record so later records still land", async () => {
  const handled: string[] = [];
  await handleBatch(
    [inbound("poison", 1, 9), inbound("try again..", 2), inbound("status?", 3)],
    async (rec) => { if (rec.text === "poison") throw new Error("EPERM: writeMeta exploded"); handled.push(rec.text); },
  );

  // the throw is contained: both operator messages behind it are still handled
  expect(handled).toEqual(["try again..", "status?"]);
});

// Containing the throw must not make the loss QUIET, that would swap a loud
// crash-loop for a healthy-looking bridge that silently eats messages, which is
// the exact signature the operator floor exists to kill.
test("handleBatch notifies on a dropped record, keyed by update_id", async () => {
  const drops: number[] = [];
  await handleBatch(
    [inbound("poison", 42), inbound("fine", 43)],
    async (rec) => { if (rec.text === "poison") throw new Error("EISDIR"); },
    (rec) => { drops.push(rec.update_id); },
  );

  expect(drops).toEqual([42]);
});

// The notice can fail on its own (Telegram down, chat gone). That must not
// abort the batch and strand the records queued behind the failed one.
test("handleBatch survives an onDrop that itself throws", async () => {
  const handled: string[] = [];
  await handleBatch(
    [inbound("poison", 1), inbound("later", 2)],
    async (rec) => { if (rec.text === "poison") throw new Error("EISDIR"); handled.push(rec.text); },
    () => { throw new Error("send failed too"); },
  );

  expect(handled).toEqual(["later"]);
});

// The notice goes over the network, and sendMessage honours Telegram's uncapped
// retry_after. If handleBatch awaited it, ONE rate-limited chat would stall every
// later record of a batch the cursor has already consumed, and a restart while
// blocked would lose them permanently. onDrop is fire-and-forget by signature,
// so a notifier that never settles cannot hold the loop.
test("a drop notifier that never settles does not stall later records", async () => {
  const handled: string[] = [];
  await handleBatch(
    [inbound("poison", 1), inbound("later", 2), inbound("later still", 3)],
    async (rec) => { if (rec.text === "poison") throw new Error("EPERM"); handled.push(rec.text); },
    // RETURNED, not merely constructed (CR coderabbit-1): discarding it made the
    // callback return undefined immediately, so the test proved nothing about
    // awaiting. Returning it from a void-typed callback is exactly the shape a
    // real async notifier has, and is what makes this a regression test.
    () => new Promise<void>(() => {}),   // never settles; must not be awaited
  );

  expect(handled).toEqual(["later", "later still"]);
});

// onDrop is typed `=> void` (fire-and-forget), but void says "don't await",
// not "can't reject", a caller passing an async callback that rejects must
// not let that rejection escape the seam as an unhandled rejection.
test("handleBatch contains an onDrop that rejects asynchronously, without an unhandled rejection", async () => {
  const rejections: unknown[] = [];
  const handler = (reason: unknown) => { rejections.push(reason); };
  process.on("unhandledRejection", handler);

  const handled: string[] = [];
  const logs: string[] = [];
  const origError = console.error;
  console.error = (...args: unknown[]) => { logs.push(args.join(" ")); };
  try {
    await handleBatch(
      [inbound("poison", 1), inbound("later", 2)],
      async (rec) => { if (rec.text === "poison") throw new Error("EISDIR"); handled.push(rec.text); },
      () => Promise.reject(new Error("send failed")),
    );
    await Bun.sleep(50);   // give the runtime a turn to surface any late throw
  } finally {
    console.error = origError;
    process.off("unhandledRejection", handler);
  }

  expect(rejections).toEqual([]);
  expect(handled).toEqual(["later"]);
  expect(logs.some((l) => l.includes("drop notice rejected for update 1"))).toBe(true);
});

// A resolving async onDrop is the common case (main()'s real notifier) and must
// stay silent: no drop-notice log fires just because onDrop returned a thenable.
test("handleBatch logs nothing for a resolving async onDrop", async () => {
  const logs: string[] = [];
  const origError = console.error;
  console.error = (...args: unknown[]) => { logs.push(args.join(" ")); };
  try {
    await handleBatch(
      [inbound("poison", 1)],
      async (rec) => { if (rec.text === "poison") throw new Error("EISDIR"); },
      () => Promise.resolve(),
    );
    await Bun.sleep(50);
  } finally { console.error = origError; }

  expect(logs.some((l) => l.includes("drop notice"))).toBe(false);
});

test("handleBatch handles every record when none throw", async () => {
  const handled: string[] = [];
  await handleBatch(
    [inbound("a", 1), inbound("b", 2)],
    async (rec) => { handled.push(rec.text); },
  );

  expect(handled).toEqual(["a", "b"]);
});

// The tests above inject a mock isOperator, which proves the FLOOR but not the
// production WIRING (panel CR glm-2). This one composes the real predicate,
// `(from) => isAllowed(access, from)`, exactly what main() passes, against an
// access.json shape where the two identities differ, so the claim that the floor
// keys on the GLOBAL allowFrom (and not on group membership) is actually tested.
test("operator floor keys on GLOBAL allowFrom: a per-group allowFrom member is still triaged", async () => {
  // 5 is the operator; 9 is merely allowed to post in group -50
  const access = { allowFrom: ["5"], groups: { "-50": { allowFrom: ["9"] } } };
  const isOperator = (from: number) => isAllowed(access, from);
  const ignoreTriage = async (): Promise<TriageVerdict> => "ignore";

  const rMember = root(); const memberRan: string[] = [];
  await handleInbound(rMember, { from:9, chat_id:-50, text:"lol nice" },
    async (s:string) => { memberRan.push(s); }, undefined, ignoreTriage, isOperator);
  expect(memberRan).toEqual([]);                       // group member: dropped, gate keeps its teeth
  expect(await readMeta(rMember, "group_-50")).toBeNull();

  const rOp = root(); const opRan: string[] = [];
  await handleInbound(rOp, { from:5, chat_id:-50, text:"try again.." },
    async (s:string) => { opRan.push(s); }, undefined, ignoreTriage, isOperator);
  expect(opRan).toEqual(["group_-50"]);                // operator: floored, never dropped
});

// An operator posting in a group with "Remain anonymous" enabled
// has GroupAnonymousBot substituted for their real id, so a floor keyed on raw
// from.id could never match. The links were classified `ignore` and hit the
// PERMANENT drop with only a supervisor.log line to show for it. Composes the
// REAL production predicate (what main() passes), not a mock. The wiring is the
// thing that was wrong. Ids below are synthetic.
test("an anonymous group admin reaches the spawn floor, not the drop path", async () => {
  const access = { allowFrom: ["1000000001"], groups: { "-1009999999": { trustAnonymousAdmins: true } } };
  const isOperator = (from: number, chat_id: number) => isOperatorIdentity(access, from, chat_id);
  const ignoreTriage = async (): Promise<TriageVerdict> => "ignore";

  const r = root(); const ran: string[] = [];
  await handleInbound(r, { from: GROUP_ANONYMOUS_BOT_ID, chat_id: -1009999999, text: "https://example.com/a" },
    async (s: string) => { ran.push(s); }, undefined, ignoreTriage, isOperator);

  expect(ran).toEqual(["group_-1009999999"]);
  expect((await peekPending(r, "group_-1009999999")).count).toBe(1);   // durable, not dropped
});

// End-to-end, ingest → handler (codex adversarial CR asked for exactly this):
// Telegram's sender_chat says which chat an on-behalf-of-chat post represents.
// A post carrying the anonymous sender id but a sender_chat that is NOT the
// destination chat is a different trust principal and must stay triaged, and
// the check is only reachable if ingest actually PRESERVES the field, which is
// why this drives the real ingestUpdates rather than hand-building the message.
test("ingest preserves sender_chat, and a mismatched one is not floored", async () => {
  const access = { allowFrom: ["1000000001"], groups: { "-1009999999": { trustAnonymousAdmins: true } } };
  const isOperator = (from: number, chat_id: number, sender_chat?: number) => isOperatorIdentity(access, from, chat_id, sender_chat);
  const ignoreTriage = async (): Promise<TriageVerdict> => "ignore";

  const r = root();
  await ingestUpdates(r, [
    { update_id: 1, message: { chat: { id: -1009999999 }, from: { id: GROUP_ANONYMOUS_BOT_ID },
                               sender_chat: { id: -1009999999 }, text: "genuine anonymous admin post" } },
    { update_id: 2, message: { chat: { id: -1009999999 }, from: { id: GROUP_ANONYMOUS_BOT_ID },
                               sender_chat: { id: -777 }, text: "on behalf of some OTHER chat" } },
  ], allowAll);
  const lines = await readNewLines(join(r, "inbound.jsonl"), join(r, "inbound.jsonl.cursor"));
  expect(lines.length).toBe(2);
  expect(lines[0].sender_chat).toBe(-1009999999);   // preserved, not merely used as the fromId fallback
  expect(lines[1].sender_chat).toBe(-777);

  const ran: string[] = [];
  for (const l of lines) {
    await handleInbound(root(), { from: l.from, chat_id: l.chat_id, text: l.text, ts: l.ts, sender_chat: l.sender_chat },
      async (s: string) => { ran.push(`${l.update_id}:${s}`); }, undefined, ignoreTriage, isOperator);
  }
  expect(ran).toEqual(["1:group_-1009999999"]);     // matching floored; mismatched dropped
});

test("ingest records a reply to a bot message as reply_to_bot, and no other reply", async () => {
  const r = root();
  const msg = (id: number, reply_to_message: object | undefined) => ({ update_id: id, message: { message_id: id, chat: { id: 5 }, from: { id: 5 }, text: "123456", ...(reply_to_message ? { reply_to_message } : {}) } });
  await ingestUpdates(r, [
    msg(1, { message_id: 40, from: { id: 99, is_bot: true } }),
    msg(2, { message_id: 41, from: { id: 5, is_bot: false } }),
    msg(3, undefined),
  ], allowAll);
  const lines = await readNewLines(join(r, "inbound.jsonl"), join(r, "inbound.jsonl.cursor"));
  expect(lines.map((l: any) => l.reply_to_bot)).toEqual([true, undefined, undefined]);
  expect(lines[0].reply_to_message_id).toBe(40);
});

test("ingest carries reply_to_text as the first line (max 200 chars) of a bot message only", async () => {
  const r = root();
  const req = `outside-approve-request 7 ${"a1".repeat(20)}`;
  const msg = (id: number, reply_to_message: object) => ({ update_id: id, message: { message_id: id, chat: { id: 5 }, from: { id: 5 }, text: "approve 7 a1a1a1a", reply_to_message } });
  await ingestUpdates(r, [
    msg(1, { message_id: 40, from: { id: 99, is_bot: true }, text: `${req}\nauthor: x\nfiles: y` }),
    msg(2, { message_id: 41, from: { id: 5, is_bot: false }, text: req }),
    msg(3, { message_id: 42, from: { id: 99, is_bot: true }, text: "x".repeat(500) }),
    msg(4, { message_id: 43, from: { id: 99, is_bot: true } }),
    msg(5, { message_id: 44, from: { id: 99, is_bot: true }, text: 12345 }),
  ], allowAll);
  const lines = await readNewLines(join(r, "inbound.jsonl"), join(r, "inbound.jsonl.cursor"));
  expect(lines.map((l: any) => l.reply_to_text)).toEqual([req, undefined, "x".repeat(200), undefined, undefined]);
  expect(inboundToDelivered(lines[0]).reply_to_text).toBe(req);
});

// sender_chat is spread into all FOUR ingest branches, and the media ones append
// their record only AFTER the download settles (`{ ...rec, ...path }`), so the
// field survives by construction rather than by an explicit copy. Pin the two
// that go through that post-download finalization (panel CR glm-1), the plain
// text path is covered above, and voice shares the ready.push shape.
test("ingest preserves sender_chat through the post-download media branches", async () => {
  const r = root();
  const fetchDoc = async () => "/tmp/att/1.pdf";
  const fetchImg: FetchImageFn = async () => "/tmp/att/2.jpg";
  await ingestUpdates(r, [
    { update_id: 1, message: { chat: { id: -1009999999 }, from: { id: GROUP_ANONYMOUS_BOT_ID },
                               sender_chat: { id: -1009999999 }, caption: "a pdf",
                               document: { file_id: "d1", file_name: "x.pdf" } } },
    { update_id: 2, message: { chat: { id: -1009999999 }, from: { id: GROUP_ANONYMOUS_BOT_ID },
                               sender_chat: { id: -1009999999 }, caption: "a photo",
                               photo: [{ file_id: "p1" }] } },
  ], allowAll, undefined, fetchImg, fetchDoc);
  const lines = await readNewLines(join(r, "inbound.jsonl"), join(r, "inbound.jsonl.cursor"));
  expect(lines.length).toBe(2);
  expect(lines.map((l) => l.sender_chat)).toEqual([-1009999999, -1009999999]);
});

// The scope guard on the rescue above: the anon id only means "an admin of THIS
// group" where the operator opted that group in. Anywhere else it is an unknown
// sender and stays fully triaged, so the floor cannot be reached by posting
// anonymously in an arbitrary chat.
test("the anonymous-admin id is still triaged in a non-opted-in group", async () => {
  const access = { allowFrom: ["1000000001"], groups: { "-1009999999": { trustAnonymousAdmins: true } } };
  const isOperator = (from: number, chat_id: number) => isOperatorIdentity(access, from, chat_id);

  const r = root(); const ran: string[] = [];
  await handleInbound(r, { from: GROUP_ANONYMOUS_BOT_ID, chat_id: -50, text: "lol nice" },
    async (s: string) => { ran.push(s); }, undefined,
    async (): Promise<TriageVerdict> => "ignore", isOperator);

  expect(ran).toEqual([]);
  expect(await readMeta(r, "group_-50")).toBeNull();
});

// A dispatch failure happens AFTER the message is durable, so it must not
// escape handleInbound, handleBatch would label it "could not be queued" and
// tell the operator to resend an already-enqueued message (CR coderabbit-1).
// Reachable via TELEGRAM_BATCH_QUIET_MS=0, where the coalescer awaits dispatch.
test("a dispatch failure after the inbox append does not escape handleInbound", async () => {
  const r = root();
  let threw = false;
  try {
    await handleInbound(r, { from:5, chat_id:-50, text:"try again.." },
      async () => { throw new Error("dispatch exploded"); },
      undefined,
      async (): Promise<TriageVerdict> => "spawn-high");
  } catch { threw = true; }

  expect(threw).toBe(false);
  // and the message really is durable, so deliverAllPending can re-serve it
  expect((await peekPending(r, "group_-50")).count).toBe(1);
});

// The poller must tell the classifier the SAME sender role the floor uses,
// otherwise a group member could be classified under operator framing (CR
// codex-adv-1), or the operator under shared-group framing.
test("the sender role handleInbound passes to triage matches the floor's", async () => {
  const seen: Array<boolean | undefined> = [];
  const recordingTriage = async (_t: string, _s?: string, fromOperator?: boolean): Promise<TriageVerdict> => {
    seen.push(fromOperator); return "spawn-high";
  };
  const isOperator = (from: number) => from === 5;

  await handleInbound(root(), { from:5, chat_id:-50, text:"try again.." },
    async () => {}, undefined, recordingTriage, isOperator);
  await handleInbound(root(), { from:9, chat_id:-50, text:"lol nice" },
    async () => {}, undefined, recordingTriage, isOperator);

  expect(seen).toEqual([true, false]);
});

test("DM chat bypasses cheap triage", async () => {
  const r = root(); const ran: string[] = []; let triaged = false;
  await handleInbound(r, { from:1, chat_id:7, text:"hello" },
    async (s:string) => { ran.push(s); },
    undefined,
    async (): Promise<TriageVerdict> => { triaged = true; return "ignore"; });

  expect(triaged).toBe(false);
  expect(ran).toEqual(["__chat__"]);
});

test("control routes bypass cheap triage", async () => {
  const r = root(); let ran = false; let triaged = false;
  await handleInbound(r, { from:1, chat_id:-50, text:"status" },
    async () => { ran = true; },
    undefined,
    async (): Promise<TriageVerdict> => { triaged = true; return "ignore"; });

  expect(triaged).toBe(false);
  expect(ran).toBe(false);
});

test("TELEGRAM_TRIAGE=off disables cheap triage for group chat", async () => {
  const r = root(); const ran: string[] = []; let triaged = false;
  process.env.TELEGRAM_TRIAGE = "off";
  try {
    await handleInbound(r, { from:1, chat_id:-50, text:"group chatter" },
      async (s:string) => { ran.push(s); },
      undefined,
      async (): Promise<TriageVerdict> => { triaged = true; return "ignore"; });
  } finally {
    delete process.env.TELEGRAM_TRIAGE;
  }

  expect(triaged).toBe(false);
  expect(ran).toEqual(["group_-50"]);
});

test("ticket session chat_id is pinned by its creator; a group followup does not re-route it", async () => {
  // first-writer-wins: a ticket dispatched from the DM keeps replying to the
  // DM even when a group member sends a followup to the same ticket
  const r = root();
  const fakeRun = async (_s:string)=>{};
  await handleInbound(r, { from:1, chat_id:7, text:"work on HIMMEL-5" }, fakeRun, undefined, undefined, (f: number) => f === 1);
  await handleInbound(r, { from:9, chat_id:-50, text:`${k(5)}: from the group` }, fakeRun, undefined, undefined, (f: number) => f === 1);
  expect((await readMeta(r, "HIMMEL-5"))?.chat_id).toBe(7);
});

test("group and DM chat sessions stay separate; group reply flushes to the group chat_id", async () => {
  const r = root();
  const fakeRun = async (_s:string)=>{};
  await handleInbound(r, { from:1, chat_id:7, text:"dm" }, fakeRun);
  await handleInbound(r, { from:1, chat_id:-50, text:"group" }, fakeRun, undefined, spawnHighTriage);
  expect((await readMeta(r, "__chat__"))?.chat_id).toBe(7);          // DM unchanged
  expect((await readMeta(r, "group_-50"))?.chat_id).toBe(-50);
  await appendLine(join(sessionDir(r,"group_-50"),"outbox.jsonl"), JSON.stringify({ text:"reply" }));
  const sent: any[] = [];
  await flushOutboxes(r, async (chat:number,text:string)=>{ sent.push([chat,text]); });
  expect(sent).toContainEqual([-50,"reply"]);                        // reply lands in the GROUP
});

test("clean run settles idle; capped run sets retry_at", async () => {
  const r = root(); await ensureSession(r,"S");
  await writeMeta(r,"S",{chat_id:1,status:"idle",last_run_pid:null,last_run_at:null,task_name:null,retry_at:null});
  await runAndSettle(r, "S", async ()=>({code:0,capped:false,pid:1}), ()=>"2026-05-30T03:00:00Z");
  expect((await readMeta(r,"S"))?.status).toBe("idle");
  await runAndSettle(r, "S", async ()=>({code:1,capped:true,pid:2}), ()=>"2026-05-30T03:00:00Z");
  expect((await readMeta(r,"S"))?.status).toBe("capped");
  expect((await readMeta(r,"S"))?.retry_at).toBe("2026-05-30T03:00:00Z");   // retryAt defaults to now
});

test("runAndSettle: a blocked run parks failed directly (no transient capped, no retry_at)", async () => {
  const r = root(); await ensureSession(r,"S");
  await writeMeta(r,"S",{chat_id:1,status:"capped",last_run_pid:9,last_run_at:null,task_name:null,retry_at:"2020-01-01T00:00:00Z",fail_count:2});
  await runAndSettle(r, "S", async ()=>({code:1,capped:false,blocked:true,pid:3}), ()=>"2026-05-30T03:00:00Z");
  const m = await readMeta(r,"S");
  expect(m?.status).toBe("failed");          // settled straight to failed, not capped
  expect(m?.retry_at).toBe(null);            // no backoff retry scheduled
  expect(m?.fail_count ?? null).toBe(null);  // fail-count cleared (deterministic, no climb)
});

test("flush sends new outbox lines once, to meta.chat_id", async () => {
  const r = root(); await ensureSession(r,"S");
  await writeMeta(r,"S",{chat_id:55,status:"idle",last_run_pid:null,last_run_at:null,task_name:null,retry_at:null});
  await appendLine(join(sessionDir(r,"S"),"outbox.jsonl"), JSON.stringify({ text:"done" }));
  const sent: any[] = [];
  await flushOutboxes(r, async (chat:number,text:string)=>{ sent.push([chat,text]); });
  expect(sent).toEqual([[55,"done"]]);
  await flushOutboxes(r, async (chat:number,text:string)=>{ sent.push([chat,text]); });
  expect(sent.length).toBe(1);   // nothing new on re-flush (cursor committed)
});

test("flushOutboxes reclaims a fully-sent outbox (file+cursor reset to 0); fresh reply still sends — HIMMEL-221", async () => {
  const r = root(); await ensureSession(r,"S");
  await writeMeta(r,"S",{chat_id:55,status:"idle",last_run_pid:null,last_run_at:null,task_name:null,retry_at:null});
  const ob = join(sessionDir(r,"S"),"outbox.jsonl");
  await appendLine(ob, JSON.stringify({ text:"a" }));
  await flushOutboxes(r, async ()=>{});                    // sends "a" → cursor at EOF
  await flushOutboxes(r, async ()=>{});                    // nothing new → reclaim
  expect(await readFile(ob,"utf8")).toBe("");
  expect(await readFile(ob+".cursor","utf8")).toBe("0");
  const sent: string[] = [];                               // a reply after reclaim reads from offset 0 (no orphaned bytes)
  await appendLine(ob, JSON.stringify({ text:"b" }));
  await flushOutboxes(r, async (_c:number,t:string)=>{ sent.push(t); });
  expect(sent).toEqual(["b"]);
});

test("isRetryDue: capped session with past retry_at is due; future is not", () => {
  const base = { chat_id:1, status:"capped" as const, last_run_pid:null, last_run_at:null, task_name:null };
  expect(isRetryDue({ ...base, retry_at:"2020-01-01T00:00:00Z" }, new Date("2026-01-01T00:00:00Z"))).toBe(true);
  expect(isRetryDue({ ...base, retry_at:"2099-01-01T00:00:00Z" }, new Date("2026-01-01T00:00:00Z"))).toBe(false);
  expect(isRetryDue({ ...base, status:"idle", retry_at:null }, new Date())).toBe(false);
});

test("peekPending writes pending slice without consuming until commit", async () => {
  const r = root(); await ensureSession(r, "S");
  const inbox = join(sessionDir(r, "S"), "inbox.jsonl");
  await appendLine(inbox, JSON.stringify({ text: "one" }));
  await appendLine(inbox, JSON.stringify({ text: "two" }));
  const p1 = await peekPending(r, "S");
  expect(p1.count).toBe(2);
  const pending = await readFile(join(sessionDir(r, "S"), "inbox.pending.jsonl"), "utf8");
  expect(pending).toBe(JSON.stringify({ text: "one" }) + "\n" + JSON.stringify({ text: "two" }) + "\n");
  await commitPending(r, "S", p1.nextPos);
  expect((await peekPending(r, "S")).count).toBe(0);   // committed → nothing new
  await appendLine(inbox, JSON.stringify({ text: "three" }));
  expect((await peekPending(r, "S")).count).toBe(1);
});

test("peekPending does not consume until commit (capped run can re-peek)", async () => {
  const r = root(); await ensureSession(r, "S");
  const inbox = join(sessionDir(r, "S"), "inbox.jsonl");
  await appendLine(inbox, JSON.stringify({ text: "a" }));
  await appendLine(inbox, JSON.stringify({ text: "b" }));
  const p1 = await peekPending(r, "S");
  expect(p1.count).toBe(2);                       // pending.jsonl written with a,b
  const p2 = await peekPending(r, "S");
  expect(p2.count).toBe(2);                       // NOT consumed yet, capped-run safety
  await commitPending(r, "S", p1.nextPos);
  const p3 = await peekPending(r, "S");
  expect(p3.count).toBe(0);                       // committed → consumed
});

// --- cold-spawn runFn (not the warm stdin-pipe delivery) ---

// DoD: a delivered inbound produces an outbox reply via the cold-spawn path; the cold
// prompt carries context.md (prior-turn continuity) + points at the peeked slice; the
// consumed cursor commits only AFTER a clean run. runImpl is injected so no real claude
// spawns, it simulates the child reading the pending slice and replying to the outbox.
test("cold runFn: pending inbound → cold run replies to outbox, passes continuity context, commits cursor", async () => {
  const r = root(); await ensureSession(r, "HIMMEL-7");
  await writeMeta(r, "HIMMEL-7", { chat_id:9, status:"idle", last_run_pid:null, last_run_at:null, task_name:null, retry_at:null });
  const sd = sessionDir(r, "HIMMEL-7");
  await appendLine(join(sd, "inbox.jsonl"), JSON.stringify({ operator:true, text:"do A" }));
  const prompts: string[] = [];
  const fakeRun = async (prompt: string, _cwd: string) => {
    prompts.push(prompt);
    const pending = await readFile(join(sd, "inbox.pending.jsonl"), "utf8");
    const n = pending.split("\n").filter((l)=>l.trim()).length;
    await appendLine(join(sd, "outbox.jsonl"), JSON.stringify({ operator:true, text:`handled ${n}` }));
    return { code:0, capped:false, pid:1 };
  };
  await makeRunFn(r, "/repo", fakeRun)("HIMMEL-7");
  expect(await readFile(join(sd, "outbox.jsonl"), "utf8")).toContain("handled 1");   // reply landed
  expect(prompts[0]).toContain(join(sd, "context.md"));            // continuity context passed
  expect(prompts[0]).toContain(join(sd, "inbox.pending.jsonl"));   // reads the peeked slice, not raw inbox
  expect((await peekPending(r, "HIMMEL-7")).count).toBe(0);        // cursor committed after the clean run
});

// every bridge dispatch resolves the `telegram` plugin profile
// (lever-b, the resolveProfileSettings seam) into --settings, and
// its mcpServers allowlist (["qmd"]) into --mcp-config, instead of the
// previous hardcoded `undefined` (full operator ~/.claude injected, unlean).
test("cold runFn: resolves the telegram profile settings + mcp allowlist for every bridge dispatch", async () => {
  const r = root(); await ensureSession(r, "HIMMEL-TG1");
  await writeMeta(r, "HIMMEL-TG1", { chat_id:9, status:"idle", last_run_pid:null, last_run_at:null, task_name:null, retry_at:null });
  const sd = sessionDir(r, "HIMMEL-TG1");
  await appendLine(join(sd, "inbox.jsonl"), JSON.stringify({ operator:true, text:"do A" }));
  let capturedSettings: string | undefined, capturedMcpConfig: string | undefined;
  const fakeRun = async (_prompt: string, _cwd: string, _permissionMode?: any, _lane?: any, _modelOverride?: any, settings?: string, _observe?: any, _extraEnv?: any, mcpConfig?: string) => {
    capturedSettings = settings;
    capturedMcpConfig = mcpConfig;
    return { code:0, capped:false, pid:1 };
  };
  await makeRunFn(r, "/repo", fakeRun)("HIMMEL-TG1");
  expect(capturedSettings).toBeDefined();
  const enabled = JSON.parse(capturedSettings!).enabledPlugins;
  expect(enabled["obsidian-triage@himmel"]).toBe(true);
  expect(enabled["claude-obsidian@himmel"]).toBe(false);   // unused by the bridge, dropped
  expect(enabled["telegram-himmel@himmel"]).toBe(false);   // self-referential MCP server, excluded
  expect(enabled["luna-correlate@himmel"]).toBe(false);    // unrelated, excluded
  expect(capturedMcpConfig).toBeDefined();
  expect(JSON.parse(capturedMcpConfig!).mcpServers).toHaveProperty("qmd");
});

test("cold runFn: a multi-line pending slice is consumed by ONE cold run (whole slice, not per-line)", async () => {
  const r = root(); await ensureSession(r, "HIMMEL-12");
  await writeMeta(r, "HIMMEL-12", { chat_id:9, status:"idle", last_run_pid:null, last_run_at:null, task_name:null, retry_at:null });
  const sd = sessionDir(r, "HIMMEL-12");
  await appendLine(join(sd,"inbox.jsonl"), JSON.stringify({ operator:true, text:"one" }));
  await appendLine(join(sd,"inbox.jsonl"), JSON.stringify({ operator:true, text:"two" }));
  let calls = 0; let sawLines = 0;
  const fakeRun = async () => {
    calls++;
    const pending = await readFile(join(sd,"inbox.pending.jsonl"), "utf8");
    sawLines = pending.split("\n").filter((l)=>l.trim()).length;
    return { code:0, capped:false, pid:1 };
  };
  await makeRunFn(r, "/repo", fakeRun)("HIMMEL-12");
  expect(calls).toBe(1);          // one cold spawn for the whole slice
  expect(sawLines).toBe(2);       // both messages in the peeked slice
  expect((await peekPending(r, "HIMMEL-12")).count).toBe(0);
});

test("cold runFn: a capped run does NOT commit the cursor and settles meta capped + retry_at", async () => {
  const r = root(); await ensureSession(r, "HIMMEL-9");
  await writeMeta(r, "HIMMEL-9", { chat_id:5, status:"idle", last_run_pid:null, last_run_at:null, task_name:null, retry_at:null });
  await appendLine(join(sessionDir(r,"HIMMEL-9"), "inbox.jsonl"), JSON.stringify({ operator:true, text:"hi" }));
  const cappedRun = async () => ({ code:1, capped:true, pid:7 });
  await makeRunFn(r, "/repo", cappedRun)("HIMMEL-9");
  const m = await readMeta(r, "HIMMEL-9");
  expect(m?.status).toBe("capped");
  expect(m?.retry_at).toBeTruthy();                            // backoff scheduled (now + RETRY_MS)
  expect((await peekPending(r, "HIMMEL-9")).count).toBe(1);    // cursor NOT committed → message preserved
});

test("cold runFn: a FAILED run (non-zero exit, no cap) does NOT commit and backs off — no message loss", async () => {
  // A crash / 30-min timeout (code:-1) / non-sentinel error must be treated like a cap:
  // the message stays uncommitted and the session backs off, instead of committing the
  // cursor on a run that produced no reply (silent drop).
  const r = root(); await ensureSession(r, "HIMMEL-13");
  await writeMeta(r, "HIMMEL-13", { chat_id:5, status:"idle", last_run_pid:null, last_run_at:null, task_name:null, retry_at:null });
  await appendLine(join(sessionDir(r,"HIMMEL-13"), "inbox.jsonl"), JSON.stringify({ operator:true, text:"hi" }));
  const failedRun = async () => ({ code:1, capped:false, pid:7 });   // exited non-zero, not a cap
  await makeRunFn(r, "/repo", failedRun)("HIMMEL-13");
  const m = await readMeta(r, "HIMMEL-13");
  expect(m?.status).toBe("capped");                             // backed off (shared back-off state)
  expect(m?.retry_at).toBeTruthy();
  expect((await peekPending(r, "HIMMEL-13")).count).toBe(1);    // cursor NOT committed → message preserved
});

test("cold runFn: a clean run after a cap settles back to idle + clears retry_at", async () => {
  // Regression guard: a capped session that later runs clean must reset, else isRetryDue
  // stays true forever and handleInbound's idle/done guard skips immediate dispatch.
  const r = root(); await ensureSession(r, "HIMMEL-11");
  await writeMeta(r, "HIMMEL-11", { chat_id:5, status:"capped", last_run_pid:9, last_run_at:null, task_name:null, retry_at:"2020-01-01T00:00:00Z" });
  await appendLine(join(sessionDir(r,"HIMMEL-11"), "inbox.jsonl"), JSON.stringify({ operator:true, text:"hi" }));
  const cleanRun = async () => ({ code:0, capped:false, pid:8 });
  await makeRunFn(r, "/repo", cleanRun)("HIMMEL-11");
  const m = await readMeta(r, "HIMMEL-11");
  expect(m?.status).toBe("idle");                              // un-wedged (runAndSettle clean branch)
  expect(m?.retry_at).toBe(null);
  expect((await peekPending(r, "HIMMEL-11")).count).toBe(0);   // committed
});

test("cold runFn: empty tick reclaims a fully-consumed inbox; a fresh message still delivers — HIMMEL-221", async () => {
  const r = root(); await ensureSession(r, "HIMMEL-8");
  await writeMeta(r, "HIMMEL-8", { chat_id:9, status:"idle", last_run_pid:null, last_run_at:null, task_name:null, retry_at:null });
  const inbox = join(sessionDir(r,"HIMMEL-8"), "inbox.jsonl");
  await appendLine(inbox, JSON.stringify({ operator:true, text:"x" }));
  let calls = 0;
  const fakeRun = async () => { calls++; return { code:0, capped:false, pid:1 }; };
  await makeRunFn(r, "/repo", fakeRun)("HIMMEL-8");   // consumes "x", clean → recurse → count 0 → reclaim
  expect(calls).toBe(1);
  expect(await readFile(inbox, "utf8")).toBe("");
  expect(await readFile(inbox + ".consumed", "utf8")).toBe("0");
  await appendLine(inbox, JSON.stringify({ operator:true, text:"y" }));        // post-reclaim message reads from offset 0
  await makeRunFn(r, "/repo", fakeRun)("HIMMEL-8");
  expect(calls).toBe(2);
  expect((await peekPending(r, "HIMMEL-8")).count).toBe(0);
});

// The self-drain is the third consumer of the pending slice, and the only one
// that lacked the isHeld guard. A message landing mid-run is held by the
// coalescer WITH its resolved model override; if the drain consumed it first it
// ran with no override at all, so a spawn-low burst arriving while the same
// session was busy still went out on the default model.
test("clean-run self-drain SKIPS a coalescer-held session (the burst keeps its model)", async () => {
  const r = root(); await ensureSession(r, "HELD");
  await writeMeta(r, "HELD", { chat_id:9, status:"idle", last_run_pid:null, last_run_at:null, task_name:null, retry_at:null });
  const inbox = join(sessionDir(r,"HELD"), "inbox.jsonl");
  await appendLine(inbox, JSON.stringify({ operator:true, text:"first" }));
  let calls = 0;
  const fakeRun = async () => {
    calls++;
    if (calls === 1) await appendLine(inbox, JSON.stringify({ operator:true, text:"mid-run burst line" }));
    return { code:0, capped:false, pid:1 };
  };
  await makeRunFn(r, "/repo", fakeRun, 5000, undefined, 3, undefined, () => true)("HELD");
  expect(calls).toBe(1);                                  // drain skipped, did NOT eat the held line
  expect((await peekPending(r, "HELD")).count).toBe(1);   // still pending for the coalescer's dispatch
});

test("clean-run self-drain still runs when the session is NOT held", async () => {
  const r = root(); await ensureSession(r, "FREE");
  await writeMeta(r, "FREE", { chat_id:9, status:"idle", last_run_pid:null, last_run_at:null, task_name:null, retry_at:null });
  const inbox = join(sessionDir(r,"FREE"), "inbox.jsonl");
  await appendLine(inbox, JSON.stringify({ operator:true, text:"first" }));
  let calls = 0;
  const fakeRun = async () => {
    calls++;
    if (calls === 1) await appendLine(inbox, JSON.stringify({ operator:true, text:"mid-run line" }));
    return { code:0, capped:false, pid:1 };
  };
  await makeRunFn(r, "/repo", fakeRun)("FREE");           // default isHeld = () => false
  expect(calls).toBe(2);                                  // drained the mid-run line, as before
  expect((await peekPending(r, "FREE")).count).toBe(0);
});

test("reconcile clears a dead last_run_pid so the session isn't stuck busy", async () => {
  const r = root(); await ensureSession(r,"S");
  await writeMeta(r,"S",{chat_id:1,status:"running",last_run_pid:2147480000,last_run_at:null,task_name:null,retry_at:null});
  await reconcile(r, (_pid)=>false);
  expect((await readMeta(r,"S"))?.status).not.toBe("running");
});

test("deliverAllPending: runs idle + due-capped sessions; skips not-due-capped", async () => {
  const r = root();
  const baseMeta = { last_run_pid: null, last_run_at: null, task_name: null };

  // idle session with a pending inbox line
  await ensureSession(r, "IDLE");
  await writeMeta(r, "IDLE", { ...baseMeta, chat_id: 1, status: "idle", retry_at: null });
  await appendLine(join(sessionDir(r, "IDLE"), "inbox.jsonl"), JSON.stringify({ text: "do it" }));

  // capped with FUTURE retry_at (not due) with a pending line
  await ensureSession(r, "CAPPED-FUTURE");
  await writeMeta(r, "CAPPED-FUTURE", { ...baseMeta, chat_id: 2, status: "capped", retry_at: "2099-01-01T00:00:00Z" });
  await appendLine(join(sessionDir(r, "CAPPED-FUTURE"), "inbox.jsonl"), JSON.stringify({ text: "skip me" }));

  // capped with PAST retry_at (due) with a pending line
  await ensureSession(r, "CAPPED-DUE");
  await writeMeta(r, "CAPPED-DUE", { ...baseMeta, chat_id: 3, status: "capped", retry_at: "2020-01-01T00:00:00Z" });
  await appendLine(join(sessionDir(r, "CAPPED-DUE"), "inbox.jsonl"), JSON.stringify({ text: "retry me" }));

  const ran: string[] = [];
  const mockRunFn = async (s: string) => { ran.push(s); };
  const now = new Date("2026-01-01T00:00:00Z");
  await deliverAllPending(r, mockRunFn, now, () => sessionsList(r));

  expect(ran).toContain("IDLE");
  expect(ran).toContain("CAPPED-DUE");
  expect(ran).not.toContain("CAPPED-FUTURE");
});

// helper: list session dirs (mirrors sessionsList in poller.ts)
async function sessionsList(root: string): Promise<string[]> {
  const { readdir } = await import("node:fs/promises");
  const { join } = await import("node:path");
  try { return await readdir(join(root, "sessions")); } catch { return []; }
}

test("guarded: overlapping calls are dropped; re-entry works after in-flight resolves", async () => {
  let counter = 0;
  let resolve!: () => void;
  // Slow task: waits on a manually-controlled promise, then increments counter.
  const task = () => new Promise<void>((res) => { resolve = res; }).then(() => { counter++; });
  const fn = guarded(task);

  fn();                    // starts the first invocation (in-flight)
  fn();                    // overlaps, must be a no-op (dropped)
  expect(counter).toBe(0); // task not done yet

  resolve();               // complete the first invocation
  // Flush enough microtask ticks: promise .then (counter++) → .catch → .finally (clears flag).
  for (let i = 0; i < 5; i++) await Promise.resolve();

  expect(counter).toBe(1); // exactly one run completed

  // Re-entry: in-flight flag is cleared, so calling again should start a new run.
  fn();                    // starts second invocation
  resolve();               // resolve it immediately
  for (let i = 0; i < 5; i++) await Promise.resolve();

  expect(counter).toBe(2); // second run completed
});

// --- photo+caption forwarding in poller mode ---

test("ingest photo+caption: caption becomes text, image_path recorded, largest size fetched", async () => {
  const r = root();
  const fetched: string[] = [];
  const fetchImage = async (file_id: string, _uid: number) => { fetched.push(file_id); return "/tmp/att/42.jpg"; };
  const upd = { update_id: 42, message: { chat:{id:1}, from:{id:1}, caption: "add milk to shopping list",
    photo: [{ file_id: "small" }, { file_id: "big" }] } };
  await ingestUpdates(r, [upd], allowAll, fetchImage);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(1);
  expect(lines[0].text).toBe("add milk to shopping list");
  expect(lines[0].image_path).toBe("/tmp/att/42.jpg");
  expect(fetched).toEqual(["big"]);                  // largest size = last array element
});

test("ingest caption-less photo: text falls back to [photo] (run prompt stays non-empty)", async () => {
  const r = root();
  const upd = { update_id: 7, message: { chat:{id:1}, from:{id:1}, photo: [{ file_id: "f" }] } };
  await ingestUpdates(r, [upd], allowAll, async () => "/tmp/att/7.jpg");
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines[0].text).toBe("[photo]");
  expect(lines[0].image_path).toBe("/tmp/att/7.jpg");
});

test("ingest photo when download fails: caption still forwarded, no image_path", async () => {
  const r = root();
  const upd = { update_id: 8, message: { chat:{id:1}, from:{id:1}, caption: "whiteboard", photo: [{ file_id: "f" }] } };
  await ingestUpdates(r, [upd], allowAll, async () => null);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(1);
  expect(lines[0].text).toBe("whiteboard");
  expect(lines[0].image_path).toBeUndefined();
});

test("ingest photo from a gated-out sender: never downloaded, never appended", async () => {
  const r = root();
  let called = 0;
  const upd = { update_id: 9, message: { chat:{id:9}, from:{id:9}, photo: [{ file_id: "f" }] } };
  await ingestUpdates(r, [upd], (id)=>id===1, async () => { called++; return "/x.jpg"; });
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(0);
  expect(called).toBe(0);                            // allow gate runs BEFORE the download
  expect(await loadOffset(r)).toBe(10);              // still confirmed/seen
});

test("ingest with no fetchImage wired: photo forwarded text-only (no crash)", async () => {
  const r = root();
  const upd = { update_id: 11, message: { chat:{id:1}, from:{id:1}, caption: "c", photo: [{ file_id: "f" }] } };
  await ingestUpdates(r, [upd], allowAll);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines[0].text).toBe("c");
  expect(lines[0].image_path).toBeUndefined();
});

test("ingest still drops stickers/service messages (no text, no photo)", async () => {
  const r = root();
  const upd = { update_id: 12, message: { chat:{id:1}, from:{id:1}, sticker: { file_id: "s" } } };
  await ingestUpdates(r, [upd], allowAll, async () => "/never.jpg");
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(0);
});

test("handleInbound forwards image_path into the session inbox line", async () => {
  const r = root();
  await handleInbound(r, { from: 1, chat_id: 1, text: "look at this", ts: 5, image_path: "/tmp/att/42.jpg" }, async () => {});
  const lines = await readNewLines(join(sessionDir(r, "__chat__"), "inbox.jsonl"), join(sessionDir(r, "__chat__"), "inbox.jsonl.cursor.test"));
  expect(lines.length).toBe(1);
  expect(lines[0].image_path).toBe("/tmp/att/42.jpg");
  expect(lines[0].text).toBe("look at this");
});

// --- document/PDF forwarding in poller mode ---

test("ingest document+caption: caption becomes text, document_path + document_name recorded", async () => {
  const r = root();
  const fetched: string[] = [];
  const fetchDoc = async (file_id: string, _uid: number, name: string) => { fetched.push(file_id + ":" + name); return "/tmp/att/42.pdf"; };
  const upd = { update_id: 42, message: { chat:{id:1}, from:{id:1}, caption: "blood test results",
    document: { file_id: "doc1", file_name: "results.pdf", mime_type: "application/pdf" } } };
  await ingestUpdates(r, [upd], allowAll, undefined, undefined, fetchDoc);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(1);
  expect(lines[0].text).toBe("blood test results");
  expect(lines[0].document_path).toBe("/tmp/att/42.pdf");
  expect(lines[0].document_name).toBe("results.pdf");
  expect(fetched).toEqual(["doc1:results.pdf"]);
});

test("ingest caption-less document: text falls back to [document: name]", async () => {
  const r = root();
  const upd = { update_id: 7, message: { chat:{id:1}, from:{id:1}, document: { file_id: "f", file_name: "scan.pdf" } } };
  await ingestUpdates(r, [upd], allowAll, undefined, undefined, async () => "/tmp/att/7.pdf");
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines[0].text).toBe("[document: scan.pdf]");
  expect(lines[0].document_path).toBe("/tmp/att/7.pdf");
  expect(lines[0].document_name).toBe("scan.pdf");
});

test("ingest document when download fails: caption still forwarded, no document_path", async () => {
  const r = root();
  const upd = { update_id: 8, message: { chat:{id:1}, from:{id:1}, caption: "referral", document: { file_id: "f", file_name: "r.pdf" } } };
  await ingestUpdates(r, [upd], allowAll, undefined, undefined, async () => null);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(1);
  expect(lines[0].text).toBe("referral");
  expect(lines[0].document_path).toBeUndefined();
});

test("ingest document from a gated-out sender: never downloaded, never appended", async () => {
  const r = root();
  let called = 0;
  const upd = { update_id: 9, message: { chat:{id:9}, from:{id:9}, document: { file_id: "f", file_name: "x.pdf" } } };
  await ingestUpdates(r, [upd], (id)=>id===1, undefined, undefined, async () => { called++; return "/x.pdf"; });
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(0);
  expect(called).toBe(0);
  expect(await loadOffset(r)).toBe(10);
});

test("ingest with no fetchDoc wired: document forwarded text-only (no crash)", async () => {
  const r = root();
  const upd = { update_id: 11, message: { chat:{id:1}, from:{id:1}, caption: "c", document: { file_id: "f", file_name: "d.pdf" } } };
  await ingestUpdates(r, [upd], allowAll);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines[0].text).toBe("c");
  expect(lines[0].document_path).toBeUndefined();
});

test("handleInbound forwards document_path + document_name into the session inbox line", async () => {
  const r = root();
  await handleInbound(r, { from: 1, chat_id: -50, text: "file this", ts: 5, document_path: "/tmp/att/42.pdf", document_name: "results.pdf" }, async () => {}, undefined, spawnHighTriage);
  const lines = await readNewLines(join(sessionDir(r, "group_-50"), "inbox.jsonl"), join(sessionDir(r, "group_-50"), "inbox.jsonl.cursor.test"));
  expect(lines.length).toBe(1);
  expect(lines[0].document_path).toBe("/tmp/att/42.pdf");
  expect(lines[0].document_name).toBe("results.pdf");
  expect(lines[0].text).toBe("file this");
});

test("ingest document whose download fails notifies the operator (never a silent drop)", async () => {
  const r = root();
  const notices: Array<[number, string]> = [];
  const notifyDocFail = async (chatId: number, name: string) => { notices.push([chatId, name]); };
  const upd = { update_id: 13, message: { chat:{id:-50}, from:{id:1}, document: { file_id: "f", file_name: "scan.pdf" } } };
  await ingestUpdates(r, [upd], allowAll, undefined, undefined, async () => null, notifyDocFail);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines[0].document_path).toBeUndefined();    // degraded to caption-only
  expect(notices).toEqual([[-50, "scan.pdf"]]);      // but the operator was told
});

test("ingest a successful document download does NOT notify failure", async () => {
  const r = root();
  let notified = 0;
  const upd = { update_id: 14, message: { chat:{id:-50}, from:{id:1}, document: { file_id: "f", file_name: "ok.pdf" } } };
  await ingestUpdates(r, [upd], allowAll, undefined, undefined, async () => "/tmp/att/14.pdf", async () => { notified++; });
  expect(notified).toBe(0);
});

test("ingest a mixed batch (photo + document) lands both with their own attachment paths", async () => {
  const r = root();
  const photoUpd = { update_id: 20, message: { chat:{id:1}, from:{id:1}, caption: "pic", photo: [{ file_id: "p" }] } };
  const docUpd = { update_id: 21, message: { chat:{id:1}, from:{id:1}, caption: "doc", document: { file_id: "d", file_name: "x.pdf" } } };
  await ingestUpdates(r, [photoUpd, docUpd], allowAll, async () => "/tmp/att/20.jpg", undefined, async () => "/tmp/att/21.pdf");
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  const byText = Object.fromEntries(lines.map((l: any) => [l.text, l]));
  expect(byText["pic"].image_path).toBe("/tmp/att/20.jpg");
  expect(byText["pic"].document_path).toBeUndefined();
  expect(byText["doc"].document_path).toBe("/tmp/att/21.pdf");
  expect(byText["doc"].image_path).toBeUndefined();
  expect(await loadOffset(r)).toBe(22);              // offset advanced past both
});

test("makeRunFn resolves the chat's vault and threads it into the run prompt (wiring seam)", async () => {
  const r = root(); await ensureSession(r, "group_-50");
  await writeMeta(r, "group_-50", freshMeta(-50));
  await appendLine(join(sessionDir(r, "group_-50"), "inbox.jsonl"), JSON.stringify({ text: "file this", document_path: "/att/x.pdf", document_name: "x.pdf" }));
  let captured = "";
  const runImpl = async (prompt: string) => { captured = prompt; return { code: 0, capped: false, pid: 1 }; };
  const vaultFor = (chatId: number) => chatId === -50 ? "/salus" : null;
  await makeRunFn(r, "/repo", runImpl, 5000, undefined, 3, vaultFor)("group_-50");
  expect(captured).toContain("/salus");
  expect(captured).toContain("document_path");
});

test("makeRunFn with no vault for the chat threads no file-into-vault clause", async () => {
  const r = root(); await ensureSession(r, "group_-99");
  await writeMeta(r, "group_-99", freshMeta(-99));
  await appendLine(join(sessionDir(r, "group_-99"), "inbox.jsonl"), JSON.stringify({ text: "hi" }));
  let captured = "";
  const runImpl = async (prompt: string) => { captured = prompt; return { code: 0, capped: false, pid: 1 }; };
  const vaultFor = (_chatId: number) => null;
  await makeRunFn(r, "/repo", runImpl, 5000, undefined, 3, vaultFor)("group_-99");
  expect(captured).not.toContain("file the document's content into the Obsidian vault");
});

// --- the three spawn routes (cwd / vault / neither) ---
// One spy shape for all three: capture every arg runImpl receives so the branch
// is asserted on what actually reaches the spawn, not on an intermediate.
type SpawnSpy = { prompt: string; cwd: string; mode?: string; extraEnv?: Record<string, string> };
const spawnSpy = () => {
  const seen: SpawnSpy = { prompt: "", cwd: "" };
  const runImpl = async (prompt: string, cwd: string, mode?: any, _lane?: any, _model?: any, _settings?: any, _observe?: any, extraEnv?: any) => {
    seen.prompt = prompt; seen.cwd = cwd; seen.mode = mode; seen.extraEnv = extraEnv;
    return { code: 0, capped: false, pid: 1 };
  };
  return { seen, runImpl };
};
// A cwd route is only honoured when the target carries a read-only floor
// (.claude/settings.json, CR codex-adv-1), so route tests need a REAL dir.
const flooredRepo = (() => {
  const d = mkdtempSync(join(tmpdir(), "cr-floored-repo-"));
  mkdirSync(join(d, ".claude", "hooks"), { recursive: true });
  writeFileSync(join(d, ".claude", "hooks", "guard.py"), "#");
  writeFileSync(join(d, ".claude", "settings.json"), JSON.stringify(
    { hooks: { PreToolUse: [{ matcher: "Bash", hooks: [{ type: "command", command: "python .claude/hooks/guard.py" }] }] } }));
  return d;
})();
const seedChat = async (r: string, session: string, chatId: number) => {
  await ensureSession(r, session);
  await writeMeta(r, session, freshMeta(chatId));
  await appendLine(join(sessionDir(r, session), "inbox.jsonl"), JSON.stringify({ text: "how's the mint tent?" }));
};

test("makeRunFn: a cwd-routed chat spawns in that repo, dontAsk, with the GGS markers", async () => {
  const r = root(); await seedChat(r, "group_-5245475441", -5245475441);
  const { seen, runImpl } = spawnSpy();
  const cwdFor = (c: number) => c === -5245475441 ? flooredRepo : null;
  await makeRunFn(r, "/repo", runImpl, 5000, undefined, 3, undefined, undefined, cwdFor)("group_-5245475441");
  expect(seen.cwd).toBe(flooredRepo);
  expect(seen.mode).toBe("dontAsk");
  expect(seen.extraEnv).toEqual({ HERMES_BOUNDED_RUN: "1", GGS_ROLE: "readonly", HIMMEL_BRIDGE_CHAT: "-5245475441" });
  expect(seen.prompt).not.toContain("into the Obsidian vault");
});

test("makeRunFn: a vault chat is unchanged — vault cwd, bypass, and NO GGS markers", async () => {
  const r = root(); await seedChat(r, "group_-50", -50);
  const { seen, runImpl } = spawnSpy();
  const vaultFor = (c: number) => c === -50 ? "/salus" : null;
  await makeRunFn(r, "/repo", runImpl, 5000, undefined, 3, vaultFor, undefined, () => null)("group_-50");
  expect(seen.cwd).toBe("/salus");
  expect(seen.mode).toBe("dontAsk");
  expect(seen.extraEnv).toEqual({ HIMMEL_BRIDGE_CHAT: "-50" });
  expect(seen.prompt).toContain("into the Obsidian vault");
});

test("T19 (e, f): a legacy chat spawns bypassPermissions with the legacy flag; an unlisted chat keeps dontAsk and no flag", async () => {
  const r = root();
  await seedChat(r, "group_-60", -60); await seedChat(r, "group_-61", -61); await seedChat(r, "group_-5245475441", -5245475441);
  const seen: Record<string, { mode?: string; extraEnv?: Record<string, string>; legacy?: boolean }> = {};
  const runImpl = async (_p: string, _c: string, mode?: PermissionMode, _l?: undefined, _m?: string, _s?: string, _o?: undefined, extraEnv?: Record<string, string>, _mc?: string, bridgeSpawn?: BridgeSpawn) => {
    seen[String(bridgeSpawn?.chat)] = { mode, extraEnv, legacy: bridgeSpawn?.legacy };
    return { code: 0, capped: false, pid: 1 };
  };
  const vaultFor = (c: number) => (c === -60 || c === -61) ? "/salus" : null;
  const cwdFor = (c: number) => c === -5245475441 ? flooredRepo : null;
  const legacyFor = (c: number | null) => c === -60 || c === -5245475441;
  const run = makeRunFn(r, "/repo", runImpl, 5000, undefined, 3, vaultFor, undefined, cwdFor, undefined, undefined, legacyFor);
  await run("group_-60"); await run("group_-61"); await run("group_-5245475441");
  expect(seen["-60"]).toEqual({ mode: "bypassPermissions", extraEnv: { HIMMEL_BRIDGE_CHAT: "-60", HIMMEL_BRIDGE_LEGACY: "1" }, legacy: true });
  expect(seen["-5245475441"]).toEqual({ mode: "bypassPermissions", extraEnv: { HERMES_BOUNDED_RUN: "1", GGS_ROLE: "readonly", HIMMEL_BRIDGE_CHAT: "-5245475441", HIMMEL_BRIDGE_LEGACY: "1" }, legacy: true });
  expect(seen["-61"]).toEqual({ mode: "dontAsk", extraEnv: { HIMMEL_BRIDGE_CHAT: "-61" }, legacy: false });
});

test("makeRunFn: an unrouted chat keeps repoCwd, no permission mode, no markers", async () => {
  const r = root(); await seedChat(r, "group_-99", -99);
  const { seen, runImpl } = spawnSpy();
  await makeRunFn(r, "/repo", runImpl, 5000, undefined, 3, () => null, undefined, () => null)("group_-99");
  expect(seen.cwd).toBe("/repo");
  expect(seen.mode).toBeUndefined();
  expect(seen.extraEnv).toEqual({ HIMMEL_BRIDGE_CHAT: "-99" });
});

// defaultVault is pinned live, so vaultFor returns non-null for EVERY chat,
// including the tent groups. Without suppression the cwd route would still carry
// the Obsidian filing clause into a code repo (spec §3.A.1).
test("makeRunFn: cwd wins over an inherited defaultVault and suppresses the filing clause", async () => {
  const r = root(); await seedChat(r, "group_-5553924158", -5553924158);
  const { seen, runImpl } = spawnSpy();
  await makeRunFn(r, "/repo", runImpl, 5000, undefined, 3, () => "/luna", undefined, () => flooredRepo)("group_-5553924158");
  expect(seen.cwd).toBe(flooredRepo);
  expect(seen.prompt).not.toContain("into the Obsidian vault");
  expect(seen.prompt).toContain("Do NOT file it anywhere");
});

// An empty-string cwd in access.json must read as "unset", not as cwd "",
// the same normalization the vault branch already does.
test("makeRunFn: a blank cwd falls back to repoCwd with no bypass", async () => {
  const r = root(); await seedChat(r, "group_-77", -77);
  const { seen, runImpl } = spawnSpy();
  await makeRunFn(r, "/repo", runImpl, 5000, undefined, 3, () => null, undefined, () => "")("group_-77");
  expect(seen.cwd).toBe("/repo");
  expect(seen.mode).toBeUndefined();
  expect(seen.extraEnv).toEqual({ HIMMEL_BRIDGE_CHAT: "-77" });
});

test("safeExt: keeps plain extensions, rejects Telegram-controlled traversal/query shapes", async () => {
  const { safeExt } = await import("./poller");
  expect(safeExt("photos/file_1.jpg")).toBe(".jpg");
  expect(safeExt("photos/file_1.PNG")).toBe(".PNG");
  expect(safeExt("photos/file_1")).toBe(".jpg");                       // no extension → fallback
  expect(safeExt("x./../../tmp/evil")).toBe(".jpg");                   // subpath in ext → fallback
  expect(safeExt("photos/file.jpg?redirect=evil.php?x")).toBe(".jpg"); // query chars (NTFS-invalid) → fallback
  expect(safeExt("voice/file_5.oga", ".oga")).toBe(".oga");            // voice keeps its real extension
  expect(safeExt("voice/file_5", ".oga")).toBe(".oga");                // voice fallback is caller-supplied
});

// --- voice-note transcription in poller mode ---

test("ingest voice: transcript becomes text with [voice transcript] prefix, file_id + chat_id passed through", async () => {
  const r = root();
  const calls: Array<[string, number, number]> = [];
  const fetchVoice = async (file_id: string, uid: number, chat_id: number) => { calls.push([file_id, uid, chat_id]); return "remind me to renew my passport"; };
  const upd = { update_id: 20, message: { chat:{id:1}, from:{id:1}, voice: { file_id: "v1", duration: 3 } } };
  await ingestUpdates(r, [upd], allowAll, undefined, fetchVoice);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(1);
  expect(lines[0].text).toBe("[voice transcript] remind me to renew my passport");
  expect(calls).toEqual([["v1", 20, 1]]);
});

test("ingest audio file (m.audio) is accepted like voice, caption prepended", async () => {
  const r = root();
  const upd = { update_id: 21, message: { chat:{id:1}, from:{id:1}, caption: "meeting recording", audio: { file_id: "a1" } } };
  await ingestUpdates(r, [upd], allowAll, undefined, async () => "agenda item one");
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines[0].text).toBe("meeting recording\n[voice transcript] agenda item one");
});

test("ingest voice when transcription fails: not forwarded (closure owns the error reply), offset still advances", async () => {
  const r = root();
  const upd = { update_id: 22, message: { chat:{id:1}, from:{id:1}, voice: { file_id: "v" } } };
  await ingestUpdates(r, [upd], allowAll, undefined, async () => null);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(0);
  expect(await loadOffset(r)).toBe(23);              // confirmed, no retry loop on a bad voice note
});

test("ingest voice when fetchVoice throws: degrades to a skip, no crash", async () => {
  const r = root();
  const upd = { update_id: 23, message: { chat:{id:1}, from:{id:1}, voice: { file_id: "v" } } };
  await ingestUpdates(r, [upd], allowAll, undefined, async () => { throw new Error("whisper exploded"); });
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(0);
  expect(await loadOffset(r)).toBe(24);
});

test("ingest voice from a gated-out sender: never fetched/transcribed, never appended", async () => {
  const r = root();
  let called = 0;
  const upd = { update_id: 24, message: { chat:{id:9}, from:{id:9}, voice: { file_id: "v" } } };
  await ingestUpdates(r, [upd], (id)=>id===1, undefined, async () => { called++; return "secret"; });
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(0);
  expect(called).toBe(0);
  expect(await loadOffset(r)).toBe(25);
});

test("ingest voice with no fetchVoice wired: dropped like other unsupported media (no crash)", async () => {
  const r = root();
  const upd = { update_id: 25, message: { chat:{id:1}, from:{id:1}, voice: { file_id: "v" } } };
  await ingestUpdates(r, [upd], allowAll);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(0);
});

// makeFetchVoice. The production closure that OWNS the acceptance
// ("explicit error reply on every failure, never a silent drop, never throws")

const voiceDeps = (over: Partial<Parameters<typeof makeFetchVoice>[0]> = {}) => {
  const failed: number[] = [];
  const deps = {
    getFile: async (_id: string) => "voice/file_5.oga",
    download: async (_fp: string, _dest: string) => true,
    transcribe: async (_p: string) => "hello",
    sendFail: async (chat_id: number) => { failed.push(chat_id); },
    attachmentsDir: root(),
    ...over,
  };
  return { deps, failed };
};

test("makeFetchVoice success: returns transcript, dest keyed by update_id + real extension, no error reply", async () => {
  const dests: string[] = [];
  const { deps, failed } = voiceDeps({ download: async (_fp, dest) => { dests.push(dest); return true; } });
  const fv = makeFetchVoice(deps);
  expect(await fv("f", 30, 7)).toBe("hello");
  expect(failed.length).toBe(0);
  expect(dests[0].endsWith("30.oga")).toBe(true);
});

test("makeFetchVoice: getFile null → error reply sent, returns null", async () => {
  const { deps, failed } = voiceDeps({ getFile: async () => null });
  expect(await makeFetchVoice(deps)("f", 31, 7)).toBeNull();
  expect(failed).toEqual([7]);
});

test("makeFetchVoice: download failure → error reply sent, returns null", async () => {
  const { deps, failed } = voiceDeps({ download: async () => false });
  expect(await makeFetchVoice(deps)("f", 32, 7)).toBeNull();
  expect(failed).toEqual([7]);
});

test("makeFetchVoice: transcription null → error reply sent, returns null", async () => {
  const { deps, failed } = voiceDeps({ transcribe: async () => null });
  expect(await makeFetchVoice(deps)("f", 33, 7)).toBeNull();
  expect(failed).toEqual([7]);
});

test("makeFetchVoice: empty/whitespace transcript → error reply sent, returns null (contract owned by the closure, not transcribe())", async () => {
  const { deps, failed } = voiceDeps({ transcribe: async () => "   " });
  expect(await makeFetchVoice(deps)("f", 36, 7)).toBeNull();
  expect(failed).toEqual([7]);
});

test("makeFetchVoice: thrown getFile (network/timeout) STILL replies — never a silent drop, never throws", async () => {
  const { deps, failed } = voiceDeps({ getFile: async () => { throw new Error("AbortError: timeout"); } });
  expect(await makeFetchVoice(deps)("f", 34, 7)).toBeNull();
  expect(failed).toEqual([7]);
});

test("makeFetchVoice: sendFail itself throwing is swallowed (logged), null still returned", async () => {
  const { deps } = voiceDeps({ getFile: async () => null, sendFail: async () => { throw new Error("telegram down"); } });
  expect(await makeFetchVoice(deps)("f", 35, 7)).toBeNull();
});

// --- photo download non-blocking for ingest loop ---

test("mixed batch — photo and text in same batch both land in inbox; offset advances for both", async () => {
  // Regression guard for the refactor: non-photo messages must not be lost when
  // a photo is present in the same batch, and offset must cover all updates.
  const r = root();
  const fetchImage: FetchImageFn = async () => "/tmp/att/100.jpg";

  const updates = [
    { update_id: 100, message: { chat:{id:1}, from:{id:1}, photo: [{ file_id: "f1" }], caption: "look" } },
    { update_id: 101, message: { chat:{id:1}, from:{id:1}, text: "after photo" } },
  ];

  await ingestUpdates(r, updates, allowAll, fetchImage);

  const lines = await readNewLines(join(r, "inbound.jsonl"), join(r, "inbound.jsonl.cursor"));
  expect(lines.length).toBe(2);
  expect(lines.some((l) => l.text === "after photo")).toBe(true);
  const photoLine = lines.find((l) => l.update_id === 100);
  expect(photoLine?.image_path).toBe("/tmp/att/100.jpg");
  expect(await loadOffset(r)).toBe(102);
});

test("consumer contract — image_path in inbox entry points to a file that exists at write time", async () => {
  // This test verifies that we only write image_path once the download promise has resolved
  // (the consumer, a bounded claude run, reads the inbox entry after download is done).
  const r = root();
  const written: Array<{ image_path?: string; resolvedBefore: boolean }> = [];
  let downloadResolved = false;

  const fetchImage: FetchImageFn = async (_file_id, _uid) => {
    // Simulate async download delay
    await new Promise<void>((res) => setTimeout(res, 5));
    downloadResolved = true;
    return "/tmp/att/200.jpg";
  };

  const upd = { update_id: 200, message: { chat:{id:1}, from:{id:1}, photo: [{ file_id: "f" }], caption: "snap" } };
  await ingestUpdates(r, [upd], allowAll, fetchImage);

  const lines = await readNewLines(join(r, "inbound.jsonl"), join(r, "inbound.jsonl.cursor"));
  expect(lines.length).toBe(1);
  // image_path is written (download succeeded), and the download had resolved before the entry was written
  expect(lines[0].image_path).toBe("/tmp/att/200.jpg");
  expect(downloadResolved).toBe(true);   // download was awaited before the inbox entry was appended
});

test("a batch of N photos does not delay getUpdates by N × file-fetch timeout (concurrent downloads)", async () => {
  const r = root();
  const ORDER: string[] = [];
  // Three slow fetches, each takes 10ms but they run concurrently
  const slowFetch: FetchImageFn = async (file_id, _uid) => {
    ORDER.push(`start:${file_id}`);
    await new Promise<void>((res) => setTimeout(res, 10));
    ORDER.push(`end:${file_id}`);
    return `/tmp/${file_id}.jpg`;
  };
  const updates = [
    { update_id: 300, message: { chat:{id:1}, from:{id:1}, photo: [{ file_id: "a" }] } },
    { update_id: 301, message: { chat:{id:1}, from:{id:1}, photo: [{ file_id: "b" }] } },
    { update_id: 302, message: { chat:{id:1}, from:{id:1}, photo: [{ file_id: "c" }] } },
  ];
  await ingestUpdates(r, updates, allowAll, slowFetch);
  // All three downloads started before any ended (concurrency, not sequential)
  const startIdx = (id: string) => ORDER.indexOf(`start:${id}`);
  const endIdx   = (id: string) => ORDER.indexOf(`end:${id}`);
  // All starts should appear before the first end, i.e., all three kicked off concurrently
  const firstEnd = Math.min(endIdx("a"), endIdx("b"), endIdx("c"));
  expect(startIdx("a")).toBeLessThan(firstEnd);
  expect(startIdx("b")).toBeLessThan(firstEnd);
  expect(startIdx("c")).toBeLessThan(firstEnd);
  // All three inbox entries written
  const lines = await readNewLines(join(r, "inbound.jsonl"), join(r, "inbound.jsonl.cursor"));
  expect(lines.length).toBe(3);
});

// oga cleanup after transcription

test("makeFetchVoice: oga source file is unlinked after successful transcription (no dead-weight audio)", async () => {
  const unlinked: string[] = [];
  const { deps } = voiceDeps({
    transcribe: async (p: string) => { unlinked.push(p); return "hello"; },
  });
  // transcribe() mock records the path; in production unlink happens inside
  // makeFetchVoice after transcribe() returns. We verify the path is the dest.
  const fv = makeFetchVoice(deps);
  const result = await fv("f", 40, 7);
  expect(result).toBe("hello");
  // The dest path passed to transcribe is the .oga file that makeFetchVoice unlinks.
  expect(unlinked[0]).toMatch(/40/);
  expect(unlinked[0]).toMatch(/\.oga$/);
});

// caption forwarded when voice transcription fails

test("ingest voice with caption: caption + [voice transcript unavailable] forwarded when transcription fails", async () => {
  const r = root();
  const upd = {
    update_id: 50,
    message: { chat: { id: 1 }, from: { id: 1 }, voice: { file_id: "v" }, caption: "check this out" },
  };
  await ingestUpdates(r, [upd], allowAll, undefined, async () => null);
  const lines = await readNewLines(join(r, "inbound.jsonl"), join(r, "inbound.jsonl.cursor"));
  // caption MUST be forwarded even though transcription failed, operator context preserved
  expect(lines.length).toBe(1);
  expect(lines[0].text).toContain("check this out");
  expect(lines[0].text).toContain("[voice transcript unavailable]");
});

test("ingest voice without caption: skipped when transcription fails (no caption to forward)", async () => {
  const r = root();
  const upd = { update_id: 51, message: { chat: { id: 1 }, from: { id: 1 }, voice: { file_id: "v" } } };
  await ingestUpdates(r, [upd], allowAll, undefined, async () => null);
  const lines = await readNewLines(join(r, "inbound.jsonl"), join(r, "inbound.jsonl.cursor"));
  expect(lines.length).toBe(0);   // no caption → nothing to forward
});

// --- attachments GC ---
// Helpers to write a file with a back-dated mtime so sweep can age it out.

async function writeStale(dir: string, name: string, ageMs: number): Promise<string> {
  await mkdir(dir, { recursive: true });
  const p = join(dir, name);
  await writeFile(p, "data");
  const t = new Date(Date.now() - ageMs);
  await utimes(p, t, t);
  return p;
}

async function writeFresh(dir: string, name: string): Promise<string> {
  await mkdir(dir, { recursive: true });
  const p = join(dir, name);
  await writeFile(p, "data");
  return p;
}

test("sweepAttachments: removes files older than the retention window", async () => {
  const dir = mkdtempSync(join(tmpdir(), "att-"));
  const old = await writeStale(dir, "42.jpg", 8 * 24 * 60 * 60 * 1000);  // 8 days old
  const count = await sweepAttachments(dir, 7 * 24 * 60 * 60 * 1000);
  expect(count).toBe(1);
  let gone = false;
  try { await readFile(old); } catch { gone = true; }
  expect(gone).toBe(true);
});

test("sweepAttachments: keeps files younger than the retention window", async () => {
  const dir = mkdtempSync(join(tmpdir(), "att-"));
  const fresh = await writeFresh(dir, "99.jpg");
  const count = await sweepAttachments(dir, 7 * 24 * 60 * 60 * 1000);
  expect(count).toBe(0);
  const contents = await readFile(fresh, "utf8");
  expect(contents).toBe("data");
});

test("sweepAttachments: mixed stale and fresh — only stale removed", async () => {
  const dir = mkdtempSync(join(tmpdir(), "att-"));
  await writeStale(dir, "old1.jpg", 10 * 24 * 60 * 60 * 1000);
  await writeStale(dir, "old2.oga", 8 * 24 * 60 * 60 * 1000);
  const fresh = await writeFresh(dir, "new.jpg");
  const count = await sweepAttachments(dir, 7 * 24 * 60 * 60 * 1000);
  expect(count).toBe(2);
  const stillThere = await readFile(fresh, "utf8");
  expect(stillThere).toBe("data");
});

test("sweepAttachments: absent dir returns 0 without throwing", async () => {
  const dir = join(tmpdir(), "att-nonexistent-" + Date.now());
  expect(await sweepAttachments(dir, 1000)).toBe(0);
});

test("sweepAttachments: empty dir returns 0", async () => {
  const dir = mkdtempSync(join(tmpdir(), "att-"));
  expect(await sweepAttachments(dir, 1000)).toBe(0);
});

test("resolveRetentionMs: only finite positive values override the default", () => {
  const DEFAULT = 7 * 24 * 60 * 60 * 1000;
  expect(resolveRetentionMs("3600000")).toBe(3600000);
  expect(resolveRetentionMs(undefined)).toBe(DEFAULT);
  expect(resolveRetentionMs("")).toBe(DEFAULT);
  expect(resolveRetentionMs("not-a-number")).toBe(DEFAULT);
  // negative would flip the cutoff into the future (sweep everything) and
  // collapse the daily timer interval, must fall back to the default
  expect(resolveRetentionMs("-1")).toBe(DEFAULT);
  expect(resolveRetentionMs("0")).toBe(DEFAULT);
  expect(resolveRetentionMs("Infinity")).toBe(DEFAULT);
});

// --- is_automatic_forward deduplication ---
// When a channel has a linked discussion group, Telegram sends TWO updates:
//   1. channel_post (the original, no is_automatic_forward)
//   2. message with is_automatic_forward: true (the auto-forwarded group copy)
// The poller must ingest (1) and drop (2) to avoid duplicate bounded runs.

test("ingest drops is_automatic_forward messages (linked-group copy); original channel_post still ingests", async () => {
  const r = root();
  const allow = (_fromId: number, chatId: number) => chatId === -1001234 || chatId === -1009876;
  await ingestUpdates(r, [
    // original channel post, must be ingested
    { update_id: 50, channel_post: { chat:{id:-1001234}, sender_chat:{id:-1001234}, text:"hello from channel" } },
    // auto-forwarded copy into the linked discussion group, must be DROPPED
    { update_id: 51, message: { chat:{id:-1009876}, from:{id:-1001234}, text:"hello from channel", is_automatic_forward: true } },
  ], allow);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(1);
  expect(lines[0].chat_id).toBe(-1001234);   // only the original channel post
  expect(lines[0].text).toBe("hello from channel");
  expect(await loadOffset(r)).toBe(52);       // both update_ids confirmed (offset advances past both)
});

test("ingest: is_automatic_forward: false is NOT dropped (regular forwarded messages pass through)", async () => {
  const r = root();
  await ingestUpdates(r, [
    { update_id: 60, message: { chat:{id:1}, from:{id:1}, text:"manually forwarded", is_automatic_forward: false } },
  ], allowAll);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(1);
  expect(lines[0].text).toBe("manually forwarded");
});

test("ingest: is_automatic_forward drop still advances the offset (no retry loop on dupe)", async () => {
  const r = root();
  await ingestUpdates(r, [
    { update_id: 70, message: { chat:{id:-50}, from:{id:1}, text:"dupe", is_automatic_forward: true } },
  ], allowAll);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines.length).toBe(0);
  expect(await loadOffset(r)).toBe(71);   // confirmed, no re-delivery
});

// --- remote auto-actions (forwarded/caption bits + /arm routing) ---

test("ingest marks forwarded (from a forward marker) + caption explicitly on each record", async () => {
  const r = root();
  await ingestUpdates(r, [
    { update_id: 1, message: { chat:{id:5}, from:{id:5}, text:"/arm HIMMEL-1", forward_origin:{type:"user"} } },
    { update_id: 2, message: { chat:{id:5}, from:{id:5}, text:"/arm HIMMEL-2" } },                     // typed, not forwarded
    { update_id: 3, message: { chat:{id:5}, from:{id:5}, text:"legacy fwd", forward_date: 123 } },     // deprecated marker
  ], allowAll);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines[0].forwarded).toBe(true);  expect(lines[0].caption).toBe(false);
  expect(lines[1].forwarded).toBe(false); expect(lines[1].caption).toBe(false);
  expect(lines[2].forwarded).toBe(true);
});

test("ingest marks caption=true when the text came from a media caption (not m.text)", async () => {
  const r = root();
  const fetchImg: FetchImageFn = async () => "/tmp/x.jpg";
  await ingestUpdates(r, [
    { update_id: 1, message: { chat:{id:5}, from:{id:5}, caption:"/arm HIMMEL-1", photo:[{file_id:"a"}] } },
  ], allowAll, fetchImg);
  const lines = await readNewLines(join(r,"inbound.jsonl"), join(r,"inbound.jsonl.cursor"));
  expect(lines[0].caption).toBe(true);
  expect(lines[0].forwarded).toBe(false);
});

const autoGate = (ops: string[], fired: any[], authorize: (from: number, chat_id: number) => boolean = () => true) => ({
  enabledOps: new Set(ops),
  authorize,
  fire: (msg: any, route: any) => { fired.push({ msg, route }); },
});

test("handleInbound routes a DM + operator + typed + enabled /arm to the auto fire, NOT run", async () => {
  const r = root(); const fired: any[] = []; let ran = false;
  await handleInbound(r, { from:5, chat_id:5, text:"/arm HIMMEL-1", ts: Math.floor(Date.now() / 1000), forwarded:false, caption:false },
    async () => { ran = true; }, autoGate(["arm-resume"], fired));
  expect(fired.length).toBe(1);
  expect(fired[0].route.op).toBe("arm-resume");
  expect(ran).toBe(false);
});

test("handleInbound: a /config restore line with its code never reaches an inbox or a run", async () => {
  for (const msg of [
    { from: 5, chat_id: 5, text: "/config restore 20261031T120000Z-ab12 123456", forwarded: false, caption: false },
    // Not eligible (forwarded, or from a group): still consumed, the helper never runs.
    { from: 5, chat_id: 5, text: "/config restore 20261031T120000Z-ab12 123456", forwarded: true, caption: false },
    { from: 9, chat_id: -50, text: "/config restore 20261031T120000Z-ab12 123456", forwarded: false, caption: false },
  ]) {
    const r = root(); const fired: any[] = []; const ran: string[] = []; const calls: string[][] = [];
    const configRestore = makeConfigRestoreGate({
      access: () => ({ allowFrom: ["5"] }), enrolled: () => true,
      run: async (args) => { calls.push(args); return { code: 0, stdout: "result=restored\n" }; },
      reply: async () => {}, log: () => {},
    });
    await handleInbound(r, { ...msg, ts: Math.floor(Date.now() / 1000) }, async (s) => { ran.push(s); },
      { ...autoGate([], fired), configRestore }, async () => "spawn" as never, () => true);
    await new Promise((res) => setTimeout(res, 5));
    expect(ran).toEqual([]);
    expect(readdirSync(r).filter((d) => d !== "outbox")).toEqual([]);
    expect(calls.flat()).not.toContain("123456");
  }
});

test("autoGate.authorize composition: operator + allowlisted-chat only (CR S1 self-sufficiency)", () => {
  const access = { allowFrom: ["5"], groups: { "-50": {} } };
  const allow = makeAllow(access);
  const authorize = (from: number, chat_id: number) => isAllowed(access, from) && allow(from, chat_id);
  expect(authorize(5, 5)).toBe(true);     // operator DM
  expect(authorize(5, -50)).toBe(true);   // operator in an allowlisted group
  expect(authorize(9, -50)).toBe(false);  // non-operator in the group → refused (not operator)
  expect(authorize(5, -99)).toBe(false);  // operator in a NON-allowlisted group → refused (chat gate)
});

test("handleInbound: an OPERATOR /arm in an allowlisted GROUP fires (operator-identity, groups)", async () => {
  const r = root(); const fired: any[] = []; let ran = false;
  // operator (from=5) in a group (chat_id<0); isOperator(5)=true → arms
  await handleInbound(r, { from:5, chat_id:-50, text:"/arm HIMMEL-1", ts: Math.floor(Date.now() / 1000), forwarded:false, caption:false },
    async () => { ran = true; }, autoGate(["arm-resume"], fired, (from) => from === 5));
  expect(fired.length).toBe(1);
  expect(ran).toBe(false);
});

test("handleInbound: a NON-operator /arm in a shared group falls through to chat, never arms — fix C1", async () => {
  const r = root(); const fired: any[] = []; const ran: string[] = [];
  // a different member (from=9) of the same group; isOperator(9)=false → powerless chat
  await handleInbound(r, { from:9, chat_id:-50, text:"/arm HIMMEL-1", ts: Math.floor(Date.now() / 1000), forwarded:false, caption:false },
    async (s:string) => { ran.push(s); }, autoGate(["arm-resume"], fired, (from) => from === 5), spawnHighTriage);
  expect(fired.length).toBe(0);
  expect(ran).toEqual(["group_-50"]);   // ordinary chat
});

test("handleInbound: a media-caption /arm in a DM falls through to chat, never arms — fix C2", async () => {
  const r = root(); const fired: any[] = []; const ran: string[] = [];
  await handleInbound(r, { from:5, chat_id:5, text:"/arm HIMMEL-1", forwarded:false, caption:true },
    async (s:string) => { ran.push(s); }, autoGate(["arm-resume"], fired));
  expect(fired.length).toBe(0);
  expect(ran).toEqual(["__chat__"]);
});

test("handleInbound: empty enabledOps (default) → /arm is ordinary chat (inert)", async () => {
  const r = root(); const fired: any[] = []; const ran: string[] = [];
  await handleInbound(r, { from:5, chat_id:5, text:"/arm HIMMEL-1", ts: Math.floor(Date.now() / 1000), forwarded:false, caption:false },
    async (s:string) => { ran.push(s); }, autoGate([], fired));
  expect(fired.length).toBe(0);
  expect(ran).toEqual(["__chat__"]);
});

test("handleInbound: a DIFFERENT op enabled but /arm (arm-resume) disabled → chat", async () => {
  const r = root(); const fired: any[] = []; const ran: string[] = [];
  await handleInbound(r, { from:5, chat_id:5, text:"/arm HIMMEL-1", ts: Math.floor(Date.now() / 1000), forwarded:false, caption:false },
    async (s:string) => { ran.push(s); }, autoGate(["file-ticket"], fired));
  expect(fired.length).toBe(0);
  expect(ran).toEqual(["__chat__"]);
});

test("handleInbound: no auto deps wired → /arm is ordinary chat (back-compat)", async () => {
  const r = root(); const ran: string[] = [];
  await handleInbound(r, { from:5, chat_id:5, text:"/arm HIMMEL-1" }, async (s:string) => { ran.push(s); });
  expect(ran).toEqual(["__chat__"]);
});

const autoDeps = () => {
  const replies: any[] = []; const audits: any[] = []; let dispatched = 0;
  return {
    replies, audits, dispatched: () => dispatched,
    deps: {
      runScript: async () => { dispatched++; return { code: 0, stdout: "resolved=2026-x.md\n", stderr: "" }; },
      reply: async (chat: number, text: string) => { replies.push({ chat, text }); },
      audit: async (f: any) => { audits.push(f); },
    },
  };
};
const armRoute = { kind: "auto" as const, op: "arm-resume", arg: "HIMMEL-1", time: "smart" };

test("handleAutoCommand: a non-forwarded /arm arms, replies success, audits 'armed'", async () => {
  const r = root(); const a = autoDeps();
  await handleAutoCommand(r, { from:5, chat_id:5, text:"/arm HIMMEL-1", ts: Math.floor(Date.now() / 1000), forwarded:false, caption:false }, armRoute, a.deps);
  expect(a.dispatched()).toBe(1);
  expect(a.replies[0].chat).toBe(5);
  expect(a.replies[0].text).toContain("armed");
  expect(a.audits[0].result).toBe("armed");
  expect(a.audits[0].resolved).toBe("2026-x.md");
});

test("handleAutoCommand: a FORWARDED /arm refuses — NO dispatch, reply + audit 'refused-forwarded' (THE injection test)", async () => {
  const r = root(); const a = autoDeps();
  await handleAutoCommand(r, { from:5, chat_id:5, text:"/arm HIMMEL-1", forwarded:true, caption:false }, armRoute, a.deps);
  expect(a.dispatched()).toBe(0);                                   // never armed
  expect(a.replies[0].text.toLowerCase()).toContain("forward");
  expect(a.audits[0].result).toBe("refused-forwarded");
  expect(a.audits[0].fwd ?? a.audits[0].forwarded).toBeTruthy();
});

test("handleAutoCommand: arm-resume dedup (rc 5) audits 'already-armed', no false success", async () => {
  const r = root(); const a = autoDeps();
  const deps = { ...a.deps, runScript: async () => ({ code: 5, stdout: "", stderr: "" }) };
  await handleAutoCommand(r, { from:5, chat_id:5, text:"/arm HIMMEL-1", ts: Math.floor(Date.now() / 1000), forwarded:false, caption:false }, armRoute, deps);
  expect(a.replies[0].text.toLowerCase()).toContain("already armed");
  expect(a.audits[0].result).toBe("already-armed");
});

test("replyViaOutbox routes a group reply to group_<id> and a DM reply to __chat__; flush delivers each to its chat", async () => {
  const r = root();
  await replyViaOutbox(r, -50, "grp reply");
  await replyViaOutbox(r, 7, "dm reply");
  expect((await readMeta(r, "group_-50"))?.chat_id).toBe(-50);
  expect((await readMeta(r, "__chat__"))?.chat_id).toBe(7);
  const sent: any[] = [];
  await flushOutboxes(r, async (c: number, t: string) => { sent.push([c, t]); });
  expect(sent).toContainEqual([-50, "grp reply"]);   // group arm reply lands in the GROUP
  expect(sent).toContainEqual([7, "dm reply"]);
});

test("replyViaOutbox carries inline-button markup through the outbox to send; a plain reply carries none", async () => {
  const r = root();
  const kb = { inline_keyboard: [[{ text: "Send to chief", callback_data: "chief:send" }]] };
  await replyViaOutbox(r, 7, "with buttons", undefined, undefined, kb);
  await replyViaOutbox(r, 7, "plain");
  const sent: any[] = [];
  await flushOutboxes(r, async (_c: number, t: string, _reply?: number, markup?: object) => { sent.push([t, markup]); });
  expect(sent).toContainEqual(["with buttons", kb]);
  expect(sent).toContainEqual(["plain", undefined]);
});

test("handleAutoCommand: a reply-delivery failure does NOT swallow the audit nor throw (CR I1)", async () => {
  const r = root(); const audits: any[] = [];
  const deps = {
    runScript: async () => ({ code: 0, stdout: "resolved=x.md\n", stderr: "" }),
    reply: async () => { throw new Error("telegram down"); },   // reply fails AFTER the arm
    audit: async (f: any) => { audits.push(f); },
  };
  await handleAutoCommand(r, { from:5, chat_id:5, text:"/arm HIMMEL-1", ts: Math.floor(Date.now() / 1000), forwarded:false, caption:false }, armRoute, deps);
  expect(audits.length).toBe(1);              // the privileged arm is still durably recorded
  expect(audits[0].result).toBe("armed");
  // and the forwarded-refuse branch likewise audits before the (failing) reply
  audits.length = 0;
  await handleAutoCommand(r, { from:5, chat_id:5, text:"/arm HIMMEL-1", forwarded:true, caption:false }, armRoute, deps);
  expect(audits[0].result).toBe("refused-forwarded");
});

// --- per-chat vault cwd + scoped bypassPermissions ---
test("makeRunFn: a vault-configured chat spawns in the vault cwd with dontAsk; jira path stays on repoCwd", async () => {
  const r = root(); await ensureSession(r, "V");
  await writeMeta(r, "V", freshMeta(42));
  await appendLine(join(sessionDir(r, "V"), "inbox.jsonl"), JSON.stringify({ text: "file this photo" }));
  const calls: Array<{ prompt: string; cwd: string; mode?: string }> = [];
  const spy = async (prompt: string, cwd: string, mode?: string) => { calls.push({ prompt, cwd, mode }); return { code: 0, capped: false, pid: 1 }; };
  const vaultFor = (chatId: number) => chatId === 42 ? "/vaults/medic" : null;
  await makeRunFn(r, "/repo", spy, 5000, undefined, 3, vaultFor)("V");
  expect(calls.length).toBeGreaterThan(0);
  expect(calls[0].cwd).toBe("/vaults/medic");                       // spawned IN the vault (loads its hooks)
  expect(calls[0].mode).toBe("dontAsk");
  expect(calls[0].prompt).toContain("/repo/scripts/jira/dist/index.js"); // jira path decoupled onto repoCwd
  expect(calls[0].prompt).toContain("running in /vaults/medic");
});
test("makeRunFn: a NON-vault chat spawns in repoCwd with NO bypass (default posture unchanged)", async () => {
  const r = root(); await ensureSession(r, "N");
  await writeMeta(r, "N", freshMeta(7));
  await appendLine(join(sessionDir(r, "N"), "inbox.jsonl"), JSON.stringify({ text: "hi" }));
  const calls: Array<{ cwd: string; mode?: string }> = [];
  const spy = async (_p: string, cwd: string, mode?: string) => { calls.push({ cwd, mode }); return { code: 0, capped: false, pid: 1 }; };
  const vaultFor = (_chatId: number) => null;
  await makeRunFn(r, "/repo", spy, 5000, undefined, 3, vaultFor)("N");
  expect(calls[0].cwd).toBe("/repo");
  expect(calls[0].mode).toBeUndefined();
});

// Blast-radius, a configured defaultVault routes EVERY unconfigured chat (DMs,
// unknown groups) into a vault cwd WITH bypassPermissions. Pin that composed
// behavior with the REAL vaultForChat (the unit tests above stubbed it).
test("makeRunFn + real vaultForChat: a defaultVault grants vault-cwd+bypass to an UNCONFIGURED chat (blast radius)", async () => {
  const r = root(); await ensureSession(r, "D");
  await writeMeta(r, "D", freshMeta(99999));            // not in groups
  await appendLine(join(sessionDir(r, "D"), "inbox.jsonl"), JSON.stringify({ text: "hi" }));
  const access = { dmPolicy: "allowlist", allowFrom: ["99999"], defaultVault: "/vaults/luna", groups: {}, pending: {} } as any;
  const calls: Array<{ cwd: string; mode?: string }> = [];
  const spy = async (_p: string, cwd: string, mode?: string) => { calls.push({ cwd, mode }); return { code: 0, capped: false, pid: 1 }; };
  await makeRunFn(r, "/repo", spy, 5000, undefined, 3, (id) => vaultForChat(access, id))("D");
  expect(calls[0].cwd).toBe("/vaults/luna");            // defaultVault → vault cwd even for an unconfigured chat
  expect(calls[0].mode).toBe("dontAsk");
});
test("makeRunFn: an empty-string vault normalizes to null (repoCwd, no bypass) — no incoherent cwd \"\"", async () => {
  const r = root(); await ensureSession(r, "E");
  await writeMeta(r, "E", freshMeta(8));
  await appendLine(join(sessionDir(r, "E"), "inbox.jsonl"), JSON.stringify({ text: "hi" }));
  const calls: Array<{ cwd: string; mode?: string }> = [];
  const spy = async (_p: string, cwd: string, mode?: string) => { calls.push({ cwd, mode }); return { code: 0, capped: false, pid: 1 }; };
  await makeRunFn(r, "/repo", spy, 5000, undefined, 3, () => "")("E");   // blank vault
  expect(calls[0].cwd).toBe("/repo");                   // not "", normalized
  expect(calls[0].mode).toBeUndefined();                // no bypass for a falsy vault
});

// --- bridge config file: TELEGRAM_AUTO_ACTIONS is read from it ---

test("parseBridgeEnv reads both keys, ignores comments, and strips surrounding quotes", () => {
  const parsed = parseBridgeEnv([
    "# TELEGRAM_AUTO_ACTIONS=commented-out-must-not-win",
    "TELEGRAM_BOT_TOKEN=123:abc",
    'TELEGRAM_AUTO_ACTIONS="arm-resume,merge-public"',
    "UNRELATED=x",
  ].join("\n"));
  expect(parsed.TELEGRAM_BOT_TOKEN).toBe("123:abc");
  expect(parsed.TELEGRAM_AUTO_ACTIONS).toBe("arm-resume,merge-public");
});

test("parseBridgeEnv tolerates spacing, single quotes and a missing key", () => {
  const parsed = parseBridgeEnv("TELEGRAM_BOT_TOKEN =  '9:z' \n");
  expect(parsed.TELEGRAM_BOT_TOKEN).toBe("9:z");
  expect(parsed.TELEGRAM_AUTO_ACTIONS).toBeUndefined();
});

test("loadBridgeEnv reads TELEGRAM_AUTO_ACTIONS from the file the docs point at", async () => {
  // The bug: the poller read this key from process.env ONLY, so the operator's
  // correctly-edited bridge config enabled nothing and /mergepub routed as chat.
  const dir = mkdtempSync(join(tmpdir(), "bridgecfg-"));
  const cfg = join(dir, "bridge-config");
  await writeFile(cfg, "TELEGRAM_BOT_TOKEN=1:tok\nTELEGRAM_AUTO_ACTIONS=arm-resume,merge-public\n");
  const prevPath = process.env.TELEGRAM_ENV;
  const prevOps = process.env.TELEGRAM_AUTO_ACTIONS;
  process.env.TELEGRAM_ENV = cfg;
  delete process.env.TELEGRAM_AUTO_ACTIONS;
  try {
    const env = await loadBridgeEnv();
    expect(env.TELEGRAM_BOT_TOKEN).toBe("1:tok");
    expect(env.TELEGRAM_AUTO_ACTIONS).toBe("arm-resume,merge-public");
    expect(env.path).toBe(cfg);
  } finally {
    if (prevPath === undefined) delete process.env.TELEGRAM_ENV; else process.env.TELEGRAM_ENV = prevPath;
    if (prevOps !== undefined) process.env.TELEGRAM_AUTO_ACTIONS = prevOps;
  }
});

test("loadBridgeEnv: a real process env var WINS over the file (launching shell is the narrower scope)", async () => {
  const dir = mkdtempSync(join(tmpdir(), "bridgecfg-"));
  const cfg = join(dir, "bridge-config");
  await writeFile(cfg, "TELEGRAM_BOT_TOKEN=1:fromfile\nTELEGRAM_AUTO_ACTIONS=arm-resume\n");
  const prevPath = process.env.TELEGRAM_ENV;
  const prevOps = process.env.TELEGRAM_AUTO_ACTIONS;
  process.env.TELEGRAM_ENV = cfg;
  process.env.TELEGRAM_AUTO_ACTIONS = "merge-public";
  try {
    const env = await loadBridgeEnv();
    expect(env.TELEGRAM_AUTO_ACTIONS).toBe("merge-public");
    expect(env.TELEGRAM_BOT_TOKEN).toBe("1:fromfile");   // not set in process env → file wins
  } finally {
    if (prevPath === undefined) delete process.env.TELEGRAM_ENV; else process.env.TELEGRAM_ENV = prevPath;
    if (prevOps === undefined) delete process.env.TELEGRAM_AUTO_ACTIONS; else process.env.TELEGRAM_AUTO_ACTIONS = prevOps;
  }
});

test("loadBridgeEnv still throws when no token is resolvable anywhere", async () => {
  const dir = mkdtempSync(join(tmpdir(), "bridgecfg-"));
  const cfg = join(dir, "bridge-config");
  await writeFile(cfg, "TELEGRAM_AUTO_ACTIONS=arm-resume\n");
  const prevPath = process.env.TELEGRAM_ENV;
  const prevTok = process.env.TELEGRAM_BOT_TOKEN;
  process.env.TELEGRAM_ENV = cfg;
  delete process.env.TELEGRAM_BOT_TOKEN;
  try {
    await expect(loadBridgeEnv()).rejects.toThrow("TELEGRAM_BOT_TOKEN not found");
  } finally {
    if (prevPath === undefined) delete process.env.TELEGRAM_ENV; else process.env.TELEGRAM_ENV = prevPath;
    if (prevTok !== undefined) process.env.TELEGRAM_BOT_TOKEN = prevTok;
  }
});

test("loadBridgeEnv: an EMPTY process TELEGRAM_AUTO_ACTIONS disables file-enabled ops (kill switch)", async () => {
  // `TELEGRAM_AUTO_ACTIONS=` in the launching shell is how the operator turns
  // privileged ops off for one run. Treating it as "unset" would leave the
  // file's merge-public enabled, a fail-OPEN on the privileged direction.
  const dir = mkdtempSync(join(tmpdir(), "bridgecfg-"));
  const cfg = join(dir, "bridge-config");
  await writeFile(cfg, "TELEGRAM_BOT_TOKEN=1:tok\nTELEGRAM_AUTO_ACTIONS=arm-resume,merge-public\n");
  const prevPath = process.env.TELEGRAM_ENV;
  const prevOps = process.env.TELEGRAM_AUTO_ACTIONS;
  process.env.TELEGRAM_ENV = cfg;
  process.env.TELEGRAM_AUTO_ACTIONS = "";
  try {
    const env = await loadBridgeEnv();
    expect(env.TELEGRAM_AUTO_ACTIONS).toBe("");
    expect(describeEnabledOps(env.TELEGRAM_AUTO_ACTIONS, KNOWN_OPS).ops.size).toBe(0);
    expect(env.TELEGRAM_BOT_TOKEN).toBe("1:tok");   // token untouched by the kill switch
  } finally {
    if (prevPath === undefined) delete process.env.TELEGRAM_ENV; else process.env.TELEGRAM_ENV = prevPath;
    if (prevOps === undefined) delete process.env.TELEGRAM_AUTO_ACTIONS; else process.env.TELEGRAM_AUTO_ACTIONS = prevOps;
  }
});

test("loadBridgeEnv: NO process TELEGRAM_BOT_TOKEN can override the bridge file's", async () => {
  // The token is FILE-ONLY, as loadToken() always was. This repo runs a SECOND
  // bot: the HIMMEL_JIRA_NUDGE SessionEnd relay reads TELEGRAM_BOT_TOKEN from the
  // repo .env. If the process env could win, launching the bridge from a shell
  // that had sourced that file would authenticate the poller AS THE RELAY BOT,
  // a deaf bridge, or two consumers racing the same getUpdates offset.
  const dir = mkdtempSync(join(tmpdir(), "bridgecfg-"));
  const cfg = join(dir, "bridge-config");
  await writeFile(cfg, "TELEGRAM_BOT_TOKEN=1:bridgebot\n");
  const prevPath = process.env.TELEGRAM_ENV;
  const prevTok = process.env.TELEGRAM_BOT_TOKEN;
  process.env.TELEGRAM_ENV = cfg;
  try {
    for (const intruder of ["9:relaybot", ""]) {
      process.env.TELEGRAM_BOT_TOKEN = intruder;
      const env = await loadBridgeEnv();
      expect(env.TELEGRAM_BOT_TOKEN).toBe("1:bridgebot");
      expect(env.source.TELEGRAM_BOT_TOKEN).toBe("file");
    }
  } finally {
    if (prevPath === undefined) delete process.env.TELEGRAM_ENV; else process.env.TELEGRAM_ENV = prevPath;
    if (prevTok === undefined) delete process.env.TELEGRAM_BOT_TOKEN; else process.env.TELEGRAM_BOT_TOKEN = prevTok;
  }
});

test("parseBridgeEnv: an empty scaffold placeholder never masks a later real token", async () => {
  // scripts/setup/onboard-telegram.{sh,ps1} writes a literal `TELEGRAM_BOT_TOKEN=`
  // placeholder. An operator who APPENDED the real token has a working bridge;
  // first-match-wins would resolve the empty line and abort startup on upgrade.
  // Same rule as scripts/lib/load-dotenv.sh: FIRST NON-EMPTY assignment wins.
  const parsed = parseBridgeEnv([
    "# Telegram bot token for the himmel bun bridge",
    "TELEGRAM_BOT_TOKEN=",
    "TELEGRAM_BOT_TOKEN=1:real",
  ].join("\n"));
  expect(parsed.TELEGRAM_BOT_TOKEN).toBe("1:real");
  // …and the reverse arrangement (real first) is unchanged.
  expect(parseBridgeEnv("TELEGRAM_BOT_TOKEN=1:real\nTELEGRAM_BOT_TOKEN=\n").TELEGRAM_BOT_TOKEN).toBe("1:real");
  // A key whose ONLY assignment is empty still resolves to "", meaningful for
  // TELEGRAM_AUTO_ACTIONS (explicitly off), and a throw for the token.
  expect(parseBridgeEnv("TELEGRAM_AUTO_ACTIONS=\n").TELEGRAM_AUTO_ACTIONS).toBe("");
});

test("loadBridgeEnv tracks provenance so a warning points at the right place", async () => {
  // A typo'd PROCESS value that was reported as "read from <file>" would send the
  // operator to edit the file; after restart the process value wins again and
  // /mergepub is still dead.
  const dir = mkdtempSync(join(tmpdir(), "bridgecfg-"));
  const cfg = join(dir, "bridge-config");
  await writeFile(cfg, "TELEGRAM_BOT_TOKEN=1:tok\nTELEGRAM_AUTO_ACTIONS=arm-resume\n");
  const prevPath = process.env.TELEGRAM_ENV;
  const prevOps = process.env.TELEGRAM_AUTO_ACTIONS;
  process.env.TELEGRAM_ENV = cfg;
  try {
    delete process.env.TELEGRAM_AUTO_ACTIONS;
    const fromFile = await loadBridgeEnv();
    expect(fromFile.source.TELEGRAM_AUTO_ACTIONS).toBe("file");
    expect(bridgeEnvOrigin(fromFile, "TELEGRAM_AUTO_ACTIONS")).toBe(cfg);

    process.env.TELEGRAM_AUTO_ACTIONS = "arm";        // the typo, in the process env
    const fromProc = await loadBridgeEnv();
    expect(fromProc.source.TELEGRAM_AUTO_ACTIONS).toBe("process env");
    expect(bridgeEnvOrigin(fromProc, "TELEGRAM_AUTO_ACTIONS")).toContain("process env");
    expect(bridgeEnvOrigin(fromProc, "TELEGRAM_AUTO_ACTIONS")).not.toContain(cfg);
    expect(describeEnabledOps(fromProc.TELEGRAM_AUTO_ACTIONS, KNOWN_OPS).warning).toContain("enables NOTHING");
    // the token still came from the file, provenance is per-key, not global
    expect(bridgeEnvOrigin(fromProc, "TELEGRAM_BOT_TOKEN")).toBe(cfg);
  } finally {
    if (prevPath === undefined) delete process.env.TELEGRAM_ENV; else process.env.TELEGRAM_ENV = prevPath;
    if (prevOps === undefined) delete process.env.TELEGRAM_AUTO_ACTIONS; else process.env.TELEGRAM_AUTO_ACTIONS = prevOps;
  }
});

test("parseBridgeEnv: a later TELEGRAM_AUTO_ACTIONS assignment REVOKES an earlier one", async () => {
  // Opposite rule from the token, deliberately. This is a CAPABILITY flag: with
  // first-wins, an operator who appended `off` under an existing
  // `merge-public` line would still have a live public-merge capability while
  // believing they revoked it. Last-wins fails toward LESS capability, and reads
  // the way an operator scanning the file top-to-bottom expects.
  const revoke = (second: string) =>
    parseBridgeEnv(`TELEGRAM_AUTO_ACTIONS=arm-resume,merge-public\nTELEGRAM_AUTO_ACTIONS=${second}\n`).TELEGRAM_AUTO_ACTIONS;
  expect(revoke("")).toBe("");                      // appended empty  -> off
  expect(revoke("off")).toBe("off");                // appended off    -> off
  expect(revoke("arm-resume")).toBe("arm-resume");  // narrowed        -> no merge-public
  for (const v of ["", "off", "arm-resume"])
    expect(describeEnabledOps(revoke(v), KNOWN_OPS).ops.has("merge-public")).toBe(false);
  // …while the token keeps first-non-empty in the SAME file, unaffected.
  const both = parseBridgeEnv([
    "TELEGRAM_BOT_TOKEN=",
    "TELEGRAM_BOT_TOKEN=1:real",
    "TELEGRAM_AUTO_ACTIONS=merge-public",
    "TELEGRAM_AUTO_ACTIONS=",
  ].join("\n"));
  expect(both.TELEGRAM_BOT_TOKEN).toBe("1:real");
  expect(both.TELEGRAM_AUTO_ACTIONS).toBe("");
});

// --- /restart ---

const restartRoute = (rung = "poller") =>
  ({ kind: "auto", op: "restart", arg: rung, time: "-" }) as any;
const restartMsg = () => ({ chat_id: 5, from: 7, text: "/restart", forwarded: false, caption: false, ts: 1 }) as any;

test("/restart acks and audits BEFORE firing — the fire kills the transport", async () => {
  // Ordering is the whole point: reply is an outbox APPEND, and this process never
  // gets to flush it. The respawned poller drains outbox.jsonl. Fire first and the
  // operator watches the bridge go silent with no confirmation it heard them.
  const order: string[] = [];
  await handleAutoCommand("/root", restartMsg(), restartRoute(), {
    runScript: async () => { order.push("script"); return { code: 0, stdout: "", stderr: "" }; },
    reply: async (_c, t) => { order.push(`reply:${t}`); },
    audit: async (f) => { order.push(`audit:${f.result}`); },
    restart: async (rung) => { order.push(`fire:${rung}`); return { rc: 0, message: "" }; },
  });
  expect(order[0]).toContain("reply:");
  expect(order[0]).toContain("restarting the Telegram bridge");
  expect(order[1]).toBe("audit:restarting");
  expect(order[2]).toBe("fire:poller");
  expect(order).not.toContain("script");   // never shelled to auto-action.sh
});

test("/restart full reports the executor's rc 20 and never acks a restart that is not happening", async () => {
  const order: string[] = [];
  const rcs: number[] = [];
  await handleAutoCommand("/root", restartMsg(), restartRoute("full"), {
    runScript: async () => ({ code: 0, stdout: "", stderr: "" }),
    reply: async (_c, t) => { order.push(`reply:${t}`); },
    audit: async (f) => { order.push(`audit:${f.result}`); rcs.push(f.rc); },
    restart: async (rung) => { order.push(`fire:${rung}`); return { rc: 20, message: "⚠️ `/restart full` is not supported here" }; },
  });
  expect(order).toEqual([
    "fire:full",
    "audit:restart-unsupported",
    "reply:⚠️ `/restart full` is not supported here",
  ]);
  expect(rcs).toEqual([20]);
});

test("/restart surfaces a FAILED fire instead of leaving an ack and a live bridge", async () => {
  // A silent no-op here is indistinguishable from a slow restart, which is the
  // worst outcome: the operator waits for a bridge that never went away.
  const replies: string[] = [];
  const audits: string[] = [];
  await handleAutoCommand("/root", restartMsg(), restartRoute(), {
    runScript: async () => ({ code: 0, stdout: "", stderr: "" }),
    reply: async (_c, t) => { replies.push(t); },
    audit: async (f) => { audits.push(`${f.result}:${f.rc}`); },
    restart: async () => ({ rc: 1, message: "⚠️ couldn't fire the restart (rc=1)" }),
  });
  expect(replies).toHaveLength(2);
  expect(replies[1]).toContain("couldn't fire");
  expect(audits).toEqual(["restarting:0", "error:1"]);
});

test("/restart is refused when forwarded, like every other auto-command", async () => {
  let fired = false;
  const replies: string[] = [];
  await handleAutoCommand("/root", { ...restartMsg(), forwarded: true }, restartRoute(), {
    runScript: async () => ({ code: 0, stdout: "", stderr: "" }),
    reply: async (_c, t) => { replies.push(t); },
    audit: async () => {},
    restart: async () => { fired = true; return { rc: 0, message: "" }; },
  });
  expect(fired).toBe(false);
  expect(replies[0]).toContain("forwarded");
});

test("/restart degrades safely when the poller build has no restart dep wired", async () => {
  const replies: string[] = [];
  const audits: string[] = [];
  await handleAutoCommand("/root", restartMsg(), restartRoute(), {
    runScript: async () => ({ code: 0, stdout: "", stderr: "" }),
    reply: async (_c, t) => { replies.push(t); },
    audit: async (f) => { audits.push(f.result); },
  });
  expect(replies[0]).toContain("not wired");
  expect(audits).toEqual(["restart-unsupported"]);
});

test("makeRestart rung 1 exits 0 so the supervisor respawns", async () => {
  const exits: number[] = [];
  const restart = makeRestart({
    exit: ((c: number) => { exits.push(c); return undefined as never; }),
  });
  await restart("poller");
  expect(exits).toEqual([0]);
});

test("makeRestart rung 2 is refused (rc 20) rather than pretending, and names no Windows task", async () => {
  const restart = makeRestart({
    exit: ((c: number) => { throw new Error(`unexpected exit ${c}`); }) as any,
  });
  const out = await restart("full");
  expect(out.rc).toBe(20);
  expect(out.message).toContain("/restart");
  expect(out.message).not.toContain("Windows");
});

// --- burst coalescing ------------------------------------------
//
// A fake clock throughout: the whole point is time-based behaviour, and a suite
// that sleeps for real windows is slow and flaky. flushDue takes `now` for
// exactly this reason.

test("burst within the quiet window dispatches exactly ONE run", async () => {
  const runs: string[] = [];
  let now = 1_000;
  const c = makeBurstCoalescer(async (s) => { runs.push(s); }, { quietMs: 4000, maxHoldMs: 30000, now: () => now });

  // three messages 200ms apart, a phone sending 3 PDFs
  await c("__chat__"); now += 200;
  await c("__chat__"); now += 200;
  await c("__chat__");
  expect(runs).toEqual([]);              // nothing fired yet
  expect(c.isHolding("__chat__")).toBe(true);

  await c.flushDue(now + 3999);          // still inside the window
  expect(runs).toEqual([]);

  await c.flushDue(now + 4000);          // quiet elapsed
  expect(runs).toEqual(["__chat__"]);
  expect(c.isHolding("__chat__")).toBe(false);
});

test("each new message RESETS the quiet window (it is a debounce, not a fixed delay)", async () => {
  const runs: string[] = [];
  let now = 0;
  const c = makeBurstCoalescer(async (s) => { runs.push(s); }, { quietMs: 1000, maxHoldMs: 60000, now: () => now });
  await c("s");
  now = 900; await c.flushDue(now); expect(runs).toEqual([]);
  await c("s");                          // refreshes lastAt to 900
  now = 1800; await c.flushDue(now);     // 900 since the LAST message, not 1800 since the first
  expect(runs).toEqual([]);
  now = 1900; await c.flushDue(now);
  expect(runs).toEqual(["s"]);
});

test("a steady trickle fires at the max-hold cap and is never starved", async () => {
  const runs: string[] = [];
  let now = 0;
  // quiet window never elapses because a message lands every 500ms
  const c = makeBurstCoalescer(async (s) => { runs.push(s); }, { quietMs: 1000, maxHoldMs: 3000, now: () => now });
  for (let t = 0; t <= 2500; t += 500) { now = t; await c("s"); await c.flushDue(now); }
  expect(runs).toEqual([]);              // still held, quiet never reached
  now = 3000; await c.flushDue(now);     // max-hold since FIRST message
  expect(runs).toEqual(["s"]);
  expect(c.isHolding("s")).toBe(false);
});

test("sessions are held independently — one flushing does not fire another", async () => {
  const runs: string[] = [];
  let now = 0;
  const c = makeBurstCoalescer(async (s) => { runs.push(s); }, { quietMs: 1000, maxHoldMs: 30000, now: () => now });
  await c("a");
  now = 800; await c("b");
  now = 1000; await c.flushDue(now);     // a is quiet 1000, b only 200
  expect(runs).toEqual(["a"]);
  expect(c.isHolding("b")).toBe(true);
  now = 1800; await c.flushDue(now);
  expect(runs).toEqual(["a", "b"]);
});

test("quietMs=0 disables coalescing — dispatch is immediate (escape hatch)", async () => {
  const runs: string[] = [];
  const c = makeBurstCoalescer(async (s) => { runs.push(s); }, { quietMs: 0 });
  await c("s");
  expect(runs).toEqual(["s"]);
  expect(c.isHolding("s")).toBe(false);
});

test("a burst keeps the STRONGEST model — a cheap first line cannot pin haiku", async () => {
  const got: (string | undefined)[] = [];
  let now = 0;
  const c = makeBurstCoalescer(async (_s, m) => { got.push(m); }, { quietMs: 100, maxHoldMs: 9999, now: () => now });
  await c("s", "haiku");                 // triaged spawn-low
  await c("s", undefined);               // then a spawn-high line
  now = 200; await c.flushDue(now);
  expect(got).toEqual([undefined]);      // NOT "haiku"
});

// --- leading `model:` tag ---
test("parseModelTag: strips a valid leading tag", () => {
  expect(parseModelTag("model:sonnet hi")).toEqual({ model: "sonnet", rest: "hi", unknown: false });
});
test("parseModelTag: case-insensitive on the key, strict on the value", () => {
  expect(parseModelTag("Model:opus x").model).toBe("opus");
  expect(parseModelTag("MODEL:HAIKU y").model).toBe("haiku");
});
test("parseModelTag: tolerates a space after the colon", () => {
  expect(parseModelTag("model: haiku y").model).toBe("haiku");
});
test("parseModelTag: flags an unknown value and still strips it", () => {
  expect(parseModelTag("model:gpt5 z")).toEqual({ model: null, rest: "z", unknown: true });
});
test("parseModelTag: prose is untouched (no colon → not a tag)", () => {
  expect(parseModelTag("model railway question")).toEqual({ model: null, rest: "model railway question", unknown: false });
});
test("parseModelTag: a non-leading tag is prose", () => {
  expect(parseModelTag("use model:sonnet please").model).toBeNull();
  expect(parseModelTag("use model:sonnet please").rest).toBe("use model:sonnet please");
});
test("parseModelTag: a bare tag with no message leaves an empty rest", () => {
  expect(parseModelTag("model:opus")).toEqual({ model: "opus", rest: "", unknown: false });
});

test("handleInbound: an explicit tag beats the triage override and is stripped from the inbox line", async () => {
  const r = root();
  const seen: (string | undefined)[] = [];
  const lowTriage = async () => "spawn-low" as const;
  await handleInbound(r, { from: 1, chat_id: -50, text: "model:sonnet what changed in soak.log?" },
    async (_s, m) => { seen.push(m); }, undefined, lowTriage, () => true);
  expect(seen).toEqual(["sonnet"]);                        // NOT "haiku"
  const line = JSON.parse((await readFile(join(sessionDir(r, "group_-50"), "inbox.jsonl"), "utf8")).trim());
  expect(line.text).toBe("what changed in soak.log?");     // tag consumed, not shown to the session
});

test("handleInbound: an unknown tag notices the chat and falls back to the default model", async () => {
  const r = root();
  const seen: (string | undefined)[] = [];
  const notices: { chat: number; text: string }[] = [];
  await handleInbound(r, { from: 1, chat_id: -50, text: "model:gpt5 hello" },
    async (_s, m) => { seen.push(m); }, undefined, async () => "spawn-high" as const, () => true,
    async (chat, text) => { notices.push({ chat, text }); });
  expect(seen).toEqual([undefined]);
  expect(notices.length).toBe(1);
  expect(notices[0].chat).toBe(-50);
  expect(notices[0].text).toContain("unknown model tag");
});

// A tag must never open a path into the trusted auto-action gate: that gate's
// safety rests on a WHOLE-message match by the operator.
// isOperator MUST be () => true here (CR glm-2): with the default () => false the
// tag is never parsed, so the test passed because `classify` simply did not match
// the `model:`-prefixed text, NOT because the `!tagged` guard fired. That left
// the guard, which is a security boundary, completely untested.
test("handleInbound: an OPERATOR's tagged message still cannot reach the auto-command gate", async () => {
  const r = root();
  let fired = false;
  const auto = { authorize: () => true, enabledOps: new Set(["arm-resume"]), fire: () => { fired = true; } } as any;
  await handleInbound(r, { from: 1, chat_id: 7, text: "model:opus /arm HIMMEL-1", caption: false },
    async () => {}, auto, undefined, () => true);
  expect(fired).toBe(false);   // the !tagged guard, not a classify miss
});
// The control: same operator, same op, NO tag, proving the test above fails for
// the tag and not for some unrelated reason in this harness.
test("handleInbound: the same operator's UNTAGGED auto-command does fire", async () => {
  const r = root();
  let fired = false;
  const auto = { authorize: () => true, enabledOps: new Set(["arm-resume"]), fire: () => { fired = true; } } as any;
  await handleInbound(r, { from: 1, chat_id: 7, text: "/arm HIMMEL-1", ts: Math.floor(Date.now() / 1000), caption: false },
    async () => {}, auto, undefined, () => true);
  expect(fired).toBe(true);
});
test("handleInbound: an untagged auto-command still fires (regression)", async () => {
  const r = root();
  let fired = false;
  const auto = { authorize: () => true, enabledOps: new Set(["arm-resume"]), fire: () => { fired = true; } } as any;
  await handleInbound(r, { from: 1, chat_id: 7, text: "/arm HIMMEL-1", ts: Math.floor(Date.now() / 1000), caption: false },
    async () => {}, auto);
  expect(fired).toBe(true);
});

test("a burst never downgrades an EXPLICIT tag to the default", async () => {
  const got: (string | undefined)[] = [];
  let now = 0;
  const c = makeBurstCoalescer(async (_s, m) => { got.push(m); }, { quietMs: 100, maxHoldMs: 9999, now: () => now });
  await c("s", "sonnet", true);           // explicit tag
  await c("s", undefined);                // a later untagged line in the same burst
  now = 200; await c.flushDue(now);
  expect(got).toEqual(["sonnet"]);        // the operator asked for sonnet; honour it
});
// --- CR codex-adv fixes ---
test("cwd route is REFUSED when the target has no .claude/settings.json (no read-only floor)", async () => {
  const r = root(); await seedChat(r, "group_-8801", -8801);
  const { seen, runImpl } = spawnSpy();
  const noFloor = join(tmpdir(), "cr-no-floor-" + Math.random().toString(36).slice(2));
  mkdirSync(noFloor, { recursive: true });
  await makeRunFn(r, "/repo", runImpl, 5000, undefined, 3, () => null, undefined, () => noFloor)("group_-8801");
  expect(seen.cwd).toBe("/repo");            // route dropped, NOT spawned in the unattested dir
  expect(seen.mode).toBeUndefined();          // and crucially: no bypassPermissions
  expect(seen.extraEnv).toEqual({ HIMMEL_BRIDGE_CHAT: "-8801" });
});
test("cwd route is HONOURED when the target carries a verifiable floor", async () => {
  const r = root(); await seedChat(r, "group_-8802", -8802);
  const { seen, runImpl } = spawnSpy();
  const withFloor = flooredRepo;
  await makeRunFn(r, "/repo", runImpl, 5000, undefined, 3, () => null, undefined, () => withFloor)("group_-8802");
  expect(seen.cwd).toBe(withFloor);
  expect(seen.mode).toBe("dontAsk");
  expect(seen.extraEnv).toEqual({ HERMES_BOUNDED_RUN: "1", GGS_ROLE: "readonly", HIMMEL_BRIDGE_CHAT: "-8802" });
});
// A settings file must REGISTER a PreToolUse hook whose script is on disk.
// Existence alone was the round-2 [high]: `{}` read as a floor and granted bypass.
const floorCase = (settings: string | null, withScript: boolean): string => {
  const d = mkdtempSync(join(tmpdir(), "cr-floor-probe-"));
  mkdirSync(join(d, ".claude", "hooks"), { recursive: true });
  if (settings !== null) writeFileSync(join(d, ".claude", "settings.json"), settings);
  if (withScript) writeFileSync(join(d, ".claude", "hooks", "guard.py"), "#");
  return d;
};
const GUARD = JSON.stringify({ hooks: { PreToolUse: [{ matcher: "Bash", hooks: [{ type: "command", command: "python .claude/hooks/guard.py" }] }] } });
const guardWithMatcher = (matcher: any) => JSON.stringify(
  { hooks: { PreToolUse: [{ ...(matcher === undefined ? {} : { matcher }), hooks: [{ type: "command", command: "python .claude/hooks/guard.py" }] }] } });

test("hasReadOnlyFloor: rejects missing, empty, malformed, hookless, and dead-registration settings", () => {
  expect(hasReadOnlyFloor(floorCase(null, true))).toBe(false);            // no settings.json
  expect(hasReadOnlyFloor(floorCase("{}", true))).toBe(false);            // empty object, the round-2 hole
  expect(hasReadOnlyFloor(floorCase("{ not json", true))).toBe(false);    // malformed
  expect(hasReadOnlyFloor(floorCase('{"hooks":{}}', true))).toBe(false);  // hooks, but no PreToolUse
  expect(hasReadOnlyFloor(floorCase('{"hooks":{"PreToolUse":[]}}', true))).toBe(false);  // empty array
  expect(hasReadOnlyFloor(floorCase(GUARD, false))).toBe(false);          // registered, script MISSING (dead hook)
});
test("hasReadOnlyFloor: accepts a registration whose script exists", () => {
  expect(hasReadOnlyFloor(floorCase(GUARD, true))).toBe(true);
});

// An UNRELATED hook is not a floor (CR codex-2): a registration matching only
// Task left bypass unlocked over Bash, the tool a bounded GGS session actually
// runs hactl through and the one an injected prompt would reach for.
test("hasReadOnlyFloor: the matcher must cover Bash", () => {
  expect(hasReadOnlyFloor(floorCase(guardWithMatcher("Task"), true))).toBe(false);
  expect(hasReadOnlyFloor(floorCase(guardWithMatcher("Write|Edit"), true))).toBe(false);
  expect(hasReadOnlyFloor(floorCase(guardWithMatcher("Bash"), true))).toBe(true);
  expect(hasReadOnlyFloor(floorCase(guardWithMatcher("Bash|Read|Grep|Glob"), true))).toBe(true);
  // absent matcher == all tools in the Claude Code contract
  expect(hasReadOnlyFloor(floorCase(guardWithMatcher(undefined), true))).toBe(true);
  expect(hasReadOnlyFloor(floorCase(guardWithMatcher(""), true))).toBe(true);
});

// "*" and "**" are the documented match-ALL wildcards: they
// cover Bash by definition, same as an absent matcher, the predicate was
// rejecting exactly the widest, most conservative guard a repo could write.
test("hasReadOnlyFloor: the documented match-all wildcards '*' and '**' cover Bash", () => {
  expect(hasReadOnlyFloor(floorCase(guardWithMatcher("*"), true))).toBe(true);
  expect(hasReadOnlyFloor(floorCase(guardWithMatcher("**"), true))).toBe(true);
});

// this slot asserted against the operator's literal home paths
// and bare-returned when they were absent, vacuously green on every machine
// but one (the shape: a check that cannot fail is a check not
// running), and the literals aborted public propagation at the leak scan.
// Realistic fixtures carry the intent on every machine instead: a full repo
// settings.json (unrelated keys, another hook event alongside PreToolUse, a
// multi-tool matcher, args after the script) is a floor; a vault-shaped
// settings whose hooks are not a PreToolUse default-deny is not, even with
// its script on disk.
test("hasReadOnlyFloor: a realistic repo config is a floor; a realistic vault config is not", () => {
  const repo = floorCase(JSON.stringify({
    model: "claude-sonnet-5",
    permissions: { allow: ["Bash(git status:*)"] },
    hooks: {
      PreToolUse: [{ matcher: "Bash|Write|Edit", hooks: [{ type: "command", command: "python .claude/hooks/guard.py --deny-write" }] }],
      PostToolUse: [{ hooks: [{ type: "command", command: "node .claude/hooks/guard.py" }] }],
    },
  }), true);
  const vault = floorCase(JSON.stringify({
    statusLine: { type: "command", command: "node .claude/hooks/guard.py" },
    hooks: { PostToolUse: [{ hooks: [{ type: "command", command: "node .claude/hooks/guard.py" }] }] },
  }), true);
  expect(hasReadOnlyFloor(repo)).toBe(true);
  expect(hasReadOnlyFloor(vault)).toBe(false);
});

// The refused route must NOT fall through to the vault branch:
// defaultVault is pinned live, so that fallback put a bypassed,
// filing-enabled session inside the personal vault, worse than the missing
// floor it was refusing.
test("a REFUSED cwd route never lands in the vault, never bypasses, never files", async () => {
  const r = root(); await seedChat(r, "group_-8803", -8803);
  const { seen, runImpl } = spawnSpy();
  const noFloor = floorCase("{}", false);
  await makeRunFn(r, "/repo", runImpl, 5000, undefined, 3, () => "/luna", undefined, () => noFloor)("group_-8803");
  expect(seen.cwd).toBe("/repo");                 // NOT "/luna", NOT the unattested dir
  expect(seen.mode).toBeUndefined();              // no bypassPermissions
  expect(seen.extraEnv).toEqual({ HIMMEL_BRIDGE_CHAT: "-8803" });          // no GGS markers
  expect(seen.prompt).not.toContain("into the Obsidian vault");   // no filing clause
});

test("handleInbound: a NON-operator cannot use the model tag (it stays ordinary text)", async () => {
  const r = root();
  const seen: (string | undefined)[] = [];
  // Pin TELEGRAM_TRIAGE (CR CodeRabbit): the haiku assertion needs the triage
  // block to run, and it is guarded by `TELEGRAM_TRIAGE !== "off"`, an ambient
  // `off` in a dev shell or CI job would fail this test for an unrelated reason.
  const prev = process.env.TELEGRAM_TRIAGE;
  delete process.env.TELEGRAM_TRIAGE;
  try {
    await handleInbound(r, { from: 999, chat_id: -50, text: "model:opus give me the good model" },
      async (_s, m) => { seen.push(m); }, undefined, async () => "spawn-low" as const, () => false);
    expect(seen).toEqual(["haiku"]);   // triage's cost control stands, NOT opus
    const line = JSON.parse((await readFile(join(sessionDir(r, "group_-50"), "inbox.jsonl"), "utf8")).trim());
    expect(line.text).toBe("model:opus give me the good model");   // preserved verbatim, not stripped
  } finally {
    if (prev === undefined) delete process.env.TELEGRAM_TRIAGE; else process.env.TELEGRAM_TRIAGE = prev;
  }
});

// A message arriving DURING an awaited deferred dispatch starts a fresh hold;
// the re-merge must not drop the deferred hold's explicit tag.
test("a DEFERRED dispatch does not lose an explicit tag to a message that arrives mid-await", async () => {
  const got: (string | undefined)[] = [];
  let now = 0;
  let deferNext = true;
  let c: any;
  const dispatch = async (_s: string, m?: string) => {
    if (deferNext) {
      deferNext = false;
      await c("s", undefined);          // untagged message lands during the await
      return false;                     // ...and the dispatch defers
    }
    got.push(m);
    return true;
  };
  c = makeBurstCoalescer(dispatch, { quietMs: 100, maxHoldMs: 9999, now: () => now });
  await c("s", "sonnet", true);
  now = 200; await c.flushDue(now);     // first flush defers + re-holds
  now = 400; await c.flushDue(now);     // second flush actually dispatches
  expect(got).toEqual(["sonnet"]);      // NOT undefined (the default model)
});

test("a burst still escalates a TRIAGE haiku (the explicit flag is opt-in, not the default)", async () => {
  const got: (string | undefined)[] = [];
  let now = 0;
  const c = makeBurstCoalescer(async (_s, m) => { got.push(m); }, { quietMs: 100, maxHoldMs: 9999, now: () => now });
  await c("s", "haiku");                  // no explicit flag → triage
  await c("s", undefined);
  now = 200; await c.flushDue(now);
  expect(got).toEqual([undefined]);
});

// The test above hands makeBurstCoalescer a STUB dispatch fn, so it exercises
// the coalescer's model arithmetic and nothing downstream of it. That is how the
// real drop shipped: makeDispatcher declared `(session)` only and called
// `runFn(session)`, and the `as Dispatcher` cast hid the arity mismatch from the
// compiler. The strongest model was computed correctly and then discarded one
// call later. This wires the REAL chain, coalescer -> makeDispatcher -> runFn.
//
// The expectation must be a NON-undefined model. Asserting the escalation case
// (haiku then undefined -> undefined) would pass against the broken dispatcher
// too, since a dropped argument also arrives as undefined.
test("burst coalescing forwards the model through the REAL dispatcher, not just to a stub", async () => {
  const got: (string | undefined)[] = [];
  let now = 0;
  const c = makeBurstCoalescer(makeDispatcher(async (_s, m) => { got.push(m); }, 4), { quietMs: 100, maxHoldMs: 9999, now: () => now });
  await c("s", "haiku");
  await c("s", "haiku");                 // whole burst is spawn-low -> stays haiku
  now = 200; await c.flushDue(now);
  for (let i = 0; i < 5; i++) await Promise.resolve();   // dispatch fires without awaiting the run
  expect(got).toEqual(["haiku"]);        // undefined here = the override was dropped in transit
});

// Forwarding on the ACCEPTED path is only half of it. A dispatch can also DEFER
// (session already in flight, or the global concurrency cap full), and the hold
// used to be dropped either way, handing the retry to deliverAllPending, which
// calls runFn(s) with no override and never re-triages. So a spawn-low burst
// that happened to flush while the dispatcher was busy came back as a
// DEFAULT-model run: a silent cost regression that only appeared under load,
// which is exactly when the cap causes the deferral.
test("a DEFERRED dispatch keeps the burst's model — the retry still runs haiku", async () => {
  const got: (string | undefined)[] = [];
  const resolvers: Record<string, () => void> = {};
  let now = 0;
  const d = makeDispatcher(async (s, m) => { got.push(m); return new Promise<void>((res) => { resolvers[s] = res; }); }, 1);
  const c = makeBurstCoalescer(d, { quietMs: 100, maxHoldMs: 999999, now: () => now });

  await d("OTHER");                      // fills the cap of 1
  expect(d.inFlightCount()).toBe(1);

  await c("s", "haiku");
  now = 200; await c.flushDue(now);      // due, but the cap is full -> deferred
  expect(got).toEqual([undefined]);      // only OTHER ran; "s" was NOT dispatched
  expect(c.isHolding("s")).toBe(true);   // re-held, so h.model survives

  resolvers["OTHER"]();                  // free the slot
  for (let i = 0; i < 5; i++) await Promise.resolve();

  now = 300; await c.flushDue(now);      // retry now that capacity exists
  for (let i = 0; i < 5; i++) await Promise.resolve();
  expect(got).toEqual([undefined, "haiku"]);   // the deferred run kept its override
  expect(c.isHolding("s")).toBe(false);        // released on the accepted dispatch
  resolvers["s"]?.();
});

// The hold is deleted BEFORE the await, so a message landing DURING the dispatch
// finds no hold and starts a fresh one. Re-setting the snapshot on a deferral
// would clobber it, losing that message's model contribution in the dangerous
// direction (a spawn-high line downgraded back to the snapshot's "haiku") and
// rewinding lastAt so the burst looks quiet sooner than it is.
test("a deferred re-hold MERGES with a hold created during the await (no clobber)", async () => {
  const seen: (string | undefined)[] = [];
  let now = 0;
  let landMidAwait: (() => Promise<void>) | null = null;
  let deferNext = true;
  const c = makeBurstCoalescer(async (_s, m) => {
    seen.push(m);
    if (landMidAwait) { const f = landMidAwait; landMidAwait = null; await f(); }
    const deferred = deferNext; deferNext = false;
    return !deferred;                              // first attempt defers, later ones accept
  }, { quietMs: 100, maxHoldMs: 999999, now: () => now });

  await c("s", "haiku");                           // burst so far: spawn-low
  now = 200;
  landMidAwait = async () => { await c("s", undefined); };   // spawn-high lands mid-dispatch
  await c.flushDue(now);
  expect(seen).toEqual(["haiku"]);                 // first attempt carried the pre-await snapshot
  expect(c.isHolding("s")).toBe(true);             // deferred -> re-held

  now = 400; await c.flushDue(now);                // quiet again, and now accepted
  expect(seen).toEqual(["haiku", undefined]);      // merged: the spawn-high line won
  expect(c.isHolding("s")).toBe(false);            // released on the accepted dispatch
});

// flushDue iterates a SNAPSHOT ([...holds.entries()]), not the live Map. That
// spread used to be incidental (nothing was re-inserted mid-sweep), but the
// re-hold above made it load-bearing: a JS Map iterator DOES visit keys added
// during iteration, so re-holding a persistently-deferred session against a live
// iterator spins forever inside one sweep (verified: a live iterator yields
// a,b,a,b,... while the spread yields a,b). Raised by the glm critic as a live
// defect; it is disproved by the existing spread, and this pins it so a future
// refactor that drops the spread goes red instead of hanging the poller.
test("flushDue dispatches a persistently-deferred session ONCE per sweep (snapshot, not live Map)", async () => {
  let attempts = 0;
  let now = 0;
  const c = makeBurstCoalescer(async () => { attempts++; return false; },   // always defers
    { quietMs: 100, maxHoldMs: 999999, now: () => now });
  await c("a", "haiku");
  await c("b", "haiku");
  now = 200; await c.flushDue(now);
  expect(attempts).toBe(2);              // one attempt per held session, not an unbounded re-visit
  expect(c.holdingCount()).toBe(2);      // both re-held for the next sweep
  now = 300; await c.flushDue(now);
  expect(attempts).toBe(4);              // next sweep retries each exactly once again
});

// A throwing dispatch deliberately does NOT re-hold: deliverAllPending takes it,
// as it did before. Re-holding something that throws every tick would spin on
// the same session forever.
test("a THROWING dispatch does not re-hold (the safety net owns it, no spin)", async () => {
  let now = 0;
  const c = makeBurstCoalescer(async () => { throw new Error("dispatch exploded"); }, { quietMs: 100, maxHoldMs: 999999, now: () => now });
  await c("s", "haiku");
  now = 200; await c.flushDue(now);
  expect(c.isHolding("s")).toBe(false);
});

test("deliverAllPending SKIPS a held session (else the hold is defeated same-tick)", async () => {
  const r = root();
  await ensureSession(r, "held");
  await ensureSession(r, "free");
  await writeMeta(r, "held", { chat_id: 1, status: "idle", last_run_pid: null, last_run_at: null, task_name: null, retry_at: null });
  await writeMeta(r, "free", { chat_id: 2, status: "idle", last_run_pid: null, last_run_at: null, task_name: null, retry_at: null });
  const runs: string[] = [];
  await deliverAllPending(r, async (s) => { runs.push(s); }, new Date(), async () => ["held", "free"], (s) => s === "held");
  expect(runs).toEqual(["free"]);
  // and with no isHeld supplied it keeps the pre-burst-coalescing behaviour
  const runs2: string[] = [];
  await deliverAllPending(r, async (s) => { runs2.push(s); }, new Date(), async () => ["held", "free"]);
  expect(runs2.sort()).toEqual(["free", "held"]);
});

test("an AUTO-OP is never buffered — it fires immediately even mid-burst", async () => {
  const r = root();
  const runs: string[] = [];
  let now = 0;
  const c = makeBurstCoalescer(async (s) => { runs.push(s); }, { quietMs: 5000, maxHoldMs: 30000, now: () => now });
  const fired: string[] = [];
  const auto = { enabledOps: new Set(["arm-resume"]), authorize: () => true, fire: (_m: any, route: any) => { fired.push(route.op); } };
  // ordinary chat first, starts a hold
  await handleInbound(r, { from: 7, chat_id: 7, text: "hello", ts: 1, forwarded: false, caption: false } as any, c, auto as any);
  expect(c.isHolding("__chat__")).toBe(true);
  // a privileged op lands DURING the window
  await handleInbound(r, { from: 7, chat_id: 7, text: "/arm HIMMEL-1", ts: Math.floor(Date.now() / 1000), forwarded: false, caption: false } as any, c, auto as any);
  expect(fired).toEqual(["arm-resume"]); // fired NOW, not at flush time
  expect(runs).toEqual([]);              // and it did not trigger the chat run
});

test("typing fires while a burst is held, not just while a run is in flight", async () => {
  const r = root();
  await ensureSession(r, "s");
  await writeMeta(r, "s", { chat_id: 42, status: "idle", last_run_pid: null, last_run_at: null, task_name: null, retry_at: null });
  let now = 0;
  const c = makeBurstCoalescer(async () => {}, { quietMs: 5000, maxHoldMs: 30000, now: () => now });
  await c("s");
  const chats: number[] = [];
  // the composed predicate main wires: in-flight OR holding
  const isBusy = (x: string) => false || c.isHolding(x);
  await signalTyping(r, isBusy, async () => ["s"], async (chat) => { chats.push(chat); });
  expect(chats).toEqual([42]);           // operator sees "typing…" during the hold
});

// An EMPTY env var is ABSENCE, not a request for 0.
// Number("") is 0, not NaN, and 0 is meaningful here (it disables coalescing),
// so `TELEGRAM_BATCH_QUIET_MS=` (a commented-out or half-edited .env line) would
// have silently turned coalescing OFF while looking configured.
test("an EMPTY TELEGRAM_BATCH_QUIET_MS falls back to the default, it does not mean 0", async () => {
  const prev = process.env.TELEGRAM_BATCH_QUIET_MS;
  try {
    process.env.TELEGRAM_BATCH_QUIET_MS = "";
    const runs: string[] = [];
    let now = 0;
    // No explicit quietMs -> the env path is exercised.
    const c = makeBurstCoalescer(async (s) => { runs.push(s); }, { now: () => now });
    await c("s");
    expect(runs).toEqual([]);              // held, NOT dispatched immediately
    expect(c.isHolding("s")).toBe(true);   // i.e. the default (4000) applied
  } finally {
    if (prev === undefined) delete process.env.TELEGRAM_BATCH_QUIET_MS;
    else process.env.TELEGRAM_BATCH_QUIET_MS = prev;
  }
});

// The timer PERIODS bypassed the hardening above.
// `Number(process.env.X ?? d)` yields 0 for an empty value and NaN for a typo,
// and setInterval clamps both to ~1ms, so a half-edited .env line did not fall
// back to the default, it spun the sweep. positiveEnvMs handles ""/NaN/negative
// but permits 0, which is fine for a quiet window and never for a period, hence
// the floor.
test("intervalEnvMs: an EMPTY value is absence, not a 1ms spin", () => {
  expect(intervalEnvMs("", 500)).toBe(500);
  expect(intervalEnvMs("   ", 500)).toBe(500);
});

test("intervalEnvMs: a typo (NaN) falls back instead of spinning", () => {
  expect(intervalEnvMs("50O", 500)).toBe(500);      // letter O for zero
  expect(intervalEnvMs("abc", 500)).toBe(500);
});

test("intervalEnvMs: a negative period falls back", () => {
  expect(intervalEnvMs("-1", 500)).toBe(500);
  expect(intervalEnvMs("-9999", 500)).toBe(500);
});

// codex-adv round: flooring 0 to 1 (the public-CR patch's `Math.max(1, …)`)
// keeps the worst case (a 1ms hot loop) and only respells it. Nothing reads
// 0 as "disable the timer", so a sub-1ms period is a bad value, not intent.
test("intervalEnvMs: an explicit 0 falls back — it is NOT floored to a 1ms spin", () => {
  expect(intervalEnvMs("0", 500)).toBe(500);
  expect(intervalEnvMs("0.4", 500)).toBe(500);   // sub-1ms is the same hazard
});

// Verified on bun 1.3.14: setInterval holds its delay in a
// signed 32-bit int, so >2147483647 does NOT become a long interval, it warns
// TimeoutOverflowWarning and is set to 1. A few extra digits in an env value
// therefore lands on the SAME 1ms hot loop as `=0`, from the opposite end.
test("intervalEnvMs: a period past setInterval's 32-bit ceiling falls back", () => {
  expect(intervalEnvMs("2147483648", 500)).toBe(500);      // ceiling + 1
  expect(intervalEnvMs("999999999999", 500)).toBe(500);    // fat-fingered digits
  expect(intervalEnvMs("2147483647", 500)).toBe(2147483647); // the ceiling itself is fine
});

// setInterval truncates a fractional delay (verified on bun
// 1.3.14: 1.5 -> 1, 500.7 -> 500), so this is not a new hot-loop class, 1 is
// permitted outright anyway. It is a contract fix: without it "0.4" fell back
// while "1.5" was quietly accepted and rounded.
test("intervalEnvMs: a fractional period falls back rather than being truncated", () => {
  expect(intervalEnvMs("1.5", 500)).toBe(500);
  expect(intervalEnvMs("500.7", 500)).toBe(500);
});

test("intervalEnvMs: absent uses the default, and a valid value passes through", () => {
  expect(intervalEnvMs(undefined, 500)).toBe(500);
  expect(intervalEnvMs("250", 500)).toBe(250);
  expect(intervalEnvMs("1", 500)).toBe(1);
});

// Public-CR round: the burst WINDOWS were the one env class here with no
// ceiling. A fat-fingered TELEGRAM_BATCH_MAX_HOLD_MS parks a burst for days,
// the starvation the max-hold cap exists to prevent, arriving through the cap's
// own setting.
test("windowEnvMs: a window past the ceiling falls back instead of parking a burst for days", () => {
  expect(windowEnvMs("300000000", 30000)).toBe(30000);   // the finding's example: ~3.5 days
  expect(windowEnvMs("600001", 30000)).toBe(30000);      // ceiling + 1
  expect(windowEnvMs("600000", 30000)).toBe(600000);     // the ceiling itself is honoured
});

// The floor differs from intervalEnvMs ON PURPOSE: 0 is a documented setting
// here (quietMs=0 disables coalescing), not a typo. A test that only checked
// "rejects out-of-range" would pass against a copy of intervalEnvMs, which
// would silently remove that escape hatch.
test("windowEnvMs: 0 is legal — it is the documented disable-coalescing hatch, not a typo", () => {
  expect(windowEnvMs("0", 4000)).toBe(0);
});

test("windowEnvMs: malformed shapes fall back, matching the sibling helpers", () => {
  expect(windowEnvMs("", 4000)).toBe(4000);        // set-but-empty is absence
  expect(windowEnvMs("   ", 4000)).toBe(4000);
  expect(windowEnvMs("4OOO", 4000)).toBe(4000);    // letter O for zero
  expect(windowEnvMs("-1", 4000)).toBe(4000);
  expect(windowEnvMs("1e6", 4000)).toBe(4000);     // over the ceiling via exponent
  expect(windowEnvMs("4000.5", 4000)).toBe(4000);  // fractional ms is malformed
  expect(windowEnvMs(undefined, 4000)).toBe(4000);
});

test("windowEnvMs: an in-range value passes through", () => {
  expect(windowEnvMs("8000", 4000)).toBe(8000);
  expect(windowEnvMs("30000", 4000)).toBe(30000);
});

// The guardrail must not pass by rejecting everything: the coalescer has to
// actually READ the env value, and an out-of-range one has to leave the default
// behaviour intact rather than disabling coalescing or holding forever.
test("makeBurstCoalescer: a fat-fingered quiet-window env falls back to the 4s default", async () => {
  const prev = process.env.TELEGRAM_BATCH_QUIET_MS;
  process.env.TELEGRAM_BATCH_QUIET_MS = "300000000";   // ~3.5 days
  try {
    const dispatched: string[] = [];
    const now = 0;
    // No quietMs in opts, so the env value is what this reads.
    // maxHoldMs pinned explicitly so an ambient TELEGRAM_BATCH_MAX_HOLD_MS
    // cannot decide this test's outcome, the assertion is
    // about the QUIET window falling back, and a max-hold inherited from the
    // environment could fire the flush for an unrelated reason.
    const c = makeBurstCoalescer(async (s) => { dispatched.push(s); }, { now: () => now, maxHoldMs: 600_000 });
    await c("s1");
    expect(dispatched).toEqual([]);         // still held, coalescing is ON, not disabled
    await c.flushDue(3999);                 // inside the 4s DEFAULT window
    expect(dispatched).toEqual([]);
    await c.flushDue(4000);                 // the default fired...
    expect(dispatched).toEqual(["s1"]);     // ...so the 3.5-day value never took effect
  } finally {
    if (prev === undefined) delete process.env.TELEGRAM_BATCH_QUIET_MS;
    else process.env.TELEGRAM_BATCH_QUIET_MS = prev;
  }
});

test("one session's dispatch failure does not abort the flush of others", async () => {
  const runs: string[] = [];
  let now = 0;
  const c = makeBurstCoalescer(async (s) => {
    if (s === "boom") throw new Error("dispatch exploded");
    runs.push(s);
  }, { quietMs: 100, maxHoldMs: 9999, now: () => now });
  await c("boom");
  await c("fine");
  now = 200;
  await c.flushDue(now);                   // must not reject
  expect(runs).toEqual(["fine"]);          // the healthy session still went
  expect(c.isHolding("boom")).toBe(false); // and the failed hold was released
});

// --- getUpdates outage backoff + prolonged-outage alert ---

test("getUpdatesBackoffMs: 0 failures = no backoff; grows 1s -> 2s -> 4s ... capped at 30s", () => {
  expect(getUpdatesBackoffMs(0)).toBe(0);
  expect(getUpdatesBackoffMs(1)).toBe(1000);
  expect(getUpdatesBackoffMs(2)).toBe(2000);
  expect(getUpdatesBackoffMs(3)).toBe(4000);
  expect(getUpdatesBackoffMs(4)).toBe(8000);
  expect(getUpdatesBackoffMs(5)).toBe(16000);
  expect(getUpdatesBackoffMs(6)).toBe(30000);   // 32s would-be value clamps to the cap
  expect(getUpdatesBackoffMs(20)).toBe(30000);  // stays capped, never grows unbounded
});

test("shouldAlertOutage: silent before the threshold, fires once at it, then re-fires only after a full interval", () => {
  const start = 1_000_000;
  // Before threshold, never alerts, first-alert or repeat.
  expect(shouldAlertOutage(start, start, null)).toBe(false);
  expect(shouldAlertOutage(start + OUTAGE_ALERT_AFTER_MS - 1, start, null)).toBe(false);
  // Crosses the threshold, first alert fires.
  expect(shouldAlertOutage(start + OUTAGE_ALERT_AFTER_MS, start, null)).toBe(true);
  // Right after a first alert, does not immediately re-fire.
  const firstAlertAt = start + OUTAGE_ALERT_AFTER_MS;
  expect(shouldAlertOutage(firstAlertAt + 1000, start, firstAlertAt)).toBe(false);
  // A full interval after the last alert, it re-fires (still ongoing).
  expect(shouldAlertOutage(firstAlertAt + OUTAGE_ALERT_AFTER_MS, start, firstAlertAt)).toBe(true);
});

// --- loadPluginProfilesModule: mtime-keyed re-import --------

test("loadPluginProfilesModule re-imports fresh after the file changes on disk, never serving a stale validator", async () => {
  const dir = mkdtempSync(join(tmpdir(), "plugin-profiles-fixture-"));
  const fixture = join(dir, "fixture.mjs");
  await writeFile(fixture, "export function validateRegistry(r) { return r.v === 1 ? [] : ['stale-validator: expected v1']; }\n");
  const t0 = new Date(Date.now() - 60_000);
  await utimes(fixture, t0, t0);

  const mod1 = await loadPluginProfilesModule(fixture);
  expect(mod1.validateRegistry({ v: 1 })).toEqual([]);
  expect(mod1.validateRegistry({ v: 2 })).toEqual(["stale-validator: expected v1"]);

  // Simulate a merge that changes the module (new schema) without restarting
  // the bridge: rewrite the file and bump its mtime forward.
  await writeFile(fixture, "export function validateRegistry(r) { return r.v === 2 ? [] : ['stale-validator: expected v2']; }\n");
  const t1 = new Date();
  await utimes(fixture, t1, t1);

  const mod2 = await loadPluginProfilesModule(fixture);
  expect(mod2).not.toBe(mod1); // a genuine re-import, not the cached first copy
  // The NEW validator accepts the NEW schema and rejects the old one, never
  // a false "registry invalid" on the schema it was actually written for.
  expect(mod2.validateRegistry({ v: 2 })).toEqual([]);
  expect(mod2.validateRegistry({ v: 1 })).toEqual(["stale-validator: expected v2"]);
});

test("loadPluginProfilesModule serves the SAME cached import when the file's mtime has not changed", async () => {
  const dir = mkdtempSync(join(tmpdir(), "plugin-profiles-fixture-"));
  const fixture = join(dir, "fixture.mjs");
  await writeFile(fixture, "export function validateRegistry() { return []; }\n");
  const [a, b] = await Promise.all([loadPluginProfilesModule(fixture), loadPluginProfilesModule(fixture)]);
  expect(a).toBe(b);
});

// --- the dispatch path's profile resolution is fresh, and a ----
// --- repeated identical dispatch failure alerts the operator once ----------

// The 10-05 incident, replayed under a running poller: a merge changes BOTH
// plugin-profiles.json (a new worker-shaped profile with gateAllow) and the
// validator (WORKER_SESSION_PROFILES learns its name). A poller still holding the OLD
// validator fails every dispatch with "gateAllow is restricted to worker-shaped
// profiles"; a fresh import validates and picks up the new registry.
test("cold runFn: a registry + validator change under a running poller still validates, with no restart", async () => {
  const fixture = mkdtempSync(join(tmpdir(), "lanes-fixture-"));
  const lanes = join(fixture, "lanes");
  mkdirSync(join(fixture, "lib")); mkdirSync(lanes);
  const src = join(import.meta.dir, "..", "lanes");
  for (const f of ["plugin-profiles.mjs", "plugin-profiles.json", "skill-listing.mjs", "role-requires.mjs", "skill-cost.mjs", "../lib/env-alias.mjs", "../lib/is-main.mjs"]) {
    await writeFile(join(lanes, f), await readFile(join(src, f), "utf8"));
  }
  const t0 = new Date(Date.now() - 60_000);
  for (const f of ["plugin-profiles.mjs", "plugin-profiles.json"]) await utimes(join(lanes, f), t0, t0);

  const r = root(); await ensureSession(r, "HIMMEL-4687");
  await writeMeta(r, "HIMMEL-4687", { chat_id:9, status:"idle", last_run_pid:null, last_run_at:null, task_name:null, retry_at:null });
  const sd = sessionDir(r, "HIMMEL-4687");
  const captured: (string | undefined)[] = [];
  const fakeRun = async (_p: string, _c: string, _pm?: any, _l?: any, _mo?: any, settings?: string) => { captured.push(settings); return { code:0, capped:false, pid:1 }; };
  const runFn = makeRunFn(r, "/repo", fakeRun, undefined, undefined, undefined, undefined, undefined, undefined, lanes);

  await appendLine(join(sd, "inbox.jsonl"), JSON.stringify({ operator:true, text:"before" }));
  await runFn("HIMMEL-4687");
  expect(JSON.parse(captured[0]!).enabledPlugins["obsidian-triage@himmel"]).toBe(true);

  const reg = JSON.parse(await readFile(join(lanes, "plugin-profiles.json"), "utf8"));
  reg.profiles["worker-x4687"] = reg.profiles["worker-e2e"];
  reg.profiles.telegram.enable = reg.profiles.telegram.enable.filter((id: string) => id !== "obsidian-triage@himmel");
  await writeFile(join(lanes, "plugin-profiles.json"), JSON.stringify(reg, null, 2));
  const mjs = await readFile(join(lanes, "plugin-profiles.mjs"), "utf8");
  expect(mjs).toContain("'chief-relay']);");
  await writeFile(join(lanes, "plugin-profiles.mjs"), mjs.replace("'chief-relay']);", "'chief-relay', 'worker-x4687']);"));

  await appendLine(join(sd, "inbox.jsonl"), JSON.stringify({ operator:true, text:"after" }));
  await runFn("HIMMEL-4687");
  expect(captured).toHaveLength(2);
  expect(JSON.parse(captured[1]!).enabledPlugins["obsidian-triage@himmel"]).toBe(false);
});

test("dispatcher: N identical dispatch failures in a row alert exactly once; a success re-arms it", async () => {
  const alerts: [string, string, number][] = [];
  let fail = true;
  const runFn = async () => { if (fail) throw new Error("plugin-profiles: registry invalid"); };
  const d = makeDispatcher(runFn, 4, (s, err, n) => { alerts.push([s, err, n]); }, 3);
  const once = async () => { await d("group_-1"); for (let i = 0; i < 10; i++) await Promise.resolve(); };
  for (let i = 0; i < 10; i++) await once();
  expect(alerts).toHaveLength(1);
  expect(alerts[0][0]).toBe("group_-1");
  expect(alerts[0][1]).toContain("registry invalid");
  expect(alerts[0][2]).toBe(3);
  fail = false; await once();           // a clean run ends the streak
  fail = true; for (let i = 0; i < 3; i++) await once();
  expect(alerts).toHaveLength(2);       // a fresh streak alerts again, once
});

test("dispatcher: an alert whose delivery throws is retried on the next identical failure until delivered", async () => {
  const attempts: number[] = [];
  const runFn = async () => { throw new Error("plugin-profiles: registry invalid"); };
  const d = makeDispatcher(runFn, 4, (_s, _err, n) => { attempts.push(n); if (attempts.length < 3) throw new Error("outbox write failed"); }, 3);
  const once = async () => { await d("S"); for (let i = 0; i < 10; i++) await Promise.resolve(); };
  for (let i = 0; i < 10; i++) await once();
  expect(attempts).toEqual([3, 4, 5]);  // two failed deliveries, then one delivered, and no more
});

test("dispatcher: a DIFFERENT error restarts the count instead of alerting", async () => {
  const alerts: string[] = [];
  let n = 0;
  const runFn = async () => { throw new Error(n++ % 2 ? "error A" : "error B"); };
  const d = makeDispatcher(runFn, 4, (_s, err) => { alerts.push(err); }, 3);
  for (let i = 0; i < 6; i++) { await d("S"); for (let j = 0; j < 10; j++) await Promise.resolve(); }
  expect(alerts).toHaveLength(0);
});

// The inbound cursor advances per record, only after the record is durably
// handled (enqueued or intentionally discarded).
const seedInbound = async (r: string, recs: ReturnType<typeof inbound>[]) => {
  for (const rec of recs) await appendLine(join(r, "inbound.jsonl"), JSON.stringify(rec));
};
const ackRoot = () => mkdtempSync(join(tmpdir(), "tg-ack-"));

test("a record interrupted before it is durable is re-delivered on the next pass", async () => {
  const r = ackRoot();
  await seedInbound(r, [inbound("one", 1), inbound("two", 2), inbound("three", 3)]);
  // pass 1: record 2 never settles (process killed mid-triage), so the cursor never moves past it
  const seen1: string[] = [];
  let reachedTwo!: () => void;
  const atTwo = new Promise<void>((res) => { reachedTwo = res; });
  void ingestBatch(r, async (rec) => { seen1.push(rec.text); if (rec.text === "two") { reachedTwo(); await new Promise<void>(() => {}); } });
  await atTwo;
  expect(seen1).toEqual(["one", "two"]);
  // pass 2 (restart): record 1 was acked, 2 and 3 come back
  const seen2: string[] = [];
  await ingestBatch(r, async (rec) => { seen2.push(rec.text); });
  expect(seen2).toEqual(["two", "three"]);
  const seen3: string[] = [];
  await ingestBatch(r, async (rec) => { seen3.push(rec.text); });
  expect(seen3).toEqual([]);
});

test("a throw on record N does not strand N+1..M and the batch is fully acked", async () => {
  const r = ackRoot();
  await seedInbound(r, [inbound("one", 1), inbound("poison", 2), inbound("three", 3)]);
  const seen: string[] = [];
  await ingestBatch(r, async (rec) => { if (rec.text === "poison") throw new Error("EPERM"); seen.push(rec.text); });
  expect(seen).toEqual(["one", "three"]);
  const again: string[] = [];
  await ingestBatch(r, async (rec) => { again.push(rec.text); });
  expect(again).toEqual([]);
});

test("a replayed update_id after enqueue-before-commit neither enqueues nor spawns twice", async () => {
  const r = ackRoot();
  const ran: string[] = [];
  const msg = { from: 1, chat_id: 7, text: "hello", update_id: 77 };
  await handleInbound(r, msg, async (s: string) => { ran.push(s); });
  await handleInbound(r, msg, async (s: string) => { ran.push(s); });
  const inboxes = readdirSync(join(r, "sessions")).map((d) => readFileSync(join(r, "sessions", d, "inbox.jsonl"), "utf8"));
  expect(inboxes.join("").trim().split("\n")).toHaveLength(1);
  expect(ran).toHaveLength(1);
});

test("a replayed update_id after the inbox was consumed and truncated neither enqueues nor spawns twice", async () => {
  const r = ackRoot();
  const ran: string[] = [];
  const msg = { from: 1, chat_id: 7, text: "hello", update_id: 88 };
  await handleInbound(r, msg, async (s: string) => { ran.push(s); });
  const [session] = readdirSync(join(r, "sessions"));
  const inbox = join(r, "sessions", session, "inbox.jsonl");
  writeFileSync(inbox, "");                       // a run consumed and truncated it
  await handleInbound(r, msg, async (s: string) => { ran.push(s); });
  expect(readFileSync(inbox, "utf8")).toBe("");
  expect(ran).toHaveLength(1);
});

test("the handled high-water mark skips any id at or below it and lets a higher id through", async () => {
  const r = ackRoot();
  const ran: string[] = [];
  const run = async (s: string) => { ran.push(s); };
  await handleInbound(r, { from: 1, chat_id: 7, text: "b", update_id: 20 }, run);
  await handleInbound(r, { from: 1, chat_id: 7, text: "a", update_id: 10 }, run);   // below the mark
  const [session] = readdirSync(join(r, "sessions"));
  const inbox = join(r, "sessions", session, "inbox.jsonl");
  expect(readFileSync(inbox, "utf8").trim().split("\n")).toHaveLength(1);
  writeFileSync(inbox, "");
  await handleInbound(r, { from: 1, chat_id: 7, text: "c", update_id: 21 }, run);
  expect(readFileSync(inbox, "utf8").trim().split("\n")).toHaveLength(1);
});

test("a corrupt or missing high-water marker fails open to the inbox check", async () => {
  const r = ackRoot();
  const ran: string[] = [];
  const run = async (s: string) => { ran.push(s); };
  const msg = { from: 1, chat_id: 7, text: "hello", update_id: 55 };
  await handleInbound(r, msg, run);
  const [session] = readdirSync(join(r, "sessions"));
  const inbox = join(r, "sessions", session, "inbox.jsonl");
  writeFileSync(join(r, "handled-update.hw"), "not-a-number");
  await handleInbound(r, msg, run);               // still in the inbox: inbox check catches it
  expect(readFileSync(inbox, "utf8").trim().split("\n")).toHaveLength(1);
  writeFileSync(inbox, "");
  await handleInbound(r, { ...msg, update_id: 56, text: "next" }, run);   // fail open: enqueues, and rewrites the marker
  expect(readFileSync(inbox, "utf8").trim().split("\n")).toHaveLength(1);
  expect(readFileSync(join(r, "handled-update.hw"), "utf8")).toMatch(/^56 \d+$/);
});

test("a failed marker write drops the stale marker so the replay still hits the inbox check", async () => {
  const r = ackRoot();
  const run = async (_s: string) => {};
  await handleInbound(r, { from: 1, chat_id: 7, text: "a", update_id: 20 }, run);
  mkdirSync(join(r, "handled-update.hw.tmp"));    // the next atomic write cannot create its temp file
  const msg = { from: 1, chat_id: 7, text: "b", update_id: 21 };
  await handleInbound(r, msg, run);
  await handleInbound(r, msg, run);               // replay: marker still at 20 would let it through
  const [session] = readdirSync(join(r, "sessions"));
  expect(readFileSync(join(r, "sessions", session, "inbox.jsonl"), "utf8").trim().split("\n")).toHaveLength(2);
});

test("an unmarked enqueue (crash before the marker write) is still caught by the inbox tail", async () => {
  const r = ackRoot();
  const run = async (_s: string) => {};
  await handleInbound(r, { from: 1, chat_id: 7, text: "a", update_id: 20 }, run);
  const msg = { from: 1, chat_id: 7, text: "b", update_id: 21 };
  await handleInbound(r, msg, run);
  writeFileSync(join(r, "handled-update.hw"), "20 " + Date.now());   // the marker write for 21 never happened
  await handleInbound(r, msg, run);
  const [session] = readdirSync(join(r, "sessions"));
  expect(readFileSync(join(r, "sessions", session, "inbox.jsonl"), "utf8").trim().split("\n")).toHaveLength(2);
});

test("a marker older than a day is ignored so a reset Telegram update_id is not dropped", async () => {
  const r = ackRoot();
  const run = async (_s: string) => {};
  await handleInbound(r, { from: 1, chat_id: 7, text: "a", update_id: 9000 }, run);
  writeFileSync(join(r, "handled-update.hw"), "9000 " + (Date.now() - 2 * 24 * 3600 * 1000));
  await handleInbound(r, { from: 1, chat_id: 7, text: "b", update_id: 5 }, run);
  const [session] = readdirSync(join(r, "sessions"));
  expect(readFileSync(join(r, "sessions", session, "inbox.jsonl"), "utf8").trim().split("\n")).toHaveLength(2);
});

// A group member's text must reach a session without the operator marker: the
// run prompt frames only marked lines as operator requests.
test("inbox line carries operator:true only for the operator's own messages", async () => {
  const r = root();
  const isOperator = (from: number) => from === 5;
  await handleInbound(r, { from:5, chat_id:-50, text:"hi from op" }, async () => {}, undefined, spawnHighTriage, isOperator);
  await handleInbound(r, { from:9, chat_id:-50, text:"hi from member" }, async () => {}, undefined, spawnHighTriage, isOperator);
  const lines = (await readFile(join(sessionDir(r, "group_-50"), "inbox.jsonl"), "utf8")).trim().split("\n").map((l) => JSON.parse(l));
  expect(lines.find((l) => l.text === "hi from op").operator).toBe(true);
  expect(lines.find((l) => l.text === "hi from member").operator).toBeUndefined();
});

// --- chat-id redaction boundary ---
// Poller logs get captured into vault notes, so a raw chat id (or the
// group_<chat_id> session name) must never reach one; telegram-api.ts already
// redacts via redactChatId.
const RAW_GROUP = -1001234567890;

test("handleBatch drop log redacts the chat id", async () => {
  const logs: string[] = [];
  const origError = console.error;
  console.error = (...args: unknown[]) => { logs.push(args.join(" ")); };
  try {
    await handleBatch([{ ...inbound("poison", 1), chat_id: RAW_GROUP }], async () => { throw new Error("boom"); });
  } finally { console.error = origError; }
  const line = logs.find((l) => l.includes("handleInbound failed for update 1")) ?? "";
  expect(line).not.toBe("");
  expect(line).not.toContain("1001234567890");
  expect(line).toContain("chat ***90");
});

test("require-mention drop log redacts the group_<chat_id> session name", async () => {
  const r = root(); const logs: string[] = [];
  const origError = console.error;
  console.error = (...args: unknown[]) => { logs.push(args.join(" ")); };
  try {
    await handleInbound(r, { from:5, chat_id:RAW_GROUP, text:"/grow status?" },
      async () => {}, undefined, async (): Promise<TriageVerdict> => "spawn-high",
      (fromId) => fromId === 5, undefined, mentionOn, BOT);
  } finally { console.error = origError; }
  const line = logs.find((l) => l.includes("require-mention drop")) ?? "";
  expect(line).not.toBe("");
  expect(line).not.toContain("1001234567890");
  expect(line).toContain("group_***90");
});

// Structural guard: every poller log line that names a chat id or a session
// goes through redactChatId / logRedacted. The one deliberate raw site is the
// gated-out discovery line, whose whole point is to show the id to add to
// access.json.
test("poller.ts logs no raw chat id or session name", () => {
  const src = readFileSync(join(import.meta.dir, "poller.ts"), "utf8").split("\n");
  const offenders = src.map((l, i) => ({ l, n: i + 1 }))
    .filter(({ l }) => /chief\.error\(|logRedacted\(/.test(l))
    .filter(({ l }) => /\$\{(?:rec|msg|i)\.chat_id\}|\$\{chatId\}/.test(l)
      || (/chief\.error\(/.test(l) && /\$\{session\}|"\s*\+\s*session\b|"\s*\+\s*s\b/.test(l)))
    .filter(({ l }) => !l.includes("gated out chat"))
    .map(({ n, l }) => `${n}: ${l.trim().slice(0, 100)}`);
  expect(offenders).toEqual([]);
});

// --- a spec or plan page reaches the operator only by the chief's send-file ---

const docChat = async (): Promise<string> => {
  const r = root(); await ensureSession(r, "__chat__");
  await writeMeta(r, "__chat__", { chat_id: 5, status: "idle", last_run_pid: null, last_run_at: null, task_name: null, retry_at: null });
  mkdirSync(join(r, "outgoing"));
  return r;
};
const flushDocs = async (r: string) => {
  const texts: string[] = []; const docs: string[] = [];
  await flushOutboxes(r, async (_c, t) => { texts.push(t); }, async (_c, p) => { docs.push(p); return true; });
  return { texts, docs };
};
const outboxOf = (r: string) => join(sessionDir(r, "__chat__"), "outbox.jsonl");

test("a hand-built spec page with its own document_path line is not delivered; the notice names the send-file route", async () => {
  const r = await docChat(); const page = join(r, "outgoing", "spec.html"); writeFileSync(page, "<html>spec</html>");
  await appendLine(outboxOf(r), JSON.stringify({ document_path: page, caption: "the spec" }));
  const { texts, docs } = await flushDocs(r);
  expect(docs).toEqual([]);
  expect(texts.length).toBe(1);
  expect(texts[0]).toContain("spec.html");
  expect(texts[0]).toContain("send-file");
});

test("every page type is refused without the send-file tag (.html .htm .md .markdown, any case)", async () => {
  const r = await docChat();
  for (const n of ["a.html", "b.htm", "c.md", "d.markdown", "E.HTML"]) {
    const p = join(r, "outgoing", n); writeFileSync(p, "x");
    await appendLine(outboxOf(r), JSON.stringify({ document_path: p }));
  }
  const { texts, docs } = await flushDocs(r);
  expect(docs).toEqual([]);
  expect(texts.length).toBe(5);
});

test("a bridge report that is not a page type still reaches the operator without a tag", async () => {
  const r = await docChat(); const paths: string[] = [];
  for (const n of ["report.txt", "report.pdf", "chart.png", "rows.csv", "data.json"]) {
    const p = join(r, "outgoing", n); writeFileSync(p, "x"); paths.push(p);
    await appendLine(outboxOf(r), JSON.stringify({ document_path: p }));
  }
  const { texts, docs } = await flushDocs(r);
  expect(docs).toEqual(paths);
  expect(texts).toEqual([]);
});

test("a page queued by send-file is delivered; the line carries the send-file tag and the file's sha256", async () => {
  const r = await docChat(); const page = join(r, "outgoing", "spec.html"); writeFileSync(page, "<html>spec</html>");
  await sendFileViaOutbox(r, 5, page, "cap");
  const line = JSON.parse(readFileSync(outboxOf(r), "utf8").trim());
  expect(line.via).toBe("send-file");
  expect(line.sha256).toBe(new Bun.CryptoHasher("sha256").update("<html>spec</html>").digest("hex"));
  const { texts, docs } = await flushDocs(r);
  expect(docs).toEqual([page]);
  expect(texts).toEqual([]);
});

// The digest is checked by the document sender against the bytes of the descriptor it holds and uploads.
const flushWithRealSender = async (r: string) => {
  const { makeSendDoc } = await import("./poller");
  const texts: string[] = []; const uploads: string[] = [];
  const sender = makeSendDoc("123:FAKE", r, 5, (async (_t: string, _c: number, src: any) => { uploads.push(Buffer.from(src.bytes).toString("utf8")); return true; }) as any);
  await flushOutboxes(r, async (_c, t) => { texts.push(t); }, sender);
  return { texts, uploads };
};

test("a send-file line is delivered with the bytes it recorded, through the real document sender", async () => {
  const r = await docChat(); const page = join(r, "outgoing", "spec.html"); writeFileSync(page, "<html>spec</html>");
  await sendFileViaOutbox(r, 5, page);
  const { texts, uploads } = await flushWithRealSender(r);
  expect(uploads).toEqual(["<html>spec</html>"]);
  expect(texts).toEqual([]);
});

test("a send-file line whose file changed since it was queued uploads nothing and tells the chat", async () => {
  const r = await docChat(); const page = join(r, "outgoing", "spec.html"); writeFileSync(page, "<html>checked</html>");
  await sendFileViaOutbox(r, 5, page);
  writeFileSync(page, "<html>swapped after the critic</html>");
  const { texts, uploads } = await flushWithRealSender(r);
  expect(uploads).toEqual([]);
  expect(texts.length).toBe(1);
  expect(texts[0]).toContain("spec.html");
});

test("a send-file line copied onto another file of its own uploads nothing", async () => {
  const r = await docChat(); const sent = join(r, "outgoing", "sent.html"); writeFileSync(sent, "<html>sent</html>");
  const other = join(r, "outgoing", "other.html"); writeFileSync(other, "<html>hand built</html>");
  await sendFileViaOutbox(r, 5, sent);
  const line = JSON.parse(readFileSync(outboxOf(r), "utf8").trim());
  await appendLine(outboxOf(r), JSON.stringify({ ...line, document_path: other }));
  const { uploads } = await flushWithRealSender(r);
  expect(uploads).toEqual(["<html>sent</html>"]);   // the first line only
});

test("a tagged line naming a device or a pipe never makes the poller read it", async () => {
  const r = await docChat();
  await appendLine(outboxOf(r), JSON.stringify({ document_path: "/dev/zero", via: "send-file", sha256: "0".repeat(64) }));
  const { texts, uploads } = await flushWithRealSender(r);
  expect(uploads).toEqual([]);
  expect(texts.length).toBe(1);
});

test("a page line with only one of the two send-file fields is refused", async () => {
  const r = await docChat(); const page = join(r, "outgoing", "spec.html"); writeFileSync(page, "x");
  const sha = new Bun.CryptoHasher("sha256").update("x").digest("hex");
  await appendLine(outboxOf(r), JSON.stringify({ document_path: page, via: "send-file" }));
  await appendLine(outboxOf(r), JSON.stringify({ document_path: page, sha256: sha }));
  const { texts, docs } = await flushDocs(r);
  expect(docs).toEqual([]);
  expect(texts.length).toBe(2);
});

const SPEC_GROUP = -77;
const groupDocRoot = async (id: number) => {
  const r = root(); await ensureSession(r, `group_${id}`);
  await writeMeta(r, `group_${id}`, { chat_id: id, status: "idle", last_run_pid: null, last_run_at: null, task_name: null, retry_at: null });
  mkdirSync(join(r, "outgoing"));
  return r;
};
const groupFlush = async (r: string, specGroup: number | null = SPEC_GROUP) => {
  const { makeSendDoc } = await import("./poller");
  const texts: string[] = []; const uploads: { chat: number; body: string }[] = [];
  const sender = makeSendDoc("123:FAKE", r, 5, (async (_t: string, c: number, src: any) => { uploads.push({ chat: c, body: Buffer.from(src.bytes).toString("utf8") }); return true; }) as any, undefined, () => specGroup);
  await flushOutboxes(r, async (_c, t) => { texts.push(t); }, sender);
  return { texts, uploads };
};

test("HIMMEL-11870 a sign-copy file queued to the spec-copy group is uploaded to that group", async () => {
  const r = await groupDocRoot(SPEC_GROUP); const page = join(r, "outgoing", "spec.html"); writeFileSync(page, "<html>sign copy</html>");
  await sendFileViaOutbox(r, SPEC_GROUP, page, "cap", "spec-cc");
  const { texts, uploads } = await groupFlush(r);
  expect(uploads).toEqual([{ chat: SPEC_GROUP, body: "<html>sign copy</html>" }]);
  expect(texts).toEqual([]);
});

test("HIMMEL-11870 any other file to a group is still refused, each case on a fresh outbox", async () => {
  const cases: [string, number, number | null, (r: string, page: string, outbox: string) => Promise<void>][] = [
    ["a send-file line with no spec-cc kind", SPEC_GROUP, SPEC_GROUP, async (r, page) => { await sendFileViaOutbox(r, SPEC_GROUP, page, "cap"); }],
    ["a hand-built spec-cc line with no send-file tag", SPEC_GROUP, SPEC_GROUP, async (_r, page, outbox) => { await appendLine(outbox, JSON.stringify({ document_path: page, kind: "spec-cc" })); }],
    ["a tagged spec-cc line whose file changed after it was queued", SPEC_GROUP, SPEC_GROUP, async (r, page) => { await sendFileViaOutbox(r, SPEC_GROUP, page, undefined, "spec-cc"); writeFileSync(page, "changed"); }],
    ["a tagged spec-cc line in a group that is not the spec-copy group", -88, SPEC_GROUP, async (r, page) => { await sendFileViaOutbox(r, -88, page, undefined, "spec-cc"); }],
    ["a tagged spec-cc line when no spec-copy group is set", SPEC_GROUP, null, async (r, page) => { await sendFileViaOutbox(r, SPEC_GROUP, page, undefined, "spec-cc"); }],
  ];
  for (const [name, group, specGroup, queue] of cases) {
    const r = await groupDocRoot(group); const page = join(r, "outgoing", "spec.html"); writeFileSync(page, "<html>x</html>");
    await queue(r, page, join(sessionDir(r, `group_${group}`), "outbox.jsonl"));
    const { uploads, texts } = await groupFlush(r, specGroup);
    expect(uploads, name).toEqual([]);
    expect(texts.length, name).toBe(1);
  }
});


const MT0 = Date.UTC(2026, 10, 9, 12, 0, 0);
const MIN = 60_000, HOUR = 3_600_000;
const OPCHAT = 555;
const monDir = (r: string) => join(r, "monitor");
const spoolLines = (r: string, lines: { text: string; at: number }[]) => {
  mkdirSync(monDir(r), { recursive: true });
  appendFileSync(join(monDir(r), "outbox.jsonl"), lines.map((l) => JSON.stringify({ text: l.text, kind: "cadence:vm-maintain-login-x", at: new Date(l.at).toISOString() }) + "\n").join(""));
};
const opOutbox = (r: string): { text: string }[] => {
  try { return readFileSync(join(r, "sessions", "__chat__", "outbox.jsonl"), "utf8").trim().split("\n").filter(Boolean).map((l) => JSON.parse(l)); } catch { return []; }
};
const monCursor = (r: string): number => { try { return Number(readFileSync(join(monDir(r), "outbox.jsonl.cursor"), "utf8")) || 0; } catch { return 0; } };
const monState = (r: string): string | null => { try { return readFileSync(join(monDir(r), "state"), "utf8").trim(); } catch { return null; } };
const waitFor = async (cond: () => boolean, ms = 1500): Promise<boolean> => { const end = Date.now() + ms; while (!cond() && Date.now() < end) await Bun.sleep(5); return cond(); };
const opSink = () => { const sent: string[] = []; return { sent, send: async (_c: number, t: string) => { sent.push(t); } }; };
const asFetch = (fn: (url: any, init?: any) => Promise<Response>) => fn as unknown as typeof fetch;
const jsonRes = (o: object, status = 200) => new Response(JSON.stringify(o), { status });

const MONITOR_MODES: [string, (() => (t: string) => Promise<boolean>) | null][] = [
  ["the monitoring chat set", () => async () => true],
  ["the monitoring chat unset", null],
  ["a send that throws", () => () => { throw new Error("boom"); }],
  ["a send that rejects", () => () => Promise.reject(new Error("no"))],
  ["a send that never resolves", () => () => new Promise<boolean>(() => {})],
];
for (const [mode, mk] of MONITOR_MODES) {
  test(`R2.1 a monitoring send that throws, rejects or never resolves leaves the operator outbox line sent and its cursor committed: ${mode}`, async () => {
    const r = root(); spoolLines(r, [{ text: "routine", at: Date.now() }]);
    const controls = ["merge-blocked: PR needs you", "token-in-output: rotate it", "hold-ask-operator: a hold on ci.yml", "unclassified message"];
    for (const c of controls) await replyViaOutbox(r, OPCHAT, c);
    const op = opSink();
    const inner = mk ? mk() : null;
    let attempts = 0;
    const monSend = inner ? (t: string) => { attempts++; return inner(t); } : null;
    const stop = startFlushTimers({ root: r, send: op.send, flushMs: 10, monitorMs: 10, monitor: () => ({ send: monSend, reason: "unset", operatorChat: OPCHAT }) });
    try {
      expect(await waitFor(() => (inner ? attempts >= 1 : monState(r) !== null))).toBe(true);
      expect(await waitFor(() => op.sent.length >= controls.length)).toBe(true);
      await Bun.sleep(80);
      expect(op.sent).toEqual(controls);
    } finally { stop(); }
    const again = opSink();
    await flushOutboxes(r, again.send);
    expect(again.sent).toEqual([]);
  });
}

test("R2.2 unset monitoring chat: the lines stay, the cursor stays, and after 60 min one monitor-chat-down goes to the operator outbox; 23 h later none, 24 h later one", async () => {
  const r = root(); spoolLines(r, [{ text: "routine", at: MT0 }]);
  const run = (now: number) => flushMonitor(r, null, now, { operatorChat: OPCHAT, reason: "unset" });
  await run(MT0 + 59 * MIN);
  expect(opOutbox(r).length).toBe(0);
  await run(MT0 + 60 * MIN);
  expect(opOutbox(r).length).toBe(1);
  const t = opOutbox(r)[0].text;
  expect(t).toContain("The monitoring group is getting no messages (unset); 1 are kept on the station.");
  expect(t).toContain("Blocks: routine monitoring only. Do: ");
  expect(monCursor(r)).toBe(0);
  expect(readFileSync(join(monDir(r), "outbox.jsonl"), "utf8").trim().split("\n").length).toBe(1);
  expect(existsSync(join(monDir(r), "chat-down"))).toBe(true);
  await run(MT0 + 60 * MIN + 23 * HOUR);
  expect(opOutbox(r).length).toBe(1);
  await run(MT0 + 60 * MIN + 24 * HOUR);
  expect(opOutbox(r).length).toBe(2);
  expect(monState(r)).toBe(`down ${MT0 / 1000} unset`);
});

test("R2.3 the monitoring token never reaches a file under the bridge root, the route log or the poller log, through ok, refused, send, abort, 429 and monitor-chat-down", async () => {
  const TOKEN = "999:TESTTOKEN";
  const urls: string[] = [];
  const logs: string[] = [];
  const saved = [console.error, console.log, console.warn];
  const cap = (...a: unknown[]) => { logs.push(a.map(String).join(" ")); };
  console.error = cap; console.log = cap; console.warn = cap;
  const r = root();
  const startup: string[] = [];
  const results: boolean[] = [];
  try {
    const f = asFetch(async (url) => {
      const u = String(url); urls.push(u);
      if (u.includes("/getChatMemberCount")) return jsonRes({ ok: true, result: 2 });
      if (u.includes("/getChat")) return jsonRes({ ok: true, result: { type: "supergroup", title: "Monitoring" } });
      if (u.includes("/sendMessage")) return jsonRes({ ok: true, result: { message_id: 1 } });
      return jsonRes({ ok: false }, 404);
    });
    const throwing = asFetch(async (url) => { urls.push(String(url)); throw new Error("fetch failed for " + String(url)); });
    const rate = asFetch(async (url) => { urls.push(String(url)); return jsonRes({ ok: false, parameters: { retry_after: 1 } }, 429); });
    const env = { TELEGRAM_BOT_TOKEN: "111:BRIDGE", TELEGRAM_MONITOR_BOT_TOKEN: TOKEN, TELEGRAM_MONITOR_CHAT_ID: "-100123" };
    startup.push((await checkMonitoring(env, { f })).line);
    startup.push((await checkMonitoring(env, { f: throwing })).line);
    const channel = asFetch(async (url) => { urls.push(String(url)); return jsonRes({ ok: true, result: { type: "channel", title: "C" } }); });
    startup.push((await checkMonitoring(env, { f: channel })).line);
    const noSleep = async () => {};
    results.push(await makeMonitorSend(TOKEN, -100123, { f, sleep: noSleep })("hello"));
    results.push(await makeMonitorSend(TOKEN, -100123, { f: throwing, sleep: noSleep })("x"));
    results.push(await makeMonitorSend(TOKEN, -100123, { f: rate, sleep: noSleep })("x"));
    spoolLines(r, [{ text: "routine", at: MT0 }]);
    await flushMonitor(r, null, MT0 + 2 * HOUR, { operatorChat: OPCHAT, reason: "unset" });
    await flushMonitor(r, makeMonitorSend(TOKEN, -100123, { f: throwing, sleep: noSleep }), MT0 + 2 * HOUR + 10 * MIN, { operatorChat: OPCHAT, reason: "unset" });
  } finally { [console.error, console.log, console.warn] = saved as any; }
  expect(urls.some((u) => u.includes(TOKEN))).toBe(true);
  expect(results).toEqual([true, false, false]);
  const files = (readdirSync(r, { recursive: true }) as string[]).map((p) => join(r, p)).filter((p) => statSync(p).isFile());
  expect(files.length).toBeGreaterThan(0);
  for (const p of files) expect(readFileSync(p, "utf8")).not.toContain(TOKEN);
  expect(logs.join("\n")).not.toContain(TOKEN);
  expect(startup.join("\n")).not.toContain(TOKEN);
  expect(startup[0]).toBe("monitoring: ok Monitoring members=2");
});

test("R2.4 send-then-commit: a crash between send and commit resends at most that one line; at most one send every 3 s", async () => {
  const r = root();
  spoolLines(r, [{ text: "a", at: MT0 }, { text: "b", at: MT0 }, { text: "c", at: MT0 }]);
  const sent: string[] = []; const seen: number[] = [];
  const send = async (t: string) => { seen.push(monCursor(r)); sent.push(t); return true; };
  const run = (now: number) => flushMonitor(r, send, now, { operatorChat: OPCHAT });
  await run(MT0 + 1000);
  const afterA = monCursor(r);
  expect(sent).toEqual(["a"]);
  expect(seen[0]).toBe(0);
  expect(afterA).toBeGreaterThan(0);
  await run(MT0 + 2000);
  expect(sent).toEqual(["a"]);
  await run(MT0 + 4000);
  expect(sent).toEqual(["a", "b"]);
  expect(seen[1]).toBe(afterA);
  const afterB = monCursor(r);
  await run(MT0 + 7000);
  expect(sent).toEqual(["a", "b", "c"]);
  writeFileSync(join(monDir(r), "outbox.jsonl.cursor"), String(afterB));
  await run(MT0 + 10_000);
  expect(sent).toEqual(["a", "b", "c", "c"]);
  await run(MT0 + 13_000);
  expect(sent).toEqual(["a", "b", "c", "c"]);
});

test("R2.5 an operator line queued while a monitoring send hangs is sent within 2 operator flush ticks", async () => {
  const r = root(); spoolLines(r, [{ text: "routine", at: Date.now() }]);
  let called = 0;
  const op = opSink();
  const FLUSH = 40;
  const stop = startFlushTimers({ root: r, send: op.send, flushMs: FLUSH, monitorMs: 10, monitor: () => ({ send: () => { called++; return new Promise<boolean>(() => {}); }, reason: "unset", operatorChat: OPCHAT }) });
  try {
    expect(await waitFor(() => called >= 1)).toBe(true);
    const t0 = Date.now();
    await replyViaOutbox(r, OPCHAT, "merge-blocked: PR needs you");
    expect(await waitFor(() => op.sent.length === 1)).toBe(true);
    expect(Date.now() - t0).toBeLessThan(2 * FLUSH + 300);
  } finally { stop(); }
});


test("R2.6 the monitoring keys come from the bridge env file only; a non-group or the bridge's own bot reads as unset; the down-after knob is clamped and fixture-only", async () => {
  const dir = mkdtempSync(join(tmpdir(), "bridgecfg-"));
  const cfg = join(dir, "bridge-config");
  const saved = { env: process.env.TELEGRAM_ENV, chat: process.env.TELEGRAM_MONITOR_CHAT_ID, tok: process.env.TELEGRAM_MONITOR_BOT_TOKEN };
  process.env.TELEGRAM_ENV = cfg;
  try {
    await writeFile(cfg, "TELEGRAM_BOT_TOKEN=1:bridge\nTELEGRAM_MONITOR_BOT_TOKEN=2:mon\nTELEGRAM_MONITOR_CHAT_ID=-100222\n");
    process.env.TELEGRAM_MONITOR_CHAT_ID = "-100333"; process.env.TELEGRAM_MONITOR_BOT_TOKEN = "3:shell";
    const both = await loadBridgeEnv();
    expect(both.TELEGRAM_MONITOR_CHAT_ID).toBe("-100222");
    expect(both.TELEGRAM_MONITOR_BOT_TOKEN).toBe("2:mon");
    await writeFile(cfg, "TELEGRAM_BOT_TOKEN=1:bridge\n");
    const none = await loadBridgeEnv();
    expect(none.TELEGRAM_MONITOR_CHAT_ID).toBeUndefined();
    expect(none.TELEGRAM_MONITOR_BOT_TOKEN).toBeUndefined();
  } finally {
    if (saved.env === undefined) delete process.env.TELEGRAM_ENV; else process.env.TELEGRAM_ENV = saved.env;
    if (saved.chat === undefined) delete process.env.TELEGRAM_MONITOR_CHAT_ID; else process.env.TELEGRAM_MONITOR_CHAT_ID = saved.chat;
    if (saved.tok === undefined) delete process.env.TELEGRAM_MONITOR_BOT_TOKEN; else process.env.TELEGRAM_MONITOR_BOT_TOKEN = saved.tok;
  }
  const kindFetch = (type: string) => asFetch(async (url) => String(url).includes("/getChatMemberCount") ? jsonRes({ ok: true, result: 2 }) : jsonRes({ ok: true, result: { type, title: "T" } }));
  const env = { TELEGRAM_BOT_TOKEN: "1:bridge", TELEGRAM_MONITOR_BOT_TOKEN: "2:mon", TELEGRAM_MONITOR_CHAT_ID: "-100222" };
  for (const type of ["channel", "private"]) {
    const m = await checkMonitoring(env, { f: kindFetch(type) });
    expect([m.send === null, m.reason, m.retry]).toEqual([true, "not a group", false]);
  }
  const offline = await checkMonitoring(env, { f: asFetch(async () => { throw new Error("offline"); }) });
  expect([offline.send === null, offline.retry]).toEqual([true, true]);
  expect((await checkMonitoring(env, { f: kindFetch("group") })).send).not.toBeNull();
  let called = 0;
  const same = await checkMonitoring({ ...env, TELEGRAM_MONITOR_BOT_TOKEN: "1:bridge" }, { f: asFetch(async () => { called++; return jsonRes({ ok: true }); }) });
  expect([same.send === null, same.reason, called]).toEqual([true, "same bot as the bridge", 0]);
  expect((await checkMonitoring({ TELEGRAM_BOT_TOKEN: "1:bridge" }, { f: kindFetch("group") })).reason).toBe("unset");
  expect(monitorDownAfterMs({ HIMMEL_TEST_FIXTURE: "1", TELEGRAM_MONITOR_DOWN_AFTER_MS: "99999999" })).toBe(3_600_000);
  expect(monitorDownAfterMs({ HIMMEL_TEST_FIXTURE: "1", TELEGRAM_MONITOR_DOWN_AFTER_MS: "60000" })).toBe(60_000);
  expect(monitorDownAfterMs({ TELEGRAM_MONITOR_DOWN_AFTER_MS: "60000" })).toBe(3_600_000);
  expect(monitorDownAfterMs({ HIMMEL_TEST_FIXTURE: "1", TELEGRAM_MONITOR_DOWN_AFTER_MS: "junk" })).toBe(3_600_000);
  const prev = [process.env.HIMMEL_TEST_FIXTURE, process.env.TELEGRAM_MONITOR_DOWN_AFTER_MS];
  process.env.HIMMEL_TEST_FIXTURE = "1"; process.env.TELEGRAM_MONITOR_DOWN_AFTER_MS = "60000";
  try {
    const r = root(); spoolLines(r, [{ text: "routine", at: MT0 }]);
    await flushMonitor(r, null, MT0 + 2 * MIN, { operatorChat: OPCHAT, reason: "unset" });
    expect(opOutbox(r).length).toBe(1);
  } finally {
    if (prev[0] === undefined) delete process.env.HIMMEL_TEST_FIXTURE; else process.env.HIMMEL_TEST_FIXTURE = prev[0];
    if (prev[1] === undefined) delete process.env.TELEGRAM_MONITOR_DOWN_AFTER_MS; else process.env.TELEGRAM_MONITOR_DOWN_AFTER_MS = prev[1];
  }
});

test("R2.7 a fetch that never resolves is aborted at 10 s; a 429 with retry_after 600 returns false within 54 s with no sleep over 1 s; a send hung for 61 minutes queues exactly one monitor-chat-down", async () => {
  const asked: number[] = []; const ctrls: AbortController[] = [];
  const mkSignal = (ms: number) => { asked.push(ms); const c = new AbortController(); ctrls.push(c); return c.signal; };
  const hang = asFetch((_u, init) => new Promise<Response>((_res, rej) => { init.signal.addEventListener("abort", () => rej(new Error("aborted")), { once: true }); }));
  const pending = makeMonitorSend("999:TESTTOKEN", -100123, { f: hang, sleep: async () => {}, mkSignal })("x");
  await Bun.sleep(5);
  expect(asked).toEqual([10_000]);
  ctrls[0].abort();
  expect(await pending).toBe(false);
  const probe = await checkMonitoring({ TELEGRAM_BOT_TOKEN: "1:b", TELEGRAM_MONITOR_BOT_TOKEN: "2:m", TELEGRAM_MONITOR_CHAT_ID: "-100" }, { f: asFetch(async () => { asked.push(-1); return jsonRes({ ok: true, result: { type: "group", title: "T" } }); }), mkSignal });
  expect(probe.send).not.toBeNull();
  expect(asked.slice(1)).toEqual([10_000, -1, 10_000, -1]);
  const sleeps: number[] = []; let calls = 0;
  const f429 = asFetch(async () => { calls++; return jsonRes({ ok: false, parameters: { retry_after: 600 } }, 429); });
  expect(await makeMonitorSend("999:TESTTOKEN", -100123, { f: f429, sleep: async (ms) => { sleeps.push(ms); }, mkSignal })("x")).toBe(false);
  expect(calls).toBe(5);
  expect(sleeps.length).toBe(4);
  expect(Math.max(...sleeps)).toBeLessThanOrEqual(1000);
  expect(5 * 10_000 + sleeps.reduce((a, b) => a + b, 0)).toBeLessThanOrEqual(54_000);
  const r = root(); spoolLines(r, [{ text: "routine", at: MT0 }]);
  const hung = () => new Promise<boolean>(() => {});
  void flushMonitor(r, hung, MT0 + 61 * MIN, { operatorChat: OPCHAT, reason: "unset" });
  await Bun.sleep(30);
  expect(opOutbox(r).length).toBe(1);
  void flushMonitor(r, hung, MT0 + 62 * MIN, { operatorChat: OPCHAT, reason: "unset" });
  await Bun.sleep(30);
  expect(opOutbox(r).length).toBe(1);
});

test("R2.8 after 30 hours unset the group comes back: older than 24 h goes out as one summary line, the newer lines one by one; the state reads down, then ok", async () => {
  const r = root();
  const NOW = MT0 + 30 * HOUR;
  spoolLines(r, [{ text: "old1", at: MT0 }, { text: "old2", at: MT0 + HOUR }, { text: "old3", at: MT0 + 5 * HOUR }, { text: "new1", at: NOW - 2 * HOUR }, { text: "new2", at: NOW - HOUR }]);
  await flushMonitor(r, null, NOW, { operatorChat: OPCHAT, reason: "unset" });
  expect(monState(r)).toBe(`down ${MT0 / 1000} unset`);
  const sent: string[] = [];
  const send = async (t: string) => { sent.push(t); return true; };
  await flushMonitor(r, send, NOW + 10_000, { operatorChat: OPCHAT });
  expect(sent).toEqual([`3 older monitoring lines were kept on the station: ${join(r, "monitor", "outbox.jsonl")}`]);
  expect(monState(r)).toBe("ok");
  for (const dt of [13_000, 16_000, 19_000]) await flushMonitor(r, send, NOW + dt, { operatorChat: OPCHAT });
  expect(sent.slice(1)).toEqual(["new1", "new2"]);
});

test("R2.9 the startup check asks again with a wait that doubles from 60 s to 1 h, logs only when its line changes, and stops on a final answer", async () => {
  const refused = { send: null, reason: "refused: cannot read the chat", line: "monitoring: refused cannot read the chat", retry: true };
  const ok = { send: async () => true, reason: "ok", line: "monitoring: ok T members=2", retry: false };
  const answers = [...Array(9).fill(refused), ok];
  const delays: number[] = []; const applied: string[] = [];
  let pending: (() => void) | null = null;
  const logs: string[] = [];
  const saved = console.error;
  console.error = (...a: unknown[]) => { logs.push(a.map(String).join(" ")); };
  try {
    startMonitoringCheck({ check: async () => answers.shift(), apply: (m) => { applied.push(m.reason); }, schedule: (fn, ms) => { delays.push(ms); pending = fn; } });
    while (await waitFor(() => pending !== null, 50)) { const fn = pending!; pending = null; fn(); }
  } finally { console.error = saved; }
  expect(delays).toEqual([60_000, 120_000, 240_000, 480_000, 960_000, 1_920_000, 3_600_000, 3_600_000, 3_600_000]);
  expect(applied.length).toBe(10);
  expect(applied[9]).toBe("ok");
  expect(logs).toEqual(["[poller] monitoring: refused cannot read the chat", "[poller] monitoring: ok T members=2"]);
});

test("R2.10 a spooled line whose time cannot be read counts as old, so the down notice is not held back", async () => {
  const r = root(); mkdirSync(monDir(r), { recursive: true });
  appendFileSync(join(monDir(r), "outbox.jsonl"), JSON.stringify({ text: "no time" }) + "\n" + JSON.stringify({ text: "bad time", at: "garbage" }) + "\n");
  await flushMonitor(r, null, MT0 + 2 * MIN, { operatorChat: OPCHAT, reason: "unset" });
  expect(opOutbox(r).length).toBe(1);
});

test("R2.11 the monitor-chat-down notice is still sent, and only once, when its marker cannot be written", async () => {
  const r = root(); spoolLines(r, [{ text: "routine", at: MT0 }]);
  mkdirSync(join(monDir(r), "chat-down"), { recursive: true });
  await flushMonitor(r, null, MT0 + 2 * HOUR, { operatorChat: OPCHAT, reason: "unset" });
  expect(opOutbox(r).length).toBe(1);
  await flushMonitor(r, null, MT0 + 2 * HOUR + 3000, { operatorChat: OPCHAT, reason: "unset" });
  expect(opOutbox(r).length).toBe(1);
});

test("R2.12 a monitor-chat-down notice whose operator outbox write fails is asked again on the next flush, not held back for 24 h", async () => {
  const r = root(); spoolLines(r, [{ text: "routine", at: MT0 }]);
  const outbox = join(r, "sessions", "__chat__", "outbox.jsonl");
  mkdirSync(outbox, { recursive: true });
  await flushMonitor(r, null, MT0 + 2 * HOUR, { operatorChat: OPCHAT, reason: "unset" });
  expect(existsSync(join(monDir(r), "chat-down"))).toBe(false);
  rmSync(outbox, { recursive: true });
  await flushMonitor(r, null, MT0 + 2 * HOUR + 3000, { operatorChat: OPCHAT, reason: "unset" });
  expect(opOutbox(r).length).toBe(1);
});

test("R2.13 the startup check's default retry timer is unref'd so it cannot hold the poller open", async () => {
  const orig = globalThis.setTimeout;
  const made: { t: any; ms: number }[] = [];
  globalThis.setTimeout = ((fn: any, ms: number, ...a: any[]) => { const t = orig(fn, ms, ...a); made.push({ t, ms }); return t; }) as any;
  try {
    startMonitoringCheck({ check: async () => ({ send: null, reason: "r", line: "monitoring: refused cannot read the chat", retry: true }), apply: () => {} });
    expect(await waitFor(() => made.some((m) => m.ms === 60_000))).toBe(true);
    expect(made.find((m) => m.ms === 60_000)!.t.hasRef()).toBe(false);
  } finally { globalThis.setTimeout = orig; for (const m of made) clearTimeout(m.t); }
});

test("T1f: with no flag runCli writes nothing; with no /proc writeHostNs writes nothing; start-up calls writeHostNs", async () => {
  const P = await import("./poller");
  const ref = join(root(), "home", ".claude", "handover", "bridge", "host-ns");
  expect(await P.runCli([], ref)).toBe(false);
  expect(await P.writeHostNs(ref, join(root(), "no-proc"))).toBe(false);
  expect(existsSync(ref)).toBe(false);
  const main = readFileSync(join(import.meta.dir, "poller.ts"), "utf8").split("export async function main(): Promise<void> {")[1] ?? "";
  expect(main.slice(0, 400)).toContain("await writeHostNs()");
});

test.skipIf(!existsSync("/proc/self/ns/pid"))("T1f: --write-host-ns and the start-up write put /proc/self/ns at the fixed path, never under BRIDGE_ROOT", async () => {
  const P = await import("./poller");
  const ref = join(root(), "home", ".claude", "handover", "bridge", "host-ns");
  const bridge = root();
  const prior = process.env.BRIDGE_ROOT;
  process.env.BRIDGE_ROOT = bridge;
  try {
    expect(await P.runCli(["--write-host-ns"], ref)).toBe(true);
    const want = `${readlinkSync("/proc/self/ns/pid")} ${readlinkSync("/proc/self/ns/user")}\n`;
    expect(readFileSync(ref, "utf8")).toBe(want);
    expect(want).toMatch(/^pid:\[\d+\] user:\[\d+\]\n$/);
    rmSync(ref);
    await P.writeHostNs(ref);
    expect(readFileSync(ref, "utf8")).toBe(want);
    expect(existsSync(join(bridge, "host-ns"))).toBe(false);
  } finally { if (prior === undefined) delete process.env.BRIDGE_ROOT; else process.env.BRIDGE_ROOT = prior; }
});

test.skipIf(spawnSync("getent", ["passwd", "0"]).status !== 0)("T1f: bun resolves hostNsFile() from the passwd home, whatever HOME and BRIDGE_ROOT say", () => {
  const passwdHome = spawnSync("getent", ["passwd", String(process.getuid!())], { encoding: "utf8" }).stdout.split(":")[5];
  const mod = join(import.meta.dir, "..", "jira", "src", "release", "fence-ancestry.ts");
  const r = spawnSync(process.execPath, ["-e", `const m = await import(${JSON.stringify(mod)}); console.log(m.hostNsFile());`], {
    cwd: root(), encoding: "utf8", env: { ...process.env, HOME: root(), BRIDGE_ROOT: root() },
  });
  expect(r.stdout.trim()).toBe(join(passwdHome, ".claude", "handover", "bridge", "host-ns"));
});

const OP = 12345;
const opAccess = { allowFrom: [String(OP)] };
const descriptorSpy = () => {
  const seen: { extraEnv?: Record<string, string>; spawn?: any; calls: number } = { calls: 0 };
  const runImpl = async (_p: string, _c: string, _m?: any, _l?: any, _o?: any, _s?: any, _ob?: any, extraEnv?: any, _mcp?: any, spawn?: any) => {
    seen.calls++; seen.extraEnv = extraEnv; seen.spawn = spawn;
    return { code: 0, capped: false, pid: 1 };
  };
  return { seen, runImpl };
};
const seedLines = async (r: string, session: string, chatId: number | null, lines: object[]) => {
  await ensureSession(r, session);
  if (chatId !== null) await writeMeta(r, session, freshMeta(chatId));
  for (const l of lines) await appendLine(join(sessionDir(r, session), "inbox.jsonl"), JSON.stringify(l));
};
const runT17 = (r: string, runImpl: any, access: any, cwdFor?: any) =>
  makeRunFn(r, "/repo", runImpl, 5000, undefined, 3, () => null, undefined, cwdFor ?? (() => null), undefined, access);

test("T17: the operator's DM with only operator lines is stamped with its chat and granted the release write", async () => {
  const r = root(); await seedLines(r, "__chat__", OP, [{ text: "file it", operator: true, update_id: 1000001 }, { text: "into v1.1.3", operator: true }]);
  const { seen, runImpl } = descriptorSpy();
  await runT17(r, runImpl, opAccess)("__chat__");
  expect(seen.extraEnv).toEqual({ HIMMEL_BRIDGE_CHAT: String(OP) });
  expect(seen.spawn).toEqual({ session: "__chat__", chat: OP, routed: false, releaseWrite: true, legacy: false });
});

test("T17: a group chat is stamped with its own chat id and never granted, even on operator lines", async () => {
  const r = root(); await seedLines(r, "group_-50", -50, [{ text: "file it", operator: true }]);
  const { seen, runImpl } = descriptorSpy();
  await runT17(r, runImpl, opAccess)("group_-50");
  expect(seen.extraEnv).toEqual({ HIMMEL_BRIDGE_CHAT: "-50" });
  expect(seen.spawn).toEqual({ session: "group_-50", chat: -50, routed: false, releaseWrite: false, legacy: false });
});

test("T17: a ticket session with one unmarked line gets no release write", async () => {
  const r = root(); await seedLines(r, k(7), OP, [{ text: `${k(7)} file it`, operator: true }, { text: `${k(7)} me too` }]);
  const { seen, runImpl } = descriptorSpy();
  await runT17(r, runImpl, opAccess)(k(7));
  expect(seen.calls).toBe(1);
  expect(seen.spawn).toEqual({ session: k(7), chat: OP, routed: false, releaseWrite: false, legacy: false });
});

test("T17: neither a forwarded flag, a sender name, a string operator flag nor a line's own chat id sets the stamp or the grant", async () => {
  const r = root(); await seedLines(r, "__chat__", OP, [
    { text: "a", operator: true },
    { text: "b", operator: "true", forwarded: true, from: "operator", chat_id: 999, HIMMEL_BRIDGE_CHAT: "999" },
  ]);
  const { seen, runImpl } = descriptorSpy();
  await runT17(r, runImpl, opAccess)("__chat__");
  expect(seen.extraEnv).toEqual({ HIMMEL_BRIDGE_CHAT: String(OP) });
  expect(seen.spawn.releaseWrite).toBe(false);
});

test("T17: with no access, or no usable operator chat, the DM is stamped but not granted", async () => {
  for (const access of [undefined, null, { allowFrom: [] }, { allowFrom: "12345" }]) {
    const r = root(); await seedLines(r, "__chat__", OP, [{ text: "a", operator: true }]);
    const { seen, runImpl } = descriptorSpy();
    await runT17(r, runImpl, access)("__chat__");
    expect(seen.extraEnv).toEqual({ HIMMEL_BRIDGE_CHAT: String(OP) });
    expect(seen.spawn.releaseWrite).toBe(false);
  }
});

test("T17: a session with no parked chat gets an empty stamp, a null chat and no grant", async () => {
  const r = root(); await seedLines(r, "__chat__", null, [{ text: "a", operator: true }]);
  const { seen, runImpl } = descriptorSpy();
  await runT17(r, runImpl, opAccess)("__chat__");
  expect(seen.extraEnv).toEqual({ HIMMEL_BRIDGE_CHAT: "" });
  expect(seen.spawn).toEqual({ session: "__chat__", chat: null, routed: false, releaseWrite: false, legacy: false });
});

test("T17: a session with no parked chat is not granted when the access has no operator chat either (null is not equal to null)", async () => {
  const r = root(); await seedLines(r, "__chat__", null, [{ text: "a", operator: true }]);
  const { seen, runImpl } = descriptorSpy();
  await runT17(r, runImpl, { allowFrom: [] })("__chat__");
  expect(seen.extraEnv).toEqual({ HIMMEL_BRIDGE_CHAT: "" });
  expect(seen.spawn).toEqual({ session: "__chat__", chat: null, routed: false, releaseWrite: false, legacy: false });
});

test("T17: a cwd-routed spawn keeps its markers, adds the stamp last and is marked routed", async () => {
  const r = root(); await seedLines(r, "group_-5245475441", -5245475441, [{ text: "a", operator: true }]);
  const { seen, runImpl } = descriptorSpy();
  await runT17(r, runImpl, opAccess, () => flooredRepo)("group_-5245475441");
  expect(seen.extraEnv).toEqual({ HERMES_BOUNDED_RUN: "1", GGS_ROLE: "readonly", HIMMEL_BRIDGE_CHAT: "-5245475441" });
  expect(seen.spawn).toEqual({ session: "group_-5245475441", chat: -5245475441, routed: true, releaseWrite: false, legacy: false });
});

test("T17: start-up writes poller-epoch from bridge-envelope-epoch.txt on a scratch root; a missing or non-integer file writes nothing and removes a stale stamp", async () => {
  const P = await import("./poller");
  const src = join(root(), "bridge-envelope-epoch.txt");
  const ok = root();
  writeFileSync(src, "0\n");
  expect(await P.writePollerEpoch(ok, src)).toBe(true);
  expect(readFileSync(join(ok, "poller-epoch"), "utf8")).toBe("0\n");
  for (const body of [null, "", "x\n", "1.5\n", "-1\n", "1 2\n"]) {
    const r = root();
    writeFileSync(join(r, "poller-epoch"), "1\n");
    if (body === null) rmSync(src, { force: true }); else writeFileSync(src, body);
    expect(await P.writePollerEpoch(r, src)).toBe(false);
    expect(existsSync(join(r, "poller-epoch"))).toBe(false);
  }
  const big = root();
  writeFileSync(src, "99999999999999999999\n");
  expect(await P.writePollerEpoch(big, src)).toBe(true);
  expect(readFileSync(join(big, "poller-epoch"), "utf8")).toBe("99999999999999999999\n");
  writeFileSync(src, "x\n");
  const stuck = root();
  mkdirSync(join(stuck, "poller-epoch"));
  await expect(P.writePollerEpoch(stuck, src)).rejects.toThrow();
  const repo = root();
  expect(await P.writePollerEpoch(repo)).toBe(true);
  expect(readFileSync(join(repo, "poller-epoch"), "utf8")).toBe(`${readFileSync(join(import.meta.dir, "bridge-envelope-epoch.txt"), "utf8").trim()}\n`);
  const main = readFileSync(join(import.meta.dir, "poller.ts"), "utf8").split("export async function main(): Promise<void> {")[1] ?? "";
  expect(main.slice(0, 600)).toContain("await writePollerEpoch(root)");
});

test("a reply to a peer notification the operator bot sent earlier is refused with one line and reaches no session", async () => {
  const { makeLegacyPeerReply, PEER_MOVED_LINE } = await import("./poller");
  const r = root(); const ran: string[] = []; const said: string[] = [];
  const auto = { authorize: () => true, enabledOps: new Set(), fire: () => {}, peerReply: makeLegacyPeerReply({ root: r, operatorChat: () => 7, reply: async (_c, t) => { said.push(t); } }) } as any;
  await handleInbound(r, { from: 7, chat_id: 7, text: "my answer", reply_to_bot: true, reply_to_text: "peer example · T12 · new question" }, async (s) => { ran.push(s); }, auto, undefined, () => true);
  expect(ran).toEqual([]);
  expect(said).toEqual([PEER_MOVED_LINE]);
  await handleInbound(r, { from: 7, chat_id: 7, text: "my answer", reply_to_bot: true, reply_to_text: "a chief line" }, async (s) => { ran.push(s); }, auto, undefined, () => true);
  expect(ran).toEqual(["__chat__"]);
  expect(said).toHaveLength(1);
});

test("a reply to a peer notification gets no line from a non-operator sender, or from anyone under lockdown", async () => {
  const { makeLegacyPeerReply } = await import("./poller");
  const r = root(); const said: string[] = [];
  const peerReply = makeLegacyPeerReply({ root: r, operatorChat: () => 7, reply: async (_c, t) => { said.push(t); } });
  const peerLine = { text: "my answer", reply_to_bot: true, reply_to_text: "peer example · T12 · new question" };
  expect(await peerReply({ from: 8, chat_id: -100, ...peerLine } as any)).toBe(false);
  expect(await peerReply({ from: 7, chat_id: -100, ...peerLine } as any)).toBe(false);
  expect(await peerReply({ from: 8, chat_id: 7, ...peerLine } as any)).toBe(false);
  expect(await makeLegacyPeerReply({ root: r, operatorChat: () => null, reply: async (_c, t) => { said.push(t); } })({ from: 7, chat_id: 7, ...peerLine } as any)).toBe(false);
  writeFileSync(join(r, "lockdown"), "locked\n");
  expect(await peerReply({ from: 7, chat_id: 7, ...peerLine } as any)).toBe(false);
  expect(said).toEqual([]);
});

const sentTexts = () => {
  const bodies: string[] = [];
  const f = asFetch(async (_url, init) => { bodies.push(JSON.parse(String(init?.body)).text); return jsonRes({ ok: true, result: { message_id: bodies.length } }); });
  return { bodies, f };
};

test("HIMMEL-10763 a 7000-character direct reply goes out as ordered parts, none over the limit, none cut inside a word, code span or link", async () => {
  const link = `https://example.com/${"a".repeat(60)}`;
  const span = "`npm run build --flag`";
  const text = `${"lorem ".repeat(495)}${link} ${"ipsum ".repeat(60)}${span} ${"dolor ".repeat(600)}`.slice(0, 7000).trimEnd();
  expect(text.length).toBeGreaterThan(6900);
  const { bodies, f } = sentTexts();
  expect(await makeMonitorSend("999:TESTTOKEN", -100123, { f, sleep: async () => {} })(text)).toBe(true);
  expect(bodies.length).toBeGreaterThan(1);
  for (const b of bodies) expect(b.length).toBeLessThanOrEqual(4096);
  const stripped = bodies.map((b, i) => { const m = /^\((\d+)\/(\d+)\) /.exec(b)!; expect([Number(m[1]), Number(m[2])]).toEqual([i + 1, bodies.length]); return b.slice(m[0].length); });
  expect(stripped.join("")).toBe(text);
  const words = new Set(text.split(/\s+/));
  for (const p of stripped) {
    for (const w of p.split(/\s+/).filter(Boolean)) if (!words.has(w)) expect(`cut word: ${w}`).toBe("");
    expect(bodies.filter((b) => b.includes(link))).toHaveLength(1);
    expect((p.match(/`/g) ?? []).length % 2).toBe(0);
  }
});

test("HIMMEL-10763 a short direct reply still goes out as one unmarked message", async () => {
  const { bodies, f } = sentTexts();
  expect(await makeMonitorSend("999:TESTTOKEN", -100123, { f, sleep: async () => {} })("hello")).toBe(true);
  expect(bodies).toEqual(["hello"]);
});

import { makeHeartbeatAlert, makeRepeatedFailureAlert } from "./poller";
import { appendOutboxLine } from "./bus";
import { kindChat } from "./chief-route";

const KG_ALERTS = -1001111;
const kgRows = (r: string, session: string): { text: string; console?: string; fallback_chat?: number; fallback_group?: string }[] => {
  const f = join(r, "sessions", session, "outbox.jsonl");
  return existsSync(f) ? readFileSync(f, "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l)) : [];
};

test("kind groups K11: a fallback row Telegram does not take is queued once to the DM with a prefix and its console", async () => {
  const r = root();
  await appendOutboxLine(r, KG_ALERTS, { text: "alert one", fallback_chat: 7, fallback_group: "alerts", fallback_console: "chief-x" });
  const sent: [number, string][] = [];
  await flushOutboxes(r, async (c: number, t: string) => { sent.push([c, t]); return undefined; }, undefined, async () => {});
  expect(kgRows(r, "__chat__")).toEqual([{ text: "(the alerts group did not take this) alert one", format: true, console: "chief-x" }]);
  await flushOutboxes(r, async () => undefined, undefined, async () => {});
  expect(kgRows(r, "__chat__")).toHaveLength(1);
});

test("kind groups K11: the fallback prefix names the group the row was routed to, and an odd name reads as routed", async () => {
  for (const [group, prefix] of [["errors", "errors"], ["needs-you", "needs-you"], ["sign-in", "sign-in"], ["Bad Name!", "routed"], [7, "routed"]] as const) {
    const r = root();
    await appendOutboxLine(r, KG_ALERTS, { text: "line", fallback_chat: 7, fallback_group: group });
    await flushOutboxes(r, async () => undefined, undefined, async () => {});
    expect(kgRows(r, "__chat__").map((x) => x.text), String(group)).toEqual([`(the ${prefix} group did not take this) line`]);
  }
});

test("kind groups K11: a delivered fallback row and an ordinary failing row add nothing", async () => {
  const r = root();
  await appendOutboxLine(r, KG_ALERTS, { text: "delivered", fallback_chat: 7, fallback_group: "alerts" });
  await flushOutboxes(r, async () => 11);
  await appendOutboxLine(r, KG_ALERTS, { text: "plain" });
  await flushOutboxes(r, async () => undefined, undefined, async () => {});
  expect(kgRows(r, "__chat__")).toEqual([]);
});

const retryRow = async (r: string, extra: Record<string, unknown> = {}) =>
  appendOutboxLine(r, KG_ALERTS, { text: "go C47JMT", kind: "bypass-ask", fallback_chat: 7, fallback_group: "go-grants", ...extra });

test("re-routed group line: one failed group send then a success delivers to the group only, with no DM copy", async () => {
  const r = root();
  await retryRow(r);
  const calls: number[] = [];
  const pauses: number[] = [];
  await flushOutboxes(r, async (c: number) => { calls.push(c); return calls.length === 1 ? undefined : 9901; }, undefined, async (ms: number) => { pauses.push(ms); });
  expect(calls).toEqual([KG_ALERTS, KG_ALERTS]);
  expect(pauses).toEqual([1000]);
  expect(kgRows(r, "__chat__")).toEqual([]);
});

test("re-routed group line: a group send that throws once is retried the same way", async () => {
  const r = root();
  await retryRow(r);
  let n = 0;
  await flushOutboxes(r, async () => { if (++n === 1) throw new Error("ECONNRESET"); return 9902; }, undefined, async () => {});
  expect(n).toBe(2);
  expect(kgRows(r, "__chat__")).toEqual([]);
});

test("negative control: a group send that always fails is tried three times, then ONE DM copy with the same prefix", async () => {
  const r = root();
  await retryRow(r);
  let n = 0;
  const pauses: number[] = [];
  const send = async () => { n++; return undefined; };
  await flushOutboxes(r, send, undefined, async (ms: number) => { pauses.push(ms); });
  expect(n).toBe(3);
  expect(pauses).toEqual([1000, 2000]);
  expect(kgRows(r, "__chat__")).toEqual([{ text: "(the go-grants group did not take this) go C47JMT", format: true }]);
  const second: number[] = [];
  await flushOutboxes(r, async (c: number) => { second.push(c); return undefined; }, undefined, async () => {});
  expect(second).not.toContain(KG_ALERTS);
  expect(kgRows(r, "__chat__")).toHaveLength(1);
});

test("re-routed group line: when the fallback fires the poller log and route.log name the cause", async () => {
  const r = root();
  await retryRow(r);
  const logs: string[] = [];
  const origError = console.error;
  console.error = (...args: unknown[]) => { logs.push(args.join(" ")); };
  try { await flushOutboxes(r, async () => { throw new Error("ETIMEDOUT reaching api.telegram.org"); }, undefined, async () => {}); }
  finally { console.error = origError; }
  expect(logs.some((l) => /group:go-grants/.test(l) && /3 tries/.test(l) && /ETIMEDOUT reaching api\.telegram\.org/.test(l))).toBe(true);
  const line = readFileSync(join(r, "route.log"), "utf8").trim().split("\n").pop()!;
  expect(line).toMatch(/^\S+ bypass-ask undelivered group:go-grants 3 .*ETIMEDOUT reaching api\.telegram\.org/);
  expect(kgRows(r, "__chat__")).toHaveLength(1);
});

test("re-routed group line: a thrown error is kept as the cause when a later try returns no id", async () => {
  const r = root();
  await retryRow(r);
  let n = 0;
  await flushOutboxes(r, async () => { if (++n === 1) throw new Error("ECONNRESET"); return undefined; }, undefined, async () => {});
  expect(readFileSync(join(r, "route.log"), "utf8")).toMatch(/ECONNRESET/);
});

test("re-routed group line: a no-id send names that as the cause, and a row with no fallback is still sent once", async () => {
  const r = root();
  await retryRow(r);
  await flushOutboxes(r, async () => undefined, undefined, async () => {});
  expect(readFileSync(join(r, "route.log"), "utf8")).toMatch(/no message id/);
  const r2 = root();
  await appendOutboxLine(r2, KG_ALERTS, { text: "plain" });
  let n = 0;
  await flushOutboxes(r2, async () => { n++; return undefined; }, undefined, async () => { throw new Error("must not pause"); });
  expect(n).toBe(1);
});

test("kind groups K12: the heartbeat, dispatch-failure and monitor-down notices go to the alerts group when set, else the DM", async () => {
  for (const set of [true, false]) {
    const dir = mkdtempSync(join(tmpdir(), "kg-poller-"));
    if (set) writeFileSync(join(dir, "himmel.conf"), `TELEGRAM_ALERTS_CHAT_ID=${KG_ALERTS}\n`);
    const access = join(dir, "access.json"); writeFileSync(access, JSON.stringify({ allowFrom: ["7"] }));
    const vars: Record<string, string> = { HIMMEL_CONFIG_DIR: dir, TELEGRAM_ACCESS_PATH: access, HIMMEL_TEST_FIXTURE: "1", TELEGRAM_MONITOR_DOWN_AFTER_MS: "1" };
    const saved = Object.entries(vars).map(([k]) => [k, process.env[k]] as const);
    Object.assign(process.env, vars);
    try {
      const r = root();
      await makeHeartbeatAlert(r, () => 7, kindChat)("chief-x", 999);
      await makeRepeatedFailureAlert(r, () => 7, kindChat)("group_1", "boom", 5);
      const spooled = () => readFileSync(join(r, "monitor", "outbox.jsonl"), "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l).kind);
      expect(spooled(), String(set)).toEqual(["chief-heartbeat-stale", "bridge-dispatch-failed"]);
      mkdirSync(join(r, "monitor"), { recursive: true });
      writeFileSync(join(r, "monitor", "outbox.jsonl"), JSON.stringify({ text: "m", at: "2020-01-01T00:00:00Z" }) + "\n");
      await flushMonitor(r, null, Date.parse("2026-01-01T00:00:00Z"), { operatorChat: 7, reason: "unset" });
      expect(spooled(), "the monitor-down notice is never copied to the chat that is down").toEqual([undefined]);
      const rows = kgRows(r, set ? `group_${KG_ALERTS}` : "__chat__");
      expect(rows, String(set)).toHaveLength(3);
      expect(rows.map((x) => x.fallback_chat)).toEqual(set ? [7, 7, 7] : [undefined, undefined, undefined]);
      expect(kgRows(r, set ? "__chat__" : `group_${KG_ALERTS}`)).toEqual([]);
    } finally { for (const [k, v] of saved) { if (v === undefined) Reflect.deleteProperty(process.env, k); else process.env[k] = v; } }
  }
});

import { makeNoModelRoute, type AutoGate } from "./poller";
import { makeAfkSudoGate } from "./afk-sudo-route";
import type { ClipRun } from "./reply-chat";

function clipRoute(locked = false) {
  const clips: string[] = []; const helper: string[] = []; const said: string[] = []; let gateCalls = 0;
  const root = mkdtempSync(join(tmpdir(), "clip-afk-"));
  if (locked) writeFileSync(join(root, "lockdown"), "locked\n");
  const clip: ClipRun = async (_a, text) => { clips.push(text); return { code: 0, out: "", title: "t" }; };
  const access = { allowFrom: ["1"] } as any;
  const realGate = makeAfkSudoGate({ access: () => access, installed: () => true, runHelper: async (a) => { helper.push(a.join(" ")); return { code: 0, stdout: "" }; }, reply: async () => {}, log: () => {}, sudoChat: () => null });
  const afkSudo = (m: any) => { gateCalls++; return realGate(m); };
  const auto: AutoGate = { enabledOps: new Set(), authorize: () => true, fire: () => {}, afkSudo };
  const gate = { authorize: () => true, reply: async (_c: number, text: string) => { said.push(text); } };
  const route = makeNoModelRoute({
    root, auto, consoleRoute: gate as any,
    replyDeps: { root, access: () => access, routes: () => [], gate: gate as any, locked: () => locked, log: () => {} } as any,
    profileOf: () => ({ name: "clips", handler: "clip" }) as any, vaultOf: () => null, clip,
  });
  const msg = (text: string) => ({ from: 1, chat_id: -100, text, ts: 1, caption: false, forwarded: false, message_id: 7 }) as any;
  return { route, msg, clips, helper, said, calls: () => gateCalls, done: () => rmSync(root, { recursive: true, force: true }) };
}

test("an approve line sent in the clippings chat is consumed by the real gate, never saved, and answered with a notice", async () => {
  const c = clipRoute();
  try {
    expect(await c.route(c.msg("approve abcdefgh K7QF 123456"))).toBe(true);
    expect(c.clips).toEqual([]);
    expect(c.helper).toEqual([]);
    expect(c.calls()).toBe(1);
    expect(c.said.some((s) => s.includes("private chat"))).toBe(true);
  } finally { c.done(); }
});

test("a bare code sent in the clippings chat is never saved", async () => {
  const c = clipRoute();
  try {
    expect(await c.route(c.msg("123456"))).toBe(true);
    expect(c.clips).toEqual([]);
    expect(c.helper).toEqual([]);
  } finally { c.done(); }
});

test("a code inside other text in the clippings chat is saved masked, never raw", async () => {
  const c = clipRoute();
  try {
    expect(await c.route(c.msg("nonce K7QF code 123456, thanks"))).toBe(true);
    expect(c.clips).toHaveLength(1);
    expect(c.clips[0]).toBe("nonce K7QF [number held], thanks");
  } finally { c.done(); }
});

test("ordinary text in the clippings chat is still saved unchanged", async () => {
  const c = clipRoute();
  try {
    expect(await c.route(c.msg("https://example.com/post"))).toBe(true);
    expect(c.clips).toEqual(["https://example.com/post"]);
  } finally { c.done(); }
});

test("under lockdown the clippings chat saves nothing and the gate is not consulted", async () => {
  const c = clipRoute(true);
  try {
    expect(await c.route(c.msg("approve abcdefgh K7QF 123456"))).toBe(true);
    expect(await c.route(c.msg("https://example.com/post"))).toBe(true);
    expect(c.clips).toEqual([]);
    expect(c.helper).toEqual([]);
    expect(c.calls()).toBe(0);
  } finally { c.done(); }
});
