#!/usr/bin/env bash
# test-boat-pool.sh — offline self-test for boat-pool.sh against a fake boat CLI.
# Promise: a warm sandbox is reused without a start, no secret path and no recorded session is pushed, the file list of a copy is kept, an idle sandbox is deleted, and a refused start or a malformed state stops the pool.
# The two paid100 suites and the compatibility suite each request their own rows.
# shellcheck disable=SC2012,SC2015,SC2016
set -uo pipefail
umask 022
case "${1:-}" in
    "") groups="" ;;
    compat) groups=compat ;;
    paid100-a) groups="yeses answers" ;;
    paid100-b) groups="limits day waits" ;;
    *) echo "unknown part: $1" >&2; exit 2 ;;
esac
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
POOL_SH="$HERE/boat-pool.sh"
IMG="$(sed -n 's/^TEST_IMAGE=//p' "$POOL_SH")"
# shellcheck source=../../lib/himmel-tmp.sh
. "$REPO_ROOT/scripts/lib/himmel-tmp.sh" || exit 1
WORK="$(himmel_tmp_mkdir boat-pool-test)" || exit 1
trap 'chmod -R u+rwx "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/tmp" "$WORK/bin"
cat >"$WORK/bin/gitleaks" <<'FAKE'
#!/usr/bin/env bash
case "$1" in
    stdin) ! grep -q planted-finding ;;
    dir) cd "${!#}" && ! grep -rq planted-finding . ;;
esac
FAKE
chmod +x "$WORK/bin/gitleaks"
PATH="$WORK/bin:$PATH"

FAILED=0
CASES=0
T0=1797768000
ACCT=acct_1
SHELL_UNDER_TEST=bash
check() {
    local label="$1"
    shift
    CASES=$((CASES + 1))
    if "$@"; then echo "PASS $label"; else echo "FAIL $label (rc=${rc:-}) $(tail -c 400 "$CASE/err" 2>/dev/null)"; FAILED=$((FAILED + 1)); fi
}
rc_is() { [ "$rc" -eq "$1" ]; }
said() { grep -qF -- "$1" "$CASE/err"; }
not_said() { ! grep -qF -- "$1" "$CASE/err"; }
printed() { grep -qF -- "$1" "$CASE/out"; }
calls() { grep -c -- "^$1" "$F/calls.log" 2>/dev/null; }
calls_are() { [ "$(calls "$1")" = "$2" ]; }
no_calls() { [ ! -s "$F/calls.log" ]; }
state() { jq -r "$1" "$CASE/pool/shared/pool.json"; }
state_is() { [ "$(state "$1")" = "$2" ]; }
pushed() { grep -qE -- " $1\$" "$F/pushed.log"; }
not_pushed() { ! grep -qE -- "$1" "$F/pushed.log"; }
sent() { sed -n 's/^bx_fake[0-9]* //p' "$F/pushed.log" | grep -vx keep | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'; }
clock() { echo "$1" >"$CASE/clock"; }
fake() { jq -c "$1" "$F/limits.json" >"$F/limits.tmp" && mv "$F/limits.tmp" "$F/limits.json"; }

gate() {
    local file="$1" kind="$2" plan="$3" decision="$4" date="${5:-2026-12-19T09:00:00Z}"
    jq -cn --arg g "$kind" --arg p "$plan" --arg d "$decision" --arg date "$date" --arg a "$ACCT" \
        '{gate: $g, decision: $d, account_id: $a, plan: $p, date: $date, recorded_by: "operator",
          key_sha256: ("0" * 64), key_id: "key_1", trial_end: "2026-12-27T00:00:00Z"}' >"$CASE/evidence/gates/$file.json"
}
new_case() {
    CASE="$WORK/$1"
    F="$CASE/fake"
    WT="$CASE/wt"
    mkdir -p "$CASE/bin" "$F" "$CASE/state" "$CASE/evidence/gates" "$CASE/home" "$WT/scripts/t" "$WT/conf" "$WT/keys" "$WT/.aws"
    cp "$HERE/fixtures/fake-boat-cli.sh" "$CASE/bin/boat" && chmod +x "$CASE/bin/boat"
    jq -cn --arg a "$ACCT" '{account_id: $a, plan: "trial"}' >"$CASE/state/config.json"
    gate golive go-live both yes
    gate oc1 oc1 trial yes
    gate oc4 oc4 both yes
    gate oc5 oc5 both yes
    jq -cn '{canStart: true, billingStatus: "trialing", nextStartDollars: 0, activeSandboxes: 0, maxActiveSandboxes: 100, sandboxPlanKey: "trial",
        keepGoing: {mode: "fail"}, trialComputeUsedSeconds: 0, trialComputeCapSeconds: 90000,
        starts: {minute: {limit: 12, used: 0}, hour: {limit: 60, used: 0}, day: {limit: 200, used: 3}}}' >"$F/limits.json"
    clock "$T0"
    (
        cd "$WT" && git init -q . && printf '*.log\n' >.gitignore
        echo alpha >a.txt
        echo beta >b.txt
        echo 'TEMPLATE=1' >.env.example
        echo 'TOKEN=hunter2' >.env
        echo 'TOKEN=hunter2' >.env.production
        echo '{"token":"hunter2"}' >conf/app.local.json
        echo '//registry/:_authToken=hunter2' >.npmrc
        echo 'private' >keys/id_rsa
        echo 'private' >keys/server.pem
        echo 'private' >.aws/credentials
        echo 'private' >.aws/config
        for p in bots.env conf/prod.env credentials-prod.json conf/credentials_backup.yaml secrets.json conf/secrets.yaml; do echo 'private' >"$p"; done
        echo 'noise' >ignored.log
        printf '#!/usr/bin/env bash\necho ok-suite\nexit 0\n' >scripts/t/test-ok.sh
        cp scripts/t/test-ok.sh scripts/t/test-ok2.sh
        printf '#!/usr/bin/env bash\necho red-suite\nexit 7\n' >scripts/t/test-red.sh
        git add a.txt b.txt .gitignore .env.example .npmrc scripts && git -c user.name=t -c user.email=t@localhost commit -qm base
    ) || exit 1
}
pool() {
    local verb="${1:-}" fixed=()
    [ "$#" -eq 0 ] || shift
    case "${OWN_DEFAULTS:-}$verb" in acquire | run | fanout) fixed=(--idle-ttl-secs 600 --wait-secs 0) ;; esac
    env -i PATH="$PATH" HOME="$CASE/home" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$CASE/bin/boat" \
        HIMMEL_BOAT_STATE="$CASE/state" HIMMEL_BOAT_EVIDENCE="$CASE/evidence" HIMMEL_BOAT_POOL_STATE="$CASE/pool" \
        HIMMEL_BOAT_CLOCK="$CASE/clock" ${EXTRA_ENV:+"$EXTRA_ENV"} "$SHELL_UNDER_TEST" "$POOL_SH" ${verb:+"$verb"} ${fixed[@]+"${fixed[@]}"} "$@" >"$CASE/${LOG:-}out" 2>"$CASE/${LOG:-}err"
    rc=$?
}
run() { pool run --billed --again --worktree "$WT" "$@"; }
payload() { pool run --billed --payload "$CASE/payload" "$@"; }
payload_case() {
    new_case "$1"
    mkdir "$CASE/payload"
    echo one >"$CASE/payload/one.txt"
}
hold_payload() {
    (LOG=held- payload -- sh -c ": >'$CASE/ready'; n=0; while [ ! -e '$CASE/go' ] && [ \$n -lt 1200 ]; do sleep 0.05; n=\$((n + 1)); done"; exit "$rc") &
    HOLD=$!
    for _ in $(seq 600); do [ ! -e "$CASE/ready" ] || break; sleep 0.05; done
    HOLDER="$(state '.sandboxes[0].busy.pid')"
}
held_ends() {
    wait "$HOLD" 2>/dev/null
    HOLD_RC=$?
}
gone() { [ ! -d "$F/sandboxes/$1" ] && grep -qx "delete $1" "$F/ended.log"; }

if [ -z "$groups" ]; then
echo "== refusals before any CLI call =="
new_case refuse
pool run --worktree "$WT" -- true
check "no opt-in: exit 2" rc_is 2
check "no opt-in: named" said "--billed or HIMMEL_BILLED_OK=1"
EXTRA_ENV="GH_TOKEN=x" run -- true
check "a station token in the environment: exit 2" rc_is 2
check "a station token in the environment: named" said "refused environment variable GH_TOKEN"
run -- echo "ghp_$(printf %s {0..9} {a..z})"
check "a key-shaped argument: exit 2" rc_is 2
env -i PATH="$PATH" HOME="$CASE/home" HIMMEL_BOAT_BIN="$CASE/bin/boat" bash "$POOL_SH" status >"$CASE/out" 2>"$CASE/err"; rc=$?
check "a test seam outside test mode: exit 2" rc_is 2
check "a test seam outside test mode: named" said "refused environment variable HIMMEL_BOAT_BIN"
rm "$CASE/evidence/gates/golive.json"
run -- true
check "no go-live record: exit 2" rc_is 2
check "no go-live record: named" said "gate go-live is not yes"
gate golive go-live both yes
gate withdrawn go-live both no 2026-12-20T09:00:00Z
run -- true
check "a later go-live no: exit 2" rc_is 2
rm "$CASE/evidence/gates/withdrawn.json"
gate oc5 oc5 both yes 2026-12-21T09:00:00+01:00
run -- true
check "a gate dated after now is not yet a yes" said "gate oc5 is not yes"
gate oc5 oc5 both yes 2026-12-20T12:30:00+01:00
check "none of the refusals reached the CLI" no_calls
run -- true
check "a gate date with a UTC offset is read on this host" rc_is 0

echo "== the synced checkout is at rest =="
new_case rest
git config -f "$CASE/home/.gitconfig" trace2.normalTarget "$CASE/git-trace"
run -- cat a.txt
check "the sync commit is made" grep -q "start git .*commit" "$CASE/git-trace"
check "the sync commit starts no clean-up beside the command" bash -c '! grep -qE "maintenance run|gc --auto" "$0"' "$CASE/git-trace"
fi

core() {
    echo "== scale-up, warm reuse and the secret fence ($SHELL_UNDER_TEST) =="
    new_case "core-$1"
    run -- sh -c 'cat a.txt'
    check "first run: exit 0" rc_is 0
    check "first run: ran in the pushed checkout" printed alpha
    check "first run: one start" calls_are new 1
    check "the start sends --no-env, the small type and a TTL" grep -qE '^new --type small --ttl 900 --no-env --label himmel-pool=shared-[0-9a-f]{16} --label himmel-pool-slot=[A-Za-z0-9-]+ --json$' "$F/calls.log"
    check "a tracked file is pushed" pushed a.txt
    check "the example env file is pushed" pushed '\.env\.example'
    check "no secret path is pushed" not_pushed '(\.env$|\.env\.production|local\.json|\.npmrc|id_rsa|\.pem|credentials|\.aws/)'
    check "no <name>.env file is pushed" not_pushed '(bots|prod)\.env$'
    check "no credentials-<name> file is pushed" not_pushed 'credentials-prod\.json'
    check "no credentials_<name> file is pushed" not_pushed 'credentials_backup\.yaml'
    check "no secrets.<ext> file is pushed" not_pushed 'secrets\.(json|yaml)'
    check "no ignored file is pushed" not_pushed 'ignored\.log'
    check "no secret file lands on the sandbox" test -z "$(find "$F/sandboxes" -name .env -o -name '*.local.json' -o -name id_rsa -o -name .npmrc -o -name credentials)"
    check "the CLI sees no station variable" bash -c '! grep -qE "HIMMEL_|GH_TOKEN|CLAUDE|ANTHROPIC" "$0"' "$F/env.log"
    check "the run extends the TTL to its timeout plus the idle TTL" grep -qx 'extend bx_fake1 --ttl 2400' "$F/calls.log"
    check "the idle TTL is restored after the run" grep -qx 600 "$F/sandboxes/bx_fake1/ttl"
    : >"$F/pushed.log"
    echo gamma >"$WT/a.txt"
    rm "$WT/b.txt"
    run -- sh -c 'cat a.txt; test ! -e b.txt'
    check "second run: exit 0 on the changed tree" rc_is 0
    check "second run: the new content" printed gamma
    check "second run: reused" said "reused bx_fake1 (0 starts)"
    check "second run: still one start" calls_are new 1
    check "second run: only the changed file is pushed" test "$(sent)" = "a.txt"
    run -- sh -c 'exit 7'
    check "the remote exit code is returned" rc_is 7
    check "three runs, one start" calls_are new 1
    check "the start is counted once" state_is '.starts | length' 1
    run -- sh -c 'echo tampered >a.txt'
    run -- sh -c 'cat a.txt'
    check "a file the last run changed remotely is synced back" printed gamma
    check "a remote change is repaired by sending that file only" said "synced 1 changed"
    run -- sh -c 'echo committed >a.txt && git -c user.name=t -c user.email=t@localhost commit -qam remote && test -z "$(git status --porcelain)"'
    check "the remote commit leaves a clean checkout" rc_is 0
    run -- sh -c 'cat a.txt'
    check "a change the last run committed remotely is synced back" printed gamma
    check "a remote commit is repaired by sending that file only" said "synced 1 changed"
    chmod +x "$WT/a.txt"
    run -- sh -c 'test -x a.txt'
    check "an executable bit set without a content change reaches the sandbox" rc_is 0
    echo one >"$WT/d"
    run -- true
    rm "$WT/d"
    mkdir "$WT/d"
    echo two >"$WT/d/e"
    run -- sh -c 'cat d/e'
    check "a file that became a directory: exit 0" rc_is 0
    check "a file that became a directory: its content" printed two
    rm -r "$WT/d"
    echo three >"$WT/d"
    run -- sh -c 'cat d'
    check "a directory that became a file: exit 0" rc_is 0
    check "a directory that became a file: its content" printed three
    check "no start for the reshaped tree" calls_are new 1
    starts="$(calls new)"
    run --type default -- true
    check "another sandbox type is never served by a warm small sandbox" calls_are new $((starts + 1))
}
if [ -z "$groups" ]; then
core default

echo "== the closed file =="
new_case closed
jq -c --arg f "$CASE/closed" '.closed_file = $f' "$CASE/state/config.json" >"$CASE/c" && cp "$CASE/c" "$CASE/state/config.json"
: >"$CASE/closed"
run -- true
check "closed: exit 2" rc_is 2
check "closed: named" said "gate closed is not yes"
check "closed: no machine is made" no_calls
rm "$CASE/closed" && mkdir "$CASE/closed"
run -- true
check "a closed file that cannot be read: exit 2" rc_is 2
check "a closed file that cannot be read: no machine is made" no_calls
rmdir "$CASE/closed" && echo "trial-run: trial-1" >"$CASE/closed"
EXTRA_ENV="BOAT_TRIAL_NAME=trial-2" run -- true
check "closed, a run with another name: exit 2" rc_is 2
check "closed, a run with another name: no machine is made" no_calls
echo other >>"$CASE/closed"
EXTRA_ENV="BOAT_TRIAL_NAME=$(printf 'trial-2\nother')" run -- true
check "closed, a name of two lines: exit 2" rc_is 2
check "closed, a name of two lines: no machine is made" no_calls
cp "$CASE/state/config.json" "$CASE/config.kept" && : >"$CASE/state/config.json"
check "an empty config counts as closed" bash -c '. "$1" && BOAT_STATE="$2" boat_closed' _ "$HERE/lib/boat-gates.sh" "$CASE/state"
cp "$CASE/config.kept" "$CASE/state/config.json"
EXTRA_ENV="BOAT_TRIAL_NAME=trial-1" run -- true
check "closed, the named trial run: exit 0" rc_is 0
check "closed, the named trial run: one machine" calls_are new 1
pool drain
check "closed: drain still deletes: exit 0" rc_is 0
check "closed: drain still deletes: gone" gone bx_fake1
rm "$CASE/closed"
run -- true
check "no closed file: the start goes on" rc_is 0
new_case closed-late
jq -c --arg f "$CASE/closed" '.closed_file = $f' "$CASE/state/config.json" >"$CASE/c" && cp "$CASE/c" "$CASE/state/config.json"
mv "$CASE/bin/boat" "$CASE/bin/boat.real"
printf '#!/usr/bin/env bash\n[ "${1:-}" != limits ] || : >"%s"\nexec "%s" "$@"\n' "$CASE/closed" "$CASE/bin/boat.real" >"$CASE/bin/boat" && chmod +x "$CASE/bin/boat"
pool acquire --billed
check "closed after the run began: exit 4" rc_is 4
check "closed after the run began: named" said "admission refused: closed"
check "closed after the run began: no machine is made" calls_are new 0

echo "== admission fails closed =="
new_case admit
fake '.keepGoing.mode = "wallet"'
run -- true
check "extra starts on the wallet: run exits 125" rc_is 125
check "extra starts on the wallet: named" said "admission refused: extra-starts-not-fail"
fake 'del(.keepGoing)'
pool acquire --billed
check "no extra-starts mode in the limits: acquire exits 4" rc_is 4
check "no extra-starts mode in the limits: named" said "extra-starts-not-fail"
fake '.keepGoing.mode = "fail" | .nextStartDollars = 0.03'
pool acquire --billed
check "a paid next start: refused" said "next-start-paid"
fake '.nextStartDollars = 0 | .starts.day.used = 200'
pool acquire --billed
check "the day window full: refused" said "remote-window-day"
fake '.starts.day.used = 3 | .starts.hour.used = 60'
pool acquire --billed
check "the hour window full: exit 4" rc_is 4
check "the hour window full: refused" said "admission refused: remote-window-hour"
fake '.starts.hour.used = 0 | .starts.minute.used = 12'
pool acquire --billed
check "the minute window full: exit 4" rc_is 4
check "the minute window full: refused" said "admission refused: remote-window-minute"
fake '.starts.minute.used = 0 | .canStart = false'
pool acquire --billed
check "an account that cannot start: exit 4" rc_is 4
check "an account that cannot start: refused" said "admission refused: account-cannot-start"
fake '.canStart = true | .teamId = "team_1"'
pool acquire --billed
check "a team account: exit 4" rc_is 4
check "a team account: refused" said "admission refused: account-cannot-start"
fake 'del(.teamId) | .activeSandboxes = 100'
pool acquire --billed
check "the active sandbox cap: exit 4" rc_is 4
check "the active sandbox cap: refused" said "admission refused: active-cap"
fake 'del(.activeSandboxes)'
pool acquire --billed
check "a missing counter: refused" said "missing-counter"
fake '.activeSandboxes = 0 | .trialComputeUsedSeconds = 89000'
pool acquire --billed
check "no included compute left: refused" said "included-hours"
fake '.trialComputeUsedSeconds = 0 | .sandboxPlanKey = "plan_mid"'
pool acquire --billed
check "another plan than the config names: refused" said "plan-mismatch"
fake '.sandboxPlanKey = "trial"'
cp "$F/limits.json" "$F/limits.good"
echo 'not json' >"$F/limits.json"
pool acquire --billed
check "unreadable limits: refused" said "limits-unreadable"
check "no refusal sent a start" calls_are new 0
cp "$F/limits.good" "$F/limits.json"
echo 'start refused: extra starts are set to fail' >"$F/fail-new"
pool acquire --billed
check "a start the platform refuses: exit 4" rc_is 4
check "a start the platform refuses: not retried" calls_are new 1
check "a start the platform refuses: reason shown" said "extra starts are set to fail"
check "a start the platform refuses: no sandbox recorded" state_is '.sandboxes | length' 0
check "a start the platform refuses: still counted" state_is '.starts | length' 1
rm "$F/fail-new"
pool acquire --billed --max-starts-per-day 1
check "the local day budget: exit 4" rc_is 4
check "the local day budget: named" said "local-day-budget"
check "the local day budget: no start sent" calls_are new 1
: >"$F/new-garbage"
pool acquire --billed
check "a start with no readable id: exit 4" rc_is 4
check "a start with no readable id: its sandbox is deleted by label" grep -qx 'delete bx_fake1' "$F/ended.log"
check "a start with no readable id: nothing recorded" state_is '.sandboxes | length' 0
rm "$F/new-garbage"
pool acquire --billed
check "acquire prints the warm sandbox" printed bx_fake2
jq --argjson pid "$$" --argjson t "$T0" '.sandboxes[0].busy = {pid: $pid, since: $t, until: ($t + 5000)}' "$CASE/pool/shared/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/shared/pool.json"
run --max-sandboxes 1 -- true
check "a full and busy pool: exit 125" rc_is 125
check "a full and busy pool: named" said "every sandbox is busy and the pool is full"

printf '#!/usr/bin/env bash\necho x >>"%s"\nexec "%s" "$@"\n' "$CASE/jq.log" "$(command -v jq)" >"$CASE/bin/jq" && chmod +x "$CASE/bin/jq"
clock "$T0"; : >"$CASE/jq.log"
PATH="$CASE/bin:$PATH" run --max-sandboxes 1 -- true
once=$(grep -c x "$CASE/jq.log")
clock "$T0"; : >"$CASE/jq.log"
PATH="$CASE/bin:$PATH" run --max-sandboxes 1 --wait-secs 55 -- true
check "a wait on an unchanged pool: exit 125" rc_is 125
check "a wait on an unchanged pool: it waited its time" test "$(cat "$CASE/clock")" -ge $((T0 + 55))
check "a wait on an unchanged pool: it looks twice, not every 5 s" test "$(grep -c x "$CASE/jq.log")" -le $((once * 2 + 5))
check "a wait on an unchanged pool: the counter saw the run" test "$once" -gt 0
rm "$CASE/bin/jq"
holder_dies_at() {
    holder=$(sleep 300 >/dev/null 2>&1 & echo $!)
    printf '#!/usr/bin/env bash\nif [ "$1" = "%s" ] && [ "$(%s "$1")" -ge %s ]; then kill %s 2>/dev/null; while kill -0 %s 2>/dev/null; do sleep 0.02; done; fi\nexec %s "$@"\n' \
        "$CASE/clock" "$(command -v cat)" "$1" "$holder" "$holder" "$(command -v cat)" >"$CASE/bin/cat" && chmod +x "$CASE/bin/cat"
}
clock "$T0"
holder_dies_at $((T0 + 10))
jq --argjson pid "$holder" '.sandboxes[0].busy.pid = $pid' "$CASE/pool/shared/pool.json" >"$CASE/held" && mv "$CASE/held" "$CASE/pool/shared/pool.json"
PATH="$CASE/bin:$PATH" run --max-sandboxes 1 --wait-secs 1000 -- true
kill "$holder" 2>/dev/null
rm "$CASE/bin/cat"
check "a holder that dies while a run waits: the run takes its sandbox" rc_is 0
check "a holder that dies while a run waits: no new start" said "reused bx_fake2"
check "a holder that dies while a run waits: it does not sit out the minute" test "$(cat "$CASE/clock")" -le $((T0 + 30))
clock "$T0"
jq --argjson pid "$$" --argjson t "$T0" '.sandboxes[0].busy = {pid: $pid, since: $t, until: ($t + 12)}' "$CASE/pool/shared/pool.json" >"$CASE/held" && mv "$CASE/held" "$CASE/pool/shared/pool.json"
run --max-sandboxes 1 --wait-secs 55 -- true
check "a lease that ends while a run waits: the run takes its sandbox" said "reused bx_fake2"
check "a lease that ends while a run waits: it does not sit out the minute" test "$(cat "$CASE/clock")" -le $((T0 + 20))

echo "== a waiting run sleeps through a busy pool =="
pool_changes() {
    cat >"$CASE/bin/cat" <<HOOK
#!/usr/bin/env bash
if [ "\$1" = '$CASE/clock' ]; then
    f='$CASE/pool/shared/pool.json' p='$1'
    [ "\$($(command -v cat) "\$1")" -lt $2 ] || p='$3'
    $(command -v jq) -c "\$p" "\$f" >"\$f.hook" && mv "\$f.hook" "\$f"
fi
exec $(command -v cat) "\$@"
HOOK
    chmod +x "$CASE/bin/cat"
}
busy_case() {
    new_case "$1"
    pool acquire --billed
    jq -c --argjson pid "$$" --argjson t "$T0" '.sandboxes[0].busy = {pid: $pid, since: $t, until: ($t + 5000)}' "$CASE/pool/shared/pool.json" >"$CASE/held" && mv "$CASE/held" "$CASE/pool/shared/pool.json"
    printf 'scripts/t/test-ok.sh\n' >"$CASE/suites"
}
others='.sandboxes[0].busy.until += 1 | .sandboxes |= (if length == 1 then . + [.[0] | .id = null | .slot = "s-claim" | .state = "starting"] else .[:1] end)'
for verb in run fanout; do
    busy_case "wait-busy-$verb"
    printf '#!/usr/bin/env bash\necho x >>"%s"\nexec "%s" "$@"\n' "$CASE/jq.log" "$(command -v jq)" >"$CASE/bin/jq" && chmod +x "$CASE/bin/jq"
    case "$verb" in
        run) args=(-- true) ;;
        fanout) args=(--suites-file "$CASE/suites") ;;
    esac
    : >"$CASE/jq.log"
    PATH="$CASE/bin:$PATH" pool "$verb" --billed --worktree "$WT" --max-sandboxes 1 "${args[@]}"
    once=$(grep -c x "$CASE/jq.log")
    clock "$T0"; : >"$CASE/jq.log"
    pool_changes "$others" 9999999999 .
    PATH="$CASE/bin:$PATH" pool "$verb" --billed --worktree "$WT" --max-sandboxes 1 --wait-secs 55 "${args[@]}"
    check "a $verb that waits while the pool changes: it waited its time" test "$(command cat "$CASE/clock")" -ge $((T0 + 55))
    check "a $verb that waits while the pool changes: other runs do not wake it" test "$(grep -c x "$CASE/jq.log")" -le $((once * 2 + 5))
    check "a $verb that waits while the pool changes: the counter saw the run" test "$once" -gt 0
done
busy_case wait-turnover
printf '#!/usr/bin/env bash\necho x >>"%s"\nexec "%s" "$@"\n' "$CASE/jq.log" "$(command -v jq)" >"$CASE/bin/jq" && chmod +x "$CASE/bin/jq"
: >"$CASE/jq.log"
PATH="$CASE/bin:$PATH" run --max-sandboxes 1 -- true
once=$(grep -c x "$CASE/jq.log")
clock "$T0"; : >"$CASE/jq.log"
pool_changes '.sandboxes[0] |= (.id = "bx_r\(.busy.until)" | .slot = "s\(.busy.until)" | .busy.until += 1)' 9999999999 .
PATH="$CASE/bin:$PATH" run --max-sandboxes 1 --wait-secs 55 -- true
check "a waiting run sees busy sandboxes replaced: it does not wake" test "$(grep -c x "$CASE/jq.log")" -le $((once * 2 + 5))

box() {
    local id="\"bx_$1\""
    [ "$2" != starting ] || id=null
    printf '{"id":%s,"slot":"%s","state":"%s","type":"small","config":"small//","created_at":%s,"last_used":%s,"idle_ttl":600,"worktree":"","busy":%s}' \
        "$id" "$1" "$2" "$3" "$3" "$4"
}
doc() { local IFS=,; printf '{"version":1,"sandboxes":[%s],"starts":[]}' "$*"; }
check_nothing_new() {
    local want="$1" rc=0
    shift
    (
        eval "$(sed -n '/^leases_live() {/,/^}/p; /^offers() {/,/^}/p; /^nothing_new() {/,/^}/p' "$POOL_SH")"
        declare -F leases_live offers nothing_new >/dev/null || exit 2
        # shellcheck disable=SC2034
        before="$1" SEEN_AFTER="$2" KEPT_MOST=0 ALL_MOST=0 SAW_NONE="${SAW:-}" PASSED="${PASSED:- }" WAIT_NOW="${WAIT_NOW:-10}" SLEPT="${SLEPT:-0}"
        shift 2
        # shellcheck disable=SC2034
        for POOL_TEXT in "$@"; do nothing_new "$before" || exit 1; done
    )
    rc=$?
    [ "$rc" -eq "$want" ]
}
quiet() { check_nothing_new 0 "$@"; }
wakes() { check_nothing_new 1 "$@"; }
busy='{"pid":1,"since":5,"until":5000}'
idle="$(box a warm 5 null)" taken="$(box a warm 5 "$busy")" booked="$(box n starting 5 "$busy")"
check "a reservation taken back after the lease wakes the waiter" wakes "$(doc "$idle")" "$(doc "$taken")" "$(doc "$idle")"
check "a sandbox released during the lease wakes the waiter" wakes "$(doc "$taken")" "$(doc "$idle")" "$(doc "$idle")"
check "an idle sandbox the waiter passed over does not wake it" quiet "$(doc "$idle")" "$(doc "$idle")" "$(doc "$idle" "$booked")"
PASSED=" a=5 " check "a sandbox freed before lease and passed over stays quiet" quiet "$(doc "$taken")" "$(doc "$idle")" "$(doc "$idle" "$booked")"
check "a place that is gone wakes the waiter" wakes "$(doc "$taken")" "$(doc "$taken")" "$(doc)"
check "a place that is booked again does not wake the waiter" quiet "$(doc "$taken")" "$(doc "$taken")" "$(doc "$booked")"
check "a sandbox that was booked, then ran, then is gone wakes the waiter" wakes "$(doc "$booked")" "$(doc "$booked")" "$(doc "$(box n warm 5 "$busy")")" "$(doc)"
SAW=1 check "a reservation taken back before the second look wakes the waiter" wakes "$(doc "$idle")" "$(doc "$idle")" "$(doc "$idle")"
second="$(box b warm 5 "$busy")"
check "a place freed while another is booked wakes the waiter" wakes "$(doc "$taken" "$second" "$booked")" "$(doc "$taken" "$second" "$booked")" "$(doc "$taken" "$booked")"
check "a sandbox that ran at the second look, then is gone wakes the waiter" wakes "$(doc "$booked")" "$(doc "$(box n warm 5 "$busy")")" "$(doc)"
check "a booking that is taken back does not wake the waiter" quiet "$(doc "$taken" "$booked")" "$(doc "$taken" "$booked")" "$(doc "$taken")"
short="$(box a warm 5 '{"pid":1,"since":5,"until":15}')"
WAIT_NOW=10 SLEPT=10 check "an expired lease in the current pool wakes the waiter" wakes "$(doc "$taken")" "$(doc "$taken")" "$(doc "$short")"

busy_case wait-extended
jq -c --argjson t "$T0" '.sandboxes[0].busy.until = ($t + 12)' "$CASE/pool/shared/pool.json" >"$CASE/held" && mv "$CASE/held" "$CASE/pool/shared/pool.json"
printf '#!/usr/bin/env bash\necho x >>"%s"\nexec "%s" "$@"\n' "$CASE/jq.log" "$(command -v jq)" >"$CASE/bin/jq" && chmod +x "$CASE/bin/jq"
: >"$CASE/jq.log"
PATH="$CASE/bin:$PATH" run --max-sandboxes 1 -- true
once=$(grep -c x "$CASE/jq.log")
clock "$T0"; : >"$CASE/jq.log"
pool_changes . $((T0 + 5)) "if .sandboxes[0].busy.pid == $$ then .sandboxes[0].busy.until = $((T0 + 5000)) else . end"
PATH="$CASE/bin:$PATH" run --max-sandboxes 1 --wait-secs 55 -- true
check "a lease extended from 12s to 5000s while waiting: it waited its time" test "$(command cat "$CASE/clock")" -ge $((T0 + 55))
check "a lease extended from 12s to 5000s while waiting: it does not wake early" test "$(grep -c x "$CASE/jq.log")" -le $((once * 2 + 5))

busy_case wait-shortened
pool_changes . $((T0 + 5)) "if .sandboxes[0].busy.pid == $$ then .sandboxes[0].busy.until = $((T0 + 12)) else . end"
PATH="$CASE/bin:$PATH" run --max-sandboxes 1 --wait-secs 55 -- true
check "a lease shortened while a run waits: the run takes its sandbox" said "reused bx_fake1"
check "a lease shortened while a run waits: within seconds" test "$(command cat "$CASE/clock")" -le $((T0 + 20))

busy_case wait-asleep
pool acquire --billed --count 1
jq -c '.state = "stopped"' "$F/sandboxes/bx_fake2/meta.json" >"$CASE/meta" && cp "$CASE/meta" "$F/sandboxes/bx_fake2/meta.json"
fake '.activeSandboxes = 100'
printf '#!/usr/bin/env bash\necho x >>"%s"\nexec "%s" "$@"\n' "$CASE/jq.log" "$(command -v jq)" >"$CASE/bin/jq" && chmod +x "$CASE/bin/jq"
clock "$T0"; : >"$CASE/jq.log"
PATH="$CASE/bin:$PATH" run --max-sandboxes 2 -- true
once=$(grep -c x "$CASE/jq.log")
check "a sleeping sandbox that may not wake: the wake is refused" said "admission refused: active-cap"
check "a sleeping sandbox that may not wake: exit 125" rc_is 125
clock "$T0"; : >"$CASE/jq.log"
pool_changes '.sandboxes[0].busy.until += 1' 9999999999 .
PATH="$CASE/bin:$PATH" run --max-sandboxes 2 --wait-secs 55 -- true
check "a waiting run passed a sleeping sandbox over: exit 125" rc_is 125
check "a waiting run passed a sleeping sandbox over: it waited its time" test "$(command cat "$CASE/clock")" -ge $((T0 + 55))
check "a waiting run passed a sleeping sandbox over: it does not wake for it" test "$(grep -c x "$CASE/jq.log")" -le $((once * 2 + 5))

busy_case wait-asleep-mid-lease
pool acquire --billed --count 1
jq -c '.state = "stopped"' "$F/sandboxes/bx_fake2/meta.json" >"$CASE/meta" && cp "$CASE/meta" "$F/sandboxes/bx_fake2/meta.json"
fake '.activeSandboxes = 100'
real_cat="$(command -v cat)"
real_jq="$(command -v jq)"
real_gl="$(command -v gitleaks)"
printf '#!/usr/bin/env bash\necho x >>"%s"\nexec "%s" "$@"\n' "$CASE/jq.log" "$real_jq" >"$CASE/bin/jq" && chmod +x "$CASE/bin/jq"
clock "$T0"; : >"$CASE/jq.log"
PATH="$CASE/bin:$PATH" run --max-sandboxes 2 -- true
once=$(grep -c x "$CASE/jq.log")
jq -c --argjson pid "$$" --argjson t "$T0" '.sandboxes[1].busy = {pid: $pid, since: $t, until: ($t + 5000)}' "$CASE/pool/shared/pool.json" >"$CASE/held" && mv "$CASE/held" "$CASE/pool/shared/pool.json"
printf '#!/usr/bin/env bash\n: >"%s"\nexec "%s" "$@"\n' "$CASE/scanned" "$real_gl" >"$CASE/bin/gitleaks" && chmod +x "$CASE/bin/gitleaks"
cat >"$CASE/bin/cat" <<HOOK
#!/usr/bin/env bash
if [ "\$1" = '$CASE/clock' ] && [ -e '$CASE/scanned' ] && [ ! -e '$CASE/freed' ]; then
    : >'$CASE/freed'
    '$real_jq' -c '.sandboxes[1].busy = null' '$CASE/pool/shared/pool.json' >'$CASE/pool/shared/pool.json.hook' &&
        mv '$CASE/pool/shared/pool.json.hook' '$CASE/pool/shared/pool.json'
