# The API lane: failure alert and subscription fallback

`scripts/api-lane/claude-api.sh` runs one print-mode `claude` call billed to an
API account (`HIMMEL_API_ACCOUNT=A|B|C|D|auto`; auto only from the himmel repo; any kind, by the role map or the default order) instead of the subscription. It is
OFF unless the launching shell sets `HIMMEL_API_LANE=on`; the one exception is the routed release judge, which sets it on itself
(`judgeApiEnv` in `scripts/jira/src/commands/release.ts`) whenever `judge` is mapped in `roles.json`, so mapping `judge` is what turns
the lane on for it, and only the operator may write that file. This page covers what
happens when a call on it fails. The launcher's header lists the
full argument and environment contract.

`auto` picks the account among those allowed; whether a feature runs at all is that
feature's own switch.

## Who uses it

| Caller | Default backend | How it reaches the API lane |
|---|---|---|
| `scripts/api-lane/judge-call.sh` | API lane | always (a chief's verdict question) |
| `scripts/api-lane/bulk-call.sh` | API lane | always |
| `jira release rm-run` (release manager) | none: the model judge is removed and the door places each request with no call | never: `rm-run` makes no model call |
| `scripts/cr/critic-first-pass.sh` (claude critic) | no standing row: the panel has no claude row, and the `claude_floor` critic (codex out of quota, with a loud alert from the panel) runs on the subscription, not the API lane; a claude row an adopter adds in `critics.local.json` is the only critic route here | provider `claude-api` for that adopter row; with the lane off, the refusal sends no alert (the lane is off by design) and the critic is skipped; a critic never runs on the subscription, for any refusal or failure; a policy refusal (exit 2 with the launcher's `claude-api: policy refusal:` line) makes the critic print `claude critic BROKE` and exit 1, never a clean skip |
| `scripts/graphify/graph-cadence.sh --semantic` | `claude-cli` when run bare; the scheduled `graph-publish-himmel` runner passes `claude-api` on auto | `GRAPH_CADENCE_SEMANTIC_BACKEND=claude-api` |
| `scripts/cleanup/steering-cull-cadence.sh` | `claude-cli` | `STEERING_CULL_BACKEND=claude-api`, or `arm --backend claude-api --api-account A\|B\|C\|D` |
| A live proof of one release version | none: a proof call is billed spend and never runs unless a signed allowance covers it | `HIMMEL_API_PROOF=<version>:<TICKET-KEY>` on a `claude-api.sh` call; see [Live-proof allowance](#live-proof-allowance) |

Both cadences default to the subscription (`claude-cli`) because every API
account (A, B, C and D) can run dry; the API lane is an explicit opt-in there.

## The failure path

A failed call still fails first, exactly as before: the refusal line
(`claude-api: refused: …`, exit 2), a managed fleet launch that was refused or
not committed (exit 10, before any request), a rejected account (exit 6, the
account is marked), or the call's own non-zero exit. A TERM, INT or HUP sent to the launcher
itself is its caller stopping it, for example `bulk-call.sh --cancel`, and sends
no alert and runs no fallback. During the call the launcher stops it, settles
it at what its transcript cost, writes its launch row and exits 143; once the call has ended it exits with its usual code, and a stop
that lands in the failure path ends that path too.
The call watchdog (`HIMMEL_API_CALL_TIMEOUT_S`) signals only the call, so a call
it stops is a failed call and takes the path below.

**What a call that did not end well costs.** Each call gets a `--session-id`. When it fails, times out or is
stopped, the launcher prices that session's own transcript (`model-price.mjs transcripts <dir> --session <id>
--format json`) and settles at that price, never above the reservation. A cost above zero that the call itself
reported comes first. The launch row says how: `stop_reason` (`ok`, `budget`, `exhausted`, `key_invalid`, `timeout`, `signal`,
`error`, `no-cost`), `cost_source` (`reported`, `transcript`, `partial` for a transcript of which something could
not be priced or read, `unpriced` when nothing in it could be, `unread` when stop signals kept the launcher from
reading the call's own result, `none`, `pricer-error`), `session_id`,
`reported_usd`, `transcript_usd`, `over_reservation_usd` (what a cap cut off), `unpriced_calls`, `malformed_calls`,
`unreadable_lines`, `server_tool_calls` (fees that the price does not hold) and `ledger_settle`. `ledger_settle:
refused` means that the ledger did not take the cost, also for a call that ended well; `capped` that a late settle took only the maximum; and `base` marks the two cases where only the row shows the
price or the reported cost: a `proof:` job, whose failures keep counting at their maximum, and a call that ended well with no cost,
which keeps its reservation until the sweep and then counts 0 in the ledger, although its row has the price. A job that the sweep released at zero takes one late settle from its own launcher.
A probe (`HIMMEL_PROBE_RUN`) is the exception: it gets no session id and is not priced, a failed one leaves its
reservation `unknown` with no mark on the row, and a stopped one writes no row.

A policy refusal is the one refusal that takes no part of it: a call asking for account
`auto` under a kind the limit does not allow (see [Accounts C and D, and auto routing](#accounts-c-and-d-and-auto-routing))
prints `claude-api: policy refusal: …` and exits 2, with no alert, no alert stamp and no
fallback, whatever `HIMMEL_API_FALLBACK` says. It means a caller regressed, so it leaves
one line in `policy-refusals.jsonl` in the alert directory (`HIMMEL_API_ALERT_DIR`, by
default the stamp directory below), and the doctor's `C91-api-policy-refusals` check prints
one WARN per kind and repo, with a count, for a refusal in the last 48 h.

The api lane refuses a call only on a real block, and the refusal and its alert name it:
its own admission limit (`api bank gate said SKIPPED-FLEET`), a ledger lock another holder
keeps (`ledger-locked-or-unwritable`, with the lock path, age and holder), an invalid config
or ledger, a duplicate or invalid job id, or an api preflight that exits nonzero (a seam-guard
denial or a crash) or prints no known verdict (`api bank gate said BANK-UNKNOWN`, with a line
before it saying which). No budget figure refuses or delays a call, named
or auto: an unknown, stale or low credit reading (`BANK-UNKNOWN`, `BANK-STALE`,
`SKIPPED-BANK` from the api preflight), a past reset date or a ledger estimate over the
account's cap is our estimate, not a block. The launcher prints a note and the call goes on;
the per-call budget bounds it and the API's own credit answer decides. A credit-exhausted
answer marks the account (see the exhausted marker below), and a later successful call on
that account clears the mark. A mark never refuses a named call; auto routing ranks
unmarked accounts first.

`"enforce_budget": true` at the top level of the roster `config.json` opts back into the
enforcing gate: there the cap (`over-cap`), the headroom check and a stale reading refuse
as before. It is off by default.

On a credit-exhausted answer (exit 6) to an auto-routed call, the launcher marks the account
and re-runs the same call on the next unmarked account the call may use, one pass over the
accounts (`HIMMEL_API_ROTATE_TRIED` carries the tried letters to the re-run and only narrows
the pool). Only a replayable call rotates: one with its prompt in argv or buffered from stdin
and no `Edit`, `Write` or `Bash` grant, unless the error envelope shows the provider refused the
call's first request (one turn, zero tokens, zero cost: nothing ran, so no file was touched).
A named account never rotates. When no unmarked
account is left, the failure path below runs as usual.

A reading entered by hand (`grant-snapshot.mjs <letter> <remaining-usd>`) is the truth for that
account: what is left is that figure minus the jobs started at or after the entry. A job still open at
the entry is not on the bill yet, so its reservation stays held, also after it finishes, until a later
reading. Jobs that had finished before the entry, and jobs with no start time, are not subtracted. A
reading already on record holds only the jobs that are still open. A pulled reading (`--pull`) stays
cautious: it never raises the figure and keeps subtracting the local spend since the last entered
reading that the cost report does not show yet.

A crashed ledger transaction can leave the lock directory behind. A waiter reclaims it only
when it is empty, older than the mutex reclaim age (60 seconds by default, `HIMMEL_API_LOCK_RECLAIM_S`,
decoupled from `HIMMEL_API_CALL_TIMEOUT_S` so a 24 hour batch timeout cannot wedge a crashed lock), and no recorded holder
(`<lock>.pid`, beside the lock) is running, whether the pid is dead or was never recorded (a
kill between the lock's `mkdir` and the pid write, or between the pid removal and the lock's
`rmdir`, records none). A lock with contents, a young lock or a running holder is never
touched and refuses by name after the lock wait. Reclaiming is serialised by a guard folder
named for that one lock (`<lock>.reclaim.<inode>-<mtime>.<n>`), which records its
holder the same way. A reclaimer killed
mid-way leaves its guard; once the guard meets the same rule, the next waiter takes `<n>+1`
instead of removing it, so a slow waiter never removes a newer guard, and the spent guards go
once the lock is gone. A crashed unnumbered `<lock>.reclaim` never blocks and is removed with
the lock.

Batch reservations (`reserve --kind batch --intent <digest>`) hold `maximum_usd` until explicitly
reconciled and are never zero-swept past `HIMMEL_API_CALL_TIMEOUT_S`, so a 24 hour batch can settle late
without an `already-settled` refusal. A duplicate unsettled `intent` is refused before any remote create,
and `operation --id <job_id> --operation <op_id>` records the provider operation name beside the reservation
immediately on create. Monthly grant-cycle rollover is explicit through `rollover --cycle <new_cycle_id>`
after the operator updates `config.json`: rolling over to the already-active cycle is a no-op
(`already-current`) when the account has no unresolved discrepancy, while advancing to a new cycle refuses
any account with unsettled jobs, an unresolved discrepancy, or a target cycle ID already archived in `prior_cycles`,
then archives the closed cycle's settled spend in `prior_cycles` and opens the new cycle cleanly; implicit
calendar edits still refuse with `identity-or-cycle-mismatch`.

For every other failure the launcher:

1. **Decides whether to fall back** (first match wins):

   | Condition | Decision |
   |---|---|
   | `HIMMEL_API_FALLBACK` is not exactly `on` (unset, empty, `off` or any other value) | no fallback |
   | the call is kind `critic` (any refusal or failure) | no fallback; the critic is skipped |
   | the lane is off (`HIMMEL_API_LANE` not `on`), any kind | no fallback: the caller chose the API, not the subscription |
   | the request itself was refused (bad argument, run kind, cache TTL, job id or tool grant) | no fallback |
   | the call was granted `Edit`, `Write` or `Bash` and ran (it may have half-done its edits; a rejected account can answer on a later turn) | no fallback; only a refusal before any request (exit 2) falls back |
   | the call is kind `judge` or `eval` with no granted chain ending in `sub`, and the station grant `api_lane.judge_subscription_fallback_ok` is not `true` (a `critic` call stays stricter: the row above refuses it even with the grant) | no fallback |
   | the native usage preflight says `PROCEED`, `BANK-STALE` or `BANK-UNKNOWN` | **runs the fallback** |
   | the preflight says `SKIPPED-BANK` or `SKIPPED-FLEET` (or nothing) | no fallback |

   The preflight is `scripts/lib/usage-preflight.sh` on the native lane, worker
   `sub-fallback:<kind>:<job>`, with every API-key variable removed.

2. **Sends one Telegram alert** through the bridge reply path
   (`chief-route.ts reply --kind api-lane-alert operator`, a monitor kind the
   router sends to the alerts chat), type `api-lane <class>`:

   ```text
   kind judge, account A, call-failed (exit 1): error_during_execution; fallback: off (HIMMEL_API_FALLBACK unset: default off)
   ```

   - The class is `refused`, `rejected` (exit 6) or `call-failed`.
   - **Who is told.** A `call-failed` alert (a per-call budget cap such as
     `error_max_budget_usd`, a call timeout, any other non-zero exit) is the chief's
     to handle, so it is one line, tagged `[api-lane call-failed]`, and no Telegram
     message. It goes to the live T3 chief first (`<bridge root>/consoles/live-chief.json`);
     when that send cannot be confirmed it pages the operator as below. Without a T3
     chief it goes to a chief's bridge inbox (`<bridge root>/consoles/<name>.md`).
     There, only a chief whose waiter heartbeat is under 30 minutes old and whose waiter has not exited counts as live (a waiter that exited on a
     `wake-` reason still does; a chief that has stopped leaves its inbox file
     behind, and that file takes no line once its waiter has exited on a
     non-`wake-` reason or its heartbeat has aged out; a wait file with no
     recognised `state=` takes none either). The inbox is `HIMMEL_CONSOLE_NAME`'s when that
     chief is live, else the live chief with the freshest heartbeat across every
     project; the launcher never creates an inbox. With no live chief it pages the
     operator as below, so an alert is never lost. A `rejected` alert (credit gone,
     or the key is invalid) and an eval `refused` alert need an operator act and
     still page the operator, whatever chief is live. The message class is
     `api-lane-call-failed` (`silent`) in `scripts/telegram/message-classes.json`.
   - **A refusal alerts for the eval only.** The API lane's own use is the eval
     (`HIMMEL_API_KIND=eval`). A `refused` call of any other kind (a critic, a
     judge, a bulk call, and a lane that is off by design) sends no alert: the
     launcher prints `claude-api: alert: none sent` on stderr and the refusal line
     stands. `rejected` and `call-failed` still alert for every kind.
   - The reason is one line of at most 200 characters. The key, any key the caller
     holds and anything shaped like `sk-ant-…` become `[key]`. The call's result
     text is never included.
   - At most one alert per run kind and class per hour. The stamp is written only
     after the sender exits 0, so a failed send does not mute the next failure.
     The stamp files live in `~/.himmel/state/api-lane-alerts/`.
   - The sender runs with every `ANTHROPIC_*`, `LQ_API_*` and
     `CLAUDE_CODE_OAUTH_TOKEN` variable removed. It names no chat: the
     operator chat comes from access.json and the router picks the group. A
     salus caller's line carries no content.
   - An alert is never dropped silently. With no operator chat in access.json,
     when the sender refuses the send (a test fixture or a test on the station),
     without `bun`, or when the sender fails (a timeout included), the launcher prints `claude-api: alert NOT delivered (<why>)` on stderr
     and appends one row to `undelivered.jsonl` in the alert directory (kind,
     class, exit code, the redacted reason and why; never a key or a chat id). It
     writes no stamp, so the next failure alerts again. The doctor's
     `C91-api-alert-undelivered` line counts the rows of the last 7 days; check
     the sender, then move the file aside to clear it.

3. **Runs the fallback**: the same prompt, once, as a subscription `claude -p`.
   - Same model, permission mode, tool grant, budget cap and effort, with
     `--output-format json`.
   - Native auth (`scripts/lib/native-auth-pin.sh`), every `HIMMEL_API_*` and
     `LQ_API_*` variable removed, and `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1`. The
     launch is refused if any API-key name or the key's value is still in its
     environment.
   - A prompt on stdin is kept in a mode-600 scratch file
     (`claude-api-prompt.*` under `TMPDIR`) that the API call reads and the
     fallback replays byte for byte; the file is removed on every trapped exit
     path. A terminal on stdin is refused, the read is cut at
     `HIMMEL_API_CALL_TIMEOUT_S` on every host, and a prompt over 8 MiB is
     refused with no fallback. A refusal before the prompt is
     buffered has not read stdin, so a piped prompt still reaches the fallback.
   - The fallback's stdout is the launcher's stdout, and its exit code replaces
     the API exit code. A caller sees an ordinary result (judge-call records the
     verdict, bulk-call writes `OK`) when the fallback succeeds.

## The per-caller switch

`HIMMEL_API_FALLBACK` is **off by default** (operator decision 1140, which
supersedes the earlier default-on contract). Only the exact value `on`
opts a caller in; unset, empty, `off` and any other value are off. The failure
still alerts and the original exit code stands; the alert says which off it was:
`fallback: off (HIMMEL_API_FALLBACK unset: default off)`,
`fallback: off (HIMMEL_API_FALLBACK=off)` or
`fallback: off (HIMMEL_API_FALLBACK=<value> is not on)`. No caller sets `on`.
When a caller does, the usage preflight remains the gate on the subscription usage.

## The user's chain

`HIMMEL_API_CHAIN` lets one user choose, for the calls they launch, which API accounts are tried and in what order,
and whether the subscription is the last step (not for a judge, critic or eval call: see below). Unset (the default) changes
nothing: `HIMMEL_API_ACCOUNT` and `HIMMEL_API_FALLBACK` behave as described above, the subscription stays off, and
every existing user keeps working. Set it in the shell or settings that launch the call, as a comma list of account
letters, optionally ending in `sub`:

| Value | What the call does |
|---|---|
| `B,A` | tries B; a credit-exhausted or rejected-key answer moves it to A; no subscription |
| `A,B,sub` | tries A, then B, then runs once on the subscription |
| `sub` | no API call at all: needs no lane, account or key, so a user with no API still gets their answer |

- **Judge, critic and eval chains require the operator's grant for `sub`.** The fixed station config in the
  account's home must set `api_lane.judge_subscription_fallback_ok` to the JSON boolean `true` (decision 1821).
  An absent, malformed, linked or unreadable config leaves the existing refusal in effect, even with
  `HIMMEL_API_FALLBACK=on`. The station grant and provider-refusal checks use the first executable Node at
  `/usr/local/bin/node`, `/usr/bin/node`, or `/opt/homebrew/bin/node`, through `/usr/bin/env -i`.
  If none is available, the grant cannot be verified and the call uses the existing refusal.
  With the grant, `sub` alone works without an API account. A mixed chain reaches
  `sub` only after every named account has refused, whether with a provider credit or key refusal or locally
  (a missing or unreadable key file, no roster key id, a key id that does not match). A local refusal moves the
  call on to the next named account; it never ends the chain while a paid account is left. An account skipped for budget can leave later API accounts available,
  but a skipped account makes the subscription ineligible. The launch record identifies a subscription answer as
  `sub-fallback`. Other kinds may still end their chains in `sub`.
- **The grant is the operator's switch, and it is off until set** (decision 1958, item 8). With
  `api_lane.judge_subscription_fallback_ok` unset or not `true`, a judge, critic or eval call never reaches the
  subscription: a chain naming `sub` is refused, and with no chain a judge or eval call that fails or is refused
  stays on its original exit code. With the switch on, the budgeted API accounts are still tried first, in the
  chain's order, and the call stops at the first account that answers; the subscription runs only once every
  named account has refused (or when the chain is `sub` alone, which tries no API account). A critic with no chain
  never takes the subscription, even with the switch on.
- **Limits of the grant check.** Its Node child runs under `env -i`, so a caller's `PATH`, `NODE_OPTIONS` and
  variables do not reach it. The launcher's own shell is not isolated: bash imports exported functions
  (`BASH_FUNC_*`, including ones named like a builtin such as `command`) and sources `BASH_ENV` before the first
  line of the script, so a caller that controls the launcher's environment can change what the launcher does.
  The grant guards against a misconfigured caller, not a hostile one that already holds that environment.
- **A Node managed by nvm, asdf or mise cannot verify the grant.** The check uses only `/usr/local/bin/node`,
  `/usr/bin/node` or `/opt/homebrew/bin/node`. A station whose only Node is a version-manager shim or lives under
  the user's home fails closed: the grant reads as off, whatever the config says. Install a system Node to use
  the switch.
- **It owns the call's account.** `HIMMEL_API_ACCOUNT` is ignored for the call. Without `sub` the subscription never
  runs, even with `HIMMEL_API_FALLBACK=on` (the alert says `fallback: off (HIMMEL_API_CHAIN allows no subscription
  step)`). With `sub` it runs when `HIMMEL_API_FALLBACK` is unset or any value but `off`.
- **An explicit `HIMMEL_API_FALLBACK=off` wins over a chain.** A caller that pins it (the graph refresh and the
  lane-quality run do) never gets the subscription from an ambient chain: for a kind that may name `sub`, it is
  dropped from the chain, and a chain of `sub` alone is refused. Judge, critic and eval chains without the
  station grant are refused before this check.
- **Order is the list's order**, not the credit grant's expiry. A granted station chain ending in `sub` attempts
  every account with room in order, even while an exhaustion mark holds. Other chains prefer unmarked accounts
  and only take a marked account when no unmarked account has room. Each account reads its own
  key file: a caller's `ANTHROPIC_API_KEY` cannot follow the walk, so with a chain that names an account it is
  refused before any request, and the subscription does not run for that refusal. A chain of `sub` alone makes no
  API call: its subscription run has every API key variable removed, the caller's included.
- **The walk stops at the first account that answers**, including with an error that is not about credit: the call
  failed on its own account, not the account's credit, so the next account would fail the same way. For other
  call kinds the end of the chain or a failed call can reach `sub`.
- **The gates of the failure path still hold.** A critic call requires a chain and station grant to use the
  subscription. A call granted `Edit`, `Write` or `Bash` never replays a run that started. The native usage preflight still
  decides the `sub` step; a lane that is off refuses a chain that names an account (a chain of `sub` alone needs no
  lane). A chain is explicit naming, so it skips the himmel-repo-only gate of auto routing and the role map.
- **A chain of `sub` alone** raises no alert (it is the user's own choice); the launch row is the usual
  `sub-fallback` row.
- **A malformed chain** (an unknown or repeated letter, an empty entry, an entry after `sub`, any character but
  letters and commas) is refused before any call, with no fallback.
- **`judge-call.sh` reads it through `claude-api.sh`**, so one value drives every kind.

## Records

The fallback appends one row to the same `launches.jsonl` as the API call:

| Field | Value |
|---|---|
| `lane` | `sub-fallback` |
| `outcome` | `sub-fallback`, or `sub-fallback-failed` on a non-zero exit |
| `cost_usd` | empty (no API credit spent) |
| `sub_cost_usd` | the subscription call's reported cost |
| `rc` | the fallback's exit code |
| `api_rc` | the original API exit code |
| `api_class` | the original failure class |
| `kind`, `job_id`, `branch`, `head`, `pr` | as on the API row |

The API call's own row and its reservation are settled as before.

### The native release judge row (parked)

The model release judge is removed: the door places requests with no model call, so nothing writes this row any more. The rest of this section describes the removed judge's row.

`launches.jsonl` has a second writer: the release judge's subscription run (`liveJudge` in
`scripts/jira/src/commands/release.ts`) appends one `kind=judge` row per run, after the call returns. It is not
an API call, so it takes no reservation and `claude-api.sh` never sees it.

| Field | Value |
|---|---|
| `lane` | `native` |
| `outcome` | `native`, or `native-failed` on a non-zero exit or a timeout |
| `session_id` | the id passed to `claude --session-id`; the transcript is `<session_id>.jsonl` |
| `cost_usd` | empty (no API credit spent) |
| `sub_cost_usd` | the call's verified `total_cost_usd` (six places), empty when the call failed or printed none |
| `rc` | the call's exit code (1 when it threw without one) |
| `input_tokens` | the call's plain input tokens, read from the envelope's `usage` (the Opus call alone: the Haiku title call is in `modelUsage` only); null when the row has no cost or the call reported no usable usage |
| `cache_creation_tokens` | the call's cache-write tokens; null on the same condition |
| `cache_read_tokens` | the call's cache-read tokens; null on the same condition |
| `cache_ttl` | the tier the call's environment asks for: `off`, `5m` or `1h` |

A reader that sums API dollars skips every row with a `lane` other than `api` (the API launcher's own rows carry
no `lane`): `shift-spend.mjs` does, so the native and `sub-fallback` rows are neither summed nor counted as unpriced.
`scripts/usage/release-judge-reconcile.sh` is the read-only check that each release judge transcript has its row.

## Accounts C and D, and auto routing

Account C is a third API org with a 200.00 USD cap. Account D is a fourth API org. A, B, C and D are treated
identically: the same refusals (key from the caller `ANTHROPIC_API_KEY` or a mode-600 `key-<letter>.env` beside the
ledger, `HIMMEL_API_KEY_ID` equal to the roster `key_id`, lane on, and with `enforce_budget` on, a ledger spend estimate under the account's cap) and
`pickAccount` ranks all four by grant expiry. The batch client (`semantic-batch.mjs`) takes C and D the same way. The
lane never reads the keyring or `.env`. Any other letter (E and on) is refused everywhere.

The account list has one owner per language: `ACCOUNTS` in `scripts/lib/api-credit-state.mjs`, and
`LLM_API_ACCOUNTS` in `scripts/lib/llm-backend.sh` (with the forms callers need: the letter class, the readable
list, the `-u ANTHROPIC_ORG_<L>_KEY` arguments, the walk check and the pick extract). `test-llm-backend.sh` pins the
two equal. A new account is one letter in each.

To add account D:

1. Add a `D` row to the roster `~/.himmel/state/api-credit/config.json`, beside A, B and C:
   `organization_id`, `cycle_id`, `cap_usd` and `key_id` (all non-secret), and `reset_at` (D has no default date).
2. Write the key file `~/.himmel/state/api-credit/key-D.env` (beside the ledger) with one line,
   `ANTHROPIC_API_KEY=<key>`, mode 600, owned by you.
3. Optional: `ANTHROPIC_API_ORG_ID_D` in `~/.himmel/himmel.conf`, matching `_A`, `_B` and `_C`; and the Admin key
   `ANTHROPIC_ORG_D_KEY` in `.env`, only for the automatic credit snapshot
   (`node scripts/api-lane/grant-snapshot.mjs --pull D`).

Wherever an output names an account's key, it shows only the key's last 4 characters, as `...<last4>`: the
`api-credit-state.mjs accounts` listing (its `key` field), the config UI's account table and the lane's
key-id and key-rejected lines. An account with no readable key file shows `key: none`. Nothing prints more of a key.

Auto routing is for the himmel repo only. `HIMMEL_API_ACCOUNT=auto` is accepted for any kind (the role map or the
default order picks the accounts, see below) and a caller whose git common dir is the launcher's own checkout. For the
graph pass, `semantic-update.sh` judges the corpus repo once, before any pick, in both the batch and the synchronous
path (the shim runs the lane from a scratch directory, so it hands the judged repo over in
`HIMMEL_API_AUTO_REPO_DIR`). A call from another repo (the luna graph map), exits 2 before
any spawn or batch submit, with no subscription fallback. Naming the account (`HIMMEL_API_ACCOUNT=A`, `B`, `C` or
`D`) works for every kind and every repo, judge, critic, bulk and cull included.

Config names: `ANTHROPIC_API_ORG_ID_C` and `ANTHROPIC_API_ORG_ID_D`, matching `ANTHROPIC_API_ORG_ID_A` and `_B`.
Every site that unsets the A and B keys before a subscription `claude -p` also unsets `ANTHROPIC_ORG_C_KEY` and
`ANTHROPIC_ORG_D_KEY`. The key files `key-C.env` and `key-D.env` are written by the operator, never by a script.

### The role map

`roles.json` says which accounts auto routing may use for each routable kind. It sits beside the account roster
`config.json` (default `~/.himmel/state/api-credit/roles.json`; `HIMMEL_API_CREDIT_CONFIG` moves both) and holds no
secret, only role names and account letters:

```json
{ "version": 1, "roles": { "judge": ["B"], "graphify": ["A", "C"] } }
```

- **Known roles** are the `ROLES` export of `scripts/lib/api-roles.mjs`, the one owner of reading, validating and
  writing the file: `graphify`, `judge` and `critic`. `probe` and `other` are never roles. Critics route on auto
  through the role map (operator decision 1066): a PR critic on auto uses the accounts its `critic` entry names.
- **No entry means the default order (decision 1185).** Under auto, a kind with no role entry, a missing file, or a
  kind outside `ROLES` is served from every configured account in the default order, the order the judge uses; the
  critic is served this way, from a temp directory too (`critic-first-pass.sh` passes `HIMMEL_API_AUTO_REPO_DIR`, the
  launcher's own repo, so the same-repo check holds). Only a broken map refuses (`walk <kind>` exit 3, no alert, no
  fallback), and a critic call never takes the subscription fallback.
- **Four states.** `absent` (no file): the default. `valid`: the map. `partial` (the file parses but an entry has an
  error): the live entries apply, each ignored role falls back to the default. `invalid` (not JSON, `version` is not 1
  or `roles` is not an object): the whole file is ignored and every auto call refuses (`walk <kind>` exit 3, `invalid-role-map:<reason>`); fix or
  remove the file. A broken map never touches `config.json`; the graph walk's refusal is described below.
- **Dropped letters.** An unknown role (`unknown-role:<name>`) is ignored. An unknown letter in a list
  (`unknown-account:<role>:<letter>`) is dropped and the entry stays live with the rest: `judge: ["B", "E"]` routes
  to B. An empty or non-array list (`empty-role:<role>`) is ignored. A duplicate letter is deduped silently. A known
  letter with no roster row is valid in the map and skipped at pick time; `api-roles.mjs check` warns
  `no-configured-account:<role>` when none of a role's letters is configured.
- **A pick stays inside the role.** The launcher asks `api-roles.mjs accounts <kind>` (the graph walk asks `walk
  graphify`, below) and passes the answer to `api-credit-state.mjs pick --usd N --only <letters>`. A role mapped to B
  is served by B or refused (`no account has room`), never by A. A named account never reads the map.
- **The graph walk has one owner.** `node scripts/lib/api-roles.mjs walk graphify` prints the letters the station's
  graph pass walks on auto, comma-joined: the map's live `graphify` letters, else every configured account, else every
  account letter (A, B, C and D) when the roster cannot be read (the pick then refuses on the same roster). The batch walk and the shim count
  in `semantic-update.sh`, the up-front check and shim count in `refresh-graph-map.sh` and the launcher's auto branch
  for `HIMMEL_API_KIND=graphify` all read this answer; none of them reads the map's state itself. The
  station's walk is whatever `roles.json` says; no code pins a letter.
- **A map that would widen the graph walk refuses it.** Two kinds of damage would put back every configured account:
  an `invalid` map, and a `graphify` entry with no letter from A, B, C and D (`empty-role:graphify`). For these `walk
  graphify` prints `refuse <cause>` and exits 3, and each auto graph path stops before any account call:
  `semantic-update.sh` prints `semantic-update: refusing the batch: graph role map broken (<cause>); fix or remove
  roles.json` and exits 2 (on the synchronous path once, before extraction, so no chunk is sent and no file earns a
  stuck record); `refresh-graph-map.sh` prints `refresh-graph-map: refusing the semantic pass: graph role map broken
  (<cause>); fix or remove roles.json` once and exits 2; the launcher prints `claude-api: refused: graph role map
  broken (<cause>); fix or remove roles.json` and exits 2 before any spawn. That refusal is not a policy refusal: it
  writes no `policy-refusals.jsonl` row (C91 stays quiet), sends no alert and never runs the subscription fallback,
  whatever `HIMMEL_API_FALLBACK` says. Other
  damage walks as before (an entry that keeps one live letter walks it; an entry naming only unconfigured letters is
  refused by the pick).
- **A rejected key is flagged on every path.** A rejected key is the batch client's HTTP 401 or 403 (exit 6), or the
  launcher's `invalid api key` answer; the launcher's credit-too-low answer also exits 6 but is an empty account, not
  a rejected key. On every path (auto, a named account, `--account-order`) a rejected key runs
  `api-credit-state.mjs key-rejected`, which sets `key_rejected_at` on the account's ledger row, and `accounts` then
  tags the account `key rejected` (ahead of `marked exhausted`; the API roles card shows the tag). The graph batch and
  a launcher call of `HIMMEL_API_KIND=graphify` also raise the cadence alert `graph-key-<L>` (`account <L> API key
  rejected`, fix line `rotate ~/.himmel/state/api-credit/key-<L>.env, or remove <L> from the route or the graphify
  role`); another kind sets the tag alone. The graph batch walk moves on to the next letter, never to the
  subscription. A launcher call with the fallback on can still replay on the subscription after a rejected key, as
  before; the rule that a rejected key never reaches the subscription (A11) holds in the graph pass over your own
  repos (`graph-choices-pass.sh`). No reader opens a key file.
- **The tag clears on the next accepted call.** An accepted batch submit or launcher call of any kind on L runs
  `key-ok`, which removes the mark and prints `cleared` (or prints `none` and writes nothing when there was no mark);
  on `cleared` the caller runs `cadence-alert.sh clear graph-key-<L>`, so the alert's dedupe sentinel never outlives
  the tag and the next real rejection alerts again. A save on the API roles card that takes L out of the graph walk
  clears the alert too, but keeps the tag: the key is still wrong until a call on it is accepted.
- **The graph batch walks the accounts.** On auto, a credit-exhausted answer or a rejected key (HTTP 401 or 403, the
  batch client's exit 6) marks the account and the pick runs again over the accounts of the same list that were not
  yet tried, so a pass reaches C when A is out of credit and B's key is dead. Each account is tried at most once per
  pass, so a role mapped to one account is tried once and fails. When none is left the pass stops with
  `every account tried is out of credit or rejected its key (A credit exhausted, B API key rejected, C ...); nothing
  submitted`; each retry line and the final failure name the accounts tried. ONLY those two answers move on: a
  network or server error, a rate limit or a refusal stops the pass at once (`only a credit-exhausted or rejected-key
  answer tries the next account`), because the next account would fail the same way or bill for nothing. Walking the accounts never submits a second batch: one batch
  per pass, as before. The synchronous path's breaker stops dispatch after one rejection per account in play.
- **`--account-order` walks the letters it is given.** `semantic-update.sh --account-order C,A` (the claude-api
  batch only: `GRAPHIFY_API_BATCH=0` or another backend is refused) walks those letters in that order, and reads
  neither the role map nor a caller's account. It reads `api-credit-state.mjs accounts` once and skips, with a line, a
  letter with no configured roster row (an unconfigured letter, or one the roster does not know, such as D); an
  unreadable roster skips none. Each remaining letter goes through `pick --usd N --only <letter> --rows`, so the
  stated order wins over grant-expiry rank. A letter with no room is skipped with a line; a row reading
  `BANK-UNKNOWN` (a corrupt ledger, an unreadable roster), or an answer with no rows, stops the walk; a credit-exhausted or rejected-key answer
  marks the letter and moves on, as above; anything else stops. `--rows` adds each candidate's own verdict to a
  refusal, and only this walk passes it, so the refusal lines of the auto pass and the lane are unchanged. Under the
  flag an estimate still over `--max-run-usd` after sizing refuses the submit (`over-cap`) instead of sending the
  one-file floor. Without the flag the one-file floor still reaches the batch client, which refuses a batch whose
  estimate is over the cap (`semantic-batch.mjs submit`, exit 7, mapped to `over-cap` too): the cap is a ceiling for a
  batch, and `semantic-batch.mjs bound` gives the planner the same per-request figure the client sums. `--result-file F` writes one word on every exit, and a second line `rejected <letters>` when a key
  was rejected; the script header lists the words. With neither flag the pass runs as before.
- **An exhausted marker clears on its own.** `api-credit-state.mjs exhausted` writes `exhausted_at` for the account.
  Auto skips a marked account for `EXHAUSTED_TTL` (3600 seconds), or sooner when the operator snapshot holds a reading
  newer than the marker (refresh the snapshot after funding the account and the next pick uses it). An account marked
  while no other has room still serves, the one marked longest ago first, so a pick is never refused for the marker
  alone. Covered by the rows T93 and T93b of `scripts/graphify/test-semantic-update.sh`, which run the real pick over a
  marker older than an hour with a valid reading taken before the marker, and by `api-credit-state.test.mjs`.
  After a rotated key the operator clears the mark at once instead of waiting out the TTL:
  `HIMMEL_API_ACCOUNT=<L> node scripts/lib/api-credit-state.mjs clear-exhausted` removes `exhausted_at` and prints
  `cleared` (or prints `none` and writes nothing when the account had no mark). A successful `claude-api.sh` call
  clears it the same way, and `status` prints `marked_exhausted` while a mark is in force.
- **Nothing chosen on the API backend makes no API call.** With `GRAPH_CADENCE_SEMANTIC_BACKEND=claude-api` and the lane
  off (`HIMMEL_API_LANE` unset) the cadence refuses the whole fire (exit 1) before any call; a direct call of
  `semantic-update.sh` refuses with exit 2 and says no API semantic call is made. Either way graphify makes no API semantic call. The
  `claude-cli` backend does not read the lane: it draws the subscription.
- **The judge opt-in (parked judge only).** With `judge` mapped, the release judge tries the mapped account through the launcher first
  (fallback off, no tools, an empty working directory, a two-dollar cap) and answers from the subscription on any
  failure. With `judge` unmapped it never touches the launcher. Only the himmel project's mirror reaches this route.
- **Tools.** `node scripts/lib/api-roles.mjs check` prints the map state, warnings and `ROLES`;
  `write` takes the full document on stdin, validates it, and writes atomically with mode 600 (an empty `roles`
  removes the file); `node scripts/lib/api-credit-state.mjs accounts` prints each account's cap, a bank tag and its
  key as `...<last4>` (or `none`).
- **In the config UI.** Configure, then Secrets, then Multi accounts lists accounts A, B, C and D with their bank tag,
  key (last 4 characters) and roles, and edits the map through the same `write` command (`GET`/`POST /api/api-roles`). After a change to that
  section, run `bash scripts/vm/multi-accounts-e2e.sh <vm>` on a free test VM that holds this checkout: it starts the
  config UI once per role-map state on a throwaway HOME and asserts the route and what auto routing reads.

Limit: auto routes only from the himmel repo even for a mapped role, upgrade path: plan P1 widens it per repo once the launcher reads the egress matrix (`scripts/guardrails/egress-matrix.json`).

Limit: `block-himmel-config-writes.sh` refuses an agent's Write, Edit, `apply_patch` and Bash write routes to `roles.json` (and a Bash `api-roles.mjs write`), but it is a soft block, not a fence: Bash is a text match, so a renamed copy or an indirect spelling is not caught. Hand edits at the operator's own prompt are supported and validated on read; upgrade path: a sha256 attestation sidecar plus a doctor WARN.

### Caching recommendation for the graph pass

Measured from `launches.jsonl` (no new spend): across 470 untyped, 244 judge, 93 critic and 67 bulk launches the
lane writes 20.8M, 7.7M, 2.5M and 1.5M cache-creation tokens against 0.7M, 2.0M, 2.8M and 4.4M cache-read tokens.
Call kinds that do not reuse their prefix pay the cache write (1.25 x input at 5 minutes, 2 x at 1 hour) and
read little; the kinds that share a long prefix (bulk, eval) read three to ten times what they write.

The graph pass is the second kind: every chunk prompt opens with graphify's fixed extraction instructions.
Recommended, cheapest first:

1. Keep the Message Batches API (half price) with the shared prefix as one cached system block at the 1-hour tier,
   as `semantic-batch.mjs` already does. Batch and prompt caching combine: the batch discount applies to the cache
   write and read rates alike, and a batch runs longer than 5 minutes, so the 1-hour tier is the one that survives it.
2. Rely on graphify's on-disk extraction cache so only changed files are re-extracted; that cuts the chunk count,
   which is the largest lever.
3. Use synchronous calls (`GRAPHIFY_API_BATCH=0`) only for a small changed set; there the 5-minute tier is enough
   and the write premium is smaller, but the full price is twice the batch price.

The measured per-run cost and cache read/write split for C is posted on the account C ticket after the one bounded run.

## Repeat alert and accepted residuals

`judge-call.sh` counts the signed NO-GOs with `finding:` lines for the PR or branch. When one file or
known class reaches 3 heads it prints `JUDGE-REPEAT-ALERT` and exits 2 before any spend. Choose
simplify, cut, defer or continue, then run the same command with `--repeat-note "<choice> <why>"`.

A question may carry a `threat-model:` block and `accepted-residual:` lines. A gap they place out of
scope is reported as `residual:`, not as a `finding:`. A GO's `repeat-ruling:` is the judge's own:
`write-verdict.sh --question-file` refuses one copied from the question. On a repeating branch the
bridge records a GO only with its own line `repeat-ruling: (simplify|cut|defer) <why>`.

## Reading a commit during an API review

Run `judge-call.sh` from the repository under review. For a ranked Gemini or OpenAI judge, the
bridge resolves the repository root before entering its scratch directory. When the requested
commit is available locally, it passes `--tools Read,Glob,Grep --tool-root <dir> --tool-ref <40-hex>`
to the launcher. All tool-enabled judges have a 65,536-byte limit on the assembled prompt.
This includes the instructions and, for Claude, the recorded ceiling rows.
If the commit is unavailable, the judge sees only the supplied material. The bridge refuses that
packet above 30,720 bytes before contacting the provider. On the first verdict line, the judge
can put backticks around the head or leave it bare. The full 40-hex commit must match.

`Read` takes a repository-relative path. Optional positive integers `offset` and `limit` set
the first line (counting from 1) and the number of lines to return.
`Glob` matches tracked paths. `Grep` searches for literal text and returns numbered matches.
All three use Git objects at the requested commit. They exclude symlinks, untracked files,
`.env*`, `key-*.env` and `*.pem`. The launcher checks each result against the egress policy
before sending it. A missing file or bad argument returns `TOOL-ERROR` so the judge can retry.
Unsafe paths, egress refusals and exhausted budgets stop the call. Each result is limited to
16,384 bytes, with up to 16 calls per round and 12 tool rounds per question.
`Read` and `Grep` check the full pinned blobs, including lines outside the requested range.
For `himmel-code` inference, a literal Luna or handover path in those blobs can appear in
source examples. The launcher still checks the working directory, repository root, file paths,
Salus markers and PHI roots. Prompts and system instructions retain all path checks.
`Grep` truncates broad searches at 1 MiB of Git output, 64 matching files or 16 MiB of source content.

Both launchers default to tool-free requests and refuse tools for probes and batches.
Gemini tools require the `himmel-code` corpus and `inference` purpose. One reservation covers the
whole conversation. Each round budgets for the replay and prior usage before setting the output
limit. Gemini allows up to six requests for generation and continuation, counted separately
from tool rounds. The launcher settles the combined usage once when the cost is known.

Gemini Carbon remains available through `judge-call.sh --model gemini-4-carbon` on the
`api-gemini` lane. Antigravity and Codex T3 subscription sessions cannot sign a trusted judgment.

## The OpenAI lane

`scripts/api-lane/openai-api.mjs` sends a prompt to the OpenAI Responses API, billed to a named
OpenAI account, under the same cap / reserve / settle ledger as the Anthropic lane. It keeps its own roster, so
an OpenAI account and an Anthropic account never share a ledger. It is OFF unless the launching shell sets
`HIMMEL_API_LANE=on`. Its flags, environment variables and exit codes are in the header of that script.

With no prompt after `-p` the prompt is read from stdin (a terminal and a prompt over 8 MiB are refused).
For the 6.2 and 6.3 model versions (Sol and Astra), the launcher sends the system-prompt file as a
developer message before the user prompt so reusable instructions are eligible for prefix caching. It maps
`--effort none` to `low` on 6.2, refuses `none` on `gpt-6.3-astra`, and accepts `--effort max` only on
`gpt-6.3-astra`. Earlier models keep top-level `instructions` and receive effort as provided.
[OpenAI GPT-6.2 migration guide](https://developers.openai.com/api/docs/guides/latest-model?model=gpt-6.2-astra#migration-quickstart)

For `gpt-6.3-astra`, see the
[GPT-6.3 migration section](https://developers.openai.com/api/docs/guides/latest-model?model=gpt-6.3-astra).
`reasoning.mode=pro` and the `ultrafast` tier are unsupported, and the sampling arguments `temperature`, `top_p`
and `top_logprobs` are left out of a reasoning request. Persistent reasoning (beta) is not wired into
`openai-api.mjs`, which takes fixed efforts only.

### Egress

Before it reads the key or reserves credit, the launcher runs the Gemini senders' path scan as `himmel-code`
inference, the only cell [the egress matrix](egress-matrix.md) opens to `openai-api`. The scan covers the
prompt, the system-prompt file and the working directory. A `.salus`-marked folder, a PHI root, or a luna or
handover path refuses with exit 2, and nothing is sent. The launcher has no `--corpus` flag.

### Setup

The roster has the same shape as the Anthropic one; `cap_usd` is the credit left for the month:

```json
{
  "version": 1,
  "ledger_path": "/home/<you>/.himmel/state/api-credit-openai/ledger.json",
  "accounts": { "A": { "organization_id": "org-openai-a", "cycle_id": "2026-11", "cap_usd": "25.000000" } }
}
```

The key lives beside the ledger, in `key-<letter>.env` (`key-A.env` for account A): one line,
`OPENAI_API_KEY=<key>`, a regular file, mode 600, owned by the user running the launcher. The operator writes
it, and the launcher refuses any other shape. `OPENAI_API_KEY` in the environment is never used, and the key is
never printed, logged or put on a command line; a provider error line is redacted before it is shown.

This lane has no credit snapshot, so the ledger and `cap_usd` decide: a budget above the cap minus what is
settled and reserved is refused. When the monthly credit resets, put the new credit in `cap_usd`, give the
account a new `cycle_id` and a new `ledger_path` in the same directory (for example `ledger-2026-12.json`, so the
key file is still found). The ledger refuses a roster whose cycle differs from the one it recorded, so the old
cycle's spend is never hidden by an edit.

### Spend bound

A call cannot cost more than `--max-budget-usd`. The launcher takes an upper bound of the input (the UTF-8
bytes of the instructions and the prompt, plus 256), prices it at the model's input rate, and sets
`max_output_tokens` to what the rest of the budget buys at the output rate, at most 128000. Fewer than 16
tokens refuses with `budget too small`. The whole budget is reserved before the request, and the call is
settled afterwards at the priced usage (cached input at the cached rate, reasoning tokens counted as output).
Costs are whole micro-dollars, rounded up.

### Prices

`scripts/lanes/lib/model-prices.tsv` holds the standard-tier rates in USD per 1M tokens (input, cache read,
output) per model; a row the OpenAI lane dispatches carries `openai` and the date its rates were read in its lane
columns. A model with no `openai` row (matched by exact id) is refused. To add or change a model, edit its row from
the pricing page and update the date; a rate may have at most three decimal places.

### The router's fallback from a spent Codex bank

`route.mjs ask` returns lane `openai-api` for kinds `review`, `critic-spec`, `critic-plan`, `judge` and `consult`
when the ask names Codex (`--provider openai-codex` or a `codex-t3` lane), that subscription bank reads spent, and
all of these hold: `--class` names a corpus the egress matrix opens to `openai-api` (only `himmel-code`),
`HIMMEL_API_LANE=on` and `HIMMEL_OPENAI_ACCOUNT` are already set, and the roster and ledger show credit. The router
sets none of them. Otherwise the refusal names both banks. The answer's `api_fallback` field gives the launcher and
its limits. The router does not check the key file; the launcher refuses a missing key. A refused or failed API call
never moves to a subscription.

### Not in this lane yet

There is no `auto` account routing, no role map, no subscription fallback, no Telegram alert and no launch
record row. A caller names one account, and a failure shows only as the exit code and the stderr line.

## The Gemini lane

`scripts/api-lane/gemini-api.mjs` is the OpenAI launcher's twin for the Gemini Developer API
(`generateContent`): it requires `--corpus` and `--purpose` alongside `-p`, `--model` and `--max-budget-usd`
(`--effort` takes `minimal|low|medium|high` and is sent as the thinking level; a model the price table marks
`effort: false` takes a thinking budget instead, and the launcher refuses an effort for it), using the same cap /
reserve / settle ledger and exit codes on its own roster so a Google, an OpenAI and an Anthropic account never share
a ledger. It is OFF unless the launching shell sets `HIMMEL_API_LANE=on`. Its flags and environment variables
are in the header of that script; the batch runner's poll interval, `HIMMEL_GEMINI_POLL_MS`, is in the header of
`scripts/api-lane/gemini-batch.mjs`.

Both Gemini launchers (`gemini-api.mjs` and the batch runner `gemini-batch.mjs`) require `--purpose inference` and at least one `--corpus`. Repeat
`--corpus` for mixed inputs. Every declared corpus must be permitted for that
sender. A salus-marked input file or working directory requires `--corpus salus`.
With the station switch on, the `salus` inference cell admits salus-marked content inside the salus vault.
The senders also scan the outbound payload for salus markers and protected paths.

`himmel-code` is allowed. `salus` and `gmail` require
`egress.google_private_corpora_ok` as described in the
[station opt-in instructions](egress-matrix.md#google-private-corpora-station-opt-in).
Both senders refuse `voice-audio`. An admitted private send requires the built-in
Google endpoint or the `http://127.0.0.1:<port>` test seam with a plain path.
The test seam uses the fixture HOME for the switch, classifier and ledger.
On the built-in endpoint those checks use the OS account home.

The sender appends a metadata-only attempt to
`~/.himmel/google-private-egress.jsonl` before reserving credit for a private
send. An existing ledger that another user can read or write, or that another
user owns, is refused. The marked-input classifier is killed after 10 seconds.
A denied corpus, a classifier failure or timeout, or a failed ledger append
exits 2 before the sender reserves credit or contacts Google.

The key lives beside the ledger in `key-<letter>.env`: one line, `GEMINI_API_KEY=<key>`, a regular file opened
without following symlinks (`O_NOFOLLOW`, verified via `fstat` and read through the same descriptor), mode 600, owned
by the caller. `GEMINI_API_KEY` and `GOOGLE_API_KEY` in the environment are never used. The key travels only in the
`x-goog-api-key` header, never in a URL, and a provider error line is redacted before it is shown. The launcher
requires `"enforce_budget": true` on the Google roster and enforces the positive `cap_usd` the operator sets
(for example, `"75.000000"` initially). Set it at or below the AI Studio project spend cap. A Cloud billing
budget only sends alerts.

`maxOutputTokens` (which thinking tokens count toward) is set to what the budget buys at the output rate, at
most 65536. The call settles at the priced usage: cached input (implicit caching, `cachedContentTokenCount`) at the
cached rate, thinking tokens as output. A 429 settles at zero and marks nothing; a 401, a 403, or the 400 Google
answers an unknown key with, marks the key rejected (exit 6).

`scripts/lanes/lib/model-prices.tsv` holds the Paid-tier Standard and Batch text rates in USD per 1M tokens, copied
from [the Gemini API pricing page](https://aistudio.google.com/docs/pricing); a row the Gemini lane dispatches carries
`gemini`, the date and the batch rates in its lane columns. Only text rates are listed (the launchers send text only);
models whose text price changes on a later date or is tiered by prompt size have no `gemini` row, and a model with
none is refused.

`scripts/api-lane/gemini-batch.mjs` runs many prompts as ONE inline `batchGenerateContent` job at the batch rate, for
non-interactive callers:

```text
node scripts/api-lane/gemini-batch.mjs --requests-file F --model M --max-budget-usd N --corpus C --purpose P
```

`F` is JSONL, one `{"key": "<id>", "prompt": "<text>"}` per line. The runner reserves under the ledger's `batch` job
kind with a submission-intent digest before creating the batch (blocking duplicate unsettled submissions), persists
the provider batch name (`batches/...`) beside the reservation on create, polls to completion, prints one
`{"key", "ok", "result"|"error"}` line per request in file order, and settles the summed cost. A key rejection (401,
403, or 400 `API_KEY_INVALID`) during polling marks the account key-rejected, keeps the reservation unknown and exits
6. A cached input token is billed at the batch input rate, because the page states no batch cache rate. The wait is
`HIMMEL_API_CALL_TIMEOUT_S` (default 3600); a batch still running then gets a best-effort cancel request, exits 124
and stays unknown, and because it is a `batch` reservation the ledger holds `maximum_usd` until reconciled instead of
zero-sweeping it. The runner stays inline-only and never uploads to the Gemini Files API; if any validated 2xx create or poll response carries an
output `files/...` reference, it sends a best-effort `DELETE` in `finally` once the reservation is settled (reporting
any failed delete on stderr, never silent), and keeps the file with a stderr note when the reservation remains
unsettled so reconciliation retains its evidence. Input file references are never deleted.

### Not in this lane yet

There is no `auto` account routing, role map, subscription fallback or Telegram alert.
Sender-side `--corpus` / `--purpose` enforcement on `claude-api.sh` and `openai-api.mjs`, live station Google roster
provisioning, and the one live capped Gemini receipt remain owed on the tracking ticket.

## Live-proof allowance

A version's live proofs spend against one operator-set allowance: a signed
`allowance` row (and `allowance-top-up` rows) in a declared release's operator
chain, which an agent session cannot write. The launcher books each proof call
in the credit ledger and refuses the call that would pass the allowance.

**The tag.** `HIMMEL_API_PROOF=<version>:<TICKET-KEY>`, for example
`v1.1.3:ACME-1`. A call with no tag is untouched. A tagged call runs these
steps first, before any roster key, pick or ledger access, in this order:

1. the tag must match `<version>:<TICKET-KEY>`;
2. the reader, `release allowance-status --version <v> --json`, runs with a 15
   second limit and must return a `valid` allowance;
3. a caller `ANTHROPIC_API_KEY` is refused (`allowance-caller-key`): a proof call
   draws the roster key of the account the ledger books;
4. a moved release seam (`seam_moved`) with the default credit roster is refused
   (`allowance-seam-moved`); a test roster may move the seam;
5. the job id becomes `proof:<version>:<KEY>:<job id>`, with the prefix added
   once, so a rotated retry keeps its id;
6. `api-credit-state.mjs reserve` runs with `--proof`, `--allowance-usd`,
   `--allowance-proofs`, `--allowance-anchor <rows>:<last>` and
   `--allowance-chain <digest,...>`, one sha-256 digest per allowance row, each
   over the one before and over the row's release, id and signature. The reader
   prints them as `anchor.chain`; an answer with no chain, one that does not
   have exactly `rows` lowercase hex digests, is `allowance-reader-failed`.

Every refusal in this list, and every answer to the tagged reserve that is not
`PROCEED`, prints `claude-api: refused-allowance: <reason>` and exits 2 before
the alert stamp and before any subscription fallback: no alert, no fallback and
nothing spawned, whatever `HIMMEL_API_FALLBACK` says. The reasons:
`allowance-bad-tag`, `allowance-reader-failed`, `no-allowance` (the reader finds
no signed row, which is also what a Mac host reports, since the verb is
Linux-only), `allowance-unreadable`, `allowance-caller-key`,
`allowance-seam-moved`, `allowance-job-id`, and the reserve's own:
`over-allowance`, `proof-not-named` (the KEY is not on the allowance),
`proof state unseeded`, `chain shrank`, `chain rewritten`, `invalid-identity`.

**The ledger.** `scripts/lib/api-credit-state.mjs` keeps a `proof_anchors`
entry per version, the `{rows, last, digest}` of the operator chain the ledger has seen;
`digest` is the chain digest at row `rows`, so it binds the content of every row up to it.
All four proof commands take the ledger lock:

- `proof-anchor --version <v> --rows <n> --last <id> --chain <digests>` only raises the anchor
  (a shorter chain, or the same rows with another last id, is refused `chain
  shrank`; a chain whose digest at the stored row count differs from the stored
  digest, so any earlier row was rewritten or deleted, is refused `chain
  rewritten`), and runs with no account set. `release operator allowance` calls it after it
  appends its row; if that call fails the row stays written and the verb exits 3
  with the line to run.
- `proof-anchor --reset ... --chain <digests> [--carry-usd <n>]` sets the anchor exactly, so it
  may lower it, and with `--carry-usd` books one settled job
  `proof:<v>:carry:<epoch>` at that amount. It refuses when `CLAUDECODE` is set.
- `proof-status --version <v> --allowance-usd <n>` prints
  `{version, usd, booked, left, by_proof}` with no account set. The launcher
  prints it after settle as `claude-api: proof spend: ...`.
- `reserve --proof <v>:<KEY> ...` keeps its account (`HIMMEL_API_ACCOUNT`, and the
  job is stored under it) but books across every account's `proof:<v>:` jobs.
  Inside the lock, in order: refuse `proof state unseeded` when the reader
  shows rows and the ledger has neither an anchor nor a `proof:<v>:` job; refuse
  `chain shrank` when the reader has fewer rows than the stored anchor, or the
  same rows with another last id; refuse `chain rewritten` when the reader's
  digest at the stored row count is not the stored digest; compute `booked`; refuse `SKIPPED-ALLOWANCE`
  when `booked` plus the call's budget passes the allowance (this holds with
  `enforce_budget: false`); write the job, store the larger anchor, and print
  `PROCEED` with `allowance: {usd, booked, left}`, where `booked` includes this
  call's budget.

**The booking rule.** A job books its `actual_usd` when it is settled above zero
and was not released by the sweep; every other job (reserved, unknown, released,
or settled at zero) books its `maximum_usd`. `proof-status` and `reserve` share
the one computation.

**Rollover.** `rollover` clears an account's jobs, but first it moves what its
`proof:<v>:` jobs booked (the settled actual, else the maximum, by the booking
rule) into a ledger-level `proof_carry[<v>]` of `{usd, by}`. `reserve` and
`proof-status` add that carry to the version's booking (its per-proof split
keeps the ticket keys), and a version with a carry counts as seen, so the next
tagged call is neither unseeded nor free of the earlier spend. No operator
re-seed is needed for a rollover, and carries from several rollovers add up.

**Anchor upgrade.** An anchor written before the digest existed has no
`digest`. It is accepted once: the same rows need the same last id, and the
next reserve or `proof-anchor` that passes stores the digest. From then on the
rewrite check applies.

**Re-seeding.** A truncated or restored operator chain makes the next
reserve refuse `chain shrank` or `chain rewritten`. The operator, from a terminal no
Claude session started, runs

```text
release operator allowance <release> --version <v> --anchor-only [--carry-usd <n>]
```

which runs the same operator fence as the verb, re-reads the verified chain and
calls `proof-anchor --reset`; `--carry-usd` books an amount the ledger lost for
another reason, since a rollover now keeps its own spend and jobs still held by
other accounts are already booked.

**Residuals.**

- The reader and the verb are Linux-only for the operator: on a Mac host the
  reader finds no row, so a tagged call there is refused `no-allowance`.
- A rotated or retried call books its failed first attempt at its maximum (a
  failed call settles at zero, which books the maximum), so retries spend the
  allowance faster than the provider bills.
- An operator chain restored to an older state is refused (`chain shrank`), and
  one rewritten anywhere before the stored count is refused (`chain rewritten`),
  because the digest at each row binds the rows before it. A hand-edited ledger
  file, or one restored from before the anchor was set, is caught only by those
  and the `proof state unseeded` refusal, and a ledger whose stored anchor was
  deleted by hand is seeded again from the reader. What stays trusted is the
  reader: the digests come from the signed chain the launcher reads. A chain of
  more than 2000 rows is refused as an invalid argument.
- `HIMMEL_API_ALLOWANCE_READER=<path>` replaces the reader only under a fixture
  credit roster (`HIMMEL_API_CREDIT_CONFIG`) whose `ledger_path` lies outside the
  real state directory; the default roster, a copy or a link of it, and a config
  that is missing or has no `ledger_path` all ignore it.
- `HIMMEL_API_PROOF`, `HIMMEL_API_PROOF_CHIEF` and that seam are removed from the
  spawned `claude` and by `strip-env.sh`.

## Test seams

- `HIMMEL_API_ALLOWANCE_READER=<path>` replaces the allowance reader (called as
  `<path> release allowance-status --version <v> --json`), honoured only under a
  `HIMMEL_API_CREDIT_CONFIG` whose `ledger_path` is outside the real state directory.
- `HIMMEL_API_ALERT_CMD=<path>` replaces the Telegram sender. Every test that
  can reach the failure path sets a stub, so no test sends a real message.
- `HIMMEL_API_ALERT_DIR=<dir>` moves the rate-limit stamps.
- `HIMMEL_API_ALERT_ENV_ROOT=<dir>` reads the alert's chat ids from `<dir>/.env`
  instead of the primary checkout's, so a test of the real route never reads the
  station's ids.
- `HIMMEL_API_CLAUDE_BIN` already stubs `claude`, and the fallback runs the same binary.

## Known limits

- A SIGKILL or an OOM kill of the launcher leaves the mode-600 stdin prompt file in `TMPDIR`, because the EXIT trap cannot run, upgrade path: sweep `claude-api-prompt.*` files older than the call timeout at launch.
- Two failures of the same kind and class at the same moment can both send an alert (the stamp is checked, then written after the send, up to 30 seconds later), upgrade path: an atomic `mkdir` lock if duplicate alerts show up.
- The fallback has no watchdog of its own; it is bounded by the caller's timeout (judge-call's `--timeout`) and its budget cap, upgrade path: reuse the launcher's watchdog for the fallback.
- With `HIMMEL_API_FALLBACK=on`, a looping caller (bulk, graphify) continues item by item on the subscription after the API account is marked, one alert per hour, upgrade path: a per-run circuit breaker if the subscription draw becomes a problem. graphify's own breaker trips only when the fallback does not run (`HIMMEL_API_FALLBACK` not `on`, the default, or a skipped usage preflight, the lane's exit 6), and it books a replayed chunk's cost to neither its API spend nor its reserve file.
- Fallback rows carry no API cost, so the shift-spend report does not price them, upgrade path: price `sub_cost_usd` in the subscription spend view.
- A call stopped by the API watchdog (`HIMMEL_API_CALL_TIMEOUT_S`) counts as a failed call, so its prompt reruns on the subscription, upgrade path: skip the fallback for a timeout if reruns of long calls cost too much.
