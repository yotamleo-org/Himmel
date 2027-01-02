// Usage: node end-session-look.mjs < <SessionEnd input>
// Asks, before end-session-wiki.sh starts anything, whether that script would write no note. Exit 10: no note, the
// reason is in the log. Every other exit: start the script; it decides itself.
import { appendFileSync, closeSync, existsSync, mkdirSync, openSync, readFileSync, readSync, renameSync, statSync } from "node:fs";
import { join } from "node:path";

const NO_NOTE = 10;
const SLACK_S = 5; // the script reads the clock later than this look does
const { HOME: home, CLAUDE_PROJECT_DIR: project } = process.env;
const logs = join(home, ".claude/logs/end-session-wiki");

// The same number as POSIX cksum: the script names the folder of a captured session with it.
function cksum(bytes) {
  let crc = 0;
  const add = (byte) => {
    crc ^= byte << 24;
    for (let bit = 0; bit < 8; bit += 1) crc = crc & 0x80000000 ? (crc << 1) ^ 0x04c11db7 : crc << 1;
  };
  for (const byte of bytes) add(byte);
  for (let size = bytes.length; size > 0; size = Math.floor(size / 256)) add(size & 255);
  return ~crc >>> 0;
}

// Only the project's own settings: where they are missing, the script may take those of a folder above.
function leastSeconds() {
  const own = join(project, ".claude/end-session-wiki.json");
  const least = existsSync(own) ? JSON.parse(readFileSync(own, "utf8")).min_duration_seconds : 0;
  return Number.isInteger(least) ? least : 0;
}

function firstTime(file) {
  const fd = openSync(file, "r");
  let text;
  try {
    const bytes = Buffer.alloc(256 * 1024);
    text = bytes.toString("utf8", 0, readSync(fd, bytes, 0, bytes.length, 0));
  } finally {
    closeSync(fd);
  }
  for (const line of text.slice(0, text.lastIndexOf("\n") + 1).split("\n")) {
    let row;
    try { row = JSON.parse(line); } catch { continue; }
    if (row === null || typeof row !== "object" || Array.isArray(row)) continue;
    if (row.type === "session_meta" || row.type === "t3_thread" || "step_index" in row) return NaN;
    if (row.timestamp) return Date.parse(row.timestamp);
  }
  return NaN;
}

function whyNoNote(call) {
  if (call.hook_event_name !== "SessionEnd") return "";
  const id = call.session_id;
  if (typeof id !== "string" || !/^[A-Za-z0-9_-]+$/.test(id)) return "";
  if (existsSync(join(logs, "captured", `${id}-${cksum(Buffer.from(id))}`))) return `skipped: session ${id} already captured`;
  if (!call.cwd) return "ERROR: payload missing 'cwd'";
  const least = leastSeconds();
  const seconds = Math.floor(Date.now() / 1000) - Math.floor(firstTime(call.transcript_path) / 1000);
  return seconds >= 0 && seconds + SLACK_S < least ? `skipped: duration ${seconds}s < min ${least}s` : "";
}

let why = "";
try {
  why = whyNoNote(JSON.parse(readFileSync(0, "utf8")));
} catch {
  process.exitCode = 1; // input, settings or record it cannot read: the script looks itself and logs what is wrong
}
if (why) {
  process.umask(0o077);
  mkdirSync(logs, { recursive: true });
  const log = join(logs, project.replace(/[/\\:]/g, "-") + ".log");
  if (existsSync(log) && statSync(log).size > 1048576) renameSync(log, log + ".old");
  appendFileSync(log, `[${new Date().toISOString().slice(0, 19)}Z] ${why}\n`);
  process.exitCode = NO_NOTE;
}
