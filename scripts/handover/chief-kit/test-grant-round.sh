#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check(), as in test-write-verdict.sh
# shellcheck disable=SC2012  # ls over fixture dirs whose names the suite chose
# shellcheck disable=SC2031  # root is set once in the main shell; the scope subshell only reads
# scripts/handover/chief-kit/test-grant-round.sh - suite for grant-round.sh
# the chief's own one-round grant on a persisted judge record:
#   1. no record for the qid refuses; a record for another head refuses; a
#      hand-written (unsigned) record refuses; a record naming another PR or
#      branch refuses - each leaves the counter and the consumption file alone
#   2. a worker caller (HIMMEL_CONSOLE_LEG) and a relay caller refuse, even with a
#      valid record
#   3. a PR whose live head is not NEW_HEAD, a fork PR and a closed PR refuse
#   4. a branch that has not reached the cap (round < 3) or has no .head
#      refuses, and does not consume the qid
#   5. a valid record grants exactly one round: .round drops to 2, the qid is
#      recorded in <branch>.verdicts (the file review-round.sh scans), the old
#      counter is backed up, and one audit line is written
#   6. the same qid a second time refuses and changes nothing
#   7. the round-4 policy: a judge GO record buys a round only while
#      the previous head (.head) has a standing Critical or Important critic
#      finding; a clean, suggestions-only, deferred or disproved head refuses (16);
#      a judge NO-GO record or a record named `operator` (the recorded operator
#      ruling) grants whatever the ledger says
#
# Hermetic: a temp git repo holds the review-round state, a stub gh answers the
# PR lookup, a scratch HANDOVER_DIR and HOME hold the verdict records and key.
# Platform guard: POSIX bash 3.2+.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/grant-round.sh"
WRITER="$HERE/write-verdict.sh"
REPO="$(cd "$HERE/../../.." && pwd)"
SHA_A=0123456789abcdef0123456789abcdef01234567
SHA_B=89abcdef0123456789abcdef0123456789abcdef
BRANCH=feat/x-grant

tmp="$(mktemp -d "${TMPDIR:-/tmp}/grant-round-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
scratch="/tmp/claude-$(id -u)"
[ -d "$scratch" ] || mkdir -m 700 "$scratch" || { echo "FAIL: cannot create $scratch" >&2; exit 1; }
evd="$(mktemp -d "$scratch/grant-round-test.XXXXXX")" || { echo "FAIL: mktemp -d in $scratch failed" >&2; rm -rf "$tmp"; exit 1; }
trap 'rm -rf "$tmp" "$evd"' EXIT
tmp="$(cd "$tmp" && pwd -P)"
. "$REPO/scripts/lib/fixture-tempdir.sh" && fixture_nonprimary_tree "$REPO" "$tmp/np" || { echo "FAIL: non-primary copy" >&2; exit 1; }
SCRIPT="$tmp/np/scripts/handover/chief-kit/grant-round.sh"
export HIMMEL_CEILINGS_LEDGER="$tmp/no-ceilings-ledger.tsv"
case "${HIMMEL_CEILINGS_LEDGER:-}" in "$tmp"/*) ;; *) echo "FAIL: the ceilings ledger is not pinned inside the temp dir"; exit 1 ;; esac
root="$tmp/root"
mkdir -p "$root" "$tmp/home/.config/himmel" || exit 1
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$tmp/home/.config/himmel/go-hmac.key"
export HOME="$tmp/home" USER_SLUG=tuser
export HIMMEL_VERDICT_MODEL=test-model HIMMEL_VERDICT_EFFORT=high
TTREAD=ghp_READTOKEN0123456789
mkdir -p "$tmp/ttroot" "$tmp/emptyroot" "$tmp/tt" "$tmp/himmelcfg"
printf 'himmel_github_token_vm2=%s\n' "$TTREAD" > "$tmp/ttroot/.env"
: > "$tmp/emptyroot/.env"
ln -s "$HERE/fixtures/gh-two-token-stub.sh" "$tmp/tt/gh"
export GH_READ_ENV_ROOT="$tmp/emptyroot" HIMMEL_SECRETS_KEYRING=off HIMMEL_CONFIG_DIR="$tmp/himmelcfg"
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY
fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)) ;; esac; }

prim="$tmp/prim"
git init -q "$prim" || exit 1
common="$(git -C "$prim" rev-parse --path-format=absolute --git-common-dir)"
state="$common/cr-review-rounds"
mkdir -p "$state" || exit 1

cat > "$tmp/gh" <<'EOF'
#!/usr/bin/env bash
n=0
if [ -n "${GH_ARGS_LOG:-}" ]; then echo "$*" >> "$GH_ARGS_LOG"; fi
if [ "${1:-} ${2:-}" = "pr list" ]; then
    [ -z "${GH_LIST_FAIL:-}" ] || { echo "gh: list failed" >&2; exit 1; }
    ln=0
    if [ -n "${GH_LIST_COUNT:-}" ]; then ln="$(cat "$GH_LIST_COUNT" 2>/dev/null || echo 0)"; ln=$((ln+1)); echo "$ln" > "$GH_LIST_COUNT"; fi  # read-sink-ok: the stub reads its own counter under the suite temp dir
    if [ -n "${GH_LIST_MOVE_REF:-}" ] && [ "$ln" -ge 2 ]; then git -C "$GH_LIST_MOVE_REPO" update-ref "$GH_LIST_MOVE_REF" "$GH_LIST_MOVE_TO"; fi
    if [ -n "${GH_LIST2:-}" ] && [ "$ln" -ge 2 ]; then echo "$GH_LIST2"; else echo "${GH_LIST:-0}"; fi
    exit 0
fi
if [ -n "${GH_COUNT:-}" ]; then n="$(cat "$GH_COUNT" 2>/dev/null || echo 0)"; n=$((n+1)); echo "$n" > "$GH_COUNT"; fi
# A waiter reclaiming a lock while this (in-lock) read stalls: swap the holder record.
if [ -n "${GH_STEAL_OWNER:-}" ] && [ "$n" -ge 2 ]; then printf '{"pid":1,"lane":"thief"}\n' > "$GH_STEAL_OWNER"; fi
if [ -n "${GH_JSON2:-}" ] && [ "$n" -ge 2 ]; then cat "$GH_JSON2"; else cat "$GH_JSON"; fi
EOF
chmod +x "$tmp/gh"
cat > "$tmp/locklib" <<'EOF'
#!/usr/bin/env bash
bash "$REAL_LOCK" "$@"; rc=$?
if [ "$rc" = 0 ] && [ "$1" = acquire-wait ] && [ -f "${OWNERLESS_FLAG:-/nonexistent}" ] && [ "$3" = "$(cat "$OWNERLESS_FLAG")" ]; then
    slug="$(printf '%s' "$3" | sed 's/[^a-zA-Z0-9-]/-/g')"
    rm -f "$COMMON/himmel-cr-review-round/$slug.lock/owner.json"
fi
exit "$rc"
EOF
chmod +x "$tmp/locklib"
export REAL_LOCK="$REPO/scripts/lib/shared-branch-lock.sh"
gh_json() {
    printf '{"headRefName":"%s","headRefOid":"%s","isCrossRepository":%s,"state":"%s"}\n' \
        "$BRANCH" "$1" "${2:-false}" "${3:-OPEN}" > "$tmp/pr.json"
}
export GH_JSON="$tmp/pr.json"

unset HIMMEL_CONSOLE_JUDGE_NOVERDICT
run() { env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_RELAY \
    HANDOVER_DIR="$root" CLAUDE_CODE_SESSION_ID=sess-5058 \
    GRANT_ROUND_GH="$tmp/gh" GRANT_ROUND_PRIMARY="$prim" "$@" bash "$SCRIPT" "${GR_ARGS[@]}"; }

printf 'class: other\nclass-reason: fixture\n\n## Evidence checked\n\n- read the diff\n' > "$evd/ev.md"
wv() {
    env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_RELAY \
        HANDOVER_DIR="$root" CLAUDE_CODE_SESSION_ID=sess-judge \
        bash "$WRITER" "$@"
}
scope=$(
    # shellcheck source=scripts/lib/go-gate.sh
    # shellcheck disable=SC1091
    . "$REPO/scripts/lib/go-gate.sh" && go_verdict_scope "$REPO"
) || { echo "FAIL: cannot resolve the verdict scope"; exit 1; }
vdir="$root/$scope/verdicts"

reset_state() {
    mkdir -p "$state/feat"
    rm -f "$state"/feat/* "$state/grant-round.audit"
    printf '%s\n' "$1" > "$state/$BRANCH.round"
    printf '%s\n' "$SHA_B" > "$state/$BRANCH.head"
}
snap_state() {
    local f
    for f in "$state"/feat/*; do
        case "$f" in *.bak-*) continue ;; esac
        printf '%s=%s\n' "${f##*/}" "$(cat "$f")"
    done
}

