#!/usr/bin/env bash
# Promise: go_step_record writes one GO pipeline step into the state DB per PR head, repeats collapse, and every failure (no ticket, no DB, bad step) stays silent and exits 0 so a GO or a merge is never blocked; go.sh and merge-on-green.sh call it at their GO-written and merged points.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
LIB="$HERE/go-step-record.sh"
CLI="$REPO/scripts/state/himmel-state.mjs"
fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got [$2] want [$3]"; fi; }

BASE="$HOME/himmel_tmp"; mkdir -p "$BASE"
T=$(mktemp -d "$BASE/gostep-rec.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home"; chmod 700 "$T/home"
export HOME="$T/home" HIMMEL_TMP_ROOT="$T" HIMMEL_STATE_DB_DIR="$T/state" HIMMEL_STATE_NOW=2026-12-01T10:00:00.000Z
unset HIMMEL_GO_STEP_OFF
SHA=$(printf 'a%.0s' $(seq 40))
st() { node "$CLI" "$@"; }

if [ ! -r "$LIB" ]; then bad "go-step-record.sh exists"; echo "$fails failure(s)"; exit 1; fi
# shellcheck source=scripts/lib/go-step-record.sh
. "$LIB"

rc=0; err=$(go_step_record T-1 7 "$SHA" ready 2>&1) || rc=$?
check "no database: exit 0" "$rc" 0
check "no database: silent" "$err" ""

st enable >/dev/null 2>&1 || { bad "enable"; exit 1; }
rc=0; go_step_record T-1 7 "$SHA" ready || rc=$?
check "enabled: exit 0" "$rc" 0
go_step_record T-1 7 "$SHA" go-signed
go_step_record T-1 7 "$SHA" go-signed
row=$(st go-step list T-1)
check "latest step is go-signed" "$(printf '%s' "$row" | jq -r '.[0].step')" go-signed
check "steps reached, repeat collapsed" "$(printf '%s' "$row" | jq -c '.[0].steps')" '["ready","go-signed"]'
go_step_record T-1 7 "$SHA" merged
check "merged recorded" "$(st go-step get T-1 7 | jq -r .step)" merged

before=$(st go-step list | jq length)
rc=0; err=$(go_step_record "" 8 "$SHA" ready 2>&1) || rc=$?
check "empty ticket: exit 0 and silent" "$rc$err" 0
rc=0; err=$(go_step_record T-2 8 "$SHA" approved 2>&1) || rc=$?
check "bad step: exit 0 and silent" "$rc$err" 0
check "bad inputs wrote nothing" "$(st go-step list | jq length)" "$before"

go_step_record_title "fix(x): [T-3] a thing (#9)" 9 "$SHA" ready
check "title helper keys the step by the title ticket" "$(st go-step get T-3 9 | jq -r .step)" ready
rc=0; go_step_record_title "no ticket here" 9 "$SHA" judge || rc=$?
check "title without ticket: exit 0" "$rc" 0
check "title without ticket: nothing written" "$(st go-step get T-3 9 | jq -r .step)" ready
HIMMEL_GO_STEP_OFF=1 go_step_record T-4 11 "$SHA" ready
check "switch on (=1): nothing written" "$(st go-step list | jq -c '[.[] | select(.ticket == "T-4")] | length')" 0
HIMMEL_GO_STEP_OFF=0 go_step_record T-4 11 "$SHA" ready
check "switch =0 still records" "$(st go-step get T-4 11 | jq -r .step)" ready

for f in scripts/handover/chief-kit/go.sh scripts/handover/merge-on-green.sh; do
  if grep -q 'go_step_record' "$REPO/$f"; then ok "$f calls go_step_record"; else bad "$f calls go_step_record"; fi
done
if grep -q 'go_step_record.* go-signed' "$REPO/scripts/handover/chief-kit/go.sh"; then ok "go.sh records go-signed"; else bad "go.sh records go-signed"; fi
if grep -q 'go_step_record.* merged' "$REPO/scripts/handover/merge-on-green.sh"; then ok "merge-on-green records merged"; else bad "merge-on-green records merged"; fi
if grep -q 'record_checks checks-passed' "$REPO/scripts/cr/pr-check-prepublish.sh" && grep -q 'record_checks checks-refused' "$REPO/scripts/cr/pr-check-prepublish.sh"; then ok "the upload check records both answers"; else bad "the upload check records both answers"; fi
if grep -q 'go_step_record.* recorded' "$REPO/scripts/evidence/publish.sh"; then ok "publish records the recording"; else bad "publish records the recording"; fi
if [ "$fails" -eq 0 ]; then echo "all passed"; exit 0; fi
echo "$fails failure(s)"; exit 1
