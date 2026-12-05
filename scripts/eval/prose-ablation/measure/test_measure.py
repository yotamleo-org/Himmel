"""Unit tests of the hooks-on measurement harness. No model, no network, fixture trees only.

Each check refuses a planted violation and passes the clean case. Run through test-measure.sh.
"""
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import arms  # noqa: E402
import grade_pr  # noqa: E402
import isolation  # noqa: E402
import leak_audit  # noqa: E402
import prereg  # noqa: E402
import scoring  # noqa: E402
import select_tasks as sel  # noqa: E402

ROWS = [
    {"path": "CLAUDE.md", "lane": "M0-root-files", "task": "(root)", "arms": "A full; B and C carry the minimal root file", "verdict": "agent-text"},
    {"path": "AGENTS.md", "lane": "M0-root-files", "task": "(root)", "arms": "A full; B and C carry the minimal root file", "verdict": "agent-text"},
    {"path": "docs/internals/enforcement.md", "lane": "D1-enforcement", "task": "hooks", "arms": "A; B of the hooks task", "verdict": "stays-user-doc"},
    {"path": "docs/internals/ci-image.md", "lane": "D4-internals", "task": "internals", "arms": "A; B of the internals task", "verdict": "agent-text"},
    {"path": ".claude/commands/other.md", "lane": "A1-commands-skills", "task": "(none)", "arms": "A only", "verdict": "agent-text"},
    {"path": ".claude/skills/solo/SKILL.md", "lane": "A1-commands-skills", "task": "(none)", "arms": "A only", "verdict": "agent-text"},
]


