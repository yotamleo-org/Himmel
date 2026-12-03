#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check()/contains()
# scripts/handover/test-headed-arm-tabs.sh - suite for headed-arm.sh's tab mode
# (HIMMEL_WORKER_SESSION_TABS=1): worker launches under one chief land as tabs in one
# konsole window instead of one --separate window each.
#
# The stubs model the real konsole closely enough for the lifecycle to be real:
#   konsole  records its argv, saves its own env (a tab's shell inherits the
#            WINDOW's env, never the launcher's), runs the -e command as a real
#            child process (the window's first tab) and stays alive.
#   qdbus    newSession hands out session numbers on org.kde.konsole-<pid> only
#            while <pid> is alive; runCommand runs the typed line in a fresh
#            shell built from the window's saved env, like the tab's zsh would.
#   claude   (HEADED_ARM_LAUNCHER) writes a /proc fixture for its own real pid,
#            saves its env, then waits; TERM exits it 0, as claude does.
#   pgrep    matches the -f pattern against the live fixture pids.
#
# Platform guard: POSIX bash 3.2+, same as headed-arm.sh.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"; SCRIPT="$HERE/headed-arm.sh"
unset HEADED_ARM_LAUNCHER HEADED_ARM_LAUNCHER_ENV HEADED_ARM_LAUNCHER_ENV_LINES HEADED_ARM_RECORDER HIMMEL_WORKER_SESSION_TABS HIMMEL_CONSOLE_NAME 2>/dev/null || true
export HEADED_ARM_UNAME=Linux
export UNGUARDED_LAUNCH_OK=1  # scratch fixtures are not a guarded folder
tmp="$(mktemp -d "${TMPDIR:-/tmp}/headed-arm-tabs-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
export HIMMELCTL_CACHE_DIR="$tmp/pinned-himmelctl-cache"
export HIMMEL_CONFIG_DIR="$tmp/no-station-conf"
REAL_HOME="$HOME"
HOLDS_FAKE="$tmp/holds-home"
# shellcheck source=../lib/host-caps.sh
. "$HERE/../lib/host-caps.sh"
if ! host_modes_stick; then
  rm -rf "$tmp"
  host_skip "headed-arm.sh's claim-lock root needs a chmod/mkdir -m 0700 that sticks; this host's modes do not"
  exit 0
fi

cleanup() {
  local f p
  for f in "$tmp"/*/pids; do
    [ -f "$f" ] || continue
    while read -r p; do signal KILL "$p"; done < "$f"
  done
  rm -rf "$tmp"
}
trap cleanup EXIT

# headed-arm.sh seeds a worker launch's Writes rows through $HEADED_ARM_HOLDS_PY (HIMMEL_HOLD_KEY/_DOC set, which a suite run by a
# worker inherits). That seam runs the real holds.py under a dedicated HOME, so no arm below writes the real register; the launch's
# own HOME is not touched and no env is copied.
mkdir -p "$HOLDS_FAKE"
cat > "$tmp/holds-wrap.py" <<PY
import os, runpy, sys
os.environ['HOME'] = '$HOLDS_FAKE'
sys.argv[0] = '$HERE/chief-kit/holds.py'
runpy.run_path(sys.argv[0], run_name='__main__')
PY
export HEADED_ARM_HOLDS_PY="$tmp/holds-wrap.py"

fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { grep -qF -e "$3" <<< "$2" && echo "ok - $1" || { echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); }; }
lacks() {
  local rc=0
  grep -qF -e "$3" <<< "$2" || rc=$?
  case "$rc" in
    1) echo "ok - $1" ;;
    0) echo "FAIL - $1: output must NOT contain [$3]"; fails=$((fails+1)) ;;
    *) echo "FAIL - $1: grep failed (rc $rc)"; fails=$((fails+1)) ;;
  esac
}
# A pid is only ever signalled when it is a number above 1: kill 0 or an
# empty pid would hit the whole process group, this runner included.
pid_ok() { case "$1" in ''|*[!0-9]*|0|1) return 1 ;; esac; }
signal() { local s="$1" p; shift; for p; do pid_ok "$p" && kill "-$s" "$p" 2>/dev/null; done; return 0; }
alive() { pid_ok "$1" && kill -0 "$1" 2>/dev/null && echo yes || echo no; }

# mk_env <dir> - write the four stubs into <dir>.
mk_env() {
  local d="$1"
  mkdir -p "$d/proc"
  : > "$d/pids"
  cat > "$d/konsole" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "$0")"
printf '%s\n' "$*" >> "$d/konsole-record"
echo "$$" >> "$d/pids"
ls "$d"/locks/*/tab.sh >> "$d/tabsh-at-konsole" 2>/dev/null
export -p > "$d/window-env.$$"
while [ "$#" -gt 0 ] && [ "$1" != "-e" ]; do shift; done
shift
"$@" < /dev/null > /dev/null 2>&1 &
echo "$!" >> "$d/pids"
trap 'exit 0' TERM
sleep 30 & wait
EOF
  cat > "$d/qdbus" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "$0")"
printf '%s\n' "$*" >> "$d/qdbus-record"
[ -e "$d/qdbus-fail" ] && { echo "Error: org.freedesktop.DBus.Error.ServiceUnknown" ; exit 2; }
if [ "$#" -eq 1 ]; then
  hp="${1#org.kde.konsole-}"
  [ -x "$d/host-poll-hook" ] && "$d/host-poll-hook"
  [ ! -e "$d/qdbus-host-fail" ] && kill -0 "$hp" 2>/dev/null && [ -e "$d/window-env.$hp" ] && exit 0
  echo "Error: org.freedesktop.DBus.Error.ServiceUnknown"; exit 2
fi
svc="$1"; obj="$2"; method="$3"; shift 3
[ -e "$d/runcommand-fail" ] && [ "$method" = runCommand ] && { echo "Error: org.freedesktop.DBus.Error.NoReply"; exit 2; }
if [ -e "$d/runcommand-late" ] && [ "$method" = runCommand ]; then
  lpid="${svc#org.kde.konsole-}"
  ( sleep 0.6; env -i bash -c '. "$1"; eval "$2"' tabshell "$d/window-env.$lpid" "$1" < /dev/null > /dev/null 2>&1 ) &
  echo "$!" >> "$d/pids"
  echo "Error: org.freedesktop.DBus.Error.NoReply"; exit 2
fi
kpid="${svc#org.kde.konsole-}"
kill -0 "$kpid" 2>/dev/null || { echo "Error: org.freedesktop.DBus.Error.ServiceUnknown"; exit 2; }
case "$obj $method" in
  "/Windows/1 newSession")
    n="$(cat "$d/sessions.$kpid" 2>/dev/null || echo 1)"; n=$((n + 1))
    echo "$n" > "$d/sessions.$kpid"; echo "$n" ;;
  "/Sessions/"*" runCommand")
    env -i bash -c '. "$1"; eval "$2"' tabshell "$d/window-env.$kpid" "$1" < /dev/null > /dev/null 2>&1 &
    echo "$!" >> "$d/pids" ;;
  "/Sessions/"*" setTabTitleFormat"|"/Sessions/"*" setTitle") : ;;
  *) echo "Error: no such method $obj $method"; exit 2 ;;
