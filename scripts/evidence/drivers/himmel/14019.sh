#!/usr/bin/env bash
# evidence: own-test-run.sh ends a hanging test script with its child, refuses another session's number and an unknown one, and leaves a neighbour with the same command line alone.
# verify: feature
# mutate: scripts/lib/own-test-run.sh::if [ "${text%%$'\n'*}" != "session=$SESSION" ]; then::+2
# not-shown: the systemd scope (the sandbox has no user bus, so the process group is shown), macOS, and an agent's real hanging suite (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
for RUN in scripts/lib/own-*-run.sh; do break; done
SID=CLAUDE_CODE_SESSION_ID
[ -f "$RUN" ] || fail "there is no script that ends one's own test run"

T="$(mktemp -d "${TMPDIR:?}/ev14019.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox, without the shared lib
neighbour="" neighbour_child=""
trap '[ -z "$neighbour" ] || kill -KILL "$neighbour" "$neighbour_child" 2>/dev/null; rm -rf "$T"' EXIT
mkdir -m 700 "$T/root"
export HIMMEL_TMP_ROOT="$T/root" "$SID"=session-a
cat > "$T/hangs.sh" <<'EOF'
sleep 300 &
echo "$!" > "$1/child"
echo "$$" > "$1/self"
wait
EOF
state() { case "$(ps -p "$1" -o stat= 2>/dev/null)" in ''|Z*) echo gone ;; *) echo alive ;; esac; }
until_file() {
    local i=0
    while [ "$i" -lt 300 ] && [ ! -s "$1" ]; do sleep 0.1; i=$((i + 1)); done
    [ -s "$1" ] || fail "$1 was never written"
}

bash -- "$T/hangs.sh" "$T" > /dev/null 2>&1 &
neighbour=$!
disown "$neighbour"
until_file "$T/self"
neighbour_child="$(cat "$T/child")"
rm -f "$T/self" "$T/child"
bash "$RUN" start "$T/hangs.sh" "$T" > /dev/null 2> "$T/err" &
disown $!
until_file "$T/self"
i=0
number=""
while [ "$i" -lt 300 ] && [ -z "$number" ]; do
    number="$(sed -n 's/^own-test-run: run \([0-9]*\); end it with.*/\1/p' "$T/err")"
    [ -n "$number" ] || sleep 0.1
    i=$((i + 1))
done
[ -n "$number" ] || fail "the run got no number"
self="$(cat "$T/self")"
child="$(cat "$T/child")"

rc=0
env "$SID"=session-b bash "$RUN" end "$number" > /dev/null 2>&1 || rc=$?
echo "another session: rc=$rc, the run is $(state "$self")"
[ "$rc" = 2 ] && [ "$(state "$self")" = alive ] || fail "another session's number was not refused"
rc=0
bash "$RUN" end 1 > /dev/null 2>&1 || rc=$?
echo "unknown number: rc=$rc, the run is $(state "$self")"
[ "$rc" = 2 ] && [ "$(state "$self")" = alive ] || fail "an unknown number was not refused"
rc=0
bash "$RUN" end "$number" > /dev/null 2>&1 || rc=$?
i=0
while [ "$i" -lt 100 ] && [ "$(state "$self") $(state "$child")" != "gone gone" ]; do sleep 0.1; i=$((i + 1)); done
echo "own number: rc=$rc, script $(state "$self"), child $(state "$child"), neighbour $(state "$neighbour")"
[ "$rc $(state "$self") $(state "$child")" = "0 gone gone" ] || fail "the hanging run was not ended whole"
[ "$(state "$neighbour")" = alive ] || fail "the neighbour was ended too"
echo "EVIDENCE-CLAIM holds"
