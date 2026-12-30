#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2034,SC2153,SC2154  # A && B || C is intentional in check()/contains(); GO_TMP, fails, check, ROOT* ... come from testlib-go.sh
# scripts/handover/chief-kit/test-go.sh - suite for go.sh, the chief's GO writer.
KP=HIMMEL
set -uo pipefail
# shellcheck source=scripts/lib/portable-timeout.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "$0")" && pwd)/../../lib/portable-timeout.sh"
. "$(dirname "${BASH_SOURCE[0]}")/../../lib/testlib-stand-in-program.sh"

# shellcheck source=scripts/handover/chief-kit/testlib-go.sh
# shellcheck disable=SC1091
. "$(dirname "$0")/testlib-go.sh"
check "ready-check's owner-review line over the ready-pass fixture" "$(ready_pass_owner_review)" "$READY_PASS_OWNER_LINE"
for args in "" "77" "77 $SHA extra" "x1 $SHA" "077 $SHA" "77 ${SHA%?}" "77 ${SHA}0" \
            "77 0123456789ABCDEF0123456789abcdef01234567" "77 g123456789abcdef0123456789abcdef01234567"; do
  rc=0
  # shellcheck disable=SC2086  # word-splitting the args string IS the point
  HANDOVER_DIR="$ROOT" bash "$SCRIPT" $args >/dev/null 2>&1 || rc=$?
  check "usage: [$args] -> exit 2" "$rc" "2"
done
check "usage: nothing written" "$(ls -A "$ROOT")" ""

rc=0; out="$(HANDOVER_DIR="$ROOT" CHIEF_SESSION_NAME=chief-x bash "$SCRIPT" --contract yes 77 "$SHA" 2>&1)" || rc=$?
check "write: exit 0" "$rc" "0"
check "write: prints the GO path last" "${out##*$'\n'}" "$GO"
body="$(cat "$GO" 2>/dev/null || true)"
contains "write: pr= field" "$body" "pr=77"
contains "write: head= field" "$body" "head=$SHA"
contains "write: by= is the chief session name" "$body" "by=chief-x"
contains "write: contract= carries the --contract value, inside the mac" "$body" "contract=yes"
grepq "$body" -Ex 'mac=[0-9a-f]{64}' \
  && echo "ok - write: mac= is 64 hex" || { echo "FAIL - write: mac= is not 64 hex: [$body]"; fails=$((fails+1)); }
grepq "$body" -Ex 'at=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z' \
  && echo "ok - write: at= is ISO-8601 UTC" || { echo "FAIL - write: at= not ISO-8601 UTC: [$body]"; fails=$((fails+1)); }

BR="$GO_TMP/br"; mkdir -p "$BR/root"
BR_DOC="$BR/worker.md"; BR_NAMED="$BR/named.md"; BR_CHIEF="$BR/chief.md"; BR_LIST="$BR/chief.fleet.json"
BR_GO="$BR/root/.locks/go/77.$SHA"
printf '# chief\n' > "$BR_CHIEF"
br_list() { jq -n --arg d "$BR_DOC" '{workers:[{label:"w1",doc:$d,lane:"native"}]}' > "$BR_LIST"; }
br_doc() { local f="$1"; shift; { printf '> **Completes ticket:** %s\n' "$@"; printf '\n## Results\n\n- 10:00 READY 77 x GREEN\n'; } > "$f"; }
br_run() {
  rc=0; out=$(HANDOVER_DIR="$BR/root" bash "$SCRIPT" --no-deliver --doc "$BR_CHIEF" "$@" 77 "$SHA" 2>&1) || rc=$?
  body=$(cat "$BR_GO" 2>/dev/null)
}
br_fresh() { rm -f "$BR_GO"; br_list; br_doc "$BR_DOC" "$1"; }
br_says_no() {
  check "$1: exit 0" "$rc" 0
  contains "$1: the note names the document" "$out" "go: brief - $2 says Completes ticket: no"
  contains "$1: the GO file says so" "$body" "brief=says-no"
  check "$1: the path is the last line" "${out##*$'\n'}" "$BR_GO"
}
br_not_compared() {
  check "$1: exit 0" "$rc" 0
  contains "$1: the note says no brief was compared" "$out" "go: brief - no worker brief was compared for PR #77"
  contains "$1: the GO file says so" "$body" "brief=not-compared"
  check "$1: the path is the last line" "${out##*$'\n'}" "$BR_GO"
}
br_silent() {
  check "$1: exit 0" "$rc" 0
  check "$1: no note" "$(grep -c '^go: brief' <<< "$out")" 0
  check "$1: no brief= line" "$(grep -c '^brief=' <<< "$body")" 0
}
br_gate() { bash -c '. "$1"; go_gate_contract 77 "$2" "$3" o/r' _ "$HERE/../../lib/go-gate.sh" "$SHA" "$BR/root" 2>&1; }

br_fresh no; br_run --contract yes
br_says_no "N1 the listed brief says no" "$BR_DOC"
check "N8 the gate still reads the contract of a says-no file" "$(br_gate)" yes
br_fresh yes; br_run --contract yes
br_silent "N2 the brief says yes"
br_fresh no
READY_STUB_BODY='## Ticket coverage\n- ask: done\n\nRemaining: the docs follow\n\nRED then GREEN: the new row failed before the change\n' br_run --contract no
br_silent "N3 the brief says no, --contract no"
rm -f "$BR_GO" "$BR_LIST"; br_run --contract yes
br_not_compared "N4 no brief"
check "N8 the gate still reads the contract of a not-compared file" "$(br_gate)" yes
br_fresh yes; rm -f "$BR_LIST"; br_doc "$BR_NAMED" no; br_run --contract yes --worker-doc "$BR_NAMED"
br_says_no "N5 the named brief says no" "$BR_NAMED"
br_fresh yes; br_run --contract yes --worker-doc "$BR/absent.md"
br_not_compared "N6 the named brief is missing"
contains "N6: the note names the file" "$out" "(cannot read $BR/absent.md)"
br_fresh no; br_doc "$BR_NAMED" yes; br_run --contract yes --worker-doc "$BR_NAMED"
br_says_no "N7 the named brief says yes, the list says no" "$BR_DOC"
br_fresh yes; printf '{' > "$BR_LIST"; br_run --contract yes
br_not_compared "N9 the list of workers is broken"
contains "N9: the note names the list" "$out" "(cannot read $BR_LIST)"
br_fresh yes; printf '## Results\n\n- 10:00 READY 77 x GREEN\n' > "$BR_DOC"; br_run --contract yes
br_not_compared "N10 the brief has no line"
br_fresh yes; printf '## Results\n\n> **Completes ticket:** yes\n- 10:00 READY 77 x GREEN\n' > "$BR_DOC"; br_run --contract yes
br_not_compared "N10 the line stands below Results"
br_fresh yes; br_doc "$BR_DOC" yes no; br_run --contract yes
br_says_no "N11 one brief says yes and no" "$BR_DOC"
for br_mode in "--repo a/b --trust-reviewed q" "--fix-main-red 5"; do
  br_fresh yes; br_doc "$BR_NAMED" yes
  rc=0
  # shellcheck disable=SC2086  # word-splitting the mode IS the point
  out=$(HANDOVER_DIR="$BR/root" bash "$SCRIPT" $br_mode --worker-doc "$BR_NAMED" 77 "$SHA" 2>&1) || rc=$?
  check "N12 [$br_mode]: exit 2" "$rc" 2
  contains "N12 [$br_mode]: the message names the option" "$out" "go: --worker-doc belongs to a himmel merge GO"
done
br_fresh yes; rm -f "$BR_LIST"; br_run --contract yes
br_not_compared "N14 first call without a brief"
br_doc "$BR_NAMED" no; br_run --contract yes --worker-doc "$BR_NAMED"
br_says_no "N14 second call with it" "$BR_NAMED"
check "N14: one brief= line" "$(grep -c '^brief=' <<< "$body")" 1
br_fresh no; printf -- '- 11:00 READY 78 y GREEN\n' >> "$BR_DOC"; br_run --contract yes
br_says_no "N15 an older READY line names this PR" "$BR_DOC"

I6_ROOT="$GO_TMP/i6-root"; mkdir -p "$I6_ROOT" "$HOME/.claude/projects/i6"
export HIMMEL_ROUTE_LEDGER="$GO_TMP/i6-route-ledger.jsonl"
I6_SID=11111111-1111-4111-8111-111111111111
I6_ROUTE=$(node "$HERE/../../lanes/route.mjs" ask --kind judge --phase first --delta-class trust --head "$SHA" --no-lanes --record | jq -er .route_id) || exit 1
bash "$HERE/../launch-record.sh" i6 native native judge "$I6_SID" opus "$I6_ROUTE" high || exit 1
I6_FILE="$I6_ROOT/$VSCOPE/verdicts/i6/judge.md"
mkdir -p "$(dirname "$I6_FILE")"
printf "# VERDICT i6 - judge\n\nwriter-session: %s\n\n## Verdict\n\n**GO** for head \`%s\`.\n\npr: 77\nmodel: opus\neffort: high\nroute_id: %s\n\nreason\n" \
  "$I6_SID" "$SHA" "$I6_ROUTE" > "$I6_FILE"
vsign i6 "$I6_FILE" || exit 1
I6_TRANSCRIPT="$HOME/.claude/projects/i6/$I6_SID.jsonl"
i6_go() { HANDOVER_DIR="$I6_ROOT" bash "$SCRIPT" --no-deliver --contract yes --trust-reviewed i6 77 "$SHA"; }
printf '{"type":"assistant","message":{"model":"sonnet"}}\n' > "$I6_TRANSCRIPT"
rc=0; out=$(i6_go 2>&1) || rc=$?
check "I6: a trust verdict run on Sonnet is refused" "$rc" 5
contains "I6: the refusal identifies the effective model" "$out" "sonnet"
rm -f "$I6_TRANSCRIPT"
rc=0; out=$(i6_go 2>&1) || rc=$?
check "I6: an unreadable judge run is refused" "$rc" 5
printf '{"type":"assistant","message":{"model":"opus"}}\n' > "$I6_TRANSCRIPT"
rc=0; out=$(i6_go 2>&1) || rc=$?
check "I6 control: the same trust verdict run on Opus passes" "$rc" 0
cp "$I6_FILE" "$GO_TMP/i6-routed-keep"
sed '$d' "$GO_TMP/i6-routed-keep" | sed 's/^model: opus$/model: opus\nprovider: claude/' > "$I6_FILE"
vsign i6 "$I6_FILE" || exit 1
rc=0; out=$(i6_go 2>&1) || rc=$?
check "N3: provider claude with the opus alias, no prior, is written" "$rc" 0
cp "$GO_TMP/i6-routed-keep" "$I6_FILE"

