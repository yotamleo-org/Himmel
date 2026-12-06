# Remote setup: reach your himmel station from Telegram

This page sets up the remote pieces of a himmel station, one part at a time. Each part is one
helper command that discovers every id for you: you never type a bot id, a chat id or a
username. Each command ends in one line that starts with `DONE:` (it worked) or `FIX:` (it
tells you the one thing to do, then run the same command again). A command is safe to run
again.

| Part | What it gives you | Status |
|---|---|---|
| [1](#part-1) | Your **main bot**: the bot your chief talks to you through | ready |
| [4](#part-4) | **Bot-to-bot**: two stations talk through a shared group | ready |

Parts 2 (away launches) and 3 (sudo bot) are not built yet, so the numbering skips them. `status` shows them as `arrives in a later update`.

## Before you start

You need:

- the Telegram app on your phone, signed in;
- a Terminal window of your own: a separate window, **not** Claude and **not** a `!` command
  inside Claude (the helper handles secrets and refuses to run there);
- about 5 minutes for part 1, and about 15 minutes for part 4 (which needs part 1 first).

Step 0: in your Terminal window, go to your himmel folder. This guide assumes it is `~/himmel`:

```bash
cd ~/himmel
```

If you cloned himmel somewhere else, type `cd` and a space, drag that folder from your file
manager into the Terminal window, and press Enter. Every command on this page runs from that
folder, and every command works unchanged in bash, zsh and fish.

Step 1, once per machine: install himmel, if you have not done so here yet. The helpers read
your station through the installed himmel, so without the install parts 1 and 4 show `could
not read this part's status`. The install asks nothing. More in [install.md](install.md).

```bash
node scripts/himmelctl/bin.js install --scope user
```

<a id="part-1"></a>

## Part 1: your main bot

### What it is

The main bot is a Telegram bot that only you can talk to. Your chief reads your messages through
it and answers there. It stays private: it never joins a group. Your bot gets its own name.

### In the Telegram app

1. Open a chat with **@BotFather** (the official bot with a blue check mark).
2. Send `/newbot`.
3. When it asks for a name, send any name you like, for example `My himmel`.
4. When it asks for a username, send one that ends in `bot`, for example `my_himmel_bot`.
5. BotFather replies with a line that starts with "Use this token to access the HTTP API". The
   token is the long line below it: digits, a colon, then letters and digits. Leave this chat
   open, you copy the token in the next step.

### In your Terminal

```bash
bash scripts/remote-setup/remote-setup.sh bot
```

When it asks, paste the token and press Enter. Nothing shows on screen while you paste: that is
on purpose. Then:

1. The helper checks the token with Telegram and saves it.
2. It shows a link. **Open that link on your phone and press Start.** This is how it learns
   which Telegram account is you.
3. It saves your allowlist (`access.json`) with that one Telegram id, and no other. Only the
   account that pressed Start can talk to your station.
4. It turns the bridge on, makes it start again after a reboot, and checks that it is healthy.

```text
remote-setup bot: set up your main bot, the one your chief talks to you through
  1. checked the tools and access.json ... ok
  2. the token works (@my_himmel_bot, bot id 123456789) ... ok
  3. the token is saved ... ok
  Open this link on your phone and press Start in Telegram:
    https://t.me/my_himmel_bot?start=onboard-1a2b3c4d
  4. paired with Your Name (Telegram id 987654321) ... ok
```

**Stopped before you pressed Start?** (You closed the Terminal, the wait ran out, or the run was
interrupted.) Run the same command again and press Enter at the token prompt. The helper keeps
the token it already saved, shows a new link, and carries on from there: you do not paste the
token again. Once the allowlist exists, a re-run does not pair again.

If `access.json` already exists, the helper never changes it. When it lists a different Telegram
account than the one that pressed Start, the helper stops and says so.

On a Mac: the same command installs a LaunchAgent in `~/Library/LaunchAgents`, so the bridge
comes back after a restart.

### You should see

```text
DONE: bot — @my_himmel_bot (id 123456789) reachable, bridge running, survives reboot
```

Send your bot a message from your phone to see it work.

### If you see FIX

Every `FIX:` line names the one thing to do: do it, then run the same command again. Three
lines leave out one hint:

| The line says | What to do |
|---|---|
| `the token was revoked` | Get a new token from @BotFather, run the command again and paste the new token at the prompt: pressing Enter would reuse the revoked one. |
| `the allowlist could not be written` | Check that the `~/.claude/channels/telegram` folder is writable, then run the command again and press Enter at the token prompt. |
| `no Start press arrived in time` | Run the command again, press Enter at the token prompt (the token is saved), and press Start right after the link appears. |

To switch to a different main bot on purpose (the helper stops until you do):

```bash
bash scripts/remote-setup/remote-setup.sh bot --replace
```

To stop a bridge that is still running before pairing (the helper asks for this):

```bash
bash scripts/telegram/restart-bridge.sh stop
```

### Undo

To turn the bridge off on Linux:

```bash
systemctl --user disable --now telegram-bridge.service
```

On a Mac: turn it off, then remove its file so it does not come back at the next login:

```bash
launchctl remove com.himmel.telegram-bridge
```

```bash
rm -f ~/Library/LaunchAgents/com.himmel.telegram-bridge.plist
```

To delete the bot itself, send `/deletebot` to @BotFather. To keep the bot but make its token
useless, revoke it there: send `/mybots`, pick your bot, open API Token and choose Revoke current token.

<a id="part-4"></a>

## Part 4: bot-to-bot

Prefer one page with copy buttons? [The bot-to-bot guide](../guide/remote-setup-bot-to-bot.html) walks this part step by step.

### What it is

Two himmel stations talk to each other through one Telegram group. The two stations can be yours
and another person's, or **two machines of your own**. Each station has its own **bridge bot**, and
the two bridge bots share the group. Nothing here needs the two machines to reach each other:
everything goes through Telegram, so it works over the internet with no shared network, no SSH
and no shared folder.

Do part 1 first. Then keep the two kinds of bot apart:

| Bot | What it does | In the group? |
|---|---|---|
| Your **main bot** (part 1) | Private: only you talk to it. | **Never.** It must not join the group. |
| Your **bridge bot** (this part) | Talks to the other station's bridge bot. | Yes, as an administrator with every right switched off. |

Only the two bridge bots talk across the group. No person's Telegram id is put on the list of who
may talk to your station.

Who talks to whom:

- **You talk only to your own main bot**, in your private chat with it.
- **The two bridge bots talk to each other in the group.**
- **People who post in the group are ignored**, you and the other person too. Nobody gets a reply
  there, and typing a message in the group does not send it to the other station.

### In the Telegram app: the bridge bots (each side)

1. Open a chat with **@BotFather**, send `/newbot`, and give the bot a name and a username that
   ends in `bot`. This is a **new** bot, not your main bot. If both stations are yours, make two
   bridge bots, one per machine.
2. Send `/mybots`, pick the new bot, open **Bot Settings** and turn **Bot-to-Bot mode** on. Leave
   **Group Privacy** on (it is on by default).
3. Keep BotFather's token line for the Terminal step, and send the other station's operator the
   username of your bridge bot.

### In the Telegram app: the group (the group owner, once)

Do these in this order. The order matters:

1. Press **New Group**. Add **only your own bridge bot**, or, if another person runs the other
   station, only that person. Name the group anything.
2. Open the group, press its name, then **Edit** → **Group type** → **Public** → set any link →
   **Save**. Then **Edit** → **Group type** → **Private** → **Save**. This turns it into a
   supergroup.
3. **Edit** → **Permissions** → turn off **Change group info** and **Pin messages**.
4. Press **Add Members** and add the other station's bridge bot **by its username**. If another
   person runs it and you did not add your own bridge bot at step 1, add that one too. Invite
   links do not work for bots.
5. **Edit** → **Administrators** → pick each bridge bot (press **Add Admin** first if it is not
   listed) → switch **every** right off → **Save**.
6. Send the word `hello` in the group yourself.
7. Never post "as the group" (the switch that makes an administrator anonymous). The bridge
   ignores those messages.

### In your Terminal

```bash
bash scripts/remote-setup/remote-setup.sh peer
```

On the first run it asks for your bridge bot's token: paste it and press Enter (nothing shows on
screen while you paste). After that, every run just asks you to press Enter at that prompt. You
type no bot id, no username and no chat id: the helper finds them.

What it does, in order:

1. It checks the token and that this bot is not one of your other bots, and saves the token.
2. It finds your group. If it asks you to send the word `hello` in the group, do that.
3. It posts one short line, `himmel peer hello`, in the group, then waits up to 10 minutes for the
   other station's bridge bot to do the same. This is how it learns the other bot. When only one
   bot says hello, it shows that bot's `@username` and asks one question: type `1` if that is the
   other station's bridge bot (check the name with the other operator), `2` if it is not. Nothing is
   paired unless you type `1`.
4. It checks the group (a supergroup, members cannot change info or pin, both bridge bots are
   administrators with every right off), then adds and confirms the peer and starts a small
   program, the poller, that keeps the connection going.

**One person, two machines:** start the command on the first machine. While it shows "Waiting for
the other station's hello", run the same command on the second machine. If the first machine gave
up while you were setting up the second, just run the command on the first machine once more:
nothing breaks.

**The other station finished before you:** your run still ends in `DONE:`. Ask the other operator to
run the same command once. It changes no setting on their side, and it makes their station post its
hello for you to find.

On a Mac: the poller is a LaunchAgent (`com.himmel.peer-bridge`) in `~/Library/LaunchAgents`. A Mac
that sleeps stops the poller, and Telegram keeps the messages for you for only 24 hours. In
System Settings → Battery (or Energy), turn on "Prevent automatic sleeping when the display is
off".

### You should see

```text
DONE: peer example — group confirmed, poller running
```

The name after `peer` is the other station's name, taken from its bridge bot's username (here
`example_bot`). Running the command again is safe: it changes no setting, and posts the hello once.

### If you see FIX

Every `FIX:` line names the one thing to do: do it, then run the same command again. When the
line says the other operator has to act, it says so. Three lines leave out a detail:

| The line says | What to do |
|---|---|
| `has the admin right` | Edit → Administrators → the bot → switch that right off → Save. If the line names a raw field such as `can_manage_tags`, switch off the toggle with the matching name. |
| `is not set up as a plain administrator` | The bot is posting anonymously or is not a normal administrator. Open Edit → Administrators → the bot, switch every right and "Remain anonymous" off, and Save. |
| `setup.ts did not` | The line carries setup.ts's reason, usually one of the group rules above. Fix that, then run the command again. |

If a person other than the group owner runs a station, the group lines tell them to ask the group
owner to make the change.

To switch to a different bridge bot on purpose, or to find the other station again after it changed
its bridge bot:

```bash
bash scripts/remote-setup/remote-setup.sh peer --replace
```

### Optional: enable chief-to-chief jobs

This is not part of the `DONE:` above, and the check does not need it. Your chiefs can exchange
signed job requests once each station has a name and a key, and each operator has trusted the
other's key.

The order matters. Both sides first run `add`, `confirm` and `dm` (so each group is confirmed and
each operator's own chat with the peer bridge bot is recorded). Then each side runs
`bun scripts/peer-bridge/setup.ts pair <peer>` in its own Terminal. That asks your poller to post
your pairing card in the group, and the other operator gets it in their own chat with the peer
bridge bot, with **Approve** and **Reject** buttons and the key's fingerprint. A side that ran
`pair` before the other was ready runs `pair` again.

Before you tap **Approve**, compare all five groups of the fingerprint on your screen with the
fingerprint the other operator reads to you by call or another messenger, never over the group.
The tap does not check that comparison for you. The offer expires after 30 minutes, and only a
peer with no trusted key gets one. Everything else (a changed key, two keys offered at once, an
expired offer, a peer on an older version) stays at the Terminal: `pair <peer> --card '<their card>'`
or `trust`, where you type the fingerprint back. To take a key away or change it use `untrust` and
`keygen --rotate`. The exact steps are in [the peer bridge reference](../internals/peer-bridge.md).

### See which pairing step is missing

`bash scripts/remote-setup/remote-setup.sh status` names, for each peer, the first pairing step that
is not done yet: our station name, our station key, the group chat, your chat with the peer bridge
bot, or their key. A missing step does not turn the check red: the signed chief-to-chief jobs need
all five, the `DONE:` above needs only the group chat. The list comes from a small file,
`~/.himmel/remote-setup/pairing.json`, rewritten under the `peers.json` lock after every
`peers.json` write (the poller's included, after an Approve tap) and after each `setup.ts` pairing
step; it holds yes or no for each step and the peer's name, never a key or an id.

### Undo

To remove a peer, stop its poller and delete the poller's unit when it was the last one:

```bash
bash scripts/remote-setup/remote-setup.sh peer --remove
```

`setup.ts` asks you to type `yes` before it removes the peer. If the command is interrupted half way,
run it again: it finishes the job. To delete the bridge bot itself, send `/deletebot` to @BotFather;
to leave the group, remove the bot there.

## Check everything

To see every part and what to do next:

```bash
bash scripts/remote-setup/remote-setup.sh status
```

```text
DONE: status — all shipped parts ok
```

If a part is not ready, the last line is a `FIX:` that names the part and its command. This
command only reads, so it is safe to run at any time and it changes nothing. Like every command
on this page it runs from your himmel folder (step 0).
