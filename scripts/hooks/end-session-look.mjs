// Usage: node end-session-look.mjs < <SessionEnd input>
// Asks, before end-session-wiki.sh starts anything, whether that script would write no note. Exit 10: no note, the
// reason is in the log. Every other exit: start the script; it decides itself.
import { appendFileSync, closeSync, existsSync, mkdirSync, openSync, readFileSync, readSync, renameSync, statSync } from "node:fs";
import { join } from "node:path";

const NO_NOTE = 10;
const CLOCK_SLACK_S = 5;
const { HOME: home, CLAUDE_PROJECT_DIR: project } = process.env;
const logs = join(home, ".claude/logs/end-session-wiki");

function posixCksum(bytes) {
  let crc = 0;
  const add = (byte) => {
    crc ^= byte << 24;
    for (let bit = 0; bit < 8; bit += 1) crc = crc & 0x80000000 ? (crc << 1) ^ 0x04c11db7 : crc << 1;
  };
  for (const byte of bytes) add(byte);
  for (let size = bytes.length; size > 0; size = Math.floor(size / 256)) add(size & 255);
  return ~crc >>> 0;
}

function ownLeastSeconds() {
  const own = join(project, ".claude/end-session-wiki.json");
  if (!existsSync(own)) return 0;
  const text = readFileSync(own, "utf8");
  const least = JSON.parse(text).min_duration_seconds;
  const plainNumber = text.match(/"min_duration_seconds"\s*:\s*(\d+)\s*[,}]/)?.[1];
  return plainNumber === String(least) ? least : 0;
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
    if (row.timestamp) return String(row.timestamp).endsWith("Z") ? Date.parse(row.timestamp) : NaN;
  }
  return NaN;
}

function whyNoNote(call) {
  if (call.hook_event_name !== "SessionEnd") return "";
  const id = call.session_id;
  if (typeof id !== "string" || !/^[A-Za-z0-9_-]+$/.test(id)) return "";
  if (existsSync(join(logs, "captured", `${id}-${posixCksum(Buffer.from(id))}`))) return `skipped: session ${id} already captured`;
  if (!call.cwd) return "ERROR: payload missing 'cwd'";
  const least = ownLeastSeconds();
  const seconds = Math.floor(Date.now() / 1000) - Math.floor(firstTime(call.transcript_path) / 1000);
  return seconds >= 0 && seconds + CLOCK_SLACK_S < least ? `skipped: duration ${seconds}s < min ${least}s` : "";
}

let why = "";
try {
  why = whyNoNote(JSON.parse(readFileSync(0, "utf8")));
} catch {
  process.exitCode = 1;
}
if (why) {
  process.umask(0o077);
  mkdirSync(logs, { recursive: true });
  const log = join(logs, project.replace(/[/\\:]/g, "-") + ".log");
  if (existsSync(log) && statSync(log).size > 1048576) renameSync(log, log + ".old");
  appendFileSync(log, `[${new Date().toISOString().slice(0, 19)}Z] ${why}\n`);
  process.exitCode = NO_NOTE;
}
