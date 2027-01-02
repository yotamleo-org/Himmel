#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check()/contains(), as in test-go.sh
# scripts/handover/test-merge-fork-pr.sh - suite for the chief's fork-merge path
# Platform guard: POSIX bash 3.2+.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MERGE_SH="$HERE/merge-fork-pr.sh"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY CHIEF_SESSION_NAME 2>/dev/null || true

tmp="$(mktemp -d "${TMPDIR:-/tmp}/merge-fork-pr-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd)"
export HOME="$tmp/home"; mkdir -p "$HOME"
export USER_SLUG=u HANDOVER_DIR="$tmp/records"; mkdir -p "$HANDOVER_DIR"

SHA=0123456789abcdef0123456789abcdef01234567
OLD=89abcdef0123456789abcdef0123456789abcdef
FORK=yotamleo-org/qmd
BASE=himmel/pin-http-auth
ORIGIN_NWO=$(git -C "$HERE" remote get-url origin | sed -E 's#^(https?://[^/]+/|git@[^:]+:|ssh://git@[^/]+/)##; s#\.git$##')
export STUB_ORIGIN_NWO="$ORIGIN_NWO"
export STUB_ALLOW="$tmp/allow.json" STUB_PRVIEW="$tmp/prview.json" STUB_LOG="$tmp/gh.log" STUB_THREADS="$tmp/threads.txt"
printf '0 false\n' > "$STUB_THREADS"
: > "$STUB_LOG"

mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
    "repo view")
        case "$*" in
            *defaultBranchRef*) printf 'main' ;;
            *) printf 'yotamleo-org/qmd' ;;
        esac ;;
    "api repos/"*"/contents/scripts/guardrails/himmel-adapters.json?ref=main")
        case "$2" in "repos/$STUB_ORIGIN_NWO/contents/"*) cat "$STUB_ALLOW" 2>/dev/null || exit 1 ;; *) exit 1 ;; esac ;;
    "pr view") cat "$STUB_PRVIEW" 2>/dev/null || exit 1 ;;
    "api graphql")
        read -r n h < "$STUB_THREADS" 2>/dev/null || exit 1
        case "$n" in ''|*[!0-9]*) echo 'not json'; exit 0 ;; esac
        nodes=""; i=0; while [ "$i" -lt "$n" ]; do nodes="$nodes{\"isResolved\":false},"; i=$((i+1)); done
        printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":%s},"nodes":[%s{"isResolved":true}]}}}}}\n' "$h" "$nodes" ;;
    "pr merge")
        printf 'MERGE %s\n' "$*" >> "$STUB_LOG"
        [ -n "${STUB_NOFLIP:-}" ] || { sed 's/"state":"OPEN"/"state":"MERGED"/' "$STUB_PRVIEW" > "$STUB_PRVIEW.tmp" && mv "$STUB_PRVIEW.tmp" "$STUB_PRVIEW"; } ;;
    *) exit 91 ;;
esac
STUB
chmod +x "$tmp/bin/gh"
export REAL_NODE STUB_JIRA_LOG="$tmp/jira.log"
REAL_NODE="$(command -v node 2>/dev/null || true)"
: > "$STUB_JIRA_LOG"
cat > "$tmp/bin/node" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    scripts/jira/dist/index.js) ;;
    *) exec "$REAL_NODE" "$@" ;;
esac
shift
printf 'JIRA %s\n' "$*" >> "$STUB_JIRA_LOG"
case "$1" in
    get) printf '{"fields":{"issuetype":{"name":"%s"}}}\n' "${STUB_JIRA_TYPE:-Task}" ;;
    comment) [ "$3" = "--comment-file" ] && [ -s "$4" ] || exit 1 ;;
    transition) exit "${STUB_JIRA_TRANSITION_RC:-0}" ;;
