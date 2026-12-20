#!/usr/bin/env bash
# Promise: ready-check re-runs check 26 only for a GO, prints its line, writes the ledger row, and lets the anchor's gate-mode alone decide whether a non-PASS fails the run.
# billed-exempt: hermetic wiring suite, its anchor and sides are stubs and it makes no model call
# shellcheck disable=SC2015,SC2034,SC2153,SC2154
KP=HIMMEL
set -uo pipefail
[ "$(uname -s)" = Linux ] || { echo "$(basename "$0"): Linux-only (check26.sh refuses other platforms)" >&2; exit 2; }
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

jira_db_bug_rows

C26_ANCHOR="$tmp/c26-anchor"
cp -R "$TP_ANCHOR" "$C26_ANCHOR"
mkdir -p "$C26_ANCHOR/scripts/evidence" "$C26_ANCHOR/scripts/verify"
cp "$HERE/../../evidence/required.sh" "$C26_ANCHOR/scripts/evidence/required.sh"
cp "$HERE/../../evidence/record.sh" "$HERE/../../evidence/verify.py" "$C26_ANCHOR/scripts/evidence/"
cp "$HERE/../../verify/check26.sh" "$HERE/../../verify/paths.tsv" "$C26_ANCHOR/scripts/verify/"
C26_LEDGER="$REPO/.git/verify/check26.jsonl"

reset_stubs
rc=0; out="$(run)" || rc=$?
check "26 baseline: a status read exits 0 as before" "$rc" "0"
contains "26 status read: prints the not-re-run note" "$out" "NOTE 26. not re-run (status read)"
check "26 status read: writes no ledger row" "$([ -e "$C26_LEDGER" ] && echo present || echo absent)" "absent"

RUN_MODE=only7 run > "$tmp/only7.out" 2>&1 || true
notcontains "26 --only 7: prints no check 26 line" "$(cat "$tmp/only7.out")" " 26. "

export READY_CHECK_LIVE_VERIFY=1
READY_CHECK_ANCHOR="$TP_ANCHOR"
rc=0; out="$(run)" || rc=$?
contains "26 live, helper not on the anchor: says so and re-runs nothing" "$out" "NOTE 26. check26.sh is not on the anchor yet; nothing was re-run"
check "26 live, helper not on the anchor: exit 0" "$rc" "0"

READY_CHECK_ANCHOR="$C26_ANCHOR"
rc=0; out="$(run)" || rc=$?
contains "26 live: an empty diff is not required" "$out" "[PASS] 26. not required (no runtime file)"
check "26 live: exit 0" "$rc" "0"
check "26 live: one ledger row, not-required" "$(jq -r '.verdict' "$C26_LEDGER" | tr '\n' ' ')" "not-required "

git -C "$REPO" checkout -q -b c26-runtime
mkdir -p "$REPO/data"
printf '{"a":1}\n' > "$REPO/data/x.json"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "feat(x): [$KP-100] runtime data change"
SHA=$(git -C "$REPO" rev-parse HEAD)
seed_ledger_ok
rm -f "$C26_LEDGER"

printf 'observe\n' > "$C26_ANCHOR/scripts/verify/gate-mode"
rc=0; out="$(run)" || rc=$?
contains "26d observe: a runtime PR with no driver is a WARN" "$out" "[WARN] 26. no driver: add or update scripts/evidence/drivers/<project>/<number>.sh for a title key (observe: would fail)"
notcontains "26d observe: and no 26 FAIL row" "$out" "[FAIL] 26."
check "26d observe: the ledger row is would-fail" "$(jq -r '.verdict' "$C26_LEDGER" | tr '\n' ' ')" "would-fail "
check "26d observe: the ledger row carries the PR and head" "$(jq -r '"\(.pr) \(.head)"' "$C26_LEDGER")" "$PR $SHA"

rm -f "$C26_LEDGER"
C26_TMP_SAVE="$TMPDIR"
export TMPDIR="$tmp/no-such-dir"
rc=0; out="$(run)" || rc=$?
export TMPDIR="$C26_TMP_SAVE"
contains "26bt observe: no scratch directory is a WARN, not a blocked GO" "$out" "[WARN] 26. unread scratch-unavailable (observe: would fail)"
notcontains "26bt observe: and it is never reported as a usage error" "$out" "unread usage"
notcontains "26bt observe: and no FAIL row" "$out" "[FAIL] 26."
check "26bt observe: the ledger row is unread" "$(jq -r '.verdict' "$C26_LEDGER" | tr '\n' ' ')" "unread "
check "26bt observe: and its reason is scratch-unavailable" "$(jq -r '.reason' "$C26_LEDGER")" "scratch-unavailable"

rm -f "$C26_LEDGER" "$C26_ANCHOR/scripts/verify/gate-mode"
rc=0; out="$(run)" || rc=$?
contains "26c enforce: a missing gate-mode FAILs the same PR" "$out" "[FAIL] 26. no driver: add or update scripts/evidence/drivers/<project>/<number>.sh for a title key"
contains "26c enforce: and READY-CHECK FAIL" "$out" "READY-CHECK FAIL"
check "26c enforce: exit 1" "$rc" "1"
check "26c enforce: the ledger row is fail" "$(jq -r '.verdict' "$C26_LEDGER" | tr '\n' ' ')" "fail "

printf 'enforce\n' > "$C26_ANCHOR/scripts/verify/gate-mode"
rc=0; out="$(run)" || rc=$?
contains "26ac: --observe does not demote check 26 when gate-mode enforces" "$out" "[FAIL] 26."

cp "$C26_ANCHOR/scripts/verify/check26.sh" "$tmp/check26.real"
cat > "$C26_ANCHOR/scripts/verify/check26.sh" <<'STUBHELPER'
#!/usr/bin/env bash
case "$*" in *--print-mode*) echo "${C26_STUB_MODE:-enforce}"; exit 0 ;; esac
n=""
while [ $# -gt 0 ]; do case "$1" in --names) n="$2"; shift 2 ;; *) shift ;; esac; done
[ -z "${C26_NAMES_DUMP:-}" ] || tr '\0' '@' < "$n" > "$C26_NAMES_DUMP"
echo "[FAIL] 26. stub"
exit "${C26_STUB_RC:-0}"
STUBHELPER
export C26_STUB_MODE=observe C26_STUB_RC=1 C26_NAMES_DUMP="$tmp/names.dump"
rc=0; out="$(run)" || rc=$?
contains "26be observe: a helper exit 1 is a NOTE, never a blocked GO" "$out" "NOTE 26. helper exited 1 (observe: not blocking)"
notcontains "26be observe: and READY-CHECK FAIL is absent" "$out" "READY-CHECK FAIL"
check "26be observe: exit 0" "$rc" "0"
contains "26bf: the names file the helper reads is NUL-delimited" "$(cat "$tmp/names.dump")" "A@data/x.json@"
export C26_STUB_MODE=enforce
rc=0; out="$(run)" || rc=$?
contains "26be enforce: the same exit 1 still blocks the GO" "$out" "READY-CHECK FAIL"
check "26be enforce: exit 1" "$rc" "1"
unset C26_STUB_MODE C26_STUB_RC C26_NAMES_DUMP
cp "$tmp/check26.real" "$C26_ANCHOR/scripts/verify/check26.sh"

unset READY_CHECK_LIVE_VERIFY READY_CHECK_ANCHOR
reset_stubs

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
