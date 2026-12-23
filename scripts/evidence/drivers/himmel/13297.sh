#!/usr/bin/env bash
# evidence: Splitting the launcher's test file loses no case: the test runner lists every one of the 227 case names of the unsplit file, repeats included, from the claude-api*.test.mjs files, and the comparison fails when one case is removed from a copy.
# verify: refactor
# mutate: scripts/api-lane/claude-api-chain.test.mjs::const test = shard(nodeTest);
# not-shown: the case bodies (run by test-claude-api.sh) and the run times; the listing swaps each body for a no-op (https://nodejs.org/api/module.html#moduleregisterhooksoptions)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/api-lane/claude-api.test.mjs ] || fail "no launcher test file at this ref"
unset CLAUDE_API_TEST_PART
work="$(mktemp -d "${TMPDIR:?}/ev-13297.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT

cat >"$work/list-hook.mjs" <<'EOF'
import { registerHooks } from 'node:module';
const stub = `data:text/javascript,import { test as real } from 'node:test'; export const test = (name) => { real(name, () => {}); };`;
registerHooks({ resolve: (specifier, context, next) =>
  specifier === 'node:test' && !context.parentURL?.startsWith('data:') ? { url: stub, shortCircuit: true } : next(specifier, context) });
EOF

list() {
    local f
    : >"$work/tap"
    for f in "$1"/claude-api*.test.mjs; do
        HOME="$work" node --import "$work/list-hook.mjs" --test-reporter=tap "$f" >>"$work/tap" 2>"$work/err" \
            || { cat "$work/err" >&2; return 1; }
    done
    sed -n 's/^ok [0-9]* - //p' "$work/tap" | sed 's/ # SKIP.*$//' | LC_ALL=C sort
}

