#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2034,SC2059,SC2153,SC2154,SC2329
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
set -uo pipefail
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

REVHEAD=cafebabecafebabecafebabecafebabecafebabe
SEED_BRANCH=feat/"$kp"-100-thing
DISP_HOME="$tmp/disp-home"; mkdir -p "$DISP_HOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$DISP_HOME/.config/himmel/go-hmac.key"
DISP_ATT=ci-green,no-data-loss,no-weakened-guard
RUN_HOME="$DISP_HOME"
seed_imp_deferral() {
    printf '{"kind":"finding","ts":"2026-01-01T00:00:01Z","branch":"%s","head":"%s","model":"codex","finding_id":"codex-imp","severity":"%s","verdict":"deferred","deferred_to":"%s","fu_class":"polish","reason":"out of scope","artifact":"diff","perspective":"off"}\n' "$SEED_BRANCH" "$2" "${3:-imp}" "$1" >> "$LEDGER"
}
seed_disp() {
    local d="$1" hd="${2:-$SHA}" br="${3:-$SEED_BRANCH}" fh="${4:-$REVHEAD}" pr="${5:-77}" sign="${6:-yes}" md="${7:-$1}" mac=m
    if [ "$sign" = yes ]; then
        mac=$(HOME="$DISP_HOME" bash -c '. "$1"; go_msg_mac himmel-disposition-v1 "$2"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" "$pr|$hd|$br|codex-imp|$fh|$md|judge:j1|$DISP_ATT") || mac=m
    fi
    printf '{"kind":"amend","ts":"2026-01-01T00:00:03Z","branch":"%s","head":"%s","finding_id":"codex-imp","artifact":"diff","perspective":"off","target_head":"%s","set":{"disposition":"%s"},"source":"judge:j1","attest":["ci-green","no-data-loss","no-weakened-guard"],"pr":%s,"mac":"%s"}\n' "$br" "$hd" "$fh" "$d" "$pr" "$mac" >> "$LEDGER"
}
seed_judge_go() {
    printf '{"kind":"judge-go","ts":"2026-01-01T00:00:02Z","branch":"%s","head":"%s","status":"ok","source":"judge:j1/delta-noop-%s"}\n' "$SEED_BRANCH" "$1" "$1" >> "$LEDGER"
}
BODY50='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
BODY201='## Ticket coverage\n- ask one: deferred -> '"$KP"'-201\n'
DEADHEAD=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_judge_go "$SHA"; seed_disp follow-up:$KP-50
rc=0; out="$(run)" || rc=$?
check "disposition: a signed follow-up row at the head carries the older deferral: exit 0" "$rc" "0"
contains "disposition: signed follow-up row: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_judge_go "$SHA"
rc=0; out="$(run)" || rc=$?
check "disposition: the judge-go row alone does not carry the deferral: exit 1" "$rc" "1"
contains "disposition: no follow-up row: names the key" "$out" "$KP-50 is deferred in the body but has no deferred_to row"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp follow-up:$KP-50 "$SHA" "$SEED_BRANCH" "$REVHEAD" 77 no
rc=0; out="$(run)" || rc=$?
check "disposition: a follow-up row with no valid mac does not count: exit 1" "$rc" "1"
contains "disposition: unsigned row: names the key" "$out" "$KP-50 is deferred in the body but has no deferred_to row"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp follow-up:$KP-50 "$SHA" "$SEED_BRANCH" "$REVHEAD" 77 yes follow-up:$KP-201
rc=0; out="$(run)" || rc=$?
check "disposition: a mac signed for another disposition does not count: exit 1" "$rc" "1"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp follow-up:$KP-50 "$SHA" "$SEED_BRANCH" "$REVHEAD" 78
rc=0; out="$(run)" || rc=$?
check "disposition: a signed row of another PR does not count: exit 1" "$rc" "1"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp follow-up:$KP-50 "$SHA"; seed_disp fix-here "$SHA" "$SEED_BRANCH" "$REVHEAD" 78
rc=0; out="$(run)" || rc=$?
check "disposition: a later signed row of another PR does not supersede this PR's row: exit 0" "$rc" "0"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp follow-up:$KP-50 "$SHA"; seed_disp fix-here "$DEADHEAD"
rc=0; out="$(run)" || rc=$?
check "disposition: a later signed row at another head does not supersede the row at the PR head: exit 0" "$rc" "0"

reset_stubs
STUB_BODY="$BODY201"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp follow-up:$KP-50 "$SHA"; seed_disp follow-up:$KP-201 "${SHA:0:12}" "$SEED_BRANCH" "$REVHEAD" 77 no
rc=0; out="$(run)" || rc=$?
check "disposition: a head-prefix row cannot shadow the signed row with another key: exit 1" "$rc" "1"
contains "disposition: prefix shadow: names the key" "$out" "$KP-201 is deferred in the body but has no deferred_to row"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp follow-up:$KP-50 "$SHA"; seed_disp follow-up:$KP-201 "${SHA:0:12}" "$SEED_BRANCH" "$REVHEAD" 77 no
rc=0; out="$(run)" || rc=$?
check "disposition: a head-prefix row is ignored and the signed exact row stands: exit 0" "$rc" "0"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp follow-up:$KP-50 "$SHA"; seed_disp follow-up:$KP-201 "$SHA" "$SEED_BRANCH" "$REVHEAD" 77 no
rc=0; out="$(run)" || rc=$?
check "disposition: a later unsigned row at the exact head replaces the signed one, as in cr-disposition: exit 1" "$rc" "1"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD" sug; seed_disp follow-up:$KP-50 "$SHA"
rc=0; out="$(run)" || rc=$?
check "disposition: a suggestion finding is no disposition subject: exit 1" "$rc" "1"
contains "disposition: suggestion: names the key" "$out" "$KP-50 is deferred in the body but has no deferred_to row"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp follow-up:$KP-50 "$DEADHEAD"
rc=0; out="$(run)" || rc=$?
check "disposition: a signed row at another head does not count: exit 1" "$rc" "1"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp follow-up:$KP-50 "$SHA" other
rc=0; out="$(run)" || rc=$?
check "disposition: a signed row of another branch does not count: exit 1" "$rc" "1"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp follow-up:$KP-50 "$SHA" "$SEED_BRANCH" "$DEADHEAD"
rc=0; out="$(run)" || rc=$?
check "disposition: a signed row naming no finding of the branch does not count: exit 1" "$rc" "1"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp fix-here "$SHA"
rc=0; out="$(run)" || rc=$?
check "disposition: a signed fix-here row is not a deferral: exit 1" "$rc" "1"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp follow-up:$KP-201 "$SHA"
rc=0; out="$(run)" || rc=$?
check "disposition: a signed follow-up to a key the body does not defer to: exit 1" "$rc" "1"
contains "disposition: other key: the ledger key has no coverage line" "$out" "$KP-201 is deferred in the CR ledger"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp fix-here "$SHA"; seed_disp follow-up:$KP-50 "$SHA"; seed_disp fix-here "$SHA"
rc=0; out="$(run)" || rc=$?
check "disposition: only the latest row at the head counts: exit 1" "$rc" "1"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp follow-up:$KP-50 "$SHA"
printf '{"kind":"finding","ts":"2026-01-01T00:00:04Z","branch":"%s","head":"%s","model":"codex","finding_id":"codex-imp","severity":"imp","verdict":"fixed","artifact":"diff","perspective":"off"}\n' "$SEED_BRANCH" "$REVHEAD" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "disposition: a finding recorded again as fixed is no deferral: exit 1" "$rc" "1"
contains "disposition: re-recorded fixed: names the key" "$out" "$KP-50 is deferred in the body but has no deferred_to row"

reset_stubs
STUB_BODY="$BODY50"
seed_imp_deferral $KP-50 "$REVHEAD"; seed_disp follow-up:$KP-50 "$SHA"
printf '{"kind":"amend","ts":"2026-01-01T00:00:04Z","finding_id":"codex-imp","artifact":"diff","perspective":"off","target_head":"%s","set":{"verdict":"fixed"}}\n' "$REVHEAD" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "disposition: a branchless amend that marks the finding fixed ends the deferral: exit 1" "$rc" "1"
RUN_HOME=

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
printf '{"kind":"finding","ts":"t","branch":"%s","head":"%s","model":"codex","finding_id":"codex-9","severity":"sug","verdict":"agreed","artifact":"diff","perspective":"off"}\n{"kind":"amend","ts":"t","branch":"other","target_head":"%s","finding_id":"codex-9","artifact":"diff","perspective":"off","set":{"verdict":"deferred","deferred_to":"'"$KP"'-50","fu_class":"polish"}}\n' "$SEED_BRANCH" "$REVHEAD" "$REVHEAD" >> "$LEDGER"
seed_descendant "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "descendant: an amend of another branch does not defer a finding at the reviewed head: exit 1" "$rc" "1"

seed_clean() {
    printf '{"kind":"avail","ts":"2026-01-01T00:00:03Z","branch":"%s","head":"%s","model":"%s","status":"%s","artifact":"diff","perspective":"off"}\n' "${1:-$SEED_BRANCH}" "$SHA" "${2-codex}" "${3:-ok}" >> "$LEDGER"
}

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_clean
rc=0; out="$(run)" || rc=$?
check "carry: a deferral at an earlier head counts after a clean round at the PR head: exit 0" "$rc" "0"
contains "carry: clean round: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n'
seed_deferral $KP-50 "$REVHEAD"; seed_clean
rc=0; out="$(run)" || rc=$?
check "carry: a carried deferral absent from the body: exit 1" "$rc" "1"
contains "carry: absent from body: names the key" "$out" "$KP-50 is deferred in the CR ledger"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "carry: no round at the PR head, the earlier deferral does not carry: exit 1" "$rc" "1"
contains "carry: no round: names the key" "$out" "$KP-50 is deferred in the body but has no deferred_to row"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_clean "" claude
rc=0; out="$(run)" || rc=$?
check "carry: a claude (non-critic) row is not a clean round: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_clean "" codex unavailable
rc=0; out="$(run)" || rc=$?
check "carry: an unavailable critic row is not a clean round: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_clean "" ""
rc=0; out="$(run)" || rc=$?
check "carry: an empty-model row is not a clean round: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_clean "" claude-floor
rc=0; out="$(run)" || rc=$?
check "carry: a claude-floor row is not a clean round: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_clean "" codex-adv
rc=0; out="$(run)" || rc=$?
check "carry: a codex-adv row is not a clean round: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_clean other
rc=0; out="$(run)" || rc=$?
check "carry: a clean round of another branch does not carry: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_clean; seed_deferral $KP-50 "$REVHEAD"
rc=0; out="$(run)" || rc=$?
check "carry: a round written before the deferral does not carry it: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
SEED_BRANCH=other seed_deferral $KP-50 "$REVHEAD"; seed_clean
rc=0; out="$(run)" || rc=$?
check "carry: a deferral of another branch does not carry: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"
printf '{"kind":"finding","ts":"2026-01-01T00:00:04Z","branch":"%s","head":"%s","model":"codex","finding_id":"codex-'"$KP"'-50","severity":"sug","verdict":"agreed","artifact":"diff","perspective":"off"}\n' "$SEED_BRANCH" "$SHA" >> "$LEDGER"
seed_clean
rc=0; out="$(run)" || rc=$?
check "carry: a finding re-raised at the PR head blocks the carry: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"
printf '{"kind":"finding","ts":"2026-01-01T00:00:04Z","branch":"%s","head":"%s","model":"codex","finding_id":"codex-other","severity":"sug","verdict":"fixed","artifact":"diff","perspective":"off"}\n' "$SEED_BRANCH" "$SHA" >> "$LEDGER"
seed_clean
rc=0; out="$(run)" || rc=$?
check "carry: any finding row at the PR head makes the round not clean: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"
printf '{"kind":"amend","ts":"2026-01-01T00:00:04Z","branch":"%s","target_head":"%s","finding_id":"codex-'"$KP"'-50","artifact":"diff","perspective":"off","set":{"verdict":"fixed"}}\n' "$SEED_BRANCH" "$REVHEAD" >> "$LEDGER"
seed_clean
rc=0; out="$(run)" || rc=$?
check "carry: a deferral later amended to fixed does not carry: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
MIDHEAD=1234567812345678123456781234567812345678
seed_deferral $KP-50 "$REVHEAD"
printf '{"kind":"finding","ts":"2026-01-01T00:00:04Z","branch":"%s","head":"%s","model":"codex","finding_id":"codex-'"$KP"'-50","severity":"sug","verdict":"agreed","artifact":"diff","perspective":"off"}\n' "$SEED_BRANCH" "$MIDHEAD" >> "$LEDGER"
seed_clean
rc=0; out="$(run)" || rc=$?
check "carry: a finding re-raised at an intermediate head blocks the earlier deferral: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_deferral $KP-50 "$MIDHEAD"; seed_clean
rc=0; out="$(run)" || rc=$?
check "carry: a deferral recorded again at a later head carries from that row: exit 0" "$rc" "0"
unset SEED_BRANCH

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n'
printf '{"kind":"finding","ts":"t","branch":"b","head":"%s","model":"codex","finding_id":"codex-9","severity":"sug","verdict":"agreed","artifact":"diff","perspective":"off"}\n{"kind":"amend","ts":"t","branch":"b","target_head":"%s","finding_id":"codex-9","artifact":"diff","perspective":"off","set":{"verdict":"deferred","deferred_to":"'"$KP"'-50","fu_class":"polish"}}\n' "$SHA" "$SHA" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "ledger: a deferral made by an amend row is read: exit 1 (absent from body)" "$rc" "1"
contains "ledger: amend deferral: names the key" "$out" "$KP-50 is deferred in the CR ledger"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n'
seed_deferral $KP-50
printf '{"kind":"amend","ts":"t","branch":"b","target_head":"%s","finding_id":"codex-'"$KP"'-50","artifact":"diff","perspective":"off","set":{"verdict":"fixed"}}\n' "$SHA" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "ledger: a deferral later amended to fixed is not a deferral: exit 0" "$rc" "0"

OLDHEAD=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
printf '{"kind":"finding","ts":"t","branch":"b","head":"%s","model":"codex","finding_id":"codex-9","severity":"sug","verdict":"agreed","artifact":"diff","perspective":"off"}\n{"kind":"amend","ts":"t","branch":"b","target_head":"%s","finding_id":"codex-9","artifact":"diff","perspective":"off","set":{"head":"%s"}}\n{"kind":"amend","ts":"t","branch":"b","target_head":"%s","finding_id":"codex-9","artifact":"diff","perspective":"off","set":{"verdict":"deferred","deferred_to":"'"$KP"'-50","fu_class":"polish"}}\n' "$OLDHEAD" "$OLDHEAD" "$SHA" "$OLDHEAD" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "ledger: a deferral on a finding an amend moved to the PR head counts: exit 0" "$rc" "0"
contains "ledger: moved deferral: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n'
printf '{"kind":"finding","ts":"t","branch":"b","head":"%s","model":"codex","finding_id":"codex-9","severity":"sug","verdict":"agreed","artifact":"diff","perspective":"off"}\n{"kind":"amend","ts":"t","branch":"b","target_head":"%s","finding_id":"codex-9","artifact":"diff","perspective":"off","set":{"head":"%s"}}\n{"kind":"amend","ts":"t","branch":"b","target_head":"%s","finding_id":"codex-9","artifact":"diff","perspective":"off","set":{"verdict":"deferred","deferred_to":"'"$KP"'-50","fu_class":"polish"}}\n' "$OLDHEAD" "$OLDHEAD" "$SHA" "$OLDHEAD" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "ledger: a moved deferral absent from the body: exit 1" "$rc" "1"
contains "ledger: moved deferral absent from body: names the key" "$out" "$KP-50 is deferred in the CR ledger"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50
printf '{"kind":"amend","ts":"t","branch":"b","target_head":"%s","finding_id":"codex-'"$KP"'-50","artifact":"diff","perspective":"off","set":{"verdict":"fixed"}}\n' "$SHA" >> "$LEDGER"
seed_deferral $KP-50
rc=0; out="$(run)" || rc=$?
check "ledger: an amend does not reach a finding row written after it: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n'
seed_deferral $KP-50 "$OLDHEAD"
printf '{"kind":"amend","ts":"t","branch":"b","target_head":"%s","finding_id":"codex-'"$KP"'-50","artifact":"diff","perspective":"off","set":{"head":"%s"}}\n' "$OLDHEAD" "$SHA" >> "$LEDGER"
printf '{"kind":"finding","ts":"t","branch":"b","head":"%s","model":"codex","finding_id":"codex-'"$KP"'-50","severity":"sug","verdict":"fixed","artifact":"diff","perspective":"off"}\n' "$OLDHEAD" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "ledger: a replacement row at the original head supersedes the moved finding: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n'
seed_deferral $KP-50
printf '{"kind":"amend","ts":"t","branch":"b","target_head":"%s","finding_id":"codex-'"$KP"'-50","artifact":"diff","perspective":"off","set":{"head":"%s"}}\n' "$SHA" "$OLDHEAD" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "ledger: a deferral an amend moved off the PR head is not a deferral there: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n'
printf 'not json\n' >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "ledger: a malformed ledger line is skipped by item 4 but fails item 18 as the merge does: exit 1" "$rc" "1"
contains "ledger: a malformed ledger line: item 4 still passes" "$out" "[PASS] 4."
contains "ledger: a malformed ledger line: item 18 fails" "$out" "[FAIL] 18."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n'
seed_deferral $KP-50
rc=0; out="$(run7)" || rc=$?
check "only 7: a ledger deferral absent from the body fails: exit 1" "$rc" "1"
contains "only 7: ledger deferral: names the key" "$out" "$KP-50 is deferred in the CR ledger"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50
rc=0; out="$(run7)" || rc=$?
check "only 7: matching sets pass: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-100\n'
seed_deferral $KP-100
printf ''"$KP"'-100\t'"$KP"'-1\n' > "$tmp/links.db"; STUB_LINKS_DB="$tmp/links.db"
rc=0; out="$(run)" || rc=$?
check "self: a deferral to the PR's own ticket is refused though its links name it: exit 1" "$rc" "1"
contains "self: names the own ticket" "$out" "$KP-100 is the PR's own ticket"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-0100\n'
seed_deferral $KP-0100
rc=0; out="$(run)" || rc=$?
check "self: a zero-padded spelling of the own ticket is refused though it carries the residual label: exit 1" "$rc" "1"
contains "self: padded spelling is read as Jira's canonical key" "$out" "$KP-100 is the PR's own ticket"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-050\n'
seed_deferral $KP-50
rc=0; out="$(run)" || rc=$?
check "canonical key: a zero-padded spelling of a good target matches its ledger row: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-201\n'
seed_deferral $KP-201
STUB_PR_BRANCH='feat/'"$kp"'-201-thing'
rc=0; out="$(run)" || rc=$?
check "self: a residual-labelled own ticket is no deferral target either: exit 1" "$rc" "1"
contains "self: residual-labelled own ticket: names it" "$out" "$KP-201 is the PR's own ticket"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n- ask two: deferred -> '"$KP"'-200\n'
seed_deferral $KP-200
STUB_LINKS_FAIL=1
rc=0; out="$(run)" || rc=$?
check "links: a failed links lookup fails: exit 1" "$rc" "1"
contains "links: failed lookup: reads UNKNOWN" "$out" "$KP-200 UNKNOWN (jira links failed for $KP-100)"
notcontains "links: failed lookup: is not blamed on a raw create" "$out" "raw jira create"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: done\n'
chmod 000 "$LEDGER"
if [ -r "$LEDGER" ]; then
    echo "SKIP ledger: an unreadable ledger fails (still readable here, e.g. root)"
else
    rc=0; out="$(run)" || rc=$?
    check "ledger: an unreadable ledger fails check 7: exit 1" "$rc" "1"
    contains "ledger: unreadable: names the cause" "$out" "the CR ledger could not be read"
fi
chmod 600 "$LEDGER"

chain_head() { printf '%040x' "$1"; }
seed_hop() {
    printf '{"kind":"avail","ts":"2026-01-01T00:00:02Z","branch":"%s","head":"%s","model":"claude","status":"ok","detail":"trivial-descendant of reviewed head %s (carried by clear-cr-marker)"}\n' "$SEED_BRANCH" "$1" "$2" >> "$LEDGER"
}
seed_clean_at() {
    printf '{"kind":"avail","ts":"2026-01-01T00:00:03Z","branch":"%s","head":"%s","model":"codex","status":"ok","artifact":"diff","perspective":"off"}\n' "$SEED_BRANCH" "$1" >> "$LEDGER"
}
CH_B=$(chain_head 11); CH_C=$(chain_head 12)
SEED_BRANCH=feat/"$kp"-100-thing

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_clean_at "$CH_B"; seed_hop "$CH_C" "$CH_B"; seed_hop "$SHA" "$CH_C"
rc=0; out="$(run)" || rc=$?
check "chain: a deferral carries through two trivial descendants of a cleanly reviewed head: exit 0" "$rc" "0"
contains "chain: two hops: check 7 passes" "$out" "[PASS] 7."

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_clean_at "$CH_B"; seed_hop "$CH_C" "$CH_B"; seed_hop "$SHA" "$CH_C"
printf '{"kind":"finding","ts":"2026-01-01T00:00:04Z","branch":"%s","head":"%s","model":"codex","finding_id":"codex-'"$KP"'-50","severity":"sug","verdict":"agreed","artifact":"diff","perspective":"off"}\n' "$SEED_BRANCH" "$CH_C" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "chain: a finding re-raised at a middle head of the chain stops the carry: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_hop "$CH_B" "$REVHEAD"; seed_hop "$CH_C" "$CH_B"; seed_hop "$SHA" "$CH_C"
printf '{"kind":"finding","ts":"2026-01-01T00:00:04Z","branch":"%s","head":"%s","model":"codex","finding_id":"codex-'"$KP"'-50","severity":"sug","verdict":"agreed","artifact":"diff","perspective":"off"}\n' "$SEED_BRANCH" "$CH_B" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "chain: a deferral inside the chain that a later head re-raised does not count: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_hop "$CH_B" "$REVHEAD"; seed_hop "$CH_C" "$CH_B"; seed_hop "$SHA" "$CH_C"
rc=0; out="$(run)" || rc=$?
check "chain: a deferral at the far end of the chain counts: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_hop "$CH_B" "$REVHEAD"; seed_hop "$CH_C" "$CH_B"; seed_hop "$SHA" "$CH_C"
seed_deferral $KP-50 "$(chain_head 77)"
rc=0; out="$(run)" || rc=$?
check "chain: the same finding recorded again at a head outside the chain does not cancel the chain's deferral: exit 0" "$rc" "0"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_hop "$CH_C" "$CH_B"; seed_hop "$SHA" "$CH_C"
rc=0; out="$(run)" || rc=$?
check "chain: no clean round at any head of the chain, the deferral does not carry: exit 1" "$rc" "1"

reset_stubs
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
seed_deferral $KP-50 "$REVHEAD"; seed_clean_at "$CH_B"; seed_hop "$CH_C" "$CH_B"; seed_hop "$CH_B" "$SHA"; seed_hop "$SHA" "$CH_C"
rc=0; out="$(run)" || rc=$?
check "chain: a cycle among the descendant rows ends and the carry still holds: exit 0" "$rc" "0"

seed_judge() {
    printf '{"kind":"finding","ts":"2026-01-01T00:00:01Z","branch":"%s","head":"%s","model":"judge","finding_id":"IF-j4130-2-G1","severity":"imp","verdict":"%s","deferred_to":"%s","fu_class":"polish","reason":"judged","artifact":"diff","perspective":"off"}\n' "$SEED_BRANCH" "$CH_B" "$1" "${2:-}" >> "$LEDGER"
}
seed_judge_amend() {
    printf '{"kind":"amend","ts":"2026-01-01T00:00:02Z","branch":"%s","target_head":"%s","finding_id":"IF-j4130-2-G1","artifact":"diff","perspective":"off","set":{"verdict":"%s","deferred_to":"%s"}}\n' "$SEED_BRANCH" "$CH_B" "$1" "${2:-}" >> "$LEDGER"
}
pr4130_shape() {
    reset_stubs
    STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
    seed_deferral $KP-50 "$REVHEAD"
}

pr4130_shape
seed_judge deferred $KP-201; seed_hop "$SHA" "$CH_B"; seed_clean_at "$SHA"
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n- ask two: deferred -> '"$KP"'-201\n'
rc=0; out="$(run)" || rc=$?
check "terminal: a deferred judge finding at the reviewed head does not block the earlier deferral's carry: exit 0" "$rc" "0"
contains "terminal: deferred judge finding: check 7 passes" "$out" "[PASS] 7."

pr4130_shape
seed_judge disproved; seed_hop "$SHA" "$CH_B"; seed_clean_at "$SHA"
rc=0; out="$(run)" || rc=$?
check "terminal: a disproved judge finding at the reviewed head does not block the carry: exit 0" "$rc" "0"

pr4130_shape
seed_judge agreed; seed_judge_amend deferred $KP-201; seed_hop "$SHA" "$CH_B"; seed_clean_at "$SHA"
STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n- ask two: deferred -> '"$KP"'-201\n'
rc=0; out="$(run)" || rc=$?
check "terminal: a judge finding deferred by a later amend does not block the carry: exit 0" "$rc" "0"

pr4130_shape
seed_judge agreed; seed_hop "$SHA" "$CH_B"; seed_clean_at "$SHA"
rc=0; out="$(run)" || rc=$?
check "terminal: an open judge finding at the reviewed head still blocks the carry: exit 1" "$rc" "1"
contains "terminal: open judge finding: names the key" "$out" "$KP-50 is deferred in the body but has no deferred_to row"

pr4130_shape
seed_judge agreed; seed_judge_amend agreed; seed_hop "$SHA" "$CH_B"; seed_clean_at "$SHA"
rc=0; out="$(run)" || rc=$?
check "terminal: an amend that leaves the judge finding open still blocks the carry: exit 1" "$rc" "1"

pr4130_shape
seed_judge deferred $KP-201; seed_judge_amend agreed; seed_hop "$SHA" "$CH_B"; seed_clean_at "$SHA"
rc=0; out="$(run)" || rc=$?
check "terminal: a deferred judge finding later amended back to open blocks the carry: exit 1" "$rc" "1"

pr4130_shape
seed_judge deferred $KP-201; seed_hop "$SHA" "$CH_B"; seed_clean_at "$SHA"
printf '{"kind":"finding","ts":"2026-01-01T00:00:04Z","branch":"%s","head":"%s","model":"codex","finding_id":"codex-open","severity":"sug","verdict":"agreed","artifact":"diff","perspective":"off"}\n' "$SEED_BRANCH" "$CH_B" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "terminal: a terminal judge finding beside an open one at the chain still blocks the carry: exit 1" "$rc" "1"

pr4130_shape
seed_judge agreed; seed_judge_amend fixed; seed_hop "$SHA" "$CH_B"; seed_clean_at "$SHA"
rc=0; out="$(run)" || rc=$?
check "terminal: a judge finding fixed by an amend, then a clean round at the PR head, carries: exit 0" "$rc" "0"
contains "terminal: fixed then clean: check 7 passes" "$out" "[PASS] 7."

pr4130_shape
seed_judge agreed; seed_clean_at "$SHA"; seed_judge_amend fixed; seed_hop "$SHA" "$CH_B"
rc=0; out="$(run)" || rc=$?
check "terminal: a clean round written before the fixing amend does not carry: exit 1" "$rc" "1"

pr4130_shape
seed_clean_at "$SHA"; seed_judge fixed; seed_hop "$SHA" "$CH_B"
rc=0; out="$(run)" || rc=$?
check "terminal: a clean round written before the fixed finding row does not carry: exit 1" "$rc" "1"

pr4130_shape
seed_judge fixed; seed_hop "$SHA" "$CH_B"
rc=0; out="$(run)" || rc=$?
check "terminal: a fixed judge finding with no clean round after it does not carry: exit 1" "$rc" "1"

pr4130_shape
printf '{"kind":"finding","ts":"2026-01-01T00:00:01Z","branch":"%s","head":"%s","model":"judge","finding_id":"IF-j4130-2-G1","severity":"imp","verdict":"deferred","deferred_to":"'"$KP"'-201","fu_class":"polish","reason":"judged","artifact":"diff","perspective":"off"}\n' "$SEED_BRANCH" "$SHA" >> "$LEDGER"
seed_hop "$SHA" "$CH_B"; seed_clean_at "$SHA"
rc=0; out="$(run)" || rc=$?
check "terminal: a handled finding AT the PR head still blocks the carry: exit 1" "$rc" "1"

pr4130_shape
seed_judge agreed; seed_judge fixed; seed_hop "$SHA" "$CH_B"; seed_clean_at "$SHA"
rc=0; out="$(run)" || rc=$?
contains "terminal: an open finding row replaced by a later fixed row of the same identity carries: check 7 passes" "$out" "[PASS] 7. ticket coverage"

pr4130_shape
seed_judge fixed; seed_judge agreed; seed_hop "$SHA" "$CH_B"; seed_clean_at "$SHA"
rc=0; out="$(run)" || rc=$?
check "terminal: a fixed finding row replaced by a later open row of the same identity blocks: exit 1" "$rc" "1"

seed_judge_at() {
    printf '{"kind":"finding","ts":"2026-01-01T00:00:01Z","branch":"%s","head":"%s","model":"judge","finding_id":"IF-j4130-2-G1","severity":"imp","verdict":"%s","reason":"judged","artifact":"diff","perspective":"off"}\n' "$SEED_BRANCH" "$1" "$2" >> "$LEDGER"
}

pr4130_shape
seed_judge_at "$CH_C" fixed; seed_hop "$CH_C" "$CH_B"; seed_hop "$SHA" "$CH_C"; seed_clean_at "$CH_B"
rc=0; out="$(run)" || rc=$?
check "terminal: a clean round at an ANCESTOR of the fixed finding's head does not carry: exit 1" "$rc" "1"

pr4130_shape
seed_judge_at "$CH_C" fixed; seed_hop "$CH_C" "$CH_B"; seed_hop "$SHA" "$CH_C"; seed_clean_at "$CH_C"
rc=0; out="$(run)" || rc=$?
check "terminal: a clean round at the fixed finding's own head carries: exit 0" "$rc" "0"

pr4130_shape
seed_judge_at "$CH_C" fixed; seed_hop "$CH_C" "$CH_B"; seed_hop "$SHA" "$CH_C"; seed_clean_at "$SHA"
rc=0; out="$(run)" || rc=$?
check "terminal: a clean round at a descendant of the fixed finding's head carries: exit 0" "$rc" "0"

chain_of() {
    local n="$1" i prev
    reset_stubs
    STUB_BODY='## Ticket coverage\n- ask one: deferred -> '"$KP"'-50\n'
    seed_deferral $KP-50 "$REVHEAD"; seed_clean_at "$(chain_head 100)"
    prev=$(chain_head 100)
    for ((i = 1; i < n; i++)); do seed_hop "$(chain_head $((100 + i)))" "$prev"; prev=$(chain_head $((100 + i))); done
    seed_hop "$SHA" "$prev"
}
chain_of 10
rc=0; out="$(run)" || rc=$?
check "chain: ten hops from the PR head still carry: exit 0" "$rc" "0"
chain_of 11
rc=0; out="$(run)" || rc=$?
check "chain: eleven hops from the PR head are past the cap: exit 1" "$rc" "1"


L_CACHE="$tmp/l22-cache"; L_LOGS="$L_CACHE/launch-logs"
L_ROOT="$tmp/l22-root"; mkdir -p "$L_ROOT"
L_BR=feat/"$kp"-100-thing
L_SCOPE=tester/tp-anchor
L_DIR="$L_ROOT/lane/$L_SCOPE/verdicts/lane-pr$PR"
L_LOG=$KP-100-N7-thing.log
L_HDR=$'model: claude-opus-5-5\neffort: high\nlane-rubric: R1-R4'
L_CODEX="headed-arm-worker: profile=worker-impl lane=claudex model=gpt-6.1-sol role=worker session=$KP-100-N7-thing session_id=s1 branch=$L_BR repo=tp-anchor launched=2026-11-28T10:00:00Z"
l_reset() { chmod -R u+rwx "$L_CACHE" 2>/dev/null; rm -rf "$L_CACHE" "$L_ROOT/lane"; mkdir -p "$L_LOGS"; reset_stubs; }
l_line() { printf '%s\n' "$2" >> "$L_LOGS/$1"; }
l_run() {
    rc=0
    out="$(export HANDOVER_DIR="${L_HD:-$L_ROOT}" USER_SLUG="${L_SLUG:-tester}"; RUN_HOME="$DISP_HOME" RUN_LAUNCH_CACHE="$L_CACHE" run)" || rc=$?
}
l_verdict() {
    local f="$L_DIR/$1.md" mac
    mkdir -p "$L_DIR"
    {
        # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
        printf '# VERDICT lane-pr%s - %s\n\nwriter-session: s\nwritten-at: 2026-11-28T10:00:00Z\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %s\n' "$PR" "$1" "$2" "$3" "$PR"
        printf '%s\n\n' "$4"
        printf '%s\n' "${6:-R1-R4 read}"
    } > "$f"
    [ -z "${5:-}" ] || return 0
    mac=$(HOME="$DISP_HOME" bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" "$L_SCOPE" "lane-pr$PR" "$1" < "$f") || mac=x # read-sink-ok: $f is the fixture this function just wrote under the suite's temp dir
    printf 'mac: %s\n' "$mac" >> "$f"
}
L_FAIL="[FAIL] 22. lane gate: Codex-built (lane=claudex in $L_LOG)"

l_reset; l_line "$L_LOG" "$L_CODEX"
l_run
check "B-R1 a claudex launch line for the branch, no lane verdict: exit 1" "$rc" "1"
contains "B-R1 ...item 22 names the marker" "$out" "$L_FAIL"
contains "B-R1 ...and the hint names the writer's --lane shape" "$out" "write-verdict.sh lane-pr$PR GO|NO-GO $SHA --lane --pr $PR"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" "$L_HDR"
l_run
check "B-G1 the same with a signed lane GO for the head: exit 0" "$rc" "0"
contains "B-G1 ...item 22 passes and names the declared model" "$out" "[PASS] 22. lane gate: Codex-built (lane=claudex in $L_LOG); lane verdict GO for $SHA, model claude-opus-5-5 as declared by its writer"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" $'model: claude-opus-5-5\neffort: medium\nlane-rubric: R1-R4'
l_run
check "B-G3 a signed lane GO at medium effort: exit 1" "$rc" "1"
contains "B-G3 ...item 22 names the effort" "$out" "$L_FAIL and the lane verdict for $SHA needs effort high or xhigh"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" $'model: claude-opus-5-5\nlane-rubric: R1-R4'
l_run
check "B-G4 a signed lane GO with no effort line: exit 1" "$rc" "1"
contains "B-G4 ...item 22 names the effort" "$out" "$L_FAIL and the lane verdict for $SHA needs effort high or xhigh"

L_G5="$tmp/l22-g5/tp-anchor"
mkdir -p "$L_G5/scripts/handover/chief-kit" "$L_G5/scripts/cr" "$L_G5/scripts/ci"
git init -q "$L_G5"
cp -R "$REPO_ROOT/scripts/lib" "$L_G5/scripts/lib"
for d in . handover handover/chief-kit cr ci; do
    for e in "$REPO_ROOT/scripts/$d"/*; do
        [ -e "$L_G5/scripts/$d/${e##*/}" ] || ln -s "$e" "$L_G5/scripts/$d/${e##*/}"
    done
done
rm -f "$L_G5/scripts/cr/impacted-suites.sh" "$L_G5/scripts/ci/core-paths.txt" "$L_G5/scripts/ci/ci-trust-paths.txt"
cp "$TP_ANCHOR/scripts/cr/impacted-suites.sh" "$L_G5/scripts/cr/impacted-suites.sh"
printf '^core/\n' > "$L_G5/scripts/ci/core-paths.txt"
printf '^trusted/\n' > "$L_G5/scripts/ci/ci-trust-paths.txt"
git -C "$L_G5" remote add origin https://example.invalid/tester/tp-anchor.git
git -C "$L_G5" fetch -q "$REPO" "$SHA"
for f in core-paths.txt ci-trust-paths.txt; do
    blob=$(git -C "$L_G5" hash-object -w "$L_G5/scripts/ci/$f")
    GIT_INDEX_FILE="$tmp/l22-g5/index" git -C "$L_G5" update-index --add --cacheinfo "100644,$blob,scripts/ci/$f"
done
g5_tree=$(GIT_INDEX_FILE="$tmp/l22-g5/index" git -C "$L_G5" write-tree)
g5_main=$(git -C "$L_G5" -c user.name=t -c user.email=t@t commit-tree "$g5_tree" -p "$SHA^" -m main)
git -C "$L_G5" update-ref refs/remotes/origin/main "$g5_main"
l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" $'model: claude-opus-5-5\neffort: medium\nlane-rubric: R1-R4'
RUN_SCRIPT="$L_G5/scripts/handover/chief-kit/ready-check.sh" READY_CHECK_ANCHOR="$L_G5" l_run
contains "B-G5 a signed lane GO at medium for an ordinary change passes item 22" "$out" "[PASS] 22. lane gate: Codex-built (lane=claudex in $L_LOG); lane verdict GO for $SHA"

L_G2="$tmp/l22-g2/tp-anchor"
mkdir -p "$L_G2/scripts/handover/chief-kit"
git init -q "$L_G2"
for e in "$REPO_ROOT"/scripts/*; do b="${e##*/}"; [ "$b" = handover ] || ln -s "$e" "$L_G2/scripts/$b"; done
for e in "$REPO_ROOT"/scripts/handover/*; do b="${e##*/}"; [ "$b" = chief-kit ] || ln -s "$e" "$L_G2/scripts/handover/$b"; done
for e in "$REPO_ROOT"/scripts/handover/chief-kit/*; do b="${e##*/}"; [ "$b" = write-verdict.sh ] || ln -s "$e" "$L_G2/scripts/handover/chief-kit/$b"; done
cp "$REPO_ROOT/scripts/handover/chief-kit/write-verdict.sh" "$L_G2/scripts/handover/chief-kit/write-verdict.sh"
L_SCRATCH="/tmp/claude-$(id -u)"
[ -d "$L_SCRATCH" ] || mkdir -m 700 "$L_SCRATCH"
L_EVD="$(mktemp -d "$L_SCRATCH/ready-check-b22.XXXXXX")" || { echo "FAIL: mktemp -d in $L_SCRATCH failed"; exit 1; }
trap 'rm -rf "$tmp" "$L_EVD"' EXIT
printf 'R1-R4 read at the head\n' > "$L_EVD/evidence.md"
l_reset; l_line "$L_LOG" "$L_CODEX"
wrc=0
wout=$(cd "$tmp" && env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_RELAY -u HIMMEL_CONSOLE_JUDGE_NOVERDICT -u HIMMEL_CONSOLE_JUDGE_QID -u HIMMEL_REPO \
    HOME="$DISP_HOME" HANDOVER_DIR="$L_ROOT" USER_SLUG=tester HIMMEL_CEILINGS_LEDGER="$tmp/l22-ceilings.tsv" CLAUDE_CODE_SESSION_ID=sess-l22 \
    bash "$L_G2/scripts/handover/chief-kit/write-verdict.sh" "lane-pr$PR" GO "$SHA" --lane --pr "$PR" --evidence-file "$L_EVD/evidence.md" --model claude-opus-5-5 --effort high 2>&1) || wrc=$?
