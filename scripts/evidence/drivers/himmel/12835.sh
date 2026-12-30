#!/usr/bin/env bash
# evidence: a second cache-health check over unchanged transcripts opens none of them and writes the same report; a grown file is opened again.
# not-shown: the real transcript store, the hourly cron entry and the station log, a real alert send, and macOS
# mutate: scripts/eval/cache-health.py::write_atomic(os.path.join(sd, "cache.json"), json.dumps(cache, separators=(",", ":")) + "\n")
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-cache.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
mkdir -p "$HOME" "$w/proj/p/s0/subagents" || { echo "EVIDENCE-CLAIM fails: no scratch directories"; exit 1; }

cat > "$w/demo.py" <<'PY'
import datetime, json, os, subprocess, sys

w = sys.argv[1]
root, state, now = w + "/proj", w + "/state", 1760000000


def row(n, i):
    stamp = datetime.datetime.fromtimestamp(now - i * 3000, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
    return json.dumps({"type": "assistant", "timestamp": stamp, "message": {
        "role": "assistant", "model": "sample", "id": "msg_%d_%d" % (n, i),
        "usage": {"input_tokens": 2, "cache_read_input_tokens": 90000, "cache_creation_input_tokens": 1000}}},
        separators=(",", ":")) + "\n"


files = [root + "/p/%s.jsonl" % rel for rel in ("s0", "s1", "s2", "s0/subagents/a0")]
for n, path in enumerate(files):
    with open(path, "w") as f:
        f.write("".join(row(n, i) for i in range(200)))
    os.utime(path, (now, now))

count = """
import runpy, sys
root, script = sys.argv[1], sys.argv[2]
seen = []
sys.addaudithook(lambda e, a: seen.append(str(a[0])) if e == "open" and str(a[0]).startswith(root) else None)
sys.argv = [script] + sys.argv[3:]
rc = 0
try:
    runpy.run_path(script, run_name="__main__")
except SystemExit as x:
    rc = x.code
print("opened=%d rc=%s" % (len(seen), rc))
"""


def check(label):
    r = subprocess.run([sys.executable, "-I", "-c", count, root, "scripts/eval/cache-health.py", "check",
                        "--root", root, "--state-dir", state, "--now", str(now), "--notify-cmd", "true"],
                       capture_output=True, text=True)
    last = r.stdout.strip().splitlines()[-1] if r.stdout.strip() else "opened=? rc=?"
    opened, rc = (x.split("=")[1] for x in last.split())
    if r.returncode or rc != "0":
        print(r.stderr.strip()[-500:])
        print("EVIDENCE-CLAIM fails: %s did not run" % label)
        sys.exit(1)
    with open(state + "/metrics.json") as f:
        report = json.load(f)
    tokens = report["overall"]["tokens"]
    print("   %s: transcripts opened %s of %d, recent tokens %d" % (label, opened, len(files), tokens))
    return int(opened), report


bad = []
print("1. two checks over %d unchanged synthetic transcripts" % len(files))
first_open, first = check("first run")
second_open, second = check("second run")
print("   report identical: %s" % ("yes" if first == second else "no"))
if first_open != len(files):
    bad.append("first-run-did-not-read-all")
if second_open != 0:
    bad.append("second-run-reread")
if first != second:
    bad.append("report-differs")

print("2. one file grows by one turn")
with open(files[1], "a") as f:
    f.write(row(9, 0))
os.utime(files[1], (now, now))
grown_open, grown = check("third run")
if grown_open < 1 or grown["overall"]["tokens"] <= first["overall"]["tokens"]:
    bad.append("grown-file-missed")

if bad:
    print("EVIDENCE-CLAIM fails: " + " ".join(bad))
    sys.exit(1)
print("EVIDENCE-CLAIM holds")
PY
out="$(python3 -I "$w/demo.py" "$w" 2>&1)"
rc=$?
printf '%s\n' "$out"
exit "$rc"
