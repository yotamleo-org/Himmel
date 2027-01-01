#!/usr/bin/env bash
# Promise: a capped branch's delta round is refused with no grant, runs with one signed chief grant (which writes no verdict), and never on a worker-written, forged, other-head or already-used grant.
# selector: names review-round.sh grant-delta.sh
# Scratch repo and scratch handover root only; the gh call is a shim; no network.
set -uo pipefail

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

export HIMMEL_CEILINGS_LEDGER="$tmp/no-ceilings-ledger.tsv"
unset FB_DELETE FB_SETNUM CLAUDECODE GH_TOKEN GITHUB_TOKEN CREDENTIALS_DIRECTORY \
    HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_SIGNER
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
cp "$HERE/../handover/chief-kit/grant-delta.sh" "$fx/scripts/handover/chief-kit/"
git -C "$fx" -c init.defaultBranch=main init -q --separate-git-dir="$tmp/fx.git"
RR="$fx/scripts/cr/review-round.sh"
LA="$fx/scripts/cr/ledger-append.sh"
GD="$fx/scripts/handover/chief-kit/grant-delta.sh"

hdir="$tmp/hroot"
mkdir -p "$hdir" "$tmp/home/.config/himmel"
printf '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n' > "$tmp/home/.config/himmel/go-hmac.key"
chmod 600 "$tmp/home/.config/himmel/go-hmac.key"
export HOME="$tmp/home" HANDOVER_DIR="$hdir" USER_SLUG=tuser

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
cat > "$sb/grant-gh" <<'STUB'
#!/usr/bin/env bash
printf '{"headRefName":"%s","headRefOid":"%s","isCrossRepository":false,"state":"OPEN"}\n' "$GG_BRANCH" "$GG_HEAD"
STUB
chmod +x "$sb/grant-gh"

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
rdir="$git_dir/cr-review-rounds"
cd "$repo" || exit 1

nlines() { awk -v n="$1" -v p="$2" 'BEGIN { for (i = 1; i <= n; i++) print p i }'; }
gadd() {
    mkdir -p "$repo/$(dirname "$1")"
    nlines "$2" "$3" >> "$repo/$1"
    { git -C "$repo" add "$1" && git -C "$repo" commit -q -m "$3 +$2 in $1"; } || { echo "gadd: fixture commit failed" >&2; exit 2; }
    g_h="$(git -C "$repo" rev-parse HEAD)"
}
gstart() {
    git -C "$repo" checkout -q "$1"
    PATH="$sb:$PATH" bash "$RR" start --branch "$1" --head "$2" --base-sha "$base" >"$tmp/gs.out" 2>"$tmp/gs.err"; gs_rc=$?
    gs_err="$(cat "$tmp/gs.err")"
}
gavail() { CR_LEDGER="$ledger" bash "$LA" avail --branch "$1" --head "$2" --model stub --status ok >/dev/null 2>&1 || fail "$1: avail fixture"; }
sread() { if [ -f "$rdir/$1.$2" ]; then cat "$rdir/$1.$2"; else printf absent; fi; }
capped() {
    gc="feat/$1"
    git -C "$repo" checkout -q -b "$gc" "$base" || { fail "$1: fixture branch"; return 1; }
    mkdir -p "$repo/lib"
    nlines 100 a > "$repo/lib/a.sh"
    git -C "$repo" add lib && git -C "$repo" commit -q -m "$1 round 1"
    gc_h1="$(git -C "$repo" rev-parse HEAD)"
    gstart "$gc" "$gc_h1"; gavail "$gc" "$gc_h1"
    gadd lib/a.sh 10 b; gc_h2="$g_h"
    gstart "$gc" "$gc_h2"; gavail "$gc" "$gc_h2"
    gadd lib/a.sh 20 c; gc_h3="$g_h"
    gstart "$gc" "$gc_h3"; gavail "$gc" "$gc_h3"
    gadd lib/a.sh 30 d; gc_h4="$g_h"
    [ "$(sread "$gc" round)" = 3 ] || fail "$1: fixture did not reach the cap (round $(sread "$gc" round))"
}
grant() {
    (
        cd "$fx" || exit 1
        env CLAUDE_CODE_SESSION_ID=chief-sess-1 GRANT_DELTA_GH="$sb/grant-gh" GRANT_DELTA_PRIMARY="$repo" \
            GG_BRANCH="$gc" GG_HEAD="${GG_HEAD_OVERRIDE:-$gc_h4}" "$@" 2>&1
    )
}
grants_dir() { find "$hdir" -type d -name round-grants 2>/dev/null | head -n 1; }
verdict_files() { find "$hdir" -path '*/verdicts/*' -type f 2>/dev/null | wc -l | tr -d ' '; }

