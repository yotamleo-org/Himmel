#!/usr/bin/env bash
# test-harness-run.sh — harness-run.py must leave NO descendant
# alive: not the direct child, not a grandchild in the child's process group,
# and not a grandchild that escaped into its own session (setsid /
# Popen(start_new_session=True) — the shape that left eight hook copies
# spinning for hours). Every process here is started by this suite and lives
# under its own temp dir; nothing else is read or signalled.
#
# PLATFORM GUARD: the runner is Linux-only
# (PR_SET_CHILD_SUBREAPER, /proc), like the judge harnesses it wraps.
set -uo pipefail

if [ "$(uname -s)" = Darwin ]; then
    echo "SKIP - harness-run.py is Linux-only by design (prctl PR_SET_CHILD_SUBREAPER, /proc); HIMMEL-7101"
    exit 0
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${HARNESS_RUN_SUT:-$HERE/harness-run.py}"
W="$(mktemp -d "${TMPDIR:-/tmp}/harness-run-test.XXXXXX")" || exit 1
fails=0

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi; }

alive() {
    local st
    st=$(sed -n 's/^[0-9]* (.*) \([A-Z]\) .*/\1/p' "/proc/$1/stat" 2>/dev/null) || return 1
    [ -n "$st" ] && [ "$st" != "Z" ]
}

