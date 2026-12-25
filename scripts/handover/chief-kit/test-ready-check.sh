#!/usr/bin/env bash
# shellcheck disable=SC2059  # the key prefix is spliced into printf format strings on purpose
# scripts/handover/chief-kit/test-ready-check.sh — suite for ready-check.sh
# `gh` is a PATH stub (contract requirement — not GH_CMD, even
# though the script also honors that override); `jq` and `git` are real.
#
# Covers: check 4's cross-family judge rows, no-op chain, declared floors and
# station bundles, and check 25's evidence opt-out.
#
# Platform guard: POSIX bash 3.2+.
# shellcheck disable=SC2015,SC2030,SC2031,SC2034,SC2153,SC2154
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
set -uo pipefail
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

reset_stubs
cf_hd="$tmp/cf-handover"; cf_home="$tmp/cf-home"; cf_sup_go="$cf_hd/tester/tp-anchor/verdicts/q1"
mkdir -p "$cf_hd" "$cf_home" "$cf_sup_go" || exit 1
HOME="$cf_home" bash -c '. "$1"; go_key_ensure' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" || exit 1
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT q1 - judge\n\nwriter-session: t3:cf-go-1\nwritten-at: 2026-11-28T10:00:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: %s\nbranch: feat/himmel-100-thing\nmodel: gemini-4-carbon\neffort: high\nprovider: antigravity\nroute_id: 0123456789ab\n\nverified green\n' "$SHA" "$PR" > "$cf_sup_go/judge.md" || exit 1
cf_plain_mac="$(HOME="$cf_home" bash -c '. "$1"; go_verdict_mac "tester/tp-anchor" "q1" "judge"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" < "$cf_sup_go/judge.md")" || exit 1
printf 'mac: %s\n' "$cf_plain_mac" >> "$cf_sup_go/judge.md" || exit 1
cf_ledger_admit() {
    local digest
    digest="$(HOME="$cf_home" bash -c '. "$1"; go_record_sha256' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" < "$cf_sup_go/judge.md")" || return 1
    jq -cn --argjson pr "$1" --arg repo "$2" --arg source "$3" --arg head "$SHA" --arg digest "$digest" \
        '{kind:"judge-go",cross_family:true,ts:"2026-01-01T00:00:00Z",repo:$repo,pr:$pr,branch:"feat/himmel-100-thing",head:$head,status:"ok",source:$source,source_sha256:$digest,judge_provider:"antigravity",judge_model:"gemini-4-carbon",judge_family:"google"}' > "$LEDGER"
}
cf_ledger_admit "$PR" acme/repo judge:q1/judge || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go exact match: exit 0" "$rc" "0"
contains "cross-family-judge-go exact match: check 4 passes" "$out" "[PASS] 4."
contains "cross-family-judge-go only: the suffix says the judge is local" "$out" "[PASS] 4. CR ledger: 1 row(s) for $SHA with status=ok; judge: local"
cp "$cf_sup_go/judge.md" "$tmp/cf-ordinary.md" || exit 1
awk '/^mac: / { next } { print } /^route_id: / { print "delta: no-op" }' "$tmp/cf-ordinary.md" > "$cf_sup_go/judge.md" || exit 1
cf_derivative_mac="$(HOME="$cf_home" bash -c '. "$1"; go_verdict_mac "tester/tp-anchor" "q1" "judge"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" < "$cf_sup_go/judge.md")" || exit 1
printf 'mac: %s\n' "$cf_derivative_mac" >> "$cf_sup_go/judge.md" || exit 1
cf_ledger_admit "$PR" acme/repo judge:q1/judge || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go derivative is not independent proof: exit 1" "$rc" "1"
contains "cross-family-judge-go derivative: check 4 fails" "$out" "[FAIL] 4."
cp "$tmp/cf-ordinary.md" "$cf_sup_go/judge.md" || exit 1
cf_ledger_admit "$PR" acme/repo judge:missing/judge || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go missing source verdict fails closed: exit 1" "$rc" "1"
contains "cross-family-judge-go missing source verdict: check 4 fails" "$out" "[FAIL] 4."
cf_ledger_admit "$PR" acme/repo judge:q1/judge || exit 1
cp "$cf_sup_go/judge.md" "$tmp/cf-q1-valid.md" || exit 1
sed 's/^mac: .*/mac: 0000000000000000000000000000000000000000000000000000000000000000/' "$tmp/cf-q1-valid.md" > "$cf_sup_go/judge.md" || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go stale source digest fails closed: exit 1" "$rc" "1"
contains "cross-family-judge-go stale source digest: check 4 fails" "$out" "[FAIL] 4."
cf_ledger_admit "$PR" acme/repo judge:q1/judge || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go invalid MAC fails closed: exit 1" "$rc" "1"
contains "cross-family-judge-go invalid MAC: check 4 fails" "$out" "[FAIL] 4."
cp "$tmp/cf-q1-valid.md" "$cf_sup_go/judge.md" || exit 1
cf_ledger_admit "$PR" acme/repo judge:q1/judge || exit 1
: > "$tmp/cf-not-a-dir" || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$tmp/cf-not-a-dir" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go unresolvable handover root fails closed: exit 1" "$rc" "1"
contains "cross-family-judge-go unresolvable handover root: check 4 fails" "$out" "[FAIL] 4."
cf_vdir="$cf_hd/tester/tp-anchor/verdicts/q-veto"
mkdir -p "$cf_vdir" || exit 1
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT q-veto - judge\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\npr: %s\nmodel: gemini-4-carbon\neffort: high\n\nblocking defect\n' "$SHA" "$PR" > "$cf_vdir/judge.md" || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go NO-GO at head vetoes check 4: exit 1" "$rc" "1"
contains "cross-family-judge-go NO-GO at head: check 4 fails" "$out" "[FAIL] 4."
rm -rf "$cf_vdir" || exit 1
cf_sup_nogo="$cf_hd/tester/tp-anchor/verdicts/q-ci-nogo"
mkdir -p "$cf_sup_nogo" || exit 1
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT q-ci-nogo - judge\n\nwriter-session: t3:cf-nogo-1\nwritten-at: 2026-11-28T09:00:00Z\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\npr: %s\nbranch: feat/himmel-100-thing\nmodel: gemini-4-carbon\neffort: high\nprovider: antigravity\nnogo-cause: ci\n\nci red only\n' "$SHA" "$PR" > "$cf_sup_nogo/judge.md" || exit 1
cf_nogo_mac="$(HOME="$cf_home" bash -c '. "$1"; go_verdict_mac "tester/tp-anchor" "q-ci-nogo" "judge"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" < "$cf_sup_nogo/judge.md")" || exit 1
printf 'mac: %s\n' "$cf_nogo_mac" >> "$cf_sup_nogo/judge.md" || exit 1
cf_nogo_sha="$(HOME="$cf_home" bash -c '. "$1"; go_record_sha256' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" < "$cf_sup_nogo/judge.md")" || exit 1
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT q1 - judge\n\nwriter-session: t3:cf-go-1\nwritten-at: 2026-11-28T10:00:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: %s\nbranch: feat/himmel-100-thing\nmodel: gemini-4-carbon\neffort: high\nprovider: antigravity\nroute_id: 0123456789ab\nsupersedes: q-ci-nogo/judge:%s\n\nverified green\n' "$SHA" "$PR" "$cf_nogo_sha" > "$cf_sup_go/judge.md" || exit 1
cf_go_mac="$(HOME="$cf_home" bash -c '. "$1"; go_verdict_mac "tester/tp-anchor" "q1" "judge"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" < "$cf_sup_go/judge.md")" || exit 1
printf 'mac: %s\n' "$cf_go_mac" >> "$cf_sup_go/judge.md" || exit 1
cf_ledger_admit "$PR" acme/repo judge:q1/judge || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go validly superseding CI-only NO-GO passes check 4: exit 0" "$rc" "0"
contains "cross-family-judge-go validly superseding CI-only NO-GO: check 4 passes" "$out" "[PASS] 4."
cf_sup_def="$cf_hd/tester/tp-anchor/verdicts/q-def-nogo"
mkdir -p "$cf_sup_def" || exit 1
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT q-def-nogo - judge\n\nwriter-session: t3:cf-def-1\nwritten-at: 2026-11-28T09:05:00Z\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\npr: %s\nbranch: feat/himmel-100-thing\nmodel: gemini-4-carbon\neffort: high\nprovider: antigravity\n\nblocking defect\n' "$SHA" "$PR" > "$cf_sup_def/judge.md" || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go with unrelated defect NO-GO still vetoes check 4: exit 1" "$rc" "1"
contains "cross-family-judge-go with unrelated defect NO-GO: check 4 fails" "$out" "[FAIL] 4."
rm -rf "$cf_sup_nogo" "$cf_sup_def" || exit 1
cp "$tmp/cf-q1-valid.md" "$cf_sup_go/judge.md" || exit 1
cf_ledger_admit 999999 acme/repo judge:q1/judge || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go wrong pr: exit 1" "$rc" "1"
contains "cross-family-judge-go wrong pr: check 4 fails" "$out" "[FAIL] 4."
cf_ledger_admit "$PR" other/repo judge:q1/judge || exit 1
rc=0; out="$(RUN_HOME="$cf_home" HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
check "cross-family-judge-go wrong repo: exit 1" "$rc" "1"
contains "cross-family-judge-go wrong repo: check 4 fails" "$out" "[FAIL] 4."
rm -rf "$cf_sup_go" || exit 1

