#!/usr/bin/env bash
# Promise: a file or known class flagged crit/imp at 3 reviewed heads stops every later panel round and takes a per-head repeat-ruling, promote never records a Suggestion alone as fixed, and a signed judge GO below three counted rounds is taken only with three checked outside readings.
# selector: names review-round.sh clear-review-marker.sh ledger-append.sh ledger-amend-auth.js known-findings.json write-verdict.sh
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
jev="$(mktemp -d "$jscratch/review-round-repeat.XXXXXX")" || exit 1
trap 'rm -rf "$tmp" "$jev"' EXIT
fails=0
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1" >&2; fails=$((fails + 1)); }
assert_eq() { if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (got '$1', want '$2')"; fi; }
assert_has() { case "$1" in *"$2"*) pass "$3" ;; *) fail "$3 (missing '$2'; got: $1)" ;; esac; }
assert_lacks() { case "$1" in *"$2"*) fail "$3 (unexpected '$2'; got: $1)" ;; *) pass "$3" ;; esac; }

export HIMMEL_VERDICT_MODEL=claude-opus-5-5 HIMMEL_VERDICT_EFFORT=high
export HIMMEL_CEILINGS_LEDGER="$tmp/no-ceilings-ledger.tsv"
unset FB_DELETE FB_SETNUM CLAUDECODE GH_TOKEN GITHUB_TOKEN CREDENTIALS_DIRECTORY HIMMEL_REPO CR_LEDGER ARMAUTOMERGE CR_MERGE_GATE_OK CR_REQUIRE_CROSS_MODEL
export HIMMEL_SECRETS_KEYRING=off MERGE_BLOCK_ALERT_CMD=true

fx="$tmp/fx"
mkdir -p "$fx/scripts/cr" "$fx/scripts/guardrails" "$fx/scripts/lib" "$fx/scripts/lint" "$fx/scripts/handover/chief-kit"
find "$HERE" -maxdepth 1 -type f ! -name 'test-*' -exec cp {} "$fx/scripts/cr/" \;
find "$HERE/../lib" -maxdepth 1 -type f ! -name 'test-*' -exec cp {} "$fx/scripts/lib/" \;
cp "$HERE/../guardrails/lib.sh" "$fx/scripts/guardrails/lib.sh"
cp "$HERE/../chokepoints.json" "$fx/scripts/chokepoints.json"
cp "$HERE/../lint/check-history-comments.sh" "$HERE/../lint/ticket-refs.awk" "$HERE/../lint/ticket-ref-allow.tsv" "$fx/scripts/lint/"
cp "$HERE/../handover/chief-kit/write-verdict.sh" "$HERE/../handover/chief-kit/delta-class.sh" "$HERE/../handover/chief-kit/residual-lines.sh" "$fx/scripts/handover/chief-kit/"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fx/scripts/check-ci.sh"
git -C "$fx" -c init.defaultBranch=main init -q --separate-git-dir="$tmp/fx.git"
RR="$fx/scripts/cr/review-round.sh"
LA="$fx/scripts/cr/ledger-append.sh"
CLEAR="$fx/scripts/cr/clear-review-marker.sh"

mkdir -p "$tmp/hroot" "$tmp/home/.config/himmel"
printf '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n' > "$tmp/home/.config/himmel/go-hmac.key"
chmod 600 "$tmp/home/.config/himmel/go-hmac.key"
export HOME="$tmp/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HANDOVER_DIR="$tmp/hroot" USER_SLUG=tuser

sb="$tmp/stub-bin"
mkdir -p "$sb"
cat > "$sb/gh" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = api ]; then
    case "${2:-}" in
        'repos/{owner}/{repo}') printf 'main\n'; exit 0 ;;
        'repos/{owner}/{repo}/compare/'*) printf 'ahead\n'; exit 0 ;;
        --paginate) exit 0 ;;
    esac
fi
if [ "${1:-}" = pr ] && [ "${2:-}" = list ] && [ "${3:-}" = --head ]; then
    for arg in "$@"; do
        case "$arg" in
            number) printf '1\n'; exit 0 ;;
            number,headRefOid) printf '1 %s\n' "$(git rev-parse HEAD)"; exit 0 ;;
        esac
    done
    exit 0
fi
printf 'unexpected gh invocation: %s\n' "$*" >&2
exit 1
STUB
chmod +x "$sb/gh"
export PATH="$sb:$PATH"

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
    git init -q --bare "$tmp/origin.git"
    git remote add origin "$tmp/origin.git"
    git push -q origin main
) || { printf 'FAIL - fixture setup\n' >&2; exit 1; }
base="$(git -C "$repo" rev-parse HEAD)"
git_dir="$repo/.git"
ledger="$git_dir/cr-critic-scores.jsonl"
rdir="$git_dir/cr-review-rounds"
: > "$ledger"
mkdir -p "$rdir"
cd "$repo" || exit 1

