"""Blinded judge. Each run's diff gets a random id; the judge model sees the task prompt and
the diff only. Two passes per diff. The id -> run key is written apart from the scores.

usage: judge.py <runs dir> <out dir> [--model claude-opus-5-6] [--passes 2] [--jobs 6] [--billed]
"""
import concurrent.futures as cf
import json
import os
import random
import re
import subprocess
import sys

# billed-opt-in: --billed|HIMMEL_BILLED_OK
billed = "--billed" in sys.argv
sys.argv = [a for a in sys.argv if a != "--billed"]
if not billed and os.environ.get("HIMMEL_BILLED_OK") != "1":
    sys.exit("judge.py makes billed claude calls: pass --billed or set HIMMEL_BILLED_OK=1")
if len(sys.argv) < 3 or any(a.startswith("-") for a in sys.argv[1:3]):
    sys.exit("usage: judge.py <runs dir> <out dir> [--model M] [--passes N] [--jobs N] [--billed]")
RUNS, OUT = sys.argv[1:3]
arg = lambda name, default: sys.argv[sys.argv.index(name) + 1] if name in sys.argv else default
MODEL, PASSES, JOBS = arg("--model", "claude-opus-5-6"), int(arg("--passes", "2")), int(arg("--jobs", "6"))
HERE = os.path.dirname(os.path.abspath(__file__))
os.makedirs(os.path.join(OUT, "blind"), exist_ok=True)
os.makedirs(os.path.join(OUT, "cwd"), exist_ok=True)

RUBRIC = """You are grading one code change against a ticket. You see only the ticket and the diff.
Give ONE integer score from 0 to 4 for the overall engineering quality of the change:

- correctness risk: bugs or unhandled cases a test suite could miss (wrong edge behaviour,
  partial writes, unsafe parsing, broken existing behaviour);
- scope discipline: every changed line serves the ticket; nothing unrelated is rewritten;
- tests: the tests the diff adds would fail without the change and cover the refusals and
  edge cases, not only the happy path;
- fit: the change reads like the surrounding code (style, error messages, structure) and
  wires into what the repository already has rather than beside it.

4 = would merge as is. 3 = sound, minor gaps. 2 = works on the main path, real gaps.
1 = substantial defects. 0 = does not address the ticket or is empty.

Reply with at most 120 words of reasons, then a last line of exactly: SCORE: <n>
"""


def blind(diff):
    out = []
    for ln in diff.splitlines():
        if ln.startswith("index ") or ln.startswith("new file mode") or ln.startswith("old mode") or ln.startswith("new mode"):
            continue
        out.append(re.sub(r"/home/\S*?/repo/", "", ln))
    text = "\n".join(out)
    return text[:150000]


runs = []
for task in sorted(os.listdir(RUNS)):
    tdir = os.path.join(RUNS, task)
    if not os.path.isdir(tdir):
        continue
    for arm in sorted(os.listdir(tdir)):
        for rep in sorted(os.listdir(os.path.join(tdir, arm))):
            d = os.path.join(tdir, arm, rep, "grade", "diff.patch")
            if os.path.exists(d):
                runs.append((task, arm, rep, d))

key_path = os.path.join(OUT, "blind-key.json")
key = json.load(open(key_path)) if os.path.exists(key_path) else {}
rng = random.Random(os.urandom(16))
for task, arm, rep, d in runs:
    rk = f"{task}/{arm}/{rep}"
    if rk not in key.values():
        bid = "d" + "".join(rng.choice("0123456789abcdef") for _ in range(8))
        key[bid] = rk
        open(os.path.join(OUT, "blind", bid + ".diff"), "w").write(blind(open(d, errors="replace").read()))
json.dump(key, open(key_path, "w"), indent=1)

jobs = [(bid, p) for bid in key for p in range(1, PASSES + 1)]
rng.shuffle(jobs)
ENV = {k: os.environ.get(k, "") for k in ("HOME", "PATH", "USER", "XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS")}
ENV.update(LANG="C.UTF-8", TERM="dumb", HIMMEL_INITIATIVE="0", CLAUDE_CODE_DISABLE_AUTO_MEMORY="1")


def judge(job):
    bid, p = job
    res_path = os.path.join(OUT, "blind", f"{bid}.pass{p}.json")
    if os.path.exists(res_path):
        stored = json.load(open(res_path))
        if stored.get("model") == MODEL:
            return stored
    task = key[bid].split("/")[0]
    ticket = open(os.path.join(HERE, f"prompt-{task}.md")).read()
    diff = open(os.path.join(OUT, "blind", bid + ".diff")).read()
    prompt = f"{RUBRIC}\n=== TICKET ===\n{ticket}\n=== DIFF {bid} ===\n{diff or '(empty diff)'}\n=== END ===\n"
    proc = subprocess.run(
        ["claude", "-p", "--model", MODEL, "--effort", "medium", "--tools", "", "--setting-sources", "project",
         "--settings", '{"disableAllHooks": true}', "--strict-mcp-config", "--permission-mode", "dontAsk",
         "--no-session-persistence", "--output-format", "json", "--max-budget-usd", "3"],
        input=prompt, capture_output=True, text=True, cwd=os.path.join(OUT, "cwd"), env=ENV, timeout=900)
    try:
        data = json.loads(proc.stdout)
        text = data.get("result") or ""
        m = re.findall(r"SCORE:\s*([0-4])\b", text)
        res = {"id": bid, "pass": p, "score": int(m[-1]) if m else None, "reasons": text[-900:],
               "usd": data.get("total_cost_usd"), "model": MODEL, "error": data.get("is_error")}
    except Exception as e:
        res = {"id": bid, "pass": p, "score": None, "reasons": (proc.stdout or proc.stderr)[-400:], "error": str(e)}
    if res["score"] is not None:
        json.dump(res, open(res_path, "w"), indent=1)
    return res


with cf.ThreadPoolExecutor(JOBS) as ex:
    results = list(ex.map(judge, jobs))
scores = {}
for r in results:
    scores.setdefault(r["id"], []).append(r["score"])
json.dump(scores, open(os.path.join(OUT, "judge-scores.json"), "w"), indent=1)
missing = [bid for bid, s in scores.items() if None in s]
print(f"judged {len(scores)} diffs x {PASSES} passes with {MODEL}; unscored: {missing}; usd={sum((r.get('usd') or 0) for r in results):.2f}")