esac
EOF
  cat > "$d/claude" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "$0")"
name=""; prev=""
for a in "$@"; do [ "$prev" = "-n" ] && name="$a"; prev="$a"; done
mkdir -p "$d/proc/$$"
echo claude > "$d/proc/$$/comm"
{ printf 'claude\0'; printf '%s\0' "$@"; } > "$d/proc/$$/cmdline"
env > "$d/env.$name"
echo "$$" > "$d/pid.$name"
echo "$$" >> "$d/pids"
trap 'exit 0' TERM
sleep 30 & wait
EOF
  cat > "$d/pgrep" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "$0")"
pat="$2"; hit=1
for c in "$d"/proc/*/cmdline; do
  [ -f "$c" ] || continue
  p="$(basename "$(dirname "$c")")"
  kill -0 "$p" 2>/dev/null || continue
  line="$(tr '\0' ' ' < "$c")"
  if grep -Eq -- "$pat" <<<"$line"; then echo "$p"; hit=0; fi
done
exit "$hit"
EOF
  cat > "$d/waker" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/waker-record"
EOF
  # A real konsole's /proc comm is "konsole": a shebang straight at bash keeps the
  # script's name as comm, where `env bash` would leave "bash".
  { printf '#!%s\n' "$BASH"; sed 1d "$d/konsole"; } > "$d/konsole.new" && mv "$d/konsole.new" "$d/konsole"
  chmod 755 "$d/konsole" "$d/qdbus" "$d/claude" "$d/pgrep" "$d/waker"
}

REPO="$tmp/repo"; mkdir -p "$REPO"
PAST=$(( $(date +%s) - 100 ))

# arm <dir> <name> [extra env NAME=VALUE...] - one launch, returns its rc.
arm() {
  local d="$1" name="$2"; shift 2
  env HEADED_ARM_ALLOW_TICKET_DUP=1 KONSOLE_CMD="$d/konsole" PGREP_CMD="$d/pgrep" HEADED_ARM_QDBUS="$d/qdbus" \
    HEADED_ARM_LAUNCHER="$d/claude" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d/locks" \
    HEADED_ARM_PROC="$d/proc" "$@" \
    bash "$SCRIPT" "$name" "doc-$name.md" "$d/signal-never" "$PAST" "$d/log" > "$d/out.$name" 2>&1
}
# konsole_count <dir> - how many windows were opened.
konsole_count() { if [ -f "$1/konsole-record" ]; then wc -l < "$1/konsole-record" | tr -d ' '; else echo 0; fi; }
# window_of <dir> <name> - the window pid the arm log names for <name>.
window_of() { grep -E "konsole launched pid=[0-9]+ for $2( |\$)" "$1/log" | tail -n 1 | sed -E 's/.*pid=([0-9]+) .*/\1/'; }
pid_of() { cat "$1/pid.$2" 2>/dev/null; }
start_window() {
  local d="$1" p n=0
  "$d/konsole" --separate -p "tabtitle=$2" -e sleep 30 > /dev/null 2>&1 &
  p=$!
  while [ ! -e "$d/window-env.$p" ] && [ "$n" -lt 100 ]; do sleep 0.05; n=$((n+1)); done
  [ -e "$d/window-env.$p" ] || echo "$2" >> "$tmp/fixture-failed"
  echo "$p"
}
start_host() {
  [ -d "$1/locks" ] || mkdir -m 0700 "$1/locks"
  start_window "$1" "HIMMEL-tabs-$2" > "$1/locks/tabs-$2.window"
}
argv_of() { pid_ok "$1" && tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null; }
host_ok() { case "$(argv_of "$1")" in *"tabtitle=HIMMEL-tabs-$2 "*) echo host ;; *) echo "not-host[$1]" ;; esac; }
# Adoption reads a window's /proc/<pid>/comm and argv (konsole is a Linux terminal), so a host
# with no procfs, macOS, cannot adopt: the tab rows that adopt a window skip there.
HAVE_PROC=0; [ -r "/proc/$$/comm" ] && HAVE_PROC=1

d1="$tmp/c1"; mk_env "$d1"
arm "$d1" PROJ-1-N1-a HIMMEL_WORKER_SESSION_TABS=0 HIMMEL_CONSOLE_NAME=CHIEF-A; rc1a=$?
arm "$d1" PROJ-1-N2-b HIMMEL_WORKER_SESSION_TABS=0 HIMMEL_CONSOLE_NAME=CHIEF-A; rc1b=$?
check "1a switch 0: first launch exit 0" "$rc1a" 0
check "1b switch 0: second launch exit 0" "$rc1b" 0
check "1c switch 0: one window per launch" "$(konsole_count "$d1")" 2
contains "1d switch 0: windows are --separate" "$(cat "$d1/konsole-record")" "--separate"
check "1e switch 0: qdbus never called" "$([ -e "$d1/qdbus-record" ] && echo called || echo none)" none

d1f="$tmp/c1f"; mk_env "$d1f"
mkdir -p "$d1f/conf"; printf 'worker_tabs=off\n' > "$d1f/conf/himmel.conf.local"
arm "$d1f" PROJ-1F-N1-a HIMMEL_CONFIG_DIR="$d1f/conf" HIMMEL_CONSOLE_NAME=CHIEF-A; rc1f=$?
arm "$d1f" PROJ-1F-N2-b HIMMEL_CONFIG_DIR="$d1f/conf" HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A; rc1g=$?
check "1f key off: the fixture holds the key" "$(cat "$d1f/conf/himmel.conf.local" 2>/dev/null)" "worker_tabs=off"
check "1f key off: first launch exit 0" "$rc1f" 0
check "1g key off: second launch exit 0" "$rc1g" 0
check "1h key off: one window per launch" "$(konsole_count "$d1f")" 2
lacks "RED 12284 1h key off: no host window opens, even with the switch at 1" "$(cat "$d1f/konsole-record")" "tabtitle=HIMMEL-tabs-"
d1o="$tmp/c1o"; mk_env "$d1o"
mkdir -p "$d1o/conf"; printf 'worker_tabs=off\n' > "$d1o/conf/himmel.conf"
arm "$d1o" PROJ-1O-N1-a HIMMEL_CONFIG_DIR="$d1o/conf" HIMMEL_CONSOLE_NAME=CHIEF-A; rc1o=$?
check "1o key off in himmel.conf: the fixture holds the key" "$(cat "$d1o/conf/himmel.conf" 2>/dev/null)" "worker_tabs=off"
check "1o key off in himmel.conf: launch exit 0" "$rc1o" 0
check "1p key off in himmel.conf: qdbus never called" "$([ -e "$d1o/qdbus-record" ] && echo called || echo none)" none
check "1p key off in himmel.conf: the launch opens one window of its own" "$(konsole_count "$d1o")" 1
lacks "1p key off in himmel.conf: no host window opens" "$(cat "$d1o/konsole-record")" "tabtitle=HIMMEL-tabs-"
check "RED 12284 1i key off: qdbus never called" "$([ -e "$d1f/qdbus-record" ] && echo called || echo none)" none