fi
exec '$real_cat' "\$@"
HOOK
chmod +x "$CASE/bin/cat"
clock "$T0"; : >"$CASE/jq.log"
PATH="$CASE/bin:$PATH" run --max-sandboxes 2 --wait-secs 55 -- true
check "a sleeping sandbox freed between seen and lease: the wake was refused" said "admission refused: active-cap"
check "a sleeping sandbox freed between seen and lease: exit 125" rc_is 125
check "a sleeping sandbox freed between seen and lease: it waited its time" test "$("$real_cat" "$CASE/clock")" -ge $((T0 + 55))
check "a sleeping sandbox freed between seen and lease: it does not re-wake for it" test "$(grep -c x "$CASE/jq.log")" -le $((once * 2 + 5))

busy_case wait-freed
real_cat="$(command -v cat)"
real_jq="$(command -v jq)"
printf '#!/usr/bin/env bash\n[ "$("%s" "%s")" -lt %s ] && echo x >>"%s"\nexec "%s" "$@"\n' "$real_cat" "$CASE/clock" $((T0 + 40)) "$CASE/jq.log" "$real_jq" >"$CASE/bin/jq" && chmod +x "$CASE/bin/jq"
: >"$CASE/jq.log"
PATH="$CASE/bin:$PATH" run --max-sandboxes 1 -- true
once=$(grep -c x "$CASE/jq.log")
clock "$T0"; : >"$CASE/jq.log"
pool_changes "$others" $((T0 + 40)) ".sandboxes |= (.[:1] | map(if .busy.pid == $$ then .busy = null | .last_used = $((T0 + 40)) else . end))"
PATH="$CASE/bin:$PATH" run --max-sandboxes 1 --wait-secs 1000 -- true
check "a sandbox freed while a run waits: the run takes it" said "reused bx_fake1"
check "a sandbox freed while a run waits: within seconds" test "$("$real_cat" "$CASE/clock")" -le $((T0 + 50))
check "a sandbox freed while a run waits: quiet before the release" test "$(grep -c x "$CASE/jq.log")" -le $((once + 2))
busy_case wait-room
printf '#!/usr/bin/env bash\n[ "$("%s" "%s")" -lt %s ] && echo x >>"%s"\nexec "%s" "$@"\n' "$real_cat" "$CASE/clock" $((T0 + 40)) "$CASE/jq.log" "$real_jq" >"$CASE/bin/jq" && chmod +x "$CASE/bin/jq"
: >"$CASE/jq.log"
PATH="$CASE/bin:$PATH" run --max-sandboxes 1 -- true
once=$(grep -c x "$CASE/jq.log")
clock "$T0"; : >"$CASE/jq.log"
pool_changes "$others" $((T0 + 40)) ".sandboxes |= map(select(.slot != \"s-claim\" and .busy.pid != $$))"
PATH="$CASE/bin:$PATH" run --max-sandboxes 1 --wait-secs 1000 -- true
check "a place freed while a run waits: the run starts its own" said "started bx_fake2"
check "a place freed while a run waits: within seconds" test "$("$real_cat" "$CASE/clock")" -le $((T0 + 50))
check "a place freed while a run waits: quiet before the removal" test "$(grep -c x "$CASE/jq.log")" -le $((once + 2))

echo "== extra starts from the wallet =="
new_case wallet
jq -c '. + {extra_starts: "wallet", auto_topup: "off", wallet_dollars: 8}' "$CASE/evidence/gates/oc1.json" >"$CASE/r" && cp "$CASE/r" "$CASE/evidence/gates/oc1.json"
fake '.keepGoing = {mode: "wallet", enabled: false} | .wallet = {balanceDollars: 5} | .startLimitsWithWallet = {perDay: 6000, perHour: 2400, perMinute: 240}'
cp "$F/limits.json" "$F/limits.good"
n=0
while IFS='|' read -r row change; do
    n=$((n + 1))
    cp "$F/limits.good" "$F/limits.json"
    fake "$change"
    pool acquire --billed --pool "w$n"
    check "wallet: $row: it starts" rc_is 0
done <<'ROWS'
a free start|.
a free start with an empty wallet|.wallet.balanceDollars = 0
a paid start past the day of the plan|.nextStartDollars = 0.5 | .starts.day.used = 200
ROWS
: >"$F/calls.log"
while IFS='|' read -r row change text; do
    n=$((n + 1))
    cp "$F/limits.good" "$F/limits.json"
    fake "$change"
    pool acquire --billed --pool "w$n"
    check "wallet: $row: exit 4" rc_is 4
    check "wallet: $row: named" said "admission refused: $text"
done <<'ROWS'
the invoice is on|.keepGoing.enabled = true|extra-starts-not-wallet
no word on the invoice|del(.keepGoing.enabled)|extra-starts-not-wallet
the provider is on fail|.keepGoing.mode = "fail"|extra-starts-not-wallet
a balance above the recorded one|.wallet.balanceDollars = 9|wallet-changed
no balance|del(.wallet)|missing-counter
an empty wallet and a paid start|. + {nextStartDollars: 0.5, wallet: {balanceDollars: 0}}|starts-used-up: the included starts are used, and the wallet does not cover a paid start
a price above the balance|.nextStartDollars = 6|starts-used-up: the included starts are used, and the wallet does not cover a paid start
no price|del(.nextStartDollars)|next-start-paid
no limits with the wallet|del(.startLimitsWithWallet) + {nextStartDollars: 0.5}|missing-counter
the day of a free start is full|.starts.day.used = 200|remote-window-day
the day with the wallet is full|. * {nextStartDollars: 0.5, starts: {day: {used: 4800}}}|remote-window-day
ROWS
check "wallet: all rows were read" test "$n" = 14
check "wallet: a refusal sends no start" calls_are new 0
cp "$F/limits.good" "$F/limits.json"
jq -c '.auto_topup = "on"' "$CASE/evidence/gates/oc1.json" >"$CASE/r" && cp "$CASE/r" "$CASE/evidence/gates/oc1.json"
pool acquire --billed --pool topup
check "wallet: a record with automatic top-up is not used" said "admission refused: extra-starts-not-fail"

# shellcheck disable=SC2329
boat_places() { mkdir -p "$CASE/home/.himmel" && jq -cn --argjson e "$1" '{vm: {places: [{kind: "boat"} + $e]}}' >"$CASE/home/.himmel/config.json"; }
echo "== the test-machine image =="
saved="{\"named\":[{\"name\":\"$IMG\",\"status\":\"ready\"}]}"
new_case image-none
run -- true
check "no image on the account: exit 0" rc_is 0
check "no image on the account: said" said "no image $IMG"
check "no image on the account: a plain machine" bash -c '! grep -q -- "^new .*--from" "$0"' "$F/calls.log"
new_case image-default
echo "$saved" >"$F/snapshots"
run -- true
check "the repository's image starts the machine" grep -q -- "^new .*--from $IMG\$" "$F/calls.log"
touch "$F/fail-snapshots"
run -- true
check "an unread image list keeps the warm machine" said "reused bx_fake1 (0 starts)"
rm "$F/fail-snapshots"
new_case image-expired
echo "$saved" >"$F/snapshots"
run -- true
touch "$F/fail-snapshots"
clock $((T0 + 7200))
run -- true
check "an unread image list and an expired machine: a plain start" bash -c '! grep "^new " "$0" | tail -n 1 | grep -q -- "--from"' "$F/calls.log"
check "an unread image list and an expired machine: two starts" calls_are new 2
new_case image-left-lease
echo "$saved" >"$F/snapshots"
run -- true
jq -c '.sandboxes[0].busy = {pid: 99999999, since: 1, until: 2}' "$CASE/pool/shared/pool.json" >"$CASE/r" && cp "$CASE/r" "$CASE/pool/shared/pool.json"
touch "$F/fail-snapshots"
clock $((T0 + 7200))
pool acquire --billed
check "an unread image list and a left-over lease: acquire starts a plain machine" bash -c '! grep "^new " "$0" | tail -n 1 | grep -q -- "--from"' "$F/calls.log"
check "an unread image list and a left-over lease: two starts" calls_are new 2
new_case image-gone
echo "$saved" >"$F/snapshots"
run -- true
echo '{"named":[]}' >"$F/snapshots"
run -- true
check "a list without the image drops its warm machine" said "no image $IMG"
check "a list without the image: a plain start" bash -c '! grep "^new " "$0" | tail -n 1 | grep -q -- "--from"' "$F/calls.log"
check "a list without the image: two starts" calls_are new 2
new_case image-own
echo "$saved" >"$F/snapshots"
boat_places '{"snapshot":"mine"}'
run -- true
check "the entry's snapshot replaces it" grep -q -- '^new .*--from mine' "$F/calls.log"
new_case image-from
echo "$saved" >"$F/snapshots"
boat_places '{"snapshot":"mine"}'
run --from other -- true
check "--from wins" grep -q -- '^new .*--from other' "$F/calls.log"
new_case image-environment
echo "$saved" >"$F/snapshots"
run --environment base -- true
check "--environment wins: no image" bash -c 'grep -q -- "^new .*--environment base" "$0" && ! grep -q -- "--from" "$0"' "$F/calls.log"

echo "== a run that ends 125 leaves no warm machine =="
new_case setup-125
run -- sh -c 'exit 125'
check "a run ending 125: exit 125" rc_is 125
check "a run ending 125: its machine is deleted" gone bx_fake1
run -- true
check "a run ending 125: the next run gets a new machine" calls_are new 2
new_case setup-125-fanout
printf 'exit 125\n' >"$WT/scripts/t/test-125.sh"
printf 'scripts/t/%s\n' test-125.sh test-ok.sh >"$CASE/suites"
pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites" --max-sandboxes 1
check "a suite ending 125: its machine is deleted" gone bx_fake1
check "a suite ending 125: no later suite runs on that machine" printed "[ERROR] scripts/t/test-ok.sh"
new_case setup-125-stopped
printf 'exit 125\n' >"$WT/scripts/t/test-125.sh"
printf 'for _ in $(seq 600); do [ ! -e "%s/go" ] || break; sleep 0.05; done\n' "$CASE" >"$WT/scripts/t/test-wait.sh"
printf 'scripts/t/%s\n' test-125.sh test-wait.sh >"$CASE/suites"
(pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites" --max-sandboxes 2) &
for _ in $(seq 600); do ! ls "$CASE"/pool/shared/scratch.*/dead.bx_fake1 >/dev/null 2>&1 || break; sleep 0.05; done
kill -TERM "$(state '.sandboxes[0].busy.pid')"
: >"$CASE/go"
wait "$!"
check "a fanout stopped after a suite ended 125: that machine is deleted" gone bx_fake1

echo "== the day limit of vm.places, with no number of the caller =="
new_case place-budget
# shellcheck disable=SC2329
seeded() {
    mkdir -p "$CASE/pool/$1" && jq -cn --argjson n "$2" --argjson t "$T0" '{version: 1, sandboxes: [], starts: [range($n) | $t]}' >"$CASE/pool/$1/pool.json"
}
boat_places '{"startsPerDay": 200}'
seeded above 120
pool acquire --billed --pool above --max-starts-per-day place
check "a setting above 120: start 121 is admitted" rc_is 0
boat_places '{"startsPerDay": 50}'
seeded at 50
pool acquire --billed --pool at --max-starts-per-day place
check "a setting of 50: start 51 is refused" said "admission refused: local-day-budget"
boat_places '{}'
seeded unset 500
pool acquire --billed --pool unset --max-starts-per-day place
check "no setting: no local day limit" rc_is 0
fake '.starts.day.used = 199'
pool acquire --billed --pool last-one --max-starts-per-day place
check "no setting, one start left in the day window: admitted" rc_is 0
starts="$(calls new)"
fake '.starts.day.used = 200'
pool acquire --billed --pool none-left --max-starts-per-day place
check "no setting, the day window full: refused" said "admission refused: remote-window-day"
fake '.starts.day.used = 3 | .nextStartDollars = 0.03'
pool acquire --billed --pool none-paid --max-starts-per-day place
check "no setting, a paid next start: refused" said "admission refused: next-start-paid"
jq -c '. + {extra_starts: "wallet", auto_topup: "off", wallet_dollars: 8}' "$CASE/evidence/gates/oc1.json" >"$CASE/r" && cp "$CASE/r" "$CASE/evidence/gates/oc1.json"
fake '.keepGoing = {mode: "wallet", enabled: false} | .wallet = {balanceDollars: 5} | .startLimitsWithWallet = {perDay: 6000, perHour: 2400, perMinute: 240} | .nextStartDollars = 0.5 | .starts.day.used = 200'
pool acquire --billed --pool wallet-paid --max-starts-per-day place
check "a start the wallet would pay: refused" said "admission refused: included-starts-used"
fake 'del(.nextStartDollars)'
pool acquire --billed --pool wallet-unpriced --max-starts-per-day place
check "a missing price: refused" said "admission refused: next-start-paid"
check "no refused row sent a start" calls_are new "$starts"

echo "== idle sandboxes are deleted =="
new_case reap
run -- true
clock $((T0 + 599))
pool reap
check "before the idle TTL: reap exits 0" rc_is 0
check "before the idle TTL: nothing deleted" test ! -e "$F/ended.log"
pool status
check "status shows the idle seconds" printed "idle 599s of 600s"
check "status shows the remote start count and the extra-starts mode" printed "remote: 3/200 starts today, extra starts fail"
pool status --json
check "status --json counts the start" test "$(jq -r '.starts_last_day' "$CASE/out")" = 1
clock $((T0 + 600))
pool reap
check "at the idle TTL: reap exits 0" rc_is 0
check "at the idle TTL: the sandbox is deleted" grep -qx 'delete bx_fake1' "$F/ended.log"
check "at the idle TTL: the pool is empty" state_is '.sandboxes | length' 0
check "the burn is recorded" test "$(jq -r .seconds "$CASE/pool/shared/burn.jsonl")" = 600
run -- true
clock $((T0 + 1400))
run -- true
check "an expired sandbox is never reused" said "started bx_fake3"
check "an expired sandbox is deleted by the next command" grep -qx 'delete bx_fake2' "$F/ended.log"
jq '.sandboxes[0].busy = {pid: 2147483646, since: .sandboxes[0].last_used, until: (.sandboxes[0].last_used + 5000)}' "$CASE/pool/shared/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/shared/pool.json"
clock $((T0 + 2100))
pool reap
check "a lease of a dead process does not keep a sandbox alive" grep -qx 'delete bx_fake3' "$F/ended.log"
run -- true
: >"$F/fail-delete"
clock $((T0 + 3000))
pool reap
check "a failed delete: exit 6" rc_is 6
check "a failed delete: the sandbox stays recorded" state_is '.sandboxes[0].state' reaping
check "a failed delete: a stop is tried" grep -q '^stop bx_fake4 --yes$' "$F/calls.log"
run -- true
check "a sandbox being reaped is not reused" said "started bx_fake5"
rm "$F/fail-delete"
pool reap --idle-ttl-secs 1
check "the retried delete: exit 0" rc_is 0
check "the retried delete: gone" test ! -d "$F/sandboxes/bx_fake4"
mkdir -p "$F/sandboxes/bx_stray" "$F/sandboxes/bx_other"
jq -cn --arg l "$(cat "$CASE/pool/shared/id")" '{id: "bx_stray", state: "idle", labels: {"himmel-pool": $l, "himmel-pool-slot": "s-unknown"}}' >"$F/sandboxes/bx_stray/meta.json"
echo '{"id":"bx_other","state":"idle","labels":{"himmel-pool":"shared-0123456789abcdef","himmel-pool-slot":"s-unknown"}}' >"$F/sandboxes/bx_other/meta.json"
pool reap
check "an unrecorded sandbox of this pool is deleted" test ! -d "$F/sandboxes/bx_stray"
check "a same-named pool of another station is left alone" test -d "$F/sandboxes/bx_other"
rm -rf "$F/sandboxes/bx_other" "$F/sandboxes/bx_fake5"
clock $((T0 + 4000))
pool reap
check "a sandbox deleted outside the pool: reap exits 0" rc_is 0
check "a sandbox deleted outside the pool: it is forgotten" state_is '.sandboxes | length' 0

echo "== the watcher deletes an idle sandbox and exits =="
new_case watch
run -- true
pool reap --watch --interval 100
check "the watcher exits 0 once the pool is empty" rc_is 0
check "the watcher deleted the idle sandbox" grep -qx 'delete bx_fake1' "$F/ended.log"
check "the watcher waited out the idle TTL" test "$(cat "$CASE/clock")" -ge $((T0 + 600))
check "the watcher left no pid file" test ! -e "$CASE/pool/shared/watcher.pid"
new_case watch-quiet
run -- true
printf '#!/usr/bin/env bash\necho x >>"%s"\nexec "%s" "$@"\n' "$CASE/jq.log" "$(command -v jq)" >"$CASE/bin/jq" && chmod +x "$CASE/bin/jq"
PATH="$CASE/bin:$PATH" pool reap --watch --interval 10
check "a watcher of an unchanged pool: it still deletes on time" gone bx_fake1
check "a watcher of an unchanged pool: it deletes without delay" test "$(cat "$CASE/clock")" -le $((T0 + 640))
check "a watcher of an unchanged pool: it does not look every interval" test "$(grep -c x "$CASE/jq.log")" -le 60
new_case watch-dead-holder
run -- true
holder_dies_at $((T0 + 20))
jq --argjson pid "$holder" --argjson t "$T0" '.sandboxes[0].busy = {pid: $pid, since: $t, until: ($t + 5000)}' "$CASE/pool/shared/pool.json" >"$CASE/held" && mv "$CASE/held" "$CASE/pool/shared/pool.json"
PATH="$CASE/bin:$PATH" pool reap --watch --interval 10
kill "$holder" 2>/dev/null
rm "$CASE/bin/cat"
check "a watcher whose holder dies: it deletes the sandbox" gone bx_fake1
check "a watcher whose holder dies: it does not wait for the lease to end" test "$(cat "$CASE/clock")" -le $((T0 + 700))
new_case watch-fraction
run -- true
jq '.sandboxes[0].last_used += 0.5' "$CASE/pool/shared/pool.json" >"$CASE/frac" && mv "$CASE/frac" "$CASE/pool/shared/pool.json"
pool reap --watch --interval 10
check "a watcher of a pool with a fractional time: exit 0" rc_is 0
check "a watcher of a pool with a fractional time: it still deletes" gone bx_fake1
clock "$T0"
EXTRA_ENV="HIMMEL_BOAT_POOL_AUTOWATCH=1" run -- true
for _ in $(seq 100); do [ -e "$CASE/pool/shared/watcher.pid" ] || break; sleep 0.1; done
check "a run starts a watcher that deletes its sandbox" grep -qx 'delete bx_fake2' "$F/ended.log"

echo "== the watcher outlives the session that started it =="
deleted_soon() {
    for _ in $(seq 150); do grep -qx "delete $1" "$F/ended.log" 2>/dev/null && return 0; sleep 0.1; done
    return 1
}
scope_stub() {
    printf '#!/bin/sh\necho "$*" >>"%s"\n%s\nwhile [ "$1" != -- ]; do shift; done\nshift\nexec "$@"\n' "$CASE/scope.log" "$1" >"$CASE/bin/systemd-run"
    chmod +x "$CASE/bin/systemd-run"
}
new_case scope-stub
scope_stub :
PATH="$CASE/bin:$PATH" EXTRA_ENV="HIMMEL_BOAT_POOL_AUTOWATCH=1" run -- true
check "scope: the watcher is started in a user scope of its own" grep -qE -- '--user --scope .* reap --watch ' "$CASE/scope.log"
check "scope: the watcher there deletes the idle sandbox" deleted_soon bx_fake1
new_case scope-none
scope_stub 'exit 1'
PATH="$CASE/bin:$PATH" EXTRA_ENV="HIMMEL_BOAT_POOL_AUTOWATCH=1" run -- true
check "no user scope: the run still passes" rc_is 0
check "no user scope: one line names the command that ends the sandboxes" said "boat-pool.sh reap --pool shared"
check "no user scope: the old watcher deletes the idle sandbox" deleted_soon bx_fake1
new_case scope-slow
scope_stub "case \"\$*\" in *' reap --watch '*) sleep 1; : >'$CASE/joined' ;; esac"
PATH="$CASE/bin:$PATH" EXTRA_ENV="HIMMEL_BOAT_POOL_AUTOWATCH=1" run -- true
check "slow scope: the run returns only once the watcher is in it" test -e "$CASE/joined"
check "slow scope: the watcher there deletes the idle sandbox" deleted_soon bx_fake1
new_case scope-lost
scope_stub 'case "$*" in *"-- true") ;; *) exit 1 ;; esac'
PATH="$CASE/bin:$PATH" EXTRA_ENV="HIMMEL_BOAT_POOL_AUTOWATCH=1" run -- true
check "the scoped start fails: the run says how to end the sandboxes" said "boat-pool.sh reap --pool shared"
check "the scoped start fails: the old watcher deletes the idle sandbox" deleted_soon bx_fake1
for broken in watcher.lock watcher.pid; do
    new_case "claim-$broken"
    scope_stub :
    mkdir -p "$CASE/pool/shared/$broken"
    PATH="$CASE/bin:$PATH" EXTRA_ENV="HIMMEL_BOAT_POOL_AUTOWATCH=1" run -- true
    check "$broken cannot be written: the run still passes" rc_is 0
    check "$broken cannot be written: the run says so" said "cannot claim the pool's watcher"
    check "$broken cannot be written: the run says how to end the sandboxes" said "boat-pool.sh reap --pool shared"
    check "$broken cannot be written: no scope is started" test ! -e "$CASE/scope.log"
    check "$broken cannot be written: the watcher without a scope deletes the idle sandbox" deleted_soon bx_fake1
done
claim_with_pid_of() {
    new_case "claim-$1"
    shift
    scope_stub :
    mkdir -p "$CASE/pool/shared/watcher.lock"
    "$@" >/dev/null 2>&1 &
    other=$!
    echo "$other" >"$CASE/pool/shared/watcher.pid"
    check "no lock, the number is taken: its program runs" kill -0 "$other"
    PATH="$CASE/bin:$PATH" EXTRA_ENV="HIMMEL_BOAT_POOL_AUTOWATCH=1" run -- true
}
claim_with_pid_of running bash -c 'while :; do sleep 0.2; done' boat-pool.sh reap --watch --pool shared
check "no lock, a watcher runs: the run passes" rc_is 0
check "no lock, a watcher runs: the run made its sandbox" test "$(state '.sandboxes[0].id')" = bx_fake1
check "no lock, a watcher runs: no second one is started" not_said "the watcher stays in this session's scope"
check "no lock, a watcher runs: watcher.pid still names it" grep -qx "$other" "$CASE/pool/shared/watcher.pid"
kill "$other" 2>/dev/null
wait "$other" 2>/dev/null
claim_with_pid_of other-pool bash -c 'while :; do sleep 0.2; done' boat-pool.sh reap --watch --pool shared2
check "no lock, the number is another pool's watcher: a watcher deletes the idle sandbox" deleted_soon bx_fake1
kill "$other" 2>/dev/null
wait "$other" 2>/dev/null
claim_with_pid_of reused sleep 30
check "no lock, the number is another program's: a watcher deletes the idle sandbox" deleted_soon bx_fake1
kill "$other" 2>/dev/null
wait "$other" 2>/dev/null
new_case proof-unreadable-log
printf '#!/bin/sh\nfor a; do :; done\ncase "$a" in */err) exit 2 ;; esac\nexec %s "$@"\n' "$(command -v grep)" >"$CASE/bin/grep"
chmod +x "$CASE/bin/grep"
PATH="$CASE/bin:$PATH" TMPDIR="$WORK/tmp" EVIDENCE_REPO="$REPO_ROOT" bash "$REPO_ROOT/scripts/evidence/drivers/himmel/13851.sh" >"$CASE/out" 2>"$CASE/err"
rc=$?
check "the proof script, the run's log cannot be read: it fails" rc_is 1
check "the proof script, the run's log cannot be read: it says so" printed "stderr cannot be read"
new_case stopped
(EXTRA_ENV="HIMMEL_BOAT_POOL_AUTOWATCH=1" LOG=held- run -- sh -c ": >'$CASE/ready'; n=0; while [ ! -e '$CASE/go' ] && [ \$n -lt 1200 ]; do sleep 0.05; n=\$((n + 1)); done"; exit "$rc") &
HOLD=$!
for _ in $(seq 600); do [ ! -e "$CASE/ready" ] || break; sleep 0.05; done
kill -TERM "$(state '.sandboxes[0].busy.pid')"
: >"$CASE/go"
held_ends
check "a stopped run: exit 143" test "$HOLD_RC" = 143
check "a stopped run: it leaves a watcher that deletes the idle sandbox" deleted_soon bx_fake1
new_case nowatch
scope_stub :
PATH="$CASE/bin:$PATH" EXTRA_ENV="HIMMEL_BOAT_POOL_AUTOWATCH=1" run --no-watch -- true
check "--no-watch: no watcher is started" test ! -e "$CASE/scope.log"
if systemd-run --user --scope --quiet --collect -- true >/dev/null 2>&1; then
    new_case realscope
    unit="boat-pool-test-$$"
    systemd-run --user --scope --quiet --collect --unit="$unit" -- env -i PATH="$PATH" HOME="$CASE/home" \
        XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-}" DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-}" \
        HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$CASE/bin/boat" HIMMEL_BOAT_STATE="$CASE/state" HIMMEL_BOAT_EVIDENCE="$CASE/evidence" \
        HIMMEL_BOAT_POOL_STATE="$CASE/pool" HIMMEL_BOAT_CLOCK="$CASE/clock" HIMMEL_BOAT_POOL_AUTOWATCH=1 \
        sh -c '"$@"; echo $? >"$0"; exec sleep 300' "$CASE/ran" \
        bash "$POOL_SH" run --billed --worktree "$WT" --idle-ttl-secs 86400 --interval 1 -- true >"$CASE/out" 2>"$CASE/err" &
    session=$!
    for _ in $(seq 600); do [ ! -s "$CASE/ran" ] || break; sleep 0.1; done
    check "the run in the session scope ended and passed" grep -qx 0 "$CASE/ran"
    watcher="$(cat "$CASE/pool/shared/watcher.pid" 2>/dev/null)"
    check "the session scope is stopped" systemctl --user stop "$unit.scope"
    check "a stopped session scope leaves the watcher running" kill -0 "${watcher:-none}"
    kill "$session" 2>/dev/null
    wait "$session" 2>/dev/null
    [ -z "$watcher" ] || kill "$watcher" 2>/dev/null
else
    echo "  [SKIP] the real scope row: no user systemd here"
fi

echo "== two sandboxes answer at once =="
new_case together
for id in bx_one bx_two; do
    mkdir -p "$F/sandboxes/$id/root"
    : >"$F/sandboxes/$id/running"
done
answer() { "$CASE/bin/boat" exec "$1" --json -- sh -c "$2"; }
answer bx_one "echo first; : >'$CASE/said'; n=0; while [ ! -e '$CASE/go' ] && [ \$n -lt 1200 ]; do sleep 0.05; n=\$((n + 1)); done" >"$CASE/one.json" &
for _ in $(seq 600); do [ ! -e "$CASE/said" ] || break; sleep 0.05; done
answer bx_two "echo second" >"$CASE/two.json"
: >"$CASE/go"
wait "$!"
check "the first of two commands at once keeps its own output" test "$(jq -r .stdout "$CASE/one.json")" = first
check "the second of two commands at once keeps its own output" test "$(jq -r .stdout "$CASE/two.json")" = second

echo "== fanout =="
new_case fanout
printf '%s\n' scripts/t/test-ok.sh '# a comment' scripts/t/test-red.sh scripts/t/test-ok2.sh >"$CASE/suites"
pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites" --max-sandboxes 2
check "fanout with a red suite: exit 1" rc_is 1
check "fanout scales up to the cap" calls_are new 2
check "fanout reports a pass with its exit code" printed "[PASS] scripts/t/test-ok.sh (rc=0, bx_fake"
check "fanout reports the exact failing exit code" printed "[FAIL] scripts/t/test-red.sh (rc=7, bx_fake"
check "fanout shows the failing suite's output" printed red-suite
check "fanout leaves no sandbox leased" state_is '[.sandboxes[] | select(.busy != null)] | length' 0
printf '%s\n' scripts/t/test-ok.sh scripts/t/test-ok2.sh >"$CASE/suites"
pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites" --max-sandboxes 2
check "a green fanout: exit 0" rc_is 0
check "a second fanout starts nothing" calls_are new 2
echo '../outside/test-x.sh' >"$CASE/suites"
pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites"
check "a suite path outside the worktree: exit 2" rc_is 2
printf '%s\n' scripts/t/test-ok.sh >"$CASE/suites"
: >"$F/fail-extend"
pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites"
check "a sandbox that cannot be extended: exit 125" rc_is 125
check "a sandbox that cannot be extended: reported, not passed" printed "[ERROR] scripts/t/test-ok.sh"
check "a sandbox that cannot be extended: dropped" grep -q '^delete bx_fake' "$F/ended.log"
rm "$F/fail-extend"

echo "== drain and malformed state =="
mkdir -p "$F/sandboxes/bx_other"
echo '{"id":"bx_other","state":"idle","labels":{"himmel-pool":"shared-0123456789abcdef","himmel-pool-slot":"s-unknown"}}' >"$F/sandboxes/bx_other/meta.json"
pool drain
check "drain: exit 0" rc_is 0
check "drain: only the sandbox of another station is left" test "$(ls "$F/sandboxes")" = bx_other
check "drain: the pool is empty" state_is '.sandboxes | length' 0
run -- true
: >"$F/calls.log"
echo '{"version":1,"sandboxes":"none"}' >"$CASE/pool/shared/pool.json"
run -- true
check "a malformed state: run exits 2" rc_is 2
check "a malformed state: named" said "the pool state is malformed"
pool acquire --billed
check "a malformed state: acquire exits 2" rc_is 2
pool status
check "a malformed state: status exits 2" rc_is 2
check "a malformed state: nothing is started or dispatched" bash -c '! grep -qE "^(new|exec|push)" "$0"' "$F/calls.log"
: >"$CASE/pool/shared/pool.json"
run -- true
check "an empty state file is malformed too" rc_is 2
pool drain
check "drain on a malformed state: exit 0" rc_is 0
check "drain on a malformed state: only the sandbox of another station is left" test "$(ls "$F/sandboxes")" = bx_other
check "drain on a malformed state: the file is set aside" compgen -G "$CASE/pool/shared/pool.json.malformed.*"
run -- true
check "after the drain the pool works again" rc_is 0
: >"$F/fail-delete"
: >"$F/fail-stop"
pool drain
check "a drain that cannot delete: exit 6" rc_is 6
check "a drain that cannot delete: the sandbox stays recorded" state_is '.sandboxes | length' 1
rm "$F/fail-delete" "$F/fail-stop"
: >"$F/list-garbage"
: >"$CASE/pool/shared/pool.json"
pool drain
check "a list response of another shape: drain exits 6" rc_is 6
check "a list response of another shape: named" said "cannot list the pool's sandboxes"
rm "$F/list-garbage"

echo "== failed pool updates =="
new_case update
run -- true
check "seed a warm sandbox" rc_is 0
cp "$CASE/pool/shared/pool.json" "$CASE/before" || exit 1
ln -s "$(command -v jq)" "$CASE/bin/real-jq" || exit 1
cat >"$CASE/bin/jq" <<'SH'
#!/usr/bin/env bash
if [[ $1 == -cse && $FAULT == read ]]; then kill -TERM "$$"; fi
if [[ $1 == -ce && $2 == '.state | select('* ]]; then
    case "$FAULT" in
        interrupted) kill -TERM "$$" ;;
        invalid) exec real-jq "$@" <<<'{"state":{"version":0}}' ;;
        empty) exit 0 ;;
    esac
fi
exec real-jq "$@"
SH
chmod +x "$CASE/bin/jq"
PATH="$CASE/bin:$PATH" EXTRA_ENV="FAULT=read" pool status
check "interrupted read: exits 2" rc_is 2
check "interrupted read: does not recommend a drain" not_said "drain"
for fault in interrupted invalid empty; do
    cp "$CASE/before" "$CASE/pool/shared/pool.json" || exit 1
    PATH="$CASE/bin:$PATH" EXTRA_ENV="FAULT=$fault" pool reap
    check "$fault update: exits 2" rc_is 2
    check "$fault update: reports the unchanged file" said "pool state unchanged"
    check "$fault update: keeps every byte" cmp -s "$CASE/before" "$CASE/pool/shared/pool.json"
    pool status --json
    check "$fault update: status works without a drain" rc_is 0
done

echo "== races and failed syncs =="
new_case race
printf '#!/usr/bin/env bash\njq %s %s >%s.tmp && mv %s.tmp %s\n' "'.sandboxes |= map(select(.state != \"starting\"))'" \
    "$CASE/pool/shared/pool.json" "$CASE/pool/shared/pool.json" "$CASE/pool/shared/pool.json" "$CASE/pool/shared/pool.json" >"$F/on-new"
chmod +x "$F/on-new"
pool acquire --billed
check "a slot dropped while its start runs: exit 4" rc_is 4
check "a slot dropped while its start runs: the new sandbox is deleted" grep -qx 'delete bx_fake1' "$F/ended.log"
new_case takeover
printf '#!/usr/bin/env bash\njq --argjson p %s %s %s >%s.tmp && mv %s.tmp %s\n' "$$" "'.sandboxes |= map(if .busy != null then .busy.pid = \$p else . end)'" \
    "$CASE/pool/shared/pool.json" "$CASE/pool/shared/pool.json" "$CASE/pool/shared/pool.json" "$CASE/pool/shared/pool.json" >"$F/on-exec"
chmod +x "$F/on-exec"
run -- true
check "a lease taken over during the run: the run still returns its code" rc_is 0
check "a lease taken over during the run: the new owner keeps it" state_is '.sandboxes[0].busy.pid' "$$"
check "a lease taken over during the run: its TTL is not shortened" bash -c 'grep -qx "extend bx_fake1 --ttl 600" "$0"; [ "$?" = 1 ]' "$F/calls.log"
rm "$F/on-exec"
new_case evict
run -- true
run --type default --max-sandboxes 1 --max-starts-per-day 1 -- true
check "a replacement the day budget refuses: exit 125" rc_is 125
check "a replacement the day budget refuses: named" said "admission refused: local-day-budget; idle bx_fake1 is kept"
check "a replacement the day budget refuses: the idle sandbox is kept" state_is '.sandboxes[0].state' warm
check "a replacement the day budget refuses: nothing deleted" test ! -e "$F/ended.log"
fake '.keepGoing.mode = "wallet"'
run --type default --max-sandboxes 1 -- true
check "a replacement the account refuses: exit 125" rc_is 125
check "a replacement the account refuses: named" said "admission refused: extra-starts-not-fail; idle bx_fake1 is kept"
check "a replacement the account refuses: the idle sandbox stays warm and free" state_is '.sandboxes[0] | [.state, .busy] | tostring' '["warm",null]'
check "a replacement the account refuses: no start sent" calls_are new 1
check "a replacement the account refuses: nothing deleted" test ! -e "$F/ended.log"
fake '.keepGoing.mode = "fail"'
run --type default --max-sandboxes 1 -- true
check "a full pool with an idle sandbox of another type: exit 0" rc_is 0
check "a full pool with an idle sandbox of another type: it is replaced" said "of another configuration to make room"
check "a full pool with an idle sandbox of another type: one sandbox left" state_is '.sandboxes | length' 1
: >"$F/fail-delete"
: >"$F/fail-stop"
: >"$F/list-bare"
clock $((T0 + 5000))
pool reap
check "a failed delete with an unlabelled list row: exit 6" rc_is 6
check "a failed delete with an unlabelled list row: the sandbox stays recorded" state_is '.sandboxes | length' 1
rm "$F/fail-delete" "$F/fail-stop" "$F/list-bare"
new_case failsync
: >"$F/fail-git"
run -- true
check "a checkout that cannot be recorded: exit 125" rc_is 125
check "a checkout that cannot be recorded: named" said "cannot record the synced checkout"
check "a checkout that cannot be recorded: both sandboxes deleted" test "$(grep -c '^delete ' "$F/ended.log")" = 2
fi

