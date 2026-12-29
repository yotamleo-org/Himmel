#!/usr/bin/env bash
# evidence: On the next macOS acquire the T3 harness deletes stopped Tart checkpoint clones whose owning pid is confirmed dead and leaves a running clone, a live or unprobeable pid's clone and every non-checkpoint VM alone.
# not-shown: a real Tart host, which needs the Apple-silicon VM pool that the fake tart command stands in for
# mutate: scripts/verify/t3-lifecycle-vm.sh::tart_slot_take || return 3::+1
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/verify/t3-lifecycle-vm.sh ] || { echo "setup: t3-lifecycle-vm.sh absent"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-12642.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT
lib="$PWD/scripts/verify/t3-lifecycle-vm.sh"

cat >"$w/tart" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = list ]; then cat "$FIXTURE"; fi # read-sink-ok: fixture owned by this driver
if [ "$1" = delete ]; then echo "$2" >>"$DELETED"; fi
EOF
chmod +x "$w/tart"

true &
dead=$!
wait "$dead"
true &
unsure=$!
wait "$unsure"
mkdir "$w/psbin" || { echo "setup: no stub directory"; exit 2; }
cat >"$w/psbin/ps" <<'EOF'
#!/usr/bin/env bash
if [ "$2" = "$UNSURE_PID" ]; then echo "ps: cannot read the process table" >&2; exit 1; fi
exec /bin/ps "$@"
EOF
chmod +x "$w/psbin/ps"
sleep 60 &
live=$!
dead_ck="t3-run-000000000000-fresh-$dead-installed"
live_ck="t3-run-000000000000-fresh-$live-installed"
running_ck="t3-run-000000000000-upgrade-$dead-installed"
unsure_ck="t3-run-000000000000-fresh-$unsure-installed"
smuggled_ck="t3-run-111111111111-fresh-$dead-installed"
trailing_ck="t3-run-111111111111-upgrade-$dead-upgraded"
printf '[{"Name":"%s","State":"stopped"},{"Name":"%s","State":"stopped"},{"Name":"ubuntu_new","State":"stopped"},{"Name":"macos-golden","State":"stopped"},{"Name":"%s","State":"running"},{"Name":"%s","State":"stopped"},{"Name":"%s","State":"stopped"},{"Name":"%s","State":"stopped"}]\n' "$dead_ck" "$live_ck" "$running_ck" "$unsure_ck" "unrelated\n$smuggled_ck" "$trailing_ck\n" >"$w/list.json"
: >"$w/deleted"

echo "== macOS acquire with dead-pid, live-pid, running and unprobeable clones and two unrelated VMs"
PATH="$w/psbin:$PATH" UNSURE_PID="$unsure" HIMMEL_VERIFY_HOME="$w/verify" HIMMEL_TART_BIN="$w/tart" FIXTURE="$w/list.json" DELETED="$w/deleted" \
    bash -c '. "$1" && be_acquire macos-tart' _ "$lib" >/dev/null 2>&1
acquire_rc=$?
kill "$live" 2>/dev/null
wait "$live" 2>/dev/null
[ "$acquire_rc" = 0 ] || fail "the macOS acquire exited $acquire_rc"

echo "deleted:"
sed 's/^/  /' "$w/deleted"
grep -qx "$dead_ck" "$w/deleted" || fail "the dead-pid checkpoint clone $dead_ck was not deleted"
! grep -qx "$live_ck" "$w/deleted" || fail "the live-pid checkpoint clone was deleted"
! grep -qx "$running_ck" "$w/deleted" || fail "the running checkpoint clone was deleted"
! grep -qx "$unsure_ck" "$w/deleted" || fail "a clone whose pid probe was inconclusive was deleted"
! grep -qx "$smuggled_ck" "$w/deleted" || fail "a name after a newline in an unrelated VM name was deleted"
! grep -qx "$trailing_ck" "$w/deleted" || fail "a VM name with a trailing newline led to a delete"
[ "$(wc -l <"$w/deleted" | tr -d ' ')" = 1 ] || fail "something besides the dead-pid clone was deleted"
echo "EVIDENCE-CLAIM holds"