N_CO="$GO_TMP/n-co"; N_ROOT="$GO_TMP/n-root"; mkdir -p "$N_ROOT"
N_REAL="$(cd "$HERE/../../.." && pwd)"
git clone -q --shared --no-checkout "$N_REAL" "$N_CO" || exit 1
n_git() { git -C "$N_CO" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
N_MAIN=$(git -C "$N_REAL" rev-parse refs/remotes/origin/main) || exit 1
n_git remote set-url origin "$(git -C "$N_REAL" remote get-url origin)" || exit 1
n_git update-ref refs/remotes/origin/main "$N_MAIN" || exit 1
n_git checkout -q -b fix/n-carry "$N_MAIN" || exit 1
N_BLOB=$(printf 'fixture\n' | n_git hash-object -w --stdin) || exit 1
N_ROWS=$(n_git ls-tree "$N_MAIN") || exit 1
N_TREE=$(printf '%s\n100644 blob %s\tready-pass-fixture.md\n' "$N_ROWS" "$N_BLOB" | n_git mktree) || exit 1
n_commit() { n_git commit-tree "$N_TREE" -p "$2" -m "feat(x): [$KP-1] ready-pass $1"; }
N_J=$(n_commit j "$N_MAIN") || exit 1
N_H=$(n_commit h "$N_J") || exit 1
N_S=$(n_commit s "$N_H") || exit 1
ready_pass_ledger "$N_CO" "$N_J" "$N_H" "$N_S"
N_SUITES=$(n_git ls-files '*test-*.sh' | jq -Rsc 'split("\n") | map(select(. != ""))') || exit 1
N_GD=$(n_git rev-parse --path-format=absolute --git-common-dir) || exit 1
for h in "$N_H" "$N_S"; do
  jq -nc --arg h "$h" --argjson s "$N_SUITES" '{kind:"impacted",status:"ok",branch:"b",head:$h,rc:0,skip_n:0,local_pass:$s}' >> "$N_GD/cr-critic-scores.jsonl" || exit 1
done
N_SID_J=33333333-3333-4333-8333-333333333333
N_SID_H=44444444-4444-4444-8444-444444444444
N_RJ=$(node "$HERE/../../lanes/route.mjs" ask --kind judge --phase first --delta-class trust --head "$N_J" --no-lanes --record | jq -er .route_id) || exit 1
N_RH=abcdfeedf00d
jq -nc --arg r "$N_RH" --arg h "$N_H" --arg j "$N_J" \
  '{v:1,event:"ask",kind:"ask",route_id:$r,rule:"J2",class:"standard",asked:{kind:"judge",phase:"re-judge",delta_class:"finding",head:$h,judged_head:$j,prior_qid:"nq"}}' >> "$HIMMEL_ROUTE_LEDGER"
bash "$HERE/../launch-record.sh" nq native native judge "$N_SID_J" opus "$N_RJ" high || exit 1
bash "$HERE/../launch-record.sh" n1 native native judge "$N_SID_H" opus "$N_RH" high || exit 1
printf '{"type":"assistant","message":{"model":"opus"}}\n' > "$HOME/.claude/projects/i6/$N_SID_J.jsonl"
n_verdict() {
  local f="$N_ROOT/$VSCOPE/verdicts/$1/judge.md"
  mkdir -p "$(dirname "$f")"
  # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
  printf '# VERDICT %s - judge\n\nwriter-session: %s\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: 77\nmodel: opus\neffort: high\nroute_id: %s\n\nreason\n' \
    "$1" "$2" "$3" "$4" "$5" > "$f"
  vsign "$1" "$f"
}
n_verdict nq "$N_SID_J" NO-GO "$N_J" "$N_RJ" || exit 1
n_verdict n1 "$N_SID_H" GO "$N_H" "$N_RH" || exit 1
mkdir -p "$GO_TMP/n-bin"
printf '#!/usr/bin/env bash\ncase " $* " in *" fetch "*) exit 0 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$GO_TMP/n-bin/git"
chmod +x "$GO_TMP/n-bin/git"
n_go() { PATH="$GO_TMP/n-bin:$PATH" HIMMEL_REPO="$N_CO" READY_STUB_HEAD="$2" HANDOVER_DIR="$N_ROOT" bash "$SCRIPT" --no-deliver --contract yes --trust-reviewed "$1" 77 "$2"; }
n_lock() { [ -e "$N_ROOT/.locks/go/77.$1" ] && echo go || echo none; }
mkdir -p "$N_ROOT/$VSCOPE/verdicts/n2q"
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT n2q - judge\n\nwriter-session: s\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 77\nmodel: claude-sonnet-5-5\neffort: high\n\nreason\n' "$N_S" > "$N_ROOT/$VSCOPE/verdicts/n2q/judge.md"
vsign n2q "$N_ROOT/$VSCOPE/verdicts/n2q/judge.md" || exit 1
printf '{"type":"assistant","message":{"model":"sonnet"}}\n' > "$HOME/.claude/projects/i6/$N_SID_H.jsonl"
rc=0; out=$(n_go n1 "$N_H" 2>&1) || rc=$?
check "N1: an Opus declaration run on Sonnet, admitted through a NO-GO anchor, is refused" "$rc" 10
contains "N1: names the strength reason" "$out" "not from a strong-class"
check "N1: no GO written" "$(n_lock "$N_H")" "none"
check "N1: the delta to the descendant classifies none" \
  "$(cd "$N_CO" && HANDOVER_DIR="$N_ROOT" bash "$HERE/delta-class.sh" --qid n1 "$N_H" "$N_S" 2>/dev/null)" "none"
rc=0; out=$(n_go n2q "$N_S" 2>&1) || rc=$?
check "N1: the same record as the only prior carries nothing" "$rc" 10
contains "N1: the prior refusal names the strength reason" "$out" "not from a strong-class"
check "N1: no GO written at the descendant" "$(n_lock "$N_S")" "none"
printf '{"type":"assistant","message":{"model":"opus"}}\n' > "$HOME/.claude/projects/i6/$N_SID_H.jsonl"
rc=0; out=$(n_go n1 "$N_H" 2>&1) || rc=$?
check "N2: the same record run on Opus is written" "$rc" 0
[ "$rc" -eq 0 ] || printf '%s\n' "$out"
rc=0; out=$(n_go n2q "$N_S" 2>&1) || rc=$?
check "N2: and as the only prior it carries the descendant" "$rc" 0
[ "$rc" -eq 0 ] || printf '%s\n' "$out"
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/nq.log" "$HIMMELCTL_CACHE_DIR/launch-logs/n1.log"

M_ROOT="$GO_TMP/m-root"; mkdir -p "$M_ROOT"
M_BLOB=$(printf 'core fixture\n' | n_git hash-object -w --stdin) || exit 1
M_TREE=$(export GIT_INDEX_FILE="$GO_TMP/m-index"; n_git read-tree "$N_TREE" \
  && n_git update-index --add --cacheinfo "100644,$M_BLOB,scripts/guardrails/ready-pass-13877.md" \
  && n_git write-tree) || exit 1
M_C=$(n_git commit-tree "$M_TREE" -p "$N_J" -m "feat(x): [$KP-1] ready-pass guard") || exit 1
M_P=$(n_commit p "$N_J") || exit 1
ready_pass_ledger "$N_CO" "$M_C" "$M_P"
for h in "$M_C" "$M_P"; do
  jq -nc --arg h "$h" --argjson s "$N_SUITES" '{kind:"impacted",status:"ok",branch:"b",head:$h,rc:0,skip_n:0,local_pass:$s}' >> "$N_GD/cr-critic-scores.jsonl" || exit 1
done
m_sonnet() {
  local f="$M_ROOT/$VSCOPE/verdicts/$1/judge.md"
  mkdir -p "$(dirname "$f")"
  # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
  printf '# VERDICT %s - judge\n\nwriter-session: s\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 77\nmodel: claude-sonnet-5-5\neffort: high\n\nreason\n' "$1" "$2" > "$f"
  vsign "$1" "$f"
}
M_T3="$GO_TMP/m-t3"; mkdir -p "$M_T3"
# shellcheck disable=SC2016  # the stub body must expand at run time, not here
printf '#!/usr/bin/env bash\ncat "%s/$3.json"\n' "$M_T3" > "$M_T3/t3"; chmod +x "$M_T3/t3"
export T3_SEND_BIN="$M_T3/t3"
bash "$HERE/../../cr/set-impl-family.sh" --model gpt-6.3-astra --source t3:m13877 --actor launcher --worktree "$N_CO" >/dev/null || exit 1
m_opus() {
  local f="$M_ROOT/$VSCOPE/verdicts/$1/judge.md" rid
  rid=$(node "$HERE/../../lanes/route.mjs" ask --kind judge --phase first --delta-class non-trust --head "$N_J" --no-lanes --record | jq -er .route_id) || return 1
  printf '{"thread":{"threadId":"%s","providerInstanceId":"claudeAgent","model":"claude-opus-5-5","options":[{"id":"reasoningEffort","value":"%s"}],"createdBy":"agent"},"error":null}\n' "$2" "$3" > "$M_T3/$2.json"
  bash "$HERE/../launch-record.sh" "$1" bare claude-t3 judge "t3:$2" claude-opus-5-5 "$rid" "$3" --provider claudeAgent --head "$N_J" --branch fix/n9296 --pr 77 >/dev/null || return 1
  mkdir -p "$(dirname "$f")"
  # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
  printf '# VERDICT %s - judge\n\nwriter-session: t3:%s\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 77\nbranch: fix/n9296\nmodel: claude-opus-5-5\neffort: %s\nprovider: claudeAgent\nroute_id: %s\n\nreason\n' "$1" "$2" "$N_J" "$3" "$rid" > "$f"
  vsign "$1" "$f"
}
m_go() { (cd "$N_CO" && PATH="$GO_TMP/n-bin:$PATH" HIMMEL_REPO="$N_CO" READY_STUB_HEAD="$2" HANDOVER_DIR="$M_ROOT" bash "$SCRIPT" --no-deliver --contract yes --trust-reviewed "$1" 77 "$2"); }
m_lock() { [ -e "$M_ROOT/.locks/go/77.$1" ] && echo go || echo none; }
m_opus mmed m13877-med medium || exit 1
m_sonnet mcore "$M_C" || exit 1
m_sonnet mplain "$M_P" || exit 1
rc=0; out=$(m_go mcore "$M_C" 2>&1) || rc=$?
check "13877: an earlier medium GO does not count for a head with a guard file" "$rc" 10
contains "13877: the refusal names the strength reason" "$out" "not from a strong-class"
check "13877: no GO written for the guard head" "$(m_lock "$M_C")" "none"
rc=0; out=$(m_go mplain "$M_P" 2>&1) || rc=$?
check "13877: the same medium GO counts for a head without the guard file" "$rc" 0
[ "$rc" -eq 0 ] || printf '%s\n' "$out"
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/mmed.log"
m_opus mhigh m13877-high high || exit 1
rc=0; out=$(m_go mcore "$M_C" 2>&1) || rc=$?
check "13877: an earlier high GO counts for the head with a guard file" "$rc" 0
[ "$rc" -eq 0 ] || printf '%s\n' "$out"
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/mmed.log" "$HIMMELCTL_CACHE_DIR/launch-logs/mhigh.log"
unset T3_SEND_BIN
I6_OTHER=22222222-2222-4222-8222-222222222222
bash "$HERE/../launch-record.sh" i6-other native native judge "$I6_OTHER" opus "$I6_ROUTE" high || exit 1
printf '{"type":"assistant","message":{"model":"sonnet"}}\n' > "$HOME/.claude/projects/i6/$I6_OTHER.jsonl"
rc=0; out=$(i6_go 2>&1) || rc=$?
check "I6: a second run under the same route also has to pass" "$rc" 5
contains "I6: the additional run refused because its effective model is Sonnet" "$out" "effective model sonnet is below"
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/i6-other.log"
cp "$I6_FILE" "$GO_TMP/i6-routed-verdict"
VPR=77 verdict "$I6_ROOT" i6 "**GO** for head \`$SHA\`." judge
rc=0; out=$(I6_REAL_DATE="$I6_REAL_DATE" I6_DATE=2026-12-14 PATH="$GO_TMP/i6-date:$PATH" i6_go 2>&1) || rc=$?
check "I6 unrouted: an unrouted GO verifies" "$rc" 0
rc=0; out=$(I6_REAL_DATE="$I6_REAL_DATE" I6_DATE=2026-12-15 PATH="$GO_TMP/i6-date:$PATH" i6_go 2>&1) || rc=$?
check "I6 unrouted: an unrouted GO still verifies on and after 2026-12-15 (no dated cutover)" "$rc" 0
I6_NOOP="${I6_FILE%/*}/no-op.md"
awk '/^mac: / { next } { print } /^pr: 77$/ { print "delta: no-op\ndelta-judged: " head }' head="$SHA" "$I6_FILE" > "$I6_NOOP"
vsign i6 "$I6_NOOP" || exit 1
rc=0; out=$(I6_REAL_DATE="$I6_REAL_DATE" I6_DATE=2026-12-15 PATH="$GO_TMP/i6-date:$PATH" i6_go 2>&1) || rc=$?
check "I6 unrouted: a no-op beside an unrouted real GO verifies" "$rc" 0
rm "$I6_NOOP" || exit 1
sed '$d' "$GO_TMP/i6-routed-verdict" > "${I6_FILE%/*}/z-routed.md"
vsign i6 "${I6_FILE%/*}/z-routed.md" || exit 1
rc=0; out=$(i6_go 2>&1) || rc=$?
check "I6 unrouted: a routed GO beside an unrouted GO verifies" "$rc" 0
printf '{"type":"assistant","message":{"model":"sonnet"}}\n' > "$I6_TRANSCRIPT"
rc=0; out=$(i6_go 2>&1) || rc=$?
check "I6 unrouted: a routed GO beside an unrouted GO must still verify its own route" "$rc" 5
printf '{"type":"assistant","message":{"model":"opus"}}\n' > "$I6_TRANSCRIPT"

printf '{"type":"assistant","message":{"model":"gpt-6.2-astra"}}\n' > "$I6_TRANSCRIPT"
rc=0; out=$(i6_go 2>&1) || rc=$?
check "a model ranked on a different lane cannot attest a native judge session" "$rc" 5
contains "refusal names the evidence mismatch" "$out" "native judge lane"
printf '{"type":"assistant","message":{"model":"opus"}}\n' > "$I6_TRANSCRIPT"

LANE_ROOT="$GO_TMP/i6-lane"
LANE_DIR="$LANE_ROOT/$VSCOPE/verdicts/lane-pr77"; mkdir -p "$LANE_DIR"
printf "# VERDICT lane-pr77 - lane\n\nwriter-session: %s\n\n## Verdict\n\n**GO** for head \`%s\`.\n\npr: 77\nmodel: opus\neffort: high\nroute_id: 0123456789ab\nlane-rubric: R1-R4\n\nreason\n" \
  "$I6_SID" "$SHA" > "$LANE_DIR/lane.md"
vsign lane-pr77 "$LANE_DIR/lane.md" || exit 1
lane_trust() { bash -c '. "$1"; go_trust_verdict "$2" "$3" "$4" "$5" 77' _ "$HERE/../../lib/go-gate.sh" "$LANE_ROOT" "$1" "$SHA" "$(git -C "$HERE" rev-parse --show-toplevel)"; }
rc=0; out=$(lane_trust lane-pr77 2>&1) || rc=$?
check "lane record: a lane-pr record is exempt from the route check" "$rc" 0
mkdir -p "$LANE_ROOT/$VSCOPE/verdicts/j77"
sed '/^mac: /d; s/^# VERDICT lane-pr77 - lane$/# VERDICT j77 - lane/' "$LANE_DIR/lane.md" > "$LANE_ROOT/$VSCOPE/verdicts/j77/lane.md"
vsign j77 "$LANE_ROOT/$VSCOPE/verdicts/j77/lane.md" || exit 1
rc=0; out=$(lane_trust j77 2>&1) || rc=$?
check "lane record control: the same record under a judge qid still has its route checked" "$rc" 2
contains "lane record control: the refusal is the route check" "$out" "judge route refused"
mkdir -p "$LANE_ROOT/$VSCOPE/verdicts/lane-pr77x"
sed '/^mac: /d; s/^# VERDICT lane-pr77 - lane$/# VERDICT lane-pr77x - lane/' "$LANE_DIR/lane.md" > "$LANE_ROOT/$VSCOPE/verdicts/lane-pr77x/lane.md"
vsign lane-pr77x "$LANE_ROOT/$VSCOPE/verdicts/lane-pr77x/lane.md" || exit 1
rc=0; out=$(lane_trust lane-pr77x 2>&1) || rc=$?
check "lane record control: a lane-pr qid with a non-digit suffix still has its route checked" "$rc" 2
contains "lane record control: the suffixed qid's refusal is the route check" "$out" "judge route refused"

ROOT2A="$GO_TMP/root2a"; mkdir -p "$ROOT2A"
rc=0; HANDOVER_DIR="$ROOT2A" CHIEF_SESSION_NAME=chief-x CONSOLE_SESSION_NAME=console-y bash "$SCRIPT" --contract yes 77 "$SHA" >/dev/null 2>&1 || rc=$? # old-term-ok
check "write: CHIEF_SESSION_NAME set -> exit 0" "$rc" "0"
contains "write: by= is CHIEF_SESSION_NAME beside the retired name" "$(cat "$ROOT2A/.locks/go/77.$SHA" 2>/dev/null)" "by=chief-x"
ROOT2A2="$GO_TMP/root2a2"; mkdir -p "$ROOT2A2"
rc=0; HANDOVER_DIR="$ROOT2A2" CONSOLE_SESSION_NAME=console-y bash "$SCRIPT" --contract yes 77 "$SHA" >/dev/null 2>&1 || rc=$? # old-term-ok
check "write: the retired CONSOLE_SESSION_NAME alone -> exit 0" "$rc" "0" # old-term-ok
check "write: the retired CONSOLE_SESSION_NAME is not the by= name" "$(grep -c 'console-y' "$ROOT2A2/.locks/go/77.$SHA" 2>/dev/null)" "0" # old-term-ok

RB="$HERE/reply-readback.sh"
RBI="$GO_TMP/rb-inbox.md"; : > "$RBI"
bash "$RB" scan "$RBI" 0 '- 19:21Z [telegram from=1 chat=2 reply_to=77] Yes, but only for High bugs' >/dev/null
ROOTRB="$GO_TMP/rootrb"; mkdir -p "$ROOTRB"
rc=0; out="$(HANDOVER_DIR="$ROOTRB" HIMMEL_CHIEF_INBOX="$RBI" bash "$SCRIPT" --contract yes 77 "$SHA" 2>&1)" || rc=$?
check "s2b: an open READ-BACK-OWED mark refuses the GO (exit 3)" "$rc" "3"
contains "s2b: the refusal names the read-back" "$out" "read-back owed"
check "s2b: no GO file is written while the mark is open" "$(find "$ROOTRB/.locks/go" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
bash "$RB" confirm "$RBI" 1 --words "yes, High only" >/dev/null
rc=0; HANDOVER_DIR="$ROOTRB" HIMMEL_CHIEF_INBOX="$RBI" bash "$SCRIPT" --contract yes 77 "$SHA" >/dev/null 2>&1 || rc=$?
check "s2b: the same GO passes once the mark is confirmed" "$rc" "0"
RBN="$GO_TMP/rb-none.md"; : > "$RBN"
rc=0; HANDOVER_DIR="$ROOTRB" HIMMEL_CHIEF_INBOX="$RBN" bash "$SCRIPT" --contract yes 77 "$SHA" >/dev/null 2>&1 || rc=$?
check "s2b control: an inbox with no mark does not refuse" "$rc" "0"

mkdir -p "$GO_TMP/no-read-token"; : > "$GO_TMP/no-read-token/.env"
ROOT2B="$GO_TMP/root2b"; mkdir -p "$ROOT2B"
rc=0; out="$(GH_READ_ENV_ROOT="$GO_TMP/no-read-token" HANDOVER_DIR="$ROOT2B" CHIEF_SESSION_NAME=chief-x bash "$SCRIPT" --contract yes 77 "$SHA" 2>&1)" || rc=$?
check "read token unset -> go.sh still exits 0" "$rc" "0"
check "read token unset -> the GO is written" "$(test -f "$ROOT2B/.locks/go/77.$SHA" && echo yes)" "yes"

rc=0; HANDOVER_DIR="$ROOT" bash "$SCRIPT" --contract yes 78 "$SHA" >/dev/null 2>&1 || rc=$?
check "fallback: exit 0" "$rc" "0"
grepq "$(cat "$ROOT/.locks/go/78.$SHA" 2>/dev/null)" -Ex 'by=[^@]+@.+' \
  && echo "ok - fallback: by=<user>@<host>" || { echo "FAIL - fallback: by= not <user>@<host>"; fails=$((fails+1)); }

rc=0; HANDOVER_DIR="$ROOT" CHIEF_SESSION_NAME=chief-y bash "$SCRIPT" --contract yes 77 "$SHA" >/dev/null 2>&1 || rc=$?
check "rewrite: exit 0" "$rc" "0"
contains "rewrite: overwritten in place" "$(cat "$GO" 2>/dev/null)" "by=chief-y"
check "rewrite: one head= line, not appended" "$(grep -c '^head=' "$GO" 2>/dev/null)" "1"
leftover=0
for f in "$ROOT/.locks/go"/.go.*; do [ -e "$f" ] && leftover=$((leftover+1)); done
check "rewrite: no temp file left behind" "$leftover" "0"

LEGROOT="$GO_TMP/legroot"; mkdir -p "$LEGROOT"
rc=0; out="$(HANDOVER_DIR="$LEGROOT" HIMMEL_CONSOLE_LEG=1 _as_claude bash "$SCRIPT" --contract yes 77 "$SHA" 2>&1)" || rc=$?
check "worker marker: exit 3" "$rc" "3"
contains "worker marker: names the reason" "$out" "chief-spawned worker"
check "worker marker: nothing written" "$(ls -A "$LEGROOT")" ""
LEGHOME="$GO_TMP/leghome"; mkdir -p "$LEGHOME"
rc=0; HOME="$LEGHOME" HANDOVER_DIR="$LEGROOT" HIMMEL_CONSOLE_LEG=1 _as_claude bash "$SCRIPT" --contract yes 77 "$SHA" >/dev/null 2>&1 || rc=$?
check "worker marker: exit 3 with a fresh HOME" "$rc" "3"
check "worker marker: no GO key minted" "$(find "$LEGHOME" -type f | wc -l | tr -d ' ')" "0"
rc=0; HANDOVER_DIR="$LEGROOT" HIMMEL_CONSOLE_LEG=0 _as_claude bash "$SCRIPT" --contract yes 77 "$SHA" >/dev/null 2>&1 || rc=$?
check "worker marker: a falsy marker is no marker" "$rc" "0"

AGYW="$GO_TMP/agy-chain"; mkdir -p "$AGYW/bin"
stand_in_program "$(command -v bash)" "$AGYW/bin/agy"
# shellcheck disable=SC2016  # the single quotes hold the chain command for a child shell
_as_agy() { "$AGYW/bin/agy" -c '"$@"; rc=$?; exit $rc' agy "$@"; }
# shellcheck disable=SC2016  # the single quotes hold the chain command for a child shell
[ "$(_as_agy bash -c '. "$1"; agy_lane_role; :' _ "$HERE/../../lib/go-gate.sh" 2>/dev/null)" = worker ] || { echo "FAIL: calibration: the worker chain does not print worker"; exit 1; }
AGYROOT="$GO_TMP/agyroot"; mkdir -p "$AGYROOT"
rc=0; out="$(HANDOVER_DIR="$AGYROOT" _as_agy bash "$SCRIPT" --contract yes 77 "$SHA" 2>&1)" || rc=$?
check "agy worker: exit 3" "$rc" "3"
contains "agy worker: names the reason" "$out" "an Antigravity worker thread"
check "agy worker: nothing written" "$(ls -A "$AGYROOT")" ""

SGROOT="$GO_TMP/sgroot"; mkdir -p "$SGROOT"
rc=0; ( . "$HERE/../../lib/go-gate.sh"; HIMMEL_SIGNER=1 chief_worker ) || rc=$?
check "signer: chief_worker returns 0 (barred) for HIMMEL_SIGNER=1" "$rc" "0"
for sv in 0 false OFF No ''; do
  rc=0; ( . "$HERE/../../lib/go-gate.sh"; HIMMEL_SIGNER="$sv" chief_worker ) || rc=$?
  check "signer: chief_worker returns 1 for a falsy HIMMEL_SIGNER=[$sv]" "$rc" "1"
done
rc=0; out="$(HANDOVER_DIR="$SGROOT" HIMMEL_SIGNER=1 _as_claude bash "$SCRIPT" --contract yes 77 "$SHA" 2>&1)" || rc=$?
check    "signer marker: go.sh exits 3" "$rc" "3"
contains "signer marker: names the reason" "$out" "chief-spawned worker"
check    "signer marker: nothing written" "$(ls -A "$SGROOT")" ""
rc=0; HANDOVER_DIR="$SGROOT" HIMMEL_SIGNER=0 _as_claude bash "$SCRIPT" --contract yes 77 "$SHA" >/dev/null 2>&1 || rc=$?
check    "signer marker: a falsy marker is no marker" "$rc" "0"
rm -rf "$SGROOT"; mkdir -p "$SGROOT"
SGDOC="$SGROOT/doc.md"; printf '# d\n\n## Results\n' > "$SGDOC"
for helper in "status" "append" "next-id"; do
  for sv in "" 1; do
    case "$helper" in
      status)  _o="$(HIMMEL_SIGNER="$sv" bash "$HERE/../queue-lock.sh" status "$SGDOC" 2>&1)"; _rc=$? ;;
      append)  _o="$(HIMMEL_SIGNER="$sv" bash "$HERE/append-results.sh" "$SGDOC" "LIVE x" 2>&1)"; _rc=$? ;;
      next-id) _o="$(HIMMEL_SIGNER="$sv" bash "$HERE/rulings-in-force.sh" next-id --bucket "$SGROOT" 2>&1)"; _rc=$? ;;
    esac
    [ -n "$sv" ] && sg_with_rc="$_rc" || sg_without_rc="$_rc"
  done
  check "signer helper $helper: exits 0 without the marker" "$sg_without_rc" "0"
  check "signer helper $helper: exits 0 with the marker" "$sg_with_rc" "0"
