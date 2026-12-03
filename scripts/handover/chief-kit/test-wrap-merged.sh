#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016  # SC2016: the case-12 stubs are written with literal $ for the stub to expand; SC2015: A && B || C is intentional in check()/the final line, as in test-append-results.sh
# scripts/handover/chief-kit/test-wrap-merged.sh - suite for wrap-merged.sh
# the one-call MERGED + WRAPPED for a worker. Hermetic: gh, git,
# close-wrapped-worker.sh, board.mjs and the Jira CLI are stubs (the WM_* seams);
# fleet-manifest.sh and append-results.sh are real, against temp files.
#
# Cases:
#   1. usage: missing --doc / --fleet / worker doc            -> rc 2
#   2. happy path: PR read from the worker doc, bullet carries mergeCommit.oid's
#      first 8 chars (NOT the head oid the worker reported), close + pull + board
#      each called once, ticket status read, Jira never transitioned -> rc 0
#   3. --pr overrides the doc's PR
#   4. PR not MERGED                                       -> rc 3, nothing else ran
#   5. close refusal (rc 4) propagates, names the step; no pull, no bullet
#   6. re-run (close reports 0 sessions): close asked again, entry retired, no duplicate bullet, rc 0
#   7. pull failure                                        -> rc 5, no bullet
#   8. no PR in the doc and no --pr                        -> rc 2
#   9. manifest failure (inside close, or retiring an entry) -> rc 1, no pull, no bullet
#  10. relative / symlinked-dir worker path resolves to the manifest's absolute form
#  11. WRAPPED, absent from the manifest, window alive     -> close still asked; its
#      refusal (rc 6, or 2 sessions rc 5) propagates, no pull, no bullet
#  12. checkout path with a space: default close/board commands still run
#  13. board failure -> rc 7;  14. append failure -> rc 6, the board still re-rendered
#
# Platform guard: Linux bash 3.2+ (fleet-manifest.sh needs flock + jq).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/wrap-merged.sh"

W="$(mktemp -d "${TMPDIR:-/tmp}/wm-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
W="$(cd "$W" && pwd)"
export HOME="$W/home"
SENT="$HOME/.himmel/state/jira-mirror/HIMMEL.versions.tsv"
mkdir -p "${SENT%/*}"
printf 'v1.0.1\ttrue\t2026-10-01\nv1.1.0\ttrue\t2026-10-15\nv1.1.3\tfalse\t2026-12-01\nv1.1.4\tfalse\t2027-01-01\n' > "$SENT"
SENT_BEFORE="$(cksum < "$SENT")"
fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$2] does not contain [$3]"; fails=$((fails+1)) ;; esac; }
lacks()    { case "$2" in *"$3"*) echo "FAIL - $1: [$2] contains [$3]"; fails=$((fails+1)) ;; *) echo "ok - $1" ;; esac; }

HEAD_OID="1111111111111111111111111111111111111111"
MERGE_OID="abcdef0123456789abcdef0123456789abcdef01"

# --- stubs (each appends its argv to a call log) --------------------------
mkdir -p "$W/bin"
cat > "$W/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >> "$WM_CALLS"
if [ "$WM_PR_STATE" = MERGED ]; then
    printf '{"state":"MERGED","headRefOid":"%s","mergeCommit":{"oid":"%s"}}\n' "$WM_HEAD_OID" "$WM_MERGE_OID"
else
    printf '{"state":"%s","headRefOid":"%s","mergeCommit":null}\n' "$WM_PR_STATE" "$WM_HEAD_OID"
