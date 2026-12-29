#!/usr/bin/env bash
# PreToolUse hook: block-unresolved-cr-merge.sh
#
# Blocks `gh pr merge` on FOUR independent gates, run in order:
#   1. CR gate: unresolved CodeRabbit review threads or a
#      CodeRabbit check-run still running on the head SHA (except a proven old
#      zombie backed by success status + zero unresolved threads,;
#      operator rule 2026-07-11: never merge over unresolved CodeRabbit remarks).
#   2. CI-green gate: the PR's head SHA must have green overall
#      CI — no failing/pending check-run, no failing/pending combined status.
#      This repo has NO branch protection, so GitHub will not otherwise block a
#      merge over red/pending CI (operator rule: "ready to merge" requires green).
#   3. Chief-GO gate: for a himmel PR in EVERY session, and for any PR of a
#      chief-spawned worker (HIMMEL_CONSOLE_LEG truthy, exported by headed-arm-worker.sh), the PR's
#      head SHA must have a matching GO file under the handover root's
#      `.locks/go/` (chief-kit/go.sh writes it — "the file IS the GO"). Before
#      this gate existed, a worker merging via `gh pr merge` directly (instead of
#      merge-on-green.sh) never consulted `.locks/go/` at all, so the GO was
#      advisory rather than binding on that path (PR #798). No bypass env var —
#      same as merge-on-green.sh's own chief-GO gate, which this one shares
#      its predicate with (scripts/lib/go-gate.sh) so the two cannot drift.
#      for_himmel, copied from merge-on-green.sh, tells a himmel PR; a
#      non-worker's PR of any other repository skips the gate whole.
#   4. CI trust-path gate: for EVERY session, a PR touching a CI
#      trust path (scripts/ci/ci-trust-paths.txt on the default branch) needs a
#      trust-reviewed chief GO (go.sh --trust-reviewed) and a merge pinned
#      to its head — merge-on-green.sh's rule, asked through the
#      same trust_path_check in scripts/lib/go-gate.sh. Fails closed.
# Gates 3 and 4 anchor at the harness repo: HIMMEL_REPO when this copy runs
# from an adopted repo (HIMMEL_REPO names another checkout), else this copy's
# own repo. So an adopter's hook reads the GO root, the core trust list and the
# origin the harness's go.sh and merge-on-green.sh use.
# Sibling of check-cr-marker-on-pr-create.sh / block-merged-pr-commit.sh.
#
# Exit: 0 allow, 2 block (stderr shown to model). On a real merge a missing
# jq/gh or a failed PR, CI or review-thread read fails CLOSED.
# Bypass: CR_MERGE_GATE_OK=1 and/or CI_MERGE_GATE_OK=1 in the LAUNCHING shell
# (each gates its own check independently). CR_PROFILE=none skips the CR gate.
# The chief-GO and trust-path gates have no bypass (see gates 3 and 4 above).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

gate_anchor() {
    if [ -n "${HIMMEL_REPO:-}" ] && [ -d "$HIMMEL_REPO/scripts/lib" ] \
            && ! _go_in_harness "$SCRIPT_DIR" "$HIMMEL_REPO"; then
        (cd "$HIMMEL_REPO" 2>/dev/null && pwd -P)
    else
        (cd "$SCRIPT_DIR/../.." 2>/dev/null && pwd -P)
    fi
}

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-unresolved-cr-merge.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

IFS= read -r -d '' payload || true

case "$payload" in
    *merge*|*\\*|*\'*|*\$*|*\`*|*\**|*\?*|*\[*) ;;
    *) exit 0 ;;
esac

_deny() { echo "block-unresolved-cr-merge: $1" >&2; exit 2; }

