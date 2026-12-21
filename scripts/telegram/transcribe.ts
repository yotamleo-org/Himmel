import { unlink } from "node:fs/promises";
import { join } from "node:path";
import { homedir } from "node:os";
import { createRequire } from "node:module";

const unifiedOverlay = createRequire(import.meta.url)("../lib/unified-overlay.cjs");

export function resolveWhisperModel(
  env: Record<string, string | undefined>,
  dir: string,
  warn: (message: string) => void = (m) => console.error(m),
): string {
  const legacy = env.WHISPER_MODEL;
  let unified: unknown;
  try {
    unified = unifiedOverlay.unifiedLeaf("bridge.whisper.modelPath", env);
  } catch (e) {
    warn(`transcribe: WARN: ${(e as Error).message}; using WHISPER_MODEL`);
  }
  if (typeof unified === "string" && unified !== "") {
    if (legacy && legacy !== unified) {
      warn("transcribe: WARN: conflict: bridge.whisper.modelPath in config.json and WHISPER_MODEL differ; using bridge.whisper.modelPath");
    }
    return unified;
  }
  return legacy ?? join(dir, "ggml-small.bin");
}

const WHISPER_DIR = process.env.WHISPER_DIR ?? join(homedir(), ".himmel", "whisper");
const WHISPER_CLI = process.env.WHISPER_CLI ?? Bun.which("whisper-cli") ?? join(WHISPER_DIR, "whisper-cli");
const LEGACY_WHISPER_MODEL = process.env.WHISPER_MODEL;
const WHISPER_MODEL = resolveWhisperModel({ ...process.env, WHISPER_MODEL: LEGACY_WHISPER_MODEL }, WHISPER_DIR);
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
