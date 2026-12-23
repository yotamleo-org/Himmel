#!/usr/bin/env bash
# test-pr-stall.sh — Exercises pr-stall.sh against a PATH-injected stub gh that
# serves fixtures/pr-stall/. pr-2887.json and pr-2869.json are captured from the
# live repo on 2026-10-17 (gh pr view --json number,headRefName,headRefOid,
# mergeable,mergeStateStatus,statusCheckRollup,updatedAt,createdAt); pr-9001 (clean),
# pr-9002 (unknown), pr-9003 (no-ci), pr-9004 (idle) are jq-derived from those two (no live PR held
# those states at capture time). Clock pinned by PR_STALL_NOW. bash 3.2-safe.
#
# Run: bash scripts/handover/chief-kit/test-pr-stall.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
PS="${PR_STALL:-$HERE/pr-stall.sh}"
FIX="$HERE/fixtures/pr-stall"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}
has() {
    if printf '%s\n' "$3" | grep -Eq -- "$2"; then pass "$1"; else fail "$1 (no match for '$2' in: $3)"; fi
}
hasnt() {
    if printf '%s\n' "$3" | grep -Eq -- "$2"; then fail "$1 (unexpected '$2' in: $3)"; else pass "$1"; fi
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pr-stall-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/bin"
cat > "$WORK/bin/gh" <<'STUB'
#!/usr/bin/env bash
# stub gh: serves the pr-stall fixtures; STUB_GH_FAIL=1 makes every call fail.
[ -z "${STUB_GH_LOG:-}" ] || printf '%s\n' "$*" >> "$STUB_GH_LOG"
[ "${STUB_GH_FAIL:-}" = 1 ] && { echo "gh: simulated failure" >&2; exit 1; }
case "$1 $2" in
    "pr list") jq -s '.' "$STUB_FIX"/pr-[0-9]*.json ;;
    "pr view") cat "$STUB_FIX/pr-$3.json" ;;
    "run list") cat "$STUB_FIX/run-list.json" ;;
    *) echo "stub gh: unhandled: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$WORK/bin/gh"

cat > "$WORK/inbox-send" <<'STUB'
#!/usr/bin/env bash
[ -z "${STUB_SEND_SLEEP:-}" ] || sleep "$STUB_SEND_SLEEP"
printf '%s\n' "$*" >> "$STUB_SENT_LOG"
STUB
chmod +x "$WORK/inbox-send"

mkdir -p "$WORK/docs"
DOC="$WORK/docs/ACME-5969-N2362-succession-wake-once-2026-10-16.md"
printf '# worker\n- PR: feat/acme-5969-succession-wake-once-b\n' > "$DOC"
MAN="$WORK/fleet.json"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N2362"}]}\n' "$DOC" > "$MAN"

export PATH="$WORK/bin:$PATH"
export STUB_FIX="$FIX" STUB_SENT_LOG="$WORK/sent.log"
export PR_STALL_NOW="2026-10-17T01:10:00Z"
export PR_STALL_INBOX_SEND="$WORK/inbox-send"
export XDG_RUNTIME_DIR="$WORK/run"
mkdir -p "$XDG_RUNTIME_DIR"
export HIMMEL_QUOTA_DIR="$WORK/quota"

READTOK=ghp_READTOKEN0123456789
mkdir -p "$WORK/root" "$WORK/emptyroot" "$WORK/tt"
printf 'himmel_github_token_vm2=%s\n' "$READTOK" > "$WORK/root/.env"
: > "$WORK/emptyroot/.env"
ln -s "$HERE/fixtures/gh-two-token-stub.sh" "$WORK/tt/gh"
export GH_READ_ENV_ROOT="$WORK/emptyroot" HIMMEL_SECRETS_KEYRING=off
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY

run() { bash "$PS" --repo o/r --manifest "$MAN" "$@" 2>&1; }

out="$(run)"; rc=$?
check "exit 0 when gh works" "0" "$rc"
has "2887 (CONFLICTING, no checks) is conflict, mapped to its worker" '^STALL 2887 conflict N2362 ' "$out"
hasnt "2887 conflicting is not also reported as no-ci" '^STALL 2887 no-ci' "$out"
has "no-checks non-conflicting PR is no-ci, unmapped worker is -" '^STALL 9003 no-ci - ' "$out"
has "2869 IN_PROGRESS shard is ci-slow with queue depth" '^STALL 2869 ci-slow .*queue=5' "$out"
has "idle PR is idle" '^STALL 9004 idle - ' "$out"
hasnt "UNKNOWN mergeable is not conflict" '^STALL 9002' "$out"
hasnt "clean PR prints nothing" '^STALL 9001' "$out"
has "summary counts stuck PRs and queue depth" '^STALL-SUMMARY stuck=4 queue=5$' "$out"

