#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2154,SC2034
# scripts/handover/chief/test-chief-b.sh — RED/GREEN suite for chief.sh
#
# Every case runs against a TEMP handover root AND a throwaway fixture
# "repo" (a fresh `git init` holding REAL copies of scripts/handover,
# scripts/lib and docs/handover, the rest of scripts/ and docs/ symlinked
# back to this checkout's real ones): chief.sh resolves its own "repo"
# from its OWN location (`git -C $HERE rev-parse --git-common-dir`),
# never the cwd, and git resolves a symlinked dir
# physically -- so a symlinked scripts/ would resolve to this checkout's
# PRIMARY, whose path lives under this operator's real home directory, embed
# it into every doc chief.sh writes and trip the private-string-leak check
# (case 8). The suite runs chief.sh from the fixture's copy, so the
# resolved repo path is a clean temp path.
#
# Platform guard: POSIX bash 3.2+; exercises chief.sh, whose --arm
# launches through konsole (Linux/KDE) or the konsole-macos.sh shim on
# macOS (see chief.sh's own header) — same platform scope.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=testlib-chief.sh
. "$HERE/testlib-chief.sh"

bus79="$tmp/bus79"; mkdir -p "$bus79"
cat > "$bus79/arm.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = --role ] && shift 2
printf 'bus_name=%s extra=%s bind=%s\n' "${HIMMEL_BUS_NAME:-<unset>}" "${HIMMEL_BUS_EXTRA:-<unset>}" "${HEADED_ARM_BUS:-<unset>}" >> "$5"
printf 'override=%s\n' "${HIMMEL_LAUNCH_UNBOUND_OK:-<unset>}" >> "$5"
STUB
cat > "$bus79/bus" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/calls"
[ -n "${BUS79_HANG:-}" ] && exec sleep 120
if [ -n "${BUS79_HELD:-}" ]; then
  echo "name already registered: $2 (live holder pid 4242)" >&2
  exit 1
fi
if [ -n "${BUS79_FAIL:-}" ] && { [ -z "${BUS79_FAIL_VERB:-}" ] || [ "$1" = "$BUS79_FAIL_VERB" ]; }; then
  echo "stub bus: $1 refused" >&2
  exit 1
fi
exit 0
STUB
for v79 in in out; do
  if [ "$v79" = in ]; then n79='["qmd","himmel-bus"]'; else n79='["qmd"]'; fi
  printf "console.log('%s');\n" "$n79" > "$bus79/profiles-$v79.mjs"
