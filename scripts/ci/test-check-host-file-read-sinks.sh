#!/usr/bin/env bash
# scripts/ci/test-check-host-file-read-sinks.sh -- hermetic suite for
# scripts/ci/check-host-file-read-sinks.sh. Each case builds a throwaway git repo
# whose second commit ADDS a fixture, then runs the check over that range.
# Fixtures live in test-check-host-file-read-sinks-fixtures/*.fixture (not *.sh),
# so the check does not scan its own test cases.
#
# Platform guard: POSIX bash 3.2+, git.
# shellcheck disable=SC2015 # ok/bad never fail
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=/dev/null
. "$ROOT/scripts/lib/portable-timeout.sh"
CHECK="$ROOT/scripts/ci/check-host-file-read-sinks.sh"
FIX="$ROOT/scripts/ci/test-check-host-file-read-sinks-fixtures"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

SCRATCH="$(mktemp -d)" || { echo "FAIL - cannot allocate scratch dir" >&2; exit 1; }
: "${SCRATCH:?}"
trap 'rm -rf "$SCRATCH"' EXIT

if [ ! -f "$CHECK" ]; then
  bad "scripts/ci/check-host-file-read-sinks.sh does not exist"
  echo "$fails failed" >&2
  exit 1
fi

n=0
case_repo() {
  n=$((n + 1))
  local d="$SCRATCH/r$n"
  {
    mkdir -p "$d" && cd "$d" &&
    git init -q . && git config user.email t@t && git config user.name t && git config commit.gpgsign false &&
    cp "$FIX/$1.fixture" launch.sh &&
    git add launch.sh && git commit -q -m base &&
    cp "$FIX/$2.fixture" launch.sh &&
    git add launch.sh && git commit -q -m change
  } || { echo "FAIL - fixture repo setup failed ($1, $2)" >&2; exit 1; }
}

run_check() { OUT="$(timeout 10 bash "$CHECK" --range HEAD~1 2>&1)"; RC=$?; }

case_repo base flag-argv-cat
run_check
[ "$RC" -eq 1 ] && ok "cat \"\$1\" is flagged" || bad "cat \"\$1\" not flagged (rc=$RC): $OUT"
case "$OUT" in *"launch.sh:3"*) ok "report names file:line" ;; *) bad "no file:line in: $OUT" ;; esac

case_repo base flag-input-redirect
run_check
[ "$RC" -eq 1 ] && ok "< \"\${1:-}\" redirect is flagged" || bad "redirect from \${1:-} not flagged (rc=$RC): $OUT"

case_repo base flag-env-source
run_check
[ "$RC" -eq 1 ] && ok "source of an env-var path is flagged" || bad "source \$CONFIG_FILE not flagged (rc=$RC): $OUT"

case_repo base flag-shifted-var
run_check
[ "$RC" -eq 1 ] && ok "path laundered through a variable assigned from \$1 is flagged" || bad "laundered path not flagged (rc=$RC): $OUT"

case_repo base flag-at
run_check
[ "$RC" -eq 1 ] && ok "head \"\$@\" is flagged" || bad "head \"\$@\" not flagged (rc=$RC): $OUT"

case_repo base flag-double-dash
run_check
[ "$RC" -eq 1 ] && ok "cat -- \"\$1\" is flagged" || bad "-- terminator not flagged (rc=$RC): $OUT"

case_repo base flag-multi-export-argv
run_check
[ "$RC" -eq 1 ] && ok "a later name on a multi-assignment line, assigned from \$1, is flagged" || bad "multi-export argv path not flagged (rc=$RC): $OUT"

case_repo base flag-mktemp-reassigned
run_check
[ "$RC" -eq 1 ] && ok "a mktemp variable reassigned from \$1 is flagged" || bad "reassigned mktemp var not flagged (rc=$RC): $OUT"

case_repo base flag-mktemp-substring
run_check
[ "$RC" -eq 1 ] && ok "the word mktemp inside an argv-built path is flagged" || bad "mktemp substring cleared the taint (rc=$RC): $OUT"

case_repo base flag-mktemp-suffix
run_check
[ "$RC" -eq 1 ] && ok "an argv suffix after a mktemp substitution is flagged" || bad "mktemp-rooted argv suffix cleared the taint (rc=$RC): $OUT"

