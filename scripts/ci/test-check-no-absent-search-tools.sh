#!/usr/bin/env bash
# Usage: bash scripts/ci/test-check-no-absent-search-tools.sh
# shellcheck disable=SC2016  # the planted hook lines are literal text, not expansions
set -uo pipefail

CHECK="$(cd "$(dirname "$0")" && pwd)/check-no-absent-search-tools.sh"
FAILED=0
T="$(mktemp -d "${TMPDIR:-/tmp}/no-absent-search.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT

expect() {
    local label=$1 want=$2 got=$3
    if [ "$got" = "$want" ]; then
        echo "PASS $label (rc=$got)"
    else
        echo "FAIL $label - expected rc=$want, got rc=$got"
        FAILED=$((FAILED + 1))
    fi
}

run() { bash "$CHECK" "$@" >/dev/null 2>&1; echo $?; }

expect "the repo agent files and hook refusals pass" 0 "$(run)"

printf -- '---\nname: x\ntools: Read, Grep, Glob, Bash\n---\nbody\n' >"$T/a-grep-glob.md"
printf -- '---\nname: x\ntools: Read, Bash, Glob\n---\nbody\n' >"$T/a-glob.md"
printf -- '---\nname: x\ntools: Read, Bash, WebFetch\n---\nbody\n' >"$T/a-clean.md"
printf -- '---\nname: x\ntools: Read, Bash\n---\nRead nearby code with Grep and Glob.\n' >"$T/a-body-only.md"
printf -- 'no frontmatter\ntools: Read, Grep\n' >"$T/a-no-fm.md"
expect "agent tools line with Grep and Glob is refused" 1 "$(run "$T/a-grep-glob.md")"
expect "agent tools line with Glob alone is refused" 1 "$(run "$T/a-glob.md")"
expect "agent tools line with Bash only passes" 0 "$(run "$T/a-clean.md")"
expect "a body that mentions Grep is not a tools line" 0 "$(run "$T/a-body-only.md")"
expect "a tools line outside frontmatter is not read" 0 "$(run "$T/a-no-fm.md")"

printf '%s\n' 'emit_deny "walks the disk. Use the Glob tool, or scope it."' >"$T/h-glob.sh"
printf '%s\n' 'deny "to search for the phrase, use the Grep tool."' >"$T/h-grep.sh"
printf '%s\n' 'emit_deny "Use find with -maxdepth N or git ls-files."' >"$T/h-clean.sh"
printf '%s\n' '# the Grep tool is not wired to this hook; use the Grep tool here is a comment' >"$T/h-comment.sh"
printf '%s\n' '[ "$TOOL" = Grep ] && exit 0' >"$T/h-match.sh"
expect "hook refusal saying Use the Glob tool is refused" 1 "$(run "$T/h-glob.sh")"
expect "hook refusal saying use the Grep tool is refused" 1 "$(run "$T/h-grep.sh")"
expect "hook refusal naming find and git ls-files passes" 0 "$(run "$T/h-clean.sh")"
expect "a comment that mentions the tool passes" 0 "$(run "$T/h-comment.sh")"
expect "a hook that matches on the tool name passes" 0 "$(run "$T/h-match.sh")"

expect "a missing file is rc 2" 2 "$(run "$T/none.md")"

mkdir "$T/bad" "$T/ok" "$T/silent" || exit 1
printf '%s\n' 'Search with the Grep and Glob tools.' >"$T/bad/CLAUDE.md"
printf '%s\n' 'For content searches, use the Grep tool.' >"$T/bad/AGENTS.md"
printf '%s\n' 'Read AGENTS.md, then search with Glob.' >"$T/bad/GEMINI.md"
printf '%s\n' 'Run the tests before you report.' >"$T/silent/CLAUDE.md"
printf '%s\n' 'If your tool list has no Grep or Glob, never call them.' >"$T/silent/AGENTS.md"
printf '%s\n' 'If your tool list has no Grep or Glob, never call them; use `git grep` or `rg`.' >"$T/ok/CLAUDE.md"
printf '%s\n' 'Search with `Grep`/`Glob` when your tools list them, else `git grep`/`git ls-files`.' >"$T/ok/worker-preface.md"
printf '%s\n' 'Read AGENTS.md first.' >"$T/ok/GEMINI.md"
expect "CLAUDE.md sending a session to Grep is refused" 1 "$(run "$T/bad/CLAUDE.md")"
expect "AGENTS.md sending a session to Grep is refused" 1 "$(run "$T/bad/AGENTS.md")"
expect "GEMINI.md sending a session to Glob is refused" 1 "$(run "$T/bad/GEMINI.md")"
expect "CLAUDE.md with no fallback is refused" 1 "$(run "$T/silent/CLAUDE.md")"
expect "a condition with no shell search is refused" 1 "$(run "$T/silent/AGENTS.md")"
expect "a conditional fallback in CLAUDE.md passes" 0 "$(run "$T/ok/CLAUDE.md")"
expect "a conditional fallback in a worker preface passes" 0 "$(run "$T/ok/worker-preface.md")"
expect "GEMINI.md that names neither tool passes" 0 "$(run "$T/ok/GEMINI.md")"

note='inject-search-tools-note.sh'
wiring() { printf '{"hooks":{"SessionStart":[{"hooks":[{"command":"if x; then run %s; else run %s; fi"}]}]}}\n' "$1" "$2"; }
wiring "$note" "$note" >"$T/ok/settings.json"
wiring "$note" other.sh >"$T/bad/settings.json"
wiring other.sh other.sh >"$T/silent/settings.json"
printf 'not json\n' >"$T/broken-settings.json"
expect "a SessionStart that runs the note in both branches passes" 0 "$(run "$T/ok/settings.json")"
expect "a note missing from one branch is refused" 1 "$(run "$T/bad/settings.json")"
expect "a SessionStart without the note is refused" 1 "$(run "$T/silent/settings.json")"
sed 's/\[{"hooks":/[{"matcher":"resume","hooks":/' "$T/ok/settings.json" >"$T/silent/settings.json"
expect "a note that only resumed sessions get is refused" 1 "$(run "$T/silent/settings.json")"
expect "unreadable JSON is rc 2" 2 "$(run "$T/broken-settings.json")"

if [ "$FAILED" -gt 0 ]; then
    echo "$FAILED failed"
    exit 1
fi
echo "all passed"