done
for sv in "" 1; do
  sgd="$SGROOT/append-${sv:-plain}.md"; printf '# d\n\n## Results\n' > "$sgd"
  HIMMEL_SIGNER="$sv" bash "$HERE/append-results.sh" "$sgd" "LIVE y" >/dev/null 2>&1
  check "signer helper append: the bullet lands (marker=[$sv])" "$(grep -c 'LIVE y' "$sgd")" "1"
done
rm -rf "$SGROOT"

ROOT6="$(mktemp -d)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
rc=0; out="$(env -u HIMMEL_CONSOLE_LEG HANDOVER_DIR="$ROOT6" HIMMEL_CONSOLE_RELAY=1 bash "$SCRIPT" --contract yes 77 "$SHA" 2>&1)" || rc=$?
check    "relay: exit 3" "$rc" "3"
contains "relay: names the relay" "$out" "chief relay"
check    "relay: no GO file written" "$(find "$ROOT6" -type f | wc -l | tr -d ' ')" "0"
rm -rf "$ROOT6"

FXA10="$GO_TMP/fxa10"; FXW10="$GO_TMP/fxw10"; ROOT10="$GO_TMP/root10"; mkdir -p "$ROOT10"
for fx10 in "$FXA10" "$FXW10"; do
  mkdir -p "$fx10/scripts/handover/chief-kit" "$fx10/scripts/cr"
  git init -q "$fx10"
  cp -R "$HERE/../../lib" "$fx10/scripts/lib"
  cp "$HERE/../../cr/anchor-handoff.sh" "$fx10/scripts/cr/"
  cp "$SCRIPT" "$fx10/scripts/handover/chief-kit/go.sh"
  cp "$HERE/reply-readback.sh" "$fx10/scripts/handover/chief-kit/reply-readback.sh"
done
rc=0
# shellcheck disable=SC2016  # $1/$2 expand in the inner bash
out10="$(unset HIMMEL_CONSOLE_JUDGE; HIMMEL_REPO="$FXA10" HANDOVER_DIR="$ROOT10" HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_JUDGE_NOVERDICT=1 \
    bash -c 'cd "$1/scripts/handover/chief-kit" && env -u HIMMEL_CONSOLE_LEG bash ./go.sh --contract yes 77 "$2"' _ "$FXW10" "$SHA" 2>&1)" || rc=$?
check    "desk: LEG stripped, marker kept: exit 3" "$rc" "3"
contains "desk: LEG stripped, marker kept: refuses as a chief worker" "$out10" "chief-spawned worker"
check    "desk: LEG stripped, marker kept: nothing written" "$(find "$ROOT10" -type f | wc -l | tr -d ' ')" "0"
rc=0
# shellcheck disable=SC2016  # $1/$2 expand in the inner bash
out10="$(HIMMEL_REPO="$FXA10" HANDOVER_DIR="$ROOT10" HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_JUDGE=1 HIMMEL_CONSOLE_JUDGE_NOVERDICT=1 \
    bash -c 'cd "$1/scripts/handover/chief-kit" && v=HIMMEL_CONSOLE_JUD; env -u HIMMEL_CONSOLE_LEG -u ${v}GE_NOVERDICT bash ./go.sh --contract yes 77 "$2"' _ "$FXW10" "$SHA" 2>&1)" || rc=$?
check    "desk: LEG and marker stripped, JUDGE kept: exit 3" "$rc" "3"
contains "desk: LEG and marker stripped, JUDGE kept: refuses as a chief worker" "$out10" "chief-spawned worker"
check    "desk: LEG and marker stripped, JUDGE kept: nothing written" "$(find "$ROOT10" -type f | wc -l | tr -d ' ')" "0"

if grepq "$out" -F -e "the judge writes"; then
  echo "FAIL - relay refusal still claims a judge writes the GO (pre-3133 wording)"
  fails=$((fails+1))
else
  echo "ok - relay refusal does not claim a judge writes the GO"
fi
contains "relay: correctly names the chief as the GO writer" "$out" "only the chief writes a GO"

rc=0; HANDOVER_DIR="$GO_TMP/absent" bash "$SCRIPT" --contract yes 77 "$SHA" >/dev/null 2>&1 || rc=$?
check "no root: exit 1" "$rc" "1"

rc=0; out=$(HANDOVER_DIR="$GO_TMP/PLACEHOLDER-NOT-A-DIR" bash "$SCRIPT" --contract yes 77 "$SHA" 2>&1) || rc=$?
check "invalid root: exit 1" "$rc" "1"
contains "invalid root: resolver names the key" "$out" "HANDOVER_DIR is set but is not a directory"
contains "invalid root: GO refusal names the failure" "$out" "cannot resolve the handover root merge-on-green reads"
contains "invalid root: no GO written" "$out" "no GO written"
check "invalid root: no value disclosed" "$(grep -cF 'PLACEHOLDER-NOT-A-DIR' <<< "$out")" "0"

# shellcheck disable=SC2016  # the literal line go.sh carries, not an expansion
GO_ENTRY_SOURCE_LINE='. "$_ah_d/../../cr/anchor-handoff.sh" || exit 2'
mk_go_entry_tree() {
  mkdir -p "$1/scripts/handover/chief-kit" "$1/scripts/cr"
  git init -q "$1"
  cp "$HERE/../../cr/anchor-handoff.sh" "$1/scripts/cr/anchor-handoff.sh"
  awk -v src="$GO_ENTRY_SOURCE_LINE" '{ print } $0 == src { exit }' "$SCRIPT" > "$1/head.tmp"
  if ! grep -qxF "$GO_ENTRY_SOURCE_LINE" "$1/head.tmp"; then
    echo "FAIL - setup: go.sh no longer carries the expected hand-off sourcing line verbatim, control proves nothing" >&2
    fails=$((fails+1))
  fi
  printf '%s\necho "RAN:%s"\n' "$(cat "$1/head.tmp")" "$2" > "$1/scripts/handover/chief-kit/go.sh"
  rm -f "$1/head.tmp"
}
GENTRY_WT="$GO_TMP/gentry-wt"; GENTRY_ANCHOR="$GO_TMP/gentry-anchor"
mk_go_entry_tree "$GENTRY_WT" branch
mk_go_entry_tree "$GENTRY_ANCHOR" anchor

out=$(cd "$GENTRY_WT" && env -u CR_ANCHOR_HANDED_OFF HIMMEL_REPO="$GENTRY_ANCHOR" bash scripts/handover/chief-kit/go.sh 2>/dev/null)
check "relative entry hands off" "$out" "RAN:anchor"

out=$(cd "$GENTRY_WT" && env -u CR_ANCHOR_HANDED_OFF HIMMEL_REPO="$GENTRY_ANCHOR" bash "$GENTRY_WT/scripts/handover/chief-kit/go.sh" 2>/dev/null)
check "absolute entry runs local" "$out" "RAN:branch"

rc=0; (cd "$GENTRY_WT" && env -u CR_ANCHOR_HANDED_OFF -u HIMMEL_REPO bash scripts/handover/chief-kit/go.sh >/dev/null 2>&1) || rc=$?
check "unset HIMMEL_REPO exits 2" "$rc" "2"

S10="$GO_TMP/s10"; S10_REAL="$GO_TMP/s10-real"
mkdir -p "$S10/scripts/handover/chief-kit" "$S10/scripts/cr" "$S10/scripts/ci" "$S10/handovers" "$S10_REAL"
git init -q "$S10"
cp "$SCRIPT" "$S10/scripts/handover/chief-kit/go.sh"
cp "$HERE/reply-readback.sh" "$S10/scripts/handover/chief-kit/reply-readback.sh"
cp "$HERE/ready-check.sh" "$S10/scripts/handover/chief-kit/ready-check.sh"
cp "$HERE/cr-disposition.sh" "$S10/scripts/handover/chief-kit/cr-disposition.sh"
cp "$HERE/chain-plan-core.sh" "$S10/scripts/handover/chief-kit/chain-plan-core.sh"
mkdir -p "$S10/scripts/eval/deps"
cp "$HERE/../../eval/deps/deps.py" "$S10/scripts/eval/deps/deps.py"
ready_pass_ledger "$S10" "$SHA"
cp -R "$HERE/../../lib" "$S10/scripts/lib"
cp "$HERE/../../ci/ticket-id-internal-authors.txt" "$S10/scripts/ci/ticket-id-internal-authors.txt"
cp "$HERE/../../ci/core-paths.txt" "$S10/scripts/ci/core-paths.txt"
mkdir -p "$S10/scripts/evidence" "$S10/marketplace/plugins/himmel-ops/scripts"
cp "$HERE/../../evidence/required.sh" "$S10/scripts/evidence/required.sh"
mkdir -p "$S10/scripts/verify"
cp "$HERE/../../verify/paths.tsv" "$S10/scripts/verify/paths.tsv"
cp "$HERE"/../../../marketplace/plugins/himmel-ops/scripts/ticket-policy*.mjs "$S10/marketplace/plugins/himmel-ops/scripts/"
cp "$HERE/../../cr/anchor-handoff.sh" "$S10/scripts/cr/anchor-handoff.sh"
cp "$HERE/../../cr/impacted-suites.sh" "$S10/scripts/cr/impacted-suites.sh"
printf '%s\n' "$READY_REPO/.git/objects" > "$S10/.git/objects/info/alternates"
ready_pass_origin "$S10" "$(git -C "$READY_REPO" rev-parse refs/remotes/origin/main)"
cp "$HERE/../../cr/ledger-amend-auth.js" "$S10/scripts/cr/ledger-amend-auth.js"
cp "$HERE/../../cr/clear-review-marker.sh" "$S10/scripts/cr/clear-review-marker.sh"
cp "$HERE/../../cr/claude-floor.mjs" "$S10/scripts/cr/claude-floor.mjs"
cp "$HERE/../../cr/review-round.sh" "$S10/scripts/cr/review-round.sh"
printf 'HANDOVER_DIR=%s\n' "$S10_REAL" > "$S10/.env"
S10_GO=".locks/go/77.$SHA"

