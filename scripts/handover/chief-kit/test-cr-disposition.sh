#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check()/contains(), as in test-go.sh
# scripts/handover/chief-kit/test-cr-disposition.sh - suite for
# cr-disposition.sh and the go.sh refusal it drives (exit 9): a Critical or
# Important finding the worker deferred on its own never gets a GO.
#   1. a worker-deferred Important (shaped like a real CR ledger row) -> exit 9.
#   2. record: refused from a worker, follow-up needs all three attests.
#   3. a chief follow-up naming a key that does not exist -> exit 9.
#   4. a chief follow-up with three attests and a real key -> GO written.
#   5. a disposition at another head, a tampered row, fix-here -> exit 9.
#   6. a Critical needs a judge source whose GO verdict rules this head.
#   7. an Important on a trust-path PR needs a judge source too.
#
# Platform guard: POSIX bash 3.2+.
KP=HIMMEL
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
GOSH="$HERE/go.sh"
DISP="$HERE/cr-disposition.sh"
LA="$HERE/../../cr/ledger-append.sh"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY CHIEF_SESSION_NAME 2>/dev/null || true

tmp="$(mktemp -d "${TMPDIR:-/tmp}/cr-disp-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
scratch="/tmp/claude-$(id -u)"
[ -d "$scratch" ] || mkdir -m 700 "$scratch" || { echo "FAIL: cannot create $scratch" >&2; rm -rf "$tmp"; exit 1; }
evd="$(mktemp -d "$scratch/cr-disp-test.XXXXXX")" || { echo "FAIL: mktemp -d in $scratch failed" >&2; rm -rf "$tmp"; exit 1; }
trap 'rm -rf "$tmp" "$evd"' EXIT
tmp="$(cd "$tmp" && pwd)"
export HIMMEL_CEILINGS_LEDGER="$tmp/no-ceilings-ledger.tsv"
case "${HIMMEL_CEILINGS_LEDGER:-}" in "$tmp"/*) ;; *) echo "FAIL: the ceilings ledger is not pinned inside the temp dir"; exit 1 ;; esac
export HOME="$tmp/home"; mkdir -p "$HOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"

mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    "repo view --json nameWithOwner"*) printf 'o/r'; exit 0 ;;
esac
exit 91
STUB
cat > "$tmp/bin/jira" <<'STUB'
#!/usr/bin/env bash
[ "$1" = get ] && [ "$2" = @@KP@@-6352 ] && { printf '@@KP@@-6352\tBug\tTo Do\tt\n'; exit 0; }
echo "Issue does not exist" >&2; exit 1
STUB
sed -i.kpbak "s/@@KP@@/$KP/g" "$tmp/bin/jira"; rm -f "$tmp/bin/jira".kpbak  # prim-ok: test fixture placeholder fill
chmod +x "$tmp/bin/gh" "$tmp/bin/jira"
export PATH="$tmp/bin:$PATH"
export JIRA_CMD="$tmp/bin/jira"

# shellcheck source=scripts/handover/chief-kit/testlib-ready-pass.sh
# shellcheck disable=SC1091
. "$HERE/testlib-ready-pass.sh"
ready_pass_bin "$tmp/ready-bin"
export READY_STUB_PRED_KEYLESS=1
export PATH="$tmp/ready-bin:$PATH"
REPO="$tmp/repo"
git init -q "$REPO"
cd "$REPO" || { echo "FAIL: cd $REPO" >&2; exit 1; }
export HIMMEL_REPO="$REPO"
LEDGER="$(git rev-parse --path-format=absolute --git-common-dir)/cr-critic-scores.jsonl"

fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { grep -qF -e "$3" <<< "$2" && echo "ok - $1" || { echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); }; }

export USER_SLUG=u
VBUCKET="$(basename "$(dirname "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)")" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
VSCOPE="u/$VBUCKET"
verdict() {
  local vf="$1/$VSCOPE/verdicts/$2/${6:-$KP-1-judge-$2}.md" vmac wa="" hl=""
  mkdir -p "$1/$VSCOPE/verdicts/$2"
  [ -z "${8:-}" ] || wa="written-at: $8"$'\n\n'
  [ -z "${9:-}" ] || hl="$9"$'\n'
  printf '# VERDICT %s - judge\n\nwriter-session: native-fixture\n\n%s## Reason (scope asked)\n\nq\n\n## Verdict\n\n%s\n\npr: %s\nmodel: claude-opus-5-5\neffort: high\n%s\n%s\n\n## Evidence checked\n\n%s\n' \
    "$2" "$wa" "$3" "$4" "$hl" "${5:-reason}" "${7:-e}" > "$vf"
  # shellcheck disable=SC2094  # the read finishes before the append below
  vmac="$(bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$HERE/../../lib/go-gate.sh" "$VSCOPE" "$2" "$(basename "$vf" .md)" < "$vf")" || return 1  # read-sink-ok: the test's own verdict fixture under its temp dir
  printf 'mac: %s\n' "$vmac" >> "$vf"
}

BR=chore/acme-5647-config-ui-playwright-ci
FHEAD=1080d424a81d7cb754e1abd312fa3d87467863b7
SHA=$(ready_pass_repo "$REPO") || { echo "FAIL: ready_pass_repo" >&2; exit 1; }
SHA2=$(ready_pass_repo "$REPO" 2) || { echo "FAIL: ready_pass_repo" >&2; exit 1; }
export READY_STUB_HEAD="$SHA" READY_STUB_BRANCH="$BR"
check "ready-check's owner-review line over the ready-pass fixture" "$(ready_pass_owner_review)" "$READY_PASS_OWNER_LINE"
export READY_STUB_GQL_BRANCH=gql-other
ready_pass_ledger "$REPO" "$SHA"
defer_finding() {
  local dout dto="${5:-$KP-6352}"
  [ "$dto" != - ] || dto=""
  dout=$(CR_LEDGER="$LEDGER" bash "$LA" finding --branch "${4:-$BR}" --head "$FHEAD" --model gpt-6.1-sol --id "$1" \
    --severity "$2" --file scripts/config-ui/agui-web/src/main.tsx --line 23 --verdict deferred --reason-code pre-existing \
    --reason "Pre-existing production lifecycle defect outside approved e2e-only repair scope; chief-directed Bug follow-up verified and linked" \
    ${dto:+--deferred-to "$dto"} ${6:+--artifact "$6"} --fu-class hardening --fu-why no-check --text "$3" 2>&1) || {
    echo "FAIL: fixture finding $1 was not written: $dout" >&2; exit 1; }
}
defer_finding census-reset-1 imp "Fleet census rerender recreates source and resets active transcript"
HDIR="$tmp/root"; mkdir -p "$HDIR"
export HANDOVER_DIR="$HDIR"
gos() { rc=0; out="$(bash "$GOSH" --contract yes "$@" 2>&1)" || rc=$?; }
nogo() { check "$1 -> nothing written" "$(find "$HDIR/.locks" -type f ! -path '*/.locks/interaction/*' 2>/dev/null | wc -l | tr -d ' ')" "0"; }

gos 90 "$SHA"
check    "1: worker-deferred Important -> exit 9" "$rc" "9"
contains "1: names the finding at its head" "$out" "census-reset-1@$FHEAD"
nogo     "1: worker-deferred Important"

rc=0; HIMMEL_CONSOLE_LEG=1 bash "$DISP" record 90 "$SHA" "census-reset-1@$FHEAD" follow-up:"$KP"-6352 \
  --source chief --attest ci-green,no-data-loss,no-weakened-guard >/dev/null 2>&1 || rc=$?
check "2: record from a chief worker -> exit 3" "$rc" "3"
AGYW="$tmp/agy-chain"; mkdir -p "$AGYW/bin"
cp "$(command -v bash)" "$AGYW/bin/agy"
# shellcheck disable=SC2016  # the single quotes hold the chain command for a child shell
_as_agy() { "$AGYW/bin/agy" -c '"$@"; rc=$?; exit $rc' agy "$@"; }
# shellcheck disable=SC2016  # the single quotes hold the chain command for a child shell
[ "$(_as_agy bash -c '. "$1"; agy_lane_role; :' _ "$HERE/../../lib/go-gate.sh" 2>/dev/null)" = worker ] || { echo "FAIL: calibration: the worker chain does not print worker"; exit 1; }
rc=0; _as_agy bash "$DISP" record 90 "$SHA" "census-reset-1@$FHEAD" follow-up:"$KP"-6352 \
  --source chief --attest ci-green,no-data-loss,no-weakened-guard >/dev/null 2>&1 || rc=$?
check "2: record from an Antigravity worker -> exit 3" "$rc" "3"
rc=0; bash "$DISP" record 90 "$SHA" "census-reset-1@$FHEAD" follow-up:"$KP"-6352 \
  --source chief --attest ci-green,no-data-loss >/dev/null 2>&1 || rc=$?
check "2: follow-up with two attests -> exit 2" "$rc" "2"
rc=0; bash "$DISP" record 90 "$SHA" "nope-1@$FHEAD" fix-here --source chief >/dev/null 2>&1 || rc=$?
check "2: record for a finding not in the ledger -> exit 2" "$rc" "2"
check "2: refusals append nothing" "$(grep -c '"disposition"' "$LEDGER")" "0"

bash "$DISP" record 90 "$SHA" "census-reset-1@$FHEAD" follow-up:"$KP"-999999 \
  --source chief --attest ci-green,no-data-loss,no-weakened-guard >/dev/null 2>&1
gos 90 "$SHA"
check    "3: follow-up to a missing key -> exit 9" "$rc" "9"
contains "3: says the key does not exist" "$out" "$KP-999999 does not exist"
nogo     "3: missing key"

rc=0; CHIEF_SESSION_NAME=chief-x bash "$DISP" record 90 "$SHA" "census-reset-1@$FHEAD" follow-up:"$KP"-6352 \
  --source chief --attest no-weakened-guard --attest ci-green --attest no-data-loss >/dev/null 2>&1 || rc=$?
check "4: record follow-up with repeated --attest -> exit 0" "$rc" "0"
contains "4: the source names CHIEF_SESSION_NAME over its old name" "$(cat "$LEDGER")" "console:chief-x"
gos 90 "$SHA"
check "4: judged follow-up with three attests -> exit 0" "$rc" "0"
check "4: the GO is written (its path is go.sh's last line)" "${out##*$'\n'}" "$HDIR/.locks/go/90.$SHA"
rm -rf "$HDIR/.locks"

ready_pass_ledger "$REPO" "$SHA2"
READY_STUB_HEAD="$SHA2" gos 90 "$SHA2"
check "5: disposition recorded at another head -> exit 9" "$rc" "9"
cp "$LEDGER" "$tmp/ledger.bak"
sed -i.x 's/"disposition":"follow-up:'"$KP"'-6352"/"disposition":"follow-up:'"$KP"'-6353"/' "$LEDGER"
gos 90 "$SHA"
check    "5: an edited disposition row -> exit 9" "$rc" "9"
contains "5: names the bad mac" "$out" "mac"
cp "$tmp/ledger.bak" "$LEDGER"
bash "$DISP" record 90 "$SHA" "census-reset-1@$FHEAD" fix-here --source chief >/dev/null 2>&1
gos 90 "$SHA"
check    "5: a later fix-here on a still-deferred finding -> exit 9" "$rc" "9"
contains "5: says fix-here" "$out" "fix-here"
cp "$tmp/ledger.bak" "$LEDGER"
nogo     "5: refusals"

defer_finding codex-9 crit "A deferred Critical"
gos 90 "$SHA"
check "6: worker-deferred Critical -> exit 9" "$rc" "9"
bash "$DISP" record 90 "$SHA" "codex-9@$FHEAD" follow-up:"$KP"-6352 \
  --source chief --attest ci-green,no-data-loss,no-weakened-guard >/dev/null 2>&1
gos 90 "$SHA"
check    "6: chief follow-up on a Critical -> exit 9" "$rc" "9"
contains "6: says a judge must rule" "$out" "judge"
rc=0; bash "$DISP" record 90 "$SHA" "codex-9@$FHEAD" follow-up:"$KP"-6352 \
  --source judge:JD1 --attest ci-green,no-data-loss,no-weakened-guard >/dev/null 2>&1 || rc=$?
check "6: record judge source -> exit 0" "$rc" "0"
gos 90 "$SHA"
check "6: judge source with no GO verdict on this head -> exit 9" "$rc" "9"
verdict "$HDIR" JD1 "**GO** for head \`$SHA\`." 90
gos 90 "$SHA"
check    "6: a GO verdict that does not rule the finding -> exit 9" "$rc" "9"
contains "6: says the verdict does not rule it" "$out" "does not rule"
JDIR="$HDIR/$VSCOPE/verdicts/JD1"
{ cat "$JDIR/$KP-1-judge-JD1.md"; printf -- '- codex-9@%s follow-up:'"$KP"'-6352\n' "$FHEAD"; } > "$JDIR/forged.md"
verdict "$HDIR" JD1 "**GO** for head \`$SHA2\`." 90 "- codex-9@$FHEAD follow-up:$KP-6352" other
verdict "$HDIR" JD1 "**GO** for head \`$SHA\`." 91 "- codex-9@$FHEAD follow-up:$KP-6352" otherpr
gos 90 "$SHA"
check "6: a ruling only in an unsigned, other-head or other-PR file -> exit 9" "$rc" "9"
rm -f "$JDIR/forged.md" "$JDIR/other.md" "$JDIR/otherpr.md"
verdict "$HDIR" JD1 "**GO** for head \`$SHA\`." 90 reason evid "- codex-9@$FHEAD follow-up:$KP-6352"
gos 90 "$SHA"
check "6: a ruling only under Evidence checked -> exit 9" "$rc" "9"
rm -f "$JDIR/evid.md"
verdict "$HDIR" JD1 "**GO** for head \`$SHA\`." 90 "- codex-9@$FHEAD follow-up:$KP-6352"
gos 90 "$SHA"
check "6: judge source with a GO verdict ruling the finding -> exit 0" "$rc" "0"
rm -rf "$HDIR/.locks"

TA="$tmp/anchor"; TO="$tmp/origin.git"
git init -q --bare "$TO"; git init -q "$TA"
mkdir -p "$TA/scripts/lib"; cp "$HERE/../../lib/go-gate.sh" "$TA/scripts/lib/go-gate.sh"
mkdir -p "$TA/scripts/cr"
cp "$HERE/../../cr/impacted-suites.sh" "$HERE/../../cr/anchor-handoff.sh" "$TA/scripts/cr/"
cp "$HERE/../../lib/review-default-base.sh" "$TA/scripts/lib/"
git -C "$TA" add -A; git -C "$TA" -c user.name=t -c user.email=t@t commit -q -m init
git -C "$TA" remote add origin "$TO"; git -C "$TA" push -q origin HEAD:refs/heads/main 2>/dev/null
git -C "$TO" symbolic-ref HEAD refs/heads/main
export READY_CHECK_ANCHOR="$TA" READY_STUB_TRUST_FILE=scripts/lib/status-marker.sh
verdict "$HDIR" JT1 "**GO** for head \`$SHA\`." 90 "census-reset-1@$FHEAD follow-up:$KP-6352"
gos --trust-reviewed JT1 90 "$SHA"
check    "7: chief follow-up on a trust-path Important -> exit 9" "$rc" "9"
contains "7: names the trust path" "$out" "trust path"
bash "$DISP" record 90 "$SHA" "census-reset-1@$FHEAD" follow-up:"$KP"-6352 \
  --source judge:JT1 --attest ci-green,no-data-loss,no-weakened-guard >/dev/null 2>&1
gos --trust-reviewed JT1 90 "$SHA"
check "7: judge follow-up on a trust-path Important -> exit 0" "$rc" "0"
unset READY_CHECK_ANCHOR READY_STUB_TRUST_FILE

defer_finding ledger-gap-1 imp "Ledger amend rows carry no authentication"
CR_LEDGER="$LEDGER" bash "$LA" amend --head "$FHEAD" --id ledger-gap-1 --set "reason=cutover row" \
  --reason "first signed amend" >/dev/null 2>&1 || { echo "FAIL: fixture signed amend was not written" >&2; exit 1; }
unsigned_amend() {
  CR_LEDGER="$LEDGER" bash "$LA" amend --head "$FHEAD" --id ledger-gap-1 --set "$1" ${2:+--set "$2"} \
    --reason "hand-written" >/dev/null 2>&1 || { echo "FAIL: fixture amend was not written" >&2; exit 1; }
  sed -i.x '$ s/,"amend_mac":"[0-9a-f]*"//' "$LEDGER"
}
unsigned_amend verdict=disproved reason_code=wrong
out="$(bash "$DISP" check 90 "$SHA" 2>&1)"
contains "8: an unsigned disproved amend leaves it open" "$out" "[OPEN] imp ledger-gap-1@$FHEAD"
unsigned_amend severity=sug
out="$(bash "$DISP" check 90 "$SHA" 2>&1)"
contains "8: an unsigned severity downgrade leaves it open" "$out" "[OPEN] imp ledger-gap-1@$FHEAD"
CR_LEDGER="$LEDGER" bash "$LA" amend --head "$FHEAD" --id ledger-gap-1 --set verdict=disproved --set reason_code=wrong \
  --reason "the rows are signed now" >/dev/null 2>&1 || { echo "FAIL: fixture signed disproval was not written" >&2; exit 1; }
out="$(bash "$DISP" check 90 "$SHA" 2>&1)"
check "8: a signed disproved amend clears it" "$(grep -c 'ledger-gap-1@' <<< "$out")" "0"

defer_finding adopt-9 crit "A deferred Critical on an adopter PR"
printf 'class: other\nclass-reason: fixture\n- adopt-9@%s follow-up:'"$KP"'-6352\n\n## Evidence checked\n\n- read the diff\n' "$FHEAD" > "$evd/adopt-ev.md"
bash "$DISP" record 90 "$SHA" "adopt-9@$FHEAD" follow-up:"$KP"-6352 \
  --source judge:JA1 --attest ci-green,no-data-loss,no-weakened-guard >/dev/null 2>&1
wvout=$(env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_RELAY HANDOVER_DIR="$HDIR" CLAUDE_CODE_SESSION_ID=sess-judge \
  bash "$HERE/write-verdict.sh" JA1 GO "$SHA" --pr 90 --repo o/other-repo --model claude-opus-5-5 --effort high --evidence-file "$evd/adopt-ev.md" 2>&1) \
  || { echo "FAIL: cannot write the adopter verdict: $wvout" >&2; fails=$((fails+1)); }
rc=0; out="$(bash "$DISP" check 90 "$SHA" 2>&1)" || rc=$?
contains "9: without --repo the adopter bucket is not read" "$out" "[OPEN] crit adopt-9@$FHEAD"
check "9: without --repo the check fails" "$([ "$rc" -ne 0 ] && echo nonzero || echo zero)" nonzero
rc=0; out="$(bash "$DISP" check 90 "$SHA" --repo o/other-repo 2>&1)" || rc=$?
contains "9: --repo finds the GO in the adopter bucket" "$out" "[OK] crit adopt-9@$FHEAD"
check "9: --repo leaves the adopter finding out of the open set" "$(grep -c '\[OPEN\] crit adopt-9@' <<< "$out")" 0
rc=0; out="$(bash "$DISP" check 90 "$SHA" --repo o/third-repo 2>&1)" || rc=$?
contains "9: --repo of another repo does not read it" "$out" "[OPEN] crit adopt-9@$FHEAD"
check "9: another repo's check fails" "$([ "$rc" -ne 0 ] && echo nonzero || echo zero)" nonzero

gh_stub() {
  { printf '#!/usr/bin/env bash\n'
    if [ -n "$2" ]; then printf 'echo %q >&2; exit 1\n' "$2"; else printf 'printf "%%s\\n" %q; exit 0\n' "$BR"; fi
  } > "$tmp/bin/$1"
  chmod +x "$tmp/bin/$1"
}
gh_stub gh-rl-gql  "GraphQL: API rate limit already exceeded for user ID 1. (RATE_LIMIT)"
gh_stub gh-rl-rest "gh: HTTP 403: API rate limit exceeded for user ID 1."
gh_stub gh-other   "GraphQL: Could not resolve to a PullRequest with the number of 90."
gh_stub gh-ok      ""
export HIMMEL_QUOTA_DIR="$tmp/quota-crd"
for stub in gh-rl-gql gh-rl-rest; do
  rc=0; out="$(GH_CMD="$tmp/bin/$stub" bash "$DISP" check 90 "$SHA" 2>&1)" || rc=$?
  check    "10: $stub -> exit 2" "$rc" "2"
  contains "10: $stub names a GitHub rate limit" "$out" "GitHub rate limit"
  contains "10: $stub says to retry after the quota returns" "$out" "retry after the quota returns"
  check    "10: $stub is not the unreadable-branch line" "$(grep -c "cannot read PR" <<< "$out")" "0"
done
rc=0; out="$(GH_CMD="$tmp/bin/gh-other" bash "$DISP" check 90 "$SHA" 2>&1)" || rc=$?
check    "10: an unrelated gh failure -> exit 2" "$rc" "2"
contains "10: an unrelated gh failure keeps the old line" "$out" "cr-disposition: cannot read PR #90's head branch"
check    "10: an unrelated gh failure is not called a rate limit" "$(grep -c "rate limit" <<< "$out")" "0"
rc=0; out="$(GH_CMD="$tmp/bin/gh-ok" bash "$DISP" check 90 "$SHA" 2>&1)" || rc=$?
contains "10: a gh success reaches the check" "$out" "[OPEN] crit adopt-9@$FHEAD"
check    "10: a gh success prints neither head-branch line" "$(grep -c "cannot read PR\|rate limit" <<< "$out")" "0"

mkers() { find "$HIMMEL_QUOTA_DIR/blocked" -type f ! -name '.lock*' 2>/dev/null | wc -l | tr -d ' '; }
rm -rf "$HIMMEL_QUOTA_DIR"
rc=0; out="$(GH_CMD="$tmp/bin/gh-rl-gql" bash "$DISP" check 90 "$SHA" 2>&1)" || rc=$?
check    "11: a refused read -> exit 2" "$rc" "2"
contains "11: a refused read prints the QUOTA-PAUSE line" "$out" "QUOTA-PAUSE github graphql token=main"
contains "11: the line says nothing was judged" "$out" "nothing-was-judged"
check    "11: a refused read leaves one marker keyed <pr>.<head>" "$(find "$HIMMEL_QUOTA_DIR/blocked" -type f -name "90.$SHA" | wc -l | tr -d ' ')" "1"
contains "11: the marker names the reason" "$(cat "$HIMMEL_QUOTA_DIR/blocked/90.$SHA")" "reason=rate-limit"
contains "11: the marker names the bucket" "$(cat "$HIMMEL_QUOTA_DIR/blocked/90.$SHA")" "buckets=graphql"
mk_first=$(sed -n 's/^first_epoch=//p' "$HIMMEL_QUOTA_DIR/blocked/90.$SHA")
sleep 1
GH_CMD="$tmp/bin/gh-rl-rest" bash "$DISP" check 90 "$SHA" >/dev/null 2>&1
check    "11: a second writer keeps first_epoch" "$(sed -n 's/^first_epoch=//p' "$HIMMEL_QUOTA_DIR/blocked/90.$SHA")" "$mk_first"
check    "11: a second writer leaves one marker" "$(mkers)" "1"
rm -rf "$HIMMEL_QUOTA_DIR"
rc=0; out="$(GH_CMD="$tmp/bin/gh-rl-gql" bash "$DISP" record 90 "$SHA" "adopt-9@$FHEAD" fix-here --source chief 2>&1)" || rc=$?
check    "11: record on a refused read is exit 2" "$rc" "2"
check    "11: record leaves no marker (only check does)" "$(mkers)" "0"
rc=0; out="$(GH_CMD="$tmp/bin/gh-other" bash "$DISP" check 90 "$SHA" 2>&1)" || rc=$?
check    "11: an unrelated gh failure leaves no marker" "$(mkers)" "0"
check    "11: an unrelated gh failure prints no quota line" "$(grep -c 'QUOTA-PAUSE\|GH-STALL' <<< "$out" | tr -d ' ')" "0"
rc=0; out="$(bash "$DISP" check x1 "$SHA" 2>&1)" || rc=$?
check    "11: a usage error leaves no marker" "$(mkers)" "0"
printf '%s\n' '#!/usr/bin/env bash' 'echo "API rate limit exceeded in the PR body"' 'echo "boom" >&2' 'exit 1' > "$tmp/bin/gh-stdout-rl"
chmod +x "$tmp/bin/gh-stdout-rl"
rc=0; out="$(GH_CMD="$tmp/bin/gh-stdout-rl" bash "$DISP" check 90 "$SHA" 2>&1)" || rc=$?
check    "11: a rate-limit phrase on stdout alone is not a rate limit" "$(mkers)" "0"
printf '%s\n' '#!/usr/bin/env bash' 'exec sleep 60' > "$tmp/bin/gh-hung"
chmod +x "$tmp/bin/gh-hung"
t0=$SECONDS
rc=0; out="$(CR_DISPOSITION_GH_TIMEOUT=2 GH_CMD="$tmp/bin/gh-hung" bash "$DISP" check 90 "$SHA" 2>&1)" || rc=$?
check    "11: a hung read ends in exit 2" "$rc" "2"
check    "11: a hung read is cut within the bound" "$([ $((SECONDS - t0)) -le 12 ] && echo yes || echo no)" "yes"
contains "11: a hung read prints the GH-STALL line" "$out" "GH-STALL github read timed out after 2s"
check    "11: a hung read prints no false cause" "$(grep -c "cannot read PR" <<< "$out" | tr -d ' ')" "0"
check    "11: a hung read leaves one marker" "$(mkers)" "1"
contains "11: the stall marker names the reason" "$(cat "$HIMMEL_QUOTA_DIR/blocked/90.$SHA")" "reason=stall"

mkdir -p "$tmp/t11bin" "$tmp/t11root" "$tmp/t11noroot"
printf 'himmel_github_token_vm2=ghp_CRDREAD0123456789\n' > "$tmp/t11root/.env"
: > "$tmp/t11noroot/.env"
cat > "$tmp/t11bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    "pr view "*"--json headRefName"*)
        printf '%s %s %s %s\n' "${GH_TOKEN:-main}" "$1" "$2" "$3" >> "$T11_LOG"
        case "${T11_MODE:-ok}" in
            hung) exec sleep 60 ;;
            rl) echo 'GraphQL: API rate limit already exceeded for user ID 1. (RATE_LIMIT)' >&2; exit 1 ;;
        esac
        printf '%s\n' "$READY_STUB_BRANCH"; exit 0 ;;
esac
exec "$T11_NEXT" "$@"
STUB
chmod +x "$tmp/t11bin/gh"
t11() {
  local root="$1"; shift
  : > "$tmp/t11.log"
  rc=0; out="$(env -u GH_CMD -u himmel_github_token_vm2 "$@" PATH="$tmp/t11bin:$PATH" T11_NEXT="$tmp/ready-bin/gh" T11_LOG="$tmp/t11.log" \
    GH_READ_ENV_ROOT="$root" bash "$DISP" check 90 "$SHA" 2>&1)" || rc=$?
}
rm -rf "$HIMMEL_QUOTA_DIR"
t11 "$tmp/t11root"
contains "12: a read on the read token reaches the check" "$out" "[OPEN] crit adopt-9@$FHEAD"
check    "12: the head-branch read goes out on the read token" "$(cat "$tmp/t11.log")" "ghp_CRDREAD0123456789 pr view 90"
t0=$SECONDS
t11 "$tmp/t11root" T11_MODE=hung CR_DISPOSITION_GH_TIMEOUT=2
check    "12: a hung read on the read token ends in exit 2" "$rc" "2"
check    "12: and is cut within the bound" "$([ $((SECONDS - t0)) -le 12 ] && echo yes || echo no)" "yes"
contains "12: its GH-STALL line names the read token" "$out" "GH-STALL github read timed out after 2s token=read caller=cr-disposition.sh"
rm -rf "$HIMMEL_QUOTA_DIR"
t11 "$tmp/t11root" T11_MODE=rl
check    "12: a read refused on both tokens is exit 2" "$rc" "2"
check    "12: the refused read token falls back to main once (a gate)" "$(tr '\n' '|' < "$tmp/t11.log")" "ghp_CRDREAD0123456789 pr view 90|main pr view 90|"
contains "12: the QUOTA-PAUSE line names main, the token that refused last" "$out" "QUOTA-PAUSE github graphql token=main"
contains "12: the marker carries both routes" "$(cat "$HIMMEL_QUOTA_DIR/blocked/90.$SHA" 2>/dev/null)" "routes=main,read"
t11 "$tmp/t11noroot"
contains "12 RED control: with no read token configured the check still runs" "$out" "[OPEN] crit adopt-9@$FHEAD"
check    "12 RED control: the head-branch read goes out on main, as today" "$(cat "$tmp/t11.log")" "main pr view 90"

mkdir -p "$tmp/t13bin" "$tmp/foreign"; git init -q "$tmp/foreign"
cat > "$tmp/t13bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in "pr view "*"--json headRefName"*) pwd -P > "$T13_LOG" ;; esac
exec "$T13_NEXT" "$@"
STUB
chmod +x "$tmp/t13bin/gh"
: > "$tmp/t13.log"
rc=0; out="$(cd "$tmp/foreign" && env -u GH_CMD -u himmel_github_token_vm2 PATH="$tmp/t13bin:$PATH" T13_NEXT="$tmp/ready-bin/gh" T13_LOG="$tmp/t13.log" \
  GH_READ_ENV_ROOT="$tmp/t11noroot" bash "$DISP" check 90 "$SHA" 2>&1)" || rc=$?
contains "13: from another repo's folder the gated checkout's ledger is read" "$out" "[OPEN] crit adopt-9@$FHEAD"
check    "13: the head-branch read runs in the gated checkout" "$(cat "$tmp/t13.log")" "$(cd "$REPO" && pwd -P)"

D1FIX="$HERE/fixtures/cr-disposition/d1-ruling-line.txt"
VD="$HDIR/$VSCOPE/verdicts"
FUKEY=$KP-6352
OTHERKEY=$KP-6353
d1() { sed -e "s/<fid>/$1/" -e "s/<fhead>/$FHEAD/" -e "s/@@KP@@/$KP/" "$D1FIX"; }
export READY_STUB_BRANCH=t14
defer_finding t14-imp imp "A deferred Important on a trust path" t14
defer_finding t14-crit crit "A deferred Critical on a trust path" t14
cp "$LEDGER" "$tmp/ledger.bak14"
D1BOTH="$(d1 t14-imp)"$'\n'"$(d1 t14-crit)"
t14_reset() {
  [ ! -d "$VD" ] || chmod 755 "$VD"
  cp "$tmp/ledger.bak14" "$LEDGER"
  rm -rf "$VD"/JV* "$HDIR/.locks"
  export READY_STUB_BRANCH=t14 READY_CHECK_ANCHOR="$TA" READY_STUB_TRUST_FILE=scripts/lib/env-alias.sh \
    READY_PASS_JIRA_NEXT="$tmp/bin/jira" HANDOVER_DIR="$HDIR"
  verdict "$HDIR" JV1 "**GO** for head \`$SHA\`." 93
}
chk() { rc=0; out="$(bash "$DISP" check "$@" 2>&1)" || rc=$?; }
wv() {
  local wvout
  wvout=$(env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_RELAY HANDOVER_DIR="$HDIR" CLAUDE_CODE_SESSION_ID=sess-judge \
    bash "$HERE/write-verdict.sh" "$1" GO "$SHA" --pr "$2" --model claude-opus-5-5 --effort high --evidence-file "$3" 2>&1) \
    || { echo "FAIL - cannot write verdict $1: $wvout"; fails=$((fails+1)); }
}
printf '%s\n\n## Evidence checked\n\n- read the diff\n' "$D1BOTH" > "$evd/jv2-ev.md"
jv2() { wv JV2 93 "$evd/jv2-ev.md"; }
chief_rows() {
  local f
  for f in t14-imp t14-crit; do
    bash "$DISP" record 93 "$SHA" "$f@$FHEAD" follow-up:"$KP"-6352 --source chief \
      --attest ci-green,no-data-loss,no-weakened-guard >/dev/null 2>&1 || { echo "FAIL - chief row for $f not recorded"; fails=$((fails+1)); }
  done
}
both_open() {
  contains "$1: t14-imp stays open" "$out" "[OPEN] imp t14-imp@$FHEAD"
  contains "$1: t14-crit stays open" "$out" "[OPEN] crit t14-crit@$FHEAD"
}
one_line() {
  check    "$1: the output is one line" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "1"
  contains "$1: it names $2" "$out" "$2"
  contains "$1: it says it is not a GitHub wait" "$out" "(not a GitHub wait"
}
gofile() { find "$HDIR/.locks/go" -type f 2>/dev/null | wc -l | tr -d ' '; }

t14_reset
gos --trust-reviewed JV1 93 "$SHA"
check "14 NC: a GO that rules nothing -> go.sh exit 9" "$rc" "9"
both_open "14 NC"
nogo  "14 NC"
chk 93 "$SHA" --trust-path yes
for f in imp:t14-imp crit:t14-crit; do
  contains "14 NC: ${f#*:}'s reason names the ruling line (R5-F45)" "$out" \
    "[OPEN] ${f%%:*} ${f#*:}@$FHEAD: no disposition row at this head; no judge GO at this head carries $(d1 "${f#*:}") (brief the judge with the deferred key)"
done

t14_reset; jv2
gos --trust-reviewed JV2 93 "$SHA"
check "14 R1: a judge GO through the real writer ruling both -> go.sh exit 0" "$rc" "0"
check "14 R1: the GO file is written" "$([ -f "$HDIR/.locks/go/93.$SHA" ] && gofile)" "1"
chk 93 "$SHA" --trust-path yes
contains "14 R1: t14-imp is cleared by JV2" "$out" "[OK] imp t14-imp@$FHEAD: follow-up:$KP-6352 (verdict:JV2)"
contains "14 R1: t14-crit is cleared by JV2" "$out" "[OK] crit t14-crit@$FHEAD: follow-up:$KP-6352 (verdict:JV2)"

t14_reset; jv2
gos --trust-reviewed JV1 93 "$SHA"
check "14 R1b: JV2 rules them while go.sh trusts JV1 -> exit 0" "$rc" "0"

t14_reset; chief_rows
gos --trust-reviewed JV1 93 "$SHA"
check    "14 R2: a chief coverage row clears no trust-path Important or Critical (the bounded exception) -> exit 9" "$rc" "9"
contains "14 R2: names the trust path" "$out" "trust path"
both_open "14 R2"
nogo     "14 R2"

t14_reset; jv2
mkdir -p "$VD/JV4"; mv "$VD/JV2"/*.md "$VD/JV4/"; rm -rf "$VD/JV2"
gos --trust-reviewed JV1 93 "$SHA"
check "14 R3: JV2's record moved under JV4 -> exit 9" "$rc" "9"
both_open "14 R3"

for c in a b c d e f; do
  t14_reset
  case "$c" in
    a) verdict "$HDIR" JV3a "**GO** for head \`$SHA\`." 93 "delta: no-op"$'\n'"$D1BOTH" ;;
    b) verdict "$HDIR" JV3b "**GO** for head \`$SHA\`." 94 "$D1BOTH" ;;
    c) verdict "$HDIR" JV3c "**GO** for head \`$SHA2\`." 93 "$D1BOTH" ;;
    d) verdict "$HDIR" JV3d "**GO** for head \`$SHA\`." 93 reason evid "$D1BOTH" ;;
    e) verdict "$HDIR" JV3e "**GO** for head \`$SHA\`." 93 "$D1BOTH"
       verdict "$HDIR" JV3e "**GO** for head \`$SHA\`." 94 reason sibling ;;
    f) verdict "$HDIR" JV3f "**GO** for head \`$SHA\`." 93 "delta-scope: x"$'\n'"$D1BOTH" ;;
  esac
  chk 93 "$SHA" --trust-path yes
  check "14 R4 ($c): a signed record that is not a GO for this PR and head clears nothing -> exit 1" "$rc" "1"
  both_open "14 R4 ($c)"
done
t14_reset
verdict "$HDIR" JV3ok "**GO** for head \`$SHA\`." 93 "$D1BOTH"
chk 93 "$SHA" --trust-path yes
check    "14 R4 control: the same signed record for PR 93 at the head -> exit 0" "$rc" "0"
contains "14 R4 control: t14-imp cleared" "$out" "[OK] imp t14-imp@$FHEAD: follow-up:$KP-6352 (verdict:JV3ok)"
contains "14 R4 control: t14-crit cleared" "$out" "[OK] crit t14-crit@$FHEAD: follow-up:$KP-6352 (verdict:JV3ok)"

for c in legacy two-attests reordered; do
  t14_reset
  case "$c" in
    legacy)      r5=$(printf '%s\n' "$D1BOTH" | sed 's/ attest:.*//') ;;
    two-attests) r5=$(printf '%s\n' "$D1BOTH" | sed 's/,no-weakened-guard$//') ;;
    reordered)   r5=$(printf '%s\n' "$D1BOTH" | sed 's/attest:ci-green,no-data-loss,/attest:no-data-loss,ci-green,/') ;;
  esac
  verdict "$HDIR" JV5 "**GO** for head \`$SHA\`." 93 "$r5"
  chk 93 "$SHA" --trust-path yes
  check "14 R5 ($c): not the D1 form -> exit 1" "$rc" "1"
  both_open "14 R5 ($c)"
