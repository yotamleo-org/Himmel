#!/usr/bin/env bash
# billed-opt-in: arming
# graph-cadence.sh — the recurring refresh+publish worker for himmel's own
# graphify graph.
#
# PLATFORM GUARD: plain POSIX bash, armed as a bare cron entry by
# graphmap-cadence.sh (the ONLY arm point for this worker). It is invoked as
# `bash graph-cadence.sh --corpus-root <path>`, and every script it shells
# (ast-update.sh, graph-publish.sh, merge-on-green.sh) is bash too.
#
# WHY: graphify-out/graph.json is heavily used (139/143 sessions on the day
# this was written) but nothing refreshed or published it on a schedule, so
# it silently rotted -- the shipped graph sat 36 commits behind origin/main.
# Because refreshing was lean-invoke only, the operator repeatedly regenerated
# it by hand and committed it STRAIGHT TO MAIN with a bare, ticketless subject
# (d05ef8ca "update graphify", 913073df ".", 378c21f9/310646da "graphify
# update") -- bypassing the worktree/PR workflow every OTHER change in this
# repo goes through. This script exists to remove the reason that happened:
# a deterministic, unattended runner that measures staleness, refreshes,
# publishes via a PR, and auto-merges it through the sanctioned chokepoint --
# so there is never again a reason to reach for a bare commit on main.
#
# SEQUENCE (every worker's outcome is recorded; see EXIT/LEDGER below):
#   1. git fetch origin (in the PRIMARY checkout -- safe: fetch only updates
#      remote-tracking refs, never the working tree or the checked-out
#      branch, so it cannot disturb a live agent session working there).
#   2. Read built_at_commit out of the SHIPPED graph.json (origin/main's
#      committed blob, via `git show`, not whatever happens to be on disk).
#   3. Measure staleness as `git rev-list --count <built_at_commit>..origin/
#      main` -- NOT `--merges`. himmel squash-merges every PR, so
#      `--count --merges` always returns 0 (there are no merge commits to
#      count) while the true distance is the real number (36, measured at
#      write time) -- getting this wrong makes the cadence never fire.
#   4. Below --threshold: action=skipped, ledger row, exit 0.
#   4a. No tracked graph on origin/main (the steady state) and no --semantic:
#      action=skipped, exit 0 right here -- no lock, no worktree, NO rebuild
#      (the hourly HIMMEL-GraphMapAst-* ast-update.sh run is the
#      one rebuild per cycle; a worktree rebuild here would feed nothing).
#      Before that skip, a live graph in the primary graphify-out that is newer
#      than the graph-data branch and carries a semantic layer is published to
#      it with NO model call (action=published-channel): a paused semantic step
#      cannot leave the branch behind a graph that is already built. The same
#      publish runs after a --semantic step that was a benign skip.
#   5. At/above threshold: run ast-update.sh (the free, AST-only structural
#      refresh) against a DEDICATED worktree -- never the primary checkout.
#   6. graph-publish.sh, invoked with cwd = that worktree, opens/refreshes
#      the publish PR.
#   7. merge-on-green.sh, same cwd, ARMAUTOMERGE=1, lands it. The machine-
#      generated PR class (see graph-publish.sh's PR body) gets
#      no CodeRabbit review -- this cadence must not wait for one; it doesn't.
#   8. One ledger row (this script's own JSONL, see LEDGER below) plus the
#      standard flow-run-ledger start/end pair every other cadence writes,
#      so cadence-audit/staleness tooling is not blind to this worker. Under
#      --semantic with GRAPH_CADENCE_SEMANTIC_BACKEND=claude-api the row also carries batch_id,
#      batch_state (submitted|pending|merged), batch_requests and batch_cost_usd,
#      read from the `semantic-update: BATCH …` line; null on a run with no batch.
#
# WHY A DEDICATED WORKTREE, NOT THE PRIMARY CHECKOUT: graph-publish.sh runs
# `git checkout -B chore/graph-publish-<corpus> ...` in whatever repo it is
# invoked from, and ast-update.sh writes graphify-out/* (tracked files) into
# whatever CORPUS_ROOT it is given. Firing either against the primary
# checkout from cron would switch the branch of a repo live agent sessions
# are working in and leave its tracked graphify-out/ dirty -- exactly the
# temptation that produced the manual bare commits this ticket exists to
# stop. So every mutating worker operates inside a PERSISTENT worktree (see
# WORKTREE_DIR below), created on demand via `git worktree add` off the
# primary -- a worktree has its own HEAD/index and never touches the
# primary's checked-out branch or working tree, which is exactly the
# isolation this needs (proven by test 6 in test-graph-cadence.sh: primary
# branch + `git status --porcelain` are asserted byte-identical before/after
# a full run). NOT /tmp: a cleanup sweep reaping a live worktree registration
# out from under git's `.git/worktrees/<name>` bookkeeping leaves the primary
# checkout's `git worktree list` pointing at a hole, which then has to be
# `git worktree prune`d by hand. ~/.claude/graph-cadence/<corpus-slug> follows
# the same persistent-runner-home convention every sibling cadence in this
# repo already uses (graphmap-cadence.sh's ~/.claude/graphmap-cadence,
# ggs-cadence.sh's ~/.claude/graphify-cadence).
#
# WORKTREE DIRNAME MUST MATCH THE CORPUS SLUG: graph-publish.sh derives its
# PR branch name from `basename "$(git rev-parse --show-toplevel)")`, i.e.
# whatever directory it happens to be invoked from -- it has no
# --corpus-name flag. This script names the worktree
# ~/.claude/graph-cadence/<corpus-slug> (corpus-slug = the sanitized basename
# of CORPUS_ROOT, "himmel" today) FOR EXACTLY THIS REASON: so
# graph-publish.sh's own `basename "$repo_root")` resolves to the SAME slug
# this script predicts and passes to merge-on-green.sh as the PR selector.
# Naming the worktree anything else (e.g. a generic "himmel-worktree") would
# make graph-publish.sh open a PR against branch
# "chore/graph-publish-himmel-worktree", which merge-on-green.sh (told to
# look for "chore/graph-publish-himmel") would never find -- a silent no-op
# merge every single run. See PUBLISH_BRANCH below.
#
# CRON ENVIRONMENT: cron gives no login shell -- no PATH
# beyond a bare default, no HANDOVER_DIR, no tool dirs. Every external command
# this script needs is resolved explicitly near the top (PATH self-heal +
# `command -v` checks that fail LOUDLY, never silently), and HANDOVER_DIR
# comes from the primary checkout's .env via scripts/lib/load-dotenv.sh, the
# same source every other handover-writing script in this repo reads it from
# -- never hardcoded. Verified by test-graph-cadence.sh running the wrapper
# under `env -i`.
#
# NEVER A SILENT rc=0: every failure path sets ACTION=failed, writes both
# ledger rows with the real error text, and exits non-zero. Rc's are captured
# explicitly (this script does NOT `set -e`) so a later step can never mask
# an earlier one's failure -- mirroring scripts/graphify/ggs-cadence.sh's
# rc-preserving convention. One deliberate divergence from ggs-cadence.sh's
# "run every worker regardless, OR every rc together": THIS pipeline's three
# workers are not independent (graph-publish/merge-on-green have nothing to do
# if ast-update produced nothing new), so a failing ast-update SHORT-CIRCUITS
# the remaining workers rather than running them for no reason -- their rc's
# would carry no information ast-update's failure doesn't already give, and
# running graph-publish against a stale/failed refresh risks opening a PR
# with no real content. This is a considered adaptation, not an oversight;
# flagged in the ticket's implementation report as a decision a reviewer
# might reasonably want revisited.
#
# ACTION CLASSIFICATION (ledger `action` field; PR-B panel r2 codex-6: this
# block must stay in sync with step 8's actual rc classification -- it drifted
# once already, see that step's own comment for the full rc table):
#   skipped   -- below --threshold, OR the pipeline lock was held by a
#                concurrent LIVE run (skip-not-wait; see step 5a), OR no
#                tracked graph on origin/main and no --semantic (step 4a:
#                nothing consumes a rebuild) -- nothing else ran either way.
#   failed    -- a genuine error: a STALE pipeline lock (holder gone; never
#                taken over, a human removes it -- step 5a), fetch, the
#                built_at_commit read, rev-list,
#                the worktree identity check, a sync (checkout/reset/clean)
#                failure, ast-update.sh, a graph-publish.sh exit outside
#                {0,5}, OR a merge-on-green.sh exit that is NOT a documented
#                time-resolving deferral (step 8: anything other than rc 14
#                or 15 -- e.g. a missing tool, an unwritable audit sink, a
#                misconfigured base/privacy binding).
#   refreshed -- ast-update.sh succeeded but graph-publish.sh found nothing
#                new to publish (exit 5) -- the local rebuild produced
#                byte-identical tracked output. Not a failure. ALSO this
#                action under --semantic when origin/main no longer tracks
#                graphify-out/graph.json at all (retired from the git tree):
#                there is nothing to publish, the AST refresh runs because the
#                semantic step builds on it (see step 5's own comment), and
#                steps 6-7 (publish/merge) cleanly no-op right after it.
#                Without --semantic that retired path never gets here: step 4a
#                skips it.
#   published -- graph-publish.sh opened/refreshed the PR (exit 0) but
#                merge-on-green.sh did not land it this run, for a genuine,
#                TIME-RESOLVING reason ONLY (rc 14: check-ci gate not green;
#                rc 15: merge attempt failed/indeterminate, incl. a
#                --match-head-commit head-moved abort -- see step 8 and
#                merge-on-green.sh's own exit-code table). Not a failure;
#                the next scheduled run (or an operator) picks it up from
#                here. Any OTHER non-zero merge-on-green.sh rc is `failed`,
#                not `published`.
#   merged    -- the full pipeline landed: refreshed, published, merged.
#   published-channel -- origin/main does not track the graph, and
#                publish-graph-channel.sh pushed the graph to the graph-data
#                branch, or found the branch tip already holding the same files
#                and pushed nothing: either --semantic ran clean and promoted, or
#                the live graph in the primary graphify-out was newer than the branch and
#                carried a semantic layer (no model call; step 4a). A blocked or
#                failed channel publish is `failed`; its error names the file
#                and the rule, never the matched text. The row's graph_head,
#                merges_behind and lag_s say how far behind origin/main the
#                published graph was when it went out (null when its build
#                commit is not in this checkout); graph-lag-report.py replays
#                them.
#
# Usage:
#   graph-cadence.sh [--threshold N] [--corpus-root <path>] [--flow-name <name>] [--semantic]
#
# --flow-name <name>: the flow-run ledger identity every row of this run is
# emitted under. graphmap-cadence.sh OWNS that name (it registers the
# observability entry under it) and hands it down in the armed runner, so the
# registry entry and the ledger rows join by construction. Absent (a hand run),
# the name is derived as graph-publish-<corpus-slug>. Characters outside
# A-Za-z0-9._- are refused rc=2.
#
# --semantic (OFF by default): after the structural refresh, run
# semantic-update.sh on the dedicated worktree with GRAPH_CADENCE_SEMANTIC_BACKEND
# (default claude-cli: subscription, bank-gated; claude-api is an
# explicit opt-in that needs the API lane; ollama is local, zero egress). Under it the per-run `git clean` keeps
# graphify-out/, so the semantic manifest (the change gate) persists between
# fires. A failure alerts through scripts/luna/cadence-alert.sh (worker
# graph-semantic-<corpus-slug>) and fails the run (rc 3); a success clears
# that worker's alert. semantic-update.sh rc 3 (bank at/over threshold) and rc 4
# (promote lock held) are benign skips: no alert, run stays green, except that 3 claude-api fires in a row ending
# over-cap (result word over-cap) raise one alert on worker graph-semantic-<corpus-slug>-over-cap, cleared by the next rc 0.
# Without the flag nothing changes for an armed cadence.
# After a successful semantic step (rc 0) the merged graph (graph.json,
# semantic-manifest.json, semantic-runs.jsonl) is PROMOTED from the worktree's
# graphify-out into the primary checkout's graphify-out -- the directory workers and
# the session-start advisory read -- under the promote lock ast-update.sh takes
# there, waited for (GRAPH_CADENCE_PROMOTE_LOCK_WAIT seconds, default 300; still
# held at the deadline = benign skip, the next fire retries). It runs whether or
# not origin/main tracks a graph, so the retired-path no-op never skips it.
#
# On the retired path (no tracked graph) every ledger write first runs _graph_watch,
# which never changes the run's rc or row: it alerts on worker graph-data-<corpus-slug>
# while the graph-data tip is older than GRAPH_CADENCE_DATA_MAX_AGE_DAYS and the live
# graph is newer (graph-data-status.sh, the one definition himmel-doctor C70 shares), and
# on worker graph-semantic-<corpus-slug>-held while the semantic shrink guard holds a file
# in two merge runs in a row (semantic-merge.py held). Each alert clears when its condition
# does.
#
# THRESHOLD DEFAULT = 15 commits behind. Justified against the measured
# numbers: the shipped graph was 36 commits behind
# origin/main when this was written, with the operator refreshing by hand at
# irregular multi-day intervals. This cadence is armed at a 6-hour interval
# (graphmap-cadence.sh's HIMMEL-GraphPublish-Himmel task), i.e.
# up to 4 checks/day. A threshold of 3 (this repo's typical single-PR commit
# count) would open a publish PR on ALMOST EVERY run -- constant PR churn for
# a marginal freshness gain. 15 sits below half of today's measured 36-commit
# gap: it fires immediately at today's staleness, and in steady state bounds
# the graph's staleness to roughly "at most one busy day's worth of merged
# PRs" rather than the current unbounded, hand-triggered-only gap, while
# still going quiet on days with only a handful of merges (most of the 4
# daily checks skip). This is a starting point, not a measured optimum --
# retune with --threshold if the operator wants tighter or looser freshness.
#
# Environment (test seams — a real cadence run never sets any of these):
#   GRAPH_CADENCE_HIMMEL_ROOT     override the resolved primary checkout root.
#   GRAPH_CADENCE_WORKTREE_DIR    override the dedicated worktree path.
#   GRAPH_CADENCE_AST_UPDATE      override the ast-update.sh path.
#   GRAPH_CADENCE_GRAPH_PUBLISH   override the graph-publish.sh path.
#   GRAPH_CADENCE_MERGE_ON_GREEN  override the merge-on-green.sh path.
#   GRAPH_CADENCE_SEMANTIC_UPDATE override the semantic-update.sh path.
#   GRAPH_CADENCE_ALERT           override the cadence-alert.sh path.
#   GRAPH_CADENCE_PAUSE_MARKER    override the semantic pause marker the lag alert
#                                 names (default
#                                 ${GRAPHMAP_BAT_DIR:-~/.claude/graphmap-cadence}/semantic.paused;
#                                 read only, never created or removed here).
#   GRAPH_CADENCE_DATA_MAX_AGE_DAYS  age of the graph-data tip past which, with a
#                                 newer live graph, the graph-data alert fires
#                                 (default 2).
#   GRAPH_CADENCE_SEMANTIC_BACKEND semantic backend, claude-cli (default), claude-api
#                                 (opt-in; needs HIMMEL_API_LANE=on and
#                                 HIMMEL_API_ACCOUNT, else rc=1) or ollama;
#                                 `api` and `cli` are aliases; any other value
#                                 refuses rc=1.
#   GRAPH_CADENCE_LEDGER_ROOT     override the handover-root resolution
#                                 entirely (bypasses handover_root_ensure AND
#                                 the HANDOVER_DIR-unset refusal below).
#   GRAPH_CADENCE_DOTENV_ROOT     override which dir's .env is read for
#                                 HANDOVER_DIR. Honoured ONLY alongside
#                                 GRAPH_CADENCE_HIMMEL_ROOT (never set in a
#                                 real cadence run) -- lets a hermetic test
#                                 assert the HANDOVER_DIR-unset refusal
#                                 without depending on this checkout's own
#                                 .env happening to be absent.
#
# HANDOVER_DIR is NOT a test seam -- it is the normal, required way this
# script locates <handover-root>/.graph-cadence/ledger.jsonl (via
# scripts/lib/load-dotenv.sh -> scripts/lib/handover-path.sh, same as every
# other handover-writing script in this repo). If it is unset (cron's own
# minimal environment is exactly where this bites) this
# script refuses LOUDLY rather than let handover_root_ensure silently
# `mkdir -p` himmel's own Mode A handovers/ stub and write the cadence
# ledger straight into the git repo it publishes. The refusal still lands in
# the runner's per-fire log AND a flow-run-ledger error row (both resolve
# independently of HANDOVER_DIR) -- see the block itself for the full
# rationale. Set it via /handover-setup, or docs/internals/handover-system.md.
#
# Exit codes:
#   0  skipped (below threshold), refreshed, published, published-channel, or merged
#   1  usage error
#   2  environment unusable (HOME unresolvable, required tool missing,
#      HANDOVER_DIR unset or unresolvable)
#   3  a pipeline worker failed (action=failed in the ledger; see stderr)
#   4  the run itself completed (or failed) but its OWN ledger.jsonl append
#      failed (disk full, permissions, etc.) -- the run is UNRECORDED; see
#      stderr. Distinct from every other code so an append failure can never
#      be confused with a genuine pipeline failure or a usage/environment
#      problem (PR-B panel r1, codex-6: the ledger IS the report).
set -uo pipefail

