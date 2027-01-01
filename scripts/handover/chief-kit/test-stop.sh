#!/usr/bin/env bash
# Promise: stop.sh stops merges for the merge script's own stop check, never claims a thread was told when it was not, and never lifts a hold it did not place.
# shellcheck disable=SC2016
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/../../.." && pwd -P)"
STOP="$ROOT/scripts/handover/stop.sh"
GATE="$HERE/../../lib/go-gate.sh"
# shellcheck source=../../lib/portable-timeout.sh
. "$HERE/../../lib/portable-timeout.sh"
unset T3_ACP_MCP_NODE T3_ACP_MCP_ENTRYPOINT T3M_DB HIMMEL_PROFILE_SETTINGS_DIR STOP_LIMIT_SECS HIMMEL_T3_SEND_DEDUPE_OFF T3_SEND_TIMEOUT T3_SEND_LEDGER T3_SEND_LOCKDIR
. "$HERE/../../lib/prim.sh" || exit 1
T="$(tmpdir)" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; sed 's/^/     | /' "$T/out" "${STUB_LOG:-$T/none}.why" 2>/dev/null; }
check() { local n="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$n"; else bad "$n"; fi; }
refute() { local n="$1"; shift; if "$@" >/dev/null 2>&1; then bad "$n"; else ok "$n"; fi; }
expect_rc() { if [ "$RC" = "$2" ]; then ok "$1"; else bad "$1 (rc=$RC)"; fi; }
said() { check "$1" grep -qF -- "$2" "$T/out"; }
run() { timeout 120 bash "$STOP" "$@" >"$T/out" 2>&1; RC=$?; }
held() (
    # shellcheck disable=SC1090
    . "$GATE" >/dev/null 2>&1
    go_stop_file "$@"
)

cat > "$T/t3" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "thread list") [ -z "${STUB_LIST_FAIL:-}" ] || exit 1; cat "$STUB_LIST" ;;
  "thread show") row="$(jq -c --arg k "$3" '[.[] | select(.threadId == $k)] | first // empty' "$STUB_LIST")"
                 [ -n "$row" ] || { echo "Thread $3 is no longer available." >&2; exit 1; }
                 jq -cn --argjson t "$row" '{thread: $t, messages: []}' ;;
  "thread send") if [ -z "${STUB_INNER:-}" ]; then
                     why() { echo "stand-in $1: $2 after ${SECONDS}s: $(tr '\n' ' ' < "$STUB_LOG.err.$1")" >> "$STUB_LOG.why"; }
                     trap 'why "$3" killed; exit 143' TERM
                     STUB_INNER=1 bash "$0" "$@" 2>"$STUB_LOG.err.$3"; rc=$?
                     cat "$STUB_LOG.err.$3" >&2
                     why "$3" "rc=$rc"
                     exit "$rc"
                 fi
                 [ "$3" != "${STUB_SEND_FAIL:-}" ] || { printf 'the first cause\nthe last line\n' >&2; exit 7; }
                 if [ "$3" = id-hang ]; then
                     until [ "$(grep -c '^id-[abcd]$' "$STUB_LOG" 2>/dev/null)" = 4 ]; do sleep 0.2; done
                     : > "$STUB_LOG.past-the-hang"
                     sleep 60
                 fi
                 [ -z "${STUB_TOUCH:-}" ] || touch -t 203001010000 "$STUB_TOUCH"
                 body="$(cat)"
                 echo "$3" >> "$STUB_LOG"
                 printf '%s\n' "$body" > "$STUB_LOG.$3"
                 [ -f "$T3_SEND_DB" ] || exit 0
                 started=null
                 [ "$(jq -r --arg k "$3" '.[] | select(.threadId == $k) | .status' "$STUB_LIST")" = running ] || started='"2026-01-01T00:00:00Z"'
                 rid="run-$3-$$"
                 q="'"
                 sqlite3 -cmd ".timeout 15000" "$T3_SEND_DB" "INSERT INTO orchestration_v2_projection_runs VALUES ('$rid','$3',json_object('startedAt',json('$started')));
                   INSERT INTO orchestration_v2_projection_messages VALUES ('m-$rid','$3','$rid','user','2026-01-01T00:00:00Z',json_object('text','${body//$q/$q$q}'))" ;;
