#!/usr/bin/env bash
# Claude Code PreToolUse hook (Bash matcher): block `gh pr create` while a CR
# review marker is pending for the current branch.
#
# Pairs with scripts/hooks/check-cr-before-push.sh (which writes the marker on
# pre-push) and the /pr-check slash command (which runs the review and clears
# the marker on clean output).
#
# Input: receives PreToolUse JSON on stdin. Schema:
#   { "tool_name": "Bash", "tool_input": { "command": "...", ... },
#     "cwd": "<session cwd>", ... }
#
# Output / exit semantics (per Claude Code hooks docs):
#   - exit 0  → allow tool use
#   - exit 2  → block tool use; stderr is shown to the model + user
#   - other   → non-blocking error (tool proceeds)
#
# Fail-open policy: if THIS script errors (missing jq, missing git, malformed
# JSON, etc.), exit 0 with a stderr warning. We never block on our own bugs —
# the cost of a false block (broken PR-create workflow) outweighs the cost of a
# missed block (the human or /pr-check still catches it).
#
# Dependency: prefers `jq` for JSON parsing; falls back to a `grep -oP` regex
# extraction if `jq` is unavailable.
set -euo pipefail

warn() { echo "check-cr-marker-on-pr-create: $*" >&2; }

payload=""
IFS= read -r -d '' payload 2>/dev/null || true

case "$payload" in
    *create* | *new*) ;;
    *) exit 0 ;;
esac

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "check-cr-marker-on-pr-create.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
extract_command() {
    local input="$1"
    if command -v jq >/dev/null 2>&1; then
        jq -r '.tool_input.command // ""' <<<"$input" 2>/dev/null
        return
    fi
    echo "$input" | grep -oP '"command"\s*:\s*"(\\.|[^"\\])*"' \
        | head -1 \
        | sed -E 's/^"command"\s*:\s*"(.*)"$/\1/' \
        | sed 's/\\"/"/g'
}

cmd=$(extract_command "$payload" || true)

cmd=${cmd//$'\r'/}

if [ -z "$cmd" ]; then
    exit 0
fi

# shellcheck disable=SC1003,SC2016  # literal \ and $( in case patterns
strip_quoted_spans() {
    local s="$1" out="" span="" q="" c
    local i=0 n=${#1}
    case "$s" in
        *'#'* | *'<<'* | *'$'"'"*) printf '%s' "$s"; return ;;
    esac
    local t="${s//[\"\'\\]/}" re_c='(^| )-[a-zA-Z]*c' re_e='(^|[^[:alnum:]_])eval( |$)'
    t="${t//[[:space:]]/ }"
    if [[ $t =~ $re_c ]] || [[ $t =~ $re_e ]]; then printf '%s' "$s"; return; fi
    while [ "$i" -lt "$n" ]; do
        c="${s:$i:1}"
        if [ -z "$q" ]; then
            case "$c" in
                '\') out="$out${s:$i:2}"; i=$((i + 2)); continue ;;
                "'") q="'"; span="" ;;
                '"') q='"'; span="" ;;
                *) out="$out$c" ;;
            esac
        elif [ "$q" = "'" ]; then
            if [ "$c" = "'" ]; then
                q=""
                case "$span" in
                    *[';&|`$({!']* | *$'\n'*) out="${out}_" ;;
                    *) out="$out$span" ;;
                esac
            else
                span="$span$c"
            fi
        else
            case "$c" in
                '\') span="$span${s:$i:2}"; i=$((i + 2)); continue ;;
                '"')
                    case "$span" in
                        *'$('* | *'`'*) printf '%s' "$s"; return ;;
                    esac
                    case "$span" in
                        *[';&|{!']* | *$'\n'*) out="${out}_" ;;
                        *) out="$out$span" ;;
                    esac
                    q=""
                    ;;
                *) span="$span$c" ;;
            esac
        fi
        i=$((i + 1))
    done
    if [ -n "$q" ]; then printf '%s' "$s"; else printf '%s' "$out"; fi
}

stripped=$(strip_quoted_spans "$cmd")
# shellcheck disable=SC2016,SC2337  # literal $ inside the character class — intentional
if ! echo "$stripped" | grep -qE '(^|[;&|`$({!])[[:space:]]*((if|then|else|elif|while|until|do|time|sudo|nohup|command|exec)[[:space:]]+)?((env|timeout|xargs)[[:space:]]+[^|;&]*)?gh([[:space:]]+-[^[:space:];&|()<>`]+([[:space:]]+[^[:space:];&|()<>`-][^[:space:];&|()<>`]*)?)*[[:space:]]+pr[[:space:]]+(create|new)([^[:alnum:]_-]|$)'; then
    exit 0
fi


if ! command -v git >/dev/null 2>&1; then
    warn "WARNING: git not in PATH; fail-open"
    exit 0
fi

