#!/usr/bin/env bash
# scripts/telegram/test-phi-egress-guard-parity.sh — cross-language parity test for PHI/egress predicates.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
LAUNCHER="$REPO_ROOT/scripts/claude-openrouter"
TS_VERDICT="$HERE/phi-egress-guard-verdict.ts"

if ! command -v bun >/dev/null 2>&1; then
  echo "[SKIP] test-phi-egress-guard-parity.sh — bun not found on PATH; the phi-egress-guard.ts side of the parity check did NOT run on this host."
  exit 0
fi
for f in "$LAUNCHER" "$TS_VERDICT"; do
  if [ ! -f "$f" ]; then echo "FAIL: $f not found"; exit 1; fi
done

_extracted_path_under_any="$(mktemp)"
sed -n '/^path_under_any() {/,/^}/p' "$LAUNCHER" > "$_extracted_path_under_any"
if ! grep -qF 'path_under_any() {' "$_extracted_path_under_any"; then
  echo "FAIL: could not extract 'path_under_any() {' from $LAUNCHER (moved or renamed?)"; exit 1
fi
# shellcheck disable=SC1090
. "$_extracted_path_under_any"
# shellcheck source=../guardrails/phi-egress-lib.sh
. "$REPO_ROOT/scripts/guardrails/phi-egress-lib.sh"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s (bash=%s ts=%s)\n' "$1" "$2" "$3"; failures=$((failures+1)); }

_bash_under_any() {
    local target="$1" listfile="$2" rc
    path_under_any "$target" "$listfile"; rc=$?
    case "$rc" in
        0) echo hit ;;
        2) echo unreadable ;;
        *) echo miss ;;
    esac
}

_bash_phi_egress_verdict() {
    local cwd="$1" cfgdir="$2" rc
    [ -e "$cwd/.salus" ] && { echo DENY_SALUS; return; }
    [ -e "$cwd/.salus-profile" ] && { echo DENY_SALUS_PROFILE; return; }
    rc="$(_bash_under_any "$cwd" "$cfgdir/phi-roots")"
    case "$rc" in
        unreadable) echo DENY_UNREADABLE_PHI_ROOTS; return ;;
        hit)        echo DENY_PHI_ROOTS; return ;;
    esac
    rc="$(_bash_under_any "$cwd" "$cfgdir/egress-denylist")"
    case "$rc" in
        unreadable) echo DENY_UNREADABLE_EGRESS_DENYLIST; return ;;
        hit)        echo DENY_EGRESS_DENYLIST; return ;;
    esac
    echo ALLOW
}

check() {
    local label="$1" cwd="$2" cfgdir="$3" bash_v ts_v
    bash_v="$(_bash_phi_egress_verdict "$cwd" "$cfgdir")"
    ts_v="$(bun "$TS_VERDICT" "$cwd" "$cfgdir" 2>/dev/null)"
    if [ "$bash_v" = "$ts_v" ]; then
        pass "$label -> $bash_v"
    else
        fail "$label" "$bash_v" "$ts_v"
    fi
}

WS="$(mktemp -d)"
trap 'rm -rf "$WS" "$_extracted_path_under_any"' EXIT

CFG="$WS/cfg"; mkdir -p "$CFG"
WORK="$WS/work"; mkdir -p "$WORK/sub"
OTHER="$WS/other-workspace"; mkdir -p "$OTHER"

check "clean cwd, no guard config" "$WORK" "$CFG"

: > "$WORK/.salus"
check ".salus marker present" "$WORK" "$CFG"
rm -f "$WORK/.salus"

: > "$WORK/.salus-profile"
check ".salus-profile-only marker present (no .salus)" "$WORK" "$CFG"
rm -f "$WORK/.salus-profile"

printf '%s\n' "$WORK" > "$CFG/phi-roots"
check "phi-roots exact-match hit" "$WORK" "$CFG"
rm -f "$CFG/phi-roots"

printf '%s/\n' "$WORK" > "$CFG/phi-roots"
check "phi-roots trailing-slash root, descendant path" "$WORK/sub" "$CFG"
rm -f "$CFG/phi-roots"

printf '%s\n' "$WORK" > "$CFG/egress-denylist"
check "egress-denylist sibling-prefix does not false-positive" "$WORK-sibling-does-not-exist" "$CFG"
rm -f "$CFG/egress-denylist"

printf '%s\n' "$WORK" > "$CFG/egress-denylist"
check "egress-denylist exact-match hit" "$WORK" "$CFG"
check "egress-denylist miss on an unrelated cwd" "$OTHER" "$CFG"
rm -f "$CFG/egress-denylist"

mkdir "$CFG/phi-roots"
check "phi-roots list is a DIRECTORY -> unreadable, fails closed" "$WORK" "$CFG"
rmdir "$CFG/phi-roots"

mkdir "$CFG/egress-denylist"
check "egress-denylist list is a DIRECTORY -> unreadable, fails closed" "$WORK" "$CFG"
rmdir "$CFG/egress-denylist"

echo "---"
if [ "$failures" -eq 0 ]; then
    echo "test-phi-egress-guard: all fixture rows agree between scripts/claude-openrouter and phi-egress-guard.ts"
    exit 0
else
    echo "test-phi-egress-guard: $failures divergence(s) found — see FAIL lines above"
    exit 1
fi
