# The go-code launch route for billed and bypass flags

`scripts/station-ops/bypass-launchd.sh` launches a worker with the hook guard
flags the operator approves, only after the operator replies with a one-time
code on Telegram. With the operator away from the station, this is the only way
a session can get `HIMMEL_BILLED_OK=1` (a paid eval),
`HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1` (a worker that edits `scripts/hooks/`) or any
other grantable guard flag, for example `DESTRUCTIVE_OK=1`.

## Why a session cannot set the flag itself

- **The auto-mode classifier refuses it.** Since 2026-11-12 the classifier
  denies `HIMMEL_BILLED_OK=1` as `[Safety Bypass Flag]`, both as a per-call
  prefix and inside a launch script a chief runs. Chiefs ran the same shapes
  on 11-03 and 11-04 without a denial, and the denials ledger has no
  `HIMMEL_BILLED_OK` row before 11-12. The billing gate in `run.sh` is older
  (2026-10-24). What changed is the classifier. Any env flag that
  turns a guard off looks like self-escalation to the classifier, so a
  session cannot set it, whatever the brief says.
- **afk-sudo cannot carry it.** The root floor (`never_remote.py`, rule
  `guards-off`) refuses any `HIMMEL_*_OK=1` request, and afk-sudo runs as root
  with cwd `/`, which is the wrong context for a worker launch.

So the flag has to come from a process the operator started outside any
session, and it is set only on the operator's own reply.

## What it replaces

Earlier, the chief ran the reviewer eval sweep itself
(`HIMMEL_BILLED_OK=1 bash scripts/eval/review-panel/run.sh ...`), or exported
the flag in a worker's launch script. Both shapes are now refused. Instead:

1. The chief writes the sweep worker's brief in the handover bucket.
2. The chief writes a request into `<bucket>/bypass-queue/<name>.req`:

   ```text
   brief=<absolute brief path, directly in the bucket>
   model=claude-sonnet-5-6
   chief=<chief session name>
   flags=HIMMEL_BILLED_OK
   effort=high
   decision=<operator decision number>
   api_account=<A, B, C, D or auto>   # optional; launches with the API lane on for that account
   blocks=#5700 #5699                 # optional; the pull requests the work blocks, "#<n>" tokens, single spaces
   recommend=go                       # required: go, no, or no:<reason of at most 60 characters>
   brake=off                          # optional; lifts the hourly spending brake for this one launch only
   ```

3. The daemon sends the operator a short ask on Telegram, the code first:

   ```text
   go IQF5ED → launch · no IQF5ED → refuse
   <ticket> <worker> on opus-5-5 high
   flag HIMMEL_HOOK_INTEGRITY_BYPASS_OK (skips block-worker-write-fence)
   Chief: GO
   Expires 6 h · brief sha d7a113226fde
   ```

   Line 1 is the code and the reply to send. Line 2 is the ticket, the worker,
   the model and the effort. Line 3 names every granted flag, and the hook it
   skips when the registry names one. The hook names are dropped when the line
   would pass 200 characters. Decision, paid and API grants, `blocks=` and
   `brake=off` add one line before the chief's word, such as
   `DECISION 921 · PAID RUN · API account A · Blocks PRs: #5700 #5699 · HOURLY BRAKE OFF (this launch only)`. The
   chief's word is `Chief: GO`, or `Chief: NO — <reason>` when the chief thinks
   the operator should refuse. The brief's description is not in the ask.
   The request therefore needs a `recommend=` line: `recommend=go`, `recommend=no`, or
   `recommend=no:<reason of at most 60 characters>`. A request without one is refused as
   `malformed: recommend`. A `blocks=` that is not `#<n>` tokens separated by
   single spaces is refused `malformed: blocks`, and a `brake=` with any value
   other than `off` is refused `malformed: brake`.
4. The operator replies `go <code>` and the daemon launches the worker with
   `headed-arm-worker.sh`. A reply of `no <code>` launches nothing, and so do
   6 h with no reply.

No CI check requires a reviewer eval sweep: the critic-eval merge gate was
removed (decisions 1251 and 1252). A
paid sweep runs only on an operator decision, and its go code authorises the
flag for that one launch.

## Lifting the hourly spending brake for one launch

A launch request may carry `brake=off`. The daemon accepts the line absent or
exactly `off`; any other value (`on`, `0`, `100`, `OFF`) refuses the request
before any ask as `malformed: brake`. With `off`, the ask's tags line names
`HOURLY BRAKE OFF (this launch only)`, and the daemon passes `--brake-off` to
the launcher's dry-runs and to that one launch. It is an argument, never an
environment name. `daemon.log` adds ` brake=off` to the `ASK` and `GRANT`
lines, the `LAUNCHED` line reads `LAUNCHED <brief> (hourly brake off for this
launch)`, and the result card says `hourly brake off for this launch`.

The lift covers the usage preflight calls of that one launch: the launcher's own
preflight and the commit preflight of its `headed-arm.sh` hop. It never reaches
the worker's own session: the worker's environment carries neither
`CADENCE_USAGE_BURST_CAP` nor `HEADED_ARM_BRAKE_OFF`. The request ends `.done`
with the launch, so a second launch needs a new request and a new go code; the
same code sent again launches nothing. A `brake=off` written into the request
after the ask lifts nothing, because the daemon launches what it parsed at ask
time and a held go re-checks the request's hash.