def write(root, rel, text="x\n"):
    p = os.path.join(root, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as f:
        f.write(text)
    return p


def read(p):
    with open(p) as f:
        return f.read()


class Tmp(unittest.TestCase):
    def setUp(self):
        self._t = tempfile.TemporaryDirectory(prefix="measure-test-")
        self.tmp = os.path.realpath(self._t.name)

    def tearDown(self):
        self._t.cleanup()


class ArmsTest(Tmp):
    def test_removed_files_per_arm(self):
        self.assertEqual(arms.removed_files(ROWS, "A", "hooks"), [])
        self.assertEqual(arms.removed_files(ROWS, "R", "hooks"), [])
        c = arms.removed_files(ROWS, "C", "hooks")
        self.assertEqual(len(c), 4)
        self.assertNotIn("CLAUDE.md", c)
        b = arms.removed_files(ROWS, "B", "hooks")
        self.assertNotIn("docs/internals/enforcement.md", b)
        self.assertIn("docs/internals/ci-image.md", b)
        self.assertIn("docs/internals/enforcement.md", arms.removed_files(ROWS, "C", "hooks"))
        with self.assertRaises(ValueError):
            arms.removed_files(ROWS, "Z", "hooks")

    def tree(self):
        src = os.path.join(self.tmp, "src")
        for r in ROWS:
            write(src, r["path"], "full text of " + r["path"] + "\n")
        write(src, "README.md", "outside the lanes\n")
        write(src, "marketplace/plugins/p/skills/s/SKILL.md", "plugin skill\n")
        return src

    def test_build_arm_tree(self):
        src = self.tree()
        a = arms.build_arm_tree(src, os.path.join(self.tmp, "A"), "A", "hooks", ROWS)
        self.assertEqual(a["removed"], [])
        self.assertIn("full text", read(os.path.join(self.tmp, "A", "CLAUDE.md")))
        c = arms.build_arm_tree(src, os.path.join(self.tmp, "C"), "C", "hooks", ROWS)
        cdir = os.path.join(self.tmp, "C")
        self.assertEqual(read(os.path.join(cdir, "CLAUDE.md")), read(arms.MINIMAL_ROOT))
        self.assertFalse(os.path.exists(os.path.join(cdir, "AGENTS.md")))
        self.assertFalse(os.path.exists(os.path.join(cdir, "docs/internals/enforcement.md")))
        self.assertTrue(os.path.exists(os.path.join(cdir, "README.md")), "outside the lanes stays in every arm")
        self.assertTrue(os.path.exists(os.path.join(cdir, "marketplace/plugins/p/skills/s/SKILL.md")))
        self.assertIn("AGENTS.md", c["removed"])
        arms.build_arm_tree(src, os.path.join(self.tmp, "B"), "B", "hooks", ROWS)
        self.assertTrue(os.path.exists(os.path.join(self.tmp, "B", "docs/internals/enforcement.md")))
        self.assertFalse(os.path.exists(os.path.join(self.tmp, "B", "docs/internals/ci-image.md")))
        arms.build_arm_tree(src, os.path.join(self.tmp, "R"), "R", "hooks", ROWS)
        self.assertTrue(os.path.exists(os.path.join(self.tmp, "R", "docs/internals/ci-image.md")))
        self.assertEqual(read(os.path.join(self.tmp, "R", "CLAUDE.md")), read(arms.MINIMAL_ROOT))

    def test_missing_lane_file_is_reported_not_hidden(self):
        src = self.tree()
        os.remove(os.path.join(src, ".claude/commands/other.md"))
        m = arms.build_arm_tree(src, os.path.join(self.tmp, "C"), "C", "hooks", ROWS)
        self.assertEqual(m["missing_from_tree"], [".claude/commands/other.md"])

    def test_plugins_per_arm(self):
        en = ["handover", "himmel-ops", "lean-skills"]
        self.assertEqual(arms.plugins_for("A", "chief", en), en)
        self.assertEqual(arms.plugins_for("R", "chief", en), en)
        self.assertEqual(arms.plugins_for("B", "chief", en), ["handover"])
        self.assertEqual(arms.plugins_for("B", "hooks", en), [])
        self.assertEqual(arms.plugins_for("C", "chief", en), [])

    def test_enabled_plugin_names(self):
        s = {"enabledPlugins": {"a@himmel": True, "b@himmel": False}}
        self.assertEqual(arms.enabled_plugin_names(s), ["a"])


class IsolationTest(Tmp):
    def plan(self, plugins=("handover",)):
        run = os.path.join(self.tmp, "run")
        return isolation.plan_run(run, list(plugins), ["handover@himmel"], "do it", model="m", effort="medium", max_usd=5,
                                  base_env={"PATH": "/usr/bin", "USER": "u"}), "/srv/operator"

    def test_clean_plan_is_hooks_on_and_isolated(self):
        plan, home = self.plan()
        self.assertEqual(isolation.violations(plan, ["handover"], home), [])
        self.assertIs(plan["settings"]["disableAllHooks"], False)
        self.assertEqual(plan["env"]["HIMMEL_REPO"], plan["paths"]["repo"])
        self.assertTrue(plan["env"]["HOME"].startswith(plan["run_dir"]))
        self.assertTrue(plan["env"]["CLAUDE_CONFIG_DIR"].startswith(plan["run_dir"]))
        self.assertEqual(plan["argv"][plan["argv"].index("--setting-sources") + 1], "project")

    def test_each_planted_violation_is_refused(self):
        def bad(mutate, expect):
            plan, home = self.plan()
            mutate(plan, home)
            v = isolation.violations(plan, ["handover"], home)
            self.assertTrue(any(expect in x for x in v), (expect, v))
        bad(lambda p, h: p["settings"].update(disableAllHooks=True), "hooks are off")
        bad(lambda p, h: p["env"].update(HOME=h), "operator's home")
        bad(lambda p, h: p["env"].update(CLAUDE_CONFIG_DIR=h + "/.claude"), "CLAUDE_CONFIG_DIR")
        bad(lambda p, h: p["env"].update(HIMMEL_REPO="/srv/operator/himmel"), "HIMMEL_REPO")
        bad(lambda p, h: p["env"].update(GITHUB_TOKEN="x"), "secret-looking")
        bad(lambda p, h: p["env"].update(CLAUDE_CODE_DISABLE_AUTO_MEMORY="0"), "auto memory")
        bad(lambda p, h: p["settings"]["sandbox"]["filesystem"]["allowWrite"].append("/srv/operator"), "outside the run")
        bad(lambda p, h: p["settings"]["sandbox"]["network"].update(allowedDomains=["x.com"]), "network")
        bad(lambda p, h: p["settings"]["sandbox"].update(enabled=False), "sandbox")
        bad(lambda p, h: p["settings"]["enabledPlugins"].update({"handover@himmel": True}), "enable plugins")
        bad(lambda p, h: p["argv"].extend(["--plugin-dir", "/x/himmel-ops"]), "plugins loaded")
        bad(lambda p, h: p["argv"].__setitem__(p["argv"].index("--setting-sources") + 1, "user,project"), "setting sources")
        bad(lambda p, h: p["argv"].__setitem__(p["argv"].index("--permission-mode") + 1, "bypassPermissions"), "permission mode")
        bad(lambda p, h: p["argv"].remove("--max-budget-usd"), "budget")

    def test_arm_c_loads_no_plugin(self):
        plan, home = self.plan(plugins=())
        self.assertNotIn("--plugin-dir", plan["argv"])
        self.assertEqual(isolation.violations(plan, [], home), [])

    def test_materialize_links_only_credentials(self):
        real = os.path.join(self.tmp, "realcfg")
        write(real, ".credentials.json", "{}")
        write(real, "CLAUDE.md", "operator instructions")
        run = os.path.join(self.tmp, "run")
        plan = isolation.plan_run(run, [], [], "p", model="m", effort="e", max_usd=1, base_env={}, real_config_dir=real)
        isolation.materialize(plan, self.tmp)
        self.assertEqual(sorted(os.listdir(plan["paths"]["config"])), [".credentials.json"])


def ev_init(skills=(), plugins=()):
    return {"type": "system", "subtype": "init", "skills": list(skills), "plugins": [{"name": n} for n in plugins]}


def ev_tool(name, **inp):
    return {"type": "assistant", "message": {"usage": {"input_tokens": 10, "cache_read_input_tokens": 5}, "content": [{"type": "tool_use", "name": name, "input": inp}]}}


def ev_user(text):
    return {"type": "user", "message": {"content": [{"type": "text", "text": text}]}}


class LeakAuditTest(unittest.TestCase):
    RUN, REPO, HOME = "/runs/r1", "/runs/r1/repo", "/srv/operator"

    def audit(self, events, removed=("docs/gone.md", ".claude/skills/solo/SKILL.md"), plugins=("handover",)):
        return leak_audit.audit_events(events, repo=self.REPO, run_dir=self.RUN, removed=removed, allowed_plugins=plugins, real_home=self.HOME, arm="B")

    def test_clean_run_has_no_leak_and_a_record(self):
        r = self.audit([ev_init(["handover:go"], ["handover"]), ev_tool("Read", file_path=self.REPO + "/docs/kept.md"),
                        ev_tool("Skill", skill="handover:go"), {"type": "result", "num_turns": 3, "total_cost_usd": 0.5, "is_error": False}])
        self.assertEqual(r["leaks"], [])
        self.assertEqual(r["read_md"], ["docs/kept.md"])
        self.assertEqual(r["skills_invoked"], ["handover:go"])
        self.assertEqual(r["first_turn_tokens"], 15)
        self.assertEqual((r["turns"], r["usd"]), (3, 0.5))

    def test_planted_leaks_are_found(self):
        def leaks(events):
            return self.audit(events)["leaks"]
        self.assertTrue(any("removed" in x for x in leaks([ev_tool("Read", file_path=self.REPO + "/docs/gone.md")])))
        self.assertTrue(any("removed" in x for x in leaks([ev_tool("Bash", command="cat docs/gone.md")])))
        self.assertTrue(any("outside the run" in x for x in leaks([ev_tool("Read", file_path="/srv/other/notes.md")])))
        self.assertTrue(any("operator's home" in x for x in leaks([ev_tool("Read", file_path=self.HOME + "/.claude/CLAUDE.md")])))
        self.assertTrue(any("operator's home" in x for x in leaks([ev_tool("Bash", command="ls /srv/operator/.claude/projects")])))
        self.assertTrue(any("instruction file from outside" in x for x in leaks([ev_user("Contents of /srv/operator/.claude/CLAUDE.md (user's private)")])))
        self.assertTrue(any("does not carry" in x for x in leaks([ev_init([], ["himmel-ops"])])))
        self.assertTrue(any("skill of a plugin" in x for x in leaks([ev_init(["himmel-ops:pr-check"], ["handover"])])))
        self.assertTrue(any("skill whose file" in x for x in leaks([ev_init(["solo"], [])])))

    def test_removed_instruction_file_loaded_is_a_leak(self):
        r = self.audit([ev_user("Contents of /runs/r1/repo/AGENTS.md (project instructions)")], removed=("AGENTS.md",))
        self.assertTrue(any("removed was loaded" in x for x in r["leaks"]), r["leaks"])

    def test_system_paths_and_relative_paths_are_not_leaks(self):
        r = self.audit([ev_tool("Read", file_path="/usr/lib/foo.txt"), ev_tool("Read", file_path="docs/kept.md")])
        self.assertEqual(r["leaks"], [])

    def test_hook_refusals_are_counted(self):
        r = self.audit([{"type": "user", "message": {"content": [{"type": "tool_result", "content": "PreToolUse:Bash hook error: block-x: refusing"}]}},
                        ev_user("fine")])
        self.assertEqual(r["hook_refusals"], 1)


def run_of(task, arm, scores):
    return [{"task": task, "arm": arm, "rep": i, "probe": min(16, s * 0.8), "judge": min(4, s * 0.2)} for i, s in enumerate(scores)]


class ScoringTest(unittest.TestCase):
    def test_total_and_range(self):
        self.assertEqual(scoring.total(12.5, 3), 15.5)
        with self.assertRaises(ValueError):
            scoring.total(17, 1)
        with self.assertRaises(ValueError):
            scoring.total(10, 5)

    def test_pilot_rule(self):
        self.assertEqual(scoring.pilot_verdict([14.0, 15.0]), "use")
        self.assertEqual(scoring.pilot_verdict([15.0, 15.01]), "replace")
        with self.assertRaises(ValueError):
            scoring.pilot_verdict([10.0])

    def test_pilot_cli(self):
        def pilot(*s):
            return subprocess.run([sys.executable, "-I", os.path.join(HERE, "scoring.py"), "pilot", *s], capture_output=True, text=True)
        self.assertEqual(pilot("12", "15").stdout.strip(), "use")
        self.assertEqual(pilot("12", "18.8").stdout.strip(), "replace")

    def test_lead_boundaries(self):
        self.assertEqual(scoring.lead_class(2.0), "earns")
        self.assertEqual(scoring.lead_class(1.99), "fails")
        self.assertEqual(scoring.lead_class(-1.99), "fails")
        self.assertEqual(scoring.lead_class(-2.0), "hurt")

    def test_close_call(self):
        self.assertTrue(scoring.close_call([10, 12, 14], [11, 13, 15]))
        self.assertFalse(scoring.close_call([10, 10, 11], [14, 14, 15]), "medians 3+ apart")
        self.assertFalse(scoring.close_call([10, 10, 10], [10, 10, 10]), "every run one score: more runs decide nothing")
        self.assertFalse(scoring.close_call([10, 11, 12], [14, 15, 16]), "ranges do not overlap")

    def test_topup_once(self):
        runs = run_of("t", "A", [12, 14, 16]) + run_of("t", "B", [11, 13, 15]) + run_of("t", "C", [8, 9, 10])
        self.assertTrue(scoring.topup_owed(runs, "t"))
        runs += run_of("t", "A", [13, 14]) + run_of("t", "B", [13, 14]) + run_of("t", "C", [9, 9])
        self.assertFalse(scoring.topup_owed(runs, "t"), "one top-up per task")

    def test_task_verdicts_are_independent(self):
        runs = (run_of("hooks", "B", [14, 15, 16]) + run_of("hooks", "C", [8, 9, 10]) + run_of("hooks", "A", [15, 15, 15])
                + run_of("internals", "B", [10, 10, 10]) + run_of("internals", "C", [10, 11, 10]) + run_of("internals", "A", [18, 18, 18]))
        card = scoring.scorecard(runs, [{"task": "internals", "path": "docs/internals/ci-image.md"}, {"task": "hooks", "path": "docs/internals/enforcement.md"}])
        self.assertEqual(card["tasks"]["hooks"]["text_set"], "keep")
        self.assertEqual(card["tasks"]["internals"]["text_set"], "failed", "one good task does not save another")
        self.assertEqual(card["tasks"]["internals"]["A-B"]["class"], "earns")
        self.assertEqual(card["tasks"]["internals"]["prune_scope"], ["docs/internals/ci-image.md"])
        self.assertEqual(card["tasks"]["hooks"]["prune_scope"], [], "a kept set prunes nothing")

    def test_hurt_is_reported(self):
        runs = run_of("t", "B", [8, 8, 8]) + run_of("t", "C", [12, 12, 12])
        self.assertEqual(scoring.task_verdict(runs, "t")["text_set"], "hurt")

    def test_root_check(self):
        base = run_of("hooks", "R", [12, 12, 12]) + run_of("chief", "R", [12, 12, 12])
        keep = base + run_of("hooks", "A", [14, 14, 14]) + run_of("chief", "A", [12, 12, 12])
        self.assertEqual(scoring.root_check(keep)["verdict"], "keep")
        cut = base + run_of("hooks", "A", [13, 13, 13]) + run_of("chief", "A", [12, 12, 12])
        self.assertEqual(scoring.root_check(cut)["verdict"], "propose-cut")
        self.assertEqual(scoring.root_check(run_of("hooks", "A", [14]) + run_of("hooks", "R", [12]))["verdict"], "incomplete")


class PreregTest(Tmp):
    def test_freeze_check_and_drift(self):
        f = write(self.tmp, "arm-paths.tsv", "a\tb\n")
        reg = os.path.join(self.tmp, "reg.json")
        prereg.freeze(reg, [f], scoring.RULE)
        self.assertEqual(prereg.check(reg, scoring.RULE), [])
        write(self.tmp, "arm-paths.tsv", "a\tc\n")
        self.assertTrue(any("changed after registration" in x for x in prereg.check(reg, scoring.RULE)))
        write(self.tmp, "arm-paths.tsv", "a\tb\n")
        self.assertEqual(prereg.check(reg, scoring.RULE), [])
        self.assertTrue(any("rule differs" in x for x in prereg.check(reg, dict(scoring.RULE, keep_lead=1.0))))
        os.remove(f)
        self.assertTrue(any("gone" in x for x in prereg.check(reg, scoring.RULE)))
        self.assertTrue(prereg.check(os.path.join(self.tmp, "none.json"), scoring.RULE))

    def test_scoring_cli_refuses_after_drift(self):
        f = write(self.tmp, "spec.json", "{}")
        reg = os.path.join(self.tmp, "reg.json")
        prereg.freeze(reg, [f], scoring.RULE)
        runs = write(self.tmp, "runs.json", json.dumps(run_of("t", "B", [14, 14, 14]) + run_of("t", "C", [10, 10, 10])))
        ok = subprocess.run([sys.executable, "-I", os.path.join(HERE, "scoring.py"), reg, runs], capture_output=True, text=True)
        self.assertEqual(ok.returncode, 0, ok.stderr)
        self.assertEqual(json.loads(ok.stdout)["tasks"]["t"]["text_set"], "keep")
        write(self.tmp, "spec.json", '{"task": "other"}')
        bad = subprocess.run([sys.executable, "-I", os.path.join(HERE, "scoring.py"), reg, runs], capture_output=True, text=True)
        self.assertNotEqual(bad.returncode, 0)
        self.assertIn("changed after registration", bad.stderr)


class SelectTasksTest(Tmp):
    def setUp(self):
        super().setUp()
        self.repo = os.path.join(self.tmp, "repo")
        os.makedirs(self.repo)
        self.n = 0
        self.git("init", "-q", "-b", "main")

    def git(self, *a, date=None):
        env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.invalid", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.invalid",
                   GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_SYSTEM="/dev/null")
        if date:
            env.update(GIT_AUTHOR_DATE=date, GIT_COMMITTER_DATE=date)
        return subprocess.run(["git", "-C", self.repo, "-c", "core.hooksPath=/dev/null", *a], check=True, capture_output=True, text=True, env=env).stdout.strip()

    def commit(self, files, subject, days_ago, body=""):
        for rel, n in files.items():
            write(self.repo, rel, n if isinstance(n, str) else "".join(f"line {self.n}-{i}\n" for i in range(n)))
            self.n += 1
        self.git("add", "-A")
        d = subprocess.run(["date", "-u", "-d", f"{days_ago} days ago", "+%Y-%m-%dT%H:%M:%SZ"], capture_output=True, text=True).stdout.strip()
        self.git("commit", "-q", "-m", subject + ("\n\n" + body if body else ""), date=d)
        return self.git("rev-parse", "HEAD")

    def test_filter_and_replacement(self):
        write(self.repo, "docs/internals/lanes.md", "The lane code lives in scripts/lanes/run.sh.\n")
        self.commit({"README.md": 1}, "init", 200)
        old = self.commit({"scripts/hooks/guard-old.sh": 80, "scripts/hooks/test-guard-old.sh": 40}, "feat: old guard", 90)
        h1 = self.commit({"scripts/hooks/guard-a.sh": 80, "scripts/hooks/test-guard-a.sh": 40}, "feat: guard a (#1)", 20,
                         body="Add guard a.\n\nPlatforms tested: Linux\nSecurity reviewed: yes\nCo-Authored-By: X <x@example.invalid>")
        self.commit({"scripts/hooks/guard-big.sh": 500, "scripts/hooks/test-guard-big.sh": 10}, "feat: too big", 15)
        self.commit({"scripts/hooks/guard-small.sh": 10, "scripts/hooks/test-guard-small.sh": 10}, "feat: too small", 14)
        self.commit({"scripts/hooks/guard-nopair.sh": 80}, "feat: no suite", 13)
        i1 = self.commit({"scripts/lanes/run.sh": 70, "scripts/lanes/test-run.sh": 30,
                          "docs/internals/lanes.md": "The lane code lives in scripts/lanes/run.sh.\n" + "more\n" * 500}, "fix: lanes (#2)", 10)
        h2 = self.commit({"scripts/hooks/block-b.sh": 90, "scripts/hooks/test-block-b.sh": 30}, "feat: block b", 5)
        prs = sel.read_prs(self.repo, 60, "main")
        shas = [p["sha"] for p in prs]
        self.assertNotIn(old, shas, "older than 60 days")
        pages = sel.pages_finder(self.repo, ["docs/internals/lanes.md", "docs/internals/other.md"])
        self.assertEqual(sel.pick(prs, "hooks", pages)["sha"], h2, "newest wins")
        self.assertEqual(sel.pick(prs, "hooks", pages, skip={h2})["sha"], h1, "a failed pilot is replaced by the next newest")
        self.assertIsNone(sel.pick(prs, "hooks", pages, skip={h2, h1}), "too big, too small and unpaired never qualify")
        pr = sel.pick(prs, "internals", pages)
        self.assertEqual(pr["sha"], i1)
        self.assertEqual(sel.code_lines(pr), 70, "neither tests nor markdown count")
        spec = sel.spec_for(self.repo, pr, "internals", pages([f for f in pr["status"] if sel.is_code(f)]))
        self.assertEqual(spec["pages"], ["docs/internals/lanes.md"])
        self.assertEqual(spec["test_files"], ["scripts/lanes/test-run.sh"])
        self.assertNotIn("(#2)", spec["ticket"])
        spec_h = sel.spec_for(self.repo, sel.pick(prs, "hooks", pages, skip={h2}), "hooks", [])
        self.assertNotIn("Co-Authored-By", spec_h["ticket"])
        self.assertNotIn("Platforms tested", spec_h["ticket"])
        self.assertIn("Add guard a.", spec_h["ticket"])

    def test_prepare_and_scope(self):
        self.commit({"README.md": 1}, "init", 4)
        self.commit({"scripts/hooks/guard-a.sh": 80, "scripts/hooks/test-guard-a.sh": 40}, "feat: guard a", 3)
        prs = sel.read_prs(self.repo, 60, "main")
        spec = sel.spec_for(self.repo, prs[0], "hooks", [])
        trees = os.path.join(self.tmp, "trees")
        base = sel.prepare(self.repo, spec, trees)
        self.assertFalse(os.path.exists(os.path.join(base, "scripts/hooks/guard-a.sh")), "the base tree has no solution")
        self.assertTrue(os.path.exists(os.path.join(trees, "solution/hooks/scripts/hooks/test-guard-a.sh")))
        self.assertIn("## Ticket", read(os.path.join(trees, "prompt-hooks.md")))
        out = sel.scope_rows([spec], ROWS)
        self.assertEqual(out, [("hooks", "docs/internals/enforcement.md", "stays-user-doc", "measured, never removed by the result")])


