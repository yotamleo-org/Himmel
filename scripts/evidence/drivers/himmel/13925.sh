#!/usr/bin/env bash
# evidence: Of three made-up recorded sessions of a plain worktree, session_pick.py names only the one that has records nowhere else. The two that a left-out folder names too, one by a record and one by a compressed copy, stay out and are counted. A command that names a file under a .salus folder without a leading slash marks the session, and one on a plain file does not.
# verify: feature
# mutate: scripts/hooks/phi-read-mark.sh::local root="$cwd" rest="$1" p f
set -uo pipefail
for variable in "${!GIT_@}"; do unset "$variable"; done
export GIT_CONFIG_NOSYSTEM=1
# not-shown: The real records and lists of a station; the made-up files hold no conversation (https://docs.claude.com/en/docs/claude-code is not run). The mark is shown on the hook's JSON alone, without a live agent session (https://docs.claude.com/en/docs/claude-code/hooks).
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

base="$(mktemp -d "$HOME/ev13925.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf -- "$base"' EXIT
base="$(cd "$base" && pwd -P)" || setup_error path
home="$base/home"
main="$base/project"
trees="$base/trees"
records="$base/records"
marks="$base/marks"
mkdir -p "$home" "$main" "$trees" "$records" "$marks" "$base/tickets" "$home/.claude" || setup_error folders
echo made-up-name > "$home/.claude/himmel-leak-denylist.txt" || setup_error names

in_main() { env HOME="$home" git -C "$main" -c user.name=fixture -c user.email=fixture "$@" >/dev/null 2>&1; }
in_main init -q || setup_error init
in_main commit -q --allow-empty -m start || setup_error commit
in_main worktree add -q --detach "$trees/plain" || setup_error worktree

record() {
    local top
    top="$records/$(printf '%s' "$1" | LC_ALL=C tr -c 'A-Za-z0-9' '-')"
    mkdir -p "$top" && echo '{}' > "$top/$2"
}
id() { printf '0000000%s-0000-4000-8000-000000000000' "$1"; }
for n in 1 2 3; do record "$trees/plain" "$(id "$n").jsonl" || setup_error session; done
record "$base/elsewhere" "$(id 1).jsonl" || setup_error session
record "$base/elsewhere" "$(id 3).jsonl.gz" || setup_error session
: > "$marks/$(id 9)"

report="$(env -u CLAUDE_GLM_CONFIG_DIR -u HIMMEL_LEAK_DENYLIST HOME="$home" python3 -I scripts/lib/session_pick.py --use numbers --from 2026-11-30 --to 2099-12-31 \
    --records "$records" --main "$main" --worktrees "$trees" --marks "$marks" --tickets "$base/tickets" --files "$base/list")"; rc=$?
printf '%s\n' "$report"
[ "$rc" = 0 ] || fail "the command ended with $rc"
case "$report" in *"unclear date: 0"*) ;; *) setup_error "the file system keeps no date of making" ;; esac
[ "$(sed 's|.*/||' "$base/list")" = "$(id 2).jsonl" ] || fail "the list does not name exactly the session that has records nowhere else"
case "$report" in *"also has records in a left-out folder: 2"*) ;; *) fail "the two sessions are not counted" ;; esac

mark_home="$base/mark-home"
work="$base/work"
mkdir -p "$mark_home" "$work/private" "$work/plain" || setup_error folders
: > "$work/private/.salus"
: > "$work/private/note.md"
: > "$work/plain/note.md"

call() {
    jq -cn --arg s "$1" --arg c "$work" --arg x "$2" \
        '{session_id:$s,hook_event_name:"PostToolUse",tool_name:"Bash",cwd:$c,tool_input:{command:$x},tool_response:{}}' |
        env HOME="$mark_home" bash scripts/hooks/phi-read-mark.sh
}
call plain "cat plain/note.md" || fail "the plain call was refused"
call private "cat private/note.md" || fail "the private call was refused"
marked() { [ -n "$(find "$mark_home" -type f -path "*/phi-taint/$1")" ]; }
marked private || fail "a relative path under a salus folder set no mark"
! marked plain || fail "a plain file set a mark"
echo "EVIDENCE-CLAIM holds"
