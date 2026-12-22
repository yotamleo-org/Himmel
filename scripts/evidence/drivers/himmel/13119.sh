#!/usr/bin/env bash
# verify: fix
# evidence: t3-in-vm.sh run with its default worker launches a T3 thread and passes only when that thread sees both HIMMEL_CONSOLE_LEG=1 and HIMMEL_WORKER=1; a T3 instance that blanks HIMMEL_WORKER exits 1 and still removes the isolated guest dir, stops every guest T3 process and drops the lease.
# mutate: scripts/vm/t3-in-vm.sh::worker lost HIMMEL_WORKER=1
set -u
# not-shown: a real leased VM clone running a real T3 Code build, which need the station VM pool that the local exec seam and fake t3 stand in for (https://github.com/yotamleo-org/Himmel)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="${EVIDENCE_REPO:-$(pwd)}"
script="$ROOT/scripts/vm/t3-in-vm.sh"
[ -f "$script" ] || fail "t3-in-vm.sh is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-13119.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'pkill -f -- "--base-dir $w" 2>/dev/null; rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/bin"

cat >"$w/exec" <<'EOF'
#!/usr/bin/env bash
HOME="$EV_HOME" exec bash -c "$7"
EOF
cat >"$w/lease" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >>"$EV_LEASES"
EOF
cat >"$w/bin/t3" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    --version) echo "0.0.0-fake" ;;
    serve)
        printf 'export HIMMEL_CONSOLE_LEG=%q HIMMEL_WORKER=%q\n' "${HIMMEL_CONSOLE_LEG:-}" "${HIMMEL_WORKER:-}" >"$3/fake-server.env"
        echo "Listening on 127.0.0.1:$5"; while :; do sleep 1; done ;;
    thread)
        tool="${4##*: bash }"
        . "${@: -1}/fake-server.env"
        [ -z "${EV_BLANK:-}" ] || export "$EV_BLANK="
        bash "$tool" >/dev/null ;;
esac
EOF
chmod +x "$w/exec" "$w/lease" "$w/bin/t3"

drive() {
    EV_HOME="$w/home" EV_LEASES="$w/leases" HOME="$w/home" PATH="$w/bin:$PATH" \
        HIMMEL_T3_VM_EXEC="$w/exec" HIMMEL_T3_VM_LEASE="$w/lease" \
        bash "$script" run --vm himmel-gui-1 --userdata-dir "$w/guest/t3vm-ev" 2>&1
}
mkdir -p "$w/guest"

out="$(drive)" || fail "a worker with both markers did not pass: $out"
grep -q "PROBE-MARKERS ok" <<<"$out" || fail "the passing run never reported the markers"
[ ! -e "$w/guest/t3vm-ev" ] || fail "the passing run left the isolated dir"
echo "both markers: pass"

: >"$w/leases"
out="$(EV_BLANK=HIMMEL_WORKER drive)"
rc=$?
[ "$rc" = 1 ] || fail "the default worker on a T3 instance that blanks HIMMEL_WORKER exited $rc, wanted 1"
grep -q "worker lost HIMMEL_WORKER=1" <<<"$out" || fail "the failure does not name HIMMEL_WORKER"
[ ! -e "$w/guest/t3vm-ev" ] || fail "the failed run left the isolated dir"
! pgrep -f -- "--base-dir $w" >/dev/null || fail "the failed run left a guest T3 process"
[ "$(tr '\n' ',' <"$w/leases")" = "take,drop," ] || fail "the failed run did not take then drop the lease"
echo "lost HIMMEL_WORKER: exit 1, torn down"
echo "EVIDENCE-CLAIM holds"
exit 0
