#!/usr/bin/env bash
# handover/generate-morning-briefing — daily 🌅 Morning Report generator.
#
# Core generator and morning-report schema. Templates live
# git/gh/jira/worktree state into the curated "🌅 Morning Report" schema and
# writes a dated report to the handover root (`$HANDOVER_DIR`, Mode B) or
# `<repo>/handovers/` (Mode A) — at ~zero Claude tokens by default. Sections,
# led by the four answers of v5 frame 16 (a field with no input says so):
#
#   ## ✅ What shipped    — merged PR / commit / Done counts
#   ## ⏳ What waits on you — open PRs + stale worktrees, GOs, worker questions, CI/review state
#   ## 💸 What it spent   — Claude usage of the last 24h + this report's cost
#   ## ▶️ What runs next  — in-flight count, release progress + first suggested step
#   ## TL;DR            — derived counts (heuristic; --llm enriches)
#   ## ✅ Completed       — merged PRs (gh) + the report day's commits + tickets moved to Done that day
#   ## 🔴 In-flight WIP   — jira In Progress correlated to worktrees/open-PRs
#   ## 🧹 Stale worktrees — worktrees on MERGED-PR branches + idle remote branches
#   ## 📄 Docs drift     — mapped sources changed without their docs
#   ## Suggested order    — heuristic ordering (--llm enriches)
#
# billed-opt-in: HIMMEL_BILLED_OK
#
# Output path via the single-root resolver:
#   - Mode B (HANDOVER_DIR set) → $HANDOVER_DIR/morning-report-$(date +%F).md
#   - Mode A (inline) → $repo/handovers/morning-report-$(date +%F).md
#
# Exit codes:
#   0  report written (stdout + --out path)
#   1  usage / input error
#   2  required tool missing or env unusable
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/handover-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/handover-path.sh"
# shellcheck source=../lib/forge.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/forge.sh"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/result.sh"
# shellcheck source=../lib/project-mode.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/project-mode.sh"

cmd_hint() {
    if [ -f "$SCRIPT_DIR/../../.claude/commands/$1.md" ]; then printf ' (/%s)' "$1"; fi
}

GH_READ_BIN="$SCRIPT_DIR/../lib/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh
GH_CMD="${GH_CMD:-$GH_READ_BIN}"
GIT_CMD="${GIT_CMD:-git}"
JIRA_CMD="${JIRA_CMD:-}"
CLAUDE_CMD="${CLAUDE_CMD:-claude}"
SINCE_SHA=""
since_given=0
since_all=0
SINCE_DATE=""
OUT_FILE=""
DRY_RUN=0
JIRA_LIMIT=200
LLM=0
LLM_MODEL="sonnet"

usage() {
    cat <<'EOF'
Usage: generate-morning-briefing.sh [--since SHA] [--since-date YYYY-MM-DD]
                                    [--out PATH] [--jira-limit N]
                                    [--backlog-limit N] [--llm]
                                    [--llm-model MODEL] [--dry-run]

Generates the dated 🌅 Morning Report by templating live git/gh/jira/worktree
state into the curated schema. Default run costs ~no Claude tokens.

Optional:
  --since SHA              Marker commit: the Commits section then lists
                           SHA..HEAD. Default: the report day's commits on the
                           default branch; the docs-drift range and the source
                           markers use the last tag (`git describe --tags
                           --abbrev=0`) or `HEAD~50`.
  --since-date YYYY-MM-DD  Date filter for `gh pr list --search
                           'merged:>=DATE'`. Default: today LOCAL (date +%F),
                           inclusive.
  --out PATH               Output path. Default:
                           $HANDOVER_DIR/morning-report-$(date +%F).md
                           (Mode B) or $repo/handovers/... (Mode A). A himmel
                           checkout (scripts/handover/chief-kit/ exists)
                           with no HANDOVER_DIR and no --out exits 1 and
                           writes nothing.
  --jira-limit N           Max rows per jira status query. Default 200.
  --backlog-limit N        Accepted and ignored (the Backlog section was removed).
  --llm                    Enrich TL;DR + Suggested order via a bounded
                           `claude` turn (default OFF). Also enabled by
                           MORNING_REPORT_LLM=1. Requires HIMMEL_BILLED_OK=1.
  --llm-model MODEL        Model for --llm. Default `sonnet`.
  --dry-run                Print the report to stdout; touch no files.

Environment overrides:
  GH_CMD / GIT_CMD / JIRA_CMD / CLAUDE_CMD   Test overrides.
  HANDOVER_DIR                               External handover root (Mode B).
  MORNING_REPORT_LLM=1                        Enable --llm.
  SHIFTS_FILE                                The shift record (default $HANDOVER_DIR/shifts.jsonl).
  MORNING_SHIFT_CMD / MORNING_SHIFT_SPEND_CMD  The shift helper (run first) and the spend reader.
  MORNING_TODAY=YYYY-MM-DD                   Test override of the report day.
  HIMMEL_USAGE_STORE                         The usage store the cost lines read (default ~/.himmel/state/usage).
  HIMMEL_JIRA_MIRROR                         The Jira mirror release progress is counted from.
  CLIP_FUNNEL_VAULT                          The luna vault the Clip funnel block reads (empty = no block).
                                             Default: OBSIDIAN_VAULT_PATH, else ~/Documents/luna when it is a vault.
  STALE_BRANCH_DAYS=N                        Idle days before a remote branch is listed as stale. Default 7.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --since)         SINCE_SHA="${2:-}"; since_given=1; shift 2 ;;
        --since-date)    SINCE_DATE="${2:-}"; shift 2 ;;
        --out)           OUT_FILE="${2:-}"; shift 2 ;;
        --jira-limit)    JIRA_LIMIT="${2:-200}"; shift 2 ;;
        --backlog-limit) echo "NOTE: briefing: --backlog-limit is ignored (the Backlog section was removed)" >&2; shift 2 ;;
        --llm)           LLM=1; shift ;;
        --llm-model)     LLM_MODEL="${2:-sonnet}"; shift 2 ;;
        --dry-run)       DRY_RUN=1; shift ;;
        -h|--help)       usage; exit 0 ;;
        *)               echo "ERR briefing: unknown arg: $1" >&2; usage >&2; exit 1 ;;
    esac
done

[ "${MORNING_REPORT_LLM:-0}" = "1" ] && LLM=1

if ! command -v "${GIT_CMD%% *}" >/dev/null 2>&1; then
    echo "ERR briefing: required tool 'git' not on PATH" >&2
    exit 2
fi

repo_root=$($GIT_CMD rev-parse --show-toplevel 2>/dev/null || true)
if [ -z "$repo_root" ]; then
    echo "ERR briefing: not inside a git repo" >&2
    exit 2
fi

if [ -z "$SINCE_SHA" ]; then
    if last_tag=$($GIT_CMD -C "$repo_root" describe --tags --abbrev=0 2>/dev/null); then
        SINCE_SHA="$last_tag"
    elif $GIT_CMD -C "$repo_root" rev-parse --verify -q "HEAD~50" >/dev/null 2>&1; then
        SINCE_SHA="HEAD~50"
    else
        SINCE_SHA="start of history"
        since_all=1
    fi
fi
since_marker="\`--since $SINCE_SHA\`"
[ "$since_all" -eq 1 ] && since_marker="the whole history (fewer than 50 commits)"

report_day="local"
report_cfg="${HIMMEL_LUNA_CONFIG_PATH:-${HOME:-}/.himmel/config.json}"
if [ -f "$report_cfg" ] && command -v jq >/dev/null 2>&1; then
    # swallow-ok: an unreadable config leaves the default, local
    _rd=$(jq -r '.reports.report_day // "local"' "$report_cfg" 2>/dev/null) || _rd="local"
    case "$_rd" in utc) report_day="utc" ;; esac
fi
if [ -n "${MORNING_TODAY:-}" ]; then
    today="$MORNING_TODAY"
elif [ "$report_day" = "utc" ]; then
    today=$(TZ=UTC date +%F)
else
    today=$(date +%F)
fi
if [ "$report_day" = "utc" ]; then zone_label="UTC"; else zone_label="local midnight on the station, $(date +%Z)"; fi
# swallow-ok: no next-day form (GNU or BSD date) leaves next_day empty, so the window line reads without its end
next_day=$(date -d "$today + 1 day" +%F 2>/dev/null || date -j -v+1d -f %F "$today" +%F 2>/dev/null || echo "")
# swallow-ok: no weekday form (GNU or BSD date) leaves the bare date as the day's label
day_label=$(LC_ALL=C date -d "$today" '+%a %-d %b' 2>/dev/null || LC_ALL=C date -j -f %F "$today" '+%a %-d %b' 2>/dev/null || echo "$today") # gnu-ok: paired with the BSD date -j form

[ -z "$SINCE_DATE" ] && SINCE_DATE="$today"

# shellcheck source=../lib/load-dotenv.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/load-dotenv.sh"
load_dotenv HANDOVER_DIR || true
if [ -z "${HANDOVER_DIR:-}" ]; then
    # swallow-ok: no resolvable common dir means no primary .env to read
    _primary=$( (cd "$repo_root" && cd "$($GIT_CMD rev-parse --git-common-dir)/.." && pwd) 2>/dev/null ) || _primary=""
    if [ -n "$_primary" ]; then load_dotenv --root "$_primary" HANDOVER_DIR || true; fi
fi