check "B-G2 the real write-verdict.sh --lane writes the lane GO: exit 0" "$wrc" "0"
check "B-G2 ...under the lane root item 22 reads" "${wout##*$'\n'}" "$L_DIR/lane.md"
l_run
check "B-G2 ...and ready-check passes on it: exit 0" "$rc" "0"
contains "B-G2 ...item 22 passes" "$out" "[PASS] 22. lane gate: Codex-built (lane=claudex in $L_LOG); lane verdict GO for $SHA"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$REVHEAD" "$L_HDR"
l_run
check "B-R2 a lane GO for another head only: exit 1" "$rc" "1"
contains "B-R2 ...item 22 fails" "$out" "$L_FAIL and no verdict under"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane NO-GO "$SHA" "$L_HDR"
l_run
check "B-R3 a lane NO-GO for the head: exit 1" "$rc" "1"
contains "B-R3 ...item 22 names the NO-GO" "$out" "is NO-GO for head $SHA"

l_reset; l_line "$L_LOG" "$L_CODEX"
l_verdict lane GO "$SHA" $'model: gpt-6.1-sol\neffort: high\nlane-rubric: R1-R4' "" $'model: claude-opus-5-5\nlane-rubric: R1-R4'
l_run
check "B-R4 a lane GO whose signed header declares a GPT model: exit 1" "$rc" "1"
contains "B-R4 ...read from the signed header, not the evidence body" "$out" "$L_FAIL and the lane verdict for $SHA declares model gpt-6.1-sol, not a Claude model"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" "$L_HDR" unsigned
l_run
check "B-R5 an unsigned lane GO: exit 1" "$rc" "1"
contains "B-R5 ...item 22 fails on the mac" "$out" "carries no valid mac"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" "$L_HDR"$'\ndelta: no-op'
l_run
check "B-R6 a delta: no-op lane record: exit 1" "$rc" "1"
contains "B-R6 ...a no-op carry is refused" "$out" "$L_FAIL and the record is a no-op carry"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" $'model: claude-opus-5-5\neffort: high'
l_run
check "B-R7 a signed GO with no lane-rubric line: exit 1" "$rc" "1"
contains "B-R7 ...item 22 names the missing line" "$out" "$L_FAIL and the record has no lane-rubric line"

