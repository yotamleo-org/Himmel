#!/usr/bin/env bash
# test-orphan-loops.sh — Hermetic tests for orphan-loops.sh, the
# read-only inventory of long-lived Claude Code shell-tool wrappers
# (`<shell> -c source …/shell-snapshots/snapshot-<shell>-….sh …`) joined to the
# owning session name. The process table is a PATH `ps` stub over a fixture and
# the session census is a fake /proc root (CLAUDE_SESSIONS_PROC) + a pgrep stub:
# no live process is read, signalled or started.
#
# PLATFORM GUARD: the chief kit is Linux-only
# (procps `ps`, /proc); this Bash 3.2 suite exercises that platform-specific
# script.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="$HERE/orphan-loops.sh"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
W="$(mktemp -d "${TMPDIR:-/tmp}/orphan-loops-test.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
eq() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}
contains() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in '$2')" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1 (unexpected '$3' in '$2')" ;; *) pass "$1" ;; esac; }

mkdir -p "$W/bin" "$W/proc/101"
printf '%s\0' claude --model claude-sonnet-5 -n ACME-111-N61 work > "$W/proc/101/cmdline"
# shellcheck disable=SC2016  # $1 must reach the generated stub literally
printf '#!/usr/bin/env bash\nif [ "$1" = "-x" ]; then printf "%%s\\n" 101; exit 0; fi\nexit 1\n' > "$W/bin/pgrep"
cat > "$W/bin/ps" <<'STUB'
#!/usr/bin/env bash
# like a real ps, a COLUMNS in the environment cuts every row unless -ww is given
case "$*" in
  "-eo pid=,ppid=,etime=,args="|"-ww -eo pid=,ppid=,etime=,args=")
    [ "${PS_FAIL:-0}" -eq 0 ] || exit 1
    case "$1" in
      -ww) cat "$PS_FIXTURE" ;;
      *) if [ -n "${COLUMNS:-}" ]; then cut -c1-"$COLUMNS" "$PS_FIXTURE"; else cat "$PS_FIXTURE"; fi ;;
    esac
    exit 0 ;;
esac
exec /bin/ps "$@"
STUB
chmod +x "$W/bin/pgrep" "$W/bin/ps"

cat > "$W/ps.txt" <<'FIX'
    1     0 40-00:00:01 /sbin/init
  101     1    05:00:00 claude --model claude-sonnet-5 -n ACME-111-N61 work
  201   101    02:10:05 /usr/bin/zsh -c source /home/u/.claude/shell-snapshots/snapshot-zsh-1-a.sh 2>/dev/null || true && eval 'until tail -1 x | grep OK; do sleep 10; done'
  202   201    02:10:05 sleep 10
  203   101       00:03 /usr/bin/zsh -c source /home/u/.claude/shell-snapshots/snapshot-zsh-2-b.sh 2>/dev/null || true && eval 'ls'
  204   999    05:00:00 /usr/bin/bash -c source /home/u/.claude/shell-snapshots/snapshot-bash-3-c.sh 2>/dev/null || true && eval 'sleep 99999'
  205   101  1-02:00:00 bash -c source /home/u/.claude/shell-snapshots/snapshot-bash-4-d.sh && eval 'sleep 99999'
  206   101    99:00:00 bash -c echo 'ps | grep shell-snapshots/snapshot-zsh-x'
  300   101    46:00:00 /usr/bin/zsh
  207   300       45:00 /usr/bin/zsh -c source /home/u/.claude/shell-snapshots/snapshot-zsh-5-e.sh && eval 'sleep 99999'
  208   101    03:00:00 /usr/bin/bash -c source /home/u/.claude/shell-snapshots/snapshot-bash-6-f.sh && eval 'bash scripts/handover/chief-kit/chief-wait.sh'
  209   101    03:00:00 /usr/bin/bash -c source /home/u/.claude/shell-snapshots/snapshot-bash-6-g.sh && eval 'echo chief-wait.sh; sleep 99999'
  210   101    03:00:00 /usr/bin/bash -c source /home/u/.claude/shell-snapshots/snapshot-bash-6-h.sh && eval 'echo "eval '\''bash scripts/handover/chief-kit/chief-wait.sh"; sleep 99999'
  211   101    03:00:00 /usr/bin/bash -c source /home/u/.claude/shell-snapshots/snapshot-bash-6-i.sh && eval 'bash scripts/handover/chief-kit/chief-wait.sh.bak'
  212   101    03:00:00 /usr/bin/bash -c source /home/u/.claude/shell-snapshots/snapshot-bash-6-j.sh && eval 'bash /tmp/other-chief-wait.sh'
  213   101    03:00:00 /usr/bin/bash -c source /home/u/.claude/shell-snapshots/snapshot-bash-6-k.sh && eval "echo hi && eval 'bash /p/chief-wait.sh'; sleep 99999"
  214   101    03:00:00 /usr/bin/bash -c source /home/u/.claude/shell-snapshots/snapshot-bash-6-l.sh && eval 'bash /p/chief-wait.sh ; sleep 99999'
  215   101    03:00:00 /usr/bin/bash -c source /home/u/.claude/shell-snapshots/snapshot-bash-6-m.sh && eval 'bash /p/chief-wait.sh --timeout 600'
  216   101    03:00:00 /usr/bin/zsh -c source /home/u/.claude/shell-snapshots/snapshot-zsh-6-n.sh 2>/dev/null || true && setopt NO_EXTENDED_GLOB 2>/dev/null || true && eval 'bash "/p/chief-wait.sh" "/b/c.md" --doc "/d/c.md" --token t-1 --workers-from "/d/c.fleet.json"' < /dev/null && pwd -P >| /tmp/claude-6b8f-cwd
  217   101    03:00:00 /usr/bin/zsh -c source /home/u/.claude/shell-snapshots/snapshot-zsh-6-o.sh 2>/dev/null || true && eval 'bash "/p/chief-wait.sh" "/b/c.md" ; sleep 99999' < /dev/null && pwd -P >| /tmp/claude-6b8f-cwd
  218   101    03:00:00 /usr/bin/zsh -c source /home/u/.claude/shell-snapshots/snapshot-zsh-6-p.sh 2>/dev/null || true && eval 'bash "/p/chief-wait.sh" "/b/c.md"' < /dev/null && pwd -P >| /etc/passwd
