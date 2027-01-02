#!/usr/bin/env bash
# Promise: a change gets the names of the user pages that describe its programs or often change with them, and no others.
# Usage: bash scripts/docs/test-pages-for-change.sh
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=scripts/lib/prim.sh
. "$root/scripts/lib/prim.sh" || exit 2
t=$(tmpdir) || exit 2
trap 'rm -rf "$t"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL="$t/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name tester && git config --global user.email tester@example.com && git config --global init.defaultBranch main || exit 2
mkdir -p "$t/repo/scripts/hooks" "$t/repo/docs/setup" "$t/repo/docs/internals" && cd "$t/repo" && git init -q || exit 2

commit() {
    local f
    for f in "$@"; do mkdir -p "$(dirname "$f")" && echo x >> "$f" || exit 2; done
    git add -A && git commit -qm change || exit 2
}
printf 'advise\tmodify\t^scripts/listed\\.sh$\tdocs/setup/listed.md\nadvise\tmodify\t^scripts/listed\\.sh$\tdocs/internals/inner.md\n' > scripts/hooks/doc-guard-map.tsv
commit scripts/listed.sh docs/setup/listed.md
commit scripts/screen.js docs/ui.md docs/once.md docs/internals/inner.md
commit scripts/screen.js docs/ui.md
commit scripts/screen.js
commit scripts/busy.sh docs/rare.md
commit scripts/busy.sh docs/rare.md
for _ in 1 2 3 4 5; do commit scripts/busy.sh; done
many=()
for n in $(seq 45); do many+=("scripts/many/$n.sh"); done
commit scripts/swept.sh docs/swept.md "${many[@]}"
commit scripts/swept.sh docs/swept.md "${many[@]}"

bad=0
want() {
    local name=$1 pages=$2 out rc=0
    shift 2
    git checkout -q -B change main && commit "$@"
    out=$(python3 -I "$root/scripts/docs/pages-for-change.py" main) || rc=$?
    out=$(sed -n 's/^    \([^:]*\): .*/\1/p' <<< "$out" | sort | paste -sd' ' -)
    if [ "$rc" = 0 ] && [ "$out" = "$pages" ]; then echo "PASS $name"; else echo "FAIL $name: wanted [$pages], got [$out], exit $rc"; bad=1; fi
}
want "the list names the page for users, not the inner one" docs/setup/listed.md scripts/listed.sh
want "a page that changed with the program in 2 of 3 commits is named, one that did once is not" docs/ui.md scripts/screen.js
want "a page that the change itself touches is not named" "" scripts/screen.js docs/ui.md
want "a page that changed with a busy program now and then is not named" "" scripts/busy.sh
want "commits over more than 40 files count for nothing" "" scripts/swept.sh
want "a change to a page or a test names nothing" "" docs/once.md scripts/test-listed.sh
exit "$bad"
