#!/usr/bin/env bash
# Promise: _cmg_gh_opt reads a gh flag value, its token offset and the api endpoint the way gh parses them.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib/nwo.sh
. "$HERE/nwo.sh" || exit 2
fails=0
T=$'\t'

check() {
    if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi
}

opt() {
    local name=$1 want=$2 wantrc=$3 out rc
    shift 4
    out=$(_cmg_gh_opt "$@")
    rc=$?
    check "$name: output" "$out" "$want"
    check "$name: rc" "$rc" "$wantrc"
}

C=_CMG_GH_ISSUE_CREATE_VFLAGS
A=_CMG_GH_API_VFLAGS

opt "separate short" "1${T}a/b" 0 -- "$C" -R --repo -R a/b
opt "attached short" "0${T}a/b" 0 -- "$C" -R --repo -Ra/b
opt "attached long" "0${T}a/b" 0 -- "$C" -R --repo --repo=a/b
opt "separate long" "1${T}a/b" 0 -- "$C" -R --repo --repo a/b
opt "short equals form" "0${T}a/b" 0 -- "$C" -R --repo -R=a/b
opt "last wins" "3${T}a/b" 0 -- "$C" -R --repo -R x/y -R a/b
opt "last wins across short and long" "3${T}a/b" 0 -- "$C" -R --repo -R x/y --repo a/b
opt "value after the verb" "4${T}a/b" 0 -- "$C" -R --repo create -t x -R a/b
opt "title long" "1${T}my title" 0 -- "$C" -t --title --title "my title"
opt "title attached" "0${T}my title" 0 -- "$C" -t --title "--title=my title"
opt "-- ends options" "" 1 -- "$C" -R --repo -t x -- -R a/b
opt "missing value at the end" "" 2 -- "$C" -R --repo -t x -R
opt "empty attached value" "" 2 -- "$C" -R --repo --repo=
opt "later missing value wins" "" 2 -- "$C" -R --repo -R a/b -R
opt "absent flag" "" 1 -- "$C" -R --repo -t x
opt "no words" "" 1 -- "$C" -R --repo
opt "another flag value is skipped" "3${T}a/b" 0 -- "$C" -R --repo -t x -R a/b
opt "a header value that looks like a flag is skipped" "3${T}POST" 0 -- "$A" -X --method -H -X -X POST
opt "a value that looks like a flag is a value" "1${T}-R" 0 -- "$C" -t --title -t -R
opt "recover consumes its value" "3${T}a/b" 0 -- "$C" -R --repo --recover x -R a/b
for f in --attach --blocked-by --blocking --parent --type; do
    opt "N1 $f consumes a repo-looking value" "1${T}a/b" 0 -- "$C" -R --repo -R a/b "$f" --repo=x/y
    opt "N1 $f attached value is one word" "1${T}a/b" 0 -- "$C" -R --repo -R a/b "$f=--repo=x/y"
done
opt "bool flag takes no value" "2${T}a/b" 0 -- "$C" -R --repo --web -R a/b
opt "clustered short flags" "1${T}a/b" 0 -- "$C" -R --repo -wR a/b
opt "method short" "1${T}POST" 0 -- "$A" -X --method -X POST
opt "method attached short" "0${T}POST" 0 -- "$A" -X --method -XPOST
opt "method attached long" "0${T}post" 0 -- "$A" -X --method --method=post

opt "endpoint first word" "0${T}repos/a/b/issues" 0 -- "$A" - - repos/a/b/issues
opt "endpoint past a header" "2${T}repos/a/b/issues" 0 -- "$A" - - -H "Accept: x" repos/a/b/issues
opt "endpoint past a flag value and bool flag" "3${T}repos/a/b/issues" 0 -- "$A" - - --paginate -X POST repos/a/b/issues
opt "endpoint after --" "2${T}repos/a/b/issues" 0 -- "$A" - - --paginate -- repos/a/b/issues
opt "no endpoint" "" 1 -- "$A" - - -X POST
opt "endpoint attached header" "1${T}repos/a/b/issues" 0 -- "$A" - - -HAccept:x repos/a/b/issues

opt "field -f" "1${T}a" 0 -- --field title "$A" -f title=a
opt "field -F" "1${T}a" 0 -- --field title "$A" -F title=a
opt "field --field" "1${T}a" 0 -- --field title "$A" --field title=a
opt "field --raw-field=" "0${T}a" 0 -- --field title "$A" --raw-field=title=a
opt "field --field=" "0${T}a" 0 -- --field title "$A" --field=title=a
opt "field attached short" "0${T}a" 0 -- --field title "$A" -ftitle=a
opt "field last wins across the family" "3${T}b" 0 -- --field title "$A" -f title=a -F title=b
opt "field typed beats a later raw field" "1${T}a" 0 -- --field title "$A" -F title=a -f title=b
opt "field last typed beats a later raw field" "3${T}b" 0 -- --field title "$A" -F title=a -F title=b -f title=c
opt "field another key alone" "" 1 -- --field title "$A" -f body=x
opt "field earlier title survives a later body" "1${T}a" 0 -- --field title "$A" -f title=a -f body=x
opt "field star finds any field" "1${T}x" 0 -- --field '*' "$A" -f body=x
opt "field star with no field" "" 1 -- --field '*' "$A" -X POST
opt "field missing value" "" 2 -- --field title "$A" -f
opt "field value past a header" "3${T}a" 0 -- --field title "$A" -H x -f title=a
opt "field file value kept as is" "1${T}@t.txt" 0 -- --field title "$A" -F title=@t.txt
opt "field value with equals" "1${T}a=b" 0 -- --field title "$A" -f title=a=b

[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo "all passed"
