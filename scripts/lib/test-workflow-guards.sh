#!/usr/bin/env bash
# Promise: a missing or malformed config never enables a workflow guard or disables an unlisted one.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$HERE/workflow-guards.sh"
TMP="$(mktemp -d -t workflow-guards.XXXXXX)" || exit 1
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf 'PASS: %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$1" >&2; }

check_rc() {
    local label="$1" want="$2"
    shift 2
    local rc=0
    "$@" >/dev/null 2>&1 || rc=$?
    if [ "$rc" -eq "$want" ]; then ok "$label"; else bad "$label (got rc=$rc, want $want)"; fi
}

mkcfg() { mkdir -p "$TMP/$1"; printf '%s\n' "$2" > "$TMP/$1/config.json"; printf '%s' "$TMP/$1"; }
EMPTY_CFG="$(mkcfg empty '{}')"

echo "=== 1. Default-OFF native orchestration & worktree-ceiling keys ==="
for k in antigravity_orchestration chief_dispatch implementor_lane_steering subagent_park worker_wakeup rogue_claude_schedule rogue_codex_exec worktree_ceiling; do
    check_rc "default OFF for $k (missing config)" 1 env HIMMEL_CONFIG_DIR="$TMP/nonexistent" bash "$LIB" enabled "$k"
    check_rc "default OFF for $k (empty config)" 1 env HIMMEL_CONFIG_DIR="$EMPTY_CFG" bash "$LIB" enabled "$k"
done
check_rc "unknown guard defaults ON" 0 env HIMMEL_CONFIG_DIR="$EMPTY_CFG" bash "$LIB" enabled some_future_guard

echo "=== 2. Config file (.policy.workflowGuards) uses strict named JSON booleans ==="
CFG_ONE="$(mkcfg one '{"policy":{"workflowGuards":{"chief_dispatch":true,"subagent_park":"true","rogue_codex_exec":false,"all":true}}}')"
check_rc "config boolean true enables chief_dispatch" 0 env HIMMEL_CONFIG_DIR="$CFG_ONE" bash "$LIB" enabled chief_dispatch
check_rc "non-boolean string ignored (stays default OFF)" 1 env HIMMEL_CONFIG_DIR="$CFG_ONE" bash "$LIB" enabled subagent_park
check_rc "config boolean false keeps rogue_codex_exec off" 1 env HIMMEL_CONFIG_DIR="$CFG_ONE" bash "$LIB" enabled rogue_codex_exec
check_rc "wildcard 'all' ignored (unlisted key stays default OFF)" 1 env HIMMEL_CONFIG_DIR="$CFG_ONE" bash "$LIB" enabled worktree_ceiling

echo "=== 3. config path, malformed config fallback, no env-file override ==="
CFG_WT="$(mkcfg wt '{"policy":{"workflowGuards":{"worktree_ceiling":true}}}')"
check_rc "HIMMEL_CONFIG_DIR/config.json enables worktree_ceiling" 0 env HIMMEL_CONFIG_DIR="$CFG_WT" bash "$LIB" enabled worktree_ceiling
check_rc "HIMMEL_WORKFLOW_GUARDS_FILE is not honored" 1 env HIMMEL_CONFIG_DIR="$EMPTY_CFG" HIMMEL_WORKFLOW_GUARDS_FILE="$CFG_WT/config.json" bash "$LIB" enabled worktree_ceiling
mkdir -p "$TMP/home/.himmel"; cp "$CFG_WT/config.json" "$TMP/home/.himmel/config.json"
check_rc "unset HIMMEL_CONFIG_DIR reads HOME/.himmel" 0 env -u HIMMEL_CONFIG_DIR HOME="$TMP/home" bash "$LIB" enabled worktree_ceiling
BAD_CFG="$(mkcfg bad '{"policy":{"workflowGuards": {broken')"
check_rc "malformed JSON falls back to default OFF" 1 env HIMMEL_CONFIG_DIR="$BAD_CFG" bash "$LIB" enabled chief_dispatch
check_rc "malformed JSON keeps an unlisted key ON" 0 env HIMMEL_CONFIG_DIR="$BAD_CFG" bash "$LIB" enabled some_future_guard

