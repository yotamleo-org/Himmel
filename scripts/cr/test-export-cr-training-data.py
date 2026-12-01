#!/usr/bin/env python3
"""Unit tests for scripts/cr/export-cr-training-data.py."""

import importlib.util
import json
import os
import shutil
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
MOD_PATH = os.path.join(HERE, "export-cr-training-data.py")


def load_exporter():
    if not os.path.isfile(MOD_PATH):
        raise FileNotFoundError(f"Missing implementation: {MOD_PATH}")
    spec = importlib.util.spec_from_file_location("export_cr_training_data", MOD_PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


GIT_ENV_SCRUB_VARS = (
    "GIT_DIR",
    "GIT_WORK_TREE",
    "GIT_COMMON_DIR",
    "GIT_INDEX_FILE",
    "GIT_OBJECT_DIRECTORY",
    "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    "GIT_PREFIX",
    "GIT_IMPLICIT_WORK_TREE",
    "GIT_GRAFT_FILE",
    "GIT_REPLACE_REF_BASE",
    "GIT_SHALLOW_FILE",
    "GIT_CONFIG",
    "GIT_CONFIG_PARAMETERS",
    "GIT_CONFIG_COUNT",
)


def run_git(repo, *args):
    env = dict(os.environ)
    for k in GIT_ENV_SCRUB_VARS:
        env.pop(k, None)
    proc = subprocess.run(
        ["git", "-C", repo, "-c", "user.name=test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false", *args],
        capture_output=True,
        text=True,
        check=True,
        env=env,
    )
    return proc.stdout.strip()


class TestExportCrTrainingData(unittest.TestCase):
    def setUp(self):
        self.mod = load_exporter()
        self._tmp = tempfile.TemporaryDirectory(prefix="cr-export-test.")
        self.root = self._tmp.name
        self.repo = os.path.join(self.root, "repo")
        os.makedirs(os.path.join(self.repo, "scripts", "hooks"), exist_ok=True)
        run_git(self.repo, "init", "-q", "-b", "main")

        guard_v0 = os.path.join(self.repo, "scripts", "hooks", "guard_demo.py")
        with open(guard_v0, "w", encoding="utf-8") as fh:
            fh.write(
                '"""Guard demo module: fail-closed policy checker."""\n'
                "POLICY_MODE = 'strict'\n\n"
                "def check_access(user, role):\n"
                "    if not user:\n"
                "        return False\n"
                "    return role == 'admin'\n"
            )
        run_git(self.repo, "add", ".")
        run_git(self.repo, "commit", "-q", "-m", "initial base")
        self.base_sha = run_git(self.repo, "rev-parse", "HEAD")

        self.commits = []
        for idx in range(6):
            with open(guard_v0, "w", encoding="utf-8") as fh:
                fh.write(
                    '"""Guard demo module: fail-closed policy checker."""\n'
                    "POLICY_MODE = 'strict'\n\n"
                    "def check_access(user, role):\n"
                    "    if not user:\n"
                    "        return False\n"
                    f"    audit_tag = 'round_{idx}'\n"
                    "    return role in ('admin', 'operator') and bool(audit_tag)\n"
                )
            run_git(self.repo, "add", ".")
            run_git(self.repo, "commit", "-q", "-m", f"reviewed head {idx}")
            reviewed_sha = run_git(self.repo, "rev-parse", "HEAD")

            with open(guard_v0, "w", encoding="utf-8") as fh:
                fh.write(
                    '"""Guard demo module: fail-closed policy checker."""\n'
                    "POLICY_MODE = 'strict'\n\n"
                    "def check_access(user, role):\n"
                    "    if not user:\n"
                    "        return False\n"
                    f"    FUTURE_FIX_SENTINEL_{idx} = True\n"
                    "    return role == 'admin'\n"
                )
            run_git(self.repo, "add", ".")
            run_git(self.repo, "commit", "-q", "-m", f"post-review fix {idx}")
            fix_sha = run_git(self.repo, "rev-parse", "HEAD")
            self.commits.append((reviewed_sha, fix_sha))

        self.bench_dir = os.path.join(self.root, "bench")
        os.makedirs(os.path.join(self.bench_dir, "key"), exist_ok=True)
        os.makedirs(os.path.join(self.bench_dir, "fixtures"), exist_ok=True)
        self.frozen_sha = self.commits[5][0]
        self.seeds_path = os.path.join(self.bench_dir, "key", "seeds.json")
        with open(self.seeds_path, "w", encoding="utf-8") as fh:
            json.dump(
                {
                    "canary": "rpk-canary-demo-secret",
                    "cases": {
                        "case-01": {
                            "base": self.frozen_sha,
                            "kind": "seeded",
                            "pair": "demo-a",
                            "split": "sealed",
                            "defects": [{"id": "d1", "class": "logic", "file": "scripts/hooks/guard_demo.py", "line": 7}],
                        }
                    },
                },
                fh,
            )
        with open(os.path.join(self.bench_dir, "fixtures", "case-01.patch"), "w", encoding="utf-8") as fh:
            fh.write(
                "diff --git a/scripts/hooks/guard_demo.py b/scripts/hooks/guard_demo.py\n"
                "--- a/scripts/hooks/guard_demo.py\n"
                "+++ b/scripts/hooks/guard_demo.py\n"
                "@@ -1,3 +1,4 @@\n"
                "+FROZEN_BENCHMARK_UNIQUE_PATCH_LINE = 999\n"
            )

        self.kf_path = os.path.join(self.root, "known-findings.json")
        with open(self.kf_path, "w", encoding="utf-8") as fh:
            json.dump(
                {
                    "classes": [
                        {
                            "id": "demo-rebuttal",
                            "kind": "rebuttal",
                            "rung": "advisory",
                            "globs": ["scripts/**/*.py"],
                            "match": "operator role is intentional",
                            "canonical": "Operator role access is part of the documented contract.",
                        }
                    ]
                },
                fh,
            )

    def tearDown(self):
        self._tmp.cleanup()

    def test_context_reconstruction_no_future_fix_leak_and_rationale_tiers(self):
        ledger_path = os.path.join(self.root, "ledger.jsonl")
        rev0, _ = self.commits[0]
        rev1, _ = self.commits[1]
        rev2, _ = self.commits[2]
        rev3, _ = self.commits[3]
        rev4, _ = self.commits[4]

        ledger_rows = [
            {
                "kind": "round-scope",
                "ts": "2026-10-01T10:00:00Z",
                "branch": "feat/PROJ-100-alpha",
                "head": rev0,
                "base_sha": self.base_sha,
                "round": 1,
            },
            {
                "kind": "finding",
                "ts": "2026-10-01T10:01:00Z",
                "branch": "feat/PROJ-100-alpha",
                "head": rev0,
                "model": "codex",
                "finding_id": "codex-1",
                "severity": "imp",
                "file": "scripts/hooks/guard_demo.py",
                "line": 7,
                "verdict": "agreed",
                "text": "- [codex-1]: Widening role check to operator grants unintended access when strict mode is active. [scripts/hooks/guard_demo.py:7]",
            },
            {
                "kind": "amend",
                "ts": "2026-10-01T10:05:00Z",
                "branch": "feat/PROJ-100-alpha",
                "target_head": rev0,
                "finding_id": "codex-1",
                "set": {"verdict": "agreed", "reason": "real privilege widening: operator must not pass strict check"},
            },
            {
                "kind": "amend",
                "ts": "2026-10-01T10:20:00Z",
                "branch": "feat/PROJ-100-alpha",
                "target_head": rev0,
                "finding_id": "codex-1",
                "reason": "Promoted from agreed: no re-raise at clean round head deadbeef",
                "set": {"verdict": "fixed"},
            },
            {
                "kind": "finding",
                "ts": "2026-10-02T10:00:00Z",
                "branch": "feat/PROJ-101-beta",
                "head": rev1,
                "model": "codex",
                "finding_id": "codex-2",
                "severity": "sug",
                "file": "scripts/hooks/guard_demo.py",
                "line": 7,
                "verdict": "disproved",
                "text": "- [codex-2]: Shared re-raise claim about audit_tag variable naming style. [scripts/hooks/guard_demo.py:7]",
            },
            {
                "kind": "amend",
                "ts": "2026-10-02T10:02:00Z",
                "branch": "feat/PROJ-101-beta",
                "target_head": rev1,
                "finding_id": "codex-2",
                "set": {"verdict": "disproved", "reason": "intent-blind: audit_tag naming matches module convention"},
            },
            {
                "kind": "finding",
                "ts": "2026-10-03T10:00:00Z",
                "branch": "feat/PROJ-102-gamma",
                "head": rev2,
                "model": "claude",
                "finding_id": "claude-1",
                "severity": "imp",
                "file": "scripts/hooks/guard_demo.py",
                "line": 7,
                "verdict": "fixed",
                "reason": "adjudicated by /pr-check step 4.5",
                "text": "- [claude-1]: Boilerplate-only row without substantive explanation. [scripts/hooks/guard_demo.py:7]",
            },
            {
                "kind": "finding",
                "ts": "2026-10-04T10:00:00Z",
                "branch": "feat/PROJ-103-delta",
                "head": rev3,
                "model": "codex",
                "finding_id": "codex-9",
                "severity": "sug",
                "file": "scripts/hooks/guard_demo.py",
                "line": 7,
                "verdict": "disproved",
                "reason": "wrong-claim: bool(audit_tag) is always True for non-empty string literal",
                "text": "- [codex-9]: Shared re-raise claim about audit_tag variable naming style. [scripts/hooks/guard_demo.py:7]",
            },
            {
                "kind": "finding",
                "ts": "2026-10-05T10:00:00Z",
                "branch": "feat/PROJ-104-epsilon",
                "head": rev4,
                "model": "codex",
                "finding_id": "codex-4",
                "severity": "crit",
                "file": "scripts/hooks/guard_demo.py",
                "line": 7,
                "verdict": "fixed",
                "reason": "confirmed privilege escalation when operator role bypasses admin gate",
                "text": "- [codex-4]: Operator role bypasses admin check in check_access. [scripts/hooks/guard_demo.py:7]",
            },
            {
                "kind": "finding",
                "ts": "2026-10-05T11:00:00Z",
                "branch": "feat/PROJ-105-frozen",
                "head": self.frozen_sha,
                "model": "codex",
                "finding_id": "codex-5",
                "severity": "imp",
                "file": "scripts/hooks/guard_demo.py",
                "line": 7,
                "verdict": "fixed",
                "reason": "real defect on frozen commit",
                "text": "- [codex-5]: Should be excluded by frozen benchmark SHA check. [scripts/hooks/guard_demo.py:7]",
            },
            {
                "kind": "finding",
                "ts": "2026-10-05T12:00:00Z",
                "branch": "feat/PROJ-106-forbidden",
                "head": rev4,
                "model": "codex",
                "finding_id": "codex-6",
                "severity": "imp",
                "file": "handovers/private-note.md",
                "line": 1,
                "verdict": "disproved",
                "reason": "outside repo scope",
                "text": "- [codex-6]: Forbidden handover path must never be exported. [handovers/private-note.md:1]",
            },
        ]
        with open(ledger_path, "w", encoding="utf-8") as fh:
            for r in ledger_rows:
                fh.write(json.dumps(r) + "\n")

        out_dir = os.path.join(self.root, "out")
        manifest = self.mod.export_dataset(
            repo=self.repo,
            ledger_path=ledger_path,
            seeds_key_path=self.seeds_path,
            known_findings_path=self.kf_path,
            out_dir=out_dir,
            run_gitleaks=False,
        )

        self.assertEqual(manifest["excluded_benchmark_overlap"], 1)
        self.assertGreaterEqual(manifest["excluded_non_repo_path"], 1)

        all_rows = []
        for split_name in ("train", "val", "test_pr"):
            p = os.path.join(out_dir, f"{split_name}.jsonl")
            if os.path.isfile(p):
                with open(p, encoding="utf-8") as fh:
                    all_rows.extend(json.loads(ln) for ln in fh if ln.strip())

        by_fid = {r["finding_id"]: r for r in all_rows}
        self.assertNotIn("codex-5", by_fid)
        self.assertNotIn("codex-6", by_fid)

        r1 = by_fid["codex-1"]
        self.assertEqual(r1["label_tier"], "real_defect")
        self.assertTrue(r1["rationale_backed"])
        self.assertEqual(r1["label"], 1)
        self.assertIn("def check_access", r1["surrounding_context"])
        self.assertIn("POLICY_MODE", r1["surrounding_context"])
        self.assertNotIn("FUTURE_FIX_SENTINEL", r1["surrounding_context"])
        self.assertNotIn("FUTURE_FIX_SENTINEL", r1["diff_hunk"])
        self.assertNotIn("[codex-1]", r1["claim_text"])

        self.assertFalse(by_fid["claude-1"]["rationale_backed"])
        self.assertEqual(by_fid["claude-1"]["label_tier"], "boilerplate_agreed_blocking")

        self.assertEqual(by_fid["codex-2"]["group_id"], by_fid["codex-9"]["group_id"])
        self.assertEqual(by_fid["codex-2"]["split"], by_fid["codex-9"]["split"])

        colab_rows = []
        for split_name in ("train", "val", "test_pr"):
            cp = os.path.join(out_dir, "colab_export", f"{split_name}.jsonl")
            if os.path.isfile(cp):
                with open(cp, encoding="utf-8") as fh:
                    colab_rows.extend(json.loads(ln) for ln in fh if ln.strip())

        self.assertTrue(len(colab_rows) > 0)
        for crow in colab_rows:
            self.assertNotIn("critic_model", crow)
            self.assertNotIn("severity", crow)
            self.assertNotIn("reason", crow)
            self.assertNotIn("branch", crow)
            self.assertTrue(crow["file_path"].startswith("scripts/"))

    @unittest.skipUnless(shutil.which("gitleaks"), "gitleaks not on PATH")
    def test_gitleaks_scan_ignores_inline_allow_comment(self):
        staged = os.path.join(self.root, "staged-allow")
        os.makedirs(staged)
        fixture = "ghp_" + "x7Kq2mVn9TzRb4LpWc8JdYf3HsGa6UeN1oQi"
        marker = "gitleaks" + ":allow"
        row = {"diff_hunk": f'token = "{fixture}"', "claim": f"see {marker}"}
        with open(os.path.join(staged, "train.jsonl"), "w", encoding="utf-8") as fh:
            fh.write(json.dumps(row) + "\n")
        with self.assertRaises(self.mod.ExportError):
            self.mod.run_gitleaks_check(staged)

    def test_allowlist_rejects_doubly_prefixed_path(self):
        self.assertTrue(self.mod.is_allowed_himmel_code_path("scripts/foo.sh"))
        self.assertFalse(self.mod.is_allowed_himmel_code_path("a/scripts/foo.sh"))

    def test_resolve_commits_accepts_head_and_fails_closed_on_git_error(self):
        head = run_git(self.repo, "rev-parse", "HEAD")
        self.assertEqual(self.mod.batch_resolve_commits(self.repo, ["HEAD"]).get("HEAD"), head)
        with self.assertRaises(self.mod.ExportError):
            self.mod.batch_resolve_commits(os.path.join(self.root, "no-such-repo"), ["HEAD"])


if __name__ == "__main__":
    unittest.main()
