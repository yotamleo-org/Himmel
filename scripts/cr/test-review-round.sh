#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# review-round.sh promote over a finding row with a blank head, the give-back of a
# round no external critic answered, and the one-off repair of the 11815 branch.
# Scratch repo and scratch ledger only; the real ledger is never touched.
# Bash 3.2-safe; no network.
set -uo pipefail
KP=HIMMEL
kp=$(printf %s "$KP" | tr "[:upper:]" "[:lower:]")
unset FB_DELETE FB_SETNUM
[ "${BASH_SOURCE[0]}" = "$0" ] && RR_PART=a

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HERE/../lib/fixture-tempdir.sh"
tmp="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$tmp"' EXIT
fails=0
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1" >&2; fails=$((fails + 1)); }
assert_eq() { if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (got '$1', want '$2')"; fi; }
assert_has() { case "$1" in *"$2"*) pass "$3" ;; *) fail "$3 (missing '$2'; got: $1)" ;; esac; }
assert_lacks() { case "$1" in *"$2"*) fail "$3 (unexpected '$2'; got: $1)" ;; *) pass "$3" ;; esac; }

fx="$tmp/fx"
mkdir -p "$fx/scripts/cr" "$fx/scripts/guardrails" "$fx/scripts/lib"
for f in anchor-handoff.sh base-resolver.sh review-round.sh ledger-append.sh ledger-amend-auth.js \
         critic-pre-existing-tag.py; do
    cp "$HERE/$f" "$fx/scripts/cr/$f"
done
mkdir -p "$fx/scripts/handover" && cp "$HERE/../handover/known-findings.sh" "$HERE/../handover/known-findings.json" "$fx/scripts/handover/"
for f in chokepoint-seam-guard.sh load-dotenv.sh shared-branch-lock.sh prim.sh go-gate.sh gh-read.sh open-review-threads.sh qmd-bounded.sh station-id.cjs policy-home.cjs config-seam-gate.sh; do
    cp "$HERE/../lib/$f" "$fx/scripts/lib/$f"
done
cp "$HERE/../guardrails/lib.sh" "$fx/scripts/guardrails/lib.sh"
mkdir -p "$tmp/ghr-root"
printf 'himmel_github_token_vm2=%s\n' ghp_ROUNDSREADTOKEN > "$tmp/ghr-root/.env"
export GH_READ_ENV_ROOT="$tmp/ghr-root" HIMMEL_SECRETS_KEYRING=off
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY
export HOME="$tmp/home" HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$HOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
chmod 600 "$HOME/.config/himmel/go-hmac.key"

repo="$tmp/repo"
mkdir -p "$repo"
(
    fixture_enter_git_init_dir "$repo" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    printf 'base\n' > f.txt
    git add f.txt
    git commit -q -m base
    printf 'a\n' >> f.txt
    git commit -q -am head-a
    printf 'b\n' >> f.txt
    git commit -q -am head-b
) || { printf 'FAIL - fixture setup\n' >&2; exit 1; }
head_a="$(git -C "$repo" rev-parse HEAD~1)"
head_b="$(git -C "$repo" rev-parse HEAD)"
git_dir="$(cd "$repo" && cd "$(git rev-parse --git-common-dir)" && pwd)"
ledger="$git_dir/cr-critic-scores.jsonl"
fixture_path="$PATH"
: > "$ledger"
LA="$fx/scripts/cr/ledger-append.sh"
RR="$fx/scripts/cr/review-round.sh"

shapes() {
    TW_MODEL=stub TW_SEV=sug TW_FILE=f.txt TW_ART=diff TW_PERSP=off
    BL_MODEL=stub BL_SEV=sug BL_FILE=f.txt BL_ART=diff BL_HEAD=""
}
shapes

real_row() {
    local x=""
    case "$4" in
        deferred) x="--deferred-to ACME-9001 --fu-class polish --reason-code polish --reason tracked" ;;
        disproved) x="--reason-code wrong --reason disproved" ;;
    esac
    if [ -n "${5:-}" ]; then
        # shellcheck disable=SC2086  # $x is a fixed list of one-word flags and values
        CR_LEDGER="$ledger" bash "$LA" finding --branch "$1" --head "$2" --model "$TW_MODEL" --id "$3" \
            --severity "$TW_SEV" --file "$TW_FILE" --line 1 --verdict "$4" --artifact "$TW_ART" \
            --perspective "$TW_PERSP" --text "$5" $x || fail "fixture write failed: $3"
    else
        # shellcheck disable=SC2086
        CR_LEDGER="$ledger" bash "$LA" finding --branch "$1" --head "$2" --model "$TW_MODEL" --id "$3" \
            --severity "$TW_SEV" --file "$TW_FILE" --line 1 --verdict "$4" --artifact "$TW_ART" \
            --perspective "$TW_PERSP" $x || fail "fixture write failed: $3"
    fi
}
blank_row() {
    local extra=""
    [ "$3" != deferred ] || extra=',"deferred_to":"ACME-9001","fu_class":"polish"'
    printf '{"kind":"finding","ts":"2026-11-02T17:20:47Z","branch":"%s","head":"%s","model":"%s","finding_id":"%s","severity":"%s","file":"%s","line":"","verdict":"%s","artifact":"%s","perspective":"%s"%s}\n' \
        "$1" "$BL_HEAD" "$BL_MODEL" "$2" "$BL_SEV" "$BL_FILE" "$3" "$BL_ART" "${4:-off}" "$extra" >> "$ledger"
}
mint() { git -C "$repo" commit-tree "$2^{tree}" -p "$2" -m "7835 $1"; }
ok_row() { CR_LEDGER="$ledger" bash "$LA" avail --branch "$1" --head "$2" --model "${3:-stub}" --status "${4:-ok}" ${5:+--reason "$5"} ${6:+--detail "$6"} || fail "fixture avail failed: $1"; }
promote_at() {
    local b="$1"; shift
    git -C "$repo" branch -f "$b" "$head_b" >/dev/null 2>&1
    git -C "$repo" checkout -q "$b"
    before="$(cksum < "$ledger")"
    out="$(cd "$repo" && bash "$RR" promote --branch "$b" "$@" 2>"$tmp/err")"; rc=$?
    err="$(cat "$tmp/err")"; after="$(cksum < "$ledger")"
}
agreed_at_a() { TW_SEV=imp; real_row "$1" "$head_a" "$2" "" "tidy the $2 fixture"; shapes; CR_LEDGER="$ledger" bash "$LA" amend --branch "$1" --head "$head_a" --id "$2" --set verdict=agreed --reason "agreed in the fixture" 2>/dev/null || fail "fixture amend failed: $2"; }
blocker_at() { TW_SEV=imp; real_row "$1" "$2" "$3" ""; shapes; }
promote() {
    git -C "$repo" branch -f "$1" "$head_b" >/dev/null 2>&1
    git -C "$repo" checkout -q "$1"
    ok_row "$1" "$head_b" claude
    before="$(cksum < "$ledger")"
    out="$(cd "$repo" && bash "$RR" promote --branch "$1" --head "$head_b" 2>"$tmp/err")"; rc=$?
    err="$(cat "$tmp/err")"
    after="$(cksum < "$ledger")"
}
refused() {
    assert_eq "$rc" "1" "$1: promote refuses"
    assert_has "$err" "blank head" "$1: the refusal says blank head"
    assert_eq "$before" "$after" "$1: a refused promote writes nothing"
}

TW_MODEL=coverage-deferral TW_FILE="" BL_MODEL=coverage-deferral BL_FILE=""
for n in 8830 8859 8864 8865 8866; do blank_row rr-twin "cov-$n" deferred; done
for n in 8830 8859 8864 8865 8866; do real_row rr-twin "$head_a" "cov-$n" deferred; done
shapes
promote rr-twin
assert_eq "$rc" "0" "five PR-4582-shaped blank rows with later twins let promote exit 0"
assert_has "$out" "skip-blank-head cov-8866" "a skipped blank-head row is named"
assert_has "$out" "5 blank-head skipped" "the summary line counts the skipped blank-head rows"
assert_eq "$before" "$after" "skipping blank-head rows rewrites and deletes nothing"

blank_row rr-notwin cov-2 deferred
promote rr-notwin
refused "no twin"
assert_has "$err" "cov-2" "no twin: the refusal names the finding id"
assert_lacks "$err" "ledger write failed" "no twin: the refusal is not reported as a write failure"

blank_row rr-open cov-3 deferred
real_row rr-open "$head_a" cov-3 ""
promote rr-open
assert_eq "$rc" "3" "a blank-head row whose twin is still open does not let promote pass"
assert_has "$out" "still-open cov-3@" "the twin is reported still-open"
assert_has "$out" "skip-blank-head cov-3" "the blank-head row is still skipped, not judged"

blank_row rr-reraise cov-4 ""
real_row rr-reraise "$head_a" cov-4 "" "tidy the cov-4 fixture"
CR_LEDGER="$ledger" bash "$LA" amend --branch rr-reraise --head "$head_a" --id cov-4 \
    --set verdict=agreed --reason "agreed in the fixture" 2>/dev/null || fail "fixture amend failed: cov-4"
real_row rr-reraise "$head_b" cov-4b "" "tidy the cov-4 fixture"
promote rr-reraise
assert_eq "$rc" "3" "a blank-head row whose twin is re-raised does not let promote pass"
assert_has "$out" "still-open cov-4@" "the re-raised twin is reported still-open"

BL_SEV=imp TW_SEV=imp
blank_row rr-promote cov-5 ""
real_row rr-promote "$head_a" cov-5 "" "tidy the cov-5 fixture"
shapes
CR_LEDGER="$ledger" bash "$LA" amend --branch rr-promote --head "$head_a" --id cov-5 \
    --set verdict=agreed --reason "agreed in the fixture" 2>/dev/null || fail "fixture amend failed: cov-5"
promote rr-promote
assert_eq "$rc" "0" "a blank-head row beside a promotable twin lets promote exit 0"
assert_has "$out" "promoted cov-5@" "the twin is promoted"
assert_has "$out" "skip-blank-head cov-5" "the blank-head row is skipped"

blank_row rr-elsewhere cov-6 deferred
real_row rr-other "$head_a" cov-6 deferred
promote rr-elsewhere
refused "twin on another branch"
assert_has "$err" "cov-6" "twin on another branch: the refusal names the id"

blank_row rr-persp cov-7 deferred off
TW_PERSP=on
real_row rr-persp "$head_a" cov-7 deferred
shapes
promote rr-persp
refused "twin under another perspective"

blank_row rr-noid "" deferred
BL_HEAD="$head_a"
blank_row rr-noid "" deferred
shapes
promote rr-noid
refused "no finding id, even beside a later row that has none either"

BL_ART=diff TW_ART=spec
blank_row rr-art cov-9 deferred
real_row rr-art "$head_a" cov-9 deferred
shapes
promote rr-art
refused "twin under another artifact"

TW_MODEL=other-critic
blank_row rr-model cov-10 deferred
real_row rr-model "$head_a" cov-10 deferred
shapes
promote rr-model
refused "twin from another model"

BL_SEV=crit
blank_row rr-sev cov-11 ""
real_row rr-sev "$head_a" cov-11 deferred
shapes
promote rr-sev
refused "twin with another severity"

TW_FILE=z.sh
blank_row rr-file cov-12 deferred
real_row rr-file "$head_a" cov-12 deferred
shapes
promote rr-file
refused "twin on another file"

real_row rr-order "$head_a" cov-13 deferred
blank_row rr-order cov-13 deferred
promote rr-order
refused "twin earlier in the file"

blank_row rr-shape cov-14 deferred
real_row rr-shape not-a-commit cov-14 deferred
promote rr-shape
refused "twin at a head that is not commit-shaped"

blank_row rr-ghost cov-14b deferred
real_row rr-ghost 0123456789012345678901234567890123456789 cov-14b deferred
promote rr-ghost
refused "twin at a commit-shaped head that is not a commit here"

BL_ART=spec TW_ART=spec
blank_row rr-spec cov-14c deferred
real_row rr-spec design-doc-1 cov-14c deferred
shapes
promote rr-spec
refused "spec row whose twin is headed by a document id"

blank_row rr-refname cov-14d deferred
real_row rr-refname HEAD cov-14d deferred
promote rr-refname
refused "twin headed by a ref name that resolves to a commit"

blank_row rr-two cov-15 deferred
blank_row rr-two cov-15 deferred
promote rr-two
refused "two blank rows and no real head"

real_row rr-recur "$head_a" codex-1 disproved
BL_MODEL=claude-floor BL_SEV=crit BL_FILE=z.sh
blank_row rr-recur codex-1 ""
shapes
promote rr-recur
refused "Critical blank row beside an older disproved row of that id"

BL_HEAD="  "
blank_row rr-space cov-17 deferred
shapes
real_row rr-space "$head_a" cov-17 deferred
promote rr-space
assert_eq "$rc" "0" "a whitespace-only head row beside a later twin lets promote exit 0"
assert_has "$out" "skip-blank-head cov-17" "the whitespace-only head row is skipped like a blank one"

promote_check() {
    before="$(cksum < "$ledger")"; lines_before="$(wc -l < "$ledger")"
    out="$(cd "$repo" && bash "$RR" promote --check --branch "$1" --head "$head_b" 2>"$tmp/err")"; rc=$?
    err="$(cat "$tmp/err")"
    after="$(cksum < "$ledger")"; lines_after="$(wc -l < "$ledger")"
}
TW_SEV=imp
real_row rr-chk "$head_a" chk-1 "" "tidy the chk-1 fixture"
shapes
CR_LEDGER="$ledger" bash "$LA" amend --branch rr-chk --head "$head_a" --id chk-1 \
    --set verdict=agreed --reason "agreed in the fixture" 2>/dev/null || fail "fixture amend failed: chk-1"
git -C "$repo" checkout -q main 2>/dev/null
promote_check rr-chk
assert_eq "$rc" "0" "18a promote --check on a promotable finding exits 0"
assert_has "$out" "chk-1@" "18a promote --check names the finding"
assert_eq "$before" "$after" "18a promote --check leaves the ledger byte-identical"
assert_eq "$lines_before" "$lines_after" "18a promote --check adds no ledger line"
promote rr-chk
assert_eq "$rc" "0" "18a control: the real promote exits 0"
assert_has "$out" "promoted chk-1@" "18a control: the real promote promotes the finding"
if [ "$before" != "$after" ]; then pass "18a control: the real promote rewrites the ledger"; else fail "18a control: the real promote must write"; fi
real_row rr-chk2 "$head_a" chk-2 ""
promote_check rr-chk2
assert_eq "$rc" "3" "18b promote --check on an unadjudicated finding exits 3"
assert_has "$out" "still-open chk-2@" "18b promote --check names the still-open finding"
assert_eq "$before" "$after" "18b promote --check leaves the ledger byte-identical on a refusal"
assert_eq "$lines_before" "$lines_after" "18b promote --check adds no ledger line on a refusal"
check_out="$out"
promote rr-chk2
assert_eq "$rc" "3" "18b control: the real promote exits 3 on the same fixture"
assert_eq "$check_out" "$out" "18b one verdict: --check prints what the real promote prints"
bad_rc=0; (cd "$repo" && bash "$RR" from --check --branch rr-chk2 >/dev/null 2>&1) || bad_rc=$?
assert_eq "$bad_rc" "2" "18c --check on another verb is a usage error"

mkdir -p "$tmp/gitshim"
printf '#!/usr/bin/env bash\necho x >> "%s"\nexec "%s" "$@"\n' "$tmp/git-starts" "$(command -v git)" > "$tmp/gitshim/git"
chmod +x "$tmp/gitshim/git"
agreed_row() {
    printf '{"kind":"finding","ts":"2026-11-02T17:20:47Z","branch":"%s","head":"%s","model":"stub","finding_id":"%s","severity":"imp","file":"f.txt","line":"1","verdict":"agreed","artifact":"diff","perspective":"off","fingerprint":"fp-%s"}\n' \
        "$1" "$2" "$3" "$3" >> "$ledger"
}
count_starts() {
    local i c
    for ((i = $2; i > 0; i--)); do
        c="$(mint "$1-$i" "$head_a")"
        ok_row "$1-other" "$c"
        agreed_row "$1" "$c" "ct-$i"
    done
    git -C "$repo" branch -f "$1" "$head_b" >/dev/null 2>&1
    git -C "$repo" checkout -q "$1"
    ok_row "$1" "$head_b" claude
    : > "$tmp/git-starts"
    out="$(cd "$repo" && PATH="$tmp/gitshim:$PATH" bash "$RR" promote --branch "$1" --head "$head_b" 2>"$tmp/err")"; rc=$?
    starts=$(($(wc -l < "$tmp/git-starts")))
}
count_starts rr-few 2
few=$starts
assert_eq "$rc" "3" "13744 few commits: the open findings are still refused"
count_starts rr-many 12
assert_eq "$rc" "3" "13744 many commits: the open findings are still refused"
assert_has "$out" "12 still-open" "13744 every commit off the head stays open"
assert_eq "$starts" "$few" "13744 git starts do not grow with the commits in the ledger"
assert_eq "$((few > 0))" "1" "13744 control: the counting git is the one that ran"
git -C "$repo" checkout -q main 2>/dev/null
gap_root="$(GIT_COMMITTER_DATE='@1000000000 +0000' git -C "$repo" commit-tree "$head_a^{tree}" -m gap-root)"
gap_found="$(GIT_COMMITTER_DATE='@1000000001 +0000' mint gap-1 "$gap_root")"
gap_found="$(GIT_COMMITTER_DATE='@1000000002 +0000' mint gap-2 "$gap_found")"
gap_head="$(GIT_COMMITTER_DATE='@1000000003 +0000' mint gap-3 "$gap_found")"
gap_obj="$git_dir/objects/${gap_root:0:2}/${gap_root:2}"
agreed_row rr-gap "$gap_found" gap-1
git -C "$repo" branch -f rr-gap "$gap_head" >/dev/null 2>&1
git -C "$repo" checkout -q rr-gap
mv "$gap_obj" "$tmp/gap-obj" || fail "13744 fixture: the oldest commit is not a loose object"
out="$(cd "$repo" && bash "$RR" promote --check --branch rr-gap --head "$gap_head" 2>&1)"
assert_has "$out" "would-promote gap-1@" "13744 an unreadable older commit does not stop the ancestor answer"
mv "$tmp/gap-obj" "$gap_obj"
git -C "$repo" checkout -q main 2>/dev/null
bad="$(mint bad-object "$head_a")"
bad_obj="$git_dir/objects/${bad:0:2}/${bad:2}"
cp "$bad_obj" "$tmp/bad-obj" || fail "13744 fixture: the damaged commit is not a loose object"
chmod u+w "$bad_obj"
printf 'damaged' > "$bad_obj"
ok_row rr-bad-other "$bad"
agreed_row rr-bad "$head_a" bad-1
git -C "$repo" branch -f rr-bad "$head_b" >/dev/null 2>&1
git -C "$repo" checkout -q rr-bad
ok_row rr-bad "$head_b" claude
out="$(cd "$repo" && bash "$RR" promote --branch rr-bad --head "$head_b" 2>&1)"
assert_has "$out" "promoted bad-1@" "13744 a damaged object named elsewhere in the ledger does not stop promote"
cp -f "$tmp/bad-obj" "$bad_obj"
git -C "$repo" checkout -q main 2>/dev/null
agreed_row rr-names "${head_a:0:10}" short-1
agreed_row rr-names 0123456789012345678901234567890123456789 ghost-1
git -C "$repo" branch -f rr-names "$head_b" >/dev/null 2>&1
git -C "$repo" checkout -q rr-names
promote_check rr-names
assert_eq "$rc" "3" "13744 an unknown commit is still refused"
assert_has "$out" "would-promote short-1@" "13744 a shortened commit still resolves"
assert_has "$out" "still-open ghost-1@" "13744 an unknown commit stays open"

git -C "$repo" checkout -q main 2>/dev/null
h=$(mint r1 "$head_b"); agreed_at_a rr-7835-r1 n1
promote_at rr-7835-r1 --head "$h"
assert_eq "$rc" "4" "7835 no critic row: a writing promote exits 4 and writes nothing"
assert_has "$err" "no critic row at ${h:0:8}" "7835 R1 refusal text"
assert_eq "$before" "$after" "7835 R1 ledger unchanged"
h=$(mint r9 "$head_b"); agreed_at_a rr-7835-r9 n9
promote_at rr-7835-r9 --check --head "$h"
assert_eq "$rc" "0" "7835 check mode: --check at the no-critic head keeps its base exit 0"
assert_has "$out" "would-promote n9@" "7835 R9 names the finding"
assert_eq "$before" "$after" "7835 R9 ledger unchanged"
h=$(mint r2 "$head_b"); agreed_at_a rr-7835-r2 n2; ok_row rr-7835-r2 "$h"; blocker_at rr-7835-r2 "$h" b2
promote_at rr-7835-r2 --head "$h"
assert_eq "$rc" "4" "7835 open blocker: a writing promote exits 4 and writes nothing"
assert_has "$err" "1 open blocker(s) at ${h:0:8}: b2" "7835 R2 refusal text"
assert_eq "$before" "$after" "7835 R2 ledger unchanged"
h=$(mint r16 "$head_b"); agreed_at_a rr-7835-r16 n16; ok_row rr-7835-r16 "$h"; blocker_at rr-7835-r16 "$h" b16
promote_at rr-7835-r16 --check --head "$h"
assert_eq "$rc" "3" "7835 check mode with a blocker: --check keeps its base exit 3"
assert_has "$out" "would-promote n16@" "7835 R16 names the finding"
assert_lacks "$err" "refused" "7835 R16 no refusal text"
assert_eq "$before" "$after" "7835 R16 ledger unchanged"
h=$(mint r3 "$head_b"); agreed_at_a rr-7835-r3 n3; ok_row rr-7835-r3 "$h"; ok_row rr-7835-r3 "$h" stub unavailable record-failed
promote_at rr-7835-r3 --head "$h"
assert_eq "$rc" "4" "7835 voided row: record-failed cancels the ok row"
assert_has "$err" "no critic row at" "7835 R3 refusal text"
h=$(mint r4 "$head_b"); agreed_at_a rr-7835-r4 n4; ok_row rr-7835-other "$h"
promote_at rr-7835-r4 --head "$h"
assert_eq "$rc" "0" "7835 other branch: an ok row recorded under another branch counts"
assert_has "$out" "promoted n4@" "7835 R4 promoted"
h=$(mint r5 "$head_b"); agreed_at_a rr-7835-r5 n5; ok_row rr-7835-r5 "$h"
promote_at rr-7835-r5 --head "$h"
assert_eq "$rc" "0" "7835 clean head: promote still promotes"
assert_has "$out" "promoted n5@" "7835 R5 promoted"
if [ "$before" != "$after" ]; then pass "7835 R5 ledger changed"; else fail "7835 R5 must write"; fi
h=$(mint r6 "$head_b"); agreed_at_a rr-7835-r6 n6
ok_row rr-7835-r6 "$h" claude ok "" "trivial-descendant of reviewed head $head_b (carried by clear-cr-marker)"
promote_at rr-7835-r6 --head "$h"
assert_eq "$rc" "0" "7835 carry row: a model claude carry-shaped ok row counts"
assert_has "$out" "promoted n6@" "7835 R6 promoted"
h=$(mint r7h "$head_b"); r=$(mint r7r "$h"); t=$(mint r7t "$r"); agreed_at_a rr-7835-r7 n7; ok_row rr-7835-r7 "$r"
promote_at rr-7835-r7 --head "$t" --review-head "$r"
assert_eq "$rc" "0" "7835 review head: an ancestor clean round promotes at a tip with no rows"
assert_has "$out" "promoted n7@" "7835 R7 promoted"
h=$(mint r14h "$head_b"); r=$(mint r14r "$h"); t=$(mint r14t "$r"); agreed_at_a rr-7835-r14 n14; ok_row rr-7835-r14 "$r"; blocker_at rr-7835-r14 "$r" b14
promote_at rr-7835-r14 --head "$t" --review-head "$r"
assert_eq "$rc" "4" "7835 review-head blocker: an open Important at the review head refuses"
assert_has "$err" "1 open blocker(s) at ${r:0:8}: b14" "7835 R14 refusal text"
assert_eq "$before" "$after" "7835 R14 ledger unchanged"
h=$(mint r8h "$head_b"); d=$(mint r8d "$head_a")
promote_at rr-7835-r8 --head "$h" --review-head "$d"
assert_eq "$rc" "2" "7835 bad review head: a non-ancestor exits 2 and writes nothing"
assert_has "$err" "is not --head or an ancestor of it" "7835 R8 text"
assert_eq "$before" "$after" "7835 R8 ledger unchanged"
promote_at rr-7835-r8 --check --head "$h" --review-head "$d"
assert_eq "$rc" "2" "7835 bad review head in check mode: a non-ancestor exits 2"
assert_has "$err" "is not --head or an ancestor of it" "7835 R15 text"
h=$(mint r10 "$head_b"); g=$(mint r10g "$head_b"); agreed_at_a rr-7835-r10 n10; ok_row rr-7835-r10 "$h"; blocker_at rr-7835-r10 "$h" b10
CR_LEDGER="$ledger" bash "$LA" amend --branch rr-7835-r10 --head "$h" --id b10 --set head="$g" --reason "re-keyed in the fixture" || fail "fixture re-key failed: b10"
promote_at rr-7835-r10 --head "$h"
assert_eq "$rc" "3" "7835 re-key off: a blocker amended off the review head no longer blocks"
assert_has "$out" "promoted n10@" "7835 R10 promoted"
assert_lacks "$err" "open blocker" "7835 R10 no refusal"
h=$(mint r11 "$head_b"); g=$(mint r11g "$head_b"); agreed_at_a rr-7835-r11 n11; ok_row rr-7835-r11 "$h"; blocker_at rr-7835-r11 "$g" b11
CR_LEDGER="$ledger" bash "$LA" amend --branch rr-7835-r11 --head "$g" --id b11 --set head="$h" --reason "re-keyed in the fixture" || fail "fixture re-key failed: b11"
promote_at rr-7835-r11 --head "$h"
assert_eq "$rc" "4" "7835 re-key onto: a blocker amended onto the review head blocks"
assert_has "$err" "1 open blocker(s) at ${h:0:8}: b11" "7835 R11 refusal text"
assert_eq "$before" "$after" "7835 R11 ledger unchanged"
h=$(mint r12 "$head_b"); agreed_at_a rr-7835-r12 n12; ok_row rr-7835-r12 "$h"; ok_row rr-7835-r12 "$h" other unavailable certify-refused
promote_at rr-7835-r12 --head "$h"
assert_eq "$rc" "4" "7835 certify-refused: a certify-refused row cancels every ok row"
assert_has "$err" "no critic row at" "7835 R12 refusal text"
h=$(mint r13 "$head_b"); agreed_at_a rr-7835-r13 n13; ok_row rr-7835-r13 "$h"; ok_row rr-7835-r13 "$h" stub unavailable record-failed; ok_row rr-7835-r13 "$h"
promote_at rr-7835-r13 --head "$h"
assert_eq "$rc" "0" "7835 ok after record-failed: a later ok row counts again"
assert_has "$out" "promoted n13@" "7835 R13 promoted"