command -v dirname >/dev/null 2>&1 && command -v date >/dev/null 2>&1 \
    && command -v git >/dev/null 2>&1 && command -v mkdir >/dev/null 2>&1 \
    && command -v grep >/dev/null 2>&1 \
    || PATH="/usr/local/bin:/usr/bin:/bin:$PATH"
export PATH

usage() {
    cat <<'EOF'
usage: graph-cadence.sh [--threshold N] [--corpus-root <path>] [--flow-name <name>] [--semantic]

Refresh + publish himmel's graphify graph on a cadence: measures how many
commits origin/main is ahead of the shipped graph.json's built_at_commit,
and -- at/above --threshold -- runs ast-update.sh, graph-publish.sh, and
merge-on-green.sh (ARMAUTOMERGE=1) against a DEDICATED worktree, never the
primary checkout. See this script's header for the full design.

Optional:
  --threshold N       Commits-behind floor to trigger a refresh+publish.
                       Default: 15 (see header for the measured trade-off).
  --corpus-root <path> MUST equal the resolved primary checkout (default:
                       that same value, so the flag is normally unnecessary).
                       NOT a real multi-corpus switch: fetch, staleness
                       measurement, and the dedicated worktree's source all
                       still target the primary checkout regardless of this
                       value -- a different --corpus-root is REFUSED outright
                       (rc=1) rather than silently publishing the wrong
                       corpus. himmel is the only corpus wired for v1; a real
                       second corpus needs this flag made genuinely end-to-end
                       first (see docs).
  --flow-name <name>  Flow-run ledger name for this run (A-Za-z0-9._- only,
                       else rc=2). Default: graph-publish-<corpus-slug>.
  --semantic          Also run the incremental semantic step (backend from
                       GRAPH_CADENCE_SEMANTIC_BACKEND, default claude-cli)
                       after the structural refresh. OFF by default.
EOF
}