out="$(run --noci-min 60)"
hasnt "no-ci not flagged before its threshold" '^STALL 9003' "$out"
out="$(run --slow-min 60)"
hasnt "ci-slow not flagged before its threshold" '^STALL 2869' "$out"
out="$(run --idle-h 24)"
hasnt "idle not flagged before its threshold" '^STALL 9004' "$out"

out="$(run --noci-min 08 --idle-h 03)"; rc=$?
check "leading-zero thresholds are decimal, not a gh failure" "0" "$rc"
has "leading-zero run still classifies" '^STALL-SUMMARY ' "$out"

out="$(STUB_GH_FAIL=1 run)"; rc=$?
check "gh failure exits 3" "3" "$rc"
has "gh failure prints STALL-UNKNOWN" '^STALL-UNKNOWN gh failed' "$out"

: > "$WORK/sent.log"
run --notify > /dev/null
run --notify > /dev/null
check "--notify twice sends once (2887 only; 9003 has no worker)" "1" "$(wc -l < "$WORK/sent.log" | tr -d ' ')"
has "notify targets the worker and names the action" '^ACME-5969-N2362-succession-wake-once-2026-10-16 .*merge' "$(cat "$WORK/sent.log")"

F="$WORK/failing"; mkdir -p "$F"; cp "$FIX/run-list.json" "$F/"
chk() { jq -n --arg n "$1" --arg s "$2" --arg c "$3" --arg at "2026-10-17T00:$4:00Z" \
    '{__typename:"CheckRun",workflowName:"CI",name:$n,status:$s,conclusion:$c,startedAt:$at}'; }
mkpr() {
    local n="$1" m="$2" ms="$3"; shift 3
    printf '%s\n' "$@" | jq -s --argjson n "$n" --arg m "$m" --arg ms "$ms" --slurpfile base "$FIX/pr-9001.json" \
        '. as $r | $base[0] | .number=$n | .headRefName="feat/stall-\($n)" | .mergeable=$m | .mergeStateStatus=$ms
         | .updatedAt="2026-10-17T01:00:00Z" | .statusCheckRollup=$r' > "$F/pr-$n.json"
}
mkpr 9101 MERGEABLE UNSTABLE "$(chk lint COMPLETED FAILURE 10)" "$(chk plan COMPLETED SUCCESS 10)"
mkpr 9102 MERGEABLE CLEAN "$(chk lint COMPLETED SUCCESS 10)" "$(chk gone COMPLETED CANCELLED 10)" "$(chk skip COMPLETED SKIPPED 10)"
mkpr 9103 MERGEABLE UNSTABLE "$(chk lint COMPLETED FAILURE 10)" "$(chk plan IN_PROGRESS '' 50)"
mkpr 9104 MERGEABLE CLEAN "$(chk lint COMPLETED SUCCESS 40)" "$(chk lint COMPLETED FAILURE 10)"
mkpr 9105 CONFLICTING DIRTY "$(chk lint COMPLETED FAILURE 10)"
frun() { STUB_FIX="$F" run "$@"; }

out="$(frun)"
has "failed check on a mergeable PR is failing" '^STALL 9101 failing - 1 check\(s\) failed: lint ' "$out"
hasnt "passing, cancelled and skipped checks are not failing" '^STALL 9102' "$out"
hasnt "a failure with a check still running is not failing" '^STALL 9103' "$out"
hasnt "failed then passed on rerun is not failing" '^STALL 9104' "$out"
has "conflict comes before failing" '^STALL 9105 conflict - .* also=failing$' "$out"