done
printf "process.exit(3);\n" > "$bus79/profiles-broken.mjs"
chmod +x "$bus79/arm.sh" "$bus79/bus"
run79() {
  local variant="$1" cmd="$2" bucket="$3"; shift 3
  ( cd "$fixture_repo" && env HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
      HIMMEL_BUS_NAME=old-chief HIMMEL_BUS_EXTRA=1 "$@" \
      CHIEF_BUS_CLI="$bus79/bus" CHIEF_BUS_PROFILES_MJS="$bus79/profiles-$variant.mjs" \
      CHIEF_HEADED_ARM="$bus79/arm.sh" CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$tmp/work79" \
      bash "$C" "$cmd" --bucket "$bucket" --name bus79-chief --arm --deadline-min 0 ) 2>&1
}
out79a="$(run79 in new bus79in)"
session79a="DEMO-nextleg-${today}A-bus79-chief"
check "79 opted-in new: register --role console, no predecessor" "$(cat "$bus79/calls" 2>/dev/null)" "register $session79a --role console"
check "79 opted-in new: armed env carries only the registered name + the bind flag" \
    "$(cat "$tmp/work79"/*/launch-"$session79a".log 2>/dev/null | grep -c "^bus_name=$session79a extra=<unset> bind=1\$")" "1"
check "79 opted-in new: the launch log records the registration" \
    "$(cat "$tmp/work79"/*/launch-"$session79a".log 2>/dev/null | grep -c "bus: registered $session79a as chief\$")" "1"
rm -f "$bus79/calls"
out79b="$(run79 in next bus79in)"
session79b="DEMO-nextleg-${today}B-bus79-chief"
check "79 opted-in next: register carries --predecessor <outgoing session>" "$(cat "$bus79/calls" 2>/dev/null)" "register $session79b --role console --predecessor $session79a
succeed $session79b"
check "79 opted-in next: the launch log records the registration and the stamp" \
    "$(cat "$tmp/work79"/*/launch-"$session79b".log 2>/dev/null | grep -c "bus: registered $session79b as chief, stamped successor of $session79a\$")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79in/$session79b.md" "$(token_of "$out79b")" >/dev/null 2>&1
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79in/$session79a.md" "$(token_of "$out79a")" >/dev/null 2>&1
rm -f "$bus79/calls"
out79c="$(run79 out new bus79out)"
session79c="DEMO-nextleg-${today}A-bus79-chief"
check "79 opted-out: bus never called" "$([ -e "$bus79/calls" ] && echo called || echo none)" "none"
check "79 opted-out: armed env carries no HIMMEL_BUS_* and no bind flag" \
    "$(cat "$tmp/work79"/*/launch-"$session79c".log 2>/dev/null | grep -c "^bus_name=<unset> extra=<unset> bind=<unset>\$")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79out/$session79c.md" "$(token_of "$out79c")" >/dev/null 2>&1
rm -f "$bus79/calls"
out79d="$(run79 in new bus79fail BUS79_FAIL=1)"
check "79 failed register: the chief is not armed" "$(printf '%s\n' "$out79d" | grep -c '^armed: ')" "0"
check "79 failed register: warned" "$(printf '%s\n' "$out79d" | grep -c 'WARN bus register failed')" "1"
check "79 failed register: the refusal lands in the launch log" \
    "$(cat "$tmp/work79"/*/launch-"DEMO-nextleg-${today}A-bus79-chief".log 2>/dev/null | grep -c 'WARN: bus register failed for .* refusing to launch')" "1"
check "79 failed register: the refusal names the broken-bus override" \
    "$(printf '%s\n' "$out79d" | grep -c 'set HIMMEL_LAUNCH_UNBOUND_OK=1 in the launching shell')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79fail/DEMO-nextleg-${today}A-bus79-chief.md" "$(token_of "$out79d")" >/dev/null 2>&1
unbound79() { cat "$tmp/work79"/*/launch-"DEMO-nextleg-${today}A-bus79-chief".log 2>/dev/null | grep -c '^bus_name=<unset> extra=<unset> bind=<unset>$'; }
before79o="$(unbound79)"
out79o="$(run79 in new bus79override BUS79_FAIL=1 HIMMEL_LAUNCH_UNBOUND_OK=1)"
check "79 override: the chief arms" "$(printf '%s\n' "$out79o" | grep -c '^armed: ')" "1"
check "79 override: armed unbound, with no bind flag" "$(( $(unbound79) - before79o ))" "1"
check "79 override: the launch log says it launched unbound" \
    "$(cat "$tmp/work79"/*/launch-"DEMO-nextleg-${today}A-bus79-chief".log 2>/dev/null | grep -c 'launching unbound (HIMMEL_LAUNCH_UNBOUND_OK=1)')" "1"
check "79 override: the armed chief does not inherit the override" \
    "$(cat "$tmp/work79"/*/launch-"DEMO-nextleg-${today}A-bus79-chief".log 2>/dev/null | grep -c '^override=1$')" "0"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79override/DEMO-nextleg-${today}A-bus79-chief.md" "$(token_of "$out79o")" >/dev/null 2>&1
out79held="$(run79 in new bus79held BUS79_HELD=1 HIMMEL_LAUNCH_UNBOUND_OK=1)"
check "79 override: a held name is never overridden, nothing armed" "$(printf '%s\n' "$out79held" | grep -c '^armed: ')" "0"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79held/DEMO-nextleg-${today}A-bus79-chief.md" "$(token_of "$out79held")" >/dev/null 2>&1
mkdir -p "$bus79/nomktemp"
# shellcheck disable=SC2016  # deliberately unexpanded: written literally, evaluated when the stub runs.
printf '#!/usr/bin/env bash\ncase "$*" in *chief-bus*) exit 1 ;; esac\nPATH="${PATH#*:}" exec mktemp "$@"\n' > "$bus79/nomktemp/mktemp"
chmod +x "$bus79/nomktemp/mktemp"
out79lost="$(run79 in new bus79lost BUS79_FAIL=1 HIMMEL_LAUNCH_UNBOUND_OK=1 PATH="$bus79/nomktemp:$PATH")"
check "79 override: lost bus output is never overridden, nothing armed" "$(printf '%s\n' "$out79lost" | grep -c '^armed: ')" "0"
check "79 lost bus output: the refusal says so" "$(printf '%s\n' "$out79lost" | grep -c 'output lost (mktemp failed)')" "1"
check "79 lost bus output: the refusal does not advise the override" "$(printf '%s\n' "$out79lost" | grep -c 'set HIMMEL_LAUNCH_UNBOUND_OK=1')" "0"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79lost/DEMO-nextleg-${today}A-bus79-chief.md" "$(token_of "$out79lost")" >/dev/null 2>&1
t79=$SECONDS
out79h="$(run79 in new bus79hang BUS79_HANG=1 BUS_EXEC_SECS=08)"
t79_secs=$((SECONDS - t79))
check "79 hung bus: refused within the bound" \
    "$(printf '%s\n' "$out79h" | grep -c '^armed: '):$([ "$t79_secs" -lt 60 ] && echo bounded || echo "slow:${t79_secs}s")" "0:bounded"
check "79 hung bus: the refusal says it timed out" "$(printf '%s\n' "$out79h" | grep -c 'timed out after 8s')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79hang/DEMO-nextleg-${today}A-bus79-chief.md" "$(token_of "$out79h")" >/dev/null 2>&1
if [ -r /proc/self/stat ]; then
  bus9071="$tmp/bus9071"; mkdir -p "$bus9071/state" && chmod 700 "$bus9071/state"
  bus9071_cli="$HERE/../../../marketplace/plugins/himmel-bus/bin/bus"
  session9071="DEMO-nextleg-${today}A-bus79-chief"
  for case9071 in dead live; do
    XDG_STATE_HOME="$bus9071/state" "$bus9071_cli" register "$session9071" --role chief >/dev/null 2>&1
    sleep 30 & pid9071=$!
    XDG_STATE_HOME="$bus9071/state" "$bus9071_cli" bind "$session9071" "$pid9071" >/dev/null 2>&1
    if [ "$case9071" = dead ]; then kill "$pid9071" 2>/dev/null; wait "$pid9071" 2>/dev/null || true; fi
    rc9071=0
    out9071="$( ( cd "$fixture_repo" && env HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
        XDG_STATE_HOME="$bus9071/state" CHIEF_BUS_CLI="$bus9071_cli" CHIEF_BUS_PROFILES_MJS="$bus79/profiles-in.mjs" \
        CHIEF_HEADED_ARM="$bus79/arm.sh" CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$tmp/work9071-$case9071" \
        bash "$C" new --bucket "bus9071$case9071" --name bus79-chief --arm --deadline-min 0 ) 2>&1)" || rc9071=$?
    check "9071 chief path, $case9071 holder: launch refused (non-zero)" "$([ "$rc9071" -ne 0 ] && echo refused || echo "rc=$rc9071")" "refused"
    check "9071 chief path, $case9071 holder: nothing armed" \
        "$(cat "$tmp/work9071-$case9071"/*/launch-"$session9071".log 2>/dev/null | grep -c '^bus_name=')" "0"
    contains "$out9071" "$session9071" "9071 chief path, $case9071 holder: refusal names the chief"
    contains "$out9071" "pid $pid9071" "9071 chief path, $case9071 holder: refusal names the holder pid"
    HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus9071$case9071/$session9071.md" "$(token_of "$out9071")" >/dev/null 2>&1
    kill "$pid9071" 2>/dev/null; wait "$pid9071" 2>/dev/null || true
    rm -rf "$bus9071/state/himmel"
  done
fi
rm -f "$bus79/calls"
out79e="$(run79 in new bus79stamp)"
out79f="$(run79 in next bus79stamp BUS79_FAIL=1 BUS79_FAIL_VERB=succeed)"
session79f="DEMO-nextleg-${today}B-bus79-chief"
check "79 failed succeed: chief still arms" "$(printf '%s\n' "$out79f" | grep -c '^armed: ')" "1"
check "79 failed succeed: warned on stderr" "$(printf '%s\n' "$out79f" | grep -c 'WARN bus succeed failed')" "1"
check "79 failed succeed: the warning lands in the launch log" \
    "$(cat "$tmp/work79"/*/launch-"$session79f".log 2>/dev/null | grep -c 'WARN: bus succeed failed for .* workers adopt only once')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79stamp/$session79f.md" "$(token_of "$out79f")" >/dev/null 2>&1
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79stamp/DEMO-nextleg-${today}A-bus79-chief.md" "$(token_of "$out79e")" >/dev/null 2>&1
rm -f "$bus79/calls"
out79g="$(run79 broken new bus79probe)"
check "79 broken profile probe: chief still arms" "$(printf '%s\n' "$out79g" | grep -c '^armed: ')" "1"
check "79 broken profile probe: bus never called" "$([ -e "$bus79/calls" ] && echo called || echo none)" "none"
check "79 broken profile probe: warned on stderr" "$(printf '%s\n' "$out79g" | grep -c 'WARN bus profile probe failed')" "1"
check "79 broken profile probe: the warning lands in the launch log" \
    "$(cat "$tmp/work79"/*/launch-"DEMO-nextleg-${today}A-bus79-chief".log 2>/dev/null | grep -c 'WARN: bus profile probe failed')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79probe/DEMO-nextleg-${today}A-bus79-chief.md" "$(token_of "$out79g")" >/dev/null 2>&1

w80="$tmp/wrap80"; mkdir -p "$w80"
printf '#!/usr/bin/env bash\necho live-subagents=0\n' > "$w80/lsa.sh"
cat > "$w80/subtree.sh" <<'STUB'
#!/usr/bin/env bash
rows="$W80/rows"
if [ -n "${W80_RC2:-}" ]; then echo "WITHHELD: cannot read the process table"; exit 2; fi
n=0; out=""
while read -r l; do
    [ -n "$l" ] || continue
    pid="${l#pid=}"; pid="${pid%% *}"
    kill -0 "$pid" 2>/dev/null || continue
    # an orphan reparented to init is no longer under the session
    pp="${l#*ppid=}"; pp="${pp%% *}"
    [ "$pp" = 1 ] || kill -0 "$pp" 2>/dev/null || continue
    n=$((n+1)); out="$out  $l
"
done < "$rows" 2>/dev/null
if [ "$n" -eq 0 ]; then echo "CLOSABLE: no non-harness process under claude pid 1"; exit 0; fi
printf 'WITHHELD: %s process(es) still alive under claude pid 1\n%s' "$n" "$out"
exit 1
STUB
chmod +x "$w80/lsa.sh" "$w80/subtree.sh"
wrap80() {
    ( cd "$fixture_repo" && W80="$w80" HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
        CHIEF_WORK_DIR="$tmp/defaultwork" LIVE_SUBAGENTS_BIN="$w80/lsa.sh" WRAP_SUBTREE_CHECK_BIN="$w80/subtree.sh" \
        W80_RC2="${W80_RC2:-}" bash "$C" wrap "$1" "$2" ) 2>&1
}
mk80() {
    doc80="$w80/$1.md"
    printf '%s\n' '# chief' '## Results' '- 10:00 LIVE — up' > "$doc80"
    tok80="$(token_of "$(HANDOVER_DIR="$root" bash "$QL" acquire "$doc80" 2>&1)")"
}
lock80() { HANDOVER_DIR="$root" bash "$QL" status "$doc80" >/dev/null 2>&1 && echo free || echo held; }
reap80() {
    local p c
    for p in "$@"; do
        for c in $(pgrep -P "$p" 2>/dev/null); do reap80 "$c"; done
        kill -KILL "$p" 2>/dev/null || true
    done
}

mk80 sleeper
sleep 300 & sleeper80=$!
printf 'pid=%s ppid=1 etime=00:05 cmd=sleep 300\n' "$sleeper80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 live sleep child: wrap refused (rc 5)" "$rc" "5"
check "80 live sleep child: refusal names the process" "$(printf '%s\n' "$out" | grep -c "pid=$sleeper80 .*cmd=sleep 300")" "1"
check "80 live sleep child: names the reason" "$(printf '%s\n' "$out" | grep -c 'wrap refused: .*non-harness process')" "1"
check "80 live sleep child: WRAPPED not written" "$(grep -c WRAPPED "$doc80")" "0"
check "80 live sleep child: lock still held" "$(lock80)" "held"
check "80 live sleep child: the process is untouched" "$(kill -0 "$sleeper80" 2>/dev/null && echo alive || echo dead)" "alive"
kill "$sleeper80" 2>/dev/null; wait "$sleeper80" 2>/dev/null

rc=0; out="$(W80_RC2=1 wrap80 "$doc80" "$tok80")" || rc=$?
check "80 unprovable subtree: wrap refused (rc 5)" "$rc" "5"
check "80 unprovable subtree: WRAPPED not written" "$(grep -c WRAPPED "$doc80")" "0"

: > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 idle session: wrap succeeds" "$rc" "0"
check "80 idle session: WRAPPED written" "$(grep -c '^- .*WRAPPED' "$doc80")" "1"
check "80 idle session: lock released" "$(lock80)" "free"

mk80 waiter
printf '#!/usr/bin/env bash\nsleep 300\n' > "$w80/chief-wait.sh"
bash "$w80/chief-wait.sh" & waiter80=$!
sleep 0.3
child80="$(pgrep -P "$waiter80" | head -n 1)"
printf 'pid=%s ppid=1 etime=00:05 cmd=bash %s/chief-wait.sh /x/inbox\npid=%s ppid=%s etime=00:05 cmd=sleep 300\n' "$waiter80" "$w80" "$child80" "$waiter80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 chief-wait waiter: wrap succeeds" "$rc" "0"
check "80 chief-wait waiter: WRAPPED written" "$(grep -c '^- .*WRAPPED' "$doc80")" "1"
check "80 chief-wait waiter: stopped by the wrap" "$(kill -0 "$waiter80" 2>/dev/null && echo alive || echo dead)" "dead"
check "80 chief-wait waiter: its child is stopped too" "$(kill -0 "$child80" 2>/dev/null && echo alive || echo dead)" "dead"
kill "$waiter80" "$child80" 2>/dev/null; wait "$waiter80" 2>/dev/null

mk80 grandchild
# shellcheck disable=SC2016  # the fixture script body must keep $0 literal
printf '#!/usr/bin/env bash\nbash "$(dirname "$0")/mid.sh" &\nwait\n' > "$w80/chief-wait.sh"
printf '#!/usr/bin/env bash\nsleep 300\ntrue\n' > "$w80/mid.sh"
bash "$w80/chief-wait.sh" & waiter80=$!
sleep 0.5
mid80="$(pgrep -P "$waiter80" | head -n 1)"
grand80="$(pgrep -P "$mid80" | head -n 1)"
check "80 waiter grandchild: fixture pids found" "$([ -n "$mid80" ] && [ -n "$grand80" ] && echo yes || echo no)" "yes"
printf 'pid=%s ppid=1 etime=00:05 cmd=bash %s/chief-wait.sh /x/inbox\npid=%s ppid=%s etime=00:05 cmd=bash %s/mid.sh\npid=%s ppid=%s etime=00:05 cmd=sleep 300\n' "$waiter80" "$w80" "$mid80" "$waiter80" "$w80" "$grand80" "$mid80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 waiter grandchild: wrap succeeds" "$rc" "0"
check "80 waiter grandchild: waiter stopped" "$(kill -0 "$waiter80" 2>/dev/null && echo alive || echo dead)" "dead"
check "80 waiter grandchild: direct child stopped" "$(kill -0 "$mid80" 2>/dev/null && echo alive || echo dead)" "dead"
check "80 waiter grandchild: grandchild stopped" "$(kill -0 "$grand80" 2>/dev/null && echo alive || echo dead)" "dead"
kill "$waiter80" "$mid80" "$grand80" 2>/dev/null; wait "$waiter80" 2>/dev/null

mk80 stubborn
printf '#!/usr/bin/env bash\ntrap "" TERM\nsleep 300\ntrue\n' > "$w80/mid.sh"
# shellcheck disable=SC2016  # the fixture script body must keep $0 literal
printf '#!/usr/bin/env bash\nbash "$(dirname "$0")/mid.sh" &\nwait\n' > "$w80/chief-wait.sh"
bash "$w80/chief-wait.sh" & waiter80=$!
sleep 0.5
mid80="$(pgrep -P "$waiter80" | head -n 1)"
grand80="$(pgrep -P "$mid80" | head -n 1)"
check "80 TERM-ignoring descendant: fixture pids found" "$([ -n "$mid80" ] && [ -n "$grand80" ] && echo yes || echo no)" "yes"
printf 'pid=%s ppid=1 etime=00:05 cmd=bash %s/chief-wait.sh /x/inbox\npid=%s ppid=%s etime=00:05 cmd=bash %s/mid.sh\npid=%s ppid=%s etime=00:05 cmd=sleep 300\n' "$waiter80" "$w80" "$mid80" "$waiter80" "$w80" "$grand80" "$mid80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 TERM-ignoring descendant: wrap succeeds" "$rc" "0"
check "80 TERM-ignoring descendant: stopped" "$(kill -0 "$mid80" 2>/dev/null && echo alive || echo dead)" "dead"
kill -KILL "$waiter80" "$mid80" "$grand80" 2>/dev/null; wait "$waiter80" 2>/dev/null
printf '#!/usr/bin/env bash\nsleep 300\ntrue\n' > "$w80/mid.sh"

mk80 argvchanged
bash "$w80/chief-wait.sh" & waiter80=$!
sleep 300 & foreign80=$!
sleep 0.3
printf 'pid=%s ppid=1 etime=00:05 cmd=bash %s/chief-wait.sh /x/inbox\npid=%s ppid=%s etime=00:05 cmd=bash %s/other.sh\n' "$waiter80" "$w80" "$foreign80" "$waiter80" "$w80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 changed descendant argv: wrap refused (rc 5)" "$rc" "5"
check "80 changed descendant argv: names the reason" "$(printf '%s\n' "$out" | grep -c 'descendant .* changed since the check')" "1"
check "80 changed descendant argv: descendant left running" "$(kill -0 "$foreign80" 2>/dev/null && echo alive || echo dead)" "alive"
check "80 changed descendant argv: waiter left running" "$(kill -0 "$waiter80" 2>/dev/null && echo alive || echo dead)" "alive"
check "80 changed descendant argv: lock still held" "$(lock80)" "held"
reap80 "$waiter80" "$foreign80"; wait 2>/dev/null

mk80 emptycmd
bash "$w80/chief-wait.sh" & waiter80=$!
sleep 300 & foreign80=$!
sleep 0.3
printf 'pid=%s ppid=1 etime=00:05 cmd=bash %s/chief-wait.sh /x/inbox\npid=%s ppid=%s etime=00:05 cmd=\n' "$waiter80" "$w80" "$foreign80" "$waiter80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 empty descendant cmd: wrap refused (rc 5)" "$rc" "5"
check "80 empty descendant cmd: descendant left running" "$(kill -0 "$foreign80" 2>/dev/null && echo alive || echo dead)" "alive"
check "80 empty descendant cmd: waiter left running" "$(kill -0 "$waiter80" 2>/dev/null && echo alive || echo dead)" "alive"
check "80 empty descendant cmd: lock still held" "$(lock80)" "held"
reap80 "$waiter80" "$foreign80"; wait 2>/dev/null

mk80 mixed
bash "$w80/chief-wait.sh" & waiter80=$!
sleep 300 & foreign80=$!
sleep 0.3
printf 'pid=%s ppid=1 etime=00:05 cmd=bash %s/chief-wait.sh /x/inbox\npid=%s ppid=1 etime=00:05 cmd=sleep 300\n' "$waiter80" "$w80" "$foreign80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 waiter plus foreign process: wrap refused (rc 5)" "$rc" "5"
check "80 waiter plus foreign process: waiter left running" "$(kill -0 "$waiter80" 2>/dev/null && echo alive || echo dead)" "alive"
check "80 waiter plus foreign process: WRAPPED not written" "$(grep -c WRAPPED "$doc80")" "0"
reap80 "$waiter80" "$foreign80"; wait 2>/dev/null

mk80 badtoken
bash "$w80/chief-wait.sh" & waiter80=$!
sleep 0.3
printf 'pid=%s ppid=1 etime=00:05 cmd=bash %s/chief-wait.sh /x/inbox\n' "$waiter80" "$w80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "wrong-token")" || rc=$?
check "80 wrong token: wrap refused" "$([ "$rc" -ne 0 ] && echo refused || echo ran)" "refused"
check "80 wrong token: waiter left running" "$(kill -0 "$waiter80" 2>/dev/null && echo alive || echo dead)" "alive"
check "80 wrong token: WRAPPED not written" "$(grep -c WRAPPED "$doc80")" "0"
reap80 "$waiter80"; wait "$waiter80" 2>/dev/null

mk80 lookalike
sleep 300 & foreign80=$!
sleep 0.3
printf 'pid=%s ppid=1 etime=00:05 cmd=tail -f %s/chief-wait.sh.log\n' "$foreign80" "$w80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 lookalike argv: wrap refused (rc 5)" "$rc" "5"
check "80 lookalike argv: process left running" "$(kill -0 "$foreign80" 2>/dev/null && echo alive || echo dead)" "alive"
kill "$foreign80" 2>/dev/null; wait "$foreign80" 2>/dev/null
HANDOVER_DIR="$root" bash "$QL" release "$doc80" "$tok80" >/dev/null 2>&1

mk81() {
    local d="$root/tester/$1" pd="$2" od="$3" extra="${4:-}"
    mkdir -p "$d"
    {
        printf '# A — CHIEF — successor to none (fill signal 70 %%)\n\n## Live state\n'
        [ "$pd" = "-" ] || printf 'decisions: %s\n' "$pd"
    } > "$d/DEMO-nextleg-${today}A-chief.md"
    {
        printf '# B — CHIEF — successor to DEMO-nextleg-%sA-chief.md (fill signal 70 %%)\n\n## Live state\n' "$today"
        [ "$od" = "-" ] || printf 'decisions: %s\n' "$od"
        printf '\n## Current direction\n\nIn work: the fixture.\n\n## Results\n'
        [ -z "$extra" ] || printf '%s\n' "$extra"
    } > "$d/DEMO-nextleg-${today}B-chief.md"
}
run81() { rc81=0; out81="$(chief next --bucket "$1" --doc "$root/tester/$1/DEMO-nextleg-${today}B-chief.md" 2>&1)" || rc81=$?; }
mk81 dec81a "rename ruling 00:05; keep N2" "rename ruling 00:05; keep N2"; run81 dec81a
check "81 equal decisions line passes" "$rc81" "0"
mk81 dec81b "rename ruling 00:05" "rename ruling 00:05; keep N2"; run81 dec81b
check "81 longer decisions line passes" "$rc81" "0"
mk81 dec81c "rename ruling 00:05; keep N2" "keep N2"; run81 dec81c
check "81 shorter decisions line refuses" "$rc81" "1"
check "81 refusal quotes the predecessor's line" "$(printf '%s\n' "$out81" | grep -cF 'rename ruling 00:05; keep N2')" "1"
check "81 refusal writes no HANDOFF" "$([ -f "$root/tester/dec81c/DEMO-nextleg-${today}B-chief-HANDOFF.md" ] && echo yes || echo no)" "no"
mk81 dec81d "rename ruling 00:05; keep N2" "keep N2" "- 10:00 FINDING — DECISIONS-DROP: rename ruling superseded by the 10:00 ruling"; run81 dec81d
check "81 shorter line plus DECISIONS-DROP bullet passes" "$rc81" "0"
mk81 dec81d2 "rename ruling 00:05; keep N2" "keep N2"; printf -- '- DECISIONS-DROP: not in Results\n' >> "$root/tester/dec81d2/DEMO-nextleg-${today}B-chief.md"
sed 's/^## Results$/## Other/' "$root/tester/dec81d2/DEMO-nextleg-${today}B-chief.md" > "$root/tester/dec81d2.n" && mv "$root/tester/dec81d2.n" "$root/tester/dec81d2/DEMO-nextleg-${today}B-chief.md" || { echo "FAIL: 81 fixture rewrite dec81d2"; exit 1; }; run81 dec81d2
check "81 DECISIONS-DROP bullet outside Results does not exempt" "$rc81" "1"
mk81 dec81d3 "rename ruling 00:05; keep N2" "keep N2" "- 10:00 FINDING — DECISIONS-DROP: <reason>"; run81 dec81d3
check "81 DECISIONS-DROP with a placeholder reason does not exempt" "$rc81" "1"
mk81 dec81e "rename ruling 00:05" "-"; run81 dec81e
check "81 missing line when predecessor had one refuses" "$rc81" "1"
mk81 dec81f "rename ruling 00:05" "none"; run81 dec81f
check "81 placeholder none refuses" "$rc81" "1"
mk81 dec81g "rename ruling 00:05" "<fill in>"; run81 dec81g
check "81 angle-bracket placeholder refuses" "$rc81" "1"
mk81 dec81h "none" "-"; run81 dec81h
check "81 predecessor with placeholder decisions passes" "$rc81" "0"
mk81 dec81i "-" "-"; run81 dec81i
check "81 predecessor without a decisions line passes" "$rc81" "0"
mk81 dec81j "rename ruling 00:05" "-"; sed '1s/successor to .*/successor to none (fill signal 70 %)/' "$root/tester/dec81j/DEMO-nextleg-${today}B-chief.md" > "$root/tester/dec81j.n" && mv "$root/tester/dec81j.n" "$root/tester/dec81j/DEMO-nextleg-${today}B-chief.md" || { echo "FAIL: 81 fixture rewrite dec81j"; exit 1; }; run81 dec81j
check "81 doc with no predecessor passes" "$rc81" "0"
mk81 dec81k "rename ruling 00:05" "-"; rm "$root/tester/dec81k/DEMO-nextleg-${today}A-chief.md"; run81 dec81k
check "81 predecessor doc absent passes" "$rc81" "0"

out82="$(chief new --bucket cap82)"
token82="$(token_of "$out82")"
doc82A="$root/tester/cap82/DEMO-nextleg-${today}A-chief.md"
handoff82A="$root/tester/cap82/DEMO-nextleg-${today}A-chief-HANDOFF.md"
# shellcheck disable=SC2016  # the loop is expanded by the generated stub
printf '#!/usr/bin/env bash\nfor i in $(seq 1 300); do echo "#$i [DEMO-$i] a fixture pull request title long enough to bulk (feat/branch-$i)"; done\n' > "$tmp/facts-prs82.sh"
legs82=""
for i in $(seq 1 30); do
    printf '%s\n' '# worker' '## Results' "- 10:00 LIVE — $(printf 'x%.0s' $(seq 1 180))" > "$root/tester/cap82/DEMO-leg82-N$i.md"
    legs82="$legs82${legs82:+,}{\"label\":\"N$i\",\"doc\":\"$root/tester/cap82/DEMO-leg82-N$i.md\"}"
done
printf '{"schema":1,"workers":[%s]}\n' "$legs82" > "$root/tester/cap82/DEMO-nextleg-${today}A-chief.fleet.json"
for i in $(seq 1 20); do printf '%s\n' "- 11:$i LIVE — $(printf 'y%.0s' $(seq 1 200))" >> "$doc82A"; done
go82="last GO: \`82:abc\` KEEP-82-GO$(printf ', prior 8:abcdef12%.0s' $(seq 1 150))"
awk -v go="$go82" '/^last GO:/ { print go; next } /^queue:/ { print "queue: KEEP-82-MARKER"; next } /^decisions:/ { print "decisions: KEEP-82-DEC"; print "priority: KEEP-82-PRI"; next } { print }' "$doc82A" > "$doc82A.new" && mv "$doc82A.new" "$doc82A"
HANDOFF_FACTS_PRS="$tmp/facts-prs82.sh" chief next --bucket cap82dst --doc "$doc82A" >/dev/null 2>&1
doc82B="$root/tester/cap82dst/DEMO-nextleg-${today}B-chief.md"
check "82 over budget: every worker label stays exactly once (the set N1 to N30, no duplicate)" "$(grep -oE '^- N[0-9]+: ' "$handoff82A" | sed 's/^- //; s/: $//' | sort)" "$(printf 'N%s\n' $(seq 1 30) | sort)"
check "82 over budget: every open-PR number stays exactly once (the set 1 to 300, no duplicate)" "$(grep -oE '^#[0-9]+ ' "$handoff82A" | tr -d '# ' | sort)" "$(seq 1 300 | sort)"
check "82 over budget: the open-PR list is no pointer" "$(grep -c 'over the HANDOFF size budget — run: gh pr list' "$handoff82A")" "0"
check "82 over budget: the shift summary becomes a pointer" "$(grep -c 'over the HANDOFF size budget — read the tail of' "$handoff82A")" "1"
check "82 the Live state content survives the fallback" "$(grep -c "^queue: KEEP-82-MARKER" "$doc82B")" "1"
check "82 the decisions line survives the fallback" "$(grep -c '^decisions: KEEP-82-DEC' "$doc82B")" "1"
check "82 the priority line survives the fallback" "$(grep -c '^priority: KEEP-82-PRI' "$doc82B")" "1"
check "82 over budget: last GO becomes a pointer to the successor's Live state" "$(grep -c "^\*\*Last GO:\*\* over the HANDOFF size budget — read \`last GO:\` in the Live state of \`[^\`]*DEMO-nextleg-${today}B-chief.md\`$" "$handoff82A")" "1"
# shellcheck disable=SC2016  # literal fixture text
check "82 the last GO survives the fallback, without the prior-GO chain" "$(grep -c '^last GO: `82:abc` KEEP-82-GO$' "$doc82B")" "1"
check "82 the prior-GO chain is kept verbatim in the history file" "$(grep -cF "$go82" "$root/tester/cap82dst/specs/history/chief-live-state-DEMO-nextleg-${today}A-chief.md")" "1"
check "82 the rulings section stays" "$(grep -c '^## Rulings and judgement notes' "$handoff82A")" "1"
check "82 the rows kept over budget say so in the over-budget note" "$(grep -c '^> HANDOFF over budget' "$handoff82A")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc82A" "$token82" >/dev/null 2>&1

out83="$(chief new --bucket cap83)"
token83="$(token_of "$out83")"
doc83A="$root/tester/cap83/DEMO-nextleg-${today}A-chief.md"
handoff83A="$root/tester/cap83/DEMO-nextleg-${today}A-chief-HANDOFF.md"
HANDOFF_BUDGET_BYTES=1000 chief next --bucket cap83dst --doc "$doc83A" >/dev/null 2>"$tmp/err83"
check "83 stderr warns with the byte count" "$(grep -cE 'warning: HANDOFF over budget: [0-9]+ bytes \(limit 1000\)' "$tmp/err83")" "1"
check "83 the HANDOFF carries the over-budget note" "$(grep -cE '^> HANDOFF over budget: [0-9]+ bytes \(limit 1000\); wrapped-PR list [0-9]+ bytes' "$handoff83A")" "1"
check "83 the rulings section stays" "$(grep -c '^## Rulings and judgement notes' "$handoff83A")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc83A" "$token83" >/dev/null 2>&1

outo="$(chief new --bucket orph8501)"
tokeno="$(token_of "$outo")"
doco="$root/tester/orph8501/DEMO-nextleg-${today}A-chief.md"
printf '[{"number":4325,"headRefName":"fix/demo-88-orphan"}]\n' > "$tmp/orphan-prs-one.json"
rco=0
ORPHAN_PR_CHECK_PRS="$tmp/orphan-prs-one.json" chief next --bucket orph8501dst --doc "$doco" >"$tmp/outo" 2>&1 || rco=$?
check "orph8501 an unmapped open PR refuses next (exit 8)" "8" "$rco"
check "orph8501 the refusal names the PR" "1" "$(grep -cF 'UNMAPPED 4325 fix/demo-88-orphan' "$tmp/outo")"
check "orph8501 the refusal writes no HANDOFF" "no" "$([ -f "$root/tester/orph8501/DEMO-nextleg-${today}A-chief-HANDOFF.md" ] && echo yes || echo no)"
sed 's/^queue:.*/queue: 4325 88 relaunch after 4951 merges | 4660 HELD until 9032/' "$doco" > "$doco.new" && mv "$doco.new" "$doco" || { echo "FAIL: 9599 fixture rewrite"; exit 1; }
rco=0
ORPHAN_PR_CHECK_PRS="$tmp/orphan-prs-one.json" chief next --bucket orph8501dst --doc "$doco" >"$tmp/outo9599" 2>&1 || rco=$?
check "9599 a PR named in a queue: segment with no hold refuses next (exit 8)" "8" "$rco"
check "9599 the narrative refusal names the PR" "1" "$(grep -cF 'UNMAPPED 4325 fix/demo-88-orphan' "$tmp/outo9599")"
sed 's/^queue:.*/queue: #4325 (held for the adapter merge)/' "$doco" > "$doco.new" && mv "$doco.new" "$doco" || { echo "FAIL: orph8501 fixture rewrite"; exit 1; }
rco=0
ORPHAN_PR_CHECK_PRS="$tmp/orphan-prs-one.json" chief next --bucket orph8501dst --doc "$doco" >"$tmp/outo10716" 2>&1 || rco=$?
check "10716 a HELD entry with no trigger refuses next (exit 8)" "8" "$rco"
sed 's|^queue:.*|queue: #4325 HELD for the adapter merge wake=pr:4951 resume=/h/r.md \| #4400 HELD wake=pr:4951 resume=/h/s.md \| 4951 merging|' "$doco" > "$doco.new" && mv "$doco.new" "$doco" || { echo "FAIL: orph8501 fixture rewrite"; exit 1; }
rco=0
ORPHAN_PR_CHECK_PRS="$tmp/orphan-prs-one.json" chief next --bucket orph8501dst --doc "$doco" >/dev/null 2>&1 || rco=$?
check "orph8501 a PR held on the queue: line passes" "0" "$rco"
check "10716 next drops the HELD entry of a merged or closed PR and keeps the open one's" \
    "#4325 HELD for the adapter merge wake=pr:4951 resume=/h/r.md | 4951 merging" \
    "$(sed -n 's/^queue: //p' "$root/tester/orph8501dst/DEMO-nextleg-${today}B-chief.md")"
HANDOVER_DIR="$root" bash "$QL" release "$doco" "$tokeno" >/dev/null 2>&1
outu="$(chief new --bucket orph8501u)"
tokenu="$(token_of "$outu")"
docu="$root/tester/orph8501u/DEMO-nextleg-${today}A-chief.md"
rcu=0
ORPHAN_PR_CHECK_PRS="$tmp/no-such-orphan-prs.json" chief next --bucket orph8501udst --doc "$docu" >"$tmp/outu" 2>&1 || rcu=$?
check "orph8501 an unreadable PR list does not refuse next" "0" "$rcu"
check "orph8501 an unreadable PR list says the handover was not gated" "1" "$(grep -cF 'orphan-pr check unavailable (rc=3): handover not gated' "$tmp/outu")"
check "orph8501 the check's own stderr is kept" "1" "$(grep -cF 'orphan-pr-check: unavailable (the open-PR list could not be read)' "$tmp/outu")"
check "orph8501 the HANDOFF carries the not-gated line" "1" "$(grep -cF 'orphan-pr check unavailable (rc=3)' "$root/tester/orph8501u/DEMO-nextleg-${today}A-chief-HANDOFF.md")"
HANDOVER_DIR="$root" bash "$QL" release "$docu" "$tokenu" >/dev/null 2>&1

out84="$(chief new --bucket cap84)"
token84="$(token_of "$out84")"
doc84A="$root/tester/cap84/DEMO-nextleg-${today}A-chief.md"
handoff84A="$root/tester/cap84/DEMO-nextleg-${today}A-chief-HANDOFF.md"
origin84="$(git -C "$fixture_repo" remote get-url origin)"
git -C "$fixture_repo" remote remove origin
rc84=0
HANDOFF_BUDGET_BYTES=1000 chief next --bucket cap84dst --doc "$doc84A" >/dev/null 2>&1 || rc84=$?
git -C "$fixture_repo" remote add origin "$origin84"
check "84 next with no origin exits 0" "$rc84" "0"
check "84 the open-PR rows need no repo pointer" "$(grep -cF 'gh pr list -R' "$handoff84A")" "0"
check "84 the wrapped-PR section is still written" "$(grep -c '^## Wrapped with open PR' "$handoff84A")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc84A" "$token84" >/dev/null 2>&1

mk85() {
    local b="$1" d="$root/tester/$1"
    chief new --bucket "$b" >"$tmp/out85-$b"
    printf '%s\n' '# worker' '## Results' '- 10:00 READY 5 aaaa GREEN' '- 10:05 WRAPPED — done' > "$d/DEMO-85-N1.md"
    printf '{"schema":1,"workers":[{"label":"N1","doc":"%s"}]}\n' "$d/DEMO-85-N1.md" > "$d/DEMO-nextleg-${today}A-chief.fleet.json"
}
mk85 cap85x
mk85 cap85y
chief next --bucket cap85xdst --doc "$root/tester/cap85x/DEMO-nextleg-${today}A-chief.md" >/dev/null 2>&1
size85="$(wc -c < "$root/tester/cap85x/DEMO-nextleg-${today}A-chief-HANDOFF.md")"
HANDOFF_BUDGET_BYTES=$((size85 - 1)) chief next --bucket cap85ydst --doc "$root/tester/cap85y/DEMO-nextleg-${today}A-chief.md" >/dev/null 2>&1
handoff85y="$root/tester/cap85y/DEMO-nextleg-${today}A-chief-HANDOFF.md"
check "85 under budget: the first fixture keeps its shift summary inline" "$(grep -c 'over the HANDOFF size budget — read the tail of' "$root/tester/cap85x/DEMO-nextleg-${today}A-chief-HANDOFF.md")" "0"
check "85 the wrapped-PR bytes tip the second fixture into the pointer pass" "$(grep -c 'over the HANDOFF size budget — read the tail of' "$handoff85y")" "1"
check "85 the wrapped-PR entry is still listed" "$(grep -c '^- PR #5 (N1)' "$handoff85y")" "1"

out86="$(chief new --bucket carrysrc)"
doc86A="$root/tester/carrysrc/DEMO-nextleg-${today}A-chief.md"
doc86B="$root/tester/carrydst/DEMO-nextleg-${today}B-chief.md"
pri86='priority: 6127 | 6137(K1) 6143(K7) | 6123 6125'
dec86='decisions: OPERATOR 10-17 (BINDING): free slots fill only from the priority pool'
epi86='epics: ACME-6169=12'
ver86='versions: v1.1.3'
tpl86='tracker-plan: /fixture/plan'
rel86='release: v1.1.3-4'
rm86='rm: HIMMEL-rm-fixture /fixture/rm/doc.md epoch=2'
awk -v p="$pri86" -v d="$dec86" -v e="$epi86" -v v="$ver86" -v t="$tpl86" -v r="$rel86" -v m="$rm86" '
    /^epics: none$/ { print e; next }
    /^decisions: none$/ { print d; print p; print v; print t; print r; print m; next }
    { print }' "$doc86A" > "$doc86A.new" && mv "$doc86A.new" "$doc86A"
rc86=0
chief next --bucket carrydst --doc "$doc86A" >/dev/null 2>&1 || rc86=$?
check "86 next succeeds against a doc carrying priority/decisions/epics" "$rc86" "0"
for line86 in "$pri86" "$dec86" "$epi86" "$ver86" "$tpl86" "$rel86" "$rm86"; do
    check "86 successor doc carries '${line86%%:*}:' verbatim" \
        "$(grep -Fxc "$line86" "$doc86B" 2>/dev/null)" "1"
done
check "86 successor doc has no placeholder decisions: none" \
    "$(grep -Fxc 'decisions: none' "$doc86B" 2>/dev/null)" "0"
check "86 successor doc has no unrendered {{...}} slot" \
    "$(grep -c '{{[A-Z_]*}}' "$doc86B" 2>/dev/null)" "0"
mkdir -p "$root/tester/pri86"
printf '# A — CHIEF — successor to none (fill signal 70 %%)\n\n## Live state\n%s\n' "$pri86" \
    > "$root/tester/pri86/DEMO-nextleg-${today}A-chief.md"
printf '# B — CHIEF — successor to DEMO-nextleg-%sA-chief.md (fill signal 70 %%)\n\n## Live state\nepics: none\n\n## Current direction\n\nIn work: the fixture.\n\n## Results\n' "$today" \
    > "$root/tester/pri86/DEMO-nextleg-${today}B-chief.md"
rc86=0; out86="$(chief next --bucket pri86 --doc "$root/tester/pri86/DEMO-nextleg-${today}B-chief.md" 2>&1)" || rc86=$?
check "86 outgoing doc that lost the predecessor's priority: line refuses" "$rc86" "1"
check "86 refusal quotes the predecessor's priority line" \
    "$(printf '%s\n' "$out86" | grep -cF '6137(K1) 6143(K7)')" "1"
printf '# B — CHIEF — successor to DEMO-nextleg-%sA-chief.md (fill signal 70 %%)\n\n## Live state\npriority: none\n\n## Current direction\n\nIn work: the fixture.\n\n## Results\n- 10:00 LIVE — PRIORITY-PRUNE: dropped 6127 6137 6143 6123 6125, all Done (operator OK)\n' "$today" \
    > "$root/tester/pri86/DEMO-nextleg-${today}B-chief.md"
rc86=0; chief next --bucket pri86 --doc "$root/tester/pri86/DEMO-nextleg-${today}B-chief.md" >/dev/null 2>&1 || rc86=$?
check "86 a PRIORITY-PRUNE bullet accepts an emptied priority: line" "$rc86" "0"

chief new --bucket rmsrc >/dev/null
doc86bA="$root/tester/rmsrc/DEMO-nextleg-${today}A-chief.md"
doc86bB="$root/tester/rmdst/DEMO-nextleg-${today}B-chief.md"
printf '%s\n' "- 07:12 residual-must $KP-302 (security)" "residual-must $KP-303 (data loss)" \
    "- 07:40 residual-must $KP-302 (security)" "- 08:01 LIVE — said residual-must $KP-304 in prose" \
    'docs name a residual-must <KEY> line' >> "$doc86bA"
rc86b=0
chief next --bucket rmdst --doc "$doc86bA" >/dev/null 2>&1 || rc86b=$?
check "86b next succeeds against a doc carrying residual-must lines" "$rc86b" "0"
check "86b the timestamped residual-must bullet reaches the successor as a bare line" \
    "$(grep -Fxc "residual-must $KP-302 (security)" "$doc86bB" 2>/dev/null)" "1"
check "86b the bare residual-must line reaches the successor" \
    "$(grep -Fxc "residual-must $KP-303 (data loss)" "$doc86bB" 2>/dev/null)" "1"
check "86b a prose mention of residual-must is not carried" \
    "$(grep -c "$KP-304" "$doc86bB" 2>/dev/null)" "0"
check "86b the successor lines are read by next-dispatchable's regex" \
    "$(grep -cE '^[[:space:]]*([-*][[:space:]]+)?([0-9]{1,2}:[0-9]{2}[[:space:]]+)?residual-must[[:space:]]+(HIMMEL-)?[0-9]{3,5}\b' "$doc86bB" 2>/dev/null)" "2"

p87='OPERATOR 10-17 afternoon (BINDING, carry verbatim to every successor): (3) Residuals 6102-6108, 6110 deferred (out of v1.1.3). Windows/WSL support work is NEVER dispatched. (4) qmd fork: version with tags + main (bump main too, tag releases). (6) Use more fleet + Claude API + claudex budget; WORKER_SESSION_EFFORT high on claudex workers.'
e87_3='(3) Residuals 6102-6108, 6110 deferred (out of v1.1.3). Windows/WSL support work is NEVER dispatched.'
e87_4='(4) qmd fork: version with tags + main (bump main too, tag releases).'
e87_5='(6) Use more fleet + Claude API + claudex budget; WORKER_SESSION_EFFORT high on claudex workers.'
f87='specs/decisions/chief-decisions-2026-10-20.md'
o87="$f87 holds #3-#4; active: $e87_5"
mk87() {
    mk81 "$1" "${3:-$p87}" "$o87"
    [ "$2" = "-" ] || { mkdir -p "$root/tester/$1/specs/decisions"; printf '%s\n' "$2" > "$root/tester/$1/$f87"; }
}
mk87 dec87a "$(printf '%s\n%s' "$e87_3" "$e87_4")"; run81 dec87a
check "87 pointer line whose file holds the moved entries verbatim passes" "$rc81" "0"
mk87 dec87b -; run81 dec87b
check "87 pointer line whose file is missing refuses" "$rc81" "1"
mk87 dec87c "$e87_3"; run81 dec87c
check "87 pointer line whose file lacks an entry refuses" "$rc81" "1"
check "87 refusal names the entry not found verbatim" "$(printf '%s\n' "$out81" | grep -cF 'not found verbatim: (4) qmd fork')" "1"
mk87 dec87d "$(printf '%s\n%s' "$e87_3" "${e87_4/tag releases/tag release}")"; run81 dec87d
check "87 pointer line whose file reworded an entry refuses" "$rc81" "1"
mk81 dec87e "$p87" "$e87_3 $e87_4 $e87_5"; run81 dec87e
check "87 shorter line with every entry but no decisions file refuses" "$rc81" "1"
mk87 dec87f "$(printf '%s\n%s' "$e87_3" "$e87_4")" "specs/decisions/chief-decisions-2026-10-19.md holds #1; active: $e87_3 $e87_4 $e87_5"
mkdir -p "$root/tester/dec87f/specs/decisions"; printf '%s\n' '(1) TOP of v1.1.3 = the audit items as tickets.' > "$root/tester/dec87f/specs/decisions/chief-decisions-2026-10-19.md"
run81 dec87f
check "87 pointer line dropping its predecessor's decisions file entries refuses" "$rc81" "1"
mk87 dec87g "$(printf '%s\n%s\n%s' '(1) TOP of v1.1.3 = the audit items as tickets.' "$e87_3" "$e87_4")" "specs/decisions/chief-decisions-2026-10-19.md holds #1; active: $e87_3 $e87_4 $e87_5"
printf '%s\n' '(1) TOP of v1.1.3 = the audit items as tickets.' > "$root/tester/dec87g/specs/decisions/chief-decisions-2026-10-19.md"
run81 dec87g
check "87 pointer line carrying its predecessor's file entries forward passes" "$rc81" "0"
mk87 dec87h "$(printf '%s\n%s\n%s' '(1) TOP of v1.1.3 = the audit items as tickets.' "$e87_3" "$e87_4")" "specs/decisions/chief-decisions-2026-10-19.md holds #1; active: $e87_3 $e87_4 $e87_5"
printf '%s\n%s\n' '# Chief decisions 2026-10-19' '(1) TOP of v1.1.3 = the audit items as tickets.' > "$root/tester/dec87h/specs/decisions/chief-decisions-2026-10-19.md"
run81 dec87h
check "87 a heading in the predecessor's decisions file is not part of an entry" "$rc81" "0"
mk81 dec87i "specs/decisions/chief-decisions-2026-10-19.md holds #1; active: $e87_3 $e87_4 $e87_5" "$e87_3 $e87_4 $e87_5 (7) Fleet cap 50; fill free slots from the FOCUS v1.1.3 To Do pool after draining owner-less In Progress."
mkdir -p "$root/tester/dec87i/specs/decisions"; printf '%s\n' '(1) TOP of v1.1.3 = the audit items as tickets.' > "$root/tester/dec87i/specs/decisions/chief-decisions-2026-10-19.md"
run81 dec87i
check "87 a longer line that drops its predecessor's decisions file refuses" "$rc81" "1"
mk87 dec87j "$(printf '%s\n%s' "$e87_3" "$e87_4 Only on Sundays.")"; run81 dec87j
check "87 pointer line whose file extended an entry refuses" "$rc81" "1"

big87='decisions: OPERATOR 10-17 (BINDING, carry verbatim to every successor) —'
for i87 in $(seq 1 60); do big87="$big87 ($i87) ruling $i87 keeps the fleet at its cap and fills free slots from the priority pool."; done
mk81 dec87s "${big87#decisions: }" "${big87#decisions: }"; run81 dec87s
check "87b next with an oversize decisions: line succeeds" "$rc81" "0"
spill87="$(ls "$root/tester/dec87s/specs/decisions/"chief-decisions-*.md 2>/dev/null)"
check "87b the oversize line is spilled to one bucket decisions file" "$(printf '%s\n' "$spill87" | grep -c 'chief-decisions-[0-9-]*\.md$')" "1"
check "87b the spill file holds the line byte for byte" "$(printf '%s\n' "$big87" | cmp - "$spill87" >/dev/null 2>&1 && echo same || echo differs)" "same"
ptr87="$(grep -m 1 '^decisions:' "$root/tester/dec87s/DEMO-nextleg-${today}C-chief.md" 2>/dev/null)"
check "87b the successor doc carries a pointer naming the spill file" "$(printf '%s\n' "$ptr87" | grep -cF "specs/decisions/$(basename "$spill87")")" "1"
check "87b the pointer is one short line" "$([ -n "$ptr87" ] && [ "${#ptr87}" -lt 400 ] && echo short || echo long)" "short"
mk81 dec87t "${big87#decisions: }" "${ptr87#decisions: }"
mkdir -p "$root/tester/dec87t/specs/decisions"; cp "$spill87" "$root/tester/dec87t/specs/decisions/"; run81 dec87t
check "87b the successor's handover keeps every ruling through the pointer" "$rc81" "0"
big87u='decisions: OPERATOR 10-17 (BINDING) —'
for i87 in $(seq 1 60); do big87u="$big87u ruling $i87 keeps the fleet at its cap and fills free slots from the priority pool;"; done
mk81 dec87u "${big87u#decisions: }" "${big87u#decisions: }"; run81 dec87u
check "87b next with an unnumbered oversize decisions: line succeeds" "$rc81" "0"
spill87u="$(ls "$root/tester/dec87u/specs/decisions/"chief-decisions-*.md 2>/dev/null)"
ptr87u="$(grep -m 1 '^decisions:' "$root/tester/dec87u/DEMO-nextleg-${today}C-chief.md" 2>/dev/null)"
mk81 dec87v "${big87u#decisions: }" "${ptr87u#decisions: }"
mkdir -p "$root/tester/dec87v/specs/decisions"; cp "$spill87u" "$root/tester/dec87v/specs/decisions/"; run81 dec87v
check "87b an unnumbered spilled line is kept through the pointer" "$rc81" "0"
mk81 dec87w "${ptr87u#decisions: }" "${ptr87u#decisions: }"
mkdir -p "$root/tester/dec87w/specs/decisions"; cp "$spill87u" "$root/tester/dec87w/specs/decisions/"; run81 dec87w
check "87b a pointer carried unchanged keeps an unnumbered spilled line" "$rc81" "0"
mk81 dec87x "${big87u#decisions: }" "${ptr87u#decisions: }"
mkdir -p "$root/tester/dec87x/specs/decisions"; cp "$spill87u" "$root/tester/dec87x/specs/decisions/"
seq 1 40000 | sed 's/^/decisions: filler line /' >> "$root/tester/dec87x/specs/decisions/$(basename "$spill87u")"; run81 dec87x
check "87b a spilled line found before more decisions text is kept" "$rc81" "0"

b88="$tmp/bus88"; mkdir -p "$b88/bin"
cat > "$b88/bin/claude" <<'STUB'
#!/usr/bin/env bash
printf 'pid=%s bus_name=%s extra=%s\n' "$$" "${HIMMEL_BUS_NAME:-<unset>}" "${HIMMEL_BUS_EXTRA:-<unset>}" >> "$B88_SEEN"
STUB
cat > "$b88/bus" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/calls"
[ -z "${BUS88_HANG:-}" ] || exec sleep 30
[ -z "${BUS88_FAIL:-}" ]
STUB
chmod +x "$b88/bin/claude" "$b88/bus"
print88() {
  ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR="$tmp/work88" \
      CHIEF_BUS_PROFILES_MJS="$bus79/profiles-$1.mjs" bash "$C" "$2" --bucket "$3" --name bus88-chief ) 2>&1
}
paste88() {
  local line; line="$(printf '%s\n' "$1" | sed -n 's/^launch: //p')"; shift
  rm -f "$b88/calls" "$b88/seen"
  ( cd "$tmp" && env PATH="$b88/bin:$PATH" B88_SEEN="$b88/seen" CHIEF_BUS_CLI="$b88/bus" \
      HIMMEL_BUS_NAME=old-chief HIMMEL_BUS_EXTRA=1 "$@" bash -c "$line" ) >/dev/null 2>&1
}
pid88() { sed -n 's/^pid=\([0-9]*\) .*/\1/p' "$b88/seen" 2>/dev/null; }
s88a="DEMO-nextleg-${today}A-bus88-chief"
out88a="$(print88 in new bus88in)"
paste88 "$out88a"
check "88 opted-in new: the pasted line registers the chief, then binds the pid claude runs as" \
    "$(cat "$b88/calls" 2>/dev/null)" "register $s88a --role console
bind $s88a $(pid88)"
check "88 opted-in new: claude gets HIMMEL_BUS_NAME and no other HIMMEL_BUS_*" \
    "$(sed 's/^pid=[0-9]* //' "$b88/seen" 2>/dev/null)" "bus_name=$s88a extra=<unset>"
s88b="DEMO-nextleg-${today}B-bus88-chief"
out88b="$(print88 in next bus88in)"
paste88 "$out88b"
check "88 opted-in next: register carries --predecessor <outgoing session>" \
    "$(sed -n 1p "$b88/calls" 2>/dev/null)" "register $s88b --role console --predecessor $s88a"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus88in/$s88b.md" "$(token_of "$out88b")" >/dev/null 2>&1
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus88in/$s88a.md" "$(token_of "$out88a")" >/dev/null 2>&1
out88c="$(print88 out new bus88out)"
paste88 "$out88c"
check "88 opted-out: bus never called" "$([ -e "$b88/calls" ] && echo called || echo none)" "none"
check "88 opted-out: claude still starts" "$([ -s "$b88/seen" ] && echo started || echo not-started)" "started"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus88out/$s88a.md" "$(token_of "$out88c")" >/dev/null 2>&1
out88d="$(print88 in new bus88fail)"
paste88 "$out88d" BUS88_FAIL=1
check "88 failed register: no bind, claude starts unbound" \
    "$(cat "$b88/calls" 2>/dev/null)|$(sed 's/^pid=[0-9]* //' "$b88/seen" 2>/dev/null)" "register $s88a --role console|bus_name=<unset> extra=<unset>"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus88fail/$s88a.md" "$(token_of "$out88d")" >/dev/null 2>&1
out88e="$(print88 broken new bus88probe)"
paste88 "$out88e"
check "88 broken profile probe: chief.sh warns the printed line runs unbound" \
    "$(printf '%s\n' "$out88e" | grep -c 'the printed console line runs claude unbound')" "1"
check "88 broken profile probe: bus never called, claude still starts" \
    "$([ -e "$b88/calls" ] && echo called || echo none)|$([ -s "$b88/seen" ] && echo started || echo not-started)" "none|started"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus88probe/$s88a.md" "$(token_of "$out88e")" >/dev/null 2>&1

out89a="$(print88 in new bus89hang)"
if [ -n "$_TIMEOUT_BIN" ]; then
    rc89=0
    paste88 "$out89a" BUS88_HANG=1 BUS_EXEC_SECS=1 "$_TIMEOUT_BIN" 20 || rc89=$?
    check "89 stuck bus: the pasted line does not hang" "$rc89" "0"
    check "89 stuck bus: claude starts unbound" \
        "$(sed 's/^pid=[0-9]* //' "$b88/seen" 2>/dev/null)" "bus_name=<unset> extra=<unset>"
else
    echo "ok - SKIPPED: 89 stuck bus: no timeout or gtimeout on this host"
fi
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus89hang/$s88a.md" "$(token_of "$out89a")" >/dev/null 2>&1
out89b="$(print88 in new bus89gone)"
paste88 "$(printf '%s\n' "$out89b" | sed 's/chief-bus-exec\.sh/chief-bus-exec-gone.sh/g')"
check "89 wrapper missing: claude still starts" "$([ -s "$b88/seen" ] && echo started || echo not-started)" "started"
check "89 wrapper missing: bus never called" "$([ -e "$b88/calls" ] && echo called || echo none)" "none"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus89gone/$s88a.md" "$(token_of "$out89b")" >/dev/null 2>&1

printf '#!/usr/bin/env bash\necho "bank ok 9%%"\necho PROCEED\n' > "$tmp/az-bank.sh"
printf '#!/usr/bin/env bash\necho "OK   C29-child-session: none"\n' > "$tmp/az-doctor.sh"
printf '#!/usr/bin/env bash\necho partial\nexit 3\n' > "$tmp/az-fail.sh"
out90a="$(chief new --bucket az90)"
token90a="$(token_of "$out90a")"
doc90A="$root/tester/az90/DEMO-nextleg-${today}A-chief.md"
doc90B="$root/tester/az90/DEMO-nextleg-${today}B-chief.md"
CHIEF_AZ_SUMMARY=0 ACTION_ZERO_SCRIPT="$fixture_repo/scripts/handover/chief-kit/action-zero.sh" ACTION_ZERO_BANK="$tmp/az-bank.sh" ACTION_ZERO_DOCTOR="$tmp/az-doctor.sh" \
    chief next --bucket az90 >/dev/null
block90="$(awk '/^### Pre-computed by chief.sh next/ {s = 1} s && /^## / {exit} s' "$doc90B")"
check "90 next writes the pre-computed block" "$(printf '%s\n' "$block90" | grep -c '^### Pre-computed by chief.sh next at ')" "1"
check "90 the block tells the successor to verify, not re-run" "$(printf '%s\n' "$block90" | grep -c 'verify these results, do not re-run them')" "1"
check "90 the block carries every probe but C29" "$(printf '%s\n' "$block90" | grep -cE '^== (LOCKS|HEAD|BANK|PROCS|LOAD|LOCK)( |$)')" "6"
check "90 the block omits C29 (the successor runs it)" "$(printf '%s\n' "$block90" | grep -c '^== C29')" "0"
check "90 the block names the successor's C29 call" "$(printf '%s\n' "$block90" | grep -c 'himmel-doctor.sh\" --only C29')" "1"
check "90 the block no longer batches the two startup calls" "$(printf '%s\n' "$block90" | grep -c 'same batch as step 8\|one call each')" "0"
check "90 the block runs each startup call as its own call after the parallel reads" \
    "$(printf '%s\n' "$block90" | grep -c 'after the parallel reads.*its own call alone in its turn')" "1"
check "90 the block keeps both calls out of the step 1 and step 8 batch" "$(printf '%s\n' "$block90" | grep -c 'never inside the step 1 or step 8 batch')" "1"
check "90 the block carries the bank result" "$(printf '%s\n' "$block90" | grep -c '^bank ok 9%$')" "1"
check "90 the block reads the successor's lock as free" "$(printf '%s\n' "$block90" | sed -n '/^== LOCK (this document)/,$p' | grep -cx 'free')" "1"
check "90 the block omits the DOC digest" "$(printf '%s\n' "$block90" | grep -c '^== DOC')" "0"
check "90 next leaves the successor's lock free" "$(HANDOVER_DIR="$root" bash "$QL" status "$doc90B" 2>&1 | head -1)" "free"
check "90 the block sits inside ACTION ZERO, before the Live state" \
    "$(awk '/^## ACTION ZERO/ {a = NR} /^### Pre-computed by chief.sh next/ {b = NR} $0 == "## Live state" {c = NR} END {print (a && a < b && b < c) ? "yes" : "no"}' "$doc90B")" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$doc90A" "$token90a" >/dev/null 2>&1
out90c="$(chief new --bucket az90fail)"
token90c="$(token_of "$out90c")"
rc90=0
ACTION_ZERO_SCRIPT="$tmp/az-fail.sh" chief next --bucket az90fail >/dev/null 2>&1 || rc90=$?
check "90 a failing action-zero does not stop next" "$rc90" "0"
check "90 a failing action-zero marks the block unavailable" \
    "$(grep -c '^unavailable (action-zero.sh exited 3): run it yourself$' "$root/tester/az90fail/DEMO-nextleg-${today}B-chief.md")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/az90fail/DEMO-nextleg-${today}A-chief.md" "$token90c" >/dev/null 2>&1
if [ -n "$_TIMEOUT_BIN" ]; then
    printf '#!/usr/bin/env bash\necho partial\nsleep 10\n' > "$tmp/az-hang.sh"
    out90d="$(chief new --bucket az90hang)"
    rc90=0
    ACTION_ZERO_SCRIPT="$tmp/az-hang.sh" ACTION_ZERO_SECS=1 chief next --bucket az90hang >/dev/null 2>&1 || rc90=$?
    check "90 a hung action-zero does not stop next" "$rc90" "0"
    check "90 a hung action-zero is cut at ACTION_ZERO_SECS and marked unavailable" \
        "$(grep -c '^unavailable (action-zero.sh exited 124): run it yourself$' "$root/tester/az90hang/DEMO-nextleg-${today}B-chief.md")" "1"
    HANDOVER_DIR="$root" bash "$QL" release "$root/tester/az90hang/DEMO-nextleg-${today}A-chief.md" "$(token_of "$out90d")" >/dev/null 2>&1
else
    echo "ok - SKIPPED: 90 hung action-zero: no timeout or gtimeout on this host"
fi

q91='move the 1.1.4 in progress to todo, as versions that aren'"'"'t released are never not in todo.'
b91="- 23:37 AB 00:5x: DECISION (46) OPERATOR 10-19 AB (verbatim): '$q91' Apply: only the active version holds started."
mk91() {
    local d="$root/tester/$1"
    mkdir -p "$d"
    {
        printf '# B — CHIEF — successor to none (fill signal 70 %%)\n\n## Live state\ndecisions: %s\n\n' "$2"
        [ "$4" = ABSENT ] || printf '## Current direction\n\n%s\n\n' "$4"
        printf '## Results\n'
        [ "$3" = "-" ] || printf '%s\n' "$3"
    } > "$d/DEMO-nextleg-${today}B-chief.md"
}
mk91 rul91a "(46) other ruling" "$b91" "$dir91"; run91 rul91a
check "91 a verbatim OPERATOR quote missing from decisions: refuses (exit 6)" "$rc91" "6"
check "91 refusal names the missing ruling" "$(printf '%s\n' "$out91" | grep -cF "$q91")" "1"
check "91 refusal writes no HANDOFF" "$([ -f "$root/tester/rul91a/DEMO-nextleg-${today}B-chief-HANDOFF.md" ] && echo yes || echo no)" "no"
mk91 rul91b "(46) $q91" "$b91" "$dir91"; run91 rul91b
check "91 the quote on the decisions: line passes" "$rc91" "0"
mk91 rul91c "specs/decisions/chief-decisions-2026-10-19.md holds #46" "$b91" "$dir91"
mkdir -p "$root/tester/rul91c/specs/decisions"; printf '(46) %s\n' "$q91" > "$root/tester/rul91c/specs/decisions/chief-decisions-2026-10-19.md"; run91 rul91c
check "91 the quote in a named decisions file passes" "$rc91" "0"
mk91 rul91d "(46) other ruling" "- 10:00 OPERATOR ran the post-3203 steps: himmel-update (no quoted ruling)" "$dir91"; run91 rul91d
check "91 a bullet with no (verbatim) quote is not a ruling" "$rc91" "0"
mk91 dir91a "(46) other ruling" "-" ""; run91 dir91a
check "91 an empty Current direction block refuses (exit 7)" "$rc91" "7"
check "91 refusal names the block" "$(printf '%s\n' "$out91" | grep -cF 'Current direction')" "1"
mk91 dir91b "(46) other ruling" "-" "<chain order; what is in work; what waits on the operator>"; run91 dir91b
check "91 a placeholder Current direction block refuses (exit 7)" "$rc91" "7"
mk91 dir91c "(46) other ruling" "-" ABSENT; run91 dir91c
check "91 a doc with no Current direction block refuses (exit 7)" "$rc91" "7"
mk91 dir91d "(46) other ruling" "-" "$dir91"; printf '[{"name":"0 — CI blocker","steps":[]},{"name":"1 — audit tickets","steps":[]}]\n' > "$root/tester/dir91d/focus-chains.json"; run91 dir91d
h91="$root/tester/dir91d/DEMO-nextleg-${today}B-chief-HANDOFF.md"
check "91 a real block passes" "$rc91" "0"
check "91 the HANDOFF points at the successor doc's direction block, not a second copy" "$(sed -n '/^## Current direction$/,/^## [^C]/p' "$h91" | grep -cF "$dir91")" "0"
ptr91="carried verbatim in \`DEMO-nextleg-${today}C-chief.md\` ## Current direction"
check "91 the HANDOFF direction pointer names the successor doc" "$(sed -n '/^## Current direction$/,/^## [^C]/p' "$h91" | grep -cF "$ptr91")" "1"
check "91 the HANDOFF direction block lists the chain order from focus-chains.json" "$(sed -n '/^## Current direction$/,/^## [^C]/p' "$h91" | grep -cF 'Chain order (focus-chains.json): 0 — CI blocker; 1 — audit tickets')" "1"
check "91 the successor doc carries the direction block" "$(sed -n '/^## Current direction$/,/^## [^C]/p' "$root/tester/dir91d/DEMO-nextleg-${today}C-chief.md" | grep -cF "$dir91")" "1"
check "91 a fresh HANDOFF reports its facts-header placeholders" "$(printf '%s\n' "$out91" | grep -c 'HANDOFF still has template placeholders')" "1"
sl92='OPERATOR 11-05 AB, decision 5 (carry): the reading of the ruling.'
rel92='specs/decisions/chief-direction-2026-11-07-p1.md'
ptr92="Full original text of every ruling below, byte for byte, is in 1 file under the bucket ($rel92). READ ALL OF THEM in your first turn."
comp92() { mkdir -p "$root/tester/$1/specs/decisions"; printf '%s\n\n%s\n' '# Current direction, full text (part 1 of 1), byte for byte, written by chief.sh next' 'OPERATOR 11-05 AB (BINDING, decision 5): the full text of the ruling.' > "$root/tester/$1/$rel92"; }
mk91 cmp92a "(46) other ruling" "-" "$ptr92"$'\n\n'"$sl92"; comp92 cmp92a; run91 cmp92a
check "9502 a shortened direction with its pointer and a readable companion passes" "$rc91" "0"
mk91 cmp92b "(46) other ruling" "-" "$sl92"; run91 cmp92b
check "9502 a shortened direction whose pointer line was deleted refuses (exit 7)" "$rc91" "7"
check "9502 the pointer refusal names the pointer line and says how to repair it" "$(printf '%s\n' "$out91" | grep -c "Full original text.*repair\|repair.*Full original text")" "1"
check "9502 the pointer refusal writes no successor doc" "$([ -f "$root/tester/cmp92b/DEMO-nextleg-${today}C-chief.md" ] && echo yes || echo no)" "no"
mk91 cmp92c "(46) other ruling" "-" "$ptr92"$'\n\n'"$sl92"; comp92 cmp92c; : > "$root/tester/cmp92c/$rel92"; run91 cmp92c
check "9502 a companion emptied in place refuses (exit 7)" "$rc91" "7"
check "9502 the empty-companion refusal names the file" "$(printf '%s\n' "$out91" | grep -cF "$rel92 (empty)")" "2"
mk91 cmp92d "(46) other ruling" "-" "$ptr92"$'\n\n'"$sl92"; comp92 cmp92d; printf '# Current direction, full text (part 1 of 1), byte for byte, written by chief.sh next\n\n' > "$root/tester/cmp92d/$rel92"; run91 cmp92d
check "9502 a companion holding only its header line refuses (exit 7)" "$rc91" "7"
mk91 cmp92e "(46) other ruling" "-" "$ptr92"$'\n\n'"$sl92"; run91 cmp92e
check "9502 a missing companion refuses (exit 7)" "$rc91" "7"
check "9502 the missing-companion refusal prints a repair line naming the file" "$(printf '%s\n' "$out91" | grep -c "repair:.*$rel92")" "1"
mk91 cmp92f "(46) other ruling" "- 10:00 LIVE — DIRECTION-COMPANION-LOST: $rel92 deleted by hand, the readings stay" "$ptr92"$'\n\n'"$sl92"; run91 cmp92f
check "9502 a recorded DIRECTION-COMPANION-LOST bullet lets a missing companion pass" "$rc91" "0"
old92=40000
new92=48000
w92="$(printf 'ruling text %.0s' $(seq 1 48))"
dirn92() { local i=0 sz=0 u; while [ "$sz" -le "$1" ]; do i=$((i + 1)); u="$(printf 'OPERATOR 11-05 AB (BINDING, carry to every successor; decision %d): %s' "$((900 + i))" "$w92")"; printf '%s\n\n' "$u"; sz=$((sz + ${#u} + 2)); done; }
parts92() { find "$root/tester/$1/specs/decisions" -name 'chief-direction-*-p*.md' 2>/dev/null | wc -l | tr -d ' '; }
mk91 big92a "(46) other ruling" "-" "$(dirn92 "$old92")"; run91 big92a
check "9502 bound: a direction just above the old 40,000-byte part bound passes" "$rc91" "0"
check "9502 bound: a direction just above the old 40,000-byte part bound is one companion" "$(parts92 big92a)" "1"
mk91 big92b "(46) other ruling" "-" "$(dirn92 "$new92")"; run91 big92b
check "9502 bound: a direction just above the new 48,000-byte part bound is two companions" "$(parts92 big92b)" "2"
check "9502 bound: no companion is over 48,000 bytes" "$(find "$root/tester/big92b/specs/decisions" -name 'chief-direction-*-p*.md' -size +"$new92"c | wc -l | tr -d ' ')" "0"
w49="$(printf 'ruling text %.0s' $(seq 1 50))"
dirm49() { local i; for i in $(seq "$1" "$2"); do printf 'OPERATOR 11-05 AB (BINDING, carry to every successor; decision %d): %s\n\n' "$((900 + i))" "$w49"; done; }
idx49() { LC_ALL=C awk '$0 == "## Current direction" { f = 1; next } f && /^## / { exit } f && /^OPERATOR / { n += length($0) + 1 } END { print n + 0 }' "$1"; }
more49() { python3 -I -c 'import sys
p, add = sys.argv[1], sys.argv[2]
L = open(p, encoding="utf-8").read().split("\n")
c = L.index("## Current direction")
n = next(i for i in range(c + 1, len(L)) if L[i].startswith("## "))
L[n:n] = [add, ""]
open(p, "w", encoding="utf-8").write("\n".join(L))' "$1" "$2"; }
mk91 b49 "(46) other ruling" "-" "$(dirm49 1 30)"; run91 b49
c49="$root/tester/b49/DEMO-nextleg-${today}C-chief.md"
check "9649 direction budget: 30 rulings carry an index of at most 12000 bytes" "$([ "$(idx49 "$c49")" -le 12000 ] && echo yes || echo no)" "yes"
check "9649 direction budget: an index within its budget prints no overrun warning" "$(printf '%s\n' "$out91" | grep -c 'over its .*-byte budget')" "0"
first49="$(grep -m1 '^OPERATOR 11-05 AB, decision 901' "$c49" | cut -c1-90)"
more49 "$c49" "$(dirm49 31 60)" || check "9649 direction budget: 30 more rulings were added to the first successor doc" no yes
out49="$(chief next --bucket b49 --doc "$c49" 2>&1)"; rc49=$?
d49="$root/tester/b49/DEMO-nextleg-${today}D-chief.md"
check "9649 direction budget: the second succession passes" "$rc49" "0"
check "9649 direction budget: after 30 more rulings the earlier shortened lines are cut again and the index holds 12000 bytes" "$([ "$rc49" -eq 0 ] && [ "$(idx49 "$d49")" -le 12000 ] && echo yes || echo no)" "yes"
check "9649 direction budget: a line cut again still starts with its earlier reading" "$(grep -cF -- "$(printf '%s' "$first49" | cut -c1-70)" "$d49")" "1"
check "9649 direction budget: the second succession in budget prints no overrun warning" "$(printf '%s\n' "$out49" | grep -c 'over its .*-byte budget')" "0"
check "9649 direction budget: a companion holds the full original of the first ruling" "$(cat "$root"/tester/b49/specs/decisions/chief-direction-"${today}"*-p*.md | grep -c '^OPERATOR 11-05 AB (BINDING, carry to every successor; decision 901)' | sed 's/^[1-9][0-9]*$/held/')" "held"
check "9649 direction budget: a line cut again keeps its text from before the cut in a companion" "$(cat "$root"/tester/b49/specs/decisions/chief-direction-"${today}"*-p*.md | grep -c '^OPERATOR 11-05 AB, decision 901' | sed 's/^[1-9][0-9]*$/held/')" "held"
mk91 f49 "(46) other ruling" "-" "$(dirm49 1 200)"; run91 f49
check "9649 direction budget: 200 rulings pass" "$rc91" "0"
check "9649 direction budget: an index held over its budget by the per-ruling floor prints the overrun, with its size" "$(printf '%s\n' "$out91" | grep -c 'Current direction index is [0-9]* bytes for 200 rulings, over its 12000-byte budget')" "1"
mk91 g49 "(46) other ruling" "-" "$(dirm49 1 150)"; run91 g49
check "9649 direction budget: 150 rulings that fit once the first 40 get less than double the floor print no overrun" "$(printf '%s\n' "$out91" | grep -c 'over its .*-byte budget')" "0"
check "9649 direction budget: 150 rulings hold 12000 bytes" "$([ "$(idx49 "$root/tester/g49/DEMO-nextleg-${today}C-chief.md")" -le 12000 ] && echo yes || echo no)" "yes"
path49="OPERATOR 11-05 AB (BINDING, carry to every successor; decision 777): Never run scripts/evidence/drivers/himmel/9649.sh and keep every other word of this ruling in view as well"
mk91 k49 "(46) other ruling" "-" "$(dirm49 1 50)"$'\n\n'"$path49"$'\n\n'"$(dirm49 51 150)"; run91 k49
check "9649 direction budget: a reading with a long path after a short prefix is cut inside the path, not back to the prefix" "$(grep -c '^OPERATOR 11-05 AB, decision 777: Never run scripts/' "$root/tester/k49/DEMO-nextleg-${today}C-chief.md")" "1"
long49="OPERATOR 11-05 AB, decision 5 (carry): $w49"
mk91 h49 "(46) other ruling" "-" "$ptr92"$'\n\n'"$long49"$'\n\n'"$(dirm49 1 30)"; comp92 h49; run91 h49
check "9649 direction budget: a shortened-looking line with no full text in any companion passes" "$rc91" "0"
check "9649 direction budget: that line is cut in the successor" "$(grep -cF -- "$long49" "$root/tester/h49/DEMO-nextleg-${today}C-chief.md")" "0"
check "9649 direction budget: its text from before the cut is in a companion file" "$(cat "$root"/tester/h49/specs/decisions/chief-direction-"${today}"-p*.md | grep -cxF -- "$long49")" "1"
mk91 i49 "(46) other ruling" "-" "$ptr92"$'\n\n'"$long49"$'\n\n'"$(dirm49 1 30)"; mkdir -p "$root/tester/i49/specs/decisions"
printf '%s\n\n%s\n' '# Current direction, full text (part 1 of 1), byte for byte, written by chief.sh next' "OPERATOR 11-05 AB (BINDING, decision 7): $w49" > "$root/tester/i49/$rel92" || check "9649 direction budget: the earlier companion was written" no yes
run91 i49
check "9649 direction budget: a line whose wording another ruling's companion text shares keeps its own text in a companion" "$(cat "$root"/tester/i49/specs/decisions/chief-direction-"${today}"*-p*.md | grep -cxF -- "$long49")" "1"
long11="OPERATOR 11-05 AB, decision 11 (carry): $w49"
mk91 j49 "(46) other ruling" "-" "$ptr92"$'\n\n'"$long11"$'\n\n'"$(dirm49 1 30)"; mkdir -p "$root/tester/j49/specs/decisions"
printf '%s\n\n%s\n' '# Current direction, full text (part 1 of 1), byte for byte, written by chief.sh next' "OPERATOR 11-05 AB (BINDING, decision 7): $w49" > "$root/tester/j49/$rel92" || check "9649 direction budget: the earlier companion was written" no yes
run91 j49
check "9649 direction budget: a decision number equal to the month of an earlier ruling's date is not taken as that ruling" "$(cat "$root"/tester/j49/specs/decisions/chief-direction-"${today}"*-p*.md | grep -cxF -- "$long11")" "1"
xrun92() { rc92x=0; out92x="$(chief next --bucket "$2" --doc "$root/tester/$1/DEMO-nextleg-${today}B-chief.md" 2>&1)" || rc92x=$?; doc92x="$root/tester/$2/DEMO-nextleg-${today}C-chief.md"; }
xptr92() { grep -m 1 '^Full original text' "$doc92x" | grep -o 'specs/decisions/chief-direction-[A-Za-z0-9._-]*\.md'; }
xmiss92() { local n=0 r; for r in $(xptr92); do [ -r "$root/tester/$1/$r" ] || n=$((n + 1)); done; echo "$n"; }
xnamed92() { xptr92 | wc -l | tr -d ' '; }
mk91 xsrc92a "(46) other ruling" "-" "$ptr92"$'\n\n'"$sl92"$'\n\n'"$(dirn92 12100)"; comp92 xsrc92a; xrun92 xsrc92a xdst92a
check "9502 f: a cross-bucket next of an oversize shortened direction exits 0" "$rc92x" "0"
check "9502 f: that next prints no companion read warning" "$(printf '%s\n' "$out92x" | grep -c 'could not read')" "0"
check "9502 f: the successor pointer names a companion" "$([ "$(xnamed92)" -ge 1 ] && echo yes || echo no)" "yes"
check "9502 f: every companion the successor pointer names is readable in the successor bucket" "$(xmiss92 xdst92a)" "0"
mk91 xsrc92b "(46) other ruling" "-" "$ptr92"$'\n\n'"$sl92"; comp92 xsrc92b; xrun92 xsrc92b xdst92b
check "9502 f: a cross-bucket next of a short shortened direction exits 0" "$rc92x" "0"
check "9502 f: the short successor pointer names a companion" "$([ "$(xnamed92)" -ge 1 ] && echo yes || echo no)" "yes"
check "9502 f: every companion a short successor pointer names is readable in the successor bucket" "$(xmiss92 xdst92b)" "0"
mk91 xsrc92c "(46) other ruling" "-" "$ptr92"$'\n\n'"$sl92"; comp92 xsrc92c; comp92 xdst92c; echo different >> "$root/tester/xdst92c/$rel92"; xrun92 xsrc92c xdst92c
check "9502 f: a successor bucket holding a different companion of that name refuses (exit 1)" "$rc92x" "1"
check "9502 f: that refusal writes no successor doc" "$([ -f "$doc92x" ] && echo yes || echo no)" "no"
mk91 hdr91 "(46) other ruling" "-" "$dir91"
cat > "$root/tester/hdr91/DEMO-nextleg-${today}B-chief-HANDOFF.md" <<'HDR'
# DF → DG handoff state

> **This file wins over the DF Results tail**; use that tail
> only where a section here is empty.

**Head:** `e40b42b195b58c7ec4c0c06a676ed29e0115f7cb` on `main` at `/example/himmel`, remote `https://github.com/example/himmel.git`.
**Bank at write:** unavailable — run usage-preflight.sh
**Operator:** `<at the station / away / asleep>`.

## How DG starts

Run ACTION ZERO from `HIMMEL-nextleg-2026-10-22DG-roadmap-chief.md` unchanged; expect at the root sweep
`<the locks the successor should find>`. Kit: `/example/himmel/scripts/handover/chief-kit`.
HDR
run91 hdr91
check "91 an existing HANDOFF with a placeholder Operator line is reported" "$(printf '%s\n' "$out91" | grep -cF '**Operator:** `<at the station')" "1"
# shellcheck disable=SC2016  # the backticks are literal markdown code spans
check "91 an existing HANDOFF with a placeholder root-sweep line is reported" "$(printf '%s\n' "$out91" | grep -cF '`<the locks the successor should find>`')" "1"
mk91 hdr91b "(46) other ruling" "-" "$dir91"
printf '%s\n' '**Operator:** at the station.' > "$root/tester/hdr91b/DEMO-nextleg-${today}B-chief-HANDOFF.md"; run91 hdr91b
check "91 a filled existing HANDOFF is not reported" "$(printf '%s\n' "$out91" | grep -c 'template placeholders')" "0"

q_seg() { if [ $(($1 % 2)) -eq 0 ]; then printf ' || (X%s %02d:1xZ; MERGED %d) %d delta echo foxtrot' "$2" "$1" "$((5000 + $1))" "$((5050 + $1))"; else printf ' || prior V%s queue: (V%s %02d:5xZ; READY %d) %d golf hotel' "$2" "$2" "$1" "$((5000 + $1))" "$((5050 + $1))"; fi; }
q_old3="$(q_seg 0 S)$(q_seg 1 X)"
q_old24=""
for _i in $(seq 0 21); do q_old24="$q_old24$(q_seg "$_i" "$(printf '%s' ABCDEFGHIJKLMNOPQRSTUVW | cut -c$((_i + 1)))")"; done
q_old24="$q_old24 || (WH 07:1xZ) 5053 9689 india at ee673e94"
for _q in q3:"$q_old3" q24:"$q_old24"; do
    _b="${_q%%:*}"; _old="${_q#*:}"
    mkq "$_b" "$q_new$_old"; run91 "$_b"
    check "9838 $_b: next over the queue line exits 0" "$rc91" "0"
    _seeded="$(sed -n 's/^queue: //p' "$root/tester/$_b/DEMO-nextleg-${today}C-chief.md")"
    _older=2; [ "$_b" = q24 ] && _older=23
    check "9838 $_b: the seeded queue: line is the newest segment and a pointer that counts the older segments" "$_seeded" "$q_new || chief.sh next queue overflow: older $_older, shortened 0, moved 0; list: chief.sh overflow --doc $root/tester/$_b/DEMO-nextleg-${today}C-chief.md"
    printf '## queue: older segments, trimmed by chief.sh next from DEMO-nextleg-%sB-chief\n\n%s\n\n' "$today" "$_old" > "$tmp/$_b.want-hist"
    check "9838 $_b: the history file holds every older segment byte for byte" "$(cmp -s "$tmp/$_b.want-hist" "$root/tester/$_b/specs/decisions/chief-history-$today.md" && echo same || echo differs)" "same"
    check "9838 $_b: the HANDOFF's held queue is the seeded line, without the older segments" \
        "$(grep -cxF "**Held queue:** queue: $_seeded" "$root/tester/$_b/DEMO-nextleg-${today}B-chief-HANDOFF.md")/$(grep -cF -- "$_old" "$root/tester/$_b/DEMO-nextleg-${today}B-chief-HANDOFF.md")" "1/0"
done
mkq q1 "$q_new"; run91 q1
check "9838 q1: a one-segment queue: line is seeded whole" "$(sed -n 's/^queue: //p' "$root/tester/q1/DEMO-nextleg-${today}C-chief.md")" "$q_new"

dir9846='OPERATOR 11-11 ZA (BINDING, decision 901): alpha, the full text of 901.

OPERATOR 11-11 ZA (BINDING, decision 902): bravo, the full text of 902.

OPERATOR 11-10 YZ (BINDING, decision 904): charlie, the full text of 904.

OPERATOR 11-10 YZ (BINDING, decision 905): delta, the full text of 905, which no ledger row holds.'
rif="$fixture_repo/scripts/handover/chief-kit/rulings-in-force.sh"
for _b in rif9846 noledger9846; do
    mk91 "$_b" "(46) other ruling" "-" "$dir9846"
    mkdir -p "$root/tester/$_b/specs/decisions"
    for _n in 901 902 904; do printf 'OPERATOR words of %s.\n' "$_n" > "$root/tester/$_b/specs/decisions/verbatim-decision-$_n-x.txt"; done
done
old9846="$(python3 -I -c 'import datetime; print(datetime.date.today() - datetime.timedelta(days=10))')"
for _n in 906 907 908; do printf 'OPERATOR words of %s.\n' "$_n" > "$root/tester/rif9846/specs/decisions/verbatim-decision-$_n-x.txt"; done
printf '%s-9001\n' "$KP" > "$root/tester/rif9846/specs/decisions/closed-keys.txt"
bash "$rif" record --bucket "$root/tester/rif9846" --id 906 --status in-force --date "$old9846" --line 'foxtrot older than 7 days, no topic' --path specs/decisions/verbatim-decision-906-x.txt >/dev/null
_k9846=HIMMEL
printf 'OPERATOR words of 907 on %s-9001.\n' "$_k9846" > "$root/tester/rif9846/specs/decisions/verbatim-decision-907-x.txt"
bash "$rif" record --bucket "$root/tester/rif9846" --id 907 --status in-force --date "$today" --line 'golf on closed '"$_k9846"'-9001 only' --path specs/decisions/verbatim-decision-907-x.txt --kind disposition --tickets "${_k9846}-9001" >/dev/null
bash "$rif" record --bucket "$root/tester/rif9846" --id 908 --status in-force --date "$today" --line 'hotel on open '"$_k9846"'-9002' --path specs/decisions/verbatim-decision-908-x.txt >/dev/null
bash "$rif" record --bucket "$root/tester/rif9846" --id 901 --status in-force --date "$today" --line 'alpha in force' --path specs/decisions/verbatim-decision-901-x.txt >/dev/null
bash "$rif" record --bucket "$root/tester/rif9846" --id 902 --status 'superseded-by 903' --date 2026-11-11 --line 'bravo superseded' --path specs/decisions/verbatim-decision-902-x.txt >/dev/null
bash "$rif" record --bucket "$root/tester/rif9846" --id 904 --status "done" --date 2026-11-10 --line 'charlie done' --path specs/decisions/verbatim-decision-904-x.txt >/dev/null
run91 rif9846
d9846="$(sed -n '/^## Current direction$/,/^## [^C]/p' "$root/tester/rif9846/DEMO-nextleg-${today}C-chief.md")"
check "9846 next with a ledger exits 0" "$rc91" "0"
check "9846 the in-force ruling is indexed from the ledger" "$(printf '%s\n' "$d9846" | grep -cxF "901 $today alpha in force (verbatim 901-x)")" "1"
check "10780 a ruling of the last 7 days stays" "$(printf '%s\n' "$d9846" | grep -c '^908 ')" "1"
check "10780 a ruling whose only key is Done leaves the block" "$(printf '%s\n' "$d9846" | grep -c '^907 ')" "0"
check "10780 no Older in force line" "$(printf '%s\n' "$d9846" | grep -c '^Older in force')" "0"
check "10780 an older unfolded ruling is cut, and the head counts it" "$(printf '%s\n' "$d9846" | grep -c '^906 ')/$(printf '%s\n' "$d9846" | grep -c '^Rulings in force (3; left out: 2 done, 1 superseded, 0 dispositions (find --ticket), 1 rules older than 7 days or past the line cap (find);')" "0/1"
check "9846 the superseded and done rulings leave the block" "$(printf '%s\n' "$d9846" | grep -cE 'decision 90[24]|^90[24] ')" "0"
check "9846 a ruling with no ledger row is carried" "$(printf '%s\n' "$d9846" | grep -c '^OPERATOR 11-10 YZ, decision 905: delta')" "1"
c9846=0; for _r in $(printf '%s\n' "$d9846" | grep -m 1 '^Full original text' | grep -o 'specs/decisions/chief-direction-[A-Za-z0-9._-]*\.md'); do c9846=$((c9846 + $(grep -cxF -e 'OPERATOR 11-11 ZA (BINDING, decision 902): bravo, the full text of 902.' -e 'OPERATOR 11-10 YZ (BINDING, decision 904): charlie, the full text of 904.' "$root/tester/rif9846/$_r"))); done
check "9846 the companions keep the full text of the rulings that left, byte for byte" "$c9846" "2"
body9846() { awk '$0 == "## Current direction" { f = 1; next } f && /^## / { exit } f' "$root/tester/$1/DEMO-nextleg-${today}C-chief.md"; }
mk91 rif9846b "(46) other ruling" "-" "$(body9846 rif9846)"
cp -R "$root/tester/rif9846/specs" "$root/tester/rif9846b/"
run91 rif9846b
check "9846 a second next over the successor doc renders the same index paragraph" \
    "$(body9846 rif9846b | sed -n '/^Rulings in force (/,/^$/p')" "$(body9846 rif9846 | sed -n '/^Rulings in force (/,/^$/p')"
mk91 f2x9846 "(46) other ruling" "-" "Full original text of every ruling, byte for byte, is in 0 files under the bucket ().

Rulings in force (1; left out: 0 done, 0 superseded; year 2026 unless a head shows one):
Other verbatim paths:
OPERATOR 11-12 ZQ (BINDING): a raw ruling typed inside the index paragraph.
901 2026-11-11 alpha in force (verbatim 901-x)
777 2026-11-01 a row whose id the ledger lacks (verbatim 777-x)"
mkdir -p "$root/tester/f2x9846/specs/decisions"
printf 'OPERATOR words of 901.\n' > "$root/tester/f2x9846/specs/decisions/verbatim-decision-901-x.txt"
bash "$rif" record --bucket "$root/tester/f2x9846" --id 901 --status in-force --date "$today" --line 'alpha in force' --path specs/decisions/verbatim-decision-901-x.txt >/dev/null
run91 f2x9846
check "11657 8b a raw OPERATOR line inside the index paragraph absorbs no row below it, the unledgered 777 row is kept after the new index, and the ledger still indexes 901" \
    "$(body9846 f2x9846 | grep -c '^OPERATOR 11-12 ZQ.* / 777 ')/$(body9846 f2x9846 | grep -cxF 'Other verbatim paths 777 2026-11-01 a row whose id the ledger lacks (verbatim 777-x)')/$(body9846 f2x9846 | grep -cxF "901 $today alpha in force (verbatim 901-x)")" "0/1/1"
if [ "$HOST_MODES_STICK" -eq 1 ]; then
    mk91 rc2x9846 "(46) other ruling" "-" "$dir9846"
    mkdir -p "$root/tester/rc2x9846/specs/decisions"
    printf 'OPERATOR words of 902.\n' > "$root/tester/rc2x9846/specs/decisions/verbatim-decision-902-x.txt"
    bash "$rif" record --bucket "$root/tester/rc2x9846" --id 902 --status "done" --date 2026-11-11 --line 'bravo done' --path specs/decisions/verbatim-decision-902-x.txt >/dev/null
    chmod 555 "$root/tester/rc2x9846/specs/decisions"
    run91 rc2x9846
    chmod 755 "$root/tester/rc2x9846/specs/decisions"
    check "9846 a failed companion write with a ledger present exits 0" "$rc91" "0"
    check "9846 a failed companion write with a ledger present carries the block whole" \
        "$(sed -n '/^## Current direction$/,/^## [^C]/p' "$root/tester/rc2x9846/DEMO-nextleg-${today}C-chief.md" | grep -cxF -e 'OPERATOR 11-11 ZA (BINDING, decision 901): alpha, the full text of 901.' -e 'OPERATOR 11-11 ZA (BINDING, decision 902): bravo, the full text of 902.' -e 'OPERATOR 11-10 YZ (BINDING, decision 904): charlie, the full text of 904.' -e 'OPERATOR 11-10 YZ (BINDING, decision 905): delta, the full text of 905, which no ledger row holds.')/$(grep -c '^Rulings in force (' "$root/tester/rc2x9846/DEMO-nextleg-${today}C-chief.md")" "4/0"
else
    echo "ok - SKIPPED: 9846 failed companion write: chmod does not stick on this host"
fi
mk91 cite9846 "(46) other ruling" "-" "OPERATOR 11-11 ZB (BINDING): replaces decision 901 with the golf rule.

$dir9846"
mkdir -p "$root/tester/cite9846/specs/decisions"
printf 'OPERATOR words of 901.\n' > "$root/tester/cite9846/specs/decisions/verbatim-decision-901-x.txt"
bash "$rif" record --bucket "$root/tester/cite9846" --id 901 --status "done" --date 2026-11-11 --line 'alpha done' --path specs/decisions/verbatim-decision-901-x.txt >/dev/null
run91 cite9846
d9846c="$(sed -n '/^## Current direction$/,/^## [^C]/p' "$root/tester/cite9846/DEMO-nextleg-${today}C-chief.md")"
check "9846 an unnumbered ruling that only cites a ledgered number is carried" "$(printf '%s\n' "$d9846c" | grep -c '^OPERATOR 11-11 ZB, decision 901: replaces decision 901')" "1"
check "9846 the ruling numbered 901 itself leaves" "$(printf '%s\n' "$d9846c" | grep -c '^OPERATOR 11-11 ZA, decision 901:')" "0"
check "9846 the read-all-companions duty stays with the unnumbered ruling" "$(printf '%s\n' "$d9846c" | grep '^Full original text' | grep -c 'READ ALL OF those files')" "1"
run91 noledger9846
check "9846 with no ledger the block is carried as today" "$(sed -n '/^## Current direction$/,/^## [^C]/p' "$root/tester/noledger9846/DEMO-nextleg-${today}C-chief.md" | grep -cxF -e 'OPERATOR 11-11 ZA (BINDING, decision 902): bravo, the full text of 902.' -e 'OPERATOR 11-10 YZ (BINDING, decision 904): charlie, the full text of 904.')" "2"

mk91 rep8b "(46) other ruling" "-" "$dir9846"
mkdir -p "$root/tester/rep8b/specs/decisions"
printf 'OPERATOR words of 901.\n' > "$root/tester/rep8b/specs/decisions/verbatim-decision-901-x.txt"
printf 'OPERATOR words of 950, filed and never recorded.\n' > "$root/tester/rep8b/specs/decisions/verbatim-decision-950-x.txt"
bash "$rif" record --bucket "$root/tester/rep8b" --id 901 --status in-force --date "$today" --line 'alpha in force' --path specs/decisions/verbatim-decision-901-x.txt >/dev/null
run91 rep8b
doc8b="$root/tester/rep8b/DEMO-nextleg-${today}C-chief.md"
check "11657 8b next on a bucket with an unrecorded fresh decision file exits 0" "$rc91" "0"
check "11657 8b the report paragraph holds the count and the UNRECORDED line" "$(sed -n '/^Rulings record report: /,/^$/p' "$doc8b")" "Rulings record report: 1 problem (the first 10 lines of \`rulings-in-force.sh report --bucket $root/tester/rep8b\`):
UNRECORDED 950 specs/decisions/verbatim-decision-950-x.txt"
check "11657 8b the report paragraph sits just before ## Current direction" "$(awk '/^Rulings record report: /{ f = 1 } f && /^$/ { getline; print; exit }' "$doc8b")" "## Current direction"
check "11657 8b the report is not inside the direction block" "$(body9846 rep8b | grep -c 'Rulings record report')" "0"
mk91 rep8c "(46) other ruling" "-" "$dir9846"
mkdir -p "$root/tester/rep8c/specs/decisions"
for _n in $(seq 961 972); do printf 'OPERATOR words of %s.\n' "$_n" > "$root/tester/rep8c/specs/decisions/verbatim-decision-$_n-x.txt"; done
run91 rep8c
check "11657 8b the report paragraph holds the count and the first 10 problem lines" "$(sed -n '/^Rulings record report: /,/^$/p' "$root/tester/rep8c/DEMO-nextleg-${today}C-chief.md" | sed -n '1s/ (the first.*//p')/$(sed -n '/^Rulings record report: /,/^$/p' "$root/tester/rep8c/DEMO-nextleg-${today}C-chief.md" | grep -c '^UNRECORDED ')" "Rulings record report: 12 problems/10"
mkdir -p "$root/tester/rep8b2"
cp "$doc8b" "$root/tester/rep8b2/DEMO-nextleg-${today}B-chief.md"
cp -R "$root/tester/rep8b/specs" "$root/tester/rep8b2/"
run91 rep8b2
check "11657 8b a second handover exits 0" "$rc91" "0"
check "11657 8b a second handover holds one report paragraph" "$(grep -c '^Rulings record report: ' "$root/tester/rep8b2/DEMO-nextleg-${today}C-chief.md")" "1"
check "11657 8b next writes no ledger row into the doc" "$(grep -c '^{"id"' "$doc8b")" "0"
check "11657 8b chief.sh names the ledger file only on the path of its existence test" "$(grep -c 'rulings-in-force\.jsonl' "$C")" "1"
# shellcheck disable=SC2016
check "11657 8b chief.sh tests the ledger for existence and reads it only through rulings-in-force.sh" "$(grep -F '$ledger' "$C" | grep -cvF -e 'local ledger=' -e '[ -f "$ledger" ]' -e 'could not render the rulings in force from $ledger')" "0"
mk91 ck8b "(46) other ruling" "-" "$dir9846"
mkdir -p "$root/tester/ck8b/specs/decisions" "$tmp/mirror8b"
printf 'OPERATOR words of 901.\n' > "$root/tester/ck8b/specs/decisions/verbatim-decision-901-x.txt"
k8b="${_k9846}-9003"
printf 'OPERATOR words of 960 on %s.\n' "$k8b" > "$root/tester/ck8b/specs/decisions/verbatim-decision-960-x.txt"
bash "$rif" record --bucket "$root/tester/ck8b" --id 901 --status in-force --date "$today" --line 'alpha in force' --path specs/decisions/verbatim-decision-901-x.txt >/dev/null
bash "$rif" record --bucket "$root/tester/ck8b" --id 960 --status in-force --date "$today" --line "india placed on $k8b" --path specs/decisions/verbatim-decision-960-x.txt --kind disposition --tickets "$k8b" >/dev/null
printf -- '---\nkey: "%s"\nstatus: "Done"\nstatusCategory: "Done"\n---\n' "$k8b" > "$tmp/mirror8b/$k8b.md"
HIMMEL_JIRA_MIRROR="$tmp/mirror8b"; run91 ck8b; HIMMEL_JIRA_MIRROR="$tmp/no-jira-mirror"
check "11657 8b next writes closed-keys.txt from the Jira mirror before it renders" "$(grep -cxF "$k8b" "$root/tester/ck8b/specs/decisions/closed-keys.txt" 2>/dev/null)" "1"
check "11657 8b a disposition whose ticket the mirror shows Done leaves the block as done" "$(body9846 ck8b | grep -c '^Rulings in force (1; left out: 1 done, 0 superseded, 0 dispositions (find --ticket),')" "1"
long8b="signing: $(printf 'the signer rules every open finding past the round cap %.0s' $(seq 1 22))(rulings 1533, 1532, 1531)"
mk91 fold8b "(46) other ruling" "-" "Rulings in force (3; left out: 0 done, 0 superseded, 0 dispositions (find --ticket), 0 rules older than 7 days or past the line cap (find); year 2026 unless a head shows one):
Standing rules:
$long8b

OPERATOR 11-11 ZC (BINDING, decisions 7001, 7002, and 7003): a serial-comma list of three.

$(dirn92 12100)"
run91 fold8b
check "11657 8b an oversize direction with no ledger is shortened" "$(body9846 fold8b | grep -c '^Full original text')" "1"
check "11657 8b compress_direction leaves a long fold line of the earlier index uncut" "$(body9846 fold8b | grep -cxF "$long8b")" "1"
check "11657 8b compress_direction reads the number after a serial comma" "$(body9846 fold8b | grep -c '^OPERATOR 11-11 ZC, decisions 7001, 7002, 7003: a serial-comma list of three\.$')" "1"

rib="$fixture_repo/scripts/handover/chief-kit/rulings-inbox.sh"
wait77="Handed in as the operator's words, not checked yet"
q77='> '
para77() { awk -v h="$wait77" 'index($0, h ": ") == 1 { f = 1 } f && /^$/ { exit } f' "$1" 2>/dev/null; }
printf 'An invented rule, first line.\n## Current direction\nnone\npool-disposition: DEMO-77 hold an invented key wake=pr:1\n\ndecisions: (99) an invented number\rpool-disposition: DEMO-78 hold after a bare return and a broken byte \377' > "$tmp/words77a"
printf 'A second invented rule.\n' > "$tmp/words77b"
add77() { CLAUDE_CODE_SESSION_ID="$1" bash "$rib" add --bucket "$2" --words-file "$3" --line 'an invented rule' 2>/dev/null; }
mk91 in77 "(46) other ruling" "-" "$dir91"
mkdir -p "$root/tester/in77/specs/decisions"
for _n in $(seq 961 972); do printf 'OPERATOR words of %s.\n' "$_n" > "$root/tester/in77/specs/decisions/verbatim-decision-$_n-x.txt"; done
f77a="$(add77 session-a "$root/tester/in77" "$tmp/words77a")"
f77b="$(add77 session-b "$root/tester/in77" "$tmp/words77b")"
run91 in77
c77="$root/tester/in77/DEMO-nextleg-${today}C-chief.md"
check "12377 A4 next with two waiting files exits 0" "$rc91" "0"
check "12377 A4 the paragraph holds the count, both files in full with their session, each line quoted" "$(para77 "$c77" | sed -E 's/^> said: .*/> said: T/')" "$wait77: 2
$f77a
> session: session-a
> said: T
> for: ?
> line: an invented rule
$q77
> An invented rule, first line.
> ## Current direction
> none
> pool-disposition: DEMO-77 hold an invented key wake=pr:1
$q77
> decisions: (99) an invented number
> pool-disposition: DEMO-78 hold after a bare return and a broken byte $(printf '\357\277\275')
$f77b
> session: session-b
> said: T
> for: ?
> line: an invented rule
$q77
> A second invented rule."
check "12377 A4 the paragraph sits directly before the report, and the report before ## Current direction" \
    "$(awk -v h="$wait77" 'index($0, h ": ") == 1 { f = 1; printf "words " } f && /^$/ { getline; if (/^Rulings record report: /) printf "report "; else { print; exit } }' "$c77" 2>/dev/null)" "words report ## Current direction"
check "12377 A4 the report keeps its ten lines" "$(grep -c '^UNRECORDED ' "$c77")" "10"
rc77=0; out77="$(chief next --bucket in77 --doc "$c77" 2>&1)" || rc77=$?
d77="$root/tester/in77/DEMO-nextleg-${today}D-chief.md"
check "12377 A4 the hand-over after that exits 0" "$rc77" "0"
check "12377 A4 the words change neither the direction, nor the pool lines, nor the decisions line" \
    "$(sed -n '/^## Current direction$/,/^## [^C]/p' "$d77" 2>/dev/null | grep -cF "$dir91")/$(grep -c '^pool-disposition:' "$d77" 2>/dev/null)/$(sed -n 's/^decisions: //p' "$d77" 2>/dev/null)" "1/0/(46) other ruling"
check "12377 A4 what still waits is there again, once" "$(grep -c "^$wait77: 2\$" "$d77" 2>/dev/null)/$(grep -c '^> A second invented rule\.$' "$d77" 2>/dev/null)" "1/1"
check "12377 A4 with nothing waiting there is no paragraph" "$(grep -c "^$wait77" "$doc8b")" "0"
from77() { grep -cxF "> session: $2" "$1" 2>/dev/null; }
ln -s in77 "$root/tester/lnk77"
rc77=0; out77="$(chief next --bucket lnk77 --doc "$d77" 2>&1)" || rc77=$?
e77="$root/tester/in77/DEMO-nextleg-${today}E-chief.md"
check "12377 A4 the same folder under a linked name shows each waiting rule once" \
    "$rc77/$(grep -c "^$wait77: 2\$" "$e77" 2>/dev/null)/$(from77 "$e77" session-a)/$(from77 "$e77" session-b)" "0/1/1/1"
mk91 old77 "(46) other ruling" "-" "$dir91"
mkdir -p "$root/tester/dst77"
add77 session-o "$root/tester/old77" "$tmp/words77b" >/dev/null
add77 session-d "$root/tester/dst77" "$tmp/words77b" >/dev/null
xrun92 old77 dst77
check "12377 A4 a hand-over into another folder shows what waits in the old and in the new one" \
    "$rc92x/$(grep -c "^$wait77: 2\$" "$doc92x" 2>/dev/null)/$(from77 "$doc92x" session-o)/$(from77 "$doc92x" session-d)" "0/1/1/1"
rc77=0; bash "$rib" "done" "$(para77 "$doc92x" | grep '^/.*/old77/')" --reason 'invented, not a rule' --bucket "$root/tester/old77" >/dev/null 2>&1 || rc77=$?
check "12377 A4 the path shown from the old folder closes with --bucket <old folder>" "$rc77/$(bash "$rib" list --bucket "$root/tester/old77")" "0/"
mkdir -p "$root/tester/new77"
f77n="$(add77 session-n "$root/tester/new77" "$tmp/words77b")"
out77n="$(chief new --bucket new77)"
n77="$root/tester/new77/DEMO-nextleg-${today}A-chief.md"
check "12377 A4 new prints it too, directly before ## Current direction" \
    "$(para77 "$n77" | sed -n '1,3p;$p')/$(awk -v h="$wait77" 'index($0, h ": ") == 1 { f = 1 } f && /^$/ { getline; print; exit }' "$n77")" "$wait77: 1
$f77n
> session: session-n
> A second invented rule./## Current direction"
words77="$(awk 'index($0, "> **Words handed in.**") == 1 { f = 1 } f && /^$/ { exit } f { sub(/^> ?/, ""); printf "%s ", $0 }' "$fixture_repo/docs/handover/chief-sections/live-state.md")"
has77() { grep -qF -- "$1" <<<"$words77" && printf yes || printf no; }
check "12377 A4 a new chief's document names the section for each worker's report, and that section has list and add for Operator rule:, on its own folder" \
    "$(grep -F "At each worker's report" "$n77" | grep -F '"Words handed in"' | grep -cF 'chief-sections/live-state.md')/$(has77 "\`bash <kit>/rulings-inbox.sh list --bucket <bucket>\`")/$(has77 "\`rulings-inbox.sh add --words-file <file> --line <one line> --session <id> --bucket <bucket>\` for each \`Operator rule:\`")/$(has77 "your own folder as \`<bucket>\`")" "1/yes/yes/yes"
HANDOVER_DIR="$root" bash "$QL" release "$n77" "$(token_of "$out77n")" >/dev/null 2>&1

new77() { local said; said="$(chief new --bucket "$1" 2>/dev/null)"; HANDOVER_DIR="$root" bash "$QL" release "$root/tester/$1/DEMO-nextleg-${today}A-chief.md" "$(token_of "$said")" >/dev/null 2>&1; }
printf 'words only this user may read\n' > "$tmp/private77"
for _s in rep r; do
    mkdir -p "$root/tester/path77$_s"
    [ "$_s" = rep ] || add77 session-p "$root/tester/path77$_s" "$tmp/words77b" >/dev/null
    ln -s "$tmp/private77" "$root/tester/path77$_s/DEMO-nextleg-${today}A-chief.md.$_s"
    new77 "path77$_s"
    check "12377 A4 a link beside the new document (.$_s) does not lead the chief into another file" "$(cat "$tmp/private77" 2>/dev/null)" "words only this user may read"
    printf 'words only this user may read\n' > "$tmp/private77"
done
check "12377 A4 the words still reach the document beside that link" "$(grep -c '^> A second invented rule\.$' "$root/tester/path77r/DEMO-nextleg-${today}A-chief.md" 2>/dev/null)" "1"

mkdir -p "$root/tester/swap77"
f77s="$(add77 session-s "$root/tester/swap77" "$tmp/words77b")"
cp "$rib" "$tmp/rib77"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nbash "%s" "$@" || exit\n[ "$1" != list ] || ln -sf "%s" "%s"\n' "$tmp/rib77" "$tmp/private77" "$f77s" > "$rib"
new77 swap77
cp "$tmp/rib77" "$rib"
s77="$root/tester/swap77/DEMO-nextleg-${today}A-chief.md"
check "12377 A4 a waiting file that becomes a link after the list is not followed, and the document says it could not be read" \
    "$(grep -c 'words only this user may read' "$s77" 2>/dev/null)/$(para77 "$s77" | grep -c '^> could not be read: ')" "0/1"

mkdir -p "$root/tester/move77" "$tmp/private77d"
f77m="$(add77 session-m "$root/tester/move77" "$tmp/words77b")"
cp "$tmp/private77" "$tmp/private77d/${f77m##*/}"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nbash "%s" "$@" || exit\n[ "$1" != list ] || { mv "%s" "%s.away" && ln -s "%s" "%s"; }\n' "$tmp/rib77" "${f77m%/*}" "${f77m%/*}" "$tmp/private77d" "${f77m%/*}" > "$rib"
new77 move77
cp "$tmp/rib77" "$rib"
m77="$root/tester/move77/DEMO-nextleg-${today}A-chief.md"
check "12377 A4 an inbox that becomes a link after the list is not followed either: the words come from the folder opened before" \
    "$(grep -c 'words only this user may read' "$m77" 2>/dev/null)/$(para77 "$m77" | grep -c '^> A second invented rule\.$')" "0/1"

mkdir -p "$root/tester/held77"
f77h="$(add77 session-h "$root/tester/held77" "$tmp/words77b")"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nbash "%s" "$@" || exit\n[ "$1" != list ] || { cp -R "%s" "%s" && cp -f "%s" "%s" && mv "%s" "%s.away" && ln -s "%s" "%s"; }\n' "$tmp/rib77" \
    "$root/tester/held77" "$tmp/other77" "$tmp/private77" "$tmp/other77/specs/decisions/inbox/${f77h##*/}" \
    "$root/tester/held77" "$root/tester/held77" "$tmp/other77" "$root/tester/held77" > "$rib"
new77 held77
cp "$tmp/rib77" "$rib"
rm -f "$root/tester/held77"; mv "$root/tester/held77.away" "$root/tester/held77"
h77="$tmp/other77/DEMO-nextleg-${today}A-chief.md"
check "12377 A4 the words shown are those of the folder that was opened before the list" \
    "$(grep -c 'words only this user may read' "$h77" 2>/dev/null)/$(para77 "$h77" | grep -c '^> A second invented rule\.$')" "0/1"

if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP - 12377 A4 a folder that may be entered but not read: this runs as root"
else
    for _s in specs specs/decisions; do
        g77="only77${_s##*/}"
        mkdir -p "$root/tester/$g77"
        f77g="$(add77 session-g "$root/tester/$g77" "$tmp/words77b")"
        chmod 0311 "$root/tester/$g77/$_s"
        l77="$(bash "$rib" list --bucket "$root/tester/$g77" 2>/dev/null)"
        new77 "$g77"
        chmod 0755 "$root/tester/$g77/$_s"
        g77="$root/tester/$g77/DEMO-nextleg-${today}A-chief.md"
        check "12377 A4 $_s may be entered but not read: list and the hand-over both show the words" \
            "$l77/$(para77 "$g77" | grep -cxF "$f77g")/$(para77 "$g77" | grep -c '^> A second invented rule\.$')" "$f77g/1/1"
    done
fi

mkdir -p "$root/tester/temp77" "$tmp/latetemp"
add77 session-t "$root/tester/temp77" "$tmp/words77b" >/dev/null
# shellcheck disable=SC2016
printf '#!/bin/sh\nmade="$("%s" "$@")" || exit\nfor last; do :; done\ncase "$last" in *-chief.md.XXXXXX) rm -f "$made"; ln -s "%s" "$made" ;; esac\nprintf "%%s\\n" "$made"\n' "$(command -v mktemp)" "$tmp/private77" > "$tmp/latetemp/mktemp"
chmod +x "$tmp/latetemp/mktemp"
PATH="$tmp/latetemp:$PATH" new77 temp77
check "12377 A4 a scratch file beside the document that becomes a link does not lead the chief into another file" \
    "$(cat "$tmp/private77" 2>/dev/null)/$(grep -c '^> A second invented rule\.$' "$root/tester/temp77/DEMO-nextleg-${today}A-chief.md" 2>/dev/null)" "words only this user may read/1"
printf 'words only this user may read\n' > "$tmp/private77"

if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP - 12377 A4 a closed folder above the inbox: this runs as root"
else
    mk91 shut77 "(46) other ruling" "-" "$dir91"
    mkdir -p "$root/tester/shutdst77"
    add77 session-c "$root/tester/shut77" "$tmp/words77b" >/dev/null
    chmod 000 "$root/tester/shut77/specs/decisions"
    xrun92 shut77 shutdst77
    chmod 755 "$root/tester/shut77/specs/decisions"
    check "12377 A4 an inbox under a closed folder is named as unknown, never left out" \
        "$(grep -c "^$wait77: unknown in " "$doc92x" 2>/dev/null)/$(printf '%s\n' "$out92x" | grep -c 'could not list the words handed in')" "1/1"
fi

mkdir -p "$tmp/a5/state/tester/demo"
cp -R "$fixture_repo" "$tmp/a5/Demo"
git -C "$tmp/a5/Demo" add -A && git -C "$tmp/a5/Demo" -c user.name=fixture -c user.email=fixture commit -qm fixture && git -C "$tmp/a5/Demo" worktree add -q -b work "$tmp/a5/linked"
printf 'HANDOVER_DIR=%s\nUSER_SLUG=tester\n' "$tmp/a5/state" > "$tmp/a5/Demo/.env"
printf '# B — CHIEF — successor to none (fill signal 70 %%)\n\n## Live state\ndecisions: (46) other ruling\n\n## Current direction\n\n%s\n\n## Results\n' "$dir91" > "$tmp/a5/state/tester/demo/DEMO-nextleg-${today}B-chief.md"
bare77() { ( cd "$1" && shift && env -u HANDOVER_DIR -u USER_SLUG -u HIMMEL_BUCKET_DIR -u CHIEF_BUCKET JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR="$tmp/defaultwork" "$@" ); }
rc77=0; bare77 "$tmp/a5/linked" bash scripts/handover/chief-kit/rulings-inbox.sh add --words-file "$tmp/words77b" --line 'an invented rule' >/dev/null 2>&1 || rc77=$?
check "12377 A5 add without --bucket from a linked worktree of a checkout named Demo exits 0" "$rc77" "0"
rc77=0; out77="$(bare77 "$tmp/a5/Demo" bash scripts/handover/chief/chief.sh next 2>&1)" || rc77=$?
check "12377 A5 chief.sh next in the primary checkout shows the rule" "$rc77/$(grep -c '^> A second invented rule\.$' "$tmp/a5/state/tester/demo/DEMO-nextleg-${today}C-chief.md" 2>/dev/null)" "0/1"

out92="$(chief new --bucket chief92)"
token92="$(token_of "$out92")"
doc92A="$root/tester/chief92/DEMO-nextleg-${today}A-chief.md"
check "92 new names the chief doc *-chief" "$([ -f "$doc92A" ] && echo yes)" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$doc92A" "$token92" >/dev/null 2>&1

root93="$tmp/root93"; mkdir -p "$root93/tester/b93"
stub_doc old > "$root93/tester/b93/ACME-nextleg-2026-10-01AG-chief.md"
stub_doc live > "$root93/tester/b93/ACME-nextleg-2026-10-25FY-roadmap-chief.md"
rc93=0; out93="$(chief_root "$root93" next --dry-run 2>&1)" || rc93=$?
check "93 a bare next refuses when a newer doc of another name exists (rc 1)" "$rc93" "1"
check "93 and never names the weeks-old doc as the predecessor" "$(printf '%s\n' "$out93" | grep -c '^would-doc:')" "0"
check "93 the refusal lists the newer candidate" "$(printf '%s\n' "$out93" | grep -c 'ACME-nextleg-2026-10-25FY-roadmap-chief.md')" "1"
check "93 the refusal says to pass --name or --doc" "$(printf '%s\n' "$out93" | grep -c 'pass --name or --doc')" "1"
rc93n=0; out93n="$(chief_root "$root93" next --name roadmap-chief --dry-run 2>&1)" || rc93n=$?
check "93 --name roadmap-chief still resolves the live doc (rc 0)" "$rc93n" "0"
check "93 --name names a roadmap-chief successor" "$(printf '%s\n' "$out93n" | grep -c '^would-doc: .*-nextleg-.*-roadmap-chief\.md$')" "1"
rc93d=0; chief_root "$root93" next --doc "$root93/tester/b93/ACME-nextleg-2026-10-01AG-chief.md" --dry-run >/dev/null 2>&1 || rc93d=$?
check "93 --doc keeps resolving exactly the doc it names (rc 0)" "$rc93d" "0"
root93p="$tmp/root93p"; mkdir -p "$root93p/tester/b93"
stub_doc pred > "$root93p/tester/b93/ACME-nextleg-${today}B-chief.md"
rc93p=0; out93p="$(chief_root "$root93p" next --dry-run 2>&1)" || rc93p=$?
check "93 positive control: a bare next over the default-named newest doc resolves (rc 0)" "$rc93p" "0"
check "93 and names the successor letter C" "$(printf '%s\n' "$out93p" | grep -c "^would-doc: .*-nextleg-${today}C-chief\.md$")" "1"
root93w="$tmp/root93w"; mkdir -p "$root93w/tester/b93"
stub_doc old > "$root93w/tester/b93/ACME-nextleg-${today}Z-chief.md"
stub_doc new > "$root93w/tester/b93/ACME-nextleg-${today}AA-chief.md"
rc93w=0; out93w="$(chief_root "$root93w" next --dry-run 2>&1)" || rc93w=$?
check "93 letter wrap: Z then AA resolves the AA doc, successor AB (rc 0)" "$rc93w:$(printf '%s\n' "$out93w" | grep -c "^would-doc: .*-nextleg-${today}AB-chief\.md$")" "0:1"
stub93="$tmp/stub93"; mkdir -p "$stub93"
printf '#!/usr/bin/env bash\necho x >> "%s/basename.calls"\nexec /usr/bin/basename "$@"\n' "$stub93" > "$stub93/basename"; chmod +x "$stub93/basename"
root93f2="$tmp/root93f2"; mkdir -p "$root93f2/tester/b93"
stub_doc pred > "$root93f2/tester/b93/ACME-nextleg-${today}B-chief.md"
root93f40="$tmp/root93f40"; mkdir -p "$root93f40/tester/b93"
stub_doc pred > "$root93f40/tester/b93/ACME-nextleg-${today}B-chief.md"
for _n in $(seq 10 49); do : > "$root93f40/tester/b93/ACME-nextleg-2026-09-${_n}A-other.md"; done
rc93fa=0; : > "$stub93/basename.calls"; PATH="$stub93:$PATH" chief_root "$root93f2" next --dry-run >/dev/null 2>&1 || rc93fa=$?; calls93a="$(wc -l < "$stub93/basename.calls")"
rc93fb=0; : > "$stub93/basename.calls"; PATH="$stub93:$PATH" chief_root "$root93f40" next --dry-run >/dev/null 2>&1 || rc93fb=$?; calls93b="$(wc -l < "$stub93/basename.calls")"
check "93 the bare-next discovery forks no basename per doc (2 docs vs 42 docs, both runs rc 0)" "$rc93fa:$rc93fb:$calls93a" "0:0:$calls93b"

out94="$(chief new --bucket trim94)"
token94="$(token_of "$out94")"
doc94A="$root/tester/trim94/DEMO-nextleg-${today}A-chief.md"
doc94B="$root/tester/trim94dst/DEMO-nextleg-${today}B-chief.md"
handoff94A="$root/tester/trim94/DEMO-nextleg-${today}A-chief-HANDOFF.md"
hist94="$root/tester/trim94dst/specs/history/chief-live-state-DEMO-nextleg-${today}A-chief.md"
# shellcheck disable=SC2016  # backtick worker spans are literal fixture text
legs94='workers: `N1:n-one:lock-one:11` `N2:n-two:lock-two:22`'
for i in $(seq 1 20); do legs94="$legs94 \`C$i:nonce-closed-$i:lock-closed-$i:$i\`"; done
legs94="$legs94 (KA 01:4x: SHIFT-NOTE-94 closed workers wrapped and pruned)"
# shellcheck disable=SC2016  # literal fixture text
go94='last GO: `94:aaaa1111` (ordinary), prior `93:bbbb2222` (PRIOR-GO-94) (prior `92:cccc3333` (older))'
awk -v workers="$legs94" -v go="$go94" '
    /^workers:/ { print workers; print "pool-disposition: DEMO-94 question POOL-LINE-94"; next }
    /^last GO:/ { print go; next }
    { print }' "$doc94A" > "$doc94A.new" && mv "$doc94A.new" "$doc94A"
printf '{"schema":1,"workers":[{"label":"N1","doc":"%s/x/N1.md"},{"label":"N2","doc":"%s/x/N2.md"}]}\n' "$root" "$root" > "${doc94A%.md}.fleet.json"
rc94=0
chief next --bucket trim94dst --doc "$doc94A" >/dev/null 2>&1 || rc94=$?
live94="$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f' "$doc94B" 2>/dev/null)"
check "94 next succeeds with 20 closed workers on the workers line" "$rc94" "0"
check "94 the successor Live state carries 0 closed workers" "$(printf '%s\n' "$live94" | grep -c 'C[0-9]*:nonce-closed')" "0"
check "94 the successor Live state keeps open worker N1" "$(printf '%s\n' "$live94" | grep -cF 'N1:n-one:lock-one:11')" "1"
check "94 the successor Live state keeps open worker N2" "$(printf '%s\n' "$live94" | grep -cF 'N2:n-two:lock-two:22')" "1"
check "94 the shift prose is not carried" "$(printf '%s\n' "$live94" | grep -c 'SHIFT-NOTE-94')" "0"
check "94 the pool-disposition: line is still carried" "$(printf '%s\n' "$live94" | grep -c '^pool-disposition: DEMO-94 question POOL-LINE-94$')" "1"
# shellcheck disable=SC2016  # literal fixture text
check "94 the successor keeps the last GO" "$(printf '%s\n' "$live94" | grep -c '^last GO: `94:aaaa1111` (ordinary)$')" "1"
check "94 the prior-GO chain is not carried" "$(printf '%s\n' "$live94" | grep -c 'PRIOR-GO-94')" "0"
check "94 the history file holds a closed span and the shift prose verbatim" "$(grep -F 'C20:nonce-closed-20:lock-closed-20:20' "$hist94" 2>/dev/null | grep -cF 'SHIFT-NOTE-94')" "1"
check "94 the history file holds the prior GOs verbatim" "$(grep -cF "$go94" "$hist94" 2>/dev/null)" "1"
check "94 the HANDOFF names the history file" "$(grep -cF "specs/history/chief-live-state-DEMO-nextleg-${today}A-chief.md" "$handoff94A" 2>/dev/null)" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc94A" "$token94" >/dev/null 2>&1

out94b="$(chief new --bucket trim94b)"
token94b="$(token_of "$out94b")"
doc94bA="$root/tester/trim94b/DEMO-nextleg-${today}A-chief.md"
doc94bB="$root/tester/trim94bdst/DEMO-nextleg-${today}B-chief.md"
awk -v workers="$legs94" '/^workers:/ { print workers; next } { print }' "$doc94bA" > "$doc94bA.new" && mv "$doc94bA.new" "$doc94bA"
rm -f "${doc94bA%.md}.fleet.json"
chief next --bucket trim94bdst --doc "$doc94bA" >/dev/null 2>&1
check "94b with no manifest every worker span is seeded" "$(grep -c 'C20:nonce-closed-20' "$doc94bB" 2>/dev/null)" "1"
check "94b with no manifest no history file is written" "$([ -e "$root/tester/trim94bdst/specs/history" ] && echo yes || echo no)" "no"
HANDOVER_DIR="$root" bash "$QL" release "$doc94bA" "$token94b" >/dev/null 2>&1

seed94() {
    local b="$1" workers="$2" man="$3" pre="${4:-}" out tok A h
    out="$(chief new --bucket "$b")"; tok="$(token_of "$out")"
    A="$root/tester/$b/DEMO-nextleg-${today}A-chief.md"
    h="$root/tester/${b}dst/specs/history/chief-live-state-DEMO-nextleg-${today}A-chief.md"
    awk -v workers="$workers" '/^workers:/ { print workers; next } { print }' "$A" > "$A.new" && mv "$A.new" "$A"
    if [ "$man" = - ]; then rm -f "${A%.md}.fleet.json"; else printf '%s\n' "$man" > "${A%.md}.fleet.json"; fi
    if [ -n "$pre" ]; then mkdir -p "${h%/*}"; printf '%s\n' "$pre" > "$h"; fi
    if ! chief next --bucket "${b}dst" --doc "$A" >/dev/null 2>&1; then echo "FAIL - seed94 $b: chief next failed"; fails=$((fails+1)); fi
    HANDOVER_DIR="$root" bash "$QL" release "$A" "$tok" >/dev/null 2>&1
}
man94="{\"schema\":1,\"workers\":[{\"label\":\"N1\",\"doc\":\"$root/x/N1.md\"},{\"label\":\"N2\",\"doc\":\"$root/x/N2.md\"}]}"

tok94c="$(token_of "$(chief new --bucket trim94c)")"
A94c="$root/tester/trim94c/DEMO-nextleg-${today}A-chief.md"
printf '%s\n' '{not json' > "${A94c%.md}.fleet.json"
rc94c=0
chief next --bucket trim94cdst --doc "$A94c" >/dev/null 2>&1 || rc94c=$?
HANDOVER_DIR="$root" bash "$QL" release "$A94c" "$tok94c" >/dev/null 2>&1
check "94c a malformed manifest refuses next with exit 10" "$rc94c" "10"
check "94c a malformed manifest writes no successor doc" "$([ -e "$root/tester/trim94cdst/DEMO-nextleg-${today}B-chief.md" ] && echo yes || echo no)" "no"
check "94c a malformed manifest writes no history file" "$([ -e "$root/tester/trim94cdst/specs/history" ] && echo yes || echo no)" "no"

seed94 trim94f "$legs94" "{\"schema\":1,\"workers\":[{\"doc\":\"$root/x/DEMO-1-N1-worker.md\"},{\"label\":\"N2\",\"doc\":\"$root/x/N2.md\"}]}"
doc94fB="$root/tester/trim94fdst/DEMO-nextleg-${today}B-chief.md"
check "94f a manifest row with no label seeds the complete workers block" "$(grep -Fxc "$legs94" "$doc94fB" 2>/dev/null)" "1"

# shellcheck disable=SC2016  # literal fixture text
seed94 trim94d 'workers: `N1:n-one:lock-one:11` `N2:n-two:lock-two` `C1:nonce-closed-1:lock-closed-1:1` (prose) `procs:2`' "$man94"
doc94dB="$root/tester/trim94ddst/DEMO-nextleg-${today}B-chief.md"
# shellcheck disable=SC2016  # literal fixture text
check "94d the malformed span of an open worker is kept" "$(grep -cF '`N2:n-two:lock-two`' "$doc94dB" 2>/dev/null)" "1"
check "94d the well-formed open span is kept" "$(grep -cF 'N1:n-one:lock-one:11' "$doc94dB" 2>/dev/null)" "1"
check "94d the closed worker's span is dropped" "$(grep -c 'C1:nonce-closed-1' "$doc94dB" 2>/dev/null)" "0"

seed94 trim94e "$legs94" "$man94" 'EARLIER-HISTORY-94'
hist94e="$root/tester/trim94edst/specs/history/chief-live-state-DEMO-nextleg-${today}A-chief.md"
check "94e the earlier history survives next" "$(grep -c '^EARLIER-HISTORY-94$' "$hist94e" 2>/dev/null)" "1"
check "94e next appends the trimmed Live state after it" "$(grep -cF 'C20:nonce-closed-20:lock-closed-20:20' "$hist94e" 2>/dev/null)" "1"

mk94g() {
    local b="$1" workers="$2" kind="$3" tok A w1 w2 t1="" t2="" rows
    tok="$(token_of "$(chief new --bucket "$b")")"
    A="$root/tester/$b/DEMO-nextleg-${today}A-chief.md"
    w1="$root/tester/$b/DEMO-g94-N1-worker.md"; w2="$root/tester/$b/DEMO-g94-N2-worker.md"
    printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' | tee "$w1" > "$w2"
    awk -v workers="$workers" '/^workers:/ { print workers; next } { print }' "$A" > "$A.new" && mv "$A.new" "$A"
    rows="{\"label\":\"N1\",\"doc\":\"$w1\"},{\"label\":\"N2\",\"doc\":\"$w2\"}"
    case "$kind" in
        none) rm -f "${A%.md}.fleet.json" ;;
        empty) printf '{"schema":1,"workers":[]}\n' > "${A%.md}.fleet.json" ;;
        lockless) printf '{"schema":1,"workers":[{"label":"N1","doc":"%s","lockless":true},{"label":"N2","doc":"%s","lockless":true}]}\n' "$w1" "$w2" > "${A%.md}.fleet.json" ;;
        *) printf '{"schema":1,"workers":[%s]}\n' "$rows" > "${A%.md}.fleet.json" ;;
    esac
    case "$kind" in locked|lockless)
        t1="$(token_of "$(HANDOVER_DIR="$root" bash "$QL" acquire "$w1" 2>/dev/null)")"
        t2="$(token_of "$(HANDOVER_DIR="$root" bash "$QL" acquire "$w2" 2>/dev/null)")" ;;
    esac
    sum94g="$(cksum < "$A")"
    rc94g=0
    err94g="$(chief next --bucket "${b}dst" --doc "$A" 2>&1 >/dev/null)" || rc94g=$?
    sumafter94g="$(cksum < "$A")"
    [ -z "$t1" ] || HANDOVER_DIR="$root" bash "$QL" release "$w1" "$t1" >/dev/null 2>&1
    [ -z "$t2" ] || HANDOVER_DIR="$root" bash "$QL" release "$w2" "$t2" >/dev/null 2>&1
    HANDOVER_DIR="$root" bash "$QL" release "$A" "$tok" >/dev/null 2>&1
}
# shellcheck disable=SC2016  # literal fixture text
mk94g refuse94g 'workers: none' locked
doc94gB="$root/tester/refuse94gdst/DEMO-nextleg-${today}B-chief.md"
check "94g next refuses (non-zero) a workers: none line over two open locked workers" "$([ "$rc94g" -ne 0 ] && echo refused || echo "rc=$rc94g")" "refused"
check "94g the refusal names worker N1 and its doc stem" "$(printf '%s\n' "$err94g" | grep -c 'N1.*DEMO-g94-N1-worker')" "1"
check "94g the refusal names worker N2 and its doc stem" "$(printf '%s\n' "$err94g" | grep -c 'N2.*DEMO-g94-N2-worker')" "1"
check "94g the refusal names the live-state.sh command with --nonce per worker" "$(printf '%s\n' "$err94g" | grep -cE 'live-state\.sh .*--nonce N1=<nonce> --nonce N2=<nonce>')" "1"
check "94g no successor doc is seeded" "$([ -e "$doc94gB" ] && echo yes || echo no)" "no"
check "94g no successor manifest is copied" "$([ -e "${doc94gB%.md}.fleet.json" ] && echo yes || echo no)" "no"
check "94g the predecessor doc is untouched" "$sumafter94g" "$sum94g"
check "94g no HANDOFF is written" "$([ -e "$root/tester/refuse94g/DEMO-nextleg-${today}A-chief-HANDOFF.md" ] && echo yes || echo no)" "no"