fi
EOF
cat > "$W/bin/close" <<'EOF'
#!/usr/bin/env bash
echo "close $*" >> "$WM_CALLS"
[ -z "${WM_CLOSE_ERR:-}" ] || echo "$WM_CLOSE_ERR" >&2
exit "${WM_CLOSE_RC:-0}"
EOF
cat > "$W/bin/git" <<'EOF'
#!/usr/bin/env bash
echo "git $*" >> "$WM_CALLS"
exit "${WM_PULL_RC:-0}"
EOF
cat > "$W/bin/board" <<'EOF'
#!/usr/bin/env bash
echo "board $*" >> "$WM_CALLS"
exit "${WM_BOARD_RC:-0}"
EOF
cat > "$W/bin/jira" <<'EOF'
#!/usr/bin/env bash
echo "jira $*" >> "$WM_CALLS"
echo "pk=${JIRA_PROJECT_KEY:-} $1" >> "$WM_CALLS.pk"
[ "$1" != versions ] || { printf 'v1.0.1\tfalse\t2026-12-01\n'; exit 0; }
[ "$1" != mirror ] || exit "${WM_MIRROR_RC:-0}"
printf 'HIMMEL-5594\tTask\tIn Review\ttitle\n'
EOF
chmod +x "$W"/bin/*

export WM_GH="$W/bin/gh" WM_CLOSE="$W/bin/close" WM_GIT="$W/bin/git" WM_BOARD="$W/bin/board" WM_JIRA="$W/bin/jira"
export WM_PRIMARY="$W/primary" WM_CALLS="$W/calls" WM_HEAD_OID="$HEAD_OID" WM_MERGE_OID="$MERGE_OID"
mkdir -p "$W/primary"
TTREAD=ghp_READTOKEN0123456789
mkdir -p "$W/ttroot" "$W/emptyroot" "$W/tt" "$W/himmelcfg"
printf 'himmel_github_token_vm2=%s\n' "$TTREAD" > "$W/ttroot/.env"
: > "$W/emptyroot/.env"
ln -s "$HERE/fixtures/gh-two-token-stub.sh" "$W/tt/gh"
export GH_READ_ENV_ROOT="$W/emptyroot" HIMMEL_SECRETS_KEYRING=off HIMMEL_CONFIG_DIR="$W/himmelcfg"
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY

# fresh fixture: chief doc, manifest with the worker, worker doc naming PR 777
fixture() {
    : > "$WM_CALLS"
    CHIEF="$W/2026-roadmap-chief.md"
    MANIFEST="$W/2026-roadmap-chief.fleet.json"
    WORKER="$W/HIMMEL-5594-N2034-wrap-merged-2026-10-14.md"
    rm -f "$MANIFEST" "$MANIFEST.lock"
    printf '# chief\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE chief\n' > "$CHIEF"
    printf '# worker\nRETASK token x\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE x\n- 10:30 READY 777 %s GREEN\n- 10:40 WRAPPED\n' "$HEAD_OID" > "$WORKER"
    bash "$HERE/fleet-manifest.sh" add "$MANIFEST" --lane native "$WORKER" >/dev/null || { echo "FAIL: fixture manifest add" >&2; exit 1; }
    export WM_PR_STATE=MERGED WM_CLOSE_RC=0 WM_PULL_RC=0 WM_BOARD_RC=0 WM_CLOSE_ERR=""
}
NO_SESSION='close-wrapped-worker: refusing - 0 live session(s) matched worker names [x] (need exactly 1)'
run() { rc=0; out="$(bash "$SCRIPT" "$@" 2>&1)" || rc=$?; calls="$(cat "$WM_CALLS")"; }

# --- 1. usage -------------------------------------------------------------
fixture
run --fleet "$MANIFEST" "$WORKER";                     check "1: no --doc -> rc 2" "$rc" 2
run --doc "$CHIEF" "$WORKER";                        check "1: no --fleet -> rc 2" "$rc" 2
run --doc "$CHIEF" --fleet "$MANIFEST";           check "1: no worker doc -> rc 2" "$rc" 2

# --- 2. happy path --------------------------------------------------------
fixture
run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "2: rc 0" "$rc" 0
contains "2: gh asked about PR 777" "$calls" "pr view 777"
contains "2: close called with --fleet and the worker doc" "$calls" "close --fleet $MANIFEST $WORKER"
contains "2: primary fetched origin main into its tracking ref" "$calls" "git -C $WM_PRIMARY fetch origin +refs/heads/main:refs/remotes/origin/main"
contains "2: primary fast-forwarded to the tracking ref" "$calls" "git -C $WM_PRIMARY merge --ff-only refs/remotes/origin/main"
lacks "2: never a pull (it reads FETCH_HEAD)" "$calls" " pull"
contains "2: board re-rendered with --changed" "$calls" "board --doc $CHIEF --changed"
check "2: close, fetch, merge and board each ran exactly once" "$(grep -c -e '^close ' -e '^git ' -e '^board ' "$WM_CALLS")" 4
bullet="$(tail -n 1 "$CHIEF")"
contains "2: bullet records mergeCommit.oid[0:8]" "$bullet" "MERGED #777 → abcdef01"
lacks "2: bullet never carries the head oid" "$bullet" "11111111"
contains "2: bullet names label + ticket status" "$bullet" "N2034"
contains "2: bullet names ticket status" "$bullet" "HIMMEL-5594 In Review"
contains "2: bullet says window closed" "$bullet" "WRAPPED, window closed."
lacks "2: bullet has no >" "$bullet" ">"
lacks "2: Jira never transitioned" "$calls" "jira transition"

# --- 3. --pr overrides ----------------------------------------------------
fixture
run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER" --pr 888
contains "3: gh asked about PR 888" "$calls" "pr view 888"
contains "3: bullet names #888" "$(tail -n 1 "$CHIEF")" "MERGED #888"

# --- 3b. the merged PR is printed for the caller --------------------------
fixture
printf '# worker\n\n## Results (newest at the bottom)\n\n- 10:00 PR 111 opened\n- 10:30 READY 222 %s GREEN\n- 10:40 WRAPPED\n' "$HEAD_OID" > "$WORKER"
run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "3b: rc 0" "$rc" 0
contains "3b: prints the merged PR (newest bullet)" "$out" "wrap-merged: merged pr=222 sha="

# --- 4. not merged --------------------------------------------------------
fixture
WM_PR_STATE=OPEN run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "4: rc 3" "$rc" 3
contains "4: names the step" "$out" "pr-state"
lacks "4: close not called" "$calls" "close "
lacks "4: an unmerged PR re-renders no board" "$calls" "board "
check "4: chief doc unchanged" "$(tail -n 1 "$CHIEF")" "- 10:00 LIVE chief"

# --- 5. close refusal propagates -----------------------------------------
fixture
WM_CLOSE_RC=4 run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "5: close rc 4 propagates" "$rc" 4
contains "5: names the step" "$out" "close-wrapped-worker"
lacks "5: no pull" "$calls" "pull"
check "5: no bullet" "$(tail -n 1 "$CHIEF")" "- 10:00 LIVE chief"
contains "5: a failed step after a merged PR still re-renders the board" "$calls" "board --doc $CHIEF --changed"

# --- 6. re-run is idempotent ---------------------------------------------
fixture
run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
: > "$WM_CALLS"
# second run: the window is gone, so close reports 0 sessions (the stub left the entry in the manifest)
WM_CLOSE_RC=5 WM_CLOSE_ERR="$NO_SESSION" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "6: re-run rc 0" "$rc" 0
check "6: exactly one MERGED bullet" "$(grep -c 'MERGED #777' "$CHIEF")" 1
contains "6: close asked again, never skipped" "$calls" "close --fleet $MANIFEST $WORKER"
check "6: the stale manifest entry is retired" "$(bash "$HERE/fleet-manifest.sh" list "$MANIFEST")" ""

# --- 7. pull failure ------------------------------------------------------
fixture
WM_PULL_RC=1 run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "7: rc 5" "$rc" 5
contains "7: names the step" "$out" "pull"
check "7: no bullet" "$(tail -n 1 "$CHIEF")" "- 10:00 LIVE chief"
contains "7: the board is still re-rendered" "$calls" "board --doc $CHIEF --changed"
WM_PULL_RC=1 WM_BOARD_RC=1 run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "7: a failing board after a failed pull keeps the pull's rc" "$rc" 5

# --- 9. a manifest failure inside close is a failure ----------------------
fixture
WM_CLOSE_RC=1 WM_CLOSE_ERR='close-wrapped-worker: session closed but fleet manifest update failed' run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "9: rc 1" "$rc" 1
contains "9: names the step" "$out" "close-wrapped-worker"
lacks "9: no pull" "$calls" "pull"
check "9: no bullet" "$(tail -n 1 "$CHIEF")" "- 10:00 LIVE chief"
# 0 sessions but the manifest entry cannot be retired: rc 1, no pull, no bullet
fixture
printf 'not json' > "$MANIFEST"
WM_CLOSE_RC=5 WM_CLOSE_ERR="$NO_SESSION" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "9: manifest remove failure rc 1" "$rc" 1
contains "9: names the manual step" "$out" "fleet-manifest.sh remove"
lacks "9: no pull" "$calls" "pull"
check "9: no bullet" "$(tail -n 1 "$CHIEF")" "- 10:00 LIVE chief"

# --- 8. no PR anywhere ----------------------------------------------------
fixture
printf '# worker\n\n## Results\n\n- 10:00 LIVE x\n' > "$WORKER"
run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "8: rc 2" "$rc" 2
contains "8: says no PR" "$out" "no PR"

# --- 10. relative / symlinked-dir worker path still matches the manifest -----
fixture
cd "$W" || exit 1
run --doc "$CHIEF" --fleet "$MANIFEST" "${WORKER##*/}"
cd "$HERE" || exit 1
check "10: relative worker path rc 0" "$rc" 0
contains "10: close ran for the absolute path" "$calls" "close --fleet $MANIFEST $WORKER"
fixture
ln -s "$W" "$W/dirlink"
run --doc "$CHIEF" --fleet "$MANIFEST" "$W/dirlink/${WORKER##*/}"
contains "10: symlinked dir resolves, close ran" "$calls" "close --fleet $MANIFEST $WORKER"
rm -f "$W/dirlink"

