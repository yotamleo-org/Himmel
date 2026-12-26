# T3 tool call rules

Five call shapes made up nearly every T3 tool error in the 15 days to 2026-11-26 (about 75 errors; Tool health
page). Each error came from an input the caller could have known was wrong, and each cost an extra
turn. A chief or worker calling the `mcp__t3-code__*` tools follows these five rules.

| # | Tool | Errors | Rule |
|---|---|---|---|
| 1 | `t3_background_wait` | 39 | Pass only the id of a running background Bash command or Monitor. |
| 2 | `t3_thread_organize` | 12 | Settle only a thread with no running turn. |
| 3 | `t3_thread_send` | 10 | Use `mode: "steer"` only on a thread whose turn is running. |
| 4 | `t3_thread_launch` | 3 | Give `modelSelection` an `instanceId` whenever it names a model. |
| 5 | `link_issue` | 3 | Do not call it for a Jira ticket. |

## 1. `t3_background_wait` takes running background ids

The input is `{"taskIds": ["<id>", ...], "waiting": <bool>}`: `taskIds` is an array (one to twenty ids), not a
single `taskId`. An id is the one a background Bash command (`run_in_background`) or a Monitor printed when it
started; it starts with `b` (for example `b001oqmbs`).

These are the wrong ids, in the order the errors show them:

- **An Agent id** (starts with `a`, then hex). A subagent is not a background command: end the turn and its
  result arrives as a message.
- **A finished task.** A wait on a command that already exited returns an error; read the command's output file
  instead.
- **A placeholder** such as `PLACEHOLDER`, sent before the id existed. Start the command first, then pass the
  id it returned.

## 2. Settle only a thread with no running turn