la() { CR_LEDGER="$ledger" bash "$LA" "$@" >/dev/null 2>"$tmp/la.err" || { fail "fixture ledger-append $1 ($(cat "$tmp/la.err"))"; return 1; }; }
avail() { la avail --branch "$gb" --head "$1" --model codex --status ok; }
flag() { la finding --branch "$gb" --head "$1" --model "${5:-codex}" --id "$2" --severity "${3:-imp}" --file "${4:-lib/a.sh}" --line 1; }
amend() { local h="$1" id="$2"; shift 2; la amend --branch "$gb" --head "$h" --id "$id" "$@" --reason "fixture"; }
commit() {
    mkdir -p "$(dirname "$1")"
    printf '%s %s\n' "$gb" "$2" >> "$1"
    { git add "$1" && git commit -q -m "$gb $2"; } || { fail "$gb: fixture commit $2"; return 1; }
    h="$(git rev-parse HEAD)"
}
mkbranch() {
    gb="feat/$1"
    git checkout -q -b "$gb" "$base" || { fail "$1: fixture branch"; return 1; }
    commit lib/a.sh one; h1="$h"
    commit lib/a.sh two; h2="$h"
    commit lib/a.sh three; h3="$h"
    commit lib/a.sh four; h4="$h"
    avail "$h1"; avail "$h2"; avail "$h3"
    mkdir -p "$rdir/feat"
}
state() { printf '%s\n' "$1" > "$rdir/$gb.round"; printf '%s\n' "$2" > "$rdir/$gb.head"; }
sread() { if [ -f "$rdir/$gb.$1" ]; then cat "$rdir/$gb.$1"; else printf absent; fi; }
flag3() { flag "$h1" c-1; flag "$h2" c-2; flag "$h3" c-3; }
rr() { out="$(bash "$RR" "$@" 2>"$tmp/rr.err")"; rc=$?; err="$(cat "$tmp/rr.err")"; }
start() { rr start --branch "$gb" --head "$1" "${@:2}"; }
jgo() { rr judge-go --branch "$gb" --head "$1"; }
record() {
    local ev="$jev/$1.md"
    printf 'ruling %s\n' "$1" > "$ev"
    [ -z "${4:-}" ] || printf '%s\n' "$4" >> "$ev"
    env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID=judge-sess \
        bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "$1" "$2" "$3" --pr 1 --evidence-file "$ev" \
        >/dev/null 2>"$tmp/wv.err" || fail "judge writes $1 $2 ($(cat "$tmp/wv.err"))"
}
judge_rows() { grep -c "\"kind\":\"judge-go\".*\"branch\":\"$gb\"" "$ledger"; }
stop_rows() { grep -c "\"kind\":\"loop-stop\".*\"branch\":\"$gb\"" "$ledger"; }

mkbranch rs1
flag3
state 2 "$h3"
start "$h4"
assert_eq "$rc" 10 "RS1 three imp rows on a file at three reviewed heads exit 10"
assert_has "$err" "REPEAT-STOP - file:lib/a.sh was flagged at 3 reviewed heads" "RS1 names the file key"
assert_has "$err" "Escalate to a judge: simplify, cut or defer." "RS1 names the judge escalation"
assert_eq "$(sread round)|$(sread head)" "2|$h3" "RS1 writes no round state"
assert_eq "$(stop_rows)" 1 "RS1 writes one loop-stop row"
start "$h4"
assert_eq "$rc" 10 "RS2 a rerun exits 10"
start "$h4" --full
assert_eq "$rc" 10 "RS2 --full exits 10"
start "$h3"
assert_eq "$rc" 10 "RS2 a same-head rerun exits 10"
commit tests/test-a.sh t
start "$h"
assert_eq "$rc" 10 "RS2 a tests-only increment exits 10"

mkbranch rs3
flag "$h1" c-1; flag "$h2" c-2; flag "$h3" cr-3 imp lib/a.sh coderabbit
state 2 "$h3"
start "$h4"
assert_eq "$rc" 10 "RS3 a coderabbit row at a reviewed head is the third flag"
mkbranch rs3b
flag "$h1" c-1; flag "$h2" c-2; flag "$h4" cr-4 imp lib/a.sh coderabbit
state 2 "$h3"
start "$h4"
assert_eq "$rc" 0 "RS3 a coderabbit row at an unreviewed push does not count (err: $err)"

mkbranch rscarry
flag3
git checkout -q -b base-carry "$base"
printf 'main moved\n' > main-only.txt
git add main-only.txt && git commit -q -m "base moves"
git checkout -q "$gb"
git reset -q --hard "$h3"
git merge -q --no-edit base-carry >/dev/null 2>&1 || fail "carried fixture merge"
state 2 "$h3"
start "$(git rev-parse HEAD)" --base-sha "$(git rev-parse base-carry)"
assert_eq "$rc:$out" "0:2 carried $h3" "a carried merge on a repeat-stopped branch still exits 0 (err: $err)"

mkbranch rs4
flag3
state 2 "$h3"
record rs4a GO "$h4"
jgo "$h4"
assert_eq "$rc" 8 "RS4 a signed GO with no repeat-ruling line exits 8"
assert_has "$err" "repeat-ruling: (simplify|cut|defer) <why>" "RS4 names the missing line"
assert_eq "$(judge_rows)" 0 "RS4 the refusal writes no judge-go row"
rs4_file="$(find "$tmp/hroot" -path '*/verdicts/rs4a/*.md' | head -n 1)"
printf 'repeat-ruling: cut hand-added\n' >> "$rs4_file"
jgo "$h4"
assert_eq "$rc" 8 "RS4 a hand-edited record is refused"
record rs4b GO "$h4" "repeat-ruling: cut drop the retry layer"
jgo "$h4"
assert_eq "$rc" 0 "RS4 a signed GO with the line is admitted below the cap (err: $err)"
assert_has "$out" "rs4b/" "RS4 the ruled record is the one taken"
assert_eq "$(judge_rows)" 1 "RS4 writes one judge-go row"
rr judge-go --cross-family --pr 1 --branch "$gb" --head "$h4" --verdict "$tmp/no-such-verdict.md"
assert_eq "$rc" 8 "RS5 judge-go --cross-family still refuses a missing verdict"
assert_has "$err" "is missing, unreadable or a symlink - cross-family judge-go refused" "RS5 keeps its own text"
assert_lacks "$(cat "$ledger")" '"cross_family":true' "RS5 the repeat path writes no cross_family row"
commit lib/a.sh cifix; h5="$h"
start "$h5"
assert_eq "$rc" 10 "RS8 a CI fix after the lift exits 10 again"
jgo "$h5"
assert_eq "$rc" 8 "RS8 the H4 GO does not cover H5"
record rs8 GO "$h5" "repeat-ruling: defer the rest is follow-up work"
jgo "$h5"
assert_eq "$rc" 0 "RS8 H5 takes its own ruling (err: $err)"

mkbranch rs6
flag "$h1" c-1 imp lib/x.sh; flag "$h2" c-2 imp lib/y.sh; flag "$h3" c-3 imp lib/z.sh
state 2 "$h3"
start "$h4"
assert_eq "$rc" 0 "RS6 three files flagged once each do not stop (err: $err)"

