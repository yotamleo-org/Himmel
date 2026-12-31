#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HERE/../lib/fixture-tempdir.sh"
tmp="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$tmp"' EXIT
unset CR_PROFILE CRITIC_PANEL_TIERS CRITIC_LEDGER_APPEND CR_LEDGER CRITIC_FIRST_PASS CRITICS_JSON \
    CR_TRIVIALITY_OVERRIDE CR_BASE_BRANCH HIMMEL_SESSION_LANE 2>/dev/null || true
fails=0
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1" >&2; fails=$((fails + 1)); }
eq() { if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (got '$1', want '$2')"; fi; }
has() { case "$1" in *"$2"*) pass "$3" ;; *) fail "$3 (missing '$2'; got: $1)" ;; esac; }
lacks() { case "$1" in *"$2"*) fail "$3 (unexpected '$2'; got: $1)" ;; *) pass "$3" ;; esac; }

A="$tmp/anchor"
mkdir -p "$A/scripts"
for d in cr lib guardrails ledger; do cp -R "$HERE/../$d" "$A/scripts/$d"; done
rm -f "$A/scripts/lib/gh-read.sh"
mv "$A/scripts/cr/critic-panel.sh" "$A/scripts/cr/critic-panel.real.sh"
cat > "$A/scripts/cr/critic-panel.sh" <<'WRAP'
#!/usr/bin/env bash
here="$(cd "$(dirname "$0")" && pwd)"
case " $* " in *" refs/himmel/outside/0..0 "*) exec bash "$here/critic-panel.real.sh" "$@" ;; esac
if [ -n "${PANEL_ONCE:-}" ] && [ -f "$PANEL_ONCE" ]; then
    bash "$PANEL_ONCE" || exit 99
    rm -f "$PANEL_ONCE"
fi
if [ -n "${PANEL_NOROW:-}" ]; then
    [ -e "$PANEL_NOROW" ] || { : > "$PANEL_NOROW"; cat >/dev/null; exit 1; }
    bash "$PANEL_NOROW_MOVE" || exit 99
fi
case "${PANEL_FORCE:-}" in
    7) cat >/dev/null; echo "critic-panel.sh: REFUSING (forced abort of the fixture)" >&2; exit 7 ;;
    record7)
        cat >/dev/null
        printf '{"kind":"avail","branch":"%s","head":"%s","model":"stub-model","status":"ok"}\n' \
            "$PANEL_ROW_BRANCH" "$PANEL_ROW_HEAD" >> "$PANEL_ROW_LEDGER"
        echo "critic-panel.sh: REFUSING (forced abort after a recorded row)" >&2; exit 7 ;;
esac
exec bash "$here/critic-panel.real.sh" "$@"
WRAP
chmod +x "$A/scripts/cr/critic-panel.sh"
(
    cd "$A" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    git add -A
    git commit -q -m anchor
) || { echo "FAIL: fixture anchor checkout setup" >&2; exit 1; }

CRIT="$tmp/stub-critic.sh"
cat > "$CRIT" <<'EOS'
#!/usr/bin/env bash
if [ -n "${CRIT_FAIL_ONCE:-}" ] && [ ! -e "$CRIT_FAIL_ONCE" ]; then
    : > "$CRIT_FAIL_ONCE"
    cat > /dev/null
    [ -z "${CRIT_ON_FAIL:-}" ] || bash "$CRIT_ON_FAIL" || exit 99
    exit 1
fi
if [ -n "${PIN_DIFF_DUMP:-}" ]; then cat > "$PIN_DIFF_DUMP"; else cat > /dev/null; fi
printf '# pin First-Pass Review\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n'
EOS
chmod +x "$CRIT"
printf '{"panel":[{"slug":"pin","model":"pin-model","provider":"nvidia","tier":"free"}]}\n' > "$tmp/critics.json"

mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = pr ] && [ "${2:-}" = view ]; then
    printf '{"author":{"login":"Goomal","id":"U_goomal"},"headRefName":"feat/outside-thing","headRefOid":"%s","baseRefName":"main","state":"OPEN"}' "$STUB_OID" \
        | { _q=""; for _a in "$@"; do [ "${_prev:-}" = "--jq" ] && _q="$_a"; _prev="$_a"; done; if [ -n "$_q" ]; then jq -r "$_q"; else cat; fi; }
    exit 0
