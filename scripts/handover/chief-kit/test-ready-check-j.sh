#!/usr/bin/env bash
# Promise: ready-check.sh refuses the same-model floor, a commit without its trailers or ticket, a bad coverage section and a missing user summary.
# shellcheck disable=SC2059  # the key prefix is spliced into printf format strings on purpose
# shellcheck disable=SC2015,SC2030,SC2031,SC2034,SC2153,SC2154
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
set -uo pipefail
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

cf_hd="$tmp/cf-handover"
mkdir -p "$cf_hd/tester/tp-anchor/verdicts" || exit 1
: > "$tmp/cf-not-a-dir" || exit 1
reset_stubs

rc_main0=$(git -C "$REPO" rev-parse "$SHA^")
rc_commit() { git -C "$REPO" commit-tree "$@" </dev/null; }
rc_blob=$(printf 'main\n' | git -C "$REPO" hash-object -w --stdin)
rc_main=$(rc_commit -m "chore: main moves on" -p "$rc_main0" "$(printf '100644 blob %s\tmain-side.txt\n' "$rc_blob" | git -C "$REPO" mktree)")
rc_onto_main() { git -C "$REPO" push -qf origin "$1:refs/heads/main" && git -C "$REPO" update-ref refs/remotes/origin/main "$1"; }
rc_reviewed="$SHA"
rc_merge=$(rc_commit -m "Merge main" -p "$rc_reviewed" -p "$rc_main" "$(git -C "$REPO" merge-tree --write-tree "$rc_reviewed" "$rc_main")")
rc_test_side=$(rc_commit -m "test: a side row" -p "$rc_main0" "$(printf '100755 blob %s\ttest-x.sh\n' "$rc_blob" | git -C "$REPO" mktree)")
rc_tests_tree=$(git -C "$REPO" merge-tree --write-tree "$rc_reviewed" "$rc_test_side")
rc_tests=$(rc_commit -m "test: one more row" -p "$rc_reviewed" "$rc_tests_tree")
rc_onto_main "$rc_main"
export STUB_OR_BASE_SHA="$rc_main"
SHA="$rc_merge"
carry_row() { printf '{"kind":"avail","branch":"%s","head":"%s","model":"claude","status":"ok","detail":"trivial-descendant of reviewed head %s (carried by clear-cr-marker)"}\n' "$1" "$SHA" "$rc_reviewed"; }
{ printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}\n' "$rc_reviewed"; carry_row feat/"$kp"-100-thing; } > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "carry-row: exit 0" "$rc" "0"
contains "carry-row: check 4 passes" "$out" "[PASS] 4."
carry_row feat/"$kp"-100-thing > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "carry-row-unreviewed: exit 1" "$rc" "1"
contains "carry-row-unreviewed: check 4 fails" "$out" "[FAIL] 4."
{ printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}\n' "$rc_reviewed"; carry_row other-branch; } > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "carry-row-other-branch: exit 1" "$rc" "1"
contains "carry-row-other-branch: check 4 fails" "$out" "[FAIL] 4."
SHA="$rc_tests"
{ printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}\n' "$rc_reviewed"; carry_row feat/"$kp"-100-thing; } > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "13392 carry-row over a test-only commit: exit 1" "$rc" "1"
contains "13392 carry-row over a test-only commit: check 4 fails" "$out" "[FAIL] 4."
contains "13392 ...and names the way on" "$out" "is not a clean merge of main into it (or git fetch origin is owed) - run /pr-check at this head"
SHA="$rc_merge"
{ printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}\n' "$rc_reviewed"; carry_row feat/"$kp"-100-thing; } > "$LEDGER"
rc_trunk=$(rc_commit -m "chore: trunk moves on" -p "$rc_main0" "$rc_main0^{tree}")
rc_next=$(rc_commit -m "chore: main moves again" -p "$rc_main" "$rc_main^{tree}")
rc_origin_head() { git -C "$REPO" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$1"; }
rc_base_row() {
    rc=0; out="$(run)" || rc=$?
    contains "14127 base $1: check 4 answers" "$out" "[$2] 4."
    [ "$2" = PASS ] || contains "14127 base $1: ...and names the base" "$out" "is not in the base GitHub names for this pull request"
}
rc_onto_main "$rc_main0"
git -C "$REPO" update-ref refs/remotes/origin/side "$rc_main"
rc_origin_head side
STUB_OR_BASE_SHA="$rc_main0" rc_base_row 1 FAIL
rc_onto_main "$rc_main"
rc_origin_head main
STUB_OR_BASE_SHA="$rc_main0" rc_base_row 2 FAIL
git -C "$REPO" symbolic-ref -d refs/remotes/origin/HEAD
STUB_OR_BASE_SHA="$rc_trunk" rc_base_row 3 FAIL
STUB_OR_BASE_FAIL=1 rc_base_row 4 FAIL
STUB_OR_BASE_SHA=0123456789abcdef0123456789abcdef01234567 rc_base_row 6 FAIL
STUB_OR_BASE_SHA="$rc_next" rc_base_row 5 PASS
git -C "$REPO" update-ref -d refs/remotes/origin/side
unset STUB_OR_BASE_SHA
SHA="$rc_reviewed"
rc_onto_main "$rc_main0"
seed_ledger_ok

reset_stubs
: > "$LEDGER"
(cd "$REPO" && CR_LEDGER="$LEDGER" bash "$HERE/../../cr/ledger-append.sh" avail \
    --branch feat/"$kp"-100-thing --head "$SHA" --model claude --status ok) || exit 1
(cd "$REPO" && CR_LEDGER="$LEDGER" bash "$HERE/../../cr/ledger-append.sh" avail \
    --branch feat/"$kp"-100-thing --head "$SHA" --model codex --status ok) || exit 1
rc=0; out="$(run)" || rc=$?
check "docs-audit critic-row: exit 0" "$rc" "0"
contains "docs-audit critic-row: check 4 passes" "$out" "[PASS] 4."

: > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "no-review-record: exit 1" "$rc" "1"
contains "no-review-record: check 4 fails" "$out" "[FAIL] 4."

(cd "$REPO" && CR_LEDGER="$LEDGER" bash "$HERE/../../cr/ledger-append.sh" avail \
    --branch feat/"$kp"-100-thing --head "$SHA" --model claude --status ok) || exit 1
(cd "$REPO" && CR_LEDGER="$LEDGER" bash "$HERE/../../cr/ledger-append.sh" avail \
    --branch feat/"$kp"-100-thing --head "$SHA" --model codex --status unavailable --reason rate-limit) || exit 1
rc=0; out="$(run)" || rc=$?
check "docs-audit critic-unavailable: exit 1" "$rc" "1"
contains "docs-audit critic-unavailable: check 4 fails" "$out" "[FAIL] 4."
seed_ledger_ok

fl_home="$tmp/fl-home"; fl_off_home="$tmp/fl-off-home"; fl_keys="$tmp/fl-keys"
mkdir -p "$fl_home/.himmel" "$fl_off_home/.himmel" || exit 1
printf '{"policy":{"CR_FLOOR_FALLBACK":"claude-only"}}\n' > "$fl_home/.himmel/config.json"
printf '{"policy":{"CR_FLOOR_FALLBACK":""}}\n' > "$fl_off_home/.himmel/config.json"
fl_nokey_home="$tmp/fl-nokey-home"
mkdir -p "$fl_nokey_home/.himmel" || exit 1
printf '{"policy":{}}\n' > "$fl_nokey_home/.himmel/config.json"
export HIMMEL_POLICY_FOLLOWS_HOME=1 CR_FLOOR_KEY_DIR="$fl_keys"
node "$HERE/../../cr/claude-floor.mjs" init-key >/dev/null 2>&1 || exit 1
fl_head="$(git -C "$REPO" rev-parse HEAD)"
saved_sha="$SHA"; SHA="$fl_head"
fl_row() {
    (cd "$REPO" && CR_LEDGER="$LEDGER" bash "$HERE/../../cr/ledger-append.sh" avail \
        --branch feat/"$kp"-100-thing --head "$SHA" --model "$1" --status "$2" ${3:+--reason "$3"}) || exit 1
}
fl_artifact() {
    local base diff
    base=$(git -C "$REPO" rev-parse refs/remotes/origin/main) || exit 1
    diff=$(git -C "$REPO" -c core.abbrev=10 diff --no-color --no-ext-diff "$base...$SHA" | git -C "$REPO" hash-object --stdin) || exit 1
    mkdir -p "$REPO/.git/cr-floor"
    printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"s1","dispatch_id":"d1","findings":[]}\n' "$SHA" "$base" "$diff" > "$tmp/fl-art.json"
    printf '{"id":"d1","status":"completed","outcome":{"is_error":false,"session_id":"s1"}}\n' > "$tmp/fl-reg.json"
    node "$HERE/../../cr/claude-floor.mjs" sign "$tmp/fl-art.json" "$tmp/fl-reg.json" > "$REPO/.git/cr-floor/$SHA.json" || exit 1
}
fl_exhausted_ledger() {
    : > "$LEDGER"
    fl_row claude-floor ok
    fl_row codex unavailable quota-long
    fl_row gemini-api unavailable quota-5h
}
fl_artifact
export HANDOVER_DIR="$cf_hd" USER_SLUG=tester

