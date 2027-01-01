#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2034,SC2153,SC2154  # A && B || C is intentional in check()/contains(); GO_TMP, fails, check ... come from testlib-go.sh
# scripts/handover/chief-kit/test-read-version.sh - a judge's GO counts for the head it read, and beyond it only over a clean merge of main.
# Promise: no commit a judge did not read reaches a GO or a merge by a carry record; the one carry is git's own merge of main, byte for byte.
# Platform guard: POSIX bash 3.2+; needs git 2.40+.
KP=HIMMEL
set -uo pipefail

# shellcheck source=scripts/handover/chief-kit/testlib-go.sh
# shellcheck disable=SC1091
. "$(dirname "$0")/testlib-go.sh"

R="$GO_TMP/rv"; RROOT="$GO_TMP/rvroot"; mkdir -p "$RROOT"
rg() { git -C "$R" -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }
rci() { rg add -A && rg commit -qm "$1" && rg rev-parse HEAD; }
git init -q -b main "$R"
PJ=marketplace/plugins/vp/.claude-plugin/plugin.json
pj() { printf '{\n  "name": "vp",\n  "version": "%s",\n  "a": 1\n}' "$1"; }
mkdir -p "$R/scripts/ci" "$R/src" "$R/docs" "$R/${PJ%/*}"
pj 1.0.0 > "$R/$PJ"; echo >> "$R/$PJ"
printf '^scripts/ci/\n' > "$R/scripts/ci/ci-trust-paths.txt"
seq 1 10 > "$R/src/a.sh"
printf '#!/usr/bin/env bash\nset -e\nfalse\n' > "$R/src/test-a.sh"
P=$(rci base)
ready_pass_origin "$R" "$P"
rg checkout -q -b work
printf 'read\n' > "$R/src/work.sh"
pj 1.0.1 > "$R/$PJ"; echo >> "$R/$PJ"
J=$(rci "the read change")
at() { rg checkout -q -B "$1" "$J"; }
main_adds() {
  rg checkout -q -B main "${M:-$P}"; mkdir -p "$R/${1%/*}"; printf '%s\n' "$2" > "$R/$1"; M=$(rci "main: $1")
  rg push -q origin "$M:refs/heads/main"; rg fetch -q origin
}
main_adds docs/m.md m1; M1=$M
at code; for i in 1 2 3 4 5 6 7 8 9 10; do printf 'x%s\n' "$i" >> "$R/src/b.sh"; N_CODE=$(rci "code $i"); done
at test; printf '#!/usr/bin/env bash\nexit 0\n' > "$R/src/test-a.sh"; N_TEST=$(rci "test: exit 0")
at comment; printf '# a remark\n' >> "$R/src/work.sh"; N_COMMENT=$(rci "a comment")
at merge; rg merge -q --no-ff --no-edit "$M1"; N_MERGE=$(rg rev-parse HEAD)
at byte; rg merge -q --no-ff --no-edit "$M1"; printf 'x' >> "$R/docs/m.md"; rg commit -qa --amend --no-edit; N_BYTE=$(rg rev-parse HEAD)
at after; rg merge -q --no-ff --no-edit "$M1"; printf '\n' >> "$R/src/work.sh"; N_AFTER=$(rci "one line after the merge")
main_adds "$PJ" "$(pj 1.0.2)"
at version; rg merge -q --no-ff --no-edit "$M" > /dev/null 2>&1; pj 1.0.3 > "$R/$PJ"; echo >> "$R/$PJ"; N_VERSION=$(rci "version resolved")
main_adds src/work.sh other; M2=$M
at conflict; rg merge -q --no-ff --no-edit "$M2" > /dev/null 2>&1; printf 'read\nother\n' > "$R/src/work.sh"; pj 1.0.3 > "$R/$PJ"; N_CONFLICT=$(rci "resolved")
rg checkout -q --detach "$J"
ready_pass_ledger "$R" "$J" "$N_CODE" "$N_TEST" "$N_COMMENT" "$N_MERGE" "$N_BYTE" "$N_AFTER" "$N_VERSION" "$N_CONFLICT"

