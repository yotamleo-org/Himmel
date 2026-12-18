#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016  # `check && ok || bad`: ok() always returns 0; the single-quoted printf formats write sh stubs
set -u
empty_obj='{}'
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
WD="$HERE/pr-poll-watchdog.sh"
T="$(mktemp -d -t pr-poll-watchdog-test.XXXXXX)" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
export PR_POLL_STATE_DIR="$T/pp" CP_STATE_DIR="$T/cp"
mkdir -p "$T/pp" "$T/cp" "$T/consoles"
printf '#!/bin/sh\nprintf "%%s\\n" "$1" >> "%s/pages.log"\n[ ! -f "%s/page-fail" ]\n' "$T" "$T" > "$T/page.sh"
# read-sink-ok: the stub only reads the message file the watchdog hands it, inside this test's temp dir
printf '#!/bin/sh\nprintf "%%s %%s %%s\\n" "$2" "$3" "$(cat "$4")" >> "%s/sends.log"\n[ -f "%s/pp/watchdog.P0.flag" ] && echo seen >> "%s/flagseen.log"\ntrue\n' "$T" "$T" "$T" > "$T/send.sh"
printf '#!/bin/sh\n: > "%s/hang.started"\nexec sleep 100\n' "$T" > "$T/hang.sh"
printf '#!/bin/sh\ncat "%s/threads.json"\n' "$T" > "$T/tl.sh"
printf '#!/bin/sh\n[ -f "%s/unit-failed" ]\n' "$T" > "$T/uf.sh"
export CHIEF_WAIT_PAGE_CMD="$T/page.sh" PR_POLL_T3_SEND="sh $T/send.sh" PR_POLL_THREAD_LIST="sh $T/tl.sh" PR_POLL_UNIT_FAILED="sh $T/uf.sh"
chmod +x "$T/page.sh"
printf '{"threads":[{"threadId":"thr-1","state":"waiting"}]}\n' > "$T/threads.json"

NOW0=2000000
run() { PR_POLL_NOW="$1" bash "$WD" >/dev/null 2>&1; echo $?; }
pages() { [ -f "$T/pages.log" ] && wc -l < "$T/pages.log" | tr -d ' ' || echo 0; }
sends() { [ -f "$T/sends.log" ] && wc -l < "$T/sends.log" | tr -d ' ' || echo 0; }
hb() { printf '{"ts":%s,"last_ok":%s,"cadence_s":60,"repos":["acme/app"],"consecutive_errors":0,"send_errors":%s,"target_errors":%s}\n' "$1" "$1" "${2:-0}" "${3:-$empty_obj}" > "$T/pp/heartbeat.json"; }
chiefs() { printf '{"v":1,"chiefs":%s}\n' "$1" > "$T/cp/chief-target.json"; }
state() { local pend="${1:-}" inf="${2:-}"; [ -n "$pend" ] || pend='[]'; [ -n "$inf" ] || inf='{}'; printf '{"v":1,"open":{},"pending":%s,"inflight_digest":%s}\n' "$pend" "$inf" > "$T/pp/state.json"; }
reset() { rm -f "$T/pages.log" "$T/sends.log" "$T/flagseen.log" "$T/page-fail" "$T/pp/watchdog.state" "$T/pp/watchdog.P0.flag" "$T/unit-failed"; }
T3C='{"c1":{"nwo":"acme/app","mode":"t3","threadId":"thr-1","state":"active","epoch":3,"registered_epoch":1000000}}'
BOTH="{\"c1\":{\"nwo\":\"acme/app\",\"mode\":\"t3\",\"threadId\":\"thr-1\",\"state\":\"active\",\"epoch\":3,\"registered_epoch\":1000000},\"n1\":{\"nwo\":\"acme/app\",\"mode\":\"native-waiter\",\"inbox\":\"$T/consoles/n1.md\",\"state\":\"active\",\"epoch\":2,\"registered_epoch\":1000000},\"p1\":{\"nwo\":\"acme/app\",\"mode\":\"t3\",\"threadId\":\"thr-1\",\"state\":\"pending\",\"epoch\":1,\"registered_epoch\":1000000}}"

