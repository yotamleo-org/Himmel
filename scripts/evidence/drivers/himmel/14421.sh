#!/usr/bin/env bash
# evidence: from a made-up hook run log and transcript, guard-replay.mjs builds a corpus that holds the refused call, leaves out the calls that carry a key or a user and password, and prints a weekly table that warns about a guard over its ceiling, while the weekly job reads as not armed.
# verify: feature
# mutate: scripts/eval/guard-replay.mjs::if (rate > ceiling) over++;
# not-shown: the replay of a corpus through the old and new copy of a guard, which needs its own nested sandbox
# not-shown: the scheduled weekly run, which is not armed by this change
# not-shown: real commands of any computer, every row here is made up
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tool="$PWD/scripts/eval/guard-replay.mjs"
[ -f "$tool" ] || fail "no replay program at this ref"

scratch="$(mktemp -d "${TMPDIR:?}/ev-14421.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$scratch"' EXIT
W="$(cd "$scratch" && pwd -P)"
export HOME="$W/home"
export GIT_CONFIG_NOSYSTEM=1
unset HIMMEL_REPO CLAUDE_CONFIG_DIR RUN_HOOK_CHAIN_RUN_LOG RUN_HOOK_CHAIN_SKIP_LOG

git init -q -b main "$W/repo" || fail "no made-up repository"
git -C "$W/repo" -c user.name=made-up -c user.email=made-up@invalid commit -q --allow-empty -m seed || fail "no seed commit"

W="$W" node -e '
const fs = require("node:fs");
const W = process.env.W, repo = W + "/repo";
const pair = "some" + "one:made" + "up";
const calls = [
  ["t1", "deny", "echo forbidden-word"],
  ["t2", "deny", "echo forbidden-word " + "sk-" + "ant-" + "a".repeat(30)],
  ["t3", "deny", "curl -u " + pair + " https://example.invalid"],
  ["t4", "allow", "ls made-up-dir"],
];
fs.mkdirSync(W + "/claude/projects/p", { recursive: true });
fs.writeFileSync(W + "/runs.jsonl", calls.map(([id, outcome]) => JSON.stringify({ ts: "2026-12-20T10:00:00.000Z", v: 1, origin: "production", event: "PreToolUse",
  session: "s1", callId: id, tool: "Bash", members: [{ member: "word-guard.sh", outcome }] })).join("\n") + "\n");
fs.writeFileSync(W + "/claude/projects/p/s1.jsonl", calls.map(([id, , command]) => JSON.stringify({ cwd: repo,
  message: { content: [{ type: "tool_use", id, name: "Bash", input: { command } }] } })).join("\n") + "\n");
' || fail "no made-up rows"

echo "== build: three refused calls and one allowed call, all made up =="
built="$(node "$tool" build --repo "$W/repo" --claude-dir "$W/claude" --log "$W/runs.jsonl" --now 2026-12-21T00:00:00Z --out "$W/corpus" 2>&1)" || fail "build failed"
printf '%s\n' "${built//$W/W}"

echo "== the commands the corpus holds =="
for name in word-guard.sh allowed; do
    W="$W" N="$name" node -e 'for (const l of require("node:fs").readFileSync(process.env.W + "/corpus/" + process.env.N + ".jsonl", "utf8").split("\n").filter(Boolean)) console.log("  " + process.env.N + ": " + JSON.parse(l).tool_input.command)' || fail "corpus not readable"
done

grep -q "left out for secrets 2" <<<"$built" || fail "the two calls with a key or a password were not left out"
grep -rq -e made-up-dir "$W/corpus" || fail "the allowed call is missing"
if grep -rqE 'sk-ant-|someone:' "$W/corpus"; then fail "a key or a password was copied"; fi

echo "== weekly table =="
table="$(node "$tool" weekly --repo "$W/repo" --log "$W/runs.jsonl" --now 2026-12-21T00:00:00Z 2>&1)" || fail "weekly failed"
printf '%s\n' "$table"
grep -q "1 guards are over their ceiling" <<<"$table" || fail "no warning for a guard over its ceiling"

echo "== weekly job, asked against an empty made-up crontab =="
printf '%s\n' '#!/bin/sh' 'exit 0' >"$W/tab-tool"
chmod +x "$W/tab-tool"
state="$(GUARDREF_CRONTAB="$W/tab-tool" bash scripts/eval/guard-refusals-cadence.sh status 2>&1)" || fail "status failed"
grep -q "^not armed" <<<"$state" || fail "the weekly job reads as armed"
echo "  the weekly job: not armed"

echo "EVIDENCE-CLAIM holds"