unset HIMMEL_POLICY_FOLLOWS_HOME CR_FLOOR_KEY_DIR HANDOVER_DIR USER_SLUG TICKET_ID_INTERNAL_AUTHORS_FILE
reset_stubs
STUB_FILES="scripts/handover/chief-kit/go.sh"

(
rn_f0=$fails

rn_real="$(cd "$HERE/../../.." && pwd)"
rn_bucket_dir="$(basename "$(dirname "$(git -C "$rn_real" rev-parse --path-format=absolute --git-common-dir)")")"
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$HERE/../../lib/himmel-tmp.sh" || exit 1
rn_tmp="$(himmel_tmp_mkdir test-ready-check-rc)" || exit 1
trap 'rm -rf "$rn_tmp"' EXIT
rn_own="$rn_tmp/own/$rn_bucket_dir"; rn_repo="$rn_tmp/repo"
mkdir -p "$rn_tmp/bin" "$rn_tmp/handover" "$rn_tmp/cache/launch-logs" "$rn_tmp/disktmp" "$rn_tmp/t3" "$rn_tmp/home/.config/himmel" "$rn_tmp/home/.claude/projects/nat" || exit 1
printf '%s\n' "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" > "$rn_tmp/home/.config/himmel/go-hmac.key"
chmod 600 "$rn_tmp/home/.config/himmel/go-hmac.key"
rn_url="$(git -C "$rn_real" remote get-url origin)"
rn_g() { git -c user.email=t@t.test -c user.name=t -c commit.gpgsign=false "$@"; }
mkdir -p "$rn_own/scripts/lib" "$rn_own/scripts/cr" "$rn_own/scripts/handover/chief-kit" "$rn_own/scripts/ci" || exit 1
for rn_sub in lib cr handover/chief-kit; do
    for rn_f in "$rn_real/scripts/$rn_sub"/*; do ln -s "$rn_f" "$rn_own/scripts/$rn_sub/${rn_f##*/}"; done
