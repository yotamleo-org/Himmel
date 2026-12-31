#!/usr/bin/env bash
# launch-record.sh <name> <profile> <lane> <role> [session_id] [model] [route_id] [asked_effort] [--provider <id>] [--head <40-hex>] [--branch <name>] [--pr <n>]
set -u

usage() {
    cat <<'EOF'
launch-record.sh — append one session launch record in headed-arm-worker format.

Appends to ${HIMMELCTL_CACHE_DIR:-$HOME/.claude/himmel}/launch-logs/<name>.log.
Best-effort on write failure (warns on stderr and exits 0 so the launch proceeds);
invalid arguments or T3 judge validation failures exit 2 and write nothing.

Usage:
  launch-record.sh <name> <profile> <lane> <role> [session_id] [model] [route_id] [asked_effort] [--provider <id>] [--head <40-hex>] [--branch <name>] [--pr <n>]
  launch-record.sh -h | --help

Positional arguments:
  name          Session name (alphanumeric plus . _ -; max 200 chars).
  profile       Profile name (lowercase alphanumeric plus -; max 41 chars).
  lane          One of: native, claudex, codex, openrouter, cloud, t3,
                antigravity-t3, codex-t3, claude-t3, cursor-t3, grok-t3, copilot-t3.
  role          Role name (lowercase alphanumeric plus -; max 31 chars).
  session_id    Optional UUID or t3:<threadId> (required as t3:* for T3 judges).
  model         Optional model name (default: default; non-default required for T3 judges).
  route_id      Optional 12-hex route id or "none" (12-hex required for T3 judges).
  asked_effort  Optional 3-10 lowercase letter effort (required for T3 judges).

Options:
  --provider <id>    Provider id (required for T3 judges).
  --head <40-hex>    40-hex commit SHA (required for T3 judges).
  --branch <name>    Branch name (required for T3 judges).
  --pr <n>           Positive PR number.
  -h, --help         Show this help and exit 0.

T3 judge uniqueness:
  When role is "judge" on a T3 lane or t3:* session_id, refuses (exit 2) if any
  required field is missing, if a launch log cannot be read, or if route_id
  already has a T3 judge record.

Environment:
  HIMMELCTL_CACHE_DIR  Cache root for launch-logs/ (default: $HOME/.claude/himmel).

Exit codes:
  0  Record written, --help, or best-effort warning (cache dir unset/unwritable).
  2  Bad or missing argument, invalid value, or T3 judge validation/duplicate refusal.
EOF
}

provider="" head="" branch="" pr=""
pos=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --provider) [ "$#" -ge 2 ] || { echo "launch-record: --provider requires a value" >&2; exit 2; }; provider="$2"; shift 2 ;;
        --head) [ "$#" -ge 2 ] || { echo "launch-record: --head requires a value" >&2; exit 2; }; head="$2"; shift 2 ;;
        --branch) [ "$#" -ge 2 ] || { echo "launch-record: --branch requires a value" >&2; exit 2; }; branch="$2"; shift 2 ;;
        --pr) [ "$#" -ge 2 ] || { echo "launch-record: --pr requires a value" >&2; exit 2; }; pr="$2"; shift 2 ;;
        --*) echo "launch-record: unknown option $1" >&2; exit 2 ;;
        *) pos+=("$1"); shift ;;
    esac
done

if [ "${#pos[@]}" -lt 4 ] || [ "${#pos[@]}" -gt 8 ]; then
    echo "launch-record: usage: launch-record.sh <name> <profile> <lane> <role> [session_id] [model] [route_id] [asked_effort] [--provider <id>] [--head <40-hex>] [--branch <name>] [--pr <n>]" >&2
    exit 2
fi
name="${pos[0]}" profile="${pos[1]}" lane="${pos[2]}" role="${pos[3]}"
sid="${pos[4]:-}" model="${pos[5]:-default}" route_id="${pos[6]:-}" asked_effort="${pos[7]:-}"
case "${BASH_SOURCE[0]}" in */*) _lr_dir="${BASH_SOURCE[0]%/*}" ;; *) _lr_dir=. ;; esac
# shellcheck source=scripts/lib/t3-thread-id.sh
# shellcheck disable=SC1091
. "$_lr_dir/../lib/t3-thread-id.sh" 2>/dev/null || t3_thread_id_ok() { return 1; }

bad=""
[[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,199}$ ]] || bad="name"
[[ "$profile" =~ ^[a-z0-9][a-z0-9-]{0,40}$ ]] || bad="profile"
case "$lane" in native|claudex|codex|openrouter|cloud|t3|antigravity-t3|codex-t3|claude-t3|cursor-t3|grok-t3|copilot-t3) ;; *) bad="lane" ;; esac
[[ "$role" =~ ^[a-z][a-z0-9-]{0,30}$ ]] || bad="role"
if [ -n "$sid" ]; then
    if [[ "$sid" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
        :
    elif [[ "$sid" == t3:* ]] && t3_thread_id_ok "${sid#t3:}"; then
        :
    else
        bad="session_id"
    fi
fi
[[ "$model" =~ ^[A-Za-z0-9][A-Za-z0-9._:/-]{0,100}$ ]] || bad="model"
[[ -z "$route_id" || "$route_id" = none || "$route_id" =~ ^[0-9a-f]{12}$ ]] || bad="route_id"
[[ -z "$asked_effort" || "$asked_effort" =~ ^[a-z]{3,10}$ ]] || bad="asked_effort"
[[ -z "$provider" || "$provider" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || bad="provider"
[[ -z "$head" || "$head" =~ ^[0-9a-f]{40}$ ]] || bad="head"
if [ -n "$branch" ]; then
    case "$branch" in *[!A-Za-z0-9._/-]*|*..*|/*|*/) bad="branch" ;; esac