rm -f "$XDG_RUNTIME_DIR/himmel-chief/pr-stall.sent"
: > "$WORK/sent.log"
frun --notify > /dev/null
check "unmapped without --chief sends nothing" "0" "$(wc -l < "$WORK/sent.log" | tr -d ' ')"
frun --notify --chief chief-x > /dev/null
check "--chief sends once per unmapped conflict and failing PR" "2" "$(grep -c '^chief-x ' "$WORK/sent.log")"
has "--chief names the failing PR" '^chief-x PR 9101 is stuck \(failing\)' "$(cat "$WORK/sent.log")"
frun --notify --chief chief-x > /dev/null
check "--chief second run sends nothing" "2" "$(wc -l < "$WORK/sent.log" | tr -d ' ')"

mkpr 2887 CONFLICTING DIRTY "$(chk lint COMPLETED SUCCESS 10)"
rm -f "$XDG_RUNTIME_DIR/himmel-chief/pr-stall.sent"
: > "$WORK/sent.log"
frun --notify --chief chief-x > /dev/null
has "an unmapped conflict goes to the chief first" '^chief-x PR 2887 ' "$(cat "$WORK/sent.log")"
jq '.headRefName="feat/acme-5969-succession-wake-once-b"' "$F/pr-2887.json" > "$F/t" && mv "$F/t" "$F/pr-2887.json"
: > "$WORK/sent.log"
frun --notify --chief chief-x > /dev/null
has "a mapped PR still goes to its worker" '^ACME-5969-N2362-[^ ]+ PR 2887 ' "$(cat "$WORK/sent.log")"
hasnt "a mapped PR is not sent to the chief" '^chief-x PR 2887 ' "$(cat "$WORK/sent.log")"

mkdir -p "$WORK/noflock"
for cmd in bash cat cut date dirname grep jq mkdir rm rmdir sed sleep stat; do
    ln -s "$(command -v "$cmd")" "$WORK/noflock/$cmd"
done
ln -s "$WORK/bin/gh" "$WORK/noflock/gh"
check "isolated PATH has no flock" "1" "$(PATH="$WORK/noflock" command -v flock >/dev/null 2>&1; printf '%s' "$?")"
rm -f "$XDG_RUNTIME_DIR/himmel-chief/pr-stall.sent"
: > "$WORK/sent.log"
PATH="$WORK/noflock" STUB_SEND_SLEEP=1 run --notify > "$WORK/notify-1" &
p1=$!
PATH="$WORK/noflock" STUB_SEND_SLEEP=1 run --notify > "$WORK/notify-2" &
p2=$!
wait "$p1"; r1=$?
wait "$p2"; r2=$?
check "no-flock concurrent notifying runs exit 0" "0:0" "$r1:$r2"
check "no-flock concurrent notifying runs send exactly once" "1" "$(wc -l < "$WORK/sent.log" | tr -d ' ')"
check "no-flock notify releases its lock" "no" "$([ -d "$XDG_RUNTIME_DIR/himmel-chief/pr-stall.lock.d" ] && printf yes || printf no)"
for lease in "$$.$(date -u +%s)" "2147483647.$(date -u +%s)" "$$.0"; do
    rm -f "$XDG_RUNTIME_DIR/himmel-chief/pr-stall.sent"
    : > "$WORK/sent.log"
    mkdir -p "$XDG_RUNTIME_DIR/himmel-chief/pr-stall.lock.d"
    : > "$XDG_RUNTIME_DIR/himmel-chief/pr-stall.lock.d/$lease"
    PATH="$WORK/noflock" run --notify > /dev/null
    want=1; case "$lease" in "$$."*) [ "${lease#*.}" = 0 ] || want=0 ;; esac
    check "no-flock notify respects live leases and takes dead/expired leases ($lease)" "$want" "$(wc -l < "$WORK/sent.log" | tr -d ' ')"
    rm -rf "$XDG_RUNTIME_DIR/himmel-chief/pr-stall.lock.d"
done

printf '# worker\n- PR: feat/acme-5969-succession-wake-once-b-extra\n' > "$DOC"
out="$(run)"
hasnt "a doc naming a longer branch does not own 2887" '^STALL 2887 conflict N2362 ' "$out"
has "the unowned 2887 is listed with worker -" '^STALL 2887 conflict - ' "$out"
printf '# worker\n- PR: feat/acme-5969-succession-wake-once-b\n' > "$DOC"

: > "$WORK/sent.log"
out="$(XDG_RUNTIME_DIR=/proc/no-such-dir run --notify)"; rc=$?
check "unwritable notify state lists without sending, exit 0" "0:0" "$rc:$(wc -l < "$WORK/sent.log" | tr -d ' ')"
has "unwritable notify state says so" 'cannot take the notify lock' "$out"

