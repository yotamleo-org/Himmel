#!/usr/bin/env bash
# Promise: adopted-primary.sh matches only a primary checkout that is both on the
# given-scopes list and named in himmel-adapters.json.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/adopted-primary.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/adopted-primary-test.XXXXXX")" || { echo "FAIL: mktemp" >&2; exit 1; }
tmp="$(cd "$tmp" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
fails=0
export HOME="$tmp/home" GIT_CONFIG_NOSYSTEM=1
unset HIMMELCTL_CACHE_DIR HANDOVER_REGISTRY
mkdir -p "$HOME/.claude/himmel"

mkrepo() {
  git init -q "$1" && git -C "$1" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init \
    && git -C "$1" remote add origin "$2"
}
run() {
  local name="$1" want="$2" rc=0
  bash "$SCRIPT" "$3" >/dev/null 2>&1 || rc=$?
  if [ "$rc" = "$want" ]; then echo "ok - $name"; else echo "FAIL - $name: rc=$rc want $want"; fails=$((fails+1)); fi
}

voice=https://github.com/yotamleo-org/himmel-voice.git
mkrepo "$tmp/listed" "$voice"
mkrepo "$tmp/unlisted" "$voice"
mkrepo "$tmp/other" https://github.com/yotamleo-org/not-an-adapter.git
git -C "$tmp/listed" worktree add -q -b wt "$tmp/listed-wt"
printf '{"schemaVersion":1,"targets":{},"given":{"%s":{},"%s":{}}}\n' "$tmp/listed" "$tmp/other" > "$HOME/.claude/himmel/state.json"

run "a listed adapter primary matches" 0 "$tmp/listed"
run "an unlisted adapter primary does not" 1 "$tmp/unlisted"
run "a listed repo outside himmel-adapters.json does not" 1 "$tmp/other"
run "a linked worktree of a listed adapter does not" 1 "$tmp/listed-wt"
printf '{not json' > "$HOME/.claude/himmel/state.json"
run "an unreadable list matches nothing" 1 "$tmp/listed"

[ "$fails" = 0 ] && { echo "PASS - test-adopted-primary.sh"; exit 0; }
echo "FAIL - test-adopted-primary.sh ($fails failure(s))"; exit 1
