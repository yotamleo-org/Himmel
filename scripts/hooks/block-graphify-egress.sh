#!/usr/bin/env bash
# PreToolUse hook (Bash|PowerShell) - NARROW data-egress fence for `graphify`
# Fast-exits 0 for every command that is not a
# graphify invocation; for a graphify command it delegates the corpus x
# provider x purpose decision to scripts/guardrails/graphify-fence.sh and
# propagates its verdict (fence exit 2 = deny, surfaced to Claude via stderr).
#
# Hook I/O contract (mirrors block-read-secrets.sh): input is JSON on stdin.
#   exit 0 - allow (default)
#   exit 2 - block; stderr is shown to Claude and the user
#
# The egress policy + all fail-closed logic live in the fence; this hook only
# does the stdin parse + the word-boundary graphify gate.
set -uo pipefail

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-graphify-egress.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
# Raw-substring fallback for input we cannot structurally parse (jq missing, or
# malformed JSON). Stay NARROW: fail closed only when the payload mentions
# graphify; otherwise allow (never block unrelated Bash on an unparseable input).
_raw_decide() {
    case "$1" in
        *graphify*)
            echo "block-graphify-egress: unparseable tool input mentions graphify; refusing (fail-closed). Install jq / fix the payload or comment the hook." >&2
            exit 2
            ;;
        *) exit 0 ;;
    esac
}

input=$(cat)

if ! command -v jq >/dev/null 2>&1; then
    _raw_decide "$input"
fi

# jq present but the JSON is malformed -> same raw-substring fallback (a graphify
# mention in an unparseable payload fails closed rather than sailing through).
if ! printf '%s' "$input" | jq empty >/dev/null 2>&1; then
    _raw_decide "$input"
fi

tool=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null || true)
case "$tool" in
    Bash|PowerShell) ;;
    *) exit 0 ;;
esac

cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
[ -n "$cmd" ] || exit 0

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# COMMAND-POSITION `graphify` match, not "the word appears
# anywhere". The old word-boundary check below matched a bare mention
# ANYWHERE in the command text (`grep -rn graphify .` or a reference left
# over after an unrelated `cd` both tripped it), which is a
# false-trip source, not a security property this hook actually needs -
# the real decision is delegated to graphify-fence.sh below regardless.
# Anchor to command position instead, sharing the SAME wrapper/assignment
# grammar block-destructive-commands.sh uses (sudo / env / cmd
# [/switches] /c / powershell|pwsh [-flags] -c), so a wrapped invocation
# (`env FOO=1 graphify ...`, `sudo graphify ...`) still matches while an
# unrelated mention does not. Residual (accepted): a quoted-payload wrapper (`bash -c "graphify ..."`) is not
# unwrapped HERE - same documented gap, proportionate for a hook
# guarding accidental agent egress rather than an adversary; graphify-fence.sh
# does its own bash -c unwrap for anything that DOES reach it. For the same
# "not a general parser" reason, this
# regex is not quote-aware either - a literal `; graphify ...` inside a
# quoted argument (e.g. `printf '; graphify x'`) can spuriously look like a
# new command-position clause and route to the fence. Accepted: an
# over-invocation of the fence on data that merely CONTAINS graphify-shaped
# text is a false-trip in the OPPOSITE direction from the actual
# problem (over-blocking noise on real graphify text vs. an unnecessary
# fence call on a rare quoted string), and the fence itself still evaluates
# correctly - it just runs slightly more often than the ideal.
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
if ! . "$SCRIPT_DIR/../guardrails/lib.sh" 2>/dev/null; then
    echo "block-graphify-egress: cannot source guardrails/lib.sh — refusing to evaluate" >&2
    exit 2