if [ "$HAVE_PROC" = 1 ]; then
d1j="$tmp/c1j"; mk_env "$d1j"
arm "$d1j" PROJ-1J-N1-a HIMMEL_CONSOLE_NAME=CHIEF-A; rc1j=$?
arm "$d1j" PROJ-1J-N2-b HIMMEL_CONSOLE_NAME=CHIEF-A; rc1k=$?
check "1j default: first launch exit 0" "$rc1j" 0
check "1k default: second launch exit 0" "$rc1k" 0
check "RED 12284 1l default: two launches open exactly one window, the host" "$(konsole_count "$d1j")" 1
contains "RED 12284 1m default: the second launch opens as a tab in the host" "$(cat "$d1j/log")" "for PROJ-1J-N2-b tab=/Sessions/"
w1j="$(window_of "$d1j" PROJ-1J-N1-a)"
check "RED 12284 1n default: the window is the chief's host, never a worker's own" "$(host_ok "${w1j:-0}" CHIEF-A)" host
d1q="$tmp/c1q"; mk_env "$d1q"
mkdir -p "$d1q/conf"; printf 'worker_tabs=on\n' > "$d1q/conf/himmel.conf.local"; printf 'worker_tabs=off\n' > "$d1q/conf/himmel.conf"
arm "$d1q" PROJ-1Q-N1-a HIMMEL_CONFIG_DIR="$d1q/conf" HIMMEL_CONSOLE_NAME=CHIEF-A; rc1q=$?
check "1q local key wins: the fixtures hold both keys" "$(cat "$d1q/conf/himmel.conf.local" "$d1q/conf/himmel.conf" 2>/dev/null | tr '\n' ' ')" "worker_tabs=on worker_tabs=off "
check "1q local key wins: launch exit 0" "$rc1q" 0
contains "1r local key wins: a himmel.conf.local value other than off keeps tabs on over himmel.conf off" "$(cat "$d1q/log")" "for PROJ-1Q-N1-a tab=/Sessions/"

# --- 2. tab mode: three launches under one chief land in ONE window, the chief's host.
d2="$tmp/c2"; mk_env "$d2"
export CLAUDE_CODE_CHILD_SESSION=1
arm "$d2" PROJ-2-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A ONLY_A=1; rc2a=$?
arm "$d2" PROJ-2-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A ONLY_B=1; rc2b=$?
arm "$d2" PROJ-2-N3-c HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A; rc2c=$?
unset CLAUDE_CODE_CHILD_SESSION
check "2a tabs: launch 1 exit 0" "$rc2a" 0
check "2b tabs: launch 2 exit 0" "$rc2b" 0
check "2c tabs: launch 3 exit 0" "$rc2c" 0
check "2d tabs: three launches open exactly one window" "$(konsole_count "$d2")" 1
w2a="$(window_of "$d2" PROJ-2-N1-a)"; w2b="$(window_of "$d2" PROJ-2-N2-b)"; w2c="$(window_of "$d2" PROJ-2-N3-c)"
check "2e tabs: launch 2 is tracked in launch 1's window" "${w2b:-none}" "${w2a:-unset}"
check "2f tabs: launch 3 is tracked in launch 1's window" "${w2c:-none}" "${w2a:-unset}"
qrec2="$(cat "$d2/qdbus-record" 2>/dev/null)"
contains "2g tabs: tab 2 opened with newSession on the window's service" "$qrec2" "org.kde.konsole-${w2a:-x} /Windows/1 newSession"
contains "2h tabs: tab 2 titled with its session name (the host's placeholder is session 1)" "$qrec2" "/Sessions/3 setTabTitleFormat 0 PROJ-2-N2-b"
contains "2i tabs: tab 3 titled with its session name" "$qrec2" "/Sessions/4 setTabTitleFormat 0 PROJ-2-N3-c"
contains "2j tabs: the log names each tab's session" "$(cat "$d2/log")" "for PROJ-2-N3-c tab=/Sessions/4"
# The tab's env is its OWN launch's, not the window's (launch 1's).
envb="$(cat "$d2/env.PROJ-2-N2-b" 2>/dev/null)"
contains "2k tabs: tab carries its own launch env" "$envb" "ONLY_B=1"
lacks "2l tabs: tab does not inherit the window's launch env" "$envb" "ONLY_A=1"
lacks "2m tabs: tab clears CLAUDE_CODE_CHILD_SESSION" "$envb" "CLAUDE_CODE_CHILD_SESSION="
contains "2n tabs: tab forces session persistence" "$envb" "CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1"
contains "2o tabs: tab runs in the repo" "$envb" "PWD=$REPO"
lacks "2p tabs: the tab script is gone once the launch is confirmed" "$(ls "$d2/locks")" ".lock"

# --- 3. closing ONE worker (close-wrapped-worker TERMs the claude pid) leaves the
# window and the other tabs alive.
pa="$(pid_of "$d2" PROJ-2-N1-a)"; pb="$(pid_of "$d2" PROJ-2-N2-b)"; pc="$(pid_of "$d2" PROJ-2-N3-c)"
signal TERM "$pb"
n=0; while [ "$(alive "$pb")" = yes ] && [ "$n" -lt 40 ]; do sleep 0.05; n=$((n+1)); done
check "3a close one: the TERMed worker is gone" "$(alive "${pb:-0}")" no
check "3b close one: the window survives" "$(alive "${w2a:-0}")" yes
check "3c close one: tab 1 survives" "$(alive "${pa:-0}")" yes
check "3d close one: tab 3 survives" "$(alive "${pc:-0}")" yes

# --- 4. a crashed tab (SIGKILL) does not take the window down: the window
# survives and the next launch still lands in it as a tab.
signal KILL "$pc"
n=0; while [ "$(alive "$pc")" = yes ] && [ "$n" -lt 40 ]; do sleep 0.05; n=$((n+1)); done
check "4a crash: the window survives a killed tab" "$(alive "${w2a:-0}")" yes
check "4b crash: tab 1 survives a killed tab" "$(alive "${pa:-0}")" yes
arm "$d2" PROJ-2-N4-d HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A; rc4=$?
check "4c crash: the next launch exit 0" "$rc4" 0
check "4d crash: the next launch is a tab, not a new window" "$(konsole_count "$d2")" 1
check "4e crash: the next launch is tracked in the same window" "$(window_of "$d2" PROJ-2-N4-d)" "${w2a:-unset}"

# --- 5. a different chief gets its own window.
arm "$d2" PROJ-2-N5-e HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-B; rc5=$?
check "5a other console: exit 0" "$rc5" 0
check "5b other console: opens its own window" "$(konsole_count "$d2")" 2

# --- 6. the recorded window is gone: the next launch opens a new window, and
# the launch after that tabs into the new one.
d6="$tmp/c6"; mk_env "$d6"
arm "$d6" PROJ-6-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A
w6a="$(window_of "$d6" PROJ-6-N1-a)"
signal KILL "$w6a" "$(pid_of "$d6" PROJ-6-N1-a)"; sleep 0.2
arm "$d6" PROJ-6-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A; rc6=$?
arm "$d6" PROJ-6-N3-c HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A
w6b="$(window_of "$d6" PROJ-6-N2-b)"
check "6a dead window: launch exit 0" "$rc6" 0
check "6b dead window: a new window is opened" "$(konsole_count "$d6")" 2
check "6c dead window: the next launch tabs into the new window" "$(window_of "$d6" PROJ-6-N3-c)" "${w6b:-unset}"

