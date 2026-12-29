#!/usr/bin/env bash
# test-gh-quota.sh — scripts/lib/gh-quota.sh: the quota read, the scan gate, the
# one line, the blocked marker, the rate-limit rule and the bucket rule.
# Hermetic: a stub gh on PATH answers per token ($STUB_MAIN / $STUB_READ) and
# logs every call; HOME and HIMMEL_QUOTA_DIR are scratch.
# shellcheck disable=SC2015,SC2016  # `[ cond ] && pass || fail`: pass() cannot fail; stub bodies expand at run time
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
LIB="$HERE/gh-quota.sh"
FIX="$REPO/scripts/handover/chief-kit/testdata/quota"
W="$(mktemp -d "${TMPDIR:-/tmp}/gh-quota-test.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi; }
has() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1 (no '$2' in '$3')" ;; esac; }
lacks() { case "$3" in *"$2"*) fail "$1 (found '$2' in '$3')" ;; *) pass "$1" ;; esac; }

READTOK=ghp_QUOTAREAD0123456789
READTOK2=ghp_QUOTAREAD2_0123456789
mkdir -p "$W/root2"
printf 'himmel_github_token_vm2=%s\nhimmel_github_token_vm=%s\n' "$READTOK" "$READTOK2" > "$W/root2/.env"
printf '#!/usr/bin/env bash\necho "$1" >> "$SLEEP_LOG"\n' > "$W/nosleep"
chmod +x "$W/nosleep"
mkdir -p "$W/bin" "$W/home" "$W/root" "$W/emptyroot" "$W/ghcfg"
printf 'himmel_github_token_vm2=%s\n' "$READTOK" > "$W/root/.env"
: > "$W/emptyroot/.env"
cat > "$W/bin/gh" <<'STUB'
#!/usr/bin/env bash
if [ "${STUB_SCAN:-}" = 1 ]; then
    for _n in $(compgen -e); do
        [ "$_n" != GH_TOKEN ] || continue
        case "${!_n}" in *ghp_QUOTAREAD0123456789*|*ghp_QUOTAREAD2_0123456789*) printf '%s\n' "$_n" >> "$STUB_SCAN_FILE" ;; esac
    done
fi
if [ "${GH_TOKEN:-}" = ghp_QUOTAREAD0123456789 ]; then who=read; mode="${STUB_READ:-ok}"; elif [ "${GH_TOKEN:-}" = ghp_QUOTAREAD2_0123456789 ]; then who=read2; mode="${STUB_READ2:-ok}"; else who=main; mode="${STUB_MAIN:-ok}"; fi
printf '%s %s\n' "$who" "$*" >> "$STUB_LOG"
now=$(date +%s)
rem=4000; reset=$((now + 1800)); extra=""
case "$mode" in
    hung) exec sleep 30 ;;
    unreadable) echo "gh: HTTP 502: Bad Gateway" >&2; exit 1 ;;
    at) rem="$STUB_REM" ;;
    low) rem=100 ;;
    out) rem=0 ;;
    out-soon) rem=0; reset=$((now + 5)) ;;
    band) rem=300; reset=$((now + 5)) ;;
    reset-past) rem=0; reset=$((now - 3600)) ;;
    reset-absent) rem=0; reset="" ;;
    reset-absurd) rem=0; reset=4102444800 ;;
    secondary) rem=10; extra="Retry-After: 60" ;;
    secondary-high) rem=4000; extra="Retry-After: 60" ;;
esac
case " $* " in
    *" -i "*)
        printf 'HTTP/2.0 200 OK\r\nX-Ratelimit-Limit: 5000\r\nX-Ratelimit-Remaining: %s\r\n' "$rem"
        [ -z "$reset" ] || printf 'X-Ratelimit-Reset: %s\r\n' "$reset"
        [ -z "$extra" ] || printf '%s\r\n' "$extra"
        printf '\r\n{}\n' ;;
esac
case "$mode" in
    out|out-soon|reset-*) echo "GraphQL: API rate limit already exceeded for user ID 1." >&2; exit 1 ;;
    secondary|secondary-high) echo "gh: You have exceeded a secondary rate limit." >&2; exit 1 ;;
esac
exit 0
STUB
chmod +x "$W/bin/gh"
export PATH="$W/bin:$PATH" HOME="$W/home" GH_CONFIG_DIR="$W/ghcfg" HIMMEL_SECRETS_KEYRING=off \
    STUB_LOG="$W/gh.log" GH_READ_ENV_ROOT="$W/root" GHQ_PROBE_TIMEOUT=2
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 himmel_github_token_vm CREDENTIALS_DIRECTORY GHQ_SCAN_FLOOR GHQ_GH_CMD GH_BUDGET_FLOOR GH_BUDGET_PREFLIGHT
: > "$STUB_LOG"

