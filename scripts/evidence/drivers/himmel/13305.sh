#!/usr/bin/env bash
# evidence: after a compaction, the restore of a chief with a 13 KB live state stays under Claude Code's 10 KB limit and names the lines of its doc that hold the whole state, first line to last
# verify: fix
# mutate: scripts/hooks/chief-compact-reinject.sh::read_line "## Live state"
set -u
# not-shown: that the chief really reads the lines it is told to read (https://docs.claude.com/en/docs/claude-code/hooks)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="${EVIDENCE_REPO:-$PWD}"
hook="$repo/scripts/hooks/chief-compact-reinject.sh"
[ -f "$hook" ] || fail "no restore hook at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev13305.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
doc="$w/demo-chief.md"
printf 'claude\0-n\0demo-chief\0' > "$w/cmdline"
{
    printf '# Demo\n\n## Live state\n\nworkers: N1\n'
    awk 'BEGIN { for (i = 1; i <= 200; i++) printf "queue-note-%03d: a line that only fills the section up to its size.\n", i }'
    printf 'last GO: none\n\n## Results\n\n- LIVE 09:00\n'
} > "$doc"

out="$(env CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$w/cmdline" HIMMEL_CONSOLE_DOC="$doc" bash "$hook")" || fail "the hook failed"
size="$(printf '%s' "$out" | wc -c | tr -d ' ')"
echo "restore output: $size bytes"
[ "$size" -lt 10000 ] || fail "the restore is over the limit, so the chief gets a 2 KB preview"

range="$(printf '%s\n' "$out" | sed -n 's/.*: offset \([0-9]*\), limit \([0-9]*\) (## Live state, .*/\1 \2/p')"
[ -n "$range" ] || fail "the restore does not name the lines of the Live state"
first="${range% *}" count="${range#* }"
echo "named lines: $first, $count lines"
named="$(sed -n "${first},$((first + count - 1))p" "$doc")"
[ "$named" = "$(sed -n '/^## Live state$/,/^last GO:/p' "$doc")" ] || fail "the named lines are not the whole Live state"

echo "EVIDENCE-CLAIM holds"
