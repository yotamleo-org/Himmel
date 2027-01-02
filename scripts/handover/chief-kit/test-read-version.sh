#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check()/contains()
# scripts/handover/chief-kit/test-read-version.sh - a judge's GO counts for the head it read, and beyond it only over a clean merge of main.
# Promise: a carry record never makes a judge's GO count for a commit the judge did not read; the one carry is git's own merge of main, byte for byte.
# Platform guard: POSIX bash 3.2+; needs git 2.40+.
KP=HIMMEL
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ANCHOR="$(cd "$HERE/../../.." && pwd)"
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$HERE/../../lib/himmel-tmp.sh"
# shellcheck source=scripts/handover/chief-kit/testlib-ready-pass.sh
. "$HERE/testlib-ready-pass.sh"
GO_TMP="$(himmel_tmp_mkdir read-version)" || { echo "FAIL: himmel_tmp_mkdir failed" >&2; exit 1; }
trap 'rm -rf "$GO_TMP"' EXIT
GO_TMP="$(cd "$GO_TMP" && pwd)"
export HOME="$GO_TMP/home" HIMMEL_POLICY_FOLLOWS_HOME=1 USER_SLUG=u
mkdir -p "$HOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"

fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { grep -qF -e "$3" <<< "$2" && echo "ok - $1" || { echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); }; }
lib() { bash -c '. "$1"; shift; "$@"' _ "$HERE/../../lib/go-gate.sh" "$@"; }
VSCOPE="$(lib go_verdict_scope "$ANCHOR")" || { echo "FAIL: no verdict scope" >&2; exit 1; }
verdict() {
  local vf="$1/$VSCOPE/verdicts/$2/$4.md" vmac
  mkdir -p "${vf%/*}"
  printf '# VERDICT %s - judge\n\n## Verdict\n\n%s\n\npr: 93\nmodel: claude-opus-5-6\neffort: high\n%s\nreason\n\n## Evidence checked\n\ne\n' "$2" "$3" "${VEXTRA:-}" > "$vf"
  [ "${VSIGN:-1}" = 1 ] || return 0
  vmac="$(lib go_verdict_mac "$VSCOPE" "$2" "$4" < "$vf")" || { echo "FAIL: cannot sign $vf" >&2; exit 1; }
  printf 'mac: %s\n' "$vmac" >> "$vf"
}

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
: > "$R/.git/cr-critic-scores.jsonl"

V="$RROOT/$VSCOPE/verdicts"
verdict "$RROOT" J "**GO** for head \`$J\`." "$KP-1-judge-J"
carry() { VEXTRA=$'delta: no-op\ndelta-judged: '"$J"$'\ndelta-class: none\n'"${2:+delta-main: $2$'\n'}" verdict "$RROOT" J "**GO** for head \`$1\`." "delta-noop-$1"; }
counts() {
  local r=0
  TV_OUT=$(lib go_trust_verdict "$RROOT" J "$1" "$ANCHOR" 93 "" "$R" 2>&1) || r=$?
  TV_GOT=$([ "$r" = 0 ] && echo counts || echo refused)
}
SC=$(himmel_judge_scratch_root) || { echo "FAIL: no judge scratch root" >&2; exit 1; }
[ -d "$SC" ] || { (umask 077; mkdir -p "${SC%/*}") && mkdir -m 700 "$SC"; } || exit 1
EVD=$(mktemp -d "$SC/test-read-version.XXXXXX") || exit 1
trap 'rm -rf "$GO_TMP" "$EVD"' EXIT
printf 'the delta check\n' > "$EVD/ev.md"
write() {
  WV_RC=0
  WV_OUT=$(cd "$R" && env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_RELAY HIMMEL_REPO="$R" HANDOVER_DIR="$RROOT" HIMMEL_CEILINGS_LEDGER="$GO_TMP/none.tsv" \
    bash "$HERE/../write-verdict.sh" J GO "$1" --pr 93 --evidence-file "${2:-$EVD/ev.md}" --delta-noop "$J" --model claude-opus-5-6 --effort high 2>&1) || WV_RC=$?
}