tree_of() (
    cd "$F/sandboxes/$1/root/home/user/himmel-wt" && find . -path ./.git -prune -o -print | sort | while IFS= read -r p; do
        if [ -L "$p" ]; then printf 'l %s %s\n' "$p" "$(readlink "$p")"
        elif [ -d "$p" ]; then printf 'd %s %s\n' "$p" "$(ls -ld "$p" | cut -c1-10)"
        else printf 'f %s %s %s\n' "$p" "$(ls -ld "$p" | cut -c1-10)" "$(cksum <"$p")"; fi
    done
)
same_as_full() {
    local got
    got="$(tree_of bx_fake1)"
    jq '.sandboxes[].worktree = ""' "$CASE/pool/shared/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/shared/pool.json"
    LOG=full- other -- true
    [ "$rc" = 0 ] && grep -qF 'synced 11 changed' "$CASE/full-err" && [ -n "$got" ] && [ "$got" = "$(tree_of bx_fake1)" ]
}
two_trees() {
    new_case "$1"
    ln -s a.txt "$WT/link"
    mkdir -p "$WT/sub dir"
    echo spaced >"$WT/sub dir/a file"
    echo dashed >"$WT/-dash"
    echo umlaut >"$WT/ümlaut.txt"
    WT2="$CASE/wt2"
    cp -R "$WT" "$WT2"
}
other() { pool run --billed --worktree "$WT2" "$@"; }
box_dir() { printf '%s/sandboxes/bx_fake1/root/home/user/himmel-wt' "$F"; }
wrap_boat() {
    mv "$CASE/bin/boat" "$CASE/bin/boat.real"
    cat >"$CASE/bin/boat"
    chmod +x "$CASE/bin/boat"
}
remote_state() {
    local meta="$F/sandboxes/bx_fake1/meta.json"
    jq --arg state "$1" '.state = $state' "$meta" >"$F/changed" && mv "$F/changed" "$meta"
}
sleeping_machine() {
    local meta="$F/sandboxes/bx_fake1/meta.json"
    pool acquire --billed
    remote_state stopped
    wrap_boat <<SH
#!/usr/bin/env bash
if [ "\$1" = resume ]; then
    echo "\$*" >>"$F/calls.log"
    [ "\$2" = bx_fake1 ] && [ ! -e "$F/fail-resume" ] || exit 1
    jq '.state = "idle"' "$meta" >"$F/awake" && mv "$F/awake" "$meta" || exit 1
    jq '.starts.day.used += 1' "$F/limits.json" >"$F/woken" && mv "$F/woken" "$F/limits.json"
    exit
fi
exec "$CASE/bin/boat.real" "\$@"
SH
}

if [ -z "$groups" ]; then
new_case start-reasons
wrap_boat <<SH
#!/usr/bin/env bash
if [ "\$1" = new ]; then
    echo new >>"$F/calls.log"
    cat "$F/new.out"
    cat "$F/new.err" >&2
    exit 7
fi
exec "$CASE/bin/boat.real" "\$@"
SH
: >"$F/new.err"
printf '%s\n' '{"event":"creating"}' '{"event":"error","error":"no machine available"}' >"$F/new.out"
pool acquire --billed
check "a JSON error: exit 4" rc_is 4
check "a JSON error: the reason is printed" said "no machine available"
echo '{"message":"maintenance in progress"}' >"$F/new.out"
pool acquire --billed
check "a JSON message: the reason is printed" said "maintenance in progress"
echo "bad argument" >"$F/new.err"
pool acquire --billed
check "the error stream comes first" said "bad argument"
check "the second reason is omitted" not_said "maintenance in progress"
: >"$F/new.err"
: >"$F/new.out"
pool acquire --billed
check "a silent refusal: the exit code and status page" said "exit 7, see https://status.boat.dev"
printf '{"event":"error","error":"%s"}\n' "ghp""_0123456789abcdefghijklmnopqrstuvwxyz" >"$F/new.out"
pool acquire --billed
check "a key-shaped JSON reason is withheld" not_said "0123456789abcdef"
check "none of the five failed starts is retried" calls_are new 5

for condition in gone error stopping; do
    new_case "unusable-$condition"
    pool acquire --billed
    if [ "$condition" = gone ]; then mv "$F/sandboxes/bx_fake1" "$F/gone"; else remote_state "$condition"; fi
    run --max-sandboxes 1 -- cat a.txt
    check "$condition: the same run gets a replacement" rc_is 0
    check "$condition: rejected before preparation" said "bx_fake1 is no longer usable"
    check "$condition: the replacement ran the command" printed alpha
    check "$condition: only the replacement stays in the pool" state_is '[.sandboxes[].id] | tostring' '["bx_fake2"]'
    check "$condition: the old machine is not resumed" calls_are resume 0

    new_case "acquire-$condition"
    pool acquire --billed
    if [ "$condition" = gone ]; then mv "$F/sandboxes/bx_fake1" "$F/gone"; else remote_state "$condition"; fi
    pool acquire --billed --max-sandboxes 1
    check "$condition: acquire succeeds" rc_is 0
    check "$condition: acquire offers only the replacement" test "$(cat "$CASE/out")" = bx_fake2
done
new_case acquire-sleeping
sleeping_machine
pool acquire --billed --max-starts-per-day 1
check "acquire: the wake needs a start" rc_is 4
check "acquire: a refused wake offers no machine" test ! -s "$CASE/out"
check "acquire: a refused wake sends no resume" calls_are resume 0
pool acquire --billed --max-sandboxes 1
check "acquire: a stopped machine is resumed" calls_are resume 1
check "acquire: the resumed machine is offered" printed bx_fake1
check "acquire: the wake is counted" state_is '.starts | length' 2
check "acquire: the machine is left free" state_is '.sandboxes[0].busy' null
pool acquire --billed --count 2
remote_state stopped
pool acquire --billed --max-starts-per-day 3
check "acquire: an awake machine suffices" test "$(cat "$CASE/out")" = bx_fake2
check "acquire: no extra resume" calls_are resume 1

new_case acquire-race
pool acquire --billed
cat >"$F/on-new" <<SH
#!/usr/bin/env bash
if [ -d "$F/sandboxes/bx_fake1" ]; then mv "$F/sandboxes/bx_fake1" "$F/gone"; fi
SH
chmod +x "$F/on-new"
pool acquire --billed --count 2 --max-sandboxes 2
check "acquire: a machine lost during a start is replaced" test "$(cat "$CASE/out")" = $'bx_fake2\nbx_fake3'

new_case wake-no-timeout
sleeping_machine
mkdir "$CASE/tools"
while IFS= read -r tool; do ln -s "$tool"/* "$CASE/tools/" 2>/dev/null; done < <(tr ':' '\n' <<<"$PATH")
rm -f "$CASE/tools/timeout" "$CASE/tools/gtimeout"
PATH="$CASE/tools" run -- true
check "wake without GNU timeout: the command runs" rc_is 0
check "wake without GNU timeout: the resume reached Boat" calls_are resume 1
check "wake without GNU timeout: the machine is kept" state_is '.sandboxes[0].id' bx_fake1

new_case hung-cli
mkdir "$CASE/tools"
printf '#!/bin/sh\n[ "$1" != --foreground ] || shift\necho "$3" >>"%s"\nshift 3\nexec "$@"\n' "$CASE/limits.log" >"$CASE/tools/timeout" && chmod +x "$CASE/tools/timeout"
PATH="$CASE/tools:$PATH" run --timeout 77 -- true
check "hung CLI: the command runs" rc_is 0
check "hung CLI: the remote command also has a limit on this computer" grep -qx 137 "$CASE/limits.log"
check "hung CLI: every other call has one too" grep -qx 600 "$CASE/limits.log"

new_case wake-lost
pool acquire --billed
remote_state stopped
wrap_boat <<SH
#!/usr/bin/env bash
if [ "\$1" = limits ]; then
    jq '.sandboxes = []' "$CASE/pool/shared/pool.json" >"$CASE/empty" && mv "$CASE/empty" "$CASE/pool/shared/pool.json"
fi
exec "$CASE/bin/boat.real" "\$@"
SH
run -- true
check "wake: an empty pool during admission reports the lost lease" said "admission refused: lease-lost"
check "wake: a lost lease sends no resume" calls_are resume 0
check "wake: a lost lease books no start" state_is '.starts | length' 1

new_case unreadable-list
pool acquire --billed
: >"$F/list-garbage"
pool acquire --billed
check "acquire: an unreadable list refuses reuse" rc_is 4
check "acquire: an unreadable list offers nothing" test ! -s "$CASE/out"
run -- true
check "an unreadable list stops reuse" rc_is 125
check "an unreadable list leaves the machine available" state_is '.sandboxes[0] | [.state, .busy] | tostring' '["warm",null]'
check "an unreadable list sends no delete" calls_are delete 0

new_case failed-wake
sleeping_machine
: >"$F/fail-resume"
run -- true
check "a failed resume stops this run" rc_is 125
check "a failed resume drops the machine" gone bx_fake1
check "a failed resume clears its slot" state_is '.sandboxes | length' 0
check "a failed resume still costs a start" state_is '.starts | length' 2
check "a failed resume starts no replacement" calls_are new 1
run -- true
check "the next run gets a new machine" said "started bx_fake2"
check "the failed resume is never retried" calls_are resume 1

new_case wake
sleeping_machine
run --max-starts-per-day 1 -- true
check "wake: the local budget refuses it" said "admission refused: local-day-budget"
check "wake: the refused machine is free again" state_is '.sandboxes[0].busy' null
for window in minute hour day; do
    fake ".starts.$window.used = .starts.$window.limit"
    run -- true
    check "wake: the $window window refuses it" said "admission refused: remote-window-$window"
    fake ".starts.$window.used = 0"
done
check "wake: refusal sends no resume" calls_are resume 0
check "wake: refusal sends no extension" calls_are extend 0
check "wake: no refused start is booked" state_is '.starts | length' 1
fake '.starts.day.used = 1'
run --max-sandboxes 1 -- true
check "wake: the existing machine runs" rc_is 0
check "wake: one start is reported" said "reused bx_fake1 (1 start)"
run --max-starts-per-day 2 -- true
check "wake: awake reuse costs nothing at the cap" said "reused bx_fake1 (0 starts)"
check "wake: one resume" calls_are resume 1
check "wake: no replacement" calls_are new 1
pool status --json
check "wake: the account and pool agree" jq -e '.starts_last_day == 2 and .remote.starts_day_used == 2' "$CASE/out"
fi

checkout_modes() {
    local kind
    for kind in file folder; do
        new_case "mode-$kind"
        mkdir "$CASE/tree"
        if [ "$kind" = file ]; then
            touch "$CASE/tree/victim" "$CASE/outside"
        else
            mkdir "$CASE/tree/victim" "$CASE/outside"
        fi
        chmod 700 "$CASE/tree/victim" "$CASE/outside"
        cat >"$CASE/bin/chmod" <<'SH'
#!/usr/bin/env bash
for p in "$@"; do
    if [ "$p" = ./victim ]; then mv victim ../moved && ln -s ../outside victim || exit 1; fi
done
exec /bin/chmod "$@"
SH
        chmod +x "$CASE/bin/chmod"
        sed -n "/^IFS= read -r -d '' TREE_PY <<'PY'/,/^PY$/p; /^record_checkout() {/,/^}/p" "$POOL_SH" >"$CASE/record.sh"
        cat >"$CASE/swap.py" <<'PY'
import os
real = os.fchmod
def swap(fd, mode):
    if os.path.samestat(os.fstat(fd), os.lstat("victim")):
        os.rename("victim", "../moved")
        os.symlink("../outside", "victim")
    real(fd, mode)
os.fchmod = swap
PY
        # shellcheck disable=SC2329
        (
            cd "$CASE/tree" || exit 1
            boat_cli() { while [ "$1" != -- ]; do shift; done; shift; PATH="$CASE/bin:$PATH" "$@"; }
            tree_remote() { shift; python3 -I -c "$(cat ../swap.py)
$TREE_PY" "$@"; }
            # shellcheck source=/dev/null
            . ../record.sh && DEST=. record_checkout bx_fake1 full
        )
        check "mode swap: $kind recording succeeded" test "$?" = 0
        check "mode swap: the $kind was replaced" test -L "$CASE/tree/victim"
        check "mode swap: the outside $kind kept its mode" test "$(ls -ld "$CASE/outside" | cut -c2-10)" = rwx------
    done
    new_case manifest-write
    sed -n '/^manifest() {/,/^}/p' "$POOL_SH" >"$CASE/manifest.sh"
    # shellcheck disable=SC2329
    (
        # shellcheck source=/dev/null
        . "$CASE/manifest.sh"
        secret_path() { return 1; }
        printf() { [ "$2" != a.txt ] || return 1; builtin printf '%s\0' "$2"; }
        manifest "$WT" "$CASE/list"
    )
    check "a failed write between two paths stops the manifest" test "$?" = 1

    two_trees modes
    chmod 600 "$WT/a.txt"
    chmod 700 "$WT/b.txt" "$WT/sub dir"
    run -- true
    check "full copy: plain file mode" test "$(ls -ld "$(box_dir)/a.txt" | cut -c1-10)" = -rw-r--r--
    check "full copy: executable mode" test "$(ls -ld "$(box_dir)/b.txt" | cut -c1-10)" = -rwxr-xr-x
    check "full copy: folder mode" test "$(ls -ld "$(box_dir)/sub dir" | cut -c1-10)" = drwxr-xr-x
    echo changed >"$WT/a.txt"
    run -- true
    check "warm copy: matching modes and digest" said "synced 1 changed"
    check "warm copy: no fallback" not_said "copying the whole checkout"
    wrap_boat <<SH
#!/usr/bin/env bash
for a in "\$@"; do
    case "\$a" in prune|modes) echo '{"exitCode":0,"stdout":"no-python3\n","stdoutTruncated":false}'; exit 0 ;; esac
done
exec "$CASE/bin/boat.real" "\$@"
SH
    run -- cat a.txt
    check "missing python3: named" said "python3 is missing"
    check "missing python3: full copy" said "copying the whole checkout"
    check "missing python3: the run passes" rc_is 0
    check "missing python3: the file arrived" printed changed
    check "missing python3: plain file mode" test "$(ls -ld "$(box_dir)/a.txt" | cut -c1-10)" = -rw-r--r--
    check "missing python3: executable mode" test "$(ls -ld "$(box_dir)/b.txt" | cut -c1-10)" = -rwxr-xr-x
    check "missing python3: folder mode" test "$(ls -ld "$(box_dir)/sub dir" | cut -c1-10)" = drwxr-xr-x
}

differences() {
    echo "== another worktree on a warm sandbox ($SHELL_UNDER_TEST) =="
    two_trees "diff-$1"
    echo changed >"$WT2/a.txt"
    chmod +x "$WT2/b.txt"
    rm "$WT2/link" && ln -s b.txt "$WT2/link"
    echo more >"$WT2/-new file"
    rm "$WT2/sub dir/a file"
    run -- true
    : >"$F/pushed.log"
    other -- sh -c 'cat a.txt && test -x b.txt && test "$(readlink link)" = b.txt && test ! -e "sub dir" && cat ./-dash ümlaut.txt'
    check "other-worktree: exit 0" rc_is 0
    check "a changed file: the new content" printed changed
    check "only the files that differ are sent" test "$(sent)" = "-new file a.txt"
    check "the log line shows the difference" said "synced 3 changed"
    check "no full copy" not_said "copying the whole checkout"
    check "the checkout equals a full copy" same_as_full

    two_trees "left-$1"
    run -- sh -c 'echo x >planted.log && echo x >untracked && mkdir -p empty/deeper locked && echo x >locked/f && chmod 000 locked &&
        chmod +x a.txt && chmod 600 b.txt && ln -sf b.txt link && rm ./-dash && mkdir ./-dash && ln -s /etc stray &&
        mkdir -p .git/hooks && echo "exit 1" >.git/hooks/pre-commit && chmod +x .git/hooks/pre-commit && git config core.planted yes &&
        git update-index --assume-unchanged "sub dir/a file" && echo tampered >"sub dir/a file" && echo x >../outside &&
        mkdir -p ../himmel-wt-ctl-left/locked && echo x >../himmel-wt-ctl-left/keep && chmod 000 ../himmel-wt-ctl-left/locked'
    check "planted: the first run made its leftovers" rc_is 0
    : >"$F/pushed.log"
    other -- sh -c 'test ! -e planted.log || exit 11; test ! -e untracked || exit 12; test ! -e empty || exit 13; test ! -e locked || exit 14
        test ! -x a.txt || exit 15; test "$(readlink link)" = a.txt || exit 16; test -f ./-dash || exit 17; test ! -L stray || exit 18
        test ! -e .git/hooks/pre-commit || exit 19; test -z "$(git config --get core.planted)" || exit 20
        grep -qx spaced "sub dir/a file" || exit 21; ! git ls-files -v | grep -q "^h" || exit 22; test -z "$(git status --porcelain)"'
    check "a planted ignored file, untracked file, empty folder, mode, link, hook, config line and hidden file are all gone" rc_is 0
    check "planted: only the repaired files are sent" test "$(sent)" = "-dash sub dir/a file"
    check "planted: no full copy" not_said "copying the whole checkout"
    check "a control folder an earlier run left is gone after a warm copy" test ! -e "$(box_dir)-ctl-left"
    check "a file outside the checkout stays, as after a full copy" test -f "$(box_dir)/../outside"
    check "planted: the checkout equals a full copy" same_as_full
    check "a full copy keeps the file outside the checkout too" test -f "$(box_dir)/../outside"

    two_trees "writer-$1"
    run -- sh -c 'exec 9>>b.txt; p=$(cd .. && pwd); (n=0; while [ ! -e "$p/go" ] && [ $n -lt 600 ]; do sleep 0.05; n=$((n + 1)); done; echo late >&9 && : >"$p/wrote") >/dev/null 2>&1 &'
    other -- sh -c ': >../go; n=0; while [ ! -e ../wrote ] && [ $n -lt 600 ]; do sleep 0.05; n=$((n + 1)); done; test -e ../wrote && cat b.txt'
    check "a writer the last run left open: it wrote" rc_is 0
    check "a writer the last run left open: it cannot change this checkout" test "$(cat "$CASE/out")" = beta

    two_trees "outward-$1"
    run -- sh -c 'mv "sub dir" ../moved && ln -s ../moved "sub dir" && chmod 755 "../moved/a file" && chmod 755 b.txt && ln b.txt ../held &&
        mkdir ../himmel-wt.old && echo x >../himmel-wt.old/mine && echo x >z.log && chmod 000 z.log'
    check "links that lead outside: planted" rc_is 0
    other -- sh -c 'test ! -L "sub dir" && test ! -e z.log && test -x "../moved/a file" || exit 31; test -x ../held || exit 32; test -f ../himmel-wt.old/mine || exit 33'
    check "a linked folder, a hard link and a folder beside the checkout: nothing outside is changed" rc_is 0
    check "a file nobody can read: no full copy" not_said "copying the whole checkout"
    jq '.sandboxes[].worktree = ""' "$CASE/pool/shared/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/shared/pool.json"
    other -- test -f ../himmel-wt.old/mine
    check "the forced full copy keeps the folder beside the checkout" rc_is 0
    check "the forced full copy sends all files" said "synced 11 changed"

    two_trees "halfway-$1"
    run -- sh -c 'mkdir ../.pool-old-half && echo x >../.pool-old-half/f'
    jq '.sandboxes[].worktree = ""' "$CASE/pool/shared/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/shared/pool.json"
    other -- sh -c 'test ! -e ../.pool-old-half'
    check "a full copy removes the old checkout a failed rebuild left" rc_is 0

    two_trees "envelope-$1"
    run -- true
    : >"$F/always-json"
    echo changed >"$WT2/a.txt"
    other -- sh -c "ls -d '$CASE'/pool/shared/scratch.*/sync.*.stage && cat a.txt"
    check "the staged files are still there while the command runs, and the answer is read" rc_is 0
    check "the staged files are gone after the hand-back" bash -c '! ls -d "$0"/pool/shared/scratch.* 2>/dev/null' "$CASE"
    check "an answer in the envelope of the real CLI: exit 0" rc_is 0
    check "an answer in the envelope of the real CLI: no full copy" not_said "copying the whole checkout"

    two_trees "scratch-$1"
    run -- sh -c '[ "$TMPDIR" = "$(cd ../scratch && pwd)" ] && [ -w "$TMPDIR" ]'
    check "the command gets a scratch folder of the machine" rc_is 0

    two_trees "linked-root-$1"
    run -- sh -c 'cd .. && mv himmel-wt moved && ln -s moved himmel-wt'
    other -- sh -c 'test ! -L ../himmel-wt && cat a.txt'
    check "a checkout folder turned into a link: a full copy" said "copying the whole checkout"
    check "a checkout folder turned into a link: the run passes" rc_is 0
}
swapped_folders() {
    local nth
    echo "== a folder swapped for a link during the cleanup ($SHELL_UNDER_TEST) =="
    for nth in 1 2; do
        new_case "swapped-$nth-$1"
        mkdir -p "$CASE/box/tree/victim" "$CASE/box/ctl" "$CASE/outside"
        echo mine >"$CASE/outside/mine"
        chmod 755 "$CASE/outside"
        : >"$CASE/box/ctl/keep"
        sed -n "/^IFS= read -r -d '' TREE_PY <<'PY'/,/^PY$/p" "$POOL_SH" | sed '1d;$d' >"$CASE/tree.py"
        cat >"$CASE/swap.py" <<'PY'
import glob, os, shutil, sys, tempfile

source, root, outside, nth = sys.argv[1:]
seen = [0]

def hooked(real):
    def call(path, *args, **kwargs):
        out = real(path, *args, **kwargs)
        if os.path.basename(os.fsencode(path) if not isinstance(path, int) else b"") == b"victim":
            seen[0] += 1
            if seen[0] == int(nth):
                for found in glob.glob(os.path.dirname(root) + "/.pool-old-*/tree/victim"):
                    os.rename(found, root + ".moved")
                    os.symlink(outside, found)
                    open(root + ".swapped", "w").close()
        return out
    return call

os.stat, os.lstat = hooked(os.stat), hooked(os.lstat)
sys.argv = ["-c", "prune", root, os.path.dirname(root) + "/ctl"]
exec(compile(open(source).read(), source, "exec"), {})
PY
        python3 -I "$CASE/swap.py" "$CASE/tree.py" "$CASE/box/tree" "$CASE/outside" "$nth" >/dev/null 2>&1
        check "swap at look $nth: it was made" test -e "$CASE/box/tree.swapped"
        check "swap at look $nth: nothing outside is deleted" test -f "$CASE/outside/mine"
        check "swap at look $nth: no mode outside is changed" test "$(ls -ld "$CASE/outside" | cut -c1-10)" = drwxr-xr-x
    done

    two_trees "unrun-$1"
    run -- true
    wrap_boat <<SH
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" != prune ] || exit 1; done
exec "$CASE/bin/boat.real" "\$@"
SH
    other -- sh -c 'for p in ../himmel-wt-ctl-*; do test ! -e "$p" || exit 41; done'
    check "a remote step that never runs: the full copy runs" said "copying the whole checkout"
    check "a remote step that never runs: its control folder is gone" rc_is 0
}
compare_faults() {
    local step fault
    echo "== a compare that fails means a full copy ($SHELL_UNDER_TEST) =="
    for step in prune walk; do
        for fault in fail timeout empty nonsense cut truncated; do
            two_trees "fault-$step-$fault-$1"
            run -- sh -c 'echo x >planted.log'
            wrap_boat <<SH
#!/usr/bin/env bash
hit=0
for a in "\$@"; do [ "\$a" != $step ] || hit=1; done
[ "\$1" = exec ] && [ "\$hit" = 1 ] || exec "$CASE/bin/boat.real" "\$@"
: >"$F/faulted"
out="\$("$CASE/bin/boat.real" "\$@")"
case $fault in
    fail) printf '%s\n' "\$out"; exit 1 ;;
    timeout) exit 124 ;;
    empty) exit 0 ;;
    nonsense) echo 'service moved' ;;
    cut) printf '%s' "\${out%?}" ;;
    truncated) jq -c '.stdoutTruncated = true' <<<"\$out" ;;
esac
SH
            other -- sh -c 'test ! -e planted.log && cat a.txt'
            check "compare $step $fault: it was injected" test -e "$F/faulted"
            check "compare $step $fault: the full copy runs" said "copying the whole checkout"
            check "compare $step $fault: the run passes on the full copy" rc_is 0
        done
    done

    two_trees "seed-$1"
    local seeded
    git -C "$WT" add -- link "sub dir" ./-dash ümlaut.txt && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qm more
    git -C "$WT" remote add origin https://github.com/acme/widgets.git
    git -C "$WT" update-ref refs/remotes/origin/main HEAD
    mkdir "$CASE/template"
    printf '[http]\n\textraHeader = Authorization: made-up\n[credential]\n\thelper = made-up\n' | tee "$CASE/template/config" >"$CASE/home/.gitconfig"
    printf '[init]\n\ttemplateDir = %s\n' "$CASE/template" >>"$CASE/home/.gitconfig"
    ln -s "$WT" "$CASE/public"
    mkdir "$CASE/gitbin"
    cat >"$CASE/gitbin/git" <<SH
#!/usr/bin/env bash
case " \$* " in *" fetch "*) "$(command -v git)" config --get-regexp '^(http|credential)' >>"$CASE/logins"; echo fetch >>"$CASE/logins"
    exec "$(command -v git)" "\${@/#https:\/\/github.com\/acme\/widgets.git/$CASE/public}" ;; esac
exec "$(command -v git)" "\$@"
SH
    chmod +x "$CASE/gitbin/git"
    wrap_boat <<SH
#!/usr/bin/env bash
PATH="$CASE/gitbin:\$PATH" exec "$CASE/bin/boat.real" "\$@"
SH
    echo changed >"$WT/a.txt"
    rm "$WT/b.txt"
    run -- sh -c 'cat a.txt && test ! -e b.txt && test ! -e .npmrc'
    check "a fresh sandbox: the run sees the worktree" printed changed
    check "a fresh sandbox: removed and secret files are not there" rc_is 0
    check "a fresh sandbox takes the base from the public repository" said "fetched the base commit"
    check "a fresh sandbox: the fetch sees no login the machine holds" test "$(cat "$CASE/logins" 2>/dev/null)" = fetch
    check "a fresh sandbox: only the file that differs is sent" test "$(sent)" = a.txt
    seeded="$(tree_of bx_fake1)"
    run -- git remote get-url origin
    check "the copy names the public repository as its origin" printed https://github.com/acme/widgets.git
    run -- git push origin HEAD:refs/heads/made-up
    check "a push from the copy goes nowhere" said "'no-push' does not appear to be a git repository"
    jq '.sandboxes[].worktree = ""' "$CASE/pool/shared/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/shared/pool.json"
    rm "$CASE/public"
    : >"$F/pushed.log"
    run -- cat a.txt
    check "no public repository: the run passes on a full copy" printed changed
    check "no public repository: no base commit is claimed" not_said "fetched the base commit"
    check "no public repository: the unchanged files are sent too" pushed .gitignore
    check "a seeded checkout equals a full copy" test "$seeded" = "$(tree_of bx_fake1)"
    git -C "$WT" remote set-url origin "https://github.com/acme/widgets.git?token=made-up"
    jq '.sandboxes[].worktree = ""' "$CASE/pool/shared/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/shared/pool.json"
    : >"$F/calls.log"
    run -- cat a.txt
    check "an address with more than owner and name: the run passes" printed changed
    check "an address with more than owner and name: it is not sent to the machine" bash -c '! grep -qF made-up "$0"' "$F/calls.log"
    run -- sh -c 'test -z "$(git remote)"'
    check "an address with more than owner and name: the copy has no origin" rc_is 0

    two_trees "unlike-$1"
    run -- true
    wrap_boat <<SH
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" != walk ] || echo x >"$(box_dir)/late.log"; done
exec "$CASE/bin/boat.real" "\$@"
SH
    other -- sh -c 'test ! -e late.log'
    check "a difference the compare finds: named" said "differs from a full copy"
    check "a difference the compare finds: the full copy runs" rc_is 0
}
if [ -z "$groups" ]; then
checkout_modes
differences default
compare_faults default
swapped_folders default
fi

payloads() {
    local code
    echo "== payload runs ($SHELL_UNDER_TEST) =="
    payload_case "payload-$1"
    payload -- sh -c 'cat one.txt'
    check "payload-runs: exit 0" rc_is 0
    check "payload-runs: the command sees the file" printed one
    rm "$CASE/payload/one.txt"
    echo two >"$CASE/payload/two.txt"
    payload -- sh -c 'cat two.txt; ls -A'
    check "payload-runs: a second payload reuses the sandbox" said "reused bx_fake1 (0 starts)"
    check "payload-runs: it finds only its own files" test "$(jq -r .stdout "$CASE/out")" = "$(printf 'two\ntwo.txt')"

    run -- true
    check "payload-own-sandbox: a worktree run after a payload run starts its own" said "started bx_fake2"
    payload_case "payload-second-$1"
    run -- true
    payload -- true
    check "payload-own-sandbox: a payload run after a worktree run: exit 0" rc_is 0
    check "payload-own-sandbox: a payload run after a worktree run starts its own" said "started bx_fake2"

    payload_case "payload-snapshot-name-$1"
    run --from payload -- true
    check "payload-own-sandbox: a worktree run from a snapshot named payload: exit 0" rc_is 0
    jq --argjson t "$T0" --argjson pid "$$" '.sandboxes[0].busy = {pid: $pid, since: $t, until: ($t - 1)}' "$CASE/pool/shared/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/shared/pool.json"
    run --from payload -- true
    check "payload-own-sandbox: its expired lease does not delete the sandbox" said "reused bx_fake1"

    new_case "relative-worktree-$1"
    (cd "$CASE" && EXTRA_ENV="CDPATH=." pool run --billed --worktree wt -- cat a.txt; exit "$rc")
    rc=$?
    check "a relative worktree with CDPATH set runs" rc_is 0
    check "the relative worktree supplies the file" printed alpha
    (cd "$CASE" && EXTRA_ENV="CDPATH=." pool run --billed --worktree wt/scripts -- true; exit "$rc")
    rc=$?
    check "a relative subfolder is still refused" rc_is 2
    check "the refusal names the worktree root" said "must be the root of a git worktree"
    (cd "$REPO_ROOT" && EXTRA_ENV="CDPATH=." POOL_SH=scripts/vm/boat/boat-pool.sh pool status --json; exit "$rc")
    rc=$?
    check "the pool finds its libraries when started by relative path with CDPATH" rc_is 0

    payload_case "payload-many-$1"
    for n in 2 3 4 5; do echo "$n" >"$CASE/payload/$n file.txt"; done
    printf '#!/usr/bin/env bash\ncase "$*" in *./*) echo x >>%s ;; esac\nexec %s "$@"\n' "$CASE/copies" "$(command -v cp)" >"$CASE/bin/cp"
    printf '#!/usr/bin/env bash\necho "${GOMAXPROCS:-all}" >>%s\nexec %s "$@"\n' "$CASE/processors" "$(command -v gitleaks)" >"$CASE/bin/gitleaks"
    chmod +x "$CASE/bin/cp" "$CASE/bin/gitleaks"
    PATH="$CASE/bin:$PATH" payload -- cat one.txt "2 file.txt" "5 file.txt"
    rm "$CASE/bin/cp" "$CASE/bin/gitleaks"
    check "payload-many: every file is sent" test "$(jq -r .stdout "$CASE/out")" = $'one\n2\n5'
    check "payload-many: one start copies them all" test "$(grep -c . "$CASE/copies")" -eq 1
    check "payload-many: the secret scan takes three processors, not all" test "$(sort -u "$CASE/processors")" = 3

    payload_case "payload-moved-$1"
    (cd "$CASE" && EXTRA_ENV="CDPATH=." pool run --billed --payload payload -- cat one.txt; exit "$rc")
    rc=$?
    check "payload-runs: a relative folder with CDPATH set: exit 0" rc_is 0
    check "payload-runs: a relative folder with CDPATH set: its file is sent" printed one
    mkdir "$CASE/elsewhere"
    echo private >"$CASE/elsewhere/one.txt"
    printf '#!/usr/bin/env bash\nmv %s %s && ln -s elsewhere %s\nexec %s "$@"\n' "$CASE/payload" "$CASE/payload.old" "$CASE/payload" "$(command -v cp)" >"$CASE/bin/cp"
    chmod +x "$CASE/bin/cp"
    PATH="$CASE/bin:$PATH" payload -- cat one.txt
    rm "$CASE/bin/cp"
    check "payload-fence: a folder swapped for a link during the copy: it was swapped" test -L "$CASE/payload"
    check "payload-fence: a folder swapped for a link during the copy: the checked file is sent" printed one

    payload_case "payload-refused-$1"
    echo private >"$CASE/payload/server.pem"
    payload -- true
    check "payload-fence: exit 2" rc_is 2
    check "payload-fence: named" said "fenced name server.pem"
    rm "$CASE/payload/server.pem"
    ln -s one.txt "$CASE/payload/link"
    payload -- true
    check "payload-fence: a symlink: exit 2" rc_is 2
    check "payload-fence: a symlink: named" said "link is not a plain file"
    rm "$CASE/payload/link" "$CASE/payload/one.txt"
    payload -- true
    check "payload-fence: an empty payload: exit 2" rc_is 2
    check "payload-fence: an empty payload: named" said "it holds no file"
    echo one >"$CASE/payload/one.txt"
    for code in swap die; do
        case "$code" in
            swap) printf '#!/usr/bin/env bash\nln -sf two.txt "$2"\nexec %s "$@"\n' "$(command -v cp)" ;;
            die) printf '#!/usr/bin/env bash\nkill -KILL "$PPID"\n' ;;
        esac >"$CASE/bin/cp"
        chmod +x "$CASE/bin/cp"
        PATH="$CASE/bin:$PATH" payload -- true
        check "payload-fence: a copy that is swapped for a link or cut short ($code): exit 2" rc_is 2
        rm -f "$CASE/bin/cp" "$CASE/payload/one.txt"
        echo one >"$CASE/payload/one.txt"
    done
    run --payload "$CASE/payload" -- true
    check "payload-and-worktree: exit 2" rc_is 2
    check "payload-and-worktree: named" said "--worktree and --payload exclude each other"
    check "no refused payload reached the CLI" no_calls
    printf '#!/usr/bin/env bash\necho private >%s\n' "$CASE/payload/late.pem" >"$F/on-exec"
    chmod +x "$F/on-exec"
    payload -- cat one.txt
    check "payload-fence: a fenced file added after the check: the run goes on" printed one
    check "payload-fence: a fenced file added after the check: it was there" test -e "$CASE/payload/late.pem"
    check "payload-fence: a fenced file added after the check is not pushed" test "$(cat "$F/pushed.log")" = "bx_fake1 one.txt"

    for code in 7 124; do
        payload_case "payload-exit-$code-$1"
        payload -- sh -c "exit $code"
        check "payload-exit-$code: the code is returned" rc_is "$code"
        check "payload-exit-$code: the sandbox is deleted" gone bx_fake1
        check "payload-exit-$code: it is forgotten" state_is '.sandboxes | length' 0
    done

    payload_case "payload-term-$1"
    hold_payload
    check "interrupted-run-is-dropped: the command runs" test -e "$CASE/ready"
    kill -TERM "$HOLDER"
    : >"$CASE/go"
    held_ends
    check "interrupted-run-is-dropped: exit 143" test "$HOLD_RC" = 143
    check "interrupted-run-is-dropped: the sandbox is deleted" gone bx_fake1

    payload_case "payload-kill-$1"
    hold_payload
    check "killed-run-is-reaped: the command runs" test -e "$CASE/ready"
    kill -9 "$HOLDER"
    held_ends
    payload -- true
    : >"$CASE/go"
    check "killed-run-is-reaped: the next run: exit 0" rc_is 0
    check "killed-run-is-reaped: its sandbox is deleted" gone bx_fake1
    check "killed-run-is-reaped: the next run gets another sandbox" said "started bx_fake2"

    payload_case "payload-expired-$1"
    hold_payload
    check "expired-lease-is-reaped: the command runs" test -e "$CASE/ready"
    jq --argjson t "$T0" '.sandboxes[0].busy.until = $t - 1' "$CASE/pool/shared/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/shared/pool.json"
    check "expired-lease-is-reaped: the sandbox was just used" state_is '.sandboxes[0].last_used' "$T0"
    check "expired-lease-is-reaped: the holder is alive" kill -0 "$HOLDER"
    payload -- true
    check "expired-lease-is-reaped: the next run: exit 0" rc_is 0
    check "expired-lease-is-reaped: its sandbox is deleted" gone bx_fake1
    check "expired-lease-is-reaped: the next run gets another sandbox" said "started bx_fake2"
    : >"$CASE/go"
    held_ends
    check "expired-lease-is-reaped: the late holder leaves the new sandbox alone" state_is '.sandboxes[0] | [.id, .state] | tostring' '["bx_fake2","warm"]'
}
[ -n "$groups" ] || payloads default

