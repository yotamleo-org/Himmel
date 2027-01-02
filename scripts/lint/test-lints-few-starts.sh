#!/usr/bin/env bash
# Promise: the lints over a change read all its files in a few programs, so that many agents at once do not slow down the person's computer.
# Usage: bash scripts/lint/test-lints-few-starts.sh
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=scripts/lib/prim.sh
. "$root/scripts/lib/prim.sh" || exit 2
t=$(tmpdir) || exit 2
trap 'rm -rf "$t"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL="$t/gitconfig" GIT_CONFIG_NOSYSTEM=1 HOME="$t"
git config --global user.name tester && git config --global user.email tester@example.com && git config --global init.defaultBranch main || exit 2

mkdir -p "$t/repo/scripts/lint" "$t/repo/scripts/hooks" "$t/repo/scripts/ci" "$t/bin" && cd "$t/repo" && git init -q || exit 2
: > scripts/lint/comment-baseline.tsv
: > scripts/lint/swallowed-errors-baseline.txt
git add -A && git commit -qm 'chore: [#1] base' || exit 2
for i in $(seq 30); do
    mkdir -p ".agents/skills/s$i"
    printf -- '---\nname: s%s\ndescription: one\n---\n' "$i" > ".agents/skills/s$i/SKILL.md"
    printf '#!/usr/bin/env bash\necho %s\n' "$i" > "scripts/hooks/run-$i.sh"
    printf '#!/usr/bin/env bash\n# Promise: number %s is printed as it is\necho %s\n' "$i" "$i" > "scripts/hooks/test-$i.sh"
    git add -A && git commit -qm "chore: [#1] number $i" || exit 2
done

for name in git awk sed grep cut tr head wc cat basename dirname sort find mktemp mkdir rm python3; do
    real=$(type -P "$name") || exit 2
    printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$name" "$t/started" "$real" > "$t/bin/$name"
done
chmod +x "$t"/bin/* || exit 2

bad=0
few() {
    local limit=$1 name=$2 n
    : > "$t/started"
    PATH="$t/bin:$PATH" bash "$root/$name" "${@:3}" > "$t/out" 2>&1 || { echo "FAIL $name is not clean"; sed 's/^/    /' "$t/out"; bad=1; return; }
    n=$(wc -l < "$t/started")
    if [ "$n" -gt 0 ] && [ "$n" -le "$limit" ]; then echo "PASS $name starts few programs"; else
        echo "FAIL $name starts $n programs for 90 files and 30 commits, at least 1 and at most $limit"
        sort "$t/started" | uniq -c
        bad=1
    fi
}
changed=()
while IFS= read -r f; do changed+=("$f"); done < <(git diff --name-only main~30)
[ "${#changed[@]}" -eq 90 ] || { echo "the sample holds ${#changed[@]} changed files, not 90" >&2; exit 2; }
few 40 scripts/lint/check-new-ticket-ids.sh --range main~30
few 40 scripts/lint/check-new-comments.sh --range main~30
few 40 scripts/lint/skill-lint.sh --changed main~30..HEAD
few 50 scripts/guardrails/check-git-env-scrub.sh --files "${changed[@]}"
few 90 scripts/lint/check-swallowed-errors.sh --range main~30
few 50 scripts/ci/check-test-ratchet.sh --range main~30
few 250 scripts/ci/check-commit-range.sh main~30
exit "$bad"
