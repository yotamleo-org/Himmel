#!/usr/bin/env bash
# evidence: started with an empty BRIDGE_ROOT in an empty folder, the chief route sender leaves that folder empty and queues its line in the default bridge folder under the home folder (https://github.com/yotamleo-org/Himmel)
# not-shown: Telegram and the network; the line is only queued on disk (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/telegram/bus.ts::export const defaultRoot
# tools: bun
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-14434.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/cwd" || fail "fixture folders"
printf '{"allowFrom":["555"]}\n' >"$w/access.json"

echo "1. the sender with an empty BRIDGE_ROOT, started in an empty folder"
rc=0
(cd "$w/cwd" && env -u HIMMEL_TEST_FIXTURE -u NODE_ENV HOME="$w/home" BRIDGE_ROOT="" TELEGRAM_ACCESS_PATH="$w/access.json" \
    timeout 30 bun "$tree/scripts/telegram/chief-route.ts" reply --kind merge-blocked 555 "a made-up line") >"$w/out" 2>&1 || rc=$?
echo "exit $rc"
cat "$w/out"
echo "2. files in the current folder:"
(cd "$w/cwd" && find . -type f | sort)
echo "3. number of queued files under the home folder:"
(cd "$w/home" && find . -type f -name '*.jsonl' | wc -l)
[ "$rc" -eq 0 ] || fail "the sender did not end well"
[ -z "$(find "$w/cwd" -mindepth 1)" ] || fail "the sender wrote into the current folder"
box="$(find "$w/home" -type f -name outbox.jsonl -path '*__chat__*' -size +0)"
[ -n "$box" ] || fail "no line queued under the home folder"
def="$(cd "$tree/scripts/telegram" && HOME="$w/home" env -u BRIDGE_ROOT bun -e 'import { defaultRoot } from "./bus.ts"; console.log(defaultRoot())')" || fail "no default bridge folder"
case "$box" in "$def"/*) ;; *) fail "the line is not in the default bridge folder" ;; esac
echo "EVIDENCE-CLAIM holds"
