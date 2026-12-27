#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2034,SC2153,SC2154  # A && B || C is intentional in check()/contains(); GO_TMP, fails, check, SHA ... come from testlib-go.sh
# scripts/handover/chief-kit/test-go-refusals.sh - go.sh exit 13: a hold, a judge still running, --contract against the PR text.
# Promise: go.sh writes no merge GO while a hold stands, while a judge sent out for the head has no verdict, or when --contract contradicts the PR text.
# Platform guard: POSIX bash 3.2+.
KP=ACME
set -uo pipefail

# shellcheck source=scripts/handover/chief-kit/testlib-go.sh
# shellcheck disable=SC1091
. "$(dirname "$0")/testlib-go.sh"
unset HIMMEL_BUS_NAME

R="$GO_TMP/ref-root"
SC="$R/$VSCOPE"
REG="$HOME/.himmel/state/cp/chief-target.json"
DOC="$GO_TMP/chief.md"
fresh() { rm -rf "$R" "$HOME/.himmel"; mkdir -p "$SC" "${REG%/*}"; }
run() {
  rc=0
  err=$(cd "$READY_REPO" && HANDOVER_DIR="$R" bash "$SCRIPT" --no-deliver "$@" 77 "$SHA" 2>&1 >/dev/null) || rc=$?
  got="$rc:$([ -e "$R/.locks/go/77.$SHA" ] && echo go || echo none)"
}
refused() { check "$1: exit 13, no GO" "$got" "13:none"; contains "$1: the reason" "$err" "$2"; }
written() { check "$1: the GO is written" "$got" "0:go"; }
says_not() { case "$2" in *"$3"*) check "$1" "says: $3" "" ;; *) check "$1" ok ok ;; esac; }
doc() { printf '# chief\n\n## Live state\n%s\n\n## Results\n- merge-hold: all\n' "$1" > "${2:-$DOC}"; }
reg() { printf '{"v":1,"chiefs":{%s},"epochs":{}}\n' "$1" > "$REG"; }
entry() { printf '"%s":{"mode":"%s","nwo":"%s","registered_epoch":%s,"doc":%s,"primary":%s,"state":"%s"}' "$1" "$2" "$3" "$4" "$5" "${6:-true}" "${7:-active}"; }
marker() {
  mkdir -p "$SC/judge-pending"
  printf 'qid: %s\npr: 77\nhead: %s\ndispatched-at: 2026-12-01T10:00:00Z\ndispatched-epoch: 1796119200\n%s' "$1" "${MHEAD:-$SHA}" "${2-spec: /x/spec-$1.json
}" > "$SC/judge-pending/77.${MHEAD:-$SHA}.$1"
}
ASK='## Ticket coverage\n- ask: done\n'
COV="$ASK\n"
RED='RED then GREEN: the new row failed before the change\n'
LEFT="${COV}Remaining: slice 2\n\n$RED"
NOTE='go: note - no chief document is named or registered'

echo "-- contract"
fresh; run --contract yes; written "C0 a clean text and yes"
fresh; READY_STUB_BODY="${COV}completes-ticket: yes\n\n$RED" run --contract yes; written "C1 the text says yes too"
fresh; READY_STUB_BODY="${COV}completes-ticket: no\n\n$RED" run --contract yes
refused "C2 yes, the text says no and names nothing left" "says completes-ticket: no and names nothing that is left. Correct the PR text"
for v in yes no; do
  fresh; READY_STUB_BODY="${COV}completes-ticket: yes\ncompletes-ticket: no\n\nRemaining: slice 2\n\n$RED" run --contract "$v"
  refused "C3 $v, the text says both" "the PR text says both completes-ticket: yes and completes-ticket: no"
done
fresh; READY_STUB_BODY="${COV}\`\`\`\ncompletes-ticket: no\n\`\`\`\n\n$RED" run --contract yes
written "C4 a no inside a code fence is no answer"
fresh; READY_STUB_BODY="$LEFT" run --contract yes
refused "C5 yes, the text leaves work" "the PR text leaves work on $KP-1 (remaining slice 2). Run go.sh with --contract no"
READY_STUB_BODY="$LEFT" run --contract no; written "C5b ...and the way out it names works"
fresh; READY_STUB_BODY="${COV}completes-ticket: no\n\nRemaining: slice 2\n\n$RED" run --contract yes
refused "C6 yes, the text says no and leaves work" "says completes-ticket: no and leaves work on $KP-1 (remaining slice 2). Run go.sh with --contract no"
READY_STUB_BODY="${COV}completes-ticket: no\n\nRemaining: slice 2\n\n$RED" run --contract no
written "C6b ...and the way out it names works"
DUE=$(python3 -c 'import datetime as d; print((d.datetime.now(d.timezone.utc) + d.timedelta(days=5)).date())')
OWED="$ASK- sign the spec: owed → chief by $DUE\n\n$RED"
fresh; READY_STUB_BODY="$OWED" run --contract yes
refused "C7 the text owes a step" "leaves work on $KP-1 (owed chief $DUE sign the spec: owed → chief by $DUE). Run go.sh with --contract no"
READY_STUB_BODY="$OWED" run --contract no; written "C7b ...and the way out it names works"
for x in "" "\nRemaining: slice 2\n"; do
  OWED="$ASK- write the tests: owed → chief by $DUE\n$x\n$RED"
  fresh; READY_STUB_BODY="$OWED" run --contract yes
  refused "C7c a step the chief cannot owe${x:+, beside a Remaining: line}" "The chief cannot owe this step: write the tests: owed → chief by $DUE. Make it owed → proof or a Remaining: line, then run go.sh with --contract no"
  READY_STUB_BODY="$OWED" run --contract no; check "C7d ...and with that step --contract no is refused" "$got" "4:none"
