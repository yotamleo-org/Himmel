"""backfill-volume.py HERE DIR DIGEST N [BUDGET_SECONDS DIGEST_SLEEP] - run worker_ledger backfill over
N minimal journals with the digest stubbed to DIGEST, and print how often the eval ledger was scanned
in full, how many sessions got a marker and how long the run took."""
import json
import os
import sys
import time

here, d, digest_path, n = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
budget = int(sys.argv[5]) if len(sys.argv) > 5 else None
pause = float(sys.argv[6]) if len(sys.argv) > 6 else 0.0
sys.path.insert(0, here)
import worker_ledger as w

proj = os.path.join(d, "p", "-home-x-himmel")
os.makedirs(proj, exist_ok=True)
for i in range(n):
    sid = "5a5a5a5a-0000-4000-8000-%012d" % i
    path = os.path.join(proj, sid + ".jsonl")
    if os.path.exists(path):
        continue
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(json.dumps({"type": "custom-title", "customTitle": "ACME-1-N%d-x" % i, "sessionId": sid}) + "\n")
        fh.write(json.dumps({"type": "user", "timestamp": "2026-10-05T10:00:00Z", "cwd": os.path.join(d, "w"), "sessionId": sid}) + "\n")

with open(digest_path, encoding="utf-8") as fh:
    base = json.load(fh)


def stub(journal, session, denials):
    time.sleep(pause)
    return dict(base, session=session)


scans = [0]
real_scan = w.eval_runs.scan_rows


def counted(*args, **kw):
    scans[0] += 1
    return real_scan(*args, **kw)


w.run_digest = stub
w.eval_runs.scan_rows = counted
argv = ["backfill", "--since", "2026-10-01", "--projects", os.path.join(d, "p"),
        "--failures-ledger", os.path.join(d, "f.jsonl"), "--eval-ledger", os.path.join(d, "e.jsonl"),
        "--state-dir", os.path.join(d, "s")]
if budget:
    argv += ["--budget-seconds", str(budget)]
t = time.monotonic()
rc = w.main(argv)
marks = len([f for f in os.listdir(os.path.join(d, "s")) if f.endswith(".json")]) if os.path.isdir(os.path.join(d, "s")) else 0
print("rc=%s scans=%d marks=%d seconds=%.1f" % (rc, scans[0], marks, time.monotonic() - t))
