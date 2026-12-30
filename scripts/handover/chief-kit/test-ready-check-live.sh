#!/usr/bin/env bash
# Promise: ready-check re-runs check 26 only for a GO, prints its line, writes the ledger row, and lets the anchor's gate-mode alone decide whether a non-PASS fails the run.
# billed-exempt: hermetic wiring suite, its anchor and sides are stubs and it makes no model call
# shellcheck disable=SC2015,SC2034,SC2153,SC2154
KP=HIMMEL
set -uo pipefail
[ "$(uname -s)" = Linux ] || { echo "$(basename "$0"): Linux-only (check26.sh refuses other platforms)" >&2; exit 2; }
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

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
: > "$GH_LOG"
rc=0; out="$(STUB_GH_124='--json author' run 2>&1)" || rc=$?
check "11402 F1 check 26, the author: taken from the snapshot, never read again" "$rc $(grep -c -e '--json author' "$GH_LOG")" "0 0"
c26_no_own_read() {
    local label="$1" b_rc=0 o_rc=0
    export STUB_AUTHOR=app/dependabot STUB_FILES=package.json
    run >/dev/null 2>&1 || b_rc=$?
    rm -f "$GH_LOG.124"
    : > "$GH_LOG"
    STUB_GH_124='^T=15 ' run >/dev/null 2>&1 || o_rc=$?
    check "13869 $label: no read of its own, same exit code" "$([ -e "$GH_LOG.124" ] && echo made || echo none) $o_rc" "none $b_rc"
    check "13869 $label: the file list is read once" "$(grep -c '^api --paginate repos/[^ ]*/pulls/[0-9]*/files ' "$GH_LOG")" "1"
    unset STUB_AUTHOR STUB_FILES
    rm -rf "$tmp/quota"
}
printf 'observe\n' > "$C26_ANCHOR/scripts/verify/gate-mode"
c26_no_own_read "check 26, a Dependabot PR"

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
c26_no_own_read "check 26 enforced, a Dependabot PR"
rm -f "$C26_LEDGER"
rc=0; out="$(run)" || rc=$?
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

ROOT="$(cd "$HERE/../../.." && pwd)"
SIDE="$tmp/side"
mkdir -p "$SIDE/stub" "$SIDE/bin" "$SIDE/home/.config/himmel" "$C26_ANCHOR/scripts/lib" "$C26_ANCHOR/marketplace/plugins/himmel-ops/scripts"
printf '%064d\n' 7 > "$SIDE/home/.config/himmel/go-hmac.key"
cp "$ROOT/scripts/evidence/secret-scan.mjs" "$C26_ANCHOR/scripts/evidence/"
cp "$ROOT/scripts/lib/go-gate.sh" "$C26_ANCHOR/scripts/lib/go-gate.sh"
cp "$ROOT"/marketplace/plugins/himmel-ops/scripts/ticket-policy*.mjs "$C26_ANCHOR/marketplace/plugins/himmel-ops/scripts/"
cat > "$C26_ANCHOR/scripts/evidence/record.sh" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" != --print-header ] || exec bash "$REAL_RECORD" --print-header "$2"
side="" out="" ticket="" ref="" dref="" expect=""
while [ $# -gt 0 ]; do
    case "$1" in
        --side) side="$2"; shift 2 ;; --out) out="$2"; shift 2 ;; --ticket) ticket="$2"; shift 2 ;;
        --ref) ref="$2"; shift 2 ;; --driver-ref) dref="$2"; shift 2 ;; --expect) expect="$2"; shift 2 ;;
        *) shift ;;
    esac
done
case "$side" in before) transcript="EVIDENCE-CLAIM fails: setup" ;; mutant) transcript="EVIDENCE-CLAIM fails: mutant" ;; *) transcript="EVIDENCE-CLAIM holds" ;; esac
mkdir -p "$out"
printf '%s\n' "$transcript" > "$out/transcript.txt"
printf 'scripts/x/run.sh\n' > "$out/opened.txt"
blob=$(git rev-parse "$dref:scripts/evidence/drivers/himmel/${ticket#*-}.sh")
sha=$(openssl dgst -sha256 < "$out/opened.txt" | sed 's/^.* //')
claim=holds; ex=0
[ "$expect" = holds ] || { claim="fails: setup"; ex=1; }
printf '{"mode":"verify","side":"%s","ref":"%s","test":false,"exit":%s,"claim":"%s","sandbox":"bwrap","driver_blob":"%s","opened_sha256":"%s","run":"0"}\n' \
    "$side" "$ref" "$ex" "$claim" "$blob" "$sha" > "$out/side.json"