# --- 11. WRAPPED but absent from the manifest with the window alive ---------
# (a symlinked root, a // path or a worker added without --fleet): the manifest is
# no proof, so close still runs, and its refusal stops the run.
fixture
bash "$HERE/fleet-manifest.sh" remove "$MANIFEST" "$WORKER" >/dev/null 2>&1 || { echo "FAIL: fixture manifest remove" >&2; exit 1; }
WM_CLOSE_RC=6 WM_CLOSE_ERR='close-wrapped-worker: refusing - subtree alive' run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "11: rc 6 propagates" "$rc" 6
contains "11: close was asked" "$calls" "close --fleet $MANIFEST $WORKER"
contains "11: a refused close says so on the line the waiter reads as retryable" "$out" "wrap-merged: step close-wrapped-worker failed"
lacks "11: no pull" "$calls" "pull"
check "11: no bullet" "$(tail -n 1 "$CHIEF")" "- 10:00 LIVE chief"
lacks "11: never says window closed" "$out" "window already closed"
# more than one session matched: also a refusal, not an already-closed
WM_CLOSE_RC=5 WM_CLOSE_ERR='close-wrapped-worker: refusing - 2 live session(s) matched' run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "11: 2 sessions rc 5" "$rc" 5
lacks "11: 2 sessions: no pull" "$calls" "pull"
check "11: 2 sessions: no bullet" "$(tail -n 1 "$CHIEF")" "- 10:00 LIVE chief"

# --- 12. a checkout path with a space keeps the default commands intact ----
fixture
SP="$W/sp ace"
mkdir -p "$SP/scripts/handover" "$SP/scripts/lib"
cp -R "$HERE" "$SP/scripts/handover/chief-kit"
cp -R "$HERE/../../lib/." "$SP/scripts/lib/"
printf '#!/usr/bin/env bash\necho "close $*" >> "$WM_CALLS"\n' > "$SP/scripts/handover/chief-kit/close-wrapped-worker.sh"
printf 'import { appendFileSync } from "node:fs"\nappendFileSync(process.env.WM_CALLS, "board " + process.argv.slice(2).join(" ") + "\\n")\n' > "$SP/scripts/handover/chief-kit/board.mjs"
rc=0; out="$(env -u WM_CLOSE -u WM_BOARD -u WM_JIRA bash "$SP/scripts/handover/chief-kit/wrap-merged.sh" --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER" 2>&1)" || rc=$?
calls="$(cat "$WM_CALLS")"
check "12: space-path default commands rc 0" "$rc" 0
contains "12: default close ran" "$calls" "close --fleet $MANIFEST $WORKER"
contains "12: default board ran" "$calls" "board --doc $CHIEF --changed"

# --- 13. board failure -> rc 7, the bullet is already written ---------------
fixture
WM_BOARD_RC=1 run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "13: rc 7" "$rc" 7
contains "13: names the step" "$out" "board"
contains "13: bullet was written first" "$(tail -n 1 "$CHIEF")" "MERGED #777"
contains "13: the board failure line the waiter reports, not retries" "$out" "wrap-merged: step board failed"

fixture
WM_BOARD_RC=3 run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "13b: a stalled board is not a wrap failure (rc 0)" "$rc" 0
contains "13b: the warning names the step and the timer" "$out" "WARN step board stalled"
lacks "13b: no step failure line" "$out" "wrap-merged: step board failed"
contains "13b: the bullet was written" "$(tail -n 1 "$CHIEF")" "MERGED #777"

# --- 14. append failure -> rc 6, the board still re-rendered ----------------
fixture
chmod 444 "$CHIEF"
run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
chmod 644 "$CHIEF"
check "14: rc 6" "$rc" 6
contains "14: names the step" "$out" "append-results"
contains "14: the board is still re-rendered" "$calls" "board --doc $CHIEF --changed"
contains "14: the log failure line the waiter reports, not retries" "$out" "wrap-merged: step log failed"

