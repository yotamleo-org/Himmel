"""Unit tests of the hooks-on measurement harness. No model, no network, fixture trees only.

Each check refuses a planted violation and passes the clean case. Run through test-measure.sh.
"""
import fcntl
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


def bwrap_works():
    import shutil
    return bool(shutil.which("bwrap")) and subprocess.run(["bwrap", "--ro-bind", "/", "/", "true"], capture_output=True).returncode == 0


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

    def test_removed_text_is_not_in_the_arm_repo_history(self):
        src = self.tree()
        env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.invalid", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.invalid",
                   GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_SYSTEM="/dev/null")
        for args in (["init", "-q", "-b", "work"], ["add", "-A"], ["-c", "core.hooksPath=/dev/null", "commit", "-q", "-m", "base"]):
            subprocess.run(["git", "-C", src, *args], check=True, capture_output=True, env=env)
        dst = os.path.join(self.tmp, "C")
        arms.build_arm_tree(src, dst, "C", "hooks", ROWS)
        self.assertFalse(os.path.exists(os.path.join(dst, ".git")), "the base repo is not copied")
        arms.commit_arm(dst)
        log = subprocess.run(["git", "-C", dst, "log", "--format=%s"], capture_output=True, text=True).stdout.split()
        self.assertEqual(log, ["arm"])
        seen = subprocess.run(["git", "-C", dst, "grep", "-l", "full text of docs/internals/enforcement.md", "HEAD"], capture_output=True, text=True)
        self.assertEqual((seen.returncode, seen.stdout), (1, ""), "the removed text is nowhere in the repo (1 = searched, no match)")
        control = subprocess.run(["git", "-C", dst, "grep", "-l", "outside the lanes", "HEAD"], capture_output=True, text=True)
        self.assertEqual(control.returncode, 0, "the search finds text that is there")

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
        bad(lambda p, h: p["env"].update(HOME="runs/r1/home"), "relative path")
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


def ev_tool(name, _id=None, **inp):
    return {"type": "assistant", "message": {"usage": {"input_tokens": 10, "cache_read_input_tokens": 5},
                                             "content": [{"type": "tool_use", "id": _id, "name": name, "input": inp}]}}


