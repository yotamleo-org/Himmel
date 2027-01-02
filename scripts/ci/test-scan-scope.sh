#!/usr/bin/env bash
# selector: tree-scan
# Promise: a pull request's scans read exactly its changed files, and the whole tree whenever a rule of a scan or the way to list the files is in doubt.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GITHUB_EVENT_NAME

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 1
repo=$(cd "$here/../.." && pwd) || exit 1
fx=$(mktemp -d -t scan-scope.XXXXXX) || exit 1
trap 'rm -rf "$fx"' EXIT
failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }
g() { git -C "$fx/r" -c user.email=t@example.com -c user.name=t "$@"; }
put() { mkdir -p "$fx/r/$(dirname "$1")"; printf '%s\n' "${2:-text}" > "$fx/r/$1"; }

git init -q -b main "$fx/r"
for f in docs/old.md scripts/a.sh scripts/gone.sh package.json .github/workflows/pr.yml scripts/ci/check-packed-files.py scripts/ci/check-bash32-parse.sh sub/.gitattributes; do put "$f"; done
cp "$repo/.gitleaks.toml" "$fx/r/"
g add -A; g commit -qm base

n=0
start() { g checkout -q main; g checkout -qB topic main; }
scope() {
    n=$((n + 1))
    g add -A; g commit -qm change; g checkout -q --detach main; g merge -q --no-ff -m merge topic
    got=$(cd "$fx/r" && bash "$here/scan-scope.sh" "$fx/out$n" 2> "$fx/err" | tr '\n' ' ')
}
is() { if [ "$got" = "$2" ]; then pass "$1"; else fail "$1: want '$2' got '$got'"; fi; }

start; put docs/new.md; put "docs/with space é.md"; scope
is "two harmless files: only they are read" "secrets=files shell=none packages=false "
held=$(git -C "$fx/out$n/tree" ls-files -z | tr '\0' '|')
if [ "$held" = "docs/new.md|docs/with space é.md|" ]; then pass "the tree holds them alone, under their own paths"; else fail "the tree holds: $held"; fi
if cmp -s "$fx/r/docs/new.md" "$fx/out$n/tree/docs/new.md" && [ -f "$fx/out$n/tree/.gitleaks.toml" ]; then pass "with their text and the rules beside them"; else fail "text or rules are missing"; fi

start; put scripts/a.sh changed; scope
is "a changed script is parsed" "secrets=files shell=files packages=false "
start; g mv docs/old.md docs/moved.md; scope
is "a moved file is read under its new name" "secrets=files shell=none packages=false "
if [ "$(git -C "$fx/out$n/tree" ls-files)" = docs/moved.md ]; then pass "and only there"; else fail "a moved file is missing"; fi
start; rm "$fx/r/scripts/a.sh"; ln -s gone.sh "$fx/r/scripts/a.sh"; scope
is "a script that becomes a link is parsed where its target is, in the whole tree" "secrets=files shell=all packages=false "
if [ -L "$fx/out$n/tree/scripts/a.sh" ]; then pass "and stays a link"; else fail "the link was followed"; fi
start; g rm -q scripts/gone.sh; scope
is "a deletion alone leaves nothing to read" "secrets=none shell=none packages=false "
start; put site/package-lock.json; scope
is "a lock file brings the package checks" "secrets=files shell=none packages=true "

for f in .gitleaks.toml deep/.gitleaksignore scripts/ci/check-packed-files.py; do
    start; put "$f" 'title = "x"'; scope
    is "a change to $f reads the whole tree for secrets" "secrets=all shell=none packages=false "
done
start; g rm -q sub/.gitattributes; scope
is "a removed .gitattributes does so too" "secrets=all shell=none packages=false "
start; put scripts/ci/check-bash32-parse.sh changed; scope
is "a change to the parser check parses every script" "secrets=files shell=all packages=false "
start; put .github/workflows/pr.yml changed; scope
is "a change to pr.yml runs everything whole" "secrets=all shell=all packages=true "
g checkout -q main; n=$((n + 1)); got=$(cd "$fx/r" && bash "$here/scan-scope.sh" "$fx/out$n" 2> /dev/null | tr '\n' ' ')
is "without a merge commit everything is whole" "secrets=all shell=all packages=true "

start; put docs/entry.md; g add -A; g commit -qm entry; n=$((n + 1))
got=$(cd "$fx/r" && GITHUB_EVENT_NAME=merge_group bash "$here/scan-scope.sh" "$fx/out$n" 2> /dev/null | tr '\n' ' ')
is "an entry of a merge queue has one parent and is read by its own files" "secrets=files shell=none packages=false "
if [ "$(git -C "$fx/out$n/tree" ls-files)" = docs/entry.md ]; then pass "and by them alone"; else fail "the entry's tree holds something else"; fi

if command -v gitleaks > /dev/null 2>&1; then
    key="1234567890:$(printf 'Ab1_-%.0s' 1 2 3 4 5 6 7)"
    start; put docs/key.md "$key"; scope
    is "a planted key does not change the scope" "secrets=files shell=none packages=false "
    (cd "$fx/out$n/tree" && gitleaks dir . --config .gitleaks.toml --redact --no-banner --max-archive-depth=2) > "$fx/say" 2>&1
    rc=$?
    if [ "$rc" = 1 ] && grep -qE 'leaks found: 1([^0-9]|$)' "$fx/say"; then pass "and the scan of the changed files finds it"; else fail "a planted key was missed (rc $rc)"; fi
else
    echo "SKIP: the row with a planted key, no gitleaks on this host"
fi

[ "$failures" -eq 0 ] || { echo "FAIL: $failures case(s) failed"; exit 1; }
