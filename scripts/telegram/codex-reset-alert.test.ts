import { afterAll, describe, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawn, spawnSync } from "node:child_process";
import { alertText, runCodexResetAlert, thresholdPct, type BankValue } from "./codex-reset-alert";

const dir = mkdtempSync(join(tmpdir(), "codex-reset-alert-"));
afterAll(() => rmSync(dir, { recursive: true, force: true }));

const WINDOW_A = "2026-12-12T09:00:00.000Z";
const WINDOW_B = "2026-12-19T09:00:00.000Z";
const measured = (used: number, resets: string): BankValue => ({ state: "measured", used_percent: used, resets_at: resets });
const unknown: BankValue = { state: "unknown", used_percent: null, resets_at: null };

let n = 0;
function harness(env: Record<string, string | undefined> = {}) {
  const state = join(dir, `state-${++n}.json`);
  const sent: string[] = [];
  const run = (bank: BankValue | (() => BankValue), send: (text: string) => boolean = (t) => (sent.push(t), true)) =>
    runCodexResetAlert({ env: { CODEX_RESET_ALERT_STATE: state, ...env }, readBank: typeof bank === "function" ? bank : () => bank, send });
  return { state, sent, run };
}

describe("threshold", () => {
  test("defaults to 100", () => expect(thresholdPct({})).toBe(100));
  test("reads CODEX_EXHAUSTED_ALERT_PCT", () => expect(thresholdPct({ CODEX_EXHAUSTED_ALERT_PCT: "95" })).toBe(95));
  for (const bad of ["", "abc", "0", "-5", "NaN", "Infinity", "101"]) {
    test(`falls back to 100 for ${JSON.stringify(bad)}`, () => expect(thresholdPct({ CODEX_EXHAUSTED_ALERT_PCT: bad })).toBe(100));
  }
});

describe("alert text", () => {
  test("names the percent, the reset time and the manual reset", () => {
    expect(alertText(100, WINDOW_A)).toBe(
      `Codex weekly bank reached 100% (resets ${WINDOW_A}) — ready for manual reset. Blocks: nothing. Do: trigger the Codex weekly reset`,
    );
  });
});

describe("once per reset window", () => {
  test("below the threshold sends nothing", () => {
    const h = harness();
    expect(h.run(measured(97, WINDOW_A))).toBe("below");
    expect(h.sent).toEqual([]);
    expect(existsSync(h.state)).toBe(false);
  });

  test("at the threshold sends one message and records the window", () => {
    const h = harness();
    expect(h.run(measured(100, WINDOW_A))).toBe("sent");
    expect(h.sent).toEqual([alertText(100, WINDOW_A)]);
    expect(JSON.parse(readFileSync(h.state, "utf8"))).toEqual({ resets_at: WINDOW_A });
  });

  test("above the threshold alerts", () => {
    const h = harness();
    expect(h.run(measured(100.4, WINDOW_A))).toBe("sent");
    expect(h.sent).toEqual([alertText(100.4, WINDOW_A)]);
  });

  test("a re-run in the same window is suppressed", () => {
    const h = harness();
    h.run(measured(100, WINDOW_A));
    expect(h.run(measured(100, WINDOW_A))).toBe("suppressed");
    expect(h.sent).toHaveLength(1);
  });

  test("a new reset window re-arms and alerts once", () => {
    const h = harness();
    h.run(measured(100, WINDOW_A));
    expect(h.run(measured(100, WINDOW_B))).toBe("sent");
    expect(h.run(measured(100, WINDOW_B))).toBe("suppressed");
    expect(h.sent).toEqual([alertText(100, WINDOW_A), alertText(100, WINDOW_B)]);
  });

  for (const [name, first, second] of [
    ["1s earlier", "2026-12-25T04:37:14.000Z", "2026-12-25T04:37:13.000Z"],
    ["1s later", "2026-12-25T04:37:13.000Z", "2026-12-25T04:37:14.000Z"],
    ["1s across a minute boundary", "2026-12-25T04:37:59.500Z", "2026-12-25T04:38:00.500Z"],
  ]) {
    test(`a reset time that jitters ${name} stays in the same window`, () => {
      const h = harness();
      h.run(measured(100, first));
      expect(h.run(measured(100, second))).toBe("suppressed");
      expect(h.sent).toEqual([alertText(100, first)]);
    });
  }

  test("a reset time just past the tolerance is a new window", () => {
    const h = harness();
    h.run(measured(100, "2026-12-25T04:37:14.000Z"));
    expect(h.run(measured(100, "2026-12-25T04:38:15.000Z"))).toBe("sent");
    expect(h.sent).toHaveLength(2);
  });

  test("a custom threshold applies", () => {
    const h = harness({ CODEX_EXHAUSTED_ALERT_PCT: "95" });
    expect(h.run(measured(96, WINDOW_A))).toBe("sent");
  });

  test("a failed send records nothing, so the next run retries", () => {
    const h = harness();
    expect(h.run(measured(100, WINDOW_A), () => false)).toBe("send-failed");
    expect(existsSync(h.state)).toBe(false);
    expect(h.run(measured(100, WINDOW_A))).toBe("sent");
  });

  test("a throwing sender is a failed send", () => {
    const h = harness();
    expect(h.run(measured(100, WINDOW_A), () => { throw new Error("boom"); })).toBe("send-failed");
    expect(existsSync(h.state)).toBe(false);
  });
});

