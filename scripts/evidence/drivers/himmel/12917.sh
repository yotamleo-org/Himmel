#!/usr/bin/env bash
# evidence: tmp-reap.sh --apply --max-reap 5 over 300 idle session dirs reaps exactly 5 and stops scanning there, spending fewer than 60 find/rm/rmdir processes instead of one scan per entry.
# not-shown: the live station's 96,600-entry temp tree; this driver uses 300 empty session dirs in a scratch root
# mutate: scripts/tmp-reap.sh::disk_sweep() {::+3
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
src=scripts/tmp-reap.sh
[ -f "$src" ] || { echo "setup: $src absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-12917.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private scratch root
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/disk" "$w/tmp" "$w/sessions" "$w/shim" "$w/home"
export TMP_REAP_GO_FILE="$w/tmp-reap.go" TMP_REAP_MACHINE_ID_FILE="$w/machine-id"
echo test-machine > "$TMP_REAP_MACHINE_ID_FILE"
HIMMEL_TMP_ROOT="$w/disk" bash "$src" --allow > /dev/null || { echo "setup: --allow failed"; exit 2; }
: > "$w/calls"
i=0; while [ "$i" -lt 300 ]; do mkdir "$w/disk/session.e$i"; i=$((i+1)); done
find "$w/disk" -exec touch -t 200001010000 {} +
for c in find rm rmdir; do
    real="$(command -v "$c")" || { echo "setup: no $c"; exit 2; }
    printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$c" "$w/calls" "$real" > "$w/shim/$c"; chmod 755 "$w/shim/$c"
done

out=$(PATH="$w/shim:$PATH" HIMMEL_TMP_ROOT="$w/disk" TMP_REAP_TMP_ROOT="$w/tmp" TMP_REAP_ARCHIVE_ROOT="$w/archive" \
    TMP_REAP_SESSIONS_DIR="$w/sessions" TMP_REAP_STATUS_FILE="$w/state/last.json" TMP_REAP_HOME="$w/home" \
    TMP_REAP_T3_BIN="$w/no-t3" TMP_REAP_REPO="$w/no-repo" TMP_REAP_CRONTAB="$w/no-crontab" TMP_REAP_ATQ="$w/no-atq" \
    bash "$src" --apply --max-reap 5 2>&1)
rc=$?
echo "$out" | sed "s|$w|<scratch>|g" | tail -n 3
[ "$rc" = 0 ] || fail "tmp-reap exited $rc"
left=$(find "$w/disk" -maxdepth 1 -name 'session.e*' | wc -l | tr -d ' ')
procs=$(wc -l < "$w/calls" | tr -d ' ')
echo "  session dirs left: $left (want 295); find/rm/rmdir processes: $procs (want < 60)"
[ "$left" = 295 ] || fail "$left session dirs left, not 295: the budget of 5 was not honoured"
[ "$procs" -lt 60 ] || fail "$procs find/rm/rmdir processes: the scan kept going after the budget was spent"
echo "EVIDENCE-CLAIM holds"
