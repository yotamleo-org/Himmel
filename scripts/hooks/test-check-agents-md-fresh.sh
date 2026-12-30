#!/usr/bin/env bash
# Check the staged portable instructions in a disposable Himmel checkout.
set -uo pipefail
gate="$(cd "$(dirname "$0")" && pwd)/check-agents-md-fresh.sh"
root=$(cd "$(dirname "$gate")/../.." && pwd) || exit 1
repo=$(. "$root/scripts/lib/himmel-tmp.sh" && himmel_tmp_mkdir test-agents-md-fresh) || exit 1
trap 'rm -rf "$repo"' EXIT
cd "$repo" || exit 1
git init -q || exit 1
touch .himmel-dev
echo '# Portable rules' > AGENTS.md
printf '# Claude rules\n@AGENTS.md\n' > CLAUDE.md
referral="In standalone Gemini CLI, read the repository’s root \`AGENTS.md\` before starting."
echo "$referral" > GEMINI.md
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
echo '# Portable rules' > AGENTS.md
echo '# Claude rules' > CLAUDE.md
git add AGENTS.md CLAUDE.md || exit 1
check 1 'a CLAUDE.md that does not load AGENTS.md'
git restore --source=HEAD --staged --worktree AGENTS.md CLAUDE.md || exit 1
printf 'read nothing\n' > GEMINI.md
git add GEMINI.md || exit 1
check 1 'a GEMINI.md that names no rules file'
printf 'Skip AGENTS.md.\n' > GEMINI.md
git add GEMINI.md || exit 1
check 1 'a mention of AGENTS.md is not the referral'
echo "In standalone Gemini CLI, read GEMINI.md instead of the root \`AGENTS.md\` before starting." > GEMINI.md
git add GEMINI.md || exit 1
check 1 'a sentence that sends the reader the other way is not the referral'
git restore --source=HEAD --staged --worktree GEMINI.md || exit 1
long=$(head -c 5800 /dev/zero | tr '\0' x)
echo "$long" > AGENTS.md
git add AGENTS.md || exit 1
check 1 'the staged portable file stays under 5800 bytes'
AGENTS_MD_OK=1 check 0 'the budget override applies to size'
git rm -q -f AGENTS.md || exit 1
check 1 'missing portable instructions'
git restore --source=HEAD --staged --worktree AGENTS.md || exit 1
printf '%s\n@AGENTS.md\n' "$referral" > GEMINI.md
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