# --- 7. newSession fails: the launch falls back to its own window, never lost.
d7="$tmp/c7"; mk_env "$d7"
arm "$d7" PROJ-7-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A
: > "$d7/qdbus-fail"
arm "$d7" PROJ-7-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A; rc7=$?
check "7a qdbus fails: launch exit 0" "$rc7" 0
check "7b qdbus fails: falls back to a new window" "$(konsole_count "$d7")" 2
contains "7c qdbus fails: the fallback is logged" "$(cat "$d7/log")" "WARN: tab launch for PROJ-7-N2-b failed"
check "7d qdbus fails: the tab runner is gone before the fallback window opens" "$(cat "$d7/tabsh-at-konsole" 2>/dev/null | grep -c .)" 0

# --- 7b. newSession succeeds, runCommand fails: the tab exists, so the launch must not open a second window.
d7b="$tmp/c7b"; mk_env "$d7b"
arm "$d7b" PROJ-7B-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A
: > "$d7b/runcommand-fail"
arm "$d7b" PROJ-7B-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A; rc7b=$?
check "7b-1 runCommand fails: no second window is opened" "$(konsole_count "$d7b")" 1
check "7b-2 runCommand fails: the launch is unconfirmed (exit 7), never retried" "$rc7b" 7
contains "7b-3 runCommand fails: the ambiguity is logged" "$(cat "$d7b/log")" "ambiguous"
check "7b-4 runCommand fails: no worker started under the name" "$([ -e "$d7b/pid.PROJ-7B-N2-b" ] && echo started || echo none)" none

d7c="$tmp/c7c"; mk_env "$d7c"
arm "$d7c" PROJ-7C-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A
: > "$d7c/runcommand-late"
arm "$d7c" PROJ-7C-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A; rc7c=$?
check "7c-1 runCommand delivered late: the launch is confirmed (exit 0)" "$rc7c" 0
check "7c-2 runCommand delivered late: a worker started under the name" "$([ -e "$d7c/pid.PROJ-7C-N2-b" ] && echo started || echo none)" started
check "7c-3 runCommand delivered late: no second window is opened" "$(konsole_count "$d7c")" 1
contains "7c-4 runCommand delivered late: the ambiguity is logged" "$(cat "$d7c/log")" "ambiguous"

# --- 8. a chief arm and a launch with no chief name never tab.
d8="$tmp/c8"; mk_env "$d8"
arm "$d8" PROJ-8-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A
arm "$d8" PROJ-8-N2-b HIMMEL_WORKER_SESSION_TABS=1; rc8=$?
check "8a no chief name: exit 0" "$rc8" 0
check "8b no chief name: own window" "$(konsole_count "$d8")" 2

# --- 9. the idle waker targets the tab's own session and the worker's pid.
d9="$tmp/c9"; mk_env "$d9"
# headed-arm.sh skips the waker on Darwin and without setsid (stock macOS has
# neither): pin the Linux branch and give it a pass-through setsid.
mkdir -p "$d9/sbin"; printf '#!%s\nexec "$@"\n' "$(command -v bash)" > "$d9/sbin/setsid"; chmod 755 "$d9/sbin/setsid"
arm "$d9" PROJ-9-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A HEADED_ARM_WAKER="$d9/waker" HEADED_ARM_UNAME=Linux PATH="$d9/sbin:$PATH"
arm "$d9" PROJ-9-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A HEADED_ARM_WAKER="$d9/waker" HEADED_ARM_UNAME=Linux PATH="$d9/sbin:$PATH"
n=0; while [ "$(wc -l < "$d9/waker-record" 2>/dev/null || echo 0)" -lt 2 ] && [ "$n" -lt 40 ]; do sleep 0.05; n=$((n+1)); done
w9="$(window_of "$d9" PROJ-9-N1-a)"
contains "9a waker: tab 2 gets its own session" "$(cat "$d9/waker-record" 2>/dev/null)" \
  "--name PROJ-9-N2-b --service org.kde.konsole-$w9 --session /Sessions/3 --pid $(pid_of "$d9" PROJ-9-N2-b)"
contains "9b waker: the first worker is the host's second tab, bound to its worker" "$(cat "$d9/waker-record" 2>/dev/null)" \
  "--name PROJ-9-N1-a --service org.kde.konsole-$w9 --session /Sessions/2 --pid $(pid_of "$d9" PROJ-9-N1-a)"
else
  echo "  SKIP 2-9 tab windows: no /proc/<pid>/comm on this host (konsole windows are Linux-only)"
fi

# --- 10. a successor chief (no window record of its own) adopts its predecessor's
# live konsole window: its first worker is a tab there, never a second window.
# The predecessor is the previous letter of the chief name's -nextleg-<date><LETTERS> part.
NL=HIMMEL-nextleg-2026-10-25
if [ "$HAVE_PROC" = 1 ]; then
d10="$tmp/c10"; mk_env "$d10"
arm "$d10" PROJ-10-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${NL}FX-roadmap-chief
arm "$d10" PROJ-10-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${NL}FY-roadmap-chief; rc10=$?
arm "$d10" PROJ-10-N3-c HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${NL}FY-roadmap-chief
w10a="$(window_of "$d10" PROJ-10-N1-a)"
check "10a successor: first worker exit 0" "$rc10" 0
check "10b successor: no second window is opened" "$(konsole_count "$d10")" 1
check "10c successor: its first worker is tracked in the predecessor's window" "$(window_of "$d10" PROJ-10-N2-b)" "${w10a:-unset}"
contains "10d successor: newSession on the predecessor's window" "$(cat "$d10/qdbus-record" 2>/dev/null)" "org.kde.konsole-${w10a:-x} /Windows/1 newSession"
check "10e successor: the predecessor's host is recorded as the successor's" "$(cat "$d10/locks/tabs-${NL}FY-roadmap-chief.window" 2>/dev/null) $(host_ok "$w10a" "${NL}FX-roadmap-chief")" "${w10a:-unset} host"
check "10f successor: its next worker is tracked in the same window" "$(window_of "$d10" PROJ-10-N3-c)" "${w10a:-unset}"
else
  echo "  SKIP 10 successor adoption: no /proc/<pid>/comm on this host (konsole windows are Linux-only)"
fi

# --- 11. the predecessor's window is gone: the successor opens a window of its own.
d11="$tmp/c11"; mk_env "$d11"
arm "$d11" PROJ-11-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${NL}FX-roadmap-chief
signal KILL "$(window_of "$d11" PROJ-11-N1-a)" "$(pid_of "$d11" PROJ-11-N1-a)"; sleep 0.2
arm "$d11" PROJ-11-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${NL}FY-roadmap-chief; rc11=$?
check "11a dead predecessor window: exit 0" "$rc11" 0
check "11b dead predecessor window: successor opens its own window" "$(konsole_count "$d11")" 2

