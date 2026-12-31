#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016
# test-escape-classes.sh — escape-classes.sh: tally deferred-escape tickets by class-<id> label,
# name the top class, report unlabelled tickets as unclassified. Hermetic: the jira CLI is a seam
# command serving fixture rows; real Jira is never touched.
set -u
_TK='ACME-'
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
tool="$repo/scripts/handover/escape-classes.sh"
old_tool="$here/escape-classes.sh"
td="$(mktemp -d "${TMPDIR:-/tmp}/escape-classes.XXXXXX")" || { echo "FAIL - mktemp"; exit 1; }
trap 'rm -rf "$td"' EXIT
fails=0
ok(){ echo "ok - $1"; }
bad(){ echo "FAIL - $1"; fails=$((fails+1)); }
contains(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1: [$2] lacks [$3]" ;; esac; }
lacks(){ case "$2" in *"$3"*) bad "$1: [$2] has [$3]" ;; *) ok "$1" ;; esac; }

[ -f "$tool" ] || { bad "scripts/handover/escape-classes.sh exists"; echo "$fails failed"; exit 1; }
out="$(bash "$tool" --help 2>&1)"; rc=$?
[ "$rc" = 0 ] && ok "new path --help exits 0" || bad "new path --help exits 0: rc=$rc"
contains "new path --help prints usage" "$out" "Usage: escape-classes.sh"

printf '%s\n' '#!/usr/bin/env bash' 'echo "$*" >"$ESC_FIX/args"' 'cat "$ESC_FIX/rows"' >"$td/jira.sh"
export ESC_FIX="$td" ESCAPE_CLASSES_JIRA_CMD="bash '$td/jira.sh'"

printf 'ACME-1\tBug\tDone\ta\tdeferred-escape,class-fail-open\nACME-5\tBug\tDone\tb\tclass-fail-open,deferred-escape\nACME-7\tBug\tDone\tc\tdeferred-escape,class-quoting\nACME-6\tBug\tDone\td\tdeferred-escape\n' >"$td/rows"
out="$(bash "$tool" 2>&1)"; rc=$?
[ "$rc" = 0 ] && ok "exits 0" || bad "exits 0: rc=$rc"
contains "names the top class with its count and tickets" "$out" "top escape class: class-fail-open (2: ${_TK}1, ${_TK}5)"
contains "tallies the other class" "$out" "class-quoting 1"
contains "reports the unlabelled ticket as unclassified" "$out" "unclassified: 1 (${_TK}6)"
lacks "never assigns the unlabelled ticket a class" "$out" "class-fail-open (3"
contains "queries the deferred-escape label" "$(cat "$td/args")" "labels = deferred-escape"
contains "requests the labels column" "$(cat "$td/args")" "--labels"

printf 'ACME-2\tBug\tDone\ta\tdeferred-escape\n' >"$td/rows"
out="$(bash "$tool" 2>&1)"
contains "only unclassified tickets: no top class" "$out" "top escape class: none"
contains "only unclassified tickets: still reported" "$out" "unclassified: 1 (${_TK}2)"

printf 'ACME-3\tBug\tDone\ta\tdeferred-escape,class-a\nACME-4\tBug\tDone\tb\tdeferred-escape,class-b\n' >"$td/rows"
out="$(bash "$tool" 2>&1)"
contains "a tie is named" "$out" "tied with class-b"

: >"$td/rows"
out="$(bash "$tool" 2>&1)"
contains "no tickets: says so" "$out" "no deferred-escape tickets"

awk 'BEGIN { for (i = 1; i <= 500; i++) printf "HIMMEL-%d\tBug\tDone\tx\tdeferred-escape,class-a\n", i }' >"$td/rows"
out="$(bash "$tool" 2>&1)"
contains "a result at the 500-row cap warns the tally is partial" "$out" "500-row cap"

printf '%s\n' '#!/usr/bin/env bash' 'exit 1' >"$td/jira.sh"
bash "$tool" >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && ok "jira failure exits 1, not an empty tally" || bad "jira failure exits 1: rc=$rc"

printf '%s\n' '#!/usr/bin/env bash' 'cat "$ESC_FIX/rows"' >"$td/jira.sh"
printf 'ACME-1\tBug\tDone\ta\tdeferred-escape,class-fail-open\nACME-5\tBug\tDone\tb\tclass-fail-open,deferred-escape\n' >"$td/rows"
out="$(bash "$old_tool" 2>&1)"; rc=$?
[ "$rc" = 0 ] && ok "old path exits 0" || bad "old path exits 0: rc=$rc"
contains "old path tallies via moved helper" "$out" "top escape class: class-fail-open (2: ${_TK}1, ${_TK}5)"
out="$(bash "$old_tool" --help 2>&1)"; rc=$?
[ "$rc" = 0 ] && ok "old path --help exits 0" || bad "old path --help exits 0: rc=$rc"
contains "old path --help prints usage" "$out" "Usage: escape-classes.sh"

mkdir -p "$td/fwd/real/scripts/cr" "$td/fwd/real/scripts/handover"
cp "$old_tool" "$td/fwd/real/scripts/cr/escape-classes.sh"
printf '%s\n' '#!/usr/bin/env bash' 'printf "sentinel-forwarded:%s\n" "$*"' 'exit 17' >"$td/fwd/real/scripts/handover/escape-classes.sh"
chmod +x "$td/fwd/real/scripts/handover/escape-classes.sh"
out="$(bash "$td/fwd/real/scripts/cr/escape-classes.sh" --probe one 2>&1)"; rc=$?
[ "$rc" = 17 ] && ok "old path forwards exit code to ../handover/escape-classes.sh" || bad "old path forwards exit code: rc=$rc out=$out"
contains "old path forwards arguments to ../handover/escape-classes.sh" "$out" "sentinel-forwarded:--probe one"
ln -s "$td/fwd/real/scripts/cr" "$td/fwd/linked-cr"
out="$(bash "$td/fwd/linked-cr/escape-classes.sh" --sym two 2>&1)"; rc=$?
[ "$rc" = 17 ] && ok "symlinked scripts/cr forwards exit code" || bad "symlinked scripts/cr forwards exit code: rc=$rc out=$out"
contains "symlinked scripts/cr forwards arguments" "$out" "sentinel-forwarded:--sym two"

cr_tune="$(cat "$repo/.claude/commands/cr-tune.md")"
contains "cr-tune command invokes scripts/handover/escape-classes.sh" "$cr_tune" 'bash "$HIMMEL_REPO/scripts/handover/escape-classes.sh"'
lacks "cr-tune command no longer references scripts/cr/escape-classes.sh" "$cr_tune" 'scripts/cr/escape-classes.sh'

[ "$fails" = 0 ] && { echo "all passed"; exit 0; } || { echo "$fails failed"; exit 1; }