if ! command -v jq >/dev/null 2>&1; then
    shopt -s nocasematch
    _raw=${payload//\\[nrt]/ }
    _raw=${_raw//[\\\"\'\`\$\{\}]/}
    if [[ $_raw =~ (^|[^[:alnum:]_.-])gh([^[:alnum:]_-]|$) ]] && { [[ $_raw =~ merge([^[:alnum:]_]|$) ]] || [[ $_raw == *mergepullrequest* ]]; }; then
        _deny "jq is not on PATH, so this gh merge command cannot be checked — refusing (GATE INTEGRITY: a missing tool must not read as an allow). Install jq, or use scripts/handover/merge-on-green.sh."
    fi
    exit 0
fi

cmd=$(printf '%s' "$payload" | jq -r '.tool_input.command // empty' 2>/dev/null) \
    || _deny "jq could not parse the hook payload of a command naming merge — refusing (GATE INTEGRITY)."
cmd=$(printf '%s' "$cmd" | tr -d '\r')
[ -z "$cmd" ] && exit 0

_norm() {
    printf '%s' "$1" | sed -e ':a' -e '$!N' -e '$!ba' -e 's/\\\n//g' -e 's/\\//g' -e "s/['\"\$\`{}]//g" | tr '\n' "${2:- }"
}
merge_re='(^|[^[:alnum:]_.-])gh[[:space:]]+pr[[:space:]]+merge'
cmd_old=$(printf '%s' "$cmd" | sed -e ':a' -e '$!N' -e '$!ba' -e 's/\\\n//g' -e 's/\\//g' -e "s/['\"\$]//g" | tr '\n' ' ')
fires=0
printf '%s' "$cmd_old" | grep -E "$merge_re" >/dev/null && fires=1
cmd_norm=$(_norm "$cmd")
cmd_sq=$(_norm "$(printf '%s' "$cmd" | sed -e 's/\$[{(][^})]*[})]//g')")
printf '%s' "$cmd_norm" | tr '[:upper:]' '[:lower:]' | grep -q 'mergepullrequest' && fires=1
for _n in "$cmd_norm" "$cmd_sq"; do
    # shellcheck disable=SC2020 # four separators each map to a newline, by design
    printf '%s' "$_n" | tr ';&|(' '\n\n\n\n' | awk '{ g = 0; pr = 0; skip = 0; api = 0; al = 0
        for (i = 1; i <= NF; i++) { w = $i
            if (!g) { if (w == "gh" || w ~ "/gh$") g = 1; continue }
            if (skip) { skip = 0; continue }
            if (w ~ "^-") { if (w == "-R" || w == "--repo") skip = 1; if ((api || al) && w ~ "merge") f = 1; continue }
            if (pr && w ~ "^merge([^A-Za-z0-9]|$|PullRequest)") f = 1
            if (api || al) { if (w ~ "merge") f = 1; continue }
            if (w == "pr") { pr = 1; continue }
            if (pr) { g = 0; pr = 0; continue }
            if (w ~ "^merge([^A-Za-z0-9]|$|PullRequest)") f = 1
            if (w == "api") api = 1; else if (w == "alias") al = 1; else g = 0 } }
        END { exit !f }' && fires=1
done
bb_merge_hit=$(_norm "$cmd" ';' | grep -Eo '(^|[;&|(])[[:space:]]*(([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|env|command|exec|nohup|time|sudo|builtin|setsid|xargs|eval|bash|sh|zsh|-[^[:space:]]+|[0-9]*[<>]+[[:space:]]*[^[:space:];&|]+|[0-9]*>&[0-9]+)[[:space:]]+)*((node[[:space:]]+)?[^[:space:];&|]*bitbucket[^[:space:];&|]*[[:space:]]+(-[^[:space:]]+[[:space:]]+)*pr[[:space:]]+merge|forge_pr_merge([[:space:]]|$))')
if [ -n "$bb_merge_hit" ] && { [ "${CR_MERGE_GATE_OK:-0}" != "1" ] || [ "${CI_MERGE_GATE_OK:-0}" != "1" ]; }; then
    _deny "a direct Bitbucket merge skips the reviewer and CI gates. Run scripts/handover/pr-merge.sh instead (it merges at the vetted head). Bypass: CR_MERGE_GATE_OK=1 and CI_MERGE_GATE_OK=1 in the launching shell."
fi
[ "$fires" = "1" ] || exit 0
cmd_plain=$(printf '%s' "$cmd" | sed -E -e 's/(--match-head-commit[ =])"([0-9a-fA-F]+)"/\1\2/g' -e "s/(--match-head-commit[ =])'([0-9a-fA-F]+)'/\\1\\2/g")
case "$cmd_plain" in
    *[!A-Za-z0-9\ _./:=,-]*) plain=0 ;;
    *) plain=1 ;;
esac
set -f
# shellcheck disable=SC2086
set -- $cmd_plain
set +f
if [ "$plain" != "1" ] || [ "${1-}" != "gh" ]; then
    _deny "gh pr merge must be a single plain command with no quoting (only letters, digits, space and _ . / : = - , are allowed; no chaining, redirects, pipes, substitution, prefixes or quotes) — refusing (GATE INTEGRITY). Use scripts/handover/merge-on-green.sh for a custom subject/body. (For help run: gh help pr merge)"
fi

sel=""; repo=""; match_head=""
[ "$*" = "gh help pr merge" ] && exit 0
shift
seen_pr=0; seen_merge=0
while [ "$#" -gt 0 ] && [ "$seen_merge" = "0" ]; do
    case "$1" in
        --repo=*) repo="${1#--repo=}" ;;
        --repo|-R)
            [ "$#" -ge 2 ] || _deny "gh pr merge: -R/--repo needs a value — refusing (GATE INTEGRITY). Use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
            repo="$2"; shift ;;
        pr) [ "$seen_pr" = "0" ] || _deny "gh pr merge: a second 'pr' word — the command must be exactly gh [-R <v>] pr [-R <v>] merge <args>: refusing (GATE INTEGRITY). Use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
            seen_pr=1 ;;
        merge) [ "$seen_pr" = "1" ] || _deny "gh: 'merge' before 'pr' — the command must be exactly gh [-R <v>] pr [-R <v>] merge <args>: refusing (GATE INTEGRITY). Use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
            seen_merge=1 ;;
        *) _deny "a command naming a merge must be exactly gh [-R <v>] pr [-R <v>] merge <args> (gh api, gh alias, wrappers and other flag placements are refused); got '$1' — refusing (GATE INTEGRITY). Use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)" ;;
    esac
    shift
done
[ "$seen_merge" = "1" ] || _deny "a command naming a merge must be exactly gh [-R <v>] pr [-R <v>] merge <args>; no merge verb found — refusing (GATE INTEGRITY). Use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
while [ "$#" -gt 0 ]; do
    case "$1" in
        --repo=*) repo="${1#--repo=}" ;;
        --repo|-R) if [ "$#" -ge 2 ]; then repo="$2"; shift; fi ;;
        --match-head-commit=*) match_head="${1#--match-head-commit=}" ;;
        --match-head-commit)
            if [ "$#" -ge 2 ]; then match_head="$2"; shift; fi ;;
        -s|--squash|-m|--merge|-r|--rebase|-d|--delete-branch|--disable-auto) ;;
        -*) _deny "gh pr merge accepts only -s -m -r -d --squash --merge --rebase --delete-branch --disable-auto, -R/--repo <v> and --match-head-commit <v>; got '$1' (grouped or attached flags, -b/-t/-F/-A and unknown flags are refused): gh pr merge must be a single plain command — refusing (GATE INTEGRITY). Use scripts/handover/merge-on-green.sh for a custom subject/body. (For help run: gh help pr merge)" ;;
        *)
            if [ -n "$sel" ]; then
                _deny "gh pr merge takes at most one selector; got a second positional '$1': gh pr merge must be a single plain command — refusing (GATE INTEGRITY). Use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
            fi
            sel="$1" ;;
    esac
    shift