# shellcheck source=scripts/lib/gh-quota.sh
. "$LIB"

fresh() { export HIMMEL_QUOTA_DIR="$W/q.$1"; rm -rf "$HIMMEL_QUOTA_DIR"; : > "$STUB_LOG"; }
row() { awk -F'\t' -v t="$1" -v b="$2" '$1 == t && $2 == b { print $3 " " $7 }' "$HIMMEL_QUOTA_DIR/quota.tsv" 2>/dev/null; }

fresh healthy
ghq_refresh
check "R1 four rows, one per token and bucket" "4" "$(grep -c . "$HIMMEL_QUOTA_DIR/quota.tsv" 2>/dev/null)"
check "R1b main graphql row" "4000 ok" "$(row main graphql)"
check "R1c read core row" "4000 ok" "$(row read core)"
check "R1d probes: GraphQL by rateLimit, core by a real api -i user" "main api -i graphql -f query={rateLimit{remaining}}|main api -i user|read api -i graphql -f query={rateLimit{remaining}}|read api -i user" "$(tr '\n' '|' < "$STUB_LOG" | sed 's/|$//')"
: > "$STUB_LOG"
ghq_refresh
check "R2 a refresh under 170 s old makes no call" "" "$(cat "$STUB_LOG")"
awk -F'\t' -v OFS='\t' '{ $6 = $6 - 200; print }' "$HIMMEL_QUOTA_DIR/quota.tsv" > "$W/t" && mv "$W/t" "$HIMMEL_QUOTA_DIR/quota.tsv"
ghq_refresh
check "R3 a stale file is probed again" "4" "$(grep -c . "$STUB_LOG")"
printf 'garbage\n' > "$HIMMEL_QUOTA_DIR/quota.tsv"; : > "$STUB_LOG"
ghq_refresh
check "R4 a corrupt file is probed again" "4" "$(grep -c . "$STUB_LOG")"

fresh readonly
STUB_READ=out ghq_refresh
check "R5 read token refused: its row says refused, not main's number" "0 refused" "$(row read graphql)"
check "R5b main row stays main's" "4000 ok" "$(row main graphql)"
check "R5c no probe went through the router's fallback: one main GraphQL probe" "1" "$(grep -c '^main api -i graphql' "$STUB_LOG")"

fresh notoken
GH_READ_ENV_ROOT="$W/emptyroot" ghq_refresh
check "R6 no read token: main's two rows only" "main main" "$(cut -f1 "$HIMMEL_QUOTA_DIR/quota.tsv" | tr '\n' ' ' | sed 's/ $//')"

fresh hung
t0=$SECONDS
STUB_MAIN=hung STUB_READ=hung ghq_refresh
el=$((SECONDS - t0))
check "R7 a timed-out probe stops the refresh: one call" "1" "$(grep -c . "$STUB_LOG")"
check "R7b the rest are marked timed-out" "4" "$(grep -c 'timed-out$' "$HIMMEL_QUOTA_DIR/quota.tsv")"
check "R7c bounded by one probe timeout" "yes" "$([ "$el" -le 4 ] && echo yes || echo "no:${el}s")"
fresh budget
t0=$SECONDS
STUB_MAIN=hung STUB_READ=hung GHQ_PROBE_TIMEOUT=30 ghq_refresh
el=$((SECONDS - t0))
check "R7d a probe timeout over 20 s is clamped to the refresh's 20 s" "yes" "$([ "$el" -le 22 ] && echo yes || echo "no:${el}s")"

fresh unwritable
mkdir -p "$W/ro" && chmod 500 "$W/ro"
HIMMEL_QUOTA_DIR="$W/ro/q" ghq_refresh
check "R8 an unwritable dir never fails the caller" "0" "$?"
chmod 700 "$W/ro"

fresh pool
GH_READ_ENV_ROOT="$W/root2" ghq_refresh
check "R9 two read tokens: six rows" "6" "$(grep -c . "$HIMMEL_QUOTA_DIR/quota.tsv" 2>/dev/null)"
check "R9b read2 core row" "4000 ok" "$(row read2 core)"

