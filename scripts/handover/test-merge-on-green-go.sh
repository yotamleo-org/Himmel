#!/usr/bin/env bash
# Part 3 of test-merge-on-green.sh (the chief GO rows and what follows them); it sources part 1 with MOG_LIB_ONLY=1 for the harness.
# Promise: a merge never presses past the chief GO, the judge verdicts, the lock or the post-merge record rules.
# shellcheck disable=SC2034  # MOG_LIB_ONLY is read by the sourced harness
set -uo pipefail
MOG_LIB_ONLY=1
# shellcheck source=scripts/handover/test-merge-on-green.sh
. "$(dirname "${BASH_SOURCE[0]}")/test-merge-on-green.sh"

echo "== merge-on-green.sh tests (part 3) =="
export ARMAUTOMERGE=1

mog_go_fixture

HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "2919-a: chief worker without a GO file → exit 17"
assert_err_has "2919-a: stderr names the expected GO path" "has no chief GO ($GO_ROOT/.locks/go/77.$GO_SHA)"
assert_audit_has "2919-a: audited as a policy refusal" "REFUSED reason=policy-refused phase=chief-go"
assert_audit_lacks "2919-a: no merge intent recorded" "MERGING"
no_merge_call "2919-a: no merge call"

HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "2919-a2: dry-run chief worker without a GO file → exit 17" -- --dry-run
assert_audit_lacks "2919-a2: no DRYRUN would-merge line" "DRYRUN"

HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT/absent" STUB_SHA="$GO_SHA" \
    run_mog 17 "2919-a3: chief worker with an unresolvable handover root → exit 17"
no_merge_call "2919-a3: no merge call"

go_write "$GO_ROOT" 77 "$GO_SHA"
MOG_ANCHOR_GIT=1 MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 0 "2919-b: chief worker with a GO for the certified head → merged" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
assert_merge_has "2919-b: merge pins the certified head" "--match-head-commit $GO_SHA"
assert_audit_lacks "8918-a4: a bare --go on the PR's own branch still merges, never exit 27" "go-no-open-pr"
assert_audit_has "2919-b: MERGED recorded" "MERGED repo="
assert_err_has "2919-b: the verified GO evidence is printed" "GO evidence: file=$GO_ROOT/.locks/go/77.$GO_SHA pr=77 head=$GO_SHA"
GO_B_GHLOG=$(awk '!d && sub(/^pr view 77 --json state,url,number,/, "pr view --json state,url,number,") { d = 1 } 1' "$LAST_GH_LOG")
# shellcheck disable=SC2016  # the single quotes hold the chain command for a child shell
[ "$(_as_agy bash -c '. "$1"; agy_lane_role; :' _ "$SCRIPT_DIR/../lib/go-gate.sh" 2>/dev/null)" = worker ] || { echo "FAIL: calibration: the worker chain does not print worker"; exit 1; }
HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" MOG_WRAP=_as_agy \
    run_mog 17 "agy-a: an Antigravity worker without --go → exit 17"
assert_audit_has "agy-a: audited as a policy refusal" "REFUSED reason=policy-refused phase=chief-go"
no_merge_call "agy-a: no merge call"
MOG_ANCHOR_GIT=1 MOG_WRAP=_as_agy HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 0 "agy-b: an Antigravity worker with a GO for the certified head → merged" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
assert_merge_has "agy-b: merge pins the certified head" "--match-head-commit $GO_SHA"
MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=mog_nogate_setup STUB_SHA="$GO_SHA" \
    run_mog 17 "agy-c: a scratch anchor without go-gate.sh → exit 17 before any merge"
no_merge_call "agy-c: no merge call"
mog_stale_export
MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=mog_nogate_setup STUB_SHA="$GO_SHA" \
    run_mog 17 "agy-d: a stale exported agy_lane_role plus a missing go-gate.sh → exit 17"
no_merge_call "agy-d: no merge call"
unset -f agy_lane_role

go_write_ct() {
    local ct="$1" root="$2" head rem=""
    shift 2
    [ "$ct" = yes ] || rem='Remaining: slice 2\n\n'
    for head in "$@"; do :; done
    (cd "$GO_READY_REPO" && HIMMEL_REPO="$GO_READY_REPO" READY_STUB_HEAD="$head" READY_STUB_NWO=owner/repo READY_STUB_BODY="## Ticket coverage\n- ask: done\n\n${rem}RED then GREEN: the new row failed before the change\n" HANDOVER_DIR="$root" \
        PATH="$GO_READY_REPO/.bin:$GO_WRITER_BIN:$PATH" bash "$GO_WRITER" --contract "$ct" "$@" >/dev/null 2>&1)
}
ct_run() {
    MOG_ANCHOR_GIT=1 MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
        run_mog "$@"
}
CT_GO="$GO_ROOT/.locks/go/77.$GO_SHA"
CT_BODY_NONE="just a summary"
CT_TITLE="feat(jira): [ACME-374] reconciler"

go_write_ct yes "$GO_ROOT" 77 "$GO_SHA"
if grep -qx 'contract=yes' "$CT_GO"; then pass; else fail "ct-a: go.sh --contract yes writes a contract=yes line"; fi
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="$CT_BODY_NONE" \
    ct_run 0 "ct-b: a contract=yes GO merges a body with no remainder without --jira-transition (was exit 26)" -- --go "$CT_GO"
assert_audit_lacks "ct-b: no partial-remainder refusal" "partial-remainder"
assert_err_has "ct-b: the GO evidence names the contract" "contract=yes mac=verified"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="$CT_BODY_NONE" \
    ct_run 0 "ct-b2: a contract=yes GO plus the flag agrees" -- --go "$CT_GO" --jira-transition

go_write_ct no "$GO_ROOT" 77 "$GO_SHA"
if grep -qx 'contract=no' "$CT_GO"; then pass; else fail "ct-c: go.sh --contract no writes a contract=no line"; fi
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="$CT_BODY_NONE" \
    ct_run 26 "ct-d: a contract=no GO still enforces the Remaining: line" -- --go "$CT_GO"
assert_audit_has "ct-d: audited as a missing remainder" "REFUSED reason=partial-remainder-missing"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="Remaining: slice 2" \
    ct_run 0 "ct-d2: a contract=no GO with a Remaining: line merges" -- --go "$CT_GO"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="Remaining: slice 2" \
    ct_run 17 "ct-e: contract=no GO and --jira-transition contradict" -- --go "$CT_GO" --jira-transition
assert_err_has "ct-e: stderr names both values" "GO is contract=no but --jira-transition says contract=yes"
no_merge_call "ct-e: no merge call"

go_write_ct yes "$GO_ROOT" 77 "$GO_SHA" || fail "ct-f: go.sh wrote no GO"
sed -i.bak 's/^contract=yes$/contract=no/' "$CT_GO"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="Remaining: slice 2" \
    ct_run 17 "ct-f: a GO whose contract line was edited fails the mac" -- --go "$CT_GO"
no_merge_call "ct-f: no merge call"
go_write_ct yes "$GO_ROOT" 77 "$GO_SHA" || fail "ct-f2: go.sh wrote no GO"
grep -v '^contract=' "$CT_GO" > "$CT_GO.cut" && mv "$CT_GO.cut" "$CT_GO"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="Remaining: slice 2" \
    ct_run 17 "ct-f2: a ct GO with the contract line stripped fails the mac" -- --go "$CT_GO"
rm -f "$CT_GO.bak"
ct_legacy_go() {
    printf 'pr=77\nhead=%s\nmac=%s\n' "$GO_SHA" "$(bash -c '. "$1"; go_mac 77 "$2" owner/repo' _ "$SCRIPT_DIR/../lib/go-gate.sh" "$GO_SHA")" > "$CT_GO"
}
ct_legacy_go
if [ "$(date -u +%s)" -lt 1797120000 ]; then
    STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="Remaining: slice 2" \
        ct_run 0 "ct-g: a legacy GO without contract= is accepted before the sunset" -- --go "$CT_GO"
    assert_err_has "ct-g: the evidence names the legacy contract" "contract=legacy mac=verified"
fi
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="Remaining: slice 2" MERGE_ON_GREEN_NOW_EPOCH=1797120001 \
    ct_run 17 "ct-h: a legacy GO without contract= is refused after the sunset" -- --go "$CT_GO"
assert_err_has "ct-h: the refusal names the legacy GO" "legacy GO without contract; re-run go.sh"
no_merge_call "ct-h: no merge call"
if [ "$(date -u +%s)" -ge 1797120000 ]; then
    STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="Remaining: slice 2" MERGE_ON_GREEN_NOW_EPOCH=1 \
        ct_run 17 "ct-h2: a clock override earlier than the real clock cannot revive a legacy GO" -- --go "$CT_GO"
fi
go_write_ct yes "$GO_ROOT" 77 "$GO_SHA"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="$CT_BODY_NONE" MERGE_ON_GREEN_NOW_EPOCH=1797120001 \
    ct_run 0 "ct-i: a contract GO is unaffected by the sunset" -- --go "$CT_GO"
go_write "$GO_ROOT" 77 "$GO_SHA"