done
for rn_f in "$rn_real/scripts/handover"/*; do [ "${rn_f##*/}" = chief-kit ] || ln -s "$rn_f" "$rn_own/scripts/handover/${rn_f##*/}"; done
for rn_f in "$rn_real/scripts"/*; do [ -e "$rn_own/scripts/${rn_f##*/}" ] || [ -L "$rn_own/scripts/${rn_f##*/}" ] || ln -s "$rn_f" "$rn_own/scripts/${rn_f##*/}"; done
for rn_f in lib/go-gate.sh lib/git-clean.sh lib/load-dotenv.sh lib/user-slug.sh lib/handover-path.sh lib/version-bump-only.sh cr/review-round.sh handover/chief-kit/delta-class.sh handover/chief-kit/ready-check.sh; do
    rm -f "$rn_own/scripts/$rn_f"; cp "$rn_real/scripts/$rn_f" "$rn_own/scripts/$rn_f"
done
rn_g init -q -b main "$rn_own"
printf '^trusted/\n' > "$rn_own/scripts/ci/ci-trust-paths.txt"
printf 'base\n' > "$rn_own/a.txt"
rn_g -C "$rn_own" add scripts/ci/ci-trust-paths.txt a.txt && rn_g -C "$rn_own" commit -q -m base || exit 1
rn_base="$(rn_g -C "$rn_own" rev-parse HEAD)"
rn_g -C "$rn_own" remote add origin "$rn_url"
rn_g -C "$rn_own" update-ref refs/remotes/origin/main HEAD
rn_g clone -q "$rn_own" "$rn_repo" && rn_g -C "$rn_repo" remote set-url origin "$rn_url" && rn_g -C "$rn_repo" checkout -q -b feat/cn-demo || exit 1
rn_commit() {
    mkdir -p "$rn_repo/$(dirname "$1")"
    if [ "$2" = first ]; then { printf '%s\n' "$3"; tail -n +2 "$rn_repo/$1"; } > "$rn_repo/$1.new" && mv "$rn_repo/$1.new" "$rn_repo/$1"; else printf '%s\n' "$3" >> "$rn_repo/$1"; fi
    rn_g -C "$rn_repo" add -A && rn_g -C "$rn_repo" commit -q -m "c $1 $3" && rn_g -C "$rn_repo" rev-parse HEAD
}
rn_J=$(rn_commit a.txt append j)
rn_H1=$(rn_commit a.txt first base1)
rn_g -C "$rn_repo" checkout -q -b cn-trust "$rn_J"; rn_HT=$(rn_commit trusted/x.txt append t)
rn_g -C "$rn_repo" checkout -q feat/cn-demo
rn_led="$rn_repo/.git/cr-critic-scores.jsonl"
rn_x() {
    ( cd "$rn_repo" && env PATH="$rn_tmp/bin:$PATH" HOME="$rn_tmp/home" HANDOVER_DIR="$rn_tmp/handover" USER_SLUG=tuser HIMMEL_TMP_ROOT="$rn_tmp/disktmp" \
        HIMMELCTL_CACHE_DIR="$rn_tmp/cache" HIMMEL_ROUTE_LEDGER="$rn_tmp/route-ledger.jsonl" T3_SEND_BIN="$rn_tmp/bin/t3" T3_FIXTURE_DIR="$rn_tmp/t3" \
        CR_LEDGER="$rn_led" HIMMEL_REPO="$rn_repo" CF_PR_SHA="${RN_SHA:-}" CLAUDE_CODE_SESSION_ID="" "$@" )
}
cat > "$rn_tmp/bin/t3" <<'RNT3'
#!/usr/bin/env bash
if [ "${1:-}" = thread ] && [ "${2:-}" = show ]; then
    case "${3:-}" in ""|*/*|*..*) exit 1 ;; esac
    [ -f "$T3_FIXTURE_DIR/${3}.json" ] || exit 1
    cat "$T3_FIXTURE_DIR/${3}.json"
    exit 0
fi
exit 2
RNT3
cat > "$rn_tmp/bin/gh" <<'RNGH'
#!/usr/bin/env bash
if [ "${1:-}" = pr ] && [ "${2:-}" = view ]; then
    printf '{"state":"OPEN","headRefName":"feat/cn-demo","headRefOid":"%s","url":"https://github.com/acme/himmel/pull/%s"}\n' "${CF_PR_SHA:-}" "${3:-77}"
    exit 0
fi
if [ "${1:-}" = api ] && [ "${2:-}" = graphql ]; then printf '0 false null\n'; exit 0; fi
exit 1
RNGH
chmod +x "$rn_tmp/bin/t3" "$rn_tmp/bin/gh"
rn_x bash "$rn_real/scripts/cr/set-impl-family.sh" --model gpt-6.2-sol --source "t3:cn-author" --actor launcher --worktree "$rn_repo" >/dev/null || { echo "FAIL - RC.N fixture: set-impl-family"; exit 1; }
rn_prov="$(cat "$rn_led")"
rn_setled() { { printf '%s\n' "$rn_prov"; [ "$#" -eq 0 ] || printf '%s\n' "$1"; } > "$rn_led"; }
# shellcheck disable=SC2016  # the bash -c body is single-quoted on purpose; its own shell expands it
rn_gg() { rn_x bash -c '. "$1"; . "${1%/*}/handover-path.sh"; shift; "$@"' _ "$rn_own/scripts/lib/go-gate.sh" "$@"; }
rn_SC="$(rn_gg go_verdict_scope "$rn_own" "")"
rn_HR="$(rn_gg go_resolve_root "$rn_own")"
rn_ask() {
    jq -nc --arg r "$1" --arg c "$2" --arg ph "$3" --arg dc "$4" --arg h "$5" \
        '{v:1,event:"ask",kind:"ask",route_id:$r,rule:"J2",class:$c,asked:{kind:"judge",phase:$ph,delta_class:$dc,head:$h}}' >> "$rn_tmp/route-ledger.jsonl"
}
rn_n=0; rn_RID=; rn_newrid() { rn_n=$((rn_n + 1)); rn_RID="$(printf 'cd%010x' "$rn_n")"; }
rn_t=0
rn_t3v() {
    local qid=$1 ans=$2 head=$3 route=$4 name=$5 tid jd ev
    rn_t=$((rn_t + 1)); tid="rnt$rn_t"
    printf '{"thread":{"threadId":"%s","providerInstanceId":"claudeAgent","model":"claude-opus-5-5","options":[{"id":"reasoningEffort","value":"high"}],"createdBy":"agent"},"error":null}\n' "$tid" > "$rn_tmp/t3/$tid.json"
    rn_x bash "$rn_real/scripts/handover/launch-record.sh" "rnl-$tid" bare claude-t3 judge "t3:$tid" claude-opus-5-5 "$route" high --provider claudeAgent --head "$head" --branch feat/cn-demo --pr 77 >/dev/null || return 1
    jd="$(rn_x bash "$rn_real/scripts/judge-dir.sh" --t3 "$tid")" || return 1
    ev="$jd/ev-$rn_t.md"
    if [ "$ans" = NO-GO ]; then printf 'class: other\nclass-reason: test veto\n\nchecked diff at %s\n' "$head" > "$ev"; else printf 'checked diff at %s\n' "$head" > "$ev"; fi
    rn_x bash "$rn_real/scripts/handover/chief-kit/write-verdict.sh" "$qid" "$ans" "$head" --pr 77 --branch feat/cn-demo --evidence-file "$ev" \
        --model claude-opus-5-5 --effort high --provider claudeAgent --thread-id "$tid" --route-id "$route" --judge "$name" >/dev/null || return 1
}
rn_resign() {
    local dst="$rn_HR/$rn_SC/verdicts/$2/$3.md" mac
    mkdir -p "${dst%/*}"
    sed '$d' "$1" > "$rn_tmp/rs.tmp"
    if [ -n "${4:-}" ]; then sed -E "$4" "$rn_tmp/rs.tmp" > "$rn_tmp/rs.tmp2" && mv "$rn_tmp/rs.tmp2" "$rn_tmp/rs.tmp"; fi
    # shellcheck disable=SC2016  # the bash -c body is single-quoted on purpose; its own shell expands it
    mac="$(rn_x bash -c '. "$1"; . "${1%/*}/handover-path.sh"; go_verdict_mac "$2" "$3" "$4"' _ "$rn_own/scripts/lib/go-gate.sh" "$rn_SC" "$2" "$3" < "$rn_tmp/rs.tmp")" || return 1
    { cat "$rn_tmp/rs.tmp"; printf 'mac: %s\n' "$mac"; } > "$dst"
}
rn_noop() {
    local jd; jd="$(rn_x bash "$rn_real/scripts/judge-dir.sh" 77 p)" || return 1
    printf 'no-op over %s\n' "$3" > "$jd/ev.md"
    rn_x bash "$rn_real/scripts/handover/chief-kit/write-verdict.sh" "$1" GO "$2" --pr 77 --delta-noop "$3" --evidence-file "$jd/ev.md" --model claude-opus-5-5 --effort high >/dev/null
}
rn_check4() {
    local PR=77 SHA="$1" NWO=acme/himmel
    RUN_CWD="$rn_repo" RUN_SCRIPT="$rn_own/scripts/handover/chief-kit/ready-check.sh" READY_CHECK_ANCHOR="$rn_own" RUN_HOME="$rn_tmp/home" \
        RUN_HIMMEL_REPO="$rn_repo" RUN_LAUNCH_CACHE="$rn_tmp/cache" STUB_HEAD="$1" STUB_PR_BRANCH=feat/cn-demo \
        GIT_ALLOW_PROTOCOL=file CR_LEDGER="$rn_led" HANDOVER_DIR="$rn_tmp/handover" USER_SLUG=tuser HIMMEL_ROUTE_LEDGER="$rn_tmp/route-ledger.jsonl" T3_SEND_BIN="$rn_tmp/bin/t3" T3_FIXTURE_DIR="$rn_tmp/t3" \
        run 2>&1 | grep -E -A1 '^\[(PASS|FAIL)\] 4\.' || true
    git -C "$rn_repo" update-ref refs/remotes/origin/main "$rn_base"
}
rn_row() {
    jq -nc --arg h "$1" --arg s "$2" --arg d "$3" --arg rn "$4" --arg rd "$5" --arg rh "$6" \
        '{kind:"judge-go",cross_family:true,ts:"2026-01-01T00:00:00Z",repo:"acme/himmel",pr:77,branch:"feat/cn-demo",head:$h,status:"ok",source:("judge:rn1/" + $s),source_sha256:$d,delta:"no-op",root_head:$rh,root_source:("judge:rn1/" + $rn),root_source_sha256:$rd,manifest_sha256:("0" * 64)}'
}
rn_newrid; rn_ask "$rn_RID" deep first trust "$rn_J"
rn_t3v rn1 GO "$rn_J" "$rn_RID" root || { echo "FAIL - RC.N fixture: root"; exit 1; }
rn_nq1="$rn_HR/$rn_SC/verdicts/rn1"
rn_noop rn1 "$rn_H1" "$rn_J" || { echo "FAIL - RC.N fixture: no-op"; exit 1; }
rn_nfile="$rn_nq1/delta-noop-$rn_H1.md"
[ -f "$rn_nfile" ] || { echo "FAIL - RC.N fixture: the no-op record is missing"; exit 1; }
rn_proof="$(rn_gg go_cf_noop_root "$rn_HR" rn1 77 feat/cn-demo "$rn_repo" "$rn_H1" "$rn_own")" || { echo "FAIL - RC.N fixture: proof"; exit 1; }
read -r _ rn_p_n rn_p_rn rn_p_rs rn_p_rh _ <<< "$rn_proof"
rn_good_row="$(rn_row "$rn_H1" "delta-noop-$rn_H1" "$rn_p_n" "$rn_p_rn" "$rn_p_rs" "$rn_p_rh")"

rn_setled "$rn_good_row"
rn_out="$(rn_check4 "$rn_H1")"
contains "RC.N1 a valid no-op row passes check 4" "$rn_out" "[PASS] 4."

cp "$rn_nfile" "$rn_tmp/noop.orig"
rn_resign "$rn_nfile" rn1 "delta-noop-$rn_H1" 's/^written-at: .*/written-at: 2026-01-02T00:00:00Z/'
rn_out="$(rn_check4 "$rn_H1")"
contains "RC.N2 a no-op record changed after the row was written fails check 4" "$rn_out" "[FAIL] 4."
contains "RC.N2 names the digest" "$rn_out" "no-op digest differs"
cp "$rn_tmp/noop.orig" "$rn_nfile"

rn_resign "$rn_nfile" rn1 "delta-noop-$rn_HT" "s/for head \`$rn_H1\`/for head \`$rn_HT\`/"
rn_ht_digest="$(rn_gg go_record_sha256 < "$rn_nq1/delta-noop-$rn_HT.md")"
rn_setled "$(rn_row "$rn_HT" "delta-noop-$rn_HT" "$rn_ht_digest" "$rn_p_rn" "$rn_p_rs" "$rn_p_rh")"
rn_out="$(rn_check4 "$rn_HT")"
contains "RC.N3 a trust file in root..H fails check 4" "$rn_out" "[FAIL] 4."
contains "RC.N3 names the carry's trust reason" "$rn_out" "classifies trust"

for rn_tamper in "name:other-root:$rn_p_rs:$rn_p_rh" "digest:$rn_p_rn:$(printf '0%.0s' $(seq 1 64)):$rn_p_rh" "head:$rn_p_rn:$rn_p_rs:$rn_H1"; do
    IFS=: read -r rn_lbl rn_tn rn_td rn_th <<< "$rn_tamper"
    rn_setled "$(rn_row "$rn_H1" "delta-noop-$rn_H1" "$rn_p_n" "$rn_tn" "$rn_td" "$rn_th")"
    rn_out="$(rn_check4 "$rn_H1")"
    contains "RC.N4 a differing root $rn_lbl fails check 4" "$rn_out" "[FAIL] 4."
    contains "RC.N4 a differing root $rn_lbl names the binding" "$rn_out" "root binding differs"
done

rn_setled
rn_rr_out="$(RN_SHA="$rn_H1" rn_x bash "$rn_own/scripts/cr/review-round.sh" judge-go --cross-family --pr 77 --branch feat/cn-demo --head "$rn_H1" --verdict "$rn_nfile" 2>&1)"; rn_rr_rc=$?
check "RC.N5 the real review-round admits the no-op chain (rc 0: $rn_rr_out)" "$rn_rr_rc" "0"
rn_out="$(rn_check4 "$rn_H1")"
contains "RC.N5 the real ready-check consumes the row review-round wrote" "$rn_out" "[PASS] 4."

rn_newrid; rn_ask "$rn_RID" deep first trust "$rn_H1"
rn_t3v rn6 NO-GO "$rn_H1" "$rn_RID" veto || { echo "FAIL - RC.N fixture: NO-GO"; exit 1; }
rn_out="$(rn_check4 "$rn_H1")"
contains "RC.N6 a NO-GO written after the row fails check 4" "$rn_out" "[FAIL] 4."
contains "RC.N6 names the NO-GO" "$rn_out" "NO-GO"
[ "$fails" -eq "$rn_f0" ]
) || fails=$((fails + 1))