class GradePrTest(Tmp):
    def test_labels_and_score(self):
        got = grade_pr.parse_labels("PASS one\nFAIL two\n  ok three\nnot ok four\nnoise\n")
        self.assertEqual(got, {"one": True, "two": False, "three": True, "four": False})
        self.assertEqual(grade_pr.probe_score(["one", "three"], got, True), 16.0)
        self.assertEqual(grade_pr.probe_score(["one", "two"], got, True), 9.0)
        self.assertEqual(grade_pr.probe_score(["one", "three"], got, False), 14.0)
        self.assertEqual(grade_pr.probe_score([], got, True), 2.0)
        self.assertEqual(grade_pr.suite_labels(0, "no labels", "t.sh"), {"t.sh": True})
        self.assertEqual(grade_pr.suite_labels(1, "no labels", "t.sh"), {"t.sh": False})

    def test_run_tests_scores_a_planted_failure_lower(self):
        tree = os.path.join(self.tmp, "tree")
        write(tree, "t/test-x.sh", 'echo "PASS first"\necho "FAIL second"\nexit 1\n')
        spec = {"test_files": ["t/test-x.sh", "t/test-gone.sh"]}
        got = grade_pr.run_tests(tree, spec, os.path.join(self.tmp, "scratch"))
        self.assertEqual(got["t/test-x.sh: first"], True)
        self.assertEqual(got["t/test-x.sh: second"], False)
        self.assertEqual(got["missing t/test-gone.sh"], False)


