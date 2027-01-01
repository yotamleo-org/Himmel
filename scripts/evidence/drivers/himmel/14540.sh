#!/usr/bin/env bash
# evidence: a session whose text carries a retask token gets a note with [nonce] in its place, both when the end-session hook writes it and after the model rewrite.
# not-shown: a real Claude Code transcript and a real model, which a synthetic transcript and the claude stub stand in for; the backfill writer, which shares the renderer; macOS
# verify: fix
# mutate: scripts/lib/session-note.sh::sed -E 's/R-[0-9a-fA-F]{32}/[nonce]/g'
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
src="$PWD"
hook="$src/scripts/hooks/end-session-wiki.sh"
cd "$src/scripts/hooks/testdata/bin" || exit 2
stub="$PWD/claude-stub.sh"
cd "$src" || exit 2
[ -f "$hook" ] || { echo "setup: hook script absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-14540.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT
repo="$w/repo"
setup_fail() { echo "setup: no fixture repo"; exit 2; }
mkdir -p "$repo" "$w/vault" "$w/h" || setup_fail
git -C "$repo" init -q . || setup_fail

tok="R-$(printf 'aB%.0s' {1..16})"
{
    printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","type":"user","message":{"role":"user","content":"start"}}'
    printf '{"timestamp":"2026-06-17T00:04:00Z","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Sent %s to the child."}]}}\n' "$tok"
} >"$w/t.jsonl"

echo "== the hook writes the note"
printf '{"transcript_path":"%s","cwd":"%s","session_id":"s1","reason":"other","hook_event_name":"SessionEnd"}' "$w/t.jsonl" "$repo" |
    env OSTYPE=linux-gnu OS="" HOME="$w/h" LUNA_VAULT_PATH="$w/vault" OBSIDIAN_API_KEY="" \
        CRYSTALLIZE_CLAUDE_BIN="true" CLAUDE_PROJECT_DIR="$repo" bash "$hook" >/dev/null 2>&1 || fail "the hook failed"
note="$(find "$w/vault" -name '*.md' -print | head -n1)"
[ -f "$note" ] || fail "no note was written"
grep -F 'to the child.' "$note" | sed "s/$tok/TOKEN-STILL-THERE/g"
grep -Fq "$tok" "$note" && fail "the token is in the note"
grep -Fq 'Sent [nonce] to the child.' "$note" || fail "the sentence is missing from the note"

echo "== the model rewrite copies the token back"
export HIMMEL_API_LANE="on" HIMMEL_API_ACCOUNT="A"
export CRYSTALLIZE_BACKEND="claude-api"
command -v gitleaks >/dev/null 2>&1 || export PATH="$src/scripts/hooks/testdata/scanner:$PATH"
env HOME="$w/h" \
    CRYSTALLIZE_CLAUDE_BIN="$stub" CRYSTALLIZE_PID_DIR="$w/pids" \
    STUB_MODE=success STUB_SUMMARY="Rewrote: $tok went to the child." STUB_TRANSCRIPT_DUMP="$w/seen" \
    bash "$src/scripts/luna/crystallize-note.sh" "$note" "$w/t.jsonl" >/dev/null 2>&1 || fail "the rewrite step failed"
grep -Fq "$tok" "$w/seen" && fail "the model was given the token"
grep -Fq '[nonce]' "$w/seen" || fail "the model got no transcript"
echo "the model read a transcript with the token hidden"
grep -F 'Rewrote:' "$note" | sed "s/$tok/TOKEN-STILL-THERE/g"
grep -Fq "$tok" "$note" && fail "the token is in the rewritten note"
grep -Fxq 'Rewrote: [nonce] went to the child.' "$note" || fail "the rewritten summary is missing"
echo "EVIDENCE-CLAIM holds"
