#!/usr/bin/env bash
# evidence: a worker's READY, FINDING or BLOCKED report counts as sent only when its result shows it was delivered; a refused bullet, a failed message, a hidden failure and a missing result keep the worker from going idle, and a delivered report still lets it wait.
# verify: fix
# mutate: scripts/hooks/guard-worker-cache-ttl.sh::if (kind[i] == "B" && r[id[i]] == "appended") c++
# not-shown: a live worker session whose hook reads its own transcript (https://docs.anthropic.com/en/docs/claude-code/hooks), and macOS
set -u

suite=scripts/hooks/test-guard-worker-cache-ttl.sh
[ -f "$suite" ] || { echo "EVIDENCE-CLAIM fails: suite-absent"; exit 1; }
w="$(mktemp -d "${TMPDIR:?}/ev-13338.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
made_git=""
trap 'rm -rf "$w" ${made_git:+"$made_git"}' EXIT
if ! git rev-parse --show-toplevel >/dev/null 2>&1; then
    [ ! -e .git ] || { echo "setup: unusable .git here"; exit 2; }
    made_git="$PWD/.git"
    git init -q . || { echo "setup: no git checkout"; exit 2; }
fi
TMPDIR="$w" bash "$suite" >"$w/out" 2>&1
rc=$?
bad=""

echo "== failed reports keep the worker from going idle"
for row in \
    "READY bullet that append-results.sh refused was not sent -> block" \
    "FINDING SendMessage that failed was not sent -> block" \
    "BLOCKED bullet that append-results.sh refused was not sent -> block" \
    "a bullet whose failure a pipe hides carries no success line -> block" \
    "a SendMessage result with success:false was not sent -> block" \
    "a bullet with no result in the transcript -> block"; do
    if grep -qxF "  ok   $row" "$w/out"; then echo "   ok: $row"; else bad="$bad failed-report"; echo "   MISSING: $row"; fi
done

echo "== delivered reports still let the worker wait"
for row in \
    "READY bullet via append-results.sh as the last act -> allow (waiting on the chief)" \
    "BLOCKED SendMessage to the chief as the last act -> allow" \
    "a refused bullet that is sent again and lands -> allow"; do
    if grep -qxF "  ok   $row" "$w/out"; then echo "   ok: $row"; else bad="$bad delivered-report"; echo "   MISSING: $row"; fi
done

echo "== whole suite exit $rc"
[ "$rc" = 0 ] || { bad="$bad suite-rc$rc"; { grep '^  FAIL ' "$w/out" || tail -n 5 "$w/out"; } | cut -c1-100; }

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