FIX

run() {
    PATH="$W/bin:$PATH" PS_FIXTURE="$W/ps.txt" CLAUDE_SESSIONS_PROC="$W/proc" \
        REPO="$REPO_ROOT" bash "$SUT" "$@"
}

out="$(run)"; rc=$?
eq 'default: exact one-line inventory joined to owner names (>=30m)' \
    'orphans=ACME-111-N61:11/1560m,orphan:1/300m' "$out"
eq 'default: rc 0' 0 "$rc"

out="$(COLUMNS=60 run)"
eq 'a COLUMNS in the environment does not truncate argv: same inventory' \
    'orphans=ACME-111-N61:11/1560m,orphan:1/300m' "$out"

out="$(TICK_ORPHAN_MIN=200 run)"
eq 'TICK_ORPHAN_MIN raises the age floor' 'orphans=orphan:1/300m,ACME-111-N61:1/1560m' "$out"

out="$(run --min 2000)"
eq '--min above every age reads none' 'orphans=none' "$out"

out="$(run --list)"
contains '--list names a wrapper pid' "$out" 'pid=201 owner=ACME-111-N61 age=130m'
contains '--list names the unowned wrapper' "$out" 'pid=204 owner=orphan age=300m'
contains '--list joins a nested-shell wrapper to the session' "$out" 'pid=207 owner=ACME-111-N61 age=45m'
lacks '--list omits a young wrapper' "$out" 'pid=203'
lacks '--list omits a process that only mentions a snapshot path' "$out" 'pid=206'
lacks '--list omits the sleep child and the session itself' "$out" 'pid=202'
lacks '--list omits the chief-wait.sh wrapper' "$out" 'pid=208'
contains '--list still counts other-chief-wait.sh (no path boundary)' "$out" 'pid=212'
contains '--list still counts a nested eval that only quotes the waiter' "$out" 'pid=213'
contains '--list still counts a waiter call chained with a shell operator' "$out" 'pid=214'
lacks '--list omits the waiter called with plain flag args' "$out" 'pid=215'
lacks '--list omits the waiter in the real quoted-args shape with the cwd tail' "$out" 'pid=216'
contains '--list still counts a quoted-args waiter chained with a shell operator' "$out" 'pid=217'
contains '--list still counts a waiter whose cwd tail is not /tmp/claude-*-cwd' "$out" 'pid=218'
contains '--list still counts a wrapper that only mentions chief-wait.sh' "$out" 'pid=209'
contains '--list still counts a quoted eval mention' "$out" 'pid=210'
contains '--list still counts chief-wait.sh.bak' "$out" 'pid=211'

out="$(PS_FAIL=1 run)"; rc=$?
eq 'a failing ps reads orphans=? and never fails the caller' 'orphans=?' "$out"
eq 'a failing ps: rc 0' 0 "$rc"