reset_stubs
RUN_HOME="$fl_off_home"
fl_exhausted_ledger
rc=0; out="$(run)" || rc=$?
check "floor-fallback empty policy: exit 1" "$rc" "1"
contains "floor-fallback empty policy: check 4 fails" "$out" "[FAIL] 4."
notcontains "floor-fallback empty policy: no same-model floor line" "$out" "ON THE SAME-MODEL FLOOR"

CR_FLOOR_FALLBACK=claude-only
export CR_FLOOR_FALLBACK
rc=0; out="$(run)" || rc=$?
unset CR_FLOOR_FALLBACK
check "floor-fallback process env cannot loosen: exit 1" "$rc" "1"
contains "floor-fallback process env cannot loosen: check 4 fails" "$out" "[FAIL] 4."
notcontains "floor-fallback process env cannot loosen: no same-model floor line" "$out" "ON THE SAME-MODEL FLOOR"

RUN_HOME="$fl_nokey_home"
CR_FLOOR_FALLBACK=claude-only
export CR_FLOOR_FALLBACK
rc=0; out="$(run)" || rc=$?
unset CR_FLOOR_FALLBACK
check "floor-fallback policy key absent + inherited env cannot loosen: exit 1" "$rc" "1"
contains "floor-fallback policy key absent + inherited env: check 4 fails" "$out" "[FAIL] 4."
notcontains "floor-fallback policy key absent + inherited env: no same-model floor line" "$out" "ON THE SAME-MODEL FLOOR"
notcontains "floor-fallback policy key absent + inherited env: no false is-set diagnostic" "$out" "CR_FLOOR_FALLBACK=claude-only is set"