qplant() {
    local now; now=$(date +%s)
    mkdir -p "$1"
    printf 'main\tgraphql\t%s\t5000\t%s\t%s\t%s\nmain\tcore\t4000\t5000\t%s\t%s\tok\n' "$2" "$((now + 1800))" "$now" "$3" "$((now + 1800))" "$now" > "$1/quota.tsv"
}
qrun() {
    : > "$WORK/gh.log"
    out="$(HIMMEL_QUOTA_DIR="$1" STUB_GH_LOG="$WORK/gh.log" bash "$PS" --repo o/r --manifest "$MAN" 2> "$WORK/err")"; rc=$?
    err="$(cat "$WORK/err")"
}
qplant "$WORK/q-out" 0 refused
qrun "$WORK/q-out"
check "a paused GitHub exits 3" "3" "$rc"
check "a paused GitHub prints only STALL-UNKNOWN" "STALL-UNKNOWN gh failed" "$out"
has "a paused GitHub names the pause on stderr" '^QUOTA-PAUSE github graphql token=main remaining=0 .*caller=pr-stall nothing-was-judged$' "$err"
check "a paused GitHub makes no gh call" "0" "$(wc -l < "$WORK/gh.log" | tr -d ' ')"
qplant "$WORK/q-hung" 4000 timed-out
qrun "$WORK/q-hung"
check "a timed-out probe exits 3 with STALL-UNKNOWN" "3:STALL-UNKNOWN gh failed" "$rc:$out"
has "a timed-out probe names GH-STALL on stderr" '^GH-STALL github read timed out .*caller=pr-stall' "$err"
qplant "$WORK/q-ok" 4000 ok
qrun "$WORK/q-ok"
check "RED control: a healthy budget exits 0" "0" "$rc"
hasnt "RED control: a healthy budget prints no pause line" 'QUOTA-PAUSE|GH-STALL' "$err"
has "RED control: the healthy run reads the PR list" '^pr list ' "$(cat "$WORK/gh.log")"

qplant "$WORK/q-tt" 4000 ok
ttrun() {
    local root="$1"; shift
    : > "$WORK/tt.log"
    out="$(env PATH="$WORK/tt:$PATH" GHLOG="$WORK/tt.log" GH_STUB_DELEGATE="$WORK/bin/gh" GH_STUB_READ_TOKEN="$READTOK" \
        GH_READ_ENV_ROOT="$root" HIMMEL_QUOTA_DIR="$WORK/q-tt" "$@" bash "$PS" --repo o/r --manifest "$MAN" 2> "$WORK/err")"; rc=$?
    err="$(cat "$WORK/err")"
    ttlog="$(cat "$WORK/tt.log")"
}
ttrun "$WORK/root"
check "two-token: a healthy run exits 0" "0" "$rc"
check "two-token: exactly one runs read, on the read token, and none on main" "$(printf '%s\n' "$ttlog" | grep -c '^tok=read argv=run list ')/$(printf '%s\n' "$ttlog" | grep -c '^tok=main argv=run list ')" "1/0"
has "two-token: the PR list logs tok=main" '^tok=main argv=pr list ' "$ttlog"
has "two-token: the per-PR read logs tok=main" '^tok=main argv=pr view ' "$ttlog"
hasnt "two-token: no PR read rides the read token" '^tok=read argv=pr ' "$ttlog"
hasnt "two-token: the read token value never reaches the stub log or the scan's output" "$READTOK" "$ttlog$out$err"
ttrun "$WORK/root" GH_STUB_MAINFAIL=rate
check "two-token: a spent main token stays STALL-UNKNOWN, exit 3" "3:STALL-UNKNOWN gh failed" "$rc:$out"
has "two-token: the spent-main list read is tried on main" '^tok=main argv=pr list ' "$ttlog"
hasnt "two-token: the list is never moved to the read token" '^tok=read argv=pr list ' "$ttlog"
ttrun "$WORK/emptyroot"
check "two-token control: an empty root exits 0" "0" "$rc"
has "two-token control: with no read token the runs read logs tok=main" '^tok=main argv=run list ' "$ttlog"

[ "$fails" -eq 0 ] && { echo "ALL PASS"; exit 0; }
echo "$fails FAILED"; exit 1