done
READY_STUB_BODY="${COV}Remaining: write the tests\n\n$RED" run --contract no; written "C7e ...and with the step as a Remaining: line it works"
fresh; READY_STUB_TEXT="## Ticket coverage\n- ask: done\n- rest: deferred → $KP-9\n\n$RED" run --contract yes
written "C8 the rest is handed to another ticket"
fresh; READY_STUB_TEXT_FAIL=1 run --contract yes
refused "C9 GitHub does not give the text" "the PR text cannot be read from GitHub"
says_not "C9 ...and no hold is claimed" "$err" "on hold"
cat > "$GO_TMP/bin/python3" <<STUB
#!/usr/bin/env bash
case "\$*" in *pr_remainder.py*) exit 3 ;; esac
exec "$(command -v python3)" "\$@"
STUB
chmod +x "$GO_TMP/bin/python3"
fresh; run --contract yes
refused "C10 the remainder reader gives no answer" "pr_remainder.py gave no answer"
rm -f "$GO_TMP/bin/python3"
Y="${COV}completes-ticket: yes\n\nRemaining: slice 2\n\n$RED"
fresh; READY_STUB_BODY="$Y" run --contract no
refused "C11 no, the text says yes" "--contract no, but the PR text says completes-ticket: yes. Correct the PR text"
fresh; READY_STUB_BODY="$Y" run --contract yes
refused "C12 yes, the text says yes and leaves work" "says completes-ticket: yes and leaves work on $KP-1"
# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/fixture-tempdir.sh"
NP="$GO_TMP/np"
if fixture_nonprimary_tree "$HERE/../../.." "$NP"; then
  printf '#!/usr/bin/env bash\necho "REFACTOR-PROOF: no"\n' > "$NP/scripts/handover/chief-kit/ready-check.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$NP/scripts/handover/chief-kit/cr-disposition.sh"
  rm -f "$NP/scripts/lib/ticket-status.sh"
  fresh; SCRIPT="$NP/scripts/handover/chief-kit/go.sh" run --contract yes
  refused "C13 the key reader cannot be loaded" "ticket-status.sh cannot be loaded"
  says_not "C13 ...and the title is not blamed" "$err" "carries no [KEY]"
else
  check "C13 the copied tree" failed made
fi

echo "-- hold"
fresh; READY_STUB_LABELS="ux, held" run --contract yes; refused "H1 a hold label" "on hold: $KP-1 carries the label held"
fresh; READY_STUB_LABELS="ux, core" run --contract yes; written "H1b other labels"
fresh; READY_STUB_JIRA_DOWN=1 run --contract yes; refused "H2 Jira does not answer" "the holds cannot be checked: cannot read $KP-1 from Jira"
contains "H2 ...and names the way out for a word that is no ticket" "$err" "change the title first"
says_not "H2 ...and no hold is claimed" "$err" "on hold"
fresh; READY_STUB_BODY="$LEFT" READY_STUB_TITLE_FAIL=1 run --contract no
refused "H3 GitHub does not give the title" "cannot read PR 77's title from GitHub"
says_not "H3 ...and no hold is claimed" "$err" "on hold"
says_not "H3 ...and no missing key is claimed" "$err" "no ticket key"
fresh; READY_STUB_BODY="$LEFT" READY_STUB_HOLD_TITLE='fix: no key' run --contract no
refused "H3b a title that was read and has no key" "title carries no ticket key"
says_not "H3b ...and no failed read is claimed" "$err" "cannot read PR"
for x in 77 '#77' "$KP-1" all; do
  doc "- merge-hold: 3, $x"
  fresh; run --doc "$DOC" --contract yes; refused "H4 merge-hold: $x in --doc" "on hold: the chief doc's Live state holds"
  contains "H4 ...and names the document" "$err" "in $DOC."
