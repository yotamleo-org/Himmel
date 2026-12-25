#!/usr/bin/env bash
# test-boat-pool.sh — offline self-test for boat-pool.sh against a fake boat CLI.
# Promise: a warm sandbox is reused without a start, no secret path and no recorded session is pushed, the file list of a copy is kept, an idle sandbox is deleted, and a refused start or a malformed state stops the pool.
# shellcheck disable=SC2012,SC2015,SC2016
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
POOL_SH="$HERE/boat-pool.sh"
# shellcheck source=../../lib/himmel-tmp.sh
. "$REPO_ROOT/scripts/lib/himmel-tmp.sh" || exit 1
WORK="$(himmel_tmp_mkdir boat-pool-test)" || exit 1
trap 'chmod -R u+rwx "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/tmp"

FAILED=0
CASES=0
T0=1797768000
ACCT=acct_1
SHELL_UNDER_TEST=bash
check() {
    local label="$1"
    shift
    CASES=$((CASES + 1))
    if "$@"; then echo "PASS $label"; else echo "FAIL $label (rc=${rc:-}) $(head -c 400 "$CASE/err" 2>/dev/null)"; FAILED=$((FAILED + 1)); fi
}
rc_is() { [ "$rc" -eq "$1" ]; }
said() { grep -qF -- "$1" "$CASE/err"; }
not_said() { ! grep -qF -- "$1" "$CASE/err"; }
printed() { grep -qF -- "$1" "$CASE/out"; }
calls() { grep -c -- "^$1" "$F/calls.log" 2>/dev/null; }
calls_are() { [ "$(calls "$1")" = "$2" ]; }
no_calls() { [ ! -s "$F/calls.log" ]; }
state() { jq -r "$1" "$CASE/pool/default/pool.json"; }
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
    env -i PATH="$PATH" HOME="$CASE/home" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$CASE/bin/boat" \
        HIMMEL_BOAT_STATE="$CASE/state" HIMMEL_BOAT_EVIDENCE="$CASE/evidence" HIMMEL_BOAT_POOL_STATE="$CASE/pool" \
        HIMMEL_BOAT_CLOCK="$CASE/clock" ${EXTRA_ENV:+"$EXTRA_ENV"} "$SHELL_UNDER_TEST" "$POOL_SH" "$@" >"$CASE/${LOG:-}out" 2>"$CASE/${LOG:-}err"
    rc=$?
}
run() { pool run --billed --worktree "$WT" "$@"; }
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

echo "== refusals before any CLI call =="
new_case refuse
pool run --worktree "$WT" -- true
check "no opt-in: exit 2" rc_is 2
check "no opt-in: named" said "--billed or HIMMEL_BILLED_OK=1"
EXTRA_ENV="GH_TOKEN=x" run -- true
check "a station token in the environment: exit 2" rc_is 2
check "a station token in the environment: named" said "refused environment variable GH_TOKEN"
run -- echo "ghp""_0123456789abcdefghijklmnopqrstuvwxyz"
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

