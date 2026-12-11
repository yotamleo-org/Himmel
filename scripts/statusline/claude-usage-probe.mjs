#!/usr/bin/env node
// claude-usage-probe.mjs — reads the account's rate limits via the Claude CLI stdio control protocol (initialize, then get_usage with skip_behaviors); it sends NO user prompt (zero billable tokens), never reads a credential file and never prints a token. stdout: one JSON object (five_hour, seven_day, plus model_scoped / extra_usage / spend when present). Exit 0 = limits printed, 2 = spawn/protocol failure or timeout, 3 = the CLI answered with no limits. Env: CLAUDE_USAGE_PROBE_BIN (else CLAUDE_BIN, else claude), CLAUDE_USAGE_PROBE_TIMEOUT_MS (default 8000).
import { spawn } from "node:child_process";
import { tmpdir } from "node:os";
import { createInterface } from "node:readline";

const bin = process.env.CLAUDE_USAGE_PROBE_BIN || process.env.CLAUDE_BIN || "claude";
const timeoutMs = Number(process.env.CLAUDE_USAGE_PROBE_TIMEOUT_MS) > 0 ? Number(process.env.CLAUDE_USAGE_PROBE_TIMEOUT_MS) : 8000;

const args = [
  "-p",
  "--input-format", "stream-json",
  "--output-format", "stream-json",
  "--verbose",
  "--no-session-persistence",
  "--strict-mcp-config",
  "--mcp-config", '{"mcpServers":{}}',
  "--settings", '{"disableAllHooks":true}',
];
const childEnv = Object.assign({}, process.env, {
  ENABLE_CLAUDEAI_MCP_SERVERS: "false",
  CLAUDE_CODE_AUTO_CONNECT_IDE: "0",
  CLAUDE_CODE_IDE_SKIP_AUTO_INSTALL: "1",
});

let child;
let finished = false;

const ignore = () => {};

function finish(code, stdoutText, reason) {
  if (finished) return;
  finished = true;
  clearTimeout(deadline);
  if (reason) process.stderr.write(`claude-usage-probe: ${reason}\n`);
  if (stdoutText) process.stdout.write(stdoutText + "\n");
  if (child && child.exitCode === null && child.signalCode === null) {
    try { child.stdin.end(); } catch (e) { ignore(e); }
    try { child.kill("SIGTERM"); } catch (e) { ignore(e); }
    const killTimer = setTimeout(() => {
      try { child.kill("SIGKILL"); } catch (e) { ignore(e); }
      process.exit(code);
    }, 1000);
    child.once("exit", () => { clearTimeout(killTimer); process.exit(code); });
  } else {
    process.exit(code);
  }
}

const deadline = setTimeout(() => finish(2, "", `timed out after ${timeoutMs}ms`), timeoutMs);

function toLimits(rateLimits) {
  const out = {};
  for (const key of ["five_hour", "seven_day"]) {
    const w = rateLimits[key];
    if (w && typeof w === "object" && typeof w.utilization === "number") {
      out[key] = { utilization: w.utilization, resets_at: typeof w.resets_at === "string" ? w.resets_at : null };
    }
  }
  if (Array.isArray(rateLimits.model_scoped)) {
    out.model_scoped = rateLimits.model_scoped.filter((e) => e && typeof e === "object" && typeof e.display_name === "string");
  }
  if (rateLimits.extra_usage && typeof rateLimits.extra_usage === "object") out.extra_usage = rateLimits.extra_usage;
  if (rateLimits.spend && typeof rateLimits.spend === "object") out.spend = rateLimits.spend;
  return out;
}

try {
  child = spawn(bin, args, { stdio: ["pipe", "pipe", "ignore"], cwd: tmpdir(), env: childEnv });
} catch (e) {
  finish(2, "", `spawn failed: ${e.code || e.message}`);
}

child.on("error", (e) => finish(2, "", `spawn failed: ${e.code || e.message}`));
child.on("exit", (code, sig) => finish(2, "", `cli exited early (${sig || code})`));
child.stdin.on("error", ignore);

const send = (id, request) => child.stdin.write(JSON.stringify({ type: "control_request", request_id: id, request }) + "\n");

createInterface({ input: child.stdout }).on("line", (line) => {
  let msg;
  try { msg = JSON.parse(line); } catch (e) { return ignore(e); }
  if (msg.type !== "control_response" || !msg.response) return;
  const r = msg.response;
  if (r.request_id === "init") {
    if (r.subtype !== "success") return finish(2, "", "initialize refused");
    send("usage", { subtype: "get_usage", skip_behaviors: true });
  } else if (r.request_id === "usage") {
    if (r.subtype !== "success") return finish(2, "", "get_usage refused");
    const body = r.response || {};
    if (body.rate_limits_available !== true || !body.rate_limits || typeof body.rate_limits !== "object") {
      return finish(3, "", body.rate_limits_available === true ? "CLI has no rate limits to report right now" : "rate limits unavailable for this account");
    }
    const limits = toLimits(body.rate_limits);
    if (!limits.five_hour && !limits.seven_day) return finish(3, "", "rate limits carried no five_hour/seven_day window");
    finish(0, JSON.stringify(limits));
  }
});

send("init", { subtype: "initialize" });