# --- 12. the predecessor's recorded pid is alive but is not a konsole: not adopted.
d12="$tmp/c12"; mk_env "$d12"; mkdir -m 0700 "$d12/locks"
sleep 60 & p12=$!; echo "$p12" >> "$d12/pids"
printf '%s\n' "$p12" > "$d12/locks/tabs-${NL}FX-roadmap-chief.window"
arm "$d12" PROJ-12-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${NL}FY-roadmap-chief; rc12=$?
check "12a non-konsole predecessor pid: exit 0" "$rc12" 0
check "12b non-konsole predecessor pid: successor opens its own window" "$(konsole_count "$d12")" 1
lacks "12c non-konsole predecessor pid: qdbus is called only for the host, never for that pid" "$(cat "$d12/qdbus-record" 2>/dev/null)" "org.kde.konsole-$p12 "

# --- 13. the letter roll: AA's predecessor is Z, A has none.
if [ "$HAVE_PROC" = 1 ]; then
d13="$tmp/c13"; mk_env "$d13"
arm "$d13" PROJ-13-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${NL}Z-roadmap-chief
arm "$d13" PROJ-13-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${NL}AA-roadmap-chief
arm "$d13" PROJ-13-N3-c HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${NL}A-solo-chief
check "13a letter roll: AA adopts Z's window, A (another chain) opens its own" "$(konsole_count "$d13")" 2
check "13b letter roll: AA is tracked in Z's window" "$(window_of "$d13" PROJ-13-N2-b)" "$(window_of "$d13" PROJ-13-N1-a)"
else
  echo "  SKIP 13 letter roll: no /proc/<pid>/comm on this host (konsole windows are Linux-only)"
fi

# --- 14-19. a successor finds the chain's live window beyond one letter back.
# Windows are Linux-only (/proc comm), as in rows 10 and 13.
if [ "$HAVE_PROC" = 1 ]; then
D27=HIMMEL-nextleg-2026-10-27; D28=HIMMEL-nextleg-2026-10-28
# dead_pid - a pid that is certainly not alive.
dead_pid() { sleep 60 > /dev/null 2>&1 & local p=$!; kill -KILL "$p" 2>/dev/null; wait "$p" 2>/dev/null; echo "$p"; }
# record <dir> <chief name> <pid> <epoch> - write a tab window record by hand, mtime <epoch>.
record() { printf '%s\n' "$3" > "$1/locks/tabs-$2.window"; touch -d "@$4" "$1/locks/tabs-$2.window"; }

# 14. the date changed: 10-28ID succeeds 10-27IC, which letter arithmetic misses.
d14="$tmp/c14"; mk_env "$d14"
arm "$d14" PROJ-14-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${D27}IC-roadmap-chief
arm "$d14" PROJ-14-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${D28}ID-roadmap-chief; rc14=$?
w14="$(window_of "$d14" PROJ-14-N1-a)"
check "14a date crossing: exit 0" "$rc14" 0
check "14b date crossing: no second window" "$(konsole_count "$d14")" 1
check "14c date crossing: tracked in the previous day's window" "$(window_of "$d14" PROJ-14-N2-b)" "${w14:-unset}"
check "14d date crossing: the previous day's host is recorded as the successor's" "$(cat "$d14/locks/tabs-${D28}ID-roadmap-chief.window" 2>/dev/null) $(host_ok "$w14" "${D27}IC-roadmap-chief")" "${w14:-unset} host"

# 15. the direct predecessor never armed a worker: IC has no record, IB's window lives.
d15="$tmp/c15"; mk_env "$d15"
arm "$d15" PROJ-15-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${D28}IB-roadmap-chief
arm "$d15" PROJ-15-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${D28}ID-roadmap-chief; rc15=$?
check "15a predecessor armed nothing: exit 0" "$rc15" 0
check "15b predecessor armed nothing: no second window" "$(konsole_count "$d15")" 1
check "15c predecessor armed nothing: tracked in IB's window" "$(window_of "$d15" PROJ-15-N2-b)" "$(window_of "$d15" PROJ-15-N1-a)"

# 16. the predecessor's window died while an older chief's lives.
d16="$tmp/c16"; mk_env "$d16"; mkdir -m 0700 "$d16/locks"
arm "$d16" PROJ-16-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${D28}IB-roadmap-chief
record "$d16" "${D28}IC-roadmap-chief" "$(dead_pid)" "$(date +%s)"
arm "$d16" PROJ-16-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${D28}ID-roadmap-chief; rc16=$?
check "16a dead predecessor window, older live: exit 0" "$rc16" 0
check "16b dead predecessor window, older live: no second window" "$(konsole_count "$d16")" 1
check "16c dead predecessor window, older live: tracked in the older window" "$(window_of "$d16" PROJ-16-N2-b)" "$(window_of "$d16" PROJ-16-N1-a)"

# 17. chief.sh next's exact predecessor name wins where the name arithmetic cannot reach.
d17="$tmp/c17"; mk_env "$d17"
arm "$d17" PROJ-17-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${D27}IC-ops-chief
arm "$d17" PROJ-17-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${D28}ID-roadmap-chief HIMMEL_CHIEF_PREDECESSOR=${D27}IC-ops-chief; rc17=$?
check "17a named predecessor: exit 0" "$rc17" 0
check "17b named predecessor: no second window" "$(konsole_count "$d17")" 1
check "17c named predecessor: tracked in its window" "$(window_of "$d17" PROJ-17-N2-b)" "$(window_of "$d17" PROJ-17-N1-a)"

# 18. the walk stops after 30 records: 29 dead ones newer than the live one still
# reach it, 30 do not.
for dead in 29 30; do
  d18="$tmp/c18-$dead"; mk_env "$d18"; mkdir -m 0700 "$d18/locks"
  arm "$d18" PROJ-18-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${D27}AA-roadmap-chief
  touch -d "@$(( $(date +%s) - 5000 ))" "$d18/locks/tabs-${D27}AA-roadmap-chief.window"
  dp="$(dead_pid)"; i=1; alpha=ABCDEFGHIJKLMNOPQRSTUVWXYZ
  while [ "$i" -le "$dead" ]; do record "$d18" "${D27}${alpha:i/26+1:1}${alpha:i%26:1}-roadmap-chief" "$dp" "$(( $(date +%s) - 4000 + i ))"; i=$((i + 1)); done
  arm "$d18" PROJ-18-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${D28}ZZ-roadmap-chief
  want=1; [ "$dead" = 30 ] && want=2
  check "18 hop cap: $dead dead records ahead of the live one: windows opened" "$(konsole_count "$d18")" "$want"
done

# 19. another chain's live window is never adopted.
d19="$tmp/c19"; mk_env "$d19"
arm "$d19" PROJ-19-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${D27}IC-ops-chief
arm "$d19" PROJ-19-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${D28}ID-roadmap-chief
check "19 other chain: the successor opens its own window" "$(konsole_count "$d19")" 2
else
  echo "  SKIP 14-19 chain walk: no /proc/<pid>/comm on this host (konsole windows are Linux-only)"
fi

