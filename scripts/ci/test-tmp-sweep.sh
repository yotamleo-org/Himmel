#!/usr/bin/env bash
# Suite for scripts/ci/tmp-sweep.sh.
#
# Pins OUR contract only — the age guard, the prefix allow-list, dry-run vs
# apply, symlink safety, and the temp-path guard. It does not re-prove find(1).
#
# The fixture root sits UNDER the real temp dir so its own path satisfies the
# "looks like a temp dir" guard; the one case that must NOT satisfy that guard
# builds its fixture outside it.
#
# Usage: bash scripts/ci/test-tmp-sweep.sh
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
set -uo pipefail

SWEEP="$(cd "$(dirname "$0")" && pwd)/tmp-sweep.sh"
# shellcheck source=../lib/canon-path.sh
# shellcheck disable=SC1091
. "$(dirname "$SWEEP")/../lib/canon-path.sh"

failures=0
skips=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }
skip() { printf '  SKIP  %s\n' "$1"; skips=$((skips+1)); }
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

make_fixture() {
    local root="$1" stamp e
    HAS_LINK=0
    mkdir -p "$root/himmel-old-a" "$root/capguard-old-b" "$root/himmel-new-c" "$root/notours-old-d"
    echo payload > "$root/himmel-old-a/file"
    echo payload > "$root/notours-old-d/file"
    if ln -s "$root/notours-old-d" "$root/himmel-link-e" 2>/dev/null && [ -L "$root/himmel-link-e" ]; then
        HAS_LINK=1
    else
        rm -rf "$root/himmel-link-e"
    fi
    stamp=$(date -d '10 hours ago' '+%Y%m%d%H%M' 2>/dev/null) \
      || stamp=$(date -v-10H '+%Y%m%d%H%M' 2>/dev/null)
    for e in himmel-old-a capguard-old-b notours-old-d himmel-link-e; do
        [ -e "$root/$e" ] || [ -L "$root/$e" ] || continue
        touch -h -t "$stamp" "$root/$e" 2>/dev/null || touch -t "$stamp" "$root/$e" 2>/dev/null
    done
}

TMPROOT=$(canon_path "${TMPDIR:-/tmp}") || { echo "FAIL: cannot canonicalise ${TMPDIR:-/tmp}"; exit 1; }

echo "test-tmp-sweep.sh"

echo "== the size count takes its turn =="
root_t=$(mktemp -d "$TMPROOT/himmel-sweeptest.XXXXXX")
make_fixture "$root_t"
export HIMMEL_TURNS_DIR="$root_t/notours-turns"
# shellcheck disable=SC2016 # expanded by the child
bash "$(dirname "$SWEEP")/../lib/turns.sh" scan -- bash -c ': > "$1.up"; while [ ! -e "$1.stop" ]; do sleep 0.1; done' _ "$root_t/notours-hold" &
for _ in $(seq 100); do [ ! -e "$root_t/notours-hold.up" ] || break; sleep 0.1; done
bash "$SWEEP" --root "$root_t" --older-than 6 --bytes > "$root_t/notours-out" 2>&1 &
sweep_pid=$!
for _ in $(seq 100); do ! grep -q 'another scan runs on this computer; waiting' "$root_t/notours-out" || break; sleep 0.1; done
if grep -q 'another scan runs on this computer; waiting' "$root_t/notours-out" && ! grep -q 'reclaimable' "$root_t/notours-out"; then pass "--bytes waits while another scan runs, and says so"; else fail "--bytes did not wait: $(cat "$root_t/notours-out")"; fi
: > "$root_t/notours-hold.stop"
wait "$sweep_pid"
if grep -qE 'reclaimable: [1-9][0-9]* KB' "$root_t/notours-out"; then pass "then it counts"; else fail "no count: $(cat "$root_t/notours-out")"; fi
wait
: > "$root_t/notours-file"
out=$(HIMMEL_TURNS_DIR="$root_t/notours-file/x" bash "$SWEEP" --root "$root_t" --older-than 6 --bytes 2>&1)
if grepq "$out" 'reclaimable bytes NOT computed' && ! grepq "$out" 'reclaimable: '; then pass "without a place it says that nothing was counted"; else fail "without a place: $out"; fi
rm -rf "$root_t"
unset HIMMEL_TURNS_DIR