done

sel="${sel#\"}"; sel="${sel%\"}"; sel="${sel#\'}"; sel="${sel%\'}"
repo="${repo#\"}"; repo="${repo%\"}"; repo="${repo#\'}"; repo="${repo%\'}"
match_head="${match_head#\"}"; match_head="${match_head%\"}"
match_head="${match_head#\'}"; match_head="${match_head%\'}"

cwd_branch=""
cwd=$(printf '%s' "$payload" | jq -r '.cwd // empty' 2>/dev/null || true)
if [ -n "$cwd" ] && command -v git >/dev/null 2>&1; then
    cwd_branch=$(git -C "$cwd" branch --show-current 2>/dev/null || true)
fi

[ -z "$sel" ] && sel="$cwd_branch"
case "$sel" in
    ''|*[!0-9]*) reanchor=1 ;;
    *) reanchor=0 ;;
esac
[ -z "$sel" ] && _deny "gh pr merge names no PR and the working directory has no branch to read one from — refusing (GATE INTEGRITY: the CR and CI gates cannot be asked). Pass the PR number. (For help run: gh help pr merge)"

_gate4_bounded() {
    local secs=$1 out=$2 pid ticks=0
    shift 2
    "$@" >"$out" 2>"${_gate4_err:-/dev/null}" &
    pid=$!
    while [ "$ticks" -lt $((secs * 5)) ] && kill -0 "$pid" 2>/dev/null; do
        sleep 0.2
        ticks=$((ticks + 1))
    done
    if kill -0 "$pid" 2>/dev/null; then
        _gate4_kill_tree "$pid"
        wait "$pid" 2>/dev/null
        return 124
    fi
    wait "$pid"
}
_gate4_kill_tree() {
    local c
    kill -STOP "$1" 2>/dev/null
    for c in $(pgrep -P "$1" 2>/dev/null); do _gate4_kill_tree "$c"; done
    kill -9 "$1" 2>/dev/null
}
go_tmp=$(mktemp "${TMPDIR:-/tmp}/block-unresolved-cr-merge-view.XXXXXX" 2>/dev/null) || go_tmp=""
gh_t0=$SECONDS
_budget_left() {
    local left=$((45 - (SECONDS - gh_t0)))
    [ "$left" -gt "$1" ] && left=$1
    [ "$left" -lt 0 ] && left=0
    echo "$left"
}
gh_to_flag=$(mktemp "${TMPDIR:-/tmp}/block-unresolved-cr-merge-timeout.XXXXXX" 2>/dev/null) || gh_to_flag=""
trap 'rm -f "$go_tmp" "$gh_to_flag" "${trust_tmp:-}"' EXIT
# shellcheck disable=SC1091
{ [ -r "$SCRIPT_DIR/../lib/gh-read.sh" ] && . "$SCRIPT_DIR/../lib/gh-read.sh"; } 2>/dev/null || true
declare -F gh_read_init >/dev/null 2>&1 && GH_READ_QUIET=1 gh_read_init
# shellcheck disable=SC2329 # invoked through _gate4_bounded "$@"
_gh_bounded_read() {
    unset -f gh
    if declare -F gh_read >/dev/null 2>&1; then gh_read "$@"; else gh "$@"; fi
}
gh() {
    local out errf rc=0 cap _gate4_err
    if [ -n "$gh_to_flag" ] && [ -s "$gh_to_flag" ]; then return 124; fi
    cap=$(_budget_left 10)
    if [ "$cap" -le 0 ]; then
        [ -n "$gh_to_flag" ] && echo 1 >"$gh_to_flag"
        return 124
    fi
    out=$(mktemp "${TMPDIR:-/tmp}/block-unresolved-cr-merge-gh.XXXXXX" 2>/dev/null) || out=""
    errf=$(mktemp "${TMPDIR:-/tmp}/block-unresolved-cr-merge-ghe.XXXXXX" 2>/dev/null) || errf=""
    if [ -z "$out" ] || [ -z "$errf" ]; then
        rm -f "$out" "$errf"
        [ -n "$gh_to_flag" ] && echo 1 >"$gh_to_flag"
        return 124
    fi
    _gate4_err=$errf
    _gate4_bounded "$cap" "$out" _gh_bounded_read "$@" || rc=$?
    if [ "$rc" = "124" ] && [ -n "$gh_to_flag" ]; then echo 1 >"$gh_to_flag"; fi
    cat "$out" 2>/dev/null
    cat "$errf" >&2 2>/dev/null
    rm -f "$out" "$errf"
    return "$rc"
}
_gh_timed_out() { [ -z "$gh_to_flag" ] || [ -s "$gh_to_flag" ]; }
_go_view() {
    go_meta=""
    [ -n "$go_tmp" ] || return 1
    if [ -n "${2:-}" ]; then
        _gate4_bounded "$(_budget_left 10)" "$go_tmp" gh pr view "$1" --repo "$2" --json number,headRefOid,url,reviewDecision,baseRefName || return 1
    else
        _gate4_bounded "$(_budget_left 10)" "$go_tmp" gh pr view "$1" --json number,headRefOid,url,reviewDecision,baseRefName || return 1
    fi
    go_meta=$(cat "$go_tmp" 2>/dev/null) || go_meta=""
}
_nwo_key() {
    local n=${1#https://}
    n=${n#http://}; n=${n%/}; n=${n%.git}
    n=$(printf '%s' "$n" | tr '[:upper:]' '[:lower:]')
    case "$n" in
        github.com/*/*) n=${n#*/} ;;
    esac
    printf '%s' "$n"
}
_own_fork_listed() {
    local want=$1 lib="$SCRIPT_DIR/../lib/load-dotenv.sh" pdir out entry
    case "$want" in */*/*|*[!a-z0-9._/-]*|/*|*/|*/.|*/..) return 1 ;; */*) ;; *) return 1 ;; esac
    # shellcheck source=/dev/null
    { [ -r "$lib" ] && . "$lib"; } 2>/dev/null || return 1
    declare -F _himmel_policy_dir >/dev/null 2>&1 && declare -F _himmel_policy_json >/dev/null 2>&1 || return 1
    pdir=$(_himmel_policy_dir) || return 1
    [ -f "$pdir/config.json" ] || return 1
    out=$(_himmel_policy_json "$pdir/config.json" HIMMEL_MERGE_OWN_FORKS) || return 1
    out=${out#HIMMEL_MERGE_OWN_FORKS=}
    while IFS= read -r entry; do
        entry=$(printf '%s' "$entry" | tr '[:upper:]' '[:lower:]')
        entry=${entry#"${entry%%[![:space:]]*}"}
        entry=${entry%"${entry##*[![:space:]]}"}
        [ -n "$entry" ] && [ "$entry" = "$want" ] && return 0
    done <<EOF
$(printf '%s' "$out" | tr ',' '\n')
EOF
    return 1
}
proj_nwo=$(gh repo view --json url --jq .url 2>/dev/null) || proj_nwo=""
typed_repo=$repo
own_fork=0
eff_nwo=$repo
if [ -z "$eff_nwo" ] && [ -n "$cwd" ]; then
    eff_nwo=$(cd "$cwd" 2>/dev/null && gh repo view --json url --jq .url 2>/dev/null) || eff_nwo=""
    [ -n "$eff_nwo" ] || _deny "cannot resolve this repo's owner/name (the merge's working directory '$cwd') — refusing (GATE INTEGRITY: PR #$sel must be read in the repo it belongs to). Pass -R <owner>/<name>, or use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
fi
if [ -n "$eff_nwo" ]; then
    [ -n "$proj_nwo" ] || _deny "cannot resolve this repo's owner/name to bind PR #$sel — refusing (GATE INTEGRITY). Use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
    if [ "$(_nwo_key "$eff_nwo")" != "$(_nwo_key "$proj_nwo")" ]; then
        if [ "${CR_MERGE_GATE_OK:-}" = "1" ]; then
            [ -n "$repo" ] || repo=$eff_nwo
        elif _own_fork_listed "$(_nwo_key "$eff_nwo")"; then
            own_fork=1
            [ -n "$repo" ] || repo=$eff_nwo
        else
            _deny "this merge targets $eff_nwo, not the project repo ($proj_nwo) — PR #$sel would be read from the wrong repo — refusing (GATE INTEGRITY). Run scripts/handover/merge-on-green.sh from that repo's own checkout, or set CR_MERGE_GATE_OK=1 in the LAUNCHING shell to merge it deliberately. (For help run: gh help pr merge)"
        fi
    fi
fi
_gh_timed_out && _deny "a gh call binding PR #$sel to its repo timed out (10s bound) or could not be bounded — refusing (GATE INTEGRITY). Retry, or use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
_go_view "$sel" "$repo" || go_meta=""
go_num=$(printf '%s' "$go_meta" | jq -r '.number // empty' 2>/dev/null || true)
go_sha=$(printf '%s' "$go_meta" | jq -r '.headRefOid // empty' 2>/dev/null || true)
gate_repo=$repo
if [ -n "$repo" ] && { [ "$own_fork" = "1" ] || (_own_fork_listed "$(_nwo_key "$repo")"); }; then
    named_url=$(printf '%s' "$go_meta" | jq -r '.url // empty') || named_url=""
    case "$named_url" in
        https://*/*/*/pull/*) gate_repo=${named_url%/pull/*} ;;
        *) [ -z "$go_num" ] || _deny "cannot read the address of PR #$sel on the own fork $repo, so its reviews cannot be checked — refusing (GATE INTEGRITY). Retry, or use scripts/handover/merge-fork-pr.sh. (For help run: gh help pr merge)" ;;
    esac
fi
if { [ -z "$go_num" ] || [ -z "$go_sha" ]; } && [ "$own_fork" != "1" ] && [ "$reanchor" = "1" ] && [ -n "$cwd_branch" ] && { [ "$cwd_branch" != "$sel" ] || [ -n "$repo" ]; }; then
    _go_view "$cwd_branch" "" || go_meta=""
    go_num=$(printf '%s' "$go_meta" | jq -r '.number // empty' 2>/dev/null || true)
    go_sha=$(printf '%s' "$go_meta" | jq -r '.headRefOid // empty' 2>/dev/null || true)
fi
if [ -z "$go_num" ] || [ -z "$go_sha" ]; then
    echo "block-unresolved-cr-merge: cannot resolve the PR for '$sel' (gh pr view failed or timed out) — refusing (GATE INTEGRITY: the CR, CI, worker-GO and trust-path gates need the PR number and head). Retry the merge, or use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)" >&2
    exit 2
fi
if [ "$own_fork" = "1" ]; then
    go_review=$(printf '%s' "$go_meta" | jq -r '.reviewDecision // empty') \
        || _deny "cannot read the review decision of PR #$go_num on $repo — refusing (GATE INTEGRITY). Use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
    [ "$go_review" != "CHANGES_REQUESTED" ] \
        || _deny "PR #$go_num on $repo has a review that requests changes — refusing (an own-fork merge needs none outstanding). Resolve it, or use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
fi

# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../lib/review-merge-gate.sh" ] && . "$SCRIPT_DIR/../lib/review-merge-gate.sh"; } 2>/dev/null \
        || ! declare -F cr_merge_gate >/dev/null 2>&1; then
    _deny "cannot load scripts/lib/review-merge-gate.sh — refusing (the CR gate must fail closed, not silently no-op)"
fi

gate_err=$(mktemp -t block-unresolved-cr-merge-gerr.XXXXXX) || _deny "cannot create a temp file to read the CR and CI gates' diagnostics — refusing (GATE INTEGRITY)"
trap 'rm -f "$go_tmp" "$gh_to_flag" "${trust_tmp:-}" "$gate_err"' EXIT
_strict_degrade() {
    local line
    cat "$gate_err" >&2 2>/dev/null
    line=$(grep -E 'degraded \(.*\) - failing open|degraded\((status|threads) (query|parse) failed|cr-reviewer-gate: degraded \((CodeRabbit status query failed|reviewThreads (query|parse) failed)' "$gate_err" | grep -vE 'checkless PR|critics config unreadable|a reviewer read failed' | head -n 1)
    [ -z "$line" ] || _deny "the $1 gate could not read what it needs ($line) — refusing (GATE INTEGRITY: a failed read must not read as an allow). Retry, or use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
}

reason=""
rc=0
reason=$(cr_merge_gate "$sel" "$gate_repo" 2>"$gate_err") || rc=$?
if [ "$rc" = "3" ] && [ "$own_fork" != "1" ] && [ "$reanchor" = "1" ] && [ -n "$cwd_branch" ]; then
    if [ "$cwd_branch" != "$sel" ] || [ -n "$repo" ]; then
        rc=0
        reason=$(cr_merge_gate "$cwd_branch" "" 2>"$gate_err") || rc=$?
    fi
fi
[ "$rc" != "3" ] || _deny "the CR gate could not resolve PR '$sel' (gh pr view failed) — refusing (GATE INTEGRITY). Retry, or use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
_gh_timed_out && _deny "a gh call in the CR gate timed out (10s bound) or could not be bounded — refusing (GATE INTEGRITY: a hung read must not read as an allow). Retry, or use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
_strict_degrade CR
if [ "$rc" = "2" ]; then
    echo "block-unresolved-cr-merge: $reason (For help run: gh help pr merge)" >&2
    exit 2
fi

# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../lib/ci-green-gate.sh" ] && . "$SCRIPT_DIR/../lib/ci-green-gate.sh"; } 2>/dev/null \
        || ! declare -F ci_green_gate >/dev/null 2>&1; then
    _deny "cannot load scripts/lib/ci-green-gate.sh — refusing (the CI gate must fail closed, not silently no-op)"
fi

ci_reason=""
ci_rc=0
ci_reason=$(ci_green_gate "$sel" "$repo" 2>"$gate_err") || ci_rc=$?
if [ "$ci_rc" = "3" ] && [ "$own_fork" != "1" ] && [ "$reanchor" = "1" ] && [ -n "$cwd_branch" ]; then
    if [ "$cwd_branch" != "$sel" ] || [ -n "$repo" ]; then
        ci_rc=0
        ci_reason=$(ci_green_gate "$cwd_branch" "" 2>"$gate_err") || ci_rc=$?
    fi
fi
[ "$ci_rc" != "3" ] || _deny "the CI gate could not resolve PR '$sel' (gh pr view failed) — refusing (GATE INTEGRITY). Retry, or use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
_gh_timed_out && _deny "a gh call in the CI gate timed out (10s bound) or could not be bounded — refusing (GATE INTEGRITY: a hung read must not read as an allow). Retry, or use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
_strict_degrade CI
if [ "$ci_rc" = "2" ]; then
    echo "block-red-ci-merge: $ci_reason" >&2
    exit 2
fi

unset -f agy_lane_role _go_agy_role_at _go_agy_role_ps _go_agy_kind _go_agy_exe _go_agy_env_has _go_agy_home_ok go_gate chief_worker go_mac go_key_file go_resolve_root _go_in_harness 2>/dev/null || true
# shellcheck source=scripts/lib/go-gate.sh
# shellcheck disable=SC1091
if [ ! -r "$SCRIPT_DIR/../lib/go-gate.sh" ]; then
    echo "block-unresolved-cr-merge: cannot load scripts/lib/go-gate.sh — refusing (the Antigravity worker check must fail closed, not silently no-op)" >&2
    exit 2
fi
. "$SCRIPT_DIR/../lib/go-gate.sh" 2>/dev/null || true
declare -F agy_lane_role >/dev/null 2>&1 || agy_lane_role() { printf none; }
is_worker=1
# shellcheck disable=SC2218
if [ -n "${HIMMEL_CONSOLE_LEG:-}" ] || [ "$(agy_lane_role)" = worker ]; then
    unset -f agy_lane_role _go_agy_role_at _go_agy_role_ps _go_agy_kind _go_agy_exe _go_agy_env_has _go_agy_home_ok go_gate chief_worker go_mac go_key_file go_resolve_root _go_in_harness 2>/dev/null || true
    # shellcheck source=scripts/lib/go-gate.sh
    # shellcheck disable=SC1091
    if ! . "$SCRIPT_DIR/../lib/go-gate.sh" 2>/dev/null || ! declare -F chief_worker >/dev/null 2>&1; then
        echo "block-unresolved-cr-merge: cannot load scripts/lib/go-gate.sh — refusing (the chief-worker marker check must fail closed, not silently no-op)" >&2
        exit 2
    fi
    chief_worker || is_worker=0
else
    is_worker=0
fi

go_url=$(printf '%s' "$go_meta" | jq -r '.url // empty' 2>/dev/null || true)

# shellcheck disable=SC1091
# shellcheck source=../lib/timeout-bin.sh
if ! { [ -r "$SCRIPT_DIR/../lib/timeout-bin.sh" ] && . "$SCRIPT_DIR/../lib/timeout-bin.sh"; } 2>/dev/null; then
    _deny "cannot load scripts/lib/timeout-bin.sh — refusing (the bounded gate calls must fail closed, not silently lose their timeout resolver)"
fi
go_nwo="$repo"
if [ -z "$go_nwo" ]; then
    go_nwo=$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null) || go_nwo=""
fi
if [ -z "$go_nwo" ]; then
    echo "block-unresolved-cr-merge: cannot resolve this repo's owner/name for PR #$go_num — refusing (GATE INTEGRITY: the GO mac binds the repo, and the trust-path gate reads its list from it). Pass --repo <owner>/<name>, or run from a checkout gh can resolve." >&2
    exit 2
fi

go_canon=""
case "$go_url" in
    https://*/*/*/pull/*)
        go_canon=${go_url#https://*/}
        go_canon=${go_canon%/pull/*} ;;
esac
case "$go_canon" in
    */*/*|/*|*/|*[!A-Za-z0-9._/-]*) go_canon="" ;;
    */*) ;;
    *) go_canon="" ;;
esac
if [ -z "$go_canon" ]; then
    echo "block-unresolved-cr-merge: cannot read PR #$go_num's owner/name from its url ('$go_url') — refusing (GATE INTEGRITY: the GO mac and the trust-path gate bind the canonical repo)." >&2
    exit 2
fi
go_typed=${go_nwo#https://}
go_typed=${go_typed#http://}
go_typed=${go_typed%/}
go_typed=${go_typed%.git}
case "$go_typed" in */*/*) go_typed=${go_typed#*/} ;; esac
if [ "$(printf '%s' "$go_typed" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$go_canon" | tr '[:upper:]' '[:lower:]')" ]; then
    echo "block-unresolved-cr-merge: '$go_nwo' does not name the repo PR #$go_num resolved on ($go_canon) — refusing (GATE INTEGRITY). Pass --repo $go_canon." >&2
    exit 2