cat >"$work/pinned.raw" <<'PINNED'
managed API pause precedes credit, fallback and cap overrides
managed funded API commits exact ownership and releases it on a terminal call
managed API reservation racing pause in another chief refuses before the call
managed API commitment is visible to pause until its terminal call is reaped
an API call from inside a live managed worker joins its attempt and leaves it live
a managed API call stopped by TERM mid-call leaves no attempt, no slot and a quiescent pause
a managed API call that ignores TERM and has a subprocess is ended by the KILL and leaves nothing behind
a managed API call stopped by TERM with a process of its tree that stays in the table leaves the attempt unknown
funded API account proceeds while the native bank is exhausted; child sees an isolated env
the launch record carries branch, head and PR; absent keys are empty and null
judge j2229c: the harness hand-off names (LQ_API_*) never reach claude
a refused call (an invalid account) sends one alert and re-runs the prompt once on the subscription, native auth, no key
a credit-low answer (exit 6) alerts once and falls back; the API row and the fallback row are both recorded
a failed call alerts once and falls back; a failing fallback returns its own code
a budget-capped judge call alerts the chief inbox and does not page the operator
with no HIMMEL_CONSOLE_NAME the newest armed chief gets the call-failed alert
a named chief whose waiter exited on a non-wake reason, or whose wait file has no state, cannot swallow the alert
the freshest heartbeat is skipped when its waiter exited: the alert goes to the armed chief, or pages the operator
a waiter that exited on a wake reason is still armed and takes the alert
a named chief whose waiter heartbeat is stale cannot swallow the alert: it pages the operator
a stale named chief hands the alert to a fresh armed chief instead of paging the operator
a call-failed alert with no chief inbox still pages the operator
an operator-actionable failure (credit gone, key rejected) pages the operator even with a chief inbox
every account out of credit still pages the operator, chief inbox present
the alert-routing tests give the same answer when the caller TMPDIR is outside the guard scratch
a call granted Edit, Write or Bash re-runs only after a refusal before any request; a run that started is never replayed
a TERM to the launcher after its call ended is a caller stop: no alert, no subscription replay, even read-only
a stop that lands while the alert is sent ends the failure path before the fallback runs
the call watchdog ending a hung read-only call is a failed call: one alert, one subscription re-run
a subscription preflight refusal runs no fallback, the alert names it and the original code stands
one alert per kind and class per hour; a new class or an hour later alerts again
a failed alert send writes no stamp, so the next failure inside the hour alerts again
HIMMEL_API_FALLBACK=off still alerts but runs no fallback; a malformed request never falls back
HIMMEL_API_FALLBACK unset or any value but on is off: no fallback, no sub-fallback row; on still runs it
an alert goes to the operator chat in access.json as the api-lane-alert kind, and a chat id in .env is never read
an alert with no operator chat is never dropped silently: stderr, one undelivered row, no stamp, the next failure alerts again
a stdin prompt whose API call failed is replayed byte for byte on the subscription fallback
the scratch prompt file is gone after success, a refusal before and after the buffer, and an ordinary failure
a stdin prompt on a Bash-granted call that ran is still never replayed; a prompt in argv is untouched
an argv prompt with a closed stdin still starts the call
a terminal on stdin with no argv prompt is refused with no fallback and no scratch file
a stdin prompt over 8 MiB is refused with no call, no fallback and no scratch file; 8 MiB itself is kept
a stdin prompt whose scratch file vanishes after the size check still reaches the call
a stdin prompt whose scratch file vanishes after the size check is still replayed by the fallback
a launcher stopped while it buffers a stdin prompt removes the scratch file
a timer subshell is only ever signalled uncatchably, so it cannot run the launcher cleanup
a launcher stopped during the subscription fallback still writes the fallback launch record
a stdin that never closes is cut at the call timeout, refused with no fallback, and leaves no scratch file
the scratch prompt file is gone after the launcher is terminated mid-call
a caller with no HIMMEL_API_TOOLS gets no tools (tool-free default, no --allowedTools, no MCP)
an opted-in caller gets exactly the named set; the full set is reachable only by naming it
HIMMEL_API_TOOLS=<empty> runs the call tool-free (no --allowedTools, empty --tools)
HIMMEL_API_TOOLS narrows to a subset of the default grant
HIMMEL_API_TOOLS can never widen the grant: an unknown, wider or blank entry is refused before any launch
a lane call from inside a Claude Code session drops the session markers, so it bills as -p/Agent SDK usage
source metadata is preserved in the secret-free launch record
a reading of zero left is our estimate, not a block: the named account runs and the API credit answer decides
no automatic A/B rotation: a named A with zero left runs on A and B stays untouched
absent key and selector/credential mismatch refuse before any spawn
conflicting provider (bedrock flag) refuses
conflicting provider (vertex flag) refuses
conflicting provider (auth token) refuses
conflicting provider (openrouter lane) refuses
lane is OFF without the opt-in and invalid accounts refuse
argument policy: print only, no bg/cloud/bypass, explicit mode, model and budget
unverified completion keeps the full reservation as unknown
judge: bypass flags in any spelling and caller-supplied tool/settings/mcp flags are refused
only allowlisted caller flags pass; an unknown, attached or clustered flag is refused with no spawn or reservation
--effort, in both spellings, and the positional prompt still pass
--append-system-prompt-file, in both spellings, takes a readable regular file and reaches claude unchanged
--append-system-prompt-file refuses anything but a readable regular file, with no spawn or reservation
--model and --permission-mode refuse dash-led values and the mode is an allowlist, in both spellings
the exact argv shape scripts/eval/lane-quality/run.sh sends still passes
an argument terminator is refused so the enforced options stay options
a cost above the reservation is recorded as overrun, never as settled
model and job id with JSON-unsafe characters refuse before any spawn
a retired or unlisted model exits 2 naming the current one, with no spawn, no reservation and no subscription fallback
a current model id and the opus alias pass the model gate and reach the call
with enforce_budget on, a budget above the available credit refuses at reservation
by default a budget above the available credit and past our own cap still runs: only the provider refuses for credit
a non-API child is stripped of the key and every lane selector
measure-credit reads the key from a file, refreshes the snapshot and prints only outcome and cost
with no key in the caller env the launcher reads key-<account>.env beside the ledger, child env only
a key file readable by others, or none at all, refuses before any reservation or spawn
HIMMEL_API_ACCOUNT=auto spends the earliest-expiring grant first, never past its cap
auto routing launches on a snapshot older than 24 h and warns
auto routing launches with no snapshot file at all, inside the caps
auto routing goes on past the bank gate when the old reading and the ledger leave no room
with enforce_budget on, a caller-set optional flag does not widen the cap: an explicit account over our own cap still refuses
a lane-off refusal never takes the subscription fallback, whatever the kind
a refusal alerts for the eval kind only: a critic kind or a lane off by design sends none
a critic call never takes the subscription fallback, for a refusal or a failed call
a credit-refused auto call marks the account and the same call runs again on the next account
a stdin prompt is replayed to the rotated call
rotation stops after one pass: every account credit-refused exits 6 with one alert and one fallback decision
rotation skips an account already marked exhausted: with the only other account marked, the fallback follows
rotation never fires for a named account or a call granted Edit, Write or Bash
a tool-granted auto call refused for credit at its first request rotates through A and B and runs on C
a tool-granted auto call refused by every account at its first request exits 6 after A, B, C and D, never on the subscription
a tool-granted auto call refused for credit after it already ran several turns never rotates
a caller cannot widen the route through the tried list: a malformed list is ignored, a full one refuses
a credit-too-low result exits 6, the non-retryable code, and the launch record names it exhausted
an invalid-key result flags the account, exits 6 and the next auto pick skips it
a plain failure that is neither rejection keeps the call exit code
a failed call whose permission denials quote the phrase, but whose result does not, is not a rejection
a successful call whose result text mentions an invalid API key is not a rejection
auto routing refuses a caller-supplied key, which cannot follow the pick
a Console refresh does not count already-billed ledger spend twice
the key reaches claude through the environment only, never through any argv
a refresh while the Console lags a fresh settlement still counts that settlement
a refresh holds the ledger lock and refuses while another writer has it
a refresh takes the ledger lock before it reads the snapshot
the child never sees the Admin API org keys
the api lane has no concurrency cap of its own: the 11th and the 20th held calls are admitted, and a call with no credit is still refused
a grant date that does not exist on the calendar is refused, not rolled over
the launcher moves per-machine prompt sections out of the cached system prompt
the main-conversation cache TTL is 5m by default, 1h on request, and a caller CLAUDE_CODE_PROMPT_CACHE_TTL never wins
a cache TTL or run kind outside the allowlist refuses before any spawn
the launch record carries kind, TTL and the usage split so a hit rate can be read back
a result without a usage object records null token counts, never zeros
cache-report prints a per-kind hit rate and picks the TTL from the measured gaps
cache-report gives no group to a native release judge row
a call that exits non-zero settles its reservation instead of leaving it open
a call killed by a signal settles its reservation too
a launcher terminated mid-call stops the call and settles its reservation
a call that outruns the call timeout is stopped, even one ignoring TERM, and settles
HIMMEL_API_ACCOUNT=C with a graphify kind runs one stubbed call and bills the ledger row to C
an explicit account C call runs for any kind, like A and B
auto routes every kind of the himmel repo through the default order
auto with the graphify kind from another repo is refused before any spawn
the graph shim runs the lane from a scratch directory: the repo it judged rides in HIMMEL_API_AUTO_REPO_DIR
a decision-525 policy refusal sends no alert, writes no stamp, runs no fallback and leaves one policy record
an eval-kind refusal (not the policy one) still alerts, and a graph-pass call failure still alerts
auto ranks account C like A and B
account C refuses a wrong key id and a key file that is not mode 600
HIMMEL_API_ACCOUNT=D runs one stubbed call on key-D.env and bills the ledger row to D
auto ranks account D like A, B and C
a graph role map naming D walks D on auto
a refusal that names the key shows only its last 4 characters
a rejected key names the account and the key by its last 4 characters only
judge mapped to B picks B; with the map removed the same call uses the default order
critic mapped to B picks B; with the map removed the same call uses the default order
a critic call under auto from a temp directory with no role entry reaches the account chooser
an unknown kind under auto uses the default account order
a critic call under auto with a broken role map is still refused and never falls back
a role mapped to B whose fresh reading has no room runs on B by default, and A is never used
with enforce_budget on, a role mapped to B whose fresh reading has no room is refused, and A is never used
a partial map narrows graphify by its live entry and ignores the broken judge entry; money commands still answer
judge:[B,E] routes to B and says the entry was kept as [B]
an invalid map: eval and graphify both refuse on the broken map
a mapped judge from another repo is refused-policy: the map never widens the repo
a named account never reads the role map
a kind that is not a role (constructor, probe, other) uses the default order although the map is valid
with no roles.json an auto graphify call still picks over all accounts and eval uses the default order
K4: a graphify invalid-key answer on A tags A and sends one graph-key-A alert; an accepted call clears the tag and the sentinel
K4 sub-row: a judge call accepted on A clears the sentinel a graphify rejection raised, so the next rejection sends again
K4b: a credit-too-low answer marks exhausted only: no key tag, no graph-key alert, and a planted sentinel survives the next accepted call
K4c: a judge invalid-key answer tags A and sends no graph-key alert
K5 and K5b: a broken role map refuses an auto graphify call before any spawn, with no policy record, no fallback and no alert; C91 stays OK
10425: an unknown balance (no snapshot, BANK-UNKNOWN) is not a block: the call runs on the named account
10425: a stale balance (BANK-STALE) is not a block: the call runs on the named account
10425: a locked ledger refuses under its own name, and the alert says ledger-locked, never a bare BANK-UNKNOWN
10425: a later successful call clears an older exhaustion mark
10425: our own cap never blocks by default; with enforce_budget on it refuses before any call and names it
Uj5606a: a preflight that exits nonzero with no output (seam guard exit 96) refuses, and no claude runs
Uj5606a: a preflight that prints no known verdict refuses; a printed BANK-STALE still proceeds
a chain calls the accounts in the order it names, whatever the account in the environment says
a chain stops at the first account that answers and walks on past a credit-exhausted or rejected one
a chain ending in sub runs the call on the subscription once its accounts are spent, with HIMMEL_API_FALLBACK unset
a chain without sub never takes the subscription, even with HIMMEL_API_FALLBACK=on
a user with no API account and the chain sub gets the answer from the subscription, with the lane off and no key
the chain sub replays a stdin prompt on the subscription
a malformed chain is refused before any call and never takes the subscription
a chain with a caller ANTHROPIC_API_KEY fails closed: no account is tried and the subscription never runs
an explicit HIMMEL_API_FALLBACK=off wins over a chain ending in sub
a chain naming sub is refused for a judge, critic or eval call, whatever else it holds
operator opt-in allows judge, critic and eval to use sub only after both API providers refuse
with the station grant a judge, critic or eval chain walks the API accounts first and never reaches sub while one answers
with the station grant a judge, critic or eval chain of sub alone runs on the subscription with no API account tried
a local refusal of one chain account moves on to the next paid account and never reaches sub while one is left
a provider refusal of the first account and a local refusal of the second still reach sub with the operator switch on
when every paid account of the chain refuses locally, the operator switch lets the chain reach sub and without it the call is refused
a caller-controlled node on PATH cannot grant subscription fallback
an exported command function cannot grant station fallback
a granted A,B,sub chain retries both marked accounts on the next call
explicit fallback off wins over a granted chain ending in sub
operator opt-in keeps later API accounts available when an earlier account has no budget room
operator opt-in does not treat an unrelated failure quoting a provider refusal as a rejection
a budget skip between provider refusals keeps the remaining API account available and sub ineligible
a later attempted account does not record exhaustion for an unrelated error quoting a provider refusal
with no chain, a judge or eval call takes the subscription only with the station grant; another kind keeps HIMMEL_API_FALLBACK=on
a judge A,B,sub chain with A marked and B unmarked reaches sub after both providers refuse only with the station grant
a caller-supplied NODE_OPTIONS preload cannot grant subscription fallback, with or without a chain
scrub stubs: a tool-free call whose scratch directory falls inside the checkout leaves none either
a relative or leading-hyphen TMPDIR falls back to the system temp directory
scrub stubs: nothing is removed when git cannot say whether the file is tracked
scrub stubs: a tool-free call from a git checkout runs outside it and leaves no package.json
scrub stubs: a tool-granted call runs in the checkout and its stub is removed, on success and on failure
scrub stubs: a package.json that was there before the call, tracked or empty, is never removed
scrub stubs: the subscription fallback leaves none either, tool-free or tool-granted
probe mode refuses a budget over 0.020 before any call, reservation, alert or fallback
probe mode refuses another model before any call, reservation, alert or fallback
probe mode refuses a tool grant before any call, reservation, alert or fallback
probe mode refuses auto routing before any call, reservation, alert or fallback
probe mode refuses a fallback opt-in before any call, reservation, alert or fallback
probe mode refuses an effort before any call, reservation, alert or fallback
probe mode refuses a run with no reservation, and reads options rather than prompt words
kind=probe without a reserved run is only a label, as measure-credit uses it
R8: a malformed HIMMEL_API_PROOF tag is refused-allowance before the reader runs, with no alert, no fallback and no call
R9: an absent, unreadable or failing reader is refused-allowance and nothing is spawned
R10: a caller ANTHROPIC_API_KEY on a tagged call is refused allowance-caller-key
R11: a tagged call reserves under the proof job id with the mapped flags, runs, settles, and prints proof spend
R12: with the default roster and the real reader a tagged call on a host with no allowance row is refused and nothing is spawned
R13: every non-PROCEED tagged reserve is refused-allowance with no alert stamp and no fallback, even with HIMMEL_API_FALLBACK=on
R14: a job id already carrying the proof prefix is not prefixed twice, and a bare one is prefixed once
P-3: the spawned claude and strip-env.sh carry no proof tag, chief tag or reader seam
P-4: a ledger that never saw the version, with the reader showing rows, is refused unseeded
P-14: a reader chain shorter than the ledger anchor is refused as shrunk
a reader chain that rewrote an earlier row but kept the row count and last id is refused as rewritten, with no spawn
a reader answer with no chain digest, a short one or a malformed one is allowance-reader-failed and nothing runs
proof spend settled before a cycle rollover still counts against the allowance for the next tagged call
P-16: spend books across calls and the call that would pass the allowance is refused without a spawn
R21: with the isolated VM account, the real reader on the default roster is the only reader a tagged call trusts
R22: a copy of the default roster whose ledger lives in the default state directory is the default roster, so a moved reader is not run
R23: a symlink to the default roster is the default roster, so a moved reader is not run
R24: a fixture roster outside the default state directory still takes the moved reader
R25: a caller GIT_DIR or GIT_COMMON_DIR cannot point the reader at another checkout
PINNED
LC_ALL=C sort "$work/pinned.raw" >"$work/pinned"

