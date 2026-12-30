#!/usr/bin/env bash
# Promise: ready-check 25e passes a PR only when every end-to-end journey it owes passed at the head, and FAILs on anything it cannot read.
# billed-exempt: hermetic suite, gh is a stub and it makes no model call
# shellcheck disable=SC2015,SC2034,SC2153,SC2154,SC2329
KP=HIMMEL
set -uo pipefail

run_cases() (
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

E2E="$tmp/e2e"
mkdir -p "$E2E/bin" "$E2E/home/.config/himmel" "$E2E/runs" "$E2E/jobs" "$E2E/artifacts" "$E2E/att" "$tmp/mirror"
printf '%064d\n' 7 > "$E2E/home/.config/himmel/go-hmac.key"
REAL_RM=$(command -v rm)
export E2E STUB_GH="$tmp/bin/gh" REAL_RM HIMMEL_VERIFY_HOME="$E2E/verify"
cat > "$E2E/bin/gh" <<'STUB'
#!/usr/bin/env bash
a="$*"
serve() { echo "$a" >> "$GH_LOG"; [ -f "$1" ] || exit 1; cat "$1"; exit 0; }
case "$a" in
    "api repos/"*"/actions/runs/"*"/attempts/"*"/jobs?per_page=100")
        id="${a#*/actions/runs/}"; n="${id#*/attempts/}"; serve "$E2E/jobs/${id%%/*}-${n%%/*}.json" ;;
    "api repos/"*"/actions/runs/"*"/artifacts?per_page=100")
        id="${a#*/actions/runs/}"; serve "$E2E/artifacts/${id%%/*}.json" ;;
    "api repos/"*"/actions/artifacts/"*"/zip")
        id="${a#*/actions/artifacts/}"; echo "$a" >> "$GH_LOG"
        exec python3 -I -c 'import sys, zipfile; zipfile.ZipFile(sys.stdout.buffer, "w").write(sys.argv[1], "e2e-attest.json")' "$E2E/att/artifact-${id%%/*}.json" ;;
    "api repos/"*"/actions/runs/"[0-9]*)
        case "$a" in *" "*" "*) ;; *) serve "$E2E/runs/${a##*/}.json" ;; esac ;;
    "run download "*" -n config-ui-e2e-attest -D "*)
        echo "$a" >> "$GH_LOG"
        id="${a#run download }"; id="${id%% *}"; d="${a##* -D }"
        [ -f "$E2E/att/$id.json" ] && mkdir -p "$d" && cp "$E2E/att/$id.json" "$d/e2e-attest.json" && exit 0
        exit 1 ;;
esac
exec bash "$STUB_GH" "$@"
STUB
cat > "$E2E/bin/rm" <<'STUB'
#!/usr/bin/env bash
for p in "$@"; do
    case "$p" in */ready-check-25e.*) [ ! -f "$p/25e-verified" ] || cp "$p/25e-verified" "$E2E/verified" ;; esac
done
exec "$REAL_RM" "$@"
STUB
chmod +x "$E2E/bin/gh" "$E2E/bin/rm"
PATH="$E2E/bin:$PATH"

T=scripts/config-ui/tests/e2e
SPEC="$T/a.e2e.ts"
ROW_A="j1	browser	$SPEC::one	^scripts/config-ui/a\\.ts\$"
ROW_PKG="j2	browser	$SPEC::two	^scripts/config-ui/(b\\.ts|package\\.json)\$"
ROW_NEW="j3	browser	$SPEC::three	^scripts/config-ui/a\\.ts\$"
ROW_OTHER="j3	browser	$SPEC::three	^scripts/config-ui/c\\.ts\$"
ROW_ALIAS="j4	browser	$SPEC::one	^scripts/config-ui/a\\.ts\$"
ROW_VM='v1	vm	{"harness":"scripts/verify/h.sh","argv":["scripts/verify/h.sh"],"asserts":["boots"]}	^scripts/vm/'
OPT_UI='Evidence: none (class: browser-tui; paths: scripts/config-ui/) — browser proof is the registered journeys'
OPT_VM='Evidence: none (class: vm; paths: scripts/vm/) — the guest run is the registered journey'
OPT_ORD='Evidence: none (class: comment-only; paths: scripts/, .github/) — fixture: no recordable path'

g() { git -C "$REPO" "$@"; }
wr() { mkdir -p "$(dirname "$REPO/$1")" && printf '%s\n' "${@:2}" > "$REPO/$1"; }
commit() { g add -A && g commit -q -m "$1"; }