fi
go_nwo=$go_canon

HIMMEL_PUBLIC_ORIGIN_NWO=$(sed -n 's/^HIMMEL_PUBLIC_ORIGIN_NWO="\([^"]*\)"$/\1/p' "$SCRIPT_DIR/../handover/merge-on-green.sh")
if [ -z "$HIMMEL_PUBLIC_ORIGIN_NWO" ]; then
    echo "block-unresolved-cr-merge: cannot read Himmel's own repository name from scripts/handover/merge-on-green.sh — refusing (GATE INTEGRITY)." >&2
    exit 2
fi

for_himmel() {
    local url host path want
    himmel_why=""
    want=$(printf '%s' "$nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')
    if [ "$want" = "$(printf '%s' "$HIMMEL_PUBLIC_ORIGIN_NWO" | LC_ALL=C tr '[:upper:]' '[:lower:]')" ]; then
        himmel_why="the PR belongs to $HIMMEL_PUBLIC_ORIGIN_NWO, which merges only on a GO"
        return 0
    fi
    if [ -e "$pr_repo_root/scripts/handover/chief-kit/go.sh" ]; then
        himmel_why="the himmel clone merges only on a GO"
        return 0
    fi
    [ -e "$himmel_repo/scripts/handover/chief-kit/go.sh" ] || return 1
    url=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git -C "$himmel_repo" config --local --get remote.origin.url) || url=""
    url=${url%/}; url=${url%.git}
    host=""; path=""
    case "$url" in
        https://*/*|http://*/*|ssh://*/*) url=${url#*://}; host=${url%%/*}; path=${url#*/} ;;
        *://*) ;;
        *:*) host=${url%%:*}; path=${url#*:} ;;
    esac
    host=${host##*@}; host=${host%:*}
    case "$(printf '%s' "$host" | LC_ALL=C tr '[:upper:]' '[:lower:]')" in github.com|www.github.com|ssh.github.com) ;; *) path="" ;; esac
    case "$path" in ''|/*|*/|*/*/*|*[!A-Za-z0-9._/-]*) path="" ;; */*) ;; *) path="" ;; esac
    if [ -n "$path" ]; then
        [ "$(printf '%s' "$path" | LC_ALL=C tr '[:upper:]' '[:lower:]')" = "$want" ] || return 1
        himmel_why="the anchor carries the chief's GO script and its origin is $nwo, so this is the himmel clone, which merges only on a GO"
        return 0
    fi
    himmel_why="the anchor's origin is missing or is not a github.com address, so the himmel clone cannot be ruled out. If $nwo is not himmel, no GO can be signed for it: give the anchor its github.com address (git -C $himmel_repo remote set-url origin <address>, or remote add when there is none)"
    return 0
}
himmel_repo=$(gate_anchor) || himmel_repo=""
nwo=$go_canon
pr_dir=""
if [ -z "$typed_repo" ]; then
    pr_dir=${cwd:-.}
