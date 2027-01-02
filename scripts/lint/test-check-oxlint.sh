#!/usr/bin/env bash
# Promise: OXLint stops what a change brings into any JavaScript or TypeScript file of ours, leaves old findings alone, and never passes unread.
# Usage: bash scripts/lint/test-check-oxlint.sh (needs bun; fetches the pinned oxlint once)
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=scripts/lib/prim.sh
. "$root/scripts/lib/prim.sh" || exit 2
t=$(tmpdir) || exit 2
trap 'rm -rf "$t"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL="$t/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name tester && git config --global user.email tester@example.com && git config --global init.defaultBranch main || exit 2
command -v bun > /dev/null || { echo "FAIL bun is missing"; exit 1; }

branchy() { printf 'export function %s(n) {\n' "$1"; for i in $(seq "$2"); do echo "  if (n === $i) return $i;"; done; printf '  return 0;\n}\n'; }
mkdir -p "$t/repo/tools" "$t/repo/theirs" && cd "$t/repo" && git init -q || exit 2
printf 'const old = 1;\nexport const a = 1;\n' > tools/old.mjs
branchy big 50 > tools/big.mjs
echo text > theirs/VENDORED.md
git add -A && git commit -qm base || exit 2

bad=0
say() { if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; sed 's/^/    /' "$t/out"; bad=1; fi; }
start() { git checkout -q -B "$1" main || exit 2; }
keep() { git add -A && git commit -qm change || exit 2; }
change() { start "$1" && printf '%s\n' "${@:3}" > "$2" && keep; }
check() { node "$root/scripts/lint/check-oxlint.mjs" "$@" > "$t/out" 2>&1; }
red() { check --base main; [ "$?" = 1 ] && grep -qF "$1" "$t/out"; }
green() { check --base main && [ ! -s "$t/out" ]; }

change unused tools/new.mjs "import fs from 'node:fs';" 'export const b = 1;'
red "tools/new.mjs:1: Identifier 'fs' is imported but never used"; say $? "a name that nothing uses, in a folder no list names"
change program tools/run '#!/usr/bin/env node' 'export const b = missing + 1;'
red "tools/run:2: 'missing' is not defined"; say $? "a Node program whose name has no ending"
change undefined tools/new.ts 'export const b = missing + 1;'
red "tools/new.ts:1: 'missing' is not defined"; say $? "a name that does not exist"
change same tools/new.js 'export const b = (x) => x === x;'
red 'no-self-compare'; say $? "a comparison with itself"
start complex && branchy fresh 30 > tools/new.mjs && keep
red 'has a complexity of 31'; say $? "a new function over the limit"
start allowed && branchy fresh 29 > tools/new.mjs && keep
green; say $? "a new function at the limit"
start grown && branchy big 51 > tools/big.mjs && keep
red 'has a complexity of 52'; say $? "an old function over the limit that grows"
start shrunk && branchy big 49 > tools/big.mjs && keep
green; say $? "an old function over the limit that shrinks"
change broken tools/new.mjs 'export const = ;'
red 'tools/new.mjs:1:'; say $? "a file that does not parse"
change last-use tools/old.mjs 'const old = 1;' 'const second = 2;' 'export const a = 1;'
red "'second'" && ! grep -q "'old'" "$t/out"; say $? "in a file with an old finding only the new one shows"
start moved && git mv tools/old.mjs tools/renamed.mjs && keep
green; say $? "a moved file brings nothing new"
start beside && echo 'export const c = 1;' >> tools/big.mjs && keep
green; say $? "an old function over the limit does not stop a change beside it"
change fine tools/new.mjs 'export const b = 1;' 'try { b(); } catch (error) {}' 'for (const _pass of [1, 2]) b();'
green; say $? "a caught error and a name with an underscore may stay unused"
change foreign theirs/new.mjs 'const unused = 1;'
green; say $? "a folder with a VENDORED.md is not ours"
start self-made && mkdir own && echo text > own/VENDORED.md && echo 'const unused = 1;' > own/new.mjs && keep
red 'own/new.mjs:1:'; say $? "a VENDORED.md that the change itself brings excuses nothing"
change docs notes.md 'text'
green; say $? "a change without such a file"

change tree tools/new.js 'export const b = (x) => x === x;'
check --all; [ "$?" = 1 ] && [ "$(wc -l < "$t/out")" -eq 2 ] && grep -q '^tools/new.js:1:.*no-self-compare' "$t/out" && grep -q "^tools/old.mjs:1:.*'old'" "$t/out"; say $? "the whole tree shows the rules that hold everywhere, and only these"

start strict && mkdir -p scripts/lanes && echo 'export const b = () => { throw "x"; };' | tee scripts/lanes/new.mjs > tools/new.mjs && keep
check --all; [ "$?" = 1 ] && [ "$(wc -l < "$t/out")" -eq 2 ] && grep -q '^scripts/lanes/new.mjs:1:.*no-throw-literal' "$t/out" && grep -q "^tools/old.mjs:1:.*'old'" "$t/out"; say $? "the whole tree holds the folders without old findings to every rule"

change answer tools/new.mjs 'export const b = 1;'
mkdir "$t/bin" || exit 2
printf '#!/bin/sh\ncat "%s"\n' "$t/answer" > "$t/bin/bun" && chmod +x "$t/bin/bun" || exit 2
for answer in '' '{"diagnostics":[],"number_of_files":0}'; do
    printf '%s' "$answer" > "$t/answer"
    PATH=$t/bin:$PATH check --base main; [ "$?" = 2 ]; say $? "an OXLint that answers '$answer' is not a pass"
done
printf '#!/bin/sh\necho "{\\"diagnostics\\":[],\\"number_of_files\\":1}"\nexit 1\n' > "$t/bin/bun"
PATH=$t/bin:$PATH check --base main; [ "$?" = 2 ] && grep -q 'ended with 1' "$t/out"; say $? "an OXLint that fails with an empty answer is not a pass"
check --base no-such-commit; [ "$?" = 2 ]; say $? "a base that is not there is not a pass"
check; [ "$?" = 2 ]; say $? "a call without a mode is not a pass"
exit "$bad"