# --- 20. a worker launch seeds its Writes rows into the dedicated holds root, never the real register.
# A suite run by a worker inherits that worker's HIMMEL_HOLD_KEY and _DOC, so every arm above may seed too; row 20 makes it certain.
d20="$tmp/c20"; mk_env "$d20"
hdoc20="$tmp/hold-doc-20.md"; printf '> **Writes:** scripts/tabs-leak-probe.sh\n' > "$hdoc20"
arm "$d20" PROJ-20-N1-a HIMMEL_HOLD_KEY=PROJ-9885 HIMMEL_HOLD_DOC="$hdoc20" HIMMEL_HOLD_LABEL=N1; rc20=$?
check "20a a seeded launch exits 0" "$rc20" 0
check "20b the seed's row is in the dedicated holds root" "$(find "$HOLDS_FAKE/.himmel/state/holds" -type f -name '*tabs-leak-probe*' 2>/dev/null | grep -c . || true)" 1
check "20c no row or register of this suite reached the real holds register" "$(grep -rlF "$tmp" "$REAL_HOME/.himmel/state/holds" 2>/dev/null | grep -c . || true)" 0
check "20d no register directory named for this suite reached the real holds register" "$(find "$REAL_HOME/.himmel/state/holds" -maxdepth 1 -name "*$(basename "$tmp")*" 2>/dev/null | grep -c . || true)" 0

if [ "$HAVE_PROC" = 1 ]; then
d21="$tmp/c21"; mk_env "$d21"
arm "$d21" PROJ-21-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A IMPL_GUARD_OK=1 INLINE_IMPL_OK=1; rc21a=$?
arm "$d21" PROJ-21-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-A IMPL_GUARD_OK=1 INLINE_IMPL_OK=1; rc21b=$?
check "21a both implementing-worker launches exit 0" "$rc21a$rc21b" 00
check "21b an implementing worker's own IMPL_GUARD_OK and INLINE_IMPL_OK do not stop it joining the shared window" "$(konsole_count "$d21")" 1
else
  echo "  SKIP 21 shared window: no /proc/<pid>/comm on this host (konsole windows are Linux-only)"
fi

if [ "$HAVE_PROC" = 1 ]; then
d22="$tmp/c22"; mk_env "$d22"
arm "$d22" PROJ-22-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${NL}FX-roadmap-chief
w22="$(window_of "$d22" PROJ-22-N1-a)"
arm "$d22" PROJ-22-N2-b HIMMEL_WORKER_SESSION_TABS=join HIMMEL_CONSOLE_NAME=${NL}FX-roadmap-chief DESTRUCTIVE_OK=1; rc22=$?
check "22a join, live window: exit 0" "$rc22" 0
check "22b join, live window: no --separate window of its own" "$(konsole_count "$d22")" 1
contains "22c join, live window: newSession on the recorded window" "$(cat "$d22/qdbus-record" 2>/dev/null)" "org.kde.konsole-${w22:-x} /Windows/1 newSession"
contains "22d join, live window: the tab's worker holds the granted flag" "$(cat "$d22/env.PROJ-22-N2-b" 2>/dev/null)" "DESTRUCTIVE_OK=1"
contains "22e join, live window: the window's own env was recorded" "$(cat "$d22/window-env.${w22:-x}" 2>/dev/null)" "HIMMEL_CONSOLE_NAME="
lacks "22f join, live window: the window's own env holds no granted flag" "$(cat "$d22/window-env.${w22:-x}" 2>/dev/null)" "DESTRUCTIVE_OK"
arm "$d22" PROJ-22-N3-c HIMMEL_WORKER_SESSION_TABS=join HIMMEL_CONSOLE_NAME=${NL}FY-roadmap-chief DESTRUCTIVE_OK=1; rc22s=$?
check "22g join, predecessor's window: exit 0" "$rc22s" 0
check "22h join, predecessor's window: a tab there, no second window" "$(konsole_count "$d22") $(window_of "$d22" PROJ-22-N3-c)" "1 ${w22:-unset}"
check "22i join, predecessor's window: never recorded as the successor's" "$([ -e "$d22/locks/tabs-${NL}FY-roadmap-chief.window" ] && echo recorded || echo none)" none

d23="$tmp/c23"; mk_env "$d23"; mkdir -m 0700 "$d23/locks"
sleep 60 > /dev/null 2>&1 & p23=$!; echo "$p23" >> "$d23/pids"
printf '%s\n' "$p23" > "$d23/locks/tabs-CHIEF-A.window"
arm "$d23" PROJ-23-N1-a HIMMEL_WORKER_SESSION_TABS=join HIMMEL_CONSOLE_NAME=CHIEF-A; rc23=$?
check "23a join, recorded pid is not a konsole: own window, qdbus never called" "$rc23 $(konsole_count "$d23") $([ -e "$d23/qdbus-record" ] && echo called || echo none)" "0 1 none"
check "23b join, recorded pid is not a konsole: the record is not rewritten" "$(cat "$d23/locks/tabs-CHIEF-A.window")" "$p23"
else
  echo "  SKIP 22-23 join with a window: no /proc/<pid>/comm on this host (konsole windows are Linux-only)"
fi

if [ "$HAVE_PROC" = 1 ]; then
d24="$tmp/c24"; mk_env "$d24"
arm "$d24" PROJ-24-N1-a HIMMEL_WORKER_SESSION_TABS=join HIMMEL_CONSOLE_NAME=${NL}FX-roadmap-chief DESTRUCTIVE_OK=1; rc24=$?
check "24a join, no window: exit 0" "$rc24" 0
check "24b join, no window: one window" "$(konsole_count "$d24")" 1
contains "24c join, no window: it is --separate" "$(cat "$d24/konsole-record")" "--separate"
rc24f=0; found24="$(find "$d24/locks" -name 'tabs-*.window')" || rc24f=$?
check "24d join, no window: no window record is written" "${rc24f}[$found24]" "0[]"
arm "$d24" PROJ-24-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${NL}FY-roadmap-chief; rc24b=$?
w24b="$(window_of "$d24" PROJ-24-N2-b)"
check "24e next successor launch: opens its host window, not the bypass one" "$rc24b $(konsole_count "$d24")" "0 2"
check "24f next successor launch: records its host window" "$(cat "$d24/locks/tabs-${NL}FY-roadmap-chief.window" 2>/dev/null) $(host_ok "$w24b" "${NL}FY-roadmap-chief")" "${w24b:-unset} host"
contains "24g next successor launch: its window env was captured" "$(cat "$d24/window-env.${w24b:-x}" 2>/dev/null)" "HIMMEL_CONSOLE_NAME="
lacks "24h next successor launch: its window env holds no granted flag" "$(cat "$d24/window-env.${w24b:-x}" 2>/dev/null)" "DESTRUCTIVE_OK"
else
  echo "  SKIP 24 join then record: no /proc/<pid>/comm on this host (konsole windows are Linux-only)"
fi

if [ "$HAVE_PROC" = 1 ]; then
export HEADED_ARM_TAB_HOST_HOLD=3 HEADED_ARM_TAB_HOST_POLLS=4 HEADED_ARM_TAB_HOST_POLL_SLEEP=0.1 HEADED_ARM_TAB_HOST_WAIT=2
TD27=HIMMEL-nextleg-2026-10-27; TD28=HIMMEL-nextleg-2026-10-28
fresh_claim() { [ -d "$1/locks" ] || mkdir -m 0700 "$1/locks"; mkdir "$1/locks/tabs-$2.host.lock"; echo "$3" > "$1/locks/tabs-$2.host.lock/acquired"; }