V="$RROOT/$VSCOPE/verdicts"
export VPR=93
verdict "$RROOT" J "**GO** for head \`$J\`." "$KP-1-judge-J"
carry() { VEXTRA=$'delta: no-op\ndelta-judged: '"$J"$'\ndelta-class: none\n'"${2:+delta-main: $2$'\n'}" verdict "$RROOT" J "**GO** for head \`$1\`." "delta-noop-$1"; }
go() {
  local r=0
  GO_ERR=$( { cd "$R" && HIMMEL_REPO="$R" READY_STUB_HEAD="$1" HANDOVER_DIR="$RROOT" bash "$SCRIPT" --contract yes --trust-reviewed J 93 "$1"; } 2>&1 >/dev/null) || r=$?
  GO_GOT="$r:$([ -e "$RROOT/.locks/go/93.$1" ] && echo go || echo none)"
  rm -f "$RROOT/.locks/go/93.$1"
}
. "$HERE/../../lib/himmel-tmp.sh"
SC=$(himmel_judge_scratch_root) || { echo "FAIL: no judge scratch root" >&2; exit 1; }
[ -d "$SC" ] || { (umask 077; mkdir -p "${SC%/*}") && mkdir -m 700 "$SC"; } || exit 1
EVD=$(mktemp -d "$SC/test-read-version.XXXXXX") || exit 1
trap 'rm -rf "$GO_TMP" "$EVD"' EXIT
printf 'the delta check\n' > "$EVD/ev.md"
write() {
  WV_RC=0
  WV_OUT=$(cd "$R" && env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_RELAY HIMMEL_REPO="$R" HANDOVER_DIR="$RROOT" HIMMEL_CEILINGS_LEDGER="$GO_TMP/none.tsv" \
    bash "$HERE/../write-verdict.sh" J GO "$1" --pr 93 --evidence-file "${2:-$EVD/ev.md}" --delta-noop "$J" --model claude-opus-5-5 --effort high 2>&1) || WV_RC=$?
}

refused() {
  write "$2"
  check "$1: the writer signs no carry record" "$WV_RC:$([ -e "$V/J/delta-noop-$2.md" ] && echo record || echo none)" "2:none"
  contains "$1: ...and says a judge must rule on this head" "$WV_OUT" "so a judge must rule on ${2:0:8} itself"
  carry "$2" "$M1"
  go "$2"
  check "$1: go.sh writes no GO on a carry record" "$GO_GOT" "10:none"
  contains "$1: ...and says a judge must rule on this head" "$GO_ERR" "so a judge must rule on ${2:0:8} itself"
  rm -f "$V/J/delta-noop-$2.md"
}
refused "V2 ten code commits after the GO" "$N_CODE"
refused "V3 a test rewritten to exit 0 after the GO" "$N_TEST"
refused "V4 a comment after the GO" "$N_COMMENT"
refused "V5c one line after a clean merge of main" "$N_AFTER"
refused "V7 a merge of main where only a plugin version was resolved" "$N_VERSION"
for h in "V5b a clean merge of main with one extra byte:$N_BYTE" "V6 a merge of main with a resolved conflict:$N_CONFLICT"; do
  write "${h##*:}"
  check "${h%:*}: the writer signs no carry record" "$WV_RC" "2"
  carry "${h##*:}" "$M1"
  go "${h##*:}"
  check "${h%:*}: go.sh writes no GO on a carry record" "$GO_GOT" "10:none"
  rm -f "$V/J/delta-noop-${h##*:}.md"
done

verdict "$RROOT" J "**GO** for head \`$N_CODE\`." "$KP-1-judge-J-2"
go "$N_CODE"
check "W1 the way on: a judge's own GO at the new head gives a GO" "$GO_GOT" "0:go"
rm -f "$V/J/$KP-1-judge-J-2.md"

write "$N_MERGE"
REC="$V/J/delta-noop-$N_MERGE.md"
check "V5 a clean merge of main: the writer signs the carry record" "$WV_RC" "0"
check "V5 the record names the judged head" "$(sed -n 's/^delta-judged: //p' "$REC" 2>/dev/null)" "$J"
check "V5 the record names the main commit" "$(sed -n 's/^delta-main: //p' "$REC" 2>/dev/null)" "$M1"
contains "V5 the record names the new head" "$(cat "$REC" 2>/dev/null)" "**GO** for head \`$N_MERGE\`."
go "$N_MERGE"
check "V5 go.sh writes the GO, also after main moved on" "$GO_GOT" "0:go"

gate() {
  GATE_RC=0
  GATE_OUT=$(bash -c '. "$1"; go_carry_gate "$2" "$3" J 93 "$4" "$5" "$6" "" "$7"' _ "$HERE/../../lib/go-gate.sh" "$RROOT" "$VSCOPE" "$1" "$R" "$(cd "$HERE/../../.." && pwd)" "${2-$(rg rev-parse refs/remotes/origin/main)}" 2>&1) || GATE_RC=$?
}
gate "$N_MERGE"
check "V11 the merge check accepts the same carry, also after main moved on" "$GATE_RC" "0"

