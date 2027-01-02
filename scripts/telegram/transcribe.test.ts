import { expect, test } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { transcribe, realExec, type ExecFn, type ExecResult } from "./transcribe";

const ok = (stdout = ""): ExecResult => ({ code: 0, stdout, stderr: "" });
const fail = (stderr = "boom"): ExecResult => ({ code: 1, stdout: "", stderr });

test("transcribe happy path: ffmpeg converts to 16kHz mono wav, whisper runs -l auto, transcript trimmed", async () => {
  const calls: string[][] = [];
  const exec: ExecFn = async (cmd) => {
    calls.push(cmd);
    return calls.length === 1 ? ok() : ok("  hello world \n");
  };
  expect(await transcribe("/att/20.oga", exec)).toBe("hello world");
  expect(calls.length).toBe(2);
  expect(calls[0]).toContain("/att/20.oga");
  expect(calls[0]).toContain("16000");
  expect(calls[0]).toContain("/att/20.oga.wav");
  expect(calls[1]).toContain("/att/20.oga.wav");
  expect(calls[1]).toContain("auto");
});

test("transcribe: ffmpeg failure returns null, whisper never runs", async () => {
  const calls: string[][] = [];
  const exec: ExecFn = async (cmd) => { calls.push(cmd); return fail("bad ogg"); };
  expect(await transcribe("/att/x.oga", exec)).toBeNull();
  expect(calls.length).toBe(1);
});

test("transcribe: whisper failure returns null", async () => {
  let n = 0;
  const exec: ExecFn = async () => (++n === 1 ? ok() : fail("model not found"));
  expect(await transcribe("/att/x.oga", exec)).toBeNull();
});

test("transcribe: empty transcript (silence) counts as failure", async () => {
  let n = 0;
  const exec: ExecFn = async () => (++n === 1 ? ok() : ok("   \n"));
  expect(await transcribe("/att/x.oga", exec)).toBeNull();
});

test("transcribe: exec throw degrades to null, never throws", async () => {
  const exec: ExecFn = async () => { throw new Error("ENOENT ffmpeg"); };
  expect(await transcribe("/att/x.oga", exec)).toBeNull();
});

test("transcribe: ffmpeg timeout sets timedOut flag, logs timeout reason", async () => {
  const logs: string[] = [];
  const orig = console.error;
  console.error = (...a: unknown[]) => { logs.push(String(a[0])); };
  try {
    let n = 0;
    const exec: ExecFn = async () => {
      ++n;
      return { code: 1, stdout: "", stderr: "", timedOut: true };
    };
    const result = await transcribe("/att/x.oga", exec);
    expect(result).toBeNull();
    expect(n).toBe(1);
    expect(logs.some((l) => l.includes("timed out"))).toBe(true);
  } finally {
    console.error = orig;
  }
});

test("transcribe: whisper timeout sets timedOut flag, logs timeout reason", async () => {
  const logs: string[] = [];
  const orig = console.error;
  console.error = (...a: unknown[]) => { logs.push(String(a[0])); };
  try {
    let n = 0;
    const exec: ExecFn = async () => {
      ++n;
      return n === 1
        ? { code: 0, stdout: "", stderr: "" }
        : { code: 1, stdout: "", stderr: "", timedOut: true };
    };
    expect(await transcribe("/att/x.oga", exec)).toBeNull();
    expect(logs.some((l) => l.includes("timed out"))).toBe(true);
  } finally {
    console.error = orig;
  }
});

test("realExec: kills long-running child and sets timedOut after timeout", async () => {
  const res = await realExec(["sleep", "30"], 200);
  expect(res.timedOut).toBe(true);
  expect(res.code).not.toBe(0);
}, 5000);

