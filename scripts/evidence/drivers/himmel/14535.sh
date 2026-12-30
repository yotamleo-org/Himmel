#!/usr/bin/env bash
# verify: fix
# mutate: scripts/handover/chief-kit/orphan-loops.sh::if (name == "") name = record[$1]::if (name == "") name = ""
# evidence: A wait under a session without a -n name is listed under its thread title; a wait under no session is an orphan.
# not-shown: The browser page, the Fleet server's own classification and a live T3 Code thread.
set -uo pipefail
umask 077
exec 2>/dev/null
cd "${EVIDENCE_REPO:-.}" || exit 2
work="$(mktemp -d "${TMPDIR:?}/waits.XXXXXX")" || exit 2 # prim-ok: private recorder scratch
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/proc/102" "$work/cfg/sessions" || exit 2
printf '%s\0' claude --resume=abc > "$work/proc/102/cmdline" || exit 2
printf '{"pid":102,"name":"Fix the fleet page"}' > "$work/cfg/sessions/102.json" || exit 2
printf '#!/bin/sh\necho 102\n' > "$work/bin/pgrep" || exit 2
cat > "$work/bin/ps" <<'PS' || exit 2
#!/bin/sh
cat "$PS_FIXTURE"
PS
chmod +x "$work/bin/pgrep" "$work/bin/ps" || exit 2
cat > "$work/ps.txt" <<'FIX' || exit 2
  102     1    05:00:00 claude --resume=abc
  401   102    01:00:00 bash -c source /u/.claude/shell-snapshots/snapshot-bash-1.sh && eval 'sleep 99999'
  403     1    01:00:00 bash -c source /u/.claude/shell-snapshots/snapshot-bash-3.sh && eval 'sleep 99999'
FIX
out="$(PATH="$work/bin:$PATH" PS_FIXTURE="$work/ps.txt" CLAUDE_SESSIONS_PROC="$work/proc" \
  CLAUDE_CONFIG_DIR="$work/cfg" REPO="$PWD" bash scripts/handover/chief-kit/orphan-loops.sh --list)" || exit 2
printf '%s\n' "$out"
case "$out" in *'pid=403 owner=orphan age=60m'*) ;; *) exit 2 ;; esac
case "$out" in
  *'pid=401 owner=Fix_the_fleet_page age=60m'*) echo 'EVIDENCE-CLAIM holds' ;;
  *) echo 'EVIDENCE-CLAIM fails: the wait is not listed under its thread title'; exit 1 ;;
esac
