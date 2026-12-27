#!/usr/bin/env bash
# evidence: local work that is slower than the old 150 s limit still gets its verdict from ready-check.sh, a GitHub read that timed out ends the run at once and is named, and a run cut by the limit no longer blames a GitHub read.
# verify: fix
# mutate: scripts/handover/chief-kit/ready-check.sh::rcd_s="${READY_CHECK_DEADLINE:-
# not-shown: real minutes and a real station load; the timeout stand-in runs 15 times as fast (https://www.gnu.org/software/coreutils/timeout)
# shellcheck disable=SC2015
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src=scripts/handover/chief-kit/ready-check.sh
[ -f "$src" ] || fail "ready-check.sh is absent"
w="$(mktemp -d "${TMPDIR:?}/rc-11402.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/scripts/handover/chief-kit" "$w/bin" "$w/quota" "$w/tmp"
cp -R scripts/lib "$w/scripts/lib"
kit="$w/scripts/handover/chief-kit"

awk '/^usage\(\) \{/ { exit } { print }' "$src" > "$kit/ready-check.sh"
grep -q '_READY_CHECK_ARMED=1' "$kit/ready-check.sh" || fail "the wrapper of ready-check.sh was not found"
cat >> "$kit/ready-check.sh" <<'EOF'
case "$WORK" in
    slow) sleep 14; echo "READY-CHECK PASS" ;;
    read) printf 'read graphql stall\n' >> "$GH_READ_REFUSED_FILE"; sleep 40; exit 1 ;;
    hang) sleep 40 ;;
esac
EOF
real="$(command -v timeout || command -v gtimeout)"
[ -n "$real" ] || fail "no GNU timeout"
cat > "$w/bin/timeout" <<EOF
#!/usr/bin/env bash
[ "\$1" = -k ] || exec "$real" "\$@"
n="\$3"; shift 3
exec "$real" -k 5 "\$((n / 15))" "\$@"
EOF
chmod +x "$w/bin/timeout"

one() {
    WORK="$1" TMPDIR="$w/tmp" HIMMEL_QUOTA_DIR="$w/quota" GHQ_REPO=o/r PATH="$w/bin:$PATH" READY_CHECK_DEADLINE="$2" \
        bash "$kit/ready-check.sh" 77 1111111111111111111111111111111111111111 > "$w/$1" 2>&1
    echo "$?" > "$w/$1.rc"
}
one slow "" & one hang 30 &
t0=$SECONDS
one read ""
took=$((SECONDS - t0))
wait

echo "local work of 14 s, 210 s at real speed: exit $(cat "$w/slow.rc"), $(cat "$w/slow")"
[ "$(cat "$w/slow.rc")" = 0 ] && grep -qx 'READY-CHECK PASS' "$w/slow" || fail "slow local work lost its verdict"
[ "$(cat "$w/read.rc")" = 2 ] && grep -q '^GH-STALL ' "$w/read" || fail "a timed-out read is not named"
[ "$took" -lt 8 ] || fail "a timed-out read did not end the run"
echo "a timed-out read: exit 2, named, the run ended at once"
[ "$(cat "$w/hang.rc")" = 2 ] && grep -q 'no verdict within the 30 s deadline' "$w/hang" || fail "a hung local step was not cut"
! grep -q 'read stalled' "$w/hang" || fail "the cut of a hung local step blames a GitHub read"
echo "a hung local step: exit 2, cut by the limit, no GitHub read blamed"
echo "EVIDENCE-CLAIM holds"
