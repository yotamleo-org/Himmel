#!/usr/bin/env bash
# adopted-primary.sh — test whether a directory is the primary checkout of a registered adopter repo.
# Exit: 0 match, 1 no match, 2 usage.
set -uo pipefail

# shellcheck source=../../lib/git-clean.sh
. "$(dirname "$0")/../../lib/git-clean.sh"
git_env_scrub

case "${1:-}" in
    -h|--help)
        if [ "$#" -eq 1 ]; then
            cat <<'EOF'
adopted-primary.sh — test whether <dir> is the primary checkout of a registered adopter repo.

Usage:
  adopted-primary.sh <dir>
  adopted-primary.sh -h | --help

Matches when <dir> is a git toplevel (not this harness's own primary checkout),
its GitHub origin is listed in scripts/guardrails/himmel-adapters.json, and it
is registered as a given scope. Requires node on PATH.

Exit codes:
  0  match
  1  no match (missing directory, missing node, or checks do not match)
  2  usage or help
EOF
            exit 2
        fi ;;
esac

dir="${1:-}"
[ -n "$dir" ] || { echo "adopted-primary: usage: adopted-primary.sh <dir>" >&2; exit 2; }
[ -d "$dir" ] || exit 1
command -v node >/dev/null 2>&1 || exit 1

abs="$(cd -P "$dir" 2>/dev/null && pwd -P)" || exit 1 # swallow-ok: an unresolvable dir is no match (exit 1)
top="$(git -C "$abs" rev-parse --show-toplevel 2>/dev/null)" || top="" # swallow-ok: empty top fails the match
top="$(cd -P "$top" 2>/dev/null && pwd -P)" || top="" # swallow-ok: same, an unresolvable top is never matched
harness_common="$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || harness_common="" # swallow-ok: no harness root, no registry, no match
harness_root="$(cd -P "$harness_common/.." 2>/dev/null && pwd -P)" || harness_root="" # swallow-ok: same
origin_url="$(git -C "$abs" remote get-url origin 2>/dev/null)" || origin_url="" # swallow-ok: no origin is no adopter match

[ -n "$top" ] && [ "$top" = "$abs" ] && [ -n "$harness_root" ] && [ "$abs" != "$harness_root" ] || exit 1
WT_URL="$origin_url" WT_REG="$harness_root/scripts/guardrails/himmel-adapters.json" node -e '
    const m = /^(?:https:\/\/(?:[^\/@]+@)?|ssh:\/\/git@|git@)github\.com[:\/]([^\/]+\/[^\/]+?)(?:\.git)?\/?$/.exec(process.env.WT_URL || "");
    if (!m) process.exit(1);
    const want = m[1].toLowerCase();
    const reg = JSON.parse(require("fs").readFileSync(process.env.WT_REG, "utf8"));
    process.exit(Array.isArray(reg) && reg.some((e) => String(e.nwo).toLowerCase() === want) ? 0 : 1);' 2>/dev/null || exit 1
rows="$(node "$(dirname "$0")/../../himmelctl/lib/state.js" list-targets --station --for "$abs" --json)" || exit 1
WT_ROWS="$rows" WT_ABS="$abs" node -e '
    process.exit(JSON.parse(process.env.WT_ROWS).some((r) => r.path === process.env.WT_ABS) ? 0 : 1);' 2>/dev/null || exit 1
exit 0
