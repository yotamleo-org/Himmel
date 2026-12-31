#!/usr/bin/env bash
# evidence: a second backfill over already-digested journals, and a backfill with its budget spent, read zero journal bytes
# not-shown: the real digest tool; a stub returns a fixed ok digest, so no bun runs
# not-shown: real transcripts and the daily cron run; the journals are five synthetic files
set -u

d="$(mktemp -d "${TMPDIR:?}/ev-12836.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox, under its own TMPDIR
trap 'rm -rf "$d"' EXIT
. scripts/eval/worker-digest/fixtures/made-up-home.sh || exit 2
made_up_home "$d/home" || exit 2
export MUH_DIR MUH_PLAIN
unset CLAUDE_GLM_CONFIG_DIR
HOME="$d/home" HIMMEL_EVAL_RUNS_LEDGER="$d/eval.jsonl" python3 - "$PWD/scripts/eval/worker-digest" "$d" <<'EOF'
import builtins, itertools, json, os, sys

here, d = sys.argv[1], sys.argv[2]
sys.path.insert(0, here)
import worker_ledger as w

projects = os.path.join(d, "projects")
demo = os.path.join(projects, os.environ["MUH_DIR"])
os.makedirs(demo)
for i in range(5):
    sid = "12836000-0000-4000-8000-%012d" % i
    with builtins.open(os.path.join(demo, sid + ".jsonl"), "w") as fh:
        fh.write(json.dumps({"type": "user", "timestamp": "2026-12-05T10:00:00Z", "cwd": os.environ["MUH_PLAIN"]}) + "\n")
        for _ in range(200):
            fh.write(json.dumps({"type": "assistant", "text": "x" * 100}) + "\n")

w.run_digest = lambda files, session, denials: {
    "digest_v": 1, "mapper_v": 1, "trajectory_v": None, "session": session, "status": "ok", "model": None,
    "metrics": {"turns": 1}, "failures": []}
read = [0]
real_open = builtins.open


class Counted:
    def __init__(self, fh):
        self.fh = fh

    def take(self, chunk):
        read[0] += len(chunk)
        return chunk

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.fh.close()

    def __iter__(self):
        return (self.take(line) for line in self.fh)

    def read(self, *args):
        return self.take(self.fh.read(*args))

    def __getattr__(self, name):
        return getattr(self.fh, name)


def counting(path, *args, **kwargs):
    fh = real_open(path, *args, **kwargs)
    return Counted(fh) if str(path).startswith(projects) else fh


builtins.open = counting


def run(label, state, extra=()):
    read[0] = 0
    out = os.path.join(d, state)
    rc = w.main(["backfill", "--since", "2026-12-01", "--projects", projects, "--state-dir", out,
                 "--failures-ledger", out + ".fail", "--eval-ledger", out + ".eval"] + list(extra))
    print("%s: exit %d, journal bytes read %d" % (label, rc, read[0]))
    return rc, read[0]


first = run("first run", "a")
second = run("second run, all digested", "a")
ticks = itertools.count(0, 10**6)
w.time.monotonic = lambda: next(ticks)
spent = run("budget already spent", "b", ["--budget-seconds", "1"])
ok = first[0] == 0 and first[1] > 0 and second == (0, 0) and spent == (3, 0)
print("EVIDENCE-CLAIM holds" if ok else "EVIDENCE-CLAIM fails: a journal was read again, or read after the budget was spent")
sys.exit(0 if ok else 1)
EOF
