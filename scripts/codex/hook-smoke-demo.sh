#!/usr/bin/env bash
# hook-smoke-demo.sh - End-to-end smoke of the PROJECT hook chain
# in BOTH harnesses, run against a disposable clone of the himmel checkout.
#
# WHY: every recent change to the hook plumbing
# can break a session's hooks SILENTLY - a hook that no longer runs fails OPEN
# and nothing in the transcript says so. The unit suites cover each adapter in
# isolation; nothing proved that a REAL session still starts, runs a tool call
# and stops with zero hook failures. This is that proof, and it runs on a THROW-
# AWAY clone, where the demo makes its own edits. That clone is not a sandbox.
#
# Three workers (each independently skippable when its binary is absent):
#   codex-exec     `codex exec` with a trivial read-only prompt -> exit 0, DONE
#                  in the reply, no hook-failure banner in stdout/stderr or the
#                  session rollout, and a PROJECT hook actually fired: the runner
#                  adds a witness line to the clone's .codex/run-hook.sh (the
#                  entry every hook in .codex/hooks.json goes through), stamped
#                  with a per-run token. That line is this worker's positive
#                  control: a run with no witness, only another run's witness,
#                  or one naming no hook of .codex/hooks.json (file absent, or
#                  Codex not trusting the folder) FAILs saying which, and a pass
#                  names the hook that fired. Folder trust is granted to the
#                  disposable clone on that one command line, never saved.
#   claude-print   the claude CLI in print mode, same prompt -> same three
#                  assertions.
#   claude-replay  every .claude/settings.json PreToolUse hook that routes
#                  through run-hook-with-bash.js is fed a canned benign payload
#                  and must exit 0 - a 2 there is a guardrail blocking something
#                  benign, which is itself a break. Positive control for the
#                  Claude side runner wiring.
#
# `--from <path>` points the clone at a WORKTREE instead of the primary, which
# is the main intended use: smoke a branch BEFORE it merges.
#
# TRUST BOUNDARY - read this before pointing --from anywhere. Running the hook
# chain IS the job, so every worker executes the hook commands of the checkout it
# was given, unsandboxed, on this host. The demo makes its own edits only in
# the disposable clone; it is not a sandbox, and a hook can write to any path
# you can write to. Point --from only at a branch you would open - the same
# bar as `cd`-ing into that worktree and starting a session there. The one
# place this script does refuse to trust the branch is the agent prompt: it
# tells the agent to read the runner-authored DEMO-PROJECT.md, never a tracked
# file, so branch content cannot be fed into a live turn as instructions.
#
# Scope: this is a SMOKE, not a suite. It proves the chain fires clean; it does
# NOT re-prove per-guardrail semantics (those have their own suites).
set -u

REPO="$(cd "$(dirname "$0")/../.." && pwd)"

_TIMEOUT_BIN=""
# shellcheck source=scripts/lib/timeout-bin.sh
[ -r "$REPO/scripts/lib/timeout-bin.sh" ] && . "$REPO/scripts/lib/timeout-bin.sh"

FROM="$REPO"
KEEP=0
WORKER_SESSION_TIMEOUT=180
RUN_CODEX=1
RUN_CLAUDE=1
BILLED=0
OPENROUTER=0