describe("unreadable readings never alert and never throw", () => {
  const cases: [string, () => BankValue][] = [
    ["unknown state", () => unknown],
    ["measured without a percent", () => ({ state: "measured", used_percent: null, resets_at: WINDOW_A })],
    ["measured without a reset time", () => ({ state: "measured", used_percent: 100, resets_at: null })],
    ["a non-finite percent", () => measured(Number.NaN, WINDOW_A)],
    ["a reader that throws", () => { throw new Error("cache exploded"); }],
  ];
  for (const [name, bank] of cases) {
    test(name, () => {
      const h = harness();
      expect(h.run(bank)).toBe("unreadable");
      expect(h.sent).toEqual([]);
      expect(existsSync(h.state)).toBe(false);
    });
  }

  test("a corrupt state file reads as no prior alert", () => {
    const h = harness();
    writeFileSync(h.state, "{not json");
    expect(h.run(measured(100, WINDOW_A))).toBe("sent");
    expect(JSON.parse(readFileSync(h.state, "utf8"))).toEqual({ resets_at: WINDOW_A });
  });

  test("a state path that is an existing directory never sends and does not throw", () => {
    const sent: string[] = [];
    const run = () =>
      runCodexResetAlert({
        env: { CODEX_RESET_ALERT_STATE: dir },
        readBank: () => measured(100, WINDOW_A),
        send: (t) => (sent.push(t), true),
      });
    expect(run()).toBe("state-unwritable");
    expect(run()).toBe("state-unwritable");
    expect(sent).toHaveLength(0);
  });

  test("an unwritable state path never sends, on every run, and does not throw", () => {
    const sent: string[] = [];
    const run = () =>
      runCodexResetAlert({
        env: { CODEX_RESET_ALERT_STATE: join(dir, "missing", "deeper", "x", "\0bad") },
        readBank: () => measured(100, WINDOW_A),
        send: (t) => (sent.push(t), true),
      });
    expect(run()).toBe("state-unwritable");
    expect(run()).toBe("state-unwritable");
    expect(sent).toHaveLength(0);
  });
});