gh_json "$SHA_A"
reset_state 3
before="$(snap_state)"

GR_ARGS=(501 "$SHA_A" qnone)
rc=0; out=$(run 2>&1) || rc=$?
check "no record refuses" "$rc" 4
check "no record changes nothing" "$(snap_state)" "$before"

wv qother GO "$SHA_B" --pr 501 --branch "$BRANCH" --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write qother"; fails=$((fails+1)); }
GR_ARGS=(501 "$SHA_A" qother)
rc=0; out=$(run 2>&1) || rc=$?
check "record for another head refuses" "$rc" 4
check "another head changes nothing" "$(snap_state)" "$before"

mkdir -p "$vdir/qhand"
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT qhand - judge\n\nwriter-session: x\nwritten-at: 2026-10-09T00:00:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 501\n' "$SHA_A" > "$vdir/qhand/judge.md"
GR_ARGS=(501 "$SHA_A" qhand)
rc=0; out=$(run 2>&1) || rc=$?
check "unsigned record refuses" "$rc" 4

wv qpr GO "$SHA_A" --pr 777 --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write qpr"; fails=$((fails+1)); }
GR_ARGS=(501 "$SHA_A" qpr)
rc=0; out=$(run 2>&1) || rc=$?
check "record naming another PR refuses" "$rc" 4

wv qbr GO "$SHA_A" --pr 501 --branch other/branch --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write qbr"; fails=$((fails+1)); }
GR_ARGS=(501 "$SHA_A" qbr)
rc=0; out=$(run 2>&1) || rc=$?
check "record naming another branch refuses" "$rc" 4
check "bad records change nothing" "$(snap_state)" "$before"

wv qgood NO-GO "$SHA_A" --pr 501 --branch "$BRANCH" --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write qgood"; fails=$((fails+1)); }
GR_ARGS=(501 "$SHA_A" qgood)

rc=0; out=$(run HIMMEL_CONSOLE_LEG=1 2>&1) || rc=$?
check "worker caller refuses" "$rc" 3
contains "worker refusal says why" "$out" "worker"
rc=0; out=$(run HIMMEL_CONSOLE_JUDGE_NOVERDICT=1 2>&1) || rc=$?
check "desk caller (LEG unset, marker set) refuses" "$rc" 3
contains "desk caller refusal says worker" "$out" "worker"
rc=0; out=$(run HIMMEL_CONSOLE_JUDGE=1 2>&1) || rc=$?
check "judge caller (LEG and marker unset, JUDGE=1) refuses" "$rc" 3
contains "judge caller refusal says worker" "$out" "worker"
rc=0; out=$(run HIMMEL_CONSOLE_RELAY=1 2>&1) || rc=$?
check "relay caller refuses" "$rc" 3
check "worker/relay change nothing" "$(snap_state)" "$before"

gh_json "$SHA_B"
rc=0; out=$(run 2>&1) || rc=$?
check "PR head not NEW_HEAD refuses" "$rc" 15
gh_json "$SHA_A" true
rc=0; out=$(run 2>&1) || rc=$?
check "fork PR refuses" "$rc" 12
gh_json "$SHA_A" false CLOSED
rc=0; out=$(run 2>&1) || rc=$?
check "closed PR refuses" "$rc" 12
check "PR-shape refusals change nothing" "$(snap_state)" "$before"
gh_json "$SHA_A"

reset_state 2
b2="$(snap_state)"
rc=0; out=$(run 2>&1) || rc=$?
check "round below the cap refuses" "$rc" 12
check "below-cap refusal changes nothing" "$(snap_state)" "$b2"
reset_state 3
rm -f "$state/$BRANCH.head"
rc=0; out=$(run 2>&1) || rc=$?
check "missing .head refuses" "$rc" 12
reset_state 3

b3="$(snap_state)"
printf '{"headRefName":"%s","headRefOid":"%s","isCrossRepository":false,"state":"OPEN"}\n' "$BRANCH" "$SHA_B" > "$tmp/pr2.json"
rm -f "$tmp/ghc"
rc=0; out=$(run GH_JSON2="$tmp/pr2.json" GH_COUNT="$tmp/ghc" 2>&1) || rc=$?
check "head moving between the two reads refuses" "$rc" 15
check "a moved head changes nothing" "$(snap_state)" "$b3"
mkdir "$state/grant-round.audit"
rc=0; out=$(run 2>&1) || rc=$?
check "audit append failure refuses" "$rc" 5
check "audit failure leaves the counter at 3" "$(cat "$state/$BRANCH.round")" 3
check "audit failure consumes no qid" "$([ -e "$state/$BRANCH.verdicts" ] && echo present || echo absent)" absent
rmdir "$state/grant-round.audit"
for which in _grant-round-qid-scan "$BRANCH"; do
    reset_state 3
    printf '%s\n' "$which" > "$tmp/ownerless.flag"
    rc=0; out=$(run GRANT_ROUND_LOCK_LIB="$tmp/locklib" OWNERLESS_FLAG="$tmp/ownerless.flag" COMMON="$common" 2>&1) || rc=$?
    check "owner-less $which lock refuses" "$rc" 5
    check "owner-less $which refusal leaves no lock behind" "$(ls -d "$common"/himmel-cr-review-round/*.lock 2>/dev/null | wc -l | tr -d ' ')" 0
    check "owner-less $which refusal changes nothing" "$(snap_state)" "$b3"