mkbranch rs7
flag "$h1" c-1 sug; flag "$h2" c-2 sug; flag "$h3" c-3 sug
state 2 "$h3"
start "$h4"
assert_eq "$rc" 0 "RS7 Suggestion rows at three heads do not stop (err: $err)"
mkbranch rs7p
flag3
amend "$h1" c-1 --set pre_existing=true
state 2 "$h3"
start "$h4"
assert_eq "$rc" 0 "RS7 a signed pre_existing row does not count (err: $err)"

mkbranch rsspace
flag "$h1" c-1 imp "docs/User Guide.md"; flag "$h2" c-2 imp "docs/User Guide.md"; flag "$h3" c-3 imp "docs/User Guide.md"
state 2 "$h3"
start "$h4"
assert_eq "$rc" 10 "RS14 a path with a space stops"
assert_has "$err" "file:docs/User Guide.md was flagged at 3 reviewed heads" "RS14 names the whole path and the head count (err: $err)"
assert_has "$(grep "\"branch\":\"$gb\"" "$ledger" | grep '"kind":"loop-stop"')" '"key":"file:docs/User Guide.md"' "RS14 records the whole path as the key"

mkbranch rsbare
flag3
printf '{"kind":"amend","ts":"2020-01-01T00:00:00Z","target_head":"%s","finding_id":"c-1","artifact":"diff","perspective":"off","set":{"pre_existing":true},"reason":"legacy branchless amend"}\n' "$h1" >> "$ledger"
state 2 "$h3"
mkdir -p "$tmp/nokey-home"
HOME="$tmp/nokey-home" start "$h4"
assert_eq "$rc" 0 "RS15 a legacy branchless pre_existing amend counts out its row (err: $err)"
export HOME="$tmp/home"

rs_oldmain=$(git rev-parse refs/remotes/origin/main)
rs_tree() {
    local idx="$tmp/rs.index" blob
    blob=$(printf '%s\n' "$3" | git hash-object -w --stdin)
    GIT_INDEX_FILE="$idx" git read-tree "$1"
    GIT_INDEX_FILE="$idx" git update-index --add --cacheinfo "100644,$blob,$2"
    GIT_INDEX_FILE="$idx" git write-tree
}
rs_carry() {
    local nm
    mkbranch "$1"
    flag3
    state 2 "$h3"
    record "$1" GO "$h4" "repeat-ruling: cut drop the parser"
    nm=$(git commit-tree -p "$h4" -m main "$(rs_tree "$h4" scripts/ci/ci-trust-paths.txt '^scripts/ci/')")
    git update-ref refs/remotes/origin/main "$nm"
    case "$2" in
        merge) rsn=$(git commit-tree -p "$h4" -p "$nm" -m merge "$nm^{tree}") ;;
        added) rsn=$(git commit-tree -p "$h4" -p "$nm" -m merge "$(rs_tree "$nm" extra x)") ;;
        own) rsn=$(git commit-tree -p "$h4" -m own "$(rs_tree "$h4" extra x)") ;;
    esac
    printf 'carried\n' > "$jev/noop-$1.md"
    env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID=judge-sess HIMMEL_REPO="$PWD" \
        bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "$1" GO "$rsn" --pr 1 --delta-noop "$h4" --evidence-file "$jev/noop-$1.md" \
        >/dev/null 2>"$tmp/wv.err" || { [ "$2" = added ] && grep -q 'delta-class.sh classifies' "$tmp/wv.err"; } || fail "rs_carry $1: the no-op was not written: $(tr '\n' ' ' <"$tmp/wv.err")"
    jgo "$rsn"
    git update-ref refs/remotes/origin/main "$rs_oldmain"
}

rs_carry rs16 merge
assert_eq "$rc" 0 "RS16 a ruling counts over a clean merge of main (err: ${err//$'\n'/ })"
assert_has "$out" "rs16/delta-noop-$rsn" "RS16 the no-op is the record taken"
rs_carry rs17 own
assert_eq "$rc" 8 "RS17 a ruling does not count over a commit of our own (err: $err)"
rs_carry rs18 added
assert_eq "$rc" 8 "RS18 a ruling does not count over a merge with a line of ours added (err: $err)"

classed() {
    mkbranch "$1"
    flag "$h1" c-1 imp lib/x.sh; flag "$h2" c-2 imp lib/y.sh; flag "$h3" c-3 imp lib/z.sh
    amend "$h1" c-1 --set "class=$2"; amend "$h2" c-2 --set "class=$2"; amend "$h3" c-3 --set "class=$2"
    state 2 "$h3"
    start "$h4"
}
classed rs9u unattributed
assert_eq "$rc" 0 "RS9 class=unattributed does not stop (err: $err)"
classed rs9n new:x
assert_eq "$rc" 0 "RS9 a new: class does not stop (err: $err)"
classed rs9a no-such-class
assert_eq "$rc" 0 "RS9 an id absent from known-findings.json does not stop (err: $err)"
classed rs9k errexit-false-positive
assert_eq "$rc" 10 "RS9 a known class on three files at three heads stops"
assert_has "$err" "class:errexit-false-positive" "RS9 names the class key"

mkbranch rs11
flag3
state 3 "$h3"
record rs11a GO "$h4"
jgo "$h4"
assert_eq "$rc" 8 "RS11 past the cap a plain GO is refused on a repeat-stopped branch"
record rs11b GO "$h4" "repeat-ruling: simplify fold the two paths"
jgo "$h4"
assert_eq "$rc" 0 "RS11 with the line it is admitted (err: $err)"
mkbranch rs11low
flag3
state 1 "$h3"
record rs11c GO "$h4"
jgo "$h4"
assert_eq "$rc" 8 "RS11 below the cap the missing line exits 8, not 1"

mkbranch rs12
la loop-stop --branch "$gb" --head "$h3" --stop repeat --key file:lib/a.sh --heads "$h1,$h2,$h3"
state 1 "$h3"
record rs12 GO "$h4" "repeat-ruling: cut nothing to cut"
jgo "$h4"
assert_eq "$rc" 1 "RS12 a raw loop-stop row admits no below-cap judge-go"
assert_has "$err" "has run 1 of 3 full rounds" "RS12 keeps the below-cap text"
start "$h4"
assert_eq "$rc" 0 "RS12 a raw loop-stop row changes no start outcome (err: $err)"

