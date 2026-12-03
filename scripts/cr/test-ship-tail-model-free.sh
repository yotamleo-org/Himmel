#!/usr/bin/env bash
# Regression guard: the deterministic ship tail
# (merge-on-green.sh, ready-check.sh, tick.sh, check-ci.sh) must never gain a
# headless `claude -p`/`--print`/`--bg` call. See docs/internals/ship-tail-model-free.md
# for the ruling this test encodes.
#
# This test names the ship-tail file set specifically and has no opt-in
# escape, because the invariant it protects is not billing but "this path
# never needs a model."
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$DIR/../.."

SHIP_TAIL_FILES=(
    "scripts/handover/merge-on-green.sh"
    "scripts/handover/chief-kit/ready-check.sh"
    "scripts/handover/chief-kit/tick.sh"
    "scripts/check-ci.sh"
)

# Word-bounded `claude ... -p`/`--print`/`--bg` detection. Broadened past an
# immediately-after-`claude` match so a flag appearing after other
# flags on the same invocation (`claude --output-format json -p`) still trips
# it.
PATTERN='(^|[^A-Za-z0-9_-])claude([^A-Za-z0-9_-].*)?[^A-Za-z0-9_-](-p|--print|--bg)($|[^A-Za-z0-9_-])'

pass=0
fail=0
check() {
    # $1 = got  $2 = want  $3 = label
    if [ "$1" = "$2" ]; then
        pass=$((pass + 1))
        echo "PASS: $3"
    else
        fail=$((fail + 1))
        echo "FAIL: $3 -- got '$1' want '$2'"
    fi
}

if ! tmp="$(mktemp -d -t test-ship-tail-model-free.XXXXXX)"; then
    echo "FAIL test-ship-tail-model-free -- mktemp -d failed" >&2
    exit 1
fi
trap 'rm -rf "$tmp"' EXIT

# --- RED proof: an injected headless call in a fixture copy of a real
# ship-tail file must trip the pattern, so a future regression here would
# actually fail this test rather than pass vacuously. -----------------------
fixture="$tmp/merge-on-green.sh"
cp "$REPO/scripts/handover/merge-on-green.sh" "$fixture"
printf '\nclaude -p "drive the merge"\n' >>"$fixture"

if grep -En "$PATTERN" -- "$fixture" >/dev/null 2>&1; then
    got="matched"
else
    got="no-match"
fi
check "$got" "matched" "T1 injected headless call in fixture is caught"

# --- RED proof: a headless call split across a backslash-continued line
# (`claude \` / `  -p ...`) is invisible to line-based grep, so the per-line
# check alone would pass it vacuously; the continuation-joined fallback below
# must catch it. ------------------------------------------------------------
fixture2="$tmp/tick.sh"
cp "$REPO/scripts/handover/chief-kit/tick.sh" "$fixture2"
printf '\nclaude \\\n  -p "drive the merge"\n' >>"$fixture2"

if joined2="$(sed -e ':a' -e 'N' -e '$!ba' -e 's/\\\n/ /g' -- "$fixture2")"; then
    # pipefail-ok: capture full grep output (no -q) instead of piping into
    # `grep -q` — under `set -o pipefail`, `grep -q`'s early exit on first
    # match SIGPIPEs the producer, and the pipeline status can then reflect
    # the producer's SIGPIPE exit rather than grep's own match.
    match2="$(printf '%s\n' "$joined2" | grep -E "$PATTERN")"
    if [ -n "$match2" ]; then
        got2="matched"
    else
        got2="no-match"
    fi
else
    got2="sed-error"
fi
check "$got2" "matched" "T3 line-continuation-split headless call in fixture is caught"

