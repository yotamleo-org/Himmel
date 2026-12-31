#!/usr/bin/env bash
# graph-publish.sh — publish a refreshed tracked graphify-out/ graph via a branch and PR.
# Exit: 0 ok or dry-run; 1 usage; 2 missing tool or repo; 3 missing graph; 5 unchanged; 6 dirty tree; 7 no base; 8 git error; 9 pushed without PR; 10 missing manifest; 11 missing report.
set -euo pipefail

usage() {
    cat <<'EOF'
graph-publish.sh — publish a refreshed graphify-out/graph.json (+ GRAPH_REPORT.md)
by committing on a publish branch and opening/refreshing a PR.

WARNING: On a tracked-graph repo, checks out chore/graph-publish-<corpus>,
commits graphify-out/{graph.json,GRAPH_REPORT.md}, force-with-lease pushes to
origin, and opens or updates a PR. Refuses if uncommitted changes exist outside
those two files. On an untracked-graph repo, runs graph-cadence.sh instead and
exits with its code.

Usage:
  graph-publish.sh [--dry-run] [--base <branch>] [--no-fetch] [--ticket <ID>]

Options:
  --dry-run       Report what would happen; makes no git/gh mutations (implies --no-fetch).
  --base <ref>    Base branch to publish against (default: $GRAPH_PUBLISH_BASE or main).
  --no-fetch      Skip `git fetch origin <base>` (a live publish still fetches
                  the publish branch; not passed on to graph-cadence.sh).
  --ticket <ID>   Ticket ID in the commit subject (default: $GRAPH_PUBLISH_TICKET or
                  <JIRA_PROJECT_KEY>-2095).
  -h, --help      Show this help and exit 0.

Environment:
  GH_CMD                 gh CLI binary (default: gh)
  GRAPH_PUBLISH_BASE     Default base branch/ref (default: main)
  GRAPH_PUBLISH_TICKET   Default ticket ID for commit subject
  GRAPH_PUBLISH_CADENCE  Path to graph-cadence.sh for untracked repos

Exit codes:
  0   published (branch pushed + PR opened/updated), or --dry-run preview
  1   usage error
  2   required tool missing (git or gh) or not inside a git repo
  3   refused: no local graphify-out/graph.json on disk
  5   refused: nothing newer to publish (local graph matches shipped graph)
  6   refused: working tree has uncommitted changes outside graphify-out/{graph.json,GRAPH_REPORT.md}
  7   cannot resolve origin/<base> or local <base>
  8   checkout, commit, or force-with-lease push failed
  9   branch pushed, but PR was NOT opened/updated (partial success; open manually)
  10  refused: graphify-out/manifest.json missing (incomplete refresh)
  11  refused: graphify-out/GRAPH_REPORT.md missing while graph.json is present
EOF
}

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
esac

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/forge.sh
# shellcheck disable=SC1091
. "$HERE/../lib/forge.sh"
# shellcheck source=../lib/jira-project.sh
# shellcheck disable=SC1091
. "$HERE/../lib/jira-project.sh"

DRY_RUN=0
BASE_REF="${GRAPH_PUBLISH_BASE:-main}"
DO_FETCH=1
TICKET="${GRAPH_PUBLISH_TICKET:-$(jira_project_key)-2095}"

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run)  DRY_RUN=1; shift ;;
        --base)     BASE_REF="${2:?--base requires a value}"; shift 2 ;;
        --no-fetch) DO_FETCH=0; shift ;;
        --ticket)   TICKET="${2:?--ticket requires a value}"; shift 2 ;;
        -h|--help)  usage; exit 0 ;;
        *) echo "ERR graph-publish: unknown arg: $1" >&2; usage >&2; exit 1 ;;
    esac
done
[ "$DRY_RUN" -eq 1 ] && DO_FETCH=0

command -v git >/dev/null 2>&1 || { echo "ERR graph-publish: required tool 'git' not on PATH" >&2; exit 2; }
if [ "$DRY_RUN" -eq 0 ]; then
    command -v "${GH_CMD:-gh}" >/dev/null 2>&1 || { echo "ERR graph-publish: required tool '${GH_CMD:-gh}' not on PATH" >&2; exit 2; }
fi

repo_root=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "ERR graph-publish: not inside a git repo" >&2; exit 2; }
cd "$repo_root"

GRAPH_PATH="graphify-out/graph.json"
REPORT_PATH="graphify-out/GRAPH_REPORT.md"
corpus=$(basename "$repo_root")