reset_stubs
oo_mir="$tmp/optout-mirror"
mkdir -p "$oo_mir" "$tmp/optout-bin"
cat > "$tmp/optout-bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in "api repos/"*"/issues/"*"/comments"*) echo '[]'; exit 0 ;; esac
exec "$OO_NEXT" "$@"
STUB
chmod +x "$tmp/optout-bin/gh"
oo_next="$(command -v gh)"
oo_row() {
    printf '## Proof\n\n%s\n' "$1" > "$oo_mir/$KP-100.md"
    PATH="$tmp/optout-bin:$PATH" OO_NEXT="$oo_next" RUN_JIRA_MIRROR="$oo_mir" run 2>&1 | grep -F ' 25. ' || true
}
oo_fail="[FAIL] 25. evidence: FAIL no trusted before/after evidence for head "
contains "25 opt-out: a unit-tests-only line is refused and named" \
    "$(oo_row 'Evidence: none - unit tests are full proof')" "(opt-out refused, $KP-100: no class and paths scope"
check "25 opt-out: a scope covering the PR passes" \
    "$(oo_row 'Evidence: none (class: macos; paths: scripts/x/run.sh) - macOS-only keychain path')" \
    "[PASS] 25. evidence: not required (opt-out: macOS-only keychain path)"
