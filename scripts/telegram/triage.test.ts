import { expect, test } from "bun:test";
import { chmodSync, existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { classifyForSpawn, defaultInvoke, getTriageCounters, parseTriageVerdict, resetTriageCounters, type TriageVerdict } from "./triage";
import { BASH_BIN, REPO_ROOT, resolveBash } from "./run";

test("parseTriageVerdict accepts the four strict single-token verdicts", () => {
  for (const verdict of ["ignore", "ack", "spawn-low", "spawn-high"] as TriageVerdict[]) {
    expect(parseTriageVerdict(verdict)).toBe(verdict);
  }
});

test("parseTriageVerdict fails open on garbage or extra text", () => {
  expect(parseTriageVerdict("")).toBe("spawn-high");
  expect(parseTriageVerdict("ignore this")).toBe("spawn-high");
  expect(parseTriageVerdict("SPAWN-LOW")).toBe("spawn-high");
  expect(parseTriageVerdict("maybe")).toBe("spawn-high");
});

test("classifyForSpawn shells through the cheap classifier and parses its verdict", async () => {
  const calls: any[] = [];
  const verdict = await classifyForSpawn("ship this?", {
    invoke: async (args, input) => {
      calls.push({ args, input });
      return "spawn-low\n";
    },
    timeoutMs: 1000,
  });

  expect(verdict).toBe("spawn-low");
  expect(calls).toHaveLength(1);
  expect(calls[0].args).toEqual([BASH_BIN, join(REPO_ROOT, "scripts", "hermes", "invoke.sh"), "--model", "deepseek-v4-flash", "--provider", "deepseek"]);
  expect(calls[0].input).toContain("ship this?");
  expect(calls[0].input).not.toContain("chat_id");
});

test("classifyForSpawn spawns a real non-WSL bash against an existing script", async () => {
  const calls: any[] = [];
  await classifyForSpawn("hi", { invoke: async (args) => { calls.push(args); return "ack"; }, timeoutMs: 1000 });

  const [interpreter, script] = calls[0];
  expect(interpreter).not.toMatch(/system32|windowsapps/i);
  expect(existsSync(script)).toBe(true);
  if (process.platform === "win32") {
    expect(interpreter).not.toBe("bash");
    expect(interpreter).toMatch(/^[A-Za-z]:[\\/]/);
  } else {
    expect(interpreter).toBe("bash");
  }
  expect(resolveBash()).toBe(BASH_BIN);
});

test("triage prompt frames the channel AND names each verdict's effect", async () => {
  let prompt = "";
  await classifyForSpawn("try again..", {
    invoke: async (_args, input) => { prompt = input; return "spawn-low"; },
    timeoutMs: 1000,
    fromOperator: true,
  });

  expect(prompt).toContain("from the human operator");
  expect(prompt).toContain("follow-up is still a request");
  expect(prompt).toContain("ignore: silently discarded");
  expect(prompt).toContain("ack: ALSO silently discarded");
  expect(prompt).toContain("try again..");
  expect(prompt).toContain("exactly one token: ignore, ack, spawn-low, or spawn-high");
});

test("a NON-operator gets shared-group framing, never the operator framing", async () => {
  let prompt = "";
  await classifyForSpawn("lol nice", {
    invoke: async (_args, input) => { prompt = input; return "ack"; },
    timeoutMs: 1000,
    fromOperator: false,
  });

  expect(prompt).not.toContain("from the human operator");
  expect(prompt).not.toContain("follow-up is still a request");
  expect(prompt).toContain("NOT from the operator");
  expect(prompt).toContain("ordinary chatter");
  expect(prompt).toContain("ack: ALSO silently discarded");
});

test("triage prompt defaults to shared-group framing when the role is unset", async () => {
  let prompt = "";
  await classifyForSpawn("hello", {
    invoke: async (_args, input) => { prompt = input; return "ack"; },
    timeoutMs: 1000,
  });

  expect(prompt).not.toContain("from the human operator");
  expect(prompt).toContain("NOT from the operator");
});

test("classifyForSpawn fails open on classifier timeout", async () => {
  const verdict = await classifyForSpawn("hello", {
    invoke: async () => {
      await Bun.sleep(100);
      return "ignore";
    },
    timeoutMs: 5,
  });

  expect(verdict).toBe("spawn-high");
});

test("TELEGRAM_TRIAGE_TIMEOUT_MS env var is honored when no deps.timeoutMs is given", async () => {
  process.env.TELEGRAM_TRIAGE_TIMEOUT_MS = "20";
  try {
    const verdict = await classifyForSpawn("hello", {
      invoke: async () => { await Bun.sleep(500); return "ignore"; },
    });
    expect(verdict).toBe("spawn-high");
  } finally {
    delete process.env.TELEGRAM_TRIAGE_TIMEOUT_MS;
  }
});

test("TELEGRAM_TRIAGE_TIMEOUT_MS falls back to the default on garbage / non-positive values", async () => {
  for (const bad of ["0", "-5", "garbage", ""]) {
    process.env.TELEGRAM_TRIAGE_TIMEOUT_MS = bad;
    try {
      const verdict = await classifyForSpawn("ship this?", {
        invoke: async () => "spawn-low\n",
      });
      expect(verdict).toBe("spawn-low");
    } finally {
      delete process.env.TELEGRAM_TRIAGE_TIMEOUT_MS;
    }
  }
});

test("defaultInvoke reports stdout+argv on a stderr-empty non-zero exit", async () => {
  if (process.platform === "win32") return;

  const stubDir = mkdtempSync(join(tmpdir(), "himmel-triage-stub-"));
  const stubPath = join(stubDir, "stub.sh");
  try {
    writeFileSync(
      stubPath,
      [
        "#!/usr/bin/env bash",
        "echo \"hermes -z: agent failed: No usable credentials found for provider 'deepseek'. Set DEEPSEEK_API_KEY.\"",
        "exit 1",
      ].join("\n") + "\n",
    );
    chmodSync(stubPath, 0o755);

    const argv = [BASH_BIN, stubPath];
    let message = "";
    try {
      await defaultInvoke(argv, "classify me", 10_000);
      message = "<resolved without throwing>";
    } catch (e) {
      message = String((e as Error).message);
    }

    expect(message).toContain("triage exited 1");
    expect(message).toContain("No usable credentials");
    expect(message).toContain(argv.join(" "));
    expect(message).toContain("stderr: (empty)");
    expect(message).toContain("lane refusal: missing or rejected provider credentials");
    expect(message).not.toMatch(/^triage exited 1:\s*$/);
  } finally {
    rmSync(stubDir, { recursive: true, force: true });
  }
});

test("cancelable timeout: a fast-resolving invoke leaves no unhandled rejection", async () => {
  const rejections: unknown[] = [];
  const handler = (reason: unknown) => { rejections.push(reason); };
  process.on("unhandledRejection", handler);
  try {
    const verdict = await classifyForSpawn("ship this?", {
      invoke: async () => "spawn-low\n",
      timeoutMs: 1000,
    });
    expect(verdict).toBe("spawn-low");
    await Bun.sleep(50);
    expect(rejections).toEqual([]);
  } finally {
    process.off("unhandledRejection", handler);
  }
});

test("a throwing invoke increments fail-open and total, not the spawn-high verdict count", async () => {
  resetTriageCounters();
  const errs: string[] = [];
  const orig = console.error;
  console.error = (...a: unknown[]) => { errs.push(a.join(" ")); };
  try {
    const v = await classifyForSpawn("hi", { invoke: async () => { throw new Error("boom"); }, timeoutMs: 1000, sessionLabel: "s1" });
    expect(v).toBe("spawn-high");
  } finally {
    console.error = orig;
  }
  expect(getTriageCounters()).toEqual({ spawnHighVerdict: 0, failOpen: 1, total: 1 });
  expect(errs.join("\n")).toContain("fail-open 1/1");
});

test("a legit spawn-high verdict increments the verdict count only", async () => {
  resetTriageCounters();
  const v = await classifyForSpawn("hi", { invoke: async () => "spawn-high\n", timeoutMs: 1000 });
  expect(v).toBe("spawn-high");
  expect(getTriageCounters()).toEqual({ spawnHighVerdict: 1, failOpen: 0, total: 1 });
});

test("garbage classifier output counts as fail-open, a non-spawn-high verdict as neither", async () => {
  resetTriageCounters();
  await classifyForSpawn("a", { invoke: async () => "maybe", timeoutMs: 1000 });
  await classifyForSpawn("b", { invoke: async () => "ack", timeoutMs: 1000 });
  expect(getTriageCounters()).toEqual({ spawnHighVerdict: 0, failOpen: 1, total: 2 });
});
