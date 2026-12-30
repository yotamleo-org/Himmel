#!/usr/bin/env bash
# selector: tree-scan
# PLATFORM GUARD: The chief kit is Linux-only.
# shellcheck disable=SC2154  # fails, W, SUT, HERE come from the sourced tick-test-fixture.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
if ! { [ -r "$HERE/tick-test-fixture.sh" ] && . "$HERE/tick-test-fixture.sh"; } 2>/dev/null; then
    printf 'FAIL - %s (tick-test-fixture.sh missing, unreadable or failing to load)\n' "$(basename "$0")"
    exit 1
fi
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$W"' EXIT

check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}
field() {
    printf '%s\n' "$2" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -n 1
}

ROOT="$HERE/../../.."
mkdir -p "$W/repo/scripts/vm" "$W/repo/scripts/lib/flock-fallback" "$W/vbin" "$W/vst/vb" "$W/vmlock"
for f in scripts/vm/vm-lease.sh scripts/vm/vm-lock.sh scripts/lib/prim.sh scripts/lib/proc-tree.sh scripts/lib/session-name.sh scripts/lib/vm-mode.sh scripts/lib/vm-ssh-opts.sh scripts/lib/vms.json scripts/lib/flock.sh scripts/lib/flock-fallback/flock; do
    [ -f "$ROOT/$f" ] && cp "$ROOT/$f" "$W/repo/$f"
done
VST="$W/vst"
export HIMMEL_VM_LOCK_DIR="$W/vmlock"

cat >"$W/vbin/VBoxManage" <<EOF
#!/usr/bin/env bash
case "\$1" in
    list) [ "\$2" = runningvms ] || exit 1; cat "$VST/running" | while IFS= read -r vm; do printf '"%s" {00000000-0000-0000-0000-000000000000}\n' "\$vm"; done; exit 0 ;;
    showvminfo) printf 'name="%s"\nVMState="running"\nLogFldr="%s"\n' "\$2" "$VST/vb/\$2/Logs"; exit 0 ;;
esac
exit 1
EOF
printf '#!/usr/bin/env bash\necho inactive\n' >"$W/vbin/systemctl"
printf '#!/usr/bin/env bash\nexit 0\n' >"$W/vbin/ss"
cat >"$W/vbin/ps" <<EOF
#!/usr/bin/env bash
if [ "\$*" = "-eo pid=,ppid=,etime=,args=" ] || [ "\$*" = "-ww -eo pid=,ppid=,etime=,args=" ]; then cat "\$PS_FIXTURE"; exit 0; fi
pid="" prev="" lst=0
for a in "\$@"; do [ "\$prev" = -p ] && pid="\$a"; case "\$a" in lstart=) lst=1 ;; esac; prev="\$a"; done
if [ "\$lst" = 1 ] && [ -n "\$pid" ] && [ -f "$VST/lstart.\$pid" ]; then
    cmd=\$(/bin/ps -ww -p "\$pid" -o command=) || exit 1
    printf '%s %s\n' "\$(cat "$VST/lstart.\$pid")" "\$cmd"
    exit 0
fi
exec /bin/ps "\$@"
EOF
chmod +x "$W/vbin/"*
export PATH="$W/vbin:$PATH"

vm_lstart_fmt() { date -u -d "@$1" '+%a %b %e %H:%M:%S %Y' 2>/dev/null || date -u -r "$1" '+%a %b %e %H:%M:%S %Y'; }
vm_up() {
    sleep 3000 >/dev/null 2>&1 &
    VM_PID=$!
    LC_ALL=C TZ=UTC vm_lstart_fmt "$(($(date +%s) - $2 * 60))" >"$VST/lstart.$VM_PID"
    mkdir -p "$VST/vb/$1/Logs"
    printf '00:00:00.000100 Log opened\n00:00:00.016987 Process ID: %s\n' "$VM_PID" >"$VST/vb/$1/Logs/VBox.log"
    printf '%s\n' "$1" >>"$VST/running"
}

