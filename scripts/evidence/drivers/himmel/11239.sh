#!/usr/bin/env bash
# evidence: The chief waiter stream suite stretches its bounded waits with the runner's load and judges the idle-poll and fifty-event rows by what the waiter did, not by a flat wall-clock budget, so a loaded runner no longer fails them.
# verify: fix
# mutate: scripts/handover/chief-kit/test-chief-wait-stream.py::end = time.monotonic() + seconds * load_scale()
# not-shown: the 20 consecutive suite runs under CPU load equal to the core count, which need the Linux test VM (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
suite=scripts/handover/chief-kit/test-chief-wait-stream.py
[ -f "$suite" ] || fail "no stream suite at this ref"

echo "1. a wait of 0.2 s on a runner loaded 4x per core is given 0.8 s, and so waits out an event that comes at 0.5 s"
out="$(SUITE="$suite" python3 -I - <<'PY' 2>&1
import importlib.util, os, threading, time, types, unittest
spec = importlib.util.spec_from_file_location('stream_suite', os.environ['SUITE'])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
os.getloadavg = lambda: (16.0, 16.0, 16.0)
os.cpu_count = lambda: 4
print('load scale is %s' % m.load_scale())
os.getloadavg = lambda: (0.1, 0.1, 0.1)
print('idle load scale is %s' % m.load_scale())
os.getloadavg = lambda: (16.0, 16.0, 16.0)
fake = types.SimpleNamespace(procs=[], root=None, fail=lambda text: (_ for _ in ()).throw(AssertionError(text)))
began = time.monotonic()
done = threading.Event()
threading.Timer(0.5, done.set).start()
m.StreamFixture.until(fake, done.is_set, seconds=0.2)
print('wait outlasted the event: %s' % (done.is_set() and time.monotonic() - began >= 0.45))
PY
)"
printf '%s\n' "$out"

grep -qx 'load scale is 4.0' <<< "$out" || fail "a runner loaded 4x per core is not given 4x the wait"
grep -qx 'idle load scale is 1.0' <<< "$out" || fail "an idle runner's waits are stretched"
grep -qx 'wait outlasted the event: True' <<< "$out" || fail "a loaded runner's wait did not outlast a 0.5 s event"

echo "2. the fifty-event and slow-interval rows no longer judge the waiter by elapsed seconds"
grep -q 'assertLess(time.monotonic() - started, 30)' "$suite" && fail "the fifty-event row still bounds the drain at 30 s"
grep -q "assertLess(served, 0.5 + 0.4" "$suite" && fail "the slow-interval row still bounds the wait at 0.9 s"
grep -q "until(lambda: len(runs()) >= 4, seconds=15)" "$suite" && fail "the due-tick row still has a 15 s deadline"
echo "EVIDENCE-CLAIM holds"
