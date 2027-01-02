// himmel delta: write-only port of the v0.9.0 context snapshot writer.
// Upstream v0.10.0 deleted it, but scripts/context-fill.sh (the console handover trigger, the worker
// context guard and arm-resume) reads <config>/plugins/claude-hud/context-cache/<sha256(transcript)>.json,
// so the path, field names and types below must stay byte-compatible with that reader.
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

const WRITE_TTL_MS = 3_000;
const MAX_CACHE_AGE_MS = 7 * 24 * 60 * 60 * 1000;
const MAX_CACHE_ENTRIES = 100;
const SWEEP_SAMPLE_RATE = 0.01;

// The frame worth persisting: a genuine reading, or one derived from current_usage when Claude Code
// reports 0% mid-tick. Null for a fresh or just-compacted session.
function cacheableFrame(contextWindow) {
  const size = contextWindow.context_window_size ?? 0;
  const used = contextWindow.used_percentage;
  if (size > 0 && typeof used === 'number' && used > 0) return contextWindow;
  const usage = contextWindow.current_usage ?? {};
  const input = (usage.input_tokens ?? 0) + (usage.cache_creation_input_tokens ?? 0) + (usage.cache_read_input_tokens ?? 0);
  if ((used ?? 0) !== 0 || size <= 0 || input + (usage.output_tokens ?? 0) === 0) return null;
  const derived = Math.min(100, Math.round((input / size) * 100));
  return { ...contextWindow, used_percentage: derived, remaining_percentage: 100 - derived };
}

function sweep(dir, now) {
  const survivors = [];
  for (const name of fs.readdirSync(dir)) {
    if (!name.endsWith('.json')) continue;
    const file = path.join(dir, name);
    try {
      const { mtimeMs } = fs.statSync(file);
      if (now - mtimeMs > MAX_CACHE_AGE_MS) fs.unlinkSync(file);
      else survivors.push({ file, mtimeMs });
    } catch { /* another render removed it */ }
  }
  survivors.sort((a, b) => a.mtimeMs - b.mtimeMs);
  for (const { file } of survivors.slice(0, Math.max(0, survivors.length - MAX_CACHE_ENTRIES))) fs.rmSync(file, { force: true });
}

/** Persists this session's context snapshot under `hudDir`. Never throws: rendering must not block on it. */
export function writeContextSnapshot(stdin, hudDir, now) {
  try {
    const transcriptPath = stdin?.transcript_path?.trim();
    if (!stdin?.context_window || !transcriptPath) return;
    const frame = cacheableFrame(stdin.context_window);
    if (!frame) return;

    const dir = path.join(hudDir, 'context-cache');
    const file = path.join(dir, `${createHash('sha256').update(path.resolve(transcriptPath)).digest('hex')}.json`);
    const last = fs.statSync(file, { throwIfNoEntry: false });
    if (last && now - last.mtimeMs < WRITE_TTL_MS) return;

    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    fs.writeFileSync(file, JSON.stringify({
      used_percentage: frame.used_percentage ?? 0,
      remaining_percentage: frame.remaining_percentage ?? null,
      current_usage: frame.current_usage ?? null,
      context_window_size: frame.context_window_size ?? null,
      saved_at: now,
      session_name: stdin.session_name ?? null,
    }), { encoding: 'utf8', mode: 0o600 });
    fs.utimesSync(file, now / 1000, now / 1000);
    if (Math.random() < SWEEP_SAMPLE_RATE) sweep(dir, now);
  } catch { /* best effort */ }
}
