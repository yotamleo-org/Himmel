#!/usr/bin/env bash
# Pre-commit gate: the root CLAUDE.md stays under its always-on byte budget
#
# Claude Code loads this file at startup. Each new rule adds context and
# the file grew 19 KB before anyone measured it. A number that is enforced does
# not get re-argued; an aspirational one does. Budget is deliberately generous:
# it refuses growth, it does not force a rewrite.
#
# The `## graphify` section is UPSTREAM-OWNED (operator ruling 2026-08-23):
# `graphify install --platform claude` writes it and rewrites it verbatim on
# every install/upgrade (graphifyy install.py: claude_install ->
# _replace_or_append_section — replace the section in place when a line is
# exactly `## graphify`, else append at EOF). himmel does not edit that text.
# The budget counts ONLY the bytes OUTSIDE the section: it is excluded with
# the installer's own boundary rule (heading = a line that strips to exactly
# `## graphify`; section runs to the next column-zero `## ` heading, or EOF).
# Two sanity assertions remain: exactly one graphify section (zero means the
# installer anchor was deleted and the next install will append it back at a
# place of ITS choosing; more than one means a pre-#1688 duplicate the
# installer's replace-last semantics will never clean up), and the remainder
# under budget.
#
# Usage:
#   check-claude-md-budget.sh            # gate mode: checks the STAGED CLAUDE.md
#   check-claude-md-budget.sh <file>     # check a file directly (ad hoc / tests)
#   check-claude-md-budget.sh --count <file>   # print the himmel byte count and exit 0
#
# The limit is the claude-md.himmel-bytes row of limits/soft.tsv: the staged copy in
# gate mode, the copy beside this script's repo root in file mode. A limit of - skips
# the byte comparison and keeps the graphify-section checks.
# Env: CLAUDE_MD_MAX_BYTES overrides the limit (used by the test suite).
# Exit: 0 pass / not applicable · 1 over budget or graphify-section count != 1 ·
# 2 cannot evaluate (fail-closed).
set -euo pipefail

MAX_BYTES="${CLAUDE_MD_MAX_BYTES:-}"
ROW=claude-md.himmel-bytes
ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd -P)" || { echo "→ claude-md-budget: cannot resolve the repo root — fail-closed" >&2; exit 2; }

if [ -n "$MAX_BYTES" ]; then
    case "$MAX_BYTES" in
        *[!0-9]*) echo "→ claude-md-budget: CLAUDE_MD_MAX_BYTES must be an integer, got '$MAX_BYTES'" >&2; exit 2 ;;
    esac
fi

tmp="$(mktemp "${TMPDIR:-/tmp}/claude-md-budget.XXXXXX")" || { echo "→ claude-md-budget: mktemp failed — fail-closed" >&2; exit 2; }
soft_tmp=""
trap 'rm -f "$tmp" "$soft_tmp"' EXIT

count_only=0
gate=0
if [ "$#" -gt 0 ]; then
    if [ "$1" = "--count" ]; then count_only=1; shift; fi
    file="${1:-}"
    [ -f "$file" ] || { echo "→ claude-md-budget: no such file: $file" >&2; exit 2; }
    cp "$file" "$tmp"
    label="$file"
else
    SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
    REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    # himmel-dev only: an adopter who vendored the repo maintains their own
    # CLAUDE.md and never agreed to this budget. Use the shared resolver, not a
    # bare `[ -f .himmel-dev ]` — the marker is gitignored and lives in the
    # PRIMARY checkout, so a naive test silently no-ops in every worktree (i.e.
    # in exactly the place feature work happens).
    # shellcheck source=scripts/guardrails/lib.sh
    # shellcheck disable=SC1091
    . "$REPO_ROOT/scripts/guardrails/lib.sh"
    rc=0
    # shellcheck disable=SC2119  # deliberately called with no args to use its DIR default (.)
    is_himmel_dev_repo || rc=$?
    if [ "$rc" -eq 1 ]; then exit 0; fi

    if ! staged="$(git diff --cached --name-only 2>/dev/null)"; then
        echo "→ claude-md-budget: cannot inspect staged paths — fail-closed" >&2; exit 2
    fi
    grep -qx 'CLAUDE.md' <<< "$staged" || exit 0

    if ! git show :CLAUDE.md > "$tmp" 2>/dev/null; then
        echo "→ claude-md-budget: cannot read staged CLAUDE.md — fail-closed" >&2; exit 2
    fi
    label="CLAUDE.md (staged)"
    gate=1
