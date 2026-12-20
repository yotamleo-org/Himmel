#!/usr/bin/env bash
# orphan-census.sh — READ-ONLY census of orphaned himmel suite/probe processes.
#
# WHY. run-shell-tests.sh caps each suite with a watchdog that
# terminates the suite's process tree, and worker lanes time out around their
# own children. Neither reliably collects grandchildren: ~107 stray bash
# processes were alive on the OVERLORD8 box by the end of one afternoon, and
# process-spawn latency on that box swings ~10x under that load. This tells you
# which ones are actually abandoned before anyone reaches for a kill switch.
#
# A process is an ORPHAN CANDIDATE when all of these hold:
#   1. its parent PID is not in the live process list, and
#   2. its command line names a himmel suite / probe / harness script INSIDE
#      THIS checkout (see the root anchor below), and
#   3. it is older than --min-age minutes (default 10) — a young process whose
#      parent just exited is normal, not abandoned, and
#   4. it is not a check-ci / merge-on-green watcher. Those are SUPPOSED to
#      outlive the session that armed them; killing one silently drops a merge
#      gate. They are listed as WATCHER and never reaped.
#
# WHAT THE CLASSIFIER IS. A heuristic over command-line TEXT, not a shell
# parser. It knows argv[0], path boundaries and interpreter tokens; it does not
# know quoting or command semantics, so a line that QUOTES an invocation it
# never performs can still be claimed. That is precisely why the reap step is
# operator-run behind a census you read first, and why every ambiguity above is
# resolved toward claiming less.
#
# DEFAULT IS READ-ONLY. `--reap` exists for the operator; it is not usable from
# a Claude session (the destructive-command hook denies kill from an agent,
# by design). Run it yourself in a terminal, after
# reading the census.
#
# TEST SEAM. ORPHAN_CENSUS_INPUT=<file> substitutes a canned process table for
# the live one, so the classifier can be tested without spawning anything.
# The format is one record per line:
#   pid|ppid|pgid|comm|age_seconds|start_token|command line
# The command line is last and may contain anything, including `|`. start_token
# is the process's creation time as the platform reports it, whitespace folded
# to `_`; --reap re-reads it per PID and refuses to signal a PID whose token
# has changed (that PID was recycled onto a different process).
#
# Usage:
#   bash scripts/ci/orphan-census.sh [--min-age <minutes>] [--reap] (see --help)
#
# Exit codes:
#   0 — census printed (whether or not orphans were found)
#   2 — usage error, no process listing, unwritable selection file, or a --reap refusal
set -uo pipefail

MIN_AGE_MIN=10
REAP=0
EXPECT=""
MAX=""
RUN_DIR=""

usage() {
    cat >&2 <<'EOF'
Usage: orphan-census.sh [--min-age <minutes>] [--reap] [--expect <n>] [--max <n>]
                        [--run-dir <dir>]

  --min-age <m>   ignore processes younger than <m> minutes (default: 10)
  --reap          terminate the reapable orphans (OPERATOR-RUN — denied from
                  a Claude session by the destructive-command hook)
  --expect <n>    with --reap: signal only if exactly <n> processes are selected
  --max <n>       with --reap: selection cap (default 16 when --expect is absent)
  --run-dir <dir> where reap-selection.txt is written (--reap defaults to
                  ~/.himmel/orphan-census/run-<utc>-<pid>)

A live run prints the selection and selected=<n>. A floor process (pid 1, this
census or its ancestors, its session leader, systemd, sshd, launchd, a system
exe or com.apple job) is printed as FLOOR; --reap then, or over a cap, exits 2.

SESSION rows are leaked Claude session shells: argv names
/shell-snapshots/snapshot-(bash|zsh|sh)-[<n>-]<id>.sh, argv[0] is a shell, pid == pgid,
no ancestor within 8 hops is a live Claude (comm claude, a native claude binary,
or args naming @anthropic-ai/claude-*), older than --min-age, owned by you. A snapshot
shell running a check-ci / merge-on-green watcher is listed WATCHER instead.
--reap re-checks start time, owner uid, pgid == pid and the ancestors, requires
every group member to descend from the leader, stops them, re-checks, then
sends SIGTERM to each selected pid.
EOF
    exit "${1:-2}"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --min-age) [ $# -ge 2 ] || usage; MIN_AGE_MIN="$2"; shift 2 ;;
        --reap) REAP=1; shift ;;
        --expect) [ $# -ge 2 ] || usage; case "$2" in ''|*[!0-9]*) usage ;; esac; EXPECT="$2"; shift 2 ;;
        --max) [ $# -ge 2 ] || usage; case "$2" in ''|*[!0-9]*) usage ;; esac; MAX="$2"; shift 2 ;;
        --run-dir) [ $# -ge 2 ] || usage; RUN_DIR="$2"; shift 2 ;;
        -h|--help) usage 0 ;;
        *) echo "orphan-census: unknown argument: $1" >&2; usage ;;
    esac