RUN_HOME="$fl_home"
rc=0; out="$(run)" || rc=$?
check "floor-fallback operator claude-only, lanes exhausted: exit 0" "$rc" "0"
contains "floor-fallback operator claude-only: audited PASS line" "$out" "[PASS] 4. CR ledger (ON THE SAME-MODEL FLOOR via policy.CR_FLOOR_FALLBACK=claude-only; exhausted: codex(reason=quota-long), gemini-api(reason=quota-5h))"

: > "$LEDGER"
fl_row claude-floor ok
fl_row gemini-api unavailable quota-5h
rc=0; out="$(run)" || rc=$?
check "floor-fallback a configured lane (codex) with no row at all: exit 1" "$rc" "1"
contains "floor-fallback unrecorded configured lane: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback unrecorded configured lane: names the lane" "$out" "configured non-Claude lane codex has no exhausted avail row"

fl_exhausted_ledger
fl_nogo="$cf_hd/tester/tp-anchor/verdicts/q-fl-veto"
mkdir -p "$fl_nogo" || exit 1
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT q-fl-veto - judge\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\npr: %s\nmodel: gemini-4-carbon\neffort: high\n\nblocking defect\n' "$SHA" "$PR" > "$fl_nogo/judge.md" || exit 1
rc=0; out="$(HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "floor-fallback a NO-GO verdict at the head vetoes the floor: exit 1" "$rc" "1"
contains "floor-fallback NO-GO at head: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback NO-GO at head: names the veto" "$out" "never overrides it"
notcontains "floor-fallback NO-GO at head: no same-model floor line" "$out" "ON THE SAME-MODEL FLOOR"
rm -rf "$fl_nogo" || exit 1
rc=0; out="$(HANDOVER_DIR="$tmp/cf-not-a-dir" USER_SLUG=tester run)" || rc=$?
check "floor-fallback an unresolvable verdict store fails closed: exit 1" "$rc" "1"
contains "floor-fallback unresolvable verdict store: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback unresolvable verdict store: names the resolution failure" "$out" "verdict store unreadable / unresolvable"
notcontains "floor-fallback unresolvable verdict store: no same-model floor line" "$out" "ON THE SAME-MODEL FLOOR"

: > "$LEDGER"
fl_row claude-floor ok
rc=0; out="$(run)" || rc=$?
check "floor-fallback a non-empty panel with no non-Claude row: exit 1" "$rc" "1"
contains "floor-fallback no non-Claude row: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback no non-Claude row: names silence" "$out" "silence is not exhaustion"

fl_exhausted_ledger
fl_row codex unavailable timeout
rc=0; out="$(run)" || rc=$?
check "floor-fallback timeout lane: exit 1" "$rc" "1"
contains "floor-fallback timeout lane: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback timeout lane: names the lane" "$out" "codex(status=unavailable,reason=timeout)"

: > "$LEDGER"
fl_row claude-floor ok
fl_row codex unavailable timeout
rc=0; out="$(run)" || rc=$?
check "floor-fallback the only non-Claude lane timed out: exit 1" "$rc" "1"
contains "floor-fallback only lane timed out: names the lane" "$out" "codex(status=unavailable,reason=timeout)"

fl_exhausted_ledger
fl_row gemini-api unavailable auth
rc=0; out="$(run)" || rc=$?
check "floor-fallback auth lane: exit 1" "$rc" "1"
contains "floor-fallback auth lane: check 4 fails" "$out" "[FAIL] 4."

fl_exhausted_ledger
fl_row coderabbit unavailable vacuous
rc=0; out="$(run)" || rc=$?
check "floor-fallback vacuous coderabbit counts as exhausted: exit 0" "$rc" "0"
contains "floor-fallback vacuous coderabbit: audited PASS line" "$out" "ON THE SAME-MODEL FLOOR"

fl_exhausted_ledger
fl_row codex unavailable vacuous
rc=0; out="$(run)" || rc=$?
check "floor-fallback vacuous on a non-coderabbit lane: exit 1" "$rc" "1"

