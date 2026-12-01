#!/usr/bin/env bash
# Smoke test for scripts/graphify/graph-cadence.sh.
#
# PLATFORM GUARD: this suite tests plain POSIX bash (see graph-cadence.sh's
# header) the same way test-graph-publish.sh and test-graphmap-cadence.sh's
# cron half already do.
#
# Strategy (mirrors test-graph-publish.sh): git operations run for real
# against a LOCAL bare "origin" + a "primary" clone (never real GitHub/
# graphify). `gh` is faked (GH_CMD, same fake shape as test-graph-publish.sh).
# `graphify` itself is faked too (a stub on PATH ahead of anything real) --
# ast-update.sh and graph-publish.sh run FOR REAL against the fixture, but
# nothing this suite does ever shells the real graphify binary or the real
# `gh` CLI (never run graphify for real in a test).
# merge-on-green.sh is replaced outright via GRAPH_CADENCE_MERGE_ON_GREEN --
# its own gh/check-ci resolution is deliberately NOT env-overridable (see its
# own header), so a real invocation would need real GitHub; this suite tests
# graph-cadence.sh's ORCHESTRATION of that subprocess (selector, ARMAUTOMERGE,
# rc handling), not merge-on-green.sh's own internals (that script has its own
# suite).
#
# Every scenario pins GRAPH_CADENCE_HIMMEL_ROOT (and usually
# GRAPH_CADENCE_WORKTREE_DIR) to the fixture -- NEVER omitted -- so this suite
# can never fall back to the real primary checkout the way an early manual
# smoke-test run of this same suite once did by accident (caught + cleaned up
# during implementation; see the ticket's report).
#
# Covers:
#   1. Below --threshold: action=skipped, ledger row, rc=0, no worktree
#      created, no ast-update/graph-publish/merge-on-green invoked.
#   1b. origin/main does not track graphify-out/graph.json AT ALL (the
#      permanent steady state) -> the LOCAL AST-only refresh still
#      runs (worktree created, ast-update.sh invoked, action=refreshed,
#      rc=0), while publish/merge cleanly no-op (merge-on-green.sh AND `gh`
#      never invoked) -- distinct from Test 1's below-threshold skip (which
#      creates no worktree at all) and from the _fail/exit-3 path.
#   2. At/above --threshold: full pipeline runs; a real commit lands on the
#      bare origin's chore/graph-publish-<slug> branch; merge-on-green.sh is
#      invoked with that EXACT branch as its selector and ARMAUTOMERGE=1 in
#      its environment; action=merged when the (faked) merge-on-green exits 0.
#   3. merge-on-green.sh exiting non-zero -> action=published (not "failed"):
#      the PR is up, not yet landed -- a legitimate, non-error state.
#   4. A failing ast-update.sh (faked graphify failure) -> action=failed,
#      rc != 0, and the pipeline SHORT-CIRCUITS (graph-publish.sh's PR branch
#      never reaches the bare origin).
#   5. Ledger shape: every field this ticket's brief lists is present in a
#      REAL emitted line (ts/head/graph_head/merges_behind/action/pr/
#      duration_s/error), plus a standard flow-run-ledger end row lands in
#      HIMMEL_FLOW_RUNS_LEDGER.
#   6. The primary checkout is provably untouched by a full run: branch,
#      HEAD, `git status --porcelain`, and `git worktree list` are asserted
#      byte-identical before/after.
#   7. `env -i` (bare hermetic environment, pinned to the fixture) still
#      completes -- proves the PATH self-heal + HOME/getent-fallback
#      resolution the header documents. Also covers the two HANDOVER_DIR
#      controls (no GRAPH_CADENCE_LEDGER_ROOT seam in
#      either): unset -> loud refusal (non-zero rc, real message, a
#      flow-run-ledger error row, and the runner's own per-fire log all
#      carry it, and NO ledger.jsonl is written anywhere); set to a
#      resolvable temp dir -> the ledger lands there normally.
#   8. Usage error (unknown flag, non-numeric --threshold) -> rc=1.
set -euo pipefail

# grepq <text> [grep-args...] — a `grep -q` test against <text> with NO
# pipeline. printf/echo-into-`grep -q` is a trap under this
# file's `set -o pipefail`: grep -q exits the instant it matches, the
# producer then takes SIGPIPE writing the remainder, and pipefail reports
# the PIPELINE as failed — so a SUCCESSFUL match returns non-zero whenever
# the match lands early in a large input, silently inverting an assertion
# instead of tripping it. A here-string is not a pipeline, so the status is
# grep's own verdict alone.
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CADENCE="$SCRIPT_DIR/graph-cadence.sh"

PASS=0
FAIL=0
TMP_ROOT=""

# shellcheck disable=SC2329,SC2317  # invoked via trap; body reachable through it
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }

assert_contains() {
    local name="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F -- "$needle"; then pass "$name"; else fail "$name" "needle '$needle' missing from haystack"; fi
}
assert_not_contains() {
    local name="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F -- "$needle"; then fail "$name" "needle '$needle' unexpectedly present"; else pass "$name"; fi
}
assert_eq() {
    local name="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then pass "$name"; else fail "$name" "expected='$expected' actual='$actual'"; fi
}

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/graph-cadence-test.XXXXXX") || { echo "FAIL: mktemp -d failed"; exit 1; }
# Physical path: git prints worktree paths resolved (macOS /tmp -> /private/tmp),
# and Test 6 greps `git worktree list` for the primary's own row by exact path.
TMP_ROOT=$(cd "$TMP_ROOT" && pwd -P) || { echo "FAIL: cannot resolve TMP_ROOT"; exit 1; }

# Hermeticity, and the mirror of this suite-file class one level up
# (CodeRabbit + panel codex-1, PR #2209): flow_run_ledger_path() lets
# $HIMMEL_FLOW_RUNS_LEDGER win over $HOME, so the per-case temp HOME does NOT
# isolate the flow-run ledger -- an operator with that variable exported had
# every un-pinned run_gc case appending FIXTURE rows to their REAL
# ~/.himmel/flow-runs.jsonl. Measured before fixing: 32 rows, while the suite
# reported 111/0 green. flow-run-ledger.sh:176 has a quarantine net for this,
# but it fires only when the variable is EMPTY and only under
# HIMMEL_SUITE_LOCK_HELD -- so an exported value skips it outright, and
# running this suite directly (as CLAUDE.md documents) skips it too. Its own
# comment names the consequence: paged HimmelFlowRunError for runs that never
# happened.
#
# Cleared here so the launching shell cannot reach run_gc, and defaulted
# inside run_gc to a scratch path. The four cases that pin
# HIMMEL_FLOW_RUNS_LEDGER themselves to assert ledger CONTENT still win,
# because the default is applied with :- at the call, after this unset.
unset HIMMEL_FLOW_RUNS_LEDGER
echo "test: TMP_ROOT=$TMP_ROOT"

# --- fake graphify (never the real binary) -----------------------------------
FAKE_BIN="$TMP_ROOT/bin"
mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/graphify" <<'FAKEGRAPHIFY'
#!/usr/bin/env bash
case "$1" in
  update)
    dir="$2"
    if [ "${FAKE_GRAPHIFY_FAIL:-0}" = "1" ]; then
        echo "fake-graphify: simulated failure" >&2
        exit 1
    fi
    # Lock tests: park inside the pipeline (past the destructive
    # sync) until the test releases us, so a rival can race a LIVE holder.
    if [ -n "${FAKE_GRAPHIFY_HOLD_DIR:-}" ]; then
        : > "$FAKE_GRAPHIFY_HOLD_DIR/entered.$$"
        i=0
        while [ ! -e "$FAKE_GRAPHIFY_HOLD_DIR/release" ] && [ "$i" -lt 3000 ]; do
            sleep 0.01; i=$((i + 1))
        done
    fi
    out="$dir/graphify-out"
    mkdir -p "$out"
    head=$(git -C "$dir" rev-parse HEAD 2>/dev/null || echo unknown)
    printf '{"nodes":[{"id":1}],"v":2,"built_at_commit":"%s"}' "$head" > "$out/graph.json"
    echo "# GRAPH_REPORT v2 (fake, head=$head)" > "$out/GRAPH_REPORT.md"
    echo '{}' > "$out/manifest.json"
    touch "$out/.graphify_root"
    exit 0
    ;;
esac
exit 0
FAKEGRAPHIFY
chmod +x "$FAKE_BIN/graphify"

# --- fake gh (identical shape to test-graph-publish.sh's fake) --------------
FAKE_GH="$TMP_ROOT/gh-fake.sh"
cat > "$FAKE_GH" <<'FAKEGH'
#!/usr/bin/env bash
echo "gh $*" >> "$FAKE_GH_LOG"
case "$1" in
    pr)
        case "$2" in
            list) printf '%s\n' "${FAKE_GH_PR_LIST:-}"; exit 0 ;;
            create)
                if [ "${FAKE_GH_FAIL:-}" = "create" ]; then
                    echo "fake gh: pr create failure" >&2
                    exit 1
                fi
                echo "https://github.com/test/test/pull/42"
                exit 0
                ;;
            edit) exit 0 ;;
        esac
        ;;
esac
exit 0
FAKEGH
chmod +x "$FAKE_GH"
FAKE_GH_LOG="$TMP_ROOT/gh.log"
: > "$FAKE_GH_LOG"

# --- fake merge-on-green (records its args/env, canned rc) -------------------
FAKE_MERGE="$TMP_ROOT/merge-on-green-fake.sh"
cat > "$FAKE_MERGE" <<'FAKEMERGE'
#!/usr/bin/env bash
{
    echo "args: $*"
    echo "ARMAUTOMERGE=${ARMAUTOMERGE:-unset}"
    echo "HIMMEL_REPO=${HIMMEL_REPO:-unset}"
    echo "cwd=$(pwd)"
} >> "$FAKE_MERGE_LOG"
exit "${FAKE_MERGE_RC:-0}"
FAKEMERGE
chmod +x "$FAKE_MERGE"
FAKE_MERGE_LOG="$TMP_ROOT/merge.log"

# seed_repo <primary-dir> <bare-origin> <n-filler-commits> -- a "primary"
# repo on main with graphify-out/{graph.json,GRAPH_REPORT.md} committed +
# pushed to a local bare "origin", graph.json carrying a real
# built_at_commit, then N filler commits pushed on top (the staleness gap
# graph-cadence.sh is meant to measure). Mirrors test-graph-publish.sh's
# seed_repo.
seed_repo() {
    local repo="$1" bare="$2" n="$3" first_sha
    git init -q --bare "$bare" >/dev/null 2>&1
    git init -q --initial-branch=main "$repo" 2>/dev/null || git init -q "$repo"
    git -C "$repo" config user.email t@test.com
    git -C "$repo" config user.name test
    mkdir -p "$repo/graphify-out"
    printf 'graphify-out/*\n!graphify-out/graph.json\n!graphify-out/GRAPH_REPORT.md\n' > "$repo/.gitignore"
    echo "seed" > "$repo/README.md"
    git -C "$repo" add -A
    git -C "$repo" commit -q -m "chore: seed"
    first_sha=$(git -C "$repo" rev-parse HEAD)
    printf '{"nodes":[],"v":1,"built_at_commit":"%s"}' "$first_sha" > "$repo/graphify-out/graph.json"
    echo '# GRAPH_REPORT v1' > "$repo/graphify-out/GRAPH_REPORT.md"
    git -C "$repo" add -A
    git -C "$repo" commit -q -m "chore: seed graph"
    git -C "$repo" remote add origin "$bare"
    git -C "$repo" push -q origin main
    echo '{}' > "$repo/graphify-out/manifest.json"
    local i
    for i in $(seq 1 "$n"); do
        echo "line$i" >> "$repo/README.md"
        git -C "$repo" add -A
        git -C "$repo" commit -q -m "chore: filler $i"
    done
    git -C "$repo" push -q origin main
}

# corpus_slug_of <path> -- mirrors graph-cadence.sh's own CORPUS_SLUG
# derivation EXACTLY (basename, then tr -c, then dash-collapse/trim via sed).
# `basename ... | tr` (a raw pipe, not a newline-stripping command
# substitution first) would feed tr the trailing newline basename prints,
# which -c then transliterates into a STRAY trailing dash -- this helper
# avoids that trap the same way the script itself does (command substitution
# first, then `printf '%s'`, never a raw pipe from basename).
corpus_slug_of() {
    local b s
    b=$(basename "$1")
    s=$(printf '%s' "$b" | tr -c 'A-Za-z0-9._-' '-' | sed -e 's/-\{2,\}/-/g' -e 's/^-//' -e 's/-$//')
    [ -n "$s" ] || s="repo"
    printf '%s' "$s"
}

# --- recording ast-update stub: every call appends its corpus arg ---
AST_REC="$TMP_ROOT/ast-update-rec.sh"
cat > "$AST_REC" <<'ASTREC'
#!/usr/bin/env bash
echo "ast-update-call: $1" >> "$AST_REC_LOG"
exec bash "$AST_REC_REAL" "$@"
ASTREC
chmod +x "$AST_REC"
AST_REC_LOG="$TMP_ROOT/ast-rec.log"
export AST_REC_REAL="$SCRIPT_DIR/ast-update.sh"

run_gc() {
    PATH="$FAKE_BIN:$PATH" \
    FORGE=github \
    GH_CMD="$FAKE_GH" \
    FAKE_GH_LOG="$FAKE_GH_LOG" \
    GRAPH_CADENCE_MERGE_ON_GREEN="$FAKE_MERGE" \
    FAKE_MERGE_LOG="$FAKE_MERGE_LOG" \
    HIMMEL_FLOW_RUNS_LEDGER="${HIMMEL_FLOW_RUNS_LEDGER:-$TMP_ROOT/run-gc-flow-runs.jsonl}" \
    bash "$CADENCE" "$@"
}

