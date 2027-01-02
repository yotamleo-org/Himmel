#!/usr/bin/env bash
set -uo pipefail
unset T3CODE_THREAD_ID

HOOKS="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HOOKS/../.." && pwd)"
HOOK="$HOOKS/stop-chief-ask-mirror.sh"
QUEUE="$HOOKS/stop-queue.mjs"
for t in jq node python3; do
    command -v "$t" >/dev/null 2>&1 || { echo "SKIP: no $t on PATH"; exit 0; }
done
if ! command -v sha256sum >/dev/null 2>&1 && ! command -v shasum >/dev/null 2>&1; then
    echo "SKIP: no sha256 tool on PATH"; exit 0
fi

pass=0; fail=0
check() {
    if [ "$2" = "$3" ]; then pass=$((pass+1)); printf '  ok   %s\n' "$1"
    else fail=$((fail+1)); printf '  FAIL %s\n       got:  %s\n       want: %s\n' "$1" "$2" "$3"; fi
}
digest_of() {
    if command -v sha256sum >/dev/null 2>&1; then printf '%s' "$1" | sha256sum | cut -d' ' -f1
    else printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1; fi
}

TMP="$(mktemp -d "${TMPDIR:-/tmp}/test-stop-chief-ask-mirror.XXXXXX")" || exit 1
TMP="$(cd "$TMP" && pwd -P)"
cleanup() {
    if [ -d "$HIMMEL_STOP_QUEUE_DIR/worker.lock" ]; then
        local p; p="$(cat "$HIMMEL_STOP_QUEUE_DIR/worker.lock/pid" 2>/dev/null)"
        [ -n "$p" ] && kill "$p" 2>/dev/null
    fi
    find "$TMP" -depth -mindepth 1 \( -type f -o -type l \) -exec rm -f {} + 2>/dev/null
    find "$TMP" -depth -type d -exec rmdir {} + 2>/dev/null
}
trap cleanup EXIT

export HIMMEL_STOP_QUEUE_DIR="$TMP/queue"
export HANDOVER_DIR="$TMP/handover" XDG_RUNTIME_DIR="$TMP/xdg"
mkdir -p "$HANDOVER_DIR/.locks/queue" "$XDG_RUNTIME_DIR/himmel-queue-lock" "$HIMMEL_STOP_QUEUE_DIR"

CHIEF_DOC="$HANDOVER_DIR/FIX-nextleg-chief.md"
printf 'chief doc\n' > "$CHIEF_DOC"
mkdir -p "$HANDOVER_DIR/.locks/queue/FIX-nextleg-chief.lock"
printf '{"handover":"%s"}\n' "$CHIEF_DOC" > "$HANDOVER_DIR/.locks/queue/FIX-nextleg-chief.lock/owner.json"
: > "$XDG_RUNTIME_DIR/himmel-queue-lock/$(digest_of "chief-sid|$CHIEF_DOC").tok"

CALLS="$TMP/calls.log"
STUB="$TMP/route-stub.sh"
cat > "$STUB" <<'EOF'
#!/usr/bin/env bash
flat="$(printf '%s' "$*" | tr '\n' ' ')"
printf '%s|bridge=%s|access=%s\n' "$flat" "${BRIDGE_ROOT:-}" "${TELEGRAM_ACCESS_PATH:-}" >> "$ASK_MIRROR_TEST_CALLS"
[ -n "${STUB_SLEEP:-}" ] && sleep "$STUB_SLEEP"
echo escalate
EOF
chmod +x "$STUB"
OWE_STUB="$TMP/owe-stub.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$OWE_STUB"; chmod +x "$OWE_STUB"
export ASK_MIRROR_ROUTE="$STUB" ASK_MIRROR_OWE="$OWE_STUB" ASK_MIRROR_TEST_CALLS="$CALLS"
export HIMMEL_STOP_QUEUE_ENV_EXTRA="ASK_MIRROR_ROUTE,ASK_MIRROR_OWE,ASK_MIRROR_TEST_CALLS,STUB_SLEEP"
export BRIDGE_ROOT="$TMP/bridge-row" TELEGRAM_ACCESS_PATH="$TMP/access-row.json"