export SLEEP_LOG="$W/sleeps" GH_BUDGET_JITTER_MAX=0
fresh wait-ok
: > "$SLEEP_LOG"
GH_READ_ENV_ROOT="$W/root2" ghq_wait_core 60 "$W/nosleep" 2>/dev/null
check "W1 core healthy: rc 0, no sleep" "0 0 0" "$? $GHQ_CORE_WAITED $(grep -c . "$SLEEP_LOG")"
check "W1b the probe wrote the first token's core row" "4000 ok" "$(row read core)"
fresh wait-one
: > "$SLEEP_LOG"
STUB_MAIN=out STUB_READ=out GH_READ_ENV_ROOT="$W/root2" ghq_wait_core 60 "$W/nosleep" 2>/dev/null
check "W2 one token with budget left ends the wait at once" "0 0 0" "$? $GHQ_CORE_WAITED $(grep -c . "$SLEEP_LOG")"
fresh wait-out
: > "$SLEEP_LOG"
: > "$W/locked-writes"
atomic_write() (
    # shellcheck source=scripts/lib/prim.sh
    . "$HERE/prim.sh" || exit 1
    if [ "$1" = "$HIMMEL_QUOTA_DIR/quota.tsv" ]; then
        if [ "${prim_lock:-}" = "$HIMMEL_QUOTA_DIR/.lock" ] && [ -f "$prim_lock" ]; then
            echo locked >> "$W/locked-writes"
        else
            echo unlocked >> "$W/locked-writes"
        fi
    fi
    atomic_write "$@"
)
STUB_MAIN=out-soon STUB_READ=out-soon STUB_READ2=out-soon GH_READ_ENV_ROOT="$W/root2" ghq_wait_core 60 "$W/nosleep" 2>"$W/werr"
rc=$?
# shellcheck source=scripts/lib/prim.sh
. "$HERE/prim.sh" || exit 1
err=$(cat "$W/werr")
check "W3 every token out, reset in reach: one sleep to the reset, waited" "0 1 1" "$rc $GHQ_CORE_WAITED $(grep -c . "$SLEEP_LOG")"
has "W3a the wait names the REST core bucket" "REST core budget exhausted" "$err"
check "W3b every probe wrote its core row" "0 refused|0 refused|0 refused" "$(row main core)|$(row read core)|$(row read2 core)"
check "W3c all three row writes go through the quota lock" "locked locked locked " "$(tr '\n' ' ' < "$W/locked-writes")"
fresh wait-unknown
: > "$SLEEP_LOG"
STUB_READ=unreadable STUB_READ2=out-soon STUB_MAIN=out-soon GH_READ_ENV_ROOT="$W/root2" ghq_wait_core 60 "$W/nosleep" 2>/dev/null
check "W3d a probe that failed leaves the others undecided: rc 0, no sleep" "0 0 0" "$? $GHQ_CORE_WAITED $(grep -c . "$SLEEP_LOG")"
fresh wait-main
: > "$SLEEP_LOG"
STUB_MAIN=out-soon STUB_READ=ok GH_READ_ENV_ROOT="$W/root2" ghq_wait_core 60 "$W/nosleep" main 2>/dev/null
check "W3e main named: a healthy read token does not end the wait" "0 1 1" "$? $GHQ_CORE_WAITED $(grep -c . "$SLEEP_LOG")"
fresh wait-band
: > "$SLEEP_LOG"
STUB_MAIN=band STUB_READ=band STUB_READ2=band GH_READ_ENV_ROOT="$W/root2" ghq_wait_core 60 "$W/nosleep" 2>/dev/null
check "W3f 300 left is under the scan floor of 500, the park floor: the wait sleeps" "0 1 1" "$? $GHQ_CORE_WAITED $(grep -c . "$SLEEP_LOG")"
fresh wait-far
: > "$SLEEP_LOG"
STUB_MAIN=out STUB_READ=out STUB_READ2=out GH_READ_ENV_ROOT="$W/root2" ghq_wait_core 60 "$W/nosleep" 2>"$W/werr"
rc=$?
err=$(cat "$W/werr")
check "W4 a reset beyond the bound: rc 1, exhausted, no sleep" "1 1 0" "$rc $GHQ_CORE_EXHAUSTED $(grep -c . "$SLEEP_LOG")"
has "W4a the refusal says it will not wait" "not waiting" "$err"
: > "$SLEEP_LOG"; : > "$STUB_LOG"
GH_BUDGET_PREFLIGHT=0 STUB_MAIN=out ghq_wait_core 60 "$W/nosleep" 2>/dev/null
check "W5 GH_BUDGET_PREFLIGHT=0 probes nothing" "0 0" "$? $(grep -c . "$STUB_LOG")"

