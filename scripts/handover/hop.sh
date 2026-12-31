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
HOP_MODEL_ARG=""
MODEL_GIVEN=0
NAMED_HANDOVER=""
HANDOVER_GIVEN=0

if ! ORIGIN_REPO=$(git rev-parse --show-toplevel 2>/dev/null); then
    ORIGIN_REPO="$(pwd)"
fi

usage() {
    cat <<'EOF'
Usage: hop.sh [--message <text>] [--print] [--dry-run]
              [--handover-root <dir>] [--doc <handover doc>] [--handover <file>]
              [--model <model>]

Writes a context-hop snapshot under the resolved handover root
(<HANDOVER_DIR or repo/handovers>/<USER_SLUG>/context-hop-<ts>.md) and prints
the command that loads it in a fresh session. Nothing is scheduled.
--print is accepted and is the only mode.

--handover <file> skips the snapshot and names that existing handover in the
command (not combinable with --message).

--doc <file> names the hopping session's own handover doc; the hopped-to
session's plugin profile is derived from it (scripts/lanes/role-profile.sh).
Default: $HIMMEL_CONSOLE_DOC when it is a file. HOP_PROFILE, when set, wins.

--model <model> names the model for the printed command. When omitted, reads
HOP_MODEL, the session's launch record, transcript, process args, or env.
In a worker session (HIMMEL_CONSOLE_LEG set), refuses if no model can be read.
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
        --model)           HOP_MODEL_ARG="${2:-}"; MODEL_GIVEN=1; shift; [ $# -gt 0 ] && shift ;;
        --model=*)         HOP_MODEL_ARG="${1#--model=}"; MODEL_GIVEN=1; shift ;;
        -h|--help)         usage; exit 0 ;;
        *)                 echo "ERR hop: unknown arg: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if [ "$MODEL_GIVEN" -eq 1 ] && [ -z "$HOP_MODEL_ARG" ]; then
    echo "ERR hop: --model requires a value" >&2
    exit 1
fi

if [ "$HANDOVER_GIVEN" -eq 1 ]; then
    if [ ! -f "$NAMED_HANDOVER" ]; then
        echo "ERR hop: --handover is not a file: $NAMED_HANDOVER" >&2
        exit 1
    fi
    if [ -n "$MESSAGE" ]; then
        echo "ERR hop: --handover and --message are mutually exclusive (no snapshot carries the text)" >&2
        exit 1
    fi
    case "$NAMED_HANDOVER" in
        /*) ;;
        *)
            _nh_dir="$(CDPATH='' cd -P -- "$(dirname -- "$NAMED_HANDOVER")" && pwd -P)"
            NAMED_HANDOVER="${_nh_dir%/}/$(basename -- "$NAMED_HANDOVER")"
            ;;
    esac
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
hop_settings=$(bash "$SCRIPT_DIR/../lanes/profile-settings.sh" "$hop_profile") || {
    echo "ERR hop: plugin profile '$hop_profile' did not resolve; refusing to hop into the full plugin set" >&2
    exit 2
}
hop_mcp=$(bash "$SCRIPT_DIR/../lanes/profile-settings.sh" "$hop_profile" --mcp-config) || {
    echo "ERR hop: plugin profile '$hop_profile' MCP allowlist did not resolve; refusing to hop with every user MCP server" >&2
    exit 2
}

_hop_config_dir() {
    local d="${CLAUDE_CONFIG_DIR:-}"
    if [ -z "$d" ]; then
        printf '%s\n' "${HOME:-}/.claude"
        return 0
    fi
    # shellcheck disable=SC2088
    case "$d" in
        '~') d="${HOME:-}" ;;
        '~/'*) d="${HOME:-}/${d#\~/}" ;;
    esac
    printf '%s\n' "$d"
}

_hop_parse_launch_stream() {
    local sid="${1:-}" fallback="${2:-0}"
    awk -v sid="$sid" -v fb="$fallback" '
        {
            s = " " $0 " "
            lsid = ""
            sp = index(s, " session_id=")
            if (sp > 0) {
                lsid = substr(s, sp + 12)
                sub(/ .*/, "", lsid)
            }
            if (fb == 0 && sid != "" && lsid != sid) next
            mp = index(s, " model=")
            if (mp == 0) next
            m = substr(s, mp + 7)
            sub(/ .*/, "", m)
            l = ""
            lp = index(s, " lane=")
            if (lp > 0) {
                l = substr(s, lp + 6)
                sub(/ .*/, "", l)
            }
            if (m != "") { last_m = m; last_l = l; last_sid = lsid }
        }
        END {
            if (fb == 1 && last_sid != "" && last_sid != sid) exit 0
            if (last_m != "") printf "%s\t%s\n", last_l, last_m
        }
    '
}

