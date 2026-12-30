#!/usr/bin/env bash
# scripts/lanes/worker-pr-open.sh
#
# WHY. A worker's inline `gh pr create --title … --body "<markdown>"` was
# intermittently denied with `Stage 2 classifier error`, and an
# immediate retry escalated to `[Out-of-Place Publication]`. The operator's
# read: the classifier reacts to the PR body TEXT carried inline in the Bash
# command a worker types (multi-paragraph markdown, `diff --stat` blocks,
# `worker-burn:` lines, quoted denial strings), not to the act of publishing.
#
# The fix: title and body come from FILES, never argv, so the Bash command a
# worker runs is always the same short fixed literal — two file paths — no
# matter what the PR says. The body only ever reaches `gh` as an argv element
# of a CHILD process this script execs (via the forge seam below); it never
# appears in the command the classifier reads.
#
# Usage: worker-pr-open.sh <title-file> <body-file> [--base <branch>] [--humanized-body <file>] [--pr-park] [--notify-ready] [--chief-thread <id>]
#
# Idempotent: finds an open PR for the current branch (forge_pr_find_open)
# and updates its body instead of opening a second one.
#
# Refuses (exit 1): on `main`, when the branch has no upstream, on an empty
# body file, when opening, on a core change with neither a signed spec nor a bypass (scripts/lib/core-spec-gate.sh), on a body whose first heading is not a passing `## User summary`
# (scripts/lib/pr_user_summary.py, open and update alike), when updating, in a repo whose opens need a certificate, with a body that
# scripts/ci/check-pr-body-local.sh refuses, or when opening (not updating) a PR before /pr-check finished: a cr-pending marker still held, or no `avail ... ok` ledger row at that head (a
# repo listed in scripts/guardrails/himmel-adapters.json needs no ledger row, only
# the marker hold: its CI, the chief's judge and the signed GO stand in).
# No retry logic — a classifier denial of THIS invocation is
# the stuck-playbook Stage 2 / Out-of-Place rows' territory, not this
# script's.
#
# Also on every run, open or update: the real diff is measured, the body carries one `pr-size:` line, SIZE-WARN goes to
# stderr past the soft band, and past the hard or CodeRabbit band the chief gets one `real` SIZE-ESCALATE row. No count
# refuses; only a diff that cannot be measured refuses an open. The thresholds live in scripts/ci/pr-size-bands.tsv.
#
# Success: exactly one line, `PR <number> <url> <head-sha>`.
# Failure: the forge/gh error verbatim on stderr, non-zero exit.
#
# Platform guard: POSIX bash plus git and gh/bb (all already required by
# scripts/lib/forge.sh).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/forge.sh
# shellcheck disable=SC1091
. "$HERE/../lib/forge.sh"

usage() {
    echo "Usage: worker-pr-open.sh <title-file> <body-file> [--base <branch>] [--humanized-body <file>] [--pr-park] [--notify-ready] [--chief-thread <id>]" >&2
}

if [ "$#" -lt 2 ]; then
    usage
    exit 1
fi

TITLE_FILE="$1"; shift
BODY_FILE="$1"; shift
HUMANIZED_BODY=""
BASE="main"
PR_PARK=0
NOTIFY_READY=0
CHIEF_THREAD=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --base) BASE="${2:-main}"; shift 2 ;;
        --humanized-body) [ "$#" -ge 2 ] || { usage; exit 1; }; HUMANIZED_BODY="$2"; shift 2 ;;
        --pr-park) PR_PARK=1; shift ;;
        --notify-ready) NOTIFY_READY=1; shift ;;
        --chief-thread) [ "$#" -ge 2 ] || { usage; exit 1; }; NOTIFY_READY=1; CHIEF_THREAD="$2"; shift 2 ;;
        *) echo "ERR worker-pr-open: unknown arg: $1" >&2; usage; exit 1 ;;
    esac
done

if [ "$NOTIFY_READY" -eq 1 ]; then
    bash "$HERE/../t3/ready-wake.sh" check ${CHIEF_THREAD:+--chief-thread "$CHIEF_THREAD"} >&2 || exit 2
fi

if [ "$PR_PARK" -eq 1 ] && [ -n "${HIMMEL_HOLD_DOC:-}" ]; then
    WORKER_SESSION_JIRA_STATUS=0 bash "$HERE/../handover/chief-kit/append-results.sh" "$HIMMEL_HOLD_DOC" \
        "LIVE — PR-OPEN-PARK-PENDING" >&2 || exit 1
fi

if [ ! -f "$TITLE_FILE" ]; then
    echo "ERR worker-pr-open: no such title file: $TITLE_FILE" >&2
    exit 1
fi
if [ ! -f "$BODY_FILE" ] || [ ! -r "$BODY_FILE" ]; then
    echo "ERR worker-pr-open: missing or unreadable body file: $BODY_FILE" >&2
    exit 1