done
rm -f "$tmp/ownerless.flag"
for which in feat-x-grant _grant-round-qid-scan; do
    reset_state 3
    rm -f "$tmp/ghc"
    ldir="$common/himmel-cr-review-round/$(printf '%s' "$which" | sed 's/[^a-zA-Z0-9-]/-/g').lock"
    rc=0; out=$(run GH_COUNT="$tmp/ghc" GH_STEAL_OWNER="$ldir/owner.json" 2>&1) || rc=$?
    check "lost $which lock before the renames refuses" "$rc" 5
    contains "lost $which lock refusal says so" "$out" "lock"
    check "lost $which lock changes nothing" "$(snap_state)" "$b3"
    check "lost $which lock leaves the counter at 3" "$(cat "$state/$BRANCH.round")" 3
    check "lost $which lock consumes no qid" "$([ -e "$state/$BRANCH.verdicts" ] && echo present || echo absent)" absent
    rm -f "$ldir/owner.json"; rmdir "$ldir" 2>/dev/null
    for l in "$common"/himmel-cr-review-round/*.lock; do
        [ -d "$l" ] || continue
        rm -f "$l/owner.json"; rmdir "$l" 2>/dev/null
    done
done
reset_state 3

rc=0; out=$(run 2>&1) || rc=$?
check "valid record grants rc 0" "$rc" 0
check "round drops to 2 (one round left before the cap)" "$(cat "$state/$BRANCH.round")" 2
contains "qid recorded where review-round scans" "$(cat "$state/$BRANCH.verdicts")" " qgood/judge"
check "the .head seed is untouched" "$(cat "$state/$BRANCH.head")" "$SHA_B"
check "old counter backed up" "$(ls "$state"/feat/x-grant.round.bak-* 2>/dev/null | wc -l | tr -d ' ')" 1
check "one audit line" "$(wc -l < "$state/grant-round.audit" | tr -d ' ')" 1
contains "audit names pr, head and record" "$(cat "$state/grant-round.audit")" "pr=501"
contains "audit names the record" "$(cat "$state/grant-round.audit")" "qgood/judge"

after="$(snap_state)"
printf '3\n' > "$state/$BRANCH.round"
rc=0; out=$(run 2>&1) || rc=$?
check "second call with the same qid refuses" "$rc" 14
check "consumed qid leaves the counter alone" "$(cat "$state/$BRANCH.round")" 3
check "consumed qid adds no consumption line" "$(wc -l < "$state/$BRANCH.verdicts" | tr -d ' ')" 1
: "$after"

wv qtt1 NO-GO "$SHA_A" --pr 501 --branch "$BRANCH" --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write qtt1"; fails=$((fails+1)); }
wv qtt2 NO-GO "$SHA_A" --pr 501 --branch "$BRANCH" --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write qtt2"; fails=$((fails+1)); }
ttlog="$tmp/tt.log"
ttn() { grep -c -E -- "$1" "$ttlog"; }
checko() { check "$@"; [ "$2" = "$3" ] || printf '    output: %s\n' "$out"; }
ttrun() {
    local q="$1" rtk="$2"; shift 2
    reset_state 3; : > "$ttlog"
    GR_ARGS=(501 "$SHA_A" "$q")
    rc=0; out=$(run GRANT_ROUND_GH= GH_READ_ENV_ROOT="$rtk" PATH="$tmp/tt:$PATH" GH_STUB_DELEGATE="$tmp/gh" GH_STUB_READ_TOKEN="$TTREAD" GHLOG="$ttlog" "$@" 2>&1) || rc=$?
}
ttrun qtt1 "$tmp/ttroot" GH_STUB_MAINFAIL=rate
checko "6b main spent: the grant exits 0 (no exit 13)" "$rc" 0
check "6b main spent: the round drops to 2" "$(cat "$state/$BRANCH.round")" 2
check "6b main spent: both PR reads log tok=read" "$(ttn '^tok=read argv=pr view 501 --json headRefName,headRefOid,isCrossRepository,state$')" 2
check "6b main spent: no read logs tok=main" "$(ttn '^tok=main ')" 0
ttrun qtt2 "$tmp/emptyroot"
checko "6b control, no read token: the grant exits 0" "$rc" 0
check "6b control: both PR reads log tok=main" "$(ttn '^tok=main argv=pr view 501 --json headRefName,headRefOid,isCrossRepository,state$')" 2
check "6b control: no call logs tok=read" "$(ttn '^tok=read ')" 0

scores_f="$common/cr-critic-scores.jsonl"
frow() {
    printf '{"kind":"finding","branch":"%s","head":"%s","model":"%s","finding_id":"c-1","severity":"%s","verdict":"%s","artifact":"diff","perspective":"off"}\n' \
        "$BRANCH" "$1" "${4:-codex}" "$2" "$3" >> "$scores_f"
}
arow() {
    printf '{"kind":"avail","branch":"%s","head":"%s","model":"codex","status":"ok"}\n' "$BRANCH" "$1" > "$scores_f"
}
policy() {
    reset_state 3
    wv "$2" "$3" "$SHA_A" --pr 501 --branch "$BRANCH" --judge "$4" --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write $2"; fails=$((fails+1)); }
    GR_ARGS=(501 "$SHA_A" "$2")
    rc=0; out=$(run 2>&1) || rc=$?
    check "$1" "$rc" "$5"
    if [ "$5" = 0 ]; then check "$1 drops the round" "$(cat "$state/$BRANCH.round")" 2
    else check "$1 changes nothing" "$(cat "$state/$BRANCH.round")" 3; fi
}
rm -f "$scores_f"
policy "GO record with no scores_f rows refuses" qpolnone GO judge 16
arow "$SHA_B"
policy "GO record after a clean head refuses" qpolclean GO judge 16
frow "$SHA_B" sug ""
policy "GO record after a suggestions-only head refuses" qpolsug GO judge 16
frow "$SHA_B" imp deferred
policy "GO record after a deferred Important refuses" qpoldef GO judge 16
frow "$SHA_B" crit disproved claude
policy "GO record after a session-own critical row refuses" qpolown GO judge 16
frow "$SHA_A" imp ""
policy "GO record, Important standing on another head refuses" qpolother GO judge 16
frow "$SHA_B" imp agreed
policy "GO record with a standing Important grants" qpolimp GO judge 0
rm -f "$scores_f"
frow "$SHA_B" crit ""
policy "GO record with a standing Critical grants" qpolcrit GO judge 0
rm -f "$scores_f"
policy "NO-GO judge record grants with no scores_f rows" qpolnogo NO-GO judge 0
policy "operator record grants with no scores_f rows" qpolop GO operator 0
arow "$SHA_B"
policy "operator record grants after a clean head" qpolop2 GO operator 0
rm -f "$scores_f"

reset_state 3
wv qadopt NO-GO "$SHA_A" --pr 501 --branch "$BRANCH" --repo o/other-repo --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write qadopt"; fails=$((fails+1)); }
GR_ARGS=(501 "$SHA_A" qadopt)
rc=0; out=$(run 2>&1) || rc=$?
check "adopter record, no --repo: the harness bucket has none -> 4" "$rc" 4
GR_ARGS=(501 "$SHA_A" qadopt --repo o/third-repo)
rc=0; out=$(run 2>&1) || rc=$?
check "adopter record, another --repo -> 4" "$rc" 4
check "adopter refusals change nothing" "$(cat "$state/$BRANCH.round")" 3
GR_ARGS=(501 "$SHA_A" qadopt --repo o/other-repo)
rc=0; out=$(run 2>&1) || rc=$?
check "adopter record with its --repo grants" "$rc" 0
check "adopter grant drops the round" "$(cat "$state/$BRANCH.round")" 2
reset_state 3
wv qadoptbr NO-GO "$SHA_A" --pr 501 --branch other/branch --repo o/other-repo --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write qadoptbr"; fails=$((fails+1)); }
GR_ARGS=(501 "$SHA_A" qadoptbr --repo o/other-repo)
rc=0; out=$(run 2>&1) || rc=$?
check "adopter record naming another branch refuses" "$rc" 4
check "the branch refusal changes nothing" "$(cat "$state/$BRANCH.round")" 3
reset_state 3
ghlog="$tmp/gh-args.log"; : > "$ghlog"
GR_ARGS=(501 "$SHA_A" qadopt --repo o/other-repo)
rc=0; out=$(run GH_ARGS_LOG="$ghlog" 2>&1) || rc=$?
check "adopter grant reads the PR from its --repo" "$rc" 0
check "every gh pr view names the adopter repo" "$(grep -c -v -e '--repo o/other-repo' "$ghlog")" 0
check "the PR is read again under the lock" "$(wc -l < "$ghlog" | tr -d ' ')" 2
reset_state 3
: > "$ghlog"
GR_ARGS=(501 "$SHA_A" qadopt)
rc=0; out=$(run GH_ARGS_LOG="$ghlog" 2>&1) || rc=$?
check "no --repo: the gh lookup carries no repo flag" "$(grep -c -e '--repo' "$ghlog")" 0

rrfx="$tmp/rrfx"
mkdir -p "$rrfx/scripts/cr" "$rrfx/scripts/lib" || exit 1
cp "$REPO/scripts/cr/review-round.sh" "$REPO/scripts/cr/anchor-handoff.sh" "$REPO/scripts/cr/ledger-amend-auth.js" "$rrfx/scripts/cr/" || exit 1
cp "$REPO/scripts/lib/shared-branch-lock.sh" "$rrfx/scripts/lib/" || exit 1
(
    cd "$prim" || exit 1
    git config user.email t@t.test && git config user.name tester && git config commit.gpgsign false || exit 1
    git checkout -q -b "$BRANCH" || exit 1
    echo reviewed > f.txt && git add f.txt && git commit -q -m reviewed || exit 1
    echo dead >> f.txt && git commit -q -am dead || exit 1
    echo next >> f.txt && git commit -q -am next || exit 1
) || { echo "FAIL: section 9 fixture commits"; exit 1; }
dr_r="$(git -C "$prim" rev-parse HEAD~2)"; dr_h="$(git -C "$prim" rev-parse HEAD~1)"; dr_h2="$(git -C "$prim" rev-parse HEAD)"
rr() { (cd "$prim" && bash "$rrfx/scripts/cr/review-round.sh" "$@" 2>"$tmp/rr.err"); }
snap="$state/$BRANCH.start.bak"
reset_state 2
printf '%s\n' "$dr_r" > "$state/$BRANCH.head"
printf '{"kind":"avail","branch":"%s","head":"%s","model":"codex","status":"ok"}\n' "$BRANCH" "$dr_r" > "$scores_f"
out="$(rr start --branch "$BRANCH" --head "$dr_h")"
check "9 the round-3 start at the dead head counts" "$out" "3 increment $dr_r"
sh -c 'exit 0' & dr_pid=$!; wait "$dr_pid"
{ sed "s/^pid .*/pid $dr_pid/" "$snap" > "$tmp/snap.tmp" 2>/dev/null && mv "$tmp/snap.tmp" "$snap"; } || { echo "FAIL - 9 the dead round leaves a snapshot"; fails=$((fails+1)); }
wv qdead NO-GO "$dr_h2" --pr 501 --branch "$BRANCH" --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write qdead"; fails=$((fails+1)); }
gh_json "$dr_h2"
GR_ARGS=(501 "$dr_h2" qdead)
rc=0; out=$(run 2>&1) || rc=$?
check "9 the grant after the dead round exits 0" "$rc" 0
out="$(rr start --branch "$BRANCH" --head "$dr_h2")"
check "9 the next start counts the granted round" "$out" "3 increment $dr_r"
contains "9 the start says the dead round stays counted" "$(cat "$tmp/rr.err")" "stays counted and its snapshot is dropped"
contains "9 the grant's consumed record stands" "$(cat "$state/$BRANCH.verdicts" 2>/dev/null)" " qdead/judge"
check "9 the dead round's snapshot is gone: the new one names the new head" "$(sed -n 's/^head //p' "$snap" 2>/dev/null)" "$dr_h2"
rm -f "$scores_f"

