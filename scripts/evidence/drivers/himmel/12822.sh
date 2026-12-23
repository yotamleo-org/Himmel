#!/usr/bin/env bash
# evidence: himmel-doctor's C56 check gives up on a hung qmd status after HIMMEL_DOCTOR_QMD_TIMEOUT, reports a WARN and leaves no qmd child process behind, on both the status-command seam and the qmd_cmd path.
# not-shown: a real locked qmd index, the 15 s default, and macOS
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-12822.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/bin" "$w/home" "$w/claude" || { echo "EVIDENCE-CLAIM fails: setup"; exit 1; }
: > "$w/index.sqlite"
printf '#!/bin/sh\nsleep 30 &\necho $! > "%s"\nwait\n' "$w/hung.pid" > "$w/bin/qmd"
chmod +x "$w/bin/qmd"

bad=""
for path in seam qmd_cmd; do
    seam=""
    [ "$path" = seam ] && seam="$w/bin/qmd"
    rm -f "$w/hung.pid"
    echo "qmd status hangs; doctor runs --only C56 with a 2 s bound ($path path)"
    start=$SECONDS
    out="$(PATH="$w/bin:$PATH" BUN_INSTALL="$w/nobun" HIMMEL_DOCTOR_QMD_INDEX="$w/index.sqlite" \
        HIMMEL_DOCTOR_QMD_STATUS="$seam" HIMMEL_DOCTOR_QMD_TIMEOUT=2 CLAUDE_DIR="$w/claude" HOME="$w/home" \
        timeout -k 2 12 bash scripts/himmel-doctor.sh --only C56 --no-color 2>&1)"
    rc=$?
    took=$((SECONDS - start))
    pid="$(cat "$w/hung.pid" 2>/dev/null)"
    [ -n "$pid" ] || bad="$bad $path-never-started"
    if [ "$rc" -eq 124 ]; then
        echo "   doctor was still waiting after 12 s and was stopped by the driver"
    fi
    if [ "$took" -lt 12 ] && grep -q 'WARN C56-qmd-orphans' <<< "$out" && grep -qF 'qmd status did not answer within 2s' <<< "$out"; then
        echo "   WARN: qmd status did not answer within 2s"
    else
        echo "   no timeout WARN"
        bad="$bad $path-no-warn"
    fi
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
        echo "   the qmd child process is still alive"
        kill "$pid" 2>/dev/null
        bad="$bad $path-child-alive"
    elif [ -n "$pid" ]; then
        echo "   no qmd child process left"
    fi
done

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
