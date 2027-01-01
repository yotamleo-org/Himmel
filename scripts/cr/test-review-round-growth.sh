#!/usr/bin/env bash
# test-review-round-growth.sh: suite for review-round.sh's diff-growth breaker.
# selector: names review-round.sh cr-reset.sh grant-round.sh write-verdict.sh
# Platform guard: requires POSIX Bash 3.2+; on Windows, run under Git Bash.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HERE/../lib/fixture-tempdir.sh"
tmp="$(fixture_mktemp_dir)" || exit 1
# shellcheck source=../lib/himmel-tmp.sh
# shellcheck disable=SC1091
. "$HERE/../lib/himmel-tmp.sh"
jscratch="$(himmel_judge_scratch_root)" || exit 1
mkdir -p "$jscratch" && chmod 700 "$jscratch" || exit 1
jev="$(mktemp -d "$jscratch/review-round-growth.XXXXXX")" || exit 1
trap 'rm -rf "$tmp" "$jev"' EXIT
fails=0
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1" >&2; fails=$((fails + 1)); }
assert_eq() { if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (got '$1', want '$2')"; fi; }
assert_has() { case "$1" in *"$2"*) pass "$3" ;; *) fail "$3 (missing '$2'; got: $1)" ;; esac; }
assert_lacks() { case "$1" in *"$2"*) fail "$3 (unexpected '$2'; got: $1)" ;; *) pass "$3" ;; esac; }

export HIMMEL_VERDICT_MODEL=claude-opus-5-5 HIMMEL_VERDICT_EFFORT=high
export HIMMEL_CEILINGS_LEDGER="$tmp/no-ceilings-ledger.tsv"
unset FB_DELETE FB_SETNUM CLAUDECODE GH_TOKEN GITHUB_TOKEN CREDENTIALS_DIRECTORY
export HIMMEL_SECRETS_KEYRING=off

fx="$tmp/fx"
mkdir -p "$fx/scripts/cr" "$fx/scripts/guardrails" "$fx/scripts/lib" "$fx/scripts/handover/chief-kit"
for f in anchor-handoff.sh base-resolver.sh review-round.sh ledger-append.sh ledger-amend-auth.js \
         critic-pre-existing-tag.py; do
    cp "$HERE/$f" "$fx/scripts/cr/$f"
done
mkdir -p "$fx/scripts/handover" && cp "$HERE/../handover/known-findings.sh" "$HERE/../handover/known-findings.json" "$fx/scripts/handover/"
for f in station-id.cjs policy-home.cjs chokepoint-seam-guard.sh load-dotenv.sh shared-branch-lock.sh prim.sh go-gate.sh handover-path.sh user-slug.sh \
         forge.sh forge-github.sh forge-bitbucket.sh git-clean.sh gate-repo-resolver.sh outside-contributors.sh himmel-tmp.sh; do
    cp "$HERE/../lib/$f" "$fx/scripts/lib/$f"
done
cp "$HERE/../guardrails/lib.sh" "$fx/scripts/guardrails/lib.sh"
cp "$HERE/../chokepoints.json" "$fx/scripts/chokepoints.json"
cp "$HERE/../handover/write-verdict.sh" "$fx/scripts/handover/"
cp "$HERE/../handover/chief-kit/delta-class.sh" "$fx/scripts/handover/chief-kit/"
git -C "$fx" -c init.defaultBranch=main init -q --separate-git-dir="$tmp/fx.git"
RR="$fx/scripts/cr/review-round.sh"
LA="$fx/scripts/cr/ledger-append.sh"

vroot="$tmp/hroot"
mkdir -p "$vroot" "$tmp/home/.config/himmel"
printf '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n' > "$tmp/home/.config/himmel/go-hmac.key"
chmod 600 "$tmp/home/.config/himmel/go-hmac.key"
export HOME="$tmp/home" HANDOVER_DIR="$vroot" USER_SLUG=tuser

sb="$tmp/stub-bin"
mkdir -p "$sb"
RR_REAL_GH="$tmp/no-real-gh"
export RR_REAL_GH
cat > "$sb/gh" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = api ]; then
    case "${2:-}" in
        'repos/{owner}/{repo}') printf 'main\n'; exit 0 ;;
        'repos/{owner}/{repo}/compare/'*) printf 'ahead\n'; exit 0 ;;
    esac
fi
if [ "${1:-}" = api ] && [ "${2:-}" = --paginate ]; then
    exit 0
fi
if [ "${1:-}" = pr ] && [ "${2:-}" = list ] && [ "${3:-}" = --head ]; then
    for arg in "$@"; do [ "$arg" != number ] || { printf '1\n'; exit 0; }; done