oo_out="$(oo_row 'Evidence: none (class: macos; paths: scripts/earlier/) - macOS-only keychain path')"
contains "25 opt-out: a slice scoped elsewhere does not exempt this PR" "$oo_out" "$oo_fail"
contains "25 opt-out: and the row names the uncovered path" \
    "$oo_out" "(opt-out refused, $KP-100: no scope covers scripts/x/run.sh)"
oo_two="$(oo_row "Evidence: none - unit tests are full proof"$'\n'"Evidence: none (class: macos; paths: scripts/earlier/) - macOS-only keychain path")"
contains "25 opt-out: the row keeps the first refusal note" "$oo_two" "no class and paths scope"
contains "25 opt-out: and the second one" "$oo_two" "; no scope covers scripts/x/run.sh)"

reset_stubs
sf_home="$tmp/sf-home"; sf_keys="$tmp/sf-keys"
mkdir -p "$sf_home/.himmel" "$sf_keys" || exit 1
printf '{"policy":{"CR_SINGLE_FAMILY":"claude"}}\n' > "$sf_home/.himmel/config.json" || exit 1
HOME="$sf_home" CR_FLOOR_KEY_DIR="$sf_keys" node "$HERE/../../cr/claude-floor.mjs" init-key >/dev/null || exit 1
sf_head=$(git -C "$REPO" rev-parse --verify HEAD) || exit 1
sf_base=$(git -C "$REPO" rev-parse --verify refs/remotes/origin/main) || exit 1
sf_hash=$(git -C "$REPO" diff --no-color --no-ext-diff "$sf_base...$sf_head" | git -C "$REPO" hash-object --stdin) || exit 1
sf_art="$REPO/.git/cr-floor/$sf_head.json"
mkdir -p "$REPO/.git/cr-floor" || exit 1
printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"00000000-0000-4000-8000-000000000001","dispatch_id":"00000000-0000-4000-8000-0000000000d1","model":"claude-floor","family":"claude","same_model":true,"context_free":true,"findings":[]}\n' \
    "$sf_head" "$sf_base" "$sf_hash" > "$sf_art" || exit 1
printf '{"id":"00000000-0000-4000-8000-0000000000d1","status":"completed","outcome":{"is_error":false,"session_id":"00000000-0000-4000-8000-000000000001"}}\n' > "$tmp/sf-row.json" || exit 1
HOME="$sf_home" CR_FLOOR_KEY_DIR="$sf_keys" node "$HERE/../../cr/claude-floor.mjs" sign "$sf_art" "$tmp/sf-row.json" > "$sf_art.signed" && mv "$sf_art.signed" "$sf_art" || exit 1
export CR_FLOOR_KEY_DIR="$sf_keys" HIMMEL_POLICY_FOLLOWS_HOME=1
RUN_HOME="$sf_home"
: > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "declared claude floor, signed artifact but no ledger avail row: exit 1" "$rc" "1"
contains "declared claude floor, signed artifact but no ledger avail row: check 4 fails closed" "$out" "[FAIL] 4. CR ledger: no critic avail"
printf '{"kind":"avail","branch":"b","head":"%s","model":"claude-floor","status":"ok"}\n{"kind":"avail","branch":"b","head":"%s","model":"claude-floor","status":"unavailable","reason":"record-failed"}\n' "$sf_head" "$sf_head" > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "declared claude floor, signed artifact but record-failed after ok: exit 1" "$rc" "1"
contains "declared claude floor, signed artifact but record-failed after ok: check 4 fails closed" "$out" "[FAIL] 4. CR ledger: no critic avail"
printf '{"kind":"avail","branch":"b","head":"%s","model":"claude-floor","status":"ok"}\n' "$sf_head" > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "declared claude floor, signed artifact: exit 0" "$rc" "0"
contains "declared claude floor, signed artifact: check 4 passes on the declared floor" "$out" "[PASS] 4. CR ledger: signed claude floor review for $sf_head ON THE DECLARED SINGLE-FAMILY FLOOR"
rm -f "$sf_art"
rc=0; out="$(run)" || rc=$?
check "declared claude floor, no artifact: exit 1" "$rc" "1"
contains "declared claude floor, no artifact: check 4 fails closed" "$out" "[FAIL] 4. CR ledger: no critic avail"
unset CR_FLOOR_KEY_DIR HIMMEL_POLICY_FOLLOWS_HOME RUN_HOME
seed_ledger_ok

reset_stubs
rs_home="$tmp/rs-home"; rs_mk="$tmp/rs-mac-keys"; rs_ok="$tmp/rs-ov-keys"; rs_mac="$tmp/rs-mac"
mkdir -p "$rs_home/.himmel" "$rs_mac" || exit 1
FL="$HERE/../../cr/claude-floor.mjs"; LAR="$HERE/../../cr/ledger-append.sh"
export HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_TEST_FIXTURE=1
rs_st() { printf '{"station":{"id":"%s"},"policy":{%s}}\n' "$1" "${2:-}" > "$rs_home/.himmel/config.json"; }
rs_st overlord
HOME="$rs_home" CR_FLOOR_KEY_DIR="$rs_ok" node "$FL" init-key >/dev/null || exit 1
rs_st mac-mini; HOME="$rs_home" CR_FLOOR_KEY_DIR="$rs_mk" node "$FL" init-key >/dev/null || exit 1
rs_st overlord
mkdir -p "$rs_ok/trusted"; cp "$rs_mk/signing.pub" "$rs_ok/trusted/mac-mini.pub"
export CR_FLOOR_KEY_DIR="$rs_ok"
RUN_HOME="$rs_home"
rs_git="$REPO/.git"
rs_clear() { rm -rf "$rs_git/cr-station" "$rs_git/cr-station.readers" "$rs_git/cr-station.import.lock" "$rs_git/cr-floor" "$rs_mac"; mkdir -p "$rs_mac"; : > "$LEDGER"; }
rs_row() { printf '{"kind":"avail","branch":"%s","head":"%s","model":"%s","status":"ok"%s}\n' "$1" "$2" "$3" "${4:+,\"station_id\":\"$4\"}"; }
rs_export() {
    rs_st mac-mini
    HOME="$rs_home" CR_FLOOR_KEY_DIR="$rs_mk" node "$FL" bundle-export "$1" "$2" "$rs_mac/cr-critic-scores.jsonl" "$rs_mac/$3" 2>/dev/null || { echo "FAIL - export $3"; fails=$((fails+1)); }
    rs_st overlord
}
rs_import() { (cd "$REPO" && HOME="$rs_home" CR_LEDGER="$LEDGER" bash "$LAR" station-import --bundle "$rs_mac/$1" >"$tmp/rs-imp.out" 2>&1); }
rs_key() { jq -r .stamp.key_id "$rs_mac/$1"; }
BR=feat/"$kp"-100-thing