q1_leg() {
    local aflag=""
    [ "$1" != 1 ] || aflag="-a"
    fresh "q1.$1.$2"; rm -f "$W/q1.scan"
    env GH_READ_ENV_ROOT="$W/root2" STUB_SCAN=1 STUB_SCAN_FILE="$W/q1.scan" ${3:+LEAK_PROBE=$3} \
        bash ${aflag:+"$aflag"} -c '. "$1"; ghq_wait_core 60 "$2" "$3"' _ "$LIB" "$W/nosleep" "$2" 2>/dev/null
    sort -u "$W/q1.scan" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'
}
q1_called() { grep -c "^$1 api -i user" "$STUB_LOG"; }
check "Q1 set -a, read: the probe's gh child sees no token copy" "" "$(q1_leg 1 read)"
check "Q1a the read token's core probe still ran" "1" "$(q1_called read)"
check "Q1b set -a, read2: the same for the second read token" "" "$(q1_leg 1 read2)"
check "Q1c the second read token's core probe still ran" "1" "$(q1_called read2)"
check "Q1d control, no set -a, read: the scan is empty" "" "$(q1_leg 0 read)"
check "Q1d1 and the probe ran" "1" "$(q1_called read)"
check "Q1e control, no set -a, read2: the scan is empty" "" "$(q1_leg 0 read2)"
check "Q1e1 and the probe ran" "1" "$(q1_called read2)"
check "Q1f control: an exported LEAK_PROBE holding the first fixture token is named by the scan" "LEAK_PROBE" "$(q1_leg 0 read "$READTOK")"
check "Q1f1 and the probe ran" "1" "$(q1_called read)"
check "Q1g control: and the second" "LEAK_PROBE" "$(q1_leg 0 read2 "$READTOK2")"
check "Q1g1 and the probe ran" "1" "$(q1_called read2)"

low_rows() {
    : > "$HIMMEL_QUOTA_DIR/quota.tsv"
    local r name rem off now
    now=$(date +%s)
    for r in "$@"; do
        IFS=: read -r name rem off <<< "$r"
        printf '%s\tcore\t%s\t5000\t%s\t%s\tok\n' "$name" "$rem" "$((now + off))" "$now" >> "$HIMMEL_QUOTA_DIR/quota.tsv"
    done
}
fresh core-low
mkdir -p "$HIMMEL_QUOTA_DIR"
ghq_core_low
check "C1 no rows: not low" "1" "$?"
low_rows main:100:600
ghq_core_low
check "C2 the only live row under the floor: low" "0" "$?"
low_rows main:100:600 read:4000:600
ghq_core_low
check "C3 one token with budget left: not low" "1" "$?"
low_rows main:100:-10
ghq_core_low
check "C4 a row whose reset has passed says nothing: not low" "1" "$?"
low_rows main:100:600 read:100:600 read2:100:600
ghq_core_low
check "C5 every live row under the floor: low" "0" "$?"

gate() {
    local out rc
    fresh "gate.$1"
    out=$(STUB_MAIN="$1" ghq_scan_gate main graphql next-dispatchable); rc=$?
    printf '%s|%s' "$rc" "$out"
}
check "G1 healthy: proceed, no line" "0|" "$(gate ok)"
g=$(gate low)
check "G2 under the floor: rc 75" "75" "${g%%|*}"
has "G2b the line names the bucket, token, remaining, floor and caller" "QUOTA-PAUSE github graphql token=main remaining=100 floor=500 reset=" "$g"
has "G2c and says nothing was judged" "caller=next-dispatchable nothing-was-judged" "$g"
has "G2d a future reset is named with its distance" "Z (in " "$g"
for m in reset-past reset-absent reset-absurd; do
    g=$(gate "$m")
    has "G3 $m: paused with reset=unknown" "75|QUOTA-PAUSE github graphql token=main remaining=0 floor=500 reset=unknown" "$g"
done
g=$(gate secondary)
has "G4 Retry-After wins over the reset: about 60 s away" "75|" "$g"
check "G4b the Retry-After distance" "yes" "$(grep -qE '\(in (5[5-9]|60)s\)' <<< "$g" && echo yes || echo "no: $g")"
g=$(gate secondary-high)
has "G4c a refused probe pauses even with points left above the floor" "75|QUOTA-PAUSE github graphql token=main remaining=4000 floor=500" "$g"
g=$(gate hung)
check "G5 a timed-out probe pauses with the stall line" "75|GH-STALL github read timed out after 2s token=main caller=next-dispatchable nothing-was-judged" "$g"
check "G6 a fast unreadable probe proceeds" "0|" "$(gate unreadable)"
fresh floor
check "G7 GHQ_SCAN_FLOOR moves the floor" "0" "$(STUB_MAIN=low GHQ_SCAN_FLOOR=50 ghq_scan_gate main graphql x >/dev/null; echo $?)"
fresh absentrow
GH_READ_ENV_ROOT="$W/emptyroot" ghq_scan_gate read graphql x >/dev/null
check "G8 no read row (no read token): proceed" "0" "$?"