: > "$LEDGER"
fl_row codex unavailable quota-long
rc=0; out="$(run)" || rc=$?
check "floor-fallback no claude-floor row: exit 1" "$rc" "1"
contains "floor-fallback no claude-floor row: check 4 fails" "$out" "[FAIL] 4."

: > "$LEDGER"
fl_row claude ok
fl_row codex unavailable quota-long
rc=0; out="$(run)" || rc=$?
check "floor-fallback a session-written claude row is not the floor: exit 1" "$rc" "1"

fl_exhausted_ledger
cp "$REPO/.git/cr-floor/$SHA.json" "$tmp/fl-art.good"
rm -f "$REPO/.git/cr-floor/$SHA.json"
rc=0; out="$(run)" || rc=$?
check "floor-fallback missing provenance: exit 1" "$rc" "1"
contains "floor-fallback missing provenance: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback missing provenance: names the artifact" "$out" "no floor artifact"
jq 'del(.stamp)' "$tmp/fl-art.good" > "$REPO/.git/cr-floor/$SHA.json"
rc=0; out="$(run)" || rc=$?
check "floor-fallback unsigned provenance: exit 1" "$rc" "1"
contains "floor-fallback unsigned provenance: check 4 fails" "$out" "[FAIL] 4."
jq '.diff_hash = "0000000000000000000000000000000000000000"' "$tmp/fl-art.good" > "$tmp/fl-art.forged"
node "$HERE/../../cr/claude-floor.mjs" sign "$tmp/fl-art.forged" "$tmp/fl-reg.json" > "$REPO/.git/cr-floor/$SHA.json" || exit 1
rc=0; out="$(run)" || rc=$?
check "floor-fallback forged diff hash: exit 1" "$rc" "1"
contains "floor-fallback forged diff hash: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback forged diff hash: names the diff-hash mismatch" "$out" "floor artifact diff hash does not match the diff"
cp "$tmp/fl-art.good" "$REPO/.git/cr-floor/$SHA.json"

fl_exhausted_ledger
printf '{"kind":"finding","ts":"2026-01-01T00:00:01Z","branch":"feat/%s-100-thing","head":"%s","model":"codex","finding_id":"codex-1","severity":"crit","verdict":"agreed","artifact":"diff","perspective":"off"}\n' "$kp" "$SHA" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "floor-fallback open blocking finding: exit 1" "$rc" "1"
contains "floor-fallback open blocking finding: check 4 fails" "$out" "[FAIL] 4."
contains "floor-fallback open blocking finding: names the refusal" "$out" "open finding(s) at the head"

RUN_HOME=
SHA="$saved_sha"
unset HIMMEL_POLICY_FOLLOWS_HOME CR_FLOOR_KEY_DIR HANDOVER_DIR USER_SLUG
seed_ledger_ok

reset_stubs
STUB_COMMITS='[{"messageHeadline":"feat(x): ['"$KP"'-1] add thing","messageBody":"Security reviewed: manual"},{"messageHeadline":"fix(x): ['"$KP"'-2] tweak","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "missing-platforms: exit 1" "$rc" "1"
contains "missing-platforms: check 5 fails" "$out" "missing 'Platforms tested:'"

reset_stubs
STUB_COMMITS='[{"messageHeadline":"feat(x): ['"$KP"'-1] add thing","messageBody":"Platforms tested: linux"},{"messageHeadline":"fix(x): ['"$KP"'-2] tweak","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "missing-security: exit 1" "$rc" "1"
contains "missing-security: check 5 fails" "$out" "missing 'Security reviewed:'"

reset_stubs
STUB_FILES="docs/handover/running-a-chief.md"
STUB_COMMITS='[{"messageHeadline":"docs: ['"$KP"'-1] note","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "docs-only: exit 0" "$rc" "0"
contains "docs-only: check 5 passes" "$out" "[PASS] 5."

reset_stubs
STUB_FILES="scripts/telegram/README.md"
STUB_COMMITS='[{"messageHeadline":"docs: ['"$KP"'-1] note","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "scripts-readme-only: exit 0" "$rc" "0"
contains "scripts-readme-only: check 5 passes" "$out" "[PASS] 5."
contains "scripts-readme-only: platforms not needed" "$out" "Platforms tested (needed=0)"

reset_stubs
STUB_FILES="scripts/x/run.sh"
STUB_COMMITS='[{"messageHeadline":"fix(x): ['"$KP"'-1] tweak","messageBody":"Security reviewed: manual"}]'
rc=0; out="$(run)" || rc=$?
check "scripts-sh-only: exit 1" "$rc" "1"
contains "scripts-sh-only: check 5 fails" "$out" "missing 'Platforms tested:'"

reset_stubs
STUB_FILES="scripts/telegram/README.md
scripts/x/run.sh"
STUB_COMMITS='[{"messageHeadline":"fix(x): ['"$KP"'-1] tweak","messageBody":"Security reviewed: manual"}]'
rc=0; out="$(run)" || rc=$?
check "scripts-mixed: exit 1" "$rc" "1"
contains "scripts-mixed: check 5 fails" "$out" "missing 'Platforms tested:'"

