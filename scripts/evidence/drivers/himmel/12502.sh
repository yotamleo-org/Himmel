#!/usr/bin/env bash
# verify: feature
# mutate: scripts/t3/t3-send.sh::|| fallback_allowed
# tools: bun
# evidence: an MCP (https://modelcontextprotocol.io) fallback send obeys the escalation policy, a fleet fill obeys a configured build cap, a lane wiring change selects the lane parity suite; the slice 1 reply check and knockout gate still run
# not-shown: a live T3 server, a live fleet, a live chief reply over Telegram (https://core.telegram.org/bots/api), and live pull_request runs of the lane parity suite and the Knockout gate workflow
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
src="$PWD"
w="$(mktemp -d "${HOME:?}/ev-12502.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/tmp"
commit() { git -C "$1" add -A && git -C "$1" -c user.name=ev -c user.email=ev -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm "$2"; }

echo "MCP fallback: the escalation policy decides before the send"
mkdir -p "$w/t3home/userdata"
printf '{"providerInstances":{}}\n' > "$w/t3home/userdata/settings.json"
printf 'hello\n' > "$w/msg"
printf 'again\n' > "$w/msg2"
: > "$w/sends"
cat > "$w/t3" <<EOF
#!/usr/bin/env bash
case "\$1 \$2" in
    "thread list") printf '[{"threadId":"id-a","title":"alpha","status":"idle","settled":false,"latestRunId":"run-1"}]\n' ;;
    "thread show") printf '{"thread":{"threadId":"id-a","title":"alpha","status":"idle","settled":false,"latestRunId":"run-1"},"messages":[]}\n' ;;
    "thread send") cat > /dev/null; echo sent >> "$w/sends" ;;
esac
EOF
chmod +x "$w/t3"
fallback() {
    T3_SEND_BIN="$w/t3" T3_SEND_PROJECT="$w" T3CODE_HOME="$w/t3home" T3_SEND_DB="$w/none.sqlite" T3_SEND_LEDGER="$w/sends.jsonl" \
        T3_SEND_LOCKDIR="$w/locks" HIMMEL_ESCALATION_LEDGER="$w/escalation.jsonl" bash "$src/scripts/t3/t3-send.sh" \
        --mcp-fallback "$1" --caller "$2" --harness claude id-a "$w/$3" 2>&1
}
step() {
    local want="$1" rc=0 out
    shift
    out="$(fallback "$@")" || rc=$?
    printf '  %s %s: rc=%s %s\n' "$1" "$2" "$rc" "$out"
    [ "$rc" -eq "$want" ] || fail "fallback $1 as $2 gave rc $rc, want $want"
}
step 7 none worker msg
step 8 unknown chief msg
[ ! -s "$w/sends" ] || fail "a refused fallback was sent"
step 0 none chief msg
step 8 none chief msg2
[ "$(grep -c . "$w/sends")" -eq 1 ] || fail "the second fallback on one thread was sent"
[ "$(jq -r .ruleId "$w/escalation.jsonl" | tr '\n' ' ')" = "A-worker-self-escalation C-write-state-unknown B-mcp-send-fallback C-step-cap-spent " ] || fail "the ledger does not hold the four decisions"

echo "fleet fill: a configured build cap limits the picks"
HERE="$src/scripts/handover/chief-kit"; WORK="$w/fill"
mkdir -p "$WORK/conf"
printf '{"policy":{"HIMMEL_BUILD_WIP_CAP":33}}\n' > "$WORK/conf/config.json"
. "$HERE/testlib-fleet-fill.sh"
ff_setup
ff_wire
ff_fleet 10
fill() {
    env -i HOME="$FF_HOME" PATH="$PATH" HANDOVER_DIR="$FF_HO" USER_SLUG=tester TMPDIR="$WORK/scratch" "${FF_ENV[@]}" "$@" \
        python3 -I "$HERE/fill_plan.py" run --doc "$FF_DOC" --manifest "$FF_MAN" --bucket "$FF_B" --ledger "$FF_LEDGER" \
        --chains "$FF_B/focus-chains.json" --mirror-dir "$FF_MIRROR" --primary "$WORK" --run-id ev --start 0 --manifests "$FF_MAN" 2>/dev/null
}
fill HIMMEL_CONFIG_DIR="$WORK/none" > "$WORK/free.out" || fail "the fill with no configured cap did not plan"
fill HIMMEL_CONFIG_DIR="$WORK/conf" > "$WORK/capped.out" || fail "the fill with a configured cap did not plan"
free="$(grep -c '^PICK ' "$WORK/free.out")"
capped="$(grep -c '^PICK ' "$WORK/capped.out")"
echo "  picks with 30 building: no cap set $free, cap 33 $capped"
grep '^WARN build-wip-cap' "$WORK/capped.out" || fail "the capped fill printed no warning"
{ [ "$free" -eq 10 ] && [ "$capped" -eq 3 ]; } || fail "want 10 and 3 picks"