reset; chiefs "$T3C"; state; hb $((NOW0 - 9999))
[ "$(run $NOW0)" = 0 ] && [ "$(pages)" = 0 ] && [ "$(sends)" = 0 ] && ok "no enabled flag: a stale heartbeat alerts nobody" || bad "alert without enabled"

: > "$T/pp/enabled"
hb $((NOW0 - 100))
[ "$(run $NOW0)" = 0 ] && [ "$(pages)" = 0 ] && [ ! -e "$T/pp/watchdog.P0.flag" ] && ok "enabled and a fresh heartbeat: nothing" || bad "alert on a fresh heartbeat"

chiefs "$T3C"
hb $((NOW0 - 181))
run $NOW0 >/dev/null
[ "$(pages)" = 1 ] && grep -q 'PR-POLL DOWN' "$T/pages.log" && ok "a heartbeat older than 3 x cadence_s pages once" || bad "down page: $(cat "$T/pages.log" 2>/dev/null)"
[ "$(sends)" = 1 ] && grep -q "^pp1|pollerdown|$((NOW0 - 181)) thr-1 " "$T/sends.log" && ok "the t3 chief gets t3-send under pp1|pollerdown|<last_ok>" || bad "t3 delivery: $(cat "$T/sends.log" 2>/dev/null)"
[ ! -e "$T/pp/watchdog.P0.flag" ] && ok "a t3-only registry writes no flag file" || bad "flag written for a t3 chief"
chiefs "$BOTH"
run $((NOW0 + 300)) >/dev/null
[ "$(pages)" = 1 ] && ok "the same outage does not page again" || bad "repeat page"
[ -f "$T/pp/watchdog.P0.flag" ] && grep -q "last_ok=$((NOW0 - 181))" "$T/pp/watchdog.P0.flag" && ok "a native-waiter chief gets watchdog.P0.flag" || bad "no native flag"
grep -c . "$T/sends.log" | grep -qx 1 && ok "the pending t3 entry and the settled outage get no extra send" || bad "extra sends: $(cat "$T/sends.log")"
run $((NOW0 + 3700)) >/dev/null
[ "$(pages)" = 2 ] && ok "an hourly reminder while it persists" || bad "reminder: $(pages)"

hb $((NOW0 + 3800))
run $((NOW0 + 3800)) >/dev/null
[ ! -e "$T/pp/watchdog.P0.flag" ] && ok "the flag is removed when the poller is healthy again" || bad "flag kept"
hb $((NOW0 + 3800 - 400))
run $((NOW0 + 3900)) >/dev/null
[ "$(pages)" = 3 ] && ok "a new outage pages again" || bad "no page for the new outage: $(pages)"

reset; hb $((NOW0 - 10)); chiefs "$T3C"
: > "$T/unit-failed"
run $NOW0 >/dev/null
[ "$(pages)" = 1 ] && ok "a failed poller unit pages even with a fresh heartbeat" || bad "unit failed: $(pages)"

reset; rm -f "$T/pp/heartbeat.json"; chiefs "$T3C"
run $NOW0 >/dev/null
[ "$(pages)" = 1 ] && ok "enabled with no heartbeat at all is down" || bad "no heartbeat: $(pages)"

reset; hb $((NOW0 - 10)); chiefs "$T3C"
state "[{\"key\":\"k1\",\"chief\":\"c1\",\"at\":$((NOW0 - 1000)),\"class\":\"p1\"}]"
run $NOW0 >/dev/null
[ "$(pages)" = 1 ] && grep -q 'chief c1 (epoch 3)' "$T/pages.log" && grep -q 'register a successor' "$T/pages.log" && ok "a 16-min-old pending item pages once, naming chief and epoch" || bad "stuck page: $(cat "$T/pages.log" 2>/dev/null)"
[ "$(sends)" = 0 ] && ok "an unreachable-target alert is Telegram only" || bad "unreachable alert reached the chief"
rc="$(run $((NOW0 + 60)))"
[ "$rc" = 0 ] && [ "$(pages)" = 1 ] && ok "no repeat inside the hour" || bad "stuck repeat"

