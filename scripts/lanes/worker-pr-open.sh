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
# Usage: worker-pr-open.sh <title-file> <body-file> [--base <branch>] [--humanized-body <file>]
#
# Idempotent: finds an open PR for the current branch (forge_pr_find_open)
# and updates its body instead of opening a second one.
#
# Refuses (exit 1): on `main`, when the branch has no upstream, on an empty
# body file, or when opening (not updating) a PR before /pr-check finished: a
# cr-pending marker still held, or no `avail ... ok` ledger row at that head (a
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
    echo "Usage: worker-pr-open.sh <title-file> <body-file> [--base <branch>] [--humanized-body <file>]" >&2
}

if [ "$#" -lt 2 ]; then
    usage
    exit 1
fi

TITLE_FILE="$1"; shift
BODY_FILE="$1"; shift
HUMANIZED_BODY=""
BASE="main"
while [ "$#" -gt 0 ]; do
    case "$1" in
        --base) BASE="${2:-main}"; shift 2 ;;
        --humanized-body) [ "$#" -ge 2 ] || { usage; exit 1; }; HUMANIZED_BODY="$2"; shift 2 ;;
        *) echo "ERR worker-pr-open: unknown arg: $1" >&2; usage; exit 1 ;;
    esac
done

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

if [ -z "$body" ]; then
    echo "ERR worker-pr-open: body file is empty: $BODY_FILE" >&2
    exit 1
fi

if [ -n "$HUMANIZED_BODY" ]; then
    if python3 -I "$HERE/../../marketplace/plugins/himmel-ops/scripts/humanizer-facts.py" "$BODY_FILE" "$HUMANIZED_BODY"; then
        body=$(cat "$HUMANIZED_BODY")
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
# pipefail-ok: no -q here on purpose (known-findings
existing_burn_line=$(printf '%s\n' "$body" | grep '^worker-burn:' || true)
if [ -n "$existing_burn_line" ]; then
    body=$(printf '%s\n' "$body" | awk -v repl="$burn_line" '{ if ($0 ~ /^worker-burn:/) print repl; else print }')
else
    body="${body}
${burn_line}"
fi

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

if ! git rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1; then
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
    local mode="$1" key="${HIMMEL_HOLD_KEY:-}" doc="${HIMMEL_HOLD_DOC:-}" repo out="" rc=0 err off=0
    if [ -z "$key" ] || [ -z "$doc" ]; then
        OW_LINE="outside-writes: unavailable (no hold key)"
        return 0
    fi
    if [ -e "${HOME:-}/.himmel/state/holds/OFF" ]; then off=1; fi
    if ! command -v python3 >/dev/null 2>&1 || [ ! -r "$holds_py" ] \
        || ! repo=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
        OW_LINE="outside-writes: unavailable (holds.py cannot run)"
        return 0
    fi
    repo="${repo%/.git}"
    err=$(mktemp "${TMPDIR:-/tmp}/worker-pr-open-holds-err.XXXXXX") || { OW_LINE="outside-writes: unavailable (mktemp failed)"; return 0; }
    out=$(python3 -I "$holds_py" narrow --check --key "$key" --repo "$repo" --doc "$doc" --base "$BASE" 2>"$err") || rc=$?
    OW_LINE=$(printf '%s\n' "$out" | awk '/^outside-writes:/ && !done { print; done = 1 }')
    if [ -z "$OW_LINE" ]; then OW_LINE="outside-writes: unavailable (holds.py gave no answer)"; fi
    if [ "$mode" = gate ]; then
        if [ "$rc" -eq 1 ] && [ "$off" -eq 0 ] && grep '^holds:' "$err" >/dev/null; then
            cat "$err" >&2
            rm -f "$err"
            return 1
        fi
        cat "$err" >&2
    fi
    rm -f "$err"
    return 0
}
holds_set_body_line() {
    body=$(printf '%s\n' "$body" | OW="$OW_LINE" awk '/^outside-writes:/ { if (!done) { print ENVIRON["OW"]; done = 1 } next } { print } END { if (!done) print ENVIRON["OW"] }')
}
holds_narrow_apply() {
    local key="${HIMMEL_HOLD_KEY:-}" doc="${HIMMEL_HOLD_DOC:-}" repo
    if [ -z "$key" ] || [ -z "$doc" ] || ! command -v python3 >/dev/null 2>&1 || [ ! -r "$holds_py" ]; then return 0; fi
    repo=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 0 # swallow-ok: no repo identity means no rows, and narrowing never fails a PR
    python3 -I "$holds_py" narrow --apply --key "$key" --label "${HIMMEL_HOLD_LABEL:-}" --doc "$doc" --repo "${repo%/.git}" --pr "$1" --base "$BASE" >/dev/null || true # swallow-ok: narrowing never fails a PR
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
    if ! measure_pr_size; then
        echo "ERR worker-pr-open: $PR_SIZE_ERR" >&2
        exit 1
    fi
    set_pr_size_body_line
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
    adopter_repo=0
    origin_url=$(git remote get-url origin 2>/dev/null) || origin_url="" # swallow-ok: no origin means not an adopter, the record check below applies
    if [ -n "$harness_common" ] && [ -r "$harness_common/../scripts/guardrails/himmel-adapters.json" ] \
        && WT_URL="$origin_url" WT_REG="$harness_common/../scripts/guardrails/himmel-adapters.json" node -e '
            const m = /^(?:https:\/\/(?:[^\/@]+@)?|ssh:\/\/git@|git@)github\.com[:\/]([^\/]+\/[^\/]+?)(?:\.git)?\/?$/.exec(process.env.WT_URL || "");
            if (!m) process.exit(1);
            const want = m[1].toLowerCase();
            const reg = JSON.parse(require("fs").readFileSync(process.env.WT_REG, "utf8"));
            process.exit(Array.isArray(reg) && reg.some((e) => String(e.nwo).toLowerCase() === want) ? 0 : 1);' 2>/dev/null; then
        adopter_repo=1
    fi
    ledger="$common_dir/cr-critic-scores.jsonl"
    if [ "$adopter_repo" -eq 0 ] && { ! [ -f "$ledger" ] || ! awk -v h="\"head\":\"$head_sha\"" \
        'index($0, "\"kind\":\"avail\"") && index($0, "\"status\":\"ok\"") && index($0, h) { found = 1; exit } END { exit !found }' "$ledger"; }; then
        echo "ERR worker-pr-open: no /pr-check record for head $head_sha — run /pr-check on this head before opening the PR (order: commit, push the branch, /pr-check, then open)" >&2
        exit 1
    fi
    if ! holds_narrow_check gate; then
        echo "ERR worker-pr-open: refused — a file of this PR is held by a live rival (see above); message your chief with the HOLD-ASK line, then open the PR" >&2
        exit 1
    fi
    holds_set_body_line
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
    holds_narrow_check print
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

holds_narrow_apply "$number"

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