rs_clear; { rs_row "$BR" "$SHA" codex overlord; rs_row "$BR" deadbeefdeadbeefdeadbeefdeadbeefdeadbeef glm mac-mini; } > "$LEDGER"
rc=0; out="$(run)" || rc=$?
check "uncovered branch-only foreign row: exit 1" "$rc" "1"
contains "uncovered foreign row: check 4 names the station and cause" "$out" "mac-mini: 1 row(s), no stored bundle"
notcontains "uncovered foreign row: no item-4 PASS" "$out" "[PASS] 4."
contains "uncovered foreign row: item 5 still prints" "$out" "] 5."

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
rs_row "$BR" "$SHA" glm mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" a.bundle; rs_import a.bundle || { echo "FAIL - import a: $(cat "$tmp/rs-imp.out")"; fails=$((fails+1)); }
rc=0; out="$(run)" || rc=$?
check "covered plain rows: exit 0" "$rc" "0"
contains "covered plain rows: both stations named" "$out" "[PASS] 4. CR ledger: 2 row(s) for $SHA with status=ok; stations: overlord 1, mac-mini 1 (imported bundle, key $(rs_key a.bundle))"
echo '{"kind":"avail","branch":"x","head":"'"$SHA"'","model":"q","status":"ok","station_id":"mac-mini"}' >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "a hand-appended foreign row is cause 4" "$out" "not in any verified bundle"

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
rs_row "$BR" "$SHA" glm mac-mini >> "$LEDGER"
mv "$rs_ok/trusted/mac-mini.pub" "$tmp/rs-pub"
rc=0; out="$(run)" || rc=$?
contains "no trust file is cause 1" "$out" "mac-mini: 1 row(s), no trust file"
mv "$tmp/rs-pub" "$rs_ok/trusted/mac-mini.pub"
rs_row "$BR" "$SHA" glm Bad_ID > "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "invalid station_id fails" "$out" "1 row(s) with an invalid station_id"

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
mkdir -p "$rs_git/cr-station.import.lock"
rc=0; out="$(run)" || rc=$?
contains "import lock held: check 4 fails in progress" "$out" "[FAIL] 4. CR ledger: a station import is in progress"
contains "import lock held: names the recovery" "$out" "rmdir that directory"
notcontains "import lock held: no PASS 4" "$out" "[PASS] 4."
contains "import lock held: item 5 still prints" "$out" "] 5."
rmdir "$rs_git/cr-station.import.lock"; mkdir -p "$rs_git/cr-station"; echo '{"digest":"abcdef0123456789","phase":"publish"}' > "$rs_git/cr-station/.pending.json"
rc=0; out="$(run)" || rc=$?
contains "pending import: check 4 fails pending" "$out" "[FAIL] 4. CR ledger: a station import of bundle abcdef01 is pending; rerun bundle-import with it"
rm -rf "$rs_git/cr-station"
rc=0; out="$(run)" || rc=$?
contains "after the journal is gone item 4 passes" "$out" "; stations: overlord 1"
check "no reader marker is left" "$(find "$rs_git/cr-station.readers" -type f | wc -l | tr -d ' ')" "0"
rs_row "$BR" "$SHA" codex > "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "a legacy row is local" "$out" "[PASS] 4. CR ledger: 1 row(s) for $SHA with status=ok; stations: local 1"

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"; rs_row "$BR" "$SHA" glm mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" p.bundle
mkfifo "$tmp/rs-go" "$tmp/rs-out"
exec 8<>"$tmp/rs-go"
( READY_CHECK_DEADLINE=0 RC_ITEM4_PAUSE=1 run <&8 > "$tmp/rs-out" 2>&1 ) &
rs_bg=$!
exec 7< "$tmp/rs-out"
while IFS= read -r rs_line <&7; do [ "$rs_line" != item4-paused ] || break; done
rs_import p.bundle; check "a paused item 4 blocks the import" "$?" "2"
contains "a paused item 4 names the reason" "$(cat "$tmp/rs-imp.out")" "item-4 evaluation in progress"
echo go >&8
rs_rest="$(cat <&7)"; exec 7<&-; wait "$rs_bg"
contains "the paused run printed its verdict" "$rs_rest" "[PASS] 4."
check "its marker is gone" "$(find "$rs_git/cr-station.readers" -type f | wc -l | tr -d ' ')" "0"
rs_import p.bundle; check "and the import then succeeds" "$?" "0"

rs_clear
rs_anc=1111111111111111111111111111111111111111
rs_carry() { printf '{"kind":"avail","branch":"%s","head":"%s","model":"claude","status":"ok","detail":"trivial-descendant of reviewed head %s (carried by clear-cr-marker)"%s}\n' "$BR" "$SHA" "$1" "${2:+,\"station_id\":\"$2\"}"; }
for pair in ":" "overlord:overlord" "overlord:"; do
    { rs_row "$BR" "$rs_anc" codex "${pair#*:}"; rs_carry "$rs_anc" "${pair%:*}"; } > "$LEDGER"
    rc=0; out="$(run)" || rc=$?
    contains "trivial descendant ($pair) passes and names the local station" "$out" "; stations: overlord (via reviewed ancestor 11111111)"
done
{ rs_row b "$rs_anc" codex mac-mini; rs_carry "$rs_anc" overlord; } > "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "a foreign ancestor review is not counted" "$out" "[FAIL] 4."
rs_anc2=2222222222222222222222222222222222222222
{ rs_row b "$rs_anc2" codex overlord; rs_carry "$rs_anc" overlord; rs_carry "$rs_anc2" overlord; } > "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "two carries, one reviewed: count 1 and its prefix" "$out" "1 row(s) for $SHA with status=ok; stations: overlord (via reviewed ancestor 22222222)"