# --- 15-18. tracker refresh ------------------------------------
# On MERGED the wrap re-mirrors Jira, snapshots the versions and re-renders the
# roadmap tracker the chief doc names, prints tracker=CHANGED|UNCHANGED|failed:<why>
# and never fails the wrap. RED on main: no tracker step, so the page stays stale.
if command -v python3 >/dev/null 2>&1; then
    printf '#!/usr/bin/env bash\nexit 3\n' > "$W/bin/boom"; chmod +x "$W/bin/boom"
    TR="$W/tracker"; TPLAN="$TR/plan"; TMIR="$TR/mirror"
    mkdir -p "$TPLAN/stage1" "$TPLAN/stage3" "$TMIR"
    printf '%s\n' '{"main_sha_at_build":"abcdef123456"}' > "$TPLAN/stage3/meta.json"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' version load_bugs load_enhancements load_features load_misc load_audit load_total est_legs \
        v1.0.1 0.1 0 0 0 0 0.1 1 > "$TPLAN/stage3/versions.tsv"
    printf '%s\t%s\t%s\t%s\n' key version layer effort_mid HIMMEL-1 v1.0.1 bugs 1 > "$TPLAN/stage3/placement.tsv"
    printf '%s\t%s\t%s\n' key close_flag close_evidence > "$TPLAN/stage3/closures.tsv"
    printf '%s\t%s\n' key reason > "$TPLAN/stage3/unplaced.tsv"
    printf '%s\t%s\n' key theme HIMMEL-1 tooling > "$TPLAN/stage1/C01.tsv"
    printf '%s\n' '---' 'key: "HIMMEL-1"' 'updated: "2026-09-30T11:30:00.000+0000"' 'statusCategory: "Done"' 'fixVersions: ["v1.0.1"]' 'type: "Bug"' '---' '# HIMMEL-1: a planned bug' > "$TMIR/HIMMEL-1.md"
    export TICK_TRACKER_MIRROR_DIR="$TMIR" TRACKER_HANDOVERS_DIR="$TR/luna/handovers/tester/himmel"
    tracker_fixture() {  # tracker_fixture [tracker: value]
        fixture
        printf '# chief\n\n## Live state\n\n%s\ntracker-plan: %s\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE chief\n' \
            "${1:+tracker: $1}" "$TPLAN" > "$CHIEF"
    }
    fp_now() { python3 "$HERE/tracker.py" --emit-fp --plan-dir "$TPLAN" --out "$W/roadmap-tracker.html" --luna-map "$W/roadmap-luna-map.json" --mirror-dir "$TMIR"; }
    rm -f "$W/roadmap-tracker.html" "$W/roadmap-tracker.html.fp"

    tracker_fixture 'https://claude.ai/artifact/x'
    run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    check "15: rc 0" "$rc" 0
    contains "15: a stale tracker is re-rendered, tracker=CHANGED" "$out" "tracker=CHANGED"
    check "15: the page's fp now matches what tick derives (tick reads tracker=ok)" "$(fp_now)" "$(cat "$W/roadmap-tracker.html.fp" 2>/dev/null)"
    contains "15: the mirror was refreshed into the mirror dir" "$calls" "jira mirror --root $TMIR"
    contains "15: the versions snapshot was taken" "$calls" "jira versions"
    check "15: versions snapshot written next to the mirror" "v1.0.1	false	2026-12-01" "$(cat "$TMIR.versions.tsv" 2>/dev/null)"

    tracker_fixture 'https://claude.ai/artifact/x'
    run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    contains "16: a second wrap over an unchanged tracker is tracker=UNCHANGED" "$out" "tracker=UNCHANGED"

    tracker_fixture 'https://claude.ai/artifact/x'
    printf 'tracker-done: https://claude.ai/artifact/d\ntracker-future: https://claude.ai/artifact/f\n' >> "$CHIEF"
    rm -f "$W/roadmap-tracker-done.html" "$W/roadmap-tracker-future.html"
    run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    contains "16b: a split tracker with fresh focus fp but no Done and future pages is re-rendered" "$out" "tracker=CHANGED"
    check "16b: the Done page is written beside the focus page" "yes" "$([ -f "$W/roadmap-tracker-done.html" ] && echo yes || echo no)"
    check "16b: the future page is written beside the focus page" "yes" "$([ -f "$W/roadmap-tracker-future.html" ] && echo yes || echo no)"
    run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    contains "16b: with all three pages current the next wrap is tracker=UNCHANGED" "$out" "tracker=UNCHANGED"

    tracker_fixture 'https://claude.ai/artifact/x'
    WM_TRACKER_PY="$W/bin/boom" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    check "17: a failing render never fails the wrap (rc 0)" "$rc" 0
    contains "17: and says why" "$out" "tracker=failed:"
    contains "17: the bullet and board still ran" "$calls" "board --doc"

    printf '#!/usr/bin/env bash\nexec sleep 30\n' > "$W/bin/sleeper"; chmod +x "$W/bin/sleeper"
    tracker_fixture 'https://claude.ai/artifact/x'
    WM_TRACKER_PY="$W/bin/sleeper" WM_TRACKER_TIMEOUT=1 run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    check "17b: a hung render never fails the wrap (rc 0)" "$rc" 0
    contains "17b: the render is cut at the timeout" "$out" "tracker=failed:render-rc124"
    contains "17b: the board still ran" "$calls" "board --doc"

    printf '#!/usr/bin/env bash\necho "jira $*" >> "$WM_CALLS"\nexec sleep 30\n' > "$W/bin/jira-hang"; chmod +x "$W/bin/jira-hang"
    tracker_fixture 'https://claude.ai/artifact/x'
    WM_JIRA="$W/bin/jira-hang" WM_TRACKER_TIMEOUT=1 run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    check "17d: a hung mirror never fails the wrap (rc 0)" "$rc" 0
    contains "17d: the mirror is cut at the timeout" "$out" "tracker=failed:mirror-rc124"
    contains "17d: the board still ran" "$calls" "board --doc"

    tracker_fixture 'https://claude.ai/artifact/x'
    WM_MIRROR_RC=1 run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    check "17c: a failing mirror never fails the wrap (rc 0)" "$rc" 0
    contains "17c: and says why" "$out" "tracker=failed:mirror-rc1"
    contains "17c: the board still ran" "$calls" "board --doc"

    tracker_fixture
    run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    contains "18: a chief with no tracker: line prints tracker=skip" "$out" "tracker=skip"
    # 19-23. remaining-only board: the wrap re-renders the open tickets of the chief doc's version from the fresh mirror.
    printf '%s\n' '---' 'key: "HIMMEL-2"' 'updated: "2026-09-30T11:30:00.000+0000"' 'statusCategory: "To Do"' 'status: "To Do"' 'fixVersions: ["v1.1.3"]' 'type: "Bug"' '---' '# HIMMEL-2: an open ticket' > "$TMIR/HIMMEL-2.md"
    printf '%s\n' '---' 'key: "HIMMEL-3"' 'updated: "2026-09-30T11:30:00.000+0000"' 'statusCategory: "Done"' 'status: "Done"' 'fixVersions: ["v1.1.3"]' 'type: "Bug"' '---' '# HIMMEL-3: a finished ticket' > "$TMIR/HIMMEL-3.md"
    printf '%s\n' '---' 'key: "HIMMEL-40"' 'updated: "2026-09-30T11:30:00.000+0000"' 'statusCategory: "To Do"' 'status: "To Do"' 'fixVersions: ["v1.1.3"]' 'type: "Bug"' '---' '# HIMMEL-40: a grouped ticket' > "$TMIR/HIMMEL-40.md"
    mkdir -p "$W/specs/plans"
    printf '%s\n' '`priority:` line for the console:' '' '40 | 2 | rest of v1.1.3' > "$W/specs/plans/v1.1.3-approved-plan.md"
    printf '%s\n' '`priority:` line for the console:' '' '3 | 40 | x' > "$W/specs/plans/v1.1.4-approved-plan.md"
    printf '%s\n' '`priority:` line for the console:' '' '41 | 2 | rest of v1.1.3' > "$W/specs/plans/v1.1.3-approved-plan-2026-10-01.md"
    remaining_fixture() {  # remaining_fixture [tracker: value]
        tracker_fixture "$@"
        printf 'remaining-board: v1.1.3\n' >> "$CHIEF"
    }
    rm -f "$W/roadmap-remaining-v1.1.3.md"
    remaining_fixture 'https://claude.ai/artifact/x'
    run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    contains "19: a wrap renders the remaining board, remaining=CHANGED" "$out" "remaining=CHANGED"
    contains "19: the plan is the one named for the version, not the newest of another" "$(cat "$W/roadmap-remaining-v1.1.3.md" 2>/dev/null)" "## rest of version (2)"
    contains "19: the dated plan wins over the undated one" "$(cat "$W/roadmap-remaining-v1.1.3.md" 2>/dev/null)" $'## rest of version (2)\n- HIMMEL-2 [To Do] an open ticket\n- HIMMEL-40 '
    contains "19: the board lists the open ticket" "$(cat "$W/roadmap-remaining-v1.1.3.md" 2>/dev/null)" "HIMMEL-2 [To Do] an open ticket"
    lacks "19: the board has no Done ticket" "$(cat "$W/roadmap-remaining-v1.1.3.md" 2>/dev/null)" "HIMMEL-3"

    remaining_fixture 'https://claude.ai/artifact/x'
    run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    contains "20: a second wrap over unchanged tickets is remaining=UNCHANGED" "$out" "remaining=UNCHANGED"

    printf '%s\n' '---' 'key: "HIMMEL-2"' 'updated: "2026-09-30T12:30:00.000+0000"' 'statusCategory: "Done"' 'status: "Done"' 'fixVersions: ["v1.1.3"]' 'type: "Bug"' '---' '# HIMMEL-2: an open ticket' > "$TMIR/HIMMEL-2.md"
    remaining_fixture 'https://claude.ai/artifact/x'
    run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    contains "21: a ticket that went Done drops off the board, remaining=CHANGED" "$out" "remaining=CHANGED"
    lacks "21: the finished ticket is gone from the file" "$(cat "$W/roadmap-remaining-v1.1.3.md" 2>/dev/null)" "HIMMEL-2"

    remaining_fixture
    run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    contains "22: no tracker: line means no fresh mirror, remaining=skip:no-fresh-mirror" "$out" "remaining=skip:no-fresh-mirror"

    tracker_fixture 'https://claude.ai/artifact/x'
    run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    contains "23: no remaining-board: line prints remaining=skip" "$out" "remaining=skip"
    check "23: and the wrap still succeeds (rc 0)" "$rc" 0

    # 23b. one writer per page: with focus-version: the FOCUS page is focus-refresh's alone
    printf '#!/usr/bin/env bash\necho "focus $*" >> "$WM_CALLS"\necho focus=ok\n' > "$W/bin/focus-ok"; chmod +x "$W/bin/focus-ok"
    tracker_fixture 'https://claude.ai/artifact/x'
    printf 'focus-version: v1.1.3\n' >> "$CHIEF"
    printf '<title>v1.1.3 Tracker</title>\n' > "$W/roadmap-tracker.html"
    WM_FOCUS="$W/bin/focus-ok" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    contains "23b: a focus-version chief never renders the all-versions page" "$out" "tracker=skip:focus"
    check "23b: the FOCUS page is left as focus-refresh wrote it" "<title>v1.1.3 Tracker</title>" "$(cat "$W/roadmap-tracker.html")"
    contains "23b: the mirror is still refreshed" "$calls" "jira mirror --root $TMIR"
    contains "23b: and handed to the focus refresh" "$calls" "focus --doc $CHIEF --mirror-fresh $TMIR"
    unset TICK_TRACKER_MIRROR_DIR TRACKER_HANDOVERS_DIR

    # 23c. the mirror dir and the Jira project key follow JIRA_PROJECT_KEY, HIMMEL only as the default
    wm_pk() { # <key or empty> - one wrap on a focus-owned chief, HOME under the sandbox
        tracker_fixture 'https://claude.ai/artifact/x'
        printf 'focus-version: v1.1.3\n' >> "$CHIEF"
        rm -f "$WM_CALLS.pk"
        HOME="$W/pkhome" JIRA_PROJECT_KEY="$1" WM_FOCUS="$W/bin/focus-ok" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    }
    wm_pk ACME
    contains "23c: an adopted project mirrors into its own dir" "$calls" "jira mirror --root $W/pkhome/.himmel/state/jira-mirror/ACME"
    contains "23c: and reads the mirror under its own project key" "$(cat "$WM_CALLS.pk")" "pk=ACME mirror"
    contains "23c: and the versions under its own project key" "$(cat "$WM_CALLS.pk")" "pk=ACME versions"
    wm_pk ""
    contains "23c: an unset project key keeps the HIMMEL mirror dir" "$calls" "jira mirror --root $W/pkhome/.himmel/state/jira-mirror/HIMMEL"
    contains "23c: and the HIMMEL project key" "$(cat "$WM_CALLS.pk")" "pk=HIMMEL mirror"

    SHR="$W/mirshrink"; mkdir -p "$SHR"
    cp "$SENT" "$SHR.versions.tsv"
    tracker_fixture 'https://claude.ai/artifact/x'
    TICK_TRACKER_MIRROR_DIR="$SHR" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    check "23d: rc 0, the wrap never fails" "$rc" 0
    contains "23d: a 1-row snapshot over a 4-row file is refused" "$out" "tracker=failed:versions-shrunk"
    check "23d: and the 4-row file is left byte-unchanged" "$SENT_BEFORE" "$(cksum < "$SHR.versions.tsv")"
    check "23d: and no temp file is left behind" "no" "$(compgen -G "$SHR.versions.tsv.tmp.*" >/dev/null && echo yes || echo no)"
    printf 'v1.0.1\ttrue\t2026-10-01\n' > "$SHR.versions.tsv"
    tracker_fixture 'https://claude.ai/artifact/x'
    TICK_TRACKER_MIRROR_DIR="$SHR" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    lacks "23d: control, an equal-size snapshot is not refused" "$out" "versions-shrunk"
    check "23d: control, and it replaces the file" "v1.0.1	false	2026-12-01" "$(cat "$SHR.versions.tsv")"
    printf 'v9.9.9\ttrue\t2026-01-01\n' > "$SHR.versions.tsv"
    mkfifo "$W/held.fifo" "$W/rel.fifo"
    bash -c 'exec 9>"$1"; flock 9; echo held > "$2"; read -r _ < "$3"' _ "$SHR.versions.lock" "$W/held.fifo" "$W/rel.fifo" &
    holder=$!
    read -r _ < "$W/held.fifo"
    tracker_fixture 'https://claude.ai/artifact/x'
    TICK_TRACKER_MIRROR_DIR="$SHR" WM_TRACKER_TIMEOUT=1 run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    echo go > "$W/rel.fifo"; wait "$holder"
    contains "23d: a snapshot that cannot take the versions lock gives up, tracker=failed:versions-lock" "$out" "tracker=failed:versions-lock"
    check "23d: and the file it waited on is left untouched" "v9.9.9	true	2026-01-01" "$(cat "$SHR.versions.tsv")"
    chmod 000 "$SHR.versions.tsv"
    if [ -r "$SHR.versions.tsv" ]; then
        chmod 644 "$SHR.versions.tsv"
        echo "skip - 23d: unreadable-file rows: this user reads through chmod 000"
    else
        tracker_fixture 'https://claude.ai/artifact/x'
        TICK_TRACKER_MIRROR_DIR="$SHR" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
        chmod 644 "$SHR.versions.tsv"
        contains "23d: a versions file that cannot be read is never replaced blind, tracker=failed:versions-read" "$out" "tracker=failed:versions-read"
        check "23d: and it keeps its content" "v9.9.9	true	2026-01-01" "$(cat "$SHR.versions.tsv")"
    fi