fi
if [ "${1:-}" = api ]; then
    case "${2:-}" in
        repos/*/compare/*)
            if [ "${2##*...}" = main ]; then printf 'ahead\n'; else printf 'identical\n'; fi
            exit 0 ;;
        'repos/{owner}/{repo}') printf 'main\n'; exit 0 ;;
    esac
fi
printf 'unexpected gh invocation\n' >&2
exit 1
STUB
chmod +x "$tmp/bin/gh"

mkdir -p "$tmp/rtkbin"
cat > "$tmp/rtkbin/rtk" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = proxy ] || exit 1
shift
exec "$@"
STUB
chmod +x "$tmp/rtkbin/rtk"

O="$tmp/origin.git"; W="$tmp/work"; P="$tmp/primary"
git init -q --bare -b main "$O"
mkdir -p "$W"
(
    fixture_enter_git_init_dir "$W" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    echo base > f.txt
    git add f.txt
    git commit -q -m base
    git remote add origin "$O"
    git push -q origin main
    git checkout -q -b prside
    echo change >> f.txt
    git commit -q -am pr-change
    git push -q origin HEAD:refs/pull/7/head
    git checkout -q main
    echo ahead > ahead.txt
    git add ahead.txt
    git commit -q -m main-moves-on
    git push -q origin main
) || { echo "FAIL: fixture setup" >&2; exit 1; }
MB="$(git -C "$W" rev-parse prside~1)"
H="$(git -C "$W" rev-parse prside)"
TIP="$(git -C "$W" rev-parse main)"
git clone -q "$O" "$P"
git -C "$P" config user.email t@t.test
git -C "$P" config user.name tester
git -C "$P" config commit.gpgsign false
git -C "$P" fetch -q origin "+refs/pull/7/head:refs/himmel/outside/7"
eq "$(git -C "$P" rev-parse origin/main)" "$TIP" "fixture: origin/main is one commit ahead of the PR's merge base"
eq "$(git -C "$P" merge-base origin/main refs/himmel/outside/7)" "$MB" "fixture: the PR's merge base is the older commit"

HOMEDIR="$tmp/home"; mkdir -p "$HOMEDIR/.himmel"
export HOME="$HOMEDIR" HIMMEL_POLICY_FOLLOWS_HOME=1
printf '[{"login":"Goomal","id":"U_goomal"}]\n' > "$HOMEDIR/.himmel/outside-contributors.json"
GCD="$P/.git"
ROUNDS="$GCD/cr-review-rounds"
LEDGER="$GCD/cr-critic-scores.jsonl"
reset() { rm -rf "$ROUNDS" "$LEDGER" "$tmp/diff-dump"; }
preflight() {
    (cd "$P" && CR_LEDGER="$LEDGER" bash "$A/scripts/cr/ledger-append.sh" preflight --branch feat/outside-thing --head "$H" --duration-secs 1 >/dev/null) \
        || fail "fixture: could not record the preflight row"
}
pfp() {
    out="$(cd "$P" && HIMMEL_REPO="$A" HOME="$HOMEDIR" PATH="$tmp/bin:$PATH" STUB_OID="$H" CR_PROFILE=free \
        CRITICS_JSON="$tmp/critics.json" CRITIC_FIRST_PASS="$CRIT" PIN_DIFF_DUMP="$tmp/diff-dump" \
        PANEL_ROW_BRANCH=feat/outside-thing PANEL_ROW_HEAD="$H" PANEL_ROW_LEDGER="$LEDGER" \
        bash "$A/scripts/cr/panel-first-pass.sh" --pr 7 --head "$H" --branch feat/outside-thing 2>"$tmp/err")"; rc=$?
    err="$(cat "$tmp/err")"
}
round_of() { cat "$ROUNDS/outside-7.round" 2>/dev/null || echo none; }
rr() {
    rerr="$(cd "$P" && HIMMEL_REPO="$A" HOME="$HOMEDIR" PATH="$tmp/bin:$PATH" STUB_OID="$H" CR_LEDGER="$LEDGER" \
        bash "$A/scripts/cr/review-round.sh" "$@" 2>&1 >"$tmp/rr-out")"; rrc=$?
    rout="$(cat "$tmp/rr-out")"
}

reset; preflight
pfp
eq "$rc" "0" "a: panel-first-pass --pr over a PR cut before origin/main's tip exits 0, not 7"
lacks "$err" "the base branch moved" "a: no moved-base refusal"
has "$out" "captured diff base: main ($MB)" "a: the diff base is the PR's merge base"
eq "$(cat "$tmp/diff-dump" 2>/dev/null)" "$(git -C "$P" diff "$MB...$H")" "a: the critic read the diff merge-base...head"
eq "$(round_of)" "1" "a: a reviewed run spends round 1"

reset
PIN_ERR="$(cd "$P" && CRITICS_JSON="$tmp/critics.json" CRITIC_FIRST_PASS="$CRIT" CR_LEDGER="$LEDGER" CRITIC_LEDGER_APPEND="$A/scripts/cr/ledger-append.sh" \
    bash -c 'git diff "$1...$2" | bash "$3" --head "$2" --branch feat/outside-thing --pin-ref refs/himmel/outside/7 --base main --base-sha "$4"' _ "$MB" "$H" "$A/scripts/cr/critic-panel.real.sh" "$TIP" 2>&1 >/dev/null)"; pin_rc=$?
eq "$pin_rc" "7" "a: a --pin-ref run pinned to a base that is not the merge base is refused (exit 7)"
has "$PIN_ERR" "the base branch moved" "a: and the refusal is the moved-base one"

BR="$tmp/branch-route"
git clone -q "$O" "$BR"
git -C "$BR" config user.email t@t.test
git -C "$BR" config user.name tester
git -C "$BR" config commit.gpgsign false
git -C "$BR" checkout -q -b feature "$H"
rm -f "$tmp/diff-dump"
BR_ERR="$(cd "$BR" && CRITICS_JSON="$tmp/critics.json" CRITIC_FIRST_PASS="$CRIT" CR_LEDGER="$tmp/br-ledger.jsonl" CRITIC_LEDGER_APPEND="$A/scripts/cr/ledger-append.sh" PIN_DIFF_DUMP="$tmp/diff-dump" \
    bash -c 'git diff "$1...HEAD" | bash "$2" --head "$3" --branch feature --base main --base-sha "$1"' _ "$MB" "$A/scripts/cr/critic-panel.real.sh" "$H" 2>&1 >/dev/null)"; br_rc=$?
eq "$br_rc" "0" "b: a branch-route run whose base advanced past the captured sha runs (got: $BR_ERR)"
eq "$(cat "$tmp/diff-dump" 2>/dev/null)" "$(git -C "$BR" diff "$MB...$H")" "b: the critic read the pinned range"
eq "$(test -s "$tmp/br-ledger.jsonl" && echo rows || echo none)" "rows" "b: the run is recorded"

branch_fixture() {
    local bo="$tmp/$1-origin.git"
    BR="$tmp/$1"
    git clone -q --bare "$O" "$bo"
    git clone -q "$bo" "$BR"
    git -C "$BR" config user.email t@t.test
    git -C "$BR" config user.name tester
    git -C "$BR" config commit.gpgsign false
    git -C "$BR" checkout -q -b feature origin/main
    echo one > "$BR/one.txt"; git -C "$BR" add one.txt; git -C "$BR" commit -q -m one
    F1="$(git -C "$BR" rev-parse HEAD)"
    echo two > "$BR/two.txt"; git -C "$BR" add two.txt; git -C "$BR" commit -q -m two
    BH="$(git -C "$BR" rev-parse HEAD)"
    OMB="$(git -C "$BR" rev-parse origin/main)"
    BLEDGER="$BR/.git/cr-critic-scores.jsonl"
    ADVANCE="$tmp/$1-advance.sh"
    cat > "$ADVANCE" <<EOS
set -e
m="\$(git -C '$BR' commit-tree '$F1^{tree}' -p '$OMB' -p '$F1' -m advance)"
git -C '$BR' push -q origin "\$m:refs/heads/main"
git -C '$BR' fetch -q origin
EOS
    (cd "$BR" && CR_LEDGER="$BLEDGER" bash "$A/scripts/cr/ledger-append.sh" preflight --branch feature --head "$BH" --duration-secs 1 >/dev/null) \
        || fail "fixture $1: could not record the preflight row"
}
bpfp() {
    rm -f "$tmp/diff-dump"
    bout="$(cd "$BR" && env HIMMEL_REPO="$A" HOME="$HOMEDIR" PATH="$tmp/rtkbin:$tmp/bin:$PATH" CR_PROFILE=free \
        CRITICS_JSON="$tmp/critics.json" CRITIC_FIRST_PASS="$CRIT" PIN_DIFF_DUMP="$tmp/diff-dump" CR_LEDGER="$BLEDGER" "$@" \
        bash "$A/scripts/cr/panel-first-pass.sh" --branch feature --head "$BH" 2>"$tmp/err")"; brc=$?
    berr="$(cat "$tmp/err")"
}
broundof() { cat "$BR/.git/cr-review-rounds/feature.round" 2>/dev/null || echo 0; }
reviewed_pinned_base() {
    eq "$brc" "0" "$1: the run completes (got: $berr)"
    has "$bout" "captured diff base: main ($OMB)" "$1: the base was captured at start"
    eq "$(git -C "$BR" merge-base origin/main "$BH")" "$F1" "$1: the live merge base moved"
    eq "$(cat "$tmp/diff-dump" 2>/dev/null)" "$(git -C "$BR" diff "$OMB...$BH")" "$1: the critic read both commits, from the merge base at start"
    if [ "$(cat "$tmp/diff-dump" 2>/dev/null)" = "$(git -C "$BR" diff "origin/main...$BH")" ]; then
        fail "$1: the reviewed diff is the live main's"
    else
        pass "$1: the reviewed diff differs from the live main's"
    fi
    eq "$(broundof)" "1" "$1: the round count rises by exactly one"
}

branch_fixture bwindow
bpfp PANEL_ONCE="$ADVANCE"
reviewed_pinned_base "B.window"

branch_fixture bretry
bpfp CRIT_FAIL_ONCE="$tmp/bretry-failed" CRIT_ON_FAIL="$ADVANCE"
eq "$(test -e "$tmp/bretry-failed" && echo failed || echo none)" "failed" "B.retry: attempt 1 failed"
reviewed_pinned_base "B.retry"

branch_fixture bcommit
printf "git -C '%s' commit -q --allow-empty -m moved\n" "$BR" > "$tmp/bcommit-once.sh"
bpfp PANEL_ONCE="$tmp/bcommit-once.sh"
eq "$brc" "7" "B.commit: a checkout that moved still aborts (exit 7)"
has "$berr" "critic-panel.sh exit 7" "B.commit: and it is the panel's pin abort"
has "$berr" "the aborted round was given back" "B.commit: and gives the round back"
eq "$(broundof)" "0" "B.commit: the round count is unchanged"

branch_fixture bretrymove
printf "git -C '%s' commit -q --allow-empty -m moved\n" "$BR" > "$tmp/bretrymove-once.sh"
bpfp CRIT_FAIL_ONCE="$tmp/bretrymove-failed" CRIT_ON_FAIL="$tmp/bretrymove-once.sh"
eq "$(test -e "$tmp/bretrymove-failed" && echo failed || echo none)" "failed" "B.retry-commit: attempt 1 failed"
eq "$brc" "7" "B.retry-commit: a checkout that moves during the retry aborts (exit 7; got: $berr)"
has "$berr" "the round was given back" "B.retry-commit: and gives the round back"
eq "$(broundof)" "0" "B.retry-commit: the round count is unchanged"

branch_fixture bretrybound
mkdir -p "$BR/.git/cr-review-rounds"
printf "git -C '%s' commit -q --allow-empty -m moved\n" "$BR" > "$tmp/bretrybound-once.sh"
bpfp CRIT_FAIL_ONCE="$tmp/bretrybound-failed" CRIT_ON_FAIL="$tmp/bretrybound-once.sh"
bline="$(tail -n 1 "$BR/.git/cr-review-rounds/feature.outage")"
{ printf '%s\n' "$bline" | awk '{ $3 = "seed-2"; print }'; printf '%s\n' "$bline" | awk '{ $3 = "seed-3"; print }'; } >> "$BR/.git/cr-review-rounds/feature.outage"
git -C "$BR" reset -q --hard "$BH"
echo bound > "$BR/bound"
git -C "$BR" add bound
git -C "$BR" commit -q -m "a new head, so the failure row is written again"
BH="$(git -C "$BR" rev-parse HEAD)"
rm -f "$tmp/bretrybound-failed"
bpfp CRIT_FAIL_ONCE="$tmp/bretrybound-failed" CRIT_ON_FAIL="$tmp/bretrybound-once.sh"
eq "$brc" "7" "B.retry-bound: the fourth retry abort of one outage exits 7 too"
has "$berr" "outage bound" "B.retry-bound: and names why the round is not given back (got: $(printf '%s\n' "$berr" | grep -E 'review-round|given back' | tr '\n' '~'))"
has "$berr" "was NOT given back" "B.retry-bound: and says that it is not"
eq "$(broundof)" "1" "B.retry-bound: the round counts"

branch_fixture bretrynorow
printf "git -C '%s' commit -q --allow-empty -m moved\n" "$BR" > "$tmp/bretrynorow-once.sh"
bpfp PANEL_NOROW="$tmp/bretrynorow-failed" PANEL_NOROW_MOVE="$tmp/bretrynorow-once.sh"
eq "$brc" "7" "B.retry-norow: a retry abort after a first attempt without a ledger row exits 7 (got: $berr)"
has "$berr" "the aborted round was given back" "B.retry-norow: the plain abort knows its caller and gives the round back"
eq "$(broundof)" "0" "B.retry-norow: the round count is unchanged"

direct_panel() {
    DP_ERR="$(cd "$BR" && CRITICS_JSON="$tmp/critics.json" CRITIC_FIRST_PASS="$CRIT" CR_LEDGER="$tmp/dp-ledger.jsonl" CRITIC_LEDGER_APPEND="$A/scripts/cr/ledger-append.sh" \
        bash -c 'git diff "origin/main...HEAD" | bash "$1" --head "$2" --branch feature --base main --base-sha "$3"' _ "$A/scripts/cr/critic-panel.real.sh" "$BH" "$1" 2>&1 >/dev/null)"; dp_rc=$?
}

branch_fixture boff
rm -f "$tmp/dp-ledger.jsonl"
direct_panel "$F1"
eq "$dp_rc" "7" "B.off-history: a pin that is not on the base's history is refused (exit 7; got: $DP_ERR)"
has "$DP_ERR" "pinned to base $F1" "B.off-history: the base pin is what refused"
eq "$(test -s "$tmp/dp-ledger.jsonl" && echo rows || echo none)" "none" "B.off-history: nothing stamped"

branch_fixture brewritten
git -C "$BR" update-ref refs/remotes/origin/main "$MB"
rm -f "$tmp/dp-ledger.jsonl"
direct_panel "$OMB"
eq "$dp_rc" "7" "B.rewritten: a base rewritten below the pin is refused (exit 7; got: $DP_ERR)"
has "$DP_ERR" "pinned to base $OMB" "B.rewritten: the base pin is what refused"
eq "$(test -s "$tmp/dp-ledger.jsonl" && echo rows || echo none)" "none" "B.rewritten: nothing stamped"

reset; preflight
PANEL_FORCE=7 pfp
eq "$rc" "7" "c: a --pr run whose panel aborts exits 7"
has "$err" "the aborted round was given back" "c: and says the round was given back"
eq "$(round_of)" "0" "c: the aborted round leaves the round count unchanged (0)"

reset; preflight
PANEL_FORCE=7 pfp
PANEL_FORCE='' pfp
eq "$rc" "0" "c: the retry after a given-back abort reviews as round 1"
eq "$(round_of)" "1" "c: and the count is 1, not 2"

reset; preflight
PANEL_FORCE=record7 pfp
eq "$rc" "7" "c: a --pr run that recorded a row then aborts exits 7"
eq "$(round_of)" "1" "c: a round that recorded a review is not refunded"
has "$err" "NOT given back" "c: and says so"

reset
rr abort --pr 7 --head "$H"
eq "$rrc" "1" "abort --pr on a round that was never started refuses (exit 1)"
has "$rerr" "nothing to give back" "abort --pr never started: says nothing to give back"
eq "$(round_of)" "none" "abort --pr never started: writes no state"

rr abort --branch outside-7 --head "$H"
eq "$rrc" "2" "abort --branch outside-7 is still refused by the current-branch guard"
has "$rerr" "is not the branch checked out" "abort --branch outside-7: the guard's reason"

rr abort --pr 7 --head "$H" --branch feat/outside-thing
eq "$rrc" "2" "abort --pr takes no --branch (a caller-named branch cannot steer the reviewed-row check)"

reset; preflight
rr start --pr 7 --head "$H"
eq "$rrc" "0" "start --pr still starts round 1"
eq "$rout" "1" "start --pr still prints the round"
rr abort --pr 7 --head "$MB"
eq "$rrc" "1" "abort --pr at a head that is not the started one refuses"
eq "$(round_of)" "1" "abort --pr at the wrong head leaves the count"
rr abort --pr 7 --head "$H"
eq "$rrc" "0" "abort --pr at the started head gives the round back"
eq "$rout" "0 none" "abort --pr prints the round and the head left"
eq "$(round_of)" "0" "abort --pr: the count is 0"
eq "$(test -e "$ROUNDS/outside-7.head" && echo kept || echo removed)" "removed" "abort --pr: the recorded head is removed"

reset; preflight
rr start --pr 7 --head "$H"
printf '{"kind":"avail","branch":"feat/outside-thing","head":"%s","model":"stub-model","status":"ok"}\n' "$H" >> "$LEDGER"
rr abort --pr 7 --head "$H"
eq "$rrc" "8" "abort --pr over a head with a panel row refuses (exit 8)"
eq "$(round_of)" "1" "abort --pr over a reviewed head keeps the count"

reset; preflight
rr start --pr 7 --head "$H"
printf '{"kind":"avail","branch":"some/other-name","head":"%s","model":"stub-model","status":"ok"}\n' "$H" >> "$LEDGER"
rr abort --pr 7 --head "$H"
eq "$rrc" "8" "abort --pr over a head with a panel row under another branch name refuses (exit 8)"
eq "$(round_of)" "1" "abort --pr: a row under another branch name keeps the count"

reset; preflight
rr start --pr 7 --head "$H"
rm -f "$ROUNDS/outside-7.delta.run"
rr abort --pr 7 --head "$H"
eq "$rrc" "8" "abort --pr with no start caller recorded refuses (exit 8)"
has "$rerr" "no start caller is recorded" "abort --pr: says no caller is recorded"
eq "$(round_of)" "1" "abort --pr with no caller recorded keeps the count"

reset; preflight
HOME="$HOMEDIR" PATH="$tmp/bin:$PATH" STUB_OID="$H" HIMMEL_REPO="$A" CR_LEDGER="$LEDGER" \
    bash -c 'cd "$3" && bash "$1" start --pr 7 --head "$2" >/dev/null; sleep 60' _ "$A/scripts/cr/review-round.sh" "$H" "$P" &
holder=$!
n=0
while [ ! -s "$ROUNDS/outside-7.delta.run" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
eq "$(cat "$ROUNDS/outside-7.delta.run" 2>/dev/null)" "$holder" "start --pr records its caller pid"
rr abort --pr 7 --head "$H"
eq "$rrc" "8" "abort --pr while the start caller is alive refuses (exit 8)"
has "$rerr" "still running" "abort --pr while the caller is alive: says it is still running"
eq "$(round_of)" "1" "abort --pr while the caller is alive keeps the count"
rr start --pr 7 --head "$H"
eq "$rout" "1" "a second start --pr at the same head reuses the round"
rr abort --pr 7 --head "$H"
eq "$rrc" "8" "abort --pr from a second run cannot refund the first run's round while it is in flight"
eq "$(round_of)" "1" "abort --pr from a second run keeps the count"
kill "$holder" 2>/dev/null
wait "$holder" 2>/dev/null
rr abort --pr 7 --head "$H"
eq "$rrc" "0" "abort --pr gives the round back once the start caller has ended"
eq "$(round_of)" "0" "abort --pr after the caller ended: the count is 0"

hold_start() {
    HOME="$HOMEDIR" PATH="$tmp/bin:$PATH" STUB_OID="$H" HIMMEL_REPO="$A" CR_LEDGER="$LEDGER" \
        bash -c 'cd "$3" && bash "$1" start --pr 7 --head "$2" >/dev/null; sleep 60' _ "$A/scripts/cr/review-round.sh" "$H" "$P" &
    held=$!
}
recorded() { grep -qx "$1" "$ROUNDS/outside-7.delta.run" 2>/dev/null; }
wait_for() { local n=0; while ! "$@" && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done; }

reset; preflight
rr start --pr 7 --head "$H"
hold_start; holderB=$held
wait_for recorded "$holderB"
if recorded "$holderB"; then pass "a same-head reuse start records its caller too"; else fail "a same-head reuse start records its caller too"; fi
rr abort --pr 7 --head "$H"
eq "$rrc" "8" "abort --pr refuses while a reuse run is in flight after the first caller ended (exit 8)"
has "$rerr" "still running" "abort --pr: names the live reuse caller"
eq "$(round_of)" "1" "abort --pr keeps the round while a reuse run is in flight"
kill "$holderB" 2>/dev/null
wait "$holderB" 2>/dev/null
rr abort --pr 7 --head "$H"
eq "$rrc" "0" "abort --pr gives the round back once every recorded caller has ended"

reset; preflight
GO="$tmp/go-abort"; ARC="$tmp/abort-rc"; rm -f "$GO" "$ARC"
HOME="$HOMEDIR" PATH="$tmp/bin:$PATH" STUB_OID="$H" HIMMEL_REPO="$A" CR_LEDGER="$LEDGER" \
    bash -c 'cd "$3" && bash "$1" start --pr 7 --head "$2" >/dev/null; until [ -e "$4" ]; do sleep 0.1; done; bash "$1" abort --pr 7 --head "$2" >/dev/null 2>&1; echo $? > "$5"; sleep 60' _ "$A/scripts/cr/review-round.sh" "$H" "$P" "$GO" "$ARC" &
holderA=$!
wait_for recorded "$holderA"
hold_start; holderB=$held
wait_for recorded "$holderB"
touch "$GO"
wait_for test -s "$ARC"
abort_rc="$(cat "$ARC" 2>/dev/null)"  # read-sink-ok: reads the test's own fixture output under its mktemp dir
eq "$abort_rc" "8" "the first caller's own early give_back is refused while a reuse run is in flight (exit 8)"
eq "$(round_of)" "1" "the first caller's early give_back keeps the round while a reuse run is in flight"
kill "$holderA" "$holderB" 2>/dev/null
wait "$holderA" "$holderB" 2>/dev/null

reset; preflight
rr start --pr 7 --head "$H"
rm -f "$ROUNDS/outside-7.delta.run"
RRC_FILE="$tmp/reuse-abort-rc"; rm -f "$RRC_FILE"
HOME="$HOMEDIR" PATH="$tmp/bin:$PATH" STUB_OID="$H" HIMMEL_REPO="$A" CR_LEDGER="$LEDGER" \
    bash -c 'cd "$3" && bash "$1" start --pr 7 --head "$2" >/dev/null; bash "$1" abort --pr 7 --head "$2" >/dev/null 2>&1; echo $? > "$4"' _ "$A/scripts/cr/review-round.sh" "$H" "$P" "$RRC_FILE"
reuse_abort_rc="$(cat "$RRC_FILE" 2>/dev/null)"  # read-sink-ok: reads the test's own fixture output under its mktemp dir
eq "$reuse_abort_rc" "8" "a reuse start does not re-create a missing caller file, so its own give-back is refused (exit 8)"
eq "$(round_of)" "1" "a reuse start after a lost caller file keeps the round"
eq "$(test -e "$ROUNDS/outside-7.delta.run" && echo created || echo missing)" "missing" "a reuse start leaves a missing caller file missing"

if [ "$fails" -gt 0 ]; then
    printf 'FAIL test-panel-first-pass-pr-base (%s failures)\n' "$fails" >&2
    exit 1
fi
printf 'PASS test-panel-first-pass-pr-base\n'