rc=0; out=$(cd "$S10" && env -u HANDOVER_DIR -u HIMMEL_REPO bash "$S10/scripts/handover/chief-kit/go.sh" --contract yes 77 "$SHA" 2>&1) || rc=$?
check "unset HANDOVER_DIR -> exit 0" "$rc" "0"
check "unset HANDOVER_DIR -> nothing under the repo stub" "$(find "$S10/handovers" -type f ! -path '*/.locks/interaction/*' | wc -l | tr -d ' ')" "0"
check "unset HANDOVER_DIR -> GO in the .env-configured root" "$([ -f "$S10_REAL/$S10_GO" ] && echo yes)" "yes"
rm -f "$S10_REAL/$S10_GO"

rc=0; (cd "$S10" && env -u HIMMEL_REPO HANDOVER_DIR="$S10/handovers" bash "$S10/scripts/handover/chief-kit/go.sh" --contract yes 77 "$SHA" >/dev/null 2>&1) || rc=$?
check "HANDOVER_DIR=stub -> exit 0" "$rc" "0"
check "HANDOVER_DIR=stub -> nothing under the repo stub" "$(find "$S10/handovers" -type f ! -path '*/.locks/interaction/*' | wc -l | tr -d ' ')" "0"
check "HANDOVER_DIR=stub -> GO in the .env-configured root" "$([ -f "$S10_REAL/$S10_GO" ] && echo yes)" "yes"

printf 'HANDOVER_DIR=%s\n' "$GO_TMP/s10-missing" > "$S10/.env"
rc=0; out=$(cd "$S10" && env -u HANDOVER_DIR -u HIMMEL_REPO bash "$S10/scripts/handover/chief-kit/go.sh" --contract yes 77 "$SHA" 2>&1) || rc=$?
[ "$rc" -ne 0 ] && echo "ok - configured root missing -> non-zero ($rc)" || { echo "FAIL - configured root missing -> rc=0 (GO written where the gate cannot see it)"; fails=$((fails+1)); }
check "configured root missing -> nothing under the repo stub" "$(find "$S10/handovers" -type f ! -path '*/.locks/interaction/*' | wc -l | tr -d ' ')" "0"

printf 'HANDOVER_DIR=%s\n' "$GO_TMP/PLACEHOLDER-NOT-A-DIR" > "$S10/.env" || { echo "FAIL: invalid configured root fixture" >&2; exit 1; }
rc=0; out=$(cd "$S10" && env -u HANDOVER_DIR -u HIMMEL_REPO bash "$S10/scripts/handover/chief-kit/go.sh" --contract yes 77 "$SHA" 2>&1) || rc=$?
check "invalid configured root: exit 1" "$rc" "1"
contains "invalid configured root: resolver names the key" "$out" "HANDOVER_DIR is set but is not a directory"
contains "invalid configured root: GO refusal names the failure" "$out" "cannot resolve the handover root merge-on-green reads"
contains "invalid configured root: no GO written" "$out" "no GO written"
check "invalid configured root: no value disclosed" "$(grep -cF 'PLACEHOLDER-NOT-A-DIR' <<< "$out")" "0"

ROOT11="$GO_TMP/root11"; mkdir -p "$ROOT11"
rc=0; out="$(STUB_GH_REPO_VIEW_FAIL=1 HANDOVER_DIR="$ROOT11" bash "$SCRIPT" --contract yes 79 "$SHA" 2>&1)" || rc=$?
check "gh repo view fails -> exit 1" "$rc" "1"
contains "names the cause" "$out" "gh repo view"
check "nothing written" "$(find "$ROOT11" -type f ! -path '*/.locks/interaction/*' | wc -l | tr -d ' ')" "0"

ROOT12="$GO_TMP/root12"; mkdir -p "$ROOT12"
rc=0; STUB_NWO="a/b" HANDOVER_DIR="$ROOT12" bash "$SCRIPT" --contract yes 80 "$SHA" >/dev/null 2>&1 || rc=$?
check "write with nwo=a/b -> exit 0" "$rc" "0"
GO12="$ROOT12/.locks/go/80.$SHA"
MAC_AB=$(sed -n 's/^mac=//p' "$GO12" 2>/dev/null)
ROOT12B="$GO_TMP/root12b"; mkdir -p "$ROOT12B"
rc=0; STUB_NWO="c/d" HANDOVER_DIR="$ROOT12B" bash "$SCRIPT" --contract yes 80 "$SHA" >/dev/null 2>&1 || rc=$?
check "write with nwo=c/d -> exit 0" "$rc" "0"
MAC_CD=$(sed -n 's/^mac=//p' "$ROOT12B/.locks/go/80.$SHA" 2>/dev/null)
[ -n "$MAC_AB" ] && [ -n "$MAC_CD" ] && [ "$MAC_AB" != "$MAC_CD" ] \
  && echo "ok - different nwo -> different mac for the same pr/sha" \
  || { echo "FAIL - mac [$MAC_AB] does not vary with nwo (got [$MAC_CD] for c/d)"; fails=$((fails+1)); }

ROOT13="$GO_TMP/root13"; mkdir -p "$ROOT13"
GO13="$ROOT13/.locks/go/81.$SHA"
for bad in "" "a b" "x;y" "id|z" "$(printf '%0129d' 0)"; do
  rc=0; HANDOVER_DIR="$ROOT13" bash "$SCRIPT" --contract yes --trust-reviewed "$bad" 81 "$SHA" >/dev/null 2>&1 || rc=$?
  check "--trust-reviewed [$bad] -> exit 2" "$rc" "2"
done
rc=0; HANDOVER_DIR="$ROOT13" bash "$SCRIPT" --contract yes --trust-reviewed judge-N9 >/dev/null 2>&1 || rc=$?
check "--trust-reviewed with no pr/sha -> exit 2" "$rc" "2"
check "nothing written on usage errors" "$(find "$ROOT13" -type f | wc -l | tr -d ' ')" "0"
rc=0; HANDOVER_DIR="$ROOT13" bash "$SCRIPT" --contract yes 81 "$SHA" >/dev/null 2>&1 || rc=$?
MAC_PLAIN=$(sed -n 's/^mac=//p' "$GO13" 2>/dev/null)
check "an ordinary GO has no trust line" "$(grep -c '^trust-reviewed=' "$GO13" 2>/dev/null)" "0"
VPR=81
verdict "$ROOT13" judge-N9 "**GO** for head \`$SHA\`."
verdict "$ROOT13" judge-N8 "**GO** for head \`$SHA\`."
rc=0; HANDOVER_DIR="$ROOT13" bash "$SCRIPT" --contract yes --trust-reviewed judge-N9 81 "$SHA" >/dev/null 2>&1 || rc=$?
check "--trust-reviewed judge-N9 -> exit 0" "$rc" "0"
contains "trust-reviewed= line written" "$(cat "$GO13" 2>/dev/null)" "trust-reviewed=judge-N9"
MAC_T9=$(sed -n 's/^mac=//p' "$GO13" 2>/dev/null)
HANDOVER_DIR="$ROOT13" bash "$SCRIPT" --contract yes --trust-reviewed judge-N8 81 "$SHA" >/dev/null 2>&1
MAC_T8=$(sed -n 's/^mac=//p' "$GO13" 2>/dev/null)
[ -n "$MAC_T9" ] && [ "$MAC_T9" != "$MAC_PLAIN" ] && [ "$MAC_T9" != "$MAC_T8" ] \
  && echo "ok - the mac covers the trust id (differs from the ordinary mac and per id)" \
  || { echo "FAIL - trust mac [$MAC_T9] vs plain [$MAC_PLAIN] vs N8 [$MAC_T8]"; fails=$((fails+1)); }
# shellcheck source=scripts/lib/go-gate.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/go-gate.sh"
rc=0; out=$(go_trust_gate 81 "$SHA" "$ROOT13" o/r) || rc=$?
check "go_trust_gate accepts go.sh's trust GO" "$rc:$out" "0:judge-N8"
VPR=
# shellcheck disable=SC2218  # the read-race test below defines a sed() hook; this is the binary
sed -i.bak 's/^trust-reviewed=.*/trust-reviewed=judge-N7/' "$GO13"
rc=0; go_trust_gate 81 "$SHA" "$ROOT13" o/r >/dev/null || rc=$?
check "go_trust_gate refuses an edited trust id" "$rc" "2"
HANDOVER_DIR="$ROOT13" bash "$SCRIPT" --contract yes 81 "$SHA" >/dev/null 2>&1
rc=0; out=$(go_trust_gate 81 "$SHA" "$ROOT13" o/r) || rc=$?
check "go_trust_gate refuses an ordinary GO" "$rc" "2"
contains "and says how to grant one" "$out" "--trust-reviewed"
rc=0; go_gate 81 "$SHA" "$ROOT13" o/r >/dev/null || rc=$?
check "go_gate still accepts the ordinary GO" "$rc" "0"
cp "$GO13" "$GO13.forged"
printf 'trust-reviewed=forged\n' >> "$GO13.forged"
# shellcheck disable=SC2317,SC2329  # invoked indirectly, by the verifier under test
sed() { command sed "$@"; local r=$?; [ -f "$GO13.forged" ] && mv -f "$GO13.forged" "$GO13"; return "$r"; }
rc=0; out=$(go_trust_gate 81 "$SHA" "$ROOT13" o/r) || rc=$?
unset -f sed
check "a GO swapped between reads never yields a trust id" "$rc" "2"
rm -f "$GO13.forged"

mkdir -p "$ROOT14"
SHA14=$(ready_pass_repo "$READY_REPO" 14) || { echo "FAIL: ready_pass_repo" >&2; exit 1; }
rc=0; out="$(READY_STUB_HEAD="$SHA14" HANDOVER_DIR="$ROOT14" bash "$SCRIPT" --contract yes 82 "$SHA14" 2>&1)" || rc=$?
check    "unreviewed head (no ledger ok row) -> exit 4" "$rc" "4"
contains "names the failed check" "$out" "4. CR ledger"
check    "unreviewed head -> nothing written" "$(find "$ROOT14" -type f ! -path '*/.locks/interaction/*' | wc -l | tr -d ' ')" "0"
ready_pass_ledger "$READY_REPO" "$SHA14"
rc=0; out="$(READY_STUB_HEAD="$SHA" HANDOVER_DIR="$ROOT14" bash "$SCRIPT" --contract yes 82 "$SHA14" 2>&1)" || rc=$?
check    "PR head moved past the sha -> exit 4" "$rc" "4"
check    "moved head -> nothing written" "$(find "$ROOT14" -type f ! -path '*/.locks/interaction/*' | wc -l | tr -d ' ')" "0"
rc=0; out="$(cd "$ROOT14" && HIMMEL_REPO="$ROOT14" READY_STUB_HEAD="$SHA14" HANDOVER_DIR="$ROOT14" bash "$SCRIPT" --contract yes 82 "$SHA14" 2>&1)" || rc=$?
check    "run outside any repo (no ledger to read) -> exit 4" "$rc" "4"
rc=0; out="$(cd "$ROOT14" && HIMMEL_REPO=rel HANDOVER_DIR="$ROOT14" bash "$SCRIPT" --contract yes 82 "$SHA14" 2>&1)" || rc=$?
check    "a relative HIMMEL_REPO -> exit 1 and the exact refusal" "$rc|$out" "1|go: HIMMEL_REPO (rel) is not an absolute path - refusing to let it pick the gated checkout; no GO written"
rc=0; out="$(cd "$ROOT14" && HIMMEL_REPO="$ROOT14/gone" HANDOVER_DIR="$ROOT14" bash "$SCRIPT" --contract yes 82 "$SHA14" 2>&1)" || rc=$?
check    "a HIMMEL_REPO that is not a directory -> exit 1 and the exact refusal" "$rc|$out" "1|go: the gated checkout HIMMEL_REPO ($ROOT14/gone) is not a directory - no GO written"
rc=0; out="$(READY_STUB_HEAD="$SHA14" HANDOVER_DIR="$ROOT14" bash "$SCRIPT" --contract yes 82 "$SHA14" 2>/dev/null)" || rc=$?
check    "reviewed head -> exit 0" "$rc" "0"
check    "reviewed head -> the GO path last" "${out##*$'\n'}" "$ROOT14/.locks/go/82.$SHA14"

ROOT14L="$GO_TMP/root14-later"; ROOT14N="$GO_TMP/root14-none"
mkdir -p "$ROOT14L" "$ROOT14N"
C14A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; C14B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
LATER14='[{"oid":"'"$C14A"'","messageHeadline":"docs(x): ['"$KP"'-1] note (#1)","messageBody":"","parents":{"totalCount":1}},{"oid":"'"$C14B"'","messageHeadline":"fix(x): ['"$KP"'-2] code (#1)","messageBody":"Platforms tested: linux\nSecurity reviewed: manual","parents":{"totalCount":1}}]'
NONE14='[{"oid":"'"$C14A"'","messageHeadline":"docs(x): ['"$KP"'-1] note (#1)","messageBody":"","parents":{"totalCount":1}},{"oid":"'"$C14B"'","messageHeadline":"fix(x): ['"$KP"'-2] code (#1)","messageBody":"","parents":{"totalCount":1}}]'
rc=0; out="$(READY_STUB_COMMITS="$LATER14" READY_STUB_HEAD="$SHA14" HANDOVER_DIR="$ROOT14L" bash "$SCRIPT" --contract yes 82 "$SHA14" 2>&1)" || rc=$?
check    "trailers only on a later commit -> exit 0" "$rc" "0"
check    "later-commit trailers -> the GO path last" "${out##*$'\n'}" "$ROOT14L/.locks/go/82.$SHA14"
rc=0; out="$(READY_STUB_COMMITS="$NONE14" READY_STUB_HEAD="$SHA14" HANDOVER_DIR="$ROOT14N" bash "$SCRIPT" --contract yes 82 "$SHA14" 2>&1)" || rc=$?
check    "no trailer in any commit -> exit 4" "$rc" "4"
contains "no trailer anywhere -> check 5 is the refusal" "$out" "[FAIL] 5."
check    "no trailer anywhere -> nothing written" "$(find "$ROOT14N" -type f ! -path '*/.locks/interaction/*' | wc -l | tr -d ' ')" "0"

mkdir -p "$ROOT15"
t15() {
  local rc=0
  out="$(HANDOVER_DIR="$ROOT15" bash "$SCRIPT" --contract yes --trust-reviewed "$2" 83 "$SHA" 2>&1)" || rc=$?
  check "$1 -> exit 5" "$rc" "5"
  check "$1 -> nothing written" "$(find "$ROOT15/.locks" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
}
t15 "no verdict dir" J1
verdict "$ROOT15" J2 "**NO-GO** for head \`$SHA\`."
t15 "NO-GO verdict" J2
verdict "$ROOT15" J3 "**GO** for head \`$SHA14\`."
t15 "GO for another head" J3
verdict "$ROOT15" J4 "**GO.**"
t15 "GO bound to no head (unparsed)" J4
verdict "$ROOT15" J5 "**GO** for head \`$SHA\`. Ship it."
t15 "trailing text after the head (unparsed)" J5
verdict "$ROOT15" J6 "**GO** for head \`$SHA\`."
verdict "$ROOT15" J6 "**NO-GO** for head \`$SHA\`." second
t15 "a second judge file says NO-GO" J6
verdict "$ROOT15" J7 "**GO** for head \`$SHA\`."
verdict "$ROOT15" J7 "**GO.**" second
t15 "a second judge file is unparsed" J7
mkdir -p "$ROOT15/$VSCOPE/verdicts/J8"
t15 "an empty verdict dir" J8
verdict "$ROOT15/lane" lane-pr83 "**GO** for head \`$SHA\`." lane
t15 "a lane GO alone is not merge trust (I8)" lane-pr83
contains "a lane GO alone: no verdict rules GO" "$out" "rules **GO**"
verdict "$ROOT15" "judge:J9" "**GO** for head \`$SHA\`."
t15 "an id that is not a qid path segment" "judge:J9"
rm -f "$ROOT15/$VSCOPE/verdicts/J2/$KP-1-judge-J2.md" "$ROOT15/$VSCOPE/verdicts/J6/second.md" \
  "$ROOT15/$VSCOPE/verdicts/J4/$KP-1-judge-J4.md" "$ROOT15/$VSCOPE/verdicts/J5/$KP-1-judge-J5.md" \
  "$ROOT15/$VSCOPE/verdicts/J7/second.md"