mkdir -p "$W/bin-empty" "$W/bin-broken"
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/bin-empty/pgrep"
printf '#!/usr/bin/env bash\nexit 2\n' > "$W/bin-broken/pgrep"
chmod +x "$W/bin-empty/pgrep" "$W/bin-broken/pgrep"
out="$(CLAUDE_SESSIONS_PGREP="$W/bin-empty/pgrep" run)"; rc=$?
eq 'an empty census reads orphans=? (no mislabelled orphan)' 'orphans=?' "$out"
eq 'an empty census: rc 0' 0 "$rc"
out="$(CLAUDE_SESSIONS_PGREP="$W/bin-broken/pgrep" run)"
eq 'a failed census (pgrep rc 2) reads orphans=?' 'orphans=?' "$out"
out="$(CLAUDE_SESSIONS_PGREP="$W/bin-broken/pgrep" run --list)"
lacks '--list under a failed census never names an owner orphan' "$out" 'owner=orphan'
contains '--list under a failed census marks the owner unknown' "$out" 'pid=201 owner=? age=130m'
out="$(CLAUDE_SESSIONS_PGREP="$W/bin-empty/pgrep" TICK_ORPHAN_MIN=99999 run)"
eq 'an empty census with no old wrapper still reads none' 'orphans=none' "$out"

run --bogus >/dev/null 2>&1; rc=$?
eq 'an unknown flag is a usage error' 2 "$rc"

mkdir -p "$W/bin-t3" "$W/proc/101" "$W/proc/102" "$W/proc/103" "$W/proc/104" "$W/cfg/sessions"
printf '%s\0' claude > "$W/proc/101/cmdline"
printf '%s\0' claude > "$W/proc/104/cmdline"
printf '{' > "$W/cfg/sessions/101.json"
printf '{"pid":104,"name":"orphan"}' > "$W/cfg/sessions/104.json"
printf '%s\0' claude --model claude-sonnet-5 --resume=abc > "$W/proc/102/cmdline"
printf '%s\0' claude --model claude-sonnet-5 > "$W/proc/103/cmdline"
printf '{"pid":102,"name":"Fix the fleet page","entrypoint":"t3-code"}' > "$W/cfg/sessions/102.json"
# shellcheck disable=SC2016  # $1 must reach the generated stub literally
printf '#!/usr/bin/env bash\nif [ "$1" = "-x" ]; then printf "%%s\\n" 101 102 103 104; exit 0; fi\nexit 1\n' > "$W/bin-t3/pgrep"
chmod +x "$W/bin-t3/pgrep"
cat > "$W/ps-t3.txt" <<'FIX'
    1     0 40-00:00:01 /sbin/init
  102     1    05:00:00 claude --resume=abc
  103     1    05:00:00 claude
  401   102    01:00:00 bash -c source /home/u/.claude/shell-snapshots/snapshot-bash-1-a.sh && eval 'sleep 99999'
  402   103    01:00:00 bash -c source /home/u/.claude/shell-snapshots/snapshot-bash-2-b.sh && eval 'sleep 99999'
  403     1    01:00:00 bash -c source /home/u/.claude/shell-snapshots/snapshot-bash-3-c.sh && eval 'sleep 99999'
  104     1    05:00:00 claude
  404   104    01:00:00 bash -c source /home/u/.claude/shell-snapshots/snapshot-bash-4-d.sh && eval 'sleep 99999'
FIX
out="$(PATH="$W/bin-t3:$W/bin:$PATH" PS_FIXTURE="$W/ps-t3.txt" CLAUDE_SESSIONS_PROC="$W/proc" \
    CLAUDE_CONFIG_DIR="$W/cfg" REPO="$REPO_ROOT" bash "$SUT" --list)"
contains 'a session without -n is named by its session record, with its session pid' "$out" 'pid=401 owner=Fix_the_fleet_page age=60m session=102'
contains 'a session with neither -n nor record is named by its pid, not orphan' "$out" 'pid=402 owner=pid103 age=60m'
contains 'a wrapper with no session above it is still orphan' "|$(printf '%s\n' "$out" | grep '^pid=403 ')|" '|pid=403 owner=orphan age=60m|'
contains 'a live session named orphan is listed by its pid, so its wait is not one' "$out" 'pid=404 owner=pid104 age=60m'

kill_hits="$(grep -v '^[[:space:]]*#' "$SUT" | grep -E '(^|[[:space:];&|(])(kill|pkill|killall)[[:space:]]')"
if [ -n "$kill_hits" ]; then
    fail 'orphan-loops.sh must be read-only (found a kill)'
else
    pass 'orphan-loops.sh contains no kill'
fi

if [ "$fails" -eq 0 ]; then
    printf 'test-orphan-loops: all passed\n'
    exit 0
fi
printf 'test-orphan-loops: %s FAILED\n' "$fails"
exit 1