_hop_launch_info_from_file() {
    local f="$1" sid="${2:-}" fallback="${3:-0}" info=""
    [ -f "$f" ] && [ -r "$f" ] || return 1
    info=$(_hop_parse_launch_stream "$sid" "$fallback" < "$f")
    [ -n "$info" ] || return 1
    printf '%s\n' "$info"
}

_hop_launch_info_from_dir_sid() {
    local dir="$1" sid="$2" info=""
    [ -d "$dir" ] || return 1
    # shellcheck disable=SC2016
    info=$(find "$dir" -maxdepth 1 -type f -name '*.log' -print0 \
        | xargs -0 sh -c '[ "$#" -eq 0 ] && exit 0; grep -hF -- "$0" "$@" || [ "$?" -eq 1 ]' "session_id=$sid" \
        | _hop_parse_launch_stream "$sid")
    [ -n "$info" ] || return 1
    printf '%s\n' "$info"
}

_hop_model_from_transcript() {
    local tf="${CONTEXT_FILL_TRANSCRIPT:-}" sid="${CLAUDE_CODE_SESSION_ID:-${WORKER_SESSION_ID:-}}" f cdir m=""
    if [ -z "$tf" ] && [ -n "$sid" ]; then
        case "$sid" in */*|*..*) return 1 ;; esac
        cdir="$(_hop_config_dir)"
        for f in "$cdir"/projects/*/"$sid".jsonl; do
            if [ -f "$f" ] && [ -r "$f" ]; then
                tf="$f"
                break
            fi
        done
    fi
    [ -n "$tf" ] && [ -f "$tf" ] && [ -r "$tf" ] || return 1
    if command -v jq >/dev/null 2>&1; then
        m=$(jq -Rr '
            fromjson? | objects
            | select(.type == "assistant" and .isSidechain != true)
            | .message | objects | .model | strings
            | select(length > 0 and (startswith("<") | not))
        ' "$tf" | tail -n 1)
    elif command -v node >/dev/null 2>&1; then
        m=$(node -e '
            const fs = require("fs");
            let last = "";
            for (const line of fs.readFileSync(process.argv[1], "utf8").split("\n")) {
                if (!line) continue;
                try {
                    const r = JSON.parse(line);
                    if (r && r.type === "assistant" && r.isSidechain !== true && r.message && typeof r.message.model === "string" && r.message.model && !r.message.model.startsWith("<")) {
                        last = r.message.model;
                    }
                } catch {}
            }
            if (last) console.log(last);
        ' "$tf")
    fi
    [ -n "$m" ] || return 1
    printf '%s\n' "$m"
}

_hop_model_from_cmdline() {
    local pid="${CLAUDE_PID:-}" cmdline_file tok prev="" m=""
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    cmdline_file="${SESSION_NAME_CMDLINE_FILE:-/proc/$pid/cmdline}"
    [ -r "$cmdline_file" ] || return 1
    while IFS= read -r -d '' tok || [ -n "$tok" ]; do
        if [ "$prev" = "--model" ]; then
            m="$tok"
            prev=""
            continue
        fi
        case "$tok" in
            --model) prev="--model" ;;
            --model=*) m="${tok#--model=}"; prev="" ;;
            *) prev="" ;;
        esac
    done < "$cmdline_file"
    [ -n "$m" ] || return 1
    printf '%s\n' "$m"
}

