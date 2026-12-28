#!/usr/bin/env node
/**
 * x-thread-backfill.mjs — re-fetch the thread of EVERY X clip under
 * <vault>/Clippings/ and keep the author's self-thread (and link-bearing
 * replies) under `## Thread`. Same capture as fxtwitter-enrich.mjs.
 *
 * Walks Clippings/ at any depth (archived clips in _done/YYYY-MM/ included;
 * _media and _synthesis are skipped).
 *
 * Usage:
 *   node x-thread-backfill.mjs --vault <dir> [--apply] [--parents|--follow] [--limit N] [--resume-after <rel path>]
 *                              [--needs-thread] [--budget-s N]
 *
 * --needs-thread takes only the clips flagged needs_thread that are not
 * terminal: never-checked first, then longest unchecked, oldest date_clipped
 * first. With --apply it records each failed check; a post the endpoint reports
 * deleted, or one it keeps answering without a readable thread (3 checks), goes
 * enrichment_state: degraded_terminal. A network failure never counts.
 * --budget-s starts no clip after N seconds; the summary counts the rest.
 *
 * Default is a dry run: it fetches and reports, and writes NOTHING. --apply
 * writes, and only inside Clippings/ of the given --vault.
 *
 * Per clip it prints <rel path>\t<verdict>\t<chars>  with verdict one of
 *   adds-text    the thread holds text the clip lacks (chars = how much)
 *   no-new-text  fetched fine, nothing to add (also: already applied)
 *                A clip still flagged needs_thread whose post the endpoint
 *                returned with no continuation by its author is cleared.
 *   fetch-failed endpoint and Scrapling both failed, or only Scrapling answered
 *                and showed no continuation; the clip is left as is
 * A guarded write that was reverted, or an injection flag that could not be
 * written because someone else edited the clip (left as is, NOT reverted: check
 * it by hand), prints  <rel path>\twrite-failed\t0\t<why>  on stderr; those
 * clips count in neither bucket below. The run ends with
 *   non-x skipped: N
 *   write-failed: W          (only when W is not 0)
 *   thread flags cleared: F  (only when F is not 0; "to clear" in a dry run)
 *   mode: apply | dry-run
 *   summary: seen=N adds-text=A no-new-text=B fetch-failed=C
 * where N = A + B + C + W.
 *
 * Rate: one request per clip at 1 s, so about 25 minutes for 1383 clips.
 * Resumable: a re-run skips nothing on its own, so pass --resume-after with
 * the last path printed (paths are processed in sorted order); a clip that was
 * already applied reports no-new-text and is not rewritten. One failed clip
 * never aborts the run.
 *
 * Exit: 0 done, 1 bad usage, 3 a guarded write was reverted, or a directory or,
 * with --needs-thread, a clip was unreadable (not seen).
 */
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join, relative, sep } from "node:path";
import { rethreadClip, followClip } from "./fxtwitter-enrich.mjs";

const SKIP_DIRS = new Set(["_media", "_synthesis"]);
const walkErrors = [];
function findAllClips(dir, out = []) {
  let entries;
  try { entries = readdirSync(dir, { withFileTypes: true }); } catch (e) {
    walkErrors.push(`${dir}: ${e.code || e.message}`);
    return out;
  }
  for (const e of entries) {
    const p = join(dir, e.name);
    if (e.isDirectory()) { if (!SKIP_DIRS.has(e.name)) findAllClips(p, out); }
    else if (e.isFile() && e.name.endsWith(".md")) out.push(p);
  }
  return out;
}

function usage(code) {
  const out = code === 0 ? console.log : console.error;
  out("Usage: x-thread-backfill.mjs --vault <dir> [--apply] [--parents|--follow] [--limit N] [--resume-after <rel path>] [--needs-thread] [--budget-s N]");
  out("Dry run unless --apply. By default capture the author's continuation under ## Thread (one request per clip at 1 s: about 25 minutes for 1383 clips).");
  out("--parents fills ## In reply to with up to three parents. --follow adds the author's linked posts too.");
  out("Both modes make up to six requests per clip. Resume with --resume-after <last printed path>.");
  process.exit(code);
}