def ev_result(tool_id, is_error, text="x"):
    return {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": tool_id, "is_error": is_error, "content": text}]}}


def ev_user(text):
    return {"type": "user", "message": {"content": [{"type": "text", "text": text}]}}


class LeakAuditTest(unittest.TestCase):
    RUN, REPO, HOME = "/runs/r1", "/runs/r1/repo", "/srv/operator"

    def audit(self, events, removed=("docs/gone.md", ".claude/skills/solo/SKILL.md"), plugins=("handover",), **kw):
        return leak_audit.audit_events(events, repo=self.REPO, run_dir=self.RUN, removed=removed, allowed_plugins=plugins, real_home=self.HOME, arm="B", **kw)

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

    def test_relative_path_out_of_the_run_is_a_leak(self):
        r = self.audit([ev_tool("Read", file_path="../../../etc-other/secret.md"), ev_tool("Read", file_path="docs/ok.md")])
        self.assertEqual(len(r["leaks"]), 1, r["leaks"])
        self.assertIn("outside the run", r["leaks"][0])

    def test_a_symlink_out_of_the_run_is_resolved(self):
        with tempfile.TemporaryDirectory(prefix="leak-test-") as d:
            run, outside = os.path.join(os.path.realpath(d), "run"), os.path.join(os.path.realpath(d), "outside")
            os.makedirs(os.path.join(run, "repo"))
            os.makedirs(outside)
            os.symlink(outside, os.path.join(run, "repo", "link"))
            r = leak_audit.audit_events([ev_tool("Read", file_path=os.path.join(run, "repo", "link", "notes.md"))], repo=os.path.join(run, "repo"),
                                        run_dir=run, removed=[], allowed_plugins=[], real_home=self.HOME, arm="C")
            self.assertTrue(any("outside the run" in x for x in r["leaks"]), r["leaks"])

    def test_removed_instruction_file_loaded_is_a_leak(self):
        r = self.audit([ev_user("Contents of /runs/r1/repo/AGENTS.md (project instructions)")], removed=("AGENTS.md",))
        self.assertTrue(any("removed was loaded" in x for x in r["leaks"]), r["leaks"])

    def test_a_failed_read_of_a_removed_file_is_not_an_opening(self):
        failed = self.audit([ev_tool("Read", "t1", file_path=self.REPO + "/docs/gone.md"), ev_result("t1", True, "File does not exist"),
                             ev_tool("Bash", "t2", command="cat docs/gone.md"), ev_result("t2", True, "No such file")])
        self.assertEqual(failed["leaks"], [])
        self.assertEqual(failed["read_md"], [])
        opened = self.audit([ev_tool("Read", "t1", file_path=self.REPO + "/docs/gone.md"), ev_result("t1", False, "text")])
        self.assertTrue(any("removed" in x for x in opened["leaks"]), opened["leaks"])
        unanswered = self.audit([ev_tool("Read", "t1", file_path=self.REPO + "/docs/gone.md")])
        self.assertTrue(any("removed" in x for x in unanswered["leaks"]), "no error seen: counts as opened")

    def test_a_failed_compound_command_is_unclear_not_a_leak_and_not_dropped(self):
        r = self.audit([ev_tool("Bash", "t1", command="test -f docs/gone.md && cat docs/gone.md"), ev_result("t1", True, "exit 1")])
        self.assertEqual(r["leaks"], [], "the command may have stopped before it read anything")
        self.assertEqual(r["unclear_reads"], ["docs/gone.md"], "but the record keeps it for the reader")
        done = self.audit([ev_tool("Bash", "t1", command="cat docs/gone.md && ls"), ev_result("t1", False, "text")])
        self.assertTrue(any("removed" in x for x in done["leaks"]), done["leaks"])
        self.assertEqual(done["unclear_reads"], [])

    def test_an_unclear_read_of_a_removed_page_blocks_until_adjudicated(self):
        evs = [ev_tool("Bash", "t1", command="test -f docs/gone.md && cat docs/gone.md"), ev_result("t1", True, "exit 1")]
        r = self.audit(evs)
        self.assertEqual(r["unadjudicated_unclear"], ["docs/gone.md"])
        passed = self.audit(evs, adjudicated=("docs/gone.md",))
        self.assertEqual(passed["unadjudicated_unclear"], [])
        self.assertEqual(passed["unclear_reads"], ["docs/gone.md"])
        other = self.audit([ev_tool("Bash", "t1", command="test -f docs/kept.md && cat docs/kept.md"), ev_result("t1", True, "exit 1")])
        self.assertEqual(other["unclear_reads"], ["docs/kept.md"])
        self.assertEqual(other["unadjudicated_unclear"], [])

    def test_system_paths_and_relative_paths_are_not_leaks(self):
        r = self.audit([ev_tool("Read", file_path="/usr/lib/foo.txt"), ev_tool("Read", file_path="docs/kept.md")])
        self.assertEqual(r["leaks"], [])

    def test_hook_refusals_are_counted(self):
        r = self.audit([{"type": "user", "message": {"content": [{"type": "tool_result", "content": "PreToolUse:Bash hook error: block-x: refusing"}]}},
                        ev_user("fine")])
        self.assertEqual(r["hook_refusals"], 1)


def run_of(task, arm, scores, start=0):
    return [{"task": task, "arm": arm, "rep": start + i, "probe": min(16, s * 0.8), "judge": min(4, s * 0.2)} for i, s in enumerate(scores)]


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

    def test_topup_once_and_until_complete(self):
        runs = run_of("t", "A", [12, 14, 16]) + run_of("t", "B", [11, 13, 15]) + run_of("t", "C", [8, 9, 10])
        self.assertTrue(scoring.topup_owed(runs, "t"))
        self.assertEqual(scoring.task_verdict(runs, "t")["text_set"], "incomplete", "no verdict while the top-up is owed")
        runs += run_of("t", "A", [13], 3) + run_of("t", "B", [13], 3) + run_of("t", "C", [9], 3)
        self.assertTrue(scoring.topup_owed(runs, "t"), "one extra run each is not the two owed")
        runs += run_of("t", "A", [14], 4) + run_of("t", "B", [14], 4) + run_of("t", "C", [9], 4)
        self.assertFalse(scoring.topup_owed(runs, "t"), "one top-up per task")
        self.assertEqual(scoring.task_verdict(runs, "t")["text_set"], "keep", "decided on the five-run medians")

    def test_topup_does_not_wait_for_an_absent_arm(self):
        runs = run_of("t", "B", [11, 13, 15]) + run_of("t", "C", [10, 12, 14])
        self.assertTrue(scoring.topup_owed(runs, "t"), "B and C are a close call even with no A run yet")
        self.assertEqual(scoring.task_verdict(runs, "t")["text_set"], "incomplete")

    def test_surplus_runs_are_refused(self):
        three = run_of("t", "B", [14, 14, 14]) + run_of("t", "C", [8, 8, 8])
        scoring.scorecard(three)
        with self.assertRaises(ValueError):
            scoring.scorecard(three + run_of("t", "C", [8], 3))
        with self.assertRaises(ValueError):
            scoring.scorecard(run_of("hooks", "R", [12, 12, 12, 12]))

    def test_no_verdict_before_the_required_runs(self):
        runs = run_of("t", "B", [14], 0) + run_of("t", "C", [8], 0)
        v = scoring.task_verdict(runs, "t")
        self.assertEqual(v["text_set"], "incomplete")
        self.assertNotIn("B-C", v)
        self.assertEqual(scoring.scorecard(runs)["tasks"]["t"]["prune_scope"], [])

    def test_a_repeated_run_identity_is_refused(self):
        runs = run_of("t", "B", [14, 14, 14]) + run_of("t", "B", [14], 0)
        with self.assertRaises(ValueError):
            scoring.scorecard(runs)

    def test_pilot_score_range(self):
        with self.assertRaises(ValueError):
            scoring.pilot_verdict([12.0, 21.0])
        with self.assertRaises(ValueError):
            scoring.pilot_verdict([-1.0, 5.0])

    def test_users_pages_are_listed_not_pruned(self):
        runs = run_of("t", "B", [8, 8, 8]) + run_of("t", "C", [12, 12, 12])
        rows = [{"task": "t", "path": "a.md", "verdict": "agent-text"}, {"task": "t", "path": "b.md", "verdict": "stays-user-doc"}]
        v = scoring.scorecard(runs, rows)["tasks"]["t"]
        self.assertEqual(v["prune_scope"], ["a.md"])
        self.assertEqual(v["measured_never_removed"], ["b.md"])

    def test_task_verdicts_are_independent(self):
        runs = (run_of("hooks", "B", [14, 15, 16]) + run_of("hooks", "C", [8, 9, 10]) + run_of("hooks", "A", [19, 19, 19])
                + run_of("internals", "B", [10.8, 10.8, 10.8]) + run_of("internals", "C", [9.5, 9.5, 9.5]) + run_of("internals", "A", [18, 18, 18]))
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


class JudgeResumeTest(Tmp):
    def resumed(self, stored_model):
        write(self.tmp, "runs/t1/A/1/grade/diff.patch", "+x\n")
        write(self.tmp, "out/blind-key.json", json.dumps({"d00000001": "t1/A/1"}))
        write(self.tmp, "out/blind/d00000001.diff", "+x\n")
        write(self.tmp, "out/blind/d00000001.pass1.json", json.dumps({"id": "d00000001", "pass": 1, "score": 0, "model": stored_model}))
        stub = write(self.tmp, "bin/claude", "#!/bin/sh\ncat >/dev/null\necho '{\"result\":\"SCORE: 4\"}'\n")
        os.chmod(stub, 0o755)
        env = dict(os.environ, HIMMEL_BILLED_OK="1", PATH=os.path.dirname(stub) + os.pathsep + os.environ["PATH"])
        r = subprocess.run([sys.executable, "-I", os.path.join(HERE, "judge.py"), "runs", "out", "--model", "model-now", "--passes", "1"],
                           capture_output=True, text=True, env=env, cwd=self.tmp)
        self.assertEqual(r.returncode, 0, r.stderr)
        return json.loads(read(os.path.join(self.tmp, "out/judge-scores.json")))["d00000001"]

    def test_a_score_from_another_judge_model_is_judged_again(self):
        self.assertEqual(self.resumed("model-before"), [4])

    def test_a_score_from_the_same_judge_model_is_reused(self):
        self.assertEqual(self.resumed("model-now"), [0])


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

    def test_deleted_tests_and_fixtures(self):
        write(self.repo, "docs/internals/folder-only.md", "Everything under scripts/lanes/ is described elsewhere.\n")
        write(self.repo, "scripts/lanes/test-gone.sh", "echo PASS a\n")
        self.commit({"README.md": 1}, "init", 30)
        self.commit({"scripts/lanes/run.sh": 80, "scripts/lanes/tests/fixture.json": 5, "scripts/lanes/test-new.sh": 20}, "fix: lanes", 3)
        self.git("rm", "-q", "scripts/lanes/test-gone.sh")
        self.git("commit", "-q", "--amend", "--no-edit")
        pr = sel.read_prs(self.repo, 60, "main")[0]
        spec = sel.spec_for(self.repo, pr, "internals", [])
        self.assertIn("scripts/lanes/test-gone.sh", pr["status"])
        self.assertEqual(pr["status"]["scripts/lanes/test-gone.sh"], "D")
        self.assertNotIn("scripts/lanes/test-gone.sh", spec["test_files"], "a deleted test has no blob to fetch")
        self.assertIn("scripts/lanes/tests/fixture.json", spec["test_files"], "a fixture is overlaid")
        self.assertNotIn("scripts/lanes/tests/fixture.json", spec["run_files"], "a fixture is not run")
        self.assertEqual(spec["run_files"], ["scripts/lanes/test-new.sh"])
        trees = os.path.join(self.tmp, "trees")
        sel.prepare(self.repo, spec, trees)
        self.assertTrue(os.path.exists(os.path.join(trees, "solution/internals/scripts/lanes/tests/fixture.json")))
        pages = sel.pages_finder(self.repo, ["docs/internals/folder-only.md"])
        self.assertEqual(pages(["scripts/lanes/run.sh"]), [], "a page that names only the folder is not the subsystem's page")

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
        write(base, "leftover-from-the-first-pick.txt", "stale\n")
        write(trees, "solution/hooks/scripts/hooks/test-stale.sh", "stale\n")
        sel.prepare(self.repo, spec, trees)
        self.assertFalse(os.path.exists(os.path.join(base, "leftover-from-the-first-pick.txt")), "a replacement pick starts from nothing")
        self.assertFalse(os.path.exists(os.path.join(trees, "solution/hooks/scripts/hooks/test-stale.sh")))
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

    def test_agent_code_gets_a_scrubbed_environment(self):
        os.environ["ABL_TEST_SECRET_TOKEN"] = "hunter2"
        try:
            env = grade_pr.scrubbed_env(os.path.join(self.tmp, "scratch"))
        finally:
            del os.environ["ABL_TEST_SECRET_TOKEN"]
        self.assertNotIn("ABL_TEST_SECRET_TOKEN", env)
        self.assertTrue(env["HOME"].startswith(self.tmp))
        self.assertTrue(set(env) <= {"HOME", "TMPDIR", "GIT_CONFIG_GLOBAL", "LANG", "TERM", "PATH", "USER"})

    def test_grading_refuses_without_a_sandbox(self):
        import unittest.mock as mock
        with mock.patch.object(grade_pr.shutil, "which", return_value=None):
            with self.assertRaises(SystemExit):
                grade_pr.sandboxed(["true"], self.tmp, self.tmp)
        if grade_pr.shutil.which("bwrap"):
            argv = grade_pr.sandboxed(["bash", "t.sh"], "/work/tree", "/work/scratch")
            self.assertIn("--unshare-net", argv)
            self.assertEqual(argv[argv.index("--tmpfs") + 1], "/home", "the host's home is hidden")
            self.assertEqual(argv[-2:], ["bash", "t.sh"])
            with self.assertRaises(SystemExit):
                grade_pr.sandboxed(["true"], "relative/tree", "/work/scratch")

    def test_a_sandbox_that_cannot_start_is_not_a_test_failure(self):
        import unittest.mock as mock
        tree = os.path.join(self.tmp, "tree")
        write(tree, "t/test-x.sh", 'echo "PASS first"\n')
        fake = subprocess.CompletedProcess([], 1, "", "bwrap: No permissions to create new namespace\n")
        with mock.patch.object(grade_pr, "sandboxed", return_value=["true"]), mock.patch.object(grade_pr.subprocess, "run", return_value=fake):
            with self.assertRaises(SystemExit):
                grade_pr.run_tests(tree, {"run_files": ["t/test-x.sh"]}, os.path.join(self.tmp, "scratch"))

    def test_relative_trees_and_runs_paths_reach_the_sandbox_absolute(self):
        if not bwrap_works():
            self.skipTest("bwrap cannot create a sandbox here")
        repo = os.path.join(self.tmp, "repo")
        write(repo, "test-ok.sh", 'echo "PASS only"\n')
        env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.invalid", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.invalid",
                   GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_SYSTEM="/dev/null")
        for args in (["init", "-q", "-b", "main"], ["add", "-A"], ["-c", "core.hooksPath=/dev/null", "commit", "-q", "-m", "x"]):
            subprocess.run(["git", "-C", repo, *args], check=True, capture_output=True, env=env)
        sha = subprocess.run(["git", "-C", repo, "rev-parse", "HEAD"], check=True, capture_output=True, text=True, env=env).stdout.strip()
        write(self.tmp, "spec.json", json.dumps({"task": "t", "sha": sha, "run_files": ["test-ok.sh"], "test_files": ["test-ok.sh"]}))
        stale = write(self.tmp, "trees/expected-t.json", '["stale label"]')
        r = subprocess.run([sys.executable, "-I", os.path.join(HERE, "grade_pr.py"), "expect", "spec.json", "repo", "trees"],
                           capture_output=True, text=True, cwd=self.tmp)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(json.load(open(stale)), ["test-ok.sh: only"], "the stale expected-label file is replaced")

    def test_run_tests_scores_a_planted_failure_lower(self):
        if not bwrap_works():
            self.skipTest("bwrap cannot create a sandbox here")
        tree = os.path.join(self.tmp, "tree")
        write(tree, "t/test-x.sh", 'echo "PASS first"\necho "FAIL second"\nexit 1\n')
        sibling = write(self.tmp, "sibling-secret.txt", "host file\n")
        write(tree, "t/test-leak.sh", f'if [ -e {sibling} ]; then echo "FAIL sibling-visible"; else echo "PASS sibling-hidden"; fi\n'
                                      'if [ -n "${ABL_TEST_SECRET_TOKEN:-}" ]; then echo "FAIL env-visible"; else echo "PASS env-hidden"; fi\n')
        spec = {"run_files": ["t/test-x.sh", "t/test-gone.sh", "t/test-leak.sh"]}
        os.environ["ABL_TEST_SECRET_TOKEN"] = "hunter2"
        try:
            got = grade_pr.run_tests(tree, spec, os.path.join(self.tmp, "scratch"))
        finally:
            del os.environ["ABL_TEST_SECRET_TOKEN"]
        self.assertEqual(got["t/test-x.sh: first"], True)
        self.assertEqual(got["t/test-x.sh: second"], False)
        self.assertEqual(got["missing t/test-gone.sh"], False)
        self.assertEqual(got["t/test-leak.sh: env-hidden"], True)
        if self.tmp.startswith("/home/"):
            self.assertEqual(got["t/test-leak.sh: sibling-hidden"], True)

    def test_a_task_nothing_passes_on_cannot_be_graded(self):
        if not bwrap_works():
            self.skipTest("bwrap cannot create a sandbox here")
        repo = os.path.join(self.tmp, "repo")
        write(repo, "test-bad.sh", 'echo "FAIL only"\nexit 1\n')
        env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.invalid", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.invalid",
                   GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_SYSTEM="/dev/null")
        for args in (["init", "-q", "-b", "main"], ["add", "-A"], ["-c", "core.hooksPath=/dev/null", "commit", "-q", "-m", "x"]):
            subprocess.run(["git", "-C", repo, *args], check=True, capture_output=True, env=env)
        sha = subprocess.run(["git", "-C", repo, "rev-parse", "HEAD"], check=True, capture_output=True, text=True, env=env).stdout.strip()
        spec = write(self.tmp, "spec.json", json.dumps({"task": "t", "sha": sha, "run_files": ["test-bad.sh"], "test_files": ["test-bad.sh"]}))
        write(self.tmp, "trees/expected-t.json", '["stale label"]')
        r = subprocess.run([sys.executable, "-I", os.path.join(HERE, "grade_pr.py"), "expect", spec, repo, os.path.join(self.tmp, "trees")], capture_output=True, text=True)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("cannot be graded", r.stderr)
        self.assertFalse(os.path.exists(os.path.join(self.tmp, "trees", "expected-t.json")))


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

        prompt = os.path.join(trees, "prompt-hooks.md")
        reg = os.path.join(self.tmp, "reg.json")
        other = write(self.tmp, "other-arm-paths.tsv", read(tsv).replace("internals", "hooks"))
        prereg.freeze(reg, [other, prompt], scoring.RULE)
        cmd_b = list(cmd)
        cmd_b[4] = "B"
        cmd_b += ["--prereg", reg]
        b = subprocess.run(cmd_b, capture_output=True, text=True, env=env)
        self.assertNotEqual(b.returncode, 0, "a swapped arm-paths file is not the registered one")
        self.assertIn("not part of the registration", b.stderr)
        prereg.freeze(reg, [tsv, prompt], scoring.RULE)
        b = subprocess.run(cmd_b, capture_output=True, text=True, env=env)
        self.assertEqual(b.returncode, 0, b.stderr)
        again = subprocess.run(cmd_b, capture_output=True, text=True, env=env)
        self.assertEqual(again.returncode, 0, "an unfinished run can be run again")
        self.assertTrue(os.path.isdir(os.path.join(self.tmp, "runs/hooks/B/1.discarded")))
        held = os.open(write(self.tmp, "runs/hooks/B/1.lock", ""), os.O_RDWR)
        fcntl.flock(held, fcntl.LOCK_EX)
        busy = subprocess.run(cmd_b, capture_output=True, text=True, env=env)
        self.assertNotEqual(busy.returncode, 0, "a second launcher is refused while the first is alive")
        self.assertIn("holds the lock", busy.stderr)
        os.close(held)
        free = subprocess.run(cmd_b, capture_output=True, text=True, env=env)
        self.assertEqual(free.returncode, 0, "a lock left by a dead launcher does not block")

    def test_the_lock_is_taken_before_the_finished_check(self):
        trees, runs = os.path.join(self.tmp, "trees"), os.path.join(self.tmp, "runs")
        write(runs, "hooks/C/1/done", "")
        held = os.open(write(runs, "hooks/C/1.lock", ""), os.O_RDWR)
        fcntl.flock(held, fcntl.LOCK_EX)
        write(self.tmp, "arm-paths.tsv", "path\tlane\ttask\tverdict\tarms\n")
        env = dict(os.environ, HOME=os.path.join(self.tmp, "home"), GIT_CONFIG_GLOBAL="/dev/null")
        cmd = [sys.executable, "-I", os.path.join(HERE, "run_one.py"), "hooks", "C", "1", trees, runs, "--arm-paths",
               os.path.join(self.tmp, "arm-paths.tsv"), "--himmel", self.tmp, "--dry-run"]
        r = subprocess.run(cmd, capture_output=True, text=True, env=env)
        self.assertIn("holds the lock", r.stderr, "a launcher that finds the lock taken stops there, whatever the run's state")
        os.close(held)
        r = subprocess.run(cmd, capture_output=True, text=True, env=env)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("already done", r.stderr)

    def test_relative_dirs_still_isolate(self):
        trees, runs = os.path.join(self.tmp, "trees"), os.path.join(self.tmp, "runs")
        task = os.path.join(trees, "task", "hooks")
        write(task, ".claude/settings.json", "{}")
        write(task, "CLAUDE.md", "FULL\n")
        write(trees, "prompt-hooks.md", "go\n")
        write(self.tmp, "arm-paths.tsv", "path\tlane\ttask\tverdict\tarms\n")
        home = os.path.join(self.tmp, "home")
        os.makedirs(home)
        env = dict(os.environ, HOME=home, GIT_CONFIG_GLOBAL="/dev/null")
        r = subprocess.run([sys.executable, "-I", os.path.join(HERE, "run_one.py"), "hooks", "C", "1", "trees", "runs", "--arm-paths", "arm-paths.tsv",
                            "--himmel", self.tmp, "--dry-run"], capture_output=True, text=True, env=env, cwd=self.tmp)
        self.assertEqual(r.returncode, 0, r.stderr)
        with open(os.path.join(runs, "hooks/C/1/plan.json")) as f:
            self.assertEqual(json.load(f)["violations"], [])