case_repo base flag-mktemp-space-suffix
run_check
[ "$RC" -eq 1 ] && ok "an argv word after a mktemp substitution inside the same quotes is flagged" || bad "mktemp then quoted argv word cleared the taint (rc=$RC): $OUT"

case_repo base flag-mktemp-wrapper
run_check
[ "$RC" -eq 1 ] && ok "a command whose name only starts with mktemp is flagged" || bad "mktemp_wrapper cleared the taint (rc=$RC): $OUT"

case_repo base flag-mktemp-env-prefix
run_check
[ "$RC" -eq 1 ] && ok "a command-scoped mktemp assignment does not clear a tainted name" || bad "env-prefix mktemp cleared the taint (rc=$RC): $OUT"

case_repo base flag-head-name-repeat
run_check
[ "$RC" -eq 1 ] && ok "the line-head name reassigned from argv later on the same line is flagged" || bad "repeated head name hid the taint (rc=$RC): $OUT"

case_repo base flag-comment-assign
run_check
[ "$RC" -eq 1 ] && ok "NAME= in a comment does not count as an assignment" || bad "header comment NAME= hid the read (rc=$RC): $OUT"

case_repo base flag-quoted-usage-assign
run_check
[ "$RC" -eq 1 ] && ok "NAME= inside a quoted usage string does not count as an assignment" || bad "quoted NAME= hid the read (rc=$RC): $OUT"

case_repo base flag-mktemp-trailing-assign
run_check
[ "$RC" -eq 1 ] && ok "a mktemp assignment followed by a command with its own NAME= does not clear taint" || bad "trailing NAME= made the mktemp assignment look lasting (rc=$RC): $OUT"

case_repo base flag-quoted-assign-argv
run_check
[ "$RC" -eq 1 ] && ok "assignment-shaped text inside a quoted value does not hide argv" || bad "quoted NAME=\$1 hid the taint (rc=$RC): $OUT"

case_repo base flag-trailing-comment-assign
run_check
[ "$RC" -eq 1 ] && ok "NAME= in a trailing comment does not count as an assignment" || bad "trailing comment NAME= hid the read (rc=$RC): $OUT"

case_repo base flag-heredoc-usage-assign
run_check
[ "$RC" -eq 1 ] && ok "NAME= in a heredoc usage line does not count as an assignment" || bad "heredoc NAME= hid the read (rc=$RC): $OUT"

case_repo base flag-multiline-usage-assign
run_check
[ "$RC" -eq 1 ] && ok "NAME= in a multi-line quoted usage string does not count as an assignment" || bad "multi-line quoted NAME= hid the read (rc=$RC): $OUT"

case_repo base flag-arg-assign
run_check
[ "$RC" -eq 1 ] && ok "a NAME=value command argument is not an assignment" || bad "argument NAME=value hid the read (rc=$RC): $OUT"

case_repo base flag-env-prefix-stub
run_check
[ "$RC" -eq 1 ] && ok "the PR 3461 stub line (assignment as a run argument) is flagged and needs a read-sink-ok marker" || bad "run-argument assignment hid the read (rc=$RC): $OUT"

case_repo base pass-tempdir-multi-export
run_check
[ "$RC" -eq 0 ] && ok "a name assigned second on an export line is assigned" || bad "multi-export temp read flagged (rc=$RC): $OUT"

case_repo base pass-head-forms
run_check
[ "$RC" -eq 0 ] && ok "a line-head command prefix and a declare/typeset list count as assigned" || bad "line-head assignment forms flagged (rc=$RC): $OUT"

case_repo base pass-local-later-lowercase
run_check
[ "$RC" -eq 0 ] && ok "a later lowercase name on a local list is not tainted by argv (taint reach unchanged from main)" || bad "later lowercase local name newly flagged (rc=$RC): $OUT"

case_repo base pass-nonleading-argv-assign
run_check
[ "$RC" -eq 0 ] && ok "taint still starts only from an assignment at the head of a line" || bad "non-leading argv assignment newly flagged (rc=$RC): $OUT"

case_repo base pass-mktemp-argv
run_check
[ "$RC" -eq 0 ] && ok "a mktemp result is test-owned even when its template is argv" || bad "mktemp result flagged (rc=$RC): $OUT"

