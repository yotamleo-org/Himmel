#!/usr/bin/env bash
# evidence: Of five made-up recorded sessions, session_pick.py names only the plain one to a count that puts out numbers. The one with a mark, the one from a worktree with the private marker, the one from another folder and the one from the main checkout stay out and are counted, and without the folder of marks no session is named at all.
# verify: feature
# mutate: scripts/lib/session_pick.py::left['folders'][reason] += 1
set -uo pipefail
for variable in "${!GIT_@}"; do unset "$variable"; done
export GIT_CONFIG_NOSYSTEM=1
# not-shown: The real records and lists of a station; the made-up files hold no conversation (https://docs.claude.com/en/docs/claude-code is not run).

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

base="$(mktemp -d "$HOME/ev13646.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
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
in_main worktree add -q --detach "$trees/private" || setup_error worktree
: > "$trees/private/.salus"

session() {
    local top
    top="$records/$(printf '%s' "$1" | LC_ALL=C tr -c 'A-Za-z0-9' '-')"
    mkdir -p "$top" && echo '{}' > "$top/$2.jsonl"
}
id() { printf '0000000%s-0000-4000-8000-000000000000' "$1"; }
session "$trees/plain" "$(id 1)" || setup_error session
session "$trees/plain" "$(id 2)" || setup_error session
session "$trees/private" "$(id 3)" || setup_error session
session "$base/elsewhere" "$(id 4)" || setup_error session
session "$main" "$(id 5)" || setup_error session
: > "$marks/$(id 2)"

pick() { env -u CLAUDE_GLM_CONFIG_DIR -u HIMMEL_LEAK_DENYLIST HOME="$home" python3 -I scripts/lib/session_pick.py --use numbers --from 2026-11-30 --to 2099-12-31 \
    --records "$records" --main "$main" --worktrees "$trees" --marks "$marks" --tickets "$base/tickets" "$@"; }
report="$(pick --files "$base/list")"; rc=$?
printf '%s\n' "$report"
[ "$rc" = 0 ] || fail "the command ended with $rc"
case "$report" in *"unclear date: 0"*) ;; *) setup_error "the file system keeps no date of making" ;; esac
[ "$(sed 's|.*/||' "$base/list")" = "$(id 1).jsonl" ] || fail "the list does not name exactly the plain session"
case "$report" in *"marked as private: 1"*) ;; *) fail "the marked session is not counted" ;; esac
case "$report" in *"folders left out, only their file names were read: 3"*) ;; *) fail "the three folders are not counted" ;; esac
mv "$marks" "$marks-moved" || setup_error marks
report="$(pick --files "$base/second" 2>/dev/null)"; rc=$?
if [ "$rc" != 2 ] || [ -n "$report" ] || [ -e "$base/second" ]; then fail "without the marks it does not stop"; fi
bash -n scripts/lib/test-session-pick.sh || fail "the script's test starter does not parse"
out="$(python3 -B scripts/lib/test-session-pick.py Folders 2>&1)" || { printf '%s\n' "$out"; fail "the script's folder tests are red"; }
echo "EVIDENCE-CLAIM holds"