STUB
export REAL_RECORD="$ROOT/scripts/evidence/record.sh"
printf '#!/bin/sh\nexit 0\n' > "$SIDE/bin/bwrap"
cat > "$SIDE/bin/gh" <<'STUB'
#!/usr/bin/env bash
if [ "$*" = "api repos/acme/repo/issues/77/comments?per_page=100&page=1" ]; then
    jq -nc --arg h "$STUB_HEAD" --arg d "$(printf '%064d' 1)" '[{author_association:"OWNER",html_url:"u",
        body:("[manifest.json](u) sha256 `" + $d + "`\n<!-- himmel:evidence-" + $h + " -->")}]'
    exit 0
fi
exec bash "$SIDE_GH" "$@"
STUB
chmod +x "$SIDE/bin/bwrap" "$SIDE/bin/gh"
export SIDE_GH="$tmp/bin/gh" PATH="$SIDE/bin:$PATH"
RUN_HOME="$SIDE/home"

put() { mkdir -p "$(dirname "$REPO/$1")" && printf '%s\n' "${@:2}" > "$REPO/$1"; }
git -C "$REPO" checkout -q --detach origin/main
put scripts/verify/e2e-proofs.tsv "j1	browser	scripts/config-ui/tests/e2e/a.e2e.ts::one	^scripts/config-ui/"
put scripts/verify/e2e-active browser
put scripts/config-ui/a.ts a0
put scripts/x/run.sh "echo base"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "chore: live base"
git -C "$REPO" push -q -f origin HEAD:refs/heads/main
LIVE_BASE=$(git -C "$REPO" rev-parse HEAD)
live_pr() {
    git -C "$REPO" checkout -q --detach "$LIVE_BASE"
    put "$1" changed
    [ "$2" != drv ] || put scripts/evidence/drivers/himmel/100.sh '#!/usr/bin/env bash' '# evidence: demo' '# not-shown: nothing' '# verify: fix' "# mutate: $1:1" ': driver'
    git -C "$REPO" add -A
    git -C "$REPO" commit -q -m "fix(x): [$KP-100] live change"
    SHA=$(git -C "$REPO" rev-parse HEAD)
    git -C "$C26_ANCHOR" fetch -q "$REPO" "$SHA"
    STUB_FILES=$(git -C "$REPO" diff --name-only "$LIVE_BASE" "$SHA")
    export STUB_FILES
    seed_ledger_ok
    rm -f "$C26_LEDGER"
}
live_proof() { mkdir -p "$tmp/mirror"; printf '## Proof\n\nEvidence: before-after\n%s\n' "$1" > "$tmp/mirror/$KP-100.md"; }

live_pr scripts/x/run.sh drv
for mode in observe enforce; do
    printf '%s\n' "$mode" > "$C26_ANCHOR/scripts/verify/gate-mode"
    rm -f "$C26_LEDGER"
    live_proof ""
    rc=0; out="$(run)" || rc=$?
    check "25e-modes $mode control: exit 0" "$rc" "0"
    [ "$rc" = 0 ] || printf '%s\n' "$out" | grep -F -e '[FAIL]' -e ' 26. '
    contains "25e-modes $mode control: 25e passes" "$out" "[PASS] 25e."
    check "25e-modes $mode control: a pass ledger row for the head and mode" "$(jq -r '"\(.verdict) \(.head) \(.mode)"' "$C26_LEDGER" | tail -n 1)" "pass $SHA $mode"
    live_proof "E2E: nonsense"
    rc=0; out="$(run)" || rc=$?
    check "25e-modes $mode: a malformed E2E line exits 1" "$rc" "1"
    contains "25e-modes $mode: through 25e" "$out" "[FAIL] 25e. malformed line: E2E: nonsense"
done

printf 'observe\n' > "$C26_ANCHOR/scripts/verify/gate-mode"
live_proof ""
export STUB_PR_TITLE="fix(x): [$KP-100] live change"
live_pr scripts/config-ui/public/a.js drv
rc=0; out="$(run)" || rc=$?
contains "c26-interval: a UI PR with a driver is unread ui-not-judged" "$out" "unread ui-not-judged"
contains "c26-interval: and 25e blocks it" "$out" "[FAIL] 25e. no config-ui e2e run at the head"
check "c26-interval: exit 1" "$rc" "1"
live_pr scripts/config-ui/public/a.js none
rc=0; out="$(run)" || rc=$?
contains "c26-interval: a UI PR without a driver has no driver" "$out" "26. no driver"
contains "c26-interval: and 25e blocks it too" "$out" "[FAIL] 25e. no config-ui e2e run at the head"
check "c26-interval: exit 1 without a driver" "$rc" "1"
unset RUN_HOME STUB_FILES STUB_PR_TITLE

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
