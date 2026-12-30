#!/usr/bin/env bash
# evidence: a Codex lane that is stopped twice in a row ends its Codex process and closes its job entry.
# verify: fix
# mutate: scripts/codex/dispatch-codex-exec.sh::proc_tree_terminate "$CODEX_CHILD_PID" 1 >&2
set -uo pipefail
# not-shown: A real Codex process (https://github.com/openai/codex is not run; a stub that only sleeps stands in), and second stops at free-running gaps from 0 to 2 milliseconds, which the launcher's suite sends. Here the launcher is held at the place where the second stop does harm.

cd "${EVIDENCE_REPO:-.}" || exit 2
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
wt="$w/.claude/worktrees/wt"
mkdir -p "$wt" || exit 2

printf '#!/usr/bin/env bash\nexit 0\n' > "$w/quiet"
cat > "$w/codex" <<'SH'
#!/usr/bin/env bash
echo $$ > "$EV/pid"
exec sleep 60
SH
chmod +x "$w/quiet" "$w/codex"
cat > "$w/hold" <<'SH'
trap() {
    if [ -z "$1" ] && [ -e "$EV/arm" ] && [ ! -e "$EV/held" ]; then
        : > "$EV/held"
        while [ ! -e "$EV/sent" ]; do sleep 0.05; done
    fi
    builtin trap "$@"
}
SH
entries() { find "$1" -maxdepth 1 -name '*.json' 2>/dev/null | wc -l | tr -d ' '; }

bad=0
stop_twice() {
    local signal="$1" want="$2" pid stub rc i=0 state=ended
    export EV="$w/$signal"
    mkdir -p "$EV/jobs" || exit 2
    set -m
    env BASH_ENV="$w/hold" HOME="$EV" TMPDIR="$EV" CODEX_EXEC_TIMEOUT=60 CODEX_BIN="$w/codex" CODEX_HOOK_TRUST_CHECK="$w/quiet" CODEX_REAP_HELPER="$w/quiet" \
        CODEX_JOBS_DIR="$EV/jobs" HIMMEL_FLOW_RUNS_LEDGER="$EV/ledger" \
        bash scripts/codex/dispatch-codex-exec.sh --worktree "$wt" --model stub-model do-it > "$EV/out" 2>&1 < /dev/null &
    pid=$!
    set +m
    while { [ ! -s "$EV/pid" ] || [ "$(entries "$EV/jobs")" = 0 ]; } && [ "$i" -lt 400 ]; do sleep 0.05; i=$((i + 1)); done
    if [ "$i" -ge 400 ]; then
        echo "Setup failed: the launcher never started its Codex stub"
        kill -KILL -- "-$pid" 2>/dev/null
        exit 2
    fi
    stub=$(cat "$EV/pid")
    : > "$EV/arm"
    kill -"$signal" "$pid"
    i=0
    while [ ! -e "$EV/held" ] && kill -0 "$pid" 2>/dev/null && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
    if [ ! -e "$EV/held" ] || ! kill -"$signal" "$pid" 2>/dev/null; then
        echo "Setup failed: the second $signal did not reach the launcher during its clean-up"
        kill -KILL "$stub" 2>/dev/null
        kill -KILL -- "-$pid" 2>/dev/null
        exit 2
    fi
    : > "$EV/sent"
    wait "$pid" 2>/dev/null
    rc=$?
    if kill -0 "$stub" 2>/dev/null; then
        state=running
        kill -KILL "$stub" 2>/dev/null
    fi
    echo "Stop sent twice: $signal"
    echo "Exit code: $rc"
    echo "Codex stub: $state"
    echo "Jobs still live: $(entries "$EV/jobs")"
    echo "Jobs closed: $(entries "$EV/jobs/failed")"
    if [ "$rc" != "$want" ] || [ "$state" != ended ] || [ "$(entries "$EV/jobs")" != 0 ] || [ "$(entries "$EV/jobs/failed")" != 1 ]; then
        bad=$((bad + 1))
    fi
}
stop_twice TERM 143
stop_twice INT 130
stop_twice HUP 129
echo "Signals that lost the clean-up: $bad of 3"
if [ "$bad" = 0 ]; then
    echo 'EVIDENCE-CLAIM holds'
else
    echo 'EVIDENCE-CLAIM fails: a lane that was stopped twice did not end cleanly'
    exit 1
fi