else
    echo "skip - 15-18 tracker rows: no python3"
fi

# --- 24-26. focus refresh ---------------------------------------------------
# The chief doc's focus-version: line opts in; the refresh never fails the wrap.
printf '#!/usr/bin/env bash\necho "focus $*" >> "$WM_CALLS"\n[ -z "${WM_FOCUS_OUT:-}" ] || echo "$WM_FOCUS_OUT"\nexit "${WM_FOCUS_RC:-0}"\n' > "$W/bin/focus"; chmod +x "$W/bin/focus"
export WM_FOCUS="$W/bin/focus"
fixture
run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
contains "24: no focus-version: line prints focus=skip" "$out" "focus=skip"
lacks "24: and runs nothing" "$calls" "focus --doc"
fixture
printf 'focus-version: v1.1.3\n' >> "$CHIEF"
WM_FOCUS_OUT="focus=ok" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
contains "25: the happy path prints focus=ok" "$out" "focus=ok"
contains "25: the refresh is asked with the chief doc" "$calls" "focus --doc $CHIEF"
check "25: rc 0" "$rc" 0
fixture
printf 'focus-version: v1.1.3\n' >> "$CHIEF"
printf 'UNOWNED HIMMEL-1 x | writer=- | fix=y\nsdrift=1:0a1b2c3d\n' > "$W/focus-drift.txt"
WM_FOCUS_OUT="focus=ok" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
contains "25b: a good refresh prints its drift rows" "$out" "drift: UNOWNED HIMMEL-1 x | writer=- | fix=y"
contains "25b: and its drift line" "$out" "drift: sdrift=1:0a1b2c3d"
WM_FOCUS_OUT="focus=FAILED:drift:budget" WM_FOCUS_RC=1 run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
contains "25b: a failed drift stage is printed with its reason" "$out" "focus=FAILED:drift:budget"
lacks "25b: and no stale drift list" "$out" "drift: UNOWNED"
rm -f "$W/focus-drift.txt"
fixture
printf 'focus-version: v1.1.3\n' >> "$CHIEF"
WM_FOCUS_OUT="focus=FAILED:render" WM_FOCUS_RC=1 run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "26: a failed focus refresh still exits the wrap 0" "$rc" 0
contains "26: and the line names the stage" "$out" "focus=FAILED:render"
contains "26: the board still ran" "$calls" "board --doc"
printf '#!/usr/bin/env bash\nexec sleep 30\n' > "$W/bin/focus-hang"; chmod +x "$W/bin/focus-hang"
fixture
printf 'focus-version: v1.1.3\n' >> "$CHIEF"
WM_FOCUS="$W/bin/focus-hang" WM_FOCUS_TIMEOUT=1 run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "26b: a hung focus refresh never fails the wrap" "$rc" 0
contains "26b: it is cut at the timeout" "$out" "focus=FAILED:timeout"
cat > "$W/bin/focus-tmo" <<'EOS'
#!/usr/bin/env bash
tr '\0' ' ' < "/proc/$PPID/cmdline" | awk '{print $4}' > "$WM_TMO_OUT"
echo focus=ok
EOS
chmod +x "$W/bin/focus-tmo"
focus_default="$(sed -n 's/^BUDGET="${FOCUS_REFRESH_BUDGET:-\([0-9][0-9]*\)}"$/\1/p' "$HERE/focus-refresh.sh")"
fixture
printf 'focus-version: v1.1.3\n' >> "$CHIEF"
WM_TMO_OUT="$W/tmo-default" WM_FOCUS="$W/bin/focus-tmo" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "26b2: the outer timeout default is the refresh's own budget plus 30 s" "$(cat "$W/tmo-default")" "$((focus_default + 30))"
fixture
printf 'focus-version: v1.1.3\n' >> "$CHIEF"
FOCUS_REFRESH_BUDGET=100 WM_TMO_OUT="$W/tmo-budget" WM_FOCUS="$W/bin/focus-tmo" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "26b2: a set FOCUS_REFRESH_BUDGET moves the outer timeout with it" "$(cat "$W/tmo-budget")" 130
fixture
printf 'focus-version: v1.1.3\n' >> "$CHIEF"
FOCUS_REFRESH_BUDGET=100 WM_FOCUS_TIMEOUT=77 WM_TMO_OUT="$W/tmo-over" WM_FOCUS="$W/bin/focus-tmo" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "26b2: WM_FOCUS_TIMEOUT still overrides" "$(cat "$W/tmo-over")" 77
fixture
printf 'focus-version: v1.1.3\n' >> "$CHIEF"
FOCUS_REFRESH_BUDGET=abc WM_TMO_OUT="$W/tmo-abc" WM_FOCUS="$W/bin/focus-tmo" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "26b3: a non-numeric FOCUS_REFRESH_BUDGET never fails the wrap" "$rc" 0
check "26b3: and the outer timeout falls back to the default plus 30 s" "$(cat "$W/tmo-abc")" "$((focus_default + 30))"
# 26c. focus-version: auto, or no line beside a release: line, hands the page to focus-refresh
for opt in 'focus-version: auto' ''; do
    fixture
    printf 'tracker: https://example.invalid/t\nrelease: R1\n' >> "$CHIEF"
    [ -z "$opt" ] || printf '%s\n' "$opt" >> "$CHIEF"
    TICK_TRACKER_MIRROR_DIR="$W/mir26c" WM_FOCUS_OUT="focus=ok" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
    contains "26c: [$opt] focus refresh runs" "$calls" "focus --doc $CHIEF"
    contains "26c: [$opt] prints focus=ok" "$out" "focus=ok"
    contains "26c: [$opt] the all-versions page is not rendered" "$out" "tracker=skip:focus"