reset; hb $((NOW0 - 10)); chiefs "$T3C"
state '[]' "{\"c1\":{\"key\":\"pp1|digest|x\",\"created\":$((NOW0 - 1000))}}"
run $NOW0 >/dev/null
[ "$(pages)" = 1 ] && ok "a 16-min-old inflight digest pages" || bad "inflight page: $(pages)"

reset; state; chiefs "$T3C"; hb $((NOW0 - 10))
state '[{"key":"k1","chief":"c1","at":1999990,"class":"p1"}]'
rc="$(run $NOW0)"
[ "$rc" = 0 ] && [ "$(pages)" = 0 ] && ok "a fresh pending item does not page" || bad "page on a fresh item"

reset; state; chiefs "$T3C"; hb $((NOW0 - 10)) 2 "{\"c1\":{\"epoch\":3,\"consecutive\":2,\"since\":$((NOW0 - 100))}}"
rc="$(run $NOW0)"
[ "$rc" = 0 ] && [ "$(pages)" = 0 ] && ok "a send-failure streak under 15 min does not page" || bad "early send-error page"
hb $((NOW0 + 1000 - 10)) 9 "{\"c1\":{\"epoch\":3,\"consecutive\":9,\"since\":$((NOW0 - 100))}}"
run $((NOW0 + 1000)) >/dev/null
[ "$(pages)" = 1 ] && grep -q 'sends to chief c1 (epoch 3)' "$T/pages.log" && ok "a streak that began over 15 min ago pages once, even if the sampler missed the clean runs" || bad "send-error page: $(cat "$T/pages.log" 2>/dev/null)"
hb $((NOW0 + 1100 - 10)) 0 '{}'
rc1="$(run $((NOW0 + 1100)))"
hb $((NOW0 + 1200 - 10)) 1 "{\"c1\":{\"epoch\":3,\"consecutive\":1,\"since\":$((NOW0 + 1190))}}"
rc="$(run $((NOW0 + 1200)))"
[ "$rc1" = 0 ] && [ "$rc" = 0 ] && [ "$(pages)" = 1 ] && ok "a clean run resets the streak: a new failure starts a new window" || bad "window not reset: $(pages)"

reset; state; chiefs "$BOTH"; hb $((NOW0 - 10)) 7 "{\"n1\":{\"epoch\":2,\"consecutive\":7,\"since\":$((NOW0 - 2000))}}"
run $NOW0 >/dev/null
[ "$(pages)" = 1 ] && grep -q 'sends to chief n1 (epoch 2)' "$T/pages.log" && ! grep -q 'chief c1' "$T/pages.log" && ok "only the failing target is accused; a healthy chief is not, whatever send_errors says" || bad "wrong target accused: $(cat "$T/pages.log" 2>/dev/null)"
reset; state; chiefs "$T3C"; hb $((NOW0 - 10)) 7 "{\"c1\":{\"epoch\":2,\"consecutive\":7,\"since\":$((NOW0 - 2000))}}"
rc="$(run $NOW0)"
[ "$rc" = 0 ] && [ "$(pages)" = 0 ] && ok "a failure streak recorded for an earlier epoch is not held against the successor" || bad "stale-epoch page: $(cat "$T/pages.log" 2>/dev/null)"

reset; chiefs "$T3C"; state; hb $((NOW0 - 10))
printf '{"threads":[{"threadId":"thr-1","state":"settled"}]}\n' > "$T/threads.json"
rc="$(run $NOW0)"
[ "$rc" = 0 ] && [ "$(pages)" = 0 ] && ok "a settled target thread does not page at first sight" || bad "early thread page"
hb $((NOW0 + 1000 - 10))
run $((NOW0 + 1000)) >/dev/null
[ "$(pages)" = 1 ] && grep -q 'thread thr-1 is settled' "$T/pages.log" && ok "a settled mode=t3 target pages after 15 min" || bad "thread page: $(cat "$T/pages.log" 2>/dev/null)"
printf '{"threads":[{"threadId":"thr-1","state":"waiting"}]}\n' > "$T/threads.json"