rs_clear
rs_art() {
    local base diff
    base=$(git -C "$REPO" rev-parse refs/remotes/origin/main); diff=$(git -C "$REPO" diff --no-color --no-ext-diff "$base...$SHA" | git -C "$REPO" hash-object --stdin)
    printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"s","dispatch_id":"d","model":"claude-floor","family":"claude","findings":[]}\n' "$SHA" "$base" "$diff" > "$tmp/rs-a.json"
    printf '{"id":"d","status":"completed","outcome":{"is_error":false,"session_id":"s"}}\n' > "$tmp/rs-r.json"
    HOME="$rs_home" CR_FLOOR_KEY_DIR="$1" node "$FL" sign "$tmp/rs-a.json" "$tmp/rs-r.json"
}
mkdir -p "$rs_mac/cr-floor"
rs_st mac-mini; rs_art "$rs_mk" > "$rs_mac/cr-floor/$SHA.json"
rs_row "$BR" "$SHA" claude-floor mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" f.bundle
rs_import f.bundle || { echo "FAIL - import f: $(cat "$tmp/rs-imp.out")"; fails=$((fails+1)); }
rs_st overlord '"CR_SINGLE_FAMILY":"claude"'
rc=0; out="$(run)" || rc=$?
contains "imported declared floor names station and key" "$out" "ON THE DECLARED SINGLE-FAMILY FLOOR (same-model, NOT cross-model); floor: mac-mini (imported bundle, key $(rs_key f.bundle))"
rs_art "$rs_ok" > "$tmp/rs-swap.json"
rc=0; out="$(RC_FLOOR_SWAP="$tmp/rs-swap.json" run)" || rc=$?
contains "a swapped live artifact does not change the label" "$out" "; floor: mac-mini (imported bundle"
rs_art "$rs_ok" > "$rs_git/cr-floor/$SHA.json"; rs_row "$BR" "$SHA" claude-floor overlord > "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "a local declared floor names this station" "$out" "; floor: overlord"

rs_st overlord
rs_mrow() { printf '{"kind":"avail","branch":"%s","head":"%s","model":"%s","status":"%s","reason":"%s","station_id":"%s"}\n' "$BR" "$SHA" "$1" "$2" "$3" "$4"; }
rs_exhausted() { rs_mrow claude-floor ok "" "$1"; rs_mrow codex unavailable quota-long "$1"; rs_mrow gemini-api unavailable quota-5h "$1"; }

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
rs_mrow glm unavailable quota-long mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_row "$BR" "$SHA" glm mac-mini >> "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" m.bundle; rs_import m.bundle
rc=0; out="$(run)" || rc=$?
contains "a non-qualifying covered row is not counted" "$out" "2 row(s) for $SHA with status=ok; stations: overlord 1, mac-mini 1 (imported bundle, key $(rs_key m.bundle))"
rs_store=$(find "$rs_git/cr-station" -name '*.json' ! -name '.*' | head -n 1)
cp "$rs_store" "$tmp/rs-store.keep"; sed 's/quota-long/quota-lonX/' "$tmp/rs-store.keep" > "$rs_store"
rc=0; out="$(run)" || rc=$?
contains "an edited stored bundle is cause 3" "$out" "stored bundle refused"
cp "$tmp/rs-store.keep" "$rs_store"; sed 's/quota-long/quota-lonX/' "$LEDGER" > "$tmp/rs-led"; cp "$tmp/rs-led" "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "a ledger line edited after import is cause 4" "$out" "not in any verified bundle"
rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
printf '{"kind":"judge-go","branch":"%s","head":"%s","status":"ok","station_id":"mac-mini"}\n' "$BR" "$SHA" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "a foreign judge-go row is cause 4" "$out" "mac-mini: 1 row(s), not in any verified bundle"
if [ "$(id -u)" != 0 ]; then
    mkdir -p "$rs_git/cr-station"; chmod 000 "$rs_git/cr-station"
    rc=0; out="$(run)" || rc=$?
    chmod 700 "$rs_git/cr-station"
    contains "an unreadable store cannot be judged" "$out" "cannot be judged"
    notcontains "an unreadable store gives no PASS 4" "$out" "[PASS] 4."
fi

rs_other() { printf '{"kind":"avail","branch":"zz","head":"%s","model":"glm","status":"ok","station_id":"mac-mini"%s}\n' "$1" "${2:-}"; }
for scope in target prefix; do
    rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
    if [ "$scope" = target ]; then rs_other deadbeefdeadbeefdeadbeefdeadbeefdeadbeef ",\"target_head\":\"$SHA\"" > "$rs_mac/cr-critic-scores.jsonl"
    else rs_other "${SHA:0:7}" > "$rs_mac/cr-critic-scores.jsonl"; fi
    cat "$rs_mac/cr-critic-scores.jsonl" >> "$LEDGER"
    rc=0; out="$(run)" || rc=$?
    contains "$scope-only foreign row: uncovered" "$out" "mac-mini: 1 row(s), no stored bundle"
    notcontains "$scope-only foreign row: no PASS 4" "$out" "[PASS] 4."
    contains "$scope-only foreign row: item 5 prints" "$out" "] 5."
    rs_export "$SHA" "$BR" s.bundle; rs_import s.bundle
    rc=0; out="$(run)" || rc=$?
    contains "$scope-only foreign row covered: not a passing row" "$out" "1 row(s) for $SHA with status=ok; stations: overlord 1"
done
rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"; rs_other "${SHA:0:6}" >> "$LEDGER"
rc=0; out="$(run)" || rc=$?
contains "a 6-character prefix is out of scope" "$out" "with status=ok; stations: overlord 1"

rs_clear; : > "$LEDGER"
rs_mrow codex unavailable quota-long mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" q.bundle; rs_import q.bundle
rc=0; out="$(run)" || rc=$?
contains "coverage alone is not a pass" "$out" "no critic avail"

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
( run > "$tmp/rs-one" 2>&1 ) & rs_one=$!
( run > "$tmp/rs-two" 2>&1 ) & rs_two=$!
wait "$rs_one"; wait "$rs_two"
contains "first of two runs evaluates" "$(cat "$tmp/rs-one")" "[PASS] 4."
contains "second of two runs evaluates" "$(cat "$tmp/rs-two")" "[PASS] 4."

rs_row "$BR" "$SHA" glm mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" k.bundle
for sig in TERM KILL; do
    rm -rf "$rs_git/cr-station"; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
    rm -f "$tmp/rs-out"; mkfifo "$tmp/rs-out"
    ( READY_CHECK_DEADLINE=0 RC_ITEM4_PAUSE=1 run <&8 > "$tmp/rs-out" 2>&1 ) &
    rs_bg=$!
    exec 7< "$tmp/rs-out"
    while IFS= read -r rs_line <&7; do [ "$rs_line" != item4-paused ] || break; done
    for m in "$rs_git"/cr-station.readers/*; do kill -"$sig" "${m##*/}"; done
    cat <&7 >/dev/null; exec 7<&-; wait "$rs_bg"
    rs_left=$(find "$rs_git/cr-station.readers" -type f | wc -l | tr -d ' ')
    if [ "$sig" = TERM ]; then check "SIGTERM leaves no marker" "$rs_left" "0"; else check "SIGKILL leaves a stale marker" "$rs_left" "1"; fi
    rs_import k.bundle; check "after SIG$sig the import succeeds" "$?" "0"
done