asks_rate_limit() { grep -qE '(^| )api rate_limit( |$)|/rate_limit' "$1"; }
: > "$W/all.log"
for m in ok low out hung unreadable reset-past reset-absent reset-absurd secondary; do
    fresh "i9.$m"
    STUB_MAIN=$m STUB_READ=$m ghq_scan_gate main graphql x >/dev/null
    STUB_MAIN=$m STUB_READ=$m ghq_scan_gate read core x >/dev/null
    cat "$STUB_LOG" >> "$W/all.log"
done
check "I9 no mode ever calls gh api rate_limit" "no" "$(asks_rate_limit "$W/all.log" && echo yes || echo no)"
printf 'main api rate_limit --jq .resources\n' > "$W/bad.log"
check "I9b control: a caller that asks rate_limit is caught" "yes" "$(asks_rate_limit "$W/bad.log" && echo yes || echo no)"

graphql_both() {
    local s r w
    export STUB_MAIN=at STUB_REM="$1" SLEEP_LOG="$W/agree.sleeps"
    fresh agree
    ghq_scan_gate main graphql x >/dev/null; s=$?
    ghb_wait_for_budget 0 "$W/nosleep" >/dev/null 2>&1; r=$?; w=$GHB_WAITED
    unset STUB_MAIN STUB_REM
    printf '%s %s %s' "$s" "$r" "$w"
}
core_all() {
    local s w l
    export GH_READ_ENV_ROOT="$W/emptyroot" STUB_MAIN=at STUB_REM="$1" SLEEP_LOG="$W/agree.sleeps"
    fresh agree-core
    ghq_scan_gate main core x >/dev/null; s=$?
    ghq_core_low; l=$?
    ghq_wait_core 0 "$W/nosleep" main >/dev/null 2>&1; w=$GHQ_CORE_WAITED
    export GH_READ_ENV_ROOT="$W/root"
    unset STUB_MAIN STUB_REM
    printf '%s %s %s' "$s" "$l" "$w"
}
check "A1 graphql 499: scan pauses and the budget waits" "75 0 1" "$(graphql_both 499)"
check "A2 graphql 500: both proceed" "0 0 0" "$(graphql_both 500)"
check "A3 graphql 501: both proceed" "0 0 0" "$(graphql_both 501)"
check "A4 GH_BUDGET_FLOOR moves both, just under" "75 0 1" "$(GH_BUDGET_FLOOR=400 graphql_both 399)"
check "A5 GH_BUDGET_FLOOR moves both, at" "0 0 0" "$(GH_BUDGET_FLOOR=400 graphql_both 400)"
check "A6 GH_BUDGET_FLOOR moves both, just over" "0 0 0" "$(GH_BUDGET_FLOOR=400 graphql_both 401)"
check "A7 GHQ_SCAN_FLOOR moves both, just under" "75 0 1" "$(GHQ_SCAN_FLOOR=50 graphql_both 49)"
check "A8 GHQ_SCAN_FLOOR moves both, at" "0 0 0" "$(GHQ_SCAN_FLOOR=50 graphql_both 50)"
check "A9 core 499: the gate pauses, core is low, the wait sleeps" "75 0 1" "$(core_all 499)"
check "A10 core 500: all proceed" "0 1 0" "$(core_all 500)"
check "A11 core 501: all proceed" "0 1 0" "$(core_all 501)"
check "A12 GH_BUDGET_FLOOR is the GraphQL floor only" "75 0 1" "$(GH_BUDGET_FLOOR=100 core_all 499)"

for v in abc 5x -1 " "; do
    check "N1 GHQ_SCAN_FLOOR='$v' is no number: both buckets fall back to 500" "500 500" "$(GHQ_SCAN_FLOOR=$v ghq_floor graphql) $(GHQ_SCAN_FLOOR=$v ghq_floor core)"
    check "N2 GH_BUDGET_FLOOR='$v' is no number: GraphQL falls back to 500, not to GHQ_SCAN_FLOOR" "500 300" "$(GHQ_SCAN_FLOOR=300 GH_BUDGET_FLOOR=$v ghq_floor graphql) $(GHQ_SCAN_FLOOR=300 GH_BUDGET_FLOOR=$v ghq_floor core)"
done
check "N3 an empty GH_BUDGET_FLOOR is unset: GHQ_SCAN_FLOOR stands" "300" "$(GHQ_SCAN_FLOOR=300 GH_BUDGET_FLOOR='' ghq_floor graphql)"