claude_rows() {
    printf '%s\n' '{"type":"queue-operation","operation":"enqueue","timestamp":"2026-12-01T10:00:00.000Z","sessionId":"made-up"}' \
        '{"parentUuid":null,"isSidechain":false,"type":"user","message":{"role":"user","content":"made up"},"uuid":"u1","sessionId":"made-up"}'
}
commit_all() { git -C "$WT" add "$1" && git -C "$WT" -c user.name=fixture -c user.email=fixture commit -qm "$1"; }
copy_lists() { find "$CASE/pool" -name 'copy-*' -exec basename {} \; 2>/dev/null; }
copy_list() { cat "$CASE"/pool/shared/copy-*.txt; }
turns_into_session() {
    claude_rows >"$CASE/rows"
    printf '#!/usr/bin/env bash\ncp %q %q\n' "$CASE/rows" "$WT/a.txt" >"$F/$1"
    chmod +x "$F/$1"
}
sessions() {
    local list root
    echo "== recorded sessions ($SHELL_UNDER_TEST) =="
    new_case "session-$1"
    claude_rows >"$WT/run.jsonl"
    run -- true
    check "a recorded session in the worktree: exit 2" rc_is 2
    check "a recorded session in the worktree: named" said "refused copy: run.jsonl: recorded sessions don't belong in a copy"
    check "a recorded session in the worktree: says what to do" said "move it out of the worktree, then start the copy again"
    check "a recorded session in the worktree: nothing reached the CLI" no_calls
    check "a recorded session in the worktree: no file list" test -z "$(copy_lists)"
    echo scripts/t/test-ok.sh >"$CASE/suites"
    pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites"
    check "a recorded session and a fanout: exit 2" rc_is 2
    check "a recorded session and a fanout: named" said "refused copy: run.jsonl"
    check "a recorded session and a fanout: nothing reached the CLI" no_calls
    mv "$WT/run.jsonl" "$WT/notes.txt"
    run -- true
    check "a recorded session under a harmless name: exit 2" rc_is 2
    check "a recorded session under a harmless name: named" said "refused copy: notes.txt"
    check "a recorded session under a harmless name: nothing reached the CLI" no_calls
    rm "$WT/notes.txt"
    run -- cat a.txt
    check "the same worktree without it: exit 0" rc_is 0
    check "the same worktree without it: copied as before" printed alpha

    list="$CASE/pool/shared/$(copy_lists)"
    check "the file list is there after a normal end, one per copy" test -f "$list"
    check "the file list: only its owner can read it" test "$(ls -l "$list" | cut -c1-10)" = "-rw-------"
    check "the file list: time, head, base and sandbox" test "$(head -n 4 "$list" | tr '\n' ' ')" = \
        "started 2026-12-20T12:00:00Z head $(git -C "$WT" rev-parse HEAD) base none sandbox bx_fake1 "
    check "the file list: the paths" test "$(sed '1,5d' "$list" | tr '\n' ' ')" = \
        ".env.example .gitignore a.txt b.txt scripts/t/test-ok.sh scripts/t/test-ok2.sh scripts/t/test-red.sh "
    check "the file list: no contents" bash -c '! grep -q alpha "$0"' "$list"

    new_case "session-base-$1"
    claude_rows >"$WT/fixture.jsonl"
    commit_all fixture.jsonl
    run -- true
    check "a tracked fixture where origin/main is not known: exit 2" rc_is 2
    check "a tracked fixture where origin/main is not known: says so" said "origin/main is not known here"
    git -C "$WT" update-ref refs/remotes/origin/main HEAD
    run -- cat fixture.jsonl
    check "an unchanged tracked fixture: exit 0" rc_is 0
    check "an unchanged tracked fixture: copied" printed '"sessionId":"made-up"'
    check "the file list names the base" test "$(copy_list | sed -n 3p)" = "base $(git -C "$WT" rev-parse HEAD)"
    : >"$F/calls.log"
    claude_rows >>"$WT/fixture.jsonl"
    run -- true
    check "a changed tracked fixture: exit 2" rc_is 2
    check "a changed tracked fixture: named" said "refused copy: fixture.jsonl"
    commit_all fixture.jsonl
    run -- true
    check "a fixture the branch committed: exit 2" rc_is 2
    check "a changed fixture: nothing reached the CLI" no_calls

    if [ "$(id -u)" != 0 ]; then
        new_case "session-unreadable-$1"
        chmod 000 "$WT/b.txt"
        run -- true
        check "a file that cannot be read: exit 2" rc_is 2
        check "a file that cannot be read: named" said "refused copy: b.txt"
        check "a file that cannot be read: nothing reached the CLI" no_calls
    fi

    new_case "session-late-$1"
    turns_into_session on-new
    run -- true
    check "a file that becomes a session after the first look: exit 2" rc_is 2
    check "a file that becomes a session after the first look: named" said "refused copy: a.txt"
    check "a file that becomes a session after the first look: nothing is pushed" calls_are push 0
    check "a file that becomes a session after the first look: the sandbox is free again" state_is '.sandboxes[0].busy' null

    new_case "list-fresh-$1"
    echo x >"$WT/dropped.txt"
    echo x >"$WT/two"$'\n'"lines"'\n.txt'
    printf '#!/usr/bin/env bash\ncd %q && echo late >late.txt && echo dropped.txt >>.gitignore\n' "$WT" >"$F/on-new"
    chmod +x "$F/on-new"
    run -- cat late.txt
    check "a file made while the sandbox starts: it is copied" printed late
    check "a file ignored while the sandbox starts: it is not copied" not_pushed 'dropped\.txt'
    check "the file list: a line break and a backslash in a name stay apart" bash -c 'grep -qxF "two\\nlines\\\\n.txt" "$0"' "$CASE/pool/shared/$(copy_lists)"

    new_case "session-late-warm-$1"
    run -- true
    echo gamma >"$WT/a.txt"
    turns_into_session on-exec
    : >"$F/pushed.log"
    run -- true
    check "the same on a warm sandbox: exit 2" rc_is 2
    check "the same on a warm sandbox: the file is not pushed" test -z "$(sent)"
    check "the same on a warm sandbox: no full copy" not_said "copying the whole checkout"

    new_case "session-late-fanout-$1"
    turns_into_session on-new
    echo scripts/t/test-ok.sh >"$CASE/suites"
    pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites"
    check "the same in a fanout: exit 2" rc_is 2
    check "the same in a fanout: nothing is pushed" calls_are push 0

    new_case "session-uncheckable-$1"
    printf '#!/usr/bin/env bash\nexit 1\n' >"$CASE/bin/python3"
    chmod +x "$CASE/bin/python3"
    PATH="$CASE/bin:$PATH" run -- true
    check "a check that cannot run: exit 2" rc_is 2
    check "a check that cannot run: named" said "cannot check the files for recorded sessions"
    check "a check that cannot run: nothing reached the CLI" no_calls

    new_case "list-unwritable-$1"
    printf '#!/usr/bin/env bash\nfor to in "$@"; do :; done\ncase "$to" in */copy-*.txt) exit 1 ;; esac\nexec %s "$@"\n' "$(command -v mv)" >"$CASE/bin/mv"
    chmod +x "$CASE/bin/mv"
    PATH="$CASE/bin:$PATH" run -- true
    check "a file list that cannot be written: exit 2" rc_is 2
    check "a file list that cannot be written: named" said "cannot write the list of the copied files"
    check "a file list that cannot be written: nothing is pushed" calls_are push 0

    new_case "list-age-$1"
    root="$CASE/pool/shared"
    mkdir -p "$root/copy-1-folder-1.txt"
    for list in "copy-$((T0 - 15 * 86400))-bx_a-1.txt" "copy-$((T0 - 13 * 86400))-bx_a-2.txt" "copy-$((T0 - 15 * 86400)).txt" copy-notes.txt notes.txt; do echo x >"$root/$list"; done
    run -- true
    check "a list of 15 days is removed" test ! -e "$root/copy-$((T0 - 15 * 86400))-bx_a-1.txt"
    check "a list of 13 days stays" test -e "$root/copy-$((T0 - 13 * 86400))-bx_a-2.txt"
    check "another file and folder there stay" test -e "$root/copy-$((T0 - 15 * 86400)).txt" -a -e "$root/copy-notes.txt" -a -e "$root/notes.txt" -a -d "$root/copy-1-folder-1.txt"

    payload_case "session-payload-$1"
    payload -- true
    check "a payload: its file list is kept" test "$(copy_list | sed '1,5d')" = one.txt
    : >"$F/calls.log"
    claude_rows >"$CASE/payload/notes.txt"
    payload -- true
    check "a recorded session in a payload: exit 2" rc_is 2
    check "a recorded session in a payload: named" said "refused copy: notes.txt"
    check "a recorded session in a payload: says what to do" said "move it out of the payload folder"
    check "a recorded session in a payload: nothing reached the CLI" no_calls
}
if [ -z "$groups" ]; then
sessions default

echo "== the shape of a recorded session =="
# shellcheck source=lib/boat-fence.sh
. "$HERE/lib/boat-fence.sh"
CASE="$WORK/shapes"
mkdir -p "$CASE/files"
python3 -I - "$CASE/files" <<'PY' || exit 1
import bz2, gzip, io, json, lzma, os, sqlite3, sys, tarfile, zipfile

root = sys.argv[1]
long = "made up " * 4000
prompt = {"parentUuid": None, "isSidechain": False, "type": "user", "message": {"role": "user", "content": "made up"}, "sessionId": "s"}
meta = {"timestamp": "2026-12-01T10:00:00Z", "type": "session_meta", "payload": {"id": "s", "base_instructions": {"text": long}}}
item = {"position": 0, "itemId": "turn-item:1", "type": "user_message", "text": "made up"}


def put(name, data):
    path = os.path.join(root, name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data if isinstance(data, bytes) else data.encode())


def rows(*values):
    return "".join(json.dumps(v) + "\n" for v in values)


def zipped(*members):
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as f:
        for member in members:
            f.writestr(*member)
    return out.getvalue()


def tarred(mode, *members):
    out = io.BytesIO()
    with tarfile.open(fileobj=out, mode=mode) as f:
        for name, text in members:
            info = tarfile.TarInfo(name)
            info.size = len(text.encode())
            f.addfile(info, io.BytesIO(text.encode()))
    return out.getvalue()


def old_tar(data):
    head = bytearray(data[:512])
    head[257:265] = bytes(8)
    head[148:156] = b" " * 8
    head[148:156] = b"%06o\0 " % sum(head)
    return bytes(head) + data[512:]


def store(name, *tables, encoding="UTF-8"):
    os.makedirs(os.path.dirname(os.path.join(root, name)), exist_ok=True)
    db = sqlite3.connect(os.path.join(root, name))
    db.execute("PRAGMA encoding = '%s'" % encoding)
    for table in tables:
        db.execute("CREATE TABLE %s (id TEXT, body TEXT)" % table)
    db.commit()
    db.close()


put("hit/claude.txt", rows(prompt))
put("hit/claude-cut-first-row.txt", 'ut of a row"}\n' + rows(prompt, prompt))
put("hit/claude-long-first-row.txt", rows({"parentUuid": None, "isSidechain": False, "attachment": {"content": long}, "sessionId": "s"}))
put("hit/claude-long-prompt.txt", rows({"type": "user", "message": {"role": "user", "content": long}, "sessionId": "s"}))
put("hit/claude-pretty.json", json.dumps(prompt, indent=2))
put("hit/claude-array.json", json.dumps([prompt, prompt]))
put("hit/claude-numbered.txt", "".join("%6d\t%s\n" % (n, json.dumps(prompt)) for n in range(1, 4)))
put("hit/claude-snapshot.txt", rows({"type": "file-history-snapshot", "messageId": "m", "snapshot": {"trackedFileBackups": {}}}))
put("hit/claude-summary.txt", rows({"type": "summary", "summary": "made up", "leafUuid": "u"}))
put("hit/claude-history.txt", rows({"display": "made up", "pastedContents": {}, "timestamp": 1, "sessionId": "s"}))
put("hit/claude-stream.txt", rows({"type": "system", "subtype": "init", "session_id": "s"}))
put("hit/claude-utf16.txt", rows(prompt).encode("utf-16"))
put("hit/claude-windows.txt", "\ufeff" + rows(prompt).replace("\n", "\r\n"))
put("hit/claude.gz", gzip.compress(rows(prompt).encode()))
put("hit/claude-late.txt", rows({"exported": "made up", "notes": long}, prompt))
put("hit/claude-late-after-text.txt", "a line of text\n" * 2000 + rows(*[prompt] * 200))
put("hit/claude-late.gz", gzip.compress(rows({"notes": long}, prompt).encode()))
put("hit/claude.zip", zipped(("readme.txt", "made up"), ("notes.txt", rows(prompt))))
put("hit/claude-inner.zip", zipped(("inner.zip", zipped(("notes.txt", rows(prompt))))))
put("hit/broken.zip", zipped(("notes.txt", "made up"))[:40])
put("hit/packed.bin", b"\x28\xb5\x2f\xfd made up")
put("hit/packed.xz", lzma.compress(b"made up"))
put("hit/packed.bz2", bz2.compress(b"made up"))
put("hit/packed.7z", b"7z\xbc\xaf\x27\x1c made up")
put("hit/packed.rar", b"Rar!\x1a\x07\x01\x00 made up")
put("hit/claude-long-display.txt", rows({"display": long, "pastedContents": {}, "timestamp": 1, "sessionId": "s"}))
put("hit/claude-prefixed.zip", b"#!/bin/sh\nexit 0\n" + zipped(("notes.txt", rows(prompt))))
put("hit/self-extracting.rar.exe", b"MZ made up" + b"Rar!\x1a\x07\x01\x00 made up")
put("hit/self-extracting.7z.run", b"#!/bin/sh\nexit 0\n" + b"7z\xbc\xaf\x27\x1c made up")
put("hit/zip-then-rar.zip", zipped(("readme.txt", "made up")) + b"Rar!\x1a\x07\x01\x00 made up")
put("hit/codex-long-first-row.txt", rows(meta))
put("hit/codex-later-rows.txt", rows({"timestamp": "t", "type": "response_item", "payload": {"type": "message", "role": "user"}}))
put("hit/codex-history.txt", rows({"session_id": "s", "ts": 1, "text": "made up"}))
put("hit/codex-exec.txt", rows({"type": "thread.started", "thread_id": "s"}))
put("hit/t3-read.json", json.dumps({"thread": {"threadId": "t"}, "items": [item]}, indent=2))
put("hit/t3-items.txt", rows(item))
put("hit/t3-rows.txt", rows({"turn_item_id": "i", "thread_id": "t", "payload_json": "{}"}))
exported = json.dumps({"exported": "made up", "notes": long, "items": [prompt]}, indent=2)
put("hit/claude-pretty-late.json", exported)
put("hit/claude.tar", tarred("w", ("readme.txt", "made up"), ("export.json", exported)))
put("hit/claude.tar.gz", tarred("w:gz", ("export.json", exported)))
put("hit/claude-old-format.tar", old_tar(tarred("w", ("export.json", exported))))
store("hit/wide.bin", "threads", encoding="UTF-16le")
put("hit/codex-exec-filtered.txt", rows({"type": "item.completed", "item": {"id": "item_0", "type": "agent_message", "text": "made up"}}))
put("hit/claude-joined.tar", tarred("w", ("readme.txt", "made up")) + tarred("w", ("export.json", exported)))
put("hit/packed.lz4", b"\x04\x22\x4d\x18 made up")
put("hit/antigravity-transcript.txt", rows({"step_index": 1, "created_at": "2026-12-01T10:00:00Z", "type": "PLANNER_RESPONSE", "source": "MODEL", "status": "DONE", "content": "made up"}))
put("hit/packed.zst",b"\x50\x2a\x4d\x18\x04\x00\x00\x00skip\x28\xb5\x2f\xfd made up")
put("fine/pretty-late.json", json.dumps({"message": "text", "notes": long, "items": [{"a": 1}]}, indent=2))
put("fine/plain.tar", tarred("w", ("readme.txt", "made up")))
store("hit/t3.bin", "orchestration_v2_projection_turn_items")
store("hit/codex.bin", "threads")
store("hit/store/state_5.sqlite", "colours")
store("hit/many-tables.bin", *("colours_%d" % n for n in range(200)))
put("hit/store.bin-wal", b"\x37\x7f\x06\x82 made up")

put("fine/ledger.jsonl", rows({"ts": "t", "kind": "impacted", "branch": "b"}, {"type": "error", "message": "text"}))
put("fine/package.json", json.dumps({"name": "x", "type": "module", "payload": {"a": 1}}, indent=2))
put("fine/one-long-row.json", json.dumps({"message": long}))
put("fine/page.md", "# Rows\n\nA row looks like this:\n\n```json\n" + rows(prompt) + "```\n\nIt has a type.\n")
put("fine/brackets.txt", "[" * 9000 + '"message"')
put("fine/empty.txt", "")
put("fine/plain.gz", gzip.compress(b"made up"))
put("fine/plain.zip", zipped(("readme.txt", "made up"), ("folder/", "")))
put("fine/long-page.md", "A line of text.\n" * 1500 + "```json\n" + rows(prompt) + "```\n" + "A line of text.\n" * 1500 + rows(prompt))
store("fine/colours.bin", "colours")
PY
(cd "$CASE/files" && find . -type f | LC_ALL=C sort | sed 's|^\./||' | tr '\n' '\0') >"$CASE/list"
session_files "$CASE/files" none "$CASE/list" >"$CASE/raw"
scan=$?
tr '\0' '\n' <"$CASE/raw" >"$CASE/out"
diff <(tr '\0' '\n' <"$CASE/list" | grep '^hit/') "$CASE/out" >"$CASE/err"
check "52 made-up sessions of Claude Code, Codex, T3 and Antigravity and packed files that cannot be read are recognised, 12 other files are not" test "$scan" = 0 -a ! -s "$CASE/err" -a "$(grep -c . "$CASE/out")" = 52
one() { recorded_session "$1" "$CASE/files/$2"; echo $?; }
check "one file: a made-up session is recognised" test "$(one notes.txt hit/claude.txt)" = 0
check "one file: the name of a store counts" test "$(one state_5.sqlite fine/colours.bin) $(one colours.bin fine/colours.bin)" = "0 1"
check "one file: a page is not one" test "$(one page.md fine/page.md)" = 1
check "one file: a file that is not there counts as one" test "$(one gone.txt gone.txt)" = 0
check "one file: without python3 it counts as one" test "$(PATH=/nowhere one page.md fine/page.md)" = 0

fi

not_called() {
    [ -e "$F/calls.log" ] || return 0
    grep -qE -- "^($1)( |\$)" "$F/calls.log"
    [ "$?" = 1 ]
}
if [ -z "$groups" ]; then
new_case call-log
check "call log: none yet: nothing was called" not_called new
echo 'extend bx_fake1' >"$F/calls.log"
check "call log: another call is no start" not_called new
rm "$F/calls.log"
mkdir "$F/calls.log"
check "call log: one that cannot be read proves nothing" test "$(not_called new 2>/dev/null && echo proved)" = ""
fi
yes_for() {
    local file="$1" kind="$2" plan="$3" date="$4" extra="${5-}"
    [ -n "$extra" ] || extra='{}'
    jq -cn --arg g "$kind" --arg p "$plan" --arg d "$date" --arg a "$ACCT" --argjson x "$extra" \
        '{gate: $g, decision: "yes", account_id: $a, plan: $p, date: $d, recorded_by: "operator"} + $x' >"$CASE/evidence/gates/$file.json"
}
record() { jq -c "$2" "$CASE/evidence/gates/$1.json" >"$CASE/record.tmp" && mv "$CASE/record.tmp" "$CASE/evidence/gates/$1.json"; }
no_for() {
    yes_for "no-$1" "$1" "${2:-paid100}" 2026-12-20T10:00:00Z
    record "no-$1" '.decision = "no"'
}
use_plan() { jq -cn --arg a "$ACCT" --arg p "$1" '{account_id: $a, plan: $p}' >"$CASE/state/config.json"; }
yes100() {
    case "$1" in
        go-live | oc4 | oc5) yes_for "y-$1" "$1" paid100 2026-12-19T09:00:30Z ;;
        oc6) yes_for y-oc6 oc6 paid100 2026-12-19T10:00:00Z "$(jq -cn --arg s "plan_${2:-A}" '{price_dollars: 7, plan_key: $s, asked_at: "2026-12-19T09:30:00Z", quote_ref: "note#1"}')" ;;
        oc1) yes_for y-oc1 oc1 paid100 2026-12-19T11:00:00Z '{"extra_starts": "fail", "auto_topup": "off", "wallet_dollars": 0}' ;;
    esac
}
paid_limits() {
    jq -cn --arg k "$1" --argjson d "$2" --argjson h "$3" '{canStart: true, billingStatus: "active", nextStartDollars: 0, activeSandboxes: 0, maxActiveSandboxes: 500,
        sandboxPlanKey: $k, sandboxPlanDollars: $d, keepGoing: {mode: "fail"}, startLimitsWithWallet: null, wallet: {balanceDollars: 0},
        subscriptionCurrentPeriodEnd: "2027-01-20T00:00:00Z", planIncluded: {vmHoursRemaining: $h, periodEnd: "2027-01-20T00:00:00Z"},
        starts: {minute: {limit: 40, used: 0}, hour: {limit: 400, used: 0}, day: {limit: 1000, used: 0}}}' >"$F/limits.json"
    cp "$F/limits.json" "$F/limits.good"
}
paid100_config() {
    local g
    use_plan paid100
    for g in go-live oc4 oc5 oc6 oc1; do yes100 "$g" "${1:-A}"; done
    paid_limits "plan_${1:-A}" 7 100
    own_limits
}
own_limits() { echo '{"plan_A":{"share":0.25,"active":7},"plan_B":{"share":0.5,"active":11},"plan_C":{"share":0.75,"day_share":0.997,"active":25}}' >"$CASE/boat-limits.json"; }
paid100_case() { new_case "$1"; paid100_config "${2:-A}"; }
paid20_case() {
    new_case "$1"
    use_plan paid20
    gate oc1p oc1 paid20 yes
    gate oc3 oc3 paid20 yes 2026-12-20T09:00:00Z
    record oc3 '.plan_key = "plan_mid" | .price_dollars = 3'
    paid_limits plan_mid 3 100
}
good_limits() { cp "$F/limits.good" "$F/limits.json"; }
granted_are() { [ "$(jq -c 'map(.id)' "$CASE/granted.json" 2>/dev/null)" = "$1" ]; }
grant_at() { jq -cn --arg i "$1" --argjson t "$2" '[{id: $i, at: $t}]' >"$CASE/granted.json"; }
own_pool() { local name="$1"; shift; pool acquire --billed --pool "$name" "$@"; }
refused() {
    check "$1: acquire exits 4" rc_is 4
    check "$1: its text" test "$(tail -n 1 "$CASE/err")" = "boat-pool: admission refused: $2"
}
hook() {
    { echo '#!/usr/bin/env bash'; cat; } >"$F/$1"
    chmod +x "$F/$1"
}
edit_state() { jq "$1" "$CASE/pool/shared/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/shared/pool.json"; }
write_no() { printf 'mv "%s" "%s" 2>/dev/null\n' "$CASE/no.json" "$CASE/evidence/gates/no-oc6.json"; }
prepared_no() { no_for oc6 && mv "$CASE/evidence/gates/no-oc6.json" "$CASE/no.json"; }

after_the_yeses() {
    eval "real_$(declare -f boat_start_gates_missing)"
    # shellcheck disable=SC2329
    boat_start_gates_missing() {
        local rc=0
        real_boat_start_gates_missing "$@" || rc=$?
        later_records
        return "$rc"
    }
}
set_a_during_the_grant() {
    # shellcheck disable=SC2329
    later_records() {
        record y-oc6 '.plan_key = "plan_A" | .date = "2026-12-19T11:30:00Z"'
        record y-oc1 '.date = "2026-12-19T11:45:00Z"'
    }
    after_the_yeses
}
newer_oc6_during_the_grant() {
    # shellcheck disable=SC2329
    later_records() { record y-oc6 '.date = "2026-12-19T11:30:00Z"'; }
    after_the_yeses
}
newer_oc6_gone_during_the_check() {
    eval "real_$(declare -f boat_start_gates_missing)"
    # shellcheck disable=SC2329
    boat_start_gates_missing() {
        local rc=0
        mv "$CASE/evidence/gates/z-oc6.json" "$CASE/z-oc6.json"
        real_boat_start_gates_missing "$@" || rc=$?
        mv "$CASE/z-oc6.json" "$CASE/evidence/gates/z-oc6.json"
        return "$rc"
    }
}
new_plan_at_the_match() {
    eval "real_$(declare -f boat_plan_fits)"
    # shellcheck disable=SC2329
    boat_plan_fits() {
        record y-oc6 '.plan_key = "plan_B" | .date = "2026-12-19T11:30:00Z"'
        real_boat_plan_fits "$@"
    }
}
withdrawn_at_the_match() {
    eval "real_$(declare -f boat_plan_fits)"
    # shellcheck disable=SC2329
    boat_plan_fits() {
        rm "$CASE/evidence/gates/y-oc6.json"
        real_boat_plan_fits "$@"
    }
}
grant_now() (
    . "$HERE/lib/boat-gates.sh" && . "$HERE/lib/boat-ledger.sh" || exit 1
    export BOAT_GATES_DIR="$CASE/evidence/gates" BOAT_STATE="$CASE/state" BOAT_ACCOUNT="$ACCT" BOAT_NOW="$T0"
    "$1"
    boat_grant start "$(cat "$F/limits.json")" 3600 slot-1
)
paid100_yeses() {
    local g change row n
    echo "== paid100: the five yeses =="
    paid100_case b1
    run -- sh -c 'cat a.txt'
    check "b1: five yeses and the right plan: exit 0" rc_is 0
    check "b1: it ran on a machine of its own" said "started bx_fake1"
    check "b1: no start is left recorded" granted_are '[]'

    paid100_case b2
    for g in go-live oc4 oc5 oc6 oc1; do
        for change in missing no malformed; do
            case "$change" in
                missing) rm "$CASE/evidence/gates/y-$g.json" ;;
                no) record "y-$g" '.decision = "no"' ;;
                malformed) record "y-$g" '.decision = "perhaps"' ;;
            esac
            run -- true
            check "b2: $g $change: exit 2" rc_is 2
            check "b2: $g $change: named" said "gate $g is not yes"
            yes100 "$g"
        done
    done
    rm "$CASE/evidence/gates/y-oc6.json" "$CASE/evidence/gates/y-oc1.json"
    run -- true
    check "b2: oc6 is asked before oc1" said "gate oc6 is not yes"
    check "b2: Boat got no call" no_calls

    for n in start reuse; do
        paid100_case "b2-wait-$n"
        pool acquire --billed
        case "$n" in
            start) edit_state ".sandboxes[0] |= (.idle_ttl = 50 | .busy = {pid: $$, since: $T0, until: ($T0 + 200)})" ;;
            reuse) edit_state ".sandboxes[0].busy = {pid: $$, since: $T0, until: ($T0 + 200)}" ;;
        esac
        prepared_no
        (for _ in $(seq 1200); do
            if [ "$(cat "$CASE/clock")" -gt "$((T0 + 10))" ] 2>/dev/null; then mv "$CASE/no.json" "$CASE/evidence/gates/no-oc6.json"; exit; fi
            sleep 0.02
        done) &
        run --max-sandboxes 1 --wait-secs 1000 -- true
        wait
        check "b2: a no while the run waits, then a $n: exit 2" rc_is 2
        check "b2: a no while the run waits, then a $n: named" said "gate oc6 is not yes"
        check "b2: a no while the run waits, then a $n: it did wait" test "$(cat "$CASE/clock")" -ge $((T0 + 200))
        check "b2: a no while the run waits, then a $n: no new start" calls_are new 1
        check "b2: a no while the run waits, then a $n: no extension" not_called extend
        check "b2: a no while the run waits, then a $n: the machine is deleted" gone bx_fake1
        check "b2: a no while the run waits, then a $n: no place is left" state_is '.sandboxes | length' 0
    done

    paid100_case b2-evict
    pool acquire --billed --type default
    fake '.activeSandboxes = 1'
    no_for oc6
    mv "$CASE/evidence/gates/no-oc6.json" "$CASE/no.json"
    printf '%s\n' '#!/usr/bin/env bash' "$(write_no)" 'exec "$(dirname "$0")/mktemp.real" "$@"' >"$CASE/bin/mktemp"
    ln -s "$(command -v mktemp)" "$CASE/bin/mktemp.real"
    chmod +x "$CASE/bin/mktemp"
    PATH="$CASE/bin:$PATH" run --max-sandboxes 1 -- true
    check "b2: a no before an idle machine is exchanged: exit 2" rc_is 2
    check "b2: a no before an idle machine is exchanged: named" said "gate oc6 is not yes"
    check "b2: a no before an idle machine is exchanged: it is kept" state_is '.sandboxes[0].state' warm

    for g in go-live oc4 oc5; do
        for n in start extension exchange; do
            paid100_case "b2-answer-$g-$n"
            case "$n" in
                extension) pool acquire --billed ;;
                exchange) pool acquire --billed --type default ;;
            esac
            : >"$F/calls.log"
            no_for "$g"
            mv "$CASE/evidence/gates/no-$g.json" "$CASE/no.json"
            wrap_boat <<SH
#!/usr/bin/env bash
[ "\$1" != limits ] || mv "$CASE/no.json" "$CASE/evidence/gates/no-$g.json"
exec "$CASE/bin/boat.real" "\$@"
SH
            run --max-sandboxes 1 -- true
            row="b2: a no to $g while Boat answers, $n"
            check "$row: exit 2" rc_is 2
            check "$row: named" said "gate $g is not yes"
            check "$row: Boat was asked once" calls_are limits 1
            check "$row: no start and no extension" not_called 'new|extend'
            case "$n" in
                start) check "$row: no place is left" state_is '.sandboxes | length' 0 ;;
                extension) check "$row: the machine is deleted" gone bx_fake1 ;;
                exchange) check "$row: the idle machine is kept" state_is '.sandboxes[0] | [.id, .state] | tostring' '["bx_fake1","warm"]' ;;
            esac
        done
    done

    paid100_case b2-run
    prepared_no
    write_no | hook on-new
    run -- true
    check "b2: a no while the machine is made: exit 2" rc_is 2
    check "b2: a no while the machine is made: named" said "gate oc6 is not yes"
    check "b2: a no while the machine is made: no extension" not_called extend
    check "b2: a no while the machine is made: deleted" gone bx_fake1

    paid100_case b2-fanout
    printf '%s\n' scripts/t/test-ok.sh scripts/t/test-ok2.sh >"$CASE/suites"
    prepared_no
    write_no | hook on-new
    pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites" --max-sandboxes 2
    check "b2: a no while a fanout starts: exit 125" rc_is 125
    check "b2: a no while a fanout starts: named" said "gate oc6 is not yes"
    check "b2: a no while a fanout starts: no second start" calls_are new 1
    check "b2: a no while a fanout starts: no extension" not_called extend
    check "b2: a no while a fanout starts: the machine is deleted" gone bx_fake1

    paid100_case b2-suites
    printf '%s\n' scripts/t/test-ok.sh scripts/t/test-ok2.sh >"$CASE/suites"
    prepared_no
    { printf 'tail -n 1 "%s" | grep -q test-ok.sh || exit 0\n' "$F/calls.log"; write_no; } | hook on-exec
    pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites" --max-sandboxes 1
    check "b2: a no between two suites: exit 125" rc_is 125
    check "b2: a no between two suites: the first ran" printed "[PASS] scripts/t/test-ok.sh"
    check "b2: a no between two suites: the second did not" printed "[ERROR] scripts/t/test-ok2.sh"
    check "b2: a no between two suites: named" said "gate oc6 is not yes"
    check "b2: a no between two suites: the machine is deleted" gone bx_fake1

    paid100_case b3
    for g in go-live oc4 oc5; do
        rm "$CASE/evidence/gates/y-$g.json"
        run -- true
        check "b3: $g only for both: refused" said "gate $g is not yes"
        yes100 "$g"
        no_for "$g" both
        run -- true
        check "b3: a later no to $g for both: refused" said "gate $g is not yes"
        rm "$CASE/evidence/gates/no-$g.json"
    done
    yes_for y-oc6 oc6 both 2026-12-19T10:00:00Z '{"price_dollars": 7, "plan_key": "plan_A", "asked_at": "2026-12-19T09:30:00Z", "quote_ref": "note#1"}'
    run -- true
    check "b3: oc6 for both: refused" said "gate oc6 is not yes"
    check "b3: Boat got no call" no_calls

    paid100_case b4
    while IFS='|' read -r row change; do
        record y-oc6 "$change"
        run -- true
        check "b4: $row: exit 2" rc_is 2
        check "b4: $row: named" said "gate oc6 is not yes"
        yes100 oc6
    done <<'ROWS'
no price|del(.price_dollars)
no asked_at|del(.asked_at)
asked after the yes|.asked_at = "2026-12-19T10:30:00Z"
asked at the same moment|.asked_at = .date
no quote_ref|del(.quote_ref)
a blank quote_ref|.quote_ref = " "
a quote_ref of tabs|.quote_ref = "\t\t"
a quote_ref of line ends|.quote_ref = "\n\r\n"
no plan key|del(.plan_key)
an empty plan key|.plan_key = ""
ROWS
    check "b4: Boat got no call" no_calls

    paid100_case b5
    while IFS='|' read -r row change; do
        record y-oc1 "$change"
        run -- true
        check "b5: $row: exit 2" rc_is 2
        check "b5: $row: named" said "gate oc1 is not yes"
        yes100 oc1
    done <<'ROWS'
