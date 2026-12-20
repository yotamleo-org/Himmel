#!/usr/bin/env node
// scan-stream.mjs — hold bytes returned from boat.dev in memory and release them only when clean.
// Usage: scan-stream.mjs response|events|text|hostkey|witness   (input on stdin; needles in BOAT_SCAN_NEEDLES, one per line)
// Exit: 0 released, 2 usage, 3 withheld or witness failed. Returned bytes are never written to disk or stderr.
import { spawn } from "node:child_process";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";

const CAP = 4 * 1024 * 1024;
const INPUT_CAP = 4 * CAP;
const BOAT_SHAPE = /(?<![A-Za-z0-9])(?:boat|box)_[A-Za-z0-9_-]{16,}/g;
const TEST = process.env.HIMMEL_BOAT_TEST === "1";
const SCANNER = (TEST && process.env.HIMMEL_BOAT_SCAN_SCANNER) || fileURLToPath(new URL("../../evidence/secret-scan.mjs", import.meta.url));
const PRODUCER = (TEST && process.env.HIMMEL_BOAT_SCAN_PRODUCER) || "cat";
const BRIDGE = '"$1" | "$2" "$3" --raw /dev/stdin >/dev/null 2>&1; printf "%s %s\\n" "${PIPESTATUS[0]}" "${PIPESTATUS[1]}" >&3';

const say = (m) => process.stderr.write("scan-stream: " + m + "\n");
const withhold = (reason) => { say("withheld " + reason); process.exit(3); };

const realScan = (buf) => new Promise((resolve) => {
  const child = spawn("bash", ["-c", BRIDGE, "bridge", PRODUCER, process.execPath, SCANNER], { stdio: ["pipe", "ignore", "ignore", "pipe"] });
  let status = "", writeFailed = false;
  const timer = setTimeout(() => child.kill("SIGKILL"), 60000);
  child.stdio[3].on("data", (d) => { status += d; });
  child.stdin.on("error", () => { writeFailed = true; });
  child.on("error", () => { writeFailed = true; });
  child.on("close", () => {
    clearTimeout(timer);
    const line = status.trim();
    resolve(!writeFailed && (line === "0 0" || line === "0 1") ? line : "failed");
  });
  child.stdin.end(buf);
});

const count = (hay, needle) => (needle ? hay.split(needle).length - 1 : 0);
const needles = () => (process.env.BOAT_SCAN_NEEDLES || "").split("\n").filter(Boolean);

async function inspect(text) {
  const scanner = await realScan(Buffer.from(text, "utf8"));
  if (scanner === "failed") return { failed: true };
  return {
    scanner: scanner === "0 1" ? 1 : 0,
    boat: (text.match(BOAT_SHAPE) || []).length,
    needle: needles().reduce((n, v) => n + count(text, v), 0),
  };
}

async function release(streams, output) {
  const totals = { scanner: 0, boat: 0, needle: 0 };
  for (const [name, text] of Object.entries(streams)) {
    if (Buffer.byteLength(text, "utf8") > CAP) withhold("over-cap stream=" + name);
    const r = await inspect(text);
    if (r.failed) withhold("scanner-failure stream=" + name);
    for (const k of Object.keys(totals)) totals[k] += r[k];
  }
  if (totals.scanner || totals.boat || totals.needle) {
    withhold("hit scanner=" + totals.scanner + " boat-shape=" + totals.boat + " needle=" + totals.needle);
  }
  say("released scanner=0 boat-shape=0 needle=0");
  process.stdout.write(output);
}

async function readInput() {
  const chunks = [];
  let size = 0;
  for await (const d of process.stdin) {
    size += d.length;
    if (size > INPUT_CAP) withhold("over-cap input");
    chunks.push(d);
  }
  return Buffer.concat(chunks).toString("utf8");
}

const parse = (s) => {
  try {
    const v = JSON.parse(s);
    if (v && typeof v === "object" && !Array.isArray(v)) return v;
  } catch (_) {}
  return withhold("malformed-reply");
};

const truncated = (o) => o.truncated === true || o.stdoutTruncated === true || o.stderrTruncated === true;

function fromResponse(raw) {
  const o = parse(raw);
  if (truncated(o)) withhold("vendor-truncation");
  if (typeof o.stdout !== "string" || typeof o.stderr !== "string") withhold("missing-stream");
  if (!Number.isInteger(o.exitCode)) withhold("missing-exit-code");
  return { exitCode: o.exitCode, stdout: o.stdout, stderr: o.stderr };
}

function fromEvents(raw) {
  const out = { exitCode: null, stdout: "", stderr: "" };
  for (const line of raw.split("\n")) {
    if (line === "") continue;
    const e = parse(line);
    if (truncated(e)) withhold("vendor-truncation");
    if ((e.type === "stdout" || e.type === "stderr") && typeof e.data === "string") out[e.type] += e.data;
    else if (e.type === "exit" && Number.isInteger(e.exitCode) && out.exitCode === null) out.exitCode = e.exitCode;
    else withhold("unknown-event");
  }
  if (out.exitCode === null) withhold("missing-exit-code");
  return out;
}

function hostKey(raw) {
  const m = /^ssh-ed25519 ([A-Za-z0-9+/]{68})(?: [A-Za-z0-9@._-]{1,64})?\n?$/.exec(raw);
  const blob = m && Buffer.from(m[1], "base64");
  if (!blob || blob.length !== 51 || !blob.subarray(0, 19).equals(Buffer.from("\0\0\0\x0bssh-ed25519\0\0\0 ", "latin1"))) {
    withhold("malformed-host-key");
  }
  process.stdout.write("SHA256:" + crypto.createHash("sha256").update(blob).digest("base64").replace(/=+$/, "") + "\n");
}

async function witness() {
  const hex = () => crypto.randomBytes(16).toString("hex");
  const canary = "canary-" + hex();
  process.env.BOAT_SCAN_NEEDLES = canary;
  const cases = {
    openrouter: ["sk-" + "or-v1-" + hex() + hex(), (r) => r.scanner === 1],
    boat: ["boat" + "_" + hex(), (r) => r.boat === 1],
    canary: [canary, (r) => r.needle === 1],
    clean: ["witness control line", (r) => r.scanner + r.boat + r.needle === 0],
  };
  let ok = true;
  const seen = [];
  for (const [name, [text, expect]] of Object.entries(cases)) {
    const r = await inspect(text + "\n");
    const pass = !r.failed && expect(r);
    ok = ok && pass;
    seen.push(name + "=" + (pass ? "ok" : "failed"));
  }
  process.stdout.write("witness " + seen.join(" ") + "\n");
  if (!ok) process.exit(3);
}

const [mode, ...extra] = process.argv.slice(2);
if (extra.length || !["response", "events", "text", "hostkey", "witness"].includes(mode)) {
  say("usage: scan-stream.mjs response|events|text|hostkey|witness");
  process.exit(2);
}
if (mode === "witness") await witness();
else {
  const raw = await readInput();
  if (mode === "hostkey") hostKey(raw);
  else if (mode === "text") await release({ text: raw }, raw);
  else {
    const r = mode === "response" ? fromResponse(raw) : fromEvents(raw);
    await release({ stdout: r.stdout, stderr: r.stderr }, JSON.stringify(r) + "\n");
  }
}