KIT="$REPO/scripts/handover/chief-kit"
# shellcheck disable=SC2030,SC2031,SC2034  # the evaluated tick text reads tick_deadline; the stub env stays in this subshell
tick_agree() (
    export STUB_MAIN=at STUB_REM="$1"
    fresh tick
    s=0; ghq_scan_gate main graphql x >/dev/null || s=$?
    tick_deadline=999999 quota_items=unread
    eval "$(sed -n '/^quota_items=""$/,/^from_docs=""$/{s/\$HERE/$KIT/g;p;}' "$KIT/tick.sh")"
    printf '%s %s' "$s" "$(printf '%s' "$quota_items" | tr ',' '\n' | sed 's/:.*//' | paste -sd, -)"
)
check "T1 GH_BUDGET_FLOOR=1000 at 700: the scan gate pauses and the tick lists the bucket" "75 main.graphql" "$(GH_BUDGET_FLOOR=1000 tick_agree 700)"
check "T2 GH_BUDGET_FLOOR=300 at 400: the scan gate proceeds and the tick lists only core" "0 main.core" "$(GH_BUDGET_FLOOR=300 tick_agree 400)"
check "T3 no override at 499: the tick lists both buckets" "75 main.graphql,main.core" "$(tick_agree 499)"
check "T4 no override at 500: it lists neither" "0 " "$(tick_agree 500)"
spells() { (cd "$1" && grep -rlE '(GHQ_SCAN|GH_BUDGET|CR_RECORDER)_FLOOR:?[-=][0-9]' --include='*.sh' --exclude='test-*' --exclude-dir=node_modules --exclude-dir=drivers . | sort | tr '\n' ' '); }
check "F1 only gh-quota.sh spells a default for the quota floor" "./lib/gh-quota.sh " "$(spells "$REPO/scripts")"
mkdir -p "$W/spell"
printf '%s\n' 'floor="${GHQ_SCAN_FLOOR:-500}"' > "$W/spell/copy.sh"
check "F1 control: a script that spells it is caught" "./copy.sh " "$(spells "$W/spell")"

fresh line
STUB_MAIN=out ghq_refresh
check "L1 a gate's line omits a row older than its refusal, and any floor" "QUOTA-PAUSE github graphql token=main caller=go.sh nothing-was-judged" "$(ghq_line main graphql scripts/handover/chief-kit/go.sh rate-limit $(( $(date +%s) + 5 )))"
has "L2 a gate's line names a row observed after its refusal" "QUOTA-PAUSE github graphql token=main remaining=0 reset=" "$(ghq_line main graphql go.sh rate-limit 1)"
lacks "L2b and never a floor" "floor=" "$(ghq_line main graphql go.sh rate-limit 1)"
check "L3 the stall line" "GH-STALL github read timed out after 120s token=read caller=ready-check nothing-was-judged" "$(ghq_line read graphql ready-check stall)"

payload() { grep -v '^# ' "$1"; }
for f in 55498a23-F1 32a082f4-F2 c5d6911e-F3; do
    if [ -f "$FIX/$f.txt" ]; then
        check "C1 fixture $f reads as a rate limit" "yes" "$(ghq_is_rate_limited "$(payload "$FIX/$f.txt")" && echo yes || echo no)"
    else
        fail "C1 fixture $f is missing"
    fi
done
for s in "RATE_LIMITED" "You have exceeded a secondary rate limit" "abuse detection mechanism"; do
    check "C2 '$s' is a rate limit" "yes" "$(ghq_is_rate_limited "$s" && echo yes || echo no)"
done
out=$( { echo "body: fix the API rate limit exceeded false finding"; echo "gh: HTTP 404: Not Found" >&2; } 2>"$W/err")
check "C3 control: 'rate limit' on stdout with an unrelated stderr reads no" "no" "$(ghq_is_rate_limited "$(cat "$W/err")" && echo yes || echo no)"
has "C3b (the stdout did carry the phrase)" "rate limit" "$out"
check "C4 control: an unrelated failure reads no" "no" "$(ghq_is_rate_limited "gh: HTTP 502: Bad Gateway" && echo yes || echo no)"
check "C5 gh-graphql-budget.sh delegates" "yes no" "$(ghb_is_rate_limited "RATE_LIMITED" && echo yes || echo no) $(ghb_is_rate_limited "HTTP 502" && echo yes || echo no)"

for c in "graphql:pr view 12 --json state" "core:pr diff 12" "core:run view 5 --log" "graphql:api graphql -f query=x" \
         "core:api repos/o/r/pulls" "graphql:repo view --json name" "graphql:issue list" "core:run list"; do
    want="${c%%:*}"; args="${c#*:}"
    # shellcheck disable=SC2086
    check "B1 '$args' spends $want" "$want" "$(ghq_bucket_of $args)"