verdict "$ROOT15" J10 "**GO** for head \`$SHA\`."
rc=0; out="$(HANDOVER_DIR="$ROOT15" bash "$SCRIPT" --contract yes --trust-reviewed J10 83 "$SHA" 2>/dev/null)" || rc=$?
check    "GO verdict for this head -> exit 0" "$rc" "0"
contains "trust id signed in" "$(cat "$ROOT15/.locks/go/83.$SHA" 2>/dev/null)" "trust-reviewed=J10"
verdict "$ROOT15" J11 "**GO** for head \`$SHA\`"
rc=0; HANDOVER_DIR="$ROOT15" bash "$SCRIPT" --contract yes --trust-reviewed J11 83 "$SHA" >/dev/null 2>&1 || rc=$?
check    "no trailing full stop -> exit 0" "$rc" "0"
printf 'fixture\n' > "$READY_REPO/round-fixture.md" && git -C "$READY_REPO" add round-fixture.md || exit 1
git -C "$READY_REPO" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q -m round1
R1_15=$(git -C "$READY_REPO" rev-parse HEAD)
git -C "$READY_REPO" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m round2
R2_15=$(git -C "$READY_REPO" rev-parse HEAD)
ready_pass_ledger "$READY_REPO" "$R2_15"
verdict "$ROOT15" J12 "**NO-GO** for head \`$R1_15\`." round1
verdict "$ROOT15" J12 "**GO** for head \`$R2_15\`." round2
rc=0; READY_STUB_HEAD="$R2_15" HANDOVER_DIR="$ROOT15" bash "$SCRIPT" --contract yes --trust-reviewed J12 83 "$R2_15" >/dev/null 2>&1 || rc=$?
check    "an earlier round's NO-GO on another head is ignored -> exit 0" "$rc" "0"
rm -f "$ROOT15/$VSCOPE/verdicts/J12/round1.md"
mkdir -p "$ROOT15/$VSCOPE/verdicts/J13"
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT J13 - judge\r\n\r\n## Verdict\r\n\r\n**GO** for head `%s`.\r\n\r\npr: 83\r\nmodel: claude-opus-5-5\r\neffort: high\r\n\r\nreason\r\n' "$SHA" \
  > "$ROOT15/$VSCOPE/verdicts/J13/$KP-1-judge-J13.md"
vsign J13 "$ROOT15/$VSCOPE/verdicts/J13/$KP-1-judge-J13.md"
rc=0; HANDOVER_DIR="$ROOT15" bash "$SCRIPT" --contract yes --trust-reviewed J13 83 "$SHA" >/dev/null 2>&1 || rc=$?
check    "a CRLF verdict file -> exit 0" "$rc" "0"

t16() {
  local rc=0
  out="$(HANDOVER_DIR="$ROOT16" bash "$SCRIPT" --contract yes --trust-reviewed "$2" 84 "$SHA" 2>&1)" || rc=$?
  check "$1 -> exit 5" "$rc" "5"
  check "$1 -> nothing written" "$(find "$ROOT16/.locks" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
}
mkdir -p "$ROOT16"
VPR=84
other_verdict() {
  mkdir -p "$ROOT16/$1/verdicts/$2"
  # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
  printf '# VERDICT %s - judge\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 84\n' "$2" "$SHA" > "$ROOT16/$1/verdicts/$2/$KP-1-judge-$2.md"
}
other_verdict "u/not-this-repo" K1
t16 "a GO in another repo bucket" K1
other_verdict "someone-else/$VBUCKET" K2
t16 "a GO under another user" K2
other_verdict "u/not-this-repo" K3
verdict "$ROOT16" K3 "**NO-GO** for head \`$SHA\`."
t16 "own-bucket NO-GO beats another bucket's GO" K3
rm -f "$ROOT16/$VSCOPE/verdicts/K3/$KP-1-judge-K3.md"
verdict "$ROOT16" K4 "**GO** for head \`$SHA\`."
other_verdict "u/not-this-repo" K4
rc=0; HANDOVER_DIR="$ROOT16" bash "$SCRIPT" --contract yes --trust-reviewed K4 84 "$SHA" >/dev/null 2>&1 || rc=$?
check "own-bucket GO still satisfies it -> exit 0" "$rc" "0"
rm -rf "$ROOT16/.locks"
other_verdict "u/$VBUCKET" K5
rc=0; out="$(USER_SLUG='../x' HANDOVER_DIR="$ROOT16" bash "$SCRIPT" --contract yes --trust-reviewed K5 84 "$SHA" 2>&1)" || rc=$?
check "an unresolvable user slug fails closed -> exit 5" "$rc" "5"
contains "and says the scope cannot resolve" "$out" "cannot resolve this repo's <user>/<bucket> verdict scope"

# shellcheck disable=SC2031  # GO_TMP is assigned in testlib-go.sh; the subshell reads are not writes
ROOT17="$GO_TMP/root17"; mkdir -p "$ROOT17"
t17() {
  local rc=0
  out="$(HANDOVER_DIR="$ROOT17" bash "$SCRIPT" --contract yes --trust-reviewed "$2" "$3" "$SHA" 2>&1)" || rc=$?
  check "$1 -> exit 5" "$rc" "5"
  contains "$1 -> says why" "$out" "$4"
  check "$1 -> nothing written" "$(find "$ROOT17/.locks" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
}
VPR=90; verdict "$ROOT17" L1 "**GO** for head \`$SHA\`."
t17 "a GO naming another PR on the same head" L1 91 "names PR #90, not PR #91"
rc=0; HANDOVER_DIR="$ROOT17" bash "$SCRIPT" --contract yes --trust-reviewed L1 90 "$SHA" >/dev/null 2>&1 || rc=$?
check "the same verdict satisfies its own PR -> exit 0" "$rc" "0"
rm -rf "$ROOT17/.locks"
mkdir -p "$ROOT17/$VSCOPE/verdicts/L2"
# shellcheck disable=SC2016  # the backticks are the verdict line literal text
printf '# VERDICT L2 - judge\n\n## Verdict\n\n**GO** for head `%s`.\n\nreason\n' "$SHA" > "$ROOT17/$VSCOPE/verdicts/L2/$KP-1-judge-L2.md"
vsign L2 "$ROOT17/$VSCOPE/verdicts/L2/$KP-1-judge-L2.md"
t17 "a legacy GO with no pr: line" L2 90 "names no PR"
mkdir -p "$ROOT17/$VSCOPE/verdicts/L3"
# shellcheck disable=SC2016  # the backticks are the verdict line literal text
printf '# VERDICT L3 - judge\n\n## Verdict\n\n**GO** for head `%s`.\n\nreason\npr: 90\n' "$SHA" > "$ROOT17/$VSCOPE/verdicts/L3/$KP-1-judge-L3.md"
vsign L3 "$ROOT17/$VSCOPE/verdicts/L3/$KP-1-judge-L3.md"
t17 "a pr: line in the body is not the field" L3 90 "names no PR"
VPR=90; verdict "$ROOT17" L4 "**NO-GO** for head \`$SHA\`."
t17 "a NO-GO naming another PR still vetoes" L4 91 "NO-GO for head"
VPR=

mkdir -p "$ROOT18"
t18() {
  local rc=0
  out="$(HANDOVER_DIR="$ROOT18" bash "$SCRIPT" --contract yes --trust-reviewed "$2" 95 "$SHA" 2>&1)" || rc=$?
  check "$1 -> exit 5" "$rc" "5"
  check "$1 -> nothing written" "$(find "$ROOT18/.locks" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
}
VPR=95
VSIGN=0 verdict "$ROOT18" M1 "**GO** for head \`$SHA\`."
t18 "a hand-written exact-format GO (no mac)" M1
verdict "$ROOT18" M2 "**GO** for head \`$SHA\`."
sed -i.bak 's/^reason$/reasoN/' "$ROOT18/$VSCOPE/verdicts/M2/$KP-1-judge-M2.md"
rm -f "$ROOT18/$VSCOPE/verdicts/M2/"*.bak
t18 "an edited evidence byte invalidates the mac" M2
VEXTRA=$'\ndelta-scope: test-only\ndelta-from: 0123456789abcdef0123456789abcdef01234566\n' verdict "$ROOT18" M3 "**GO** for head \`$SHA\`."
t18 "a signed scope-round record is not merge trust" M3
verdict "$ROOT18" M4 "**GO** for head \`$SHA\`."
rc=0; HANDOVER_DIR="$ROOT18" bash "$SCRIPT" --contract yes --trust-reviewed M4 95 "$SHA" >/dev/null 2>&1 || rc=$?
check "a signed GO still satisfies --trust-reviewed -> exit 0" "$rc" "0"
VPR=

ROOT19="$GO_TMP/root19"; mkdir -p "$ROOT19"
t19() {
  local rc=0
  out="$(HANDOVER_DIR="$ROOT19" bash "$SCRIPT" --contract yes --trust-reviewed "$2" 96 "$SHA" 2>&1)" || rc=$?
  check "$1 -> exit 5" "$rc" "5"
  contains "$1 -> says why" "$out" "cannot be read whole"
  check "$1 -> nothing written" "$(find "$ROOT19/.locks" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
}
VPR=96
verdict "$ROOT19" N1 "**GO** for head \`$SHA\`."
verdict "$ROOT19" N1 "**NO-GO** for head \`$SHA\`." zz-nogo
printf 'x\0y\n' >> "$ROOT19/$VSCOPE/verdicts/N1/zz-nogo.md"
t19 "a NUL-bearing sibling beside a signed GO" N1
verdict "$ROOT19" N2 "**GO** for head \`$SHA\`."
: > "$ROOT19/$VSCOPE/verdicts/N2/zz-empty.md"
t19 "an empty sibling beside a signed GO" N2
verdict "$ROOT19" N3 "**GO** for head \`$SHA\`."
verdict "$ROOT19" N3 "**NO-GO** for head \`$SHA\`." zz-locked
chmod 000 "$ROOT19/$VSCOPE/verdicts/N3/zz-locked.md"
if [ "$(id -u)" != 0 ]; then
  t19 "a mode-000 sibling beside a signed GO" N3
fi
chmod 600 "$ROOT19/$VSCOPE/verdicts/N3/zz-locked.md"
VPR=

ROOT20="$GO_TMP/root20"; mkdir -p "$ROOT20"
rc=0; out="$(HANDOVER_DIR="$ROOT20" bash "$SCRIPT" --fix-main-red 37964772913 97 "$SHA" 2>&1)" || rc=$?
check "--fix-main-red writes -> exit 0" "$rc" "0"
check "prints the fix-GO path" "$out" "$ROOT20/.locks/go/fix-main-red.97.$SHA.37964772913"
F20="$ROOT20/.locks/go/fix-main-red.97.$SHA.37964772913"
contains "names the red run" "$(cat "$F20" 2>/dev/null)" "fix-main-red-run=37964772913"
contains "carries head=" "$(cat "$F20" 2>/dev/null)" "head=$SHA"
check "no ordinary GO is written beside it" "$(compgen -G "$ROOT20/.locks/go/97.*" | wc -l | tr -d ' ')" "0"
fx_rc() { bash -c '. "$1"; go_fixred_gate 97 "$2" "$3" o/r "$4"' _ "$HERE/../../lib/go-gate.sh" "$SHA" "$ROOT20" "$1" >/dev/null 2>&1; echo $?; }
check "the gate accepts it for the red run" "$(fx_rc 37964772913)" "0"
check "the gate refuses it for another run" "$(fx_rc 37964772914)" "2"
for bad in "abc" "0123" "-1" "" "1 2"; do
  rc=0; HANDOVER_DIR="$ROOT20" bash "$SCRIPT" --fix-main-red "$bad" 97 "$SHA" >/dev/null 2>&1 || rc=$?
  check "run id '$bad' -> exit 2" "$rc" "2"
done
rc=0; HANDOVER_DIR="$ROOT20" bash "$SCRIPT" --fix-main-red 37964772913 --trust-reviewed J1 97 "$SHA" >/dev/null 2>&1 || rc=$?
check "--fix-main-red with --trust-reviewed -> exit 2" "$rc" "2"
ROOT20B="$GO_TMP/root20b"; mkdir -p "$ROOT20B"
rc=0; HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$ROOT20B" _as_claude bash "$SCRIPT" --fix-main-red 37964772913 97 "$SHA" >/dev/null 2>&1 || rc=$?
check "a chief-spawned worker cannot write a fix-GO -> exit 3" "$rc" "3"
check "nothing written by the refused worker" "$(find "$ROOT20B" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"

ROOT21="${ROOT%/*}/root21"; mkdir -p "$ROOT21"
TP21_ORIGIN="${ROOT%/*}/tp21-origin.git"; TP21_ANCHOR="${ROOT%/*}/tp21-anchor"
git init -q --bare "$TP21_ORIGIN"
git init -q "$TP21_ANCHOR"
mkdir -p "$TP21_ANCHOR/scripts/lib"
cp "$HERE/../../lib/go-gate.sh" "$TP21_ANCHOR/scripts/lib/go-gate.sh"
mkdir -p "$TP21_ANCHOR/scripts/cr"
cp "$HERE/../../cr/impacted-suites.sh" "$HERE/../../cr/anchor-handoff.sh" "$TP21_ANCHOR/scripts/cr/"
cp "$HERE/../../lib/review-default-base.sh" "$TP21_ANCHOR/scripts/lib/"
git -C "$TP21_ANCHOR" add -A
git -C "$TP21_ANCHOR" -c user.name=t -c user.email=t@t commit -q -m init
git -C "$TP21_ANCHOR" remote add origin "$TP21_ORIGIN"
git -C "$TP21_ANCHOR" push -q origin HEAD:refs/heads/main 2>/dev/null
git -C "$TP21_ORIGIN" symbolic-ref HEAD refs/heads/main
export READY_CHECK_ANCHOR="$TP21_ANCHOR"
for shape in scripts/lib/fixtures/anything.txt scripts/lib/env-alias.sh; do
  rc=0; out="$(READY_STUB_TRUST_FILE="$shape" HANDOVER_DIR="$ROOT21" bash "$SCRIPT" --contract yes 85 "$SHA" 2>&1)" || rc=$?
  check    "plain GO on $shape -> exit 8" "$rc" "8"
  contains "$shape refusal names the judge route" "$out" "go.sh --trust-reviewed <judge qid>"
  check    "$shape refusal -> nothing written" "$(find "$ROOT21" -type f | wc -l | tr -d ' ')" "0"