done
doc '- merge-hold: 3, ACME-8'; fresh; run --doc "$DOC" --contract yes; written "H4b holds on other PRs"
says_not "H4b ...and no note about a missing document" "$err" "go: note"
fresh; run --doc "$GO_TMP/none.md" --contract yes; refused "H5 --doc is missing" "is not a regular file"
fresh; run --doc "" --contract yes; refused "H5b --doc without a path" "--doc was given without a path"
fresh; doc '- merge-hold: 77' "$SC/chief-b.md"; HIMMEL_BUS_NAME=chief-b run --contract yes
refused "H6 the doc of HIMMEL_BUS_NAME" "holds PR 77"
fresh; ln -s "$GO_TMP/none.md" "$SC/chief-b.md"; HIMMEL_BUS_NAME=chief-b run --contract yes
refused "H6b that doc is a dangling link" "is not a regular file"
doc '- merge-hold: 77'; CLEAN="$GO_TMP/clean.md"; doc '- none' "$CLEAN"
fresh; reg "$(entry a t3 O/R 5 "\"$DOC\"")"; run --contract yes; refused "H7 the registered chief's doc" "holds PR 77"
fresh; reg "$(entry a t3 o/r 5 null),$(entry b t3 o/r 4 "\"$DOC\"" false)"; run --contract yes
refused "H7b the primary has no doc, another live chief has" "holds PR 77"
fresh; reg "$(entry a t3 o/r 5 null),$(entry b native-waiter o/r 4 "\"$DOC\"" false pending)"; run --contract yes
refused "H7c the same with a native-waiter" "holds PR 77"
fresh; reg "$(entry a t3 o/r 5 null),$(entry b t3 o/r 4 "\"$CLEAN\"" false)"; run --contract yes
written "H7d the other chief's doc holds nothing"
contains "H7d ...and the output names it" "$err" "go: note - the primary chief has no document, so the merge-hold: lines were read from $CLEAN of chief b"
fresh; reg "$(entry a t3 o/r 4 "\"$DOC\""),$(entry b t3 o/r 9 "\"$CLEAN\"" false)"; run --contract yes
refused "H7e the primary's doc goes before a newer one" "holds PR 77"
fresh; reg "$(entry a t3 o/other 5 "\"$DOC\"")"; run --contract yes; written "H7f another repo's chief"
contains "H7f ...and the note says so" "$err" "$NOTE"
E1=$(entry a t3 o/r 5 null)
W1=$(printf '{"v":1,"chiefs":{%s}}' "$E1")
{
  printf '\nnull\n{}\n{"v":2,"chiefs":{}}\n%s\n{"v":1,"chiefs":[]}\n' "${W1%\}\}}"
  printf '{"v":1,"chiefs":{}}{"v":1,"chiefs":{}}\n{"v":1,"chiefs":{"a":null}}\n'
  for x in '"doc":null="doc":7' '"doc":null,=' '"mode":"t3"="mode":"x"' '"nwo":"o/r"="nwo":null'; do
    old=${x%%=*} new=${x#*=}
    printf '%s\n' "${W1/"$old"/$new}"
  done
} > "$GO_TMP/bad-registers"
i=0
while IFS= read -r bad; do
  i=$((i + 1))
  fresh; printf '%s' "$bad" > "$REG"; run --contract yes
  refused "H8.$i a register that is not whole and valid: ${bad:-(empty)}" "is not whole or not valid"
done < "$GO_TMP/bad-registers"
check "H8 every bad register was tried" "$i" "12"
run --doc "$CLEAN" --contract yes; written "H8b ...and the way out it names works"
fresh; ln -s "$GO_TMP/none.json" "$REG"; run --contract yes; refused "H8c the register is a dangling link" "is not whole or not valid"
fresh; chmod 000 "${REG%/*}"; run --contract yes; chmod 700 "${REG%/*}"
refused "H8d the register's folder cannot be entered" "a folder above it cannot be entered"
fresh; reg ''; run --contract yes; written "H9 a valid register with no chief"
contains "H9 ...and the note says so" "$err" "$NOTE"
fresh; run --contract yes; written "H9b no register at all"
contains "H9b ...and the note says so" "$err" "$NOTE"
doc '- merge-hold: 77'; run --doc "$DOC" --contract yes
check "H9d a second run with --doc finds a hold: exit 13, and the first GO file still stands" "$got" "13:go"
fresh; CHAIN_PLAN_JIRA_CMD="$GO_TMP/bin/none" run --contract yes; check "H9c a later refusal" "$got" "12:none"
says_not "H9c ...comes without the note" "$err" "$NOTE"
contains "H9c ...and is the first go: line" "$(grep -m1 '^go: ' <<< "$err")" "go: refusing"

echo "-- Dependabot"
dep() { READY_STUB_DEPENDABOT=1 READY_STUB_TRUST_FILE=package.json READY_STUB_PRED_KEYLESS=1 READY_STUB_TITLE='chore(deps): bump x from 1 to 2' run "$@"; }
fresh; READY_STUB_JIRA_DOWN=1 dep --doc "$CLEAN" --contract yes; written "D1 a dependency-only PR without a key"
for x in 77 all; do doc "- merge-hold: $x"; fresh; dep --doc "$DOC" --contract yes; refused "D2 the same with merge-hold: $x" "on hold: the chief doc's Live state holds"; done
fresh; READY_STUB_TITLE='chore(deps): bump x from 1 to 2' run --doc "$CLEAN" --contract yes
check "D3 the same title on another PR: ready-check refuses" "$got" "4:none"
contains "D3 ...for the missing key" "$err" "no ticket key in the title"

echo "-- running judge"
JS="$GO_TMP/sp ec/spec-qa.json"; mkdir -p "${JS%/*}"; echo '{}' > "$JS"
fresh; marker qa "spec: $JS
"; run --contract yes; refused "J1 a judge with no verdict" "judge qa was sent out for this head at 2026-12-01T10:00:00Z"
CMD=$(sed -n 's/^    \(python3 .*\)$/\1/p' <<< "$err")
contains "J1 ...the printed command runs as it stands, up to the check of its spec" "$(bash -c "$CMD" 2>&1)" "gen-judge-brief: spec missing: qid"
VPR=77 VWRITTEN=2026-12-01T10:05:00Z verdict "$R" qa "**GO** for head \`$SHA\`."
run --contract yes; written "J2 the judge answered"
fresh; marker qa; run --contract yes; refused "J1b its spec is gone" "its spec /x/spec-qa.json is gone, so that needs a new spec with the qid qa"
fresh; marker qa; VPR=77 VWRITTEN=2026-12-01T10:05:00Z verdict "$R" qb "**GO** for head \`$SHA\`."
run --contract yes; refused "J3 another judge's GO does not answer it" "judge qa was sent out"
fresh; marker qa ''; run --contract yes; refused "J4 a broken marker" "whether a judge is still running is unknown"
contains "J4 ...with its full path and who removes it" "$err" "$SC/judge-pending/77.$SHA.qa does not parse or disagrees with its name. The chief reads that file and removes it by hand"
rm "$SC/judge-pending/77.$SHA.qa"; run --contract yes; written "J4b ...and that way out works"
fresh; marker qa; mv "$SC/judge-pending/77.$SHA.qa" "$SC/judge-pending/77.$SHA.qz"; run --contract yes
refused "J4c a misnamed marker" "$SC/judge-pending/77.$SHA.qz does not parse or disagrees with its name"
fresh; marker qa; mv "$SC/judge-pending/77.$SHA.qa" "$SC/judge-pending/78.$SHA.qa"; run --contract yes
written "J5 a judge of another PR"
OLD=$(printf 'a%.0s' {1..40})
fresh; MHEAD=$OLD marker qa; run --contract yes; refused "J6 a judge at another head" "judge qa has no verdict yet for head ${OLD:0:8}. Wait for its verdict, or get a judge's GO at this head"
VPR=77 VWRITTEN=2026-12-01T10:05:00Z verdict "$R" qb "**GO** for head \`$SHA\`."
run --contract yes; written "J6b ...and a judge's GO at this head clears it"
fresh; MHEAD=$OLD marker qa ''; run --contract yes; refused "J6c a broken marker at another head" "whether a judge is still running is unknown"

echo "-- order and scope"
fresh; marker qa; READY_STUB_LABELS=held READY_STUB_BODY="$LEFT" run --contract yes
refused "O1 all three: the contract speaks first" "leaves work on"
fresh; marker qa; READY_STUB_LABELS=held run --contract yes; refused "O2 hold and judge: the hold speaks" "on hold:"
fresh; READY_STUB_LABELS=held CHAIN_PLAN_JIRA_CMD="$GO_TMP/bin/none" run --contract yes; refused "O3 a hold speaks before a predecessor" "on hold:"
fresh; marker qa; rc=0
READY_STUB_LABELS=held HANDOVER_DIR="$R" bash "$SCRIPT" --fix-main-red 37964772913 77 "$SHA" >/dev/null 2>&1 || rc=$?
check "O4 a fix-main-red GO is not checked" "$rc" "0"

echo "---"
if [ "$fails" -eq 0 ]; then
  echo "PASS - test-go-refusals.sh"
  exit 0
else
  echo "FAIL - test-go-refusals.sh ($fails failure(s))"
  exit 1
fi