is_work_tree() {
    [ -n "${1:-}" ] || return 1
    [ -d "$1" ] || return 1
    [ "$(git -C "$1" rev-parse --is-inside-work-tree 2>/dev/null || true)" = "true" ]
}

cwd_candidates=""
if command -v jq >/dev/null 2>&1; then
    cwd_candidates=$(jq -r '[.tool_input.cwd, .cwd] | map(select(type == "string" and . != "")) | .[]' <<<"$payload" 2>/dev/null | tr -d '\r' || true)
else
    _cwd_grep() {
        printf '%s' "$1" \
            | grep -o '"cwd"[[:space:]]*:[[:space:]]*"[^"]*"' \
            | sed 's/.*:[[:space:]]*"//; s/"$//; s/\\\\/\\/g' | tr -d '\r' || true
    }
    _ti_cwd=$(_cwd_grep "${payload##*\"tool_input\"}" | head -1)
    cwd_candidates=$(printf '%s\n%s' "$_ti_cwd" "$(_cwd_grep "$payload")")
fi

repo_dir=""
while IFS= read -r _cand; do
    [ -n "$_cand" ] || continue
    if is_work_tree "$_cand"; then repo_dir="$_cand"; break; fi
done <<CWD_CANDIDATES
$cwd_candidates
${CLAUDE_PROJECT_DIR:-}
CWD_CANDIDATES
if [ -z "$repo_dir" ]; then
    warn "WARNING: no git work tree from the payload cwd or CLAUDE_PROJECT_DIR; fail-open"
    exit 0
fi

head_branch=""
head_from_short=0
long_head=""
repo_nwo=""
# Disable pathname expansion before the unquoted split: we want word-splitting
# of $cmd into argv, but NOT glob expansion — a title like `--title "fix *.md"`
# must not expand `*.md` against the cwd and inject spurious tokens.
# shellcheck disable=SC1091
if [ -r "${BASH_SOURCE[0]%/*}/../lib/lane-grants.sh" ] && . "${BASH_SOURCE[0]%/*}/../lib/lane-grants.sh" \
    && _lane_grant_argv_into "$cmd" && [ "${_LANE_ARGV[0]:-} ${_LANE_ARGV[1]:-} ${_LANE_ARGV[2]:-}" = 'gh pr create' ] \
    && _lane_shape_pr "${_LANE_ARGV[@]}"; then
    set -- --head "$_LANE_HEAD"
else
    set -f
    # shellcheck disable=SC2086  # retain legacy handling for other gh forms
    set -- $cmd
    set +f
fi
while [ "$#" -gt 0 ]; do
    case "$1" in
        --head=*) head_branch="${1#--head=}"; head_from_short=0; long_head="$head_branch" ;;
        --head)
            if [ "$#" -ge 2 ]; then head_branch="$2"; head_from_short=0; long_head="$2"; fi
            ;;
        -H*|-[!-]*H*)
            if [ "$1" = "-H" ] && [ "$#" -ge 2 ]; then long_head="$2"; fi
            _short_rest="${1#-}"
            while [ -n "$_short_rest" ]; do
                _short_ch="${_short_rest%"${_short_rest#?}"}"
                _short_rest="${_short_rest#?}"
                case "$_short_ch" in
                    H)
                        _short_rest="${_short_rest#=}"
                        if [ -n "$_short_rest" ]; then
                            head_branch="$_short_rest"
                            head_from_short=1
                        elif [ "$#" -ge 2 ]; then
                            head_branch="$2"
                            head_from_short=1
                        fi
                        break
                        ;;
                    [dfweh]) ;;
                    *) break ;;
                esac
            done
            ;;
        --repo=*) repo_nwo="${1#--repo=}" ;;
        --repo|-R)
            if [ "$#" -ge 2 ]; then repo_nwo="$2"; fi
            ;;
    esac
    shift
done

if [ -n "$repo_nwo" ]; then
    _nwo_lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/nwo.sh"
    if [ -f "$_nwo_lib" ]; then
        # shellcheck disable=SC1090,SC1091  # runtime-resolved path; not followable statically
        . "$_nwo_lib"
        want_nwo=""; have_nwo=""; origin_url_nwo=""
        _cmg_canon_nwo "$repo_nwo" && want_nwo="$_CMG_CANON"
        if _origin_probe=$(cd "$repo_dir" && _cmg_local_nwo 2>/dev/null); then
            origin_url_nwo="$_origin_probe"
        fi
        _cmg_canon_nwo "$origin_url_nwo" && have_nwo="$_CMG_CANON"
        if [ -z "$want_nwo" ] || [ -z "$have_nwo" ] || ! _cmg_nwo_eq "$want_nwo" "$have_nwo"; then
            warn "advisory: --repo ${repo_nwo} targets a different repo than the resolved origin (${have_nwo:-<none>}); the marker checked below is THIS repo's, keyed by branch"
        fi
    fi