done

if [ "$REAP" -eq 1 ] && [ -n "${ORPHAN_CENSUS_INPUT:-}" ]; then
    echo "orphan-census: refusing --reap with ORPHAN_CENSUS_INPUT set — a fixture's PIDs are not live PIDs" >&2
    exit 2
fi

case "$MIN_AGE_MIN" in
    ''|*[!0-9]*) echo "orphan-census: --min-age must be a non-negative integer, got: $MIN_AGE_MIN" >&2; usage ;;
esac
MIN_AGE=$(( MIN_AGE_MIN * 60 ))
CAP="$MAX"
[ -n "$MAX" ] || [ -n "$EXPECT" ] || CAP=16

HIM_ROOT=$(cd "$(dirname "$0")/../.." && pwd -P) \
    || { echo "orphan-census: cannot resolve the himmel checkout root" >&2; exit 2; }
HIM_ROOT="${HIM_ROOT%/.claude/worktrees/*}"

# shellcheck source=../lib/prim.sh
. "$(CDPATH='' cd "$(dirname "$0")" && pwd)/../lib/prim.sh" || { echo "orphan-census: cannot load scripts/lib/prim.sh" >&2; exit 2; }
WORK=$(tmpdir) || { echo "orphan-census: mktemp -d failed" >&2; exit 2; }
trap 'rm -rf "$WORK"' EXIT
TABLE="$WORK/procs"

CLAUDE_ARGS_RE='@anthropic-ai/claude-|(^|[ /])claude( |$)'
CLAUDE_NATIVE_RE='^[^ ]*/[.]local/share/claude/versions/'
is_claude() {
    case "$1" in
        claude) return 0 ;;
        node|nodejs) [[ $2 =~ $CLAUDE_ARGS_RE ]] ;;
        *) [[ $2 =~ $CLAUDE_NATIVE_RE || $2 == *@anthropic-ai/claude-* ]] ;;
    esac
}

has_claude_ancestor() {
    local q="$1" hop=0 qcomm qargs
    while [ "$hop" -lt 8 ] && [ "${q:-0}" -gt 1 ]; do
        qcomm=$(ps -o comm= -p "$q" | sed 's#.*/##; s/^ *//; s/ *$//')
        [ -n "$qcomm" ] || return 0
        qargs=$(ps -ww -o args= -p "$q" || ps -o args= -p "$q")
        is_claude "$qcomm" "$qargs" && return 0
        q=$(ps -o ppid= -p "$q" | tr -d '[:space:]')
        case "$q" in ''|*[!0-9]*) return 0 ;; esac
        hop=$((hop + 1))
    done
    return 1
}

if [ -n "${ORPHAN_CENSUS_INPUT:-}" ]; then
    [ -r "$ORPHAN_CENSUS_INPUT" ] || { echo "orphan-census: cannot read ORPHAN_CENSUS_INPUT=$ORPHAN_CENSUS_INPUT" >&2; exit 2; }
    cp "$ORPHAN_CENSUS_INPUT" "$TABLE"