: > "$CALLS"
ncalls() { if [ -s "$CALLS" ]; then wc -l < "$CALLS" | tr -d ' '; else echo 0; fi; }
queue_rows() { cat "$HIMMEL_STOP_QUEUE_DIR/queue.jsonl" 2>/dev/null | grep -c 'chief-ask-mirror-' || true; }
wait_calls() {
    local i=0
    while [ "$i" -lt 100 ]; do
        [ "$(ncalls)" -ge "$1" ] && return 0
        sleep 0.2; i=$((i+1))
    done
    return 1
}
fixture() { jq -cn --arg s "$1" --arg m "$2" '{session_id:$s, hook_event_name:"Stop", stop_hook_active:false, last_assistant_message:$m}' > "$3"; }
run_hook() {
    HOUT="$(node "$HOOKS/session-entry.mjs" "$HOOK" < "$1" 2>/dev/null)"; HRC=$?  # read-sink-ok: every caller passes a payload file this suite wrote under its own mktemp dir
}

if [ ! -f "$HOOK" ]; then
    check "hook exists" "missing" "present"
    printf '\nstop-chief-ask-mirror: %s passed, %s failed\n' "$pass" "$fail"
    exit 1
fi

queue_status() { node "$QUEUE" status 2>/dev/null; }
wait_status() {
    local i=0 out
    while [ "$i" -lt 150 ]; do
        out="$(queue_status)"
        case "$out" in *"$1"*) return 0 ;; esac
        sleep 0.2; i=$((i+1))
    done
    return 1
}

echo "R1: a chief reply with an ask reaches ask-mirror.sh with the session paths"
fixture chief-sid $'Status: done.\n\nNeeds you: approve the restart.\nReply yes.' "$TMP/p1.json"
run_hook "$TMP/p1.json"
check "R1 rc 0" "$HRC" "0"
check "R1 stdout empty" "$HOUT" ""
wait_calls 1
check "R1 one route call" "$(ncalls)" "1"
check "R1 call is a chief-ask to operator with the ask" "$(head -1 "$CALLS" | cut -d'|' -f1 | sed -E 's/ask-[0-9a-f]{16}/ask-K/')" \
    "reply --chief FIX-nextleg-chief --owed ask-K --doc $CHIEF_DOC --kind chief-ask operator Needs you: approve the restart. Reply yes."
check "R1 the job saw BRIDGE_ROOT and TELEGRAM_ACCESS_PATH" "$(head -1 "$CALLS" | cut -d'|' -f2-3)" \
    "bridge=$BRIDGE_ROOT|access=$TELEGRAM_ACCESS_PATH"
wait_status 'worker: idle'; check "R1 the job finished" "$?" "0"

echo "R1b: a reply that cannot be read is named"
printf '{broken' > "$TMP/p1b.json"
HERR="$(bash "$HOOK" < "$TMP/p1b.json" 2>&1 >/dev/null)"; HRC=$?
check "R1b rc 0" "$HRC" "0"
case "$HERR" in *"the reply could not be read"*) HERR=named ;; esac
check "R1b the error output names it" "$HERR" "named"

echo "R2: a reply without Needs you: writes no queue entry"
before="$(queue_rows)"
fixture chief-sid "All merged. Waiting on two workers." "$TMP/p2.json"
run_hook "$TMP/p2.json"
check "R2 rc 0" "$HRC" "0"
check "R2 stdout empty" "$HOUT" ""
check "R2 no new queue row" "$(queue_rows)" "$before"
check "R2 no pending entry" "$(find "$HIMMEL_STOP_QUEUE_DIR/entries" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"

echo "R3: the hook returns before a slow post ends"
: > "$CALLS"
export STUB_SLEEP=8
fixture chief-sid "Needs you: slow one." "$TMP/p3.json"
t0=$SECONDS
run_hook "$TMP/p3.json"
elapsed=$((SECONDS - t0))
unset STUB_SLEEP
wait_calls 1
check "R3 rc 0" "$HRC" "0"
check "R3 stdout empty" "$HOUT" ""
check "R3 hook took under 3 s" "$([ "$elapsed" -lt 3 ] && echo yes || echo "no ($elapsed s)")" "yes"

