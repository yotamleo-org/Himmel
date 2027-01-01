#!/usr/bin/env bash
# check-bash32-parse.sh --bash <bash 3.2> | --build <dir>: `bash -n` every tracked *.sh of the cwd's git top level.
# Exit 0 all parse; 1 one does not; 2 refused (usage, build, self-check, enumeration, non-syntax parser failure).
# bash 3.2-safe; --build fetches and verifies the pinned source and leaves <dir>/bash.
# shellcheck disable=SC2016 # single-quoted text is fixture source, expanded later
set -u

BASH32_SHA256=3fa9daf85ebf35068f090ce51283ddeeb3c75eb5bc70b1a4a7cb05868bfe06a4
BASH32_URLS="https://ftpmirror.gnu.org/gnu/bash/bash-3.2.57.tar.gz https://mirrors.kernel.org/gnu/bash/bash-3.2.57.tar.gz https://ftp.gnu.org/gnu/bash/bash-3.2.57.tar.gz"

refuse() { echo "check-bash32-parse: $1" >&2; exit 2; }
usage() { refuse "usage: check-bash32-parse.sh --bash <path> | --build <dir>"; }

pin() {
    pinned="$(type -P "$1" && printf x)" || refuse "cannot find $1"
    pinned=${pinned%x}
    pinned=${pinned%$'\n'}
    [ -f "$pinned" ] && [ -x "$pinned" ] || refuse "cannot find $1"
}