elif command -v ps >/dev/null 2>&1; then
    { ps -ww -eo pid=,comm= || ps -eo pid=,comm=; } 2>/dev/null \
        | awk '{ c = $0; sub(/^ *[0-9]+ +/, "", c); sub(/.*\//, "", c); gsub(/\|/, "_", c); print $1 "|" c }' > "$WORK/comms"
    ps -u "$(id -u)" -o pid= 2>/dev/null | awk '{ print $1 }' > "$WORK/own"
    { ps -ww -eo pid=,ppid=,pgid=,etime=,lstart=,args= || ps -eo pid=,ppid=,pgid=,etime=,lstart=,args=; } 2>/dev/null | awk -v commfile="$WORK/comms" '
      BEGIN {
        while ((getline line < commfile) > 0) { i = index(line, "|"); comm[substr(line, 1, i - 1)] = substr(line, i + 1) }
      }
      {
        e = $4; gsub(/-/, ":", e)
        n = split(e, f, ":")
        if (n == 4)      s = f[1] * 86400 + f[2] * 3600 + f[3] * 60 + f[4]
        else if (n == 3) s = f[1] * 3600 + f[2] * 60 + f[3]
        else             s = f[1] * 60 + f[2]
        born = $5 "_" $6 "_" $7 "_" $8 "_" $9
        cmd = ""
        for (i = 10; i <= NF; i++) cmd = cmd (i > 10 ? " " : "") $i
        printf "%s|%s|%s|%s|%s|%s|%s\n", $1, $2, $3, comm[$1], s, born, cmd
      }' > "$TABLE"
else
    echo "orphan-census: no ps on this host — cannot enumerate processes" >&2
    exit 2
fi

[ -s "$TABLE" ] || { echo "orphan-census: process table came back empty" >&2; exit 2; }

