#!/usr/bin/env bash
# scripts/release/test-plugin-versions.sh - suite for plugin-versions.sh, on a real small repository
# Promise: a release raises exactly the plugins that changed since the last one, and a missing raise is named
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/plugin-versions.sh"
# shellcheck disable=SC1091
. "$HERE/../lib/fixture-tempdir.sh"
tmp="$(fixture_mktemp_dir)" || exit 2
trap 'rm -rf "$tmp"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
R="$tmp/repo" P=marketplace/plugins
git init -q -b main "$R" && cd "$R" || exit 2
plugin() {
    mkdir -p "$P/$1/.claude-plugin" &&
        printf '{\n  "name": "%s",\n  "version": "%s",\n  "keywords": ["a", "b"]\n}\n' "$1" "$2" >"$P/$1/.claude-plugin/plugin.json"
}
save() { git add -A && git commit -q -m "$1" || exit 2; }
run() { rc=0; out=$(bash "$SCRIPT" "$@" 2>&1) || rc=$?; }

plugin changed 0.2.9 && plugin same 1.0.0 && plugin raised 0.1.1 && plugin gone 0.1.0
echo "about plugins" >"$P/README.md"
save start && git tag v1
echo x >"$P/changed/file" && echo x >"$P/raised/file" && plugin raised 0.1.2 && plugin new 0.0.1
echo more >>"$P/README.md"
git rm -q -r "$P/gone"
save work

run check v1 HEAD
check "check: a missing raise ends with 1" "$rc" 1
check "check: names that plugin and no other" "$out" "changed changed since v1 and is still 0.2.9"
run raise v1
check "raise: ends with 0" "$rc" 0
check "raise: raises that plugin and no other" "$out" "changed 0.2.9 -> 0.2.10"
check "raise: one line of one file differs" "$(git diff --numstat | tr '\t' ' ')" "1 1 $P/changed/.claude-plugin/plugin.json"
run raise v1
check "a second raise changes nothing" "$rc|$out" "0|"
save raise
run check v1 HEAD
check "check: all raised ends with 0" "$rc|$out" "0|"
run check v1 HEAD~1
check "check: judges the commit it is given" "$rc" 1

run check nowhere HEAD
check "an unknown release ends with 2" "$rc" 2
run check v1
check "a missing word is a usage error" "$rc" 2
echo '{"name": "same"}' >"$P/same/.claude-plugin/plugin.json"
save broken
run check v1 HEAD
check "a manifest without a number ends with 2" "$rc" 2

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all good"