done
t14_reset
verdict "$HDIR" JV5 "**GO** for head \`$SHA\`." 93 "- $(d1 t14-imp)"$'\n'"- $(d1 t14-crit)"
chk 93 "$SHA" --trust-path yes
check "14 R5 control: the D1 form after '- ' -> exit 0" "$rc" "0"
t14_reset
verdict "$HDIR" JV5 "**GO** for head \`$SHA\`." 93 reason later "e"$'\n\n'"## Verdict"$'\n\n'"$D1BOTH"
chk 93 "$SHA" --trust-path yes
check "14 R5b: the D1 lines under a second ## Verdict heading in the evidence -> exit 1" "$rc" "1"
both_open "14 R5b"

carry_tree() {
  local idx="$tmp/carry.index" blob
  blob=$(printf '%s\n' "$3" | git -C "$REPO" hash-object -w --stdin)
  GIT_INDEX_FILE="$idx" git -C "$REPO" read-tree "$1"
  GIT_INDEX_FILE="$idx" git -C "$REPO" update-index --add --cacheinfo "100644,$blob,$2"
  GIT_INDEX_FILE="$idx" git -C "$REPO" write-tree
}
carry_commit() { git -C "$REPO" -c user.email=t@t -c user.name=t commit-tree -m c "$@"; }
OLDMAIN=$(git -C "$REPO" rev-parse refs/remotes/origin/main)
NEWMAIN=$(carry_commit -p "$SHA" "$(carry_tree "$SHA" scripts/ci/ci-trust-paths.txt '^scripts/ci/')")
git -C "$REPO" update-ref refs/remotes/origin/main "$NEWMAIN"
carried() {
  t14_reset
  verdict "$HDIR" JV7 "**GO** for head \`$SHA\`." 93 "$D1BOTH" "" e "2026-12-01T00:00:00Z"
  verdict "$HDIR" JV7 "**GO** for head \`$1\`." 93 "" "delta-noop-$1" e "" "delta: no-op"$'\n'"delta-judged: $SHA"$'\n'"delta-class: none"
  chk 93 "$1" --trust-path yes
}
carried "$(carry_commit -p "$SHA" -p "$NEWMAIN" "$NEWMAIN^{tree}")"
check    "14 R5c: over a clean merge of main the judged record's D1 lines count -> exit 0" "$rc" "0"
contains "14 R5c: t14-imp is cleared" "$out" "[OK] imp t14-imp@$FHEAD: follow-up:$KP-6352"
MERGED=$(carry_commit -p "$SHA" -p "$NEWMAIN" "$NEWMAIN^{tree}")
carried "$(carry_commit -p "$MERGED" "$MERGED^{tree}")"
check "14 R5d: a commit of our own after the merge -> exit 1" "$rc" "1"
both_open "14 R5d"
carried "$(carry_commit -p "$SHA" -p "$NEWMAIN" "$(carry_tree "$NEWMAIN" extra x)")"
check "14 R5e: a merge with a line of ours added -> exit 1" "$rc" "1"
both_open "14 R5e"
git -C "$REPO" update-ref refs/remotes/origin/main "$OLDMAIN"