dT1="$tmp/t1"; mk_env "$dT1"
arm "$dT1" PROJ-31-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-T1; rcT1=$?
hT1="$(cat "$dT1/locks/tabs-CHIEF-T1.window" 2>/dev/null)"
check "T1a host: the first launch exits 0" "$rcT1" 0
check "T1b host: the launch opens one window" "$(konsole_count "$dT1")" 1
contains "T1c host: that window is titled HIMMEL-tabs-<chief>" "$(cat "$dT1/konsole-record" 2>/dev/null)" "tabtitle=HIMMEL-tabs-CHIEF-T1"
contains "T1d host: that window runs only the placeholder sleep" "$(cat "$dT1/konsole-record" 2>/dev/null)" "-e sleep 3"
check "T1e host: the record names the host window" "$(host_ok "$hT1" CHIEF-T1)" host
check "T1f host: the worker is tracked in the host window" "$(window_of "$dT1" PROJ-31-N1-a)" "${hT1:-unset}"
contains "T1g host: the worker is a newSession tab of the host" "$(cat "$dT1/qdbus-record" 2>/dev/null)" "org.kde.konsole-${hT1:-x} /Windows/1 newSession"
contains "T1h host: the log names the worker's tab" "$(cat "$dT1/log")" "for PROJ-31-N1-a tab=/Sessions/"

arm "$dT1" PROJ-32-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-T1
check "T2 second launch tabs into the same window, no new window (regression guard, passes on the base)" "$(konsole_count "$dT1") $(window_of "$dT1" PROJ-32-N1-a)" "1 $(window_of "$dT1" PROJ-31-N1-a)"

dT3="$tmp/t3"; mk_env "$dT3"; mkdir -m 0700 "$dT3/locks"
wT3="$(start_window "$dT3" PROJ-33-N0-z)"; echo "$wT3" > "$dT3/locks/tabs-CHIEF-T3.window"
arm "$dT3" PROJ-33-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-T3; rcT3=$?
check "T3a own record naming a worker's window: exit 0" "$rcT3" 0
check "T3b own record naming a worker's window: not tabbed into it" "$([ "$(window_of "$dT3" PROJ-33-N1-a)" = "$wT3" ] && echo adopted || echo not)" not
check "T3c own record naming a worker's window: a host is opened and recorded" "$(konsole_count "$dT3") $(host_ok "$(cat "$dT3/locks/tabs-CHIEF-T3.window")" CHIEF-T3)" "2 host"

dT4="$tmp/t4"; mk_env "$dT4"
start_host "$dT4" "${NL}GA-tabs-chief"; hT4="$(cat "$dT4/locks/tabs-${NL}GA-tabs-chief.window")"
arm "$dT4" PROJ-34-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${NL}GB-tabs-chief
check "T4a successor adopts the predecessor's live host window (passes on the base too)" "$(konsole_count "$dT4") $(window_of "$dT4" PROJ-34-N1-a)" "1 ${hT4:-unset}"
dT4b="$tmp/t4b"; mk_env "$dT4b"; mkdir -m 0700 "$dT4b/locks"
wT4b="$(start_window "$dT4b" PROJ-34-N0-z)"; echo "$wT4b" > "$dT4b/locks/tabs-${NL}GA-tabs-chief.window"
arm "$dT4b" PROJ-34-N2-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${NL}GB-tabs-chief
check "T4b successor never adopts a predecessor record naming a worker's window" "$([ "$(window_of "$dT4b" PROJ-34-N2-b)" = "$wT4b" ] && echo adopted || echo not) $(host_ok "$(cat "$dT4b/locks/tabs-${NL}GB-tabs-chief.window" 2>/dev/null)" "${NL}GB-tabs-chief")" "not host"

dT5="$tmp/t5"; mk_env "$dT5"; : > "$dT5/qdbus-host-fail"
arm "$dT5" PROJ-35-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-T5; rcT5=$?
check "T5a host never answers: exit 0" "$rcT5" 0
contains "T5b host never answers: the worker is in its own window" "$(argv_of "$(window_of "$dT5" PROJ-35-N1-a)")" "tabtitle=PROJ-35-N1-a "
contains "T5c host never answers: the fallback is logged" "$(cat "$dT5/log")" "WARN: tab host window for CHIEF-T5 did not come up"
check "T5d host never answers: no record, no claim left" "$([ -e "$dT5/locks/tabs-CHIEF-T5.window" ] && echo record)$([ -e "$dT5/locks/tabs-CHIEF-T5.host.lock" ] && echo claim)" ""

dT6="$tmp/t6"; mk_env "$dT6"
arm "$dT6" PROJ-36-N1-a HIMMEL_WORKER_SESSION_TABS=join HIMMEL_CONSOLE_NAME=CHIEF-T6; rcT6=$?
check "T6 join with no host: own window, no record (regression guard, passes on the base)" "$rcT6 $(konsole_count "$dT6") $([ -e "$dT6/locks/tabs-CHIEF-T6.window" ] && echo record || echo none)" "0 1 none"

dT7="$tmp/t7"; mk_env "$dT7"; mkdir -m 0700 "$dT7/locks"
arm "$dT7" PROJ-37-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-T7 & pT7a=$!
arm "$dT7" PROJ-38-N1-b HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-T7 & pT7b=$!
wait "$pT7a"; rcT7a=$?; wait "$pT7b"; rcT7b=$?
hT7="$(cat "$dT7/locks/tabs-CHIEF-T7.window" 2>/dev/null)"
check "T7a two launches together: both exit 0" "$rcT7a$rcT7b" 00
check "T7b two launches together: exactly one host window" "$(grep -c "tabtitle=HIMMEL-tabs-CHIEF-T7" "$dT7/konsole-record" 2>/dev/null)" 1
check "T7c two launches together: both are tracked in the host" "$(window_of "$dT7" PROJ-37-N1-a) $(window_of "$dT7" PROJ-38-N1-b)" "${hT7:-unset} ${hT7:-unset}"
check "T7d two launches together: a newSession on the host for each" "$(grep -c "org.kde.konsole-${hT7:-x} /Windows/1 newSession" "$dT7/qdbus-record" 2>/dev/null)" 2
check "T7e two launches together: one record file" "$(find "$dT7/locks" -name 'tabs-*.window' | grep -c .)" 1

dT8="$tmp/t8"; mk_env "$dT8"; mkdir -m 0700 "$dT8/locks"
wT8="$(start_window "$dT8" PROJ-39-N0-z)"; echo "$wT8" > "$dT8/locks/tabs-CHIEF-T8.window"
arm "$dT8" PROJ-39-N1-a HIMMEL_WORKER_SESSION_TABS=join HIMMEL_CONSOLE_NAME=CHIEF-T8; rcT8=$?
check "T8 join, record naming a worker's window: not adopted, own window, record unchanged" "$rcT8 $(konsole_count "$dT8") $([ "$(window_of "$dT8" PROJ-39-N1-a)" = "$wT8" ] && echo adopted || echo not) $(cat "$dT8/locks/tabs-CHIEF-T8.window")" "0 2 not $wT8"