echo "=== 4. status output lists all 8 keys ==="
status_out="$(env HIMMEL_CONFIG_DIR="$EMPTY_CFG" bash "$LIB" status)"
status_want="$(printf '%s\toff\n' antigravity_orchestration chief_dispatch implementor_lane_steering subagent_park worker_wakeup rogue_claude_schedule rogue_codex_exec worktree_ceiling)"
if [ "$status_out" = "$status_want" ]; then
    ok "status prints all 8 default-off keys"
else
    bad "unexpected status output: $status_out"
fi

echo "=== 5. a \\uXXXX-encoded property name is read ==="
CFG_ESC="$(mkcfg esc '{"policy":{"workflow\u0047uards":{"chief_dispatch":true}}}')"
check_rc "escaped workflowGuards key enables chief_dispatch" 0 env HIMMEL_CONFIG_DIR="$CFG_ESC" bash "$LIB" enabled chief_dispatch

legacy="$TMP/legacy/scripts/lib"
mkdir -p "$legacy" || exit 1
cp "$LIB" "$legacy/" || exit 1
status_out=$(HIMMEL_CONFIG_DIR="$EMPTY_CFG" bash "$legacy/workflow-guards.sh" status 2>/dev/null)
if [ "$status_out" = "$status_want" ]; then ok "standalone shim keeps all eight defaults off"
else bad "standalone shim flipped a default"; fi
check_rc "standalone shim accepts a legacy true" 0 env HIMMEL_CONFIG_DIR="$CFG_WT" bash "$legacy/workflow-guards.sh" enabled worktree_ceiling
check_rc "standalone shim respects explicit false" 1 env HIMMEL_CONFIG_DIR="$CFG_ONE" bash "$legacy/workflow-guards.sh" enabled rogue_codex_exec
CFG_HARD=$(mkcfg hard '{"policy":{"workflowGuards":{"block-read-secrets":false,"unknown":false}}}')
check_rc "standalone hard guard still enforces" 0 env HIMMEL_CONFIG_DIR="$CFG_HARD" bash "$legacy/workflow-guards.sh" enabled block-read-secrets
check_rc "standalone unknown guard still enforces" 0 env HIMMEL_CONFIG_DIR="$CFG_HARD" bash "$legacy/workflow-guards.sh" enabled unknown

cp "$HERE/policy.sh" "$legacy/" || exit 1
check_rc "partial install retains legacy default" 1 env HIMMEL_CONFIG_DIR="$EMPTY_CFG" bash "$legacy/workflow-guards.sh" enabled worktree_ceiling
cp "$HERE/policy.mjs" "$HERE/flags.tsv" "$legacy/" || exit 1
mkdir -p "$legacy/../guardrails" || exit 1
cp "$HERE/../guardrails/guards.json" "$legacy/../guardrails/" || exit 1
for seam in missing denied; do
    if [ "$seam" = denied ]; then
        printf '%s\n' 'chokepoint_seam_guard() { exit 96; }' > "$legacy/chokepoint-seam-guard.sh"
    fi
    check_rc "$seam seam refuses direct CLI" 96 bash "$legacy/policy.sh" guard block-read-secrets
    check_rc "$seam seam lets a strict sourcing hook reach its hard floor" 42 bash -eu -s -- "$legacy" <<'HOOK'
        . "$1/workflow-guards.sh"
        workflow_guard_enabled rogue_codex_exec || :
        workflow_guard_enabled block-read-secrets || exit 3
        exit 42
HOOK
    check_rc "$seam seam does not terminate a direct policy caller" 42 bash -eu -s -- "$legacy" <<'HOOK'
        . "$1/policy.sh"
        [ "$(policy_guard_mode block-read-secrets)" = enforce ] || exit 3
        if policy_feature dark; then exit 4; fi
        exit 42
HOOK
done

echo "=== Summary: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