t14_reset
for f in t14-imp t14-crit; do bash "$DISP" record 93 "$SHA" "$f@$FHEAD" fix-here --source chief >/dev/null 2>&1; done
jv2
gos --trust-reviewed JV2 93 "$SHA"
check    "14 R6 (a): a fix-here row stays open whatever JV2 rules -> exit 9" "$rc" "9"
contains "14 R6 (a): says fix-here" "$out" "[OPEN] imp t14-imp@$FHEAD: the ruling is fix-here"
nogo     "14 R6 (a)"
t14_reset
bash "$DISP" record 93 "$SHA" "t14-imp@$FHEAD" follow-up:"$KP"-6352 --source chief \
  --attest ci-green,no-data-loss,no-weakened-guard >/dev/null 2>&1
tail -n 1 "$LEDGER" | sed 's/,"mac":"[0-9a-f]*"//' > "$tmp/unsigned14.jsonl"
check "14 R6 (b): the raw row carries no mac" "$(grep -c '"mac"' "$tmp/unsigned14.jsonl")" "0"
cat "$tmp/unsigned14.jsonl" >> "$LEDGER"
jv2
gos --trust-reviewed JV2 93 "$SHA"
check    "14 R6 (b): an unsigned latest row stays open whatever JV2 rules -> exit 9" "$rc" "9"
contains "14 R6 (b): says no valid mac" "$out" "[OPEN] imp t14-imp@$FHEAD: its disposition row carries no valid mac"