if ! git ls-files --error-unmatch "$GRAPH_PATH" >/dev/null 2>&1; then
    CADENCE_CMD="${GRAPH_PUBLISH_CADENCE:-$HERE/graph-cadence.sh}"
    echo "graph-publish: graphify-out/ is not tracked; the graph publishes to the graph-data branch -- running graph-cadence.sh (no model call unless --semantic)"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "graph-publish: --dry-run: would run: bash $CADENCE_CMD"
        exit 0
    fi
    exec bash "$CADENCE_CMD"
fi

[ -f "$GRAPH_PATH" ] || { echo "ERR graph-publish: no local $GRAPH_PATH on disk — run refresh-graph-map.sh first." >&2; exit 3; }

[ -f "$REPORT_PATH" ] || { echo "ERR graph-publish: $GRAPH_PATH is present but $REPORT_PATH is missing -- refresh-graph-map.sh always promotes both together, so this is anomalous (report deleted after a completed refresh?). Restore $REPORT_PATH or re-run refresh-graph-map.sh, then retry." >&2; exit 11; }

MANIFEST_PATH="graphify-out/manifest.json"
if [ ! -f "$MANIFEST_PATH" ]; then
    echo "ERR graph-publish: $MANIFEST_PATH is missing — refresh-graph-map.sh's transaction marker is absent, so $GRAPH_PATH/$REPORT_PATH may be an inconsistent pair (no refresh has completed here, or one crashed mid-promote). Re-run refresh-graph-map.sh, then retry." >&2
    exit 10
fi

if [ "$DO_FETCH" -eq 1 ]; then
    git fetch -q origin "$BASE_REF" 2>/dev/null || echo "graph-publish: WARN git fetch origin $BASE_REF failed — falling back to whatever is known locally" >&2
fi
if git rev-parse --verify --quiet "origin/$BASE_REF" >/dev/null; then
    base_ref="origin/$BASE_REF"
elif git rev-parse --verify --quiet "$BASE_REF" >/dev/null; then
    base_ref="$BASE_REF"
    echo "graph-publish: WARN no origin/$BASE_REF — comparing/branching off local $BASE_REF instead" >&2
else
    echo "ERR graph-publish: cannot resolve origin/$BASE_REF or local $BASE_REF — nothing to publish against." >&2
    exit 7
fi

local_graph_sha=$(git hash-object "$GRAPH_PATH")
base_graph_sha=$(git rev-parse --verify --quiet "${base_ref}:${GRAPH_PATH}" 2>/dev/null || echo "")
local_report_sha=$(git hash-object "$REPORT_PATH")
base_report_sha=$(git rev-parse --verify --quiet "${base_ref}:${REPORT_PATH}" 2>/dev/null || echo "")
if [ "$local_graph_sha" = "$base_graph_sha" ] && [ "$local_report_sha" = "$base_report_sha" ]; then
    echo "graph-publish: nothing to publish — local $GRAPH_PATH + $REPORT_PATH already match ${base_ref}."
    exit 5
fi

dirty_other=$(git status --porcelain -- . ":!${GRAPH_PATH}" ":!${REPORT_PATH}" 2>/dev/null || true)
if [ -n "$dirty_other" ]; then
    echo "ERR graph-publish: working tree has uncommitted changes outside graphify-out/{graph.json,GRAPH_REPORT.md} — commit or stash them first, then re-run:" >&2
    printf '%s\n' "$dirty_other" | sed 's/^/  /' >&2
    exit 6
fi