const args = { vault: null, apply: false, limit: 0, resumeAfter: null, needsThread: false, budgetS: 0, parents: false, follow: false };
const argv = process.argv.slice(2);
for (let i = 0; i < argv.length; i++) {
  const a = argv[i];
  if (a === "--vault") args.vault = argv[++i];
  else if (a === "--apply") args.apply = true;
  else if (a === "--dry-run") args.apply = false;
  else if (a === "--parents") args.parents = true;
  else if (a === "--follow") args.follow = true;
  else if (a === "--limit") {
    const v = argv[++i] || "";
    if (!/^[1-9][0-9]*$/.test(v)) { console.error(`--limit needs a positive integer, got '${v}'`); usage(1); }
    args.limit = parseInt(v, 10);
  }
  else if (a === "--needs-thread") args.needsThread = true;
  else if (a === "--budget-s") {
    const v = argv[++i] || "";
    if (!/^[1-9][0-9]*$/.test(v)) { console.error(`--budget-s needs a positive integer, got '${v}'`); usage(1); }
    args.budgetS = parseInt(v, 10);
  }
  else if (a === "--resume-after") {
    const v = argv[++i];
    if (!v || v.startsWith("--")) { console.error(`--resume-after needs a path, got '${v || ""}'`); usage(1); }
    args.resumeAfter = v;
  }
  else if (a === "-h" || a === "--help") usage(0);
  else { console.error(`unknown arg: ${a}`); usage(1); }
}
if (args.needsThread && args.resumeAfter) {
  console.error("--resume-after follows file names and --needs-thread follows age; run --needs-thread again instead, it takes the longest unchecked first");
  usage(1);
}
if (args.needsThread && (args.parents || args.follow)) {
  console.error("--needs-thread records each thread check, which --parents and --follow do not; run one of them at a time");
  usage(1);
}
if (!args.vault || (args.parents && args.follow)) usage(1);
if (!existsSync(args.vault)) { console.error(`x-thread-backfill: vault not found: ${args.vault}`); process.exit(1); }

if (!existsSync(join(args.vault, "Clippings"))) { console.error(`x-thread-backfill: no Clippings/ dir under ${args.vault}`); process.exit(1); }

const counts = { seen: 0, "adds-text": 0, "no-new-text": 0, "fetch-failed": 0 };
let writeFailed = 0;
let flagsCleared = 0;
let skippedNonX = 0;
let done = 0;
const relOf = (p) => relative(args.vault, p).split(sep).join("/");
const clips = findAllClips(join(args.vault, "Clippings")).map((p) => ({ p, rel: relOf(p) })).sort((a, b) => (a.rel < b.rel ? -1 : a.rel > b.rel ? 1 : 0));
function threadQueue(all) {
  const rows = [];
  for (const c of all) {
    let head;
    try { head = readFileSync(c.p, "utf-8").replace(/\r\n/g, "\n").match(/^---\n([\s\S]*?)\n---/); } catch (e) {
      walkErrors.push(`${c.rel}: ${e.code || e.message}`);
      continue;
    }
    if (!head) continue;
    const field = (k) => (head[1].match(new RegExp(`^${k}:[ \\t]*"?([^"\\n]*?)"?(?:[ \\t]+#.*)?[ \\t]*$`, "m")) || [])[1] || "";
    if (field("needs_thread") !== "true" || field("enrichment_state") === "degraded_terminal") continue;
    rows.push({ ...c, key: `${field("thread_checked_at")}\t${field("date_clipped") || "9999"}` });
  }
  return rows.sort((a, b) => (a.key < b.key ? -1 : a.key > b.key ? 1 : 0));
}
const started = Date.now();
const queue = args.needsThread ? threadQueue(clips) : clips;
let terminal = 0;
let notStarted = 0;
for (const [index, { p: clip, rel }] of queue.entries()) {
  if (args.resumeAfter && rel <= args.resumeAfter) continue;
  if (args.limit > 0 && done >= args.limit) break;
  if (args.budgetS > 0 && Date.now() - started >= args.budgetS * 1000) {
    notStarted = Math.min(queue.length - index, args.limit > 0 ? args.limit - done : Infinity);
    break;
  }
  let res;
  try {
    res = args.parents || args.follow
      ? await followClip(clip, args.vault, args.apply, { links: args.follow })
      : await rethreadClip(clip, args.vault, args.apply, { track: args.needsThread });
  } catch (e) {
    res = { kind: args.apply ? "write-failed" : "fetch-failed", chars: 0, message: `${rel} -- ${e.message}` };
  }
  if (res.kind === "skip") { skippedNonX++; continue; }
  done++;
  counts.seen++;
  if (res.kind === "write-failed") { writeFailed++; console.error(`${rel}\twrite-failed\t0\t${res.message}`); continue; }
  counts[res.kind]++;
  if (res.cleared) flagsCleared++;
  if (res.terminal) terminal++;
  console.log(`${rel}\t${res.kind}\t${res.chars}`);
}
console.log(`non-x skipped: ${skippedNonX}`);
if (writeFailed) console.log(`write-failed: ${writeFailed}`);
if (flagsCleared) console.log(`thread flags ${args.apply ? "cleared" : "to clear"}: ${flagsCleared}`);
for (const w of walkErrors) console.error(`unreadable directory or clip (not seen by this run): ${w}`);
console.log(`mode: ${args.apply ? "apply" : "dry-run"}`);
const tail = args.needsThread ? ` terminal=${terminal} waiting=${queue.length} not-started=${notStarted}` : args.budgetS > 0 ? ` not-started=${notStarted}` : "";
console.log(`summary: seen=${counts.seen} adds-text=${counts["adds-text"]} no-new-text=${counts["no-new-text"]} fetch-failed=${counts["fetch-failed"]}${tail}`);
process.exit(writeFailed || walkErrors.length ? 3 : 0);