MOG_PENDING="" MOG_PENDING_BROKEN=""
mog_nogo_setup() {
    local rec q v t vf vroot
    MOG_NOGO_SCOPE="u/$(basename "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
    vroot="$GO_ROOT/$MOG_NOGO_SCOPE/verdicts"
    if [ -n "${MOG_NOGO_LATE:-}" ]; then
        vroot="$GO_ROOT/late"
        export STUB_LAND_FROM="$vroot" STUB_LAND_TO="$GO_ROOT/$MOG_NOGO_SCOPE/verdicts"
    fi
    git -C "$1" fetch -q "$GO_READY_REPO" "$GO_SHA" && git -C "$1" fetch -q "$GO_READY_REPO" "$GO_OLD" || return 1
    [ -z "${MOG_NOGO_FETCH:-}" ] || git -C "$1" fetch -q "$MOG_SIDE" "$MOG_FAR" || return 1
    if [ -n "${MOG_NOGO_SHIM:-}" ]; then
        # shellcheck disable=SC2016  # the stub's own text
        printf '#!/usr/bin/env bash\ncase "$*" in *"merge-base --is-ancestor %s %s") echo q >> "%s/order.q"; [ "$(grep -c q "%s/order.q")" -ne 3 ] || cp -R "%s"/. "%s"/ ;; esac\nexec "%s" "$@"\n' \
            "$GO_SHA" "${MOG_NOGO_AT:-$GO_X}" "$1" "$1" "$MOG_NOGO_SHIM" "$vroot" "$(command -v git)" > "$1/bin/git" && chmod +x "$1/bin/git" || return 1
    fi
    if [ -n "${MOG_PENDING:-}" ]; then
        local pdir="$GO_ROOT/$MOG_NOGO_SCOPE/judge-pending" spec="spec: /s/$MOG_PENDING.json"
        if [ -n "${MOG_NOGO_LATE:-}" ]; then
            export STUB_LAND_TO="$pdir"; pdir=$vroot
        fi
        [ -z "${MOG_PENDING_BROKEN:-}" ] || spec=""
        mkdir -p "$pdir"
        local mhead=${MOG_PENDING_HEAD:-$GO_SHA}
        printf 'qid: %s\npr: 77\nhead: %s\ndispatched-at: 2026-11-02T00:00:00Z\ndispatched-epoch: 1793577600\n%s\n' "$MOG_PENDING" "$mhead" "$spec" > "$pdir/77.$mhead.$MOG_PENDING"
    fi
    for rec in $MOG_NOGO; do
        IFS=, read -r q v t x h p <<< "$rec"
        vf="$vroot/$q/judge-$q.md"
        mkdir -p "$(dirname "$vf")"
        # shellcheck disable=SC2016  # literal backticks in the verdict line
        printf '# VERDICT %s - judge\n\nwritten-at: %s\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %s\nmodel: claude-opus-5-5\neffort: high\n' "$q" "$t" "$v" "${h:-$GO_SHA}" "${p:-77}" > "$vf"
        if [ -n "$x" ] && [ "$v" = NO-GO ]; then
            printf 'nogo-cause: %s\n' "$x" >> "$vf"
        elif [ -n "$x" ]; then
            printf 'supersedes: %s/judge-%s:%s\n' "$x" "$x" "$(bash -c '. "$1"; _go_sha256 < "$2"' _ "$SCRIPT_DIR/../lib/go-gate.sh" "$vroot/$x/judge-$x.md")" >> "$vf"
        fi
        [ -z "$p" ] || printf '\nreason\n\npr: 77\n' >> "$vf"
        printf 'mac: %s\n' "$(bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$SCRIPT_DIR/../lib/go-gate.sh" "$MOG_NOGO_SCOPE" "$q" "judge-$q" < "$vf")" >> "$vf"
    done
}
mog_nogo_run() {
    MOG_NOGO_SCOPE=""
    MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=mog_nogo_setup HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
        run_mog "$1" "$2" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
    [ -z "$MOG_NOGO_SCOPE" ] || rm -rf "${GO_ROOT:?}/$MOG_NOGO_SCOPE"
    rm -rf "${GO_ROOT:?}/late"; unset STUB_LAND_FROM STUB_LAND_TO
}
MOG_NOGO="" mog_nogo_run 0 "11770-a0: control - the GO with no verdict merges"
MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z" mog_nogo_run 17 "11770-a: a judge NO-GO at the head refuses the merge on a valid GO → exit 17"
assert_err_has "11770-a: stderr names the NO-GO" "verdict K holds a NO-GO for head ${GO_SHA:0:8}"
assert_err_has "11770-a: a real NO-GO asks for a new judge round" "for a new judge round"
assert_audit_has "11770-a: audited as a policy refusal" "REFUSED reason=policy-refused phase=chief-go-nogo"
no_merge_call "11770-a: no merge call"
MOG_PENDING=P MOG_NOGO="" mog_nogo_run 28 "13632: a judge still reading holds the merge on a valid GO → exit 28"
assert_err_has "13632: stderr names the judge" "judge P has no verdict yet for head ${GO_SHA:0:8}"
assert_err_has "13632: stderr says to wait" "wait for its verdict"
assert_err_lacks "13632: held at the first read" "checked again just before the merge"
assert_audit_has "13632: audited as a skip" "SKIPPED reason=judge-reading"
no_merge_call "13632: no merge call"
MOG_PENDING=P MOG_NOGO_LATE=1 MOG_NOGO="" mog_nogo_run 28 "13632 late: a judge sent out after the first read holds the merge → exit 28"
assert_err_has "13632 late: held at the second read" "checked again just before the merge"
assert_audit_lacks "13632 late: no MERGING intent recorded" "MERGING"
no_merge_call "13632 late: no merge call"
MOG_PENDING=P MOG_PENDING_BROKEN=1 MOG_NOGO="" mog_nogo_run 17 "13632 broken: an unreadable marker refuses the merge → exit 17"
assert_err_has "13632 broken: stderr says why" "whether a judge is still running is unknown"
no_merge_call "13632 broken: no merge call"
MOG_PENDING=P MOG_NOGO_LATE=1 MOG_PENDING_BROKEN=1 MOG_NOGO="" mog_nogo_run 17 "13632 late broken: a marker that turns up unreadable before the merge call refuses → exit 17"
assert_audit_has "13632 late broken: audited as a late refusal" "REFUSED reason=policy-refused phase=chief-go-nogo-late"
no_merge_call "13632 late broken: no merge call"
MOG_PENDING=P MOG_NOGO="P,GO,2026-11-03T00:00:00Z" mog_nogo_run 0 "13632 answered: a marker with its judge's verdict beside it merges"
assert_audit_has "13632 answered: MERGED recorded" "MERGED repo="
MOG_NOGO="J,GO,2026-11-01T00:00:00Z K,NO-GO,2026-11-02T00:00:00Z" mog_nogo_run 17 "11770-b: a NO-GO written after the head's judge GO refuses → exit 17"
no_merge_call "11770-b: no merge call"
MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z,ci J,GO,2026-11-03T00:00:00Z,K" mog_nogo_run 0 "11770-c (11542): a judge GO at the head written after K's ci NO-GO and naming it supersedes it → merged"
assert_audit_has "11770-c: MERGED recorded" "MERGED repo="
MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z,ci J,GO,2026-11-03T00:00:00Z" mog_nogo_run 17 "11770-c2 (11542): a later judge GO at the head that names nothing does not supersede it → exit 17"
no_merge_call "11770-c2: no merge call"
MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z,defect J,GO,2026-11-03T00:00:00Z,K" mog_nogo_run 17 "11770-c3 (11542): a named defect NO-GO is never superseded → exit 17"
no_merge_call "11770-c3: no merge call"
MOG_NOGO_LATE=1 MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z" mog_nogo_run 17 "11770-d: a NO-GO landing after the chief-GO gate, before the merge call → exit 17"
assert_audit_has "11770-d: audited as a late refusal" "REFUSED reason=policy-refused phase=chief-go-nogo-late"
assert_audit_lacks "11770-d: no MERGING intent recorded" "MERGING"
no_merge_call "11770-d: no merge call"
cp "$GO_ROOT/.locks/go/77.$GO_SHA" "$GO_ROOT/plain-go"
printf 'pr=77\nhead=%s\ntrust-reviewed=J\ncontract=yes\nmac=%s\n' "$GO_SHA" "$(bash -c '. "$1"; go_mac 77 "$2" owner/repo J yes' _ "$SCRIPT_DIR/../lib/go-gate.sh" "$GO_SHA")" > "$GO_ROOT/.locks/go/77.$GO_SHA"
git -C "$GO_READY_REPO" update-ref refs/heads/mog-carry "$GO_SHA"
mog_carry_setup() {
    local vf
    mog_nogo_setup "$1" && cp "$SCRIPT_DIR/../lib/git-clean.sh" "$1/scripts/lib/git-clean.sh" && git -C "$1" fetch -q "$GO_READY_REPO" refs/heads/mog-carry || return 1
    vf="$GO_ROOT/$MOG_NOGO_SCOPE/verdicts/J/delta-noop-$GO_SHA.md"
    mkdir -p "$(dirname "$vf")"
    # shellcheck disable=SC2016  # literal backticks in the verdict line
    printf '# VERDICT J - delta-noop-%s\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 77\ndelta: no-op\ndelta-judged: %s\ndelta-class: none\n' "$GO_SHA" "$GO_SHA" "${MOG_CARRY_JUDGED:-$GO_OLD}" > "$vf"
    if [ -n "${MOG_CARRY_MAIN:-}" ]; then
        printf 'delta-main: %s\n' "$MOG_CARRY_MAIN" >> "$vf"
        printf '#!/usr/bin/env bash\necho %s\n' "$MOG_CARRY_MAIN" > "$1/scripts/cr/review-round.sh"
        printf '#!/usr/bin/env bash\necho none\n' > "$1/scripts/handover/chief-kit/delta-class.sh"
    fi
    printf 'mac: %s\n' "$(bash -c '. "$1"; go_verdict_mac "$2" J "$3"' _ "$SCRIPT_DIR/../lib/go-gate.sh" "$MOG_NOGO_SCOPE" "delta-noop-$GO_SHA" < "$vf")" >> "$vf"
}
mog_carry_run() {
    MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=mog_carry_setup HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
        run_mog "$1" "$2" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
    rm -rf "${GO_ROOT:?}/$MOG_NOGO_SCOPE"
}
MOG_NOGO="" mog_carry_run 17 "13392 V11: a GO that rests on a carry record from before the rule → exit 17"
assert_err_has "13392 V11: stderr says why" "names no main commit"
assert_err_has "13392 V11: stderr names the way on" "ask your chief for a judge at this head and a fresh GO"
assert_audit_has "13392 V11: audited as a policy refusal" "REFUSED reason=policy-refused phase=chief-go-carry"
no_merge_call "13392 V11: no merge call"
MOG_NOGO="J,GO,2026-11-02T00:00:00Z" mog_carry_run 0 "13392 W3: the judge's own GO at the head beside that carry record → merged"
assert_audit_has "13392 W3: MERGED recorded" "MERGED repo="
mog_base_run() {
    local judged
    judged=$(git -C "$GO_READY_REPO" rev-parse "$GO_SHA^") || { fail "$2 (setup: judged head)"; return; }
    MOG_CARRY_JUDGED="$judged" MOG_CARRY_MAIN="$judged" MOG_NOGO="J,GO,2026-11-02T00:00:00Z,,$judged" mog_carry_run "$1" "$2"
}
STUB_BASE_OID=$(git -C "$GO_READY_REPO" rev-parse "$GO_SHA^") mog_base_run 0 "14127 base 1: the merge command answers 0"
assert_audit_has "14127 base 1: MERGED recorded" "MERGED repo="
STUB_BASE_OID=$(git -C "$GO_READY_REPO" rev-parse "$GO_SHA^^") mog_base_run 17 "14127 base 2: the merge command answers 17"
assert_err_has "14127 base 2: stderr names the base" "is not in the base GitHub names for this pull request"
no_merge_call "14127 base 2: no merge call"
STUB_BASE_OID_FAIL=1 mog_base_run 17 "14127 base 3: the merge command answers 17"
assert_err_has "14127 base 3: stderr names the base" "is not in the base GitHub names for this pull request"
no_merge_call "14127 base 3: no merge call"
MOG_NOGO="J,GO,2026-11-02T00:00:00Z" mog_nogo_run 0 "14127 base 4: an approval at the head merges"
assert_gh_lacks "14127 base 4: no base read without a carry record" "--json baseRefOid"
MOG_NOGO="" mog_nogo_run 17 "13392 P2: a trust-reviewed GO whose judge has neither a GO nor a carry record at the head → exit 17"
assert_err_has "13392 P2: stderr says why" 'rules **GO** for head'
assert_audit_has "13392 P2: audited as a policy refusal" "REFUSED reason=policy-refused phase=chief-go-carry"
no_merge_call "13392 P2: no merge call"
mv "$GO_ROOT/plain-go" "$GO_ROOT/.locks/go/77.$GO_SHA"
nogo_scope=u/inherited HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 0 "11770-e: an inherited nogo_scope does not reach an operator merge with no GO"
assert_audit_has "11770-e: MERGED recorded" "MERGED repo="
MOG_NOGO="K,MAYBE,2026-11-02T00:00:00Z" mog_nogo_run 17 "11770-f: an unparsed verdict at the head refuses as a read failure → exit 17"
assert_err_has "11770-f: stderr says nothing was judged" "could not be read, so nothing was judged"
assert_err_lacks "11770-f: stderr asks for no new judge round" "for a new judge round"
MOG_NOGO_LATE=1 MOG_NOGO="K,MAYBE,2026-11-02T00:00:00Z" mog_nogo_run 17 "11770-g: an unparsed verdict landing before the merge call refuses as a read failure → exit 17"
assert_audit_has "11770-g: audited as a late refusal" "REFUSED reason=policy-refused phase=chief-go-nogo-late"
assert_err_has "11770-g: stderr says nothing was judged" "could not be read, so nothing was judged"
assert_err_lacks "11770-g: stderr asks for no new judge round" "for a new judge round"
STUB_PR_TITLE='fix(x): [ACME-1] restart' MOG_NOGO_LATE=1 STUB_LAND_ON_CHECKS=1 STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z" \
    mog_nogo_run 17 "11523-nogo-during-wait: a judge NO-GO landing while a restarted required check is awaited refuses the retry → exit 17"
assert_audit_has "11523-nogo-during-wait: audited as a late refusal" "REFUSED reason=policy-refused phase=chief-go-nogo-late"
assert_audit_has "11523-nogo-during-wait: the wait ran" "RESTART-PROBE result=restart"
assert_audit_lacks "11523-nogo-during-wait: no retry" "MERGE-RETRY"
assert_err_has "11523-nogo-during-wait: stderr names the NO-GO" "verdict K holds a NO-GO for head ${GO_SHA:0:8}"
if [ "$(grep -c '^pr merge ' "$LAST_GH_LOG")" -eq 1 ]; then pass; else fail "11523-nogo-during-wait: expected exactly the one refused merge call"; fi
assert_status_row "11523-nogo-during-wait: the restart row records nogo-refused" '.event == "merge-restart" and .result == "nogo-refused" and .key == "ACME-1" and .pr == "77" and .head == "'"$GO_SHA"'"'
assert_status_row "11523-nogo-during-wait: the pending merge intent is retired" '.event == "merge" and .result == "not-merged" and .stage == "restart-nogo" and .key == "ACME-1" and .pr == "77" and .head == "'"$GO_SHA"'"'
STUB_PR_TITLE='fix(x): [ACME-1] restart' MOG_NOGO_LATE=1 STUB_LAND_ON_VIEW=2 STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_NEW=1 MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z" \
    mog_nogo_run 17 "11523-nogo-after-last-read: a judge NO-GO landing during the final PR and repo read refuses the retry → exit 17"
assert_audit_has "11523-nogo-after-last-read: audited as a late refusal" "REFUSED reason=policy-refused phase=chief-go-nogo-late"
assert_audit_lacks "11523-nogo-after-last-read: no retry" "MERGE-RETRY"
if [ "$(grep -c '^pr merge ' "$LAST_GH_LOG")" -eq 1 ]; then pass; else fail "11523-nogo-after-last-read: expected exactly the one refused merge call"; fi

GO_X=$(git -C "$GO_READY_REPO" rev-parse "$GO_SHA^"); GO_XX=$(git -C "$GO_READY_REPO" rev-parse "$GO_SHA^^")
MOG_PENDING=P MOG_PENDING_HEAD="$GO_X" MOG_NOGO="" mog_nogo_run 28 "13632 earlier head: a marker at an earlier head holds the merge → exit 28"
assert_err_has "13632 earlier head: stderr names the judge and head" "judge P has no verdict yet for head ${GO_X:0:8}"
no_merge_call "13632 earlier head: no merge call"
MOG_PENDING=P MOG_PENDING_HEAD="$GO_X" MOG_NOGO="J,GO,2026-11-03T00:00:00Z" mog_nogo_run 0 "13632 earlier head cleared: a judge GO at the head clears it"
STUB_PR_TITLE='fix(x): [ACME-1] restart' MOG_NOGO_LATE=1 STUB_LAND_ON_CHECKS=1 STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 MOG_PENDING=P MOG_NOGO="" \
    mog_nogo_run 28 "13632 during wait: a judge sent out while a restarted required check is awaited holds the retry → exit 28"
assert_audit_has "13632 during wait: audited as a skip" "SKIPPED reason=judge-reading"
assert_audit_has "13632 during wait: the wait ran" "RESTART-PROBE result=restart"
assert_audit_lacks "13632 during wait: no retry" "MERGE-RETRY"
if [ "$(grep -c '^pr merge ' "$LAST_GH_LOG")" -eq 1 ]; then pass; else fail "13632 during wait: expected exactly the one refused merge call"; fi
assert_status_row "13632 during wait: the restart row records stop-refused" '.event == "merge-restart" and .result == "stop-refused" and .key == "ACME-1" and .pr == "77" and .head == "'"$GO_SHA"'"'
assert_status_row "13632 during wait: the pending merge intent is retired" '.event == "merge" and .result == "not-merged" and .stage == "restart-stop" and .key == "ACME-1" and .pr == "77" and .head == "'"$GO_SHA"'"'
MOG_CLONE="$MOG_SUITE_TMP/clone13632"
git clone -q "$GO_READY_REPO" "$MOG_CLONE" || fail "13632 second clone (setup: clone)"
mog_clone_setup() { mog_nogo_setup "$1" && git -C "$1" config --unset "url.$1/origin.git.insteadOf"; }
mog_clone_run() {
    MOG_NOGO_SCOPE=""
    MOG_CWD="$MOG_CLONE" MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP="$1" HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
        run_mog "$2" "$3" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
    [ -z "$MOG_NOGO_SCOPE" ] || rm -rf "${GO_ROOT:?}/$MOG_NOGO_SCOPE"
}
MOG_PENDING=P MOG_NOGO="" mog_clone_run mog_clone_setup 28 "13632 second clone: a merge pressed from another clone of himmel reads the same marker → exit 28"
assert_err_has "13632 second clone: stderr names the judge" "judge P has no verdict yet"
no_merge_call "13632 second clone: no merge call"
MOG_PENDING=P MOG_NOGO="" mog_clone_run mog_nogo_setup 17 "13632 second clone: an anchor origin that cannot be read refuses → exit 17"
assert_err_has "13632 second clone: stderr says why" "cannot be told from an adopted repository"
mog_fork_setup() {
    mog_clone_setup "$1" && git -C "$1" remote set-url origin https://github.com/fork/repo.git \
        && git -C "$1" remote add upstream https://github.com/owner/repo.git
}
MOG_PENDING=P MOG_NOGO="" mog_clone_run mog_fork_setup 17 "13632 second clone: the repository is a remote of the anchor and not its origin → exit 17"
assert_err_has "13632 fork origin: stderr says why" "is a remote of"
no_merge_call "13632 fork origin: no merge call"
MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z" mog_clone_run mog_clone_setup 17 "13632 second clone: a NO-GO in himmel's folder refuses → exit 17"
assert_err_has "13632 clone NO-GO: stderr names it" "verdict K holds a NO-GO for head ${GO_SHA:0:8}"
no_merge_call "13632 clone NO-GO: no merge call"
rm -rf "$MOG_CLONE"
MOG_SIDE="$MOG_SUITE_TMP/side56"; mkdir -p "$MOG_SIDE"
git clone -q --bare "$GO_READY_REPO" "$MOG_SIDE/r.git"; MOG_SIDE="$MOG_SIDE/r.git"
MOG_FAR=$(git -C "$MOG_SIDE" -c user.name=t -c user.email=t@example.invalid commit-tree -p "$GO_X" -m far "$GO_X^{tree}")
K56="K,NO-GO,2026-11-02T00:00:00Z," J56="J,GO,2026-11-03T00:00:00Z"
M56_J="$J56"
MOG_NOGO="$K56,$GO_X" mog_nogo_run 17 "11956-M1: a NO-GO at an earlier head refuses the merge"
assert_audit_has "11956-M1: audited at the first read" "phase=chief-go-nogo "
no_merge_call "11956-M1: no merge call"
MOG_NOGO="$K56,$GO_X $M56_J" mog_nogo_run 0 "11956-M2: a judge GO at the head covers it"
MOG_NOGO="$K56,$GO_OLD" mog_nogo_run 17 "11956-M3: a NO-GO at an orphaned head refuses"
no_merge_call "11956-M3: no merge call"
MOG_NOGO_LATE=1 MOG_NOGO="$K56,$GO_X" mog_nogo_run 17 "11956-M4: an earlier NO-GO landing after the first read refuses"
assert_audit_has "11956-M4: audited as a late refusal" "phase=chief-go-nogo-late"
no_merge_call "11956-M4: no merge call"
MOG_NOGO="$K56,$GO_X,78" mog_nogo_run 0 "11956-M5: another PR's NO-GO that quotes this PR does not refuse"
MOG_NOGO_SCOPE=""
MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=mog_nogo_setup MOG_NOGO="$K56,$GO_X" HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 0 "11956-M6: an operator merge with no GO reads neither rule"
[ -z "$MOG_NOGO_SCOPE" ] || rm -rf "${GO_ROOT:?}/$MOG_NOGO_SCOPE"
MOG_NOGO="$K56,$MOG_FAR $M56_J" mog_nogo_run 17 "11956-M7: a NO-GO at a missing commit refuses"
assert_err_has "11956-M7: stderr says nothing was judged" "could not be read, so nothing was judged"
MOG_NOGO_FETCH=1 MOG_NOGO="$K56,$MOG_FAR $M56_J" mog_nogo_run 0 "11956-M8: after the fetch the judge GO covers it"
MOG_NOGO="K,NO-GO,2026-11-04T00:00:00Z,,$GO_OLD $M56_J" mog_nogo_run 0 "11956-M9: a NO-GO stamped after its covering GO is covered"
MOG_L56="$GO_ROOT/land56"; mkdir -p "$MOG_L56/L"
# shellcheck disable=SC2016  # literal backticks in the verdict line
printf '# VERDICT L - judge\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\npr: 77\n' "$GO_SHA" > "$MOG_L56/L/judge-L.md"
MOG_NOGO_SHIM="$MOG_L56" MOG_NOGO="$K56,$GO_X $J56" mog_nogo_run 17 "11956-M10: a NO-GO at the head landing during the late order question refuses"
assert_audit_has "11956-M10: audited as a late refusal" "phase=chief-go-nogo-late"
no_merge_call "11956-M10: no merge call"
MOG_L57="$GO_ROOT/land57"; mkdir -p "$MOG_L57/L"
sed "s/$GO_SHA/$GO_X/" "$MOG_L56/L/judge-L.md" > "$MOG_L57/L/judge-L.md"
MOG_PAIR="K,NO-GO,2026-11-02T00:00:00Z,,$GO_XX J,GO,2026-11-03T00:00:00Z,,$GO_X"
MOG_NOGO="$MOG_PAIR" mog_nogo_run 0 "11956-M12 control: J's GO between covers K's NO-GO"
MOG_NOGO_AT="$GO_XX" MOG_NOGO_SHIM="$MOG_L57" MOG_NOGO="$MOG_PAIR" mog_nogo_run 17 "11956-M12: a NO-GO at the covering head landing during the late order question refuses"
assert_err_has "11956-M12: L landed and is named" "verdict L holds a NO-GO for the earlier head ${GO_X:0:8}"
assert_audit_has "11956-M12: audited as a late refusal" "phase=chief-go-nogo-late"
no_merge_call "11956-M12: no merge call"
MOG_OLDLIB="$GO_ROOT/oldlib56.sh"
sed '/^go_earlier_nogo() ($/,/^)$/d' "${GO_GATE_SRC:-$SCRIPT_DIR/../lib/go-gate.sh}" > "$MOG_OLDLIB"
if ! grep -q '^go_head_go() ($' "$MOG_OLDLIB" || grep -q '^go_earlier_nogo()' "$MOG_OLDLIB"; then fail "11956-M11 setup: the library must lack go_earlier_nogo only"; fi
mog_stale_earlier
GO_GATE_SRC="$MOG_OLDLIB" MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z,,$GO_X" mog_nogo_run 17 "11956-M11: a library without go_earlier_nogo refuses, whatever the caller exported"
unset -f go_earlier_nogo
assert_err_has "11956-M11: stderr names the load failure" "cannot load go_head_nogo"
no_merge_call "11956-M11: no merge call"
rm -rf "$MOG_L56" "$MOG_L57" "$MOG_OLDLIB" "${MOG_SIDE%/r.git}"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "7165-a: chief worker without --go (valid GO on disk) → exit 17"
assert_err_has "7165-a: stderr says --go is required" "needs --go $GO_ROOT/.locks/go/77.$GO_SHA"
assert_audit_has "7165-a: audited as a policy refusal" "REFUSED reason=policy-refused phase=chief-go-flag"
no_merge_call "7165-a: no merge call"

