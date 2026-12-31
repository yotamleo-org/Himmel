// Promise: the chain log verifier reports an empty or failed check although the run log is there, only cut into a piece or kept under a name of the user's own.
import { afterEach, expect, test } from "bun:test";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const undo: (() => void)[] = [];
afterEach(() => { for (const f of undo.splice(0).reverse()) f(); });
const ROW = `${JSON.stringify({
  ts: "2026-12-20T10:00:00.000Z", v: 1, origin: "production", event: "PreToolUse", session: "sess-verify", callId: "toolu_1", tool: "Read",
  invocation: "00000000000a", elapsed: 20, members: [{ member: "read-clamp.sh", occurrence: 0, outcome: "deny", reason: "RULE", elapsed: 4 }],
})}\n`;

function verify(runLog: string, extra: (root: string) => Record<string, string>) {
  const root = mkdtempSync(join(tmpdir(), "verify-window-")), home = join(root, "home"), repo = join(root, "repo");
  undo.push(() => rmSync(root, { recursive: true, force: true }));
  const logs = join(repo, ".claude", "logs");
  for (const d of [home, logs]) mkdirSync(d, { recursive: true });
  writeFileSync(join(logs, "hook-chain-skips.jsonl"), "");
  writeFileSync(join(logs, runLog), ROW);
  return spawnSync(process.execPath, [join(import.meta.dir, "..", "verify-chain-window.ts"), "--since", "2026-12-18", "--through", "2026-12-23T00:00:00Z",
    "--read-only", "--repo", repo, "--home", home], { env: { PATH: process.env.PATH, HOME: home, NODE_ENV: "test", ...extra(logs) }, encoding: "utf8" });
}

test.each([
  ["a cut piece without a live log", "hook-runs.2026-12-20_2026-12-21.a-1-1.jsonl", () => ({})],
  ["a log under another name", "my-own-log.jsonl", (logs: string) => ({ RUN_HOOK_CHAIN_RUN_LOG: join(logs, "my-own-log.jsonl") })],
])("the verifier reads %s", (_what, runLog, extra) => {
  const out = verify(runLog as string, extra as (root: string) => Record<string, string>);
  expect(out.stdout).toContain("counts events=1 denials=1 invocations=1 rows=1");
  expect(out.stdout).toContain("ok   cold GET matches the full-file read");
  expect(out.stdout).toContain("ok   truncate: the shorter file is re-read");
  expect(out.stdout).toContain("ok   rotate: the new file replaces the old one");
}, 60000);
