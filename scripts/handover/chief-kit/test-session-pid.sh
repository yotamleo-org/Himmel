#!/usr/bin/env bash
# Promise: a pid is proven by its session record without /proc only when its ps start time matches the recorded one.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fail=$((fail + 1)); fi; }

# shellcheck source=../../lib/himmel-tmp.sh
. "$HERE/../../lib/himmel-tmp.sh"
root=$(himmel_tmp_root) && mkdir -p "$root" || exit 1
tmp=$(mktemp -d "$root/test-session-pid.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
SID=4670c3a0-0000-4000-8000-000000000001
mkdir -p "$tmp/bin" "$tmp/sessions" "$tmp/proc/4242"

cat > "$tmp/bin/ps" <<'PS'
#!/bin/bash
case "$*" in
    *"-p 4242"*|*"-p 4243"*) case "$*" in *state=*) echo S ;; *lstart=*) echo "Mon Dec 16 10:00:00 2026" ;; esac ;;
    *"-p 4245"*) case "$*" in *state=*) echo S ;; *lstart=*) echo "Mon Dec  7 10:00:00 2026" ;; esac ;;
    *) exit 1 ;;
esac
PS
chmod +x "$tmp/bin/ps"
printf '{"sessionId":"%s","procStart":"Mon Dec 16 10:00:00 2026"}\n' "$SID" > "$tmp/sessions/4242.json"
printf '{"sessionId":"%s","procStart":"Mon Dec 16 09:00:00 2026"}\n' "$SID" > "$tmp/sessions/4243.json"
printf '{"sessionId":"%s","procStart":"Mon Dec  7 10:00:00 2026"}\n' "$SID" > "$tmp/sessions/4245.json"
printf '{"sessionId":"%s","procStart":"Mon Dec 16 10:00:00 2026"}\n' "$SID" > "$tmp/sessions/4244.json"
printf '4242 (claude) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 777 0 0\n' > "$tmp/proc/4242/stat"
printf '{"sessionId":"%s","procStart":"777"}\n' "$SID" > "$tmp/sessions/s4242.json"

prove() { (
    export PROC_QUERY_PORTABLE=1 PATH="$tmp/bin:$PATH"
    unset CLAUDE_SESSIONS_PROC
    # shellcheck source=scripts/handover/chief-kit/session-pid.sh
    . "$HERE/session-pid.sh" || exit 99
    pid_proven_by_id "$@"; echo $?
) }

check "no /proc: the recorded procStart equals the ps start time -> proven" "$(prove 4242 "$SID" "$tmp")" 0
check "no /proc: a one-digit day, padded with two spaces, is proven too" "$(prove 4245 "$SID" "$tmp")" 0
check "no /proc: a recorded procStart that differs (recycled pid) -> not proven" "$(prove 4243 "$SID" "$tmp")" 1
check "no /proc: a pid ps does not list -> not proven" "$(prove 4244 "$SID" "$tmp")" 1
check "no /proc: another session id -> not proven" "$(prove 4242 "$SID-x" "$tmp")" 1

mkdir -p "$tmp/sess2" && cp "$tmp/sessions/s4242.json" "$tmp/sess2/4242.json"
seam() { (
    export CLAUDE_SESSIONS_PROC="$tmp/proc"
    # shellcheck source=scripts/handover/chief-kit/session-pid.sh
    . "$HERE/session-pid.sh" || exit 99
    pid_proven_by_id 4242 "$SID" "$tmp" "$tmp/sess2"; echo $?
) }
check "CLAUDE_SESSIONS_PROC seam: the fake stat's field 20 is the start -> proven" "$(seam)" 0

[ "$fail" -eq 0 ] || { echo "FAIL - test-session-pid.sh: $fail failure(s)"; exit 1; }
echo "ok - test-session-pid.sh"