older than oc6|.date = "2026-12-19T09:59:59Z"
another way for extra starts|.extra_starts = "continue"
no extra starts|del(.extra_starts)
top-up on|.auto_topup = "on"
no balance|del(.wallet_dollars)
a word as the balance|.wallet_dollars = "none"
a balance below zero|.wallet_dollars = -0.01
ROWS
    check "b5: Boat got no call" no_calls

    paid100_case b5-grant
    record y-oc6 '.plan_key = "plan_B" | .date = "2026-12-19T11:30:00Z"'
    row="$(grant_now :)"
    change=$?
    check "b5: a new oc6 right before the grant: it asks for a new oc1" test "$row" = "gate oc1 is not yes"
    check "b5: a new oc6 right before the grant: a gate's status" test "$change" = 5
    check "b5: a new oc6 right before the grant: no start is recorded" test ! -e "$CASE/granted.json"

    paid100_case b5-set B
    row="$(grant_now set_a_during_the_grant)"
    change=$?
    check "b5: the set changes during the grant: said" test "$row" = "gate oc6 changed during the grant"
    check "b5: the set changes during the grant: a gate's status" test "$change" = 5
    check "b5: the set changes during the grant: no start is recorded" test ! -e "$CASE/granted.json"

    paid100_case b5-newer
    row="$(grant_now newer_oc6_during_the_grant)"
    change=$?
    check "b5: a newer oc6 of the same set during the grant: said" test "$row" = "gate oc6 changed during the grant"
    check "b5: a newer oc6 of the same set during the grant: a gate's status" test "$change" = 5
    check "b5: a newer oc6 of the same set during the grant: no start is recorded" test ! -e "$CASE/granted.json"

    paid100_case b5-match
    paid_limits plan_B 7 100
    row="$(grant_now new_plan_at_the_match)"
    change=$?
    check "b5: the approval changes before the plan is matched: the one reading refuses" test "$row" = "plan-mismatch plan_B"
    check "b5: the approval changes before the plan is matched: a refusal's status" test "$change" = 4
    check "b5: the approval changes before the plan is matched: no start is recorded" test ! -e "$CASE/granted.json"
    check "b5: the approval changes before the plan is matched: it did change" test "$(jq -r .plan_key "$CASE/evidence/gates/y-oc6.json")" = plan_B

    paid100_case b5-late
    row="$(grant_now withdrawn_at_the_match)"
    change=$?
    check "b5: an oc6 withdrawn after it was compared: said" test "$row" = "gate oc6 changed during the grant"
    check "b5: an oc6 withdrawn after it was compared: a gate's status" test "$change" = 5
    check "b5: an oc6 withdrawn after it was compared: no start is recorded" test ! -e "$CASE/granted.json"

    paid100_case b5-withdrawn
    rm "$CASE/evidence/gates/y-oc6.json"
    row="$(grant_now :)"
    change=$?
    check "b5: an oc6 withdrawn right before the grant: said" test "$row" = "gate oc6 is not yes"
    check "b5: an oc6 withdrawn right before the grant: a gate's status" test "$change" = 5

    paid100_case b5-back
    jq -c '.plan_key = "plan_B" | .date = "2026-12-19T11:30:00Z"' "$CASE/evidence/gates/y-oc6.json" >"$CASE/evidence/gates/z-oc6.json"
    row="$(grant_now newer_oc6_gone_during_the_check)"
    change=$?
    check "b5: a newer oc6 gone during the check and back: said" test "$row" = "gate oc1 is not yes"
    check "b5: a newer oc6 gone during the check and back: a gate's status" test "$change" = 5
    check "b5: a newer oc6 gone during the check and back: no start is recorded" test ! -e "$CASE/granted.json"
}

paid100_answers() {
    local row change text field n=0
    echo "== paid100: what must fit at Boat =="
    paid100_case b6
    while IFS='|' read -r row change text; do
        n=$((n + 1))
        fake "$change"
        own_pool "p$n"
        refused "b6: $row" "plan-mismatch $text"
        good_limits
    done <<'ROWS'
another key|.sandboxPlanKey = "plan_other"|plan_other
the price of another plan|.sandboxPlanDollars = 8|plan_A
no key|del(.sandboxPlanKey)|unreadable
odd characters|.sandboxPlanKey = "box 100;x"|unreadable
ROWS
    check "b6: no start was sent" not_called new
    use_plan paid500
    run -- true
    check "b6: an unknown plan in the settings: exit 2" rc_is 2
    check "b6: an unknown plan in the settings: named" said "unknown plan: paid500"

    paid100_case b7
    n=0
    while IFS='|' read -r row change text field; do
        n=$((n + 1))
        fake "$change"
        own_pool "s$n"
        refused "b7: $row at a start" "$text"
        [ -z "$field" ] || check "b7: $row at a start: the field is named" said "Boat's limits lack $field"
        good_limits
        pool acquire --billed
        : >"$F/calls.log"
        fake "$change"
        run -- true
        if [ "$text" = next-start-paid ]; then
            check "b7: $row at an extension: it goes on" rc_is 0
        else
            check "b7: $row at an extension: exit 125" rc_is 125
            check "b7: $row at an extension: its text" said "boat-pool: admission refused: $text"
            check "b7: $row at an extension: none is sent" not_called 'extend|new'
            check "b7: $row at an extension: the machine is deleted" gone "bx_fake$(cat "$F/count")"
        fi
        good_limits
    done <<'ROWS'
Boat cannot start|.canStart = false|account-cannot-start
the plan is not paid|.billingStatus = "past_due"|account-cannot-start
a team account|.teamId = "team_1"|account-cannot-start
extra starts on the wallet|.keepGoing.mode = "wallet"|extra-starts-not-fail
a limit with the wallet|.startLimitsWithWallet = {"day": 9}|wallet-ceiling
another balance|.wallet.balanceDollars = 15|wallet-changed
the included hours end too soon|.planIncluded.periodEnd = "2026-12-20T12:49:59Z"|period-rollover
the paid month ends too soon|.subscriptionCurrentPeriodEnd = "2026-12-20T12:49:59Z"|period-rollover
no balance|del(.wallet.balanceDollars)|missing-counter|wallet.balanceDollars
no wallet|del(.wallet)|missing-counter|wallet.balanceDollars
no machine counter|del(.activeSandboxes)|missing-counter|activeSandboxes
no hours|del(.planIncluded.vmHoursRemaining)|missing-counter|planIncluded.vmHoursRemaining
a word as the hours|.planIncluded.vmHoursRemaining = "many"|missing-counter|planIncluded.vmHoursRemaining
no day counter|del(.starts.day.used)|missing-counter|starts.day.used
no end of the hours|del(.planIncluded.periodEnd)|missing-counter|planIncluded.periodEnd
no end of the month|.subscriptionCurrentPeriodEnd = "soon"|missing-counter|subscriptionCurrentPeriodEnd
a paid next start|.nextStartDollars = 0.03|next-start-paid
ROWS
    check "b7: all rows were read" test "$n" = 17

    paid100_case b7-failed
    pool acquire --billed --type default
    : >"$F/calls.log"
    wrap_boat <<SH
#!/usr/bin/env bash
"$CASE/bin/boat.real" "\$@" || exit
[ "\$1" != limits ] || exit 1
SH
    own_pool p
    refused "b7: an answer whose command failed at a start" limits-unreadable
    run --max-sandboxes 1 -- true
    check "b7: an answer whose command failed at an exchange: exit 125" rc_is 125
    check "b7: an answer whose command failed at an exchange: the idle machine is kept" said "admission refused: limits-unreadable; idle bx_fake1 is kept"
    run --type default -- true
    check "b7: an answer whose command failed at an extension: exit 125" rc_is 125
    check "b7: an answer whose command failed at an extension: its text" said "boat-pool: admission refused: limits-unreadable"
    check "b7: an answer whose command failed: no start and no extension" not_called 'new|extend'

    paid100_case b7-balance
    fake '.wallet.balanceDollars = 15'
    own_pool s
    refused "b7: the balance changed" wallet-changed
    yes_for y-oc1b oc1 paid100 2026-12-20T09:00:00Z '{"extra_starts": "fail", "auto_topup": "off", "wallet_dollars": 15}'
    own_pool s
    check "b7: a new oc1 with that balance: it starts" rc_is 0

    paid100_case b7-wallet
    record y-oc1 '.extra_starts = "wallet" | .wallet_dollars = 8'
    fake '.keepGoing = {mode: "wallet", enabled: false} | .wallet = {balanceDollars: 5} | .startLimitsWithWallet = {perDay: 6000, perHour: 2400, perMinute: 240}'
    cp "$F/limits.json" "$F/limits.good"
    own_pool free
    check "b7: the wallet record, a free start" rc_is 0
    fake '.nextStartDollars = 0.5 | .starts.day.used = 1000'
    cp "$F/limits.json" "$F/limits.good"
    own_pool paid
    check "b7: the wallet record, a paid start past the day of the plan" rc_is 0
    own_pool paid-place --max-starts-per-day place
    refused "b7: place budget, the same paid start" included-starts-used
    fake '.wallet.balanceDollars = 9'
    own_pool changed-place --max-starts-per-day place
    refused "b7: place budget, a paid start and a changed wallet keeps its name" wallet-changed
    good_limits
    fake '.keepGoing.enabled = true'
    own_pool invoice-place --max-starts-per-day place
    refused "b7: place budget, a paid start with the invoice on keeps its name" extra-starts-not-wallet
    good_limits
    fake 'del(.nextStartDollars)'
    own_pool unpriced-place --max-starts-per-day place
    refused "b7: place budget, a missing price" next-start-paid
    good_limits
    fake '.nextStartDollars = 0 | .starts.day.used = 3'
    run --pool swap-place --max-starts-per-day place --max-sandboxes 1 -- true
    check "b7: place budget, an included start" rc_is 0
    fake '.nextStartDollars = 0.5'
    n="$(calls new)"
    run --pool swap-place --max-starts-per-day place --max-sandboxes 1 --type default -- true
    check "b7: place budget, a paid replacement: refused" said "admission refused: included-starts-used; idle "
    check "b7: place budget, a paid replacement: no start sent" calls_are new "$n"
    good_limits
    n=0
    while IFS='|' read -r row change text; do
        n=$((n + 1))
        fake "$change"
        own_pool "w$n"
        refused "b7: wallet: $row" "$text"
        good_limits
    done <<'ROWS'
the invoice is on|.keepGoing.enabled = true|extra-starts-not-wallet
the provider is on fail|.keepGoing.mode = "fail"|extra-starts-not-wallet
an empty wallet|.wallet.balanceDollars = 0|starts-used-up: the included starts are used, and the wallet does not cover a paid start
a price above the balance|.nextStartDollars = 6|starts-used-up: the included starts are used, and the wallet does not cover a paid start
a balance above the recorded one|.wallet.balanceDollars = 9|wallet-changed
no balance|del(.wallet.balanceDollars)|missing-counter
no price|del(.nextStartDollars)|next-start-paid
no limits with the wallet|del(.startLimitsWithWallet)|missing-counter
the day with the wallet is full|.starts.day.used = 1500|remote-window-day
ROWS
    check "b7: wallet: all rows were read" test "$n" = 9
    pool acquire --billed
    fake '.wallet.balanceDollars = 0'
    run -- true
    check "b7: an empty wallet at an extension, which starts nothing: it goes on" rc_is 0
    good_limits
    fake '.keepGoing.enabled = true'
    run -- true
    check "b7: the invoice at an extension: named" said "boat-pool: admission refused: extra-starts-not-wallet"

    paid100_case b7-record
    echo '[{"id":' >"$CASE/granted.json"
    own_pool s
    refused "b7: a broken record of granted starts" missing-counter
    : >"$CASE/granted.json"
    own_pool s
    refused "b7: an empty record of granted starts" missing-counter
    rm "$CASE/granted.json"
    mkdir "$CASE/granted.json.tmp"
    own_pool s
    refused "b7: a record that cannot be written" missing-counter
    check "b7: no start was sent" not_called new
}

paid100_limits() {
    local set row change text at below i=0 n=0
    echo "== paid100: limits and hours =="
    paid100_case paid100-wake
    sleeping_machine
    fake '.starts.minute.used = 10'
    run -- true
    check "paid100 wake: the account share refuses it" said "remote-window-minute"
    check "paid100 wake: no resume on refusal" calls_are resume 0
    good_limits
    run -- true
    check "paid100 wake: the admitted machine runs" rc_is 0
    check "paid100 wake: one resume" calls_are resume 1
    check "paid100 wake: creation and resume both count" state_is '.starts | length' 2
    check "paid100 wake: the grant is released" granted_are '[]'
    for set in A B C; do
        paid100_case "b8-$set" "$set"
        while read -r row text at; do
            [ "$row" = "$set" ] || continue
            below=$((at - 1))
            case "$text" in active-cap) change='.activeSandboxes' ;; *) change=".starts.${text##*-}.used" ;; esac
            fake "$change = $at"
            own_pool "p$at"
            refused "b8: set $set, $text at $at" "$text"
            fake "$change = $below | .planIncluded.vmHoursRemaining = 200"
            own_pool "p$at"
            check "b8: set $set, $text at $below: it starts" rc_is 0
            good_limits
        done <<'ROWS'
A active-cap 7
A remote-window-minute 10
A remote-window-hour 100
A remote-window-day 250
B active-cap 11
B remote-window-minute 20
B remote-window-hour 200
B remote-window-day 500
C active-cap 25
C remote-window-minute 30
C remote-window-hour 300
C remote-window-day 997
ROWS
    done
    paid100_case b8-own B
    fake '.maxActiveSandboxes = 3 | .activeSandboxes = 3'
    own_pool own
    refused "b8: Boat's own machine limit" active-cap
    good_limits
    fake '.starts.minute = {limit: 10, used: 5}'
    own_pool own
    refused "b8: set B's own share of Boat's window" remote-window-minute
    paid100_case b8-share C
    fake '.starts.minute = {limit: 20, used: 15}'
    own_pool own
    refused "b8: set C's own share of Boat's window" remote-window-minute
    fake '.starts.minute = {limit: 20, used: 14}'
    own_pool own
    check "b8: set C, one below that: it starts" rc_is 0

    local bad
    for bad in missing '{"plan_A":{"share":1,"active":25}}'; do
        i=$((i + 1))
        paid100_case "b8-default-$i" C
        if [ "$bad" = missing ]; then rm "$CASE/boat-limits.json"; else echo "$bad" >"$CASE/boat-limits.json"; fi
        fake '.starts.minute.used = 20'
        own_pool own
        refused "b8: own limits $bad: half of Boat's window" remote-window-minute
        check "b8: own limits $bad: it says so" said "using the careful default"
        fake '.starts.minute.used = 19 | .activeSandboxes = 1'
        own_pool own
        refused "b8: own limits $bad: one machine at once" active-cap
        fake '.activeSandboxes = 0'
        own_pool own
        check "b8: own limits $bad: below both, it starts" rc_is 0
    done

    paid100_case b8-bad C
    while IFS='|' read -r row bad; do
        echo "$bad" >"$CASE/boat-limits.json"
        own_pool own
        check "b8: own limits, $row: exit 2" rc_is 2
        check "b8: own limits, $row: the file is named" said "own-limits: $CASE/boat-limits.json cannot be used for plan_C"
    done <<'ROWS'
not JSON|not json
an empty file|
not an object|[]
a share above one|{"plan_C":{"share":2,"active":25}}
a share of zero|{"plan_C":{"share":0,"active":25}}
a share as a word|{"plan_C":{"share":"0.5","active":25}}
a window share below zero|{"plan_C":{"share":0.75,"day_share":-1,"active":25}}
an empty window share|{"plan_C":{"share":0.75,"hour_share":null,"active":25}}
no machine count|{"plan_C":{"share":0.75}}
half a machine|{"plan_C":{"share":0.75,"active":2.5}}
no machines|{"plan_C":{"share":0.75,"active":0}}
ROWS
    own_limits
    chmod g+w "$CASE/boat-limits.json"
    own_pool own
    check "b8: own limits others may write: exit 2" rc_is 2
    check "b8: own limits others may write: the file is named" said "own-limits: $CASE/boat-limits.json or its folder is not yours alone"
    for row in "a link" "a dead link" "that cannot be read" "in a folder others may write"; do
        rm -f "$CASE/boat-limits.json"
        own_limits
        case "$row" in
            "a link") mv "$CASE/boat-limits.json" "$CASE/linked.json" && ln -s "$CASE/linked.json" "$CASE/boat-limits.json" ;;
            "a dead link") rm "$CASE/boat-limits.json" && ln -s "$CASE/nowhere.json" "$CASE/boat-limits.json" ;;
            "that cannot be read") chmod 000 "$CASE/boat-limits.json" ;;
            *) chmod g+w "$CASE" ;;
        esac
        if [ "$row" = "that cannot be read" ] && [ -r "$CASE/boat-limits.json" ]; then
            echo "  [SKIP] b8: own limits $row: this user reads every file"
            continue
        fi
        own_pool own
        check "b8: own limits $row: exit 2" rc_is 2
        check "b8: own limits $row: the file is named" said "own-limits: $CASE/boat-limits.json or its folder is not yours alone"
        chmod g-w "$CASE"
    done
    check "b8: unusable own limits: no start" not_called new

    paid100_case b8-other
    fake '.activeSandboxes = 6'
    grant_at r1-golden-0 "$T0"
    own_pool p
    refused "b8: a single run's open start counts" active-cap
    good_limits
    fake '.starts.minute.used = 9'
    own_pool p
    refused "b8: a single run's open start counts in the window" remote-window-minute
    good_limits
    fake '.activeSandboxes = 6'
    clock $((T0 + 840))
    own_pool p
    refused "b8: the record of an ended program after 14 minutes" active-cap
    clock $((T0 + 900))
    own_pool p
    check "b8: the record of an ended program after 15 minutes: it starts" rc_is 0
    check "b8: that record is gone" granted_are '[]'

    paid100_case b8-eight
    fake '.activeSandboxes = 6'
    hook on-new <<SH
for _ in \$(seq 1200); do [ "\$(ls "$CASE"/rc.* 2>/dev/null | wc -l)" -lt 7 ] || break; sleep 0.05; done
SH
    for i in 1 2 3 4 5 6 7 8; do (LOG="e$i-"; own_pool "e$i"; echo "$rc" >"$CASE/rc.$i") & done
    wait
    check "b8: eight starts with room for one: one starts" test "$(cat "$CASE"/rc.* | grep -cx 0)" = 1
    check "b8: eight starts with room for one: one is sent" calls_are new 1
    check "b8: eight starts with room for one: seven end with active-cap" test "$(grep -lF 'admission refused: active-cap' "$CASE"/e*-err | wc -l)" -eq 7

    paid100_case b8-ends
    hook on-new <<SH
(exec 8>"$CASE/boat-account-$ACCT.lock"; flock 8; : >"$CASE/held"; for _ in \$(seq 400); do [ ! -e "$CASE/free" ] || break; sleep 0.05; done) >/dev/null 2>&1 &
for _ in \$(seq 200); do [ ! -e "$CASE/held" ] || break; sleep 0.05; done
SH
    (own_pool p; exit "$rc") &
    n=$!
    for _ in $(seq 400); do [ "$(jq -r '.sandboxes[0].state' "$CASE/pool/p/pool.json" 2>/dev/null)" != warm ] || break; sleep 0.05; done
    sleep 1
    check "b8: a start ends while the lock is held: its record is still there" test "$(jq length "$CASE/granted.json")" = 1
    jq -c --argjson t "$T0" '. + [{id: "other", at: $t}]' "$CASE/granted.json" >"$CASE/g" && mv "$CASE/g" "$CASE/granted.json"
    : >"$CASE/free"
    wait "$n"
    rc=$?
    check "b8: a start ends while another is granted: exit 0" rc_is 0
    check "b8: a start ends while another is granted: only the other record is left" granted_are '["other"]'

    paid100_case b8-failed
    echo refused >"$F/fail-new"
    own_pool p
    check "b8: a start Boat refuses: exit 4" rc_is 4
    check "b8: a start Boat refuses: no record is left" granted_are '[]'

    paid100_case b9
    pool acquire --billed
    fake '.activeSandboxes = 7 | .planIncluded.vmHoursRemaining = 24'
    run -- true
    check "b9: seven machines and 24 hours at an extension: it goes on" rc_is 0
    fake '.planIncluded.vmHoursRemaining = 23.98'
    : >"$F/calls.log"
    run -- true
    check "b9: a minute less at an extension: exit 125" rc_is 125
    check "b9: a minute less at an extension: named" said "boat-pool: admission refused: included-hours"
    check "b9: a minute less at an extension: no second try" not_called 'extend|new'
    check "b9: a minute less at an extension: the machine is deleted" gone bx_fake1
    fake '.activeSandboxes = 6'
    own_pool p
    refused "b9: six machines and a minute less than 24 hours at a start" included-hours
    fake '.planIncluded.vmHoursRemaining = 24'
    own_pool p
    check "b9: six machines and 24 hours at a start: it starts" rc_is 0

    paid100_case b9-between
    pool acquire --billed
    fake '.activeSandboxes = 1 | .planIncluded.vmHoursRemaining = 6'
    grant_at other "$T0"
    wrap_boat <<SH
#!/usr/bin/env bash
"$CASE/bin/boat.real" "\$@" || exit
[ "\$1" = limits ] && [ ! -e "$CASE/ready" ] || exit 0
: >"$CASE/ready"
echo '[]' >"$CASE/granted.json"
jq -c '.activeSandboxes = 2' "$F/limits.json" >"$F/limits.tmp" && mv "$F/limits.tmp" "$F/limits.json"
SH
    run -- true
    check "b9: another machine gets ready while Boat answers: exit 125" rc_is 125
    check "b9: another machine gets ready while Boat answers: named" said "boat-pool: admission refused: included-hours"
    check "b9: another machine gets ready while Boat answers: no extension" not_called extend

    paid100_case b9-two
    fake '.planIncluded.vmHoursRemaining = 8'
    hook on-new <<SH
for _ in \$(seq 600); do [ "\$(ls "$CASE"/rc.* 2>/dev/null | wc -l)" -lt 1 ] || break; sleep 0.05; done
SH
    for i in 1 2; do (LOG="t$i-"; own_pool "t$i"; echo "$rc" >"$CASE/rc.$i") & done
    wait
    check "b9: hours for one of two starts: one starts" test "$(cat "$CASE"/rc.* | grep -cx 0)" = 1
    check "b9: hours for one of two starts: one is sent" calls_are new 1

    paid100_case b9-longest
    run --timeout 7200 --idle-ttl-secs 1801 -- true
    check "b9: a call above 3 hours: exit 2" rc_is 2
    check "b9: a call above 3 hours: named" said "the call allows more than 3 hours"
    check "b9: a call above 3 hours: Boat got no call" no_calls
    run --timeout 7200 --idle-ttl-secs 1800 -- true
    check "b9: a call of 3 hours: it runs" rc_is 0

    paid100_case b10
    pool acquire --billed --type default
    fake '.keepGoing.mode = "wallet"'
    run -- true
    check "b10: a refused start: exit 125" rc_is 125
    check "b10: a refused start: its place is given back" state_is '.sandboxes | length' 1
    check "b10: a refused start: the day's count is as before" state_is '.starts | length' 1
    check "b10: a refused start: no second try" test "$(grep -c 'admission refused' "$CASE/err")" = 1

    paid100_case b10-exchange
    pool acquire --billed --count 6
    check "b10: six machines to begin with" rc_is 0
    pool acquire --billed --type default
    check "b10: and a seventh of another kind" rc_is 0
    edit_state ".sandboxes |= map(if .type == \"small\" then .busy = {pid: $$, since: $T0, until: ($T0 + 5000)} else . end)"
    fake '.activeSandboxes = 7 | .planIncluded.vmHoursRemaining = 23'
    run --type small -- true
    check "b10: a refused exchange: exit 125" rc_is 125
    check "b10: a refused exchange: the idle machine is kept" said "admission refused: included-hours; idle bx_fake7 is kept"
    check "b10: a refused exchange: nothing is deleted" test ! -e "$F/ended.log"
    fake '.planIncluded.vmHoursRemaining = 24'
    wrap_boat <<SH
#!/usr/bin/env bash
"$CASE/bin/boat.real" "\$@"
rc=\$?
[ "\$1" != delete ] || { jq -c '.activeSandboxes -= 1' "$F/limits.json" >"$F/limits.tmp" && mv "$F/limits.tmp" "$F/limits.json"; }
exit "\$rc"
SH
    hook on-new <<SH
jq -c '.activeSandboxes += 1' "$F/limits.json" >"$F/limits.new" && mv "$F/limits.new" "$F/limits.json"
SH
    run --type small -- true
    check "b10: seven machines, one of them idle and of another kind: exit 0" rc_is 0
    check "b10: it is exchanged" gone bx_fake7
    check "b10: no record is left" granted_are '[]'
    check "b10: the pool stays at its own seven" state_is '.sandboxes | length' 7
    edit_state ".sandboxes |= map(.busy = {pid: $$, since: $T0, until: ($T0 + 5000)})"
    run --max-sandboxes 12 -- true
    check "b10: a full pool at its own seven: its text" said "every sandbox is busy and the pool is full"
}

