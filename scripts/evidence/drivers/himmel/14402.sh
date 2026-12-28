#!/usr/bin/env bash
# evidence: In opt-in mode a session started in a subfolder of a listed project is captured and obeys that project's veto, a ~/ line works, and a switch kept in himmel.conf alone leaves unlisted projects out.
# not-shown: a live Claude Code session end, which the sandbox has no model to run, and the interactive setup command (https://code.claude.com/docs/en/hooks)
# verify: fix
# mutate: scripts/hooks/end-session-wiki.sh::min_by(length)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/hooks/end-session-wiki.sh ] || fail "no end-session-wiki hook at this ref"
for dep in jq git; do command -v "$dep" >/dev/null 2>&1 || fail "$dep is not on PATH"; done
hook="$PWD/scripts/hooks/end-session-wiki.sh"

w="$(mktemp -d "${TMPDIR:?}/ev-14402.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","message":{"role":"assistant","content":[{"type":"text","text":"line one\nline two"}]}}' >"$w/transcript.jsonl"

notes=""
session() {
    local name="$1" mode="$2" list="$3" cfg="$4" folder="$5" s="$w/$1" start="" payload=""
    start="$s/fixture-user/$folder"
    mkdir -p "$s/vault" "$start" "$s/fixture-user/proj/.claude" "$s/fixture-user/.claude" "$s/conf"
    case "$list" in
        absolute) jq -cn --arg p "$s/fixture-user/proj" '{opt_in:[$p]}' >"$s/fixture-user/.claude/luna-vaults.json" ;;
        tilde) printf '%s\n' '{"opt_in":["~/proj"]}' >"$s/fixture-user/.claude/luna-vaults.json" ;;
    esac
    [ "$cfg" = "-" ] || printf '%s\n' "$cfg" >"$s/fixture-user/proj/.claude/end-session-wiki.json"
    [ "$mode" != "-" ] || printf 'CLAUDE_END_SESSION_WIKI=opt-in\n' >"$s/conf/himmel.conf"
    payload="$(jq -cn --arg t "$w/transcript.jsonl" --arg c "$start" --arg i "$name" '{transcript_path:$t,cwd:$c,session_id:$i,reason:"other",hook_event_name:"SessionEnd"}')"
    if [ "$mode" = "-" ]; then
        printf '%s' "$payload" | env -u CLAUDE_END_SESSION_WIKI HIMMEL_CONFIG_DIR="$s/conf" OSTYPE=linux-gnu OS="" HOME="$s/fixture-user" LUNA_VAULT_PATH="$s/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$start" bash "$hook"
    else
        printf '%s' "$payload" | env HIMMEL_CONFIG_DIR="$s/conf" CLAUDE_END_SESSION_WIKI="$mode" OSTYPE=linux-gnu OS="" HOME="$s/fixture-user" LUNA_VAULT_PATH="$s/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$start" bash "$hook"
    fi
    rc=$?
    notes="$(find "$s/vault" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
}

bad=""
expect() {
    echo "$1 -> $notes note(s), exit $rc (expected $2, exit 0)"
    [ "$notes" = "$2" ] && [ "$rc" = 0 ] || bad="$bad [$1]"
}

session sub opt-in absolute - proj/sub && expect "started in a subfolder of a listed project" 1
session veto opt-in absolute '{"enabled":false}' proj/sub && expect "subfolder start, project veto" 0
session tilde opt-in tilde - proj && expect "listed with a ~/ line" 1
session neighbour opt-in absolute - proj-copy && expect "folder with the same beginning" 0
session conf-unlisted - - - proj && expect "opt-in kept in himmel.conf only, unlisted project" 0
session conf-listed - absolute - proj && expect "opt-in kept in himmel.conf only, listed project" 1

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
