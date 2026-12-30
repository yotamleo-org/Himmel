#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2034,SC2153,SC2154  # A && B || C is intentional in check()/contains(); GO_TMP, fails, check, ROOT* ... come from testlib-go.sh
# scripts/handover/chief-kit/test-go-carry.sh - go.sh and an approval carried by a `delta: no-op` record (7637, 12812).
# Promise: go.sh signs over a carried approval only where the delta since the judged head is a clean merge of main, and writes that record itself only for a strong judge and a main that touched none of the change's files.
# Platform guard: POSIX bash 3.2+.
KP=HIMMEL
set -uo pipefail

# shellcheck source=scripts/handover/chief-kit/testlib-go.sh
# shellcheck disable=SC1091
. "$(dirname "$0")/testlib-go.sh"

ROOT27="$GO_TMP/root27"; mkdir -p "$ROOT27"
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
VPR=91
VEXTRA=$'finding: src/a.txt:3-4\n' verdict "$ROOT27" q27 "**GO** for head \`$J27\`." "$KP"-1-judge-q27
go27() {
  ( cd "$fx27" && HIMMEL_REPO="$fx27" READY_STUB_HEAD="$1" HANDOVER_DIR="$ROOT27" bash "$SCRIPT" --contract yes --trust-reviewed q27 91 "$1" >/dev/null 2>&1 )
}
VEXTRA=$'delta: no-op\ndelta-judged: '"$J27"$'\ndelta-class: none\ndelta-main: '"$M27"$'\n' verdict "$ROOT27" q27 "**GO** for head \`$N27t\`." "delta-noop-$N27t"
rc=0; go27 "$N27t" || rc=$?
check "7637: a no-op verdict for a trust-path delta is refused (exit 10)" "$rc" "10"
check "7637: ...and no GO file is written" "$([ -e "$ROOT27/.locks/go/91.$N27t" ] && echo yes || echo no)" "no"
VEXTRA=$'delta: no-op\ndelta-judged: '"$J27"$'\ndelta-class: none\ndelta-main: '"$M27"$'\n' verdict "$ROOT27" q27 "**GO** for head \`$N27d\`." "delta-noop-$N27d"
rc=0; go27 "$N27d" || rc=$?
check "7637: a no-op verdict for a none delta is accepted" "$rc" "0"
verdict "$ROOT27" q27 "**GO** for head \`$N27t\`." "$KP"-1-judge-q27-trust
rc=0; go27 "$N27t" || rc=$?
check "7637: a real judge GO beside the no-op carries the trust delta" "$rc" "0"
rm -f "$ROOT27/.locks/go/91.$N27t" "$ROOT27/$VSCOPE/verdicts/q27/$KP-1-judge-q27-trust.md"
VEXTRA=$'delta: no-op\ndelta-judged: nothex\n' verdict "$ROOT27" q27 "**GO** for head \`$N27t\`." "delta-noop-$N27t"
rc=0; go27 "$N27t" || rc=$?
check "7637: a no-op naming no judged head is refused" "$rc" "10"
# shellcheck disable=SC2016  # the backticks are literal verdict-line text
printf '# VERDICT q27 - forged\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 91\n' "$N27t" > "$ROOT27/$VSCOPE/verdicts/q27/forged-unsigned.md"
VEXTRA=$'delta: no-op\ndelta-judged: '"$J27"$'\ndelta-class: none\ndelta-main: '"$M27"$'\n' verdict "$ROOT27" q27 "**GO** for head \`$N27t\`." "delta-noop-$N27t"
rc=0; go27 "$N27t" || rc=$?
check "7637: an unsigned GO sibling beside a no-op over a trust delta is refused (exit 5)" "$rc" "5"
VPR=

