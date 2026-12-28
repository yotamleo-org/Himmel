#!/usr/bin/env bash
# evidence: with no /proc (PROC_QUERY_PORTABLE=1, a ps that lists one pid), pid_proven_by_id proves a pid whose recorded procStart equals proc-query's start time and refuses a recycled pid, so session-pid.sh runs on stock macOS.
# verify: fix
# not-shown: a real macOS host, and the start-time format the claude CLI itself records on macOS
# mutate: scripts/handover/chief-kit/session-pid.sh:29
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
lib="$PWD/scripts/handover/chief-kit/session-pid.sh"
[ -f "$lib" ] || fail 'session-pid.sh absent'

w="$(mktemp -d "${TMPDIR:?}/ev-sessionpid.XXXXXX")" || fail 'no scratch directory' # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir "$w/bin" "$w/sessions" || fail 'no scratch directory'
cat > "$w/bin/ps" <<'PS'
#!/bin/bash
case "$*" in
    *"-p 4242"*|*"-p 4243"*) case "$*" in *state=*) echo S ;; *lstart=*) echo "Mon Dec 16 10:00:00 2026" ;; esac ;;
    *) exit 1 ;;
esac
PS
chmod +x "$w/bin/ps"
sid=4670c3a0-0000-4000-8000-000000000001
printf '{"sessionId":"%s","procStart":"Mon_Dec_16_10:00:00_2026"}\n' "$sid" > "$w/sessions/4242.json"
printf '{"sessionId":"%s","procStart":"Mon_Dec_16_09:00:00_2026"}\n' "$sid" > "$w/sessions/4243.json"
echo "1. PROC_QUERY_PORTABLE=1: no /proc, ps lists pids 4242 and 4243"

prove() {
    ( export PROC_QUERY_PORTABLE=1 PATH="$w/bin:$PATH"; unset CLAUDE_SESSIONS_PROC
      # shellcheck disable=SC1090
      . "$lib" || exit 99
      pid_proven_by_id "$1" "$sid" "$w" )
}
prove 4242; rc=$?
echo "2. pid_proven_by_id 4242 (procStart matches the ps start) -> exit $rc"
[ "$rc" -eq 0 ] || fail 'a live pid with a matching start was not proven'
prove 4243; rc=$?
echo "3. pid_proven_by_id 4243 (recorded procStart differs, a recycled pid) -> exit $rc"
[ "$rc" -eq 1 ] || fail 'a recycled pid was proven'
echo "EVIDENCE-CLAIM holds"