refused() {
  write "$2"
  check "$1: the writer signs no carry record" "$WV_RC:$([ -e "$V/J/delta-noop-$2.md" ] && echo record || echo none)" "2:none"
  contains "$1: ...and says a judge must rule on this head" "$WV_OUT" "so a judge must rule on ${2:0:8} itself"
  carry "$2" "$M1"
  counts "$2"
  check "$1: a carry record does not count" "$TV_GOT" refused
  contains "$1: ...and the reader says a judge must rule on this head" "$TV_OUT" "so a judge must rule on ${2:0:8} itself"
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
  counts "${h##*:}"
  check "${h%:*}: a carry record does not count" "$TV_GOT" refused
  rm -f "$V/J/delta-noop-${h##*:}.md"
done

verdict "$RROOT" J "**GO** for head \`$N_CODE\`." "$KP-1-judge-J-2"
counts "$N_CODE"
check "W1 the way on: a judge's own GO at the new head counts" "$TV_GOT" counts
rm -f "$V/J/$KP-1-judge-J-2.md"

write "$N_MERGE"
REC="$V/J/delta-noop-$N_MERGE.md"
check "V5 a clean merge of main: the writer signs the carry record" "$WV_RC" "0"
check "V5 the record names the judged head" "$(sed -n 's/^delta-judged: //p' "$REC" 2>/dev/null)" "$J"
check "V5 the record names the main commit" "$(sed -n 's/^delta-main: //p' "$REC" 2>/dev/null)" "$M1"
contains "V5 the record names the new head" "$(cat "$REC" 2>/dev/null)" "**GO** for head \`$N_MERGE\`."
counts "$N_MERGE"
check "V5 the carried GO counts, also after main moved on" "$TV_GOT" counts

carry "$N_MERGE"
counts "$N_MERGE"
check "R6 a carry record from before this rule does not count, also over a clean merge" "$TV_GOT" refused
contains "R6 ...and says why and what to do" "$TV_OUT" "names no main commit: it was written before a carry had to be a clean merge of main, so a judge must rule on ${N_MERGE:0:8} itself"
write "$N_MERGE"
check "W2 the way on over a clean merge: the writer replaces the old record" "$WV_RC" "0"
counts "$N_MERGE"
check "W2 ...and it counts" "$TV_GOT" counts

carry "$N_MERGE" "$M2"
counts "$N_MERGE"
check "V5d a carry record that names another main commit does not count" "$TV_GOT" refused
contains "V5d ...and says so" "$TV_OUT" "names another main commit than the merge holds"

counts "$N_COMMENT"
check "V11c the reader refuses a head with neither a carry record nor the judge's GO" "$TV_GOT" refused
carry "$N_TEST" "$M1"
counts "$N_TEST"
check "V11b the reader refuses a carry over a test-only commit" "$TV_GOT" refused
verdict "$RROOT" J "**GO** for head \`$N_TEST\`." "$KP-1-judge-J-2"
counts "$N_TEST"
check "W3 the reader accepts a head with the judge's own GO beside an old carry record" "$TV_GOT" counts
rm -f "$V/J/$KP-1-judge-J-2.md" "$V/J/delta-noop-$N_TEST.md"

printf 'delta-main: %s\n' "$M1" > "$EVD/typed.md"
write "$N_MERGE" "$EVD/typed.md"
check "V5e evidence that types the main commit is refused" "$WV_RC" "2"

OWN="$V/J/$KP-1-judge-J-2.md"
BADREC="$V/J/delta-noop-$N_TEST.md"
carry "$N_TEST" "$M1"
counts "$N_TEST"
check "P0 control: a bad carry record alone is refused" "$TV_GOT" refused
VSIGN=0 verdict "$RROOT" J "**GO** for head \`$N_TEST\`." "$KP-1-judge-J-2"
check "P1 control: the second GO file has no signature" "$(grep -c '^mac: ' "$OWN")" "0"
counts "$N_TEST"
check "P1 an unsigned GO file beside a bad carry record does not count" "$TV_GOT" refused
rm -f "$OWN" "$BADREC"
counts "$N_TEST"
check "P2 a missing carry record without any real GO does not count" "$TV_GOT" refused
ln -s "$V/J/no-such-record.md" "$BADREC"
counts "$N_TEST"
check "P3 a carry record that is a link to nothing does not count" "$TV_GOT" refused
rm -f "$BADREC"

[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo "all rows pass"