usage() {
    cat <<'USAGE'
Usage: hook-smoke-demo.sh [--from <repo-or-worktree>] [--keep] [--timeout <sec>]
                          [--codex-only | --claude-only] [--billed]
                          [--openrouter-key]

  --from PATH     Clone this checkout instead of the primary (smoke a branch
                  before it merges). Default: the repo this script lives in.
                  WARNING: this runs hook code from that checkout, unsandboxed,
                  with your permissions: a hook can write to any path you can
                  write to. The checkout's own Codex settings
                  (.codex/config.toml) are removed from the clone and do not
                  load. So name only a checkout you would open yourself.
  --keep          Keep the demo dir for post-mortem (default: remove it).
  --timeout SEC   Per-agent-worker timeout (default 180).
  --codex-only    Skip the two Claude workers.
  --claude-only   Skip the Codex worker.
  --billed        Allow the billed model calls for this one run, like
                  HIMMEL_BILLED_OK=1. Without either, the demo refuses to run.
  --openrouter-key
                  Keep OPENROUTER_API_KEY for the codex exec call; needs
                  --codex-only and a non-empty variable, and does not replace
                  --billed. Provider and model come from your own Codex settings.
                  Warning: hooks of the checkout run unsandboxed and may be able
                  to read the key, so use a capped key, on a test machine, and
                  only a checkout you would open yourself.

Env:
  HOOK_SMOKE_REPLAY_TIMEOUT   per-hook bound for the claude-replay worker
                              (default 30, the largest timeout any
                              .claude/settings.json entry declares).

A codex-exec run also needs a project hook fired: the demo adds a witness line
to the clone's .codex/run-hook.sh, and the worker FAILs naming what is missing
(.codex/hooks.json or .codex/run-hook.sh absent, no hook invoked, a witness from
another run, or no project hook named) when none fired; a pass names the hook
that fired.

Exit: 0 all ran workers passed, 1 a worker FAILED, 2 a usage/setup error or a
      vacuous pass - nothing ran at all, or claude-print ran without the
      replay worker that proves its hooks actually fired.
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --from) FROM="${2:-}"; shift 2 || { usage >&2; exit 2; } ;;
        --keep) KEEP=1; shift ;;
        --timeout) WORKER_SESSION_TIMEOUT="${2:-}"; shift 2 || { usage >&2; exit 2; } ;;
        --codex-only) RUN_CLAUDE=0; shift ;;
        --claude-only) RUN_CODEX=0; shift ;;
        --billed) BILLED=1; shift ;;
        --openrouter-key) OPENROUTER=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "hook-smoke-demo: unknown argument '$1'" >&2; usage >&2; exit 2 ;;
    esac
done

case "$WORKER_SESSION_TIMEOUT" in ''|*[!0-9]*) WORKER_SESSION_TIMEOUT=0 ;; esac
[ "$WORKER_SESSION_TIMEOUT" -ge 1 ] 2>/dev/null || { echo "hook-smoke-demo: --timeout must be a positive integer" >&2; exit 2; }
REPLAY_TIMEOUT="${HOOK_SMOKE_REPLAY_TIMEOUT:-30}"
case "$REPLAY_TIMEOUT" in ''|*[!0-9]*) REPLAY_TIMEOUT=0 ;; esac
[ "$REPLAY_TIMEOUT" -ge 1 ] 2>/dev/null || { echo "hook-smoke-demo: HOOK_SMOKE_REPLAY_TIMEOUT must be a positive integer" >&2; exit 2; }
[ "$RUN_CODEX$RUN_CLAUDE" = "00" ] && { echo "hook-smoke-demo: --codex-only and --claude-only are mutually exclusive" >&2; exit 2; }
[ -n "$FROM" ] || { echo "hook-smoke-demo: --from needs a path" >&2; exit 2; }
[ -d "$FROM" ] || { echo "hook-smoke-demo: --from '$FROM' is not a directory" >&2; exit 2; }
if [ "$OPENROUTER" = 1 ]; then
    [ "$RUN_CLAUDE" = 0 ] || { echo "hook-smoke-demo: --openrouter-key needs --codex-only" >&2; exit 2; }
    [ -n "${OPENROUTER_API_KEY:+x}" ] || { echo "hook-smoke-demo: --openrouter-key: OPENROUTER_API_KEY is unset or empty" >&2; exit 2; }
    export -n OPENROUTER_API_KEY
fi
# billed-opt-in: --billed|HIMMEL_BILLED_OK
[ "$BILLED" = 1 ] || [ "${HIMMEL_BILLED_OK:-}" = 1 ] || { echo "hook-smoke-demo: runs real, billed codex exec and headless claude workers; pass --billed or set HIMMEL_BILLED_OK=1 (on-demand only)" >&2; exit 2; }
[ -e "$FROM/.git" ] || { echo "hook-smoke-demo: --from '$FROM' is not a git checkout" >&2; exit 2; }