done
fixture
printf 'tracker: https://example.invalid/t\nrelease: R1\nfocus-version: none\n' >> "$CHIEF"
TICK_TRACKER_MIRROR_DIR="$W/mir26c" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
contains "26c: none beside a release: line still prints focus=skip" "$out" "focus=skip"
lacks "26c: and runs nothing" "$calls" "focus --doc"
unset WM_FOCUS

TTLOG="$W/tt.log"
ttn() { grep -c -E -- "$1" "$TTLOG"; }
ttwm() {
    local root="$1"; shift
    fixture; : > "$TTLOG"
    rc=0; out="$(env -u WM_GH "$@" GH_READ_ENV_ROOT="$root" PATH="$W/tt:$PATH" GH_STUB_DELEGATE="$W/bin/gh" GH_STUB_READ_TOKEN="$TTREAD" GHLOG="$TTLOG" bash "$SCRIPT" --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER" 2>&1)" || rc=$?
}
ttwm "$W/ttroot" GH_STUB_MAINFAIL=rate
check "27 main spent: rc 0" "$rc" 0
contains "27 main spent: the PR reads as merged" "$out" "wrap-merged: merged pr=777 sha=abcdef01"
check "27 main spent: the merge-state read logs tok=read" "$(ttn '^tok=read argv=pr view 777 --json state,mergeCommit$')" 1
check "27 main spent: no read logs tok=main" "$(ttn '^tok=main ')" 0
ttwm "$W/ttroot" GH_STUB_READFAIL=auth
check "27 read token refused, main healthy: rc 0" "$rc" 0
lacks "27 read token refused: the pr-state message carries no gh-read: line" "$out" "gh-read:"
check "27 read token refused: the read tried the read token first" "$(ttn '^tok=read argv=pr view 777 --json state,mergeCommit$')" 1
check "27 read token refused: and fell back to main" "$(ttn '^tok=main argv=pr view 777 --json state,mergeCommit$')" 1
ttwm "$W/emptyroot"
check "27 control, no read token: rc 0" "$rc" 0
check "27 control: the merge-state read logs tok=main" "$(ttn '^tok=main argv=pr view 777 --json state,mergeCommit$')" 1
check "27 control: no call logs tok=read" "$(ttn '^tok=read ')" 0
WTR="$W/wtrepo"; WTBIN="$W/wtbin"; mkdir -p "$WTBIN" "$W/wt-handover"
git init -q --initial-branch=main "$WTR" 2>/dev/null || { git init -q "$WTR"; git -C "$WTR" symbolic-ref HEAD refs/heads/main; }
git -C "$WTR" config user.email t@test.com; git -C "$WTR" config user.name t; git -C "$WTR" config maintenance.auto false
printf 'base\n' > "$WTR/README"; git -C "$WTR" add README; git -C "$WTR" commit -q -m base
git init -q --bare "$W/wtorigin.git"; git -C "$WTR" remote add origin "$W/wtorigin.git"
cat > "$WTBIN/gh" <<'EOF'
#!/usr/bin/env bash
args="$*"
case "$args" in *"auth status"*) exit 0 ;; *"repo view"*) echo "owner/repo"; exit 0 ;; esac
case "$args" in
    *"api --paginate repos/owner/repo/pulls"*)
        git for-each-ref --format='%(refname:short) %(objectname)' refs/heads/feat | while IFS=' ' read -r b s; do printf 'owner/repo\t%s\tmerged\t%s\n' "$b" "$s"; done
        git for-each-ref --format='%(refname:short) %(objectname)' refs/heads/open | while IFS=' ' read -r b s; do printf 'owner/repo\t%s\topen\t%s\n' "$b" "$s"; done
        exit 0 ;;