THRESHOLD=15
CORPUS_ROOT_OVERRIDE=""
SEMANTIC=0
FLOW_NAME_OVERRIDE=""
FLOW_NAME_GIVEN=0
while [ $# -gt 0 ]; do
    case "$1" in
        --threshold)
            [ $# -ge 2 ] || { echo "ERR graph-cadence: --threshold requires a value" >&2; exit 1; }
            THRESHOLD="$2"; shift 2 ;;
        --threshold=*) THRESHOLD="${1#--threshold=}"; shift ;;
        --corpus-root)
            [ $# -ge 2 ] || { echo "ERR graph-cadence: --corpus-root requires a value" >&2; exit 1; }
            CORPUS_ROOT_OVERRIDE="$2"; shift 2 ;;
        --corpus-root=*) CORPUS_ROOT_OVERRIDE="${1#--corpus-root=}"; shift ;;
        --flow-name)
            [ $# -ge 2 ] || { echo "ERR graph-cadence: --flow-name requires a value" >&2; exit 1; }
            FLOW_NAME_OVERRIDE="$2"; FLOW_NAME_GIVEN=1; shift 2 ;;
        --flow-name=*) FLOW_NAME_OVERRIDE="${1#--flow-name=}"; FLOW_NAME_GIVEN=1; shift ;;
        --semantic) SEMANTIC=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERR graph-cadence: unknown arg: $1" >&2; usage >&2; exit 1 ;;
    esac
done
case "$THRESHOLD" in
    ''|*[!0-9]*) echo "ERR graph-cadence: --threshold must be a non-negative integer, got: $THRESHOLD" >&2; exit 1 ;;
esac

if [ "$FLOW_NAME_GIVEN" = 1 ]; then
    case "$FLOW_NAME_OVERRIDE" in
        ''|*[!A-Za-z0-9._-]*) echo "ERR graph-cadence: --flow-name must be a non-empty name of A-Za-z0-9._- only" >&2; exit 2 ;;
    esac
fi