done
VPR=85 verdict "$ROOT21" T1 "**GO** for head \`$SHA\`."
rc=0; READY_STUB_TRUST_FILE=scripts/lib/env-alias.sh HANDOVER_DIR="$ROOT21" bash "$SCRIPT" --contract yes --trust-reviewed T1 85 "$SHA" >/dev/null 2>&1 || rc=$?
check    "--trust-reviewed GO on a trust path -> exit 0" "$rc" "0"
contains "--trust-reviewed GO is written and signed" "$(cat "$ROOT21/.locks/go/85.$SHA" 2>/dev/null)" "trust-reviewed=T1"
rc=0; READY_STUB_TRUST_FILE=docs/a.md HANDOVER_DIR="$ROOT21" bash "$SCRIPT" --contract yes 86 "$SHA" >/dev/null 2>&1 || rc=$?
check    "plain GO on a non-trust diff -> exit 0" "$rc" "0"
rc=0; out="$(READY_STUB_TRUST_LIST_FAIL=1 HANDOVER_DIR="$ROOT21" bash "$SCRIPT" --contract yes 87 "$SHA" 2>&1)" || rc=$?
check    "unreadable trust list -> ready-check refuses, exit 4" "$rc" "4"
check    "unreadable trust list -> nothing written for 87" "$(compgen -G "$ROOT21/.locks/go/87.*" | wc -l | tr -d ' ')" "0"
unset READY_CHECK_ANCHOR

ROOT22="$GO_TMP/root22"; mkdir -p "$ROOT22"
REC22="$ROOT22/$VSCOPE/verdicts/go-pr-77/chief-go-$SHA.md"
rc=0; out="$(HANDOVER_DIR="$ROOT22" CHIEF_SESSION_NAME=chief-x bash "$SCRIPT" --contract yes --model claude-opus-5-5 --effort high 77 "$SHA" 2>&1)" || rc=$?
check "22: a plain GO exits 0" "$rc" "0"
check "22: the GO file is still written" "$(test -f "$ROOT22/.locks/go/77.$SHA" && echo yes)" "yes"
check "22: the GO leaves a persisted record" "$(test -f "$REC22" && echo yes)" "yes"
rec22="$(cat "$REC22" 2>/dev/null || true)"
contains "22: the record rules GO on the head" "$rec22" "**GO** for head \`$SHA\`."
contains "22: the record carries the model" "$rec22" "model: claude-opus-5-5"
contains "22: the record carries the effort" "$rec22" "effort: high"
contains "22: the record names the PR" "$rec22" "pr: 77"
rc=0
# shellcheck disable=SC2031  # the export is scoped to this subshell; the earlier uses are env prefixes
( export HANDOVER_DIR="$ROOT22"; . "$HERE/../../lib/go-gate.sh"; go_trust_verdict "$ROOT22" go-pr-77 "$SHA" "$HERE/../../.." 77 >/dev/null ) || rc=$?
check "22: plain go_trust_verdict refuses go-pr-77 as merge trust" "$rc" "2"
rc=0
HANDOVER_DIR="$ROOT22" bash -c '. "$1"; go_trust_verdict --allow-audit "$2" go-pr-77 "$3" "$4" 77 >/dev/null' _ "$HERE/../../lib/go-gate.sh" "$ROOT22" "$SHA" "$HERE/../../.." || rc=$?
check "22: the record is signed so go_trust_verdict --allow-audit accepts it" "$rc" "0"
check "22: the printed path is still the GO file" "$(printf '%s\n' "$out" | tail -n 1)" "$ROOT22/.locks/go/77.$SHA"
ROOT22B="$GO_TMP/root22b"; mkdir -p "$ROOT22B"
rc=0; HANDOVER_DIR="$ROOT22B" HIMMEL_VERDICT_MODEL=env-model HIMMEL_VERDICT_EFFORT=low bash "$SCRIPT" --contract yes 77 "$SHA" >/dev/null 2>&1 || rc=$?
check "22: a GO with the env model exits 0" "$rc" "0"
contains "22: the env model is recorded" "$(cat "$ROOT22B/$VSCOPE/verdicts/go-pr-77/chief-go-$SHA.md" 2>/dev/null)" "model: env-model"
ROOT22C="$GO_TMP/root22c"; mkdir -p "$ROOT22C"
rc=0; env -u HIMMEL_VERDICT_MODEL -u HIMMEL_VERDICT_EFFORT -u CLAUDE_CODE_EFFORT_LEVEL HANDOVER_DIR="$ROOT22C" bash "$SCRIPT" --contract yes 77 "$SHA" >/dev/null 2>&1 || rc=$?
check "22: a GO with no model or effort anywhere still exits 0" "$rc" "0"
check "22: that GO file is written" "$(test -f "$ROOT22C/.locks/go/77.$SHA" && echo yes)" "yes"
rec22c="$(cat "$ROOT22C/$VSCOPE/verdicts/go-pr-77/chief-go-$SHA.md" 2>/dev/null || true)"
contains "22: model falls back to unknown" "$rec22c" "model: unknown"
contains "22: effort falls back to unknown" "$rec22c" "effort: unknown"
ROOT22D="$GO_TMP/root22d"; mkdir -p "$ROOT22D/$VSCOPE/verdicts" "$GO_TMP/elsewhere22"
ln -s "$GO_TMP/elsewhere22" "$ROOT22D/$VSCOPE/verdicts/go-pr-77"
rc=0; out="$(HANDOVER_DIR="$ROOT22D" bash "$SCRIPT" --contract yes --model m --effort e 77 "$SHA" 2>&1)" || rc=$?
check "22: an unwritable record does not block the GO" "$rc" "0"
check "22: the GO file is written despite it" "$(test -f "$ROOT22D/.locks/go/77.$SHA" && echo yes)" "yes"
contains "22: the failure is a warning" "$out" "verdict record was not persisted"
ROOT22G="$GO_TMP/root22g"; mkdir -p "$ROOT22G"
rc=0; out="$(HIMMEL_TMP_ROOT=relative/scratch HANDOVER_DIR="$ROOT22G" bash "$SCRIPT" --contract yes --model m --effort e 77 "$SHA" 2>&1)" || rc=$?
check "22: a refused scratch root does not block the GO" "$rc" "0"
check "22: the GO file is written despite it" "$(test -f "$ROOT22G/.locks/go/77.$SHA" && echo yes)" "yes"
contains "22: the warning names the refused scratch root and the operator action" "$out" "set HIMMEL_TMP_ROOT to a disk directory"
ROOT22E="$GO_TMP/root22e"; mkdir -p "$ROOT22E"
rc=0; HANDOVER_DIR="$ROOT22E" bash "$SCRIPT" --fix-main-red 4242 77 "$SHA" >/dev/null 2>&1 || rc=$?
check "22: a fix-main-red GO exits 0" "$rc" "0"
check "22: a fix-main-red GO persists no verdict record" "$(test -e "$ROOT22E/$VSCOPE/verdicts/go-pr-77" && echo yes || echo no)" "no"
ROOT22F="$GO_TMP/root22f"; mkdir -p "$ROOT22F"
rc=0; HANDOVER_DIR="$ROOT22F" bash "$SCRIPT" --contract yes --model m1 --model m2 78 "$SHA" >/dev/null 2>&1 || rc=$?
check "22: a repeated --model -> exit 2" "$rc" "2"
rc=0; HANDOVER_DIR="$ROOT22F" bash "$SCRIPT" --contract yes --effort high --effort low 78 "$SHA" >/dev/null 2>&1 || rc=$?
check "22: a repeated --effort -> exit 2" "$rc" "2"
check "22: a repeated option writes no GO" "$(test -e "$ROOT22F/.locks/go/78.$SHA" && echo yes || echo no)" "no"
rc=0; out="$(HANDOVER_DIR="$ROOT22F" bash "$SCRIPT" --contract yes --trust-reviewed go-pr-78 78 "$SHA" 2>&1)" || rc=$?
check "22: --trust-reviewed go-pr-78 -> exit 2" "$rc" "2"
contains "22: the refusal names the reserved namespace" "$out" "go-pr-"
check "22: the reserved qid writes no GO" "$(test -e "$ROOT22F/.locks/go/78.$SHA" && echo yes || echo no)" "no"
ROOT22T3="$GO_TMP/root22t3"; mkdir -p "$ROOT22T3"
REC22T3="$ROOT22T3/$VSCOPE/verdicts/go-pr-79/chief-go-$SHA.md"
rc=0; out="$(CLAUDE_CODE_SESSION_ID="" HANDOVER_DIR="$ROOT22T3" bash "$SCRIPT" --contract yes --model gemini-4-neon --effort high --thread-id mcp:launch:chief79 --provider antigravity 79 "$SHA" 2>&1)" || rc=$?
check "22: T3 chief GO with --thread-id and --provider exits 0" "$rc" "0"
rec22t3="$(cat "$REC22T3" 2>/dev/null || true)"
contains "22: T3 chief audit record carries writer-session t3:" "$rec22t3" "writer-session: t3:mcp:launch:chief79"
contains "22: T3 chief audit record carries provider:" "$rec22t3" "provider: antigravity"
rc=0; HANDOVER_DIR="$ROOT22T3" bash -c '. "$1"; go_trust_verdict "$2" go-pr-79 "$3" "$4" 79 >/dev/null' _ "$HERE/../../lib/go-gate.sh" "$ROOT22T3" "$SHA" "$HERE/../../.." || rc=$?
check "22: T3 chief audit record is still refused by plain go_trust_verdict" "$rc" "2"
rc=0; HANDOVER_DIR="$ROOT22F" bash "$SCRIPT" --contract yes --thread-id a --thread-id b 78 "$SHA" >/dev/null 2>&1 || rc=$?
check "22: repeated --thread-id -> exit 2" "$rc" "2"
rc=0; HANDOVER_DIR="$ROOT22F" bash "$SCRIPT" --contract yes --provider a --provider b 78 "$SHA" >/dev/null 2>&1 || rc=$?
check "22: repeated --provider -> exit 2" "$rc" "2"

averdict u/acme--widget W1 "repo: acme/widget"
rc=0; out="$(a23 --repo acme/widget --trust-reviewed W1 88 "$SHA" 2>&1)" || rc=$?
check    "R3: adopted repo trust-reviewed GO -> exit 0" "$rc" "0"
GO23="$ROOT23/.locks/go/88.$SHA"
contains "R3: the GO carries the judge's qid" "$(cat "$GO23" 2>/dev/null)" "trust-reviewed=W1"
rc=0; out=$(go_trust_gate 88 "$SHA" "$ROOT23" acme/widget) || rc=$?
check    "R3: go_trust_gate accepts it for acme/widget" "$rc:$out" "0:W1"
rc=0; go_trust_gate 88 "$SHA" "$ROOT23" o/r >/dev/null || rc=$?
check    "R3: the GO signs acme/widget, not the harness repo" "$rc" "2"
REC23="$ROOT23/u/acme--widget/verdicts/go-pr-88/chief-go-$SHA.md"
contains "R3: the persisted GO record names the repo" "$(cat "$REC23" 2>/dev/null)" "repo: acme/widget"
rm -f "$GO23"
rc=0; a23 --repo acme/widget 88 "$SHA" >/dev/null 2>&1 || rc=$?
check    "R4: --repo without --trust-reviewed -> exit 2" "$rc" "2"
mkdir -p "$ROOT23/.locks/go"
{ printf 'pr=88\nhead=%s\nby=t\nat=t\n' "$SHA"; printf 'mac=%s\n' "$(go_mac 88 "$SHA" acme/widget "")"; } > "$GO23"
rc=0; out=$(go_trust_gate 88 "$SHA" "$ROOT23" acme/widget) || rc=$?
check    "R4: a plain GO for the adopted PR fails the trust gate" "$rc" "2"
rm -f "$GO23"
t23() {
  local label="$1" want="$2" rc=0; shift 2
  a23 "$@" >/dev/null 2>&1 || rc=$?
  check "$label -> exit $want" "$rc" "$want"
  check "$label -> no GO written" "$(test -e "$GO23" && echo yes || echo no)" "no"
}
t23 "merge_allowed false" 6 --repo acme/off --trust-reviewed W1 88 "$SHA"
t23 "a repo not on the list" 6 --repo acme/other --trust-reviewed W1 88 "$SHA"
printf '[{"nwo":"acme/widget","merge_allowed":"true"}]\n' > "$A23_ADOPTED"
t23 "merge_allowed a string" 6 --repo acme/widget --trust-reviewed W1 88 "$SHA"
printf '[{"nwo":"acme/widget","merge_allowed":true},{"nwo":"acme/widget","merge_allowed":true}]\n' > "$A23_ADOPTED"
t23 "a duplicate nwo" 6 --repo acme/widget --trust-reviewed W1 88 "$SHA"
printf 'not json\n' > "$A23_ADOPTED"
t23 "invalid JSON" 6 --repo acme/widget --trust-reviewed W1 88 "$SHA"
printf '{"nwo":"acme/widget","merge_allowed":true}\n' > "$A23_ADOPTED"
t23 "an object, not an array" 6 --repo acme/widget --trust-reviewed W1 88 "$SHA"
rm -f "$A23_ADOPTED"
t23 "a missing allowlist" 6 --repo acme/widget --trust-reviewed W1 88 "$SHA"
printf '[{"nwo":"%s","merge_allowed":true}]\n' "$A23_ORIGIN" > "$A23_ADOPTED"
t23 "the harness repo itself" 6 --repo "$A23_ORIGIN" --trust-reviewed W1 88 "$SHA"
printf '[{"nwo":"acme/widget","merge_allowed":true}]\n' > "$A23_ADOPTED"
A23_BASE=dev t23 "a PR not based on the default branch" 7 --repo acme/widget --trust-reviewed W1 88 "$SHA"
printf '[{"nwo":"acme/widget","merge_allowed":true,"pin_branch":"pin-x"}]\n' > "$A23_ADOPTED"
A23_BASE=pin-x t23 "an adopted row's pin_branch is ignored" 7 --repo acme/widget --trust-reviewed W1 88 "$SHA"
printf '[{"nwo":"acme/widget","merge_allowed":true}]\n' > "$A23_ADOPTED"
averdict "$VSCOPE" W2 ""
t23 "a judge GO in the harness bucket" 5 --repo acme/widget --trust-reviewed W2 88 "$SHA"
averdict u/acme--widget W3 ""
t23 "a record naming no repo" 5 --repo acme/widget --trust-reviewed W3 88 "$SHA"
averdict u/acme--widget W4 "repo: other/widget"
t23 "a record naming another repo" 5 --repo acme/widget --trust-reviewed W4 88 "$SHA"
averdict u/widget W5 "repo: acme/widget"
t23 "a record in a bucket another owner's widget shares" 5 --repo acme/widget --trust-reviewed W5 88 "$SHA"
averdict "$VSCOPE" W5 "repo: acme/$VBUCKET"
rc=0; go_trust_verdict "$ROOT23" W5 "$SHA" "$HERE/../../.." 88 >/dev/null || rc=$?
check    "the harness lookup refuses an adopted repo's record" "$rc" "2"

printf '[{"nwo":"acme/gadget","merge_allowed":true,"himmel_branch":"main"}]\n' > "$A23_ADAPTERS"
averdict u/acme--gadget G1 "repo: acme/gadget"
rc=0; out="$(a23 --repo acme/gadget --trust-reviewed G1 88 "$SHA" 2>&1)" || rc=$?
check    "adapter trust GO from the adapter's bucket -> exit 0" "$rc" "0"
rc=0; out=$(go_trust_gate 88 "$SHA" "$ROOT23" acme/gadget) || rc=$?
check    "go_trust_gate accepts the adapter GO for acme/gadget" "$rc:$out" "0:G1"
rm -f "$GO23"
averdict "$VSCOPE" G2 "repo: acme/gadget"
t23 "an adapter verdict in the harness bucket" 5 --repo acme/gadget --trust-reviewed G2 88 "$SHA"
averdict u/acme--gadget G3 ""
t23 "an adapter record naming no repo" 5 --repo acme/gadget --trust-reviewed G3 88 "$SHA"