done
check "B2 router callers ride read,main" "read,main read,main" "$(ghq_routes ready-check) $(ghq_routes scripts/check-ci.sh)"
check "B2b T11: cr-disposition, the dispatcher and ticket-status ride read,main" "read,main read,main read,main read,main" \
    "$(ghq_routes cr-disposition) $(ghq_routes scripts/handover/chief-kit/cr-disposition.sh) $(ghq_routes next-dispatchable) $(ghq_routes ticket-status)"
check "B2c a scan the table does not name rides main" "main" "$(ghq_routes pr-stall)"
check "B3 T11: the dispatcher's scan gate reads the read token's row" "read" "$(ghq_scan_token next-dispatchable 2>/dev/null)"
check "B3b T11: so does ticket-status's" "read" "$(ghq_scan_token ticket-status 2>/dev/null)"
check "B3c RED control: with no read token configured the gate reads main's, as today" "main" "$(GH_READ_ENV_ROOT="$W/emptyroot" ghq_scan_token next-dispatchable 2>/dev/null)"
check "B3d a main-only scan reads main's row with a read token present" "main" "$(ghq_scan_token pr-stall 2>/dev/null)"

fresh mark
GHQ_REPO=o/r ghq_mark_blocked branch-docs/x unknown check-ci graphql rate-limit
mf="$HIMMEL_QUOTA_DIR/blocked/branch-docs%2Fx.unknown"
check "M1 a slashed branch is stored with %2F" "yes" "$([ -f "$mf" ] && echo yes || ls -R "$HIMMEL_QUOTA_DIR")"
has "M1b fields" "repo=o/r
caller=check-ci
buckets=graphql
routes=main,read
reason=rate-limit
first_epoch=" "$(cat "$mf" 2>/dev/null)"
sed 's/^first_epoch=.*/first_epoch=1000/' "$mf" > "$W/m" && cat "$W/m" > "$mf"
printf 'back_epoch=2000\n' >> "$mf"
ghq_mark_blocked branch-docs/x unknown cr-disposition core stall
has "M2 a second writer keeps first_epoch" "first_epoch=1000" "$(cat "$mf")"
has "M2b and unions buckets" "buckets=core,graphql" "$(cat "$mf")"
has "M2c a rate limit is not narrowed to a stall" "reason=rate-limit" "$(cat "$mf")"
lacks "M2d a new refusal drops back_epoch" "back_epoch" "$(cat "$mf")"
for i in 1 2 3 4 5 6 7 8; do
    if [ $((i % 2)) -eq 0 ]; then
        GHQ_REPO=o/r ghq_mark_blocked 77 headx check-ci graphql rate-limit &
    else
        GHQ_REPO=o/r ghq_mark_blocked 77 headx cr-disposition core stall &
    fi
done
wait
has "M5 eight concurrent writers keep every bucket" "buckets=core,graphql" "$(cat "$HIMMEL_QUOTA_DIR/blocked/77.headx" 2>/dev/null)"
has "M5b and every route" "routes=main,read" "$(cat "$HIMMEL_QUOTA_DIR/blocked/77.headx" 2>/dev/null)"
ghq_mark_blocked 42 abc123 ready-check graphql usage
check "M3 control: a reason that is not rate-limit or stall writes nothing" "no" "$([ -e "$HIMMEL_QUOTA_DIR/blocked/42.abc123" ] && echo yes || echo no)"
HIMMEL_QUOTA_DIR="$W/ro/q2" ghq_mark_blocked 42 abc123 ready-check graphql stall
rc=$?
chmod 500 "$W/ro"
HIMMEL_QUOTA_DIR="$W/ro/q3" ghq_mark_blocked 42 abc123 ready-check graphql stall
check "M4 an unwritable dir never fails the caller" "0 0" "$rc $?"
chmod 700 "$W/ro"

check "H1 nothing was written under the scratch HOME's live quota path" "no" "$([ -e "$HOME/.himmel/state/quota" ] && echo yes || echo no)"

names_i1() {
    grep -oE 'ghq_read|ghq_scan_gate|ghq_refresh|prs_row|prs_list|quota\.tsv' "$1" 2>/dev/null | sort -u | tr '\n' ' '
}
GATES_I1="scripts/handover/chief-kit/ready-check.sh scripts/handover/chief-kit/go.sh scripts/handover/chief-kit/cr-disposition.sh scripts/handover/merge-on-green.sh scripts/check-ci.sh scripts/lib/gh-ci-cache.sh scripts/lib/check-ci-watch.sh"
for g_i1 in $GATES_I1; do
    if [ -f "$REPO/$g_i1" ]; then
        check "I1 $g_i1 names none of the quota readers" "" "$(names_i1 "$REPO/$g_i1")"
    else
        fail "I1 $g_i1 is missing, so the lint cannot read it"
    fi
