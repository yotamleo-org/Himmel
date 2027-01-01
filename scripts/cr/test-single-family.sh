#!/usr/bin/env bash
# Promise: the single review family resolves only from the operator-owned ~/.himmel/config.json, never from the process env, a worktree overlay or a symlinked config.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$REPO/scripts/handover/single-family.sh"
WORK="$(mktemp -d -t single-family-test.XXXXXX)" || { echo "FAIL - mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT
FAILS=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1 (got '$2', want '$3')" >&2; FAILS=$((FAILS+1)); fi; }

export HOME="$WORK/home" HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$HOME/.himmel"
resolve() { bash "$SUT" 2>/dev/null; }

printf '%s\n' '{"policy":{"CR_SINGLE_FAMILY":"gemini"}}' > "$HOME/.himmel/config.json"
check "S1 config declares gemini" "$(resolve)" "mode=declared family=gemini"

printf '%s\n' '{"policy":{}}' > "$HOME/.himmel/config.json"
check "S2 caller env CR_SINGLE_FAMILY cannot declare" "$(CR_SINGLE_FAMILY=codex CR_FLOOR_FALLBACK=codex-only resolve)" "mode=none family=none"

printf '%s\n' '{"single_family":"claude","panel":[]}' > "$WORK/overlay.json" || { echo "FAIL - S3 overlay setup" >&2; exit 1; }
check "S3 caller env CRITICS_JSON / CRITICS_LOCAL_JSON cannot declare" "$(CRITICS_JSON="$WORK/overlay.json" CRITICS_LOCAL_JSON="$WORK/overlay.json" resolve)" "mode=none family=none"

wt="$WORK/wt"
{ mkdir -p "$wt/scripts/cr" "$wt/scripts/handover" "$wt/scripts/lib" \
    && printf '%s\n' '{"single_family":"claude","CR_SINGLE_FAMILY":"claude","policy":{"CR_SINGLE_FAMILY":"claude"}}' > "$wt/scripts/cr/critics.local.json" \
    && cp "$SUT" "$wt/scripts/handover/single-family.sh" \
    && cp "$REPO/scripts/lib/load-dotenv.sh" "$wt/scripts/lib/"; } || { echo "FAIL - S4 worktree setup" >&2; exit 1; }
check "S4 a worktree critics.local.json overlay cannot declare" "$(bash "$wt/scripts/handover/single-family.sh" 2>/dev/null)" "mode=none family=none"

{ printf '%s\n' '{"policy":{"CR_SINGLE_FAMILY":"claude"}}' > "$WORK/real.json" \
    && rm -f "$HOME/.himmel/config.json" \
    && ln -s "$WORK/real.json" "$HOME/.himmel/config.json"; } || { echo "FAIL - S5 symlink setup" >&2; exit 1; }
check "S5 a symlinked config.json fails closed" "$(resolve)" "mode=none family=none"
rm -f "$HOME/.himmel/config.json"

printf '%s\n' '{"policy":{"CR_SINGLE_FAMILY":"gpt"}}' > "$HOME/.himmel/config.json"
check "S6 an unrecognised family is invalid" "$(resolve)" "mode=invalid family=none"

frepo="$WORK/repo"; o="$WORK/origin.git"
git init -q --bare -b main "$o" || exit 1
git init -q -b main "$frepo" || exit 1
(
    cd "$frepo" || exit 1
    git config user.email t@t.test; git config user.name t; git config commit.gpgsign false
    printf 'a\n' > f; git add f; git commit -qm a
    git remote add origin "$o"; git push -q origin main; git fetch -q origin
    git checkout -q -b br; printf 'b\n' >> f; git commit -qam b
) || exit 1
fb="$(git -C "$frepo" rev-parse main)"; fh="$(git -C "$frepo" rev-parse HEAD)"
fd="$(git -C "$frepo" -c core.abbrev=10 diff --no-color --no-ext-diff "$fb...$fh" | git hash-object --stdin)"
export CR_FLOOR_KEY_DIR="$WORK/keys"
node "$REPO/scripts/handover/claude-floor.mjs" init-key >/dev/null 2>&1 || exit 1
printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"s-1","dispatch_id":"d-1","model":"claude-floor","family":"claude","findings":[]}\n' "$fh" "$fb" "$fd" > "$WORK/art.json"
printf '{"id":"d-1","status":"completed","outcome":{"is_error":false,"session_id":"s-1"}}\n' > "$WORK/row.json"
mkdir -p "$frepo/.git/cr-floor"
node "$REPO/scripts/handover/claude-floor.mjs" sign "$WORK/art.json" "$WORK/row.json" > "$frepo/.git/cr-floor/$fh.json" || exit 1
gate_floor() { (cd "$frepo" && . "$REPO/scripts/lib/review-merge-gate.sh" && if _crg_single_floor "$fh"; then echo "pass:$_CRG_SF_FAMILY"; else echo refused; fi); }
printf '%s\n' '{"policy":{}}' > "$HOME/.himmel/config.json"
check "S7 merge gate: a signed floor artifact with no declared family is not a pass" "$(gate_floor)" "refused"
printf '%s\n' '{"policy":{"CR_SINGLE_FAMILY":"claude"}}' > "$HOME/.himmel/config.json"
check "S8 merge gate: a declared claude family with its signed artifact passes" "$(gate_floor)" "pass:claude"
rm -f "$frepo/.git/cr-floor/$fh.json"
check "S9 merge gate: a declared family with no artifact is refused" "$(gate_floor)" "refused"

printf '%s\n' '{"policy":' > "$HOME/.himmel/config.json"
bash "$SUT" >"$WORK/corrupt.out" 2>/dev/null; rc=$?
check "S10 a corrupt config.json exits non-zero, never mode=none" "$rc:$(cat "$WORK/corrupt.out")" "2:"
rm -f "$HOME/.himmel/config.json"
bash "$SUT" >"$WORK/missing.out" 2>/dev/null; rc=$?
check "S11 a missing config.json is mode=none, exit 0" "$rc:$(cat "$WORK/missing.out")" "0:mode=none family=none"

bash "$REPO/scripts/cr/floor-review.sh" --family >"$WORK/fam.out" 2>"$WORK/fam.err"; rc=$?
check "S12 floor-review --family with no value is a usage error, exit 2" "$rc:$(grep -c usage "$WORK/fam.err")" "2:1"

printf '%s\n' '{"policy":{"CR_SINGLE_FAMILY":"gemini"}}' > "$HOME/.himmel/config.json"
OLD="$REPO/scripts/cr/single-family.sh"
check "S13 the old place gives the same answer" "$(bash "$OLD" 2>&1; echo "rc=$?")" $'mode=declared family=gemini\nrc=0'
mkdir -p "$WORK/fwd/scripts/cr" "$WORK/fwd/scripts/handover" && cp "$OLD" "$WORK/fwd/scripts/cr/" || exit 1
printf '%s\n' 'printf "[%s]" "$@"; exit 7' > "$WORK/fwd/scripts/handover/single-family.sh"
check "S13 the old place hands on every argument and the exit code" "$(bash "$WORK/fwd/scripts/cr/single-family.sh" --bogus "a b" 2>&1; echo "rc=$?")" "[--bogus][a b]rc=7"

if [ "$FAILS" -gt 0 ]; then echo "FAIL test-single-family ($FAILS failures)" >&2; exit 1; fi
echo "PASS test-single-family"
