import { newControlCharacters, foldName, type SecretScan } from "../write-policy.js";
import { readStamp, toLf } from "../note-edit.js";
import { frontmatterVerdict, READ_CAP_BYTES } from "../paths.js";
import type { Judge } from "./build.js";
import type { Landed } from "./record.js";

export const DAMAGE_SHARE = 0.3;
export const DAMAGE_CHARACTERS = 500;
export const MAX_DAILY_WRITES = 200;
export const MAX_DAILY_NOTES = 40;
export const TOO_LARGE = "the note would exceed 512 KiB";
const MAX_LINE_PAIRS = 4_000_000;

const STEERING = new Set(["claude", "agents", "gemini", "grok", "hermes", "skill", "soul", "memory"]);
const ROOT_FILES = new Set(["hot.md", "index.md", "log.md"]);

export function isSteering(path: string): boolean {
  const segments = foldName(path).split("/");
  const name = segments[segments.length - 1] as string;
  if (segments.length === 1 && ROOT_FILES.has(name)) return true;
  return STEERING.has((name.split(".")[0] as string).replace(/^_+/, ""));
}

function keptCharacters(oldLines: readonly string[], newLines: readonly string[]): number {
  const positions = new Map<string, number[]>();
  newLines.forEach((line, i) => {
    const found = positions.get(line);
    if (found) found.push(i + 1);
    else positions.set(line, [i + 1]);
  });
  let pairs = 0;
  for (const line of oldLines) pairs += positions.get(line)?.length ?? 0;
  if (pairs > MAX_LINE_PAIRS) return 0;
  const best = new Float64Array(newLines.length + 1);
  let kept = 0;
  for (const line of oldLines) {
    const found = positions.get(line);
    if (!found) continue;
    for (let j = found.length - 1; j >= 0; j--) {
      const at = found[j] as number;
      let before = 0;
      for (let k = at - 1; k > 0; k -= k & -k) before = Math.max(before, best[k] as number);
      const total = before + line.length;
      for (let k = at; k < best.length; k += k & -k) best[k] = Math.max(best[k] as number, total);
      kept = Math.max(kept, total);
    }
  }
  return kept;
}

export function damage(baseline: string, after: string): { share: number; characters: number } {
  const lines = (text: string): string[] => toLf(text).split("\n").filter((l) => l !== "");
  const before = lines(baseline);
  const now = lines(after);
  const total = before.reduce((sum, l) => sum + l.length, 0);
  let start = 0;
  while (start < before.length && start < now.length && before[start] === now[start]) start++;
  let end = 0;
  while (end < before.length - start && end < now.length - start && before[before.length - 1 - end] === now[now.length - 1 - end]) end++;
  const middle = before.slice(start, before.length - end);
  const characters = middle.reduce((sum, l) => sum + l.length, 0) - keptCharacters(middle, now.slice(start, now.length - end));
  return { share: total === 0 ? 0 : characters / total, characters };
}

function bodyOf(text: string): string {
  const lines = toLf(text).split("\n");
  if (lines[0]?.trimEnd() !== "---") return lines.join("\n").trim();
  const end = lines.findIndex((l, i) => i > 0 && (l.trimEnd() === "---" || l.trimEnd() === "..."));
  return lines.slice(end + 1).join("\n").trim();
}

export function baselines(history: readonly Landed[], write: Landed): string[] {
  const sets = new Map<string, Set<string>>();
  const left = new Map<string, string | null>();
  const setOf = (key: string): Set<string> => {
    const found = sets.get(key) ?? new Set<string>();
    sets.set(key, found);
    return found;
  };
  const walk = (w: Landed, apply: boolean): void => {
    const target = foldName(w.path);
    const source = w.from === null ? target : foldName(w.from);
    if (w.before !== null && w.before !== left.get(source)) sets.set(source, new Set([w.before]));
    if (w.from !== null) for (const text of setOf(source)) setOf(target).add(text);
    if (!apply) return;
    if (w.yes) sets.set(target, new Set([w.after]));
    if (w.from !== null) left.set(source, null);
    left.set(target, w.after);
  };
  for (const w of history) walk(w, true);
  walk(write, false);
  return [...setOf(foldName(write.path))];
}

function changedNotes(writes: readonly Landed[]): number {
  const moved = new Map<string, string>();
  const changed = new Set<string>();
  for (const w of writes) {
    const source = foldName(w.from ?? w.path);
    if (w.before === null) {
      moved.delete(source);
      continue;
    }
    const note = moved.get(source) ?? source;
    changed.add(note);
    if (w.from !== null) {
      moved.delete(source);
      moved.set(foldName(w.path), note);
    }
  }
  return changed.size;
}

function heldReason(seen: readonly Landed[], write: Landed, clippingsOpen: boolean): string | null {
  const paths = write.from === null ? [write.path] : [write.path, write.from];
  if (paths.some(isSteering)) return "a file that steers agents";
  if (!clippingsOpen && paths.some((p) => foldName(p).startsWith("clippings/"))) return "clippings wait for a yes";
  if (seen.length >= MAX_DAILY_WRITES) return `more than ${MAX_DAILY_WRITES} writes in 24 hours`;
  if (write.before !== null && changedNotes([...seen, write]) > MAX_DAILY_NOTES) return `more than ${MAX_DAILY_NOTES} notes changed or moved in 24 hours`;
  for (const baseline of baselines(seen, write)) {
    if (bodyOf(write.after) === "" && bodyOf(baseline) !== "") return "the note would be emptied";
    const { share, characters } = damage(baseline, write.after);
    if (share > DAMAGE_SHARE && characters > DAMAGE_CHARACTERS) return `more than ${DAMAGE_SHARE * 100} percent of the note would be lost`;
  }
  return null;
}

export function createJudge(history: readonly Landed[], scan: SecretScan, opts: { clippingsOpen: boolean }): () => Judge {
  return () => {
    const seen = [...history];
    return async (item, before, after) => {
      const r = item.request;
      const refused = (reason: string) => ({ state: "refused" as const, reason });
      if (Buffer.byteLength(after) > READ_CAP_BYTES) return refused(TOO_LARGE);
      if (frontmatterVerdict(after) !== "clean") return refused("the frontmatter is not allowed");
      if (readStamp(after)?.keyId !== r.keyId) return refused("the origin stamp does not match the key");
      if (/\p{Cs}/u.test(after) || newControlCharacters(before ?? "", after)) return refused("the text holds new control characters");
      if ((await scan.newFindings(before ?? "", after)).length > 0) return refused("the text holds what looks like a secret");
      const write: Landed = { requestId: r.id, at: 0, path: r.path, from: r.from, before, after, yes: item.mode === "approved" };
      if (item.mode !== "approved") {
        const reason = heldReason(seen, write, opts.clippingsOpen);
        if (reason !== null) return { state: "held", reason };
      }
      seen.push(write);
      return null;
    };
  };
}