elif [ "$(_nwo_key "$typed_repo")" = "$(_nwo_key "$proj_nwo")" ]; then
    pr_dir=.
fi
pr_repo_root=""
if [ -n "$pr_dir" ] && pr_common=$(git -C "$pr_dir" rev-parse --path-format=absolute --git-common-dir); then
    pr_repo_root=$(dirname "$pr_common")
fi

if [ "$is_worker" -eq 1 ] || for_himmel; then
    go_root=""
    # shellcheck source=scripts/lib/handover-path.sh
    # shellcheck disable=SC1091
    if . "$SCRIPT_DIR/../lib/handover-path.sh" 2>/dev/null && declare -F go_resolve_root >/dev/null 2>&1 \
            && declare -F _go_in_harness >/dev/null 2>&1; then
        go_root=$(go_resolve_root "$(gate_anchor)" 2>/dev/null) || go_root=""
    fi
    if ! declare -F go_gate >/dev/null 2>&1 || ! declare -F go_mac >/dev/null 2>&1; then
        echo "block-unresolved-cr-merge: scripts/lib/go-gate.sh sourced but go_gate is not defined (truncated file?) — refusing (the chief-GO gate must fail closed, not silently no-op)" >&2
        exit 2
    fi
    go_reason=""
    go_rc=0
    go_reason=$(go_gate "$go_num" "$go_sha" "$go_root" "$go_nwo") || go_rc=$?
    if [ "$go_rc" -ne 0 ]; then
        if [ -z "$go_reason" ]; then
            go_reason="go_gate for PR #$go_num at $go_sha returned an unexpected exit code ($go_rc) — this is a chief-spawned worker; send READY to your chief and wait for GO"
        fi
        if [ "$is_worker" -eq 0 ]; then
            go_reason="${go_reason/ — this is a chief-spawned worker; send READY to your chief and wait for GO/} PR #$go_num is a himmel change, and it merges only on a GO. Run go.sh --contract yes|no $go_num $go_sha, then merge-on-green.sh $go_num --go <GO file>. Every caller needs a GO here: $himmel_why."
        fi
        echo "block-unresolved-cr-merge: $go_reason" >&2
        exit 2
    fi

    if [ -z "$match_head" ]; then
        echo "block-unresolved-cr-merge: a merge on a chief GO must pin --match-head-commit $go_sha (the head the GO for PR #$go_num was bound to) — none was given" >&2
        exit 2
    fi
    if [ "$match_head" != "$go_sha" ]; then
        echo "block-unresolved-cr-merge: --match-head-commit $match_head does not match the GO-bound head $go_sha for PR #$go_num — refusing" >&2
        exit 2
    fi