core() {
    echo "== scale-up, warm reuse and the secret fence ($SHELL_UNDER_TEST) =="
    new_case "core-$1"
    run -- sh -c 'cat a.txt'
    check "first run: exit 0" rc_is 0
    check "first run: ran in the pushed checkout" printed alpha
    check "first run: one start" calls_are new 1
    check "the start sends --no-env, the small type and a TTL" grep -qE '^new --type small --ttl 900 --no-env --label himmel-pool=default-[0-9a-f]{16} --label himmel-pool-slot=[A-Za-z0-9-]+ --json$' "$F/calls.log"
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
core default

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
fake '.nextStartDollars = 0 | .starts.day.used = 160'
pool acquire --billed
check "the day window at 80%: refused" said "remote-window-day"
fake '.starts.day.used = 3 | .starts.hour.used = 48'
pool acquire --billed
check "the hour window at 80%: exit 4" rc_is 4
check "the hour window at 80%: refused" said "admission refused: remote-window-hour"
fake '.starts.hour.used = 0 | .starts.minute.used = 9'
pool acquire --billed
check "the minute window at 80%: exit 4" rc_is 4
check "the minute window at 80%: refused" said "admission refused: remote-window-minute"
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
fake '.trialComputeUsedSeconds = 0 | .sandboxPlanKey = "box_20"'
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
jq --argjson pid "$$" --argjson t "$T0" '.sandboxes[0].busy = {pid: $pid, since: $t, until: ($t + 5000)}' "$CASE/pool/default/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/default/pool.json"
run --max-sandboxes 1 -- true
check "a full and busy pool: exit 125" rc_is 125
check "a full and busy pool: named" said "every sandbox is busy and the pool is full"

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
check "the burn is recorded" test "$(jq -r .seconds "$CASE/pool/default/burn.jsonl")" = 600
run -- true
clock $((T0 + 1400))
run -- true
check "an expired sandbox is never reused" said "started bx_fake3"
check "an expired sandbox is deleted by the next command" grep -qx 'delete bx_fake2' "$F/ended.log"
jq '.sandboxes[0].busy = {pid: 2147483646, since: .sandboxes[0].last_used, until: (.sandboxes[0].last_used + 5000)}' "$CASE/pool/default/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/default/pool.json"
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
jq -cn --arg l "$(cat "$CASE/pool/default/id")" '{id: "bx_stray", state: "idle", labels: {"himmel-pool": $l, "himmel-pool-slot": "s-unknown"}}' >"$F/sandboxes/bx_stray/meta.json"
echo '{"id":"bx_other","state":"idle","labels":{"himmel-pool":"default-0123456789abcdef","himmel-pool-slot":"s-unknown"}}' >"$F/sandboxes/bx_other/meta.json"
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
check "the watcher left no pid file" test ! -e "$CASE/pool/default/watcher.pid"
clock "$T0"
EXTRA_ENV="HIMMEL_BOAT_POOL_AUTOWATCH=1" run -- true
for _ in $(seq 100); do [ -e "$CASE/pool/default/watcher.pid" ] || break; sleep 0.1; done
check "a run starts a watcher that deletes its sandbox" grep -qx 'delete bx_fake2' "$F/ended.log"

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
echo '{"id":"bx_other","state":"idle","labels":{"himmel-pool":"default-0123456789abcdef","himmel-pool-slot":"s-unknown"}}' >"$F/sandboxes/bx_other/meta.json"
pool drain
check "drain: exit 0" rc_is 0
check "drain: only the sandbox of another station is left" test "$(ls "$F/sandboxes")" = bx_other
check "drain: the pool is empty" state_is '.sandboxes | length' 0
run -- true
: >"$F/calls.log"
echo '{"version":1,"sandboxes":"none"}' >"$CASE/pool/default/pool.json"
run -- true
check "a malformed state: run exits 2" rc_is 2
check "a malformed state: named" said "the pool state is malformed"
pool acquire --billed
check "a malformed state: acquire exits 2" rc_is 2
pool status
check "a malformed state: status exits 2" rc_is 2
check "a malformed state: nothing is started or dispatched" bash -c '! grep -qE "^(new|exec|push)" "$0"' "$F/calls.log"
: >"$CASE/pool/default/pool.json"
run -- true
check "an empty state file is malformed too" rc_is 2
pool drain
check "drain on a malformed state: exit 0" rc_is 0
check "drain on a malformed state: only the sandbox of another station is left" test "$(ls "$F/sandboxes")" = bx_other
check "drain on a malformed state: the file is set aside" compgen -G "$CASE/pool/default/pool.json.malformed.*"
run -- true
check "after the drain the pool works again" rc_is 0
: >"$F/fail-delete"
: >"$F/fail-stop"
pool drain
check "a drain that cannot delete: exit 6" rc_is 6
check "a drain that cannot delete: the sandbox stays recorded" state_is '.sandboxes | length' 1
rm "$F/fail-delete" "$F/fail-stop"
: >"$F/list-garbage"
: >"$CASE/pool/default/pool.json"
pool drain
check "a list response of another shape: drain exits 6" rc_is 6
check "a list response of another shape: named" said "cannot list the pool's sandboxes"
rm "$F/list-garbage"

echo "== races and failed syncs =="
new_case race
printf '#!/usr/bin/env bash\njq %s %s >%s.tmp && mv %s.tmp %s\n' "'.sandboxes |= map(select(.state != \"starting\"))'" \
    "$CASE/pool/default/pool.json" "$CASE/pool/default/pool.json" "$CASE/pool/default/pool.json" "$CASE/pool/default/pool.json" >"$F/on-new"
chmod +x "$F/on-new"
pool acquire --billed
check "a slot dropped while its start runs: exit 4" rc_is 4
check "a slot dropped while its start runs: the new sandbox is deleted" grep -qx 'delete bx_fake1' "$F/ended.log"
new_case takeover
printf '#!/usr/bin/env bash\njq --argjson p %s %s %s >%s.tmp && mv %s.tmp %s\n' "$$" "'.sandboxes |= map(if .busy != null then .busy.pid = \$p else . end)'" \
    "$CASE/pool/default/pool.json" "$CASE/pool/default/pool.json" "$CASE/pool/default/pool.json" "$CASE/pool/default/pool.json" >"$F/on-exec"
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
    jq '.sandboxes[].worktree = ""' "$CASE/pool/default/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/default/pool.json"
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

    two_trees "halfway-$1"
    run -- sh -c 'mkdir ../.pool-old-half && echo x >../.pool-old-half/f'
    jq '.sandboxes[].worktree = ""' "$CASE/pool/default/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/default/pool.json"
    other -- sh -c 'test ! -e ../.pool-old-half'
    check "a full copy removes the old checkout a failed rebuild left" rc_is 0

    two_trees "envelope-$1"
    run -- true
    : >"$F/always-json"
    echo changed >"$WT2/a.txt"
    other -- sh -c "ls -d '$CASE'/pool/default/scratch.*/sync.*.stage && cat a.txt"
    check "the staged files are still there while the command runs, and the answer is read" rc_is 0
    check "the staged files are gone after the hand-back" bash -c '! ls -d "$0"/pool/default/scratch.* 2>/dev/null' "$CASE"
    check "an answer in the envelope of the real CLI: exit 0" rc_is 0
    check "an answer in the envelope of the real CLI: no full copy" not_said "copying the whole checkout"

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
differences default
compare_faults default
swapped_folders default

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
    check "payload-runs: it finds only its own files" test "$(cat "$CASE/out")" = "$(printf 'two\ntwo.txt')"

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
    jq --argjson t "$T0" --argjson pid "$$" '.sandboxes[0].busy = {pid: $pid, since: $t, until: ($t - 1)}' "$CASE/pool/default/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/default/pool.json"
    run --from payload -- true
    check "payload-own-sandbox: its expired lease does not delete the sandbox" said "reused bx_fake1"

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
    jq --argjson t "$T0" '.sandboxes[0].busy.until = $t - 1' "$CASE/pool/default/pool.json" >"$CASE/pool.tmp" && mv "$CASE/pool.tmp" "$CASE/pool/default/pool.json"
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
payloads default

claude_rows() {
    printf '%s\n' '{"type":"queue-operation","operation":"enqueue","timestamp":"2026-12-01T10:00:00.000Z","sessionId":"made-up"}' \
        '{"parentUuid":null,"isSidechain":false,"type":"user","message":{"role":"user","content":"made up"},"uuid":"u1","sessionId":"made-up"}'
}
commit_all() { git -C "$WT" add "$1" && git -C "$WT" -c user.name=fixture -c user.email=fixture commit -qm "$1"; }
copy_lists() { find "$CASE/pool" -name 'copy-*' -exec basename {} \; 2>/dev/null; }
copy_list() { cat "$CASE"/pool/default/copy-*.txt; }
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

    list="$CASE/pool/default/$(copy_lists)"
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
    check "the file list: a line break and a backslash in a name stay apart" bash -c 'grep -qxF "two\\nlines\\\\n.txt" "$0"' "$CASE/pool/default/$(copy_lists)"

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
    root="$CASE/pool/default"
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
sessions default

echo "== the shape of a recorded session =="
# shellcheck source=lib/boat-fence.sh
. "$HERE/lib/boat-fence.sh"
CASE="$WORK/shapes"
mkdir -p "$CASE/files"
python3 -I - "$CASE/files" <<'PY' || exit 1
import bz2, gzip, io, json, lzma, os, sqlite3, sys, zipfile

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


def store(name, *tables):
    os.makedirs(os.path.dirname(os.path.join(root, name)), exist_ok=True)
    db = sqlite3.connect(os.path.join(root, name))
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
check "42 made-up sessions of Claude Code, Codex and T3 and packed files that cannot be read are recognised, 10 other files are not" test "$scan" = 0 -a ! -s "$CASE/err" -a "$(grep -c . "$CASE/out")" = 42
one() { recorded_session "$1" "$CASE/files/$2"; echo $?; }
check "one file: a made-up session is recognised" test "$(one notes.txt hit/claude.txt)" = 0
check "one file: the name of a store counts" test "$(one state_5.sqlite fine/colours.bin) $(one colours.bin fine/colours.bin)" = "0 1"
check "one file: a page is not one" test "$(one page.md fine/page.md)" = 1
check "one file: a file that is not there counts as one" test "$(one gone.txt gone.txt)" = 0
check "one file: without python3 it counts as one" test "$(PATH=/nowhere one page.md fine/page.md)" = 0

if [ -x /bin/bash ] && [ "$(/bin/bash -c 'echo "${BASH_VERSINFO[0]}"')" = 3 ]; then
    SHELL_UNDER_TEST=/bin/bash
    core bash3
    differences bash3
    payloads bash3
    sessions bash3
fi

echo "boat-pool: $((CASES - FAILED)) passed, $FAILED failed"
[ "$FAILED" = 0 ]
