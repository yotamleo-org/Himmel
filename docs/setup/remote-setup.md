# Remote setup: reach your himmel station from Telegram

This page sets up the remote pieces of a himmel station, one part at a time. Part 1 is one
helper command that discovers every id for you: you never type a bot id, a chat id or a
username. It ends in one line that starts with `DONE:` (it worked) or `FIX:` (it
tells you the one thing to do, then run the same command again). It is safe to run
again. Part 3 is optional and has a few steps you do by hand.

| Part | What it gives you | Status |
|---|---|---|
| [1](#part-1) | Your **main bot**: the bot your chief talks to you through | ready |
| [3](#part-3) | The **sudo bot**: you approve single admin commands from your phone | ready, optional |

`status` and the Remote setup tile of the config UI show whether each part is set up and name the command to run next. Part 3 is optional: while it is off, `status` still passes.

## Before you start

You need:

- the Telegram app on your phone, signed in;
- a Terminal window of your own: a separate window, **not** Claude and **not** a `!` command
  inside Claude (the helper handles secrets and refuses to run there);
- about 5 minutes for part 1;
- for part 3 only: an authenticator app on your phone, and a user account that may use `sudo`.

Step 0: in your Terminal window, go to your himmel folder. This guide assumes it is `~/himmel`:

```bash
cd ~/himmel
```

If you cloned himmel somewhere else, type `cd` and a space, drag that folder from your file
manager into the Terminal window, and press Enter. Every command on this page runs from that
folder, and every command works unchanged in bash, zsh and fish.

Step 1, once per machine: install himmel, if you have not done so here yet. The helpers read
your station through the installed himmel, so without the install part 1 shows `could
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

<a id="part-3"></a>

## Part 3: the sudo bot (optional)

### What it is

Some commands need admin rights (`sudo`), and Claude cannot type your password. With this part,
Claude can ask for one such command while you are away. A second Telegram bot shows you the exact
command, and it runs once, only after you answer with a code from your authenticator app. Until you
finish the steps below, nothing can be approved.

Finish [part 1](#part-1) first: the Approve button comes from your main bot.

### In the Telegram app

1. Send `/newbot` to **@BotFather** again and make a second bot, for example `My himmel sudo`.
   Do not reuse your main bot.
2. Open the new bot's chat and press **Start**. Without this it cannot write to you.
3. Leave the chat with @BotFather open, you copy the token below.

### In your Terminal

1. Install the helper. It asks for your computer password:

   ```bash
   sudo bash scripts/lib/afk-sudo/install.sh --user "$USER"
   ```

   It prints a line that starts with `otpauth://`, and a QR code if `qrencode` is installed.
   **Add it to your authenticator app now, it is shown only once.** Scan the QR code, or choose
   "enter a setup key" in the app and type the letters between `secret=` and `&`.

   On a Mac the installer may stop and name one thing that is missing. Do that, then run it again.

2. Save the new bot's token. This opens a file that only the admin user can read:

   ```bash
   SUDO_EDITOR=nano sudo -e /etc/himmel/afk-sudo/notice-bot.env
   ```

   Paste the token right after `TELEGRAM_BOT_TOKEN=` on the last line. Save with Ctrl+O and Enter,
   close with Ctrl+X. If you do not have `nano`, put the name of your own editor there.

3. Show your Telegram id. Part 1 saved it:

   ```bash
   jq -r '.allowFrom[0]' ~/.claude/channels/telegram/access.json
   ```

4. Open the settings file:

   ```bash
   SUDO_EDITOR=nano sudo -e /etc/himmel/afk-sudo.json
   ```

   Change three lines and leave the rest as it is. Use your own id from step 3:

   - the first line with `"enabled"`: change `false` to `true`;
   - `"operator_id"`: change `0` to your id;
   - `"classes"`, the last line: list the commands you allow. Each one is the full path of the
     program and its exact words, and nothing else can be asked for.

   A harmless first command, on Linux and on a Mac. It runs as the admin user, asks for that
   user's number and changes nothing. You do not see the number, only whether the command worked:

   ```text
   "classes": {"who-am-i": {"argv": ["/usr/bin/id", "-u"]}}
   ```

5. Check it:

   ```bash
   bash scripts/remote-setup/remote-setup.sh status
   ```

### You should see

```text
  3  Sudo bot  ok  switched on; not checked here: the notice bot's token, which only root can read
```

Now ask for the command once yourself, with your phone in your hand:

```bash
bash scripts/lib/afk-sudo-request --session guide --ticket none -- id -u
```

The sudo bot sends you the exact command, the id of the request (eight characters) and a nonce
(four characters). Your main bot sends an **Approve** button. Before you press it, **read the
command in the sudo bot's message**, and check that both bots name the same id. Only the sudo bot's
message counts: if it is missing, or the command is not the one you expect, do not approve. Then
press the button and reply to the message that appears with the four characters, a space and the
6-digit code from your authenticator app. You have two minutes. The Terminal then says that the request ran, with `exit 0`.

If it says `no-notice-bot`, the token is missing: do step 2 again. If it says `off-allowlist`, the
command is not written in `"classes"` exactly as you asked for it. If it says `notice-failed`, press
**Start** in the sudo bot's chat and check the token.

**Missed the authenticator line?** Remove the old key, then run the installer again. It keeps your
settings and prints a new line:

```bash
sudo rm /etc/himmel/afk-sudo/totp.seed
```

There are more kinds of request than this list of fixed commands. They allow more, so read
[the details](../internals/afk-sudo.md) before you switch one on.

### Undo

To pause it, set the first `"enabled"` back to `false` in the settings file.

To remove it, run the uninstaller, then delete its settings. Without the second command `status`
keeps calling part 3 unfinished:

```bash
sudo bash scripts/lib/afk-sudo/install.sh --uninstall
```

```bash
sudo rm -r /etc/himmel/afk-sudo /etc/himmel/afk-sudo.json
```

Then delete the entry in your authenticator app, and send `/deletebot` to @BotFather to delete the bot.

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