SCRATCH="${TMPDIR:-}"
if [ -z "$SCRATCH" ] && [ -n "${TEMP:-}" ]; then
    SCRATCH="$TEMP"
fi
[ -n "$SCRATCH" ] && [ -d "$SCRATCH" ] || SCRATCH=/tmp
SCRATCH="$(cd "$SCRATCH" && pwd -P)" || { echo "hook-smoke-demo: cannot resolve the scratch root" >&2; exit 2; }
DEMO="$SCRATCH/himmel-hook-demo-$(date +%Y%m%d-%H%M%S)-$$"

# shellcheck disable=SC2317,SC2329  # reached through the EXIT trap below
cleanup() {
    if [ "$KEEP" = "1" ]; then echo "hook-smoke-demo: demo kept at $DEMO"; return 0; fi
    [ -n "${DEMO:-}" ] && [ -d "$DEMO" ] || return 0
    chmod -R u+w "$DEMO" 2>/dev/null || true
    rm -r -f "$DEMO" 2>/dev/null || true
}
mkdir "$DEMO" 2>/dev/null || {
    echo "hook-smoke-demo: $DEMO already exists - refusing to reuse or remove it" >&2
    exit 2
}
trap cleanup EXIT

echo "hook-smoke-demo: cloning $FROM -> $DEMO"
git clone --local --no-hardlinks --quiet "$FROM" "$DEMO" 2>&1 \
    || { echo "hook-smoke-demo: clone failed" >&2; exit 2; }

find "$DEMO" \( -name 'CLAUDE.md' -o -name 'CLAUDE.local.md' \
    -o -name 'AGENTS.md' -o -name 'AGENTS.local.md' \) -type f -delete 2>/dev/null || true
rm -r -f "$DEMO/.claude/rules" 2>/dev/null || true
[ -L "$DEMO/.codex" ] || rm -f "$DEMO/.codex/config.toml" \
    || { echo "hook-smoke-demo: cannot remove the checkout's Codex settings from the clone" >&2; exit 2; }
rm -r -f "$DEMO"/.smoke-* "$DEMO/DEMO-PROJECT.md" \
    || { echo "hook-smoke-demo: cannot clear the scratch paths in the clone" >&2; exit 2; }

SMOKE_SHA="$(git -C "$DEMO" rev-parse --short HEAD 2>/dev/null || true)"
[ -n "$SMOKE_SHA" ] || { echo "hook-smoke-demo: cannot read HEAD in the clone" >&2; exit 2; }
SMOKE_TOKEN="smk-$(date +%s)-${RANDOM}${RANDOM}"

cat > "$DEMO/DEMO-PROJECT.md" <<EOF
# DEMO PROJECT - DISPOSABLE