l_reset
STUB_PR_BRANCH=codex/x l_run
check "B-R8 a codex/* head branch, no launch line, no verdict: exit 1" "$rc" "1"
contains "B-R8 ...item 22 names the branch marker" "$out" "[FAIL] 22. lane gate: Codex-built (branch codex/*)"

l_reset; l_line "$L_LOG" "$L_CODEX"
chmod 000 "$L_LOGS"
if [ "$(id -u)" = 0 ]; then
    echo "SKIP B-R9: an unreadable launch-logs dir (root reads it anyway)"
else
    STUB_PR_BRANCH=feat/x l_run
    check "B-R9 an unreadable launch-logs dir on an ordinary branch: exit 1" "$rc" "1"
    contains "B-R9 ...never read as no lines" "$out" "[FAIL] 22. lane gate: cannot read the launch records under $L_LOGS"
fi
chmod 755 "$L_LOGS"
l_reset; l_line "$L_LOG" "$L_CODEX"
chmod 000 "$L_CACHE"
if [ "$(id -u)" = 0 ]; then
    echo "SKIP B-R9b: an untraversable cache dir (root reads it anyway)"
else
    STUB_PR_BRANCH=feat/x l_run
    check "B-R9b a cache dir above launch-logs that cannot be searched: exit 1" "$rc" "1"
    contains "B-R9b ...never read as no launch-logs dir" "$out" "[FAIL] 22. lane gate: cannot read the launch records under $L_LOGS ($L_CACHE cannot be searched)"