marker() {
    mkdir -p "$git_dir/cr-pending/feat"
    printf '2026-07-16T10:00:00+02:00 | %s | full | origin | refs/heads/%s | %s | %s\n' \
        "$(git rev-parse HEAD)" "$gb" "$tmp/origin.git" "$base" > "$git_dir/cr-pending/$gb"
}
clear_marker() { out="$(bash "$CLEAR" "$gb" 2>&1)"; rc=$?; }
marked() { if [ -e "$git_dir/cr-pending/$gb" ]; then printf kept; else printf cleared; fi; }

mkbranch rs10
flag3
state 3 "$h3"
git push -q origin "$gb"
marker
record rs10a GO "$h4"
clear_marker
assert_has "$out" "JUDGE-GO-NOT-TAKEN" "RS10 an unruled GO is not taken by the marker clear"
assert_eq "$(marked)" kept "RS10 the marker stays"
record rs10b GO "$h4" "repeat-ruling: cut drop it"
flag "$h3" c-crit crit lib/a.sh
clear_marker
assert_has "$out" "signed judge GO" "RS10 the ruled GO is taken"
assert_has "$out" "c-crit" "RS10 an open Critical at the reviewed head still holds"
assert_eq "$(marked)" kept "RS10 gate 4 keeps the marker under the ruling"

sugbranch() {
    gb="feat/$1"
    git checkout -q -b "$gb" "$base" || { fail "$1: fixture branch"; return 1; }
    commit lib/a.sh one; h1="$h"
    commit lib/a.sh two; h2="$h"
    avail "$h1"; avail "$h2"
    mkdir -p "$rdir/feat"
    la finding --branch "$gb" --head "$h1" --model codex --id c-sug --severity sug --file lib/a.sh --line 1 --text "tidy the loop"
    amend "$h1" c-sug --set verdict=agreed
}
sweep() {
    printf 'SWEEP [c-sug@%s] class=tidy :: single-site search=git grep -n one\n' "$h1" | bash "$fx/scripts/cr/write-verdicts.sh" sweep --branch "$gb" >/dev/null 2>"$tmp/sweep.err" \
        || fail "$gb: sweep fixture ($(cat "$tmp/sweep.err"))"
}
eff_verdict() {
    jq -r --arg b "$gb" --arg id "$1" 'select(.branch==$b and .finding_id==$id and (.kind=="finding" or .kind=="amend")) | (.set.verdict // .verdict // empty)' "$ledger" | tail -n 1
}

sugbranch pr1
rr promote --branch "$gb" --head "$h2"
assert_eq "$rc" 0 "PR1 promote exits 0 (err: $err)"
assert_has "$out" "not-promoted (Suggestion) c-sug@${h1:0:8}" "PR1 prints not-promoted"
assert_eq "$(eff_verdict c-sug)" agreed "PR1 the row stays agreed"

rr promote --check --branch "$gb" --head "$h2"
assert_eq "$rc" 0 "PR2 promote --check exits 0 (err: $err)"
assert_has "$out" "not-promoted (Suggestion) c-sug@${h1:0:8}" "PR2 --check prints not-promoted"
git push -q origin "$gb"
state 2 "$h2"
marker
sweep
clear_marker
assert_eq "$rc:$(marked)" "0:cleared" "PR2 the real marker clears over the agreed Suggestion (out: $out)"
assert_eq "$(eff_verdict c-sug)" agreed "PR2 the row is still agreed"
sugbranch pr2b
flag "$h1" c-imp imp
git push -q origin "$gb"
state 2 "$h2"
marker
sweep
clear_marker
assert_eq "$rc:$(marked)" "14:kept" "PR2 an unadjudicated imp row still holds with exit 14 (out: $out)"
assert_has "$out" "still-open c-imp@" "PR2 with the still-open remedy"

sugbranch pr3
la finding --branch "$gb" --head "$h1" --model codex --id drift-1 --severity sug --file "(review body)" --verdict agreed --text "drift noted"
rr promote --branch "$gb" --head "$h2"
assert_has "$out" "promoted drift-1@${h1:0:8}" "PR3 a drift row is promoted as before (err: $err)"
assert_eq "$(eff_verdict drift-1)" fixed "PR3 the drift row is fixed"

sugbranch df1
state 4 "$h2"
rr defer --branch "$gb" --head "$h2"
assert_eq "$rc" 0 "DF1 defer exits 0 (out: $out err: $err)"
assert_eq "$(eff_verdict c-sug)" deferred "DF1 the agreed Suggestion is deferred"
assert_eq "$(jq -r --arg b "$gb" 'select(.kind=="amend" and .branch==$b and .finding_id=="c-sug" and .set.verdict=="deferred") | .set.reason_code' "$ledger")" polish "DF1 with reason_code=polish"

mkbranch rs13cap
state 3 "$h3"
start "$h4"
assert_eq "$rc" 8 "RS13 past the cap with no trigger and no key stays 8"
assert_has "$err" "new product work after three rounds" "RS13 keeps the cap text"
flag3
start "$h4"
assert_eq "$rc" 10 "RS13 the same branch with a key exits 10"

mkbranch rs13grow
awk 'BEGIN { for (i = 1; i <= 400; i++) print "l" i }' >> lib/a.sh
git commit -q -am grow; h5="$(git rev-parse HEAD)"
state 2 "$h3"
printf '10 %s\n' "$h1" > "$rdir/$gb.size0"
start "$h5" --base-sha "$base"
assert_eq "$rc" 8 "RS13 over the breaker with no key stays 8"
assert_has "$err" "SCOPE-GROWTH BREAKER" "RS13 keeps the breaker text"
flag3
start "$h5" --base-sha "$base"
assert_eq "$rc" 10 "RS13 over the breaker with a key exits 10"
assert_has "$err" "REPEAT-STOP" "RS13 the repeat text wins over the breaker"