esac
STUB
chmod +x "$tmp/bin/node"
export PATH="$tmp/bin:$PATH"
TTREAD=ghp_READTOKEN0123456789
mkdir -p "$tmp/ttroot" "$tmp/emptyroot" "$tmp/tt" "$tmp/himmelcfg"
printf 'himmel_github_token_vm2=%s\n' "$TTREAD" > "$tmp/ttroot/.env"
: > "$tmp/emptyroot/.env"
ln -s "$HERE/chief-kit/fixtures/gh-two-token-stub.sh" "$tmp/tt/gh"
export GH_READ_ENV_ROOT="$tmp/emptyroot" HIMMEL_SECRETS_KEYRING=off HIMMEL_CONFIG_DIR="$tmp/himmelcfg"
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY

printf '%s\n' '[{"nwo":"yotamleo-org/qmd","upstream":"tobi/qmd","himmel_branch":"himmel/pin-http-auth","pin_site":"scripts/lib/qmd-bin.sh","role":"runtime-dependency","merge_allowed":true},{"nwo":"yotamleo-org/off","upstream":"x/off","himmel_branch":"himmel/x","pin_site":null,"role":"dormant","merge_allowed":false}]' > "$STUB_ALLOW"
GOODCHK='[{"name":"ci","status":"COMPLETED","conclusion":"SUCCESS"}]'
prview() { printf '{"state":"%s","headRefOid":"%s","mergeable":"%s","baseRefName":"%s","mergeStateStatus":"%s","statusCheckRollup":%s,"title":"%s"}\n' "${1:-OPEN}" "${2:-$SHA}" "${3:-MERGEABLE}" "${4:-$BASE}" "${5:-CLEAN}" "${6:-$GOODCHK}" "${STUB_TITLE:-fix(qmd): [ACME-5899] pin http auth}" > "$STUB_PRVIEW"; }
prview

fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { grep -qF -e "$3" <<< "$2" && echo "ok - $1" || { echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); }; }

LINES="$tmp/lines"
lines() { printf '%s\n' "$@" > "$LINES"; }
good_lines() { lines "$FORK 18 $SHA" "reader claude-fable-5-2: none" "judge claude-sonnet-5-6: none"; }
merge() { bash "$MERGE_SH" --lines "$LINES" "$@"; }
merged() { grep -c '^MERGE ' "$STUB_LOG"; }
_as_claude() { (exec -a claude bash -c '"$@"; exit $?' _ "$@"); }

printf '%s\n' '[{"nwo":"'"$ORIGIN_NWO"'","upstream":"x/y","himmel_branch":"main","pin_site":null,"role":"self","merge_allowed":true}]' > "$tmp/self.json"
good_lines
rc=0; merge "$FORK" 18 "$SHA" >/dev/null 2>&1 || rc=$?
check "a file with the head, a reader's none and a judge's none merges -> exit 0" "$rc" 0
check "exactly one merge ran" "$(merged)" 1
: > "$STUB_LOG"
prview

for args in "" "$FORK" "$FORK 18" "$FORK 18 $SHA x" "$FORK x18 $SHA" "$FORK 018 $SHA" "$FORK 18 ${SHA%?}" "a/b/c 18 $SHA"; do
  rc=0
  # shellcheck disable=SC2086  # word-splitting the args string IS the point
  merge $args >/dev/null 2>&1 || rc=$?
  check "merge usage [$args] -> exit 2" "$rc" 2
done
rc=0; bash "$MERGE_SH" "$FORK" 18 "$SHA" >/dev/null 2>&1 || rc=$?
check "merge without --lines -> exit 2" "$rc" 2
rc=0; bash "$MERGE_SH" --lines "$tmp/none" "$FORK" 18 "$SHA" >/dev/null 2>&1 || rc=$?
check "merge with a lines file that is not there -> exit 2" "$rc" 2
rc=0; HIMMEL_CONSOLE_LEG=1 _as_claude bash "$MERGE_SH" --lines "$LINES" "$FORK" 18 "$SHA" >/dev/null 2>&1 || rc=$?
check "merge from a worker -> exit 3" "$rc" 3
rc=0; HIMMEL_CONSOLE_RELAY=1 merge "$FORK" 18 "$SHA" >/dev/null 2>&1 || rc=$?
check "merge from a relay -> exit 3" "$rc" 3
rc=0; merge other/repo 18 "$SHA" >/dev/null 2>&1 || rc=$?
check "merge non-allowlisted repo -> exit 6" "$rc" 6
rc=0; merge yotamleo-org/off 18 "$SHA" >/dev/null 2>&1 || rc=$?
check "merge merge_allowed false -> exit 6" "$rc" 6
check "merge refusals so far merged nothing" "$(merged)" 0