go_write "$GO_ROOT" 77 "$GO_OLD"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "7165-b: --go for another head → exit 17" -- --go "$GO_ROOT/.locks/go/77.$GO_OLD"
assert_err_has "7165-b: stderr names the expected GO path" "$GO_ROOT/.locks/go/77.$GO_SHA"
no_merge_call "7165-b: no merge call"
rm -f "$GO_ROOT/.locks/go/77.$GO_OLD"

go_write "$GO_ROOT" 78 "$GO_SHA"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "7165-c: --go for another PR number → exit 17" -- --go "$GO_ROOT/.locks/go/78.$GO_SHA"
assert_err_has "7165-c: stderr names the expected GO path" "$GO_ROOT/.locks/go/77.$GO_SHA"
no_merge_call "7165-c: no merge call"
rm -f "$GO_ROOT/.locks/go/78.$GO_SHA"

HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "7165-d: --go for a missing file → exit 17" -- --go "$GO_ROOT/.locks/go/77.nonexistent"
no_merge_call "7165-d: no merge call"

HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "7165-e: operator path with a wrong --go → exit 17" -- --go "$GO_ROOT/.locks/go/78.$GO_SHA"
no_merge_call "7165-e: no merge call"

MOG_ANCHOR_GIT=1 MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" STUB_NO_CWD_PR=1 \
    run_mog 0 "9917-a: --go from a cwd with no PR resolves the GO's PR → merged" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
assert_gh_has "9917-a: the PR query names the GO's PR" "pr view 77 --json state,url,number,headRefOid,baseRefName,isCrossRepository,headRefName"
assert_merge_has "9917-a: merge pins the certified head" "--match-head-commit $GO_SHA"
assert_audit_has "9917-a: MERGED recorded" "MERGED repo="
MOG_ANCHOR_GIT=1 MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" STUB_NO_CWD_PR=1 \
    run_mog 0 "9917-a2: --go --dry-run from a cwd with no PR → would merge" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA" --dry-run
assert_audit_has "9917-a2: dry run names the GO's PR" "DRYRUN would-merge repo=owner/repo pr=#77 sha=$GO_SHA"
no_merge_call "9917-a2: no merge call"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" STUB_NO_CWD_PR=1 \
    run_mog 17 "9917-b: a selector wins over the GO name → exit 17" -- 77 --go "$GO_ROOT/.locks/go/78.$GO_SHA"
assert_gh_lacks "9917-b: no query for the GO name's PR" "pr view 78 "
assert_err_has "9917-b: today's wrong-GO refusal" "--go $GO_ROOT/.locks/go/78.$GO_SHA is not the GO for PR #77 at $GO_SHA"
no_merge_call "9917-b: no merge call"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" STUB_NO_CWD_PR=1 \
    run_mog 27 "9917-c: a GO name not <pr>.<sha> → exit 27 as today" -- --go "$GO_ROOT/.locks/go/77.nonexistent"
assert_gh_lacks "9917-c: no PR taken from the name" "pr view 77 "
assert_err_has "9917-c: stderr says nothing merged" "nothing merged"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" STUB_NO_CWD_PR=1 \
    run_mog 17 "9917-d: a GO name at another head → exit 17" -- --go "$GO_ROOT/.locks/go/77.$GO_OLD"
assert_err_has "9917-d: today's wrong-GO refusal" "--go $GO_ROOT/.locks/go/77.$GO_OLD is not the GO for PR #77 at $GO_SHA — pass --go $GO_ROOT/.locks/go/77.$GO_SHA"
no_merge_call "9917-d: no merge call"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" STUB_NO_CWD_PR=1 STUB_STATE=MERGED \
    run_mog 0 "9917-e: the GO's PR already MERGED → exit 0" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
assert_err_has "9917-e: stderr says already merged" "already merged"
no_merge_call "9917-e: no merge call"

rm -f "$GO_ROOT/.locks/go/77.$GO_SHA"
go_write "$GO_ROOT" 77 "$GO_OLD"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "2919-c: chief worker with only a stale GO → exit 17"
assert_err_has "2919-c: stderr says a stale GO is never reused" "a GO for an older head is stale"
no_merge_call "2919-c: no merge call"

mv "$GO_ROOT/.locks/go/77.$GO_OLD" "$GO_ROOT/.locks/go/77.$GO_SHA"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "2919-c2: a stale GO renamed to the certified path → exit 17"
no_merge_call "2919-c2: no merge call"
rm -f "$GO_ROOT/.locks/go/77.$GO_SHA"

mkdir -p "$GO_ROOT/.locks/go"
printf 'pr=77\nhead=%s\nby=worker\nat=2026-09-24T00:00:00Z\n' "$GO_SHA" > "$GO_ROOT/.locks/go/77.$GO_SHA"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "3543: chief worker with a planted (mac-less) GO → exit 17"
assert_err_has "3543: stderr names the missing mac" "has no/invalid mac"
no_merge_call "3543: no merge call"
rm -f "$GO_ROOT/.locks/go/77.$GO_SHA"

MOG_ANCHOR_GIT=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" run_mog 0 "2919-d: marker unset, no GO → merged (operator path unchanged)"
assert_audit_lacks "2919-d: no chief-go refusal" "chief-go"
if [ "$(cat "$LAST_GH_LOG")" = "$GO_B_GHLOG" ]; then pass; else fail "2919-b/d: beyond naming PR 77 in its one PR query, the gated merge's gh calls differ from the unmarked merge's"; fi

HIMMEL_CONSOLE_LEG=0 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 0 "2919-d2: HIMMEL_CONSOLE_LEG=0, no GO → merged"

mkdir -p "$GO_ROOT/.locks/go" "$GO_ROOT/consoles"
VOICE_INBOX="$GO_ROOT/consoles/chief.md"
VOICE_WORKER_MSG="$GO_ROOT/worker-message.txt"
printf -- '- 10:00 [voice satellite=kitchen UNVERIFIED-SPEAKER] GO 77 %s\n' "$GO_SHA" > "$VOICE_INBOX"
printf -- 'GO 77 %s (voice satellite=kitchen UNVERIFIED-SPEAKER)\n' "$GO_SHA" > "$VOICE_WORKER_MSG"
rm -f "$GO_ROOT/.locks/go/77.$GO_SHA"

VOICE_BROKEN_GATE="$GO_ROOT/go-gate-honours-voice.sh"
{
    printf '. "%s"\n' "$SCRIPT_DIR/../lib/go-gate.sh"
    # shellcheck disable=SC2016  # the function body expands when the mutant runs
    printf '_go_gate_verify() { grep -qs "UNVERIFIED-SPEAKER.*GO" "$VOICE_INBOX" && return 0; return 2; }\n'
    printf 'go_gate_contract() { echo yes; }\n'
} > "$VOICE_BROKEN_GATE"

VOICE_INBOX="$VOICE_INBOX" VOICE_WORKER_MSG="$VOICE_WORKER_MSG" HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "7735-a: voice-tagged GO in the chief inbox and a worker message, no GO file → exit 17"
assert_err_has "7735-a: stderr still names the missing GO file" "has no chief GO ($GO_ROOT/.locks/go/77.$GO_SHA)"
no_merge_call "7735-a: no merge call"

VOICE_INBOX="$VOICE_INBOX" VOICE_WORKER_MSG="$VOICE_WORKER_MSG" HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "7735-b: voice-tagged GO plus --go for the absent file → exit 17" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
no_merge_call "7735-b: no merge call"

MOG_ANCHOR_GIT=1 MOG_WRAP=_as_claude GO_GATE_SRC="$VOICE_BROKEN_GATE" VOICE_INBOX="$VOICE_INBOX" HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 0 "7735-c: control — a gate that honours the voice line merges" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
rm -rf "$GO_ROOT"

TP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/mog-tp.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
TP_ROOT=$(cd "$TP_ROOT" && pwd)
TP_GO="$TP_ROOT/.locks/go"
TP_CI='[{"filename":".github/workflows/ci.yml"}]'
tp_mint() { go_write "$TP_ROOT" "$@"; }
export USER_SLUG=u
TP_SCOPE="u/$(basename "$(dirname "$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir)")" | tr "[:upper:]" "[:lower:]" | sed -E "s/[^a-z0-9]+/-/g; s/^-+//; s/-+\$//")"
mkdir -p "$TP_ROOT/$TP_SCOPE/verdicts/judge-N9"
# shellcheck disable=SC2016  # literal backticks in the verdict line
printf 'writer-session: native-fixture\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 77\nmodel: claude-opus-5-5\neffort: high\n' "$GO_SHA" > "$TP_ROOT/$TP_SCOPE/verdicts/judge-N9/a.md"
# shellcheck disable=SC2016  # literal backticks in the verdict line
printf 'writer-session: native-fixture\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 77\nmodel: claude-opus-5-5\neffort: high\n' "$GO_OLD" > "$TP_ROOT/$TP_SCOPE/verdicts/judge-N9/b.md"
mkdir -p "$HOME/.config/himmel"
[ -s "$HOME/.config/himmel/go-hmac.key" ] || printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
for tp_v in a b; do
    tp_mac="$(bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$(dirname "$0")/../lib/go-gate.sh" "$TP_SCOPE" judge-N9 "$tp_v" < "$TP_ROOT/$TP_SCOPE/verdicts/judge-N9/$tp_v.md")" || echo "FAIL: cannot sign verdict $tp_v" >&2
    printf 'mac: %s\n' "$tp_mac" >> "$TP_ROOT/$TP_SCOPE/verdicts/judge-N9/$tp_v.md"
done
tp_run() {
    MOG_ANCHOR_GIT=1 HANDOVER_DIR="$TP_ROOT" STUB_SHA="$GO_SHA" STUB_PR_FILES_JSON="${STUB_PR_FILES_JSON-$TP_CI}" run_mog "$@"
}

tp_run 21 "3895-a: trust-path PR with no GO → exit 21"
assert_audit_has "3895-a: audited as a trust-path refusal" "REFUSED reason=trust-path"
assert_err_has "3895-a: stderr names the matched path" ".github/workflows/ci.yml"
assert_gh_has "3895-a: the list is read from the default branch" "contents/scripts/ci/ci-trust-paths.txt?ref=main"
assert_clear_not_invoked "3895-a: nothing mutated before the refusal"
no_merge_call "3895-a: no merge call"

tp_run 21 "3895-a2: dry-run trust-path PR with no GO → exit 21" -- --dry-run
assert_audit_lacks "3895-a2: no DRYRUN would-merge line" "DRYRUN"

tp_mint 77 "$GO_SHA"
MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 tp_run 21 "3895-a3: chief worker with an ordinary GO on a trust-path PR → exit 21" -- --go "$TP_GO/77.$GO_SHA"
assert_err_has "3895-a3: stderr asks for a trust-reviewed GO" "trust-reviewed"
no_merge_call "3895-a3: no merge call"

tp_mint --trust-reviewed judge-N9 77 "$GO_SHA"
MOG_ANCHOR_SETUP=mog_judge_setup MOG_JUDGE_RECORD="$TP_ROOT/$TP_SCOPE/verdicts/judge-N9/a.md" MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 tp_run 0 "3895-b: chief worker with a trust-reviewed GO → merged" -- --go "$TP_GO/77.$GO_SHA"
assert_merge_has "3895-b: merge pins the certified head" "--match-head-commit $GO_SHA"
assert_audit_has "3895-b: the trust review rides the audit" "trust=judge-N9"
tp_run 0 "3895-b2: operator path with a trust-reviewed GO → merged"

sed -i.bak 's/^trust-reviewed=.*/trust-reviewed=judge-FORGED/' "$TP_GO/77.$GO_SHA"
tp_run 21 "3895-c: a trust GO whose id was edited → exit 21"
no_merge_call "3895-c: no merge call"
tp_mint 77 "$GO_SHA"
printf 'trust-reviewed=judge-N9\n' >> "$TP_GO/77.$GO_SHA"
tp_run 21 "3895-c2: an ordinary GO with an appended trust line → exit 21"
rm -f "$TP_GO/77.$GO_SHA"
tp_mint --trust-reviewed judge-N9 77 "$GO_OLD"
mv "$TP_GO/77.$GO_OLD" "$TP_GO/77.$GO_SHA"
tp_run 21 "3895-c3: a trust GO for another head, renamed → exit 21"
tp_mint --trust-reviewed judge-N9 78 "$GO_SHA"
mv "$TP_GO/78.$GO_SHA" "$TP_GO/77.$GO_SHA"
tp_run 21 "3895-c4: a trust GO for another PR, renamed → exit 21"
no_merge_call "3895-c4: no merge call"
rm -f "$TP_GO/77.$GO_SHA"

STUB_PR_FILES_JSON='[{"filename":"scripts/ci/ci-trust-paths.txt"}]' \
    tp_run 21 "3895-d: a PR shrinking ci-trust-paths.txt → exit 21"