command -v git >/dev/null 2>&1 || { echo "ERR graph-cadence: 'git' not on PATH" >&2; exit 2; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=../lib/prim.sh
. "$REPO_ROOT/scripts/lib/prim.sh" || exit 2
# shellcheck source=../lib/worktree-prune-scoped.sh
. "$REPO_ROOT/scripts/lib/worktree-prune-scoped.sh" || exit 2

resolve_himmel_root() {
    local common_dir
    common_dir="$(git -C "$SCRIPT_DIR" rev-parse --git-common-dir 2>/dev/null)" || return 1
    [ -n "$common_dir" ] || return 1
    case "$common_dir" in
        /*) : ;;
        *) common_dir="$SCRIPT_DIR/$common_dir" ;;
    esac
    (cd "$(dirname "$common_dir")" 2>/dev/null && pwd)
}
if [ -n "${GRAPH_CADENCE_HIMMEL_ROOT:-}" ]; then
    HIMMEL_ROOT="$GRAPH_CADENCE_HIMMEL_ROOT"
elif HIMMEL_ROOT="$(resolve_himmel_root)" && [ -n "$HIMMEL_ROOT" ]; then
    :
else
    echo "ERR graph-cadence: could not resolve the primary checkout via git (git unavailable, not inside a repo, or rev-parse failed)" >&2
    exit 2
fi
[ -d "$HIMMEL_ROOT/.git" ] || [ -f "$HIMMEL_ROOT/.git" ] || {
    echo "ERR graph-cadence: resolved HIMMEL_ROOT '$HIMMEL_ROOT' is not a git checkout" >&2
    exit 2
}

CORPUS_ROOT="${CORPUS_ROOT_OVERRIDE:-$HIMMEL_ROOT}"
[ -d "$CORPUS_ROOT" ] || { echo "ERR graph-cadence: --corpus-root '$CORPUS_ROOT' is not a directory" >&2; exit 2; }
_corpus_root_canon="$(cd "$CORPUS_ROOT" && pwd)"
_himmel_root_canon="$(cd "$HIMMEL_ROOT" && pwd)"
if [ "$_corpus_root_canon" != "$_himmel_root_canon" ]; then
    echo "ERR graph-cadence: --corpus-root '$CORPUS_ROOT' is not the resolved primary checkout ('$HIMMEL_ROOT') -- himmel is the only corpus this script is wired for in v1. Fetch, staleness measurement, and the dedicated worktree's source all still target the primary checkout regardless of --corpus-root, so a different value would silently publish HIMMEL's graph while claiming to operate on something else. Omit --corpus-root, or pass the primary checkout's own path." >&2
    exit 1
fi

AST_UPDATE="${GRAPH_CADENCE_AST_UPDATE:-$SCRIPT_DIR/ast-update.sh}"
GRAPH_PUBLISH="${GRAPH_CADENCE_GRAPH_PUBLISH:-$SCRIPT_DIR/graph-publish.sh}"
MERGE_ON_GREEN="${GRAPH_CADENCE_MERGE_ON_GREEN:-$REPO_ROOT/scripts/handover/merge-on-green.sh}"
SEMANTIC_UPDATE="${GRAPH_CADENCE_SEMANTIC_UPDATE:-$SCRIPT_DIR/semantic-update.sh}"
CHANNEL_PUBLISH="${GRAPH_CADENCE_CHANNEL_PUBLISH:-$SCRIPT_DIR/publish-graph-channel.sh}"
CHANNEL_REMOTE="${GRAPH_CADENCE_CHANNEL_REMOTE:-origin}"
. "$REPO_ROOT/scripts/lib/llm-backend.sh"
SEMANTIC_BACKEND="$(llm_backend_resolve "${GRAPH_CADENCE_SEMANTIC_BACKEND:-claude-cli}")" || {
    echo "ERR graph-cadence: GRAPH_CADENCE_SEMANTIC_BACKEND='${GRAPH_CADENCE_SEMANTIC_BACKEND:-}' is not accepted -- claude-cli, claude-api or ollama only" >&2
    exit 1
}
if [ "$SEMANTIC" -eq 1 ] && [ "$SEMANTIC_BACKEND" = "claude-api" ] && ! llm_backend_api_ready_graph; then
    echo "ERR graph-cadence: GRAPH_CADENCE_SEMANTIC_BACKEND=claude-api needs HIMMEL_API_LANE=on and HIMMEL_API_ACCOUNT (A, B, C or auto) in the launching environment -- refusing, no claude-cli fallback" >&2
    exit 1
fi
CADENCE_ALERT="${GRAPH_CADENCE_ALERT:-$REPO_ROOT/scripts/luna/cadence-alert.sh}"
for _f in "$AST_UPDATE" "$GRAPH_PUBLISH" "$MERGE_ON_GREEN"; do
    [ -f "$_f" ] || { echo "ERR graph-cadence: required script missing: $_f" >&2; exit 2; }
done

if [ -z "${HOME:-}" ]; then
    HOME="$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6)"
fi
if [ -z "${HOME:-}" ] && command -v dscl >/dev/null 2>&1; then
    HOME="$(dscl . -read "/Users/$(id -un)" NFSHomeDirectory 2>/dev/null | sed -n 's/^NFSHomeDirectory: //p')"
fi
if [ -z "${HOME:-}" ] || [ ! -d "$HOME" ]; then
    echo "ERR graph-cadence: HOME is unset/unresolvable and no passwd fallback was found -- refusing to guess a persistent worktree location (never /tmp; see header). Set HOME in the environment this fires under." >&2
    exit 2
fi
export HOME

PAUSE_MARKER="${GRAPH_CADENCE_PAUSE_MARKER:-${GRAPHMAP_BAT_DIR:-$HOME/.claude/graphmap-cadence}/semantic.paused}"

_corpus_basename="$(basename "$CORPUS_ROOT")"
CORPUS_SLUG="$(printf '%s' "$_corpus_basename" | tr -c 'A-Za-z0-9._-' '-' | sed -e 's/-\{2,\}/-/g' -e 's/^-//' -e 's/-$//')"
[ -n "$CORPUS_SLUG" ] || CORPUS_SLUG="repo"
WORKTREE_DIR="${GRAPH_CADENCE_WORKTREE_DIR:-$HOME/.claude/graph-cadence/$CORPUS_SLUG}"
PUBLISH_BRANCH="chore/graph-publish-${CORPUS_SLUG}"
LOG_FILE="$WORKTREE_DIR.log"
FLOW_NAME="${FLOW_NAME_OVERRIDE:-graph-publish-${CORPUS_SLUG}}"

# shellcheck source=../lib/flow-run-ledger.sh
# shellcheck disable=SC1091
_door_rc=0
bash "$REPO_ROOT/scripts/lib/test-run-guard" check graph-cadence "$WORKTREE_DIR" "$HIMMEL_ROOT/graphify-out" || _door_rc=$?
[ "$_door_rc" -ne 77 ] || exit 77

. "$REPO_ROOT/scripts/lib/flow-run-ledger.sh"
START_TS=$(date -u +%s)
RUN_ID=$(_fr_emit_append_start "$FLOW_NAME" "" "" "" "" "graph-cadence" "$LOG_FILE" "$$")

# shellcheck source=../lib/load-dotenv.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/load-dotenv.sh"
DOTENV_ROOT_FOR_LOAD="$REPO_ROOT"
if [ -n "${GRAPH_CADENCE_HIMMEL_ROOT:-}" ] && [ -n "${GRAPH_CADENCE_DOTENV_ROOT:-}" ]; then
    DOTENV_ROOT_FOR_LOAD="$GRAPH_CADENCE_DOTENV_ROOT"
fi
load_dotenv --root "$DOTENV_ROOT_FOR_LOAD" HANDOVER_DIR
# shellcheck source=../lib/handover-path.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/handover-path.sh"

if [ -z "${GRAPH_CADENCE_LEDGER_ROOT:-}" ] && [ -z "${HANDOVER_DIR:-}" ]; then
    _msg="HANDOVER_DIR is unset (not in the environment, not in $REPO_ROOT/.env) -- refusing to fall back to himmel's own handovers/ stub (Mode A), which would write this cadence's ledger straight into the git repo it publishes. Set HANDOVER_DIR (see /handover-setup, or docs/internals/handover-system.md) in whatever environment this fires under -- cron included."
    echo "ERR graph-cadence: $_msg" >&2
    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
    printf '[%s] ERR graph-cadence: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$_msg" >> "$LOG_FILE" 2>/dev/null || true
    _fr_emit_append_end "$FLOW_NAME" "$RUN_ID" "" 2 error "" "$_msg"
    exit 2
fi
if [ -n "${GRAPH_CADENCE_LEDGER_ROOT:-}" ]; then
    LEDGER_ROOT="$GRAPH_CADENCE_LEDGER_ROOT"
elif LEDGER_ROOT="$(cd "$REPO_ROOT" && handover_root_ensure)" && [ -n "$LEDGER_ROOT" ]; then
    :
else
    _msg="HANDOVER_DIR is set but does not resolve to a usable handover root -- cannot write the ledger row"
    echo "ERR graph-cadence: $_msg" >&2
    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
    printf '[%s] ERR graph-cadence: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$_msg" >> "$LOG_FILE" 2>/dev/null || true
    _fr_emit_append_end "$FLOW_NAME" "$RUN_ID" "" 2 error "" "$_msg"
    exit 2
fi
_door_rc=0
bash "$REPO_ROOT/scripts/lib/test-run-guard" check graph-cadence "$LEDGER_ROOT" || _door_rc=$?
if [ "$_door_rc" -eq 77 ]; then
    _fr_emit_append_end "$FLOW_NAME" "$RUN_ID" "" 77 error "" "refused: a test on the station would write the real ledger root"
    exit 77
fi
LEDGER_DIR="$LEDGER_ROOT/.graph-cadence"
if ! mkdir -p "$LEDGER_DIR"; then
    _msg="could not create $LEDGER_DIR"
    echo "ERR graph-cadence: $_msg" >&2
    _fr_emit_append_end "$FLOW_NAME" "$RUN_ID" "" 2 error "" "$_msg"
    exit 2
fi
LEDGER_FILE="$LEDGER_DIR/ledger.jsonl"

ACTION="failed"
ERROR=""
PR_REF=""
GRAPH_HEAD=""
MERGES_BEHIND=""
FINAL_RC=0
BATCH_ID=""
BATCH_STATE=""
BATCH_REQUESTS=""
BATCH_COST=""

_graph_watch() {
    [ "${PUBLISH_POSSIBLE:-1}" = 0 ] || return 0
    local data_worker="graph-data-${CORPUS_SLUG:-repo}" held_worker="graph-semantic-${CORPUS_SLUG:-repo}-held"
    local log="${_run_log:-$LOG_FILE}" line="" rc=0 reason cause held="" n
    if [ "$ACTION" = "published-channel" ]; then
        bash "$CADENCE_ALERT" clear "$data_worker" >/dev/null 2>&1
    else
        line=$(bash "$SCRIPT_DIR/graph-data-status.sh" --repo "$HIMMEL_ROOT" --out "$HIMMEL_ROOT/graphify-out" \
            --remote "$CHANNEL_REMOTE" --pause-marker "$PAUSE_MARKER" \
            --max-age-days "${GRAPH_CADENCE_DATA_MAX_AGE_DAYS:-2}" 2>/dev/null) || rc=$?
        case "$rc" in
            1)
                reason="${line#graph-data: LAG }"
                cause="${reason#*; cause: }"
                bash "$CADENCE_ALERT" fail "$data_worker" "$reason" "$log" "$cause" \
                    "run bash scripts/graphify/graph-cadence.sh by hand: it publishes the live graph with no model call" >/dev/null 2>&1
                ;;
            0|4) bash "$CADENCE_ALERT" clear "$data_worker" >/dev/null 2>&1 ;;
        esac
    fi
    held=$(python3 "$SCRIPT_DIR/semantic-merge.py" held --out "$HIMMEL_ROOT/graphify-out" 2>/dev/null) || held=""
    if [ -n "$held" ]; then
        n=$(printf '%s\n' "$held" | grep -c .)
        bash "$CADENCE_ALERT" fail "$held_worker" \
            "the semantic shrink guard held $n file(s) in two runs in a row: $(printf '%s\n' "$held" | awk 'NR>1{printf "; "} {printf "%s", $0}')" \
            "$log" "each new extraction dropped labels the old nodes had" \
            "nothing if the next run stamps it (a second extraction of unchanged content is accepted); if it stays held, read the file and its old nodes" >/dev/null 2>&1
    else
        bash "$CADENCE_ALERT" clear "$held_worker" >/dev/null 2>&1
    fi
    return 0
}

_write_ledger() {
    _graph_watch
    local head_sha end_ts dur outcome
    head_sha=$(git -C "$HIMMEL_ROOT" rev-parse --verify --quiet origin/main 2>/dev/null || echo "")
    end_ts=$(date -u +%s)
    dur=$(( end_ts - START_TS ))
    local line
    local batch_cost_json=null
    case "$BATCH_COST" in '' | *[!0-9.]* | *.*.*) ;; *) batch_cost_json=$BATCH_COST ;; esac
    local lag_s="" _t_graph _t_head
    if [ -n "$GRAPH_HEAD" ] && [ -n "$head_sha" ]; then
        _t_graph=$(git -C "$HIMMEL_ROOT" show -s --format=%ct "${GRAPH_HEAD}^{commit}" 2>/dev/null) || _t_graph=""
        _t_head=$(git -C "$HIMMEL_ROOT" show -s --format=%ct "$head_sha" 2>/dev/null) || _t_head=""
        case "$_t_graph$_t_head" in
            '' | *[!0-9]*) ;;
            *) [ -n "$_t_graph" ] && [ -n "$_t_head" ] && lag_s=$(( _t_head > _t_graph ? _t_head - _t_graph : 0 )) ;;
        esac
    fi
    line=$(printf '{"ts":%s,"head":%s,"graph_head":%s,"merges_behind":%s,"lag_s":%s,"action":%s,"pr":%s,"duration_s":%s,"error":%s,"batch_id":%s,"batch_state":%s,"batch_requests":%s,"batch_cost_usd":%s}' \
        "$(_fr_json_str "$(date -u +%Y-%m-%dT%H:%M:%SZ)")" \
        "$(_fr_json_null_str "$head_sha")" \
        "$(_fr_json_null_str "$GRAPH_HEAD")" \
        "$(_fr_json_int "${MERGES_BEHIND:-}")" \
        "$(_fr_json_int "$lag_s")" \
        "$(_fr_json_str "$ACTION")" \
        "$(_fr_json_null_str "$PR_REF")" \
        "$(_fr_json_int "$dur")" \
        "$(_fr_json_null_str "$ERROR")" \
        "$(_fr_json_null_str "$BATCH_ID")" \
        "$(_fr_json_null_str "$BATCH_STATE")" \
        "$(_fr_json_int "$BATCH_REQUESTS")" \
        "$batch_cost_json")
    local _ledger_append_rc=0
    printf '%s\n' "$line" >> "$LEDGER_FILE" || _ledger_append_rc=$?

    case "$ACTION" in
        failed)             outcome=error ;;
        skipped)             outcome=complete ;;
        refreshed|published|published-channel|merged) outcome=complete ;;
        *)                   outcome=error ;;
    esac
    [ "$_ledger_append_rc" -eq 0 ] || outcome=error
    _fr_emit_append_end "$FLOW_NAME" "$RUN_ID" "" "$FINAL_RC" "$outcome" "" "${ERROR:-$ACTION}"

    if [ "$_ledger_append_rc" -ne 0 ]; then
        echo "ERR graph-cadence: could not append to ledger $LEDGER_FILE (rc=$_ledger_append_rc) -- this run's outcome (action=$ACTION) is UNRECORDED. Treating this as a hard failure regardless of the pipeline's own result." >&2
        exit 4
    fi
}

_fail() {
    ACTION="failed"
    ERROR="$1"
    FINAL_RC=3
    echo "ERR graph-cadence: $1" >&2
    _write_ledger
    exit 3
}

if ! git -C "$HIMMEL_ROOT" fetch origin >/dev/null 2>&1; then
    _fail "git fetch origin failed"
fi

if ! git -C "$HIMMEL_ROOT" rev-parse --verify -q origin/main >/dev/null; then
    _fail "origin/main does not resolve after git fetch origin"
fi
PUBLISH_POSSIBLE=1
GRAPH_JSON_OBJECT_UNREADABLE=0
if ! git -C "$HIMMEL_ROOT" cat-file -e "origin/main:graphify-out/graph.json" 2>/dev/null; then
    PUBLISH_POSSIBLE=0
    if [ -n "$(git -C "$HIMMEL_ROOT" ls-tree origin/main -- graphify-out/graph.json 2>/dev/null)" ]; then
        GRAPH_JSON_OBJECT_UNREADABLE=1
        echo "graph-cadence: WARN graphify-out/graph.json is listed in origin/main's tree but its object could not be read (corrupt or partial clone?) -- treating as unpublishable this run, NOT the permanent retired-path skip" >&2
    fi
fi

if [ "$PUBLISH_POSSIBLE" -eq 1 ]; then
    _shipped_graph=$(git -C "$HIMMEL_ROOT" show origin/main:graphify-out/graph.json 2>/dev/null) \
        || _fail "could not read origin/main:graphify-out/graph.json despite cat-file -e succeeding"
    GRAPH_HEAD=$(printf '%s' "$_shipped_graph" \
        | grep -o '"built_at_commit"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 \
        | sed -E 's/.*"built_at_commit"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/')
    [ -n "$GRAPH_HEAD" ] || _fail "graphify-out/graph.json has no (or an empty) built_at_commit field"

    MERGES_BEHIND=$(git -C "$HIMMEL_ROOT" rev-list --count "${GRAPH_HEAD}..origin/main" 2>&1) \
        || _fail "git rev-list --count ${GRAPH_HEAD}..origin/main failed: $MERGES_BEHIND"
    case "$MERGES_BEHIND" in
        ''|*[!0-9]*) _fail "git rev-list produced a non-numeric count: $MERGES_BEHIND" ;;
    esac

    if [ "$MERGES_BEHIND" -lt "$THRESHOLD" ]; then
        ACTION="skipped"
        FINAL_RC=0
        echo "graph-cadence: $MERGES_BEHIND commit(s) behind origin/main, below threshold $THRESHOLD -- skipping"
        _write_ledger
        exit 0
    fi
    echo "graph-cadence: $MERGES_BEHIND commit(s) behind origin/main (threshold $THRESHOLD) -- refreshing"
elif [ "$GRAPH_JSON_OBJECT_UNREADABLE" -eq 1 ]; then
    :
else
    echo "graph-cadence: origin/main does not track graphify-out/graph.json (retired from the git tree) -- there is no PR to open or merge; the graph publishes to the graph-data branch instead"
fi

SEM_PROMOTE_LOCK="$HIMMEL_ROOT/graphify-out/.promote.lock"
SEM_PROMOTE_LOCK_HELD=0
SEM_PROMOTE_LOCK_TOKEN=""  # gitleaks:allow
SEM_PROMOTE_WAIT_S=0
SEM_PROMOTED=0
_sem_promote_lock_release() {
    local cur=""
    [ "$SEM_PROMOTE_LOCK_HELD" -eq 1 ] || return 0
    SEM_PROMOTE_LOCK_HELD=0
    cur=$(cat "$SEM_PROMOTE_LOCK/owner" 2>/dev/null) || cur=""
    [ "$cur" = "$SEM_PROMOTE_LOCK_TOKEN" ] && rm -rf "$SEM_PROMOTE_LOCK" 2>/dev/null
    return 0
}
_sem_promote_lock_acquire() {
    local what="$1" wait_s="${GRAPH_CADENCE_PROMOTE_LOCK_WAIT:-300}" waited=0 gone=0
    case "$wait_s" in ''|*[!0-9]*) wait_s=300 ;; esac
    SEM_PROMOTE_WAIT_S="$wait_s"
    # prim-ok: the lock must be the mkdir directory ast-update.sh and semantic-update.sh take; with_lock's flock record would not exclude them
    until mkdir "$SEM_PROMOTE_LOCK" 2>/dev/null; do
        if [ ! -d "$SEM_PROMOTE_LOCK" ]; then
            gone=$((gone + 1))
            [ "$gone" -lt 3 ] || _fail "$what: could not create the promote lock $SEM_PROMOTE_LOCK (not held by another refresh)"
            continue
        fi
        if [ "$waited" -eq 0 ]; then
            echo "graph-cadence: waiting for promote lock $SEM_PROMOTE_LOCK (held by another graph refresh), up to ${wait_s}s"
        fi
        [ "$waited" -lt "$wait_s" ] || return 1
        sleep 1; waited=$((waited + 1))
    done
    SEM_PROMOTE_LOCK_TOKEN="$$-$RANDOM"
    SEM_PROMOTE_LOCK_HELD=1
    if ! { printf '%s\n' "$SEM_PROMOTE_LOCK_TOKEN" > "$SEM_PROMOTE_LOCK/owner" \
           && date -u +%s > "$SEM_PROMOTE_LOCK/acquired"; } 2>/dev/null; then
        _sem_promote_lock_release
        _fail "$what: could not stamp the promote lock $SEM_PROMOTE_LOCK"
    fi
    return 0
}

_published_build_commit() {
    printf '%s\n' "$1" | sed -En 's/^publish-graph-channel: (published graph-data|graph-data unchanged at) .* \(built at ([0-9a-fA-F]{7,40})\)$/\2/p' | tail -n 1
}

_publish_live_if_newer() {
    local live_out="$HIMMEL_ROOT/graphify-out" line="" st_rc=0 live snap f ch_rc=0 ch_out
    line=$(bash "$SCRIPT_DIR/graph-data-status.sh" --repo "$HIMMEL_ROOT" --out "$live_out" --remote "$CHANNEL_REMOTE" 2>/dev/null) || st_rc=$?
    case "$st_rc" in 1|4) ;; *) return 1 ;; esac
    case "$line" in *"semantic layer: yes"*) ;; *) return 1 ;; esac
    live=$(bash "$SCRIPT_DIR/check-graph-freshness.sh" --out "$live_out" --print-built-at 2>/dev/null) || return 1
    snap=$(tmpdir) || _fail "graph-data publish: could not create a snapshot dir"
    if ! _sem_promote_lock_acquire "graph-data publish"; then
        echo "graph-cadence: WARN the live graph was NOT published to graph-data -- promote lock $SEM_PROMOTE_LOCK still held after ${SEM_PROMOTE_WAIT_S}s; the next fire retries" >&2
        rm -rf "$snap"
        return 1
    fi
    for f in graph.json GRAPH_REPORT.md manifest.json semantic-manifest.json; do
        [ -f "$live_out/$f" ] || continue
        cp "$live_out/$f" "$snap/$f" || { _sem_promote_lock_release; rm -rf "$snap"; _fail "graph-data publish: could not snapshot $live_out/$f"; }
    done
    _sem_promote_lock_release
    echo "graph-cadence: the live graph (built at ${live:0:7}) is newer than graph-data and carries a semantic layer -- publishing it to graph-data with no model call"
    ch_out=$(bash "$CHANNEL_PUBLISH" --src "$snap" --repo "$HIMMEL_ROOT" --remote "$CHANNEL_REMOTE" --log "${_run_log:-$LOG_FILE}" 2>&1) || ch_rc=$?
    rm -rf "$snap"
    printf '%s\n' "$ch_out"
    [ "$ch_rc" -eq 0 ] || _fail "graph-data publish failed (exit $ch_rc): $(printf '%s\n' "$ch_out" | grep '^publish-graph-channel: BLOCKED ' | tail -n 1)"
    ACTION="published-channel"
    GRAPH_HEAD=$(_published_build_commit "$ch_out")
    if [ -n "$GRAPH_HEAD" ]; then
        MERGES_BEHIND=$(git -C "$HIMMEL_ROOT" rev-list --count "${GRAPH_HEAD}..origin/main" 2>/dev/null) || MERGES_BEHIND=""
        case "$MERGES_BEHIND" in '' | *[!0-9]*) MERGES_BEHIND="" ;; esac
    fi
    FINAL_RC=0
    return 0
}

if [ "$PUBLISH_POSSIBLE" -eq 0 ] && [ "$SEMANTIC" -eq 0 ] && [ "$GRAPH_JSON_OBJECT_UNREADABLE" -eq 0 ]; then
    trap _sem_promote_lock_release EXIT
    if _publish_live_if_newer; then
        _write_ledger
        exit 0
    fi
    ACTION="skipped"
    FINAL_RC=0
    echo "graph-cadence: skipping the rebuild -- nothing consumes it (no tracked graph to publish, no --semantic step); the hourly AST cadence (ast-update.sh) already rebuilds the graph workers read"
    _write_ledger
    exit 0
fi

mkdir -p "$(dirname "$WORKTREE_DIR")" || _fail "could not create $(dirname "$WORKTREE_DIR")"

PIPELINE_LOCK="${WORKTREE_DIR}.lock"
PIPELINE_LOCK_HELD=0
PIPELINE_LOCK_TOKEN=""
PIPELINE_LOCK_HEARTBEAT_PID=""
PIPELINE_LOCK_HOST=$(uname -n 2>/dev/null) || PIPELINE_LOCK_HOST=""
[ -n "$PIPELINE_LOCK_HOST" ] || PIPELINE_LOCK_HOST="unknown-host"
PIPELINE_LOCK_HEARTBEAT_SECONDS=30
PIPELINE_LOCK_STALE_SECONDS=600
if [ -n "${GRAPH_CADENCE_HIMMEL_ROOT:-}" ]; then
    case "${GRAPH_CADENCE_LOCK_HEARTBEAT_SECONDS:-}" in
        ''|*[!0-9]*|0) ;;
        *) PIPELINE_LOCK_HEARTBEAT_SECONDS="$GRAPH_CADENCE_LOCK_HEARTBEAT_SECONDS" ;;
    esac
fi
# shellcheck disable=SC2329,SC2317  # invoked only via `trap ... EXIT` below
_pipeline_lock_release() {
    local cur=""
    _sem_promote_lock_release
    if [ -n "$PIPELINE_LOCK_HEARTBEAT_PID" ]; then
        kill "$PIPELINE_LOCK_HEARTBEAT_PID" 2>/dev/null || true
        wait "$PIPELINE_LOCK_HEARTBEAT_PID" 2>/dev/null || true
        PIPELINE_LOCK_HEARTBEAT_PID=""
    fi
    if [ "$PIPELINE_LOCK_HELD" -eq 1 ]; then
        PIPELINE_LOCK_HELD=0
        [ -d "$PIPELINE_LOCK" ] || return 0
        cur=$(cat "$PIPELINE_LOCK/owner" 2>/dev/null) || cur=""
        if [ "$cur" != "$PIPELINE_LOCK_TOKEN" ]; then
            echo "graph-cadence: WARN pipeline lock $PIPELINE_LOCK no longer carries this run's owner token -- not removing another run's lock" >&2
            return 0
        fi
        rm -rf "$PIPELINE_LOCK" 2>/dev/null || true
    fi
}
trap _pipeline_lock_release EXIT
_pipeline_lock_is_ours() {
    local cur=""
    cur=$(cat "$PIPELINE_LOCK/owner" 2>/dev/null) || cur=""
    [ -n "$PIPELINE_LOCK_TOKEN" ] && [ "$cur" = "$PIPELINE_LOCK_TOKEN" ]
}
_pipeline_lock_stamp_heartbeat() {
    local stamp
    stamp=$(date -u +%s 2>/dev/null) || return "$?"
    atomic_write "$PIPELINE_LOCK/heartbeat" <<< "$stamp" 2>/dev/null
}
PIPELINE_LOCK_VERDICT=""
_pipeline_lock_describe() {
    local pid host stamp now hb_age="" acq_age="" hb_raw pid_alive=0
    pid=$(cat "$PIPELINE_LOCK/pid" 2>/dev/null) || pid=""
    hb_raw=$(cat "$PIPELINE_LOCK/heartbeat" 2>/dev/null) || hb_raw=""
    if [ -z "$pid" ] || [ -z "$hb_raw" ]; then
        sleep 1
        pid=$(cat "$PIPELINE_LOCK/pid" 2>/dev/null) || pid=""
        hb_raw=$(cat "$PIPELINE_LOCK/heartbeat" 2>/dev/null) || hb_raw=""
    fi
    case "$pid" in ''|*[!0-9]*) pid="" ;; esac
    host=$(cat "$PIPELINE_LOCK/host" 2>/dev/null) || host=""
    now=$(date -u +%s)
    stamp=$hb_raw
    case "$stamp" in ''|*[!0-9]*) ;; *) hb_age=$(( now - stamp )) ;; esac
    stamp=$(cat "$PIPELINE_LOCK/acquired" 2>/dev/null) || stamp=""
    case "$stamp" in ''|*[!0-9]*) ;; *) acq_age=$(( now - stamp )) ;; esac
    if [ -n "$pid" ] && [ "$host" = "$PIPELINE_LOCK_HOST" ] && kill -0 "$pid" 2>/dev/null; then
        pid_alive=1
        if [ -n "$hb_age" ] && [ "$hb_age" -lt "$PIPELINE_LOCK_STALE_SECONDS" ]; then
            PIPELINE_LOCK_VERDICT="holder pid $pid is alive, acquired ${acq_age:-?}s ago"
            return 0
        fi
    fi
    if [ -n "$pid" ] && [ "$host" != "$PIPELINE_LOCK_HOST" ] && [ -n "$hb_age" ] \
        && [ "$hb_age" -lt "$PIPELINE_LOCK_STALE_SECONDS" ]; then
        PIPELINE_LOCK_VERDICT="holder pid $pid on host ${host:-unknown}, last heartbeat ${hb_age}s ago"
        return 0
    fi
    if [ "$pid_alive" -eq 1 ]; then
        PIPELINE_LOCK_VERDICT="stale: holder pid $pid is alive but its heartbeat is not fresh (pid reused by an unrelated process? host ${host:-unknown}, acquired ${acq_age:-?}s ago, last heartbeat ${hb_age:-?}s ago)"
        return 1
    fi
    PIPELINE_LOCK_VERDICT="stale: holder pid ${pid:-unknown} dead (host ${host:-unknown}, acquired ${acq_age:-?}s ago, last heartbeat ${hb_age:-?}s ago)"
    return 1
}
_pipeline_lock_try_acquire() {
    # prim-ok: skip-not-wait, host/heartbeat classification and token-checked release require the persistent directory protocol.
    mkdir "$PIPELINE_LOCK" 2>/dev/null || return 1
    PIPELINE_LOCK_TOKEN="$$-$RANDOM"
    PIPELINE_LOCK_HELD=1
    if ! { printf '%s\n' "$$" > "$PIPELINE_LOCK/pid" \
           && printf '%s\n' "$PIPELINE_LOCK_TOKEN" > "$PIPELINE_LOCK/owner" \
           && printf '%s\n' "$PIPELINE_LOCK_HOST" > "$PIPELINE_LOCK/host" \
           && _pipeline_lock_stamp_heartbeat \
           && date -u +%s > "$PIPELINE_LOCK/acquired"; } 2>/dev/null; then
        PIPELINE_LOCK_HELD=0
        rm -rf "$PIPELINE_LOCK" 2>/dev/null || true
        _fail "pipeline lock acquired but its pid/owner/host/heartbeat stamps could not be written ($PIPELINE_LOCK) -- released again"
    fi
    (
        trap - EXIT
        while kill -0 "$$" 2>/dev/null && _pipeline_lock_is_ours; do
            _pipeline_lock_stamp_heartbeat || true
            sleep "$PIPELINE_LOCK_HEARTBEAT_SECONDS"
        done
    ) </dev/null >/dev/null 2>&1 &
    PIPELINE_LOCK_HEARTBEAT_PID=$!
    return 0
}
if ! _pipeline_lock_try_acquire; then
    if ! _pipeline_lock_describe; then
        _fail "pipeline lock $PIPELINE_LOCK is $PIPELINE_LOCK_VERDICT -- this run did NOT fire, and no run ever takes over a lock (see scripts/luna/qmd-cadence.sh). Remove that directory by hand to resume the cadence: rm -rf '$PIPELINE_LOCK'"
    fi
    ACTION="skipped"
    ERROR="pipeline lock $PIPELINE_LOCK held by a concurrent graph-cadence run ($PIPELINE_LOCK_VERDICT) -- skip-not-wait, retried on the next scheduled fire"
    FINAL_RC=0
    echo "graph-cadence: $ERROR"
    _write_ledger
    exit 0
fi

_himmel_common="$(git -C "$HIMMEL_ROOT" rev-parse --git-common-dir 2>/dev/null)" \
    || _fail "could not resolve HIMMEL_ROOT's own --git-common-dir"
case "$_himmel_common" in /*) ;; *) _himmel_common="$HIMMEL_ROOT/$_himmel_common" ;; esac
_himmel_common="$(cd "$_himmel_common" 2>/dev/null && pwd)" || _fail "could not canonicalize HIMMEL_ROOT's --git-common-dir"

OWNER_MARKER="${WORKTREE_DIR}.owner"

_worktree_healthy() {
    local gd back
    gd=$(sed -n 's/^gitdir: //p' "$WORKTREE_DIR/.git" 2>/dev/null)
    case "$gd" in '') return 1 ;; /*) ;; *) gd="$WORKTREE_DIR/$gd" ;; esac
    [ -d "$gd" ] || return 1
    git -C "$WORKTREE_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 1
    back=$(cat "$gd/gitdir" 2>/dev/null)
    case "$back" in /*) ;; *) back="$gd/$back" ;; esac
    [ "$back" -ef "$WORKTREE_DIR/.git" ]
}

_just_created_worktree=0
_wt_force=()
if [ -d "$WORKTREE_DIR" ] && [ ! -d "$WORKTREE_DIR/.git" ] && ! _worktree_healthy \
    && grep -qF "owner=$_himmel_common" "$OWNER_MARKER" 2>/dev/null \
    && ! [ "$WORKTREE_DIR" -ef "$HIMMEL_ROOT" ]; then
    _aside="${WORKTREE_DIR}.broken.$(date -u +%s).$$"
    echo "graph-cadence: WARN $WORKTREE_DIR is not a healthy registered worktree -- moving it aside to $_aside and recreating it" >&2
    ( set -C; : > "$_aside.pending" ) || _fail "could not mark $_aside"
    mv "$WORKTREE_DIR" "$_aside" || _fail "could not move the broken worktree $WORKTREE_DIR aside"
    _wt_force=(-f)
fi
if [ ! -f "$WORKTREE_DIR/.git" ] && [ ! -d "$WORKTREE_DIR/.git" ]; then
    _wt_phys="$(cd "$(dirname "$WORKTREE_DIR")" 2>/dev/null && pwd -P)/$(basename "$WORKTREE_DIR")"
    _wt_list="$(git -C "$HIMMEL_ROOT" worktree list --porcelain 2>/dev/null)"
    if [ ! -e "$WORKTREE_DIR" ] && grep -qxF -e "worktree $WORKTREE_DIR" -e "worktree $_wt_phys" <<< "$_wt_list"; then
        _wt_force=(-f)
    fi
    _wt_other=""
    _wt_path=""
    while IFS= read -r _wt_line; do
        case "$_wt_line" in
            "worktree "*) _wt_path="${_wt_line#worktree }" ;;
            "branch refs/heads/graph-cadence-work")
                if [ "$_wt_path" != "$WORKTREE_DIR" ] && [ "$_wt_path" != "$_wt_phys" ] && [ -d "$_wt_path" ]; then
                    _wt_other="$_wt_path"
                fi ;;
        esac
    done <<< "$_wt_list"
    [ -z "$_wt_other" ] || _fail "graph-cadence-work is checked out at $_wt_other -- refusing to check it out a second time"
    worktree_prune_under "$HIMMEL_ROOT" "$WORKTREE_DIR"
    if git -C "$HIMMEL_ROOT" show-ref --verify --quiet refs/heads/graph-cadence-work; then
        _wt_add_args=(graph-cadence-work)
    else
        _wt_add_args=(-b graph-cadence-work origin/main)
    fi
    if ! git -C "$HIMMEL_ROOT" worktree add ${_wt_force[@]+"${_wt_force[@]}"} "$WORKTREE_DIR" "${_wt_add_args[@]}" >/dev/null 2>&1; then
        _fail "git worktree add $WORKTREE_DIR failed (stray directory at that path?)"
    fi
    _just_created_worktree=1
    printf 'graph-cadence.sh owner=%s\n' "$_himmel_common" > "$OWNER_MARKER" \
        || _fail "could not write ownership marker $OWNER_MARKER"
fi

_himmel_root_physical="$(cd "$HIMMEL_ROOT" && pwd -P)"
_worktree_dir_physical="$(cd "$WORKTREE_DIR" 2>/dev/null && pwd -P)" || _fail "could not canonicalize $WORKTREE_DIR"
if [ "$_worktree_dir_physical" = "$_himmel_root_physical" ]; then
    _fail "GRAPH_CADENCE_WORKTREE_DIR ($WORKTREE_DIR) resolves to the PRIMARY checkout itself ($HIMMEL_ROOT) -- refusing to checkout/reset/clean it. This would destroy the primary checkout live agent sessions use."
fi

if [ "$_just_created_worktree" -eq 0 ]; then
    if [ ! -f "$OWNER_MARKER" ] || ! grep -qF "owner=$_himmel_common" "$OWNER_MARKER" 2>/dev/null; then
        _fail "$WORKTREE_DIR exists but carries no graph-cadence ownership marker (or one for a different checkout) at $OWNER_MARKER -- refusing to checkout/reset/clean it. This directory was NOT created by this script for this checkout; it may be the primary checkout, another worktree, or a foreign clone -- 'same repo' is not 'ours'. Remove it by hand if safe to discard, or point GRAPH_CADENCE_WORKTREE_DIR at an unused path."
    fi
fi

_pipeline_lock_is_ours \
    || _fail "pipeline lock $PIPELINE_LOCK no longer carries this run's owner token -- refusing to checkout/reset/clean the worktree"
if ! git -C "$WORKTREE_DIR" checkout -B graph-cadence-work origin/main >/dev/null 2>&1; then
    _fail "could not sync dedicated worktree $WORKTREE_DIR to origin/main"
fi
if ! git -C "$WORKTREE_DIR" reset --hard origin/main >/dev/null 2>&1; then
    _fail "could not reset dedicated worktree $WORKTREE_DIR to origin/main (git reset --hard failed) -- refusing to refresh/publish from a tree that is not provably the clean origin/main snapshot"
fi
_clean_keep=()
[ "$SEMANTIC" -eq 1 ] && _clean_keep=(-e /graphify-out/)
[ -e "$WORKTREE_DIR/graphify-out/semantic-manifest.json" ] && _clean_keep=(-e /graphify-out/)
if ! git -C "$WORKTREE_DIR" clean -fdx ${_clean_keep[@]+"${_clean_keep[@]}"} >/dev/null 2>&1; then
    _fail "could not clean dedicated worktree $WORKTREE_DIR (git clean -fdx failed) -- refusing to refresh/publish from a tree that may carry leftover untracked files from a prior run"
fi
for _aside in "${WORKTREE_DIR}".broken.*; do
    [ -d "$_aside" ] && [ -f "$_aside.pending" ] || continue
    if [ -d "$_aside/graphify-out" ]; then
        { mkdir -p "$WORKTREE_DIR/graphify-out" && cp -a "$_aside/graphify-out/." "$WORKTREE_DIR/graphify-out/"; } \
            || _fail "could not restore graphify-out -- it is preserved at $_aside/graphify-out"
        _tracked_out="$(git -C "$WORKTREE_DIR" ls-files -- graphify-out)" \
            || _fail "could not list the tracked graphify-out files after restoring from $_aside"
        if [ -n "$_tracked_out" ] && [ ! -e "$_aside/graphify-out/semantic-manifest.json" ]; then
            git -C "$WORKTREE_DIR" checkout -q HEAD -- graphify-out \
                || _fail "could not reset the tracked graphify-out files after restoring from $_aside"
        fi
    fi
    rm -f "$_aside.pending" || _fail "could not clear $_aside.pending"
    echo "graph-cadence: the replaced directory is kept at $_aside; remove it by hand once checked" >&2
done
printf 'graph-cadence.sh owner=%s\n' "$_himmel_common" > "$OWNER_MARKER" \
    || _fail "could not write ownership marker $OWNER_MARKER after sync -- refusing to proceed on an unmarked worktree"

_ast_out=$("$AST_UPDATE" "$WORKTREE_DIR" 2>&1)
_ast_rc=$?
printf '%s\n' "$_ast_out"
if [ "$_ast_rc" -ne 0 ]; then
    _fail "ast-update.sh exited $_ast_rc: $(printf '%s' "$_ast_out" | tail -n 3 | tr '\n' ' ')"
fi
ACTION="refreshed"

_promote_semantic_to_primary() {
    local src="$WORKTREE_DIR/graphify-out" dest="$HIMMEL_ROOT/graphify-out" f
    if [ ! -f "$src/graph.json" ]; then
        echo "graph-cadence: WARN semantic promote skipped -- $src/graph.json does not exist" >&2
        return 0
    fi
    mkdir -p "$dest" || _fail "semantic promote: could not create $dest"
    if ! _sem_promote_lock_acquire "semantic promote"; then
        echo "graph-cadence: WARN semantic promote SKIPPED -- promote lock $SEM_PROMOTE_LOCK still held after ${SEM_PROMOTE_WAIT_S}s; the primary graphify-out keeps its previous graph and the next fire retries" >&2
        return 0
    fi
    for f in graph.json semantic-manifest.json semantic-runs.jsonl; do
        [ -f "$src/$f" ] || continue
        if ! atomic_write "$dest/$f" < "$src/$f" 2>/dev/null; then
            _sem_promote_lock_release
            _fail "semantic promote: could not write $dest/$f from $src/$f"
        fi
    done
    _sem_promote_lock_release
    SEM_PROMOTED=1
    echo "graph-cadence: promoted the semantic graph to $dest (graph.json, semantic-manifest.json, semantic-runs.jsonl)"
}

if [ "$SEMANTIC" -eq 1 ]; then
    _run_log=$(readlink "/proc/$$/fd/1" 2>/dev/null)
    [ -f "$_run_log" ] || _run_log=$(lsof -a -p "$$" -d 1 -Fn 2>/dev/null | sed -n 's/^n//p')
    [ -f "$_run_log" ] || _run_log="$LOG_FILE"
    _sem_worker="graph-semantic-$CORPUS_SLUG"
    OVER_CAP_ALERT_AFTER=3
    _over_cap_state="${WORKTREE_DIR}.over-cap"
    _sem_env=()
    [ "$SEMANTIC_BACKEND" = "claude-api" ] || _sem_env=(env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN "${LLM_API_ORG_KEY_UNSET[@]}" -u LQ_API_KEY)
    _sem_result_file="${WORKTREE_DIR}.sem-result" _sem_claude_api_result_args=()
    rm -f "$_sem_result_file"
    [ "$SEMANTIC_BACKEND" != "claude-api" ] || _sem_claude_api_result_args=(--result-file "$_sem_result_file")
    _sem_out=$(${_sem_env[@]+"${_sem_env[@]}"} bash "$SEMANTIC_UPDATE" --name "$CORPUS_SLUG" --corpus-root "$WORKTREE_DIR" \
        --corpus-class himmel-code --backend "$SEMANTIC_BACKEND" ${_sem_claude_api_result_args[@]+"${_sem_claude_api_result_args[@]}"} 2>&1)
    _sem_rc=$?
    _sem_word=$(head -n 1 "$_sem_result_file" 2>/dev/null)
    printf '%s\n' "$_sem_out"
    _batch_line=$(printf '%s\n' "$_sem_out" | grep '^semantic-update: BATCH ' | tail -n 1)
    for _tok in $_batch_line; do
        case "$_tok" in
            id=*) BATCH_ID=${_tok#id=} ;;
            state=*) BATCH_STATE=${_tok#state=} ;;
            requests=*) case "${_tok#requests=}" in '' | *[!0-9]*) ;; *) BATCH_REQUESTS=${_tok#requests=} ;; esac ;;
            cost_usd=*) BATCH_COST=${_tok#cost_usd=} ;;
        esac
    done
    _sem_backoff=0
    case "$_sem_out" in *'BACKED OFF'*) _sem_backoff=1 ;; esac
    [ "$_sem_backoff" -eq 0 ] || bash "$CADENCE_ALERT" fail "$_sem_worker-backoff" \
        "a file was skipped after repeated semantic failures; it is retried when it changes" "$_run_log" \
        "its semantic extraction failed on every attempt" "nothing, unless it stays skipped after an edit"
    case "$_sem_rc" in
        0)
            bash "$CADENCE_ALERT" clear "$_sem_worker"
            [ "$_sem_backoff" -eq 1 ] || bash "$CADENCE_ALERT" clear "$_sem_worker-backoff"
            rm -f "$_over_cap_state"
            bash "$CADENCE_ALERT" clear "$_sem_worker-over-cap"
            _promote_semantic_to_primary
            ;;
        3|4)
            echo "graph-cadence: semantic step skipped (rc=$_sem_rc, benign: next fire retries)"
            if [ "$_sem_rc" -eq 3 ] && [ "$_sem_word" = over-cap ]; then
                _over_cap_n=$(cat "$_over_cap_state" 2>/dev/null)
                case "$_over_cap_n" in '' | *[!0-9]*) _over_cap_n=0 ;; esac
                _over_cap_n=$((_over_cap_n + 1))
                printf '%s\n' "$_over_cap_n" | atomic_write "$_over_cap_state" 2>/dev/null
                if [ "$_over_cap_n" -ge "$OVER_CAP_ALERT_AFTER" ]; then
                    _over_cap_usd=$(printf '%s\n' "$_sem_out" | sed -n 's/.*run cap of \([0-9.]*\) USD.*/\1/p' | head -n 1)
                    _over_cap_file=$(printf '%s\n' "$_sem_out" | sed -n 's/.*the estimate for \(.*\) alone is over the run cap.*/\1/p' | head -n 1)
                    bash "$CADENCE_ALERT" fail "$_sem_worker-over-cap" \
                        "the semantic update was over the run cap on $OVER_CAP_ALERT_AFTER fires in a row, so the graph is not growing" "$_run_log" \
                        "the run cap is ${_over_cap_usd:-unknown} USD and the first file over it is ${_over_cap_file:-not named, see the log}" \
                        "raise the run cap (GRAPHIFY_API_RUN_BUDGET_USD) or list the file in .graphify-corpus-ignore"
                fi
            fi
            ;;
        *)
            _sem_result="the semantic update failed (exit $_sem_rc)" _sem_cause="" _sem_do=""
            _sem_cap=$(printf '%s\n' "$_sem_out" | grep -c 'chunk [0-9]*/[0-9]* failed:.*run spend cap reached')
            if [ "$_sem_cap" -gt 0 ]; then
                _sem_total=$(printf '%s\n' "$_sem_out" | sed -n 's|.*chunk [0-9]*/\([0-9]*\) failed:.*run spend cap reached.*|\1|p' | head -n 1)
                _sem_spent=$(printf '%s\n' "$_sem_out" | sed -n 's|.*run spend cap reached (spent \([0-9.]*\) of \([0-9.]*\) USD).*|\1 of \2|p' | head -n 1)
                _sem_spent=$(printf '%s' "$_sem_spent" | awk '{printf "%.2f of %s", $1, $3}')
                _sem_all=$(printf '%s\n' "$_sem_out" | grep -c 'chunk [0-9]*/[0-9]* failed:')
                _sem_cause="the claude-api run hit its spend cap (spent $_sem_spent USD)"
                if [ "$_sem_all" -gt "$_sem_cap" ]; then
                    _sem_result="$_sem_all of $_sem_total chunks failed, $_sem_cap stopped by the run spend cap"
                    _sem_cause="$_sem_cause; the other chunks failed for another reason"
                    _sem_do="read the log for the other chunk failures"
                else
                    _sem_result="$_sem_cap of $_sem_total chunks stopped by the run spend cap; next run retries"
                    _sem_do="nothing"
                fi
            fi
            bash "$CADENCE_ALERT" fail "$_sem_worker" "$_sem_result" "$_run_log" "$_sem_cause" "$_sem_do"
            _fail "semantic-update.sh exited $_sem_rc: $(printf '%s' "$_sem_out" | tail -n 3 | tr '\n' ' ')"
            ;;
    esac
fi

if [ "$PUBLISH_POSSIBLE" -eq 0 ]; then
    if [ "$SEM_PROMOTED" -eq 0 ] && _publish_live_if_newer; then
        _write_ledger
        exit 0
    fi
    if [ "$SEM_PROMOTED" -eq 1 ]; then
        _ch_rc=0
        _ch_out=$(bash "$CHANNEL_PUBLISH" --src "$WORKTREE_DIR/graphify-out" --repo "$WORKTREE_DIR" \
            --remote "$CHANNEL_REMOTE" --log "${_run_log:-$LOG_FILE}" 2>&1) || _ch_rc=$?
        printf '%s\n' "$_ch_out"
        [ "$_ch_rc" -eq 0 ] || _fail "graph-data publish failed (exit $_ch_rc): $(printf '%s\n' "$_ch_out" | grep '^publish-graph-channel: BLOCKED ' | tail -n 1)"
        ACTION="published-channel"
        GRAPH_HEAD=$(_published_build_commit "$_ch_out")
        if [ -n "$GRAPH_HEAD" ]; then
            MERGES_BEHIND=$(git -C "$HIMMEL_ROOT" rev-list --count "${GRAPH_HEAD}..origin/main" 2>/dev/null) || MERGES_BEHIND=""
            case "$MERGES_BEHIND" in '' | *[!0-9]*) MERGES_BEHIND="" ;; esac
        fi
        FINAL_RC=0
        _write_ledger
        exit 0
    fi
    FINAL_RC=0
    echo "graph-cadence: local refresh complete; origin/main does not track graphify-out/graph.json, so publish/merge have nothing to do here (the graph publishes to the graph-data branch, and nothing newer was waiting) -- no-op"
    _write_ledger
    exit 0
