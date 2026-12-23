#!/usr/bin/env bun
// scripts/lanes/codex-usage-probe.ts
// BOUNDED one-shot probe of the codex account rate limits. Spawns
//   codex app-server
// (codex-cli v0.153.4 dropped `-s read-only -a untrusted` at the
// `app-server` subcommand level — passing them made the station's real codex
// binary exit before answering, code=2 signal=null; app-server never needed
// them since it takes sandbox/approval policy over JSON-RPC, not argv)
// performs the stdio JSON-RPC handshake (initialize, initialized,
// account/rateLimits/read) and writes the TTL'd cache that
// scripts/lanes/usage-status.ts READS (bank-status never spawns this probe —
// a preflight that spawns `codex app-server` per call leaks a process every
// time its kill fails).
//
// FRAMING: requests go out newline-delimited (the MCP stdio shape); the
// inbound parser (codex-bank-probe-core.mjs) tolerates BOTH newline-delimited
// and Content-Length-framed replies, so a framed server still parses. If live
// testing ever shows codex requires framed REQUESTS, only the
// encodeJsonRpcLine() call sites change.
//
// GUARANTEED KILL (the failure this design exists to avoid): the spawned
// process is reaped on EVERY exit path — success, timeout, parse/handshake
// failure, SIGINT/SIGTERM, and as a process-'exit' backstop. On Windows the
// kill is `taskkill /T /F` (tree-kill: `codex app-server` supervises an MCP
// fleet — reaping only the direct child would orphan it, the exact leak
// scripts/codex/reap-mcp-fleet.sh exists to clean up); elsewhere SIGKILL on
// the direct child.
import { spawn, type ChildProcess } from "node:child_process";
import { killTree, SPAWN_OWN_GROUP } from "../lib/kill-tree.mjs";
import { mkdirSync, renameSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { homedir } from "node:os";
import { encodeJsonRpcLine, normalizeRateLimits, takeJsonRpcMessage } from "./codex-bank-probe-core.mjs";

const env = process.env;
const home = env.HOME ?? homedir();
const cachePath = env.CODEX_USAGE_CACHE || join(home, ".himmel", "cache", "codex-bank.json");
const timeoutMs = positiveInt(env.CODEX_USAGE_PROBE_TIMEOUT_MS) ?? 20_000;
const [cmd, ...cmdPrefix] = (env.CODEX_USAGE_PROBE_CMD || "codex").split(" ");
const args = [...cmdPrefix, "app-server"];

function positiveInt(v: string | undefined): number | null {
  const n = Number(v);
  return Number.isFinite(n) && n > 0 ? n : null;
}

let reapedTree = false;
function reapProbeTree(child: ChildProcess): void {
  if (reapedTree) return;
  reapedTree = true;
  const exited = child.exitCode !== null || child.signalCode !== null;
  const r = killTree(child.pid, (sig) => { try { child.kill(sig); } catch {} }, { exited });
  if (!r.ok) process.stderr.write(`codex-bank-probe: WARNING - could not reap the app-server tree (pid ${child.pid}): ${r.detail}\n`);
}

async function main(): Promise<void> {
  const child = spawn(cmd, args, { ...SPAWN_OWN_GROUP, stdio: ["pipe", "pipe", "ignore"], windowsHide: true });
  child.stdin!.on("error", () => {});

  for (const sig of ["SIGINT", "SIGTERM"] as const) {
    process.on(sig, () => {
      reapProbeTree(child);
      process.exit(sig === "SIGINT" ? 130 : 143);
    });
  }
  process.on("exit", () => reapProbeTree(child));

  let buffer = Buffer.alloc(0);
  const responders = new Map<number, { resolve: (v: unknown) => void; reject: (e: Error) => void }>();
  child.stdout!.on("data", (chunk: Buffer) => {
    buffer = Buffer.concat([buffer, chunk]);
    for (;;) {
      const taken = takeJsonRpcMessage(buffer);
      if (!taken) break;
      buffer = taken.rest;
      let message: unknown;
      try { message = JSON.parse(taken.text); } catch { continue; }
      if (!message || typeof message !== "object" || !("id" in message)) continue;
      const id = (message as { id?: unknown }).id;
      if (typeof id !== "number") continue;
      const waiter = responders.get(id);
      if (!waiter) continue;
      responders.delete(id);
      if ("error" in message) waiter.reject(new Error(`JSON-RPC error: ${JSON.stringify((message as { error?: unknown }).error)}`));
      else waiter.resolve((message as { result?: unknown }).result);
    }
  });

  const childFailed = (async () => {
    try {
      await new Promise<never>((_, reject) => child.on("error", reject));
    } catch (error) {
      throw new Error(`failed to spawn '${cmd}': ${(error as Error).message}`);
    }
  })();
  const childExited = new Promise<never>((_, reject) => {
    child.on("exit", (code, signal) => reject(new Error(`app-server exited before answering (code=${code} signal=${signal})`)));
  });
  let cancelDeadline = (): void => {};
  const deadline = new Promise<never>((_, reject) => {
    const timer = setTimeout(() => reject(new Error(`probe timed out after ${timeoutMs}ms (no usable account/rateLimits/read response)`)), timeoutMs);
    cancelDeadline = () => clearTimeout(timer);
  });
  childFailed.catch(() => {});
  childExited.catch(() => {});
  deadline.catch(() => {});

  function request(id: number, method: string, params: unknown): Promise<unknown> {
    let settle!: { resolve: (v: unknown) => void; reject: (e: Error) => void };
    const promise = new Promise<unknown>((resolve, reject) => { settle = { resolve, reject }; });
    responders.set(id, settle);
    child.stdin!.write(encodeJsonRpcLine({ jsonrpc: "2.0", id, method, params }));
    return promise;
  }

  try {
    await Promise.race([
      request(1, "initialize", { clientInfo: { name: "himmel-codex-bank-probe", version: "1" } }),
      deadline,
      childFailed,
      childExited,
    ]);
    child.stdin!.write(encodeJsonRpcLine({ jsonrpc: "2.0", method: "initialized" }));
    const result = await Promise.race([
      request(2, "account/rateLimits/read", {}),
      deadline,
      childFailed,
      childExited,
    ]);
    const { limits, planType } = normalizeRateLimits(result);
    if (limits.length === 0) throw new Error("account/rateLimits/read carried no usable limit objects");
    const payload = { limits, planType, capturedAt: new Date().toISOString() };
    mkdirSync(dirname(cachePath), { recursive: true });
    const tmp = `${cachePath}.tmp-${process.pid}`;
    writeFileSync(tmp, `${JSON.stringify(payload, null, 2)}\n`);
    renameSync(tmp, cachePath);
    const rendered = limits
      .map((l) => `${l.limitId} ${l.usedPercent}% (window ${l.windowDurationMins}m, resets ${l.resetsAt === null ? "unknown" : new Date(l.resetsAt * 1000).toISOString()})`)
      .join("; ");
    process.stdout.write(`codex bank: plan=${planType ?? "unknown"} — ${rendered}\n`);
  } finally {
    cancelDeadline();
    reapProbeTree(child);
    child.stdin!.end();
  }
}

try {
  await main();
} catch (error) {
  process.stderr.write(`codex-bank-probe: ${(error as Error).message}\n`);
  process.exit(1);
}