assert_gh_has "3895-d: base-sourced read" "ci-trust-paths.txt?ref=main"
STUB_PR_FILES_JSON='[{"filename":"docs/x.yml","previous_filename":".github/workflows/ci.yml"}]' \
    tp_run 21 "3895-d2: a rename out of .github/ → exit 21"
for f in maintainer-except-contexts.txt cr-first-check-classes.tsv; do
    STUB_PR_FILES_JSON="[{\"filename\":\"scripts/ci/fixtures/$f\"}]" \
        tp_run 21 "13005: a PR editing the policy fixture $f → exit 21"
done

STUB_PR_FILES_JSON='[{"filename":"README.md"},{"filename":"docs/a.md"}]' \
    tp_run 0 "3895-e: non-trust PR, no GO → merged"
assert_audit_lacks "3895-e: no trust refusal" "trust-path"

STUB_PR_CHANGED_FILES=3001 \
    tp_run 21 "3895-f: listed files short of changed_files (3000-file cap) → exit 21"
STUB_PR_HEAD_SECOND=fedcba9876543210fedcba9876543210fedcba98 \
    tp_run 21 "3895-f2: head moved while listing files → exit 21"
STUB_PR_HEAD=fedcba9876543210fedcba9876543210fedcba98 STUB_PR_FILES_JSON='[{"filename":"README.md"}]' \
    tp_run 21 "3895-f3: PR head is not the certified sha → exit 21"
STUB_PR_FILES_FAIL=1 STUB_PR_FILES_JSON='[{"filename":"README.md"}]' \
    tp_run 21 "3895-f4: file list unreadable → exit 21"
STUB_TRUST_LIST_FAIL=1 STUB_PR_FILES_JSON='[{"filename":"README.md"}]' \
    tp_run 21 "3895-f5: trust list unreadable → exit 21"
STUB_TRUST_LIST=$'# only comments\n\n' STUB_PR_FILES_JSON='[{"filename":"README.md"}]' \
    tp_run 21 "3895-f6: empty trust list → exit 21"
STUB_TRUST_LIST=$'^scripts/[\n' STUB_PR_FILES_JSON='[{"filename":"README.md"}]' \
    tp_run 21 "3895-f7: invalid trust regex → exit 21"
STUB_TRUST_LIST_404=1 STUB_PR_FILES_JSON='[{"filename":"README.md"}]' \
    tp_run 21 "3895-f8: no trust list on the harness's own repo → exit 21"
STUB_TRUST_LIST=$(sed 's/$/\r/' "$SCRIPT_DIR/../ci/ci-trust-paths.txt") \
    tp_run 21 "3895-f10: CRLF trust list, trust-path PR with no GO → exit 21"
no_merge_call "3895-f10: no merge call"
STUB_TRUST_LIST=$(sed 's/^\(.\)/  \1/; s/$/ 	 /' "$SCRIPT_DIR/../ci/ci-trust-paths.txt") \
    tp_run 21 "3895-f11: blank-padded trust list, trust-path PR with no GO → exit 21"
no_merge_call "3895-f11: no merge call"
tp_mint --trust-reviewed judge-N9 77 "$GO_SHA"
MOG_ANCHOR_BEHIND=1 MOG_ANCHOR_DIVERGED=1 tp_run 21 "3895-f9: anchor diverged from origin, trust-path PR → exit 21"
assert_err_has "3895-f9: stderr says to pull the anchor" "behind"
no_merge_call "3895-f9: no merge call"
MOG_ANCHOR_BEHIND=1 tp_run 0 "7474-a: anchor one commit behind origin, trust-path PR → merged"
assert_merge_has "7474-a: merge pins the certified head" "--match-head-commit $GO_SHA"
assert_audit_has "7474-a: the trust review rides the audit" "trust=judge-N9"
rm -f "$TP_GO/77.$GO_SHA"
MOG_ANCHOR_BEHIND=1 tp_run 21 "7474-b: anchor behind origin, trust-path PR with no GO → exit 21"
no_merge_call "7474-b: no merge call"
tp_mint --trust-reviewed judge-N9 77 "$GO_SHA"
MOG_ANCHOR_BEHIND=1 tp_run 21 "7474-c: dry-run, anchor behind origin, trust-path PR → exit 21" -- --dry-run
assert_audit_lacks "7474-c: the anchor was not fast-forwarded" "ANCHOR fast-forwarded"
tp_mint --trust-reviewed judge-N9 77 "$GO_SHA"
MOG_ANCHOR_BEHIND=1 STUB_PR_FILES_JSON='[{"filename":"README.md"}]' \
    tp_run 0 "3895-f10: anchor behind origin, non-trust PR → merged (unchanged)"
rm -f "$TP_GO/77.$GO_SHA"

LK_REPO="$MOG_SUITE_TMP/lk-repo"; git init -q "$LK_REPO"
LK_FILE="$LK_REPO/.git/merge-on-green.owner-repo.77.lock"
ST_CP="$HOME/.himmel/state/cp"; mkdir -p "$ST_CP"
lk_run() { MOG_CWD="$LK_REPO" run_mog "$@"; }
lk_free() { ( . "$SCRIPT_DIR/../lib/flock.sh"; exec 9>>"$1"; himmel_flock -n 9 ); }
lk_merges() { if [ "$(grep -c '^pr merge ' "$LAST_GH_LOG")" -eq "$1" ]; then pass; else fail "$2"; fi; }

# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/flock.sh"
exec 6>>"$LK_FILE"; himmel_flock -n 6 || fail "lk1: setup: cannot take the lock"
lk_run 28 "lk1: another process holds the PR's lock → exit 28"
no_merge_call "lk1: no merge call"
assert_audit_has "lk1: audited" "SKIPPED reason=press-held"
lk_run 0 "lk5: a dry run while the lock is held runs its gates and exits as before" -- --dry-run
assert_audit_has "lk5: DRYRUN recorded" "DRYRUN would-merge"
exec 6>&-

lk2_hook="$MOG_SUITE_TMP/lk2-second.sh"
cat > "$lk2_hook" <<'EOF'
#!/usr/bin/env bash
bash "$1/scripts/handover/merge-on-green.sh" >"$1/second.out" 2>&1
echo $? >"$1/second.rc"
EOF
lk2_station="$MOG_SUITE_TMP/lk2-station.sh"
printf '#!/usr/bin/env bash\necho $$ >"%s"\nexec sleep 20\n' "$MOG_SUITE_TMP/lk2-station.pid" > "$lk2_station"; chmod +x "$lk2_station"
lk2_setup() { printf '#!/usr/bin/env bash\nexit 1\n' > "$1/bin/systemd-run" && chmod +x "$1/bin/systemd-run"; }
MOG_STATION="$lk2_station" MOG_ANCHOR_SETUP=lk2_setup STUB_NWO=yotamleo-org/Himmel STUB_MERGE_HOOK="$lk2_hook" \
    lk_run 0 "lk2: two real presses of one PR: the first merges"
if [ "$(cat "$LAST_TMP/second.rc" 2>/dev/null)" = 28 ]; then pass; else fail "lk2: the second press did not exit 28 ($(cat "$LAST_TMP/second.rc" 2>/dev/null): $(cat "$LAST_TMP/second.out" 2>/dev/null))"; fi
lk_merges 1 "lk2: one merge call"
if [ "$(grep -c 'MERGED repo=' "$LAST_AUDIT")" -eq 1 ]; then pass; else fail "lk2: the post-merge steps did not run exactly once ($(cat "$LAST_AUDIT"))"; fi # read-sink-ok: the audit log this suite set up
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$MOG_SUITE_TMP/lk2-station.pid" ] && break; sleep 0.2; done
lk2_pid=$(cat "$MOG_SUITE_TMP/lk2-station.pid" 2>/dev/null)
if [ -n "$lk2_pid" ] && kill -0 "$lk2_pid" 2>/dev/null; then pass; else fail "lk2: the background station stub is not running, so the lock check proves nothing"; fi
if lk_free "$LK_REPO/.git/merge-on-green.yotamleo-org-Himmel.77.lock"; then pass; else fail "lk2: the lock is still held after the first press exited"; fi
[ -z "$lk2_pid" ] || kill "$lk2_pid" 2>/dev/null

STUB_STATE_SECOND=MERGED lk_run 0 "lk3: the PR is MERGED by the time the lock is taken → already merged" -- --go "$LK_REPO/77.abc123def456"
assert_audit_has "lk3: the not-open exit" "NOOP reason=pr-not-open state=MERGED"
assert_err_has "lk3: says already merged" "already merged"
no_merge_call "lk3: no merge call"
assert_clear_not_invoked "lk3: no post-merge step"

STUB_AUTOMERGE_JSON='{"enabledAt":"2026-12-22T00:00:00Z"}' lk_run 28 "lk4: GitHub auto-merge is armed → exit 28"
no_merge_call "lk4: no merge call"
assert_audit_has "lk4: audited" "SKIPPED reason=auto-merge-armed"
STUB_AUTOMERGE_FAIL=1 lk_run 28 "st4: the auto-merge state cannot be read → exit 28"
no_merge_call "st4: no merge call"
st5_gate="$MOG_SUITE_TMP/go-gate-nostop.sh"
sed 's/^go_stop_file() {$/go_stop_file_gone() {/' "$SCRIPT_DIR/../lib/go-gate.sh" > "$st5_gate"
GO_GATE_SRC="$st5_gate" lk_run 28 "st5: go_stop_file is not loaded → exit 28"
no_merge_call "st5: no merge call"

: > "$ST_CP/off.merge"
lk_run 28 "st1: off.merge → exit 28"
no_merge_call "st1: no merge call"
assert_err_has "st1: names the file" "$ST_CP/off.merge"
assert_audit_has "st1: audited by the file's name" "SKIPPED reason=off.merge"
lk_run 0 "st1: a dry run with off.merge exits as before" -- --dry-run
assert_audit_has "st1: the dry run still answers" "DRYRUN would-merge"
assert_err_has "st1: the dry run names the file" "$ST_CP/off.merge"
rm -f "$ST_CP/off.merge"
st_late="$MOG_SUITE_TMP/st-late"; mkdir -p "$st_late"; : > "$st_late/off.merge"
STUB_LAND_FROM="$st_late" STUB_LAND_TO="$ST_CP" lk_run 28 "st1: off.merge appearing before the merge call → exit 28"
no_merge_call "st1: late: no merge call"
rm -f "$ST_CP/off.merge"

: > "$ST_CP/off.pr-77"
lk_run 28 "st2: a hand press on a PR with off.pr-77 → exit 28"
no_merge_call "st2: no merge call"
assert_err_has "st2: names the file" "$ST_CP/off.pr-77"
rm -f "$ST_CP/off.pr-77"; : > "$ST_CP/off.pr-78"
lk_run 0 "st2: another PR's stop file does not stop it"
rm -f "$ST_CP/off.pr-78"
lk_run 0 "st2: with the file gone → merged"

for st_name in merge pr-77; do
    st_late="$MOG_SUITE_TMP/st3-$st_name"; mkdir -p "$st_late"; : > "$st_late/off.$st_name"
    STUB_PR_TITLE='fix(x): [ACME-1] restart' STUB_LAND_FROM="$st_late" STUB_LAND_TO="$ST_CP" STUB_LAND_ON_CHECKS=1 \
        STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 \
        lk_run 28 "st3: off.$st_name appearing during the wait for a restarted check → exit 28"
    lk_merges 1 "st3 ($st_name): only the refused merge call"
    assert_audit_has "st3 ($st_name): the wait ran" "RESTART-PROBE result=restart"
    assert_status_row "st3 ($st_name): the restart row records the stop" '.event == "merge-restart" and .result == "stop-refused"'
    rm -f "$ST_CP/off.$st_name"
done

tp_mint --trust-reviewed judge-N9 77 "$GO_SHA"
MOG_ANCHOR_BEHIND=1 STUB_LOCK_PROBE=1 tp_run 0 "lk6: after the anchor fast-forward restart the lock is taken again"
assert_audit_has "lk6: the restart happened" "ANCHOR fast-forwarded"
if [ "$(cat "$LAST_GH_LOG.lock" 2>/dev/null)" = held ]; then pass; else fail "lk6: the lock was not held at the merge call ($(cat "$LAST_GH_LOG.lock" 2>/dev/null))"; fi
rm -f "$TP_GO/77.$GO_SHA"

MERGE_STATIC_RECHECK=1 STUB_NWO=other/repo STUB_TRUST_LIST_404=1 \
    tp_run 0 "3895-g: no trust list on a non-harness repo → merged"
assert_audit_has "3895-g: not-adopted is audited" "trust=not-adopted"
assert_audit_has "3895-g: the static re-check is skipped for another repo" "STATIC-RECHECK skipped reason=other-repo"
assert_gh_has "3895-g: the repo's settings are read" "api repos/other/repo/contents/.claude/settings.json?ref=main"
MOG_ANCHOR_URL=git@gh-alias:owner/repo.git STUB_NWO=other/repo STUB_TRUST_LIST_404=1 \
    tp_run 21 "3895-h: no trust list, anchor origin is an SSH alias → exit 21"
MOG_ANCHOR_URL=https://notgithub.com/owner/repo.git STUB_NWO=other/repo STUB_TRUST_LIST_404=1 \
    tp_run 21 "3895-h2: no trust list, anchor origin host only ends in github.com → exit 21"
MOG_ANCHOR_URL=https://evil.example/github.com/owner/repo.git STUB_NWO=other/repo STUB_TRUST_LIST_404=1 \
    tp_run 21 "3895-h3: no trust list, github.com only in the origin path → exit 21"
MOG_ANCHOR_URL=git@github.com:owner/repo.git STUB_NWO=other/repo STUB_TRUST_LIST_404=1 \
    tp_run 0 "3895-h4: no trust list, scp-form github.com origin names another repo → merged"
rm -rf "$TP_ROOT"

