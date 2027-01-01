#!/usr/bin/env bash
# evidence: the real cache-health check reads no unchanged transcript when the device number differs from the cached run, and ends normally when a folder vanishes during the walk.
# verify: fix
# mutate: scripts/eval/cache-health.py::if not isinstance(e, FileNotFoundError)
set -u
# not-shown: a real reboot (https://docs.python.org/3/library/os.html#os.stat_result); the new device number and the vanished folder are made by wrapping os.stat and os.scandir, on two made-up transcripts; the cron run is not started

repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-cache.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/proj/gone" || { echo "EVIDENCE-CLAIM fails: no scratch home"; exit 1; }
export HOME="$w/home"
for n in one two; do
    printf '{"type":"assistant","timestamp":"2025-10-09T08:00:00.000Z","message":{"id":"%s","role":"assistant","usage":{"input_tokens":2}}}\n' "$n" >"$w/proj/$n.jsonl"
    TZ=UTC0 touch -t 202510090853.20 "$w/proj/$n.jsonl"
done
cat >"$w/wrap.py" <<'PY'
import os, runpy, sys, types
mode = sys.argv.pop(1)
_stat, _scandir = os.stat, os.scandir
def stat(*a, **k):
    st = _stat(*a, **k)
    d = {n: getattr(st, n) for n in dir(st) if n.startswith("st_")}
    d["st_dev"] += 1
    return types.SimpleNamespace(**d)
def scandir(path="."):
    if str(path).endswith("/gone"):
        raise FileNotFoundError(2, "No such file or directory", path)
    return _scandir(path)
if mode == "newdev":
    os.stat = stat
if mode == "vanish":
    os.scandir = scandir
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
PY
bad=""
for mode in first newdev vanish; do
    python3 -I "$w/wrap.py" "$mode" "$repo/scripts/eval/cache-health.py" check --root "$w/proj" --state-dir "$w/state" --now 1760000000 --notify-cmd true >"$w/out" 2>&1
    rc=$?
    echo "$mode run exit code: $rc"
    sed "s|$w|<scratch>|g; s/^/   | /" "$w/out" | cut -c1-160
    [ "$rc" -eq 0 ] || bad="$bad $mode-run-failed"
    [ "$mode" != newdev ] || grep -q 'read 0 of 2 transcripts' "$w/out" || bad="$bad read-again-after-new-device"
done

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
