#!/usr/bin/env bash
# evidence: silent-worker-act.sh reads a worker doc's write time on a BSD stat (no -c), so a just-written doc reports "fresh" instead of falling through to nudge or relaunch the worker; with only GNU stat -c it cannot read the time and acts on a live worker.
# not-shown: a real stock macOS runner (a PATH stat shim that rejects -c and answers -f %m stands in for BSD stat), and the nudge and relaunch branches
# mutate: scripts/handover/chief-kit/silent-worker-act.sh::mtime="$(stat -c %Y "$wdoc" 2>/dev/null || stat -f %m "$wdoc" 2>/dev/null)" || mtime=-  # gnu-ok: Linux-only kit; swallow-ok: no write time keys the worker on the label alone
set -u

[ -f scripts/handover/chief-kit/silent-worker-act.sh ] || { echo "setup: no silent-worker-act.sh"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
real_stat="$(command -v stat)" || { echo "setup: no stat"; exit 2; }
mkdir -p "$w/stub" "$w/bucket"
cat > "$w/stub/stat" <<STUB
#!/bin/sh
case "\$1" in
    -c) echo "stat: illegal option -- c" >&2; exit 1 ;;
    -f) [ "\$2" = %m ] || exit 1; shift 2; exec "$real_stat" -c %Y "\$@" ;;
esac
exec "$real_stat" "\$@"
STUB
chmod +x "$w/stub/stat"
if PATH="$w/stub:$PATH" stat -c %Y "$w" >/dev/null 2>&1; then echo "setup: stub stat accepts -c"; exit 2; fi  # gnu-ok: probes that the BSD-like stub rejects -c

wdoc="$w/bucket/DEMO-1-N1-w.md"
printf '# worker\n' > "$wdoc"
printf '# chief\n' > "$w/bucket/DEMO-chief.md"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1","lane":"native"}]}\n' "$wdoc" > "$w/bucket/fleet.json"

out="$(PATH="$w/stub:$PATH" bash scripts/handover/chief-kit/silent-worker-act.sh --doc "$w/bucket/DEMO-chief.md" --fleet "$w/bucket/fleet.json" --bucket "$w/bucket" --chief DEMO-chief N1 60 2>&1)"
echo "$out"
if [ "$out" = "SILENT-ACT N1 fresh" ]; then
    echo "EVIDENCE-CLAIM holds"
else
    echo "EVIDENCE-CLAIM fails: a just-written doc was not reported fresh under a BSD stat"
    exit 1
fi