# =============================================================================
# Test 1: below threshold -> skipped, no side effects
# =============================================================================
echo "TEST: below --threshold skips, ledger row shape, no worktree created"
REPO="$TMP_ROOT/t1-primary"; BARE="$TMP_ROOT/t1-origin.git"
HOME1="$TMP_ROOT/t1-home"; LEDGER1="$TMP_ROOT/t1-ledger"
mkdir -p "$HOME1" "$LEDGER1"
seed_repo "$REPO" "$BARE" 3
: > "$FAKE_MERGE_LOG"
rc=0
out=$(HOME="$HOME1" GRAPH_CADENCE_HIMMEL_ROOT="$REPO" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER1" \
      run_gc --threshold 10 2>&1) || rc=$?
assert_eq        "below-threshold rc=0" "0" "$rc"
assert_contains  "below-threshold message" "skipping" "$out"
if [ -d "$HOME1/.claude/graph-cadence" ] && [ -n "$(find "$HOME1/.claude/graph-cadence" -mindepth 1 2>/dev/null)" ]; then
    fail "below-threshold created a worktree" "$(ls "$HOME1/.claude/graph-cadence" 2>/dev/null)"
else
    pass "below-threshold created no worktree"
fi
assert_eq "below-threshold never invoked merge-on-green" "" "$(cat "$FAKE_MERGE_LOG")"
LEDGER_LINE=$(tail -n1 "$LEDGER1/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "ledger line present" '"action":"skipped"' "$LEDGER_LINE"
for field in '"ts":' '"head":' '"graph_head":' '"merges_behind":' '"action":' '"pr":null' '"duration_s":' '"error":null'; do
    assert_contains "ledger field $field" "$field" "$LEDGER_LINE"
done
# seed_repo's built_at_commit points at the SEED commit, one BEFORE the
# commit that adds graph.json itself (mirrors the real repo: built_at_commit
# names the commit graphify ran against, not the commit that published the
# result) -- so the true distance is n_filler + 1 (the graph-adding commit
# itself, plus the n filler commits). 3 filler commits -> 4.
assert_contains "ledger merges_behind is the true distance (seed-graph commit + 3 filler = 4)" '"merges_behind":4' "$LEDGER_LINE"

# =============================================================================
# Test 1b: origin/main does not track
# graphify-out/graph.json at all (and no --semantic) -> the worktree rebuild is
# SKIPPED, because nothing consumes it (no worktree created, ast-update.sh not
# invoked, action=skipped, rc=0; the hourly HIMMEL-GraphMapAst-* run owns the
# rebuild), and publish/merge never run (merge-on-green.sh AND `gh` never
# invoked) -- not a _fail/exit-3. This is the PERMANENT steady state
# after graphify-out/ was retired from the git tree and gitignored outright --
# unlike Test 1's below-threshold skip, there is no graph.json on origin/main
# to diff against in the first place.
# =============================================================================
echo "TEST: origin/main missing graphify-out/graph.json entirely -> the worktree rebuild is skipped, publish/merge never run"
REPO1B="$TMP_ROOT/t1b-primary"; BARE1B="$TMP_ROOT/t1b-origin.git"
HOME1B="$TMP_ROOT/t1b-home"; LEDGER1B="$TMP_ROOT/t1b-ledger"
mkdir -p "$HOME1B" "$LEDGER1B"
git init -q --bare "$BARE1B" >/dev/null 2>&1
git init -q --initial-branch=main "$REPO1B" 2>/dev/null || git init -q "$REPO1B"
git -C "$REPO1B" config user.email t@test.com
git -C "$REPO1B" config user.name test
echo "seed" > "$REPO1B/README.md"
git -C "$REPO1B" add -A
git -C "$REPO1B" commit -q -m "chore: seed, no graphify-out at all"
git -C "$REPO1B" remote add origin "$BARE1B"
git -C "$REPO1B" push -q origin main
: > "$FAKE_MERGE_LOG"
: > "$FAKE_GH_LOG"
rc=0
: > "$AST_REC_LOG"
out=$(HOME="$HOME1B" GRAPH_CADENCE_HIMMEL_ROOT="$REPO1B" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER1B" \
      GRAPH_CADENCE_AST_UPDATE="$AST_REC" AST_REC_LOG="$AST_REC_LOG" \
      run_gc --threshold 10 2>&1) || rc=$?
assert_eq        "untracked-graph rc=0 (rebuild skipped, not a failure)" "0" "$rc"
assert_contains  "untracked-graph message says retired" "retired from the git tree" "$out"
assert_not_contains "untracked-graph message carries no internal id" "HIMMEL-2705" "$out"
assert_contains  "untracked-graph message" "does not track graphify-out/graph.json" "$out"
CORPUS_SLUG1B=$(corpus_slug_of "$REPO1B")
WT1B="$HOME1B/.claude/graph-cadence/$CORPUS_SLUG1B"
# Nothing consumes a worktree rebuild on this path (no publish, no promote
# without --semantic), and the hourly GraphMapAst cadence already builds the graph that
# is read -- so this fire must NOT rebuild. RED on base: base ran ast-update.sh here.
assert_eq "untracked-graph run invoked NO ast-update rebuild (the hourly cadence owns it)" "" "$(cat "$AST_REC_LOG" 2>/dev/null)"
assert_contains  "untracked-graph message says the rebuild is skipped" "skipping the rebuild" "$out"
if [ -d "$WT1B" ]; then
    fail "untracked-graph run created the dedicated worktree for a rebuild nobody consumes" "$(ls "$HOME1B/.claude/graph-cadence" 2>/dev/null)"
else
    pass "untracked-graph run created no dedicated worktree"
fi
assert_eq "untracked-graph run never invoked merge-on-green (nothing to merge)" "" "$(cat "$FAKE_MERGE_LOG")"
assert_eq "untracked-graph run never invoked gh (nothing to publish)" "" "$(cat "$FAKE_GH_LOG")"
LEDGER_LINE1B=$(tail -n1 "$LEDGER1B/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "ledger action=skipped (nothing ran this fire)" '"action":"skipped"' "$LEDGER_LINE1B"
assert_contains "ledger error=null (not the _fail/exit-3 path)" '"error":null' "$LEDGER_LINE1B"

# Controls: the rebuild still runs where something consumes it.
# (a) retired fixture + --semantic: the semantic step builds on the worktree's AST output.
FAKE_SEM1B="$TMP_ROOT/t1b-semantic-fake.sh"
# shellcheck disable=SC2016  # the fake expands its exit code when it runs
printf '#!/usr/bin/env bash\nexit "${FAKE_SEM1B_RC:-0}"\n' > "$FAKE_SEM1B"; chmod +x "$FAKE_SEM1B"
# The graph-data publisher: a recorder, never the real push.
FAKE_CH="$TMP_ROOT/t1b-channel-fake.sh"; FAKE_CH_LOG="$TMP_ROOT/t1b-channel.log"
cat > "$FAKE_CH" <<'FAKECH'
#!/usr/bin/env bash
echo "channel-call: $*" >> "$FAKE_CH_LOG"
if [ "${FAKE_CH_RC:-0}" -ne 0 ]; then
    echo "publish-graph-channel: BLOCKED file=graph.json rule=host-path" >&2
    exit "$FAKE_CH_RC"
fi
echo "publish-graph-channel: published graph-data deadbeef (built at ${FAKE_CH_BAC:-abc1234})"
FAKECH
chmod +x "$FAKE_CH"
: > "$AST_REC_LOG"; : > "$FAKE_CH_LOG"; rc=0
out=$(HOME="$HOME1B" GRAPH_CADENCE_HIMMEL_ROOT="$REPO1B" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER1B" \
      GRAPH_CADENCE_AST_UPDATE="$AST_REC" AST_REC_LOG="$AST_REC_LOG" GRAPH_CADENCE_SEMANTIC_UPDATE="$FAKE_SEM1B" \
      GRAPH_CADENCE_CHANNEL_PUBLISH="$FAKE_CH" FAKE_CH_LOG="$FAKE_CH_LOG" \
      run_gc --threshold 10 --semantic 2>&1) || rc=$?
assert_eq "retired + --semantic rc=0" "0" "$rc"
assert_eq "retired + --semantic still rebuilds once" "1" "$(grep -c '^ast-update-call: ' "$AST_REC_LOG")"
# A promoted semantic graph is published to graph-data, not dropped as a no-op.
assert_eq "retired + --semantic + promote calls the graph-data publisher once" "1" "$(grep -c '^channel-call: ' "$FAKE_CH_LOG")"
assert_contains "the publisher gets the worktree graph and the worktree checkout" \
    "--src $WT1B/graphify-out --repo $WT1B --remote origin" "$(cat "$FAKE_CH_LOG")"
LEDGER_LINE1BP=$(tail -n1 "$LEDGER1B/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "ledger action=published-channel after a channel publish" '"action":"published-channel"' "$LEDGER_LINE1BP"
assert_contains "a channel publish records no error" '"error":null' "$LEDGER_LINE1BP"
assert_not_contains "a channel publish is no longer the no-op" "publish/merge have nothing to do" "$out"
# A blocked publish fails the run (exit 3) and the ledger names the reason, file and rule only.
: > "$FAKE_CH_LOG"; rc=0
out=$(HOME="$HOME1B" GRAPH_CADENCE_HIMMEL_ROOT="$REPO1B" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER1B" \
      GRAPH_CADENCE_AST_UPDATE="$AST_REC" AST_REC_LOG="$AST_REC_LOG" GRAPH_CADENCE_SEMANTIC_UPDATE="$FAKE_SEM1B" \
      GRAPH_CADENCE_CHANNEL_PUBLISH="$FAKE_CH" FAKE_CH_LOG="$FAKE_CH_LOG" FAKE_CH_RC=3 \
      run_gc --threshold 10 --semantic 2>&1) || rc=$?
assert_eq "a blocked graph-data publish fails the run rc=3" "3" "$rc"
LEDGER_LINE1BF=$(tail -n1 "$LEDGER1B/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "ledger action=failed after a blocked publish" '"action":"failed"' "$LEDGER_LINE1BF"
assert_contains "the ledger error names the publish exit and the file and rule" \
    "graph-data publish failed (exit 3): publish-graph-channel: BLOCKED file=graph.json rule=host-path" "$LEDGER_LINE1BF"
# A benign semantic skip promotes nothing: no publish, the no-op stands.
: > "$FAKE_CH_LOG"; rc=0
out=$(HOME="$HOME1B" GRAPH_CADENCE_HIMMEL_ROOT="$REPO1B" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER1B" \
      GRAPH_CADENCE_AST_UPDATE="$AST_REC" AST_REC_LOG="$AST_REC_LOG" GRAPH_CADENCE_SEMANTIC_UPDATE="$FAKE_SEM1B" \
      GRAPH_CADENCE_CHANNEL_PUBLISH="$FAKE_CH" FAKE_CH_LOG="$FAKE_CH_LOG" FAKE_SEM1B_RC=3 \
      run_gc --threshold 10 --semantic 2>&1) || rc=$?
assert_eq "a benign semantic skip keeps rc=0" "0" "$rc"
assert_eq "a benign semantic skip never calls the graph-data publisher" "" "$(cat "$FAKE_CH_LOG")"
assert_contains "a benign semantic skip keeps the no-op" "publish/merge have nothing to do" "$out"
# (b) tracked, stale graph: the publish path needs the origin/main rebuild.
REPO1BT="$TMP_ROOT/t1bt-primary"; BARE1BT="$TMP_ROOT/t1bt-origin.git"
HOME1BT="$TMP_ROOT/t1bt-home"; LEDGER1BT="$TMP_ROOT/t1bt-ledger"
mkdir -p "$HOME1BT" "$LEDGER1BT"
seed_repo "$REPO1BT" "$BARE1BT" 20
: > "$AST_REC_LOG"; rc=0
out=$(HOME="$HOME1BT" GRAPH_CADENCE_HIMMEL_ROOT="$REPO1BT" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER1BT" \
      GRAPH_CADENCE_AST_UPDATE="$AST_REC" AST_REC_LOG="$AST_REC_LOG" \
      run_gc --threshold 10 2>&1) || rc=$?
assert_eq "tracked stale graph rc=0" "0" "$rc"
assert_eq "tracked stale graph still rebuilds once (publish consumes it)" "1" "$(grep -c '^ast-update-call: ' "$AST_REC_LOG")"

# =============================================================================
# Test 1c (CodeRabbit, PR #2272): origin/main does not RESOLVE at all (empty
# remote, no main branch ever pushed) -> must _fail/exit 3, never the Test 1b
# clean-skip path. `cat-file -e origin/main:<path>` alone cannot distinguish
# "path absent" from "ref absent"; this proves the ref-resolution check added
# in graph-cadence.sh actually gates that distinction.
# =============================================================================
echo "TEST: origin/main itself unresolvable -> _fail, rc=3 (not misreported as skip)"
REPO1C="$TMP_ROOT/t1c-primary"; BARE1C="$TMP_ROOT/t1c-origin.git"
HOME1C="$TMP_ROOT/t1c-home"; LEDGER1C="$TMP_ROOT/t1c-ledger"
mkdir -p "$HOME1C" "$LEDGER1C"
git init -q --bare "$BARE1C" >/dev/null 2>&1
git init -q --initial-branch=main "$REPO1C" 2>/dev/null || git init -q "$REPO1C"
git -C "$REPO1C" config user.email t@test.com
git -C "$REPO1C" config user.name test
echo "seed" > "$REPO1C/README.md"
git -C "$REPO1C" add -A
git -C "$REPO1C" commit -q -m "chore: seed, remote has no main at all"
git -C "$REPO1C" remote add origin "$BARE1C"
: > "$FAKE_MERGE_LOG"
rc=0
out=$(HOME="$HOME1C" GRAPH_CADENCE_HIMMEL_ROOT="$REPO1C" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER1C" \
      run_gc --threshold 10 2>&1) || rc=$?
assert_eq        "unresolvable-origin/main rc=3 (_fail, not a skip)" "3" "$rc"
assert_contains  "unresolvable-origin/main message" "does not resolve" "$out"
LEDGER_LINE1C=$(tail -n1 "$LEDGER1C/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "ledger action=failed" '"action":"failed"' "$LEDGER_LINE1C"

# =============================================================================
# Test 1d: origin/main:graphify-out/graph.json
# IS listed in the tree (unlike Test 1b's genuinely-retired path) but its blob
# object cannot be read -- `git cat-file -e` alone cannot distinguish "path
# absent" from "object unreadable" (corrupt/partial clone, missing objects).
# The blob is also part of origin/main's tree that step 5 checks the dedicated
# worktree out to, so a real corrupt clone still ends in a hard failure
# (worktree add cannot materialize a tree with a missing object) -- this test
# is NOT about avoiding that failure, only about the diagnostic step 2 branch
# (PUBLISH_POSSIBLE=0) naming the real cause instead of misreporting it as the
# permanent retired-path skip on the way there.
# =============================================================================
echo "TEST: origin/main lists graphify-out/graph.json but its blob object is unreadable -> loud warning names the object-read failure, not the retired-path message"
REPO1D="$TMP_ROOT/t1d-primary"; BARE1D="$TMP_ROOT/t1d-origin.git"
HOME1D="$TMP_ROOT/t1d-home"; LEDGER1D="$TMP_ROOT/t1d-ledger"
mkdir -p "$HOME1D" "$LEDGER1D"
git init -q --bare "$BARE1D" >/dev/null 2>&1
git init -q --initial-branch=main "$REPO1D" 2>/dev/null || git init -q "$REPO1D"
git -C "$REPO1D" config user.email t@test.com
git -C "$REPO1D" config user.name test
mkdir -p "$REPO1D/graphify-out"
printf '{"nodes":[],"v":1,"built_at_commit":"seed"}' > "$REPO1D/graphify-out/graph.json"
git -C "$REPO1D" add -A
git -C "$REPO1D" commit -q -m "chore: seed with graph.json"
git -C "$REPO1D" remote add origin "$BARE1D"
git -C "$REPO1D" push -q origin main
# Simulate a corrupt/partial clone: delete the LOOSE object backing the
# blob's content while origin/main's tree stays intact -- `git fetch origin`
# (graph-cadence.sh's own step 1) negotiates by ref SHA, not object
# completeness, so a no-op fetch (same SHA already known) never
# replenishes it. `ls-tree` only reads the tree object and keeps listing
# the path; only reading the blob's own content fails.
BLOB_SHA1D=$(git -C "$REPO1D" rev-parse HEAD:graphify-out/graph.json)
BLOB_PATH1D="$REPO1D/.git/objects/${BLOB_SHA1D:0:2}/${BLOB_SHA1D:2}"
[ -f "$BLOB_PATH1D" ] || { echo "FAIL: fixture setup: expected loose object $BLOB_PATH1D not found (packed?)"; exit 1; }
rm -f "$BLOB_PATH1D"
: > "$FAKE_MERGE_LOG"
: > "$FAKE_GH_LOG"
rc=0
out=$(HOME="$HOME1D" GRAPH_CADENCE_HIMMEL_ROOT="$REPO1D" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER1D" \
      run_gc --threshold 10 2>&1) || rc=$?
assert_eq        "unreadable-object still fails closed downstream (worktree add cannot check out a tree with a missing object)" "3" "$rc"
assert_contains  "unreadable-object message names the object-read failure" "object could not be read" "$out"
assert_not_contains "unreadable-object message is NOT the retired-path skip message" "does not track graphify-out/graph.json" "$out"
assert_eq "unreadable-object run never invoked merge-on-green (publish gated off)" "" "$(cat "$FAKE_MERGE_LOG")"
assert_eq "unreadable-object run never invoked gh (publish gated off)" "" "$(cat "$FAKE_GH_LOG")"
LEDGER_LINE1D=$(tail -n1 "$LEDGER1D/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "ledger action=failed" '"action":"failed"' "$LEDGER_LINE1D"

# =============================================================================
# Test 2: at/above threshold -> full pipeline, merged
# =============================================================================
echo "TEST: at/above threshold refreshes+publishes+merges (merge-on-green rc=0)"
REPO2="$TMP_ROOT/t2-primary"; BARE2="$TMP_ROOT/t2-origin.git"
HOME2="$TMP_ROOT/t2-home"; LEDGER2="$TMP_ROOT/t2-ledger"
mkdir -p "$HOME2" "$LEDGER2"
seed_repo "$REPO2" "$BARE2" 20
: > "$FAKE_MERGE_LOG"
: > "$FAKE_GH_LOG"
BARE2_MAIN_BEFORE=$(git --git-dir="$BARE2" rev-parse main)
BARE2_REFS_BEFORE=$(git --git-dir="$BARE2" for-each-ref --format='%(refname)')
rc=0
# HIMMEL_REPO is unset for this run, as under the cron runner
# (graphmap-publish-himmel.sh sets only PATH).
out=$(unset HIMMEL_REPO; HOME="$HOME2" GRAPH_CADENCE_HIMMEL_ROOT="$REPO2" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER2" FAKE_MERGE_RC=0 \
      run_gc --threshold 10 2>&1) || rc=$?
assert_eq        "full-pipeline rc=0" "0" "$rc"
# OPERATOR REQUIREMENT: graph updates land ONLY via a PR --
# never a direct push to main. origin/main is byte-identical after a full
# publish+merge run, the ONLY new ref is the publish branch, a PR was opened
# for it, and the merge went through merge-on-green.sh (the PR merge gate).
assert_eq "origin/main NOT moved by the run (no direct push to main)" "$BARE2_MAIN_BEFORE" "$(git --git-dir="$BARE2" rev-parse main)"
BARE2_NEW_REFS=$(comm -13 <(printf '%s\n' "$BARE2_REFS_BEFORE" | sort) <(git --git-dir="$BARE2" for-each-ref --format='%(refname)' | sort))
assert_eq "the only ref pushed is the publish branch" "refs/heads/chore/graph-publish-$(corpus_slug_of "$REPO2")" "$BARE2_NEW_REFS"
assert_contains "a PR was opened for the publish branch" "gh pr create" "$(cat "$FAKE_GH_LOG")"
CORPUS_SLUG=$(corpus_slug_of "$REPO2")
assert_contains "graph-publish committed to the predicted branch" "chore/graph-publish-${CORPUS_SLUG}" "$out"
# The commit actually reached the bare origin.
bare_graph_sha=$(git --git-dir="$BARE2" rev-parse --verify --quiet "chore/graph-publish-${CORPUS_SLUG}:graphify-out/graph.json" 2>/dev/null || echo MISSING)
assert_not_contains "published branch landed on the bare origin" "MISSING" "$bare_graph_sha"
merge_log=$(cat "$FAKE_MERGE_LOG")
assert_contains "merge-on-green invoked with the predicted branch selector" "args: chore/graph-publish-${CORPUS_SLUG}" "$merge_log"
assert_contains "merge-on-green invoked with ARMAUTOMERGE=1" "ARMAUTOMERGE=1" "$merge_log"
# merge-on-green.sh fails closed (exit 19) without the
# HIMMEL_REPO anchor, so an unset one must reach it as this checkout's root.
assert_contains "merge-on-green receives HIMMEL_REPO = this checkout when unset" "HIMMEL_REPO=$(cd "$SCRIPT_DIR/../.." && pwd)" "$merge_log"
LEDGER_LINE2=$(tail -n1 "$LEDGER2/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "ledger action=merged" '"action":"merged"' "$LEDGER_LINE2"
assert_contains "ledger pr field populated" '"pr":"https://github.com/test/test/pull/42"' "$LEDGER_LINE2"
# Worktree dirname equals the corpus slug (must match, or
# merge-on-green's selector would target a branch graph-publish.sh never
# created -- see the script's header).
if [ -d "$HOME2/.claude/graph-cadence/$CORPUS_SLUG" ]; then
    pass "worktree dirname matches the predicted corpus slug"
else
    fail "worktree dirname does not match corpus slug" "$(ls "$HOME2/.claude/graph-cadence" 2>/dev/null)"
fi

# =============================================================================
# Test 3: merge-on-green declines with a genuine DEFERRAL code (14, check-ci
# gate not green) -> action=published, NOT failed
# =============================================================================
echo "TEST: merge-on-green rc=14 (check-ci not green -- a genuine deferral) -> action=published (not an error)"
REPO3="$TMP_ROOT/t3-primary"; BARE3="$TMP_ROOT/t3-origin.git"
HOME3="$TMP_ROOT/t3-home"; LEDGER3="$TMP_ROOT/t3-ledger"
mkdir -p "$HOME3" "$LEDGER3"
seed_repo "$REPO3" "$BARE3" 20
: > "$FAKE_MERGE_LOG"
rc=0
out=$(HIMMEL_REPO="$TMP_ROOT/t3-anchor" HOME="$HOME3" GRAPH_CADENCE_HIMMEL_ROOT="$REPO3" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER3" FAKE_MERGE_RC=14 \
      run_gc --threshold 10 2>&1) || rc=$?
assert_eq "not-yet-mergeable rc=0 (not a failure)" "0" "$rc"
assert_contains "a HIMMEL_REPO already set is passed through unchanged" "HIMMEL_REPO=$TMP_ROOT/t3-anchor" "$(cat "$FAKE_MERGE_LOG")"
LEDGER_LINE3=$(tail -n1 "$LEDGER3/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "ledger action=published on a non-landing merge-on-green" '"action":"published"' "$LEDGER_LINE3"

# =============================================================================
# Test 3b (PR-B panel r1, codex-7): merge-on-green fails with an EXECUTION
# failure code (12, repo/base misconfigured -- NOT a time-resolving
# deferral) -> action=failed, rc!=0. Before this fix EVERY non-zero
# merge-on-green rc read as "published" -- a permanently broken merge worker
# (missing gh, misconfigured base, unwritable audit sink) would have reported
# healthy forever.
# =============================================================================
echo "TEST: merge-on-green rc=12 (execution/environment failure, not a deferral) -> action=failed, rc!=0"
REPO3b="$TMP_ROOT/t3b-primary"; BARE3b="$TMP_ROOT/t3b-origin.git"
HOME3b="$TMP_ROOT/t3b-home"; LEDGER3b="$TMP_ROOT/t3b-ledger"
mkdir -p "$HOME3b" "$LEDGER3b"
seed_repo "$REPO3b" "$BARE3b" 20
: > "$FAKE_MERGE_LOG"
rc=0
out=$(HOME="$HOME3b" GRAPH_CADENCE_HIMMEL_ROOT="$REPO3b" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER3b" FAKE_MERGE_RC=12 \
      run_gc --threshold 10 2>&1) || rc=$?
if [ "$rc" != "0" ]; then pass "merge execution failure returns non-zero rc (got $rc)"; else fail "merge execution failure returned rc=0"; fi
LEDGER_LINE3b=$(tail -n1 "$LEDGER3b/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "ledger action=failed on a merge execution failure (not published)" '"action":"failed"' "$LEDGER_LINE3b"
assert_not_contains "ledger action is not published for an execution failure" '"action":"published"' "$LEDGER_LINE3b"
assert_not_contains "ledger action is not failed" '"action":"failed"' "$LEDGER_LINE3"

# =============================================================================
# Test 3c: merge-on-green rc=18 (GitHub-blocked: a required check
# missing, a required review outstanding, or a ruleset refusal) needs a human and
# was alerted once -- a LOUD failure, never the quiet "published" of a deferral.
# =============================================================================
echo "TEST: merge-on-green rc=18 (GitHub-blocked, not a deferral) -> action=failed, rc!=0"
REPO3c="$TMP_ROOT/t3c-primary"; BARE3c="$TMP_ROOT/t3c-origin.git"
HOME3c="$TMP_ROOT/t3c-home"; LEDGER3c="$TMP_ROOT/t3c-ledger"
mkdir -p "$HOME3c" "$LEDGER3c"
seed_repo "$REPO3c" "$BARE3c" 20
: > "$FAKE_MERGE_LOG"
rc=0
out=$(HOME="$HOME3c" GRAPH_CADENCE_HIMMEL_ROOT="$REPO3c" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER3c" FAKE_MERGE_RC=18 \
      run_gc --threshold 10 2>&1) || rc=$?
if [ "$rc" != "0" ]; then pass "GitHub-blocked merge returns non-zero rc (got $rc)"; else fail "GitHub-blocked merge returned rc=0"; fi
LEDGER_LINE3c=$(tail -n1 "$LEDGER3c/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "ledger action=failed on a GitHub-blocked merge" '"action":"failed"' "$LEDGER_LINE3c"
assert_not_contains "ledger action is not published for a GitHub-blocked merge" '"action":"published"' "$LEDGER_LINE3c"

# =============================================================================
# Test 4: ast-update.sh fails -> action=failed, rc!=0, pipeline short-circuits
# =============================================================================
echo "TEST: a failing structural refresh -> action=failed, non-zero rc, no publish/merge attempted"
REPO4="$TMP_ROOT/t4-primary"; BARE4="$TMP_ROOT/t4-origin.git"
HOME4="$TMP_ROOT/t4-home"; LEDGER4="$TMP_ROOT/t4-ledger"
mkdir -p "$HOME4" "$LEDGER4"
seed_repo "$REPO4" "$BARE4" 20
: > "$FAKE_MERGE_LOG"
rc=0
out=$(HOME="$HOME4" GRAPH_CADENCE_HIMMEL_ROOT="$REPO4" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER4" FAKE_GRAPHIFY_FAIL=1 \
      run_gc --threshold 10 2>&1) || rc=$?
if [ "$rc" != "0" ]; then pass "failing refresh returns non-zero rc (got $rc)"; else fail "failing refresh returned rc=0"; fi
LEDGER_LINE4=$(tail -n1 "$LEDGER4/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "ledger action=failed" '"action":"failed"' "$LEDGER_LINE4"
assert_not_contains "ledger error field is not null on failure" '"error":null' "$LEDGER_LINE4"
assert_eq "failing refresh never invoked merge-on-green" "" "$(cat "$FAKE_MERGE_LOG")"
CORPUS_SLUG4=$(corpus_slug_of "$REPO4")
bare_branch4=$(git --git-dir="$BARE4" rev-parse --verify --quiet "chore/graph-publish-${CORPUS_SLUG4}" 2>/dev/null || echo MISSING)
assert_eq "failing refresh never reached the bare origin's publish branch" "MISSING" "$bare_branch4"

# =============================================================================
# Test 5: standard flow-run-ledger row lands too
# =============================================================================
echo "TEST: the standard flow-run-ledger start/end pair is also written"
FLOW_LEDGER5="$TMP_ROOT/t5-flow-runs.jsonl"
REPO5="$TMP_ROOT/t5-primary"; BARE5="$TMP_ROOT/t5-origin.git"
HOME5="$TMP_ROOT/t5-home"; LEDGER5="$TMP_ROOT/t5-ledger"
mkdir -p "$HOME5" "$LEDGER5"
seed_repo "$REPO5" "$BARE5" 3
rc=0
HOME="$HOME5" GRAPH_CADENCE_HIMMEL_ROOT="$REPO5" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER5" \
    HIMMEL_FLOW_RUNS_LEDGER="$FLOW_LEDGER5" \
    run_gc --threshold 10 >/dev/null 2>&1 || rc=$?
assert_eq "flow-run test rc=0" "0" "$rc"
flow_content=$(cat "$FLOW_LEDGER5" 2>/dev/null || echo MISSING)
assert_contains "flow-run start row" '"ev":"start"' "$flow_content"
assert_contains "flow-run end row"   '"ev":"end"'   "$flow_content"
assert_contains "flow-run flow name is graph-publish-<slug>" "graph-publish-" "$flow_content"

# --- Test 5b: ledger dir cannot be created -> start row AND error end row ---
# A regular file where the directory must be makes mkdir -p fail with ENOTDIR
# at any privilege level.
echo "TEST: LEDGER_DIR uncreatable -> rc=2 and the flow-run start row is paired with an error end row"
FLOW_LEDGER5b="$TMP_ROOT/t5b-flow-runs.jsonl"
REPO5b="$TMP_ROOT/t5b-primary"; BARE5b="$TMP_ROOT/t5b-origin.git"
HOME5b="$TMP_ROOT/t5b-home"; LEDGER5b="$TMP_ROOT/t5b-ledger-root"
mkdir -p "$HOME5b"
: > "$LEDGER5b"
seed_repo "$REPO5b" "$BARE5b" 3
: > "$FLOW_LEDGER5b"
rc=0
out=$(HOME="$HOME5b" GRAPH_CADENCE_HIMMEL_ROOT="$REPO5b" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER5b" \
    HIMMEL_FLOW_RUNS_LEDGER="$FLOW_LEDGER5b" \
    run_gc --threshold 10 2>&1) || rc=$?
assert_eq "uncreatable ledger dir rc=2" "2" "$rc"
assert_contains "uncreatable ledger dir names the path" "could not create" "$out"
flow_content=$(cat "$FLOW_LEDGER5b" 2>/dev/null || echo MISSING)
assert_contains "uncreatable ledger dir: flow-run start row" '"ev":"start"' "$flow_content"
assert_contains "uncreatable ledger dir: flow-run end row"   '"ev":"end"'   "$flow_content"
assert_contains "uncreatable ledger dir: end row is outcome error" '"outcome":"error"' "$flow_content"

# =============================================================================
# Test 6: primary checkout provably untouched by a full run
# =============================================================================
echo "TEST: primary checkout branch/HEAD/status/worktree-list unchanged after a full run"
REPO6="$TMP_ROOT/t6-primary"; BARE6="$TMP_ROOT/t6-origin.git"
HOME6="$TMP_ROOT/t6-home"; LEDGER6="$TMP_ROOT/t6-ledger"
mkdir -p "$HOME6" "$LEDGER6"
seed_repo "$REPO6" "$BARE6" 20
branch_before=$(git -C "$REPO6" rev-parse --abbrev-ref HEAD)
head_before=$(git -C "$REPO6" rev-parse HEAD)
status_before=$(git -C "$REPO6" status --porcelain)
# The PRIMARY's own row in `git worktree list` (path + HEAD + branch) --
# NOT the whole table, whose column padding shifts once a second (longer)
# path is added, which would make even an UNCHANGED primary row compare
# unequal byte-for-byte. What must not change is the primary's OWN entry.
primary_row_before=$(git -C "$REPO6" worktree list --porcelain | grep -A2 "^worktree $REPO6\$")
rc=0
HOME="$HOME6" GRAPH_CADENCE_HIMMEL_ROOT="$REPO6" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER6" \
    run_gc --threshold 10 >/dev/null 2>&1 || rc=$?
assert_eq "primary-untouched run rc=0" "0" "$rc"
branch_after=$(git -C "$REPO6" rev-parse --abbrev-ref HEAD)
head_after=$(git -C "$REPO6" rev-parse HEAD)
status_after=$(git -C "$REPO6" status --porcelain)
primary_row_after=$(git -C "$REPO6" worktree list --porcelain | grep -A2 "^worktree $REPO6\$")
assert_eq "primary branch unchanged"  "$branch_before"  "$branch_after"
assert_eq "primary HEAD unchanged"    "$head_before"     "$head_after"
assert_eq "primary status unchanged (still clean)" "$status_before" "$status_after"
assert_eq "primary's OWN worktree-list row unchanged" "$primary_row_before" "$primary_row_after"
# The dedicated cadence worktree IS expected to appear as a NEW row -- that
# is the sanctioned mechanism (git worktree add run FROM the primary, which
# never touches the primary's own HEAD/index/branch, asserted above). Assert
# it is EXACTLY the dedicated path, not some other mutation.
CORPUS_SLUG6=$(corpus_slug_of "$REPO6")
wt_list6=$(git -C "$REPO6" worktree list --porcelain)
if grepq "$wt_list6" -F "worktree $HOME6/.claude/graph-cadence/$CORPUS_SLUG6"; then
    pass "the only new worktree row is the dedicated cadence worktree"
else
    fail "no dedicated cadence worktree row found" "$(git -C "$REPO6" worktree list)"
fi

# =============================================================================
# Test 7: env -i (hermetic environment), pinned to the fixture -- proves the
# PATH self-heal + HANDOVER_DIR-via-.env + HOME/getent-fallback resolution.
# =============================================================================
echo "TEST: env -i (no inherited PATH/HOME) still completes, pinned to the fixture"
REPO7="$TMP_ROOT/t7-primary"; BARE7="$TMP_ROOT/t7-origin.git"
HOME7="$TMP_ROOT/t7-home"; LEDGER7="$TMP_ROOT/t7-ledger"
mkdir -p "$HOME7" "$LEDGER7"
seed_repo "$REPO7" "$BARE7" 20
: > "$FAKE_MERGE_LOG"
rc=0
out=$(env -i \
        HOME="$HOME7" \
        PATH="$FAKE_BIN:/usr/local/bin:/usr/bin:/bin" \
        FORGE=github \
        GH_CMD="$FAKE_GH" \
        FAKE_GH_LOG="$FAKE_GH_LOG" \
        GRAPH_CADENCE_MERGE_ON_GREEN="$FAKE_MERGE" \
        FAKE_MERGE_LOG="$FAKE_MERGE_LOG" \
        GRAPH_CADENCE_HIMMEL_ROOT="$REPO7" \
        GRAPH_CADENCE_LEDGER_ROOT="$LEDGER7" \
        bash "$CADENCE" --threshold 10 2>&1) || rc=$?
assert_eq "env -i (with PATH/HOME given) rc=0" "0" "$rc"
LEDGER_LINE7=$(tail -n1 "$LEDGER7/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "env -i run still writes a ledger row" '"action":"merged"' "$LEDGER_LINE7"

echo "TEST: env -i with NO PATH at all -- self-heal fallback resolves git/coreutils"
REPO7b="$TMP_ROOT/t7b-primary"; BARE7b="$TMP_ROOT/t7b-origin.git"
HOME7b="$TMP_ROOT/t7b-home"; LEDGER7b="$TMP_ROOT/t7b-ledger"
mkdir -p "$HOME7b" "$LEDGER7b"
seed_repo "$REPO7b" "$BARE7b" 3
rc=0
out=$(env -i \
        HOME="$HOME7b" \
        GRAPH_CADENCE_HIMMEL_ROOT="$REPO7b" \
        GRAPH_CADENCE_LEDGER_ROOT="$LEDGER7b" \
        bash "$CADENCE" --threshold 10 2>&1) || rc=$?
assert_eq "env -i with no PATH still completes (below-threshold path needs only git)" "0" "$rc"
assert_contains "env -i no-PATH run reaches the skip decision (git resolved via self-heal)" "skipping" "$out"

echo "TEST: env -i with NO HOME at all -- getent fallback resolves a real HOME"
REPO7c="$TMP_ROOT/t7c-primary"; BARE7c="$TMP_ROOT/t7c-origin.git"
LEDGER7c="$TMP_ROOT/t7c-ledger"
FLOW_LEDGER7c="$TMP_ROOT/t7c-flow-runs.jsonl"
mkdir -p "$LEDGER7c"
seed_repo "$REPO7c" "$BARE7c" 3
# PR-B panel r2, codex-5: HOME is deliberately left unset here so the script
# falls back to getent (a REAL passwd lookup, resolving the REAL operator's
# HOME) -- but the flow-run ledger and the dedicated worktree BOTH default
# off that same resolved HOME, and this case previously pinned neither. The
# flow-run write happens unconditionally, early (before the threshold check
# even runs), so every case run wrote a start/end pair into the REAL
# operator's ~/.himmel/flow-runs.jsonl -- a test writing into real state,
# exactly the class PR-A spent three rounds on. Same fix that finally held
# there: extend the SAME env -i allowlist this case already uses (it is
# already the right shape) rather than leaving any HOME-derived default
# unpinned. GRAPH_CADENCE_WORKTREE_DIR is pinned too, belt-and-suspenders --
# this fixture's low commit count keeps the run below --threshold today so
# it never reaches worktree creation, but nothing here should depend on that
# staying true.
GRAPH_CADENCE_WORKTREE_DIR_7c="$TMP_ROOT/t7c-worktree"
rc=0
out=$(env -i \
        PATH="$FAKE_BIN:/usr/local/bin:/usr/bin:/bin" \
        GRAPH_CADENCE_HIMMEL_ROOT="$REPO7c" \
        GRAPH_CADENCE_LEDGER_ROOT="$LEDGER7c" \
        GRAPH_CADENCE_WORKTREE_DIR="$GRAPH_CADENCE_WORKTREE_DIR_7c" \
        HIMMEL_FLOW_RUNS_LEDGER="$FLOW_LEDGER7c" \
        bash "$CADENCE" --threshold 10 2>&1) || rc=$?
assert_eq "env -i with no HOME still completes (getent fallback)" "0" "$rc"
assert_not_contains "env -i no-HOME run does not report HOME unresolvable" "HOME is unset/unresolvable" "$out"
flow7c=$(cat "$FLOW_LEDGER7c" 2>/dev/null || echo MISSING)
assert_contains "flow-run ledger lands in the FIXTURE, not real operator state" '"ev":"start"' "$flow7c"

# --- HANDOVER_DIR unset (no test-seam GRAPH_CADENCE_LEDGER_ROOT either) -----
# cron gives no login shell, so HANDOVER_DIR is exactly
# the variable that goes missing there. This is the control that proves the
# runner fails LOUDLY instead of silently falling back to himmel's own
# handovers/ Mode-A stub (which would write the cadence ledger straight into
# the git repo it publishes -- this happened once for real during this
# ticket's implementation, caught before commit).
echo "TEST: env -i with HANDOVER_DIR unset and no ledger-root seam -> loud refusal, non-zero rc, flow-run error row"
REPO7d="$TMP_ROOT/t7d-primary"; BARE7d="$TMP_ROOT/t7d-origin.git"
HOME7d="$TMP_ROOT/t7d-home"
FLOW_LEDGER7d="$TMP_ROOT/t7d-flow-runs.jsonl"
# Empty, dedicated (never real) dotenv root -- PR-B panel r1 codex-5: this
# checkout's own REPO_ROOT/.env happening to carry no HANDOVER_DIR is an
# ACCIDENT of this worktree's disk state, not something this test asserts.
# Pin GRAPH_CADENCE_DOTENV_ROOT to an empty dir the same way graphmap-
# cadence.sh's own credential-check tests pin GRAPHMAP_DOTENV_ROOT, so this
# control is hermetic by construction, not by luck -- matching the PR-A
# lesson (explicit env -i allowlist, never an incidental absence).
DOTENV_ROOT7d="$TMP_ROOT/t7d-dotenv-empty"
mkdir -p "$HOME7d" "$DOTENV_ROOT7d"
seed_repo "$REPO7d" "$BARE7d" 20
rc=0
out=$(env -i \
        HOME="$HOME7d" \
        PATH="$FAKE_BIN:/usr/local/bin:/usr/bin:/bin" \
        GRAPH_CADENCE_HIMMEL_ROOT="$REPO7d" \
        GRAPH_CADENCE_DOTENV_ROOT="$DOTENV_ROOT7d" \
        HIMMEL_FLOW_RUNS_LEDGER="$FLOW_LEDGER7d" \
        bash "$CADENCE" --threshold 10 2>&1) || rc=$?
if [ "$rc" != "0" ]; then pass "HANDOVER_DIR-unset refusal returns non-zero rc (got $rc)"; else fail "HANDOVER_DIR-unset run returned rc=0"; fi
assert_contains "HANDOVER_DIR-unset refusal names the variable" "HANDOVER_DIR is unset" "$out"
assert_contains "HANDOVER_DIR-unset refusal explains the Mode-A risk" "handovers/ stub" "$out"
assert_not_contains "no ledger.jsonl written anywhere under HOME (no silent Mode-A fallback)" '"action"' "$(find "$HOME7d" -name 'ledger.jsonl' -exec cat {} \; 2>/dev/null)"
flow_content7d=$(cat "$FLOW_LEDGER7d" 2>/dev/null || echo MISSING)
assert_contains "flow-run ledger STILL records the refusal (start row)" '"ev":"start"' "$flow_content7d"
assert_contains "flow-run ledger STILL records the refusal (end row, outcome=error)" '"ev":"end"' "$flow_content7d"
assert_contains "flow-run end row outcome is error" '"outcome":"error"' "$flow_content7d"
# The runner's own per-fire log also carries the refusal (WORKTREE_DIR.log,
# next to the never-created worktree -- see the script's LOG_FILE derivation).
CORPUS_SLUG7d=$(corpus_slug_of "$REPO7d")
log7d="$HOME7d/.claude/graph-cadence/${CORPUS_SLUG7d}.log"
if [ -f "$log7d" ] && grep -qF "HANDOVER_DIR is unset" "$log7d"; then
    pass "the runner's own per-fire log also carries the refusal"
else
    fail "per-fire log missing/does not carry the refusal" "$log7d: $(cat "$log7d" 2>/dev/null || echo ABSENT)"
fi

echo "TEST: broken HANDOVER_DIR (no ledger-root seam) -> rc 2, prints/logs no placeholder value"
REPO7d2="$TMP_ROOT/t7d2-primary"; BARE7d2="$TMP_ROOT/t7d2-origin.git"
HOME7d2="$TMP_ROOT/t7d2-home"
FLOW_LEDGER7d2="$TMP_ROOT/t7d2-flow-runs.jsonl"
DOTENV_ROOT7d2="$TMP_ROOT/t7d2-dotenv-empty"
mkdir -p "$HOME7d2" "$DOTENV_ROOT7d2"
seed_repo "$REPO7d2" "$BARE7d2" 20
rc=0
out=$(unset GRAPH_CADENCE_LEDGER_ROOT
        HOME="$HOME7d2" \
        HIMMEL_CONFIG_DIR="$DOTENV_ROOT7d2" \
        HIMMELCTL_CACHE_DIR="$DOTENV_ROOT7d2" \
        GRAPH_CADENCE_HIMMEL_ROOT="$REPO7d2" \
        GRAPH_CADENCE_DOTENV_ROOT="$DOTENV_ROOT7d2" \
        HIMMEL_FLOW_RUNS_LEDGER="$FLOW_LEDGER7d2" \
        HANDOVER_DIR="PLACEHOLDER-NOT-A-DIR" \
        run_gc --threshold 10 2>&1) || rc=$?
assert_eq "broken HANDOVER_DIR refusal exits 2" "2" "$rc"
assert_contains "broken HANDOVER_DIR refusal keeps usable-root wording" "HANDOVER_DIR is set but does not resolve to a usable handover root" "$out"
assert_contains "broken HANDOVER_DIR refusal keeps resolver diagnostic" "HANDOVER_DIR is set but is not a directory" "$out"
assert_not_contains "broken HANDOVER_DIR refusal prints no placeholder value" "PLACEHOLDER-NOT-A-DIR" "$out"
flow_content7d2=$(cat "$FLOW_LEDGER7d2" 2>/dev/null || echo MISSING)
assert_contains "broken HANDOVER_DIR flow-run ledger keeps refusal text" "usable handover root" "$flow_content7d2"
assert_not_contains "broken HANDOVER_DIR flow-run ledger carries no placeholder value" "PLACEHOLDER-NOT-A-DIR" "$flow_content7d2"
CORPUS_SLUG7d2=$(corpus_slug_of "$REPO7d2")
log7d2="$HOME7d2/.claude/graph-cadence/${CORPUS_SLUG7d2}.log"
log_content7d2=$(cat "$log7d2" 2>/dev/null || echo MISSING)
assert_contains "broken HANDOVER_DIR per-fire log keeps refusal text" "usable handover root" "$log_content7d2"
assert_not_contains "broken HANDOVER_DIR per-fire log carries no placeholder value" "PLACEHOLDER-NOT-A-DIR" "$log_content7d2"

# --- HANDOVER_DIR set to a real (temp) dir, no ledger-root seam -------------
# The twin control: with HANDOVER_DIR actually resolvable, the SAME env -i
# scenario completes normally and the ledger lands under it.
echo "TEST: env -i with HANDOVER_DIR set to a resolvable dir (no ledger-root seam) -> ledger lands there"
REPO7e="$TMP_ROOT/t7e-primary"; BARE7e="$TMP_ROOT/t7e-origin.git"
HOME7e="$TMP_ROOT/t7e-home"; HANDOVER7e="$TMP_ROOT/t7e-handover"
mkdir -p "$HOME7e" "$HANDOVER7e"
seed_repo "$REPO7e" "$BARE7e" 20
: > "$FAKE_MERGE_LOG"
rc=0
out=$(env -i \
        HOME="$HOME7e" \
        PATH="$FAKE_BIN:/usr/local/bin:/usr/bin:/bin" \
        FORGE=github \
        GH_CMD="$FAKE_GH" \
        FAKE_GH_LOG="$FAKE_GH_LOG" \
        GRAPH_CADENCE_MERGE_ON_GREEN="$FAKE_MERGE" \
        FAKE_MERGE_LOG="$FAKE_MERGE_LOG" \
        GRAPH_CADENCE_HIMMEL_ROOT="$REPO7e" \
        HANDOVER_DIR="$HANDOVER7e" \
        bash "$CADENCE" --threshold 10 2>&1) || rc=$?
assert_eq "HANDOVER_DIR-set (no seam) run rc=0" "0" "$rc"
ledger7e=$(tail -n1 "$HANDOVER7e/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "ledger lands under the resolvable HANDOVER_DIR, not the seam" '"action":"merged"' "$ledger7e"

# =============================================================================
# PR-B panel r1 tests (codex-1 through codex-6)
# =============================================================================

# --- codex-3: --corpus-root refuses anything but the resolved primary ------
echo "TEST: --corpus-root pointing at a DIFFERENT repo is refused (rc=1), never silently publishes the wrong corpus"
REPO_A="$TMP_ROOT/corpus-a"; BARE_A="$TMP_ROOT/corpus-a-origin.git"
REPO_B="$TMP_ROOT/corpus-b"; BARE_B="$TMP_ROOT/corpus-b-origin.git"
seed_repo "$REPO_A" "$BARE_A" 20
seed_repo "$REPO_B" "$BARE_B" 3
LEDGER_CORPUS_A="$TMP_ROOT/corpus-a-ledger"
mkdir -p "$LEDGER_CORPUS_A" "$TMP_ROOT/corpus-refusal-home" "$TMP_ROOT/corpus-ok-home"
rc=0
out=$(HOME="$TMP_ROOT/corpus-refusal-home" GRAPH_CADENCE_HIMMEL_ROOT="$REPO_A" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER_CORPUS_A" \
      run_gc --threshold 10 --corpus-root "$REPO_B" 2>&1) || rc=$?
assert_eq "mismatched --corpus-root rc=1" "1" "$rc"
assert_contains "refusal names the flag" "--corpus-root" "$out"
assert_contains "refusal says himmel is the only wired corpus" "only corpus this script is wired for" "$out"

echo "TEST: --corpus-root equal to the resolved primary is accepted (the only value that works today)"
: > "$FAKE_MERGE_LOG"
rc=0
out=$(HOME="$TMP_ROOT/corpus-ok-home" GRAPH_CADENCE_HIMMEL_ROOT="$REPO_A" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER_CORPUS_A" \
      run_gc --threshold 10 --corpus-root "$REPO_A" 2>&1) || rc=$?
assert_eq "matching --corpus-root proceeds normally" "0" "$rc"
assert_not_contains "matching --corpus-root is not refused" "only corpus this script is wired for" "$out"

# --- codex-2: identity check refuses a foreign checkout at WORKTREE_DIR ----
echo "TEST: a foreign (non-worktree) git checkout squatting at WORKTREE_DIR is refused, never destroyed"
REPO4c="$TMP_ROOT/t4c-primary"; BARE4c="$TMP_ROOT/t4c-origin.git"
HOME4c="$TMP_ROOT/t4c-home"; LEDGER4c="$TMP_ROOT/t4c-ledger"
mkdir -p "$HOME4c" "$LEDGER4c"
seed_repo "$REPO4c" "$BARE4c" 20
CORPUS_SLUG4c=$(corpus_slug_of "$REPO4c")
FOREIGN_WT="$HOME4c/.claude/graph-cadence/$CORPUS_SLUG4c"
mkdir -p "$(dirname "$FOREIGN_WT")"
git init -q "$FOREIGN_WT" >/dev/null 2>&1
git -C "$FOREIGN_WT" config user.email t@test.com
git -C "$FOREIGN_WT" config user.name test
echo "unrelated, uncommitted, precious work" > "$FOREIGN_WT/precious-uncommitted-file.txt"
rc=0
out=$(HOME="$HOME4c" GRAPH_CADENCE_HIMMEL_ROOT="$REPO4c" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER4c" \
      run_gc --threshold 10 2>&1) || rc=$?
if [ "$rc" != "0" ]; then pass "foreign checkout at WORKTREE_DIR is refused (non-zero rc, got $rc)"; else fail "foreign checkout run returned rc=0"; fi
assert_contains "refusal names the missing ownership marker" "no graph-cadence ownership marker" "$out"
if [ -f "$FOREIGN_WT/precious-uncommitted-file.txt" ]; then
    pass "the foreign checkout's uncommitted file survives untouched"
else
    fail "the foreign checkout's file was destroyed -- this is exactly the class codex-2 exists to prevent"
fi
foreign_content=$(cat "$FOREIGN_WT/precious-uncommitted-file.txt" 2>/dev/null || echo MISSING)
assert_contains "the foreign checkout's file content is byte-identical (no reset/clean ran)" "unrelated, uncommitted, precious work" "$foreign_content"
LEDGER_LINE4c=$(tail -n1 "$LEDGER4c/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "ledger records this as failed, not a silent skip" '"action":"failed"' "$LEDGER_LINE4c"

# --- A SIBLING WORKTREE of the SAME repo -- not a foreign clone -- squatting at
# WORKTREE_DIR. A bare --git-common-dir check would PASS this
# (same repo!) and go on to checkout/reset/clean it, destroying whatever
# that sibling worktree had uncommitted. This is the single most dangerous
# case for the identity check.
echo "TEST: a SIBLING WORKTREE of the SAME repo squatting at WORKTREE_DIR is refused too (round-1's exact gap)"
REPO4g="$TMP_ROOT/t4g-primary"; BARE4g="$TMP_ROOT/t4g-origin.git"
HOME4g="$TMP_ROOT/t4g-home"; LEDGER4g="$TMP_ROOT/t4g-ledger"
mkdir -p "$HOME4g" "$LEDGER4g"
seed_repo "$REPO4g" "$BARE4g" 20
CORPUS_SLUG4g=$(corpus_slug_of "$REPO4g")
SIBLING_WT="$HOME4g/.claude/graph-cadence/$CORPUS_SLUG4g"
mkdir -p "$(dirname "$SIBLING_WT")"
# A REAL worktree of REPO4g -- git worktree add, not git init. Its
# --git-common-dir genuinely matches REPO4g's own, so a --git-common-dir
# check alone would pass it.
git -C "$REPO4g" worktree add -q "$SIBLING_WT" -b some-other-feature-branch >/dev/null 2>&1
echo "sibling worktree's own uncommitted, precious work" > "$SIBLING_WT/sibling-precious-file.txt"
rc=0
out=$(HOME="$HOME4g" GRAPH_CADENCE_HIMMEL_ROOT="$REPO4g" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER4g" \
      run_gc --threshold 10 2>&1) || rc=$?
if [ "$rc" != "0" ]; then pass "sibling worktree squatting at WORKTREE_DIR is refused (non-zero rc, got $rc)"; else fail "sibling-worktree run returned rc=0 -- ROUND-1's EXACT GAP IS STILL OPEN"; fi
assert_contains "refusal names the missing ownership marker" "no graph-cadence ownership marker" "$out"
sibling_content=$(cat "$SIBLING_WT/sibling-precious-file.txt" 2>/dev/null || echo MISSING)
assert_contains "the sibling worktree's file survives byte-identical (no reset/clean ran)" "sibling worktree's own uncommitted, precious work" "$sibling_content"
sibling_branch=$(git -C "$SIBLING_WT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo MISSING)
assert_eq "the sibling worktree's own branch is untouched (not switched to graph-cadence-work)" "some-other-feature-branch" "$sibling_branch"
git -C "$REPO4g" worktree remove --force "$SIBLING_WT" >/dev/null 2>&1 || true

# --- codex-2 (cont.): WORKTREE_DIR resolving to the PRIMARY CHECKOUT ITSELF
# -- the single most catastrophic instance -- rejected explicitly.
echo "TEST: WORKTREE_DIR resolving to the PRIMARY checkout itself is refused explicitly"
REPO4h="$TMP_ROOT/t4h-primary"; BARE4h="$TMP_ROOT/t4h-origin.git"
HOME4h="$TMP_ROOT/t4h-home"; LEDGER4h="$TMP_ROOT/t4h-ledger"
mkdir -p "$HOME4h" "$LEDGER4h"
seed_repo "$REPO4h" "$BARE4h" 20
rc=0
out=$(HOME="$HOME4h" GRAPH_CADENCE_HIMMEL_ROOT="$REPO4h" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER4h" \
      GRAPH_CADENCE_WORKTREE_DIR="$REPO4h" \
      run_gc --threshold 10 2>&1) || rc=$?
if [ "$rc" != "0" ]; then pass "WORKTREE_DIR=primary is refused (non-zero rc, got $rc)"; else fail "WORKTREE_DIR=primary run returned rc=0"; fi
assert_contains "refusal names the primary-checkout case explicitly" "resolves to the PRIMARY checkout itself" "$out"
primary_branch4h=$(git -C "$REPO4h" rev-parse --abbrev-ref HEAD 2>/dev/null || echo MISSING)
assert_eq "the primary checkout's own branch is untouched" "main" "$primary_branch4h"

# --- codex-2 (cont.): the ownership marker persists across runs (re-stamped
# after clean -fdx, which would otherwise wipe it as untracked) -- a SECOND
# legitimate run against the SAME dedicated worktree must succeed, not be
# refused as "foreign" by its own prior run's cleanup.
echo "TEST: a second run against the SAME dedicated worktree succeeds (ownership marker survives clean -fdx)"
REPO4i="$TMP_ROOT/t4i-primary"; BARE4i="$TMP_ROOT/t4i-origin.git"
HOME4i="$TMP_ROOT/t4i-home"; LEDGER4i="$TMP_ROOT/t4i-ledger"
mkdir -p "$HOME4i" "$LEDGER4i"
seed_repo "$REPO4i" "$BARE4i" 20
: > "$FAKE_MERGE_LOG"
rc=0
run_gc_env4i() {
    HOME="$HOME4i" GRAPH_CADENCE_HIMMEL_ROOT="$REPO4i" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER4i" run_gc --threshold 10
}
out1=$(run_gc_env4i 2>&1) || rc=$?
assert_eq "first run against a fresh worktree succeeds" "0" "$rc"
assert_not_contains "first run is not refused as foreign (it just created the worktree)" "no graph-cadence ownership marker" "$out1"
rc=0
out2=$(run_gc_env4i 2>&1) || rc=$?
assert_eq "second run against the SAME worktree also succeeds (marker survived)" "0" "$rc"
assert_not_contains "second run is not refused as foreign" "no graph-cadence ownership marker" "$out2"

# A fire without --semantic (the pause marker drops it) must keep the semantic
# manifest + cache, or every resume re-extracts the whole corpus.
echo "TEST: a run without --semantic keeps an existing graphify-out/semantic-manifest.json through clean -fdx"
WT4i="$HOME4i/.claude/graph-cadence/$(corpus_slug_of "$REPO4i")"
mkdir -p "$WT4i/graphify-out"
printf '{"files":{}}' > "$WT4i/graphify-out/semantic-manifest.json"
rc=0
out3=$(run_gc_env4i 2>&1) || rc=$?
assert_eq "run with a planted manifest succeeds" "0" "$rc"
if [ -f "$WT4i/graphify-out/semantic-manifest.json" ]; then
    pass "semantic-manifest.json survives a fire without --semantic"
else
    fail "semantic-manifest.json was deleted by clean -fdx on a non-semantic fire" "$out3"
fi

# --- codex-1: pipeline lock serializes overlapping runs ---------------------
echo "TEST: a held pipeline lock makes an overlapping run skip cleanly, never touching the worktree"
REPO4d="$TMP_ROOT/t4d-primary"; BARE4d="$TMP_ROOT/t4d-origin.git"
HOME4d="$TMP_ROOT/t4d-home"; LEDGER4d="$TMP_ROOT/t4d-ledger"
mkdir -p "$HOME4d" "$LEDGER4d"
seed_repo "$REPO4d" "$BARE4d" 20
CORPUS_SLUG4d=$(corpus_slug_of "$REPO4d")
PRE_LOCK="$HOME4d/.claude/graph-cadence/${CORPUS_SLUG4d}.lock"
mkdir -p "$(dirname "$PRE_LOCK")"
mkdir "$PRE_LOCK"
# A LIVE holder (this test shell, fresh heartbeat) on this host -- a dead one,
# or a live pid with a stale heartbeat, is refused, not skipped (see the
# stale-lock cases further down).
echo "$$" > "$PRE_LOCK/pid"
uname -n > "$PRE_LOCK/host"
date -u +%s > "$PRE_LOCK/heartbeat"
: > "$FAKE_MERGE_LOG"
rc=0
out=$(HOME="$HOME4d" GRAPH_CADENCE_HIMMEL_ROOT="$REPO4d" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER4d" \
      run_gc --threshold 10 2>&1) || rc=$?
assert_eq "lock-contended run exits 0 (skip, not a failure)" "0" "$rc"
assert_contains "run reports the pipeline lock" "pipeline lock" "$out"
LEDGER_LINE4d=$(tail -n1 "$LEDGER4d/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "ledger action=skipped on lock contention" '"action":"skipped"' "$LEDGER_LINE4d"
assert_eq "lock-contended run never invoked merge-on-green" "" "$(cat "$FAKE_MERGE_LOG")"
if [ -d "$HOME4d/.claude/graph-cadence/$CORPUS_SLUG4d" ]; then
    fail "lock-contended run created the worktree anyway" "$(ls "$HOME4d/.claude/graph-cadence/$CORPUS_SLUG4d" 2>/dev/null)"
else
    pass "lock-contended run never created/touched the worktree"
fi
rm -rf "$PRE_LOCK"

# (A STALE lock -- crashed prior run -- blocks every fire loudly until a
# human removes it. Covered by the "STALE lock blocks and is reported" case
# below.)

# --- codex-3: a `git clean -fdx` failure aborts the pipeline (hard failure,
# never a silent `|| true` that lets refresh/publish proceed on an unproven
# tree). Isolated to `clean` specifically: an untracked, permission-locked
# subdirectory blocks `clean -fdx` from removing it while leaving `checkout
# -B`/`reset --hard` (which never touch untracked files) unaffected --
# proving THIS step's own failure is what aborts the run, not some other
# unrelated breakage.
echo "TEST: a git clean -fdx failure on the dedicated worktree aborts the pipeline (never a silent skip)"
REPO4k="$TMP_ROOT/t4k-primary"; BARE4k="$TMP_ROOT/t4k-origin.git"
HOME4k="$TMP_ROOT/t4k-home"; LEDGER4k="$TMP_ROOT/t4k-ledger"
mkdir -p "$HOME4k" "$LEDGER4k"
seed_repo "$REPO4k" "$BARE4k" 20
: > "$FAKE_MERGE_LOG"
rc=0
out=$(HOME="$HOME4k" GRAPH_CADENCE_HIMMEL_ROOT="$REPO4k" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER4k" \
      run_gc --threshold 10 2>&1) || rc=$?
assert_eq "first run (establishes the dedicated worktree) succeeds" "0" "$rc"
CORPUS_SLUG4k=$(corpus_slug_of "$REPO4k")
WT4k="$HOME4k/.claude/graph-cadence/$CORPUS_SLUG4k"
mkdir -p "$WT4k/locked-untracked-dir"
touch "$WT4k/locked-untracked-dir/blocks-removal"
chmod 000 "$WT4k/locked-untracked-dir"
# CodeRabbit (PR #2209) + panel codex, four raises across three rounds
#. `chmod 000` is this case's ENTIRE mechanism, and it
# only denies a non-root user on a POSIX filesystem: root ignores the bits and
# Windows Git Bash does not enforce them on traversal or deletion. Where it
# does not bite, `clean -fdx` SUCCEEDS, the run exits 0, and the assertions
# below report a pipeline defect that does not exist -- a red test for an
# environment reason, which is the mirror of the green-but-meaningless tests
# this branch spent three rounds removing.
#
# Probe the FIXTURE, not the platform: ask whether this directory is actually
# unreadable to US right now. That covers root, Git Bash, an exotic
# filesystem, and anything else we have not thought of, without enumerating
# them -- and it cannot drift out of step with the mechanism the way an
# `id -u` / $OSTYPE check would.
if ls "$WT4k/locked-untracked-dir" >/dev/null 2>&1; then
    echo "  SKIP: clean -fdx failure case — chmod 000 does not deny this user/filesystem, so the fixture cannot be built"
    chmod 755 "$WT4k/locked-untracked-dir" 2>/dev/null || true
else
    rc=0
    out2=$(HOME="$HOME4k" GRAPH_CADENCE_HIMMEL_ROOT="$REPO4k" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER4k" \
           run_gc --threshold 10 2>&1) || rc=$?
    chmod 755 "$WT4k/locked-untracked-dir" 2>/dev/null || true
    if [ "$rc" != "0" ]; then pass "clean -fdx failure aborts the pipeline (non-zero rc, got $rc)"; else fail "clean -fdx failure run returned rc=0"; fi
    assert_contains "failure names git clean specifically" "clean -fdx failed" "$out2"
    LEDGER_LINE4k=$(tail -n1 "$LEDGER4k/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
    assert_contains "ledger action=failed on a clean -fdx failure" '"action":"failed"' "$LEDGER_LINE4k"
fi
rm -rf "$WT4k/locked-untracked-dir" 2>/dev/null || true

# --- codex-5: GRAPH_CADENCE_DOTENV_ROOT actually redirects (positive control)
echo "TEST: GRAPH_CADENCE_DOTENV_ROOT redirects the HANDOVER_DIR read for real (not just a no-op seam)"
REPO4e="$TMP_ROOT/t4e-primary"; BARE4e="$TMP_ROOT/t4e-origin.git"
HOME4e="$TMP_ROOT/t4e-home"
DOTENV4e="$TMP_ROOT/t4e-dotenv"; HANDOVER4e="$TMP_ROOT/t4e-handover"
mkdir -p "$HOME4e" "$DOTENV4e" "$HANDOVER4e"
printf 'HANDOVER_DIR=%s\n' "$HANDOVER4e" > "$DOTENV4e/.env"
seed_repo "$REPO4e" "$BARE4e" 3
rc=0
out=$(env -i \
        HOME="$HOME4e" \
        PATH="$FAKE_BIN:/usr/local/bin:/usr/bin:/bin" \
        GRAPH_CADENCE_HIMMEL_ROOT="$REPO4e" \
        GRAPH_CADENCE_DOTENV_ROOT="$DOTENV4e" \
        bash "$CADENCE" --threshold 10 2>&1) || rc=$?
assert_eq "dotenv-supplied HANDOVER_DIR is honoured, no refusal" "0" "$rc"
assert_not_contains "no HANDOVER_DIR-unset refusal when the seam supplies one" "HANDOVER_DIR is unset" "$out"
ledger4e=$(tail -n1 "$HANDOVER4e/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "the ledger lands under the .env-supplied HANDOVER_DIR" '"action":"skipped"' "$ledger4e"

# --- codex-6: a failed ledger.jsonl append is a hard failure (exit 4) ------
echo "TEST: a failed append to ledger.jsonl is surfaced as exit 4, never masked by a successful flow-run write"
REPO4f="$TMP_ROOT/t4f-primary"; BARE4f="$TMP_ROOT/t4f-origin.git"
HOME4f="$TMP_ROOT/t4f-home"; LEDGER4f="$TMP_ROOT/t4f-ledger"
FLOW_LEDGER4f="$TMP_ROOT/t4f-flow-runs.jsonl"
mkdir -p "$HOME4f" "$LEDGER4f/.graph-cadence"
# ledger.jsonl is a DIRECTORY, not a file -- the `>>` append inside
# _write_ledger will fail with "Is a directory".
mkdir "$LEDGER4f/.graph-cadence/ledger.jsonl"
seed_repo "$REPO4f" "$BARE4f" 3
rc=0
out=$(HOME="$HOME4f" GRAPH_CADENCE_HIMMEL_ROOT="$REPO4f" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER4f" \
      HIMMEL_FLOW_RUNS_LEDGER="$FLOW_LEDGER4f" \
      run_gc --threshold 10 2>&1) || rc=$?
assert_eq "failed ledger append exits 4" "4" "$rc"
assert_contains "failure names the ledger append" "UNRECORDED" "$out"
flow4f=$(cat "$FLOW_LEDGER4f" 2>/dev/null || echo MISSING)
assert_contains "the flow-run end row's own outcome is ALSO error (not masked)" '"outcome":"error"' "$flow4f"

# =============================================================================
# the pipeline lock is single-winner -- mkdir is the whole
# protocol (scripts/luna/qmd-cadence.sh precedent). A PATH-stub `git` counts
# every `reset --hard` (the first destructive step) -- a stub, never a code
# seam, so the SAME fixture drives the pre-fix code as its RED control. The
# fake graphify holds each run that gets past the sync (FAKE_GRAPHIFY_HOLD_DIR),
# so a holder is provably LIVE while its rival decides.
# =============================================================================
LOCKBIN="$TMP_ROOT/lockbin"
mkdir -p "$LOCKBIN"
REAL_GIT=$(command -v git)
cat > "$LOCKBIN/git" <<EOF
#!/usr/bin/env bash
case " \$* " in *" reset --hard "*) [ -n "\${LOCKTEST_RESET_LOG:-}" ] && echo "reset \$PPID" >> "\$LOCKTEST_RESET_LOG" ;; esac
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$LOCKBIN/git"

# wait_for <path-glob> <max-centiseconds> -- bounded poll; rc 1 on timeout.
wait_for() {
    local i=0
    # shellcheck disable=SC2086  # the glob is the point
    until ls $1 >/dev/null 2>&1; do
        [ "$i" -lt "$2" ] || return 1
        sleep 0.01; i=$((i + 1))
    done
}
# lock_fixture <n> -- seed a repo, establish its dedicated worktree with one
# clean run, and export REPO_L/HOME_L/LOCK_L/HOLD_L/RESETS_L for case <n>.
lock_fixture() {
    REPO_L="$TMP_ROOT/tl$1-primary"; HOME_L="$TMP_ROOT/tl$1-home"
    HOLD_L="$TMP_ROOT/tl$1-hold"; RESETS_L="$TMP_ROOT/tl$1-resets.log"
    mkdir -p "$HOME_L" "$HOLD_L" "$TMP_ROOT/tl$1-ledger-a" "$TMP_ROOT/tl$1-ledger-b"
    seed_repo "$REPO_L" "$TMP_ROOT/tl$1-origin.git" 20
    HOME="$HOME_L" GRAPH_CADENCE_HIMMEL_ROOT="$REPO_L" GRAPH_CADENCE_LEDGER_ROOT="$TMP_ROOT/tl$1-ledger-a" \
        run_gc --threshold 10 >/dev/null 2>&1 || true
    LOCK_L="$HOME_L/.claude/graph-cadence/$(corpus_slug_of "$REPO_L").lock"
    : > "$RESETS_L"
}
# lock_run <n> <a|b> -- one backgrounded run of case <n>; pid in LOCK_PID.
lock_run() {
    HOME="$HOME_L" GRAPH_CADENCE_HIMMEL_ROOT="$REPO_L" GRAPH_CADENCE_LEDGER_ROOT="$TMP_ROOT/tl$1-ledger-$2" \
        PATH="$LOCKBIN:$PATH" LOCKTEST_RESET_LOG="$RESETS_L" FAKE_GRAPHIFY_HOLD_DIR="$HOLD_L" \
        run_gc --threshold 10 > "$TMP_ROOT/tl$1-$2.out" 2>&1 &
    LOCK_PID=$!
}
# lock_fire <n> <ledger-suffix> -- one foreground run; sets rc and out.
lock_fire() {
    rc=0
    out=$(HOME="$HOME_L" GRAPH_CADENCE_HIMMEL_ROOT="$REPO_L" GRAPH_CADENCE_LEDGER_ROOT="$TMP_ROOT/tl$1-ledger-$2" \
          PATH="$LOCKBIN:$PATH" LOCKTEST_RESET_LOG="$RESETS_L" run_gc --threshold 10 2>&1) || rc=$?
}
# wait_exit_or_resets <pid> <n-resets> <max-centiseconds> -- until the run
# exits (it lost) or the reset count reaches n (it got in).
wait_exit_or_resets() {
    local i=0
    while kill -0 "$1" 2>/dev/null && [ "$(wc -l < "$RESETS_L")" -lt "$2" ]; do
        [ "$i" -lt "$3" ] || return 1
        sleep 0.01; i=$((i + 1))
    done
}
# A pid that provably belonged to a process that has exited.
true & DEAD_PID=$!
wait "$DEAD_PID" 2>/dev/null || true
LOCK_HOST=$(uname -n)

echo "TEST (HIMMEL-2654): two CONCURRENT runs -- a live (and old-looking) holder is never evicted"
lock_fixture 2
lock_run 2 b; PID_B=$LOCK_PID
wait_for "$HOLD_L/entered.*" 3000 || fail "holder never entered the pipeline"
# Make the live holder's lock look long-running: its acquired stamp is old, but
# its heartbeat stays fresh (a stale heartbeat now reads as pid reuse).
echo "$(( $(date -u +%s) - 7200 ))" > "$LOCK_L/acquired"
lock_run 2 a; PID_A=$LOCK_PID
wait_exit_or_resets "$PID_A" 2 3000 || true
: > "$HOLD_L/release"
rc_a=0; wait "$PID_A" 2>/dev/null || rc_a=$?
wait "$PID_B" 2>/dev/null || true
assert_eq "exactly ONE run reached reset --hard (the destructive step)" "1" "$(wc -l < "$RESETS_L" | tr -d ' ')"
assert_eq "the contender exits 0 (a live holder is a benign skip)" "0" "$rc_a"
ledger_a=$(tail -n1 "$TMP_ROOT/tl2-ledger-a/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "the contender skipped" '"action":"skipped"' "$ledger_a"
assert_contains "the skip names the live holder" "is alive" "$(cat "$TMP_ROOT/tl2-a.out")"
if [ -d "$LOCK_L" ]; then fail "holder left its lock behind" "$(ls "$LOCK_L")"; else pass "holder released its lock on exit"; fi

echo "TEST (HIMMEL-2654): a STALE lock blocks and is reported loudly, never taken over"
lock_fixture 1
mkdir "$LOCK_L"
echo "crashed-holder" > "$LOCK_L/owner"
echo "$DEAD_PID" > "$LOCK_L/pid"
echo "$LOCK_HOST" > "$LOCK_L/host"
echo "$(( $(date -u +%s) - 7200 ))" > "$LOCK_L/acquired"
echo "$(( $(date -u +%s) - 7200 ))" > "$LOCK_L/heartbeat"
for _fire in a b; do
    lock_fire 1 "$_fire"
    assert_eq "fire $_fire: refuses non-zero (rc 3)" "3" "$rc"
    assert_contains "fire $_fire: names the dead holder" "stale: holder pid $DEAD_PID dead" "$out"
    assert_contains "fire $_fire: names the lock path" "$LOCK_L" "$out"
    assert_contains "fire $_fire: names the lock's age" "acquired 720" "$out"
    ledger=$(tail -n1 "$TMP_ROOT/tl1-ledger-$_fire/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
    assert_contains "fire $_fire: ledger records action=failed" '"action":"failed"' "$ledger"
    assert_contains "fire $_fire: ledger names the stale holder" "stale: holder pid $DEAD_PID dead" "$ledger"
done
assert_eq "nothing destructive ran while the stale lock stood" "0" "$(wc -l < "$RESETS_L" | tr -d ' ')"
assert_eq "the stale lock is left untouched for the operator" "crashed-holder" "$(cat "$LOCK_L/owner" 2>/dev/null)"
# The operator removes it by hand; the next fire runs normally.
rm -rf "$LOCK_L"
lock_fire 1 c
assert_eq "after a human removes the lock, the next fire completes" "0" "$rc"
assert_eq "...and reaches reset --hard exactly once" "1" "$(wc -l < "$RESETS_L" | tr -d ' ')"

# a crashed holder whose pid an unrelated process reuses must not
# read as live -- kill -0 alone cannot tell them apart, the heartbeat can.
# $$ is a genuinely live process on this host that is NOT a holder.
echo "TEST (HIMMEL-3237): a live pid with a STALE heartbeat (pid reuse) is refused loudly, never skipped"
lock_fixture 6
mkdir "$LOCK_L"
echo "crashed-holder-pid-reused" > "$LOCK_L/owner"
echo "$$" > "$LOCK_L/pid"
echo "$LOCK_HOST" > "$LOCK_L/host"
echo "$(( $(date -u +%s) - 7200 ))" > "$LOCK_L/acquired"
echo "$(( $(date -u +%s) - 700 ))" > "$LOCK_L/heartbeat"
lock_fire 6 a
assert_eq "pid-reuse lock: refuses non-zero (rc 3)" "3" "$rc"
assert_contains "pid-reuse lock: the verdict is stale and names the reused pid" "stale: holder pid $$" "$out"
assert_contains "pid-reuse lock: the verdict says the heartbeat is not fresh" "alive but its heartbeat is not fresh" "$out"
ledger=$(tail -n1 "$TMP_ROOT/tl6-ledger-a/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "pid-reuse lock: ledger records action=failed" '"action":"failed"' "$ledger"
assert_contains "pid-reuse lock: ledger names the stale holder" "stale: holder pid $$" "$ledger"
assert_eq "pid-reuse lock: nothing destructive ran" "0" "$(wc -l < "$RESETS_L" | tr -d ' ')"
assert_eq "pid-reuse lock: left untouched for the operator" "crashed-holder-pid-reused" "$(cat "$LOCK_L/owner" 2>/dev/null)"
rm -rf "$LOCK_L"

echo "TEST (HIMMEL-2654): a stamp-less lock (holder died between mkdir and its pid write) is reported, never taken over"
lock_fixture 5
mkdir "$LOCK_L"
touch -t 202001010000 "$LOCK_L"
lock_fire 5 a
assert_eq "stamp-less lock: refuses non-zero (rc 3)" "3" "$rc"
assert_contains "stamp-less lock: reported stale with an unknown holder" "stale: holder pid unknown dead" "$out"
assert_eq "stamp-less lock: nothing destructive ran" "0" "$(wc -l < "$RESETS_L" | tr -d ' ')"
if [ -d "$LOCK_L" ] && [ -z "$(ls -A "$LOCK_L")" ]; then pass "stamp-less lock: left untouched"; else fail "stamp-less lock: was modified or removed" "$(ls -A "$LOCK_L" 2>&1)"; fi
rm -rf "$LOCK_L"

echo "TEST (HIMMEL-2654): a fresh HEARTBEAT keeps another host's lock (pid not checkable here) a benign skip"
lock_fixture 3
mkdir "$LOCK_L"
echo "holder-on-another-host" > "$LOCK_L/owner"
echo "1" > "$LOCK_L/pid"
echo "some-other-host" > "$LOCK_L/host"
echo "$(( $(date -u +%s) - 7200 ))" > "$LOCK_L/acquired"
date -u +%s > "$LOCK_L/heartbeat"
lock_fire 3 a
assert_eq "heartbeat-live lock: contender exits 0" "0" "$rc"
assert_eq "heartbeat-live lock: nothing destructive ran" "0" "$(wc -l < "$RESETS_L" | tr -d ' ')"
assert_contains "heartbeat-live lock: the skip names the heartbeat" "last heartbeat" "$out"
assert_eq "heartbeat-live lock: the holder's lock is untouched" "holder-on-another-host" "$(cat "$LOCK_L/owner" 2>/dev/null)"
rm -rf "$LOCK_L"

echo "TEST (HIMMEL-2654): the holder's heartbeat ADVANCES, and its EXIT trap removes only its OWN lock"
lock_fixture 4
HOME="$HOME_L" GRAPH_CADENCE_HIMMEL_ROOT="$REPO_L" GRAPH_CADENCE_LEDGER_ROOT="$TMP_ROOT/tl4-ledger-b" \
    GRAPH_CADENCE_LOCK_HEARTBEAT_SECONDS=1 FAKE_GRAPHIFY_HOLD_DIR="$HOLD_L" \
    run_gc --threshold 10 > "$TMP_ROOT/tl4-b.out" 2>&1 &
PID_B=$!
wait_for "$HOLD_L/entered.*" 3000 || fail "holder never entered the pipeline"
echo "0" > "$LOCK_L/heartbeat"
_i=0
while [ "$(cat "$LOCK_L/heartbeat" 2>/dev/null)" = "0" ] && [ "$_i" -lt 500 ]; do sleep 0.01; _i=$((_i + 1)); done
_hb=$(cat "$LOCK_L/heartbeat" 2>/dev/null || echo 0)
if [ "$(( $(date -u +%s) - _hb ))" -lt 10 ]; then pass "heartbeat was re-stamped by the live holder"; else fail "heartbeat never advanced" "heartbeat=$_hb"; fi
_lpid=$(cat "$LOCK_L/pid" 2>/dev/null || echo none)
if kill -0 "$_lpid" 2>/dev/null; then pass "lock records a LIVE holder pid"; else fail "lock pid is not a live process" "pid=$_lpid"; fi
: > "$HOLD_L/release"
rc=0; wait "$PID_B" || rc=$?
assert_eq "heartbeating holder completes normally" "0" "$rc"
if [ -d "$LOCK_L" ]; then fail "holder left its lock behind" "$(ls "$LOCK_L")"; else pass "holder released its lock on exit"; fi
# Same holder shape, but its lock is replaced mid-run (removed by hand and
# re-created by another run): its exit must leave the other instance alone.
rm -rf "$HOLD_L"; mkdir -p "$HOLD_L"
HOME="$HOME_L" GRAPH_CADENCE_HIMMEL_ROOT="$REPO_L" GRAPH_CADENCE_LEDGER_ROOT="$TMP_ROOT/tl4-ledger-b" \
    FAKE_GRAPHIFY_HOLD_DIR="$HOLD_L" run_gc --threshold 10 > "$TMP_ROOT/tl4-c.out" 2>&1 &
PID_C=$!
wait_for "$HOLD_L/entered.*" 3000 || fail "second holder never entered the pipeline"
echo "another-instance" > "$LOCK_L/owner"
: > "$HOLD_L/release"
wait "$PID_C" 2>/dev/null || true
assert_eq "a lock this run did not create survives its exit" "another-instance" "$(cat "$LOCK_L/owner" 2>/dev/null)"
rm -rf "$LOCK_L"

# =============================================================================
# Test 9: the semantic step is OFF by default and runs only with
# --semantic, after the structural refresh, on the dedicated worktree with the
# local ollama backend. A failure alerts through cadence-alert.sh
# and fails the run; a success clears the worker's alert. Under --semantic the
# worktree's graphify-out survives the per-run clean, so the semantic manifest
# (the change gate) persists between fires.
# =============================================================================
echo "TEST: semantic step absent by default, present with --semantic, alerts on failure"
FAKE_SEM="$TMP_ROOT/semantic-update-fake.sh"
cat > "$FAKE_SEM" <<'FAKESEM'
#!/usr/bin/env bash
root=""; prev=""
for a in "$@"; do [ "$prev" = "--corpus-root" ] && root="$a"; prev="$a"; done
manifest=absent; [ -f "$root/graphify-out/semantic-manifest.json" ] && manifest=present
echo "args: $* manifest=$manifest" >> "$FAKE_SEM_LOG"
echo "key=${ANTHROPIC_API_KEY:-unset} auth=${ANTHROPIC_AUTH_TOKEN:-unset} orgc=${ANTHROPIC_ORG_C_KEY:-unset}" >> "$FAKE_SEM_LOG.env"
mkdir -p "$root/graphify-out" && echo '{}' > "$root/graphify-out/semantic-manifest.json"
[ -z "${FAKE_SEM_RUNS:-}" ] || echo "$FAKE_SEM_RUNS" >> "$root/graphify-out/semantic-runs.jsonl"
[ -z "${FAKE_SEM_OUT:-}" ] || echo "$FAKE_SEM_OUT"
rf=""; prev=""
for a in "$@"; do [ "$prev" = "--result-file" ] && rf="$a"; prev="$a"; done
[ -z "$rf" ] || [ -z "${FAKE_SEM_WORD:-}" ] || echo "$FAKE_SEM_WORD" > "$rf"
exit "${FAKE_SEM_RC:-0}"
FAKESEM
chmod +x "$FAKE_SEM"
FAKE_SEM_LOG="$TMP_ROOT/semantic.log"
FAKE_SEND="$TMP_ROOT/alert-send-fake.sh"
cat > "$FAKE_SEND" <<'FAKESEND'
#!/usr/bin/env bash
echo "sent: $*" >> "$FAKE_SEND_LOG"
FAKESEND
chmod +x "$FAKE_SEND"
FAKE_SEND_LOG="$TMP_ROOT/alert-send.log"
# The launching shell's backend and lane settings must not reach the semantic rows.
unset GRAPH_CADENCE_SEMANTIC_BACKEND HIMMEL_API_LANE HIMMEL_API_ACCOUNT
run_sem() { # <tag> [run_gc args...] -- one fixture per tag, seams pinned
    local tag="$1"; shift
    FAKE_SEM_LOG="$FAKE_SEM_LOG" FAKE_SEND_LOG="$FAKE_SEND_LOG" \
    GRAPH_CADENCE_SEMANTIC_UPDATE="$FAKE_SEM" \
    GRAPH_CADENCE_CHANNEL_PUBLISH="$FAKE_CH" FAKE_CH_LOG="$TMP_ROOT/t9-$tag-channel.log" \
    GRAPH_CADENCE_SEMANTIC_BACKEND="${GRAPH_CADENCE_SEMANTIC_BACKEND-}" \
    HIMMEL_API_LANE="${HIMMEL_API_LANE-on}" HIMMEL_API_ACCOUNT="${HIMMEL_API_ACCOUNT-A}" \
    CADENCE_ALERT_FILE="$TMP_ROOT/t9-$tag-alerts.log" CADENCE_ALERT_DEDUPE_DIR="$TMP_ROOT/t9-$tag-dedupe" \
    CADENCE_ALERT_SEND_CMD="$FAKE_SEND" \
    HOME="$TMP_ROOT/t9-$tag-home" GRAPH_CADENCE_HIMMEL_ROOT="$TMP_ROOT/t9-$tag-primary" \
    GRAPH_CADENCE_LEDGER_ROOT="$TMP_ROOT/t9-$tag-ledger" FAKE_MERGE_RC=0 \
        run_gc --threshold 10 "$@" 2>&1
}
for tag in off on bad; do
    mkdir -p "$TMP_ROOT/t9-$tag-home" "$TMP_ROOT/t9-$tag-ledger"
    seed_repo "$TMP_ROOT/t9-$tag-primary" "$TMP_ROOT/t9-$tag-origin.git" 20
done
# (a) default: no semantic call at all.
: > "$FAKE_SEM_LOG"; rc=0
out=$(run_sem off) || rc=$?
assert_eq "semantic default-off rc=0" "0" "$rc"
assert_eq "semantic step absent by default (no semantic-update call)" "" "$(cat "$FAKE_SEM_LOG")"
# (b) --semantic: called once with the local backend on the dedicated worktree.
: > "$FAKE_SEM_LOG"; SLUG9=$(corpus_slug_of "$TMP_ROOT/t9-on-primary")
mkdir -p "$TMP_ROOT/t9-on-dedupe"; : > "$TMP_ROOT/t9-on-dedupe/graph-semantic-$SLUG9.stale"
rc=0; out=$(run_sem on --semantic) || rc=$?
assert_eq "semantic opt-in rc=0" "0" "$rc"
sem_log=$(cat "$FAKE_SEM_LOG")
assert_contains "semantic step runs with --semantic on the subscription by default" "--backend claude-cli" "$sem_log"
assert_not_contains "semantic step defaults to claude-cli, never the API" "--backend claude-api" "$sem_log"
assert_not_contains "semantic step defaults to the API, not ollama" "--backend ollama" "$sem_log"
assert_contains "semantic step targets the dedicated worktree as himmel-code" "--corpus-root $TMP_ROOT/t9-on-home/.claude/graph-cadence/$SLUG9 --corpus-class himmel-code" "$sem_log"
if [ -e "$TMP_ROOT/t9-on-dedupe/graph-semantic-$SLUG9.stale" ]; then
    fail "a successful semantic step clears its cadence alert"
else
    pass "a successful semantic step clears its cadence alert"
fi
# (c) second --semantic fire on the same worktree: the manifest survived the clean.
: > "$FAKE_SEM_LOG"; rc=0; out=$(run_sem on --semantic) || rc=$?
assert_contains "semantic manifest survives the per-run clean under --semantic" "manifest=present" "$(cat "$FAKE_SEM_LOG")"
# (c1) the subscription backend must not inherit an exported API key (claude -p would bill it outside the API lane's accounting);
# claude-api keeps its caller env, since semantic-update.sh refuses a caller key itself.
: > "$FAKE_SEM_LOG"; rm -f "$FAKE_SEM_LOG.env"; rc=0
out=$(ANTHROPIC_API_KEY=dummy-not-a-key ANTHROPIC_AUTH_TOKEN=dummy-not-a-token ANTHROPIC_ORG_C_KEY=dummy-not-a-key run_sem on --semantic) || rc=$?
assert_eq "claude-cli semantic step with an exported API key rc=0" "0" "$rc"
assert_eq "the claude-cli semantic step sees no ANTHROPIC_API_KEY, ANTHROPIC_AUTH_TOKEN or ANTHROPIC_ORG_C_KEY" "key=unset auth=unset orgc=unset" "$(cat "$FAKE_SEM_LOG.env")"
: > "$FAKE_SEM_LOG"; rm -f "$FAKE_SEM_LOG.env"; rc=0
out=$(GRAPH_CADENCE_SEMANTIC_BACKEND=claude-api ANTHROPIC_API_KEY=dummy-not-a-key run_sem on --semantic) || rc=$?
assert_contains "the claude-api semantic step keeps its caller env (its own refusal handles a key)" "key=dummy-not-a-key" "$(cat "$FAKE_SEM_LOG.env")"
# (c2) a batch the semantic step submitted lands in the ledger row: id, state, request count, cost.
tag="batch"; mkdir -p "$TMP_ROOT/t9-$tag-home" "$TMP_ROOT/t9-$tag-ledger"
seed_repo "$TMP_ROOT/t9-$tag-primary" "$TMP_ROOT/t9-$tag-origin.git" 20
rc=0; out=$(FAKE_SEM_OUT="semantic-update: BATCH id=msgbatch_01Abc state=merged requests=14 cost_usd=0.412300" run_sem "$tag" --semantic) || rc=$?
assert_eq "a merged batch keeps the run rc=0" "0" "$rc"
batch_row=$(tail -n1 "$TMP_ROOT/t9-$tag-ledger/.graph-cadence/ledger.jsonl" 2>/dev/null)
assert_contains "ledger row carries the batch id" '"batch_id":"msgbatch_01Abc"' "$batch_row"
assert_contains "ledger row carries the batch state" '"batch_state":"merged"' "$batch_row"
assert_contains "ledger row carries the request count" '"batch_requests":14' "$batch_row"
assert_contains "ledger row carries the batch cost" '"batch_cost_usd":0.412300' "$batch_row"
# (c3) a submitted batch has no cost yet ("-"): the cost is null, the id is still recorded.
tag=batchpend; mkdir -p "$TMP_ROOT/t9-$tag-home" "$TMP_ROOT/t9-$tag-ledger"
seed_repo "$TMP_ROOT/t9-$tag-primary" "$TMP_ROOT/t9-$tag-origin.git" 20
rc=0; out=$(FAKE_SEM_OUT="semantic-update: BATCH id=msgbatch_01Abc state=submitted requests=14 cost_usd=-" run_sem "$tag" --semantic) || rc=$?
batch_row=$(tail -n1 "$TMP_ROOT/t9-$tag-ledger/.graph-cadence/ledger.jsonl" 2>/dev/null)
assert_eq "a submitted batch keeps the run rc=0" "0" "$rc"
assert_contains "a submitted batch is ledgered with its id and state" '"batch_id":"msgbatch_01Abc","batch_state":"submitted","batch_requests":14,"batch_cost_usd":null' "$batch_row"
# (c5) the default sender finds bun under cron's minimal PATH: a runner whose PATH lacks ~/.bun/bin must still deliver.
H5="$TMP_ROOT/t9-bunpath-home"; mkdir -p "$H5/.bun/bin" "$H5/.claude/channels/telegram"
printf '{"allowFrom":["4242"]}\n' > "$H5/.claude/channels/telegram/access.json"
cat > "$H5/.bun/bin/bun" <<'STUBBUN'
#!/bin/sh
echo "$*" >> "$HOME/bun-called"
STUBBUN
chmod 755 "$H5/.bun/bin/bun"
# jq is the sender's own dependency: expose it through a fixture dir so the initial PATH still lacks ~/.bun/bin wherever jq lives.
mkdir -p "$H5/fixbin"; ln -sf "$(command -v jq)" "$H5/fixbin/jq"
# "$BASH", not /usr/bin/bash: macOS keeps its bash at /bin/bash.
env -i HOME="$H5" PATH="$H5/fixbin:/usr/bin:/bin" "$BASH" "$SCRIPT_DIR/../luna/cadence-alert.sh" fail graph-bunpath "the semantic update failed" "/dev/null" >/dev/null 2>&1
assert_contains "the default alert sender reaches bun from ~/.bun/bin under a minimal PATH" "reply --kind cadence:graph-bunpath 4242" "$(cat "$H5/bun-called" 2>/dev/null)"
if [ -e "$H5/.himmel/state/cadence-alert-send-failed" ]; then fail "a delivered alert leaves no send-failed marker"; else pass "a delivered alert leaves no send-failed marker"; fi
# (c6) an unset HOME must not stop the alert from logging: the bun lookup is skipped, not fatal.
H6="$TMP_ROOT/t9-nohome"; mkdir -p "$H6"
env -i PATH=/usr/bin:/bin CADENCE_ALERT_FILE="$H6/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$H6/sent" CADENCE_ALERT_SEND_FAILED_MARK="$H6/send-failed" CADENCE_ALERT_SEND_CMD=/bin/true "$BASH" "$SCRIPT_DIR/../luna/cadence-alert.sh" fail graph-nohome "the semantic update failed" "/dev/null" >/dev/null 2>&1 || true
assert_contains "an alert with HOME unset is still logged" "graph-nohome" "$(cat "$H6/alerts.log" 2>/dev/null)"
# (c4) a run with no batch line carries null batch fields.
assert_contains "a run without a batch ledgers null batch fields" '"batch_id":null,"batch_state":null,"batch_requests":null,"batch_cost_usd":null' "$(tail -n1 "$TMP_ROOT/t9-on-ledger/.graph-cadence/ledger.jsonl" 2>/dev/null)"
# (d) a failing semantic step: alert + failed run.
: > "$FAKE_SEM_LOG"; : > "$FAKE_SEND_LOG"; rc=0
out=$(FAKE_SEM_RC=2 run_sem bad --semantic) || rc=$?
assert_eq "failing semantic step rc=3" "3" "$rc"
assert_contains "failing semantic step ledgers action=failed" '"action":"failed"' "$(tail -n1 "$TMP_ROOT/t9-bad-ledger/.graph-cadence/ledger.jsonl" 2>/dev/null)"
assert_contains "failing semantic step appends a cadence alert" "graph-semantic-$(corpus_slug_of "$TMP_ROOT/t9-bad-primary")" "$(cat "$TMP_ROOT/t9-bad-alerts.log" 2>/dev/null)"
assert_contains "failing semantic step sends the alert" "sent: graph-semantic-" "$(cat "$FAKE_SEND_LOG")"
# (d2) the spend-cap refusal renders the plain shape and names the file the run wrote.
# Fixture lines are copied from the 2026-10-23 graphmap-publish-himmel.log (rc 5, chunk 15/15 refused).
tag=cap; mkdir -p "$TMP_ROOT/t9-$tag-home" "$TMP_ROOT/t9-$tag-ledger"
seed_repo "$TMP_ROOT/t9-$tag-primary" "$TMP_ROOT/t9-$tag-origin.git" 20
: > "$FAKE_SEND_LOG"; rc=0; CAP_RUNLOG="$TMP_ROOT/t9-$tag-run.log"
FAKE_SEM_RC=5 FAKE_SEM_OUT='[graphify extract] chunk 14/15 done
[graphify] chunk 15/15 failed: claude -p exited 3: claude-api shim: run spend cap reached (spent 5.054728 of 5.00 USD); call refused
semantic-update: FAILED: 1/15 semantic chunks failed -- the good chunks merged, the failed files stay unstamped; do not rerun until the cause is fixed' \
    run_sem "$tag" --semantic > "$CAP_RUNLOG" 2>&1 || rc=$?
assert_eq "spend-cap semantic failure rc=3" "3" "$rc"
cap_msg="$(cat "$FAKE_SEND_LOG")"
cap_slug="graph-semantic-$(corpus_slug_of "$TMP_ROOT/t9-$tag-primary")"
assert_contains "spend-cap alert states the plain result" "sent: $cap_slug: 1 of 15 chunks stopped by the run spend cap; next run retries. Cause: " "$cap_msg"
assert_contains "spend-cap alert states the spend" "spent 5.05 of 5.00 USD" "$cap_msg"
assert_contains "spend-cap alert states the next step" ". Do: nothing" "$cap_msg"
assert_contains "spend-cap alert names the log the run wrote" ". Log: $CAP_RUNLOG" "$cap_msg"
assert_not_contains "spend-cap alert drops the internal code" "semantic-update-rc" "$cap_msg"
# a failure that is not a spend cap still renders the shape, with no invented cause.
: > "$FAKE_SEND_LOG"; tag=nocap; mkdir -p "$TMP_ROOT/t9-$tag-home" "$TMP_ROOT/t9-$tag-ledger"
seed_repo "$TMP_ROOT/t9-$tag-primary" "$TMP_ROOT/t9-$tag-origin.git" 20; rc=0
FAKE_SEM_RC=2 run_sem "$tag" --semantic > "$TMP_ROOT/t9-$tag-run.log" 2>&1 || rc=$?
assert_contains "other semantic failure keeps Cause: unknown, see log" "Cause: unknown, see log. Do: " "$(cat "$FAKE_SEND_LOG")"
# a spend cap beside an unrelated chunk failure must not read as "nothing to do".
: > "$FAKE_SEND_LOG"; tag=mix; mkdir -p "$TMP_ROOT/t9-$tag-home" "$TMP_ROOT/t9-$tag-ledger"
seed_repo "$TMP_ROOT/t9-$tag-primary" "$TMP_ROOT/t9-$tag-origin.git" 20; rc=0
FAKE_SEM_RC=5 FAKE_SEM_OUT='[graphify] chunk 3/15 failed: claude -p exited 1: parse error in reply
[graphify] chunk 15/15 failed: claude -p exited 3: claude-api shim: run spend cap reached (spent 5.054728 of 5.00 USD); call refused' \
    run_sem "$tag" --semantic > "$TMP_ROOT/t9-$tag-run.log" 2>&1 || rc=$?
mix_msg="$(cat "$FAKE_SEND_LOG")"
assert_contains "mixed failure counts every failed chunk" "2 of 15 chunks failed, 1 stopped by the run spend cap" "$mix_msg"
assert_not_contains "mixed failure does not say nothing to do" ". Do: nothing" "$mix_msg"
# (e) rc 3 (bank at/over threshold) and rc 4 (promote lock
# held) are benign skips -- the next fire retries -- so the run stays green and
# raises no alert; a real failure (rc 2, above) still alerts.
for brc in 3 4; do
    tag="skip$brc"; mkdir -p "$TMP_ROOT/t9-$tag-home" "$TMP_ROOT/t9-$tag-ledger"
    seed_repo "$TMP_ROOT/t9-$tag-primary" "$TMP_ROOT/t9-$tag-origin.git" 20
    : > "$FAKE_SEM_LOG"; : > "$FAKE_SEND_LOG"; rc=0
    out=$(FAKE_SEM_RC=$brc run_sem "$tag" --semantic) || rc=$?
    assert_eq "benign semantic rc=$brc keeps the run rc=0" "0" "$rc"
    assert_eq "benign semantic rc=$brc sends no alert" "" "$(cat "$FAKE_SEND_LOG")"
    assert_eq "benign semantic rc=$brc appends no alert line" "" "$(cat "$TMP_ROOT/t9-$tag-alerts.log" 2>/dev/null)"
    assert_contains "benign semantic rc=$brc is reported as a skip" "semantic step skipped (rc=$brc" "$out"
done
# (e2) a file backed off by the merge alerts once, on its own worker, and the run stays green.
tag=backoff; mkdir -p "$TMP_ROOT/t9-$tag-home" "$TMP_ROOT/t9-$tag-ledger"
seed_repo "$TMP_ROOT/t9-$tag-primary" "$TMP_ROOT/t9-$tag-origin.git" 20
: > "$FAKE_SEND_LOG"
for _ in 1 2; do
    rc=0; out=$(FAKE_SEM_OUT="semantic-merge: BACKED OFF a.md after 3 attempts (r)" run_sem "$tag" --semantic) || rc=$?
    assert_eq "a backed-off file keeps the run rc=0" "0" "$rc"
done
assert_contains "a backed-off file appends a back-off alert" "graph-semantic-$(corpus_slug_of "$TMP_ROOT/t9-$tag-primary")-backoff a file was skipped after repeated semantic failures" "$(cat "$TMP_ROOT/t9-$tag-alerts.log" 2>/dev/null)"
assert_eq "a backed-off file sends one alert across two runs" "1" "$(grep -c backoff "$FAKE_SEND_LOG")"
# A run with no new back-off re-arms the alert: the next back-off alerts again.
rc=0; out=$(run_sem "$tag" --semantic) || rc=$?
rc=0; out=$(FAKE_SEM_OUT="semantic-merge: BACKED OFF b.md after 3 attempts (r)" run_sem "$tag" --semantic) || rc=$?
assert_eq "a later back-off after a clean run alerts again" "2" "$(grep -c backoff "$FAKE_SEND_LOG")"
# (e3) a back-off printed before a later non-zero exit still alerts on its own worker.
tag=backoffrc; mkdir -p "$TMP_ROOT/t9-$tag-home" "$TMP_ROOT/t9-$tag-ledger"
seed_repo "$TMP_ROOT/t9-$tag-primary" "$TMP_ROOT/t9-$tag-origin.git" 20
: > "$FAKE_SEND_LOG"; rc=0
out=$(FAKE_SEM_RC=5 FAKE_SEM_OUT="semantic-merge: BACKED OFF a.md after 3 attempts (r)" run_sem "$tag" --semantic) || rc=$?
assert_contains "a back-off before a non-zero semantic exit still appends the back-off alert" "graph-semantic-$(corpus_slug_of "$TMP_ROOT/t9-$tag-primary")-backoff a file was skipped after repeated semantic failures" "$(cat "$TMP_ROOT/t9-$tag-alerts.log" 2>/dev/null)"
OC_OUT='semantic-update: over-cap: the estimate for docs/big.md alone is over the run cap of 15.00 USD; list it in .graphify-corpus-ignore or raise --max-run-usd -- nothing submitted'
tag=overcap; mkdir -p "$TMP_ROOT/t9-$tag-home" "$TMP_ROOT/t9-$tag-ledger"
seed_repo "$TMP_ROOT/t9-$tag-primary" "$TMP_ROOT/t9-$tag-origin.git" 20
oc_slug="graph-semantic-$(corpus_slug_of "$TMP_ROOT/t9-$tag-primary")-over-cap"
oc_fire() {
    GRAPH_CADENCE_SEMANTIC_BACKEND=claude-api ANTHROPIC_API_KEY=dummy-not-a-key FAKE_SEM_RC=3 FAKE_SEM_WORD="${2:-over-cap}" \
        FAKE_SEM_OUT="$OC_OUT" run_sem "$1" --semantic
}
: > "$FAKE_SEND_LOG"; rc=0
out=$(oc_fire "$tag") || rc=$?
assert_eq "one over-cap fire keeps the run rc=0" "0" "$rc"
assert_eq "one over-cap fire raises no alert" "" "$(cat "$FAKE_SEND_LOG")"
assert_contains "one over-cap fire is still reported as a skip" "semantic step skipped (rc=3" "$out"
out=$(oc_fire "$tag") || true
assert_eq "two over-cap fires in a row raise no alert" "" "$(cat "$FAKE_SEND_LOG")"
rc=0; out=$(oc_fire "$tag") || rc=$?
assert_eq "the alerting over-cap fire keeps the run rc=0" "0" "$rc"
oc_msg="$(cat "$FAKE_SEND_LOG")"
assert_contains "three over-cap fires in a row raise the alert on the over-cap worker" "sent: $oc_slug: " "$oc_msg"
assert_contains "the over-cap alert names the run cap" "15.00 USD" "$oc_msg"
assert_contains "the over-cap alert names the first file" "docs/big.md" "$oc_msg"
assert_contains "the over-cap alert gives the ignore-list way out" ".graphify-corpus-ignore" "$oc_msg"
out=$(oc_fire "$tag") || true
assert_eq "a fourth over-cap fire does not re-send" "1" "$(grep -c "$oc_slug" "$FAKE_SEND_LOG")"
out=$(oc_fire "$tag" bank-refused) || true
assert_eq "a usage-budget skip adds no alert" "1" "$(grep -c "$oc_slug" "$FAKE_SEND_LOG")"
rc=0; out=$(run_sem "$tag" --semantic) || rc=$?
assert_eq "an ok fire after the alert keeps the run rc=0" "0" "$rc"
out=$(oc_fire "$tag") || true; out=$(oc_fire "$tag") || true
assert_eq "two over-cap fires after an ok fire raise no new alert" "1" "$(grep -c "$oc_slug" "$FAKE_SEND_LOG")"
out=$(oc_fire "$tag") || true
assert_eq "three over-cap fires after an ok fire alert again" "2" "$(grep -c "$oc_slug" "$FAKE_SEND_LOG")"
tag=overcapbank; mkdir -p "$TMP_ROOT/t9-$tag-home" "$TMP_ROOT/t9-$tag-ledger"
seed_repo "$TMP_ROOT/t9-$tag-primary" "$TMP_ROOT/t9-$tag-origin.git" 20
: > "$FAKE_SEND_LOG"
for _ in 1 2 3 4; do out=$(oc_fire "$tag" bank-refused) || true; done
assert_eq "four usage-budget skips raise no over-cap alert" "" "$(cat "$FAKE_SEND_LOG")"
: > "$FAKE_SEM_LOG"; out=$(run_sem off --semantic) || true
assert_not_contains "the claude-cli semantic step is not given --result-file" "--result-file" "$(cat "$FAKE_SEM_LOG")"
# (f) the backend is GRAPH_CADENCE_SEMANTIC_BACKEND, default
# claude-cli; claude-api and ollama are explicit opt-ins; anything else refuses before any work.
for tag in ollama bogus cliopt apidefoff; do
    mkdir -p "$TMP_ROOT/t9-$tag-home" "$TMP_ROOT/t9-$tag-ledger"
    seed_repo "$TMP_ROOT/t9-$tag-primary" "$TMP_ROOT/t9-$tag-origin.git" 20
done
: > "$FAKE_SEM_LOG"; rc=0
out=$(GRAPH_CADENCE_SEMANTIC_BACKEND=ollama run_sem ollama --semantic) || rc=$?
assert_eq "backend=ollama opt-in rc=0" "0" "$rc"
assert_contains "backend=ollama is passed through to semantic-update" "--backend ollama" "$(cat "$FAKE_SEM_LOG")"
: > "$FAKE_SEM_LOG"; rc=0
out=$(GRAPH_CADENCE_SEMANTIC_BACKEND=claude-cli run_sem cliopt --semantic) || rc=$?
assert_eq "backend=claude-cli explicit rc=0" "0" "$rc"
assert_contains "backend=claude-cli is passed through to semantic-update" "--backend claude-cli" "$(cat "$FAKE_SEM_LOG")"
# no backend env, lane unset: the default is claude-cli, so the run needs no API lane
: > "$FAKE_SEM_LOG"; rc=0
out=$(HIMMEL_API_LANE='' HIMMEL_API_ACCOUNT='' run_sem apidefoff --semantic) || rc=$?
assert_eq "no backend env and no API lane runs rc=0" "0" "$rc"
assert_not_contains "the default backend never refuses on the API lane" "HIMMEL_API_LANE=on" "$out"
assert_contains "the default backend reaches semantic-update as claude-cli" "--backend claude-cli" "$(cat "$FAKE_SEM_LOG")"
# a run without --semantic never uses the backend, so it never refuses (the paused armed runner)
rc=0; out=$(HIMMEL_API_LANE='' HIMMEL_API_ACCOUNT='' run_sem apidefoff) || rc=$?
assert_eq "no --semantic and no API lane does not refuse" "0" "$rc"
: > "$FAKE_SEM_LOG"; rc=0
out=$(GRAPH_CADENCE_SEMANTIC_BACKEND=bogus run_sem bogus --semantic) || rc=$?
assert_eq "unknown backend refuses rc=1" "1" "$rc"
assert_contains "unknown backend names the variable and the accepted values" "GRAPH_CADENCE_SEMANTIC_BACKEND" "$out"
assert_contains "unknown backend names the accepted values" "claude-cli, claude-api or ollama" "$out"
assert_eq "unknown backend never calls semantic-update" "" "$(cat "$FAKE_SEM_LOG")"
# (g) claude-api (and the api alias) reach semantic-update when the API lane is
# on; with the lane off the cadence refuses before any work (no cli fallback).
for tag in api apialias apiauto apioff; do
    mkdir -p "$TMP_ROOT/t9-$tag-home" "$TMP_ROOT/t9-$tag-ledger"
    seed_repo "$TMP_ROOT/t9-$tag-primary" "$TMP_ROOT/t9-$tag-origin.git" 20
done
: > "$FAKE_SEM_LOG"; rc=0
out=$(HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A GRAPH_CADENCE_SEMANTIC_BACKEND=claude-api run_sem api --semantic) || rc=$?
assert_eq "backend=claude-api rc=0" "0" "$rc"
assert_contains "backend=claude-api is passed through to semantic-update" "--backend claude-api" "$(cat "$FAKE_SEM_LOG")"
: > "$FAKE_SEM_LOG"; rc=0
out=$(HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A GRAPH_CADENCE_SEMANTIC_BACKEND=api run_sem apialias --semantic) || rc=$?
assert_eq "backend=api alias rc=0" "0" "$rc"
assert_contains "backend=api resolves to claude-api" "--backend claude-api" "$(cat "$FAKE_SEM_LOG")"
# the himmel graph pass is the one caller decision 525 lets ask for account auto
: > "$FAKE_SEM_LOG"; rc=0
out=$(HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=auto GRAPH_CADENCE_SEMANTIC_BACKEND=claude-api run_sem apiauto --semantic) || rc=$?
assert_eq "backend=claude-api with account auto (graph pass) rc=0" "0" "$rc"
assert_contains "backend=claude-api with account auto reaches semantic-update" "--backend claude-api" "$(cat "$FAKE_SEM_LOG")"
: > "$FAKE_SEM_LOG"; rc=0
out=$(HIMMEL_API_LANE=off HIMMEL_API_ACCOUNT=A GRAPH_CADENCE_SEMANTIC_BACKEND=claude-api run_sem apioff --semantic) || rc=$?
assert_eq "claude-api with the lane off refuses rc=1" "1" "$rc"
assert_contains "lane-off refusal names HIMMEL_API_LANE" "HIMMEL_API_LANE" "$out"
assert_eq "lane-off never calls semantic-update" "" "$(cat "$FAKE_SEM_LOG")"

# =============================================================================
# Test 10: a successful semantic step promotes the cadence worktree's merged
# graph (graph.json, semantic-manifest.json, semantic-runs.jsonl) into the
# PRIMARY checkout's graphify-out, which workers and the session-start advisory
# read, under the same promote lock ast-update.sh takes -- including on the
# retired-path fixture where publish/merge no-op.
# =============================================================================
echo "TEST: --semantic promotes the merged graph to the primary graphify-out under the AST promote lock"
mk_primary() { # <tag> <nograph|graph> -- a primary whose graphify-out carries a STALE semantic layer
    local tag="$1" kind="$2" repo="$TMP_ROOT/t9-$1-primary" bare="$TMP_ROOT/t9-$1-origin.git"
    mkdir -p "$TMP_ROOT/t9-$tag-home" "$TMP_ROOT/t9-$tag-ledger"
    if [ "$kind" = graph ]; then
        seed_repo "$repo" "$bare" 20
    else
        git init -q --bare "$bare" >/dev/null 2>&1
        git init -q --initial-branch=main "$repo" 2>/dev/null || git init -q "$repo"
        git -C "$repo" config user.email t@test.com
        git -C "$repo" config user.name test
        echo seed > "$repo/README.md"
        git -C "$repo" add -A && git -C "$repo" commit -q -m "chore: seed, no graphify-out"
        git -C "$repo" remote add origin "$bare" && git -C "$repo" push -q origin main
    fi
    mkdir -p "$repo/graphify-out"
    printf '{"stale":1}' > "$repo/graphify-out/graph.json"
    printf '{"ts":"2026-10-22T19:25:00Z"}\n' > "$repo/graphify-out/semantic-runs.jsonl"
    printf '{"stale":1}' > "$repo/graphify-out/semantic-manifest.json"
}
wt_of() { printf '%s' "$TMP_ROOT/t9-$1-home/.claude/graph-cadence/$(corpus_slug_of "$TMP_ROOT/t9-$1-primary")"; }
RUNS10='{"ts":"2026-10-24T06:35:00Z","merged":3}'
for kind in nograph graph; do
    tag="prom$kind"; mk_primary "$tag" "$kind"; PRIM10="$TMP_ROOT/t9-$tag-primary/graphify-out"
    rc=0; out=$(FAKE_SEM_RUNS="$RUNS10" run_sem "$tag" --semantic) || rc=$?
    assert_eq "[$kind] semantic run with a promote rc=0" "0" "$rc"
    WT10=$(wt_of "$tag")
    # The publish worker rewrites the worktree's graph.json after the promote, so the graph is
    # recognised by what the fake graphify built (v2), not by comparing with the worktree's end state.
    if grep -qF '"v":2' "$PRIM10/graph.json"; then pass "[$kind] primary graph.json is the cadence worktree's merged graph"; else fail "[$kind] primary graph.json was not promoted" "$(cat "$PRIM10/graph.json")"; fi
    if cmp -s "$WT10/graphify-out/semantic-manifest.json" "$PRIM10/semantic-manifest.json"; then pass "[$kind] primary semantic-manifest.json promoted"; else fail "[$kind] primary semantic-manifest.json was not promoted" "$(cat "$PRIM10/semantic-manifest.json")"; fi
    assert_eq "[$kind] primary semantic-runs.jsonl ends with the merge row" "$RUNS10" "$(tail -n1 "$PRIM10/semantic-runs.jsonl")"
    if [ -e "$PRIM10/.promote.lock" ]; then fail "[$kind] the promote lock is released after the promote"; else pass "[$kind] the promote lock is released after the promote"; fi
    assert_contains "[$kind] the promote is reported" "promoted the semantic graph to $PRIM10" "$out"
done
# A failed semantic step promotes nothing.
tag=promfail; mk_primary "$tag" nograph; PRIM10="$TMP_ROOT/t9-$tag-primary/graphify-out"
: > "$FAKE_SEM_LOG"; rc=0
out=$(FAKE_SEM_RC=2 FAKE_SEM_RUNS="$RUNS10" run_sem "$tag" --semantic) || rc=$?
assert_eq "a failed semantic step fails the run rc=3" "3" "$rc"
assert_contains "the failed semantic step actually ran the semantic updater" "--corpus-class himmel-code" "$(cat "$FAKE_SEM_LOG")"
assert_eq "a failed semantic step leaves the primary graph.json alone" '{"stale":1}' "$(cat "$PRIM10/graph.json")"
# A held lock (the hourly AST pass): the promote waits, writes nothing while it is held, then promotes.
tag=promwait; mk_primary "$tag" nograph; PRIM10="$TMP_ROOT/t9-$tag-primary/graphify-out"
mkdir "$PRIM10/.promote.lock"; printf 'ast-pass\n' > "$PRIM10/.promote.lock/owner"; date -u +%s > "$PRIM10/.promote.lock/acquired"
WAIT_OUT="$TMP_ROOT/t9-$tag-run.out"
FAKE_SEM_RUNS="$RUNS10" GRAPH_CADENCE_PROMOTE_LOCK_WAIT=120 run_sem "$tag" --semantic > "$WAIT_OUT" 2>&1 &
WAIT_PID=$!
for _ in $(seq 1 240); do grep -qF "waiting for promote lock" "$WAIT_OUT" 2>/dev/null && break; sleep 0.5; done
assert_contains "the promote announces it is waiting on the held lock" "waiting for promote lock $PRIM10/.promote.lock" "$(cat "$WAIT_OUT")"
sleep 2
assert_eq "nothing is written to the primary while the AST pass holds the lock" '{"stale":1}' "$(cat "$PRIM10/graph.json")"
rm -rf "$PRIM10/.promote.lock"
rc=0; wait "$WAIT_PID" || rc=$?
assert_eq "the waiting promote finishes rc=0 once the lock is released" "0" "$rc"
if cmp -s "$(wt_of "$tag")/graphify-out/graph.json" "$PRIM10/graph.json"; then pass "the promote lands after the AST pass releases the lock"; else fail "the promote did not land after the lock was released" "$(cat "$PRIM10/graph.json")"; fi
# A lock held past the wait: benign skip, the holder's lock and the primary are untouched.
tag=promskip; mk_primary "$tag" nograph; PRIM10="$TMP_ROOT/t9-$tag-primary/graphify-out"
mkdir "$PRIM10/.promote.lock"; printf 'ast-pass\n' > "$PRIM10/.promote.lock/owner"; date -u +%s > "$PRIM10/.promote.lock/acquired"
rc=0; out=$(FAKE_SEM_RUNS="$RUNS10" GRAPH_CADENCE_PROMOTE_LOCK_WAIT=2 run_sem "$tag" --semantic) || rc=$?
assert_eq "a lock held past the wait keeps the run rc=0" "0" "$rc"
assert_contains "a lock held past the wait is reported as a skipped promote" "semantic promote SKIPPED" "$out"
assert_eq "a skipped promote leaves the primary graph.json alone" '{"stale":1}' "$(cat "$PRIM10/graph.json")"
assert_eq "a skipped promote leaves the holder's lock alone" "ast-pass" "$(cat "$PRIM10/.promote.lock/owner" 2>/dev/null)"

# =============================================================================
# Test 8: usage errors
# =============================================================================
echo "TEST: usage errors exit 1"
# GRAPH_CADENCE_HIMMEL_ROOT is pinned so a run that got past arg parsing
# could never fall back to the real primary checkout.
rc=0; out=$(GRAPH_CADENCE_HIMMEL_ROOT="$TMP_ROOT" run_gc --threshold not-a-number 2>&1) || rc=$?
assert_eq "non-numeric --threshold rc=1" "1" "$rc"
rc=0; out=$(GRAPH_CADENCE_HIMMEL_ROOT="$TMP_ROOT" run_gc --bogus-flag 2>&1) || rc=$?
assert_eq "unknown flag rc=1" "1" "$rc"

# =============================================================================
# Test 9: --flow-name is the ONE owner of the flow-run identity
# =============================================================================
echo "TEST: --flow-name names every flow-run row; absent, the derivation is unchanged; bad values refuse rc 2"
REPO9="$TMP_ROOT/t9-primary"; BARE9="$TMP_ROOT/t9-origin.git"
HOME9="$TMP_ROOT/t9-home"; LEDGER9="$TMP_ROOT/t9-ledger"
mkdir -p "$HOME9" "$LEDGER9"
seed_repo "$REPO9" "$BARE9" 3
# The armed name deliberately differs from the slug of REPO9's own basename:
# registry entry and ledger rows must still join on the armed name.
FLOW_LEDGER9="$TMP_ROOT/t9-flow-runs.jsonl"
rc=0
HOME="$HOME9" GRAPH_CADENCE_HIMMEL_ROOT="$REPO9" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER9" \
    HIMMEL_FLOW_RUNS_LEDGER="$FLOW_LEDGER9" \
    run_gc --threshold 10 --flow-name graph-publish-armed-root >/dev/null 2>&1 || rc=$?
assert_eq "--flow-name run rc=0" "0" "$rc"
flow9=$(cat "$FLOW_LEDGER9" 2>/dev/null || echo MISSING)
assert_contains "start row carries the armed flow name" '"flow":"graph-publish-armed-root"' "$flow9"
assert_not_contains "no row carries the derived flow name" "graph-publish-$(corpus_slug_of "$REPO9")\"" "$flow9"

FLOW_LEDGER9b="$TMP_ROOT/t9b-flow-runs.jsonl"
rc=0
HOME="$HOME9" GRAPH_CADENCE_HIMMEL_ROOT="$REPO9" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER9" \
    HIMMEL_FLOW_RUNS_LEDGER="$FLOW_LEDGER9b" \
    run_gc --threshold 10 >/dev/null 2>&1 || rc=$?
assert_eq "no --flow-name run rc=0" "0" "$rc"
assert_contains "without --flow-name the derived name is unchanged" "\"graph-publish-$(corpus_slug_of "$REPO9")\"" "$(cat "$FLOW_LEDGER9b" 2>/dev/null || echo MISSING)"

for bad in "has space" "a/b" "$(printf 'a\nb')" ""; do
    rc=0; out=$(HOME="$HOME9" GRAPH_CADENCE_HIMMEL_ROOT="$REPO9" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER9" \
        run_gc --threshold 10 --flow-name "$bad" 2>&1) || rc=$?
    assert_eq "--flow-name '$(printf '%s' "$bad" | tr '\n' '~')' refused rc=2" "2" "$rc"
done

echo "TEST: channel_row_has_lag -- published-channel row carries graph_head, merges_behind and lag_s"
REPO10="$TMP_ROOT/t10-primary"; BARE10="$TMP_ROOT/t10-origin.git"
HOME10="$TMP_ROOT/t10-home"; LEDGER10="$TMP_ROOT/t10-ledger"
mkdir -p "$HOME10" "$LEDGER10"
git init -q --bare "$BARE10" >/dev/null 2>&1
git init -q --initial-branch=main "$REPO10" 2>/dev/null || git init -q "$REPO10"
git -C "$REPO10" config user.email t@test.com
git -C "$REPO10" config user.name test
echo "seed" > "$REPO10/README.md"
git -C "$REPO10" add -A
GIT_AUTHOR_DATE="2026-11-01T00:00:00Z" GIT_COMMITTER_DATE="2026-11-01T00:00:00Z" git -C "$REPO10" commit -q -m "chore: built here"
BUILT10=$(git -C "$REPO10" rev-parse HEAD)
echo "two" >> "$REPO10/README.md"
git -C "$REPO10" add -A
GIT_AUTHOR_DATE="2026-11-02T01:00:00Z" GIT_COMMITTER_DATE="2026-11-02T01:00:00Z" git -C "$REPO10" commit -q -m "chore: one after"
git -C "$REPO10" remote add origin "$BARE10"
git -C "$REPO10" push -q origin main
FAKE_SEM10="$TMP_ROOT/t10-semantic-fake.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE_SEM10"; chmod +x "$FAKE_SEM10"
: > "$AST_REC_LOG"; : > "$FAKE_CH_LOG"; rc=0
out=$(HOME="$HOME10" GRAPH_CADENCE_HIMMEL_ROOT="$REPO10" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER10" \
      GRAPH_CADENCE_AST_UPDATE="$AST_REC" AST_REC_LOG="$AST_REC_LOG" GRAPH_CADENCE_SEMANTIC_UPDATE="$FAKE_SEM10" \
      GRAPH_CADENCE_CHANNEL_PUBLISH="$FAKE_CH" FAKE_CH_LOG="$FAKE_CH_LOG" FAKE_CH_BAC="$BUILT10" \
      run_gc --threshold 10 --semantic 2>&1) || rc=$?
assert_eq "channel lag run rc=0" "0" "$rc"
LEDGER_LINE10=$(tail -n1 "$LEDGER10/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "channel lag row is published-channel" '"action":"published-channel"' "$LEDGER_LINE10"
assert_contains "channel lag row names the published build commit" "\"graph_head\":\"$BUILT10\"" "$LEDGER_LINE10"
assert_contains "channel lag row counts the commits behind origin/main" '"merges_behind":1,' "$LEDGER_LINE10"
assert_contains "channel lag row carries the seconds behind (25h = 90000)" '"lag_s":90000,' "$LEDGER_LINE10"
: > "$FAKE_CH_LOG"; rc=0
out=$(HOME="$HOME10" GRAPH_CADENCE_HIMMEL_ROOT="$REPO10" GRAPH_CADENCE_LEDGER_ROOT="$LEDGER10" \
      GRAPH_CADENCE_AST_UPDATE="$AST_REC" AST_REC_LOG="$AST_REC_LOG" GRAPH_CADENCE_SEMANTIC_UPDATE="$FAKE_SEM10" \
      GRAPH_CADENCE_CHANNEL_PUBLISH="$FAKE_CH" FAKE_CH_LOG="$FAKE_CH_LOG" FAKE_CH_BAC=0123456789abcdef0123456789abcdef01234567 \
      run_gc --threshold 10 --semantic 2>&1) || rc=$?
assert_eq "unresolvable build commit keeps rc=0" "0" "$rc"
LEDGER_LINE10B=$(tail -n1 "$LEDGER10/.graph-cadence/ledger.jsonl" 2>/dev/null || echo MISSING)
assert_contains "unresolvable build commit still records published-channel" '"action":"published-channel"' "$LEDGER_LINE10B"
assert_contains "unresolvable build commit records null merges_behind" '"merges_behind":null,' "$LEDGER_LINE10B"
assert_contains "unresolvable build commit records null lag_s" '"lag_s":null,' "$LEDGER_LINE10B"

FAKE_ALERT="$TMP_ROOT/t11-alert-fake.sh"
cat > "$FAKE_ALERT" <<'FAKEALERT'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_ALERT_LOG"
FAKEALERT
chmod +x "$FAKE_ALERT"
FAKE_GITLEAKS="$TMP_ROOT/t11-gitleaks-fake.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE_GITLEAKS"; chmod +x "$FAKE_GITLEAKS"

gd_repo() {
    local tag="$1" i
    GD_REPO="$TMP_ROOT/$tag-primary"; GD_BARE="$TMP_ROOT/$tag-origin.git"
    GD_HOME="$TMP_ROOT/$tag-home"; GD_LEDGER="$TMP_ROOT/$tag-ledger"; GD_ALERTS="$TMP_ROOT/$tag-alerts.log"
    mkdir -p "$GD_HOME" "$GD_LEDGER"; : > "$GD_ALERTS"
    git init -q --bare "$GD_BARE" >/dev/null 2>&1
    git init -q --initial-branch=main "$GD_REPO" 2>/dev/null || git init -q "$GD_REPO"
    git -C "$GD_REPO" config user.email t@test.com
    git -C "$GD_REPO" config user.name test
    for i in 1 2 3; do
        echo "line$i" >> "$GD_REPO/README.md"
        git -C "$GD_REPO" add -A
        git -C "$GD_REPO" commit -q -m "chore: commit $i"
        [ "$i" -ne 1 ] || GD_C1=$(git -C "$GD_REPO" rev-parse HEAD)
    done
    GD_HEAD=$(git -C "$GD_REPO" rev-parse HEAD)
    git -C "$GD_REPO" remote add origin "$GD_BARE"
    git -C "$GD_REPO" push -q origin main
    GD_SLUG=$(corpus_slug_of "$GD_REPO")
}
gd_live() {
    local out="$GD_REPO/graphify-out"
    mkdir -p "$out"
    printf '{"nodes":[],"built_at_commit":"%s"}' "$1" > "$out/graph.json"
    echo "# GRAPH_REPORT" > "$out/GRAPH_REPORT.md"
    echo '{}' > "$out/manifest.json"
    rm -f "$out/semantic-manifest.json"
    [ "${2:-}" = nosemantic ] || printf '{"version":1,"files":{"a.md":"%064d"}}' 0 > "$out/semantic-manifest.json"
}
gd_tip() {
    local blob tree when commit
    blob=$(printf '%s\n' "$1" | git -C "$GD_REPO" hash-object -w --stdin)
    tree=$(printf '100644 blob %s\tbuilt_at_commit\n' "$blob" | git -C "$GD_REPO" mktree)
    when=$(( $(date +%s) - $2 ))
    commit=$(GIT_AUTHOR_DATE="$when +0000" GIT_COMMITTER_DATE="$when +0000" git -C "$GD_REPO" commit-tree "$tree" -m "graph-data built at $1")
    git -C "$GD_REPO" push -q -f origin "$commit:refs/heads/graph-data"
    git -C "$GD_REPO" fetch -q origin
}
gd_tip_bac() { git -C "$GD_BARE" show graph-data:built_at_commit 2>/dev/null | head -n 1; }
gd_run() {
    rc=0
    out=$(HOME="$GD_HOME" GRAPH_CADENCE_HIMMEL_ROOT="$GD_REPO" GRAPH_CADENCE_LEDGER_ROOT="$GD_LEDGER" \
          GRAPH_CADENCE_ALERT="$FAKE_ALERT" FAKE_ALERT_LOG="$GD_ALERTS" GRAPH_CHANNEL_ALERT="$FAKE_ALERT" \
          GRAPH_CHANNEL_GITLEAKS="$FAKE_GITLEAKS" GRAPH_CADENCE_PAUSE_MARKER="${GD_MARKER:-$GD_HOME/semantic.paused}" \
          run_gc --threshold 10 "$@" 2>&1) || rc=$?
    GD_LAST_ACTION=$(tail -n1 "$GD_LEDGER/.graph-cadence/ledger.jsonl" 2>/dev/null | sed -n 's/.*"action":"\([^"]*\)".*/\1/p') || GD_LAST_ACTION=""
}

echo "TEST: a paused cadence publishes the live graph (newer than graph-data, with a semantic layer) with no model call"
gd_repo t11a
gd_live "$GD_HEAD"
gd_tip "$GD_C1" $((3 * 86400))
GD_TIP_BEFORE=$(git -C "$GD_BARE" rev-parse refs/heads/graph-data)
: > "$GD_HOME/semantic.paused"
: > "$AST_REC_LOG"
GRAPH_CADENCE_AST_UPDATE="$AST_REC" AST_REC_LOG="$AST_REC_LOG" gd_run
assert_eq "paused publish rc=0" "0" "$rc"
assert_eq "the graph-data tip moved" "1" "$([ "$(git -C "$GD_BARE" rev-parse refs/heads/graph-data)" != "$GD_TIP_BEFORE" ] && echo 1 || echo 0)"
assert_eq "the graph-data tip's built_at_commit is the live graph's commit" "$GD_HEAD" "$(gd_tip_bac)"
assert_eq "paused publish ledger action" "published-channel" "$GD_LAST_ACTION"
assert_contains "paused publish says it makes no model call" "is newer than graph-data and carries a semantic layer -- publishing it to graph-data with no model call" "$out"
assert_eq "paused publish ran no rebuild" "" "$(cat "$AST_REC_LOG")"
assert_eq "paused publish left no promote lock" "no" "$([ -e "$GD_REPO/graphify-out/.promote.lock" ] && echo yes || echo no)"
assert_not_contains "a published graph-data raises no lag alert" "fail graph-data-$GD_SLUG" "$(cat "$GD_ALERTS")" # read-sink-ok: test-local scratch log under the suite temp dir
assert_contains "a published graph-data clears its lag alert" "clear graph-data-$GD_SLUG" "$(cat "$GD_ALERTS")" # read-sink-ok: test-local scratch log under the suite temp dir
LEDGER_LINE11A=$(tail -n1 "$GD_LEDGER/.graph-cadence/ledger.jsonl")
assert_contains "paused publish ledger names the published build commit" "\"graph_head\":\"$GD_HEAD\"" "$LEDGER_LINE11A"
assert_contains "paused publish ledger records no error" '"error":null' "$LEDGER_LINE11A"

echo "TEST: no publish when graph-data is current, and none for a live graph with no semantic layer"
gd_repo t11b
gd_live "$GD_HEAD"
gd_tip "$GD_HEAD" 3600
GD_TIP_BEFORE=$(git -C "$GD_BARE" rev-parse refs/heads/graph-data)
gd_run
assert_eq "current graph-data rc=0" "0" "$rc"
assert_eq "current graph-data: the tip did not move" "$GD_TIP_BEFORE" "$(git -C "$GD_BARE" rev-parse refs/heads/graph-data)"
assert_eq "current graph-data: action skipped" "skipped" "$GD_LAST_ACTION"
gd_repo t11c
gd_live "$GD_HEAD" nosemantic
gd_tip "$GD_C1" 3600
GD_TIP_BEFORE=$(git -C "$GD_BARE" rev-parse refs/heads/graph-data)
gd_run
assert_eq "no semantic layer rc=0" "0" "$rc"
assert_eq "no semantic layer: the tip did not move" "$GD_TIP_BEFORE" "$(git -C "$GD_BARE" rev-parse refs/heads/graph-data)"
assert_eq "no semantic layer: action skipped" "skipped" "$GD_LAST_ACTION"
assert_not_contains "no semantic layer: nothing is published" "publishing it to graph-data" "$out"

echo "TEST: a promote lock another refresh still holds blocks the live publish: a warning, no push, the next fire retries"
gd_repo t11f
gd_live "$GD_HEAD"
gd_tip "$GD_C1" 3600
GD_TIP_BEFORE=$(git -C "$GD_BARE" rev-parse refs/heads/graph-data)
mkdir "$GD_REPO/graphify-out/.promote.lock"
GRAPH_CADENCE_PROMOTE_LOCK_WAIT=0 gd_run
assert_eq "a held promote lock keeps rc=0" "0" "$rc"
assert_contains "a held promote lock warns that nothing was published" "WARN the live graph was NOT published to graph-data" "$out"
assert_eq "a held promote lock: the tip did not move" "$GD_TIP_BEFORE" "$(git -C "$GD_BARE" rev-parse refs/heads/graph-data)"
assert_eq "a held promote lock is left in place" "yes" "$([ -d "$GD_REPO/graphify-out/.promote.lock" ] && echo yes || echo no)"

echo "TEST: a graph-data tip past the bound alerts with its cause, and the alert clears when it catches up"
gd_repo t11d
gd_live "$GD_HEAD" nosemantic
gd_tip "$GD_C1" $((3 * 86400))
GD_MARKER="$GD_HOME/semantic.paused"; : > "$GD_MARKER"
gd_run
assert_eq "lag alert run rc=0 (an alert never fails the run)" "0" "$rc"
assert_contains "a lagging graph-data raises its alert" "fail graph-data-$GD_SLUG " "$(cat "$GD_ALERTS")" # read-sink-ok: test-local scratch log under the suite temp dir
assert_contains "the lag alert names the pause marker" "the semantic step is paused ($GD_MARKER exists" "$(cat "$GD_ALERTS")" # read-sink-ok: test-local scratch log under the suite temp dir
assert_contains "the lag alert names the missing semantic layer" "the live graph carries no semantic layer" "$(cat "$GD_ALERTS")" # read-sink-ok: test-local scratch log under the suite temp dir
gd_tip "$GD_HEAD" 3600
: > "$GD_ALERTS"
gd_run
assert_contains "a caught-up graph-data clears the alert" "clear graph-data-$GD_SLUG" "$(cat "$GD_ALERTS")" # read-sink-ok: test-local scratch log under the suite temp dir
assert_not_contains "a caught-up graph-data raises no alert" "fail graph-data-$GD_SLUG" "$(cat "$GD_ALERTS")" # read-sink-ok: test-local scratch log under the suite temp dir
GD_MARKER=""

echo "TEST: a file the semantic shrink guard held in two runs in a row alerts, and the alert clears once it is not held"
gd_repo t11e
mkdir -p "$GD_REPO/graphify-out"
python3 - "$GD_REPO/graphify-out" <<'HELDPY'
import json, os, sys
out = sys.argv[1]
row = json.dumps({"ts": "2026-11-17T00:00:00Z", "name": "t", "batch": 1, "refused_files": ["x.md"], "failed_files": []}) + "\n"
open(os.path.join(out, "semantic-runs.jsonl"), "w").write(row + row)
json.dump({"version": 1, "files": {}, "stuck": {"x.md": {"hash": "h", "attempts": 1,
    "reason": "shrink guard: new 12 vs old 25 semantic nodes", "new_nodes": 12, "old_nodes": 25}}},
    open(os.path.join(out, "semantic-manifest.json"), "w"))
HELDPY
gd_run
assert_eq "held alert run rc=0" "0" "$rc"
assert_contains "a held file raises the held alert with its counts" "fail graph-semantic-$GD_SLUG-held " "$(cat "$GD_ALERTS")" # read-sink-ok: test-local scratch log under the suite temp dir
assert_contains "the held alert names the file and the counts" "x.md new 12 vs old 25" "$(cat "$GD_ALERTS")" # read-sink-ok: test-local scratch log under the suite temp dir
python3 -c 'import json,sys;p=sys.argv[1];m=json.load(open(p));m["stuck"]={};json.dump(m,open(p,"w"))' "$GD_REPO/graphify-out/semantic-manifest.json"
: > "$GD_ALERTS"
gd_run
assert_contains "a file no longer held clears the held alert" "clear graph-semantic-$GD_SLUG-held" "$(cat "$GD_ALERTS")" # read-sink-ok: test-local scratch log under the suite temp dir
assert_not_contains "a file no longer held raises no alert" "fail graph-semantic-$GD_SLUG-held" "$(cat "$GD_ALERTS")" # read-sink-ok: test-local scratch log under the suite temp dir

echo "TEST: a --semantic fire whose promoted graph equals the graph-data tip does not push, and records a row C33 accepts"
gd_repo t11g
FAKE_SEM11G="$TMP_ROOT/t11g-semantic-fake.sh"
cat > "$FAKE_SEM11G" <<'FAKESEM11G'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do case "$1" in --corpus-root) root="$2" ;; esac; shift; done
printf '{"version":1,"files":{"README.md":"x"}}' > "$root/graphify-out/semantic-manifest.json"
FAKESEM11G
chmod +x "$FAKE_SEM11G"
GRAPH_CADENCE_SEMANTIC_UPDATE="$FAKE_SEM11G" gd_run --semantic
assert_eq "first --semantic fire rc=0" "0" "$rc"
assert_eq "first --semantic fire publishes" "published-channel" "$GD_LAST_ACTION"
GD_TIP_BEFORE=$(git -C "$GD_BARE" rev-parse --verify --quiet refs/heads/graph-data || echo none)
assert_eq "first --semantic fire created graph-data" "1" "$([ "$GD_TIP_BEFORE" != none ] && echo 1 || echo 0)"
# Another commit date, so a re-push would be a new commit rather than the same object.
GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z" \
    GRAPH_CADENCE_SEMANTIC_UPDATE="$FAKE_SEM11G" gd_run --semantic
assert_eq "an unchanged --semantic fire rc=0" "0" "$rc"
assert_eq "an unchanged --semantic fire leaves the graph-data tip where it was" "$GD_TIP_BEFORE" "$(git -C "$GD_BARE" rev-parse refs/heads/graph-data)"
assert_contains "an unchanged --semantic fire says graph-data is unchanged" "publish-graph-channel: graph-data unchanged at $GD_TIP_BEFORE" "$out"
LEDGER_LINE11G=$(tail -n1 "$GD_LEDGER/.graph-cadence/ledger.jsonl")
assert_eq "an unchanged --semantic fire records published-channel" "published-channel" "$GD_LAST_ACTION"
assert_contains "an unchanged --semantic fire names the published build commit" "\"graph_head\":\"$GD_HEAD\"" "$LEDGER_LINE11G"
assert_contains "an unchanged --semantic fire records no error" '"error":null' "$LEDGER_LINE11G"
assert_contains "an unchanged --semantic fire records a timestamp" '"ts":"' "$LEDGER_LINE11G"

echo "TEST: a paused fire whose live graph equals the graph-data tip does not push, and records the build commit"
gd_repo t11h
gd_live "$GD_HEAD"
: > "$GD_HOME/semantic.paused"
# A channel remote the cadence's own fetch of origin does not refresh: with its
# remote-tracking ref gone, the status reads graph-data as behind and the fire publishes again.
git -C "$GD_REPO" remote add channel "$GD_BARE"
GRAPH_CADENCE_CHANNEL_REMOTE=channel gd_run
assert_eq "first paused fire publishes" "published-channel" "$GD_LAST_ACTION"
GD_TIP_BEFORE=$(git -C "$GD_BARE" rev-parse refs/heads/graph-data)
git -C "$GD_REPO" update-ref -d refs/remotes/channel/graph-data
GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z" GRAPH_CADENCE_CHANNEL_REMOTE=channel gd_run
assert_eq "an unchanged paused fire rc=0" "0" "$rc"
assert_eq "an unchanged paused fire leaves the graph-data tip where it was" "$GD_TIP_BEFORE" "$(git -C "$GD_BARE" rev-parse refs/heads/graph-data)"
assert_contains "an unchanged paused fire says graph-data is unchanged" "publish-graph-channel: graph-data unchanged at $GD_TIP_BEFORE" "$out"
assert_eq "an unchanged paused fire records published-channel" "published-channel" "$GD_LAST_ACTION"
assert_contains "an unchanged paused fire names the published build commit" "\"graph_head\":\"$GD_HEAD\"" "$(tail -n1 "$GD_LEDGER/.graph-cadence/ledger.jsonl")"

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
[ "$FAIL" -gt 0 ] && exit 1 || exit 0
