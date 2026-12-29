#!/usr/bin/env bash
# evidence: the fleet runtime judges a live process, a reused pid and an exited pid from ps alone when /proc is unavailable, and never reads a failed lookup as an exited process; the wrap step's detached drain starts; close-sweep.sh still does not count a live pid gone when the lookup fails or signalling it is not permitted.
# verify: fix
# mutate: scripts/lib/fleet_runtime.py::return state[0], int(_ps(pid, 'ppid')), '_'.join(_ps(pid, 'lstart').split())
# not-shown: stock macOS itself (BSD ps, sysctl boot identity and bash 3.2 are not exercised by this Linux run), the session scans that still refuse to prove absence off-Linux because they would need another process's environment, and the sibling suites of this macOS port that stay for the next slice
set -o pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="${EVIDENCE_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}"
export PROC_QUERY_PORTABLE=1

sleep 30 & live=$!
trap 'kill "$live" 2>/dev/null' EXIT

python3 -I -B - "$root/scripts/lib/fleet_runtime.py" "$live" <<'PY' 2>/dev/null || fail "the runtime cannot judge a process without /proc"
import importlib.util
import sys

spec = importlib.util.spec_from_file_location("fleet_runtime", sys.argv[1])
lib = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lib)
pid = int(sys.argv[2])

try:
    has_boot = lib.subprocess.run(["sysctl", "-n", "kern.bootsessionuuid"], capture_output=True).returncode == 0
except OSError:
    has_boot = False
if not has_boot:
    lib.boot_id = lambda: "00000000-0000-4000-8000-000000000001"


def need(ok, why):
    if not ok:
        print(why)
        sys.exit(1)


need(lib.has_procfs() is False, "the forced portable path is not selected")
owner = lib.identity(pid)
need(owner["start"] and " " not in owner["start"], "a live pid has no one-word start")
need(lib.process_state(owner) == "live", "a live pid with its own start is not live")
need(lib.process_state(dict(owner, start="Thu_Jan_1_00:00:00_1970")) == "dead", "a reused pid is not dead")
need(lib.os.getppid() in lib.ancestors(), "the parent is not among the ancestors")


def broken(*args, **kwargs):
    raise OSError("no ps")


real = lib.subprocess.run
lib.subprocess.run = broken
need(lib.process_state(owner) == "unknown", "a failed lookup is not unknown")
lib.subprocess.run = real
PY

kill "$live"; wait "$live" 2>/dev/null
python3 -I -B - "$root/scripts/lib/fleet_runtime.py" "$live" <<'PY' 2>/dev/null || fail "an exited pid is not dead without /proc"
import importlib.util
import sys

spec = importlib.util.spec_from_file_location("fleet_runtime", sys.argv[1])
lib = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lib)
try:
    has_boot = lib.subprocess.run(["sysctl", "-n", "kern.bootsessionuuid"], capture_output=True).returncode == 0
except OSError:
    has_boot = False
if not has_boot:
    lib.boot_id = lambda: "00000000-0000-4000-8000-000000000001"
owner = {"host": lib.socket.gethostname(), "boot": lib.boot_id(), "pid": int(sys.argv[2]), "start": "Thu_Jan_1_00:00:00_1970"}
sys.exit(0 if lib.process_state(owner) == "dead" else 1)
PY

w="$(mktemp -d "${TMPDIR:?}/ev-12632.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
printf '#!/usr/bin/env bash\necho "drained $*" >> "%s/drain.out"\n' "$w" > "$w/drain.sh"
# shellcheck source=scripts/lib/detach-drain.sh
. "$root/scripts/lib/detach-drain.sh" || fail "cannot load detach-drain.sh"
detach_drain "$w/drain.sh" "$w/sweep.log" || fail "the drain does not start"
for _ in $(seq 1 50); do [ -s "$w/drain.out" ] && break; sleep 0.1; done
grep -qx 'drained --drain' "$w/drain.out" 2>/dev/null || fail "the detached drain never ran"

printf 'package NoFork; BEGIN { *CORE::GLOBAL::fork = sub { return undef }; } 1;\n' > "$w/NoFork.pm"
printf '#!/usr/bin/env bash\necho ran >> "%s/nofork.out"\n' "$w" > "$w/nofork.sh"
mkdir "$w/nosetsid" || fail "no directory for a PATH without setsid"
ln -s "$(command -v bash)" "$(command -v perl)" "$w/nosetsid/" || fail "cannot link bash and perl"
PATH="$w/nosetsid" PERL5LIB="$w" PERL5OPT=-MNoFork detach_drain "$w/nofork.sh" "$w/nofork.log" &&
    fail "a refused fork reads as a started drain"
[ ! -e "$w/nofork.out" ] || fail "a refused fork runs the drain in the caller"

(
    sweep="$root/scripts/handover/chief-kit/close-sweep.sh"
    unset CLAUDE_SESSIONS_PROC
    export PROC_ROOT=/proc
    # shellcheck source=scripts/lib/proc-query.sh
    . "$root/scripts/lib/proc-query.sh" || fail "cannot load proc-query.sh"
    proc_has_procfs() { return 1; }
    ! proc_has_procfs || fail "the portable path is not forced"
    eval "$(sed -n -e '/^proc_start_time() /p' -e '/^pid_gone() {/,/^}/p' "$sweep")"
    [ "$(type -t pid_gone)" = function ] || fail "cannot read pid_gone from close-sweep.sh"

    sleep 30 & live=$!
    trap 'kill "$live" 2>/dev/null' EXIT
    want="$(proc_start "$live")" || fail "the helper cannot read a live pid"

    ! pid_gone "$live" "$want" || fail "a live pid with its own start time is counted gone"
    pid_gone "$live" "not-its-start" || fail "a reused pid is not counted gone"
    ps() { return 1; }
    ! ps || fail "the failing ps is not in place"
    ! pid_gone "$live" "$want" || fail "a live pid is counted gone when the lookup fails"
    sleep 0 & dead=$!; wait "$dead"
    pid_gone "$dead" "$want" || fail "an absent pid is not counted gone when the lookup fails"
    kill() { [ "$1" = -0 ] && [ "$2" = "$live" ] && { echo "kill: ($2) - $says" >&2; return "$rc"; }; command kill "$@"; }
    says="Operation not permitted" rc=1
    ! kill -0 "$live" 2>/dev/null || fail "the refusing kill is not in place"
    ! pid_gone "$live" "$want" || fail "a live pid this user may not signal is counted gone"
    says="No such process" rc=0
    ! pid_gone "$live" "$want" || fail "a live pid is counted gone though signalling it succeeded"
) || exit 1
echo "EVIDENCE-CLAIM holds"