fi
[[ -z "$pr" || "$pr" =~ ^[1-9][0-9]*$ ]] || bad="pr"
if [ -n "$bad" ]; then
    echo "launch-record: refused, $bad is not a valid value" >&2
    exit 2
fi
is_t3_lane=0
case "$lane" in t3|*-t3) is_t3_lane=1 ;; esac
case "$sid" in t3:*) is_t3_lane=1 ;; esac
if [ "$role" = judge ] && [ "$is_t3_lane" -eq 1 ]; then
    missing=""
    case "$sid" in t3:*) ;; *) missing="session_id(t3:*)" ;; esac
    [ -n "$model" ] && [ "$model" != default ] || missing="${missing:+$missing,}model"
    [[ "$route_id" =~ ^[0-9a-f]{12}$ ]] || missing="${missing:+$missing,}route_id"
    [ -n "$asked_effort" ] || missing="${missing:+$missing,}asked_effort"
    [ -n "$provider" ] || missing="${missing:+$missing,}provider"
    [ -n "$head" ] || missing="${missing:+$missing,}head"
    [ -n "$branch" ] || missing="${missing:+$missing,}branch"
    if [ -n "$missing" ]; then
        echo "launch-record: refused, T3 judge launch requires $missing" >&2
        exit 2
    fi
fi

cache="${HIMMELCTL_CACHE_DIR:-}"
[ -z "$cache" ] && [ -n "${HOME:-}" ] && cache="$HOME/.claude/himmel"
if [ -z "$cache" ]; then
    echo "launch-record: WARN no cache dir, launch record for $name NOT written (this session will read as unknown)" >&2
    exit 0
fi
if [ "$role" = judge ] && [ "$is_t3_lane" -eq 1 ]; then
    taken=" role=judge session=[^ ]* session_id=t3:.* route_id=$route_id( |\$)"
    logs=()
    for log in "$cache"/launch-logs/*.log; do
        [ ! -f "$log" ] || logs+=("$log")
    done
    if [ "${#logs[@]}" -gt 0 ]; then
        hits="$(printf '%s\0' "${logs[@]}" | xargs -0 sh -c "grep -l -E -e \"\$0\" -- \"\$@\"; [ \"\$?\" -eq 1 ]" "$taken" 2>&1)"
        case "$?:$hits" in 0:) logs=() ;; esac
    fi
    for log in ${logs[@]+"${logs[@]}"}; do
        first="$(grep -E "$taken" "$log")"
        found=$?
        [ "$found" -ne 1 ] || continue
        [ "$found" -eq 0 ] || { echo "launch-record: refused, $log cannot be read, so an earlier T3 judge record for route number $route_id cannot be ruled out; nothing written" >&2; exit 2; }
        first="${first%%$'\n'*}"
        first_sid="${first##* session_id=}"
        echo "launch-record: refused, route number $route_id already has a T3 judge record: $log (session_id=${first_sid%% *}). A second record voids both at the signature; nothing written." >&2
        echo "launch-record: to give that judge's GO the number of its pull request: write-verdict.sh <qid> GO <head> --bind --pr <n>. For a real second look: ask the router again with --phase re-judge and record the number it gives." >&2
        exit 2
    done
fi
sid_part=""
[ -z "$sid" ] || sid_part=" session_id=$sid"
route_part=""
[ -z "$route_id" ] || route_part=" route_id=$route_id"
[ -z "$asked_effort" ] || route_part="$route_part asked_effort=$asked_effort"
[ -z "$provider" ] || route_part="$route_part provider=$provider"
[ -z "$head" ] || route_part="$route_part head=$head"
[ -z "$branch" ] || route_part="$route_part branch=$branch"
[ -z "$pr" ] || route_part="$route_part pr=$pr"
if ! ( umask 077 && mkdir -p "$cache/launch-logs" && \
    printf 'headed-arm-worker: profile=%s lane=%s model=%s role=%s session=%s%s launched=%s%s\n' \
        "$profile" "$lane" "$model" "$role" "$name" "$sid_part" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$route_part" \
        >> "$cache/launch-logs/$name.log" ) 2>/dev/null; then
    echo "launch-record: WARN launch record for $name NOT written under $cache/launch-logs (this session will read as unknown)" >&2
fi
exit 0