paid100_day() {
    local g tool
    echo "== paid100: the upgrade day and a slow Boat =="
    paid20_case b12
    run -- true
    check "b12: before the day it runs" rc_is 0
    pool drain
    : >"$F/calls.log"
    paid_limits plan_A 7 100
    own_pool p
    refused "b12: after the upgrade" plan-mismatch
    use_plan paid100
    for g in go-live oc4 oc5 oc6 oc1; do
        own_pool p
        check "b12: before the yes to $g: refused" said "gate $g is not yes"
        yes100 "$g"
    done
    check "b12: up to here no start" not_called new
    paid_limits plan_other 7 100
    own_pool p
    refused "b12: another key" "plan-mismatch plan_other"
    check "b12: another key: no start" not_called new
    paid_limits plan_A 7 100
    own_pool p
    check "b12: all five yeses: it starts" rc_is 0
    pool drain --pool p
    : >"$F/calls.log"
    paid_limits plan_new 11 100
    own_pool p
    refused "b12: a plan nobody recorded" "plan-mismatch plan_new"
    check "b12: a plan nobody recorded: no start" not_called new
    record y-oc6 '.plan_key = "plan_new" | .price_dollars = 11 | .date = "2026-12-19T11:30:00Z"'
    record y-oc1 '.date = "2026-12-19T11:45:00Z"'
    own_pool p
    check "b12: the plan the new yes names: it starts" rc_is 0
    check "b12: the plan the new yes names: one start is sent" calls_are new 1
    check "b12: a plan without own settings: it says so" said "using the careful default"

    paid100_case b13-hang
    wrap_boat <<SH
#!/usr/bin/env bash
if [ "\$1" = limits ] && [ -e "$CASE/hang" ]; then
    [ "\$(cat "$CASE/hang")" != once ] || rm "$CASE/hang"
    sleep 90
fi
if [ "\$1" = limits ] && [ -e "$CASE/garbage" ]; then rm "$CASE/garbage"; echo 'not json'; exit 0; fi
exec "$CASE/bin/boat.real" "\$@"
SH
    echo always >"$CASE/hang"
    SECONDS=0
    own_pool p
    check "b13: Boat's answer hangs: it ends in time" test "$SECONDS" -le 40
    refused "b13: Boat's answer hangs" limits-unreadable
    check "b13: Boat's answer hangs: the lock is free again" flock -n "$CASE/boat-account-$ACCT.lock" true
    check "b13: Boat's answer hangs: no place is left" test "$(jq '.sandboxes | length' "$CASE/pool/p/pool.json")" = 0
    rm "$CASE/hang"
    pool acquire --billed
    echo once >"$CASE/hang"
    SECONDS=0
    run -- true
    check "b13: the first answer hangs at an extension: the job goes on" rc_is 0
    check "b13: the first answer hangs at an extension: it ends in time" test "$SECONDS" -le 60
    : >"$CASE/garbage"
    run -- true
    check "b13: the first answer cannot be read at an extension: the job goes on" rc_is 0
    check "b13: it was read" test ! -e "$CASE/garbage"
    fake '.activeSandboxes = 1 | .planIncluded.vmHoursRemaining = 6'
    grant_at other $((T0 - 880))
    run -- true
    check "b13: a start is being made at an extension: the job goes on" rc_is 0
    check "b13: a start is being made at an extension: it waited" test "$(cat "$CASE/clock")" -ge $((T0 + 20))
    clock "$T0"
    grant_at other "$T0"
    run -- true
    check "b13: a start that takes longer than a minute: exit 125" rc_is 125
    check "b13: a start that takes longer than a minute: named" said "admission refused: included-hours"
    check "b13: a start that takes longer than a minute: it asked for a minute" test "$(cat "$CASE/clock")" = $((T0 + 60))

    paid100_case b13-flock
    pool acquire --billed
    : >"$F/calls.log"
    mkdir "$CASE/tools"
    while IFS= read -r tool; do ln -s "$tool"/* "$CASE/tools/" 2>/dev/null; done < <(tr ':' '\n' <<<"$PATH")
    rm -f "$CASE/tools/flock" "$CASE/pool/shared/lock"
    PATH="$CASE/tools" run -- true
    check "b13: no flock: exit 2" rc_is 2
    check "b13: no flock: named" said "paid100 needs flock, so it works on Linux only"
    check "b13: no flock: Boat got no call" no_calls
    PATH="$CASE/tools" pool drain
    check "b13: no flock: drain still works" gone bx_fake1
}

in_case() { CASE="$WORK/$1" F="$WORK/$1/fake" WT="$WORK/$1/wt"; }
hold_account() {
    (
        exec 8>"$CASE/boat-account-$ACCT.lock"
        flock 8
        : >"$CASE/held"
        end=$((SECONDS + $1))
        until [ -e "$CASE/free" ] || [ "$SECONDS" -ge "$end" ]; do sleep 0.2 8>&-; done
    ) >/dev/null 2>&1 &
    for _ in $(seq 200); do [ ! -e "$CASE/held" ] || break; sleep 0.05; done
}
timed() {
    local name="$1"
    shift
    (
        LOG="$name-"
        SECONDS=0
        "$@"
        echo "$SECONDS" >"$CASE/$name.secs"
        echo "$rc" >"$CASE/$name.rc"
    ) &
}
ended() { [ "$(cat "$CASE/$1.rc")" = "$2" ]; }
took() { [ "$(cat "$CASE/$1.secs")" -ge "$2" ] && [ "$(cat "$CASE/$1.secs")" -le "$3" ]; }
last_line() { [ "$(tail -n 1 "$CASE/$1-err")" = "boat-pool: $2" ]; }
real_month() {
    fake ".planIncluded.periodEnd = \"$1\" | .subscriptionCurrentPeriodEnd = \"$1\""
}
left_by_one() { jq -c '[[.sandboxes[].id], .starts]' "$CASE/pool/one/pool.json"; cat "$CASE/granted.json"; }
shape() { jq -c '[paths | map(if type == "number" then 0 else . end)] | unique' "$CASE/$1-out"; }
lines() { sed 's/[0-9][0-9.]*/N/g' "$CASE/$1-out"; }

paid100_waits() {
    local EXTRA_ENV="" month before
    echo "== paid100: the wait at the account's lock =="
    month="$(jq -rn 'now + 20 * 86400 | todate')"

    EXTRA_ENV="HIMMEL_BOAT_CLOCK="
    paid100_case d1
    real_month "$month"
    own_pool one --type default
    own_pool three --type default
    own_pool look
    jq --argjson p "$$" --argjson t "$(date +%s)" '.sandboxes[0].busy = {pid: $p, since: $t, until: ($t + 40)}' "$CASE/pool/three/pool.json" >"$CASE/three" &&
        mv "$CASE/three" "$CASE/pool/three/pool.json"
    (LOG=free-json-; pool status --json --pool look)
    (LOG=free-text-; pool status --pool look)
    before="$(left_by_one)"
    hold_account 300
    timed one run --pool one --wait-secs 40 -- true
    timed two run --pool two -- true
    timed three run --pool three --max-sandboxes 1 --wait-secs 60 -- true
    timed json pool status --json --pool look
    timed text pool status --pool look

    paid100_case d1-count
    real_month "$month"
    hook on-new <<SH
(exec 8>"$CASE/boat-account-$ACCT.lock"; flock 8; : >"$CASE/again"; for _ in \$(seq 1200); do [ ! -e "$CASE/free" ] || break; sleep 0.2 8>&-; done) >/dev/null 2>&1 &
for _ in \$(seq 200); do [ ! -e "$CASE/again" ] || break; sleep 0.05; done
SH
    hold_account 60
    timed four own_pool default --count 2 --wait-secs 80
    EXTRA_ENV=""

    paid100_case b13-lock
    hold_account 40
    timed start run --wait-secs 120 -- true

    paid100_case b13-lock-no
    prepared_no
    hold_account 40
    timed start run --wait-secs 120 -- true
    (for _ in $(seq 150); do ! state_is '.sandboxes | length' 1 2>/dev/null || break; sleep 0.2; done; sleep 5; mv "$CASE/no.json" "$CASE/evidence/gates/no-oc6.json") &

    paid100_case b13-lock-slow
    hook on-new <<SH
: >"$CASE/at-new"
for _ in \$(seq 1200); do [ ! -e "$CASE/go" ] || break; sleep 0.05; done
SH
    hold_account 15
    timed start run --wait-secs 600 -- true
    sleep 5
    clock $((T0 + 590))
    for _ in $(seq 1200); do [ ! -e "$CASE/at-new" ] || break; sleep 0.05; done
    clock $((T0 + 1390))
    (LOG=reap-; pool reap)
    : >"$CASE/go"

    in_case d1
    for _ in $(seq 1200); do [ ! -e "$CASE/three.rc" ] || [ ! -e "$CASE/one.rc" ] || break; sleep 0.2; done
    echo "d1: measured seconds: --wait-secs 40: $(cat "$CASE/one.secs"), without the option: $(cat "$CASE/two.secs"), --wait-secs 60: $(cat "$CASE/three.secs")"
    check "d1: --wait-secs 40: exit 125" ended one 125
    check "d1: --wait-secs 40: it ends after 40 to 85 seconds" took one 40 85
    check "d1: without the option: exit 125" ended two 125
    check "d1: without the option: one try of 30 seconds" took two 25 55
    check "d1: --wait-secs 60, the first 40 for a place: exit 125" ended three 125
    check "d1: --wait-secs 60, the first 40 for a place: it ends after 60 to 95 seconds" took three 60 95
    check "d2: the lock is held: status --json answers" ended json 0
    check "d2: the lock is held: status --json answers at once" took json 0 10
    check "d2: the lock is held: the same fields" test "$(shape json)" = "$(shape free-json)"
    check "d2: the lock is held: status answers" ended text 0
    check "d2: the lock is held: status answers at once" took text 0 10
    check "d2: the lock is held: the same lines" test "$(lines text)" = "$(lines free-text)"
    check "d3: its last line" last_line one "admission refused: active-cap"
    check "d3: the line before says how long" grep -qxE "boat-pool: the account's lock stayed busy for [4-7][0-9] seconds" "$CASE/one-err"
    check "d3: no start was sent" calls_are new 3
    check "d3: places, the day's count and the granted starts are as before" test "$(left_by_one)" = "$before"
    : >"$CASE/free"
    EXTRA_ENV="HIMMEL_BOAT_CLOCK="
    run --pool one --wait-secs 40 -- true
    EXTRA_ENV=""
    check "d3: the lock is free: the same call starts" rc_is 0
    check "d3: the lock is free: one machine" calls_are new 4

    in_case b13-lock
    for _ in $(seq 600); do [ ! -e "$CASE/start.rc" ] || break; sleep 0.2; done
    check "b13: the lock is held for 40 seconds: the start goes through" ended start 0
    check "b13: the lock is held for 40 seconds: it waited" test "$(cat "$CASE/start.secs")" -ge 35
    in_case b13-lock-no
    for _ in $(seq 600); do [ ! -e "$CASE/start.rc" ] || break; sleep 0.2; done
    check "b13: a no while it waits at the lock: exit 2" ended start 2
    check "b13: a no while it waits at the lock: named" last_line start "gate oc6 is not yes"
    check "b13: a no while it waits at the lock: no start is sent" not_called new
    check "b13: a no while it waits at the lock: no place is left" state_is '.sandboxes | length' 0
    in_case b13-lock-slow
    for _ in $(seq 600); do [ ! -e "$CASE/start.rc" ] || break; sleep 0.2; done
    check "b13: nearly 10 minutes at the lock, then a slow start: it goes through" ended start 0
    check "b13: nearly 10 minutes at the lock, then a slow start: it keeps its place" state_is '[.sandboxes[].id] | tostring' '["bx_fake1"]'
    check "b13: nearly 10 minutes at the lock, then a slow start: one start" calls_are new 1

    in_case d1-count
    for _ in $(seq 900); do [ ! -e "$CASE/four.rc" ] || break; sleep 0.2; done
    : >"$CASE/free"
    echo "d1: measured seconds: --count 2 --wait-secs 80: $(cat "$CASE/four.secs")"
    check "d1: --count 2 --wait-secs 80: exit 4" ended four 4
    check "d1: --count 2 --wait-secs 80: one machine started" calls_are new 1
    check "d1: --count 2 --wait-secs 80: the second start is refused" last_line four "admission refused: active-cap"
    check "d1: --count 2 --wait-secs 80: it ends after 110 to 160 seconds" took four 110 160
    wait
}

paid20_rows() {
    echo "== paid20 stays as it is =="
    paid20_case c1
    pool acquire --billed --max-sandboxes 1
    check "c1: a start: its whole line" grep -qxE 'boat-pool: started bx_fake1 \(slot s[0-9]+-[0-9]+-[0-9]+\)' "$CASE/err"
    run --max-sandboxes 1 -- true
    check "c1: reuse: exit 0" rc_is 0
    check "c1: reuse: its whole line" grep -qx 'boat-pool: reused bx_fake1 (0 starts)' "$CASE/err"
    pool status --json
    check "c1: the fields of status" test "$(jq -c '[keys, (.remote | keys), .remote.vm_hours_remaining]' "$CASE/out")" = '[["burn","max","pool","remote","sandboxes","starts_budget","starts_last_day"],["extra_starts","starts_day_limit","starts_day_used","vm_hours_remaining"],100]'
    edit_state ".sandboxes[0].busy = {pid: $$, since: $T0, until: ($T0 + 5000)}"
    run --max-sandboxes 1 -- true
    check "c1: full: exit 125" rc_is 125
    check "c1: full: its whole line" test "$(tail -n 1 "$CASE/err")" = "boat-pool: every sandbox is busy and the pool is full"
    fake '.planIncluded.vmHoursRemaining = 0.1'
    run -- true
    check "c1: too few hours: exit 125" rc_is 125
    check "c1: too few hours: its whole line" test "$(tail -n 1 "$CASE/err")" = "boat-pool: admission refused: included-hours"
    fake '.planIncluded.vmHoursRemaining = 100 | .sandboxPlanKey = "plan_A"'
    run -- true
    check "c1: another key: its whole line" test "$(tail -n 1 "$CASE/err")" = "boat-pool: admission refused: plan-mismatch"
    check "c1: no record of granted starts" test ! -e "$CASE/granted.json"

    paid20_case c0
    record oc3 'del(.plan_key)'
    pool acquire --billed
    check "c0: a paid20 yes that names no plan: exit 4" rc_is 4
    check "c0: a paid20 yes that names no plan: named" said "plan-mismatch"
    check "c0: a paid20 yes that names no plan: no start" not_called new

    paid20_case c3
    record oc1p '.plan_key = "plan_big" | .price_dollars = 11'
    paid_limits plan_big 11 100
    pool acquire --billed
    check "c3: an account record naming another plan than the yes: exit 4" rc_is 4
    check "c3: an account record naming another plan than the yes: named" said "plan-mismatch"
    check "c3: an account record naming another plan than the yes: no start" not_called new

    paid20_case c2
    fake '.planIncluded.vmHoursRemaining = 0.5'
    pool acquire --billed --type default
    refused "c2: a default machine counts whole" included-hours
    pool acquire --billed --type small
    check "c2: a small machine counts half" rc_is 0
}

cut_rows() {
    long_run() { printf '%s\n' "echo one; echo two; echo warn >&2; echo x >>'$CASE/started'; exit 7"; }
    echo "== a run whose connection breaks is read again =="
    starts() { wc -l <"$CASE/started" | tr -d ' '; }
    new_case cut-twice
    : >"$F/frames"
    echo 2 >"$F/cuts"
    run -- bash -c "$(long_run)"
    check "cut twice: the run's own code" rc_is 7
    check "cut twice: the whole output once" test "$(cat "$CASE/out")" = $'one\ntwo'
    check "cut twice: its error output" said warn
    check "cut twice: started once" test "$(starts)" = 1
    check "cut twice: one machine" calls_are new 1
    check "cut twice: the machine is free again" state_is '[.sandboxes[].busy] | tostring' '[null]'

    new_case ends-141
    : >"$F/frames"
    run -- bash -c 'echo one; exit 141'
    check "a command that ends with 141: its code" rc_is 141
    check "a command that ends with 141: nothing is read again" not_said "connection"

    new_case time-is-up
    wrap_boat <<SH
#!/usr/bin/env bash
if [[ "\$1 \$*" == "exec "*" too-slow" ]]; then echo '{"exitCode":143,"timedOut":true,"stdout":"part","stderr":""}'; exit 143; fi
if [[ "\$1 \$*" == "exec "*" too-slow-by-far" ]]; then
    echo '{"processId":5,"stderrOffset":0,"stdoutOffset":0,"type":"attached"}'
    echo '{"data":"part","nextOffset":4,"type":"stdout"}'
    echo '{"exitCode":143,"signal":"SIGTERM","status":"exited","stderrOffset":0,"stdoutOffset":4,"type":"exit"}'
    exit 124
fi
exec "$CASE/bin/boat.real" "\$@"
SH
    run --timeout 60 -- too-slow
    check "a command stopped at its time limit: exit 124" rc_is 124
    check "a command stopped at its time limit: its output so far" printed part
    run --timeout 601 -- too-slow-by-far
    check "a command stopped at a limit over ten minutes: exit 124" rc_is 124
    check "a command stopped at a limit over ten minutes: its output so far" printed part

    new_case no-code
    wrap_boat <<SH
#!/usr/bin/env bash
if [[ "\$1 \$*" == "exec "*" killed-there" ]]; then echo '{"exitCode":null,"signal":"SIGKILL","status":"exited","type":"exit"}'; exit 0; fi
exec "$CASE/bin/boat.real" "\$@"
SH
    run -- killed-there
    check "a run that ended without an exit code is not green" rc_is 125

    new_case cut-payload
    mkdir "$CASE/payload" && echo one >"$CASE/payload/one.txt"
    : >"$F/frames"
    echo 1 >"$F/cuts"
    payload -- sh -c 'cat one.txt'
    check "a cut upload run: exit 0" rc_is 0
    check "a cut upload run: every line can be read, the output stands there once" test "$(jq -rj 'select(.type == "stdout") | .data' "$CASE/out")" = one

    new_case cut-lost
    : >"$F/frames"
    echo 1 >"$F/cuts"
    : >"$F/lost"
    run -- bash -c "$(long_run)"
    check "a run that is gone: no result" rc_is 125
    check "a run that is gone: it is said" said "gave no result"
    check "a run that is gone: not started again" test "$(starts)" = 1
    check "a run that is gone: its machine is deleted" gone bx_fake1

    new_case cut-for-good
    : >"$F/frames"
    echo 1000000 >"$F/cuts"
    run --timeout 601 -- bash -c "$(long_run)"
    check "never read again in its time: no result" rc_is 125
    check "never read again in its time: its machine is deleted" gone bx_fake1
}
green_rows() {
    local execs=0
    echo "== a green run answers for the same files =="
    new_case green-again
    git -C "$WT" clean -fdq
    ask() { pool run --billed --worktree "$WT" "$@"; }
    answers() {
        check "$1: answered from the first run" said "already green: commit "
        check "$1: nothing is run" calls_are exec "$execs"
        check "$1: the same output" test "$(cat "$CASE/out")" = alpha
        check "$1: exit 0" rc_is 0
    }
    runs() {
        check "$1: a machine runs it" test "$(calls exec)" -gt "$execs"
        check "$1: no old answer" not_said "already green"
        execs="$(calls exec)"
    }
    commit() { git -C "$WT" -c user.name=t -c user.email=t@localhost commit -q "$@"; }
    ask -- cat a.txt; runs "the first run"
    ask -- cat a.txt; answers "the same call again"
    ask -- cat b.txt; runs "another command"
    ask --again -- cat a.txt; runs "--again"
    commit --allow-empty -m words
    ask -- cat a.txt; answers "a commit with the same files"
    echo more >>"$WT/b.txt"
    ask -- cat a.txt; runs "an uncommitted line"
    commit -am line
    ask -- cat a.txt; runs "a changed file"
    ask -- sh -c "! test -e '$CASE/broken'"; runs "a test that can turn red"
    : >"$CASE/broken"
    ask --again -- sh -c "! test -e '$CASE/broken'"; runs "it turns red"
    check "it turns red: its code" rc_is 1
    ask -- sh -c "! test -e '$CASE/broken'"; runs "after the red run the old green one is gone"
    touch -t 202601010000 "$CASE"/pool/green/*
    ask -- cat a.txt; runs "a green run older than a week"
    ask -- bash scripts/t/test-red.sh; runs "a red run"
    check "a red run: its code" rc_is 7
    ask -- bash scripts/t/test-red.sh; runs "a red run again"
    check "a red run again: its code" rc_is 7
    pool run --billed --payload "$WT/scripts/t" -- true; runs "an upload"
    pool run --billed --payload "$WT/scripts/t" -- true; runs "the same upload again"

    new_case green-cut
    execs=0
    wrap_boat <<SH
#!/usr/bin/env bash
[[ "\$1 \$*" == "exec "*" cat a.txt" ]] || exec "$CASE/bin/boat.real" "\$@"
"$CASE/bin/boat.real" "\$@" | jq -c '.stdoutTruncated = true'
SH
    ask -- cat a.txt; runs "output that Boat cut"
    check "output that Boat cut: it is said" said "the output is not whole: Boat cut it"
    check "output that Boat cut: what came is printed" printed alpha
    ask -- cat a.txt; runs "output that Boat cut is never kept"
}
warm_rows() {
    local busy
    echo "== warm machines are used while starts are short =="
    new_case warm-other
    pool acquire --billed --count 2
    remote_state stopped
    edit_state '.sandboxes |= map(if .id == "bx_fake1" then .last_used += 1 else . end)'
    fake '.starts.day.used = .starts.day.limit'
    run -- true
    check "a stopped machine that may not be woken: the run succeeds" rc_is 0
    check "a stopped machine that may not be woken: the warm one is used" said "reused bx_fake2 (0 starts)"

    new_case warm-before-asleep
    pool acquire --billed --count 2
    remote_state stopped
    edit_state '.sandboxes |= map(if .id == "bx_fake1" then .last_used += 1 else . end)'
    run -- true
    check "one asleep, one awake, starts left: the awake one is used" said "reused bx_fake2 (0 starts)"
    check "one asleep, one awake, starts left: nothing is woken" calls_are resume 0
    check "one asleep, one awake, starts left: no start is booked" state_is '.starts | length' 2

    new_case warm-busy
    pool acquire --billed
    fake '.starts.day.used = .starts.day.limit'
    busy=".sandboxes[0].busy = {pid: $$, since: $T0, until: ($T0 + 12)}"
    edit_state "$busy"
    run -- true
    check "no start left, no wait: exit 125" rc_is 125
    check "no start left, no wait: the last line names the limit" test "$(tail -n 1 "$CASE/err")" = "boat-pool: admission refused: remote-window-day"
    run --wait-secs 55 -- true
    check "no start left: the run waits for the busy machine" said "reused bx_fake1 (0 starts)"
    clock "$T0"
    edit_state "$busy"
    echo scripts/t/test-ok.sh >"$CASE/suites"
    pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites" --wait-secs 55
    check "no start left: a fanout waits for the busy machine" rc_is 0
    check "no start left: one start in all" calls_are new 1

    new_case window-edge
    fake '.starts.hour.used = 59'
    pool acquire --billed
    check "one start left in the hour window: admitted" rc_is 0
    new_case window-minute
    fake '.starts.minute.used = 11'
    pool acquire --billed
    check "one start left in the minute window: admitted" rc_is 0
    check "one start left in the minute window: a start was sent" calls_are new 1

    local verb
    for verb in run fanout; do
        new_case "gate-wait-$verb"
        pool acquire --billed
        fake '.starts.day.used = .starts.day.limit'
        edit_state ".sandboxes[0].busy = {pid: $$, since: $T0, until: ($T0 + 200)}"
        jq '.decision = "no"' "$CASE/evidence/gates/golive.json" >"$CASE/no.json"
        (for _ in $(seq 1200); do
            if [ "$(cat "$CASE/clock")" -gt "$((T0 + 10))" ] 2>/dev/null; then mv "$CASE/no.json" "$CASE/evidence/gates/golive.json"; exit; fi
            sleep 0.02
        done) &
        if [ "$verb" = run ]; then
            run --wait-secs 1000 -- true
        else
            echo scripts/t/test-ok.sh >"$CASE/suites"
            pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites" --wait-secs 1000
        fi
        wait
        check "a gate withdrawn while a $verb waits: exit 2" rc_is 2
        check "a gate withdrawn while a $verb waits: named" said "is not yes"
    done

    new_case swap-waits
    pool acquire --billed --count 2
    edit_state ".sandboxes[0].busy = {pid: $$, since: $T0, until: ($T0 + 12)} | .sandboxes[1].config = \"held\""
    fake '.starts.day.used = .starts.day.limit'
    run --max-sandboxes 2 --wait-secs 55 -- true
    check "a swap that gets no start: the run waits for the busy machine" said "reused bx_fake1 (0 starts)"

    new_case own-defaults
    seeded shared 70
    edit_state ".sandboxes = [range(12) | {id: \"bx_b\(.)\", slot: \"b\(.)\", state: \"warm\", type: \"small\", config: \"held\", worktree: \"\", created_at: $T0, last_used: $T0, idle_ttl: 9000, busy: {pid: $$, since: $T0, until: ($T0 + 9000)}}]"
    OWN_DEFAULTS=1 run -- true
    check "no options: machine 13 and start 71 are admitted" rc_is 0
    clock $((T0 + 1700))
    fake '.starts.day.used = .starts.day.limit'
    OWN_DEFAULTS=1 run -- true
    check "no options: a machine idle for 1700 s is still warm" said "reused bx_fake1 (0 starts)"
    OWN_DEFAULTS=1 run --pool shared -- true
    check "no options: joins the shared pool" said "reused bx_fake1 (0 starts)"
    edit_state ".sandboxes |= map(if .config != \"held\" then .busy = {pid: $$, since: ($T0 + 1700), until: ($T0 + 1800)} else . end)"
    OWN_DEFAULTS=1 run -- true
    check "no options: the run waits for the busy machine" said "reused bx_fake1 (0 starts)"
}

second_service() {
    local PATH="$PATH" head why tree commit ticket=123 later=456 unpublished real_git real_tar uses uses_n
    new_case second
    real_git=$(command -v git)
    real_tar=$(command -v tar)
    PATH="$CASE/bin:$PATH"
    mkdir -p "$CASE/home/.himmel/state"
    echo 98765 >"$CASE/home/.himmel/state/never-boat"
    cp "$REPO_ROOT/.gitleaks.toml" "$WT/"
    git -C "$WT" add .gitleaks.toml && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qm rules || exit 1
    git clone -q "$WT" "$CASE/clean" || exit 1
    WT="$CASE/clean"
    git -C "$WT" checkout -qb "feat/himmel-$ticket-test"
    git -C "$WT" remote set-url origin https://github.com/example/project
    head=$(git -C "$WT" rev-parse HEAD)
    git -C "$WT" update-ref refs/remotes/origin/main "$head"
    printf '%s\n' '#!/usr/bin/env bash' "if [ \"\$1\" = ls-remote ]; then case \$PWD in */scratch.*) cat '$CASE/public'; exit ;; esac; exit 128; fi" \
        "a=(); for x; do [ \"\$x\" != https://github.com/example/project ] || [ ! -d '$CASE/ahead' ] || x='$CASE/ahead'; a+=(\"\$x\"); done" \
        "case \" \$*\" in *' rev-parse --verify HEAD') if [ -e '$CASE/late-commit' ]; then rm '$CASE/late-commit'; '$real_git' -C '$WT' -c user.name=t -c user.email=t@localhost commit -q --allow-empty -m late; fi ;; esac" \
        "exec '$real_git' \"\${a[@]}\"" >"$CASE/bin/git"
    chmod +x "$CASE/bin/git"
    publish() { printf '%s\trefs/heads/seen\n' "$(git -C "$WT" rev-parse "$1")" >>"$CASE/public"; }
    publish HEAD
    printf '%s\tHEAD\n' "$(git -C "$WT" rev-parse HEAD)" >>"$CASE/public"
    cp "$HERE/fixtures/fake-instabox.sh" "$CASE/bin/instabox"
    printf '%s\n' '#!/usr/bin/env bash' 'if [ "$1" = stdin ]; then cat >/dev/null; fi' '[ ! -e "$HOME/scan-hit" ]' >"$CASE/bin/gitleaks"
    chmod +x "$CASE/bin/instabox" "$CASE/bin/gitleaks"
    fake '.nextStartDollars = 1'
    run -- bash scripts/t/test-ok.sh
    check "default: no second service" rc_is 125
    check "default: no query" test ! -f "$F/second"
    mkdir "$CASE/policy"
    echo 98765 >"$CASE/policy/stay-on-boat"
    cat >"$CASE/policy/boat-fallback.sh" <<'POLICY'
INSTA_HOME=${BASH_SOURCE[0]%/*}
insta_may() {
    printf '%s\n' "$RUN_CHANGED" >>"$INSTA_HOME/seen"
    printf '%s\n' "${GUARD_CHANGE-}" >"$INSTA_HOME/word"
    INSTA_NO="the ticket is on the list stay-on-boat"
    ! grep -wFf "$INSTA_HOME/stay-on-boat" <<<"$3" || return 1
    INSTA_NO="the change holds guard or trust files (a.txt)"
    [ ! -e "$INSTA_HOME/deny" ]
}
POLICY
    jq -n --arg policy "$CASE/policy" '{kind:"instabox",atOnce:3,startsPerDay:7,org:"demo",snapshot:"clean",
        repository:"https://github.com/example/project",policyDir:$policy,maxCredit:50}' >"$CASE/entry"
    places() {
        jq -n --slurpfile e "$CASE/entry" '{vm:{places:[$ARGS.positional[]
            | if . == "instabox" then $e[0] else {kind:., atOnce:12, startsPerDay:60} end]}}' --args "$@" >"$CASE/home/.himmel/config.json"
    }
    places boat instabox
    jq -n '{org:{id:"demo"}, machines:0, limits:{maxMachines:4}, cost:{allowanceUSD:4, creditsUSD:6, creditsUsedUSD:0, costUSD:1, extraStartsUSD:0, overageUSD:0, starts:{enforced:true, extraMonthUSD:0, nextStartUSD:0, extraStarts:"fail",
        windows:[("day","hour","minute") | {window:., used:1, included:8}]}}}' >"$F/usage"
    echo '{"limits":{"spendCapUSD":9}}' >"$F/workspace"
    run -- bash scripts/t/test-ok.sh
    check "paid next start: second service runs" rc_is 0
    check "second service: one result" printed ok-suite
    check "second service: exact head and machine" said "provider=instabox machine=pool-"
    check "second service: exact commit" said "commit=$head exit=0"
    check "second service: the command gets a scratch folder" grep -q 'export TMPDIR && exec .* bash scripts/t/test-ok.sh$' "$F/second"
    uses="$CASE/pool/uses.jsonl"
    used_by() {
        jq -se --arg head "$head" --arg service "$1" --argjson exit "$2" 'last | .service == $service and .pool == "shared"
            and (.ticket | endswith("-123")) and (.branch | endswith("-123-test")) and .commit == $head and .exit == $exit
            and .minutes == 0 and .began == .ended and (.machine | startswith(if $service == "boat" then "bx_fake" else "pool-123-" end))' "$uses"
    }
    check "who used it: InstaBox" used_by instabox 0
    check "second service: server expiry and neither kind of secret" grep -qE '^create .*--delete-after [0-9]+[ms] .*--no-vault --secrets none' "$F/second"
    check "second service: deleted" grep -q '^rm ' "$F/second"
    copy_origin() {
        check "second service, $1: the copy names the public repository as its origin" \
            test "$(git -C "$2" config remote.origin.url)" = https://github.com/example/project
        git -C "$2" push origin HEAD:refs/heads/made-up >"$CASE/push.out" 2>&1
        check "second service, $1: a push from the copy goes nowhere" grep -q "'no-push' does not appear to be a git repository" "$CASE/push.out"
    }
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$WT.insteadOf" GIT_CONFIG_VALUE_0=https://github.com/example/project \
        sh "$F/copy" "$CASE/copy" https://github.com/example/project "$head" >/dev/null 2>&1
    check "second service, public commit: the copy holds it" test "$(git -C "$CASE/copy" rev-parse HEAD)" = "$head"
    copy_origin "public commit" "$CASE/copy"
    check "second service: Boat has no start" calls_are new 0
    cp "$F/limits.json" "$CASE/limits.kept"
    cp "$CASE/evidence/gates/oc1.json" "$CASE/oc1.kept"
    cp "$F/second" "$CASE/second.kept"
    record oc1 '.extra_starts = "wallet" | .auto_topup = "off" | .wallet_dollars = 8'
    fake '.keepGoing = {mode: "wallet", enabled: false} | .wallet = {balanceDollars: 5} | .startLimitsWithWallet = {perDay: 6000, perHour: 2400, perMinute: 240} | .nextStartDollars = 0.5'
    run --max-starts-per-day place -- true
    check "included starts used: the second service runs it" said "provider=instabox"
    check "included starts used: the refusal is named" said "admission refused: included-starts-used"
    fake '.nextStartDollars = 6 | .startWindowFull = {window: "day", limit: 924, freesAt: "2027-01-02T04:04:32.830Z"}'
    run -- true
    check "the wallet is empty: the second service runs it" said "provider=instabox"
    check "the wallet is empty: the refusal is named" said "admission refused: starts-used-up: all 924 included starts of the last 24 hours are used, the next one frees at 2027-01-02 04:04:32 UTC, and the wallet does not cover a paid start"
    check "the second service: its start is announced before it is there" test "$(grep -oE '^boat-pool: (starting|started) instabox' "$CASE/err" | paste -sd ' ' -)" = "boat-pool: starting instabox boat-pool: started instabox"
    cp "$CASE/oc1.kept" "$CASE/evidence/gates/oc1.json"
    cp "$CASE/limits.kept" "$F/limits.json"
    fake '.nextStartDollars = 0'
    : >"$F/calls.log"
    run --no-boat -- true
    check "a run that leaves Boat out: the second service runs it" said "provider=instabox"
    check "a run that leaves Boat out: Boat could, and is not asked" no_calls
    fake '.nextStartDollars = 0 | .starts.day.used = .starts.day.limit'
    run -- true
    check "the day window is full: the second service runs it" said "provider=instabox"
    check "used-up starts: Boat has no start" calls_are new 0
    cp "$CASE/limits.kept" "$F/limits.json"
    cp "$CASE/entry" "$CASE/entry.named"
    jq 'del(.snapshot)' "$CASE/entry.named" >"$CASE/entry"
    places instabox
    : >"$F/second"
    run -- true
    check "no image named and none saved: InstaBox refuses" rc_is 125
    check "no image named and none saved: reason" said "no snapshot $IMG"
    check "no image named and none saved: no machine" test "$(grep -c '^create ' "$F/second")" = 0
    echo "[{\"name\":\"$IMG\",\"orgId\":\"demo\",\"status\":\"ready\"}]" >"$F/snapshots"
    run -- true
    check "no image named: the repository's image" grep -q "^create .*--snapshot $IMG " "$F/second"
    cp "$CASE/entry.named" "$CASE/entry"
    places instabox
    : >"$F/second"
    run -- true
    check "the entry's image replaces it" grep -q '^create .*--snapshot clean ' "$F/second"
    rm "$F/snapshots"
    places instabox
    : >"$F/second"
    : >"$CASE/late-commit"
    run -- true
    check "a commit after the first look: InstaBox refuses" rc_is 125
    check "a commit after the first look: reason" said "the head changed since"
    git -C "$WT" reset -q --soft "$head"
    for why in assume-unchanged skip-worktree; do
        git -C "$WT" update-index "--$why" a.txt
        run -- true
        check "a file hidden by $why: InstaBox refuses" rc_is 125
        check "a file hidden by $why: reason" said "a file is hidden from git"
        git -C "$WT" update-index "--no-$why" a.txt
    done
    check "a changed head or a hidden file: no machine" test "$(grep -c '^create ' "$F/second")" = 0
    places boat instabox
    cp "$CASE/second.kept" "$F/second"
    fake '.nextStartDollars = 0 | .activeSandboxes = .maxActiveSandboxes'
    echo 7 >"$F/exit"
    run -- bash scripts/t/test-red.sh
    check "active limit: red remains red" rc_is 7
    check "two calls, two starts" test "$(grep -c '^create ' "$F/second")" = 2
    check "two calls, two jobs" test "$(grep -c -- '--background' "$F/second")" = 2
    check "a red is deleted too" test "$(grep -c '^rm ' "$F/second")" = 2
    rm "$F/exit"
    cp "$F/usage" "$F/free"
    for why in '.cost.starts.windows[1].used = 8' '.cost.starts.windows = []' '.cost.starts.nextStartUSD = 1' \
        '.cost.starts.extraStarts = "other"' 'del(.cost.starts.extraStarts)' '.machines = 3' '.cost.starts.windows[0].used = 7'; do
        jq "$why" "$F/free" >"$F/usage"
        run -- true
        check "no room: $why" rc_is 125
        check "no room: reason" said "instabox refused"
        check "no room: the caller can wait" test "$(tail -n 1 "$CASE/err")" = "boat-pool: admission refused: active-cap"
    done
    for why in '.cost.costUSD = 8 | .cost.creditsUSD = 2' '.cost.costUSD = 50 | .cost.creditsUSD = 0' '.cost.overageUSD = 0.1' '.cost.costUSD = "1"' \
        'del(.cost.allowanceUSD)' 'del(.cost.creditsUSD)' 'del(.cost.costUSD)' 'del(.cost.overageUSD)' 'del(.cost.starts.extraMonthUSD)' '.cost.starts.extraMonthUSD = 8' \
        'del(.cost.extraStartsUSD) | .cost.starts.extraMonthUSD = 0.5' '.cost.extraStartsUSD = null' '.cost.extraStartsUSD = "0"' '.cost.costUSD = 4 | .cost.extraStartsUSD = 1 | .cost.starts.extraMonthUSD = 5'; do
        jq "$why" "$F/free" >"$F/usage"
        run -- true
        check "no prepaid money: $why" rc_is 125
        check "no prepaid money: reason" said "no money left on the plan"
    done
    jq '.cost.costUSD = 7.5' "$F/free" >"$F/usage"
    cp "$F/second" "$CASE/second.kept"
    run -- true
    check "money above the reserve: runs" said "provider=instabox"
    jq 'del(.cost.extraStartsUSD)' "$F/free" >"$F/usage"
    run -- true
    check "no paid start listed yet: runs" said "provider=instabox"
    pay='.cost.starts.extraStarts = "pay"'
    paid="$pay | .cost.starts.windows[1].used = 8"
    for why in "$paid" "$pay | .cost.starts.windows[0] |= (.used = 3 | .included = 3)" \
        "$pay | .cost.starts.windows[2].used = 8" "$pay | .cost.starts.nextStartUSD = 1"; do
        jq "$why" "$F/free" >"$F/usage"
        run -- true
        check "a start that would be bought is refused: $why" rc_is 125
        check "a start that would be bought: reason" said "no free machine or included start"
    done
    for why in "$pay" "$pay | .cost.costUSD = 6 | .cost.overageUSD = 2"; do
        jq "$why" "$F/free" >"$F/usage"
        run -- true
        check "extra starts on, an included start is free: $why" said "provider=instabox"
    done
    for why in '.cost.costUSD = 10 | .cost.creditsUSD = 4' "$pay | .cost.costUSD = 10 | .cost.creditsUSD = 4"; do
        jq "$why" "$F/free" >"$F/usage"
        run -- true
        check "used credit is counted once: $why" said "provider=instabox"
    done
    jq '.cost.remainingUSD = null' "$F/free" >"$F/usage"
    run -- true
    check "no figure for the spend cap: runs" said "provider=instabox"
    jq '.cost.remainingUSD = 2.5' "$F/free" >"$F/usage"
    run -- true
    check "the spend cap leaves enough: runs" said "provider=instabox"
    for why in '.cost.remainingUSD = 2' '.cost.remainingUSD = "9"' '.cost.remainingUSD = false' '.cost.remainingUSD = 2.1 | .cost.extraStartsUSD = 0 | .cost.starts.extraMonthUSD = 0.15'; do
        jq "$why" "$F/free" >"$F/usage"
        run -- true
        check "the spend cap is near or unreadable: $why" rc_is 125
        check "the spend cap is near or unreadable: reason" said "under the spend cap"
    done
    jq 'del(.maxCredit)' "$CASE/entry" >"$CASE/entry.plain"
    cp "$CASE/entry.plain" "$CASE/entry"
    places boat instabox
    for why in . '.cost.creditsUSD = 0' "$pay"; do
        jq "$why" "$F/free" >"$F/usage"
        run -- true
        check "no maxCredit, the plan has room: runs: $why" said "provider=instabox"
    done
    for why in '.cost.costUSD = 2' '.cost.costUSD = 7.5' "$pay | .cost.costUSD = 6 | .cost.overageUSD = 2" '.cost.costUSD = 4 | .cost.remainingUSD = 9' \
        '.cost.costUSD = 4 | .cost.creditsUSD = 0' '.cost.costUSD = 4 | .cost.remainingUSD = 1'; do
        jq "$why" "$F/free" >"$F/usage"
        run -- true
        check "no maxCredit, the plan is used up, bought credit is there: $why" rc_is 125
        check "no maxCredit, the plan is used up: names the setting" said "bought credit is used only when maxCredit is set"
    done
    jq 'del(.cost.costUSD)' "$F/free" >"$F/usage"
    run -- true
    check "no maxCredit, the cost cannot be read: refused" rc_is 125
    jq '.maxCredit = 10' "$CASE/entry.plain" >"$CASE/entry"
    places boat instabox
    jq '.cost.creditsUsedUSD = 7' "$F/free" >"$F/usage"
    run -- true
    check "credit used under maxCredit: runs" said "provider=instabox"
    for why in '.cost.creditsUsedUSD = 8' 'del(.cost.creditsUsedUSD)' '.cost.creditsUsedUSD = "0"'; do
        jq ".cost.creditsUsedUSD = 0 | $why" "$F/free" >"$F/usage"
        run -- true
        check "maxCredit reached or unreadable: $why" rc_is 125
        check "maxCredit reached or unreadable: reason" said "reaches maxCredit"
    done
    jq '.cost.creditsUsedUSD = 5 | .cost.starts.extraMonthUSD = 4' "$F/free" >"$F/usage"
    run -- true
    check "paid starts not yet rated reach maxCredit" said "reaches maxCredit"
    jq "$paid | .cost.starts.nextStartUSD = 3 | .cost.creditsUsedUSD = 5" "$F/free" >"$F/usage"
    run -- true
    check "the next start would pass maxCredit: refused" rc_is 125
    check "the next start would pass maxCredit: reason" said "reaches maxCredit"
    jq '.maxCredit = 50' "$CASE/entry.plain" >"$CASE/entry"
    places boat instabox
    jq '.cost = {allowanceUSD: 100, costUSD: 0.9, creditRemainingUSD: 99.1, overageUSD: 0, creditsUSD: 0, creditsUsedUSD: 9.86, remainingUSD: 100.1,
        starts: (.cost.starts + {extraStarts: "pay", nextStartUSD: 0, extraStartUSD: 0.05, extraDayCapUSD: 15, extraMonthUSD: 0})}' "$F/free" >"$F/plan"
    cp "$F/plan" "$F/usage"
    run -- true
    check "free start on the plan's allowance, no prepaid: runs" said "provider=instabox"
    for why in '.cost.costUSD = 98' '.cost.costUSD = 98.1 | .cost.creditsUSD = 0.1' '.cost.costUSD = 100' '.cost.starts.nextStartUSD = 0.05' 'del(.cost.starts.nextStartUSD)' \
        '.cost.starts.nextStartUSD = "0"' '.cost.overageUSD = 0.1'; do
        jq "$why" "$F/plan" >"$F/usage"
        run -- true
        check "on the plan: $why" rc_is 125
        check "on the plan: reason" said "no money left on the plan"
    done
    jq '.cost.starts.windows[1].used = 8' "$F/plan" >"$F/usage"
    run -- true
    check "on the plan, no included start left: refused" rc_is 125
    check "on the plan, no included start left: reason" said "no free machine or included start"
    cp "$CASE/entry.plain" "$CASE/entry"
    places boat instabox
    cp "$CASE/second.kept" "$F/second"
    cp "$F/free" "$F/usage"
    echo "$ticket" >"$CASE/home/.himmel/state/never-boat"
    run -- true
    check "barred ticket" said "barred"
    echo 98765 >"$CASE/home/.himmel/state/never-boat"
    touch "$CASE/home/scan-hit"
    run -- true
    check "secret scan hit" said "gitleaks"
    rm "$CASE/home/scan-hit"
    touch "$F/unclear"
    run -- true
    check "unclear second start: no run" rc_is 125
    check "unclear second start: no retry" said "no retry"
    check "unclear second start: deleted by name" grep -qE '^rm pool-123-[0-9a-f]{20} --yes --json$' "$F/second"
    rm "$F/unclear"
    cp "$F/second" "$CASE/second.kept"
    : >"$F/second"
    touch "$F/starting"
    run -- true
    check "a machine that is not running: no run" rc_is 125
    check "a machine that is not running: deleted" grep -qx 'rm i_demo --yes --json' "$F/second"
    rm "$F/starting"
    : >"$F/second"
    touch "$F/failed"
    run -- true
    check "a create that fails: no run" rc_is 125
    check "a create that fails: its machine is deleted by name" grep -qE '^rm pool-[^ ]+ --yes --json$' "$F/second"
    rm "$F/failed"
    : >"$F/second"
    cp "$CASE/clock" "$CASE/clock.kept"
    touch "$F/refused"
    echo 2 >"$F/busy"
    run -- true
    check "a wait that is refused for long: no run" rc_is 125
    check "a wait that is refused for long: given up after some time" test "$(grep -c '^wait ' "$F/second")" = 31
    check "a delete while the start still runs: asked again until it works" test "$(grep -c '^rm i_demo ' "$F/second")" = 3
    check "a delete that works in the end: no complaint" not_said "cannot delete"
    : >"$F/second"
    echo 1000 >"$F/busy"
    run -- true
    check "a delete that never works: said" said "cannot delete i_demo; server expiry still applies"
    rm "$F/refused" "$F/busy"
    : >"$F/second"
    echo 2 >"$F/crowd"
    (LOG=held- run -- true; exit "$rc") &
    run -- true
    check "two starts at once: the first runs" rc_is 0
    wait $!
    check "two starts at once: the second runs" test "$?" = 0
    check "two starts at once: neither waits until the other machine runs" test ! -e "$F/alone"
    : >"$F/second"
    touch "$F/unclear-once"
    (LOG=held- run -- true; exit "$rc") &
    run -- true
    first=$rc
    wait $!
    check "two starts at once, one unclear: that one does not run, the other does" test "$((first + $?))" = 125
    check "two starts at once, one unclear: the other does not wait for its delete" test ! -e "$F/alone"
    check "two starts at once, one unclear: that one is deleted by name" grep -qE '^rm pool-[^ ]+ --yes --json$' "$F/second"
    rm -f "$F/crowd" "$F/alone"
    mv "$CASE/clock.kept" "$CASE/clock"
    cp "$CASE/second.kept" "$F/second"
    touch "$F/no-copy"
    run -- true
    check "copy to the second service failed" rc_is 125
    check "copy failure: deleted" test "$(grep -c '^rm ' "$F/second")" = 4
    check "neither failure ran a job" test "$(grep -c -- '--background' "$F/second")" = 2
    rm "$F/no-copy"

    mkdir "$CASE/payload"
    tree=$(git -C "$WT" rev-parse 'HEAD^{tree}')
    commit=$(GIT_AUTHOR_NAME=offbox GIT_AUTHOR_EMAIL=offbox@localhost GIT_AUTHOR_DATE='@0 +0000' \
        GIT_COMMITTER_NAME=offbox GIT_COMMITTER_EMAIL=offbox@localhost GIT_COMMITTER_DATE='@0 +0000' \
        git -C "$WT" commit-tree "$tree" -p "$head" -m offbox </dev/null) || exit 1
    printf '%s\n^%s\n' "$commit" "$head" | git -C "$WT" pack-objects --revs --thin --stdout -q >"$CASE/payload/tree.pack" || exit 1
    printf '%s=%s\n' head "$head" base "$head" tree "$tree" commit "$commit" >"$CASE/payload/meta"
    (cd "$WT" && payload -- bash keeper.sh && exit "$rc")
    rc=$?
    check "public pack: the upload caller gets a result" rc_is 0
    check "who used it: an upload check" used_by instabox 0
    check "public pack: Boat framing" jq -e '.stdout == "ok-suite\n" and .exitCode == 0' "$CASE/out"
    check "public pack: service in lease" grep -q "^boat-pool: started instabox-pool-$ticket-" "$CASE/err"
    check "public pack: copy arrived" grep -q 'tree.pack' "$F/received"
    echo changed >>"$CASE/payload/tree.pack"
    (cd "$WT" && payload -- bash keeper.sh && exit "$rc")
    rc=$?
    check "wrong pack: refused" rc_is 125
    check "wrong pack: reason" said "start refused"
    check "wrong pack: it is the first answer" not_said "instabox refused"
    echo dirty >>"$WT/a.txt"
    run -- true
    check "uncommitted tree" said "clean"
    check "no refused call created a machine" test "$(grep -c '^create ' "$F/second")" = 5
    echo alpha >"$WT/a.txt"
    fake '.activeSandboxes = 0'
    touch "$F/new-garbage"
    run -- true
    check "ambiguous Boat start" rc_is 125
    check "ambiguous Boat start: no second service" test "$(grep -c '^create ' "$F/second")" = 5
    rm "$F/new-garbage"
    run -- bash scripts/t/test-red.sh
    check "Boat red stays red" rc_is 7
    check "Boat red: actual service" said "provider=boat machine=bx_fake"
    check "Boat red: no second service" test "$(grep -c '^create ' "$F/second")" = 5
    check "who used it: Boat, a red run" used_by boat 7
    uses_n=$(wc -l <"$uses")
    run -- true
    check "who used it: one line for one run" test "$(wc -l <"$uses")" = $((uses_n + 1))
    mv "$uses" "$uses.kept"
    mkdir "$uses"
    run -- true
    check "who used it: a file that cannot be written changes nothing" rc_is 0
    check "who used it: it is said" said "cannot write who used"
    rmdir "$uses"
    mv "$uses.kept" "$uses"
    rm "$CASE/payload/tree.pack"
    git -C "$REPO_ROOT" log -1 --format=head=%H >"$CASE/payload/meta"
    cp "$REPO_ROOT/scripts/lib/canon-path.sh" "$REPO_ROOT/scripts/lib/test-canon-path.sh" "$CASE/payload/"
    payload -- bash test-canon-path.sh
    check "Boat stub: public canon-path suite" rc_is 0
    check "Boat stub: suite finished" printed "ALL PASS"
    check "Boat stub: provider and machine" said "provider=boat machine=bx_fake"
    check "Boat stub: no second service" test "$(grep -c '^create ' "$F/second")" = 5
    edit_state ".sandboxes[].busy = {pid: $$, since: $T0, until: ($T0 + 5000)}"
    run --max-sandboxes 1 -- true
    check "full pool: second service" rc_is 0
    check "full pool: a single new job" test "$(grep -c -- '--background' "$F/second")" = 4
    touch "$F/fail-push"
    printf '#!/usr/bin/env bash\ncp "%s/capped" "%s/limits.json"\n' "$F" "$F" >"$F/on-new"
    jq '.activeSandboxes = .maxActiveSandboxes' "$F/limits.json" >"$F/capped"
    chmod +x "$F/on-new"
    run -- true
    check "failed Boat transfer: no result" rc_is 125
    check "failed Boat transfer: reached the cap" said "active-cap"
    check "failed Boat transfer: no second service" test "$(grep -c '^create ' "$F/second")" = 6

    rm "$F/on-new" "$F/fail-push"
    echo new >"$WT/a.txt"
    git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qam "eligible upload" || exit 1
    unpublished=$(git -C "$WT" rev-parse HEAD)
    tree=$(git -C "$WT" rev-parse 'HEAD^{tree}')
    commit=$(GIT_AUTHOR_NAME=offbox GIT_AUTHOR_EMAIL=offbox@localhost GIT_AUTHOR_DATE='@0 +0000' \
        GIT_COMMITTER_NAME=offbox GIT_COMMITTER_EMAIL=offbox@localhost GIT_COMMITTER_DATE='@0 +0000' \
        git -C "$WT" commit-tree "$tree" -p "$head" -m offbox </dev/null) || exit 1
    printf '%s\n^%s\n' "$commit" "$head" | git -C "$WT" pack-objects --revs --thin --stdout -q >"$CASE/payload/tree.pack" || exit 1
    printf '%s=%s\n' head "$unpublished" base "$head" tree "$tree" commit "$commit" >"$CASE/payload/meta"
    printf '%s\n' '#!/usr/bin/env bash' 'if [ "$1" = stdin ]; then cat >/dev/null; fi' \
        'if [ "$1" = git ] && [ -f "$HOME/unread" ]; then echo "1:00PM ERR [git] fatal: Invalid revision range" >&2; fi' \
        'if [ "$1" = dir ] && [ -f "${!#}/a.txt" ]; then cat "${!#}/a.txt" >"$HOME/scanned"; [ ! -f "$HOME/hit" ]; fi' >"$CASE/bin/gitleaks"
    fake '.activeSandboxes = 0 | .nextStartDollars = 1'
    (cd "$WT" && payload --pool upload -- bash keeper.sh && exit "$rc")
    rc=$?
    check "unpublished upload: InstaBox when Boat cannot start" rc_is 0
    check "unpublished upload: exact commit" said "commit=$unpublished exit=0"
    check "unpublished upload: shared policy saw the changed file" grep -qx a.txt "$CASE/policy/seen"
    check "unpublished upload: scan sees the new tree" grep -qx new "$CASE/home/scanned"
    for why in barred missing guard internal; do
        case "$why" in
            barred) echo "$ticket" >"$CASE/policy/stay-on-boat" ;;
            missing) rm "$CASE/policy/stay-on-boat" ;;
            guard) echo 98765 >"$CASE/policy/stay-on-boat"; touch "$CASE/policy/deny" ;;
            internal) rm "$CASE/policy/deny"; git -C "$WT" branch INTERNAL-work ;;
        esac
        (cd "$WT" && payload --pool upload -- bash keeper.sh && exit "$rc")
        rc=$?
        check "unpublished upload: $why stays on Boat" rc_is 125
        check "unpublished upload: Boat reports no room for $why" said "next-start-paid"
        case "$why" in
            barred) check "unpublished upload: the rule for $why" said "(rule: listed)" ;;
            missing) check "unpublished upload: the rule for $why" said "(rule: files)" ;;
            guard) check "unpublished upload: the rule for $why" said "(rule: guard)" ;;
        esac
    done
    git -C "$WT" branch -d INTERNAL-work
    rm -r "$CASE/pool/scans"
    touch "$CASE/home/hit"
    (cd "$WT" && payload --pool upload -- bash keeper.sh && exit "$rc")
    rc=$?
    check "unpublished upload: a finding ends the start" rc_is 125
    check "unpublished upload: a finding: reason" said "start refused: gitleaks hit"
    rm "$CASE/home/hit"
    touch "$CASE/home/unread"
    (cd "$WT" && payload --pool upload -- bash keeper.sh && exit "$rc")
    rc=$?
    check "unpublished upload: commits that could not be read end the start" rc_is 125
    check "unpublished upload: commits that could not be read: reason" said "start refused: gitleaks hit or scan failed"
    rm "$CASE/home/unread"
    check "unpublished upload: only one eligible start" test "$(grep -c '^create ' "$F/second")" = 7
    fake '.nextStartDollars = 0'
    jq '.machines = 3' "$F/free" >"$F/usage"
    for why in barred missing full; do
        case "$why" in
            barred) echo "$ticket" >"$CASE/policy/stay-on-boat" ;;
            missing) rm "$CASE/policy/stay-on-boat" ;;
            full) echo 98765 >"$CASE/policy/stay-on-boat" ;;
        esac
        (cd "$WT" && payload --pool upload -- bash test-canon-path.sh && exit "$rc")
        rc=$?
        check "Boat takes the upload when the second service is $why" rc_is 0
        check "Boat supplies the record for $why" said "provider=boat machine=bx_fake"
    done
    check "no further InstaBox starts" test "$(grep -c '^create ' "$F/second")" = 7
    jq --argjson pid "$$" --argjson now "$T0" '.sandboxes[].busy = {pid:$pid,since:$now,until:($now+1)}' \
        "$CASE/pool/upload/pool.json" >"$CASE/busy" && mv "$CASE/busy" "$CASE/pool/upload/pool.json" || exit 1
    (cd "$WT" && payload --pool upload --max-sandboxes 1 --wait-secs 5 -- bash test-canon-path.sh && exit "$rc")
    rc=$?
    check "full second service: waited and ran on Boat" rc_is 0
    check "full second service: queried the capacity" said "instabox refused: no free machine"
    check "full second service: one Boat result" said "provider=boat machine=bx_fake"

    cp "$F/free" "$F/usage"
    : >"$F/second"
    : >"$F/calls.log"
    places
    run --pool none -- true
    check "empty list: refused" rc_is 2
    pool acquire --billed --pool none
    check "empty list: no warm-up" rc_is 2
    places google
    run --pool none -- true
    check "a list without a pool service: refused" rc_is 2
    echo '{"vm":{"places":"boat"}}' >"$CASE/home/.himmel/config.json"
    run --pool none -- true
    check "malformed list: refused" rc_is 2
    check "refused lists: no Boat call" no_calls
    check "refused lists: no InstaBox call" test ! -s "$F/second"

    fake '.nextStartDollars = 0'
    places instabox boat
    (cd "$WT" && payload --pool first -- bash keeper.sh && exit "$rc")
    rc=$?
    check "InstaBox first: it takes the run" said "provider=instabox"
    check "InstaBox first: no Boat call" no_calls
    jq '.machines = 3' "$F/free" >"$F/usage"
    (cd "$WT" && payload --pool first -- bash test-canon-path.sh && exit "$rc")
    rc=$?
    check "InstaBox first and full: the run succeeds" rc_is 0
    check "InstaBox first and full: Boat takes it" said "provider=boat machine=bx_fake"
    used_up='.cost.starts |= (.nextStartUSD = null | .windows[0] |= (.used = 8 | .max = 8 | .freesAt = "2027-01-02T00:00:00Z"))'
    today="instabox refused: the included starts for today are used up; new ones from 2027-01-02 00:00:00 UTC"
    : >"$F/second"
    for why in "$used_up" "${used_up/windows\[0\]/windows[1]}"; do
        jq "$why" "$F/free" >"$F/usage"
        (cd "$WT" && payload --pool first -- bash test-canon-path.sh && exit "$rc")
        rc=$?
        check "starts used up: Boat takes it: $why" said "provider=boat machine=bx_fake"
        check "starts used up: reason" said "$([[ "$why" == *'[1]'* ]] && echo "${today/today/this hour}" || echo "$today")"
        check "starts used up: no word of maxCredit or top-up" not_said "maxCredit"
    done
    check "starts used up: no InstaBox start" test "$(grep -c '^create ' "$F/second")" = 0
    jq "$used_up" "$F/free" >"$F/after"
    echo "too many requests" >"$F/message"
    cp "$F/free" "$F/usage"
    : >"$F/second"
    echo gone >"$F/limited"
    (cd "$WT" && payload --pool first -- bash test-canon-path.sh && exit "$rc")
    rc=$?
    check "the last start went to another: Boat takes it" said "provider=boat machine=bx_fake"
    check "the last start went to another: reason" said "$today"
    check "the last start went to another: nothing is deleted" test "$(grep -c '^rm ' "$F/second")" = 0
    for why in left nameless unreadable; do
        cp "$F/free" "$F/usage"
        : >"$F/second"
        echo "$why" >"$F/limited"
        (cd "$WT" && payload --pool first -- bash test-canon-path.sh && exit "$rc")
        rc=$?
        check "a refused start, the list is $why: no retry" said "no retry"
        check "a refused start, the list is $why: Boat does not run it" not_said "provider=boat"
        check "a refused start, the list is $why: deleted by name" grep -qE '^rm pool-[^ ]+ --yes --json$' "$F/second"
    done
    echo gone >"$F/limited"
    for why in "shows a free start again" "cannot be read" "cannot be read, and the refusal names the day"; do
        cp "$F/free" "$F/usage"
        cp "$F/free" "$F/after"
        [[ "$why" != "cannot be read"* ]] || : >"$F/after"
        reason="instabox refused: its rate limit was reached; it says to try again from 2027-01-02 00:00:00 UTC"
        [[ "$why" != *day ]] || { reason="$today"; echo "starts per day limit reached: all 8 starts" >"$F/message"; }
        (cd "$WT" && payload --pool first -- bash test-canon-path.sh && exit "$rc")
        rc=$?
        check "a refused start, the usage $why: Boat takes it" said "provider=boat machine=bx_fake"
        check "a refused start, the usage $why: reason" said "$reason"
    done
    places instabox
    cp "$F/free" "$F/usage"
    : >"$F/second"
    uses_n=$(wc -l <"$CASE/pool/uses.jsonl")
    (cd "$WT" && payload --pool first -- bash test-canon-path.sh && exit "$rc")
    rc=$?
    check "a refused start and no other service: no run" rc_is 125
    check "a refused start and no other service: InstaBox was asked" test "$(grep -c '^create ' "$F/second")" = 1
    check "who used it: no line for a run that got no machine" test "$(wc -l <"$CASE/pool/uses.jsonl")" = "$uses_n"
    places instabox boat
    rm "$F/limited" "$F/after" "$F/message"
    cp "$F/free" "$F/usage"
    : >"$F/second"
    : >"$F/calls.log"
    rm -r "$CASE/pool/scans"
    touch "$CASE/home/hit"
    (cd "$WT" && payload --pool first -- bash keeper.sh && exit "$rc")
    rc=$?
    check "InstaBox first, a finding: refused" rc_is 125
    check "InstaBox first, a finding: reason" said "start refused: gitleaks hit"
    check "InstaBox first, a finding: no InstaBox machine" test "$(grep -c '^create ' "$F/second")" = 0
    check "InstaBox first, a finding: no Boat call" no_calls
    rm "$CASE/home/hit"
    cp "$CASE/payload/tree.pack" "$CASE/whole.pack"
    echo changed >>"$CASE/payload/tree.pack"
    for why in first only; do
        if [ "$why" = first ]; then places instabox boat; else places instabox; fi
        (cd "$WT" && payload --pool first -- bash keeper.sh && exit "$rc")
        rc=$?
        check "InstaBox $why, wrong pack: refused" rc_is 125
        check "InstaBox $why, wrong pack: reason" said "start refused: gitleaks hit or scan failed"
        check "InstaBox $why, wrong pack: no InstaBox machine" test "$(grep -c '^create ' "$F/second")" = 0
        check "InstaBox $why, wrong pack: no Boat call" no_calls
        check "InstaBox $why, wrong pack: it is the first answer" not_said "instabox refused"
    done
    mv "$CASE/whole.pack" "$CASE/payload/tree.pack"
    places instabox boat
    : >"$F/second"
    : >"$CASE/payload/models.tar"
    (cd "$WT" && payload --pool first -- bash test-canon-path.sh && exit "$rc")
    rc=$?
    check "a Boat-only file in the payload: refused with its reason" said "instabox refused: the payload holds files that stay on Boat"
    check "a Boat-only file in the payload: no InstaBox machine" test "$(grep -c '^create ' "$F/second")" = 0
    check "a Boat-only file in the payload: Boat takes it" said "provider=boat machine=bx_fake"
    rm "$CASE/payload/models.tar"
    mkdir "$CASE/away" && mv "$CASE/payload/meta" "$CASE/payload/tree.pack" "$CASE/away/"
    (cd "$WT" && payload --pool first -- true && exit "$rc")
    rc=$?
    check "a payload that names no commit: Boat takes it" said "provider=boat machine=bx_fake"
    check "a payload that names no commit: InstaBox says nothing" not_said "instabox refused"
    mv "$CASE/away/meta" "$CASE/away/tree.pack" "$CASE/payload/"
    : >"$F/second"
    : >"$F/calls.log"

    places boat
    echo dirty >>"$WT/a.txt"
    run --pool first -- true
    check "a changed worktree on Boat: no commit is named" said "commit=unknown"
    git -C "$WT" checkout -q -- a.txt
    (cd "$WT" && payload --pool first -- bash test-canon-path.sh && exit "$rc")
    rc=$?
    check "a payload of this head on Boat: its commit is named" said "commit=$unpublished exit=0"
    cp "$CASE/payload/tree.pack" "$CASE/tree.kept"
    echo changed >>"$CASE/payload/tree.pack"
    (cd "$WT" && payload --pool first -- bash test-canon-path.sh && exit "$rc")
    rc=$?
    check "a payload whose pack is not the commit it names: refused" rc_is 125
    check "a payload whose pack is not the commit it names: reason" said "start refused"
    cp "$CASE/tree.kept" "$CASE/payload/tree.pack"

    boat_never() {
        jq --arg n "$1" '(.vm.places[] | select(.kind == "boat")).never = [$n]' "$CASE/home/.himmel/config.json" >"$CASE/places.new" &&
            cat "$CASE/places.new" >"$CASE/home/.himmel/config.json"
    }
    places boat
    boat_never unpublished
    : >"$F/calls.log"
    pool acquire --billed --pool first
    check "acquire with never: refused" rc_is 125
    check "acquire with never: reason" said "acquire refused"
    check "acquire with never: no start" calls_are new 0
    run --pool first -- true
    check "Boat never unpublished: worktree refused" rc_is 125
    check "Boat never unpublished: reason" said "unpublished commits off Boat"
    echo scripts/t/test-ok.sh >"$CASE/suites"
    pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites" --pool first
    check "Boat never unpublished: fanout refused" rc_is 125
    (cd "$WT" && payload --pool first -- bash keeper.sh && exit "$rc")
    rc=$?
    check "Boat never unpublished: upload refused" rc_is 125
    check "Boat never unpublished: nothing sent" calls_are push 0
    git -C "$WT" update-ref refs/remotes/origin/seen HEAD
    run --pool first -- true
    check "Boat never unpublished: only an old local note says published: refused" rc_is 125
    cp "$CASE/public" "$CASE/public.kept"
    publish HEAD
    run --pool first -- true
    check "Boat never unpublished: a published head runs" rc_is 0
    for why in assume-unchanged skip-worktree; do
        git -C "$WT" update-index "--$why" a.txt
        echo dirty >>"$WT/a.txt"
        : >"$F/calls.log"
        run --pool first -- true
        check "Boat never unpublished: an edit hidden by $why: refused" rc_is 125
        check "Boat never unpublished: an edit hidden by $why: nothing sent" calls_are push 0
        git -C "$WT" update-index "--no-$why" a.txt
        git -C "$WT" checkout -q -- a.txt
    done
    echo dirty >>"$WT/a.txt"
    run --pool first -- true
    check "Boat never unpublished: a changed worktree does not" rc_is 125
    git -C "$WT" checkout -q -- a.txt
    mv "$CASE/bin/boat" "$CASE/bin/boat.real"
    cat >"$CASE/bin/boat" <<SH
#!/usr/bin/env bash
[ "\$1" != extend ] || [ ! -e "$CASE/during" ] || { bash "$CASE/during"; rm "$CASE/during"; }
[ "\$1" != push ] || ! grep -rqx dirty "\$3" || : >"$CASE/leaked"
exec "$CASE/bin/boat.real" "\$@"
SH
    chmod +x "$CASE/bin/boat"
    cat >"$CASE/bin/tar" <<SH
#!/usr/bin/env bash
if [ -e "$CASE/swap" ] && [ "\$1 \$2" = "-C $WT" ]; then
    echo dirty >>"$WT/a.txt"
    "$real_tar" "\$@"
    rc=\$?
    git -C "$WT" checkout -q -- a.txt
    exit "\$rc"
fi
exec "$real_tar" "\$@"
SH
    chmod +x "$CASE/bin/tar"
    : >"$CASE/swap"
    run --pool swapped -- true
    check "Boat never unpublished: an edit made while the files are read: runs" rc_is 0
    check "Boat never unpublished: an edit made while the files are read: never sent" test ! -e "$CASE/leaked"
    rm "$CASE/swap"
    git -C "$WT" replace "$(git -C "$WT" rev-parse HEAD:a.txt)" "$(echo dirty | git -C "$WT" hash-object -w --stdin)"
    rm -f "$CASE/leaked"
    run --pool replaced -- true
    check "Boat never unpublished: a replaced file: the published head runs" rc_is 0
    check "Boat never unpublished: a replaced file: never sent" test ! -e "$CASE/leaked"
    git -C "$WT" replace -d "$(git -C "$WT" rev-parse HEAD:a.txt)" >/dev/null
    git config -f "$CASE/home/.gitconfig" core.attributesFile "$CASE/attributes"
    git config -f "$CASE/home/.gitconfig" filter.swap.smudge 'echo dirty'
    git config -f "$CASE/home/.gitconfig" filter.swap.clean cat
    echo 'a.txt filter=swap' >"$CASE/attributes"
    rm -f "$CASE/leaked"
    run --pool filtered -- true
    check "Boat never unpublished: a checkout filter: the published head runs" rc_is 0
    check "Boat never unpublished: a checkout filter: its output is never sent" test ! -e "$CASE/leaked"
    rm "$CASE/home/.gitconfig"
    git -C "$WT" remote set-url origin https://git.internal.example/project
    run --pool first -- true
    check "Boat never unpublished: an origin that is not github.com publishes nothing" rc_is 125
    git -C "$WT" remote set-url origin https://github.com/example/project
    cp "$CASE/public" "$CASE/public.rows"
    printf '%s\n' "git -C '$WT' -c user.name=t -c user.email=t@t commit -q --allow-empty -m later && printf '%s\\trefs/heads/seen\\n' \"\$(git -C '$WT' rev-parse HEAD)\" >>'$CASE/public'" >"$CASE/during"
    : >"$F/calls.log"
    run --pool moved -- true
    check "Boat never, published commit while waiting: run refused" rc_is 125
    check "Boat never, published commit while waiting: the change happened" test ! -e "$CASE/during"
    check "Boat never, published commit while waiting: nothing sent" calls_are push 0
    git -C "$WT" update-ref HEAD HEAD~1
    git clone -q "$WT" "$CASE/ahead" && git -C "$CASE/ahead" -c user.name=t -c user.email=t@localhost commit -q --allow-empty -m ahead || exit 1
    printf '%s\trefs/heads/seen\n' "$(git -C "$CASE/ahead" rev-parse HEAD)" >"$CASE/public"
    run --pool first -- true
    check "Boat never unpublished: a head under a public tip not yet fetched runs" rc_is 0
    rm -rf "$CASE/ahead"
    cp "$CASE/public.rows" "$CASE/public"
    git -C "$WT" remote set-url origin https://someone@github.com/example/project
    run --pool first -- true
    check "Boat never unpublished: an origin with a login in it publishes nothing" rc_is 125
    git -C "$WT" remote set-url origin https://github.com/example/project
    pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites" --pool first
    check "Boat never unpublished: fanout runs a published head" rc_is 0
    places boat
    echo "git -C '$WT' -c user.name=t -c user.email=t@t commit -q --allow-empty -m later" >"$CASE/during"
    run --pool first -- true
    check "a commit made while Boat was being prepared: no commit is named" said "commit=unknown"
    git -C "$WT" update-ref HEAD HEAD~1
    boat_never unpublished
    echo "echo dirty >>'$WT/a.txt'" >"$CASE/during"
    : >"$F/calls.log"
    run --pool first -- true
    check "Boat never, changed while waiting: run refused" rc_is 125
    check "Boat never, changed while waiting: the change happened" test ! -e "$CASE/during"
    check "Boat never, changed while waiting: run sends nothing" calls_are push 0
    git -C "$WT" checkout -q -- a.txt
    echo "echo dirty >>'$WT/a.txt'" >"$CASE/during"
    : >"$F/calls.log"
    pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites" --pool first
    check "Boat never, changed while waiting: fanout refused" rc_is 125
    check "Boat never, changed while waiting: fanout sends nothing" calls_are push 0
    git -C "$WT" checkout -q -- a.txt
    echo "git -C '$WT' -c user.name=t -c user.email=t@t commit -q --allow-empty -m later" >"$CASE/during"
    : >"$F/calls.log"
    (cd "$WT" && payload --pool first -- bash keeper.sh && exit "$rc")
    rc=$?
    check "Boat never, committed while waiting: upload refused" rc_is 125
    check "Boat never, committed while waiting: upload sends nothing" calls_are push 0
    git -C "$WT" update-ref HEAD HEAD~1
    git -C "$WT" update-ref -d refs/remotes/origin/seen
    cp "$CASE/public.kept" "$CASE/public"
    boat_never internal
    git -C "$WT" branch internal-api
    run --pool first -- true
    check "Boat never internal: the plain word is no marker" rc_is 0
    git -C "$WT" branch -qD internal-api
    cp "$CASE/payload/meta" "$CASE/meta.kept"
    printf 'head=%040d\n' 0 >"$CASE/payload/meta"
    (cd "$WT" && payload --pool first -- bash keeper.sh && exit "$rc")
    rc=$?
    check "Boat never internal: a payload of another head: refused" rc_is 125
    cp "$CASE/meta.kept" "$CASE/payload/meta"
    git -C "$WT" branch INTERNAL-boat
    run --pool first -- true
    check "Boat never internal: refused" said "internal changes off Boat"
    git -C "$WT" branch -qD INTERNAL-boat
    places boat instabox
    boat_never unpublished
    (cd "$WT" && payload --pool first -- bash keeper.sh && exit "$rc")
    rc=$?
    check "Boat forbidden: InstaBox takes the run" said "provider=instabox"

    places boat
    : >"$F/second"
    fake '.nextStartDollars = 1'
    (cd "$WT" && payload --pool alone -- bash keeper.sh && exit "$rc")
    rc=$?
    check "Boat alone: unchanged capacity refusal" rc_is 125
    check "Boat alone: InstaBox is not asked" test ! -s "$F/second"

    rm "$CASE/state/config.json" "$CASE/bin/boat" "$CASE/home/.himmel/config.json"
    : >"$F/calls.log"
    run -- true
    check "nothing set: no rental" rc_is 2

    places instabox
    (cd "$WT" && payload --pool alone -- bash keeper.sh && exit "$rc")
    rc=$?
    check "InstaBox alone: no Boat setup needed" rc_is 0
    check "InstaBox alone: actual service" said "provider=instabox"
    pool acquire --billed --pool alone
    check "InstaBox alone: no warm-up" rc_is 2

    cp "$F/second" "$CASE/second.mac"
    mac_starts() { grep -c '^create --name .*--per-minute' "$F/second"; }
    echo 'flags: --per-minute' >"$F/help"
    run --mac -- true
    check "a Mac without its settings: refused" rc_is 125
    check "a Mac without its settings: the settings are named" said "without snapshot and minutesPerDay in vm.rentedMac"
    rent_macs() { jq '.vm.rentedMac = {snapshot: "my-mac", minutesPerDay: 30}' "$CASE/home/.himmel/config.json" >"$CASE/mac.json" && cp "$CASE/mac.json" "$CASE/home/.himmel/config.json"; }
    rent_macs
    echo 'flags: --snapshot' >"$F/help"
    run --mac -- true
    check "a Mac, an older instabox program: refused" rc_is 125
    check "a Mac, an older instabox program: what to do" said "run: instabox update"
    check "a Mac refused: nothing was started" test "$(mac_starts)" = 0
    echo 'flags: --per-minute' >"$F/help"
    run -- true
    pool run --billed --worktree "$WT" -- true
    check "the same call on Linux: answered from its green run" said "already green"
    pool run --billed --mac --worktree "$WT" -- true
    check "a Mac: a green run on Linux does not answer for it" not_said "already green"
    check "a Mac: the run succeeds" rc_is 0
    check "a Mac: from its own image, by the minute, with a fixed end" grep -qE '^create --name pool-[^ ]+ --org demo --snapshot my-mac --per-minute --max-run-minutes 13 --delete-after 18m ' "$F/second"
    check "a Mac: the work folder is in the home folder it names" grep -q -- '--cwd /mac-home/pool-' "$F/second"
    check "a Mac: deleted" test "$(tail -n 1 "$F/second" | cut -d ' ' -f 1)" = rm
    echo 3 >"$F/exit"
    run --mac -- true
    check "a Mac: the exit code of the test comes back" rc_is 3
    rm "$F/exit"
    run --mac --timeout 1741 -- true
    check "a Mac: more minutes than are left: refused" rc_is 125
    check "a Mac: more minutes than are left: the numbers" said "0 of 30 Mac minutes are used in the last 24 hours, and this run may take 33"
    now=$(tail -n 1 "$CASE/pool/mac-starts.jsonl" | jq .at)
    jq -cn --argjson at "$now" '{machine: "never-ended", $at, most: 18}' >>"$CASE/pool/mac-starts.jsonl"
    run --mac -- true
    check "a Mac whose end is not known counts with all its minutes" said "18 of 30 Mac minutes"
    check "a Mac: two started in all" test "$(mac_starts)" = 2
    jq -cn --argjson at "$((now - 86401))" '{machine: "never-ended", $at, most: 18}' >"$CASE/pool/mac-starts.jsonl"
    run --mac -- true
    check "a Mac of the day before does not count" rc_is 0
    touch "$F/kept"
    run --mac -- true
    rm "$F/kept"
    check "a Mac that could not be deleted: the run succeeds" rc_is 0
    run --mac --timeout 1020 -- true
    check "a Mac that could not be deleted counts with all its minutes" said "13 of 30 Mac minutes are used in the last 24 hours, and this run may take 20"
    cp "$CASE/clock" "$CASE/clock.kept"
    echo $(($(grep -c '^wait ' "$F/second") + 60)) >"$F/late"
    run --mac -- true
    check "a Mac that takes a minute to start: the run succeeds" rc_is 0
    rm "$F/late"
    cp "$CASE/clock.kept" "$CASE/clock"
    : >"$CASE/pool/mac-starts.jsonl"
    touch "$F/none-free"
    run --mac -- true
    rm "$F/none-free"
    check "no Mac is free: refused" said "instabox refused: no Mac is free there now"
    touch "$F/unclear" "$F/kept"
    run --mac -- true
    rm "$F/unclear"
    check "a Mac with an unclear start: no run" rc_is 125
    run --mac --timeout 1020 -- true
    check "a Mac with an unclear start counts with all its minutes, one that was not free with none" said "13 of 30 Mac minutes"
    : >"$CASE/pool/mac-starts.jsonl"
    cp "$F/second" "$CASE/second.one"
    : >"$F/second"
    echo 2 >"$F/both"
    (LOG=held- run --mac --timeout 1020 -- true; exit "$rc") &
    run --mac --timeout 1020 -- true
    wait $!
    check "two Macs at the same moment, minutes for one: one is rented" test "$(mac_starts)" = 1
    rm "$F/both" "$F/kept"
    cp "$CASE/second.one" "$F/second"
    places boat
    rent_macs
    run --mac -- true
    check "a Mac, InstaBox not listed: refused" said "no Mac is rented: vm.places does not name InstaBox"
    places instabox
    cp "$CASE/second.mac" "$F/second"
    rm -f "$F/received"
    run --pool alone -- true
    check "InstaBox alone: an unpublished worktree head runs" said "commit=$unpublished exit=0"
    arrived() {
        rm -rf "$CASE/sent"
        sed "s|/data/home/pool-[a-z0-9-]*|$CASE/sent|g" "$F/copy" >"$CASE/copy.sh"
        GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.file://$WT.insteadOf" GIT_CONFIG_VALUE_0=https://github.com/example/project \
            sh "$CASE/copy.sh" <"$F/received.pack" >/dev/null 2>&1 &&
            [ "$(git -C "$CASE/sent" rev-parse "HEAD^{tree}")" = "$(git -C "$WT" rev-parse "HEAD^{tree}")" ]
    }
    not_sent() { ! git -C "$CASE/sent" cat-file -e "$1" 2>/dev/null; }
    check "InstaBox alone: its committed tree was sent" arrived
    copy_origin "sent commit" "$CASE/sent"
    check "InstaBox alone: the public commit under it comes from GitHub" test "$(git -C "$CASE/sent" rev-parse HEAD^)" = "$(git -C "$WT" merge-base "$head" HEAD)"
    check "InstaBox alone: only the change was sent, not the whole tree" test ! -e "$F/received"
    check "InstaBox alone: no commit of its own was sent" not_sent "$unpublished"
    other_tree() {
        rm -rf "$CASE/sent"
        sed "s/--detach [0-9a-f]*/--detach $head/" "$CASE/copy.sh" >"$CASE/other.sh"
        ! GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.file://$WT.insteadOf" GIT_CONFIG_VALUE_0=https://github.com/example/project \
            sh "$CASE/other.sh" <"$F/received.pack" >/dev/null 2>&1 && [ "$(git -C "$CASE/sent" rev-parse HEAD)" = "$head" ]
    }
    check "InstaBox alone: another tree than the scanned one ends the copy" other_tree
    no_github() {
        rm -rf "$CASE/sent"
        [ "$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.file://$CASE/nowhere.insteadOf" GIT_CONFIG_VALUE_0=https://github.com/example/project \
            sh "$CASE/copy.sh" <"$F/received.pack" 2>/dev/null)" = no-github ]
    }
    check "InstaBox alone: a machine that gets nothing from GitHub says so" no_github
    check "InstaBox alone: two starts" test "$(grep -c '^create ' "$F/second")" = 2
    touch "$F/no-github"
    run --pool alone -- true
    check "InstaBox alone, GitHub does not answer: no result" rc_is 125
    check "InstaBox alone, GitHub does not answer: the cause is named" said "could not get the public commit $head from GitHub"
    check "InstaBox alone, GitHub does not answer: the job never started" test "$(grep -c -- --background "$F/second")" = 2
    rm "$F/no-github"
    git -C "$WT" update-ref refs/remotes/origin/main HEAD
    : >"$CASE/policy/seen"
    run --pool alone -- true
    check "a moved local main hides nothing from the shared policy" grep -qx a.txt "$CASE/policy/seen"
    git -C "$WT" update-ref refs/remotes/origin/main "$head"
    GIT_INDEX_FILE="$CASE/other.index" git -C "$WT" read-tree "$head" || exit 1
    cp "$CASE/other.index" "$CASE/other.kept"
    EXTRA_ENV="GIT_INDEX_FILE=$CASE/other.index"
    (cd "$WT" && payload --pool alone -- bash keeper.sh && exit "$rc")
    rc=$?
    EXTRA_ENV=""
    check "a caller's index file: the upload runs" said "provider=instabox"
    check "a caller's index file is left alone" cmp -s "$CASE/other.index" "$CASE/other.kept"

    git -C "$WT" checkout -q --detach
    run --pool alone -- true
    check "no branch name: the ticket of a branch that holds the commit" said "provider=instabox machine=pool-$ticket-"
    (cd "$WT" && payload --pool alone -- true && exit "$rc")
    rc=$?
    check "no branch name, a payload: InstaBox refuses" said "a payload needs a branch"
    echo "$ticket" >"$CASE/home/.himmel/state/never-boat"
    run --pool alone -- true
    check "no branch name, barred ticket: refused" said "instabox refused: barred ticket"
    echo 98765 >"$CASE/home/.himmel/state/never-boat"
    git -C "$WT" branch INTERNAL-detached
    run --pool alone -- true
    check "no branch name, held by an INTERNAL branch: refused" said "internal change"
    git -C "$WT" branch -d INTERNAL-detached
    git -C "$WT" -c user.name=t -c user.email=t@localhost commit -q --allow-empty -m "fix: himmel-$later later"
    run --pool alone -- true
    check "no branch name: the ticket of its commits" said "provider=instabox machine=pool-$later-"
    echo "$later" >"$CASE/home/.himmel/state/never-boat"
    run --pool alone -- true
    check "no branch name, a commit on a barred ticket: refused" said "instabox refused: barred ticket"
    echo 98765 >"$CASE/home/.himmel/state/never-boat"
    git -C "$WT" checkout -q --detach "$unpublished"
    git -C "$WT" -c user.name=t -c user.email=t@localhost commit -q --allow-empty -m plain
    run --pool alone -- true
    check "no branch name and no ticket: refused" rc_is 125
    check "no branch name and no ticket: reason" said "unknown ticket"
    git -C "$WT" branch plain-held
    git -C "$WT" worktree add -q "$CASE/himmel-$ticket-folder" plain-held
    run --pool alone -- true
    check "a folder name that holds a ticket number supplies no ticket" said "unknown ticket"
    git -C "$WT" checkout -q "feat/himmel-$ticket-test"
    git config -f "$CASE/home/.gitconfig" core.attributesFile "$CASE/attributes"
    git config -f "$CASE/home/.gitconfig" filter.swap.smudge 'echo dirty'
    git config -f "$CASE/home/.gitconfig" filter.swap.clean cat
    rm -rf "$CASE/home/scanned" "$CASE/pool/scans"
    run --pool alone -- true
    check "InstaBox, a checkout filter: the run succeeds" rc_is 0
    check "InstaBox, a checkout filter: the scan reads the commit" grep -qx new "$CASE/home/scanned"
    rm "$CASE/home/.gitconfig"
    touch "$F/big"
    run --pool alone -- true
    check "output past the limit: said" said "output cut"
    (cd "$WT" && payload --pool alone -- bash keeper.sh && exit "$rc")
    rc=$?
    check "output past the limit: the upload record says so" jq -e '.stdoutTruncated == true' "$CASE/out"
    rm "$F/big"
    : >"$F/second"
    run --pool alone -- true
    run --pool alone -- true
    jq '.never = ["unpublished"]' "$CASE/entry" >"$CASE/entry.new" && mv "$CASE/entry.new" "$CASE/entry" || exit 1
    places instabox
    run --pool alone -- true
    check "never unpublished: refused" rc_is 125
    check "never unpublished: reason" said "unpublished commits off InstaBox"
    check "never unpublished: no further start" test "$(grep -c '^create ' "$F/second")" = 2
    jq 'del(.never)' "$CASE/entry" >"$CASE/entry.new" && mv "$CASE/entry.new" "$CASE/entry" || exit 1
    places instabox
    jq '.machines = 3' "$F/free" >"$F/usage"
    run --pool alone -- true
    check "InstaBox alone and full: refused" rc_is 125
    check "InstaBox alone and full: reason" said "no free machine"
    check "InstaBox alone: Boat never called" no_calls
    cp "$F/free" "$F/usage"
    git -C "$WT" update-ref refs/remotes/origin/old HEAD
    jq '.never = ["unpublished"]' "$CASE/entry" >"$CASE/entry.new" && mv "$CASE/entry.new" "$CASE/entry" || exit 1
    places instabox
    run --pool alone -- true
    check "an old local note is no publication: refused" said "unpublished commits off InstaBox"
    cp "$CASE/public" "$CASE/public.kept"
    publish HEAD
    git -C "$WT" -c user.name=t -c user.email=t@localhost commit -q --allow-empty -m later
    publish HEAD
    git -C "$WT" update-ref refs/heads/INTERNAL-later HEAD
    git -C "$WT" update-ref HEAD HEAD~1
    run --pool alone -- true
    check "a published head on an INTERNAL branch: refused" said "internal change"
    git -C "$WT" branch -qD INTERNAL-later
    jq 'del(.never)' "$CASE/entry" >"$CASE/entry.new" && mv "$CASE/entry.new" "$CASE/entry" || exit 1
    places instabox
    cp "$CASE/public.kept" "$CASE/public"
    git -C "$WT" update-ref -d refs/remotes/origin/old
    git -C "$WT" -c user.name=t -c user.email=t@localhost commit -q --allow-empty -m "refactor internal API, see docs/internals/x.md"
    run --pool alone -- true
    check "the plain word and the docs folder are no marker" rc_is 0
    git -C "$WT" update-ref HEAD HEAD~1
    places instabox boat
    run --pool alone -- true
    check "InstaBox first: no Boat setup needed" rc_is 0
    check "InstaBox first: no Boat setup: actual service" said "provider=instabox"
    places instabox
    echo 124 >"$F/exit"
    run --pool alone -- true
    check "a job's own 124 is its exit code" rc_is 124
    check "a job's own 124 keeps its output" printed ok-suite
    rm "$F/exit"
    : >"$F/second"
    touch "$F/signal"
    run --pool alone -- true
    check "stopped during the start: the signal's code" rc_is 143
    check "stopped during the start: the machine is deleted by name" grep -qE '^rm pool-123-[0-9a-f]{20} --yes --json$' "$F/second"
    rm "$F/signal"
    echo 124 >"$F/exit"

    printf '%s\n' '#!/usr/bin/env bash' 'if [ "$1" = stdin ]; then cat >/dev/null; exit 0; fi' \
        'case "${!#}" in .|*/scan.git) ;; *) exit 0 ;; esac' \
        '[ "$1" = "$(cat "$HOME/finding" 2>/dev/null)" ] || exit 0' \
        '[ -f "${!#}/.gitleaksignore" ]' >"$CASE/bin/gitleaks"
    rm "$F/exit"
    echo a.txt:planted:1 >"$WT/.gitleaksignore"
    git -C "$WT" add .gitleaksignore && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qm ignore || exit 1
    run --pool alone -- true
    check "branch ignore file, no finding: sent" rc_is 0
    check "branch ignore file, no finding: the tree arrives whole" arrived
    check "branch ignore file, no finding: with the ignore file" git -C "$CASE/sent" cat-file -e HEAD:.gitleaksignore
    rm -r "$CASE/pool/scans"
    echo dir >"$CASE/home/finding"
    run --pool alone -- true
    check "branch ignore file, finding in the tree: refused" rc_is 125
    check "branch ignore file, finding in the tree: reason" said "gitleaks hit"
    echo git >"$CASE/home/finding"
    tree=$(git -C "$WT" rev-parse 'HEAD^{tree}')
    commit=$(GIT_AUTHOR_NAME=offbox GIT_AUTHOR_EMAIL=offbox@localhost GIT_AUTHOR_DATE='@0 +0000' \
        GIT_COMMITTER_NAME=offbox GIT_COMMITTER_EMAIL=offbox@localhost GIT_COMMITTER_DATE='@0 +0000' \
        git -C "$WT" commit-tree "$tree" -p "$head" -m offbox </dev/null) || exit 1
    printf '%s\n^%s\n' "$commit" "$head" | git -C "$WT" pack-objects --revs --thin --stdout -q >"$CASE/payload/tree.pack" || exit 1
    printf '%s=%s\n' head "$(git -C "$WT" rev-parse HEAD)" base "$head" tree "$tree" commit "$commit" >"$CASE/payload/meta"
    (cd "$WT" && payload --pool alone -- bash keeper.sh && exit "$rc")
    rc=$?
    check "branch ignore file, finding in the history: refused" rc_is 125
    check "branch ignore file, finding in the history: reason" said "gitleaks hit"
    rm "$CASE/home/finding"
    scans_once
    git -C "$WT" checkout -qf -B "feat/himmel-$ticket-word" "$head" && git -C "$WT" clean -qfd || exit 1
    echo 98765 >"$CASE/policy/stay-on-boat"
    rm -f "$CASE/policy/deny" "$CASE/home/hit"
    cp "$F/free" "$F/usage"
    places instabox
    mkdir -p "$WT/scripts/hooks" && echo probe >"$WT/scripts/hooks/probe.sh"
    git -C "$WT" add -A && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qm probe || exit 1
    for why in "" gap open; do
        EXTRA_ENV="GUARD_CHANGE=$why" run --pool word -- true
        check "unpublished guard file, word '$why': refused" rc_is 125
        check "unpublished guard file, word '$why': reason" said "unpublished change to guard or trust files"
    done
    : >"$F/second"
    pool lint-machine --billed --worktree "$WT"
    check "unpublished guard file: no machine for ShellCheck" test "$rc:$(cat "$F/second")" = 125:
    git -C "$WT" reset -q --hard "$head"
    echo probe >"$WT/probe.txt"
    git -C "$WT" add -A && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qm probe || exit 1
    EXTRA_ENV="GUARD_CHANGE=open" run --pool word -- true
    check "an ordinary unpublished change still runs there" said "provider=instabox"
    check "the caller's word reaches the policy" grep -qx open "$CASE/policy/word"
    : >"$F/second"
    pool lint-machine --billed --worktree "$WT"
    check "a machine for ShellCheck: started and named, with the commit that may go there" test "$rc:$(cat "$CASE/out")" = "0:i_demo $(git -C "$WT" rev-parse HEAD)"
    check "a machine for ShellCheck: it ends by itself" grep -qE '^create .*--delete-after 12m .*--no-vault --secrets none' "$F/second"
    check "a machine for ShellCheck: it is left running" test "$(grep -c '^rm ' "$F/second")" = 0
    echo i_demo >"$F/there"
    : >"$F/second"
    pool lint-machine --billed --worktree "$WT"
    check "the next one for ShellCheck: the same machine, and no start" test "$rc:$(cat "$CASE/out"):$(grep -c '^create ' "$F/second")" = "0:i_demo $(git -C "$WT" rev-parse HEAD):0"
    rm "$F/there"
    : >"$F/starting"
    : >"$F/second"
    pool lint-machine --billed --worktree "$WT"
    check "a machine for ShellCheck that does not come up: refused and deleted" test "$rc:$(grep -c '^rm shellcheck-' "$F/second")" = 125:1
    rm "$F/starting"
    touch "$F/unclear"
    : >"$F/second"
    pool lint-machine --billed --worktree "$WT"
    check "a machine for ShellCheck with an unclear start: refused and deleted" test "$rc:$(grep -c '^rm shellcheck-' "$F/second")" = 125:1
    rm "$F/unclear"
    git -C "$WT" reset -q --hard "$head"
    mkdir -p "$WT/scripts/ci" && echo '^listed/' >"$WT/scripts/ci/ci-trust-paths.txt"
    git -C "$WT" add -A && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qm list || exit 1
    : >"$CASE/public"
    publish HEAD
    printf '%s\tHEAD\n' "$(git -C "$WT" rev-parse HEAD)" >>"$CASE/public"
    mkdir "$WT/listed" && echo probe >"$WT/listed/probe.txt"
    git -C "$WT" add -A && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qm probe || exit 1
    run --pool word -- true
    check "unpublished file of the trust list: refused" said "unpublished change to guard or trust files"
    for why in scripts/himmel/phase-entry.sh core/internal/guards/check.go .codex/run-hook.sh .gitleaks.toml lib/boat-fence.sh; do
        git -C "$WT" reset -q --hard "$head"
        mkdir -p "$(dirname "$WT/$why")" && echo probe >>"$WT/$why"
        git -C "$WT" add -f "$why" && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qm probe || exit 1
        run --pool word -- true
        check "unpublished $why: refused" said "unpublished change to guard or trust files"
    done
    git -C "$WT" reset -q --hard "$head"
    cp "$HERE/fixtures/fake-boat-cli.sh" "$CASE/bin/boat" && chmod +x "$CASE/bin/boat" || exit 1
    jq -cn --arg a "$ACCT" '{account_id: $a, plan: "trial"}' >"$CASE/state/config.json"
    secret='{"items":[{"name":"OPENROUTER_TEST_API_KEY","delivery":"proxy","hosts":["openrouter.ai"]}]}'
    echo "$secret" >"$F/secrets"
    places boat instabox
    fake '.nextStartDollars = 0 | .activeSandboxes = 0'
    : >"$F/second"
    : >"$F/calls.log"
    run --model-key --pool key -- true
    check "model key: the run succeeds" rc_is 0
    check "model key: InstaBox takes the run although Boat comes first and is free" said "provider=instabox"
    check "model key: the machine gets that secret alone" grep -qE '^create .*--no-vault --secrets OPENROUTER_TEST_API_KEY ' "$F/second"
    check "model key: Boat is never called" no_calls
    pool run --billed --model-key --pool key --worktree "$WT" -- true
    check "model key: a live model is asked again, no old green run answers" not_said "already green"
    check "model key again: the run succeeds" rc_is 0
    for bad in '.items = []' '.items += .items' '.items[0].delivery = "env"' '.items[0].hosts = ["openrouter.ai","example.com"]'; do
        jq "$bad" <<<"$secret" >"$F/secrets"
        : >"$F/second"
        run --model-key --pool key -- true
        check "model key, $bad: refused" rc_is 125
        check "model key, $bad: the reason" said "not a proxy secret limited to openrouter.ai"
        check "model key, $bad: no machine" test "$(grep -c '^create ' "$F/second")" = 0
    done
    echo "$secret" >"$F/secrets"
    places boat
    run --model-key --pool key -- true
    check "model key without InstaBox: the reason" said "a model key run needs InstaBox in vm.places"
    check "model key without InstaBox: nothing rented" rc_is 125
    pool drain --model-key --pool key
    check "model key with another verb: refused" rc_is 2
    places instabox boat
    fake '.nextStartDollars = 0 | .activeSandboxes = 0'
    : >"$F/second"
    run --pool only --boat-only -- true
    check "boat only: Boat takes it" said "provider=boat"
    check "boat only: the second service is not asked" test ! -s "$F/second"
    fake '.nextStartDollars = 1'
    run --pool only-none --boat-only -- true
    check "boat only, no start: no result" rc_is 125
    check "boat only, no start: said" said "admission refused: next-start-paid"
    check "boat only, no start: the second service is not asked" test ! -s "$F/second"
    places instabox
    run --pool only-none --boat-only -- true
    check "boat only, Boat left out of the list: refused" said "vm.places leaves Boat out"
}

one_answer() {
    local why base tree commit list packed
    refused_early() {
        check "one answer: $1: refused" rc_is 125
        check "one answer: $1: reason" said "start refused: gitleaks hit or scan failed"
        check "one answer: $1: no machine" not_called "new|push"
    }
    for why in committed changed untracked linked word; do
        new_case "answer-$why"
        case "$why" in
            committed) echo planted-finding >"$WT/b.txt" && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qam planted ;;
            changed) echo planted-finding >>"$WT/b.txt" ;;
            untracked) echo planted-finding >"$WT/new.txt" ;;
            linked) mkdir "$WT/planted-finding" && echo ok >"$WT/planted-finding/file" && ln -s planted-finding/file "$WT/link" ;;
        esac
        if [ "$why" = word ]; then run -- echo planted-finding; else run -- true; fi
        refused_early "$why"
    done
    new_case answer-fanout
    echo planted-finding >"$WT/new.txt"
    echo scripts/t/test-ok.sh >"$CASE/suites"
    pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites"
    refused_early "fanout"
    new_case answer-fanout-word
    echo 'exit 0' >"$WT/scripts/t/planted-finding.sh"
    git -C "$WT" add -A && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qm named || exit 1
    echo scripts/t/planted-finding.sh >"$CASE/suites"
    pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites"
    refused_early "a suite's name"
    new_case answer-fanout-late
    for why in 1 2 3; do echo 'exit 0' >"$WT/scripts/t/s$why.sh"; echo "scripts/t/s$why.sh"; done >"$CASE/suites"
    printf '%s\n' '#!/usr/bin/env bash' "echo planted-finding >'$WT/late.txt'" >"$F/on-new" && chmod +x "$F/on-new"
    pool fanout --billed --worktree "$WT" --suites-file "$CASE/suites"
    check "one answer: fanout, a late finding: refused" rc_is 125
    check "one answer: fanout, a late finding: one line" test "$(grep -c 'start refused' "$CASE/err")" = 1
    check "one answer: fanout, a late finding: nothing sent" not_pushed 'late[.]txt'
    check "one answer: fanout, a late finding: no suite passes" test "$(grep -c '^\[PASS\]' "$CASE/out")" = 0
    payload_case answer-payload
    echo planted-finding >"$CASE/payload/two.txt"
    payload -- true
    refused_early "payload"
    asked() { (cd "$WT" && pool scan --payload "$CASE/payload" "$@" && exit "$rc"); rc=$?; }
    asked -- true
    refused_early "scan, a finding in the folder"
    echo fine >"$CASE/payload/two.txt"
    asked -- true
    check "one answer: scan, nothing to object to" rc_is 0
    check "one answer: scan, nothing to object to: no machine" not_called "new|push"
    asked -- echo planted-finding
    refused_early "scan, a finding in the words"
    base=$(git -C "$WT" rev-parse HEAD)
    echo more >>"$WT/b.txt" && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qam more || exit 1
    commit=$(git -C "$WT" rev-parse HEAD)
    printf '%s\n' '#!/usr/bin/env bash' '[ "$1" != git ] || { echo "$*" >"$HOME/range"; [ ! -e "$HOME/finding" ]; }' >"$CASE/bin/gitleaks" && chmod +x "$CASE/bin/gitleaks"
    PATH="$CASE/bin:$PATH" asked --commits "$base..$commit" -- true
    check "one answer: scan, clean commits" rc_is 0
    check "one answer: scan reads the named commits" grep -q -- "--log-opts=$base..$commit " "$CASE/home/range"
    touch "$CASE/home/finding"
    PATH="$CASE/bin:$PATH" asked --commits "$base..$commit" -- true
    refused_early "scan, a finding in the commits"
    rm "$CASE/home/finding"
    printf 'planted-finding\0' >"$WT/c.bin" && git -C "$WT" add c.bin && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qm binary &&
        git -C "$WT" rm -q c.bin && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qm back || exit 1
    printf '%s\n' '#!/usr/bin/env bash' '[ "$1" != dir ] || ! grep -rq planted-finding .' >"$CASE/bin/gitleaks"
    PATH="$CASE/bin:$PATH" asked --commits "$base..$commit" -- true
    check "one answer: scan, commits without the binary file" rc_is 0
    PATH="$CASE/bin:$PATH" asked --commits "$commit..$(git -C "$WT" rev-parse HEAD)" -- true
    refused_early "scan, a finding in a binary file that a later commit takes back"
    printf '%s\n' '#!/usr/bin/env bash' '[ "$1" != stdin ] || ! grep -q planted-finding' >"$CASE/bin/gitleaks"
    PATH="$CASE/bin:$PATH" asked --commits "$base..$commit" -- true
    check "one answer: scan, commits with clean texts" rc_is 0
    git -C "$WT" -c user.name=t -c user.email=t@localhost commit -q --allow-empty -m planted-finding || exit 1
    PATH="$CASE/bin:$PATH" asked --commits "$commit..$(git -C "$WT" rev-parse HEAD)" -- true
    refused_early "scan, a finding in a commit message"
    (cd "$WT" && pool run --billed --payload "$CASE/payload" --commits "$base..$commit" -- true && exit "$rc")
    rc=$?
    check "one answer: only scan takes commits" rc_is 2
    payload_case answer-archive
    mkdir "$CASE/packed" && echo planted-finding >"$CASE/packed/in.txt" && tar -C "$CASE/packed" -cf "$CASE/payload/files.tar" in.txt
    printf '%s\n' '#!/usr/bin/env bash' '[ "$1" != dir ] || ! grep -q planted-finding in.txt' >"$CASE/bin/gitleaks" && chmod +x "$CASE/bin/gitleaks"
    PATH="$CASE/bin:$PATH" payload -- true
    refused_early "archive"
    new_case answer-committed-archive
    mkdir "$CASE/packed" && echo planted-finding >"$CASE/packed/in.txt" && tar -C "$CASE/packed" -cf "$WT/files.tar" in.txt
    git -C "$WT" add files.tar && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qm archive || exit 1
    printf '%s\n' '#!/usr/bin/env bash' '[[ "$1" != dir || " $* " != *" --max-archive-depth "* || ! -f files.tar ]] || ! tar -xOf files.tar | grep -q planted-finding' >"$CASE/bin/gitleaks" && chmod +x "$CASE/bin/gitleaks"
    PATH="$CASE/bin:$PATH" run -- true
    refused_early "a committed archive"
    payload_case answer-ignore-names
    echo planted-finding >"$CASE/payload/.ignorelist" && : >"$CASE/payload/.gitleaksignore"
    payload -- true
    refused_early "a file beside an ignore list"
    for why in same other copied extra tail link; do
        payload_case "answer-pack-$why"
        base=$(git -C "$WT" rev-parse HEAD)
        [ "$why" != copied ] || { mkdir "$WT/new" && cp "$WT/a.txt" "$WT/new/copy.txt" && git -C "$WT" add new; } || exit 1
        [ "$why" != link ] || { mkdir "$WT/sub" && link=$(git -C "$WT" -c user.name=t -c user.email=t@localhost commit-tree 'HEAD^{tree}' -m strange </dev/null) &&
            git -C "$WT" update-index --add --cacheinfo "160000,$link,sub"; } || exit 1
        seq 2000 >"$WT/b.txt" && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qam numbers || exit 1
        tree=$(git -C "$WT" rev-parse 'HEAD^{tree}')
        commit=$(GIT_AUTHOR_NAME=offbox GIT_AUTHOR_EMAIL=offbox@localhost GIT_AUTHOR_DATE='@0 +0000' \
            GIT_COMMITTER_NAME=offbox GIT_COMMITTER_EMAIL=offbox@localhost GIT_COMMITTER_DATE='@0 +0000' \
            git -C "$WT" commit-tree "$tree" -p "$base" -m offbox </dev/null) || exit 1
        printf '%s=%s\n' head "$(git -C "$WT" rev-parse HEAD)" base "$base" tree "$tree" commit "$commit" >"$CASE/payload/meta"
        list=$(git -C "$WT" rev-list --objects "$commit" "^$base")
        [ "$why" != link ] || list+=$'\n'$link
        [ "$why" != extra ] || list+=$'\n'$(echo extra | git -C "$WT" hash-object -w --stdin)
        packed=(-c pack.compression=9); [ "$why" = same ] || packed=(-c pack.compression=0)
        if [ "$why" = copied ]; then
            printf '%s\n^%s\n' "$commit" "$base" | git -C "$WT" -c pack.useSparse=true pack-objects --revs --thin --stdout -q >"$CASE/payload/tree.pack" || exit 1
        else
            git -C "$WT" "${packed[@]}" pack-objects --no-reuse-object --stdout -q <<<"$list" >"$CASE/payload/tree.pack" || exit 1
        fi
        [ "$why" != tail ] || python3 -I -c 'import hashlib, sys
