#!/usr/bin/env bash
# evidence: When a commit changes any of the nine files the bypass launcher holds in memory, a launcher run as the service unit exits 75 by itself, so the service manager starts the new code; a request waiting for the operator's answer is settled first. The update check sees a change to any of the nine, not only three.
# verify: fix
# mutate: scripts/station-ops/bypass-launchd.sh::then self_restart || tell_held;
# not-shown: a real service manager acting on exit 75 (https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html#Restart=), a real Telegram message, a worker launch, and the 150 s wait between restarts, which this driver sets to 0
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
src="$PWD"
for t in git jq python3; do command -v "$t" >/dev/null 2>&1 || setup "$t is missing"; done
[ -f "$src/scripts/station-ops/bypass-launchd.sh" ] || setup "the launcher is absent"

w="$(mktemp -d "${TMPDIR:?}/ev-10860.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
w="$(cd "$w" && pwd -P)"
DPID=""
trap '[ -z "$DPID" ] || kill "$DPID" 2>/dev/null; rm -rf "$w"' EXIT
R="$w/repo" B="$w/bucket" Q="$w/bucket/bypass-queue"
OPS=scripts/station-ops
FILES="$OPS/bypass-launchd.sh $OPS/bypass-flag-tiers.tsv scripts/himmelctl/lib/bypass-flags.json scripts/hooks/t3-maintainer-lib.sh
scripts/lib/load-dotenv.sh scripts/lib/himmel-secrets scripts/lib/test-run-guard scripts/lib/himmel-tmp.sh scripts/lib/portable-timeout.sh"
mkdir -p "$R" "$Q" "$w/bin" "$w/home" "$w/bridge" "$w/run"
put() { mkdir -p "$R/${1%/*}"; cp "$src/$1" "$R/$1" || setup "cannot copy $1"; }
for f in $FILES $OPS/bypass-service.sh scripts/lanes/routing-table.json; do put "$f"; done
cp -R "$src/$OPS/units" "$R/$OPS/units" || setup "cannot copy the units"
for f in "$src"/scripts/lib/shims/*; do put "scripts/lib/shims/${f##*/}"; done
g() { git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.name=t -c user.email=t@invalid -C "$R" "$@"; }
{ g init -q && g add -A && g commit -q -m base; } || setup "cannot build the fixture checkout"
printf '{"allowFrom": ["4242"]}\n' > "$w/access.json"
: > "$w/bridge/inbound.jsonl"

cat > "$w/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
case "$*" in *MainPID*) cat "$EV_DIR/pid" ;; esac
STUB
cat > "$w/bin/launchctl" <<'STUB'
#!/usr/bin/env bash
echo "	pid = $(cat "$EV_DIR/pid")"
STUB
printf '#!/usr/bin/env bash\n' > "$w/bin/loginctl"
cat > "$w/bin/getent" <<'STUB'
#!/usr/bin/env bash
echo "t:x:1:1::$EV_DIR/home:/bin/bash"
STUB
cat > "$w/bin/dscl" <<'STUB'
#!/usr/bin/env bash
echo "NFSHomeDirectory: $EV_DIR/home"
STUB
cat > "$w/bin/send" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$EV_DIR/sent"
STUB
chmod +x "$w/bin/"*
export EV_DIR="$w"

start() {
    rm -f "$Q/.loaded"
    # shellcheck disable=SC2016
    env -u CLAUDECODE -u NOTIFY_SOCKET -u INVOCATION_ID -u XPC_SERVICE_NAME BYPASSD_SERVICE=1 BYPASSD_CHILD_PASS=EV_DIR BYPASSD_SEND="$w/bin/send" \
        BYPASSD_POLL=0.1 BYPASSD_RESTART_WAIT=0 HIMMEL_TEST_FIXTURE=1 HIMMEL_ROUTE_GRANTS="$w/grants" BRIDGE_ROOT="$w/bridge" \
        TELEGRAM_ACCESS_PATH="$w/access.json" XDG_RUNTIME_DIR="$w/run" PATH="$w/bin:$PATH" \
        bash -c 'echo $$ > "$EV_DIR/pid"; exec /bin/bash -p "$@"' _ "$R/$OPS/bypass-launchd.sh" --bucket "$B" --until forever > "$w/out" 2>&1 &
    DPID=$!
    for _ in $(seq 150); do [ -s "$Q/.loaded" ] && return 0; sleep 0.1; done
    cat "$w/out"; setup "the launcher did not start"
}
change() { printf '\n' >> "$R/$1"; g commit -q -am "change $1" || setup "cannot commit"; }
wait_exit() {
    for _ in $(seq 100); do kill -0 "$DPID" 2>/dev/null || break; sleep 0.1; done
    if kill -0 "$DPID" 2>/dev/null; then RC="none, it still runs the old code after 10 s"; return 1; fi
    wait "$DPID"; RC=$?; DPID=""
    [ "$RC" -eq 75 ]
}
service() {
    env -u CLAUDECODE -u HANDOVER_DIR HOME="$w/home" TELEGRAM_ACCESS_PATH="$w/access.json" PATH="$w/bin:$PATH" BYPASSD_SERVICE_OS=Linux \
        bash "$R/$OPS/bypass-service.sh" "$@" 2>&1
}
update_check() { service restart-if-changed --check; }
service on --bucket "$B" > "$w/on.out" || { cat "$w/on.out"; setup "the service did not turn on"; }

echo "1. an idle launcher, one commit to each file it holds in memory"
for f in $FILES; do
    start
    before="$(update_check)"
    change "$f"
    seen="$(update_check)"
    wait_exit; ok=$?
    printf '   %-24s update check: %s -> %s; launcher exit: %s\n' "${f##*/}" "$before" "$seen" "$RC"
    [ "$before" = current ] || fail "the update check does not call an unchanged launcher current"
    [ "$seen" = "would restart" ] || fail "the update check misses a change to ${f##*/}"
    [ "$ok" -eq 0 ] || fail "the launcher did not restart itself after ${f##*/} changed"
done

echo "2. the same change while a request waits for the operator's answer"
printf '%s\n' kind=route-step ticket=ACME-1 leg=N1 rule=W5 rung=top:medium "reason=a restart demo" chief=ACME-chief > "$Q/step.req"
start
for _ in $(seq 100); do grep -qs 'grant route step' "$w/sent" && break; sleep 0.1; done
code="$(sed -n 's/^go \([A-Z2-9]*\) .*grant route step.*/\1/p' "$w/sent" | tail -n 1)"
[ -n "$code" ] || fail "the request was not asked"
change "$OPS/bypass-flag-tiers.tsv"
sleep 2
kill -0 "$DPID" 2>/dev/null || fail "the launcher stopped in the middle of a request"
echo "   2 s after the change: the launcher still runs and the request is still open"
printf '{"from": 4242, "chat_id": 4242, "text": "no %s", "forwarded": false}\n' "$code" >> "$w/bridge/inbound.jsonl"
wait_exit || fail "the launcher did not restart after the request was answered (exit: $RC)"
[ -f "$Q/step.req.no" ] || fail "the answer to the request was lost"
echo "   after the answer: the request is recorded as answered; launcher exit: $RC"
echo "EVIDENCE-CLAIM holds"