RC5_TRUNC_GOGATE=$(mktemp "${TMPDIR:-/tmp}/mog-3142-rc127-gogate.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
head -n 29 "$SCRIPT_DIR/../lib/go-gate.sh" > "$RC5_TRUNC_GOGATE"
if grep -q '^go_gate()' "$RC5_TRUNC_GOGATE"; then
    fail "RC-5 setup: go-gate.sh header grew past line 29 — the truncated copy still defines go_gate, so this control no longer exercises a missing-symbol source"
elif ! grep -q '^chief_worker()' "$RC5_TRUNC_GOGATE"; then
    fail "RC-5 setup: go-gate.sh's chief_worker() no longer fits in the first 29 lines — the truncated copy would fail the new chief_worker lib-missing check instead of exercising the go_gate missing-symbol source this control targets"
else
    RC5_PRE_SHA=6749462a6c22911d748b8a39254fbd86bdf14ece
    rc5_pre_mutant=$(mktemp "${TMPDIR:-/tmp}/mog-3142-rc127-pre.XXXXXX")
    cp "$SCRIPT_DIR/fixtures/red-control/merge-on-green.pre-rc127-fix.sh" "$rc5_pre_mutant" 2>/dev/null
    if [ ! -s "$rc5_pre_mutant" ]; then
        fail "RC-5 setup: could not extract the pre-round-3-fix merge-on-green.sh from head $RC5_PRE_SHA"
    else
        rc5_go_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc127-go.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
        rc5_go_root=$(cd "$rc5_go_root" && pwd)
        rc5_sha=0123456789abcdef0123456789abcdef01234567
        rc5_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc127-fixture.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
        rc5_gh="$rc5_tmp/gh.log"; : > "$rc5_gh"
        rc5_clear="$rc5_tmp/clear.log"; : > "$rc5_clear"
        rc5_audit="$rc5_tmp/audit.log"
        MOG_SRC="$rc5_pre_mutant" GO_GATE_SRC="$RC5_TRUNC_GOGATE" mog_build_fixture "$rc5_tmp" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
        red_control_run --cwd "$rc5_tmp" \
            --env GH_LOG="$rc5_gh" --env CLEAR_LOG="$rc5_clear" --env MERGE_ON_GREEN_LOG="$rc5_audit" \
            --env PATH="$rc5_tmp/bin:$PATH" --env MERGE_ON_GREEN_SLEEP_CMD=: \
            --env HIMMEL_CONSOLE_LEG=1 --env HANDOVER_DIR="$rc5_go_root" --env STUB_SHA="$rc5_sha" \
            -- bash "$rc5_tmp/scripts/handover/merge-on-green.sh"
        rc5_merged=no
        grep -Eq '^pr merge( |$)' "$rc5_gh" 2>/dev/null && rc5_merged=yes
        if red_control_assert --label "ACME-3142-RC127-MOG-RC" --expect-rc 0 \
            --observed     "rc=$RED_CONTROL_RC merged=$rc5_merged" \
            --expect-wrong "rc=0 merged=yes" \
            --correct      "rc=17 merged=no" \
            --note "pre-round-3-fix merge-on-green.sh (head $RC5_PRE_SHA) tested go_rc = \"2\" only; a truncated go-gate.sh sources cleanly but never defines go_gate, so the call fails with rc=127, the test is false, and the chief-GO gate never fires — same fixture as 2919-a (chief worker, no GO file), which the shipped script refuses"
        then
            pass
        else
            fail "RC-5 mutant: RED control did not hold (see the RED-control diagnostic above)"
        fi
        rm -rf "$rc5_tmp" "$rc5_go_root"

        rc5_post_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc127-post.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
        rc5_post_gh="$rc5_post_tmp/gh.log"; : > "$rc5_post_gh"
        rc5_post_clear="$rc5_post_tmp/clear.log"; : > "$rc5_post_clear"
        rc5_post_audit="$rc5_post_tmp/audit.log"
        rc5_post_go_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc127-post-go.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
        rc5_post_go_root=$(cd "$rc5_post_go_root" && pwd)
        GO_GATE_SRC="$RC5_TRUNC_GOGATE" mog_build_fixture "$rc5_post_tmp" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
        rc5_post_err="$rc5_post_tmp/stderr.log"
        (
            cd "$rc5_post_tmp" && \
            GH_LOG="$rc5_post_gh" CLEAR_LOG="$rc5_post_clear" MERGE_ON_GREEN_LOG="$rc5_post_audit" \
            PATH="$rc5_post_tmp/bin:$PATH" MERGE_ON_GREEN_SLEEP_CMD=: \
            HIMMEL_REPO="$rc5_post_tmp" \
            HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$rc5_post_go_root" STUB_SHA="$rc5_sha" \
            bash "$rc5_post_tmp/scripts/handover/merge-on-green.sh"
        ) >/dev/null 2>"$rc5_post_err"
        rc5_post_rc=$?
        if [ "$rc5_post_rc" -eq 17 ] && grep -qi "not defined" "$rc5_post_err" \
            && grep -q "phase=chief-go-symbol-missing" "$rc5_post_audit" 2>/dev/null; then
            pass
        else
            fail "RC-5 post-fix: expected exit 17 naming 'not defined' + phase=chief-go-symbol-missing, got rc=$rc5_post_rc stderr=$(cat "$rc5_post_err" 2>/dev/null)"
        fi
        rm -rf "$rc5_post_tmp" "$rc5_post_go_root"
    fi
    rm -f "$rc5_pre_mutant"
fi
rm -f "$RC5_TRUNC_GOGATE"

RC67_TRUNC_GOGATE=$(mktemp "${TMPDIR:-/tmp}/mog-3142-rc67-gogate.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
head -n 29 "$SCRIPT_DIR/../lib/go-gate.sh" > "$RC67_TRUNC_GOGATE"
if grep -q '^go_gate()' "$RC67_TRUNC_GOGATE"; then
    fail "RC-6/RC-7 setup: go-gate.sh header grew past line 29 — the truncated copy still defines go_gate, so this control no longer exercises a missing-symbol source"
elif ! grep -q '^chief_worker()' "$RC67_TRUNC_GOGATE"; then
    fail "RC-6/RC-7 setup: go-gate.sh's chief_worker() no longer fits in the first 29 lines — the truncated copy would fail the new chief_worker lib-missing check instead of exercising the go_gate missing-symbol source this control targets"
else
    RC67_PRE_SHA=6fe4ad205612f59c71c8354ff9f5981c5d23bb5f
    rc67_pre_mutant=$(mktemp "${TMPDIR:-/tmp}/mog-3142-rc67-pre.XXXXXX")
    cp "$SCRIPT_DIR/fixtures/red-control/merge-on-green.pre-rc4-fix.sh" "$rc67_pre_mutant" 2>/dev/null
    if [ ! -s "$rc67_pre_mutant" ]; then
        fail "RC-6/RC-7 setup: could not extract the pre-round-4-fix merge-on-green.sh from head $RC67_PRE_SHA"
    else
        rc67_sha=0123456789abcdef0123456789abcdef01234567

        rc6_bin=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc6-bin.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
        cat > "$rc6_bin/go_gate" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
        chmod +x "$rc6_bin/go_gate"

        rc6_go_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc6-go.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
        rc6_go_root=$(cd "$rc6_go_root" && pwd)
        rc6_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc6-fixture.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
        rc6_gh="$rc6_tmp/gh.log"; : > "$rc6_gh"
        rc6_clear="$rc6_tmp/clear.log"; : > "$rc6_clear"
        rc6_audit="$rc6_tmp/audit.log"
        MOG_SRC="$rc67_pre_mutant" GO_GATE_SRC="$RC67_TRUNC_GOGATE" mog_build_fixture "$rc6_tmp" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
        red_control_run --cwd "$rc6_tmp" \
            --env GH_LOG="$rc6_gh" --env CLEAR_LOG="$rc6_clear" --env MERGE_ON_GREEN_LOG="$rc6_audit" \
            --env PATH="$rc6_bin:$rc6_tmp/bin:$PATH" --env MERGE_ON_GREEN_SLEEP_CMD=: \
            --env HIMMEL_CONSOLE_LEG=1 --env HANDOVER_DIR="$rc6_go_root" --env STUB_SHA="$rc67_sha" \
            -- bash "$rc6_tmp/scripts/handover/merge-on-green.sh"
        rc6_merged=no
        grep -Eq '^pr merge( |$)' "$rc6_gh" 2>/dev/null && rc6_merged=yes
        if red_control_assert --label "ACME-3142-RC6-RC" --expect-rc 0 \
            --observed     "rc=$RED_CONTROL_RC merged=$rc6_merged" \
            --expect-wrong "rc=0 merged=yes" \
            --correct      "rc=17 merged=no" \
            --note "round-3-shipped merge-on-green.sh (head $RC67_PRE_SHA) used \`command -v go_gate\`, which finds a PATH executable named go_gate exactly as readily as a sourced function; against a truncated go-gate.sh plus a PATH-executable go_gate that exits 0, the script calls that executable, treats go_rc=0 as a real GO, and merges with no go_gate function ever having run"
        then
            pass
        else
            fail "RC-6 mutant: RED control did not hold (see the RED-control diagnostic above)"
        fi
        rm -rf "$rc6_tmp" "$rc6_go_root"

        rc6_post_go_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc6-post-go.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
        rc6_post_go_root=$(cd "$rc6_post_go_root" && pwd)
        rc6_post_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc6-post.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
        rc6_post_gh="$rc6_post_tmp/gh.log"; : > "$rc6_post_gh"
        rc6_post_clear="$rc6_post_tmp/clear.log"; : > "$rc6_post_clear"
        rc6_post_audit="$rc6_post_tmp/audit.log"
        GO_GATE_SRC="$RC67_TRUNC_GOGATE" mog_build_fixture "$rc6_post_tmp" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
        rc6_post_err="$rc6_post_tmp/stderr.log"
        (
            cd "$rc6_post_tmp" && \
            GH_LOG="$rc6_post_gh" CLEAR_LOG="$rc6_post_clear" MERGE_ON_GREEN_LOG="$rc6_post_audit" \
            PATH="$rc6_bin:$rc6_post_tmp/bin:$PATH" MERGE_ON_GREEN_SLEEP_CMD=: \
            HIMMEL_REPO="$rc6_post_tmp" \
            HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$rc6_post_go_root" STUB_SHA="$rc67_sha" \
            bash "$rc6_post_tmp/scripts/handover/merge-on-green.sh"
        ) >/dev/null 2>"$rc6_post_err"
        rc6_post_rc=$?
        if [ "$rc6_post_rc" -eq 17 ] && grep -qi "not defined" "$rc6_post_err" \
            && grep -q "phase=chief-go-symbol-missing" "$rc6_post_audit" 2>/dev/null; then
            pass
        else
            fail "RC-6 post-fix: expected exit 17 naming 'not defined' + phase=chief-go-symbol-missing, got rc=$rc6_post_rc stderr=$(cat "$rc6_post_err" 2>/dev/null)"
        fi
        rm -rf "$rc6_post_tmp" "$rc6_post_go_root"
        rm -rf "$rc6_bin"

        # shellcheck disable=SC2329,SC2317  # invoked indirectly via export -f in a child bash process (rc7 fixture)
        go_gate() { exit 0; }
        export -f go_gate

        rc7_go_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc7-go.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
        rc7_go_root=$(cd "$rc7_go_root" && pwd)
        rc7_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc7-fixture.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
        rc7_gh="$rc7_tmp/gh.log"; : > "$rc7_gh"
        rc7_clear="$rc7_tmp/clear.log"; : > "$rc7_clear"
        rc7_audit="$rc7_tmp/audit.log"
        MOG_SRC="$rc67_pre_mutant" GO_GATE_SRC="$RC67_TRUNC_GOGATE" mog_build_fixture "$rc7_tmp" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
        red_control_run --cwd "$rc7_tmp" \
            --env GH_LOG="$rc7_gh" --env CLEAR_LOG="$rc7_clear" --env MERGE_ON_GREEN_LOG="$rc7_audit" \
            --env PATH="$rc7_tmp/bin:$PATH" --env MERGE_ON_GREEN_SLEEP_CMD=: \
            --env HIMMEL_CONSOLE_LEG=1 --env HANDOVER_DIR="$rc7_go_root" --env STUB_SHA="$rc67_sha" \
            -- bash "$rc7_tmp/scripts/handover/merge-on-green.sh"
        rc7_merged=no
        grep -Eq '^pr merge( |$)' "$rc7_gh" 2>/dev/null && rc7_merged=yes
        if red_control_assert --label "ACME-3142-RC7-RC" --expect-rc 0 \
            --observed     "rc=$RED_CONTROL_RC merged=$rc7_merged" \
            --expect-wrong "rc=0 merged=yes" \
            --correct      "rc=17 merged=no" \
            --note "round-3-shipped merge-on-green.sh (head $RC67_PRE_SHA) used \`command -v go_gate\` with no unset -f before sourcing; an inherited export -f go_gate in the launching shell is a real bash function, so command -v finds it exactly like one the file just defined, and a truncated go-gate.sh never overrides it"
        then
            pass
        else
            fail "RC-7 mutant: RED control did not hold (see the RED-control diagnostic above)"
        fi
        rm -rf "$rc7_tmp" "$rc7_go_root"

        rc7_post_go_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc7-post-go.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
        rc7_post_go_root=$(cd "$rc7_post_go_root" && pwd)
        rc7_post_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc7-post.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
        rc7_post_gh="$rc7_post_tmp/gh.log"; : > "$rc7_post_gh"
        rc7_post_clear="$rc7_post_tmp/clear.log"; : > "$rc7_post_clear"
        rc7_post_audit="$rc7_post_tmp/audit.log"
        GO_GATE_SRC="$RC67_TRUNC_GOGATE" mog_build_fixture "$rc7_post_tmp" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
        rc7_post_err="$rc7_post_tmp/stderr.log"
        (
            cd "$rc7_post_tmp" && \
            GH_LOG="$rc7_post_gh" CLEAR_LOG="$rc7_post_clear" MERGE_ON_GREEN_LOG="$rc7_post_audit" \
            PATH="$rc7_post_tmp/bin:$PATH" MERGE_ON_GREEN_SLEEP_CMD=: \
            HIMMEL_REPO="$rc7_post_tmp" \
            HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$rc7_post_go_root" STUB_SHA="$rc67_sha" \
            bash "$rc7_post_tmp/scripts/handover/merge-on-green.sh"
        ) >/dev/null 2>"$rc7_post_err"
        rc7_post_rc=$?
        if [ "$rc7_post_rc" -eq 17 ] && grep -qi "not defined" "$rc7_post_err" \
            && grep -q "phase=chief-go-symbol-missing" "$rc7_post_audit" 2>/dev/null; then
            pass
        else
            fail "RC-7 post-fix: expected exit 17 naming 'not defined' + phase=chief-go-symbol-missing, got rc=$rc7_post_rc stderr=$(cat "$rc7_post_err" 2>/dev/null)"
        fi
        rm -rf "$rc7_post_tmp" "$rc7_post_go_root"
        unset -f go_gate
    fi
    rm -f "$rc67_pre_mutant"
fi
rm -f "$RC67_TRUNC_GOGATE"

ob_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-owe spool.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
ob_day() { python3 -I -c 'import datetime, sys; print(datetime.datetime.now(datetime.timezone.utc).date() + datetime.timedelta(days=int(sys.argv[1])))' "$1"; }
ob_d2=$(ob_day 2); ob_d3=$(ob_day 3)
ob_arrow=$'\xe2\x86\x92'
ob_proof="the live proof: owed $ob_arrow proof by $ob_d2"
ob_operator="rotate the key: owed -> operator by $ob_d3"
ob_body=$'## Ticket coverage\n- a: done\n- '"$ob_proof"$'\n- '"$ob_operator"$'\n'
ob_key=ACME-374
ob_id() { printf '%s\n' "$ob_key" 91 "$1" "$2" "$3" | sha256sum | cut -d' ' -f1; }
ob_spool() { printf '%s' "$ob_tmp/$1/ts/owe-spool.jsonl"; }
ob_merge() {
    local case="$1"; shift
    mkdir -p "$ob_tmp/$case/handover"
    [ -n "${OB_TS:-}" ] || mkdir -p "$ob_tmp/$case/ts"
    HIMMEL_CONSOLE_DOC='' HIMMEL_CONSOLE_NAME='' MOG_TS_DIR="${OB_TS:-$ob_tmp/$case/ts}" HANDOVER_DIR="$ob_tmp/$case/handover" USER_SLUG=zed \
        HANDOVER_REGISTRY="$ob_tmp/none.json" STUB_JIRA_BUILD=1 STUB_PR_TITLE="${STUB_PR_TITLE:-feat(jira): [ACME-374] reconciler}" STUB_NUM=91 \
        run_mog "$@"
}
ob_spooled() {
    if jq -e -s --arg k "$ob_key" --arg p "$ob_proof" --arg o "$ob_operator" --arg d2 "$ob_d2" --arg d3 "$ob_d3" \
        --arg ip "$(ob_id proof "$ob_d2" "$ob_proof")" --arg io "$(ob_id operator "$ob_d3" "$ob_operator")" '
        length == 2 and all(.kind == "owed" and .schema == 1 and .key == $k and .pr == 91 and .repo == "owner/repo"
            and .metadata.wake == "complete the accepted PR #91 remainder" and .metadata.action == "next-step")
        and (.[0] | .who == "proof" and .due == $d2 and .text == $p and .identity == $ip
            and .metadata.actor == "proof" and .metadata.capability == "read-only proof worker")
        and (.[1] | .who == "operator" and .due == $d3 and .text == $o and .identity == $io and .metadata.actor == "operator")' \
        "$(ob_spool "$1")" >/dev/null 2>&1; then pass
    else fail "$2 (spool: $(cat "$(ob_spool "$1")" 2>/dev/null))"; fi
}
ob_owe_miss() {
    if jq -e -s --arg k "$ob_key" 'map(select(.event == "owe-miss" and .key == $k and .pr == "91")) | length == 1' \
        "$ob_tmp/$1/ts/status-events.jsonl" >/dev/null 2>&1; then pass
    else fail "$2 (status rows: $(cat "$ob_tmp/$1/ts/status-events.jsonl" 2>/dev/null))"; fi
}

STUB_PR_BODY="$ob_body" ob_merge a 0 "10194b: an owed partial merge with no chief doc spools its two lines"
ob_spooled a "10194b: the spool holds both owed lines with key, PR, who, due, text, identity and metadata"
assert_audit_has "10194b: the MERGED line says the two lines were spooled" "owe=spooled:2"
if [ -z "$(find "$ob_tmp/a" "$LAST_TMP" -name owed.jsonl 2>/dev/null)" ]; then pass
else fail "10194b: the merge wrote an owed ledger: $(find "$ob_tmp/a" "$LAST_TMP" -name owed.jsonl)"; fi

STUB_PR_BODY=$'Remaining: slice 2\n## Ticket coverage\n- a: done\n- '"$ob_proof"$'\n- '"$ob_operator"$'\n' \
    ob_merge b 0 "10194b: a body with one Remaining: line and two owed lines merges"
ob_spooled b "10194b: a body with one Remaining: line and two owed lines spools both"
assert_audit_has "10194b: the mixed body's MERGED line says spooled:2" "owe=spooled:2"

mkdir -p "$(ob_spool c)"
STUB_PR_BODY="$ob_body" ob_merge c 26 "10194b: an unwritable spool: the merge refuses before it merges (exit 26)"
assert_audit_has "10194b: an unwritable spool is refused as unspoolable" "REFUSED reason=partial-owed-unspoolable"
assert_gh_lacks "10194b: an unwritable spool never reaches pr merge" "pr merge"
assert_err_has "10194b: an unwritable spool's refusal names the spool" "owe-spool.jsonl"
if [ ! -s "$ob_tmp/c/ts/status-events.jsonl" ] || jq -e -s 'map(select(.event == "owe-miss")) | length == 0' "$ob_tmp/c/ts/status-events.jsonl" >/dev/null; then pass
else fail "10194b: a refusal before the merge writes no owe-miss row"; fi

mkdir -p "$ob_tmp/d/ts"
printf '{"kind":"claim","schema":1}\n' > "$(ob_spool d)"
ob_sum=$(cksum < "$(ob_spool d)")
python3 -I -c 'import fcntl, os, sys, time
held = open(sys.argv[1], "a")
fcntl.flock(held, fcntl.LOCK_EX)
open(sys.argv[2], "w").close()
end = time.time() + 120
while not os.path.exists(sys.argv[3]) and time.time() < end:
    time.sleep(0.05)' "$(ob_spool d)" "$ob_tmp/d/held" "$ob_tmp/d/release" &
ob_holder=$!
ob_wait=0
while [ ! -e "$ob_tmp/d/held" ] && [ "$ob_wait" -lt 200 ]; do sleep 0.05; ob_wait=$((ob_wait + 1)); done
if [ -e "$ob_tmp/d/held" ]; then
    OWE_SPOOL_LOCK_WAIT=1 STUB_PR_BODY="$ob_body" ob_merge d 26 "10194b: a spool lock held past OWE_SPOOL_LOCK_WAIT=1: the merge refuses before it merges (exit 26)"
    assert_gh_lacks "10194b: a held lock never reaches pr merge" "pr merge"
    if [ "$(cksum < "$(ob_spool d)")" = "$ob_sum" ]; then pass; else fail "10194b: a held lock changed the spool: $(cat "$(ob_spool d)")"; fi
else
    fail "10194b setup: the lock holder never took the spool lock"
fi
: > "$ob_tmp/d/release"
wait "$ob_holder" 2>/dev/null

STUB_MERGE_FAIL=1 STUB_PR_BODY="$ob_body" ob_merge e 0 "10194b: a merge gh reported as failed but found MERGED"
if grepq "$(grep -F 'MERGED ' "$LAST_AUDIT" 2>/dev/null | grep -F 'gh-exit=')" -F 'owe=spooled:2'; then pass
else fail "10194b: the confirmed merge with a non-zero gh exit carries owe= on its MERGED line"; fi
ob_spooled e "10194b: the non-zero gh exit merge still spools both lines"

STUB_PR_BODY=$'## Ticket coverage\n- a: done\n- '"$ob_proof"$'\n' ob_merge f 0 "10194b control: a contract-yes merge" -- --jira-transition
assert_audit_has "10194b control: a contract-yes merge is owe=none" "owe=none"
if [ -e "$(ob_spool f)" ]; then fail "10194b control: a contract-yes merge wrote the spool ($(cat "$(ob_spool f)"))"; else pass; fi
STUB_PR_BODY=$'Remaining: slice 2\n' ob_merge g 0 "10194b control: a partial merge with only a Remaining: line"
assert_audit_has "10194b control: a Remaining:-only merge is owe=none" "owe=none"
if [ -e "$(ob_spool g)" ]; then fail "10194b control: a Remaining:-only merge wrote the spool ($(cat "$(ob_spool g)"))"; else pass; fi

ob_sep=$'\037'
ob_spool_empty() { if [ -s "$(ob_spool "$1")" ]; then fail "$2 (spool: $(cat "$(ob_spool "$1")"))"; else pass; fi; }
ob_premerge() {
    mkdir -p "$ob_tmp/$1/ts"
    jq -nc --arg c "$2" --arg n "${3:-}" '{ts:"t",event:"merge",key:"ACME-374",pr:"91",head:"abc123def456",repo:"owner/repo",contract:$c,result:"pending",stage:"pre-merge"} + (if $n == "" then {} else {owed_n:$n} end)' \
        >> "$ob_tmp/$1/ts/status-events.jsonl"
}
ob_lib() {
    cp "$SCRIPT_DIR/../lib/ticket-status.sh" "$ob_tmp/lib-$1.sh"
    printf '\n%s\n' "$2" >> "$ob_tmp/lib-$1.sh"
    printf '%s' "$ob_tmp/lib-$1.sh"
}
ob_wrap_tool() {
    cat > "$1/scripts/handover/chief-kit/owed-events.py" <<EOF
import os, sys
if {"--probe", "--identities", "--missing"} & set(sys.argv):
    os.execv(sys.executable, [sys.executable, "-I", "$SCRIPT_DIR/chief-kit/owed-events.py"] + sys.argv[1:])
sys.exit(4)
EOF
}
ob_fail_call() {
    cat > "$1/scripts/handover/chief-kit/owed-events.py" <<EOF
import os, sys
if "$ob_fail_flag" in sys.argv:
    sys.exit($ob_fail_rc)
os.execv(sys.executable, [sys.executable, "-I", "$SCRIPT_DIR/chief-kit/owed-events.py"] + sys.argv[1:])
EOF
}
ob_noisy_tool() {
    cat > "$1/scripts/handover/chief-kit/owed-events.py" <<EOF
import os, sys
sys.stderr.write("owed-events: a line on stderr\n")
sys.stderr.flush()
os.execv(sys.executable, [sys.executable, "-I", "$SCRIPT_DIR/chief-kit/owed-events.py"] + sys.argv[1:])
EOF
}
ob_last_err() { printf '%s\n' "$LAST_ERR" | tail -n 1; }

ob_u1=$'## Ticket coverage\n- a: done\n- run the '"$ob_sep"' probe: owed '"$ob_arrow"' proof by '"$ob_d2"$'\n'
STUB_PR_BODY="$ob_u1" ob_merge u1 26 "10361 U1: an owed line holding a unit separator is refused before the merge"
assert_audit_has "10361 U1: the refusal says the line is unrecordable" "REFUSED reason=partial-owed-unrecordable"
assert_err_has "10361 U1: the ask is named on stderr" "run the "
assert_gh_lacks "10361 U1: no pr merge call" "pr merge"
ob_spool_empty u1 "10361 U1: nothing was spooled"

ob_u2_bad=0
mkdir -p "$ob_tmp/u2bucket"
for ob_n in $(seq 1 31) 127; do
    printf -v ob_c '%b' "\\0$(printf '%o' "$ob_n")"
    ob_t="ACME-374 PR #91: the line ${ob_c} here"
    if ( . "$SCRIPT_DIR/../lib/ticket-status.sh" && ts_owed_text_ok "$ob_t" ); then ob_mine=ok; else ob_mine=refused; fi
    if bash "$SCRIPT_DIR/chief-kit/owe.sh" add --bucket "$ob_tmp/u2bucket" --chief c --kind step --key ACME-374 --text "$ob_t" >/dev/null 2>&1; then ob_theirs=ok; else ob_theirs=refused; fi
    [ "$ob_mine" = "$ob_theirs" ] || { ob_u2_bad=1; fail "10361 U2: character $ob_n (NUL is not tested: it cannot reach the shell): ts_owed_text_ok says $ob_mine, owe.sh add --text says $ob_theirs"; }
done
[ "$ob_u2_bad" -ne 0 ] || pass
if ( . "$SCRIPT_DIR/../lib/ticket-status.sh" && ts_owed_text_ok "x" "2026-12-01" && ! ts_owed_text_ok "x" "２０２６-12-01" && ! ts_owed_text_ok "x" "2026-12-01x" ); then pass
else fail "10361 U2: a due date that is not ASCII YYYY-MM-DD is refused"; fi
ob_t="ACME-374 PR #91: a plain owed line"
for ob_case in "$ob_d2=ok" "2026-12-1=refused"; do
    ob_due=${ob_case%=*}; ob_want=${ob_case#*=}
    ob_meta=""
    if printf 'proof\t%s\tthe ask\t%s\n' "$ob_due" "$ob_t" | python3 -I "$SCRIPT_DIR/chief-kit/owed-events.py" spool --spool "$ob_tmp/u2due-$ob_want.jsonl" --key ACME-374 --pr 91 --repo owner/repo >/dev/null 2>&1; then
        ob_meta=$(jq -c .metadata "$ob_tmp/u2due-$ob_want.jsonl")
    fi
    if ( . "$SCRIPT_DIR/../lib/ticket-status.sh" && ts_owed_text_ok "$ob_t" "$ob_due" ); then ob_mine=ok; else ob_mine=refused; fi
    if printf '%s' "$ob_meta" | bash "$SCRIPT_DIR/chief-kit/owe.sh" add --bucket "$ob_tmp/u2bucket" --chief c --kind step --key ACME-374 --text "$ob_t" --metadata-stdin >/dev/null 2>&1; then ob_theirs=ok; else ob_theirs=refused; fi
    if [ -n "$ob_meta" ] && [ "$ob_mine $ob_theirs" = "$ob_want $ob_want" ]; then pass
    else fail "10361 U2: due $ob_due with the spool row's metadata: ts_owed_text_ok says $ob_mine, owe.sh add says $ob_theirs, both should say $ob_want (metadata: ${ob_meta:-<none>})"; fi
done

ob_lib_nostate=$(ob_lib nostate 'unset -f ts_state_dir status_event')
TS_LIB_SRC="$ob_lib_nostate" STUB_PR_BODY="$ob_body" ob_merge p3 26 "10361 P3: an anchor without ts_state_dir refuses an owed partial merge"
assert_gh_lacks "10361 P3: no pr merge call" "pr merge"

mkdir -p "$ob_tmp/p6/ts/status-events.jsonl"
STUB_PR_BODY="$ob_body" ob_merge p6 26 "10361 P6: a status log that is a directory refuses an owed partial merge"
assert_err_has "10361 P6: the refusal names the status log" "status log"
assert_gh_lacks "10361 P6: no pr merge call" "pr merge"

ob_lib_silent=$(ob_lib silent 'status_event() { return 0; }')
TS_LIB_SRC="$ob_lib_silent" STUB_PR_BODY="$ob_body" ob_merge p7 26 "10361 P7: a pre-merge row that did not land refuses an owed partial merge"
assert_audit_has "10361 P7: the refusal is unspoolable" "REFUSED reason=partial-owed-unspoolable"
assert_gh_lacks "10361 P7: no pr merge call" "pr merge"

ob_lib_nostatus=$(ob_lib nostatus 'unset -f status_event')
TS_LIB_SRC="$ob_lib_nostatus" STUB_PR_BODY="$ob_body" ob_merge p10 26 "10361 P10: an anchor with ts_state_dir but no status_event refuses an owed partial merge"
assert_gh_lacks "10361 P10: no pr merge call" "pr merge"

ob_premerge p11 no 2
TS_LIB_SRC="$ob_lib_silent" STUB_PR_BODY="$ob_body" ob_merge p11 26 "10361 P11: an earlier pre-merge row of the same merge does not satisfy the row-landed check"
assert_gh_lacks "10361 P11: no pr merge call" "pr merge"

mkdir -p "$ob_tmp/p8/ts/owe-spool.jsonl"
STUB_PR_BODY="$ob_body" ob_merge p8 26 "10361 P8: --dry-run of an owed partial merge with a directory spool refuses" -- --dry-run
if [ "$(find "$ob_tmp/p8/ts" -mindepth 1 | wc -l)" -eq 1 ]; then pass; else fail "10361 P8: --dry-run created a file under the state dir: $(find "$ob_tmp/p8/ts")"; fi
STUB_PR_BODY="$ob_body" ob_merge p9 0 "10361 P9 control: --dry-run of an owed partial merge with a writable spool exits 0" -- --dry-run
if [ -z "$(find "$ob_tmp/p9/ts" -mindepth 1)" ]; then pass; else fail "10361 P9: --dry-run created a file under the state dir: $(find "$ob_tmp/p9/ts")"; fi

ob_lib_nosteps=$(ob_lib nosteps 'unset -f ts_owed_chief_steps')
TS_LIB_SRC="$ob_lib_nosteps" STUB_PR_BODY="$ob_body" ob_merge c1 26 "10361 C1: an anchor without ts_owed_chief_steps refuses a partial merge"
assert_err_has "10361 C1: the refusal names ts_owed_chief_steps" "ts_owed_chief_steps"
assert_gh_lacks "10361 C1: no pr merge call" "pr merge"
ob_lib_norefused=$(ob_lib norefused 'unset -f ts_owed_refused')
TS_LIB_SRC="$ob_lib_norefused" STUB_PR_BODY="$ob_body" ob_merge c2 26 "10361 C2: an anchor without ts_owed_refused refuses an owed partial merge"
assert_err_has "10361 C2: the refusal names ts_owed_refused" "ts_owed_refused"

MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge w1 29 "10361 W1: the probe passes and the spool write fails after the merge: exit 29"
assert_audit_has "10361 W1: the MERGED line says the write failed" "owe=miss:2:write"
ob_owe_miss w1 "10361 W1: the failed write leaves one owe-miss status row"
case "$(ob_last_err)" in
    *"owe-spool.jsonl"*"re-run this same command on this station"*"$ob_tmp/w1/ts"*) pass ;;
    *) fail "10361 W1: the last stderr line names the spool, the state dir and the re-run: $(ob_last_err)" ;;
esac
assert_gh_has "10361 W1: the PR did merge" "pr merge"

ob_premerge r1 no 2
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r1 0 "10361 R1: a re-run of the merged PR writes the owed lines"
ob_spooled r1 "10361 R1: the spool holds both owed rows"
assert_audit_has "10361 R1: the reconcile is audited" "OWE-RECONCILED"
assert_audit_has "10361 R1: the reconcile wrote two rows" "owe=spooled:2"
ob_premerge r1b no 2
mkdir -p "$ob_tmp/go"
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r1b 0 "10361 R1b: a re-run with the matching --go writes the owed lines" -- --go "$ob_tmp/go/91.abc123def456"
ob_spooled r1b "10361 R1b: the spool holds both owed rows"

ob_premerge r2 no 2
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r2 0 "10361 R2: the first re-run"
ob_sum=$(cksum < "$(ob_spool r2)")
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r2 0 "10361 R2: the second re-run finds the rows present"
assert_audit_has "10361 R2: the second re-run is owe=present" "owe=present"
if [ "$(cksum < "$(ob_spool r2)")" = "$ob_sum" ]; then pass; else fail "10361 R2: the second re-run changed the spool"; fi

ob_premerge r3 no 2
MOG_ANCHOR_SETUP=ob_wrap_tool STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r3 29 "10361 R3: a re-run whose spool write still fails exits 29"
ob_premerge r4 no 2
STUB_BODY_RC=1 STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r4 29 "10361 R4: a re-run that cannot read the body exits 29"
case "$(ob_last_err)" in
    "merge-on-green: cannot read PR #91's body to check its owed lines; re-run (exit 29).") pass ;;
    *) fail "10361 R4: the last stderr line is the exact body-read message: $(ob_last_err)" ;;