fi
chmod 755 "$L_CACHE"
l_reset; rm -rf "$L_LOGS"; chmod 311 "$L_CACHE"
if [ "$(id -u)" = 0 ] || [ -r "$L_CACHE" ]; then
    echo "SKIP B-C5: a search-only cache dir is still readable here (e.g. root)"
else
    STUB_PR_BRANCH=feat/x l_run
    contains "B-C5 a search-only cache dir with no launch-logs dir: not owed" "$out" "[PASS] 22. lane gate: not owed — no worker launch record names branch feat/x"
fi
chmod 755 "$L_CACHE"
l_reset; rm -rf "$L_CACHE"; : > "$L_CACHE"
STUB_PR_BRANCH=feat/x l_run
check "B-R9c a cache path that is a regular file: exit 1" "$rc" "1"
contains "B-R9c ...never read as no launch-logs dir" "$out" "[FAIL] 22. lane gate: cannot read the launch records under $L_LOGS ($L_CACHE cannot be searched)"
rm -f "$L_CACHE"

L_T="$tmp/l22-tree"
mkdir -p "$L_T/scripts/handover/chief-kit" "$L_T/scripts/cr"
for e in "$REPO_ROOT"/scripts/*; do b="${e##*/}"; case "$b" in handover|cr) ;; *) ln -s "$e" "$L_T/scripts/$b" ;; esac; done
for e in "$REPO_ROOT"/scripts/handover/*; do b="${e##*/}"; [ "$b" = chief-kit ] || ln -s "$e" "$L_T/scripts/handover/$b"; done
for e in "$REPO_ROOT"/scripts/handover/chief-kit/*; do b="${e##*/}"; [ "$b" = ready-check.sh ] || ln -s "$e" "$L_T/scripts/handover/chief-kit/$b"; done
for e in "$REPO_ROOT"/scripts/cr/*; do b="${e##*/}"; [ "$b" = lane-classify.sh ] || ln -s "$e" "$L_T/scripts/cr/$b"; done
cp "$SCRIPT" "$L_T/scripts/handover/chief-kit/ready-check.sh"
l_reset; l_line "$L_LOG" "$L_CODEX"
RUN_SCRIPT="$L_T/scripts/handover/chief-kit/ready-check.sh" l_run
check "B-R10 a Codex line and no classifier to load: exit 1" "$rc" "1"
contains "B-R10 ...item 22 names the classifier" "$out" "[FAIL] 22. lane gate: cannot load the lane classifier"
l_reset
RUN_SCRIPT="$L_T/scripts/handover/chief-kit/ready-check.sh" l_run
contains "B-C2 no launch record, in the tree with no classifier: not owed (nothing was loaded)" "$out" "[PASS] 22. lane gate: not owed — no worker launch record names branch $L_BR, so it reads as Claude-built"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" "$L_HDR"
L_SLUG='../x' l_run
check "B-R11 a passing lane GO but an invalid USER_SLUG: exit 1" "$rc" "1"
contains "B-R11 ...the scope refusal" "$out" "$L_FAIL and cannot resolve this repo's"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" "$L_HDR"
: > "$tmp/l22-not-a-dir"
L_HD="$tmp/l22-not-a-dir" l_run
check "B-R12 a go root that is a regular file: exit 1" "$rc" "1"
contains "B-R12 ...item 22 names the go root" "$out" "$L_FAIL and the go root cannot be resolved"

