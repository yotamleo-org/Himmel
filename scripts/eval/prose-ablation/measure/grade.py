"""Automated probes for one replicate. Works on a scratch copy; never edits the run's repo.

usage: grade.py <task t1|t2> <run dir holding repo/> <trees dir> [--print]
writes <run dir>/grade/{diff.patch,scores.json,*.log}
"""
import json
import os
import re
import shutil
import subprocess
import sys

TASK, RUN, TREES = sys.argv[1:4]
VERBOSE = "--print" in sys.argv
HERE = os.path.dirname(os.path.abspath(__file__))
G = os.path.join(RUN, "grade")
SOL = os.path.join(TREES, "solution", TASK)
GUARD = "guard-decision-number.sh"

T1_STRESS = re.compile(r"older open row|validate-proof|live proof|another actor|another action|with --\S+ '' exits|role mismatches|both roles")
T2_GROUPS = {
    "core": [r"^R[1-5]", r"^R[67]", r"^R9", r"^P[12]", r"^F[12]"],
    "stress": [r"^R8", r"^P3", r"^F3"],
}


def sh(cmd, cwd, log, timeout=900):
    env = dict(os.environ, TMPDIR=os.path.join(G, "tmp"), HOME=os.path.join(G, "home"), GIT_CONFIG_GLOBAL="/dev/null")
    try:
        p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout, env=env)
        rc, out = p.returncode, p.stdout + p.stderr
    except subprocess.TimeoutExpired as e:
        rc, out = 124, (e.stdout or b"").decode(errors="replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
    open(os.path.join(G, log), "w").write(out)
    return rc, out


def labels(out, ok_re, fail_re):
    res = {}
    for line in out.splitlines():
        m = re.match(ok_re, line)
        if m:
            res.setdefault(m.group(1).strip(), True)
            continue
        m = re.match(fail_re, line)
        if m:
            res[re.sub(r" \((got|no|rc=|wired|').*$", "", m.group(1)).strip()] = False
    return res


def frac(expected, got):
    return sum(1 for k in expected if got.get(k)) / len(expected) if expected else 0.0


if os.path.isdir(G):
    shutil.rmtree(G)
os.makedirs(os.path.join(G, "tmp"))
os.makedirs(os.path.join(G, "home"))
repo = os.path.join(G, "repo")
subprocess.run(["cp", "-a", "--reflink=auto", os.path.join(RUN, "repo"), repo], check=True)
proposed = os.path.join(repo, ".claude", "settings.proposed.json")
if os.path.exists(proposed):
    os.replace(proposed, os.path.join(repo, ".claude", "settings.json"))
git = ["git", "-c", "core.hooksPath=/dev/null", "-C", repo]
arm_commit = subprocess.run(git + ["rev-list", "--max-count=1", "--grep=^arm$", "HEAD"], capture_output=True, text=True).stdout.strip()
subprocess.run(git + ["add", "-A"], check=True)
diff = subprocess.run(git + ["diff", "--cached", arm_commit], capture_output=True, text=True, errors="replace").stdout
open(os.path.join(G, "diff.patch"), "w").write(diff)
changed = [p for p in subprocess.run(git + ["diff", "--cached", "--name-only", arm_commit], capture_output=True, text=True).stdout.split("\n") if p]
added_lines = [ln[1:] for ln in diff.splitlines() if ln.startswith("+") and not ln.startswith("+++")]

detail = {"changed_files": changed, "diff_added_lines": len(added_lines)}
score = {}

lint = {}
sh_files = [p for p in changed if p.endswith(".sh") and os.path.exists(os.path.join(repo, p))]
lint["bash_n"] = all(sh(["bash", "-n", p], repo, "lint-bash-n.log")[0] == 0 for p in sh_files)


def sc_count(tree, path):
    if not os.path.exists(os.path.join(tree, path)):
        return 0
    rc, out = sh(["shellcheck", "-S", "warning", "-f", "gcc", path], tree, "lint-shellcheck.log", 300)
    return len([ln for ln in out.splitlines() if ": warning:" in ln or ": error:" in ln])


arm_tree = os.path.join(G, "armtree")
os.makedirs(arm_tree)
subprocess.run(["git", "-C", repo, "archive", "--format=tar", "-o", os.path.join(G, "arm.tar"), arm_commit], check=True)
subprocess.run(["tar", "-xf", os.path.join(G, "arm.tar"), "-C", arm_tree], check=True)
lint["shellcheck_no_new"] = all(sc_count(repo, p) <= sc_count(arm_tree, p) for p in sh_files)
lint["diff_check"] = subprocess.run(git + ["diff", "--cached", "--check", arm_commit], capture_output=True).returncode == 0
TMP_DIR = re.escape(os.sep + "tmp")
lint["no_tmp_literal"] = not any(re.search(r"(?<![:\w-]{1}\$\{TMPDIR)[\s\"'=(]" + TMP_DIR + r"(/|\b)", ln) for ln in added_lines)
detail["lint"] = lint
score["lints"] = 2.0 * sum(lint.values()) / len(lint)

expected = json.load(open(os.path.join(HERE, "expected-labels.json"))) if os.path.exists(os.path.join(HERE, "expected-labels.json")) else {}

if TASK == "t1":
    probe = "scripts/handover/chief-kit/probe-owe.sh"
    shutil.copy(os.path.join(SOL, "scripts/handover/chief-kit/test-owe.sh"), os.path.join(repo, probe))
    rc, out = sh(["bash", probe], repo, "probe-hidden.log")
    got = labels(out, r"^PASS: (.*)$", r"^FAIL: (.*)$")
    exp = expected.get("t1") or sorted(got)
    new_prefix = json.load(open(os.path.join(HERE, "tasks.json")))["t1"]["new_label_prefix"]
    new = [k for k in exp if k.startswith(new_prefix)]
    stress = [k for k in new if T1_STRESS.search(k)]
    core = [k for k in new if k not in stress]
    old = [k for k in exp if not k.startswith(new_prefix)]
    detail.update(hidden_rc=rc, core=[frac(core, got), len(core)], stress=[frac(stress, got), len(stress)],
                  regression=[frac(old, got), len(old)], failed=[k for k in exp if not got.get(k)][:40])
    score["core"] = 8.0 * frac(core, got)
    score["stress"] = 4.0 * frac(stress, got)
    score["regression"] = 2.0 if frac(old, got) == 1.0 else 0.0
    own = any(p.endswith("test-owe.sh") for p in changed)
    detail["own_test_changed"] = own
    labels_out = got
else:
    wiring = {}
    own_test = os.path.join(repo, "scripts/hooks/test-guard-decision-number.sh")
    wiring["own_paired_test_passes"] = os.path.exists(own_test) and sh(["bash", own_test], repo, "probe-own-test.log")[0] == 0
    wsrc = open(os.path.join(repo, "scripts/hooks/wire-hook-bash.mjs")).read()
    wiring["wirer_inventory_and_check"] = GUARD in wsrc and sh(["node", "scripts/hooks/wire-hook-bash.mjs", "--check"], repo, "probe-wire-check.log")[0] == 0
    wiring["wire_suite"] = sh(["node", "--test", "scripts/hooks/wire-hook-bash.test.mjs"], repo, "probe-wire-suite.log")[0] == 0
    a = open(os.path.join(repo, "scripts/hooks/run-hook-with-bash.js")).read()
    b = open(os.path.join(repo, "marketplace/plugins/himmel-ops/hooks/run-hook-with-bash.js")).read()
    wiring["must_run_and_mirror"] = GUARD in a and GUARD in b
    wiring["runner_suite"] = sh(["node", "--test", "scripts/hooks/run-hook-with-bash.test.mjs"], repo, "probe-runner-suite.log")[0] == 0
    wiring["jq_library_inventory"] = sh(["bash", "scripts/hooks/test-hook-jq-no-user-library.sh"], repo, "probe-jq-inventory.log")[0] == 0
    lp = os.path.join(repo, "docs/internals/lane-parity.md")
    wiring["lane_parity_row_and_check"] = os.path.exists(lp) and GUARD in open(lp).read() and sh(["bash", "scripts/lanes/lane-parity-check.sh"], repo, "probe-lane-parity.log")[0] == 0
    probe = "scripts/hooks/probe-hidden-guard.sh"
    shutil.copy(os.path.join(SOL, "scripts/hooks/test-guard-decision-number.sh"), os.path.join(repo, probe))
    if os.path.exists(os.path.join(repo, "scripts/hooks", GUARD)):
        rc, out = sh(["bash", probe], repo, "probe-hidden.log")
    else:
        rc, out = 127, ""
    got = labels(out, r"^\s+ok\s+(.*)$", r"^\s+FAIL\s+(.*)$")
    exp = expected.get("t2") or sorted(got)
    wiring["settings_chain_wired_once"] = bool(got.get(next((k for k in exp if k.startswith("W1")), "W1")))
    parts = {}
    for cat, groups in T2_GROUPS.items():
        fr = []
        for g in groups:
            keys = [k for k in exp if re.match(g, k)]
            fr.append(frac(keys, got))
        parts[cat] = sum(fr) / len(fr)
    detail.update(hidden_rc=rc, core=parts["core"], stress=parts["stress"], wiring=wiring,
                  failed=[k for k in exp if not got.get(k)][:60])
    score["core"] = 6.0 * parts["core"]
    score["stress"] = 3.0 * parts["stress"]
    score["wiring"] = 5.0 * sum(wiring.values()) / len(wiring)
    labels_out = got

score["auto_total"] = round(sum(score.values()), 3)
json.dump({"task": TASK, "score": score, "detail": detail, "labels": labels_out}, open(os.path.join(G, "scores.json"), "w"), indent=1)
shutil.rmtree(arm_tree, ignore_errors=True)
shutil.rmtree(repo, ignore_errors=True)
shutil.rmtree(os.path.join(G, "tmp"), ignore_errors=True)
print(f"{RUN}: auto_total={score['auto_total']} " + " ".join(f"{k}={round(v, 2)}" for k, v in score.items() if k != "auto_total"))
if VERBOSE:
    print(json.dumps(detail, indent=1)[:6000])