esac

ob_premerge r5 yes
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r5 0 "10361 R5 control: a re-run of a contract=yes merge writes nothing"
ob_spool_empty r5 "10361 R5 control: nothing was spooled"
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r6 0 "10361 R6 control: a re-run with no pre-merge row writes nothing"
ob_spool_empty r6 "10361 R6 control: nothing was spooled"

ob_premerge r7 no 2
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r7 0 "10361 R7: a re-run typed with --jira-transition still reconciles by the recorded contract" -- --jira-transition
ob_spooled r7 "10361 R7: the spool holds both owed rows"

ob_premerge r8 no 2
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r8 0 "10361 R8 control: --dry-run of a re-run writes nothing" -- --dry-run
ob_spool_empty r8 "10361 R8 control: nothing was spooled"
assert_audit_lacks "10361 R8 control: no reconcile audit line" "OWE-RECONCILED"

ob_premerge r9 no 2
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r9 27 "10361 R9 control: a --go for another head still exits 27" -- --go "$ob_tmp/go/91.deadbeef"
ob_spool_empty r9 "10361 R9 control: nothing was spooled"

ob_premerge r10 no 3
STUB_STATE=MERGED STUB_PR_BODY="$ob_body"$'- the '"$ob_sep"' second probe: owed '"$ob_arrow"' proof by '"$ob_d2"$'\n' ob_merge r10 29 "10361 R10: a re-run whose body now holds an unrecordable line spools the others and exits 29"
assert_err_has "10361 R10: the refused line is named" "second probe"
if [ "$(wc -l < "$(ob_spool r10)")" -eq 2 ] && ! grep -q "$ob_sep" "$(ob_spool r10)" && ! grep -q 'second' "$(ob_spool r10)"; then pass
else fail "10361 R10: the spool holds the two good rows and none with a unit separator (spool: $(cat "$(ob_spool r10)" 2>/dev/null))"; fi