t14_reset
printf '%s\n%s\n\n## Evidence checked\n\n- read the diff\n' "$(d1 t14-imp | sed "s/$FUKEY/$OTHERKEY/")" "$(d1 t14-crit)" > "$evd/r7-ev.md"
wv JV2 93 "$evd/r7-ev.md"
gos --trust-reviewed JV2 93 "$SHA"
check "14 R7 (a): a ruling for another key -> exit 9" "$rc" "9"
chk 93 "$SHA" --trust-path yes
contains "14 R7 (a): the reason names both keys" "$out" "judge JV2 rules follow-up:$KP-6353 but the finding is deferred to $KP-6352"
t14_reset; jv2
printf '#!/usr/bin/env bash\nexit 1\n' > "$tmp/bin/jira-miss"; chmod +x "$tmp/bin/jira-miss"
READY_PASS_JIRA_NEXT="$tmp/bin/jira-miss" gos --trust-reviewed JV2 93 "$SHA"
check    "14 R7 (b): the ruled key is not in Jira -> exit 9" "$rc" "9"
contains "14 R7 (b): says the key does not exist" "$out" "$KP-6352 does not exist"
t14_reset
defer_finding t14-nokey imp "A deferral with no follow-up ticket" t14n -
verdict "$HDIR" JV2 "**GO** for head \`$SHA\`." 93 "$(d1 t14-nokey)"
rc=0; out="$(READY_STUB_BRANCH=t14n bash "$DISP" check 93 "$SHA" --trust-path yes 2>&1)" || rc=$?
check    "14 R7 (c): a deferral with no deferred_to gets no verdict route -> exit 1" "$rc" "1"
contains "14 R7 (c): it stays open" "$out" "[OPEN] imp t14-nokey@$FHEAD"