esac
exit 0
EOF
chmod +x "$WTBIN/gh"
wt_add() { git -C "$WTR" worktree add -q "$WTR/.claude/worktrees/$1" -b "$2" >/dev/null 2>&1; }
wt_fixture() {
    fixture
    [ -z "$1" ] || { printf -- '---\nresume_cwd: %s\n---\n' "$1" | cat - "$WORKER" > "$WORKER.new" && mv "$WORKER.new" "$WORKER"; }
}
run_wt() { HANDOVER_DIR="$W/wt-handover" HANDOVER_REGISTRY="$W/wt-registry.json" FORGE=github PATH="$WTBIN:$PATH" WM_WORKTREE="$HERE/../../worktree.sh" run "$@"; }
WT_A="$WTR/.claude/worktrees/feat+a"; WT_B="$WTR/.claude/worktrees/feat+b"
WT_DIRTY="$WTR/.claude/worktrees/feat+dirty"; WT_OPEN="$WTR/.claude/worktrees/open+wip"
wt_add feat+a feat/a; wt_add feat+b feat/b; wt_add feat+dirty feat/dirty; wt_add open+wip open/wip
printf 'changed\n' >> "$WT_DIRTY/README"
is_dir() { [ -d "$1" ] && echo yes || echo no; }

wt_fixture "$WT_A"
run_wt --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "29: merged + closed worker: rc 0" "$rc" 0
check "29: its worktree is removed" "$(is_dir "$WT_A")" no
contains "29: the run says it was pruned" "$out" "worktree=pruned"
check "29: another worker's merged worktree survives" "$(is_dir "$WT_B")" yes
check "29: the primary checkout survives" "$(is_dir "$WTR/.git")" yes
check "29: the bullet is still logged" "$(tail -n 1 "$CHIEF" | grep -c 'MERGED #777')" 1
run_wt --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "29: a re-run over the removed worktree is rc 0" "$rc" 0
contains "29: and says it is gone" "$out" "worktree=gone"

wt_fixture "$WT_DIRTY"
run_wt --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "29: dirty worktree: the wrap still succeeds (rc 0)" "$rc" 0
check "29: dirty worktree is kept" "$(is_dir "$WT_DIRTY")" yes
contains "29: one line names the worktree and the reason" "$out" "worktree=kept:"
contains "29: the reason is the uncommitted work" "$(printf '%s\n' "$out" | grep 'worktree=kept:')" "uncommitted"
contains "29: the line names the path" "$(printf '%s\n' "$out" | grep 'worktree=kept:')" "$WT_DIRTY"