awk -F'|' -v min_age="$MIN_AGE" -v root1="$HIM_ROOT" -v ownfile="$WORK/own" -v claude_re="$CLAUDE_ARGS_RE" -v native_re="$CLAUDE_NATIVE_RE" '
  function isclaude(q) {
    if (comm[q] == "claude" || args[q] ~ native_re || index(args[q], "@anthropic-ai/claude-")) return 1
    return ((comm[q] == "node" || comm[q] == "nodejs") && args[q] ~ claude_re)
  }
  function ancestor_claude(q,   hop) {
    for (hop = 0; hop < 8; hop++) {
      if (q + 0 <= 1 || !(q in pid)) return 0
      if (isclaude(q)) return 1
      q = ppid_of[q]
    }
    return 0
  }
  function runctx(b,   t, prev) {
    if (b == "") return 1
    if (b !~ minusc && b ~ argv0only) return 1
    t = b
    sub("[ \042\047]+$", "", t)
    prev = t
    if (match(t, /[^ ]*$/)) prev = substr(t, 1, RSTART - 1)
    sub("[ \042\047]+$", "", prev)
    if (prev == "") return 1
    return (substr(prev, length(prev), 1) ~ "[;&|`(]")
  }

  function claimed(s, root,   off, p, rest, before, after, seg, q, tail, sfx) {
    if (root == "") return 0
    off = 0
    p = index(substr(s, off + 1), root)
    while (p > 0) {
      p += off
      rest = substr(s, p + length(root))
      before = substr(s, 1, p - 1)
      after = substr(rest, 1, 1)
      off = p
      p = index(substr(s, off + 1), root)
      if (off > 1 && substr(s, off - 1, 1) ~ "[A-Za-z0-9_./-]") continue
      if (after ~ "[A-Za-z0-9_.-]") continue
      if (after == "/" && (before == "" || (before ~ runpfx && runctx(before)))) {
        tail = substr(rest, 2)
        if (match(tail, relroot) && substr(tail, RSTART, RLENGTH) !~ dotdot) {
          hit = substr(tail, RSTART, RLENGTH); return 1
        }
      }
      if (before ~ cdpfx) {
        seg = rest
        if (substr(seg, 1, 1) != " " && substr(seg, 1, 1) != "\"") {
          q = match(seg, "[ \"]")
          sfx = (q > 0) ? substr(seg, 1, q - 1) : seg
          seg = (q > 0) ? substr(seg, q) : ""
          if (sfx ~ dotdot) seg = ""
        }
        q = match(seg, cdnext)
        if (q > 0) seg = substr(seg, 1, q - 1)
        if (match(seg, relcwd)) { hit = substr(seg, RSTART, RLENGTH); return 1 }
      }
    }
    return 0
  }
  { pid[$1] = 1; ppid_of[$1] = $2; comm[$1] = $4; rec[NR] = $0; a = $0; for (k = 0; k < 6; k++) sub(/^[^|]*\|/, "", a); args[$1] = a }
  END {
    watcher = "/check-ci\\.sh|/merge-on-green\\.sh|/merge-public-on-green\\.sh"
    script = "([^ ]*/)?(test-[^ ]*|probe-[^ ]*|quiet-run|critic-panel|run-shell-tests|dispatch-lane|check-ci|merge-on-green|merge-public-on-green)\\.sh([^A-Za-z0-9_.-]|$)"
    relroot = "^(\\.claude/worktrees/[^ /]+/)?scripts/" script
    interp = "(bash|sh|dash|zsh|ksh)[\"]?( +-[^ \"]*( +[A-Za-z][A-Za-z0-9_-]*)?)* +[\"]?"
    runpfx = "(^|[^A-Za-z0-9_-])" interp "$"
    relcwd = "^[^A-Za-z0-9_./-]*" interp "(\\./)?scripts/" script
    argv0 = "^\"([^\"]*/)?(bash|sh|dash|zsh|ksh)\"( |$)|^([^ \"]*/)?(bash|sh|dash|zsh|ksh)( |$)"
    argv0only = "^(\"([^\"]*/)?(bash|sh|dash|zsh|ksh)\"|([^ \"]*/)?(bash|sh|dash|zsh|ksh))( +-[^ \"]*( +[A-Za-z][A-Za-z0-9_-]*)?)* +[\"]?$"
    minusc = "(^|[^A-Za-z0-9_-])-[A-Za-z]*c[A-Za-z]*( |$)"
    cdpfx = "(^|[^A-Za-z0-9_.-])cd +[^A-Za-z0-9_/.-]?$"
    cdnext = "(^|[^A-Za-z0-9_.-])cd +"
    dotdot = "(^|/)\\.\\.(/|$)"
    snap = "/shell-snapshots/snapshot-(bash|zsh|sh)-([0-9]+-)?[A-Za-z0-9]+[.]sh([^A-Za-z0-9_.-]|$)"
    allown = 1
    if ((getline line < ownfile) >= 0) {
      allown = 0
      do { own[line] = 1 } while ((getline line < ownfile) > 0)
    }
    for (i = 1; i <= NR; i++) {
      n = split(rec[i], f, "|")
      wcmd = f[7]
      for (j = 8; j <= n; j++) wcmd = wcmd "|" f[j]
      if (wcmd ~ watcher) pg_has_watcher[f[3]] = 1
    }
    for (i = 1; i <= NR; i++) {
      n = split(rec[i], f, "|")
      p = f[1]; pp = f[2]; pg = f[3]; age = f[5]; born = f[6]
      cmd = f[7]
      for (j = 8; j <= n; j++) cmd = cmd "|" f[j]
      key = cmd
      if (cmd ~ snap && cmd ~ argv0 && p == pg && !ancestor_claude(pp) && (allown || (p in own))) {
        if (age + 0 < min_age) { young++; continue }
        if (cmd ~ watcher || (p in pg_has_watcher)) { kind = "WATCHER"; watchers++ }
        else { kind = "SESSION"; sessions++ }
        tail = cmd
        if (length(tail) > 110) tail = "..." substr(tail, length(tail) - 106)
        printf "  %-8s %-8s %-7s %-8s %-15s %s\n", p, pp, age "s", kind, born, tail
        continue
      }
      head = key
      if (substr(head, 1, 1) == "\"") head = substr(head, 2)
      if (key !~ argv0 \
          && substr(head, 1, length(root1)) != root1) continue
      hit = ""
      if (!claimed(key, root1)) continue
      if ((pp in pid) && pp + 0 > 1) continue
      if (age + 0 < min_age) { young++; continue }
      if (hit ~ watcher) { kind = "WATCHER"; watchers++ }
      else { kind = "ORPHAN"; orphans++ }
      tail = cmd
      if (length(tail) > 110) tail = "..." substr(tail, length(tail) - 106)
      printf "  %-8s %-8s %-7s %-8s %-15s %s\n", p, pp, age "s", kind, born, tail
    }
    printf "SUMMARY orphans=%d watchers=%d sessions=%d young-skipped=%d scanned=%d\n", \
      orphans + 0, watchers + 0, sessions + 0, young + 0, NR
  }
