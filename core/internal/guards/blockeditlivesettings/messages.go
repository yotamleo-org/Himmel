package blockeditlivesettings

const noCanonText = "needs GNU realpath -m or python (3.x) — refusing to evaluate; install GNU coreutils (macOS: brew install coreutils && add gnubin to PATH) or comment the hook\n"

const refusing = "⛔ block-edit-live-settings: refusing "

const bypassText = `Bypass (single-run, set in the LAUNCHING shell — a per-call prefix cannot
reach the hook process):

    EDIT_LIVE_SETTINGS_OK=1 claude
`

const t3Text = `Code's
settings file, ${T3CODE_HOME:-$HOME/.t3}/userdata/settings.json.

That file holds T3's provider instances and the environment variables each
instance starts its agent with, so a write there can create an instance that
carries a himmel bypass flag. The operator changes it in T3's settings UI.

Reading it with cat, jq, grep and the other read-only commands stays allowed.

`

const harnessText = ` — it can write the live
harness registry, the primary checkout's scripts/harnesses/.

guard-t3-thread-tools.sh and block-read-secrets.sh read those descriptors on
every call: what an agent may launch and which login-token files are fenced.
Edit your worktree's own copy and land it through a PR.

`

const agyText = ` — it can write Antigravity/Gemini
live user configuration (~/.gemini/config/ or ${T3CODE_HOME:-$HOME/.t3}/userdata/providers/antigravity/),
or it runs an agy plugin/mcp subcommand that does (agy ignores GEMINI_HOME there; only
list, validate and help are read-only).

Reading it with cat, jq, ls, grep or the Read tool stays allowed (except OAuth tokens).

Bypass (single-run, set in the LAUNCHING shell):

    EDIT_LIVE_SETTINGS_OK=1 claude
`

const registryText = ` — it can write Claude Code's
session registry, ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/sessions/.

That directory is Claude Code's own session registry, one file per running
claude process. The chief guards trust the session name written there
(scripts/lib/session-name.sh), and nothing but Claude Code writes it.

Reading it with cat, jq, ls, grep or the Read tool stays allowed.

`

const liveText = `
This is a LIVE settings file: user-scope ($HOME/.claude/) or the PRIMARY
checkout's .claude/ — a change there takes effect immediately, unreviewed.

Edit the copy inside a worktree instead and let it ride that worker's PR
through review and merge (it only takes effect after the operator's next
launch):

    cd .claude/worktrees/<your-worker>
    # edit .claude/settings.json there

`

const otherReaderText = `If this is a heredoc that only MENTIONS a settings path in its body (the
write target is some other file) and its consumer is not a bare ` + "`cat` or `tee`" + `, the
guard cannot tell it from a write: write that file with the
Write tool instead and retry.
`

const openTargetText = `The text of this note counts as part of the command because a target is not written
out: name each file ` + "`cat` or `tee`" + ` writes in full (no variable but $HOME or a leading
$PWD, no wildcard, nothing under /dev/ or /proc/) and retry.
`

const noParserText = "shfmt is not on PATH, so the heredoc could not be read as data. Install shfmt: brew install shfmt (macOS), sudo apt-get install -y shfmt (Ubuntu), sudo pacman -S shfmt (Arch). A station install goes to a test VM first."

const commentOutText = "\nOr temporarily comment out the hook stanza in .claude/settings.json.\n"

const (
	tooDeepReason = "interpreter bodies (eval, bash -c) nested more than 3 deep are not judged, so they are refused fail-closed; run the innermost command directly"
	tooManyReason = "more than 16 nested command bodies (eval, bash -c, env -S, herestrings) in one command are not judged, so they are refused fail-closed; split it into smaller commands"
	splicedReason = "env -S text followed by further operands is spliced with them into one command that is not judged, so it is refused fail-closed; run the command directly"
	envFirstWord  = "env -S text whose first word is an env option or NAME=VALUE is re-parsed by env itself and is not judged, so it is refused fail-closed; run the command directly"
	envEscapes    = "env -S text carrying a backslash escape or ${VAR} that is not fully understood (unknown escape, unterminated quote, ${...} beyond a plain name, nested env, a first word that is an env option or NAME=VALUE) is not judged, so it is refused fail-closed; run the command directly"
	bodyOfText    = "the refusal above is for the body of a bash/sh/zsh/dash -c, eval, env -S or herestring in: "
	homeReason    = "an interpreter (python/node/perl/ruby) both reads the home directory (expanduser, homedir(), Path.home(), $ENV{HOME}, os.environ['HOME']) and writes a file, so it can build ~/.claude/settings*.json at run time; write the file from a worktree path instead"
	variantReason = "a word can spell a live settings.json/settings.local.json (a glob, brace or bracket leaf, a Windows alias such as a trailing dot, ::$DATA or an 8.3 name, or a recursive cp/rsync of a tree carrying .claude/settings*.json into the directory above a live .claude)"
	mentionReason = "the command text names a live settings.json/settings.local.json (worktree-relative spellings of the worktree's OWN copy are exempt; this one resolves to the primary checkout or $HOME)"
	folderReason  = "the command targets the primary checkout's .claude/ directory itself (cp/mv/install/rsync/ln/dd/tee/truncate/tar/gtar/bsdtar/unzip, git checkout/restore, or a -t/--target-directory destination)"
)

func (g *guard) t3Message(what, on string) {
	g.say(refusing, what, " on `", on, "` — it can write T3 ", t3Text, bypassText)
}

func (g *guard) harnessMessage(what, on string) {
	g.say(refusing, what, " on `", on, "`", harnessText, bypassText)
}

func (g *guard) agyMessage(what, on string) {
	g.say(refusing, what, " on `", on, "`", agyText)
}

func (g *guard) registryMessage(what, on string) {
	g.say(refusing, what, " on `", on, "`", registryText, bypassText)
}

func (g *guard) denyMessage(what, on, why string) {
	advice, note := otherReaderText, ""
	if g.openTarget {
		advice = openTargetText
	}
	if g.noParser {
		note = noParserText
	}
	g.say(refusing, what, " on `", on, "` — ", why, ".\n", liveText, advice, note, "\n\n", bypassText, commentOutText)
}

func (g *guard) denyCommand(why string) {
	g.denyMessage("a "+g.tool+" command", g.cmd, why)
}