git -C "$repo" checkout -q main 2>/dev/null

cp "$HERE/../lib/outside-contributors.sh" "$HERE/../lib/timeout-bin.sh" "$fx/scripts/lib/"
mkdir -p "$tmp/prbin" "$fx/scripts/handover/perspectives"
cat > "$tmp/prbin/gh" <<'STUB'
#!/usr/bin/env bash
printf '{"author":{"login":"%s","id":"%s"},"headRefName":"feat/outside-thing","headRefOid":"%s"}\n' "$STUB_LOGIN" "$STUB_ID" "$STUB_OID"
STUB
chmod +x "$tmp/prbin/gh"
printf '# fixture outside-security perspective\n' > "$fx/scripts/handover/perspectives/outside-security.md"
psha="$(sha256sum < "$fx/scripts/handover/perspectives/outside-security.md" | cut -d' ' -f1)"
mkdir -p "$HOME/.himmel"
appr="$HOME/.himmel/outside-pr-approvals.jsonl"
printf '[{"login":"Goomal","id":"U_goomal"}]\n' > "$HOME/.himmel/outside-contributors.json"
(
    cd "$repo" || exit 1
    for n in 3 4 5; do printf 'p%s\n' "$n" >> f.txt; git commit -q -am "head-$n"; done
) || fail "fixture: extra heads"
h1="$head_a"; h2="$head_b"; h3="$(git -C "$repo" rev-parse HEAD~2)"; h4="$(git -C "$repo" rev-parse HEAD~1)"; h5="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" checkout -q -b elsewhere 2>/dev/null
pr_anchor="$tmp/pr-anchor"
git -C "$repo" worktree add -q --detach "$pr_anchor" && cp -R "$fx/scripts" "$pr_anchor/" || exit 1
rr_pr() {
    out="$(cd "$repo" && PATH="$tmp/prbin:$PATH" STUB_LOGIN="${4:-Goomal}" STUB_ID="${5:-U_goomal}" STUB_OID="$3" bash "$pr_anchor/scripts/cr/review-round.sh" "$1" --pr "$2" --head "$3" 2>"$tmp/err")"; rc=$?
    err="$(cat "$tmp/err")"
}
pr_state() { local f n=0; for f in "$git_dir"/cr-review-rounds/outside-*; do [ -e "$f" ] && n=$((n + 1)); done; echo "$n"; }
pr_approve() {
    jq -nc --argjson pr "$1" --arg h "$2" --arg s "$3" '{pr:$pr,head:$h,stage:$s,from:1,chat:1,message_id:77,ts:"2026-11-06T10:00:00Z"}' >> "$appr"
}
rr_pr start 7 "$h1"
assert_eq "$rc:$out" "0:1" "T2.1 start --pr for a listed author returns a full round, branch not checked out"
assert_eq "$(cat "$git_dir/cr-review-rounds/outside-7.round" 2>/dev/null)" "1" "T2.1 the state is keyed outside-7"
assert_eq "$(cat "$git_dir/cr-review-rounds/outside-7.head" 2>/dev/null)" "$h1" "T2.1 the round records the head it ran on"
rr_pr start 7 "$h1"
assert_eq "$rc:$out" "0:1" "start --pr at the head the counted round ran on reuses that round"
before_pr="$(cksum "$git_dir"/cr-review-rounds/outside-7.* | tr '\n' ' ')"
rr_pr check 7 "$h2"
assert_eq "$rc:$out" "0:2 allowlist" "check --pr names the round a new head would take and who authorized it"
assert_eq "$(cksum "$git_dir"/cr-review-rounds/outside-7.* | tr '\n' ' ')" "$before_pr" "check --pr writes nothing"
rr_pr start 7 "$h2"; rr_pr start 7 "$h3"
assert_eq "$rc:$out" "0:3" "a third head is the third full round"
rr_pr start 7 "$h4"
assert_eq "$rc" "5" "T2.41 a 4th head for a listed author exits 5"
assert_eq "$(cat "$git_dir/cr-review-rounds/outside-7.round")" "3" "T2.41 the refused start leaves the count at 3"
rr_pr check 7 "$h4"
assert_eq "$rc" "5" "T2.41 check --pr gives the same refusal"
pr_approve 7 "$h4" review
rr_pr start 7 "$h4"
assert_eq "$rc:$out" "0:4" "T2.42 the 4th head with an exact approval returns a full round, never a delta"
rr_pr start 7 "$h5"
assert_eq "$rc" "5" "a 5th head with no approval for it exits 5"
n0="$(pr_state)"
rr_pr start 9 "$h1" Stranger U_stranger
assert_eq "$rc" "5" "T2.40 an unlisted author's start --pr exits 5"
assert_eq "$(pr_state)" "$n0" "T2.40 and writes no state"
rr_pr check 9 "$h1" Stranger U_stranger
assert_eq "$rc" "5" "T2.40 check --pr refuses an unlisted author too"
pr_approve 9 "$h1" review
rr_pr start 9 "$h1" Stranger U_stranger
assert_eq "$rc" "5" "T2.49 an unlisted author with a review approval and no audit row exits 5"
assert_eq "$(pr_state)" "$n0" "T2.49 and writes no state"
audit_row() {
    local rpt="$tmp/audit-report.md"
    printf 'report\n' > "$rpt"
    jq -nc --arg h "$1" --arg ps "$psha" --arg r "$rpt" --arg rs "$(sha256sum < "$rpt" | cut -d' ' -f1)" \
        '{kind:"security-audit",ts:"2026-11-06T10:00:00Z",pr:9,branch:"feat/outside-thing",head:$h,verdict:"pass",perspective_sha256:$ps,report:$r,report_sha256:$rs,status:"ok"}' >> "$ledger"
}
: > "$appr"; audit_row "$h1"
rr_pr start 9 "$h1" Stranger U_stranger
assert_eq "$rc" "5" "T2.54 an unlisted author with an audit pass and no approval exits 5"
pr_approve 9 "$h1" ci
rr_pr start 9 "$h1" Stranger U_stranger
assert_eq "$rc" "5" "T2.54 an approval with stage ci exits 5"
printf '{"pr":9,"head":"%s","message_id":78}\n' "$h1" > "$appr"
rr_pr start 9 "$h1" Stranger U_stranger
assert_eq "$rc" "5" "T2.54 an approval with no stage exits 5"
assert_eq "$(pr_state)" "$n0" "T2.54 none of those wrote state"
: > "$appr"; pr_approve 9 "$h1" review
rr_pr start 9 "$h1" Stranger U_stranger
assert_eq "$rc:$out" "0:1" "control: the same unlisted author with both a review approval and an audit pass starts round 1"
bad_rc=0; (cd "$repo" && bash "$RR" start --branch not-checked-out --head "$h1" >/dev/null 2>&1) || bad_rc=$?
assert_eq "$bad_rc" "2" "start --branch for a branch that is not checked out is still refused"
bad_rc=0; (cd "$repo" && PATH="$tmp/prbin:$PATH" STUB_LOGIN=Goomal STUB_ID=U_goomal STUB_OID="$h1" bash "$RR" start --pr 7 --branch elsewhere --head "$h1" >/dev/null 2>&1) || bad_rc=$?
assert_eq "$bad_rc" "2" "--pr with --branch is a usage error"
bad_rc=0; (cd "$repo" && bash "$RR" promote --pr 7 --head "$h1" >/dev/null 2>&1) || bad_rc=$?
assert_eq "$bad_rc" "2" "--pr belongs to start and check only"
bad_rc=0; (cd "$repo" && bash "$RR" start --pr 7 --head abc123 >/dev/null 2>&1) || bad_rc=$?
assert_eq "$bad_rc" "2" "--pr needs a full 40-hex head"
git -C "$repo" checkout -q main 2>/dev/null

s4_prompt='review-round: ROUND-3 CAP — rethink before the next fix. Three full rounds did not converge.
Before another delta, send your chief a three-line approach note:
  1. keep, split or redo
  2. why: the finding class that kept coming back
  3. what the next change does differently
A delta that patches the same class again is the loop this cap exists to stop.'
s4_open() {
    : > "$ledger"
    git -C "$repo" checkout -q -B "$1" "$head_b"
    printf '{"kind":"avail","ts":"2026-11-02T17:20:47Z","branch":"%s","head":"%s","model":"stub","status":"ok"}\n' \
        "$1" "$head_a" >> "$ledger"
    TW_SEV="$2"; real_row "$1" "$head_a" s4-a "$3"; shapes
}
s4_amend() {
    CR_LEDGER="$ledger" bash "$LA" amend --branch "$1" --head "$head_a" --id s4-a \
        --set "$2" --reason "S4 fixture" >/dev/null 2>&1 || fail "fixture amend failed: $1 $2"
}
s4_start() {
    rm -f "$git_dir/cr-review-rounds/$1".*
    mkdir -p "$git_dir/cr-review-rounds"
    printf '3\n' > "$git_dir/cr-review-rounds/$1.round"
    printf '%s\n' "$head_a" > "$git_dir/cr-review-rounds/$1.head"
    out="$(cd "$repo" && bash "$RR" start --branch "$1" --head "$head_b" 2>"$tmp/err")"; rc=$?
    err="$(cat "$tmp/err")"
}
s4_golden() {
    local f
    {
        printf 'rc %s\nstdout %s\n' "$rc" "$out"
        for f in "$git_dir/cr-review-rounds/$1".*; do
            case "$f" in *.delta.run) printf 'file delta.run\n'; continue ;; esac
            printf 'file %s\n' "${f##*/"$1".}"
            cat "$f"
        done
    } | sed -e "s/$head_a/<SHA-A>/g" -e "s/$head_b/<SHA-B>/g" -e 's/^pid .*/pid <PID>/' \
        -e 's/^time .*/time <TS>/' -e 's/^id .*/id <ID>/' -e 's/^ledger .*/ledger <LEDGER>/' \
        -e 's/=[A-Za-z0-9+/]*=*=/<B64>/g'
}

s4_open s4-open imp ""
s4_start s4-open
assert_has "$err" "$s4_prompt" "R1 a round-3 start whose reviewed head holds an open imp prints the R8 prompt"
r3_got="$(s4_golden s4-open)"
r3_want='rc 0
stdout 3 delta <SHA-A>
file delta.run
file free
<SHA-A> <SHA-B> fix
file head
<SHA-B>
file head.prev
<SHA-A>
file round
3
file scope
<SHA-B> fix 1
file start.bak
start-snapshot 1
head <SHA-B>
pid <PID>
time <TS>
continued 0
id <ID>
ledger <LEDGER>
answer 3 delta <SHA-A>
file round <B64> <B64>
file free absent <B64>
file scope absent <B64>
file head <B64> <B64>
file prev absent <B64>
file delta absent absent
file cired absent absent
file verdicts absent absent
file size0 absent absent'
assert_eq "$r3_got" "$r3_want" "R3 the R1 start's exit and state files match the golden text"

s4_open s4-crit crit agreed
s4_start s4-crit
assert_has "$err" "$s4_prompt" "R1 an agreed crit prints the R8 prompt too"

s4_open s4-settled imp fixed
TW_SEV=crit; real_row s4-settled "$head_a" s4-b disproved; shapes
s4_start s4-settled
assert_eq "$rc" "0" "R2 the start itself succeeds"
assert_lacks "$err" "ROUND-3 CAP" "R2 only fixed and disproved findings: no prompt"

s4_open s4-amend imp ""
s4_start s4-amend
assert_has "$err" "$s4_prompt" "R4 an open imp prints the prompt before the amend"
s4_amend s4-amend verdict=fixed
s4_start s4-amend
assert_eq "$rc" "0" "R4 the start after the amend succeeds"
assert_lacks "$err" "ROUND-3 CAP" "R4 a signed amend to fixed: no prompt after it"

s4_open s4-lower imp ""
s4_amend s4-lower severity=sug
s4_start s4-lower
assert_eq "$rc" "0" "R5 the start itself succeeds"
assert_lacks "$err" "ROUND-3 CAP" "R5 a signed amend lowering the imp to sug: no prompt"
git -C "$repo" checkout -q main 2>/dev/null

mkdir -p "$tmp/thbin"
cat > "$tmp/thbin/gh" <<'STUB'
#!/usr/bin/env bash
q="" prev=""
for a in "$@"; do
    if [ "$prev" = -q ] || [ "$prev" = --jq ]; then q=$a; fi
    prev=$a
done
case "${1:-} ${2:-}" in
    "pr list") printf '%s' "$STUB_PRS" | jq -r "$q"; exit $? ;;
    "api graphql")
        [ "${STUB_THREADS_FAIL:-0}" = 1 ] && { echo "graphql boom" >&2; exit 1; }
        printf '%s' "$STUB_THREADS" | jq -r "$q"; exit $? ;;
esac
echo "unexpected gh: $*" >&2
exit 1
STUB
chmod +x "$tmp/thbin/gh"
th_resolved='{"isResolved":true,"path":"README.md","line":1,"originalLine":1,"comments":{"nodes":[{"author":{"login":"coderabbitai"},"createdAt":"2026-11-09T04:58:00Z","url":"u0"}]}}'
th_open='{"isResolved":false,"path":"scripts/jira/src/policy.ts","line":88,"originalLine":88,"comments":{"nodes":[{"author":{"login":"coderabbitai"},"createdAt":"2026-11-09T05:07:51Z","url":"https://github.com/o/r/pull/5053#discussion_r1"}]}}'
th_page() { printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[%s]}}}}}' "$1"; }
git -C "$repo" checkout -q -b jg9712 main
jg_h="$(git -C "$repo" rev-parse HEAD)"
jg() { out="$(cd "$repo" && PATH="$tmp/thbin:$PATH" bash "$RR" judge-go --branch jg9712 --head "$jg_h" "$@" 2>&1)"; rc=$?; }
export STUB_PRS='[{"number":5053}]'
STUB_THREADS="$(th_page "$th_resolved,$th_open")"; export STUB_THREADS
jg
assert_eq "$rc" "8" "9712 judge-go refuses while PR 5053 has an unresolved thread"
assert_has "$out" "scripts/jira/src/policy.ts:88" "9712 the refusal names the thread's file and line"
assert_has "$out" "coderabbitai at 2026-11-09T05:07:51Z" "9712 the refusal names who posted it and when"
assert_has "$out" "--open-threads-ok" "9712 the refusal names the chief's override"
assert_lacks "$out" "README.md" "9712 a resolved thread is not named"
jg --open-threads-ok "chief ruled the thread answered in the PR body"
assert_eq "$rc" "1" "9712 the override passes the thread read and reaches the round check"
assert_has "$out" "WARNING" "9712 the override warns loudly"
assert_has "$out" "scripts/jira/src/policy.ts:88" "9712 the override still names the open thread"
jg --open-threads-ok 'bad "quote"'
assert_eq "$rc" "2" "9712 an override reason that cannot sit in a ledger row is refused"
STUB_THREADS="$(th_page "$th_resolved")"; export STUB_THREADS
jg
assert_eq "$rc:$(case "$out" in (*"0 of 3"*) echo round ;; esac)" "1:round" "control: every thread resolved, judge-go reaches the round check"
STUB_PRS='[]' STUB_THREADS="$(th_page "$th_open")" jg
assert_eq "$rc" "1" "control: a branch with no open PR has no thread to read"
STUB_THREADS_FAIL=1 jg
assert_eq "$rc" "1" "an unreadable thread read does not stand in for a clean one: it warns and goes on"
assert_has "$out" "could not read the review threads" "the unreadable read is named"
unset STUB_PRS STUB_THREADS
git -C "$repo" checkout -q main 2>/dev/null

# shellcheck source=../lib/qmd-bounded.sh
# shellcheck disable=SC1091
. "$fx/scripts/lib/qmd-bounded.sh"
unset CR_REVIEW_START_TIMEOUT_SECS RR_STUB_BOUND RR_STUB_NODE RR_STUB_GIT RR_STUB_GH RR_STUB_PS RR_STUB_LOCKLIB
sb="$tmp/stub-bin"
RRTMP="$tmp/rr-tmp"
mkdir -p "$sb" "$RRTMP"
RR_REAL_NODE="$(command -v node)"; RR_REAL_GIT="$(command -v git)"; RR_REAL_PS="$(command -v ps)"; RR_REAL_SLEEP="$(command -v sleep)"
RR_REAL_GH="$tmp/prbin/gh"
RR_GATE="$tmp/rr.gate"
export RR_REAL_NODE RR_REAL_GIT RR_REAL_PS RR_REAL_GH RR_REAL_SLEEP RR_GATE
cat > "$sb/node" <<'STUB'
#!/usr/bin/env bash
tag="rr-stub-${RR_STUB_TAG:-x}"
hold() {
    local n=0
    if [ "${RR_STUB_BOUND:-}" != gate ]; then "$RR_REAL_SLEEP" 1; return; fi
    while [ ! -e "$RR_GATE.stopped" ] && [ "$n" -lt 1200 ]; do n=$((n + 1)); "$RR_REAL_SLEEP" 0.1; done
}
case "${RR_STUB_NODE:-}" in
    hang) [ "${MODE:-}" != avail ] || exec -a "$tag" "$RR_REAL_SLEEP" 600 ;;
    holder) [ "${3:-}" != before ] || ( exec -a "$tag" "$RR_REAL_SLEEP" 300 & ) ;;
    slow) [ "${MODE:-}" != avail ] || hold ;;
    slow-seen) [ "${MODE:-}" != seen ] || hold ;;
    term-trap) [ "${MODE:-}" != avail ] || exec bash -c 'trap "" TERM; exec -a "$0" "$RR_REAL_SLEEP" 600' "$tag" ;;
esac
exec "$RR_REAL_NODE" "$@"
STUB
cat > "$sb/git" <<'STUB'
#!/usr/bin/env bash
if [ "${RR_STUB_GIT:-}" = hang-ancestor ] && [ "${1:-}" = merge-base ] && [ "${2:-}" = --is-ancestor ]; then
    exec -a "rr-stub-${RR_STUB_TAG:-x}" "$RR_REAL_SLEEP" 600
fi
exec "$RR_REAL_GIT" "$@"
STUB
cat > "$sb/gh" <<'STUB'
#!/usr/bin/env bash
if [ "${RR_STUB_GH:-}" = hang-pr-view ] && [ "${1:-}" = pr ] && [ "${2:-}" = view ]; then
    exec -a "rr-stub-${RR_STUB_TAG:-x}" "$RR_REAL_SLEEP" 600
fi
exec "$RR_REAL_GH" "$@"
STUB
cat > "$sb/ps" <<'STUB'
#!/usr/bin/env bash
case "${RR_STUB_PS:-}" in
    hang) for a in "$@"; do [ "$a" != -A ] || exec -a "rr-stub-${RR_STUB_TAG:-x}" "$RR_REAL_SLEEP" 600; done ;;
    fail-ppid) if [ "${1:-}" = -o ] && [ "${2:-}" = "ppid=" ]; then exit 0; fi ;;
esac
exec "$RR_REAL_PS" "$@"
STUB
# The start's bound waits for an event, so a slow machine cannot end it early:
# RR_STUB_BOUND=hung runs its seconds once the stub hangs, =gate ends it when the row opens RR_GATE.
# From then on each wait the program asks for is written down: that sum, not the clock, is how long a refusal takes.
cat > "$sb/sleep" <<'STUB'
#!/usr/bin/env bash
if [ -n "${RR_STUB_BOUND:-}" ] && [ "${1:-}" = "${CR_REVIEW_START_TIMEOUT_SECS:-}" ]; then
    n=0
    while [ "$n" -lt 1200 ]; do
        case "$RR_STUB_BOUND" in
            hung) ! pgrep -f "rr-stub-$RR_STUB_TAG" >/dev/null 2>&1 || break ;;
            gate) [ ! -e "$RR_GATE" ] || break ;;
        esac
        n=$((n + 1)); "$RR_REAL_SLEEP" 0.1
    done
    : > "$RR_GATE.waits"
    [ "$RR_STUB_BOUND" != gate ] || exit 0
elif [ -e "$RR_GATE.waits" ]; then
    printf '%s\n' "${1:-}" >> "$RR_GATE.waits"
fi
exec "$RR_REAL_SLEEP" "$@"
STUB
chmod +x "$sb/node" "$sb/git" "$sb/gh" "$sb/ps" "$sb/sleep"
mv "$fx/scripts/lib/shared-branch-lock.sh" "$fx/scripts/lib/shared-branch-lock-real.sh"
cat > "$fx/scripts/lib/shared-branch-lock.sh" <<'STUB'
#!/usr/bin/env bash
here="$(cd "$(dirname "$0")" && pwd)"
if [ -n "${RR_STUB_LOCKLIB:-}" ] && [ -e "${RR_STUB_LOCKMARK:-/nonexistent}" ]; then
    case "$RR_STUB_LOCKLIB:${1:-}" in
        hang-status:status|hang-release:release-if-owner)
            exec bash -c 'trap "" TERM; exec -a "$0" "$RR_REAL_SLEEP" 600' "rr-stub-${RR_STUB_TAG:-x}" ;;
    esac
fi
exec bash "$here/shared-branch-lock-real.sh" "$@"
STUB
LOCKLIB="$fx/scripts/lib/shared-branch-lock.sh"

rr_branch() {
    rb="$1"
    git -C "$repo" checkout -q -b "$rb" "$head_b" 2>/dev/null || { fail "$1: fixture branch"; return 1; }
    [ "${2:-}" = settled ] || return 0
    (cd "$repo" && bash "$RR" start --branch "$rb" --head "$head_a" >/dev/null 2>&1) || fail "$1: round 1 fixture"
    CR_LEDGER="$ledger" bash "$LA" avail --branch "$rb" --head "$head_a" --model "stub-$rb" --status ok >/dev/null 2>&1 || fail "$1: avail fixture"
}
rr_save() { rm -rf "$tmp/rr-save"; cp -R "$git_dir/cr-review-rounds" "$tmp/rr-save"; }
rr_restore() { rm -rf "$git_dir/cr-review-rounds"; cp -R "$tmp/rr-save" "$git_dir/cr-review-rounds"; }
rr_begin() {
    row="$1"
    RR_STUB_TAG="$1-$$"; export RR_STUB_TAG
    rr_branch "$1" "${2:-settled}"
    rr_save
}
rr_end() { pkill -KILL -f "rr-stub-$RR_STUB_TAG" 2>/dev/null; git -C "$repo" checkout -q main 2>/dev/null; return 0; }
rr_lock_status() { (cd "$repo" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash "$LOCKLIB" status . "$1" 2>&1); }
rr_wait_tag() {
    local n=0
    while ! pgrep -f "rr-stub-$RR_STUB_TAG" >/dev/null 2>&1; do
        n=$((n + 1)); [ "$n" -le 1200 ] || return 1
        sleep 0.1
    done
}
rr_reap() {
    local n=0
    while kill -0 "$1" 2>/dev/null && [ "$n" -lt $(($2 * 10)) ]; do n=$((n + 1)); sleep 0.1; done
    kill -KILL "$1" 2>/dev/null
    wait "$1" 2>/dev/null; reap_rc=$?
}
rr_run_to() {
    local secs="$1"
    shift
    rm -f "$RR_GATE" "$RR_GATE.waits"
    (
        cd "$repo" || exit 1
        # shellcheck disable=SC2030
        export PATH="$sb:$PATH" TMPDIR="$RRTMP" RR_ERRF="$tmp/rr.err"
        : > "$RR_ERRF"
        # shellcheck disable=SC2016
        qmd_bounded "$secs" bash -c 'x="$(bash "$0" start "$@" 2>"$RR_ERRF")"; rc=$?; printf %s "$x"; exit "$rc"' "$RR" "$@"
    ) > "$tmp/rr.out" 2>/dev/null
    printf '%s\n' "$?" > "$tmp/rr.rc"
    cat "$RR_GATE.waits" 2>/dev/null | awk -v s="$B" '{ s += $1 } END { printf "%.0f\n", s }' > "$tmp/rr.dur"
}
rr_load() { sout="$(cat "$tmp/rr.out")"; serr="$(cat "$tmp/rr.err")"; src="$(cat "$tmp/rr.rc")"; sdur="$(cat "$tmp/rr.dur")"; }
rr_run() { rr_run_to "$@"; rr_load; }
assert_under() { if [ "$1" -lt "$2" ]; then pass "$3"; else fail "$3 (waits of ${1}s, want under ${2}s)"; fi; }
assert_nonempty() { if [ -n "$1" ]; then pass "$2"; else fail "$2 (empty)"; fi; }
assert_gone() { if pgrep -f "rr-stub-$RR_STUB_TAG" >/dev/null 2>&1; then fail "$1 (a stub process is still running)"; else pass "$1"; fi; }
rr_sig_run() {
    # shellcheck disable=SC2031
    ( cd "$repo" && PATH="$sb:$PATH" TMPDIR="$RRTMP" RR_STUB_NODE=hang exec bash "$RR" start --branch "$rb" --head "$head_b" >"$tmp/sg.out" 2>"$tmp/sg.err" ) &
    sg_pid=$!
    rr_wait_tag
    sleep 1
    kill -TERM "$sg_pid" 2>/dev/null
    rr_reap "$sg_pid" 20
    sg_rc="$reap_rc"; sg_err="$(cat "$tmp/sg.err")"
    pkill -KILL -f "rr-stub-$RR_STUB_TAG" 2>/dev/null
}
rr_stop_run() {
    local o="" sp i=0 d f="$3" pair=0
    rm -rf "$RRTMP"/review-round-start.*
    rm -f "$tmp/ss.rc" "$RR_GATE" "$RR_GATE.stopped" "$RR_GATE.waits"
    # shellcheck disable=SC2031
    ( cd "$repo" && PATH="$sb:$PATH" TMPDIR="$RRTMP" RR_STUB_BOUND=gate CR_REVIEW_START_TIMEOUT_SECS="$B" bash "$RR" start --branch "$1" --head "$2" >"$tmp/ss.out" 2>"$tmp/ss.err"; printf '%s\n' "$?" > "$tmp/ss.rc" ) &
    sp=$!
    while [ -z "$o" ] && [ "$i" -lt 1200 ] && kill -0 "$sp" 2>/dev/null; do
        o="$(ps -A -o pid=,ppid= | awk -v p="$sp" '$2 == p { print $1; exit }')"
        [ -n "$o" ] || { i=$((i + 1)); sleep 0.05; }
    done
    i=0
    ss_paired=0
    while [ -n "$o" ] && [ "$i" -lt 1200 ] && kill -0 "$o" 2>/dev/null; do
        pair="$(ps -A -o pid=,ppid=,pgid= | awk -v o="$o" '$2 == o && $1 == $3 { n++ } END { print n + 0 }')"
        [ "$pair" -lt 2 ] || break
        i=$((i + 1)); sleep 0.05
    done
    if [ "$pair" -ge 2 ]; then
        ss_paired=1
        kill -STOP "$o"
        : > "$RR_GATE.stopped"
        for d in "$RRTMP"/review-round-start.*; do [ -d "$d" ] && break; done
        i=0
        while [ "$i" -lt 1200 ]; do
            if [ -s "$d/$f" ] && ps -A -o ppid=,stat= | awk -v o="$o" '$1 == o && $2 ~ /^Z/ { z = 1 } END { exit !z }'; then : > "$RR_GATE"; fi
            [ ! -e "$d/flag" ] || break
            i=$((i + 1)); sleep 0.1
        done
        kill -CONT "$o"
    fi
    rr_reap "$sp" 60
    ss_rc="$(cat "$tmp/ss.rc" 2>/dev/null)"; ss_out="$(cat "$tmp/ss.out")"; ss_err="$(cat "$tmp/ss.err")"
}