describe("CLI", () => {
  const script = join(import.meta.dir, "codex-reset-alert.ts");
  const access = join(dir, "access.json");
  writeFileSync(access, JSON.stringify({ allowFrom: [4242] }));
  const sender = join(dir, "stub-sender.sh");
  writeFileSync(sender, '#!/usr/bin/env bash\nprintf "%s|%s|%s\\n" "$1" "$2" "${3:-}" >> "$STUB_LOG"\n');
  chmodSync(sender, 0o755);

  function cli(used: number, resets: string, tag: string, extra: Record<string, string> = {}) {
    const cache = join(dir, `cache-${tag}.json`);
    writeFileSync(cache, JSON.stringify({
      capturedAt: new Date().toISOString(),
      limits: [{ usedPercent: used, windowDurationMins: 10080, resetsAt: resets }],
    }));
    const log = join(dir, `sent-${tag}.log`);
    const env = {
      PATH: process.env.PATH ?? "",
      HOME: dir,
      CODEX_USAGE_CACHE: cache,
      CODEX_RESET_ALERT_STATE: join(dir, `cli-state-${tag}.json`),
      MERGE_BLOCK_ALERT_CMD: sender,
      TELEGRAM_ACCESS_PATH: access,
      STUB_LOG: log,
      ...extra,
    };
    const rerun = () => spawnSync("bun", [script], { env, encoding: "utf8", timeout: 30_000 });
    return { rerun, log };
  }

  const FUTURE_A = "2099-01-01T00:00:00.000Z";
  const FUTURE_B = "2099-01-08T00:00:00.000Z";

  test("a 100% cache sends once through the shared sender and exits 0", () => {
    const c = cli(100, FUTURE_A, "a");
    expect(c.rerun().status).toBe(0);
    expect(readFileSync(c.log, "utf8").trim().split("\n")).toEqual([`4242|${alertText(100, FUTURE_A)}|codex-reset-ready`]);
    expect(c.rerun().status).toBe(0);
    expect(readFileSync(c.log, "utf8").trim().split("\n")).toHaveLength(1);
  });

  test("a 97% cache sends nothing and exits 0", () => {
    const c = cli(97, FUTURE_A, "b");
    expect(c.rerun().status).toBe(0);
    expect(existsSync(c.log)).toBe(false);
  });

  test("a run with no alert due writes nothing: no state directory, no lock", () => {
    const home = join(dir, "pristine-home");
    mkdirSync(home);
    const state = join(home, ".himmel", "state", "codex-reset-alert.json");
    const absent = { CODEX_USAGE_CACHE: join(dir, "absent.json"), CODEX_USAGE_PROBE_CMD: "true" };
    for (const [tag, extra] of [["d-below", {}], ["d-unknown", absent]] as const) {
      const c = cli(tag === "d-below" ? 40 : 100, FUTURE_A, tag, { HOME: home, CODEX_RESET_ALERT_STATE: state, ...extra });
      expect(c.rerun().status).toBe(0);
      expect(existsSync(c.log)).toBe(false);
    }
    expect(readdirSync(home)).not.toContain(".himmel");
  });

  test("a missing cache sends nothing and exits 0", () => {
    const c = cli(100, FUTURE_B, "c", { CODEX_USAGE_CACHE: join(dir, "absent.json"), CODEX_USAGE_PROBE_CMD: "true" });
    expect(c.rerun().status).toBe(0);
    expect(existsSync(c.log)).toBe(false);
  });
});

