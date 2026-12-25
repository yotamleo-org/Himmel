#!/usr/bin/env bash
# Promise: chief-thread.sh names only an active T3 chief's thread.
# shellcheck disable=SC2015
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CT="$HERE/chief-thread.sh"
command -v jq >/dev/null 2>&1 || { echo "skip - test-chief-thread.sh: needs jq"; exit 0; }
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
T="$(tmpdir)" || { echo "FAIL: tmpdir failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

export CP_STATE_DIR="$T/cp"; mkdir -p "$CP_STATE_DIR"
cat > "$CP_STATE_DIR/chief-target.json" <<'JSON'
{"v":1,"chiefs":{
 "chief-a":{"mode":"t3","state":"active","threadId":"thr-a","doc":"/d/a.md","primary":true},
 "chief-b":{"mode":"t3","state":"active","threadId":"thr-b","doc":"/d/b.md"},
 "chief-old":{"mode":"t3","state":"retired","threadId":"thr-old","doc":"/d/old.md"},
 "chief-native":{"mode":"native","state":"active","doc":"/d/n.md"}}}
JSON
run() { out="$(bash "$CT" "$@" 2>/dev/null)"; rc=$?; }

run --name chief-b;           check "a name finds its thread" "$rc $out" "0 thr-b"
run --doc /d/a.md;            check "a doc finds its thread" "$rc $out" "0 thr-a"
run;                          check "no flag keeps the one primary chief" "$rc $out" "0 thr-a"
run --name chief-b --with-doc; check "--with-doc adds the registered doc" "$rc $out" "0 thr-b$(printf '\t')/d/b.md"
run --name chief-old;         check "a retired chief is not matched" "$rc" "3"
run --name chief-native;      check "a native chief has no thread to name" "$rc" "3"
run --name nobody;            check "an unknown name is no match" "$rc" "3"
run --doc "";                  check "an empty doc is a usage error, not the primary" "$rc" "2"
mkdir -p "$T/real"; : > "$T/real/h.md"; ln -s "$T/real" "$T/linked"
jq --arg d "$T/linked/h.md" '.chiefs["chief-b"].doc = $d' "$CP_STATE_DIR/chief-target.json" > "$T/keep.json"
mkdir -p "$T/link-cp"; cp "$T/keep.json" "$T/link-cp/chief-target.json"
CP_STATE_DIR="$T/link-cp" run --doc "$T/real/h.md"; check "a doc registered through a linked folder is found by its real path" "$rc $out" "0 thr-b"
run --bogus x;                check "an unknown flag is a usage error" "$rc" "2"
run --name;                   check "a flag with no value is a usage error" "$rc" "2"
jq '.chiefs["chief-b"].primary = true' "$CP_STATE_DIR/chief-target.json" > "$T/two.json"
CP_STATE_DIR="$T/two" run; check "an unreadable registry is rc 4" "$rc" "4"
mkdir -p "$T/two"; cp "$T/two.json" "$T/two/chief-target.json"
CP_STATE_DIR="$T/two" run; check "two primaries are not guessed between" "$rc" "3"
jq '.chiefs["chief-b"].threadId = "thr-a"' "$T/two.json" > "$T/two/chief-target.json"
CP_STATE_DIR="$T/two" run; check "two primaries on one thread are still two" "$rc" "3"
: > "$CP_STATE_DIR/chief-target.json"
run --name chief-a;           check "an empty registry is rc 4" "$rc" "4"
cat "$T/two.json" "$T/two.json" > "$CP_STATE_DIR/chief-target.json"
run --name chief-a;           check "two snapshots in one file are rc 4" "$rc" "4"
echo '{not json' > "$CP_STATE_DIR/chief-target.json"
run --name chief-a;           check "a garbled registry is rc 4" "$rc" "4"

[ "$fails" -eq 0 ] && echo "test-chief-thread: all rows ok" || { echo "test-chief-thread: $fails FAILED"; exit 1; }