files_block="- \`$GRAPH_PATH\`
- \`$REPORT_PATH\`"

corpus_slug=$(printf '%s' "$corpus" | tr -c 'A-Za-z0-9._-' '-' | sed -e 's/-\{2,\}/-/g' -e 's/^-//' -e 's/-$//')
[ -n "$corpus_slug" ] || corpus_slug="repo"

BRANCH="chore/graph-publish-${corpus_slug}"
title="chore(graphify): [${TICKET}] publish refreshed ${corpus} graph"
commit_msg="chore(graphify): [${TICKET}] publish refreshed ${corpus} graph

Republishes graphify-out/graph.json + GRAPH_REPORT.md for ${corpus}, regenerated locally via refresh-graph-map.sh. Not code — a regenerated data snapshot; ad-hoc-reviewed as low-risk per check-security-reviewed.sh's non-docs classification of graphify-out/*.json.

Security reviewed: ad-hoc
Generated-by: scripts/graphify/graph-publish.sh"
pr_body="## Summary

Publishes a refreshed graphify-out/graph.json + GRAPH_REPORT.md for **${corpus}** so stations without the resources to re-extract pull current structure instead of an arbitrarily stale shipped graph.

## Files changed

${files_block}

## Review class — MACHINE-GENERATED, not CodeRabbit-reviewable

Every path in this PR's diff is a tracked graphify-out artifact (\`graphify-out/graph.json\`, \`graphify-out/GRAPH_REPORT.md\`) — a regenerated data snapshot, zero code. The CodeRabbit App does not review this class, so **do not post a CodeRabbit review-trigger comment here, and do not park on the CR gate**: the review is never coming (precedents #2013 dependabot, #2035 this class; both ended in a manual operator merge after a dead poll). This body deliberately spells out no trigger phrase — a literal one here would fire the very request it is telling you not to make.

\`check-ci.sh\` recognizes the class from that diff shape — not from a label or this text, which any PR could copy — and treats the absent App review as the expected state. Checks-green, CHANGES_REQUESTED and unresolved-thread gating still apply here in full.

## Ticket

- ${TICKET}

---

🤖 Opened by \`scripts/graphify/graph-publish.sh\`."

if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY graph-publish: would publish $GRAPH_PATH + $REPORT_PATH for corpus '$corpus' against $base_ref"
    echo "DRY graph-publish: would checkout -B $BRANCH $base_ref, commit --only the graph paths, force-with-lease-push pinned to the recorded remote OID, then open/refresh a PR"
    echo "--- commit message ---"
    printf '%s\n' "$commit_msg"
    echo "--- /commit message ---"
    exit 0
fi

current_branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")

restore_branch() {
    if [ -n "$current_branch" ] && [ "$current_branch" != "HEAD" ]; then
        git checkout -q "$current_branch" 2>/dev/null || true
    fi
}

git fetch -q origin "$BRANCH" 2>/dev/null || true
remote_oid=$(git rev-parse --verify --quiet "origin/$BRANCH" 2>/dev/null || echo "")

if [ -n "${GRAPH_PUBLISH_TEST_RACE_HOOK:-}" ]; then
    hook_path="$GRAPH_PUBLISH_TEST_RACE_HOOK"
    case "$hook_path" in
        */*) : ;;
        *) hook_path="./$hook_path" ;;
    esac
    if [ ! -f "$hook_path" ] || [ ! -x "$hook_path" ]; then
        echo "ERR graph-publish: GRAPH_PUBLISH_TEST_RACE_HOOK is set but '$hook_path' is not a present, executable file -- refusing to run it." >&2
        exit 1
    fi
    "$hook_path"
fi

paths=("$GRAPH_PATH" "$REPORT_PATH")

if ! git checkout -B "$BRANCH" "$base_ref"; then
    echo "ERR graph-publish: checkout -B $BRANCH $base_ref failed — see git output above. Working tree is untouched (nothing was committed/pushed)." >&2
    restore_branch
    exit 8
fi

if ! git commit --only -m "$commit_msg" -- "${paths[@]}"; then
    echo "ERR graph-publish: git commit failed." >&2
    restore_branch
    exit 8
fi

if [ -n "$remote_oid" ]; then
    lease_spec="--force-with-lease=refs/heads/${BRANCH}:${remote_oid}"
else
    lease_spec="--force-with-lease=refs/heads/${BRANCH}:"
fi
if ! git push "$lease_spec" origin "$BRANCH"; then
    echo "ERR graph-publish: push rejected -- refs/heads/$BRANCH moved on origin since this publish started (a concurrent publisher likely landed first). Nothing was overwritten; re-run to publish on top of the new tip." >&2
    restore_branch
    exit 8
fi

restore_branch

if ! forge_detect >/dev/null 2>&1; then
    echo "graph-publish: pushed $BRANCH but cannot determine forge (need a github.com/bitbucket.org origin) — open the PR manually." >&2
    exit 9
fi

existing_pr=""
if existing_pr=$(forge_pr_find_open "$BRANCH" 2>/dev/null); then
    :
else
    existing_pr=""
fi

if [ -z "$existing_pr" ]; then
    if ! out=$(forge_pr_create "$title" "$pr_body" "$BASE_REF" "$BRANCH" 2>&1); then
        echo "graph-publish: pushed $BRANCH but PR create failed (branch is still pushed; open it manually):" >&2
        printf '%s\n' "$out" >&2
        exit 9
    fi
    echo "graph-publish: opened $out"
else
    if ! out=$(forge_pr_set_body "$existing_pr" "$title" "$pr_body" 2>&1); then
        echo "graph-publish: pushed $BRANCH but PR body update failed (branch is still pushed; PR remains as-is):" >&2
        printf '%s\n' "$out" >&2
        exit 9
    fi
    echo "graph-publish: updated PR #$existing_pr"
fi
exit 0