fi

resolved_from_head=0
if [ -n "$head_branch" ]; then
    branch="${head_branch##*:}"
    resolved_from_head=1
else
    branch=$(git -C "$repo_dir" branch --show-current 2>/dev/null || true)
fi
if [ -z "$branch" ] && [ "$head_from_short" != "1" ]; then
    warn "WARNING: no branch resolved (no --head, detached HEAD?); fail-open"
    exit 0
fi

if [[ "$branch" =~ ^claude/backup-[0-9]+-[A-Za-z0-9._+-]+$ ]]; then
    echo "${branch} is a worktree backup ref, never a PR head — it carries no review. Open the PR from the real feature branch." >&2
    exit 2
fi

git_dir=$(git -C "$repo_dir" rev-parse --git-common-dir 2>/dev/null || true)
if [ -z "$git_dir" ]; then
    warn "WARNING: could not resolve .git dir; fail-open"
    exit 0
fi
case "$git_dir" in
    /*|[A-Za-z]:[/\\]*) ;;
    *) git_dir="${repo_dir}/${git_dir}" ;;
esac

marker="${git_dir}/cr-pending/${branch}"

if [ ! -f "$marker" ] && [ "$head_from_short" = "1" ]; then
    if [ -n "$long_head" ]; then
        branch="${long_head##*:}"
    else
        branch=$(git -C "$repo_dir" branch --show-current 2>/dev/null || true) # swallow-ok: empty branch falls through to allow, same as the no-head path
        resolved_from_head=0
    fi
    marker="${git_dir}/cr-pending/${branch}"
fi

if [ -z "$branch" ] || [ ! -f "$marker" ]; then
    case "$head_branch" in
        *:*)
            # shellcheck disable=SC1091
            . "${BASH_SOURCE[0]%/*}/../lib/nwo.sh" || exit 0
            origin_nwo=$(cd "$repo_dir" && _cmg_local_nwo) || exit 0
            owner=${origin_nwo#*/}
            _cmg_nwo_eq "${head_branch%%:*}" "${owner%%/*}" || exit 0
            head_branch=${head_branch#*:} ;;
    esac
    lib="${BASH_SOURCE[0]%/*}/../lib/pr-head-reviewed.sh"
    # shellcheck disable=SC1090,SC1091
    if ! { [ -r "$lib" ] && . "$lib"; }; then warn "cannot load certificate check"; exit 0; fi
    active_rc=0
    pr_prepublish_active "$repo_dir" >/dev/null || active_rc=$?
    if [ "$active_rc" = 0 ] || { [ "$active_rc" = 2 ] && pr_default_has_prepublish "$repo_dir"; }; then
        if [ "${SKIP_CR:-0}" = 1 ]; then warn "WARNING: SKIP_CR=1 in session"; exit 0; fi
        [ -z "$head_branch" ] || branch=$head_branch
        if [ "$active_rc" != 0 ] || ! tip=$(git -C "$repo_dir" rev-parse --verify --quiet "refs/heads/$branch") || ! pr_origin_at_reviewed_head "$repo_dir" "$branch" "$tip" ||
            ! pr_head_certified "$repo_dir" "$branch" "$tip" --record-only; then
            warn "Open the PR from the worktree where '$branch' is checked out. Certify the branch if needed."
            # shellcheck disable=SC2016
            warn 'run: bash "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh" check --title-file <title> --body-file <body>, then push (session bypass SKIP_CR=1)'
            exit 2
        fi
    fi
    exit 0
fi

if [ "$resolved_from_head" = "1" ]; then
    echo "Automated review pending for ${branch}. Run /pr-check (or /pr-review-toolkit:review-pr) first. After review passes, marker auto-clears." >&2
    exit 2
fi

current_head=$(git -C "$repo_dir" rev-parse HEAD 2>/dev/null || true)
if [ -z "$current_head" ]; then
    echo "Automated review pending for ${branch} — cannot read HEAD — refusing to create a PR with a pending review-owed marker; run \`git rev-parse HEAD\` in the worktree." >&2
    exit 2
fi

marker_sha=$(awk -F' [|] ' '{print $2; exit}' "$marker" 2>/dev/null || true)
short_head=$(git -C "$repo_dir" rev-parse --short HEAD 2>/dev/null || echo "$current_head")

if [ "$marker_sha" = "$current_head" ]; then
    echo "Automated review pending for ${branch} (HEAD=${short_head}). Run /pr-check (or /pr-review-toolkit:review-pr) first. After review passes, marker auto-clears." >&2
    exit 2
fi

echo "Automated review pending for ${branch} (HEAD=${short_head}) — stale marker — re-review needed. Run /pr-check (or /pr-review-toolkit:review-pr) first. After review passes, marker auto-clears." >&2
exit 2
