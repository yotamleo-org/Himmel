#!/usr/bin/env bash
# evidence: Before runs on a base that has no opened-trace.py, so it fails because the tracer is absent, not because of a rename bug; After lists the file a driver opened in a traced tree and refuses the trace when the driver renames a directory holding tree files and rebuilds a subdirectory in it.
# not-shown: record.sh --mode verify, --probe and --print-header: they need git and a nested bwrap, which the evidence sandbox cannot give, so they are proven by test-record.sh
# not-shown: the mutant side, the recorder's trace-unavailable refusal word, and macOS
set -u

TR="scripts/evidence/opened-trace.py"
if [ ! -f "$TR" ]; then
    echo "1. $TR"
    echo "   absent on this side: the tracer is new in this change"
    echo "EVIDENCE-CLAIM fails: $TR is absent, so there is nothing to trace with"
    exit 1
fi

w="$(mktemp -d "${TMPDIR:?}/ev-trace.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

run_trace() {
    local d="$w/$1" n=0 tp
    mkdir -p "$d/tree" || return 1
    ( cd "$d/tree" && eval "$2" ) || return 1
    python3 -I "$TR" "$d/tree" "$d/out" "$$" > "$d/ready" 2> "$d/err" &
    tp=$!
    until grep -qx READY "$d/ready" 2>/dev/null || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
    ( cd "$d/tree" && eval "$3" ) > /dev/null 2>&1
    kill -TERM "$tp" 2> /dev/null
    wait "$tp"
    echo $? > "$d/rc"
}

bad=""

echo "1. a driver opens one tree file"
run_trace open 'mkdir a; echo x > a/f' 'cat a/f'
echo "   tracer exit $(cat "$w/open/rc" 2> /dev/null), list: $(tr '\n' ' ' < "$w/open/out" 2> /dev/null)"
if [ "$(cat "$w/open/rc" 2> /dev/null)" = 0 ] && [ "$(cat "$w/open/out" 2> /dev/null)" = "a/f" ]; then
    echo "   listed a/f as opened"
else
    bad="$bad open-not-listed"
fi

echo "2. a driver renames a directory holding tree files, rebuilds a subdirectory in it and opens a file there"
run_trace rebuilt 'mkdir -p a/c; echo x > a/c/f' 'mv a b; rm -r b/c; mkdir b/c; echo y > b/c/f; cat b/c/f'
echo "   tracer exit $(cat "$w/rebuilt/rc" 2> /dev/null), list written: $([ -e "$w/rebuilt/out" ] && echo yes || echo no)"
echo "   tracer said: $(cat "$w/rebuilt/err" 2> /dev/null)"
if [ "$(cat "$w/rebuilt/rc" 2> /dev/null)" != 0 ] && [ ! -e "$w/rebuilt/out" ] && grep -q 'was moved' "$w/rebuilt/err" 2> /dev/null; then
    echo "   refused the trace and wrote no list, instead of listing a partial one"
else
    bad="$bad rename-not-refused"
fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
