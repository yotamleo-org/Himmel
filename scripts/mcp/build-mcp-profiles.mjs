#!/usr/bin/env node
// build-mcp-profiles.mjs — writes minimal per-lane `--strict-mcp-config` profiles; secret values go to 0600 files.
// Usage: node scripts/mcp/build-mcp-profiles.mjs [--list]. Cross-platform: pure node, no shell.

import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { acquireDirLock, releaseDirLock } from "../lib/dir-lock.mjs";

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const manifestDir = path.join(repoRoot, ".claude", "mcp-profiles");
const manifestPath = path.join(manifestDir, "profiles.json");
const outDir = process.env.HIMMEL_MCP_PROFILES_OUT || manifestDir;
const claudeJson = path.join(os.homedir(), ".claude.json");
const onDemandJson = process.env.HIMMEL_MCP_ONDEMAND_FILE || path.join(os.homedir(), ".config", "himmel", "mcp-on-demand.json");

const PLUGIN_SERVERS = {
  playwright: { type: "stdio", command: "npx", args: ["@playwright/mcp@latest"] },
  "chrome-devtools": { type: "stdio", command: "npx", args: ["chrome-devtools-mcp@latest"] },
  "context7-remote": { type: "http", url: "https://mcp.context7.com/mcp" },
};

const SECRET_VAR = /(API_?KEY|TOKEN|SECRET|PASSWORD)$/i;
const secretsRoot = process.env.HIMMEL_MCP_SECRETS_DIR || path.join(os.homedir(), ".config", "himmel", "mcp-secrets");
const launcher = path.join(repoRoot, "scripts", "mcp", "secret-launch.mjs");

const writtenList = path.join(secretsRoot, ".generator-written.json");
let writtenNames = {};
const reportedKept = new Set();

function readText(file) {
  try { return fs.readFileSync(file, "utf8"); } catch { return null; }
}

const sha256 = (data) => createHash("sha256").update(data).digest("hex");

function holds(file, digest) {
  try { return sha256(fs.readFileSync(file)) === digest; } catch { return false; }
}

function reportKept(id, line) {
  if (reportedKept.has(id)) return;
  console.log(line);
  reportedKept.add(id);
}

function recordWritten(key, mine, digests) {
  const next = Object.fromEntries([...mine].sort().map((n) => [n, digests.get(n)]));
  if (JSON.stringify(writtenNames[key] || {}) === JSON.stringify(next)) return;
  if (mine.size) writtenNames[key] = next; else delete writtenNames[key];
  const tmp = `${writtenList}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(writtenNames, null, 2) + "\n", { mode: 0o600 });
  fs.chmodSync(tmp, 0o600);
  fs.renameSync(tmp, writtenList);
}

function reconcileWrittenSecrets(key, dir, env, secretNames) {
  const listed = writtenNames[key] || {};
  const namesOnly = Array.isArray(listed);
  const digests = new Map();
  const changed = new Set();
  for (const n of namesOnly ? listed : Object.keys(listed)) {
    const f = path.join(dir, n);
    const found = fs.lstatSync(f, { throwIfNoEntry: false });
    if (!found) continue;
    const entryDigest = secretNames.includes(n) ? sha256(String(env[n])) : null;
    const digest = namesOnly ? entryDigest : listed[n];
    if (found.isFile() && holds(f, digest)) digests.set(n, digest); else changed.add(n);
  }
  const mine = new Set(digests.keys());
  const unneeded = [...mine].filter((n) => !secretNames.includes(n));
  for (const n of unneeded) mine.delete(n);
  recordWritten(key, mine, digests);
  for (const n of unneeded) fs.rmSync(path.join(dir, n), { force: true });
  for (const n of changed) {
    if (!secretNames.includes(n)) reportKept(`${key}/${n}`, `  kept the existing key file for server "${key}", variable ${n} (the server entry no longer names it, and its content is not shown to be the generator's)`);
  }
  return { mine, digests, changed };
}

function keepUnownedSecret(key, f, n, value, wasChanged) {
  let target = null;
  try { target = fs.statSync(f); } catch { target = null; }
  const kept = `  kept the existing key file for server "${key}", variable ${n}`;
  const differs = !target?.isFile() || readText(f)?.replace(/\r?\n$/, "") !== value.replace(/\r?\n$/, "");
  if (differs || wasChanged) reportKept(`${key}/${n}`, `${kept} (not on the generator's list; delete it and re-run to replace it)`);
  if (target?.isFile() && target.mode & 0o077) reportKept(`${key}/${n}/mode`, `${kept}, but its mode is open to group or others and the server will not start: chmod 600 it`);
}