esac
STUB
cat > "$T/gh" <<'STUB'
#!/usr/bin/env bash
[ -z "${STUB_GH_FAIL:-}" ] || exit 1
echo '[{"number":7,"headRefName":"feat/DEMO-1-one"},{"number":8,"headRefName":"fix/demo-1-two"},{"number":9,"headRefName":"feat/DEMO-10-other"}]'
STUB
chmod +x "$T/t3" "$T/gh"
thread() { printf '{"threadId":"%s","title":"%s","status":"%s","settled":%s,"latestRunId":"r0","projectId":"p"}' "$1" "$2" "$3" "$4"; }
printf '[%s,%s,%s,%s,%s,%s,%s]\n' "$(thread id-me me running false)" "$(thread id-idle idle-one idle false)" "$(thread id-busy busy-one running false)" \
    "$(thread id-chief chief idle false)" "$(thread id-done done-one completed true)" "$(thread id-other other-one waiting false)" "$(thread id-fin finished-one completed false)" > "$T/list.json"
printf '[%s,%s,%s,%s,%s]\n' "$(thread id-hang hang-one running false)" "$(thread id-a a running false)" "$(thread id-b b running false)" \
    "$(thread id-c c running false)" "$(thread id-d d running false)" > "$T/hang.json"
export T3_SEND_BIN="$T/t3" GH="$T/gh" T3_SEND_PROJECT="$T"

fresh() {
    rm -rf "${T:?}/home"
    mkdir -p "$T/home/t3/userdata"
    export HOME="$T/home" XDG_STATE_HOME="$T/home/state" T3CODE_HOME="$T/home/t3" T3_SEND_DB="$T/home/t3.sqlite" T3_THREAD_ID=id-me
    export STUB_LIST="$T/list.json" STUB_LOG="$T/home/sends"
    unset STUB_LIST_FAIL STUB_GH_FAIL
    printf '{"providerInstances":{"worker":{"driver":"claudeAgent","enabled":true,"config":{}}}}\n' > "$T3CODE_HOME/userdata/settings.json"
    sqlite3 "$T3_SEND_DB" "CREATE TABLE orchestration_v2_projection_projects (x);
        CREATE TABLE projection_projects (project_id, workspace_root, deleted_at);
        CREATE TABLE orchestration_v2_projection_threads (thread_id, provider_instance_id, payload_json);
        CREATE TABLE orchestration_v2_projection_runs (run_id, thread_id, payload_json);
        CREATE TABLE orchestration_v2_projection_runtime_requests (thread_id, kind, status);
        CREATE TABLE orchestration_v2_projection_messages (message_id, thread_id, run_id, role, created_at, payload_json);
        INSERT INTO projection_projects VALUES ('p', '$T', NULL);
        INSERT INTO orchestration_v2_projection_threads SELECT v, 'worker', '{}' FROM (SELECT 'id-me' v UNION SELECT 'id-idle' UNION SELECT 'id-busy'
          UNION SELECT 'id-chief' UNION SELECT 'id-other' UNION SELECT 'id-a' UNION SELECT 'id-b' UNION SELECT 'id-c' UNION SELECT 'id-d' UNION SELECT 'id-hang' UNION SELECT 'id-fin');"
    CP="$HOME/.himmel/state/cp"
}
sends() { sort "$STUB_LOG" 2>/dev/null | tr '\n' ' '; }

