"""One hooks-on run of one (task, arm, rep). Billed unless --dry-run.

usage: run_one.py <task> <arm> <rep> <trees dir> <runs dir> --arm-paths <tsv> --himmel <checkout>
                  [--prereg <json>] [--dry-run]
needs HIMMEL_BILLED_OK=1 for a real run. Steps: bank preflight (PROCEED only), the registration for
any arm but the pilot's C, the arm tree, the launch plan and its isolation checks, the run, the
leak audit. A plan that fails an isolation check is never launched.
"""
# billed-opt-in: HIMMEL_BILLED_OK
import json
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import arms  # noqa: E402
import isolation  # noqa: E402
import leak_audit  # noqa: E402
import prereg  # noqa: E402
import scoring  # noqa: E402

GIT_ENV = dict(os.environ, GIT_AUTHOR_NAME="eval", GIT_AUTHOR_EMAIL="eval@example.invalid", GIT_COMMITTER_NAME="eval",
               GIT_COMMITTER_EMAIL="eval@example.invalid", GIT_AUTHOR_DATE="2026-01-01T00:00:00Z", GIT_COMMITTER_DATE="2026-01-01T00:00:00Z")


def preflight(himmel):
    p = subprocess.run(["bash", os.path.join(himmel, "scripts/lib/usage-preflight.sh")], capture_output=True, text=True,
                       env=dict(os.environ, CADENCE_USAGE_LAUNCH="1"))
    return (p.stdout.strip().splitlines() or ["NO-VERDICT"])[-1]


def main(argv):
    task, arm, rep, trees, runs = argv[:5]
    opt = lambda k, d=None: argv[argv.index(k) + 1] if k in argv else d
    dry = "--dry-run" in argv
    himmel, tsv, reg = opt("--himmel"), opt("--arm-paths"), opt("--prereg")
    if not dry and os.environ.get("HIMMEL_BILLED_OK") != "1":
        sys.exit("run_one.py makes billed claude calls: set HIMMEL_BILLED_OK=1 (or --dry-run)")
    if arm != "C":
        bad = prereg.check(reg, scoring.RULE) if reg else ["no registration: freeze one after the pilot"]
        if bad:
            sys.exit("arm %s refused before the registration holds:\n  %s" % (arm, "\n  ".join(bad)))
    if not dry:
        verdict = preflight(himmel)
        if verdict != "PROCEED":
            sys.exit(f"bank preflight said {verdict}: not launching")

    run_dir = os.path.join(runs, task, arm, str(rep))
    if os.path.exists(os.path.join(run_dir, "done")):
        sys.exit(f"{task}/{arm}/{rep} already done")
    rows = arms.load_arm_paths(tsv)
    p = isolation.run_paths(run_dir)
    os.makedirs(run_dir, exist_ok=True)
    manifest = arms.build_arm_tree(os.path.join(trees, "task", task), p["repo"], arm, task, rows)
    for args in (["add", "-A"], ["-c", "core.hooksPath=/dev/null", "commit", "-q", "--allow-empty", "-m", "arm"]):
        subprocess.run(["git", "-C", p["repo"], *args], check=True, env=GIT_ENV, capture_output=True)
    settings = json.load(open(os.path.join(p["repo"], ".claude", "settings.json")))
    enabled = arms.enabled_plugin_names(settings)
    plugins = arms.plugins_for(arm, task, [e for e in enabled if os.path.isdir(os.path.join(p["repo"], "marketplace/plugins", e))])
    prompt = open(os.path.join(trees, f"prompt-{task}.md")).read()
    plan = isolation.plan_run(run_dir, plugins, [k for k in (settings.get("enabledPlugins") or {})], prompt,
                              model=os.environ.get("ABL_MODEL", "claude-sonnet-5-5"), effort=os.environ.get("ABL_EFFORT", "medium"),
                              max_usd=os.environ.get("ABL_MAX_USD", "12"), base_env=os.environ,
                              real_config_dir=os.path.join(os.environ["HOME"], ".claude"))
    bad = isolation.violations(plan, plugins, os.environ["HOME"])
    json.dump({"manifest": manifest, "plugins": plugins, "violations": bad, "argv": [a if a != prompt else "<prompt>" for a in plan["argv"]],
               "env_keys": sorted(plan["env"])}, open(os.path.join(run_dir, "plan.json"), "w"), indent=1)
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
    open(os.path.join(run_dir, "claude.rc"), "w").write(f"{rc}\n")
    rec = leak_audit.audit_transcript(os.path.join(run_dir, "transcript.jsonl"), repo=p["repo"], run_dir=run_dir,
                                      removed=manifest["removed"], allowed_plugins=plugins, real_home=os.environ["HOME"], arm=arm)
    json.dump(rec, open(os.path.join(run_dir, "record.json"), "w"), indent=1)
    if rc == 0 and rec["is_error"] is False:
        open(os.path.join(run_dir, "done"), "w").close()
    print(f"{task}/{arm}/{rep}: rc={rc} turns={rec['turns']} usd={rec['usd']} hook_refusals={rec['hook_refusals']} leaks={len(rec['leaks'])}")
    for leak in rec["leaks"]:
        print("  LEAK", leak)


if __name__ == "__main__":
    main(sys.argv[1:])
