#!/usr/bin/env bash
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd) || exit 2
. "$root/scripts/lib/himmel-tmp.sh" || exit 2
repo=$(himmel_tmp_mkdir staged-net) || exit 2
trap 'rm -rf "$repo"' EXIT
cd "$repo" || exit 2
git init -qb main || exit 2
git config user.name Fixture && git config user.email fixture@example.org || exit 2
mkdir -p scripts/lint docs bin || exit 2
: > scripts/lint/comment-baseline.tsv
printf '#!/bin/sh\nexit 0\n' > bin/shellcheck
chmod +x bin/shellcheck
export PATH="$repo/bin:$PATH" SHELL_LINT_SKIP_SHELLCHECK=1
git add scripts && git commit -qm base || exit 2
git checkout -qb topic || exit 2
key=HIMMEL
printf '%s-%s\n' "$key" 123 > topic.txt
printf '%s-%s\n' "$key" 789 > mixed.txt
printf 'true\n' > 'topic"old.sh'
git add mixed.txt topic.txt 'topic"old.sh' && git commit -qm topic || exit 2
git checkout -q main || exit 2
for ((i=1; i<=200; i++)); do
    printf '#!/bin/bash\nset -%s\nprintf "%s\\n"\n' e "$i" > "scripts/file$i.sh"
done
printf 'scripts/file1.sh --unknown\n' > docs/usage.md
printf '/%s/%s/work\n' home fictiveidentity > inherited.txt
git add scripts docs inherited.txt && git commit -qm incoming || exit 2
git checkout -q topic && git merge --no-ff --no-commit main || exit 2

fail=0
expect() {
    local want=$1 gate=$2 rc=0 start elapsed
    start=$(perl -MTime::HiRes=time -e 'printf "%.0f",time*1000')
    case "$gate" in
        hooks/check-unchecked-mktemp) bash "$root/scripts/$gate.sh" > result 2>&1 || rc=$? ;;
        *) bash "$root/scripts/$gate.sh" --staged > result 2>&1 || rc=$? ;;
    esac
    elapsed=$(( $(perl -MTime::HiRes=time -e 'printf "%.0f",time*1000') - start ))
    printf '%s expected=%d actual=%d elapsed=%dms\n' "$gate" "$want" "$rc" "$elapsed"
    if [ "$rc" -ne "$want" ] || { [ -n "${3:-}" ] && ! grep -Fq -- "$3" result; }; then
        head -5 result
        fail=1
    fi
}

for gate in lint/shell-lint hooks/check-unchecked-mktemp lint/flag-parity lint/check-new-comments lint/check-history-comments guardrails/leak-classes; do
    expect 0 "$gate"
done
printf 'resolution\n' >> mixed.txt
git add mixed.txt || exit 2
git config diff.outputIndicatorOld + && git config diff.outputIndicatorContext + || exit 2
expect 0 lint/check-history-comments
git mv topic.txt renamed-topic.txt || exit 2
expect 0 lint/check-history-comments
cp renamed-topic.txt copied-topic.txt && git add copied-topic.txt || exit 2
expect 1 lint/check-history-comments ':1: ticket id:'
git rm -qf copied-topic.txt && git mv renamed-topic.txt topic.txt || exit 2
cp topic.txt copied-topic.txt && git add copied-topic.txt || exit 2
expect 1 lint/check-history-comments 'copied-topic.txt:1:'
git rm -qf copied-topic.txt || exit 2
tab_path=$'notes\tmerge.txt'
printf 'safe text\n' > "$tab_path"
git add "$tab_path" || exit 2
expect 0 guardrails/leak-classes
expect 0 lint/check-history-comments
printf '/%s/%s/work\n' home fictiveidentity > "$tab_path"
git add "$tab_path" || exit 2
expect 1 guardrails/leak-classes 'home-path'
git rm -qf "$tab_path" || exit 2
printf '#!/bin/bash\nset -%s\n%s new prose\nd=%s(%s -d)\n' e '#' '$' mktemp > evil.sh
printf '++ /dev/null\n%s-%s\n' "$key" 456 > new.txt
printf '/%s/%s/work\n' home fictiveidentity > new-leak.txt
printf 'scripts/file1.sh --new-unknown\n' >> docs/usage.md
git add evil.sh new.txt new-leak.txt docs/usage.md || exit 2
printf 'true\n' > evil.sh
: > docs/usage.md
expect 1 lint/shell-lint '[errexit]'
expect 1 hooks/check-unchecked-mktemp 'evil.sh:4:'
expect 1 lint/flag-parity '--new-unknown'
expect 1 lint/check-new-comments 'evil.sh:'
expect 1 lint/check-history-comments 'new.txt:2:'
expect 1 guardrails/leak-classes 'home-path new-leak.txt:1:'

if ! grep -Fxq 'default_stages: [pre-commit]' "$root/.pre-commit-config.yaml"; then
    echo 'missing default pre-commit stage'
    fail=1
fi
if ! awk '$1=="-" && $2=="id:" { on=($3=="fail-open-lint") } on && $1=="stages:" && $2=="[pre-commit]" { found=1 } END { exit !found }' "$root/.pre-commit-config.yaml"; then
    echo "fail-open-lint left the pre-commit stage"
    fail=1
fi
for id in hook-lib-node-suites profile-manifest-diff trust-node-suites; do
    if ! awk -v id="$id" '$1=="-" && $2=="id:" { on=($3==id) } on && $1=="stages:" && $2=="[manual]" { found=1 } END { exit !found }' "$root/.pre-commit-config.yaml"; then
        echo "$id runs outside the manual stage"
        fail=1
    fi
done
mkdir bulk && cd bulk && git init -q && mkdir batch || exit 2
for ((i=1; i<=512; i++)); do
    printf '#!/bin/sh\nprintf "%s\\n"\n' "$i" > "batch/file$i.sh"
done
git add batch || exit 2
expect 0 lint/shell-lint
exit "$fail"