# shellcheck disable=SC2317,SC2329  # invoked by the EXIT trap
cleanup() {
    local f p
    for f in "$W"/*.pid; do
        [ -f "$f" ] || continue
        read -r p < "$f" && kill -KILL "$p" 2>/dev/null
    done
    rm -rf "$W"
}
trap cleanup EXIT

cat > "$W/child.sh" <<'CHILD'
#!/usr/bin/env bash
d=$1 mode=$2
sleep 301 & echo $! > "$d/$3-group.pid"
setsid sleep 302 & echo $! > "$d/$3-session.pid"
echo $$ > "$d/$3-child.pid"
case "$mode" in
    hang) while :; do :; done ;;
    trap) trap 'echo term > "$d/$3-term"; exit 0' TERM
          echo ready > "$d/$3-ready"
          while :; do sleep 0.1; done ;;
    *) exit "$mode" ;;
esac
CHILD

check_gone() {
    local kind p
    for kind in child group session; do
        if [ ! -s "$W/$1-$kind.pid" ]; then fail "$2: $kind pid recorded"; continue; fi
        read -r p < "$W/$1-$kind.pid"
        if alive "$p"; then fail "$2: $kind ($p) still alive"; else pass "$2: $kind gone"; fi
    done
}

sleep 300 & bystander=$!
echo "$bystander" > "$W/bystander.pid"

python3 "$SUT" --deadline 1 --kill-after 1 -- bash "$W/child.sh" "$W" hang t1 >/dev/null 2>&1
eq "deadline: rc 124" 124 "$?"
check_gone t1 "deadline"

python3 "$SUT" --deadline 30 -- bash "$W/child.sh" "$W" 0 t2 >/dev/null 2>&1
eq "clean exit: rc 0" 0 "$?"
check_gone t2 "clean exit"

python3 "$SUT" --deadline 30 -- bash "$W/child.sh" "$W" 3 t3 >/dev/null 2>&1
eq "exit code passes through" 3 "$?"
check_gone t3 "exit 3"

python3 "$SUT" --deadline 60 -- bash "$W/child.sh" "$W" hang t4 >/dev/null 2>&1 &
runner=$!
for _ in $(seq 1 50); do [ -s "$W/t4-session.pid" ] && break; sleep 0.1; done
kill -TERM "$runner"
wait "$runner"
eq "SIGTERM to runner: rc 143" 143 "$?"
check_gone t4 "runner SIGTERM"

python3 "$SUT" --deadline 60 --kill-after 5 -- bash "$W/child.sh" "$W" trap t4b >/dev/null 2>&1 &
runner=$!
for _ in $(seq 1 50); do [ -s "$W/t4b-ready" ] && break; sleep 0.1; done
kill -TERM "$runner"
wait "$runner"
eq "SIGTERM to runner (trap child): rc 143" 143 "$?"
if [ -s "$W/t4b-term" ]; then pass "runner SIGTERM: child got SIGTERM first"; else fail "runner SIGTERM: child never got SIGTERM"; fi
check_gone t4b "runner SIGTERM (trap child)"

cat > "$W/inproc.py" <<'INPROC'
import importlib.util, os, signal, subprocess, sys, time
spec = importlib.util.spec_from_file_location("hr", sys.argv[1])
hr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hr)
mode, w, child = sys.argv[2], sys.argv[3], sys.argv[4]
if mode == "popen-signal":
    # A signal lands after the child exists but before Popen returns.
    real = subprocess.Popen
    def popen(*a, **k):
        real(*a, **k)
        for _ in range(50):
            if os.path.exists(os.path.join(w, "t7-session.pid")):
                break
            time.sleep(0.1)
        raise hr.Stop(signal.SIGTERM)
    hr.subprocess.Popen = popen
    sys.exit(hr.main(["--deadline", "60", "--", "bash", child, w, "hang", "t7"]))
if mode == "survivor":
    # A descendant SIGKILL cannot remove: the sweep must not report success.
    hr.SWEEP_SECS = 0.3
    hr.descendants = lambda root: [4194305]
    sys.exit(hr.main(["--deadline", "5", "--", "true"]))
if mode == "orphan-stream":
    # An orphan reaped on every poll must not starve the deadline check.
    real_wait, real_stop, t0, hit = os.waitpid, hr.stop_group, time.monotonic(), []
    def waitpid(pid, opts):
        if not hit and time.monotonic() - t0 < 4:
            return 1, 0
        return real_wait(pid, opts)
    def stop_group(*a):
        hit.append(time.monotonic() - t0)
        return real_stop(*a)
    hr.os.waitpid, hr.stop_group = waitpid, stop_group
    hr.main(["--deadline", "1", "--kill-after", "0", "--", "sleep", "30"])
    print("%.1f" % hit[0])
if mode == "exit-latency":
    # A child that exits at once must be reaped without a poll-interval wait.
    # Without pidfd_open the runner falls back to the 50 ms poll by design.
    try:
        os.close(os.pidfd_open(os.getpid()))
    except (AttributeError, OSError):
        print("nopidfd")
        sys.exit(0)
    lat = []
    for _ in range(9):
        t0 = time.monotonic()
        c = subprocess.Popen(["true"])
        hr.wait_child(c, 30)
        lat.append((time.monotonic() - t0) * 1000)
    lat.sort()
    print("%d" % lat[len(lat) // 2])
INPROC

python3 "$W/inproc.py" "$SUT" popen-signal "$W" "$W/child.sh" >/dev/null 2>&1
eq "signal during Popen: rc 143" 143 "$?"
check_gone t7 "signal during Popen"

err=$(python3 "$W/inproc.py" "$SUT" survivor "$W" "$W/child.sh" 2>&1 >/dev/null); rc=$?
eq "sweep survivor: rc 125" 125 "$rc"
case "$err" in *4194305*) pass "sweep survivor: pid named" ;; *) fail "sweep survivor: pid not named ($err)" ;; esac

# shellcheck disable=SC2016  # $1 and $(seq) expand in the child shell
python3 "$SUT" --deadline 30 -- bash -c \
    'for i in $(seq 200); do ( true & ); done; echo ready > "$1/t9-ready"; sleep 3' _ "$W" >/dev/null 2>&1 &
runner=$!
for _ in $(seq 1 50); do [ -s "$W/t9-ready" ] && break; sleep 0.1; done
sleep 0.5
if [ -s "$W/t9-ready" ] && kill -0 "$runner" 2>/dev/null; then pass "orphans reaped mid-run: sampled while running"; else fail "orphans reaped mid-run: not sampled mid-run"; fi
zombies=$(python3 - "$runner" <<'ZOMB'
import os, sys
n = 0
for d in os.listdir("/proc"):
    try:
        s = open("/proc/%s/stat" % d).read() if d.isdigit() else ""
    except OSError:
        continue
    f = s[s.rfind(")") + 2:].split()
    n += bool(f) and f[0] == "Z" and f[1] == sys.argv[1]
print(n)
ZOMB
)
wait "$runner"
eq "orphans reaped mid-run: rc 0" 0 "$?"
if [ "$zombies" -lt 5 ]; then pass "orphans reaped mid-run ($zombies zombies)"; else fail "orphans reaped mid-run: $zombies zombies under the runner"; fi

python3 "$SUT" --deadline 30 -- bash -c 'kill -KILL $$' >/dev/null 2>&1
eq "child killed by SIGKILL: rc 137" 137 "$?"

hit=$(python3 "$W/inproc.py" "$SUT" orphan-stream "$W" "$W/child.sh" 2>/dev/null)
case "$hit" in 1.*|2.*) pass "orphan stream: deadline hit at ${hit}s" ;; *) fail "orphan stream: deadline hit at '${hit}s' (want under 3s)" ;; esac

ms=$(python3 "$W/inproc.py" "$SUT" exit-latency "$W" "$W/child.sh" 2>/dev/null)
case "$ms" in
    nopidfd) pass "exit latency: skipped, no pidfd_open on this host (poll fallback)" ;;
    ''|*[!0-9]*) fail "exit latency: no measurement ('$ms')" ;;
    *) if [ "$ms" -lt 30 ]; then pass "exit latency: median ${ms}ms"; else fail "exit latency: median ${ms}ms (want under 30)"; fi ;;
esac

t0=$(date +%s.%N)
python3 "$SUT" --deadline 1 --kill-after 1 -- bash -c 'while :; do ( true & ); done' >/dev/null 2>&1
rc=$?
took=$(awk -v a="$t0" -v b="$(date +%s.%N)" 'BEGIN { printf "%.1f", b - a }')
eq "real orphan stream: rc 124" 124 "$rc"
if awk -v t="$took" 'BEGIN { exit !(t < 5) }'; then pass "real orphan stream: deadline hit in ${took}s"; else fail "real orphan stream: took ${took}s (want under 5)"; fi

if alive "$bystander"; then pass "bystander untouched"; else fail "bystander was killed"; fi

python3 "$SUT" -- true >/dev/null 2>&1
eq "missing --deadline: rc 2" 2 "$?"
python3 "$SUT" --deadline 5 >/dev/null 2>&1
eq "missing command: rc 2" 2 "$?"
for bad in nan inf -inf; do
    python3 "$SUT" --deadline "$bad" -- true >/dev/null 2>&1
    eq "--deadline $bad: rc 2" 2 "$?"
    python3 "$SUT" --deadline 5 --kill-after "$bad" -- true >/dev/null 2>&1
    eq "--kill-after $bad: rc 2" 2 "$?"
done

kill "$bystander" 2>/dev/null
if [ "$fails" -eq 0 ]; then echo "PASS: harness-run"; exit 0; fi
echo "FAIL: harness-run ($fails)"; exit 1
