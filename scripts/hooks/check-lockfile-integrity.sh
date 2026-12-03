#!/usr/bin/env bash
# Pre-commit hook: enforce lockfile integrity (npm + bun). Use --all to check every package manually.
#
# For every package.json under scripts/ and site/ (scripts/ is the same scoping
# as check-npm-audit.sh):
#   1. A sibling package-lock.json (npm) or bun.lock (bun) must exist.
#   2. That lockfile must be tracked in git.
#   3. Package manager ci/install verification succeeds (catches lock drift).
#
# Blocks the commit on any failure. See docs/security/npm-policy.md.
set -euo pipefail

roots=()
for _root in scripts site; do
    if [ -d "$_root" ]; then roots+=("$_root"); fi
done
pkgs=()
if [ ${#roots[@]} -gt 0 ]; then
    while IFS= read -r _line; do pkgs+=("$_line"); done < <(find "${roots[@]}" -maxdepth 3 -name package.json -not -path '*/node_modules/*')
fi

if [ ${#pkgs[@]} -eq 0 ]; then
    echo "→ lockfile-integrity: no npm/bun projects under scripts/ or site/, skipping"
    exit 0
fi

BUN_LOOKED_IN="PATH, \$BUN_INSTALL/bin, \$HOME/.bun/bin"
BUN_BIN=""
BUN_VERSION=""

resolve_bun() {
    local cand ver
    for cand in "$(command -v bun 2>/dev/null || true)" \
                "${BUN_INSTALL:+$BUN_INSTALL/bin/bun}" \
                "${HOME:+$HOME/.bun/bin/bun}"; do
        [ -n "$cand" ] || continue
        [ -x "$cand" ] || continue
        ver="$("$cand" --version 2>/dev/null | head -1 | tr -d '\r' || true)"
        if [ -n "$ver" ]; then
            BUN_BIN="$(cd "$(dirname "$cand")" && pwd)/$(basename "$cand")"
            BUN_VERSION="$ver"
            return 0
        fi
    done
    return 1
}

staged_under() {
    local out
    STAGED_UNDER_ERR=""
    out=$(git diff --cached --name-only -- "$1" 2>&1) || { STAGED_UNDER_ERR="$out"; return 2; }
    [ -n "$out" ]
}

anything_staged() {
    local out
    STAGED_UNDER_ERR=""
    out=$(git diff --cached --name-only 2>&1) || { STAGED_UNDER_ERR="$out"; return 2; }
    [ -n "$out" ]
}

bun_is_release() {
    case "$BUN_VERSION" in
        *canary*|*CANARY*|*-*|*+*)
            echo "ERROR: bun $BUN_VERSION ($BUN_BIN) is not a release build" >&2
            echo "       install a stable bun release: https://bun.sh/docs/installation" >&2
            echo "       (winget Oven-sh.Bun on Windows) — canary bun breaks the lockfile gate" >&2
            return 1 ;;
    esac
    return 0
}

bun_ok=0
if resolve_bun; then bun_ok=1; fi

anything_rc=0
case "$#:${1:-}" in
    0:) anything_staged || anything_rc=$? ;;
    1:--all) anything_rc=1 ;;
    *) echo "usage: check-lockfile-integrity.sh [--all]" >&2; exit 2 ;;
esac
if [ "$anything_rc" -gt 1 ]; then
    echo "ERROR: package skip cannot be justified: $STAGED_UNDER_ERR" >&2
    exit 1
fi

fail=0
for pkg in "${pkgs[@]}"; do
    dir=$(dirname "$pkg")

    if [ -f "$dir/bun.lock" ]; then
        lock="$dir/bun.lock"
        pm="bun"
        if [ -f "$dir/package-lock.json" ]; then
            echo "→ lockfile-integrity: WARNING: both bun.lock and package-lock.json in $dir — using bun.lock" >&2
        fi
    else
        lock="$dir/package-lock.json"
        pm="npm"
    fi

    if [ ! -f "$lock" ]; then
        echo "ERROR: missing lockfile: $lock" >&2
        echo "       Every package.json must ship a committed sibling package-lock.json (npm) or bun.lock (bun)." >&2
        fail=1
        continue
    fi

    if ! git ls-files --error-unmatch "$lock" >/dev/null 2>&1; then
        echo "ERROR: lockfile not tracked in git: $lock" >&2
        echo "       Run: git add $lock" >&2
        fail=1
        continue
    fi

    if [ "$anything_rc" -eq 0 ]; then
        staged_rc=0
        staged_under "$dir" || staged_rc=$?
        case "$staged_rc" in
            0) ;;
            1) echo "→ lockfile-integrity: skipping $dir (nothing staged under it; bun looked in: $BUN_LOOKED_IN)"
               continue ;;
            *) echo "ERROR: package skip cannot be justified: $STAGED_UNDER_ERR" >&2
               exit 1 ;;
        esac
    fi

    if [ "$pm" = "npm" ]; then
        echo "→ lockfile-integrity: npm ci --dry-run in $dir"
        if ! (cd "$dir" && npm ci --dry-run --ignore-scripts); then
            echo "ERROR: lockfile drift detected in $dir" >&2
            echo "       package-lock.json is out of sync with package.json." >&2
            echo "       Run 'npm install' in $dir, then commit the updated lockfile." >&2
            fail=1
        fi
    else
        if [ "$bun_ok" -eq 0 ]; then
            msg="no usable bun found — looked in: $BUN_LOOKED_IN"
            echo "ERROR: $msg" >&2
            if [ "${1:-}" = --all ]; then
                echo "       The full check requires bun to verify $lock." >&2
            elif [ "$anything_rc" -eq 1 ]; then
                echo "       The git index is empty, so this is not a pre-commit run; cannot verify $lock." >&2
            else
                echo "       This commit stages changes under $dir, so $lock cannot be verified without bun." >&2
                echo "       Add a stable bun to PATH: ln -sf ~/.bun/bin/bun ~/.local/bin/bun" >&2
            fi
            fail=1
            continue
        fi
        if ! bun_is_release; then fail=1; continue; fi
        echo "→ lockfile-integrity: bun install --frozen-lockfile --dry-run in $dir ($BUN_BIN $BUN_VERSION)"
        if ! (cd "$dir" && "$BUN_BIN" install --frozen-lockfile --dry-run); then
            echo "ERROR: lockfile drift detected in $dir" >&2
            echo "       bun.lock is out of sync with package.json." >&2
            echo "       Run 'bun install' in $dir, then commit the updated bun.lock." >&2
            fail=1
        fi
    fi
done

if [ $fail -ne 0 ]; then
    echo "" >&2
    echo "ERROR: lockfile-integrity check failed. Commit blocked." >&2
fi

exit $fail
