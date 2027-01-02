#!/usr/bin/env bash
# Promise: ruff stops what a change brings into any Python file of ours, leaves old findings alone, and never passes unread.
# Usage: bash scripts/lint/test-check-ruff.sh (installs the pinned ruff once when it is missing)
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=scripts/lib/prim.sh
. "$root/scripts/lib/prim.sh" || exit 2
t=$(tmpdir) || exit 2
trap 'rm -rf "$t"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL="$t/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name tester && git config --global user.email tester@example.com && git config --global init.defaultBranch main || exit 2
if ! command -v ruff > /dev/null; then
    python3 -m pip install -q --disable-pip-version-check --require-hashes --only-binary=:all: --target "$t/ruff" -r "$root/.github/ci-image/requirements-ruff.txt" || exit 2
    PATH=$t/ruff/bin:$PATH
fi

branchy() { printf 'def %s(n):\n' "$1"; for i in $(seq "$2"); do printf '    if n == %s:\n        return %s\n' "$i" "$i"; done; printf '    return 0\n'; }
mkdir -p "$t/repo/tools" "$t/repo/theirs" && cd "$t/repo" && git init -q || exit 2
printf 'import os\nprint(list(zip([1], [2])))\n' > tools/old.py
branchy big 50 > tools/big.py
echo text > theirs/VENDORED.md
git add -A && git commit -qm base || exit 2

bad=0
say() { if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; sed 's/^/    /' "$t/out"; bad=1; fi; }
start() { git checkout -q -B "$1" main || exit 2; }
keep() { git add -A && git commit -qm change || exit 2; }
change() { start "$1" && printf '%s\n' "${@:3}" > "$2" && keep; }
check() { node "$root/scripts/lint/check-ruff.mjs" "$@" > "$t/out" 2>&1; }
red() { check --base main; [ "$?" = 1 ] && grep -qF "$1" "$t/out"; }
green() { check --base main && [ ! -s "$t/out" ]; }

change unused tools/new.py 'import sys'
red 'imported but unused F401' && grep -q '^tools/new.py:1: ' "$t/out"; say $? "a name that nothing uses"
start sample && mkdir -p tools/fixtures && echo 'import sys' > tools/fixtures/new.py && keep
red 'imported but unused F401'; say $? "a name that nothing uses, in a folder of test samples"
change bare tools/program '#!/usr/bin/env python3' 'import sys'
red 'tools/program:2: '; say $? "a Python program whose name has no ending"
change lost tools/new.py 'def f(x):' '    try:' '        return int(x)' '    except ValueError:' '        raise KeyError(x)'
red 'B904'; say $? "an error that hides the one before it"
change logging tools/new.py 'import logging' 'logging.info("%s %s", 1)'
red 'PLE1206'; say $? "a log line with too few values"
start complex && branchy fresh 30 > tools/new.py && keep
red '(31 > 30)'; say $? "a new function over the limit"
start allowed && branchy fresh 29 > tools/new.py && keep
green; say $? "a new function at the limit"
start grown && branchy big 51 > tools/big.py && keep
red '(52 > 30)'; say $? "an old function over the limit that grows"
start shrunk && branchy big 49 > tools/big.py && keep
green; say $? "an old function over the limit that shrinks"
change broken tools/new.py 'def ('
red 'tools/new.py:1:'; say $? "a file that does not parse"
change later tools/new.py 'def f(x):' '    match x:' '        case 1:' '            return 2'
red 'tools/new.py:2:'; say $? "a statement that Python 3.9 cannot read"
change union tools/new.py 'def f(x: int | None):' '    return x'
red 'FA102'; say $? "a type that stops Python 3.9 when the file is loaded"
change zip tools/new.py 'def f(a, b):' '    return list(zip(a, b))'
green; say $? "two lists read side by side, for which Python 3.9 has no word on their lengths"
start beside && echo 'import sys' >> tools/old.py && keep
red 'sys' && ! grep -q 'os' "$t/out"; say $? "in a file with an old finding only the new one shows"
change foreign theirs/new.py 'import sys'
red 'sys'; say $? "what a change brings into a folder with a VENDORED.md"

git checkout -q main && check --all; [ "$?" = 1 ] && [ "$(wc -l < "$t/out")" -eq 1 ] && grep -q '^tools/old.py:1:.*F401' "$t/out"; say $? "the whole tree shows every finding but the old complexity"

git checkout -q grown && mkdir "$t/bin" || exit 2
printf '#!/bin/sh\nexit 2\n' > "$t/bin/ruff" && chmod +x "$t/bin/ruff" || exit 2
PATH=$t/bin:$PATH check --base main; [ "$?" = 2 ]; say $? "a ruff that fails is not a pass"
printf '#!/bin/sh\n' > "$t/bin/ruff"
PATH=$t/bin:$PATH check --base main; [ "$?" = 2 ]; say $? "a ruff that gives no answer is not a pass"
mkdir "$t/no-ruff" && ln -s "$(command -v node)" "$(command -v git)" "$t/no-ruff/" || exit 2
PATH=$t/no-ruff check --base main; [ "$?" = 2 ] && grep -qF 'ruff is missing; install' "$t/out"; say $? "a computer without ruff is told to install it, and is not a pass"
check --base no-such-commit; [ "$?" = 2 ]; say $? "a base that is not there is not a pass"
exit "$bad"