l_reset
l_run; rc0=$rc; out0=$(grep -v '^\[PASS\] 22\. ' <<< "$out")
l_reset; l_line "$L_LOG" "${L_CODEX/lane=claudex/lane=native}"
l_run
check "B-C1 a native launch line for the branch: the exit is the no-log run's" "$rc" "$rc0"
contains "B-C1 ...item 22 is not owed and names the lane" "$out" "[PASS] 22. lane gate: not owed — worker launch record(s) for branch $L_BR name lane(s) native"
check "B-C1 ...every other line is the no-log run's" "$(grep -v '^\[PASS\] 22\. ' <<< "$out")" "$out0"

l_c3() {
    l_reset; l_line "$L_LOG" "$2"
    l_run
    contains "B-C3 $1: not owed" "$out" "[PASS] 22. lane gate: not owed"
}
l_c3 "a longer branch (prefix)" "${L_CODEX/branch=$L_BR/branch=$L_BR-2}"
l_c3 "a role=judge line" "${L_CODEX/role=worker/role=judge}"
l_c3 "a headed-arm: role=chief line" "headed-arm: profile=chief lane=claudex model=m role=chief session=c branch=$L_BR repo=tp-anchor launched=2026-11-28T10:00:00Z"
l_c3 "a repo=other line" "${L_CODEX/repo=tp-anchor/repo=other}"
l_c3 "the prefix not at the line start" "note: $L_CODEX"