capped t1

gstart "$gc" "$gc_h4"
assert_eq "$gs_rc" 8 "RED: a capped delta round with no grant is refused (rc 8)"
assert_has "$gs_err" "new product work after three rounds" "RED: the refusal is the new-work line"
assert_has "$gs_err" "grant-delta.sh" "the refusal names the grant verb"
assert_eq "$(sread "$gc" delta)" absent "RED: no .delta is written"

w_out="$(grant HIMMEL_CONSOLE_LEG=1 bash "$GD" 77 "$gc_h3" "$gc_h4" --reason "worker buys a round")"; w_rc=$?
assert_eq "$w_rc" 3 "NEG: a worker session (HIMMEL_CONSOLE_LEG) is refused the grant verb (rc 3)"
assert_has "$w_out" "worker" "NEG: the worker refusal says why"
assert_eq "$(grants_dir)" "" "NEG: the refused worker wrote no grant directory"
_="$(grant HIMMEL_CONSOLE_RELAY=1 bash "$GD" 77 "$gc_h3" "$gc_h4" --reason "relay buys a round")"; r_rc=$?
assert_eq "$r_rc" 3 "NEG: a chief relay is refused the grant verb (rc 3)"
_="$(grant HIMMEL_CONSOLE_JUDGE=1 bash "$GD" 77 "$gc_h3" "$gc_h4" --reason "judge buys a round")"; j_rc=$?
assert_eq "$j_rc" 3 "NEG: a judge session is refused the grant verb (rc 3)"
gstart "$gc" "$gc_h4"
assert_eq "$gs_rc" 8 "NEG: after the refused worker grants the delta round is still refused"

_="$(GG_HEAD_OVERRIDE="$gc_h2" grant bash "$GD" 77 "$gc_h3" "$gc_h4" --reason "stale head")"; o_rc=$?
assert_eq "$o_rc" 15 "a grant when the live PR head is neither <from> nor <to> is refused (rc 15)"
_="$(GG_HEAD_OVERRIDE="$gc_h3" grant bash "$GD" 77 "$gc_h3" "$gc_h2" --reason "older to")"; o_rc=$?
assert_eq "$o_rc" 15 "live head <from> with a <to> that does not descend from it is refused (rc 15)"
_="$(GG_HEAD_OVERRIDE="$gc_h3" grant bash "$GD" 77 "$gc_h3" 0123456789abcdef0123456789abcdef01234567 --reason "no such to")"; o_rc=$?
assert_eq "$o_rc" 15 "live head <from> with a <to> missing from local git is refused (rc 15)"
_="$(grant bash "$GD" 77 "$gc_h3" "$gc_h4")"; b_rc=$?
assert_eq "$b_rc" 1 "a grant with no --reason is refused (rc 1)"
_="$(grant bash "$GD" 77 "$gc_h3" "$gc_h4" --reason $'two\nlines')"; m_rc=$?
assert_eq "$m_rc" 1 "a multi-line --reason is refused (rc 1)"
_="$(grant bash "$GD" 77 "$gc_h3" "$gc_h4" --reason $'trailing newline\n')"; m_rc=$?
assert_eq "$m_rc" 1 "a --reason ending in a newline is refused (rc 1)"
assert_eq "$(grants_dir)" "" "the refused reasons wrote no grant directory"

