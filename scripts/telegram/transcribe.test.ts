import { expect, test } from "bun:test";
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { transcribe, realExec, resolveWhisperModel, type ExecFn, type ExecResult } from "./transcribe";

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

test("resolveWhisperModel: unified bridge.whisper.modelPath wins, WHISPER_MODEL is the one-release fallback, conflict is loud", () => {
  const dir = mkdtempSync(join(tmpdir(), "whisper-unified-"));
  const cfg = join(dir, "config.json");
  const env = (extra: Record<string, string> = {}) => ({ HIMMEL_LUNA_CONFIG_PATH: cfg, ...extra });
  try {
    expect(resolveWhisperModel(env(), "/w")).toBe("/w/ggml-small.bin");
    expect(resolveWhisperModel(env({ WHISPER_MODEL: "/legacy.bin" }), "/w")).toBe("/legacy.bin");
    writeFileSync(cfg, JSON.stringify({ bridge: { whisper: { modelPath: "/unified.bin" } } }));
    expect(resolveWhisperModel(env(), "/w")).toBe("/unified.bin");
    expect(resolveWhisperModel(env({ WHISPER_MODEL: "/unified.bin" }), "/w")).toBe("/unified.bin");
    const warns: string[] = [];
    expect(resolveWhisperModel(env({ WHISPER_MODEL: "/legacy.bin" }), "/w", (m) => warns.push(m))).toBe("/unified.bin");
    expect(warns.join("\n")).toMatch(/conflict: bridge\.whisper\.modelPath/);
    writeFileSync(cfg, "{nope");
    const bad: string[] = [];
    expect(resolveWhisperModel(env({ WHISPER_MODEL: "/legacy.bin" }), "/w", (m) => bad.push(m))).toBe("/legacy.bin");
    expect(bad.join("\n")).toMatch(/not valid JSON/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("the WHISPER_MODEL wizard text matches the reader: process environment only, no .env read", () => {
  const source = readFileSync(join(import.meta.dir, "transcribe.ts"), "utf8");
  expect(source).toContain("process.env.WHISPER_MODEL");
  expect(source).not.toMatch(/dotenv|["`]\.env["`]|readFile/);
  const keys = JSON.parse(readFileSync(join(import.meta.dir, "..", "himmelctl", "lib", "config-keys.json"), "utf8")).keys;
  const effect: string = keys.find((k: { name: string }) => k.name === "WHISPER_MODEL").effect;
  expect(effect).toMatch(/process environment/);
  expect(effect).not.toMatch(/Set it in \.env/);
});
