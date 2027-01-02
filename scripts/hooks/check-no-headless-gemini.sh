#!/usr/bin/env bash
# Pre-commit gate (pre-commit framework, not Claude PreToolUse).
#
# Refuses commits that introduce `gemini` or `agy` with `-p`, `--prompt` or
# `--bg` (headless CLI) invocations into executable code paths. The
# same billing/quota risk that once motivated a sibling headless-claude gate
# applies to gemini-cli: headless one-shot runs
# eat quota silently. Interactive `gemini "$prompt"` invocations (no `-p`, no
# `--prompt`, no `--bg`) are the preferred form.
#
# Catches the case where a contributor (human or agent) adds a `gemini -p`
# call without realising the billing/quota implication. Allows intentional
# headless use via an opt-in marker on the same line OR the line
# immediately preceding the call:
#
#     # headless-gemini-ok: <reason>
#     gemini --prompt "$prompt"
#
# Exit codes:
#   0 — clean (no headless calls in non-exempt staged files)
#   1 — headless call(s) found without opt-in marker
set -uo pipefail

PATTERN='(^|[^A-Za-z0-9_-])(gemini|agy)(\.exe|\.cmd)?[[:space:]]+(-p|--prompt|--bg)($|[^A-Za-z0-9_-])'

_join_lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/headless-spawn-join.sh"
# shellcheck source=lib/headless-spawn-join.sh
if ! { [ -r "$_join_lib" ] && . "$_join_lib"; } 2>/dev/null; then
    echo "check-no-headless-gemini: cannot load $_join_lib — refusing" >&2
    exit 1
fi
SPAWN_PATTERN=$(headless_spawn_pattern '(gemini|agy)(\.exe|\.cmd)?')
SPAWN_WINDOW=8

if ! printf 'gemini -p "test"\n' | grep -E "$PATTERN" >/dev/null 2>&1; then
    echo "check-no-headless-gemini: PATTERN failed self-test — refusing" >&2
    exit 1
fi
if ! printf 'spawnSync("gemini", args)\n' | grep -E "$SPAWN_PATTERN" >/dev/null 2>&1; then
    echo "check-no-headless-gemini: SPAWN_PATTERN failed self-test — refusing" >&2
    exit 1
fi

is_exempt() {
    case "$1" in
        scripts/hooks/check-no-headless-gemini.sh) return 0 ;;
        scripts/hooks/test-check-no-headless-gemini.sh) return 0 ;;
        CLAUDE.md) return 0 ;;
        AGENTS.md) return 0 ;;
        CHANGELOG.md) return 0 ;;
        docs/*) return 0 ;;
        handovers/*) return 0 ;;
        .agents/*) return 0 ;;
        .claude/commands/*.md) return 0 ;;
        *) return 1 ;;
    esac
}

# match line (`# headless-gemini-ok: <reason>`). Both forms allow a
has_optin_marker() {
    local file="$1" line_no="$2"
    if grep -q 'headless-gemini-ok' < <(sed -n "${line_no}p" 2>/dev/null <"$file"); then
        return 0
    fi
    if [ "$line_no" -gt 1 ]; then
        if grep -q 'headless-gemini-ok' < <(sed -n "$((line_no - 1))p" 2>/dev/null <"$file"); then
            return 0
        fi
    fi
    return 1
}

files=("$@")
if [ "${#files[@]}" -eq 0 ]; then
    while IFS= read -r _line; do files+=("$_line"); done < <(git diff --cached --name-only --diff-filter=ACMR 2>/dev/null || true)
fi
[ "${#files[@]}" -eq 0 ] && exit 0

violations=()
for f in "${files[@]}"; do
    [ -f "$f" ] || continue
    if [ ! -r "$f" ]; then
        violations+=("$f:unreadable")
        continue
    fi
    is_exempt "$f" && continue

    while IFS=: read -r line_no _; do
        [ -z "$line_no" ] && continue
        if ! has_optin_marker "$f" "$line_no"; then
            violations+=("$f:$line_no")
        fi
    done < <({
        grep -En -e "$PATTERN" -e "$SPAWN_PATTERN" 2>/dev/null <"$f"
        headless_spawn_join "$f" "$SPAWN_PATTERN" "$SPAWN_WINDOW" headless-gemini-ok
    } | sort -n -u)
done

if [ "${#violations[@]}" -gt 0 ]; then
    {
        echo "check-no-headless-gemini: headless gemini/agy '-p' / '--prompt' / '--bg' call(s), or gemini/agy argv spawns, without opt-in marker:"
        for v in "${violations[@]}"; do
            echo "    $v"
        done
        echo ""
        echo "Headless gemini-cli invocations eat quota silently. Interactive"
        echo "For agy, prefer the guarded Antigravity T3 thread lane."
        echo "  gemini \"\$prompt\""
        echo "is the preferred form — prefer that when launching from"
        echo "cron/at/schtasks or any script."
        echo ""
        echo "If this call is intentional (billing/quota accepted, or you"
        echo "need stdout for the response), add an opt-in marker on the same"
        echo "line or the line immediately above:"
        echo "    # headless-gemini-ok: <one-line reason>"
        echo "    gemini --prompt \"\$prompt\""
        echo "For a multi-line call the marker may sit on any line from the one above"
        echo "the call's opening line through the reported (program) line."
    } >&2
    exit 1
fi