echo "R4: two different ask replies queued behind a busy worker both run"
wait_status 'worker: idle'; check "R4 R3's slow job drained" "$?" "0"
: > "$CALLS"
RELEASE="$TMP/release"
node "$QUEUE" enqueue --key blocker -- bash -c "while [ ! -f '$RELEASE' ]; do sleep 0.2; done" < /dev/null >/dev/null 2>&1
wait_status 'UNFINISHED'; check "R4 the blocker holds the worker" "$?" "0"
fixture chief-sid "Needs you: first ask." "$TMP/p4a.json"
fixture chief-sid "Needs you: second ask." "$TMP/p4b.json"
run_hook "$TMP/p4a.json"; run_hook "$TMP/p4b.json"
check "R4 nothing ran while the blocker waited" "$(ncalls)" "0"
: > "$RELEASE"
wait_calls 2
check "R4 both asks reached the route" "$(ncalls)" "2"
rm -f "$RELEASE"
wait_status 'worker: idle'; check "R4 the queue drained" "$?" "0"

echo "R5: junk input exits 0, prints nothing, queues nothing"
n0="$(find "$HIMMEL_STOP_QUEUE_DIR/entries" -type f 2>/dev/null | wc -l | tr -d ' ')"
: > "$TMP/empty.json"
printf 'not json' > "$TMP/junk.json"
jq -cn '{session_id:"chief-sid", last_assistant_message:null}' > "$TMP/null.json"
jq -cn '{session_id:"chief-sid"}' > "$TMP/absent.json"
for f in empty junk null absent; do
    run_hook "$TMP/$f.json"
    check "R5 $f: rc 0 and no stdout" "$HRC|$HOUT" "0|"
done
check "R5 no entry written" "$(find "$HIMMEL_STOP_QUEUE_DIR/entries" -type f 2>/dev/null | wc -l | tr -d ' ')" "$n0"

echo "R6: wire-hook-bash --check passes and the script is not in EXPECTED_SCRIPT_ORDER"
(cd "$REPO" && node scripts/hooks/wire-hook-bash.mjs --check >/dev/null 2>&1); check "R6 --check passes" "$?" "0"
check "R6 no EXPECTED_SCRIPT_ORDER row" "$(grep -c 'stop-chief-ask-mirror' "$HOOKS/wire-hook-bash.mjs")" "0"

echo "R7: the Stop entry is wired in .claude/settings.json"
check "R7 a Stop group runs the hook" "$(jq -r '[.hooks.Stop[].hooks[].command | select(contains("stop-chief-ask-mirror.sh"))] | length' "$REPO/.claude/settings.json")" "1"

echo "R8: ask-mirror.sh's default budget plus 40 s fits the queue's job bound"
budget="$(sed -n 's/.*ASK_MIRROR_BUDGET_SEC:-\([0-9][0-9]*\)}.*/\1/p' "$REPO/scripts/handover/ask-mirror.sh" | head -1)"
bound="$(node --input-type=module -e "import { DEFAULT_JOB_TIMEOUT_MS } from '$QUEUE'; process.stdout.write(String(DEFAULT_JOB_TIMEOUT_MS / 1000));" 2>/dev/null)"
check "R8 both numbers read" "$([ -n "$budget" ] && [ -n "$bound" ] && echo yes || echo "no (budget='$budget' bound='$bound')")" "yes"
check "R8 default budget + 40 is at most the job bound" "$([ -n "$budget" ] && [ -n "$bound" ] && [ $((budget + 40)) -le "$bound" ] && echo yes || echo "no ($budget + 40 vs $bound)")" "yes"

echo "R9: only a marker at the start of a line queues a job"
wait_status 'worker: idle'; check "R9 the queue is idle" "$?" "0"
before="$(queue_rows)"
: > "$CALLS"
fixture chief-sid "Status: Needs you: R9 label." "$TMP/p9a.json"
run_hook "$TMP/p9a.json"
fixture chief-sid $'All merged.\n\nThe hook looks for the Needs you: marker at a line start.' "$TMP/p9b.json"
run_hook "$TMP/p9b.json"
check "R9 a marker named mid-line writes no queue row" "$(queue_rows)" "$before"
check "R9 a marker named mid-line leaves no pending entry" "$(find "$HIMMEL_STOP_QUEUE_DIR/entries" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
check "R9 a marker named mid-line reaches no route call" "$(ncalls)" "0"
n=0
for ask in "Needs you: R9 start." "5. Needs you: R9 numbered." "- Needs you: R9 bullet."; do
    n=$((n+1))
    wait_status 'worker: idle'
    : > "$CALLS"
    fixture chief-sid "$ask" "$TMP/p9c$n.json"
    run_hook "$TMP/p9c$n.json"
    wait_calls 1
    check "R9 control $n: '${ask%% R9*}' reaches the route" "$(ncalls)" "1"