fi

gate4_refuse() {
    echo "block-unresolved-cr-merge: $1" >&2
    exit 2
}
unset -f agy_lane_role _go_agy_role_at _go_agy_role_ps _go_agy_kind _go_agy_exe _go_agy_env_has _go_agy_home_ok trust_path_check go_trust_gate go_trust_id_ok go_gate _go_gate_verify chief_worker go_mac go_key_file go_resolve_root _go_in_harness 2>/dev/null || true
# shellcheck source=scripts/lib/go-gate.sh
# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../lib/go-gate.sh" ] && . "$SCRIPT_DIR/../lib/go-gate.sh"; } 2>/dev/null \
        || ! declare -F trust_path_check >/dev/null 2>&1 || ! declare -F go_trust_gate >/dev/null 2>&1 \
        || ! declare -F _go_in_harness >/dev/null 2>&1; then
    gate4_refuse "cannot load trust_path_check and go_trust_gate from scripts/lib/go-gate.sh — refusing (the CI trust-path gate must fail closed, not silently no-op)"
fi
trust_anchor=$(gate_anchor) || trust_anchor=""
[ -n "$trust_anchor" ] || gate4_refuse "cannot resolve the harness anchor for the CI trust-path check of PR #$go_num — refusing"
trust_tmp=$(mktemp "${TMPDIR:-/tmp}/block-unresolved-cr-merge-trust.XXXXXX" 2>/dev/null) \
    || gate4_refuse "cannot create a temp file for the CI trust-path check of PR #$go_num — refusing"