mkbranch rs13veto
state 3 "$h3"
record rs13old NO-GO "$h1" "class: option-parsing"
record rs13new NO-GO "$h3" "class: option-parsing"
printf '%s %s rs13old/judge\n' "$h1" "$h2" > "$rdir/$gb.verdicts"
start "$h4"
assert_eq "$rc" 8 "RS13 a repeated NO-GO class with no key stays 8"
assert_has "$err" "repeated NO-GO class option-parsing" "RS13 keeps the veto text"
flag3
start "$h4"
assert_eq "$rc" 10 "RS13 a repeated NO-GO class with a key exits 10"

t3id='thread:delegated-task:command%3Amcp%3Aab12'
t3record() {
    local ev="$jev/$1.md"
    printf 'ruling %s\n%s\n' "$1" "$4" > "$ev"
    env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY -u CLAUDE_CODE_SESSION_ID \
        bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "$1" "$2" "$3" --pr 1 --evidence-file "$ev" --thread-id "$t3id" \
        >/dev/null 2>"$tmp/wv.err" || fail "judge writes $1 $2 ($(cat "$tmp/wv.err"))"
}
resession() {
    local f qid name mac scope
    f="$(find "$tmp/hroot" -path "*/verdicts/$1/*.md" | head -n 1)"
    qid="$1"; name="${f##*/}"; name="${name%.md}"
    scope="${f#"$tmp/hroot"/}"; scope="${scope%/verdicts/*}"
    sed "s|^writer-session: .*|writer-session: $2|" "$f" | sed '$d' > "$tmp/resigned"
    mac="$(bash -c '. "$1" && go_verdict_mac "$2" "$3" "$4"' _ "$fx/scripts/lib/go-gate.sh" "$scope" "$qid" "$name" < "$tmp/resigned")" || { fail "$1: re-sign"; return 1; }
    { cat "$tmp/resigned"; printf 'mac: %s\n' "$mac"; } > "$f"
}

mkbranch t3go
flag3
state 2 "$h3"
start "$h4"
assert_eq "$rc" 10 "T1 the branch is repeat-stopped"
t3record t3goa GO "$h4" "repeat-ruling: defer the rest is follow-up work"
assert_has "$(cat "$tmp"/hroot/*/*/verdicts/t3goa/*.md)" "writer-session: t3:$t3id" "T1 the writer stamps the T3 session"
jgo "$h4"
assert_eq "$rc" 0 "T1 a signed T3 GO with a repeat-ruling is taken (err: $err)"
assert_has "$out" "t3goa/" "T1 names the T3 record"

i=0
for bad in 't3:../bad' 't3:a%2fb' 't3:forged session!' 't3:' 'forged session!'; do
    i=$((i + 1))
    mkbranch "t3bad$i"
    flag3
    state 2 "$h3"
    t3record "t3bad$i" GO "$h4" "repeat-ruling: defer later"
    resession "t3bad$i" "$bad"
    jgo "$h4"
    assert_eq "$(judge_rows)" 0 "T2 a signed GO with writer-session '$bad' is not taken (rc $rc)"
done
resession t3bad5 "t3:$t3id"
jgo "$h4"
assert_eq "$rc" 0 "T2 control: the re-signed record with a good session is taken (err: $err)"

mkbranch t3veto
state 3 "$h3"
t3record t3old NO-GO "$h1" "class: option-parsing"
t3record t3new NO-GO "$h3" "class: option-parsing"
printf '%s %s t3old/judge\n' "$h1" "$h2" > "$rdir/$gb.verdicts"
start "$h4"
assert_eq "$rc" 8 "T3 a T3 NO-GO is read by the round gate"
assert_has "$err" "repeated NO-GO class option-parsing" "T3 the T3 NO-GOs raise the repeated-class veto (err: $err)"

# shellcheck disable=SC2016
sup_scope="$(bash -c '. "$1/scripts/lib/go-gate.sh" && go_verdict_scope "$1"' _ "$fx")" || fail "the verdict scope of the fixture"
sup_dir="$tmp/hroot/$sup_scope/verdicts"
sup_put() {
    local qid="$1" name="$2" word="$3" head="$4" at="$5" pr="$6" body mac x
    shift 6
    # shellcheck disable=SC2016
    body="$(printf '# VERDICT %s - %s\n\nwriter-session: judge-sess\nwritten-at: 2026-11-29T%s:00Z\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %s\n' "$qid" "$name" "$at" "$word" "$head" "$pr"; printf x)"
    body="${body%x}"
    for x in "$@"; do body="$body$x"$'\n'; done
    # shellcheck disable=SC2016
    mac="$(printf '%s' "$body" | bash -c '. "$1" && go_verdict_mac "$2" "$3" "$4"' _ "$fx/scripts/lib/go-gate.sh" "$sup_scope" "$qid" "$name")" || fail "sign $qid"
    mkdir -p "$sup_dir/$qid"
    { printf '%s' "$body"; printf 'mac: %s\n' "$mac"; } > "$sup_dir/$qid/$name.md"
}
sup_of() {
    # shellcheck disable=SC2016
    printf 'supersedes: %s/judge:%s' "$1" "$(bash -c '. "$1" && go_record_sha256' _ "$fx/scripts/lib/go-gate.sh" < "$sup_dir/$1/judge.md")"
}
rule='repeat-ruling: cut drop the retry layer'
sup_branch() {
    mkbranch "$1"
    flag3
    state 2 "$h3"
    sup_put "$1-n" judge NO-GO "$h4" 04:10 1 "${2-nogo-cause: ci}"
    sup_n="$(sup_of "$1-n")"
}
sup_taken() {
    jgo "$h4"
    assert_eq "$rc:$out" "0:$1" "$2 (err: $err)"
    assert_eq "$(judge_rows)" 1 "$2: one judge-go row"
}
sup_refused() {
    jgo "$h4"
    assert_eq "$rc:$out" "8:" "$1 (err: $err)"
    assert_eq "$(judge_rows)" 0 "$1: no judge-go row"
}

sup_branch sg1
sup_put sg1-ga judge GO "$h4" 04:20 1 "$sup_n"
sup_refused "SG1 one superseding GO without the ruling is refused"
sup_put sg1-gb judge GO "$h4" 04:30 1 "$sup_n" "$rule"
sup_taken sg1-gb/judge "SG1 a later superseding GO with the ruling is taken past the earlier folder"

