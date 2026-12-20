#!/usr/bin/env bash
# evidence: t3-send.sh caps its first thread lookup and its send at 20 s by default with or without GNU timeout, and normalises a padded or junk T3_SEND_TIMEOUT; the chief waiter still wakes on a merged or closed watched PR outside the live poller's open set and reads a covered row from the poller, not over REST.
# not-shown: a live T3 server or a live GitHub (https://docs.github.com/en/rest/pulls), which stubs stand in; the inotifywait wake and the thread list query, merged earlier
# verify: fix
# mutate: scripts/t3/t3-send.sh:57
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
REPO="$PWD"
SEND="$REPO/scripts/t3/t3-send.sh"
KIT="$REPO/scripts/handover"
WAIT="$KIT/chief-kit/chief-wait.sh"

. "$REPO/scripts/lib/prim.sh" || fail "no scripts/lib/prim.sh"
W="$(tmpdir)" || fail "no scratch"
trap 'rm -rf "$W"' EXIT
REAL_TIMEOUT="$(command -v timeout)" || fail "no timeout binary"

cat > "$W/t3" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
    "thread list") [ -z "${LIST_SLEEP:-}" ] || exec sleep "$LIST_SLEEP"
        printf '[{"threadId":"id-a","title":"alpha","status":"idle","settled":false}]\n' ;;
    "thread send") cat > /dev/null; echo sent >> "$SENDS"
        [ -z "${SEND_SLEEP:-}" ] || exec sleep "$SEND_SLEEP" ;;
esac
EOF
mkdir -p "$W/capbin" "$W/nobin" "$W/t3home/userdata"
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1" = --version ] || echo "$*" >> "$CAPLOG"\nexec "%s" "$@"\n' "$REAL_TIMEOUT" > "$W/capbin/timeout"
printf '#!/bin/sh\nexit 1\n' > "$W/nobin/timeout"
cp "$W/nobin/timeout" "$W/nobin/gtimeout"
chmod +x "$W/t3" "$W/capbin/timeout" "$W/nobin/timeout" "$W/nobin/gtimeout"
printf '{"providerInstances":{}}\n' > "$W/t3home/userdata/settings.json"
printf 'wake\n' > "$W/msg"

send() {
    local name="$1" bin="$2"; shift 2
    : > "$W/$name.sends"
    env -u T3_SEND_TIMEOUT -u T3M_DB PATH="$W/$bin:$PATH" T3_SEND_BIN="$W/t3" T3_SEND_PROJECT="$W" T3CODE_HOME="$W/t3home" \
        T3_SEND_LEDGER="$W/$name.ledger" T3_SEND_LOCKDIR="$W/$name.locks" T3_SEND_DB="$W/none.sqlite" SENDS="$W/$name.sends" CAPLOG="$W/$name.caps" \
        "$@" bash "$SEND" id-a "$W/msg" > "$W/$name.out" 2>&1
}
stuck() {
    local name="$1" bin="$2" var="$3" start=$SECONDS rc
    send "$name" "$bin" T3_SEND_TIMEOUT=1 "$var=12"
    rc=$?
    echo "$rc $((SECONDS - start))" > "$W/$name.res"
}

cat > "$W/tick.sh" <<'EOF'
#!/usr/bin/env bash
echo 'TICK 03:00 hb=1m workers=N1:FRESH livestate=ok procs=2 models=x ceiling=ok atq=0 suites=0alive/0dead prs=#10 bank=5h8/wk15/codex=? fill=40 tails=quiet inbox=none tick=UNKNOWN fleet=3/15 capacity=ok gql=4000/04:00 orphans=none nonces=ok legset=ok board=ok denials=none or=skip fails=none'
EOF
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$W/bank.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/no-op.sh"
cat > "$W/gh.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_CALLS"
case "$*" in
    *reviews*) printf '[]\n' ;;
    *) printf '{"head":{"sha":"%s"},"comments":1,"review_comments":0,"state":"closed","merged":%s}\n' "$(printf 'a%.0s' $(seq 1 40))" "$PR_MERGED" ;;
esac
EOF
chmod +x "$W/gh.sh"
HEADA="$(printf 'a%.0s' $(seq 1 40))"
HEADB="$(printf 'b%.0s' $(seq 1 40))"

