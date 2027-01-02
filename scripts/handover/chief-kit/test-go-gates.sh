#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2034,SC2153,SC2154  # A && B || C is intentional in check()/contains(); GO_TMP, fails, check, ROOT* ... come from testlib-go.sh
# scripts/handover/chief-kit/test-go-gates.sh - the go.sh gates: supersession (11770), partial change (S30), GO_DEADLINE (9479).
# Promise: go.sh refuses a GO whose head a judge NO-GO, a trust delta or a partial-change title still blocks, and a cut or killed go.sh never leaves a stray GO.
# Platform guard: POSIX bash 3.2+.
KP=HIMMEL
set -uo pipefail

PART=a
if [ "${1:-}" = --part ]; then
  case "${2:-}" in
    a|b|c|d) PART="$2"; shift 2 ;;
    *) echo "test-go-gates.sh: --part takes a, b, c or d" >&2; exit 1 ;;
  esac
fi
_part() { [ "$PART" = "$1" ]; }

# shellcheck source=scripts/handover/chief-kit/testlib-go.sh
# shellcheck disable=SC1091
. "$(dirname "$0")/testlib-go.sh"

ROOT29="$GO_TMP/root29"; mkdir -p "$ROOT29"
fx29="$GO_TMP/fx29"
git init -q "$fx29"
fx29_git() { git -C "$fx29" -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }
mkdir -p "$fx29/scripts/ci" "$fx29/src" "$fx29/docs"
printf '^scripts/ci/\n' > "$fx29/scripts/ci/ci-trust-paths.txt"
seq 1 10 > "$fx29/src/a.txt"
printf 'c\n' > "$fx29/docs/c.md"
fx29_git add -A && fx29_git commit -qm base
P29=$(fx29_git rev-parse HEAD)
fx29_git update-ref refs/remotes/origin/main "$P29"
ready_pass_origin "$fx29" "$P29"
fx29_git checkout -q -b a29 "$P29"
printf 'a\n' >> "$fx29/docs/c.md"; fx29_git add -A && fx29_git commit -qm a
A29=$(fx29_git rev-parse HEAD)
B29=$(ready_pass_merge_main "$fx29") || { echo "FAIL: ready_pass_merge_main" >&2; exit 1; }
M29=$(fx29_git rev-parse refs/remotes/origin/main)
fx29_git checkout -q -b s29 "$P29"
printf 's\n' >> "$fx29/docs/c.md"; fx29_git add -A && fx29_git commit -qm s
S29=$(fx29_git rev-parse HEAD)
C29=0123456789abcdef0123456789abcdef0123cccc
ready_pass_ledger "$fx29" "$A29" "$B29"
VPR=93
go29() {
  local r=0
  ( cd "$fx29" && HIMMEL_REPO="$fx29" READY_STUB_HEAD="$1" HANDOVER_DIR="$ROOT29" bash "$SCRIPT" --contract yes --trust-reviewed J 93 "$1" >/dev/null 2>&1 ) || r=$?
  printf '%s:%s' "$r" "$([ -e "$ROOT29/.locks/go/93.$1" ] && echo go || echo none)"
  rm -f "$ROOT29/.locks/go/93.$1"
}
V29="$ROOT29/$VSCOPE/verdicts"
if _part a; then
VEXTRA=$'finding: src/a.txt:3-4\n' verdict "$ROOT29" J "**GO** for head \`$A29\`." "$KP"-1-judge-J
VEXTRA=$'delta: no-op\ndelta-judged: '"$A29"$'\ndelta-class: none\ndelta-main: '"$M29"$'\n' verdict "$ROOT29" J "**GO** for head \`$B29\`." "delta-noop-$B29"
check "8732-b0: the no-op GO at B with no NO-GO anywhere is written" "$(go29 "$B29")" "0:go"
N29="$V29/J/delta-noop-$B29.md"
VSIGN=0 verdict "$ROOT29" J "**GO** for head \`$B29\`." "delta-noop-$B29"
awk '{ print } /^pr: 93$/ { print "delta: no-op\ndelta-judged: " root "\ndelta-class: none\ndelta-main: " main }' root="$A29" main="$M29" "$N29" > "$GO_TMP/n29" && mv "$GO_TMP/n29" "$N29"
vsign J "$N29" || exit 1
check "I6 unrouted: a header no-op GO on an unrouted real GO carries" \
  "$(I6_REAL_DATE="$I6_REAL_DATE" I6_DATE=2026-12-14 PATH="$GO_TMP/i6-date:$PATH" go29 "$B29")" "0:go"
check "I6 unrouted: a header no-op GO on an unrouted real GO still carries on and after 2026-12-15" \
  "$(I6_REAL_DATE="$I6_REAL_DATE" I6_DATE=2026-12-15 PATH="$GO_TMP/i6-date:$PATH" go29 "$B29")" "0:go"
VEXTRA=$'delta: no-op\ndelta-judged: '"$A29"$'\ndelta-class: none\ndelta-main: '"$M29"$'\n' verdict "$ROOT29" J "**GO** for head \`$B29\`." "delta-noop-$B29"
VEXTRA=$'finding: src/a.txt:3-4\n' verdict "$ROOT29" K "**NO-GO** for head \`$A29\`." "${KP}-1-judge-K"
check "8732-a: a no-op GO at B after K's NO-GO at A is refused (exit 10, no GO)" "$(go29 "$B29")" "10:none"
rm -f "$V29/K/$KP-1-judge-K.md"
VEXTRA=$'finding: src/a.txt:3-4\n' verdict "$ROOT29" K "**NO-GO** for head \`$S29\`." "$KP"-1-judge-K
check "8732-b: a NO-GO at a sibling of A does not veto the no-op GO" "$(go29 "$B29")" "0:go"
chmod 000 "$V29/K/$KP-1-judge-K.md"
if [ -r "$V29/K/$KP-1-judge-K.md" ]; then
  echo "  skip 8732-c: chmod 000 leaves the record readable here"
else
  check "8732-c: an unreadable record (a sibling NO-GO that would not veto) refuses the no-op GO (exit 10)" "$(go29 "$B29")" "10:none"
