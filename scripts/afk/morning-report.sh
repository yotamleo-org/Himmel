#!/usr/bin/env bash
# afk/morning-report — consolidated morning report for /afk-shift.
#
# The run-end path of /afk-shift collects one TSV row per dispatched
# ticket and feeds it here (stdin or --rows FILE):
#
#   KEY \t BRANCH \t PR \t STATUS \t OUTCOME [\t DECISION]
#
#   STATUS   ∈ done | blocked | partial
#   DECISION non-empty marks an item that needs a human call (6th field
#            optional; empty/absent = no decision needed)
#
# Emits ONE markdown artifact instead of per-ticket discovery across N
# branches/PRs/reports: a "Decisions needed" block grouped at the top,
# then a per-ticket table ordered decisions-first (has-decision > blocked
# > partial > done; input order preserved within a group). Rationale:
# human review is the serial fraction that caps fanout speedup (Amdahl) —
# batch the mandatory checkpoint into a single entry point.
#
# Output path resolves via the single-root resolver
# (scripts/lib/handover-path.sh — never hardcode ./handovers/):
#   - Mode B (HANDOVER_DIR set) → $HANDOVER_DIR/overnight-report-$(date -u +%F).md
#     Broken HANDOVER_DIR fails closed (exit 2) — no fallback, matching the
#     resolver's fail-closed design. Fix HANDOVER_DIR or pass --out.
#   - Mode A (inline)           → $repo/handovers/overnight-report-$(date -u +%F).md
#     (created on demand via handover_root_ensure — this is a write op)
#   - An adopted project writes under <root>/afk/<project key>/ in either mode
#     (project-state.sh); the himmel clone keeps the paths above.
#   - --out PATH overrides; --dry-run prints without touching files but
#     previews the SAME resolution the real run would perform (broken
#     HANDOVER_DIR still exits 2; Mode A previews <repo>/handovers/
#     without the mkdir).
#
# Exit codes:
#   0  report written (or printed under --dry-run)
#   1  usage / input error (no rows, missing columns, bad status)
#   2  env unusable (output path unresolvable)
# The sec_* section functions are dispatched by name from the template loop.
# shellcheck disable=SC2329
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
if . "$SCRIPT_DIR/../lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR USER_SLUG 2>/dev/null || true; fi
# shellcheck source=../lib/handover-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/handover-path.sh"
# shellcheck source=project-state.sh
. "$SCRIPT_DIR/project-state.sh"

ROWS_FILE=""
OUT_FILE=""
ACTIONS_FILE=""
DRY_RUN=0
NO_UNLANDED=0

