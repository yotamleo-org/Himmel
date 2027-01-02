#!/usr/bin/env bash
# Promise: a new pipe into a quiet grep under pipefail is refused, and every form that cannot break is not.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=scripts/lib/prim.sh
. "$here/../lib/prim.sh" || exit 2
t=$(tmpdir) || exit 2
trap 'rm -rf "$t"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL="$t/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name tester && git config --global user.email tester@example.com && git config --global init.defaultBranch main || exit 2
mkdir "$t/repo" && cd "$t/repo" && git init -q || exit 2
printf 'set -o pipefail\nold | grep -q a\n' > old.sh
printf 'true\n' > plain.sh
git add -A && git commit -qm base && git branch base || exit 2
bad=0
say() { if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; sed 's/^/    /' "$t/out"; bad=1; fi; }
judge() { git add -A && git commit -qm change && python3 -I "$here/check-quiet-grep-pipe.py" --range base > "$t/out" 2>&1; }

cat > old.sh <<'EOF'
set -o pipefail
old | grep -q a
program | grep -q a
if printf '%s' "$text" | grep -Fxq a; then :; fi
program | LC_ALL=C grep -m1 a
program |
    grep -E -q a
x="$(program | grep --quiet a && echo yes)"
y=$((1<<n))
program | grep -F -m 1 a
program | grep -v b | grep -q a
EOF
judge; [ "$?" = 1 ] && [ "$(sed -n 's/^old.sh:\([0-9]*\):.*/\1/p' "$t/out" | tr '\n' ' ')" = '3 4 5 7 8 10 11 ' ]
say $? "each new pipe into a quiet grep is named with its line, the old one is not"
grep -qF 'grep -q word <<< ' "$t/out"; say $? "the answer says how to write it"

git checkout -q -b fine base || exit 2
cat > old.sh <<'EOF'
set -o pipefail
old | grep -q a
grep -q a <<< "$text"
grep -q a < <(program)
program | grep a > found
echo 'a fixed text' | grep -q a
program || grep -q a file
# program | grep -q a
bash -c 'program | grep -q a'
cat > stub <<'STUB'
program | grep -q a
STUB
EOF
printf 'program | grep -q a\n' >> plain.sh
judge; say $? "here-strings, files, fixed texts, comments, other programs' text and scripts without pipefail are fine"

git checkout -q -b moved base && git mv old.sh moved.sh || exit 2
judge; say $? "a script that only moves has no new line"
exit "$bad"