fi
chmod 600 "$V29/K/$KP-1-judge-K.md"
VEXTRA=$'reason quotes **NO-GO** for head `'"$A29"$'`\n' verdict "$ROOT29" K "**GO** for head \`$S29\`." "$KP"-1-judge-K
check "8732-g: a NO-GO quoted in a GO record's evidence does not veto" "$(go29 "$B29")" "0:go"
rm -f "$V29/K/$KP-1-judge-K.md"
VEXTRA=$'delta: no-op\ndelta-judged: '"$C29"$'\ndelta-class: none\ndelta-main: '"$M29"$'\n' verdict "$ROOT29" J "**GO** for head \`$B29\`." "delta-noop-$B29"
VEXTRA=$'delta: no-op\ndelta-judged: '"$B29"$'\ndelta-class: none\ndelta-main: '"$M29"$'\n' verdict "$ROOT29" J "**GO** for head \`$C29\`." "delta-noop-$C29"
check "8732-d: a no-op chain cycle (B on C, C on B) is refused (exit 10)" "$(go29 "$B29")" "10:none"
rm -f "$V29/J/delta-noop-$B29.md" "$V29/J/delta-noop-$C29.md"
verdict "$ROOT29" J "**GO** for head \`$B29\`." "$KP"-1-judge-J-b
check "8732-e0: a real GO of J at B is written" "$(go29 "$B29")" "0:go"
verdict "$ROOT29" K "**NO-GO** for head \`$B29\`." "$KP"-1-judge-K
check "8732-e: a real GO of J at B with K's NO-GO at B is refused (exit 10, no GO)" "$(go29 "$B29")" "10:none"
rm -f "$V29/J/$KP-1-judge-J-b.md" "$V29/K/$KP-1-judge-K.md"
VEXTRA=$'delta: no-op\ndelta-judged: '"$A29"$'\ndelta-class: none\ndelta-main: '"$M29"$'\n' verdict "$ROOT29" J "**GO** for head \`$B29\`." "delta-noop-$B29"
VEXTRA=$'finding: src/a.txt:3-4\n' verdict "$ROOT29" K "**NO-GO** for head \`$A29\`." "$KP"-1-judge-K
# shellcheck disable=SC2016  # the backticks are literal verdict-line text
VEXTRA=$'**GO** for head `'"$B29"$'`.\n' verdict "$ROOT29" J "**GO** for head \`$S29\`." "$KP"-1-judge-J-s
check "8732-h: a J record at another head whose body quotes the GO line for B leaves B a no-op, and K's NO-GO at A vetoes it (exit 10, no GO)" "$(go29 "$B29")" "10:none"
rm -f "$V29/J/$KP-1-judge-J-s.md" "$V29/K/$KP-1-judge-K.md" "$V29/J/delta-noop-$B29.md"
fi
T1_29=2026-11-01T00:00:00Z T2_29=2026-11-02T00:00:00Z T3_29=2026-11-03T00:00:00Z
hv29() {
  local f="$V29/$1/$2.md"
  mkdir -p "$V29/$1"
  {
    printf '# VERDICT %s - %s\n\nwriter-session: s\n' "$1" "$2"
    [ "$4" = - ] || printf 'written-at: %s\n' "$4"
    printf '\n## Verdict\n\n%s\n\npr: 93\n' "$3"
    [ -z "$5" ] || printf '%s\n' "$5"
    printf 'model: claude-opus-5-6\neffort: high\n\nclass: other\nclass-reason: CI was not finished at this head\n\n## Evidence checked\n\n%s read K\n' "$1"
  } > "$f"
  [ "${6:-}" = nosign ] || vsign "$1" "$f"
}
sha29() { bash -c '. "$1"; _go_sha256 < "$2"' _ "$HERE/../../lib/go-gate.sh" "$1"; }
go29s() {
  local r=0
  ( cd "$fx29" && HIMMEL_REPO="$fx29" READY_STUB_HEAD="$1" HANDOVER_DIR="$ROOT29" bash "$SCRIPT" --contract yes --trust-reviewed J 93 "$1" >/dev/null 2>"$GO_TMP/go29.err" ) || r=$?
  printf '%s:%s' "$r" "$([ -e "$ROOT29/.locks/go/93.$1" ] && echo go || echo none)"
  rm -f "$ROOT29/.locks/go/93.$1"
}
if _part a; then
VEXTRA=$'delta: no-op\ndelta-judged: '"$A29"$'\ndelta-class: none\ndelta-main: '"$M29"$'\n' verdict "$ROOT29" J "**GO** for head \`$B29\`." "delta-noop-$B29"
hv29 K judge "**NO-GO** for head \`$A29\`." "$T1_29" "nogo-cause: ci"
hv29 J judge-t2 "**GO** for head \`$A29\`." "$T2_29" ""
check "9845-a: K's older ci NO-GO at the root that J's real GO there does not name vetoes the no-op GO (exit 10, no GO)" "$(go29 "$B29")" "10:none"
hv29 J judge-t2 "**GO** for head \`$A29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
check "9845-a2: J's real GO at the root naming K's older ci NO-GO carries the no-op GO (exit 0, GO)" "$(go29s "$B29")" "0:go"
contains "9845-a2: ...and go.sh names the superseded NO-GO" "$(cat "$GO_TMP/go29.err")" "go: NO-GO of K (judge) at ${A29:0:8} superseded by J (written $T2_29)"
hv29 K judge "**NO-GO** for head \`$A29\`." "$T3_29" "nogo-cause: ci"
hv29 J judge-t2 "**GO** for head \`$A29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
check "9845-b: a named NO-GO at the root newer than the real GO still vetoes (exit 10, no GO)" "$(go29 "$B29")" "10:none"
hv29 K judge "**NO-GO** for head \`$A29\`." "$T2_29" "nogo-cause: ci"
hv29 J judge-t2 "**GO** for head \`$A29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
check "9845-c: a named NO-GO written at the same second as the real GO still vetoes (exit 10, no GO)" "$(go29 "$B29")" "10:none"
hv29 K judge "**NO-GO** for head \`$A29\`." - "nogo-cause: ci"
hv29 J judge-t2 "**GO** for head \`$A29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
check "9845-d: a named NO-GO with no written-at stamp still vetoes (exit 10, no GO)" "$(go29 "$B29")" "10:none"
rm -f "$V29/K/judge.md" "$V29/J/judge-t2.md"
hv29 K judge "**NO-GO** for head \`$A29\`." "$T2_29" "nogo-cause: ci"
# shellcheck disable=SC2016  # the backticks are literal verdict-line text
printf '# VERDICT J - judge\n\nwriter-session: s\nwritten-at: %s\n\n## Verdict\n\n**GO** for head `%s`.\n\nbranch: fix/x\nmodel: claude-opus-5-6\neffort: high\n\nbody\n' "$T1_29" "$A29" > "$V29/J/branch-go.md"
vsign J "$V29/J/branch-go.md"
# shellcheck disable=SC2016  # the backticks are literal verdict-line text
printf '# VERDICT J - bind-pr93-%s\n\nwriter-session: s\nwritten-at: %s\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 93\nbranch: fix/x\nmodel: claude-opus-5-6\neffort: high\nbound-from: branch-go.md\nsupersedes: K/judge:%s\n\nbody\n' "$A29" "$T3_29" "$A29" "$(sha29 "$V29/K/judge.md")" > "$V29/J/bind-pr93-$A29.md"
vsign J "$V29/J/bind-pr93-$A29.md"
check "9845-h: a bound record naming K, stamped after K's NO-GO, does not supersede it (exit 10, no GO)" "$(go29 "$B29")" "10:none"
rm -f "$V29/K/judge.md" "$V29/J/branch-go.md" "$V29/J/bind-pr93-$A29.md"
VEXTRA=$'delta: no-op\ndelta-judged: '"$P29"$'\ndelta-class: none\ndelta-main: '"$M29"$'\n' verdict "$ROOT29" J "**GO** for head \`$A29\`." "delta-noop-$A29"
hv29 K judge "**NO-GO** for head \`$A29\`." "$T1_29" "nogo-cause: ci"
hv29 J judge-p "**GO** for head \`$P29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
VEXTRA=$'delta: no-op\ndelta-judged: '"$A29"$'\ndelta-class: none\ndelta-main: '"$M29"$'\n' verdict "$ROOT29" J "**GO** for head \`$B29\`." "delta-noop-$B29"
check "9845-e: a named NO-GO at a hop below the root still vetoes (exit 10, no GO)" "$(go29 "$B29")" "10:none"
rm -f "$V29/K/judge.md" "$V29/J/judge-p.md" "$V29/J/delta-noop-$A29.md" "$V29/J/delta-noop-$B29.md"

fx29_git checkout -q -b e29 "$B29"
printf 'e\n' >> "$fx29/docs/c.md"; fx29_git add -A && fx29_git commit -qm e
E29=$(fx29_git rev-parse HEAD)
fx29_git checkout -q a29
s29() {
  check "$1" "$(go29s "$B29")" "$2"
  [ -z "${3:-}" ] || contains "$1: ...refused for that reason" "$(cat "$GO_TMP/go29.err")" "$3"
}
clear29() { rm -rf "$V29/K" "$V29/J"; }
hv29 K judge "**NO-GO** for head \`$B29\`." "$T1_29" "nogo-cause: ci"
hv29 J judge "**GO** for head \`$B29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
s29 "S1: J's GO naming K's older ci NO-GO at the same head is written (exit 0, GO)" "0:go"
contains "S1: ...and go.sh names the superseded NO-GO" "$(cat "$GO_TMP/go29.err")" "go: NO-GO of K (judge) at ${B29:0:8} superseded by J (written $T2_29)"
clear29
hv29 K judge "**NO-GO** for head \`$B29\`." "$T1_29" "nogo-cause: defect"
hv29 J judge "**GO** for head \`$B29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
s29 "D1: a named defect NO-GO stands (exit 10, no GO)" "10:none" "verdict K holds a NO-GO for head ${B29:0:8} of PR 93"; clear29
hv29 K judge "**NO-GO** for head \`$B29\`." "$T1_29" ""
hv29 J judge "**GO** for head \`$B29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
s29 "D1b: a named NO-GO with no cause line stands (exit 10, no GO)" "10:none" "verdict K holds a NO-GO for head ${B29:0:8} of PR 93"; clear29
hv29 K judge "**NO-GO** for head \`$B29\`." "$T1_29" "nogo-cause: ci" nosign
hv29 J judge "**GO** for head \`$B29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
s29 "D1c: a named unsigned ci NO-GO stands (exit 10, no GO)" "10:none" "verdict K holds a NO-GO for head ${B29:0:8} of PR 93"; clear29
# shellcheck source=../../lib/himmel-tmp.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/himmel-tmp.sh"
sc29=$(himmel_judge_scratch_root) || { echo "FAIL: no judge scratch root for the D1d evidence" >&2; exit 1; }
[ -d "$sc29" ] || { (umask 077; mkdir -p "${sc29%/*}") && mkdir -m 700 "$sc29"; } || { echo "FAIL: cannot create $sc29" >&2; exit 1; }
ev29d=$(mktemp -d "$sc29/test-go-29.XXXXXX") || { echo "FAIL: mktemp -d for the D1d evidence" >&2; exit 1; }
ev29="$ev29d/ev.md"
printf 'class: other\nclass-reason: CI was not finished at this head\n\n## Evidence checked\n\n- read the checks\n' > "$ev29"
wv29() { env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_RELAY HANDOVER_DIR="$ROOT29" HIMMEL_CEILINGS_LEDGER="$GO_TMP/no-ceilings.tsv" \
  bash "$HERE/../write-verdict.sh" K NO-GO "$B29" --pr 93 --evidence-file "$ev29" --model claude-opus-5-6 --effort high --cause "$1" >/dev/null 2>&1; }
rc=0; wv29 defect || rc=$?
check "D1d: the writer writes K's defect NO-GO (exit 0)" "$rc" "0"
rc=0; wv29 ci || rc=$?
check "D1d: the writer writes the ci re-ruling into the same file (exit 0)" "$rc" "0"
hv29 J judge "**GO** for head \`$B29\`." "2099-01-01T00:00:00Z" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
check "D1d: the writer's ci re-ruling over K's defect NO-GO kept defect" "$(grep '^nogo-cause:' "$V29/K/judge.md")" "nogo-cause: defect"
s29 "D1d: J's GO naming that re-ruled record is refused (exit 10, no GO)" "10:none" "verdict K holds a NO-GO for head ${B29:0:8} of PR 93"; clear29
hv29 K judge "**NO-GO** for head \`$B29\`." "2020-01-01T00:00:00Z" "nogo-cause: thin-question"
printf 'K lacked the diff. Checked the full diff at this head.\n' > "$ev29"
rc=0; env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_RELAY HANDOVER_DIR="$ROOT29" HIMMEL_CEILINGS_LEDGER="$GO_TMP/no-ceilings.tsv" \
  bash "$HERE/../write-verdict.sh" J GO "$B29" --pr 93 --evidence-file "$ev29" --model claude-opus-5-6 --effort high \
    --supersedes "K/judge:$(sha29 "$V29/K/judge.md")" >/dev/null || rc=$?
