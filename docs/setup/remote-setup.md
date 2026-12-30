# Remote setup: reach your himmel station from Telegram

This page sets up the remote pieces of a himmel station, one part at a time. Each part is one
helper command that discovers every id for you: you never type a bot id, a chat id or a
username. Each command ends in one line that starts with `DONE:` (it worked) or `FIX:` (it
tells you the one thing to do, then run the same command again). A command is safe to run
again.

| Part | What it gives you | Status |
|---|---|---|
| [1](#part-1) | Your **main bot**: the bot your chief talks to you through | ready |

Parts 2 (away launches) and 3 (sudo bot) have no guided command yet. `status` and the Remote setup tile of the config UI still show whether each is set up (an away lease shows its end date and how it renews) and name the command to run next; both are optional, so a part that is off does not fail `status`.

## Before you start

You need:

- the Telegram app on your phone, signed in;
- a Terminal window of your own: a separate window, **not** Claude and **not** a `!` command
  inside Claude (the helper handles secrets and refuses to run there);
- about 5 minutes for part 1.

Step 0: in your Terminal window, go to your himmel folder. This guide assumes it is `~/himmel`:

```bash
cd ~/himmel
```

If you cloned himmel somewhere else, type `cd` and a space, drag that folder from your file
manager into the Terminal window, and press Enter. Every command on this page runs from that
folder, and every command works unchanged in bash, zsh and fish.

Step 1, once per machine: install himmel, if you have not done so here yet. The helpers read
your station through the installed himmel, so without the install parts 1 and 4 show `could
not read this part's status`. A computer that already has himmel for every project needs
nothing here. Otherwise install it into a project of your own, as
[Getting started](../getting-started.md) shows. More in [install.md](install.md).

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