RR_STUB_TAG="selfcheck-$$"; export RR_STUB_TAG
MODE=avail RR_STUB_NODE=hang qmd_bounded 2 "$sb/node" -e 1 >/dev/null 2>&1
sc_rc=$?
pkill -KILL -f "rr-stub-$RR_STUB_TAG" 2>/dev/null
if [ "$sc_rc" -ne 124 ]; then
    fail "start-bounded: the node stub in $sb does not hang under MODE=avail (rc $sc_rc)"
    printf 'FAIL test-review-round (%s failures)\n' "$fails" >&2
    exit 1
fi

B=3
CAP=200
LOCK_CAPS=20

if [ "${RR_PART:-a}" = a ]; then
row=start-bounded-hung-child-stops
rr_begin "$row"
RR_STUB_NODE=hang RR_STUB_BOUND=hung CR_REVIEW_START_TIMEOUT_SECS="$B" rr_run "$CAP" --branch "$rb" --head "$head_b"
assert_eq "$src" "5" "$row: a hung child ends in a refusal, exit 5"
assert_under "$sdur" $((B + LOCK_CAPS + 7)) "$row: the refusal waits at most the bound, the two lock caps and 7 s"
assert_has "$serr" "did not finish within ${B}s" "$row: the refusal says the bound"
assert_has "$serr" "last step: reviewed-head" "$row: the refusal names the step"
assert_has "$serr" "rr-stub-" "$row: the refusal names the stuck process"
assert_has "$serr" "the counter lock it held was released" "$row: the refusal says the lock was released"
rr_end

row=start-bounded-hung-increment-stops
rr_begin "$row"
RR_STUB_GIT=hang-ancestor RR_STUB_BOUND=hung CR_REVIEW_START_TIMEOUT_SECS="$B" rr_run "$CAP" --branch "$rb" --head "$head_b"
assert_eq "$src" "5" "$row: a hung git child ends in a refusal, exit 5"
assert_under "$sdur" $((B + LOCK_CAPS + 7)) "$row: the refusal waits at most the bound, the two lock caps and 7 s"
assert_has "$serr" "last step: increment" "$row: the refusal names the increment step"
rr_end

row=start-pr-bounded-authorize-stops
rr_begin "$row" plain
STUB_LOGIN=Goomal STUB_ID=U_goomal STUB_OID="$h1" RR_STUB_GH=hang-pr-view RR_STUB_BOUND=hung CR_REVIEW_START_TIMEOUT_SECS="$B" rr_run "$CAP" --pr 31 --head "$h1"
assert_eq "$src" "5" "$row: a hung gh read ends in a refusal, exit 5"
assert_under "$sdur" $((B + LOCK_CAPS + 7)) "$row: the refusal waits at most the bound, the two lock caps and 7 s"
assert_has "$serr" "did not finish within ${B}s" "$row: the refusal says the bound"
assert_has "$serr" "last step: authorize" "$row: the refusal names the authorize step"
assert_eq "$(rr_lock_status outside-31)" "free" "$row: the lock for outside-31 is free"
rr_end

row=start-bounded-ps-hangs
rr_begin "$row"
RR_STUB_NODE=hang RR_STUB_PS=hang RR_STUB_BOUND=hung CR_REVIEW_START_TIMEOUT_SECS="$B" rr_run "$CAP" --branch "$rb" --head "$head_b"
assert_eq "$src" "5" "$row: a hung ps still ends in a refusal, exit 5"
assert_under "$sdur" $((B + LOCK_CAPS + 7)) "$row: the refusal waits at most the bound, the two lock caps and 7 s"
assert_has "$serr" "tree not read" "$row: the refusal says the tree was not read"
rr_end

for lk in status release; do
    row="start-bounded-lock-$lk-hangs"
    rr_begin "$row"
    lm="$tmp/lockmark.$lk"; rm -f "$lm"
    if [ "$lk" = status ]; then lim=$((B + 6 + 11 + 3)); else lim=$((B + 6 + 22 + 3)); fi
    (RR_STUB_NODE=hang RR_STUB_LOCKLIB="hang-$lk" RR_STUB_LOCKMARK="$lm" QMD_KILL_GRACE_SECS=60 RR_STUB_BOUND=gate CR_REVIEW_START_TIMEOUT_SECS="$B" \
        rr_run_to "$CAP" --branch "$rb" --head "$head_b") &
    bgp=$!
    rr_wait_tag && : > "$lm"
    : > "$RR_GATE"
    wait "$bgp"
    rr_load
    assert_eq "$src" "5" "$row: a hung lock call still ends in a refusal, exit 5"
    assert_under "$sdur" "$lim" "$row: the refusal comes inside the bound plus the lock caps"
    assert_has "$serr" "the counter lock was not checked" "$row: the refusal says the lock was not checked"
    rr_end
    (cd "$repo" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash "$LOCKLIB" release . "$rb" >/dev/null 2>&1)
done

row=start-detached-holder-returns
rr_begin "$row"
RR_STUB_NODE=holder rr_run "$CAP" --branch "$rb" --head "$head_b"
assert_eq "$src" "0" "$row: a start whose child outlives it still returns"
if pgrep -f "rr-stub-$RR_STUB_TAG" >/dev/null 2>&1; then
    pass "$row: the capture returned while the child still held the descriptor"
else
    fail "$row: the child was missing when the capture returned"
fi
assert_nonempty "$sout" "$row: the capture holds the round answer"
rr_end

row=start-bounded-fast-same-output
rr_begin "$row"
rr_restore
(cd "$repo" && bash "$RR" start --branch "$rb" --head "$head_b" >"$tmp/i2.a.out" 2>"$tmp/i2.a.err"); a_rc=$?
rr_restore
(cd "$repo" && bash -c '_RR_START_INNER=1 _RR_START_CALLER=$PPID bash "$0" start --branch "$1" --head "$2" >"$3" 2>"$4"; r=$?; exit "$r"' \
    "$RR" "$rb" "$head_b" "$tmp/i2.b.out" "$tmp/i2.b.err"); b_rc=$?
assert_eq "$a_rc:$b_rc" "0:0" "$row: both runs exit 0"
if [ -s "$tmp/i2.a.out" ] && cmp -s "$tmp/i2.a.out" "$tmp/i2.b.out"; then pass "$row: stdout is byte-equal to the body alone"; else fail "$row: stdout differs from the body alone"; fi
if cmp -s "$tmp/i2.a.err" "$tmp/i2.b.err"; then pass "$row: stderr is byte-equal to the body alone"; else fail "$row: stderr differs from the body alone"; fi
rr_end

row=start-bounded-answer-after-bound
rr_begin "$row"
RR_STUB_NODE=slow rr_stop_run "$rb" "$head_b" out
assert_eq "$ss_rc" "0" "$row: an answered start is not refused after the bound"
assert_nonempty "$ss_out" "$row: the answer is printed"
assert_lacks "$ss_err" "did not finish" "$row: no refusal line"
rr_end

row=start-bounded-self-exit-after-bound
rr_begin "$row" plain
(cd "$repo" && bash "$RR" start --branch "$rb" --head "$head_a" >/dev/null 2>&1) || fail "$row: round 1 fixture"
rr_save
k=0
while [ "$k" -lt 5 ]; do
    k=$((k + 1))
    rr_restore
    RR_STUB_NODE=slow-seen rr_stop_run "$rb" "$head_b" err
    assert_eq "$ss_rc" "8" "$row: run $k: a body that exits 8 by itself keeps its code"
    assert_has "$ss_err" "a dead round" "$row: run $k: the body's own stderr line is kept"
    assert_lacks "$ss_err" "did not finish" "$row: run $k: no refusal line"
    [ "$ss_paired" -eq 1 ] || break
done
rr_end

row=start-bounded-no-late-refusal
rr_begin "$row"
k=0; nl_bad=0
while [ "$k" -lt 10 ] && [ "$nl_bad" -eq 0 ]; do
    k=$((k + 1))
    rr_restore
    RR_STUB_NODE=slow rr_run "$CAP" --branch "$rb" --head "$head_b"
    if [ "$src" != 0 ] || [ -z "$sout" ]; then nl_bad=1; fail "$row: run $k: rc $src, answer '$sout', stderr: $serr"; fi
done
[ "$nl_bad" -ne 0 ] || pass "$row: ten slow starts inside the bound all answer"
rr_end

row=start-bounded-cleans-tree-and-lock
rr_begin "$row"
RR_STUB_NODE=hang RR_STUB_BOUND=hung CR_REVIEW_START_TIMEOUT_SECS="$B" rr_run "$CAP" --branch "$rb" --head "$head_b"
assert_eq "$src" "5" "$row: the hung start is refused, exit 5"
assert_gone "$row: no stub process is left"
assert_eq "$(rr_lock_status "$rb")" "free" "$row: the lock is free"
rr_run "$CAP" --branch "$rb" --head "$head_b"
assert_eq "$src" "0" "$row: the next plain start exits 0"
assert_nonempty "$sout" "$row: the next plain start gives an answer"
rr_end

row=start-bounded-term-trapping-child
rr_begin "$row"
RR_STUB_NODE=term-trap RR_STUB_BOUND=hung CR_REVIEW_START_TIMEOUT_SECS="$B" rr_run "$CAP" --branch "$rb" --head "$head_b"
assert_eq "$src" "5" "$row: a child that ignores TERM is still refused, exit 5"
assert_gone "$row: the TERM-ignoring child is gone"
rr_end

row=start-bounded-lock-other-owner-kept
rr_begin "$row"
lockdir="$git_dir/himmel-cr-review-round/$rb.lock"
(RR_STUB_NODE=hang RR_STUB_BOUND=gate CR_REVIEW_START_TIMEOUT_SECS="$B" rr_run_to "$CAP" --branch "$rb" --head "$head_b") &
bgp=$!
rr_wait_tag
mv "$lockdir" "$lockdir.aside" 2>/dev/null
sleep 300 &
spid=$!
(cd "$repo" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round SHARED_BRANCH_LOCK_HOLDER_PID="$spid" bash "$LOCKLIB" acquire . "$rb" row >/dev/null 2>&1)
: > "$RR_GATE"
wait "$bgp"
rr_load
assert_eq "$src" "5" "$row: the start is refused, exit 5"
assert_has "$serr" "it holds no counter lock" "$row: the refusal says it holds no counter lock"
assert_has "$(rr_lock_status "$rb")" "\"pid\":$spid" "$row: the lock still names the other holder"
kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null
(cd "$repo" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash "$LOCKLIB" release . "$rb" >/dev/null 2>&1)
rm -rf "$lockdir.aside"
rr_end

row=start-bounded-lock-no-owner
rr_begin "$row"
lockdir="$git_dir/himmel-cr-review-round/$rb.lock"
(RR_STUB_NODE=hang RR_STUB_BOUND=gate CR_REVIEW_START_TIMEOUT_SECS="$B" rr_run_to "$CAP" --branch "$rb" --head "$head_b") &
bgp=$!
rr_wait_tag
rm -f "$lockdir/owner.json"
: > "$RR_GATE"
wait "$bgp"
rr_load
assert_eq "$src" "5" "$row: the start is refused, exit 5"
assert_has "$serr" "has no owner record; if no start or grant is running" "$row: the refusal names the missing owner record"
(cd "$repo" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash "$LOCKLIB" release . "$rb" >/dev/null 2>&1)
rr_end

row=start-bounded-signal-cleans
rr_begin "$row"
rr_sig_run
assert_eq "$sg_rc" "5" "$row: TERM to the outer ends in a refusal, exit 5"
assert_has "$sg_err" "was stopped by signal inside its 240s bound" "$row: the refusal says the signal"
assert_gone "$row: no stub process is left"
assert_eq "$(rr_lock_status "$rb")" "free" "$row: the lock is free"
(cd "$repo" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash "$LOCKLIB" release . "$rb" >/dev/null 2>&1)
rr_end

wp="$tmp/wrap.pid"
rr_wrap_start() {
    bash -c 'echo $$ > "$1"; cd "$2"; bash "$3" start --branch "$4" --head "$5" >"$6" 2>&1; true' _ "$wp" "$repo" "$RR" "$1" "$2" "$tmp/wrap.out"
}
snapf() { printf '%s' "$git_dir/cr-review-rounds/$1.start.bak"; }
row=start-bounded-caller-pid
rr_begin "$row" plain
rr_wrap_start "$rb" "$head_b"
want="$(cat "$wp")"
assert_eq "$(sed -n 's/^pid //p' "$(snapf "$rb")")" "$want" "$row: the snapshot names the shell that ran start"
assert_eq "$(cat "$git_dir/cr-review-rounds/$rb.delta.run")" "$want" "$row: .delta.run names the shell that ran start"
rr_end

row=start-bounded-continue-caller-pid
rr_begin "$row" plain
bash -c 'cd "$1"; bash "$2" start --branch "$3" --head "$4" >/dev/null 2>&1; true' _ "$repo" "$RR" "$rb" "$head_b"
dead="$(sed -n 's/^pid //p' "$(snapf "$rb")")"
if [ -n "$dead" ] && ! kill -0 "$dead" 2>/dev/null; then pass "$row: the setup shell has ended"; else fail "$row: the setup shell ($dead) is still alive"; fi
rr_wrap_start "$rb" "$head_b"
want="$(cat "$wp")"
assert_has "$(cat "$(snapf "$rb")")" "continued 1" "$row: the restart continues the snapshot"
assert_eq "$(sed -n 's/^pid //p' "$(snapf "$rb")")" "$want" "$row: the snapshot now names the restarting shell"
assert_eq "$(cat "$git_dir/cr-review-rounds/$rb.delta.run")" "$want" "$row: .delta.run names the restarting shell"
rr_end

row=start-pr-bounded-caller-pid
rr_begin "$row" plain
bash -c 'echo $$ > "$1"; cd "$2"; export PATH="$3:$PATH" STUB_LOGIN=Goomal STUB_ID=U_goomal STUB_OID="$5"; bash "$4" start --pr 33 --head "$5" >/dev/null 2>&1; bash "$4" start --pr 33 --head "$5" >/dev/null 2>&1; true' _ "$wp" "$repo" "$sb" "$RR" "$h1"
want="$(cat "$wp")"
assert_eq "$(sort -u "$git_dir/cr-review-rounds/outside-33.delta.run")" "$want" "$row: outside-33.delta.run names the shell that ran start"
assert_eq "$(wc -l < "$git_dir/cr-review-rounds/outside-33.delta.run" | tr -d ' ')" "2" "$row: a second start at the same head appends it again"
rr_end

row=start-bounded-delta-restart-caller
rr_begin "$row" plain
dr_h1="$(git -C "$repo" rev-parse HEAD)"
bash -c 'cd "$1"; bash "$2" start --branch "$3" --head "$4" >/dev/null 2>&1; true' _ "$repo" "$RR" "$rb" "$dr_h1"
CR_LEDGER="$ledger" bash "$LA" avail --branch "$rb" --head "$dr_h1" --model "stub-$rb" --status ok >/dev/null 2>&1
for n in 2 3; do
    printf 'dr%s\n' "$n" >> "$repo/f.txt"; git -C "$repo" commit -q -am "$row $n"
    dr_h="$(git -C "$repo" rev-parse HEAD)"
    bash -c 'cd "$1"; bash "$2" start --branch "$3" --head "$4" >/dev/null 2>&1; true' _ "$repo" "$RR" "$rb" "$dr_h"
    CR_LEDGER="$ledger" bash "$LA" avail --branch "$rb" --head "$dr_h" --model "stub-$rb" --status ok >/dev/null 2>&1
done
TW_FILE=z.sh real_row "$rb" "$dr_h" dr-1 "" "a finding at the third round"
printf 'dr4\n' >> "$repo/f.txt"; git -C "$repo" commit -q -am "$row 4"
dr_h4="$(git -C "$repo" rev-parse HEAD)"
bash -c 'cd "$1"; bash "$2" start --branch "$3" --head "$4" >"$5" 2>&1; true' _ "$repo" "$RR" "$rb" "$dr_h4" "$tmp/dr.first"
wp_first="$(cat "$tmp/dr.first")"
case "$wp_first" in *delta*) pass "$row: the post-cap start is a delta round" ;; *) fail "$row: the post-cap start was not a delta round ($wp_first)" ;; esac
CR_LEDGER="$ledger" bash "$LA" avail --branch "$rb" --head "$dr_h4" --model "stub-$rb" --status unavailable >/dev/null 2>&1
bash -c 'echo $$ > "$1"; cd "$2"; bash "$3" start --branch "$4" --head "$5" >"$6" 2>&1; echo "rc=$?" >> "$6"; true' _ "$wp" "$repo" "$RR" "$rb" "$dr_h4" "$tmp/dr.again"
case "$(cat "$tmp/dr.again")" in *delta*rc=0*) pass "$row: the restart reuses the pending delta" ;; *) fail "$row: the restart did not reuse the pending delta ($(cat "$tmp/dr.again"))" ;; esac
rr_end

row=start-bounded-live-restart
rr_begin "$row" plain
bash -c 'cd "$1"; bash "$2" start --branch "$3" --head "$4" >"$5" 2>&1; echo "rc=$?" >> "$5"; bash "$2" start --branch "$3" --head "$4" >"$6" 2>&1; echo "rc=$?" >> "$6"; true' _ "$repo" "$RR" "$rb" "$head_b" "$tmp/lr.1" "$tmp/lr.2"
assert_has "$(cat "$tmp/lr.1")" "rc=0" "$row: the first start exits 0"
assert_has "$(cat "$tmp/lr.2")" "rc=0" "$row: the restart from the same shell exits 0"
assert_has "$(cat "$(snapf "$rb")")" "continued 1" "$row: the restart is answered from the snapshot"
rr_end

row=start-body-unconfirmed-caller-refused
rr_begin "$row"
sleep 0 & dead_pid=$!; wait "$dead_pid" 2>/dev/null
before_ub="$(cat "$git_dir/cr-review-rounds/$rb".* 2>/dev/null | cksum)"
ub_err="$(cd "$repo" && _RR_START_INNER=1 _RR_START_CALLER="$dead_pid" bash "$RR" start --branch "$rb" --head "$head_b" 2>&1 >/dev/null)"; ub_rc=$?
assert_eq "$ub_rc" "5" "$row: a body whose caller cannot be confirmed exits 5"
assert_has "$ub_err" "cannot confirm the caller" "$row: it says so"
assert_eq "$(cat "$git_dir/cr-review-rounds/$rb".* 2>/dev/null | cksum)" "$before_ub" "$row: no round file changed"
rr_end

row=start-no-split-when-ps-fails
rr_begin "$row"
rr_restore
(cd "$repo" && bash "$RR" start --branch "$rb" --head "$head_b" >"$tmp/ns.ref.out" 2>"$tmp/ns.ref.err"); ref_rc=$?
rr_restore
# shellcheck disable=SC2031
(cd "$repo" && PATH="$sb:$PATH" RR_STUB_PS=fail-ppid bash "$RR" start --branch "$rb" --head "$head_b" >"$tmp/ns.out" 2>"$tmp/ns.err"); ns_rc=$?
assert_eq "$ns_rc" "$ref_rc" "$row: the exit code is the plain start's"
if cmp -s "$tmp/ns.out" "$tmp/ns.ref.out"; then pass "$row: stdout is the plain start's"; else fail "$row: stdout differs from the plain start"; fi
assert_has "$(sed -n '1p' "$tmp/ns.err")" "review-round: start runs unbounded" "$row: the first stderr line says start runs unbounded"
if [ "$(sed -n '2,$p' "$tmp/ns.err")" = "$(cat "$tmp/ns.ref.err")" ]; then pass "$row: the rest of stderr is the plain start's"; else fail "$row: the rest of stderr differs from the plain start"; fi
rr_end

row=start-bounded-lib-absent
rr_begin "$row"
rr_restore
(cd "$repo" && bash "$RR" start --branch "$rb" --head "$head_b" >"$tmp/la.ref.out" 2>"$tmp/la.ref.err")
mv "$fx/scripts/lib/qmd-bounded.sh" "$fx/scripts/lib/qmd-bounded.sh.away"
rr_restore
(cd "$repo" && bash "$RR" start --branch "$rb" --head "$head_b" >"$tmp/la.out" 2>"$tmp/la.err")
if cmp -s "$tmp/la.out" "$tmp/la.ref.out" && cmp -s "$tmp/la.err" "$tmp/la.ref.err"; then pass "$row: a fast start without the library is the same start"; else fail "$row: a fast start without the library differs"; fi
rr_restore
RR_STUB_NODE=hang RR_STUB_BOUND=hung CR_REVIEW_START_TIMEOUT_SECS="$B" rr_run "$CAP" --branch "$rb" --head "$head_b"
assert_eq "$src" "5" "$row: a hung start without the library is refused, exit 5"
assert_has "$serr" "the counter lock was not checked" "$row: the refusal says the lock was not checked"
mv "$fx/scripts/lib/qmd-bounded.sh.away" "$fx/scripts/lib/qmd-bounded.sh"
(cd "$repo" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash "$LOCKLIB" release . "$rb" >/dev/null 2>&1)
rr_end

row=start-bounded-bound-parse
rr_begin "$row"
for bp in 0 281 abc "" 280; do
    rr_restore
    want_n=240; [ "$bp" != 280 ] || want_n=280
    CR_REVIEW_START_TIMEOUT_SECS="$bp" rr_sig_run
    assert_has "$sg_err" "stopped by signal inside its ${want_n}s bound" "$row: '$bp' reads as ${want_n}s"
    (cd "$repo" && SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash "$LOCKLIB" release . "$rb" >/dev/null 2>&1)
done
rr_end

row=start-bounded-no-temp-left
# shellcheck disable=SC2012
left="$(ls -d "$RRTMP"/review-round-start.* 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "$left" "0" "$row: no review-round-start directory is left after the success, refusal and signal rows"
fi

if [ "${RR_PART:-a}" = b ]; then
git -C "$repo" checkout -q main 2>/dev/null

cp "$HERE/../lib/"{project-mode,ticket-status,required-checks,prim,status-marker}.sh "$fx/scripts/lib/" || exit 1
mkdir -p "$fx/scripts/ci" "$fx/scripts/jira/dist" "$tmp/defer-bin"
cp "$HERE/../ci/ci-trust-paths-core.txt" "$fx/scripts/ci/" || exit 1
cat > "$tmp/defer-bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
    'pr list')
        [ "${STUB_PR:-open}" != none ] || exit 0
        case "$*" in
            *'--json title'*) [ "${STUB_PR:-open}" != no-title ] || exit 1; echo "${STUB_TITLE:-[ACME-11392] replay}" ;;
            *) echo 6158 ;;
        esac ;;
    'repo view') echo 'example/replay main' ;;
    'api repos/example/replay/contents/scripts/ci/ci-trust-paths.txt?ref=main') cat "$CORE_TRUST" ;;
    'api repos/example/replay/pulls/6158') printf '%s|1\n' "$PR_HEAD" ;;
    'api repos/example/replay/pulls/6158/files') printf 'f.txt\t\n' ;;
    *) exit 1 ;;