_hop_is_native_claude_model() {
    case "$1" in
        */*) return 1 ;;
        claude-*|opus|opus\[1m\]|opus-*|sonnet|sonnet\[1m\]|sonnet-*|haiku|haiku\[1m\]|haiku-*|fable|fable\[1m\]|fable-*) return 0 ;;
        *) return 1 ;;
    esac
}

_hop_1m_matches() {
    local cand="$1" base="" tr="$2"
    case "$cand" in *"[1m]") base="${cand%\[1m\]}" ;; *) return 1 ;; esac
    [ "$base" = "$tr" ] && return 0
    case "$base:$tr" in
        opus:claude-opus-*|sonnet:claude-sonnet-*|haiku:claude-haiku-*|fable:claude-fable-*) return 0 ;;
    esac
    return 1
}

hop_model=""
hop_non_native_lane=""
hop_non_native_model=""
_hop_resolve_model() {
    local cache launch_dir sid doc_ref stem lr_info="" lr_lane="" lr_model="" tr_m="" cmd_m="" src_m="" verified_lr=0 fb_file=""
    local -a fb_files=()
    if [ -n "$HOP_MODEL_ARG" ]; then hop_model="$HOP_MODEL_ARG"; return 0; fi

    if [ -n "${WORKER_SESSION_LANE:-}" ] && [ "$WORKER_SESSION_LANE" != native ]; then
        hop_non_native_lane="$WORKER_SESSION_LANE"
        hop_non_native_model="${HIMMEL_SESSION_MODEL:-${ANTHROPIC_MODEL:-}}"
        return 3
    fi
    case "${ANTHROPIC_BASE_URL:-}" in
        ''|https://api.anthropic.com|https://api.anthropic.com/*|http://127.0.0.1:8787) ;;
        *)
            hop_non_native_lane="custom-endpoint"
            hop_non_native_model="${HIMMEL_SESSION_MODEL:-${ANTHROPIC_MODEL:-}}"
            return 3
            ;;
    esac
    if [ -n "${HIMMEL_SESSION_MODEL:-}" ] && ! _hop_is_native_claude_model "$HIMMEL_SESSION_MODEL"; then
        hop_non_native_lane="non-claude-model"
        hop_non_native_model="$HIMMEL_SESSION_MODEL"
        return 3
    fi

    cache="${HIMMELCTL_CACHE_DIR:-}"
    [ -z "$cache" ] && [ -n "${HOME:-}" ] && cache="$HOME/.claude/himmel"
    launch_dir="${cache:+$cache/launch-logs}"
    sid="${CLAUDE_CODE_SESSION_ID:-${WORKER_SESSION_ID:-}}"

    if [ -n "$sid" ]; then
        if [ -n "${HEADED_ARM_LAUNCH_RECORD:-}" ]; then
            lr_info=$(_hop_launch_info_from_file "$HEADED_ARM_LAUNCH_RECORD" "$sid" 0) || lr_info=""
        fi
        if [ -z "$lr_info" ] && [ -n "$launch_dir" ]; then
            lr_info=$(_hop_launch_info_from_dir_sid "$launch_dir" "$sid") || lr_info=""
        fi
    fi

    if [ -n "$lr_info" ]; then
        verified_lr=1
        lr_lane="${lr_info%%$'\t'*}"
        lr_model="${lr_info#*$'\t'}"
        [ "$lr_model" = default ] && lr_model=""
        case "$lr_lane" in
            ''|native|claude-t3|t3) ;;
            *)
                hop_non_native_lane="$lr_lane"
                hop_non_native_model="$lr_model"
                return 3
                ;;
        esac
    fi

    tr_m=$(_hop_model_from_transcript) || tr_m=""
    cmd_m=$(_hop_model_from_cmdline) || cmd_m=""

    if [ -n "$tr_m" ] && ! _hop_is_native_claude_model "$tr_m"; then
        hop_non_native_lane="non-claude-model"
        hop_non_native_model="$tr_m"
        return 3
    fi
    if [ -n "$cmd_m" ] && ! _hop_is_native_claude_model "$cmd_m"; then
        hop_non_native_lane="non-claude-model"
        hop_non_native_model="$cmd_m"
        return 3
    fi
    if [ -n "$lr_model" ] && ! _hop_is_native_claude_model "$lr_model"; then
        hop_non_native_lane="non-claude-model"
        hop_non_native_model="$lr_model"
        return 3
    fi

    if [ -n "$tr_m" ]; then
        case "$tr_m" in
            *"[1m]") hop_model="$tr_m" ;;
            *)
                src_m="${cmd_m:-${lr_model:-${HIMMEL_SESSION_MODEL:-${ANTHROPIC_MODEL:-}}}}"
                if [ -n "$src_m" ] && _hop_1m_matches "$src_m" "$tr_m"; then
                    hop_model="${tr_m}[1m]"
                else
                    hop_model="$tr_m"
                fi
                ;;
        esac
    elif [ -n "$lr_model" ]; then
        hop_model="$lr_model"
    elif [ -n "$cmd_m" ]; then
        hop_model="$cmd_m"
    else
        if [ "$verified_lr" -eq 0 ]; then
            [ -n "${HEADED_ARM_LAUNCH_RECORD:-}" ] && fb_files+=("$HEADED_ARM_LAUNCH_RECORD")
            if [ -n "${HIMMEL_BUS_NAME:-}" ] && [ -n "$launch_dir" ]; then
                case "$HIMMEL_BUS_NAME" in */*|*..*) ;; *) fb_files+=("$launch_dir/$HIMMEL_BUS_NAME.log") ;; esac
            fi
            doc_ref="${WORKER_SESSION_DOC:-$HOP_DOC}"
            if [ -n "$doc_ref" ] && [ -n "$launch_dir" ]; then
                stem="$(basename -- "$doc_ref")"
                stem="${stem%.md}"
                stem="${stem%-RESUME}"
                case "$stem" in ''|*/*|*..*) ;; *) fb_files+=("$launch_dir/$stem.log") ;; esac
            fi
            for fb_file in ${fb_files[@]+"${fb_files[@]}"}; do
                if [ "$fb_file" = "${HEADED_ARM_LAUNCH_RECORD:-}" ] && [ -z "$sid" ]; then
                    lr_info=$(_hop_launch_info_from_file "$fb_file" "" 0) || lr_info=""
                else
                    lr_info=$(_hop_launch_info_from_file "$fb_file" "$sid" 1) || lr_info=""
                fi
                [ -n "$lr_info" ] || continue
                lr_lane="${lr_info%%$'\t'*}"
                lr_model="${lr_info#*$'\t'}"
                [ "$lr_model" = default ] && lr_model=""
                if [ "${WORKER_SESSION_LANE:-}" = native ] && [ -n "$lr_lane" ] && [ "$lr_lane" != native ]; then
                    lr_lane=""
                    lr_model=""
                    continue
                fi
                case "$lr_lane" in
                    ''|native|claude-t3|t3) ;;
                    *)
                        hop_non_native_lane="$lr_lane"
                        hop_non_native_model="$lr_model"
                        return 3
                        ;;
                esac
                [ -n "$lr_model" ] && break
            done
        fi
        if [ -n "$lr_model" ]; then
            hop_model="$lr_model"
        elif [ -n "${HIMMEL_SESSION_MODEL:-}" ]; then
            hop_model="$HIMMEL_SESSION_MODEL"
        elif [ -n "${ANTHROPIC_MODEL:-}" ]; then
            hop_model="$ANTHROPIC_MODEL"
        fi
    fi

    if [ -n "$hop_model" ] && ! _hop_is_native_claude_model "$hop_model"; then
        hop_non_native_lane="non-claude-model"
        hop_non_native_model="$hop_model"
        hop_model=""
        return 3
    fi

    if [ -n "${HOP_MODEL:-}" ]; then
        hop_model="$HOP_MODEL"
        if ! _hop_is_native_claude_model "$hop_model"; then
            hop_non_native_lane="non-claude-model"
            hop_non_native_model="$hop_model"
            hop_model=""
            return 3
        fi
        return 0
    fi

    [ -n "$hop_model" ] || return 1
    return 0
}

_hop_model_rc=0
_hop_resolve_model || _hop_model_rc=$?
if [ "$_hop_model_rc" -eq 3 ]; then
    _hop_model_note=""
    [ -z "$hop_non_native_model" ] || _hop_model_note=" (model $hop_non_native_model)"
    echo "ERR hop: session ran on non-native lane '$hop_non_native_lane'$_hop_model_note; a plain native Claude command cannot resume it (pass --model <claude-model> to hop onto native Claude)" >&2
    exit 2
fi
if [ -n "$hop_model" ]; then
    case "$hop_model" in
        -*|*[[:space:]]*)
            echo "ERR hop: invalid model name: $hop_model" >&2
            exit 1
            ;;
    esac
elif [ -n "${HIMMEL_CONSOLE_LEG:-}" ]; then
    echo "ERR hop: cannot determine the running session's model; pass --model <name> or set HOP_MODEL" >&2
    exit 2
fi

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
        printf -- 'The operator hopped here from the previous session. Pick up\n'
        printf -- 'from the message below + the live state in this repo.\n\n'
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

_hop_dq_escape() {
    # shellcheck disable=SC2016
    printf '%s\n' "$1" | sed 's/[\\"$`]/\\&/g'
}

_hop_sq_escape() {
    printf '%s\n' "$1" | sed "s/'/'\\\\''/g"
}

print_operator_command() {
    local extra="" prompt_q="" settings_q=""
    if [ -n "$hop_mcp" ]; then
        extra="$extra --mcp-config $(printf '%q' "$hop_mcp") --strict-mcp-config"
    fi
    if [ -n "$hop_model" ]; then
        extra="$extra --model $(printf '%q' "$hop_model")"
    fi
    settings_q="$(_hop_sq_escape "$hop_settings")"
    prompt_q="$(_hop_dq_escape "$RESUME_PROMPT")"
    # launch-guard-ok: printed hint, not an exec
    printf '%s\n' "$1claude --settings '$settings_q'$extra \"$prompt_q\""
}

if [ "$DRY_RUN" -eq 1 ]; then
    if [ -z "$NAMED_HANDOVER" ]; then
        echo "DRY hop: would write snapshot to $SNAPSHOT"
        echo "DRY hop: snapshot body:"
        write_snapshot /dev/stdout | sed 's/^/    /'
    fi
    echo "DRY hop: would print operator command:"
    print_operator_command "    "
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

echo ""
echo "================================================================"
if [ -z "$NAMED_HANDOVER" ]; then
    echo "  CONTEXT-HOP SNAPSHOT WRITTEN"
    echo "  Snapshot: $SNAPSHOT"
else
    echo "  CONTEXT-HOP READY"
    echo "  Handover: $NAMED_HANDOVER"
fi
cat <<EOF

  Nothing was scheduled. To pick up, run in $ORIGIN_REPO:

EOF
print_operator_command "      "
cat <<EOF

  PLEASE /exit YOUR CURRENT CLAUDE SESSION BEFORE STARTING THE
  NEW ONE so they don't compete on the same handover state.
================================================================
EOF

exit 0