' "$TABLE" > "$WORK/report"

echo "orphan-census: min-age=${MIN_AGE_MIN}m  source=$([ -n "${ORPHAN_CENSUS_INPUT:-}" ] && echo fixture || echo live)"
printf '  %-8s %-8s %-7s %-8s %-15s %s\n' PID PPID AGE KIND STARTED CMDLINE
cat "$WORK/report"

if [ -z "${ORPHAN_CENSUS_INPUT:-}" ] && [ -d /proc/self ]; then
    awk '$4 == "SESSION" { print $1 }' "$WORK/report" | while read -r p; do
        [ -r "/proc/$p/cgroup" ] || continue
        scope=$(sed -n 's#^0::.*/##p' "/proc/$p/cgroup" | head -n 1)
        [ -n "$scope" ] && echo "  INFO session $p cgroup=$scope"
    done
    croot="${ORPHAN_CENSUS_CGROUP_ROOT:-/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service}"
    if [ -d "$croot" ]; then
        find "$croot" -maxdepth 6 -type d \( -name 't3code-claude-*.scope' -o -name 'himmel-fleet-*.scope' \) 2>/dev/null \
            | while read -r d; do
                [ -r "$d/cgroup.procs" ] || continue
                procs=$(cat "$d/cgroup.procs")
                [ -n "$procs" ] || continue
                live=0
                for q in $procs; do
                    [ -r "/proc/$q/comm" ] || continue
                    qargs=$(tr '\0' ' ' < "/proc/$q/cmdline") || continue
                    is_claude "$(cat "/proc/$q/comm")" "$qargs" && live=1
                done
                [ "$live" -eq 0 ] && echo "  INFO dead-owner scope ${d##*/} procs=$(echo "$procs" | wc -l | tr -d ' ') (no claude process inside)"
            done
    fi
fi

awk '$4 == "ORPHAN" || $4 == "SESSION" { print $4 "|" $1 "|" $5 }' "$WORK/report" > "$WORK/reapable"

read_only_notice() {
    if [ -s "$WORK/reapable" ]; then
        echo "orphan-census: read-only — re-run with --reap (in YOUR terminal, not a Claude session) to terminate the ORPHAN and SESSION rows"
    fi
}

if [ -n "${ORPHAN_CENSUS_INPUT:-}" ]; then
    read_only_notice
    exit 0
fi

SEL="$WORK/selection"
META="$WORK/selmeta"
STOPPED="$WORK/stopped"
: > "$SEL"; : > "$META"; : > "$STOPPED"

warn() { echo "orphan-census: WARN $1 — not signalling" >&2; }
refuse() { echo "orphan-census: $1 — signalling nothing" >&2; exit 2; }
start_of() { ps -o lstart= -p "$1" 2>/dev/null | tr -s '[:space:]' '_' | sed 's/^_//; s/_$//'; }
field_of() { ps -o "$1=" -p "$2" 2>/dev/null | tr -d '[:space:]'; }
selected() { wc -l < "$SEL" | tr -d ' '; }

group_members() {
    { ps -ww -eo pid=,ppid=,pgid=,uid=,stat=,args= || ps -eo pid=,ppid=,pgid=,uid=,stat=,args=; } 2>/dev/null \
        | awk -v g="$1" '$3 == g && $5 !~ /^Z/'
}