fi
guard_cmdpos_grammar
# The shared CMDPOS wrapper set (sudo/env/cmd/
# powershell|pwsh) does not include `timeout` -- block-destructive-
# commands.sh never wrapped it either (grep its own source: absent). Unlike
# the accepted bash -c residual above, `timeout 10 graphify ...` is NOT a
# quoted-payload case, and the OLD naive substring match DID catch it -- so
# leaving it out here would be a real regression, not the same accepted gap.
# Same shape for the TRANSPARENT no-argument wrappers
# `command`/`exec`/`builtin`/`nohup`/`time`/`nice` -- graphify-fence.sh's own
# classify_clause already treats these as pass-through, the
# shared CMDPOS never did, and the old substring match caught them too.
# Those six were spliced in as BARE literals below (no
# flag-consuming loop), so a flag-bearing form (`nice -n 5 graphify ...`,
# `time -p graphify ...`, `nohup -- graphify ...`) fell through the wrapper
# alternation at the flag token and never reached EXEPFX -- the same
# regression class `timeout` above was already fixed for. Give each its own
# grammar, matching classify_clause's per-wrapper loop above: nice's -n /
# time's -o and -f / exec's -a take a SEPARATE value, any other flag on
# those three is bare (no value) -- generic optional-value like sudo's would
# swallow the next positional word (`time -p echo graphify` would consume
# `echo` as -p's "value" and still reach graphify). nohup takes only an
# optional `--` end-of-options marker, command/builtin take no-value flags
# only (`-p`/`-v`/`-V` for command; builtin has none).
# Same shape as the `timeout`/`nohup` splices above -- `setsid`
# is a transparent wrapper the shared CMDPOS grammar never had either
# (block-destructive-commands.sh never wrapped it), and the old naive
# substring match DID catch `setsid graphify ...` (it matched "graphify"
# anywhere). setsid takes no separate-value options (same as sudo's flag
# list, just without sudo's optional attached value), so
# `setsid([[:space:]]+-[^[:space:]]+)*` is enough.
# Rebuild CMDPOS LOCALLY with all these alternatives spliced into the same
# wrapper loop, reusing the EXEPFX/ASSIGN pieces guard_cmdpos_grammar
# already set -- kept local to this hook rather than folded into the shared
# function, since widening block-destructive-commands.sh's own grammar is a
# bigger, separately-reviewed change against its own 1000+-case suite, not
# something this ticket's diff should risk.
# The nice/time alternatives below matched --adjustment/
# --output/--format as BARE LITERALS, so a GNU-unambiguous abbreviation
# (`nice --adj 5 graphify ...`) fell through to the generic bare-flag
# alternative (`-[^[:space:]]+`, no value consumed), leaving the flag's
# VALUE token where this regex next expects `graphify` - the whole
# alternation fails to match and this PRE-FILTER routes nothing to the real
# fence: a full, silent bypass of the entire egress guard for that shape
# (confirmed empirically; see scripts/guardrails/test-graphify-fence.sh
# for the classify_clause-side twin of this same fix).
# `--a[a-z-]*` / `--o[a-z-]*` / `--f[a-z-]*` cover every unambiguous
# abbreviation of nice's only value-taking long option (--adjustment, the
# only nice long option starting with 'a') and time's two (--output/
# --format, the only time long options starting with 'o'/'f') - this is a
# PRE-FILTER, so over-matching (e.g. an ambiguous or nonexistent spelling)
# only costs one extra fence call, never a false block; exec/command/nohup
# have no long-option forms in bash's builtins, so those alternatives are
# unchanged.
# Wrapper flag and value words use the shared CMDFLG / CMDVAL
# atoms (guard_cmdpos_grammar), so a quoted value with a space
# (`exec -a 'a b' graphify`) no longer hides graphify from the fence.
CMDPOS='(^|[|;&(`]|[)][[:space:]]*[{])[[:space:]]*(('"$ASSIGN"'|'"$EXEPFX"'(sudo([[:space:]]+'"$CMDFLG"'('"$CMDVAL"')?)*|setsid([[:space:]]+'"$CMDFLG"')*|stdbuf([[:space:]]+'"$CMDFLG"'('"$CMDVAL"')?)*|env([[:space:]]+('"$CMDFLG"'('"$CMDVAL"')?|'"$ASSIGN"'))*|timeout([[:space:]]+('"$CMDFLG"'('"$CMDVAL"')?))*'"$CMDVAL"'|nice([[:space:]]+(-n'"$CMDVAL"'|--a[a-z-]*'"$CMDVAL"'|'"$CMDFLG"'))*|time([[:space:]]+(-[of]'"$CMDVAL"'|--o[a-z-]*'"$CMDVAL"'|--f[a-z-]*'"$CMDVAL"'|'"$CMDFLG"'))*|exec([[:space:]]+(-a'"$CMDVAL"'|'"$CMDFLG"'))*|command([[:space:]]+'"$CMDFLG"')*|nohup([[:space:]]+--)?|builtin|cmd(\.exe)?([[:space:]]+/[[:alnum:]]+(:[[:alnum:]]+)?)*[[:space:]]+/c|(powershell|pwsh)(\.exe)?([[:space:]]+-[^[:space:]]+)*[[:space:]]+-c[[:alnum:]]*))[[:space:]]+)*'"$EXEPFX"
cmd_lc=$(printf '%s' "$cmd" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr '\n\r' ';;')