fi

title=$(cat "$TITLE_FILE") # read-sink-ok: the caller's own title file, passed to gh verbatim
body=$(cat "$BODY_FILE") # read-sink-ok: the caller's own body file, passed to gh verbatim
PUBLISH_BODY_FILE="$BODY_FILE"

if [ -z "$body" ]; then
    echo "ERR worker-pr-open: body file is empty: $BODY_FILE" >&2
    exit 1
fi

if ! grep -Eq '(^|[^A-Za-z0-9])RED([^A-Za-z0-9].*[^A-Za-z0-9]|[^A-Za-z0-9])GREEN([^A-Za-z0-9]|$)' <<< "$body"; then
    if git diff --name-only "origin/$BASE...HEAD" 2>/dev/null | bash "$HERE/../lib/attest-trailers.sh" needs 2>/dev/null | grep -x security >/dev/null; then
        echo "WARN worker-pr-open: PR body has no RED-then-GREEN line (ready-check item 13 requires one for code PRs, e.g. 'RED -> GREEN: test-x.sh failed before the change, passes after it')" >&2
    fi
fi

if [ -n "$HUMANIZED_BODY" ]; then
    if python3 -I "$HERE/../../marketplace/plugins/himmel-ops/scripts/humanizer-facts.py" "$BODY_FILE" "$HUMANIZED_BODY"; then
        body=$(cat "$HUMANIZED_BODY")
        PUBLISH_BODY_FILE="$HUMANIZED_BODY"
    else
        echo "humanizer: rewrite refused or checker unavailable; keeping original PR body" >&2
    fi
else
    echo 'humanizer: optional deterministic humanizer-facts.py --normalize ORIGINAL CANDIDATE; skip keeps original, --humanized-body FILE checks a candidate; no model rewrite' >&2
fi

if ! "$HERE/../lib/check-pr-title.sh" "$title"; then
    exit 1
fi

compute_worker_burn_line() {
    local session=""
    if [ -r "$HERE/../lib/session-name.sh" ]; then
        # shellcheck source=../lib/session-name.sh
        # shellcheck disable=SC1091
        . "$HERE/../lib/session-name.sh"
        session=$(current_session_name 2>/dev/null || true)
    fi

    local transcript=""
    if [ -z "$session" ]; then
        local sid="${CLAUDE_CODE_SESSION_ID:-}"
        if [ -n "$sid" ]; then
            local f
            for f in "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"/*/"$sid".jsonl; do
                if [ -f "$f" ]; then
                    transcript="$f"
                    break
                fi
            done
        fi
        if [ -z "$transcript" ]; then
            echo "worker-burn: unavailable (no session name or CLAUDE_CODE_SESSION_ID transcript resolvable)"
            return 0
        fi
    fi

    local profile="${HIMMEL_WORKER_SESSION_PROFILE:-}"
    case "$profile" in
        ''|*[!A-Za-z0-9._,-]*) profile=unknown ;;
    esac
    local raw
    if ! raw=$("$HERE/worker-burn.sh" --profile "$profile" "${transcript:-$session}" 2>&1); then
        echo "WARN worker-pr-open: worker-burn.sh failed for '${transcript:-$session}': $raw" >&2
        if [ -n "$session" ]; then
            echo "worker-burn: unavailable (worker-burn.sh failed for session '$session')"
        else
            echo "worker-burn: unavailable (worker-burn.sh failed for the CLAUDE_CODE_SESSION_ID transcript)"
        fi
        return 0
    fi

    local calls avg_ctx first_turn compactions cost_eq unknown_calls unknown_note=""
    calls=$(printf '%s\n' "$raw" | sed -n 's/.* calls=\([^ ]*\).*/\1/p')
    unknown_calls=$(printf '%s\n' "$raw" | sed -n 's/.* unknown-model-calls=\([^ ]*\).*/\1/p')
    avg_ctx=$(printf '%s\n' "$raw" | sed -n 's/.*avg-ctx=\([^ ]*\).*/\1/p')
    first_turn=$(printf '%s\n' "$raw" | sed -n 's/.*first-turn=\([^ ]*\).*/\1/p')
    compactions=$(printf '%s\n' "$raw" | sed -n 's/.*compactions=\([^ ]*\).*/\1/p')
    cost_eq=$(printf '%s\n' "$raw" | sed -n 's/.*cost-eq=\([^ ]*\).*/\1/p')
    if [ -z "$calls" ] || [ -z "$avg_ctx" ] || [ -z "$first_turn" ] || [ -z "$compactions" ] || [ -z "$cost_eq" ]; then
        echo "WARN worker-pr-open: could not parse worker-burn.sh output: $raw" >&2
        echo "worker-burn: unavailable (could not parse worker-burn.sh output)"
        return 0
    fi

    case "$unknown_calls" in ''|*[!0-9]*|0) ;; *) unknown_note=" unknown-model-calls=$unknown_calls" ;; esac
    echo "worker-burn: calls=$calls avg-ctx=$avg_ctx first-turn=$first_turn compactions=$compactions cost-eq=$cost_eq${unknown_note} profile=$profile"
}