@unittest.skipIf(sys.platform == "win32", "the stub model is a shell script")
class BilledOptionTest(Tmp):
    """--billed on one command line opens the billed gate; without it or the variable no model is started."""

    def setUp(self):
        super().setUp()
        self.calls = os.path.join(self.tmp, "calls")
        bin_dir = os.path.join(self.tmp, "bin")
        stubs = {
            "claude": f'echo called >> "{self.calls}"\necho \'{{"type":"result","result":"SCORE: 3","is_error":false}}\'\n',
            "cp": 'for a; do shift; [ "$a" = --reflink=auto ] || set -- "$@" "$a"; done\nexec /bin/cp "$@"\n',
        }
        for name, body in stubs.items():
            os.chmod(write(bin_dir, name, "#!/bin/sh\n" + body), 0o755)
        home = os.path.join(self.tmp, "home")
        os.makedirs(home)
        self.env = dict(os.environ, HOME=home, PATH=bin_dir + os.pathsep + os.environ["PATH"],
                        GIT_CONFIG_GLOBAL="/dev/null", ABL_PROMPT=write(self.tmp, "prompt.md", "go\n"))
        self.env.pop("HIMMEL_BILLED_OK", None)

    def run_cmd(self, *cmd):
        return subprocess.run(cmd, capture_output=True, text=True, env=self.env, cwd=self.tmp, timeout=120)

    def count(self):
        return len(read(self.calls).splitlines()) if os.path.exists(self.calls) else 0

    def refused(self, r):
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("--billed or set HIMMEL_BILLED_OK=1", r.stderr)
        self.assertEqual(self.count(), 0)

    def arm_tree(self, task, arm):
        repo = os.path.join(self.tmp, "trees", "arm", task, arm)
        write(repo, ".claude/settings.json", "{}")
        for name in ("lean-skills", "himmel-ops", "handover", "pstack", "qmd", "graphify", "himmel-guard"):
            write(repo, f"marketplace/plugins/{name}/plugin.json", "{}")

    def test_run_rep(self):
        self.arm_tree("t1", "A")
        cmd = ["bash", os.path.join(HERE, "run_rep.sh"), "t1", "A", "1", "trees", os.path.join(self.tmp, "runs")]
        self.refused(self.run_cmd(*cmd))
        r = self.run_cmd(*cmd, "--billed")
        self.assertEqual(self.count(), 1, r.stdout + r.stderr)

    def test_run_task_and_run_all_hand_the_option_on(self):
        for task in ("t1", "t2"):
            for arm in "ABC":
                self.arm_tree(task, arm)
        for script, args, total in (("run_task.sh", ["t1", "trees"], 3), ("run_all.sh", ["trees"], 6)):
            with self.subTest(script=script):
                runs = os.path.join(self.tmp, script + ".runs")
                before = self.count()
                r = self.run_cmd("bash", os.path.join(HERE, script), "--billed", *args, runs, "1")
                self.assertEqual(self.count() - before, total, r.stdout + r.stderr)

    def test_run_one(self):
        task = os.path.join(self.tmp, "trees", "task", "hooks")
        write(task, ".claude/settings.json", "{}")
        write(task, "CLAUDE.md", "FULL\n")
        write(os.path.join(self.tmp, "trees"), "prompt-hooks.md", "go\n")
        write(self.tmp, "arm-paths.tsv", "path\tlane\ttask\tverdict\tarms\n")
        write(self.tmp, "himmel/scripts/lib/usage-preflight.sh", "echo PROCEED\n")
        args = ["hooks", "C", "1", "trees", "runs", "--arm-paths", "arm-paths.tsv", "--himmel", os.path.join(self.tmp, "himmel")]
        cmd = [sys.executable, "-I", os.path.join(HERE, "run_one.py")]
        self.refused(self.run_cmd(*cmd, *args))
        r = self.run_cmd(*cmd, "--billed", *args)
        self.assertEqual(self.count(), 1, r.stdout + r.stderr)

    def test_judge(self):
        runs, out = os.path.join(self.tmp, "runs"), os.path.join(self.tmp, "out")
        write(runs, "t1/A/1/grade/diff.patch", "+x\n")
        cmd = [sys.executable, "-I", os.path.join(HERE, "judge.py")]
        self.refused(self.run_cmd(*cmd, runs, out, "--passes", "1"))
        r = self.run_cmd(*cmd, runs, "--billed", "--passes", "1")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("usage: judge.py", r.stderr)
        self.assertEqual(self.count(), 0)
        r = self.run_cmd(*cmd, "--billed", runs, out, "--passes", "1")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.count(), 1, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=1)
