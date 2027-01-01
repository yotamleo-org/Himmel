#!/usr/bin/env bash
# evidence: Session capture in opt-in mode follows the user's project list, honors a project veto and writes to the configured vault. Unset captures by default and 0 disables capture.
# not-shown: a live Claude Code session end, which the sandbox has no model to run, and the interactive setup command (https://code.claude.com/docs/en/hooks)
# verify: feature
# mutate: scripts/hooks/end-session-wiki.sh::skipped: opt-in mode, project not selected::+2
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/hooks/end-session-wiki.sh ] || fail "no end-session-wiki hook at this ref"
for dep in jq git; do command -v "$dep" >/dev/null 2>&1 || fail "$dep is not on PATH"; done
hook="$PWD/scripts/hooks/end-session-wiki.sh"

w="$(mktemp -d "${TMPDIR:?}/ev-12575.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","message":{"role":"assistant","content":[{"type":"text","text":"line one\nline two"}]}}' >"$w/transcript.jsonl"

notes=""
session() {
    local mode="$2" cfg="$3" s="$w/$1" payload=""
    mkdir -p "$s/vault" "$s/proj/.claude" "$s/fixture-user/.claude" "$s/other"
    case "$4" in
        chosen) jq -cn --arg p "$(cd "$s/proj" && pwd -P)" --arg o "$s/other" '{opt_in:[$p],vaults:{own:$o}}' >"$s/fixture-user/.claude/luna-vaults.json" ;;
        broken) printf '{' >"$s/fixture-user/.claude/luna-vaults.json" ;;
    esac
    [ "$cfg" = "-" ] || printf '%s\n' "$cfg" >"$s/proj/.claude/end-session-wiki.json"
    payload="$(jq -cn --arg t "$w/transcript.jsonl" --arg c "$s/proj" '{transcript_path:$t,cwd:$c,session_id:"ev",reason:"other",hook_event_name:"SessionEnd"}')"
    if [ "$mode" = "-" ]; then
        printf '%s' "$payload" | env -u CLAUDE_END_SESSION_WIKI OSTYPE=linux-gnu OS="" HOME="$s/fixture-user" LUNA_VAULT_PATH="$s/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$s/proj" bash "$hook"
    else
        printf '%s' "$payload" | env CLAUDE_END_SESSION_WIKI="$mode" OSTYPE=linux-gnu OS="" HOME="$s/fixture-user" LUNA_VAULT_PATH="$s/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$s/proj" bash "$hook"
    fi
    notes="$(find "$s/vault" "$s/other" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
}

bad=""
expect() {
    echo "$1 -> $notes note(s) (expected $2)"
    [ "$notes" = "$2" ] || bad="$bad [$1]"
}

session unset - - absent && expect "unset, no list" 1
session off 0 '{"enabled":true}' chosen && expect "0, chosen project" 0
session optin-none opt-in '{"enabled":true}' absent && expect "opt-in, unlisted project" 0
session optin-broken opt-in - broken && expect "opt-in, broken list" 0
session optin-veto opt-in '{"enabled":false}' chosen && expect "opt-in, project veto" 0
session optin-vault opt-in "{\"vault_path\":\"$w/optin-vault/other\"}" chosen && expect "opt-in, chosen project with its own vault" 1
[ -n "$(find "$w/optin-vault/other" -type f -name '*.md' 2>/dev/null | head -1)" ] || bad="$bad [the opted-in note did not land in the repo's vault_path]"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