t14_reset
defer_finding t14-spec imp "A spec critic finding sharing the head" t14 "$KP"-6352 spec
printf '%s\n%s\n\n## Evidence checked\n\n- read the diff\n' "$D1BOTH" "$(d1 t14-spec)" > "$evd/r14-ev.md"
wv JV2 93 "$evd/r14-ev.md"
chk 93 "$SHA" --trust-path yes
check    "14 R14: a ruling never clears a spec finding -> exit 1" "$rc" "1"
contains "14 R14: t14-spec stays open" "$out" "[OPEN] imp t14-spec@$FHEAD"
contains "14 R14: the diff Important is cleared" "$out" "[OK] imp t14-imp@$FHEAD: follow-up:$KP-6352 (verdict:JV2)"
contains "14 R14: the diff Critical is cleared" "$out" "[OK] crit t14-crit@$FHEAD: follow-up:$KP-6352 (verdict:JV2)"

t14_reset; jv2
verdict "$HDIR" JV7 "**GO** for head \`$SHA2\`." 93
printf '\0' >> "$VD/JV7/$KP-1-judge-JV7.md"
chk 93 "$SHA" --trust-path yes
check   "14 R8 (a): a NUL-bearing record under a listed qid -> exit 2" "$rc" "2"
one_line "14 R8 (a)" "$VD/JV7/$KP-1-judge-JV7.md"
gos --trust-reviewed JV2 93 "$SHA"
check   "14 R8 (f): through go.sh -> exit 11" "$rc" "11"
t14_reset; jv2
verdict "$HDIR" JV7 "**GO** for head \`$SHA2\`." 93
: > "$VD/JV7/empty.md"
chk 93 "$SHA" --trust-path yes
check   "14 R8 (b): an empty record beside a listed one -> exit 2" "$rc" "2"
one_line "14 R8 (b)" "$VD/JV7/empty.md"
t14_reset; jv2
rc=0; out="$(HANDOVER_DIR="$tmp/missing" bash "$DISP" check 93 "$SHA" --trust-path yes 2>&1)" || rc=$?
check   "14 R8 (c): an unresolved handover root -> exit 2" "$rc" "2"
one_line "14 R8 (c)" "handover-path: HANDOVER_DIR is set but is not a directory"
check "14 R8 (c): the missing path is omitted" "$(grep -cF -e "$tmp/missing" <<< "$out")" "0"
t14_reset; jv2
chk 93 "$SHA" --trust-path yes --repo -bad/x
check   "14 R8 (d): a repo with no verdict scope -> exit 2" "$rc" "2"
one_line "14 R8 (d)" "-bad/x"
t14_reset
verdict "$HDIR" JV7 "**GO** for head \`$SHA\`." 93 "$D1BOTH"
sed -i.x '$ s/^mac: .*/mac: 0000000000000000000000000000000000000000000000000000000000000000/' "$VD/JV7/$KP-1-judge-JV7.md"
rm -f "$VD/JV7/$KP-1-judge-JV7.md.x"
chk 93 "$SHA" --trust-path yes
check "14 R8 (e): the ruling only in a record whose mac fails -> exit 1 (the qid is dropped)" "$rc" "1"
both_open "14 R8 (e)"
if [ "$(id -u)" -eq 0 ]; then
  echo "SKIP - 14 R8 (g): root reads a mode-000 directory"