fi

counted="$(LC_ALL=C awk '
    /^[[:space:]]*## graphify[[:space:]]*$/ { skip = 1; next }
    skip && /^## /                          { skip = 0 }
    !skip                                   { print }
' "$tmp" | wc -c)"
counted=${counted//[!0-9]/}
total="$(wc -c < "$tmp")"
total=${total//[!0-9]/}

if [ "$count_only" -eq 1 ]; then echo "$counted"; exit 0; fi

if [ -z "$MAX_BYTES" ]; then
    if [ "$gate" -eq 1 ]; then
        soft_tmp="$tmp.soft"
        if ! git show :limits/soft.tsv > "$soft_tmp" 2>/dev/null; then
            echo "→ claude-md-budget: cannot read the staged limits/soft.tsv — fail-closed" >&2; exit 2
        fi
        soft_file="$soft_tmp"
    else
        soft_file="$ROOT/limits/soft.tsv"
        [ -f "$soft_file" ] || { echo "→ claude-md-budget: no limits/soft.tsv beside this script's repo root — fail-closed" >&2; exit 2; }
    fi
    MAX_BYTES="$(LC_ALL=C awk -F'\t' -v row="$ROW" '$1 == row { print $2; found = 1; exit } END { if (!found) exit 3 }' "$soft_file")" \
        || { echo "→ claude-md-budget: limits/soft.tsv has no $ROW row — fail-closed" >&2; exit 2; }
    case "$MAX_BYTES" in
        -) ;;
        ''|*[!0-9]*) echo "→ claude-md-budget: the $ROW limit must be an integer or -, got '$MAX_BYTES'" >&2; exit 2 ;;
    esac
fi

fail=0

n_sections="$(LC_ALL=C awk '/^[[:space:]]*## graphify[[:space:]]*$/ { n++ } END { print n + 0 }' "$tmp")"
if [ "$n_sections" -gt 1 ]; then
    echo "→ claude-md-budget: $label carries $n_sections '## graphify' headings — the installer replaces only the LAST one, so duplicates never self-heal. Remove the extra section(s), keeping the last (installer-written) copy." >&2
    fail=1
elif [ "$n_sections" -eq 0 ]; then
    echo "→ claude-md-budget: $label has no '## graphify' section. It is graphify's installer anchor (upstream-owned); restore it with: graphify install --platform claude" >&2
    echo "→ claude-md-budget: then re-price the hooks: bash scripts/lib/graphify-bin.sh price-hooks" >&2
    fail=1
fi

if [ "$MAX_BYTES" != "-" ] && [ "$counted" -gt "$MAX_BYTES" ]; then
    echo "→ claude-md-budget: $label is ${counted} B of himmel content (file total ${total} B; the upstream '## graphify' section is excluded), over the ${MAX_BYTES} B always-on budget (+$((counted - MAX_BYTES)))." >&2
    echo "  To raise it: in limits/soft.tsv set a new limit on row $ROW and write why in its reason column." >&2
    echo "  Claude Code loads CLAUDE.md at startup. Demote the new rule instead of growing the file:" >&2
    echo "  structurally enforced → name the hook/gate and point at its doc; reference detail → docs/internals/;" >&2
    echo "  operational recovery → docs/internals/stuck-playbook.md. Doctrine: docs/internals/context-architecture.md." >&2
    fail=1
fi

exit "$fail"