group_refusal() {
    local members
    members=$(cat)
    if grep -Eq '/check-ci\.sh|/merge-on-green\.sh|/merge-public-on-green\.sh' <<< "$members"; then
        echo "watcher in group $1"
        return
    fi
    awk -v l="$1" -v u="$(id -u)" '
      NF { parent[$1] = $2; if ($4 != u) foreign = $1 }
      END {
        if (foreign != "") { print "member " foreign " of group " l " is not owned by you"; exit }
        for (p in parent) {
          q = p
          for (h = 0; h < 64 && q != l && (q in parent); h++) q = parent[q]
          if (q != l) { print "member " p " of group " l " is not a descendant of the leader"; exit }
        }
      }' <<< "$members"
}

select_add() {
    local pid="$1" ppid pgid uid born comm exe
    grep -q "^$pid " "$SEL" && return 0
    ppid=$(field_of ppid "$pid"); pgid=$(field_of pgid "$pid"); uid=$(field_of uid "$pid")
    born=$(start_of "$pid")
    comm=$(ps -o comm= -p "$pid" | sed 's#.*/##; s/^ *//; s/ *$//; s/ /_/g')
    if [ -e /proc/self/exe ]; then
        exe=$(readlink "/proc/$pid/exe")
    else
        exe=$(ps -o comm= -p "$pid" | sed 's/^ *//; s/ *$//')
    fi
    [ -n "$ppid" ] && [ -n "$pgid" ] && [ -n "$uid" ] && [ -n "$born" ] && [ -n "$comm" ] || return 0
    kill -0 "$pid" 2>/dev/null || return 0
    printf '%s %s %s %s %s %s %s\n' "$pid" "$ppid" "$pgid" "$uid" "$born" "$comm" "$exe" >> "$SEL"
    printf '%s %s %s\n' "$pid" "$2" "$3" >> "$META"
}

while IFS='|' read -r kind p born; do
    case "$p" in ''|*[!0-9]*) continue ;; esac

    now=$(start_of "$p")
    if [ -z "$now" ]; then warn "$p is gone"; continue; fi
    if [ "$now" != "$born" ]; then warn "$p was recycled (started $now, census saw $born)"; continue; fi
    puid=$(field_of uid "$p")
    if [ "$puid" != "$(id -u)" ]; then warn "$p recycled/not owned — uid is ${puid:-?}, not $(id -u)"; continue; fi
    ppnow=$(field_of ppid "$p")

    if [ "$kind" = SESSION ]; then
        pg=$(field_of pgid "$p")
        if [ "$pg" != "$p" ]; then warn "$p recycled — pgid is ${pg:-?}, not the pid"; continue; fi
        case "$ppnow" in ''|*[!0-9]*) warn "$p parent unreadable"; continue ;; esac
        if has_claude_ancestor "$ppnow"; then warn "$p recycled — an ancestor is now a live claude"; continue; fi
        members=$(group_members "$p")
        if [ -z "$members" ]; then warn "$p group members unreadable"; continue; fi
        why=$(group_refusal "$p" <<< "$members")
        if [ -n "$why" ]; then warn "$p $why"; continue; fi
        while read -r m _; do select_add "$m" SESSION "$p"; done <<< "$members"
    else
        case "$ppnow" in ''|*[!0-9]*) warn "$p parent unreadable"; continue ;; esac
        if [ "$ppnow" -gt 1 ] && [ -n "$(field_of pid "$ppnow")" ]; then warn "$p parent $ppnow is alive"; continue; fi
        select_add "$p" ORPHAN "$p"
    fi
done < "$WORK/reapable"

SELF_CHAIN=" "
q=$$
while [ "${q:-0}" -gt 1 ]; do
    SELF_CHAIN="$SELF_CHAIN$q "
    q=$(field_of ppid "$q")
    case "$q" in ''|*[!0-9]*) break ;; esac
done
SELF_SID=$(field_of sid $$)