A session cannot use `--brake-off` itself. The launcher refuses it (exit 2)
unless the launch is a headed, native-lane `worker-impl` launch whose
exec-time environment carries no Claude Code marker, and the seam guard still
refuses a per-call `CADENCE_USAGE_BURST_CAP` from a session (exit 96), which now
refuses the launch. A forged go can lift the brake for the one launch it
approves; see "Limits".

## Approving one route step

Queue `<bucket>/bypass-queue/<id>.req` with a unique request ID and these lines:

```text
kind=route-step
ticket=<ticket key>
leg=<worker leg>
rule=<routing table row ID>
rung=<class:effort from the routing ladder>
reason=<one-line reason for the step>
chief=<chief session name>
```

For a helper, replace `leg=` with `session=<session ID>`. Supply exactly one
scope. The daemon asks with the ticket, scope, rule, rung, and reason.
This request skips launch preflight and needs no brief, model, or recommendation.

On `go <code>`, the daemon appends a grant using the values in the ask:

```text
STEP-GRANT <id> ticket=<key> leg=<leg> rule=<row> rung=<rung> go=<code> v=1 ts=<UTC ISO> host=<host> source=bypass-service kind=step-grant
```

Helper grants carry `session=<session ID>` in the same position. The grant
file is `$HOME/.himmel/state/bypass-service/route-grants.log`. Use
`operator:<id>` as the router authority for `+1`. The queue's `daemon.log`
keeps a human-readable `GRANT` entry. An issued ID cannot be submitted again.
A grant authorizes a route step without starting a worker. A denial, timeout,
or restart during the ask leaves no grant. If the daemon restarts after
writing the grant, it uses the grant log to archive the pending request as
done. A stale daemon holds queued requests until it restarts.

The daemon and router use the same fixed grant path. Tests can supply
`HIMMEL_ROUTE_GRANTS` with `HIMMEL_TEST_FIXTURE=1`. A grant-file read error
refuses the request, and restart recovery leaves the pending request in place
if it cannot read the grant file.

## Clearing a peer taint by go code

A session that read peer text is restricted until its taint is cleared. A chief
can ask the operator to clear one session by queueing
`<bucket>/bypass-queue/<id>.req` with these lines:

```text
kind=peer-untaint
session=<session id>
class=provisional | hard
ticket=<ticket key>
chief=<chief session name>
reason=<one line, at most 120 printable characters>
recommend=go | no | no:<reason>
```

Any other line refuses the request with `malformed peer-untaint: <field>`. The
request skips launch preflight and needs no brief or model. A tainted session
cannot file it, because the peer-taint gate denies it every call except the two
bridge shapes. The chief files it.

**The class is the daemon's, not the request's.** The daemon computes it from
the same two names the gate tests. `hard` means `taint/<session>` exists.
`provisional` means only `taint/<session>.pending.*` marks exist. A request whose
`class=` disagrees is refused with `class mismatch: the session holds <class>`,
and a session the gate would not restrict is refused with `nothing to clear`.
Neither produces an ask or a go code. The operator gets only a `bypass-result`
refusal notice. `--check --request` checks the fields only and never reads the
taint state.