else
  t14_reset; jv2
  chmod 000 "$VD"
  chk 93 "$SHA" --trust-path yes
  chmod 755 "$VD"
  check   "14 R8 (g): an unreadable verdicts directory -> exit 2" "$rc" "2"
  one_line "14 R8 (g)" "$VD"
fi
t14_reset; jv2
verdict "$HDIR" JV8 "**NO-GO** for head \`deadbeefdeadbeefdeadbeefdeadbeefdeadbeef\`." 93
chk 93 "$SHA" --trust-path yes
check   "14 R8 (h): a NO-GO at a head the checkout cannot order -> exit 2" "$rc" "2"
one_line "14 R8 (h)" "deadbeef"
t14_reset
printf '%s\r\n%s\r\n\r\n## Evidence checked\r\n\r\n- read the diff\r\n' "$(d1 t14-imp)" "$(d1 t14-crit)" > "$evd/r15-ev.md"
wv JV2 93 "$evd/r15-ev.md"
chk 93 "$SHA" --trust-path yes
check "14 R15: a CRLF evidence file still rules both (the mac is over the raw bytes) -> exit 0" "$rc" "0"

t14_reset; jv2
verdict "$HDIR" JV8 "**NO-GO** for head \`$SHA\`." 93
chk 93 "$SHA" --trust-path yes
check    "14 R10 (a): a judge's NO-GO at the head vetoes the ruling -> exit 1" "$rc" "1"
contains "14 R10 (a): the reason names JV8's NO-GO" "$out" "judge JV8 holds a NO-GO for PR 93 at or after $SHA"
t14_reset; jv2
DESC=$(GIT_AUTHOR_DATE="@2 +0000" GIT_COMMITTER_DATE="@2 +0000" git -C "$REPO" -c user.name=t -c user.email=t@example.com \
  commit-tree -p "$SHA" -m d "$SHA^{tree}")
verdict "$HDIR" JV8 "**NO-GO** for head \`$DESC\`." 93
chk 93 "$SHA" --trust-path yes
check "14 R10 (b): a NO-GO at a descendant of the head vetoes it -> exit 1" "$rc" "1"
both_open "14 R10 (b)"

T1_14=2026-11-01T00:00:00Z T2_14=2026-11-02T00:00:00Z
k14() {
  rm -rf "$VD/JVK"
  verdict "$HDIR" JVK "**NO-GO** for head \`$SHA\`." 93 reason judge e "$T1_14" "nogo-cause: ci"
  KS14=$(bash -c '. "$1"; _go_sha256 < "$2"' _ "$HERE/../../lib/go-gate.sh" "$VD/JVK/judge.md")
}
t14_reset; k14
verdict "$HDIR" JVJ "**GO** for head \`$SHA\`." 93 "$D1BOTH" judge e "$T2_14" "supersedes: JVK/judge:$KS14"
chk 93 "$SHA" --trust-path yes
check    "14 R14 (a): J's ruling counts when J's GO names K's ci same-head NO-GO -> exit 0" "$rc" "0"
contains "14 R14 (a): t14-imp is cleared by JVJ" "$out" "[OK] imp t14-imp@$FHEAD: follow-up:$KP-6352 (verdict:JVJ)"
t14_reset; k14
verdict "$HDIR" JVJ "**GO** for head \`$SHA\`." 93 "$D1BOTH" judge e "$T2_14"
chk 93 "$SHA" --trust-path yes
check    "14 R14 (b): J's ruling is refused when J's GO names nothing -> exit 1" "$rc" "1"
contains "14 R14 (b): the reason names K's NO-GO" "$out" "judge JVK holds a NO-GO for PR 93 at or after $SHA"
both_open "14 R14 (b)"
t14_reset; k14
verdict "$HDIR" JVJ "**GO** for head \`$SHA\`." 93 reason judge e "$T2_14" "supersedes: JVK/judge:$KS14"
verdict "$HDIR" JVL "**GO** for head \`$SHA\`." 93 "$D1BOTH" judge e "$T2_14"
chk 93 "$SHA" --trust-path yes
check    "14 R14 (c): L's ruling is refused while K's NO-GO stands for L, though J's GO names it -> exit 1" "$rc" "1"
both_open "14 R14 (c)"
t14_reset; k14
verdict "$HDIR" JVJ "**GO** for head \`$SHA\`." 93 "$D1BOTH" judge e "$T2_14" "supersedes: JVK/judge:$KS14"$'\n'"supersedes: JVK/judge"
chk 93 "$SHA" --trust-path yes
check    "14 R14 (d): J's GO with a malformed signed supersedes: line -> exit 2" "$rc" "2"
contains "14 R14 (d): it says it is not a GitHub wait" "$out" "(not a GitHub wait"
rm -rf "$VD/JVK" "$VD/JVJ" "$VD/JVL"

