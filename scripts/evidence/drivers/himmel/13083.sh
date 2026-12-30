#!/usr/bin/env bash
# evidence: The release state names an open ticket that waits on one a version move left later, with the chunk (https://bun.sh/docs/cli/run)
# verify: feature
# mutate: scripts/jira/src/release/stranded.ts::edges.push({ blocked, blocker, blocked_at, blocker_at });
# tools: bun
# not-shown: the built jira CLI and the state and drift text lines (the vitest suite covers them, https://vitest.dev/guide/), a real mirror or ledger, and macOS
set -uo pipefail

command -v bun >/dev/null 2>&1 || { echo "EVIDENCE-SETUP no bun"; exit 2; }
[ -f scripts/jira/src/release/engine-core.ts ] || { echo "EVIDENCE-SETUP no release sources"; exit 2; }
. scripts/lib/prim.sh || { echo "EVIDENCE-SETUP no prim.sh"; exit 2; }
work="$(tmpdir)" || { echo "EVIDENCE-SETUP no scratch directory"; exit 2; }
trap 'rm -rf "$work"' EXIT

EV_WORK="$work" bun run - > "$work/out" 2>&1 <<'JS'
import { mkdirSync, writeFileSync } from "node:fs";
import { state } from "./scripts/jira/src/release/release-state.ts";
import { appendChain, contentSha, mintKey, writeSigned } from "./scripts/jira/src/release/ledger.ts";

const dir = `${process.env.EV_WORK}/R1`, mirror = `${process.env.EV_WORK}/mirror`;
mkdirSync(dir, { recursive: true });
mkdirSync(mirror);
const key = mintKey(`${process.env.EV_WORK}/keys/R1.key`);
const decl = { project: "ACME", release: "R1", versions: ["v1", "v2"], current: "v1", mode: "observe" };
writeSigned(`${dir}/release.json`, key, decl);
appendChain(`${dir}/operator.jsonl`, key, { id: "O-R1-0001", kind: "declare", sha: contentSha(decl) });
writeFileSync(`${mirror}/.cursor.json`, JSON.stringify({ lastSync: "2026-10-23T00:00:00Z" }));
for (const [k, v, by] of [["K-1", "v2", []], ["K-2", "v1", ["K-1"]]]) {
  writeFileSync(`${mirror}/${k}.md`, `---\nkey: "${k}"\ntype: "Task"\nstatus: "To Do"\nfixVersions: ["${v}"]\nlinks:\n  blocked_by: ${JSON.stringify(by)}\n---\n`);
}
const ctx = { release: "R1", dir, keyPath: `${process.env.EV_WORK}/keys/R1.key`, mirrorRoot: mirror, env: {}, now: () => new Date() };
for (const e of state(ctx).stranded_blockers ?? []) console.log(`${e.blocked}@${e.blocked_at} waits on ${e.blocker}@${e.blocker_at}, chunk ${e.chunk.join(",")}`);
JS
rc=$?
out="$(cat "$work/out")"
printf '%s\n' "$out"

if [ "$rc" -eq 0 ] && [ "$out" = "K-2@v1 waits on K-1@v2, chunk K-1,K-2" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: the stranded dependency is not listed"
exit 1