g_out="$(grant bash "$GD" 77 "$gc_h3" "$gc_h4" --reason "tests failed on a flake, rerun worth one round")"; g_rc=$?
assert_eq "$g_rc" 0 "GREEN setup: the chief verb writes the grant (rc 0: $g_out)"
g_file="$(printf '%s\n' "$g_out" | tail -n 1)"
if [ -f "$g_file" ]; then pass "the grant record is on disk"; else fail "the grant record is on disk ($g_file)"; fi
assert_has "$(cat "$g_file")" "# ROUND-GRANT pr77-" "the record is a ROUND-GRANT"
assert_has "$(cat "$g_file")" "writer-session: chief-sess-1" "the record names the chief session"
assert_has "$(cat "$g_file")" "reason: tests failed on a flake" "the record carries the reason"
assert_has "$(cat "$g_file")" "branch: $gc" "the record names the branch"
assert_eq "$(verdict_files)" 0 "the grant writes no verdict file"
cp "$g_file" "$tmp/grant.good"
sed -E 's/^reason: .*/reason: edited after signing/' "$tmp/grant.good" > "$g_file"
gstart "$gc" "$gc_h4"
assert_eq "$gs_rc" 8 "NEG: a grant edited after signing is refused (rc 8)"
assert_has "$gs_err" "bad signature" "NEG: the refusal names the bad signature"
cp "$tmp/grant.good" "$g_file"

_="$(grant bash "$GD" 77 "$gc_h3" "$gc_h4" --reason "again")"; d_rc=$?
assert_eq "$d_rc" 17 "a second grant for the same pair is refused (rc 17)"

gstart "$gc" "$gc_h4"
assert_eq "$gs_rc" 0 "GREEN: the delta round runs with a matching chief grant (err: $gs_err)"
assert_has "$(sread "$gc" delta)" "grant:pr77-" "GREEN: the delta trigger is the grant"
assert_has "$(sread "$gc" verdicts)" "round-grant/pr77-" "GREEN: the grant is recorded as consumed"
assert_eq "$(verdict_files)" 0 "GREEN: still no verdict file anywhere"
assert_eq "$(sread "$gc" round)" 4 "GREEN: the granted round is counted as the one delta round (round 4)"
gavail "$gc" "$gc_h4"

gadd lib/a.sh 30 e; gc_h5="$g_h"
gstart "$gc" "$gc_h5"
assert_eq "$gs_rc" 8 "a used grant buys no second round (rc 8)"

t1_h4="$gc_h4"

capped t3
_="$(GG_HEAD_OVERRIDE="$gc_h3" grant bash "$GD" 79 "$gc_h3" "$t1_h4" --reason "other branch")"; u_rc=$?
assert_eq "$u_rc" 15 "live head <from> with a <to> on a divergent branch that does not descend from <from> is refused (rc 15)"
git -C "$repo" tag -a --no-sign -m t3 t3-tag "$gc_h4" || fail "t3: fixture tag"
t3_tag="$(git -C "$repo" rev-parse t3-tag)" || fail "t3: fixture tag id"
_="$(GG_HEAD_OVERRIDE="$gc_h3" grant bash "$GD" 79 "$gc_h3" "$t3_tag" --reason "tag object")"; u_rc=$?
assert_eq "$u_rc" 15 "live head <from> with a <to> that is an annotated tag object, not a commit, is refused (rc 15)"
p_out="$(GG_HEAD_OVERRIDE="$gc_h3" grant bash "$GD" 79 "$gc_h3" "$gc_h4" --reason "grant before the push")"; p_rc=$?
assert_eq "$p_rc" 0 "GREEN: live head <from> with an unpushed local descendant <to> writes the grant (rc 0: $p_out)"
p_file="$(printf '%s\n' "$p_out" | tail -n 1)"
assert_has "$(cat "$p_file" 2>/dev/null)" "to: $gc_h4" "GREEN: the pre-push grant names the unpushed <to>"
gstart "$gc" "$gc_h4"
assert_eq "$gs_rc" 0 "GREEN: the delta round runs on the pre-push grant (err: $gs_err)"
assert_has "$(sread "$gc" delta)" "grant:pr79-" "GREEN: the pre-push grant is the delta trigger"

capped t2
_="$(grant bash "$GD" 78 "$gc_h2" "$gc_h4" --reason "wrong from head")"; x_rc=$?
assert_eq "$x_rc" 0 "a grant naming another from-head is still written (rc 0)"
gstart "$gc" "$gc_h4"
assert_eq "$gs_rc" 8 "a grant for another from..to pair does not unlock the delta (rc 8)"

if [ "$fails" -eq 0 ]; then
    printf 'all passed\n'
    exit 0
fi
printf '%s failure(s)\n' "$fails" >&2
exit 1