# The repo's own quiet runner (`scripts/quiet-run.sh <label> --
# <cmd...>`) cannot be expressed as a CMDPOS wrapper prefix above -- the
# command-position token there is `bash` (or a bare/path-qualified script
# invocation), and the runner's own tail is separated by a literal `--`, not
# by adjacency. Rather than contort CMDPOS into parsing that, add it as a
# SECOND, independent condition: route to the fence whenever the command text
# contains a `quiet-run.sh` runner token followed (anywhere later) by a
# command-position-shaped `graphify` token. This is deliberately looser than
# CMDPOS's own precision -- these greps are only a PRE-FILTER deciding
# whether to CALL the fence at all; the fence's classify_clause parses the
# runner's `--` tail exactly and is a documented no-op for anything that
# isn't really a command-position graphify invocation, so an over-inclusive
# route here costs one extra fence call and never over-blocks. Same trade the
# quoted-payload comment above already accepts for a quoted `; graphify ...`
# lookalike.
# No separator class after `.sh` - a QUOTED script path
# (`bash "scripts/quiet-run.sh" lbl -- graphify ...` or the single-quoted
# form) has the closing quote character sitting immediately after `.sh`, not
# whitespace, so a `[[:space:]]` there missed both quoted forms entirely and
# the hook exited 0 without ever asking the fence (which does strip quotes
# and would have denied). Same over-inclusive-is-fine trade as the rest of
# this condition.
QUIETRUN_TAIL='quiet-run\.sh.*[^[:alnum:]_.-]graphify(\.exe)?([^[:alnum:]_.-]|$)'
# This IS the routing condition of an egress fence, so a
# fail-open here is a real vulnerability, not a cosmetic one -- under
# `set -o pipefail` (line 14), `grep -q` exits the instant it matches, the
# producer then takes SIGPIPE writing the rest, and the PIPELINE's status
# becomes the producer's SIGPIPE failure rather than grep's match. On a large
# enough `$cmd` both greps below can report failure this way, `! A && ! B`
# turns true, and the hook exits 0 -- ALLOWING a graphify invocation it just
# positively matched. The pre-existing single-grep form had the same latent
# shape; this ticket's second condition doubles the surface, and the whole
# point of this ticket is closing laundering shapes that get past this hook,
# so fix it here. CAPTURE instead of `-q` (reads all input, no early exit, no
# SIGPIPE) -- not a here-string: `$cmd` is attacker/agent-controlled command
# text with no size cap, and a here-string over ~64 KiB wedges Git Bash
# which would trade this fail-open for a different large-input
# failure on the exact kind of pathological input this bug needs.
# The text with line continuations, quotes and backslashes dropped is read too:
# the shell joins g''raphify, gra\phify and gra\<newline>phify back into one word.
cmd_nq=$(printf '%s' "${cmd//\\$'\n'/}" | LC_ALL=C tr '[:upper:]\n\r' '[:lower:];;' | LC_ALL=C tr -d "'\"\\\\")
cmdpos_hit=$(printf '%s\n%s' "$cmd_lc" "$cmd_nq" | grep -E "${CMDPOS}graphify(\.exe)?([^[:alnum:]_.-]|\$)")
quietrun_hit=$(printf '%s\n%s' "$cmd_lc" "$cmd_nq" | grep -E "$QUIETRUN_TAIL")
route=no
if [ -n "$cmdpos_hit" ] || [ -n "$quietrun_hit" ]; then
    route=yes
fi

# A command that never says graphify cannot reach the fence, so it never pays
# for shfmt (a station without shfmt only loses the commands that name it).
case "$cmd_nq" in
    *graphify*) ;;
    *) exit 0 ;;
esac

# The command-position model (scripts/lib/bash-ast.sh) is the router for a Bash
# command: it routes to the fence a command whose program is graphify (through
# any wrapper it unwraps, a bash -c / eval body, a subshell or a cd), a wrapper
# that runs its arguments (timeout, nice, setsid, sudo, xargs, find -exec,
# cmd / powershell, the quiet runner, a wrapper flag it read as the program)
# with a graphify word, and skips quoted
# data and heredoc bodies. Not for PowerShell, which shfmt cannot read, and not
# when shfmt cannot parse the text: the regex verdict above stands for both.
# Over-routing only costs one fence call, so an unreadable position routes.
if [ "$tool" != PowerShell ]; then
    lib="$SCRIPT_DIR/../lib/bash-ast.sh"
    # shellcheck source=../lib/bash-ast.sh
    if ! { [ -r "$lib" ] && . "$lib"; } 2>/dev/null; then
        echo "block-graphify-egress: cannot load $lib - refusing to evaluate" >&2
        exit 2
    fi
    # swallow-ok: read -d '' on a literal heredoc always returns 1 at EOF