g checkout -q --detach
wr scripts/verify/e2e-proofs.tsv "$ROW_A" "$ROW_PKG" "$ROW_VM"
wr scripts/verify/e2e-active browser
wr .github/workflows/config-ui-e2e.yml 'name: config-ui e2e'
wr scripts/evidence/e2e-attest.mjs '// attester'
wr "$SPEC" 'spec'
wr scripts/verify/h.sh '#!/usr/bin/env bash'
wr scripts/config-ui/a.ts a0
wr scripts/config-ui/b.ts b0
wr scripts/config-ui/package.json '{}'
wr scripts/vm/x.sh x0
commit "chore: base"
BASE=$(g rev-parse HEAD)
g push -q -f origin HEAD:refs/heads/main

mainline() {
    g checkout -q --detach "$BASE"
    if [ "$2" = - ]; then g rm -q "$1"; else wr "$1" "${@:2}"; fi
    commit "chore: main change"
    MAIN=$(g rev-parse HEAD)
    g push -q -f origin HEAD:refs/heads/main
}
main_reset() { MAIN=$BASE; g push -q -f origin "$BASE:refs/heads/main"; }
MAIN=$BASE

seal() {
    SHA=$(g rev-parse HEAD)
    STUB_FILES=$(g -c core.quotepath=off diff --name-only --no-renames "$MAIN" "$SHA")
    seed_ledger_ok
}
pr() {
    local p
    g checkout -q --detach "$MAIN"
    for p in "$@"; do wr "$p" "changed"; done
    commit "fix(x): [$KP-100] thing"
    seal
}
proof() { local k="$1"; shift; printf '## Proof\n\n%s\n' "$(printf '%s\n' "$@")" > "$tmp/mirror/$k.md"; }