done
printf '%s\n' '. gh-quota.sh; ghq_scan_gate main graphql x' > "$W/i1-bad.sh"
check "I1 control: a gate that names ghq_scan_gate is caught" "ghq_scan_gate " "$(names_i1 "$W/i1-bad.sh")"
printf '%s\n' 'cat "$HIMMEL_QUOTA_DIR/quota.tsv"' > "$W/i1-bad2.sh"
check "I1 control: a gate that names quota.tsv is caught" "quota.tsv " "$(names_i1 "$W/i1-bad2.sh")"
K_MAP="map""file"; K_READ="read""array"; K_LOCK="f""lock"; K_ASSOC="declare"" -A"; K_DATE="date"" -d"
lint32() {
    grep -vE '^[[:space:]]*#' "$1" | grep -oE "(^|[^[:alnum:]_])($K_MAP|$K_READ|$K_LOCK)([^[:alnum:]_]|\$)|$K_ASSOC|$K_DATE" \
        | sed -E 's/^[^[:alnum:]]+//; s/[^[:alnum:]]+$//' | sort -u | tr '\n' ' '
}
bad32=$(lint32 "$LIB")
if grep -q "$K_DATE" "$LIB" && grep -q 'date -u -r' "$LIB"; then bad32=$(printf '%s' "$bad32" | sed "s/$K_DATE //"); fi
check "S1 gh-quota.sh uses no bash-4 or GNU-only form" "" "$bad32"
printf 'x() { %s -t a < f; %s m; }\n' "$K_MAP" "$K_ASSOC" > "$W/bad32.sh"
check "S1b control: the lint sees the two bash-4 forms" "$K_ASSOC $K_MAP " "$(lint32 "$W/bad32.sh")"
if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -x -S warning "$LIB" >"$W/sc" 2>&1 && pass "S2 shellcheck clean" || fail "S2 shellcheck: $(head -5 "$W/sc")"
else
    pass "S2 shellcheck absent here (CI runs it)"
fi

mkdir -p "$W/nowrap"
cp "$LIB" "$HERE/timeout-bin.sh" "$HERE/prim.sh" "$W/nowrap/" || { fail "W1 the fixture copy failed"; exit 1; }
bash -c '. "$1"' _ "$W/nowrap/gh-quota.sh" >/dev/null 2>&1
check "W1 sourcing without the gh-graphql-budget wrapper succeeds" "0" "$?"

mkdir -p "$W/once"
cp "$LIB" "$HERE/timeout-bin.sh" "$HERE/prim.sh" "$W/once/" || { fail "W2 the fixture copy failed"; exit 1; }
{ printf 'echo wrapper >> "$LOADS"\n'; cat "$HERE/gh-graphql-budget.sh"; } > "$W/once/gh-graphql-budget.sh" || { fail "W2 the counted wrapper was not written"; exit 1; }
loads() {
    : > "$W/loads"
    LOADS="$W/loads" bash -c 'd="$1"; shift; for f in "$@"; do . "$d/$f" || exit 9; done
        declare -F ghq_floor ghq_wait_graphql ghb_read ghb_reset_sane ghb_is_rate_limited ghb_wait_for_budget >/dev/null || exit 8' _ "$W/once" "$@" >/dev/null 2>&1
    printf '%s %s' "$?" "$(grep -c wrapper "$W/loads")"
}
check "W2 the wrapper alone is read once, not again at the end of gh-quota.sh" "0 1" "$(loads gh-graphql-budget.sh)"
check "W2b gh-quota.sh alone reads it once" "0 1" "$(loads gh-quota.sh)"
check "W2c the wrapper, then gh-quota.sh" "0 1" "$(loads gh-graphql-budget.sh gh-quota.sh)"
check "W2d gh-quota.sh, then the wrapper" "0 2" "$(loads gh-quota.sh gh-graphql-budget.sh)"
check "W2e each twice" "0 2" "$(loads gh-graphql-budget.sh gh-graphql-budget.sh gh-quota.sh gh-quota.sh)"
rm -f "$W/once/gh-quota.sh"
check "W3 a wrapper that cannot load gh-quota.sh fails and leaves no ghb_ function" "1 no" \
    "$(LOADS=/dev/null bash -c '. "$1"; printf "%s " "$?"; if declare -F ghb_wait_for_budget >/dev/null; then echo yes; else echo no; fi' _ "$W/once/gh-graphql-budget.sh" 2>/dev/null)"

printf '%s fail\n' "$fails"
[ "$fails" -eq 0 ]
