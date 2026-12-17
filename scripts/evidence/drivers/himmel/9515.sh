#!/usr/bin/env bash
# evidence: a worker's headed child does not inherit its parent worker's context guard mode, while a chief's launch and an explicit --context-guard still reach the child.
# mutate: scripts/handover/chief-kit/headed-arm-worker.sh:508
# not-shown: a real launched worker session and the hook that reads the mode; the launcher runs with --dry-run and its launch report is read
set -u

src="$PWD/scripts/handover/chief-kit/headed-arm-worker.sh"
[ -f "$src" ] || { echo "setup: headed-arm-worker.sh is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-9515.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home"

unset HIMMEL_CONSOLE_LEG HIMMEL_WORKER_SESSION_CONTEXT_MODE WORKER_SESSION_PROFILE WORKER_SESSION_LANE
export HOME="$w/home" UNGUARDED_LAUNCH_OK=1

launch() {
    if [ -n "$1" ]; then
        bash "$src" --dry-run --no-profile --context-guard "$1" DEMO-9515-worker "$w/doc.md" "$w/nosig" 99999999999 "$w/worker.log" claude-sonnet-5 2>&1
    else
        bash "$src" --dry-run --no-profile DEMO-9515-worker "$w/doc.md" "$w/nosig" 99999999999 "$w/worker.log" claude-sonnet-5 2>&1
    fi | grep -o 'HIMMEL_WORKER_SESSION_CONTEXT_MODE=[^ ]*' | head -n1
}
bad=""

echo "== a worker (marker set) launches a child with the parent's mode inherited and no flag"
got="$(HIMMEL_CONSOLE_LEG=1 HIMMEL_WORKER_SESSION_CONTEXT_MODE=handoff launch "")"
echo "   child sees: $got"
[ "$got" = "HIMMEL_WORKER_SESSION_CONTEXT_MODE=<unset>" ] || bad="$bad inherited-mode-reached-child"

echo "== a chief (no marker) launches with its chosen mode in the launching shell"
got="$(HIMMEL_WORKER_SESSION_CONTEXT_MODE=handoff launch "")"
echo "   child sees: $got"
[ "$got" = "HIMMEL_WORKER_SESSION_CONTEXT_MODE=handoff" ] || bad="$bad chief-mode-lost"

echo "== a worker passes an explicit --context-guard compact"
got="$(HIMMEL_CONSOLE_LEG=1 HIMMEL_WORKER_SESSION_CONTEXT_MODE=handoff launch compact)"
echo "   child sees: $got"
[ "$got" = "HIMMEL_WORKER_SESSION_CONTEXT_MODE=compact" ] || bad="$bad explicit-flag-lost"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
