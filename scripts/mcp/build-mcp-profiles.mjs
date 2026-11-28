#!/usr/bin/env node
// build-mcp-profiles.mjs — MCP fleet tiered management.
//
// Emits per-lane MINIMAL `--strict-mcp-config` profiles so a session/subagent
// launches with only the servers it needs instead of the full per-session fleet
// (~6 node procs × N sessions). The verified lever: `--strict-mcp-config
// --mcp-config <file>` loads ONLY the servers named in <file>, ignoring
// ~/.claude.json and every enabled plugin's MCP server.
//
// Committed = this generator + profiles.json manifest + README (all path- and
// secret-free). Generated = .claude/mcp-profiles/local.<name>.json, which carry
// the machine's real absolute paths + env (incl. secrets) and are gitignored.
// This is why the profiles are generated, not committed: it keeps the operator's
// OBSIDIAN_API_KEY and C:\Users\... paths out of git while staying runnable.
//
// Server specs resolve from ~/.claude.json, then the on-demand registry
// (~/.config/himmel/mcp-on-demand.json, same {"mcpServers":{...}} shape), then
// PLUGIN_SERVERS below.
//
// Usage:  node scripts/mcp/build-mcp-profiles.mjs [--list]
// Cross-platform: pure node, no shell.

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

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

function externalizeSecrets(key, spec) {
  const env = spec.env || {};
  const secretNames = Object.keys(env).filter((n) => SECRET_VAR.test(n));
  if (spec.type === "http" || spec.type === "sse") return spec;
  const dir = path.join(secretsRoot, key);
  if (secretNames.length === 0) {
    if (fs.existsSync(dir)) for (const old of fs.readdirSync(dir)) fs.rmSync(path.join(dir, old), { force: true });
    return spec;
  }
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  fs.chmodSync(secretsRoot, 0o700);
  fs.chmodSync(dir, 0o700);
  for (const old of fs.readdirSync(dir)) if (!secretNames.includes(old)) fs.rmSync(path.join(dir, old), { force: true });
  const rest = {};
  for (const [n, v] of Object.entries(env)) {
    if (secretNames.includes(n)) {
      const f = path.join(dir, n);
      fs.rmSync(f, { force: true });
      fs.writeFileSync(f, String(v), { mode: 0o600 });
      fs.chmodSync(f, 0o600);
    } else rest[n] = v;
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
