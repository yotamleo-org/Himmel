#!/usr/bin/env bash
# expires: 2026-12-12
# needs: station
pin="$(sed -n 's/.*QMD_FORK_REF:-\([0-9a-f]\{40\}\)}.*/\1/p' scripts/lib/qmd-bin.sh | head -n 1)"
[ -n "$pin" ] || { echo "cannot read the fork pin from scripts/lib/qmd-bin.sh"; exit 2; }
fork="$HOME/.himmel/qmd-fork"
[ -d "$fork" ] || { echo "no qmd fork checkout at $fork"; exit 2; }
head_sha="$(git -C "$fork" rev-parse HEAD 2>/dev/null)" || { echo "cannot read the HEAD of $fork"; exit 2; }
if [ "$head_sha" != "$pin" ]; then
    echo "fork HEAD $head_sha is not the pin $pin: the station update has not installed it"
    exit 2
fi
command -v pgrep >/dev/null 2>&1 || { echo "no pgrep on this station"; exit 2; }
embed_pids() { pgrep -f 'qmd(\.ts)? embed( |$)' 2>/dev/null | sort; }
before="$(embed_pids)"
[ -n "$before" ] || { echo "fork HEAD is the pin $pin, but no qmd embed is running: nothing to query beside"; exit 2; }
out="$TMPDIR/qmd.out"
err="$TMPDIR/qmd.err"
QMD_TIMEOUT_SECS=40 bash scripts/lib/qmd-bounded.sh query "proof check" > "$out" 2> "$err"
rc=$?
after="$(embed_pids)"
if ! printf '%s\n' "$before" | grep -q -x -F -f <(printf '%s\n' "$after"); then
    echo "the embed that was running ended while the query ran (rc $rc): inconclusive"
    exit 2
fi
echo "fork HEAD is the pin $pin; a bounded query beside a running embed exited $rc"
if [ "$rc" -eq 0 ] && [ -s "$out" ] && ! grep -q -E 'CREATE |schema' "$err"; then
    echo "it returned results with no schema excerpt on stderr"
    exit 0
fi
echo "it did not return clean results; stderr began:"
head -c 400 "$err"
echo
exit 1
