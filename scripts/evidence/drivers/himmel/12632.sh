#!/usr/bin/env bash
# evidence: the fleet runtime judges a live process, a reused pid and an exited pid from ps alone when /proc is unavailable, and never reads a failed lookup as an exited process; the wrap step's detached drain starts.
# verify: fix
# mutate: scripts/lib/fleet_runtime.py:112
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
    has_boot = lib.subprocess.run(["sysctl", "-n", "kern.boottime"], capture_output=True).returncode == 0
except OSError:
    has_boot = False
if not has_boot:
    lib.boot_time = lambda: 1700000000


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
    has_boot = lib.subprocess.run(["sysctl", "-n", "kern.boottime"], capture_output=True).returncode == 0
except OSError:
    has_boot = False
if not has_boot:
    lib.boot_time = lambda: 1700000000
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
echo "EVIDENCE-CLAIM holds"