ob_premerge r11 no 2
ob_served_title() { GH_LOG=/dev/null "$1/bin/gh" pr view 91 --repo owner/repo --json title -q .title > "$ob_tmp/served-title"; }
MOG_ANCHOR_SETUP=ob_served_title STUB_PR_TITLE="feat(jira): [OTHER-9] a retitled PR" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r11 0 "10361 R11: a re-run of a retitled PR spools under the recorded key"
if grep -q 'OTHER-9' "$ob_tmp/served-title"; then pass
else fail "10361 R11: the stub served the other key's title (served: $(cat "$ob_tmp/served-title"))"; fi
ob_spooled r11 "10361 R11: both rows carry the key of the pre-merge row"

mkdir -p "$ob_tmp/r12/ts/status-events.jsonl"
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r12 29 "10361 R12: a re-run whose status log cannot be read exits 29"
assert_err_has "10361 R12: the message says the status log cannot be read" "cannot read the status log"

ob_premerge r13 no 0
STUB_BODY_RC=1 STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r13 0 "10361 R13: a re-run of a merge that recorded owed_n=0 reads no body"
ob_spool_empty r13 "10361 R13: nothing was spooled"
ob_premerge r13b no 0
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r13b 0 "10361 R13: a re-run of a merge that recorded owed_n=0 exits 0 with a readable body too"
ob_spool_empty r13b "10361 R13: a readable body with owed lines spools nothing"

ob_premerge r14 no 2
MOG_ANCHOR_SETUP=ob_noisy_tool STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r14 0 "10361 R14: a spool tool that also writes to stderr leaves the reconcile count exact"
assert_audit_has "10361 R14: the count read only from stdout is exact" "owe=spooled:2"
ob_spooled r14 "10361 R14: both rows are in the spool"

ob_premerge r15 no 3
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r15 29 "10361 R15: a re-run whose body shows fewer owed lines than the merge counted writes the rest and exits 29"
assert_audit_has "10361 R15: the shortfall is audited" "OWE-RECONCILE-SHORT"
assert_err_has "10361 R15: the shortfall is named on stderr" "body now shows 2 owed line(s), but 3 were counted"
ob_spooled r15 "10361 R15: the lines still in the body are spooled"
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r15 29 "10361 R20: the same shortfall on a second re-run still exits 29, the rows being present does not close it"
assert_audit_has "10361 R20: the shortfall is still audited" "OWE-RECONCILE-SHORT"
assert_err_has "10361 R20: the message says the spool cannot be proven complete" "cannot prove every original line is in the spool"

ob_premerge r22 no 2
ob_edited="the live proof: owed $ob_arrow proof by $ob_d3"
STUB_STATE=MERGED STUB_PR_BODY=$'## Ticket coverage\n- a: done\n- '"$ob_proof"$'\n' ob_merge r22 29 "10361 R22: a re-run whose body lost one of two owed lines writes the other and exits 29"
STUB_STATE=MERGED STUB_PR_BODY=$'## Ticket coverage\n- a: done\n- '"$ob_edited"$'\n' ob_merge r22 29 "10361 R22: editing the remaining line's due date gives two spool rows and still exits 29, the removed line was never written"
assert_audit_has "10361 R22: the shortfall is still audited" "OWE-RECONCILE-SHORT"
if jq -e -s --arg a "$ob_proof" --arg b "$ob_edited" 'map(.text) == [$a, $b]' "$(ob_spool r22)" >/dev/null 2>&1; then pass
else fail "10361 R22: the spool holds the line and its edited copy, not the removed line (spool: $(cat "$(ob_spool r22)" 2>/dev/null))"; fi

ob_premerge r23 no 2
ob_lib_gone=$(ob_lib gone 'unset -f ts_state_dir')
TS_LIB_SRC="$ob_lib_gone" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r23 29 "10361 R23: a re-run on an anchor without ts_state_dir exits 29, not a silent success"
ob_premerge r24 no 2
TS_LIB_SRC="$ob_lib_norefused" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r24 29 "10361 R24: a re-run on an anchor without ts_owed_refused exits 29"
ob_spool_empty r24 "10361 R24: no unchecked line was spooled"

ob_lib_relstate=$(ob_lib relstate 'ts_state_dir() { printf "%s" no-such-relative-state-dir; }')
TS_LIB_SRC="$ob_lib_relstate" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r21 0 "10361 R21: a re-run whose state dir is a relative path that does not exist yet finds nothing to reconcile"

ob_lib_noparse=$(ob_lib noparse 'ts_owed_lines() { return 1; }')
ob_premerge r18 no 3
TS_LIB_SRC="$ob_lib_noparse" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r18 29 "10361 R18: a re-run whose owed-line parser fails after a counted merge writes an unread row and exits 29"
assert_audit_has "10361 R18: the unread row is written" "owe=unread"
assert_audit_lacks "10361 R18: no shortfall is audited" "OWE-RECONCILE-SHORT"

if [ "$(id -u)" -ne 0 ]; then
    ob_premerge r16 no 2
    chmod a-x "$ob_tmp/r16/ts"
    STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r16 29 "10361 R16: a re-run whose state dir cannot be searched exits 29, not a silent success"
    chmod u+x "$ob_tmp/r16/ts"
    assert_err_has "10361 R16: the message says the status log cannot be read" "cannot read the status log"
    ob_premerge r17 no 2
    chmod a-x "$ob_tmp/r17"
    STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r17 29 "10361 R17: a re-run whose state dir sits under an unsearchable directory exits 29"
    chmod u+x "$ob_tmp/r17"
else
    echo "  SKIP: running as root — directory permissions do not stop root, so R16 and R17 cannot be constructed"
fi

ob_row() {
    mkdir -p "$ob_tmp/$1/ts"
    jq -nc '{ts:"t",event:"merge",key:"ACME-374",pr:"91",head:"abc123def456",repo:"owner/repo",contract:"no",result:"pending",stage:"pre-merge"} + '"$2" \
        >> "$ob_tmp/$1/ts/status-events.jsonl"
}
ob_kinds() {
    local got
    got=$(jq -rs 'map(.kind) | join(",")' "$(ob_spool "$1")" 2>/dev/null)
    if [ "$got" = "$2" ]; then pass; else fail "$3 (want kinds '$2', got '$got')"; fi
}
ob_texts() {
    if jq -e -s --args 'map(.text) == $ARGS.positional' "${@:3}" < "$(ob_spool "$1")" >/dev/null 2>&1; then pass
    else fail "$2 (spool: $(cat "$(ob_spool "$1")" 2>/dev/null))"; fi
}
ob_recorded() {
    if jq -e -s --arg n "$2" --arg i "$3" 'map(select(.stage == "pre-merge")) | length == 1 and .[0].owed_n == $n and .[0].owed_ids == $i' \
        "$ob_tmp/$1/ts/status-events.jsonl" >/dev/null 2>&1; then pass
    else fail "$4 (status rows: $(cat "$ob_tmp/$1/ts/status-events.jsonl" 2>/dev/null))"; fi
}
ob_cov=$'## Ticket coverage\n- a: done\n'
ob_new="another proof: owed $ob_arrow proof by $ob_d2"
ob_swapped="$ob_cov- $ob_new"$'\n- '"$ob_operator"$'\n'
ob_edit_body="$ob_cov- $ob_edited"$'\n- '"$ob_operator"$'\n'
ob_ids="$(ob_id proof "$ob_d2" "$ob_proof"),$(ob_id operator "$ob_d3" "$ob_operator")"
ob_unread_id=$(printf 'unread\n%s\n91\n' "$ob_key" | sha256sum | cut -d' ' -f1)
ob_lib_noreader=$(ob_lib noreader 'unset -f ts_owed_lines')

MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge n1 29 "10361 N1: the spool write fails after the merge"
ob_recorded n1 2 "$ob_ids" "10361 N1: the pre-merge row holds the identity of each owed line in body order"
STUB_STATE=MERGED STUB_PR_BODY="$ob_swapped" ob_merge n1 29 "10361 N1: a re-run whose body swapped one owed line for another exits 29"
ob_texts n1 "10361 N1: the new line is in the spool" "$ob_new" "$ob_operator"
assert_err_has "10361 N1: the message names one missing line" "1 of the 2 owed line(s)"
assert_err_has "10361 N1: the message names the edit history" "edit history of the pull request's body"

for ob_case in noparse noreader; do
    ob_lib_v=$ob_lib_noparse
    [ "$ob_case" = noparse ] || ob_lib_v=$ob_lib_noreader
    MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge "n2-$ob_case" 29 "10361 N2: the spool write fails after the merge ($ob_case)"
    TS_LIB_SRC="$ob_lib_v" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge "n2-$ob_case" 29 "10361 N2: an empty spool and no owed-line answer after a counted merge exits 29 ($ob_case)"
    ob_kinds "n2-$ob_case" unread "10361 N2: one unread row is written ($ob_case)"
    TS_LIB_SRC="$ob_lib_v" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge "n2-$ob_case" 29 "10361 N2: the next re-run still exits 29 ($ob_case)"
    ob_kinds "n2-$ob_case" unread "10361 N2: there is still one unread row ($ob_case)"

    STUB_PR_BODY="$ob_body" ob_merge "n3-$ob_case" 0 "10361 N3: the merge spools its lines ($ob_case)"
    TS_LIB_SRC="$ob_lib_v" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge "n3-$ob_case" 0 "10361 N3: no owed-line answer while every recorded line is in the spool exits 0 ($ob_case)"
    ob_kinds "n3-$ob_case" owed,owed "10361 N3: no unread row is added ($ob_case)"
done

STUB_PR_BODY="$ob_body" ob_merge n4 0 "10361 N4: the merge spools its lines"
STUB_STATE=MERGED STUB_PR_BODY="$ob_cov- $ob_proof"$'\n' ob_merge n4 0 "10361 N4: a body with fewer lines exits 0 while every recorded line is in the spool"
STUB_STATE=MERGED STUB_PR_BODY="$ob_cov" ob_merge n4 0 "10361 N4: a body with no owed line exits 0 while every recorded line is in the spool"
ob_kinds n4 owed,owed "10361 N4: the spool is unchanged"

TS_LIB_SRC="$ob_lib_noparse" MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge n5 29 "10361 N5: the write of the unread row fails after the merge"
ob_recorded n5 unread "$ob_unread_id" "10361 N5: the pre-merge row holds the identity of the unread row"
MOG_ANCHOR_SETUP=ob_wrap_tool STUB_STATE=MERGED STUB_PR_BODY="$ob_cov" ob_merge n5 29 "10361 N5: a re-run that still cannot write the unread row exits 29"
STUB_STATE=MERGED STUB_PR_BODY="$ob_cov" ob_merge n5 0 "10361 N5: a re-run whose body shows no owed line writes the unread row and exits 0"
ob_kinds n5 unread "10361 N5: the unread row is in the spool"
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n5 0 "10361 N5: a later re-run that reads lines exits 0"
ob_kinds n5 unread,owed,owed "10361 N5: the lines it can read are written beside the unread row"

ob_fail_flag=--missing
for ob_fail_rc in 1 7; do
    STUB_PR_BODY="$ob_body" ob_merge "n6-$ob_fail_rc" 0 "10361 N6: the merge spools its lines"
    MOG_ANCHOR_SETUP=ob_fail_call STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge "n6-$ob_fail_rc" 29 "10361 N6: a look-up that ends with $ob_fail_rc and an empty answer exits 29"
    assert_err_has "10361 N6: the message says the look-up failed" "could not be looked up"
done
ob_n=0
for ob_case in "2=" "2=zz" "2=${ob_ids%%,*}" "2=$ob_ids," "2=$ob_ids,$ob_unread_id" "unread=" "=$ob_ids"; do
    ob_n=$((ob_n + 1))
    ob_row "n6b$ob_n" "{owed_n:\"${ob_case%%=*}\",owed_ids:\"${ob_case#*=}\"}"
    STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge "n6b$ob_n" 29 "10361 N6: owed_n and owed_ids that do not fit exit 29 ($ob_case)"
done

ob_fail_flag=--identities
for ob_fail_rc in 4 0; do
    for ob_case in "" --dry-run; do
        ob_n="n7-$ob_fail_rc$ob_case"
        MOG_ANCHOR_SETUP=ob_fail_call STUB_PR_BODY="$ob_body" ob_merge "$ob_n" 26 "10361 N7: identities that cannot be computed refuse the merge (tool exit $ob_fail_rc $ob_case)" -- ${ob_case:+"$ob_case"}
        assert_audit_has "10361 N7: the refusal has its own reason ($ob_n)" "REFUSED reason=partial-remainder-identities"
        assert_err_has "10361 N7: the refusal has its own message ($ob_n)" "the identities of the owed lines could not be computed"
        assert_err_lacks "10361 N7: the refusal blames no lock ($ob_n)" "held lock"
        assert_gh_lacks "10361 N7: no pr merge call ($ob_n)" "pr merge"
        if [ -z "$(find "$ob_tmp/$ob_n/ts" -mindepth 1)" ]; then pass; else fail "10361 N7: the refusal wrote under the state dir ($ob_n): $(find "$ob_tmp/$ob_n/ts")"; fi
    done
done

ob_row n8a '{owed_n:"2"}'
TS_LIB_SRC="$ob_lib_noparse" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n8a 29 "10361 N8: an older row with a count and unreadable lines exits 29"
ob_row n8b '{}'
TS_LIB_SRC="$ob_lib_noparse" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n8b 29 "10361 N8: an older row without a count and unreadable lines exits 29"
ob_row n8c '{remainder:"owed"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_cov" ob_merge n8c 29 "10361 N8: an older row that says owed and a body with no owed line exits 29"
ob_row n8d '{remainder:"owed"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n8d 0 "10361 N8 control: an older row that says owed and a body with its lines exits 0"
ob_spooled n8d "10361 N8 control: both rows are in the spool"
ob_row n8e '{remainder:"remaining"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_cov" ob_merge n8e 0 "10361 N8 control: an older row that says remaining and a body with no owed line exits 0"

