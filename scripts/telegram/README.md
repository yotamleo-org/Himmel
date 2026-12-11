# Telegram bun bridge (usage guide)

The **bun bridge** is a standalone poller that watches the Telegram bot for
inbound messages and spawns a bounded `claude "<prompt>" </dev/null` run per
message (see `run-prompt.md` for the prompt contract). It does **not** need a
live `claude --channels` session. It owns the `getUpdates` poller itself.

Two processes make it up:

- `supervisor.ts`. Restart loop + circuit breaker. Spawns `poller.ts`,
  respawns on crash with exponential backoff, trips after 5 immediate crashes.
  Writes `supervisor.pid` (its own pid + the live poller pid) so `--kill` works.
- `poller.ts`. The single `getUpdates` owner. Ingests messages, gates by
  allowlist, spawns the bounded claude run, delivers replies back to Telegram.

**Single-owner constraint:** Telegram allows exactly ONE `getUpdates` consumer
per bot token. A second poller (stale proc, or a `claude --channels
telegram-himmel` plugin session) causes `409 Conflict` storms and the bridge
goes deaf. Run exactly one per token. `restart-bridge.sh` (Linux/macOS)
serializes start/stop and sweeps stale pollers per instance; it cannot see a
`claude --channels` session, so keep that off the same token. See below.

---

## Typed privileged Telegram ops

The delta-grant op is **off by default** and requires its individual name in
`TELEGRAM_AUTO_ACTIONS`; `1`, `all`, `on`, `yes` and `true` never enable it. The legacy
launch op is retired and refuses regardless of configuration.
Only a whole, typed, non-forwarded message from the allowlisted operator in
an allowed chat enters the trusted bridge path. Captions, forwarded commands,
non-operators and free text cannot authorize these actions. The agent is not
in the trust path; direct calls carrying the Claude Code agent marker refuse
with rc=19. **Accepted trust ceiling:** like `merge-public`, this script relies
on the trusted bridge and the inherited `CLAUDECODE` marker, not cryptographic
caller provenance. A caller able to remove that marker is outside this check's
protection. Signed operator approvals via the bus are the planned design
upgrade; delta grants stay default-off, with an independent Opus judge before merge.

- `/launch-bypass-worker …` is **retired**: always refuses with
  rc=19, even when explicitly enabled and without an agent marker. Start hook
  workers at the station; a Telegram line never authorizes a hook-bypass launch.
- `/cr-grant-delta <pr> <full-reviewed-head-sha>` grants the operator's
  **post-cap fix delta**, not fresh full review rounds. The SHA must be a prior
  ancestor of the live PR head, with a successful critic review and a fixed
  (not deferred/disproved) finding on that PR's branch in the CR ledger.
  The PR must be in this repository (not a fork), and its branch must already
  have `.round` and `.head` state. An unspent/pending `.delta` refuses.
  Under the existing review-counter lock, the op rechecks the PR head, backs
  up `.head` and any spent `.delta` using timestamp suffixes in the same
  directory, writes the reviewed SHA to `.head`, and removes the spent
  `.delta`. **`.round` and `.verdicts` remain untouched.** Backup paths are
  included in the bridge audit line. It never fetches missing commits.