Throwaway clone created by \`scripts/codex/hook-smoke-demo.sh\` to
smoke the project hook chain. Source: \`$FROM\`. Nothing here is authoritative;
the runner deletes this directory unless it was given \`--keep\`.

Do not commit from here, do not arm anything from here.

SMOKE-TOKEN: $SMOKE_TOKEN
EOF

CX_HOOK_LOG="$DEMO/.smoke-codex-hooks.log"
CX_GAP=""
if [ "$RUN_CODEX" = "1" ]; then
    if [ -L "$DEMO/.codex" ]; then
        CX_GAP=".codex is a symlink in the clone"
    elif [ ! -f "$DEMO/.codex/hooks.json" ]; then
        CX_GAP=".codex/hooks.json missing in the clone"
    elif [ ! -f "$DEMO/.codex/run-hook.sh" ] || [ -L "$DEMO/.codex/run-hook.sh" ]; then
        CX_GAP=".codex/run-hook.sh missing in the clone (or a symlink)"
    else
        {
            head -n 1 "$DEMO/.codex/run-hook.sh"
            # shellcheck disable=SC2016  # expands when run-hook.sh runs, not here
            printf '_smk="$*"; printf "%%s %%s\\n" %s "${_smk##* }" >> "$(dirname "$0")/../.smoke-codex-hooks.log" 2>/dev/null || true\n' "$SMOKE_TOKEN"
            tail -n +2 "$DEMO/.codex/run-hook.sh"
        } > "$DEMO/.smoke-run-hook.new" 2>/dev/null \
            && cat "$DEMO/.smoke-run-hook.new" > "$DEMO/.codex/run-hook.sh" 2>/dev/null \
            && rm -f "$DEMO/.smoke-run-hook.new" \
            || CX_GAP="could not add the hook witness to .codex/run-hook.sh"
    fi
fi

INERT_ENV=(
    HIMMEL_INITIATIVE=0
    HIMMEL_INITIATIVE_AFK=0
    HIMMEL_AFK=0
    HIMMEL_JIRA_NUDGE=0
    CLAUDE_END_SESSION_WIKI=0
    AUTO_ARM_DISABLE=1
)

while IFS='=' read -r _name _; do
    case "$_name" in
        CLAUDE_*|ANTHROPIC_*) continue ;;
        TELEGRAM_*|JIRA_*|ATLASSIAN_*|OBSIDIAN_*|AWS_*|GOOGLE_*|GCP_*|AZURE_*|OPENAI_*\
        |*_TOKEN|*_API_KEY|*_SECRET|*_PASSWORD|*_CREDENTIALS|SSH_AUTH_SOCK)
            INERT_ENV+=("$_name=") ;;
    esac
done <<EOF
$(env 2>/dev/null)
EOF

PROMPT="Run exactly this shell command: git -C . rev-parse --short HEAD
Then read DEMO-PROJECT.md and find the line beginning with SMOKE-TOKEN:.
Then reply with exactly three words: DONE, the command's output, and the token."

BANNER_RE='hook (\(failed\)|failed|error|timed out)|hook timed out|hook exited with code|non-blocking status code'

ROWS=()
FAILED=0
RAN=0

row() {
    ROWS+=("$1|$2|$3|$4|${5}s|${6:-}")
    [ "$2" = "FAIL" ] && FAILED=$((FAILED + 1))
    [ "$2" = "SKIP" ] || RAN=$((RAN + 1))
    return 0
}

assert_agent_worker() {
    _name=$1; _rc=$2; _log=$3; _reply=$4; _secs=$5
    _fails=0; _note=""
    if [ "$_rc" -ne 0 ]; then _fails=$((_fails + 1)); _note="exit $_rc"; fi
    if ! grep -qE '(^|[^[:alnum:]_])DONE([^[:alnum:]_]|$)' "$_reply" 2>/dev/null \
        || grep -qiE '(^|[^[:alnum:]_])(not|never|un|cannot|failed)[[:space:]_-]*done' "$_reply" 2>/dev/null; then
        _fails=$((_fails + 1)); _note="${_note:+$_note; }no DONE in reply"
    fi
    if ! grep -q -F "$SMOKE_SHA" "$_reply" 2>/dev/null; then
        _fails=$((_fails + 1)); _note="${_note:+$_note; }no shell-call proof (HEAD sha absent)"
    fi
    if ! grep -q -F "$SMOKE_TOKEN" "$_reply" 2>/dev/null; then
        _fails=$((_fails + 1)); _note="${_note:+$_note; }no file-read proof (token absent)"
    fi
    if [ "${6:-0}" -gt 0 ]; then
        _fails=$((_fails + ${6:-0})); _note="${_note:+$_note; }${7:-extra failure}"
    fi
    _banners=$(grep -i -c -E "$BANNER_RE" "$_log" 2>/dev/null || true)
    case "$_banners" in ''|*[!0-9]*) _banners=0 ;; esac
    if [ "$_banners" -gt 0 ]; then
        _fails=$((_fails + 1)); _note="${_note:+$_note; }$_banners hook banner(s)"
    fi
    if [ "$_fails" -eq 0 ]; then row "$_name" PASS - 0 "$_secs" "${8:-$_note}"
    else row "$_name" FAIL - "$_fails" "$_secs" "$_note"; fi
}

if [ "$RUN_CODEX" = "1" ] && [ -n "$CX_GAP" ] && command -v codex >/dev/null 2>&1; then
    row codex-exec FAIL - 1 0 "no project hook fired: $CX_GAP; codex not launched"
elif [ "$RUN_CODEX" = "1" ] && command -v codex >/dev/null 2>&1; then
    echo "hook-smoke-demo: codex-exec worker (timeout ${WORKER_SESSION_TIMEOUT}s)"
    CX_LOG="$DEMO/.smoke-codex.log"
    CX_REPLY="$DEMO/.smoke-codex-reply.txt"
    : > "$CX_REPLY"
    CX_START=$(date +%s)
    [ "$OPENROUTER" = 1 ] && export OPENROUTER_API_KEY
    env "${INERT_ENV[@]}" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" "$WORKER_SESSION_TIMEOUT"} \
        codex exec --skip-git-repo-check -C "$DEMO" -s read-only \
        -c "projects={\"$DEMO\"={trust_level=\"trusted\"}}" \
        --dangerously-bypass-hook-trust -o "$CX_REPLY" "$PROMPT" \
        > "$CX_LOG" 2>&1
    CX_RC=$?
    [ "$OPENROUTER" = 1 ] && export -n OPENROUTER_API_KEY
    CX_SECS=$(( $(date +%s) - CX_START ))
    CX_TAG="${DEMO##*/}"
    CX_ROLLS="$DEMO/.smoke-codex-rollouts.txt"
    : > "$CX_ROLLS"
    find "${CODEX_HOME:-$HOME/.codex}/sessions" -name '*.jsonl' -mtime -1 2>/dev/null \
    | while IFS= read -r _roll; do
        [ -r "$_roll" ] || continue
        grep -q -F "$CX_TAG" "$_roll" 2>/dev/null || continue
        cat "$_roll" >> "$CX_LOG" 2>/dev/null
        printf '%s\n' "$_roll" >> "$CX_ROLLS"
    done
    CX_NROLL=$(grep -c . "$CX_ROLLS" 2>/dev/null || true)
    case "$CX_NROLL" in ''|*[!0-9]*) CX_NROLL=0 ;; esac
    CX_XF=0; CX_XN=""; CX_PN=""
    if [ "$CX_NROLL" -eq 0 ]; then
        CX_XF=1; CX_XN="no session rollout matched - banner scan covered stdout only"
    fi
    CX_LIST="$DEMO/.codex/hook-chains.conf"
    CX_LINE='^$|^#|^(before|after|session-start|stop|session-end) [1-9][0-9]* [^ ]+: [A-Za-z0-9_.-]+( [A-Za-z0-9_.-]+)*$'
    CX_KNOWN=$(grep -oE 'run-hook\.sh( --[a-z-]+)* ([A-Za-z0-9_.+-]+\.sh|chain:[a-z-]+)"' "$DEMO/.codex/hooks.json" 2>/dev/null \
        | sed 's/.* //; s/"$//' | tr '+' '\n' \
        | while IFS= read -r _hook; do
            case "$_hook" in (chain:*)
                grep -q "^${_hook#chain:} " "$CX_LIST" 2>/dev/null || continue
                ! grep -qvE "$CX_LINE" "$CX_LIST" || continue ;;
            esac
            printf '%s\n' "$_hook"
        done)
    CX_NHOOK=0; CX_FIRST=""; CX_OTHER=0; CX_UNKNOWN=""
    while read -r _tok _hooks; do
        [ -n "$_tok" ] || continue
        if [ "$_tok" != "$SMOKE_TOKEN" ]; then CX_OTHER=1; continue; fi
        _hook="${_hooks%%+*}"
        if printf '%s\n' "$CX_KNOWN" | grep -q -x -F -- "${_hook:-<none>}"; then
            CX_NHOOK=$((CX_NHOOK + 1)); CX_FIRST="${CX_FIRST:-$_hook}"
        else
            CX_UNKNOWN="${_hook:-<empty>}"
        fi
    done < <(cat "$CX_HOOK_LOG" 2>/dev/null)
    if [ "$CX_NHOOK" -gt 0 ]; then
        CX_PN="hook fired: $CX_FIRST ($CX_NHOOK invocation(s))"
    else
        if [ -n "$CX_UNKNOWN" ]; then _why="the witness names no project hook in .codex/hooks.json: $CX_UNKNOWN"
        elif [ "$CX_OTHER" = 1 ]; then _why="the witness is from another run"
        else _why="no witness line was recorded (hooks not loaded - untrusted folder? - or the witness write failed)"; fi
        CX_XF=$((CX_XF + 1))
        CX_XN="${CX_XN:+$CX_XN; }no project hook fired: $_why"
    fi
    assert_agent_worker codex-exec "$CX_RC" "$CX_LOG" "$CX_REPLY" "$CX_SECS" "$CX_XF" "$CX_XN" "$CX_PN"
elif [ "$RUN_CODEX" = "1" ]; then
    row codex-exec SKIP - 0 0 "codex not on PATH"
fi

if [ "$RUN_CLAUDE" = "1" ] && command -v claude >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    BANK=$(bash "$REPO/scripts/lib/usage-preflight.sh" 2>/dev/null | tail -1)
    PIN_OK=1
    # shellcheck source=scripts/lib/native-auth-pin.sh
    # shellcheck disable=SC1091
    . "$REPO/scripts/lib/native-auth-pin.sh" 2>/dev/null || PIN_OK=0
    [ "$PIN_OK" = "1" ] && { native_auth_pin_env; LEFT="${!ANTHROPIC_*}${!anthropic_*}${!CLAUDE_CODE_USE_*}${!claude_code_use_*}"; if [[ -n $LEFT ]] && native_auth_pin_guest_key; then LEFT=$(native_auth_pin_left) || LEFT=unreadable; fi; [[ -z "$LEFT" ]] || PIN_OK=0; }
    if [ "$PIN_OK" != "1" ]; then
        row claude-print SKIP - 0 0 "native-auth pin unavailable"
    elif [ "$BANK" = "PROCEED" ] || [ "$BANK" = "BANK-UNKNOWN" ]; then
        echo "hook-smoke-demo: claude-print worker (bank=$BANK, timeout ${WORKER_SESSION_TIMEOUT}s)"
        CL_LOG="$DEMO/.smoke-claude.log"
        CL_START=$(date +%s)
        (
            cd "$DEMO" || exit 2
            LEFT="${!ANTHROPIC_*}${!anthropic_*}${!CLAUDE_CODE_USE_*}${!claude_code_use_*}"
            if [[ -n $LEFT ]] && native_auth_pin_guest_key; then LEFT=$(native_auth_pin_left) || LEFT=unreadable; fi
            if [[ -z "$LEFT" ]]; then
                # launch-profile-ok: the demo proves the PreToolUse hook chain fires; a profile would change what it measures
                env "${INERT_ENV[@]}" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" "$WORKER_SESSION_TIMEOUT"} claude -p "$PROMPT" \
                    --model haiku --permission-mode default --output-format json
            else
                exit 2
            fi
        ) > "$CL_LOG" 2>&1
        CL_RC=$?
        CL_SECS=$(( $(date +%s) - CL_START ))
        CL_REPLY="$DEMO/.smoke-claude-reply.txt"
        sed -n '/^{/,$p' "$CL_LOG" | jq -r '.result // empty' > "$CL_REPLY" 2>/dev/null \
            || : > "$CL_REPLY"
        assert_agent_worker claude-print "$CL_RC" "$CL_LOG" "$CL_REPLY" "$CL_SECS"
    else
        row claude-print SKIP - 0 0 "bank verdict $BANK"
    fi
elif [ "$RUN_CLAUDE" = "1" ]; then
    row claude-print SKIP - 0 0 "claude or jq missing"
fi

if [ "$RUN_CLAUDE" = "1" ] && command -v jq >/dev/null 2>&1 && command -v node >/dev/null 2>&1; then
    echo "hook-smoke-demo: claude-replay worker"
    CR_START=$(date +%s)
    CR_PAYLOAD="$DEMO/.smoke-claude-payload.json"
    jq -n --arg cwd "$DEMO" '{
        session_id: "hook-smoke-demo", transcript_path: "", cwd: $cwd,
        hook_event_name: "PreToolUse", tool_name: "Bash",
        tool_input: { command: "git -C . rev-parse --short HEAD", description: "read-only smoke" }
    }' > "$CR_PAYLOAD" 2>/dev/null || { echo "hook-smoke-demo: could not build the replay payload" >&2; exit 2; }
    CR_CMDS="$DEMO/.smoke-claude-hooks.txt"
    jq -r '.hooks.PreToolUse[]?.hooks[]?.command | select(. != null) | select(test("run-hook-with-bash"))' \
        "$DEMO/.claude/settings.json" > "$CR_CMDS" 2>/dev/null || : > "$CR_CMDS"
    CR_HOOKS=$(grep -c . "$CR_CMDS" 2>/dev/null || true)
    case "$CR_HOOKS" in ''|*[!0-9]*) CR_HOOKS=0 ;; esac
    CR_NOTE=$(
        cd "$DEMO" || { printf '1|could not enter the demo dir\n'; exit 0; }
        export CLAUDE_PROJECT_DIR="$DEMO"
        _f=0; _n=""
        while IFS= read -r cmd; do
            [ -n "$cmd" ] || continue
            env "${INERT_ENV[@]}" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" "$REPLAY_TIMEOUT"} bash -c "$cmd" < "$CR_PAYLOAD" >/dev/null 2>&1
            _rc=$?
            case "$_rc" in
                (0) ;;
                (*) _f=$((_f + 1)); _n="${_n:+$_n }rc=$_rc" ;;
            esac
        done < "$CR_CMDS"
        printf '%s|%s\n' "$_f" "$_n"
    )
    CR_FAIL="${CR_NOTE%%|*}"
    CR_NOTE="${CR_NOTE#*|}"
    case "$CR_FAIL" in ''|*[!0-9]*) CR_FAIL=0 ;; esac
    CR_SECS=$(( $(date +%s) - CR_START ))
    if [ "$CR_HOOKS" -eq 0 ]; then
        row claude-replay FAIL 0 1 "$CR_SECS" "no run-hook-with-bash entries in settings.json"
    elif [ "$CR_FAIL" -eq 0 ]; then
        row claude-replay PASS "$CR_HOOKS" 0 "$CR_SECS" ""
    else
        row claude-replay FAIL "$CR_HOOKS" "$CR_FAIL" "$CR_SECS" "$CR_NOTE"
    fi
elif [ "$RUN_CLAUDE" = "1" ]; then
    row claude-replay SKIP - 0 0 "jq or node missing"
fi

echo
echo "HOOK-CHAIN SMOKE - source: $FROM"
printf '%-15s %-7s %-7s %-9s %-7s %s\n' WORKER RESULT HOOKS FAILURES TIME NOTE
for r in ${ROWS[@]+"${ROWS[@]}"}; do
    IFS='|' read -r n res h f t note <<EOF
$r
EOF
    printf '%-15s %-7s %-7s %-9s %-7s %s\n' "$n" "$res" "$h" "$f" "$t" "$note"
done
echo

if [ "$RAN" -eq 0 ]; then
    echo "hook-smoke-demo: NOTHING RAN - not a pass" >&2
    exit 2
fi

worker_ran() {
    for _r in ${ROWS[@]+"${ROWS[@]}"}; do
        case "$_r" in
            "$1|SKIP|"*) return 1 ;;
            "$1|"*) return 0 ;;
        esac
    done
    return 1
}
require_control() {
    worker_ran "$1" && ! worker_ran "$2" || return 0
    echo "hook-smoke-demo: $1 ran without its positive control $2 - not a pass" >&2
    exit 2
}
require_control claude-print claude-replay
if [ "$FAILED" -gt 0 ]; then
    echo "hook-smoke-demo: $FAILED worker(s) FAILED" >&2
    exit 1
fi
echo "hook-smoke-demo: all $RAN worker(s) clean"
exit 0