echo "1. the case names the runner lists at this ref"
list scripts/api-lane >"$work/here" || fail "the runner could not list the cases"
for f in scripts/api-lane/claude-api*.test.mjs; do echo "   $f"; done
echo "   listed: $(wc -l <"$work/here" | tr -d ' '), pinned from the unsplit file: $(wc -l <"$work/pinned" | tr -d ' ')"

echo "2. every pinned name is still listed, as many times as before"
lost="$(LC_ALL=C comm -23 "$work/pinned" "$work/here")"
[ -z "$lost" ] || { printf '%s\n' "$lost" | head -5; fail "case names are missing"; }
echo "   missing: 0, added since: $(LC_ALL=C comm -13 "$work/pinned" "$work/here" | wc -l | tr -d ' ')"

echo "3. the same comparison on a copy with one case removed"
mkdir -p "$work/copy/scripts"
cp -R scripts/api-lane scripts/lib scripts/models "$work/copy/scripts/" || fail "no copy"
victim="test('a grant date that does not exist on the calendar is refused, not rolled over'"
file="$(grep -lF "$victim" "$work"/copy/scripts/api-lane/claude-api*.test.mjs)" || fail "the case to remove was not found"
awk -v start="$victim" 'index($0, start) == 1 { skip = 1 } !skip { print } skip && /^}\);$/ { skip = 0 }' "$file" >"$work/cut" || fail "cut failed"
cp "$work/cut" "$file"
list "$work/copy/scripts/api-lane" >"$work/there" || fail "the runner could not list the copy"
gone="$(LC_ALL=C comm -23 "$work/pinned" "$work/there")"
echo "   missing from the copy: $gone"
[ "$gone" = "a grant date that does not exist on the calendar is refused, not rolled over" ] || fail "the removed case was not reported"
echo "EVIDENCE-CLAIM holds"
