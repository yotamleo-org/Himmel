#!/usr/bin/env bash
# evidence: the end-session hook writes a note whose Summary is the final turn and whose Files Touched is the session's own edits and commit, and no note for a content-free session on a dirty checkout.
# not-shown: a real Claude Code transcript or session note, which synthetic ones stand in for; Codex and Antigravity sessions; macOS
# mutate: scripts/lib/session-note.sh::local summary="" summary_src="${FINAL_TURN:-}"
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
hook="$PWD/scripts/hooks/end-session-wiki.sh"
[ -f "$hook" ] || { echo "setup: hook script absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-12844.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT

section() { awk -v h="## $2" '$0==h{f=1;next} f&&/^## /{exit} f&&NF{print}' "$1"; }

mkrepo() {
    local repo="$1"
    mkdir -p "$repo" "$w/vault" "$w/home" || return 1
    (
        cd "$repo" && git init -q . &&
            printf 'a0\n' >a.txt && printf 'u0\n' >unrelated.txt && git add . &&
            GIT_AUTHOR_DATE=2026-01-01T00:00:00Z GIT_COMMITTER_DATE=2026-01-01T00:00:00Z \
                git -c user.name=t -c user.email=t commit -q -m "chore: before the session"
    )
}

run_hook() {
    printf '{"transcript_path":"%s","cwd":"%s","session_id":"%s","reason":"other","hook_event_name":"SessionEnd"}' "$1" "$2" "$3" |
        env OSTYPE=linux-gnu OS="" HOME="$w/home" LUNA_VAULT_PATH="$w/vault" OBSIDIAN_API_KEY="" \
            CLAUDE_PROJECT_DIR="$2" bash "$hook" >/dev/null 2>&1
}

echo "== session: several turns, two edits, one commit, an unrelated dirty file"
repo="$w/repo"
mkrepo "$repo" || { echo "setup: no fixture repo"; exit 2; }
printf 'a1\n' >"$repo/a.txt"
printf 'b1\n' >"$repo/b.txt"
(cd "$repo" && git add a.txt b.txt && git -c user.name=t -c user.email=t commit -q -m "feat: the session commit")
printf 'u1\n' >"$repo/unrelated.txt"
{
    printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","type":"user","message":{"role":"user","content":"start"}}'
    printf '%s\n' '{"timestamp":"2026-06-17T00:01:00Z","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"First turn boilerplate: I will look at the code."}]}}'
    printf '{"timestamp":"2026-06-17T00:02:00Z","type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","input":{"file_path":"%s/a.txt","old_string":"a0","new_string":"a1"}},{"type":"tool_use","name":"Write","input":{"file_path":"%s/b.txt","content":"b1"}}]}}\n' "$repo" "$repo"
    printf '%s\n' '{"timestamp":"2026-06-17T00:04:00Z","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Final result: blocked on the vault lock.\nNothing was merged."}]}}'
} >"$w/t1.jsonl"
run_hook "$w/t1.jsonl" "$repo" s1
note="$(find "$w/vault" -name '*.md' -print | head -n1)"
[ -f "$note" ] || fail "no note was written"
echo "-- Summary"; section "$note" Summary
echo "-- Files Touched"; section "$note" "Files Touched"
[ "$(section "$note" Summary)" = "$(printf 'Final result: blocked on the vault lock.\nNothing was merged.')" ] || fail "the Summary is not the start of the final turn"
files="$(section "$note" "Files Touched")"
printf '%s\n' "$files" | grep -Fxq -- "- \`a.txt\`" || fail "a.txt is not listed"
printf '%s\n' "$files" | grep -Fxq -- "- \`b.txt\`" || fail "b.txt is not listed"
printf '%s\n' "$files" | grep -Fq 'feat: the session commit' || fail "the session commit is not listed"
printf '%s\n' "$files" | grep -Fq 'unrelated' && fail "an unrelated dirty file is listed"

echo "== session: no assistant content, dirty checkout"
rm -rf "$w/vault" && mkdir -p "$w/vault"
printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","type":"user","message":{"role":"user","content":"start"}}' >"$w/t2.jsonl"
run_hook "$w/t2.jsonl" "$repo" s2
count="$(find "$w/vault" -name '*.md' -print | wc -l | tr -d ' ')"
echo "notes written: $count"
[ "$count" = 0 ] || fail "a content-free session on a dirty checkout wrote a note"
grep -Rqs 'skipped: husk (no content)' "$w/home" || fail "the hook did not skip the content-free session as a husk"
echo "EVIDENCE-CLAIM holds"
