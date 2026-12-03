#!/usr/bin/env bash
# scripts/handover/chief-kit/test-close-wrapped-worker.sh - suite for
# close-wrapped-worker.sh. Hermetic: a fake /proc root
# (CLAUDE_SESSIONS_PROC) with real NUL-separated <pid>/cmdline files drives
# claude_sessions() (same pattern as scripts/lanes/test-ceiling-conformance.sh),
# a PATH-stub `pgrep -x claude`, and PATH/env-var-injected `gh`/`kill`/
# `clean.sh` stubs. queue-lock.sh itself is real (acquire/release against a
# throwaway doc file) - no need to fake its locking semantics.
#
# Cases:
#   1. usage: no args / 2 args / unreadable doc          -> rc 2
#   2. held lock (a real acquire, not released)           -> rc 3
#   3. last Results marker is not WRAPPED                 -> rc 4
#   4. 0 matching live sessions (the window already exited) -> rc 0 CLOSED-ALREADY, kill NOT called
#   5. 2 matching live sessions                             -> rc 5, kill NOT called
#   6. 1 match, 0 worktree paths in doc                    -> rc 0, clean.sh NOT called
#   7. 1 match, 2 worktree paths in doc                    -> rc 0, clean.sh NOT called
#   8. 1 match, 1 worktree, NO MERGED/READY line in the doc  -> rc 0, clean.sh
#      --only <wt> --only-allow-unmerged called anyway (the doc's
#      own Results bullets no longer gate the prune -- clean-garden.sh
#      resolves the branch's PR state itself)
#   9. clean.sh reports "not a prune candidate" (its own PR-state gate
#      refused, e.g. an OPEN PR)                              -> rc 0 (non-fatal)
#  10. 1 match, 1 worktree, clean.sh succeeds                 -> rc 0, kill called with the ONE matched pid, clean.sh --only <wt> --only-allow-unmerged called once
#  11. clean.sh output contains "in use"                    -> rc 0 (non-fatal)
#  12. clean.sh fails for another reason                    -> rc 1
#  13. wrap-subtree-check.sh reports WITHHELD (a non-harness child process is
#      still alive under the matched session)              -> rc 6, kill NOT
#      called, clean.sh NOT called
#  14. the TERM signal itself fails                          -> rc 1, no pruning attempted
#
# Platform guard: Linux bash 3.2+ (depends on /proc via claude-sessions.sh).
set -uo pipefail
# Every fixture git call targets the repo its -C names, never one inherited from a git hook.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/close-wrapped-worker.sh"
QL="$HERE/../queue-lock.sh"

W="$(mktemp -d "${TMPDIR:-/tmp}/cwl-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
# the digest step writes ledgers - never the live ~/.himmel
# ones, never the live ~/.claude/sessions, and never a 15 s settle wait.
export HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$W/never-leg-failures.jsonl" HIMMEL_EVAL_RUNS_LEDGER="$W/never-eval-runs.jsonl"
export WORKER_SESSION_DIGEST_STATE_DIR="$W/never-digest-state" CLOSE_WRAPPED_WORKER_SESSIONS_DIR="$W/sessions"
export WORKER_SESSION_DIGEST_SETTLE_MAX=0 WORKER_SESSION_DIGEST_SETTLE_QUIET=0
export HIMMEL_SUBAGENT_STATE_DIR="$W/subagent-state"
mkdir -p "$HIMMEL_SUBAGENT_STATE_DIR"
LSA_KMAX="$(sed -n 's/^KNOWN_MAX=\([0-9.]*\)$/\1/p' "$HERE/live-subagents.sh")"
fails=0
check()    { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }
contains() { if grep -q -F -e "$3" <<< "$2"; then echo "ok - $1"; else echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); fi; }
not_contains() { if grep -q -F -e "$3" <<< "$2"; then echo "FAIL - $1: output unexpectedly contains [$3]"; fails=$((fails+1)); else echo "ok - $1"; fi; }
# exact_count <label> <haystack> <exact-line> <expected-count> - a substring
# `contains` passes if the script ALSO signaled another pid or called
# clean.sh twice; this counts exact-line occurrences so an extra/duplicate
# call fails the assertion.
exact_count() { local n; n=$(grep -c -F -x -e "$3" <<< "$2"); if [ "$n" = "$4" ]; then echo "ok - $1"; else echo "FAIL - $1: expected $4 occurrence(s) of [$3], got $n"; fails=$((fails+1)); fi; }
# age_file <file> <days> - backdate a file's mtime. GNU touch takes a relative
# `-d 'N days ago'`; BSD/macOS touch does not, so fall back to BSD `date -v`
# feeding `touch -t`. Fails loudly if the file did not actually age: a decoy
# that silently stayed fresh made the scoped-search cases pass or fail for the
# wrong reason.
age_file() {
    touch -d "$2 days ago" "$1" 2>/dev/null \
        || touch -t "$(date -v-"$2"d +%Y%m%d%H%M 2>/dev/null)" "$1" 2>/dev/null  # gnu-ok: chief kit is Linux-only; BSD fallback
    if [ -z "$(find "$1" -mtime +"$(($2 - 1))" 2>/dev/null)" ]; then
        echo "FAIL - age_file: could not backdate $1 by $2 days (test setup broken)"
        fails=$((fails+1))
    fi
}

mkdir -p "$W/proc" "$W/bin" "$W/wt" "$W/handover-root"
CALLS="$W/calls.log"

# no-leak baseline: record whether the real repo already had a
# handovers/ dir BEFORE any test below runs, so the end-of-suite assertion
# catches this suite CREATING one, not an unrelated pre-existing one.
REPO_ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)" || REPO_ROOT=""
if [ -z "$REPO_ROOT" ]; then
    echo "FAIL - no-leak: repo-root discovery failed, cannot check for a leaked handovers/ dir"
    fails=$((fails+1))
fi
pre_handovers=absent
[ -n "$REPO_ROOT" ] && [ -e "$REPO_ROOT/handovers" ] && pre_handovers=present

# mkcmdline <pid> <argv...> - a real NUL-separated /proc/<pid>/cmdline.
mkcmdline() {
    local pid="$1"; shift
    mkdir -p "$W/proc/$pid"
    printf '%s\0' "$@" > "$W/proc/$pid/cmdline"
}

# pgrep_x_stub <pid...> - `pgrep -x claude` stub returning these bare pids.
pgrep_x_stub() {
    {
        printf '#!/usr/bin/env bash\n'
        # shellcheck disable=SC2016
        printf 'if [ "$1" = "-x" ]; then printf "%%s\\n" %s; exit 0; fi\n' "$*"
        printf 'exit 1\n'
    } > "$W/bin/pgrep"
    chmod +x "$W/bin/pgrep"
}
pgrep_x_stub   # default: no live sessions at all

KILL_STUB="$W/bin/kill"
cat > "$KILL_STUB" <<'STUB'
#!/usr/bin/env bash
if [ -n "${PROOF_EXPECT_LEDGER:-}" ]; then
    jq -e 'select(.action == "validate-proof" and .validation == "pending")' "$PROOF_EXPECT_LEDGER" >/dev/null || exit 77
fi
echo "kill $*" >> "$CALLS_LOG"
if [ "${CWL_KILL_FAIL:-0}" = "1" ]; then
    exit 1
fi
# a TERMed session exits only when the case asks (the fleet cases re-use one fake pid)
if [ "$1" = "-TERM" ] && [ "${CWL_KILL_REMOVES_PROC:-0}" = "1" ]; then rm -rf "${CLAUDE_SESSIONS_PROC:?}/${!#}"; fi
exit 0
STUB
chmod +x "$KILL_STUB"

GH_STUB="$W/bin/gh"
cat > "$GH_STUB" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$CALLS_LOG"
case "$*" in
    "pr view "*)
        if [ "${CWL_PR_VIEW_FAIL:-0}" = "1" ]; then
            echo "gh-stub: pr view forced failure (auth/connectivity)" >&2
            exit 1
        fi
        printf '%s' "${CWL_PR_STATE:-MERGED}"
        exit 0 ;;
esac
echo "gh-stub: unhandled args: $*" >&2
exit 1
STUB
chmod +x "$GH_STUB"

CLEAN_STUB="$W/bin/clean.sh"
cat > "$CLEAN_STUB" <<'STUB'
#!/usr/bin/env bash
echo "clean.sh $*" >> "$CALLS_LOG"
echo "$PWD" >> "${CLEAN_CWD_LOG:-/dev/null}"
echo "${GIT_DIR:-unset}" >> "${CLEAN_GITDIR_LOG:-/dev/null}"
if [ "${CWL_CLEAN_MODE:-ok}" = "in-use-once" ] && [ "$(grep -c '^clean.sh' "$CALLS_LOG")" -ge 2 ]; then
    echo "clean-garden: prune summary — 1 pruned, 0 partial, 0 skipped, 0 failed"
    exit 0
fi
if [ "${CWL_CLEAN_MODE:-ok}" = "in-use" ] || [ "${CWL_CLEAN_MODE:-ok}" = "in-use-once" ]; then
    echo "worktree is in use, skipping"
    echo "clean-garden: prune summary — 0 pruned, 0 partial, 1 skipped, 0 failed"
    exit 1
fi
if [ "${CWL_CLEAN_MODE:-ok}" = "not-candidate" ]; then
    echo "clean-garden: prune summary — 0 pruned, 0 partial, 1 skipped, 0 failed"
    echo "ERR clean-garden: --only ... was not cleanly pruned -- not a prune candidate, or the removal was partial (reason above; PR is open)"
    exit 1
fi
if [ "${CWL_CLEAN_MODE:-ok}" = "partial" ]; then
    echo "clean-garden: prune summary — 0 pruned, 1 partial, 0 skipped, 0 failed"
    echo "ERR clean-garden: --only ... was not cleanly pruned -- not a prune candidate, or the removal was partial (reason above; branch delete failed after worktree removal)"
    exit 1
fi
if [ "${CWL_CLEAN_MODE:-ok}" = "gutted" ]; then
    echo "clean-garden: prune summary — 0 pruned, 0 partial, 0 skipped, 1 failed"
    echo "ERR clean-garden: --only ... was not cleanly pruned -- not a prune candidate, or the removal was partial (reason above; removal FAILED PARTWAY -- the tree may be GUTTED)"
    exit 1
fi
if [ "${CWL_CLEAN_MODE:-ok}" = "unregistered" ]; then
    echo "clean-garden: prune summary — 0 pruned, 0 partial, 0 skipped, 0 failed"
    echo "ERR clean-garden: --only $2 is not a registered worktree (match by path or branch; see git worktree list)"
    exit 1
fi
if [ "${CWL_CLEAN_MODE:-ok}" = "fail" ]; then
    echo "clean.sh: something else broke"
    exit 1
fi
echo "clean.sh: pruned"
exit 0
STUB
chmod +x "$CLEAN_STUB"

# Stub wrap-subtree-check.sh: CLOSABLE by default so
# every pre-existing case is unaffected; CWL_SUBTREE_MODE=withheld models a
# non-harness child process still alive under the matched session.
SUBTREE_STUB="$W/bin/wrap-subtree-check.sh"
cat > "$SUBTREE_STUB" <<'STUB'
#!/usr/bin/env bash
echo "wrap-subtree-check.sh $*" >> "$CALLS_LOG"
if [ "${CWL_SUBTREE_MODE:-closable}" = "withheld" ]; then
    echo "WITHHELD: 1 process(es) still alive under claude pid $1 - TaskStop every background task and agent you spawned, then re-run"
    exit 1
fi
echo "CLOSABLE: no non-harness process under claude pid $1"
exit 0
STUB
chmod +x "$SUBTREE_STUB"

# Stub tmp-reap.sh: logs its argv and succeeds, so the cases
# that do not opt in can never reap anything (least of all the real /tmp).
REAP_STUB="$W/bin/tmp-reap-stub.sh"
cat > "$REAP_STUB" <<'STUB'
#!/usr/bin/env bash
echo "tmp-reap $*" >> "$CALLS_LOG.reap"
exit "${CWL_REAP_STUB_RC:-0}"
STUB
chmod +x "$REAP_STUB"

# Stub live-subagents.sh: "none running", and it logs nothing,
# so every case's CALLS count is unchanged; case 25b runs the real one.
LSA_STUB="$W/bin/live-subagents-stub.sh"
# shellcheck disable=SC2016  # the stub body expands when the stub runs
printf '#!/usr/bin/env bash\necho "live-subagents $*" >> "${CALLS_LOG:-/dev/null}.lsa"\necho live-subagents=0\n' > "$LSA_STUB"
chmod +x "$LSA_STUB"

SWEEP_STUB="$W/bin/close-sweep-stub.sh"
# shellcheck disable=SC2016  # the stub body expands when the stub runs
printf '#!/usr/bin/env bash\nif [ "$1" = --status ]; then exec bash %q --status; fi\necho "close-sweep $*" >> "$CALLS_LOG.sweep"\n' "$HERE/close-sweep.sh" > "$SWEEP_STUB"
chmod +x "$SWEEP_STUB"
SWEEP_STATE="$W/sweep-state"
wait_for() {
    local i=0
    while [ "$i" -lt 50 ]; do grep -q -F -e "$2" "$1" 2>/dev/null && return 0; i=$((i + 1)); sleep 0.1; done
    return 1
}
wait_file() {
    local i=0
    while [ "$i" -lt 300 ]; do [ -e "$1" ] && return 0; i=$((i + 1)); sleep 0.1; done
    return 1
}
rec_json() { find "$SWEEP_STATE" -path '*/.tmp' -prune -o -type f -name "*-${1:-*}-[0-9]*.json" -print 2>/dev/null | head -n 1; }
rec_field() { jq -r --arg f "$1" '.[$f] // "" | if type == "array" then join("\n") else tostring end' "$(rec_json "${2:-}")" 2>/dev/null; }
count_glob() { local f n=0; for f in "$1"/$2; do [ -e "$f" ] && n=$((n + 1)); done; echo "$n"; }
rec_where() { local f; f=$(rec_json "${1:-}"); if [ -n "$f" ]; then basename "$(dirname "$f")"; else echo none; fi; }
WTSH_STUB="$W/bin/worktree-stub.sh"
# shellcheck disable=SC2016  # the stub body expands when the stub runs
printf '#!/usr/bin/env bash\necho "worktree.sh $*" >> "$CALLS_LOG.wt"\nprintf "# nwo=owner/repo\\n# scope=all\\n# complete rows=0\\n"\n' > "$WTSH_STUB"
chmod +x "$WTSH_STUB"

DOC="$W/HIMMEL-9-N1-demo-2026-01-01-RESUME.md"
SESSION_NAME="HIMMEL-9-N1-demo-2026-01-01"
WT="$W/wt/one"
mkdir -p "$WT/.claude/worktrees/demo"

mkdoc() { # mkdoc <last-marker-line> <extra-results-lines...>
    local marker="$1"; shift
    {
        echo "# HIMMEL-9 N1 demo worker"
        echo
        echo "## Results (newest at the bottom)"
        echo
        echo "- 09:00 LIVE - starting"
        for extra in "$@"; do echo "$extra"; done
        echo "$marker"
    } > "$DOC"
}

run() { # run <doc> - runs the script under test with every stub wired
    # END_SESSION_WIKI_BIN/CLOSE_WRAPPED_WORKER_PROJECTS_DIR default to a no-op
    # binary and a nonexistent dir, so cases 1-14 never exercise the
    # pre-signal capture block at all - only the cases below
    # that set CWL_ESW_BIN/CWL_PROJECTS_DIR opt into it.
    #
    # HANDOVER_DIR is pinned to a scratch dir under $W - close-wrapped-worker.sh
    # calls queue-lock.sh status, which resolves handover_root(); with
    # HANDOVER_DIR unset that falls through to the Mode A inline fallback
    # <repo-root>/handovers, creating REAL handovers/.locks/ state in
    # whatever checkout this suite runs from.
    CALLS_LOG="$CALLS" PATH="$W/bin:$PATH" CLAUDE_SESSIONS_PROC="$W/proc" \
        HANDOVER_DIR="${CWL_HANDOVER_DIR-$W/handover-root}" \
        GH_BIN="$GH_STUB" KILL_BIN="$KILL_STUB" CLEAN_SH_BIN="$CLEAN_STUB" \
        WRAP_SUBTREE_CHECK_BIN="$SUBTREE_STUB" TMP_REAP_BIN="${CWL_REAP_BIN:-$REAP_STUB}" \
        CWL_PR_STATE="${CWL_PR_STATE:-MERGED}" CWL_CLEAN_MODE="${CWL_CLEAN_MODE:-ok}" \
        CWL_SUBTREE_MODE="${CWL_SUBTREE_MODE:-closable}" \
        CWL_PR_VIEW_FAIL="${CWL_PR_VIEW_FAIL:-0}" CWL_KILL_FAIL="${CWL_KILL_FAIL:-0}" \
        END_SESSION_WIKI_BIN="${CWL_ESW_BIN:-/bin/true}" \
        CLOSE_WRAPPED_WORKER_PROJECTS_DIR="${CWL_PROJECTS_DIR-$W/no-such-projects-dir}" \
        LIVE_SUBAGENTS_BIN="${CWL_LIVE_SUBAGENTS_BIN:-$LSA_STUB}" \
        CLOSE_SWEEP_BIN="${CWL_SWEEP_BIN-$SWEEP_STUB}" CLOSE_SWEEP_STATE_DIR="${CWL_SWEEP_STATE-$SWEEP_STATE}" \
        HIMMEL_INSTALLED_PLUGINS_JSON="${CWL_IPJSON-$W/no-such-installed_plugins.json}" \
        bash "${CWL_SCRIPT:-$SCRIPT}" "$@"
}
reset_calls() { : > "$CALLS"; : > "$CALLS.reap"; : > "$CALLS.sweep"; : > "$CALLS.lsa"; : > "$CALLS.wt"; rm -rf "$SWEEP_STATE"; }
# sweep_now: one drain of the REAL close-sweep.sh over the case's state dir, with the
# suite's helper stubs, so a row reads what the sweep made of the close's record (the
# capture, cost row, digest, reap and prune are the sweep's, never the close's).
# A row whose pid must count as gone closes with CWL_KILL_REMOVES_PROC=1.
sweep_now() {
    CALLS_LOG="$CALLS" PATH="$W/bin:$PATH" CLAUDE_SESSIONS_PROC="$W/proc" \
        HANDOVER_DIR="${CWL_HANDOVER_DIR-$W/handover-root}" CLOSE_SWEEP_STATE_DIR="$SWEEP_STATE" CLOSE_SWEEP_PID_WAIT=0 \
        CLEAN_SH_BIN="$CLEAN_STUB" TMP_REAP_BIN="${CWL_REAP_BIN:-$REAP_STUB}" WORKTREE_SH_BIN="$WTSH_STUB" \
        HIMMEL_INSTALLED_PLUGINS_JSON="${CWL_IPJSON-$W/no-such-installed_plugins.json}" \
        END_SESSION_WIKI_BIN="${CWL_ESW_BIN:-/bin/true}" CLOSE_SWEEP_PRUNE_WAIT=0 \
        CWL_CLEAN_MODE="${CWL_CLEAN_MODE:-ok}" \
        bash "$HERE/close-sweep.sh" --drain > "$W/sweep.out" 2>&1
}
prune_calls() { grep -c -F -e "clean.sh --only $1 --only-allow-unmerged --pr-cache " "$CALLS"; }
IPJ="$W/installed_plugins.json"
mkipj() {
    cat > "$IPJ" <<EOF
{"version":2,"plugins":{
 "a@himmel":[{"scope":"user","projectPath":"$WT/.claude/worktrees/demo","installPath":"/c/a"},
  {"scope":"project","projectPath":"$WT/.claude/worktrees/demo","installPath":"/c/a"},
  {"scope":"local","projectPath":"$WT/.claude/worktrees/demo","installPath":"/c/a"},
  {"scope":"project","projectPath":"$WT/.claude/worktrees/other","installPath":"/c/a"},
  {"scope":"project","projectPath":"$WT","installPath":"/c/a"}],
 "b@himmel":[{"scope":"project","projectPath":"$WT/.claude/worktrees/demo","installPath":"/c/b"}]}}
EOF
}
ipj_demo() { jq '[.plugins[][] | select((.projectPath // "") | endswith("/worktrees/demo"))] | length' "$IPJ"; }
unset CWL_PR_STATE CWL_CLEAN_MODE CWL_PR_VIEW_FAIL CWL_KILL_FAIL CWL_SUBTREE_MODE

# --- 1. usage ----------------------------------------------------------------
reset_calls
rc=0; run >/dev/null 2>&1 || rc=$?
check "usage: no args -> rc 2" "$rc" "2"
rc=0; run "$DOC" extra >/dev/null 2>&1 || rc=$?
check "usage: 2 args -> rc 2" "$rc" "2"
rc=0; run "$W/no-such-doc.md" >/dev/null 2>&1 || rc=$?
check "usage: unreadable doc -> rc 2" "$rc" "2"