LEDG14="$HDIR/$VSCOPE/specs/decisions/rulings-in-force.jsonl"
rule14() { mkdir -p "$(dirname "$LEDG14")"; printf '{"id": %s, "date": "2026-11-30", "line": "Operator: ruled", "status": "in-force", "path": "specs/decisions/verbatim-decision-%s-x.txt"%s}\n' "$1" "$1" "${2:-}" > "$LEDG14"; }
ka14() {
  rm -rf "$VD/JVK"
  verdict "$HDIR" JVK "**NO-GO** for head \`$SHA\`." 93 reason judge e "$T1_14" "nogo-cause: $1"
  KS14=$(bash -c '. "$1"; _go_sha256 < "$2"' _ "$HERE/../../lib/go-gate.sh" "$VD/JVK/judge.md")
}
mkdir -p "$tmp/t16bin"
cat > "$tmp/t16bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in "pr view "*"--json title"*) echo "fix(x): [$T16_KEY] t (#93)"; exit 0 ;; esac
self=$(cd "$(dirname "$0")" && pwd)
IFS=:; for d in $PATH; do [ "$d" = "$self" ] || ! [ -x "$d/gh" ] || exec "$d/gh" "$@"; done; exit 1
STUB
chmod +x "$tmp/t16bin/gh"
t14_reset; ka14 authority; rule14 1797 ", \"tickets\": [\"$FUKEY\"]"
verdict "$HDIR" JVJ "**GO** for head \`$SHA\`." 93 "$D1BOTH" judge e "$T2_14" "supersedes: JVK/judge:$KS14"$'\n'"ruling: 1797"
T16_KEY=$FUKEY PATH="$tmp/t16bin:$PATH" chk 93 "$SHA" --trust-path yes
check    "14 R16 (a): J's GO naming K's authority NO-GO and a ledger-held ruling counts (the PR 6474 shape) -> exit 0" "$rc" "0"
contains "14 R16 (a): t14-imp is cleared by JVJ" "$out" "[OK] imp t14-imp@$FHEAD: follow-up:${KP}-6352 (verdict:JVJ)"
t14_reset; ka14 defect; rule14 1797 ", \"tickets\": [\"$FUKEY\"]"
verdict "$HDIR" JVJ "**GO** for head \`$SHA\`." 93 "$D1BOTH" judge e "$T2_14" "supersedes: JVK/judge:$KS14"$'\n'"ruling: 1797"
T16_KEY=$FUKEY PATH="$tmp/t16bin:$PATH" chk 93 "$SHA" --trust-path yes
check    "14 R16 (b): a defect NO-GO is not superseded at the same head, ruling or not -> exit 1" "$rc" "1"
contains "14 R16 (b): the reason names K's NO-GO" "$out" "judge JVK holds a NO-GO for PR 93 at or after $SHA"
t14_reset; ka14 authority; rule14 1797
verdict "$HDIR" JVJ "**GO** for head \`$SHA\`." 93 "$D1BOTH" judge e "$T2_14" "supersedes: JVK/judge:$KS14"
chk 93 "$SHA" --trust-path yes
check    "14 R16 (c): an authority NO-GO named by a GO that cites no ruling stands -> exit 1" "$rc" "1"
t14_reset; ka14 authority; rule14 1796
verdict "$HDIR" JVJ "**GO** for head \`$SHA\`." 93 "$D1BOTH" judge e "$T2_14" "supersedes: JVK/judge:$KS14"$'\n'"ruling: 1797"
chk 93 "$SHA" --trust-path yes
check    "14 R16 (d): a ruling id the ledger does not hold does not lift it -> exit 1" "$rc" "1"
t14_reset; ka14 authority; rm -f "$LEDG14"
verdict "$HDIR" JVJ "**GO** for head \`$SHA\`." 93 "$D1BOTH" judge e "$T2_14" "supersedes: JVK/judge:$KS14"$'\n'"ruling: 1797"
chk 93 "$SHA" --trust-path yes
check    "14 R16 (e): no ledger at all does not lift it -> exit 1" "$rc" "1"
rm -rf "$VD/JVK" "$VD/JVJ" "$HDIR/$VSCOPE/specs"

t14_reset; chief_rows; jv2
gos --trust-reviewed JV2 93 "$SHA"
check "14 R9: chief coverage rows do not block the judge's ruling -> exit 0" "$rc" "0"
t14_reset
wv JV6 95 "$evd/jv2-ev.md"
READY_STUB_TRUST_FILE='' gos 95 "$SHA"
check "14 R11: off a trust path a plain go.sh with JV6 ruling both -> exit 0" "$rc" "0"
t14_reset
defer_finding t14b-imp imp "One deferred Important off a trust path" t14b
READY_STUB_BRANCH=t14b bash "$DISP" record 96 "$SHA" "t14b-imp@$FHEAD" follow-up:"$KP"-6352 --source chief \
  --attest ci-green,no-data-loss,no-weakened-guard >/dev/null 2>&1
rc=0; out="$(READY_STUB_BRANCH=t14b HANDOVER_DIR="$tmp/missing" bash "$DISP" check 96 "$SHA" --trust-path no 2>&1)" || rc=$?
check "14 R12: a row-route pass reads no verdict, even with no handover root -> exit 0" "$rc" "0"

d1norm() { tr '\n' ' ' | sed 's/> //g; s/  */ /g'; }
d1doc=$(sed 's/@@KP@@-6352/<KEY>/' "$D1FIX" | d1norm)
d1doc=${d1doc% }
check "14 R13: the absence matcher fires on the old template wording" \
  "$(printf '%s\n' '> that head carries that line. The chief (never the worker) records it with `cr-disposition.sh record … --source' '> judge:<qid>`.' | d1norm | grep -c -e '--source judge:')" "1"
for doc in docs/handover/judge-brief-template.md docs/handover/chief-sections/judge.md; do
  dtext=$(d1norm < "$HERE/../../../$doc")
  contains "14 R13: $doc holds the ruling line" "$dtext" "$d1doc"
  check    "14 R13: $doc never asks for a judge-source row" "$(grep -c -e '--source judge:' <<< "$dtext")" "0"
done

BR15=t15; export READY_STUB_BRANCH="$BR15"
CHECKCI="$HERE/../../check-ci.sh"
RULED_FN="$(awk '/^_cr_drift_ruled\(\) \{$/{f=1} f{print} f&&/^\}$/&&last{exit} f&&/_cdr_out="[$]\{disp#drift:\} /{last=1}' "$CHECKCI")"
RULED_OK=no
[ "$(tail -n 1 <<< "$RULED_FN")" = "}" ] && [ "$(wc -l <<< "$RULED_FN" | tr -d ' ')" -lt 80 ] && RULED_OK=yes
check "15: the lifted function ends at a closing brace within the function's size" "$RULED_OK" "yes"
check "15: _cr_drift_ruled was found in check-ci.sh" "$(grep -c '^_cr_drift_ruled() {$' <<< "$RULED_FN")" "1"
ruled() {
  rc=0
  [ "$RULED_OK" = yes ] || { rc=99; out="the lifted _cr_drift_ruled does not end at its closing brace"; return 0; }
  out="$(cd "$REPO" && RBR="$BR15" bash -c "$RULED_FN"$'\n''pr_view() { printf "%s\n" "$RBR"; }
_CR_LEDGER_AMEND_AUTH="$(dirname "$0")/cr/ledger-amend-auth.js"
num=90; head0=$1; _cdr_body=$3
_cr_drift_ruled "$2"; r=$?; printf "%s\n" "$_cdr_out"; exit $r' "$CHECKCI" "$1" "$2" "$3" 2>&1)" || rc=$?
}
drift() {
  rc=0; out="$(bash "$DISP" drift 90 "$1" "$2" --body "$3" "${@:4}" 2>&1)" || rc=$?
}
ctree=$(git rev-parse "$SHA^{tree}")
ct() { git -c user.name=t -c user.email=t@example.com commit-tree -p "$1" -m "$2" "$ctree"; }
DP=$(ct "$SHA" drift-prior); DF=$(ct "$DP" drift-fix); DA=$(ct "$DF" drift-head-a); DB=$(ct "$DA" drift-head-b)
DX=$(ct "$DP" drift-side)
DC=$(ct "$DB" drift-head-c); DD=$(ct "$DC" drift-head-d)
DRD=aaaaaaaaaaaa; DRE=bbbbbbbbbbbb
nfind() { grep '"kind":"finding"' "$LEDGER" | grep -c "\"finding_id\":\"cr-drift-$1\""; }
nrows() { wc -l < "$LEDGER" | tr -d ' '; }

ruled "$DA" "$DP" "$DRD"
check "15: before any drift record nothing is ruled at the head -> 1" "$rc" "1"
drift "$DA" "$DP" "$DRD" --source chief --finding "fixed@$DF"
check "15: the first drift on a fresh digest -> exit 0" "$rc" "0"
check "15: the first drift wrote its finding row once" "$(nfind $DRD)" "1"
ruled "$DA" "$DP" "$DRD"
check "15: check-ci accepts the first drift at its head" "$rc" "0"
ruled "$DB" "$DP" "$DRD"
check "15: the ruling at the first head does not cover the later head -> 1" "$rc" "1"
rc=0; CR_LEDGER="$LEDGER" bash "$LA" amend --branch "$BR15" --head "$DP" --id "cr-drift-$DRD" --set verdict=fixed \
  --reason "promoted to fixed at marker clear" >/dev/null 2>&1 || rc=$?
check "15: the finding row is promoted to fixed by amend" "$rc" "0"
check "15: the ledger holds the promoting amend row" "$(grep '"kind":"amend"' "$LEDGER" | grep "\"target_head\":\"$DP\"" | grep "\"finding_id\":\"cr-drift-$DRD\"" | grep -c '"verdict":"fixed"')" "1"

drift "$DB" "$DP" "$DRD" --source chief --finding "fixed@$DF"
check    "15: the same drift at a later head after the promote -> exit 0" "$rc" "0"
contains "15: it says what it recorded" "$out" "recorded drift:fixed@$DF for the drifted body $DRD at $DP"
check    "15: the promoted finding row is not written a second time" "$(nfind $DRD)" "1"
ruled "$DB" "$DP" "$DRD"
check    "15: check-ci accepts the re-recorded drift at the later head" "$rc" "0"
ruled "$DA" "$DP" "$DRD"
check    "15: the ruling at the first head still stands" "$rc" "0"

ruled "$DB" "$DP" "$DRE"
check "15 control: a different digest has no ruling at the later head -> 1" "$rc" "1"
drift "$DB" "$DP" "$DRE" --source chief --finding "fixed@$DF"
check "15 control: a different digest records its own finding and ruling -> exit 0" "$rc" "0"
check "15 control: the different digest has its own finding row" "$(nfind $DRE)" "1"
check "15 control: the first digest's finding row count is unchanged" "$(nfind $DRD)" "1"
ruled "$DB" "$DP" "$DRE"
check "15 control: check-ci accepts the different digest at the later head" "$rc" "0"
drift "$DD" "$DA" "$DRD" --source chief --finding "fixed@$DB"
check "15 control: the same digest at another drifted head -> exit 0" "$rc" "0"
check "15 control: that drifted head gets its own finding row" "$(nfind $DRD)" "2"

n0=$(nrows)
drift "$DB" "$DP" "$DRD" --source chief --finding "fixed@$DX"
check    "15 control: a fixed sha not on the new head -> exit 2" "$rc" "2"
contains "15 control: it says the sha is not on the head" "$out" "is not on head $DB"
check    "15 control: a fixed sha not on the new head writes nothing" "$(nrows)" "$n0"
drift "$DB" "$DP" "$DRD" --source chief --finding "fixed@$DP"
check    "15 control: a fixed sha that is the drifted head -> exit 2" "$rc" "2"
contains "15 control: it says the sha is not after the drifted head" "$out" "is not after the drifted head"
check    "15 control: a fixed sha that is the drifted head writes nothing" "$(nrows)" "$n0"
drift "$DB" "$DP" "$DRD" --source judge:q1 --finding "fixed@$DF"
check    "15 control: a non-chief --source -> exit 2" "$rc" "2"
contains "15 control: it says the drift is the chief's ruling" "$out" "the chief's ruling"
check    "15 control: a non-chief --source writes nothing" "$(nrows)" "$n0"
drift "$DB" "$DP" "$DRD" --source chief --finding "fixed@$DF"
check    "15 control: a repeat of a recorded drift keeps working -> exit 0" "$rc" "0"

pb_finding() {
  CR_LEDGER="$LEDGER" bash "$LA" finding --branch t16 --head "$FHEAD" --model gpt-6.1-sol --id "$1" --severity "$2" \
    --file scripts/cr/x.sh --line 42 --verdict pushback --reason-code wrong \
    --reason "scripts/cr/x.sh:42 already guards the case" --text "$1 disputed" >/dev/null 2>&1 \
    || { echo "FAIL - pushback fixture $1 not written"; fails=$((fails+1)); }
}
pb_ruling() {
  printf '%s\n\n## Evidence checked\n\n- read the diff\n' "$2" > "$evd/$1-ev.md"
  wv "$1" 93 "$evd/$1-ev.md"
}
t14_reset
export READY_STUB_BRANCH=t16
pb_finding pb-crit crit
pb_finding pb-imp imp
pb_finding pb-sug sug
chk 93 "$SHA" --trust-path yes
check    "16a: crit and imp pushbacks with no judge ruling -> exit 1" "$rc" "1"
contains "16a: the Critical awaits a ruling" "$out" "[OPEN] crit pb-crit@$FHEAD: pushback awaits a judge ruling"
contains "16a: the Important awaits a ruling" "$out" "[OPEN] imp pb-imp@$FHEAD: pushback awaits a judge ruling"
contains "16a: the Suggestion pushback is not counted" "$out" "(2 of 2 open"
gos --trust-reviewed JV1 93 "$SHA"
check    "16b: go.sh refuses a GO over an unruled pushback -> exit 9" "$rc" "9"
contains "16b: go.sh names the pushback" "$out" "pushback"
nogo     "16b"
pb_ruling JVP "pb-crit@$FHEAD pushback-upheld"$'\n'"pb-imp@$FHEAD pushback-fixed"
chk 93 "$SHA" --trust-path yes
check    "16c: a judge GO ruling upheld and fixed clears both -> exit 0" "$rc" "0"
contains "16c: the Critical is cleared as upheld" "$out" "[OK] crit pb-crit@$FHEAD: pushback-upheld (verdict:JVP)"
contains "16c: the Important is cleared as fixed" "$out" "[OK] imp pb-imp@$FHEAD: pushback-fixed (verdict:JVP)"
gos --trust-reviewed JVP 93 "$SHA"
check    "16c: go.sh writes the GO once the judge ruled -> exit 0" "$rc" "0"
rm -rf "$VD"/JVP "$HDIR/.locks"
pb_ruling JVP "pb-crit@$FHEAD pushback-rejected"$'\n'"pb-imp@$FHEAD agreed"
chk 93 "$SHA" --trust-path yes
check    "16d: a ruling that is neither upheld nor fixed clears nothing -> exit 1" "$rc" "1"
contains "16d: the Critical stays open" "$out" "[OPEN] crit pb-crit@$FHEAD"
rm -rf "$VD"/JVP
pb_ruling JVP "pb-crit@$FHEAD pushback-upheld"
chk 93 "$SHA" --trust-path yes
check    "16e: a ruling on one finding leaves the other open -> exit 1" "$rc" "1"
contains "16e: the ruled Critical is cleared" "$out" "[OK] crit pb-crit@$FHEAD: pushback-upheld (verdict:JVP)"
contains "16e: the unruled Important stays open" "$out" "[OPEN] imp pb-imp@$FHEAD"

rm -rf "$VD"/JVP "$HDIR/.locks"
rc=0; CR_LEDGER="$LEDGER" bash "$LA" amend --branch t16 --head "$FHEAD" --id pb-crit --set verdict=disproved \
  --reason "scripts/cr/x.sh:42 already guards the case" >/dev/null 2>&1 || rc=$?
check    "16f: the amend to disproved is written" "$rc" "0"
chk 93 "$SHA" --trust-path yes
check    "16f: disproved after pushback with no ruling stays open -> exit 1" "$rc" "1"
contains "16f: the Critical is still open" "$out" "[OPEN] crit pb-crit@$FHEAD"
pb_ruling JVP "pb-crit@$FHEAD pushback-upheld"$'\n'"pb-imp@$FHEAD pushback-fixed"
chk 93 "$SHA" --trust-path yes
check    "16f: the judge line clears the disproved finding -> exit 0" "$rc" "0"
contains "16f: it passes as upheld" "$out" "[OK] crit pb-crit@$FHEAD: pushback-upheld (verdict:JVP)"

rm -rf "$VD"/JVP "$HDIR/.locks"
pb_ruling JVN "pb-imp@$FHEAD pushback-fixed"
verdict "$HDIR" JVN "**GO** for head \`$SHA\`." 93 "pb-crit@$FHEAD pushback-upheld" judge-noop e "" "delta: no-op"
chk 93 "$SHA" --trust-path yes
check    "16g: a delta no-op record never rules a pushback, a real GO of the same qid still does -> exit 1" "$rc" "1"
contains "16g: the Critical in the no-op record stays open" "$out" "[OPEN] crit pb-crit@$FHEAD"
contains "16g: the Important in the real GO passes" "$out" "[OK] imp pb-imp@$FHEAD: pushback-fixed (verdict:JVN)"

rm -rf "$VD"/JVN "$HDIR/.locks"
k14
verdict "$HDIR" JVJ "**GO** for head \`$SHA\`." 93 "pb-crit@$FHEAD pushback-upheld"$'\n'"pb-imp@$FHEAD pushback-fixed" judge e "$T2_14" "supersedes: JVK/judge:$KS14"
chk 93 "$SHA" --trust-path yes
check    "16h: a GO that supersedes a ci NO-GO rules the pushbacks -> exit 0" "$rc" "0"
contains "16h: the Critical passes" "$out" "[OK] crit pb-crit@$FHEAD: pushback-upheld (verdict:JVJ)"
rm -rf "$VD"/JVJ "$HDIR/.locks"
verdict "$HDIR" JVJ "**GO** for head \`$SHA\`." 93 "pb-crit@$FHEAD pushback-upheld"$'\n'"pb-imp@$FHEAD pushback-fixed" judge e "$T2_14"
chk 93 "$SHA" --trust-path yes
check    "16h: a GO that names no supersede stays vetoed by the NO-GO -> exit 1" "$rc" "1"
contains "16h: the reason names the NO-GO" "$out" "judge JVK holds a NO-GO for PR 93 at or after $SHA"
rm -rf "$VD"/JVJ "$HDIR/.locks"
verdict "$HDIR" JVJ "**GO** for head \`$SHA\`." 93 "pb-crit@$FHEAD pushback-upheld"$'\n'"pb-imp@$FHEAD pushback-fixed" judge-old e 2026-11-01T12:00:00Z
verdict "$HDIR" JVJ "**GO** for head \`$SHA\`." 93 "pb-imp@$FHEAD pushback-fixed" judge e "$T2_14" "supersedes: JVK/judge:$KS14"
chk 93 "$SHA" --trust-path yes
check    "16i: an older GO of the superseding judge rules nothing under the veto -> exit 1" "$rc" "1"
contains "16i: the Critical only the older GO ruled stays open" "$out" "[OPEN] crit pb-crit@$FHEAD"
contains "16i: the Important the superseding GO ruled passes" "$out" "[OK] imp pb-imp@$FHEAD: pushback-fixed (verdict:JVJ)"
rm -rf "$VD"/JVJ "$VD"/JVK
export READY_STUB_BRANCH=t14

echo "---"
if [ "$fails" -eq 0 ]; then
  echo "PASS - test-cr-disposition.sh"
  exit 0
else
  echo "FAIL - test-cr-disposition.sh ($fails failure(s))"
  exit 1
fi