esac
STUB
cat > "$fx/scripts/jira/dist/index.js" <<'STUB'
const fs = require("fs");
fs.appendFileSync(process.env.JIRA_LOG + ".calls", process.argv.slice(2).join(" ") + "\n");
if (process.argv[2] !== "comment" || process.argv[3] !== "ACME-11392") process.exit(1);
fs.appendFileSync(process.env.JIRA_LOG, fs.readFileSync(process.argv[5]));
STUB
printf '#!/usr/bin/env bash\ncat >/dev/null\n' > "$fx/scripts/cr/write-verdicts.sh"
cat > "$fx/scripts/cr/clear-review-marker.sh" <<'STUB'
#!/usr/bin/env bash
bash "${0%/*}/review-round.sh" promote --check --branch "$1" --head "$PR_HEAD" || exit 14
rm ".git/cr-pending/$1"
STUB
chmod +x "$tmp/defer-bin/gh"
git -C "$repo" checkout -qb rr-earlier "$head_b" || exit 1
mkdir -p "$git_dir/cr-review-rounds" "$git_dir/cr-pending"
printf '2\n' > "$git_dir/cr-review-rounds/rr-earlier.round"
reviewed_head="$head_b"
defer_earlier() {
    out="$(cd "$repo" && PATH="$tmp/defer-bin:$fixture_path" GH="$tmp/defer-bin/gh" GH_CMD="$tmp/defer-bin/gh" \
        CORE_TRUST="$fx/scripts/ci/ci-trust-paths-core.txt" PR_HEAD="$reviewed_head" JIRA_LOG="$tmp/jira-notes" \
        TRACKER=jira JIRA_PROJECT_KEY=HIMMEL CR_DEFER_TO='' \
        bash "$RR" defer --branch rr-earlier --head "${reviewed_head:0:8}" "$@" 2>&1)"; rc=$?
}
: > "$ledger"
shapes
printf '{"kind":"finding","branch":"rr-earlier","head":"%s","finding_id":"r1-sug-a","severity":"sug"}\n' "${head_a:0:8}" >> "$ledger"
TW_ART=spec TW_PERSP=on
real_row rr-earlier "$head_a" r1-sug-b ""
shapes
TW_SEV=nit
real_row rr-earlier "$head_a" r1-nit ""
shapes
real_row other-branch "$head_a" foreign ""
printf '{"kind":"amend","branch":"other-branch","target_head":"%s","finding_id":"r1-sug-a","set":{"verdict":"fixed"}}\n' "${head_a:0:8}" >> "$ledger"
: > "$tmp/jira-notes"
touch "$git_dir/cr-pending/rr-earlier"
git -C "$repo" commit --allow-empty -qm 'unreviewed local commit' || exit 1
defer_earlier --defer-to ACME-9001
assert_eq "$rc" 0 "11392 PR 6158 replay closes at the abbreviated reviewed head ($out)"
for id in r1-sug-a r1-sug-b r1-nit; do
    amend="$(grep '"kind":"amend","' "$ledger" | grep '"branch":"rr-earlier"' | grep "\"finding_id\":\"$id\"")"
    assert_has "$amend" '"verdict":"deferred","fu_class":"polish"' "11392 replay defers $id as polish at R1"
    assert_has "$amend" '"reason_code":"polish"' "11392 replay records the polish reason code for $id"
    assert_lacks "$amend" 'deferred_to' "11392 replay gives $id no ticket"
done
assert_eq "$(cat "$tmp/jira-notes.calls" 2>/dev/null)" "" "NP1 a polish defer makes no tracker call"
assert_eq "$(grep -c '"kind":"amend".*"branch":"other-branch"' "$ledger")" 1 "11392 replay writes no foreign amend"
assert_eq "$(test -e "$git_dir/cr-pending/rr-earlier" && echo kept)" "" "11392 replay clears the marker"
before="$(cksum < "$ledger")"
touch "$git_dir/cr-pending/rr-earlier"
: > "$tmp/jira-notes"
defer_earlier --defer-to ACME-11392
assert_eq "$rc" 6 "11121 defer --defer-to the PR's own ticket exits 6 ($out)"
assert_has "$out" "own ticket" "11121 the refusal names the own-ticket rule"
assert_has "$out" "ACME-11392" "11121 the refusal names the ticket"
assert_eq "$(cksum < "$ledger")" "$before" "11121 the refusal writes nothing to the ledger"
assert_eq "$(test -e "$git_dir/cr-pending/rr-earlier" && echo kept)" kept "11121 the refusal keeps the marker"
assert_eq "$(cat "$tmp/jira-notes")" "" "11121 the refusal posts no note"
rm -f "$git_dir/cr-pending/rr-earlier"
cp "$ledger" "$tmp/ledger.earlier"
own_case() {
    own_b="$1"
    git -C "$repo" checkout -qB "$own_b" "$head_b" || fail "own-key fixture branch $own_b"
    mkdir -p "$git_dir/cr-review-rounds/${own_b%/*}" "$git_dir/cr-pending/${own_b%/*}"
    printf '4\n' > "$git_dir/cr-review-rounds/$own_b.round"
    touch "$git_dir/cr-pending/$own_b"
    : > "$ledger"
    real_row "$own_b" "$head_b" own-sug ""
    before="$(cksum < "$ledger")"
}
own_defer() {
    out="$(cd "$repo" && PATH="$tmp/defer-bin:$fixture_path" GH="$tmp/defer-bin/gh" GH_CMD="$tmp/defer-bin/gh" \
        CORE_TRUST="$fx/scripts/ci/ci-trust-paths-core.txt" PR_HEAD="$head_b" JIRA_LOG="$tmp/jira-notes" \
        TRACKER=jira JIRA_PROJECT_KEY=HIMMEL CR_DEFER_TO="${OWN_ENV:-}" \
        bash "$RR" defer --branch "$own_b" --head "$head_b" "$@" 2>&1)"; rc=$?
}
own_refused() {
    assert_eq "$rc" 6 "11893 $1: exit 6 ($out)"
    assert_has "$out" "own ticket" "11893 $1: the refusal names the own-ticket rule"
    assert_has "$out" "neither --defer-to nor CR_DEFER_TO" "11893 $1: the refusal names the rerun"
    assert_eq "$(cksum < "$ledger")" "$before" "11893 $1: the ledger is unchanged"
    assert_eq "$(test -e "$git_dir/cr-pending/$own_b" && echo kept)" kept "11893 $1: the marker is kept"
}
own_case fix/acme-7001-late
STUB_PR=none own_defer --defer-to ACME-7001
own_refused "own key from the branch name, no open PR"
own_case fix/acme-7001-late
STUB_PR=no-title own_defer --defer-to ACME-7001
own_refused "own key from the branch name, title unreadable"
own_case fix/acme-7001-late
OWN_ENV=ACME-7001 STUB_PR=none own_defer
own_refused "own key in CR_DEFER_TO"
own_case fix/acme-7001-late
own_defer --defer-to ACME-7001
own_refused "branch key while the title names another ticket"
own_case fix/acme-7001-late
own_defer --defer-to ACME-11392
own_refused "title key while the branch names another ticket"
STUB_PR=none own_defer
assert_eq "$rc" 0 "11893 the rerun with neither set closes ($out)"
amend="$(grep '"kind":"amend"' "$ledger")"
assert_has "$amend" '"verdict":"deferred","fu_class":"polish"' "11893 the rerun records polish"
assert_lacks "$amend" 'deferred_to' "11893 the rerun names no ticket"
assert_eq "$(test -e "$git_dir/cr-pending/$own_b" && echo kept)" "" "11893 the rerun clears the marker"
own_case fix/other-late
own_defer --defer-to ACME-011392
own_refused "title key with a leading zero"
own_case fix/other-late
STUB_TITLE='UTF-8 names [ACME-11392]' own_defer --defer-to ACME-11392
own_refused "title key behind another word and number"
for own_pair in pr-7570-acme-7001:ACME-7001 acme-7001-late:ACME-07001 acme-07001-late:ACME-7001 \
    acme-7000-acme-7001:ACME-7000 acme-7000-acme-7001:ACME-7001; do
    own_case "fix/${own_pair%:*}"
    STUB_PR=none own_defer --defer-to "${own_pair#*:}"
    own_refused "${own_pair#*:} on ${own_pair%:*}"
done
for own_other in ACME-9001 ACME-700 ACME-70011 ACME-7570; do
    own_case fix/pr-7570-acme-7001
    STUB_PR=none own_defer --defer-to "$own_other"
    assert_eq "$rc" 0 "11893 control: a defer to $own_other is taken ($out)"
    assert_has "$(grep '"kind":"amend"' "$ledger")" "\"deferred_to\":\"$own_other\"" "11893 control: the row names $own_other"
    assert_eq "$(test -e "$git_dir/cr-pending/$own_b" && echo kept)" "" "11893 control: $own_other clears the marker"
done
git -C "$repo" checkout -q rr-earlier || exit 1
cp "$tmp/ledger.earlier" "$ledger"
before="$(cksum < "$ledger")"
: > "$tmp/jira-notes"
touch "$git_dir/cr-pending/rr-earlier"
defer_earlier
assert_eq "$rc" 0 "retry at the same reviewed head succeeds ($out)"
assert_eq "$(test -e "$git_dir/cr-pending/rr-earlier" && echo kept)" "" "retry recovers clearance at the same reviewed head"
later="$(git -C "$repo" rev-parse HEAD)"
reviewed_head="$later"
touch "$git_dir/cr-pending/rr-earlier"
defer_earlier
assert_eq "$rc" 0 "settled ancestors leave a later clean defer as a no-op ($out)"
assert_eq "$(test -e "$git_dir/cr-pending/rr-earlier" && echo kept)" kept "settled ancestors do not trigger clearance at a later tip"
assert_eq "$(cksum < "$ledger")" "$before" "recovery and later no-op leave the ledger unchanged"
assert_eq "$(cat "$tmp/jira-notes")" "" "recovery and later no-op do not repost Jira notes"
reviewed_head="$head_b"
: > "$ledger"
TW_SEV=imp
real_row rr-earlier "$head_a" r1-important ""
real_row rr-earlier "$head_a" r1-lowered ""
TW_SEV=crit
real_row rr-earlier "$head_a" r1-critical ""
shapes
divergent="$(git -C "$repo" commit-tree "$head_a^{tree}" -p "$head_a" -m 'divergent review head')" || exit 1
unresolved=0123456789012345678901234567890123456789
real_row rr-earlier "$later" later ""
real_row rr-earlier "$divergent" divergent ""
real_row rr-earlier "$unresolved" unresolved ""
real_row rr-earlier "$head_a" r1-escape ""
printf '{"kind":"amend","branch":"rr-earlier","target_head":"%s","finding_id":"r1-lowered","set":{"severity":"sug","pre_existing":true,"fu_class":"polish"}}\n' "$head_a" >> "$ledger"
printf '{"kind":"amend","branch":"rr-earlier","target_head":"%s","finding_id":"r1-escape","set":{"fu_class":"escape"}}\n' "$head_a" >> "$ledger"
before="$(cksum < "$ledger")"
: > "$tmp/jira-notes"
defer_earlier
assert_eq "$rc" 4 "11392 earlier rows outside the polish route refuse"
for id in r1-important r1-critical r1-lowered r1-escape "later@$later (later head)" "divergent@$divergent (non-ancestor head)" "unresolved@$unresolved (unresolvable head)"; do
    assert_has "$out" "$id" "11392 refusal names $id"
done
assert_lacks "$out" 'review-round.sh defer --head' "11392 refusal gives no defer command for excluded rows"
assert_eq "$(cksum < "$ledger")" "$before" "11392 refusal leaves the ledger unchanged"
assert_eq "$(cat "$tmp/jira-notes")" "" "11392 refusal posts no Jira note"

export REAL_NODE
REAL_NODE="$(command -v node)"
mkdir -p "$tmp/count-bin"
cat > "$tmp/count-bin/node" <<'STUB'
#!/usr/bin/env bash
if [ -n "${NODE_LOG:-}" ] && [ "${1:-}" = -e ] && [ "${2:0:8}" = 'let s=""' ]; then
    cat > "$NODE_LOG.doc"
    "$REAL_NODE" -e 'try{const o=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const one=o!==null&&typeof o==="object"&&!Array.isArray(o);console.log(one&&"fu_class" in o&&"class_source" in o?"pending":one&&"action" in o&&"id" in o?"decision":"other")}catch(e){console.log("other")}' "$NODE_LOG.doc" >> "$NODE_LOG"
    exec < "$NODE_LOG.doc"
fi
case "${2:-}" in
    *'JSON.parse(s).pending) process.stdout.write(JSON.stringify(finding)'*)
        if [ -n "${FB_DELETE:-}${FB_SETNUM:-}" ]; then
            set -o pipefail
            "$REAL_NODE" "$@" | "$REAL_NODE" -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const e=process.env,fs=require("fs");for(const l of s.split("\n")){if(!l)continue;const o=JSON.parse(l);if(e.FB_DELETE){delete o[e.FB_DELETE];fs.appendFileSync(e.FB_LOG,"deleted "+e.FB_DELETE+" from "+o.id+"\n")}if(e.FB_SETNUM){o[e.FB_SETNUM]=5;fs.appendFileSync(e.FB_LOG,"set "+e.FB_SETNUM+" to the number 5 on "+o.id+"\n")}process.stdout.write(JSON.stringify(o)+"\n")}})'
            exit $?
        fi ;;
esac
exec "$REAL_NODE" "$@"
STUB
chmod +x "$tmp/count-bin/node"
cnt_log="$tmp/node.log"
count_extract() { local n; n="$(grep -c "^$2\$" "$1")"; printf '%s' "${n:-0}"; }

promote_count() {
    local i=0
    : > "$ledger"; shapes
    while [ "$i" -lt "$2" ]; do i=$((i + 1)); real_row "$1" "$head_a" "cnt-$i" ""; done
    cnt_log="$tmp/promote.$1.log"; : > "$cnt_log"
    (cd "$repo" && PATH="$tmp/count-bin:$fixture_path" NODE_LOG="$cnt_log" bash "$RR" promote --check --branch "$1" --head "$head_b" >/dev/null 2>&1); rc=$?
    cnt_n="$(count_extract "$cnt_log" decision)"
}
shapes
promote_count rr-cnt1 1
assert_eq "$rc" "3" "promote: one still-open-unadjudicated decision exits 3"
promote_one="$cnt_n"
promote_count rr-cnt2 2
assert_eq "$rc" "3" "promote: two still-open-unadjudicated decisions exit 3"
assert_eq "$((cnt_n - promote_one))" "1" "promote: one more decision adds exactly 1 field-read start (one $promote_one, two $cnt_n)"

cat > "$fx/scripts/jira/dist/index.js" <<'STUB'
const fs = require("fs");
fs.appendFileSync(process.env.JIRA_CALLS, process.argv.slice(2).join(" ") + "\n");
if (process.argv[2] !== "comment" || process.argv[3] !== "ACME-11392") process.exit(1);
fs.appendFileSync(process.env.JIRA_LOG, fs.readFileSync(process.argv[5]));
STUB
defer_count() {
    out="$(cd "$repo" && PATH="$tmp/count-bin:$tmp/defer-bin:$fixture_path" GH="$tmp/defer-bin/gh" GH_CMD="$tmp/defer-bin/gh" \
        CORE_TRUST="$fx/scripts/ci/ci-trust-paths-core.txt" PR_HEAD="$head_b" JIRA_LOG="$tmp/jira-notes" JIRA_CALLS="$tmp/jira-calls" \
        NODE_LOG="$cnt_log" FB_DELETE="${FB_DELETE:-}" FB_SETNUM="${FB_SETNUM:-}" FB_LOG="$tmp/fb.log" \
        TRACKER=jira JIRA_PROJECT_KEY=HIMMEL CR_DEFER_TO='' \
        bash "$RR" defer --branch rr-earlier --head "${head_b:0:8}" "$@" 2>&1)"; rc=$?
}
pending_count_run() {
    local i=0
    : > "$ledger"; shapes
    while [ "$i" -lt "$1" ]; do i=$((i + 1)); real_row rr-earlier "$head_b" "cnt-$i" ""; done
    printf '2\n' > "$git_dir/cr-review-rounds/rr-earlier.round"
    : > "$tmp/jira-notes"; : > "$tmp/jira-calls"; touch "$git_dir/cr-pending/rr-earlier"
    cnt_log="$tmp/defer.$1.log"; : > "$cnt_log"
    defer_count --defer-to ACME-9001
    cnt_n="$(count_extract "$cnt_log" pending)"
}
pending_count_run 1
assert_eq "$rc" "0" "pending: one finding at the reviewed head is deferred ($out)"
pending_one="$cnt_n"
pending_count_run 2
assert_eq "$rc" "0" "pending: two findings at the reviewed head are deferred ($out)"
assert_eq "$((cnt_n - pending_one))" "1" "pending: one more finding adds exactly 1 field-read start (one $pending_one, two $cnt_n)"

_ref_field() {
    { ref_val="$(printf '%s' "$2" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",'"$1"')' 2>/dev/null)"; ref_rc=$?; } 2>/dev/null
}
_ref_decision_js() {
    case "$1" in
        action) ref_js='()=>process.stdout.write(JSON.parse(s).action)' ;;
        id) ref_js='()=>process.stdout.write(JSON.parse(s).id)' ;;
        row_head) ref_js='()=>process.stdout.write(JSON.parse(s).head)' ;;
        row_branch) ref_js='()=>process.stdout.write(JSON.parse(s).branch)' ;;
        row_artifact) ref_js='()=>process.stdout.write(JSON.parse(s).artifact)' ;;
        row_perspective) ref_js='()=>process.stdout.write(JSON.parse(s).perspective)' ;;
        row_verdict) ref_js='()=>process.stdout.write(JSON.parse(s).verdict)' ;;
        row_polish) ref_js='()=>{if(JSON.parse(s).earlierPolish) process.stdout.write(" [earlier polish]")}' ;;
    esac
}
_ref_pending_js() {
    case "$1" in
        finding_id) ref_js='()=>process.stdout.write(JSON.parse(s).id)' ;;
        artifact) ref_js='()=>process.stdout.write(JSON.parse(s).artifact)' ;;
        perspective) ref_js='()=>process.stdout.write(JSON.parse(s).perspective)' ;;
        fu_class) ref_js='()=>process.stdout.write(JSON.parse(s).fu_class)' ;;
        finding_reason) ref_js='()=>process.stdout.write(JSON.parse(s).reason||"")' ;;
        finding_noted) ref_js='()=>process.stdout.write(JSON.parse(s).noted?"1":"0")' ;;
        finding_head) ref_js='()=>process.stdout.write(JSON.parse(s).head)' ;;
        fu_why) ref_js='()=>process.stdout.write(JSON.parse(s).fu_why||"")' ;;
        finding_class) ref_js='()=>process.stdout.write(JSON.parse(s).class)' ;;
        finding_text) ref_js='()=>process.stdout.write(JSON.parse(s).text||"")' ;;
    esac
}
fields_equal() {
    local label="$1" fn="$2" refjs="$3" names="$4" doc n v got seen want_seen bad i=0
    shift 4
    unset -f "$fn"
    sed -n "/^$fn() {\$/,/^}\$/p" "$RR" > "$tmp/cr-fields-$fn.src"
    # shellcheck disable=SC1090
    . "$tmp/cr-fields-$fn.src"
    if ! declare -F "$fn" >/dev/null; then fail "$label: no $fn function in review-round.sh (nothing to extract)"; return; fi
    for doc in "$@"; do
        i=$((i + 1)); bad=""
        "$fn" <<<"$doc"
        for n in $names; do
            "$refjs" "$n"
            _ref_field "$ref_js" "$doc"
            v="F_$n"; got="${!v}"
            seen=""; want_seen=""
            if [ "$fn" = _cr_fields_pending ]; then
                v="F_${n}_seen"; seen="${!v}"
                [ "$ref_rc" -ne 0 ] || want_seen=1
            fi
            if [ "$got" != "$ref_val" ] || [ "$seen" != "$want_seen" ]; then
                bad="$bad $n(got '$got' seen '$seen', want '$ref_val' seen '$want_seen')"
            fi
        done
        if [ -z "$bad" ]; then pass "$label: document $i equals the per-field snippets"; else fail "$label: document $i differs:$bad"; fi
    done
}
fields_equal "byte equivalence, promote decision" _cr_fields_decision _ref_decision_js \
    "action id row_head row_branch row_artifact row_perspective row_verdict row_polish" \
    '{"action":"promote","id":"a=b","head":"-n","branch":" x ","artifact":"l1\nl2","perspective":"t\n\n","verdict":"v\u0000w","earlierPolish":true}' \
    '{"action":"still-open-unadjudicated","id":0,"head":false,"branch":"","artifact":" lead","perspective":"trail ","earlierPolish":false}' \
    '{"action":"skip-terminal","id":"x","head":"h","branch":"b","artifact":"a","perspective":"p","verdict":"fixed"}' \
    '{"earlierPolish":"yes","action":"\n","id":"\n x \n"}' \
    '{}' 'not json'
fields_equal "byte equivalence, pending finding" _cr_fields_pending _ref_pending_js \
    "finding_id artifact perspective fu_class finding_reason finding_noted finding_head fu_why finding_class finding_text" \
    '{"id":"a=b","artifact":"-x","perspective":" p ","fu_class":"l1\nl2","reason":"r\n\n","noted":true,"head":"h\u0000i","fu_why":"","class":"c","text":"t"}' \
    '{"id":0,"artifact":false,"perspective":"p","fu_class":"hardening","noted":0,"head":5,"fu_why":"no-check","class":"","text":5}' \
    '{"id":"x","reason":5,"fu_why":false,"class":null,"text":" t \n"}' \
    '{}' 'not json'

amend_rows() { grep -c '"kind":"amend"' "$ledger"; }
: > "$ledger"; shapes
real_row rr-earlier "$head_a" fb-a ""
printf '2\n' > "$git_dir/cr-review-rounds/rr-earlier.round"
: > "$tmp/jira-notes"; : > "$tmp/jira-calls"; : > "$tmp/fb.log"; touch "$git_dir/cr-pending/rr-earlier"
amends_before="$(amend_rows)"
cnt_log="$tmp/fb-a.log"; : > "$cnt_log"
FB_DELETE='head' defer_count --defer-to ACME-9001
assert_eq "$rc" "5" "failure branches (a): a noted finding with no head exits 5 ($out)"
assert_has "$(cat "$tmp/fb.log")" "deleted head from fb-a" "failure branches (a): the wrapper deleted the head it was asked to"
assert_lacks "$(cat "$tmp/jira-calls")" "create" "failure branches (a): no ticket was created"
assert_eq "$(amend_rows)" "$amends_before" "failure branches (a): no deferred row was appended"
: > "$ledger"; shapes
TW_SEV=sug
printf '{"kind":"finding","ts":"2026-11-02T17:20:47Z","branch":"rr-earlier","head":"%s","model":"%s","finding_id":"fb-b","severity":"%s","file":"f.txt","line":1,"verdict":"agreed","artifact":"diff","perspective":"off","fu_class":"hardening","fu_why":"no-check","text":"a hardening finding"}\n' \
    "$head_b" "$TW_MODEL" "$TW_SEV" >> "$ledger"
shapes
printf '4\n' > "$git_dir/cr-review-rounds/rr-earlier.round"
for fb_run in class text; do
    : > "$tmp/jira-notes"; : > "$tmp/jira-calls"; : > "$tmp/fb.log"; touch "$git_dir/cr-pending/rr-earlier"
    amends_before="$(amend_rows)"
    cnt_log="$tmp/fb-b-$fb_run.log"; : > "$cnt_log"
    if [ "$fb_run" = class ]; then FB_DELETE=class; else FB_SETNUM=text; fi
    defer_count --fu-override decision-1
    FB_DELETE="" FB_SETNUM=""
    assert_eq "$rc" "5" "failure branches (b, $fb_run): exits 5 ($out)"
    if [ "$fb_run" = class ]; then want_log="deleted class from fb-b"; else want_log="set text to the number 5 on fb-b"; fi
    assert_has "$(cat "$tmp/fb.log")" "$want_log" "failure branches (b, $fb_run): the wrapper applied the rewrite it was asked to"
    assert_lacks "$(cat "$tmp/jira-calls")" "create" "failure branches (b, $fb_run): no ticket was created"
    assert_eq "$(amend_rows)" "$amends_before" "failure branches (b, $fb_run): no deferred row was appended"
done
printf '2\n' > "$git_dir/cr-review-rounds/rr-earlier.round"

gb_home="$PWD"
gb_repo="$tmp/gbrepo"
mkdir -p "$gb_repo"
(
    fixture_enter_git_init_dir "$gb_repo" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    printf 'base\n' > f.txt
    git add f.txt
    git commit -q -m base
) || { printf 'FAIL - 11854 fixture setup\n' >&2; exit 1; }
gb_base="$(git -C "$gb_repo" rev-parse main)"
gb_h=()
gb_gd="$(cd "$gb_repo" && cd "$(git rev-parse --git-common-dir)" && pwd)"
gb_ledger="$gb_gd/cr-critic-scores.jsonl"
gb_rounds="$gb_gd/cr-review-rounds"
: > "$gb_ledger"
for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
    printf '{"kind":"preflight","ts":"2026-11-29T00:00:00Z","branch":"gb-pad","head":"%s","n":%s,"pad":"%s"}\n' \
        "$gb_base" "$n" "0123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789" >> "$gb_ledger"
