#!/usr/bin/env bash
# Promise: check-bash32-parse.sh never passes a parser or a sweep it cannot prove, and names every file bash 3.2 rejects.
# Usage: test-check-bash32-parse.sh [--bash <bash 3.2>]; without one it tries /bin/bash, then ~/.local/opt/bash-3.2.57.
# Stub rows always run; the real-parser rows are skipped when no bash 3.2 exists. bash 3.2-safe.
# shellcheck disable=SC2016 # single-quoted text is fixture source, expanded later
set -u

here="$(CDPATH='' cd "$(dirname "$0")" && pwd)" || exit 1
root="$(CDPATH='' cd "$here/../.." && pwd)" || exit 1
gate="$here/check-bash32-parse.sh"
# shellcheck source=../lib/prim.sh
. "$root/scripts/lib/prim.sh" || exit 1

is32() {
    [ -x "$1" ] || return 1
    [ "$("$1" -c 'echo "${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}"' 2>/dev/null)" = 3.2 ]
}

bash32=""
if [ "${1:-}" = --bash ]; then
    bash32="${2:-}"
    case "$bash32" in
        */*) case "$bash32" in /*) ;; *) bash32="$PWD/$bash32" ;; esac ;;
    esac
    is32 "$bash32" || { echo "FAIL --bash '$bash32' is not a bash 3.2"; exit 1; }
elif is32 /bin/bash; then
    bash32=/bin/bash
elif is32 "${HOME:-}/.local/opt/bash-3.2.57/bash"; then
    bash32="$HOME/.local/opt/bash-3.2.57/bash"
fi

t="$(tmpdir)" || exit 1
trap 'rm -rf "$t"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GATE_PATH
bash_bin="$(command -v bash)" || exit 1

fails=0
fail() {
    echo "FAIL $1"
    fails=$((fails + 1))
}
row() {
    local name="$1" want="$2" text="$3" dir="$4" rc
    shift 4
    out="$(cd "$dir" && PATH="${GATE_PATH-$PATH}" "$bash_bin" "$gate" "$@" 2>&1)"
    rc=$?
    if [ "$rc" = "$want" ] && printf '%s\n' "$out" | grep -qF -- "$text"; then
        echo "ok   $name"
    else
        fail "$name (rc=$rc, wanted $want with '$text')"
        printf '%s\n' "$out"
    fi
}
last() {
    if [ "$(printf '%s\n' "$out" | tail -n 1)" = "$2" ]; then
        echo "ok   $1"
    else
        fail "$1 (last line is not '$2')"
    fi
}
repo() {
    mkdir -p "$1" && git -C "$1" init -q || exit 1
}
stub() {
    { echo '#!/bin/sh'; cat; } >"$t/$1" && chmod +x "$t/$1" || exit 1
}

stub stub5 <<'EOF'
[ "$1" = -c ] && { echo 5.3; exit 0; }
exit 0
EOF
stub stub-accept <<'EOF'
[ "$1" = -c ] && echo 3.2
exit 0
EOF
stub stub-127 <<'EOF'
[ "$1" = -c ] && { echo 3.2; exit 0; }
exit 127
EOF
stub stub-synname <<'EOF'
[ "$1" = -c ] && { echo 3.2; exit 0; }
for f in "$@"; do :; done
case "$f" in *'syntax error.sh') echo "$f: parser unavailable" >&2; exit 127 ;; esac
grep -qF 'case a in a)' "$f" || exit 0
echo "$f: line 1: syntax error near unexpected token" >&2
exit 2
EOF
stub stub-smart <<'EOF'
[ "$1" = -c ] && { echo 3.2; exit 0; }
for f in "$@"; do :; done
[ -f "$f" ] || exit 127
grep -qF 'case a in a)' "$f" || exit 0
echo "$f: line 1: syntax error near unexpected token" >&2
exit 2
EOF

repo "$t/empty"
mkdir -p "$t/plain" "$t/garbage" "$t/shim" || exit 1

row "U1 no arguments is a usage refusal" 2 usage "$t/empty"
said="$(env LC_ALL=xx_NONE "$bash_bin" "$gate" --bash "$t/stub-accept" 2>&1)"
if ! grep -q 'accepted the RED control' <<< "$said" || grep -q 'check-bash32-parse.sh: .*setlocale' <<< "$said"; then fail "U1b the gate switches the language of bash itself: $said"; else echo "ok   U1b the gate never switches the language of bash itself"; fi
row "U2 a bash 5 parser is refused" 2 "not bash 3.2: 5.3" "$t/empty" --bash "$t/stub5"
row "U3 an accept-all parser is refused" 2 "accepted the RED control" "$t/empty" --bash "$t/stub-accept"

echo garbage >"$t/garbage/bash-3.2.57.tar.gz"
echo keep >"$t/garbage/bash"
printf '#!/bin/sh\n: >"%s"\nexit 1\n' "$t/curl-ran" >"$t/shim/curl"
chmod +x "$t/shim/curl" || exit 1
GATE_PATH="$t/shim:$PATH" row "U4 a tampered tarball is refused" 2 "sha256 mismatch" "$t/empty" --build "$t/garbage"
[ ! -e "$t/curl-ran" ] || fail "U4 a tarball already there was fetched again"
[ "$(cat "$t/garbage/bash")" = keep ] || fail "U4 a failed rebuild removed the previous bash"
rm -f "$t/curl-ran"
GATE_PATH="relbin:$t/shim:$PATH" row "U19a --build refuses a relative PATH entry" 2 "--build requires absolute PATH entries" "$t/empty" --build "$t/u19"
GATE_PATH=":$t/shim:$PATH" row "U19b --build refuses an empty PATH entry" 2 "--build requires absolute PATH entries" "$t/empty" --build "$t/u19"
[ ! -e "$t/curl-ran" ] && [ ! -e "$t/u19" ] || fail "U19 a refused --build fetched or made its directory"

stub curl-mirror <<'EOF'
out=""
prev=""
for a in "$@"; do
    [ "$prev" = -o ] && out=$a
    prev=$a
done
echo "$*" >>"$CURL_LOG"
echo "$*" >>"$CURL_LOG.all"
case " $CURL_DEAD " in *" $a "*) exit 28 ;; esac
echo tampered >"$out"
exit 0
EOF
mkdir -p "$t/mirror" && mv "$t/curl-mirror" "$t/mirror/curl" || exit 1
u_fm=https://ftpmirror.gnu.org/gnu/bash/bash-3.2.57.tar.gz
u_kr=https://mirrors.kernel.org/gnu/bash/bash-3.2.57.tar.gz
u_gn=https://ftp.gnu.org/gnu/bash/bash-3.2.57.tar.gz
mirror_urls() { sed 's/.* //' "$t/curl.log" | tr '\n' ' '; }

CURL_LOG="$t/curl.log" CURL_DEAD="$u_fm" GATE_PATH="$t/mirror:$PATH" row "M1 a dead first mirror falls through to the next, whose payload is hashed" 2 "sha256 mismatch for the download from $u_kr" "$t/empty" --build "$t/m1"
[ "$(mirror_urls)" = "$u_fm $u_kr " ] || fail "M1 mirrors tried: $(mirror_urls)"
[ ! -e "$t/m1/bash-3.2.57.tar.gz" ] || fail "M1 a wrong-hash download was stored"

rm -f "$t/curl.log"
CURL_LOG="$t/curl.log" CURL_DEAD="$u_fm $u_kr $u_gn" GATE_PATH="$t/mirror:$PATH" row "M2 every mirror dead is a refusal" 2 "cannot fetch bash-3.2.57 from any mirror" "$t/empty" --build "$t/m2"
[ "$(mirror_urls)" = "$u_fm $u_kr $u_gn " ] || fail "M2 mirrors tried: $(mirror_urls)"
[ ! -e "$t/m2/bash-3.2.57.tar.gz" ] || fail "M2 a tarball appeared"

rm -f "$t/curl.log"
CURL_LOG="$t/curl.log" CURL_DEAD="" GATE_PATH="$t/mirror:$PATH" row "M3 a wrong-hash mirror is refused, never skipped" 2 "sha256 mismatch for the download from $u_fm" "$t/empty" --build "$t/m3"
[ "$(mirror_urls)" = "$u_fm " ] || fail "M3 a later mirror was tried after a hash mismatch: $(mirror_urls)"
[ ! -e "$t/m3/bash-3.2.57.tar.gz" ] || fail "M3 a wrong-hash download was stored"

unbounded="$(grep -vc -E -- ' --connect-timeout 15 --max-time 60 --retry 2 --retry-max-time 60 -o ' "$t/curl.log.all")"
if [ -s "$t/curl.log.all" ] && [ "$unbounded" -eq 0 ]; then
    echo "ok   M4 every fetch is time-bounded"
else
    fail "M4 a curl request ran without --connect-timeout 15 --max-time 60 --retry 2 --retry-max-time 60 ($unbounded of them)"
fi
rm -f "$t/shim/curl"

row "U5 a broken parser is refused" 2 "rejected the valid control (rc=127)" "$t/empty" --bash "$t/stub-127"
GIT_CEILING_DIRECTORIES="$t" row "U6 outside a git repo is refused" 2 "cannot list tracked files" "$t/plain" --bash "$t/stub-smart"
row "U7 an empty sweep is refused" 2 "swept no tracked files" "$t/empty" --bash "$t/stub-smart"

mkdir -p "$t/bin" "$t/dot" || exit 1
cp "$t/stub-smart" "$t/bin/b32stub" || exit 1
repo "$t/one"
echo ':' >"$t/one/ok.sh"
git -C "$t/one" add ok.sh || exit 1
GATE_PATH="$t/bin:$PATH" row "U9 a bare parser name is pinned to its path" 0 "bash 3.2 at $t/bin/b32stub" "$t/one" --bash b32stub

mkdir -p "$t/one/bin" || exit 1
cp "$t/stub-smart" "$t/one/bin/b32rel" || exit 1
GATE_PATH="bin:$PATH" row "U9b a relative PATH hit is made absolute" 0 "bash 3.2 at $t/one/bin/b32rel" "$t/one" --bash b32rel

GIT_INDEX_FILE=nonexistent row "U13 an inherited index env does not empty the sweep" 0 "checked=1 bad=0" "$t/one" --bash "$t/stub-smart"

cp "$t/stub-smart" "$t/one/shopt" || exit 1
row "U14 a builtin name is never turned into a local file" 2 "cannot find shopt" "$t/one" --bash shopt

repo "$t/gb"
mkdir -p "$t/gb/s/bin" "$t/gb/bin" || exit 1
echo ':' >"$t/gb/ok.sh"
git -C "$t/gb" add ok.sh || exit 1
printf '#!/bin/sh\nexec "%s" "$@"\n' "$(command -v git)" >"$t/gb/s/bin/git"
printf '#!/bin/sh\nexit 1\n' >"$t/gb/bin/git"
chmod +x "$t/gb/s/bin/git" "$t/gb/bin/git" || exit 1
GATE_PATH="bin:$PATH" row "U15 a relative PATH entry cannot switch git during the sweep" 0 "checked=1 bad=0" "$t/gb/s" --bash "$t/stub-smart"

for u in tr wc rm; do
    printf '#!/bin/sh\n: >"%s"\nexit 1\n' "$t/$u-ran" >"$t/gb/bin/$u"
    chmod +x "$t/gb/bin/$u" || exit 1
done
GATE_PATH="bin:$PATH" row "U17 a relative PATH entry cannot switch tr, wc or rm during the sweep" 0 "checked=1 bad=0" "$t/gb/s" --bash "$t/stub-smart"
for u in tr wc rm; do
    [ ! -e "$t/$u-ran" ] || fail "U17 the repository's bin/$u ran"
done

mkdir -p "$t/nlbin" || exit 1
cp "$t/stub-smart" "$t/nlbin/b32nl" || exit 1
cp "$t/stub5" "$t/nlbin/b32nl"$'\n' || exit 1
GATE_PATH="$t/nlbin:$PATH" row "U16 a trailing newline in a parser name never selects the newline-free sibling" 2 "not bash 3.2: 5.3" "$t/one" --bash $'b32nl\n'

repo "$t/tl"
mkdir -p "$t/tl/~/bin" "$t/home" || exit 1
echo ':' >"$t/tl/ok.sh"
git -C "$t/tl" add ok.sh || exit 1
printf '#!/bin/sh\n: >"%s"\nexit 1\n' "$t/tilde-ran" >"$t/tl/~/bin/git"
chmod +x "$t/tl/~/bin/git" || exit 1
# shellcheck disable=SC2088,SC2147 # the unexpanded ~ in PATH is the case under test
HOME="$t/home" GATE_PATH='~/bin:/usr/bin:/bin' row "U18a a tilde PATH entry never selects a literal ~ directory in the checkout" 0 "checked=1 bad=0" "$t/tl" --bash "$t/stub-smart"
[ ! -e "$t/tilde-ran" ] || fail "U18a the repository's ~/bin/git ran"

repo "$t/rt"
mkdir -p "$t/rt/s/reltmp" "$t/rt/reltmp" || exit 1
echo ':' >"$t/rt/ok.sh"
echo keep >"$t/rt/reltmp/keep"
git -C "$t/rt" add ok.sh || exit 1
TMPDIR=reltmp row "U18b a relative TMPDIR keeps its meaning from a subdirectory" 0 "checked=1 bad=0" "$t/rt/s" --bash "$t/stub-smart"
[ -z "$(ls -A "$t/rt/s/reltmp")" ] || fail "U18b the temp dir was left behind"
[ "$(ls -A "$t/rt/reltmp")" = keep ] || fail "U18b the checkout's reltmp was touched"

stub stub-dot <<'EOF'
[ "$1" = -c ] && { echo 3.2; exit 0; }
for f in "$@"; do :; done
case "$f" in /* | ./*) ;; *) exit 127 ;; esac
grep -qF 'case a in a)' "$f" || exit 0
echo "$f: line 1: syntax error near unexpected token" >&2
exit 2
EOF
repo "$t/dot"
echo ':' >"$t/dot/ok.sh"
git -C "$t/dot" add ok.sh || exit 1
row "U10 a tracked path is never looked up on PATH" 0 "checked=1 bad=0" "$t/dot" --bash "$t/stub-dot"

repo "$t/sn"
echo ':' >"$t/sn/syntax error.sh"
git -C "$t/sn" add "syntax error.sh" || exit 1
row "U11 a parser dying on a file named like a syntax error is refused" 2 "parser failed on syntax error.sh (rc=127)" "$t/sn" --bash "$t/stub-synname"

real_git="$(command -v git)" || exit 1
printf '#!/bin/sh\ncase " $* " in *" ls-files "*) exit 1 ;; esac\nexec "%s" "$@"\n' "$real_git" >"$t/shim/git"
chmod +x "$t/shim/git" || exit 1
GATE_PATH="$t/shim:$PATH" row "U8 a failed ls-files is refused" 2 "cannot list tracked files (rc=1)" "$t/empty" --bash "$t/stub-smart"

repo "$t/ut"
echo ':' >"$t/ut/ok.sh"
echo ':' >"$t/ut/bad.sh"
git -C "$t/ut" add ok.sh bad.sh || exit 1
mkdir -p "$t/shim2" || exit 1
printf '#!/bin/sh\ncase " $* " in *" ls-files "*) printf "ok.sh\\000bad.sh"; exit 0 ;; esac\nexec "%s" "$@"\n' "$real_git" >"$t/shim2/git"
chmod +x "$t/shim2/git" || exit 1
GATE_PATH="$t/shim2:$PATH" row "U12 an unterminated final record in the file list is refused" 2 "unterminated entry in tracked file list" "$t/ut" --bash "$t/stub-smart"

if [ -z "$bash32" ]; then
    echo "SKIP real-bash-3.2 rows: no bash 3.2 found"
else
    repo "$t/g"
    cat >"$t/g/ok.sh" <<'EOF'
x=$(case a in (a) echo y;; esac)
body() { cat <<'IN'
it's `fine`
IN
}
y=$(body)
EOF
    git -C "$t/g" add ok.sh || exit 1
    row "G1 both fixed shapes parse" 0 "self-check: bash 3.2 at" "$t/g" --bash "$bash32"
    last "G1 count" "checked=1 bad=0"

    printf '%s\n' 'x=$''(case a in a) echo;; esac)' >"$t/g/red.sh"
    row "G4 an untracked file is out of scope" 0 "checked=1 bad=0" "$t/g" --bash "$bash32"
    git -C "$t/g" add red.sh || exit 1
    row "G2 a bare case pattern fails" 1 "FAIL red.sh: " "$t/g" --bash "$bash32"
    last "G2 count" "checked=2 bad=1"

    cat >"$t/g/hd.sh" <<'EOF'
x=$(cat <<'IN'
`
IN
)
EOF
    git -C "$t/g" add hd.sh || exit 1
    row "G3 a backtick heredoc in a substitution fails" 1 "FAIL hd.sh: " "$t/g" --bash "$bash32"
    last "G3 count" "checked=3 bad=2"
    if [ "$(printf '%s\n' "$out" | grep '^FAIL ' | cut -d: -f1 | tr '\n' ' ')" = "FAIL hd.sh FAIL red.sh " ]; then
        echo "ok   G3 FAIL lines are in path order"
    else
        fail "G3 FAIL lines are not in path order"
    fi

    row "G5 every tracked .sh of this checkout parses" 0 " bad=0" "$root" --bash "$bash32"

    repo "$t/m"
    echo ':' >"$t/m/missing.sh"
    git -C "$t/m" add missing.sh && rm "$t/m/missing.sh" || exit 1
    row "G6 an unreadable tracked file is refused" 2 "cannot read tracked file missing.sh" "$t/m" --bash "$bash32"

    repo "$t/p"
    printf '%s\n' 'x=$''(case a in a) echo;; esac)' >"$t/p/red.sh"
    git -C "$t/p" add red.sh || exit 1
    GIT_LITERAL_PATHSPECS=1 row "G7 an inherited literal-pathspec env still lists every .sh" 1 "FAIL red.sh: " "$t/p" --bash "$bash32"
    last "G7 count" "checked=1 bad=1"

    repo "$t/n"
    echo ':' >"$t/n/syntax error.sh"
    git -C "$t/n" add "syntax error.sh" && rm "$t/n/syntax error.sh" || exit 1
    row "G8 a missing file named like a syntax error is refused" 2 "cannot read tracked file syntax error.sh" "$t/n" --bash "$bash32"

    repo "$t/nl"
    printf '%s\n' 'x=$''(case a in a) echo;; esac)' >"$t/nl/$(printf 'a\nb.sh')" || exit 1
    git -C "$t/nl" add -A || exit 1
    row "G9 a syntax error in a newline-named file is a FAIL, not a refusal" 1 "checked=1 bad=1" "$t/nl" --bash "$bash32"

    repo "$t/sub"
    mkdir -p "$t/sub/sub" || exit 1
    echo ':' >"$t/sub/ok.sh"
    printf '%s\n' 'x=$''(case a in a) echo;; esac)' >"$t/sub/sub/bad.sh"
    git -C "$t/sub" add ok.sh sub/bad.sh || exit 1
    row "G10 a failing script in a subdirectory is swept" 1 "FAIL sub/bad.sh: " "$t/sub" --bash "$bash32"
    last "G10 count" "checked=2 bad=1"
fi

if [ "$fails" -ne 0 ]; then
    echo "$fails failed"
    exit 1
fi
echo "all passed"