rs_fb() { HANDOVER_DIR="$cf_hd" USER_SLUG=tester run; }
rs_fallback='"CR_FLOOR_FALLBACK":"claude-only"'
rs_clear; rs_st overlord "$rs_fallback"; rs_exhausted overlord > "$LEDGER"
mkdir -p "$rs_git/cr-floor"; rs_art "$rs_ok" > "$rs_git/cr-floor/$SHA.json"
rc=0; out="$(rs_fb)" || rc=$?
contains "local floor fallback names this station" "$out" "(ON THE SAME-MODEL FLOOR"
contains "local floor fallback suffix" "$out" "; floor: overlord"
node -e '
  const fs = require("fs"), c = require("crypto");
  const a = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  const priv = c.createPrivateKey(fs.readFileSync(process.argv[2] + "/signing.key"));
  const h = c.createHash("sha256").update(JSON.stringify(a.findings)).digest("hex");
  const body = Buffer.from(JSON.stringify(["cr-floor-stamp/v2", a.schema, a.head, a.base, a.diff_hash, a.session_id, a.dispatch_id, a.model, a.family, h]));
  const id = c.createHash("sha256").update(c.createPublicKey(priv).export({ type: "spki", format: "der" })).digest("hex").slice(0, 16);
  a.stamp = { alg: "ed25519", key_id: id, sig: c.sign(null, body, priv).toString("base64") };
  fs.writeFileSync(process.argv[1], JSON.stringify(a) + "\n");' "$rs_git/cr-floor/$SHA.json" "$rs_ok"
rc=0; out="$(rs_fb)" || rc=$?
contains "legacy floor fallback suffix" "$out" "; floor: local (legacy stamp, local key "

rs_clear; : > "$LEDGER"; mkdir -p "$rs_mac/cr-floor"
rs_st mac-mini; rs_art "$rs_mk" > "$rs_mac/cr-floor/$SHA.json"
rs_exhausted mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" ff.bundle; rs_import ff.bundle
rs_st overlord "$rs_fallback"
rc=0; out="$(rs_fb)" || rc=$?
contains "imported floor fallback suffix" "$out" "; floor: mac-mini (imported bundle, key $(rs_key ff.bundle))"
rs_art "$rs_ok" > "$tmp/rs-swap.json"
rc=0; out="$(RC_FLOOR_SWAP="$tmp/rs-swap.json" rs_fb)" || rc=$?
contains "fallback path: a swapped artifact does not change the label" "$out" "; floor: mac-mini (imported bundle"
rs_st overlord '"CR_FLOOR_FALLBACK":""'
rc=0; out="$(rs_fb)" || rc=$?
contains "covered fallback with the policy off fails" "$out" "[FAIL] 4."

rs_cut_bundle() {
    rs_clear; : > "$LEDGER"; mkdir -p "$rs_mac/cr-floor"
    rs_st mac-mini; rs_art "$rs_mk" > "$rs_mac/cr-floor/$SHA.json"
    { rs_mrow claude-floor ok "" mac-mini; rs_mrow claude-floor unavailable record-failed mac-mini; } > "$rs_mac/cr-critic-scores.jsonl"
    rs_export "$SHA" "$BR" c.bundle
}
rs_fault() { HIMMEL_TEST_FIXTURE=1 CR_IMPORT_FAULT="$1" rs_import c.bundle; }
rs_declared() {
    rs_st overlord '"CR_SINGLE_FAMILY":"claude"'
    rc=0; out="$(run)" || rc=$?
}
rs_cut_bundle
rs_first=$(jq -r '.rows[0]' "$rs_mac/c.bundle")
rs_fault "append:$(( ${#rs_first} + 1 ))"; check "a row-boundary cut exits 6" "$?" "6"
rs_declared
contains "cut import: item 4 is pending" "$out" "is pending; rerun bundle-import with it"
notcontains "cut import: no PASS 4" "$out" "[PASS] 4."
rs_fault "append:0"; check "a recovery cut again exits 6" "$?" "6"
rs_declared
contains "cut recovery: still pending" "$out" "is pending"
rs_import c.bundle; check "full recovery exits 0" "$?" "0"
rs_declared
notcontains "recovered cancellation: no PASS 4" "$out" "[PASS] 4."
for f in bundle journal-append; do
    rs_cut_bundle
    rs_fault "$f"; check "$f fault exits 5" "$?" "5"
    rs_declared
    contains "$f fault: item 4 is pending" "$out" "is pending; rerun bundle-import with it"
    rs_import c.bundle; check "$f rerun exits 0" "$?" "0"
    rs_declared
    notcontains "$f recovered cancellation: no PASS 4" "$out" "[PASS] 4."
done

rs_clear; rs_st overlord "$rs_fallback"
rs_old=3333333333333333333333333333333333333333
{ printf '{"kind":"finding","branch":"X","head":"%s","model":"codex","finding_id":"mv-9","severity":"imp","verdict":"agreed","station_id":"mac-mini"}\n' "$rs_old"
  printf '{"kind":"amend","branch":"X","target_head":"%s","finding_id":"mv-9","set":{"head":"%s"},"station_id":"mac-mini"}\n' "$rs_old" "$SHA"; } > "$tmp/rs-moved"
cp "$tmp/rs-moved" "$LEDGER"
rc=0; out="$(rs_fb)" || rc=$?
contains "moved finding with no bundle: coverage fails" "$out" "mac-mini: 2 row(s), no stored bundle"
: > "$LEDGER"; mkdir -p "$rs_mac/cr-floor"
rs_st mac-mini; rs_art "$rs_mk" > "$rs_mac/cr-floor/$SHA.json"
{ rs_exhausted mac-mini; cat "$tmp/rs-moved"; } > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" mv.bundle; rs_import mv.bundle
rs_st overlord "$rs_fallback"
rc=0; out="$(rs_fb)" || rc=$?
contains "imported moved finding blocks the fallback" "$out" "[FAIL] 4."
contains "and is named" "$out" "mv-9"

rs_clear; mkdir -p "$cf_sup_go" "$rs_home/.config"
cp "$tmp/cf-ordinary.md" "$cf_sup_go/judge.md"; cp -R "$cf_home/.config/himmel" "$rs_home/.config/"
cf_ledger_admit "$PR" acme/repo judge:q1/judge
rs_st overlord
rs_row "$BR" "$SHA" codex mac-mini > "$rs_mac/cr-critic-scores.jsonl"
rs_export "$SHA" "$BR" j.bundle; rs_import j.bundle
rc=0; out="$(HANDOVER_DIR="$cf_hd" USER_SLUG=tester run)" || rc=$?
contains "plain plus judge: only the plain row is counted" "$out" "1 row(s) for $SHA with status=ok; stations: mac-mini 1 (imported bundle, key $(rs_key j.bundle))"
rm -rf "$cf_sup_go"
rs_clear
unset CR_FLOOR_KEY_DIR HIMMEL_POLICY_FOLLOWS_HOME HIMMEL_TEST_FIXTURE RUN_HOME
seed_ledger_ok

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
