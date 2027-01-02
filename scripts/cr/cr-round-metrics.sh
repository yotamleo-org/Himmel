#!/usr/bin/env bash
# cr-round-metrics.sh: review-round and repeat-finding baseline from the critic ledger.
set -uo pipefail
# git-env-ok: the only git call is `rev-parse --git-common-dir` to locate the ledger; a caller's GIT_DIR is the intended repo
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac

HERE="$(cd "$_ah_d" && pwd)"
DAYS=30
NOW=""
SINCE_ARG=""
KNOWN="$HERE/../handover/known-findings.json"
GROUPS_FILE=""
KNOWN_EXPLICIT=""
SPLIT=""
LAUNCHES=""
SPLIT_AT=""
PER_BRANCH=""
CHECK_SLICES=""
HAS_TITLE=""
PR_TITLE=""
SLICES_FILE="$HERE/review-slices.json"
SLICES_EXPLICIT=""
RESULTS_FILE="$HERE/../eval/review-panel/results.jsonl"
RESULTS_EXPLICIT=""
ESCAPES_PRS=""
ESCAPES_MIRROR=""
CR_BUNDLE=""
PR_FILES=""
CORE_PATHS="$HERE/../ci/core-paths.txt"
TRUST_PATHS="$HERE/../ci/ci-trust-paths.txt"
need() { [ "$1" -ge 2 ] || { echo "cr-round-metrics.sh: $2 requires an argument" >&2; exit 2; }; }
while [ $# -gt 0 ]; do
  case "$1" in
    --days) need $# --days; DAYS="$2"; shift 2;;
    --since) need $# --since; SINCE_ARG="$2"; shift 2;;
    --now) need $# --now; NOW="$2"; shift 2;;
    --groups) need $# --groups; GROUPS_FILE="$2"; shift 2;;
    --known) need $# --known; KNOWN="$2"; KNOWN_EXPLICIT=1; shift 2;;
    --critic-split) SPLIT=1; shift;;
    --launches) need $# --launches; LAUNCHES="$2"; shift 2;;
    --split-at) need $# --split-at; SPLIT_AT="$2"; shift 2;;
    --per-branch) PER_BRANCH=1; shift;;
    --check-slices) CHECK_SLICES=1; shift;;
    --pr-title) need $# --pr-title; PR_TITLE="$2"; HAS_TITLE=1; shift 2;;
    --slices) need $# --slices; SLICES_FILE="$2"; SLICES_EXPLICIT=1; shift 2;;
    --results) need $# --results; RESULTS_FILE="$2"; RESULTS_EXPLICIT=1; shift 2;;
    --escapes-prs) need $# --escapes-prs; ESCAPES_PRS="$2"; shift 2;;
    --escapes-mirror) need $# --escapes-mirror; ESCAPES_MIRROR="$2"; shift 2;;
    --coderabbit-bundle) need $# --coderabbit-bundle; CR_BUNDLE="$2"; shift 2;;
    --pr-files) need $# --pr-files; PR_FILES="$2"; shift 2;;
    --core-paths) need $# --core-paths; CORE_PATHS="$2"; shift 2;;
    --trust-paths) need $# --trust-paths; TRUST_PATHS="$2"; shift 2;;
    -h|--help)
cat <<'EOF'
Usage: cr-round-metrics.sh [--days N | --since ISO] [--now ISO-8601] [--known <known-findings.json>]
                           [--groups <file of branch<TAB>group>] [--split-at ISO,ISO] [--per-branch]
                           [--critic-split [--launches <launches.jsonl>]] [--slices F] [--results F]
                           [--escapes-prs F [--escapes-mirror D]] [--coderabbit-bundle F [--pr-files F]]
                           [--core-paths F] [--trust-paths F]
       cr-round-metrics.sh --check-slices [--pr-title T] [--slices F]
Reads CR_LEDGER (default: $(git rev-parse --git-common-dir)/cr-critic-scores.jsonl),
read-only and repeatable. Prints one JSON line, then one `cr-round-metrics:` summary line;
--per-branch prints one JSON line per branch, --check-slices one status line, or its errors on stderr and exit 1.

Same ledger semantics as cr-scores.sh: a finding row's verdict is empty until a later
`amend` record sets it, so verdicts are amend-merged keyed on (target_head, finding_id,
artifact, perspective). A "PR" is a ledger branch; its rounds are the highest `round`
stamped on its finding rows (distinct heads when no row carries a round). The review
cap is three rounds (review-round.sh), so a cap hit is a branch that reached a fourth round or later.
A finding is a REPEAT when its class already appeared on an earlier branch (by first
finding ts, history before the window counts); a class repeating inside one branch is
the fix-and-re-review loop and is not counted.

--critic-split compares branches where the Claude critic ran (a ledger `attempt` row for
model claude with status ok) against the rest, and joins the critic's per-call cost from
api-lane launches.jsonl rows of kind critic. A launch row with branch and head joins the
attempt of that branch and head by key; a row without them (older rows) joins only when
the timestamps (both written at call end) are within 60s; a branch with no joined launch reports cost unjoined, never a zero. Default launches
file: the api-lane state dir's launches file under ~/.himmel (absent = cost unjoined; an
explicit --launches must load). A reader only: the api lane and the release judge (liveJudge in
scripts/jira/src/commands/release.ts, kind judge rows) write that ledger.
EOF
      exit 0 ;;
    *) echo "cr-round-metrics.sh: unknown option $1">&2; exit 2;;
  esac
done
case "$DAYS" in ''|*[!0-9]*) echo "cr-round-metrics.sh: --days must be a number" >&2; exit 2;; esac

ledger=""
if [ -n "$CHECK_SLICES" ]; then
  :
elif [ -n "${CR_LEDGER:-}" ]; then
  ledger="$CR_LEDGER"
elif gcd="$(git rev-parse --git-common-dir 2>/dev/null)" && [ -n "$gcd" ]; then
  ledger="$gcd/cr-critic-scores.jsonl"
else
  echo "cr-round-metrics.sh: not inside a git repo and CR_LEDGER is unset - no ledger to read" >&2; exit 2
fi

export HERE
LEDGER="$ledger" DAYS="$DAYS" NOW="$NOW" SINCE_ARG="$SINCE_ARG" KNOWN="$KNOWN" KNOWN_EXPLICIT="$KNOWN_EXPLICIT" \
  GROUPS_FILE="$GROUPS_FILE" SPLIT="$SPLIT" LAUNCHES="$LAUNCHES" SPLIT_AT="$SPLIT_AT" PER_BRANCH="$PER_BRANCH" \
  CHECK_SLICES="$CHECK_SLICES" HAS_TITLE="$HAS_TITLE" PR_TITLE="$PR_TITLE" SLICES_FILE="$SLICES_FILE" SLICES_EXPLICIT="$SLICES_EXPLICIT" \
  RESULTS_FILE="$RESULTS_FILE" RESULTS_EXPLICIT="$RESULTS_EXPLICIT" ESCAPES_PRS="$ESCAPES_PRS" ESCAPES_MIRROR="$ESCAPES_MIRROR" \
  CR_BUNDLE="$CR_BUNDLE" PR_FILES="$PR_FILES" CORE_PATHS="$CORE_PATHS" TRUST_PATHS="$TRUST_PATHS" HOME_DIR="$HOME" \
  exec node "$HERE/cr-round-metrics.cjs"
