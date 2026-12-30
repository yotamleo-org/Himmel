#!/usr/bin/env bash
# Promise: tmp-reap --max-reap stops scanning once the budget is spent (no per-entry forks past it),
# never reaps a top-level session.t3-* dir, keeps session dirs a live process, systemd unit, cadence
# script or LaunchAgent still names, reaps unreferenced dead ones whole, and runs no heredoc per entry.
# shellcheck disable=SC2015
set -uo pipefail

[ -r /proc/self/stat ] || { echo "SKIP - no /proc on this host"; exit 0; }

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${TMP_REAP_UNDER_TEST:-$HERE/tmp-reap.sh}"
T="$(mktemp -d "${TMPDIR:?}/tmp-reap-budget.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)" || exit 1
D_PIDS=""
# shellcheck disable=SC2154
trap 'for p in $D_PIDS; do kill "$p" 2>/dev/null; done; rm -rf "$T"' EXIT
fails=0
check()  { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
exists() { [ -e "$2" ] && echo "ok - $1" || { echo "FAIL - $1: $2 missing"; fails=$((fails+1)); }; }
absent() { [ ! -e "$2" ] && echo "ok - $1" || { echo "FAIL - $1: $2 still exists"; fails=$((fails+1)); }; }

DK="$T/disk"
H="$T/home"
export HIMMEL_TMP_ROOT="$DK"
export TMP_REAP_TMP_ROOT="$T/tmp" TMP_REAP_ARCHIVE_ROOT="$T/archive" TMP_REAP_SESSIONS_DIR="$T/sessions"
export TMP_REAP_STATUS_FILE="$T/state/last.json" TMP_REAP_T3_BIN="$T/no-t3" TMP_REAP_REPO="$T/repo"
git init -q "$T/repo" || exit 1
export XDG_CONFIG_HOME="$T/noxdg" TMP_REAP_HOME="$H" TMP_REAP_CRONTAB="$T/no-crontab" TMP_REAP_ATQ="$T/no-atq"
mkdir -p "$T/tmp" "$T/sessions" "$DK" "$H/.config/systemd/user" "$H/.claude/pipeline-cadence" "$H/Library/LaunchAgents"
OLD=200001010000
old() { find "$@" -exec touch -t "$OLD" {} + ; }
reap() { bash "$SCRIPT" --apply "$@" 2>&1; }

echo "== budget stops early =="
mkdir "$DK"/session.b{0..499}
old "$DK"
SHIM="$T/shim"; mkdir -p "$SHIM"; : > "$T/calls"
for c in find stat du rm rmdir; do
    real="$(command -v "$c")"
    printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$c" "$T/calls" "$real" > "$SHIM/$c"; chmod 755 "$SHIM/$c"
done
PATH="$SHIM:$PATH" reap --max-reap 10 >/dev/null
check "the capped run exits 0" "$?" 0
check "exactly 10 session dirs reaped" "$(find "$DK" -maxdepth 1 -name 'session.b*' | wc -l | tr -d ' ')" 490
check "the rest are reported remaining" "$(jq -r '.remaining > 0' "$TMP_REAP_STATUS_FILE")" true
n="$(grep -vc '^stat$' "$T/calls")"
check "forks stay bounded by the budget, not the entry count (got $n)" "$([ "$n" -lt 100 ] && echo yes)" yes
[ "$n" -lt 100 ] || sort "$T/calls" | uniq -c
rm -rf "$DK"/session.b*

echo "== one run: t3 dirs, referenced dirs, live dirs, dead dirs =="
mkdir -p "$DK/session.t3-claudeAgent/stale" "$DK/session.t3-claudeAgent/fresh"
printf 'x\n' > "$DK/session.t3-claudeAgent/stale/f"; printf 'x\n' > "$DK/session.t3-claudeAgent/fresh/f"
for n in live unit cadence agent dead; do mkdir -p "$DK/session.$n/sub"; printf 'x\n' > "$DK/session.$n/sub/f"; done
printf '[Service]\nEnvironment=TMPDIR=%s/session.unit\n' "$DK" > "$H/.config/systemd/user/himmel-x.service"
printf '#!/bin/sh\nTMPDIR=%s/session.cadence claude\n' "$DK" > "$H/.claude/pipeline-cadence/daily.sh"
printf '<string>TMPDIR=%s/session.agent</string>\n' "$DK" > "$H/Library/LaunchAgents/x.plist"
mkdir -p "$DK/session.kid/named" "$DK/session.kid/other"
printf 'x\n' > "$DK/session.kid/named/f"; printf 'x\n' > "$DK/session.kid/other/f"
printf '[Service]\nWorkingDirectory=%s/session.kid/named\n' "$DK" > "$H/.config/systemd/user/himmel-kid.service"
old "$DK"
touch "$DK/session.t3-claudeAgent/fresh/f"
( cd "$DK/session.live/sub" && exec sleep 3600 ) & D_PIDS="$D_PIDS $!"
sleep 0.3
reap >/dev/null
check "the full run exits 0" "$?" 0
exists "idle session.t3-claudeAgent survives" "$DK/session.t3-claudeAgent"
absent "its stale unused child is reaped" "$DK/session.t3-claudeAgent/stale"
exists "its fresh child is kept" "$DK/session.t3-claudeAgent/fresh"
exists "a dir a live process sits in survives" "$DK/session.live"
exists "a dir a systemd user unit names survives" "$DK/session.unit"
exists "a dir a cadence runner names survives" "$DK/session.cadence"
exists "a dir a LaunchAgent plist names survives" "$DK/session.agent"
absent "a dead unreferenced dir is reaped whole" "$DK/session.dead"
exists "a stale child a unit names survives" "$DK/session.kid/named"
absent "an unnamed stale child of the same dir is reaped" "$DK/session.kid/other"
exists "the stale child of a dir a unit names survives" "$DK/session.unit/sub"

echo "== a unit that spells its dir with %h names it =="
mkdir -p "$DK/session.hh/sub" "$T/.config/systemd/user"
printf 'x\n' > "$DK/session.hh/sub/f"
mkdir -p "$DK/session.ctl1/sub"; printf 'x\n' > "$DK/session.ctl1/sub/f"
printf '[Service]\nWorkingDirectory=%%h/disk/session.hh/.\n' > "$T/.config/systemd/user/himmel-h.service"
old "$DK"
TMP_REAP_HOME="$T" reap >/dev/null
check "the %h run exits 0" "$?" 0
absent "its unreferenced control dir is reaped, so the sweep ran" "$DK/session.ctl1"
exists "a dir a %h unit names survives" "$DK/session.hh"
exists "its stale child survives" "$DK/session.hh/sub"

echo "== a unit under XDG_CONFIG_HOME names its dir =="
mkdir -p "$DK/session.xdg/sub" "$T/xdg/systemd/user"
printf 'x\n' > "$DK/session.xdg/sub/f"
printf '[Service]\nWorkingDirectory=%s/session.xdg\n' "$DK" > "$T/xdg/systemd/user/himmel-x2.service"
old "$DK"
mkdir -p "$DK/session.share/sub" "$H/.local/share/systemd/user"
printf 'x\n' > "$DK/session.share/sub/f"
mkdir -p "$DK/session.ctl2/sub"; printf 'x\n' > "$DK/session.ctl2/sub/f"
printf '[Service]\nWorkingDirectory=%s/session.share\n' "$DK" > "$H/.local/share/systemd/user/himmel-s.service"
old "$DK"
XDG_CONFIG_HOME="$T/xdg" reap >/dev/null
check "the XDG run exits 0" "$?" 0
absent "its unreferenced control dir is reaped, so the sweep ran" "$DK/session.ctl2"
exists "a dir a unit under XDG_CONFIG_HOME names survives" "$DK/session.xdg/sub"
exists "a dir a unit under .local/share/systemd/user names survives" "$DK/session.share/sub"

echo "== a unit under XDG_DATA_HOME names its dir =="
mkdir -p "$DK/session.xdgd/sub" "$DK/session.xdgd2/sub" "$DK/session.ctl3/sub" "$T/xdgdata/systemd/user/himmel-d.service.d"
for n in xdgd xdgd2 ctl3; do printf 'x\n' > "$DK/session.$n/sub/f"; done
printf '[Service]\nWorkingDirectory=%s/session.xdgd\n' "$DK" > "$T/xdgdata/systemd/user/himmel-d.service"
printf '[Service]\nEnvironment=TMPDIR=%s/session.xdgd2\n' "$DK" > "$T/xdgdata/systemd/user/himmel-d.service.d/10-tmp.conf"
old "$DK"
XDG_DATA_HOME="$T/xdgdata" reap >/dev/null
check "the XDG_DATA_HOME run exits 0" "$?" 0
absent "its unreferenced control dir is reaped, so the sweep ran" "$DK/session.ctl3"
exists "a dir a .service under XDG_DATA_HOME names survives" "$DK/session.xdgd/sub"
exists "a dir a drop-in under XDG_DATA_HOME names survives" "$DK/session.xdgd2/sub"

echo "== a .local/share drop-in is read when XDG_DATA_HOME points elsewhere or equals it =="
mkdir -p "$DK/session.dd/sub" "$DK/session.ctl4/sub" "$H/.local/share/systemd/user/himmel-s.service.d"
for n in dd ctl4; do printf 'x\n' > "$DK/session.$n/sub/f"; done
printf '[Service]\nEnvironment=TMPDIR=%s/session.dd\n' "$DK" > "$H/.local/share/systemd/user/himmel-s.service.d/10-tmp.conf"
old "$DK"
XDG_DATA_HOME="$T/xdgdata" reap >/dev/null
absent "its unreferenced control dir is reaped, so the sweep ran" "$DK/session.ctl4"
exists "a .local/share drop-in survives when XDG_DATA_HOME is elsewhere" "$DK/session.dd/sub"
mkdir -p "$DK/session.ctl5/sub"; printf 'x\n' > "$DK/session.ctl5/sub/f"; old "$DK"
XDG_DATA_HOME="$H/.local/share" reap >/dev/null
check "the XDG_DATA_HOME equal to .local/share run exits 0" "$?" 0
absent "its unreferenced control dir is reaped, so the sweep ran" "$DK/session.ctl5"
exists "a .local/share drop-in survives when XDG_DATA_HOME equals it" "$DK/session.dd/sub"

echo "== a temp root reached through a symlink is swept =="
mkdir -p "$T/real-root/session.lnk"; printf 'x\n' > "$T/real-root/session.lnk/f"; old "$T/real-root"
ln -s "$T/real-root" "$T/link-root"
HIMMEL_TMP_ROOT="$T/link-root" reap >/dev/null
absent "a dead dir under a symlinked temp root is reaped" "$T/real-root/session.lnk"

echo "== an unreadable at queue does not freeze run dirs =="
printf '#!/bin/sh\nexit 1\n' > "$T/bad-atq"; chmod 755 "$T/bad-atq"
mkdir -p "$DK/run.stale" "$DK/run.new"; printf 'x\n' > "$DK/run.stale/f"; printf 'x\n' > "$DK/run.new/f"
old "$DK/run.stale"
TMP_REAP_ATQ="$T/bad-atq" reap >/dev/null
absent "a stale run dir is reaped though the at queue cannot be read" "$DK/run.stale"
exists "a fresh run dir is kept" "$DK/run.new"

echo "== leftover state files =="
S="$T/shome/.himmel/state"; mkdir -p "$S/sub.cache"
printf '999999999\n' > "$S/gone.lock"; printf '%s\n' "$$" > "$S/live.lock"; : > "$S/empty.lock"
printf 'x\n' > "$S/old.tmp"; printf 'x\n' > "$S/old.cache"; printf 'x\n' > "$S/old.jsonl"; printf 'x\n' > "$S/old.log"
printf 'x\n' > "$T/linked"; ln -s "$T/linked" "$S/link.cache"
old "$S" "$T/linked"
printf 'x\n' > "$S/new.tmp"; printf 'x\n' > "$S/new.cache"; printf '999999999\n' > "$S/new.lock"
HOME="$T/shome" bash "$SCRIPT" >/dev/null 2>&1
exists "a dry run keeps an old temp file" "$S/old.tmp"
HOME="$T/shome" reap >/dev/null
for n in gone.lock old.tmp; do absent "$n is removed" "$S/$n"; done
for n in live.lock empty.lock old.cache old.jsonl old.log link.cache sub.cache new.tmp new.cache new.lock; do exists "$n stays" "$S/$n"; done
exists "the target of a link stays" "$T/linked"
printf 'x\n' > "$S/capped.tmp"; old "$S/capped.tmp"
HOME="$T/shome" reap --max-reap 0 >/dev/null
exists "a run capped at zero removes no state file" "$S/capped.tmp"

echo "== no heredoc in the per-entry path =="
body="$(awk '/^(in_use|env_named|disk_entry|disk_family_entry|disk_named|disk_in_use|disk_sweep)\(\) \{/ {p=1} p {print} /^}/ {p=0}' "$SCRIPT")"
check "hot-path functions found" "$([ -n "$body" ] && echo yes)" yes
case "$body" in *"<<"*) check "the per-entry functions hold no heredoc" heredoc none ;; *) check "the per-entry functions hold no heredoc" none none ;; esac

[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