# --- 2. held lock --------------------------------------------------------------
# HANDOVER_DIR pinned to the same scratch root run() uses below, so this
# direct acquire and the script-under-test's own `queue-lock.sh status`
# (invoked via run()) resolve the SAME lock root.
mkdoc "- 10:00 WRAPPED - done"
reset_calls
acq_out="$(HANDOVER_DIR="$W/handover-root" bash "$QL" acquire "$DOC" "cwl-test-holder" 2>&1)"
token="$(printf '%s' "$acq_out" | sed -n "s/.*release-token: \`\([^\`]*\)\`.*/\\1/p")"
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "held-lock: rc 3" "$rc" "3"
[ -n "$token" ] && HANDOVER_DIR="$W/handover-root" bash "$QL" release "$DOC" "$token" >/dev/null 2>&1

# --- 3. not WRAPPED ------------------------------------------------------------
mkdoc "- 10:00 LIVE - still going"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "not-wrapped: rc 4" "$rc" "4"

# --- 4. 0 matching sessions ------------------------------------------------------
mkdoc "- 10:00 WRAPPED - done"
mkcmdline 201 claude -n SOME-OTHER-SESSION work
pgrep_x_stub 201
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "zero-match: rc 0 (the window already exited)" "$rc" "0"
contains "zero-match: says CLOSED-ALREADY" "$out" "CLOSED-ALREADY"
check "zero-match: kill never called" "$(cat "$CALLS")" ""

mkdoc "- 10:30 HALTED - fleet pause" "- 10:00 WRAPPED - done"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "11183 WRAPPED then HALTED, lock free: rc 0" "$rc" "0"
contains "11183 WRAPPED then HALTED, lock free: says CLOSED-ALREADY" "$out" "CLOSED-ALREADY"
mkdoc "- 10:30 HALTED - fleet pause"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "11183 a bare HALTED tail, lock free: rc 0" "$rc" "0"
mkdoc "- 10:30 HALTED - fleet pause" "- 10:00 WRAPPED - done"
reset_calls
acq_out="$(HANDOVER_DIR="$W/handover-root" bash "$QL" acquire "$DOC" "cwl-test-holder" 2>&1)"
token="$(printf '%s' "$acq_out" | sed -n "s/.*release-token: \`\([^\`]*\)\`.*/\\1/p")"
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "11183 HALTED tail, lock held: not closable (rc 3)" "$rc" "3"
[ -n "$token" ] && HANDOVER_DIR="$W/handover-root" bash "$QL" release "$DOC" "$token" >/dev/null 2>&1
mkdoc "- 10:45 LIVE - resumed" "- 10:30 HALTED - fleet pause"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "11183 HALTED then LIVE, lock free: still refused (rc 4)" "$rc" "4"

fleet_env() { HOME="$W/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_FLEET_SLOTS="$W/slots" "$@"; }
mk_launched_attempt() {
    rm -f "$W/chief.fleet.json" "$W/fleet-control.json"; rm -rf "${W:?}/home" "${W:?}/slots"; mkdir -p "$W/home"
    fleet_env bash "$HERE/fleet-manifest.sh" control init "$W/chief.fleet.json" --target 2 >/dev/null
    fleet_env bash "$HERE/fleet-manifest.sh" add "$W/chief.fleet.json" --lane native --pending "$DOC" >/dev/null
    local who; who=$(jq -n --arg h "$(uname -n)" --arg b "$(cat /proc/sys/kernel/random/boot_id)" '{host:$h,boot:$b,pid:999999,start:"1"}')
    jq --arg d "$DOC" --arg n "$SESSION_NAME" --arg m "$W/chief.fleet.json" --argjson w "$who" \
        '.attempts.one = {attempt_id:"one",phase:"launched",doc:$d,name:$n,keys:[],manifest:$m,family:.family,owner:$w,committer:$w,began_ticks:0,initial_marker:"",handoff_started:true}' \
        "$W/fleet-control.json" > "$W/fc.tmp" && mv "$W/fc.tmp" "$W/fleet-control.json"
}
mkdoc "- 10:00 WRAPPED - done"
mk_launched_attempt
check "settle-closed: fixture holds a launched attempt" "$(jq -r '.attempts.one.phase' "$W/fleet-control.json")" "launched"
reset_calls
rc=0; out=$(fleet_env run "$DOC" 2>&1) || rc=$?
check "settle-closed: rc 0" "$rc" "0"
contains "settle-closed: says CLOSED-ALREADY" "$out" "CLOSED-ALREADY"
contains "settle-closed: says it settled attempt one" "$out" "settled attempt one"
check "settle-closed: the control file has no row for the attempt" "$(jq -r '.attempts | length' "$W/fleet-control.json")" "0"
contains "settle-closed: the receipt names the ended session" "$(cat "$W/home/.himmel/launch-refusals.jsonl")" "settled-ended-session"

mk_launched_attempt
acq_out="$(HANDOVER_DIR="$W/handover-root" bash "$QL" acquire "$DOC" "cwl-test-holder" 2>&1)"
token="$(printf '%s' "$acq_out" | sed -n "s/.*release-token: \`\([^\`]*\)\`.*/\\1/p")"
rc=0; out=$(fleet_env run "$DOC" 2>&1) || rc=$?
check "settle-held: rc 3" "$rc" "3"
check "settle-held: the attempt is untouched" "$(jq -r '.attempts.one.phase' "$W/fleet-control.json")" "launched"
[ -n "$token" ] && HANDOVER_DIR="$W/handover-root" bash "$QL" release "$DOC" "$token" >/dev/null 2>&1

mk_launched_attempt
mkcmdline 210 claude -n "$SESSION_NAME" work
pgrep_x_stub 210
reset_calls
rc=0; out=$(fleet_env run "$DOC" 2>&1) || rc=$?
not_contains "settle-live: no settle line" "$out" "settled attempt"
check "settle-live: the attempt is untouched" "$(jq -r '.attempts.one.phase' "$W/fleet-control.json")" "launched"
rm -rf "$W/proc/210"; pgrep_x_stub 201

mk_launched_attempt
jq '.attempts = {}' "$W/fleet-control.json" > "$W/fc.tmp" && mv "$W/fc.tmp" "$W/fleet-control.json"
reset_calls
rc=0; out=$(fleet_env run "$DOC" 2>&1) || rc=$?
check "settle-none: rc 0 with no attempt" "$rc" "0"
contains "settle-none: says CLOSED-ALREADY" "$out" "CLOSED-ALREADY"
not_contains "settle-none: no settle line" "$out" "settled attempt"
rm -f "$W/chief.fleet.json" "$W/fleet-control.json"
reset_calls
rc=0; out=$(fleet_env run "$DOC" 2>&1) || rc=$?
check "settle-nomanifest: rc 0" "$rc" "0"
contains "settle-nomanifest: says CLOSED-ALREADY" "$out" "CLOSED-ALREADY"
not_contains "settle-nomanifest: no settle line" "$out" "settled attempt"

# --- 4a. a RESUME-shaped doc (Results first, then three more sections) ----
mkdir -p "$W/vault9607/.git"
cp "$HERE/../../../templates/luna-second-brain/.gitleaks.toml" "$W/vault9607/.gitleaks.toml"
mk9607() {
    local results_bullet="$1" trap_bullet="$2"
    {
        echo "# HIMMEL-9 N1 demo worker"; echo; echo "Your RETASK token is X-1."; echo
        echo "## Results (newest at the bottom)"; echo
        [ -z "$results_bullet" ] || echo "$results_bullet"
        echo
        echo "## State at hand-off"; echo; echo "- committed, nothing dirty"; echo
        echo "## Remaining steps"; echo; echo "- ship it"; echo
        echo "## Traps learned"; echo; echo "$trap_bullet"
    } > "$DOC"
}
mk9607 "- 09:00 LIVE - resumed" "- a trap"
TICK_VAULT_DIR="$W/vault9607" WORKER_SESSION_JIRA_STATUS=0 bash "$HERE/append-results.sh" "$DOC" "WRAPPED - done" >/dev/null 2>&1
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "9607 RESUME-shaped doc: a bullet from append-results.sh is accepted -> rc 0" "$rc" "0"
contains "9607 RESUME-shaped doc: says CLOSED-ALREADY" "$out" "CLOSED-ALREADY"
check "9607 RESUME-shaped doc: the tick's parser reads the same WRAPPED" "$(bash -c '. "$1"; worker_tail_status "$2"' _ "$HERE/../../lib/worker-tail-status.sh" "$DOC")" "WRAPPED"
mk9607 "" "- 10:00 WRAPPED - done"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "9607 legacy doc: bullets written at the end of the file under an empty Results are refused -> rc 4" "$rc" "4"
mk9607 "- 09:00 LIVE - resumed" "- 10:00 WRAPPED - done"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "9607 legacy doc: a Results that holds a marker bullet is not overridden by a later section -> rc 4" "$rc" "4"
mk9607 "" "- when done, append the WRAPPED bullet"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "9607 empty Results: a later bullet that only mentions WRAPPED is no worker tail -> rc 4" "$rc" "4"
printf '# HIMMEL-9 N1 demo worker\n\n- **WRAPPED** once merge-on-green lands\n\n## Results (newest at the bottom)\n\n## Traps learned\n\n- a trap\n' > "$DOC"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "9607 empty Results: a marker-led bullet above the Results heading is no worker tail -> rc 4" "$rc" "4"
ORIG9607="$W/HIMMEL-9-N1-demo-2026-01-01.md"
printf '# HIMMEL-9 N1 demo worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - starting\n- 09:30 WRAPPED - hand-off\n' > "$ORIG9607"
mk9607 "- 09:00 LIVE - resumed" "- a trap"
TICK_VAULT_DIR="$W/vault9607" WORKER_SESSION_JIRA_STATUS=0 bash "$HERE/append-results.sh" "$DOC" "WRAPPED - done" >/dev/null 2>&1
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "9607 RESUME doc with its original beside it: a bullet from append-results.sh closes -> rc 0" "$rc" "0"
mk9607 "" "- 10:00 WRAPPED - done"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "9607 RESUME doc with its original beside it: bullets at the end of the file under an empty Results are refused -> rc 4" "$rc" "4"
rm -f "$ORIG9607"

# --- 4b. a session-scratchpad clone holding unpushed commits ------------
SCR="$W/claude-$(id -u)/proj/sess/scratchpad"
mkdir -p "$SCR"
git init -q -b main --bare "$W/scr-remote.git"
git init -q -b main "$SCR/forkclone"
GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$SCR/forkclone" commit -q --allow-empty -m rebased
mkdoc "- 10:00 WRAPPED - done" "fork clone: \`$SCR/forkclone\`"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "scratchpad-clone unpushed: rc 8" "$rc" "8"
contains "scratchpad-clone unpushed: names the clone" "$out" "$SCR/forkclone"
check "scratchpad-clone unpushed: kill never called" "$(cat "$CALLS")" ""
git -C "$SCR/forkclone" remote add origin "$W/scr-remote.git"
git -C "$SCR/forkclone" push -q origin main 2>/dev/null
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "scratchpad-clone pushed: no refusal -> rc 0" "$rc" "0"
mkdoc "- 10:00 WRAPPED - done" "fork clone: \`$SCR/gone-clone\`"
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "scratchpad-clone already gone: no refusal -> rc 0" "$rc" "0"
# A remote branch deleted on the remote after the clone's last fetch must not
# hide its commits behind a stale remote-tracking ref; an unreachable remote is refused.
git clone -q "$W/scr-remote.git" "$SCR/refclone" 2>/dev/null
git -C "$SCR/refclone" checkout -q -b topic
GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$SCR/refclone" commit -q --allow-empty -m topic-only
git -C "$SCR/refclone" push -q origin topic 2>/dev/null
mkdoc "- 10:00 WRAPPED - done" "fork clone: \`$SCR/refclone\`"
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "scratchpad-clone refreshed remote still has the branch: rc 0" "$rc" "0"
git -C "$W/scr-remote.git" branch -D topic >/dev/null
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "scratchpad-clone remote branch deleted since last fetch: rc 8" "$rc" "8"
contains "scratchpad-clone remote branch deleted since last fetch: names the clone" "$out" "$SCR/refclone"
contains "scratchpad-clone remote branch deleted since last fetch: refused for its unpushed commit" "$out" "holds commits on no remote"
rm -rf "$SCR/refclone"
# a remote that git fetch --all skips is still refreshed
git clone -q "$W/scr-remote.git" "$SCR/refclone" 2>/dev/null
git -C "$SCR/refclone" checkout -q -b topic2
GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$SCR/refclone" commit -q --allow-empty -m topic2-only
git -C "$SCR/refclone" push -q origin topic2 2>/dev/null
check "skipFetchAll fixture: topic2 was pushed and is tracked" "$(git -C "$SCR/refclone" rev-parse --verify -q refs/remotes/origin/topic2 >/dev/null && echo yes || echo no)" "yes"
git -C "$SCR/refclone" config remote.origin.skipFetchAll true
git -C "$W/scr-remote.git" branch -D topic2 >/dev/null
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "scratchpad-clone skipFetchAll remote, branch deleted: rc 8" "$rc" "8"
contains "scratchpad-clone skipFetchAll remote, branch deleted: refused for its unpushed commit, not a failed refresh" "$out" "holds commits on no remote"
rm -rf "$SCR/refclone"
git clone -q "$W/scr-remote.git" "$SCR/refclone" 2>/dev/null
git -C "$SCR/refclone" remote set-url origin "$W/no-such-remote.git"
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "scratchpad-clone unreachable remote: rc 8" "$rc" "8"
contains "scratchpad-clone unreachable remote: names the clone" "$out" "$SCR/refclone"
contains "scratchpad-clone unreachable remote: says the refresh failed" "$out" "cannot refresh"
rm -rf "$SCR/refclone"
# a refresh that outlives the bound is refused: the remote's upload-pack stalls, then would succeed
git clone -q "$W/scr-remote.git" "$SCR/refclone" 2>/dev/null
printf '%s\n' '#!/bin/sh' 'sleep 5' 'exec git upload-pack "$@"' > "$W/slow-upload-pack"
chmod 755 "$W/slow-upload-pack"
git -C "$SCR/refclone" config remote.origin.uploadpack "$W/slow-upload-pack"
export CLOSE_WRAPPED_WORKER_FETCH_TIMEOUT=1
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "scratchpad-clone refresh outlives the timeout: rc 8" "$rc" "8"
contains "scratchpad-clone refresh outlives the timeout: says the refresh failed" "$out" "cannot refresh"
# a timeout that is not a positive integer would disable the bound: refused
for tv in 0 00 -1 abc; do
    export CLOSE_WRAPPED_WORKER_FETCH_TIMEOUT="$tv"
    rc=0; out=$(run "$DOC" 2>&1) || rc=$?
    check "scratchpad-clone fetch timeout '$tv': rc 8" "$rc" "8"
    contains "scratchpad-clone fetch timeout '$tv': names the variable" "$out" "CLOSE_WRAPPED_WORKER_FETCH_TIMEOUT"
done
unset CLOSE_WRAPPED_WORKER_FETCH_TIMEOUT
rm -rf "$SCR/refclone"
# the refresh never runs a hook the clone planted: a reference-transaction hook fires on a
# fetch that updates a ref (control), but not under the close check
git clone -q --template= "$W/scr-remote.git" "$SCR/refclone" 2>/dev/null
mkdir -p "$SCR/refclone/.git/hooks"
printf '%s\n' '#!/bin/sh' "touch \"$W/hook-ran\"" > "$SCR/refclone/.git/hooks/reference-transaction"
chmod 755 "$SCR/refclone/.git/hooks/reference-transaction"
git -C "$SCR/refclone" config core.hooksPath "$SCR/refclone/.git/hooks"
git -C "$W/scr-remote.git" branch hookctl main
git -C "$SCR/refclone" fetch -q origin 2>/dev/null
check "planted hook control: a plain fetch runs the hook" "$([ -e "$W/hook-ran" ] && echo ran || echo not)" "ran"
rm -f "$W/hook-ran"
git -C "$W/scr-remote.git" branch hookreal main
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "planted hook: the close check still passes" "$rc" "0"
check "planted hook: the refresh did not run it" "$([ -e "$W/hook-ran" ] && echo ran || echo not)" "not"
rm -rf "$SCR/refclone"
# a clone one level deeper than scratchpad/<dir>, named by its full path, and by its parent
mkdir -p "$SCR/gfork"
git init -q -b main "$SCR/gfork/graphify"
GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$SCR/gfork/graphify" commit -q --allow-empty -m rebased
mkdoc "- 10:00 WRAPPED - done" "fork clone: \`$SCR/gfork/graphify\`"
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "scratchpad-clone nested one level: rc 8" "$rc" "8"
mkdoc "- 10:00 WRAPPED - done" "fork clones: \`$SCR/gfork\`"
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "scratchpad parent naming a nested unpushed clone: rc 8" "$rc" "8"
# commits reachable only from a detached HEAD (a rebase in progress) count
git -C "$SCR/forkclone" checkout -q --detach
GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$SCR/forkclone" commit -q --allow-empty -m detached
mkdoc "- 10:00 WRAPPED - done" "fork clone: \`$SCR/forkclone\`"
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "scratchpad-clone detached-HEAD commit: rc 8" "$rc" "8"
# a clone git cannot read is refused, not waved through
mkdir -p "$SCR/broken/.git"
mkdoc "- 10:00 WRAPPED - done" "fork clone: \`$SCR/broken\`"
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "scratchpad-clone git cannot inspect: rc 8" "$rc" "8"
contains "scratchpad-clone git cannot inspect: says so" "$out" "cannot inspect"
# the doc names a file inside that broken clone: still refused, not missed
mkdir -p "$SCR/broken/sub"
mkdoc "- 10:00 WRAPPED - done" "fork file: \`$SCR/broken/sub/notes.txt\`"
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "path inside a broken scratchpad clone: rc 8" "$rc" "8"
# a subtree find cannot read is refused, not skipped
mkdir -p "$SCR/unread/sub"
chmod 000 "$SCR/unread/sub" || { echo "FAIL - fixture: chmod 000 on the unreadable subtree failed"; fails=$((fails+1)); }
if [ -r "$SCR/unread/sub" ]; then
    echo "skip - scratchpad dir find cannot scan: chmod 000 is not enforced for this user (root)"
else
    mkdoc "- 10:00 WRAPPED - done" "fork clones: \`$SCR/unread\`"
    rc=0; out=$(run "$DOC" 2>&1) || rc=$?
    check "scratchpad dir find cannot scan: rc 8" "$rc" "8"
fi
chmod 755 "$SCR/unread/sub"
# a path ending a sentence, and one in markdown bold, name the clone too
for fx in forkp "dotted."; do
    if ! git init -q -b main "$SCR/$fx" \
        || ! GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$SCR/$fx" commit -q --allow-empty -m rebased; then
        echo "FAIL - fixture: could not build the $fx clone"; fails=$((fails+1))
    fi
done
mkdoc "- 10:00 WRAPPED - done" "The unpushed work sits in $SCR/forkp."
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "scratchpad clone named at the end of a sentence: rc 8" "$rc" "8"
contains "scratchpad clone named at the end of a sentence: refused for its unpushed commit" "$out" "holds commits on no remote"
mkdoc "- 10:00 WRAPPED - done" "clone: **$SCR/forkp**"
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "scratchpad clone named in markdown bold: rc 8" "$rc" "8"
contains "scratchpad clone named in markdown bold: refused for its unpushed commit" "$out" "holds commits on no remote"
# a clone whose own name ends in punctuation is still found as written
mkdoc "- 10:00 WRAPPED - done" "clone: \`$SCR/dotted.\`"
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "scratchpad clone whose name ends in a dot: rc 8" "$rc" "8"
contains "scratchpad clone whose name ends in a dot: refused for its unpushed commit" "$out" "holds commits on no remote"
rm -rf "$SCR/gfork" "$SCR/broken" "$SCR/forkclone" "$SCR/unread" "$SCR/forkp" "$SCR/dotted."

# --- 5. 2 matching sessions -------------------------------------------------------
mkcmdline 202 claude -n "$SESSION_NAME" work
mkcmdline 203 claude -n "$SESSION_NAME" work
pgrep_x_stub 202 203
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "two-match: rc 5" "$rc" "5"
check "two-match: kill never called" "$(cat "$CALLS")" ""

# --- from here: exactly one match --------------------------------------------
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 210 claude -n "$SESSION_NAME" work
pgrep_x_stub 210

# --- 6. 1 match, 0 worktree paths ------------------------------------------------
mkdoc "- 10:00 WRAPPED - done"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "no-worktree: rc 0" "$rc" "0"
calls6="$(cat "$CALLS")"
exact_count "no-worktree: kill called exactly once with the matched pid" "$calls6" "kill -TERM 210" "1"
not_contains "no-worktree: clean.sh not called" "$calls6" "clean.sh"
check "no-worktree: exactly two calls logged (subtree check + kill, no other pid signaled)" "$(wc -l < "$CALLS" | tr -d ' ')" "2"

# removing the successful-close manifest update must fail this.
fleet_manifest="$W/fleet.json"
bash "$HERE/fleet-manifest.sh" add "$fleet_manifest" --lane native "$DOC" "$W/HIMMEL-9-N2-other.md"
rc=0; out=$(run --fleet "$fleet_manifest" "$DOC" 2>&1) || rc=$?
check 'fleet: successful no-worktree close returns zero' 0 "$rc"
check 'fleet: close removes only its own doc' "$W/HIMMEL-9-N2-other.md" "$(jq -r '.workers[].doc' "$fleet_manifest")"
bash "$HERE/fleet-manifest.sh" add "$fleet_manifest" --lane native "$DOC"
fleet_before="$(cat "$fleet_manifest")"
mkdoc '- 10:00 LIVE - not wrapped'
rc=0; out=$(run --fleet "$fleet_manifest" "$DOC" 2>&1) || rc=$?
check 'fleet: refused close preserves status' 4 "$rc"
check 'fleet: refused close keeps manifest unchanged' "$fleet_before" "$(cat "$fleet_manifest")"
mkdoc '- 10:00 WRAPPED - done'
rc=0; out=$(CWL_KILL_FAIL=1 run --fleet "$fleet_manifest" "$DOC" 2>&1) || rc=$?
check 'fleet: failed signal preserves status' 1 "$rc"
check 'fleet: failed signal keeps manifest unchanged' "$fleet_before" "$(cat "$fleet_manifest")"

bash "$HERE/fleet-manifest.sh" add "$fleet_manifest" --lane native "$DOC"
mkdoc '- 10:00 WRAPPED - done' "worktree: \`$WT/.claude/worktrees/demo\`"
reset_calls
rc=0; out=$(CWL_CLEAN_MODE=fail run --fleet "$fleet_manifest" "$DOC" 2>&1) || rc=$?
check 'fleet: a close with a worktree returns zero' 0 "$rc"
check 'fleet: a close with a worktree retires its doc' false "$(jq --arg d "$DOC" 'any(.workers[]; .doc == $d)' "$fleet_manifest")"
not_contains 'fleet: the close itself runs no prune' "$(cat "$CALLS")" "clean.sh"
printf '%s\n' 'invalid manifest' > "$fleet_manifest"
mkdoc '- 10:00 WRAPPED - done'
rc=0; out=$(run --fleet "$fleet_manifest" "$DOC" 2>&1) || rc=$?
check 'fleet: update failure returns nonzero after close' 1 "$rc"
contains 'fleet: update failure reports session already closed' "$out" 'session closed but fleet manifest update failed'
check 'fleet: invalid manifest never overwritten' 'invalid manifest' "$(cat "$fleet_manifest")"
rc=0; run --fleet >/dev/null 2>&1 || rc=$?
check 'fleet: missing flag value refuses' 2 "$rc"

# --- 7. 1 match, 2 worktree paths -------------------------------------------------
mkdoc "- 10:00 WRAPPED - done" "worktree: \`$WT/.claude/worktrees/demo\`" "worktree: \`$W/wt/.claude/worktrees/other\`"
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
check "two-worktree: rc 0" "$rc" "0"
not_contains "two-worktree: clean.sh not called" "$(cat "$CALLS")" "clean.sh"
sweep_now; mkcmdline 210 claude -n "$SESSION_NAME" work
check "two-worktree: the sweep skips the prune, never guessing" "$(rec_field prune)" "skipped:worktrees=2"
not_contains "two-worktree: the sweep calls no clean.sh" "$(cat "$CALLS")" "clean.sh"

# --- 8. 1 match, 1 worktree, NO MERGED/READY line in the doc (
# the doc's own bullets do not gate the prune) -------------------------------
mkdoc "- 10:00 WRAPPED - done" "worktree: \`$WT/.claude/worktrees/demo\`"
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
check "no-pr-line: rc 0" "$rc" "0"
sweep_now; mkcmdline 210 claude -n "$SESSION_NAME" work
check "no-pr-line: the sweep runs clean.sh --only <wt> --only-allow-unmerged --pr-cache anyway" "$(prune_calls "$WT/.claude/worktrees/demo")" "1"

# --- 8b. an adopter worker's worktree is registered in the adopter's repo, so the
# record names that repo and the prune runs from it, never from the close's cwd ----
ADOPTER="$W/adopter-repo"; ADOPTER_WT="$ADOPTER/.claude/worktrees/feat+demo"
mkdir -p "$ADOPTER_WT"
mkdoc "- 10:00 WRAPPED - done" "worktree: \`$ADOPTER_WT\`"
reset_calls
export CLEAN_CWD_LOG="$W/clean-cwd.log"; : > "$CLEAN_CWD_LOG"
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
check "adopter-worktree: rc 0" "$rc" "0"
check "adopter-worktree: the record's repo is the repo that owns the worktree" "$(rec_field repo)" "$ADOPTER"
sweep_now; mkcmdline 210 claude -n "$SESSION_NAME" work
check "adopter-worktree: clean.sh runs in the repo that owns the worktree" "$(tail -n 1 "$CLEAN_CWD_LOG")" "$ADOPTER"
check "adopter-worktree: clean.sh still gets --only <wt>" "$(prune_calls "$ADOPTER_WT")" "1"

# --- 8c. an adopter checkout that itself sits under a .claude/worktrees/ dir: the repo is the LAST
# worktrees component's parent; an inherited GIT_DIR must not redirect the record or the prune ----
NESTED="$W/outer/.claude/worktrees/adopter-in-wt"; NESTED_WT="$NESTED/.claude/worktrees/feat+demo"
mkdir -p "$NESTED_WT"
mkdoc "- 10:00 WRAPPED - done" "worktree: \`$NESTED_WT\`"
reset_calls
export CLEAN_GITDIR_LOG="$W/clean-gitdir.log"; : > "$CLEAN_GITDIR_LOG"; : > "$CLEAN_CWD_LOG"
rc=0; out=$(GIT_DIR="$W/not-a-git-dir" CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
check "nested-adopter: rc 0" "$rc" "0"
check "nested-adopter: the record's repo is the adopter, not the outer repo" "$(rec_field repo)" "$NESTED"
GIT_DIR="$W/not-a-git-dir" sweep_now; mkcmdline 210 claude -n "$SESSION_NAME" work
check "nested-adopter: clean.sh runs in the adopter, not the outer repo" "$(tail -n 1 "$CLEAN_CWD_LOG")" "$NESTED"
check "nested-adopter: an inherited GIT_DIR does not reach clean.sh" "$(tail -n 1 "$CLEAN_GITDIR_LOG")" "unset"

for pm in not-candidate:done:kept partial:failed:failed gutted:failed:failed unregistered:failed:failed fail:failed:failed ok:done:pruned; do
    mode="${pm%%:*}"; want_dir="${pm#*:}"; want_dir="${want_dir%%:*}"; want_prune="${pm##*:}"
    mkdoc "- 10:00 WRAPPED - done" "worktree: \`$WT/.claude/worktrees/demo\`"
    reset_calls
    rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
    check "prune $mode: the close returns 0" "$rc" "0"
    CWL_CLEAN_MODE="$mode" sweep_now; mkcmdline 210 claude -n "$SESSION_NAME" work
    check "prune $mode: the record lands in $want_dir/" "$(rec_where)" "$want_dir"
    check "prune $mode: prune=$want_prune" "$(rec_field prune)" "$want_prune"
    [ "$want_dir" != failed ] || contains "prune $mode: PRUNE-FAILED is logged" "$(cat "$W/sweep.out")" "close-sweep: PRUNE-FAILED $WT/.claude/worktrees/demo"
done

# --- 9e. the worktree is already gone (unregistered AND absent on disk) ---------
rmdir "$WT/.claude/worktrees/demo"
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
check "already-gone: rc 0 (nothing left to prune)" "$rc" "0"
CWL_CLEAN_MODE="unregistered" sweep_now; mkcmdline 210 claude -n "$SESSION_NAME" work
check "already-gone: the sweep records it gone, in done/" "$(rec_where)/$(rec_field prune)" "done/gone"
mkdir -p "$WT/.claude/worktrees/demo"

# --- 10. clean success path ----------------------------------------------------
mkdoc "- 10:00 WRAPPED - done" "worktree: \`$WT/.claude/worktrees/demo\`"
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
check "clean-success: rc 0" "$rc" "0"
calls="$(cat "$CALLS")"
exact_count "clean-success: kill called exactly once with the matched pid" "$calls" "kill -TERM 210" "1"
check "clean-success: exactly 2 calls logged (subtree check + kill: the close prunes nothing itself)" "$(wc -l < "$CALLS" | tr -d ' ')" "2"
mkipj
CWL_IPJSON="$IPJ" sweep_now; mkcmdline 210 claude -n "$SESSION_NAME" work
check "clean-success: the sweep calls clean.sh exactly once with --only-allow-unmerged --pr-cache" "$(prune_calls "$WT/.claude/worktrees/demo")" "1"
check "plugin entries: the pruned worktree's project and local entries are gone, every plugin, and only the user entry with that path stays" "$(ipj_demo)/$(jq -r '[.plugins[][] | select((.projectPath // "") | endswith("/worktrees/demo")) | .scope] | join(",")' "$IPJ")" "1/user"
check "plugin entries: another worktree's entry and the primary checkout's entry stay" "$(jq -r '[.plugins["a@himmel"][] | select(.scope == "project") | .projectPath] | join(",")' "$IPJ")" "$WT/.claude/worktrees/other,$WT"
check "plugin entries: a plugin left with no entry stays as an empty list" "$(jq -c '.plugins["b@himmel"]' "$IPJ")" "[]"

# --- 11. clean.sh reports in-use ------------------------------------------------
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
mkipj
CWL_CLEAN_MODE="in-use" CWL_IPJSON="$IPJ" sweep_now; mkcmdline 210 claude -n "$SESSION_NAME" work
check "clean-in-use: kept in done/ (non-fatal)" "$(rec_where)/$(rec_field prune)" "done/kept"
check "plugin entries: a worktree the sweep keeps keeps its entries" "$(ipj_demo)" "4"
check "clean-in-use: retried a bounded 3 times after the first pass (4 calls)" "$(prune_calls "$WT/.claude/worktrees/demo")" "4"

# --- 11b. in use at first, free on the retry ----------------------
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
CWL_CLEAN_MODE="in-use-once" sweep_now; mkcmdline 210 claude -n "$SESSION_NAME" work
check "clean-in-use-once: pruned on the second call, no more retries" "$(prune_calls "$WT/.claude/worktrees/demo")" "2"
check "clean-in-use-once: the record says pruned" "$(rec_field prune)" "pruned"
check "plugin entries: a sweep whose registry file is absent creates none" "$([ -e "$W/no-such-installed_plugins.json" ] && echo yes || echo no)" "no"

# --- 13. wrap-subtree-check.sh reports WITHHELD -------------
mkdoc "- 10:00 WRAPPED - done" "worktree: \`$WT/.claude/worktrees/demo\`"
reset_calls
rc=0; out=$(CWL_SUBTREE_MODE="withheld" run "$DOC" 2>&1) || rc=$?
check "subtree-withheld: rc 6" "$rc" "6"
calls13="$(cat "$CALLS")"
exact_count "subtree-withheld: wrap-subtree-check.sh called exactly once with the matched pid" "$calls13" "wrap-subtree-check.sh 210" "1"
not_contains "subtree-withheld: kill never called" "$calls13" "kill -TERM"
not_contains "subtree-withheld: clean.sh never called" "$calls13" "clean.sh"
contains "subtree-withheld: names the refusal" "$out" "did not report CLOSABLE"

# --- 14. the TERM signal itself fails ---------------------------------------------
mkdoc "- 10:00 WRAPPED - done"
reset_calls
rc=0; out=$(CWL_KILL_FAIL="1" run "$DOC" 2>&1) || rc=$?
check "kill-fail: rc 1" "$rc" "1"
not_contains "kill-fail: clean.sh not called" "$(cat "$CALLS")" "clean.sh"
not_contains "kill-fail: never claims it sent TERM" "$out" "sent TERM"
check "kill-fail: no close record queued" "$(rec_json)" ""

for slow in clean reap digest sweep; do
    printf '#!/usr/bin/env bash\nsleep 10\n[ -d %q ] && : > %q\necho digest=ok\n' "$W" "$W/marker.$slow" > "$W/bin/slow-$slow.sh"
    chmod +x "$W/bin/slow-$slow.sh"
done
mkdoc "- 10:00 WRAPPED - done" "worktree: \`$WT/.claude/worktrees/demo\`" "- 09:50 READY 41 $(printf 'a%.0s' $(seq 1 40)) GREEN"
reset_calls
t0=$(date +%s%N) # gnu-ok: the chief kit is Linux-only (see the platform guard)
rc=0; out=$(CLEAN_STUB="$W/bin/slow-clean.sh" CWL_REAP_BIN="$W/bin/slow-reap.sh" WORKER_SESSION_DIGEST_STEP_BIN="$W/bin/slow-digest.sh" \
    CWL_SWEEP_BIN="$W/bin/slow-sweep.sh" CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
ms=$(( ($(date +%s%N) - t0) / 1000000 )) # gnu-ok: the chief kit is Linux-only
check "DoD 1: a wrapped worker with a merged PR closes with rc 0" "$rc" "0"
if [ "$ms" -lt 3000 ]; then echo "ok - DoD 1: the close returned in ${ms} ms (under 3 s)"; else echo "FAIL - DoD 1: the close took ${ms} ms (3 s or more)"; fails=$((fails+1)); fi
check "DoD 1: no helper marker exists when the close returns" "$(count_glob "$W" 'marker.*')" "0"
mkcmdline 210 claude -n "$SESSION_NAME" work

mkdoc "- 10:00 WRAPPED - done" "worktree: \`$WT/.claude/worktrees/demo\`" "- 09:50 READY 41 $(printf 'a%.0s' $(seq 1 40)) GREEN"
reset_calls
rc=0; out=$(CWL_PR_VIEW_FAIL=1 run "$DOC" 2>&1) || rc=$?
check "no GitHub call: the close returns 0" "$rc" "0"
contains "no GitHub call: the close queued its record" "$out" "sweep=queued $SWEEP_STATE/pending/"
check "no GitHub call: neither GH_BIN nor a gh on PATH was called" "$(grep -c '^gh ' "$CALLS")" "0"

SID_REC=4670c3a0-0000-4000-8000-0000000000c1
mkdir -p "$W/sessions"; printf '{"pid":210,"sessionId":"%s"}\n' "$SID_REC" > "$W/sessions/210.json"
printf '210 (claude) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 98765 0 0\n' > "$W/proc/210/stat"
mkdoc "- 10:00 WRAPPED - done" "worktree: \`$WT/.claude/worktrees/demo\`"
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
check "record written: rc 0" "$rc" "0"
check "record written: exactly one record in pending/" "$(count_glob "$SWEEP_STATE/pending" '*.json')" "1"
contains "record written: the close names it" "$out" "sweep=queued $(rec_json)"
check "record written: its name carries the epoch, label and pid (two chiefs closing one label in a second never collide)" "$(basename "$(rec_json)" | grep -cE '^[0-9]+-N1-210\.json$')" "1"
check "record written: doc" "$(rec_field doc)" "$DOC"
check "record written: label" "$(rec_field label)" "N1"
check "record written: pid" "$(rec_field pid)" "210"
check "record written: proc_start read before the TERM" "$(rec_field proc_start)" "98765"
check "record written: session id from sessions/<pid>.json" "$(rec_field sid)" "$SID_REC"
check "record written: worktrees" "$(rec_field worktrees)" "$WT/.claude/worktrees/demo"
check "record written: repo" "$(rec_field repo)" "$WT"
check "record written: no predecessor, no named successor" "$(rec_field predecessor)/$(rec_field named_successor)" "0/"
contains "record written: names carry the session name" "$(rec_field names)" "$SESSION_NAME"
check "record written: projects_dir" "$(rec_field projects_dir)" "$W/no-such-projects-dir"
check "record written: closed_at is now" "$(( $(date +%s) - $(rec_field closed_at) < 30 ))" "1"
check "record written: sweeps_seen 0" "$(rec_field sweeps_seen)" "0"
check "record written: nothing left in pending/.tmp" "$(find "$SWEEP_STATE/pending/.tmp" -type f | wc -l | tr -d ' ')" "0"
rm -f "$W/sessions/210.json" "$W/proc/210/stat"
mkcmdline 210 claude -n "$SESSION_NAME" work
reset_calls
rc=0; out=$(CWL_SWEEP_STATE="/proc/no-such-dir/state" run "$DOC" 2>&1) || rc=$?
check "record written: a failed record write still exits 0" "$rc" "0"
contains "record written: a failed record write prints the WARN" "$out" "close-wrapped-worker: WARN cannot queue the close sweep record"
exact_count "record written: the TERM was still sent" "$(cat "$CALLS")" "kill -TERM 210" "1"

mkdir -p "$W/mvfail"; printf '#!/usr/bin/env bash\nexit 1\n' > "$W/mvfail/mv"; chmod +x "$W/mvfail/mv"
reset_calls
rc=0; out=$(PATH="$W/mvfail:$PATH" run "$DOC" 2>&1) || rc=$?
check "record write is atomic: rc 0" "$rc" "0"
contains "record write is atomic: the WARN" "$out" "WARN cannot queue the close sweep record"
check "record write is atomic: no .json file in pending/" "$(find "$SWEEP_STATE/pending" -name '*.json' 2>/dev/null | wc -l | tr -d ' ')" "0"
check "record write is atomic: no partial file left in pending/.tmp" "$(find "$SWEEP_STATE/pending/.tmp" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
not_contains "record write is atomic: no sweep=queued line" "$out" "sweep=queued"

RR="$W/adopter-git"; mkdir -p "$RR"
git -C "$RR" init -q -b main
git -C "$RR" -c user.email=t@t -c user.name=t -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m base
git -C "$RR" worktree add -q "$RR/.claude/worktrees/feat+x" -b feat-x >/dev/null 2>&1
mkdoc "- 10:00 WRAPPED - done" "worktree: \`$RR/.claude/worktrees/feat+x\`"
reset_calls
rc=0; out=$(cd "$HERE" && run "$DOC" 2>&1) || rc=$?
check "record repo: rc 0" "$rc" "0"
check "record repo: an adopter worktree's record names the adopter's top level" "$(rec_field repo)" "$(cd "$RR" && pwd -P)"
mkdoc "- 10:00 WRAPPED - done" "worktree: \`$W/gone-repo/.claude/worktrees/x\`"
reset_calls
rc=0; out=$(cd "$HERE" && run "$DOC" 2>&1) || rc=$?
check "record repo: a worktree whose repo is gone gives an empty repo, never the cwd" "$(rec_field repo)" ""
mkdoc "- 10:00 WRAPPED - done" "worktree: \`$RR/.claude/worktrees/gone-wt\`"
printf '{"version":2,"plugins":{"a@himmel":[{"scope":"user","installPath":"/c/a"},{"scope":"project","projectPath":"%s","installPath":"/c/a"}]}}\n' "$RR/.claude/worktrees/gone-wt" > "$IPJ"
reset_calls
rc=0; out=$(cd "$HERE" && CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
CWL_IPJSON="$IPJ" sweep_now; mkcmdline 210 claude -n "$SESSION_NAME" work
check "plugin entries: a worktree already gone is recorded gone and its entry is dropped" "$(rec_field prune)/$(jq '.plugins["a@himmel"] | length' "$IPJ")" "gone/1"
LR="$W/locked-repo"; mkdir -p "$LR/.claude/worktrees" || exit 2
mkdoc "- 10:00 WRAPPED - done" "worktree: \`$LR/.claude/worktrees/hidden\`"
printf '{"version":2,"plugins":{"a@himmel":[{"scope":"user","installPath":"/c/a"},{"scope":"project","projectPath":"%s","installPath":"/c/a"}]}}\n' "$LR/.claude/worktrees/hidden" > "$IPJ"
chmod 000 "$LR/.claude/worktrees"
if [ -x "$LR/.claude/worktrees" ]; then
    echo "SKIP - plugin entries: this user can search a mode-000 folder, so the unreadable-parent case cannot be built"
else
    reset_calls
    rc=0; out=$(cd "$HERE" && CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
    CWL_IPJSON="$IPJ" sweep_now; mkcmdline 210 claude -n "$SESSION_NAME" work
    check "plugin entries: a worktree behind a folder the sweep cannot search keeps its entry" "$(jq '.plugins["a@himmel"] | length' "$IPJ")" "2"
fi
chmod 700 "$LR/.claude/worktrees"

MS_SID=4670c3a0-0000-4000-8000-0000000000c2
MS_PROJ="$W/ms-projects"; mkdir -p "$MS_PROJ/-p"
printf '%s\n' "{\"customTitle\":\"$SESSION_NAME\",\"cwd\":\"$W\"}" > "$MS_PROJ/-p/$MS_SID.jsonl"
rm -f "$W/sessions/210.json"
mkdoc "- 10:00 WRAPPED - done"
reset_calls
rc=0; out=$(CWL_PROJECTS_DIR="$MS_PROJ" run "$DOC" 2>&1) || rc=$?
check "missing sessions file still closes: rc 0" "$rc" "0"
contains "missing sessions file still closes: live-subagents gets the transcript's session id" "$(cat "$CALLS.lsa")" "--session $MS_SID"
exact_count "missing sessions file still closes: the TERM is sent" "$(cat "$CALLS")" "kill -TERM 210" "1"
check "missing sessions file still closes: the record's sid is that id" "$(rec_field sid)" "$MS_SID"
check "missing sessions file still closes: the record carries that transcript" "$(rec_field transcript)" "$MS_PROJ/-p/$MS_SID.jsonl"

# shellcheck disable=SC2016  # the stub body expands when the stub runs
printf '#!/usr/bin/env bash\necho "close-sweep $*" >> "$CALLS_LOG.sweep"\nsleep 5\n' > "$W/bin/sweep-sleeps.sh"; chmod +x "$W/bin/sweep-sleeps.sh"
bash "$HERE/fleet-manifest.sh" add "$W/detach-fleet.json" --lane native "$DOC"
reset_calls
t0=$(date +%s%N) # gnu-ok: the chief kit is Linux-only (see the platform guard)
rc=0; out=$(CWL_SWEEP_BIN="$W/bin/sweep-sleeps.sh" run --fleet "$W/detach-fleet.json" "$DOC" 2>&1) || rc=$?
ms=$(( ($(date +%s%N) - t0) / 1000000 )) # gnu-ok: the chief kit is Linux-only
check "sweep started detached: rc 0" "$rc" "0"
if [ "$ms" -lt 3000 ]; then echo "ok - sweep started detached: the close did not wait for the 5 s sweep (${ms} ms)"; else echo "FAIL - sweep started detached: the close waited ${ms} ms"; fails=$((fails+1)); fi
wait_for "$CALLS.sweep" "close-sweep --drain"
check "sweep started detached: the sweep was called once with --drain" "$(cat "$CALLS.sweep")" "close-sweep --drain"
contains "sweep started detached: sweep=queued is printed" "$out" "sweep=queued $SWEEP_STATE/pending/"
check "sweep started detached: then the manifest entry was retired" "$(jq -r '.workers | length' "$W/detach-fleet.json")" "0"

# --- caller's flock is free when the close returns: the detached sweep holds none of
# the caller's descriptors (the waiter runs closes holding a lock on fd 9). The sweep
# re-opens fd 9 for its own lock, so a lock on fd 7 is what shows an inherited leak ---
# shellcheck disable=SC2016  # the stub body expands when the stub runs
printf '#!/usr/bin/env bash\necho "digest $*" >> "$CALLS_LOG.digest"\necho digest=ok\n' > "$W/bin/digest-logs.sh"; chmod +x "$W/bin/digest-logs.sh"
PAUSE="$W/sweep.pause"; : > "$PAUSE"; rm -f "$PAUSE.blocked"
reset_calls; : > "$CALLS.digest"
(
    exec 9> "$W/caller.lock" 7> "$W/caller7.lock"
    flock 9 # prim-ok: the suite plays the waiter, which holds its lock on fd 9 across the close
    flock 7 # prim-ok: and a second lock on another inherited descriptor
    CWL_SWEEP_BIN="" CLOSE_SWEEP_TEST_PAUSE_FILE="$PAUSE" CLOSE_SWEEP_PID_WAIT=0 WORKTREE_SH_BIN="$WTSH_STUB" \
        WORKER_SESSION_DIGEST_STEP_BIN="$W/bin/digest-logs.sh" CWL_KILL_REMOVES_PROC=1 run "$DOC" > /dev/null 2>&1
)
wait_file "$PAUSE.blocked"
check "caller's flock: the real sweep is running, blocked on the pause file" "$([ -e "$PAUSE.blocked" ] && echo blocked)" "blocked"
rc=0; flock -n "$W/caller.lock" true || rc=$? # prim-ok: a second process retakes the caller's lock
check "caller's flock is free when the close returns" "$rc" "0"
rc=0; flock -n "$W/caller7.lock" true || rc=$? # prim-ok: a second process retakes the caller's other lock
check "caller's flock on fd 7 is free when the close returns" "$rc" "0"
rm -f "$PAUSE"
wait_file "$SWEEP_STATE/last"
mkcmdline 210 claude -n "$SESSION_NAME" work

mkdoc "- 10:00 WRAPPED - done" "worktree: \`$WT/.claude/worktrees/demo\`"
reset_calls; : > "$CALLS.digest"
rc=0; out=$(CWL_SWEEP_BIN="" CLOSE_SWEEP_PID_WAIT=0 WORKTREE_SH_BIN="$WTSH_STUB" \
    WORKER_SESSION_DIGEST_STEP_BIN="$W/bin/digest-logs.sh" CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
check "real sweep, no stub: rc 0" "$rc" "0"
wait_file "$SWEEP_STATE/last"
check "real sweep, no stub: within 30 s the record is in done/" "$(rec_where)" "done"
check "real sweep, no stub: the digest helper logged one call" "$(grep -c . "$CALLS.digest")" "1"
check "real sweep, no stub: the sweep pruned through clean.sh" "$(prune_calls "$WT/.claude/worktrees/demo")" "1"
mkcmdline 210 claude -n "$SESSION_NAME" work

# --- 15: the session-note capture, from the sweep -----------
# With no sessions/<pid>.json, the close resolves the ONE matching worker's transcript
# (a customTitle grep over CLOSE_WRAPPED_WORKER_PROJECTS_DIR) into its record, and the
# sweep feeds it to the REAL end-session-wiki.sh hook, which writes a session note into
# a scratch vault. This exercises the real hook end-to-end, never a stub, so the
# assertion is the artifact (a note file), not a logged call. Cases 19 to 23 check the
# resolution itself through the record's transcript.
REAL_ESW="$HERE/../../hooks/end-session-wiki.sh"
[ -r "$REAL_ESW" ] || { echo "FAIL - sweep-capture: real hook not found at $REAL_ESW"; fails=$((fails+1)); }

ESW_SB="$W/esw-sb"
mkdir -p "$ESW_SB/vault" "$ESW_SB/proj" "$ESW_SB/home"
PROJDIR="$W/esw-projects"
mkdir -p "$PROJDIR"
TRANSCRIPT="$PROJDIR/sess-abc123.jsonl"
{
    printf '%s\n' "{\"customTitle\":\"$SESSION_NAME\",\"cwd\":\"$ESW_SB/proj\",\"timestamp\":\"2026-06-17T00:00:00Z\"}"
    printf '%s\n' "{\"timestamp\":\"2026-06-17T00:00:00Z\",\"cwd\":\"$ESW_SB/proj\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"line one\\nline two\"}]}}"
} > "$TRANSCRIPT"

mkdoc "- 10:00 WRAPPED - done"
reset_calls
rc=0
out=$(HOME="$ESW_SB/home" LUNA_VAULT_PATH="$ESW_SB/vault" OBSIDIAN_API_KEY="" \
    CLAUDE_PROJECT_DIR="$ESW_SB/proj" OSTYPE="linux-gnu" OS="" \
    CWL_ESW_BIN="$REAL_ESW" CWL_PROJECTS_DIR="$PROJDIR" \
    run "$DOC" 2>&1) || rc=$?
check "sweep-capture: rc 0" "$rc" "0"
exact_count "sweep-capture: kill called exactly once" "$(cat "$CALLS")" "kill -TERM 210" "1"
check "sweep-capture: the close itself writes no session note" "$(find "$ESW_SB/vault/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')" "0"
check "sweep-capture: the record carries the one resolved transcript" "$(rec_field transcript)" "$TRANSCRIPT"
HOME="$ESW_SB/home" LUNA_VAULT_PATH="$ESW_SB/vault" OBSIDIAN_API_KEY="" \
    CLAUDE_PROJECT_DIR="$ESW_SB/proj" OSTYPE="linux-gnu" OS="" CWL_ESW_BIN="$REAL_ESW" sweep_now
note_count=$(find "$ESW_SB/vault/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')
check "sweep-capture: exactly one session note written by the sweep" "$note_count" "1"
check "sweep-capture: the record says capture=ok" "$(rec_field capture)" "ok"

# --- 16: ambiguous transcript match (0 candidates) skips the capture, never
# guesses, and still closes normally.
ESW_SB2="$W/esw-sb2"
mkdir -p "$ESW_SB2/vault" "$ESW_SB2/proj" "$ESW_SB2/home"
EMPTY_PROJDIR="$W/esw-projects-empty"
mkdir -p "$EMPTY_PROJDIR"
mkdoc "- 10:00 WRAPPED - done"
reset_calls
rc=0
out=$(HOME="$ESW_SB2/home" LUNA_VAULT_PATH="$ESW_SB2/vault" OBSIDIAN_API_KEY="" \
    CLAUDE_PROJECT_DIR="$ESW_SB2/proj" OSTYPE="linux-gnu" OS="" \
    CWL_ESW_BIN="$REAL_ESW" CWL_PROJECTS_DIR="$EMPTY_PROJDIR" \
    run "$DOC" 2>&1) || rc=$?
check "no-transcript-match: rc 0 (still closes)" "$rc" "0"
contains "no-transcript-match: says it cannot resolve unambiguously" "$out" "cannot resolve unambiguously"
exact_count "no-transcript-match: kill still called exactly once" "$(cat "$CALLS")" "kill -TERM 210" "1"

# --- 16b: --check signals nothing and writes nothing -----------------------
# Same fixture as case 15 (a transcript that WOULD yield a session note): an
# idle WRAPPED session gets SAFE-TO-CLOSE, rc 0, no kill, no note, no clean.sh.
mkdoc "- 10:00 WRAPPED - done"
reset_calls
rm -rf "$ESW_SB/vault/sessions"
rc=0
out=$(HOME="$ESW_SB/home" LUNA_VAULT_PATH="$ESW_SB/vault" OBSIDIAN_API_KEY="" \
    CLAUDE_PROJECT_DIR="$ESW_SB/proj" OSTYPE="linux-gnu" OS="" \
    CWL_ESW_BIN="$REAL_ESW" CWL_PROJECTS_DIR="$PROJDIR" \
    run --check "$DOC" 2>&1) || rc=$?
check "check-idle: rc 0" "$rc" "0"
contains "check-idle: prints SAFE-TO-CLOSE" "$out" "SAFE-TO-CLOSE"
not_contains "check-idle: kill never called" "$(cat "$CALLS")" "kill"
not_contains "check-idle: clean.sh never called" "$(cat "$CALLS")" "clean.sh"
check "check-idle: no session note written" "$(find "$ESW_SB/vault/sessions" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
check "check-idle: no tmp-reap" "$(cat "$CALLS.reap")" ""
check "check-idle: no close record queued" "$(rec_json)" ""
reset_calls
rc=0; out=$(run --check --chief "$DOC" 2>&1) || rc=$?
check "check-chief-idle: rc 0" "$rc" "0"
contains "check-chief-idle: prints SAFE-TO-CLOSE" "$out" "SAFE-TO-CLOSE"
not_contains "check-chief-idle: kill never called" "$(cat "$CALLS")" "kill"

# a live non-harness child (the subtree check says WITHHELD) -> rc 6 like a real close
reset_calls
rc=0; out=$(CWL_SUBTREE_MODE="withheld" run --check "$DOC" 2>&1) || rc=$?
check "check-withheld: rc 6 (identical to a real close)" "$rc" "6"
contains "check-withheld: names what is still running" "$out" "WITHHELD: 1 process(es) still alive"
not_contains "check-withheld: never says SAFE-TO-CLOSE" "$out" "SAFE-TO-CLOSE"
not_contains "check-withheld: kill never called" "$(cat "$CALLS")" "kill"

# the pre-close refusals keep their codes under --check
mkdoc "- 10:00 LIVE - still going"
rc=0; run --check "$DOC" >/dev/null 2>&1 || rc=$?
check "check-not-wrapped: rc 4" "$rc" "4"
mkdoc "- 10:00 WRAPPED - done"

# --- 17: a colon-suffixed `WRAPPED:` marker bullet (tick.sh's
# worker_tail_status already accepts this shape; close-wrapped-worker's own
# marker-bullet check must accept it too, via the shared parser).
mkdoc "- 10:00 WRAPPED: done"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "wrapped-colon: rc 0 (accepted as WRAPPED)" "$rc" "0"

# --- 17b: WRAPPED not leading the FINAL timestamped
# bullet is still accepted (a worker that reports the lock release before the
# marker word).
mkdoc "- 10:15 Released lock \`tok-123\`, appended WRAPPED, ending turn"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "wrapped-anywhere: rc 0 (accepted as WRAPPED)" "$rc" "0"

# --- 17c: control -- WRAPPED mentioned in an EARLIER
# bullet does not retroactively count once a later, non-WRAPPED bullet is the
# final timestamped one.
mkdoc "- 10:20 LIVE - still going, resumed after the earlier wrap discussion" "- 10:00 WRAPPED - done"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "wrapped-earlier-only: rc 4 (last bullet is LIVE, not WRAPPED)" "$rc" "4"

# --- 18: a live session named exactly the
# FULL doc stem (-RESUME and date intact), as the chief launches workers this
# shift, must match as this worker's one live session.
rm -rf "$W/proc"; mkdir -p "$W/proc"
FULL_STEM="$(basename "$DOC" .md)"
mkcmdline 220 claude -n "$FULL_STEM" work
pgrep_x_stub 220
mkdoc "- 10:00 WRAPPED - done"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "full-stem-session: rc 0 (matched)" "$rc" "0"
exact_count "full-stem-session: kill called exactly once with the matched pid" "$(cat "$CALLS")" "kill -TERM 220" "1"
# restore the undated-session fixture other cases below assume
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 210 claude -n "$SESSION_NAME" work
pgrep_x_stub 210

# --- 19: the transcript resolution must not read a STALE
# transcript that happens to share a customTitle-bearing decoy line but is
# from a prior day (mtime-scoped: only today's files are searched). A stale
# decoy alongside the real, fresh transcript must still resolve to exactly
# the fresh one, not refuse as ambiguous.
ESW_SB3="$W/esw-sb3"
mkdir -p "$ESW_SB3/vault" "$ESW_SB3/proj" "$ESW_SB3/home"
PROJDIR3="$W/esw-projects3"
mkdir -p "$PROJDIR3"
STALE_TRANSCRIPT="$PROJDIR3/sess-stale.jsonl"
printf '%s\n' "{\"customTitle\":\"$SESSION_NAME\",\"cwd\":\"$ESW_SB3/proj\",\"timestamp\":\"2020-01-01T00:00:00Z\"}" > "$STALE_TRANSCRIPT"
age_file "$STALE_TRANSCRIPT" 10
FRESH_TRANSCRIPT="$PROJDIR3/sess-fresh.jsonl"
{
    printf '%s\n' "{\"customTitle\":\"$SESSION_NAME\",\"cwd\":\"$ESW_SB3/proj\",\"timestamp\":\"2026-06-17T00:00:00Z\"}"
    printf '%s\n' "{\"timestamp\":\"2026-06-17T00:00:00Z\",\"cwd\":\"$ESW_SB3/proj\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"line one\\nline two\"}]}}"
} > "$FRESH_TRANSCRIPT"
mkdoc "- 10:00 WRAPPED - done"
reset_calls
rc=0
out=$(HOME="$ESW_SB3/home" LUNA_VAULT_PATH="$ESW_SB3/vault" OBSIDIAN_API_KEY="" \
    CLAUDE_PROJECT_DIR="$ESW_SB3/proj" OSTYPE="linux-gnu" OS="" \
    CWL_ESW_BIN="$REAL_ESW" CWL_PROJECTS_DIR="$PROJDIR3" \
    run "$DOC" 2>&1) || rc=$?
check "mtime-scoped-capture: rc 0 (still closes)" "$rc" "0"
check "mtime-scoped-capture: the record carries the fresh transcript (stale decoy excluded, not ambiguous)" "$(rec_field transcript)" "$FRESH_TRANSCRIPT"

# --- 20: timing guard -- a projects dir with many STALE, large
# decoy transcripts (simulating scale) plus one fresh, large transcript whose
# customTitle match sits within the head window and is followed by megabytes
# of padding. The fix must not open every byte of every file: this is a
# best-effort wall-clock bound (sandbox timing is inherently noisy), backed
# by the real proof -- correctness despite the decoys (exactly one note).
PROJDIR4="$W/esw-projects4"
mkdir -p "$PROJDIR4"
for i in $(seq 1 10); do
    stale="$PROJDIR4/stale-$i.jsonl"
    yes '{"customTitle":"not-this-worker","timestamp":"2020-01-01T00:00:00Z"}' 2>/dev/null | head -c 300000 > "$stale" || true
    age_file "$stale" 30
done
ESW_SB4="$W/esw-sb4"
mkdir -p "$ESW_SB4/vault" "$ESW_SB4/proj" "$ESW_SB4/home"
FRESH4="$PROJDIR4/sess-fresh.jsonl"
{
    printf '%s\n' "{\"customTitle\":\"$SESSION_NAME\",\"cwd\":\"$ESW_SB4/proj\",\"timestamp\":\"2026-06-17T00:00:00Z\"}"
    printf '%s\n' "{\"timestamp\":\"2026-06-17T00:00:00Z\",\"cwd\":\"$ESW_SB4/proj\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"line one\"}]}}"
    yes '{"padding":"xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}' 2>/dev/null | head -c 1000000 || true
} > "$FRESH4"
# the `|| true` above only absorbs `yes`'s SIGPIPE; assert the fixtures were
# genuinely generated, else this case passes without exercising scale.
fixture_ok=yes
[ "$(wc -c < "$FRESH4")" -ge 1000000 ] || fixture_ok=no
for stale in "$PROJDIR4"/stale-*.jsonl; do
    [ -s "$stale" ] || fixture_ok=no
done
check "timing-guard: padded fresh transcript (>=1MB) and stale decoys generated" "$fixture_ok" "yes"
mkdoc "- 10:00 WRAPPED - done"
reset_calls
start_ts=$(date +%s)
rc=0
out=$(HOME="$ESW_SB4/home" LUNA_VAULT_PATH="$ESW_SB4/vault" OBSIDIAN_API_KEY="" \
    CLAUDE_PROJECT_DIR="$ESW_SB4/proj" OSTYPE="linux-gnu" OS="" \
    CWL_ESW_BIN="$REAL_ESW" CWL_PROJECTS_DIR="$PROJDIR4" \
    run "$DOC" 2>&1) || rc=$?
end_ts=$(date +%s)
elapsed=$((end_ts - start_ts))
check "timing-guard: rc 0" "$rc" "0"
check "timing-guard: the record carries the one fresh transcript despite large/stale decoys" "$(rec_field transcript)" "$FRESH4"
if [ "$elapsed" -le 15 ]; then
    echo "ok - timing-guard: close completed in ${elapsed}s (<=15s best-effort bound)"
else
    echo "FAIL - timing-guard: close took ${elapsed}s (>15s) - mtime/head-window scoping may have regressed"
    fails=$((fails+1))
fi

# --- 21: the ONLY matching transcript is older than the
# mtime window (e.g. the chief closes a worker more than a day after it
# WRAPPED). The mtime-scoped search alone matches 0 files; the fix must fall
# back to an all-time search rather than skipping the pre-signal capture.
ESW_SB5="$W/esw-sb5"
mkdir -p "$ESW_SB5/vault" "$ESW_SB5/proj" "$ESW_SB5/home"
PROJDIR5="$W/esw-projects5"
mkdir -p "$PROJDIR5"
OLD_TRANSCRIPT="$PROJDIR5/sess-old.jsonl"
{
    printf '%s\n' "{\"customTitle\":\"$SESSION_NAME\",\"cwd\":\"$ESW_SB5/proj\",\"timestamp\":\"2020-01-01T00:00:00Z\"}"
    printf '%s\n' "{\"timestamp\":\"2020-01-01T00:00:00Z\",\"cwd\":\"$ESW_SB5/proj\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"line one\\nline two\"}]}}"
} > "$OLD_TRANSCRIPT"
age_file "$OLD_TRANSCRIPT" 10
mkdoc "- 10:00 WRAPPED - done"
reset_calls
rc=0
out=$(HOME="$ESW_SB5/home" LUNA_VAULT_PATH="$ESW_SB5/vault" OBSIDIAN_API_KEY="" \
    CLAUDE_PROJECT_DIR="$ESW_SB5/proj" OSTYPE="linux-gnu" OS="" \
    CWL_ESW_BIN="$REAL_ESW" CWL_PROJECTS_DIR="$PROJDIR5" CLOSE_WRAPPED_WORKER_MTIME_DAYS=1 \
    run "$DOC" 2>&1) || rc=$?
check "mtime-window-fallback: rc 0 (still closes)" "$rc" "0"
check "mtime-window-fallback: the record carries the old transcript (0 matches under the mtime window, found via all-time fallback)" "$(rec_field transcript)" "$OLD_TRANSCRIPT"

# --- 22: -- the mtime-scoped search is NON-empty (an unrelated, recent
# decoy transcript exists) but contains 0 MATCHES for this worker; the actual
# target transcript is older than the window. An empty-scan_files check alone
# never retries here (scan_files has the decoy in it), so this must fall back
# on 0 MATCHES, not 0 files.
ESW_SB6="$W/esw-sb6"
mkdir -p "$ESW_SB6/vault" "$ESW_SB6/proj" "$ESW_SB6/home"
PROJDIR6="$W/esw-projects6"
mkdir -p "$PROJDIR6"
DECOY_TRANSCRIPT="$PROJDIR6/sess-decoy.jsonl"
printf '%s\n' "{\"customTitle\":\"not-this-worker\",\"timestamp\":\"2026-06-17T00:00:00Z\"}" > "$DECOY_TRANSCRIPT"
OLD_TRANSCRIPT6="$PROJDIR6/sess-old.jsonl"
{
    printf '%s\n' "{\"customTitle\":\"$SESSION_NAME\",\"cwd\":\"$ESW_SB6/proj\",\"timestamp\":\"2020-01-01T00:00:00Z\"}"
    printf '%s\n' "{\"timestamp\":\"2020-01-01T00:00:00Z\",\"cwd\":\"$ESW_SB6/proj\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"line one\\nline two\"}]}}"
} > "$OLD_TRANSCRIPT6"
age_file "$OLD_TRANSCRIPT6" 10
mkdoc "- 10:00 WRAPPED - done"
reset_calls
rc=0
out=$(HOME="$ESW_SB6/home" LUNA_VAULT_PATH="$ESW_SB6/vault" OBSIDIAN_API_KEY="" \
    CLAUDE_PROJECT_DIR="$ESW_SB6/proj" OSTYPE="linux-gnu" OS="" \
    CWL_ESW_BIN="$REAL_ESW" CWL_PROJECTS_DIR="$PROJDIR6" CLOSE_WRAPPED_WORKER_MTIME_DAYS=1 \
    run "$DOC" 2>&1) || rc=$?
check "mtime-scoped-decoy-fallback: rc 0 (still closes)" "$rc" "0"
check "mtime-scoped-decoy-fallback: the record carries the old transcript (an unrelated recent decoy must not suppress the all-time retry)" "$(rec_field transcript)" "$OLD_TRANSCRIPT6"

# --- 23: -- the all-time FALLBACK pass must not apply the
# same per-file head-window truncation as the scoped pass. The transcript is
# outside the mtime window (forces the fallback) AND its customTitle line
# sits past a small test-configured head window, so a fallback that still
# truncates at that window can never find it either.
ESW_SB7="$W/esw-sb7"
mkdir -p "$ESW_SB7/vault" "$ESW_SB7/proj" "$ESW_SB7/home"
PROJDIR7="$W/esw-projects7"
mkdir -p "$PROJDIR7"
OLD_TRANSCRIPT7="$PROJDIR7/sess-old.jsonl"
{
    printf '%s\n' "{\"filler\":1}"
    printf '%s\n' "{\"filler\":2}"
    printf '%s\n' "{\"filler\":3}"
    printf '%s\n' "{\"customTitle\":\"$SESSION_NAME\",\"cwd\":\"$ESW_SB7/proj\",\"timestamp\":\"2020-01-01T00:00:00Z\"}"
    printf '%s\n' "{\"timestamp\":\"2020-01-01T00:00:00Z\",\"cwd\":\"$ESW_SB7/proj\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"line one\\nline two\"}]}}"
} > "$OLD_TRANSCRIPT7"
age_file "$OLD_TRANSCRIPT7" 10
mkdoc "- 10:00 WRAPPED - done"
reset_calls
rc=0
out=$(HOME="$ESW_SB7/home" LUNA_VAULT_PATH="$ESW_SB7/vault" OBSIDIAN_API_KEY="" \
    CLAUDE_PROJECT_DIR="$ESW_SB7/proj" OSTYPE="linux-gnu" OS="" \
    CWL_ESW_BIN="$REAL_ESW" CWL_PROJECTS_DIR="$PROJDIR7" CLOSE_WRAPPED_WORKER_MTIME_DAYS=1 \
    CLOSE_WRAPPED_WORKER_CUSTOMTITLE_HEAD=2 \
    run "$DOC" 2>&1) || rc=$?
check "fallback-head-window: rc 0 (still closes)" "$rc" "0"
check "fallback-head-window: the record carries the old transcript (customTitle past the head window is still found by the unbounded all-time fallback)" "$(rec_field transcript)" "$OLD_TRANSCRIPT7"

# --- 25: worker cost ledger ---------------------------------------
# The sweep meters the transcript the close recorded with worker-burn.sh --raw and ONE
# JSONL row lands in <handover root>/.ledger/leg-cost.jsonl. A meter or ledger failure
# is the record's cost= result - the close still succeeds.
LC_PROJ="$W/lc-projects"
mkdir -p "$LC_PROJ"
LC_T="$LC_PROJ/sess-lc1.jsonl"
asst() { # asst <id> <input> <cache-read> <cache-create> <out>
    printf '{"type":"assistant","message":{"id":"%s","model":"claude-sonnet-5-5","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":%s,"cache_read_input_tokens":%s,"cache_creation_input_tokens":%s,"output_tokens":%s}}}\n' "$1" "$2" "$3" "$4" "$5"
}
{
    printf '%s\n' "{\"customTitle\":\"$SESSION_NAME\",\"cwd\":\"$W\",\"timestamp\":\"2026-10-03T00:00:00Z\"}"
    asst m1 10 1000 2000 100
    asst m2 20 3000 0 200
    asst m2 20 3000 0 200
    printf '%s\n' '{"type":"system","subtype":"compact_boundary"}'
    asst m3 5 4000 500 50
} > "$LC_T"
LC_LEDGER="$W/handover-root/.ledger/leg-cost.jsonl"
rm -f "$LC_LEDGER"
mkdoc "- 10:00 WRAPPED - done" "- 09:50 READY - PR 4321 abc GREEN"
{ printf -- '---\nclass: impl\nprofile: worker-impl\n---\n'; cat "$DOC"; } > "$DOC.fm" && mv "$DOC.fm" "$DOC"
reset_calls
rc=0; out=$(CWL_PROJECTS_DIR="$LC_PROJ" run "$DOC" 2>&1) || rc=$?
sweep_now
check "ledger: rc 0" "$rc" "0"
check "ledger: exactly one row" "$(grep -c . "$LC_LEDGER" 2>/dev/null)" "1"
lc_row() { jq -r ".$1" "$LC_LEDGER" 2>/dev/null | head -1; }
check "ledger: calls deduped by message id" "$(lc_row calls)" "3"
check "ledger: input" "$(lc_row input)" "35"
check "ledger: cache_read" "$(lc_row cache_read)" "8000"
check "ledger: cache_create" "$(lc_row cache_create)" "2500"
check "ledger: out" "$(lc_row out)" "350"
check "ledger: cost_eq is exact, cache reads at the model price (35 + 8000*0.05 + 2500*1.25 + 350*5)" "$(lc_row cost_eq)" "5310"
check "ledger: compactions" "$(lc_row compactions)" "1"
check "ledger: unknown_calls counts calls whose model has no price row (known model: 0)" "$(lc_row unknown_calls)" "0"
check "ledger: model from the transcript" "$(lc_row model)" "claude-sonnet-5-5"
check "ledger: worker label" "$(lc_row leg)" "N1"
check "ledger: ticket key" "$(lc_row ticket)" "HIMMEL-9"
check "ledger: class from front matter" "$(lc_row class)" "impl"
check "ledger: profile from front matter" "$(lc_row profile)" "worker-impl"
check "ledger: PR from the READY bullet" "$(lc_row pr)" "4321"
check "ledger: date is today" "$(lc_row date)" "$(date +%F)"
# a retried close (same transcript) never writes a second row
mkdoc "- 10:00 WRAPPED - done"
rc=0; out=$(CWL_PROJECTS_DIR="$LC_PROJ" run "$DOC" 2>&1) || rc=$?
sweep_now
check "ledger: retried close still one row" "$(grep -c . "$LC_LEDGER")" "1"
# class from the doc name; no front matter
DOC_SHEP="$W/HIMMEL-9-N1-demo-cloud-shepherd-2026-01-01-RESUME.md"
SESSION_SAVE="$SESSION_NAME"; DOC_SAVE="$DOC"
SESSION_NAME="HIMMEL-9-N1-demo-cloud-shepherd-2026-01-01"; DOC="$DOC_SHEP"
mkcmdline 210 claude -n "$SESSION_NAME" work
sed "s/$SESSION_SAVE/$SESSION_NAME/" "$LC_T" > "$LC_PROJ/sess-lc2.jsonl"; rm -f "$LC_T"
mkdoc "- 10:00 WRAPPED - done"
rc=0; out=$(CWL_PROJECTS_DIR="$LC_PROJ" run "$DOC" 2>&1) || rc=$?
sweep_now
check "ledger-class: rc 0" "$rc" "0"
check "ledger-class: shepherd derived from the doc name" "$(jq -r .class "$LC_LEDGER" | tail -1)" "shepherd"
check "ledger-class: profile unknown without front matter" "$(jq -r .profile "$LC_LEDGER" | tail -1)" "unknown"
# a broken meter still closes, with a WARN and no row
LC_BAD="$W/bin/worker-burn-broken.sh"
printf '#!/usr/bin/env bash\necho boom >&2\nexit 2\n' > "$LC_BAD"; chmod +x "$LC_BAD"
rm -f "$LC_LEDGER"; reset_calls
rc=0; out=$(CWL_PROJECTS_DIR="$LC_PROJ" run "$DOC" 2>&1) || rc=$?
WORKER_SESSION_BURN_BIN="$LC_BAD" sweep_now
check "ledger-fail: close still rc 0 when worker-burn fails" "$rc" "0"
check "ledger-fail: the record says cost=failed:burn" "$(rec_field cost)" "failed:burn"
exact_count "ledger-fail: TERM still sent" "$(cat "$CALLS")" "kill -TERM 210" "1"
check "ledger-fail: no row written" "$([ -e "$LC_LEDGER" ] && { wc -l < "$LC_LEDGER" | tr -d ' '; } || echo 0)" "0"
reset_calls
rc=0; out=$(CWL_PROJECTS_DIR="$LC_PROJ" run "$DOC" 2>&1) || rc=$?
WORKER_SESSION_COST_LEDGER="/proc/no-such-dir/x.jsonl" sweep_now
check "ledger-unwritable: close still rc 0" "$rc" "0"
check "ledger-unwritable: the record says cost=failed:write" "$(rec_field cost)" "failed:write"
SESSION_NAME="$SESSION_SAVE"; DOC="$DOC_SAVE"

# --- 26: ledger root follows the DOC, not the cwd ---------------
# HANDOVER_DIR unset and cwd a repo with its own handovers/ stub (a chief
# running from the himmel checkout): the row must land under the handover root
# that holds the worker doc, never in the cwd repo's stub.
LR_STATE="$W/lr-state"; LR_STUB="$W/lr-stub"
mkdir -p "$LR_STATE/handovers/u/himmel" "$LR_STUB/handovers"
git -C "$LR_STUB" init -q 2>/dev/null || { echo "FAIL: case 26 setup: git init in $LR_STUB"; exit 1; }
printf '{"repos":{"state":{"path":"%s","user":"u"}}}\n' "$LR_STATE" > "$W/lr-registry.json"
LR_STEM="HIMMEL-9-N7-rootcase-2026-01-01"
DOC_SAVE="$DOC"; SESSION_SAVE="$SESSION_NAME"
DOC="$LR_STATE/handovers/u/himmel/$LR_STEM.md"; SESSION_NAME="$LR_STEM"
mkcmdline 211 claude -n "$SESSION_NAME" work
pgrep_x_stub 211
printf '%s\n' "{\"customTitle\":\"$SESSION_NAME\",\"cwd\":\"$W\",\"timestamp\":\"2026-10-03T00:00:00Z\"}" > "$LC_PROJ/sess-lr1.jsonl"
asst m1 10 1000 2000 100 >> "$LC_PROJ/sess-lr1.jsonl"
mkdoc "- 10:00 WRAPPED - done"
reset_calls
rc=0; out=$(cd "$LR_STUB" && CWL_HANDOVER_DIR="" HANDOVER_REGISTRY="$W/lr-registry.json" CWL_PROJECTS_DIR="$LC_PROJ" run "$DOC" 2>&1) || rc=$?
(cd "$LR_STUB" && CWL_HANDOVER_DIR="" HANDOVER_REGISTRY="$W/lr-registry.json" sweep_now)
check "ledger-root: rc 0" "$rc" "0"
check "ledger-root: row lands under the doc's handover root" "$(grep -c sess-lr1 "$LR_STATE/handovers/.ledger/leg-cost.jsonl" 2>/dev/null)" "1"
check "ledger-root: nothing in the cwd repo's stub" "$([ -e "$LR_STUB/handovers/.ledger" ] && echo present || echo absent)" "absent"
pgrep_x_stub 210
SESSION_NAME="$SESSION_SAVE"; DOC="$DOC_SAVE"

# --- 27: the wrapped worker's own /tmp scratch is archived --------
# A judge dir of THIS worker's PR (worker N1, READY PR 2 -> j2*) and the worker's session scratch dir are
# archived then reaped by the sweep after the TERM; the label-named j1a (another PR's judge), another
# session's dir and a root fixture in the same tree are untouched. Real
# tmp-reap.sh against a scratch root: the real /tmp is never reached.
RP_ROOT="$W/reap-tmp"; RP_ARCH="$W/reap-arch"; RP_CL="$RP_ROOT/claude-$(id -u)"
RP_SID=55555555-5555-5555-5555-555555555555; RP_OTHER=66666666-6666-6666-6666-666666666666
mkdir -p "$RP_CL/j2a" "$RP_CL/j2b" "$RP_CL/j1a" "$RP_CL/-proj/$RP_SID" "$RP_CL/-proj/$RP_OTHER" "$RP_ROOT/mog-run.old" "$W/reap-proc/1" "$W/reap-sessions"
ln -s / "$W/reap-proc/1/cwd"
for d in "$RP_CL/j2a" "$RP_CL/j1a" "$RP_CL/-proj/$RP_SID" "$RP_CL/-proj/$RP_OTHER"; do printf '{"a":1}\n' > "$d/corpus-x.jsonl"; done
touch -t 200001010000 "$RP_CL/j2a" "$RP_CL/j2b"   # an idle judge (over the 6 h floor)
touch -t 200001010000 "$RP_ROOT/mog-run.old"
RP_PROJ="$W/reap-projects/p"; mkdir -p "$RP_PROJ"
printf '%s\n' "{\"customTitle\":\"$SESSION_NAME\",\"cwd\":\"$W\"}" > "$RP_PROJ/$RP_SID.jsonl"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 210 claude -n "$SESSION_NAME" work
pgrep_x_stub 210
mkdoc "- 10:00 WRAPPED - done" "- 09:50 READY - PR 2 abc GREEN"
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 TMP_REAP_TMP_ROOT="$RP_ROOT" TMP_REAP_ARCHIVE_ROOT="$RP_ARCH" TMP_REAP_SESSIONS_DIR="$W/reap-sessions" TMP_REAP_PROC="$W/reap-proc" \
    CWL_REAP_BIN="$HERE/../../tmp-reap.sh" CWL_PROJECTS_DIR="$W/reap-projects" run "$DOC" 2>&1) || rc=$?
check "reap: rc 0" "$rc" "0"
check "reap: the close itself reaps nothing" "$([ -e "$RP_CL/j2a" ] && echo present || echo absent)" "present"
TMP_REAP_TMP_ROOT="$RP_ROOT" TMP_REAP_ARCHIVE_ROOT="$RP_ARCH" TMP_REAP_SESSIONS_DIR="$W/reap-sessions" TMP_REAP_PROC="$W/reap-proc" \
    CWL_REAP_BIN="$HERE/../../tmp-reap.sh" sweep_now
check "reap: the record says reap=ok" "$(rec_field reap)" "ok"
check "reap: this worker's judge dir reaped" "$([ -e "$RP_CL/j2a" ] && echo present || echo absent)" "absent"
check "reap: this worker's empty judge dir reaped" "$([ -e "$RP_CL/j2b" ] && echo present || echo absent)" "absent"
check "reap: this worker's session scratch reaped" "$([ -e "$RP_CL/-proj/$RP_SID" ] && echo present || echo absent)" "absent"
check "reap: judge corpus archived first" "$(find "$RP_ARCH" -name corpus-x.jsonl 2>/dev/null | grep -c 'j2a')" "1"
check "reap: another worker's judge dir untouched" "$([ -e "$RP_CL/j1a/corpus-x.jsonl" ] && echo present || echo absent)" "present"
check "reap: another session's dir untouched" "$([ -e "$RP_CL/-proj/$RP_OTHER/corpus-x.jsonl" ] && echo present || echo absent)" "present"
check "reap: no fleet-wide fixture sweep" "$([ -e "$RP_ROOT/mog-run.old" ] && echo present || echo absent)" "present"

# --- 28: a reap failure never fails the wrap; a failed dry-run never applies --
mkdoc "- 10:00 WRAPPED - done" "- 09:50 READY - PR 7 abc GREEN"
rm -rf "$W/proc"; mkdir -p "$W/proc"; mkcmdline 210 claude -n "$SESSION_NAME" work; pgrep_x_stub 210
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
CWL_REAP_STUB_RC=1 sweep_now
check "reap-fail: close still rc 0" "$rc" "0"
check "reap-fail: the record says reap=failed:dry-run" "$(rec_field reap)" "failed:dry-run"
exact_count "reap-fail: kill still called once" "$(cat "$CALLS")" "kill -TERM 210" "1"
not_contains "reap-fail: no apply after a failed dry-run" "$(cat "$CALLS.reap")" "--apply"
rm -rf "$W/proc"; mkdir -p "$W/proc"; mkcmdline 210 claude -n "$SESSION_NAME" work
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
sweep_now
contains "reap-ok: dry-run is scoped to the worker's PR number (never the worker label)" "$(cat "$CALLS.reap")" "tmp-reap --judge 7"
contains "reap-ok: apply follows a clean dry-run" "$(cat "$CALLS.reap")" "--apply"
# a worker with no PR in its doc reaps no judge dir: session half only, never a guess
mkdoc "- 10:00 WRAPPED - done"
rm -rf "$W/proc"; mkdir -p "$W/proc"; mkcmdline 210 claude -n "$SESSION_NAME" work
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$DOC" 2>&1) || rc=$?
sweep_now
not_contains "reap-nopr: no judge scope without a PR" "$(cat "$CALLS.reap")" "--judge"
check "reap-nopr: no PR and no session id is no scope, never a guess" "$(rec_field reap)" "skipped:no-scope"

# --- 29: a session that outlives the TERM keeps its scratch (never reaped live) -
mkdoc "- 10:00 WRAPPED - done" "- 09:50 READY - PR 7 abc GREEN"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 210 claude -n "$SESSION_NAME" work
pgrep_x_stub 210
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
sweep_now
check "reap-alive: close still rc 0" "$rc" "0"
check "reap-alive: the record waits in pending/ for a later sweep" "$(rec_where)/$(rec_field sweeps_seen)" "pending/1"
check "reap-alive: tmp-reap never called" "$(wc -c < "$CALLS.reap" | tr -d ' ')" "0"

# --- 30-35: the failure-loop digest step --------------------
# The real P1 digest (bun) and P2 writer over the P1 fixture journal, into
# per-case scratch ledgers. The session id comes from the pid's sessions file.
LD="$HERE/../../eval/worker-digest"
STEP="$HERE/worker-digest-step.sh"
DG_SID=4670c3a0-0000-4000-8000-000000000001
DG_PROJ="$W/dg-projects"; mkdir -p "$DG_PROJ/-w" "$W/sessions"
{ printf '%s\n' "{\"type\":\"custom-title\",\"customTitle\":\"$SESSION_NAME\",\"sessionId\":\"$DG_SID\"}"
  sed "s#\"sessionId\"#\"cwd\": \"$W/dg-cwd\", \"sessionId\"#" "$LD/fixtures/classes.jsonl"; } > "$DG_PROJ/-w/$DG_SID.jsonl"
DG_N=$(bun "$LD/worker-digest.ts" --transcript "$DG_PROJ/-w/$DG_SID.jsonl" 2>/dev/null | jq '.failures | length')
dg_ledgers() { # dg_ledgers <tag> - point the step at a fresh set of scratch ledgers
    export HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$W/dg-$1/fail.jsonl" HIMMEL_EVAL_RUNS_LEDGER="$W/dg-$1/eval.jsonl" WORKER_SESSION_DIGEST_STATE_DIR="$W/dg-$1/state"
    mkdir -p "$W/dg-$1"
}
dg_rows() { if [ -f "$1" ]; then grep -c . "$1"; else echo 0; fi; }
dg_close() {
    local o r
    rm -rf "$W/proc"; mkdir -p "$W/proc"; mkcmdline 210 claude -n "$SESSION_NAME" work; pgrep_x_stub 210
    printf '{"pid":210,"sessionId":"%s"}\n' "$1" > "$W/sessions/210.json"
    reset_calls
    r=0; o=$(CWL_KILL_REMOVES_PROC=1 CWL_PROJECTS_DIR="$DG_PROJ" run "$DOC" 2>&1) || r=$?
    WORKER_SESSION_COST_LEDGER="$W/dg-cost.jsonl" sweep_now
    printf '%s\n' "$o" | sed 's/^sweep=queued .*/sweep=queued <record>/'
    rec_field digest
    return "$r"
}
mkdoc "- 10:00 WRAPPED - done" "- 09:50 READY - PR 4321 abc GREEN"
check "digest setup: the fixture digest has failure rows" "$([ "${DG_N:-0}" -gt 5 ] && echo yes)" "yes"

# 30 (a): a digest row is written on close; (d): the doc's tail stays WRAPPED
dg_ledgers a
doc_sum=$(cksum < "$DOC")
rc=0; out_a=$(dg_close "$DG_SID") || rc=$?
check "digest-a: close rc 0" "$rc" "0"
contains "digest-a: one digest=ok line" "$out_a" "digest=ok fails="
check "digest-a: one leg-trajectory eval-runs row for the session" "$(jq -r 'select(.eval == "leg-trajectory") | .run_id' "$HIMMEL_EVAL_RUNS_LEDGER" 2>/dev/null)" "$DG_SID"
check "digest-a: one worker-failures row per digest class" "$(dg_rows "$HIMMEL_WORKER_SESSION_FAILURES_LEDGER")" "$DG_N"
check "digest-a: the row names the worker, ticket and PR from the doc" "$(jq -r '"\(.meta.leg) \(.meta.ticket) \(.meta.pr)"' "$HIMMEL_EVAL_RUNS_LEDGER" 2>/dev/null)" "N1 HIMMEL-9 4321"
check "digest-d: the worker doc is byte-identical" "$(cksum < "$DOC")" "$doc_sum"
check "digest-d: its tail is still WRAPPED" "$(. "$HERE/../../lib/worker-tail-status.sh"; worker_tail_status "$DOC")" "WRAPPED"

# 31 (c): a second close, and a backfill, write 0 rows
rc=0; out_c=$(dg_close "$DG_SID") || rc=$?
contains "digest-c: the second close still reports digest=ok" "$out_c" "digest=ok fails="
check "digest-c: the second close adds no eval-runs row" "$(dg_rows "$HIMMEL_EVAL_RUNS_LEDGER")" "1"
check "digest-c: the second close adds no worker-failures row" "$(dg_rows "$HIMMEL_WORKER_SESSION_FAILURES_LEDGER")" "$DG_N"
bf_out=$(HOME="$W/bf-home" python3 "$LD/worker_ledger.py" backfill --since 2026-10-01 --projects "$DG_PROJ" --state-dir "$WORKER_SESSION_DIGEST_STATE_DIR" 2>&1)
contains "digest-c: backfill sees the closed session as already done" "$bf_out" "already=1 failures+=0 eval+=0"
check "digest-c: backfill adds no row" "$(dg_rows "$HIMMEL_EVAL_RUNS_LEDGER") $(dg_rows "$HIMMEL_WORKER_SESSION_FAILURES_LEDGER")" "1 $DG_N"

# 32 (b) + (f): a digest crash, timeout or missing journal changes only the
# digest= line - the rc and every other line match a good close in the same
# state - and writes one inconclusive row carrying meta.digest_error.
DG_CRASH="$W/bin/digest-crash.sh"; printf '#!/usr/bin/env bash\necho boom >&2\nexit 3\n' > "$DG_CRASH"
DG_HANG="$W/bin/digest-hang.sh"; printf '#!/usr/bin/env bash\nexec sleep 30\n' > "$DG_HANG"
DG_JUNK="$W/bin/digest-junk.sh"; printf '#!/usr/bin/env bash\necho not-json\n' > "$DG_JUNK"
chmod +x "$DG_CRASH" "$DG_HANG" "$DG_JUNK"
DG_MISSING=4670c3a0-0000-4000-8000-0000000000ff
dg_ledgers b0
rc_good=0; out_good=$(dg_close "$DG_SID") || rc_good=$?
for v in crash:"$DG_CRASH" timeout:"$DG_HANG" bad-json:"$DG_JUNK" no-journal:; do
    reason="${v%%:*}"; bin="${v#*:}"; sid="$DG_SID"
    [ "$reason" = no-journal ] && sid="$DG_MISSING"
    dg_ledgers "b-$reason"
    rc=0; out_v=$(WORKER_SESSION_DIGEST_BIN="$bin" WORKER_SESSION_DIGEST_TIMEOUT=1 dg_close "$sid") || rc=$?
    check "digest-b/$reason: close rc unchanged" "$rc" "$rc_good"
    check "digest-b/$reason: every other output line byte-identical" "$(grep -v '^digest=' <<< "$out_v" | sed -e "s/$sid/SID/g" -e "s/$DG_SID/SID/g")" "$(grep -v '^digest=' <<< "$out_good" | sed "s/$DG_SID/SID/g")"
    exact_count "digest-b/$reason: the digest= line says why" "$out_v" "digest=failed:$reason" "1"
    check "digest-f/$reason: one inconclusive row with meta.digest_error" "$(jq -r '"\(.status) \(.meta.digest_error)"' "$HIMMEL_EVAL_RUNS_LEDGER" 2>/dev/null)" "inconclusive $reason"
done
# a step that cannot run at all still costs only its own line
dg_ledgers b-step
rc=0; out_v=$(WORKER_SESSION_DIGEST_STEP_BIN="$W/no-such-step.sh" dg_close "$DG_SID") || rc=$?
check "digest-b/step: close rc unchanged" "$rc" "$rc_good"
check "digest-b/step: every other output line byte-identical" "$(grep -v '^digest=' <<< "$out_v")" "$(grep -v '^digest=' <<< "$out_good")"
contains "digest-b/step: reported" "$out_v" "digest=failed:step"
# no session id at all (sessions file unreadable and no transcript): skipped, nothing written
dg_ledgers b-nosid
rc=0; out_v=$(bash "$STEP" --session "" --doc "$DOC" --projects "$DG_PROJ" 2>&1) || rc=$?
check "digest-b/no-session: rc 0" "$rc" "0"
contains "digest-b/no-session: skipped" "$out_v" "digest=skipped:no-session"
check "digest-b/no-session: nothing written" "$(dg_rows "$HIMMEL_EVAL_RUNS_LEDGER")" "0"

# 32b: the step hands the doc's stem to the recorder as the launch name, so a
# row carries the profile the launcher recorded for that session
dg_ledgers launch
DG_STEM=$(basename "$DOC" .md)
mkdir -p "$W/dg-launch/cache/launch-logs"
printf 'headed-arm-worker: profile=worker-impl lane=native model=m role=worker session=%s launched=2026-10-23T00:00:00Z\n' "$DG_STEM" > "$W/dg-launch/cache/launch-logs/$DG_STEM.log"
out_l=$(HIMMELCTL_CACHE_DIR="$W/dg-launch/cache" bash "$STEP" --session "$DG_SID" --doc "$DOC" --projects "$DG_PROJ" 2>&1)
contains "digest-launch: the row is written" "$out_l" "digest=ok"
check "digest-launch: the row carries the launched profile" "$(jq -r .meta.profile "$HIMMEL_EVAL_RUNS_LEDGER" 2>/dev/null)" "worker-impl"

# 33 (e): a concurrent double run ends with exactly one set of rows
dg_ledgers e-race
bash "$STEP" --session "$DG_SID" --doc "$DOC" --projects "$DG_PROJ" > "$W/race1.out" 2>&1 &
p1=$!
bash "$STEP" --session "$DG_SID" --doc "$DOC" --projects "$DG_PROJ" > "$W/race2.out" 2>&1 &
p2=$!
wait "$p1" "$p2"
check "digest-e/race: one eval-runs row" "$(dg_rows "$HIMMEL_EVAL_RUNS_LEDGER")" "1"
check "digest-e/race: one set of worker-failures rows" "$(dg_rows "$HIMMEL_WORKER_SESSION_FAILURES_LEDGER")" "$DG_N"
cp "$HIMMEL_WORKER_SESSION_FAILURES_LEDGER" "$W/ref-fail.jsonl"; cp "$HIMMEL_EVAL_RUNS_LEDGER" "$W/ref-eval.jsonl"
# a crash between each pair of writes (failures | eval row | marker) heals to one set
for cut in mid-failures after-failures after-eval; do
    dg_ledgers "e-$cut"
    case "$cut" in
        mid-failures) head -n 3 "$W/ref-fail.jsonl" > "$HIMMEL_WORKER_SESSION_FAILURES_LEDGER" ;;
        after-failures) cp "$W/ref-fail.jsonl" "$HIMMEL_WORKER_SESSION_FAILURES_LEDGER" ;;
        after-eval) cp "$W/ref-fail.jsonl" "$HIMMEL_WORKER_SESSION_FAILURES_LEDGER"; cp "$W/ref-eval.jsonl" "$HIMMEL_EVAL_RUNS_LEDGER" ;;
    esac
    out_e=$(bash "$STEP" --session "$DG_SID" --doc "$DOC" --projects "$DG_PROJ" 2>&1)
    contains "digest-e/$cut: the re-run reports ok" "$out_e" "digest=ok"
    check "digest-e/$cut: one eval-runs row" "$(dg_rows "$HIMMEL_EVAL_RUNS_LEDGER")" "1"
    check "digest-e/$cut: one set of worker-failures rows" "$(jq -r '"\(.agent.id) \(.class)"' "$HIMMEL_WORKER_SESSION_FAILURES_LEDGER" | sort -u | grep -c .) $(dg_rows "$HIMMEL_WORKER_SESSION_FAILURES_LEDGER")" "$DG_N $DG_N"
    check "digest-e/$cut: the marker is written" "$([ -f "$WORKER_SESSION_DIGEST_STATE_DIR/$DG_SID.json" ] && echo yes)" "yes"
done

# 34: a session that never settles is recorded partial, never ok
dg_ledgers partial
mkdir -p "$W/proc/999"
out_p=$(CLAUDE_SESSIONS_PROC="$W/proc" WORKER_SESSION_DIGEST_SETTLE_MAX=0 bash "$STEP" --session "$DG_SID" --doc "$DOC" --projects "$DG_PROJ" --pid 999 2>&1)
contains "digest-partial: the line says partial" "$out_p" "digest=partial fails="
check "digest-partial: the row is partial" "$(jq -r .status "$HIMMEL_EVAL_RUNS_LEDGER" 2>/dev/null)" "partial"
rm -rf "$W/proc/999"

# 35: the spec 1.2 fallback (--doc only) digests the worker's chain - members
# match the worker's names, its resume_cwd and the doc's LIVE..WRAPPED window
dg_ledgers fb
FB_DOC="$W/HIMMEL-9-N1-demo-2026-10-06.md"
FB_LIVE=$(date -d '2026-10-06T12:00:01Z' +%H:%M); FB_WRAP=$(date -d '2026-10-06T13:30:00Z' +%H:%M) # gnu-ok: close worker fixtures are Linux-only
{ printf -- '---\nresume_cwd: %s\n---\n# worker\n## Results\n- %s LIVE - go\n- %s WRAPPED - done\n' "$W/dg-cwd" "$FB_LIVE" "$FB_WRAP"; } > "$FB_DOC"
FB_SLUG=$(printf '%s' "$W/dg-cwd" | sed 's/[^A-Za-z0-9]/-/g'); mkdir -p "$DG_PROJ/$FB_SLUG"
FB_OTHER=4670c3a0-0000-4000-8000-0000000000aa
sed "s/$SESSION_NAME/HIMMEL-9-N1-demo/" "$DG_PROJ/-w/$DG_SID.jsonl" > "$DG_PROJ/$FB_SLUG/$DG_SID.jsonl"
sed -e "s/$DG_SID/$FB_OTHER/g" -e "s#$W/dg-cwd#$W/elsewhere#" "$DG_PROJ/$FB_SLUG/$DG_SID.jsonl" > "$DG_PROJ/$FB_SLUG/$FB_OTHER.jsonl"
out_fb=$(bash "$STEP" --doc "$FB_DOC" --projects "$DG_PROJ" 2>&1)
contains "digest-fallback: the member is digested" "$out_fb" "$DG_SID digest=ok"
not_contains "digest-fallback: a journal from another cwd is not a member" "$out_fb" "$FB_OTHER"
check "digest-fallback: one eval-runs row" "$(jq -r .run_id "$HIMMEL_EVAL_RUNS_LEDGER" 2>/dev/null)" "$DG_SID"
# a member outside the resolver's recent-mtime pass must not be hidden
# by a recent member that the bounded pass did find
FB_OLD=4670c3a0-0000-4000-8000-0000000000bb
sed "s/$DG_SID/$FB_OLD/g" "$DG_PROJ/$FB_SLUG/$DG_SID.jsonl" > "$DG_PROJ/$FB_SLUG/$FB_OLD.jsonl"
touch -d '3 days ago' "$DG_PROJ/$FB_SLUG/$FB_OLD.jsonl"  # gnu-ok: chief kit is Linux-only
out_fb=$(bash "$STEP" --doc "$FB_DOC" --projects "$DG_PROJ" 2>&1)
contains "digest-fallback: an older member beside a recent one is digested too" "$out_fb" "$FB_OLD digest=ok"
FB_LATE="$W/HIMMEL-9-N1-demo-2026-10-07.md"
cp "$FB_DOC" "$FB_LATE"
out_fb=$(bash "$STEP" --doc "$FB_LATE" --projects "$DG_PROJ" 2>&1)
contains "digest-fallback: outside the doc's window nothing qualifies" "$out_fb" "digest=skipped:no-chain"
# a DST fall-back inside the worker (Berlin, 2026-10-25 03:00 CEST ->
# 02:00 CET) makes 02:50 -> 02:10 a repeated hour, not a midnight. LIVE 02:40 is
# the first 02:40 (00:40Z), WRAPPED 02:10 the second 02:10 (01:10Z).
FB_DST="$W/HIMMEL-9-N1-demo-2026-10-25.md"
{ printf -- '---\nresume_cwd: %s\n---\n# worker\n## Results\n- 02:40 LIVE - go\n- 02:50 READY - PR 9 abc GREEN\n- 02:10 WRAPPED - done\n' "$W/dg-cwd"; } > "$FB_DST"
FB_IN=4670c3a0-0000-4000-8000-0000000000cc FB_AFTER=4670c3a0-0000-4000-8000-0000000000dd
sed -e "s/$DG_SID/$FB_IN/g" -e 's/2026-10-06T12:00:01/2026-10-25T00:45:00/' "$DG_PROJ/$FB_SLUG/$DG_SID.jsonl" > "$DG_PROJ/$FB_SLUG/$FB_IN.jsonl"
sed -e "s/$DG_SID/$FB_AFTER/g" -e 's/2026-10-06T12:00:01/2026-10-25T03:00:00/' "$DG_PROJ/$FB_SLUG/$DG_SID.jsonl" > "$DG_PROJ/$FB_SLUG/$FB_AFTER.jsonl"
out_fb=$(TZ=Europe/Berlin bash "$STEP" --doc "$FB_DST" --projects "$DG_PROJ" 2>&1)
contains "digest-fallback/dst: a session inside the worker is a member" "$out_fb" "$FB_IN digest=ok"
not_contains "digest-fallback/dst: a fall-back is no midnight - a session after the wrap is not" "$out_fb" "$FB_AFTER"
# A real midnight early on that 25h day: 24h after 00:30 is still the 25th, so the
# next date must come from the calendar, not from +86400s.
mkdir -p "$W/dst2"; FB_DST2="$W/dst2/HIMMEL-9-N1-demo-2026-10-25.md"
{ printf -- '---\nresume_cwd: %s\n---\n# worker\n## Results\n- 00:30 LIVE - go\n- 00:10 WRAPPED - done\n' "$W/dg-cwd"; } > "$FB_DST2"
FB_NEXT=4670c3a0-0000-4000-8000-0000000000ee
sed -e "s/$DG_SID/$FB_NEXT/g" -e 's/2026-10-06T12:00:01/2026-10-25T23:05:00/' "$DG_PROJ/$FB_SLUG/$DG_SID.jsonl" > "$DG_PROJ/$FB_SLUG/$FB_NEXT.jsonl"
out_fb=$(TZ=Europe/Berlin bash "$STEP" --doc "$FB_DST2" --projects "$DG_PROJ" 2>&1)
contains "digest-fallback/dst: a midnight early on a 25h day still rolls to the next date" "$out_fb" "$FB_NEXT digest=ok"
# a 2h fall-back (Antarctica/Troll, 2026-10-25 03:00 +02 -> 01:00
# +00) repeats 01:00-03:00 two hours apart. LIVE 02:40 is the first (00:40Z),
# WRAPPED 01:10 the second (01:10Z) - same day, no midnight.
mkdir -p "$W/troll"; FB_TROLL="$W/troll/HIMMEL-9-N1-demo-2026-10-25.md"
{ printf -- '---\nresume_cwd: %s\n---\n# worker\n## Results\n- 02:40 LIVE - go\n- 02:50 READY - PR 9 abc GREEN\n- 01:10 WRAPPED - done\n' "$W/dg-cwd"; } > "$FB_TROLL"
out_fb=$(TZ=Antarctica/Troll bash "$STEP" --doc "$FB_TROLL" --projects "$DG_PROJ" 2>&1)
contains "digest-fallback/dst-2h: a session inside the worker is a member" "$out_fb" "$FB_IN digest=ok"
not_contains "digest-fallback/dst-2h: a 2h fall-back is no midnight - a session after the wrap is not" "$out_fb" "$FB_AFTER"
# session_ids: in the front matter (the launcher's record) are
# digested directly - no resume_cwd and no name match needed (a relaunch).
dg_ledgers ids
ID_DOC="$W/HIMMEL-9-N1386-relaunch-2026-10-06.md"
printf -- '---\nsession_ids: %s,%s\n---\n# worker\n## Results\n- 10:00 LIVE - go\n- 11:00 WRAPPED - done\n' "$DG_SID" "$DG_MISSING" > "$ID_DOC"
out_id=$(bash "$STEP" --doc "$ID_DOC" --projects "$DG_PROJ" 2>&1)
contains "digest-ids: a recorded id is digested with no resume_cwd and no name match" "$out_id" "$DG_SID digest=ok"
contains "digest-ids: a recorded id with no journal says so" "$out_id" "$DG_MISSING digest=skipped:no-journal"
check "digest-ids: one eval-runs row, for the recorded id" "$(jq -r .run_id "$HIMMEL_EVAL_RUNS_LEDGER" 2>/dev/null)" "$DG_SID"
check "digest-ids: a digested worker logs no skip" "$(dg_rows "$WORKER_SESSION_DIGEST_STATE_DIR/skips.jsonl")" "0"
# a doc launched before the ids existed and relaunched
# after records only the relaunch - its earlier chain is still searched, and a
# session both ways is digested once.
dg_ledgers ids-mixed
MIX_DOC="$W/mix/HIMMEL-9-N1-demo-2026-10-06.md"; mkdir -p "$W/mix"
FB_REL=4670c3a0-0000-4000-8000-0000000000a1
sed "s/$DG_SID/$FB_REL/g" "$DG_PROJ/-w/$DG_SID.jsonl" > "$DG_PROJ/-w/$FB_REL.jsonl"
printf -- '---\nresume_cwd: %s\nsession_ids: %s,%s\n---\n# worker\n## Results\n- %s LIVE - go\n- %s WRAPPED - done\n' "$W/dg-cwd" "$FB_REL" "$DG_SID" "$FB_LIVE" "$FB_WRAP" > "$MIX_DOC"
out_id=$(bash "$STEP" --doc "$MIX_DOC" --projects "$DG_PROJ" 2>&1)
contains "digest-ids/mixed: the recorded relaunch is digested" "$out_id" "$FB_REL digest=ok"
contains "digest-ids/mixed: the unrecorded earlier session is digested too" "$out_id" "$FB_OLD digest=ok"
check "digest-ids/mixed: a session both recorded and found is digested once" "$(grep -c "^$DG_SID " <<< "$out_id")" "1"
# skipped:* outcomes are logged, one row per doc, so the tick can count them
dg_ledgers skips
printf -- '---\nsession_ids: %s\n---\n# worker\n## Results\n- 11:00 WRAPPED - done\n' "$DG_MISSING" > "$ID_DOC"
out_id=$(bash "$STEP" --doc "$ID_DOC" --projects "$DG_PROJ" 2>&1)
contains "digest-skips: no recorded id has a journal" "$out_id" "digest=skipped:no-journal"
NOFM_DOC="$W/HIMMEL-9-N2-nofm-2026-10-06.md"
printf -- '# worker\n## Results\n- 11:00 WRAPPED - done\n' > "$NOFM_DOC"
out_id=$(bash "$STEP" --doc "$NOFM_DOC" --projects "$DG_PROJ" 2>&1)
contains "digest-skips: no ids and no resume_cwd" "$out_id" "digest=skipped:no-resume-cwd"
check "digest-skips: each skip is logged with its doc and reason" "$(jq -r '"\(.doc) \(.reason)"' "$WORKER_SESSION_DIGEST_STATE_DIR/skips.jsonl" 2>/dev/null | tr '\n' ';')" "$(basename "$ID_DOC") no-journal;$(basename "$NOFM_DOC") no-resume-cwd;"
check "digest-skips: rows carry a UTC ts" "$(jq -r .ts "$WORKER_SESSION_DIGEST_STATE_DIR/skips.jsonl" 2>/dev/null | grep -cE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$')" "2"
check "digest: the step spawns no model CLI" "$(grep -cE '(^|[^-])\b(claude|codex|gemini) +(-p|--print|--bg|exec)' "$STEP")" "0"

# --- 25. --chief: close a wrapped PREDECESSOR chief --------
# Same checks as a worker (free lock, WRAPPED tail, exactly one session); none of
# the worker-only steps (no worktree prune, no digest, no /tmp reap, no cost row).
CDOC="$W/HIMMEL-nextleg-2026-10-08BY-roadmap-chief.md"
CNAME="HIMMEL-nextleg-2026-10-08BY-roadmap-chief"
mkcdoc() { # mkcdoc <last-marker-line>
    { echo "# chief BY"; echo; echo "Worktree: $WT/.claude/worktrees/demo"; echo
      echo "## Results (newest at the bottom)"; echo; echo "- 09:00 LIVE - starting"; echo "$1"; } > "$CDOC"
}
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 230 claude -n "$CNAME" work
mkcmdline 231 claude -n SOME-OTHER-SESSION work
pgrep_x_stub 230 231

mkcdoc "- 10:00 WRAPPED - done"
reset_calls
rc=0; out=$(run --chief "$CDOC" 2>&1) || rc=$?
check "console: wrapped + free lock + one match -> rc 0" "$rc" "0"
calls25="$(cat "$CALLS")"
exact_count "console: only the matching pid is signalled" "$calls25" "kill -TERM 230" "1"
not_contains "console: the non-matching session is never signalled" "$calls25" "231"
not_contains "console: no worktree prune" "$calls25" "clean.sh"
not_contains "console: no worker digest line" "$out" "digest="
check "console: no /tmp reap" "$(cat "$CALLS.reap")" ""
check "console: no close record queued" "$(rec_json)" ""
check "console: no close sweep started" "$(cat "$CALLS.sweep")" ""

mkcdoc "- 10:00 LIVE - still going"
reset_calls
rc=0; out=$(run --chief "$CDOC" 2>&1) || rc=$?
check "console: non-WRAPPED tail -> rc 4" "$rc" "4"
not_contains "console: non-WRAPPED -> nothing signalled" "$(cat "$CALLS")" "kill"

mkcdoc "- 10:00 HALTED - fleet pause"
reset_calls
rc=0; out=$(run --chief "$CDOC" 2>&1) || rc=$?
check "console: a HALTED tail is not WRAPPED, rc 4" "$rc" "4"
not_contains "console: a HALTED tail signals nothing" "$(cat "$CALLS")" "kill"

mkcdoc "- 10:00 WRAPPED - done"
reset_calls
acq_out="$(HANDOVER_DIR="$W/handover-root" bash "$QL" acquire "$CDOC" "cwl-test-holder" 2>&1)"
token="$(printf '%s' "$acq_out" | sed -n "s/.*release-token: \`\([^\`]*\)\`.*/\\1/p")"
rc=0; out=$(run --chief "$CDOC" 2>&1) || rc=$?
check "console: held lock -> rc 3" "$rc" "3"
not_contains "console: held lock -> nothing signalled" "$(cat "$CALLS")" "kill"
[ -n "$token" ] && HANDOVER_DIR="$W/handover-root" bash "$QL" release "$CDOC" "$token" >/dev/null 2>&1

mkcmdline 232 claude -n "$CNAME" work
pgrep_x_stub 230 231 232
reset_calls
rc=0; out=$(run --chief "$CDOC" 2>&1) || rc=$?
check "console: two matching sessions -> rc 5" "$rc" "5"
not_contains "console: two matches -> nothing signalled" "$(cat "$CALLS")" "kill"
rm -rf "$W/proc/232"; pgrep_x_stub 230 231

CWL_SUBTREE_MODE=withheld
reset_calls
rc=0; out=$(run --chief "$CDOC" 2>&1) || rc=$?
unset CWL_SUBTREE_MODE
check "console: a live non-harness child -> rc 6" "$rc" "6"
not_contains "console: withheld -> nothing signalled" "$(cat "$CALLS")" "kill"

# A predecessor chief with NO live session keeps the refusal (chief-wait.sh reads rc 5 and this text);
# only a worker turns that into CLOSED-ALREADY.
rm -rf "$W/proc/230"; pgrep_x_stub 231
reset_calls
rc=0; out=$(run --chief "$CDOC" 2>&1) || rc=$?
check "console: zero live sessions -> rc 5, not CLOSED-ALREADY" "$rc" "5"
contains "console: zero live sessions keeps the 'refusing - 0 live session' text" "$out" "refusing - 0 live session"
not_contains "console: zero live sessions is not reported CLOSED-ALREADY" "$out" "CLOSED-ALREADY"
mkcmdline 230 claude -n "$CNAME" work
pgrep_x_stub 230 231

# --- 25b. live in-process subagents ----------------------------
# The REAL live-subagents.sh over a fake predecessor: its sessions/<pid>.json
# names a session whose transcript launched one judge child with no completion
# notice -> exit 7, nothing signalled, in both forms. The parent's enqueue of
# the child's <task-notification> lands -> the close proceeds.
LSA_SID="11111111-2222-3333-4444-555555555555"
LSA_PROJ="$W/lsa-projects"
LSA_SUB="$LSA_PROJ/-fake/$LSA_SID/subagents"
mkdir -p "$LSA_SUB" "$W/sessions"
printf '{"type":"user","timestamp":"2026-10-09T00:00:00.000Z","version":"%s"}\n' "$LSA_KMAX" > "$LSA_PROJ/-fake/$LSA_SID.jsonl"
printf '{"agentType":"console-judge","description":"Judge j2212a","toolUseId":"toolu_J","requestShape":"background"}\n' > "$LSA_SUB/agent-aj1.meta.json"
printf '{"type":"assistant","timestamp":"2026-10-09T00:01:00.000Z"}\n' > "$LSA_SUB/agent-aj1.jsonl"
printf '{"pid":230,"sessionId":"%s"}\n' "$LSA_SID" > "$W/sessions/230.json"
printf '{"pid":240,"sessionId":"%s"}\n' "$LSA_SID" > "$W/sessions/240.json"
mkcmdline 240 claude -n "$SESSION_NAME" work
pgrep_x_stub 230 231 240
lsa_run() {
    CWL_LIVE_SUBAGENTS_BIN="$HERE/live-subagents.sh" CWL_PROJECTS_DIR="$LSA_PROJ" \
        WORKER_SESSION_DIGEST_STEP_BIN="$W/no-such-digest-step.sh" run "$@"
}

reset_calls
rc=0; out=$(lsa_run --chief "$CDOC" 2>&1) || rc=$?
check "subagents: chief with a live judge child -> rc 7" "$rc" "7"
contains "subagents: chief refusal names the child" "$out" "LIVE-SUBAGENT aj1 console-judge Judge j2212a"
not_contains "subagents: chief refusal -> nothing signalled" "$(cat "$CALLS")" "kill"
mkdoc "- 10:00 WRAPPED - done"
reset_calls
rc=0; out=$(lsa_run "$DOC" 2>&1) || rc=$?
check "subagents: worker with a live child -> rc 7" "$rc" "7"
not_contains "subagents: worker refusal -> nothing signalled" "$(cat "$CALLS")" "kill"

mkdoc "- 10:00 WRAPPED - done"
reset_calls
rc=0; out=$(lsa_run --check "$DOC" 2>&1) || rc=$?
check "check-subagents: worker with a live child -> rc 7" "$rc" "7"
contains "check-subagents: names the child" "$out" "LIVE-SUBAGENT aj1 console-judge Judge j2212a"
not_contains "check-subagents: never says SAFE-TO-CLOSE" "$out" "SAFE-TO-CLOSE"
not_contains "check-subagents: nothing signalled" "$(cat "$CALLS")" "kill"
reset_calls
rc=0; out=$(lsa_run --check --chief "$CDOC" 2>&1) || rc=$?
check "check-subagents: chief with a live child -> rc 7" "$rc" "7"

rm -f "$W/sessions/230.json"
reset_calls
rc=0; out=$(lsa_run --chief "$CDOC" 2>&1) || rc=$?
check "subagents: no session id for the pid (cannot prove idle) -> rc 7" "$rc" "7"
printf '{"pid":230,"sessionId":"%s"}\n' "$LSA_SID" > "$W/sessions/230.json"

jq -nc --arg v "$LSA_KMAX" '{type:"queue-operation",operation:"enqueue",version:$v,timestamp:"2026-10-09T00:01:00.010Z",
    content:"<task-notification>\n<task-id>aj1</task-id>\n<tool-use-id>toolu_J</tool-use-id>\n<status>completed</status>"}' >> "$LSA_PROJ/-fake/$LSA_SID.jsonl"
reset_calls
rc=0; out=$(lsa_run --chief "$CDOC" 2>&1) || rc=$?
check "subagents: chief child finished -> rc 0" "$rc" "0"
exact_count "subagents: chief child finished -> TERM sent" "$(cat "$CALLS")" "kill -TERM 230" "1"
reset_calls
rc=0; out=$(lsa_run "$DOC" 2>&1) || rc=$?
check "subagents: worker child finished -> rc 0" "$rc" "0"
exact_count "subagents: worker child finished -> TERM sent" "$(cat "$CALLS")" "kill -TERM 240" "1"

UNPROBED_BUCKET="$W/unprobed"
UNPROBED_FLEET="$UNPROBED_BUCKET/chief.fleet.json"
mkdir -p "$UNPROBED_BUCKET"
jq -n --arg d "$DOC" '{schema:1,workers:[{doc:$d,label:"N1"}]}' > "$UNPROBED_FLEET"
for unprobed in 2.1.333 2.1.999; do
    printf '{"type":"assistant","timestamp":"2000-01-01T00:05:02.658Z","version":"%s","message":{"content":[{"type":"tool_use","id":"toolu_SYN001","name":"Agent","input":{"run_in_background":"true"}}]}}\n' "$unprobed" > "$LSA_PROJ/-fake/$LSA_SID.jsonl"
    printf '{"agentType":"brief-drafter","isBuiltIn":false,"description":"<text>","toolUseId":"toolu_SYN001","spawnDepth":1,"requestShape":"background","requestNonInteractive":true,"model":"sonnet","pickedEffortModel":"claude-opus-5-5","finished":true}\n' > "$LSA_SUB/agent-agentSYN001.meta.json"
    printf '{"type":"user","isSidechain":true,"agentId":"agentSYN001","timestamp":"2000-01-01T00:06:53.431Z","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_SYN004","content":[{"type":"text","text":"<text>"}]}]},"toolUseResult":{"success":true,"message":"<text>"}}\n' > "$LSA_SUB/agent-agentSYN001.jsonl"
    cat >> "$LSA_PROJ/-fake/$LSA_SID.jsonl" <<'EOF'
{"type":"queue-operation","operation":"enqueue","timestamp":"2000-01-01T00:06:53.521Z","content":"<task-notification>\n<task-id>agentSYN001</task-id>\n<tool-use-id>toolu_SYN001</tool-use-id>\n<output-file>T</output-file>\n<status>completed</status>\n<summary>T</summary>\n<note>T</note>\n<result>T</result>\n<usage><subagent_tokens>84469</subagent_tokens><tool_uses>17</tool_uses><duration_ms>109694</duration_ms></usage>\n</task-notification>"}
EOF
    reset_calls
    rc=0; out=$(lsa_run --check --fleet "$UNPROBED_FLEET" "$DOC" 2>&1) || rc=$?
    check "unprobed $unprobed --check reports the non-retryable refusal" "$rc" "11"
    not_contains "unprobed $unprobed --check never signals" "$(cat "$CALLS")" "kill"
    for attempt in first repeat; do
        rc=0; out=$(lsa_run --fleet "$UNPROBED_FLEET" "$DOC" 2>"$W/unprobed.err") || rc=$?
        check "unprobed $unprobed $attempt close reports the non-retryable refusal" "$rc" "11"
        contains "unprobed $unprobed $attempt first stderr line names the cause for the waiter" "$(head -n 1 "$W/unprobed.err")" "unprobed-version=$unprobed"
        contains "unprobed $unprobed $attempt first stderr line names the required action" "$(head -n 1 "$W/unprobed.err")" "live transcript probe"
    done
    check "unprobed $unprobed close preserves the worker's fleet entry" "$(jq '.workers | length' "$UNPROBED_FLEET")" "1"
    not_contains "unprobed $unprobed closes never signal" "$(cat "$CALLS")" "kill"
    check "unprobed $unprobed closes queue no close record" "$(rec_json)" ""
done
check "unprobed close writes no owed ledger" "$([ -e "$UNPROBED_BUCKET/owed.jsonl" ] && echo present || echo absent)" "absent"

rm -f "$W/sessions/230.json" "$W/sessions/240.json"

# --- 25c. a claudex worker's config dir ---------------------------
# A claudex worker runs with CLAUDE_CONFIG_DIR=<home>/.claude-codex, so its
# sessions/<pid>.json and projects/ live there, not under the chief's
# ~/.claude. The close reads the pid's /proc/<pid>/environ for it. No override
# env is set (CWL_PROJECTS_DIR="" and an empty sessions-dir override fall
# through), and HOME is a fake whose ~/.claude holds nothing.
CX_HOME="$W/cx-home"; CX_CFG="$CX_HOME/.claude-codex"
CX_SID="aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
mkdir -p "$CX_CFG/sessions" "$CX_CFG/projects/-fake/$CX_SID/subagents" "$CX_HOME/.claude"
printf '{"type":"user","timestamp":"2026-10-09T00:00:00.000Z","version":"%s"}\n' "$LSA_KMAX" > "$CX_CFG/projects/-fake/$CX_SID.jsonl"
printf '{"pid":240,"sessionId":"%s"}\n' "$CX_SID" > "$CX_CFG/sessions/240.json"
printf 'HOME=%s\0CLAUDE_CONFIG_DIR=%s\0' "$CX_HOME" "$CX_CFG" > "$W/proc/240/environ"
mkdoc "- 10:00 WRAPPED - done"
reset_calls
rc=0; out=$(HOME="$CX_HOME" CLOSE_WRAPPED_WORKER_SESSIONS_DIR="" CWL_PROJECTS_DIR="" \
    CWL_LIVE_SUBAGENTS_BIN="$HERE/live-subagents.sh" WORKER_SESSION_DIGEST_STEP_BIN="$W/no-such-digest-step.sh" run "$DOC" 2>&1) || rc=$?
check "claudex: session id + projects read from the worker's own CLAUDE_CONFIG_DIR -> rc 0" "$rc" "0"
exact_count "claudex: TERM sent" "$(cat "$CALLS")" "kill -TERM 240" "1"
not_contains "claudex: no 'no usable session id'" "$out" "no usable session id"
rm -rf "$W/proc/240/environ"

# --- a relaunched worker carries a -r<N> session suffix -----
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkdoc "- 10:00 WRAPPED - done"
mkcmdline 260 claude -n "${SESSION_NAME}-r1" work
pgrep_x_stub 260
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "relaunch -r1: the one -r1 session is matched -> rc 0" "$rc" "0"
exact_count "relaunch -r1: TERM sent to the -r1 pid" "$(cat "$CALLS")" "kill -TERM 260" "1"
# the unsuffixed session AND its -r1 relaunch both live: ambiguous, refuse
mkcmdline 261 claude -n "$SESSION_NAME" work
pgrep_x_stub 260 261
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "relaunch -r1 beside the original: 2 matches -> rc 5" "$rc" "5"
check "relaunch -r1 beside the original: nothing signaled" "$(cat "$CALLS")" ""
# a suffix that is not -r<digits> is another session, never this worker's
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 262 claude -n "${SESSION_NAME}-rx" work
mkcmdline 263 claude -n "${SESSION_NAME}-r" work
mkcmdline 264 claude -n "${SESSION_NAME}-extra" work
pgrep_x_stub 262 263 264
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "non -r<N> suffixes are not this worker: CLOSED-ALREADY rc 0" "$rc" "0"
check "non -r<N> suffixes: nothing signaled" "$(cat "$CALLS")" ""

# --- A RESUME doc (label suffix c) closes the ORIGINAL session's window ----
rm -rf "$W/proc"; mkdir -p "$W/proc"
RDOC="$W/HIMMEL-9-N7c-demo-2026-01-01-RESUME.md"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go\n- 10:00 WRAPPED - done\n' > "$RDOC"
mkcmdline 290 claude -n HIMMEL-9-N7-demo work
mkcmdline 291 claude -n HIMMEL-9-N7b-demo work
pgrep_x_stub 290 291
reset_calls
rc=0; out=$(run "$RDOC" 2>&1) || rc=$?
check "resume N7c: the original N7 session is matched -> rc 0" "$rc" "0"
exact_count "resume N7c: TERM sent to the original session only" "$(cat "$CALLS")" "kill -TERM 290" "1"
not_contains "resume N7c: the N7b successor session is never signaled" "$(cat "$CALLS")" "kill -TERM 291"
# the original already exited and only the N7b successor lives: nothing to close, nothing signaled
rm -rf "$W/proc/290"; pgrep_x_stub 291
reset_calls
rc=0; out=$(run "$RDOC" 2>&1) || rc=$?
check "resume N7c, original gone, N7b alive: CLOSED-ALREADY rc 0" "$rc" "0"
contains "resume N7c, original gone: says CLOSED-ALREADY" "$out" "CLOSED-ALREADY"
check "resume N7c, original gone: nothing signaled" "$(cat "$CALLS")" ""
# CLOSED-ALREADY still retires the worker from the fleet manifest
bash "$HERE/fleet-manifest.sh" add "$W/closed-already.fleet.json" --lane native "$RDOC" "$W/HIMMEL-9-N2-other.md"
rc=0; out=$(run --fleet "$W/closed-already.fleet.json" "$RDOC" 2>&1) || rc=$?
check "closed-already: --fleet rc 0" "$rc" "0"
check "closed-already: the manifest keeps only the other worker" "$W/HIMMEL-9-N2-other.md" "$(jq -r '.workers[].doc' "$W/closed-already.fleet.json")"

# A plain N7b doc is its own worker: with its session gone it never claims the live N7 window.
BDOC="$W/HIMMEL-9-N7b-demo-2026-01-01.md"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go\n- 10:00 WRAPPED - done\n' > "$BDOC"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 290 claude -n HIMMEL-9-N7-demo work
pgrep_x_stub 290
reset_calls
rc=0; out=$(run "$BDOC" 2>&1) || rc=$?
check "plain N7b doc, own session gone, N7 alive: rc 0" "$rc" "0"
contains "plain N7b doc: says CLOSED-ALREADY" "$out" "CLOSED-ALREADY"
check "plain N7b doc: the live N7 session is never signaled" "$(cat "$CALLS")" ""
# the legacy -legN7c worker token drops its suffix too
LDOC="$W/HIMMEL-9-demo-legN7c-2026-01-01-RESUME.md"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go\n- 10:00 WRAPPED - done\n' > "$LDOC"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 290 claude -n HIMMEL-9-demo-legN7-2026-01-01 work
pgrep_x_stub 290
reset_calls
rc=0; out=$(run "$LDOC" 2>&1) || rc=$?
check "legacy legN7c resume doc: the original legN7 session is matched -> rc 0" "$rc" "0"
exact_count "legacy legN7c resume doc: TERM sent to the original session" "$(cat "$CALLS")" "kill -TERM 290" "1"
# the capture finds the transcript of the session that actually matched (the original N7 name)
ESW_SBR="$W/esw-sbR"; mkdir -p "$ESW_SBR/vault" "$ESW_SBR/proj" "$ESW_SBR/home" "$W/esw-projectsR"
{
    printf '%s\n' "{\"customTitle\":\"HIMMEL-9-N7-demo\",\"cwd\":\"$ESW_SBR/proj\",\"timestamp\":\"2026-06-17T00:00:00Z\"}"
    printf '%s\n' "{\"timestamp\":\"2026-06-17T00:00:00Z\",\"cwd\":\"$ESW_SBR/proj\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"line one\\nline two\"}]}}"
} > "$W/esw-projectsR/sess-nR.jsonl"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 290 claude -n HIMMEL-9-N7-demo work
pgrep_x_stub 290
reset_calls
rc=0
out=$(HOME="$ESW_SBR/home" LUNA_VAULT_PATH="$ESW_SBR/vault" OBSIDIAN_API_KEY="" \
    CLAUDE_PROJECT_DIR="$ESW_SBR/proj" OSTYPE="linux-gnu" OS="" \
    CWL_ESW_BIN="$REAL_ESW" CWL_PROJECTS_DIR="$W/esw-projectsR" \
    run "$RDOC" 2>&1) || rc=$?
check "resume N7c: a session-note capture still closes -> rc 0" "$rc" "0"
check "resume N7c: the record carries the original session's transcript" "$(rec_field transcript)" "$W/esw-projectsR/sess-nR.jsonl"
HOME="$ESW_SBR/home" LUNA_VAULT_PATH="$ESW_SBR/vault" OBSIDIAN_API_KEY="" \
    CLAUDE_PROJECT_DIR="$ESW_SBR/proj" OSTYPE="linux-gnu" OS="" CWL_ESW_BIN="$REAL_ESW" sweep_now
check "resume N7c: the original session's transcript is found and its note written" "$(find "$ESW_SBR/vault/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')" "1"

# A replaced window closes independently of its successor. Every pid and lock here is a fixture.
HP="$W/HIMMEL-9-N90-demo-2026-01-01.md"
HS="$W/HIMMEL-9-N90b-demo-2026-01-01-RESUME.md"
HT="$W/HIMMEL-9-N90c-demo-2026-01-01-RESUME.md"
printf '# worker\n\n## Results\n' > "$HS"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 390 claude -n HIMMEL-9-N90b-demo-2026-01-01 work
pgrep_x_stub 390
# Legacy shared-results layout: no hand-off WRAPPED, successor token unquoted.
# shellcheck disable=SC2016  # literal fixture token delimiters
printf '# worker\n\n## Results\n\n- 09:00 LIVE - release-token `fixture-pid100`\n- 10:00 BLOCKED - context hand-off to %s\n- 11:00 LIVE - resumed, release-token fixture-pid200\n- 12:00 WRAPPED - done\n' "$HS" > "$HP"
reset_calls
rc=0; out=$(run "$HS" 2>&1) || rc=$?
check "handoff: markerless RESUME reads completed shared Results (base rc 4)" "$rc" "0"
exact_count "handoff: completed successor is signaled once" "$(cat "$CALLS")" "kill -TERM 390" "1"

# The predecessor and successor are both visible; only the predecessor may be signaled.
mkcmdline 389 claude -n HIMMEL-9-N90-demo-2026-01-01 work
pgrep_x_stub 389 390
printf '# worker\n\n## Results\n\n- 09:00 LIVE - started\n- 10:00 WRAPPED - hand-off to %s\n' "$HS" > "$HP"
printf '# worker\n\n## Results\n\n- 11:00 LIVE - resumed\n' > "$HS"
acq_out="$(HANDOVER_DIR="$W/handover-root" bash "$QL" acquire "$HS" "cwl-test-holder" 2>&1)"
# shellcheck disable=SC2016  # literal fixture token delimiters
token="$(printf '%s' "$acq_out" | sed -n 's/.*release-token: `\([^`]*\)`.*/\1/p')"
check "handoff setup: successor lock acquired" "$([ -n "$token" ] && echo yes)" "yes"
check "handoff setup: successor lock is held" "$(HANDOVER_DIR="$W/handover-root" bash "$QL" status "$HS" >/dev/null 2>&1 && echo free || echo held)" "held"
reset_calls
rc=0; out=$(run "$HP" 2>&1) || rc=$?
check "handoff: named live successor lock permits predecessor close (base rc 3)" "$rc" "0"
exact_count "handoff: predecessor alone is signaled" "$(cat "$CALLS")" "kill -TERM 389" "1"
not_contains "handoff: held successor is never signaled" "$(cat "$CALLS")" "kill -TERM 390"
# The successor works on the same PR: the predecessor's close reaps none of its scratch.
printf '# worker\n\n## Results\n\n- 09:00 LIVE - started\n- 09:50 READY - PR 7 abc GREEN\n- 10:00 WRAPPED - hand-off to %s\n' "$HS" > "$HP"
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$HP" 2>&1) || rc=$?
check "handoff: predecessor with a held successor still closes" "$rc" "0"
check "handoff: the record names the predecessor and its successor" "$(rec_field predecessor) $(rec_field named_successor)" "1 $HS"
sweep_now
check "handoff: held successor means no /tmp reap" "$(wc -c < "$CALLS.reap" | tr -d ' ')" "0"
check "handoff: the sweep records kept-successor" "$(rec_field reap)" "kept-successor"
mkcmdline 389 claude -n HIMMEL-9-N90-demo-2026-01-01 work
printf '# worker\n\n## Results\n\n- 09:00 LIVE - started\n- 10:00 WRAPPED - hand-off to %s\n' "$(basename "$HS")" > "$HP"
reset_calls
rc=0; out=$(cd "$(dirname "$HP")" && run "$(basename "$HP")" 2>&1) || rc=$?
check "handoff: a close given a relative doc path records its successor by absolute path" "$rc $(rec_field named_successor)" "0 $HS"
[ -n "$token" ] && HANDOVER_DIR="$W/handover-root" bash "$QL" release "$HS" "$token" >/dev/null 2>&1

# A second successor is not an ambiguity about the predecessor's own window.
printf '# worker\n\n## Results\n\n- 11:30 LIVE - resumed\n' > "$HT"
printf '# worker\n\n## Results\n\n- 09:00 LIVE - started\n- 10:00 WRAPPED - hand-off to %s\n' "$HT" > "$HP"
reset_calls
rc=0; out=$(run "$HP" 2>&1) || rc=$?
check "handoff: newest of two successors permits predecessor close (base rc 5)" "$rc" "0"
exact_count "handoff: multiple successors still signal only predecessor" "$(cat "$CALLS")" "kill -TERM 389" "1"
not_contains "handoff: older successor is never signaled" "$(cat "$CALLS")" "kill -TERM 390"
rm -f "$HT"

# Existing context-guard output left BLOCKED, not WRAPPED, on the outgoing worker.
printf '# worker\n\n## Results\n\n- 09:00 LIVE - started\n- 10:00 BLOCKED - context 34 percent, RESUME written: %s\n' "$HS" > "$HP"
reset_calls
rc=0; out=$(run "$HP" 2>&1) || rc=$?
check "handoff: final context BLOCKED naming successor closes predecessor (base rc 4)" "$rc" "0"
exact_count "handoff: BLOCKED hand-off signals predecessor alone" "$(cat "$CALLS")" "kill -TERM 389" "1"
not_contains "handoff: BLOCKED hand-off never signals successor" "$(cat "$CALLS")" "kill -TERM 390"

printf '# worker\n\n## Results\n\n- 09:00 LIVE - started\n- 10:00 BLOCKED - context 34 percent, RESUME written: %s\n- 10:30 HALTED - fleet pause\n' "$HS" > "$HP"
reset_calls
rc=0; out=$(run "$HP" 2>&1) || rc=$?
check "halt after a named hand-off: the HALTED tail is not finished (rc 4)" "$rc" "4"
check "halt after a named hand-off: nothing signaled" "$(cat "$CALLS")" ""

# Safety controls: a named file alone and an unrelated held sibling prove no hand-off.
printf '# worker\n\n## Results\n\n- 10:00 BLOCKED - waiting for review\n' > "$HP"
rm -f "$HS"
reset_calls
rc=0; out=$(run "$HP" 2>&1) || rc=$?
check "handoff: BLOCKED without successor still refuses" "$rc" "4"
check "handoff: BLOCKED without successor signals nothing" "$(cat "$CALLS")" ""
printf '# worker\n\n## Results\n' > "$HS"
printf '# worker\n\n## Results\n\n- 10:00 LIVE - unfinished work, next doc %s\n' "$HS" > "$HP"
reset_calls
rc=0; out=$(run "$HP" 2>&1) || rc=$?
check "handoff: unfinished LIVE naming successor still refuses" "$rc" "4"
check "handoff: unfinished LIVE signals nothing" "$(cat "$CALLS")" ""
printf '# worker\n\n## Results\n\n- 10:00 WRAPPED - done, no hand-off\n' > "$HP"
acq_out="$(HANDOVER_DIR="$W/handover-root" bash "$QL" acquire "$HS" "cwl-test-holder" 2>&1)"
# shellcheck disable=SC2016  # literal fixture token delimiters
token="$(printf '%s' "$acq_out" | sed -n 's/.*release-token: `\([^`]*\)`.*/\1/p')"
check "handoff setup: sibling lock acquired" "$([ -n "$token" ] && echo yes)" "yes"
check "handoff setup: sibling lock is held" "$(HANDOVER_DIR="$W/handover-root" bash "$QL" status "$HS" >/dev/null 2>&1 && echo free || echo held)" "held"
reset_calls
rc=0; out=$(run "$HP" 2>&1) || rc=$?
check "handoff: true sibling lock without named hand-off still refuses" "$rc" "3"
check "handoff: true sibling lock signals nothing" "$(cat "$CALLS")" ""
[ -n "$token" ] && HANDOVER_DIR="$W/handover-root" bash "$QL" release "$HS" "$token" >/dev/null 2>&1
rm -f "$HP" "$HS"

# An equal-label hand-off (<stem>.md to <stem>-RESUME.md): the successor runs under the predecessor's
# own session name, so a name match cannot tell them apart and the successor's lock keeps it refused.
EP="$W/HIMMEL-9-N8-demo-2026-01-01.md"
ES="$W/HIMMEL-9-N8-demo-2026-01-01-RESUME.md"
printf '# worker\n\n## Results\n\n- 09:00 LIVE - started\n- 10:00 BLOCKED - context hand-off to %s\n' "$ES" > "$EP"
printf '# worker\n\n## Results\n\n- 11:00 LIVE - resumed\n' > "$ES"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 331 claude -n HIMMEL-9-N8-demo-2026-01-01 work
pgrep_x_stub 331
acq_out="$(HANDOVER_DIR="$W/handover-root" bash "$QL" acquire "$ES" "cwl-test-holder" 2>&1)"
# shellcheck disable=SC2016  # literal fixture token delimiters
token="$(printf '%s' "$acq_out" | sed -n 's/.*release-token: `\([^`]*\)`.*/\1/p')"
check "same-name handoff setup: successor lock acquired" "$([ -n "$token" ] && echo yes)" "yes"
check "same-name handoff setup: successor lock is held" "$(HANDOVER_DIR="$W/handover-root" bash "$QL" status "$ES" >/dev/null 2>&1 && echo free || echo held)" "held"
reset_calls
rc=0; out=$(run "$EP" 2>&1) || rc=$?
check "same-name handoff: a session sharing the successor's name refuses (base rc 3)" "$rc" "3"
not_contains "same-name handoff: the successor's window is never signaled" "$(cat "$CALLS")" "kill -TERM 331"
[ -z "$token" ] || HANDOVER_DIR="$W/handover-root" bash "$QL" release "$ES" "$token" >/dev/null 2>&1
rm -f "$EP" "$ES"

# A BLOCKED tail closes only when that bullet is the hand-off itself: hand-off, LIVE, then an
# ordinary BLOCKED for CI is a working worker.
printf '# worker\n\n## Results\n' > "$HS"
printf '# worker\n\n## Results\n\n- 09:00 LIVE - started\n- 10:00 BLOCKED - context hand-off to %s\n- 11:00 LIVE - working again\n- 12:00 BLOCKED - waiting on CI\n' "$HS" > "$HP"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 389 claude -n HIMMEL-9-N90-demo-2026-01-01 work
pgrep_x_stub 389
reset_calls
rc=0; out=$(run "$HP" 2>&1) || rc=$?
check "handoff: a later ordinary BLOCKED does not close the worker (base rc 0)" "$rc" "4"
check "handoff: a later ordinary BLOCKED signals nothing" "$(cat "$CALLS")" ""

# The worker's own final hand-off appended at EOF lands below a ruling heading and still counts.
printf '# worker\n\n## Results\n\n- 11:00 LIVE - resumed\n' > "$HS"
printf '# worker\n\n## Results\n\n- 09:00 LIVE - started\n\n## Chief Rulings\n\n- 10:00 BLOCKED - context hand-off to %s\n' "$HS" > "$HP"
reset_calls
rc=0; out=$(run "$HP" 2>&1) || rc=$?
check "handoff: a BLOCKED hand-off appended below a ruling heading closes the predecessor" "$rc" "0"
exact_count "handoff: that predecessor is signaled" "$(cat "$CALLS")" "kill -TERM 389" "1"
# ...and an ordinary BLOCKED appended below a ruling heading after the hand-off is a working worker.
printf '# worker\n\n## Results\n\n- 10:00 BLOCKED - context hand-off to %s\n- 11:00 LIVE - working again\n\n## Chief Rulings\n\n- 12:00 BLOCKED - waiting on CI\n' "$HS" > "$HP"
reset_calls
rc=0; out=$(run "$HP" 2>&1) || rc=$?
check "handoff: an ordinary BLOCKED below a ruling heading does not close the worker" "$rc" "4"
check "handoff: that ordinary BLOCKED signals nothing" "$(cat "$CALLS")" ""

# Closing a predecessor whose successor still runs must leave the worktree the successor works in.
# shellcheck disable=SC2016  # literal fixture backticks around the worktree path
printf '# worker\n\n## Results\n\n- 09:00 LIVE - started, worktree: `%s`\n- 10:00 WRAPPED - hand-off to %s\n' "$WT/.claude/worktrees/demo" "$HS" > "$HP"
printf '# worker\n\n## Results\n\n- 11:00 LIVE - resumed\n' > "$HS"
acq_out="$(HANDOVER_DIR="$W/handover-root" bash "$QL" acquire "$HS" "cwl-test-holder" 2>&1)"
# shellcheck disable=SC2016  # literal fixture token delimiters
token="$(printf '%s' "$acq_out" | sed -n 's/.*release-token: `\([^`]*\)`.*/\1/p')"
check "handoff worktree setup: successor lock acquired" "$([ -n "$token" ] && echo yes)" "yes"
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$HP" 2>&1) || rc=$?
check "handoff worktree: the predecessor still closes" "$rc" "0"
exact_count "handoff worktree: the predecessor is signaled" "$(cat "$CALLS")" "kill -TERM 389" "1"
mkipj
CWL_IPJSON="$IPJ" sweep_now
not_contains "handoff worktree: the live successor's worktree is not pruned" "$(cat "$CALLS")" "clean.sh"
check "handoff worktree: the sweep records prune=kept-successor" "$(rec_field prune)" "kept-successor"
check "handoff worktree: the live successor keeps the worktree's plugin entries" "$(ipj_demo)" "4"
mkcmdline 389 claude -n HIMMEL-9-N90-demo-2026-01-01 work
[ -z "$token" ] || HANDOVER_DIR="$W/handover-root" bash "$QL" release "$HS" "$token" >/dev/null 2>&1
rm -f "$HP" "$HS"

# A relaunch writes its record under a second Results heading: its hand-off there still names the
# successor, so a running successor keeps the /tmp scratch and the worktree.
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 390 claude -n HIMMEL-9-N90b-demo-2026-01-01 work
mkcmdline 391 claude -n HIMMEL-9-N90c-demo-2026-01-01 work
pgrep_x_stub 390 391
# shellcheck disable=SC2016  # literal fixture backticks around the worktree path
printf '# worker\n\n## Results\n\n- 11:00 LIVE - resumed, worktree: `%s`\n- 11:30 READY - PR 7 abc GREEN\n\n## Notes\n\n## Results (relaunch)\n\n- 12:00 WRAPPED - hand-off to %s\n' "$WT/.claude/worktrees/demo" "$HT" > "$HS"
printf '# worker\n\n## Results\n\n- 12:30 LIVE - resumed\n' > "$HT"
acq_out="$(HANDOVER_DIR="$W/handover-root" bash "$QL" acquire "$HT" "cwl-test-holder" 2>&1)"
# shellcheck disable=SC2016  # literal fixture token delimiters
token="$(printf '%s' "$acq_out" | sed -n 's/.*release-token: `\([^`]*\)`.*/\1/p')"
check "relaunch setup: successor lock acquired" "$([ -n "$token" ] && echo yes)" "yes"
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$HS" 2>&1) || rc=$?
check "relaunch: the predecessor closes" "$rc" "0"
sweep_now
not_contains "relaunch: the successor is never signaled" "$(cat "$CALLS")" "kill -TERM 391"
check "relaunch: a second-heading hand-off to a held successor reaps no /tmp" "$(wc -c < "$CALLS.reap" | tr -d ' ')" "0"
not_contains "relaunch: a second-heading hand-off to a held successor prunes nothing" "$(cat "$CALLS")" "clean.sh"
mkcmdline 390 claude -n HIMMEL-9-N90b-demo-2026-01-01 work

# The later-letter guard reads no Results: an unnamed later RESUME holding its lock keeps both.
# shellcheck disable=SC2016  # literal fixture backticks around the worktree path
printf '# worker\n\n## Results\n\n- 11:00 LIVE - resumed, worktree: `%s`\n- 11:30 READY - PR 7 abc GREEN\n- 12:00 WRAPPED - done\n' "$WT/.claude/worktrees/demo" > "$HS"
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$HS" 2>&1) || rc=$?
check "later-letter lock: the worker closes" "$rc" "0"
sweep_now
check "later-letter lock: a later RESUME holding its lock means no /tmp reap" "$(wc -c < "$CALLS.reap" | tr -d ' ')" "0"
not_contains "later-letter lock: a later RESUME holding its lock means no prune" "$(cat "$CALLS")" "clean.sh"
mkcmdline 390 claude -n HIMMEL-9-N90b-demo-2026-01-01 work
[ -z "$token" ] || HANDOVER_DIR="$W/handover-root" bash "$QL" release "$HT" "$token" >/dev/null 2>&1

# ...and a later RESUME not yet locked that names this worktree as its resume_cwd keeps both too.
printf -- '---\nresume_cwd: %s\n---\n\n# worker\n\n## Results\n' "$WT/.claude/worktrees/demo" > "$HT"
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$HS" 2>&1) || rc=$?
check "later-letter cwd: the worker closes" "$rc" "0"
sweep_now
check "later-letter cwd: a later RESUME naming this worktree means no /tmp reap" "$(wc -c < "$CALLS.reap" | tr -d ' ')" "0"
not_contains "later-letter cwd: a later RESUME naming this worktree means no prune" "$(cat "$CALLS")" "clean.sh"
mkcmdline 390 claude -n HIMMEL-9-N90b-demo-2026-01-01 work

# RED CONTROL: an unlocked later RESUME that names another worktree leaves the reap and the prune on.
printf -- '---\nresume_cwd: %s\n---\n\n# worker\n\n## Results\n' "$WT/.claude/worktrees/other" > "$HT"
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$HS" 2>&1) || rc=$?
check "later-letter control: the worker closes" "$rc" "0"
sweep_now
contains "later-letter control: the /tmp reap runs" "$(cat "$CALLS.reap")" "tmp-reap"
contains "later-letter control: the prune runs" "$(cat "$CALLS")" "clean.sh"
mkcmdline 390 claude -n HIMMEL-9-N90b-demo-2026-01-01 work

# A later RESUME that takes its lock while the sweep's digest runs still keeps the scratch and
# the worktree: the sweep reads the successor state again after the digest.
printf '#!/usr/bin/env bash\nHANDOVER_DIR=%q bash %q acquire %q cwl-test-holder > %q 2>&1\necho digest=skipped:test\n' \
    "$W/handover-root" "$QL" "$HT" "$W/digest-acq.out" > "$W/digest-lock-stub.sh"
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run "$HS" 2>&1) || rc=$?
check "late lock: the worker closes" "$rc" "0"
WORKER_SESSION_DIGEST_STEP_BIN="$W/digest-lock-stub.sh" sweep_now
check "late lock: the lock was taken during the digest" "$(rec_field digest)" "digest=skipped:test"
not_contains "late lock: a lock taken during the digest means no reap" "$(cat "$CALLS.reap")" "tmp-reap"
not_contains "late lock: a lock taken during the digest means no prune" "$(cat "$CALLS")" "clean.sh"
check "late lock: the sweep records kept-successor" "$(rec_field reap)/$(rec_field prune)" "kept-successor/kept-successor"
mkcmdline 390 claude -n HIMMEL-9-N90b-demo-2026-01-01 work
# shellcheck disable=SC2016  # literal fixture token delimiters
token="$(sed -n 's/.*release-token: `\([^`]*\)`.*/\1/p' "$W/digest-acq.out" 2>/dev/null)"
[ -z "$token" ] || HANDOVER_DIR="$W/handover-root" bash "$QL" release "$HT" "$token" >/dev/null 2>&1
rm -f "$HS" "$HT"

# --- a worker relaunched under <stem>-RESUME closes like any other ---
# WRAPPED lands on the ORIGINAL doc; the live window is named <stem>-RESUME.
# release tokens as a worker's LIVE bullet quotes them: the predecessor's (TK1) and the successor's (TK2)
TK1="\`cwl-host-pid100\`"
TK2="\`cwl-host-pid200\`"
ORIG8="$W/HIMMEL-9-N8-demo-2026-01-01.md"
RES8="$W/HIMMEL-9-N8-demo-2026-01-01-RESUME.md"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go\n- 10:00 WRAPPED - done\n' > "$ORIG8"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 330 claude -n HIMMEL-9-N8-demo-2026-01-01-RESUME work
pgrep_x_stub 330
reset_calls
rc=0; out=$(run "$ORIG8" 2>&1) || rc=$?
check "8424: WRAPPED original doc + live <stem>-RESUME session -> rc 0" "$rc" "0"
exact_count "8424: TERM sent to the -RESUME session" "$(cat "$CALLS")" "kill -TERM 330" "1"
# the RESUME doc has no marker of its own: WRAPPED is read from the original doc, which holds a
# marker bullet written after the hand-off bullet that names the RESUME doc (hand-off evidence)
printf '# worker\n\n## Results (newest at the bottom)\n' > "$RES8"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n- 10:00 WRAPPED - hand-off to %s\n- 11:00 LIVE - resumed, release-token %s\n- 12:00 WRAPPED - done\n' "$TK1" "$(basename "$RES8")" "$TK2" > "$ORIG8"
reset_calls
rc=0; out=$(run "$RES8" 2>&1) || rc=$?
check "8424: RESUME doc with no marker, original WRAPPED -> rc 0" "$rc" "0"
exact_count "8424: RESUME doc: TERM sent to the -RESUME session" "$(cat "$CALLS")" "kill -TERM 330" "1"
# negative: the RESUME doc's own newest marker wins over a WRAPPED original (resumed worker still going)
printf '# worker\n\n## Results (newest at the bottom)\n\n- 11:00 LIVE - resumed\n' > "$RES8"
reset_calls
rc=0; out=$(run "$RES8" 2>&1) || rc=$?
check "8424: RESUME doc tail LIVE, original WRAPPED -> still rc 4" "$rc" "4"
check "8424: RESUME doc tail LIVE: nothing signaled" "$(cat "$CALLS")" ""
# negative: the original doc's WRAPPED is stale while its RESUME doc's newest marker is LIVE (both locks free)
reset_calls
rc=0; out=$(run "$ORIG8" 2>&1) || rc=$?
check "8424: original WRAPPED but RESUME doc tail LIVE -> rc 4" "$rc" "4"
check "8424: RESUME doc tail LIVE, closing the original: nothing signaled" "$(cat "$CALLS")" ""
# negative: the original doc's close refuses while the RESUME doc's lock is held
acq_out="$(HANDOVER_DIR="$W/handover-root" bash "$QL" acquire "$RES8" "cwl-test-holder" 2>&1)"
token="$(printf '%s' "$acq_out" | sed -n "s/.*release-token: \`\([^\`]*\)\`.*/\\1/p")"
reset_calls
rc=0; out=$(run "$ORIG8" 2>&1) || rc=$?
check "8424: original WRAPPED but RESUME doc lock held -> rc 3" "$rc" "3"
check "8424: RESUME lock held: nothing signaled" "$(cat "$CALLS")" ""
[ -n "$token" ] && HANDOVER_DIR="$W/handover-root" bash "$QL" release "$RES8" "$token" >/dev/null 2>&1
# negative: a plain worker with no RESUME session still closes by its own name
rm -rf "$W/proc"; mkdir -p "$W/proc"
rm -f "$RES8"
mkcmdline 331 claude -n HIMMEL-9-N8-demo-2026-01-01 work
pgrep_x_stub 331
reset_calls
rc=0; out=$(run "$ORIG8" 2>&1) || rc=$?
check "8424: original-stem session still closes a non-RESUME worker -> rc 0" "$rc" "0"
exact_count "8424: original-stem session TERMed" "$(cat "$CALLS")" "kill -TERM 331" "1"
# negative: an unrelated -RESUME session is never matched
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 332 claude -n HIMMEL-9-N88-demo-2026-01-01-RESUME work
pgrep_x_stub 332
reset_calls
rc=0; out=$(run "$ORIG8" 2>&1) || rc=$?
check "8424: an unrelated -RESUME session: CLOSED-ALREADY rc 0" "$rc" "0"
check "8424: an unrelated -RESUME session is never signaled" "$(cat "$CALLS")" ""
# the undated name and the legacy-family derived name gain -RESUME too
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 333 claude -n HIMMEL-9-N8-demo-RESUME work
pgrep_x_stub 333
reset_calls
rc=0; out=$(run "$ORIG8" 2>&1) || rc=$?
check "8424: undated <name>-RESUME session on the original doc -> rc 0" "$rc" "0"
exact_count "8424: undated -RESUME session TERMed" "$(cat "$CALLS")" "kill -TERM 333" "1"
LORIG8="$W/HIMMEL-9-demo-legN8-2026-01-01.md"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go\n- 10:00 WRAPPED - done\n' > "$LORIG8"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 334 claude -n HIMMEL-9-N8-demo-RESUME work
pgrep_x_stub 334
reset_calls
rc=0; out=$(run "$LORIG8" 2>&1) || rc=$?
check "8424: legacy-family derived <name>-RESUME session on the original doc -> rc 0" "$rc" "0"
exact_count "8424: legacy-family -RESUME session TERMed" "$(cat "$CALLS")" "kill -TERM 334" "1"

# a successor letter in the RESUME doc's label (N18b) still finds the original (N18), both ways
ORIGL="$W/HIMMEL-9-N18-demo-2026-01-01.md"
RESL="$W/HIMMEL-9-N18b-demo-2026-01-01-RESUME.md"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n- 10:00 WRAPPED - hand-off to %s\n- 11:00 LIVE - resumed, release-token %s\n- 12:00 WRAPPED - done\n' "$TK1" "$(basename "$RESL")" "$TK2" > "$ORIGL"
printf '# worker\n\n## Results (newest at the bottom)\n' > "$RESL"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 340 claude -n HIMMEL-9-N18b-demo-2026-01-01 work
pgrep_x_stub 340
reset_calls
rc=0; out=$(run "$RESL" 2>&1) || rc=$?
check "8424: N18b RESUME doc, N18 original WRAPPED, live N18b session -> rc 0" "$rc" "0"
exact_count "8424: N18b RESUME doc: the N18b session TERMed once" "$(cat "$CALLS")" "kill -TERM 340" "1"
reset_calls
rc=0; out=$(run "$ORIGL" 2>&1) || rc=$?
check "8424: N18 original doc finds its N18b successor and the live session -> rc 0" "$rc" "0"
exact_count "8424: N18 original doc: the N18b session TERMed once" "$(cat "$CALLS")" "kill -TERM 340" "1"
# negative: a successor just launched after a hand-off. The RESUME doc was written first, then the
# original's hand-off WRAPPED named it (the last marker bullet), then a bus adopt touched the original;
# the live N18b session has written nothing yet. Neither doc closes: a TERM would kill the starting successor.
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go\n- 10:00 WRAPPED - hand-off to %s\n- 10:05 bus-adopt: N18b adopted the chief\n' "$RESL" > "$ORIGL"
reset_calls
rc=0; out=$(run "$RESL" 2>&1) || rc=$?
check "8424: hand-off WRAPPED naming the RESUME doc is no evidence, RESUME doc -> rc 4" "$rc" "4"
check "8424: hand-off WRAPPED, RESUME doc: nothing signaled" "$(cat "$CALLS")" ""
reset_calls
rc=0; out=$(run "$ORIGL" 2>&1) || rc=$?
check "8424: hand-off WRAPPED naming the RESUME doc is no evidence, original -> rc 4" "$rc" "4"
check "8424: hand-off WRAPPED, original: nothing signaled" "$(cat "$CALLS")" ""
# negative: no bullet of the original names the RESUME doc at all
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go\n- 10:00 WRAPPED - done\n' > "$ORIGL"
reset_calls
rc=0; out=$(run "$RESL" 2>&1) || rc=$?
check "8424: no bullet names the RESUME doc, RESUME doc -> rc 4" "$rc" "4"
check "8424: no bullet names the RESUME doc, RESUME doc: nothing signaled" "$(cat "$CALLS")" ""
reset_calls
rc=0; out=$(run "$ORIGL" 2>&1) || rc=$?
check "8424: no bullet names the RESUME doc, original -> rc 4" "$rc" "4"
check "8424: no bullet names the RESUME doc, original: nothing signaled" "$(cat "$CALLS")" ""
# negative: a vault shape seen live. A BLOCKED bullet names the RESUME stem in prose, then a WRAPPED that does not
# name it: no marker after the hand-off was written by a successor, so neither doc closes
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n- 10:00 BLOCKED - waiting on %s\n- 10:30 WRAPPED - done\n' "$TK1" "$(basename "$RESL" .md)" > "$ORIGL"
for d in "$RESL" "$ORIGL"; do
    reset_calls
    rc=0; out=$(run "$d" 2>&1) || rc=$?
    check "8424: BLOCKED naming the RESUME stem then a WRAPPED not naming it, $(basename "$d") -> rc 4" "$rc" "4"
    check "8424: BLOCKED/WRAPPED shape, $(basename "$d"): nothing signaled" "$(cat "$CALLS")" ""
done
# negative: the LIVE after the hand-off reuses the predecessor's release token, so it is not the successor's
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n- 10:00 WRAPPED - hand-off to %s\n- 11:00 LIVE - resumed, release-token %s\n- 12:00 WRAPPED - done\n' "$TK1" "$(basename "$RESL")" "$TK1" > "$ORIGL"
for d in "$RESL" "$ORIGL"; do
    reset_calls
    rc=0; out=$(run "$d" 2>&1) || rc=$?
    check "8424: successor LIVE reusing the predecessor's token, $(basename "$d") -> rc 4" "$rc" "4"
    check "8424: reused token, $(basename "$d"): nothing signaled" "$(cat "$CALLS")" ""
done
# negative: a booting successor behind an earlier unrelated WRAPPED. The predecessor wrapped once, was relocked
# under a new token (pid150), and only then handed off (the BLOCKED bullet names the stem, the WRAPPED after it
# is the hand-off). Without the named anchor the first WRAPPED is taken as the hand-off, pid150 reads as a
# successor LIVE and the later WRAPPED as its close: a TERM would kill the booting successor.
TK3="\`cwl-host-pid150\`"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n- 09:30 WRAPPED - first wrap\n- 09:45 LIVE - relocked, release-token %s\n- 10:00 BLOCKED - waiting on %s\n- 10:30 WRAPPED - hand-off\n' "$TK1" "$TK3" "$(basename "$RESL" .md)" > "$ORIGL"
for d in "$RESL" "$ORIGL"; do
    reset_calls
    rc=0; out=$(run "$d" 2>&1) || rc=$?
    check "8424: an earlier WRAPPED before the hand-off anchor, $(basename "$d") -> rc 4" "$rc" "4"
    check "8424: earlier WRAPPED before the anchor, $(basename "$d"): nothing signaled" "$(cat "$CALLS")" ""
done
# negative: a new-token LIVE and a WRAPPED that sit only in a later section (## Notes), never in ## Results
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n- 10:00 WRAPPED - hand-off to %s\n\n## Notes\n\n- 11:00 LIVE - resumed, release-token %s\n- 12:00 WRAPPED - done\n' "$TK1" "$(basename "$RESL")" "$TK2" > "$ORIGL"
for d in "$RESL" "$ORIGL"; do
    reset_calls
    rc=0; out=$(run "$d" 2>&1) || rc=$?
    check "8424: new-token LIVE + WRAPPED only under ## Notes, $(basename "$d") -> rc 4" "$rc" "4"
    check "8424: ## Notes evidence, $(basename "$d"): nothing signaled" "$(cat "$CALLS")" ""
done
# negative: the Results tail is not a WRAPPED. A WRAPPED of the successor sits in Results, then the worker
# is relocked (a later LIVE); a bullet mentioning WRAPPED in a later ## Notes section makes the whole-file tail
# read WRAPPED, so the close must read the terminal marker of ## Results alone. Both docs refuse, nothing signaled.
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n- 10:00 WRAPPED - hand-off to %s\n- 11:00 LIVE - resumed, release-token %s\n- 12:00 WRAPPED - done\n- 12:30 LIVE - relocked, release-token %s\n\n## Notes\n\n- 13:00 WRAPPED - a note about the wrap\n' "$TK1" "$(basename "$RESL")" "$TK2" "$TK2" > "$ORIGL"
for d in "$RESL" "$ORIGL"; do
    reset_calls
    rc=0; out=$(run "$d" 2>&1) || rc=$?
    check "8424: a WRAPPED bullet in ## Notes behind a LIVE Results tail, $(basename "$d") -> rc 4" "$rc" "4"
    check "8424: Notes-bullet WRAPPED, $(basename "$d"): nothing signaled" "$(cat "$CALLS")" ""
done
# negative: a LIVE follows the WRAPPED used as evidence, inside Results itself
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n- 10:00 WRAPPED - hand-off to %s\n- 11:00 LIVE - resumed, release-token %s\n- 12:00 WRAPPED - done\n- 12:30 LIVE - relocked, release-token %s\n' "$TK1" "$(basename "$RESL")" "$TK2" "$TK2" > "$ORIGL"
for d in "$RESL" "$ORIGL"; do
    reset_calls
    rc=0; out=$(run "$d" 2>&1) || rc=$?
    check "8424: a LIVE after the evidence WRAPPED in Results, $(basename "$d") -> rc 4" "$rc" "4"
    check "8424: LIVE after WRAPPED, $(basename "$d"): nothing signaled" "$(cat "$CALLS")" ""
done
# negative: a successor LIVE with a new token but no WRAPPED after it (still going)
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n- 10:00 WRAPPED - hand-off to %s\n- 11:00 LIVE - resumed, release-token %s\n' "$TK1" "$(basename "$RESL")" "$TK2" > "$ORIGL"
reset_calls
rc=0; out=$(run "$RESL" 2>&1) || rc=$?
check "8424: new-token LIVE with no WRAPPED after it, RESUME doc -> rc 4" "$rc" "4"
# positive control: the same hand-off, a new-token LIVE, then WRAPPED done closes from both docs
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n- 10:00 WRAPPED - hand-off to %s\n- 11:00 LIVE - resumed, release-token %s\n- 12:00 WRAPPED - done\n' "$TK1" "$(basename "$RESL")" "$TK2" > "$ORIGL"
for d in "$RESL" "$ORIGL"; do
    reset_calls
    rc=0; out=$(run "$d" 2>&1) || rc=$?
    check "8424: hand-off, new-token LIVE, WRAPPED done, $(basename "$d") -> rc 0" "$rc" "0"
    exact_count "8424: new-token evidence, $(basename "$d"): the N18b session TERMed once" "$(cat "$CALLS")" "kill -TERM 340" "1"
done
# positive: the writers append at the end of the file, so after a ruling section arrives (## Chief Rulings is added
# at the end by inbox-send) the successor's LIVE and WRAPPED sit below it; both docs still close
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n- 10:00 WRAPPED - hand-off to %s\n\n## Chief Rulings\n\n- 10:30 ruling: carry on\n- 11:00 LIVE - resumed, release-token %s\n- 12:00 WRAPPED - done\n' "$TK1" "$(basename "$RESL")" "$TK2" > "$ORIGL"
for d in "$RESL" "$ORIGL"; do
    reset_calls
    rc=0; out=$(run "$d" 2>&1) || rc=$?
    check "8424: successor LIVE and WRAPPED appended below ## Chief Rulings, $(basename "$d") -> rc 0" "$rc" "0"
    exact_count "8424: end-of-file append layout, $(basename "$d"): the N18b session TERMed once" "$(cat "$CALLS")" "kill -TERM 340" "1"
done
# negative: the original is WRAPPED but its -RESUME sibling carries markers of its own whose Results tail is LIVE
# while a ## Notes bullet names WRAPPED (the sibling's whole-file tail reads WRAPPED): refuses, nothing signaled
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n- 10:00 WRAPPED - done\n' "$TK1" > "$ORIGL"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 11:00 LIVE - resumed, release-token %s\n\n## Notes\n\n- 12:00 WRAPPED - a note about the wrap\n' "$TK2" > "$RESL"
reset_calls
rc=0; out=$(run "$ORIGL" 2>&1) || rc=$?
check "8424: RESUME sibling with its own markers, Results tail LIVE behind a Notes WRAPPED -> rc 4" "$rc" "4"
check "8424: RESUME sibling Notes-bullet WRAPPED: nothing signaled" "$(cat "$CALLS")" ""
printf '# worker\n\n## Results (newest at the bottom)\n' > "$RESL"
# negative: two successor RESUME docs for one original is refused, not guessed
RESL2="$W/HIMMEL-9-N18c-demo-2026-01-01-RESUME.md"
printf '# worker\n' > "$RESL2"
reset_calls
rc=0; out=$(run "$ORIGL" 2>&1) || rc=$?
check "8424: two successor RESUME docs -> rc 5" "$rc" "5"
check "8424: two successors: nothing signaled" "$(cat "$CALLS")" ""
rm -f "$RESL2" "$RESL"
# a plain doc (no -RESUME sibling) reads its Results tail alone too: a WRAPPED bullet in a later ## Notes section
# behind a LIVE Results tail refuses; the same doc without the LIVE tail and the Notes section closes (control)
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 341 claude -n HIMMEL-9-N18-demo-2026-01-01 work
pgrep_x_stub 341
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n- 10:00 WRAPPED - done\n- 10:30 LIVE - relocked, release-token %s\n\n## Notes\n\n- 11:00 WRAPPED - a note about the wrap\n' "$TK1" "$TK2" > "$ORIGL"
reset_calls
rc=0; out=$(run "$ORIGL" 2>&1) || rc=$?
check "8424: plain doc, WRAPPED bullet in ## Notes behind a LIVE Results tail -> rc 4" "$rc" "4"
check "8424: plain doc Notes-bullet WRAPPED: nothing signaled" "$(cat "$CALLS")" ""
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n- 10:00 WRAPPED - done\n\n## Notes\n\n- 11:00 a note\n' "$TK1" > "$ORIGL"
reset_calls
rc=0; out=$(run "$ORIGL" 2>&1) || rc=$?
check "8424: plain doc with a WRAPPED Results tail and a later Notes section -> rc 0" "$rc" "0"
exact_count "8424: plain doc control: the N18 session TERMed once" "$(cat "$CALLS")" "kill -TERM 341" "1"
# a finished worker (Results ends WRAPPED) whose doc has a later ## Notes bullet that starts with LIVE: the Results tail
# decides, so it closes (the whole-file tail would read LIVE and strand the window)
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n- 10:00 WRAPPED - done\n\n## Notes\n\n- 11:00 LIVE - a note that starts with a marker\n' "$TK1" > "$ORIGL"
reset_calls
rc=0; out=$(run "$ORIGL" 2>&1) || rc=$?
check "8424: Results ends WRAPPED, a later Notes bullet starts with LIVE -> rc 0" "$rc" "0"
exact_count "8424: Notes LIVE bullet: the N18 session TERMed once" "$(cat "$CALLS")" "kill -TERM 341" "1"
# the real layout of a worker that got a ruling: Results tail LIVE, then ## Chief Rulings, then the worker's own
# WRAPPED appended at the end of the file (append-results.sh) -> closes; the same under ## Console Rulings
for sec in "Chief Rulings" "Console Rulings"; do
    printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go, release-token %s\n\n## %s\n\n- 10:30 ruling: carry on\n- 12:00 WRAPPED - done\n' "$TK1" "$sec" > "$ORIGL"
    reset_calls
    rc=0; out=$(run "$ORIGL" 2>&1) || rc=$?
    check "8424: plain doc, WRAPPED appended below ## $sec -> rc 0" "$rc" "0"
    exact_count "8424: plain doc below ## $sec: the N18 session TERMed once" "$(cat "$CALLS")" "kill -TERM 341" "1"
done

# --- cause 2: a judge session's doc stem is not an N<k> worker stem ---------------
rm -rf "$W/proc"; mkdir -p "$W/proc"
JDOC="$W/HIMMEL-9-judge-j7y-2026-01-01-RESUME.md"
printf '# judge\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - judging\n- 10:00 WRAPPED - verdict written, lock released\n' > "$JDOC"
mkcmdline 265 claude -n "HIMMEL-9-judge-j7y" work
pgrep_x_stub 265
reset_calls
rc=0; out=$(run "$JDOC" 2>&1) || rc=$?
check "judge: a WRAPPED judge doc closes its session -> rc 0" "$rc" "0"
exact_count "judge: TERM sent to the judge pid" "$(cat "$CALLS")" "kill -TERM 265" "1"

# --- cause 3: --sweep closes every finished worker in the manifest ----------------
rm -rf "$W/proc"; mkdir -p "$W/proc"
SW_A="$W/HIMMEL-9-N31-aaa-2026-01-01-RESUME.md"
SW_B="$W/HIMMEL-9-N32-bbb-2026-01-01-RESUME.md"
SW_C="$W/HIMMEL-9-N33-ccc-2026-01-01-RESUME.md"
SW_HELD="$W/HIMMEL-9-N34-held-2026-01-01-RESUME.md"
for d in "$SW_A" "$SW_B" "$SW_C" "$SW_HELD"; do printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go\n' > "$d"; done
SW_GONE="$W/.claude/worktrees/already-pruned"
printf "worktree: \`%s\`\n" "$SW_GONE" >> "$SW_A"
echo '- 10:00 WRAPPED - done' >> "$SW_A"
echo '- 10:00 WRAPPED - done' >> "$SW_B"
echo '- 10:00 LIVE - still working' >> "$SW_C"
echo '- 10:00 WRAPPED - lock still held' >> "$SW_HELD"
acq_out="$(HANDOVER_DIR="$W/handover-root" bash "$QL" acquire "$SW_HELD" "cwl-test-holder" 2>&1)"
token="$(printf '%s' "$acq_out" | sed -n "s/.*release-token: \`\([^\`]*\)\`.*/\\1/p")"
check "sweep setup: held worker lock acquired" "$([ -n "$token" ] && echo yes)" "yes"
check "sweep setup: already-pruned worktree is absent" "$([ -e "$SW_GONE" ] && echo present || echo absent)" "absent"
mkcmdline 270 claude -n HIMMEL-9-N31-aaa-2026-01-01 work
mkcmdline 271 claude -n HIMMEL-9-N32-bbb-2026-01-01-r1 work
mkcmdline 272 claude -n HIMMEL-9-N33-ccc-2026-01-01 work
mkcmdline 273 claude -n HIMMEL-9-N34-held-2026-01-01 work
pgrep_x_stub 270 271 272 273
sweep_manifest="$W/sweep-fleet.json"
rm -f "$sweep_manifest"
bash "$HERE/fleet-manifest.sh" add "$sweep_manifest" --lane native "$SW_A" "$SW_HELD" "$SW_B" "$SW_C"
# --check names what it would close and signals nothing
: > "$CALLS"
rc=0; out=$(run --check --sweep --fleet "$sweep_manifest" 2>&1) || rc=$?
check "sweep --check: rc 0" "$rc" "0"
contains "sweep --check: says would close" "$out" "sweep: would close $SW_A"
not_contains "sweep --check: never says closed for a doc" "$out" "sweep: closed $SW_A"
not_contains "sweep --check: signals nothing" "$(cat "$CALLS")" "kill -TERM"
reset_calls
rc=0; out=$(CWL_KILL_REMOVES_PROC=1 run --sweep --fleet "$sweep_manifest" 2>&1) || rc=$?
check "sweep: already-pruned worktree is non-fatal" "$rc" "0"
exact_count "sweep: the first WRAPPED worker is closed" "$(cat "$CALLS")" "kill -TERM 270" "1"
exact_count "sweep: the -r1 WRAPPED worker closes after the already-pruned and held workers" "$(cat "$CALLS")" "kill -TERM 271" "1"
check "sweep: already-pruned worktree is queued in the closed worker's record" "$(rec_field worktrees N31)" "$SW_GONE"
CWL_CLEAN_MODE=unregistered sweep_now
check "sweep: the close sweep records the already-pruned worktree gone" "$(rec_where N31)/$(rec_field prune N31)" "done/gone"
check "sweep: exactly two sessions signaled" "$(grep -c '^kill -TERM ' "$CALLS")" "2"
not_contains "sweep: the still-working worker is never signaled" "$(cat "$CALLS")" "kill -TERM 272"
not_contains "sweep: the held WRAPPED worker is never signaled" "$(cat "$CALLS")" "kill -TERM 273"
contains "sweep: summary names the counts" "$out" "sweep: closed=2 refused=0 skipped=2"
check "sweep: held and live workers stay in the manifest" "$(printf '%s\n%s' "$SW_HELD" "$SW_C")" "$(jq -r '.workers[].doc' "$sweep_manifest")"
[ -n "$token" ] && HANDOVER_DIR="$W/handover-root" bash "$QL" release "$SW_HELD" "$token" >/dev/null 2>&1
# a doc that reads WRAPPED further down the file but whose Results tail is not is skipped WITH its reason (a silent skip
# would strand the window)
SW_D="$W/HIMMEL-9-N35-notes-2026-01-01-RESUME.md"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go\n\n## Notes\n\n- 10:00 WRAPPED - a note about the wrap\n' > "$SW_D"
sweep_manifest2="$W/sweep-fleet2.json"
rm -f "$sweep_manifest2"
bash "$HERE/fleet-manifest.sh" add "$sweep_manifest2" --lane native "$SW_D"
reset_calls
rc=0; out=$(run --sweep --fleet "$sweep_manifest2" 2>&1) || rc=$?
check "sweep: a Results tail that is not WRAPPED: rc 0" "$rc" "0"
contains "sweep: the skipped doc names its reason" "$out" "sweep: skipped $SW_D (rc=4):"
contains "sweep: the reason says the WRAPPED is not the worker's tail" "$out" "not the worker's tail"
contains "sweep: summary counts it skipped" "$out" "sweep: closed=0 refused=0 skipped=1"
# a sweep without a manifest is a usage error
rc=0; run --sweep >/dev/null 2>&1 || rc=$?
check "sweep: no --fleet manifest -> rc 2" "$rc" "2"

# --- close-wrapped-workers.sh: one sweep per manifest ------------------------------
rm -rf "$W/proc"; mkdir -p "$W/proc" "$W/bucket"
MS_PRED="$W/HIMMEL-9-N41-pred-2026-01-01-RESUME.md"
MS_CUR="$W/HIMMEL-9-N42-cur-2026-01-01-RESUME.md"
MS_HELD="$W/HIMMEL-9-N43-held-2026-01-01-RESUME.md"
for d in "$MS_PRED" "$MS_CUR" "$MS_HELD"; do printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE - go\n- 10:00 WRAPPED - done\n' > "$d"; done
acq_out="$(HANDOVER_DIR="$W/handover-root" bash "$QL" acquire "$MS_HELD" "cwl-test-holder" 2>&1)"
token="$(printf '%s' "$acq_out" | sed -n "s/.*release-token: \`\([^\`]*\)\`.*/\\1/p")"
check "workers setup: held worker lock acquired" "$([ -n "$token" ] && echo yes)" "yes"
mkcmdline 280 claude -n HIMMEL-9-N41-pred-2026-01-01 work
mkcmdline 281 claude -n HIMMEL-9-N42-cur-2026-01-01 work
mkcmdline 282 claude -n HIMMEL-9-N43-held-2026-01-01 work
pgrep_x_stub 280 281 282
MS_PRED_M="$W/bucket/console-A.fleet.json"
MS_CUR_M="$W/bucket/console-B.fleet.json"
rm -f "$MS_PRED_M" "$MS_CUR_M"
bash "$HERE/fleet-manifest.sh" add "$MS_PRED_M" --lane native "$MS_PRED"
MS_GONE="$W/HIMMEL-9-N45-gone-2026-01-01-RESUME.md"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 10:00 WRAPPED - done\n' > "$MS_GONE"
bash "$HERE/fleet-manifest.sh" add "$MS_CUR_M" --lane native "$MS_HELD" "$MS_CUR" "$MS_GONE"
MS_OLD="$W/HIMMEL-9-N44-old-2026-01-01-RESUME.md"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 10:00 WRAPPED - done\n' > "$MS_OLD"
mkcmdline 283 claude -n HIMMEL-9-N44-old-2026-01-01 work
pgrep_x_stub 280 281 282 283
bash "$HERE/fleet-manifest.sh" add "$W/bucket/console-old.fleet.json" --lane native "$MS_OLD"
age_file "$W/bucket/console-old.fleet.json" 2
rc=0; out=$(CWL_SCRIPT="$HERE/close-wrapped-workers.sh" run --check "$W/bucket/console-old.fleet.json" 2>&1) || rc=$?
check "workers setup: the aged manifest sweep succeeds" "$rc" "0"
contains "workers setup: the aged manifest's worker would close when named" "$out" "sweep: would close $MS_OLD"
reset_calls
rc=0; out=$(CWL_SCRIPT="$HERE/close-wrapped-workers.sh" HIMMEL_BUCKET_DIR="$W/bucket" run --check 2>&1) || rc=$?
check "workers --check, no manifest: sweeps the bucket -> rc 0" "$rc" "0"
contains "workers --check: the predecessor's worker would close" "$out" "sweep: would close $MS_PRED"
contains "workers --check: the current chief's worker would close" "$out" "sweep: would close $MS_CUR"
contains "workers --check: both fresh bucket manifests swept (a gone window is now CLOSED-ALREADY, so gone= stays 0)" "$out" "sweeps: manifests=2 failed=0 gone=0"
contains "workers --check: a worker whose window is already gone is a close, not a refusal" "$out" "sweep: would close $MS_GONE"
not_contains "workers --check: a manifest older than the age window is not swept" "$out" "$MS_OLD"
not_contains "workers --check: signals nothing" "$(cat "$CALLS")" "kill -TERM"
reset_calls
rc=0; out=$(CWL_SCRIPT="$HERE/close-wrapped-workers.sh" run "$MS_PRED_M" --check 2>&1) || rc=$?
check "workers: --check after a manifest -> rc 0" "$rc" "0"
contains "workers: --check after a manifest still checks the worker" "$out" "sweep: would close $MS_PRED"
contains "workers: --check after a manifest is not swept as a manifest" "$out" "sweeps: manifests=1 failed=0"
not_contains "workers: --check after a manifest signals nothing" "$(cat "$CALLS")" "kill -TERM"
rc=0; CWL_SCRIPT="$HERE/close-wrapped-workers.sh" run "$MS_PRED_M" --bogus >/dev/null 2>&1 || rc=$?
check "workers: an unknown flag after a manifest -> rc 2" "$rc" "2"
not_contains "workers: an unknown flag after a manifest signals nothing" "$(cat "$CALLS")" "kill -TERM"
reset_calls
rc=0; out=$(CWL_SCRIPT="$HERE/close-wrapped-workers.sh" run "$W/no-such.fleet.json" "$MS_PRED_M" "$MS_CUR_M" 2>&1) || rc=$?
check "workers: a failed sweep is reported -> rc 1" "$rc" "1"
contains "workers: a failed sweep does not stop the others" "$out" "sweeps: manifests=3 failed=1 gone=0"
exact_count "workers: the predecessor manifest's WRAPPED worker is closed" "$(cat "$CALLS")" "kill -TERM 280" "1"
exact_count "workers: the current manifest's WRAPPED worker is closed" "$(cat "$CALLS")" "kill -TERM 281" "1"
check "workers: exactly two sessions signaled" "$(grep -c '^kill -TERM ' "$CALLS")" "2"
not_contains "workers: the held WRAPPED worker is never signaled" "$(cat "$CALLS")" "kill -TERM 282"
[ -n "$token" ] && HANDOVER_DIR="$W/handover-root" bash "$QL" release "$MS_HELD" "$token" >/dev/null 2>&1
STATUS_RE='^close-sweep: pending=[0-9]+ failed=[0-9]+ last=[0-9]+$'
reset_calls
rc=0; out=$(CWL_SCRIPT="$HERE/close-wrapped-workers.sh" run "$MS_PRED_M" 2>&1) || rc=$?
check "batch prints the sweep status: rc 0" "$rc" "0"
check "batch prints the sweep status: its last line is the close-sweep status" "$(printf '%s\n' "$out" | tail -n 1 | grep -cE "$STATUS_RE")" "1"
check "batch prints the sweep status: after its sweeps: line" "$(printf '%s\n' "$out" | tail -n 2 | head -n 1 | cut -d' ' -f1)" "sweeps:"
wait_for "$CALLS.sweep" "close-sweep --drain"
check "batch starts one detached drain after its loop" "$(grep -c -x -F 'close-sweep --drain' "$CALLS.sweep")" "1"
reset_calls
rc=0; out=$(CWL_SCRIPT="$HERE/close-wrapped-workers.sh" run --check "$MS_PRED_M" 2>&1) || rc=$?
check "batch --check starts no drain: rc 0" "$rc" "0"
check "batch --check starts no drain: still prints the status line last" "$(printf '%s\n' "$out" | tail -n 1 | grep -cE "$STATUS_RE")" "1"
sleep 1
check "batch --check starts no drain" "$(cat "$CALLS.sweep")" ""
printf '#!/usr/bin/env bash\nexit 3\n' > "$W/bin/sweep-status-fails.sh"; chmod +x "$W/bin/sweep-status-fails.sh"
rc=0; out=$(CWL_SWEEP_BIN="$W/bin/sweep-status-fails.sh" CWL_SCRIPT="$HERE/close-wrapped-workers.sh" run --check "$MS_PRED_M" 2>&1) || rc=$?
contains "batch: a failing sweep status is reported, never silent" "$out" "close-wrapped-workers: WARN cannot read the close sweep status"
rc=0; CWL_SCRIPT="$HERE/close-wrapped-workers.sh" run --bogus >/dev/null 2>&1 || rc=$?
check "workers: an unknown flag -> rc 2" "$rc" "2"
rc=0; out=$(CWL_SCRIPT="$HERE/close-wrapped-workers.sh" HIMMEL_BUCKET_DIR="$W/bucket" CLOSE_WRAPPED_WORKERS_MAX_AGE_MIN=abc run --check 2>&1) || rc=$?
check "workers: a failed manifest listing -> rc 2, not an empty sweep" "$rc" "2"
not_contains "workers: a failed manifest listing prints no sweep total" "$out" "sweeps: manifests=0"

mkdir -p "$W/sessions"
SID_REFUSED_LONG="aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa"
SID_SHORT_RELAUNCH="bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb"
SID_OTHER_WORKER="cccccccc-3333-4333-8333-cccccccccccc"
SH_DOC="$W/HIMMEL-9-N60b-demo-slice-2026-01-01-RESUME.md"
SH_OTHER="$W/HIMMEL-9-N77-other-2026-01-01.md"
printf -- '---\nsession_ids: %s,%s\n---\n# worker\n\n## Results\n\n- 09:00 LIVE - resumed\n- 10:00 WRAPPED - done\n' "$SID_REFUSED_LONG" "$SID_SHORT_RELAUNCH" > "$SH_DOC"
printf -- '---\nsession_ids: %s\n---\n# other\n\n## Results\n\n- 09:00 LIVE - working\n' "$SID_OTHER_WORKER" > "$SH_OTHER"
mkproc() {
    mkcmdline "$1" claude -n "$2" work
    printf '%s (claude) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 9%s 0 0\n' "$1" "$1" > "$W/proc/$1/stat"
    printf '{"pid":%s,"sessionId":"%s","procStart":"%s"}\n' "$1" "$3" "$4" > "$W/sessions/$1.json"
}
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkproc 410 HIMMEL-9-N60b-slice-RESUME "$SID_SHORT_RELAUNCH" 9410
pgrep_x_stub 410
reset_calls
rc=0; out=$(run "$SH_DOC" 2>&1) || rc=$?
check "9542 a: a relaunch under a shortened name is found by its session id -> rc 0" "$rc" "0"
not_contains "9542 a: it is not read as CLOSED-ALREADY while live" "$out" "CLOSED-ALREADY"
exact_count "9542 a: exactly the proven pid is signaled" "$(cat "$CALLS")" "kill -TERM 410" "1"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkproc 411 HIMMEL-9-N60b-slice-RESUME "$SID_OTHER_WORKER" 9411
pgrep_x_stub 411
reset_calls
rc=0; out=$(run "$SH_DOC" 2>&1) || rc=$?
check "9542 a: a live pid whose session id is another worker's is not signaled" "$(cat "$CALLS")" ""
contains "9542 a: it reads as no live session" "$out" "CLOSED-ALREADY"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkproc 413 HIMMEL-9-N60b-slice-RESUME "$SID_SHORT_RELAUNCH" 9413
rm -f "$W/sessions/413.json"
pgrep_x_stub 413
reset_calls
rc=0; out=$(run "$SH_DOC" 2>&1) || rc=$?
check "9542 a: a live pid with no session record is not signaled" "$(cat "$CALLS")" ""
printf '{"pid":413,"sessionId":"%s"}\n' "$SID_SHORT_RELAUNCH" > "$W/sessions/413.json"
reset_calls
rc=0; out=$(run "$SH_DOC" 2>&1) || rc=$?
check "9542 a: a session record with no start time proves nothing, nothing is signaled" "$(cat "$CALLS")" ""
mkproc 413 HIMMEL-9-N60b-slice-RESUME "$SID_SHORT_RELAUNCH" 111
reset_calls
rc=0; out=$(run "$SH_DOC" 2>&1) || rc=$?
check "9542 a: a record left by a dead process (start time differs) is not signaled" "$(cat "$CALLS")" ""
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkproc 410 HIMMEL-9-N60b-slice-RESUME "$SID_SHORT_RELAUNCH" 9410
mkproc 412 HIMMEL-9-N60b-other-RESUME "$SID_REFUSED_LONG" 9412
pgrep_x_stub 410 412
reset_calls
rc=0; out=$(run "$SH_DOC" 2>&1) || rc=$?
check "9542 a: two proven live sessions are refused -> rc 5" "$rc" "5"
check "9542 a: two proven live sessions signal nothing" "$(cat "$CALLS")" ""
rm -f "$SH_DOC" "$SH_OTHER"

PB_ORIG="$W/HIMMEL-9-N61-pair-2026-01-01.md"
PB_RES="$W/HIMMEL-9-N61-pair-2026-01-01-RESUME.md"
pb_orig() {
    local wrapped_stamp="$1"
    # shellcheck disable=SC2016  # literal fixture token delimiters
    printf '# worker\n\n## Results\n\n- 09:00 LIVE - started, release-token `fixture-pid100`\n- 10:00 WRAPPED - hand-off, resume brief %s\n- 11:00 LIVE - resumed, release-token `fixture-pid200`\n- 11:30 READY - PR 7 abc GREEN\n- %s WRAPPED - merged\n' "$PB_RES" "$wrapped_stamp" > "$PB_ORIG"
}
pb_res() { printf '# resume\n\n## Results\n\n- %s READY - PR 7 abc GREEN\n' "$1" > "$PB_RES"; }
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 420 claude -n HIMMEL-9-N61-pair-2026-01-01 work
pgrep_x_stub 420
pb_orig 12:00; pb_res 11:35
reset_calls
rc=0; out=$(run "$PB_ORIG" 2>&1) || rc=$?
check "9542 b: WRAPPED only in the original, RESUME ends in an older READY -> rc 0" "$rc" "0"
exact_count "9542 b: the one proven pid is signaled" "$(cat "$CALLS")" "kill -TERM 420" "1"
reset_calls
rc=0; out=$(run "$PB_RES" 2>&1) || rc=$?
check "9542 b: the same pair closes when asked from the RESUME doc -> rc 0" "$rc" "0"
exact_count "9542 b: from the RESUME doc the same pid is signaled" "$(cat "$CALLS")" "kill -TERM 420" "1"
pb_orig 12:00; pb_res 12:30
reset_calls
rc=0; out=$(run "$PB_ORIG" 2>&1) || rc=$?
check "9542 b: a RESUME marker newer than the original's WRAPPED still refuses -> rc 4" "$rc" "4"
check "9542 b: that newer marker signals nothing" "$(cat "$CALLS")" ""
reset_calls
rc=0; out=$(run "$PB_RES" 2>&1) || rc=$?
check "9542 b: the same newer marker refuses from the RESUME doc -> rc 4" "$rc" "4"
pb_orig 11:35; pb_res 11:35
reset_calls
rc=0; out=$(run "$PB_ORIG" 2>&1) || rc=$?
check "9542 b: equal stamps refuse -> rc 4" "$rc" "4"
pb_orig 00:10; pb_res 23:50
reset_calls
rc=0; out=$(run "$PB_ORIG" 2>&1) || rc=$?
check "9542 b: a stamp pair that may cross midnight refuses -> rc 4" "$rc" "4"
check "9542 b: the ambiguous pairs signal nothing" "$(cat "$CALLS")" ""
printf '# worker\n\n## Results\n\n- 09:00 LIVE - started\n- 12:00 WRAPPED - done\n' > "$PB_ORIG"; pb_res 11:35
reset_calls
rc=0; out=$(run "$PB_ORIG" 2>&1) || rc=$?
check "9542 b: no successor LIVE-then-WRAPPED record still refuses -> rc 4" "$rc" "4"
check "9542 b: no record means nothing is signaled" "$(cat "$CALLS")" ""
pb_orig 23:50; pb_res 00:10
reset_calls
rc=0; out=$(run "$PB_ORIG" 2>&1) || rc=$?
check "9542 b: a gap of 23h40 is not read as the newest WRAPPED -> rc 4" "$rc" "4"
check "9542 b: the 23h40 gap signals nothing" "$(cat "$CALLS")" ""
rm -f "$PB_ORIG" "$PB_RES"

# the real N5072 pair: the RESUME doc has no Results heading and one prose bullet that begins READY
N_ORIG="$W/HIMMEL-9-N63-flags-2026-01-01.md"
N_RES="$W/HIMMEL-9-N63-flags-2026-01-01-RESUME.md"
# shellcheck disable=SC2016  # literal fixture token delimiters
printf '# worker\n\n## Results\n\n- 09:00 LIVE - started, release-token `fixture-pid100`\n- 10:00 WRAPPED - halted. Resume brief: %s\n- 11:00 LIVE - resumed, release-token `fixture-pid200`\n- 11:43 READY - PR 7 abc GREEN\n- 11:50 WRAPPED - merged\n' "$N_RES" > "$N_ORIG"
printf -- '---\nresume_cwd: /x\nsession_ids: %s\n---\n\n# resume brief\n\n## State\n\n- Branch b, PR 7 open.\n- READY bullet posted at abc GREEN (before the body-only edit).\n\n## Next steps\n\n1. Re-run the ready check.\n\n## Constraints\n\n- Queue lock released at WRAP.\n' "$SID_OTHER_WORKER" > "$N_RES"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 440 claude -n HIMMEL-9-N63-flags-2026-01-01 work
pgrep_x_stub 440
reset_calls
rc=0; out=$(run "$N_ORIG" 2>&1) || rc=$?
check "9542 b: the real N5072 pair closes from the original doc -> rc 0" "$rc" "0"
exact_count "9542 b: the real N5072 pair signals the one pid from the original" "$(cat "$CALLS")" "kill -TERM 440" "1"
reset_calls
rc=0; out=$(run "$N_RES" 2>&1) || rc=$?
check "9542 b: the real N5072 pair closes from the RESUME doc -> rc 0" "$rc" "0"
exact_count "9542 b: the real N5072 pair signals the one pid from the RESUME doc" "$(cat "$CALLS")" "kill -TERM 440" "1"
printf '# worker\n\n## Results\n\n- 09:00 LIVE - started\n- 11:50 LIVE - still working\n' > "$N_ORIG"
reset_calls
rc=0; out=$(run "$N_RES" 2>&1) || rc=$?
check "9542 b: the real N5072 RESUME doc refuses while the original has no record of a finished successor -> rc 4" "$rc" "4"
check "9542 b: that refusal signals nothing" "$(cat "$CALLS")" ""
rm -f "$N_ORIG" "$N_RES"

# the real N5075 naming: a legN5075b RESUME doc with no Results heading, an original with no leg and a date
G_ORIG="$W/HIMMEL-9-N62-slug-2026-01-01.md"
G_RES="$W/HIMMEL-9-legN62b-slug-RESUME.md"
G_OTHER="$W/HIMMEL-9-N62-other-2026-01-01.md"
# shellcheck disable=SC2016  # literal fixture token delimiters
printf '# worker\n\n## Results\n\n- 09:00 LIVE - started, release-token `fixture-pid100`\n- 10:00 WRAPPED - halted. Resume: %s\n- 11:00 LIVE - leg N62b resumed, release-token fixture-pid200\n- 12:00 WRAPPED - merged\n' "$G_RES" > "$G_ORIG"
printf -- '---\nresume_cwd: /x\n---\n\n# resume brief\n\n## State\n\n- Branch b, nothing open.\n' > "$G_RES"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 450 claude -n HIMMEL-9-legN62b-slug-RESUME work
pgrep_x_stub 450
reset_calls
rc=0; out=$(run "$G_RES" 2>&1) || rc=$?
check "9542 sibling: a legN62b RESUME doc finds its dated original by the hand-off that names it -> rc 0" "$rc" "0"
exact_count "9542 sibling: that pair signals the one pid" "$(cat "$CALLS")" "kill -TERM 450" "1"
printf '# worker\n\n## Results\n\n- 09:00 LIVE - started, release-token fixture-pid100\n- 10:00 WRAPPED - halted. Resume: %s\n- 11:00 LIVE - resumed, release-token fixture-pid200\n- 12:00 LIVE - still working\n' "$G_RES" > "$G_ORIG"
reset_calls
rc=0; out=$(run "$G_RES" 2>&1) || rc=$?
check "9542 sibling: the same pair refuses while the original tail is LIVE -> rc 4" "$rc" "4"
check "9542 sibling: the LIVE original signals nothing" "$(cat "$CALLS")" ""
# a second original that names the same RESUME doc: refuse rather than pick one
printf '# worker\n\n## Results\n\n- 10:00 WRAPPED - halted. Resume: %s\n' "$G_RES" > "$G_OTHER"
reset_calls
rc=0; out=$(run "$G_RES" 2>&1) || rc=$?
check "9542 sibling: two originals naming one RESUME doc are refused -> rc 5" "$rc" "5"
check "9542 sibling: two originals signal nothing" "$(cat "$CALLS")" ""
rm -f "$G_OTHER"
# shellcheck disable=SC2016  # literal fixture token delimiters
printf '# worker\n\n## Results\n\n- 09:00 LIVE - started, release-token `fixture-pid100`\n- 10:00 WRAPPED - halted. Resume: %s\n- 11:00 LIVE - resumed, release-token fixture-pid200\n- 12:00 WRAPPED - merged\n' "$G_RES" > "$G_ORIG"
G_OTHER_LABEL="$W/HIMMEL-9-N64-x-2026-01-01.md"
printf '# worker\n\n## Results\n\n- 10:00 WRAPPED - halted. Resume: %s\n' "$G_RES" > "$G_OTHER_LABEL"
reset_calls
rc=0; out=$(run "$G_RES" 2>&1) || rc=$?
check "9542 sibling: a doc of another worker that names the RESUME doc is not its original -> rc 0" "$rc" "0"
exact_count "9542 sibling: another worker's doc does not stop the one pid being signaled" "$(cat "$CALLS")" "kill -TERM 450" "1"
rm -f "$G_OTHER_LABEL"
G_OTHER_UNNAMED="$W/HIMMEL-9-N62-unrelated-2026-01-01.md"
printf '# worker\n\n## Results\n\n- 10:00 WRAPPED - halted, no resume\n' > "$G_OTHER_UNNAMED"
reset_calls
rc=0; out=$(run "$G_RES" 2>&1) || rc=$?
check "9542 sibling: a same-label doc that does not name the RESUME doc is not its original -> rc 0" "$rc" "0"
exact_count "9542 sibling: an unnamed same-label doc does not stop the one pid being signaled" "$(cat "$CALLS")" "kill -TERM 450" "1"
rm -f "$G_ORIG" "$G_RES" "$G_OTHER_UNNAMED"

# a predecessor's window and its successor's window both live: the RESUME doc claims the predecessor's name too
P_ORIG="$W/HIMMEL-9502-N5106-direction-companions-gate-2026-11-07.md"
P_RES="$W/HIMMEL-9502-N5106b-direction-companions-gate-2026-11-07-RESUME.md"
P_SID_RES="5d22a528-d2ca-4310-bb10-f9425076d556"
# shellcheck disable=SC2016  # literal fixture token delimiters
printf -- '---\nsession_ids: 124c9350-276c-45c9-9ff0-ef5d59f31d47\n---\n# worker\n\n## Results (newest at the bottom)\n- 15:59 LIVE — N5106 effort=high model=claude-sonnet-5-5, release-token `cachyos-x8664-pid688250`; HEAD b91ae459\n- 17:26 LIVE — PR 4925 head a3060429 pushed\n- 17:44 BLOCKED — context 33 %%, RESUME written: %s\n- 17:46 FINDING — PR 4925 shard 10 red is my diff\n- 20:00 WRAPPED — halted by chief US; work handed to N5106b (RESUME doc), PR 4925 merged as 800c183ee\n' "$P_RES" > "$P_ORIG"
# shellcheck disable=SC2016  # literal fixture token delimiters
printf -- '---\nsession_ids: %s\n---\n\n> **Prior art:** original brief %s and PR 4925\n\n## Results (newest at the bottom)\n- 17:56 bus-adopt: adopted: HIMMEL-9502-N5106b-direction-companions-gate-2026-11-07 chief UP → UQ [via anchor]\n- 17:56 LIVE — resumed PR 4925 at a3060429; release-token `cachyos-x8664-pid811657` effort=medium model=claude-sonnet-5-5\n- 19:31 READY 4925 40b8054a1262a70fa1a8f3b0b7d53ea9116cc900 GREEN\n- 19:54 WRAPPED — PR 4925 squash-merged as 800c183ee; lock released\n' "$P_SID_RES" "$(basename "$P_ORIG")" > "$P_RES"
P_N_ORIG="HIMMEL-9502-N5106-direction-companions-gate-2026-11-07"
P_N_RES="HIMMEL-9502-N5106b-direction-companions-gate-2026-11-07"
rm -rf "$W/proc" "$W/sessions"; mkdir -p "$W/proc" "$W/sessions"
mkcmdline 672480 claude -n "$P_N_ORIG" work
mkcmdline 800917 claude -n "$P_N_RES" work
pgrep_x_stub 672480 800917
reset_calls
rc=0; out=$(run "$P_RES" 2>&1) || rc=$?
check "9542 pair: the real N5106b RESUME doc closes with its predecessor's window also live -> rc 0" "$rc" "0"
exact_count "9542 pair: only the successor's own-label pid is signaled" "$(cat "$CALLS")" "kill -TERM 800917" "1"
not_contains "9542 pair: the predecessor's window is never signaled from the RESUME doc" "$(cat "$CALLS")" "672480"
reset_calls
rc=0; out=$(run "$P_ORIG" 2>&1) || rc=$?
check "9542 pair: the WRAPPED original closes with its successor's window also live -> rc 0" "$rc" "0"
exact_count "9542 pair: only the original's own-label pid is signaled" "$(cat "$CALLS")" "kill -TERM 672480" "1"
not_contains "9542 pair: the successor's window is never signaled from the original" "$(cat "$CALLS")" "800917"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 672480 claude -n "$P_N_ORIG" work
mkcmdline 672481 claude -n "${P_N_ORIG%-2026-11-07}" work
mkcmdline 800917 claude -n "$P_N_RES" work
pgrep_x_stub 672480 672481 800917
reset_calls
rc=0; out=$(run "$P_RES" 2>&1) || rc=$?
check "9542 pair: three matches with one own-label still refuse -> rc 5" "$rc" "5"
check "9542 pair: three matches signal nothing" "$(cat "$CALLS")" ""
contains "9542 pair: the refusal names the live sessions that matched" "$out" "$P_N_ORIG (pid 672480)"
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 800917 claude -n "$P_N_RES" work
mkcmdline 800918 claude -n "${P_N_RES%-2026-11-07}" work
pgrep_x_stub 800917 800918
reset_calls
rc=0; out=$(run "$P_RES" 2>&1) || rc=$?
check "9542 pair: two own-label matches still refuse -> rc 5" "$rc" "5"
check "9542 pair: two own-label matches signal nothing" "$(cat "$CALLS")" ""
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 672480 claude -n "$P_N_ORIG" work
mkcmdline 672481 claude -n "${P_N_ORIG%-2026-11-07}" work
pgrep_x_stub 672480 672481
reset_calls
rc=0; out=$(run "$P_RES" 2>&1) || rc=$?
check "9542 pair: two derived-only matches still refuse -> rc 5" "$rc" "5"
check "9542 pair: two derived-only matches signal nothing" "$(cat "$CALLS")" ""
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 800917 claude -n "$P_N_RES" work
mkproc 900001 HIMMEL-9502-unrelated-name "$P_SID_RES" 9900001
pgrep_x_stub 800917 900001
reset_calls
rc=0; out=$(run "$P_RES" 2>&1) || rc=$?
check "9542 pair: an own-label match plus an unrelated name proven by session id still refuse -> rc 5" "$rc" "5"
check "9542 pair: that pair signals nothing" "$(cat "$CALLS")" ""
rm -rf "$W/proc" "$W/sessions"; mkdir -p "$W/proc" "$W/sessions"
pgrep_x_stub
rm -f "$P_ORIG" "$P_RES"

S9648_ORIG="$W/HIMMEL-9-N70-pair9648-2026-01-01.md"
S9648_RES="$W/HIMMEL-9-N70b-pair9648-2026-01-01-RESUME.md"
S9648_SID_O="dddddddd-4444-4444-8444-dddddddddddd"
S9648_SID_R="eeeeeeee-5555-4555-8555-eeeeeeeeeeee"
rm -rf "$W/proc" "$W/sessions"; mkdir -p "$W/proc" "$W/sessions"
# shellcheck disable=SC2016  # literal fixture token delimiters
printf -- '---\nsession_ids: %s\n---\n# worker\n\n## Results\n\n- 09:00 LIVE - started, release-token `fixture-pid100`\n- 10:00 WRAPPED - context full, handing off\n' "$S9648_SID_O" > "$S9648_ORIG"
# shellcheck disable=SC2016  # literal fixture token delimiters
printf -- '---\nsession_ids: %s\n---\n# resume\n\n## Results\n\n- 11:00 LIVE - resumed, release-token `fixture-pid200`\n- 12:00 WRAPPED - merged\n' "$S9648_SID_R" > "$S9648_RES"
mkproc 501 original-short-name "$S9648_SID_O" 9501
mkproc 502 relaunch-short-name "$S9648_SID_R" 9502
pgrep_x_stub 501 502
reset_calls
rc=0; out=$(run "$S9648_ORIG" 2>&1) || rc=$?
check "9648 1: the original doc closes with its relaunch live -> rc 0" "$rc" "0"
exact_count "9648 1: only the original's own window is signaled" "$(cat "$CALLS")" "kill -TERM 501" "1"
not_contains "9648 1: the relaunch window is never signaled from the original" "$(cat "$CALLS")" "502"
reset_calls
rc=0; out=$(run "$S9648_RES" 2>&1) || rc=$?
check "9648 1: the RESUME doc closes with the original live -> rc 0" "$rc" "0"
exact_count "9648 1: only the relaunch's own window is signaled" "$(cat "$CALLS")" "kill -TERM 502" "1"
not_contains "9648 1: the original window is never signaled from the RESUME doc" "$(cat "$CALLS")" "501"
# shellcheck disable=SC2016  # literal fixture token delimiters
printf -- '---\nsession_ids: %s\n---\n# worker\n\n## Results\n\n- 09:00 LIVE - started, release-token `fixture-pid100`\n- 10:00 WRAPPED - context full, handing off to N70b\n- 11:00 LIVE - resumed, release-token `fixture-pid200`\n- 12:00 WRAPPED - merged\n' "$S9648_SID_O" > "$S9648_ORIG"
printf -- '---\nsession_ids: %s\n---\n# resume\n\n## Results\n\n' "$S9648_SID_R" > "$S9648_RES"
rm -rf "$W/proc" "$W/sessions"; mkdir -p "$W/proc" "$W/sessions"
mkproc 502 relaunch-short-name "$S9648_SID_R" 9502
pgrep_x_stub 502
reset_calls
rc=0; out=$(run "$S9648_RES" 2>&1) || rc=$?
check "9648 2: a RESUME doc whose WRAPPED is in the original doc closes -> rc 0" "$rc" "0"
exact_count "9648 2: the relaunch window is signaled" "$(cat "$CALLS")" "kill -TERM 502" "1"
# shellcheck disable=SC2016  # literal fixture token delimiters
printf -- '---\nsession_ids: %s\n---\n# worker\n\n## Results\n\n- 09:00 LIVE - started, release-token `fixture-pid100`\n- 10:00 WRAPPED - context full, handing off to N70b\n' "$S9648_SID_O" > "$S9648_ORIG"
reset_calls
rc=0; out=$(run "$S9648_RES" 2>&1) || rc=$?
check "9648 2: a predecessor-only WRAPPED is still no hand-off evidence -> rc 4" "$rc" "4"
check "9648 2: that signals nothing" "$(cat "$CALLS")" ""
# shellcheck disable=SC2016  # literal fixture token delimiters
printf -- '---\nsession_ids: %s\n---\n# worker\n\n## Results\n\n- 09:00 LIVE - started, release-token `fixture-pid100`\n- 10:00 WRAPPED - hand-off, resume brief %s\n' "$S9648_SID_O" "$S9648_RES" > "$S9648_ORIG"
# shellcheck disable=SC2016  # literal fixture token delimiters
printf -- '---\nsession_ids: %s\n---\n# resume\n\n## Results\n\n- 11:00 LIVE - resumed, release-token `fixture-pid200`\n- 12:00 WRAPPED - merged\n' "$S9648_SID_R" > "$S9648_RES"
rm -rf "$W/proc" "$W/sessions"; mkdir -p "$W/proc" "$W/sessions"
pgrep_x_stub
reset_calls
rc=0; out=$(run "$S9648_ORIG" 2>&1) || rc=$?
check "9648 3: the original closes after its relaunch was closed -> rc 0" "$rc" "0"
not_contains "9648 3: no 'no completed successor evidence' refusal" "$out" "no completed successor evidence"
printf -- '---\nsession_ids: %s\n---\n# resume\n\n## Results\n\n' "$S9648_SID_R" > "$S9648_RES"
reset_calls
rc=0; out=$(run "$S9648_ORIG" 2>&1) || rc=$?
check "9648 3: a successor with no LIVE and WRAPPED of its own is no evidence of a finished hand-off, but nothing runs under its name: the original is closed already (9662) -> rc 0" "$rc" "0"
contains "9648 3: that reads as CLOSED-ALREADY" "$out" "CLOSED-ALREADY"
rm -rf "$W/proc" "$W/sessions"; mkdir -p "$W/proc" "$W/sessions"
pgrep_x_stub
# shellcheck disable=SC2016  # literal fixture token delimiters
printf -- '# worker\n\n## Results\n\n- 09:00 LIVE - started, release-token `fixture-pid100`\n- 10:00 WRAPPED - context full, handing off to N70b\n' > "$S9648_ORIG"
# shellcheck disable=SC2016  # literal fixture token delimiters
printf -- '---\nsession_ids: %s\n---\n# resume\n\n## Results\n\n- 11:00 LIVE - resumed, release-token `fixture-pid200`\n- 12:00 WRAPPED - merged\n' "$S9648_SID_R" > "$S9648_RES"
rm -rf "$W/proc" "$W/sessions"; mkdir -p "$W/proc" "$W/sessions"
mkproc 502 relaunch-short-name "$S9648_SID_R" 9502
pgrep_x_stub 502
reset_calls
rc=0; out=$(run "$S9648_ORIG" 2>&1) || rc=$?
check "9648 4: an original doc with no session ids never signals the relaunch's window" "$(cat "$CALLS")" ""
rm -rf "$W/proc" "$W/sessions"; mkdir -p "$W/proc" "$W/sessions"
pgrep_x_stub
rm -f "$S9648_ORIG" "$S9648_RES"

O9662="$W/HIMMEL-9-N71-orphan9662-2026-01-01.md"
R9662="$W/HIMMEL-9-N71b-orphan9662-2026-01-01-RESUME.md"
SID_O9662="ffffffff-6666-4666-8666-ffffffffffff"
SID_R9662="11111111-7777-4777-8777-111111111111"
# shellcheck disable=SC2016  # literal fixture token delimiters
printf -- '---\nsession_ids: %s\n---\n# worker\n\n## Results\n\n- 09:00 LIVE - started, release-token `fixture-pid100`\n- 10:00 WRAPPED - PR 4242 open, hand-off to %s\n' "$SID_O9662" "$(basename "$R9662")" > "$O9662"
printf -- '---\nsession_ids: %s\n---\n# resume\n\n## Results\n\n## State at hand-off\n\n- PR 4242 open\n' "$SID_R9662" > "$R9662"
rm -rf "$W/proc" "$W/sessions"; mkdir -p "$W/proc" "$W/sessions"
mkproc 510 HIMMEL-9-N71-orphan9662-2026-01-01 "$SID_O9662" 9510
pgrep_x_stub 510
reset_calls
rc=0; out=$(run "$O9662" 2>&1) || rc=$?
check "9662 1: an unlaunched RESUME doc, original WRAPPED, its window live -> rc 0" "$rc" "0"
exact_count "9662 1: the original's window is signaled once" "$(cat "$CALLS")" "kill -TERM 510" "1"
rm -rf "$W/proc" "$W/sessions"; mkdir -p "$W/proc" "$W/sessions"
pgrep_x_stub
reset_calls
rc=0; out=$(run "$O9662" 2>&1) || rc=$?
check "9662 2: an unlaunched RESUME doc, the original's window already gone -> rc 0" "$rc" "0"
contains "9662 2: that reads as CLOSED-ALREADY" "$out" "CLOSED-ALREADY"
check "9662 2: nothing is signaled" "$(cat "$CALLS")" ""
for booting in "HIMMEL-9-N71b-orphan9662-2026-01-01" "HIMMEL-9-N71b-orphan9662-2026-01-01-RESUME"; do
    rm -rf "$W/proc" "$W/sessions"; mkdir -p "$W/proc" "$W/sessions"
    mkproc 510 HIMMEL-9-N71-orphan9662-2026-01-01 "$SID_O9662" 9510
    mkproc 511 "$booting" "$SID_R9662" 9511
    pgrep_x_stub 510 511
    reset_calls
    rc=0; out=$(run "$O9662" 2>&1) || rc=$?
    check "9662 3: a live session named $booting -> rc 4" "$rc" "4"
    check "9662 3: $booting: nothing signaled" "$(cat "$CALLS")" ""
done
rm -rf "$W/proc" "$W/sessions"; mkdir -p "$W/proc" "$W/sessions"
mkproc 510 HIMMEL-9-N71-orphan9662-2026-01-01 "$SID_O9662" 9510
mkproc 512 short-boot-name "$SID_R9662" 9512
pgrep_x_stub 510 512
reset_calls
rc=0; out=$(run "$O9662" 2>&1) || rc=$?
check "9662 4: a live session proven by the RESUME doc's session id -> rc 4" "$rc" "4"
check "9662 4: that session id: nothing signaled" "$(cat "$CALLS")" ""
# shellcheck disable=SC2016  # literal fixture token delimiters
printf -- '---\nsession_ids: %s\n---\n# worker\n\n## Results\n\n- 09:00 LIVE - started, release-token `fixture-pid100`\n' "$SID_O9662" > "$O9662"
rm -rf "$W/proc" "$W/sessions"; mkdir -p "$W/proc" "$W/sessions"
mkproc 510 HIMMEL-9-N71-orphan9662-2026-01-01 "$SID_O9662" 9510
pgrep_x_stub 510
reset_calls
rc=0; out=$(run "$O9662" 2>&1) || rc=$?
check "9662 5: an unlaunched RESUME doc, original tail LIVE -> rc 4" "$rc" "4"
check "9662 5: original tail LIVE: nothing signaled" "$(cat "$CALLS")" ""
reset_calls
rc=0; out=$(run "$R9662" 2>&1) || rc=$?
check "9662 6: the unlaunched RESUME doc itself -> rc 4" "$rc" "4"
check "9662 6: the RESUME doc: nothing signaled" "$(cat "$CALLS")" ""
rm -rf "$W/proc" "$W/sessions"; mkdir -p "$W/proc" "$W/sessions"
pgrep_x_stub
rm -f "$O9662" "$R9662"

# --- 24: no handovers/ leaked into the real repo ----------------
post_handovers=absent
[ -n "$REPO_ROOT" ] && [ -e "$REPO_ROOT/handovers" ] && post_handovers=present
check "no-leak: this suite left no handovers/ dir behind in the repo root" "$post_handovers" "$pre_handovers"

echo "----"
PKEY=HIMMEL-9848
PDOC="$W/$PKEY-N990-proof.md"; PFLEET="$W/proof-fleet.json"
jq -n --arg d "$PDOC" '{schema:1,workers:[{doc:$d,label:"N990"}]}' > "$PFLEET"
pgrep_x_stub
export PROOF_MIRROR_DIR="$W/absent-mirror"
printf '# proof\n## Results\n- 10:00 WRAPPED — proof %s verdict=KEEP evidence=%s\n' "$PKEY" "$W/absent-proof.md" > "$PDOC"
before_proof="$(cat "$W/owed.jsonl" 2>/dev/null)"
out=$(run --fleet "$PFLEET" "$PDOC" 2>&1); rc=$?
check "9848 a KEEP wrap retires" "$rc/$(jq '.workers | length' "$PFLEET")" 0/0
check "9848 a KEEP wrap writes no ledger row" "$(cat "$W/owed.jsonl" 2>/dev/null)" "$before_proof"
printf '# proof\n## Results\n- 10:00 WRAPPED — proof %s verdict=CLOSE evidence=%s\n' "$PKEY" "$W/absent-proof.md" > "$PDOC"
jq -n --arg d "$PDOC" '{schema:1,workers:[{doc:$d,label:"N990"}]}' > "$PFLEET"
before_proof="$(cat "$W/owed.jsonl" 2>/dev/null)"
out=$(run --check --fleet "$PFLEET" "$PDOC" 2>&1); rc=$?
check "9848 check rc" "$rc" 0
check "9848 check writes no ledger" "$(cat "$W/owed.jsonl" 2>/dev/null)" "$before_proof"
out=$(PROOF_OWE_BIN=/bin/false run --fleet "$PFLEET" "$PDOC" 2>&1); rc=$?
check "9848 failed persistence blocks direct retirement" "$rc" 9
check "9848 failed persistence keeps manifest" "$(jq '.workers | length' "$PFLEET")" 1
out=$(PROOF_OWE_BIN=/bin/false run --sweep --fleet "$PFLEET" 2>&1)
contains "9848 sweep reports persistence refusal" "$out" 'refused=1'
check "9848 failed sweep keeps manifest" "$(jq '.workers | length' "$PFLEET")" 1
out=$(run --sweep --fleet "$PFLEET" 2>&1); rc=$?
check "9848 sweep rc" "$rc" 0
check "9848 sweep persisted pending proof" "$(jq -r 'select(.action == "validate-proof") | .validation' "$W/owed.jsonl" 2>/dev/null)" pending
check "9848 sweep retires only after persistence" "$(jq '.workers | length' "$PFLEET")" 0
out=$(run "$PDOC" 2>&1); rc=$?
check "9848 direct replay rc" "$rc" 0
check "9848 direct replay leaves one action" "$(jq -s '[.[] | select(.action == "validate-proof")] | length' "$W/owed.jsonl" 2>/dev/null)" 1
unset PROOF_MIRROR_DIR

# The actual TERM stub checks persistence before recording a signal. A failed
# writer must prevent that signal even when the same action already exists.
mkcmdline 990 claude -n "$PKEY-N990-proof"
pgrep_x_stub 990
reset_calls
export PROOF_EXPECT_LEDGER="$W/owed.jsonl" PROOF_MIRROR_DIR="$W/no-mirror"
out=$(PROOF_OWE_BIN=/bin/false run "$PDOC" 2>&1); rc=$?
check "9848 writer failure blocks TERM" "$rc" 9
check "9848 no signal on persistence failure" "$(cat "$CALLS")" ""
out=$(run "$PDOC" 2>&1); rc=$?
check "9848 live proof closes after persistence" "$rc" 0
contains "9848 TERM stub observed pending action" "$(cat "$CALLS")" 'kill -TERM 990'
unset PROOF_EXPECT_LEDGER PROOF_MIRROR_DIR

FIN="$W/fin"; FIN_WT="$FIN/.claude/worktrees/demo"
mkdir -p "$FIN_WT"
git -C "$FIN_WT" init -q
git -C "$FIN_WT" -c user.email=t@example.invalid -c user.name=t commit -q --allow-empty -m one
FIN_HEAD=$(git -C "$FIN_WT" rev-parse HEAD)
FIN_MERGE=89abcdef89abcdef89abcdef89abcdef89abcdef
cat > "$W/bin/gh-fin" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$CALLS_LOG"
case "$*" in "pr view "*) cat "$CWL_FIN_VIEW"; exit 0 ;; esac
exit 1
STUB
chmod +x "$W/bin/gh-fin"
export CLOSE_WRAPPED_WORKER_GH="$W/bin/gh-fin" CWL_FIN_VIEW="$W/fin-view.json"
fin_view() { printf '{"state":"%s","headRefOid":"%s","mergeCommit":{"oid":"%s"}}\n' "$1" "$2" "$FIN_MERGE" > "$CWL_FIN_VIEW"; }
rm -rf "$W/proc"; mkdir -p "$W/proc"
mkcmdline 410 claude -n "$SESSION_NAME" work
pgrep_x_stub 410
mkdoc "- 10:00 READY 55 $FIN_HEAD GREEN" "worktree: \`$FIN_WT\`"
acq_out="$(HANDOVER_DIR="$W/handover-root" bash "$QL" acquire "$DOC" "cwl-test-holder" 2>&1)"
token="$(printf '%s' "$acq_out" | sed -n "s/.*release-token: \`\([^\`]*\)\`.*/\\1/p")"

fin_view MERGED "$FIN_HEAD"
reset_calls
rc=0; out=$(run "$DOC" 2>&1) || rc=$?
check "finished: without the flag a held lock still refuses" "$rc" "3"
reset_calls
rc=0; out=$(run --finished --check "$DOC" 2>&1) || rc=$?
check "finished --check: merged and clean -> rc 0" "$rc" "0"
contains "finished --check: says SAFE-TO-CLOSE" "$out" "SAFE-TO-CLOSE"
not_contains "finished --check: nothing signalled" "$(cat "$CALLS")" "kill"
reset_calls
rc=0; out=$(run --finished "$DOC" 2>&1) || rc=$?
check "finished: merged, clean at the merged head, lock held, no WRAPPED -> rc 0" "$rc" "0"
exact_count "finished: kill called once with the matched pid" "$(cat "$CALLS")" "kill -TERM 410" "1"

touch "$FIN_WT/stray.txt"
reset_calls
rc=0; out=$(run --finished "$DOC" 2>&1) || rc=$?
check "finished: a dirty worktree is refused -> rc 10" "$rc" "10"
contains "finished: the refusal says dirty" "$out" "not clean"
not_contains "finished: dirty -> kill never called" "$(cat "$CALLS")" "kill"
rm -f "$FIN_WT/stray.txt"

fin_view MERGED 0000000000000000000000000000000000000001
reset_calls
rc=0; out=$(run --finished "$DOC" 2>&1) || rc=$?
check "finished: a worktree not at the PR head is refused -> rc 10" "$rc" "10"
not_contains "finished: moved head -> kill never called" "$(cat "$CALLS")" "kill"

fin_view OPEN "$FIN_HEAD"
reset_calls
rc=0; out=$(run --finished "$DOC" 2>&1) || rc=$?
check "finished: an open PR is refused -> rc 10" "$rc" "10"
not_contains "finished: open PR -> kill never called" "$(cat "$CALLS")" "kill"

fin_view MERGED "$FIN_HEAD"
mkdoc "- 10:00 LIVE - building" "worktree: \`$FIN_WT\`"
reset_calls
rc=0; out=$(run --finished "$DOC" 2>&1) || rc=$?
check "finished: a doc naming no PR is refused -> rc 10" "$rc" "10"
mkdoc "- 10:00 READY 55 $FIN_HEAD GREEN" "worktree: \`$W/fin/gone/.claude/worktrees/nowhere\`"
reset_calls
rc=0; out=$(run --finished "$DOC" 2>&1) || rc=$?
check "finished: no existing worktree to prove clean is refused -> rc 10" "$rc" "10"
rc=0; run --finished --chief "$DOC" >/dev/null 2>&1 || rc=$?
check "finished: --finished with --chief is a usage error" "$rc" "2"
mkdoc "- 10:00 READY 55 $FIN_HEAD GREEN" "worktree: \`$FIN_WT\`"
rm -rf "$W/proc"; mkdir -p "$W/proc"; pgrep_x_stub
fin_manifest="$W/fin.fleet.json"
bash "$HERE/fleet-manifest.sh" add "$fin_manifest" --lane native "$DOC" >/dev/null
reset_calls
rc=0; out=$(run --finished --fleet "$fin_manifest" "$DOC" 2>&1) || rc=$?
check "finished: no live session while the lock is held -> rc 3" "$rc" "3"
not_contains "finished: no live session while the lock is held is not CLOSED-ALREADY" "$out" "CLOSED-ALREADY"
check "finished: that refusal keeps the manifest row" "$(jq --arg d "$DOC" 'any(.workers[]; .doc == $d)' "$fin_manifest")" "true"
[ -n "$token" ] && HANDOVER_DIR="$W/handover-root" bash "$QL" release "$DOC" "$token" >/dev/null 2>&1
unset CLOSE_WRAPPED_WORKER_GH CWL_FIN_VIEW

unset RW_HOOK RW_PGREP_BIN
RW="$W/reapproc"
RW_CLAUDE="$W/reapproc.claude-pids"
RW_PGREP="$W/bin-rw/pgrep"
mkdir -p "$W/bin-rw"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nif [ "$1" = "-x" ]; then cat %q; exit 0; fi\nexit 1\n' "$RW_CLAUDE" > "$RW_PGREP"
chmod +x "$RW_PGREP"
rw_reset() { rm -rf "$RW"; mkdir -p "$RW"; : > "$RW_CLAUDE"; reset_calls; }
rw_proc() {
    local pid="$1" comm="$2" st="$3" pp="$4" start="$5"; shift 5
    mkdir -p "$RW/$pid"
    printf '%s (%s) %s %s 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 %s 0 0\n' "$pid" "$comm" "$st" "$pp" "$start" > "$RW/$pid/stat"
    if [ "$#" -gt 0 ]; then printf '%s\0' "$@" > "$RW/$pid/cmdline"; else : > "$RW/$pid/cmdline"; fi
    if [ "$comm" = claude ]; then echo "$pid" >> "$RW_CLAUDE"; fi
    return 0
}
rw_empty_window() {
    rw_reset
    rw_proc 5100 konsole S 1 500 konsole --separate -p tabtitle=HIMMEL-tabs-X -e sleep 60
    rw_proc 5101 bash Z 5100 501
}
rw_unreadable_stat() {
    chmod 000 "$RW/$1/stat"
    if [ -r "$RW/$1/stat" ]; then rm -f "$RW/$1/stat"; mkdir "$RW/$1/stat"; fi
}
run_reap() {
    CALLS_LOG="$CALLS" CLAUDE_SESSIONS_PROC="$RW" CLAUDE_SESSIONS_PGREP="${RW_PGREP_BIN:-$RW_PGREP}" \
        RW_CLAUDE_PIDS="$RW_CLAUDE" KILL_BIN="$KILL_STUB" CLOSE_WRAPPED_WORKER_REAP_HOOK="${RW_HOOK:-}" \
        bash "$SCRIPT" "$@"
}

rw_reset
rw_proc 5000 konsole S 1 100 konsole --separate -p tabtitle=HIMMEL-tabs-X -e sleep 60
rw_proc 5001 claude S 5000 101 claude -n HIMMEL-1-N2-other
rc=0; out=$(run_reap --reap-window 5000 2>&1) || rc=$?
check "R1 reap-window: a live claude child refuses -> rc 12" "$rc" "12"
contains "R1 reap-window: the refusal names the claude and its session" "$out" "claude pid=5001 session=HIMMEL-1-N2-other"
check "R1 reap-window: nothing was signalled" "$(cat "$CALLS")" ""

rw_reset
rw_proc 5000 konsole S 1 100 konsole --separate -p tabtitle=HIMMEL-tabs-X -e sleep 60
rw_proc 5010 script S 5000 101 script -qc claude /dev/null
rw_proc 5011 claude S 5010 102 claude -n HIMMEL-1-N2-deep
rc=0; out=$(run_reap --reap-window 5000 2>&1) || rc=$?
check "R2 reap-window: a claude three levels down refuses -> rc 12" "$rc" "12"
contains "R2 reap-window: the deep claude is named" "$out" "claude pid=5011 session=HIMMEL-1-N2-deep"
check "R2 reap-window: nothing was signalled" "$(cat "$CALLS")" ""

rw_empty_window
rc=0; out=$(run_reap --reap-window 5100 2>&1) || rc=$?
check "R3 reap-window: an empty window is reaped -> rc 0" "$rc" "0"
contains "R3 reap-window: prints REAPED" "$out" "REAPED 5100"
check "R3 reap-window: the kill log is exactly one TERM to that pid" "$(cat "$CALLS")" "kill -TERM 5100"

rw_reset
rw_proc 5200 bash S 1 200 bash
rw_proc 5300 konsole S 1 300 konsole --separate -p tabtitle=PROJ-1-N1-a -e sleep 60
rc=0; run_reap --reap-window 5200 >/dev/null 2>&1 || rc=$?
check "R4 reap-window: a bash pid is refused -> rc 13" "$rc" "13"
rc=0; run_reap --reap-window 5300 >/dev/null 2>&1 || rc=$?
check "R4 reap-window: a konsole without a tabtitle=HIMMEL- argument is refused -> rc 13" "$rc" "13"
check "R4 reap-window: nothing was signalled" "$(cat "$CALLS")" ""
RW_PGREP_GONE="$W/bin-rw/pgrep-window-exits"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nrm -rf "$CLAUDE_SESSIONS_PROC/5100"\nif [ "$1" = "-x" ]; then cat %q; exit 0; fi\nexit 1\n' "$RW_CLAUDE" > "$RW_PGREP_GONE"
chmod +x "$RW_PGREP_GONE"
rw_empty_window
rc=0; RW_PGREP_BIN="$RW_PGREP_GONE" run_reap --reap-window 5100 >/dev/null 2>&1 || rc=$?
check "R4 reap-window: a window that exits during the read is gone -> rc 13" "$rc" "13"
check "R4 reap-window: the exited window was not signalled" "$(cat "$CALLS")" ""

rw_empty_window
rc=0; out=$(run_reap --check --reap-window 5100 2>&1) || rc=$?
check "R5 reap-window: --check on an empty window -> rc 0" "$rc" "0"
contains "R5 reap-window: --check prints SAFE-TO-REAP" "$out" "SAFE-TO-REAP 5100"
check "R5 reap-window: --check signals nothing" "$(cat "$CALLS")" ""
rw_proc 5103 bash S 5100 503 bash
rw_proc 5104 'we(ird) x' S 5100 504
rc=0; out=$(run_reap --check --reap-window 5100 2>&1) || rc=$?
check "R5 reap-window: --check with a live bash child -> rc 12" "$rc" "12"
contains "R5 reap-window: --check names the non-claude child" "$out" "pid=5103 cmd=bash"
contains "R5 reap-window: a comm holding spaces and parentheses is read whole" "$out" "pid=5104 cmd=we(ird) x"
rc=0; out=$(run_reap --reap-window 5100 2>&1) || rc=$?
check "R5 reap-window: the real form with a live bash child -> rc 12" "$rc" "12"
contains "R5 reap-window: the real form names the non-claude child" "$out" "pid=5103 cmd=bash"
check "R5 reap-window: nothing was signalled" "$(cat "$CALLS")" ""

rw_empty_window
rc=0; run_reap --reap-window >/dev/null 2>&1 || rc=$?
check "R6 reap-window: no pid -> rc 2 (regression guard, passes on the base)" "$rc" "2"
rc=0; run_reap --reap-window 0 >/dev/null 2>&1 || rc=$?
check "R6 reap-window: pid 0 -> rc 2 (regression guard, passes on the base)" "$rc" "2"
rc=0; run_reap --reap-window abc >/dev/null 2>&1 || rc=$?
check "R6 reap-window: a non-decimal pid -> rc 2 (regression guard, passes on the base)" "$rc" "2"
rc=0; run_reap --reap-window 5100 --finished >/dev/null 2>&1 || rc=$?
check "R6 reap-window: with a trailing --finished -> rc 2 (regression guard, passes on the base)" "$rc" "2"
rc=0; run_reap --finished --reap-window 5100 >/dev/null 2>&1 || rc=$?
check "R6 reap-window: after --finished -> rc 2 (regression guard, passes on the base)" "$rc" "2"
rc=0; run_reap --check --reap-window 5100 --fleet "$W/none.json" >/dev/null 2>&1 || rc=$?
check "R6 reap-window: with --fleet -> rc 2 (regression guard, passes on the base)" "$rc" "2"
rc=0; run_reap --sweep --reap-window 5100 >/dev/null 2>&1 || rc=$?
check "R6 reap-window: with --sweep -> rc 2 (regression guard, passes on the base)" "$rc" "2"
check "R6 reap-window: usage forms signalled nothing" "$(cat "$CALLS")" ""
rw_empty_window
rw_unreadable_stat 5101
rc=0; run_reap --reap-window 5100 >/dev/null 2>&1 || rc=$?
check "R6 reap-window: an unreadable stat entry beside a readable target -> rc 1" "$rc" "1"
check "R6 reap-window: the plumbing failure signalled nothing" "$(cat "$CALLS")" ""
rm -rf "$RW/5101/stat"

RW_HOOK7="$W/rw-hook7.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nprintf "5100 (konsole) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 99999 0 0\\n" > "$CLAUDE_SESSIONS_PROC/5100/stat"\n' > "$RW_HOOK7"
chmod +x "$RW_HOOK7"
rw_empty_window
rc=0; RW_HOOK="$RW_HOOK7" run_reap --reap-window 5100 >/dev/null 2>&1 || rc=$?
check "R7 reap-window: a start time that changes between the reads -> rc 13" "$rc" "13"
check "R7 reap-window: nothing was signalled" "$(cat "$CALLS")" ""

RW_HOOK8="$W/rw-hook8.sh"
cat > "$RW_HOOK8" <<'HOOK'
#!/usr/bin/env bash
mkdir -p "$CLAUDE_SESSIONS_PROC/5102"
printf '5102 (claude) S 5100 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 502 0 0\n' > "$CLAUDE_SESSIONS_PROC/5102/stat"
printf 'claude\0-n\0HIMMEL-1-N2-late\0' > "$CLAUDE_SESSIONS_PROC/5102/cmdline"
echo 5102 >> "$RW_CLAUDE_PIDS"
HOOK
chmod +x "$RW_HOOK8"
rw_empty_window
rc=0; out=$(RW_HOOK="$RW_HOOK8" run_reap --reap-window 5100 2>&1) || rc=$?
check "R8 reap-window: a claude that appears between the reads -> rc 12" "$rc" "12"
contains "R8 reap-window: the late claude is named" "$out" "claude pid=5102 session=HIMMEL-1-N2-late"
check "R8 reap-window: nothing was signalled" "$(cat "$CALLS")" ""

mkdir -p "$W/empty-proc" || { echo "FAIL - R6 reap-window: cannot create the empty process table fixture"; fails=$((fails+1)); }
lib_rc=0; (. "$HERE/../../lib/proc-descendants.sh"; CLAUDE_SESSIONS_PROC="$W/empty-proc" proc_descendants_live 5100) >/dev/null 2>&1 || lib_rc=$?
check "R6 reap-window: a process table that does not list the pid reads as unreadable, not as empty -> rc 2" "$lib_rc" "2"

if [ "$fails" -eq 0 ]; then
    echo "ALL OK"
    exit 0
else
    echo "FAILURES: $fails"
    exit 1
fi