wt_fixture "$WT_OPEN"
run_wt --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "29: unmerged worktree: the wrap still succeeds (rc 0)" "$rc" 0
check "29: unmerged worktree is kept" "$(is_dir "$WT_OPEN")" yes
contains "29: unmerged worktree is reported kept" "$out" "worktree=kept:"

wt_fixture "$WTR"
run_wt --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "29: resume_cwd naming the primary checkout: rc 0" "$rc" 0
check "29: the primary checkout is never pruned" "$(is_dir "$WTR/.git")" yes
contains "29: the primary is skipped by name" "$out" "worktree=skip:"

wt_fixture ""
run_wt --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
contains "29: a worker doc with no resume_cwd is skipped" "$out" "worktree=skip:no-resume_cwd"

wt_add feat+c feat/c
WT_C="$WTR/.claude/worktrees/feat+c"
wt_fixture "$WT_C"
WM_CLOSE_RC=4 run_wt --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "29: a refused close prunes nothing" "$(is_dir "$WT_C")" yes
wt_fixture "$WT_C"
WM_PR_STATE=OPEN run_wt --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "29: an unmerged PR prunes nothing" "$(is_dir "$WT_C")" yes

REALGIT="$(command -v git)"
RACE="$W/race"; mkdir -p "$RACE"
git init -q --bare "$RACE/o.git" 2>/dev/null; git -C "$RACE/o.git" symbolic-ref HEAD refs/heads/main
git clone -q "$RACE/o.git" "$RACE/s" 2>/dev/null
git -C "$RACE/s" config user.email t@test.com; git -C "$RACE/s" config user.name t; git -C "$RACE/s" config maintenance.auto false
git -C "$RACE/s" checkout -q -B main
printf 'a\n' > "$RACE/s/f"; git -C "$RACE/s" add f; git -C "$RACE/s" commit -q -m a; git -C "$RACE/s" push -q origin main 2>/dev/null
git clone -q "$RACE/o.git" "$RACE/p" 2>/dev/null; git clone -q "$RACE/o.git" "$RACE/p2" 2>/dev/null
RACE_START="$(git -C "$RACE/p" rev-parse HEAD 2>/dev/null)"
git -C "$RACE/p" config remote.origin.fetch '+refs/heads/feat:refs/remotes/origin/feat'
printf 'b\n' > "$RACE/s/f"; git -C "$RACE/s" commit -q -a -m b; git -C "$RACE/s" branch feat
git -C "$RACE/s" push -q origin main feat 2>/dev/null
RACE_TIP="$(git -C "$RACE/s" rev-parse main)"
mkdir -p "$RACE/shim"
for f in "$("$REALGIT" --exec-path)"/*; do ln -sf "$f" "$RACE/shim/${f##*/}"; done
rm -f "$RACE/shim/git"
cat > "$RACE/shim/git" <<EOF
#!/usr/bin/env bash
repo=.; sub="\${1:-}"
if [ "\$sub" = -C ]; then repo="\$2"; sub="\${3:-}"; fi
if [ "\$sub" = fetch ]; then
    "$REALGIT" "\$@"; rc=\$?
    gd="\$("$REALGIT" -C "\$repo" rev-parse --absolute-git-dir)"
    printf '%s\t\tbranch feat of other\n' "\$RACE_SIDE" >> "\$gd/FETCH_HEAD"
    exit \$rc
fi
exec "$REALGIT" "\$@"
EOF
chmod +x "$RACE/shim/git"
side_of() { "$REALGIT" -C "$1" -c user.name=t -c user.email=t@t commit-tree "$("$REALGIT" -C "$1" rev-parse 'HEAD^{tree}')" -p "$("$REALGIT" -C "$1" rev-parse HEAD)" -m side; }
SIDE_P="$(side_of "$RACE/p")"; SIDE_P2="$(side_of "$RACE/p2")"
check "30 fixture: the primary's side commit exists" "$(git -C "$RACE/p" cat-file -t "$SIDE_P" 2>/dev/null)" "commit"
check "30 fixture: the control checkout's side commit exists" "$(git -C "$RACE/p2" cat-file -t "$SIDE_P2" 2>/dev/null)" "commit"
pull_out="$(RACE_SIDE="$SIDE_P2" GIT_EXEC_PATH="$RACE/shim" "$REALGIT" -C "$RACE/p2" pull --ff-only 2>&1)"; pull_rc=$?
check "30 control: the injected race makes a plain pull fail" "$pull_rc" 128
contains "30 control: with the multiple-branches error" "$pull_out" "multiple branches"
check "30 fixture: the primary's fetch mapping leaves main out" "$(git -C "$RACE/p" config remote.origin.fetch)" "+refs/heads/feat:refs/remotes/origin/feat"
check "30 fixture: the primary sits at its clone commit, behind origin" "$([ -n "$RACE_START" ] && [ "$(git -C "$RACE/p" rev-parse HEAD)" = "$RACE_START" ] && [ "$RACE_START" != "$RACE_TIP" ] && echo behind)" "behind"
fixture
RACE_SIDE="$SIDE_P" WM_GIT="$RACE/shim/git" WM_PRIMARY="$RACE/p" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "30: a wrap whose pull step overlaps another fetch: rc 0" "$rc" 0
check "30: the primary holds origin's tip" "$(git -C "$RACE/p" rev-parse HEAD)" "$RACE_TIP"
check "30: FETCH_HEAD holds the script's own record then the side record" "$(wc -l < "$RACE/p/.git/FETCH_HEAD" | tr -d ' ')" 2
check "30: the last FETCH_HEAD line is exactly the side record" "$(tail -n 1 "$RACE/p/.git/FETCH_HEAD")" "$(printf '%s\t\tbranch feat of other' "$SIDE_P")"
contains "30: the bullet is logged" "$(tail -n 1 "$CHIEF")" "MERGED #777"
git -C "$RACE/p2" -c user.name=t -c user.email=t@t commit -q --allow-empty -m local-only
printf 'c\n' > "$RACE/s/f"; git -C "$RACE/s" commit -q -a -m c; git -C "$RACE/s" push -q origin main 2>/dev/null
fixture
WM_GIT="$REALGIT" WM_PRIMARY="$RACE/p2" run --doc "$CHIEF" --fleet "$MANIFEST" "$WORKER"
check "30b: a diverged primary fails the step, rc 5" "$rc" 5
contains "30b: names the step" "$out" "step pull failed"

check "28: no case wrote the default mirror's versions file" "$SENT_BEFORE" "$(cksum < "$SENT" 2>/dev/null)"
[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails FAILED"; exit 1; }