done
GB_RR="$RR"
GB_ENV=()
gb_real_node="$(command -v node)"
gb_shim="$tmp/gb-shim"
mkdir -p "$gb_shim"
cat > "$gb_shim/hook.js" <<'HOOKEOF'
const fs = require("fs");
const e = process.env;
const fire = () => {
  if (e.GB_FIRED && fs.existsSync(e.GB_FIRED)) return false;
  if (e.GB_FIRED) fs.writeFileSync(e.GB_FIRED, "fired\n");
  return true;
};
if (e.GB_FAULT_RENAME) {
  const orig = fs.renameSync;
  fs.renameSync = function (a, b) {
    if (String(b).endsWith(e.GB_FAULT_RENAME) && fire()) throw new Error("injected rename fault");
    return orig.apply(this, arguments);
  };
}
if (e.GB_AFTER_LEDGER_READ) {
  const orig = fs.readFileSync;
  fs.readFileSync = function (p, opt) {
    const out = orig.apply(this, arguments);
    if (opt === undefined && typeof p === "string" && fs.existsSync(p) && fs.realpathSync(p) === fs.realpathSync(e.GB_LEDGER) && fire()) require("child_process").execSync(e.GB_AFTER_LEDGER_READ, { stdio: "ignore" });
    return out;
  };
}
HOOKEOF
cat > "$gb_shim/node" <<NODEEOF
#!/usr/bin/env bash
exec "$gb_real_node" --require "$gb_shim/hook.js" "\$@"
NODEEOF
gb_real_mv="$(command -v mv)"
cat > "$gb_shim/mv" <<MVEOF
#!/usr/bin/env bash
for a in "\$@"; do last="\$a"; done
if [ -n "\${GB_FAULT_MV:-}" ]; then
    case "\$last" in *"\$GB_FAULT_MV") if [ ! -e "\$GB_FIRED" ]; then echo fired > "\$GB_FIRED"; exit 1; fi ;; esac
fi
exec "$gb_real_mv" "\$@"
MVEOF
gb_real_rm="$(command -v rm)"
cat > "$gb_shim/rm" <<RMEOF
#!/usr/bin/env bash
if [ -n "\${GB_FAULT_RM:-}" ]; then
    for a in "\$@"; do
        case "\$a" in *"\$GB_FAULT_RM") echo fired > "\$GB_FIRED"; exit 1 ;; esac
    done
fi
exec "$gb_real_rm" "\$@"
RMEOF
chmod +x "$gb_shim/node" "$gb_shim/mv" "$gb_shim/rm"

gb_rr() {
    env ${GB_ENV[@]+"${GB_ENV[@]}"} bash "$GB_RR" "$@" >"$tmp/gb.out" 2>"$tmp/gb.err"; gb_rc=$?
    gb_out="$(cat "$tmp/gb.out")"; gb_err="$(cat "$tmp/gb.err")"
}
gb_av() {
    CR_LEDGER="$GB_LEDGER_FILE" bash "$LA" avail --branch "$1" --head "$2" --model "$3" --status "$4" ${5:+--reason "$5"} >/dev/null 2>&1 \
        || fail "11854 fixture avail row $*"
}
gb_find() {
    CR_LEDGER="$GB_LEDGER_FILE" bash "$LA" finding --branch "$1" --head "$2" --model codex --id "codex-$3" --severity imp \
        --file "${4:-f.txt}" --line 1 --verdict "" >/dev/null 2>&1 || fail "11854 fixture finding row $*"
}
gb_miss() { gb_av "$1" "$2" codex unavailable generic-rc-1; gb_av "$1" "$2" claude ok; }
gb_branch() {
    local n
    git checkout -q -B "$1" "$gb_base" || fail "11854 fixture: branch $1"
    for n in 0 1 2 3 4 5 6; do
        printf '%s w%s\n' "$1" "$n" >> f.txt
        git commit -q -am "$1 work $n" || fail "11854 fixture: commit $n on $1"
        gb_h[n]="$(git rev-parse HEAD)"
    done
}
gb_files() {
    local s f
    for s in round free scope head head.prev delta cired verdicts; do
        [ "${2:-}" != skip-head ] || [ "$s" != head ] || continue
        f="$GB_ROUNDS_DIR/$1.$s"
        if [ -e "$f" ]; then printf '%s %s\n' "$s" "$(cksum < "$f")"; else printf '%s absent\n' "$s"; fi  # read-sink-ok: f is a round file under this suite's own scratch git dir
    done
}
gb_state() {
    local s f
    gb_files "$1"
    for s in start.bak outage; do
        f="$GB_ROUNDS_DIR/$1.$s"
        if [ -e "$f" ]; then printf '%s %s\n' "$s" "$(cksum < "$f")"; else printf '%s absent\n' "$s"; fi  # read-sink-ok: f is a round file under this suite's own scratch git dir
    done
}
gb_cat() { cat "$GB_ROUNDS_DIR/$1.$2" 2>/dev/null; }
gb_lines() { if [ -f "$GB_ROUNDS_DIR/$1.outage" ]; then awk 'NF { n++ } END { print n + 0 }' "$GB_ROUNDS_DIR/$1.outage"; else echo 0; fi; }
gb_sha() { node -e 'process.stdout.write(require("crypto").createHash("sha256").update(require("fs").readFileSync(process.argv[1])).digest("hex"))' "$1"; }
gb_seed() {
    gb_branch "$1"
    gb_rr start --branch "$1" --head "${gb_h[0]}"; gb_av "$1" "${gb_h[0]}" codex ok
    gb_rr start --branch "$1" --head "${gb_h[1]}"; gb_av "$1" "${gb_h[1]}" codex ok
    gb_pre="$(gb_files "$1" skip-head)"
    gb_rr start --branch "$1" --head "${gb_h[2]}"
    [ "$gb_rc" -eq 0 ] || fail "11854 fixture: the round 3 start on $1 (rc $gb_rc: $gb_err)"
}
gb_next() {
    gb_rr start --branch "$1" --head "$2"
    [ "$gb_rc" -eq 0 ] || fail "11854 fixture: the start at $2 on $1 (rc $gb_rc: $gb_err)"
}
gb_abort() { gb_rr abort --unanswered --branch "$1" --head "$2" --evidence "${3:-codex:generic-rc-1}"; }
gb_refused() {
    assert_eq "$gb_rc" 8 "$1: abort --unanswered refuses (exit 8)"
    assert_eq "$(gb_state "$2")" "$3" "$1: the refusal writes nothing"
}
gb_given() {
    assert_eq "$gb_rc" 0 "$1: the round is given back (err: $gb_err)"
    assert_eq "$(gb_cat "$2" round)" "$3" "$1: .round is $3 again"
    assert_eq "$(gb_cat "$2" head)" "$4" "$1: .head names the answered head"
}
GB_LEDGER_FILE="$gb_ledger"
GB_ROUNDS_DIR="$gb_rounds"
cd "$gb_repo" || exit 1

gb_branch gb-keys
gb_rr start --branch gb-keys --head "${gb_h[0]}"; gb_av gb-keys "${gb_h[0]}" codex ok
CR_LEDGER="$gb_ledger" bash "$LA" finding --branch gb-keys --head "${gb_h[0]}" --model claude --id mb-1 --severity sug \
    --file f.txt --line 1 --verdict "" --text "größe — ü ✓" >/dev/null 2>&1 || fail "11854 fixture multibyte row"
assert_has "$(cat "$gb_ledger")" "größe" "H.snapshot-keys: the multibyte row is in the ledger"
gb_n="$(wc -c < "$gb_ledger" | tr -d ' ')"
gb_fp="$(gb_sha "$gb_ledger")"
gb_rr start --branch gb-keys --head "${gb_h[1]}"
gb_id1="$(sed -n 's/^id //p' "$gb_rounds/gb-keys.start.bak" 2>/dev/null)"
if [[ "$gb_id1" =~ ^[0-9a-f]{32}$ ]]; then pass "H.snapshot-keys: the snapshot has a 32-hex id"; else fail "H.snapshot-keys: no 32-hex id line (got '$gb_id1')"; fi
assert_eq "$(sed -n 's/^ledger //p' "$gb_rounds/gb-keys.start.bak" 2>/dev/null)" "$gb_n $gb_fp" "H.snapshot-keys: the ledger key is the byte length and the whole-prefix sha256"

gb_t1="$(sed -n 's/^time //p' "$gb_rounds/gb-keys.start.bak" 2>/dev/null)"
gb_rr abort --branch gb-keys --head "${gb_h[1]}"
assert_eq "$gb_rc" 0 "H.unique-id: the abort before the panel gives the round back"
gb_rr start --branch gb-keys --head "${gb_h[1]}"
gb_id2="$(sed -n 's/^id //p' "$gb_rounds/gb-keys.start.bak" 2>/dev/null)"
if [ -n "$gb_id1" ] && [ -n "$gb_id2" ] && [ "$gb_id1" != "$gb_id2" ]; then pass "H.unique-id: two starts at one head get different ids (times $gb_t1, $(sed -n 's/^time //p' "$gb_rounds/gb-keys.start.bak"))"; else fail "H.unique-id: ids '$gb_id1' and '$gb_id2'"; fi

for gb_sk in same-family-skipped standby-skipped tier-excluded keep-one-skipped; do
    gb_branch "gb-skip-$gb_sk"
    gb_rr start --branch "gb-skip-$gb_sk" --head "${gb_h[0]}"; gb_av "gb-skip-$gb_sk" "${gb_h[0]}" codex ok
    gb_rr start --branch "gb-skip-$gb_sk" --head "${gb_h[1]}"
    gb_av "gb-skip-$gb_sk" "${gb_h[1]}" codex unavailable "$gb_sk"
    gb_rr abort --branch "gb-skip-$gb_sk" --head "${gb_h[1]}"
    assert_eq "$gb_rc" 0 "12252 $gb_sk: a head with only skip rows is given back (err: $gb_err)"
    assert_eq "$(gb_cat "gb-skip-$gb_sk" round)" 1 "12252 $gb_sk: .round is back to its pre-start count"
done
gb_branch gb-skip-dispatched
gb_rr start --branch gb-skip-dispatched --head "${gb_h[0]}"; gb_av gb-skip-dispatched "${gb_h[0]}" codex ok
gb_rr start --branch gb-skip-dispatched --head "${gb_h[1]}"
gb_av gb-skip-dispatched "${gb_h[1]}" codex unavailable same-family-skipped
gb_av gb-skip-dispatched "${gb_h[1]}" glm unavailable timeout
gb_before="$(gb_state gb-skip-dispatched)"
gb_rr abort --branch gb-skip-dispatched --head "${gb_h[1]}"
assert_eq "$gb_rc" 8 "12252 control: a dispatched member beside a skip row still counts (exit 8)"
assert_eq "$(gb_state gb-skip-dispatched)" "$gb_before" "12252 control: the refusal writes nothing"

gb_branch gb-off
gb_rr start --branch gb-off --head "${gb_h[0]}"; gb_av gb-off "${gb_h[0]}" codex ok
gb_rr start --branch gb-off --head "${gb_h[1]}"; gb_av gb-off "${gb_h[1]}" codex ok
CR_LEDGER="$gb_ledger" bash "$LA" finding --branch gb-off --head "${gb_h[1]}" --model claude --id mb-2 --severity sug \
    --file f.txt --line 1 --verdict "" --text "ñandú — ü" >/dev/null 2>&1 || fail "11854 fixture multibyte row"
gb_rr start --branch gb-off --head "${gb_h[2]}"
gb_miss gb-off "${gb_h[2]}"
gb_at="$(grep -b '"branch":"gb-off","head":"'"${gb_h[2]}"'","model":"codex"' "$gb_ledger" | head -n 1 | cut -d: -f1)"
gb_saved="$(sed -n 's/^ledger \([0-9]*\) .*/\1/p' "$gb_rounds/gb-off.start.bak" 2>/dev/null)"
assert_eq "$gb_at" "$gb_saved" "H.offset-exact: the codex row starts exactly at the saved byte offset"
gb_abort gb-off "${gb_h[2]}"
gb_given "H.offset-exact" gb-off 2 "${gb_h[1]}"

gb_seed gb-rep
node -e 'const fs=require("fs"),p=process.argv[1],b=fs.readFileSync(p);if(b.length<8192)process.exit(3);b[40]=b[40]===0x31?0x32:0x31;fs.writeFileSync(p,b);' "$gb_ledger" \
    || fail "H.ledger-replaced: the fixture ledger is not past 8 KiB"
gb_miss gb-rep "${gb_h[2]}"
gb_before="$(gb_state gb-rep)"
gb_abort gb-rep "${gb_h[2]}"
gb_refused "H.ledger-replaced" gb-rep "$gb_before"
assert_has "$gb_err" "the ledger changed" "H.ledger-replaced: the refusal names the ledger identity"

gb_branch gb-anc
gb_rr start --branch gb-anc --head "${gb_h[0]}"; gb_av gb-anc "${gb_h[0]}" codex ok
gb_rr start --branch gb-anc --head "${gb_h[1]}"; gb_find gb-anc "${gb_h[1]}" 1
gb_next gb-anc "${gb_h[2]}"
gb_miss gb-anc "${gb_h[2]}"
gb_abort gb-anc "${gb_h[2]}"
gb_given "H.anchor-finding" gb-anc 2 "${gb_h[0]}"
assert_eq "$gb_out" "2 ${gb_h[0]}" "H.anchor-finding: the finding-only head is never the target"
gb_seed gb-anc2
gb_find gb-anc2 "${gb_h[2]}" 2
gb_miss gb-anc2 "${gb_h[2]}"
gb_before="$(gb_state gb-anc2)"
gb_abort gb-anc2 "${gb_h[2]}"
gb_refused "H.anchor-finding (finding at the head)" gb-anc2 "$gb_before"
assert_has "$gb_err" "answered" "H.anchor-finding: a finding at the head refuses as answered"

for gb_kind in ok finding; do
    gb_seed "gb-veto-$gb_kind"
    gb_miss "gb-veto-$gb_kind" "${gb_h[2]}"
    gb_abort "gb-veto-$gb_kind" "${gb_h[2]}"
    assert_has "$gb_err" "outage 1 of 3" "H.veto-resets ($gb_kind): the first give-back is outage 1 of 3"
    if [ "$gb_kind" = ok ]; then gb_av "gb-veto-$gb_kind" "${gb_h[1]}" gemini ok; else gb_find "gb-veto-$gb_kind" "${gb_h[1]}" 9 other.txt; fi
    gb_next "gb-veto-$gb_kind" "${gb_h[3]}"
    gb_miss "gb-veto-$gb_kind" "${gb_h[3]}"
    gb_abort "gb-veto-$gb_kind" "${gb_h[3]}"
    assert_eq "$gb_rc" 0 "H.veto-resets ($gb_kind): the next give-back is allowed"
    assert_has "$gb_err" "outage 1 of 3" "H.veto-resets ($gb_kind): the $gb_kind row after the line starts a new outage"
done

gb_seed gb-ans
gb_av gb-ans "${gb_h[2]}" codex ok
gb_before="$(gb_state gb-ans)"
gb_abort gb-ans "${gb_h[2]}"
gb_refused "R.answered" gb-ans "$gb_before"

gb_seed gb-noev
gb_av gb-noev "${gb_h[2]}" claude ok
gb_before="$(gb_state gb-noev)"
gb_rr abort --unanswered --branch gb-noev --head "${gb_h[2]}"
gb_refused "R.no-evidence" gb-noev "$gb_before"

gb_seed gb-norow
gb_before="$(gb_state gb-norow)"
gb_abort gb-norow "${gb_h[2]}"
gb_refused "R.no-row" gb-norow "$gb_before"

gb_branch gb-stale
gb_rr start --branch gb-stale --head "${gb_h[0]}"; gb_av gb-stale "${gb_h[0]}" codex ok
gb_rr start --branch gb-stale --head "${gb_h[1]}"; gb_av gb-stale "${gb_h[1]}" codex ok
gb_miss gb-stale "${gb_h[2]}"
gb_next gb-stale "${gb_h[2]}"
gb_before="$(gb_state gb-stale)"
gb_abort gb-stale "${gb_h[2]}"
gb_refused "R.stale-evidence" gb-stale "$gb_before"

gb_branch gb-att
gb_rr start --branch gb-att --head "${gb_h[0]}"; gb_av gb-att "${gb_h[0]}" codex ok
gb_rr start --branch gb-att --head "${gb_h[1]}"; gb_av gb-att "${gb_h[1]}" codex ok
gb_av gb-att "${gb_h[2]}" codex unavailable generic-rc-1
gb_next gb-att "${gb_h[2]}"
CR_LEDGER="$gb_ledger" bash "$LA" attempt --branch gb-att --head "${gb_h[2]}" --model codex --status error --attempt 1 --duration-secs 3 >/dev/null 2>&1 \
    || fail "R.attempt-only: attempt row"
gb_before="$(gb_state gb-att)"
gb_abort gb-att "${gb_h[2]}"
gb_refused "R.attempt-only" gb-att "$gb_before"

gb_seed gb-gb
gb_id="$(sed -n 's/^id //p' "$gb_rounds/gb-gb.start.bak" 2>/dev/null)"
gb_miss gb-gb "${gb_h[2]}"
gb_l0="$(wc -c < "$gb_ledger" | tr -d ' ')"
gb_fp="$(gb_sha "$gb_ledger")"
gb_abort gb-gb "${gb_h[2]}"
gb_given "R.give-back" gb-gb 2 "${gb_h[1]}"
assert_eq "$gb_out" "2 ${gb_h[1]}" "R.give-back: exit 0 prints the round and the reviewed head"
assert_eq "$(gb_files gb-gb skip-head)" "$gb_pre" "R.give-back: every other round file is at its pre-start bytes"
assert_eq "$(gb_cat gb-gb outage)" "$gb_l0 $gb_fp $gb_id 3 ${gb_h[2]} ${gb_h[1]}" "R.give-back: one charge line <L0> <fp> <id> 3 <H2> <H1>"
if [ ! -e "$gb_rounds/gb-gb.start.bak" ]; then pass "R.give-back: the snapshot is removed"; else fail "R.give-back: the snapshot is left"; fi
assert_has "$(cat "$gb_ledger")" '"branch":"gb-gb","head":"'"${gb_h[2]}"'","model":"claude","status":"ok"' "R.give-back: the floor's ok row stays"

gb_seed gb-fnd
gb_miss gb-fnd "${gb_h[2]}"
gb_find gb-fnd "${gb_h[2]}" 3
gb_before="$(gb_state gb-fnd)"
gb_abort gb-fnd "${gb_h[2]}"
gb_refused "R.finding" gb-fnd "$gb_before"

gb_seed gb-oho
gb_av gb-oho "${gb_h[2]}" codex unavailable generic-rc-1
gb_abort gb-oho "${gb_h[2]}"
gb_given "R.other-head-ok" gb-oho 2 "${gb_h[1]}"

gb_seed gb-sup
gb_miss gb-sup "${gb_h[2]}"
gb_av gb-sup "${gb_h[2]}" codex ok
gb_before="$(gb_state gb-sup)"
gb_abort gb-sup "${gb_h[2]}"
gb_refused "R.supersede" gb-sup "$gb_before"

gb_seed gb-adv
gb_av gb-adv "${gb_h[2]}" claude-floor ok; gb_av gb-adv "${gb_h[2]}" codex-adv ok
gb_miss gb-adv "${gb_h[2]}"
gb_abort gb-adv "${gb_h[2]}"
gb_given "R.floor-adv (with codex down)" gb-adv 2 "${gb_h[1]}"
gb_seed gb-adv2
gb_av gb-adv2 "${gb_h[2]}" claude ok; gb_av gb-adv2 "${gb_h[2]}" claude-floor ok; gb_av gb-adv2 "${gb_h[2]}" codex-adv ok
gb_before="$(gb_state gb-adv2)"
gb_abort gb-adv2 "${gb_h[2]}" codex-adv:timeout
gb_refused "R.floor-adv (no codex row)" gb-adv2 "$gb_before"

gb_branch gb-free
gb_rr start --branch gb-free --head "${gb_h[0]}"; gb_av gb-free "${gb_h[0]}" codex ok
gb_rr start --branch gb-free --head "${gb_h[1]}"; gb_av gb-free "${gb_h[1]}" codex ok
if ! { git checkout -q -B gb-free "${gb_h[1]}" && mkdir -p tests && printf 'echo t\n' > tests/t.sh && git add tests/t.sh && git commit -q -m tests-only; }; then
    fail "R.free-start: the tests-only commit"
fi
gb_ht="$(git rev-parse HEAD)"
gb_next gb-free "$gb_ht"
assert_has "$(gb_cat gb-free free)" "tests" "R.free-start: the tests-only start is a free round"
gb_miss gb-free "$gb_ht"
gb_before="$(gb_state gb-free)"
gb_abort gb-free "$gb_ht"
gb_refused "R.free-start" gb-free "$gb_before"
assert_has "$gb_err" "spent no round" "R.free-start: the refusal says the start spent no round"

gb_seed gb-nolk
awk '!/^ledger /' "$gb_rounds/gb-nolk.start.bak" > "$tmp/gb-nolk" && cat "$tmp/gb-nolk" > "$gb_rounds/gb-nolk.start.bak"
gb_miss gb-nolk "${gb_h[2]}"
gb_before="$(gb_state gb-nolk)"
gb_abort gb-nolk "${gb_h[2]}"
gb_refused "R.no-ledger-key" gb-nolk "$gb_before"

gb_rr abort --unanswered --pr 1 --head 0123456789012345678901234567890123456789
assert_eq "$gb_rc" 2 "R.pr: --unanswered --pr is a usage error"
assert_has "$gb_err" "--unanswered" "R.pr: the usage text names --unanswered"

gb_branch gb-tgt
gb_rr start --branch gb-tgt --head "${gb_h[0]}"; gb_av gb-tgt "${gb_h[0]}" codex ok
gb_rr start --branch gb-tgt --head "${gb_h[1]}"
gb_rr settle --branch gb-tgt --head "${gb_h[1]}"
gb_next gb-tgt "${gb_h[2]}"
gb_miss gb-tgt "${gb_h[2]}"
gb_abort gb-tgt "${gb_h[2]}"
gb_given "R.target" gb-tgt 2 "${gb_h[0]}"

gb_seed gb-bnd
gb_miss gb-bnd "${gb_h[2]}"; gb_abort gb-bnd "${gb_h[2]}"; assert_eq "$gb_rc" 0 "R.bound: give-back 1"
gb_next gb-bnd "${gb_h[3]}"; gb_miss gb-bnd "${gb_h[3]}"; gb_abort gb-bnd "${gb_h[3]}"; assert_eq "$gb_rc" 0 "R.bound: give-back 2"
gb_next gb-bnd "${gb_h[4]}"; gb_miss gb-bnd "${gb_h[4]}"; gb_abort gb-bnd "${gb_h[4]}"; assert_eq "$gb_rc" 0 "R.bound: give-back 3"
gb_next gb-bnd "${gb_h[5]}"; gb_miss gb-bnd "${gb_h[5]}"
gb_before="$(gb_state gb-bnd)"
gb_abort gb-bnd "${gb_h[5]}"
gb_refused "R.bound" gb-bnd "$gb_before"
assert_has "$gb_err" "outage bound (3 given-back rounds) is reached" "R.bound: the refusal names the bound"
assert_eq "$(gb_cat gb-bnd round)" 3 "R.bound: the fourth round counts"

gb_seed gb-bw
gb_miss gb-bw "${gb_h[2]}"
printf '999999999 %s fake 3 %s %s\n' 0000000000000000000000000000000000000000000000000000000000000000 "${gb_h[2]}" "${gb_h[1]}" > "$gb_rounds/gb-bw.outage"
gb_before="$(gb_state gb-bw)"
gb_abort gb-bw "${gb_h[2]}"
gb_refused "R.bound-rewritten (L past the end)" gb-bw "$gb_before"
assert_has "$gb_err" "outage bound" "R.bound-rewritten (L past the end): bound wording"
gb_seed gb-bw2
gb_miss gb-bw2 "${gb_h[2]}"
printf '%s %s fake 3 %s %s\n' "$(wc -c < "$gb_ledger" | tr -d ' ')" 0000000000000000000000000000000000000000000000000000000000000000 "${gb_h[2]}" "${gb_h[1]}" > "$gb_rounds/gb-bw2.outage"
gb_before="$(gb_state gb-bw2)"
gb_abort gb-bw2 "${gb_h[2]}"
gb_refused "R.bound-rewritten (wrong fp)" gb-bw2 "$gb_before"
assert_has "$gb_err" "outage bound" "R.bound-rewritten (wrong fp): bound wording"

gb_seed gb-aar
gb_miss gb-aar "${gb_h[2]}"; gb_abort gb-aar "${gb_h[2]}"
gb_next gb-aar "${gb_h[3]}"; gb_miss gb-aar "${gb_h[3]}"; gb_abort gb-aar "${gb_h[3]}"
gb_next gb-aar "${gb_h[4]}"; gb_miss gb-aar "${gb_h[4]}"
rm -f "$tmp/gb-aar.fired"
GB_ENV=(PATH="$gb_shim:$fixture_path" GB_FIRED="$tmp/gb-aar.fired" GB_LEDGER="$gb_ledger" \
    GB_AFTER_LEDGER_READ="CR_LEDGER='$gb_ledger' bash '$LA' avail --branch gb-aar --head ${gb_h[1]} --model gemini --status ok")
gb_abort gb-aar "${gb_h[4]}"
GB_ENV=()
if [ -e "$tmp/gb-aar.fired" ]; then pass "R.answer-after-read: the read hook fired"; else fail "R.answer-after-read: the read hook never fired"; fi
assert_eq "$gb_rc" 0 "R.answer-after-read: the charge decided on the view is given back"
assert_has "$gb_err" "outage 3 of 3" "R.answer-after-read: the charge counts in the outage it was decided in"
assert_has "$(cat "$gb_ledger")" '"branch":"gb-aar","head":"'"${gb_h[1]}"'","model":"gemini","status":"ok"' "R.answer-after-read: the hook's answer landed"
gb_next gb-aar "${gb_h[5]}"; gb_miss gb-aar "${gb_h[5]}"; gb_abort gb-aar "${gb_h[5]}"
assert_eq "$gb_rc" 0 "R.answer-after-read: the next outage starts with its full allowance"
assert_has "$gb_err" "outage 1 of 3" "R.answer-after-read: the next give-back is outage 1 of 3"