refuse_no_root() {
    echo "ERR briefing: $1; no report was written." >&2
    echo "Set the handover root and run it again: HANDOVER_DIR=<root> bash scripts/handover/generate-morning-briefing.sh" >&2
    exit 1
}
himmel_checkout=0
[ -d "$repo_root/scripts/handover/chief-kit" ] && himmel_checkout=1

if [ -z "$OUT_FILE" ]; then
    [ "$himmel_checkout" -eq 1 ] && [ -z "${HANDOVER_DIR:-}" ] && refuse_no_root "HANDOVER_DIR is not set and no .env configures one, in a himmel checkout"
    if root=$(handover_root_ensure); then
        OUT_FILE="$root/morning-report-$today.md"
    else
        [ "$himmel_checkout" -eq 1 ] && refuse_no_root "HANDOVER_DIR is not a usable handover root"
        echo "WARNING: handover_root_ensure failed — falling back to $repo_root/handovers/" >&2
        OUT_FILE="$repo_root/handovers/morning-report-$today.md"
    fi
fi

no_tracker=0
no_tracker_msg="No Jira tracker configured."
JIRA_ARGV=()
if [ -z "$JIRA_CMD" ]; then
    load_dotenv JIRA_PROJECT_KEY || true
    if run_or_unknown project_mode_tracker && [ "$RESULT_OUT" = "jira" ]; then
        if [ -f "$repo_root/scripts/jira/dist/index.js" ] && command -v node >/dev/null 2>&1; then
            JIRA_ARGV=(node "$repo_root/scripts/jira/dist/index.js")
            JIRA_CMD="${JIRA_ARGV[*]}"
        fi
    else
        no_tracker=1
        [ "$RESULT_RC" = "2" ] && no_tracker_msg="The tracker setting is invalid (check TRACKER and JIRA_PROJECT_KEY)."
    fi
fi

