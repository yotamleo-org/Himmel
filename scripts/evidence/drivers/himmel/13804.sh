#!/usr/bin/env bash
# evidence: a Codex lane stopped as Codex is being started, or as the clean-up begins, ends its Codex process and leaves no job open.
# verify: fix
# mutate: scripts/codex/dispatch-codex-exec.sh::[ -z "$STOP_RC" ] || exit "$STOP_RC"
# not-shown: a real Codex process (https://github.com/openai/codex is not run; a stub stands in), and the interrupt and hang-up signals, which the launcher's suite sends
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
w="$(mktemp -d "${TMPDIR:?}/ev-13804.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
wt="$w/.claude/worktrees/wt"
mkdir -p "$wt" || exit 2

printf '#!/usr/bin/env bash\nexit 0\n' >"$w/quiet"
cat >"$w/sleeps" <<'SH'
#!/usr/bin/env bash
echo $$ > "$EV/pid"
exec sleep 60
SH
cat >"$w/ends" <<'SH'
#!/usr/bin/env bash
echo $$ > "$EV/pid"
: > "$EV/arm"
SH
cat >"$w/early" <<'SH'
trap 'if [ "$BASH_COMMAND" = "CODEX_CHILD_PID=\$!" ] && [ ! -e "$EV/held" ]; then
    while [ ! -s "$EV/pid" ]; do sleep 0.05; done
    : > "$EV/held"
    while [ ! -e "$EV/sent" ]; do sleep 0.05; done
fi' DEBUG
SH
cat >"$w/late" <<'SH'
trap() {
    if [ -z "$1" ] && [ -e "$EV/arm" ] && [ ! -e "$EV/held" ]; then
        : > "$EV/held"
        while [ ! -e "$EV/sent" ]; do sleep 0.05; done
    fi
    builtin trap "$@"
}
SH
chmod +x "$w/quiet" "$w/sleeps" "$w/ends"

bad=0
exec 2>/dev/null
stop_at() {
    local moment="$1" codex="$2" pid rc i=0 state=ended open
    export EV="$w/$moment"
    mkdir -p "$EV/jobs" || exit 2
    setsid env BASH_ENV="$w/$moment" HOME="$EV" TMPDIR="$EV" CODEX_EXEC_TIMEOUT=20 CODEX_BIN="$codex" CODEX_HOOK_TRUST_CHECK="$w/quiet" CODEX_REAP_HELPER="$w/quiet" \
        CODEX_JOBS_DIR="$EV/jobs" HIMMEL_FLOW_RUNS_LEDGER="$EV/ledger" \
        bash scripts/codex/dispatch-codex-exec.sh --worktree "$wt" --model stub-model do-it >"$EV/out" 2>&1 </dev/null &
    pid=$!
    while [ ! -e "$EV/held" ] && kill -0 "$pid" 2>/dev/null && [ "$i" -lt 400 ]; do sleep 0.05; i=$((i + 1)); done
    if [ ! -e "$EV/held" ]; then
        echo "Setup failed: the launcher was never held at the $moment moment"
        kill -KILL -- "-$pid" 2>/dev/null
        exit 2
    fi
    kill -TERM "$pid"
    : >"$EV/sent"
    wait "$pid" 2>/dev/null
    rc=$?
    if kill -0 "$(cat "$EV/pid")" 2>/dev/null; then
        state=running
        kill -KILL "$(cat "$EV/pid")" 2>/dev/null
    fi
    open="$(find "$EV/jobs" -maxdepth 1 -name '*.json' | wc -l | tr -d ' ')"
    echo "Stopped at the $moment moment: exit $rc, Codex stub $state, jobs still open $open"
    [ "$rc" = 143 ] && [ "$state" = ended ] && [ "$open" = 0 ] || bad=$((bad + 1))
}
stop_at early "$w/sleeps"
stop_at late "$w/ends"
if [ "$bad" = 0 ]; then
    echo 'EVIDENCE-CLAIM holds'
else
    echo "EVIDENCE-CLAIM fails: $bad of 2 stopped lanes did not end cleanly"
    exit 1
fi