fi
[ ! -x "$RR_REAL_GH" ] || exec "$RR_REAL_GH" "$@"
printf 'unexpected gh invocation: %s\n' "$*" >&2
exit 1
STUB
chmod +x "$sb/gh"

repo="$tmp/repo"
mkdir -p "$repo"
(
    fixture_enter_git_init_dir "$repo" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    printf 'base\n' > README
    git add README
    git commit -q -m base
) || { printf 'FAIL - fixture setup\n' >&2; exit 1; }
base="$(git -C "$repo" rev-parse HEAD)"
git_dir="$(cd "$repo" && cd "$(git rev-parse --git-common-dir)" && pwd)"
ledger="$git_dir/cr-critic-scores.jsonl"
: > "$ledger"

nlines() { awk -v n="$1" -v p="$2" 'BEGIN { for (i = 1; i <= n; i++) print p i }'; }
gbranch() {
    gb="feat/$1"
    git -C "$repo" checkout -q -b "$gb" "$base" || { fail "$1: fixture branch"; return 1; }
    mkdir -p "$repo/lib" "$repo/tests"
    nlines 100 a > "$repo/lib/a.sh"
    nlines 50 t > "$repo/tests/test-a.sh"
    git -C "$repo" add lib tests
    git -C "$repo" commit -q -m "$1 round 1"
    g_h1="$(git -C "$repo" rev-parse HEAD)"
}
gadd() {
    mkdir -p "$repo/$(dirname "$1")"
    nlines "$2" "$3" >> "$repo/$1"
    if ! git -C "$repo" add "$1" || ! git -C "$repo" commit -q -m "$3 +$2 in $1"; then
        echo "gadd: fixture commit failed for $1" >&2
        exit 2
    fi
    g_h="$(git -C "$repo" rev-parse HEAD)"
}
gstart() {
    git -C "$repo" checkout -q "$1"
    PATH="$sb:$PATH" bash "$RR" start --branch "$1" --head "$2" --base-sha "${3:-$base}" >"$tmp/gs.out" 2>"$tmp/gs.err"; gs_rc=$?
    gs_out="$(cat "$tmp/gs.out")"; gs_err="$(cat "$tmp/gs.err")"
}
gavail() { CR_LEDGER="$ledger" bash "$LA" avail --branch "$1" --head "$2" --model stub --status ok >/dev/null 2>&1 || fail "$1: avail fixture"; }
rdir="$git_dir/cr-review-rounds"
cd "$repo" || exit 1
sfile() { printf '%s/%s.%s' "$rdir" "$1" "$2"; }
sread() { if [ -f "$(sfile "$1" "$2")" ]; then cat "$(sfile "$1" "$2")"; else printf absent; fi; }
sstate() { printf '%s|%s|%s' "$(sread "$1" round)" "$(sread "$1" head)" "$(sread "$1" size0)"; }
spresent() { if [ -e "$(sfile "$1" "$2")" ]; then printf present; else printf absent; fi; }

gbranch g1
gstart "$gb" "$g_h1"
assert_eq "$gs_rc" 0 "G1 round-1 start exits 0 (err: $gs_err)"
assert_eq "$(sread "$gb" size0)" "100 $g_h1" "G1 round 1 writes .size0 = <S0> <head>"

gbranch g2
gstart "$gb" "$g_h1"; gavail "$gb" "$g_h1"
gadd lib/a.sh 90 b
gstart "$gb" "$g_h"
assert_eq "$gs_rc" 0 "G2 round 2 at 1.9x and +90 exits 0 (err: $gs_err)"
assert_eq "${gs_out%% *}" 2 "G2 it is round 2"
assert_eq "$(sread "$gb" size0)" "100 $g_h1" "G2 .size0 keeps the round-1 baseline"

gbranch g3
gstart "$gb" "$g_h1"; gavail "$gb" "$g_h1"
gadd lib/a.sh 220 b
g3_before="$(sstate "$gb")"
gstart "$gb" "$g_h"
assert_eq "$gs_rc" 8 "G3 round 2 at 3.2x and +220 exits 8"
assert_has "$gs_err" "SCOPE-GROWTH BREAKER" "G3 stderr names the breaker"
assert_eq "$(sstate "$gb")" "$g3_before" "G3 .round, .head and .size0 are unchanged"
assert_eq "$(spresent "$gb" start.bak)" absent "G3 no .start.bak is left"

