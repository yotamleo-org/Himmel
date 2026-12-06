#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2154,SC2034
# Promise: chief.sh --project takes a registry name or alias and a bare --project
# lists the projects and exits 2 without writing a doc or taking a lock; if this
# broke, /chief new --project would stop asking which project or start a chief
# for the wrong one. The TTY prompt itself is not exercised (stdin is never a
# terminal here).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=testlib-chief.sh
. "$HERE/testlib-chief.sh"

mkdir -p "$tmp/proj/Alpha" "$tmp/proj/beta"
reg="$tmp/registry.json"
printf '{"repos":{"zeta":{"path":"%s","aliases":["Zed"]},"alpha":{"path":"%s","aliases":["AL","first"]},"ghost":{"path":"%s/proj/missing"}}}\n' \
    "$tmp/proj/beta" "$tmp/proj/Alpha" "$tmp" > "$reg"
export HANDOVER_REGISTRY="$reg"
alpha="$(cd "$tmp/proj/Alpha" && pwd -P)"
beta="$(cd "$tmp/proj/beta" && pwd -P)"

o="$(chief new --dry-run --project alpha </dev/null 2>&1)"
check "project name resolves to its path" "$(printf '%s\n' "$o" | grep -c "^would-project: $alpha\$")" "1"
o="$(chief new --dry-run --project ZED </dev/null 2>&1)"
check "alias resolves case-insensitively" "$(printf '%s\n' "$o" | grep -c "^would-project: $beta\$")" "1"
o="$(chief new --dry-run --project="first" </dev/null 2>&1)"
check "the --project= form resolves an alias" "$(printf '%s\n' "$o" | grep -c "^would-project: $alpha\$")" "1"
o="$(chief new --project al </dev/null 2>&1)"
doc_pred="$(printf '%s\n' "$o" | sed -n 's/^doc: //p')"
token_pred="$(token_of "$o")"
o="$(chief next --dry-run --doc "$doc_pred" --project al </dev/null 2>&1)"; rc=$?
check "next resolves a name to the registered path" "$rc:$(printf '%s\n' "$o" | grep -c "^would-project: $alpha\$")" "0:1"
HANDOVER_DIR="$root" bash "$QL" release "$doc_pred" "$token_pred" >/dev/null 2>&1
rm -f "$doc_pred"
o="$(chief new --dry-run --project "$tmp/proj/beta" </dev/null 2>&1)"
check "an existing directory still works as before" "$(printf '%s\n' "$o" | grep -c "^would-project: $beta\$")" "1"

o="$(chief new --dry-run --project nosuch </dev/null 2>&1)"; rc=$?
check "an unknown name exits 2" "$rc" "2"
check "an unknown name lists the projects" "$(printf '%s\n' "$o" | grep -c '^1) alpha  ')" "1"

o="$(chief new --project </dev/null 2>"$tmp/pick.err")"; rc=$?
check "a bare --project with no terminal exits 2" "$rc" "2"
check "a bare --project prints projects: on stdout" "$(printf '%s\n' "$o" | sed -n 1p)" "projects:"
check "the list is numbered and sorted by name" "$(printf '%s\n' "$o" | sed -n '2,3p' | cut -d' ' -f1,2 | tr '\n' ' ')" "1) alpha 2) zeta "
check "a repo whose path is missing is left out" "$(printf '%s\n' "$o" | grep -c ghost)" "0"
check "the pick hint names the rerun on stderr" "$(grep -c 'pick one: rerun with --project <name>' "$tmp/pick.err")" "1"
check "a bare --project writes no doc" "$(find "$root" -name '*-chief.md' 2>/dev/null | wc -l | tr -d ' ')" "0"
check "a bare --project takes no lock" "$(find "$root" -name 'owner.json' 2>/dev/null | wc -l | tr -d ' ')" "0"

o="$(chief new --project --arm </dev/null 2>/dev/null)"; rc=$?
check "--project followed by a flag also goes to the picker" "$rc:$(printf '%s\n' "$o" | sed -n 1p)" "2:projects:"
o="$(chief new --arm --project </dev/null 2>/dev/null)"; rc=$?
check "--project as the last argument goes to the picker" "$rc:$(printf '%s\n' "$o" | sed -n 1p)" "2:projects:"
o="$(chief new --project= </dev/null 2>/dev/null)"; rc=$?
check "an empty --project= goes to the picker" "$rc:$(printf '%s\n' "$o" | sed -n 1p)" "2:projects:"
check "the picker runs left no doc behind" "$(find "$root" -name '*-chief.md' 2>/dev/null | wc -l | tr -d ' ')" "0"

ln -s "$tmp/proj/Alpha" "$tmp/alpha-link"
mkdir -p "$tmp/proj/other"
chief project-registered "$tmp/proj/Alpha" </dev/null >/dev/null 2>&1; rc=$?
check "project-registered: a registered folder exits 0" "$rc" "0"
chief project-registered "$tmp/proj/Alpha/" </dev/null >/dev/null 2>&1; rc=$?
check "project-registered: a trailing slash still matches" "$rc" "0"
chief project-registered "$tmp/alpha-link" </dev/null >/dev/null 2>&1; rc=$?
check "project-registered: a symlink to a registered folder matches" "$rc" "0"
chief project-registered "$tmp/proj/other" </dev/null >/dev/null 2>&1; rc=$?
check "project-registered: an unregistered folder exits 1" "$rc" "1"
chief project-registered "$tmp/proj/missing" </dev/null >/dev/null 2>&1; rc=$?
check "project-registered: a registry path that does not exist exits 1" "$rc" "1"
( cd "$tmp/proj/Alpha" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO bash "$C" project-registered </dev/null >/dev/null 2>&1 ); rc=$?
check "project-registered: no argument exits 1 even from a registered cwd" "$rc" "1"
( cd "$tmp/proj/Alpha" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO bash "$C" project-registered "" </dev/null >/dev/null 2>&1 ); rc=$?
check "project-registered: an empty argument exits 1 even from a registered cwd" "$rc" "1"
check "project-registered writes no doc" "$(find "$root" -name '*-chief.md' 2>/dev/null | wc -l | tr -d ' ')" "0"

echo
[ "$fails" -eq 0 ] && echo "test-chief-project: all rows ok" || { echo "test-chief-project: $fails FAILED"; exit 1; }
