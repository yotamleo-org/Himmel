#!/usr/bin/env bash
# evidence: a worker's headed child does not inherit its parent worker's context guard mode, while a chief's launch and an explicit --context-guard still reach the child.
# mutate: scripts/handover/chief-kit/headed-arm-worker.sh::[ -z "${HIMMEL_CONSOLE_LEG:-}" ] || CONTEXT_GUARD=""
# not-shown: a real launched worker session and the hook that reads the mode; the launcher runs with --dry-run and its launch report is read
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-9515.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home"
src=scripts/handover/chief-kit/headed-arm-worker.sh
[ -f "$src" ] || { echo "setup: headed-arm-worker.sh is absent"; exit 2; }

p=HIMMEL_WORKER
k="${p}_SESSION_CONTEXT_MODE"
unset HIMMEL_CONSOLE_LEG "$k" WORKER_SESSION_PROFILE WORKER_SESSION_LANE
export UNGUARDED_LAUNCH_OK=1 HOME="$w/home"

launch() {
    local -a e=(env) a=(--dry-run --no-profile)
    [ "$1" = 1 ] && e+=(HIMMEL_CONSOLE_LEG=1)
    [ -n "$2" ] && e+=("$k=$2")
    [ -n "$3" ] && a+=(--context-guard "$3")
    "${e[@]}" bash "$src" "${a[@]}" DEMO-9515-worker "$w/doc.md" "$w/nosig" 99999999999 "$w/worker.log" claude-sonnet-5 2>&1 | grep -o "$k=[^ ]*" | head -n1
}
bad=""

echo "== a worker (marker set) launches a child with the parent's mode inherited and no flag"
got="$(launch 1 handoff "")"
echo "   child sees mode: ${got#*=}"
[ "$got" = "$k=<unset>" ] || bad="$bad inherited-mode-reached-child"

echo "== a chief (no marker) launches with its chosen mode in the launching shell"
got="$(launch 0 handoff "")"
echo "   child sees mode: ${got#*=}"
[ "$got" = "$k=handoff" ] || bad="$bad chief-mode-lost"

echo "== a worker passes an explicit --context-guard compact"
got="$(launch 1 handoff compact)"
echo "   child sees mode: ${got#*=}"
[ "$got" = "$k=compact" ] || bad="$bad explicit-flag-lost"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