test("transcribe: wav cleanup ENOENT is silently swallowed", async () => {
  const logs: string[] = [];
  const orig = console.error;
  console.error = (...a: unknown[]) => { logs.push(String(a[0])); };
  try {
    let n = 0;
    const exec: ExecFn = async () => (++n === 1 ? { code: 0, stdout: "", stderr: "" } : { code: 0, stdout: "hello", stderr: "" });
    await transcribe("/nonexistent/x.oga", exec);
    expect(logs.filter((l) => l.includes("wav cleanup")).length).toBe(0);
  } finally {
    console.error = orig;
  }
});

async function whisperBinFor(env: Record<string, string>): Promise<string> {
  const home = mkdtempSync(join(tmpdir(), "whisper-home-"));
  try {
    const code = [
      `const { transcribe } = await import(${JSON.stringify(join(import.meta.dir, "transcribe.ts"))});`,
      `const calls = [];`,
      `await transcribe("/att/x.oga", async (cmd) => { calls.push(cmd); return { code: 0, stdout: "hi", stderr: "" }; });`,
      `console.log(calls[1][0]);`,
    ].join("\n");
    const p = Bun.spawn([process.execPath, "-e", code], {
      env: { PATH: "/nonexistent-path", HOME: home, ...env },
      stdout: "pipe", stderr: "pipe", stdin: "ignore",
    });
    const out = (await new Response(p.stdout).text()).trim();
    await p.exited;
    return out;
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

test("transcribe: with no WHISPER_CLI, a whisper-cli on PATH is the default binary", async () => {
  const bin = mkdtempSync(join(tmpdir(), "whisper-path-"));
  try {
    writeFileSync(join(bin, "whisper-cli"), "#!/bin/sh\n");
    chmodSync(join(bin, "whisper-cli"), 0o755);
    expect(await whisperBinFor({ PATH: bin })).toBe(join(bin, "whisper-cli"));
  } finally {
    rmSync(bin, { recursive: true, force: true });
  }
});

test("transcribe: with no WHISPER_CLI and none on PATH, falls back to WHISPER_DIR/whisper-cli (never .exe)", async () => {
  const out = await whisperBinFor({ WHISPER_DIR: "/opt/w" });
  expect(out).toBe("/opt/w/whisper-cli");
  expect(out).not.toContain(".exe");
});

test("transcribe: an explicit WHISPER_CLI still wins over PATH", async () => {
  expect(await whisperBinFor({ WHISPER_CLI: "/custom/whisper-cli" })).toBe("/custom/whisper-cli");
});

test("the speech model: the process environment, then himmel.conf, then the one in the whisper folder", () => {
  const home = mkdtempSync(join(tmpdir(), "whisper-model-"));
  const conf = join(home, "himmel.conf");
  const ask = `const { transcribe } = await import(${JSON.stringify(join(import.meta.dir, "transcribe.ts"))});
    await transcribe("/att/x.oga", async (cmd) => { const i = cmd.indexOf("-m"); if (i > 0) console.log(cmd[i + 1]); return { code: 0, stdout: "x", stderr: "" }; });`;
  const model = (own: Record<string, string>) =>
    Bun.spawnSync([process.execPath, "-e", ask], { env: { HOME: home, HIMMEL_CONFIG_DIR: home, WHISPER_DIR: "/whisper", ...own } }).stdout.toString().trim();
  try {
    expect(model({})).toBe("/whisper/ggml-small.bin");
    writeFileSync(conf, "WHISPER_MODEL=/models/from-conf.bin\n");
    expect(model({})).toBe("/models/from-conf.bin");
    writeFileSync(conf, 'WHISPER_MODEL="/models/with a space.bin"\n');
    expect(model({})).toBe("/models/with a space.bin");
    writeFileSync(`${conf}.local`, "WHISPER_MODEL=/models/from-local.bin\n");
    expect(model({})).toBe("/models/from-local.bin");
    expect(model({ WHISPER_MODEL: "/models/from-process.bin" })).toBe("/models/from-process.bin");
    rmSync(`${conf}.local`);
    mkdirSync(`${conf}.local`);
    expect(model({})).toBe("/whisper/ggml-small.bin");
  } finally { rmSync(home, { recursive: true, force: true }); }
});
