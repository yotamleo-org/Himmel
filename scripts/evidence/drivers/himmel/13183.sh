#!/usr/bin/env bash
# evidence: a critic run that is stopped, and stopped again while it cleans up, removes its temp folder and every temp file.
# verify: fix
# mutate: scripts/cr/critic-first-pass.sh::trap 'cleanup; exit 143' TERM
set -uo pipefail
# not-shown: a live codex review, which a stub that only sleeps stands in for, and a stop sent by GNU timeout itself (https://ss64.com/bash/timeout.html), which the suite's T18 covers

cd "${EVIDENCE_REPO:-.}" || exit 2
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/run" || exit 2
export EV="$w/ev"
EV_RM="$(command -v rm)"
export EV_RM

printf '%s' '{"panel":[{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","effort":"high","mode":"hard"}]}' > "$w/reg.json"
printf '%s\n' 'diff --git a/foo.sh b/foo.sh' '--- a/foo.sh' '+++ b/foo.sh' '@@ -1,1 +1,2 @@' ' line' '+more' > "$w/diff"
cat > "$w/stub" <<'SH'
#!/usr/bin/env bash
cat > /dev/null
: > "$EV.started"
exec sleep 20
SH
cat > "$w/bin/rm" <<'SH'
#!/bin/sh
: > "$EV.rm"
sleep 0.5
exec "$EV_RM" "$@"
SH
chmod +x "$w/stub" "$w/bin/rm"
cat > "$w/env" <<'SH'
trap() {
    if [ -z "$1" ] && [ ! -e "$EV.cleanup" ]; then
        : > "$EV.cleanup"
        while [ ! -e "$EV.sent" ]; do sleep 0.05; done
    fi
    builtin trap "$@"
}
SH
await() { local i=0; while [ ! -e "$1" ] && [ ! -e "$2" ] && [ "$i" -lt 400 ]; do sleep 0.05; i=$((i + 1)); done; }

set -m
env BASH_ENV="$w/env" PATH="$w/bin:$PATH" TMPDIR="$w/run" CRITICS_JSON="$w/reg.json" CFP_SHIPPED_REGISTRY="$w/reg.json" \
    CFP_CODEX_DISPATCH="$w/stub" CR_LEDGER="$w/ledger.jsonl" HIMMEL_FLOW_RUNS_LEDGER="$w/flow.jsonl" \
    bash scripts/cr/critic-first-pass.sh --model gpt-6.2-sol --slug codex --provider openai-codex < "$w/diff" > /dev/null 2>&1 &
pid=$!
set +m
await "$EV.started" "$EV.started"
[ -e "$EV.started" ] || { echo 'the critic never started its reviewer'; kill -KILL -- "-$pid"; exit 2; }
echo 'the reviewer is running; TERM to the critic and its group'
kill -TERM -- "-$pid"
await "$EV.cleanup" "$EV.rm"
echo 'the cleanup has begun; TERM again'
kill -TERM -- "-$pid" 2>/dev/null
: > "$EV.sent"
await "$EV.rm" "$EV.rm"
echo 'the cleanup is removing files; TERM again'
kill -TERM -- "-$pid" 2>/dev/null
wait "$pid" 2>/dev/null
rc=$?
left=$(cd "$w/run" && find . -mindepth 1 | sed -E 's/\.[A-Za-z0-9]{6}(\/|$)/.XXXXXX\1/; s/cfp-codex\.[0-9]+/cfp-codex.PID/' | sort)
echo "critic exit code: $rc"
echo "left behind: ${left:-nothing}"
if [ "$rc" = 143 ] && [ -z "$left" ]; then
    echo 'EVIDENCE-CLAIM holds'
else
    echo 'EVIDENCE-CLAIM fails: a stopped critic run left temp files behind'
    exit 1
fi
