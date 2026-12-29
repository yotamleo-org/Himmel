#!/usr/bin/env bash
# evidence: A stop that lands while the chief waiter is already on its way out no longer costs it its last note and its last line.
# verify: fix
# mutate: scripts/handover/chief-kit/chief-wait.sh::trap "" TERM INT HUP;
# not-shown: a stop during a slow sample with a slow clock, the INT and HUP signals, the waiter's own test files, and macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
kit="$PWD/scripts/handover/chief-kit"
src="$kit/test-chief-wait-b.sh"
[ -f "$src" ] || fail "no waiter suite at this ref"
tmp="$(mktemp -d "${TMPDIR:?}/ev-11510.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT

{
    awk '/^reset_stub$/ { exit } { print }' "$src"
    awk '/^vmrun_line\(\) \{/ { print; exit }' "$src"
    cat <<'SCENARIO'
mkdir -p "$WORK/holdbin"
cat > "$WORK/holdbin/awk" <<EOF
#!/usr/bin/env bash
case "\${!#}" in *.wait.digest) : > "$WORK/holdbin/held"; n=0; while [ ! -e "$WORK/holdbin/sent" ] && [ \$n -lt 600 ]; do sleep 0.05; n=\$((n + 1)); done; sleep 1 ;; esac
exec "$(command -v awk)" "\$@"
EOF
chmod +x "$WORK/holdbin/awk"
reset_stub
vmrun_line ok:2/2,busy=0
I="$(new_inbox sig-exit)"
PATH="$WORK/holdbin:$PATH" start "$I" "$WORK/sig-exit.out" --workers "N1.md"
wait_hb "$I" || fail "no baseline heartbeat"
printf 'N1 handled -\n' > "$I.wait.digest"
tick_line "N1:FRESH" "ok"
vmrun_line DEAD
n=0
while [ "$n" -lt 400 ] && [ ! -e "$WORK/holdbin/held" ]; do sleep 0.05; n=$((n + 1)); done
[ -e "$WORK/holdbin/held" ] && echo "the waiter is on its way out"
kill -TERM "$WPID" 2>/dev/null && : > "$WORK/holdbin/sent" && echo "the stop was sent while it was held"
n=0
while [ "$n" -lt 600 ] && kill -0 "$WPID" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
kill -0 "$WPID" 2>/dev/null && { stop_waiter "$WPID"; echo "the waiter did not end"; }
echo "last note: $(tail -n 1 "$I.wait" 2>&1)"
echo "last lines printed: $(grep -c '^absorbed since last wake' "$WORK/sig-exit.out")"
SCENARIO
} > "$tmp/slice.sh"

grep -q 'sig-exit' "$tmp/slice.sh" || fail "the scenario was not written"
sed "s|^HERE=.*|HERE='$kit'|" "$tmp/slice.sh" > "$tmp/run.sh"
out="$(bash "$tmp/run.sh" 2>&1)"
printf '%s\n' "$out" | sed 's/^/| /' | cut -c1-200

grep -qx 'the waiter is on its way out' <<< "$out" || fail "the waiter never reached its exit step"
grep -qx 'the stop was sent while it was held' <<< "$out" || fail "the stop was not sent while the waiter was on its way out"
if grep -qx 'the waiter did not end' <<< "$out"; then fail "the waiter did not end after the stop"; fi
grep -q '^last note: .*state=exited exit=wake-tick' <<< "$out" || fail "the stop cost the waiter its last note"
grep -qx 'last lines printed: 1' <<< "$out" || fail "the stop cost the waiter its last printed line"
echo "EVIDENCE-CLAIM holds"