rollup() {
    local r run job st co at
    for r in "$@"; do
        IFS=, read -r run job st co at <<< "$r"
        jq -nc --arg s "$st" --arg c "$co" --arg u "https://github.com/$NWO/actions/runs/$run/job/$job" --arg at "$at" \
            '{name:"e2e",workflowName:"config-ui e2e",status:$s,conclusion:$c,detailsUrl:$u} + (if $at == "" then {} else {startedAt:$at} end)'
    done | jq -cs --argjson green "$GREEN_ROLLUP" '$green + .'
}
run_rec() { jq -nc --argjson id "$1" --argjson n "$2" --argjson a "$3" --arg h "${4:-$SHA}" '{id:$id,run_number:$n,run_attempt:$a,head_sha:$h}' > "$E2E/runs/$1.json"; }
jobs_rec() { jq -nc --argjson id "$3" --arg s "${4:-completed}" --arg c "${5:-success}" '{jobs:[{id:$id,name:"e2e",status:$s,conclusion:$c}]}' > "$E2E/jobs/$1-$2.json"; }
arts() { local run="$1"; shift; printf '%s\n' "$@" | jq -R 'select(length > 0) | {name:.}' | jq -sc '{artifacts:(to_entries | map(.value + {id:(.key + 1)}) | reverse)}' > "$E2E/artifacts/$run.json"; }
att() {
    jq -nc --arg h "$SHA" --argjson r "$1" --argjson a "$2" --arg s "$SPEC" '{schema:3,head_sha:$h,run_id:$r,run_attempt:$a,
        tests:[("one","two","three") | {spec:$s,title:.,expected_status:"passed",statuses:["passed"]}]}' \
        | jq -c "${3:-.}" > "$E2E/att/$1.json"
}
green() {
    "$REAL_RM" -f "$E2E/runs"/* "$E2E/jobs"/* "$E2E/artifacts"/* "$E2E/att"/*
    run_rec 5 1 1
    jobs_rec 5 1 50
    arts 5 config-ui-e2e-attest
    att 5 1
    ROLLUP=$(rollup 5,50,COMPLETED,SUCCESS,2026-01-01T00:00:00Z)
}

receipt() {
    local key="$1" id="$2" row="$3" edit="${4:-.}" resign="${5:-1}" dir="$E2E/verify/$SHA/t2/$1"
    mkdir -p "$dir"
    printf 'PASS boots\nRESULT: 0 failure(s)\n' > "$E2E/harness.out"
    HOME="$E2E/home" bash -c '. "$1"
        tree=$(git -C "$2" rev-parse "$3^{tree}"); blob=$(git -C "$2" rev-parse "$3:scripts/verify/h.sh")
        body=$(t2_receipt_body "$3" "$tree" "$4" "$5" "$6" "$blob" 0 "$7") || exit 1
        if [ "$9" = 1 ]; then
            bare=$(jq -cS "$8 | del(.mac)" <<< "$body"); jq -c --arg m "$(t2_receipt_mac "$bare")" ". + {mac:\$m}" <<< "$bare"
        else jq -c "$8" <<< "$body"; fi' \
        _ "$HERE/../../verify/t2.sh" "$REPO" "$SHA" "$key" "$id" "$row" "$E2E/harness.out" "$edit" "$resign" > "$dir/$id.json" \
        || { echo "FAIL - receipt fixture for $key $id"; fails=$((fails+1)); }
}

go() {
    "$REAL_RM" -f "$E2E/verified"
    : > "$GH_LOG"
    rc=0
    out="$(RUN_HOME="$E2E/home" STUB_ROLLUP="$ROLLUP" STUB_PR_TITLE="${TITLE:-fix(x): [$KP-100] thing}" STUB_FILES="$STUB_FILES" run 2>&1)" || rc=$?
    line=$(grep -F ' 25e. ' <<< "$out")
}
show_fails() { printf '%s\n' "$out" | grep -F '[FAIL]'; }
pass() { go; check "$1: exit 0" "$rc" "0"; contains "$1: 25e PASS" "$line" "[PASS] 25e."; [ "$rc" = 0 ] || show_fails; }
deny() {
    go
    check "$1: exit 1" "$rc" "1"
    contains "$1: reason" "$line" "[FAIL] 25e. $2"
    check "$1: no verified file" "$([ -e "$E2E/verified" ] && echo present || echo absent)" "absent"
}
verified() { check "$1: verified paths" "$(tr '\n' ' ' < "$E2E/verified" 2>/dev/null)" "$2"; }

ui_pr() { proof "$KP-100" "$OPT_UI" "E2E: browser j1"; pr scripts/config-ui/a.ts; green; }

case_25e_optout_ui() {
    ui_pr
    proof "$KP-100" "$OPT_UI"
    pass "25e-optout-ui control"
    verified "25e-optout-ui control" "scripts/config-ui/a.ts "
    contains "25e-optout-ui control: Check 25 exempt" "$out" "[PASS] 25. evidence: not required"
    att 5 1 '.tests[0].statuses = ["failed"]'
    go
    check "25e-optout-ui" "$rc|${line%% on run*}" "1|[FAIL] 25e. journey j1 did not pass once"
}

case_25e_browser() {
    local f order pair t1 t2 st co js jc
    ui_pr
    pass "25e-browser control"
    contains "25e-browser control: reads the run" "$(gh_log)" "actions/runs/5"
    contains "25e-browser control: downloads that run's attestation" "$(gh_log)" "run download 5 -R acme/repo -n config-ui-e2e-attest"

    ROLLUP=$GREEN_ROLLUP
    deny "25e-browser no run" "no config-ui e2e run at the head"
    ROLLUP=$(rollup 5,50,IN_PROGRESS,,2026-01-01T00:00:00Z); jobs_rec 5 1 50 in_progress null
    deny "25e-browser pending" "the e2e job of run 5 attempt 1 is in_progress/"
    green; ROLLUP=$(rollup 5,50,QUEUED,SUCCESS,2026-01-01T00:00:00Z)
    deny "25e-browser success without completed" "the e2e check of run 5 is QUEUED/SUCCESS"
    green; ROLLUP='[{"name":"e2e","workflowName":"config-ui e2e","status":"COMPLETED","conclusion":"SUCCESS"}]'
    deny "25e-browser no run id" "a config-ui e2e check has no run or job id"
    green; "$REAL_RM" "$E2E/runs/5.json"
    deny "25e-browser unreadable run" "unread run 5"
    green; run_rec 5 1 1 "$BASE"
    deny "25e-browser run of another head" "run 5 is not at the head"
    for f in head_sha run_id run_attempt; do
        green; att 5 1 ".$f = 999"
        deny "25e-browser attestation $f" "attestation $f does not match run 5"
    done
    green; att 5 1 '.tests |= map(select(.title != "one"))'
    deny "25e-browser removed test" "journey j1 did not pass once"
    green; att 5 1 '.tests += [.tests[0]]'
    deny "25e-browser duplicated test" "journey j1 did not pass once"
    green; att 5 1 '.tests[0] |= (.expected_status = "skipped" | .statuses = ["skipped"])'
    deny "25e-browser skipped" "journey j1 did not pass once"
    green; att 5 1 '.tests[0] |= (.expected_status = "failed" | .statuses = ["failed"])'
    deny "25e-browser expected failure" "journey j1 did not pass once"
    green; att 5 1 '.tests[0].statuses = ["failed","passed"]'
    deny "25e-browser retried" "journey j1 did not pass once"
    green; arts 5
    deny "25e-browser no artifact" "attestation missing on run 5"
    att_as() { att 5 "$2"; mv "$E2E/att/5.json" "$E2E/att/artifact-$1.json"; }
    green; run_rec 5 1 2; jobs_rec 5 2 50; arts 5 config-ui-e2e-attest config-ui-e2e-attest; att_as 1 1; att_as 2 2
    pass "25e-browser two artifacts, the newer one is of the current attempt"
    att_as 2 1
    deny "25e-browser two artifacts, the newer one is of an older attempt" "attestation run_attempt does not match run 5"
    "$REAL_RM" "$E2E/att/artifact-2.json"
    deny "25e-browser two artifacts, the newer one cannot be read" "attestation unread"
    green; printf 'not json\n' > "$E2E/att/5.json"
    deny "25e-browser unreadable archive" "attestation unread"
    green; "$REAL_RM" "$E2E/att/5.json"
    deny "25e-browser failed download" "attestation unread"

    mainline .github/workflows/config-ui-e2e.yml 'name: changed on main'
    g checkout -q --detach "$BASE"; wr scripts/config-ui/a.ts changed; commit "fix(x): [$KP-100] thing"; seal; green
    deny "25e-browser toolchain-not-main: workflow differs from main" "toolchain-not-main (.github/workflows/config-ui-e2e.yml)"
    main_reset
    proof "$KP-100" "$OPT_UI" "$OPT_ORD" "E2E: browser j1"
    pr scripts/config-ui/a.ts scripts/evidence/e2e-attest.mjs; green
    deny "25e-browser toolchain-not-main: attester edited at the head" "toolchain-not-main (scripts/evidence/e2e-attest.mjs)"

    proof "$KP-100" "$OPT_UI" "E2E: browser j1"; pr scripts/config-ui/a.ts
    for order in "tied 2026-01-01T00:00:00Z 2026-01-01T00:00:00Z" "missing - -" "newer 2026-01-02T00:00:00Z 2026-01-01T00:00:00Z"; do
        read -r pair t1 t2 <<< "$order"
        [ "$t1" != - ] || { t1=""; t2=""; }
        green; run_rec 4 2 1; jobs_rec 4 1 40; arts 4 config-ui-e2e-attest; att 4 1
        att 5 1 '.tests[0].statuses = ["failed"]'
        ROLLUP=$(rollup "4,40,COMPLETED,SUCCESS,$t1" "5,50,COMPLETED,SUCCESS,$t2"); go
        contains "25e-browser $pair start times: the greatest run number decides" "$line" "[PASS] 25e."
        ROLLUP=$(rollup "5,50,COMPLETED,SUCCESS,$t2" "4,40,COMPLETED,SUCCESS,$t1"); go
        contains "25e-browser $pair start times, other order" "$line" "[PASS] 25e."
    done
    green; run_rec 6 2 1; jobs_rec 6 1 60; arts 6 config-ui-e2e-attest; att 6 1 '.tests |= map(select(.title != "one"))'
    ROLLUP=$(rollup 5,50,COMPLETED,SUCCESS,2026-01-01T00:00:00Z 6,60,COMPLETED,SUCCESS,2026-01-02T00:00:00Z)
    deny "25e-browser older artifact passing, newer run missing the journey" "journey j1 did not pass once on run 6"
    green; run_rec 6 1 1
    ROLLUP=$(rollup 5,50,COMPLETED,SUCCESS,2026-01-01T00:00:00Z 6,60,COMPLETED,SUCCESS,2026-01-02T00:00:00Z)
    deny "25e-browser shared run number" "two config-ui e2e runs share run_number 1"

    for pair in "IN_PROGRESS - in_progress null" "COMPLETED FAILURE completed failure"; do
        read -r st co js jc <<< "$pair"; [ "$co" != - ] || co=""
        green; run_rec 5 1 2; att 5 2; jobs_rec 5 2 51 "$js" "$jc"
        ROLLUP=$(rollup 5,50,COMPLETED,SUCCESS,2026-01-01T00:00:00Z "5,51,$st,$co,2026-01-02T00:00:00Z")
        deny "25e-browser stale success beside current $st" "the e2e job of run 5 attempt 2 is"
        ROLLUP=$(rollup "5,51,$st,$co,2026-01-02T00:00:00Z" 5,50,COMPLETED,SUCCESS,2026-01-01T00:00:00Z)
        deny "25e-browser stale success beside current $st, other order" "the e2e job of run 5 attempt 2 is"
    done
    green; run_rec 5 1 2; att 5 2; jobs_rec 5 2 51
    ROLLUP=$(rollup 5,50,COMPLETED,FAILURE,2026-01-01T00:00:00Z 5,51,COMPLETED,SUCCESS,2026-01-02T00:00:00Z)
    pass "25e-browser current success beside old failure"
    ROLLUP=$(rollup 5,50,COMPLETED,SUCCESS,2026-01-01T00:00:00Z)
    deny "25e-browser no check for the current attempt" "no check for the current attempt of run 5"
}

case_25e_tree() {
    local kind
    proof "$KP-100" "$OPT_UI" "$OPT_ORD" "E2E: browser j1"
    for kind in symlink directory absent; do
        g checkout -q --detach "$BASE"; wr scripts/config-ui/a.ts changed; g rm -q "$SPEC"
        case "$kind" in
            symlink) mkdir -p "$REPO/$T" && ln -s ../../a.ts "$REPO/$SPEC" ;;
            directory) wr "$SPEC/inner" x ;;
        esac
        commit "fix(x): [$KP-100] thing"; seal; green
        deny "25e-tree $kind spec" "journey j1: $SPEC is not a regular file at the head"
    done
    ui_pr
    pass "25e-tree control"
}

case_25e_vm() {
    local edit f two="fix(x): [$KP-100] [$KP-200] thing"
    mainline scripts/verify/e2e-active vm
    proof "$KP-100" "$OPT_VM" "E2E: vm v1"
    pr scripts/vm/x.sh
    receipt "$KP-100" v1 "$ROW_VM"
    ROLLUP=$GREEN_ROLLUP
    pass "25e-vm a real receipt"
    verified "25e-vm a real receipt" "scripts/vm/x.sh "
    for f in head tree key id row_sha256 harness_blob; do
        receipt "$KP-100" v1 "$ROW_VM" ".$f = \"0\""
        deny "25e-vm $f" "vm journey v1 has no passing receipt ($KP-100: receipt: FAIL $f)"
    done
    for edit in "schema|.schema = 1" 'argv|.argv = ["x"]' "rc|.rc = 1" "passed|.passed = []" "result_failures|.result_failures = 1"; do
        receipt "$KP-100" v1 "$ROW_VM" "${edit#*|}"
        deny "25e-vm ${edit%%|*}" "vm journey v1 has no passing receipt ($KP-100: receipt: FAIL ${edit%%|*})"
    done
    receipt "$KP-100" v1 "$ROW_VM" '.mac = null' 0
    deny "25e-vm unsigned" "vm journey v1 has no passing receipt ($KP-100: receipt: FAIL mac)"
    "$REAL_RM" "$E2E/verify/$SHA/t2/$KP-100/v1.json"
    deny "25e-vm missing" "vm journey v1 has no passing receipt"

    proof "$KP-100" "$OPT_VM" "E2E: vm v1"; proof "$KP-200" "$OPT_VM" "E2E: vm v1"
    receipt "$KP-200" v1 "$ROW_VM"
    TITLE=$two go
    contains "25e-vm named on two keys, the second holds the receipt" "$line" "[PASS] 25e."
    proof "$KP-200" "$OPT_VM"
    TITLE=$two go
    contains "25e-vm a receipt under a key that never named the row" "$line" "[FAIL] 25e. vm journey v1 has no passing receipt"
    main_reset
}

case_25e_feat() {
    local feat="feat(ui)!: [$KP-100] thing"
    ui_pr
    pass "25e-feat fix control"
    TITLE=$feat deny "25e-feat no added row" "a feat must register a new journey"
    g checkout -q --detach "$BASE"; wr scripts/config-ui/a.ts changed
    wr scripts/verify/e2e-proofs.tsv "$ROW_A" "$ROW_PKG" "$ROW_VM" "$ROW_NEW"; commit "feat(x): [$KP-100] thing"; seal; green
    proof "$KP-100" "$OPT_UI" "E2E: browser j1, j3"
    TITLE=$feat pass "25e-feat added covering row"
    g checkout -q --detach "$BASE"; wr scripts/config-ui/a.ts changed
    wr scripts/verify/e2e-proofs.tsv "$ROW_A" "$ROW_PKG" "$ROW_VM" "$ROW_OTHER"; commit "feat(x): [$KP-100] thing"; seal; green
    proof "$KP-100" "$OPT_UI" "E2E: browser j1"
    TITLE=$feat deny "25e-feat added row covering another path" "a feat must register a new journey"
    g checkout -q --detach "$BASE"; wr scripts/config-ui/a.ts changed
    wr scripts/verify/e2e-proofs.tsv "$ROW_A" "$ROW_PKG" "$ROW_VM" "$ROW_ALIAS"; commit "feat(x): [$KP-100] thing"; seal; green
    TITLE=$feat deny "25e-feat added row aliasing a main target" "duplicate $SPEC::one"
}

stub_kit() {
    local d f root
    root=$(cd "$HERE/../../.." && pwd)
    KIT="$E2E/kit"
    "$REAL_RM" -rf "${KIT:?}"
    mkdir -p "$KIT/scripts/handover/chief-kit" "$KIT/scripts/evidence" "$KIT/scripts/verify"
    for f in "$root"/scripts/handover/chief-kit/*; do
        [ "${f##*/}" = ready-check.sh ] || ln -s "$f" "$KIT/scripts/handover/chief-kit/"
    done
    cp "$SCRIPT" "$KIT/scripts/handover/chief-kit/ready-check.sh"
    for d in "$root"/scripts/*; do
        case "${d##*/}" in handover|evidence|verify) ;; *) ln -s "$d" "$KIT/scripts/" ;; esac
    done
    for f in "$root"/scripts/handover/*; do [ "${f##*/}" = chief-kit ] || ln -s "$f" "$KIT/scripts/handover/"; done
    ln -s "$root/marketplace" "$KIT/marketplace"
    for f in "$root"/scripts/evidence/*; do [ "${f##*/}" = required.sh ] || ln -s "$f" "$KIT/scripts/evidence/"; done
    ln -s "$root/scripts/evidence/required.sh" "$KIT/scripts/evidence/required-real.sh"
    for f in "$root"/scripts/verify/*; do ln -s "$f" "$KIT/scripts/verify/"; done
    cat > "$KIT/scripts/evidence/required.sh" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = e2e ] && [ "${2:-}" != --declared ] && [ -n "${STUB_E2E_RC:-}" ]; then
    printf '%b' "${STUB_E2E_OUT:-}"; exit "$STUB_E2E_RC"
fi
exec bash "$REAL_REQUIRED" "$@"
STUB
    export REAL_REQUIRED="$KIT/scripts/evidence/required-real.sh"
}

case_25e_inputs() {
    local two="fix(x): [$KP-100] [$KP-200] thing" code answer blob save obj
    ui_pr
    pass "25e-inputs control"
    proof "$KP-200" "$OPT_UI"
    TITLE=$two pass "25e-inputs two-key control"
    "$REAL_RM" "$tmp/mirror/$KP-200.md"; mkdir "$tmp/mirror/$KP-200.md"
    TITLE=$two deny "25e-inputs second proof unreadable" "unread proof $KP-200"
    rmdir "$tmp/mirror/$KP-200.md"
    proof "$KP-200" "$OPT_UI"

    stub_kit
    export RUN_SCRIPT="$KIT/scripts/handover/chief-kit/ready-check.sh"
    pass "25e-inputs stub-kit control"
    while IFS='|' read -r code answer; do
        export STUB_E2E_RC="$code" STUB_E2E_OUT="$answer"
        deny "25e-inputs verb rc=$code out=$answer" "e2e output unrecognised"
    done <<'ROWS'
0|
0|e2e: perhaps\n
0|e2e: required
1|e2e: required\n
0|e2e: FAIL nope\n
ROWS
    unset STUB_E2E_RC STUB_E2E_OUT
    "$REAL_RM" "$KIT/scripts/verify/paths.tsv"
    deny "25e-inputs paths.tsv missing" "unread paths.tsv"
    unset RUN_SCRIPT

    mainline scripts/verify/e2e-proofs.tsv -
    proof "$KP-100" "$OPT_UI"
    pr scripts/config-ui/a.ts; green
    deny "25e-inputs main registry absent" "no registered browser journey covers scripts/config-ui/a.ts"
    proof "$KP-100" "$OPT_ORD"
    pr README.md
    pass "25e-inputs absent main registry, nothing owed"
    main_reset
    pr README.md
    blob=$(g rev-parse "$MAIN:scripts/verify/e2e-proofs.tsv")
    obj="$REPO/.git/objects/${blob:0:2}/${blob:2}"
    mv "$obj" "$E2E/blob"
    deny "25e-inputs main registry unreadable" "unread main-registry"
    mv "$E2E/blob" "$obj"
    mainline scripts/verify/e2e-active nonsense; pr README.md
    deny "25e-inputs e2e-active unreadable" "unread active"
    main_reset

    ui_pr
    TITLE="fix(x): no key here" deny "25e-inputs keyless non-dependency PR" "no ticket key"

    ui_pr
    export STUB_E2E_MIRROR="$tmp/mirror/$KP-100.md" REAL_JQ
    REAL_JQ=$(command -v jq)
    cat > "$E2E/bin/jq" <<'STUB'
#!/usr/bin/env bash
"$REAL_JQ" "$@"; rc=$?
case "$*" in "-er .Proof") printf '## Proof\n\nE2E: none\n' > "$STUB_E2E_MIRROR" ;; esac
exit "$rc"
STUB
    chmod +x "$E2E/bin/jq"
    pass "25e-inputs mirror changed after the single read"
    contains "25e-inputs: the mirror did change" "$(cat "$STUB_E2E_MIRROR")" "E2E: none"
    "$REAL_RM" "$E2E/bin/jq"

    ui_pr
    save=${TMPDIR:-}
    unset TMPDIR
    export READY_CHECK_DEADLINE=0
    pass "25e-inputs unwrapped run with no TMPDIR"
    unset READY_CHECK_DEADLINE
    [ -z "$save" ] || export TMPDIR="$save"

    ui_pr
    export TMPDIR="$tmp/no-such-dir"
    deny "25e-inputs no scratch" "scratch unavailable"
    export TMPDIR="$save"
}

case_25e_keyless() {
    local branch="dependabot/npm_and_yarn/scripts/config-ui/x-2"
    local body='Bumps x from 1 to 2.\n\nDependabot will resolve any conflicts with this PR.\n'
    local commits='[{"messageHeadline":"chore(deps): Bump x","messageBody":"Bumps x from 1 to 2.\n\nSigned-off-by: dependabot[bot] <support@github.com>"}]'
    dep() {
        local p
        g checkout -q --detach "$MAIN"
        for p in "$@"; do wr "$p" '{"v":2}'; done
        commit "chore(deps): bump"; seal; green
        printf '{"kind":"dependabot-go","ts":"2026-10-25T00:00:00Z","branch":"%s","head":"%s","status":"ok","source":"judge:q1/verdict","pr":77}\n' "$branch" "$SHA" > "$LEDGER"
    }
    dgo() {
        TITLE="chore(deps): bump x" STUB_AUTHOR=app/dependabot STUB_PR_BRANCH="$branch" STUB_COMMITS="$commits" STUB_BODY="$body" "$@"
    }
    dep scripts/config-ui/package.json
    dgo go
    contains "25e-keyless passing attestation" "$line" "[PASS] 25e. required journeys passed at the head: j2"
    att 5 1 '.tests[1].statuses = ["failed"]'
    dgo deny "25e-keyless failing attestation" "journey j2 did not pass once"
    dep scripts/config-ui/package.json scripts/bitbucket/package.json
    dgo go
    contains "25e-keyless mixed manifests" "$line" "[PASS] 25e."
    dep scripts/vm/package.json
    dgo go
    contains "25e-keyless vm manifest, vm inactive" "$line" "[PASS] 25e. not required"
    mainline scripts/verify/e2e-active browser vm
    dep scripts/vm/package.json
    dgo deny "25e-keyless vm manifest, vm active" "a vm change needs a ticket"
    main_reset

    proof "$KP-100"
    printf 'x\n' >> "$tmp/mirror/$KP-100.md"
    pr scripts/config-ui/a.ts; green
    go
    contains "25e-keyless keyed PR with an empty proof" "$line" "[PASS] 25e. required journeys passed at the head: j1"

    proof "$KP-100" "$OPT_UI" "$OPT_ORD"
    g checkout -q --detach "$BASE"; mkdir -p "$REPO/docs"; g mv scripts/config-ui/a.ts docs/old.md; g rm -q scripts/config-ui/b.ts
    commit "fix(x): [$KP-100] move"; seal; green
    pass "25e-keyless a rename and a deletion, nobody named"
    att 5 1 '.tests[0].statuses = ["failed"]'
    deny "25e-keyless a rename source is owed" "journey j1 did not pass once"
    att 5 1 '.tests[1].statuses = ["failed"]'
    deny "25e-keyless a deletion is owed" "journey j2 did not pass once"

    pr README.md
    g checkout -q --orphan lonely; g commit -q -m "fix(x): [$KP-100] unrelated history"; seal
    deny "25e-keyless a failed diff" "unread changes"
}

fresh_clone() {
    "$REAL_RM" -rf "$1"
    git clone -q --no-local "$tmp/repo-origin.git" "$1" 2>/dev/null
    git -C "$1" config "url.$tmp/repo-origin.git.insteadOf" "https://github.com/$NWO.git"
    git -C "$1" remote set-url origin "https://github.com/$NWO.git"
    cp "$LEDGER" "$1/.git/cr-critic-scores.jsonl"
}

case_25e_head_fetch() {
    local clone="$E2E/clone"
    ui_pr
    g push -q -f origin "$SHA:refs/pull/$PR/head"
    fresh_clone "$clone"
    check "25e-head-fetch: the clone lacks the head" "$(git -C "$clone" cat-file -e "$SHA^{commit}" 2>/dev/null && echo has || echo lacks)" lacks
    RUN_HIMMEL_REPO=$clone RUN_CWD=$clone go
    contains "25e-head-fetch: fetched then judged" "$line" "[PASS] 25e."
    check "25e-head-fetch: the run fetched the head" "$(git -C "$clone" cat-file -e "$SHA^{commit}" 2>/dev/null && echo has || echo lacks)" has
    fresh_clone "$clone"
    git -C "$tmp/repo-origin.git" update-ref -d "refs/pull/$PR/head"
    RUN_HIMMEL_REPO=$clone RUN_CWD=$clone go
    check "25e-head-fetch: a fetch failure exits 1" "$rc" "1"
    contains "25e-head-fetch: a fetch failure" "$line" "[FAIL] 25e. unread head"
}

case_e2e_openrouter() {
    local log="$E2E/openrouter.log" w d
    ui_pr
    stub_kit
    for d in lib verify; do
        "$REAL_RM" -rf "${KIT:?}/scripts/$d"
        mkdir -p "$KIT/scripts/$d"
        for w in "$HERE"/../../"$d"/*; do ln -s "$(cd "$HERE/../../$d" && pwd)/${w##*/}" "$KIT/scripts/$d/"; done
    done
    for w in lib/himmel-secrets verify/openrouter-slim-runner.sh; do
        "$REAL_RM" -rf "${KIT:?}/scripts/$w"
        printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 1\n' "$w" "$log" > "$KIT/scripts/$w"
        chmod +x "$KIT/scripts/$w"
    done
    : > "$log"
    "$KIT/scripts/lib/himmel-secrets" get openrouter_api_key; "$KIT/scripts/verify/openrouter-slim-runner.sh"
    check "e2e-openrouter: both tripwires fire when called" "$(grep -ci openrouter "$log")" 2
    : > "$log"
    RUN_SCRIPT="$KIT/scripts/handover/chief-kit/ready-check.sh" HIMMEL_SLIM_SECRETS_BIN="$KIT/scripts/lib/himmel-secrets" go
    contains "e2e-openrouter: the 25e fixture run passes" "$line" "[PASS] 25e."
    check "e2e-openrouter: 25e runs neither the runner nor the OpenRouter key lookup" "$(grep -i openrouter "$log")" ""
}

reset_stubs
for c in $1; do
    main_reset
    "case_$c" || { echo "FAIL - case $c did not run"; fails=$((fails+1)); }
done
[ "$fails" -eq 0 ]
)

status=0
if [ -n "${CASES:-}" ]; then
    run_cases "$(printf '%s' "$CASES" | tr ',-' ' _')" || status=1
else
    run_cases "25e_optout_ui 25e_browser 25e_tree" &
    browser_pid=$!
    run_cases "25e_vm 25e_feat 25e_inputs 25e_keyless 25e_head_fetch e2e_openrouter" || status=1
    wait "$browser_pid" || status=1
fi
echo "---"
if [ "$status" -eq 0 ]; then
    echo "ALL PASS"
else
    echo "FAILED"
fi
exit "$status"