floor_reason() {
    if [ "$1" -le 1 ]; then echo "pid 1 or below"; return; fi
    case "$SELF_CHAIN" in *" $1 "*) echo "the census itself or an ancestor"; return ;; esac
    if [ "$1" = "$SELF_SID" ]; then echo "this session's leader"; return; fi
    case "$2" in systemd|sshd|sshd-session|launchd) echo "system process $2"; return ;; esac
    case "$3" in
        '') echo "exe unreadable"; return ;;
        /System/*|/usr/libexec/*|/usr/sbin/*|/sbin/*|/Library/Apple/*) echo "system exe"; return ;;
    esac
    if command -v launchctl >/dev/null 2>&1 \
        && launchctl list | awk -v p="$1" '$1 == p && $3 ~ /^com\.apple\./ { f = 1 } END { exit !f }'; then
        echo "com.apple launchd job"
    fi
}

check_selection() {
    local pid comm exe why n floors=0
    while read -r pid _ _ _ _ comm exe; do
        why=$(floor_reason "$pid" "$comm" "$exe")
        [ -z "$why" ] || { echo "orphan-census: FLOOR $pid ($comm $exe): $why" >&2; floors=1; }
    done < "$SEL"
    [ "$REAP" -eq 1 ] || return 0
    [ "$floors" -eq 0 ] || refuse "a floor process is in the selection"
    n=$(selected)
    [ -z "$EXPECT" ] || [ "$n" -eq "$EXPECT" ] || refuse "selected $n, expected $EXPECT"
    [ -z "$CAP" ] || [ "$n" -le "$CAP" ] || refuse "selected $n exceeds the cap of $CAP"
}

write_selection() {
    { mkdir -p "$RUN_DIR" && cp "$SEL" "$RUN_DIR/reap-selection.txt"; } \
        || refuse "cannot write $RUN_DIR/reap-selection.txt"
}

echo "orphan-census: selection (pid ppid pgid uid start comm exe)"
cat "$SEL"
echo "selected=$(selected)"
if [ "$REAP" -eq 1 ] && [ -z "$RUN_DIR" ]; then
    RUN_DIR="${HOME:?}/.himmel/orphan-census/run-$(date -u +%Y%m%dT%H%M%SZ)-$$"
fi
if [ -n "$RUN_DIR" ]; then
    write_selection
    echo "orphan-census: selection written to $RUN_DIR/reap-selection.txt"
fi
check_selection

if [ "$REAP" -ne 1 ]; then
    read_only_notice
    exit 0
fi

resume() {
    local s
    while read -r s; do kill -CONT "$s" 2>/dev/null; done < "$STOPPED"
}
trap 'resume; rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

round=1
while :; do
    while read -r pid _ _ _ born _; do
        grep -qx "$pid" "$STOPPED" && continue
        [ "$(start_of "$pid")" = "$born" ] || continue
        kill -STOP "$pid" 2>/dev/null && echo "$pid" >> "$STOPPED"
    done < "$SEL"
    before=$(selected)
    awk '$2 == "SESSION" { print $3 }' "$META" | sort -u > "$WORK/leaders"
    while read -r leader; do
        members=$(group_members "$leader")
        why=$(group_refusal "$leader" <<< "$members")
        [ -z "$why" ] || refuse "$why"
        while read -r m _; do
            [ -z "$m" ] || select_add "$m" SESSION "$leader"
        done <<< "$members"
    done < "$WORK/leaders"
    [ "$(selected)" -ne "$before" ] || break
    [ "$round" -lt 3 ] || refuse "new group members after 3 stop rounds"
    round=$((round + 1))
done
write_selection
check_selection

: > "$WORK/signalled"
while read -r pid kind leader; do
    born=$(awk -v p="$pid" '$1 == p { print $5; exit }' "$SEL")
    if [ "$(start_of "$pid")" != "$born" ]; then warn "$pid is gone or recycled"; continue; fi
    if [ "$kind" = SESSION ] && [ "$(field_of pgid "$pid")" != "$leader" ]; then warn "$pid left group $leader"; continue; fi
    if kill -TERM "$pid" 2>/dev/null; then echo "$kind $leader" >> "$WORK/signalled"; else warn "$pid kill failed"; fi
done < "$META"
resume
sort "$WORK/signalled" | uniq -c | while read -r n kind leader; do
    if [ "$kind" = SESSION ]; then
        echo "orphan-census: signalled group $leader ($n processes)"
    else
        echo "orphan-census: signalled $leader"
    fi
done
exit 0