reset_stubs
STUB_FILES_FAIL=1
rc=0; out="$(run)" || rc=$?
check "files-unreadable: exit 1" "$rc" "1"
contains "files-unreadable: check 5 fails" "$out" "[FAIL] 5. cannot read PR files"

reset_stubs
STUB_COMMITS='[{"messageHeadline":"docs: ['"$KP"'-1] note","messageBody":""},{"messageHeadline":"fix(x): ['"$KP"'-2] code","messageBody":"Platforms tested: linux\nSecurity reviewed: manual"}]'
rc=0; out="$(run)" || rc=$?
check "later-commit-trailers: exit 0" "$rc" "0"
contains "later-commit-trailers: check 5 passes" "$out" "[PASS] 5."

reset_stubs
STUB_COMMITS='[{"messageHeadline":"docs: ['"$KP"'-1] note","messageBody":""},{"messageHeadline":"fix(x): ['"$KP"'-2] code","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "no-trailer-anywhere: exit 1" "$rc" "1"
contains "no-trailer-anywhere: check 5 fails" "$out" "[FAIL] 5."
contains "no-trailer-anywhere: names platforms" "$out" "missing 'Platforms tested:'"
contains "no-trailer-anywhere: names security" "$out" "missing 'Security reviewed:'"

reset_stubs
M5=5555555555555555555555555555555555555555
L5=6666666666666666666666666666666666666666
STUB_MERGE_OIDS="$M5"
STUB_COMMITS='[{"oid":"'"$M5"'","messageHeadline":"chore(x): ['"$KP"'-1] merge main","messageBody":"Platforms tested: linux\nSecurity reviewed: manual"},{"oid":"'"$L5"'","messageHeadline":"fix(x): ['"$KP"'-2] tweak","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "merge-only-trailer: exit 1" "$rc" "1"
contains "merge-only-trailer: check 5 fails" "$out" "[FAIL] 5."


reset_stubs
STUB_COMMITS='[{"messageHeadline":"docs: ['"$KP"'-1] note","messageBody":"Platforms tested: Linux\nSecurity reviewed: Manual — x"},{"messageHeadline":"fix(x): ['"$KP"'-2] code","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "mixed-case-trailers: exit 0" "$rc" "0"
contains "mixed-case-trailers: check 5 passes" "$out" "[PASS] 5."

reset_stubs
STUB_COMMITS='[{"messageHeadline":"feat(x): ['"$KP"'-1] add thing","messageBody":"Platforms tested: linux\nSecurity reviewed: outbound write is one PR comment"},{"messageHeadline":"fix(x): ['"$KP"'-2] tweak","messageBody":"Security reviewed: ad-hoc — reason"}]'
rc=0; out="$(run)" || rc=$?
check "split-verdict-security: exit 0" "$rc" "0"
contains "split-verdict-security: check 5 passes" "$out" "[PASS] 5."

reset_stubs
STUB_COMMITS='[{"messageHeadline":"feat(x): ['"$KP"'-1] add thing","messageBody":"Platforms tested: yes\nSecurity reviewed: ad-hoc — reason"},{"messageHeadline":"fix(x): ['"$KP"'-2] tweak","messageBody":"Platforms tested: linux"}]'
rc=0; out="$(run)" || rc=$?
check "split-verdict-platforms: exit 0" "$rc" "0"
contains "split-verdict-platforms: check 5 passes" "$out" "[PASS] 5."

reset_stubs
I1=7777777777777777777777777777777777777777
I2=8888888888888888888888888888888888888888
I3=9999999999999999999999999999999999999999
STUB_MERGE_OIDS="$I2"
STUB_COMMITS='[{"oid":"'"$I1"'","messageHeadline":"feat(x): ['"$KP"'-1] add thing","messageBody":"Platforms tested: linux\nSecurity reviewed: outbound write is one PR comment"},{"oid":"'"$I2"'","messageHeadline":"chore(x): ['"$KP"'-1] merge main","messageBody":"Security reviewed: ad-hoc — reason"},{"oid":"'"$I3"'","messageHeadline":"fix(x): ['"$KP"'-2] tweak","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "incident-shape: exit 1" "$rc" "1"
contains "incident-shape: check 5 names security" "$out" "missing 'Security reviewed:'"

reset_stubs
STUB_COMMITS='[{"messageHeadline":"feat(x): ['"$KP"'-1] add thing","messageBody":"Platforms tested: linux\nSecurity reviewed: manual"},{"messageHeadline":"fix(x): tweak with no ticket","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "missing-ticket: exit 1" "$rc" "1"
contains "missing-ticket: check 6 fails" "$out" "[FAIL] 6."
contains "missing-ticket: names the offending subject" "$out" "tweak with no ticket"

reset_stubs
STUB_COMMITS='[{"messageHeadline":"feat(x): add a long subject that runs past the seventy character mark…","messageBody":"… and ends with ('"$KP"'-1)\n\nPlatforms tested: linux\nSecurity reviewed: manual"}]'
rc=0; out="$(run)" || rc=$?
contains "truncated-subject: ticket in body remainder passes check 6" "$out" "[PASS] 6."