reset_state 3
printf '%s %s tests\n%s %s merge-resolution\n' "$SHA_A" "$SHA_B" "$SHA_B" "$SHA_A" > "$state/$BRANCH.free"
free_before="$(cat "$state/$BRANCH.free")"
wv qfree NO-GO "$SHA_A" --pr 501 --branch "$BRANCH" --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write qfree"; fails=$((fails+1)); }
gh_json "$SHA_A"
GR_ARGS=(501 "$SHA_A" qfree)
rc=0; out=$(run 2>&1) || rc=$?
check "10578 grant-keeps-free: the grant exits 0" "$rc" 0
check "10578 grant-keeps-free: the grant lowers .round to 2" "$(cat "$state/$BRANCH.round")" 2
check "10578 grant-keeps-free: .free is as it was" "$(cat "$state/$BRANCH.free")" "$free_before"

T3ID=mcp:launch:abc%20def.1
t3f() { printf '%s' "$vdir/$1/judge.md"; }
t3wv() {
    local q="$1" a="$2" h="$3"; shift 3
    wv "$q" "$a" "$h" "$@" --thread-id "$T3ID" --evidence-file "$evd/ev.md" >/dev/null 2>"$tmp/wv.err" || { echo "FAIL: cannot write $q: $(cat "$tmp/wv.err")"; fails=$((fails+1)); }
}
t3sign() {
    local f body mac
    f="$(t3f "$1")"
    body="$(sed '$d' "$f" | sed "s|^writer-session: .*|writer-session: $2|")"
    mac="$(
        # shellcheck source=scripts/lib/go-gate.sh
        # shellcheck disable=SC1091
        . "$REPO/scripts/lib/go-gate.sh" && printf '%s\n' "$body" | go_verdict_mac "$scope" "$1" judge
    )" || { echo "FAIL: cannot sign $1"; fails=$((fails+1)); }
    printf '%s\nmac: %s\n' "$body" "$mac" > "$f"
}
t3refuses() {
    GR_ARGS=(501 "$SHA_A" "$2")
    t3b="$(snap_state)"
    rc=0; out=$(run 2>&1) || rc=$?
    check "$1" "$rc" 4
    contains "$1: for that reason" "$out" "$3"
    check "$1: nothing changes" "$(snap_state)" "$t3b"
}
gh_json "$SHA_A"
reset_state 3
t3wv qt3 NO-GO "$SHA_A" --pr 501 --branch "$BRANCH"
contains "13666 the real writer wrote a T3 session line" "$(cat "$(t3f qt3)")" "writer-session: t3:$T3ID"
GR_ARGS=(501 "$SHA_A" qt3)
rc=0; out=$(run 2>&1) || rc=$?
check "13666 PR form: a T3 record grants a round" "$rc" 0
check "13666 PR form: the round drops to 2" "$(cat "$state/$BRANCH.round")" 2
reset_state 1
printf '100 %s\n' "$SHA_B" > "$state/$BRANCH.size0"
t3wv qt3rb GO "$SHA_A" --pr 501 --branch "$BRANCH"
GR_ARGS=(--rebaseline 501 "$SHA_A" qt3rb)
rc=0; out=$(run 2>&1) || rc=$?
check "13666 PR form: a T3 record sets a new starting size" "$rc" 0
check "13666 PR form: .size0 names the record" "$(cat "$state/$BRANCH.size0")" "rebase $SHA_A qt3rb/judge"
reset_state 3
t3wv qt3bad NO-GO "$SHA_A" --pr 501 --branch "$BRANCH"
t3sign qt3bad 't3:a..b'
t3refuses "13666 a signed T3 record with a malformed thread id refuses" qt3bad 'does not parse'
t3wv qt3empty NO-GO "$SHA_A" --pr 501 --branch "$BRANCH"
t3sign qt3empty 't3:'
t3refuses "13666 a signed T3 record with an empty thread id refuses" qt3empty 'does not parse'
t3wv qt3mac NO-GO "$SHA_A" --pr 501 --branch "$BRANCH"
sed 's|^writer-session: .*|writer-session: t3:other|' "$(t3f qt3mac)" > "$tmp/t3mac" && cp "$tmp/t3mac" "$(t3f qt3mac)"
t3refuses "13666 a T3 record without a valid signature refuses" qt3mac 'no signed write-verdict.sh record'
t3wv qt3head NO-GO "$SHA_B" --pr 501 --branch "$BRANCH"
t3refuses "13666 a T3 record for another head refuses" qt3head 'no signed write-verdict.sh record'
t3wv qt3lib NO-GO "$SHA_A" --pr 501 --branch "$BRANCH"
mv "$tmp/np/scripts/lib/t3-thread-id.sh" "$tmp/t3lib.away" || { echo "FAIL: cannot move the thread-id library"; fails=$((fails+1)); }
t3refuses "13666 an unreadable thread-id library refuses a T3 record" qt3lib 'does not parse'
mv "$tmp/t3lib.away" "$tmp/np/scripts/lib/t3-thread-id.sh"

