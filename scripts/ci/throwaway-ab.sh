#!/usr/bin/env bash
# Throwaway: one test with the second at which each of its lines appears.
set -u
w="$RUNNER_TEMP/ab"
mkdir -p "$w/home"
rm -f .github/workflows/throwaway-ab.yml
export HOME="$w/home"
python3 -I - "$SUITE" <<'PY'
import subprocess, sys, time
t = time.time()
p = subprocess.Popen(["bash", sys.argv[1]], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
for l in p.stdout:
    print("AT|%.1f|%s" % (time.time() - t, l.rstrip()[:160]))
print("AB|after|stamped|rc %d|seconds %d" % (p.wait(), time.time() - t))
PY