STUB_COMMITS='[{"messageHeadline":"feat(x): add a long subject that runs past the seventy character mark…","messageBody":"… and ends with no id at all\n\nPlatforms tested: linux\nSecurity reviewed: manual"}]'
rc=0; out="$(run)" || rc=$?
contains "truncated-subject: no ticket anywhere fails check 6" "$out" "[FAIL] 6."
contains "truncated-subject: FAIL names the rebuilt subject" "$out" "mark and ends with no id at all"

STUB_COMMITS='[{"messageHeadline":"feat(x): add a long subject that runs past the seventy character mark…","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
contains "truncated-subject: empty body still fails check 6, never a silent pass" "$out" "[FAIL] 6."

STUB_COMMITS='[{"messageHeadline":"feat(x): a genuine subject that really ends in an ellipsis…","messageBody":"see ('"$KP"'-1) in the body\n\nPlatforms tested: linux\nSecurity reviewed: manual"}]'
rc=0; out="$(run)" || rc=$?
contains "truncated-subject: a body without the continuation marker is not joined" "$out" "[FAIL] 6."

reset_stubs
MERGE_OID=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
STUB_FILES="docs/handover/running-a-chief.md"
STUB_COMMITS='[{"oid":"'"$MERGE_OID"'","messageHeadline":"Merge remote-tracking branch '"'"'origin/main'"'"' into fix/x","messageBody":""},{"oid":"111111111111111111111111111111111111111a","messageHeadline":"fix(x): ['"$KP"'-1] tweak","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "merge-commit unexempt (no STUB_MERGE_OIDS): exit 1" "$rc" "1"
contains "merge-commit unexempt: check 6 fails at base" "$out" "[FAIL] 6."

STUB_MERGE_OIDS="$MERGE_OID"
rc=0; out="$(run)" || rc=$?
check "merge-commit exempt: exit 0" "$rc" "0"
contains "merge-commit exempt: check 6 passes" "$out" "[PASS] 6."

reset_stubs
STUB_MERGE_OIDS="$MERGE_OID"
STUB_COMMITS='[{"oid":"'"$MERGE_OID"'","messageHeadline":"Merge remote-tracking branch '"'"'origin/main'"'"' into fix/x","messageBody":""},{"oid":"111111111111111111111111111111111111111a","messageHeadline":"fix(x): tweak with no ticket","messageBody":"Platforms tested: linux\nSecurity reviewed: manual"}]'
rc=0; out="$(run)" || rc=$?
check "merge-plus-unticketed: exit 1" "$rc" "1"
contains "merge-plus-unticketed: check 6 fails" "$out" "[FAIL] 6."
contains "merge-plus-unticketed: names the offending subject, not the merge" "$out" "tweak with no ticket"

EXT_ALLOW="$tmp/ticket-id-internal-authors.txt"
printf '# test allowlist\nyotamleo\n' > "$EXT_ALLOW"
export TICKET_ID_INTERNAL_AUTHORS_FILE="$EXT_ALLOW"
EXT_COMMITS='[{"oid":"111111111111111111111111111111111111111a","messageHeadline":"fix(hooks): [SCRUM-1] [#4078] one","messageBody":"Platforms tested: linux\nSecurity reviewed: manual"},{"oid":"222222222222222222222222222222222222222b","messageHeadline":"fix(hooks): [SCRUM-1] [#4078] two","messageBody":""},{"oid":"333333333333333333333333333333333333333c","messageHeadline":"test(hooks): [SCRUM-1] [#4079] three","messageBody":""}]'

reset_stubs
STUB_AUTHOR=Goomal STUB_PR_TITLE='fix(hooks): ['"$KP"'-100] thing' STUB_COMMITS="$EXT_COMMITS"
rc=0; out="$(run)" || rc=$?
contains "external-author keyed title: check 6 passes" "$out" "[PASS] 6."
contains "external-author keyed title: exemption line is not silent" "$out" "external contributor and the PR title carries a ticket ID"
contains "external-author keyed title: names the author" "$out" "PR author Goomal"

STUB_PR_TITLE='fix(hooks): a title with no ticket'
rc=0; out="$(run)" || rc=$?
contains "external-author unkeyed title: check 6 fails" "$out" "[FAIL] 6."

STUB_AUTHOR=yotamleo STUB_PR_TITLE='fix(hooks): ['"$KP"'-100] thing'
rc=0; out="$(run)" || rc=$?
contains "internal-author keyed title: check 6 fails" "$out" "[FAIL] 6."
contains "internal-author keyed title: names the subject" "$out" "[#4078] one"

MERGE_OID=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
STUB_AUTHOR=Goomal STUB_MERGE_OIDS="$MERGE_OID"
STUB_COMMITS='[{"oid":"'"$MERGE_OID"'","messageHeadline":"Merge remote-tracking branch '"'"'origin/main'"'"' into fix/x","messageBody":"Platforms tested: linux\nSecurity reviewed: manual"},{"oid":"111111111111111111111111111111111111111a","messageHeadline":"fix(x): ['"$KP"'-1] tweak","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
contains "external-author merge + keyed: check 6 passes" "$out" "[PASS] 6. every commit subject carries a ticket ID"