data = open(sys.argv[1], "rb").read() + b"strange"
open(sys.argv[1], "wb").write(data + hashlib.sha1(data).digest())' "$CASE/payload/tree.pack" || exit 1
        (cd "$WT" && payload -- true && exit "$rc")
        rc=$?
        case "$why" in
            extra | tail | link) refused_early "a pack ($why)" ;;
            *) check "one answer: a pack ($why) runs" rc_is 0 ;;
        esac
    done
    for why in error missing skipped unread; do
        new_case "answer-$why"
        printf '%s\n' '#!/usr/bin/env bash' '[ "$1" != dir ] || exit 126' >"$CASE/bin/gitleaks" && chmod +x "$CASE/bin/gitleaks"
        case "$why" in
            missing) printf '%s\n' '#!/usr/bin/env bash' 'exit 127' >"$CASE/bin/gitleaks" ;;
            skipped) printf '%s\n' '#!/usr/bin/env bash' '[ "$1" != dir ] || echo "1:00PM WRN skipping file: permission denied path=x" >&2' >"$CASE/bin/gitleaks" ;;
            unread) printf '%s\n' '#!/usr/bin/env bash' '[ "$1" != stdin ] || echo "1:00PM ERR error=\"stderr is not empty\"" >&2' >"$CASE/bin/gitleaks" ;;
        esac
        PATH="$CASE/bin:$PATH" run -- true
        refused_early "scan $why"
    done
    new_case answer-late
    printf '%s\n' '#!/usr/bin/env bash' "echo planted-finding >'$WT/late.txt'" >"$F/on-new" && chmod +x "$F/on-new"
    run -- true
    check "one answer: a file that changed after the first look: refused" rc_is 125
    check "one answer: a file that changed after the first look: reason" said "start refused"
    check "one answer: a file that changed after the first look: not sent" not_pushed 'late[.]txt'
    new_case answer-clean
    echo planted-finding >"$WT/kept.log"
    echo fine >"$WT/new.txt"
    run -- cat new.txt
    check "one answer: clean files run" rc_is 0
    check "one answer: a file that is not sent does not count" not_pushed 'kept[.]log'
    echo finer >"$WT/new.txt"
    run -- cat new.txt
    check "one answer: a second start with a change runs" printed finer
    echo planted-finding >"$WT/new.txt"
    run -- cat new.txt
    check "one answer: a finding ends a start on a warm machine" rc_is 125
    check "one answer: a finding ends a start on a warm machine: nothing runs" test ! -s "$CASE/out"
    new_case answer-late-link
    run -- true
    echo fine >"$WT/new.txt"
    echo fine >"$WT/planted-finding"
    printf '%s\n' '#!/usr/bin/env bash' 'case "$1" in stdin) ! grep -q planted-finding ;;' "dir) ln -sfn planted-finding '$WT/link' ;; esac" >"$CASE/bin/gitleaks" && chmod +x "$CASE/bin/gitleaks"
    PATH="$CASE/bin:$PATH" run -- true
    check "one answer: a link that changed after the first look: refused" rc_is 125
    check "one answer: a link that changed after the first look: reason" said "start refused"
    check "one answer: a link that changed after the first look: its list is not sent" not_pushed ' keep$'
}