PIN23='{"nwo":"acme/gadget","merge_allowed":true,"himmel_branch":"main","pin_branch":"pin-x"}'
printf '[%s]\n' "$PIN23" > "$A23_ADAPTERS"
rc=0; A23_BASE=pin-x a23 --repo acme/gadget --trust-reviewed G1 88 "$SHA" >/dev/null 2>&1 || rc=$?
check    "a PR on the pin branch -> exit 0" "$rc" "0"
check    "a PR on the pin branch writes the GO" "$(test -e "$GO23" && echo yes || echo no)" "yes"
rm -f "$GO23"
A23_BASE=main  t23 "pin_branch set, a PR on himmel_branch" 7 --repo acme/gadget --trust-reviewed G1 88 "$SHA"
A23_BASE=other t23 "pin_branch set, a PR on another base" 7 --repo acme/gadget --trust-reviewed G1 88 "$SHA"
for pv in 42 '"-x"' null false '""'; do
  printf '[{"nwo":"acme/gadget","merge_allowed":true,"himmel_branch":"main","pin_branch":%s}]\n' "$pv" > "$A23_ADAPTERS"
  A23_BASE=main t23 "pin_branch [$pv] never falls back to himmel_branch" 6 --repo acme/gadget --trust-reviewed G1 88 "$SHA"
done
printf '[%s]\n' "$PIN23" > "$A23_ADAPTERS_OTHER"
printf '[{"nwo":"acme/gadget","merge_allowed":true,"himmel_branch":"main"}]\n' > "$A23_ADAPTERS"
A23_BASE=pin-x t23 "pin_branch present only off the default branch" 7 --repo acme/gadget --trust-reviewed G1 88 "$SHA"
rm -f "$A23_ADAPTERS_OTHER"

fx27="$GO_TMP/fx27"
git init -q "$fx27"
fx27_git() { git -C "$fx27" -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }
mkdir -p "$fx27/scripts/ci" "$fx27/src" "$fx27/docs"
printf '^scripts/ci/\n' > "$fx27/scripts/ci/ci-trust-paths.txt"
printf 'x\n' > "$fx27/scripts/ci/x.sh"
seq 1 10 > "$fx27/src/a.txt"
printf 'c\n' > "$fx27/docs/c.md"
fx27_git add -A && fx27_git commit -qm base
fx27_git update-ref refs/remotes/origin/main HEAD
ready_pass_origin "$fx27" HEAD
printf 'read\n' >> "$fx27/docs/c.md"; fx27_git add -A && fx27_git commit -qm "the read change"
J27=$(fx27_git rev-parse HEAD)
fx27_git checkout -q -b docs27 "$J27"
N27d=$(ready_pass_merge_main "$fx27") || { echo "FAIL: ready_pass_merge_main" >&2; exit 1; }
M27=$(fx27_git rev-parse refs/remotes/origin/main)
fx27_git checkout -q -b trust27 "$J27"
printf 'y\n' >> "$fx27/scripts/ci/x.sh"; fx27_git add -A && fx27_git commit -qm trust
N27t=$(fx27_git rev-parse HEAD)
ready_pass_ledger "$fx27" "$N27d" "$N27t"
VPR=

a28rec() {
  local vf="$ROOT23/u/acme--widget/verdicts/W6/$1.md" vmac
  mkdir -p "$ROOT23/u/acme--widget/verdicts/W6"
  # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
  printf '# VERDICT W6 - judge\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 88\nrepo: acme/widget\n%smodel: claude-opus-5-5\neffort: high\n\nreason\n' "$2" "$3" > "$vf"
  # read-sink-ok: test fixture; $vf is a record this helper just wrote under the suite's own temp root
  vmac="$(bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$HERE/../../lib/go-gate.sh" u/acme--widget W6 "$1" < "$vf")" || { echo "FAIL - cannot sign $vf"; fails=$((fails+1)); return 1; }
  printf 'mac: %s\n' "$vmac" >> "$vf"
}
a28rec judge "$J27" ""
a28rec "delta-noop-$N27d" "$N27d" $'delta: no-op\ndelta-judged: '"$J27"$'\ndelta-class: none\ndelta-main: '"$M27"$'\n'
git -C "$fx27" remote set-url origin https://github.com/acme/widget.git
rc=0; (cd "$fx27" && A23_HEAD="$N27d" PATH="$A23_BIN:$PATH" HANDOVER_DIR="$ROOT23" bash "$SCRIPT" --repo acme/widget --trust-reviewed W6 88 "$N27d" >/dev/null 2>&1) || rc=$?
check "adopter delta no-op over a none delta is accepted (exit 0)" "$rc" "0"
check "...and its GO file is written" "$([ -e "$ROOT23/.locks/go/88.$N27d" ] && echo yes || echo no)" "yes"

him28b="$GO_TMP/him28b"; git init -q "$him28b"
roots28b="$GO_TMP/roots28b"; mkdir -p "$roots28b"
git clone -q "$fx27" "$roots28b/widget-clone"
git -C "$roots28b/widget-clone" remote set-url origin https://github.com/acme/widget.git
git -C "$roots28b/widget-clone" update-ref refs/remotes/origin/main "$M27"
git -C "$roots28b/widget-clone" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
cp "$fx27/.git/cr-critic-scores.jsonl" "$roots28b/widget-clone/.git/cr-critic-scores.jsonl"
run28b() {
  local roots=$1; shift
  rm -f "$ROOT23/.locks/go/88.$N27d"
  ( cd "$him28b" && env HIMMEL_FORK_ROOTS="$roots" A23_HEAD="$N27d" PATH="$A23_BIN:$PATH" HANDOVER_DIR="$ROOT23" bash "$SCRIPT" --repo acme/widget --trust-reviewed W6 "$@" 88 "$N27d" >/dev/null 2>&1 )
}
rc=0; run28b "$roots28b" || rc=$?
check "from the himmel checkout the fork checkout is found by its origin (exit 0)" "$rc" "0"
check "...and its GO file is written" "$([ -e "$ROOT23/.locks/go/88.$N27d" ] && echo yes || echo no)" "yes"
rc=0; run28b "$GO_TMP/no-such-root" || rc=$?
check "no fork checkout found -> exit 10" "$rc" "10"
check "...and no GO file is written" "$([ -e "$ROOT23/.locks/go/88.$N27d" ] && echo yes || echo no)" "no"
rc=0; run28b "$GO_TMP/no-such-root" --checkout "$fx27" || rc=$?
check "--checkout names the fork checkout (exit 0)" "$rc" "0"
rc=0; run28b "$roots28b" --checkout "$GO_TMP/not-a-checkout" || rc=$?
check "--checkout that is not a git checkout -> exit 10" "$rc" "10"
check "...and no GO file is written" "$([ -e "$ROOT23/.locks/go/88.$N27d" ] && echo yes || echo no)" "no"
rc=0; ( cd "$him28b" && A23_HEAD="$N27d" PATH="$A23_BIN:$PATH" HANDOVER_DIR="$ROOT23" bash "$SCRIPT" --checkout "$fx27" --trust-reviewed W6 88 "$N27d" >/dev/null 2>&1 ) || rc=$?
check "--checkout without --repo -> exit 2" "$rc" "2"