STUB_COMMITS="$EXT_COMMITS"; unset STUB_MERGE_OIDS
rc=0; out="$(STUB_AUTHOR_EMPTY=1 run)" || rc=$?
contains "empty author: check 6 fails closed" "$out" "[FAIL] 6."
rc=0; out="$(TICKET_ID_INTERNAL_AUTHORS_FILE="$tmp/no-such-allowlist" run)" || rc=$?
contains "unreadable allowlist: check 6 fails closed" "$out" "[FAIL] 6."

STUB_AUTHOR=dependabot
rc=0; out="$(run)" || rc=$?
contains "bot author: check 6 fails" "$out" "[FAIL] 6."
STUB_AUTHOR=app/dependabot
rc=0; out="$(run)" || rc=$?
contains "app/ bot author: check 6 fails" "$out" "[FAIL] 6."
unset TICKET_ID_INTERNAL_AUTHORS_FILE

reset_stubs
rc=0; out="$(run)" || rc=$?
contains "coverage all-done: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY='## Summary\nthing\n'
rc=0; out="$(run)" || rc=$?
check "coverage missing section: exit 1" "$rc" "1"
contains "coverage missing section: check 7 fails" "$out" "[FAIL] 7."
notcontains "coverage missing section: check 24 is not the failure" "$out" "[FAIL] 24."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-99999\n'
rc=0; out="$(run)" || rc=$?
check "coverage deferred to nonexistent key: exit 1" "$rc" "1"
contains "coverage nonexistent key: check 7 fails" "$out" "[FAIL] 7."
contains "coverage nonexistent key: names the key" "$out" "$KP-99999"

for st in 51 52 53; do
    reset_stubs
    STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred \xe2\x86\x92 HIMMEL-'"$st"'\n'
    seed_deferral "HIMMEL-$st"
    rc=0; out="$(run)" || rc=$?
    check "coverage deferred to closed key HIMMEL-$st: exit 1" "$rc" "1"
    contains "coverage closed key HIMMEL-$st: check 7 fails" "$out" "[FAIL] 7."
    contains "coverage closed key HIMMEL-$st: names the closed status" "$out" "HIMMEL-$st already"
done

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred \xe2\x86\x92 '"$KP"'-50\n'
seed_deferral $KP-50
rc=0; out="$(run)" || rc=$?
check "coverage deferred to open key: exit 0" "$rc" "0"
contains "coverage open key: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
rc=0; out="$(run)" || rc=$?
check "coverage deferred to a raw-created newer ticket: exit 1" "$rc" "1"
contains "coverage raw-created ticket: check 7 fails" "$out" "[FAIL] 7."
contains "coverage raw-created ticket: names the key and the residual verb" "$out" "$KP-200 was made by a raw jira create"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-201\n'
seed_deferral $KP-201
rc=0; out="$(run)" || rc=$?
check "coverage deferred to a residual-labelled newer ticket: exit 0" "$rc" "0"
contains "coverage residual-labelled ticket: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-202\n'
seed_deferral $KP-202
rc=0; out="$(run)" || rc=$?
check "coverage deferred to a residual-depth-only label: exit 1" "$rc" "1"
contains "coverage residual-depth-only label: names the raw-create refusal" "$out" "$KP-202 was made by a raw jira create"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
STUB_PR_BRANCH='feat/'"$kp"'-300-later-ticket'
seed_deferral $KP-200
rc=0; out="$(run)" || rc=$?
check "coverage deferred to a ticket older than the PR's own: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
STUB_PR_TITLE='feat(x): ['"$KP"'-300] a title that names a newer key'
rc=0; out="$(run)" || rc=$?
check "coverage: a PR title naming a newer key does not make an older raw ticket pass: exit 1" "$rc" "1"
contains "coverage title key ignored: names the raw-create refusal" "$out" "$KP-200 was made by a raw jira create"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
STUB_PR_TITLE='feat(x): ['"$KP"'-300] a title that names a newer key'
STUB_PR_BRANCH=''
seed_deferral $KP-200
rc=0; out="$(run)" || rc=$?
check "coverage: an empty branch name leaves no own key, only the residual label passes: exit 1" "$rc" "1"
contains "coverage empty branch: names the raw-create refusal" "$out" "$KP-200 was made by a raw jira create"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-203\n'
rc=0; out="$(run)" || rc=$?
check "coverage: a description line reading 'Labels: residual' is not the label: exit 1" "$rc" "1"
contains "coverage fake label line: names the raw-create refusal" "$out" "$KP-203 was made by a raw jira create"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-50\n'
STUB_JIRA_DOWN=1
rc=0; out="$(run)" || rc=$?
check "coverage jira unreachable: exit 1" "$rc" "1"
contains "coverage jira unreachable: reads UNKNOWN" "$out" "UNKNOWN"
case "$out" in *"[PASS] 7."*) echo "FAIL - coverage jira unreachable: must not PASS"; fails=$((fails+1)) ;; *) echo "ok - coverage jira unreachable: no PASS" ;; esac

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: maybe later\n'
rc=0; out="$(run)" || rc=$?
check "coverage unmarked line: exit 1" "$rc" "1"
contains "coverage unmarked line: check 7 fails" "$out" "[FAIL] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n'
rc=0; out="$(run)" || rc=$?
check "coverage empty section: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: not done\n'
rc=0; out="$(run)" || rc=$?
check "coverage 'not done': exit 1" "$rc" "1"
contains "coverage 'not done': check 7 fails" "$out" "[FAIL] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done pending verification\n'
rc=0; out="$(run)" || rc=$?
check "coverage 'done pending verification': exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done.\n- ask two: **done**\n'
rc=0; out="$(run)" || rc=$?
check "coverage 'done.' / bold done: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-54\n'
rc=0; out="$(run)" || rc=$?
check "coverage blank jira status: exit 1" "$rc" "1"
contains "coverage blank jira status: reads UNKNOWN" "$out" "UNKNOWN"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50 pending verification\n'
seed_deferral $KP-50
rc=0; out="$(run)" || rc=$?
check "coverage deferral with trailing prose: exit 1" "$rc" "1"
contains "coverage deferral with trailing prose: names the unmarked line" "$out" "unmarked line"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50.\n- ask two: deferred \xe2\x86\x92 **'"$KP"'-50**\n'
seed_deferral $KP-50
rc=0; out="$(run)" || rc=$?
check "coverage deferral with trailing punctuation/bold: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-55\n'
rc=0; out="$(run)" || rc=$?
check "coverage malformed jira reply: exit 1" "$rc" "1"
contains "coverage malformed jira reply: reads UNKNOWN" "$out" "UNKNOWN"