trust_br_rc=0
trust_br_secs=$(_budget_left 10)
[ "$trust_br_secs" -gt 0 ] || gate4_refuse "the hook budget is spent before the default-branch read for PR #$go_num — refusing"
_gate4_bounded "$trust_br_secs" "$trust_tmp" gh repo view "$go_nwo" --json defaultBranchRef --jq '.defaultBranchRef.name // ""' || trust_br_rc=$?
[ "$trust_br_rc" -eq 0 ] \
    || gate4_refuse "gh failed (rc=$trust_br_rc) reading $go_nwo's default branch for the CI trust-path check of PR #$go_num — refusing"
trust_branch=$(cat "$trust_tmp" 2>/dev/null) || trust_branch=""
[ -n "$trust_branch" ] \
    || gate4_refuse "cannot read $go_nwo's default branch for the CI trust-path check of PR #$go_num — refusing"
trust_rc=0
trust_secs=$(_budget_left 30)
[ "$trust_secs" -gt 0 ] || gate4_refuse "the hook budget is spent before the CI trust-path check of PR #$go_num — refusing"
_gate4_bounded "$trust_secs" "$trust_tmp" trust_path_check "$go_nwo" "$go_num" "$go_sha" "$trust_branch" "$trust_anchor" || trust_rc=$?
trust_out=$(cat "$trust_tmp" 2>/dev/null) || trust_out=""
if [ "$trust_rc" -eq 124 ]; then
    gate4_refuse "the CI trust-path check of PR #$go_num timed out — refusing"