describe("serialized by flock -n on the state lock the CLI takes once an alert is due", () => {
  const haveFlock = spawnSync("flock", ["--version"]).status === 0;
  const script = join(import.meta.dir, "codex-reset-alert.ts");
  const access = join(dir, "flock-access.json");
  writeFileSync(access, JSON.stringify({ allowFrom: [4242] }));
  const sender = join(dir, "flock-sender.sh");
  writeFileSync(sender, '#!/usr/bin/env bash\nprintf "%s\\n" "$2" >> "$STUB_LOG"\n');
  chmodSync(sender, 0o755);
  const cache = join(dir, "flock-cache.json");
  writeFileSync(cache, JSON.stringify({
    capturedAt: new Date().toISOString(),
    limits: [{ usedPercent: 100, windowDurationMins: 10080, resetsAt: "2099-02-01T00:00:00.000Z" }],
  }));

  function setup(tag: string, path = process.env.PATH ?? "") {
    const log = join(dir, `flock-sent-${tag}.log`);
    const env = {
      PATH: path,
      HOME: dir,
      CODEX_USAGE_CACHE: cache,
      CODEX_RESET_ALERT_STATE: join(dir, `flock-state-${tag}.json`),
      MERGE_BLOCK_ALERT_CMD: sender,
      TELEGRAM_ACCESS_PATH: access,
      STUB_LOG: log,
    };
    const lock = `${env.CODEX_RESET_ALERT_STATE}.lock`;
    const guarded = () => spawnSync("bun", [script], { env, encoding: "utf8", timeout: 30_000 });
    const holders: ReturnType<typeof spawn>[] = [];
    const holder = () =>
      new Promise<ReturnType<typeof spawn>>((resolve, reject) => {
        const child = spawn("flock", ["-n", "-F", lock, "sh", "-c", "echo held; exec cat"], { env, stdio: ["pipe", "pipe", "ignore"] });
        holders.push(child);
        child.once("error", reject);
        child.once("close", () => reject(new Error("the lock holder exited before it held the lock")));
        child.stdout?.once("data", () => resolve(child));
      });
    const release = () => holders.forEach((child) => child.kill("SIGKILL"));
    return { log, guarded, holder, release };
  }

  test.skipIf(!haveFlock)("a run that finds the lock held skips and sends nothing", async () => {
    const t = setup("held");
    try {
      await t.holder();
      expect(t.guarded().status).toBe(0);
      expect(existsSync(t.log)).toBe(false);
    } finally {
      t.release();
    }
  });

  test("a lock call that fails is reported and exits 1", () => {
    const bin = join(dir, "badlock");
    mkdirSync(bin);
    writeFileSync(join(bin, "flock"), "#!/bin/sh\nexit 65\n");
    chmodSync(join(bin, "flock"), 0o755);
    const t = setup("badlock", `${bin}:${process.env.PATH ?? ""}`);
    const r = t.guarded();
    expect(r.status).toBe(1);
    expect(r.stderr).toContain("(lock call exit 65)");
    expect(existsSync(t.log)).toBe(false);
  });

  test("a lock call ended by a signal is reported and exits 1", () => {
    const bin = join(dir, "killedlock");
    mkdirSync(bin);
    writeFileSync(join(bin, "flock"), "#!/bin/sh\nkill -9 $$\n");
    chmodSync(join(bin, "flock"), 0o755);
    const t = setup("killedlock", `${bin}:${process.env.PATH ?? ""}`);
    const r = t.guarded();
    expect(r.status).toBe(1);
    expect(r.stderr).toContain("(lock call SIGKILL)");
    expect(r.stderr).not.toContain("cannot take");
  });

  test("a lock call that cannot be started sends nothing without the lock and exits 1", () => {
    const bin = join(dir, "brokenlock");
    mkdirSync(bin);
    writeFileSync(join(bin, "flock"), "exit 0\n");
    chmodSync(join(bin, "flock"), 0o755);
    const t = setup("brokenlock", `${bin}:${process.env.PATH ?? ""}`);
    const r = t.guarded();
    expect(r.status).toBe(1);
    expect(r.stderr).toContain("(lock call ENOEXEC)");
    expect(existsSync(t.log)).toBe(false);
  });

  test.skipIf(!haveFlock)("a lock freed by a killed holder lets the next run send", async () => {
    const t = setup("killed");
    try {
      const holder = await t.holder();
      const closed = new Promise((resolve) => holder.once("close", resolve));
      holder.kill("SIGKILL");
      await closed;
      expect(t.guarded().status).toBe(0);
      expect(readFileSync(t.log, "utf8").trim().split("\n")).toHaveLength(1);
    } finally {
      t.release();
    }
  });
});
