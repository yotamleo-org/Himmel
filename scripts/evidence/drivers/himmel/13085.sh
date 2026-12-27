#!/usr/bin/env bash
# evidence: lines.mjs, run by Node (https://nodejs.org/api/), moves the lines of the order of work in the state database: a shift puts its line first, a sixth line can join the front and an explicit step back must name another line there, a parked line leaves the front, and the order of an earlier time can be read back
# not-shown: the lines on the Status page (the status suites and the Playwright suite, https://playwright.dev, show those), the live state database, and a dispatcher that takes its order from the lines, which does not exist yet
# verify: feature
# mutate: scripts/state/lines.mjs::data.rank = '1';
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/state/lines.mjs ] || fail "no order of work lines at this ref"
command -v node >/dev/null 2>&1 || fail "no node"
w="$(mktemp -d "${TMPDIR:?}/ev-13085.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
mkdir "$w/home" || fail "no scratch directory"
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state"
node scripts/state/himmel-state.mjs enable >/dev/null || fail "no state database"

order() { node scripts/state/lines.mjs "$@"; }
front() { order shift --front "$1" --by chief --why asked --owner lead "${@:2}"; }

for what in a b c d e f; do front "$what" >/dev/null || fail "line $what was not taken"; done
rc=0
reason="$(front g --back l-99999 2>&1)" || rc=$?
[[ "$rc" == 4 && "$reason" == *"l-99999 is not another line in front:"* ]] || fail "expected the invalid step back refusal, got $rc: $reason"
last="$(order at 2100-01-01 | sed -n 's/^  [0-9]*\. \(l-[0-9]*\) a$/\1/p')"
[ -n "$last" ] || fail "the first line is not to be found"
front g --back "$last" >/dev/null || fail "line g was not taken"
before="$(order log | tail -n 1 | cut -d' ' -f1)"
moved="$(order at 2100-01-01 | sed -n 's/^  [0-9]*\. \(l-[0-9]*\) g$/\1/p')"
sleep 1
now="$(order shift --park "$moved" --by chief --why later)" || fail "line g was not parked"
now="$(printf '%s\n' "$now" | sed 's/l-[0-9]* //')"
earlier="$(order at "$before" | sed 's/l-[0-9]* //')" || fail "the earlier order cannot be read"
printf 'now\n%s\nearlier\n%s\n' "$now" "$earlier"
[ "$now" = "front:
  1. f
  2. e
  3. d
  4. c
  5. b
behind:
  1. a
parked:
  1. g" ] || fail "the order after the shifts is not what was asked for"
[ "$earlier" = "front:
  1. g
  2. f
  3. e
  4. d
  5. c
  6. b
behind:
  1. a" ] || fail "the earlier order is not the one that stood then"
echo "EVIDENCE-CLAIM holds"