LD="$HOME/.himmel/vm/leases"
fresh() { rm -f "$TICK_STATE_DIR/tick-vmlease-refresh.tried" "$LD/.tick.last" "$W/vmlease-probe.log"; }
stub() {
    local f="$1"; shift
    { printf '#!/bin/sh\necho "$*" >> "%s/vmlease-probe.log"\nmkdir -p "%s"\n{ date +%%s' "$W" "$LD"; printf "; echo '%s'" "$@"; printf '; } > "%s/.tick.last"\n' "$LD"; } >"$f"
}
cache() { mkdir -p "$LD"; printf '%s\n' "$@" >"$LD/.tick.last"; }

check 'F0 the fixture vm-lease.sh finds every file it sources' '' \
    "$(bash "$W/repo/scripts/vm/vm-lease.sh" scope himmel-gui-1 2>&1 >/dev/null)"

: >"$VST/running"
vm_up himmel-gui-1 90
fresh
HIMMEL_VMLEASE_PROBE="$W/repo/scripts/vm/vm-lease.sh" bash "$SUT" >/dev/null 2>&1
out=$(HIMMEL_VMLEASE_PROBE="$W/repo/scripts/vm/vm-lease.sh" bash "$SUT" 2>/dev/null)
check 'R0 the second tick names the orphan in vmorphan=' 'himmel-gui-1:nolease:90m' "$(field vmorphan "$out")"
mv "$W/repo/scripts/vm/vm-lease.sh" "$W/vm-lease.moved"
fresh
env -u HIMMEL_VMLEASE_PROBE bash "$SUT" >/dev/null 2>&1
out=$(env -u HIMMEL_VMLEASE_PROBE bash "$SUT" 2>/dev/null)
check 'R1 a --repo with no vm-lease.sh still runs the kit'"'"'s own probe' 'himmel-gui-1:nolease:90m' "$(field vmorphan "$out")"
mv "$W/vm-lease.moved" "$W/repo/scripts/vm/vm-lease.sh"
kill "$VM_PID" 2>/dev/null

fresh; stub "$W/p1.sh" 'vms=ubuntu_new:N51500:12m' 'vmorphan=himmel-gui-1:nolease:90m'
out=$(HIMMEL_VMLEASE_PROBE="$W/p1.sh" bash "$SUT" 2>/dev/null)
check 'C1 a cache with an owned VM shows vms=' 'ubuntu_new:N51500:12m' "$(field vms "$out")"
check 'C1 a cache with an orphan shows vmorphan=' 'himmel-gui-1:nolease:90m' "$(field vmorphan "$out")"
check 'C1 the probe ran once, as tick' 'tick' "$(cat "$W/vmlease-probe.log" 2>/dev/null)"
out=$(HIMMEL_VMLEASE_PROBE="$W/p1.sh" bash "$SUT" --verbose 2>/dev/null)
check 'C2 the long form names the test VMs' 'test VMs: ubuntu_new:N51500:12m' "$(printf '%s\n' "$out" | grep '^test VMs: ')"
check 'C2 the long form names the orphans' 'VM orphans: himmel-gui-1:nolease:90m' "$(printf '%s\n' "$out" | grep '^VM orphans: ')"

fresh
out=$(bash "$SUT" 2>/dev/null)
check 'C3 an empty cache (the fixture stub) drops vms=' '' "$(printf '%s\n' "$out" | tr ' ' '\n' | grep '^vms=')"
check 'C3 an empty cache drops vmorphan=' '' "$(printf '%s\n' "$out" | tr ' ' '\n' | grep '^vmorphan=')"

fresh; stub "$W/p3.sh" 'skipped'
out=$(HIMMEL_VMLEASE_PROBE="$W/p3.sh" bash "$SUT" 2>/dev/null)
check 'C4 a skipped cache drops vmorphan=skip' '' "$(printf '%s\n' "$out" | tr ' ' '\n' | grep '^vmorphan=')"