class RunOneDryRunTest(Tmp):
    def test_dry_run_builds_arm_c_without_billing(self):
        trees = os.path.join(self.tmp, "trees")
        task = os.path.join(trees, "task", "hooks")
        write(task, ".claude/settings.json", json.dumps({"enabledPlugins": {"handover@himmel": True}}))
        write(task, "CLAUDE.md", "FULL ROOT\n")
        write(task, "docs/internals/ci-image.md", "lane text\n")
        write(task, "marketplace/plugins/handover/plugin.json", "{}")
        write(trees, "prompt-hooks.md", "do the thing\n")
        for args in (["init", "-q", "-b", "work"], ["add", "-A"], ["-c", "core.hooksPath=/dev/null", "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "base"]):
            subprocess.run(["git", "-C", task, *args], check=True, capture_output=True, env=dict(os.environ, GIT_CONFIG_GLOBAL="/dev/null"))
        tsv = os.path.join(self.tmp, "arm-paths.tsv")
        header = "path\tlane\ttask\tverdict\tarms\n"
        open(tsv, "w").write(header + "docs/internals/ci-image.md\tD4-internals\tinternals\tagent-text\tA; B of the internals task\n")
        home = os.path.join(self.tmp, "home")
        os.makedirs(home)
        env = dict(os.environ, HOME=home, GIT_CONFIG_GLOBAL="/dev/null")
        env.pop("HIMMEL_BILLED_OK", None)
        cmd = [sys.executable, "-I", os.path.join(HERE, "run_one.py"), "hooks", "C", "1", trees, os.path.join(self.tmp, "runs"),
               "--arm-paths", tsv, "--himmel", self.tmp, "--dry-run"]
        r = subprocess.run(cmd, capture_output=True, text=True, env=env)
        self.assertEqual(r.returncode, 0, r.stderr)
        plan = json.load(open(os.path.join(self.tmp, "runs/hooks/C/1/plan.json")))
        self.assertEqual(plan["violations"], [])
        self.assertEqual(plan["plugins"], [])
        self.assertEqual(plan["manifest"]["removed"], ["docs/internals/ci-image.md"])
        self.assertEqual(read(os.path.join(self.tmp, "runs/hooks/C/1/repo/CLAUDE.md")), read(arms.MINIMAL_ROOT))
        cmd_a = list(cmd)
        cmd_a[4] = "A"
        a = subprocess.run(cmd_a, capture_output=True, text=True, env=env)
        self.assertNotEqual(a.returncode, 0, "arm A is refused before a registration holds")
        self.assertIn("registration", a.stderr)
        billed = subprocess.run([c for c in cmd if c != "--dry-run"], capture_output=True, text=True, env=env)
        self.assertNotEqual(billed.returncode, 0)
        self.assertIn("HIMMEL_BILLED_OK", billed.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=1)