usage() {
    cat <<'EOF'
Usage: morning-report.sh [--rows FILE] [--out PATH] [--actions FILE] [--dry-run] [--no-unlanded]

Reads one TSV row per dispatched ticket (stdin by default):

  KEY \t BRANCH \t PR \t STATUS \t OUTCOME [\t DECISION]

  STATUS ∈ done|blocked|partial. A non-empty DECISION field marks the
  ticket as needing a human call; those items are grouped at the top of
  the report and their rows sort first in the ticket table.

Optional:
  --rows FILE   Read rows from FILE instead of stdin.
  --out PATH    Output path. Default:
                <handover-root>/overnight-report-YYYY-MM-DD.md, resolved
                via handover_root_ensure (scripts/lib/handover-path.sh);
                <handover-root>/afk/<project key>/ in an adopted project.
                A broken HANDOVER_DIR fails closed (exit 2) — no fallback.
  --actions FILE  Standing operator actions appended verbatim as a
                "## Standing operator actions" section. Default:
                <dirname OUT_FILE>/operator-actions.md. A durable list that
                survives every regeneration (one-off notes elsewhere do not
                resurface in a regenerated report). Skipped when absent/blank.
  --dry-run     Print the report to stdout; touch no files.
  --no-unlanded Suppress the "## Unlanded work" section.

Environment overrides:
  HANDOVER_DIR       External handover root (Mode B).
  MORNING_REPORT_TEMPLATE  Section-order template (one id per line: header,
                     decisions, tickets, operator-actions, unlanded,
                     changelog, ready_mismatch, review_rounds, afk_sudo). Default:
                     <handover-root>/morning-report.tmpl,
                     else morning-report.default.tmpl next to this script.
                     Operator actions are always appended if not listed.
  UNLANDED_TSV       Path to a pre-computed unlanded-work.sh --tsv file (test
                     seam) — when set, scripts/unlanded-work.sh is never
                     shelled out to.
  GEN_CHANGELOG_SCRIPT  Path to gen-changelog.sh (test seam) — when set,
                     overrides the default scripts/gen-changelog.sh so a
                     test fixture never shells out to the live generator.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --rows)
            [ -n "${2:-}" ] || { echo "ERR morning-report: --rows requires a FILE" >&2; exit 1; }
            ROWS_FILE="$2"; shift 2 ;;
        --out)
            [ -n "${2:-}" ] || { echo "ERR morning-report: --out requires a PATH" >&2; exit 1; }
            OUT_FILE="$2"; shift 2 ;;
        --actions)
            [ -n "${2:-}" ] || { echo "ERR morning-report: --actions requires a FILE" >&2; exit 1; }
            ACTIONS_FILE="$2"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --no-unlanded) NO_UNLANDED=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *)         echo "ERR morning-report: unknown arg: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if [ -n "$ROWS_FILE" ]; then
    if [ ! -f "$ROWS_FILE" ]; then
        echo "ERR morning-report: --rows file not found: $ROWS_FILE" >&2
        exit 1
    fi
    rows_raw=$(cat "$ROWS_FILE")
else
    if [ -t 0 ]; then
        echo "morning-report: reading TSV rows from stdin (Ctrl-D to end)..." >&2
    fi
    rows_raw=$(cat)
fi

rows=$(printf '%s\n' "$rows_raw" | tr -d '\r' | grep -v '^[[:space:]]*$' || true)
if [ -z "$rows" ]; then
    echo "ERR morning-report: no ticket rows on input (expected TSV: KEY, BRANCH, PR, STATUS, OUTCOME[, DECISION])" >&2
    exit 1
fi

