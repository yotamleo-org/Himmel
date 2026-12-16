#!/usr/bin/env bash
# evidence: On the next macOS acquire the T3 harness deletes Tart checkpoint clones whose owning pid is dead and leaves a live pid's clone and every non-checkpoint VM alone.
# not-shown: a real Tart host, which needs the Apple-silicon VM pool that the fake tart command stands in for
# mutate: scripts/verify/t3-lifecycle-vm.sh:214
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
sleep 60 &
live=$!
dead_ck="t3-run-000000000000-fresh-$dead-installed"
live_ck="t3-run-000000000000-fresh-$live-installed"
printf '[{"Name":"%s","State":"stopped"},{"Name":"%s","State":"stopped"},{"Name":"ubuntu_new","State":"stopped"},{"Name":"macos-golden","State":"stopped"}]\n' "$dead_ck" "$live_ck" >"$w/list.json"
: >"$w/deleted"

echo "== macOS acquire with a dead-pid clone, a live-pid clone and two unrelated VMs"
HIMMEL_VERIFY_HOME="$w/verify" HIMMEL_TART_BIN="$w/tart" FIXTURE="$w/list.json" DELETED="$w/deleted" \
    bash -c '. "$1" && be_acquire macos-tart' _ "$lib" >/dev/null 2>&1
acquire_rc=$?
kill "$live" 2>/dev/null
wait "$live" 2>/dev/null
[ "$acquire_rc" = 0 ] || fail "the macOS acquire exited $acquire_rc"

echo "deleted:"
sed 's/^/  /' "$w/deleted"
grep -qx "$dead_ck" "$w/deleted" || fail "the dead-pid checkpoint clone $dead_ck was not deleted"
! grep -qx "$live_ck" "$w/deleted" || fail "the live-pid checkpoint clone was deleted"
[ "$(wc -l <"$w/deleted" | tr -d ' ')" = 1 ] || fail "something besides the dead-pid clone was deleted"
echo "EVIDENCE-CLAIM holds"