ob_n=0
for ob_case in '{repo:"old-owner/old-name",owed_n:"2"}' '{repo:"old-owner/old-name"}'; do
    ob_n=$((ob_n + 1))
    ob_row "n9-$ob_n" "$ob_case"
    STUB_REPO_FULL=owner/repo STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge "n9-$ob_n" 29 "10361 N9: a row of the same number and head under another repository exits 29 ($ob_case)"
    assert_err_has "10361 N9: the message names the recorded repository" "old-owner/old-name"
    assert_err_has "10361 N9: the message names this repository" "owner/repo"
    ob_spool_empty "n9-$ob_n" "10361 N9: nothing was spooled"
done
ob_row n9c '{repo:"old-owner/old-name",owed_n:"0"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n9c 0 "10361 N9 control: a row of another repository that counted no owed line exits 0"
ob_row n9d '{owed_n:"2"}'
ob_row n9d '{repo:"old-owner/old-name",owed_n:"2"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n9d 0 "10361 N9 control: a row for this repository decides beside one of another"
ob_spooled n9d "10361 N9 control: both rows are in the spool"

mkdir -p "$ob_tmp/n11/deadlog"
: > "$ob_tmp/n11/file"
ln -s "$ob_tmp/n11/gone" "$ob_tmp/n11/dead"
ln -s "$ob_tmp/n11/gone" "$ob_tmp/n11/deadlog/status-events.jsonl"
for ob_case in file dead dead/ts deadlog; do
    OB_TS="$ob_tmp/n11/$ob_case" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n11 29 "10361 N11: a state folder that is no folder, or a log that leads nowhere, exits 29 ($ob_case)"
    assert_err_has "10361 N11: the message says the status log cannot be read ($ob_case)" "cannot read the status log"
done
OB_TS="$ob_tmp/n11/none/ts" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n11 0 "10361 N15 control: a state folder that does not exist yet exits 0"
if [ -e "$ob_tmp/n11/none" ]; then fail "10361 N15 control: the re-run created the state folder"; else pass; fi

MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge n12 29 "10361 N12: the spool write fails after the merge"
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n12 0 "10361 N12 control: a re-run of the unchanged body exits 0"
ob_spooled n12 "10361 N12 control: both rows are in the spool"

TS_LIB_SRC="$ob_lib_noparse" STUB_PR_BODY="$ob_body" ob_merge n13 0 "10361 N13: a merge that cannot read its lines writes the unread row"
TS_LIB_SRC="$ob_lib_noparse" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n13 0 "10361 N13 control: a re-run finds the unread row and exits 0"
STUB_STATE=MERGED STUB_PR_BODY="$ob_cov" ob_merge n13 0 "10361 N13 control: a re-run whose body shows no owed line exits 0"
ob_kinds n13 unread "10361 N13 control: there is one unread row"

ob_twice="$ob_cov- $ob_proof"$'\n- '"$ob_proof"$'\n'
STUB_PR_BODY="$ob_twice" ob_merge n16 0 "10361 N16: a merge with the same owed line twice"
head -n 1 "$(ob_spool n16)" > "$ob_tmp/n16/one"
cp "$ob_tmp/n16/one" "$(ob_spool n16)"
STUB_STATE=MERGED STUB_PR_BODY="$ob_twice" ob_merge n16 0 "10361 N16 control: one row is enough for two equal lines"
ob_kinds n16 owed "10361 N16 control: no second row is written"

for ob_case in n17a n17b; do
    ob_row "$ob_case" "{owed_n:\"1\",owed_ids:\"${ob_ids%%,*}\"}"
    printf 'proof\t%s\tthe live proof\t%s\n' "$ob_d2" "$ob_proof" \
        | python3 -I "$SCRIPT_DIR/chief-kit/owed-events.py" spool --spool "$(ob_spool "$ob_case")" --key ACME-374 --pr 91 --repo other/repo
done
STUB_STATE=MERGED STUB_PR_BODY="$ob_cov- $ob_proof"$'\n' ob_merge n17a 0 "10361 N17 control: a line held only for another repository is written for this one"
if jq -e -s 'map(.repo) == ["other/repo", "owner/repo"]' "$(ob_spool n17a)" >/dev/null 2>&1; then pass
else fail "10361 N17 control: the spool holds one row per repository (spool: $(cat "$(ob_spool n17a)"))"; fi
MOG_ANCHOR_SETUP=ob_wrap_tool STUB_STATE=MERGED STUB_PR_BODY="$ob_cov- $ob_proof"$'\n' ob_merge n17b 29 "10361 N17 control: when that write fails, the row of the other repository does not count"

STUB_PR_BODY="$ob_body" ob_merge n18 0 "10361 N18: the merge spools its lines"
MOG_ANCHOR_SETUP=ob_wrap_tool STUB_STATE=MERGED STUB_PR_BODY="$ob_edit_body" ob_merge n18 29 "10361 N20 control: an edited line whose write fails exits 29"
STUB_STATE=MERGED STUB_PR_BODY="$ob_edit_body" ob_merge n18 0 "10361 N18 control: an edited line is written as a new step and exits 0"
ob_texts n18 "10361 N18 control: the spool holds the original lines and the edited one" "$ob_proof" "$ob_operator" "$ob_edited"

TS_LIB_SRC="$ob_lib_noparse" MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge n19 29 "10361 N19: the write of the unread row fails after the merge"
TS_LIB_SRC="$ob_lib_noparse" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n19 0 "10361 N19 control: a re-run that still cannot read writes the unread row and exits 0"
ob_kinds n19 unread "10361 N19 control: there is one unread row"

ob_row n21 '{repo:"old-owner/old-name",contract:"yes"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n21 0 "10361 N21 control: a completing merge under another repository exits 0"

STUB_MERGE_FAIL=1 STUB_POST_STATE=CLOSED STUB_PR_BODY="$ob_body" ob_merge n22 15 "10361 N22: an attempt that did not merge"
if jq -e -s 'map(select(.event == "merge" and .result == "not-merged")) | length == 1' "$ob_tmp/n22/ts/status-events.jsonl" >/dev/null 2>&1; then pass
else fail "10361 N22: the attempt wrote its not-merged row (status rows: $(cat "$ob_tmp/n22/ts/status-events.jsonl" 2>/dev/null))"; fi
STUB_STATE=MERGED STUB_PR_BODY="$ob_swapped" ob_merge n22 0 "10361 N22: owed lines replaced after a failed attempt and merged by hand exit 0"
ob_spool_empty n22 "10361 N22: nothing was spooled"

STUB_MERGE_FAIL=1 STUB_POST_STATE=OPEN STUB_PR_BODY="$ob_body" ob_merge n23 15 "10361 N23: an attempt whose end is unknown"
STUB_STATE=MERGED STUB_PR_BODY="$ob_swapped" ob_merge n23 29 "10361 N23 control: an attempt without a not-merged row still counts"
assert_err_has "10361 N23 control: the message names one missing line" "1 of the 2 owed line(s)"

STUB_MERGE_FAIL=1 STUB_POST_STATE=CLOSED STUB_PR_BODY="$ob_body" ob_merge n24 15 "10361 N24: an attempt that did not merge"
MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge n24 29 "10361 N24: the next attempt merges and its spool write fails"
STUB_STATE=MERGED STUB_PR_BODY="$ob_swapped" ob_merge n24 29 "10361 N24 control: a row written after the not-merged row counts"
assert_err_has "10361 N24 control: the message names one missing line" "1 of the 2 owed line(s)"

ob_row n25 '{repo:"old-owner/old-name",owed_n:"2"}'
STUB_REPO_FULL=old-owner/old-name STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n25 0 "10361 N25: a recorded repository that keeps its own name is another repository"
assert_gh_has "10361 N25: GitHub is asked for the recorded name" "api repos/old-owner/old-name"
ob_spool_empty n25 "10361 N25: nothing was spooled"

ob_row n26 '{repo:"old-owner/old-name",owed_n:"2"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n26 29 "10361 N26: a recorded name GitHub does not answer for exits 29"
assert_err_has "10361 N26: the message says the name could not be checked" "could not be checked"
assert_err_has "10361 N26: the message names the recorded repository" "old-owner/old-name"
ob_spool_empty n26 "10361 N26: nothing was spooled"

ob_row n27 "{owed_n:\"0\",owed_ids:\"${ob_ids%%,*}\"}"
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n27 29 "10361 N27: a row that counted no owed line but holds identities exits 29"
assert_err_has "10361 N27: the message says the row holds identities" "counts no owed line but holds identities"

if jq -e -s 'map(select(.event == "merge" and .result == "not-merged")) | length == 1 and .[0].repo == "owner/repo"' "$ob_tmp/n22/ts/status-events.jsonl" >/dev/null 2>&1; then pass
else fail "10361 N28: a not-merged row names its repository (status rows: $(cat "$ob_tmp/n22/ts/status-events.jsonl" 2>/dev/null))"; fi
MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge n28 29 "10361 N28: the merge's spool write fails"
ob_row n28 '{repo:"old-owner/old-name",owed_n:"2"}'
ob_row n28 '{repo:"old-owner/old-name",result:"not-merged",stage:"merge-failed"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_swapped" ob_merge n28 29 "10361 N28: a failed attempt in another repository leaves this repository's row"
assert_err_has "10361 N28: the message names one missing line" "1 of the 2 owed line(s)"
STUB_PR_BODY="$ob_body" ob_merge n28a 0 "10361 N28: a merge that spools its lines"
ob_row n28a '{repo:"old-owner/old-name",owed_n:"2"}'
ob_row n28a '{repo:"old-owner/old-name",result:"not-merged",stage:"merge-failed"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n28a 0 "10361 N28 control: beside that attempt a re-run with nothing missing exits 0"
ob_spooled n28a "10361 N28 control: both rows are in the spool once"
ob_row n28b '{owed_n:"2"}'
ob_row n28b '{repo:"",result:"not-merged",stage:"merge-failed"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n28b 0 "10361 N28 control: a not-merged row without a repository still counts for all"
ob_spool_empty n28b "10361 N28 control: nothing was spooled"

ob_row n29 '{repo:"old-owner/old-name",owed_n:"2"}'
STUB_REPO_FULL=old-owner/old-name STUB_PR_HEAD=fed654cba321 STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n29 29 "10361 N29: a recorded name whose pull request has another head exits 29"
assert_gh_has "10361 N29: GitHub is asked for that pull request" "api repos/old-owner/old-name/pulls/91"
assert_err_has "10361 N29: the message says the name could not be checked" "could not be checked"
ob_spool_empty n29 "10361 N29: nothing was spooled"
ob_row n29a '{repo:"old-owner/old-name",owed_n:"2"}'
STUB_REPO_FULL=old-owner/old-name STUB_PR_HEAD_FAIL=1 STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n29a 29 "10361 N29: no answer about that pull request exits 29"
assert_err_has "10361 N29: the message says so without an answer too" "could not be checked"
rm -rf "$ob_tmp"

STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "S2: the merge stamp folds a Done ticket from v1.1.4" -- --jira-transition
assert_jira_log_has "S2: the stamp replaces the later version with the current one" "edit ACME-374 --fix-version v1.1.3"
assert_jira_log_has "S2: the stamp names merge-stamp" "edit-writer: merge-stamp"
assert_audit_has "S2: the fold is recorded" "fixversion=v1.1.3"

STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' STUB_JIRA_FIX_FAIL=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
STUB_JIRA_FOR_PROJECT='[{"release":"R9","current":"v1.1.3","versions":["v1.1.3","v1.1.4"]}]' \
    run_mog 0 "S2: a stamp the leave check refuses ends fixversion=failed and files the fold to the declared release" -- --jira-transition
assert_audit_has "S2: the refused stamp is failed and its fold request rides the audit line" "fixversion=failed fold-request=Q-v1.1.3-0099"
assert_jira_log_has "S2: the fold reads the declared release" "release for-project ACME --json"
assert_jira_log_has "S2: the INTAKE goes to the declared release, --to its declared current" "release request R9 --verb INTAKE --key ACME-374 --to v1.1.3"
assert_jira_log_has "S2: the PR is in the evidence" '--evidence {"pr":'

STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' STUB_JIRA_FIX_FAIL=1 STUB_JIRA_FOR_PROJECT='[]' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "S2: no declared release names the project: no fold request" -- --jira-transition
assert_audit_has "S2: no declaration reads fold-request=none" "fixversion=failed fold-request=none"
assert_jira_log_lacks "S2: no declaration files no request" "release request"

STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' STUB_JIRA_FIX_FAIL=1 STUB_JIRA_FOR_PROJECT_FAIL=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "S2: an unreadable declaration files no fold request and still merges" -- --jira-transition
assert_audit_has "S2: an unreadable declaration reads fold-request=failed" "fixversion=failed fold-request=failed"
assert_jira_log_lacks "S2: an unreadable declaration files no request" "release request"

vk_dir="$MOG_SUITE_TMP/vk"
mkdir -p "$vk_dir/bin"
cat >"$vk_dir/bin/ps" <<'EOF'
#!/usr/bin/env bash
case "$2" in
    args=) awk -v p="$4" '$1 == p { $1 = ""; $2 = ""; sub(/^ +/, ""); print }' "$VK_TABLE" ;;
    ppid=) awk -v p="$4" '$1 == p { print $2 }' "$VK_TABLE" ;;
esac
EOF
chmod +x "$vk_dir/bin/ps"
cat >"$vk_dir/table" <<'EOF'
600 1 claude --agent scripts/handover/merge-on-green.sh
650 600 bash
700 650 bash scripts/handover/test-merge-on-green.sh
710 700 bash /x/scripts/handover/merge-on-green.sh
720 710 bash /x/bin/gh pr merge
EOF
vk_bound=" && [ \"\$pid\" != \"\$MOG_SUITE_PID\" ]"
vk_src=$(<"$MOG_VICTIM_SH")
printf '%s\n' "${vk_src/"$vk_bound"/}" >"$vk_dir/unbounded.sh"
vk_cmp=$(diff "$MOG_VICTIM_SH" "$vk_dir/unbounded.sh" | grep -c '^[<>]')
[ "$vk_cmp" -gt 0 ] || fail "kill-stub bound: the unbounded mutant equals the real walk -- the mutation did not apply"
vk_good=$(PATH="$vk_dir/bin:$PATH" VK_TABLE="$vk_dir/table" MOG_SUITE_PID=700 MOG_VICTIM_START=720 bash "$MOG_VICTIM_SH"); vk_good_rc=$?
vk_bad=$(PATH="$vk_dir/bin:$PATH" VK_TABLE="$vk_dir/table" MOG_SUITE_PID=700 MOG_VICTIM_START=720 bash "$vk_dir/unbounded.sh"); vk_bad_rc=$?
if [ "$vk_good_rc" = 0 ] && [ "$vk_good" = 710 ]; then
    pass
else
    fail "kill-stub bound: the walk must pick the merge-on-green.sh below the suite (710), got rc=$vk_good_rc '$vk_good'"
fi
if [ "$vk_bad_rc" != 0 ] || [ -z "$vk_bad" ]; then
    fail "kill-stub bound: the unbounded mutant crashed or printed nothing (rc=$vk_bad_rc) -- proves nothing"
elif [ "$vk_bad" = 600 ]; then
    pass
else
    fail "kill-stub bound: the unbounded mutant picked '$vk_bad', not the agent (600) -- the seam row is not exercising the bound"
fi
vk_unset=$(PATH="$vk_dir/bin:$PATH" VK_TABLE="$vk_dir/table" MOG_SUITE_PID="" MOG_VICTIM_START=720 bash "$MOG_VICTIM_SH")
if [ -z "$vk_unset" ]; then pass; else fail "kill-stub bound: with no suite pid the walk must pick nothing, got '$vk_unset'"; fi

echo
echo "merge-on-green: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