if [ ${#JIRA_ARGV[@]} -eq 0 ] && [ -n "$JIRA_CMD" ]; then
    read -r -a JIRA_ARGV <<<"$JIRA_CMD"
fi

briefing_forge=$(forge_detect 2>/dev/null || true)

docs_drift=""
docs_drift_present=0
if [ -f "$SCRIPT_DIR/../lib/doc-freshness.sh" ]; then
    docs_drift_present=1
    if [ -f "$repo_root/.env" ]; then
        load_dotenv --root "$repo_root" HIMMEL_DOC_FRESHNESS || true
    fi
    # shellcheck source=../lib/doc-freshness.sh
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/../lib/doc-freshness.sh"
    if [ "$since_all" -eq 0 ] && df_worker_active morning; then
        docs_drift="$(df_detect "${SINCE_SHA}..HEAD" "" "$repo_root" 2>/dev/null || true)"
    fi
fi

jira_ok=1
[ -z "$JIRA_CMD" ] && jira_ok=0
pr_map_ok=1

# swallow-ok: no origin/HEAD leaves the name empty, so main or master, else HEAD, is the default branch
default_branch=$($GIT_CMD -C "$repo_root" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)
default_branch="${default_branch#origin/}"
if [ -z "$default_branch" ]; then
    for _b in main master; do
        if $GIT_CMD -C "$repo_root" rev-parse --verify -q "refs/heads/$_b" >/dev/null 2>&1; then default_branch="$_b"; break; fi
    done
fi
default_ref="HEAD"
if [ -n "$default_branch" ]; then
    if $GIT_CMD -C "$repo_root" rev-parse --verify -q "refs/heads/$default_branch" >/dev/null 2>&1; then default_ref="refs/heads/$default_branch"
    elif $GIT_CMD -C "$repo_root" rev-parse --verify -q "refs/remotes/origin/$default_branch" >/dev/null 2>&1; then default_ref="refs/remotes/origin/$default_branch"; fi
fi

day_commits() { ( [ "$report_day" = "utc" ] && export TZ=UTC; $GIT_CMD -C "$repo_root" log --oneline "$1=$today 00:00:00" --until="$today 23:59:59" "$default_ref" 2>/dev/null ); }
if [ "$since_given" -eq 1 ]; then
    commit_range="${SINCE_SHA}..HEAD"
    if commits_raw=$($GIT_CMD -C "$repo_root" log --oneline "$commit_range" 2>/dev/null); then
        :
    else
        commits_raw=""
    fi
else
    # swallow-ok: a failed git read leaves the day without commits, and the section says none were found
    if commits_raw=$(day_commits --since-as-filter); then
        :
    elif commits_raw=$(day_commits --since); then
        :
    else
        commits_raw=""
    fi
fi
commit_count=$(printf '%s\n' "$commits_raw" | grep -c . || true)

ticket_keys=()
while IFS= read -r _line; do ticket_keys+=("$_line"); done < <(printf '%s\n' "$commits_raw" \
    | grep -oE '[A-Z][A-Z0-9]+-[0-9]+' \
    | sort -u)

pr_table=""
pr_count=0
pr_count_ok=0
if [ "$briefing_forge" = "github" ] && command -v "${GH_CMD%% *}" >/dev/null 2>&1; then
    if pr_json=$($GH_CMD pr list --state merged --search "merged:>=$SINCE_DATE" --limit 100 --json number,title,mergedAt 2>/dev/null); then
        pr_count_ok=1
        if command -v jq >/dev/null 2>&1; then
            pr_table=$(printf '%s' "$pr_json" | jq -r '
                .[] | "| #\(.number) | \(.title | capture("(?<key>[A-Z][A-Z0-9]+-[0-9]+)").key // "—") | \(.title | sub("^[a-z]+(\\([^)]+\\))?:[[:space:]]*"; "")) |"' 2>/dev/null || true)
            if run_or_unknown jq -e 'if type == "array" then length else error("not an array") end' <<< "$pr_json" 2>/dev/null; then pr_count="$RESULT_OUT"; else pr_count="unknown"; fi
        else
            pr_table=$(printf '%s' "$pr_json" \
                | grep -oE '"number":[0-9]+' \
                | awk -F':' '{printf "| #%s | — | (jq missing) |\n", $2}')
            pr_count=$(printf '%s\n' "$pr_table" | grep -c . || true)
        fi
    fi
fi

done_block=""
done_skipped=0
if [ -n "$JIRA_CMD" ]; then
    if [ -z "$next_day" ]; then
        done_skipped=1
    else
        done_jql="status CHANGED TO Done DURING (\"$today\", \"$next_day\")"
        [ -n "${JIRA_PROJECT_KEY:-}" ] && done_jql="project = $JIRA_PROJECT_KEY AND $done_jql"
        if done_raw=$("${JIRA_ARGV[@]}" list --jql "$done_jql" --limit "$JIRA_LIMIT" 2>/dev/null); then
            done_block=$(printf '%s\n' "$done_raw" | awk -F'\t' -v prs="$(printf '%s' "$pr_table" | tr '\n' '\t')" '
                BEGIN {
                    n = split(prs, row, "\t")
                    for (i = 1; i <= n; i++) {
                        m = split(row[i], f, "|")
                        if (m < 4) continue
                        k = f[3]; p = f[2]
                        gsub(/^ +| +$/, "", k); gsub(/^ +| +$/, "", p)
                        if (!(k in pr)) pr[k] = p
                    }
                }
                NF >= 3 && $1 != "KEY" { printf "- %s — %s — %s%s\n", $1, $2, $4, ($1 in pr) ? " — PR " pr[$1] : "" }
            ')
        else
            jira_ok=0
            echo "WARNING: briefing: jira 'Done' query failed — counts may be incomplete" >&2
        fi
    fi
fi

pr_map=""
pr_cap=500
if [ "$briefing_forge" = "github" ]; then
    if ! command -v "${GH_CMD%% *}" >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
        pr_map_ok=0
    elif all_json=$($GH_CMD pr list --state all --limit "$pr_cap" --json number,state,headRefName,title 2>/dev/null); then
        pr_map=$(printf '%s' "$all_json" | jq -r '.[] | "\(.state)\t\(.headRefName)\t\(.number)"' 2>/dev/null) ||
            { pr_map=""; pr_map_ok=0; }
    else
        pr_map_ok=0
        echo "WARNING: briefing: gh PR-state query failed — stale + PR correlation skipped" >&2
    fi
fi

pr_capped=0; open_branches=""; open_ok=1
if [ "$briefing_forge" = "github" ] && [ "$pr_map_ok" -eq 1 ]; then
    # swallow-ok: a failed count reads as not capped only when the list itself parsed above
    [ "$(printf '%s' "$all_json" | jq 'length' 2>/dev/null || echo 0)" -ge "$pr_cap" ] && pr_capped=1
    # swallow-ok: a failed open-PR read sets open_ok=0 and the remote rows are skipped
    if open_json=$($GH_CMD pr list --state open --limit "$pr_cap" --json headRefName 2>/dev/null) &&
        open_branches=$(printf '%s' "$open_json" | jq -r '.[].headRefName' 2>/dev/null); then
        # swallow-ok: a failed count reads as not capped only when the list itself parsed above
        if [ "$(printf '%s' "$open_json" | jq 'length' 2>/dev/null || echo 0)" -ge "$pr_cap" ]; then
            open_branches=""; open_ok=0
            echo "WARNING: briefing: gh open-PR list hit its cap — remote stale rows skipped" >&2
        fi
    else
        open_branches=""; open_ok=0
        echo "WARNING: briefing: gh open-PR query failed — remote stale rows skipped" >&2
    fi
fi

wt_porcelain=$($GIT_CMD -C "$repo_root" worktree list --porcelain 2>/dev/null || true)
wt_branches=$(printf '%s\n' "$wt_porcelain" | awk '/^branch /{sub("refs/heads/","",$2); print $2}')

inprogress_raw=""
if [ -n "$JIRA_CMD" ]; then
    if ! inprogress_raw=$("${JIRA_ARGV[@]}" list --status 'In Progress' --limit "$JIRA_LIMIT" 2>/dev/null); then
        jira_ok=0; inprogress_raw=""
        echo "WARNING: briefing: jira 'In Progress' query failed — counts may be incomplete" >&2
    fi
fi

cur_branch=$($GIT_CMD -C "$repo_root" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")
stale_rows=""
while IFS= read -r br; do
    [ -z "$br" ] && continue
    [ "$br" = "main" ] && continue
    [ "$br" = "$cur_branch" ] && continue
    merged_pr=$(awk -F'\t' -v b="$br" 'tolower($2)==tolower(b) && $1=="MERGED"{print $3; exit}' <<<"$pr_map")
    if [ -n "$merged_pr" ]; then
        stale_rows="$stale_rows| \`$br\` | worktree | PR #$merged_pr MERGED | prune |"$'\n'
    fi
done <<EOF_WT
$wt_branches
EOF_WT

stale_days="${STALE_BRANCH_DAYS:-7}"
case "$stale_days" in ''|*[!0-9]*) stale_days=7 ;; esac
stale_days=$((10#$stale_days))
remote_scanned=0; stale_odd=0; fetch_note=""
if [ "$briefing_forge" = "github" ] && [ "$pr_map_ok" -eq 1 ] && [ "$open_ok" -eq 1 ]; then
    remote_scanned=1
    now_epoch=$(date +%s)
    stale_cutoff=$((now_epoch - stale_days * 86400))
    default_name="${default_ref#refs/heads/}"; default_name="${default_name#refs/remotes/origin/}"
    while IFS=$'\t' read -r _ref _ts; do
        [ -n "$_ref" ] && [ -n "$_ts" ] || continue
        rb="${_ref#refs/remotes/origin/}"
        case "$rb" in HEAD|main|"$default_name") continue ;; esac
        [ "$_ts" -le "$stale_cutoff" ] || continue
        grep -qixF -- "$rb" <<<"$open_branches" && continue
        _pr=$(printf '%s\n' "$pr_map" | awk -F'\t' -v b="$rb" '
            tolower($2) == tolower(b) { if ($1 == "OPEN") o = 1; else if ($1 == "MERGED" && !m) m = $3; else if ($1 == "CLOSED" && !c) c = $3 }
            END { if (o) print "OPEN"; else if (m) print "MERGED " m; else if (c) print "CLOSED " c; else print "none" }')
        [ "$_pr" = "OPEN" ] && continue
        case "$rb" in *[!A-Za-z0-9._/+@=-]*) stale_odd=$((stale_odd + 1)); continue ;; esac
        if [ "$_pr" = "none" ] && [ "$pr_capped" -eq 1 ]; then
            stale_rows="$stale_rows| \`origin/$rb\` | remote | PR unknown (list capped) | check the PR first |"$'\n'
            continue
        fi
        if [ "$_pr" = "none" ]; then _state="no PR"; else _state="PR #${_pr#* } ${_pr%% *}"; fi
        stale_rows="$stale_rows| \`origin/$rb\` | remote | $_state | \`git push origin --delete $rb\` |"$'\n'
    done < <($GIT_CMD -C "$repo_root" for-each-ref --sort=committerdate --format='%(refname)%09%(committerdate:unix)' refs/remotes/origin 2>/dev/null)
    # swallow-ok: no common dir leaves FETCH_HEAD unfound, so the age reads unknown
    _gcd=$($GIT_CMD -C "$repo_root" rev-parse --git-common-dir 2>/dev/null || echo "")
    case "$_gcd" in /*) ;; *) _gcd="$repo_root/$_gcd" ;; esac
    fetch_note="unknown (no FETCH_HEAD in this clone)"
    # swallow-ok: an unreadable FETCH_HEAD time leaves the age unknown
    if [ -f "$_gcd/FETCH_HEAD" ] && _fm=$(stat -c %Y "$_gcd/FETCH_HEAD" 2>/dev/null || stat -f %m "$_gcd/FETCH_HEAD" 2>/dev/null); then # gnu-ok: BSD stat -f is the fallback
        _age=$((now_epoch - _fm))
        if [ "$_age" -lt 5400 ]; then fetch_note="$((_age / 60)) min ago (FETCH_HEAD)"
        elif [ "$_age" -lt 172800 ]; then fetch_note="$((_age / 3600)) h ago (FETCH_HEAD)"
        else fetch_note="$((_age / 86400)) d ago (FETCH_HEAD)"; fi
    fi
fi

spend_ok=0; spend_bank=""; spend_bank_reset=""; spend_api=""; spend_api_floor=""
if command -v jq >/dev/null 2>&1; then
    spend_argv=()
    if [ "${MORNING_SHIFT_SPEND_CMD+set}" = set ]; then
        if [ -n "$MORNING_SHIFT_SPEND_CMD" ]; then read -r -a spend_argv <<<"$MORNING_SHIFT_SPEND_CMD"; fi
    elif [ -f "$SCRIPT_DIR/../api-lane/shift-spend.mjs" ] && command -v node >/dev/null 2>&1; then
        spend_argv=(node "$SCRIPT_DIR/../api-lane/shift-spend.mjs")
    fi
    if [ ${#spend_argv[@]} -gt 0 ]; then
        spend_until=$(date -u +%Y-%m-%dT%H:%M:%SZ)
        # swallow-ok: no 24h-ago form (GNU or BSD date) leaves spend_since empty, so spend_ok stays 0 and the line reads not available
        spend_since=$(date -u -d '24 hours ago' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-24H +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo "")
        # swallow-ok: a failed reader leaves spend_ok 0, so the line reads not available
        if [ -n "$spend_since" ] && spend_json=$("${spend_argv[@]}" --since "$spend_since" --until "$spend_until" 2>/dev/null); then
            # swallow-ok: an unparseable record leaves the row empty, so spend_ok stays 0 and the line reads not available
            spend_row=$(printf '%s' "$spend_json" | jq -r '
                [ (.fields.claude_bank | select(.status == "ok") | ((.seven_day.delta * 10 | round) / 10)) // "",
                  (.fields.claude_bank | select(.status == "ok") | .seven_day.resets | select(. > 0)) // "",
                  (.fields.api_cost | select(.status == "ok") | .value) // "",
                  (.fields.api_cost | select(.status == "ok" and .partial == true) | "yes") // ""
                ] | map(tostring) | join("|")' 2>/dev/null) || spend_row=""
            IFS='|' read -r spend_bank spend_bank_reset spend_api spend_api_floor <<<"$spend_row"
            [ -n "$spend_api" ] && spend_api=$(awk -v v="$spend_api" 'BEGIN { printf "%.2f", v }')
            if [ -n "$spend_bank" ] || [ -n "$spend_api" ]; then spend_ok=1; fi
        fi
    fi
fi

waiting_dir=""
# swallow-ok: no resolvable root leaves waiting_dir empty, so workers_ok stays 0 and the lines read not available
if [ "${MORNING_WAITING_DIR+set}" = set ]; then waiting_dir="$MORNING_WAITING_DIR"; else waiting_dir=$(handover_root 2>/dev/null || echo ""); fi
workers_ok=0; go_count=0; go_oldest=""; q_count=0; q_oldest=""
if [ -n "$waiting_dir" ] && [ -d "$waiting_dir" ]; then
    while IFS=$'\t' read -r _marker _hhmm; do
        [ -n "$_marker" ] || continue
        workers_ok=1
        case "$_marker" in
            READY)            go_count=$((go_count+1)); if [ -z "$go_oldest" ] || [[ "$_hhmm" < "$go_oldest" ]]; then go_oldest="$_hhmm"; fi ;;
            BLOCKED|FINDING)  q_count=$((q_count+1));  if [ -z "$q_oldest" ] || [[ "$_hhmm" < "$q_oldest" ]]; then q_oldest="$_hhmm"; fi ;;
        esac
    done < <(find "$waiting_dir" -maxdepth 4 -type f -name '*.md' ! -name 'morning-report-*' -mtime -3 2>/dev/null | while IFS= read -r _doc; do # gnu-ok: BSD find has -maxdepth and -mtime
        # swallow-ok: a doc whose mtime cannot be read is skipped, so workers_ok stays 0 unless another doc reads
        _epoch=$(stat -c %Y "$_doc" 2>/dev/null || stat -f %m "$_doc" 2>/dev/null) || continue # gnu-ok: BSD stat -f is the fallback
        # swallow-ok: a doc whose day cannot be formed is skipped, as above
        _day=$(date -d "@$_epoch" +%F 2>/dev/null || date -r "$_epoch" +%F 2>/dev/null) || continue # gnu-ok: BSD date -r is the fallback
        awk -v day="$_day" '/^- [0-9][0-9]:[0-9][0-9] (LIVE|FINDING|RESOLVED|READY|BLOCKED|HALTED|WRAPPED|PARKED-(BANK|USAGE)|RESUMED)/ { m = $3; sub(/[^A-Z-].*/, "", m); t = $2 }
             END { if (m != "") printf "%s\t%s %s\n", m, day, t }' "$_doc" 2>/dev/null
    done)
fi

ci_ok=0; ci_approved=0; ci_changes=0; ci_failing=0; ci_seen=0; ci_oldest=""; ci_cap=100
if [ "$briefing_forge" = "github" ] && command -v "${GH_CMD%% *}" >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    # swallow-ok: a failed gh read leaves ci_ok 0, so the line reads not available
    if open_json=$($GH_CMD pr list --state open --limit "$ci_cap" --json number,reviewDecision,statusCheckRollup,createdAt 2>/dev/null) &&
        ci_row=$(printf '%s' "$open_json" | jq -r '
            def failing: any(.statusCheckRollup[]?; ((.conclusion // .state // "") | IN("FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE")));
            [ ([.[] | select(.reviewDecision == "APPROVED")] | length),
              ([.[] | select(.reviewDecision == "CHANGES_REQUESTED")] | length),
              ([.[] | select(failing)] | length),
              length,
              (if length > 0 then (map(.createdAt) | min | .[0:10]) else "" end) ] | @tsv' 2>/dev/null); then
        IFS=$'\t' read -r ci_approved ci_changes ci_failing ci_seen ci_oldest <<<"$ci_row"
        ci_ok=1
    fi
fi

release_parts=""; rel_cap=1000
roadmap_reader="$SCRIPT_DIR/../config-ui/roadmap.ts"
if [ "$no_tracker" -eq 0 ] && [ -f "$roadmap_reader" ] && { [ -n "${JIRA_PROJECT_KEY:-}" ] || [ "$himmel_checkout" -eq 1 ]; }; then
    # shellcheck disable=SC2016  # a bun program: the template literals are its own
    # swallow-ok: an unread mirror leaves release_parts empty, and the capped Jira query below is the fallback
    release_parts=$(ROADMAP_READER="$roadmap_reader" "${BRIEFING_BUN:-bun}" -e 'const { dirname, join } = await import("node:path"), { readFileSync } = await import("node:fs");
const reader = process.env.ROADMAP_READER, { readRoadmap } = await import(reader), { jiraMirrorDir } = await import(join(dirname(reader), "tracker-sources.ts"));
const dir = jiraMirrorDir(process.env), key = process.env.JIRA_PROJECT_KEY || "HIMMEL";
const r = readRoadmap({ mirrorDir: dir, projects: [{ key, dir }], workers: { state: "absent" } });
let names = ""; try { names = readFileSync(dir + ".versions.tsv", "utf8"); } catch {}
const archived = new Set(names.split(/\r?\n/).map((l) => l.split("\t")).filter((f) => f[3] === "true").map((f) => f[0]));
const rows = (r.releaseUnknown ? [] : r.versions).map((v) => ({ v, total: Object.values(v.counts).reduce((a, b) => a + b, 0) }))
  .filter(({ v, total }) => !v.rel && !archived.has(v.n) && total > 0).slice(0, 3);
if (rows.length) console.log(rows.map(({ v, total }) => `${v.n} **${v.counts.done}**/${total} done`).join(" · ") + ` (Jira mirror${r.mirror.newest ? `, newest change ${r.mirror.newest.slice(0, 10)}` : ""})`);' 2>/dev/null) || release_parts=""
fi
# swallow-ok: a failed versions read leaves release_parts empty, so the line reads not available
if [ -z "$release_parts" ] && [ -n "$JIRA_CMD" ] && [ "$jira_ok" -eq 1 ] && vers_raw=$("${JIRA_ARGV[@]}" versions 2>/dev/null); then
    rel_versions=$(printf '%s\n' "$vers_raw" | awk -F'\t' '$2 == "false" && $4 == "false" && $1 != "" && $1 !~ /["\\]/ && n < 3 { print $1; n++ }')
    while IFS= read -r _ver; do
        [ -n "$_ver" ] || continue
        _jql="fixVersion = \"$_ver\""
        [ -n "${JIRA_PROJECT_KEY:-}" ] && _jql="project = $JIRA_PROJECT_KEY AND $_jql"
        # swallow-ok: a failed read skips this version, and no version left reads not available
        _rows=$("${JIRA_ARGV[@]}" list --jql "$_jql" --limit "$rel_cap" 2>/dev/null) || continue
        _counts=$(printf '%s\n' "$_rows" | awk -F'\t' 'NF >= 3 && $1 != "KEY" { t++; if ($3 == "Done" || $3 == "Closed") d++ } END { print d + 0, t + 0 }')
        _done=${_counts% *}; _total=${_counts#* }
        [ "$_total" -gt 0 ] || continue
        [ "$_total" -ge "$rel_cap" ] && _total="$_total+"
        release_parts="${release_parts:+$release_parts · }$_ver **$_done**/$_total done"
    done <<EOF_VER
$rel_versions
EOF_VER
fi

shifts_ok=0; shifts_json="[]"; shifts_n=0; shifts_why=""; ledger_new=""; ledger=""
shifts_file=""
if [ "${SHIFTS_FILE+set}" = set ]; then
    shifts_file="$SHIFTS_FILE"
elif _sroot=$(handover_root 2>/dev/null) && [ -n "$_sroot" ]; then # swallow-ok: no root means no record; the report says "not available (no shift record is configured)"
    shifts_file="$_sroot/shifts.jsonl"
fi
if [ -z "$shifts_file" ]; then
    shifts_why="no shift record is configured"
elif ! command -v jq >/dev/null 2>&1; then
    shifts_why="jq is not installed"
else
    shift_helper=()
    if [ "${MORNING_SHIFT_CMD+set}" = set ]; then
        if [ -n "$MORNING_SHIFT_CMD" ]; then read -r -a shift_helper <<<"$MORNING_SHIFT_CMD"; fi
    elif [ -f "$SCRIPT_DIR/../config-ui/shift-cli.ts" ] && command -v bun >/dev/null 2>&1; then
        shift_helper=(bun "$SCRIPT_DIR/../config-ui/shift-cli.ts")
    fi
    if [ ${#shift_helper[@]} -gt 0 ] && [ "$DRY_RUN" -eq 0 ]; then
        # swallow-ok: a failed helper leaves the record as it is, and the report reads what was already written
        helper_rc=0
        helper_err=$(SHIFTS_FILE="$shifts_file" "${shift_helper[@]}" 2>&1 >/dev/null) || helper_rc=$?
        if [ "$helper_rc" -ne 0 ]; then
            helper_why="exit $helper_rc"
            [ -n "$helper_err" ] && helper_why="$helper_why: ${helper_err%%$'\n'*}"
            echo "WARNING: briefing: the shift helper failed ($helper_why) — the shift record may be missing the newest shift" >&2
        fi
    fi
    if [ ! -f "$shifts_file" ]; then
        shifts_why="no shifts.jsonl yet"
    else
        ledger="${shifts_file%.jsonl}.reported.tsv"
        [ "$ledger" = "$shifts_file" ] && ledger="$shifts_file.reported.tsv"
        # swallow-ok: an unreadable record leaves no ids, and the section reads not available
        all_ids=$(jq -r '.id // empty' "$shifts_file" 2>/dev/null | awk '!seen[$0]++') || all_ids=""
        ledger_latest=""
        ledger_new=""
        [ -f "$ledger" ] && ledger_latest=$(cut -f2 "$ledger" | sort | tail -1)
        counted=""
        [ -f "$ledger" ] && counted=$(awk -F'\t' -v d="$today" '$2 == d { print $1 }' "$ledger")
        if [ -z "$ledger_latest" ] || ! [[ "$today" < "$ledger_latest" ]]; then
            while IFS= read -r _id; do
                [ -n "$_id" ] || continue
                if [ -f "$ledger" ] && awk -F'\t' -v id="$_id" '$1 == id { f = 1 } END { exit !f }' "$ledger"; then continue; fi
                counted="${counted:+$counted$'\n'}$_id"
                ledger_new="${ledger_new}$_id"$'\t'"$today"$'\n'
            done <<<"$all_ids"
        fi
        ids_json=$(printf '%s\n' "$counted" | jq -R 'select(. != "")' | jq -sc '.')
        # swallow-ok: an unparseable record leaves no shifts, and the section reads not available
        if shifts_json=$(jq -sc --argjson ids "$ids_json" '[ .[] | select(.id as $i | $ids | index($i)) ] | unique_by(.id) | sort_by(.opened)' "$shifts_file" 2>/dev/null); then
            shifts_ok=1
            shifts_n=$(jq 'length' <<<"$shifts_json")
        else
            shifts_json="[]"; shifts_why="shifts.jsonl could not be read"
        fi
    fi
fi

# shellcheck disable=SC2016 # a jq program: $t, $e and $o are jq variables, not shell ones
jq_ep='def ep: capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2})(:(?<s>[0-9]{2}))?(?<z>Z|[+-][0-9]{2}:[0-9]{2})?$") as $m
    | (($m.d + ":" + ($m.s // "00") + "Z") | fromdateiso8601) as $e | ($m.z // "Z") as $o
    | if $o == "Z" then $e
      else ((($o[1:3] | sub("^0"; "") | if . == "" then 0 else tonumber end) * 3600) + (($o[4:6] | sub("^0"; "") | if . == "" then 0 else tonumber end) * 60)) as $s
        | if $o[0:1] == "+" then $e - $s else $e + $s end end;'

shift_pr_json=""
if [ "$shifts_n" -gt 0 ] && [ "$briefing_forge" = "github" ] && command -v "${GH_CMD%% *}" >/dev/null 2>&1; then
    _min_open=$(jq -r 'map(.opened[0:10]) | min' <<<"$shifts_json")
    # swallow-ok: no previous-day form (GNU or BSD date) searches from the opened day itself, still one day wide of the zone
    _from_day=$(date -d "$_min_open - 1 day" +%F 2>/dev/null || date -j -v-1d -f %F "$_min_open" +%F 2>/dev/null || echo "$_min_open")
    # swallow-ok: a failed gh read leaves the PRs-merged cells at not available
    shift_pr_json=$($GH_CMD pr list --state merged --search "merged:>=$_from_day" --limit 500 --json number,title,mergedAt 2>/dev/null) || shift_pr_json=""
    printf '%s' "$shift_pr_json" | jq -e 'type == "array"' >/dev/null 2>&1 || shift_pr_json=""
fi

chiefs_rows=""
if [ "$shifts_n" -gt 0 ]; then
    chiefs_rows=$(jq -r '.[] | .name as $sh | .id as $id | .closed as $closed | .chiefs[]? |
        "| \(.name) | \(.span.start[11:16]) to \((.span.end // $closed)[11:16])\(if .span.approx then " (approx)" else "" end)\(if .span.open then (if .span.end then " (no end mark)" else " (open at the close)" end) else "" end) | \(.prs | length) | \($sh) \($id) |"' <<<"$shifts_json")
fi

waiting_snap=""; waiting_snap_at=""
if [ "$shifts_n" -gt 0 ]; then
    waiting_snap_at=$(jq -r '[ .[] | select(.waiting != null and .why != "idle") ] | last | .closed // empty' <<<"$shifts_json")
    if [ -n "$waiting_snap_at" ]; then
        waiting_snap=$(jq -r '[ .[] | select(.waiting != null and .why != "idle") ] | last | .waiting[]? |
            "  - \(.kind) \(.ticket // "") \(.title) (\(.chief))"' <<<"$shifts_json")
    fi
fi

# swallow-ok: no previous-day form (GNU or BSD date) leaves only the report day in the cost line
prev_day=$(date -d "$today - 1 day" +%F 2>/dev/null || date -j -v-1d -f %F "$today" +%F 2>/dev/null || echo "")
cost_tsv=""
cost_reader="$SCRIPT_DIR/../config-ui/cost.ts"
if [ -f "$cost_reader" ]; then
    # swallow-ok: without jq there are no shift rows, so only the report's own two days are read
    cost_days="$prev_day $today $(jq -r '.[] | .opened[0:10], .closed[0:10]' <<<"$shifts_json" 2>/dev/null | sort -u | tr '\n' ' ')" || cost_days="$prev_day $today"
    # swallow-ok: an unread cost store leaves no rows, and every cost figure reads not available
    cost_tsv=$(COST_READER="$cost_reader" COST_DAYS="$cost_days" "${BRIEFING_BUN:-bun}" -e 'const { readCostAsync } = await import(process.env.COST_READER);
for (const day of new Set(process.env.COST_DAYS.split(/\s+/).filter(Boolean))) {
  const m = await readCostAsync(process.env, day);
  if (m.state !== "ok" || m.usd === null) continue;
  console.log(m.tooHigh ? day + "\tcopied" : [day, m.usd.toFixed(2), m.mark === "unpriced" ? "at least " : ""].join("\t"));
}' 2>/dev/null) || cost_tsv=""
fi
copied_why="copied T3 Code sessions can be counted more than once"
cost_of() { awk -F'\t' -v d="$1" -v b="$2" '$1 == d && $2 != "copied" { printf "%s%s$%s%s on %s", $3, b, $2, b, d }' <<<"$cost_tsv"; }
cost_line=""; copied_days=""
for _d in $prev_day $today; do
    if grep -qxF "$_d"$'\t'copied <<<"$cost_tsv"; then copied_days="${copied_days:+$copied_days and }$_d"; fi
    _c=$(cost_of "$_d" '**')
    [ -n "$_c" ] && cost_line="${cost_line:+$cost_line · }$_c"
done

na5="not available | not available | not available | not available | not available"
shift_rows=""
if [ "$shifts_n" -gt 0 ]; then
    _i=0
    while [ "$_i" -lt "$shifts_n" ]; do
        _row=$(jq -c ".[$_i]" <<<"$shifts_json"); _i=$((_i+1))
        _meta=$(jq -r --argjson prs "${shift_pr_json:-null}" "$jq_ep"'
            (.opened | ep) as $o | (.closed | ep) as $c
            | [ .id, .name, (.opened[5:10] + " " + .opened[11:16] + " to " + .closed[5:10] + " " + .closed[11:16]),
                (.chiefs | length | tostring),
                (if $prs == null then "not available" else ([ $prs[] | (.mergedAt | fromdateiso8601) | select(. >= $o and . < $c) ] | length | tostring) end),
                ($o | todate), ($c | todate) ] | join("|")' <<<"$_row")
        IFS='|' read -r _sid _sname _sspan _schiefs _sprs _ssince _suntil <<<"$_meta"
        _day_cost=""
        while IFS= read -r _d; do
            _c=$(cost_of "$_d" '')
            if [ -z "$_c" ] && grep -qxF "$_d"$'\t'copied <<<"$cost_tsv"; then _c="left out on $_d ($copied_why)"; fi
            [ -n "$_c" ] && _day_cost="${_day_cost:+$_day_cost · }$_c"
        done < <(jq -r '[.opened[0:10], (.closed | select(.[11:16] != "00:00") | .[0:10])] | unique[]' <<<"$_row")
        _cells="$na5"
        if [ ${#spend_argv[@]} -gt 0 ]; then
            # swallow-ok: a failed reader leaves the cells at not available
            if _sj=$("${spend_argv[@]}" --since "$_ssince" --until "$_suntil" 2>/dev/null); then
                # swallow-ok: an unparseable record leaves the cells at not available
                _tsv=$(jq -r '
                    def mark: (.source // "unknown source") | split(":")[0];
                    [ (.fields.claude_bank | if .status == "ok" and (.five_hour.peak != null) then "\(.five_hour.peak)% (\(mark))" else "NA" end),
                      (.fields.codex_tokens | if .status == "ok" then "\(.value) tokens (\(mark))" else "NA" end),
                      (.fields.codex_bank | if .status == "ok" then "\(.value) points (\(mark))" else "NA" end),
                      (.fields.api_cost | if .status == "ok" then "$\(.value)~\(mark)" else "NA" end),
                      (.fields.openrouter | if .status == "ok" then "$\(.value)~\(mark)" else "NA" end)
                    ] | @tsv' <<<"$_sj" 2>/dev/null) || _tsv=""
                if [ -n "$_tsv" ]; then
                    _cells=""
                    while IFS= read -r _c; do
                        case "$_c" in
                            NA) _c="not available" ;;
                            '$'*'~'*) _c="$(awk -v v="${_c#\$}" 'BEGIN { sub(/~.*/, "", v); printf "$%.2f", v }') (${_c#*~})" ;;
                        esac
                        _cells="${_cells:+$_cells | }$_c"
                    done < <(tr '\t' '\n' <<<"$_tsv")
                fi
            fi
        fi
        shift_rows="$shift_rows| $_sname $_sid | $_sspan | $_sprs | $_schiefs | $_cells | ${_day_cost:-not available} |"$'\n'
    done
fi

inprog_count=$(printf '%s\n' "$inprogress_raw" | awk -F'\t' 'NF>=3 && $1!="KEY"{c++} END{print c+0}')
stale_count=$(printf '%s\n' "$stale_rows" | grep -c . || true)
done_count=$(printf '%s\n' "$done_block" | grep -c . || true)

open_prs=$(printf '%s\n' "$pr_map" | awk -F'\t' '$1=="OPEN"{c++} END{print c+0}')

if [ "$briefing_forge" = "github" ] && [ "$pr_map_ok" -eq 1 ]; then
    open_prs_shown="**${open_prs}** open PRs"
    stale_shown="**${stale_count}** stale branches"
else
    open_prs_shown="open PRs unavailable"
    stale_shown="stale worktrees unavailable"
fi
if [ "$no_tracker" -eq 1 ]; then
    tldr_default="${open_prs_shown} · ${stale_shown} · **${commit_count}** commits"
else
    tldr_default="**${inprog_count}** in-flight · ${stale_shown} · **${done_count}** Done · Backlog: on Status"
fi

needs_lines=""
owed_unread=""
owed_reader="$SCRIPT_DIR/../config-ui/board.ts"
if [ -f "$owed_reader" ]; then
    owed_tsv=$("${BRIEFING_BUN:-bun}" -e 'const { readOwed } = await import(process.argv.at(-1)); const o = readOwed(process.env);
if (o.state !== "ok") console.log("UNREAD\t" + o.reason);
else if (o.unread.length) console.log("UNREAD\t" + o.unread.join(", "));
if (o.state === "ok") for (const i of o.items) if (i.actor === "operator") console.log(["ITEM", i.key || "", i.title, i.act].map((s) => String(s).replace(/[\t\n]/g, " ")).join("\t"));' "$owed_reader" 2>/dev/null) \
        || owed_tsv=$'UNREAD\tthe owed reader did not run'
    needs_lines=$(printf '%s\n' "$owed_tsv" | awk -F'\t' '$1=="ITEM"{ printf "Needs you: %s%s (action: %s)\n", ($2 != "" ? $2 " " : ""), $3, $4 }')
    owed_unread=$(awk -F'\t' '$1=="UNREAD"{ print $2; exit }' <<<"$owed_tsv")
fi

owed_line=""
if [ -f "$owed_reader" ]; then
    owed_n=$(awk 'NF { c++ } END { print c + 0 }' <<<"$needs_lines")
    if [ -z "$owed_unread" ]; then owed_line="**$owed_n** item(s) need you"
    elif [ "$owed_n" -gt 0 ]; then owed_line="at least **$owed_n** item(s) need you (not read: $owed_unread)"
    else owed_line="Items that need you: not available ($owed_unread)"; fi
fi

owed_block=$(
    n=1
    if [ -n "$owed_unread" ]; then printf '_What you owe could not be read (%s): this list may be short._\n' "$owed_unread"; fi
    while IFS= read -r l; do
        if [ -n "$l" ]; then printf '%d. %s\n' "$n" "$l"; n=$((n+1)); fi
    done <<< "$needs_lines"
)
order_default=$(
    if [ -n "$owed_block" ]; then printf '%s\n' "$owed_block"; fi
    n=$(printf '%s\n' "$needs_lines" | awk 'NF{c++} END{print c+1}')
    [ "$stale_count" -gt 0 ] && { printf '%d. Prune %s stale branch(es)%s.\n' "$n" "$stale_count" "$(cmd_hint clean)"; n=$((n+1)); }
    [ "$open_prs" -gt 0 ] && { printf '%d. Review/merge %s open PR(s)%s.\n' "$n" "$open_prs" "$(cmd_hint pr-check)"; n=$((n+1)); }
    [ "$inprog_count" -gt 0 ] && { printf '%d. Advance %s In-Progress ticket(s).\n' "$n" "$inprog_count"; n=$((n+1)); }
    :
)
if [ -z "$order_default" ]; then
    if [ "$no_tracker" -eq 1 ]; then order_default="_Nothing waiting on you._"; else order_default="_Nothing in flight._"; fi
fi

tldr_final="$tldr_default"
order_final="$order_default"
llm_status=""
report_rc=0

extract_block() {
    printf '%s\n' "$1" | sed -n "/<<<$2_BEGIN>>>/,/<<<$2_END>>>/p" | sed '1d;$d'
}

if [ "$LLM" -eq 1 ] && [ -n "${CODEX_THREAD_ID:-}" ]; then
    echo "NOTE: skipping --llm under Codex (no nested claude fork); using deterministic heuristics" >&2
    LLM=0
fi

if [ "$LLM" -eq 1 ] && [ "${HIMMEL_BILLED_OK:-}" != 1 ]; then
    echo "WARNING: --llm requires HIMMEL_BILLED_OK=1. Writing the plain report." >&2
    llm_status="unarmed"
    report_rc=2
    LLM=0
fi

if [ "$LLM" -eq 1 ]; then
    llm_prompt="You are enriching a daily engineering Morning Report. Below is the
deterministic report body. Produce ONLY two blocks, each wrapped EXACTLY in
its sentinel lines and nothing else outside them:

<<<TLDR_BEGIN>>>
3-5 bullet TL;DR of the most important state
<<<TLDR_END>>>
<<<ORDER_BEGIN>>>
a numbered suggested order of what to do next
<<<ORDER_END>>>

--- REPORT BODY ---
In-flight: ${inprog_count}; stale: ${stale_count}; Done: ${done_count}
In-Progress:
${inprogress_raw}"
    if ! llm_settings=$(bash "$(dirname "${BASH_SOURCE[0]}")/../lanes/profile-settings.sh" bare); then
        llm_status="unresolved"
        echo "WARNING: --llm plugin profile 'bare' did not resolve; using heuristic" >&2
    elif ! verdict=$(bash "$SCRIPT_DIR/../lib/usage-preflight.sh" </dev/null) || [ "$verdict" != PROCEED ]; then
        llm_status="skipped"
        echo "WARNING: skipping --llm because the usage check did not approve the call" >&2
    # launch-guard-ok: unattended text summary (stdin /dev/null, output captured)
    elif llm_out=$("$CLAUDE_CMD" -p --settings "$llm_settings" --model "$LLM_MODEL" --permission-mode dontAsk --tools "" \
        --max-turns 1 --output-format json "$llm_prompt" </dev/null 2>/dev/null |
        jq -ers 'select(length == 1) | .[0] | select(.is_error != true) | .result | strings' 2>/dev/null); then
        llm_status="ok"
        t=$(extract_block "$llm_out" TLDR);    if [ -n "$t" ]; then tldr_final="$t"; else echo "WARNING: --llm TLDR block empty; using heuristic" >&2; fi
        o=$(extract_block "$llm_out" ORDER);   if [ -n "$o" ]; then order_final=$(if [ -n "$owed_block" ]; then printf '%s\n' "$owed_block"; fi; printf '%s\n' "$o"); else echo "WARNING: --llm ORDER block empty; using heuristic" >&2; fi
    else
        llm_status="failed"
        echo "WARNING: --llm: '$CLAUDE_CMD' failed; using deterministic heuristics" >&2
    fi
fi

# shellcheck disable=SC2016  # the jq programs: $d, $nc and the rest are jq variables, not shell ones
fr_shape_jq='(.window | type == "object" and (.start | type == "string") and (.end | type == "string"))
    and (.classes | type == "array") and (.routing | type == "array") and (.totals | type == "object")
    and all(.classes[]; type == "object" and has("class") and has("kind") and has("rows") and has("workers") and has("recurring"))'
# shellcheck disable=SC2016
fr_table_jq='def cell: tostring | gsub("\\|"; "\\|") | gsub("\n"; " ");
    . as $d | ($d.classes | length) as $nc
    | ($d.classes | map(.rows) | add // 0) as $sumrows
    | ((($d.totals.classes // 0) - $nc) | if . < 0 then 0 else . end) as $ntraj
    | ((($d.totals.rows // 0) - $sumrows) | if . < 0 then 0 else . end) as $trows
    | ($d.routing | length) as $nr
    | "Digest window (its own 24 h, not the report day): \($d.window.start) to \($d.window.end)", "",
      "**\($nc)** classes over **\($sumrows)** rows by **\($d.totals.workers // 0)** workers"
        + (if $ntraj > 0 then ", and \($ntraj) trajectory signals (not listed) over \($trows) rows" else "" end), "",
      "| Class | Kind | Rows | Workers | New or recurring | Route |", "|---|---|---|---|---|---|",
      ($d.classes[:10][] | "| \(.class | cell) | \(.kind | cell) | \(.rows) | \(.workers) | \(if .recurring then "recurring" else "new" end) | \((.route // "none") | cell) |"),
      (if $nc > 10 then "", "and \($nc - 10) more classes" else empty end), "",
      "Routing (\($nr)):", "",
      ($d.routing[:10][] | "- \((.decision // "?") | cell) \((.class // "?") | cell)\(if .ticket then " " + (.ticket | tostring) else "" end) (\(.workers // 0) workers)"),
      (if $nr > 10 then "- and \($nr - 10) more" else empty end),
      (if $nr == 0 then "- none" else empty end)'
failure_review_body() {
    local md="$1" js="$2" day="$3" why="" table=""
    if [ -f "$js" ]; then
        if ! command -v jq >/dev/null 2>&1; then why="jq is not installed"
        elif ! jq -e . "$js" >/dev/null 2>&1; then why="the file is not valid JSON"
        elif ! jq -e 'type == "object"' "$js" >/dev/null 2>&1; then why="a required field is missing"
        elif ! jq -e '(has("schema_version") | not) or .schema_version == 1' "$js" >/dev/null 2>&1; then
            why="schema_version $(jq -c '.schema_version' "$js") is not the supported 1"
        elif ! jq -e "$fr_shape_jq" "$js" >/dev/null 2>&1; then why="a required field is missing"
        # swallow-ok: a table jq cannot build is not used, and the section says why and falls back to the raw digest
        elif ! table=$(jq -r "$fr_table_jq" "$js" 2>/dev/null); then why="the table could not be built from it"
        fi
        if [ -z "$why" ]; then printf '%s\n' "$table"; return 0; fi
        printf '_The failure review JSON was not used: %s._\n\n' "$why"
    fi
    if [ -f "$md" ]; then
        printf '<details>\n<summary>raw digest</summary>\n\n'
        sed -e '/^## Failure review$/d' -e 's/^### /#### /' "$md" | sed '/./,$!d'
        printf '\n</details>\n'
    else
        printf '_No failure review digest for %s (scripts/eval/worker-digest/failure-review-cadence.sh)._\n' "$day"
    fi
}

clip_funnel_tool="$SCRIPT_DIR/../../marketplace/plugins/obsidian-triage/tools/clip-funnel.mjs"
if [ "${CLIP_FUNNEL_VAULT+set}" = set ]; then
    clip_funnel_vault="$CLIP_FUNNEL_VAULT"
else
    clip_funnel_vault="${OBSIDIAN_VAULT_PATH:-${HOME:-}/Documents/luna}"
    [ -d "$clip_funnel_vault/.obsidian" ] || clip_funnel_vault=""
fi
# shellcheck disable=SC2016  # the jq program: $k and $last are jq variables, not shell ones
clip_funnel_jq='def flag($k; $last): if (.stalled | index($k)) then " — ⚠️ no movement in \(.window_days) days" + (if $last then " (last \($last))" else " (none yet)" end) else "" end;
    "The \(.window_days) days to \(.as_of); counts from the vault, nothing written.", "",
    "- Taken in: **\(.intake.clips)** clips (**\(.intake.moved_in_window)** in the last \(.window_days) days)" + flag("intake"; .intake.last),
    "- Archived: **\(.intake.archived)** clips (left out of taken in and cited)",
    "- Cited by a synthesis page: **\(.cited.clips)** of \(.intake.clips) (**\(.cited.share * 100 | round)%**)" + flag("cited"; .cited.last),
    "- Subject pages: **\(.subjects.created)** created, **\(.subjects.extended)** extended" + flag("subjects"; .subjects.last),
    "- Daily actions: **\(.actions.open)** open, **\(.actions.applied)** applied" + flag("actions"; .actions.last),
    "- Waiting on media: **\(.media.waiting)** clips" + flag("media"; .media.last)'
clip_funnel_body() {
    local json body
    if ! command -v node >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
        printf '_Clip funnel not available (node and jq are required)._\n'
    # swallow-ok: a failed read or render is reported in the block as not available, never as a zero count
    elif ! json=$(node "$clip_funnel_tool" --vault "$1" --as-of "$2" 2>/dev/null) || ! body=$(printf '%s\n' "$json" | jq -r "$clip_funnel_jq" 2>/dev/null); then
        printf '_Clip funnel not available (the funnel read failed)._\n'
    else
        printf '%s\n' "$body"
    fi
}

written_at=$(date +%Y-%m-%dT%H:%M:%S%z)
written_at="${written_at%??}:${written_at: -2}"

briefing=$(
    cat <<EOF
# 🌅 Morning Report — $today

> Auto-generated by \`scripts/handover/generate-morning-briefing.sh\`.
> Source markers: $since_marker,
> \`--since-date $SINCE_DATE\`. Point-in-time snapshot — continuity is a session's job.
>
> The tiles, Completed and Chiefs cover $today 00:00 to ${next_day:-the next midnight} 00:00. Spend per shift covers each shift over its own [opened, closed).
> Day starts: $zone_label · change on Configure.
> Written: $written_at

EOF
    jira_down=0
    [ "$jira_ok" -eq 0 ] && [ "$no_tracker" -eq 0 ] && jira_down=1
    if [ "$jira_down" -eq 1 ] || [ "$pr_map_ok" -eq 0 ]; then
        printf '> ⚠️ '
        [ "$jira_down" -eq 1 ] && printf 'jira unavailable — In-flight / Done counts are INCOMPLETE. '
        [ "$pr_map_ok" -eq 0 ] && printf 'gh PR state unavailable — Stale + PR correlation SKIPPED. '
        printf '\n\n'
    fi
    printf '## ✅ What shipped\n\n'
    if [ "$done_skipped" -eq 1 ]; then done_shown="not available (no day window to query)"
    elif [ "$jira_ok" -eq 1 ]; then done_shown="**$done_count**"
    elif [ "$no_tracker" -eq 1 ]; then done_shown="not available (no Jira tracker)"
    else done_shown="not available (jira unavailable)"; fi
    if [ "$pr_count_ok" -eq 1 ] && [ "$pr_count" != "unknown" ]; then pr_shown="**$pr_count**"; else pr_shown="not available"; fi
    printf '%s PRs merged to main · **%s** commits · %s Done that day. Detail: Completed, below.\n\n' \
        "$pr_shown" "$commit_count" "$done_shown"
    printf '## ⏳ What waits on you\n\n'
    [ -n "$owed_line" ] && printf -- '- %s\n' "$owed_line"
    if [ "$briefing_forge" = "github" ] && [ "$pr_map_ok" -eq 1 ]; then
        printf -- '- **%s** open PR(s) to review/merge%s\n' "$open_prs" "$(cmd_hint pr-check)"
        printf -- '- **%s** stale branch(es) to prune%s\n' "$stale_count" "$(cmd_hint clean)"
    elif [ "$briefing_forge" != "github" ]; then
        printf -- '- Open PRs: not available (no GitHub forge for this project)\n'
        printf -- '- Stale worktrees: not available (no GitHub forge for this project)\n'
    else
        printf -- '- Open PRs: not available (gh PR state unavailable)\n'
        printf -- '- Stale worktrees: not available (gh PR state unavailable)\n'
    fi
    if [ "$workers_ok" -eq 0 ] && [ "$ci_ok" -eq 0 ]; then
        printf -- '- Approvals, CI and review state, worker questions: not available (the generator reads no input for them)\n\n'
    else
        if [ "$workers_ok" -eq 1 ]; then
            printf -- '- **%s** worker(s) awaiting your GO%s\n' "$go_count" "${go_oldest:+ (oldest bullet ${go_oldest#* }, doc last written ${go_oldest% *})}"
            printf -- '- **%s** worker question(s)%s\n' "$q_count" "${q_oldest:+ (oldest bullet ${q_oldest#* }, doc last written ${q_oldest% *})}"
        else
            printf -- '- Worker questions and GOs: not available (no worker handover doc found)\n'
        fi
        if [ "$ci_ok" -eq 1 ]; then
            printf -- '- CI and review state: **%s** approved, **%s** changes requested, **%s** with failing checks%s%s\n' \
                "$ci_approved" "$ci_changes" "$ci_failing" "${ci_oldest:+ (oldest open PR since $ci_oldest)}" \
                "$([ "$ci_seen" -ge "$ci_cap" ] && printf ' (first %s open PRs only)' "$ci_cap")"
        else
            printf -- '- CI and review state: not available (gh open-PR state unavailable)\n'
        fi
        printf '\n'
    fi
    printf '## 💸 What it spent\n\n'
    if [ "$spend_ok" -eq 1 ]; then
        spend_parts=""
        if [ -n "$spend_bank" ]; then
            spend_parts="weekly usage **+$spend_bank** points${spend_bank_reset:+ (a reset inside the shift: an estimate)}"
        fi
        if [ -n "$spend_api" ]; then
            spend_parts="${spend_parts:+$spend_parts · }API lane **${spend_api_floor:+at least }\$$spend_api**"
        fi
        printf -- '- Claude usage of the shift (last 24h): %s\n' "$spend_parts"
    else
        printf -- '- Claude usage of the shift: not available (the generator reads no usage input)\n'
    fi
    if [ -n "$cost_line" ]; then
        printf -- '- Cost at list prices (the Cost page figure, as stored when this was written): %s\n' "$cost_line${copied_days:+ · left out for $copied_days, because $copied_why}"
    elif [ -n "$copied_days" ]; then
        printf -- '- Cost at list prices: left out for %s, because %s\n' "$copied_days" "$copied_why"
    else
        printf -- '- Cost at list prices: not available (the usage store has no priced row for %s)\n' "${prev_day:+$prev_day or }$today"
    fi
    case "$llm_status" in
        (ok)         printf -- '- This report: one bounded %s turn (--llm)\n\n' "$LLM_MODEL" ;;
        (failed)     printf -- '- This report: one %s turn (--llm) failed; heuristic used\n\n' "$LLM_MODEL" ;;
        (unarmed)    printf -- '- This report: no Claude turn (no billing opt-in)\n\n' ;;
        (skipped)    printf -- '- This report: no Claude turn (usage check did not approve the call)\n\n' ;;
        (unresolved) printf -- '- This report: no Claude turn (--llm plugin profile did not resolve)\n\n' ;;
        (*)          printf -- '- This report: no Claude usage (default run)\n\n' ;;
    esac
    printf '## ▶️ What runs next\n\n'
    if [ "$jira_ok" -eq 1 ]; then
        printf -- '- **%s** In-Progress ticket(s) in flight. Detail: In-flight WIP, below\n' "$inprog_count"
    elif [ "$no_tracker" -eq 1 ]; then
        printf -- '- In-Progress tickets: not available (no Jira tracker)\n'
    else
        printf -- '- In-Progress tickets: not available (jira unavailable)\n'
    fi
    if [ -n "$release_parts" ]; then
        printf -- '- Release progress: %s\n' "$release_parts"
    else
        printf -- '- Release progress: not available (the generator reads no release input)\n'
    fi
    printf -- '- Next step: %s\n\n' "$(awk 'NF && !/^_What you owe could not be read/{print; exit}' <<<"$order_final")"
    printf '## 👥 Chiefs\n\n'
    if [ "$shifts_n" -gt 0 ]; then
        printf '| Chief | Span | PRs merged | Shift |\n|---|---|---|---|\n%s\n\n' "$chiefs_rows"
    elif [ "$shifts_ok" -eq 1 ]; then
        printf '_No shift was counted in this report._\n\n'
    else
        printf -- '- Shifts: not available (%s)\n\n' "$shifts_why"
    fi
    printf '## 💸 Spend per shift\n\n'
    if [ "$shifts_n" -gt 0 ]; then
        printf '| Shift | Span | PRs merged | Chiefs | Claude usage | Codex tokens | Codex usage | API $ | OpenRouter $ | Cost of its days |\n|---|---|---|---|---|---|---|---|---|---|\n%s\n' "$shift_rows"
        printf 'Each cell names its source in brackets and no column is a sum of another. A source that gave no figure reads not available.\n'
        printf 'Cost of its days is the Cost page figure for each whole day the shift touches, not the shift alone: the usage store keeps days, not hours.\n'
        if [ -n "$waiting_snap_at" ]; then
            printf '\nWaiting at the %s cut (the Shift page rows, snapshotted then):\n%s\n' "$waiting_snap_at" "${waiting_snap:-  - nothing}"
        fi
        printf '\n'
    elif [ "$shifts_ok" -eq 1 ]; then
        printf '_No shift was counted in this report._\n\n'
    else
        printf -- '- Shifts: not available (%s)\n\n' "$shifts_why"
    fi
    printf '## TL;DR\n\n%s\n\n' "$tldr_final"
    printf '## ✅ Completed (%s PRs merged to main)\n\n' "$pr_count"
    if [ -n "$pr_table" ]; then
        printf '| PR | Ticket | Summary |\n|---|---|---|\n%s\n' "$pr_table"
    else
        printf '_No merged PRs found via gh since %s. Check gh auth + filter._\n' "$SINCE_DATE"
    fi
    if [ "$since_given" -eq 1 ]; then
        printf '\n### Commits (%s since %s)\n\n' "$commit_count" "$SINCE_SHA"
    else
        printf '\n### Commits (%s on %s)\n\n' "$commit_count" "$day_label"
    fi
    if [ -n "$commits_raw" ]; then
        # shellcheck disable=SC2016  # backticks here are markdown literal, not subshell
        printf '```\n%s\n```\n' "$commits_raw"
    elif [ "$since_given" -eq 1 ]; then
        printf '_No commits found since %s._\n' "$SINCE_SHA"
    else
        printf '_No commits found on %s._\n' "$day_label"
    fi
    if [ "$no_tracker" -eq 1 ]; then
        printf '\n### Moved to Done on %s (tracker has no transition history)\n\n' "$day_label"
    elif [ "$jira_ok" -eq 1 ] && [ "$done_skipped" -eq 0 ]; then
        printf '\n### Moved to Done on %s (%s)\n\n' "$day_label" "$done_count"
    else
        printf '\n### Moved to Done on %s (not available)\n\n' "$day_label"
    fi
    if [ -n "$done_block" ]; then
        printf '%s\n' "$done_block"
    elif [ "$no_tracker" -eq 1 ]; then
        printf '_%s_\n' "$no_tracker_msg"
    elif [ "$done_skipped" -eq 1 ]; then
        printf '_The day after %s could not be computed, so no Done query was made (a window with no end is never queried)._\n' "$today"
    elif [ "$jira_ok" -eq 0 ]; then
        if [ ${#ticket_keys[@]} -eq 0 ]; then
            printf '_jira CLI unavailable; no ticket keys detected in the day'"'"'s commits._\n'
        else
            printf '_Ticket keys detected in the day'"'"'s commits: %s. jira CLI unavailable._\n' "$(IFS=,; echo "${ticket_keys[*]}")"
        fi
    else
        printf '_No ticket moved to Done on %s._\n' "$day_label"
    fi

    printf '\n## 🔴 In-flight WIP\n\n'
    annotated_branches=""
    wip_keys=$(printf '%s\n' "$inprogress_raw" | awk -F'\t' 'NF>=3 && $1!="KEY"{print $1}')
    if [ -n "$wip_keys" ]; then
        while IFS= read -r key; do
            [ -z "$key" ] && continue
            title=$(awk -F'\t' -v k="$key" '$1==k{print $4; exit}' <<<"$inprogress_raw")
            key_lc=$(printf '%s' "$key" | tr '[:upper:]' '[:lower:]')
            br=$(printf '%s\n' "$wt_branches" | tr '[:upper:]' '[:lower:]' | grep -F "$key_lc" | head -1 || true)
            if [ -n "$br" ]; then
                pr=$(awk -F'\t' -v b="$br" 'tolower($2)==b && $1=="OPEN"{print $3; exit}' <<<"$pr_map")
                annotated_branches="$annotated_branches$br"$'\n'
                if [ -n "$pr" ]; then
                    printf -- '- **%s** — %s — worktree %s, PR #%s\n' "$key" "$title" "$br" "$pr"
                else
                    printf -- '- **%s** — %s — worktree %s (no PR)\n' "$key" "$title" "$br"
                fi
            else
                printf -- '- **%s** — %s — (uncorrelated: no key-bearing branch)\n' "$key" "$title"
            fi
        done <<EOF_WIP
$wip_keys
EOF_WIP
    elif [ "$no_tracker" -eq 1 ]; then
        printf '_%s_\n' "$no_tracker_msg"
    else
        printf '_No In-Progress tickets._\n'
    fi
    catchall=$(printf '%s\n' "$pr_map" | awk -F'\t' -v seen="$(printf '%s' "$annotated_branches" | tr '\n' '\t')" '
        BEGIN{ n=split(seen,s,"\t"); for(i in s) skip[tolower(s[i])]=1 }
        $1=="OPEN" && !( tolower($2) in skip ){ printf "- PR #%s — %s\n", $3, $2 }')
    if [ -n "$catchall" ]; then
        printf '\n_Other open PRs / worktrees (no In-Progress ticket):_\n%s\n' "$catchall"
    fi

    printf '\n## 🧹 Stale worktrees\n\n'
    if [ -n "$stale_rows" ]; then
        printf '| Branch | Kind | State | Action |\n|---|---|---|---|\n'
        printf '%s' "$stale_rows" | sed -n '1,15p'
        if [ "$stale_count" -gt 15 ]; then
            # swallow-ok: grep -c prints 0 for no match; the true only keeps its exit status from ending the run
            more_wt=$(printf '%s' "$stale_rows" | sed -n '16,$p' | grep -c '| worktree |' || true)
            # swallow-ok: as above
            more_rm=$(printf '%s' "$stale_rows" | sed -n '16,$p' | grep -c '| remote |' || true)
            printf '\n_and %s more (%s worktree, %s remote)._\n' "$((stale_count - 15))" "$more_wt" "$more_rm"
        fi
    elif [ "$briefing_forge" != "github" ]; then
        printf '_PR state unavailable on non-github forge — stale detection skipped._\n'
    elif [ "$pr_map_ok" -eq 0 ]; then
        printf '_gh PR-state query failed — stale detection unavailable (NOT a clean garden)._\n'
    else
        printf '_No stale worktrees (no merged-PR branches checked out) and no idle remote branches._\n'
    fi
    if [ "$remote_scanned" -eq 1 ]; then
        printf '\nRemote refs as last fetched: %s; the report does not fetch.' "$fetch_note"
        [ "$stale_odd" -gt 0 ] && printf ' %s remote branch(es) with an unusual name are not listed.' "$stale_odd"
        printf '\n'
    fi

    if [ "$docs_drift_present" -eq 1 ]; then
        printf '\n## 📄 Docs drift\n\n'
        if ! df_worker_active morning; then
            # shellcheck disable=SC2016  # backticks here are markdown literal, not subshell
            printf '_Doc-freshness off (set HIMMEL_DOC_FRESHNESS to include `morning`)._\n'
        elif [ "$since_all" -eq 1 ]; then
            printf '_Docs drift is not computed for a history shorter than 50 commits._\n'
        elif [ -n "$docs_drift" ]; then
            printf '%s\n' "$docs_drift" | awk -F'\t' 'NF>=2{printf "- %s → update %s\n", $1, $2}'
        else
            printf '_No mapped-source-vs-doc drift since %s._\n' "$SINCE_SHA"
        fi
    fi

    failure_review="${HIMMEL_FAILURE_REVIEW_DIR:-$HOME/.himmel/state/failure-review}/failure-review-$today"
    if [ -f "$SCRIPT_DIR/../eval/worker-digest/failure-review-cadence.sh" ]; then
        printf '\n## 🧯 Failure review\n\n'
        failure_review_body "$failure_review.md" "$failure_review.json" "$today"
    fi

    if [ -f "$SCRIPT_DIR/cache-health-line.py" ]; then
        printf '\n## 🗄️ Prompt cache\n\n'
        if ! python3 -I "$SCRIPT_DIR/cache-health-line.py" \
            ${CACHE_HEALTH_STATE_DIR:+--state-dir "$CACHE_HEALTH_STATE_DIR"} 2>/dev/null; then
            printf 'cache: unmonitored (reader failed)\n'
        fi
    fi

    if [ -f "$clip_funnel_tool" ] && [ -n "$clip_funnel_vault" ]; then
        printf '\n## 🔬 Clip funnel\n\n'
        clip_funnel_body "$clip_funnel_vault" "$today"
    fi

    printf '\n## Suggested order\n\n%s\n' "$order_final"
)

if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY briefing: would write to $OUT_FILE"
    echo "DRY briefing: body:"
    printf '%s\n' "$briefing"
    exit "$report_rc"
fi

mkdir -p "$(dirname "$OUT_FILE")"
printf '%s\n' "$briefing" > "$OUT_FILE"
[ -n "$ledger_new" ] && printf '%s' "$ledger_new" >>"$ledger"
echo "briefing: wrote $OUT_FILE ($pr_count PRs, $commit_count commits, ${#ticket_keys[@]} ticket keys)"
exit "$report_rc"