gbranch g4
gstart "$gb" "$g_h1"; gavail "$gb" "$g_h1"
gadd tests/test-b.sh 500 c
gstart "$gb" "$g_h"
assert_eq "$gs_rc" 0 "G4 +500 lines under tests/ exits 0 (err: $gs_err)"
assert_eq "$(sread "$gb" size0)" "100 $g_h1" "G4 .size0 is unchanged"

gbranch g5
gstart "$gb" "$g_h1"; gavail "$gb" "$g_h1"
git -C "$repo" checkout -q -b base5 "$base"
nlines 1000 m > "$repo/main-only.sh"
git -C "$repo" add main-only.sh
git -C "$repo" commit -q -m "base gains 1000 lines"
g5_base="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" checkout -q "$gb"
git -C "$repo" merge -q --no-edit base5 >/dev/null 2>&1 || fail "G5 fixture merge"
gadd lib/a.sh 20 d
gstart "$gb" "$g_h" "$g5_base"
assert_eq "$gs_rc" 0 "G5 a base merged forward adds nothing to the size (err: $gs_err)"
assert_eq "$(sread "$gb" size0)" "100 $g_h1" "G5 .size0 is unchanged"

gbranch g6
gstart "$gb" "$g_h1"
assert_eq "$(spresent "$gb" size0)" present "G6 .size0 is present after start"
PATH="$sb:$PATH" bash "$RR" abort --branch "$gb" --head "$g_h1" >/dev/null 2>&1
assert_eq "$(spresent "$gb" size0)" absent "G6 .size0 is absent after abort"

cat > "$sb/reset-gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' '{"headRefName":"feat/g7","isCrossRepository":false,"state":"OPEN"}'
STUB
chmod +x "$sb/reset-gh"
gbranch g7
gstart "$gb" "$g_h1"; gavail "$gb" "$g_h1"
gadd lib/a.sh 220 b
g7_h="$g_h"
gstart "$gb" "$g7_h"
assert_eq "$gs_rc" 8 "G7 the breaker trips first"
g7_reset="$(env -u CLAUDECODE CR_RESET_PRIMARY="$repo" CR_RESET_GH="$sb/reset-gh" \
    CR_RESET_LOCK_LIB="$HERE/../lib/shared-branch-lock.sh" bash "$HERE/cr-reset.sh" 7 2>&1)"; g7_rc=$?
assert_eq "$g7_rc" 0 "G7 cr-reset exits 0 ($g7_reset)"
gstart "$gb" "$g7_h"
assert_eq "$gs_rc" 0 "G7 a start after the reset exits 0 (err: $gs_err)"
assert_eq "${gs_out%% *}" 1 "G7 it is round 1"
assert_eq "$(sread "$gb" size0)" "320 $g7_h" "G7 .size0 is re-armed at the new size"
g7_bak="$(find "$rdir/feat" -name 'g7.size0.bak-*' 2>/dev/null | head -n 1)"
assert_eq "$([ -n "$g7_bak" ] && echo found || echo missing)" found "G7 cr-reset moved the old .size0 aside"

gbranch g8
gstart "$gb" "$g_h1"; gavail "$gb" "$g_h1"
rm -f "$(sfile "$gb" size0)"
gadd lib/a.sh 800 b
gstart "$gb" "$g_h"
assert_eq "$gs_rc" 0 "G8 a branch with no .size0 is not tripped (err: $gs_err)"
assert_eq "$(sread "$gb" size0)" "900 $g_h" "G8 .size0 is seeded at the current size"
assert_has "$gs_err" "seeded at 900" "G8 stderr says it seeded"

gbranch g9
git -C "$repo" checkout -q "$gb"
printf 'a\0b\0c\0' > "$repo/lib/blob.bin"
git -C "$repo" add lib/blob.bin
git -C "$repo" commit -q -m "g9 binary"
g9_h="$(git -C "$repo" rev-parse HEAD)"
gstart "$gb" "$g9_h"
assert_eq "$gs_rc" 0 "G9 a head with a binary file exits 0 (err: $gs_err)"
assert_eq "$(sread "$gb" size0)" "100 $g9_h" "G9 the binary counts 0"

git -C "$repo" checkout -q main
PATH="$sb:$PATH" bash "$RR" start --pr 77 --head "$base" >/dev/null 2>"$tmp/g10.err"; g10_rc=$?
g10_err="$(cat "$tmp/g10.err")"
case "$g10_err" in *"not authorized for a no-checkout review"*) g10_path=pr-auth ;; *) g10_path="other: $g10_err" ;; esac
assert_eq "$g10_path" pr-auth "G10 start --pr stops at the PR authorization refusal, before any sizing"
assert_eq "$g10_rc" 5 "G10 start --pr exits 5"
assert_eq "$([ -e "$rdir/outside-77.size0" ] && echo present || echo absent)" absent "G10 start --pr writes no .size0 (rc $g10_rc)"