reset_stubs
rc=0; out="$(run7)" || rc=$?
check "only 7 clean body: exit 0" "$rc" "0"
contains "only 7 clean body: check 7 passes" "$out" "[PASS] 7."
contains "only 7 clean body: says PASS" "$out" "COVERAGE-LINT PASS"
notcontains "only 7 clean body: runs no other check" "$out" "[PASS] 1."
contains "only 7 clean body: check 24 passes" "$out" "[PASS] 24. user summary: the body opens with a user summary"

reset_stubs
rc=0; out="$(run)" || rc=$?
contains "24 default summary: the item passes" "$out" "[PASS] 24. user summary: the body opens with a user summary"
notcontains "24 default summary: no failure" "$out" "[FAIL] 24."

reset_stubs
rc=0; out="$(STUB_SUMMARY='' run)" || rc=$?
check "24 no summary: exit 1" "$rc" "1"
contains "24 no summary: the item names the reason" "$out" "[FAIL] 24. user summary: no '## User summary' section"
contains "24 no summary: the template follows, indented seven spaces" "$out" "       ## User summary"
notcontains "24 no summary: the item does not pass" "$out" "[PASS] 24."

reset_stubs
rc=0; out="$(STUB_SUMMARY='' run7)" || rc=$?
check "24 only 7 no summary: exit 1" "$rc" "1"
contains "24 only 7 no summary: the item names the reason" "$out" "[FAIL] 24. user summary: no '## User summary' section"
contains "24 only 7 no summary: says FAIL" "$out" "COVERAGE-LINT FAIL"

reset_stubs
STUB_AUTHOR=app/dependabot; STUB_FILES="package.json"; STUB_PR_TITLE='chore(deps): bump left-pad from 1.0.0 to 1.0.1'
out="$(STUB_SUMMARY='' run)" || true
contains "24 Dependabot dependency-only PR with no summary: not needed" "$out" "[PASS] 24. user summary: not needed"
notcontains "24 Dependabot dependency-only PR with no summary: no failure" "$out" "[FAIL] 24."

reset_stubs
STUB_AUTHOR=yotamleo; STUB_FILES="package.json"
out="$(STUB_SUMMARY='' run)" || true
contains "24 another author's dependency-only PR with no summary: fails" "$out" "[FAIL] 24. user summary: no '## User summary' section"

reset_stubs
STUB_HEAD=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef STUB_UNRESOLVED=3
rc=0; out="$(run7)" || rc=$?
check "only 7 ignores items 1-6: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: done pending verification\n- ask three: deferred -> '"$KP"'-50 (see thread)\n'
rc=0; out="$(run7)" || rc=$?
check "only 7 trailing text: exit 1" "$rc" "1"
contains "only 7 trailing text: names the failing line" "$out" "ask two: done pending verification"
contains "only 7 trailing text: names the second failing line" "$out" "ask three: deferred -> $KP-50 (see thread)"
contains "only 7 trailing text: prints the done shape" "$out" "- <ask>: done"
contains "only 7 trailing text: prints the deferred shape" "$out" "- <ask>: deferred → HIMMEL-<n>"
contains "only 7 trailing text: says marker LAST" "$out" "marker LAST"
contains "only 7 trailing text: says FAIL" "$out" "COVERAGE-LINT FAIL"

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