done

echo "R10: a URL or code that follows the Needs you: line after a blank line is posted as its own message"
n=0
for want in "https://github.com/login/device" "ABCD-1234"; do
    n=$((n+1))
    wait_status 'worker: idle'
    : > "$CALLS"
    fixture chief-sid $'Status: VM is up.\n\nNeeds you: approve the GitHub sign-in for the test machine.\n\n'"$want"$'\n\nReply done.' "$TMP/p10$n.json"
    run_hook "$TMP/p10$n.json"
    wait_calls 2
    check "R10.$n two route calls, the ask then the follow-up" "$(ncalls)" "2"
    check "R10.$n the ask is first and holds no follow-up" "$(sed -n 1p "$CALLS" | cut -d'|' -f1 | sed -E 's/ask-[0-9a-f]{16}/ask-K/')" \
        "reply --chief FIX-nextleg-chief --owed ask-K --doc $CHIEF_DOC --kind chief-ask operator Needs you: approve the GitHub sign-in for the test machine."
    got="$(sed -n 2p "$CALLS" | cut -d'|' -f1 | sed -E 's/ask-[0-9a-f]{16}/ask-K/')"
    case "$want" in
        http*) exp="reply --chief FIX-nextleg-chief --owed ask-K-code --doc $CHIEF_DOC --kind chief-ask operator $want" ;;
        *) exp="reply --chief FIX-nextleg-chief --owed ask-K-code --doc $CHIEF_DOC --kind chief-ask operator \`\`\` $want \`\`\`" ;;
    esac
    check "R10.$n the follow-up is the second message" "$got" "$exp"
done

echo "R11: a T3 thread id reaches the queued job"
mkdir -p "$BRIDGE_ROOT/consoles"
project="$(basename "$(dirname "$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)")" | tr '[:upper:]' '[:lower:]')"
jq -cn --arg p "$project" '{project:$p, thread:"mcp:launch:live"}' > "$BRIDGE_ROOT/consoles/live-chief.json"
wait_status 'worker: idle'
: > "$CALLS"
fixture t3-sid "Needs you: R11 from a T3 chief." "$TMP/p11.json"
T3CODE_THREAD_ID=mcp:launch:live run_hook "$TMP/p11.json"
wait_calls 1
check "R11 the T3 chief's ask is posted for its thread" "$(head -1 "$CALLS" | cut -d'|' -f1)" \
    "reply --chief mcp:launch:live --kind chief-ask operator Needs you: R11 from a T3 chief."

echo "R12: the wired Stop entry runs for a T3 thread also when no terminal chief holds a lock"
wired="$(jq -r '.hooks.Stop[].hooks[].command | select(contains("stop-chief-ask-mirror.sh"))' "$REPO/.claude/settings.json")"
mkdir -p "$TMP/xdg-empty/himmel-queue-lock"
wired_run() { XDG_RUNTIME_DIR="$TMP/xdg-empty" CLAUDE_PROJECT_DIR="$REPO" sh -c "$wired" < "$1" >/dev/null 2>&1; }  # read-sink-ok: a payload file this suite wrote under its own mktemp dir
wait_status 'worker: idle'
: > "$CALLS"; before="$(queue_rows)"
fixture none-sid "Needs you: R12 no chief at all." "$TMP/p12a.json"
wired_run "$TMP/p12a.json"
check "R12 control: no lock and no T3 thread queues nothing" "$(queue_rows)" "$before"
fixture t3-sid "Needs you: R12 from a T3 chief." "$TMP/p12b.json"
T3CODE_THREAD_ID=mcp:launch:live wired_run "$TMP/p12b.json"
wait_calls 1
check "R12 the T3 chief's ask is posted" "$(head -1 "$CALLS" | cut -d'|' -f1)" \
    "reply --chief mcp:launch:live --kind chief-ask operator Needs you: R12 from a T3 chief."

printf '\nstop-chief-ask-mirror: %s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