PJ_FIX="$GO_TMP/pj-fix"; mkdir -p "$PJ_FIX"
cat > "$GO_TMP/bin/jira-pred" <<'STUB'
#!/usr/bin/env bash
f="$PJ_FIX/$1-$2.txt"
[ -f "$f" ] || exit 1
cat "$f"  # read-sink-ok: stub reads its own fixture dir only
STUB
chmod +x "$GO_TMP/bin/jira-pred"
printf '#!/usr/bin/env bash\nexit 1\n' > "$GO_TMP/bin/jira-down"; chmod +x "$GO_TMP/bin/jira-down"
printf '#!/usr/bin/env bash\nexit 1\n' > "$GO_TMP/bin/deps-fail"; chmod +x "$GO_TMP/bin/deps-fail"
pj_link() { local b; for b in "$@"; do printf '1\tBlocks\tinward=%s\toutward=%s\t%s blocks %s\n' "$b" "${KP}-1" "$b" "${KP}-1"; done; }
pj_open() {
  rm -f "$PJ_FIX"/*.txt
  pj_link "${KP}-5" > "$PJ_FIX/links-${KP}-1.txt"
  printf '%s\tTask\tIn Progress\tthe blocker\n' "${KP}-5" > "$PJ_FIX/get-${KP}-5.txt"
}
pj_go() {
  local root="$1"; shift
  PJ_FIX="$PJ_FIX" CHAIN_PLAN_JIRA_CMD="$GO_TMP/bin/jira-pred" HANDOVER_DIR="$root" bash "$SCRIPT" "$@" 2>&1
}
pj_files() { find "$1/$VSCOPE/deps" -name "$2" 2>/dev/null | wc -l | tr -d ' '; }
pj_go_files() { find "$1/.locks/go" -type f -name "77.*" 2>/dev/null | wc -l | tr -d ' '; }

PJ1="$GO_TMP/pj1"; mkdir -p "$PJ1"; pj_open
rc=0; out="$(pj_go "$PJ1" --no-deliver --contract yes 77 "$SHA")" || rc=$?
check "P6: an open predecessor -> exit 12" "$rc" "12"
contains "P6: the refusal names the pair" "$out" "REFUSE-PAIR ${KP}-1 ${KP}-5 open"
check "P6: no GO file is written" "$(pj_go_files "$PJ1")" "0"
check "P6: one go-refused row is recorded" "$(pj_files "$PJ1" 'go-refused-77-*')" "1"

PJ2="$GO_TMP/pj2"; mkdir -p "$PJ2"; pj_open
pj_link "${KP}-5" "${KP}-6" > "$PJ_FIX/links-${KP}-1.txt"
printf '%s\tTask\tTo Do\tthe other blocker\n' "${KP}-6" > "$PJ_FIX/get-${KP}-6.txt"
rc=0; out="$(pj_go "$PJ2" --no-deliver --contract yes 77 "$SHA")" || rc=$?
check "P6: two open predecessors -> exit 12" "$rc" "12"
check "P6: two go-refused rows are recorded" "$(pj_files "$PJ2" 'go-refused-77-*')" "2"

PJ3="$GO_TMP/pj3"; mkdir -p "$PJ3"; pj_open
rc=0; out="$(pj_go "$PJ3" --pred-override "wrong link" --contract yes 77 "$SHA")" || rc=$?
check "P6: --pred-override -> exit 0" "$rc" "0"
check "P6: --pred-override writes the GO" "$(pj_go_files "$PJ3")" "1"
check "P6: --pred-override writes one override row for the pair" "$(pj_files "$PJ3" 'override-77-*')" "1"
check "P6: --pred-override writes no go-refused row" "$(pj_files "$PJ3" 'go-refused-77-*')" "0"
contains "P6: the override row carries the typed reason" "$(cat "$PJ3/$VSCOPE"/deps/override-77-* 2>/dev/null)" '"why": "wrong link"'

PJ4="$GO_TMP/pj4"; mkdir -p "$PJ4/$VSCOPE"; : > "$PJ4/$VSCOPE/deps"; pj_open
rc=0; out="$(pj_go "$PJ4" --pred-override "wrong link" --contract yes 77 "$SHA")" || rc=$?
check "P6: an unwritable record refuses the override -> exit 12" "$rc" "12"
check "P6: an unwritable record: no GO file" "$(pj_go_files "$PJ4")" "0"
rc=0; out="$(pj_go "$PJ4" --no-deliver --contract yes 77 "$SHA")" || rc=$?
check "P6: an unwritable record without the override still exits 12" "$rc" "12"

rc=0; out="$(pj_go "$PJ1" --pred-override "r" --no-deliver --contract yes 77 "$SHA")" || rc=$?
check "P6: --pred-override with --no-deliver is a usage error" "$rc" "2"
rc=0; out="$(pj_go "$PJ1" --pred-override --contract yes 77 "$SHA")" || rc=$?
check "P6: --pred-override needs its reason" "$rc" "2"

PJ5="$GO_TMP/pj5"; mkdir -p "$PJ5"; pj_open
rc=0; out="$(PJ_FIX="$PJ_FIX" CHAIN_PLAN_JIRA_CMD="$GO_TMP/bin/jira-pred" GO_DEPS_CMD="$GO_TMP/bin/deps-fail" HANDOVER_DIR="$PJ5" bash "$SCRIPT" --no-deliver --contract yes 77 "$SHA" 2>&1)" || rc=$?
check "P6 I8: the recorder failing, no override -> still exit 12" "$rc" "12"
check "P6 I8: the recorder failing: no GO file" "$(pj_go_files "$PJ5")" "0"
rc=0; out="$(PJ_FIX="$PJ_FIX" CHAIN_PLAN_JIRA_CMD="$GO_TMP/bin/jira-pred" GO_DEPS_CMD="$GO_TMP/bin/no-such-recorder" HANDOVER_DIR="$PJ5" bash "$SCRIPT" --no-deliver --contract yes 77 "$SHA" 2>&1)" || rc=$?
check "P6 I8: the recorder missing, no override -> still exit 12" "$rc" "12"
check "P6 I8: the recorder missing: no GO file" "$(pj_go_files "$PJ5")" "0"
rc=0; out="$(PJ_FIX="$PJ_FIX" CHAIN_PLAN_JIRA_CMD="$GO_TMP/bin/jira-pred" GO_DEPS_CMD="$GO_TMP/bin/deps-fail" HANDOVER_DIR="$PJ5" bash "$SCRIPT" --pred-override "r" --contract yes 77 "$SHA" 2>&1)" || rc=$?
check "P6 I8: the recorder failing refuses the override too" "$rc" "12"
check "P6 I8: ...and writes no GO file" "$(pj_go_files "$PJ5")" "0"

# shellcheck disable=SC2016  # the $ names are literal text of the fake jira CLI
printf '#!/usr/bin/env bash\ngit rev-parse --show-toplevel >> "$PJ_CWD" 2>/dev/null || echo none >> "$PJ_CWD"\n[ "$1" = links ]\n' > "$GO_TMP/bin/jira-cwd"; chmod +x "$GO_TMP/bin/jira-cwd"
PJ9="$GO_TMP/pj9"; mkdir -p "$PJ9" "$GO_TMP/elsewhere"
rc=0; out="$(cd "$GO_TMP/elsewhere" && PJ_CWD="$GO_TMP/pj-cwd" CHAIN_PLAN_JIRA_CMD="$GO_TMP/bin/jira-cwd" HANDOVER_DIR="$PJ9" bash "$SCRIPT" --no-deliver --contract yes 77 "$SHA" 2>&1)" || rc=$?
check "P6: from another directory the predecessor read still runs in the gated checkout" "$rc|$(sort -u "$GO_TMP/pj-cwd" 2>/dev/null)" "0|$(cd "$READY_REPO" && pwd -P)"
check "P6: the seam registry names every seam of the predecessor check" \
  "$(jq -r '."scripts/handover/chief-kit/go.sh".seam_env_vars | [index("GO_PRED_CHECK"), index("GO_DEPS_CMD"), index("CHAIN_PLAN_JIRA_CMD")] | map(. != null) | join(",")' "$HERE/../../chokepoints.json")" "true,true,true"

PJ6="$GO_TMP/pj6"; mkdir -p "$PJ6"
rc=0; out="$(CHAIN_PLAN_JIRA_CMD="$GO_TMP/bin/jira-down" HANDOVER_DIR="$PJ6" bash "$SCRIPT" --no-deliver --contract yes 77 "$SHA" 2>&1)" || rc=$?
check "P6 jira down: exit 12" "$rc" "12"
contains "P6 jira down: the pair says the links are unreadable" "$out" "REFUSE-PAIR ${KP}-1 - unreadable"
check "P6 jira down: one go-refused row" "$(pj_files "$PJ6" 'go-refused-77-*')" "1"
contains "P6 jira down: its on is -" "$(cat "$PJ6/$VSCOPE"/deps/go-refused-77-* 2>/dev/null)" '"on": "-"'
rc=0; out="$(CHAIN_PLAN_JIRA_CMD="$GO_TMP/bin/jira-down" HANDOVER_DIR="$PJ6" bash "$SCRIPT" --pred-override "jira is down" --contract yes 77 "$SHA" 2>&1)" || rc=$?
check "P6 jira down: the override then writes the GO" "$rc" "0"
check "P6 jira down: and the GO file exists" "$(pj_go_files "$PJ6")" "1"

PJ7="$GO_TMP/pj7"; mkdir -p "$PJ7"; pj_open
rc=0; out="$(pj_go "$PJ7" --fix-main-red 37964772913 97 "$SHA")" || rc=$?
check "P6 control: a --fix-main-red GO is not checked" "$rc" "0"
rc=0; out="$(PJ_FIX="$PJ_FIX" CHAIN_PLAN_JIRA_CMD="$GO_TMP/bin/jira-pred" a23 --repo acme/widget --trust-reviewed W1 88 "$SHA" 2>&1)" || rc=$?
check "P6 control: a --repo GO is not checked" "$rc" "0"
rm -f "$ROOT23/.locks/go/88.$SHA"

PJ8="$GO_TMP/pj8"; mkdir -p "$PJ8"; rm -f "$PJ_FIX"/*.txt
pj_link "${KP}-5" > "$PJ_FIX/links-${KP}-1.txt"
printf '%s\tTask\tDone\tthe blocker\n' "${KP}-5" > "$PJ_FIX/get-${KP}-5.txt"
rc=0; out="$(pj_go "$PJ8" --no-deliver --contract yes 77 "$SHA")" || rc=$?
check "P6 control: every predecessor done -> exit 0" "$rc" "0"
check "P6 control: every predecessor done: no row recorded" "$(pj_files "$PJ8" '*')" "0"
rc=0; out="$(GO_PRED_CHECK="$GO_TMP/bin/no-such-checker" HANDOVER_DIR="$PJ8" bash "$SCRIPT" --no-deliver --contract yes 77 "$SHA" 2>&1)" || rc=$?
check "P6 checker missing: exit 12" "$rc" "12"
contains "P6 checker missing: the synthesised pair is printed" "$out" "REFUSE-PAIR - - unreadable"

BR_BIN="$GO_TMP/br-bin"; mkdir -p "$BR_BIN"
export BR_LOG="$GO_TMP/br-read.log" BR_NEXT="$GO_TMP/ready-bin/gh"
cat > "$BR_BIN/gh" <<'STUB'
#!/usr/bin/env bash
if [ -n "${BR_LATE_ON:-}" ]; then
    case "$*" in *"$BR_LATE_ON"*) cp -R "$BR_LATE/." "$BR_LATE_TO/" ;; esac
fi
case "$*" in
    "pr view "*"--json headRefName,isCrossRepository")
        pwd -P >> "$BR_LOG"
        [ "${BR_FAIL:-0}" != 1 ] || exit 1
        printf '{"headRefName":"feat/refused","isCrossRepository":%s}\n' "${BR_CROSS:-false}"
        exit 0 ;;
esac
PATH=${PATH//"${0%/*}:"/} exec "$BR_NEXT" "$@"
STUB
chmod +x "$BR_BIN/gh"
br_commit() { git -C "$READY_REPO" -c user.name=t -c user.email=t@example.com commit-tree -p "$1" -m "feat(x): [$KP-1] br $2" "$(git -C "$READY_REPO" rev-parse "$SHA^{tree}")"; }
BR_X=$(git -C "$READY_REPO" rev-parse "$SHA^") || exit 1
BR_Z=$(br_commit "$BR_X" z) || exit 1
BR_H=$(br_commit "$BR_Z" h) || exit 1
ready_pass_ledger "$READY_REPO" "$BR_H"
br_rec() {
  local f="$1/$VSCOPE/verdicts/$2/judge.md"
  mkdir -p "${f%/*}"
  # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
  printf '# VERDICT %s - judge\n\n## Verdict\n\n**%s** for head `%s`.\n\n%s\nmodel: claude-opus-5-5\neffort: high\n\nreason\n' "$2" "$3" "$4" "$5" > "$f"
  vsign "$2" "$f"
}
br_go() {
  : > "$BR_LOG"
  rc=0; out=$(cd "$GO_TMP" && PATH="$BR_BIN:$PATH" READY_STUB_HEAD="$2" HANDOVER_DIR="$1" bash "$SCRIPT" --no-deliver --contract yes 77 "$2" 2>&1) || rc=$?
}
br_files() { find "$1/.locks/go" -type f -name '77.*' 2>/dev/null | wc -l | tr -d ' '; }
br_root() { local r="$GO_TMP/br-$1"; mkdir -p "$r/$VSCOPE/verdicts"; printf '%s\n' "$r"; }

R=$(br_root none); br_go "$R" "$BR_H"
check "13878: no branch record -> exit 0" "$rc" "0"
check "13878: no branch record -> the head branch is not read" "$(cat "$BR_LOG")" ""

for at in "present:$BR_H" "earlier:$BR_X"; do
  R=$(br_root "${at%%:*}"); br_rec "$R" brn NO-GO "${at#*:}" "branch: feat/refused"; br_go "$R" "$BR_H"
  check "13878: a branch NO-GO at the ${at%%:*} head -> exit 10" "$rc" "10"
  check "13878: ${at%%:*}: no GO file" "$(br_files "$R")" "0"
  contains "13878: ${at%%:*}: the record is named" "$out" "verdict brn holds a NO-GO"
  contains "13878: ${at%%:*}: binding is named" "$out" "--bind --pr 77"
  contains "13878: ${at%%:*}: a new judge is named" "$out" "a new judge"
  check "13878: ${at%%:*}: the branch is read in the gated checkout" "$(cat "$BR_LOG")" "$(cd "$READY_REPO" && pwd -P)"
done

R=$(br_root other); br_rec "$R" bro NO-GO "$BR_H" "branch: feat/else"; br_go "$R" "$BR_H"
check "13878: another branch's NO-GO -> exit 0" "$rc" "0"
R=$(br_root broken); br_rec "$R" brb NO-GO "$BR_H" "branch: feat/else"
sed -i.bak 's/^\*\*NO-GO\*\*.*/not a verdict line/' "$R/$VSCOPE/verdicts/brb/judge.md"; rm -f "$R/$VSCOPE/verdicts/brb/judge.md.bak"
br_go "$R" "$BR_H"
check "13878: another branch's broken record -> exit 0" "$rc" "0"
R=$(br_root cross); br_rec "$R" brc NO-GO "$BR_H" "branch: feat/refused"; BR_CROSS=true br_go "$R" "$BR_H"
check "13878: a cross repository PR takes no refusal of a same-named branch -> exit 0" "$rc" "0"

R=$(br_root noread); br_rec "$R" brr NO-GO "$BR_H" "branch: feat/refused"; BR_FAIL=1 br_go "$R" "$BR_H"
check "13878: the head branch is not read -> exit 11" "$rc" "11"
check "13878: not read: no GO file" "$(br_files "$R")" "0"
R=$(br_root badmac); br_rec "$R" brm NO-GO "$BR_H" "branch: feat/refused"
sed -i.bak 's/^reason$/changed/' "$R/$VSCOPE/verdicts/brm/judge.md"; rm -f "$R/$VSCOPE/verdicts/brm/judge.md.bak"
br_go "$R" "$BR_H"
check "13878: a record of the branch with a bad signature -> exit 10" "$rc" "10"
contains "13878: bad signature: the branch is named" "$out" "a record of branch feat/refused"
check "13878: bad signature: no GO file" "$(br_files "$R")" "0"
R=$(br_root damaged); br_rec "$R" brd NO-GO "$BR_H" "branch: feat/refused"
printf '\0\n' >> "$R/$VSCOPE/verdicts/brd/judge.md"
br_go "$R" "$BR_H"
check "14527: a record of the branch holding a NUL byte -> exit 10" "$rc" "10"
contains "14527: damaged: the branch is named" "$out" "a record of branch feat/refused"
check "14527: damaged: no GO file" "$(br_files "$R")" "0"
R=$(br_root linked); br_rec "$R" brl NO-GO "$BR_H" "branch: feat/refused"
mv "$R/$VSCOPE/verdicts" "$R/real-verdicts" && ln -s "$R/real-verdicts" "$R/$VSCOPE/verdicts"
br_go "$R" "$BR_H"
check "13878: a linked verdict folder -> exit 10" "$rc" "10"
contains "13878: linked: the listing is named" "$out" "cannot be listed"
check "13878: linked: no GO file" "$(br_files "$R")" "0"

R=$(br_root later); br_rec "$R" brn NO-GO "$BR_X" "branch: feat/refused"; br_go "$R" "$BR_H"
check "13878: earlier-head refusal before a later judge GO -> exit 10" "$rc" "10"
VPR=77 verdict "$R" brz "**GO** for head \`$BR_Z\`." judge; br_go "$R" "$BR_H"
check "13878: a judge GO of the PR at a later head clears it -> exit 0" "$rc" "0"
R=$(br_root atpresent); br_rec "$R" brn NO-GO "$BR_X" "branch: feat/refused"
VPR=77 verdict "$R" brz "**GO** for head \`$BR_H\`." judge; br_go "$R" "$BR_H"
check "13878: a judge GO of the PR at the present head clears it -> exit 0" "$rc" "0"
R=$(br_root bound); br_rec "$R" brn NO-GO "$BR_X" "branch: feat/refused"
br_rec "$R" bry GO "$BR_H" "branch: feat/refused"; br_go "$R" "$BR_H"
check "13878: a branch GO that is not bound does not clear it -> exit 10" "$rc" "10"
contains "13878: unbound: binding is named" "$out" "--bind --pr 77"
br_rec "$R" bry2 GO "$BR_H" "pr: 77"$'\n'"bound-from: bry/judge.md"; br_go "$R" "$BR_H"
check "13878: a bound GO at the present head clears it -> exit 0" "$rc" "0"

cat > "$GO_TMP/br-late-pred.sh" <<'STUB'
cp -R "$BR_LATE/." "$BR_LATE_TO/"
STUB
for at in "read|headRefName,isCrossRepository|" "predecessor||$GO_TMP/br-late-pred.sh"; do
  IFS='|' read -r during on pred <<< "$at"
  R=$(br_root "late-$during"); br_rec "$R" bro NO-GO "$BR_H" "branch: feat/else"
  br_rec "$R-new" brw NO-GO "$BR_H" "branch: feat/refused"
  BR_LATE="$R-new/$VSCOPE/verdicts" BR_LATE_TO="$R/$VSCOPE/verdicts" BR_LATE_ON="$on" GO_PRED_CHECK="$pred" br_go "$R" "$BR_H"
  check "13878: a branch NO-GO written during the $during check -> exit 10" "$rc" "10"
  check "13878: written during the $during check: no GO file" "$(br_files "$R")" "0"
  contains "13878: written during the $during check: the record is named" "$out" "verdict brw holds a NO-GO"
done

mkdir -p "$GO_TMP/br-grep-bin"
cat > "$GO_TMP/br-grep-bin/grep" <<'STUB'
#!/usr/bin/env bash
PATH=${PATH//"${0%/*}:"/}
if [ "$1" = -rqs ]; then
    rc=0; grep "$@" || rc=$?
    cp -R "$BR_FIRST/." "$BR_LATE_TO/"
    exit "$rc"
fi
exec grep "$@"
STUB
chmod +x "$GO_TMP/br-grep-bin/grep"
R=$(br_root late-first); br_rec "$R-first" bro NO-GO "$BR_H" "branch: feat/else"
br_rec "$R-new" brw NO-GO "$BR_H" "branch: feat/refused"
PATH="$GO_TMP/br-grep-bin:$PATH" BR_FIRST="$R-first/$VSCOPE/verdicts" BR_LATE="$R-new/$VSCOPE/verdicts" BR_LATE_TO="$R/$VSCOPE/verdicts" BR_LATE_ON="headRefName,isCrossRepository" br_go "$R" "$BR_H"
check "13878: the first record appears after the probe, the NO-GO during the head read -> exit 10" "$rc" "10"
check "13878: first record late: no GO file" "$(br_files "$R")" "0"

R13=$(ready_pass_proof "$READY_REPO" "$SHA" refactor) || { echo "FAIL: ready_pass_proof" >&2; exit 1; }
F13=$(ready_pass_proof "$READY_REPO" "$SHA" fix) || { echo "FAIL: ready_pass_proof" >&2; exit 1; }
ready_pass_ledger "$READY_REPO" "$R13" "$F13"
PR13="$GO_TMP/pr13"; mkdir -p "$PR13"
r13_go() { local head="$1"; shift; READY_STUB_HEAD="$head" HANDOVER_DIR="$PR13" bash "$SCRIPT" --no-deliver --contract yes "$@" 77 "$head" 2>&1; }
rc=0; out="$(r13_go "$R13")" || rc=$?
check "13383 a plain go.sh for a new refactoring script exits 8" "$rc" "8"
contains "13383 ...and says why" "$out" "REFACTOR-PROOF: no"
check "13383 ...and writes no GO" "$(test -e "$PR13/.locks/go/77.$R13" && echo yes || echo no)" "no"
rc=0; out="$(r13_go "$F13")" || rc=$?
check "13383 control: a fix proof script takes a plain GO" "$rc" "0"
VPR=77
verdict "$PR13" r13 "**GO** for head \`$R13\`."
rc=0; out="$(r13_go "$R13" --trust-reviewed r13)" || rc=$?
check "13383 --trust-reviewed with a judge's GO at the head writes the GO" "$rc" "0"
T13=$(ready_pass_commit "$READY_REPO" "$(git -C "$READY_REPO" rev-parse refs/remotes/origin/main)" scripts/ci/ci-trust-paths.txt '^scripts/ci/') || { echo "FAIL: ready_pass_commit" >&2; exit 1; }
git -C "$READY_REPO" push -q origin "$T13:refs/heads/main" || { echo "FAIL: push T13" >&2; exit 1; }
git -C "$READY_REPO" update-ref refs/remotes/origin/main "$T13"
D13=$(ready_pass_commit "$READY_REPO" "$R13" scripts/ci/ci-trust-paths.txt '^scripts/ci/') || { echo "FAIL: ready_pass_commit" >&2; exit 1; }
D13=$(git -C "$READY_REPO" -c user.name=t -c user.email=t@example.com commit-tree -p "$R13" -p "$T13" -m "merge main" "$D13^{tree}") || { echo "FAIL: commit-tree D13" >&2; exit 1; }
ready_pass_ledger "$READY_REPO" "$D13"
NOOP13="$PR13/$VSCOPE/verdicts/r13/delta-noop-$D13.md"
awk -v old="$R13" -v new="$D13" -v mc="$T13" '/^mac: / { next } { gsub(old, new); print } /^pr: 77$/ { print "delta: no-op\ndelta-judged: " old "\ndelta-class: none\ndelta-main: " mc }' "$PR13/$VSCOPE/verdicts/r13/$KP-1-judge-r13.md" > "$NOOP13"
vsign r13 "$NOOP13"
rc=0; out="$(r13_go "$D13" --trust-reviewed r13)" || rc=$?
check "13383 --trust-reviewed with only a no-op record at this head is refused" "$rc" "10"
contains "13383 ...because a judge must rule on this version" "$out" "a judge must rule on this very version"
VPR=

echo "---"
if [ "$fails" -eq 0 ]; then
  echo "PASS - test-go.sh"
  exit 0
else
  echo "FAIL - test-go.sh ($fails failure(s))"
  exit 1
fi
