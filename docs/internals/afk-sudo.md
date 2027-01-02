# AFK sudo and the `run` kind

`scripts/lib/afk-sudo/` is the root helper that runs one privileged command after
the operator approves it with a TOTP code. Slice 1a
adds a second kind, `run`, which freezes one argv, shows it to the operator and
runs exactly that once. Slice 1b adds root's notice bot and a nonce bound to each request
and turns the run kind on. The helper is Linux-only: safe file
validation needs `O_PATH`, `/proc/self/fd` and `fstatfs`. On macOS only the sudo `request` kind installs and
runs (`install.sh` names the group `wheel`, a Homebrew or system python in the helper's shebang, and checks that
`/etc/sudoers` includes the drop-in directory); `run-request`, `grant-request`, `op-request` and `grant-spend`
answer `result=unsupported-platform`.

Files: `afk_sudo.py` (the helper, installed as `/usr/local/libexec/himmel/afk-sudo`),
`approval_broker.py` (the pending slot, TOTP, ledger), `never_remote.py` (the floor),
`install.sh`, and the session-side CLI `scripts/lib/afk-run`. Tests:
`scripts/lib/test-afk-sudo.sh`.

The operator runs `install.sh` with sudo, on a test VM first; an agent never runs it.

## The compiled switch

`RUN_KIND_SHIPPED` is a constant in `afk_sudo.py`. While it is false every
`run-request` answers `result=run-not-shipped`, whatever the config says, and an
approved record that somehow exists re-checks it at exec time. A config edit cannot
flip it: only a himmel release plus a re-install does. Slice 1a shipped it `False`;
slice 1b ships it `True`, now that every request reaches the operator through root's
notice bot. The config still keeps the kind off until `run.enabled` is `true`.

The unit tests need the run kind on without editing the constant. The helper
therefore also honours `AFK_SUDO_RUN=1`, but only inside the test seam
(`AFK_SUDO_ROOT` set and euid != 0), which an installed helper never is. This
refines the plan's wording: the plan says "compiled constant only"; the seam
variable exists so RED 10 can run in-suite, and the VM proof flips the constant
itself on the disposable VM's installed copy.

Check order for a run: `disabled` (top-level `enabled`), `run-not-shipped`,
`run-disabled` (`run.enabled` is not `true`), `no-allow-missing` (a Python without
`os.path.ALLOW_MISSING`; see the binding below), then the request checks, the last of
which are `no-setpriv` and `no-notice-bot`.

## The notice bot and the nonce (slice 1b)

A session could put any text into the bridge bot's chat, so a look-alike request message
cannot be ruled out there. The facts therefore come from a second bot whose token only
root can read, `/etc/himmel/afk-sudo/notice-bot.env` (`TELEGRAM_BOT_TOKEN=<token>`, root
0600). `install.sh` writes it from `notice-bot.env.template` (a `TELEGRAM_BOT_TOKEN=` placeholder, no
token) and prints the steps: `/newbot` at @BotFather, send the new bot `/start`, then `sudoedit` the file.
A station with no editor needs `SUDO_EDITOR=nano sudoedit <file>`; the installer prints the form that works here. While the file is missing or holds no token,
every `request` and `run-request` answers `result=no-notice-bot` (exit 5, no ledger row). A
file another user can read is `unsafe-perms`.

When a request is filed, the broker draws a nonce: four Crockford base32 characters (no I,
L, O or U; typed in any case, O read as 0, I and L as 1). It lives only in the root state
file. Root sends the notice: the id, the expiry, the nonce, the mode (`ALL` or the class
name), run-as, session and ticket, the cwd, every argv element as written (argv[0] with
the first 8 hex of its sha256; a glued `key=/path` element or a directory is never
presented as bound), stdin, the text of a shell `-c` program or a shown script file (argv[0]
included when it is a `#!` script), the
`blocked_by` and `why` claims, and the record hash. argv[0] or a file argument that a
non-root user can change in place (not owned by root, or group- or world-writable) is
marked `user-writable`; a file argument whose body is not shown (over 64 KiB, or one the
operator could not read), and a user-writable argv[0] that is not a shown script, is marked
`NOT SHOWN`. Text is escaped and each element is
framed (`⟦…⟧`) with control and non-ASCII characters shown as escapes. When an element (the cwd included) or the message would
pass its limit it is cut, and the whole request goes first as a `<id>.json` document, so
the nonce is never sent while the attachment may still fail. If either send fails the request is withdrawn (`result=notice-failed`, a `notice` ledger
row, the step spent): the operator never approves what they were not shown. The row carries a
`reason`: the failing call and an error kind (`sendMessage:api-4xx`, the class of the reply's
`error_code`; `curl-exit-N`, `curl-timeout`, `curl-os-error`, `no-curl`, `bad-response`,
`api-not-ok`, or `exception-<class>` when the send raised). Never the token, the URL or the reply text.
A notice that was sent writes a `notice` row of result `sent` with the request's `id` and `kind`, and as its
receipt the `message_id` the Bot API gave the facts message. A request row with no notice row after it means
delivery is unconfirmed: the send failed silently, or the helper stopped (or its ledger append failed) after
Telegram accepted the message.

The nonce applies to **both kinds**, sudo and run (the operator's default of 10-30, Q3).
The approve line is `approve <id> <nonce> <code>`; the helper reads `NONCE CODE` on stdin
(the two may also run together, the last six characters being the code). A wrong or
missing nonce is refused as `bad-nonce`. It counts on that request id only, never towards
the broker-wide lockout, and leaves the request pending. A valid code sent with it is spent,
since it was typed where a look-alike may have read it. After three wrong nonces on one id,
a call without a valid unspent code is refused `locked`, and a wrong nonce sent with a valid
code ends the request (`denied:bad-nonce`). So one id takes at most 4 nonce-and-code guesses,
and requests filed without proof are capped at 6 an hour (`max_per_hour`; proven ones are
not). The nonce is never in curl's argv (root's command line is world-readable),
the ledger, the requester's output or the attached document. The token and every Bot API
parameter reach curl on stdin (`-K -`).

