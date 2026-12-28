#!/usr/bin/env bash
# evidence: The end-session hook writes a Codex session's shell command into its note with this machine's jq, and a record the command reader cannot read is reported once.
# verify: fix
# not-shown: a real Codex session (https://developers.openai.com/codex); that jq 1.7 refused the old expression shows only where jq 1.7 is installed, the version is printed
# mutate: scripts/lib/session-transcript.sh::) as $quoted
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13665.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/vault" "$w/proj" || fail "no scratch folders"

{
    printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","type":"session_meta","payload":{"id":"made-up","timestamp":"2026-06-17T00:00:00Z","originator":"codex_cli_rs"}}'
    printf '%s\n' '{"timestamp":"2026-06-17T00:00:01Z","type":"response_item","payload":{"type":"custom_tool_call","name":"exec","input":"const r = await tools.exec_command({cmd:\"git status --short\"});","call_id":"c1"}}'
    printf '%s\n' '{"timestamp":"2026-06-17T00:00:02Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Made-up reply."}],"phase":"final_answer"}}'
} > "$w/session.jsonl"

jq --version
echo "1. end the made-up session and read its note"
printf '{"transcript_path":"%s","cwd":"%s","session_id":"s1","reason":"other","hook_event_name":"Stop"}' "$w/session.jsonl" "$w/proj" |
    env OSTYPE=linux-gnu OS="" HOME="$w/home" LUNA_VAULT_PATH="$w/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$w/proj" \
        bash "$repo/scripts/hooks/end-session-wiki.sh" > "$w/hook.out" 2>&1
note="$(find "$w/vault" -name '*.md' -print | head -n 1)"
[ -f "$note" ] || fail "no note was written"
grep -Fq 'Made-up reply.' "$note" || fail "the note lacks the reply"
grep -Fxq 'git status --short' "$note" || fail "the note lacks the shell command"
echo "   the note holds the command: git status --short"

echo "2. add two records that the command reader cannot read"
printf '{"type":"response_item","payload":"made-up text"}\n%.0s' 1 2 >> "$w/session.jsonl"
said="$(. "$repo/scripts/lib/session-transcript.sh"; parse_session_transcript "$w/session.jsonl" 2>&1 >/dev/null)"
count="$(grep -c '^session-transcript: Codex command extraction: ' <<< "$said")"
echo "   messages about it: $count"
[ "$count" -eq 1 ] || fail "the failed extraction was not reported exactly once"
echo "EVIDENCE-CLAIM holds"
