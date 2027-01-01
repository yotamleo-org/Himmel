#!/usr/bin/env bash
# Detects `core.hooksPath` misconfiguration that silently bypasses git hooks.
#
# Background: the repo on disk was renamed
# `yotam_internal` → `himmel`. The `.git/config` was carried over but the
# absolute path inside `core.hooksPath` was not updated. Git silently
# skipped every pre-commit + pre-push hook for an unknown duration —
# no-push-to-main, npm-audit, npm-licenses, code-review-before-push,
# platforms-tested. This script catches that class of bug.
#
# Detection:
#   val := `git config --get core.hooksPath` (trimmed)
#   if val == "":            OK (unset is the default; pre-commit framework
#                                writes .git/hooks/ directly, which git finds
#                                without any core.hooksPath setting)
#   if not exists(val):      FAIL (silent-bypass risk)
#   real_val := realpath(val)
#   real_top := realpath(`git rev-parse --show-toplevel`)
#   real_gcd := realpath(`git rev-parse --git-common-dir`)
#   if real_val is prefix-of real_top:  OK (inside worktree)
#   elif real_val is prefix-of real_gcd: OK (inside primary repo's .git —
#                                  this is the canonical pre-commit-installed
#                                  location, shared across linked worktrees)
#   else:                    FAIL (outside both — same silent-bypass risk)
#
# Used by:
#   1. .pre-commit-config.yaml (pre-commit stage) — fails commits
#   2. scripts/machine-setup/ubuntu.sh (post-clone gate)
#   3. Claude ~/.claude/settings.json SessionStart (warning, non-blocking)
#   4. scripts/hooks/test-check-hookspath.sh (smoke test)
#
# Exit codes:
#   0 — OK or bypassed
#   1 — misconfigured (hookspath set to missing or out-of-repo target)
#   2 — internal error (git not on PATH, realpath/python unavailable)
#
# Bypass: HOOKSPATH_OK=1 — env var, session-sticky (same convention as
# PLATFORMS_TESTED_OK, EDIT_ON_MAIN_OK, READ_SECRETS_OK).
set -uo pipefail