fx29="$GO_TMP/fx29"
git init -q -b main "$fx29"
fx29_git() { git -C "$fx29" -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }
fx29_put() { mkdir -p "$fx29/${1%/*}"; printf '%s\n' "$2" >> "$fx29/$1"; fx29_git add -A && fx29_git commit -qm "$1 $2"; }
fx29_put scripts/ci/ci-trust-paths.txt '^scripts/ci/'
fx29_put docs/conf.txt one
ready_pass_origin "$fx29" "$(fx29_git rev-parse HEAD)"
fx29_git checkout -q -b pr29; fx29_put src/a.txt j
J29=$(fx29_git rev-parse HEAD)
fx29_git checkout -q main; fx29_put docs/main.md m1
fx29_git push -q origin main:refs/heads/main && fx29_git update-ref refs/remotes/origin/main "$(fx29_git rev-parse main)"
fx29_git checkout -q -B clean29 "$J29"; fx29_git merge -q --no-ff -m merge main
C29=$(fx29_git rev-parse HEAD)
fx29_git checkout -q -B off29 "$C29"; fx29_put docs/own.md own
O29=$(fx29_git rev-parse HEAD)
fx29_git checkout -q -B trust29 "$C29"; fx29_put scripts/ci/x.sh own
T29=$(fx29_git rev-parse HEAD)
fx29_git checkout -q -B clash29 "$J29"; fx29_put docs/conf.txt ours
K29=$(fx29_git rev-parse HEAD)
fx29_git checkout -q main; fx29_put docs/conf.txt theirs
fx29_git push -q origin main:refs/heads/main && fx29_git update-ref refs/remotes/origin/main "$(fx29_git rev-parse main)"
fx29_git checkout -q clash29; fx29_git merge -q --no-ff -m clash main >/dev/null 2>&1 || true
printf 'solved\n' > "$fx29/docs/conf.txt"; fx29_git add -A && fx29_git commit -qm solved
S29=$(fx29_git rev-parse HEAD)
ready_pass_ledger "$fx29" "$J29" "$C29" "$O29" "$T29" "$K29" "$S29"
go29() {
  ( cd "$fx29" && HIMMEL_REPO="$fx29" READY_STUB_HEAD="$2" HANDOVER_DIR="$1" bash "$SCRIPT" --contract yes --trust-reviewed q29 91 "$2" 2>&1 )
}
noop29() { find "$1" -name "delta-noop-$2.md" | grep -c .; }
for row in "clean:$J29:$C29:0:1" "own commit off the trust list:$J29:$O29:5:0" \
    "own commit on the trust list:$J29:$T29:5:0" "hand-solved conflict:$K29:$S29:5:0"; do
  IFS=: read -r what from to want records <<< "$row"
  r29="$GO_TMP/root29-${to:0:8}"
  VPR=91 verdict "$r29" q29 "**GO** for head \`$from\`." "$KP"-1-judge-q29
  rc=0; out=$(go29 "$r29" "$to") || rc=$?
  check "12812 carry ($what): exit" "$rc" "$want"
  check "12812 carry ($what): no-op records at the new head" "$(noop29 "$r29" "$to")" "$records"
  check "12812 carry ($what): GO file" "$([ -e "$r29/.locks/go/91.$to" ] && echo yes || echo no)" "$([ "$want" = 0 ] && echo yes || echo no)"
done
r29="$GO_TMP/root29-nogo"
VPR=91 verdict "$r29" q29 "**GO** for head \`$J29\`." "$KP"-1-judge-q29
VPR=91 verdict "$r29" k29 "**NO-GO** for head \`$J29\`." "$KP"-1-judge-k29
rc=0; out=$(go29 "$r29" "$C29") || rc=$?
check "12812 carry: another judge's NO-GO at the judged head refuses (exit 10)" "$rc" "10"
check "12812 carry: ...and writes no GO file" "$([ -e "$r29/.locks/go/91.$C29" ] && echo yes || echo no)" "no"
r29="$GO_TMP/root29-weak"
VPR=91 VMODEL=claude-sonnet-5-5 verdict "$r29" q29 "**GO** for head \`$J29\`." "$KP"-1-judge-q29
rc=0; out=$(go29 "$r29" "$C29") || rc=$?
check "12812 carry: a judge below the strong class carries nothing (exit 5)" "$rc" "5"
check "12812 carry: ...no no-op record" "$(noop29 "$r29" "$C29")" "0"
check "12812 carry: ...and no GO file" "$([ -e "$r29/.locks/go/91.$C29" ] && echo yes || echo no)" "no"

echo "---"
if [ "$fails" -eq 0 ]; then
  echo "PASS - test-go-carry.sh"
  exit 0
else
  echo "FAIL - test-go-carry.sh ($fails failure(s))"
  exit 1
fi