Every executed or forwarded-refused attempt produces the existing bridge
`auto-action-audit.log` record. Delta results distinguish `delta-granted`,
`head-moved` and `error`; replies preserve the executor rc. Bad argument shape
returns 1, invalid paths/state 3, missing eligible review or pending delta 4,
local I/O/lock failures 6, PR query/fork refusal 13, non-ancestor/equal or moved
head 15, and agent-session refusal 19. Enabling delta grants is an operator
step after security review; adding the name to the dispatch table does not
enable it. The launch op always returns 19 with station migration instructions.
Slash chief requests, staleness refusal, emergency `/lockdown` and its
station-only reset are documented in [the adopter guide](../../docs/telegram-bridge.md#slash-chief-requests-and-emergency-lockdown).

### Break-glass ops

Typed station ops for an operator who is away from the station. They use the
same trusted path as `/cr-grant-delta`: operator id, allowed chat, a whole
typed non-forwarded message, the stale window, the `CLAUDECODE` refusal (rc=19)
and one `auto-action-audit.log` line per attempt. `auto-action.sh` hands them to
`break-glass.sh`, which owns their rc space. Every op is off by default and
**must be named individually** in `TELEGRAM_AUTO_ACTIONS`; the `=1`/`all`
aliases never enable one. The names are: `station-status`, `revert-main`,
`repin-hooks`, `launch-worker`, `cr-reset`, `close-wrapped`, `relaunch-chief`,
`restart-bridge`, `allow-rule`.

Every op except `/station-status` is **confirm-coded**. The bridge replies with
a one-time 8-hex code and runs nothing; the op runs only when the same operator
sends `/confirm <code>` in the same chat within 5 minutes. Break-glass ops and
their `/confirm` run only in the operator's private chat with the bot: in a
group they are refused (`refused-group`), and a group `/confirm` burns the
pending code. Other auto-actions keep their usual chat rules. A wrong, expired
or other-user `/confirm` burns the code. A replayed code finds
nothing, and a newer op replaces an older pending code. The code is never
written to the audit log (results: `confirm-issued`, `confirm-refused`,
`refused-group`, `break-glass-ok`, `refused-agent`, `error`).

| Command | Effect |
|---|---|
| `/station-status` | Read-only: host, load, memory, primary branch/sha/clean, usage, today's VM test spend per account (one `vm spend today:` line, UTC day, shown only when the VM cost ledger has a row for today), chief census (unnamed rows labelled), last tick, and live waiters (heartbeat under 10 min) plus one stale-waiter summary line. Bounded well under 40 lines. |
| `/revert-main <pr>` | Only for the PR whose merge commit is the default branch's current HEAD (any other PR is refused, naming the HEAD PR, and it is checked again before every merge attempt, retries included: if main moved, the revert PR is left open). Opens GitHub's revert PR, squash-merges it with `--admin`, then fast-forwards the primary. A repeat for the same PR never reverts again: it only re-syncs, and a failed sync says "already reverted, sync failed". |
| `/repin-hooks` | Fast-forwards the primary checkout to origin (clean, on the default branch, no divergence), then checks `scripts/hooks` and `scripts/guardrails` match origin (rc 24 if not). |
| `/launch-worker <N-label> [--hook-bypass]` | Resumes the one fleet-manifest worker with that label in its own linked worktree, or starts a fresh one from the `launch-<label>.sh` that `<fleet>.launchers.sha256` records (`gen-briefs.py` writes that line when it writes the launcher into its bucket). A launcher runs only if its sha256 still matches, and only a linked worktree of the primary checkout is resumed. `--hook-bypass` is accepted only for a sha256-recorded launcher; a manifest worker is refused with it. |
| `/cr-reset <pr>` | Runs `scripts/cr/cr-reset.sh`. For an open, same-repo PR, under the review-counter lock, it backs up `.head`, `.round` and `.delta` with timestamp suffixes, and that is the reset. |
| `/close-wrapped [<N-label>]` | Runs `close-wrapped-worker.sh` for that worker, or for every fleet worker. That script's own checks (lock free, tail `WRAPPED`) still decide; no pids are taken. |
| `/relaunch-chief [<name>]` | `chief.sh next --arm --name <name>` (default `console`) from the primary. |
| `/restart-bridge` | Restarts `telegram-bridge.service` (systemd user unit) from a detached transient timer, 3 s later, so the reply goes out first. |
| `/allow-rule <id>` | Adds the one rule `allow-rules.json` maps `<id>` to into the primary's untracked local settings file; idempotent, backed up. |

**`--admin` is break-glass.** `/revert-main` bypasses branch protection on the
revert PR. It is operator-initiated, confirm-coded and audited, and it reverts
only the merged PR that is the default branch's HEAD.

**`--hook-bypass` narrowly reverses the earlier bypass retirement for workers.** `/launch-worker` with
`--hook-bypass` exports only `HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1`. Every other
`*_OK` variable, `TELEGRAM_BOT_TOKEN` and `TELEGRAM_OWN_POLLER` is scrubbed from
every child. It cannot name a path: only a label that resolves to a
sha256-recorded launcher (a manifest worker is refused with it). `/relaunch-chief` takes no bypass, and
`/launch-bypass-worker` stays retired.

**Lockout recovery** (a merged hook change locks every tool, as #2202 did):
send `/revert-main <pr>`, then `/repin-hooks`, then relaunch what died with
`/launch-worker` or `/relaunch-chief`.

**`/allow-rule <id>`** applies ONE pre-reviewed permission rule
for a command shape the classifier keeps denying. The id is looked up in the
checked-in registry [`allow-rules.json`](allow-rules.json) (`{"<id>": "<exact rule text>"}`);
the message never carries rule text, an id that is not in the registry is
refused (rc 26), and a registry entry that is not one clean line of text is
refused. The rule is added to `permissions.allow` of the primary checkout's
**untracked** `.claude/settings.local.json` (never the tracked `settings.json`,
which would dirty the primary and break `/repin-hooks`' ff-only pull). It is
idempotent (a rule already present writes nothing and makes no backup) and the
previous file is copied to `<file>.bak-<epoch>-<pid>` before every write. A target
that is not a JSON object with an array `permissions.allow` is left alone
(rc 27). The confirm prompt shows the rule text, and `/confirm` hands the
executor the sha256 of exactly that text: `break-glass.sh` refuses
(rc 26) when the registry's text at execute time hashes differently, and a
registry that is not one BOM-free JSON document is refused (rc 26). Add a rule
by PR to `allow-rules.json`: that review is the control.
The name is `allow-rule` in `TELEGRAM_AUTO_ACTIONS`, like the other break-glass ops.

## Human, quick commands (Linux, macOS)

`restart-bridge.sh` covers happy-path start/run/stop/status, the stale-lock
recovery `flock` gives for free, and a pidfile ledger used as an identity source
with a **staleness refusal** (a recorded pid whose process started after the
ledger was written is refused). It does **not** ship the `-FromLedger` verb
itself, orphan `bun server.ts` detection, or the offset/heartbeat
progress-proof verify, so it does not prove no-409/real progress after launch.
Those remaining gaps are a known limitation, not silently dropped; see the
script's own header comment for the full honesty note.

One platform caveat inside that: the stale-lock recovery is what `flock` gives
for free, and **stock macOS ships no `flock`**. The script does not fail there. It prints a named WARNING and
proceeds without the lock, so start/stop/status still work and only the
serialization of CONCURRENT start/stop calls is lost. Install `flock` (Homebrew's
`util-linux`) if you want that back.

```bash
# Start (or restart) the bridge, kills any stale bridge procs belonging to
# THIS instance (see below), starts ONE supervisor detached (nohup), returns.
bash scripts/telegram/restart-bridge.sh start

# Status only, report bridge process(es) found, touch nothing.
bash scripts/telegram/restart-bridge.sh status

# Foreground: same lock + same sweep, but exec the supervisor in the
# foreground instead of detaching. This is what the systemd unit runs.
bash scripts/telegram/restart-bridge.sh run

# Point at a non-default repo root.
bash scripts/telegram/restart-bridge.sh start --repo /path/to/himmel
```

**Kills are instance-scoped.** Matching `supervisor.ts` /
`poller.ts` on the command line only narrows the *candidates*. Every himmel
checkout runs those same entrypoint names, so name-matching alone once let a
sandboxed test fixture SIGKILL the operator's live bridge. A candidate is
killed only if it is also this instance's: recorded in this bridge root's
`supervisor.pid`, or running with a working directory equal to this
instance's `scripts/telegram` (the cwd source is what still catches stale
orphans). A candidate whose cwd cannot be read and which is not in the
pidfile is left alone, with one WARNING on stderr.

A ledger entry counts only while it is **not stale**, i.e. the process did not
start *after* the pidfile was written. That single check is what lets both
identity sources coexist: without it, honouring the ledger across checkouts
would license killing another checkout's supervisor that merely inherited a
recycled pid. When a timestamp cannot be read at all the check reports
*undeterminable* rather than guessing, and that licenses ownership only where
the cwd is unreadable too (the macOS/no-`lsof` host, which must still be able
to stop its own bridge), a readable but mismatching cwd is evidence and is not
overridden. So on a host that reads cwds but not timestamps, a shared-root
instance stops being swept: a possible `409` accepted rather than possibly
killing a stranger's bridge.

*One poller per token* is preserved whenever two configurations share **either**
the bridge root (one shared `supervisor.pid`, e.g. a git worktree and the
primary checkout under one `$HOME`) **or** the checkout (one shared bridge dir),
either way they still sweep each other. Only when the roots **and** the
checkouts both differ are they isolated; on the same bot token those can now run
concurrently and Telegram will answer one with `409 Conflict`. That is
deliberate. The old "protection" was an indiscriminate machine-wide kill.
`start`/`run`/`stop` instead print one WARNING naming how many foreign bridge
processes they left alone; running exactly one bridge per token is an operator
responsibility.

Two roots sharing a checkout are deliberately not separated: from the outside,
"my own orphan from a previous run" and "another root's live bridge" are
indistinguishable when both run from the same directory, and reclaiming that
orphan is what the cwd source is for.

A test fixture should export `HIMMEL_TEST_FIXTURE=1`: under that marker,
`start`/`stop`/`run` refuse with **rc=3** if `BRIDGE_ROOT` is unset, or if
`--repo` points at a real checkout, i.e. the target bridge dir is inside any
git work tree, not merely the launcher's own (that case gets its own, more
pointed message). So a fixture can never operate on a real bridge by accident.
The work-tree test is unconditional: it walks up looking for a `.git` entry in
pure shell, with no `git` binary to be missing, so there is no host on which
the guard quietly stops guarding.
(`scripts/ci/run-shell-tests.sh` exports it for every suite it launches.)

`start`/`run` also refuse with **rc=4** when another launcher's
handoff is still in flight, a short window after `nohup`/`exec` where the
future supervisor is already a live process but not yet visible to the
`ps`-based candidate scan, so a concurrent launcher would otherwise find
nothing to sweep and start a duplicate (two pollers on one token, `409
Conflict`). Both verbs write a launch marker file,
`<bridgeRoot>/supervisor.launching`, while still holding the lock, naming the
pid about to become the supervisor; a launcher that finds it still alive, not
yet visible, and younger than 30s refuses rather than sweep or launch. The
marker self-clears once the supervisor becomes visible or its launcher dies,
so it never wedges a later `start`, see
`docs/internals/telegram-bridge.md`'s "Launch handoff" section for the full
three-part rule.

### Stop the bridge

```sh
# Graceful: reads supervisor.pid, kills supervisor first (so it can't respawn
# the poller in the gap), then the poller.
bun --cwd scripts/telegram supervisor.ts --kill
```

`--kill` return codes: `0` = killed/already gone · `1` = pidfile absent (not
running) · `2` = pidfile unreadable/corrupt, or a kill signal failed (e.g.
EPERM) → bridge MAY still be running, check manually (the pidfile is kept on
signal failure so a retry can still find the bridge).

POSIX equivalent: `bash scripts/telegram/restart-bridge.sh stop`, kills only
the bridge's own supervisor/poller processes, serialized under the same
token-scoped lock `start` uses.

### Logs

```sh
tail -n 20 ~/.claude/channels/telegram/supervisor.log
```

A **clean, idle** poller logs nothing (the 30s long-poll is silent on success).
Repeated `getUpdates not ok: Bad Gateway` = Telegram-side 502 (transient,
usually clears on its own or after a restart). Repeated `409 Conflict` = a
second poller is alive. Restart to reclaim single ownership.

---

## Human, survive a reboot (manual, one-time)

The bridge is a detached process; nothing relaunches it after a reboot unless
you register the unit **yourself** (Claude's auto-mode blocks creating
persistence on your behalf, by design).

### Linux (systemd user unit + linger)

The POSIX twin installs a systemd **user** unit
(`scripts/telegram/systemd/telegram-bridge.service`) instead of a scheduled
task. Preferred: let the install wizard's bridge-persistence step render and
enable it for you (`scripts/himmelctl/lib/bridge-persistence.js`'s
`installSystemdUnit` + `enableLinger`), it substitutes the unit's
`@HIMMEL_REPO@` placeholder with your checkout path and runs the commands
below on your behalf. Once installed, don't hand-edit the unit file; re-run
the installer instead (it owns the substitution/escaping).

The unit is `Type=simple` and its `ExecStart` is
`restart-bridge.sh run`. The bun supervisor is the unit's own MAINPID, so
`Restart=on-failure` genuinely brings the bridge back when the supervisor
dies (including on a signal). `StartLimitIntervalSec=600` +
`StartLimitBurst=5` bound that: `supervisor.ts`'s circuit breaker halts with
`exit 1` when the poller keeps crashing immediately, and without a start limit
`Restart=` would relaunch it every 10s forever and silently override the
breaker. Five restarts in ten minutes leaves the unit `failed`, for a human
(`systemctl --user reset-failed telegram-bridge.service` to clear it once
you've fixed the cause). It was `Type=oneshot` + `RemainAfterExit=yes`
around a detached `start` in earlier versions, which made systemd blind to the
supervisor: the unit reported `active (exited)` right through a dead bridge.
**If you installed the unit before that change, the copy in
`~/.config/systemd/user/` is stale. Re-run the installer to pick up the new
shape.**

Whichever way it lands, the unit alone is not enough. Without linger it
stops the moment you log out:

```bash
systemctl --user daemon-reload
systemctl --user enable --now telegram-bridge.service

# Linger keeps YOUR systemd user instance (and this unit) running after you
# log out, e.g. over SSH after the session closes, or across a headless
# reboot before any login. Skip it and the bridge dies at logout.
loginctl enable-linger "$USER"
```

Check status: `systemctl --user status telegram-bridge.service` /
`journalctl --user -u telegram-bridge.service`; check linger:
`loginctl show-user "$USER" --property=Linger`.

---

## LLM (Claude session), how to spawn / check the bridge

When asked to "start the telegram bridge":

1. **Check first**. Never blind-start (a second poller = 409 storm):
   ```
   bash scripts/telegram/restart-bridge.sh status
   ```
2. **Start / restart**. The launcher is idempotent (kills stale, starts one):
   ```
   bash scripts/telegram/restart-bridge.sh start
   ```
   Treat exit `0` as success.
3. **Verify health**. Tail `~/.claude/channels/telegram/supervisor.log`. An
   empty / silent log after start = healthy (long-poll is silent on success).
   `Bad Gateway` = Telegram 502, transient. `409` = second poller still alive.
4. **Do NOT** `pkill bun` (nukes unrelated bun work, the auto-mode
   classifier refuses it anyway). The launcher already scopes its kills to the
   bridge procs only.
5. **Do NOT** open a `claude --channels telegram-himmel` session while the bun
   bridge is up. That is a competing `getUpdates` owner. The two bridges are
   mutually exclusive per token.

The bun bridge and the `telegram-himmel@himmel` **plugin** bridge
(`claude --channels`, MCP-managed) are two different paths to the same bot
token. Pick one. This guide covers the **bun** bridge.

### The spawn stamps and the descriptor

Every bounded run the poller spawns carries `HIMMEL_BRIDGE_CHAT=<chat id>` in
its start-up env, taken from the session's parked `chat_id`; an empty value
means the session has no chat. The poller also hands `runSession` a
`BridgeSpawn` descriptor, `{ session, chat, routed, releaseWrite }`.
`releaseWrite` is true only when the chat is the operator's DM
(`operatorChatId`) and every line the run reads carries `"operator":true`.
Nothing the model writes sets either. At start-up the poller writes
`<bridge root>/poller-epoch`, holding the integer in
`scripts/telegram/bridge-envelope-epoch.txt`; a missing or non-integer file
writes nothing and removes any stale stamp. Restart the bridge after that file changes.

### The bridge envelope

Every bridge spawn (DM, ticket, group and cwd-routed) runs inside an envelope
that `run.ts` builds from the descriptor at spawn:

- `--permission-mode dontAsk` with `--setting-sources ""`, so the permission and
  sandbox keys come only from the envelope's `--settings`. The user and project
  hooks, deny and ask rules and env are carried in. A managed scope that would
  widen the lists refuses the spawn.
- The allow list: `Read`, `Grep`, `Glob`, `Bash` (sandboxed), `WebFetch`,
  `WebSearch`, the profile's MCP tools, and `Edit` only under the write roots.
- The write roots: the session's `outbox.jsonl` and `context.md` (the rest of
  its folder is the poller's, and a link in either refuses the spawn),
  `<bridge root>/outgoing/`, and the whole vault the session spawned in. The
  poller writes its own session files through a random, exclusively created
  tmp name and never follows a link. A vault cannot be narrowed to folders:
  the sandbox mounts an allowed folder inside a denied one read-only, so a set
  `telegram.bridgeVaultRoots` in `~/.himmel/config.json` refuses the spawn.
- Denied for every tool and in the sandbox: the handover root, the primary
  checkout and its worktrees, `~/.himmel/`, the vault's `.git/hooks`,
  `.git/config`, `.git/info` and `.git/modules` (the rest of `.git` stays
  writable, so a session can commit), its `.gitattributes` and `.gitmodules`,
  the cwd's `.claude/`, `.mcp.json`, `CLAUDE.md` and `_CLAUDE.md`, the poller's
  own files and every other session's folder, the release folder's signed files
  and key, and the fixed `host-ns` path. A deny wins inside a write root.
- The Bash sandbox opens the Jira host and GitHub, and no Unix socket.
  `telegram.bridgeEgress` maps a chat id to the extra hosts its Bash may reach,
  e.g. `{"-100123": ["ha.lan"]}`; unset, no chat gets an extra host.
- On a granted spawn (the operator's DM, every delivered line the operator's),
  two commands run outside the sandbox, each with one allow rule and no env
  prefix: `bash <primary>/scripts/handover/arm-resume.sh …` (DM `/arm`) and
  `node <primary>/scripts/jira/dist/index.js create …`, the only way the
  release folder is written. `arm-resume.sh` writes `export
  HIMMEL_BRIDGE_SESSION=1` into the session it schedules, so the operator fence
  refuses that session's honest operator verbs. Every other `jira` verb stays
  sandboxed. `headed-arm-worker.sh` is not excluded.

Every root is realpathed at spawn and a symlinked root refuses the spawn.
`scripts/telegram/smoke-bridge-sandbox.sh` (billed, `HIMMEL_BILLED_OK=1`) is the
live proof (P1); `bridge-envelope-epoch.txt` holds `1` only after it passed.

#### Legacy chats: `telegram.bridgeLegacyChats`

A chat listed in `telegram.bridgeLegacyChats` in `~/.himmel/config.json` (an
array of chat ids, or `"*"` for every chat) spawns as it did before the envelope:
- no envelope;
- `bypassPermissions` for a vault or cwd-routed chat;
- the user and project setting sources;
- unsandboxed Bash and full network.

It keeps `HIMMEL_BRIDGE_SESSION=1`. The poller adds `HIMMEL_BRIDGE_LEGACY=1` beside the
marker, so `arm-resume.sh` does not carry the marker into the session the chat
arms. A marked ancestor without that flag still marks the arm.

A session with no stamped chat is never legacy. An absent key leaves every chat in
the envelope. A malformed key, or a config that does not parse, logs a
`telegram.bridgeLegacyChats` line on each spawn and also leaves every chat in the
envelope. The poller reads the key on each spawn, so a change needs no restart.

### The operator-words verifier

`bun scripts/telegram/operator-words.ts --update <update_id>` decides whether the
poller's log holds the operator's own typed line for that update. It reads
`inbound.jsonl` then `inbound.jsonl.1` under the bridge root and the access file
at their default paths; the CLI takes no root or access flag. It prints one JSON
line (`update_id`, `from`, `chat_id`, `ts`, `message_id`, `text`, and `reply_to_text`
when the log has it, the `text` unchanged) and exits 0, or prints one reason line
on stderr and exits 1. It refuses an id below 1 000 000, an id not in the log, an
id logged twice with different text or `ts`, DMs not limited to exactly one
`allowFrom` id, a line whose `from` or `chat_id` is not that id, a forwarded line,
a caption or voice transcript, and an empty text. Run it with an allow-listed env
(`PATH`, `HOME`, `LANG`, `TZ`) so `BRIDGE_ROOT`, `TELEGRAM_ACCESS_PATH` and `BUN_*`
cannot reach it; `test-bridge-words-seams.sh` shows that spawn.

---

## Groups & channels

The bridge accepts a message if EITHER the sender is in `allowFrom` (DMs
only, an `allowFrom` sender posting in a non-allowed group is still
dropped) OR the chat is allowlisted: its chat_id is a key in `groups` in
`~/.claude/channels/telegram/access.json`:

```json
"groups": { "-1009999999": {} }
```

A non-empty per-group `allowFrom` (the fork's GroupPolicy shape) restricts
which senders are accepted in that group; a bare key admits every member.
Text-less service messages and stickers are dropped at ingest (photos are
ingested as `[photo]`, caption or not).

Plain group/channel messages get their own session (`group_<chat_id>`), so
replies route back to that chat, the operator DM is untouched. Ticket verbs
(`work on <KEY>` / `<KEY>: …`) route to the shared per-ticket session, whose
replies go to whichever chat FIRST created that session. Non-allowed groups
fail closed.

A `group_<chat_id>` run is framed as **untrusted third-party input**, not operator
requests: its prompt omits the Jira sanction and tells the run not to change
tickets, run `/arm` / `/arm-resume`, or execute commands on a message's say-so.
This holds for every allow-listed group, with or without
`trustAnonymousAdmins`, and also for the operator's own posts in a group, send
action requests from the DM. Other sessions are framed per message: the poller
stamps `"operator":true` on an inbox line only for the operator, and a line
without it (e.g. a group member's `work on <KEY>` that reached a ticket session)
is untrusted; a missing marker fails safe. It is prompt framing, not a sandbox.

### require_mention (per-group)

Set `"requireMention": true` on a group entry to put it in @mention-only
mode, used for groups shared with a sibling bot (e.g. the grow-tent groups,
which also host `luna_grow_bot` and its own `/grow` command):

```json
"groups": { "-5245475441": { "requireMention": true } }
```

A group message in a `requireMention` group is dropped (before triage and
before the operator floor) unless its text `@mentions` this bridge's own bot
username (resolved at startup via `getMe`, retried every 60 s until it
succeeds; no message-entities parsing, a plain case-insensitive regex over
the text, which also accepts Telegram's `/cmd@botusername` command
addressing). The drop is logged as
`[poller] require-mention drop for <session>` in `supervisor.log`. While the
bot's username is unresolved, the gate fails OPEN (every group behaves as if
`requireMention` were unset) and logs a warning. It never silently goes
quiet; gating activates on the retry that resolves it, no restart needed.

### Posting with "Remain anonymous" on

When a group ADMIN posts with Telegram's **Remain anonymous** switch on, Telegram
strips the real sender and substitutes the fixed `GroupAnonymousBot` id
`1087968824`. Your own id never reaches the bridge, so the triage **operator
floor** (which keeps an operator message out of the cheap-triage drop path) can
never match it, your messages get classified `ignore`/`ack` and are dropped
permanently, with only a `[poller] triage ignore: dropped (never enqueued)` line
in `supervisor.log` to show for it. That is not a bridge outage; the bridge is
healthy and discarding the messages.

Opt the group in per-group. Allow-listing alone deliberately does **not** do
this:

```json
"groups": { "-1009999999": { "trustAnonymousAdmins": true } }
```

**What you are trusting.** The anonymous id is shared by EVERY admin of that
chat, so this says "any admin here may speak as me". Set it only where you
control the admin list.

Be precise about what the flag does and does not change, because the honest
answer is not "triage only":

- It does **not** grant any new capability. Allow-listing the group already lets
  every member submit work to the bridge (see the trust warning below), and
  the spawned run treats only inbox lines carrying the per-message `"operator":true`
  field as the operator's requests (`run-prompt.md`); the poller stamps that field
  per sender, not per session. What the flag changes is narrower
  than "gets answered": an opted-in group's anonymous posts are guaranteed to be
  **enqueued** rather than subject to the classifier's ignore/ack verdict.
  Ordinary group messages stay fully triaged, and an enqueued message still waits
  if that session is already running. Enqueue is the guarantee, not an immediate
  run. The verdict it bypasses was never a security boundary either: the triage
  gate is a cost filter and is fail-open (a classifier error returns spawn-high).
- It is **not** wired into the `/arm` auto-command surface. An anonymous `/arm`
  is refused by `autoGate.authorize` and falls through to ordinary chat, because
  an anonymous post cannot distinguish you from a co-admin.

**If the group also has a per-group `allowFrom`, the flag alone is not enough.**
A non-empty per-group `allowFrom` restricts senders at INGEST (before any
triage runs), and the substituted `1087968824` is not your real id, so an
anonymous post is rejected there and the floor never sees it. That rejection is
correct (the restriction is deliberate and this flag must not quietly undo it),
but it means a restrictively-configured group still loses anonymous posts
silently. To admit them, add `1087968824` to that group's `allowFrom` as well:

```json
"groups": { "-1009999999": { "allowFrom": ["<your-id>", "1087968824"], "trustAnonymousAdmins": true } }
```

Understand what that costs: the id is shared, so listing it admits the anonymous
posts of **every** admin of that chat, the same trust statement
`trustAnonymousAdmins` makes, now also at the ingest gate. If you are not willing
to make it, the alternative is to turn "Remain anonymous" off for that group.

**Deploying it:** `access.json` is read at poller startup, so the flag takes
effect only after a bridge restart,
`bash scripts/telegram/restart-bridge.sh start`. Verify with a real post from
that group: `supervisor.log` should show
`[poller] triage <verdict> → spawn-low (operator floor) for group_<chat_id>`, or
no triage line at all if the classifier already said spawn. A fresh
`dropped (never enqueued)` line means the flag did not take. Check that the
chat_id key matches exactly (including the leading `-`) and that the restart
actually reloaded.

**Trust warning:** allowing a group trusts EVERY member of it, any member
can drive the bridge: chat text spawns bounded claude runs (prompt-injection
risk), and `work on <TICKET>` / `stop <TICKET>` verbs dispatch/halt ticket
sessions. Only allowlist groups whose full membership you control.

Operator-side requirements:

- **Groups**: BotFather privacy mode must be OFF (`/setprivacy` → Disable) or
  the bot must be a group admin, otherwise the bot never sees plain text.
- **Channels**: the bot must be a channel admin (posts arrive as
  `channel_post`, anonymous, gating is by chat_id only).

  > **Warning, channels must use an empty entry `{}`** (no `allowFrom`).
  > Channel posts have no `from` user: the poller falls back to
  > `sender_chat.id` (the channel's own `-100…` id), so a non-empty
  > `allowFrom` of user ids will never match and every post is silently
  > dropped (fails closed). Use `"-100xxxx": {}` with no `allowFrom` key, or
  > omit `allowFrom` entirely.
- A basic group's chat_id changes if Telegram migrates it to a supergroup
  (`-100…`). Re-add the new id to `groups` if that happens.

To discover a chat_id: post in the chat once. If the chat isn't allowed yet,
the poller logs `gated out chat <id>` to `supervisor.log`; once allowed, the
message lands in `~/.claude/handover/bridge/inbound.jsonl` with its `chat_id`.
The poller reads access.json ONCE at startup. Restart the bridge after every
allowlist edit.

**Verified live (2026-06-10 acceptance):** an allowlisted group,
plain message ingested, bounded run replied INTO the group, DM untouched;
an allowlisted channel, first post surfaced its id via the gated-out log,
allowlisted + restarted, posts then processed with replies into the channel.

## Privileged auto-commands: `/arm`, `/mergepub`, `/restart` (default OFF)

These commands are executed by the TRUSTED bridge itself rather than by a spawned
Claude session. The agent is never in the trust path:

| Command | Op name | What it does |
|---|---|---|
| `/arm <ticket-or-path> [at HH:MM\|auto\|smart]` | `arm-resume` | schedules a resume session via `arm-resume.sh` (time defaults to `smart`) |
| `/mergepub <pr> <sha12>` | `merge-public` | SHA-bound squash-merge of a PUBLIC propagation PR |
| `/restart` | `restart` | bounces the POLLER, supervisor respawns it (rung 1) |
| `/restart full` | `restart` | unsupported (rung 2): answers `restart-unsupported` (rc 20), restart the bridge by hand |

**All ship disabled.** Enable per-op with `TELEGRAM_AUTO_ACTIONS`, read from the
bridge's own `~/.claude/channels/telegram/.env` (the file that already holds
`TELEGRAM_BOT_TOKEN`) **or** the poller's process env, a process env var wins.
Restart the bridge to apply.

`TELEGRAM_AUTO_ACTIONS` is the *only* key that takes a process override.
`TELEGRAM_BOT_TOKEN` is read from that file and nowhere else, because the repo
`.env` holds a different bot's token for the jira-nudge relay.

```ini
# ~/.claude/channels/telegram/.env
TELEGRAM_AUTO_ACTIONS=arm-resume,merge-public
```

Rules worth knowing before you edit that line:

- The ops this section covers are `arm-resume`, `merge-public` and `restart`; the
  delta-grant and break-glass names above are also valid, and every explicit-only one must be
  named. Unknown tokens are dropped, so `TELEGRAM_AUTO_ACTIONS=arm` enables **nothing**. The poller now
  logs a startup `WARNING: … enables NOTHING` naming the bad tokens (before
  that it was silent and indistinguishable from "off").
- `=1`/`all`/`on`/`yes`/`true` enable the non-explicit ops (`arm-resume` + `restart`)
  but **never** `merge-public`, the delta grant or a break-glass op. The
  public merge is `EXPLICIT_ONLY`. It must be named, so an operator running `=1`
  cannot silently inherit the capability.
- `/mergepub` needs a **12+ hex** SHA (`[0-9a-f]{12,40}`). A 7-hex one fails the
  router regex and reads as ordinary chat.
- Launching the bridge with `TELEGRAM_AUTO_ACTIONS=` (defined but empty) is the
  one-run kill switch: an explicitly empty process value beats the file, so it
  turns file-enabled ops off without editing anything.
- A disabled or unmatched auto-command is not an error: it never enters the
  auto-action path, it routes as normal chat. So the first question for any
  command that "did nothing" is whether it MATCHED at all, and
  `auto-action-audit.log` answers it, because a matched command always leaves a
  line there and an unmatched one never does. The `result=` labels:

  | Label | Meaning |
  |---|---|
  | `armed` / `already-armed` / `ambiguous` / `no-match` | `/arm` outcomes |
  | `merged` / `not-green` / `head-moved` / `no-open-pr` | `/mergepub` outcomes |
  | `restarting` | `/restart` accepted and fired |
  | `restart-unsupported` | `/restart full` (rc 20), or a build with no restart dep wired |
  | `refused-forwarded` | the injection kill-switch, any op, forwarded |
  | `error` | any op, any other non-zero rc |

  No line at all means it never matched: check the three points above (enabled?
  named explicitly? `/mergepub` 12+ hex? `/restart` with no trailing words?).
- Guards are unconditional and fail-closed: operator-only sender, typed (not a
  caption), not forwarded, whole-message match. Every attempt, executed or
  refused, appends a line to `~/.claude/handover/bridge/auto-action-audit.log`.
  One line each, with one exception: an accepted `/restart` logs `restarting`
  when it fires and a SECOND line (`error`, with the rc) if the fire itself
  failed. The acceptance and the outcome are separate events, because the
  process expects not to survive the first one.

### Which `/restart` do you want?

The bridge can bounce itself, but the two rungs pick up different things, and the
difference is the **environment freeze**:

| | `/restart` (rung 1) | `/restart full` (rung 2) |
|---|---|---|
| What restarts | the poller only | supervisor + poller |
| Mechanism | poller exits 0, `supervisor.ts` respawns it | unsupported on every platform (rc 20) |
| Picks up | anything re-read from a FILE at startup, incl. `TELEGRAM_AUTO_ACTIONS` | n/a |
| Cost | ~instant | n/a |

Rung 1's respawn inherits the supervisor's environment, frozen when the operator's
shell launched it. Rung 2 has no executor: `/restart full` answers
`restart-unsupported` (rc 20) on every platform, without a "restarting" ack, so
use rung 1 or `bash scripts/telegram/restart-bridge.sh start`.

**Bootstrap, once:** enabling `/restart` for the first time requires a restart, by
hand, because the flag is read at poller startup. `bash scripts/telegram/restart-bridge.sh start`.
After that the bridge can bounce itself.

Semantics + threat model: [`docs/internals/enforcement.md`](../../docs/internals/enforcement.md).
Where each knob is set: [`docs/configuration.md`](../../docs/configuration.md).

## AFK sudo approval: `approve <id> <nonce> <code>` / `deny <id>` (default OFF)

An AFK session that needs one privileged command asks for it with
`scripts/lib/afk-sudo-request --session S --ticket T -- systemctl restart x.service`
(or `scripts/lib/afk-run` for the `run` kind). Root sends the facts (the command, cwd,
session, ticket, the 8-letter id and a 4-character nonce) through a second bot, the
**notice bot**, whose token only root can read. This bot sends you only the id with
Approve / Deny buttons. Tap Approve and answer the prompt with `<nonce> <code>`
(the nonce from the notice-bot message, the 6-digit code from your authenticator app),
or type `approve <id> <nonce> <code>`; `deny <id>` or the Deny button refuses. The
command runs once, only if the right nonce and a valid code arrive inside the window.
Root then sends the result (exit status, and on failure the last redacted stderr lines)
through the notice bot. A session can write to this bot's chat but never to the notice
bot's, so a request message without the right nonce cannot get anything approved.
Detail: [`docs/internals/afk-sudo.md`](../../docs/internals/afk-sudo.md).

The code is checked by a root-owned helper, never by the bridge or the session.
The helper is `/usr/local/libexec/himmel/afk-sudo`, installed from
`scripts/lib/afk-sudo/`. A same-uid agent can read the user keyring, so the
seed, config, state and ledger are all root-owned, and the helper refuses to run
(`result=unsafe-perms`) if any of them is not owned by root or is group- or
world-writable.

Install on a test VM first, then on the station. You run this yourself; an agent
never does:

```sh
sudo bash scripts/lib/afk-sudo/install.sh --user "$USER"   # prints the otpauth URI ONCE
SUDO_EDITOR=nano sudoedit /etc/himmel/afk-sudo.json        # SUDO_EDITOR only when no editor is set; the installer prints the form for this station
SUDO_EDITOR=nano sudoedit /etc/himmel/afk-sudo/notice-bot.env   # TELEGRAM_BOT_TOKEN=<notice bot token>
```

The notice bot is a new bot from @BotFather (`/newbot`), not this bridge's bot. Send it
`/start` once so it may message you. While `notice-bot.env` holds no token, every request is
refused (`result=no-notice-bot`).

```json
{
  "enabled": true,
  "operator_id": 123456789,
  "window_s": 120,
  "classes": {
    "restart-bridge": { "argv": ["/usr/bin/systemctl", "restart", "{unit}"], "unit": ["telegram-bridge.service"] }
  }
}
```

- `operator_id` is your Telegram user id, the same number as in `allowFrom`.
- A class is an exact argv. `{unit}` matches only a name in that class's
  `unit` list. Nothing else is approvable: no other command, no shell wrapper,
  no extra argument. An off-allowlist request is refused and logged.
- Only a typed message (not forwarded, not a caption or a voice transcript) from
  the `allowFrom` operator in your private chat with the bot reaches the helper.
  Every other `approve`/`deny` line is dropped, so a code never lands in a
  session inbox.
- One request is pending at a time. A wrong id, a wrong or missing nonce, a wrong
  code or a missing code burns it, a used code is never accepted again, three wrong
  codes or nonces lock the helper for 15 minutes, and at most 6 requests are accepted
  per hour.
- Every request, code check and exit status goes to the append-only ledger
  `/var/log/himmel/afk-sudo.jsonl`. The ledger never holds the code or the nonce. The
  morning report's `afk_sudo` section summarises the last 24 h.
- Off switch: set `"enabled": false` (or `"run": {"enabled": false}` for the `run`
  kind only), empty `notice-bot.env`, or `sudo bash scripts/lib/afk-sudo/install.sh --uninstall`,
  which removes the helper and its sudoers rule and keeps the ledger.

A stolen phone gives an attacker your Telegram but not your authenticator code.
A stolen phone that also holds the authenticator lets them approve only a request
a session has already opened, and only for an allowlisted command (in `"mode": "all"`,
any command the notice shows).

## Station config restore: `/config backups` / `/config restore <id> <code>`

Every station config write is backed up and logged (`scripts/lib/config-audit.sh`;
see [config layers](../../docs/internals/config-layers.md#the-config-audit-log-backups-and-restore)).
When the watcher finds a deleted, truncated or key-losing config file, it alerts
your DM and every armed chief inbox, naming the file, the lost keys and the
newest backup that still holds them. From Telegram:

- `/config backups` lists the backups, newest first, with a key-name diff
  against the live set. It never prints a value.
- `/config restore <backup id> <code>` puts that backup's set back. `<code>` is
  the 6-digit code from your authenticator app. The restore backs up the
  live set first and writes an audit row.

Enroll once at the station, in a plain terminal (not through a Claude session,
so the seed never reaches a transcript):

```sh
python3 scripts/telegram/config-restore.py enroll   # prints the otpauth URI ONCE
```

The seed is `~/.himmel/secrets/config-restore.seed` (mode 600), separate from
the afk-sudo seed. The same rules as AFK sudo apply: only a typed DM from the
`allowFrom` operator reaches the helper, every other `/config` line is dropped
so a code never lands in a session inbox, a used code is refused, three wrong
codes lock the restore for 15 minutes, and at most 6 requests are accepted per
hour. The code gates only this Telegram path. `config-audit.sh restore` in a
shell needs no code. Against a Claude session it is held back only by a speed
bump: `block-himmel-config-writes.sh` refuses the restore, accept and enroll
verbs when they are spelled in ways it recognises, and a determined spelling can
still get through.

## Group triage

Plain group/channel chat is fronted by a cheap classifier before the bridge
spawns a bounded Claude run. DMs and explicit operator routes (`status`,
`sessions`, `stop <ticket>`, `work on <ticket>`, ticket follow-ups, and enabled
trusted auto-actions) bypass triage.

The gate runs BEFORE the message is enqueued: the classifier sees the message
text first, and only a spawn verdict writes anything to the session inbox.

Environment:

- `TELEGRAM_TRIAGE=off` disables group triage. Default is on. The match is an
  exact, lowercase `off`. Any other value leaves triage enabled.
- `TELEGRAM_TRIAGE_MODEL` selects the Hermes model. Default: `deepseek-v4-flash` (thinking mode by default; legacy `deepseek-chat` was non-thinking).
- `TELEGRAM_TRIAGE_PROVIDER` selects the Hermes provider. Default: `deepseek`.
- `TELEGRAM_TRIAGE_TIMEOUT_MS` is the classifier deadline in milliseconds.
  Default: `20000` (20s). A non-numeric or non-positive value falls back to the
  default. On expiry the call fails open (see below).

Verdicts:

- `ignore` drops the message. It is never enqueued, so no bounded run spawns
  and a later delivery sweep has nothing to resurrect. The skip is logged.
- `ack` drops the message like `ignore` (no reusable reply path yet); the skip
  is logged.
- `spawn-low` enqueues the message and, when the session is idle/done at triage
  time, spawns through the normal session path with model override `haiku`.
- `spawn-high` enqueues the message and preserves the existing default
  bounded-run model behavior.

The classifier is fail-open: errors, timeouts, and unparseable output all become
`spawn-high`, so a broken cheap lane does not drop actionable messages. The
triage prompt includes the message text only, not sender/chat metadata or local
paths.

**Known limitation:** the `spawn-low` `haiku` override applies only to the
direct spawn that fires when the session is idle/done at triage time. A message
queued behind a busy (running) session is later delivered by the ordinary
delivery sweep at the default model. The override is not persisted through the
inbox queue. Deferred to a follow-up; not fixed here.

**Consolidation pattern:** Telegram channels don't contain groups. To funnel
many sources through one allowlisted chat, forward/post their content INTO a
single allowed channel. Forwards arrive as ordinary channel posts, so the
source groups need no allowlisting and the bot doesn't need to join them.
Channel posts are anonymous (gating is chat-only), anyone with post rights
drives the bridge, so keep the channel's post rights tight.

## Voice transcription (one-time machine setup)

Voice notes (and audio files) in allowed chats are downloaded, transcribed
locally via whisper.cpp (free, offline, multi-language), and forwarded to the
session as `[voice transcript] <text>`. Transcription failure replies an
explicit "couldn't transcribe" to the chat, never a silent drop. Without the
setup below every voice note gets that error reply (graceful degrade).

```sh
# 1. ffmpeg (OGG/Opus → 16kHz WAV conversion; must be on PATH): install it with
#    your package manager (pacman -S ffmpeg, apt install ffmpeg, brew install ffmpeg)

# 2. whisper.cpp binary (build or package; no prebuilt Linux/macOS release) and
#    the multilingual model → ~/.himmel/whisper/
mkdir -p ~/.himmel/whisper
curl -sL -o ~/.himmel/whisper/ggml-small.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin   # ~488MB, multilingual

# 3. smoke test
ffmpeg -version
whisper-cli --help
```

Overrides (poller env): `WHISPER_DIR` (install dir), `WHISPER_CLI`,
`WHISPER_MODEL` (full path to the `.bin`), `FFMPEG_BIN`,
`TRANSCRIBE_TIMEOUT_MS` (per step, default 120s).

**Model guidance:** `ggml-small.bin` is the built-in fallback,
`transcribe.ts` defaults to it when `WHISPER_MODEL` is unset (`base` is
noticeably worse on non-English audio and multi-language is a hard requirement). For **mixed Hebrew/English** voice notes (the common case here)
prefer **`ggml-medium.bin`**: `small` garbled the first live he/en transcript,
so medium is the recommended model for he/en and is the one configured in use
(via `WHISPER_MODEL`, upgrade path below). Per-utterance language detection
(`-l auto`) is already wired in `transcribe.ts`, so no language flag is needed.

Upgrade small → medium (the configuration currently in use):

```sh
# ~1.53 GB; ~1.3x realtime on CPU. Download, point WHISPER_MODEL at the FULL
# path (the env var is used verbatim, a bare filename would not resolve), restart.
curl -sL -o ~/.himmel/whisper/ggml-medium.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium.bin
export WHISPER_MODEL="$HOME/.himmel/whisper/ggml-medium.bin"   # also persist it in the poller's launch env
bash scripts/telegram/restart-bridge.sh start
```

For long notes (>90s of audio), medium on CPU can approach the 120s
`TRANSCRIBE_TIMEOUT_MS`, raise it (user env) or evaluate `large-v3-turbo`
(faster + better multilingual than medium).

**Platform note:** the built-in `WHISPER_CLI` default is `whisper-cli` found on
`PATH` (`pacman -S whisper-cpp` / `brew install whisper-cpp`), then
`WHISPER_DIR/whisper-cli`. Set `WHISPER_CLI` only to pin a different binary
(e.g. `/usr/local/bin/whisper-cli`).

**Claude model pin:** every bounded run spawns
`claude --model <m> …` with an explicit model, it never inherits the
operator's default model (which may be Fable, whose time-limited quota is
reserved for interactive work). `TELEGRAM_CLAUDE_MODEL` (poller env)
overrides the model; blank/unset falls back to the baked-in default
(`claude-opus-5-5`, a full id so it survives the alias moving). A `model:opus` /
`model:sonnet` tag is pinned to `claude-opus-5-5` / `claude-sonnet-5-5` the same
way; `model:haiku` stays the alias (no 5.5 twin). Channel-mode (`claude --channels`, operator-launched in a
terminal) inherits that terminal's model and is intentionally NOT pinned.

**Restart required:** all env vars above are read at poller start, not
per-message. After changing any of them, restart the bridge:
`bash scripts/telegram/restart-bridge.sh start`

**Acceptance test:** after install, verify end-to-end with the
sample WAV shipped alongside the binary:

```sh
# Verify ffmpeg + whisper-cli work together on the JFK sample
WHISPER_INTEGRATION_TEST=1 bun test scripts/telegram/transcribe-integration.test.ts
# Expected: "1 pass", transcript contains "ask" + "country"
```

## Emergency brake: `/brake`, `/kill`, `/resume`

Three commands drive the emergency brake from your private chat. They are routed
before every other route, so a `/kill` sent as a reply, from a profile chat or
under the lockdown flag still reaches the brake. Every state change runs through
`scripts/mission-control/emergency-brake.py`; `brake-route.ts` writes no brake state.

**Linux only.** The executor reads boot and uptime data from `/proc`. On a host without it the transaction verb
reports `BRIDGE_STATE_UNCERTAIN` and the brake commands change nothing; use the station's brake workflow there.

| You send | What happens |
|---|---|
| `/brake [text]` | Soft halt: holds merges and pauses launches now. Needs no code. |
| `/kill [reason]` | Computes the blast and replies with a code: `send /kill confirm <code> within 60 s`. |
| `/kill confirm <8 hex>` | Runs the hard kill freeze, bound to the blast you were shown (`--expect-digest`). A freeze-only executor (signals disabled) reports `digest not compared (signals disabled)` instead of checking it. |
| `/resume <receipt-id>` | Replies with a code for that receipt. |
| `/resume confirm <8 hex>` | Mints a one-spawn token, runs the five resume checks and relays them verbatim. |

**Eligibility.** Your user id (the first `allowFrom` entry) in your own private chat, not forwarded,
not captioned, no `model:` tag, and sent within the last 60 s (5 s of clock skew allowed).
Anything else is audited and changes nothing. It replies only for a group chat
(`private chat only`), a model tag (`no model tag on brake verbs`) and a malformed command (usage).
A malformed confirm from you that is otherwise eligible consumes the pending code it would have confirmed.

**Two steps, 60 s.** A code lives in `brake-pending/<update id>.json`, is single use and expires
60 s of uptime after it was issued, or at a reboot. A wrong, expired or malformed confirm consumes it.
The newest code issued below the confirming update id is the one a confirm checks; older codes are superseded.
Codes never appear in the audit log, the transaction log or a bridge reply record. Your own `/kill confirm <code>`
message is kept as you typed it by the inbound journal, so the code is only as secret as its single use and 60 s life.

**At-most-once.** Each update id is claimed first (`brake-claims/`). If the bridge crashes after the claim
and before the action, that command is lost and a redelivery is dropped as a replay: resend it as a new message.
Every reply that carries a code says so.

**Transaction log and tokens.** `claim`, `issue`, `confirm` and `retire` run inside the executor's `bridge-txn`
verb, under `brake-route.lock`, written ahead to `$BRIDGE_ROOT/brake-txn.jsonl`. A resume token
(`$CP/brake-auth/<receipt>.json`) is minted only by a valid confirm, serves one resume spawn and is retired when that
spawn exits. A resume still running past its 60 s bound keeps its token (the executor consumes it, or it expires
or is superseded by the next issue). A second confirm while a fresh token exists replies `resume in progress; retry after 60 s`.

**Brake lock.** `lockedNow(root)` replaces `lockdownEnabled(root)` at every poller site: a hard or broken brake state locks
Telegram agent dispatch like `/lockdown` does. A soft halt does not. The independent `$BRIDGE_ROOT/lockdown` flag, `/lockdown`
and the station reset are unchanged; the brake never writes or removes them. At start the poller writes
`$BRIDGE_ROOT/brake-aware.json` so the executor can report the lock as observed.

## Tests

Run from the **repo root** (the suites resolve helper scripts relative to the
cwd): `bun test scripts/telegram/<file>.test.ts --dots`.

The REAL-GIT cases build their throwaway repos under the OS temp dir through
`fixture-repo.ts`, and tear them down with its `removeFixture`, which
removes a path only if that helper created it, so a worktree you are working in
is refused and named on stderr rather than reaped.

When a case fails during a busy dispatch worker, run the same suite on `main`
under the same load before concluding the branch broke it. This family has a
measured history of failing purely with ambient load.

## Files

The core files. The directory also holds the route and guard modules (`auto-action.ts`/`.sh`, `break-glass.sh`, `chief-route.ts`, `triage.ts`, `lockdown.ts`, `profiles.ts`, `quota-gauge*.ts`, `launchd/`), most with a sibling `*.test.ts` or `test-*.sh`.

| File | Role |
|------|------|
| `supervisor.ts` | restart loop, circuit breaker, pidfile, `--kill` |
| `poller.ts` | single getUpdates owner; ingest → spawn run → deliver |
| `telegram-api.ts` | `getUpdates` / `sendMessage` HTTP wrappers |
| `run.ts` | bounded `claude` run + meta settle |
| `bus.ts` | per-session inbox/outbox/context bus on disk |
| `gate.ts` | DM sender + group/channel chat allowlist checks |
| `router.ts` | session classification (ticket vs chat) |
| `transcribe.ts` | whisper.cpp voice-note transcription |
| `transcribe-integration.test.ts` | live acceptance test (real binaries; needs `WHISPER_INTEGRATION_TEST=1`) |
| `restart-bridge.sh` | the POSIX launcher (Linux/macOS) |
| `onboard.ts` | bounded onboarding run (`bun scripts/telegram/onboard.ts`), reports chat.id/from.id for `access.json`; never writes it |
| `systemd/telegram-bridge.service` | systemd **user** unit template (`@HIMMEL_REPO@` placeholder), Linux reboot-persistence |
| `run-prompt.md` | the prompt contract handed to each bounded run |
| `fixture-repo.ts` | real-git test fixtures + the registry-gated teardown the spawn suites use |
| `afk-sudo-route.ts` | hands the operator's `approve`/`deny` lines to the root afk-sudo helper |
| `config-restore-route.ts` | hands the operator's `/config backups`/`restore` lines to `config-restore.py`; runs the 60 s config watcher pass |
| `brake-route.ts` | `/brake`, `/kill`, `/resume` route over the executor's `bridge-txn`; the derived brake state that locks the poller |
| `config-restore.py` | TOTP-gated station config restore (`enroll` / `list` / `restore`) |

Bot: `@<your-bot-username>`. Token: `~/.claude/channels/telegram/.env`
(`TELEGRAM_BOT_TOKEN=`). Logs + pidfile: `~/.claude/channels/telegram/`.
Bus (sessions, inbound.jsonl, offset): `~/.claude/handover/bridge/`
(`BRIDGE_ROOT` to override).