reset; state; hb $((NOW0 - 10))
chiefs "{\"n9\":{\"nwo\":\"acme/app\",\"mode\":\"native-waiter\",\"inbox\":\"$T/consoles/n9.md\",\"state\":\"pending\",\"epoch\":4,\"registered_epoch\":$((NOW0 - 1700))}}"
rc="$(run $NOW0)"
[ "$rc" = 0 ] && [ "$(pages)" = 0 ] && ok "a 28-min pending native entry does not page" || bad "early pending page"
hb $((NOW0 + 200 - 10))
run $((NOW0 + 200)) >/dev/null
[ "$(pages)" = 1 ] && grep -q 'native chief n9 (epoch 4)' "$T/pages.log" && ok "a 31-min pending native entry pages once" || bad "pending page: $(cat "$T/pages.log" 2>/dev/null)"

reset; hb $((NOW0 - 100)); chiefs "$T3C"; state
rm -f "$T/pp/enabled"
rc="$(run $NOW0)"
[ "$rc" = 0 ] && [ "$(pages)" = 0 ] && [ ! -e "$T/pp/watchdog.P0.flag" ] && ok "disabling the poller silences the watchdog and clears its flag" || bad "alert after disable"

: > "$T/pp/enabled"
reset; chiefs "$T3C"; state; hb $((NOW0 - 181))
: > "$T/page-fail"
run $NOW0 >/dev/null
rm -f "$T/page-fail"
run $((NOW0 + 300)) >/dev/null
[ "$(pages)" = 2 ] && ok "a failed page is retried at the next run, not suppressed for the hour" || bad "failed page not retried: $(pages)"
rc="$(run $((NOW0 + 600)))"
[ "$rc" = 0 ] && [ "$(pages)" = 2 ] && ok "a page that went out is not repeated inside the hour" || bad "repeat after a good page: $(pages)"

reset; chiefs "$BOTH"; state; hb $((NOW0 - 181))
run $NOW0 >/dev/null
[ "$(sends)" = 1 ] && [ -s "$T/flagseen.log" ] && ok "watchdog.P0.flag is published before the t3 send" || bad "flag not present at send time: sends=$(sends) seen=$(cat "$T/flagseen.log" 2>/dev/null)"

reset; chiefs "$T3C"; state; hb $((NOW0 - 10))
rm -f "$T/hang.started"
t_start="$(date +%s)"
rc="$(PR_POLL_UNIT_FAILED="sh $T/hang.sh" run $NOW0)"
t_took=$(( $(date +%s) - t_start ))
[ "$rc" = 0 ] && [ "$(pages)" = 0 ] && [ -e "$T/hang.started" ] && [ "$t_took" -ge 15 ] && [ "$t_took" -lt 40 ] && ok "a hung unit probe started, was cut at its deadline (${t_took}s) and reads as unknown (no page)" || bad "hung probe: rc=$rc pages=$(pages) started=$([ -e "$T/hang.started" ] && echo yes || echo no) took=${t_took}s"

UNITS="$HERE/../station-ops/units"
for u in himmel-pr-poll.service himmel-pr-poll-watchdog.service; do
    miss=""
    for v in PR_POLL_GH PR_POLL_T3_SEND PR_POLL_THREAD_LIST PR_POLL_T3_FAIL_ROWS PR_POLL_SYSTEMCTL PR_POLL_UNIT_FAILED PR_POLL_NOW CHIEF_WAIT_PAGE_CMD PR_POLL_STATE_DIR CP_STATE_DIR; do
        grep -E '^UnsetEnvironment=' "$UNITS/$u" | grep -qw "$v" || miss="$miss $v"
    done
    [ -z "$miss" ] && ok "$u strips the command seams the env file could inject" || bad "$u leaves seams settable:$miss"
done

if command -v node >/dev/null 2>&1; then
    node --test "$HERE/pr-transition-poll.test.mjs" > "$T/node-suite.log" 2>&1 && ok "the poller node suite (pr-transition-poll.test.mjs) passes" || bad "poller node suite: $(tail -20 "$T/node-suite.log")"
else
    bad "node is required for pr-transition-poll.test.mjs"
fi
echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
