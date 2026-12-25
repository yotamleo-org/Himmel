#!/usr/bin/env bash
# evidence: test-go.sh's write rows (exit 0, GO path, pr=, head=, by=, contract=, mac=, at=) pass when no working GNU timeout is on PATH, because the suite sources scripts/lib/portable-timeout.sh and go.sh's ready-check step then gets the bash shim; on a PATH whose timeout and gtimeout both fail they fail without it.
# not-shown: a real stock macOS runner (the stub stands in for its missing GNU timeout), and the suite rows after the write block
# mutate: scripts/handover/chief-kit/test-go.sh::. "$(cd "$(dirname "$0")" && pwd)/../../lib/portable-timeout.sh"
set -u

[ -f scripts/handover/chief-kit/test-go.sh ] || { echo "setup: no test-go.sh"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
mkdir -p "$w/stub"
for n in timeout gtimeout; do
    printf '#!/bin/sh\necho "%s: stub, not GNU" >&2\nexit 127\n' "$n" > "$w/stub/$n"
    chmod +x "$w/stub/$n"
done
for n in timeout gtimeout; do
    [ "$(PATH="$w/stub:$PATH" command -v "$n")" = "$w/stub/$n" ] || { echo "setup: stub $n does not shadow PATH"; exit 2; }
done

if [ ! -e .git ]; then
    { git init -q . && git remote add origin https://github.com/o/r.git; } || { echo "setup: no git checkout"; exit 2; }
fi

. scripts/lib/himmel-tmp.sh || { echo "setup: no himmel-tmp.sh"; exit 2; }
himmel_tmp_root >/dev/null || export HIMMEL_TMP_ROOT="$PWD/.evidence-tmp"

out="$w/out"
PATH="$w/stub:$PATH" bash scripts/handover/chief-kit/test-go.sh > "$out" 2>&1 &
pid=$!
i=0
while [ "$i" -lt 90 ]; do
    grep -q 'write: at=' "$out" 2>/dev/null && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 1; i=$((i + 1))
done
pkill -P "$pid" 2>/dev/null
kill "$pid" 2>/dev/null
wait "$pid" 2>/dev/null

grep 'write:' "$out" | cut -d: -f1,2
nok="$(grep -c '^ok - write:' "$out")"
nfail="$(grep -c '^FAIL - write:' "$out")"
echo "write rows: ok=$nok FAIL=$nfail"
if [ "$nok" = 8 ] && [ "$nfail" = 0 ]; then
    echo "EVIDENCE-CLAIM holds"
else
    echo "EVIDENCE-CLAIM fails: write rows not all ok with a failing timeout on PATH"
    exit 1
fi