The bridge bot sends only the id and the Approve / Deny buttons: `afk-sudo-request` and
`afk-run` no longer forward any request text. The notice bot is a different bot, so its
messages sit in a different Telegram chat from the bridge chat where the chief's messages
and the Approve prompts are, even though both use `operator_id` as the chat id. An ask
whose only message comes from the notice bot cannot be approved from the chief's chat. `afk-sudo-request --card ID --operator OP --session S` sends that bridge card
for a request root has already filed, with the buttons. The grant card is up to four lines:
`AFK grant <id>: approve <id> <nonce> <code> → run once · deny <id> <nonce> → refuse`, then
`The agent says: <description>` (the Bash call's own description, its first line), then
`Command (unverified): $ <first command line>`, then `session <S> · chief
<HIMMEL_CONSOLE_NAME or none> · nonce: notice-bot chat`. Neither agent line is cut at 80 or 100
characters: each is its first line with invisible characters dropped, and a field over 800
characters goes in full as overflow messages first and is cut on the card. `--desc` and
`--cmd` carry the two agent-supplied lines; an empty `--desc` adds no claim line, so without
them the card has line 1 and the session line only. The bridge bot is same-uid, so both lines
are the agent's words, marked so; root's notice holds the verified command, the nonce and
the `Does:` line. The card has no `Does:` line on purpose: a reading on a same-uid card would
be the agent's text claiming to be root's. The description is redacted in the hook before it
reaches this card, so a secret shape the redactor knows (a token, a key, a password flag) never leaves the host in it.
It exits 0 once the card is sent, 5 when there is no bridge token or the send fails, and 2
for an id that is not 8 base32 characters. The sudo kind's card keeps `read the
notice-bot message, then approve` with the same session and chief words. An Approve tap asks for the nonce and the
code; a typed or replied `NONCE CODE` pair is held like a bare code, never forwarded to a
session (a session can call the helper's `approve` itself).

After an approve, root sends the result through the notice bot: `ran <id> exit <n>
(<s> s)`, and on a non-zero exit the last three stderr lines, redacted (the hook's
`redact()` patterns, ported line by line, plus PEM blocks); never stdout. A refusal after
the code says `not run: <result>`. The bridge acknowledges a ran approve without the argv.

## Mode switch

Config `mode` is `"allowlist"` (default; any other or absent value reads as this) or `"all"`.

| | `allowlist` | `all` |
|---|---|---|
| Which argv | one a class names (`not-in-class` otherwise) | any |
| Runs as | the class's `run_as` (default root; root or `operator_user` only, any other user is `bad-user`); `--as` is ignored | `operator_user`, or root with `--as root`; any other user is `bad-user` |

The never-remote floor applies in both modes, at request and again at exec. At request in
`allowlist` mode an argv no class names is refused as `not-in-class` before the floor runs (it
never reaches the operator either way); an argv a class names goes through the floor.

## The frozen record

A `run-request` writes a root-owned record `STATE/records/<id>.json` (0600, dirs 0700,
created lazily): argv, `run_as` and its uid/gid, the absolute path of argv[0] and the
sha256 of its realpath, every argv element that resolves to a regular file (the resolved
path, sha256, size, whether its body was kept), what every argv element resolved to (`targets`:
one `file:<path>`, `dir:<path>` or `none:<path>` entry per element, `none:` holding the path a
name that does not exist yet would land on; an empty entry is an element that is no path: empty,
over 4096 characters, holding a NUL, or `/dev/null`), cwd and its device/inode, the env names, the stdin
size and sha256, session, ticket, `blocked_by`, why, created and expires. Its
canonical-JSON hash (sorted keys, no spaces, all fields except `id`) is stored in the
broker's pending payload, not next to the record.

- argv[0] resolves in the fixed PATH `/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin`, or as
  given when it holds a `/`. The path is kept as written, not normalised: `link/../x` is
  hashed and exec'd as the kernel opens it (links resolved before `..`), never as `x`.
- An argv element is read as the kernel opens it: joined to the cwd, links resolved before
  `..` (`realpath`). One that resolves to a regular file is hashed. A directory, or a name
  that is no file, is not hashed. An element under `/proc`, `/sys` or `/dev` (only `/dev/null`
  passes), a FIFO, socket or device, an existing file that cannot be opened and hashed, and
  an element whose path the kernel cannot walk are refused, never skipped. Before reading or
  hashing, `open_regular` rejects a path already resolving into `/proc`, `/sys` or `/dev`
  without opening it (a device can have side effects on open). It then takes an
  `O_PATH | O_CLOEXEC` descriptor, which does not invoke a device driver's open operation.
  Before any read-open it resolves `/proc/self/fd/N`, rejects the same pseudo prefixes,
  requires a regular file with `fstat`, and checks the descriptor's filesystem type with
  `fstatfs`: a file on one of the kernel's own filesystems is refused even when a private mount
  reached through another process's root gives the descriptor a non-pseudo path. The refused
  types are the list `KERNEL_FS` in `afk_sudo.py`, by magic number: procfs, sysfs, tracefs, debugfs,
  securityfs, cgroup, cgroup2, bpf, pstore, efivarfs, configfs, selinuxfs, smackfs, the AppArmor
  one, binfmt_misc, devpts, fusectl, mqueue, resctrl, xenfs, openpromfs, usbfs, binder, and the
  types the kernel uses only inside itself (nsfs, pidfs, pipefs, sockfs and the like). The numbers
  come from `linux/magic.h`; configfs, fusectl and mqueue are not in it and come from the kernel's
  source. Every other type is let through, tmpfs, hugetlbfs, overlay, network and FUSE mounts
  included, and so is a kernel filesystem the list does not name. The suite proves procfs on a real
  private mount and the other types by their number only. An unresolved target or failed
  filesystem query is refused too. Only a validated descriptor is reopened through
  `/proc/self/fd/N` for reading, never through the caller's path. The path-only descriptor
  is always closed; failures during the read-open or stream wrapping close any read fd too.
  Thus a path swap cannot trigger a device/FIFO read-open, and the listed types are refused
  even through private-mount aliases.
  "Cannot walk" is the helper's own walk, a name at a time with `lstat` and `readlink`, link
  targets included, failing for any reason but a missing name or a non-directory in the way, plus a `..` after a non-directory (the kernel gives `ENOTDIR`;
  plain `realpath` pops it lexically), a non-directory followed only by `/` or `.` (`f/` is not
  the file `f`) and a link whose target meets a non-directory: a walk past PATH_MAX in bytes, a name past 255 bytes
  that the walk reaches, a loop, a directory that cannot be searched. So a `python -c` program
  with a slash-bearing run that long is refused when every name before the run exists, and the
  same word in a file argument or stdin takes the same path, so moving it into a file does not
  help. Behind a missing name (`m/<300 bytes>`) the walk never reaches it: the element is bound
  `none` and the floor passes the word. `realpath` is not enough: plain, it keeps a link it cannot `lstat` as a plain
  name and a later `..` pops that name lexically, and before Python 3.13 strict and
  `ALLOW_MISSING` alike pop a `..` after a non-directory, so the string it returns is not where the
  kernel lands. A missing name walks on as the directory `install -D` creates, so a later `..`
  pops it and a later link is followed. A Python without `os.path.ALLOW_MISSING` (before 3.14,
  unless the tarfile CVE-2025-4517 fix was backported; Ubuntu's `python3.12` has it from
  3.12.3-1ubuntu0.7) predates those posixpath fixes, and the helper is tested only on one that
  has them, so there every run request is refused as
  `result=no-allow-missing` (exit 5, no ledger row). Through the CLI
  the floor reads the element first, so the answer is `result=never-remote rule=oversize` with
  a ledger row; `bad-file` (exit 5, no ledger row) is what a request the floor passes gets. At exec
  every element, argv[0] included, must resolve to the same target as at request, so a
  link relinked to another file, a directory or nothing, two links swapped between their
  files, a directory link retargeted, and a name that now names a file all report `changed`.
  A name that did not exist is held by the path it would land on, so a link above it that is
  retargeted, and an absent name that becomes a dangling link or a dangling link that is
  retargeted, report `changed` too: the command would write somewhere the operator never saw.
  A glued element such as `dd of=/path` is not read as a path: it is keyed by its lexical
  string, so a link above `/path` moved after the request is not seen. The slice 1b notice
  must show such an element as written, never as bound.
- One file is read and hashed up to 2 GiB (`FILE_CAP`, 2147483648 bytes, a constant and no config
  key). A larger one is refused by its size before the first read, so a sparse file costs nothing,
  and the bytes are counted again while reading, so a file that grows past the limit meanwhile is
  refused once the helper has taken one byte more (the read buffer under it may have fetched up to one block further). The limit is per file, not per request. It holds for every
  file a run or grant request names, for argv[0] and for the script and the schema of an installed op when they are hashed; the manifest that root wrote is read whole. A named file over
  it answers `bad-file` at request and `changed` at exec or `grant-spend`; an argv[0] found in the
  fixed PATH answers `result=error` at request.
- A directory element is bound by the path it resolves to, not by its contents: a directory
  changed in place compares equal. The slice 1b notice must not present a directory argument
  as bound.
- The run is of the file in place, not of the copy, and a file a command loads itself (a
  script it sources, an interpreter's imports, a config it reads) is not bound. The executor
  opens argv[0] once (`open_regular`), compares the open file's `st_dev` and `st_ino` with the
  frozen record, hashes that open file, and starts the program from the same descriptor,
  named `/proc/self/fd/N` and passed through `pass_fds` as a path-only (`O_PATH`)
  descriptor made from the open file: a name swapped between the check and the start (a
  rename over it, a link retargeted) cannot change what runs, which is the file the operator
  saw. The descriptor is path-only because the open file was opened as root, and Linux checks
  access when a file is opened: a read descriptor passed on would let a program that starts
  first as the run-as user (a startup hook under its home) read a root-only script. The same
  is done for the script an interpreter runs: when argv[0] is a known interpreter (`sh`,
  `bash`, `python3`, `perl`, `ruby`, `php`, `lua` and kin; not `node`, whose loader resolves
  the main script's real path itself, so a renamed-away or planted `<path> (deleted)` name
  still runs other code) and no option before it supplies the program (`-c`, `-m`, `-e`, any `--` option),
  the first word that is no option and names a bound file is replaced by its held descriptor
  (a word that names no file, such as the `ignore` of `-W ignore`, is skipped; a file given
  as an option's value before the script is taken for the script).
  Other file arguments are hashed from an open file and compared by identity, but still
  opened by path by the command. What is left: a file edited **in place** (same inode)
  between the hash and the start, which the session can do when it can write the file; an
  interpreter outside the name list (`node` among them), or one given its script after
  `-e`-style options, re-opens the script by path; `sh` started as `/proc/self/fd/N` is not
  named `sh`, so where `/bin/sh` is bash it runs outside bash's POSIX mode; and the program sees `/proc/self/fd/N` as its argv[0], so a
  multi-call binary that picks its applet from argv[0] does not find it. A script run this
  way sees its own location as `/proc/self/fd/N` too: a shell script's `$0` and a Python
  script's `__file__` (a script that finds sibling files from either looks in the wrong
  place and fails); Python's `sys.path[0]` is still the real directory, because Python
  resolves the link. The operator's notice for such a script should say so. A same-bytes
  file with a new inode now reports `changed`.
- Files up to 64 KiB are copied to `STATE/files/<id>/` so the floor scans their text; a
  larger file is hashed only (`shown: false`). A file the operator could not read
  themselves (not world-readable, not theirs) is hashed and never copied. File bodies
  therefore live in root-only state, never in the ledger.

## What runs after the code is accepted

The executor re-checks, in this order, and writes a ledger row on the first mismatch:
record hash (`hash-mismatch`); argv[0] and each file by sha256 and `st_dev`/`st_ino`, taken
from one open file each (see above), the cwd identity and that
every argv element resolves to the same file, directory or not-yet-existing path as at request
(`changed`, also when one is gone or no longer a regular file); `run-not-shipped`;
`run-disabled`; that the run-as user and `operator_user` both resolve (`bad-user`; a missing
or unknown `operator_user` never falls back to root's home); the floor again with the
current config (`never-remote`); that the run-as user is still root or the operator
(`bad-user`); the class match in `allowlist` mode (`not-in-class`). A non-root run
goes through `setpriv --reuid --regid --init-groups --no-new-privs --inh-caps=-all`
(`no-setpriv` at request time and again at exec when it is missing); a root run executes
directly. `--no-new-privs` also means a setuid or setgid tool (`crontab`, `sudo`) fails
closed in an operator-mode run.

The code is spent whatever happens next: a refusal after the code still consumed it.

## Never-remote floor

`never_remote.py` is installed root-owned beside the helper, so a config cannot remove
it. Five rules, each a membership test on one word set built from every argv element,
the whitespace-split words of each element, the file copies and the stdin (each word also
in its trimmed, `key=value`, normalised, realpath and basename forms; links resolve before
`..`). The `key=value` form is the text after the first `=`; a word that starts with a run
of `=` derives the text after the whole run once, so a `====` banner is one word, not one
form per `=`. A word that derives more than 64 forms, or whose path the kernel cannot walk (the
same walk as the binding above), is refused as `rule=oversize`:

| rule | refuses |
|---|---|
| `disk-wipe` | mkfs/wipefs/blkdiscard/partitioners, block devices, `rm` of `/`, a top-level directory or home (or a `/*` glob of one), btrfs subvolume delete of `/` |
| `secret-read` | `/etc/shadow`, ssh and gpg keys, the Claude credentials and channel `.env`, `.env`, `totp.seed`, secret-tool/gh token/himmel-secrets reads |
| `main-history` | a force push or delete naming main/master (`--force*`, `--delete`, a `+` or `:` refspec, or a short-flag cluster carrying `f` or `d`: `-f`, `-d`, `-fu`, `-df`), deleting `refs/heads/main`, `gh repo delete`; each in one command that runs `git` or `gh` (below) |
| `approval-system` | `/etc/himmel`, the libexec dir, state and ledger dirs, sudoers, visudo, this installer |
| `guards-off` | settings files and `scripts/hooks` outside a worktree, `hooks.json`, `--dangerously-skip-permissions`, `HIMMEL_*_OK=1` and `*_BYPASS*=1`, stopping the telegram bridge |

`main-history` judges one command at a time, not the whole word set: the argv is one
command, and each line of a file copy or the stdin is one, read both as written and with
each backslash and newline dropped (a heuristic for the shell, which keeps them in a comment
or single quotes). The command must also hold a word naming `git` (or `gh` for the two
delete forms), with quotes and backslashes dropped and cut at punctuation (`g'i't`,
`/usr/bin/git`, `$(git`, `os.system("git`), or, in shell text (a file line, or an argv
element of several words), a `$` or backtick word, which may name any program. A line that
expands a `$` word also holds the argv words and every line of the file that binds a value
(a `key=value` word, whose quoted or array value spans words, or a `for`, `select`, `set`
or `read` line), so `git push "$@"` and `B=main` then `git push -f origin "$B"` still
match. The argv command also holds the force, main and main-ref words of every file copy
and the stdin (never their program or push words), so `xargs git push --force origin` with
`main` on stdin still matches. A read-only lint whose arguments or brief lines name push, a
force word and main apart is not refused, nor is a lone `$x` argument, which no shell expands. The cost: a git
wrapper, alias or shell function under another name; a value bound away from the push line
by any other means (a variable in a non-shell file such as Python, `printf -v`, `mapfile`, a
`for`, `select`, `set` or `read` that does not start its line, a binding in another file copy, a value a loop reads from a
file or a pipe); a program in argv whose push or delete verb comes from stdin or a file copy
(`xargs git` with `push --force origin main` on stdin, `xargs -I{} git {} --force origin main`
with `push` on stdin, `xargs gh repo` with `delete o/r` on stdin, `xargs gh api -X` with
`DELETE repos/o/r/git/refs/heads/main` on stdin; the whole-request word set before this
change refused each of these); or a push whose words a
quote, heredoc or open bracket carries across lines. Each misses the floor and reaches the
operator's phone ask instead. The reading counts words and brackets and does not parse the shell,
so a bracket in a comment or a quoted word can end a value that spans lines too early (a miss of
the same kind) or carry it on too far, and that, a `=` anywhere in a line, comments included, a
`$` word in an argument of several words, or a program's name inside brackets or quotes can also
refuse a harmless call whose words name push, a force word and main.

A known writer only writes its text argument down, so the four other rules do not read that text. The writers are
`append-results.sh` (its bullet, unless it is a `READY-TO-SIGN` one), `owe.sh` (`--text`, `--reason`, `--ruling`) and the
Jira CLI `scripts/jira/dist/index.js` (the text of `comment`, `--desc` of `create`, and `--desc` and `--description` of `edit`).
A request gets this reading only when it is one plain call, `bash <script> …` or `node <script> …` as an argument list or as
one shell line (`JIRA_PROJECT_KEY=<KEY>` may lead it), and the script resolves to that file inside the checkout the
root-owned config names in `helper_update.checkout`. A shell line with an operator, a backtick, a `$(` or a `${`
outside single quotes, or with any other assignment in front, is judged whole; a plain `$NAME` inside double quotes and
an escaped `$`, backtick, quote or backslash run nothing and may stand in the text. A `$NAME` with a `[`, or with a
`:` and a letter, right behind it is judged whole, because zsh works out what follows. What the results doc already holds is
not read either, because that writer only adds a line to it. The program, every other argument, the
text of every other file the request names and the stdin are judged as before; the script's own text is judged line by
line. `main-history`, `oversize` and `never_remote_extra` still read everything. The request then goes to the operator,
never past them.

Config `never_remote_extra` only adds fnmatch patterns. A match answers
`result=never-remote rule=<name>` (exit 5), is ledgered, and gives the operator no
notice. It runs at request time and again at exec time.

It is word-set membership, not a semantic policy: blind to
computed paths, text a command fetches or assembles, a word split across quotes, and files
over 64 KiB. Co-occurrence over-blocks (an unrelated `main` beside `git push -f`, `rm` of a
top-level glob such as `/tmp/*`); that cost is accepted.

Honest limits: the floor is a seatbelt against mistakes and against an injected request
that names its target. It is not a complete policy: a script can compute a path the floor
never sees. In `all` mode one approved root run that computes its paths can change the
approval system itself (the config and `mode`, the floor, the helper, sudoers); the floor
only stops a request that names them. The operator's read of the notice (mode, run-as,
argv, script text, hash) stays the main control; the ledger and the morning report make
every run visible afterwards.

What the nonce does not close: anyone who reads the operator's notice-bot chat (a stolen,
unlocked phone) and also holds the authenticator can approve the request that notice
names. The nonce binds a code to the one request root described; it does not stop a
session from filing a misleading but truthful request (a script whose effect the operator
misreads), which is why the notice shows the script text and marks a shell.

### The Does line

`describe()` in `afk_sudo.py` reads the command bytes once, at request time, and root freezes
the reading in the record under `does` (so it is in the record's hash and in an attached
`request.json`, and never in the grant). It never reads session text, the classifier's reason
or a model: the reading follows the bytes, `/proc`, the passwd database and the signal table.
It is not redacted: it quotes words the command body below it already shows unredacted, and for `kill` a best-effort observation of the process name and owner that root read from `/proc` at that moment (the directory owner can differ from the process's uid, and a pid can be reused; the grant binds the exact bytes, not the process).

- **The gate.** One left-to-right scan. Outside quotes only letters, digits, `_ . / : = @ % + , -`,
  space and tab are plain; any other character stops the scan, among them `; & | < > ( ) $`,
  a backtick, a backslash, a newline, `#`, `*`, `?`, `[`, `{`, `~`, `!` and every non-ASCII
  character. An unquoted `=` that starts a word stops it (zsh expands `=cmd`). Inside single
  quotes every character is literal; inside double quotes `$`, a backtick and a backslash stop
  it. An open quote at the end, and a first word `NAME=`, stop it. The first stop is named:
  `no plain reading (uses "<c>" outside quotes); read the command`, `(ends inside an open
  quote)`, `(starts with a variable assignment)`.
- **Two readers**, by the basename of argv0. `bun .../chief-route.ts reply [flags] <chat> <text>`
  reads as `asks chief-route.ts to send you: "<text>"` for no kind or `chief-reply`, and as `asks
  chief-route.ts to route a <kind> message (its class picks Telegram, outbox or nobody)` for any
  other kind; its flag set (`R1_FLAGS`) is held equal to chief-route.ts's and the doc lint's by a
  suite row. `kill` reads as `sends <SIGNAL> to <targets>` (the process's name and owner from
  `/proc`, `every process in the calling shell's group` for 0, `every process this user can
  signal` for -1, `process group N`), and signal 0 as `checks that <targets> exist; sends nothing`.
- **The fallback**: `runs <argv0> with <n> arguments; no plain reading for it`. A record frozen
  before this helper reads `no plain reading (filed before this helper); read the command`. A
  reader that raises gives the fallback and one `describe-error` ledger row; the request is never
  refused or delayed by it.

A report a chief sends by `chief-route.ts reply` that holds a command the destructive-command
guard refuses (a forced kill by signal number, a recursive forced remove, a forced push) is
denied by that guard before the classifier runs, so no card is made for it: the chief writes
such a command in words after `Ran:` and sends again.

## Ledger

`/var/log/himmel/afk-sudo.jsonl` rows gain `kind`, `run_as`, `hash`, `blocked_by`,
`why` (cleaned, 200 chars), `mode`, `argv` (elements over 120 characters cut to 100),
`argv0_sha256`, `frozen` (files, stdin size and hash, cwd), `stdout_bytes`,
`stderr_bytes`, `stdout_sha256`, `duration_ms`. A refusal at request writes a row for
`never-remote` and `not-in-class` (the helper) and for `locked`, `busy` and `rate-limited` (the
broker) only. The other request refusals (`run-not-shipped`,
`run-disabled`, `no-allow-missing`, `bad-user`, `bad-cwd`, `bad-file`, `no-such-command`, `no-setpriv`,
`stdin-too-large`, `no-notice-bot`) answer on stdout and write none. A notice that cannot be
sent writes a `notice` row (`notice-failed`); one that was sent writes a `notice` row (`sent`, with its `message_id`). A reader of the Does line that
raised writes one `describe-error` row (`ts`, `session`, `cmd_sha256`, `error` the exception's
class name) for the request. A wrong nonce writes a `code-check` row
(`bad-nonce`). After the code, the executor's result
(`hash-mismatch`, `changed`, `run-not-shipped`, `run-disabled`, `never-remote`, `bad-user`,
`not-in-class`, `no-setpriv`, or the run itself) is the row. The ledger never holds the code, the
nonce, the seed, any output or a stdin body. A `busy` refusal writes one row per session per 10
minutes.

Every row an approve or a deny writes also carries `via` (`telegram` or `ssh`) and `approver` (see
[Approving over SSH](#approving-over-ssh)): the `code-check` rows (`approved` and each refusal:
`not-operator`, `locked`, `expired`, `no-pending`, `bad-nonce`, `replay`, `wrong-code`, `no-code`),
the `deny` rows (a single deny, its refusals, and each request a lockdown denies), and the `run` or
`grant` row that holds the re-run's result. Taken with the request row (which holds `blocked_by`), the
ledger shows per request the denial that caused it, the request, who approved or denied and how, and
the result of the one re-run. An `expire` row is not an answer, so it carries neither field.

## Spent steps

A code valid for request A is refused (`replay`) for request B when A ended without
running in the same 30-second step. Deny, burn and a failed code check spend the
current step; an expiry spends the step the request ran out in (not the lazy detection
time). All writes keep the maximum step.

## The `grant` kind

The hooks of this kind are switched off in the shipped hook lists; a refused call files a
run request instead (see the classifier request hook below).

A grant lets one Bash call the permission classifier refused run once in the worker's own
session, after the operator approves it. Nothing runs as root: root only records the
approval, and the worker's retry passes the classifier for that one call.

1. The classifier refuses a Bash call. `scripts/hooks/approval-grant-request.sh`
   (`PermissionDenied`, matcher `Bash`) pipes the command's exact bytes to
   `sudo -n afk-sudo grant-request --session S --cwd D --why <reason> --desc <description>`,
   where the description is the Bash call's own `description` field, first line only, at
   most 200 characters, with every control (Cc), format and bidi (Cf) character and U+2028
   and U+2029 dropped, so no line separator can draw a forged line on the card (empty when
   the call has none, or when `perl` is missing). An empty reply from the helper, as an
   older helper that does not know `--desc` gives, makes the hook ask once more without
   `--desc`, so a grant never fails closed on version skew. It prints nothing
   and exits 0 on every path. It files only a reason with a bracketed classifier category
   (`[Unauthorized Persistence]`): a no-verdict denial, "Classifier unavailable" or a
   credential, secret, token or exfiltration category files nothing.
   The hook then sends one line or card per result, every send detached so nothing
   delays the hook. The card goes to the operator's bridge chat, the chat the chief's
   messages and Approve prompts are in (chat id = the helper's `operator_id`); the other
   lines go through the bridge outbox, whose class table routes each kind (a refusal, an
   approval or a denial to the monitoring chat, an expiry to the operator's chat). The chief `<C>` is the current
   one: `HIMMEL_CONSOLE_NAME` names the launching chief, and each
   `consoles/<chief>.md.handover` marker chief.sh writes at a succession is followed while
   the successor's inbox exists. A name that is not a plain session name (a `/`, `..` or
   any character outside `[A-Za-z0-9._-]`) is no chief and is never followed.
   - `result=pending`: the card (`afk-sudo-request --card`: id, session, chief, Approve /
     Deny); one line appended to the chief's bridge inbox, which wakes its waiter:
     "[afk-grant-request] AFK grant <id> asked on the phone: session <S> had <head>
     refused by the classifier as [<category>]; approve or deny it there before
     <HH:MM>, or it expires and nothing runs"; and one detached waiter (`--watch`) that
     polls `afk-sudo status <id>` until the request ends and posts one outcome line,
     `grant <id> for <head> [<category>] from session <S> (chief <C>) <outcome>`, both
     through the bridge outbox and into the current chief's bridge inbox:
     `approved: that session's next identical call runs once` (kind
     `afk-grant-approved`), `denied, nothing ran` or `approved but refused by the
     helper (<result>), nothing ran` (kind `afk-grant-denied`), `expired, nothing ran`
     (kind `afk-grant-expired`). The waiter asks at least once, also when it starts late, and
     asks no more from the expiry plus 130 s on, posting nothing.
   - any other result (busy, rate-limited, `notice-failed`, `no-notice-bot`, a floor
     refusal): one line through the bridge outbox as kind `afk-grant-refused`, also
     appended to the chief's bridge inbox: "AFK grant refused, no ask was sent and
     nothing ran: session <S> (chief <C>) had <head> refused by the classifier as
     [<category>]; <why>", the head in backticks. `<head>` is the program's basename
     (plus the next word's for a runner such as bash or npx, unless that word is a flag
     or carries a quote), never an argument. A never-remote result says its rule and
     that the call can never be approved from the phone, so the worker must take another
     route.
   - no chief: with `HIMMEL_CONSOLE_NAME` unset, a session whose own chief inbox
     `~/.claude/handover/bridge/consoles/<its -n name>.md` exists is a chief and routes
     its own ask. Any other session files nothing; it gets one `afk-grant-refused` line
     saying no ask was sent, naming it, the command head and the category, only when
     `afk-sudo mode` reports `enabled=true` and `grant_enabled=true`.
   - grants off (`grant-disabled`, `disabled`, or a `mode` that does not report both
     flags true): it sends nothing in any branch; `afk-denied-to-request.sh` owns that
     refusal.
2. Root refuses a secret read or another never-remote shape before any notice is sent.
   Otherwise it binds every file the command names (sha256 and dev/inode, as in the run
   kind), freezes the record and sends the operator a notice built from root's record,
   never from the classifier-denial log. Its head is six lines (seven when the command has
   more than one line), at most 507 characters:
   `approve <id> <nonce> <code> → run once · deny <id> <nonce> → refuse`; `Does: <reading>`
   (root's plain reading of the command bytes, fitted to 100 escaped characters and ended
   `…` when cut; see "The Does line" below); `The agent says:
   <description>` (the agent's claim, cut at a word boundary at 75, or `(not stated by the
   session)` when there is none; the description is redacted before its 200-character cut, in
   the hook and again in root); `The classifier says:
   <classifier category> — <reason>` (cut at 56); `Command (unverified): $ <first
   line>` (cut at a word boundary at 85, then `…(+n lines)` on its own line); `Chief: no view`
   (the permission hook files the ask, so no chief has a view). A cut ask adds
   `TRUNCATED, full request attached` under the head, never above it. Below the head: the
   session, ticket and expiry, the cwd, the full command (up to ten lines, each cut at a
   word boundary at 300) and each bound file's path and sha256. A file's text is never on
   the notice; the attached request holds it. The `Does:` line adds at most 107 characters to
   the head, so a few more notices fall back to `command and files: see the attached
   request` in place of the body; the head, `Does:` line included, is always kept.
3. The operator replies `NONCE CODE`. Root writes the grant
   `/var/lib/himmel/afk-sudo/grants/<id>.json` (root, 0600), with an expiry of now plus
   `grant.ttl_s`, and an empty marker `/var/lib/himmel/afk-grants/<sha256>.<id>` (root,
   0644, in a root 0755 directory).
4. The worker retries the same bytes. `scripts/hooks/approval-grant-check.sh`, the last
   member of the PreToolUse Bash chain, finds a marker for the hash and asks
   `sudo -n afk-sudo grant-spend --session S --sha256 H --cwd D`. Under a lock, root
   removes the grant before it checks anything, so the grant is spent whatever the answer.
   It then checks the session, the cwd's dev/inode, every bound file and the floor.
   Only `result=granted` gives an `allow`.

The marker is only a hint that saves a sudo call on every other Bash command. A marker
with no root grant behind it allows nothing, and a grant file that is not root-only
answers `unsafe-perms`. The guards in the chain still run: a deny from any of them wins
over the allow, and an ask from any of them still asks.

Residuals (the grant binds the bytes and the files the command names, not what
it loads at run time, such as a package an `npx` call downloads; the upgrade path is the
run kind's frozen argv for anything that needs more):

- Files are found by splitting the command into shell words (operators such as `;` and
  `|` split too) and resolving each word against the request's cwd. A file the command
  reaches through a variable, a command substitution or a `cd` is not bound; the notice
  shows the full command for the operator to judge.
- The worker runs its own command after the spend checks the bound files, as the same
  user that can write them. A process of that user that rewrites a file between the check
  and the run is not caught: the binding catches changes made before the retry, not a
  worker racing its own call (layer decision: accept; the run kind, in which root
  executes the file it holds open, is the path for a command that needs more).
- An ask from another chain member on the retry still spends the grant.
- The worker learns of the approval from the operator or the chief, or by polling
  `sudo -n afk-sudo status <id>`. Nothing tells it directly.
- A request is filed only while `grant.enabled` is true. The helper keeps its own cap
  (one pending request, `max_per_hour`).

## Config keys

Keys and defaults: `scripts/lib/afk-sudo/afk-sudo.json.template`; ranges: the `cfg_int` calls in `scripts/lib/afk-sudo/afk_sudo.py`. `install.sh` writes them with the safe defaults on first
install from `afk-sudo.json.template` (beside it). Over an existing config it adds the keys the template has and the
config lacks, nested ones too, changes no existing value, keeps the file's mode and owner, and prints key names only.
The installer refuses what the helper refuses: a config that is a link or not a regular file, not owned by root, or
group- or world-writable is left as it was, with a non-zero exit. A config that is not a JSON object is refused too.
The new file is fsynced before it replaces the old one. Just before the replace the installer re-reads the config and
stops, leaving it as it is, if it changed since the read. The helper takes no lock on the config, so a `lockdown`
landing in the few microseconds between that re-read and the replace would still be overwritten with the value
read earlier; run the install while the station is quiet, and check `enabled` afterwards.

A pull never refreshes the root-owned copies, so a helper or op merged after the last install is missing at the
station until the operator re-installs (a station once refused the size-approval op as `unknown-op` until then).
`scripts/himmel-update.sh` (the update and `--check`) compares each installed file under `/usr/local/libexec/himmel`
with the checkout through `install.sh`'s `stale_files`, and when any differs prints the count, one path and the exact
command to run at a terminal: `sudo bash <checkout>/scripts/lib/afk-sudo/install.sh --user <login>`. It installs
nothing itself. No value of the config is touched by a re-install or by a boot: `ops.enabled` stays what the
operator set.

While away, the operator applies the same re-install with the `helper-update` op: a chief sends
`/op helper-update commit=<sha>` (the sha from
`gh run list --workflow ci.yml --branch main --status success --limit 1 --json headSha`). The operator approves the
notice with the nonce and code. It needs `ops.enabled` and `helper_update.enabled`, and it reaches a station with the
next manual install. The template ships `helper_update` off with an empty `repo` and `checkout`, and the op fails
closed until both are set. The one-time station step, after the op's VM proof has passed: run
`sudoedit /etc/himmel/afk-sudo.json` and set `helper_update.repo` to the himmel repo's `<owner>/<name>`,
`helper_update.checkout` to the station checkout's absolute path, and `helper_update.enabled` to `true`. A release
that changes `never_remote.py` or a sudoers file still needs this command at a terminal.

A run that is killed is
restored by the next call of the op, unless someone has installed since: a terminal re-install more than 305 s after the run started is never rolled back, and the op tells installs apart by file change time, so one inside that window is restored over.

## Turning it off

Narrowest first. Each is a root edit of `/etc/himmel/afk-sudo.json` (`sudoedit`), read
again by the helper on every call, so it takes effect on the next verb:

1. `"mode": "allowlist"`: only the argv a class names runs. A pending free-form request
   answers `not-in-class` when it is approved.
2. `"run": {"enabled": false}`: no run request is filed, and a pending one answers
   `run-disabled` when it is approved. The sudo-class kind is unaffected.
   `"grant": {"enabled": false}` does the same for the grant kind, and every `grant-spend`
   then answers `grant-disabled`, so a live grant and its marker allow nothing.
3. `"enabled": false`: every verb except `mode`, `lockdown`, `status` and `run-status`
   answers `result=disabled`, `approve` and `deny` included, so a pending request can no
   longer be approved. `lockdown` (below) writes this value and also denies the pending one.
4. No token in `/etc/himmel/afk-sudo/notice-bot.env` (`sudoedit`): no request of either kind is
   filed (`no-notice-bot`). A pending one can still be approved with the nonce already sent.
5. `sudo bash scripts/lib/afk-sudo/install.sh --uninstall`: removes the helper, the floor
   module and the sudoers rule. The config, the seed, `notice-bot.env`, the state and the
   ledger stay.

A session cannot do any of these: the config, the helper and the sudoers rule are root-owned.

**`/afk-lockdown` (slice 4).** The one Telegram verb that only narrows, for a
lost phone or the end of a trip, in two steps because every session runs as the operator's
uid and can call the helper itself. Typed bare by the operator in their private chat, it
calls the root helper's `lockdown --from SENDER --chat CHAT`, which only makes root send an
8-character lockdown nonce through the notice bot (one live at a time, for 120 s; a bare call
while one is live sends nothing new; with no notice bot it answers `result=no-notice-bot`).
`/afk-lockdown <nonce>` calls `lockdown --with-nonce` with the nonce on stdin, which checks
the sender and chat against `operator_id`, spends the nonce, rewrites the config with
`"enabled": false` (everything else, mode included, untouched), denies every pending request
(a `deny` ledger row each) and writes a `lockdown` ledger row. Any other text after the
command is refused and nothing runs. It works on a station that is already off, and a station
stays off until root edits the config back: no verb, flag or argument sets `enabled: true` or
`mode: "all"`, and `lockdown --enable` is a usage error. A lockdown needs no TOTP code (it
cannot widen anything), and it leaves live grants dead because `grant-spend` answers `disabled`. While
the bridge's own lockdown switch is on, the poller does not consult this route at all.

## The `op` kind: station ops

A station op is one named, versioned, reviewed script in `scripts/station-ops/<op>.sh` with a
schema `<op>.json` (name, version, `run_as`, `timeout_s`, `effect`, `params` as an `enum` or a `re`,
optionally `when: "key=value"`). `install.sh` copies them root-owned into
`/usr/local/libexec/himmel/ops/` and `build-manifest.py` writes `manifest.json` (per op: version and the
sha256 of the script and of the schema). The helper runs **only the installed copy** that still hashes
to the manifest; the repo copy is never executed. OPS-1 ships `cron-entry.sh` (the operator's crontab, one
`# HIMMEL-<tag>` line), `cron-system.sh` (`/etc/cron.d/himmel-<tag>`) and `system-update.sh`
(`pacman -Syu` on Arch, `apt-get` on Debian; log in `/var/log/himmel/ops/<id>.log`), each with its
`<op>.json` schema.

OPS-2 adds three more, each `<op>.sh` plus `<op>.json`:

| op | runs as | what it does |
| --- | --- | --- |
| `autologin`, `reboot-recover`, `chief-restart` | root, root, operator user | What each does, its parameters and its guards: `bash scripts/station-ops/<op>.sh --help` (`recover.sh --help` for the login-time half of `reboot-recover`) and the `effect` in `<op>.json`. |
| `size-approval` (`size-approval.sh`; `key`, `label`, `files` of 1 to 3 digits, `scope` of 32 hex, `reason` one word of `A-Za-z0-9,.:_-`, all required) | root | The operator keeps one oversized brief whole: writes `/var/lib/himmel/size-approvals/<key>.<label>.<files>.<scope>` (root, 0644, in a root 0755 directory), one line `SIZE-APPROVAL <expires> <key> <label> <files> <scope> <id> <reason>`. `<expires>` is the run plus 7 days, and every run renews it (`changed`). Nothing reads the file now: `size-override.sh` has no operator route and the chief decides every size case, so this op is unused. |
| `helper-update` (`helper-update.sh`; `commit` of 40 hex) | root | Re-installs the helper, broker, floor and ops by running the commit's own `install.sh` from a root stage, after the approval. The commit must be on GitHub's main (by main's sha) with a successful `ci.yml` run at that sha, not older than the installed commit (`/var/lib/himmel/afk-sudo/helper-commit`), and the checkout named in `helper_update.checkout` must hold the same files. At the request it fetches metadata only and runs nothing from GitHub; the notice names the PR, its merger and approvers, a compare link from the installed commit and a `WARN` for `install.sh`, `ci.yml` or `never_remote.py`. A changed `never_remote.py` or sudoers file needs a terminal. It snapshots libexec, the sudoers files and the config, restores them on any failure or after an interrupted run, and is off until `helper_update.enabled`. It checks only honest changes: a merged helper that skips the floor installs like any other. |
| `docker` (`docker.sh`; `action=start\|stop`) | root | Starts or stops the three Docker units for the current boot and never enables or disables one: `bash scripts/station-ops/docker.sh --help`, the script itself and the `effect` in `docker.json`. |

An op whose schema says `"run_as": "operator-user"` runs as `operator_user` under `setpriv` (uid, gid and groups
dropped, no new privileges, no capabilities, a fixed environment with that user's `HOME`) and its notice says "Run as: the
operator user (not root)"; `"wants_session": true` appends `--session <the requesting session>` after the
parameters, and `"not_session": "<param>"` makes the helper refuse (`result=self-restart`, a ledger row, before any
notice, and again at approval) a request whose session equals that parameter. `chief-restart` sets all three, and its script
refuses a self-restart as well, by the chief's name or its thread id. The session label is typed by the caller, so
this guards against mistakes; the operator's code is what protects.

`chief-restart` sends the registered T3 chief thread a message to reload its handover doc. It stops nothing, starts no
session and does not revive a settled thread. Its `--check`, run at the request and before the code is entered,
already runs `scripts/t3/chief-thread.sh` from the named checkout as the operator user; the send also runs
`scripts/t3/t3-send.sh` from that checkout. A hung chief keeps the message queued: stop the thread by hand in T3
Code, then give the command again. A dead or full thread: open a new one in T3 Code and register it as chief. After a
computer restart, `recover.sh` sends the same kind of message to the one chief registered with the armed doc, and
starts no T3 Code: unless T3 Code is open, the status says to open it and give `/op chief-restart`. An arming is used
once, also when nothing was sent. To arm the same doc again, disarm first, then arm. Arm again after a chief handover,
because the marker still names the old chief's doc.

These two ops run from the installed copy, `recover.sh` from the checkout. After a merge that changes them, update the
checkout and reinstall (`sudo bash <checkout>/scripts/lib/afk-sudo/install.sh --user <operator user>`). Between the
merge and the reinstall, do not arm reboot recovery and do not use `chief-restart`.

```text
afk-sudo op-request --session S --ticket T NAME key=value...     (or /op NAME key=value... from the operator's DM)
```

The helper refuses before any notice: `ops-disabled`, `unknown-op`, `changed` (an installed file differs
from the manifest), `bad-param name=<p>` (outside its enum or regex, missing when required, present when
its `when` does not hold, unknown or repeated), `never-remote`. It then runs the op with `--check` as
root, and the notice shows the name, version, params, the schema's effect and the `--check` line ("will
set …"). The approval is the usual `NONCE CODE`. Approval re-checks the manifest hash and the params
(`changed`, nothing runs), then runs `<op>.sh --id ID --operator-user U --key value …` as root with a
fixed environment. Each op is idempotent, prints one last line
`op=<name> id=<id> result=changed|unchanged|would-change|bad-param|failed [name=<p>] detail=…`, and the
helper ledgers it as `op`, `version`, `op_result`, `detail` on the `run` row (the request, code-check and
run rows are the broker's). `cron-entry` `command` is one absolute path with no arguments under
`/usr/local/bin/`, an executable that is root-owned and not group/other-writable, checked at `--check` and
at run (a limit: any such executable passes, not only a message-session opener; pin it to the installed
opener once one ships). `cron-system` is root only (an operator-user job goes through `cron-entry`), and its `command` is one
path with no arguments under `/usr/bin` or `/usr/sbin`, reached through no symlink, an executable whose
directories all the way up are root-owned and not group/other-writable. The never-remote floor reads the op name and its parameters, not the installed
script's own path, so a parameter that names `/usr/local/libexec/himmel` is refused (`cron-system` root jobs
are therefore limited to `/usr/bin` and `/usr/sbin`). `ops.enabled` is off by default; `lockdown` denies a
pending op request like any other.

## Approving over SSH

`himmelctl approve <id>`, `himmelctl deny <id>` and `himmelctl approve status <id>` let the
operator answer a pending request from an SSH shell, for example after a classifier denial when the phone
is out of reach. A deny carries the request's nonce, as the Telegram `deny <id> <nonce>` does; after three
wrong nonces on the request it also needs the current code. It is a thin caller of the same root helper the
Telegram route calls:

```text
sudo -n /usr/local/libexec/himmel/afk-sudo approve ID --from OP --chat OP --via ssh --approver USER   # NONCE CODE on stdin
sudo -n /usr/local/libexec/himmel/afk-sudo deny    ID --from OP --chat OP --via ssh --approver USER   # NONCE [CODE] on stdin
sudo -n /usr/local/libexec/himmel/afk-sudo status  ID
```

What the verb checks itself: the id is 8 characters of `a-z2-7`; `approve` asks for the nonce first
(`Nonce:`, the 4 characters from the request's Telegram notice) and refuses a malformed one before it asks for
the code (`Code:`, 6 digits), so the flow is request, nonce, then the authenticator code; on stdin
each is one line. `deny` reads `Nonce [Code]:` on one line. The config at `/etc/himmel/afk-sudo.json` names a numeric `operator_id` and an
`operator_user`, and the caller is that user (checked before anything is sent, for `approve` and `deny`; a
read of `status` needs no identity). The nonce is the one root put in the notice-bot message, and it and
the code travel on stdin only (a masked prompt on a terminal), so neither is in any argv, log or ledger
row. The `--from`/`--chat` the helper checks against `operator_id` always come from the config, never from
the caller's input.

What the helper and broker still check, unchanged for both paths: the operator id, the lockout, the
request's window, the nonce (`bad-nonce`), the TOTP code and its single-use step (`replay`, `wrong-code`),
the frozen record and its hash (`hash-mismatch`), the file, `argv[0]` and cwd bindings (`changed`), and the
never-remote floor. A request re-runs at most once, as the exact record the operator was shown; an
approve of a record changed after the request is refused, and a request nobody approves expires and its
denial stands. A guard refusal (`--blocked-by hook:<guard>`) is approvable like any other claim, subject
to the floor. With the station off (`enabled` false) or the run kind off (`run.enabled` false), there is
nothing to approve and the helper answers `disabled` or `run-disabled`.

`--via` (`telegram` or `ssh`, default `telegram`) and `--approver` (default: the sender id) are the
caller's claim, like `--from`: a process running as the operator's user can pass any value, and the
nonce plus the code are the control. They exist so the ledger can say who approved and how.
The broker refuses an unknown `via` (`bad-via`) before it reads state or writes a row. The Telegram route
passes neither flag, so its rows say `via=telegram`.

**Deviation from the design spec.** Spec section 5 ends "No SSH approve verb: an operator with a shell
runs `sudo` directly." The ticket body, its Definition of Done and the operator rulings of 10-29 and
10-31 require the verb, and "log all actions that are done this way", so the ticket wins. The verb
adds no approver (the user who may run it can already `sudo` the helper) and the shell route has the
same code, nonce and floor as Telegram; what it adds is the ledger's `via=ssh` and a CLI that keeps the
nonce and code out of argv. The spec is amended by the chief, not here.

## Verbs

See the verb parsers and the `mode` reply in `scripts/lib/afk-sudo/afk_sudo.py`.

## afk-run

See the header of `scripts/lib/afk-run`.

A request needs a reason: without `--why`, or with a blank one, `afk-run` exits 2, sends nothing and
says so. `afk-prompt-to-request.sh` fills `--why` with the first line of the Bash call's own
description, redacted; when the call has none it asks the session to write the reason.

### A classifier refusal files its own request

The model does not call `afk-run` for a command the classifier refused: the classifier reads
that call as a way around itself and refuses it too. Instead
`scripts/hooks/afk-denied-to-request.sh` (`PermissionDenied`, matcher `Bash`, timeout 60 s, the external-call tier)
files the request from the refused call's own bytes:

```text
afk-run --no-wait --session <session_id> --ticket <branch ticket|none> \
        --blocked-by classifier --cwd <cwd> --why "classifier refused: <category>" -- ARGV
```

ARGV follows the prompt hook's rule: a plain command is its own argv; anything else is
`bash -c <the exact bytes>`. Nothing runs at filing; root runs the frozen argv once, after
`NONCE CODE`, as above.

**When it files.** Only while the operator is away: `mode` must answer `enabled=true`,
`run_enabled=true` and `classifier_requests=true`, whatever `grant_enabled` says.
`classifier_requests` is a top-level key of the root config (default `false`); the operator
sets it with `sudoedit /etc/himmel/afk-sudo.json` when leaving and clears it on return. Nothing
user-writable turns it on, and there is no verb for it. `afk-prompt-to-request.sh` still keys on
`enabled` and `run_enabled` only.

**What files.** Only a real refusal: the denial reason must carry a bracketed classifier
category (`[Unauthorized Persistence]`). "Classifier unavailable" and no-verdict denials carry
none, and the call is simply retried. Nothing heads toward Telegram before approval that should
not: a command that matches a `redact()` shape (`scripts/lib/redact.sh`, the patterns
`log-classifier-denial.sh` uses) or a credential or exfiltration category files nothing, and the
free-text reason is never passed, only the category. A command any of whose words is an
`afk-run` path is skipped. That skip is best-effort, a word scan and not a parse, so a computed
path is not seen; root's checks and the operator's code still apply to it.

It also files nothing, prints nothing and exits 0 when `AFK_DENIED_TO_REQUEST_OFF=1` is set in
the launching shell, without `jq`, for a tool other than Bash or an empty command, and when the
helper is absent or sudo refuses. It never asks for a `retry`.

**What root adds for `blocked_by=classifier`.**

- At most 2 such requests an hour, and never the last free request of `max_per_hour` or the
  last free pending slot: the rest answer `classifier-rate-limited`. A request filed on purpose
  keeps that room.
- The same argv from the same session answers `duplicate` while an earlier request for it is
  pending or inside its ttl.
- A bound data file is shown by path and sha256 only (`NOT SHOWN`), never its body, and no copy
  is kept. A script `argv[0]` (`#!`) and an interpreter's script operand still show their text.
  The floor reads every body before this.
- The floor's `secret-read` rule also names `*/.aws/credentials`, `.netrc`,
  `.git-credentials`, `*/gh/hosts.yml`, `*/.docker/config.json`, `*/.kube/config`, `.npmrc`,
  `.pypirc` and `.env.*`, for every kind.

Accepted residual: the refused session is not told the request id. `PermissionDenied` can
return only `retry`, and no text reaches the model. It learns the outcome from the operator or
the chief, or with `afk-run wait <id>` (the id is in the notice and in root's ledger).

Once a request is filed, `afk-run` sends the bridge bot's id-only message with the Approve /
Deny buttons (token from `TELEGRAM_ENV`, default `~/.claude/channels/telegram/.env`, passed
to curl on stdin; skipped without a token; `AFK_TELEGRAM_API` overrides the Bot API base).
The facts and the nonce come only from root's notice bot.