# --- Real assertion: none of the named ship-tail files contain a headless
# call today. -----------------------------------------------------------
violations=()
for f in "${SHIP_TAIL_FILES[@]}"; do
    path="$REPO/$f"
    if [ ! -f "$path" ]; then
        violations+=("$f:missing")
        continue
    fi
    grep_out="$(grep -En "$PATTERN" -- "$path" 2>&1)"
    grep_rc=$?
    if [ "$grep_rc" -eq 2 ]; then
        violations+=("$f:grep-error:$grep_out")
    elif [ "$grep_rc" -eq 0 ]; then
        while IFS=: read -r line_no _; do
            [ -z "$line_no" ] && continue
            violations+=("$f:$line_no")
        done <<<"$grep_out"
    else
        # rc=1 (no single-line match): a call can still be split across a
        # backslash-continued line, invisible to line-based grep — collapse
        # only genuine continuations (not every line) and re-check, so
        # unrelated `claude`/`-p` mentions elsewhere in the file can't pair up
        # into a false positive.
        if ! joined="$(sed -e ':a' -e 'N' -e '$!ba' -e 's/\\\n/ /g' -- "$path")"; then
            violations+=("$f:sed-error")
            continue
        fi
        # pipefail-ok: same capture-not-`-q` fix as above.
        match="$(printf '%s\n' "$joined" | grep -E "$PATTERN")"
        grep_rc2=$?
        if [ "$grep_rc2" -eq 2 ]; then
            violations+=("$f:grep-error")
        elif [ -n "$match" ]; then
            violations+=("$f:line-continuation-split")
        fi
    fi
done

if [ "${#violations[@]}" -eq 0 ]; then
    got="clean"
else
    got="${violations[*]}"
fi
check "$got" "clean" "T2 ship-tail files stay model-free"

judge_body() {
    sed -n '/^export function judgeFor(/,/^}/p' -- "$1" | tr '\n' '~'
}
launch_argv() {
    # shellcheck disable=SC2016
    sed -e ':a' -e 'N' -e '$!ba' -e 's/\\\n//g' -- "$1" | grep -F 'release rm-run "$rm_rel"'
}
judge_state() {
    if [ "$(judge_body "$1")" = 'export function judgeFor(_ctx: Ctx): Judge {~  return doorJudge;~}~' ]; then echo door; else echo other; fi
}
launch_state() {
    local out n
    out="$(launch_argv "$1")"
    n="$(printf '%s\n' "$out" | grep -c .)"
    if [ "$n" -lt 2 ]; then echo "found-$n-launches"; return; fi
    if grep -Eiq -- '(--[a-z-]*(model|judge)|[A-Z_]*(MODEL|JUDGE)[A-Z_]*=)' <<<"$out"; then echo model-flag; else echo clean; fi
}

differs() {
    cmp -s -- "$1" "$2"
    case $? in 0) echo same ;; 1) echo changed ;; *) echo cmp-error ;; esac
}

REL_TS="$REPO/scripts/jira/src/commands/release.ts"
TICK="$REPO/scripts/handover/chief-kit/tick.sh"
check "$(judge_state "$REL_TS")" "door" "T4 judgeFor returns doorJudge"
check "$(launch_state "$TICK")" "clean" "T5 the tick's rm-run launches pass no model option"

mut_judge="$tmp/release.ts"
sed 's/^  return doorJudge;$/  return claudeJudge;/' "$REL_TS" >"$mut_judge"
check "$(differs "$REL_TS" "$mut_judge")" "changed" "T6a the judgeFor mutant differs from the original"
check "$(judge_state "$mut_judge")" "other" "T6 a judgeFor that returns another judge is caught"

mut_tick="$tmp/tick-mut.sh"
bs="$(printf '\134')"
# shellcheck disable=SC2016
printf '%s\n' 's/release rm-run "\$rm_rel"/release rm-run "$rm_rel" '"$bs$bs$bs" '--model opus/' >"$tmp/mut.sed"
sed -f "$tmp/mut.sed" "$TICK" >"$mut_tick"
check "$(differs "$TICK" "$mut_tick")" "changed" "T7a the launch mutant differs from the original"
check "$(launch_state "$mut_tick")" "model-flag" "T7 a model flag on the tick's rm-run launch is caught"

[ "$fail" -eq 0 ] && echo "PASS test-ship-tail-model-free ($pass/$((pass + fail)))"
[ "$fail" -eq 0 ] || { echo "FAIL test-ship-tail-model-free ($fail/$((pass + fail)) failed)"; exit 1; }