rb_arm() { reset_state "${1:-1}"; printf '100 %s\n' "$SHA_B" > "$state/$BRANCH.size0"; }
gh_json "$SHA_A"
rb_arm 1
wv qrb1 GO "$SHA_A" --pr 501 --branch "$BRANCH" --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write qrb1"; fails=$((fails+1)); }
GR_ARGS=(--rebaseline 501 "$SHA_A" qrb1)
rc=0; out=$(run 2>&1) || rc=$?
check "R1 --rebaseline with a signed GO for the live head exits 0 at round 1" "$rc" 0
check "R1 .size0 names the granted head and record" "$(cat "$state/$BRANCH.size0")" "rebase $SHA_A qrb1/judge"
check "R1 .round is unchanged" "$(cat "$state/$BRANCH.round")" 1
check "R1 the consumption line has the all-zero first field" "$(cat "$state/$BRANCH.verdicts")" "0000000000000000000000000000000000000000 $SHA_A qrb1/judge"
check "R1 .head is unchanged" "$(cat "$state/$BRANCH.head")" "$SHA_B"
check "R1 no .round backup is taken" "$(ls "$state"/feat/x-grant.round.bak-* 2>/dev/null | wc -l | tr -d ' ')" 0
contains "R1 the audit line names the size baseline move" "$(cat "$state/grant-round.audit")" "record=qrb1/judge rebaseline size0=100->$SHA_A"
printf '100 %s\n' "$SHA_B" > "$state/$BRANCH.size0"
rc=0; out=$(run 2>&1) || rc=$?
check "R2 the same qid again exits 14" "$rc" 14
check "R2 the consumed qid adds no consumption line" "$(wc -l < "$state/$BRANCH.verdicts" | tr -d ' ')" 1
reset_state 1
wv qrb3 GO "$SHA_A" --pr 501 --branch "$BRANCH" --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write qrb3"; fails=$((fails+1)); }
GR_ARGS=(--rebaseline 501 "$SHA_A" qrb3)
rb3_before="$(snap_state)"
rc=0; out=$(run 2>&1) || rc=$?
check "R3 no .size0 exits 12" "$rc" 12
check "R3 the refusal changes nothing" "$(snap_state)" "$rb3_before"
rb_arm 1
wv qrb4 NO-GO "$SHA_A" --pr 501 --branch "$BRANCH" --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write qrb4"; fails=$((fails+1)); }
GR_ARGS=(--rebaseline 501 "$SHA_A" qrb4)
rb4_before="$(snap_state)"
rc=0; out=$(run 2>&1) || rc=$?
check "R4 a NO-GO record exits 4" "$rc" 4
check "R4 the refusal changes nothing" "$(snap_state)" "$rb4_before"
rb_arm 1
wv qrb6 GO "$SHA_A" --pr 501 --branch "$BRANCH" --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write qrb6"; fails=$((fails+1)); }
GR_ARGS=(--rebaseline 501 "$SHA_A" qrb6)
rc=0; out=$(run HIMMEL_CONSOLE_LEG=1 2>&1) || rc=$?
check "R1 a worker caller refuses --rebaseline too" "$rc" 3
reset_state 3

. "$REPO/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
if [ -z "$_TIMEOUT_BIN" ]; then
    echo "SKIP - 11 branch form: no GNU timeout on PATH, and the --branch form refuses without one"
    echo "---"
    if [ "$fails" -eq 0 ]; then echo "PASS"; exit 0; fi
    echo "FAILED: $fails"
    exit 1