IFS= read -r -d '' GA_JQ <<'GA_JQ_EOF' || true
def lcs: (. // "") | ascii_downcase;
def base: lcs | sub("^.*[/\\\\]"; "") | sub("\\.exe$"; "");
def isg: .t == "lit" and (.v | base) == "graphify";
def interp: ((.prog // "") | base) | test("^(bash|sh|zsh|dash|ksh|rbash|mksh|ash|fish|csh|tcsh|busybox|python[0-9.]*|pypy[0-9]*|perl[0-9.]*|ruby[0-9.]*|node|nodejs|deno|bun|awk|gawk|mawk|nawk|php[0-9.]*|lua[0-9.]*|tclsh[0-9.]*|osascript)$");
def unread: (.opaque != null) or (interp and (.body == null));
def shellish: .prog | IN("cmd", "cmd.exe", "powershell", "pwsh", "powershell.exe", "pwsh.exe");
def split_words:
  [.[] | if .t == "lit" then (.v | split(" ") | map(select(length > 0) | {t: "lit", v: ., raw: .})) else [.] end] | add // [];
def words: if shellish then (.argv | split_words) else .argv end;
def quiet($w): [range(0; $w | length) | select($w[.].t == "lit" and ($w[.].v | lcs | contains("quiet-run")))] | first;
def tail_has($w; $q): $q != null and any($w[$q + 1:][]; isg);
def flagprog: (.prog // "") | startswith("-");
def viaenv: (.via // []) | any(. == "env");
if any(.[];
     ((.prog | base) == "graphify")
     or (words as $w | any($w[1:][]; isg) and ((.opaque != null) or shellish or flagprog))
     or (words as $w | tail_has($w; quiet($w))))
then "route"
elif any(.[]; unread or viaenv) then "legacy"
else "skip" end
GA_JQ_EOF
    ast_rc=0
    # a standalone hook has no runner bound, so cap the model at 10 s plus the 2 s kill grace, inside the 15 s entry timeout
    pos=$(BASH_AST_MAX_S=10 bash_ast_positions "$cmd" 2>/dev/null) || ast_rc=$? # swallow-ok: the rc is read next
    case "$ast_rc" in
        0)
            # A position the model cannot read (a shell reading stdin, an eval or
            # source of an expansion, a runner such as ssh) leaves the verdict
            # "legacy", and so does a jq failure or an empty verdict: the regex
            # route above stands, so the model only ever adds routes.
            # swallow-ok: a jq failure keeps the legacy regex route, never weaker
            if verdict=$(printf '%s' "$pos" | jq -r "$GA_JQ" 2>/dev/null); then
                [ "$verdict" = route ] && route=yes
                [ "$verdict" = skip ] && route=no
            fi
            ;;
        2)
            echo "block-graphify-egress: shfmt not on PATH, so this command that mentions graphify cannot be read; refusing. Install shfmt (a station install goes to a test VM first) or comment the hook." >&2
            exit 2
            ;;
        5)
            echo "block-graphify-egress: the command model timed out, so this command that mentions graphify cannot be read; refusing. Split the command." >&2
            exit 2
            ;;
    esac
fi

[ "$route" = yes ] || exit 0

# Tool-call cwd: the command's cwd (.tool_input.cwd) is where the
# agent will actually run it; this hook process's own $PWD is the project root
# and can differ. Thread it to the fence (GRAPHIFY_TOOL_CWD) so relative and
# bare-word targets resolve against the REAL command cwd, not the hook's - a
# relative path into a protected corpus would otherwise resolve under the
# project root and miss (fail-open). Absent on payloads that carry no cwd.
tool_cwd=$(printf '%s' "$input" | jq -r '.tool_input.cwd // .cwd // empty' 2>/dev/null || true)

FENCE="$SCRIPT_DIR/../guardrails/graphify-fence.sh"
[ -f "$FENCE" ] || exit 0   # fence not installed -> do not block

if [ -n "$tool_cwd" ]; then
    export GRAPHIFY_TOOL_CWD="$tool_cwd"
else
    # No-cwd payload: drop any GRAPHIFY_TOOL_CWD inherited from the launching
    # shell's environment, so the fence falls back to its own $PWD (documented
    # behavior) instead of anchoring to a stale leaked value.
    unset GRAPHIFY_TOOL_CWD
fi
# On a denial, append the working route: a worker worktree has no graph and a cd
# or relative target is fenced, but the wrapper resolves the primary graph.
err_file=$(mktemp "${TMPDIR:-/tmp}/graphify-egress-err.XXXXXX") || exit 2
bash "$FENCE" "$cmd" 2>"$err_file"
rc=$?
cat "$err_file" >&2
rm -f "$err_file"
if [ "$rc" -eq 2 ]; then
    echo "block-graphify-egress: for read-only queries use: (no cd, no relative target)" >&2
    echo "  bash scripts/graphify/worker-graph.sh query \"<question>\"" >&2
    echo "  bash scripts/graphify/worker-graph.sh explain \"<symbol>\"" >&2
    echo "  bash scripts/graphify/worker-graph.sh path \"<A>\" \"<B>\"" >&2
fi
exit "$rc"
