#!/usr/bin/env bash
# evidence: a sandbox launch whose setup never finishes, also on a masked path that came back as a FIFO, is ended and says why.
# not-shown: the real bwrap blocking on a churning FIFO, stood in for by a stub; that this is why loaded runs hung is inferred.
# verify: fix
# mutate: scripts/lib/sandbox-run.sh::kill -KILL "${tree[@]}"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
d="$(mktemp -d "${TMPDIR:?}/ev9512.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/stage/scripts/lib" "$d/stuck" "$d/peer" "$d/stage/race" || fail "no stage"
cp scripts/lib/sandbox-run.sh "$d/stage/scripts/lib/" || fail "no runner"
runner="$d/stage/scripts/lib/sandbox-run.sh"

printf '#!/bin/bash\nsleep 60\n' > "$d/stuck/bwrap"
cat > "$d/peer/bwrap" <<'STUB'
#!/bin/bash
while [ "$#" -gt 2 ]; do
    if [ "$1" = --ro-bind ] && [ "$2" = /dev/null ] && [[ "$3" == */race/swapped ]]; then
        rm -f "$3" && mkfifo "$3" || exit 3
        : > "$3"
        echo LAUNCHED
        exit 0
    fi
    shift
done
exit 3
STUB
chmod +x "$d/stuck/bwrap" "$d/peer/bwrap"

out=$(PATH="$d/stuck:$PATH" SANDBOX_RUN_SETUP_SECS=2 timeout -k 5 20 bash "$runner" -- true 2>&1); rc=$?
echo "   setup that never finishes: rc=$rc ${out##*/}"
[ "$rc" = 125 ] && [ "$out" = 'sandbox-run: the sandbox was not set up within 2s; refusing execution' ] || fail "a stuck setup is not ended with its reason"

mkfifo "$d/stage/race/swapped"
out=$(PATH="$d/peer:$PATH" SANDBOX_RUN_SETUP_SECS=2 timeout -k 5 20 bash "$runner" -- true 2>&1); rc=$?
echo "   masked path that came back as a FIFO: rc=$rc ${out##*/}"
[ "$rc" = 125 ] && [ "$out" = 'sandbox-run: the sandbox was not set up within 2s; refusing execution' ] || fail "a reappeared FIFO hangs the launch"
echo "EVIDENCE-CLAIM holds"