fi
NB=feat/nopr
(
    cd "$prim" || exit 1
    git checkout -q -b "$NB" || exit 1
    echo nopr > g.txt && git add g.txt && git commit -q -m nopr1 || exit 1
    echo nopr2 >> g.txt && git commit -q -am nopr2 || exit 1
) || { echo "FAIL: section 11 fixture commits"; exit 1; }
nb_tip="$(git -C "$prim" rev-parse HEAD)"; nb_prev="$(git -C "$prim" rev-parse HEAD~1)"
rem="$tmp/remote.git"; rem_old="$tmp/remote-old.git"; rem_none="$tmp/remote-none.git"
git init -q --bare "$rem" && git init -q --bare "$rem_old" && git init -q --bare "$rem_none" || { echo "FAIL: section 11 bare remotes"; exit 1; }
git -C "$prim" push -q "$rem" "$NB" || { echo "FAIL: section 11 push"; exit 1; }
git -C "$prim" push -q "$rem_old" "$nb_prev:refs/heads/$NB" || { echo "FAIL: section 11 old push"; exit 1; }
nb_side="$(git -C "$prim" commit-tree -p "$nb_prev" -m side "$nb_prev^{tree}")" || { echo "FAIL: section 11 side commit"; exit 1; }
rem_div="$tmp/remote-div.git"
git init -q --bare "$rem_div" && git -C "$prim" push -q "$rem_div" "$nb_side:refs/heads/$NB" || { echo "FAIL: section 11 diverged push"; exit 1; }
rem_suffix="$tmp/remote-suffix.git"
git init -q --bare "$rem_suffix" && git -C "$prim" push -q "$rem_suffix" "$nb_side:refs/heads/zz/refs/heads/$NB" || { echo "FAIL: section 11 suffix push"; exit 1; }
BRANCH=$NB
nbrun() { run GRANT_ROUND_REMOTE="$rem" "$@"; }
reset_state 3
before_nb="$(snap_state)"
wvb() {
    local q="$1" h="$2" j="$3"; shift 3
    wv "$q" GO "$h" --branch "$NB" --judge "$j" --evidence-file "$evd/ev.md" "$@" >/dev/null 2>&1 || { echo "FAIL: cannot write $q"; fails=$((fails+1)); }
}
GR_ARGS=(--branch "$NB" "$nb_tip" qbnone)
rc=0; out=$(nbrun 2>&1) || rc=$?
check "11 branch form: no record refuses" "$rc" 4
wvb qbhead "$SHA_A" operator
GR_ARGS=(--branch "$NB" "$nb_tip" qbhead)
rc=0; out=$(nbrun 2>&1) || rc=$?
check "11 branch form: a record for another head refuses" "$rc" 4
wv qbbr GO "$nb_tip" --branch other/branch --judge operator --evidence-file "$evd/ev.md" >/dev/null 2>&1 || { echo "FAIL: cannot write qbbr"; fails=$((fails+1)); }
GR_ARGS=(--branch "$NB" "$nb_tip" qbbr)
rc=0; out=$(nbrun 2>&1) || rc=$?
check "11 branch form: a record naming another branch refuses" "$rc" 4
PATH="$tmp:$PATH" wvb qbpr "$nb_tip" operator --pr 501
GR_ARGS=(--branch "$NB" "$nb_tip" qbpr)
rc=0; out=$(nbrun 2>&1) || rc=$?
check "11 branch form: a PR record refuses" "$rc" 4
mkdir -p "$vdir/qbhand"
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT qbhand - operator\n\nwriter-session: x\nwritten-at: 2026-10-09T00:00:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\nbranch: %s\n' "$nb_tip" "$NB" > "$vdir/qbhand/operator.md" || { echo "FAIL: cannot write qbhand"; fails=$((fails+1)); }
GR_ARGS=(--branch "$NB" "$nb_tip" qbhand)
rc=0; out=$(nbrun 2>&1) || rc=$?
check "11 branch form: an unsigned record refuses" "$rc" 4
wvb qbok "$nb_tip" operator
GR_ARGS=(--branch "$NB" "$nb_tip" qbok)
rc=0; out=$(nbrun HIMMEL_CONSOLE_LEG=1 2>&1) || rc=$?
check "11 branch form: a worker caller refuses" "$rc" 3
rc=0; out=$(nbrun HIMMEL_CONSOLE_RELAY=1 2>&1) || rc=$?
check "11 branch form: a relay caller refuses" "$rc" 3
rc=0; out=$(run GRANT_ROUND_REMOTE="$rem_div" 2>&1) || rc=$?
check "11 branch form: a pushed tip the head does not descend from refuses" "$rc" 15
GR_ARGS=(--branch "$NB" "$nb_tip" qbnone)
rc=0; out=$(run GRANT_ROUND_REMOTE="$rem_old" 2>&1) || rc=$?
check "13148 branch form: a local tip on top of its pushed tip passes the tip check (no record: 4)" "$rc" 4
rc=0; out=$(run GRANT_ROUND_REMOTE="$rem_none" 2>&1) || rc=$?
check "13148 branch form: a branch not pushed yet passes the tip check at its local tip (no record: 4)" "$rc" 4
rc=0; out=$(run GRANT_ROUND_REMOTE="$rem_suffix" 2>&1) || rc=$?
check "11 branch form: a diverged ref that only ends in the branch's ref name is not its pushed tip (no record: 4)" "$rc" 4
GR_ARGS=(--branch "$NB" "$nb_tip" qbok)
wvb qbtip "$nb_prev" operator
GR_ARGS=(--branch "$NB" "$nb_prev" qbtip)
rc=0; out=$(run GRANT_ROUND_REMOTE="$rem_old" 2>&1) || rc=$?
check "11 branch form: a local tip that is not the head refuses" "$rc" 15
GR_ARGS=(--branch "$NB" "$nb_tip" qbok)
check "11 branch form: refusals change nothing" "$(snap_state)" "$before_nb"
rem_race="$tmp/remote-race.git"
git init -q --bare "$rem_race" && git -C "$prim" push -q "$rem_race" "$NB" "$nb_side:refs/tags/side" || { echo "FAIL: section 11 race remote"; exit 1; }
# shellcheck disable=SC2016  # the generated script's own expansions
printf '#!/usr/bin/env bash\nn=$(cat "%s/race.count" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "%s/race.count"\n[ "$n" -ge 2 ] && git -C "%s" update-ref "refs/heads/%s" "%s"\nexec git-upload-pack "$@"\n' "$tmp" "$tmp" "$rem_race" "$NB" "$nb_side" > "$tmp/race-upload-pack"
chmod +x "$tmp/race-upload-pack"
git -C "$prim" remote add racer "$rem_race" && git -C "$prim" config remote.racer.uploadpack "$tmp/race-upload-pack" || { echo "FAIL: section 11 race remote config"; exit 1; }
rm -f "$tmp/race.count"
rc=0; out=$(nbrun GRANT_ROUND_REMOTE=racer 2>&1) || rc=$?
check "11 branch form: a pushed tip that moves while the lock is held refuses" "$rc" 15
check "11 branch form: the race read the remote twice" "$(cat "$tmp/race.count" 2>/dev/null)" 2
check "11 branch form: a moved tip changes nothing" "$(snap_state)" "$before_nb"
rc=0; out=$(nbrun GH_LIST=1 2>&1) || rc=$?
check "11 branch form: a branch with an open PR refuses" "$rc" 12
contains "11 branch form: the open-PR refusal names the PR form" "$out" "PR form"
rc=0; out=$(nbrun GH_LIST_FAIL=1 2>&1) || rc=$?
check "11 branch form: a failed open-PR lookup refuses" "$rc" 13
rm -f "$tmp/list.count"
rc=0; out=$(nbrun GH_LIST=0 GH_LIST2=1 GH_LIST_COUNT="$tmp/list.count" 2>&1) || rc=$?
check "11 branch form: a PR opened while the lock is held refuses" "$rc" 12
check "11 branch form: the PR list was read twice" "$(cat "$tmp/list.count" 2>/dev/null)" 2
check "11 branch form: the open-PR refusals change nothing" "$(snap_state)" "$before_nb"
rm -f "$tmp/list2.count"
rc=0; out=$(nbrun GH_LIST_COUNT="$tmp/list2.count" GH_LIST_MOVE_REPO="$prim" GH_LIST_MOVE_REF="refs/heads/$NB" GH_LIST_MOVE_TO="$nb_prev" 2>&1) || rc=$?
git -C "$prim" update-ref "refs/heads/$NB" "$nb_tip" || { echo "FAIL: section 11 restore the branch tip"; exit 1; }
check "11 branch form: a tip that moves during the in-lock PR lookup refuses" "$rc" 15
check "11 branch form: the moved-during-lookup refusal changes nothing" "$(snap_state)" "$before_nb"
GR_ARGS=(--branch Notslug "$nb_tip" qbok)
rc=0; out=$(nbrun 2>&1) || rc=$?
check "11 branch form: a branch that is not type/slug refuses" "$rc" 12
GR_ARGS=(--branch "$NB" "$nb_tip" qbok)
mkfifo "$tmp/hang.fifo" || { echo "FAIL: section 11 fifo"; exit 1; }
printf '#!/usr/bin/env bash\nread -r -t 30 _ <> "%s"\nexec git-upload-pack "$@"\n' "$tmp/hang.fifo" > "$tmp/hang-upload-pack" && chmod +x "$tmp/hang-upload-pack" || { echo "FAIL: section 11 hang script"; exit 1; }
git -C "$prim" remote add hanger "$rem" && git -C "$prim" config remote.hanger.uploadpack "$tmp/hang-upload-pack" || { echo "FAIL: section 11 hang remote"; exit 1; }
rc=0; out=$(nbrun GRANT_ROUND_REMOTE=hanger GRANT_ROUND_NET_TIMEOUT=1 2>&1) || rc=$?
check "11 branch form: a remote read that hangs is cut off and refuses" "$rc" 15
check "11 branch form: the hung read changes nothing" "$(snap_state)" "$before_nb"
ghl="$tmp/gh-list.log"; : > "$ghl"
rc=0; out=$(nbrun GH_LIST=1 GH_ARGS_LOG="$ghl" 2>&1) || rc=$?
contains "11 branch form: the open-PR list asks for more than gh's default page" "$(cat "$ghl")" "--limit 200"
nt="$tmp/notimeout-bin"; mkdir -p "$nt"
for t in bash git jq awk sed tr grep cat date dirname basename cp mv rm mkdir ls head wc id uname sort tail cut readlink mktemp env chmod ln; do
    tp="$(command -v "$t" 2>/dev/null)"
    case "$tp" in /*) ln -sf "$tp" "$nt/$t" ;; esac
done
mv "$tmp/np/scripts/lib/shims/timeout" "$tmp/timeout-aside" || exit 1
rc=0; out=$(nbrun PATH="$nt" 2>&1) || rc=$?
mv "$tmp/timeout-aside" "$tmp/np/scripts/lib/shims/timeout" || exit 1
check "11 branch form: no timeout binary refuses" "$rc" 5
contains "11 branch form: the no-timeout refusal says why" "$out" "timeout"
check "11 branch form: the no-timeout refusal changes nothing" "$(snap_state)" "$before_nb"
reset_state 2
rc=0; out=$(nbrun 2>&1) || rc=$?
check "11 branch form: a branch below the cap refuses" "$rc" 12
check "11 branch form: the below-cap refusal changes nothing" "$(cat "$state/$BRANCH.round")" 2
reset_state 3
rm -f "$state/$BRANCH.head"
rc=0; out=$(nbrun 2>&1) || rc=$?
check "11 branch form: a missing .head refuses" "$rc" 12
reset_state 3
wvb qbjudge "$nb_tip" judge
GR_ARGS=(--branch "$NB" "$nb_tip" qbjudge)
rc=0; out=$(nbrun 2>&1) || rc=$?
check "11 branch form: a judge GO with no standing finding refuses (policy)" "$rc" 16
GR_ARGS=(--branch "$NB" "$nb_tip" qbok)
check "11 branch form: the policy refusal changes nothing" "$(snap_state)" "$before_nb"
rc=0; out=$(nbrun 2>&1) || rc=$?
check "11 branch form: an operator record grants rc 0" "$rc" 0
check "11 branch form: the round drops to 2" "$(cat "$state/$BRANCH.round")" 2
contains "11 branch form: the qid is recorded where review-round scans" "$(cat "$state/$BRANCH.verdicts")" " qbok/operator"
check "11 branch form: the .head seed is untouched" "$(cat "$state/$BRANCH.head")" "$SHA_B"
check "11 branch form: the old counter is backed up" "$(ls "$state"/feat/nopr.round.bak-* 2>/dev/null | wc -l | tr -d ' ')" 1
check "11 branch form: one audit line" "$(wc -l < "$state/grant-round.audit" | tr -d ' ')" 1
contains "11 branch form: the audit names the branch and head" "$(cat "$state/grant-round.audit")" "pr=none branch=$NB head=$nb_tip"
contains "11 branch form: the audit names the record" "$(cat "$state/grant-round.audit")" "qbok/operator"
printf '3\n' > "$state/$BRANCH.round"
rc=0; out=$(nbrun 2>&1) || rc=$?
check "11 branch form: the same qid a second time refuses" "$rc" 14
check "11 branch form: the consumed qid leaves the counter alone" "$(cat "$state/$BRANCH.round")" 3
check "11 branch form: no second consumption line" "$(wc -l < "$state/$BRANCH.verdicts" | tr -d ' ')" 1
GR_ARGS=(--branch "$NB" "$nb_tip" qbok --repo o/r)
rc=0; out=$(nbrun 2>&1) || rc=$?
check "11 branch form: --repo is refused" "$rc" 1

reset_state 3
printf '100 %s\n' "$SHA_B" > "$state/$BRANCH.size0"
wvb qrb5 "$nb_tip" judge
GR_ARGS=(--rebaseline --branch "$NB" "$nb_tip" qrb5)
rc=0; out=$(nbrun 2>&1) || rc=$?
check "R5 --rebaseline --branch with a GO bound to the branch exits 0" "$rc" 0
check "R5 .size0 names the granted head and record" "$(cat "$state/$BRANCH.size0")" "rebase $nb_tip qrb5/judge"
check "R5 .round is unchanged" "$(cat "$state/$BRANCH.round")" 3
check "R5 the consumption line has the all-zero first field" "$(tail -n 1 "$state/$BRANCH.verdicts")" "0000000000000000000000000000000000000000 $nb_tip qrb5/judge"
contains "R5 the audit line carries pr=none" "$(tail -n 1 "$state/grant-round.audit")" "pr=none branch=$NB head=$nb_tip record=qrb5/judge rebaseline"

(cd "$prim" && echo nopr3 >> g.txt && git commit -q -am nopr3) || { echo "FAIL: 13148 fixture commit"; exit 1; }
nb_tip2="$(git -C "$prim" rev-parse HEAD)"
wvb qrb7 "$nb_tip2" judge
GR_ARGS=(--rebaseline --branch "$NB" "$nb_tip2" qrb7)
rc=0; out=$(run GRANT_ROUND_REMOTE="$rem_div" 2>&1) || rc=$?
check "13148 R6 a local tip that does not descend from the pushed tip refuses" "$rc" 15
check "13148 R6 the refusal leaves the unconsumed re-baseline" "$(cat "$state/$BRANCH.size0")" "rebase $nb_tip qrb5/judge"
rc=0; out=$(nbrun 2>&1) || rc=$?
check "13148 R6 --rebaseline --branch at the unpushed local tip over an unconsumed re-baseline exits 0" "$rc" 0
check "13148 R6 .size0 names the local tip" "$(cat "$state/$BRANCH.size0")" "rebase $nb_tip2 qrb7/judge"
contains "13148 R6 the audit names the overwritten re-baseline" "$(tail -n 1 "$state/grant-round.audit")" "rebaseline size0=rebase:$nb_tip->$nb_tip2"
printf 'rebase %s\n' "$nb_tip2" > "$state/$BRANCH.size0"
wvb qrb8 "$nb_tip2" judge
GR_ARGS=(--rebaseline --branch "$NB" "$nb_tip2" qrb8)
rc=0; out=$(nbrun 2>&1) || rc=$?
check "13148 R6 a rebase line without its record is not armed (12)" "$rc" 12
printf '3\n' > "$state/$BRANCH.round"
wvb qbok2 "$nb_tip2" operator
GR_ARGS=(--branch "$NB" "$nb_tip2" qbok2)
rc=0; out=$(run GRANT_ROUND_REMOTE="$rem_none" 2>&1) || rc=$?
check "13148 branch form: an operator record grants a round on a branch never pushed" "$rc" 0
check "13148 branch form: the never-pushed grant lowers .round to 2" "$(cat "$state/$BRANCH.round")" 2

gh_json "$nb_tip"
printf '100 %s\n' "$SHA_B" > "$state/$BRANCH.size0"
PATH="$tmp:$PATH" wv qp1 GO "$nb_tip2" --pr 502 --branch "$NB" --evidence-file "$evd/ev.md" >/dev/null 2>"$tmp/wv.err" || { echo "FAIL: cannot write qp1: $(cat "$tmp/wv.err")"; fails=$((fails+1)); }
GR_ARGS=(--rebaseline 502 "$nb_tip2" qp1)
gh_json "$nb_side"
rc=0; out=$(run 2>&1) || rc=$?
check "13148 PR form: a live head the local tip does not descend from refuses" "$rc" 15
gh_json "$nb_tip" false CLOSED
rc=0; out=$(run 2>&1) || rc=$?
check "13148 PR form: a closed PR refuses at the local tip" "$rc" 12
gh_json "$nb_tip" true
rc=0; out=$(run 2>&1) || rc=$?
check "13148 PR form: a fork PR refuses at the local tip" "$rc" 12
printf '{"headRefName":"%s","headRefOid":"%s","isCrossRepository":false,"state":"OPEN"}\n' "$NB" "$nb_side" > "$tmp/pr2.json"
gh_json "$nb_tip"
rm -f "$tmp/ghc"
rc=0; out=$(run GH_COUNT="$tmp/ghc" GH_JSON2="$tmp/pr2.json" 2>&1) || rc=$?
check "13148 PR form: a live head that moves off the local tip's line under the lock refuses" "$rc" 15
check "13148 PR form: the refusals leave .size0 armed" "$(cat "$state/$BRANCH.size0")" "100 $SHA_B"
rc=0; out=$(run 2>&1) || rc=$?
check "13148 PR form: --rebaseline at the unpushed local tip on top of the live head exits 0" "$rc" 0
check "13148 PR form: .size0 names the local tip" "$(cat "$state/$BRANCH.size0")" "rebase $nb_tip2 qp1/judge"
PATH="$tmp:$PATH" wv qp2 GO "$nb_tip" --pr 502 --branch "$NB" --evidence-file "$evd/ev.md" >/dev/null 2>"$tmp/wv.err" || { echo "FAIL: cannot write qp2: $(cat "$tmp/wv.err")"; fails=$((fails+1)); }
gh_json "$nb_prev"
GR_ARGS=(--rebaseline 502 "$nb_tip" qp2)
rc=0; out=$(run 2>&1) || rc=$?
check "13148 PR form: a descendant of the live head that is not the local tip refuses" "$rc" 15
printf '3\n' > "$state/$BRANCH.round"
PATH="$tmp:$PATH" wv qp3 NO-GO "$nb_tip2" --pr 502 --branch "$NB" --evidence-file "$evd/ev.md" >/dev/null 2>"$tmp/wv.err" || { echo "FAIL: cannot write qp3: $(cat "$tmp/wv.err")"; fails=$((fails+1)); }
gh_json "$nb_tip"
GR_ARGS=(502 "$nb_tip2" qp3)
rc=0; out=$(run 2>&1) || rc=$?
check "13148 PR form: a NO-GO record at the unpushed local tip grants a round" "$rc" 0
check "13148 PR form: the local-tip grant lowers .round to 2" "$(cat "$state/$BRANCH.round")" 2

reset_state 3
t3wv qt3br GO "$nb_tip2" --branch "$NB" --judge operator
GR_ARGS=(--branch "$NB" "$nb_tip2" qt3br)
rc=0; out=$(nbrun 2>&1) || rc=$?
check "13666 branch form: a T3 record grants a round" "$rc" 0
check "13666 branch form: the round drops to 2" "$(cat "$state/$BRANCH.round")" 2
printf '100 %s\n' "$SHA_B" > "$state/$BRANCH.size0"
t3wv qt3brrb GO "$nb_tip2" --branch "$NB"
GR_ARGS=(--rebaseline --branch "$NB" "$nb_tip2" qt3brrb)
rc=0; out=$(nbrun 2>&1) || rc=$?
check "13666 branch form: a T3 record sets a new starting size" "$rc" 0
check "13666 branch form: .size0 names the record" "$(cat "$state/$BRANCH.size0")" "rebase $nb_tip2 qt3brrb/judge"

echo "---"
if [ "$fails" -eq 0 ]; then echo "PASS"; exit 0; fi
echo "FAILED: $fails"
exit 1
