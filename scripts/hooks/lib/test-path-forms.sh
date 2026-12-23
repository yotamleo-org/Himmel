#!/usr/bin/env bash
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=testlib-path-forms.sh
. "$HERE/testlib-path-forms.sh"

T=$(mktemp -d -t path-forms.XXXXXX) || { echo "FATAL: mktemp -d failed"; exit 1; }
T=$(cd -P "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "  ok   $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL $1"; }

mkdir -p "$T/a/b"
printf 'x\n' > "$T/a/b/f.txt"
mkdir -p "$T/scratch"

plain="$T/a/b/f.txt"
forms=$(path_forms "$plain" "$T/scratch")
n=$(printf '%s\n' "$forms" | wc -l | tr -d ' ')
if [ "$n" = 5 ]; then ok "F1 five spellings with a scratch dir"; else bad "F1 got $n lines: $forms"; fi

all_same=1
while IFS= read -r form; do
    if [ "$(cat "$form" 2>/dev/null)" != x ]; then all_same=0; echo "    does not read the file: $form"; fi
    if [ "$form" = "$plain" ]; then all_same=0; echo "    equals the plain spelling: $form"; fi
done <<EOF
$forms
EOF
if [ "$all_same" = 1 ]; then ok "F2 every spelling reads the same file and differs from the plain one"; else bad "F2 a spelling is wrong"; fi

case "$forms" in *"//a//b//f.txt"*) ok "F3 a doubled-slash spelling" ;; *) bad "F3 no doubled slash: $forms" ;; esac
case "$forms" in *"/./a/./b/./f.txt"*) ok "F4 a dot-segment spelling" ;; *) bad "F4 no dot segment: $forms" ;; esac
case "$forms" in *"/a/b/../b/f.txt"*) ok "F5 a dot-dot detour spelling" ;; *) bad "F5 no detour: $forms" ;; esac
links=$(printf '%s\n' "$forms" | while IFS= read -r f; do [ -L "${f%/*}" ] || [ -L "${f%/*/*}" ] && printf '%s\n' "$f"; done | wc -l | tr -d ' ')
if [ "$links" = 2 ]; then ok "F6 two spellings go through a symlink"; else bad "F6 symlink spellings: $links"; fi

bare=$(path_forms "$plain")
n=$(printf '%s\n' "$bare" | wc -l | tr -d ' ')
if [ "$n" = 3 ]; then ok "F7 three spellings and no symlink without a scratch dir"; else bad "F7 got $n lines: $bare"; fi

a=$(path_forms "$plain" "$T/scratch")
b=$(path_forms "$plain" "$T/scratch")
if [ "$a" != "$b" ]; then ok "F8 two calls make separate links"; else bad "F8 the second call reused a link"; fi

out=$(path_forms "relative/path" 2>&1; echo "rc=$?")
if [ "$out" = "rc=1" ]; then ok "F9 a relative path returns 1 and prints nothing"; else bad "F9 a relative path gave: $out"; fi
out=$(path_forms "/rootfile" 2>&1; echo "rc=$?")
if [ "$out" = "rc=1" ]; then ok "F10 a path with no parent segment returns 1 and prints nothing"; else bad "F10 a path with no parent segment gave: $out"; fi

mkdir -p "$T/scratch2"
ln -s "$T/nowhere" "$T/scratch2/pf.0"
forms=$(path_forms "$plain" "$T/scratch2")
case "$forms" in *"$T/scratch2/pf.1/parent/f.txt"*) ok "F11 a dangling pf.0 link is stepped over" ;; *) bad "F11 a dangling link stopped the helper: $forms" ;; esac

shallow=$(path_forms "/shallowdir/f.txt" "$T/scratch")
g=$(printf '%s\n' "$shallow" | grep '/grand/shallowdir/f\.txt$')
if [ -n "$g" ] && [ "$(readlink "${g%/shallowdir/f.txt}")" = / ]; then ok "F12 a path one level below the root gets a grandparent link to /"; else bad "F12 no grandparent spelling for a shallow path: $shallow"; fi

same_file() {
    local want=$1 forms=$2 form rc=0
    while IFS= read -r form; do
        [ "$form" -ef "$want" ] || { rc=1; echo "    names another file: $form"; }
    done <<EOF
$forms
EOF
    return "$rc"
}

forms=$(path_forms "$T/a/b/./f.txt" "$T/scratch")
n=$(printf '%s\n' "$forms" | wc -l | tr -d ' ')
if same_file "$plain" "$forms" && [ "$n" = 4 ]; then ok "F13 a path whose last directory segment is . gets no detour and every spelling names the file"; else bad "F13 got $n lines: $forms"; fi

mkdir -p "$T/a/b/c"
forms=$(path_forms "$T/a/b/c/../f.txt" "$T/scratch")
n=$(printf '%s\n' "$forms" | wc -l | tr -d ' ')
if same_file "$plain" "$forms" && [ "$n" = 4 ]; then ok "F14 a path whose last directory segment is .. gets no detour and every spelling names the file"; else bad "F14 got $n lines: $forms"; fi

mkdir -p "$T/real/deep" "$T/x"
printf 'y\n' > "$T/real/deep/f.txt"
ln -s "$T/real/deep" "$T/x/link"
forms=$(path_forms "$T/x/link/f.txt" "$T/scratch")
n=$(printf '%s\n' "$forms" | wc -l | tr -d ' ')
if same_file "$T/real/deep/f.txt" "$forms" && [ "$n" = 4 ]; then ok "F15 a path whose last directory segment is a symlink gets no detour and every spelling names the file"; else bad "F15 got $n lines: $forms"; fi

echo
echo "passed=$pass failed=$fail"
[ "$fail" = 0 ]
