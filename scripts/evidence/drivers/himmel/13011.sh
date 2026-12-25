#!/usr/bin/env bash
# evidence: the hook table is generated from today's: only the listed entries get a new command, which carries today's command word for word, and that entry runs today's command once on any fault of the himmel runtime; before a command it refuses when the wrapper cannot answer.
# verify: feature
# mutate: scripts/himmel/go-phase.mjs::const wrapped = wanted.has(
# not-shown: the real runtime in a live session, because no hook table calls the wrapper yet (https://docs.anthropic.com/en/docs/claude-code/hooks), and macOS
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-13011.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""

run() {
    local suite=$1 prefix=$2 row rc
    shift 2
    [ -f "$suite" ] || { echo "EVIDENCE-CLAIM fails: suite-absent"; exit 1; }
    TMPDIR="$w" bash "$suite" >"$w/out" 2>&1
    rc=$?
    for row in "$@"; do
        if grep -qxF "$prefix$row" "$w/out"; then echo "   ok: $row"; else bad="$bad row"; echo "   MISSING: $row"; fi
    done
    echo "== $suite exit $rc"
    [ "$rc" = 0 ] || { bad="$bad $suite-rc$rc"; echo "   failed checks: $(grep -c '^FAIL ' "$w/out")"; }
}

echo "== the generated table, and nothing outside the list"
run scripts/himmel/test-go-phase.sh "ok   " \
    "without the wrappers the table is today's byte for byte" \
    "the listed entries are wrapped" \
    "the wirer reads the wrapped table as today's" \
    "each listed index holds today's entry, and nothing else changed" \
    "a change outside the list is named"

echo "== the chain before a shell command"
chain=(
    "the new command carries today's chain word for word, with its time limit"
    "the index holds every check of the chain, in today's order"
    "wrapper file missing: refused, with the file and the restoring command in one line"
    "wrapper killed by a signal: refused"
)
if [ "$(uname -s)" = Linux ]; then
    chain+=("no bash on the path: refused")
else
    echo "   left out: no bash on the path: refused (the suite runs it on Linux only)"
fi
if [ "$(id -u)" = 0 ]; then
    echo "   left out: wrapper not readable: refused (root reads any file)"
else
    chain+=("wrapper not readable: refused")
fi
run scripts/himmel/test-go-chain.sh "ok   " "${chain[@]}"

echo "== a fault runs today's command, a clean answer does not"
run scripts/himmel/test-phase-entry.sh "ok - " \
    "no program file: today's command ran once" \
    "fault killed: today's command ran once" \
    "fault hang: today's command ran once" \
    "fault half: today's command ran once" \
    "clean allow, no output: today's command did not run" \
    "fault one_check_short: today's command ran once" \
    "PreToolUse clean refusal: exit 2" \
    "time over: the log says so"

echo "== the program's on and off command"
run scripts/himmel/test-phase-program.sh ""

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
