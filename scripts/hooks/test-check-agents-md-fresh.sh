#!/usr/bin/env bash
# Check the staged portable instructions in a disposable Himmel checkout.
set -uo pipefail
gate="$(cd "$(dirname "$0")" && pwd)/check-agents-md-fresh.sh"
root=$(cd "$(dirname "$gate")/../.." && pwd) || exit 1
grep -Fq 'follow its named chief, lane chief or sub-chief' "$root/AGENTS.md" || exit 1
grep -Fq 'then this file over global defaults' "$root/AGENTS.md" || exit 1
grep -Fq 'Without a brief, ask before an' "$root/AGENTS.md" || exit 1
repo=$(. "$root/scripts/lib/himmel-tmp.sh" && himmel_tmp_mkdir test-agents-md-fresh) || exit 1
trap 'rm -rf "$repo"' EXIT
cd "$repo" || exit 1
git init -q || exit 1
touch .himmel-dev
rules() { printf '%s\n<!-- shared-rules:start -->\n%s\n<!-- shared-rules:end -->\n' "$1" "${2-rule one}"; }
rules '# Portable rules' > AGENTS.md
rules '# Claude rules' > CLAUDE.md
echo '# Gemini project rules, see AGENTS.md' > GEMINI.md
git add AGENTS.md CLAUDE.md GEMINI.md || exit 1
check() {
    local expected="$1" description="$2" rc=0
    bash "$gate" || rc=$?
    if [ "$rc" -ne "$expected" ]; then
        echo "FAIL: $description (got $rc, expected $expected)" >&2
        exit 1
    fi
    echo "PASS: $description"
}
check 0 'independent root files'
git -c user.email=test@example.com -c user.name=test commit -qm baseline || exit 1
echo 'Claude-only change' >> CLAUDE.md
git add CLAUDE.md || exit 1
check 0 'a Claude edit needs no portable edit'
echo 'Portable-only change' >> AGENTS.md
git add AGENTS.md || exit 1
check 0 'a portable edit needs no Claude edit'
: > AGENTS.md
git add AGENTS.md || exit 1
echo 'unstaged repair' > AGENTS.md
check 1 'empty staged file is refused despite an unstaged repair'
rules '# Portable rules' 'rule two' > AGENTS.md
git add AGENTS.md || exit 1
check 1 'a hand edit to one copy of the shared rules'
echo '# no markers' > AGENTS.md
git add AGENTS.md || exit 1
check 1 'a file without the markers'
rules '# Portable rules' '' > AGENTS.md
git add AGENTS.md || exit 1
check 1 'an empty block'
rules "$(head -c 1500 /dev/zero | tr '\0' x)" > AGENTS.md
git add AGENTS.md || exit 1
check 1 'too much outside the shared block'
rules '# Portable rules' 'run /pr-check' > AGENTS.md
rules '# Claude rules' 'run /pr-check' > CLAUDE.md
git add AGENTS.md CLAUDE.md || exit 1
check 1 'a word only one program knows'
git restore --source=HEAD --staged --worktree AGENTS.md CLAUDE.md || exit 1
printf 'read nothing\n' > GEMINI.md
git add GEMINI.md || exit 1
check 1 'a GEMINI.md that names no rules file'
git restore --source=HEAD --staged --worktree GEMINI.md || exit 1
long=$(head -c 5800 /dev/zero | tr '\0' x)
rules '# Portable rules' "$long" > AGENTS.md
rules '# Claude rules' "$long" > CLAUDE.md
git add AGENTS.md CLAUDE.md || exit 1
check 1 'the staged portable file stays under 5800 bytes'
AGENTS_MD_OK=1 check 0 'the budget override applies to size'
git restore --source=HEAD --staged --worktree CLAUDE.md || exit 1
git rm -q -f AGENTS.md || exit 1
check 1 'missing portable instructions'
git restore --source=HEAD --staged --worktree AGENTS.md || exit 1
printf '@AGENTS.md\n' > GEMINI.md
git add GEMINI.md || exit 1
echo 'unstaged repair' > GEMINI.md
check 1 'a staged Gemini import would load shared rules twice'
head -c 2048 /dev/zero | tr '\0' x > GEMINI.md
git add GEMINI.md || exit 1
check 1 'the staged Gemini file stays under 2048 bytes'
git rm -q -f GEMINI.md || exit 1
check 1 'missing Gemini instructions'
git restore --source=HEAD --staged --worktree GEMINI.md || exit 1
mkdir -p .agents/rules || exit 1
echo 'duplicate Gemini rules' > .agents/rules/himmel-lane.md
git add .agents/rules/himmel-lane.md || exit 1
check 1 'the retired always-on lane file cannot reintroduce duplicate instructions'
git rm -q -f .agents/rules/himmel-lane.md || exit 1
git rm -q -f CLAUDE.md || exit 1
check 1 'missing Claude instructions'
rm .himmel-dev || exit 1
check 0 'adopter repositories do not need Himmel project instruction files'
