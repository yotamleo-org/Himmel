#!/usr/bin/env bash
# Promise: config list lanes prints each set lane switch with its value and provenance source, not a placeholder row.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="$HERE/../bin.js"
# shellcheck source=_hermetic-home.sh
. "$HERE/_hermetic-home.sh"
tmp=$(mktemp -d "${_HPROV_BASE%/}/config-list-lanes.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
has() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1 (missing '$2' in: $3)" ;; esac; }
lacks() { case "$3" in *"$2"*) fail "$1 (found '$2' in: $3)" ;; *) pass "$1" ;; esac; }

mkdir -p "$tmp/home" "$tmp/repo/scripts/lanes"
for d in guardrails lib; do ln -s "$HERE/../../$d" "$tmp/repo/scripts/$d"; done
printf '{"lanes":[{"id":"codex-exec","probe":{"kind":"always"}},{"id":"gemini","probe":{"kind":"never"}}]}\n' > "$tmp/repo/scripts/lanes/lanes.local.json"
run() { HOME="$tmp/home" HIMMELCTL_REPO_ROOT="$tmp/repo" HIMMEL_LUNA_CONFIG_PATH="$tmp/config.json" node "$BIN" config list lanes "$@" 2>>"$tmp/err"; }

out=$(run)
has "set-on lane prints value and source" "lanes.codex-exec: on (layer: lanes.local.json)" "$out"
has "set-off lane prints value and source" "lanes.gemini: off (layer: lanes.local.json)" "$out"
lacks "no external placeholder" "external" "$out"
has "json carries the rows" '"path":"lanes.gemini","value":"off","layer":"lanes.local.json"' "$(run --json)"

sel=$(HOME="$tmp/home" HIMMELCTL_REPO_ROOT="$tmp/repo" HIMMEL_LUNA_CONFIG_PATH="$tmp/config.json" node "$BIN" config list lanes.gemini 2>>"$tmp/err")
has "one lane id selects its row" "lanes.gemini: off (layer: lanes.local.json)" "$sel"
lacks "and only its row" "codex-exec" "$sel"

rm "$tmp/repo/scripts/lanes/lanes.local.json"
out=$(run)
has "no overlay: default row" "lanes: (unset) (layer: default)" "$out"
[ "$FAIL" -eq 0 ] || cat "$tmp/err"
echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
