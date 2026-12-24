"""One hooks-on run of one (task, arm, rep). Billed unless --dry-run.

usage: run_one.py <task> <arm> <rep> <trees dir> <runs dir> --arm-paths <tsv> --himmel <checkout>
                  [--prereg <json>] [--dry-run] [--billed]
needs --billed or HIMMEL_BILLED_OK=1 for a real run. Steps: bank preflight (PROCEED only), the registration for
any arm but the pilot's C (it must name the arm-paths file and the task prompt), the arm tree as a
one-commit repo, the launch plan and its isolation checks, the run, the leak audit. A plan that fails an
isolation check is never launched. A real run exits 0 only when it finished with no leak; one that
failed or leaked exits 1 and is not marked done. Starting the same (task, arm, rep) again moves the
unfinished run to <run>.discarded first; a kernel lock on <run>.lock refuses a second launcher while one is alive.
--dry-run builds and checks the plan, bills nothing and exits 0.
"""
# billed-opt-in: --billed|HIMMEL_BILLED_OK
import fcntl
import json
import os
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import arms  # noqa: E402
import isolation  # noqa: E402
import leak_audit  # noqa: E402
import prereg  # noqa: E402
import scoring  # noqa: E402


def preflight(himmel):
    p = subprocess.run(["bash", os.path.join(himmel, "scripts/lib/usage-preflight.sh")], capture_output=True, text=True,
                       env=dict(os.environ, CADENCE_USAGE_LAUNCH="1"))
    lines = p.stdout.strip().splitlines()
    return "NO-VERDICT" if p.returncode != 0 or not lines else lines[-1]


HELD = []


def take_lock(path):
    """One launcher per (task, arm, rep): a second one would move a live run aside and bill the same run twice.
    A kernel lock on the file: it dies with its process, so there is no stale lock to reclaim."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    fd = os.open(path, os.O_CREAT | os.O_RDWR, 0o644)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit(f"{path}: another run_one.py holds the lock for this run")
    HELD.append(fd)


def main(argv):
    billed = "--billed" in argv
    argv = [a for a in argv if a != "--billed"]
    task, arm, rep = argv[:3]
    trees, runs = os.path.abspath(argv[3]), os.path.abspath(argv[4])
    opt = lambda k, d=None: argv[argv.index(k) + 1] if k in argv else d
    dry = "--dry-run" in argv
    himmel, tsv, reg = opt("--himmel"), os.path.abspath(opt("--arm-paths")), opt("--prereg")
    prompt_file = os.path.join(trees, f"prompt-{task}.md")
    if not dry and not billed and os.environ.get("HIMMEL_BILLED_OK") != "1":
        sys.exit("run_one.py makes billed claude calls: pass --billed or set HIMMEL_BILLED_OK=1 (or --dry-run)")
    if arm != "C":
        bad = prereg.check(reg, scoring.RULE) + prereg.not_frozen(reg, [tsv, prompt_file]) if reg else ["no registration: freeze one after the pilot"]
        if bad:
            sys.exit("arm %s refused before the registration holds:\n  %s" % (arm, "\n  ".join(bad)))
    if not dry:
        verdict = preflight(himmel)
        if verdict != "PROCEED":
            sys.exit(f"bank preflight said {verdict}: not launching")

    run_dir = os.path.join(runs, task, arm, str(rep))
    take_lock(run_dir + ".lock")
    if os.path.exists(os.path.join(run_dir, "done")):
        sys.exit(f"{task}/{arm}/{rep} already done")
    if os.path.exists(run_dir):
        shutil.rmtree(run_dir + ".discarded", ignore_errors=True)
        os.rename(run_dir, run_dir + ".discarded")
    rows = arms.load_arm_paths(tsv)
    p = isolation.run_paths(run_dir)
    os.makedirs(run_dir)
    manifest = arms.build_arm_tree(os.path.join(trees, "task", task), p["repo"], arm, task, rows)
    arms.commit_arm(p["repo"])
    with open(os.path.join(p["repo"], ".claude", "settings.json")) as f:
        settings = json.load(f)
    enabled = arms.enabled_plugin_names(settings)
    plugins = arms.plugins_for(arm, task, [e for e in enabled if os.path.isdir(os.path.join(p["repo"], "marketplace/plugins", e))])
    with open(prompt_file) as f:
        prompt = f.read()
    plan = isolation.plan_run(run_dir, plugins, list(settings.get("enabledPlugins") or {}), prompt,
                              model=os.environ.get("ABL_MODEL", "claude-sonnet-5-5"), effort=os.environ.get("ABL_EFFORT", "medium"),
                              max_usd=os.environ.get("ABL_MAX_USD", "12"), base_env=os.environ,
                              real_config_dir=os.path.join(os.environ["HOME"], ".claude"))
    bad = isolation.violations(plan, plugins, os.environ["HOME"])
    with open(os.path.join(run_dir, "plan.json"), "w") as f:
        json.dump({"manifest": manifest, "plugins": plugins, "violations": bad, "argv": [a if a != prompt else "<prompt>" for a in plan["argv"]],
                   "env_keys": sorted(plan["env"])}, f, indent=1)
    if bad:
        sys.exit("isolation check failed, not launching:\n  " + "\n  ".join(bad))
    print(f"{task}/{arm}/{rep}: plugins={plugins} removed={len(manifest['removed'])} files ({manifest['removed_bytes']} bytes) hooks=on")
    if dry:
        return
    isolation.materialize(plan, os.path.join(p["repo"], "marketplace/plugins"))
    argv_run = [json.dumps(plan["settings"]) if a == "SETTINGS_JSON" else a for a in plan["argv"]]
    with open(os.path.join(run_dir, "transcript.jsonl"), "w") as out, open(os.path.join(run_dir, "stderr.log"), "w") as err:
        rc = subprocess.run(["timeout", os.environ.get("ABL_TIMEOUT", "3600"), *argv_run], cwd=plan["cwd"], env=plan["env"],
                            stdin=subprocess.DEVNULL, stdout=out, stderr=err).returncode
    with open(os.path.join(run_dir, "claude.rc"), "w") as f:
        f.write(f"{rc}\n")
    rec = leak_audit.audit_transcript(os.path.join(run_dir, "transcript.jsonl"), repo=p["repo"], run_dir=run_dir,
                                      removed=manifest["removed"], allowed_plugins=plugins, real_home=os.environ["HOME"], arm=arm,
                                      adjudicated=[x for x in os.environ.get("ABL_ADJUDICATED", "").split(",") if x])
    with open(os.path.join(run_dir, "record.json"), "w") as f:
        json.dump(rec, f, indent=1)
    ok = rc == 0 and rec["is_error"] is False and not rec["leaks"] and not rec["unadjudicated_unclear"]
    if ok:
        open(os.path.join(run_dir, "done"), "w").close()
    print(f"{task}/{arm}/{rep}: rc={rc} turns={rec['turns']} usd={rec['usd']} hook_refusals={rec['hook_refusals']} leaks={len(rec['leaks'])}")
    for leak in rec["leaks"]:
        print("  LEAK", leak)
    for path in rec["unadjudicated_unclear"]:
        print("  UNCLEAR", path)
    if not ok:
        sys.exit(f"{task}/{arm}/{rep} did not finish clean (rc={rc}, is_error={rec['is_error']}, leaks={len(rec['leaks'])}, unadjudicated_unclear={len(rec['unadjudicated_unclear'])}); not marked done")


if __name__ == "__main__":
    main(sys.argv[1:])