carry "$N_MERGE"
go "$N_MERGE"
check "R6 a carry record from before this rule gives no GO, also over a clean merge" "$GO_GOT" "10:none"
contains "R6 ...and says why and what to do" "$GO_ERR" "names no main commit: it was written before a carry had to be a clean merge of main, so a judge must rule on ${N_MERGE:0:8} itself"
gate "$N_MERGE"
check "R6 the merge check refuses it too" "$GATE_RC" "1"
contains "R6 ...for the same reason" "$GATE_OUT" "names no main commit"
write "$N_MERGE"
check "W2 the way on over a clean merge: the writer replaces the old record" "$WV_RC" "0"
go "$N_MERGE"
check "W2 ...and go.sh writes the GO" "$GO_GOT" "0:go"

carry "$N_MERGE" "$M2"
go "$N_MERGE"
check "V5d a carry record that names another main commit gives no GO" "$GO_GOT" "10:none"
contains "V5d ...and says so" "$GO_ERR" "names another main commit than the merge holds"

gate "$N_COMMENT"
check "V11c the merge check refuses a head with neither a carry record nor the judge's GO" "$GATE_RC" "1"
carry "$N_TEST" "$M1"
gate "$N_TEST"
check "V11b the merge check refuses a carry over a test-only commit" "$GATE_RC" "1"
verdict "$RROOT" J "**GO** for head \`$N_TEST\`." "$KP-1-judge-J-2"
gate "$N_TEST"
check "W3 the merge check passes a head with the judge's own GO beside an old carry record" "$GATE_RC" "0"
rm -f "$V/J/$KP-1-judge-J-2.md" "$V/J/delta-noop-$N_TEST.md"

printf 'delta-main: %s\n' "$M1" > "$EVD/typed.md"
write "$N_MERGE" "$EVD/typed.md"
check "V5e evidence that types the main commit is refused" "$WV_RC" "2"

OWN="$V/J/$KP-1-judge-J-2.md"
BADREC="$V/J/delta-noop-$N_TEST.md"
carry "$N_TEST" "$M1"
gate "$N_TEST"
check "P0 control: a bad carry record alone is refused at the merge" "$GATE_RC" "1"
VSIGN=0 verdict "$RROOT" J "**GO** for head \`$N_TEST\`." "$KP-1-judge-J-2"
check "P1 control: the second GO file has no signature" "$(grep -c '^mac: ' "$OWN")" "0"
gate "$N_TEST"
check "P1 an unsigned GO file beside a bad carry record does not open the merge" "$GATE_RC" "1"
rm -f "$OWN" "$BADREC"
gate "$N_TEST"
check "P2 a missing carry record without any real GO does not open the merge" "$GATE_RC" "1"
ln -s "$V/J/no-such-record.md" "$BADREC"
gate "$N_TEST"
check "P3 a carry record that is a link to nothing does not open the merge" "$GATE_RC" "1"
rm -f "$BADREC"

rg checkout -q -B side "$M1"; printf 'side\n' > "$R/docs/side.md"; X=$(rci "side: docs/side.md")
rg checkout -q -B trunk "$P"; mkdir -p "$R/docs"; printf 'trunk\n' > "$R/docs/trunk.md"; T=$(rci "trunk: docs/trunk.md")
at sidemerge; rg merge -q --no-ff --no-edit "$X"; N_SIDE=$(rg rev-parse HEAD)
rg checkout -q --detach "$J"
carry "$N_SIDE" "$X"
rg update-ref refs/remotes/origin/side "$X"
base_row() {
  gate "$N_SIDE" "$2"
  check "14127 base $1: the merge check answers 1" "$GATE_RC" "1"
  contains "14127 base $1: ...and names the base" "$GATE_OUT" "is not in the base GitHub names for this pull request"
}
rg symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/side
gate "$N_SIDE" "$X"
check "14127 base 0: the merge check answers 0" "$GATE_RC" "0"
base_row 1 "$M2"
rg symbolic-ref -d refs/remotes/origin/HEAD
rg update-ref refs/remotes/origin/main "$X"
base_row 2 "$M2"
base_row 3 "$T"
base_row 4 ""
base_row 5 origin/main
base_row 7 0123456789abcdef0123456789abcdef01234567
rg update-ref refs/remotes/origin/main "$M2"
carry "$N_MERGE" "$M1"
gate "$N_MERGE" "$M1"
check "14127 base 6: the merge check answers 0" "$GATE_RC" "0"

[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo "all rows pass"