echo "== Case A: dry-run =="
root_a=$(mktemp -d "$TMPROOT/himmel-sweeptest.XXXXXX")
make_fixture "$root_a"
out=$(bash "$SWEEP" --root "$root_a" --older-than 6 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "dry-run rc=0"; else fail "dry-run rc=$rc"; fi
if grepq "$out" -E 'matched \(ours, older than 6h\): 2'; then
    pass "dry-run matched exactly the 2 old listed entries"
else
    fail "dry-run match count wrong: $out"
fi
if grepq "$out" -F 'nothing deleted'; then pass "dry-run says nothing deleted"; else fail "dry-run missing the nothing-deleted line"; fi
missing=''
for e in himmel-old-a capguard-old-b himmel-new-c notours-old-d; do
    [ -e "$root_a/$e" ] || missing="$missing $e"
done
if [ -z "$missing" ]; then pass "dry-run left every fixture entry in place"; else fail "dry-run removed:$missing"; fi
rm -rf "$root_a"

echo "== Case B: apply =="
root_b=$(mktemp -d "$TMPROOT/himmel-sweeptest.XXXXXX")
make_fixture "$root_b"
expect_after=$(( 2 + HAS_LINK ))
out=$(bash "$SWEEP" --root "$root_b" --older-than 6 --apply 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "apply rc=0"; else fail "apply rc=$rc"; fi
if [ ! -e "$root_b/himmel-old-a" ] && [ ! -e "$root_b/capguard-old-b" ]; then
    pass "apply removed both old listed entries"
else
    fail "apply left an old listed entry behind"
fi
if [ -e "$root_b/himmel-new-c" ]; then pass "apply kept the young listed entry"; else fail "apply deleted a young entry"; fi
if [ -e "$root_b/notours-old-d" ]; then pass "apply kept the unlisted prefix"; else fail "apply deleted an unlisted prefix"; fi
if [ "$HAS_LINK" -eq 1 ]; then
    if [ -L "$root_b/himmel-link-e" ]; then pass "apply left the aged symlink untouched"; else fail "apply removed the symlink"; fi
else
    skip "symlink case — this host cannot create symlinks"
fi
if grepq "$out" -E "entries after: $expect_after \(removed 2\)"; then
    pass "apply reported before/after counts"
else
    fail "apply before/after line wrong (expected after=$expect_after): $out"
fi
rm -rf "$root_b"

echo "== Case C: non-temp root refused =="
# shellcheck source=../hooks/lib-fixture-root.sh
. "$(dirname "$0")/../hooks/lib-fixture-root.sh"
_FROOT=$(fixture_root) || _FROOT=""
root_c=$(mktemp -d "$_FROOT/.himmel-sweep-guard-fixture.XXXXXX") || root_c=""
if [ -n "$root_c" ] && [ -d "$root_c" ]; then
    pass "guard case staged its fixture outside every temp root ($root_c)"
    mkdir -p "$root_c/himmel-old-a"
    out=$(bash "$SWEEP" --root "$root_c" --older-than 999999 --apply 2>&1); rc=$?
    if [ "$rc" -eq 2 ]; then pass "root outside every temp root rc=2"; else fail "non-temp root rc=$rc (expected 2)"; fi
    if grepq "$out" -F "not under this machine's temp root"; then pass "refusal names the reason"; else fail "refusal message wrong: $out"; fi
    if [ -e "$root_c/himmel-old-a" ]; then pass "refusal deleted nothing"; else fail "refusal deleted the fixture"; fi
    rmdir "$root_c/himmel-old-a" "$root_c"
else
    fail "guard case could not stage its fixture at $root_c"
fi
_dr=$(. "$(dirname "$0")/../lib/himmel-tmp.sh" && himmel_tmp_home_root) || _dr=""
mkdir -p "$_dr" 2>/dev/null || true
run_c2=$(mktemp -d "$_dr/run.zzXXXXXX") || run_c2=""
root_c2=""
if [ -n "$run_c2" ] && mkdir -p "$run_c2/home"; then
    _froot2=$(HOME="$run_c2/home" fixture_root) || _froot2=""
    [ -z "$_froot2" ] || root_c2=$(mktemp -d "$_froot2/.himmel-sweep-guard-fixture.XXXXXX") || root_c2=""
fi
if [ -n "$root_c2" ] && [ -d "$root_c2" ]; then
    out=$(env -u HIMMEL_TMP_ROOT bash "$SWEEP" --root "$root_c2" --older-than 999999 --apply 2>&1); rc=$?
    if [ "$rc" -eq 2 ]; then pass "a HOME inside a disk-root run dir still gets a fixture root the sweep refuses rc=2"; else fail "HOME in a run dir: fixture root $root_c2 swept rc=$rc (expected 2)"; fi
    rmdir "$root_c2"
else
    fail "HOME-in-a-run-dir case could not stage its fixture"
fi
[ -z "$run_c2" ] || rm -rf "$run_c2"

trav=$(mktemp -d "$_FROOT/.himmel-tmp-guard-fixture.XXXXXX") || trav=""
if [ -n "$trav" ] && [ -d "$trav" ]; then
    pass "traversal case staged its temp-named fixture ($trav)"
    out=$(bash "$SWEEP" --root "$trav/.." --older-than 999999 --apply 2>&1); rc=$?
    if [ "$rc" -eq 2 ]; then pass "traversal through a temp-named dir rc=2"; else fail "traversal root rc=$rc (expected 2)"; fi
    if grepq "$out" -F "not under this machine's temp root"; then pass "traversal refusal names the reason"; else fail "traversal refusal wrong: $out"; fi
    rmdir "$trav"
else
    fail "traversal case could not stage its fixture at $trav"
fi

echo "== Case D: usage =="
bash "$SWEEP" --older-than 0 >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "--older-than 0 rc=2"; else fail "--older-than 0 rc=$rc"; fi
bash "$SWEEP" --older-than abc >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "--older-than abc rc=2"; else fail "--older-than abc rc=$rc"; fi
bash "$SWEEP" --nope >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "unknown flag rc=2"; else fail "unknown flag rc=$rc"; fi
bash "$SWEEP" --help >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 0 ]; then pass "--help rc=0"; else fail "--help rc=$rc (help is not a usage error)"; fi

echo "== Case E: bare mktemp prefix is opt-in =="
root_e=$(mktemp -d "$TMPROOT/himmel-sweeptest.XXXXXX")
make_fixture "$root_e"
mkdir -p "$root_e/tmp.OTHERAP"
stamp_e=$(date -d '10 hours ago' '+%Y%m%d%H%M' 2>/dev/null) || stamp_e=$(date -v-10H '+%Y%m%d%H%M' 2>/dev/null)
touch -t "$stamp_e" "$root_e/tmp.OTHERAP"
out=$(bash "$SWEEP" --root "$root_e" --older-than 6 --apply 2>&1)
if [ -e "$root_e/tmp.OTHERAP" ]; then pass "default sweep left the bare tmp. entry alone"; else fail "default sweep deleted a bare tmp. entry"; fi
out=$(bash "$SWEEP" --root "$root_e" --older-than 6 --apply --include-bare-mktemp 2>&1)
if [ ! -e "$root_e/tmp.OTHERAP" ]; then pass "--include-bare-mktemp opts the bare tmp. entry in"; else fail "--include-bare-mktemp did not sweep the bare tmp. entry: $out"; fi
rm -rf "$root_e"

echo "== Case F: deletion shortfall exits 3 =="
root_f=$(mktemp -d "$TMPROOT/himmel-sweeptest.XXXXXX")
make_fixture "$root_f"
out=$(bash "$SWEEP" --root "$root_f" --older-than 6 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "dry-run never reports a shortfall (rc=0)"; else fail "dry-run rc=$rc"; fi

REAL_RM=$(command -v rm)
stub_f=$(mktemp -d "$TMPROOT/himmel-sweeptest-stub.XXXXXX")
cat > "$stub_f/rm" <<EOF
#!/usr/bin/env bash
case " \$* " in *"$root_f"*) exit 0 ;; esac
exec "$REAL_RM" "\$@"
EOF
chmod +x "$stub_f/rm"
out=$(PATH="$stub_f:$PATH" bash "$SWEEP" --root "$root_f" --older-than 6 --apply 2>&1); rc=$?
if [ "$rc" -eq 3 ]; then pass "shortfall rc=3"; else fail "shortfall rc=$rc (expected 3): $out"; fi
if grepq "$out" -F '2 of 2 matched entries survived'; then
    pass "shortfall line carries requested-vs-survived counts"
else
    fail "shortfall count wrong: $out"
fi
if grepq "$out" -E 'entries after: '; then pass "the report is still printed"; else fail "shortfall suppressed the report: $out"; fi
rm -rf "$root_f" "$stub_f"

echo "== Case G: narrowed prefixes =="
root_g=$(mktemp -d "$TMPROOT/himmel-sweeptest.XXXXXX")
mkdir -p "$root_g/lane-bank-missing-AAAAAA" "$root_g/telegram-bus-AAAAAA" \
         "$root_g/bench-marks-AAAAAA" "$root_g/lc-AAAAAA"
stamp_g=$(date -d '10 hours ago' '+%Y%m%d%H%M' 2>/dev/null) || stamp_g=$(date -v-10H '+%Y%m%d%H%M' 2>/dev/null)
for e in lane-bank-missing-AAAAAA telegram-bus-AAAAAA bench-marks-AAAAAA lc-AAAAAA; do
    touch -t "$stamp_g" "$root_g/$e"
done
out=$(bash "$SWEEP" --root "$root_g" --older-than 6 --apply 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "narrowed-prefix apply rc=0"; else fail "narrowed-prefix apply rc=$rc: $out"; fi
if [ ! -e "$root_g/lane-bank-missing-AAAAAA" ]; then
    pass "a folded template prefix (lane-bank-) still matches"
else
    fail "lane-bank- no longer matches its own template"
fi
if [ ! -e "$root_g/telegram-bus-AAAAAA" ]; then
    pass "the renamed telegram-bus- template matches"
else
    fail "telegram-bus- did not match"
fi
if [ -e "$root_g/bench-marks-AAAAAA" ]; then
    pass "the bare bench- family stem no longer sweeps a foreign bench-* dir"
else
    fail "bench-marks- was swept — the family stem is still in the list"
fi
if [ -e "$root_g/lc-AAAAAA" ]; then
    pass "the underivable lc- stem is gone from the list"
else
    fail "lc- was swept — the stem is still in the list"
fi
rm -rf "$root_g"

echo "== Case H: disk temp root run.* roots =="
root_h=$(mktemp -d "$TMPROOT/himmel-sweeptest.XXXXXX") || exit 1
mkdir -p "$root_h/disk/run.old1" "$root_h/disk/run.new2" "$root_h/disk/session.old3" "$root_h/disk/locks/himmel-shell-suite-x.lock" "$root_h/run.old4"
stamp=$(date -d '10 hours ago' '+%Y%m%d%H%M' 2>/dev/null) || stamp=$(date -v-10H '+%Y%m%d%H%M' 2>/dev/null)
touch -t "$stamp" "$root_h/disk/run.old1" "$root_h/disk/session.old3" "$root_h/disk/locks" "$root_h/disk/locks/himmel-shell-suite-x.lock" "$root_h/run.old4"
out=$(HIMMEL_TMP_ROOT="$root_h/disk" bash "$SWEEP" --root "$root_h/disk" --older-than 6 --apply 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "disk temp root accepted rc=0"; else fail "disk temp root rc=$rc: $out"; fi
if [ ! -e "$root_h/disk/run.old1" ]; then pass "an aged run.* root under the disk temp root swept"; else fail "aged run.old1 survived"; fi
if [ -e "$root_h/disk/run.new2" ]; then pass "a young run.* root kept"; else fail "young run.new2 swept"; fi
if [ -e "$root_h/disk/session.old3" ]; then pass "a session.* dir is never swept here (tmp-reap.sh owns it)"; else fail "session.old3 swept"; fi
if [ -e "$root_h/disk/locks/himmel-shell-suite-x.lock" ]; then pass "an aged suite lock under locks/ is never swept"; else fail "the suite lock under locks/ was swept"; fi
out=$(HIMMEL_TMP_ROOT="$root_h/disk" bash "$SWEEP" --root "$root_h" --older-than 6 --apply 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "outside-root sweep rc=0"; else fail "outside-root sweep rc=$rc: $out"; fi
if [ -e "$root_h/run.old4" ]; then pass "run.* outside the disk temp root is not ours"; else fail "run.old4 outside the disk root swept"; fi
rm -rf "$root_h"

echo
if [ "$failures" -eq 0 ]; then
    if [ "$skips" -gt 0 ]; then
        echo "test-tmp-sweep.sh: ALL PASS ($skips skipped)"
    else
        echo "test-tmp-sweep.sh: ALL PASS"
    fi
    exit 0
fi
echo "test-tmp-sweep.sh: $failures FAILED"
exit 1
