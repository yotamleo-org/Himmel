#!/usr/bin/env bash
# evidence: Three tests of the paid-call launcher pass when the call starts 8 seconds late, the stop takes 25 seconds longer or one reservation holds the ledger for 15 seconds, and still fail when what they guard is broken.
# not-shown: a real busy computer, and the other tests of the file, which run under https://nodejs.org/api/test.html
# verify: fix
# mutate: scripts/api-lane/testlib-claude-api.mjs::while (!ready() && child.exitCode === null
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:?}" || fail "no checkout"
suite=scripts/api-lane/claude-api.test.mjs
sh=scripts/api-lane/claude-api.sh
state=scripts/lib/api-credit-state.mjs
[ -f "$suite" ] || fail "no launcher suite at this ref"

d="$(mktemp -d "${TMPDIR:?}/13354.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
cp "$sh" "$d/sh" || fail "no copy"
cp "$state" "$d/state" || fail "no copy"
trap 'cp "$d/sh" "$sh"; cp "$d/state" "$state"; rm -rf "$d"' EXIT

inject() {
    local target="$1" original="$2"
    A="$3" W="$4" N="$5" awk 'index($0, ENVIRON["A"]) == 1 && !hit { hit = 1; print ENVIRON["N"]; if (ENVIRON["W"] == "instead") next }
        { print } END { exit hit ? 0 : 1 }' "$original" > "$target" || fail "the line to change is gone: $3"
}
run() { node --test-name-pattern="$1" --test-reporter=tap "$suite" > "$d/out" 2>&1; }
show() {
    grep -E "^(not )?ok |^ +error: 'stub call started|^ +actual: 'hung'" "$d/out" | head -n 3
    grep -o -m1 'call [0-9]* of 20 was not admitted' "$d/out"
    ! grep -q 'ledger-locked-or-unwritable' "$d/out" || echo "   a paid call was refused: the ledger was locked"
}

late='managed API commitment is visible to pause'
stop='stays in the table leaves the attempt unknown'
cap='the api lane has no concurrency cap of its own'
red=0

green() {
    echo "$1"
    run "$2"; rc=$?
    show
    grep -qE '^# (pass|fail) 1$' "$d/out" || fail "the test did not run: $2"
    [ "$rc" -eq 0 ] || red=$((red + 1))
    cp "$d/sh" "$sh"; cp "$d/state" "$state"
}

inject "$sh" "$d/sh" 'CADENCE_USAGE_LANE=api fleet_launch_commit' before 'sleep 8'
green "1. the call starts 8 seconds late" "$late"
inject "$sh" "$d/sh" '  settle_dead; exit 143' before '  sleep 25'
green "2. stopping the call takes 25 seconds longer" "$stop"
IFS= read -r stall <<'JS'
    takeLock(lock, env); held = true; if (command === "reserve" && !existsSync(`${statePath}.stalled`)) { writeFileSync(`${statePath}.stalled`, ""); Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 15000); }
JS
inject "$state" "$d/state" '    takeLock(lock, env); held = true;' instead "    ${stall#"${stall%%[![:space:]]*}"}"
green "3. the first reservation holds the ledger for 15 seconds" "$cap"
[ "$red" -eq 0 ] || fail "$red of the three tests are red on a slow computer"

broken() {
    echo "$1"
    run "$2"; rc=$?
    show
    grep -qE '^# fail 1$' "$d/out" && [ "$rc" -ne 0 ] || fail "the test passes although $3"
    cp "$d/sh" "$sh"
}

inject "$sh" "$d/sh" 'CADENCE_USAGE_LANE=api fleet_launch_commit' before 'exit 9'
broken "4. the launcher ends before the call" "$late" "no call is made"
inject "$sh" "$d/sh" '  if stop_call; then _API_CALL_REAPED=1; fi' instead '  stop_call; _API_CALL_REAPED=1'
broken "5. the launcher says a remaining process is gone" "$stop" "the attempt is released"
IFS= read -r capped <<'SH'
[ "$(find "$HIMMEL_FLEET_SLOTS" -maxdepth 1 -name 'claude-api:*' | wc -l)" -le 10 ] || refuse "own cap"
SH
inject "$sh" "$d/sh" 'RESERVE_ARGS=(--id' before "$capped"
broken "6. the launcher takes at most 10 calls" "$cap" "there is a cap of 10"
echo "EVIDENCE-CLAIM holds"