fi
if [ "$trust_rc" -ne 0 ]; then
    gate4_refuse "CI trust-path check refused PR #$go_num (${trust_out:-trust_path_check exited $trust_rc with no reason})"
fi
case "$trust_out" in
    none|not-adopted) ;;
    "hit "?*)
        trust_hit=${trust_out#hit }
        trust_root=""
        # shellcheck source=scripts/lib/handover-path.sh
        # shellcheck disable=SC1091
        if . "$SCRIPT_DIR/../lib/handover-path.sh" 2>/dev/null && declare -F go_resolve_root >/dev/null 2>&1; then
            trust_root=$(go_resolve_root "$trust_anchor" 2>/dev/null) || trust_root=""
        fi
        trust_id=$(go_trust_gate "$go_num" "$go_sha" "$trust_root" "$go_nwo") \
            || gate4_refuse "PR #$go_num touches CI trust path $trust_hit and needs a trust-reviewed GO: ${trust_id:-go_trust_gate refused with no reason}"
        if [ "$match_head" != "$go_sha" ]; then
            gate4_refuse "PR #$go_num touches CI trust path $trust_hit — the merge must pin --match-head-commit $go_sha (the head its trust-reviewed GO $trust_id is bound to); got '${match_head:-none}'"
        fi
        ;;
    *) gate4_refuse "CI trust-path check gave an unrecognised answer for PR #$go_num — refusing" ;;
esac
if [ -z "$match_head" ]; then
    _deny "a direct gh pr merge must pin --match-head-commit $go_sha (the head the gates just read for PR #$go_num) — none was given; without it a push after the gates lands unreviewed. Or use scripts/handover/merge-on-green.sh. (For help run: gh help pr merge)"
fi
if [ "$match_head" != "$go_sha" ]; then
    _deny "--match-head-commit $match_head does not equal the head $go_sha the gates read for PR #$go_num — refusing. Pin the full 40-char head. (For help run: gh help pr merge)"
fi

ic_anchor=$(gate_anchor) || ic_anchor=""
ic_base=$(printf '%s' "$go_meta" | jq -r '.baseRefName // empty' 2>/dev/null || true)  # swallow-ok: an empty base reads as unknown in the gate
ic_msg="a himmel main merge goes through scripts/handover/merge-on-green.sh (current-base interaction gate); a raw gh pr merge is refused (For help run: gh help pr merge)"
ic_loaded=0
# shellcheck disable=SC1091
if [ -n "$ic_anchor" ] && { [ -r "$SCRIPT_DIR/../lib/interaction-call.sh" ] && . "$SCRIPT_DIR/../lib/interaction-call.sh"; } 2>/dev/null \
        && declare -F interaction_target_state >/dev/null 2>&1 && declare -F interaction_phase >/dev/null 2>&1; then
    ic_loaded=1
fi
if [ "$ic_loaded" -eq 1 ]; then
    HIMMEL_INTERACTION_ANCHOR="$ic_anchor" interaction_target_state "$go_nwo" "$go_num" "$ic_base"
    if [ "$IC_TARGET" != "no" ]; then
        ic_phase=$(interaction_phase "$ic_anchor/scripts/lib/interaction-gate.sh")
        if [ "$ic_phase" = "shadow" ]; then
            echo "block-unresolved-cr-merge: note: interaction gate is in shadow, so this raw merge of PR #$go_num is allowed; once it enforces, ${ic_msg}" >&2
        else
            _deny "$ic_msg (target=$IC_TARGET phase=$ic_phase)"
        fi
    fi
elif [ -n "$ic_anchor" ] && [ -e "$ic_anchor/scripts/handover/chief-kit/go.sh" ]; then
    ic_url=$(git -C "$ic_anchor" config --local --get remote.origin.url 2>/dev/null || true)  # swallow-ok: an unreadable origin counts as the harness repo and denies
    ic_url=${ic_url%/}; ic_url=${ic_url%.git}
    case "$ic_url" in
        https://github.com/*) ic_onwo=${ic_url#https://github.com/} ;;
        ssh://git@github.com/*) ic_onwo=${ic_url#ssh://git@github.com/} ;;
        git@github.com:*) ic_onwo=${ic_url#git@github.com:} ;;
        *) ic_onwo="" ;;
    esac
    if [ -z "$ic_onwo" ] || [ "$(printf '%s' "$ic_onwo" | tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$go_nwo" | tr '[:upper:]' '[:lower:]')" ]; then
        _deny "$ic_msg (the interaction library cannot be loaded from $SCRIPT_DIR/../lib)"
    fi
fi

exit 0