sup_branch sg2
sup_put sg2-ga judge GO "$h4" 04:20 1 "$sup_n" "$rule"
sup_put sg2-gb judge GO "$h4" 04:30 1 "$sup_n"
sup_taken sg2-ga/judge "SG2 the folder order does not decide: the ruling may sit in the first folder"

sup_branch sg3
sup_put sg3-ga judge GO "$h4" 04:20 1 "$sup_n"
sup_put sg3-gb judge GO "$h4" 04:30 1 "$sup_n"
sup_refused "SG3 two superseding GOs without the ruling are refused"
assert_has "$err" "must carry a line 'repeat-ruling:" "SG3 names the missing line"

sup_branch sg4
sup_put sg4-ga judge GO "$h4" 04:20 1 "$sup_n"
sup_put sg4-gb judge GO "$h4" 04:30 1 "$rule"
sup_refused "SG4 a ruling on a GO that supersedes nothing is refused"

sup_branch sg5
sup_put sg5-ga judge GO "$h4" 04:20 1 "$sup_n"
sup_put sg5-gb judge GO "$h4" 04:30 1 "$sup_n" "$rule"
sup_put sg5-z judge NO-GO "$h4" 04:40 1 "nogo-cause: ci"
sup_refused "SG5 a still later NO-GO overturns the ruled GO"
sup_put sg5-gc judge GO "$h4" 04:50 1 "$sup_n" "$(sup_of sg5-z)"
sup_refused "SG5 a GO past the later NO-GO does not lend its force to the older ruled GO"
sup_put sg5-gd judge GO "$h4" 04:55 1 "$sup_n" "$(sup_of sg5-z)" "$rule"
sup_taken sg5-gd/judge "SG5 one GO that supersedes both and carries the ruling is taken"

sup_branch sg6
sup_put sg6-ga judge GO "$h4" 04:20 1 "$sup_n"
sup_put sg6-gb judge GO "$h3" 04:30 1 "$sup_n" "$rule"
sup_refused "SG6 a ruled GO at another head is refused"

sup_branch sg7
sup_put sg7-ga judge GO "$h4" 04:20 1 "$sup_n"
sup_put sg7-gb judge GO "$h4" 04:30 1 "$sup_n"
{ sed '$d' "$sup_dir/sg7-gb/judge.md"; printf '%s\n' "$rule"; tail -n 1 "$sup_dir/sg7-gb/judge.md"; } > "$tmp/forged" && mv "$tmp/forged" "$sup_dir/sg7-gb/judge.md"
sup_refused "SG7 a ruling added after the signature is refused"

sup_branch sg8 "note: no cause"
sup_put sg8-ga judge GO "$h4" 04:20 1 "$sup_n"
sup_put sg8-gb judge GO "$h4" 04:30 1 "$sup_n" "$rule"
sup_refused "SG8 a NO-GO for a defect is never superseded"

sup_branch sg9
sup_put sg9-ga judge GO "$h4" 04:20 1 "$sup_n"
sup_put sg9-gb judge GO "$h4" 04:05 1 "$sup_n" "$rule"
sup_refused "SG9 a ruled GO older than the NO-GO is refused"

sup_branch sg10
sup_put sg10-g old GO "$h4" 04:20 1 "$sup_n" "$rule"
sup_put sg10-g new GO "$h4" 04:30 1 "$sup_n"
sup_refused "SG10 in one folder only the newest GO speaks"

sup_branch sg11
sup_put sg11-ga judge GO "$h4" 04:20 1 "$sup_n"
sup_put sg11-gb judge GO "$h4" 04:30 2 "$sup_n" "$rule"
sup_refused "SG11 a ruled GO for another PR is refused"

sup_branch sg12
printf '3\n' > "$rdir/$gb.round"
amend "$h1" c-1 --set pre_existing=true
sup_put sg12-ga judge GO "$h4" 04:20 1 "branch: feat/other" "$sup_n"
sup_refused "SG12 past the cap a superseding GO bound to another branch is refused"
sup_put sg12-gb judge GO "$h4" 04:30 1 "$sup_n"
sup_taken sg12-gb/judge "SG12 past the cap a later superseding GO of this branch is taken"

for sup_o in sg13:a sg14:z; do
    sup_b="${sup_o%:*}" sup_p="${sup_o#*:}"
    sup_branch "$sup_b"
    sup_put "$sup_b-$sup_p" judge NO-GO "$h4" 04:10 2 "nogo-cause: ci"
    sup_put "$sup_b-go2" judge GO "$h4" 04:20 2 "$(sup_of "$sup_b-$sup_p")"
    sup_put "$sup_b-go1" judge GO "$h4" 04:30 1 "$sup_n" "$rule"
    sup_refused "SG13 a NO-GO of another PR at this head refuses, folder $sup_p"
    assert_has "$err" "is not a judge GO bound to" "SG13 names the GO of the other PR, folder $sup_p"
done

sup_branch sg15
sup_put sg15-ga judge GO "$h4" 04:20 1 "$sup_n"
sup_put sg15-gb judge GO "$h4" 04:30 1 "branch: feat/other" "$sup_n"
mv "$sup_dir/sg15-gb/judge.md" "$tmp/sg15-new.md"
sup_put sg15-gb judge GO "$h4" 04:25 1 "$rule"
mkdir -p "$tmp/swap-bin"
cat > "$tmp/swap-bin/grep" <<'STUB'
#!/usr/bin/env bash
"$SWAP_GREP" "$@"; rc=$?
case "$*" in '-E ^repeat-ruling: '*) [ "$rc" -ne 0 ] || [ ! -f "$SWAP_NEW" ] || mv -f "$SWAP_NEW" "$SWAP_OLD" ;; esac
exit "$rc"
STUB
chmod +x "$tmp/swap-bin/grep"
SWAP_GREP="$(command -v grep)" SWAP_NEW="$tmp/sg15-new.md" SWAP_OLD="$sup_dir/sg15-gb/judge.md" PATH="$tmp/swap-bin:$PATH" \
    sup_refused "SG15 a GO rewritten during the read does not join the old ruling to the new supersedes line"
