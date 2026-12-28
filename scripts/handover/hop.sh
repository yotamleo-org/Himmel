#!/usr/bin/env bash
# hop.sh — hand a session over to a fresh one.
#
# Writes a context-hop snapshot and prints the command that starts the next
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/load-dotenv.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/load-dotenv.sh"
# shellcheck source=../lib/user-slug.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/user-slug.sh"
# shellcheck source=../lib/handover-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/handover-path.sh"

load_dotenv --root "$(_load_dotenv_primary_for "$SCRIPT_DIR/../..")" HANDOVER_DIR USER_SLUG

MESSAGE=""
DRY_RUN=0
HANDOVER_ROOT=""
HOP_DOC=""
NAMED_HANDOVER=""
HANDOVER_GIVEN=0

if ! ORIGIN_REPO=$(git rev-parse --show-toplevel 2>/dev/null); then
    ORIGIN_REPO="$(pwd)"
fi

usage() {
    cat <<'EOF'
Usage: hop.sh [--message <text>] [--print] [--dry-run]
              [--handover-root <dir>] [--doc <handover doc>] [--handover <file>]

Writes a context-hop snapshot under the resolved handover root
(<HANDOVER_DIR or repo/handovers>/<USER_SLUG>/context-hop-<ts>.md) and prints
the command that loads it in a fresh session. Nothing is scheduled.
--print is accepted and is the only mode.

--handover <file> skips the snapshot and names that existing handover in the
command (not combinable with --message).

--doc <file> names the hopping session's own handover doc; the hopped-to
session's plugin profile is derived from it (scripts/lanes/role-profile.sh).
Default: $HIMMEL_CONSOLE_DOC when it is a file. HOP_PROFILE, when set, wins.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --message)         MESSAGE="${2:-}"; shift 2 ;;
        --message=*)       MESSAGE="${1#--message=}"; shift ;;
        --print)           shift ;;
        --dry-run)         DRY_RUN=1; shift ;;
        --handover-root)   HANDOVER_ROOT="${2:-}"; shift 2 ;;
        --handover-root=*) HANDOVER_ROOT="${1#--handover-root=}"; shift ;;
        --handover)        NAMED_HANDOVER="${2:-}"; HANDOVER_GIVEN=1; shift; [ $# -gt 0 ] && shift ;;
        --handover=*)      NAMED_HANDOVER="${1#--handover=}"; HANDOVER_GIVEN=1; shift ;;
        --doc)             HOP_DOC="${2:-}"; shift 2 ;;
        --doc=*)           HOP_DOC="${1#--doc=}"; shift ;;
        -h|--help)         usage; exit 0 ;;
        *)                 echo "ERR hop: unknown arg: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if [ "$HANDOVER_GIVEN" -eq 1 ]; then
    if [ ! -f "$NAMED_HANDOVER" ]; then
        echo "ERR hop: --handover is not a file: $NAMED_HANDOVER" >&2
        exit 1
    fi
    if [ -n "$MESSAGE" ]; then
        echo "ERR hop: --handover and --message are mutually exclusive (no snapshot carries the text)" >&2
        exit 1
    fi
fi

if [ -z "$HANDOVER_ROOT" ]; then
    if ! _hop_root=$(handover_root); then
        echo "ERR hop: cannot resolve handover root." >&2
        echo "    Set HANDOVER_DIR (in .env or the launching shell) or pass" >&2
        echo "    --handover-root <existing-dir>." >&2
        exit 2
    fi
    if ! _hop_slug=$(user_slug); then
        echo "ERR hop: cannot resolve USER_SLUG (set it in .env or the" >&2
        echo "    launching shell), or pass --handover-root <existing-dir>." >&2
        exit 2
    fi
    HANDOVER_ROOT="$_hop_root/$_hop_slug"
fi
if [ ! -d "$HANDOVER_ROOT" ]; then
    echo "ERR hop: handover root does not exist: $HANDOVER_ROOT" >&2
    echo "    Set HANDOVER_DIR or pass --handover-root <existing-dir>." >&2
    exit 2
fi

if ! command -v claude >/dev/null 2>&1; then
    echo "ERR hop: 'claude' not on PATH" >&2
    exit 2
fi

[ -z "$HOP_DOC" ] && [ -f "${HIMMEL_CONSOLE_DOC:-}" ] && HOP_DOC="$HIMMEL_CONSOLE_DOC"
if [ -n "$HOP_DOC" ] && [ ! -f "$HOP_DOC" ]; then
    echo "ERR hop: --doc is not a file: $HOP_DOC" >&2
    exit 1