dT9="$tmp/t9"; mk_env "$dT9"; mkdir -m 0700 "$dT9/locks"
wT9="$(start_window "$dT9" PROJ-40-N0-z)"; echo "$wT9" > "$dT9/locks/tabs-${TD27}XA-roadmap-chief.window"
arm "$dT9" PROJ-40-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${TD28}XC-roadmap-chief
check "T9 chain record naming a worker's window: not adopted, a host is opened" "$([ "$(window_of "$dT9" PROJ-40-N1-a)" = "$wT9" ] && echo adopted || echo not) $(host_ok "$(cat "$dT9/locks/tabs-${TD28}XC-roadmap-chief.window" 2>/dev/null)" "${TD28}XC-roadmap-chief")" "not host"

dT10="$tmp/t10"; mk_env "$dT10"; fresh_claim "$dT10" CHIEF-T10 "$(date +%s)"
arm "$dT10" PROJ-41-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-T10; rcT10=$?
check "T10a busy claim, no host appears: own window" "$rcT10 $(konsole_count "$dT10")" "0 1"
contains "T10b busy claim, no host appears: the fallback is logged" "$(cat "$dT10/log")" "WARN: tab host for CHIEF-T10 busy"
check "T10c busy claim, no host appears: no record is written" "$([ -e "$dT10/locks/tabs-CHIEF-T10.window" ] && echo record || echo none)" none

dT11="$tmp/t11"; mk_env "$dT11"; fresh_claim "$dT11" CHIEF-T11 "$(date +%s)"
( sleep 0.5; start_host "$dT11" CHIEF-T11 ) & pT11=$!
arm "$dT11" PROJ-42-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-T11; rcT11=$?
wait "$pT11"
check "T11 busy claim, a host is recorded during the wait: adopted, no second host" "$rcT11 $(konsole_count "$dT11") $(window_of "$dT11" PROJ-42-N1-a)" "0 1 $(cat "$dT11/locks/tabs-CHIEF-T11.window" 2>/dev/null)"

dT12="$tmp/t12"; mk_env "$dT12"; fresh_claim "$dT12" CHIEF-T12 "$(( $(date +%s) - 1000 ))"
arm "$dT12" PROJ-43-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-T12; rcT12=$?
check "T12a stale claim: stolen, a host is opened and recorded" "$rcT12 $(konsole_count "$dT12") $(host_ok "$(cat "$dT12/locks/tabs-CHIEF-T12.window" 2>/dev/null)" CHIEF-T12)" "0 1 host"
check "T12b stale claim: no claim or stale dir is left" "$(find "$dT12/locks" -name '*host.lock*' | grep -c .)" 0
dT12c="$tmp/t12c"; mk_env "$dT12c"; fresh_claim "$dT12c" CHIEF-T12 "$(( $(date +%s) - 1000 ))"
printf '#!%s\ndate +%%s > %q\n' "$BASH" "$dT12c/locks/tabs-CHIEF-T12.host.lock/acquired" > "$dT12c/refresh-claim"; chmod 755 "$dT12c/refresh-claim"
arm "$dT12c" PROJ-44-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-T12 HEADED_ARM_STALE_HOOK="$dT12c/refresh-claim"; rcT12c=$?
check "T12c claim refreshed before the steal: put back, busy, no host opened" "$rcT12c $([ -d "$dT12c/locks/tabs-CHIEF-T12.host.lock" ] && echo kept || echo gone) $(grep -c 'tabtitle=HIMMEL-tabs-' "$dT12c/konsole-record" 2>/dev/null)" "0 kept 0"
contains "T12d claim refreshed before the steal: the busy fallback is logged" "$(cat "$dT12c/log")" "WARN: tab host for CHIEF-T12 busy"

dT13="$tmp/t13"; mk_env "$dT13"; mkdir -m 0700 "$dT13/locks"
# shellcheck disable=SC2016  # the hook script expands its own $ lines
printf '#!%s\nd=%q\n"$d/konsole" --separate -p tabtitle=HIMMEL-tabs-CHIEF-T13 -e sleep 30 > /dev/null 2>&1 &\np=$!; n=0\nwhile [ ! -e "$d/window-env.$p" ] && [ "$n" -lt 100 ]; do sleep 0.05; n=$((n+1)); done\necho "$p" > "$d/locks/tabs-CHIEF-T13.window"\n' "$BASH" "$dT13" > "$dT13/claim-hook"; chmod 755 "$dT13/claim-hook"
arm "$dT13" PROJ-45-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-T13 HEADED_ARM_TAB_HOST_CLAIM_HOOK="$dT13/claim-hook"; rcT13=$?
hT13="$(cat "$dT13/locks/tabs-CHIEF-T13.window" 2>/dev/null)"
check "T13 a host recorded between the lookup and the claim: adopted, none opened" "$rcT13 $(konsole_count "$dT13") $(host_ok "$hT13" CHIEF-T13) $(window_of "$dT13" PROJ-45-N1-a)" "0 1 host ${hT13:-unset}"

dT14="$tmp/t14"; mk_env "$dT14"
start_host "$dT14" "${NL}HA-tabs-chief"; : > "$dT14/qdbus-fail"
arm "$dT14" PROJ-46-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=${NL}HB-tabs-chief; rcT14=$?
check "T14 adopted predecessor host, newSession fails: own window, never recorded" "$rcT14 $(konsole_count "$dT14") $([ -e "$dT14/locks/tabs-${NL}HB-tabs-chief.window" ] && echo recorded || echo none)" "0 2 none"

dT15="$tmp/t15"; mk_env "$dT15"; mkdir -m 0700 "$dT15/locks"
printf '#!%s\necho 1 > %q\n' "$BASH" "$dT15/locks/tabs-CHIEF-T15.host.lock/acquired" > "$dT15/host-poll-hook"; chmod 755 "$dT15/host-poll-hook"
arm "$dT15" PROJ-47-N1-a HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=CHIEF-T15; rcT15=$?
check "T15a claim taken over while the host came up: the worker still tabs into its host" "$rcT15 $(konsole_count "$dT15") $(host_ok "$(window_of "$dT15" PROJ-47-N1-a)" CHIEF-T15)" "0 1 host"
check "T15b claim taken over: no record is written and the new holder's claim is kept" "$([ -e "$dT15/locks/tabs-CHIEF-T15.window" ] && echo record || echo none) $([ -d "$dT15/locks/tabs-CHIEF-T15.host.lock" ] && echo kept || echo gone)" "none kept"
contains "T15c claim taken over: logged" "$(cat "$dT15/log")" "WARN: tab host claim for CHIEF-T15 was taken over"
unset HEADED_ARM_TAB_HOST_HOLD HEADED_ARM_TAB_HOST_POLLS HEADED_ARM_TAB_HOST_POLL_SLEEP HEADED_ARM_TAB_HOST_WAIT
else
  echo "  SKIP T1-T14 host windows: no /proc/<pid>/comm on this host (konsole windows are Linux-only)"
fi

check "every stub window fixture came up" "$(cat "$tmp/fixture-failed" 2>/dev/null)" ""
[ "$fails" -eq 0 ] && { echo "ALL PASS"; exit 0; } || { echo "$fails FAILED"; exit 1; }
