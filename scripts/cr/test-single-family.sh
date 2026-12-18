#!/usr/bin/env bash
# Promise: the single review family resolves only from the operator-owned ~/.himmel/config.json, never from the process env, a worktree overlay or a symlinked config.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$REPO/scripts/cr/single-family.sh"
W="$(mktemp -d -t single-family-test.XXXXXX)" || { echo "FAIL - mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
FAILS=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1 (got '$2', want '$3')" >&2; FAILS=$((FAILS+1)); fi; }

export HOME="$W/home" HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$HOME/.himmel"
resolve() { bash "$SUT" 2>/dev/null; }

printf '%s\n' '{"policy":{"CR_SINGLE_FAMILY":"gemini"}}' > "$HOME/.himmel/config.json"
check "S1 config declares gemini" "$(resolve)" "mode=declared family=gemini"

printf '%s\n' '{"policy":{}}' > "$HOME/.himmel/config.json"
check "S2 caller env CR_SINGLE_FAMILY cannot declare" "$(CR_SINGLE_FAMILY=codex CR_FLOOR_FALLBACK=codex-only resolve)" "mode=none family=none"

printf '%s\n' '{"single_family":"claude","panel":[]}' > "$W/overlay.json"
check "S3 caller env CRITICS_JSON / CRITICS_LOCAL_JSON cannot declare" "$(CRITICS_JSON="$W/overlay.json" CRITICS_LOCAL_JSON="$W/overlay.json" resolve)" "mode=none family=none"

wt="$W/wt"
mkdir -p "$wt/scripts/cr"
printf '%s\n' '{"single_family":"claude","CR_SINGLE_FAMILY":"claude","policy":{"CR_SINGLE_FAMILY":"claude"}}' > "$wt/scripts/cr/critics.local.json"
cp "$SUT" "$wt/scripts/cr/single-family.sh"
mkdir -p "$wt/scripts/lib"
cp "$REPO/scripts/lib/load-dotenv.sh" "$wt/scripts/lib/"
check "S4 a worktree critics.local.json overlay cannot declare" "$(bash "$wt/scripts/cr/single-family.sh" 2>/dev/null)" "mode=none family=none"

printf '%s\n' '{"policy":{"CR_SINGLE_FAMILY":"claude"}}' > "$W/real.json"
rm -f "$HOME/.himmel/config.json"
ln -s "$W/real.json" "$HOME/.himmel/config.json"
check "S5 a symlinked config.json fails closed" "$(resolve)" "mode=none family=none"
rm -f "$HOME/.himmel/config.json"

printf '%s\n' '{"policy":{"CR_SINGLE_FAMILY":"gpt"}}' > "$HOME/.himmel/config.json"
check "S6 an unrecognised family is invalid" "$(resolve)" "mode=invalid family=none"

if [ "$FAILS" -gt 0 ]; then echo "FAIL test-single-family ($FAILS failures)" >&2; exit 1; fi
echo "PASS test-single-family"