# shellcheck disable=SC2016  # literal fixture text
mk94g ctl94gnone 'workers: none' none
check "94g control: no manifest seeds as today" "$rc94g" "0"
# shellcheck disable=SC2016  # literal fixture text
mk94g ctl94gempty 'workers: none' empty
check "94g control: an empty manifest seeds as today" "$rc94g" "0"
# shellcheck disable=SC2016  # literal fixture text
mk94g ctl94gunl 'workers: none' unlocked
check "94g control: open rows holding no lock seed as today" "$rc94g" "0"
# shellcheck disable=SC2016  # literal fixture text
mk94g ctl94gll 'workers: none' lockless
check "94g control: lockless rows seed as today" "$rc94g" "0"
# shellcheck disable=SC2016  # literal fixture text
mk94g ctl94gph 'workers: <none yet — filled by live-state.sh>' locked
check "94g control: the <...> placeholder line seeds as today" "$rc94g" "0"
# shellcheck disable=SC2016  # literal fixture text
mk94g ctl94gpop 'workers: `N1:nonce-g1:lock-g1:11` `N2:nonce-g2:lock-g2:22`' locked
check "94g control: a line that already lists spans seeds as today" "$rc94g" "0"
# shellcheck disable=SC2016  # literal fixture text
mk94g refuse94gpart 'workers: `N1:`' locked
check "94g next refuses a line whose only entry is a partial span" "$([ "$rc94g" -ne 0 ] && echo refused || echo "rc=$rc94g")" "refused"
check "94g the partial-span refusal names worker N2" "$(printf '%s\n' "$err94g" | grep -c 'N2.*DEMO-g94-N2-worker')" "1"
[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