looks_like_absolute_path() {
    case "$1" in
        /*|[A-Za-z]:[/\\]*) return 0 ;;
        *) return 1 ;;
    esac
}

if ! command -v git >/dev/null 2>&1; then
    echo "check-hookspath: git not on PATH — refusing to evaluate" >&2
    exit 2
fi

if [ "${HOOKSPATH_OK:-0}" = "1" ]; then
    echo "→ check-hookspath: HOOKSPATH_OK=1 — skipping (WARNING: verify core.hooksPath is correct)" >&2
    exit 0
fi

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    exit 0
fi

val=$(git config --get core.hooksPath 2>/dev/null || true)
val="${val#"${val%%[![:space:]]*}"}"
val="${val%"${val##*[![:space:]]}"}"

if [ -z "$val" ]; then
    exit 0
fi

toplevel=$(git rev-parse --show-toplevel 2>/dev/null || true)
if [ -z "$toplevel" ]; then
    echo "check-hookspath: could not resolve repo toplevel — refusing to evaluate" >&2
    exit 2
fi

gitcommondir=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
if ! looks_like_absolute_path "$gitcommondir"; then
    echo "check-hookspath: could not resolve an absolute git-common-dir (got: '$gitcommondir'; this repo needs git >= 2.31 for --path-format) — refusing to evaluate" >&2
    exit 2
fi

case "$val" in
    /*|[A-Za-z]:[/\\]*)
        resolved_val="$val"
        ;;
    *)
        resolved_val="$toplevel/$val"
        ;;
esac

if [ ! -e "$resolved_val" ]; then
    cat >&2 <<EOF
⛔ check-hookspath: core.hooksPath points at a path that does not exist.

    core.hooksPath = $val
    resolves to    = $resolved_val
    repo toplevel  = $toplevel

Git is silently SKIPPING all hooks because the hooks dir is gone. This is
the silently-skipped-hooks class of bug — every pre-commit + pre-push gate
(no-push-to-main, npm-audit, code-review-before-push, platforms-tested,
worktree-isolation, etc.) is bypassed.

Fix:
    git config --unset core.hooksPath
    pre-commit install --hook-type pre-commit
    pre-commit install --hook-type pre-push
    pre-commit install --hook-type commit-msg

Bypass (NOT recommended — re-enables the silent bypass):
    HOOKSPATH_OK=1 <cmd>
EOF
    exit 1
fi

CANON_MODE=""
# prim-ok: capability probe of the tool itself, and this fail-closed check must not depend on sourcing prim.sh (canon_path semantics differ on a missing path)
probe=$(realpath -m /nonexistent-canon-probe 2>/dev/null || true)
if [ "$probe" = "/nonexistent-canon-probe" ]; then
    CANON_MODE="realpath-m"
elif command -v python3 >/dev/null 2>&1; then
    CANON_MODE="python3"
elif command -v python >/dev/null 2>&1; then
    CANON_MODE="python"
else
    echo "check-hookspath: needs GNU realpath -m or python — refusing to evaluate" >&2
    exit 2
fi

canon() {
    case "$CANON_MODE" in
        # prim-ok: the probed realpath -m arm of this check's own mode dispatch; canon_path would change its allow/deny decisions
        realpath-m) realpath -m "$1" ;;
        python3)    python3 -I -c 'import sys,pathlib;print(pathlib.Path(sys.argv[1]).resolve(strict=False).as_posix())' "$1" ;;
        python)     python  -I -c 'import sys,pathlib;print(pathlib.Path(sys.argv[1]).resolve(strict=False).as_posix())' "$1" ;;
        *) return 1 ;;
    esac
}

canon_err=""
real_val=""; real_val=$(canon "$resolved_val" 2>/tmp/check-hookspath-canon.$$.err) || true
if [ -z "$real_val" ] && [ -s /tmp/check-hookspath-canon.$$.err ]; then
    canon_err=$(cat /tmp/check-hookspath-canon.$$.err)
fi
rm -f /tmp/check-hookspath-canon.$$.err

real_top=""; real_top=$(canon "$toplevel" 2>/tmp/check-hookspath-canon.$$.err2) || true
if [ -z "$real_top" ] && [ -s /tmp/check-hookspath-canon.$$.err2 ]; then
    canon_err="${canon_err:+$canon_err; }$(cat /tmp/check-hookspath-canon.$$.err2)"
fi
rm -f /tmp/check-hookspath-canon.$$.err2

real_gcd=""; real_gcd=$(canon "$gitcommondir" 2>/tmp/check-hookspath-canon.$$.err3) || true
if [ -z "$real_gcd" ] && [ -s /tmp/check-hookspath-canon.$$.err3 ]; then
    canon_err="${canon_err:+$canon_err; }$(cat /tmp/check-hookspath-canon.$$.err3)"
fi
rm -f /tmp/check-hookspath-canon.$$.err3

if [ -z "$real_val" ] || [ -z "$real_top" ] || [ -z "$real_gcd" ]; then
    if [ -n "$canon_err" ]; then
        echo "check-hookspath: canonicalisation failed ($CANON_MODE): $canon_err" >&2
    else
        echo "check-hookspath: canonicalisation returned empty — refusing to evaluate" >&2
    fi
    exit 2
fi

real_val="${real_val%/}"
real_top="${real_top%/}"
real_gcd="${real_gcd%/}"

cmp_val="$real_val"
cmp_top="$real_top"
cmp_gcd="$real_gcd"

case "$cmp_val" in
    "$cmp_top"|"$cmp_top"/*)
        exit 0
        ;;
    "$cmp_gcd"|"$cmp_gcd"/*)
        exit 0
        ;;
esac

cat >&2 <<EOF
⛔ check-hookspath: core.hooksPath points OUTSIDE the current repo.

    core.hooksPath  = $val
    resolves to     = $real_val
    repo toplevel   = $real_top
    git-common-dir  = $real_gcd

Git is loading hooks from a directory that is not part of this repo. This
is the stale-hooks-path class of bug — hooks from a leftover or stale repo path
are running (or, more likely, an empty/missing dir is running NOTHING)
instead of this repo's pre-commit-installed gates.

Fix:
    git config --unset core.hooksPath
    pre-commit install --hook-type pre-commit
    pre-commit install --hook-type pre-push
    pre-commit install --hook-type commit-msg

Bypass (NOT recommended):
    HOOKSPATH_OK=1 <cmd>
EOF
exit 1