R="reader claude-fable-5-2: none"; J="judge claude-sonnet-5-6: none"
refused() {
  local rc=0
  merge "$FORK" 18 "$SHA" >/dev/null 2>&1 || rc=$?
  check "merge lines: $1 -> exit 8" "$rc" 8
}
VD="$HANDOVER_DIR/u/$(printf '%s' "${FORK/\//--}" | tr '[:upper:]' '[:lower:]')/verdicts/q1"
mkdir -p "$VD"
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
nogo() { printf '## Verdict\n\n**%s** for head `%s`.\n\npr: 18\n' "$1" "$2" > "$VD/judge.md"; }
good_lines
nogo NO-GO "$SHA"; refused "good lines beside a judge's NO-GO at this head"
nogo maybe "$SHA"; refused "good lines beside a record that cannot be read"
nogo NO-GO "$OLD"
rc=0; merge "$FORK" 18 "$SHA" >/dev/null 2>&1 || rc=$?
check "a NO-GO at an older head does not stop it -> exit 0" "$rc:$(merged)" "0:1"
rm -r "$VD"; : > "$STUB_LOG"; prview
VD="${VD%/*}"
if [ "$(id -u)" -ne 0 ]; then
  for d in "$VD" "${VD%/*}" "$HANDOVER_DIR/u" "$HANDOVER_DIR"; do
    chmod 000 "$d"; refused "no rights on ${d#"$tmp/"}, so the records cannot be listed"; chmod 755 "$d"
  done
fi
rmdir "$VD"; : > "$VD"; refused "a file where the folder of records belongs"
rm "$VD"; : > "$STUB_LOG"
: > "$LINES"; refused "an empty file"
lines "$FORK 18 $SHA"; refused "no reader and no judge"
lines "$FORK 18 $SHA" "$R"; refused "no judge"
lines "$FORK 18 $SHA" "$J"; refused "no reader"
lines "$FORK 18 $SHA" "$J" "$R"; refused "the two in the wrong order"
lines "$FORK 18 $SHA" "$R" "$R"; refused "the reader twice"
lines "$FORK 18 $OLD" "$R" "$J"; refused "the answers are for an older head"
lines "$FORK 19 $SHA" "$R" "$J"; refused "another pull request"
lines "$ORIGIN_NWO 18 $SHA" "$R" "$J"; refused "another repository"
lines "$FORK 18 $SHA" "reader claude-fable-5-2: 1 finding" "$J"; refused "the reader found something"
lines "$FORK 18 $SHA" "$R" "judge claude-sonnet-5-6: none yet"; refused "the judge has not answered"
lines "$FORK 18 $SHA" "reader : none" "$J"; refused "no model named"
lines "$FORK 18 $SHA" "$R" "$J" "judge claude-sonnet-5-6: 1 finding"; refused "a line after the three"
check "merge line refusals merged nothing" "$(merged)" 0

good_lines
prview OPEN "$OLD"
rc=0; merge "$FORK" 18 "$SHA" >/dev/null 2>&1 || rc=$?
check "merge head moved after the answers -> exit 7" "$rc" 7
prview CLOSED "$SHA"
rc=0; merge "$FORK" 18 "$SHA" >/dev/null 2>&1 || rc=$?
check "merge PR no longer OPEN -> exit 7" "$rc" 7
prview OPEN "$SHA" MERGEABLE main
rc=0; merge "$FORK" 18 "$SHA" >/dev/null 2>&1 || rc=$?
check "merge PR base is not the himmel_branch -> exit 7" "$rc" 7
check "merge state refusals merged nothing" "$(merged)" 0

for mss in UNSTABLE BLOCKED BEHIND DIRTY UNKNOWN; do
  prview OPEN "$SHA" MERGEABLE "$BASE" "$mss"
  rc=0; merge "$FORK" 18 "$SHA" >/dev/null 2>&1 || rc=$?
  check "merge mergeStateStatus $mss (pending or red checks) -> exit 7" "$rc" 7
done
prview
for th in "1 false" "0 true" "garbage" ""; do
  printf '%s\n' "$th" > "$STUB_THREADS"
  rc=0; merge "$FORK" 18 "$SHA" >/dev/null 2>&1 || rc=$?
  check "merge review threads [$th] -> exit 7" "$rc" 7
done
printf '0 false\n' > "$STUB_THREADS"
rc=0; STUB_ALLOW="$tmp/self.json" merge "$ORIGIN_NWO" 18 "$SHA" >/dev/null 2>&1 || rc=$?
check "merge the anchor's own repo -> exit 6" "$rc" 6
for chk in '[]' 'null' '[{"name":"ci","status":"IN_PROGRESS","conclusion":null}]' '[{"context":"ci","state":"PENDING"}]'; do
  prview OPEN "$SHA" MERGEABLE "$BASE" CLEAN "$chk"
  rc=0; out="$(merge "$FORK" 18 "$SHA" 2>&1)" || rc=$?
  check "merge CLEAN with checks [$chk] -> exit 7" "$rc" 7
  contains "merge CLEAN with checks [$chk] names the checks" "$out" "check"
done
check "merge check refusals merged nothing" "$(merged)" 0
prview
check "merge readiness refusals merged nothing" "$(merged)" 0
prview
rc=0; STUB_NOFLIP=1 merge "$FORK" 18 "$SHA" >/dev/null 2>&1 || rc=$?
check "merge queued but not MERGED afterwards -> exit 7" "$rc" 7
: > "$STUB_LOG"
prview
rc=0; out="$(merge "$FORK" 18 "$SHA" 2>&1)" || rc=$?
check "merge valid -> exit 0" "$rc" 0
check "merge valid ran exactly one gh pr merge" "$(merged)" 1
contains "merge valid squashes with the head pinned" "$(cat "$STUB_LOG")" "MERGE pr merge 18 --repo $FORK --squash --match-head-commit $SHA"
contains "9272 evidence: names the repo and PR" "$out" "$FORK PR #18"
contains "9272 evidence: names the full head" "$out" "$SHA"
contains "9272 evidence: names the reader's answer" "$out" "merge-fork-pr:   $R"
contains "9272 evidence: names the judge's answer" "$out" "merge-fork-pr:   $J"
contains "9272 evidence: names the live PR state" "$out" "OPEN, CLEAN"
contains "9272 evidence: says threads are resolved" "$out" "every review thread resolved"
contains "9272 evidence: the one-line verified statement" "$out" "reader and judge answered none"
jlog() { cat "$STUB_JIRA_LOG"; }  # read-sink-ok: the node shim's own log, a fixed path under this test's mktemp dir
check "merge without --jira-transition leaves the ticket untouched" "$(jlog)" ""

TTLOG="$tmp/tt.log"
ttn() { grep -c -E -- "$1" "$TTLOG"; }
ttmerge() {
    local root="$1"; shift
    prview; : > "$STUB_LOG"; : > "$TTLOG"
    rc=0; out="$(env "$@" GH_READ_ENV_ROOT="$root" PATH="$tmp/tt:$PATH" GH_STUB_DELEGATE="$tmp/bin/gh" GH_STUB_READ_TOKEN="$TTREAD" GHLOG="$TTLOG" bash "$MERGE_SH" --lines "$LINES" "$FORK" 18 "$SHA" 2>&1)" || rc=$?
}
ttmerge "$tmp/ttroot"
check "2a tok=read: the merge exits 0" "$rc" 0
check "2a tok=read: exactly one gh pr merge ran" "$(merged)" 1
check "2a tok=read: the adapter entry's default-branch read logs tok=read" "$(ttn '^tok=read argv=repo view .* --json defaultBranchRef')" 1
check "2a tok=read: the adapter entry's allowlist read logs tok=read" "$(ttn '^tok=read argv=api repos/.*/contents/scripts/guardrails/himmel-adapters.json')" 1
check "2a tok=read: the pre-merge PR view logs tok=read" "$(ttn "^tok=read argv=pr view 18 --repo $FORK --json state,headRefOid,baseRefName\$")" 1
check "2a tok=read: the post-merge PR view logs tok=read" "$(ttn "^tok=read argv=pr view 18 --repo $FORK --json state,baseRefName\$")" 1
check "2a tok=main: go_fork_ready's PR view logs tok=main" "$(ttn "^tok=main argv=pr view 18 --repo $FORK --json mergeStateStatus,statusCheckRollup\$")" 1
check "2a tok=main: go_fork_ready's thread read logs tok=main" "$(ttn '^tok=main argv=api graphql ')" 1
check "2a tok=main: pr merge logs tok=main" "$(ttn "^tok=main argv=pr merge 18 --repo $FORK --squash --match-head-commit $SHA\$")" 1
check "2a: no mergeStateStatus read and no pr merge on the read token" "$(ttn '^tok=read argv=(.*mergeStateStatus|pr merge )')" 0
ttmerge "$tmp/ttroot" GH_STUB_MAINFAIL=rate
check "2a main spent: go_fork_ready on main is refused, so the merge exits 7" "$rc" 7
check "2a main spent: nothing merged" "$(merged)" 0
if grep -q 'it must be OPEN at' <<< "$out"; then echo "FAIL - 2a main spent: the PR view was refused, it did not ride the read token"; fails=$((fails+1)); else echo "ok - 2a main spent: the PR view answered (no 'must be OPEN at' refusal)"; fi
check "2a main spent: the pre-merge PR view logs tok=read" "$(ttn "^tok=read argv=pr view 18 --repo $FORK --json state,headRefOid,baseRefName\$")" 1
check "2a main spent: go_fork_ready's PR view logs tok=main" "$(ttn "^tok=main argv=pr view 18 --repo $FORK --json mergeStateStatus,statusCheckRollup\$")" 1
ttmerge "$tmp/emptyroot"
check "2a control, no read token: the merge exits 0" "$rc" 0
check "2a control: no call logs tok=read" "$(ttn '^tok=read ')" 0
check "2a control: the pre-merge PR view logs tok=main" "$(ttn "^tok=main argv=pr view 18 --repo $FORK --json state,headRefOid,baseRefName\$")" 1
printf 'touch "%s"\n' "$tmp/marker-dotenv" > "$tmp/evil-load-dotenv.sh"
rm -f "$tmp/marker-dotenv"
ttmerge "$tmp/ttroot" _GHR_LOAD_DOTENV="$tmp/evil-load-dotenv.sh"
check "2a _GHR_LOAD_DOTENV set: the merge exits 0" "$rc" 0
check "2a _GHR_LOAD_DOTENV set: the helper ran (the pre-merge view logs tok=read)" "$(ttn "^tok=read argv=pr view 18 --repo $FORK --json state,headRefOid,baseRefName\$")" 1
check "2a _GHR_LOAD_DOTENV set: the named file is never sourced (no marker)" "$(ls "$tmp/marker-dotenv" 2>/dev/null)" ""
ttmerge "$tmp/ttroot" GH_READ_OFF=1 GH_READ_QUIET=1 GH_READ_NO_MAIN_FALLBACK=1 GH_READ_TIMEOUT=1 GH_READ_REFUSED_FILE="$tmp/refused-file"
check "2a GH_READ_* knobs inherited: the merge still exits 0" "$rc" 0
check "2a GH_READ_* knobs inherited: the reads still ride the read token" "$(ttn "^tok=read argv=pr view 18 --repo $FORK --json state,headRefOid,baseRefName\$")" 1
check "2a GH_READ_* knobs inherited: no refused-file row written" "$(ls "$tmp/refused-file" 2>/dev/null)" ""
prview

JT="$tmp/jira-tree"; JREAL="$(cd "$HERE/../.." && pwd)"
mkdir -p "$JT/scripts/handover" "$JT/scripts/jira/dist"
git init -q "$JT"
git -C "$JT" remote add origin "$(git -C "$HERE" remote get-url origin)"
for e in "$JREAL"/scripts/*; do
  case "${e##*/}" in handover|jira) ;; *) ln -s "$e" "$JT/scripts/${e##*/}" ;; esac
done
for e in "$HERE"/*; do
  case "${e##*/}" in merge-fork-pr.sh) ;; *) ln -s "$e" "$JT/scripts/handover/${e##*/}" ;; esac
done
cp "$MERGE_SH" "$JT/scripts/handover/merge-fork-pr.sh"
printf '{"ACME":{"targetStatus":"Done"}}\n' > "$JT/scripts/jira/reconcile-config.json"
: > "$JT/scripts/jira/dist/index.js"
jira_merge() {
  prview; : > "$STUB_LOG"; : > "$STUB_JIRA_LOG"
  bash "$JT/scripts/handover/merge-fork-pr.sh" --jira-transition --lines "$LINES" "$FORK" 18 "$SHA" 2>&1
}
rc=0; out="$(jira_merge)" || rc=$?
check "merge --jira-transition -> exit 0" "$rc" 0
check "merge --jira-transition still ran exactly one gh pr merge" "$(merged)" 1
contains "merge --jira-transition comments on the ticket first" "$(jlog)" "JIRA comment ACME-5899 --comment-file"
contains "merge --jira-transition moves the ticket to Done" "$(jlog)" "JIRA transition ACME-5899 Done"
check "merge --jira-transition comments before it transitions" "$(jlog | grep -v 'JIRA get' | cut -d' ' -f2 | tr '\n' ' ')" "comment transition "
contains "merge --jira-transition reports the outcome" "$out" "jira-transition=ok key=ACME-5899 status=Done"
prview; : > "$STUB_LOG"; : > "$STUB_JIRA_LOG"; : > "$TTLOG"
env GH_READ_ENV_ROOT="$tmp/ttroot" PATH="$tmp/tt:$PATH" GH_STUB_DELEGATE="$tmp/bin/gh" GH_STUB_READ_TOKEN="$TTREAD" GHLOG="$TTLOG" bash "$JT/scripts/handover/merge-fork-pr.sh" --jira-transition --lines "$LINES" "$FORK" 18 "$SHA" >/dev/null 2>&1
check "2b --jira-transition: the title read logs tok=read" "$(ttn "^tok=read argv=pr view 18 --repo $FORK --json title\$")" 1
rc=0; out="$(STUB_JIRA_TYPE=Epic jira_merge)" || rc=$?
check "merge --jira-transition on an Epic -> exit 0" "$rc" 0
check "merge --jira-transition never transitions an Epic" "$(grep -c '^JIRA transition' "$STUB_JIRA_LOG")" 0
contains "merge --jira-transition on an Epic reports the skip" "$out" "jira-transition=skip=never-touch-type key=ACME-5899 type=Epic"
rc=0; out="$(STUB_TITLE='fix(qmd): pin http auth' jira_merge)" || rc=$?
check "merge --jira-transition with no ticket tag -> exit 0" "$rc" 0
contains "merge --jira-transition with no ticket tag reports the skip" "$out" "jira-transition=skip=no-ticket-tag"
rc=0; out="$(STUB_JIRA_TRANSITION_RC=1 jira_merge)" || rc=$?
check "merge --jira-transition whose transition fails still exits 0 (the merge landed)" "$rc" 0
contains "merge --jira-transition whose transition fails reports it" "$out" "jira-transition=failed key=ACME-5899 status=Done rc=1"
rm -f "$JT/scripts/jira/dist/index.js"
rc=0; out="$(jira_merge)" || rc=$?
check "merge --jira-transition with no jira CLI build -> exit 0 (the merge landed)" "$rc" 0
contains "merge --jira-transition with no jira CLI build reports its own skip" "$out" "jira-transition=skip=no-jira-cli-build key=ACME-5899"
check "merge --jira-transition with no jira CLI build never reaches Jira" "$(jlog)" ""
: > "$JT/scripts/jira/dist/index.js"
rc=0; bash "$MERGE_SH" --jira-transition --lines "$LINES" "$FORK" 18 >/dev/null 2>&1 || rc=$?
check "merge --jira-transition with the positionals short -> exit 2" "$rc" 2

PINBASE=himmel-main-upstream-x
sed 's|"himmel_branch":"himmel/pin-http-auth"|&,"pin_branch":"'"$PINBASE"'"|' "$STUB_ALLOW" > "$tmp/allow-pin.json"
: > "$STUB_LOG"
prview OPEN "$SHA" MERGEABLE "$PINBASE"
rc=0; STUB_ALLOW="$tmp/allow-pin.json" merge "$FORK" 18 "$SHA" >/dev/null 2>&1 || rc=$?
check "2c: a PR on the pin branch merges -> exit 0" "$rc" 0
check "2c: a PR on the pin branch ran exactly one gh pr merge" "$(merged)" 1
contains "2c: the post-merge read is MERGED on the pin branch" "$(cat "$STUB_PRVIEW")" "\"state\":\"MERGED\",\"headRefOid\":\"$SHA\",\"mergeable\":\"MERGEABLE\",\"baseRefName\":\"$PINBASE\""
: > "$STUB_LOG"
prview OPEN "$SHA" MERGEABLE "$BASE"
rc=0; STUB_ALLOW="$tmp/allow-pin.json" merge "$FORK" 18 "$SHA" >/dev/null 2>&1 || rc=$?
check "2c: pin_branch set, a PR on himmel_branch -> exit 7" "$rc" 7
check "2c: pin_branch set, a PR on himmel_branch merged nothing" "$(merged)" 0
: > "$STUB_LOG"
prview

# shellcheck disable=SC2016  # the literal line the script carries, not an expansion
MF_SRC='. "$_ah_d/../cr/anchor-handoff.sh" || exit 2'
mk_mf_tree() {
  mkdir -p "$1/scripts/handover" "$1/scripts/cr"
  git init -q "$1"
  cp "$HERE/../cr/anchor-handoff.sh" "$1/scripts/cr/anchor-handoff.sh"
  awk -v src="$MF_SRC" '{ print } $0 == src { exit }' "$MERGE_SH" > "$1/head.tmp"
  if ! grep -qxF "$MF_SRC" "$1/head.tmp"; then
    echo "FAIL - hand-off setup: the merge script does not carry the hand-off sourcing line verbatim"; fails=$((fails+1))
  fi
  printf '%s\necho "RAN:%s"\n' "$(cat "$1/head.tmp")" "$2" > "$1/scripts/handover/merge-fork-pr.sh"
  rm -f "$1/head.tmp"
}
MF_WT="$tmp/mf-wt"; MF_ANCHOR="$tmp/mf-anchor"
mk_mf_tree "$MF_WT" branch
mk_mf_tree "$MF_ANCHOR" anchor
out=$(cd "$MF_WT" && env -u CR_ANCHOR_HANDED_OFF HIMMEL_REPO="$MF_ANCHOR" bash scripts/handover/merge-fork-pr.sh 2>/dev/null)
check "merge: relative entry hands off to the anchor" "$out" "RAN:anchor"
out=$(cd "$MF_WT" && env -u CR_ANCHOR_HANDED_OFF HIMMEL_REPO="$MF_ANCHOR" bash "$MF_WT/scripts/handover/merge-fork-pr.sh" 2>/dev/null)
check "merge: absolute entry runs local" "$out" "RAN:branch"
rc=0; (cd "$MF_WT" && env -u CR_ANCHOR_HANDED_OFF -u HIMMEL_REPO bash scripts/handover/merge-fork-pr.sh >/dev/null 2>&1) || rc=$?
check "merge: relative entry with the anchor unset exits 2" "$rc" 2

out=$(jq -r '.[] | select(.nwo == "yotamleo-org/qmd") | .himmel_branch' "$HERE/../guardrails/himmel-adapters.json" 2>/dev/null)
check "registry: yotamleo-org/qmd himmel_branch is fork main" "$out" "main"

if [ "$fails" -eq 0 ]; then
  echo "PASS - test-merge-fork-pr.sh"
else
  echo "FAIL - test-merge-fork-pr.sh ($fails failure(s))"
  exit 1
fi