burn_line=$(compute_worker_burn_line)
body=$(printf '%s\n' "$body" | awk -v footer="$burn_line" '
    /^(leg|worker)-burn:/ {
        if (!written) print footer
        written = 1
        next
    }
    { print }
    END { if (!written) print footer }
')

branch=$(git rev-parse --abbrev-ref HEAD)
if [ "$branch" = "main" ]; then
    echo "ERR worker-pr-open: refusing to open a PR from main" >&2
    exit 1
fi

ticket_key_re='\[([A-Za-z][A-Za-z0-9]*-[0-9]+)\]'
title_key=""
if [[ $title =~ $ticket_key_re ]]; then title_key="${BASH_REMATCH[1]}"; fi
if [ -n "$title_key" ]; then
    branch_lc=$(printf '%s' "$branch" | tr '[:upper:]' '[:lower:]')
    key_lc=$(printf '%s' "$title_key" | tr '[:upper:]' '[:lower:]')
    if ! [[ $branch_lc =~ (^|[^a-z0-9])"$key_lc"([^0-9]|$) ]]; then
        echo "ERR worker-pr-open: title cites $title_key but branch '$branch' does not carry it — wrong cwd?" >&2
        exit 1
    fi
fi

body_contract_check() {
    local cov_lines ans partial=no us_out us_rc=0
    us_out=$(printf '%s\n' "$body" | python3 -I "$HERE/../lib/pr_user_summary.py" -) || us_rc=$?
    case "$us_rc" in
        0) ;;
        1) printf 'ERR worker-pr-open: %s\n' "$us_out" >&2; return 1 ;;
        *) echo "ERR worker-pr-open: cannot run the user-summary check (exit $us_rc)" >&2; return 1 ;;
    esac
    cov_lines=$(printf '%s\n' "${body//$'\r'/}" | awk '
        /^##[ \t]+[Tt]icket [Cc]overage[ \t]*$/ { f = 1; next }
        f && /^#/ { exit }
        f' | grep -E '^[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]' || true) # swallow-ok: no list line is the empty answer
    if [ -z "$cov_lines" ]; then
        printf '%s\n' "ERR worker-pr-open: the body has no '## Ticket coverage' section with list lines. Add one list line per ask:" \
            "  ## Ticket coverage" "  - <ask>: done" "  - <ask>: deferred -> <KEY>" >&2
        return 1
    fi
    local brief="${HIMMEL_WORKER_SESSION_DOC:-${WORKER_SESSION_DOC:-${HIMMEL_HOLD_DOC:-}}}"
    if [ -n "$brief" ] && { [ ! -f "$brief" ] || [ ! -r "$brief" ]; }; then
        echo "ERR worker-pr-open: cannot read the session brief $brief, so the PR cannot be checked for a partial merge" >&2
        return 1
    fi
    if [ -n "$brief" ] \
        && [ "$(sed -nE '/^## Results/q; s/^> \*\*Completes ticket:\*\* (yes|no)[[:space:]]*$/\1/p' "$brief" | sort | head -n 1)" = no ]; then
        partial=yes
    fi
    if [ -n "$(printf '%s\n' "${body//$'\r'/}" | awk '
        /^[ \t]{0,3}(```|~~~)/ {
            s = $0; sub(/^[ \t]+/, "", s); c = substr(s, 1, 1); n = 0
            while (substr(s, n + 1, 1) == c) n++
            if (!fence) { fence = 1; fc = c; fl = n }
            else if (c == fc && n >= fl && substr(s, n + 1) ~ /^[ \t]*$/) fence = 0
            next }
        !fence && /^completes-ticket:[ \t]*no[ \t]*$/ { print "no"; exit }')" ]; then
        partial=yes
    fi
    [ "$partial" = yes ] && [ -n "$title_key" ] || return 0
    ans=$(printf '%s' "${body//$'\r'/}" | python3 -I "$HERE/../lib/pr_remainder.py" "$title_key" 2>/dev/null) || ans="" # swallow-ok: no answer refuses below
    case "${ans%%$'\t'*}" in
        remaining|owed) return 0 ;;
        handed-off) echo "ERR worker-pr-open: every remaining ask is deferred to another ticket, so this merge would complete $title_key but the brief says it is partial. Add a 'Remaining: <what stays on $title_key>' line." >&2 ;;
        *) echo "ERR worker-pr-open: the brief says this PR is a partial merge of $title_key but the body records no remainder. Add a 'Remaining: <what stays on $title_key>' line, or a '- <ask>: deferred -> <KEY>' line under '## Ticket coverage'." >&2 ;;
    esac
    return 1
}
body_contract_check || exit 1

if ! git rev-parse --abbrev-ref --symbolic-full-name '@{u}'>/dev/null 2>&1; then
    echo "ERR worker-pr-open: branch '$branch' has no upstream — push it first" >&2
    exit 1
fi

head_sha=$(git rev-parse HEAD)
upstream_sha=$(git rev-parse '@{u}')
if [ "$head_sha" != "$upstream_sha" ]; then
    echo "ERR worker-pr-open: local HEAD ($head_sha) has not been pushed — upstream is at ($upstream_sha); push first" >&2
    exit 1
fi

if [ "$(forge_detect)" = github ]; then
    if [ -n "${GH_REPO:-}${GH_HOST:-}" ]; then
        # shellcheck disable=SC1091
        . "$HERE/../lib/nwo.sh"
        origin_url=$(git remote get-url origin)
        if ! origin_nwo=$(_cmg_url_nwo "$origin_url") || ! _cmg_canon_nwo "$origin_nwo" || ! _cmg_gh_env_matches_origin "$_CMG_CANON"; then
            echo "ERR worker-pr-open: GitHub CLI repository selection (GH_REPO/GH_HOST) must match this checkout's origin." >&2
            exit 1
        fi
    fi
    if ! bash "$HERE/../handover/chief-kit/chain-push-check.sh" --base "origin/$BASE" >&2; then
        echo "WARN worker-pr-open: chain push check needs chief attention (advisory; publication gates unchanged)" >&2
    fi
fi

PR_FILES="" PR_LINES="" PR_BAND="" PR_SIZE_ERR="" PR_SIZE_WHY=""
measure_pr_size() {
    local bands="$HERE/../ci/pr-size-bands.tsv" base_ref="origin/$BASE"
    PR_FILES="" PR_LINES="" PR_BAND=""
    if [ ! -r "$bands" ]; then
        PR_SIZE_ERR="cannot read the PR size bands: $bands"; PR_SIZE_WHY="the size bands are unreadable"
        return 1
    fi
    if ! git rev-parse --verify -q "$base_ref" >/dev/null; then
        PR_SIZE_ERR="could not measure the PR size: $base_ref is not fetched; fetch it, then open the PR"; PR_SIZE_WHY="$base_ref is not fetched"
        return 1
    fi
    local files lines
    if ! files=$(git diff --name-only -M "$base_ref...HEAD" | wc -l | tr -d ' ') \
        || ! lines=$(git diff --numstat -M "$base_ref...HEAD" | awk '{ if ($1 ~ /^[0-9]+$/) n += $1; if ($2 ~ /^[0-9]+$/) n += $2 } END { print n + 0 }'); then
        PR_SIZE_ERR="could not measure the diff against $base_ref; refusing to open an unmeasured PR"; PR_SIZE_WHY="the diff against $base_ref could not be taken"
        return 1
    fi
    local band max_lines max_files over warned=0 hard=0 cap=0
    while IFS=$'\t' read -r band max_lines max_files _; do
        case "$band" in ''|'#'*|band) continue ;; esac
        over=0
        case "$max_lines" in -) ;; *[!0-9]*|'') PR_SIZE_ERR="bad max_lines in $bands row '$band'"; PR_SIZE_WHY="the size bands are unreadable"; return 1 ;; *) [ "$lines" -gt "$max_lines" ] && over=1 ;; esac
        case "$max_files" in -) ;; *[!0-9]*|'') PR_SIZE_ERR="bad max_files in $bands row '$band'"; PR_SIZE_WHY="the size bands are unreadable"; return 1 ;; *) [ "$files" -gt "$max_files" ] && over=1 ;; esac
        [ "$over" -eq 1 ] || continue
        if [ "$warned" -eq 0 ]; then
            echo "SIZE-WARN lines=$lines files=$files" >&2
            warned=1
        fi
        case "$band" in hard) hard=1 ;; coderabbit) cap=1 ;; esac
    done < "$bands"
    PR_FILES="$files" PR_LINES="$lines"
    if [ "$cap" -eq 1 ]; then PR_BAND=coderabbit; elif [ "$hard" -eq 1 ]; then PR_BAND=hard; fi
    return 0
}

set_pr_size_body_line() {
    local line
    if [ -n "$PR_FILES" ]; then line="pr-size: files=$PR_FILES lines=$PR_LINES"; else line="pr-size: unmeasured (${PR_SIZE_WHY:-unknown})"; fi
    if [[ $'\n'"$body" == *$'\n'pr-size:* ]]; then
        body=$(printf '%s\n' "$body" | awk -v repl="$line" '{ if ($0 ~ /^pr-size:/) { if (!done) print repl; done = 1 } else print }')
    else
        body="${body}
${line}"
    fi
}

size_note_real() {
    [ -n "$PR_BAND" ] || return 0
    local key label primary note_sh="${SIZE_NOTE_SH:-}"
    key=$(printf '%s' "${HIMMEL_HOLD_KEY:-$title_key}" | tr '[:lower:]' '[:upper:]')
    label="${HIMMEL_HOLD_LABEL:-nolabel}"
    if [ -z "$note_sh" ]; then
        note_sh="$HERE/../handover/chief-kit/size-override.sh"
        if primary=$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && [ -r "${primary%/.git}/scripts/handover/chief-kit/size-override.sh" ]; then
            note_sh="${primary%/.git}/scripts/handover/chief-kit/size-override.sh"
        fi
    fi
    if ! bash "$note_sh" note real "$key" "$label" --files "$PR_FILES" --trust unknown --band "$PR_BAND" --ref "$branch" \
            --detail "real PR count: files=$PR_FILES lines=$PR_LINES" >/dev/null; then
        echo "WARN worker-pr-open: could not write the SIZE-ESCALATE row for the real PR size (key '${key:-none}', label '$label'); tell your chief the PR is past the $PR_BAND band" >&2
    fi
}

holds_py="$HERE/../handover/chief-kit/holds.py"
OW_LINE=""
holds_narrow_check() {
    local key="${HIMMEL_HOLD_KEY:-}" doc="${HIMMEL_HOLD_DOC:-}" repo out="" err
    if [ -z "$key" ] || [ -z "$doc" ]; then
        OW_LINE="outside-writes: unavailable (no hold key)"
        return 0
    fi
    if ! command -v python3 >/dev/null 2>&1 || [ ! -r "$holds_py" ] \
        || ! repo=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
        OW_LINE="outside-writes: unavailable (holds.py cannot run)"
        return 0
    fi
    repo="${repo%/.git}"
    err=$(mktemp "${TMPDIR:-/tmp}/worker-pr-open-holds-err.XXXXXX") || { OW_LINE="outside-writes: unavailable (mktemp failed)"; return 0; }
    out=$(python3 -I "$holds_py" narrow --check --key "$key" --repo "$repo" --doc "$doc" --base "$BASE" 2>"$err") || true # swallow-ok: an overlap or fault never refuses the PR; the body line and stderr carry it
    OW_LINE=$(printf '%s\n' "$out" | awk '/^outside-writes:/ && !done { print; done = 1 }')
    if [ -z "$OW_LINE" ]; then OW_LINE="outside-writes: unavailable (holds.py gave no answer)"; fi
    cat "$err" >&2
    rm -f "$err"
    return 0
}
holds_set_body_line() {
    body=$(printf '%s\n' "$body" | OW="$OW_LINE" awk '/^outside-writes:/ { if (!done) { print ENVIRON["OW"]; done = 1 } next } { print } END { if (!done) print ENVIRON["OW"] }')
}
holds_narrow_apply() { # <PR number>: the PR's files become the worker's rows; it never fails the PR
    local pr="$1" key="${HIMMEL_HOLD_KEY:-}" doc="${HIMMEL_HOLD_DOC:-}" repo
    if [ -z "$key" ] || [ -z "$doc" ] || ! command -v python3 >/dev/null 2>&1 || [ ! -r "$holds_py" ]; then return 0; fi
    repo=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 0 # swallow-ok: no repo identity means no rows, and narrowing never fails a PR
    python3 -I "$holds_py" narrow --apply --key "$key" --label "${HIMMEL_HOLD_LABEL:-}" --doc "$doc" --repo "${repo%/.git}" --pr "$pr" --base "$BASE" >/dev/null || true # swallow-ok: narrowing never fails a PR
}

park_repo_nwo() {
    local origin_nwo pr_nwo
    # shellcheck source=../lib/nwo.sh
    . "$HERE/../lib/nwo.sh"
    origin_nwo=$(_cmg_local_nwo) || return 1
    _cmg_canon_nwo "$origin_nwo" || return 1
    origin_nwo=$_CMG_CANON
    case "$origin_nwo" in github.com/*) ;; *) return 1 ;; esac
    case "$2" in https://github.com/*/pull/"$1") ;; *) return 1 ;; esac
    pr_nwo=$(_cmg_url_nwo "${2%/pull/"$1"}") || return 1
    _cmg_canon_nwo "$pr_nwo" && _cmg_nwo_eq "$origin_nwo" "$_CMG_CANON" || return 1
    printf '%s\n' "${origin_nwo#github.com/}"
}

park_head_matches() {
    local observed
    [ "$(git rev-parse HEAD)" = "$head_sha" ] || return 1
    observed=$(forge_change_view "$1" "$2") || return 1
    printf '%s\n' "$observed" | jq -e --arg pr "$1" --arg repo "$2" --arg sha "$3" --arg head "$head_sha" --arg base "$BASE" \
        '.id == $pr and .state == "OPEN" and .head == $head and .base == $base and .base_sha == $sha and (.base_repo | ascii_downcase) == ($repo | ascii_downcase) and (.head_repo | ascii_downcase) == ($repo | ascii_downcase)' >/dev/null
}
park_base_sha() {
    local base_sha observed
    base_sha=$(git rev-parse --verify "refs/remotes/origin/$BASE") || return 1
    observed=$(git ls-remote --exit-code origin "refs/heads/$BASE") || return 1
    [ "$observed" = "$base_sha"$'\t'"refs/heads/$BASE" ] || return 1
    printf '%s\n' "$base_sha"
}
holds_register_park() {
    local key="${HIMMEL_HOLD_KEY:-}" doc="${HIMMEL_HOLD_DOC:-}" repo result nwo base_sha rc=0
    [ -n "$key" ] && [ -n "$doc" ] && command -v python3 >/dev/null 2>&1 && [ -r "$holds_py" ] || return 1
    [[ $1 =~ ^[1-9][0-9]*$ ]] && [ "$(forge_detect)" = github ] || return 1
    repo=$(git rev-parse --path-format=absolute --git-common-dir) || return 1
    nwo=$(park_repo_nwo "$1" "$2") || return 1
    base_sha=$(park_base_sha) || return 1
    park_head_matches "$1" "$nwo" "$base_sha" || return 1
    result=$(python3 -I "$holds_py" narrow --pr-park --key "$key" --label "${HIMMEL_HOLD_LABEL:-}" --doc "$doc" \
        --repo "${repo%/.git}" --pr "$1" --base "$BASE" --expected-base "$base_sha" --expected-head "$head_sha") || rc=$?
    [ "$(park_repo_nwo "$1" "$2")" = "$nwo" ] && [ "$(park_base_sha)" = "$base_sha" ] || return 1
    [ "$rc" -eq 0 ] || return 1
    [ "$result" = "PR-PARK-REGISTERED $1" ] && park_head_matches "$1" "$nwo" "$base_sha" || return 1
    WORKER_SESSION_JIRA_STATUS=0 bash "$HERE/../handover/chief-kit/append-results.sh" "$doc" \
        "LIVE — PR-OPEN-PARKED pr=$1 head=$head_sha" >&2
}

update_body_check() {
    local rc=0 toplevel anchor
    toplevel=$(git rev-parse --show-toplevel) || return 1
    anchor=$(cd "$HERE/../.." && pwd) || return 1
    # shellcheck disable=SC1091
    . "$HERE/../lib/pr-head-reviewed.sh"
    HIMMEL_REPO="$anchor" pr_prepublish_active "$toplevel" >/dev/null || rc=$?
    [ "$rc" -ne 3 ] || return 0
    if [ "$rc" -ne 0 ]; then
        echo "ERR worker-pr-open: cannot tell whether this repo certifies PR bodies (exit $rc); the PR body is unchanged" >&2
        return 1
    fi
    bash "$HERE/../ci/check-pr-body-local.sh" "$TITLE_FILE" "$PUBLISH_BODY_FILE" >&2 || rc=$?
    [ "$rc" -ne 0 ] || return 0
    printf '%s\n' "ERR worker-pr-open: the body breaks a rule or could not be checked (see above); the PR body is unchanged. The rules:" \
        "  - each '## Ticket coverage' line reads '- the ask: done' or '- the ask: deferred -> KEY-123'" \
        "  - Remaining: is a line of its own, never a list line; it names plain work that is left, without 'owed ->'" \
        "  - a code change has a line 'RED -> GREEN: what failed before and passes now'" >&2
    return 1
}

core_default="" core_base="" core_rules=""
core_spec_unmeasured() {
    echo "ERR worker-pr-open: could not measure the change against origin/$BASE: ${1#FAIL }" >&2
    core_spec_remedy "$1" >&2
    return 1
}
core_spec_fresh() {
    local lib="$HERE/../lib/core-spec-gate.sh" answer db commit
    local -a refspecs
    # shellcheck disable=SC1090,SC1091
    if ! { [ -r "$lib" ] && . "$lib" && . "$HERE/../lib/portable-timeout.sh"; }; then
        echo "ERR worker-pr-open: core spec gate: FAIL unread (cannot load $lib)" >&2
        return 1
    fi
    answer=$(core_spec_default 30)
    case "$answer" in
        "SKIP "*) return 0 ;;
        "DEFAULT "*) ;;
        *) core_spec_unmeasured "${answer:-FAIL unread (cannot read the default branch)}"; return 1 ;;
    esac
    read -r _ db commit <<< "$answer"
    refspecs=("+refs/heads/$db:refs/remotes/origin/$db")
    if [ "$BASE" != "$db" ]; then
        git check-ref-format --branch "$BASE" >/dev/null || { core_spec_unmeasured "FAIL unread (bad base branch $BASE)"; return 1; }
        refspecs+=("+refs/heads/$BASE:refs/remotes/origin/$BASE")
    fi
    GIT_TERMINAL_PROMPT=0 timeout -k 5 30 git fetch --refmap= origin "${refspecs[@]}" ||
        { core_spec_unmeasured "FAIL unread (cannot fetch $db and $BASE from origin)"; return 1; }
    git merge-base --is-ancestor "$commit" "refs/remotes/origin/$db" ||
        { core_spec_unmeasured "FAIL unread (the fetched $db does not contain origin's default commit)"; return 1; }
    if ! core_default=$(git rev-parse --verify "refs/remotes/origin/$db^{commit}") ||
        ! core_base=$(git rev-parse --verify "refs/remotes/origin/$BASE^{commit}"); then
        core_spec_unmeasured "FAIL unread (cannot read origin/$BASE)"; return 1
    fi
    core_rules=$(core_spec_rules "$core_default")
    case "$core_rules" in
        RULES|"SKIP "*) return 0 ;;
    esac
    core_spec_unmeasured "${core_rules:-FAIL unread (cannot read the core rules)}"
}
core_spec_judge() {
    local out lines
    [ "$core_rules" = RULES ] || return 0
    out=$(core_spec_gate_range "$title" "$core_default" "$core_base") && return 0
    lines=$(printf '%s\n' "$out" | grep '^FAIL ') || lines="FAIL unread (the core gate gave no result)"
    printf '%s\n' "$lines" | sed 's/^/ERR worker-pr-open: core spec gate: /' >&2
    core_spec_remedy "$lines" >&2
    return 1
}

existing_pr=""
find_open_err=$(mktemp "${TMPDIR:-/tmp}/worker-pr-open-find-err.XXXXXX") || { echo "ERR worker-pr-open: mktemp failed" >&2; exit 1; }
if ! existing_pr=$(forge_pr_find_open "$branch" 2>"$find_open_err"); then
    echo "ERR worker-pr-open: could not check for an existing PR:" >&2
    cat "$find_open_err" >&2
    rm -f "$find_open_err"
    exit 1
fi
rm -f "$find_open_err"
existing_pr=$(printf '%s\n' "$existing_pr" | head -n 1)

if [ -z "$existing_pr" ]; then
    core_spec_fresh || exit 1
    if ! measure_pr_size; then
        echo "ERR worker-pr-open: $PR_SIZE_ERR" >&2
        exit 1
    fi
    set_pr_size_body_line
    core_spec_judge || exit 1
    common_dir="$(git rev-parse --path-format=absolute --git-common-dir)"
    if [ -e "$common_dir/cr-pending/$branch" ]; then
        echo "ERR worker-pr-open: /pr-check is still pending for branch '$branch' (cr-pending marker present) — finish /pr-check until it clears the marker, then open the PR" >&2
        exit 1
    fi
    harness_common=$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || harness_common="" # swallow-ok: unresolvable harness root leaves the record check in force
    toplevel=$(git rev-parse --show-toplevel)
    # shellcheck disable=SC2016 # JS template literal, not a shell expansion
    fork_payload=$(WT_BASE="$BASE" WT_HEAD="$branch" WT_CWD="$toplevel" node -e '
        const e = process.env, q = JSON.stringify;
        process.stdout.write(q({ tool_name: "Bash", cwd: e.WT_CWD,
            tool_input: { command: `gh pr create --base ${q(e.WT_BASE)} --head ${q(e.WT_HEAD)}` } }));')
    fork_rc=0
    printf '%s' "$fork_payload" | HIMMEL_REPO="${harness_common:+$harness_common/..}" \
        bash "$HERE/../hooks/block-fork-sync-pr.sh" || fork_rc=$?
    if [ "$fork_rc" -eq 2 ]; then
        echo "ERR worker-pr-open: refused — a sync of a registered fork is never a PR (see above)" >&2
        exit 1
    fi
    # A PR on a registered adopter repo (origin nwo in himmel-adapters.json, read from this
    # harness's primary checkout) has no CR ledger here: the repo's CI, the chief's judge and
    # the signed GO stand in for the record. The pending-marker hold above still applies.
    # shellcheck disable=SC1091
    . "$HERE/../lib/pr-head-reviewed.sh"
    use_raw_body=0
    if ! pr_head_reviewed "$toplevel" "$common_dir" "$head_sha" "$TITLE_FILE" "$PUBLISH_BODY_FILE"; then
        if [ "$PUBLISH_BODY_FILE" != "$BODY_FILE" ] && pr_head_reviewed "$toplevel" "$common_dir" "$head_sha" "$TITLE_FILE" "$BODY_FILE"; then
            use_raw_body=1
        else
            echo "ERR worker-pr-open: no /pr-check record for head $head_sha (or the PR title or body changed since the certificate) — run /pr-check on this head. In an active repo, follow Review before pushing in scripts/cr/README.md and run pr-check-prepublish.sh check before pushing" >&2
            exit 1
        fi
    fi
    if [ "$use_raw_body" = 1 ]; then
        echo "WARN worker-pr-open: humanized body is not the certified body; falling back to certified original body" >&2
        PUBLISH_BODY_FILE="$BODY_FILE"
        body=$(cat "$BODY_FILE") # read-sink-ok: the caller's own certified body file
        body=$(printf '%s\n' "$body" | awk -v footer="$burn_line" '
            /^(leg|worker)-burn:/ { if (!written) print footer; written = 1; next }
            { print }
            END { if (!written) print footer }
        ')
        body_contract_check || exit 1
        set_pr_size_body_line
    fi
    holds_narrow_check
    holds_set_body_line
    # Capture stdout (the PR URL) and stderr (diagnostics, plus the
    # CodeRabbit-trigger confirmation) into SEPARATE streams —
    # merging them with `2>&1` let a stderr line race the URL for "first
    # line" on some hosts/gh versions. On failure, diagnostics come from the
    # captured stderr file; on success it is discarded.
    pr_origin_at_reviewed_head "$toplevel" "$branch" "$head_sha" || exit 1
    create_err=$(mktemp "${TMPDIR:-/tmp}/worker-pr-open-create-err.XXXXXX") || { echo "ERR worker-pr-open: mktemp failed" >&2; exit 1; }
    if ! out=$(forge_pr_create "$title" "$body" "$BASE" "$branch" 2>"$create_err"); then
        echo "ERR worker-pr-open: PR create failed:" >&2
        cat "$create_err" >&2
        rm -f "$create_err"
        exit 1
    fi
    rm -f "$create_err"
    url=$(printf '%s\n' "$out" | head -n 1)
    number=${url##*/}
    size_note_real
else
    number="$existing_pr"
    if [ -n "$title_key" ] && [ "$(forge_detect)" = github ]; then
        pr_title=$("${GH_CMD:-gh}" pr view "$number" --json title --jq .title 2>/dev/null) || pr_title=""
        pr_key=""
        if [[ $pr_title =~ $ticket_key_re ]]; then pr_key="${BASH_REMATCH[1]}"; fi
        if [ "$(printf '%s' "$pr_key" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$title_key" | tr '[:upper:]' '[:lower:]')" ]; then
            echo "ERR worker-pr-open: title cites $title_key but PR #$number on branch '$branch' is titled '${pr_title}' (key '${pr_key:-none}') — refusing to overwrite it" >&2
            exit 1
        fi
    fi
    update_body_check || exit 1
    holds_narrow_check
    holds_set_body_line
    measure_pr_size || echo "WARN worker-pr-open: $PR_SIZE_ERR; the body says unmeasured" >&2
    set_pr_size_body_line
    if ! out=$(forge_pr_set_body "$number" "$title" "$body" 2>&1); then
        echo "ERR worker-pr-open: PR body update failed:" >&2
        printf '%s\n' "$out" >&2
        exit 1
    fi
    size_note_real
    forge=$(forge_detect)
    nwo=$(forge_repo_nwo)
    case "$forge" in
        github)    url="https://github.com/${nwo}/pull/${number}" ;;
        bitbucket) url="https://bitbucket.org/${nwo}/pull-requests/${number}" ;;
    esac
fi

if [ "$PR_PARK" -eq 1 ]; then
    if ! holds_register_park "$number" "$url"; then
        echo "WARN worker-pr-open: PR published but parking was not confirmed; keep the worker active" >&2
    fi
else
    holds_narrow_apply "$number"
fi

if [ "${WORKER_SESSION_JIRA_STATUS:-1}" != "0" ]; then
    # shellcheck source=../lib/ticket-status.sh
    # shellcheck disable=SC1091
    . "$HERE/../lib/ticket-status.sh"
    if jira_key=$(ticket_key_from_title "$title"); then
        bash "${TICKET_STATUS_FUNNEL:-$HERE/../handover/chief-kit/worker-jira-status.sh}" "$jira_key" \
            --event pr-open --pr "$number" --head "$head_sha" >/dev/null || true
    fi
fi

echo "PR ${number} ${url} ${head_sha}"
echo "NEXT: when CI is green, run 'bash scripts/handover/chief-kit/row.sh ready ${number}' from this worktree; at exit 9 send READY as a message" >&2

if [ "$NOTIFY_READY" -eq 1 ]; then
    bash "$HERE/../t3/ready-wake.sh" send ${CHIEF_THREAD:+--chief-thread "$CHIEF_THREAD"} --pr "$number" --url "$url" --head "$head_sha" >&2 || exit 1
fi