gbranch g14
mkdir -p "$rdir/$gb.size0"
gstart "$gb" "$g_h1"
assert_eq "$gs_rc" 5 "G14 a round-1 start over a directory at .size0 exits 5 (err: $gs_err)"
rmdir "$rdir/$gb.size0"

gbranch g11
gstart "$gb" "$g_h1"; gavail "$gb" "$g_h1"
gadd lib/fixtures/data.txt 300 f
gadd lib/testdata/data.txt 300 g
gstart "$gb" "$g_h"
assert_eq "$gs_rc" 0 "G11 +600 lines under fixtures/ and testdata/ exits 0 (err: $gs_err)"
assert_eq "$(sread "$gb" size0)" "100 $g_h1" "G11 .size0 is unchanged"

gbranch g15
gstart "$gb" "$g_h1"; gavail "$gb" "$g_h1"
gadd 'tests/q"uote.sh' 300 q
gadd 'tests/ünï.sh' 300 u
gadd 'x
/tests/new.sh' 300 n
gstart "$gb" "$g_h"
assert_eq "$gs_rc" 0 "G15 +900 lines in test paths with a quote, non-ASCII bytes and a newline exits 0 (err: $gs_err)"

gbranch g16
gstart "$gb" "$g_h1"; gavail "$gb" "$g_h1"
gadd scripts/evidence/drivers/himmel/1.sh 300 p
gstart "$gb" "$g_h"
assert_eq "$gs_rc" 0 "G16 +300 lines of proof script alone exits 0 (err: $gs_err)"
assert_eq "$(sread "$gb" size0)" "100 $g_h1" "G16 .size0 is unchanged"
assert_has "$(git -C "$repo" diff --name-only "${gs_out##* }" "$g_h")" scripts/evidence/drivers/himmel/1.sh "G16 the proof script stays in the diff the reviewers read"

gbranch g17
gstart "$gb" "$g_h1"; gavail "$gb" "$g_h1"
gadd scripts/evidence/drivers/himmel/1.sh 300 p
gadd scripts/evidence/lib.sh 220 b
gstart "$gb" "$g_h"
assert_eq "$gs_rc" 8 "G17 a program file beside the proof-script folder still counts"
assert_has "$gs_err" "SCOPE-GROWTH BREAKER" "G17 stderr names the breaker"

gbranch g12
gstart "$gb" "$g_h1"; gavail "$gb" "$g_h1"
gadd lib/a.sh 800 b
printf 'rebase %s q/r\n' "$g_h" > "$(sfile "$gb" size0)"
gstart "$gb" "$g_h"
assert_eq "$gs_rc" 0 "G12 a start at the re-baselined head exits 0 (err: $gs_err)"
assert_eq "$(sread "$gb" size0)" "900 $g_h" "G12 .size0 is re-armed at the new size"

gbranch g13
gstart "$gb" "$g_h1"; gavail "$gb" "$g_h1"
gadd lib/a.sh 800 b
g13_rb="$g_h"
printf 'rebase %s q/r\n' "$g13_rb" > "$(sfile "$gb" size0)"
gadd lib/a.sh 1 c
gstart "$gb" "$g_h"
assert_eq "$gs_rc" 8 "G13 a start at another head than the granted one exits 8"
assert_has "$gs_err" "granted for" "G13 stderr says the re-baseline was granted for another head"

sbranch() {
    gb="feat/$1"
    git -C "$repo" checkout -q -b "$gb" "$base" || { fail "$1: fixture branch"; return 1; }
    mkdir -p "$repo/lib"
    nlines "$2" a > "$repo/lib/a.sh"
    git -C "$repo" add lib
    git -C "$repo" commit -q -m "$1 round 1"
    g_h1="$(git -C "$repo" rev-parse HEAD)"
}
gtrip() {
    sbranch "$1" "$2" || return 1
    gstart "$gb" "$g_h1"; gavail "$gb" "$g_h1"
    gadd lib/a.sh "$(($3 - $2))" b
    gstart "$gb" "$g_h"
}
rows_for() { grep -c "\"kind\":\"loop-stop\".*\"branch\":\"$1\"" "$ledger"; }

gtrip g6782 18 208
assert_eq "$gs_rc" 8 "G6782 18 then 208 lines exits 8 (err: $gs_err)"
assert_has "$gs_err" "SCOPE-GROWTH BREAKER" "G6782 stderr names the breaker"
assert_eq "$(rows_for "$gb")" 1 "GLOG one loop-stop row"
assert_eq "$(jq -r --arg b "$gb" 'select(.kind=="loop-stop" and .branch==$b) | "\(.stop) \(.size0) \(.size)"' "$ledger")" "growth 18 208" "GLOG the row carries stop, size0 and size"

gtrip gnorm 682 763
assert_eq "$gs_rc" 0 "GNORM 682 then 763 lines exits 0 (err: $gs_err)"
assert_eq "$(rows_for "$gb")" 0 "GNORM writes no loop-stop row"

gtrip gedge 200 300
assert_eq "$gs_rc" 8 "GEDGE 200 then 300 lines trips (err: $gs_err)"
gtrip gunder 200 299
assert_eq "$gs_rc" 0 "GEDGE 200 then 299 lines does not trip (err: $gs_err)"

sbranch glogfail 18
gstart "$gb" "$g_h1"; gavail "$gb" "$g_h1"
gadd lib/a.sh 190 b
chmod 400 "$ledger"
gstart "$gb" "$g_h"
chmod 600 "$ledger"
assert_eq "$gs_rc" 8 "GLOGFAIL a read-only ledger still exits 8 (err: $gs_err)"
assert_has "$gs_err" "NOTE: loop-stop row not recorded" "GLOGFAIL prints the NOTE"
assert_eq "$(rows_for "$gb")" 0 "GLOGFAIL the row is absent"

gtrip grebase 18 208
assert_eq "$gs_rc" 8 "GREBASE the breaker trips first"
printf 'rebase %s q/r\n' "$g_h" > "$(sfile "$gb" size0)"
gstart "$gb" "$g_h"
assert_eq "$gs_rc" 0 "GREBASE the --rebaseline row re-arms (err: $gs_err)"
assert_eq "$(sread "$gb" size0)" "208 $g_h" "GREBASE .size0 is the new size"

zeros=0000000000000000000000000000000000000000
r6_record() {
    printf 'class: option-parsing\n\nruling %s\n' "$1" > "$jev/r6-evidence.md"
    (cd "$repo" && env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID=judge-sess-r6 \
        bash "$fx/scripts/handover/write-verdict.sh" "$1" "$2" "$r6_h" --pr 1 --evidence-file "$jev/r6-evidence.md" \
        >/dev/null 2>"$tmp/r6-$1.err") || fail "R6 judge writes $1 $2 ($(cat "$tmp/r6-$1.err"))"
}
r6_flow() {
    gbranch "$1"
    r6_b="$gb"
    gstart "$r6_b" "$g_h1"; gavail "$r6_b" "$g_h1"
    gadd lib/a.sh 10 b
    gstart "$r6_b" "$g_h"; gavail "$r6_b" "$g_h"
    gadd lib/a.sh 290 c
    r6_h="$g_h"
    r6_record rbq GO
    case "$2" in
        zero) printf '%s %s rbq/judge\n' "$zeros" "$r6_h" >> "$(sfile "$r6_b" verdicts)" ;;
        same) printf '%s %s rbq/judge\n' "$r6_h" "$r6_h" >> "$(sfile "$r6_b" verdicts)" ;;
    esac
    printf 'rebase %s rbq/judge\n' "$r6_h" > "$(sfile "$r6_b" size0)"
    gstart "$r6_b" "$r6_h"
    r6_round_rc="$gs_rc"; r6_round_err="$gs_err"
    r6_size0="$(sread "$r6_b" size0)"
    gavail "$r6_b" "$r6_h"
    r6_record nogo1 NO-GO
    gadd lib/a.sh 30 d
    gstart "$r6_b" "$g_h"
}
r6_flow r6 zero
assert_eq "$r6_round_rc" 0 "R6 the counted round at the re-baselined head exits 0 (err: $r6_round_err)"
assert_eq "$r6_size0" "400 $r6_h" "R6 that round re-arms .size0 at the new size"
assert_eq "$gs_rc" 0 "R6 a work increment after a judge NO-GO for the head exits 0 (err: $gs_err)"
assert_has "$(sread "$r6_b" delta)" "verdict:nogo1" "R6 the delta trigger is the NO-GO record"
assert_lacks "$gs_err" "invalid consumed verdict history" "R6 the history reader does not throw on the re-baseline line"
r6_flow r6c same
assert_eq "$gs_rc" 8 "R6 control: a <h> <h> consumption line uses up the head's NO-GO unlock (rc 8)"

if [ "$fails" -eq 0 ]; then
    printf 'all passed\n'
    exit 0
fi
printf '%s failure(s)\n' "$fails" >&2
exit 1