echo "-- T1 merge"
fresh
run merge "bad main" --tell idle-one
expect_rc "T1 exit 0 when all reached" 0
check "T1 the merge script's stop check reports off.merge" test "$(held merge pr-7)" = "$CP/off.merge"
check "T1 the file names setter and reason" grep -q '^setter=id-me$' "$CP/off.merge"
check "T1 told the running, the waiting and the named" test "$(sends)" = "id-busy id-idle id-other "
said "T1 an idle target started" "started      idle-one (id-idle)"
said "T1 a busy target is queued" "queued       busy-one (id-busy)"
said "T1 nobody missing" "not reached: none"
check "T1 a record file exists" grep -q "^id-busy$(printf '\t')busy-one$(printf '\t')queued" "$HOME"/.himmel/state/line/stops/*.tsv

echo "-- T6 read is observed"
run status
expect_rc "T6 status is non-zero while somebody has not read" 1
said "T6 busy target not read" "queued       busy-one (id-busy): not read yet"
said "T6 idle target read" "read         idle-one (id-idle)"
said "T6 names the unread" "not read: busy-one"
sqlite3 "$T3_SEND_DB" "UPDATE orchestration_v2_projection_runs SET payload_json = json_object('startedAt','2026-01-01T00:01:00Z') WHERE thread_id = 'id-busy'"
run status
expect_rc "T6 status exit 0 once the run started" 0
said "T6 busy target read" "read         busy-one (id-busy)"
sqlite3 "$T3_SEND_DB" "DELETE FROM orchestration_v2_projection_messages WHERE thread_id = 'id-busy';
    INSERT INTO orchestration_v2_projection_messages VALUES ('other','id-busy','run-other','user','2026-01-01T00:00:00Z',json_object('text','unrelated'));
    INSERT INTO orchestration_v2_projection_runs VALUES ('run-other','id-busy',json_object('startedAt','2026-01-01T00:02:00Z'))"
run status
said "T6 a later run without this message is not read" "not read: busy-one"

echo "-- T2 one PR"
fresh
run pr 7 "wrong head"
expect_rc "T2 exit 0" 0
check "T2 pr-7 held" held merge pr-7
refute "T2 pr-8 not held" held merge pr-8
said "T2 nobody told without --tell" "no thread was told"
check "T2 no send" test -z "$(sends)"

echo "-- T3 a ticket"
fresh
run ticket DEMO-1 "scope wrong" --tell busy-one
expect_rc "T3 exit 0" 0
check "T3 both PRs held" test -e "$CP/off.pr-7" -a -e "$CP/off.pr-8"
refute "T3 another ticket's PR is not held" test -e "$CP/off.pr-9"
said "T3 says later PRs are not covered" "a PR opened later is not covered"
check "T3 told the named thread only" test "$(sends)" = "id-busy "
run off ticket DEMO-1
check "T3 off lifts both" test ! -e "$CP/off.pr-7" -a ! -e "$CP/off.pr-8"

echo "-- T4 GitHub unreadable"
fresh
export STUB_GH_FAIL=1
run ticket DEMO-1 "scope wrong"
expect_rc "T4 refused" 1
said "T4 names the wider stop" "stop.sh merge"
refute "T4 no file" test -d "$CP"

echo "-- T5 one target hangs"
fresh
export STUB_LIST="$T/hang.json"
run merge "bad main"
expect_rc "T5 held but not reached is exit 4" 4
check "T5 the four others were sent while the hanging one still hung" test -e "$STUB_LOG.past-the-hang"
said "T5 names the hanging target alone" "not reached: hang-one"
for t in a b c d; do said "T5 $t is queued behind the hanging one" "queued       $t (id-$t)"; done
check "T5 the file holds" held merge

echo "-- T7 T3 down"
fresh
export STUB_LIST_FAIL=1
run merge "bad main"
expect_rc "T7 exit 3" 3
check "T7 the file exists" test -e "$CP/off.merge"
said "T7 the sentence" "merges are stopped, no thread was told"

echo "-- T8 lifting"
fresh
run merge "bad main" --tell idle-one
export T3_THREAD_ID=id-other
: > "$STUB_LOG"
run off merge
expect_rc "T8 another thread without a reason is refused" 1
check "T8 file stays" test -e "$CP/off.merge"
said "T8 names the setter" "set by id-me"
printf '{"v":1,"chiefs":{"c":{"mode":"t3","state":"active","threadId":"id-chief"}}}\n' > "$CP/chief-target.json"
run off merge "main is green again"
expect_rc "T8 with a reason it lifts" 0
refute "T8 file gone" test -e "$CP/off.merge"
check "W2 lift told the busy threads, the chief and the setter" test "$(sends)" = "id-busy id-chief id-me "
said "W2 names the idle ones" "not told, idle  idle-one (id-idle)"
check "W2 the notice says lifted" grep -q 'LIFTED: off.merge' "$STUB_LOG.id-busy"
run status
said "W2 nothing in force after" "no stop is in force"

fresh
T3_THREAD_ID="" run pr 7 "wrong head"
T3_THREAD_ID="" run off pr 7
expect_rc "T8 an unknown setter needs a reason" 1
check "T8 file stays for unknown setter" test -e "$CP/off.pr-7"

echo "-- W1 a hand-placed hold"
fresh
mkdir -p "$CP"; : > "$CP/off.pr-7"
run pr 7 "wrong head"
said "W1 says it is left as it is" "already in force, left as it is"
check "W1 not overwritten" test ! -s "$CP/off.pr-7"
run off pr 7 "done"
expect_rc "W1 off does not lift it" 1
check "W1 file stays" test -e "$CP/off.pr-7"
said "W1 says why" "was not written by stop.sh"
run ticket DEMO-1 "scope wrong"
run off ticket DEMO-1
check "W1 lifting the ticket leaves the hand-placed one" test -e "$CP/off.pr-7" -a ! -e "$CP/off.pr-8"

echo "-- T9 no database"
fresh
rm -f "$T3_SEND_DB"
run merge "bad main"
expect_rc "T9 same result without the database" 0
check "T9 held" held merge
run status
expect_rc "T9 status cannot claim anybody read" 3
said "T9 says so" "cannot read T3's run record"

echo "-- a stop nobody heard is not read"
fresh
STUB_LIST_FAIL=1 run merge "bad main"
run status
expect_rc "status is non-zero when nobody was told" 1
said "status says nobody was told" "nobody was told: T3 could not be read"
run merge "bad main"
expect_rc "the retry sends the notice" 0
run status
expect_rc "the retry has not yet been read by the busy thread" 1
said "a retry keeps the history of the failed attempt" "nobody was told"
sqlite3 "$T3_SEND_DB" "UPDATE orchestration_v2_projection_runs SET payload_json=json_object('startedAt','2026-01-01T00:02:00Z')"
run status
expect_rc "a read retry resolves an earlier failure to list threads" 0
sed -i.bak '/^#sent/d' "$HOME"/.himmel/state/line/stops/*.tsv
rm -f "$HOME"/.himmel/state/line/stops/*.bak
run status
said "a record without a finished send is not read" "still being sent"
fresh
run pr 7 "wrong head"
run status
expect_rc "a deliberate PR hold without a notice has no unread recipient" 0
check "the silent hold still applies" held merge pr-7

echo "-- a broken-off send and its retry"
fresh
run pr 7 "wrong head" --tell idle-one
sed -i.bak '/^#sent/d' "$HOME"/.himmel/state/line/stops/*.tsv
run status
expect_rc "the incomplete record is unread" 1
run pr 7 "other reason" --tell idle-one
run status
expect_rc "another reason is not a retry" 1
STUB_SEND_FAIL=id-idle run pr 7 "wrong head" --tell idle-one
expect_rc "the retry reports a failed delivery" 4
run status
said "a failed retry leaves the interrupted attempt open" "still being sent"
run pr 7 "wrong head" --tell idle-one
expect_rc "the next retry reaches the recipient" 0
run status
refute "the successful retry covers the interrupted attempt" grep -qF "still being sent" "$T/out"
expect_rc "the completed failed send remains visible" 1
fresh
run pr 7 "wrong head" --tell idle-one
sed -i.bak '/^#sent/d' "$HOME"/.himmel/state/line/stops/*.tsv
run pr 7 "wrong head" --tell idle-one
expect_rc "the interrupted notice is sent again" 0
run status
expect_rc "the read retry resolves an interrupted notice" 0
check "both holds remain" test "$(grep -c '^id=' "$CP/off.pr-7")" = 2
fresh
run merge "bad main"
sed -i.bak '/^#sent/d' "$HOME"/.himmel/state/line/stops/*.tsv
jq 'map(select(.threadId != "id-busy"))' "$T/list.json" > "$T/fewer.json"
STUB_LIST="$T/fewer.json" run merge "bad main"
expect_rc "the retry reaches everyone still listed" 0
run status
said "a retry missing an earlier target leaves the interrupted attempt open" "still being sent"

fresh
mkdir -p "$CP"; : > "$CP/off.pr-7"
run ticket DEMO-1 "scope wrong" --tell idle-one
sed -i.bak '/^#sent/d' "$HOME"/.himmel/state/line/stops/*.tsv
run ticket DEMO-1 "scope wrong" --tell idle-one
expect_rc "the ticket retry succeeds beside a hand-placed hold" 0
run status
refute "a retry beside a hand-placed first hold covers the interrupted attempt" grep -qF "still being sent" "$T/out"
expect_rc "a retry beside a hand-placed first hold resolves the status" 0

fresh
mkdir -p "$CP"; : > "$CP/off.pr-7"
run pr 7 "wrong head" --tell idle-one
sed -i.bak '/^#sent/d' "$HOME"/.himmel/state/line/stops/*.tsv
run pr 7 "wrong head" --tell idle-one
expect_rc "the retry succeeds on a hand-placed hold alone" 0
run status
refute "a retry on a hand-placed hold alone covers the interrupted attempt" grep -qF "still being sent" "$T/out"
expect_rc "a retry on a hand-placed hold alone resolves the status" 0

echo "-- records from before request and target lines"
fresh
run pr 7 "wrong head" --tell idle-one
expect_rc "the original stop succeeds" 0
sed -i.bak '/^#request/d; /^#target/d; /^#sent/d; /^[^#]/d' "$HOME"/.himmel/state/line/stops/*.tsv
run pr 7 "wrong head" --tell chief
expect_rc "the later stop reaches a different recipient" 0
run status
expect_rc "a retry cannot cover an unknown original recipient" 1
said "the older interruption stays visible" "still being sent"

fresh
run pr 7 "wrong head" --tell idle-one
expect_rc "the original stop records a delivery" 0
sed -i.bak '/^#request/d; /^#target/d; /^#sent/d' "$HOME"/.himmel/state/line/stops/*.tsv
run pr 7 "other reason" --tell idle-one
expect_rc "the unrelated stop succeeds" 0
run status
expect_rc "another reason leaves the older interruption open" 1
run pr 7 "wrong head" --tell idle-one
expect_rc "the older stop is sent again" 0
run status
expect_rc "a matching retry resolves the older interruption" 0

fresh
STUB_LIST_FAIL=1 run pr 7 "wrong head" --tell idle-one
expect_rc "the original stop cannot list recipients" 3
sed -i.bak '/^#request/d' "$HOME"/.himmel/state/line/stops/*.tsv
run pr 7 "wrong head" --tell chief
expect_rc "the other recipient is reached" 0
run status
expect_rc "the older named recipient still needs a notice" 1
run pr 7 "wrong head" --tell idle-one
expect_rc "the retry reaches the older named recipient" 0
run status
expect_rc "a matching retry resolves the older listing failure" 0

echo "-- a later PR stop does not hide who was never told"
fresh
STUB_LIST_FAIL=1 run pr 7 "wrong head" --tell busy-one
run pr 7 "wrong head" --tell idle-one
run status
expect_rc "status stays non-zero" 1
said "the untold stop is still listed" "nobody was told: T3 could not be read"
said "it names who was to be told" "busy-one"
fresh
STUB_LIST_FAIL=1 run merge "bad main" --tell busy-one
run merge "bad main"
run status
said "a merge retry keeps an untold stop that named a thread" "nobody was told: T3 could not be read"

echo "-- a merge stop says who the list cannot hold"
fresh
run merge "bad main"
said "the set run names the threads it cannot list" "threads started by other threads"
run status
said "status says it too" "threads started by other threads"
run off merge
said "the lift says it too" "threads started by other threads"

echo "-- an idle thread is written to only when named"
fresh
run merge "bad main"
check "a finished open thread is not written to" test "$(sends)" = "id-busy id-other "
said "it is named as not told" "not told, idle  finished-one (id-fin)"
fresh
run merge "bad main" --tell finished-one
check "the same thread named is told" grep -qx id-fin "$STUB_LOG"

echo "-- a later stop keeps the first list of who was not told"
fresh
run merge "bad main"
run merge "bad main" --tell finished-one
run status
said "the first stop's list is still read" "not told, idle  finished-one (id-fin)"

echo "-- held is not the same as not held"
fresh
STUB_GH_FAIL=1 run ticket DEMO-1 "scope wrong"
expect_rc "nothing created is exit 1" 1

echo "-- a thread that waits for an answer is never written to"
fresh
jq -c 'map(if .threadId == "id-busy" then . + {waitingForInput: true} else . end)' "$T/list.json" > "$T/asked.json"
export STUB_LIST="$T/asked.json"
sqlite3 "$T3_SEND_DB" "INSERT INTO orchestration_v2_projection_runtime_requests VALUES ('id-idle','command','pending'), ('id-other','command','resolved')"
run merge "bad main" --tell idle-one
expect_rc "a named thread that waits for an answer is exit 4" 4
check "only the thread waiting for other work is written to" test "$(sends)" = "id-other "
said "the named one is given the reason" "not reached  idle-one (id-idle): waits for an answer"
said "the unnamed one is given the reason" "not told, waits for an answer  busy-one (id-busy)"
run status
said "status keeps the named one" "not reached  idle-one (id-idle): waits for an answer"
said "status keeps the unnamed one" "not told, waits for an answer  busy-one (id-busy)"
printf '{"chiefs":[{"mode":"t3","state":"active","threadId":"id-idle"}]}\n' > "$CP/chief-target.json"
: > "$STUB_LOG"
run off merge
check "the lift does not write to a chief that waits for an answer" test "$(sends)" = "id-other "
said "the lift says why" "not told, waits for an answer  idle-one (id-idle)"
expect_rc "a lift that misses the waiting chief exits 4" 4
said "the skipped chief is in the summary" "not reached: idle-one"

echo "-- a linked hold is not ours"
fresh
run pr 8 "wrong head"
ln -s "$CP/off.pr-8" "$CP/off.pr-7"
run off pr 7 "done"
expect_rc "a symlink to our file is not lifted" 1
check "the symlink stays" test -L "$CP/off.pr-7"

echo "-- lifting a ticket beside a hand-placed hold"
fresh
mkdir -p "$CP"; : > "$CP/off.pr-7"
run ticket DEMO-1 "scope wrong" --tell busy-one
run status
said "the ticket's record is there before the lift" "(ticket DEMO-1)"
run off ticket DEMO-1
expect_rc "the ticket lift succeeds" 0
run status
refute "the lifted ticket's record is gone from status" grep -qF "stop of " "$T/out"

echo "-- a home folder with a space"
fresh
export HOME="$T/home/with space"; mkdir -p "$HOME"; CP="$HOME/.himmel/state/cp"
run merge "bad main" --tell idle-one
run status
said "status reads the record under a spaced HOME" "read         idle-one (id-idle)"

echo "-- a failed send keeps its whole error text"
fresh
STUB_SEND_FAIL=id-busy run merge "bad main"
expect_rc "a failed send is exit 4" 4
check "the record keeps more than the last line" grep -q "^#error$(printf '\t')id-busy.*the first cause.*the last line" "$HOME"/.himmel/state/line/stops/*.tsv
run status
refute "status does not list the error line as a thread" grep -qF '#error' "$T/out"

echo "-- two stops of one PR, an entry each"
fresh
run pr 7 "wrong head"
T3_THREAD_ID=id-other run pr 7 "bad tests"
check "both entries are there" test "$(grep -c '^setter=' "$CP/off.pr-7")" = 2
run off pr 7
expect_rc "the first setter lifts its own without a reason" 0
check "merges stay stopped" held merge pr-7
said "it names the stop that is left" "still stopped by id-other"
run status
refute "the lifted entry is not listed as in force" grep -qF "set by id-me" "$T/out"
T3_THREAD_ID=id-other run off pr 7
expect_rc "the second setter lifts the last" 0
check "now it is open" test ! -e "$CP/off.pr-7"

echo "-- two stops set at the same moment"
fresh
bash "$STOP" pr 7 "one" >"$T/out" 2>&1 & one=$!
T3_THREAD_ID=id-other bash "$STOP" pr 7 "two" >"$T/out2" 2>&1 & two=$!
wait "$one"; wait "$two"
check "both entries are there" test "$(grep -c '^setter=' "$CP/off.pr-7")" = 2
check "one of each" test "$(grep '^setter=' "$CP/off.pr-7" | sort | tr '\n' ' ')" = "setter=id-me setter=id-other "

echo "-- one setter, a PR stop and a ticket stop"
fresh
run pr 7 "wrong head"
run ticket DEMO-1 "scope wrong"
run off pr 7
expect_rc "the PR stop lifts" 0
check "the ticket stop still holds the PR" held merge pr-7
run off ticket DEMO-1
expect_rc "the ticket lift opens it" 0
check "both PRs open" test ! -e "$CP/off.pr-7" -a ! -e "$CP/off.pr-8"

echo "-- a stop touched by hand"
fresh
run pr 7 "wrong head"
touch -t 203001010000 "$CP/off.pr-7"
run off pr 7
expect_rc "a touched file needs a reason" 1
check "the touched file stays" test -e "$CP/off.pr-7"

echo "-- a hold placed by hand while the lift runs"
fresh
run pr 7 "wrong head"
mkdir -p "$T/shim"
for tool in mv rm; do
    cat > "$T/shim/$tool" <<SHIM
#!/usr/bin/env bash
for a in "\$@"; do
    if [ "\$a" = "\${SWAP:-}" ] && [ ! -e "$T/swapped" ]; then : > "$T/swapped"; $(command -v rm) -f "\$a"; : > "\$a"; fi
done
exec $(command -v "$tool") "\$@"
SHIM
    chmod +x "$T/shim/$tool"
done
SWAP="$CP/off.pr-7" PATH="$T/shim:$PATH" run off pr 7 "done"
expect_rc "a replaced file is not lifted" 1
check "the hand-placed hold stays" test -e "$CP/off.pr-7" -a ! -s "$CP/off.pr-7"
said "it says it was replaced" "was replaced by hand meanwhile"

echo "-- a waiting thread with no title is not reached"
fresh
jq -c 'map(if .threadId == "id-busy" then . + {title: "", waitingForInput: true} else . end)' "$T/list.json" > "$T/blank.json"
export STUB_LIST="$T/blank.json"
run merge "bad main" --tell id-busy
expect_rc "an untitled waiting thread is exit 4" 4
said "it is named by its id" "not reached: id-busy"

echo "-- a stop with no record is not read"
fresh
mkdir -p "$HOME/.himmel/state/line"
: > "$HOME/.himmel/state/line/stops"
run pr 7 "wrong head"
expect_rc "no record is exit 4" 4
run status
expect_rc "status is non-zero without a record" 1
said "status says why" "nobody was told: this stop has no record"

echo "-- a lift that broke off with the file moved aside"
fresh
run pr 7 "wrong head"
mv "$CP/off.pr-7" "$CP/.lifting.off.pr-7"
run status
expect_rc "status is non-zero with a stop left aside" 1
said "status names it" "NOT in force: off.pr-7, moved aside by a lift"
refute "status does not say nothing is in force" grep -qF "no stop is in force" "$T/out"
T3_THREAD_ID=id-other run pr 7 "bad tests"
check "a new stop puts it back first" test "$(grep -c '^setter=' "$CP/off.pr-7")" = 2
check "nothing is left aside" test ! -e "$CP/.lifting.off.pr-7"
fresh
run pr 7 "wrong head"
mv "$CP/off.pr-7" "$CP/.lifting.off.pr-7"
T3_THREAD_ID=id-other run off pr 7
expect_rc "the next lift still needs a reason" 1
check "and it put the hold back" held merge pr-7
mv "$CP/off.pr-7" "$CP/.lifting.off.pr-7"
run off pr 7
expect_rc "the setter's lift then finishes" 0
check "open, nothing left aside" test ! -e "$CP/off.pr-7" -a ! -e "$CP/.lifting.off.pr-7"

echo "-- a file with no open entry"
fresh
run pr 7 "wrong head"
sed -n 's/^id=/lifted=/p' "$CP/off.pr-7" > "$T/lifted"
cat "$T/lifted" >> "$CP/off.pr-7"
run status
expect_rc "status is non-zero for a file without an open entry" 1
said "status says so" "in force: off.pr-7, no open entry"
run off pr 7
expect_rc "it opens only with a reason" 1
run off pr 7 "the lift broke off"
expect_rc "with a reason it opens" 0
check "file gone" test ! -e "$CP/off.pr-7"

echo "-- two setters without a thread id"
fresh
T3_THREAD_ID="" run pr 7 "one"
T3_THREAD_ID="" run pr 7 "two"
T3_THREAD_ID="" run off pr 7
expect_rc "without a reason it is refused" 1
said "the first stop is named" ": one"
said "the second stop is named" ": two"

echo "-- a touch while the notices are being sent"
fresh
STUB_TOUCH="$CP/off.merge" run merge "bad main" --tell idle-one
run off merge
expect_rc "a file touched during the send needs a reason" 1
check "it stays" test -e "$CP/off.merge"

echo "-- a lifted entry is no longer waited for"
fresh
run pr 7 "one" --tell busy-one
T3_THREAD_ID=id-other run pr 7 "two" --tell idle-one
run off pr 7
run status
expect_rc "status is zero once the unread stop is lifted" 0
refute "its thread is not listed" grep -qF "busy-one" "$T/out"
said "the other stop still is" "read         idle-one (id-idle)"

echo "-- a ticket lift that broke off before removing"
fresh
run ticket DEMO-1 "scope wrong"
for n in 7 8; do
    sed -n 's/^id=/lifted=/p' "$CP/off.pr-$n" > "$T/lifted"
    cat "$T/lifted" >> "$CP/off.pr-$n"
done
run off ticket DEMO-1
expect_rc "it needs a reason" 1
run off ticket DEMO-1 "the lift broke off"
expect_rc "the ticket lift finishes" 0
check "both PRs open" test ! -e "$CP/off.pr-7" -a ! -e "$CP/off.pr-8"

echo "-- usage"
fresh
run merge
expect_rc "a stop without a reason is refused" 2
run pr x "r"
expect_rc "a non-number PR is refused" 2
refute "nothing created by refused calls" test -d "$CP"

echo "-- old chief-kit/stop.sh forwards to scripts/handover/stop.sh"
fresh
STOP="$HERE/stop.sh" run pr 7 "via old path"
expect_rc "old path sets a stop through the forwarder" 0
check "old path creates off.pr-7" test -f "$CP/off.pr-7"
STOP="$HERE/stop.sh" run off pr 7
expect_rc "old path lifts the stop through the forwarder" 0
check "old path removes off.pr-7" test ! -e "$CP/off.pr-7"
mkdir -p "$T/fwd/chief-kit"
cp "$HERE/stop.sh" "$T/fwd/chief-kit/stop.sh"
printf '%s\n' 'printf "here=%s|forwarded:%s" "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" "$#"; printf "|%s" "$@"; exit 7' > "$T/fwd/stop.sh"
fwd_real="$(cd -P "$T/fwd" && pwd -P)"
fwd_out="$(bash "$T/fwd/chief-kit/stop.sh" a 'b c' 2>&1)"; fwd_rc=$?
check "chief-kit/stop.sh forwards arguments and exit to ../stop.sh" test "$fwd_rc" = 7 -a "$fwd_out" = "here=$fwd_real|forwarded:2|a|b c"
ln -s "$T/fwd/chief-kit" "$T/kit-link"
fwd_out="$(bash "$T/kit-link/stop.sh" a 'b c' 2>&1)"; fwd_rc=$?
check "chief-kit/stop.sh resolves ../stop.sh physically through a symlinked chief-kit" test "$fwd_rc" = 7 -a "$fwd_out" = "here=$fwd_real|forwarded:2|a|b c"

echo "passed $PASS failed $FAIL"
[ "$FAIL" = 0 ]