fi
if [ -n "${HOP_PROFILE:-}" ]; then hop_profile="$HOP_PROFILE"
elif [ -n "$HOP_DOC" ]; then
    hop_profile=$(bash "$SCRIPT_DIR/../lanes/role-profile.sh" "$HOP_DOC" 2>/dev/null) || hop_profile=""
    [ -n "$hop_profile" ] || { echo "ERR hop: could not derive a profile from $HOP_DOC" >&2; exit 2; }
elif [ -n "${HIMMEL_CONSOLE_DOC:-}" ]; then hop_profile=chief
elif [ -n "${HIMMEL_CONSOLE_LEG:-}" ]; then hop_profile=worker-impl
else hop_profile=user; fi
hop_settings=$(bash "$(dirname "${BASH_SOURCE[0]}")/../lanes/profile-settings.sh" "$hop_profile") || {
    echo "ERR hop: plugin profile '$hop_profile' did not resolve; refusing to hop into the full plugin set" >&2
    exit 2
}

TS=$(date -u +%Y%m%dT%H%M%SZ)
SNAPSHOT="$HANDOVER_ROOT/context-hop-$TS.md"
RESUME_PROMPT="load $SNAPSHOT context-hop mode"
if [ -n "$NAMED_HANDOVER" ]; then
    SNAPSHOT="$NAMED_HANDOVER"
    RESUME_PROMPT="load $NAMED_HANDOVER"
fi

write_snapshot() {
    local target="$1"
    {
        printf -- '---\n'
        printf -- 'session_kind: context-hop snapshot\n'
        printf -- 'created_at: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf -- 'created_from_cwd: %s\n' "$(pwd)"
        printf -- '---\n\n'
        printf -- '# Context-hop snapshot\n\n'
        printf -- 'The previous session hopped here because its context window\n'
        printf -- 'was approaching the soft budget. Pick up from the message\n'
        printf -- 'below + the live state in this repo.\n\n'
        printf -- '## Operator message (passed via --message)\n\n'
        if [ -n "$MESSAGE" ]; then
            printf -- '%s\n\n' "$MESSAGE"
        else
            printf -- '_(none — operator did not pass --message; ask them what to pick up)_\n\n'
        fi
        printf -- '## Origin\n\n'
        printf -- '- Hopped from: %s\n' "$(pwd)"
        printf -- '- Origin repo: %s\n' "$ORIGIN_REPO"
        printf -- '- Git state: %s\n' "$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo not-a-git-repo) @ $(git rev-parse --short HEAD 2>/dev/null || echo no-head)"
        # shellcheck disable=SC2016  # backticks here are inline markdown, not shell substitution
        printf -- '- Open PRs: query via `gh pr list --author @me`\n'
        # shellcheck disable=SC2016
        printf -- '- See `%s/next-session-resume.md` for the persistent next-session plan.\n\n' "$HANDOVER_ROOT"
        printf -- '## Cold-start prompt for the hopped session\n\n'
        printf -- '```\n'
        printf -- 'Cold-start context-hop. Read this snapshot top-to-bottom.\n'
        printf -- 'Pick up from the operator message above. Your cwd is the\n'
        printf -- 'origin repo recorded in the Origin section. Active state\n'
        printf -- 'of the origin session is in\n'
        printf -- '%s/next-session-resume.md.\n' "$HANDOVER_ROOT"
        printf -- '```\n'
    } > "$target"
}

if [ "$DRY_RUN" -eq 1 ]; then
    if [ -z "$NAMED_HANDOVER" ]; then
        echo "DRY hop: would write snapshot to $SNAPSHOT"
        echo "DRY hop: snapshot body:"
        write_snapshot /dev/stdout | sed 's/^/    /'
    fi
    echo "DRY hop: would print operator command:"
    # launch-guard-ok: printed hint, not an exec
    echo "    claude --settings '$hop_settings' \"$RESUME_PROMPT\""
    exit 0
fi

flush_script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/flush.sh"
if [ -f "$flush_script" ]; then
    echo "hop: running handover-flush sweep before snapshot..."
    bash "$flush_script" 2>&1 | sed 's/^/hop (flush): /' || true
fi

if [ -z "$NAMED_HANDOVER" ]; then
    write_snapshot "$SNAPSHOT"
    echo "hop: wrote snapshot: $SNAPSHOT"
fi

cat <<EOF

================================================================
  CONTEXT-HOP SNAPSHOT WRITTEN
  Snapshot: $SNAPSHOT

  Nothing was scheduled. To pick up, run in $ORIGIN_REPO:

      claude --settings '$hop_settings' "$RESUME_PROMPT"

  PLEASE /exit YOUR CURRENT CLAUDE SESSION BEFORE STARTING THE
  NEW ONE so they don't compete on the same handover state.
================================================================
EOF

exit 0