echo "lane parity: a Codex wiring change selects the suite that checks the real tree"
r="$w/lanes"
mkdir -p "$r/scripts/lanes" "$r/.codex"
cp "$src/scripts/lanes/test-lane-parity-check.sh" "$r/scripts/lanes/" || fail "no lane parity suite"
echo '{}' > "$r/.codex/hooks.json"
git init -q "$r" || fail "fixture repo"
commit "$r" base || fail "base commit"
echo '{"hooks":{}}' > "$r/.codex/hooks.json"
commit "$r" wiring || fail "wiring commit"
(cd "$r" && TMPDIR="$w/tmp" HIMMEL_TMP_ROOT="$w/tmp" bash "$src/scripts/cr/impacted-suites.sh" HEAD~1..HEAD --shell 2>/dev/null) | grep -Fx scripts/lanes/test-lane-parity-check.sh \
    || fail "the wiring change did not select the lane parity suite"
bash scripts/lanes/lane-parity-check.sh || fail "the lane parity check does not pass on this tree"

echo "chief reply path: scope change answered with and without Cost: and Split:"
out="$(bun test scripts/telegram/chief-route.test.ts -t 'pushback check' 2>&1)" || { printf '%s\n' "$out"; fail "the reply path does not flag the missing lines"; }
printf '%s\n' "$out" | sed -E 's/ \[[0-9.]+ ?m?s\]$//'

echo "knockout gate through its CI entry: a change no suite notices"
mkdir -p "$w/repo/scripts/cr" "$w/repo/.github/workflows" || fail "fixture folders"
cp "$src/scripts/cr/impacted-suites.sh" "$src/scripts/cr/anchor-handoff.sh" "$w/repo/scripts/cr/" || fail "fixture selector"
cp "$src/.github/workflows/ci.yml" "$w/repo/.github/workflows/" || fail "fixture workflow"
git init -q "$w/repo" || fail "fixture repo"
echo broken > "$w/repo/value.txt"
commit "$w/repo" base || fail "base commit"
echo fixed > "$w/repo/value.txt"
echo 'exit 0 # value.txt is not tested' > "$w/repo/test-value.sh"
commit "$w/repo" vacuous || fail "change commit"
gate() { (cd "$w/repo" && TMPDIR="$w/tmp" HIMMEL_TMP_ROOT="$w/tmp" bash "$src/scripts/ci/knockout-ci.sh" "$@" HEAD~1..HEAD 2>&1); }
rc=0; out="$(gate)" || rc=$?
printf '%s\n' "$out" | grep -E '^knockout-gate:'
[ "$rc" -eq 1 ] || fail "the gate did not fail a vacuous change (exit $rc)"
printf '%s\n' "$out" | grep -q 'knockout-gate: all-green' || fail "no suite ran and missed the change"
out="$(gate --warn)" || fail "report mode did not exit 0"
printf '%s\n' "$out" | grep -E '^::warning title=knockout gate::' || fail "report mode printed no warning"
grep -F 'bash scripts/ci/knockout-ci.sh --warn' "$src/.github/workflows/knockout-gate.yml" || fail "the workflow does not run the CI entry"
echo "EVIDENCE-CLAIM holds"
exit 0