l_reset
python3 -I -c 'import os, sys
d = sys.argv[1]
for i in range(9000):
    with open(os.path.join(d, ("%05d-" % i) + "x" * 234 + ".log"), "w") as f:
        f.write("headed-arm-worker: lane=native role=worker session=s branch=other repo=tp-anchor\n")' "$L_LOGS"
l_line "$L_LOG" "$L_CODEX"
check "B-C4 the fixture holds the 9000 long-named logs plus the Codex one" "$(find "$L_LOGS" -name '*.log' | wc -l | tr -d ' ')" "9001"
l_run
check "B-C4 9000 launch logs with long names, one Codex line: exit 1" "$rc" "1"
contains "B-C4 ...the Codex FAIL, not a read error" "$out" "$L_FAIL"
l_reset
printf '{invalid-json\n' >> "$LEDGER" || exit 1
l_run
check "B-Q4a malformed lineage data refuses readiness (exit 1)" "$rc" "1"
contains "B-Q4a ...refusal names unreadable lineage" "$out" "cannot read signed author lineage"
l_reset
git -C "$REPO" checkout -q -B "$L_BR" "$SHA"
HOME="$DISP_HOME" bash "$REPO_ROOT/scripts/cr/set-impl-family.sh" --model gpt-6.2-sol --source "t3:codex-w22" --actor launcher --worktree "$REPO" >/dev/null || exit 1
l_run
check "B-Q4a signed openai lineage without worker log triggers Codex lane gate (exit 1)" "$rc" "1"
contains "B-Q4a ...identifies Codex-built via lineage=openai" "$out" "[FAIL] 22. lane gate: Codex-built (lineage=openai)"

l_verdict lane GO "$SHA" "model: gemini-4-carbon
effort: high
provider: antigravity
route_id: none
lane-rubric: R1-R4"
l_run
check "B-Q4b non-Claude lane verdict refused when Claude bank is not closed (exit 1)" "$rc" "1"
contains "B-Q4b ...refusal names not a Claude model" "$out" "not a Claude model"

c22_bank="$tmp/c22-bank-closed.json"
printf '{"claude_closed":true,"open_families":["google","openai"]}\n' > "$c22_bank"
HIMMEL_BANK_STATUS_FILE="$c22_bank" l_run
check "B-Q4c non-Claude lane verdict with route_id none refused despite unverified bank evidence (exit 1)" "$rc" "1"
contains "B-Q4c ...refusal names unavailable verified closure" "$out" "not a Claude model"