gb_seed gb-cfa
gb_miss gb-cfa "${gb_h[2]}"
gb_after="$(gb_files gb-cfa)"
rm -f "$tmp/gb-cfa.fired"
GB_ENV=(PATH="$gb_shim:$fixture_path" GB_FAULT_MV=.outage GB_FIRED="$tmp/gb-cfa.fired")
gb_abort gb-cfa "${gb_h[2]}"
GB_ENV=()
if [ -e "$tmp/gb-cfa.fired" ]; then pass "R.crash-fwd-a: the mv shim fired"; else fail "R.crash-fwd-a: the mv shim never fired"; fi
assert_eq "$gb_rc" 5 "R.crash-fwd-a: a failed charge exits 5"
assert_eq "$(gb_files gb-cfa)" "$gb_after" "R.crash-fwd-a: every round file is at its after bytes"
if [ -e "$gb_rounds/gb-cfa.start.bak" ] && [ ! -e "$gb_rounds/gb-cfa.outage" ]; then pass "R.crash-fwd-a: the snapshot stays and .outage is unchanged"; else fail "R.crash-fwd-a: snapshot or .outage moved"; fi
gb_abort gb-cfa "${gb_h[2]}"
gb_given "R.crash-fwd-a (re-run)" gb-cfa 2 "${gb_h[1]}"
assert_eq "$(gb_lines gb-cfa)" 1 "R.crash-fwd-a: the re-run charges once"

gb_seed gb-cfb
gb_miss gb-cfb "${gb_h[2]}"
rm -f "$tmp/gb-cfb.fired"
GB_ENV=(PATH="$gb_shim:$fixture_path" GB_FAULT_RENAME=gb-cfb.head GB_FIRED="$tmp/gb-cfb.fired")
gb_abort gb-cfb "${gb_h[2]}"
GB_ENV=()
if [ -e "$tmp/gb-cfb.fired" ]; then pass "R.crash-fwd-b: the node shim fired"; else fail "R.crash-fwd-b: the node shim never fired"; fi
assert_eq "$gb_rc" 9 "R.crash-fwd-b: a charged, unfinished give-back exits 9"
assert_eq "$(gb_cat gb-cfb round)" 2 "R.crash-fwd-b: .round was restored before the fault"
gb_rr start --branch gb-cfb --head "${gb_h[3]}"
assert_eq "$gb_rc" 5 "R.crash-fwd-b: start refuses while the give-back is unfinished"
assert_has "$gb_err" "abort --unanswered --branch gb-cfb --head ${gb_h[2]}" "R.crash-fwd-b: start names the command that finishes it"
gb_rr settle --branch gb-cfb --head "${gb_h[2]}"
assert_eq "$gb_rc" 5 "R.crash-fwd-b: settle refuses while the give-back is unfinished"
gb_abort gb-cfb "${gb_h[2]}"
gb_given "R.crash-fwd-b (re-run)" gb-cfb 2 "${gb_h[1]}"
assert_eq "$(gb_lines gb-cfb)" 1 "R.crash-fwd-b: the re-run charges once"
assert_eq "$(gb_files gb-cfb skip-head)" "$gb_pre" "R.crash-fwd-b: every other round file is at its pre-start bytes"

gb_seed gb-cfc
gb_miss gb-cfc "${gb_h[2]}"
rm -f "$tmp/gb-cfc.fired"
GB_ENV=(PATH="$gb_shim:$fixture_path" GB_FAULT_RM=gb-cfc.start.bak GB_FIRED="$tmp/gb-cfc.fired")
gb_abort gb-cfc "${gb_h[2]}"
GB_ENV=()
if [ -e "$tmp/gb-cfc.fired" ] && [ -e "$gb_rounds/gb-cfc.start.bak" ]; then pass "R.crash-fwd-c: the rm shim fired and the snapshot is still there"; else fail "R.crash-fwd-c: shim not fired or snapshot gone"; fi
assert_eq "$gb_rc" 9 "R.crash-fwd-c: exit 9"
gb_abort gb-cfc "${gb_h[2]}"
gb_given "R.crash-fwd-c (re-run)" gb-cfc 2 "${gb_h[1]}"
assert_eq "$(gb_lines gb-cfc)" 1 "R.crash-fwd-c: no second charge line"

gb_seed gb-late
gb_miss gb-late "${gb_h[2]}"
rm -f "$tmp/gb-late.fired"
GB_ENV=(PATH="$gb_shim:$fixture_path" GB_FAULT_RENAME=gb-late.head GB_FIRED="$tmp/gb-late.fired")
gb_abort gb-late "${gb_h[2]}"
GB_ENV=()
assert_eq "$gb_rc" 9 "R.late-answer: the first run is charged and unfinished"
gb_av gb-late "${gb_h[2]}" codex ok
gb_abort gb-late "${gb_h[2]}"
gb_given "R.late-answer (resume)" gb-late 2 "${gb_h[1]}"
assert_eq "$(gb_lines gb-late)" 1 "R.late-answer: the resume adds no charge"

gb_seed gb-roc
gb_miss gb-roc "${gb_h[2]}"
rm -f "$tmp/gb-roc.fired"
GB_ENV=(PATH="$gb_shim:$fixture_path" GB_FAULT_RENAME=gb-roc.head GB_FIRED="$tmp/gb-roc.fired")
gb_abort gb-roc "${gb_h[2]}"
GB_ENV=()
assert_eq "$gb_rc" 9 "R.resume-other-caller: the give-back is charged and unfinished"
gb_setpid() { awk -v p="$1" '/^pid / { print "pid " p; next } { print }' "$gb_rounds/gb-roc.start.bak" > "$tmp/gb-roc.snap" && cat "$tmp/gb-roc.snap" > "$gb_rounds/gb-roc.start.bak"; }
gb_other() { ( bash "$GB_RR" abort --unanswered --branch gb-roc --head "${gb_h[2]}" --evidence codex:generic-rc-1 >"$tmp/gb.out" 2>"$tmp/gb.err"; echo "$?" > "$tmp/gb.rc" ); gb_rc="$(cat "$tmp/gb.rc")"; gb_err="$(cat "$tmp/gb.err")"; gb_out="$(cat "$tmp/gb.out")"; }
gb_setpid "$$"
gb_before="$(gb_state gb-roc)"
gb_other
gb_refused "R.resume-other-caller (starter alive)" gb-roc "$gb_before"
gb_setpid "$(bash -c 'echo $$')"
gb_other
gb_given "R.resume-other-caller (starter ended)" gb-roc 2 "${gb_h[1]}"

gb_on="timeout quota-5h quota-long rate-limit auth http-4xx http-5xx upstream-error hermes-gateway-down empty-response malformed-output panel-deadline record-failed codex-dispatch-refused generic-rc-1"
gb_off="usage-error critic-broke critic-skipped tier-excluded keep-one-skipped certify-refused same-family-skipped standby-skipped not-accepted"
gb_known=" $gb_on $gb_off generic-rc-\${_cf_rc} "
gb_src="$(sed -n '/^classify_failure()/,/^}/p' "$HERE/failure-classify.sh" | grep -oE 'echo "?[a-z][a-z0-9_{}$-]*' | sed 's/^echo "*//' | sort -u)"
gb_lits="$(grep -oE '_queue_avail "[^"]*" unavailable "" [a-z][a-z0-9-]*|_apl_reason="[a-z][a-z0-9-]*"' "$HERE/critic-panel.sh" | sed -e 's/.* //' -e 's/^_apl_reason="//' -e 's/"$//' | sort -u)"
if [ -n "$gb_src" ] && [ -n "$gb_lits" ]; then pass "R.reasons: the producer sites were read"; else fail "R.reasons: no producer site read"; fi
for gb_r in $gb_src $gb_lits; do
    case "$gb_known" in *" $gb_r "*) pass "R.reasons: the producer reason $gb_r is classified" ;; *) fail "R.reasons: the producer reason $gb_r is on neither list" ;; esac
done
gb_cls() {
    printf '%s\n' "$2" > "$tmp/gb-cf.err"; : > "$tmp/gb-cf.out"
    ( . "$HERE/failure-classify.sh"; classify_failure "$1" "$tmp/gb-cf.out" "$tmp/gb-cf.err" )
}
gb_cases="124|-|timeout
2|-|usage-error
5|-|critic-skipped
1|critic-first-pass.sh: claude critic BROKE (bank preflight)|critic-broke
1|Error: Gateway inaccessible: hermes|generic-rc-1
1|Usage limit reached for the past 5 hours|quota-5h
1|You have hit your usage limit, purchase more credits|quota-long
1|HTTP 429 Too Many Requests|rate-limit
1|401 Unauthorized|auth
1|404 Not Found|http-4xx
1|502 Bad Gateway|http-5xx
1|upstream error from the provider|upstream-error
1|malformed output from the model|malformed-output
1||empty-response
1|the critic said something odd|generic-rc-1
1|critic-first-pass.sh: codex dispatch refused (rc=127): codex did not run|codex-dispatch-refused
1|critic-first-pass.sh: codex budget: 9s left, no attempt|panel-deadline"
gb_i=0
while IFS='|' read -r gb_crc gb_ctext gb_want; do
    [ -n "$gb_crc" ] || continue
    [ "$gb_ctext" != - ] || gb_ctext=""
    assert_eq "$(gb_cls "$gb_crc" "$gb_ctext")" "$gb_want" "R.reasons: classify_failure rc=$gb_crc gives $gb_want"
done <<EOF
$gb_cases
EOF
for gb_r in $gb_on $gb_off never-seen-reason; do
    gb_i=$((gb_i + 1))
    gb_seed "gb-rs-$gb_i"
    gb_av "gb-rs-$gb_i" "${gb_h[2]}" codex unavailable "$gb_r"
    gb_av "gb-rs-$gb_i" "${gb_h[2]}" claude ok
    gb_abort "gb-rs-$gb_i" "${gb_h[2]}" "codex:$gb_r"
    case " $gb_on " in
        *" $gb_r "*) assert_eq "$gb_rc" 0 "R.reasons: on-list $gb_r gives the round back" ;;
        *) assert_eq "$gb_rc" 8 "R.reasons: off-list $gb_r keeps the round" ;;
    esac
done

rp_b=fix/${kp}-11815-cr-one-node-start-per-document
rp_repo="$tmp/rprepo"
mkdir -p "$rp_repo"
(
    fixture_enter_git_init_dir "$rp_repo" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    printf 'base\n' > f.txt
    git add f.txt
    git commit -q -m base
    for n in 0 1 2 3 4 5 6; do printf 'r%s\n' "$n" >> f.txt; git commit -q -am "r $n"; done
    git checkout -q -b "$rp_b"
) || { printf 'FAIL - 11854 repair fixture setup\n' >&2; exit 1; }
rp_h=()
for n in 0 1 2 3 4 5 6; do rp_h[n]="$(git -C "$rp_repo" rev-parse "main~$((6 - n))")"; done
rp_gd="$(cd "$rp_repo" && cd "$(git rev-parse --git-common-dir)" && pwd)"
rp_ledger="$rp_gd/cr-critic-scores.jsonl"
rp_rounds="$rp_gd/cr-review-rounds"
rp_dir="$rp_rounds/fix"
mkdir -p "$rp_dir"
: > "$rp_ledger"
GB_LEDGER_FILE="$rp_ledger"
GB_ROUNDS_DIR="$rp_rounds"
for n in 0 1 2; do gb_av "$rp_b" "${rp_h[$n]}" codex ok; done
gb_miss "$rp_b" "${rp_h[3]}"; gb_miss "$rp_b" "${rp_h[4]}"
for n in 0 3 4; do
    CR_LEDGER="$rp_ledger" bash "$LA" round-scope --branch "$rp_b" --head "${rp_h[$n]}" --base-sha "$(git -C "$rp_repo" rev-parse main~7)" \
        --round 1 --source panel-first-pass --scope full >/dev/null 2>&1 || fail "R.repair fixture: round-scope row at H$n"
