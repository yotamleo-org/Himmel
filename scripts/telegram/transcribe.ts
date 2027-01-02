import { unlink } from "node:fs/promises";
import { join } from "node:path";
import { homedir } from "node:os";
import { profileFilePath, readEnvFile } from "../jira/src/env-file.ts";

function modelFromConf(): string | undefined {
  const dir = process.env.HIMMEL_CONFIG_DIR || join(homedir(), ".himmel");
  const found: { WHISPER_MODEL?: string } = {};
  try {
    for (const file of [join(dir, "himmel.conf.local"), profileFilePath(dir, process.env.HIMMEL_PROFILE), join(dir, "himmel.conf")]) {
      if (file) readEnvFile(file, new Set(["WHISPER_MODEL"]), found);
    }
  } catch (e) {
    console.error(`[transcribe] himmel.conf not read: ${e instanceof Error ? e.message : e}`);
  }
  return found.WHISPER_MODEL?.replace(/^(["'])(.*)\1$/, "$2");
}

const WHISPER_DIR = process.env.WHISPER_DIR ?? join(homedir(), ".himmel", "whisper");
const WHISPER_CLI = process.env.WHISPER_CLI ?? Bun.which("whisper-cli") ?? join(WHISPER_DIR, "whisper-cli");
const WHISPER_MODEL = process.env.WHISPER_MODEL || modelFromConf() || join(WHISPER_DIR, "ggml-small.bin");
const FFMPEG = process.env.FFMPEG_BIN ?? "ffmpeg";
const RAW_TIMEOUT_MS = Number(process.env.TRANSCRIBE_TIMEOUT_MS ?? 120_000);
const STEP_TIMEOUT_MS = Number.isFinite(RAW_TIMEOUT_MS) && RAW_TIMEOUT_MS > 0 ? RAW_TIMEOUT_MS : 120_000;

export type ExecResult = { code: number; stdout: string; stderr: string; timedOut?: boolean };
export type ExecFn = (cmd: string[], timeoutMs: number) => Promise<ExecResult>;

export async function realExec(cmd: string[], timeoutMs: number): Promise<ExecResult> {
  const p = Bun.spawn(cmd, { stdout: "pipe", stderr: "pipe", stdin: "ignore" });
  let timedOut = false;
  const t = setTimeout(() => {
    timedOut = true;
    try { p.kill(); } catch {}
  }, timeoutMs);
  const [stdout, stderr, code] = await Promise.all([
    new Response(p.stdout).text(), new Response(p.stderr).text(), p.exited,
  ]);
  clearTimeout(t);
  return { code, stdout, stderr, timedOut };
}

export async function transcribe(audioPath: string, exec: ExecFn = realExec): Promise<string | null> {
  const wav = audioPath + ".wav";
  try {
    const ff = await exec([FFMPEG, "-y", "-i", audioPath, "-ar", "16000", "-ac", "1", wav], STEP_TIMEOUT_MS);
    if (ff.code !== 0) {
      const reason = ff.timedOut ? `timed out after ${STEP_TIMEOUT_MS}ms` : `exit ${ff.code}: ${ff.stderr.slice(-300)}`;
      console.error(`[transcribe] ffmpeg failed (${reason})`);
      return null;
    }
    const w = await exec([WHISPER_CLI, "-m", WHISPER_MODEL, "-f", wav, "-l", "auto", "-nt", "-np"], STEP_TIMEOUT_MS);
    if (w.code !== 0) {
      const reason = w.timedOut ? `timed out after ${STEP_TIMEOUT_MS}ms` : `exit ${w.code}: ${w.stderr.slice(-300)}`;
      console.error(`[transcribe] whisper failed (${reason})`);
      return null;
    }
    const text = w.stdout.trim();
    return text || null;
  } catch (e) {
    console.error(`[transcribe] failed for ${audioPath}: ${e}`);
    return null;
  } finally {
    await unlink(wav).catch((e: NodeJS.ErrnoException) => {
      if (e.code !== "ENOENT") console.error(`[transcribe] wav cleanup failed for ${wav}: ${e.code ?? e}`);
    });
  }
}