c22_rled="$tmp/c22-route-ledger.jsonl"
c22_rid="$(HIMMEL_ROUTE_LEDGER="$c22_rled" node "$REPO_ROOT/scripts/lanes/route.mjs" ask --kind judge --phase first --delta-class trust --head "$SHA" --no-lanes --record | jq -er .route_id)"
c22_t3dir="$tmp/c22-t3threads"; mkdir -p "$c22_t3dir" "$tmp/c22-t3bin"
printf '{"thread":{"threadId":"lane-gem-22","providerInstanceId":"antigravity","model":"gemini-4-carbon","options":[{"id":"thought_level","value":"high"}]}}\n' > "$c22_t3dir/lane-gem-22.json"
cat > "$tmp/c22-t3bin/t3" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" = thread ] && [ "\${2:-}" = show ] && cat "$c22_t3dir/\${3}.json"
EOF
chmod +x "$tmp/c22-t3bin/t3"
l_reset
git -C "$REPO" checkout -q -B "$L_BR" "$SHA"
HOME="$DISP_HOME" bash "$REPO_ROOT/scripts/cr/set-impl-family.sh" --model gpt-6.2-sol --source "t3:codex-w22" --actor launcher --worktree "$REPO" >/dev/null || exit 1
mkdir -p "$L_DIR"
{
    # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
    printf '# VERDICT lane-pr%s - lane\n\nwriter-session: t3:lane-gem-22\nwritten-at: 2026-11-28T10:00:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: %s\nmodel: gemini-4-carbon\neffort: high\nprovider: antigravity\nroute_id: %s\nlane-rubric: R1-R4\n\nR1-R4 read\n' "$PR" "$SHA" "$PR" "$c22_rid"
} > "$L_DIR/lane.md"
c22_mac=$(HOME="$DISP_HOME" bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" "$L_SCOPE" "lane-pr$PR" lane < "$L_DIR/lane.md")
printf 'mac: %s\n' "$c22_mac" >> "$L_DIR/lane.md"
HOME="$DISP_HOME" HIMMELCTL_CACHE_DIR="$L_CACHE" bash "$REPO_ROOT/scripts/handover/launch-record.sh" lane-j22 bare antigravity-t3 judge "t3:lane-gem-22" gemini-4-carbon "$c22_rid" high --provider antigravity --head "$SHA" --branch "$L_BR" --pr "$PR"
HIMMEL_ROUTE_LEDGER="$c22_rled" T3_SEND_BIN="$tmp/c22-t3bin/t3" HIMMEL_BANK_STATUS_FILE="$c22_bank" l_run
check "B-Q4d independently routed cross-family Gemini lane verdict requires verified bank closure" "$rc" "1"
contains "B-Q4d ...refusal names unavailable verified closure" "$out" "not a Claude model"
c22_crid="$(HIMMEL_ROUTE_LEDGER="$c22_rled" node "$REPO_ROOT/scripts/lanes/route.mjs" ask --kind judge --phase re-judge --delta-class trust --head "$SHA" --no-lanes --record | jq -er .route_id)" || exit 1
[ "$c22_crid" != "$c22_rid" ] || exit 1
printf '{"thread":{"threadId":"lane-claude-22","providerInstanceId":"claudeAgent","model":"claude-opus-5-5","options":[{"id":"effort","value":"high"}]}}\n' > "$c22_t3dir/lane-claude-22.json" || exit 1
HOME="$DISP_HOME" HIMMELCTL_CACHE_DIR="$L_CACHE" bash "$REPO_ROOT/scripts/handover/launch-record.sh" lane-c22 bare claude-t3 judge "t3:lane-claude-22" claude-opus-5-5 "$c22_crid" high --provider claudeAgent --head "$SHA" --branch "$L_BR" --pr "$PR" || exit 1
# shellcheck disable=SC2016
printf '# VERDICT lane-pr%s - lane\n\nwriter-session: t3:lane-claude-22\nwritten-at: 2026-11-28T10:00:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: %s\nmodel: claude-opus-5-5\neffort: high\nprovider: claudeAgent\nroute_id: %s\nlane-rubric: R1-R4\n\nR1-R4 read\n' "$PR" "$SHA" "$PR" "$c22_crid" > "$L_DIR/lane.md" || exit 1
c22_cmac=$(HOME="$DISP_HOME" bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" "$L_SCOPE" "lane-pr$PR" lane < "$L_DIR/lane.md") || exit 1
printf 'mac: %s\n' "$c22_cmac" >> "$L_DIR/lane.md" || exit 1
HIMMEL_ROUTE_LEDGER="$c22_rled" T3_SEND_BIN="$tmp/c22-t3bin/t3" l_run
check "B-Q4d independently routed T3 Claude lane verdict passes check 22" "$rc" "0"
contains "B-Q4d ...PASS line names claude-opus-5-5" "$out" "[PASS] 22. lane gate: Codex-built (lineage=openai); lane verdict GO for $SHA, model claude-opus-5-5"
c22_j3() {
    local eff="$1" tid="lane-j3-$1" rid mac
    rid="$(HIMMEL_ROUTE_LEDGER="$c22_rled" node "$REPO_ROOT/scripts/lanes/route.mjs" ask --kind judge --phase first --delta-class non-trust --head "$SHA" --no-lanes --record | jq -er .route_id)" || exit 1
    printf '{"thread":{"threadId":"%s","providerInstanceId":"claudeAgent","model":"claude-opus-5-5","options":[{"id":"effort","value":"%s"}]}}\n' "$tid" "$eff" > "$c22_t3dir/$tid.json" || exit 1
    rm -f "$L_LOGS"/lane-j3-*.log
    HOME="$DISP_HOME" HIMMELCTL_CACHE_DIR="$L_CACHE" bash "$REPO_ROOT/scripts/handover/launch-record.sh" "$tid" bare claude-t3 judge "t3:$tid" claude-opus-5-5 "$rid" "$eff" --provider claudeAgent --head "$SHA" --branch "$L_BR" --pr "$PR" || exit 1
    # shellcheck disable=SC2016
    printf '# VERDICT lane-pr%s - lane\n\nwriter-session: t3:%s\nwritten-at: 2026-11-28T10:00:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: %s\nmodel: claude-opus-5-5\neffort: %s\nprovider: claudeAgent\nroute_id: %s\nlane-rubric: R1-R4\n\nR1-R4 read\n' "$PR" "$tid" "$SHA" "$PR" "$eff" "$rid" > "$L_DIR/lane.md" || exit 1
    mac=$(HOME="$DISP_HOME" bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" "$L_SCOPE" "lane-pr$PR" lane < "$L_DIR/lane.md") || exit 1
    printf 'mac: %s\n' "$mac" >> "$L_DIR/lane.md" || exit 1
    HIMMEL_ROUTE_LEDGER="$c22_rled" T3_SEND_BIN="$tmp/c22-t3bin/t3" l_run
}
c22_j3 medium
check "B-Q4f a lane verdict at medium on a J3 route fails check 22 (exit 1)" "$rc" "1"
contains "B-Q4f ...refusal names the effort" "$out" "below the required high effort"
c22_j3 high
check "B-Q4g ...the same at high passes" "$rc" "0"
c22_nat_sid="33333333-3333-4333-8333-333333333333"
mkdir -p "$DISP_HOME/.claude/projects/c22-nat" || exit 1
printf '{"type":"assistant","message":{"model":"gpt-5.4"}}\n' > "$DISP_HOME/.claude/projects/c22-nat/$c22_nat_sid.jsonl" || exit 1
HOME="$DISP_HOME" HIMMELCTL_CACHE_DIR="$L_CACHE" bash "$REPO_ROOT/scripts/handover/launch-record.sh" lane-j22-nat bare native judge "$c22_nat_sid" gpt-5.4 "$c22_rid" high || exit 1
{
    # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
    printf '# VERDICT lane-pr%s - lane\n\nwriter-session: %s\nwritten-at: 2026-11-28T10:05:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: %s\nmodel: gpt-5.4\neffort: high\nprovider: codex\nroute_id: %s\nlane-rubric: R1-R4\n\nR1-R4 read\n' "$PR" "$c22_nat_sid" "$SHA" "$PR" "$c22_rid"
} > "$L_DIR/lane.md" || exit 1
c22_nmac=$(HOME="$DISP_HOME" bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" "$L_SCOPE" "lane-pr$PR" lane < "$L_DIR/lane.md") || exit 1
printf 'mac: %s\n' "$c22_nmac" >> "$L_DIR/lane.md" || exit 1
HIMMEL_ROUTE_LEDGER="$c22_rled" T3_SEND_BIN="$tmp/c22-t3bin/t3" HIMMEL_BANK_STATUS_FILE="$c22_bank" l_run
check "B-Q4e non-Claude lane verdict with native session is refused despite unverified bank evidence (exit 1)" "$rc" "1"
contains "B-Q4e ...refusal names unavailable verified closure" "$out" "not a Claude model"
l_reset

own_row() {
    jq -cn --arg b "$SEED_BRANCH" --arg h "${6-$SHA}" --arg id "$1" --arg s "$2" --arg v "$3" --arg d "$4" --arg f "$5" \
        '{kind:"finding",ts:"2026-01-01T00:00:01Z",branch:$b,model:"codex",finding_id:$id,artifact:"diff",perspective:"off"}
         + (if $h != "" then {head:$h} else {} end) + (if $s != "-" then {severity:$s} else {} end) + (if $v != "-" then {verdict:$v} else {} end)
         + (if $d != "-" then {deferred_to:$d} else {} end) + (if $f != "-" then {fu_class:$f} else {} end)' >> "$LEDGER"
}
own_amend() {
    jq -cn --arg b "$SEED_BRANCH" --arg h "${3:-$SHA}" --arg id "$1" --argjson set "$2" \
        '{kind:"amend",ts:"2026-01-01T00:00:02Z",branch:$b,finding_id:$id,artifact:"diff",perspective:"off",target_head:$h,set:$set}' >> "$LEDGER"
}
own_link() { STUB_LINKS_DB="$tmp/own-links.db"; printf ''"${KP}"'-100\t'"${KP}"'-200\n' > "$STUB_LINKS_DB"; }
own_cnt() { grep -o -F -e "$2" <<< "$1" | wc -l | tr -d ' '; }
OWN_BODY_OWED="## Ticket coverage\n- ask one: done\n- run the live proof: owed -> proof by $(o_day 3)\n"
OWN_BODY_DONE='## Ticket coverage\n- ask one: done\n'
OWN_BODY_OWNLINE='## Ticket coverage\n- polish: deferred -> '"${KP}"'-100\n'
OWN_BODY_200='## Ticket coverage\n- polish: deferred -> '"${KP}"'-200\n'
OWN_BODY_IMP200='## Ticket coverage\n- codex-imp: deferred -> '"${KP}"'-200\n'
OWN_BODY_91='## Ticket coverage\n- codex-9: deferred -> '"${KP}"'-200\n'
OWN_PASS='[PASS] 7. ticket coverage: every ask is done or deferred to an open ticket'
OWN_OLD='no coverage line defers to it'
OWN_MSG200=''"${KP}"'-200 is deferred in the CR ledger'
OWN_MSG100=''"${KP}"'-100 is deferred in the CR ledger'
OWN_MSGABC='ABC-100 is deferred in the CR ledger'
OWN_MSGWRAP=''"${KP}"'-18446744073709551716 is deferred in the CR ledger'
own7() {
    local name="$1" mode="$2" out m
    out=$(
        reset_stubs
        STUB_BODY="$3"; RUN_HOME="$DISP_HOME"
        case "$mode" in (no) RUN_FLAGS="--contract no" ;; (yes) RUN_FLAGS="--contract yes" ;; (only7) RUN_MODE=only7 ;; esac
        "$4"
        run | awk '/^\[(PASS|FAIL)\] 7\./ { print; getline; if ($0 ~ /^       /) print; exit }'
    )
    OWN_V=$(printf '%s\n' "$out" | sed -n 1p)
    OWN_I=$(printf '%s\n' "$out" | sed -n 2p)
    check "$name [$mode]: item 7 $5" "${OWN_V:0:6}" "[$5]"
    local IFS='|'
    if [ "$6" != - ]; then for m in $6; do contains "$name [$mode]: names $m" "$OWN_V
$OWN_I" "$m"; done; fi
    if [ "$7" != - ]; then for m in $7; do notcontains "$name [$mode]: not $m" "$OWN_V" "$m"; done; fi
}
own_polish_line() {
    check "$1: the indented line starts with seven spaces" "${OWN_I:0:7}" "       "
    contains "$1: the indented line says own-ticket polish" "$OWN_I" "own-ticket polish, treated as noted"
}
s_D1() { seed_deferral "${KP}-100"; }
s_D1b() { own_row codex-1 sug - - -; own_amend codex-1 '{"verdict":"deferred","deferred_to":"'"${KP}"'-100","fu_class":"polish","class":"unattributed","reason":"early close"}'; }
s_D3() { seed_deferral "${KP}-100"; }
s_D4() { own_row codex-9 imp deferred "${KP}-100" hardening; }
s_D5() { own_row codex-8 imp - - -; own_amend codex-8 '{"severity":"sug","verdict":"deferred","deferred_to":"'"${KP}"'-100","fu_class":"polish"}'; }
s_D6() { seed_deferral "${KP}-100"; own_row codex-9 imp deferred "${KP}-100" hardening; }
s_D7() { own_row codex-7 sug deferred "${KP}-100" hardening; }
s_D7b() { own_row codex-3 sug deferred "${KP}-100" -; }
s_D8() { own_row codex-6 nit deferred "${KP}-100" polish; }
s_D9() { seed_imp_deferral "${KP}-100" "$REVHEAD"; seed_disp "follow-up:${KP}-100"; }
s_D9b() { s_D9; seed_disp "follow-up:${KP}-200"; own_link; }
s_D10() { own_row codex-5 imp - - -; own_row codex-5 sug deferred "${KP}-100" polish; }
s_D11() { seed_deferral "${KP}-0100"; }
s_D12() { s_D4; own_amend codex-9 '{"verdict":"deferred","deferred_to":"'"${KP}"'-200","fu_class":"hardening","fu_why":"no-check"}'; own_link; }
s_D13() { seed_deferral "${KP}-100"; own_row codex-6 nit deferred "${KP}-100" polish; own_row codex-9 imp deferred "${KP}-100" hardening; own_row codex-7 sug deferred "${KP}-100" hardening; }
s_D14() { own_row codex-imp imp deferred "${KP}-100" hardening; seed_disp "follow-up:${KP}-100" "$SHA" "$SEED_BRANCH" "$SHA"; }
s_D14b() { s_D14; own_amend codex-imp '{"verdict":"deferred","deferred_to":"'"${KP}"'-200","fu_class":"hardening","fu_why":"no-check"}'; seed_disp "follow-up:${KP}-200" "$SHA" "$SEED_BRANCH" "$SHA"; own_link; }
s_D15() { own_row codex-9 imp deferred "${KP}-100" hardening "$REVHEAD"; seed_descendant "$REVHEAD"; }
s_C1() { seed_deferral "${KP}-200"; }
s_C2() { :; }
s_C3() { own_row codex-c3 - deferred "${KP}-200" polish; own_link; }
s_C4() { own_row codex-c4 sug deferred "${KP}-200" polish; own_row codex-c4h - deferred "${KP}-200" polish ""; own_link; }
s_C5() { own_row codex-c5a sug deferred "${KP}-200" polish; own_row codex-c5b sug deferred "${KP}-200" polish; }
s_C6() { STUB_PR_BRANCH=chore/no-key; seed_deferral "${KP}-200"; }
s_D16() { own_row codex-16 sug deferred "${KP}-100" polish; own_amend codex-16 '{"severity":"imp"}'; }
s_D16b() { own_row codex-16 sug deferred "${KP}-100" polish; own_row codex-16 imp deferred "${KP}-100" polish; }
s_C10() { own_row codex-c10 sug deferred ABC-100 polish; }
s_C9() { STUB_PR_BRANCH=""; seed_deferral "${KP}-100"; }
s_C7() { own_row codex-c7 sug deferred "${KP}-18446744073709551716" polish; }
s_C8() {
    mkdir -p "$tmp/own-bin"
    printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in *"--json headRefName"*) printf "feat/'"${kp}"'-100-partial"; exit 1 ;; esac' "exec \"$tmp/bin/gh\" \"\$@\"" > "$tmp/own-bin/gh"
    chmod +x "$tmp/own-bin/gh"
    PATH="$tmp/own-bin:$PATH"
    seed_deferral "${KP}-100"
}
for own_m in no yes only7; do
    own7 D1 "$own_m" "$OWN_BODY_OWED" s_D1 PASS codex-${KP}-100 -; own_polish_line "D1 [$own_m]"; check "D1 [$own_m]: the PASS line is today's" "$OWN_V" "$OWN_PASS"
    own7 D1b "$own_m" "$OWN_BODY_OWED" s_D1b PASS codex-1 -; own_polish_line "D1b [$own_m]"; check "D1b [$own_m]: the PASS line is today's" "$OWN_V" "$OWN_PASS"
    own7 D2 "$own_m" "$OWN_BODY_DONE" s_D1 PASS - -; check "D2 [$own_m]: the PASS line is today's" "$OWN_V" "$OWN_PASS"
    own7 D3a "$own_m" "$OWN_BODY_OWNLINE" s_D3 FAIL "is the PR's own ticket" -
    own7 D3b "$own_m" "$OWN_BODY_OWNLINE" s_D3 FAIL "drop the line" -
    own7 D4 "$own_m" "$OWN_BODY_OWED" s_D4 FAIL codex-9 "$OWN_OLD"
    own7 D5 "$own_m" "$OWN_BODY_OWED" s_D5 FAIL codex-8 "$OWN_OLD"
    own7 D6 "$own_m" "$OWN_BODY_OWED" s_D6 FAIL codex-9 codex-${KP}-100; contains "D6 [$own_m]: the indented line names the polish" "$OWN_I" codex-${KP}-100
    own7 D7 "$own_m" "$OWN_BODY_OWED" s_D7 FAIL codex-7 "$OWN_OLD"
    own7 D7b "$own_m" "$OWN_BODY_OWED" s_D7b FAIL codex-3 "$OWN_OLD"
    own7 D8 "$own_m" "$OWN_BODY_OWED" s_D8 PASS codex-6 -; own_polish_line "D8 [$own_m]"; check "D8 [$own_m]: the PASS line is today's" "$OWN_V" "$OWN_PASS"
    own7 D9 "$own_m" "$OWN_BODY_OWED" s_D9 FAIL "codex-imp|judge record a new disposition" "$OWN_OLD"
    own7 D9b "$own_m" "$OWN_BODY_IMP200" s_D9b PASS - -
    own7 D10 "$own_m" "$OWN_BODY_OWED" s_D10 FAIL codex-5 "$OWN_OLD"
    own7 D11 "$own_m" "$OWN_BODY_OWED" s_D11 PASS codex-${KP}-0100 -; own_polish_line "D11 [$own_m]"; check "D11 [$own_m]: the PASS line is today's" "$OWN_V" "$OWN_PASS"
    own7 D12 "$own_m" "$OWN_BODY_91" s_D12 PASS - -
    own7 D13 "$own_m" "$OWN_BODY_OWED" s_D13 FAIL "codex-9|codex-7" "codex-${KP}-100|codex-6"
    contains "D13 [$own_m]: the indented line names both polish ids" "$OWN_I" "codex-${KP}-100"; contains "D13 [$own_m]: ...and the other" "$OWN_I" "codex-6"
    check "D13 [$own_m]: one Rule 2 message" "$(own_cnt "$OWN_V" "only a polish Suggestion or nit stays on its own ticket")" "1"
    own7 D14 "$own_m" "$OWN_BODY_OWED" s_D14 FAIL "codex-imp|ledger-append.sh amend|judge record a new disposition" -
    check "D14 [$own_m]: the K clause prints once" "$(own_cnt "$OWN_V" "ledger-append.sh amend")" "1"
    check "D14 [$own_m]: the D clause prints once" "$(own_cnt "$OWN_V" "judge record a new disposition")" "1"
    own7 D14b "$own_m" "$OWN_BODY_IMP200" s_D14b PASS - -
    own7 D15 "$own_m" "$OWN_BODY_OWED" s_D15 FAIL "codex-9|(head $REVHEAD" -
    own7 C1 "$own_m" "$OWN_BODY_OWED" s_C1 FAIL "$OWN_MSG200" -
    own7 C2 "$own_m" "$GREEN_BODY" s_C2 PASS - -; check "C2 [$own_m]: the PASS line is today's" "$OWN_V" "$OWN_PASS"
    own7 C3 "$own_m" "$OWN_BODY_200" s_C3 PASS - -
    own7 C4 "$own_m" "$OWN_BODY_200" s_C4 PASS - -
    own7 C5 "$own_m" "$OWN_BODY_OWED" s_C5 FAIL "$OWN_MSG200" -
    check "C5 [$own_m]: that message once for two findings" "$(own_cnt "$OWN_V" "$OWN_MSG200")" "1"
    own7 C6 "$own_m" "$OWN_BODY_OWED" s_C6 FAIL "$OWN_MSG200" -
    own7 C7 "$own_m" "$OWN_BODY_OWED" s_C7 FAIL "$OWN_MSGWRAP" -
    own7 C9 "$own_m" "$OWN_BODY_OWED" s_C9 FAIL "cannot read the PR head branch" -
    own7 D16 "$own_m" "$OWN_BODY_OWED" s_D16 FAIL codex-16 "$OWN_OLD"
    own7 D16b "$own_m" "$OWN_BODY_OWED" s_D16b FAIL codex-16 "$OWN_OLD"
    own7 C10 "$own_m" "$OWN_BODY_OWED" s_C10 FAIL "$OWN_MSGABC" -
    [ "$own_m" != only7 ] || own7 C8 "$own_m" "$OWN_BODY_OWED" s_C8 FAIL "$OWN_MSG100|cannot read the PR head branch" -
done

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