**The ask** names the full session id, the class, how many taint files exist and
how old the oldest is, what each file records (`verified read`, `Antigravity
assumed taint (<tool>)`, `Antigravity step <n>`, or `no record` for a pending mark the hook left empty,
which is every pending mark the shipped hooks write; the reasons `rc=<n>`,
`runner-missing`, `taint-write-failed` and `uninspectable` appear only once the
hooks' change ships), how many signed envelopes the session
recorded, the chief's reason and the chief's recommendation. The reason is the
only request text it shows, so a "false positive" story cannot hide a `verified
read`.

**After `go <code>`**, in this order:

1. The daemon takes the snapshot again. If any taint file's name, inode, size or
   content, the class, or the set of recorded envelopes changed since the ask, it
   refuses with `REFUSED after go: the taint changed since the ask`, and removes
   and approves nothing.
2. It appends `granted_at=`, `go=` and `snap=` to the request before it writes
   anything. A restart after that point ends the request as `.failed` with a card
   saying the taint may be partly cleared.
3. It approves the session's envelope pairs, then removes the taint files, then
   appends the `taint/cleared.log` line (`by` is `telegram`, with `go`, `class`,
   `files`, `pairs` and `chief` added to the keys `untaint.sh` writes). A failure
   at any step ends the request as `.failed` with a `bypass-failed` card naming
   the cause. The approval always runs before the removal, so a failed removal
   never leaves a session unapproved and half cleared.

**A clear is durable and exact.** The hooks record each signed envelope they see
in `nonces/<session>` as a `<nonce> <mac>` pair. The go copies those pairs into
`approved/<session>`, and the mark and resume hooks drop an envelope whose exact
pair is there. A resume of the cleared session, or a re-read of its own old
peer text, therefore does not taint it again. An envelope with a new nonce, or
the same nonce with another MAC, still taints. Only this daemon writes
`approved/`. The hooks' half (recording pairs, honoring approvals) ships as a
separate change of the same ticket; until an install carries it, a go still clears
the files, and the clear is not yet durable there.

**What it refuses.** A taint, nonces or approved directory that is a symlink; a
taint file that is a symlink, a directory or named outside
`<session>[.pending.<tag>]`; a record line that is not a pair; or an existing
`approved/<session>` that is not a regular file. Each refuses with `taint state
unexpected`, or a `.failed` before anything is removed, and every file stays.

**A check in flight at the clear.** A mark or resume check that started before
the snapshot can still finish after it and mark the session again. The result
card says so. If the session is still restricted, file a new request. The daemon
does not coordinate with the hooks: a live provisional mark looks like an
abandoned one, so a go can remove a restriction a hook is still verifying, and a
hook that finishes against an already-snapshotted hard mark writes the same
pathname the daemon then removes. The go-time digest catches only changes it
sees at the re-snapshot. Treat a go as an operator decision that the session is
safe, taken with that window open.

The terminal command `scripts/peer-bridge/untaint.sh` stays as it is. Its clears
are not durable: a resume can taint the session again, and the operator follows
it with a go-code clear or a `/clear` of the session.

## Hook workers in T3 Code: launch and send on a go

Two request kinds put a hook-edit worker, or a message to one, into T3 Code on the operator's go code. Both run on the
`claudeAgent_maintainer-hooks` instance and need `scripts/hooks/t3-maintainer-lib.sh` committed at HEAD. The daemon reads
the lib from its HEAD blob (a copy in its work dir), never from the working tree, so a change to it puts a running daemon
on hold like the script and tier file, and a unit restarts itself onto it (see "Run it as a service").

**When a chief files one.** The chief's direct route (`t3_thread_launch`, `delegate_task`, `t3_thread_send`) needs no go
while `.t3.maintainer_hooks_require_telegram` is unset. File these kinds when the flag is `true` (or `config.json` is
unreadable), or when the chief is not one the guard verifies.

**Pre-check.** `bypass-launchd.sh --check --bucket <bucket> --request <file>` runs the request check, probe included.
A daemon that predates these kinds refuses them (`unknown kind`); it never asks them as a Konsole launch. Any other
non-empty `kind=` is refused the same way.

**`kind=t3-maintainer-launch`.** Fields: `ticket`, `brief` (directly in the bucket), `model`, `effort`, `branch`,
`chief`, `recommend`, and optionally `blocks` and `decision`. A `flags=` line is refused. The brief must have `ROUTE:` as
its first line, a `> **Maintainer:** hook-edit — <reason>` line in its first 60 lines, the ticket key of `ticket=` in its
file name, at most 100,000 bytes, and this line exactly:

```text
> RETASK (maintainer): himmel-bus carries halt or narrow only; anything wider arrives as a message in this T3 thread
```

The branch must not exist locally or on origin. The instance must verify, launch preflight must pass and the T3 server
must answer a `t3 thread list` within 10 s. The ask names the instance, the branch, `origin/<default>` and its sha, and
the brief's sha. After the go the daemon re-checks the files, the request hash and the code, and runs
one `t3 thread start --worktree <the asked sha> --branch <b> …` with the byte copy on stdin. The thread id comes from
`--json` `threadId`. When the call times out or fails, it waits `BYPASSD_T3_SETTLE` and reads the thread list back
(title, instance, `createdAt` at or after the go, and the branch). `LAUNCHED (read back)`, `LAUNCH-FAILED` (the call exited
alone with an error and nothing appeared) or `LAUNCH-UNKNOWN` (check the T3 UI before filing again).

**`kind=t3-maintainer-send`.** Fields: `ticket`, `thread`, `message` (directly in the bucket, 1 to 100,000 bytes),
`chief`, `recommend`, optionally `decision`. The thread must be on the maintainer-hooks instance, on a linked worktree,
with a branch. The ask shows the thread, branch, worktree name and the message sha. If the thread's branch or worktree
changes before the go, the go is refused. One `t3 thread send <thread> -` follows, with `SENT`, `SEND-FAILED` or
`SEND-UNKNOWN` (check the T3 thread before filing again).

**Guarantees.** The daemon calls `t3` with no `*_OK` or `*BYPASS*` name, runs every call in its own process group (the
`t3` wrapper ignores TERM, so a call past its bound gets TERM, then KILL to the group, logged as `KILLED-GROUP`), makes at
most one start or send per go, and never retries. A restart after `granted_at=` ends the request `.failed` and tells you to
check T3 first. `BYPASSD_T3_BIN`, `BYPASSD_T3_PROJECT`, `BYPASSD_T3_SETTLE`, `BYPASSD_T3_TIMEOUT`, `T3M_DB`,
`T3CODE_HOME` and `HIMMEL_PROFILE_SETTINGS_DIR` are ignored under the unit.

## How the flag list is built

The list of hook flags is `scripts/himmelctl/lib/bypass-flags.json`, the
registry the config UI also reads. A second file,
`scripts/station-ops/bypass-flag-tiers.tsv`, gives every name a tier, and it
decides what a go code may grant. A registry entry with no `grant` or `decision`
row in the tier file cannot be granted, so a registry edit alone never widens a
grant. Each row is `flag`, `tier`, `source` and `why`, tab separated.

| Tier | What `flags=` does with it |
|---|---|
| `grant` | One go is enough. |
| `decision` | The request needs `decision=<operator decision number>`; the ask says `OPERATOR DECISION <n>`, and for the billed flag `PAID RUN (decision <n>)`. |
| `floor` | Refused before any ask: `flag X is floor: launch it from your own shell`. |
| `none` | Refused before any ask: `flag X is not a switch`. |

A name that is in neither list is refused `flag X is not in bypass-flags.json`,
and a request names at most 5 flags (`more than 5 flags`).

The daemon reads both files once, at start, from `HEAD` of the checkout it runs
from, with the inherited `GIT_DIR` and the other git location variables unset.
It refuses to start (exit 2) when the daemon script, the tier file or the
registry has uncommitted changes, staged or not, and says which. To pick up a
new flag: commit it, run `himmel-update` on the station, then replace the running
instance. The `start` line of `daemon.log` carries `head=`, `registry=`,
`tiers=` (the blob ids at `HEAD`) and `grantable=` (how many names a go can
grant), so the operator can see what a running daemon holds.

**Floor, never granted by a go code** (the operator launches these from their own
shell): `EDIT_LIVE_SETTINGS_OK` (a live settings edit outlives the launch),
`ENV_PREFIX_GUARD_OK` (one go would grant any seam variable unnamed),
`BUS_STORE_GUARD_OK` (a worker could bind itself as its own chief),
`SUBAGENT_RELEASE_OPERATOR_GUARD_DISABLE` (a subagent could write an
operator-chain row), `MAIN_REF_TRANSACTION_OK` (a commit on local main),
`DOCKER_PRIVESC_OK` (root-equivalent), `READ_SECRETS_OK`, `ROGUE_SCHEDULE_OK`
(adds a scheduler entry whose launch outlives this one), `HOOKSPATH_OK` (a wrong
`core.hooksPath` silently skips every git hook), `EDIT_ON_MAIN_OK` (edits the
primary checkout, which holds the daemon and the live hooks) and
`UNEXPANDED_FILE_PATH_OK` (it turns off the raw-path check every file guard behind
it relies on, so a go would grant the other floor guards' targets by a padded
path) and `FLEET_CAP_OK` (a seam of the usage preflight, so a go-launched
preflight refuses it beside the launcher's own marker; ruling b). Seven more floor rows
name switches outside the registry: `GH_ADMIN_MERGE_OK`,
`GRAPHIFY_SALUS_LOCAL_OK`, `PROMPT_TARGET_OK` and the four offline-mode switches
`SECURITY_REVIEW_NO_FETCH`, `PLATFORMS_TESTED_NO_FETCH`,
`TEMPLATE_VERSION_NO_FETCH` and `DOC_GUARD_NO_FETCH`, which skip a push gate when
no base ref resolves. They are not registered, so a request naming one is refused
`not in bypass-flags.json`; the rows keep them stripped and floor if they are
registered later.

**Decision, needs `decision=`:** `CI_MERGE_GATE_OK`, `CR_MERGE_GATE_OK`,
`SKIP_PR_MERGEABLE`, `PUSH_FOREIGN_REF_OK`, `SKIP_CR`, `SKIP_SECURITY_REVIEW`,
`CODEX_EXEC_RAW_OK`, `WRITE_HOLD_OK`, `INFRADESTROYOK` and
`HIMMEL_BILLED_OK` (source `eval`: read by the eval runner, not a hook).

**None, refused as not a switch:** `HOOK_OK`, `INPLACE_OK`, `BWIMC_ENGINE`
(registered, but an internal variable, an argument name and an engine picker),
and `GLM_EXTERNAL_WRITES_OK`, `HIMMEL_CONSOLE_LEG`, `CLAUDE_CODE_CHILD_SESSION`
(entries of the test-scrub lists with no reader, or markers a launcher sets).

Every other registry name is `grant`. A completeness row in the suite fails when
a registry name or a name of the two lists in `scripts/lib/override-env.sh` has
no tier row.

**The strip set.** Before the granted flags are set, the launch clears every
name the registry holds, every name the tier file holds and every other
inherited name ending in `_OK` or containing `_BYPASS`.

## A guarded housekeeping command

The daemon runs no command of its own; it launches a worker. To run one command
that a hook guard blocks while the operator is away, the chief writes a tiny
brief in the bucket, named `<TICKET>-<n>-N<n>-<slug>.md` with a real ticket
key, whose only step is the literal command and "then wrap". Then it writes a
request with `flags=DESTRUCTIVE_OK` (or the flag that guard reads) and
`model=claude-haiku-5-5`. The ask shows the brief's description and sha, and the
go launches that one session with the flag. The auto-mode classifier is separate
from the hook, so it may still refuse an `rm -rf` with the flag set; when it
does, the command waits for the operator.

## What the daemon guarantees

- **Only a granted flag, only on a go.** `flags=` may name only a name the
  registry holds with a `grant` or `decision` tier row (or the eval row); a
  floor, `none`, unknown or sixth flag refuses the request before any ask. A
  decision flag, the billed one included, without a numeric `decision=` is
  refused the same way. `FLEET_CAP_OK` is floor because it is a seam of the
  usage preflight: a direct launcher run with it gets exit 96 from the seam
  guard at the preflight, and the launch is refused.
- **Only the operator's reply counts.** The go must come from the operator's
  own chat (`from` and `chat_id` both equal `allowFrom[0]` of the bridge's
  `access.json`) and must not be forwarded.
- **The approval is bound to what was asked.** After the go, the daemon
  launches only if the brief still has the sha the ask named. It appends
  `granted_at=`, `go=` and `sha=` to the request, which ends as `.done`, and
  writes `GRANT <brief> env=<flags> decision=<n> go=<code>` to `daemon.log`.
- **Nothing inherited leaks through.** The launch clears the strip set above
  (so `SKIP_FORCE_PUSH_GATE`, `IMPL_GUARD_DISABLE` and the `*_NO_FETCH` names
  do not pass through either) and any inherited effort, then sets only the
  granted flags. A station opt-in such as `HIMMEL_DEEPSEEK_INFERENCE_OK`
  therefore does not reach a worker launched this way.
- **It never reads or launches a request on code older than its checkout; it
  holds and tells the operator instead.** At start it records the blob ids of
  its own script, the tier file and the flag registry from the commit it read
  (the `start` line prints them as `self=`, `tiers=` and `registry=`). Before
  it reads a request, and again after the operator's go, it compares them with
  HEAD. When one differs, or HEAD cannot be read, it logs
  `STALE hold loaded=<ids> checkout=<ids> (<cause>)`, writes
  `bypass-queue/.hold`, reads no request and launches nothing until it is
  restarted, even if HEAD later returns to the loaded ids. It sends one
  `bypass-failed` card naming the cause and the restart steps, and one more for
  each waiting request (`bypass request <name> waits: the daemon needs a
  restart`), once per request. A go given while the code moved is not used:
  the log says `STALE after go <brief>: go not used, re-queued`, the daemon
  sends one `bypass-result` card saying the go was not used and nothing ran
  (separate from the hold's own cards above), and the request goes
  back to `<name>.req`, to be asked again after the restart. The daemon does one thing at a time, so a
  change that lands while it waits on a go is found when that wait ends: the
  hold and its cards can come up to one ask wait (6 h) after the change.
- **A go code is asked only for a launch that can start.** Before it sends the
  ask, the daemon runs the launcher's own `headed-arm-worker.sh --dry-run` with
  the request's brief, model, chief and fleet manifest, in the launch's
  environment: the admission a real launch makes (fleet manifest rows, a
  paused fleet, the fleet cap), except usage: the dry-run runs no usage
  preflight, so a usage or hourly brake that would block shows only at the real
  launch. Nothing is claimed or started. On a
  refusal it logs `REFUSED-PREFLIGHT <brief> rc=<n> <reason>`, appends the
  same line to the chief's inbox
  (`<bridge root>/consoles/<chief>.md`, when that file exists), sends the
  operator nothing, and the request ends `<name>.req.refused`; the chief fixes
  the cause and files a new request. After the go, the daemon runs the dry-run
  again, because the fleet can fill while the ask waits. A refusal there does
  not spend the go: the log says `REFUSED-PREFLIGHT after go <brief> ...`, the
  chief is told, the request stays `<name>.req.pending`, and no `GRANT` line is
  written. The held go lives only in the daemon's memory, never in a file the
  requester can write: the daemon keeps the minted code, the brief sha, the
  request file's hash and the ask time, and leaves an empty marker
  `<name>.req.held` beside the request. When the chief has fixed the cause it
  touches `<name>.req.pending`; the daemon then logs `RETRY`, runs the dry-run
  again and, if it passes, launches on the same go code without a second ask.
  The marker carries no authority: a `.held` file the daemon did not record in
  its own memory is refused (`REFUSED held go not recorded in memory <name>`)
  and its request ends `.refused`. A held go is bound to what was asked: a
  request edited while its go is held is refused (`REFUSED after go <brief> (the
  request changed since the ask)`), a go held past the 6 h window is refused
  (`REFUSED after go <brief> (the go expired)`, the request ends `.expired`),
  and a go held while the code on disk moved holds the daemon exactly as an
  unheld go does. A restart drops every held go: the new daemon moves each
  held request back to `<name>.req` (`REQUEUE <name> (a held go does not
  survive a restart)`) and asks the operator again. The daemon reads a request
  once into memory and hashes and parses that same buffer, with no snapshot
  file; a request that is not a regular file (a FIFO or a symlink) is refused,
  and a held go whose ask time is in the future (the clock moved back) counts as
  expired. A passing dry-run changes
  nothing in the ask and the grant, and the request still needs the operator's
  go code.
- **Failures are reported.** A launcher that exits non-zero within the settle
  window logs `LAUNCH-FAILED <brief> rc=<n>`, and the request ends `.failed`.
- **It is bounded.** `--until <YYYY-MM-DD>` is required and may be at most 7
  days ahead; only the service unit may use `--until forever` (see "Run it as a
  service"). `<bucket>/bypass-queue/stop` stops the daemon. It refuses to
  start inside a Claude session (`CLAUDECODE` set) and holds one instance per
  queue (a pid lock in `bypass-queue/.lock.pid`, so it needs no `flock`).
- **It renews, if you ask it to.** A hand-started daemon ends at its `--until` date. `--renew auto|tap` keeps the 7-day
  limit on every lease and moves the end forward before it arrives: in the last `BYPASSD_RENEW_WINDOW` seconds (default
  86400, always shorter than the lease) `auto` sets the end to now plus 7 days and tells the operator
  (`RENEWED auto until=…`); `tap` sends a go-code ask first (`go <code> → renew away launches for 7 days`), asks again
  every `BYPASSD_TTL` seconds while unanswered, and stops asking after a `no`. The go is read from the operator only, in
  their own chat or the configured go-grants group, as for a launch, and a renewal go is taken while a launch is waiting for its own. The stop file always ends
  the daemon, and a daemon that is not running renews nothing, so a tap left unanswered ends the lease for good: nothing
  can restart it from Telegram, so choose `auto` when nobody can reach a terminal. `--renew` needs a dated `--until`;
  the service's `--until forever` has no end to renew. Every run writes `bypass-queue/.expiry` (0600: `expires=` epoch or
  `forever`, `until=`, `renew=none|auto|tap`, `pid=`), which `remote-setup.sh status` reads to show when away launches end. It finds the file through the bucket in the service config (`himmelctl bypass on`); it reads only that bucket, so a daemon started by hand on another bucket is not seen, and a configured bucket with no expiry record shows as partly set up.
  A renewed end lives only in the running process. The restart onto changed code is the unit's alone, so it never drops
  one; a hand-started daemon on hold for changed code keeps renewing, and when you restart it yourself the end is the
  `--until` you give, and an open renew ask is gone (the new daemon asks again with a new code).

## Starting and stopping it

The normal route is the service (see "Run it as a service"): `himmelctl bypass on` and `himmelctl bypass off`, from the
operator's own shell. The chief never starts it and a session cannot (`CLAUDECODE` is refused). On a Linux chief
station the station sync that runs after each handled merge asks himmel-update's `bypass_daemon` step
(`bypass-service.sh restart-if-changed`) to restart the unit onto the new code, so a merge that changes the daemon
needs no operator step. The doctor's `C103-bypass-launcher` row (`bash scripts/himmel-doctor.sh --only C103`) shows the
launcher's state and names the way back; a launcher that is turned off or not installed is INFO there, not a WARN.
The sync calls no `systemctl` or
`launchctl` itself. Where no sync runs (a merge the chief's waiter never handled, a macOS station), run
`bash <primary checkout>/scripts/himmel-update.sh --only bypass_daemon`; a session may run it, and a worktree's copy
does nothing. A request that is waiting for your go when the restart
lands is asked again with a new code, and the old code no longer works.

What still needs the operator: a unit that is enabled but not running (`himmelctl bypass restart`; the sync reads
`BEHIND:bypass_daemon-inactive` on every run until it is up; a later heal then clears it), a unit that is off or has a stop file, or whose unit file
differs from its template (`himmelctl bypass on`), and lingering that is off (`loginctl enable-linger <user>`).

Without the unit, the operator starts it from their own shell, never from a session:

```bash
nohup bash <repo>/scripts/station-ops/bypass-launchd.sh --bucket <bucket> --until <YYYY-MM-DD> >/dev/null 2>&1 &
```

On Linux put `setsid` before `nohup` to detach the daemon from your shell's session. On macOS start it from a
LaunchAgent (the worker window needs your GUI session); the daemon detaches each worker itself, with `setsid`
when present and perl's `POSIX::setsid` otherwise.

To replace a running instance, `touch <bucket>/bypass-queue/stop`, wait for
`stop file` in `daemon.log`, remove the stop file, then start it again. bash
holds the loop it parsed, and the daemon holds the registry and tiers it read at
start, so a new flag or tier reaches a running instance only after a restart.

A merged change to a file the daemon holds in memory puts a running daemon on
hold. The `WATCHED` list in `bypass-launchd.sh` is the one list of those files:
the daemon script, the tier file, the flag registry, `t3-maintainer-lib.sh`,
the four secret-sync files and `portable-timeout.sh`. A daemon under the unit
then restarts itself (see "Run it as a service"). The rest of this section is
about one you started by hand. Telegram tells you at once with a `bypass-failed` card:
"bypass-launchd runs older code than its checkout (<cause>). It reads no request
until you restart it: touch <queue>/stop, wait for `stop file` in daemon.log,
remove stop, start it again." Each waiting request gets one more card. Until you
restart it, no queued request is read or launched; the new instance removes
`.hold` at start and asks each waiting request. A hold that begins while the
daemon waits on a go is written and told when that wait ends, at most 6 h later.

Under the unit no such card comes, whether or not a sync runs after the merge. A unit sends a card when the new
code fails its start check, and says why; each request that waits then gets one more card. Act on that card, and act when the tick's
`station=BEHIND:` list (comma-separated, other components may sit beside it) names `bypass_daemon-failed` or
`bypass_daemon-inactive`, or `himmelctl bypass status` shows `active: no`. `-inactive` means the unit is enabled but not
running. `-failed` means the step itself returned an error, so read its line in `~/.himmel/state/station-sync.out` and
run `himmelctl bypass status` before choosing; when the unit is not running, `himmelctl bypass restart` is the way back.

`bypass-launchd.sh --check --bucket <bucket> [--request <file>]` reports without
starting anything. It runs the start checks (not the Claude-session refusal, the
lock, `--until` or the operator id) and, with `--request`, the same request check
the loop runs. It prints `accepted` or `refused: <reason>`, then `daemon: none`,
`daemon: live pid=<p>` or `daemon: live pid=<p>, holding (<cause>)`, and exits 0
(accepted), 1 (refused) or 2 (a start check failed). It takes no lock, reads no
operator id, sends nothing and exits before the loop, so it may run inside a
Claude session: it cannot start, stop or steer the daemon.

## Run it as a service

`himmelctl bypass on` installs the daemon as a service unit and starts it: a systemd user unit
(`himmel-bypass-launchd.service`) on Linux, a LaunchAgent (`com.himmel.bypass-launchd`) on macOS. Under the unit it
runs forever (`--until forever`, accepted only for the service manager's own main process, so a hand start keeps the
7-day cap), is restarted when it dies or hangs, and is back after a reboot.

| command | what it does |
|---|---|
| `himmelctl bypass on [--bucket <dir>]` | writes the unit, enables and starts it (Linux also enables lingering); the bucket (the directory holding `bypass-queue/`) is remembered; it also records `worker_tabs=1`, so the service's launches open as tabs, unless your shell has `HIMMEL_WORKER_SESSION_TABS=0`, which records none |
| `himmelctl bypass off` | writes the stop file, disables and stops the unit, so a reboot does not bring it back; when the bucket cannot be written (moved, or its volume gone) it prints that, still disables the unit and exits 0 |
| `himmelctl bypass restart` | clears a failed state and restarts it now; it needs an enabled service with no stop file, so after `off` it exits 2 and names `himmelctl bypass on` |
| `himmelctl bypass status` | read only: enabled, active, pid, linger, `unit: current\|STALE`, `code: current\|STALE`, heartbeat age |

`on`, `off` and `restart` refuse inside a Claude session. `on` exits 1 without enabling when a hand-started daemon
holds the bucket (stop it with the stop file, then run `on` again), and exits 2 changing nothing when the daemon's own
start check fails. On Linux, if lingering cannot be enabled (polkit may refuse
it) `on` still succeeds and prints the one command to run, `loginctl enable-linger <user>`; until then the daemon
starts at your next login instead of at boot. On macOS there is no lingering: the agent loads at your login (see below).
A restart that did not reach the running service (a failed `daemon-reload`) is recorded in
`~/.himmel/state/bypass-service/restart-pending`, so the next `on` restarts it even when the files already match. A template change shows as `unit: STALE` in `status`; run `on` again.

**Hang and crash recovery.** The unit is `Type=notify` with `WatchdogSec=300`: the daemon sends `WATCHDOG=1` on every
loop pass and around every call that can block, each of which is time-bounded (60 s send, 60 s fleet manifest, 120 s
preflight). A hung daemon is killed and restarted; so is a crash. On Linux the unit has `Restart=on-failure`, so a
clean exit (the stop file, or an expiry) and exit 3 ("already running") are not restarted, and after 5 failed starts
within 600 s systemd stops retrying; `himmelctl bypass restart` clears that failed state while the service is still
enabled. On macOS `KeepAlive` with `SuccessfulExit` false restarts after any unsuccessful exit, exit 3 included, every
10 s (`ThrottleInterval`), because launchd cannot exclude one exit status: a hand-started duplicate owner makes the
agent relaunch and exit 3 in a loop until the duplicate stops.
`NotifyAccess=all` is needed because `systemd-notify` is a child of the main process. launchd has no watchdog, so on
macOS the daemon starts a small watcher (`bypass-launchd.sh --watch`) that kills it when `bypass-queue/.heartbeat`
goes stale. On macOS the agent loads at your login, so a reboot only brings it back once the station logs in; the plist
and the watcher were tested on Linux and `launchctl` has not been run on a Mac.

**It restarts itself onto changed code.** On every loop pass the daemon compares the blob ids of the `WATCHED` files at
HEAD with the ones it started on. When one differs it stops reading requests, runs the new code's own start check
(`--check`), and exits 75. Both managers restart it on that code. It does this only between requests: a request that
waits for your go, or that is running after it, is finished first. A go that arrives after the change is not used; the
request stays queued and the new daemon asks it again. It waits until it has been up for 150 s, so its own restarts stay
under the unit's limit of five starts in 600 s. When the start check fails (an uncommitted edit, no operator id), it
stays up, sends one card with the reason and tries again every 150 s. The files it runs fresh for each request (the
launcher, the sender, the fleet manifest, the T3 preflight) need no restart and are not on the list.

**An update restarts it too.** himmel-update runs `bypass-service.sh restart-if-changed`: when the unit is enabled and
running and the daemon's recorded code ids (`bypass-queue/.loaded`) differ from what `bypass-launchd.sh --code-ids`
prints for the checkout, it runs the new code's start check and `try-restart`s it. When that check fails it leaves the
running daemon alone and reports `failed:` with the reason. It restarts it
through the service manager and checks it came back on the new code. On Linux it only issues `is-enabled`,
`is-active`, `show` and `try-restart`; on macOS it checks the job with `launchctl print` and restarts it with
`launchctl kickstart -k`. It never writes a unit, never enables or starts one, never clears a failed state, so it is
safe from a Claude-run update, and the manager starts the process with the unit's own environment, so the
`CLAUDECODE` refusal in the script is untouched. An off or stopped unit is left alone and the update names the
command to run (`himmelctl bypass on` or `himmelctl bypass restart`). A request that was waiting for your go when the
daemon restarts is asked again with a new code. While a request that carries your go is running, the update prints
`deferred:` and restarts nothing; the daemon restarts itself when that request is done. If the daemon dies in the middle
of one, the request is moved to `.failed` and not re-run. When the daemon has just exited to restart itself
(`bypass-queue/.restarting`), the update waits up to 30 s for it instead of calling it inactive.
On a Linux chief station the station sync runs the same step after each handled merge, and marks a unit that is enabled
but not running `bypass_daemon-inactive` in the station state until it is up. A heal runs the step only when the state
carries a `bypass_daemon-*` marker, and rewrites the marker from the step's fresh output, so it clears at the first
heal after the launcher is up. That heal waits out the 30-minute heal back-off like any other. An unchanged launcher
costs one `is-enabled`, one `is-active`, two `git` calls and one file read per run of the step.

**The manager's environment is not trusted.** Any process of your user can change the user manager's environment
(`systemctl --user set-environment`, `launchctl setenv`) and a restart makes it live. So the unit starts bash as
`-p` (which ignores `BASH_ENV`, `SHELLOPTS`, `BASHOPTS` and the like; the script refuses to run under the manager
without it), pins `HOME`, `PATH` (system directories only), the operator id file and the bridge root, and unsets the
test seams. The script takes `HOME` from the passwd entry and refuses a different one, ignores its own test seams, and
runs every child (launcher, preflight, fleet manifest, sender) from an empty environment plus an allowlist: `HOME`,
`USER`, `LOGNAME`, `PATH` (system directories, then your `~/.local/bin` and `~/.bun/bin`), a shaped `LANG`,
the runtime dir, `HANDOVER_DIR` when pinned, `HIMMEL_WORKER_SESSION_TABS` (`1` when pinned with `worker_tabs=1`, else `0`, so a service with no pin opens windows of its own), set to `join` for a launch that carries granted bypass flags (the daemon decides, in the service and in hand-start mode alike: any granted flag, `HIMMEL_BILLED_OK` included, turns a pinned `1` in the service, and any hand-start switch but `0` or `join`, unset included, into `join`; such a launch joins an existing shared workers window as a tab, with the flags only in that tab's command, and never creates, records or gets adopted as that window: with none open it opens a window of its own), the two bridge paths, a pinned bus address, the granted flags and the
worker effort and API names. The session names a headed terminal needs (`DISPLAY`, `WAYLAND_DISPLAY`, `XAUTHORITY`,
`XDG_SESSION_TYPE`, `XDG_CURRENT_DESKTOP`) are read by name as data and checked (`DISPLAY` must equal logind's;
the Wayland socket must exist; `XAUTHORITY` must be a file you own); a failed check, or no graphical session at all,
refuses the request before you are asked (`REFUSED-PREFLIGHT session env: <name> failed its check`).

**What this does not stop.** A Claude session can still start, kill, restart or `set-environment` the unit with plain
`systemctl`/`launchctl` calls, and the manager then starts the daemon without `CLAUDECODE`. That is no worse than
before (any process of your user could already start the script with `CLAUDECODE` unset); a Bash guard is a separate
follow-up ticket. Other ceilings: a process of your user can run a fake Wayland compositor with a socket in the
runtime dir; a worker the launcher starts without a `systemd-run` scope stays in the unit's cgroup, which
`NotifyAccess=all` admits (liveness only); `.heartbeat` and `.loaded` sit in the bucket, which any process of your user
can write (a forged heartbeat keeps a hung daemon alive, a forged `.loaded` only holds back an update restart, and
the daemon's own stale-code hold reads git, not the file); a name a worker needs later (`SSH_AUTH_SOCK`, proxy
settings) is not on the allowlist, so a launched worker runs without it.

Exit codes: 0 stopped or expired, 1 any other failure, 2 refused to start, 3 already running, 75 restarting onto changed code.

## Limits

A process running as the operator's user can append a forged `go <code>` line
to the bridge's `inbound.jsonl` if it can read the code from the bridge's
outgoing queue. The per-request code, the own-chat check, the fixed launch
shape, the flag and model allowlists and the 7-day bound limit the damage.
They do not prevent it. With the full flag list, a forged go can grant any
grant-tier flag, or a decision-tier flag with a made-up decision number; for
`CODEX_EXEC_RAW_OK` that lets the launched session start raw `codex exec`,
which runs under no Claude hook. A forged go on a `brake=off` request also
lifts the hourly spending brake for the one launch it approves. What runs otherwise is still a Claude session
under every other hook and the classifier. The daemon's check for uncommitted
changes runs inside the script it checks, so it stops an accidental edit or a
half-applied update, not a deliberate edit that removes the check; the floor
rows for `EDIT_ON_MAIN_OK`, `MAIN_REF_TRANSACTION_OK` and `DOCKER_PRIVESC_OK`
keep a go-launched worker out of the primary checkout. A switch no list holds
and no `_OK` or `_BYPASS` pattern matches, a role marker such as
`HIMMEL_RELEASE_MANAGER` and a path seam such as `HIMMEL_HOOK_INTEGRITY_DIR`
still pass through from the daemon's environment. A direct command or a named
station op on a go code, and a launch that runs only the approved brief, are
tracked in the backlog ticket on the approved brief, not built here. The same user can also swap or edit the brief after
the post-go sha check, before the launcher and the worker read it, so the
worker runs instructions the operator never saw, with the granted flag; the
fix is a launch from a root-held snapshot of the approved brief. Closing both
needs a root-owned station op that afk-sudo approves.

Tests: `scripts/station-ops/test-bypass-launchd.sh` runs the daemon with a
stub sender and a stub launcher on a temp bucket; `scripts/station-ops/test-bypass-service.sh` runs
the service script against a stub service manager.