assert_eq "$(test -e "$tmp/sg15-new.md" && echo unused)" "" "SG15 the rewrite took place"

cat > "$fx/scripts/lib/verify-judge-route.mjs" <<'STUB'
if (process.argv[2] === 'ffffffffffff') {
  console.error('fixture: unknown route');
  process.exit(1);
}
STUB
or_read() { printf '{"kind":"avail","branch":"%s","head":"%s","model":"%s","status":"ok"%s}\n' "$1" "$2" "${3:-codex}" "${4:-}" >> "$ledger"; }
or_paper() { sup_put "$1" judge GO "$h4" 04:20 1 "branch: $gb" "effort: ${or_effort:-high}" "${or_noroute:-route_id: ${or_route:-0123456789ab}}" "" "${@:2}"; }
or_refused() {
    jgo "$h4"
    assert_eq "$rc:$out" "1:" "$2 (err: $err)"
    assert_has "$err" "$1" "$2: names why"
    assert_has "$err" "has run 1 of 3 full rounds - run /pr-check, a judge GO does not replace an available round" "$2: keeps today's refusal"
    assert_eq "$(judge_rows)" 0 "$2: no judge-go row"
}

mkbranch or1
state 1 "$h3"
or_old=feat/or1-old
or_read "$or_old" "$h1"; or_read "$or_old" "$h2"
or_1="outside-reading: $h1 $or_old" or_2="outside-reading: $h2 $or_old" or_3="outside-reading: $h3 $gb"
or_paper or1-a "$or_1" "$or_2"
or_refused "or1-a/judge: 2 different head(s)" "OR1 two readings are refused"
or_paper or1-b "$or_1" "$or_2" "outside-reading: $h2 $gb"
or_refused "or1-b/judge: 2 different head(s)" "OR2 one head named twice counts once"
or_paper or1-c "$or_1" "$or_2" "outside-reading: $h4 $gb"
or_refused "or1-c/judge: the ledger holds no outside reading at $h4" "OR3 a head nobody read is refused"
or_paper or1-d "$or_1" "$or_2" "outside-reading: $h3 $or_old"
or_refused "or1-d/judge: the ledger holds no outside reading at $h3 under $or_old" "OR4 a reading under another name than the one named is refused"
or_read feat/or1-carry "$h3" codex ",\"detail\":\"trivial-descendant of reviewed head $h2 (carried by clear-cr-marker)\""
or_paper or1-e "$or_1" "$or_2" "outside-reading: $h3 feat/or1-carry"
or_refused "or1-e/judge: the ledger holds no outside reading at $h3 under feat/or1-carry" "OR5 a carried reading is refused"
or_read feat/or1-floor "$h3" claude-floor
or_paper or1-f "$or_1" "$or_2" "outside-reading: $h3 feat/or1-floor"
or_refused "or1-f/judge: the ledger holds no outside reading at $h3 under feat/or1-floor" "OR6 a floor reading is refused"
or_read feat/or1-rabbit "$h3" coderabbit
or_paper or1-o "$or_1" "$or_2" "outside-reading: $h3 feat/or1-rabbit"
or_refused "or1-o/judge: the ledger holds no outside reading at $h3 under feat/or1-rabbit" "OR25 a CodeRabbit reading is refused"
or_read feat/or1-self "$h3" claude
or_paper or1-p "$or_1" "$or_2" "outside-reading: $h3 feat/or1-self"
or_refused "or1-p/judge: the ledger holds no outside reading at $h3 under feat/or1-self" "OR25 the session's own claude row is refused"
or_read feat/or1-lost "$base"
printf '{"kind":"avail","branch":"feat/or1-lost-cut","head":"%s","model":"codex","status":"unavailable","reason":"Record-Failed"}\n' "$base" >> "$ledger"
or_paper or1-m "$or_1" "$or_2" "outside-reading: $base feat/or1-lost"
or_refused "or1-m/judge: the ledger holds no outside reading at $base under feat/or1-lost" "OR19 a reading withdrawn under another name is refused"
printf '{"kind":"avail","branch":"feat/or1-cert-cut","head":"%s","model":"codex","status":"unavailable","reason":"Certify-Refused"}\n' "$base" >> "$ledger"
or_read feat/or1-cert "$base"
or_paper or1-n "$or_1" "$or_2" "outside-reading: $base feat/or1-cert"
or_refused "or1-n/judge: the reading at $base under feat/or1-cert was not certified" "OR20 a reading not certified under another name is refused"
or_paper or1-g "$or_1" "$or_2" "outside-reading: ${h3:0:8} $gb"
or_refused "or1-g/judge: a line is not of the form" "OR7 a short head is refused"
or_effort=medium or_paper or1-h "$or_1" "$or_2" "$or_3"
or_refused "or1-h/judge names outside readings but its judge did not read at high effort" "OR8 a judge at medium effort is refused"
or_noroute="note:none" or_paper or1-i "$or_1" "$or_2" "$or_3"
or_refused "or1-i/judge names outside readings but carries no route_id" "OR9 a paper without a route is refused"
or_route=ffffffffffff or_paper or1-j "$or_1" "$or_2" "$or_3"
or_refused "or1-j/judge names outside readings but its route does not hold" "OR10 a route that does not hold is refused"
or_paper or1-k "$or_1" "$or_2" "$or_3"
printf 'one more line\n' >> "$sup_dir/or1-k/judge.md"
or_refused "has run 1 of 3" "OR11 a paper changed after the signature is refused"
flag "$h2" or-imp imp
{
    printf '{"kind":"finding","branch":"%s","head":"%s","model":"codex","finding_id":"or-push","severity":"imp","verdict":"pushback","file":"lib/a.sh"}\n' "$or_old" "$h1"
    printf '{"kind":"finding","branch":"feat/or1-third","head":"%s","model":"codex","finding_id":"or-third","severity":"imp","verdict":"","file":"lib/a.sh"}\n' "$h2"
    printf '{"kind":"finding","branch":"feat/or1-elsewhere","head":"%s","model":"codex","finding_id":"or-tip","severity":"crit","verdict":"","file":"lib/a.sh"}\n' "$h4"
    printf '{"kind":"finding","branch":"%s","head":"%s","model":"codex","finding_id":"or-def","severity":"imp","verdict":"deferred","file":"lib/a.sh"}\n' "$or_old" "$h1"
} >> "$ledger"
or_paper or1-l "$or_1" "$or_2" "$or_3"
or_refused "or-imp@${h2:0:8}, or-push@${h1:0:8}, or-third@${h2:0:8}, or-tip@${h4:0:8}" "OR12 open serious findings, one a pushback, one under a name the paper leaves out and one at the tip, refuse"
assert_has "$err" "or-def@${h1:0:8}" "OR26 a deferral without ticket or reason is open"
amend "$h2" or-imp --set verdict=fixed
la amend --branch "$or_old" --head "$h1" --id or-push --set verdict=deferred --set deferred_to=DEMO-1 --set reason_code=post-cap --set fu_class=hardening --set fu_why=no-check --set class=new:fixture-gap --reason fixture
la amend --branch feat/or1-elsewhere --head "$h4" --id or-tip --set verdict=fixed --reason fixture
la amend --branch feat/or1-third --head "$h2" --id or-third --set verdict=fixed --reason fixture
la amend --branch "$or_old" --head "$h1" --id or-def --set verdict=fixed --reason fixture
or_avail="$(grep -c '"kind":"avail"' "$ledger")"
jgo "$h4"
assert_eq "$rc:$out" "0:or1-l/judge" "OR13 three readings, two under an old name, are taken (err: $err)"
assert_eq "$(jq -c --arg b "$gb" 'select(.kind=="judge-go" and .branch==$b) | .outside_readings' "$ledger")" "[\"$h1\",\"$h2\",\"$h3\"]" "OR13 the judge-go row names the three heads"
assert_eq "$(sread round):$(grep -c '"kind":"avail"' "$ledger")" "1:$or_avail" "OR13 the counter stays and no reading is written"
commit lib/a.sh five
jgo "$h"
assert_eq "$rc:$out" "1:" "OR14 the same paper does not cover the next commit (err: $err)"