check "12771: a full review can name K's thin-question NO-GO" "$rc" 0
check "12771: the newer signed GO lifts K at this head" "$(go29s "$B29")" "0:go"
clear29
rm -rf "$ev29d"
hv29 K judge "**NO-GO** for head \`$B29\`." "$T1_29" "nogo-cause: ci"
hv29 J judge "**GO** for head \`$B29\`." "$T2_29" ""
s29 "S2: J's GO naming nothing leaves K's same-head NO-GO standing (exit 10, no GO)" "10:none"; clear29
hv29 K judge "**NO-GO** for head \`$B29\`." "$T1_29" "nogo-cause: ci"
hv29 J judge "**GO** for head \`$B29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
hv29 K judge "**NO-GO** for head \`$B29\`." "$T1_29" "nogo-cause: ci"$'\n'"reviewed-again: y"
s29 "S3: K's record rewritten after J's GO (same stamp, name and cause, a fresh mac) no longer matches the pin (exit 10, no GO)" "10:none"; clear29
hv29 K judge "**NO-GO** for head \`$B29\`." "$T1_29" "nogo-cause: ci"
hv29 J judge "**GO** for head \`$B29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
hv29 K judge-2 "**NO-GO** for head \`$B29\`." "2026-11-01T12:00:00Z" "nogo-cause: ci"
s29 "S4: a second ci NO-GO of K at the head, older than J's GO and not named, still vetoes (exit 10, no GO)" "10:none"; clear29
hv29 K judge "**NO-GO** for head \`$E29\`." "$T1_29" "nogo-cause: ci"
hv29 J judge "**GO** for head \`$B29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
s29 "S5: a named NO-GO at a descendant of the head still vetoes (exit 10, no GO)" "10:none"; clear29
hv29 K judge "**NO-GO** for head \`$B29\`." "$T2_29" "nogo-cause: ci"
hv29 J judge "**GO** for head \`$B29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
s29 "S6: a named NO-GO stamped the same second as J's GO still vetoes (exit 10, no GO)" "10:none"; clear29
hv29 K judge "**NO-GO** for head \`$B29\`." "$T3_29" "nogo-cause: ci"
hv29 J judge "**GO** for head \`$B29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
s29 "S6: a named NO-GO stamped after J's GO still vetoes (exit 10, no GO)" "10:none"; clear29
hv29 K judge "**NO-GO** for head \`$B29\`." "$T1_29" "nogo-cause: ci"
KS29=$(sha29 "$V29/K/judge.md")
mkdir -p "$V29/J"
# shellcheck disable=SC2016  # the backticks are literal verdict-line text
printf '# VERDICT J - judge\n\nwriter-session: s\nwritten-at: %s\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 93\nmodel: claude-opus-5-6\neffort: high\n\nsupersedes: K/judge:%s\n\n## Evidence checked\n\nJ read K\n' "$T2_29" "$B29" "$KS29" > "$V29/J/judge.md"
vsign J "$V29/J/judge.md"
s29 "S7: a supersedes: line in a signed GO's evidence only is never read (exit 10, no GO)" "10:none"; clear29
hv29 K judge "**NO-GO** for head \`$B29\`." "$T1_29" "nogo-cause: ci"
hv29 J judge-a "**GO** for head \`$B29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
hv29 J judge-b "**GO** for head \`$B29\`." "$T2_29" ""
s29 "S8: J's two real GOs at the head tie on the newest stamp, so neither speaks (exit 10, no GO)" "10:none"; clear29
hv29 K judge "**NO-GO** for head \`$B29\`." "$T1_29" "nogo-cause: ci"
hv29 J judge "**GO** for head \`$B29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"$'\n'"supersedes: K/judge"
s29 "S10: a malformed second supersedes: header line refuses rather than skip (exit 10, no GO)" "10:none"; clear29
mkdir -p "$V29/Q"
go29q() {
  local r=0
  ( cd "$fx29" && HIMMEL_REPO="$fx29" READY_STUB_HEAD="$1" HANDOVER_DIR="$ROOT29" bash "$SCRIPT" --contract yes --trust-reviewed Q 93 "$1" >/dev/null 2>&1 ) || r=$?
  printf '%s:%s' "$r" "$([ -e "$ROOT29/.locks/go/93.$1" ] && echo go || echo none)"
  rm -f "$ROOT29/.locks/go/93.$1"
}
# shellcheck disable=SC2016  # the backticks are literal verdict-line text
printf '# VERDICT Q - judge\n\nwriter-session: s\nwritten-at: %s\n\n## Verdict\n\n**GO** for head `%s`.\n\nbranch: fix/x\nmodel: claude-opus-5-6\neffort: high\n\nbody\n' "$T1_29" "$A29" > "$V29/Q/judge.md"
vsign Q "$V29/Q/judge.md"
check "9845-f: a branch GO alone (no pr: line) is no trust for PR 93 (exit 5, no GO)" "$(go29q "$A29")" "5:none"
# shellcheck disable=SC2016  # the backticks are literal verdict-line text
printf '# VERDICT Q - bind-pr93-%s\n\nwriter-session: s\nwritten-at: %s\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 93\nbranch: fix/x\nmodel: claude-opus-5-6\neffort: high\nbound-from: judge.md\n\nbody\n' "$A29" "$T2_29" "$A29" > "$V29/Q/bind-pr93-$A29.md"
vsign Q "$V29/Q/bind-pr93-$A29.md"
check "9845-g: the bound record beside it makes go.sh accept PR 93 at that head with no second judge (exit 0, GO)" "$(go29q "$A29")" "0:go"
rm -f "$V29/Q/judge.md" "$V29/Q/bind-pr93-$A29.md"
fx29_git checkout -q a29
printf 't\n' > "$fx29/scripts/ci/t.sh"; fx29_git add -A && fx29_git commit -qm t
T29=$(fx29_git rev-parse HEAD)
fx29_git rm -q scripts/ci/t.sh && fx29_git commit -qm d
D29=$(fx29_git rev-parse HEAD)
ready_pass_ledger "$fx29" "$D29"
VEXTRA=$'delta: no-op\ndelta-judged: '"$A29"$'\ndelta-class: none\ndelta-main: '"$M29"$'\n' verdict "$ROOT29" J "**GO** for head \`$T29\`." "delta-noop-$T29"
VEXTRA=$'delta: no-op\ndelta-judged: '"$T29"$'\ndelta-class: none\ndelta-main: '"$M29"$'\n' verdict "$ROOT29" J "**GO** for head \`$D29\`." "delta-noop-$D29"
check "8732-i: a two-hop no-op chain whose second hop (A to T) is a trust delta is refused (exit 10, no GO)" "$(go29 "$D29")" "10:none"
VPR=
fi