errors=$(printf '%s\n' "$rows" | awk -F'\t' '
    NF < 5 { printf "row %d: expected >=5 tab-separated fields, got %d\n", NR, NF; next }
    NF > 6 { printf "row %d: expected <=6 tab-separated fields, got %d (literal tab inside a field?)\n", NR, NF; next }
    $1 == "" { printf "row %d: empty KEY field\n", NR }
    $2 == "" { printf "row %d: empty BRANCH field\n", NR }
    $4 != "done" && $4 != "blocked" && $4 != "partial" {
        printf "row %d: invalid status \"%s\" (want done|blocked|partial)\n", NR, $4
    }
')
if [ -n "$errors" ]; then
    printf 'ERR morning-report: bad input rows:\n%s\n' "$errors" >&2
    exit 1
fi

if [ -z "$OUT_FILE" ]; then
    report_sub=$(afk_report_subdir) || exit 2
    if [ "$DRY_RUN" -eq 1 ]; then
        if [ -n "${HANDOVER_DIR:-}" ]; then
            if ! root=$(handover_root); then
                echo "ERR morning-report: HANDOVER_DIR is set but unusable — fix HANDOVER_DIR or pass --out" >&2
                exit 2
            fi
            OUT_FILE="$root$report_sub/overnight-report-$(date -u +%F).md"
        elif repo_root=$(git rev-parse --show-toplevel 2>/dev/null); then
            OUT_FILE="$repo_root/handovers$report_sub/overnight-report-$(date -u +%F).md"
        else
            OUT_FILE="<unresolved-handover-root>/overnight-report-$(date -u +%F).md"
            echo "WARN morning-report: output path unresolvable (HANDOVER_DIR unset, not in a git repo) — a real run would exit 2" >&2
        fi
    elif root=$(handover_root_ensure); then
        OUT_FILE="$root$report_sub/overnight-report-$(date -u +%F).md"
    elif [ -n "${HANDOVER_DIR:-}" ]; then
        echo "ERR morning-report: HANDOVER_DIR is set but unusable — fix HANDOVER_DIR or pass --out" >&2
        exit 2
    else
        echo "ERR morning-report: cannot resolve output path (HANDOVER_DIR unset, not in a git repo) — pass --out" >&2
        exit 2
    fi
fi

if [ -z "$ACTIONS_FILE" ]; then
    ACTIONS_FILE="$(dirname "$OUT_FILE")/operator-actions.md"
fi
actions_body=""
if [ -f "$ACTIONS_FILE" ]; then
    actions_body=$(tr -d '\r' < "$ACTIONS_FILE")
    grep -q '[^[:space:]]' < <(printf '%s\n' "$actions_body") || actions_body=""
fi

sorted=$(printf '%s\n' "$rows" | awk -F'\t' '{
    d = ($6 != "") ? 0 : 1
    s = ($4 == "blocked") ? 0 : ($4 == "partial") ? 1 : 2
    printf "%d\t%d\t%06d\t%s\n", d, s, NR, $0
}' | sort -t "$(printf '\t')" -k1,1n -k2,2n -k3,3n | cut -f4-)

total=$(printf '%s\n' "$sorted" | grep -c .)
n_done=$(printf '%s\n' "$sorted" | awk -F'\t' '$4=="done"' | grep -c . || true)
n_blocked=$(printf '%s\n' "$sorted" | awk -F'\t' '$4=="blocked"' | grep -c . || true)
n_partial=$(printf '%s\n' "$sorted" | awk -F'\t' '$4=="partial"' | grep -c . || true)
n_decisions=$(printf '%s\n' "$sorted" | awk -F'\t' '$6!=""' | grep -c . || true)

sec_header() {
    cat <<EOF
# AFK shift report — $(date -u +%F)

> Auto-generated by \`scripts/afk/morning-report.sh\`.
> Morning review: read this ONE report, then drill into PRs — work the
> decisions block first, then review PRs in table order (\`/pr-check\`).

**$total tickets**: $n_done done, $n_partial partial, $n_blocked blocked — decisions needed: **$n_decisions**.
EOF
}

sec_decisions() {
    printf '## Decisions needed (%s)\n\n' "$n_decisions"
    if [ "$n_decisions" -gt 0 ]; then
        printf '%s\n' "$sorted" | awk -F'\t' '$6 != "" {
            pr = ($3 != "") ? $3 : "—"
            printf "- **%s** — %s (status: %s, PR: %s)\n", $1, $6, $4, pr
        }'
    else
        printf '_None — no ticket needs a human decision._\n'
    fi
}

sec_tickets() {
    printf '## Tickets (%s)\n\n' "$total"
    printf '| Ticket | Branch | PR | Status | Outcome |\n|---|---|---|---|---|\n'
    printf '%s\n' "$sorted" | awk -F'\t' 'NF {
        for (i = 1; i <= NF; i++) gsub(/\|/, "\\|", $i)
        pr = ($3 != "") ? $3 : "—"
        printf "| %s | `%s` | %s | %s | %s |\n", $1, $2, pr, $4, $5
    }'
}

sec_actions() {
    if [ -n "$actions_body" ]; then
        printf '## Standing operator actions\n\n%s' "$actions_body"
    fi
}

sec_unlanded() {
if [ "$NO_UNLANDED" -eq 0 ]; then
    unlanded_tsv=""
    unlanded_ok=1
    if [ -n "${UNLANDED_TSV:-}" ]; then
        if [ -f "$UNLANDED_TSV" ]; then
            unlanded_tsv="$(cat "$UNLANDED_TSV")" || unlanded_ok=0
        else
            unlanded_ok=0
        fi
    else
        unlanded_detector="$SCRIPT_DIR/../unlanded-work.sh"
        if [ -f "$unlanded_detector" ]; then
            unlanded_stderr_tmp="$(mktemp)"
            unlanded_tsv="$(cd "$SCRIPT_DIR/.." && bash "$unlanded_detector" --tsv 2>"$unlanded_stderr_tmp")" || unlanded_ok=0
            unlanded_stderr="$(cat "$unlanded_stderr_tmp" 2>/dev/null)"; rm -f "$unlanded_stderr_tmp"
            if [ -z "$unlanded_tsv" ] && [ -n "$unlanded_stderr" ]; then
                unlanded_ok=0
            fi
        else
            unlanded_ok=0
        fi
    fi
    unlanded_section=$'## Unlanded work\n\n'
    if [ "$unlanded_ok" -eq 0 ]; then
        unlanded_section="${unlanded_section}_unlanded-work scan unavailable._"
    else
        aged_rows="$(printf '%s\n' "$unlanded_tsv" | awk -F'\t' '$1=="UNLANDED-LIVE" && $5=="1"')"
        if [ -z "$(printf '%s' "$aged_rows" | tr -d '[:space:]')" ]; then
            unlanded_section="${unlanded_section}_None — no aged unlanded branch found._"
        else
            unlanded_section="${unlanded_section}$(printf '%s\n' "$aged_rows" | awk -F'\t' '{ printf "- **%s** — +%s commits, age %sh (%s)\n", $2, $3, $4, $6 }')"
        fi
    fi
    printf '%s' "$unlanded_section"
fi
}

changelog_script="${GEN_CHANGELOG_SCRIPT:-$SCRIPT_DIR/../gen-changelog.sh}"
changelog_script_dir="$(cd "$(dirname "$changelog_script")" 2>/dev/null && pwd)" || changelog_script_dir=""
if [ -n "$changelog_script_dir" ]; then
    changelog_script="$changelog_script_dir/$(basename "$changelog_script")"
fi
sec_changelog() {
changelog_section=$'## Changelog freshness\n\n'
changelog_rc=0
if [ -f "$changelog_script" ]; then
    changelog_check_out="$(cd "$SCRIPT_DIR/.." && bash "$changelog_script" --check 2>&1)" || changelog_rc=$?
else
    changelog_rc=127
fi
case "$changelog_rc" in
    0) changelog_section="${changelog_section}_Current — CHANGELOG.md matches git history._" ;;
    1)
        n="$(printf '%s' "$changelog_check_out" | grep -oE '^STALE gen-changelog: CHANGELOG\.md is [0-9]+ entr\(ies\) behind' | grep -oE '[0-9]+' | head -1)" || n=""
        if [ -n "$n" ]; then
            changelog_section="${changelog_section}- **CHANGELOG.md is $n entries behind** — run \`bash scripts/gen-changelog.sh\` and land it in a PR."
        else
            changelog_section="${changelog_section}- **${changelog_check_out}**"
        fi
        ;;
    *) changelog_section="${changelog_section}_changelog freshness check unavailable._" ;;
esac
changelog_pr_script="${CHANGELOG_PR_SCRIPT:-$SCRIPT_DIR/../release/changelog-pr.sh}"
if [ "$DRY_RUN" -eq 0 ] && [ -e "$changelog_pr_script" ]; then
    changelog_pr="$(bash "$changelog_pr_script" 2>/dev/null)" \
        || changelog_pr="_The changelog pull request could not be opened._"
    [ -z "$changelog_pr" ] || changelog_section="$changelog_section"$'\n\n'"$changelog_pr"
fi
printf '%s' "$changelog_section"
}

sec_ready_mismatch() {
    local dir="${MORNING_REPORT_READY_DIR:-}" repo="${MORNING_REPORT_READY_REPO:-$SCRIPT_DIR/../..}" out="" body root
    if [ -z "$dir" ] && root="$(handover_root 2>/dev/null)" && [ -n "${USER_SLUG:-}" ]; then dir="$root/$USER_SLUG/himmel"; fi
    body=$'## READY claims contradicted\n\n'
    if [ -n "$dir" ] && out="$(bash "$SCRIPT_DIR/../handover/chief-kit/tick.sh" --ready-mismatch --ready-dir "$dir" --repo "$repo" 2>/dev/null)"; then
        body="$body$(printf '%s\n' "$out" | awk -F'\t' '
            $1 == "ALERT" { printf "- **ALERT** %s\n", $2 }
            $1 ~ /^M1[abc]$/ {
                why = ($1 == "M1a") ? "a judge NO-GO-ed this head" : ($1 == "M1b") ? "READY claimed no trust path, the diff hits one" : "READY never mentioned the trust path the diff hits"
                printf "- **%s** PR %s head %s (%s): %s\n", $1, $2, $3, $4, why; rows++ }
            $1 == "COUNT" { ready = $2; judged = $4; nogo = $5; unchecked = $6 }
            $1 == "PARTIAL" { partial = $2 }
            $1 == "MODEL" { models = models (models == "" ? "" : "; ") $2 " " $4 " of " $3 }
            END {
                if (ready == 0) { printf "_no READYs found in the window._\n"; exit }
                if (partial != "") printf "_Partial scan: the %ss wall-clock budget ran out, the remaining READYs are unchecked._\n", partial
                if (rows == 0 && (unchecked > 0 || judged < ready)) printf "_None flagged among the READYs that could be checked; one without a diff read or a judge verdict is unverified._\n"
                else if (rows == 0) printf "_None — every READY in the window matches its judge verdict and diff._\n"
                printf "\nNO-GO at head: %d of %d judged (%d READY, %d unchecked)", nogo, judged, ready, unchecked
                if (models != "") printf "; per model: %s", models
            }')"
    else
        body="${body}_ready-mismatch scan unavailable._"
    fi
    printf '%s' "$body"
}

sec_review_rounds() {
    local out="" since body
    body=$'## Review rounds per merged PR\n\n'
    if [ -n "${REVIEW_ROUNDS_TXT:-}" ]; then
        # read-sink-ok: test seam; the text is only parsed into a table, never run or sent anywhere
        out="$(cat "$REVIEW_ROUNDS_TXT" 2>/dev/null)" \
            || { printf '%s_review-rounds scan unavailable._' "$body"; return; }
    else
        since="$(date -u -d '2 days ago' +%FT%TZ 2>/dev/null)" \
            || since="$(date -u -v-2d +%FT%TZ)"  # gnu-ok: BSD/macOS fallback
        out="$(bash "$SCRIPT_DIR/../lanes/bench/scorecard/review-rounds.sh" --since "$since" 2>/dev/null)" \
            || { printf '%s_review-rounds scan unavailable._' "$body"; return; }
    fi
    if [ -z "$out" ]; then
        printf '%s_None — no merged PR in the window._' "$body"
        return
    fi
    body="${body}| Day | PRs | Median | p90 | Max | Most rounds | Unmeasured |"$'\n'"|---|---|---|---|---|---|---|"$'\n'
    printf '%s%s' "$body" "$(printf '%s\n' "$out" | awk -F'\t' '{
        for (i = 2; i <= 7; i++) sub(/^[a-z0-9]+=/, "", $i)
        printf "| %s | %s | %s | %s | %s | %s | %s |\n", $1, $2, $3, $4, $5, $6, $7
    }')"
}

sec_afk_sudo() {
    local ledger="${AFK_SUDO_LEDGER:-/var/log/himmel/afk-sudo.jsonl}" out
    [ -e "$ledger" ] || return 0
    # shellcheck disable=SC2016  # a python program; its backticks are markdown
    out="$(python3 -I -c '
import calendar, json, shlex, sys, time
from collections import Counter
since = time.time() - 86400
rows = []
for line in open(sys.argv[1]):
    try:
        r = json.loads(line)
        if calendar.timegm(time.strptime(r["ts"], "%Y-%m-%dT%H:%M:%SZ")) >= since:
            rows.append(r)
    except (ValueError, KeyError):
        continue
if not rows:
    print("_None — no AFK approval in the last 24 h._")
    sys.exit()
reqs = [r for r in rows if r.get("event") == "request"]
tally = Counter(r.get("result") for r in rows if r.get("result") not in ("pending", "ran")
                and not (r.get("event") == "code-check" and r.get("result") == "expired"))
print("**%d requests** in the last 24 h: %s." % (len(reqs), ", ".join("%s %d" % kv for kv in sorted(tally.items())) or "no outcome yet"))
kinds = Counter(r.get("kind") or "sudo" for r in reqs)
if kinds:
    print("\nBy kind: %s.\n" % ", ".join("%s %d" % kv for kv in sorted(kinds.items())))
def what(r):
    if r.get("argv"):
        return shlex.join(r["argv"])
    return " ".join(str(x) for x in (r.get("op"), r.get("params")) if x) or "?"
ran = [r for r in rows if r.get("event") == "run" and r.get("result") == "ran"]
for r in ran:
    who = r.get("run_as") or ("root" if (r.get("kind") or "sudo") == "sudo" else "")
    extra = "".join(f for f in (", %s ms" % r["duration_ms"] if "duration_ms" in r else "", ", as %s" % who if who else "") if f)
    print("- %s `%s` %s, exit %s%s (session %s, ticket %s)" % (r["ts"], r.get("id"), what(r), r.get("exit"), extra, r.get("session"), r.get("ticket")))
if ran:
    print("\nTurn what ran into an allowlist: `bash scripts/afk/suggest-allowlist.sh` (read-only).")
refused = [r for r in rows if r.get("result") == "never-remote"]
if refused:
    print("\nNever-remote refusals:")
    for r in refused:
        print("- %s never-remote %s: %s" % (r["ts"], r.get("rule", "?"), what(r)))
' "$ledger" 2>/dev/null)" || out="_afk-sudo ledger unavailable._"
    printf '## AFK approvals\n\n%s' "$out"
}

template_file=""
if [ -n "${MORNING_REPORT_TEMPLATE:-}" ]; then
    template_file="$MORNING_REPORT_TEMPLATE"
    if [ ! -f "$template_file" ]; then
        echo "ERR morning-report: MORNING_REPORT_TEMPLATE not found: $template_file" >&2
        exit 1
    fi
elif tmpl_root=$(handover_root 2>/dev/null) && [ -f "$tmpl_root/morning-report.tmpl" ]; then
    template_file="$tmpl_root/morning-report.tmpl"
else
    template_file="$SCRIPT_DIR/morning-report.default.tmpl"
fi

report=""
actions_placed=0
while IFS= read -r section_id || [ -n "$section_id" ]; do
    section_id=$(printf '%s' "$section_id" | tr -d '\r')
    case "$section_id" in ''|'#'*) continue ;; esac
    case "$section_id" in
        header|decisions|tickets|unlanded|changelog|ready_mismatch|review_rounds|afk_sudo) section=$("sec_$section_id") ;;
        operator-actions) section=$(sec_actions); actions_placed=1 ;;
        *) echo "WARN morning-report: unknown template section '$section_id' — skipped" >&2; continue ;;
    esac
    [ -n "$section" ] || continue
    if [ -n "$report" ]; then report="$report"$'\n\n'"$section"; else report="$section"; fi
done < "$template_file"
if [ "$actions_placed" -eq 0 ] && [ -n "$actions_body" ]; then
    section=$(sec_actions)
    if [ -n "$report" ]; then report="$report"$'\n\n'"$section"; else report="$section"; fi
fi

if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY morning-report: would write to $OUT_FILE"
    echo "DRY morning-report: body:"
    printf '%s\n' "$report"
    exit 0
fi

mkdir -p "$(dirname "$OUT_FILE")"
printf '%s\n' "$report" > "$OUT_FILE"
echo "morning-report: wrote $OUT_FILE ($total tickets, $n_decisions decisions needed)"
exit 0