mkbranch or2-old
gb=feat/or2
git checkout -q -b "$gb" "$base"
commit lib/a.sh anew
h4="$h"
git push -q origin "$gb"
marker
clear_marker
assert_eq "$rc:$(marked)" "14:kept" "OR15 control: a branch cut anew with no paper keeps its marker (out: $out)"
or_paper or2-a "outside-reading: $h1 feat/or2-old" "outside-reading: $h2 feat/or2-old"
clear_marker
assert_eq "$rc:$(marked)" "14:kept" "OR15 two readings keep the marker (out: $out)"
or_paper or2-n "outside-reading: $h1 feat/or2-old" "outside-reading: $h2 feat/or2-old" "outside-reading: $h3 feat/or2-old" "same-work: $h1 same diff" "same-work: $h2 same diff"
jgo "$h4"
assert_eq "$rc:$out" "1:" "OR16 a head outside the tip that no same-work line names is refused (err: $err)"
assert_has "$err" "or2-n/judge: $h3 lies outside the final head" "OR16 the refusal names that head"
or_paper or2-b "outside-reading: $h1 feat/or2-old" "outside-reading: $h2 feat/or2-old" "outside-reading: $h3 feat/or2-old" "same-work: $h1 same diff" "same-work: $h2 same diff" "same-work: $h3 same diff"
clear_marker
assert_eq "$rc:$(marked)" "0:cleared" "OR17 a branch cut anew clears on the paper that names its three readings (out: $out)"
assert_eq "$(grep '"kind":"avail"' "$ledger" | grep -c "\"head\":\"$h4\"")" 0 "OR21 a clear on heads outside the tip writes no reading"
state 1 "$h3"
marker
clear_marker
assert_eq "$rc:$(marked)" "0:cleared" "OR18 and so with a reviewed head that lies outside the tip (out: $out)"
state 3 "$h3"
jgo "$h4"
assert_eq "$rc:$out" "0:or2-b/judge" "OR22 three counted rounds whose head lies outside the tip are taken with the named readings (err: $err)"
mkbranch or3
git push -q origin "$gb"
or_paper or3-a "outside-reading: $h1 $gb" "outside-reading: $h2 $gb" "outside-reading: $h3 $gb"
or_avail="$(grep -c '"kind":"avail"' "$ledger")"
for or_n in first second; do
    marker
    clear_marker
    assert_eq "$rc:$(marked)" "0:cleared" "OR23 the $or_n clear at one tip answers alike (out: $out)"
done
assert_eq "$(grep -c '"kind":"avail"' "$ledger")" "$or_avail" "OR24 a clear on named heads inside the tip writes no reading"

awk '/^writer_session_line_ok\(\)/,/^}/' "$RR" > "$tmp/ok.sh"
awk '/^const writerOk = /,/^};/' "$RR" > "$tmp/ok.js"
# shellcheck source=../lib/t3-thread-id.sh
# shellcheck disable=SC1091
. "$HERE/../lib/t3-thread-id.sh"
# shellcheck disable=SC1091
. "$tmp/ok.sh"
long="a$(printf '%0255d' 0)"
for row in "0|abc-123" "1|" "1|a b" "1|a:b" "0|t3:$t3id" "0|t3:$long" "1|t3:${long}0" "1|t3:" "1|t3:-a" "1|t3:a..b" \
        "1|t3:a%2eb" "1|t3:a%2Fb" "1|t3:a%5Cb" "1|t3:a%00b" "1|t3:a%zz" "1|t3:a%" "1|t3:a/b" "1|t3:a b"; do
    want="${row%%|*}" line="writer-session: ${row#*|}"
    writer_session_line_ok "$line"; sh_rc=$?
    node -e "$(cat "$tmp/ok.js")"'
process.exit(writerOk(process.argv[1]) ? 0 : 3);' "$line"; js_rc=$?
    assert_eq "$sh_rc$js_rc" "$want$((want * 3))" "T4 bash and node agree on '${line:0:60}'"
done

if [ "$fails" -eq 0 ]; then
    printf 'all passed\n'
    exit 0
fi
printf '%s failure(s)\n' "$fails" >&2
exit 1