case "$0" in
    */*) self_dir=${0%/*} ;;
    *) self_dir=. ;;
esac
lib="$(CDPATH='' cd -- "$self_dir/../lib" && pwd && printf x)" || refuse "cannot find scripts/lib"
lib=${lib%x}
lib=${lib%$'\n'}
# shellcheck source=../lib/prim.sh
. "$lib/prim.sh" || refuse "cannot load scripts/lib/prim.sh"
# shellcheck source=../lib/sha256-bin.sh
. "$lib/sha256-bin.sh" || refuse "cannot load scripts/lib/sha256-bin.sh"
# shellcheck source=../lib/git-clean.sh
. "$lib/git-clean.sh" || refuse "cannot load scripts/lib/git-clean.sh"
git_env_scrub

[ "$#" -eq 2 ] && [ -n "$2" ] || usage
case "$1" in
    --bash | --build) ;;
    *) usage ;;
esac

pin git
git_bin=$pinned
pin tr
tr_bin=$pinned
pin wc
wc_bin=$pinned
pin rm
rm_bin=$pinned

work="$(tmpdir)" || refuse "cannot make a temp dir"
trap '"$rm_bin" -rf "$work"' EXIT

build() {
    local dir="$1" tarball got url
    case ":$PATH:" in *::* | *:[^/]*) refuse "--build requires absolute PATH entries" ;; esac
    mkdir -p -- "$dir" || refuse "cannot make $dir"
    dir="$(CDPATH='' cd -- "$dir" && pwd && printf x)" || refuse "cannot enter $1"
    dir=${dir%x}
    dir=${dir%$'\n'}
    tarball="$dir/bash-3.2.57.tar.gz"
    if [ ! -f "$tarball" ]; then
        for url in $BASH32_URLS; do
            if curl -fsSL --connect-timeout 15 --max-time 60 --retry 2 --retry-max-time 60 -o "$work/fetched" "$url"; then
                got="$(sha256_hex "$work/fetched")" || refuse "cannot hash the download from $url"
                [ "$got" = "$BASH32_SHA256" ] || refuse "sha256 mismatch for the download from $url"
                mv "$work/fetched" "$tarball" || refuse "cannot store $tarball"
                break
            fi
            echo "check-bash32-parse: cannot fetch $url" >&2
            "$rm_bin" -f "$work/fetched"
        done
        [ -f "$tarball" ] || refuse "cannot fetch bash-3.2.57 from any mirror"
    fi
    got="$(sha256_hex "$tarball")" || refuse "cannot hash $tarball"
    [ "$got" = "$BASH32_SHA256" ] || refuse "sha256 mismatch for $tarball"
    tar -xzf "$tarball" -C "$work" || refuse "cannot unpack $tarball"
    if ! (
        CDPATH='' cd -- "$work/bash-3.2.57" || exit 1
        ./configure --without-bash-malloc CC="gcc -O1 -std=gnu89 -Wno-implicit-function-declaration -Wno-implicit-int -Wno-incompatible-pointer-types -Wno-int-conversion" &&
            make bash
    ) >"$work/build.log" 2>&1; then
        tail -n 40 "$work/build.log" >&2
        refuse "building bash 3.2.57 failed"
    fi
    "$rm_bin" -f "$dir/bash" ||refuse "cannot remove a stale $dir/bash"
    cp "$work/bash-3.2.57/bash" "$dir/bash" || refuse "the build produced no bash"
    bash32="$dir/bash"
}

if [ "$1" = --build ]; then
    build "$2"
else
    bash32="$2"
    case "$bash32" in
        */*) ;;
        *)
            bash32="$(type -P -- "$bash32" && printf x)" || refuse "cannot find $2"
            bash32=${bash32%x}
            bash32=${bash32%$'\n'}
            case "$bash32" in
                */*) ;;
                *) refuse "cannot find $2" ;;
            esac
            ;;
    esac
    case "$bash32" in
        /*) ;;
        *) bash32="$PWD/$bash32" ;;
    esac
    [ -f "$bash32" ] && [ -x "$bash32" ] || refuse "cannot find $2"
fi

# swallow-ok: a parser that cannot run the probe is refused on the next two lines
version="$("$bash32" -c 'echo "${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}"' </dev/null 2>/dev/null)"
rc=$?
[ "$rc" -eq 0 ] || refuse "not bash 3.2: rc=$rc"
[ "$version" = 3.2 ] || refuse "not bash 3.2: $version"

parse() {
    err="$(export LC_ALL=C; "$bash32" -n -- "$1" </dev/null 2>&1 >/dev/null)"
    rc=$?
    is_syntax=0
    local rest="${err#"$1: "}" first
    if [ "$rest" != "$err" ]; then
        first="${rest%%$'\n'*}"
        case "$first" in
            'line '[0-9]*': '*'syntax error'* | 'line '[0-9]*': '*'unexpected EOF'*) [ "$rc" -eq 2 ] && is_syntax=1 ;;
        esac
    fi
}

printf '%s\n' 'x=$(case a in (a) echo y;; esac)' >"$work/valid.sh" || refuse "cannot write the valid control"
printf '%s\n' 'x=$''(case a in a) echo;; esac)' >"$work/red.sh" || refuse "cannot write the RED control"
parse "$work/valid.sh"
[ "$rc" -eq 0 ] || refuse "bash at $bash32 rejected the valid control (rc=$rc)"
parse "$work/red.sh"
[ "$rc" -ne 0 ] || refuse "bash at $bash32 accepted the RED control"
[ "$is_syntax" -eq 1 ] || refuse "bash at $bash32 failed the RED control without a syntax error (rc=$rc)"
echo "self-check: bash 3.2 at $bash32; valid control ok; RED control rejected"

top="$("$git_bin" rev-parse --show-toplevel && printf x)"
rc=$?
[ "$rc" -eq 0 ] || refuse "cannot list tracked files (rc=$rc)"
top=${top%x}
top=${top%$'\n'}
unset GIT_LITERAL_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_GLOB_PATHSPECS GIT_ICASE_PATHSPECS
"$git_bin" -C "$top" ls-files -z -- '*.sh' >"$work/files"
rc=$?
[ "$rc" -eq 0 ] || refuse "cannot list tracked files (rc=$rc)"

[ -r "$work/files" ] || refuse "cannot read the tracked file list"
"$tr_bin" -cd '\0' <"$work/files" >"$work/nuls" || refuse "cannot count tracked files"
expected="$("$wc_bin" -c <"$work/nuls")" || refuse "cannot count tracked files"
expected=$((expected + 0))

checked=0
bad=0
file=""
while IFS= read -r -d '' file; do
    checked=$((checked + 1))
    [ -f "$top/$file" ] && [ -r "$top/$file" ] || refuse "cannot read tracked file $file"
    parse "$top/$file"
    [ "$rc" -eq 0 ] && continue
    [ "$is_syntax" -eq 1 ] || refuse "parser failed on $file (rc=$rc)"
    bad=$((bad + 1))
    msg=${err#"$top/"}
    echo "FAIL $file: ${msg%%$'\n'*}"
done <"$work/files"
[ -z "$file" ] || refuse "unterminated entry in tracked file list"
[ "$checked" -eq "$expected" ] || refuse "swept $checked of $expected tracked files"
[ "$checked" -gt 0 ] || refuse "swept no tracked files"

echo "checked=$checked bad=$bad"
[ "$bad" -eq 0 ]