function externalizeSecrets(key, spec) {
  const env = spec.env || {};
  const remote = spec.type === "http" || spec.type === "sse";
  const secretNames = remote ? [] : Object.keys(env).filter((n) => SECRET_VAR.test(n));
  const dir = path.join(secretsRoot, key);
  const { mine, digests, changed } = reconcileWrittenSecrets(key, dir, env, secretNames);
  if (secretNames.length === 0) return spec;
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  fs.chmodSync(secretsRoot, 0o700);
  fs.chmodSync(dir, 0o700);
  const rest = {};
  for (const [n, v] of Object.entries(env)) {
    if (!secretNames.includes(n)) { rest[n] = v; continue; }
    const f = path.join(dir, n);
    const value = String(v);
    const present = fs.lstatSync(f, { throwIfNoEntry: false });
    if (present && (!mine.has(n) || !present.isFile())) {
      if (mine.delete(n)) recordWritten(key, mine, digests);
      keepUnownedSecret(key, f, n, value, changed.has(n));
      continue;
    }
    mine.add(n);
    digests.set(n, sha256(value));
    if (!present || readText(f) !== value) {
      if (present) fs.rmSync(f, { force: true });
      try {
        fs.writeFileSync(f, value, { mode: 0o600, flag: "wx" });
      } catch (e) {
        if (e.code !== "EEXIST") throw e;
        mine.delete(n);
        recordWritten(key, mine, digests);
        reportKept(`${key}/${n}`, `  kept the existing key file for server "${key}", variable ${n} (not on the generator's list; delete it and re-run to replace it)`);
        continue;
      }
    }
    fs.chmodSync(f, 0o600);
    recordWritten(key, mine, digests);
  }
  const out = { ...spec, command: "node", args: [launcher, key, spec.command, ...(spec.args || [])] };
  if (process.env.HIMMEL_MCP_SECRETS_DIR) rest.HIMMEL_MCP_SECRETS_DIR = process.env.HIMMEL_MCP_SECRETS_DIR;
  if (Object.keys(rest).length) out.env = rest; else delete out.env;
  return out;
}

function die(msg) {
  console.error(`build-mcp-profiles: ${msg}`);
  process.exit(1);
}

if (!fs.existsSync(manifestPath)) die(`manifest not found: ${manifestPath}`);
const manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));

if (process.argv.includes("--list")) {
  for (const [name, keys] of Object.entries(manifest.profiles)) {
    console.log(`${name.padEnd(10)} ${keys.join(", ")}`);
  }
  process.exit(0);
}

if (!fs.existsSync(claudeJson) && !fs.existsSync(onDemandJson)) die(`neither ~/.claude.json nor ${onDemandJson} found — cannot resolve machine server specs`);
const readServers = (f) => (fs.existsSync(f) ? JSON.parse(fs.readFileSync(f, "utf8")).mcpServers : null) || {};
const globalServers = { ...readServers(onDemandJson), ...readServers(claudeJson) };
const isObject = (v) => v !== null && typeof v === "object" && !Array.isArray(v);
const isName = (n) => typeof n === "string" && SECRET_VAR.test(n) && !/[\\/]/.test(n);
const isDigest = (d) => typeof d === "string" && /^[0-9a-f]{64}$/.test(d);
const isList = (v) => Array.isArray(v) ? v.every(isName)
  : isObject(v) && Object.entries(v).every(([n, d]) => isName(n) && isDigest(d));
const isNameMap = (v) => isObject(v) && Object.values(v).every(isList);
const lock = path.join(secretsRoot, ".generator.lock");
fs.mkdirSync(secretsRoot, { recursive: true, mode: 0o700 });
try {
  acquireDirLock(lock, { waitMs: 5000, crashAfterS: 2 });
} catch (e) {
  if (e.code !== "DIRLOCK") throw e;
  die(`another generator is still running; nothing was changed (lock: ${lock})`);
}
process.on("exit", () => {
  fs.rmSync(`${lock}.pid`, { force: true });
  releaseDirLock(lock);
});
if (fs.existsSync(writtenList)) {
  try { writtenNames = JSON.parse(fs.readFileSync(writtenList, "utf8")); }
  catch { writtenNames = null; }
  if (!isNameMap(writtenNames)) die(`cannot read ${writtenList} — delete it to keep every existing key file`);
}

fs.mkdirSync(outDir, { recursive: true });

let written = 0;
const problems = [];
for (const [name, keys] of Object.entries(manifest.profiles)) {
  const mcpServers = {};
  for (const key of keys) {
    const spec = globalServers[key] ?? PLUGIN_SERVERS[key];
    if (!spec) { problems.push(`${name}: unresolved server "${key}"`); continue; }
    mcpServers[key === "context7-remote" ? "context7" : key] = externalizeSecrets(key, spec);
  }
  if (Object.keys(mcpServers).length === 0) {
    problems.push(`${name}: no servers resolved — profile not written`);
    continue;
  }
  const dest = path.join(outDir, `local.${name}.json`);
  fs.writeFileSync(dest, JSON.stringify({ mcpServers }, null, 2) + "\n");
  console.log(`  wrote ${path.relative(repoRoot, dest)} (${Object.keys(mcpServers).length} server(s))`);
  written++;
}
console.log(`build-mcp-profiles: ${written} profile(s) generated in ${path.relative(repoRoot, outDir)}/`);
console.log(`launch a lean session:  claude --strict-mcp-config --mcp-config .claude/mcp-profiles/local.minimal.json`);
if (problems.length) {
  console.error(`build-mcp-profiles: FAILED — unresolved server(s) (fix profiles.json keys or install the server):`);
  for (const p of problems) console.error(`  - ${p}`);
  process.exit(1);
}