done
printf '3\n' > "$rp_dir/${kp}-11815-cr-one-node-start-per-document.round"
printf '%s %s fix\n%s %s fix\n' "${rp_h[0]}" "${rp_h[1]}" "${rp_h[1]}" "${rp_h[2]}" > "$rp_dir/${kp}-11815-cr-one-node-start-per-document.free"
printf '%s work 0\n' "${rp_h[4]}" > "$rp_dir/${kp}-11815-cr-one-node-start-per-document.scope"
printf '%s\n' "${rp_h[4]}" > "$rp_dir/${kp}-11815-cr-one-node-start-per-document.head"
printf '%s\n' "${rp_h[2]}" > "$rp_dir/${kp}-11815-cr-one-node-start-per-document.head.prev"
rp_f() { printf '%s' "$rp_dir/${kp}-11815-cr-one-node-start-per-document.$1"; }
rp_files=""
for s in round:round free:free scope:scope head:head prev:head.prev delta:delta cired:cired verdicts:verdicts; do
    if [ -e "$(rp_f "${s#*:}")" ]; then rp_files="$rp_files ${s%%:*}=$(gb_sha "$(rp_f "${s#*:}")")"; else rp_files="$rp_files ${s%%:*}=absent"; fi
done
rp_p="$(wc -c < "$rp_ledger" | tr -d ' ')"
rp_pfp="$(gb_sha "$rp_ledger")"
rp_fx="$tmp/rpfx"
cp -R "$fx" "$rp_fx"
awk -v b="$rp_b" -v h3="${rp_h[4]}" -v h2="${rp_h[3]}" -v h1="${rp_h[2]}" -v files="${rp_files# }" -v p="$rp_p" -v pfp="$rp_pfp" '
    /^rp_branch=/ { print "rp_branch=" b; n++; next }
    /^rp_h3=/ { print "rp_h3=" h3; n++; next }
    /^rp_h2=/ { print "rp_h2=" h2; n++; next }
    /^rp_h1=/ { print "rp_h1=" h1; n++; next }
    /^rp_files=/ { print "rp_files=\"" files "\""; n++; next }
    /^rp_p=/ { print "rp_p=" p; n++; next }
    /^rp_pfp=/ { print "rp_pfp=" pfp; n++; next }
    { print }
    END { if (n != 7) exit 3 }' "$RR" > "$rp_fx/scripts/cr/review-round.sh" || fail "R.repair-11815: the table has its seven lines"
assert_has "$(cat "$rp_fx/scripts/cr/review-round.sh")" "rp_p=$rp_p" "R.repair-11815: the fixture copy carries the scratch table"
cd "$rp_repo" || exit 1
GB_RR="$rp_fx/scripts/cr/review-round.sh"
rp_save() { rm -rf "$tmp/rp-$1"; mkdir -p "$tmp/rp-$1"; cp -p "$rp_dir"/"${kp}"-11815-cr-one-node-start-per-document.* "$tmp/rp-$1/" 2>/dev/null; cp -p "$rp_ledger" "$tmp/rp-$1.ledger"; }
rp_put() { rm -f "$rp_dir"/"${kp}"-11815-cr-one-node-start-per-document.*; cp -p "$tmp/rp-$1"/* "$rp_dir/" 2>/dev/null; cp -p "$tmp/rp-$1.ledger" "$rp_ledger"; }
rp_state() { gb_state "$rp_b"; cksum < "$rp_ledger"; }
rp_save pre

rp_before="$(rp_state)"
gb_rr repair-11815
assert_eq "$gb_rc" 0 "R.repair-11815: the dry run exits 0 (err: $gb_err)"
assert_eq "$gb_out" "would give back 3@${rp_h[4]:0:8}
would give back 2@${rp_h[3]:0:8}
round 3 to 1, head ${rp_h[2]:0:8}" "R.repair-11815: the dry run prints the three lines"
assert_eq "$(rp_state)" "$rp_before" "R.repair-11815: the dry run writes nothing"
gb_rr repair-11815 --apply
assert_eq "$gb_rc" 0 "R.repair-11815: --apply exits 0 (err: $gb_err)"
assert_has "$gb_out" "gave back 3@${rp_h[4]:0:8}" "R.repair-11815: --apply says what it gave back"
assert_eq "$(gb_cat "$rp_b" round)" 1 "R.repair-11815: .round is 1"
assert_eq "$(gb_cat "$rp_b" head)" "${rp_h[2]}" "R.repair-11815: .head is the answered head"
assert_eq "$(awk '{ print $3 }' "$(rp_f outage)" 2>/dev/null | tr '\n' ' ')" "repair-11815:3 repair-11815:2 " "R.repair-11815: two charge lines, keys repair-11815:3 and repair-11815:2"
rp_save a
mkdir -p "$tmp/gb-ghstub"
printf '#!/usr/bin/env bash\nexit 1\n' > "$tmp/gb-ghstub/gh"
chmod +x "$tmp/gb-ghstub/gh"
GB_ENV=(PATH="$tmp/gb-ghstub:$fixture_path")
gb_rr judge-go --branch "$rp_b" --head "${rp_h[5]}"
GB_ENV=()
assert_eq "$gb_rc" 1 "R.repair-11815 marker check (a): judge-go below the cap exits 1"
assert_has "$gb_err" "a judge GO does not replace an available round" "R.repair-11815 marker check (a): it says a round is still available"
assert_eq "$(rp_state)" "$(rp_put a; rp_state)" "R.repair-11815 marker check (a): judge-go wrote nothing"
gb_rr start --branch "$rp_b" --head "${rp_h[5]}"
assert_eq "$gb_rc" 0 "R.repair-11815: a start at a later head is admitted (err: $gb_err)"
assert_eq "$gb_out" "2 increment ${rp_h[2]}" "R.repair-11815: it opens round 2 scoped from the answered head"

rp_put a
rp_before="$(rp_state)"
gb_rr repair-11815 --apply
assert_eq "$gb_rc" 0 "R.repair-again: exit 0"
assert_eq "$gb_out" "already repaired" "R.repair-again: already repaired"
assert_eq "$(rp_state)" "$rp_before" "R.repair-again: nothing changes"

rp_mis() {
    rp_before="$(rp_state)"
    gb_rr repair-11815 --apply
    assert_eq "$gb_rc" 8 "R.repair-mismatch ($1): refused"
    assert_has "$gb_err" "$2" "R.repair-mismatch ($1): the refusal names it"
    assert_eq "$(rp_state)" "$rp_before" "R.repair-mismatch ($1): nothing written"
    rp_put pre
}
rp_put pre; printf 'x' >> "$(rp_f free)"; rp_mis "a round file byte" ".free"
rp_put pre; printf '%s\n' "${rp_h[3]}" > "$(rp_f head)"; rp_mis ".head alone" ".head"
rp_put pre; node -e 'const fs=require("fs"),p=process.argv[1],b=fs.readFileSync(p);b[20]=b[20]===0x31?0x32:0x31;fs.writeFileSync(p,b);' "$rp_ledger"; rp_mis "a ledger prefix byte" "ledger"
rp_put pre; gb_av "$rp_b" "${rp_h[5]}" codex unavailable timeout; rp_mis "a newer round-bearing row" "newer"
rp_put pre; printf 'start-snapshot 1\n' > "$(rp_f start.bak)"; rp_mis "a snapshot" ".start.bak"
rp_put pre
printf '{"kind":"delegation","ts":"2026-11-29T05:00:00Z","branch":"%s","head":"%s","reason":"r"}\n{"kind":"impacted","ts":"2026-11-29T05:01:00Z","branch":"%s","head":"%s"}\n' \
    "$rp_b" "${rp_h[5]}" "$rp_b" "${rp_h[4]}" >> "$rp_ledger"
gb_rr repair-11815
assert_eq "$gb_rc" 0 "R.repair-mismatch: a delegation or impacted row after P does not refuse (err: $gb_err)"
rp_put pre

for rp_cut in head outage; do
    rp_put pre
    rm -f "$tmp/rp-crash.fired"
    GB_ENV=(PATH="$gb_shim:$fixture_path" GB_FAULT_MV="document.$rp_cut" GB_FIRED="$tmp/rp-crash.fired")
    gb_rr repair-11815 --apply
    GB_ENV=()
    if [ -e "$tmp/rp-crash.fired" ]; then pass "R.repair-crash ($rp_cut): the shim fired"; else fail "R.repair-crash ($rp_cut): the shim never fired"; fi
    assert_eq "$gb_rc" 5 "R.repair-crash ($rp_cut): the failed write exits 5"
    if [ ! -e "$(rp_f outage)" ]; then pass "R.repair-crash ($rp_cut): no charge line in the killed state"; else fail "R.repair-crash ($rp_cut): .outage exists"; fi
    gb_rr repair-11815 --apply
    assert_eq "$gb_rc" 0 "R.repair-crash ($rp_cut): the re-run finishes (err: $gb_err)"
    rp_now="$(rp_state)"
    rp_put a
    assert_eq "$rp_now" "$(rp_state)" "R.repair-crash ($rp_cut): the final state equals check point A"
    assert_eq "$(gb_lines "$rp_b")" 2 "R.repair-crash ($rp_cut): two charge lines, never four"
done

for rp_cut in head outage; do
    rp_put pre
    rm -f "$tmp/rp-sb.fired"
    GB_ENV=(PATH="$gb_shim:$fixture_path" GB_FAULT_MV="document.$rp_cut" GB_FIRED="$tmp/rp-sb.fired")
    gb_rr repair-11815 --apply
    GB_ENV=()
    gb_rr start --branch "$rp_b" --head "${rp_h[5]}"
    assert_eq "$gb_out" "2 increment ${rp_h[2]}" "R.repair-start-between ($rp_cut): the start opens round 2 from the answered head (rc $gb_rc: $gb_err)"
    rp_before="$(rp_state)"
    gb_rr repair-11815 --apply
    assert_eq "$gb_rc" 8 "R.repair-start-between ($rp_cut): the re-run refuses (moved on)"
    assert_eq "$(rp_state)" "$rp_before" "R.repair-start-between ($rp_cut): nothing written"
    if [ ! -e "$(rp_f outage)" ]; then pass "R.repair-start-between ($rp_cut): no .outage"; else fail "R.repair-start-between ($rp_cut): .outage exists"; fi
done

rp_put a
gb_next "$rp_b" "${rp_h[5]}"; gb_miss "$rp_b" "${rp_h[5]}"; gb_abort "$rp_b" "${rp_h[5]}"
assert_eq "$gb_rc" 0 "R.repair-shared-bound: the first forward give-back is allowed (err: $gb_err)"
assert_eq "$(gb_lines "$rp_b")" 3 "R.repair-shared-bound: .outage has three lines"
gb_next "$rp_b" "${rp_h[6]}"; gb_miss "$rp_b" "${rp_h[6]}"; gb_abort "$rp_b" "${rp_h[6]}"
assert_eq "$gb_rc" 8 "R.repair-shared-bound: the second counts"
assert_eq "$(gb_cat "$rp_b" round)" 2 "R.repair-shared-bound: .round rises to 2"
cd "$gb_home" || exit 1

cf_root="$(cd "$HERE/../.." && pwd)"
cf_tmp="$tmp/rr-cf"
cf_repo="$cf_tmp/repo"; mkdir -p "$cf_repo" "$cf_tmp/bin" "$cf_tmp/handover" "$cf_tmp/cache/launch-logs" "$cf_tmp/disktmp" "$cf_tmp/t3" "$cf_tmp/home/.config/himmel"
printf '%s\n' "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" > "$cf_tmp/home/.config/himmel/go-hmac.key"
chmod 600 "$cf_tmp/home/.config/himmel/go-hmac.key"
(
    cd "$cf_repo" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test; git config user.name t; git config commit.gpgsign false
    git remote add origin "$(git -C "$cf_root" remote get-url origin)"
    printf 'a\n' > a.txt; git add a.txt && git commit -qm "chore: base"
    git update-ref refs/remotes/origin/main HEAD
    git checkout -qb feat/cf-demo
    printf 'b\n' >> a.txt; git commit -qam "feat: change"
) || exit 1
cf_sha="$(git -C "$cf_repo" rev-parse feat/cf-demo)"
cf_led="$cf_repo/.git/cr-critic-scores.jsonl"
HOME="$cf_tmp/home" CR_LEDGER="$cf_led" bash "$cf_root/scripts/handover/set-impl-family.sh" --model gpt-6.2-sol --source "t3:cf-author-1" --actor launcher --worktree "$cf_repo" >/dev/null
cf_rled="$cf_tmp/route-ledger.jsonl"
cf_rid="$(HOME="$cf_tmp/home" HIMMEL_ROUTE_LEDGER="$cf_rled" node "$cf_root/scripts/lanes/route.mjs" ask --kind judge --phase first --delta-class trust --head "$cf_sha" --no-lanes --record | jq -er .route_id)"
printf '{"thread":{"threadId":"cf-claude-1","providerInstanceId":"claudeAgent","model":"claude-opus-5-6","options":[{"id":"effort","value":"high"}]}}\n' > "$cf_tmp/t3/cf-claude-1.json"
cat > "$cf_tmp/bin/t3" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" = thread ] && [ "\${2:-}" = show ] && cat "$cf_tmp/t3/\${3}.json"
EOF
chmod +x "$cf_tmp/bin/t3"
HOME="$cf_tmp/home" HIMMELCTL_CACHE_DIR="$cf_tmp/cache" bash "$cf_root/scripts/handover/launch-record.sh" cfj1 bare claude-t3 judge "t3:cf-claude-1" claude-opus-5-6 "$cf_rid" high --provider claudeAgent --head "$cf_sha" --branch feat/cf-demo --pr 777 || exit 1
cf_jd="$(HOME="$cf_tmp/home" HIMMEL_TMP_ROOT="$cf_tmp/disktmp" bash "$cf_root/scripts/judge-dir.sh" --t3 cf-claude-1)" || exit 1
printf 'reviewed %s\n' "$cf_sha" > "$cf_jd/ev.md" || exit 1
HOME="$cf_tmp/home" HANDOVER_DIR="$cf_tmp/handover" USER_SLUG=tuser HIMMEL_TMP_ROOT="$cf_tmp/disktmp" HIMMEL_REPO="$cf_repo" CLAUDE_CODE_SESSION_ID="" \
    bash "$cf_root/scripts/handover/write-verdict.sh" cfj1 GO "$cf_sha" --pr 777 --branch feat/cf-demo --evidence-file "$cf_jd/ev.md" --model claude-opus-5-6 --effort high --provider claudeAgent --thread-id cf-claude-1 --route-id "$cf_rid" >/dev/null || exit 1
cf_vfile="$(find "$cf_tmp/handover" -path '*/verdicts/cfj1/*.md' | head -n 1)"
[ -n "$cf_vfile" ] && [ -f "$cf_vfile" ] || { echo "FATAL: missing cfj1 verdict fixture" >&2; exit 1; }
cat > "$cf_tmp/bin/gh" <<'CFGH'
#!/usr/bin/env bash
if [ "${1:-}" = pr ] && [ "${2:-}" = view ]; then
    [ "${CF_PR_FAIL:-0}" = 1 ] && exit 1
    printf '{"state":"%s","headRefName":"%s","headRefOid":"%s","url":"https://github.com/acme/himmel/pull/%s"}\n' "${CF_PR_STATE:-OPEN}" "${CF_PR_BR:-feat/cf-demo}" "${CF_PR_SHA:-}" "${3:-777}"
    exit 0
fi
if [ "${1:-}" = api ] && [ "${2:-}" = graphql ]; then
    [ "${CF_TH_FAIL:-0}" = 1 ] && exit 1
    case " $* " in
        *" n=${CF_EXPECT_PR:-777} "*) ;;
        *) exit 1 ;;
    esac
    case " $* " in
        *" o={owner} "*) ;;
        *) exit 1 ;;
    esac
    case " $* " in
        *" r={repo} "*) ;;
        *) exit 1 ;;
    esac
    if [ "${CF_TH_OPEN:-0}" = 1 ]; then
        printf '1 false null\n  a.txt:1 by rev at 2026-01-01T00:00:00Z\n'
    else
        printf '0 false null\n'
    fi
    exit 0
fi
exit 1
CFGH
chmod +x "$cf_tmp/bin/gh"
cf_run() {
    (
        cd "$cf_repo" || exit 1
        PATH="$cf_tmp/bin:$fixture_path" HOME="$cf_tmp/home" HANDOVER_DIR="$cf_tmp/handover" USER_SLUG=tuser \
            HIMMELCTL_CACHE_DIR="$cf_tmp/cache" HIMMEL_ROUTE_LEDGER="$cf_rled" T3_SEND_BIN="$cf_tmp/bin/t3" \
            CR_LEDGER="$cf_led" HIMMEL_REPO="$cf_repo" CF_PR_SHA="$cf_sha" \
            bash "$cf_root/scripts/cr/review-round.sh" "$@"
    )
}
cf_out="$(cf_run judge-go --cross-family --pr 777 --branch feat/cf-demo --head "$cf_sha" --verdict "$cf_vfile" --open-threads-ok "override" 2>&1)"; cf_rc=$?
assert_eq "$cf_rc" 2 "CF.1 --cross-family refuses --open-threads-ok (rc 2)"
cf_out="$(CF_PR_FAIL=1 cf_run judge-go --cross-family --pr 777 --branch feat/cf-demo --head "$cf_sha" --verdict "$cf_vfile" 2>&1)"; cf_rc=$?
assert_eq "$cf_rc" 8 "CF.2 --cross-family refuses unreadable/missing open PR (rc 8)"
cf_out="$(CF_TH_FAIL=1 cf_run judge-go --cross-family --pr 777 --branch feat/cf-demo --head "$cf_sha" --verdict "$cf_vfile" 2>&1)"; cf_rc=$?
assert_eq "$cf_rc" 8 "CF.3 --cross-family refuses failed thread query (rc 8)"
cf_out="$(CF_TH_OPEN=1 cf_run judge-go --cross-family --pr 777 --branch feat/cf-demo --head "$cf_sha" --verdict "$cf_vfile" 2>&1)"; cf_rc=$?
assert_eq "$cf_rc" 8 "CF.4 --cross-family refuses unresolved review thread (rc 8)"
assert_has "$cf_out" "unresolved review thread" "CF.4 refusal names unresolved review thread"
cf_out="$(cf_run judge-go --cross-family --pr 777 --branch feat/cf-demo --head "$cf_sha" --verdict "$cf_vfile" 2>&1)"; cf_rc=$?
assert_eq "$cf_rc" 0 "CF.5 --cross-family admits verified cross-family T3 judge GO (err: $cf_out)"
assert_eq "$(jq -r 'select(.kind=="judge-go" and .cross_family==true) | "\(.pr):\(.repo):\(.judge_family)"' "$cf_led" | tail -n 1)" "777:acme/himmel:anthropic" "CF.6 ledger records cross_family row with pr, repo, judge_family"
cf_source_sha="$(HOME="$cf_tmp/home" bash -c '. "$1"; go_record_sha256' _ "$cf_root/scripts/lib/go-gate.sh" < "$cf_vfile")" || exit 1
assert_eq "$(jq -r 'select(.kind=="judge-go" and .cross_family==true) | .source_sha256' "$cf_led" | tail -n 1)" "$cf_source_sha" "CF.6 ledger records the exact signed verdict digest"
cf_out="$(CF_PR_BR=feat/other-branch cf_run judge-go --cross-family --pr 777 --branch feat/other-branch --head "$cf_sha" --verdict "$cf_vfile" 2>&1)"; cf_rc=$?
assert_eq "$cf_rc" 8 "CF.7 --cross-family refuses verdict signed for different branch (rc 8)"
assert_has "$cf_out" "does not match PR branch" "CF.7 refusal names branch mismatch"
cf_nat_jd="$(HOME="$cf_tmp/home" HIMMEL_TMP_ROOT="$cf_tmp/disktmp" bash "$cf_root/scripts/judge-dir.sh" 777)" || exit 1
printf 'native reviewed %s\n' "$cf_sha" > "$cf_nat_jd/ev.md" || exit 1
HOME="$cf_tmp/home" HANDOVER_DIR="$cf_tmp/handover" USER_SLUG=tuser HIMMEL_TMP_ROOT="$cf_tmp/disktmp" HIMMEL_REPO="$cf_repo" CLAUDE_CODE_SESSION_ID="11111111-2222-3333-4444-555555555555" \
    bash "$cf_root/scripts/handover/write-verdict.sh" cfjnat GO "$cf_sha" --pr 777 --branch feat/cf-demo --evidence-file "$cf_nat_jd/ev.md" --model claude-opus-5-6 --effort high --route-id "$cf_rid" >/dev/null || exit 1
cf_nat_vfile="$(find "$cf_tmp/handover" -path '*/verdicts/cfjnat/*.md' | head -n 1)"
[ -n "$cf_nat_vfile" ] && [ -f "$cf_nat_vfile" ] || exit 1
cf_out="$(cf_run judge-go --cross-family --pr 777 --branch feat/cf-demo --head "$cf_sha" --verdict "$cf_nat_vfile" 2>&1)"; cf_rc=$?
assert_eq "$cf_rc" 8 "CF.8 --cross-family refuses native non-T3 verdict (rc 8)"
assert_has "$cf_out" "requires a T3 cross-family verdict" "CF.8 refusal names T3 cross-family requirement"
cf_nogo_jd="$(HOME="$cf_tmp/home" HIMMEL_TMP_ROOT="$cf_tmp/disktmp" bash "$cf_root/scripts/judge-dir.sh" --t3 cf-nogo-ci)" || exit 1
printf 'class: other\nclass-reason: ci red only\n\nci red only at %s\n' "$cf_sha" > "$cf_nogo_jd/ev.md" || exit 1
HOME="$cf_tmp/home" HANDOVER_DIR="$cf_tmp/handover" USER_SLUG=tuser HIMMEL_TMP_ROOT="$cf_tmp/disktmp" HIMMEL_REPO="$cf_repo" CLAUDE_CODE_SESSION_ID="" \
    bash "$cf_root/scripts/handover/write-verdict.sh" cfjnogo NO-GO "$cf_sha" --pr 777 --branch feat/cf-demo --evidence-file "$cf_nogo_jd/ev.md" --model claude-opus-5-6 --effort high --provider claudeAgent --thread-id cf-nogo-ci --route-id "$cf_rid" --cause ci --judge judge >/dev/null || exit 1
cf_nogo_vfile="$(find "$cf_tmp/handover" -path '*/verdicts/cfjnogo/judge.md' | head -n 1)"
[ -n "$cf_nogo_vfile" ] && [ -f "$cf_nogo_vfile" ] || exit 1
cf_nogo_hash="$(HOME="$cf_tmp/home" bash -c '. "$1"; go_record_sha256' _ "$cf_root/scripts/lib/go-gate.sh" < "$cf_nogo_vfile")" || exit 1
sleep 1
printf 'supersedes cfjnogo: ci rerun green at %s\n' "$cf_sha" > "$cf_jd/ev-sup.md" || exit 1
HOME="$cf_tmp/home" HANDOVER_DIR="$cf_tmp/handover" USER_SLUG=tuser HIMMEL_TMP_ROOT="$cf_tmp/disktmp" HIMMEL_REPO="$cf_repo" CLAUDE_CODE_SESSION_ID="" \
    bash "$cf_root/scripts/handover/write-verdict.sh" cfj1 GO "$cf_sha" --pr 777 --branch feat/cf-demo --evidence-file "$cf_jd/ev-sup.md" --model claude-opus-5-6 --effort high --provider claudeAgent --thread-id cf-claude-1 --route-id "$cf_rid" --supersedes "cfjnogo/judge:$cf_nogo_hash" --judge sup-go >/dev/null || exit 1
cf_sup_vfile="$(find "$cf_tmp/handover" -path '*/verdicts/cfj1/sup-go.md' | head -n 1)"
[ -n "$cf_sup_vfile" ] && [ -f "$cf_sup_vfile" ] || exit 1
cf_out="$(cf_run judge-go --cross-family --pr 777 --branch feat/cf-demo --head "$cf_sha" --verdict "$cf_sup_vfile" 2>&1)"; cf_rc=$?
assert_eq "$cf_rc" 0 "CF.9 --cross-family honors authenticated supersession of same-head CI-only NO-GO (err: $cf_out)"
cf_def_jd="$(HOME="$cf_tmp/home" HIMMEL_TMP_ROOT="$cf_tmp/disktmp" bash "$cf_root/scripts/judge-dir.sh" --t3 cf-nogo-def)" || exit 1
printf 'class: other\nclass-reason: blocking defect\n\nblocking defect at %s\n' "$cf_sha" > "$cf_def_jd/ev.md" || exit 1
HOME="$cf_tmp/home" HANDOVER_DIR="$cf_tmp/handover" USER_SLUG=tuser HIMMEL_TMP_ROOT="$cf_tmp/disktmp" HIMMEL_REPO="$cf_repo" CLAUDE_CODE_SESSION_ID="" \
    bash "$cf_root/scripts/handover/write-verdict.sh" cfjdef NO-GO "$cf_sha" --pr 777 --branch feat/cf-demo --evidence-file "$cf_def_jd/ev.md" --model claude-opus-5-6 --effort high --provider claudeAgent --thread-id cf-nogo-def --route-id "$cf_rid" --judge judge >/dev/null || exit 1
cf_out="$(cf_run judge-go --cross-family --pr 777 --branch feat/cf-demo --head "$cf_sha" --verdict "$cf_sup_vfile" 2>&1)"; cf_rc=$?
assert_eq "$cf_rc" 8 "CF.10 --cross-family still vetoes on unsuperseded defect NO-GO (rc 8)"
assert_has "$cf_out" "vetoed by judge NO-GO" "CF.10 refusal names judge NO-GO veto"
rm -rf "$cf_tmp"

cn_real="$(cd "$HERE/../.." && pwd)"
cn_bucket_dir="$(basename "$(dirname "$(git -C "$cn_real" rev-parse --path-format=absolute --git-common-dir)")")"
cn_tmp="$tmp/rr-cn"; cn_own="$cn_tmp/own/$cn_bucket_dir"; cn_repo="$cn_tmp/repo"
mkdir -p "$cn_tmp/bin" "$cn_tmp/handover" "$cn_tmp/cache/launch-logs" "$cn_tmp/disktmp" "$cn_tmp/t3" "$cn_tmp/home/.config/himmel" "$cn_tmp/home/.claude/projects/nat"
printf '%s\n' "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" > "$cn_tmp/home/.config/himmel/go-hmac.key"
chmod 600 "$cn_tmp/home/.config/himmel/go-hmac.key"
cn_url="$(git -C "$cn_real" remote get-url origin)"
cn_g() { git -c user.email=t@t.test -c user.name=t -c commit.gpgsign=false "$@"; }
mkdir -p "$cn_own/scripts/lib" "$cn_own/scripts/cr" "$cn_own/scripts/handover/chief-kit" "$cn_own/scripts/ci"
for cn_sub in lib cr handover/chief-kit; do
    for cn_f in "$cn_real/scripts/$cn_sub"/*; do ln -s "$cn_f" "$cn_own/scripts/$cn_sub/${cn_f##*/}"; done
done
for cn_f in "$cn_real/scripts/handover"/*; do [ "${cn_f##*/}" = chief-kit ] || ln -s "$cn_f" "$cn_own/scripts/handover/${cn_f##*/}"; done
for cn_f in "$cn_real/scripts"/*; do [ -e "$cn_own/scripts/${cn_f##*/}" ] || [ -L "$cn_own/scripts/${cn_f##*/}" ] || ln -s "$cn_f" "$cn_own/scripts/${cn_f##*/}"; done
for cn_f in lib/go-gate.sh lib/git-clean.sh lib/load-dotenv.sh lib/user-slug.sh lib/handover-path.sh lib/version-bump-only.sh cr/review-round.sh handover/chief-kit/delta-class.sh; do
    rm -f "$cn_own/scripts/$cn_f"; cp "$cn_real/scripts/$cn_f" "$cn_own/scripts/$cn_f"
done
cn_g init -q -b main "$cn_own"
printf '^trusted/\n' > "$cn_own/scripts/ci/ci-trust-paths.txt"
printf 'base\n' > "$cn_own/a.txt"
cn_g -C "$cn_own" add scripts/ci/ci-trust-paths.txt a.txt && cn_g -C "$cn_own" commit -q -m base
cn_g -C "$cn_own" remote add origin "$cn_url"
cn_g -C "$cn_own" update-ref refs/remotes/origin/main HEAD
cn_g clone -q "$cn_own" "$cn_repo" && cn_g -C "$cn_repo" remote set-url origin "$cn_url" && cn_g -C "$cn_repo" checkout -q -b feat/cn-demo
cn_commit() {
    mkdir -p "$cn_repo/$(dirname "$1")"
    if [ "$2" = first ]; then { printf '%s\n' "$3"; tail -n +2 "$cn_repo/$1"; } > "$cn_repo/$1.new" && mv "$cn_repo/$1.new" "$cn_repo/$1"; else printf '%s\n' "$3" >> "$cn_repo/$1"; fi
    cn_g -C "$cn_repo" add -A && cn_g -C "$cn_repo" commit -q -m "c $1 $3" && cn_g -C "$cn_repo" rev-parse HEAD
}
cn_J=$(cn_commit a.txt append j)
cn_H1=$(cn_commit a.txt first base1)
cn_H2=$(cn_commit a.txt first base2)
cn_g -C "$cn_repo" checkout -q -b cn-trust "$cn_J"; cn_HT=$(cn_commit trusted/x.txt append t)
cn_g -C "$cn_repo" checkout -q feat/cn-demo
cn_led="$cn_repo/.git/cr-critic-scores.jsonl"
cn_x() {
    ( cd "$cn_repo" && env PATH="$cn_tmp/bin:$fixture_path" HOME="$cn_tmp/home" HANDOVER_DIR="$cn_tmp/handover" USER_SLUG=tuser HIMMEL_TMP_ROOT="$cn_tmp/disktmp" \
        HIMMELCTL_CACHE_DIR="$cn_tmp/cache" HIMMEL_ROUTE_LEDGER="$cn_tmp/route-ledger.jsonl" T3_SEND_BIN="$cn_tmp/bin/t3" T3_FIXTURE_DIR="$cn_tmp/t3" \
        CR_LEDGER="$cn_led" HIMMEL_REPO="$cn_repo" CF_PR_SHA="${CN_SHA:-}" CLAUDE_CODE_SESSION_ID="${CN_SESSION:-}" "$@" )
}
cat > "$cn_tmp/bin/t3" <<'CNT3'
#!/usr/bin/env bash
if [ "${1:-}" = thread ] && [ "${2:-}" = show ]; then
    case "${3:-}" in ""|*/*|*..*) exit 1 ;; esac
    [ -f "$T3_FIXTURE_DIR/${3}.json" ] || exit 1
    cat "$T3_FIXTURE_DIR/${3}.json"
    exit 0
fi
exit 2
CNT3
cat > "$cn_tmp/bin/gh" <<'CNGH'
#!/usr/bin/env bash
if [ "${1:-}" = pr ] && [ "${2:-}" = view ]; then
    printf '{"state":"OPEN","headRefName":"feat/cn-demo","headRefOid":"%s","url":"https://github.com/acme/himmel/pull/%s"}\n' "${CF_PR_SHA:-}" "${3:-777}"
    exit 0
fi
if [ "${1:-}" = api ] && [ "${2:-}" = graphql ]; then
    if [ "${CF_TH_OPEN:-0}" = 1 ]; then printf '1 false null\n  a.txt:1 by rev at 2026-01-01T00:00:00Z\n'; else printf '0 false null\n'; fi
    exit 0
fi
exit 1
CNGH
chmod +x "$cn_tmp/bin/t3" "$cn_tmp/bin/gh"
cn_x bash "$cn_real/scripts/handover/set-impl-family.sh" --model gpt-6.2-sol --source "t3:cn-author" --actor launcher --worktree "$cn_repo" >/dev/null || fail "CF.N fixture: set-impl-family"
# shellcheck disable=SC2016  # the bash -c body is single-quoted on purpose; its own shell expands it
cn_gg() { cn_x bash -c '. "$1"; . "${1%/*}/handover-path.sh"; shift; "$@"' _ "$cn_own/scripts/lib/go-gate.sh" "$@"; }
cn_SC="$(cn_gg go_verdict_scope "$cn_own" "")"
cn_HR="$(cn_gg go_resolve_root "$cn_own")"
cn_ask() {
    jq -nc --arg r "$1" --arg c "$2" --arg ph "$3" --arg dc "$4" --arg h "$5" --arg j "${6:-}" --arg q "${7:-}" \
        '{v:1,event:"ask",kind:"ask",route_id:$r,rule:"J2",class:$c,asked:({kind:"judge",phase:$ph,delta_class:$dc,head:$h}
          + (if $j != "" then {judged_head:$j} else {} end) + (if $q != "" then {prior_qid:$q} else {} end))}' >> "$cn_tmp/route-ledger.jsonl"
}
cn_n=0; cn_RID=; cn_newrid() { cn_n=$((cn_n + 1)); cn_RID="$(printf 'cc%010x' "$cn_n")"; }
cn_t=0
cn_t3v() {
    local qid=$1 ans=$2 head=$3 route=$4 prov=$5 model=$6 eff=$7 lane=$8 name=$9 tid jd ev
    cn_t=$((cn_t + 1)); tid="cnt$cn_t"
    printf '{"thread":{"threadId":"%s","providerInstanceId":"%s","model":"%s","options":[{"id":"reasoningEffort","value":"%s"}],"createdBy":"agent"},"error":null}\n' \
        "$tid" "$prov" "$model" "$eff" > "$cn_tmp/t3/$tid.json"
    cn_x bash "$cn_real/scripts/handover/launch-record.sh" "cnl-$tid" bare "$lane" judge "t3:$tid" "$model" "$route" "$eff" --provider "$prov" --head "$head" --branch feat/cn-demo --pr 777 >/dev/null || return 1
    jd="$(cn_x bash "$cn_real/scripts/judge-dir.sh" --t3 "$tid")" || return 1
    ev="$jd/ev-$cn_t.md"
    if [ "$ans" = NO-GO ]; then printf 'class: other\nclass-reason: test veto\n\nchecked diff at %s\n' "$head" > "$ev"; else printf 'checked diff at %s\n' "$head" > "$ev"; fi
    cn_x bash "$cn_real/scripts/handover/write-verdict.sh" "$qid" "$ans" "$head" --pr 777 --branch feat/cn-demo --evidence-file "$ev" \
        --model "$model" --effort "$eff" --provider "$prov" --thread-id "$tid" --route-id "$route" --judge "$name" >/dev/null || return 1
}
cn_vpath() { find "$cn_tmp/handover" -path "*/verdicts/$1/$2.md" | head -n 1; }
cn_resign() {
    local dst="$cn_HR/$cn_SC/verdicts/$2/$3.md" mac
    mkdir -p "${dst%/*}"
    sed '$d' "$1" > "$cn_tmp/rs.tmp"
    if [ -n "${4:-}" ]; then sed -E "$4" "$cn_tmp/rs.tmp" > "$cn_tmp/rs.tmp2" && mv "$cn_tmp/rs.tmp2" "$cn_tmp/rs.tmp"; fi
    # shellcheck disable=SC2016  # the bash -c body is single-quoted on purpose; its own shell expands it
    mac="$(cn_x bash -c '. "$1"; . "${1%/*}/handover-path.sh"; go_verdict_mac "$2" "$3" "$4"' _ "$cn_own/scripts/lib/go-gate.sh" "$cn_SC" "$2" "$3" < "$cn_tmp/rs.tmp")" || return 1
    { cat "$cn_tmp/rs.tmp"; printf 'mac: %s\n' "$mac"; } > "$dst"
}
cn_rr() {
    CN_SHA="$1" cn_x bash "$cn_own/scripts/cr/review-round.sh" judge-go --cross-family --pr 777 --branch feat/cn-demo --head "$1" --verdict "$2" 2>&1
}
cn_newrid; cn_ask "$cn_RID" deep first trust "$cn_J"
cn_t3v cn1 GO "$cn_J" "$cn_RID" claudeAgent claude-opus-5-6 high claude-t3 root || fail "CF.N fixture: root"
cn_nq1="$cn_HR/$cn_SC/verdicts/cn1"
cn_nfile="$cn_nq1/delta-noop-$cn_H1.md"
cn_resign "$cn_nq1/root.md" cn1 "delta-noop-$cn_H1" "s/for head \`$cn_J\`/for head \`$cn_H1\`/;s/^(pr: 777)\$/\\1\\ndelta: no-op\\ndelta-judged: $cn_J\\ndelta-class: none\\ndelta-main: $(cn_g -C "$cn_own" rev-parse HEAD)/;/^branch: /d" \
    || fail "CF.N fixture: no-op"

cn_out="$(CF_TH_OPEN=1 cn_rr "$cn_H1" "$cn_nfile")"; cn_rc=$?
assert_eq "$cn_rc" 8 "CF.N2 an open thread refuses before the no-op fork (rc 8)"
assert_has "$cn_out" "unresolved review thread" "CF.N2 names the thread reason"
cn_out="$(CN_SHA="$cn_H2" cn_x bash "$cn_own/scripts/cr/review-round.sh" judge-go --cross-family --pr 777 --branch feat/cn-demo --head "$cn_H1" --verdict "$cn_nfile" 2>&1)"; cn_rc=$?
assert_eq "$cn_rc" 8 "CF.N3 a moved head refuses before the no-op fork (rc 8)"
assert_has "$cn_out" "does not match open PR" "CF.N3 names the head reason"
cn_out="$(cn_rr "$cn_H1" "$cn_nfile")"; cn_rc=$?
assert_eq "$cn_rc" 8 "CF.N1 a no-op record stands in for no critic (rc 8: $cn_out)"
assert_has "$cn_out" "is a carry record, not a review" "CF.N1 names the carry record"
assert_has "$cn_out" "have a judge rule on $cn_H1 itself" "CF.N1 names the way on"
assert_eq "$(jq -c 'select(.delta == "no-op")' "$cn_led" | wc -l | tr -d ' ')" 0 "CF.N1 writes no ledger row"

cn_newrid; cn_ask "$cn_RID" deep first trust "$cn_J"
cn_t3v cnq1 NO-GO "$cn_J" "$cn_RID" claudeAgent claude-opus-5-6 high claude-t3 anchor || fail "CF.F fixture: anchor"
cn_newrid; cn_ask "$cn_RID" standard re-judge finding "$cn_H1" "$cn_J" cnq1
cn_t3v cnf1 GO "$cn_H1" "$cn_RID" claudeAgent claude-sonnet-5-5 high claude-t3 h || fail "CF.F fixture: finding GO"
cn_out="$(cn_rr "$cn_H1" "$(cn_vpath cnf1 h)")"; cn_rc=$?
assert_eq "$cn_rc" 0 "CF.F1 a standard-class T3 finding GO with a valid anchor in PWD is admitted (rc 0: $cn_out)"
cn_newrid; cn_ask "$cn_RID" standard re-judge finding "$cn_HT" "$cn_J" cnq1
cn_t3v cnf2 GO "$cn_HT" "$cn_RID" claudeAgent claude-sonnet-5-5 high claude-t3 h || fail "CF.F fixture: trust-delta GO"
cn_out="$(cn_rr "$cn_HT" "$(cn_vpath cnf2 h)")"; cn_rc=$?
assert_eq "$cn_rc" 8 "CF.F2 the same with a trust delta refuses (rc 8)"
assert_has "$cn_out" "below the required deep" "CF.F2 names the route-class reason"
cn_nsid="66666666-6666-4666-8666-666666666666"
printf '{"type":"assistant","message":{"model":"claude-opus-5-6"}}\n' > "$cn_tmp/home/.claude/projects/nat/$cn_nsid.jsonl"
cn_newrid; cn_ask "$cn_RID" deep first trust "$cn_J"; cn_rjn=$cn_RID
cn_x bash "$cn_real/scripts/handover/launch-record.sh" cnl-nat bare native judge "$cn_nsid" opus "$cn_rjn" high >/dev/null || fail "CF.F fixture: native launch"
cn_njd="$(cn_x bash "$cn_real/scripts/judge-dir.sh" 777 n)"; printf 'native checked %s\n' "$cn_J" > "$cn_njd/ev.md"
CN_SESSION="$cn_nsid" cn_x bash "$cn_real/scripts/handover/write-verdict.sh" cnqn GO "$cn_J" --pr 777 --branch feat/cn-demo --evidence-file "$cn_njd/ev.md" \
    --model claude-opus-5-6 --effort high --route-id "$cn_rjn" --judge anchor >/dev/null || fail "CF.F fixture: native anchor"
cn_newrid; cn_ask "$cn_RID" standard re-judge finding "$cn_H1" "$cn_J" cnqn
cn_t3v cnf3 GO "$cn_H1" "$cn_RID" claudeAgent claude-sonnet-5-5 high claude-t3 h || fail "CF.F fixture: native-anchored GO"
cn_out="$(cn_rr "$cn_H1" "$(cn_vpath cnf3 h)")"; cn_rc=$?
assert_eq "$cn_rc" 8 "CF.F3 a same-family native anchor under a cross-family admission refuses (rc 8)"
assert_has "$cn_out" "anchor not verified cross-family" "CF.F3 names the cross-family anchor reason"
rm -rf "$cn_tmp"

vb_repo="$tmp/vbrepo"
mkdir -p "$vb_repo"
vb_res="$(
    cd "$vb_repo" || exit 1
    git -c init.defaultBranch=main init -q || exit 1
    git config user.email t@t.test; git config user.name tester; git config commit.gpgsign false
    mkdir -p marketplace/plugins/vp/.claude-plugin
    mkman() { printf '{\n  "name": "vp",\n  "version": "%s",\n  "a": 1,\n  "b": 2,\n  "c": 3,\n  "description": "%s",\n  "d": 4,\n  "e": 5,\n  "f": 6,\n  "homepage": "%s"\n}\n' "$1" "${2:-d0}" "${3:-h0}" > marketplace/plugins/vp/.claude-plugin/plugin.json; }
    step() { git add -A && git commit -qm "$1" && git rev-parse HEAD; }
    mkman 1.0.0; base="$(step base)"
    . "$HERE/../lib/version-bump-only.sh" || exit 1
    vbrow() {
        git checkout -q -B "vm-$1" "$base"; mkman "$2" "${5:-d0}" "${6:-h0}"; vm="$(step "main $1")"
        git checkout -q -B "vb-$1" "$base"; mkman "$3" "${7:-d0}" "${8:-h0}"; vbr="$(step "branch $1")"
        git merge -q --no-edit "vm-$1" >/dev/null 2>&1
        mkman "$4" "${9:-d0}" "${10:-h0}"; vn="$(step "resolved $1")"
        vo="$(git merge-tree --write-tree --name-only --no-messages "$vbr" "$vm" 2>/dev/null)"; vrc=$?
        if version_only_merge "$vbr" "$vm" "$vn" "$vo" "$vrc"; then echo "$1=yes"; else echo "$1=no"; fi
    }
    vbrow plusone 1.0.2 1.0.1 1.0.3
    vbrow branchhigher 1.0.2 1.1.0 1.1.0
    vbrow equalmain 1.0.2 1.0.1 1.0.2
    vbrow belowbranch 1.0.2 1.1.0 1.0.5
    vbrow handfield 1.0.2 1.0.1 1.0.3 dmain h0 dbranch h0 dresolved h0
    vbrow carried 1.0.2 1.0.1 1.0.3 d0 hmain d0 h0 d0 hmain
)"
for vb_row in plusone:yes branchhigher:yes equalmain:no belowbranch:no handfield:no carried:yes; do
    case "$vb_res" in
        *"${vb_row%%:*}=${vb_row##*:}"*) pass "R.vb-${vb_row%%:*}: version_only_merge says ${vb_row##*:}" ;;
        *) fail "R.vb-${vb_row%%:*}: version_only_merge should say ${vb_row##*:} (got: $vb_res)" ;;
    esac
done

vb_bare="$tmp/vbbare"
mkdir -p "$vb_bare/scripts/cr" "$vb_bare/scripts/lib" "$vb_bare/repo"
cp "$HERE/review-round.sh" "$HERE/anchor-handoff.sh" "$vb_bare/scripts/cr/"
vb_bare_res="$(
    cd "$vb_bare/repo" || exit 1
    git -c init.defaultBranch=main init -q || exit 1
    git config user.email t@t.test; git config user.name tester; git config commit.gpgsign false
    mkdir -p marketplace/plugins/vp/.claude-plugin tests
    printf '{\n  "name": "vp",\n  "version": "1.0.0"\n}\n' > marketplace/plugins/vp/.claude-plugin/plugin.json
    git add -A && git commit -qm base && vb_old="$(git rev-parse HEAD)"
    printf '{\n  "name": "vp",\n  "version": "1.0.1"\n}\n' > marketplace/plugins/vp/.claude-plugin/plugin.json
    printf 'echo t\n' > tests/t.sh
    git add -A && git commit -qm bump && vb_new="$(git rev-parse HEAD)"
    vb_err="$(bash "$vb_bare/scripts/cr/review-round.sh" trivial-descendant --tests-only "$vb_old" "$vb_new" 2>&1 >/dev/null)"; vb_rc=$?
    printf 'missing rc=%s err=%s\n' "$vb_rc" "$vb_err"
    cp "$HERE/../lib/version-bump-only.sh" "$vb_bare/scripts/lib/"
    bash "$vb_bare/scripts/cr/review-round.sh" trivial-descendant --tests-only "$vb_old" "$vb_new" >/dev/null 2>&1; printf 'present rc=%s\n' "$?"
)"
assert_has "$vb_bare_res" "missing rc=2" "R.vb-bare: a bare copy that reaches a manifest rule without the lib stops, rc 2"
assert_has "$vb_bare_res" "$vb_bare/scripts/cr/../lib/version-bump-only.sh" "R.vb-bare: the refusal names the lib's path"
assert_has "$vb_bare_res" "present rc=0" "R.vb-bare: with the lib copied beside it the same call passes"

sf_fx="$tmp/sffx"
mkdir -p "$sf_fx/scripts/cr" "$sf_fx/scripts/lib"
cp -R "$fx/scripts/." "$sf_fx/scripts/"
mkdir -p "$sf_fx/scripts/handover" && cp "$HERE/../handover/single-family.sh" "$sf_fx/scripts/handover/"
cp "$HERE/single-family.sh" "$HERE/floor-provenance.sh" "$HERE/claude-floor.mjs" "$sf_fx/scripts/cr/"
cp "$HERE/../lib/review-default-base.sh" "$HERE/../lib/git-clean.sh" "$sf_fx/scripts/lib/"
sf_home="$tmp/sf-home"
mkdir -p "$sf_home/.himmel"
sf_bare="$tmp/sf-origin.git"
sf_repo="$tmp/sf-repo"
git init -q --bare -b main "$sf_bare"
(
    git init -q -b main "$sf_repo" && cd "$sf_repo" || exit 1
    git config user.email t@t.test; git config user.name tester; git config commit.gpgsign false
    printf 'base\n' > f.txt; git add f.txt; git commit -qm base
    git remote add origin "$sf_bare"; git push -q origin main; git fetch -q origin
    git checkout -q -b sf-br
    printf 'x\n' >> f.txt; git commit -qam work
) || fail "R.floor-reviewed-head: fixture repo"
sf_base="$(git -C "$sf_repo" rev-parse main)"
sf_head="$(git -C "$sf_repo" rev-parse HEAD)"
sf_gd="$sf_repo/.git"
mkdir -p "$sf_gd/cr-floor" "$sf_gd/cr-review-rounds"
sf_env=(HOME="$sf_home" HIMMEL_POLICY_FOLLOWS_HOME=1 CR_FLOOR_KEY_DIR="$tmp/sf-keys" CR_LEDGER="$sf_gd/cr-critic-scores.jsonl")
env "${sf_env[@]}" node "$sf_fx/scripts/cr/claude-floor.mjs" init-key >/dev/null 2>&1 || fail "R.floor-reviewed-head: init-key"
sf_hash="$(git -C "$sf_repo" -c core.abbrev=10 diff --no-color --no-ext-diff "$sf_base...$sf_head" | git hash-object --stdin)"
printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"s-1","dispatch_id":"d-1","model":"claude-floor","family":"claude","findings":[]}\n' "$sf_head" "$sf_base" "$sf_hash" > "$tmp/sf-art.json"
printf '{"id":"d-1","status":"completed","outcome":{"is_error":false,"session_id":"s-1"}}\n' > "$tmp/sf-row.json"
env "${sf_env[@]}" node "$sf_fx/scripts/cr/claude-floor.mjs" sign "$tmp/sf-art.json" "$tmp/sf-row.json" > "$sf_gd/cr-floor/$sf_head.json" || fail "R.floor-reviewed-head: sign"
printf '%s\n' 3 > "$sf_gd/cr-review-rounds/sf-br.round"
printf '%s\n' "$sf_head" > "$sf_gd/cr-review-rounds/sf-br.head"
sf_floor_row() { printf '{"kind":"avail","branch":"sf-br","head":"%s","model":"claude-floor","status":"%s"%s}\n' "$sf_head" "$1" "${2:+,\"reason\":\"$2\"}" >> "$sf_gd/cr-critic-scores.jsonl"; }
: > "$sf_gd/cr-critic-scores.jsonl"
sf_floor_row ok
sf_jg() { (cd "$sf_repo" && env "${sf_env[@]}" PATH="$tmp/thbin:$fixture_path" STUB_PRS='[]' bash "$sf_fx/scripts/cr/review-round.sh" judge-go --branch sf-br --head "$sf_head" 2>&1; printf 'rc=%s\n' "$?"); }
printf '%s\n' '{"policy":{}}' > "$sf_home/.himmel/config.json"
sf_out="$(sf_jg)"
assert_has "$sf_out" "does not descend from a critic-reviewed head" "R.floor-reviewed-head: no declared family, a signed floor alone is no reviewed head"
printf '%s\n' '{"policy":{"CR_SINGLE_FAMILY":"claude"}}' > "$sf_home/.himmel/config.json"
sf_out="$(sf_jg)"
assert_lacks "$sf_out" "does not descend from a critic-reviewed head" "R.floor-reviewed-head: a declared family with a verified floor artifact is a reviewed head"
assert_has "$sf_out" "rc=" "R.floor-reviewed-head: the judge-go run finished"
assert_lacks "$sf_out" "rc=8" "R.floor-reviewed-head: judge-go got past the reviewed-head refusal (rc 8)"
assert_lacks "$sf_out" "rc=5" "R.floor-reviewed-head: judge-go did not crash on a state error (rc 5)"
cp "$sf_gd/cr-floor/$sf_head.json" "$tmp/sf-good.json"
jq -c '.model = "gemini-floor" | .family = "gemini"' "$tmp/sf-good.json" > "$sf_gd/cr-floor/$sf_head.json"
sf_out="$(sf_jg)"
assert_has "$sf_out" "does not descend from a critic-reviewed head" "R.floor-reviewed-head: a relabelled floor artifact is no reviewed head"
cp "$tmp/sf-good.json" "$sf_gd/cr-floor/$sf_head.json"
printf '%s\n' '{"policy":{"CR_SINGLE_FAMILY":"gemini"}}' > "$sf_home/.himmel/config.json"
sf_out="$(sf_jg)"
assert_has "$sf_out" "does not descend from a critic-reviewed head" "R.floor-reviewed-head: a claude artifact does not satisfy a declared gemini family"
printf '%s\n' '{"policy":{"CR_SINGLE_FAMILY":"claude"}}' > "$sf_home/.himmel/config.json"
: > "$sf_gd/cr-critic-scores.jsonl"
sf_out="$(sf_jg)"
assert_has "$sf_out" "does not descend from a critic-reviewed head" "R.floor-avail: a signed floor with no floor avail row is no reviewed head"
sf_floor_row ok; sf_floor_row unavailable record-failed
sf_out="$(sf_jg)"
assert_has "$sf_out" "does not descend from a critic-reviewed head" "R.floor-avail: a floor avail row cancelled by record-failed is no reviewed head"
sf_floor_row ok
sf_out="$(sf_jg)"
assert_lacks "$sf_out" "does not descend from a critic-reviewed head" "R.floor-avail: a later ok row re-arms the floor"

printf '%s\n' '{"policy":{"CR_SINGLE_FAMILY":"claude"}}' > "$sf_home/.himmel/config.json"
{ git -C "$sf_repo" checkout -q sf-br && printf 'y\n' >> "$sf_repo/f.txt" && git -C "$sf_repo" commit -qam work2; } || fail "R.floor-delta: second commit"
sf_head2="$(git -C "$sf_repo" rev-parse HEAD)"
sf_st() { (cd "$sf_repo" && env "${sf_env[@]}" PATH="$tmp/thbin:$fixture_path" STUB_PRS='[]' bash "$sf_fx/scripts/cr/review-round.sh" start --branch sf-br --head "$sf_head2" 2>&1; printf 'rc=%s\n' "$?"); }
printf '%s\n' 1 > "$sf_gd/cr-review-rounds/sf-br.round"
sf_out="$(sf_st)"
assert_has "$sf_out" "rc=0" "R.floor-delta: start succeeds (output: ${sf_out})"
assert_lacks "$sf_out" "no critic-reviewed head of the last counted round" "R.floor-delta: a floor-reviewed last head scopes a delta round"
assert_has "$(cat "$sf_gd/cr-review-rounds/sf-br.head.prev" 2>/dev/null)" "$sf_head" "R.floor-delta: start keeps the floor-reviewed old head in .head.prev"
printf '%s\n' 3 > "$sf_gd/cr-review-rounds/sf-br.round"
printf '%s\n' "$sf_head" > "$sf_gd/cr-review-rounds/sf-br.head"
rm -f "$sf_gd/cr-review-rounds/sf-br.head.prev"
cp "$sf_gd/cr-floor/$sf_head.json" "$tmp/sf-good2.json"
rm -f "$sf_gd/cr-floor/$sf_head.json"
sf_out="$(sf_st)"
assert_has "$sf_out" "no critic-reviewed head of the last counted round" "R.floor-delta: without the floor artifact the same head is refused"
cp "$tmp/sf-good2.json" "$sf_gd/cr-floor/$sf_head.json"
rm -f "$sf_gd/cr-review-rounds/sf-br.head.prev" "$sf_gd/cr-review-rounds/sf-br.delta"
printf '%s\n' 3 > "$sf_gd/cr-review-rounds/sf-br.round"
printf '%s\n' "$sf_head" > "$sf_gd/cr-review-rounds/sf-br.head"
sf_out="$(sf_st)"
assert_has "$sf_out" "rc=8" "R.floor-finding: after round 3 a fix-sized follow-up with no open finding is refused (output: ${sf_out})"
printf '{"kind":"finding","branch":"sf-br","head":"%s","model":"claude-floor","finding_id":"cf-1","severity":"imp","verdict":"","file":"f.txt"}\n' "$sf_head" >> "$sf_gd/cr-critic-scores.jsonl"
printf '%s\n' 3 > "$sf_gd/cr-review-rounds/sf-br.round"
printf '%s\n' "$sf_head" > "$sf_gd/cr-review-rounds/sf-br.head"
sf_out="$(sf_st)"
assert_has "$sf_out" "rc=0" "R.floor-finding: a declared-family floor finding on the touched file admits the fix after round 3 (output: ${sf_out})"
printf '%s\n' '{"policy":{}}' > "$sf_home/.himmel/config.json"
printf '%s\n' 3 > "$sf_gd/cr-review-rounds/sf-br.round"
printf '%s\n' "$sf_head" > "$sf_gd/cr-review-rounds/sf-br.head"
rm -f "$sf_gd/cr-review-rounds/sf-br.head.prev" "$sf_gd/cr-review-rounds/sf-br.delta"
sf_out="$(sf_st)"
assert_lacks "$sf_out" "rc=0" "R.floor-finding: with no declared family a floor finding is still not a critic finding (output: ${sf_out})"

git -C "$repo" checkout -q main 2>/dev/null
pb_row() { CR_LEDGER="$ledger" bash "$LA" finding --branch "$1" --head "$2" --model stub --id "$3" --severity "$4" --file f.txt --line 1 --verdict pushback --reason-code wrong --reason "scripts/cr/x.sh:42 already guards it" >/dev/null 2>&1 || fail "fixture pushback failed: $3"; }
pb_row rr-pb1 "$head_a" pb-crit crit
promote rr-pb1
assert_eq "$rc" "3" "G1a a Critical pushback on an earlier head keeps promote at exit 3"
assert_has "$out" "still-open pb-crit@" "G1a the disputed Critical is named still-open"
assert_has "$out" "pushback" "G1a the line says it awaits a judge ruling"
pb_row rr-pb2 "$head_b" pb-imp imp
promote rr-pb2
assert_eq "$rc" "4" "G1b an Important pushback at the review head refuses promote"
assert_has "$err" "pb-imp" "G1b the refusal names the disputed finding"
pb_row rr-pb3 "$head_a" pb-sug sug
promote rr-pb3
assert_eq "$rc" "0" "G1c a Suggestion pushback does not hold promote"
assert_has "$out" "skip-terminal pb-sug@" "G1c the Suggestion pushback is terminal"
pb_row rr-pb4 "$head_a" pb-ruled crit
CR_LEDGER="$ledger" bash "$LA" amend --branch rr-pb4 --head "$head_a" --id pb-ruled --set verdict=disproved --reason "judge upheld the pushback" >/dev/null 2>&1 || fail "fixture amend failed: pb-ruled"
promote rr-pb4
assert_eq "$rc" "0" "G1d a pushback the judge ruled (amended disproved) lets promote pass"

jn_root="$(cd "$HERE/../.." && pwd)"
jn_tmp="$tmp/rr-jn"
jn_repo="$jn_tmp/repo"
mkdir -p "$jn_repo" "$jn_tmp/disktmp" "$jn_tmp/bin" "$jn_tmp/home/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$jn_tmp/home/.config/himmel/go-hmac.key"
chmod 600 "$jn_tmp/home/.config/himmel/go-hmac.key"
(
    fixture_enter_git_init_dir "$jn_repo" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test; git config user.name t; git config commit.gpgsign false
    jn_url="$(git -C "$jn_root" remote get-url origin)" || exit 1
    git remote add origin "$jn_url"
    printf 'a\n' > a.txt; git add a.txt && git commit -qm base
    git update-ref refs/remotes/origin/main HEAD
    git checkout -qb feat/jn-demo
    printf 'b\n' >> a.txt; git commit -qam reviewed
    printf 'c\n' >> a.txt; git commit -qam judged
) || fail "JN fixture repo"
jn_old="$(git -C "$jn_repo" rev-parse feat/jn-demo~1)"
jn_head="$(git -C "$jn_repo" rev-parse feat/jn-demo)"
cat > "$jn_tmp/bin/gh" <<EOF
#!/usr/bin/env bash
if [ "\${1:-} \${2:-}" = "pr view" ]; then printf '{"headRefName":"feat/jn-demo"}\n'; exit 0; fi
exec "$tmp/thbin/gh" "\$@"
EOF
chmod +x "$jn_tmp/bin/gh"
mkdir -p "$jn_repo/.git/cr-review-rounds/feat"
printf '%s\n' 3 > "$jn_repo/.git/cr-review-rounds/feat/jn-demo.round"
printf '%s\n' "$jn_old" > "$jn_repo/.git/cr-review-rounds/feat/jn-demo.head"
printf '{"kind":"avail","branch":"feat/jn-demo","head":"%s","model":"stub","status":"ok"}\n' "$jn_old" > "$jn_repo/.git/cr-critic-scores.jsonl"
jn_case() { jn_ho="$jn_tmp/handover-$1"; jn_prs='[]'; mkdir -p "$jn_ho"; }
jn_env() {
    ( cd "$jn_repo" && env PATH="$jn_tmp/bin:$fixture_path" HOME="$jn_tmp/home" HANDOVER_DIR="$jn_ho" USER_SLUG=tuser \
        HIMMEL_TMP_ROOT="$jn_tmp/disktmp" HIMMEL_REPO="$jn_repo" CLAUDE_CODE_SESSION_ID=11111111-2222-3333-4444-555555555555 \
        CR_LEDGER="$jn_repo/.git/cr-critic-scores.jsonl" STUB_PRS="$jn_prs" STUB_THREADS="$(th_page "")" "$@" 2>&1 )
}
jn_ev_dir="$(HOME="$jn_tmp/home" HIMMEL_TMP_ROOT="$jn_tmp/disktmp" bash "$jn_root/scripts/judge-dir.sh" 11891)" || fail "JN judge dir"
jn_write() {
    local qid="$1" ans="$2" head="$3"; shift 3
    printf 'class: other\nclass-reason: fixture\n\nabout %s at %s; jnng is answered\n' "$ans" "$head" > "$jn_ev_dir/$qid-$ans.md"
    jn_out="$(jn_env bash "$jn_root/scripts/handover/write-verdict.sh" "$qid" "$ans" "$head" --evidence-file "$jn_ev_dir/$qid-$ans.md" --model claude-opus-5-6 --effort high "$@")"; jn_rc=$?
}
jn_go() { jn_out="$(jn_env bash "$jn_root/scripts/cr/review-round.sh" judge-go --branch feat/jn-demo --head "$jn_head")"; jn_rc=$?; }
jn_file() { find "$jn_ho" -path "*/verdicts/$1/$2.md" | head -n 1; }
jn_sha() { case "$1" in "$jn_ho"/*) ;; *) return 1 ;; esac; HOME="$jn_tmp/home" bash -c '. "$1"; go_record_sha256' _ "$jn_root/scripts/lib/go-gate.sh" < "$1"; }

jn_case a
jn_write jnng NO-GO "$jn_head" --branch feat/jn-demo --base main
assert_eq "$jn_rc" 0 "JN.a the branch NO-GO at the head is written (out: $jn_out)"
jn_go
assert_eq "$jn_rc" 8 "JN.a judge-go exits 8 on a branch NO-GO at the head (out: $jn_out)"
assert_has "$jn_out" "jnng/judge.md rules NO-GO for $jn_head" "JN.a the refusal names the NO-GO file"

jn_case b
jn_write jnng NO-GO "$jn_old" --branch feat/jn-demo --base main
assert_eq "$jn_rc" 0 "JN.b the branch NO-GO at another head is written (out: $jn_out)"
jn_write jngo GO "$jn_head" --branch feat/jn-demo --base main
assert_eq "$jn_rc" 0 "JN.b the branch GO at the head is written (out: $jn_out)"
jn_go
assert_eq "$jn_rc" 0 "JN.b control: a NO-GO for another head does not refuse judge-go (out: $jn_out)"

jn_case c
jn_write jnng NO-GO "$jn_head" --branch feat/jn-other --base main
assert_eq "$jn_rc" 0 "JN.c the NO-GO for another branch is written (out: $jn_out)"
jn_go
assert_eq "$jn_rc" 8 "JN.c a NO-GO for another branch at the same head also refuses judge-go (out: $jn_out)"
assert_has "$jn_out" "jnng/judge.md rules NO-GO for $jn_head" "JN.c the refusal names the other branch's NO-GO file"

jn_case d
jn_write jnng NO-GO "$jn_head" --branch feat/jn-demo --base main --cause defect
assert_eq "$jn_rc" 0 "JN.d the defect branch NO-GO is written (out: $jn_out)"
jn_prs='[{"number":900}]'
jn_pin="$(jn_sha "$(jn_file jnng judge)")"
assert_eq "${#jn_pin}" 64 "JN.d the branch NO-GO has a digest"
jn_write jngo GO "$jn_head" --pr 900 --branch feat/jn-demo --supersedes "jnng/judge:$jn_pin"
assert_eq "$jn_rc" 2 "JN.d a GO cannot supersede the branch record itself (out: $jn_out)"
assert_has "$jn_out" "is not a NO-GO of jnng for head $jn_head on PR 900" "JN.d the refusal says the branch record is not one of this PR"
jn_imp="$(jn_file jnng import-pr900-judge)"
assert_eq "${jn_imp##*/}" import-pr900-judge.md "JN.d the writer imported the branch NO-GO under the PR"
jn_pin="$(jn_sha "$jn_imp")"
assert_eq "${#jn_pin}" 64 "JN.d the imported NO-GO has a digest"
jn_write jngo GO "$jn_head" --pr 900 --branch feat/jn-demo --supersedes "jnng/import-pr900-judge:$jn_pin"
assert_eq "$jn_rc" 2 "JN.d a GO cannot supersede the imported defect NO-GO (out: $jn_out)"
assert_has "$jn_out" "has cause defect" "JN.d the writer's refusal names the cause"
jn_go
assert_eq "$jn_rc" 8 "JN.d judge-go still refuses after the refused supersede (out: $jn_out)"
assert_has "$jn_out" "rules NO-GO for $jn_head" "JN.d the refusal is the NO-GO one"

fi

if [ "$fails" -gt 0 ]; then
    printf 'FAIL test-review-round (%s failures)\n' "$fails" >&2
    exit 1
fi
printf 'PASS test-review-round\n'