case_repo base pass-allowlist
run_check
[ "$RC" -eq 0 ] && ok "a realpath prefix check on the next lines passes" || bad "allowlisted read flagged (rc=$RC): $OUT"

case_repo base pass-escape
run_check
[ "$RC" -eq 0 ] && ok "the read-sink-ok escape comment passes" || bad "escaped read flagged (rc=$RC): $OUT"

case_repo base pass-literal
run_check
[ "$RC" -eq 0 ] && ok "literal and script-relative paths pass" || bad "literal path flagged (rc=$RC): $OUT"

case_repo base pass-clean
run_check
[ "$RC" -eq 0 ] && ok "a clean diff passes" || bad "clean diff flagged (rc=$RC): $OUT"

case_repo pass-preexisting.base pass-preexisting
run_check
[ "$RC" -eq 0 ] && ok "a pre-existing sink is not re-flagged" || bad "pre-existing sink flagged (rc=$RC): $OUT"

n=$((n + 1))
{
  mkdir -p "$SCRATCH/r$n/old" && cd "$SCRATCH/r$n" &&
  git init -q . && git config user.email t@t && git config user.name t && git config commit.gpgsign false &&
  cp "$FIX/flag-renamed.base.fixture" old/launch.sh &&
  git add old && git commit -q -m base &&
  mkdir new && git mv old/launch.sh new/launch.sh &&
  cp "$FIX/flag-renamed.fixture" new/launch.sh &&
  git add new && git commit -q -m move
} || { echo "FAIL - fixture repo setup failed (flag-renamed)" >&2; exit 1; }
run_check
case "$RC:$OUT" in
  1:*"new/launch.sh:3"*) case "$OUT" in *"new/launch.sh:2"*) bad "a moved file's old sink is re-flagged: $OUT" ;; *) ok "a moved file reports only the line the move added" ;; esac ;;
  *) bad "the line added in a move is not flagged (rc=$RC): $OUT" ;;
esac

case_repo base pass-length-control
run_check
[ "$RC" -eq 0 ] && ok "a C-style loop bounded by a plain variable passes" || bad "length-loop control rc=$RC: $OUT"

for f in nameless-length-loop nameless-indirect-redirect nameless-indirect-cat; do
  case_repo base "$f"
  run_check
  [ "$RC" -ne 124 ] && ok "$f terminates" || bad "$f hung (timeout 10)"
done
case_repo base nameless-length-loop
run_check
[ "$RC" -eq 0 ] && ok "a loop bounded by a length expansion passes" || bad "length-expansion loop rc=$RC: $OUT"

OUT="$(timeout 10 bash "$CHECK" --range no-such-ref 2>&1)"; RC=$?
[ "$RC" -ne 0 ] && ok "an unresolvable base fails closed" || bad "unresolvable base passed"

hook="$(awk '$1 == "-" && $2 == "id:" { on = ($3 == "host-file-read-sinks-push") } NF == 0 { on = 0 } on' "$ROOT/scripts/hooks/fixtures/former-commit-checks.yaml")"
entry="$(sed -n 's/^ *entry: //p' <<< "$hook")"
case "$hook" in
  *"always_run: true"*"stages: [pre-push]"*) ok "the pre-push hook always runs" ;;
  *) bad "no always_run pre-push hook host-file-read-sinks-push: $hook" ;;
esac
push_hook() {
  case_repo base "$1"
  {
    mkdir -p scripts/ci && cp "$CHECK" scripts/ci/ &&
    git update-ref refs/remotes/origin/main HEAD~1
  } || { echo "FAIL - push repo setup failed ($1)" >&2; exit 1; }
  if [ -z "$entry" ]; then OUT="no hook entry"; RC=127; return; fi
  OUT="$(timeout 10 bash -c "$entry" 2>&1)"; RC=$?
}
push_hook flag-argv-cat
case "$RC:$OUT" in
  1:*"launch.sh:3"*) ok "pre-push refuses an unannotated read sink" ;;
  *) bad "pre-push let the sink through (rc=$RC): $OUT" ;;
esac
push_hook pass-length-control
[ "$RC" -eq 0 ] && ok "pre-push passes a branch that adds no sink" || bad "clean push refused (rc=$RC): $OUT"

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed" >&2
exit 1