waiter() {
    local name="$1" open="$2" merged="$3" d="$W/$1" pid n=0
    mkdir -p "$d/consoles" "$d/cp" "$d/pp"
    : > "$d/consoles/c.md"
    printf '# chief\n\n## Results\n' > "$d/chief.md"
    printf '# worker\n\n## Results\n- 09:00 LIVE\n' > "$d/ACME-1-N1-a.md"
    printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}],"watch":[{"pr":7,"head":"%s","comments":1,"reviews":0,"repo":"acme/app","state":"open"}]}\n' "$d/ACME-1-N1-a.md" "$HEADA" > "$d/chief.fleet.json"
    printf '{"v":1,"chiefs":{"n1":{"nwo":"acme/app","mode":"native-waiter","inbox":"%s","state":"active","epoch":1,"press":"chief","primary":true,"token_sha256":"x"}}}\n' "$d/consoles/c.md" > "$d/cp/chief-target.json"
    : > "$d/pp/enabled"
    printf '{"ts":%s,"cadence_s":60,"repos":["acme/app"]}\n' "$(date +%s)" > "$d/pp/heartbeat.json"
    local pp_state="$d/pp/state.json"
    printf '{"v":1,"open":{"acme/app":%s}}\n' "$open" > "$pp_state"
    env -u HIMMEL_FLAG_AUTO_GO -u HIMMEL_CP_TOKEN_FILE \
        CHIEF_WAIT_TICK="$W/tick.sh" CHIEF_WAIT_USAGE="$W/bank.sh" CHIEF_WAIT_INTERVAL=1 CHIEF_WAIT_POLL_SEC=0.2 CHIEF_WAIT_FAIL_WAKE=1000 \
        CHIEF_WAIT_DISPATCH="$W/no-dispatch.sh" CHIEF_WAIT_BUDGET="$W/no-op.sh" WAIT_SWEEP_CMD="$W/no-op.sh" WAIT_FOCUS_CMD="$W/no-op.sh" \
        CHIEF_WAIT_PAGE_CMD="$W/no-op.sh" CHIEF_WAIT_PAGE_TIMEOUT=2 HIMMEL_DENIAL_ACK_DIR="$d/acks" HIMMEL_CONFIG_DIR="$d/no-conf" \
        CHIEF_WAIT_GH="$W/gh.sh" CHIEF_WAIT_PR_WATCH_SEC=0 CP_STATE_DIR="$d/cp" PR_POLL_STATE_DIR="$d/pp" GH_CALLS="$d/gh.calls" PR_MERGED="$merged" \
        bash "$WAIT" "$d/consoles/c.md" --doc "$d/chief.md" --workers-from "$d/chief.fleet.json" > "$d/out" 2>&1 &
    pid=$!
    while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 80 ]; do sleep 0.1; n=$((n + 1)); done
    kill "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
}

send cap capbin &
send cap05 capbin T3_SEND_TIMEOUT=05 &
send capjunk capbin T3_SEND_TIMEOUT=junk &
stuck s-send nobin SEND_SLEEP &
stuck s-look-gnu capbin LIST_SLEEP &
stuck s-look-bare nobin LIST_SLEEP &
waiter merged '{}' true &
waiter closed '{}' false &
waiter covered "{\"7\":{\"head\":\"$HEADB\",\"routed\":\"n1\",\"routed_epoch\":1}}" false &
wait

cap_of() { sed -nE 's/^-k 5 ([^ ]+) .* thread (list|send) .*/\2=\1s/p' "$W/$1.caps" 2>/dev/null | head -n 2 | tr '\n' ' '; }
caps="$(cap_of cap)"
echo "1. default caps: ${caps:-none}"
[ "$caps" = "list=20s send=20s " ] || fail "the lookup and the send are not both capped at 20 s by default"
for v in cap05:5 capjunk:20; do
    got="$(cap_of "${v%:*}")"
    echo "1. ${v%:*} probe caps: ${got:-none}"
    [ "$got" = "list=${v#*:}s send=${v#*:}s " ] || fail "a ${v%:*} timeout is not normalised"
done

for name in s-send s-look-gnu s-look-bare; do
    read -r rc secs < "$W/$name.res" || fail "no result for $name"
    n="$(grep -c sent "$W/$name.sends")"
    echo "2. stuck call $name: exit $rc after ${secs}s, $n send"
    [ "$rc" -eq 1 ] && [ "$secs" -lt 9 ] || fail "$name was not capped"
    case "$name" in s-look-*) [ "$n" -eq 0 ] || fail "$name sent after a stuck lookup" ;; esac
done

for word in merged closed; do
    line="$(grep -m 1 "^WAKE pr-watch 7 .*state open→$word" "$W/$word/out")"
    echo "3. $word PR: ${line:-no wake}"
    [ -n "$line" ] || fail "a $word watched PR did not wake the waiter"
done

line="$(grep -m 1 '^WAKE pr-watch 7 .*head aaaaaaa→bbbbbbb' "$W/covered/out")"
calls="$(wc -l 2>/dev/null < "$W/covered/gh.calls" || echo 0)"
echo "4. covered row: ${line:-no wake}, $((calls)) REST calls"
[ -n "$line" ] && [ "$((calls))" -eq 0 ] || fail "the covered row was not read from the poller alone"

echo "EVIDENCE-CLAIM holds"
