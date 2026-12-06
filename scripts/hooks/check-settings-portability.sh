#!/usr/bin/env bash
# Pre-commit gate (pre-commit framework, not Claude PreToolUse).
#
# Refuses to commit a version-controlled Claude/Codex hook-settings file that
# carries a MACHINE-ABSOLUTE path or a Windows `.exe` in a hook command
#. Both break every adopter who is not the machine the file was
# written on, and an absolute home path leaks the maintainer's username into
# the public mirror.
#
# The shape this exists to catch is written by a TOOL, not by hand:
# `graphify install` rewrites its own hook block in .claude/settings.json and
# .codex/hooks.json with `C:/Users/<me>/.local/bin/graphify.EXE …` every time
# it runs (baf8dbaa), so a one-off cleanup does not hold — this gate is what
# catches the re-add on the next commit that stages the file. See
# docs/internals/environment-gotchas.md.
#
# Portable replacements: `$CLAUDE_PROJECT_DIR/...` for a repo-relative path,
# `$HOME/...` for a home-relative one, and a bare PATH-resolved binary name
# behind a fail-open guard for an optional tool.
#
# Platform guard: a pre-commit gate; pre-commit runs its hooks under any POSIX
# bash.
#
# Exit codes:
#   0 — clean
#   1 — a violation in a scanned file
set -uo pipefail

ABS_PATTERN='([A-Za-z]:[/\]+Users[/\]|/Users/|/root/|/home/[A-Za-z0-9._-]+/)'

EXE_PATTERN='"command"[[:space:]]*:[[:space:]]*"([^"\]|\\.)*\.[Ee][Xx][Ee]'

selftest() {
    local pat="$1" probe="$2" name="$3"
    if ! grep -Eq "$pat" <<< "$probe"; then
        echo "check-settings-portability: $name failed its self-test — refusing" >&2
        exit 1
    fi
}
selftest "$ABS_PATTERN" '      "command": "C:/Users/somebody/.local/bin/tool run",' ABS_PATTERN  # leak-allow: home-path fixture username, not a real path
selftest "$ABS_PATTERN" '      "command": "/home/somebody/bin/tool run",' ABS_PATTERN  # leak-allow: home-path fixture username, not a real path
selftest "$ABS_PATTERN" '      "command": "C:\\Users\\somebody\\bin\\tool run",' ABS_PATTERN  # leak-allow: home-path fixture username, not a real path
selftest "$ABS_PATTERN" '      "command": "D:/Users/somebody/bin/tool run",' ABS_PATTERN  # leak-allow: home-path fixture username, not a real path
selftest "$ABS_PATTERN" '      "command": "/root/bin/tool run",' ABS_PATTERN
selftest "$EXE_PATTERN" '      "command": "tool.EXE hook-check"' EXE_PATTERN
# shellcheck disable=SC2016  # the literal $X text IS the fixture.
selftest "$EXE_PATTERN" '      "command": "if [ -f \"$X\" ]; then tool.exe run; fi"' 'EXE_PATTERN (escaped-quote crossing)'
# shellcheck disable=SC2016  # the literal $VAR text IS the fixture: these
for _probe in '      "command": "bun \"$CLAUDE_PROJECT_DIR/scripts/x.ts\"",' \
              '      "command": "$HOME/.local/bin/tool run",' ; do
    if grep -Eq "$ABS_PATTERN" <<< "$_probe"; then
        echo "check-settings-portability: ABS_PATTERN matched a portable form — refusing" >&2
        exit 1
    fi
done
if grep -Eq "$EXE_PATTERN" <<< '      "Bash(curl.exe:*)",'; then
    echo "check-settings-portability: EXE_PATTERN matched a permissions entry — refusing" >&2
    exit 1
fi

is_scanned() {
    case "$1" in
        *.claude/settings.json|*.claude/settings.local.json|*.codex/hooks.json|*.agents/hooks.json) return 0 ;;
        *) return 1 ;;
    esac
}

files=("$@")
if [ "${#files[@]}" -eq 0 ]; then
    while IFS= read -r _line; do files+=("$_line"); done < <(git diff --cached --name-only --diff-filter=ACMR 2>/dev/null || true)
fi
[ "${#files[@]}" -eq 0 ] && exit 0

fail=0
for f in "${files[@]}"; do
    is_scanned "$f" || continue
    [ -f "$f" ] || continue
    if [ ! -r "$f" ]; then
        echo "⛔ check-settings-portability: '$f' is unreadable — refusing to skip the scan on it (fail-closed)." >&2
        exit 1
    fi
    hits=$(grep -nE "$ABS_PATTERN|$EXE_PATTERN" -- "$f" 2>/dev/null || true)
    flat_hit=""
    if [ -z "$hits" ]; then
        flat_hit=$(tr '\n' ' ' < "$f" 2>/dev/null | grep -oE '"command"[[:space:]]*:[[:space:]]*"([^"\]|\\.)*\.[Ee][Xx][Ee]' | head -1 || true)
    fi
    [ -n "$hits" ] || [ -n "$flat_hit" ] || continue
    fail=1
    {
        echo "⛔ check-settings-portability: $f carries a machine-specific hook command."
        if [ -n "$hits" ]; then
            printf '%s\n' "$hits" | sed 's/^/    /'
        else
            echo "    (multi-line \"command\" property) $flat_hit"
        fi
    } >&2
done

[ "$fail" -eq 0 ] && exit 0

{
    echo
    echo "A tracked settings/hooks file must run on every adopter's machine:"
    echo "  - no absolute user path (C:/Users/…, /Users/…, /home/<name>/…)"
    echo "  - no .exe/.EXE in a hook command"
    echo "Use \$CLAUDE_PROJECT_DIR/… or \$HOME/…, or a PATH-resolved binary name"
    echo "behind a fail-open guard:"
    echo "  command -v tool >/dev/null 2>&1 && exec tool hook-check; exit 0"
    echo
    echo "If \`graphify install\` just re-added these entries, re-apply the"
    echo "portable shape — see docs/internals/environment-gotchas.md."
} >&2
exit 1