if _part b; then
printf '{}\n' > "$HOME/lane-policy.json" && rm "$HOME/lane-policy.json"
export HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$HOME/lane-policy.json"
rm -rf "$V29"
fx29_git checkout -q -b u29 "$A29"
printf 'u\n' >> "$fx29/docs/c.md"; fx29_git add -A && fx29_git commit -qm u
U29=$(fx29_git rev-parse HEAD)
fx29_git checkout -q -b w29 "$A29"
printf 'w\n' > "$fx29/scripts/ci/w.sh"; fx29_git add -A && fx29_git commit -qm w
W29=$(fx29_git rev-parse HEAD)
ready_pass_ledger "$fx29" "$U29" "$W29"
VPR=93
VEXTRA=$'finding: src/a.txt:3-4\n' verdict "$ROOT29" J "**GO** for head \`$A29\`." "$KP"-1-judge-J
VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$W29\`." "$KP"-1-judge-W
check "9296-a: a Sonnet GO on a trust delta from the judged head is refused (exit 10, no GO)" "$(go29 "$W29")" "10:none"
VMODEL=claude-opus-5-6 verdict "$ROOT29" J "**GO** for head \`$W29\`." "$KP"-1-judge-W
check "9296-b: the same trust delta on an Opus GO is written" "$(go29 "$W29")" "0:go"
VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$U29\`." "$KP"-1-judge-U
check "9296-c: a Sonnet GO on a docs-only delta (classifies none) is written" "$(go29 "$U29")" "0:go"
rm -rf "$V29"
VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$U29\`." "$KP"-1-judge-U
check "9296-d: a Sonnet first judge with no prior judged head is refused (exit 10, no GO)" "$(go29 "$U29")" "10:none"
rm -rf "$V29"
VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$W29\`." "$KP"-1-judge-W
check "9296-e: a Sonnet judge of a trust head with no prior judged head is refused (exit 10, no GO)" "$(go29 "$W29")" "10:none"
fx29_git checkout -q w29
printf 's\n' >> "$fx29/docs/c.md"; fx29_git add -A && fx29_git commit -qm s2
S2_29=$(fx29_git rev-parse HEAD)
ready_pass_ledger "$fx29" "$S2_29"
VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$S2_29\`." "$KP"-1-judge-S
check "9296-f: a refused Sonnet verdict at P then a Sonnet GO on a docs-only descendant is still refused (exit 10, no GO)" "$(go29 "$S2_29")" "10:none"
rm -rf "$V29"
VSIGN=0 VMODEL=claude-opus-5-6 verdict "$ROOT29" J "**GO** for head \`$W29\`." "$KP"-1-judge-W
VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$S2_29\`." "$KP"-1-judge-S
check "9296-g: an unsigned Opus verdict at P is no prior judged head (exit 10, no GO)" "$(go29 "$S2_29")" "10:none"
rm -rf "$V29"
VMODEL=claude-opus-5-6 verdict "$ROOT29" J "**GO** for head \`$W29\`." "$KP"-1-judge-W
VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$S2_29\`." "$KP"-1-judge-S
check "9296-h: a signed Opus verdict at P makes the docs-only Sonnet GO at its descendant written" "$(go29 "$S2_29")" "0:go"
rm -rf "$V29"
VPR=94 VMODEL=claude-opus-5-6 verdict "$ROOT29" J "**GO** for head \`$W29\`." "$KP"-1-judge-W
VPR=93 VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$S2_29\`." "$KP"-1-judge-S
check "9296-i: a signed Opus verdict at P for another PR is no prior judged head (exit 10, no GO)" "$(go29 "$S2_29")" "10:none"
rm -rf "$V29"
VPR=93
VPR=$'93\nrepo: other/repo' VMODEL=claude-opus-5-6 verdict "$ROOT29" J "**GO** for head \`$W29\`." "$KP"-1-judge-W
VPR=93 VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$S2_29\`." "$KP"-1-judge-S
check "9296-j: a signed Opus verdict at P for another repo is no prior judged head (exit 10, no GO)" "$(go29 "$S2_29")" "10:none"
rm -rf "$V29"
VPR=$'93\ndelta-scope: src/a.txt' VMODEL=claude-opus-5-6 verdict "$ROOT29" J "**GO** for head \`$W29\`." "$KP"-1-judge-W
VPR=93 VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$S2_29\`." "$KP"-1-judge-S
check "9296-k: a signed Opus delta-scope: record at P is no prior judged head (exit 10, no GO)" "$(go29 "$S2_29")" "10:none"
rm -rf "$V29"
VPR="93"$'\n'"delta-from: $A29" VMODEL=claude-opus-5-6 verdict "$ROOT29" J "**GO** for head \`$W29\`." "$KP"-1-judge-W
VPR=93 VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$S2_29\`." "$KP"-1-judge-S
check "9296-l: a signed Opus delta-from: record at P is no prior judged head (exit 10, no GO)" "$(go29 "$S2_29")" "10:none"
rm -rf "$V29"
VPR=93 VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$W29\`." "$KP"-1-judge-W
# shellcheck disable=SC2016  # the backticks are literal verdict-line text
printf '# VERDICT J - judge\n\n## Verdict\n\n**GO** for head `%s`.\n\nbranch: fix/x\nmodel: claude-opus-5-6\neffort: high\n\nbody\n' "$W29" > "$V29/J/branch.md"
vsign J "$V29/J/branch.md"
check "9296-m: a signed Opus branch record (no pr:) at the head does not cover a Sonnet PR verdict (exit 10, no GO)" "$(go29 "$W29")" "10:none"
rm -rf "$V29"
VMODEL=claude-opus-5-6 verdict "$ROOT29" J "**NO-GO** for head \`$W29\`." "$KP"-1-judge-W
VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$S2_29\`." "$KP"-1-judge-S
check "9296-n: a signed Opus NO-GO at P is no prior judged head for a Sonnet GO at its descendant (exit 10, no GO)" "$(go29 "$S2_29")" "10:none"
rm -rf "$V29"

fx29_git checkout -q -b f29 "$A29"
sed -i.bak 's/^3$/three/' "$fx29/src/a.txt" && rm "$fx29/src/a.txt.bak"
fx29_git add -A && fx29_git commit -qm f
F29=$(fx29_git rev-parse HEAD)
ready_pass_ledger "$fx29" "$F29"
go29e() {
  local r=0
  ( cd "$fx29" && HIMMEL_REPO="$fx29" READY_STUB_HEAD="$2" HANDOVER_DIR="$ROOT29" bash "$SCRIPT" --contract yes --trust-reviewed "$1" 93 "$2" >/dev/null 2>"$GO_TMP/go29.$3.err" ) || r=$?
  printf '%s:%s' "$r" "$([ -e "$ROOT29/.locks/go/93.$2" ] && echo go || echo none)"
  rm -f "$ROOT29/.locks/go/93.$2"
}
refused29() {
  local got
  got=$(go29e "$2" "$3" "$4")
  check "$1" "$got" "$5"
  [ "$got" = "$5" ] || cat "$GO_TMP/go29.$4.err"
  contains "$1: names its reason" "$(cat "$GO_TMP/go29.$4.err")" "$6"
  contains "$1: ends No GO written" "$(tail -n 1 "$GO_TMP/go29.$4.err")" "No GO written."
}
weak29() { refused29 "$1" "$3" "$4" "$2" "10:none" "not from a strong-class"; }
k29() { VEXTRA=$'finding: src/a.txt:3-4\n' VMODEL="$1" verdict "$ROOT29" K "**$2** for head \`$A29\`." "$KP"-1-judge-K; }
j29() { VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$1\`." "$KP"-1-judge-J; }
rm -rf "$V29"
VMODEL=claude-fable-5-2 verdict "$ROOT29" J "**GO** for head \`$W29\`." "$KP"-1-judge-J
check "9296-o: a Fable first judge of a trust head is written (exit 0, GO)" "$(go29 "$W29")" "0:go"
rm -rf "$V29"

fx29_git checkout -q -B fix/x "$A29"
bash "$HERE/../../handover/set-impl-family.sh" --model claude-sonnet-5-5 --source t3:w29 --actor launcher --worktree "$fx29" >/dev/null || exit 1
R29_CACHE=$HIMMELCTL_CACHE_DIR R29_N=0
R29="$GO_TMP/r29-threads"; mkdir -p "$R29"
# shellcheck disable=SC2016  # the stub body must expand at run time, not here
printf '#!/usr/bin/env bash\ncat "%s/$3.json"\n' "$R29" > "$R29/t3"; chmod +x "$R29/t3"
export T3_SEND_BIN="$R29/t3"
rverdict() {
  local qid="$1" head="$2" model="$3" lane="$4" provider="$5" opt="$6" extra="${7:-}" rid tid vf="$V29/$1/judge.md"
  R29_N=$((R29_N + 1)); tid="r29-$R29_N"
  export HIMMELCTL_CACHE_DIR="$GO_TMP/r29-cache-$R29_N" HIMMEL_ROUTE_LEDGER="$GO_TMP/r29-ledger-$R29_N.jsonl"
  rid=$(node "$HERE/../../lanes/route.mjs" ask --kind judge --phase first --delta-class trust --head "$head" --no-lanes --record | jq -er .route_id) || return 1
  printf '{"thread":{"threadId":"%s","providerInstanceId":"%s","model":"%s","options":[{"id":"%s","value":"high"}]}}\n' "$tid" "$provider" "$model" "$opt" > "$R29/$tid.json"
  bash "$HERE/../launch-record.sh" "$tid" bare "$lane" judge "t3:$tid" "$model" "$rid" high --provider "$provider" --head "$head" --branch fix/x --pr 93 >/dev/null || return 1
  mkdir -p "$V29/$qid"
  # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
  printf '# VERDICT %s - judge\n\nwriter-session: t3:%s\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 93\nmodel: %s\neffort: high\nprovider: %s\nroute_id: %s\n%s\nreason\n' \
    "$qid" "$tid" "$head" "$model" "$provider" "$rid" "${extra:+$extra$'\n'}" > "$vf"
  vsign "$qid" "$vf"
}
mkdir -p "$GO_TMP/a29-bin"
# shellcheck disable=SC2016  # the stub body must expand at run time, not here
printf '#!/usr/bin/env bash\nif [ "$#" -eq 5 ] && [ "$1" = -C ] && [ "$3 $4 $5" = "remote get-url origin" ] && [ "$(cd "$2" 2>/dev/null && pwd -P)" = "%s" ]; then\n  echo https://github.com/fixture/fx29.git\n  exit 0\nfi\nexec "%s" "$@"\n' "$(cd "$fx29" && pwd -P)" "$(command -v git)" > "$GO_TMP/a29-bin/git"
# shellcheck disable=SC2016  # the stub body must expand at run time, not here
printf '#!/usr/bin/env bash\ncase "$*" in *verify-judge-route.mjs*) printf "%%s\\n" "$*" >> "%s" ;; esac\nexec "%s" "$@"\n' "$GO_TMP/a29.log" "$(command -v node)" > "$GO_TMP/a29-bin/node"
chmod +x "$GO_TMP/a29-bin/git" "$GO_TMP/a29-bin/node"
argv29() {
  : > "$GO_TMP/a29.log"
  A29_PATH=$PATH
  export PATH="$GO_TMP/a29-bin:$PATH"
  check "$1: the fixture origin parses to a slug" \
    "$(bash -c '. "$1"; go_origin_slug "$2" --qualified' _ "$HERE/../../lib/go-gate.sh" "$fx29")" "github.com/fixture/fx29"
}
argv29_done() { export PATH=$A29_PATH; }
argv29_calls() { grep -F -- " $(sed -n 's/^route_id: //p' "$1") $2 " "$GO_TMP/a29.log" | grep -v -- --delta-ask; }
rverdict J "$W29" gpt-6.3-astra codex-t3 codex reasoningEffort || exit 1
argv29 9296-p
check "9296-p: a routed gpt-6.3-astra GO at effort high is written (exit 0, GO)" "$(go29 "$W29")" "0:go"
argv29_done
check "9296-p: admission and the strength check each verify p's route" "$(argv29_calls "$V29/J/judge.md" "$W29" | grep -c .)" "2"
check "9296-p: both carry the checkout's origin" "$(argv29_calls "$V29/J/judge.md" "$W29" | grep -c -- '--repo github.com/fixture/fx29')" "2"
check "9296-p: the strength call passes no --delta-verified" "$(argv29_calls "$V29/J/judge.md" "$W29" | tail -n 1 | grep -c -- --delta-verified)" "0"
rm -rf "$V29"
VPROVIDER=openai VMODEL=gpt-6.3-astra verdict "$ROOT29" J "**GO** for head \`$W29\`." "$KP"-1-judge-J
refused29 "9296-p2: an unrouted gpt-6.3-astra GO stays a route refusal" J "$W29" p2 "5:none" "requires a valid route_id"
rm -rf "$V29"
rverdict J "$W29" gemini-4-neon antigravity-t3 antigravity thought_level || exit 1
refused29 "9296-q: a gemini-4-neon Antigravity subscription GO stays a route refusal" J "$W29" q "5:none" "Antigravity subscription judges are disabled"
rm -rf "$V29"
VMODEL=claude-opus-5-6 verdict "$ROOT29" K "**GO** for head \`$W29\`." "$KP"-1-judge-K
j29 "$S2_29"
mkdir -p "$GO_TMP/r29-tmp"
check "9296-r: a strong GO under qid K carries a docs-only Sonnet GO under qid J (exit 0, GO)" "$(TMPDIR="$GO_TMP/r29-tmp" go29 "$S2_29")" "0:go"
check "9296-r: no go-prior.* scratch is left" "$(find "$GO_TMP/r29-tmp" -maxdepth 1 -name 'go-prior.*' | wc -l | tr -d ' ')" "0"
rm -rf "$V29"
k29 claude-opus-5-6 GO; j29 "$F29"
check "9296-r2: the classifier reads the prior's own qid and prints finding" \
  "$(cd "$fx29" && HANDOVER_DIR="$ROOT29" bash "$HERE/delta-class.sh" --qid K "$A29" "$F29" 2>/dev/null)" "finding"
check "9296-r2: a strong prior under qid K carries a Sonnet finding delta (exit 0, GO)" "$(go29 "$F29")" "0:go"
rm -rf "$V29"
k29 claude-opus-5-6 NO-GO; j29 "$F29"
weak29 "9296-r3: a NO-GO under another qid is no prior" r3 J "$F29"
rm -rf "$V29"
k29 claude-opus-5-6 GO; j29 "$W29"
weak29 "9296-r4: a strong prior under another qid does not carry a trust delta" r4 J "$W29"
rm -rf "$V29"
k29 claude-sonnet-5-5 GO; j29 "$F29"
weak29 "9296-r5: a Sonnet prior under another qid carries nothing" r5 J "$F29"
rm -rf "$V29"
rverdict K "$A29" gpt-6.3-astra codex-t3 codex reasoningEffort "finding: src/a.txt:3-4" || exit 1
j29 "$F29"
check "9296-r6: the classifier reads the routed prior's finding and prints finding" \
  "$(cd "$fx29" && HANDOVER_DIR="$ROOT29" bash "$HERE/delta-class.sh" --qid K "$A29" "$F29" 2>/dev/null)" "finding"
argv29 9296-r6
check "9296-r6: a routed gpt-6.3-astra prior under another qid carries a finding delta (exit 0, GO)" "$(go29 "$F29")" "0:go"
argv29_done
check "9296-r6: the prior's route is verified" "$([ -n "$(argv29_calls "$V29/K/judge.md" "$A29")" ] && echo verified || echo none)" "verified"
check "9296-r6: with the checkout's origin" "$(argv29_calls "$V29/K/judge.md" "$A29" | grep -cv -- '--repo github.com/fixture/fx29')" "0"
rm -rf "$V29"
VPROVIDER=openai VMODEL=gpt-6.3-astra verdict "$ROOT29" K "**GO** for head \`$A29\`." "$KP"-1-judge-K
j29 "$F29"
weak29 "9296-r7: an unrouted gpt-6.3-astra prior carries nothing" r7 J "$F29"
rm -rf "$V29"
VSIGN=0 verdict "$ROOT29" K "**GO** for head \`$W29\`." "$KP"-1-judge-K
vsign J "$V29/K/$KP-1-judge-K.md"
j29 "$S2_29"
weak29 "9296-r8: a prior signed under another qid is no prior" r8 J "$S2_29"
rm -rf "$V29"
VEXTRA=$'delta: no-op\ndelta-judged: '"$A29"$'\ndelta-class: none\ndelta-main: '"$M29"$'\n' verdict "$ROOT29" K "**GO** for head \`$W29\`." "delta-noop-$W29"
j29 "$S2_29"
weak29 "9296-r9: a signed no-op record is no prior" r9 J "$S2_29"
rm -rf "$V29"
VMODEL=claude-opus-5-6 verdict "$ROOT29" go-pr-93 "**GO** for head \`$W29\`." "chief-go-$W29"
j29 "$S2_29"
weak29 "9296-s: a chief-go record under go-pr-93 is no prior" s J "$S2_29"
rm -rf "$V29"
VMODEL=claude-opus-5-6 verdict "$ROOT29" dsk1 "**GO** for head \`$W29\`." "$KP"-1-judge-dsk1
j29 "$S2_29"
weak29 "9296-s2: a judge-desk record is no prior" s2 J "$S2_29"
rm -rf "$V29"
VMODEL=claude-unregistered verdict "$ROOT29" J "**GO** for head \`$W29\`." "$KP"-1-judge-J
weak29 "9296-t: a legacy unregistered Claude model is not strong" t J "$W29"
rm -rf "$V29"
VMODEL=claude-opus-5-6 verdict "$ROOT29" J "**GO** for head \`$W29\`." "$KP"-1-judge-J
VMODEL=claude-opus-5-6 verdict "$ROOT29" K "**NO-GO** for head \`$W29\`." "$KP"-1-judge-K
refused29 "9296-u: a strong head GO beside an unsuperseded NO-GO is refused by the veto" J "$W29" u "10:none" "holds a NO-GO for head"
rm -rf "$V29"
VMODEL=claude-fable-5-2 verdict "$ROOT29" J "**GO** for head \`$W29\`." "$KP"-1-judge-J
printf 'not json\n' > "$HOME/lane-policy.json"
weak29 "9296-v: an unreadable lane policy refuses an otherwise strong record" v J "$W29"
rm "$HOME/lane-policy.json"
rm -rf "$V29"
VPR=$'93\nroute_id: 0123456789ab' VMODEL=claude-opus-5-6 verdict "$ROOT29" K "**GO** for head \`$W29\`." "$KP"-1-judge-K
j29 "$S2_29"
check "9296-r10: the delta under the unverifiable prior classifies none" \
  "$(cd "$fx29" && HANDOVER_DIR="$ROOT29" bash "$HERE/delta-class.sh" --qid K "$W29" "$S2_29" 2>/dev/null)" "none"
weak29 "9296-r10: a Claude prior whose route cannot verify carries nothing" r10 J "$S2_29"
rm -rf "$V29"
VPR=$'93\nlane-rubric: R1-R4\nroute_id: none' VPROVIDER=openai VMODEL=gpt-6.3-astra verdict "$ROOT29" lane-pr93 "**GO** for head \`$W29\`." lane
j29 "$S2_29"
weak29 "9296-s3: a lane record is no prior" s3 J "$S2_29"
rm -rf "$V29"
W29_CAT=$(command -v cat)
mkdir -p "$GO_TMP/w29-bin"
swap29() {
  rm -f "$GO_TMP/w29-mark"
  # shellcheck disable=SC2016  # the stub body must expand at run time, not here
  printf '#!/usr/bin/env bash\nif [ "$#" -eq 1 ] && [ "$1" = "%s" ] && [ ! -e "%s" ]; then\n  "%s" "$1" && mv "%s" "%s" && : > "%s"\n  exit\nfi\nexec "%s" "$@"\n' \
    "$1" "$GO_TMP/w29-mark" "$W29_CAT" "$2" "$1" "$GO_TMP/w29-mark" "$W29_CAT" > "$GO_TMP/w29-bin/cat"
  chmod +x "$GO_TMP/w29-bin/cat"
  W29_PATH=$PATH
  export PATH="$GO_TMP/w29-bin:$PATH"
}
VMODEL=claude-opus-5-6 verdict "$ROOT29" K "**GO** for head \`$W29\`." "$KP"-1-judge-K
j29 "$S2_29"
# shellcheck disable=SC2016  # the backticks are literal verdict-line text
printf '# VERDICT J - judge\n\nwriter-session: s\nwritten-at: %s\n\n## Verdict\n\n**GO** for head `%s`.\n\nbranch: fix/x\nmodel: claude-opus-5-6\neffort: high\n\nbody\n' "$T1_29" "$S2_29" > "$V29/J/branch-only.md"
vsign J "$V29/J/branch-only.md"
check "9296-w: the unswapped control is written" "$(go29 "$S2_29")" "0:go"
VSIGN=0 VMODEL=claude-opus-5-6 verdict "$GO_TMP/w29-src" J "**GO** for head \`$S2_29\`." swap
swap29 "$V29/J/$KP-1-judge-J.md" "$GO_TMP/w29-src/$VSCOPE/verdicts/J/swap.md"
weak29 "9296-w: a head file swapped after admission's snapshot adds no strength" w J "$S2_29"
export PATH=$W29_PATH
contains "9296-w: refused before any prior is considered" "$(cat "$GO_TMP/go29.w.err")" "no signed verdict for this head survives a second read"
check "9296-w: the swap happened mid-run" "$([ -e "$GO_TMP/w29-mark" ] && echo swapped || echo not)" "swapped"
rm -rf "$V29"
fx29_git checkout -q -b q29 "$W29"
printf 'q\n' >> "$fx29/docs/c.md"; fx29_git add -A && fx29_git commit -qm q
Q29=$(fx29_git rev-parse HEAD)
fx29_git checkout -q -b c29 "$A29"
printf 'x\n' > "$fx29/scripts/ci/w.sh"; fx29_git add -A && fx29_git commit -qm c
C29W=$(fx29_git rev-parse HEAD)
fx29_git checkout -q -b d29 "$C29W"
printf 'd\n' >> "$fx29/docs/c.md"; fx29_git add -A && fx29_git commit -qm d
D29W=$(fx29_git rev-parse HEAD)
ready_pass_ledger "$fx29" "$D29W"
VMODEL=claude-opus-5-6 verdict "$ROOT29" K "**GO** for head \`$A29\`." "$KP"-1-judge-K
VMODEL=claude-sonnet-5-6 verdict "$ROOT29" K "**GO** for head \`$C29W\`." "$KP"-1-judge-K2
j29 "$D29W"
VEXTRA=$'delta: no-op\ndelta-judged: '"$C29W"$'\ndelta-class: none\ndelta-main: '"$M29"$'\n' verdict "$GO_TMP/r11-src" K "**GO** for head \`$A29\`." swap
swap29 "$V29/K/$KP-1-judge-K.md" "$GO_TMP/r11-src/$VSCOPE/verdicts/K/swap.md"
mkdir -p "$GO_TMP/r11-tmp"
TMPDIR="$GO_TMP/r11-tmp" weak29 "9296-r11: a prior swapped for a no-op is classified from the bytes go.sh read" r11 J "$D29W"
export PATH=$W29_PATH
check "9296-r11: no go-prior.* scratch is left" "$(find "$GO_TMP/r11-tmp" -maxdepth 1 -name 'go-prior.*' | wc -l | tr -d ' ')" "0"
check "9296-r11: the swap happened mid-run" "$([ -e "$GO_TMP/w29-mark" ] && echo swapped || echo not)" "swapped"
check "9296-r11: the swapped tree would classify none under --qid" \
  "$(cd "$fx29" && HANDOVER_DIR="$ROOT29" bash "$HERE/delta-class.sh" --qid K "$A29" "$D29W" 2>/dev/null)" "none"
rm -rf "$V29"
VMODEL=claude-opus-5-6 verdict "$ROOT29" J "**GO** for head \`$W29\`." a-judge
VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$W29\`." b-judge
check "9296-x1: an Opus then a Sonnet head GO is written" "$(go29e J "$W29" x1)" "0:go"
rm -rf "$V29"
VMODEL=claude-sonnet-5-6 verdict "$ROOT29" J "**GO** for head \`$W29\`." a-judge
VMODEL=claude-opus-5-6 verdict "$ROOT29" J "**GO** for head \`$W29\`." b-judge
check "9296-x2: a Sonnet then an Opus head GO is written" "$(go29e J "$W29" x2)" "0:go"
rm -rf "$V29"
VMODEL=claude-opus-5-6 verdict "$ROOT29" K "**GO** for head \`$W29\`." "$KP"-1-judge-K
j29 "$S2_29"
chmod 000 "$V29/K/$KP-1-judge-K.md"
if [ -r "$V29/K/$KP-1-judge-K.md" ]; then
  echo "  skip 9296-y: chmod 000 leaves the record readable here"
else
  rc=0; bash -c '. "$1"; go_pr_qids "$2" 93 "$3"' _ "$HERE/../../lib/go-gate.sh" "$V29" "$S2_29" >/dev/null 2>&1 || rc=$?
  check "9296-y: go_pr_qids cannot list this tree (status 2)" "$rc" "2"
  refused29 "9296-y: an unlistable verdict directory refuses a weak head" J "$S2_29" y "10:none" "cannot read the verdict directory"
  contains "9296-y: names the prior-listing context" "$(cat "$GO_TMP/go29.y.err")" "cannot list the PR's verdict qids to find an earlier strong GO"
fi
chmod 600 "$V29/K/$KP-1-judge-K.md"
rm -rf "$V29"
unset HIMMEL_ROUTE_LEDGER T3_SEND_BIN HIMMEL_POLICY_FOLLOWS_HOME HIMMEL_LANE_POLICY_PATH
export HIMMELCTL_CACHE_DIR=$R29_CACHE
VPR=
fi

if _part c || _part d; then
cd "$READY_REPO" || { echo "FAIL: cd $READY_REPO" >&2; exit 1; }
fi

if _part c; then
GDIR30="$GO_TMP/root30"; mkdir -p "$GDIR30"
KEYED30='fix(x): ['"$KP"'-1] a partial change'
go30() {
    local title="$1" body="$2"; shift 2
    if [ "$body" = "-" ]; then
        READY_STUB_HEAD="$SHA" READY_STUB_TITLE="$title" HANDOVER_DIR="$GDIR30" bash "$SCRIPT" "$@" 2>&1
    else
        READY_STUB_HEAD="$SHA" READY_STUB_TITLE="$title" READY_STUB_BODY="$body" HANDOVER_DIR="$GDIR30" bash "$SCRIPT" "$@" 2>&1
    fi
}
rc=0; out="$(go30 "$KEYED30" - --contract no 77 "$SHA")" || rc=$?
check    "8918 b-go: contract no and no remainder in the body -> exit 0" "$rc" "0"
check    "8918 b-go: the GO path last" "${out##*$'\n'}" "$GDIR30/.locks/go/77.$SHA"
rm -rf "$GDIR30"; mkdir -p "$GDIR30"
rc=0; out="$(go30 "$KEYED30" $'## Ticket coverage\n- ask: done\n\nRemaining: the docs follow\n\nRED then GREEN: the new row failed before the change\n' --contract no 77 "$SHA" 2>/dev/null)" || rc=$?
check    "8918 b2: contract no with a Remaining line -> exit 0" "$rc" "0"
check    "8918 b2: the GO path last" "${out##*$'\n'}" "$GDIR30/.locks/go/77.$SHA"
rm -rf "$GDIR30"; mkdir -p "$GDIR30"
rc=0; out="$(go30 "$KEYED30" - --contract yes 77 "$SHA" 2>/dev/null)" || rc=$?
check    "8918 b3: contract yes with no remainder -> exit 0" "$rc" "0"
rm -rf "$GDIR30"; mkdir -p "$GDIR30"
rc=0; out="$(go30 'fix(x): no ticket key in this title' - --contract no 77 "$SHA")" || rc=$?
contains "8918 b5: an unkeyed title is not a partial merge" "$out" "[PASS] 17. partial-merge remainder: not applicable"
check    "8918 b5: an unkeyed title is refused by item 23 -> exit 4" "$rc|$(printf '%s\n' "$out" | grep '^\[FAIL\]')" "4|[FAIL] 23. ticket key: no ticket key in the title (put the ticket key in the PR title as [KEY])
[FAIL] 25e. no ticket key"
rm -rf "$GDIR30"; mkdir -p "$GDIR30"
rc=0; out="$(go30 "$KEYED30" - 77 "$SHA")" || rc=$?
check    "8918 b6: a keyed title and no --contract -> exit 4" "$rc" "4"
contains "8918 b6: says to name the contract" "$out" "--contract yes|no"
check    "8918 b6: nothing written" "$(find "$GDIR30" -type f ! -path '*/.locks/interaction/*' | wc -l | tr -d ' ')" "0"
rm -rf "$GDIR30"; mkdir -p "$GDIR30"
rc=0; out="$(go30 "$KEYED30" - --fix-main-red 4242 77 "$SHA")" || rc=$?
check    "9613: --fix-main-red on a keyed title and no --contract -> exit 0" "$rc" "0"
check    "9613: the fix-GO is written" "$(find "$GDIR30" -type f -name "fix-main-red.77.$SHA.4242" | wc -l | tr -d ' ')" "1"
rc=0; out="$(go30 "$KEYED30" - --contract maybe 77 "$SHA")" || rc=$?
check    "8918: --contract maybe -> exit 2" "$rc" "2"
rc=0; out="$(go30 "$KEYED30" - --contract yes --contract no 77 "$SHA")" || rc=$?
check    "8918: --contract twice -> exit 2" "$rc" "2"
rc=0; out="$(go30 "$KEYED30" - --contract no --repo o/f --trust-reviewed J1 77 "$SHA")" || rc=$?
check    "8918: --contract with --repo -> exit 2" "$rc" "2"
fi

if _part c || _part d; then
S31="$GO_TMP/s31"; GDIR31="$GO_TMP/root31"; Q31="$GO_TMP/quota31"
rm -rf "$S31"; mkdir -p "$S31/scripts/handover/chief-kit" "$S31/scripts/cr"
git init -q "$S31"
cp "$SCRIPT" "$S31/scripts/handover/chief-kit/go.sh"
cp "$HERE/../reply-readback.sh" "$S31/scripts/handover/reply-readback.sh"
cp "$HERE/reply-readback.sh" "$S31/scripts/handover/chief-kit/reply-readback.sh"
cp -R "$HERE/../../lib" "$S31/scripts/lib"
cp "$HERE/../../cr/anchor-handoff.sh" "$S31/scripts/cr/anchor-handoff.sh"
# shellcheck disable=SC2016  # the stub bodies must expand at run time, not here
{
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "${READY_CHECK_LIVE_VERIFY-absent}" > "${0%/*}/live.seen"' 'sleep "${STUB_RC_SLEEP:-0}"' 'echo "stub ready-check output"' 'echo "${STUB_PROOF_LINE-REFACTOR-PROOF: no}"' 'exit "${STUB_RC_READY:-0}"' > "$S31/scripts/handover/chief-kit/ready-check.sh"
printf '%s\n' '#!/usr/bin/env bash' 'echo "stub cr-disposition output"' 'exit "${STUB_RC_DISP:-0}"' > "$S31/scripts/handover/chief-kit/cr-disposition.sh"
printf '%s\n' '#!/usr/bin/env bash' 'sleep "${STUB_WV_SLEEP:-0}"' 'exit 0' > "$S31/scripts/handover/chief-kit/write-verdict.sh"
}
mkdir -p "$S31/bin"
# shellcheck disable=SC2016  # the stub body must expand at run time, not here
printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in *"/.locks/go/.go."*) [ -z "${STUB_MKTEMP_MARK:-}" ] || echo hit > "$STUB_MKTEMP_MARK"; [ -z "${STUB_MKTEMP_SLEEP:-}" ] || sleep "$STUB_MKTEMP_SLEEP" ;; esac' 'exec /usr/bin/mktemp "$@"' > "$S31/bin/mktemp"
chmod +x "$S31/bin/mktemp"
go31() {
    (cd "$S31" && PATH="$S31/bin:$PATH" GO_PRED_CHECK="$HERE/chain-plan-core.sh" HANDOVER_DIR="$GDIR31" HIMMEL_QUOTA_DIR="${Q31_DIR:-$Q31}" bash "$S31/scripts/handover/chief-kit/go.sh" "$@" 2>&1)
}
fresh31() { rm -rf "$GDIR31" "$Q31"; mkdir -p "$GDIR31"; }
gofiles31() { find "$GDIR31/.locks/go" -type f ! -name '.go.*' 2>/dev/null | wc -l | tr -d ' '; }
fi

if _part c; then
fresh31
rc=0; out=$(STUB_RC_DISP=2 go31 77 "$SHA") || rc=$?
check    "9479 T3 RED: cr-disposition check rc 2 -> exit 11 (a false finding was exit 9)" "$rc" "11"
check    "9479 T3: cr-disposition rc 2 writes no GO" "$(gofiles31)" "0"

fresh31
rc=0; out=$(STUB_PROOF_LINE="" go31 77 "$SHA") || rc=$?
check    "13383 a missing REFACTOR-PROOF line refuses a plain GO (exit 8)" "$rc" "8"
check    "13383 a missing REFACTOR-PROOF line writes no GO" "$(gofiles31)" "0"

for rc31 in 2 3 96 124 127 137; do
    fresh31
    rc=0; out=$(STUB_RC_READY=$rc31 go31 77 "$SHA") || rc=$?
    check    "9479 I3: ready-check rc $rc31 -> exit 11" "$rc" "11"
    check    "9479 I3: ready-check rc $rc31 writes no GO" "$(gofiles31)" "0"
    contains "9479 I3: ready-check rc $rc31 prints the callee text" "$out" "stub ready-check output"
    check    "9479 I8: ready-check rc $rc31 prints no false verdict" "$(printf '%s\n' "$out" | grep -c 'did not PASS\|no valid disposition')" "0"
    fresh31
    rc=0; out=$(STUB_RC_DISP=$rc31 go31 77 "$SHA") || rc=$?
    check    "9479 I3: cr-disposition rc $rc31 -> exit 11" "$rc" "11"
    check    "9479 I3: cr-disposition rc $rc31 writes no GO" "$(gofiles31)" "0"
    contains "9479 I3: cr-disposition rc $rc31 prints the callee text" "$out" "stub cr-disposition output"
    check    "9479 I8: cr-disposition rc $rc31 prints no false finding" "$(printf '%s\n' "$out" | grep -c 'did not PASS\|no valid disposition')" "0"
done

fresh31
rc=0; out=$(STUB_RC_READY=1 go31 77 "$SHA") || rc=$?
check    "9479: a real ready-check fail (rc 1) is still exit 4" "$rc" "4"
check    "9479: exit 4 writes no GO" "$(gofiles31)" "0"
fresh31
rc=0; out=$(STUB_RC_DISP=1 go31 77 "$SHA") || rc=$?
check    "9479: a real finding (cr-disposition rc 1) is still exit 9" "$rc" "9"
contains "9479: exit 9 keeps the finding text" "$out" "no valid disposition"
check    "9479: exit 9 writes no GO" "$(gofiles31)" "0"
fresh31
rc=0; out=$(go31 77 "$SHA") || rc=$?
check    "9479: both callees rc 0 -> exit 0" "$rc" "0"
check    "9479: both callees rc 0 -> a GO" "$(gofiles31)" "1"

seen31="$S31/scripts/handover/chief-kit/live.seen"
fresh31; rm -f "$seen31"
rc=0; out=$(unset READY_CHECK_LIVE_VERIFY; go31 77 "$SHA") || rc=$?
check    "P26 an approval hands the ready check 0" "$(cat "$seen31" 2>/dev/null)" "0"
check    "P26 an approval with no live setting -> exit 0" "$rc" "0"
check    "P26 an approval with no live setting writes one GO" "$(gofiles31)" "1"
fresh31; rm -f "$seen31"
rc=0; out=$(READY_CHECK_LIVE_VERIFY=1 go31 77 "$SHA") || rc=$?
check    "P26 a 1 in the caller's environment is not handed on" "$(cat "$seen31" 2>/dev/null)" "0"
check    "P26 an approval with a live setting of 1 -> exit 0" "$rc" "0"
check    "P26 an approval with a live setting of 1 writes one GO" "$(gofiles31)" "1"

fresh31
rc=0; out=$(STUB_GH_RL=1 go31 77 "$SHA") || rc=$?
check    "9479 I4: a refused repo view -> exit 11" "$rc" "11"
check    "9479 I4: a refused repo view writes no GO" "$(gofiles31)" "0"
contains "9479 I4: a refused repo view names the rate limit" "$out" "QUOTA-PAUSE"
check    "9479 I8: a refused repo view prints no false cause" "$(printf '%s\n' "$out" | grep -c 'cannot resolve this repo')" "0"
check    "9479 I4: a refused repo view leaves one marker keyed <pr>.<head>" "$(find "$Q31/blocked" -type f -name "77.$SHA" 2>/dev/null | wc -l | tr -d ' ')" "1"
contains "9479 I4: the marker names the reason" "$(cat "$Q31/blocked/77.$SHA" 2>/dev/null)" "reason=rate-limit"
fresh31
rc=0; out=$(STUB_GH_REPO_VIEW_FAIL=1 go31 77 "$SHA") || rc=$?
check    "9479: an empty repo view with no refusal stays exit 1" "$rc" "1"
check    "9479 I4: a usage-like empty repo view leaves no marker" "$(find "$Q31/blocked" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
fresh31
: > "$Q31" || exit 1
rc=0; out=$(STUB_GH_RL=1 Q31_DIR="$Q31/quota" go31 77 "$SHA") || rc=$?
check    "9479 I4: an unwritable quota dir leaves the exit unchanged (11)" "$rc" "11"

fresh31
rc=0; out=$(STUB_RC_SLEEP=20 GO_DEADLINE=2 go31 77 "$SHA") || rc=$?
check    "9479: GO_DEADLINE cut before the mv -> exit 11" "$rc" "11"
check    "9479: a cut before the mv writes no GO" "$(gofiles31)" "0"
check    "11402: a cut with no timed-out read leaves no stall marker" "$(find "$Q31/blocked" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
contains "9479: a cut names GO_DEADLINE" "$out" "GO_DEADLINE"
contains "11402: a cut names the local work" "$out" "no GitHub read had timed out"
check    "11402: a cut prints no GH-STALL line" "$(printf '%s\n' "$out" | grep -c GH-STALL)" "0"
fresh31
GO_TIMEOUT31="$(command -v timeout)"  # gnu-ok: Linux-only kit
mkdir -p "$S31/tbin"
# shellcheck disable=SC2016  # the stub body must expand at run time, not here
printf '#!/usr/bin/env bash\ncase " $* " in *"/go.sh "*) printf "%%s\\n" "$3" >> "%s/bounds" ;; esac\nexec "%s" "$@"\n' "$S31/tbin" "$GO_TIMEOUT31" > "$S31/tbin/timeout"
chmod +x "$S31/tbin/timeout"
rc=0; out=$(PATH="$S31/tbin:$PATH" go31 77 "$SHA") || rc=$?
check    "11402: the default bound is 570 s, ready-check's 450 s and 120 s more" "$rc|$(cat "$S31/tbin/bounds" 2>/dev/null)" "0|570"
fresh31; rm -f "$S31/tbin/bounds"
rc=0; out=$(_CHIEF_RELAY_UNTIL="$(($(date +%s) + 240))" PATH="$S31/tbin:$PATH" go31 77 "$SHA") || rc=$?
gd_seen=$(cat "$S31/tbin/bounds" 2>/dev/null)
check    "11402 F2: in the waiter's relay go.sh ends 30 s before it" "$rc $([ "${gd_seen:-0}" -ge 200 ] && [ "${gd_seen:-0}" -le 210 ] && echo inside || echo "bound $gd_seen")" "0 inside"
fresh31
rc=0; out=$(_CHIEF_RELAY_UNTIL="$(($(date +%s) + 34))" STUB_RC_SLEEP=12 go31 77 "$SHA") || rc=$?
check    "11402 F2: no GO is written in the last 30 s of a relay" "$rc $(gofiles31)" "11 0"
contains "11402 F2: and nothing was judged" "$out" "left in the chief waiter's relay; no GitHub read had timed out; the local work was slow or hung, or a GitHub read was still waiting. Nothing was judged, no GO written"
fresh31
relay31=$(($(date +%s) + 60))
rc=0; out=$(_CHIEF_RELAY_UNTIL="$relay31" STUB_WV_SLEEP=70 go31 77 "$SHA") || rc=$?
check    "11402 F2: after a written GO go.sh returns with time left to deliver it" "$rc $(gofiles31) $([ $((relay31 - $(date +%s))) -ge 15 ] && echo left || echo none)" "0 1 left"
fresh31
rc=0; out=$(_CHIEF_RELAY_UNTIL="$(($(date +%s) + 20))" go31 77 "$SHA") || rc=$?
check    "11402 F2: a relay with no time left writes no GO" "$rc $(gofiles31)" "11 0"
fresh31
rc=0; out=$(STUB_WV_SLEEP=60 GO_DEADLINE=8 go31 77 "$SHA") || rc=$?
check    "9479: GO_DEADLINE cut after the mv -> exit 0" "$rc" "0"
check    "9479: a cut after the mv leaves the GO standing" "$(gofiles31)" "1"
contains "9479: a cut after the mv still prints the GO path" "$out" "$GDIR31/.locks/go/77.$SHA"
check    "9479: a cut after the mv leaves no marker" "$(find "$Q31/blocked" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"

fresh31
kc_t0=$SECONDS
kc_rc=0
(cd "$S31" && PATH="$S31/bin:$PATH" HANDOVER_DIR="$GDIR31" HIMMEL_QUOTA_DIR="$Q31" STUB_RC_SLEEP=10 GO_DEADLINE=30 timeout -k 5 3 bash "$S31/scripts/handover/chief-kit/go.sh" --contract yes 77 "$SHA" > /dev/null 2>&1) || kc_rc=$?  # gnu-ok: Linux-only kit
kc_took=$((SECONDS - kc_t0))
sleep 9
check    "9479: an outer timeout ends go.sh (exit 124)" "$kc_rc" "124"
check    "9479: an outer timeout returns within the bound (took ${kc_took}s)" "$([ "$kc_took" -le 8 ] && echo yes || echo no)" "yes"
check    "9479: a cancelled go.sh writes no GO after its callee would have finished" "$(gofiles31)" "0"
check    "9479: a cancelled go.sh leaves no orphan" "$(pgrep -f "$S31/scripts/handover/chief-kit/go.sh" | wc -l | tr -d ' ')" "0"

fresh31
rm -f "$GO_TMP/mk31"
rc=0; out=$(STUB_MKTEMP_MARK="$GO_TMP/mk31" STUB_MKTEMP_SLEEP=20 GO_DEADLINE=8 go31 77 "$SHA") || rc=$?
check    "9479: the run reached the GO write before the cut" "$([ -f "$GO_TMP/mk31" ] && echo yes || echo no)" "yes"
check    "9479: a cut between the sentinel and the mv -> exit 11" "$rc" "11"
check    "9479: a cut between the sentinel and the mv writes no GO" "$(gofiles31)" "0"
fresh31
mkdir -p "$GDIR31/.locks/go"
printf 'pr=77\nhead=%s\nat=2000-01-01T00:00:00Z\n' "$SHA" > "$GDIR31/.locks/go/77.$SHA"
cp "$GDIR31/.locks/go/77.$SHA" "$GO_TMP/old-go31"
rm -f "$GO_TMP/mk31"
rc=0; out=$(STUB_MKTEMP_MARK="$GO_TMP/mk31" STUB_MKTEMP_SLEEP=20 GO_DEADLINE=8 go31 77 "$SHA") || rc=$?
check    "9479: the run reached the GO write before the cut" "$([ -f "$GO_TMP/mk31" ] && echo yes || echo no)" "yes"
check    "9479: an older GO at the same path does not stand in for a cut run (exit 11)" "$rc" "11"
check    "9479: the older GO is left as it was" "$(cmp -s "$GDIR31/.locks/go/77.$SHA" "$GO_TMP/old-go31" && echo same || echo changed)" "same"
fi

if _part d; then
victim31="$GO_TMP/victim31"
fresh31
printf 'keep\n' > "$victim31"
rc=0; out=$(_GO_SENTINEL="$victim31" GO_DEADLINE=0 go31 77 "$SHA") || rc=$?
check    "9479: an unarmed run ignores an inherited _GO_SENTINEL (exit 0)" "$rc" "0"
check    "9479: the inherited _GO_SENTINEL file is untouched" "$(cat "$victim31")" "keep"
fresh31
rc=0; out=$(_GO_ARMED=1 _GO_SENTINEL="$victim31" go31 77 "$SHA") || rc=$?
check    "9479: an armed child refuses a sentinel outside go-sentinel.* in TMPDIR (exit 0)" "$rc" "0"
check    "9479: the foreign sentinel file is untouched" "$(cat "$victim31")" "keep"
fresh31
sd31="$GO_TMP/sd31"; mkdir -p "$sd31"
ln -s "$victim31" "$sd31/go-sentinel.link"
rc=0; out=$(_GO_ARMED=1 _GO_SENTINEL="$sd31/go-sentinel.link" TMPDIR="$sd31" go31 77 "$SHA") || rc=$?
check    "9479: an armed child refuses a symlinked sentinel (exit 0)" "$rc" "0"
check    "9479: the symlink target is untouched" "$(cat "$victim31")" "keep"

fresh31
ki_t0=$SECONDS
ki_rc=0
(cd "$S31" && PATH="$S31/bin:$PATH" HANDOVER_DIR="$GDIR31" HIMMEL_QUOTA_DIR="$Q31" STUB_RC_SLEEP=10 GO_DEADLINE=30 timeout -s INT -k 5 3 bash "$S31/scripts/handover/chief-kit/go.sh" --contract yes 77 "$SHA" > /dev/null 2>&1) || ki_rc=$?  # gnu-ok: Linux-only kit
ki_took=$((SECONDS - ki_t0))
sleep 9
check    "9479: an outer INT ends go.sh (exit 124)" "$ki_rc" "124"
check    "9479: an outer INT returns within the bound (took ${ki_took}s)" "$([ "$ki_took" -le 8 ] && echo yes || echo no)" "yes"
check    "9479: an interrupted go.sh writes no GO after its callee would have finished" "$(gofiles31)" "0"

fresh31
gs_rc=0
gs_out=$(cd "$S31" && PATH="$S31/bin:$PATH" GO_PRED_CHECK="$HERE/chain-plan-core.sh" HANDOVER_DIR="$GDIR31" HIMMEL_QUOTA_DIR="$Q31" STUB_WV_SLEEP=20 GO_DEADLINE=60 timeout -k 5 3 bash "$S31/scripts/handover/chief-kit/go.sh" --contract yes 77 "$SHA" 2>/dev/null) || gs_rc=$?  # gnu-ok: Linux-only kit
check    "9479: a cancel after the GO is written is still what the outer timeout reports (exit 124)" "$gs_rc" "124"
check    "9479: a cancel after the GO is written still prints the GO path" "$gs_out" "$GDIR31/.locks/go/77.$SHA"
check    "9479: a cancel after the GO is written leaves the GO standing" "$(gofiles31)" "1"

fresh31
(cd "$S31" && exec env PATH="$S31/bin:$PATH" HANDOVER_DIR="$GDIR31" HIMMEL_QUOTA_DIR="$Q31" STUB_RC_SLEEP=8 GO_DEADLINE=60 bash "$S31/scripts/handover/chief-kit/go.sh" --contract yes 77 "$SHA" > /dev/null 2>&1) &
sk_pid=$!
sleep 3
kill -9 "$sk_pid" 2>/dev/null
wait "$sk_pid" 2>/dev/null
sleep 11
check    "9479: a SIGKILLed go.sh leaves no GO written by its orphaned child" "$(gofiles31)" "0"

VPR=93; rm -rf "$V29"
go34() {
  local r=0
  ( cd "$fx29" && HIMMEL_REPO="$fx29" READY_STUB_HEAD="$1" HANDOVER_DIR="$ROOT29" bash "$SCRIPT" --contract yes 93 "$1" >/dev/null 2>&1 ) || r=$?
  printf '%s:%s' "$r" "$([ -e "$ROOT29/.locks/go/93.$1" ] && echo go || echo none)"
  rm -f "$ROOT29/.locks/go/93.$1"
}
check "11770-a: the plain GO at B with no verdict is written" "$(go34 "$B29")" "0:go"
verdict "$ROOT29" K "**NO-GO** for head \`$B29\`." "$KP"-1-judge-K
check "11770-b: a judge NO-GO at the head refuses the plain GO (exit 10, no GO)" "$(go34 "$B29")" "10:none"
rm -rf "$V29"
hv29 K judge "**NO-GO** for head \`$B29\`." "$T1_29" "nogo-cause: ci"
hv29 J judge "**GO** for head \`$B29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
check "11770-c: a real GO at the head written after K's ci NO-GO and naming it supersedes it" "$(go34 "$B29")" "0:go"
hv29 J judge "**GO** for head \`$B29\`." "$T2_29" ""
check "11770-c2: a later real GO at the head that names nothing does not (exit 10, no GO)" "$(go34 "$B29")" "10:none"
hv29 K judge "**NO-GO** for head \`$B29\`." "$T1_29" "nogo-cause: defect"
hv29 J judge "**GO** for head \`$B29\`." "$T2_29" "supersedes: K/judge:$(sha29 "$V29/K/judge.md")"
check "12771: a newer signed GO naming a defect still refuses the plain GO" "$(go34 "$B29")" "10:none"
rm -rf "$V29"
VWRITTEN=$T2_29 verdict "$ROOT29" K "**NO-GO** for head \`$B29\`." "$KP"-1-judge-K
VWRITTEN=$T1_29 verdict "$ROOT29" J "**GO** for head \`$B29\`." "$KP"-1-judge-J
check "11770-d: a NO-GO written after the head's GO refuses (exit 10, no GO)" "$(go34 "$B29")" "10:none"
rm -rf "$V29"
VWRITTEN=$T1_29 verdict "$ROOT29" K "**NO-GO** for head \`$A29\`." "$KP"-1-judge-K
VWRITTEN=$T2_29 verdict "$ROOT29" J "**GO** for head \`$B29\`." "$KP"-1-judge-J
check "11770-e: a NO-GO at A and a later GO at B allow the plain GO at B" "$(go34 "$B29")" "0:go"
check "11770-f: ...and refuse it at A (exit 10, no GO)" "$(go34 "$A29")" "10:none"
rm -rf "$V29"


go56() {
  local r=0
  ( cd "$fx29" && HIMMEL_REPO="$fx29" READY_STUB_HEAD="$B29" HANDOVER_DIR="$ROOT29" bash "$SCRIPT" --contract yes "$@" 93 "$B29" >/dev/null 2>"$GO_TMP/go56.err" ) || r=$?
  printf '%s:%s' "$r" "$([ -e "$ROOT29/.locks/go/93.$B29" ] && echo go || echo none)"
  rm -f "$ROOT29/.locks/go/93.$B29"
}
rm -rf "$V29"
hv29 K judge "**NO-GO** for head \`$A29\`." "$T1_29" ""
check    "11956-G1: a NO-GO at A refuses the plain GO at B" "$(go56)" "10:none"
contains "11956-G1: the refusal names K" "$(cat "$GO_TMP/go56.err")" "verdict K holds a NO-GO for the earlier head"
hv29 J judge "**GO** for head \`$B29\`." "$T2_29" ""
check    "11956-G2: a judge GO at B clears it" "$(go56 --trust-reviewed J)" "0:go"
rm -rf "$V29"
check    "11956-G3: no NO-GO, the plain GO is written" "$(go56)" "0:go"
git clone -q "$fx29" "$GO_TMP/clone56"
Q56=$(git -C "$GO_TMP/clone56" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit-tree -p "$A29" -m q "$A29^{tree}")
hv29 K judge "**NO-GO** for head \`$Q56\`." "$T1_29" ""; hv29 J judge "**GO** for head \`$B29\`." "$T2_29" ""
check    "11956-G4: a NO-GO at a missing commit refuses" "$(go56 --trust-reviewed J)" "10:none"
contains "11956-G4: the order cannot be told" "$(cat "$GO_TMP/go56.err")" "cannot tell whether"
fx29_git fetch -q "$GO_TMP/clone56" "$Q56"
check    "11956-G5: after the fetch the GO at B covers it" "$(go56 --trust-reviewed J)" "0:go"
rm -rf "$V29"; mkdir -p "$GO_TMP/shim56"
hv29 L judge "**NO-GO** for head \`$B29\`." "$T3_29" ""; rm -rf "$GO_TMP/land56"; mv "$V29" "$GO_TMP/land56"
hv29 K judge "**NO-GO** for head \`$A29\`." "$T1_29" ""; hv29 J judge "**GO** for head \`$B29\`." "$T2_29" ""
printf '#!/usr/bin/env bash\ncase "$*" in *"merge-base --is-ancestor %s %s") [ ! -d "%s" ] || { cp -R "%s"/. "%s"/; rm -rf "%s"; } ;; esac\nexec "%s" "$@"\n' \
  "$B29" "$A29" "$GO_TMP/land56" "$GO_TMP/land56" "$V29" "$GO_TMP/land56" "$(command -v git)" > "$GO_TMP/shim56/git"; chmod +x "$GO_TMP/shim56/git"
check    "11956-G6: a NO-GO landing at B during the order question about A refuses" "$(PATH="$GO_TMP/shim56:$PATH" go56)" "10:none"
check    "11956-G6: the record landed" "$([ -d "$GO_TMP/land56" ] && echo waiting || echo landed)" "landed"
rm -rf "$V29"
hv29 L judge "**NO-GO** for head \`$A29\`." "$T3_29" ""; mv "$V29" "$GO_TMP/land56"
hv29 K judge "**NO-GO** for head \`$P29\`." "$T1_29" ""; hv29 J judge "**GO** for head \`$A29\`." "$T2_29" ""
sed "s/$B29 $A29/$B29 $P29/" "$GO_TMP/shim56/git" > "$GO_TMP/shim56/git.new"; mv "$GO_TMP/shim56/git.new" "$GO_TMP/shim56/git"; chmod +x "$GO_TMP/shim56/git"
check    "11956-G7 control: J's GO at A covers the NO-GO at its parent" "$(go56)" "0:go"
check    "11956-G7: a NO-GO landing at A during the order question about its parent refuses" "$(PATH="$GO_TMP/shim56:$PATH" go56)" "10:none"
contains "11956-G7: L landed and is named" "$(cat "$GO_TMP/go56.err")" "verdict L holds a NO-GO for the earlier head ${A29:0:8}"
rm -rf "$V29"
fi

echo "---"
if [ "$fails" -eq 0 ]; then
  echo "PASS - test-go-gates.sh part $PART"
  exit 0
else
  echo "FAIL - test-go-gates.sh part $PART ($fails failure(s))"
  exit 1
fi