fresh; cache "$(($(date +%s) - 601))" 'vms=' 'vmorphan=himmel-gui-1:nolease:90m'
out=$(HIMMEL_VMLEASE_PROBE="$W/no-probe" bash "$SUT" 2>/dev/null)
check 'C5 a cache over 10 minutes old reads vmorphan=?' '?' "$(field vmorphan "$out")"
fresh; cache "$(date +%s)" 'unreadable'
out=$(HIMMEL_VMLEASE_PROBE="$W/no-probe" bash "$SUT" 2>/dev/null)
check 'C6 an unreadable cache reads vmorphan=?' '?' "$(field vmorphan "$out")"
fresh
out=$(HIMMEL_VMLEASE_PROBE="$W/no-probe" bash "$SUT" 2>/dev/null)
check 'C7 no cache reads vmorphan=?' '?' "$(field vmorphan "$out")"

fresh; stub "$W/p8.sh" 'vms=' 'vmorphan=himmel-gui-1:dead:40m'
printf '#!/bin/sh\nsleep 4\nexec sh "%s" "$@"\n' "$W/p8.sh" >"$W/p8-slow.sh"
out=$(TICK_SECTION_WAIT=1 HIMMEL_VMLEASE_PROBE="$W/p8-slow.sh" bash "$SUT" 2>/dev/null)
check 'C8 a slow probe: the tick still prints its line, with vmorphan=?' 'TICK ?' "$(printf '%s\n' "$out" | grep -m1 '^TICK ' | cut -c1-4) $(field vmorphan "$out")"
i=0; while [ ! -s "$LD/.tick.last" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
out=$(TICK_SECTION_WAIT=1 HIMMEL_VMLEASE_PROBE="$W/p8-slow.sh" bash "$SUT" 2>/dev/null)
check 'C8 the next tick shows the slow probe result' 'himmel-gui-1:dead:40m' "$(field vmorphan "$out")"

fresh
TICK_FAST=1 bash "$SUT" >/dev/null 2>&1
sleep 1
check 'C9 under TICK_FAST=1 the probe is never started' 'none' "$([ -s "$W/vmlease-probe.log" ] && cat "$W/vmlease-probe.log" || echo none)"

check 'C10 the refresh lock and marker live in TICK_STATE_DIR, never the lease dir' 'none' \
    "$(compgen -G "$LD/.tick.refresh*" >/dev/null && echo some || echo none)"

flagged=""
while IFS= read -r f; do
    [ "${f##*/}" = test-tick-vmorphan.sh ] && continue
    grep -qE 'tick-test-fixture\.sh|HIMMEL_VMLEASE_PROBE|TICK_FAST=1' "$ROOT/$f" && continue
    if grep -E '(bash|exec|SUT=|TICK=|_TICK=)[^#]*\$\{?(HERE|CK)\}?/tick\.sh' "$ROOT/$f" | awk '{
        n = 0; pool = 0
        for (i = 1; i <= NF; i++) if ($i ~ /^"?--[a-z]/) { n++; if ($i ~ /^"?--pool-/) pool++ }
        if (!(n > 0 && n == pool)) hit = 1
    } END { exit !hit }'; then flagged="$flagged $f"; fi
done < <(git -C "$ROOT" ls-files '*test-*.sh')
check 'G1 every suite that runs the real tick.sh sets HIMMEL_VMLEASE_PROBE' '' "$flagged"
for f in test-live-state.sh test-chief-kit-e2e.sh; do
    # shellcheck disable=SC2016  # the pattern matches a literal $W or $tmp in the suite's text
    check "G2 $f (its tick runs under the real HOME) sets the probe to a stub" 'yes' \
        "$(grep -qE '^export HIMMEL_VMLEASE_PROBE="\$(W|tmp)/no-vmlease-probe"$' "$HERE/$f" && echo yes || echo no)"
done

if [ "$fails" -ne 0 ]; then printf '%s FAILED\n' "$fails"; exit 1; fi
printf 'ALL PASS\n'