scans_once() {
    local pid name mark tree base commit
    cat >"$CASE/bin/gitleaks" <<'FAKE'
#!/usr/bin/env bash
case "$1" in
    stdin) cat >/dev/null ;;
    version) cat "$HOME/scan-version" 2>/dev/null || true ;;
    git) [ -d "${!#}" ] ;;
    dir)
        [ "${!#}" = . ] || exit 0
        find . -type f | LC_ALL=C sort >"$HOME/listed"
        echo scan >>"$HOME/scan-count"
        [ ! -e "$HOME/scan-slow" ] || sleep 3
        [ ! -e "$HOME/scan-swap" ] || echo '# swapped' >>"$0"
        [ ! -e "$HOME/scan-error" ] || exit 126
        ! grep -rq planted-finding . ;;
esac
FAKE
    listed() { rm -f "$CASE/home/listed"; run --pool alone -- true; }
    commit() { git -C "$WT" add -A && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qm "$1" || exit 1; }
    only() { [ "$(tr '\n' ' ' <"$CASE/home/listed")" = "$1 " ]; }
    whole() { [ "$(wc -l <"$CASE/home/listed")" -eq "$(git -C "$WT" ls-files | wc -l)" ]; }
    rm -rf "$CASE/pool/scans"
    jq '.machines = 0' "$F/free" >"$F/usage"
    listed
    check "scan once: the first commit is scanned whole" whole
    listed
    check "scan once: the same commit runs" rc_is 0
    check "scan once: the same commit is not scanned again" test ! -e "$CASE/home/listed"
    echo changed >"$WT/a.txt"; commit changed
    listed
    check "scan once: changed content is scanned again, and only that" only ./a.txt
    mv "$WT/a.txt" "$WT/moved.txt"; commit moved
    listed
    check "scan once: an old file at a new path is scanned" only ./moved.txt
    echo planted-finding >"$WT/b.txt"; commit bad
    listed
    check "scan once: a finding is refused" said "gitleaks hit"
    echo more >"$WT/c.txt"; commit "on top of a finding"
    listed
    check "scan once: a commit with a finding is no base" only "./b.txt ./c.txt"
    check "scan once: the finding is refused again" said "gitleaks hit"
    rm "$WT/b.txt"; commit clean
    listed
    check "scan once: clean again runs" rc_is 0
    echo again >"$WT/c.txt"; commit "scanner error"
    touch "$CASE/home/scan-error"
    listed
    check "scan once: a scan that ends in an error is refused" said "gitleaks hit"
    rm "$CASE/home/scan-error"
    listed
    check "scan once: a commit whose scan ended in an error is scanned again" only ./c.txt
    echo swap >"$WT/c.txt"; commit swap
    cp "$CASE/bin/gitleaks" "$CASE/gitleaks.kept"
    touch "$CASE/home/scan-swap"
    listed
    check "scan once: a scan during which the program changed is refused" said "gitleaks hit"
    rm "$CASE/home/scan-swap"
    cp "$CASE/gitleaks.kept" "$CASE/bin/gitleaks"
    listed
    check "scan once: a scan during which the program changed is no base" only ./c.txt
    echo 2 >"$CASE/home/scan-version"
    listed
    check "scan once: another version of the scan program scans whole" whole
    echo '# another program' >>"$CASE/bin/gitleaks"
    listed
    check "scan once: another scan program scans whole" whole
    echo '# another rule' >>"$WT/.gitleaks.toml"; commit rules
    listed
    check "scan once: unpublished scan rules stay off the second service" said "unpublished change to guard or trust files"
    publish HEAD
    printf '%s\tHEAD\n' "$(git -C "$WT" rev-parse HEAD)" >"$CASE/public.main"
    grep -v "$(printf '\tHEAD')\$" "$CASE/public" >>"$CASE/public.main"
    mv "$CASE/public.main" "$CASE/public"
    listed
    check "scan once: changed rules scan whole" whole
    for name in .gitleaksignore .gitattributes; do
        echo '# changed' >>"$WT/$name"; commit "$name"
        listed
        check "scan once: a changed $name scans whole" whole
    done
    echo lost >"$WT/a.txt"; commit lost
    for mark in "$CASE/pool/scans"/*; do case "$mark" in *.lock) ;; *) touch "${mark%/*}/$(printf '%040d' 1)-${mark##*-}" ;; esac; done
    listed
    check "scan once: a base this repository does not have scans whole" whole
    echo both >"$WT/a.txt"; commit both
    : >"$CASE/home/scan-count"
    touch "$CASE/home/scan-slow"
    (LOG=held- run --pool alone -- true; exit "$rc") &
    pid=$!
    run --pool other -- true
    check "scan once: the second start of a commit runs" rc_is 0
    wait "$pid"; rc=$?
    check "scan once: the first start of a commit runs" rc_is 0
    check "scan once: two starts of one commit scan once" test "$(grep -c scan "$CASE/home/scan-count")" = 1
    rm "$CASE/home/scan-slow"
    tree=$(git -C "$WT" rev-parse 'HEAD^{tree}')
    base=$(git -C "$WT" rev-parse HEAD~1)
    commit=$(GIT_AUTHOR_NAME=offbox GIT_AUTHOR_EMAIL=offbox@localhost GIT_AUTHOR_DATE='@0 +0000' \
        GIT_COMMITTER_NAME=offbox GIT_COMMITTER_EMAIL=offbox@localhost GIT_COMMITTER_DATE='@0 +0000' \
        git -C "$WT" commit-tree "$tree" -p "$base" -m offbox </dev/null) || exit 1
    printf '%s\n^%s\n' "$commit" "$base" | git -C "$WT" pack-objects --revs --thin --stdout -q >"$CASE/payload/tree.pack" || exit 1
    printf '%s=%s\n' head "$(git -C "$WT" rev-parse HEAD)" base "$base" tree "$tree" commit "$commit" >"$CASE/payload/meta"
    for name in first second; do
        (cd "$WT" && payload --pool alone -- bash keeper.sh && exit "$rc")
        rc=$?
        check "scan once: the $name upload of a commit that was scanned runs" rc_is 0
    done
    mkdir "$WT/sub"
    git -C "$WT" update-index --add --cacheinfo "160000,$base,sub" && git -C "$WT" -c user.name=t -c user.email=t@localhost commit -qm submodule || exit 1
    listed
    check "scan once: a commit that adds a submodule to a scanned one runs" rc_is 0
    listed
    check "scan once: a commit with a name that was not read gets no mark" test -e "$CASE/home/listed"
}

if [ -z "$groups" ]; then
    paid20_rows
    warm_rows
    cut_rows
    green_rows
elif [ "$groups" = compat ]; then
    second_service
    one_answer
elif command -v flock >/dev/null 2>&1; then
    for group in $groups; do
        ("paid100_$group"; echo END) >"$WORK/$group.rows" 2>&1 &
    done
    wait
    for group in $groups; do
        grep -vx END "$WORK/$group.rows"
        CASES=$((CASES + $(grep -cE '^(PASS|FAIL) ' "$WORK/$group.rows")))
        FAILED=$((FAILED + $(grep -c '^FAIL ' "$WORK/$group.rows")))
        check "paid100: the rows of $group ran to their end" grep -qx END "$WORK/$group.rows"
    done
else
    echo "  [SKIP] paid100 rows: no flock here"
fi

if [ "$groups" = compat ] && [ -x /bin/bash ] && [ "$(/bin/bash -c 'echo "${BASH_VERSINFO[0]}"')" = 3 ]; then
    SHELL_UNDER_TEST=/bin/bash
    core bash3
    differences bash3
    payloads bash3
    sessions bash3
fi

original_names() {
    {
        sed -n '/^is_secret_basename() {/,/^}/p' "$REPO_ROOT/scripts/guardrails/lib.sh" | grep -E '^        [^ ()]+\)$'
        sed -n '/^g4_secret_path() {/,/^}/p' "$REPO_ROOT/scripts/hooks/block-read-secrets.sh" | grep -E '^        [^ /*()]+\) +return 0 ;;$'
    } | sed -e 's/).*//' -e 's/^ *//' | tr '|' '\n' | sed -e 's/\[a-z\]/a/g' -e 's/\*/x/g'
}
fenced() { bash -c '. "$1" && secret_path "$2"' _ "$HERE/lib/boat-fence.sh" "made/up/$1"; }
NAMES=0
while IFS= read -r name; do
    NAMES=$((NAMES + 1))
    check "two shared name lists match their originals: $name" fenced "$name"
done < <(original_names)
check "two shared name lists match their originals: the originals were read" [ "$NAMES" -ge 25 ]
check "two shared name lists match their originals: the example env file is still sent" eval '! fenced .env.example'

echo "boat-pool: $((CASES - FAILED)) passed, $FAILED failed"
[ "$FAILED" = 0 ]
