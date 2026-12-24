#!/usr/bin/env bash
# evidence: With CLAUDE_END_SESSION_WIKI=opt-in a session is captured only from a repo whose config sets "enabled": true, into that repo's configured vault; a repo with no config is not captured, unset still captures everywhere and 0 still captures nothing.
# not-shown: a live Claude Code session end, which the sandbox has no model to run, and the interactive setup command (https://code.claude.com/docs/en/hooks)
# verify: feature
# mutate: scripts/hooks/end-session-wiki.sh::if [ "$OPT_IN_MODE" = "1" ] && [ "$CFG_OPTED_IN" != "true" ]; then::+3
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/hooks/end-session-wiki.sh ] || fail "no end-session-wiki hook at this ref"
for dep in jq curl git; do command -v "$dep" >/dev/null 2>&1 || fail "$dep is not on PATH"; done
hook="$PWD/scripts/hooks/end-session-wiki.sh"

w="$(mktemp -d "${TMPDIR:?}/ev-12575.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","message":{"role":"assistant","content":[{"type":"text","text":"line one\nline two"}]}}' >"$w/transcript.jsonl"

notes=""
session() {
    local mode="$2" cfg="$3" s="$w/$1" payload=""
    mkdir -p "$s/vault" "$s/proj/.claude" "$s/home" "$s/other"
    [ "$cfg" = "-" ] || printf '%s\n' "$cfg" >"$s/proj/.claude/end-session-wiki.json"
    payload="$(jq -cn --arg t "$w/transcript.jsonl" --arg c "$s/proj" '{transcript_path:$t,cwd:$c,session_id:"ev",reason:"other",hook_event_name:"SessionEnd"}')"
    if [ "$mode" = "-" ]; then
        printf '%s' "$payload" | env -u CLAUDE_END_SESSION_WIKI OSTYPE=linux-gnu OS="" HOME="$s/home" LUNA_VAULT_PATH="$s/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$s/proj" bash "$hook"
    else
        printf '%s' "$payload" | env CLAUDE_END_SESSION_WIKI="$mode" OSTYPE=linux-gnu OS="" HOME="$s/home" LUNA_VAULT_PATH="$s/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$s/proj" bash "$hook"
    fi
    notes="$(find "$s/vault" "$s/other" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
}

bad=""
expect() {
    echo "$1 -> $notes note(s) (expected $2)"
    [ "$notes" = "$2" ] || bad="$bad [$1]"
}

session unset - - && expect "unset, repo without config" 1
session off 0 '{"enabled":true}' && expect "0, repo with enabled:true" 0
session optin-none opt-in - && expect "opt-in, repo without config" 0
session optin-key opt-in '{"dry_run":false}' && expect "opt-in, config without an enabled key" 0
session optin-on opt-in '{"enabled":true}' && expect "opt-in, repo with enabled:true" 1
session optin-vault opt-in "{\"enabled\":true,\"vault_path\":\"$w/optin-vault/other\"}" && expect "opt-in, enabled:true with its own vault_path" 1
[ -n "$(find "$w/optin-vault/other" -type f -name '*.md' 2>/dev/null | head -1)" ] || bad="$bad [the opted-in note did not land in the repo's vault_path]"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
