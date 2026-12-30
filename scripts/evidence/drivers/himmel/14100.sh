#!/usr/bin/env bash
# evidence: the worker brief states the background time limits of today
# verify: fix
# mutate: scripts/telegram/brief-blocks.ts::- A background shell command is stopped after 30 minutes by default and runs
# not-shown: the limits of another harness (https://docs.github.com/en/actions)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

block="$(bun -e 'import { composeWaiterBlock } from "./scripts/telegram/brief-blocks"; console.log(composeWaiterBlock())')" || fail "the brief block did not load"
grep -q '30 minutes by default' <<<"$block" || fail "no default limit in the brief"
grep -q 'at most 2 hours' <<<"$block" || fail "no longest limit in the brief"
echo "EVIDENCE-CLAIM holds"