`t3_thread_organize` with a settle on a thread that is still running is refused. Wait for the turn to end (or
for the thread to report idle) and settle then. Settling closes the thread's process at once and T3 settles its
subagent children too. A chief-role thread is never settled or organized at all:
[t3-threads.md](../handover/chief-sections/t3-threads.md#chief-threads-in-t3-code).

## 3. `mode: "steer"` needs a running turn

`t3_thread_send` with `mode: "steer"` redirects the turn that is running now. On an idle, finished or settled
thread there is no turn to steer and the call errors. For those, send the same message with **no `mode`**: it
starts a turn on an idle thread (and unsettles it) or queues behind a running one. Use `mode: "restart"` only
when the running turn itself must be thrown away.

## 4. `modelSelection` carries `instanceId`

In `t3_thread_launch`, a `modelSelection` object that names a `model` must also name the `instanceId` of the
provider instance that serves it (for example `claudeAgent`, or a `_relay` copy). `{"model": "claude-fable-5-2"}`
alone is refused with `Expected string at ["modelSelection"]["instanceId"]`. Instance ids come from
[t3-provider-instances.md](t3-provider-instances.md); a bypass or maintainer-profile instance is refused by the
thread-tools guard (`scripts/hooks/guard-t3-thread-tools.sh`).

## 5. No `link_issue` for Jira

T3's `link_issue` resolves its own issue links and does not resolve a Jira browse URL
(`https://<site>.atlassian.net/browse/<KEY-n>`). That is T3 behaviour, so the fix on our side is not to call it
for Jira: name the ticket key in the thread title and brief, and use the Jira plugin
(`scripts/jira/dist/index.js`) for anything on the ticket.

## Messages to a working thread

- **A `delegate_task` child that has not reported yet:** a message joins the running task. The task ends with the
  child's last answer, so its first report never reaches you, and the send returns no `taskId`. Wait for the
  report before you send more work. If the message can't wait, ask in it for one final answer that covers both.
  Seen with Claude and Codex children; other providers were not tried.
- **A child that has reported:** the send returns a `taskId`, and its answer comes as a notice of its own.
- **When the message is read:** without a `mode`, a working thread reads it within the turn (`delivery: steered`).
  If another message has been waiting there for more than five minutes, or one of yours still waits, it is
  `queued` until the turn ends. For something urgent use `mode: "steer"`: it is read at once, before those that wait.

## Reading a thread

- Never read a thread only to see whether it is done. A `delegate_task` child wakes you, and so does a launched
  thread with `notifyOnCompletion: true`. For the state alone use `t3_thread_list`.
- When you read a thread again, ask only for what is new: pass the `nextPosition` of your last read as
  `afterPosition`.
- Every read carries the thread's own data and its last runs. Pass `runLimit: 1` unless you need the older runs.

## Coordinator schedules and wakes

A T3 coordinator runs as short fresh sessions that read a state file, act, checkpoint and end
([t3-threads.md](../handover/chief-sections/t3-threads.md#a-t3-coordinator-runs-as-fresh-short-sessions)).
A schedule it needs starts a fresh session on every run:

```json
{"prompt":"Read <absolute coordinator state file>. Use coordinator owner generation <generation>, act, checkpoint, then end.","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":true,"freshSession":true}
```

The thread-tools guard (`scripts/hooks/guard-t3-thread-tools.sh`) refuses an agent's `schedule_task` that
creates (no `scheduledTaskId`, or `null`) an `interval` schedule, as an object or as one level of JSON text,
with `bindToCurrentThread` true or omitted and `freshSession` false or omitted. The rule is
`non-fresh-bound-interval`; the deny prints the form above and never the caller's prompt. Omitted binding
counts as bound, because T3 binds it to the caller's thread in the caller's own project: a schedule meant to
run unbound passes `bindToCurrentThread: false`. One-shot, fixed-time and webhook schedules and updates keep
their existing route. The operator override is `T3_THREAD_TOOLS_OK=1` in the launching shell.

A peer, or the owner of a delegated worker, wakes the coordinator with a queued fresh send. The stable event id
comes first in the message, so the coordinator's bounded activity read can find it:

```json
{"threadId":"<coordinator thread id>","message":"Event <stable event id>. Read <absolute coordinator state file>. Use coordinator owner generation <generation>. <one-line result or status>","mode":"queue","freshContext":true}
```

- **One bounded sweep per scheduled run.** A scheduled fresh run spends one of its four lookups on its own inbound T3
  activity: one messages page (at most 20 items, at most 300 characters per item) plus the recent run ids and
  statuses. It compares the terminal event ids with the consumed ids in the state file and sends each missing
  event id and its run id to the chief for replay. If the page or the run metadata cannot cover every delivery
  since the last completed sweep, it reports the unresolved interval to the chief.
- **Event-only coordinators.** A coordinator with no fresh schedule has no automatic recovery in a quiet
  period. The next relay or an explicit recovery request from the chief runs the same comparison.
- **Operator requests go through the chief**, which sends them on the queued fresh route above. A raw T3 UI
  wake that reuses the provider session invalidates a cost or freshness sample.
- **A stale, retired or missing generation** in the brief makes the turn send the chief a blocker and end
  before it acts or writes. An event id the state file already lists as consumed is a duplicate delivery: the
  turn ends without acting.

## Pull-request tools

T3 gives every session `pull_request_*` tools and tells it to prefer them over `gh`. Three of them would skip
himmel's gates, which all sit on the shell route: the review marker a push writes and `/pr-check` clears, the
chief's GO, the trust-reviewed GO for a CI trust path, and `merge-on-green.sh` with its ledger and chief-doc
records. `scripts/hooks/guard-t3-thread-tools.sh` therefore refuses these three on every harness, under rule
`t3-pr-route`, whatever their input holds:

| Tool | Why it is refused | The route the deny names |
|---|---|---|
| `pull_request_create` | it pushes the thread's branch and opens the PR in one call, so no review marker is checked | push, `/pr-check`, then from the worktree root `bash scripts/lanes/worker-pr-open.sh <title-file> <body-file>` (a chief's worker) or `gh pr create` (any other session) |
| `pull_request_review` | it submits a review outside himmel's routes | `gh pr review <pr> ...` |
| `pull_request_merge` | it merges without the merge gates; `auto` merges at a later head and `stack` merges other PRs | a chief's worker does not merge: it sends READY and its chief merges the PR. A chief runs `bash scripts/handover/merge-on-green.sh <pr> --go <GO file>` from the worktree root. Any other session leaves the merge to the operator |

After a shell `gh pr create`, link the PR to the thread with `link_pull_request` and the PR's URL, in any thread.
`watch_pull_request` also links, but it tells the thread to end its turn, so keep it for T3's own PR monitoring,
not for the step between opening the PR and READY.

The other pull-request tools stay allowed. No shell hook refuses `gh pr edit`, a thread resolve or `gh run
rerun`, so `pull_request_update`, `pull_request_respond` and `ci_rerun` keep parity with the shell route. The read,
list, link and watch tools change nothing a gate guards. `scripts/guardrails/mcp-policy.json` lists the three T3
server keys with the same tool map so audit rows carry a class. Its destructive pull-request tools
are in `allow_destructive` and remain subject to the T3 guard.

The MCP policy refuses `t3_mcp_server_update` as destructive under `t3-code`, `t3_code`, and
`t3_code_direct`. The unlisted `t3_mcp_servers_read` tool can still run in observe mode.

**Bypass.** `T3_THREAD_TOOLS_OK=1` lifts the refusal, as it does every rule of the guard, and prints the allow to
stderr. It also lifts a merge that the shell route's GO and trust-path gates would refuse. It reaches a hook three
ways: the T3 app's own launching shell (every thread of that T3 run on Claude, Codex, Grok and Grok Build), a provider
instance whose environment carries it (picked by the operator in the T3 UI, never by an agent), and a terminal
session launched with it. The Antigravity adapter scrubs every `*_OK` variable, so there nothing lifts it.

**What the rule does not see.** A call to the T3 MCP endpoint made with a credential the agent can read is not a
tool call, so no tool-name rule judges it. Two sources exist today: the ACP terminal fallback, where T3 puts the
endpoint and its authorization in an Antigravity agent's environment and the agent can run
`acp-mcp-call <tool> '<json>'` or a plain HTTP call; and a Claude session, where T3 passes the authorization header
in the `--mcp-config` argument, which the process list shows. A text rule on the command would not converge, so
this is a recorded ceiling, and the structural fix is to keep the credential out of the agent's reach or disable
the pull-request tools for agent sessions on T3's side. The rule also reaches only sessions that run himmel's
project hooks: a repo with the plugin-lane merge gate and no project hooks has the gap too, also a recorded ceiling.

## PR reads, watches and CI logs

T3's host prompt says to prefer its `pull_request_*` tools, and a session that takes that as a wildcard calls names
that do not exist. These are the real names and inputs:

There is no `pull_request_get`, `pull_request_checks` or `pull_request_status` tool: read a PR with `pull_request_read`, list with `pull_request_list`, or use `gh pr view` and `gh pr checks`.

| Tool | Input | Fails when |
|---|---|---|
| `watch_pull_request`, `unwatch_pull_request` | `url`, or `repository` and `number` | `number` is passed alone, or the URL is passed as `pullRequestUrl` |
| `ci_logs` | `number` (default: the branch's PR) or `repository` and `number`; `check`, the exact name the PR's check list shows (`gh pr checks`); `tailLines` from 1 to 2000 | `url`, `jobId` or `failedOnly` is passed, `tailLines` is over 2000, or `check` is a shortened or matrix-group name |

`scripts/lint/check-t3-pr-tool-rules.sh` fails when this section is missing, names a PR tool outside the list of
live T3 tools, or when the three missing names appear anywhere else in the docs or skills.

## The steer hook

`marketplace/plugins/himmel-ops/hooks/steer-t3-tool-calls.sh` (PreToolUse, plugin lane, suite
`test-steer-t3-tool-calls.sh` beside it) refuses the two commonest wrong calls before they are sent and names the
right one:

| Call | Refused when | The deny names |
|---|---|---|
| `t3_background_wait` | a `taskIds` entry is an Agent id (`a` plus at least sixteen hex digits), contains `placeholder` in any case, is blank, or is not a string (any other form passes, since only these are known to fail) | waiting for the subagent's result message, or starting the command with `run_in_background` and passing its id |
| `t3_thread_send` | `mode` is `steer` and `t3 thread list --json` lists the target thread as idle, completed, interrupted, cancelled, error or failed (any other status passes) | the same send with no `mode` |

It is a workflow nudge, so it fails **open**: no `jq`, input it cannot parse, a missing or failing `t3` CLI, or a
thread absent from the list all allow the call. It cannot see a finished task (rule 1) or a thread that ends
between the check and the send. Bypass for one session: `T3_STEER_BYPASS=1` in the launching shell. Test seams:
`T3_STEER_BIN` (the `t3` CLI; default `$HOME/.t3/bin/t3`) and `T3_STEER_PROJECT` (the project the thread list is
read for; default the Git top-level of the payload's working directory).

## Escalation policy

`scripts/lanes/escalation-policy.json` classifies a request to widen a T3 thread (a mode or model step, or a
fallback transport) into three tiers. `scripts/lanes/escalation-policy.mjs` evaluates it (first matching rule
wins), appends one row to the ledger, and returns `{tier, action, ruleId, reason}`. Test suite:
`scripts/lanes/tests/escalation-policy.test.mjs`.

| Tier | Action | Rules |
|---|---|---|
| A | `fail_closed` | A worker, judge, critic, read-only or unknown caller. A harness whose `scripts/harnesses/<id>.json` is missing or lacks `complete: true` (`cursor`, `grok`, `copilot`). A trigger or touched corpus of `salus-phi`, `voice-audio`, `gmail`, `adopter-repo`, `secret-read`, `block-edit-on-main`, `no-push-to-main`, `go-verdict`, `ci-trust-paths`, `external-blast`. An invalid request or an unreadable policy table. Never retried by another route. |
| B | `auto_escalate` | Chief or dispatcher only, on a `complete: true` harness, one step per thread: `model-ladder`; `mode-step-up` to `auto` or `full-access`; `mcp-fallback` to local `t3-send.sh` only with `writeState: "none"`. Each step must name a `from` and a different `to`. |
| C | `ask` | `writeState: "unknown"`; an `mcp-fallback` without `writeState: "none"`; a `cross-project` touch; a second step once the one-step cap is spent; a ledger that cannot be read; any request no rule classifies; a Tier B step whose ledger row cannot be written. |

Request fields: `threadId` (required), `ticket`, `caller` (`chief`, `dispatcher`, `worker`, `judge`, `critic`,
`read-only`), `harness` (a registry id), `trigger`, `from`, `to`, `touches[]` (strings; anything else is an invalid
request), `writeState`, `stepsTaken`. The dispatcher fills caller, thread, harness and `touches` from its own
context, never from a worker's say-so.
Before widening a thread the dispatcher runs `node scripts/lanes/route.mjs escalate <request.json>`: it prints the decision and exits 0 for
`auto_escalate`, 3 for `ask`, 4 for `fail_closed`, 2 for unreadable input.

**Caller.** `scripts/t3/t3-send.sh --mcp-fallback <none|unknown> --caller <role> --harness <id> [--touches <tag,...>]
<threadId> <msg-file>` asks the evaluator before it sends: `auto_escalate` sends, `ask` exits 8, and `fail_closed` (or
an evaluator that cannot run) exits 7, both with nothing sent. A missing caller or harness is a `fail_closed`. A send
with no `--mcp-fallback` is not an escalation and is not checked, and the values are the caller's own word, so this
records and limits a chief's fallback; it does not stop a session that omits the flag. No script asks the evaluator
for a `mode-step-up` or a `model-ladder` step yet.

**Ledger.** Every decision appends (best effort: a refusal is returned even when the row cannot be written, but a Tier B step is not) `{ts, threadId, ticket, tier, from, to, ruleId, reason}` to
`~/.himmel/state/usage/escalation-ledger.jsonl` (override: `HIMMEL_ESCALATION_LEDGER`; tests pass a temp path).
It is audit only: no row grants anything. The evaluator counts a thread's `B` rows only to enforce the cap, so
the count can refuse a step and never allow one; the larger of that count and the caller's `stepsTaken` is used.
The count, the decision and the append run under a lock file beside the ledger (`<ledger>.lock`, stale after 30
seconds), so overlapping callers cannot both take the one step; a Tier B step asks when the lock cannot be taken. A
row that does not end in a newline is never merged with the next one.