fi

_pub_out=$(cd "$WORKTREE_DIR" && "$GRAPH_PUBLISH" 2>&1)
_pub_rc=$?
printf '%s\n' "$_pub_out"
if [ "$_pub_rc" -eq 5 ]; then
    FINAL_RC=0
    _write_ledger
    exit 0
elif [ "$_pub_rc" -ne 0 ]; then
    _fail "graph-publish.sh exited $_pub_rc: $(printf '%s' "$_pub_out" | tail -n 3 | tr '\n' ' ')"
fi
ACTION="published"
PR_REF=$(printf '%s' "$_pub_out" | grep -oE 'https://[^ ]+/pull/[0-9]+|PR #[0-9]+' | head -1)

if [ -z "${HIMMEL_REPO:-}" ]; then
    export HIMMEL_REPO="$REPO_ROOT"
fi
_merge_out=$(cd "$WORKTREE_DIR" && ARMAUTOMERGE=1 "$MERGE_ON_GREEN" "$PUBLISH_BRANCH" 2>&1)
_merge_rc=$?
printf '%s\n' "$_merge_out"
if [ "$_merge_rc" -eq 0 ]; then
    ACTION="merged"
    FINAL_RC=0
else
    case "$_merge_rc" in
        14|15)
            ACTION="published"
            ERROR="merge-on-green.sh exited $_merge_rc (not merged this run -- expected deferral, see merge-on-green.sh's exit-code table): $(printf '%s' "$_merge_out" | tail -n 3 | tr '\n' ' ')"
            FINAL_RC=0
            _write_ledger
            exit 0
            ;;
        *)
            _fail "merge-on-green.sh exited $_merge_rc (execution/environment failure, not an expected deferral -- see merge-on-green.sh's exit-code table): $(printf '%s' "$_merge_out" | tail -n 3 | tr '\n' ' ')"
            ;;
    esac
fi

_write_ledger
exit "$FINAL_RC"
