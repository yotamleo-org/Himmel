# Telegram remote bridge — adopter guide

Control Claude Code from your phone over Telegram: DM the bot, an always-on
bridge spawns a bounded Claude run per message and relays the reply back.

On this page the **operator** is you, the Telegram user listed in
`access.json`'s `allowFrom`, and the **station** is the machine the bridge
runs on (the bridge's own replies use that word).

## What it is

An always-on **bun** process (`scripts/telegram/supervisor.ts` +
`scripts/telegram/poller.ts`) owns the single Telegram poll slot for your bot
token. For each inbound message it spawns a short-lived, bounded `claude` run
that does one turn and exits; a file-backed bus (under
`~/.claude/handover/bridge/`) carries per-session state across runs, usage
caps, and crashes. There is no long-lived Claude session to babysit; the
bridge itself is just the bun process.

Mechanism detail (delivery model, file bus layout, IPC, hardening) lives in
[`docs/internals/telegram-bridge.md`](internals/telegram-bridge.md); this page
is the front door.

## Required config

To set up the token, the pairing and the bridge with one command and no ids to type, follow
[setup/remote-setup.md](setup/remote-setup.md#part-1). The manual files are:

- `~/.claude/channels/telegram/.env` with `TELEGRAM_BOT_TOKEN=<your bot token>`
- `~/.claude/channels/telegram/access.json` with `{"allowFrom":["<your-telegram-user-id>"]}`

## Start / stop

**Start:**

```bash
cd scripts/telegram && bun supervisor.ts
```

The supervisor keeps `bun poller.ts` alive (restart-on-exit with backoff).

**Stop:**

```bash
cd scripts/telegram && bun supervisor.ts --kill
```

## What you can do from a phone

DM the bot once it's running:

- `work on <TICKET-KEY>`: dispatch: create/resume a session for that ticket and run it.
- `<TICKET-KEY>: <text>`: send a follow-up to that session.
- `status` / `sessions` / `stop <TICKET-KEY>`: control commands.
- Anything else: ordinary chat with the current session.

The bun bridge has no `/start`, `/help` or `/status` reply. Those three
pairing commands are answered, in a DM only, by the official Telegram
plugin's own server, which runs only in a `claude --channels` session; stop
the bridge before you launch one (see
[the one-poller-per-token trap](#the-one-poller-per-token-trap)).

Privileged actions (scheduling a resume, restarting the bridge, and other
operator-only ops) are gated behind an explicit auto-command syntax and an
allowlisted-operator check; see the auto-action docs in
[`internals/telegram-bridge.md`](internals/telegram-bridge.md#ws-d--auto-mode)
for what's enabled and how it's authorized. A forwarded message can never
trigger one of these commands.

<a id="messaging-a-running-chief"></a>

## Messaging a running chief

`/chief <text>` delivers to the **one live chief**, without needing its
session name. Live means its waiter heartbeat is `waiting` or `sampling` and
less than five minutes old. With none live, the line goes to the live T3 chief
([below](#a-chief-that-runs-in-a-t3-code-thread)); with no T3 chief either,
nothing is queued. With several
of one lineage (the same prefix and name), the newest gets it; with several
lineages, the bridge lists them and asks you to choose
`/chief <session-name> <text>`. `/chief chief:<project> <text>` reaches the
newest live chief of that project.
The first word names a chief only when that inbox already exists; otherwise
it is part of the bare text. `/chiefs` lists live names, heartbeat timestamps,
and bucket/project (older chiefs without launch metadata show `unknown`).
The first word also selects a chief by a unique fragment of its name, and a
message to a live chief that is busy is queued rather than dropped. `/chief`, the fleet verbs and `/lockdown` accept any letter
case and the `/verb@botname` form. `/console` and `/consoles` are not bridge verbs; they reach the session as ordinary chat.
These bridge verbs are separate from Claude Code's commands, where `/chief` is the only name.

Each chief's first waiter start queues a DM: “Chief <name> is live — just
send /chief <text>”. A successor announces its new identity on its first start;
restarting the same waiter does not repeat the announcement. Replying to an
announcement, chief acknowledgement, or chief answer routes to that
chief using the bridge's saved chat/message-id receipt, not quoted text.
Explicit slash/control commands keep their own routing when sent as replies.

Neither form starts a session. The bridge appends one line to that
chief's inbox file, `<bridge root>/consoles/<session-name>.md` (default
`~/.claude/handover/bridge/consoles/`), and the chief watches the file with
the event waiter started in its ACTION ZERO (`chief-kit/chief-wait.sh`,
which reads it through `inbox-follow.sh --once` and a read cursor beside the
file, so a line is never lost across a re-start).

- **Who:** only the `allowFrom` operator, in an allowed chat, with a typed (not
  forwarded, not captioned) message. Anyone else's `/chief …` is ordinary
  chat, exactly as before. `access.json` remains the only sender gate.
- **Ack:** `→ chief <name>` means the line was queued, not that the chief
  has read it. With no Konsole and no T3 chief, or an ambiguous one, nothing is queued;
  delivery never creates a chief inbox.
- **Reply:** the chief answers through the same outbox as every other bridge
  reply (`bun scripts/telegram/chief-route.ts reply --kind chief-reply <chat_id> <text>`); the
  running poller sends it. `--kind chief-reply` gives the reply its class in
  the [message classes](internals/telegram-bridge.md#message-classes) table
  (escalate, so it reaches you). On Linux the CLI resolves the calling session name
  automatically when its inbox exists. For an explicit identity (including
  other platforms), use `reply --chief <session-name> --kind chief-reply <chat_id> <text>`.
- **Authority:** the line carries your authority (a ruling, a halt or new
  work), as if typed in the chief's terminal. It never changes the chief's
  permissions or settings and never bypasses `merge-on-green.sh`'s own GO
  verification.
- **A wrapped chief leaves its file behind**, so a line to one is acked but
  read by no one; check the chief is live before relying on it.

### A chief that runs in a T3 Code thread

You register nothing. The bridge asks T3 which chief is live: the unsettled,
top-level thread of this project on a chief profile, pinned first, newest next,
skipping one that has replied `RETIRED`. Pinning picks between two chiefs, but a
retired one stays retired, pinned or not, until its thread is settled (kept in
`consoles/retired-chiefs.json`). The answer is kept in `<bridge root>/consoles/live-chief.json`
(`{project, checkout, thread, name, since}`) and refreshed behind your messages, because
T3's thread list is slow. `bun scripts/telegram/live-chief.ts refresh` refreshes it by hand.

With no Konsole chief armed, `/chief <text>`, `/chief chief:<project> <text>`,
`/chiefs`, the chief buttons, and plain text in a chief-inbox chat or a reply
group all reach that thread. A plain private message that is not a reply still
goes to the ordinary session. A configured `telegram.default_chief` still wins while its thread is live.
A reply to a chief's line goes to the thread that sent it. Once that thread has
been settled it goes to the live chief with the quoted line, and the
confirmation ends `(<old name> handed over)`. A thread the send cannot find, such as a chief of another project or one T3 no
longer knows, is never redirected: you are told nothing was sent.

A line that reached a chief which has replied `RETIRED` is also copied to the
successor; when there is no successor yet, you are told only the retired chief
has it. The bridge checks this again behind every reply to a thread and every
line it sent to the chief it already knew; the next line does not wait for that
check. A check that a restart cuts off is made at the next start. When T3 does
not answer it, you are told that the chief could not be checked.

The thread gets the `[telegram from=… chat=…] <text>` line a Konsole inbox gets,
with ` msg=<message_id>` added inside the brackets, sent with `scripts/t3/t3-send.sh` (the local `t3` CLI).
A line that arrives more than a minute after you wrote it also carries
` written=<UTC time>`.

- **Same gates:** operator-only typed messages, the stale check, and the code
  screen run before delivery, exactly as for a Konsole chief. A line that waits
  is checked again just before the send. `/lockdown` drops every waiting line
  within about a second, so none is sent later, not even once the lockdown is
  lifted; you get one line for each.
- **T3 is down:** a line that T3 did not take waits and is tried again about
  every 15 seconds, for up to 60 minutes from the time you wrote it. You hear
  nothing unless the line fails. If the time runs out you get one notice. The lines of one thread
  arrive in the order you wrote them. While T3 cannot say who the live chief is,
  later lines wait behind a line that needs that answer. A send that hangs holds
  back the lines of its own thread, and also later lines to the current chief in
  another thread, so that a line handed to a successor keeps its place. A line is
  not sent if the bridge works for another project by then. The access list is
  read again right before each send: a line whose sender is no longer on it is
  not sent and you are told, and while the list is empty or unreadable the line
  waits. A line that T3 has not refused and that goes stale while it is queued is
  not sent.
- **Delivery:** T3 starts a turn or queues one if the chief is busy. Once T3 took
  the line you get `→ T3 chief <name>`, with `(<old name> handed over)` when it
  went to a successor; a copy to a successor is not announced. With no live chief
  you get one line saying nothing was sent, and an open ask stays open. A send that times out says it may
  have arrived; the bridge does not send that line again. `/chiefs` and the
  buttons say that T3 did not answer. A station with no `t3` program behaves as
  if there were no T3 chief.
- **Restart:** a line still waiting for T3 is kept in `<bridge root>/consoles/held/`
  and sent first, in order, when the poller starts again. A line that T3 had not
  taken keeps its 60 minutes; any other is refused once it is stale. A file that
  cannot be read is renamed to `*.unreadable` and you are told. An entry that
  cannot be read or removed at all stays there, one notice names it, and the other
  lines go on. With an empty or unreadable access list the files are left where
  they are. A line that is stale at the restart and was already being sent is not
  sent again: you are told it may have arrived. A line whose send was under way
  when the bridge stopped is not sent twice: the bridge looks in the thread
  first, and if it cannot tell, or the chief is settled by then, you are told it
  may have arrived and it is not sent again.
- **Reply:** `chief-route.ts reply` run inside a T3 thread binds the message to
  that thread, so your reply to it comes back there.
- **Read, nothing to add:** inside the thread,
  `bun scripts/telegram/chief-route.ts ack <message_id>` marks that message of
  yours with 👍 and sends no text (if Telegram refuses the reaction, the bridge
  sends `👍 read`). `ack` with no id works only when exactly one line in the
  thread has no mark. It prints `acked <chat_id> <message_id>`; when it
  cannot mark it prints the reason to stderr and exits non-zero.
- **Konsole wins:** an armed Konsole chief, or an inbox file with the addressed
  name, gets the line through the inbox, not T3. A reply to a chief whose Konsole
  inbox is gone, or an unset default inbox, goes to the live T3 chief even while
  another Konsole chief is armed; with no T3 chief the answer is "no live chief".
- **Not covered:** the fleet verbs (`/fleet`, `/workers`, `/go`, `/push`, `/halt`)
  only see Konsole chiefs.

A fixed name can still be registered for one thread, and `/chief <name> <text>`
then reaches it:

```bash
bun scripts/telegram/chief-route.ts t3-register <chief name> <T3 threadId>
bun scripts/telegram/chief-route.ts t3-unregister <chief name>
```

## Slash chief requests and emergency lockdown

These **slash forms only** carry the same authority as free `/chief` text:

| Command | Queued chief request |
|---|---|
| `/fleet` | fleet status |
| `/workers` (or `/legs`) | list workers |
| `/go <worker>` | ask whether GO is pending; never write GO or a grant |
| `/push <worker>` | request a push through the chief's normal gates |
| `/halt [<worker>]` | request a halt of that worker, or the batch |

Fleet verbs accept any letter case; worker labels stay case-exact.
Worker labels are 1–64 ASCII letters, digits, underscores, dots or hyphens; `..`,
path separators and controls refuse the command shape. A reserved verb
(`/go`, `/push`, `/halt`, `/fleet`, `/workers`) with any other shape (bad,
oversized or traversal label, control characters, extra arguments, a missing
label) is a **terminal refusal** ("malformed fleet command —
nothing was queued"), never agent chat; a nonoperator's malformed shape is
dropped silently. Bare `fleet`, `workers`,
`go`, `push` and `halt` (no slash) remain chat; existing `status` still reports bridge
session status. Messages must pass the existing operator/allowed-chat gate,
be typed, unforwarded and without a `model:` tag.

A trusted reply receipt selects its original chief **only while fresh**;
otherwise exactly one fresh chief must be live. Zero or multiple live
chiefs queue nothing. Reply to the chosen chief's announcement or answer
to disambiguate. Unlike explicitly named `/chief`, these requests refuse
stale targets. Their acknowledgement says **queued**, never completed, and
replies thread to the inbound message while retaining the same chief receipt
owner. No handler launches a session, runs git, or grants approval.

An inbound command older than `TELEGRAM_VERB_MAX_AGE_S` (default **300 seconds**)
is refused with **“stale, resend”**, preventing outage replay. Missing/invalid
message dates also refuse; up to five seconds of future clock skew is accepted.
Invalid/nonpositive configuration uses 300 seconds. The same window covers
free/named `/chief`, `/chiefs`, trusted chief reply threads and typed
auto-actions (`/arm`, `/mergepub`, `/cr-grant-delta`, `/restart`, the
break-glass ops and `/confirm`). `/lockdown`
remains narrowing-only even when replayed.

`/lockdown` sets `<bridge root>/lockdown` and confirms it. The operator may also
use `/lockdown@<botname>` or a leading `model:` tag: narrowing ignores that
routing hint, but still requires a typed, unforwarded operator message. A
noneligible chief/lockdown verb is dropped, never handed to an agent.
While any entry exists at the lockdown path (even a dangling symlink), the
bridge drops **all Telegram agent dispatch for every sender**: ordinary chat,
ticket work, followups, chief routes/receipt threads and all typed
auto-actions, including `/restart`. Station policy: only the **operator** is
told, by a reply of **“locked, reset at the station”**; every other sender is
blocked silently. A lockdown arriving in the final settlement gap before a
spawn also refuses it without any content-filter notice (no agent ran). Already-pending/coalesced/retry work cannot
spawn either. It does not cancel already-running actions. The flag survives
bridge restart. **Reset at the station only**, after securing the Telegram account:

```bash
rm -- "${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}/lockdown"
```

No remote unlock exists. End the compromised Telegram sessions from a second
trusted device. `/launch-bypass-worker …` is retired and always refuses, even if
explicitly enabled: **start hook-bypass workers at the station**. Telegram never ratifies
a hook-bypass launch.

**Threat ceiling:** a same-uid process can forge an inbox line or remove the
station-local flag. The flag is emergency narrowing, not a protected privilege
boundary. A queued command never carries more authority than free-text
`/chief` and never bypasses PR, automated review or GO gates. If the Telegram account is
taken over, `/chief` free text, `/mergepub` and `/cr-grant-delta` remain
one-factor operator authority until lockdown; this slice adds no approval
capability or second factor.

**Break-glass ops.** For an operator away from the station:
`/station-status`, `/revert-main <pr>`, `/repin-hooks`,
`/launch-worker <N-label> [--hook-bypass]`, `/cr-reset <pr>`,
`/close-wrapped [<N-label>]`, `/relaunch-chief [<name>]` and
`/restart-bridge` and `/allow-rule <id>`. Each is off until named individually in
`TELEGRAM_AUTO_ACTIONS`. Every op except `/station-status` runs only after the
operator sends back a one-time `/confirm <code>`, in the same chat within 5
minutes. Break-glass ops and their `/confirm` run only in the operator's
private chat with the bot, never in a group.

What each op does, `--admin` on `/revert-main`, `--hook-bypass` on
`/launch-worker`, lockout recovery and the `/allow-rule` registry:
[`scripts/telegram/README.md`](../scripts/telegram/README.md#break-glass-ops).

After deploying an updated bridge, restart it **at the station** on Linux:
`bash scripts/telegram/restart-bridge.sh` (do not start a second poller).

## Routing lines to their own chats

Every chat is optional; a line whose chat is unset goes to your DM.

1. Create the groups you want (needs you, errors, go grants, sign in requests, spec copy, front desk, direct chief, clippings), add the bridge bot and post anything in each.
2. Run `bun scripts/telegram/routes.ts discover`. It prints the `telegram` section for `~/.himmel/config.json`, the access.json `groups` lines, the monitor env line and the root sudo line. Paste them yourself; the example with every key is [`docs/setup/telegram.example.json`](setup/telegram.example.json).
3. Restart the bridge, then `bun scripts/telegram/routes.ts show` and `routes.ts ping`.

**From the Setup page instead of pasting:** for each of needs you, errors, go grants, sign in and spec copy, (1) in Telegram create a group, (2) add the bridge bot and post any message, (3) run `bun scripts/telegram/routes.ts discover` and copy the group's id (a minus sign and digits, like `-1001234567890`), (4) open Setup, Telegram groups, paste it into that group's row and press save. An empty row sends that kind of line to your DM. Restart the bridge after a save. Setup writes only `telegram.chats.<group>` in `~/.himmel/config.json`: the id, plus the group's default `state` when the group is new; front desk, direct chief and clippings, the access.json `groups` lines and the monitor env line stay as described above.

In a **reply** chat (needs you, errors, go grants, sign in) your typed reply to a chief's line goes to that chief word for word, and any other line to `default_chief`. No command or run starts there, and a line that is only a code is held; a code-shaped number inside a longer line is replaced with `[number held]` and the rest is delivered. `go CODE` in go grants answers the bypass ask. In **front desk** a narrow run answers from recorded state and passes anything for a chief on in your own words; **direct chief** sends what you type to a chief with no model; **clippings** saves each message as a clip and answers `saved: <title>`. The DM keeps web search and its tools. Detail: [reply chats](internals/telegram-bridge.md#reply-chats), [profiles](internals/telegram-bridge.md#profiles).

The afk-sudo facts card goes to the sudo asks group once `notice_chat_id` is set in `/etc/himmel/afk-sudo.json` (`sudoedit`, then re-install afk-sudo as root). To get the Approve / Deny card there too, add the bridge bot to that group and list the group under `groups` in access.json with your id in its `allowFrom`; `routes.ts discover` does not print that line for it, and the bridge ignores messages from unlisted groups. Where each card goes, where a tap asks for the nonce and why `himmel-doctor` reports the bridge bot as a third member: [sudo asks](internals/telegram-bridge.md#sudo-asks).

## The one-poller-per-token trap

Telegram allows exactly **one** `getUpdates` consumer per bot token. Do not
launch a `claude --channels` (or `TELEGRAM_OWN_POLLER=1`) session by hand
while the bun bridge is running: it becomes a second consumer and Telegram
returns `409 Conflict`, breaking delivery for both. If you need a manual
`--channels` session, stop the bridge first (`bun supervisor.ts --kill`).

## Troubleshooting

- **`409 Conflict` in the poller log:** another poller holds the token
  (usually a stray hand-launched `--channels` session, or two supervisors).
  Kill the extra poller.
- **No reply to a DM:** check that your Telegram user id is in
  `access.json`'s `allowFrom`, and that the bridge process is actually up.
