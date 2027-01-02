#!/usr/bin/env python3
"""Unit tests for scripts/cr/export-cr-training-data.py."""

import contextlib
import importlib.util
import io
import json
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from threading import Barrier
import unittest
from unittest import mock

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


PUBLIC_URL = "https://github.com/yotamleo-org/Himmel.git"
AIZA = "AI" + "za" + "Sy" + "D3kQ7wX9mB2" + "vN4pL8tZc5R" + "hY6sJ1fG0aU"
HEXKEY = "9f8e7d6c" + "5b4a3f2e" + "1d0c9b8a" + "7f6e5d4c"
ALLOW_MARK = "gitleaks" + ":allow"
SENTINEL = "amber-hedgehog-sentinel-7731"

FAKE_GITLEAKS = """#!__PY__
import json, os, shutil, sys, time
CTL = __CTL__
argv = sys.argv[1:]
def opt(name):
    return argv[argv.index(name) + 1] if name in argv else None
src = opt("--source") or ""
if src.endswith("/claim-scan"):
    kind = "claim-scan"
elif src.endswith("/colab_export.uncertified"):
    kind = "bundle"
else:
    kind = "other"
cfg = {
    "claim-scan": {"rc": 1, "report": json.dumps([{"File": "{SRC}/control.txt", "RuleID": "github-pat"}])},
    "bundle": {"rc": 0, "report": "[]"},
}.get(kind, {"rc": 0})
path = os.path.join(CTL, kind + ".json")
if os.path.exists(path):
    with open(path) as fh:
        cfg.update(json.load(fh))
parent = os.path.dirname(src)
with open(os.path.join(CTL, "argv.jsonl"), "a") as fh:
    fh.write(json.dumps({"kind": kind, "argv": argv,
                         "uncertified_exists": os.path.isdir(os.path.join(parent, "colab_export.uncertified"))}) + "\\n")
if cfg.get("copy_source"):
    shutil.copytree(src, os.path.join(CTL, "copy-" + kind))
if cfg.get("sleep"):
    time.sleep(cfg["sleep"])
report_path = opt("--report-path")
if report_path and cfg.get("report") is not None:
    with open(report_path, "w") as fh:
        fh.write(cfg["report"].replace("{SRC}", src))
sys.stdout.write(cfg.get("stdout", ""))
sys.stderr.write(cfg.get("stderr", ""))
sys.exit(cfg.get("rc", 0))
"""

FAKE_GIT = """#!__PY__
import os, sys, time
args = sys.argv[1:]
if "rev-list" in args and "--glob=refs/himmel-public/*" in args:
    time.sleep(5)
os.execv(__REAL__, [__REAL__] + args)
"""


def run_git(repo, *args):
    env = dict(os.environ)
    for k in GIT_ENV_SCRUB_VARS:
        env.pop(k, None)
    env.update({"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"})
    proc = subprocess.run(
        ["git", "-C", repo, "-c", "user.name=test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false",
         "-c", f"core.hooksPath={os.devnull}", *args],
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
        with self.assertRaisesRegex(self.mod.ExportError, "secret scan unavailable"):
            self.mod.export_dataset(
                repo=self.repo,
                ledger_path=ledger_path,
                seeds_key_path=self.seeds_path,
                known_findings_path=self.kf_path,
                out_dir=out_dir,
                run_gitleaks=False,
            )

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

        self.assertEqual(sorted(os.listdir(out_dir)), ["test_pr.jsonl", "train.jsonl", "val.jsonl"])

    def test_public_citation_does_not_authorize_private_claim_export(self):
        sentinels = (
            "The amber hedgehog sleeps beside eleven blue lanterns.",
            "The violet otter counted nineteen silver pebbles.",
        )
        public_claim = "The guard allows the operator role despite strict policy."
        claims = (sentinels[0], public_claim + " " + sentinels[1], public_claim)
        ledger_path = os.path.join(self.root, "private-ledger.jsonl")
        with open(ledger_path, "w", encoding="utf-8") as fh:
            for idx, claim in enumerate(claims):
                fh.write(json.dumps({
                    "kind": "finding",
                    "head": self.commits[0][0],
                    "branch": "feat/PROJ-100-alpha",
                    "finding_id": f"codex-{idx + 1}",
                    "model": "codex",
                    "severity": "imp",
                    "verdict": "agreed",
                    "file": "scripts/hooks/guard_demo.py",
                    "line": 8,
                    "text": claim,
                    "public": True,
                    "reason": "The operator role passes even under strict policy.",
                }) + "\n")

        local_names = {f"{sp}.jsonl" for sp in ("train", "val", "test_pr")}
        for scan in (False, True):
            with self.subTest(run_gitleaks=scan):
                out_dir = os.path.join(self.root, f"private-claims-out-{scan}")
                remote_artifacts = []

                def scan_staging(directory, remote_artifacts=remote_artifacts):
                    for filename in os.listdir(directory):
                        with open(os.path.join(directory, filename), encoding="utf-8") as fh:
                            remote_artifacts.append(fh.read())

                stdout, stderr = io.StringIO(), io.StringIO()
                with mock.patch.object(self.mod, "run_gitleaks_check", scan_staging), \
                        contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                    expected = ("secret scan unavailable" if not scan
                                else "origin is not the public himmel repository")
                    with self.assertRaisesRegex(self.mod.ExportError, expected) as refusal:
                        self.mod.export_dataset(
                            repo=self.repo,
                            ledger_path=ledger_path,
                            seeds_key_path=self.seeds_path,
                            known_findings_path=self.kf_path,
                            out_dir=out_dir,
                            run_gitleaks=scan,
                        )
                    remote_artifacts.append(str(refusal.exception))
                remote_artifacts.extend((stdout.getvalue(), stderr.getvalue()))
                self.assertEqual(sorted(os.listdir(out_dir)), sorted(local_names))

                local_rows = []
                for name in sorted(local_names):
                    with open(os.path.join(out_dir, name), encoding="utf-8") as fh:
                        local_rows.extend(json.loads(line) for line in fh if line.strip())
                self.assertEqual({row["claim_text"] for row in local_rows}, set(claims))
                control = next(row for row in local_rows if row["claim_text"] == public_claim)
                self.assertEqual(control["label_tier"], "real_defect")
                self.assertIn("+    return role in ('admin', 'operator')", control["diff_hunk"])
                self.assertIn("POLICY_MODE = 'strict'", control["surrounding_context"])

                for directory, _, filenames in os.walk(out_dir):
                    for filename in filenames:
                        if directory == out_dir and filename in local_names:
                            continue
                        with open(os.path.join(directory, filename), encoding="utf-8") as fh:
                            remote_artifacts.append(fh.read())
                for sentinel in (*sentinels, public_claim):
                    with self.subTest(sentinel=sentinel):
                        self.assertTrue(all(sentinel not in text for text in remote_artifacts),
                                        "Unproven claim prose reached a remote artifact or diagnostic")

        proc = subprocess.run(
            [sys.executable, "-I", MOD_PATH, "--repo", self.repo, "--ledger", ledger_path,
             "--seeds-key", self.seeds_path, "--known-findings", self.kf_path,
             "--out-dir", os.path.join(self.root, "cli-claims-out"), "--no-gitleaks"],
            cwd=self.repo, capture_output=True, text=True, check=False,
        )
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(proc.stdout, "")
        self.assertIn("secret scan unavailable", proc.stderr)
        self.assertTrue(all(sentinel not in proc.stderr for sentinel in (*sentinels, public_claim)))

    def test_existing_output_directory_is_refused_without_mutation(self):
        ledger_path = os.path.join(self.root, "ledger.jsonl")
        with open(ledger_path, "w", encoding="utf-8") as fh:
            fh.write(json.dumps({
                "kind": "finding", "head": self.commits[0][0], "finding_id": "codex-1",
                "file": "scripts/hooks/guard_demo.py", "line": 8, "verdict": "agreed",
                "text": "The guard allows the operator role despite strict policy.",
            }) + "\n")
        out_dir = os.path.join(self.root, "stale-out")
        os.makedirs(os.path.join(out_dir, "colab_export"))
        for path in ("manifest.json", "colab_export/train.jsonl"):
            with open(os.path.join(out_dir, path), "w", encoding="utf-8") as fh:
                fh.write('{"stale": true}\n')

        with self.assertRaisesRegex(self.mod.ExportError, "fresh output directory"):
            self.mod.export_dataset(self.repo, ledger_path, self.seeds_path,
                                    self.kf_path, out_dir, run_gitleaks=False)
        self.assertEqual(sorted(os.listdir(out_dir)), ["colab_export", "manifest.json"])
        for path in ("manifest.json", "colab_export/train.jsonl"):
            with open(os.path.join(out_dir, path), encoding="utf-8") as fh:
                self.assertEqual(fh.read(), '{"stale": true}\n')

    def test_empty_ledger_can_publish_an_empty_bundle(self):
        ledger_path = os.path.join(self.root, "empty-ledger.jsonl")
        with open(ledger_path, "w", encoding="utf-8"):
            pass
        out_dir = os.path.join(self.root, "nested", "empty-out", "")
        manifest = self.mod.export_dataset(self.repo, ledger_path, self.seeds_path,
                                           self.kf_path, out_dir, run_gitleaks=False)
        self.assertEqual(manifest["exported_total"], 0)
        for split in ("train", "val", "test_pr"):
            with open(os.path.join(out_dir, "colab_export", f"{split}.jsonl"), encoding="utf-8") as fh:
                self.assertEqual(fh.read(), "")
        self.assertEqual(manifest["remote_records"], 0)
        self.assertNotIn("egress", manifest)
        self.assertNotIn("claim_scan", manifest)
        failing_eval = self._fake_eval("process.exit(2)")
        out2 = os.path.join(self.root, "empty-out-2")
        manifest2 = self.mod.export_dataset(self.repo, ledger_path, self.seeds_path, self.kf_path,
                                            out2, run_gitleaks=False, egress_eval=failing_eval)
        self.assertEqual(manifest2["remote_records"], 0)

    def test_local_output_is_private_with_permissive_umask(self):
        ledger_path = os.path.join(self.root, "permissions-ledger.jsonl")
        with open(ledger_path, "w", encoding="utf-8") as fh:
            fh.write(json.dumps({
                "kind": "finding", "head": self.commits[0][0], "finding_id": "codex-1",
                "file": "scripts/hooks/guard_demo.py", "line": 8, "verdict": "agreed",
                "text": "The guard allows the operator role despite strict policy.",
            }) + "\n")
        out_dir = os.path.join(self.root, "private-permissions")
        previous_umask = os.umask(0)
        try:
            with self.assertRaisesRegex(self.mod.ExportError, "secret scan unavailable"):
                self.mod.export_dataset(self.repo, ledger_path, self.seeds_path,
                                        self.kf_path, out_dir, run_gitleaks=False)
        finally:
            os.umask(previous_umask)
        for path in (out_dir, *(os.path.join(out_dir, f"{sp}.jsonl")
                                for sp in ("train", "val", "test_pr"))):
            self.assertEqual(os.stat(path).st_mode & 0o077, 0, path)

    def test_existing_artifacts_survive_invalid_inputs(self):
        for failure in ("missing-ledger", "malformed-seeds"):
            with self.subTest(failure=failure):
                out_dir = os.path.join(self.root, failure)
                os.makedirs(os.path.join(out_dir, "colab_export"))
                for path in ("manifest.json", "colab_export/train.jsonl"):
                    with open(os.path.join(out_dir, path), "w", encoding="utf-8") as fh:
                        fh.write('{"claim_text": "Old amber heron fixture prose."}\n')
                other_staging = os.path.join(out_dir, ".colab_export.other-run")
                os.makedirs(other_staging)
                other_file = os.path.join(other_staging, "train.jsonl")
                with open(other_file, "w", encoding="utf-8") as fh:
                    fh.write("other run fixture\n")
                ledger_path = os.path.join(self.root, f"{failure}.jsonl")
                seeds_path = self.seeds_path
                if failure == "malformed-seeds":
                    with open(ledger_path, "w", encoding="utf-8"):
                        pass
                    seeds_path = os.path.join(self.root, "invalid-seeds.json")
                    with open(seeds_path, "w", encoding="utf-8") as fh:
                        fh.write("{")
                with self.assertRaisesRegex(self.mod.ExportError, "fresh output directory"):
                    self.mod.export_dataset(self.repo, ledger_path, seeds_path,
                                            self.kf_path, out_dir, run_gitleaks=False)
                self.assertEqual(sorted(os.listdir(out_dir)),
                                 [".colab_export.other-run", "colab_export", "manifest.json"])
                for path in ("manifest.json", "colab_export/train.jsonl"):
                    with open(os.path.join(out_dir, path), encoding="utf-8") as fh:
                        self.assertEqual(fh.read(), '{"claim_text": "Old amber heron fixture prose."}\n')
                with open(other_file, encoding="utf-8") as fh:
                    self.assertEqual(fh.read(), "other run fixture\n")

    def test_scan_failure_and_interrupt_never_delete_or_certify(self):
        ledger_path = os.path.join(self.root, "empty-ledger.jsonl")
        with open(ledger_path, "w", encoding="utf-8"):
            pass
        for error in (self.mod.ExportError, KeyboardInterrupt, SystemExit):
            with self.subTest(error=error.__name__):
                out_dir = os.path.join(self.root, error.__name__)
                with mock.patch.object(self.mod, "run_gitleaks_check", side_effect=error("fixture stop")), \
                        mock.patch.object(self.mod.shutil, "rmtree", side_effect=AssertionError("deletion forbidden")), \
                        mock.patch.object(self.mod.os, "unlink", side_effect=AssertionError("deletion forbidden")):
                    with self.assertRaises(error):
                        self.mod.export_dataset(self.repo, ledger_path, self.seeds_path,
                                                self.kf_path, out_dir)
                self.assertFalse(os.path.exists(os.path.join(out_dir, "manifest.json")))
                for directory, _, filenames in os.walk(out_dir):
                    for filename in filenames:
                        with open(os.path.join(directory, filename), encoding="utf-8") as fh:
                            self.assertEqual(fh.read(), "")
                with self.assertRaisesRegex(self.mod.ExportError, "fresh output directory"):
                    self.mod.export_dataset(self.repo, ledger_path, self.seeds_path,
                                            self.kf_path, out_dir, run_gitleaks=False)

    def test_existing_output_links_are_preserved(self):
        out_dir = os.path.join(self.root, "linked-out")
        target = os.path.join(self.root, "other-output")
        os.makedirs(out_dir)
        os.makedirs(target)
        target_file = os.path.join(target, "train.jsonl")
        with open(target_file, "w", encoding="utf-8") as fh:
            fh.write("unrelated target fixture\n")
        os.symlink(target, os.path.join(out_dir, "colab_export"))
        manifest_path = os.path.join(out_dir, "manifest.json")
        with open(manifest_path, "w", encoding="utf-8") as fh:
            fh.write('{"gitleaks_verified": true}\n')
        with self.assertRaisesRegex(self.mod.ExportError, "fresh output directory"):
            self.mod.export_dataset(self.repo, os.path.join(self.root, "missing-ledger"),
                                    self.seeds_path, self.kf_path, out_dir)
        with open(manifest_path, encoding="utf-8") as fh:
            self.assertEqual(fh.read(), '{"gitleaks_verified": true}\n')
        self.assertTrue(os.path.isdir(target))
        self.assertTrue(os.path.islink(os.path.join(out_dir, "colab_export")))
        with open(target_file, encoding="utf-8") as fh:
            self.assertEqual(fh.read(), "unrelated target fixture\n")

    def test_input_output_overlap_is_rejected_before_any_mutation(self):
        cases = (
            ("ledger_path", "colab_export/ledger.jsonl", "direct"),
            ("seeds_key_path", "colab_export/seeds.json", "direct"),
            ("known_findings_path", "colab_export/known.json", "direct"),
            ("ledger_path", "manifest.json", "direct"),
            ("seeds_key_path", "train.jsonl", "direct"),
            ("known_findings_path", "val.jsonl", "direct"),
            ("ledger_path", "test_pr.jsonl", "direct"),
            ("ledger_path", "colab_export/ledger.jsonl", "input-symlink"),
            ("known_findings_path", "val.jsonl", "output-parent-symlink"),
            ("ledger_path", "train.jsonl", "output-symlink"),
            ("ledger_path", "test_pr.jsonl", "output-hardlink"),
            ("repo", "colab_export/repo", "direct"),
            ("repo", "colab_export/repo", "input-symlink"),
        )
        for idx, (field, destination, alias) in enumerate(cases):
            with self.subTest(field=field, destination=destination, alias=alias):
                case_dir = os.path.join(self.root, f"overlap-{idx}")
                out_dir = os.path.join(case_dir, "out")
                final = os.path.join(out_dir, "colab_export")
                os.makedirs(final)
                ledger_path = os.path.join(case_dir, "ledger.jsonl")
                with open(ledger_path, "w", encoding="utf-8") as fh:
                    fh.write("\n\n")
                args = dict(repo=self.repo, ledger_path=ledger_path,
                            seeds_key_path=self.seeds_path, known_findings_path=self.kf_path,
                            out_dir=out_dir, run_gitleaks=False)
                manifest = os.path.join(out_dir, "manifest.json")
                old_bundle = os.path.join(final, "old.jsonl")
                for path in (manifest, old_bundle):
                    with open(path, "w", encoding="utf-8") as fh:
                        fh.write('{"stale": true}\n')
                target = os.path.join(out_dir, destination)
                if field == "repo":
                    os.makedirs(target)
                    run_git(target, "init", "-q")
                    args[field] = target
                elif alias == "output-symlink":
                    os.symlink(args[field], target)
                elif alias == "output-hardlink":
                    os.link(args[field], target)
                else:
                    shutil.copyfile(args[field], target)
                    args[field] = target
                if alias == "input-symlink":
                    link = os.path.join(case_dir, "input-alias")
                    os.symlink(target, link, target_is_directory=field == "repo")
                    args[field] = link
                elif alias == "output-parent-symlink":
                    link = os.path.join(case_dir, "output-alias")
                    os.symlink(out_dir, link, target_is_directory=True)
                    args["out_dir"] = link
                protected = [args[key] for key in ("ledger_path", "seeds_key_path", "known_findings_path")]
                protected.extend((os.path.join(args["repo"], ".git", "HEAD"), manifest, old_bundle))
                before = {}
                for path in protected:
                    with open(path, "rb") as fh:
                        before[path] = fh.read()
                caught = None
                try:
                    self.mod.export_dataset(**args)
                except Exception as exc:
                    caught = exc
                for path, content in before.items():
                    self.assertTrue(os.path.isfile(path), f"protected fixture removed: {path}")
                    with open(path, "rb") as fh:
                        self.assertEqual(fh.read(), content)
                self.assertIsInstance(caught, self.mod.ExportError)
                self.assertIn("fresh output directory", str(caught))

    def test_adjacent_inputs_are_preserved(self):
        parent_dir = os.path.join(self.root, "adjacent")
        os.makedirs(parent_dir)
        out_dir = os.path.join(parent_dir, "fresh-out")
        ledger = os.path.join(parent_dir, "colab_export-ledger.jsonl")
        seeds = os.path.join(parent_dir, "train.jsonl.seeds")
        known = os.path.join(parent_dir, "manifest.json.rules")
        contents = {ledger: "\n\n", seeds: '{"canary": "adjacent-canary", "cases": {}}', known: '{"classes": []}'}
        for path, content in contents.items():
            with open(path, "w", encoding="utf-8") as fh:
                fh.write(content)
        result = self.mod.export_dataset(self.repo, ledger, seeds, known, out_dir, run_gitleaks=False)
        self.assertEqual(result["exported_total"], 0)
        self.assertTrue(os.path.isdir(os.path.join(out_dir, "colab_export")))
        for path, content in contents.items():
            with open(path, encoding="utf-8") as fh:
                self.assertEqual(fh.read(), content)

    def test_missing_ledger_does_not_delete_anything(self):
        out_dir = os.path.join(self.root, "missing-ledger-out")
        with mock.patch.object(self.mod.shutil, "rmtree", side_effect=AssertionError("deletion forbidden")), \
                mock.patch.object(self.mod.os, "unlink", side_effect=AssertionError("deletion forbidden")):
            with self.assertRaisesRegex(self.mod.ExportError, "CR ledger not found"):
                self.mod.export_dataset(self.repo, os.path.join(self.root, "absent-ledger"),
                                        self.seeds_path, self.kf_path, out_dir)
        self.assertFalse(os.path.exists(os.path.join(out_dir, "manifest.json")))

    def test_existing_output_paths_and_local_aliases_are_never_written(self):
        target = os.path.join(self.root, "unrelated.jsonl")
        with open(target, "w", encoding="utf-8") as fh:
            fh.write("unrelated fixture content\n")
        for kind in ("directory", "file", "symlink", "dangling-symlink", "split-symlink", "split-hardlink"):
            with self.subTest(kind=kind):
                out_dir = os.path.join(self.root, kind)
                if kind in ("directory", "split-symlink", "split-hardlink"):
                    os.mkdir(out_dir)
                    if kind == "split-symlink":
                        os.symlink(target, os.path.join(out_dir, "train.jsonl"))
                    elif kind == "split-hardlink":
                        os.link(target, os.path.join(out_dir, "train.jsonl"))
                elif kind == "file":
                    shutil.copyfile(target, out_dir)
                else:
                    os.symlink(target if kind == "symlink" else target + ".absent", out_dir)
                with self.assertRaisesRegex(self.mod.ExportError, "fresh output directory"):
                    self.mod.export_dataset(self.repo, target, self.seeds_path,
                                            self.kf_path, out_dir, run_gitleaks=False)
                with open(target, encoding="utf-8") as fh:
                    self.assertEqual(fh.read(), "unrelated fixture content\n")
                self.assertTrue(os.path.lexists(out_dir))

    def test_traversal_dependent_input_survives_existing_output_refusal(self):
        out_dir = os.path.join(self.root, "traversal-out")
        os.makedirs(os.path.join(out_dir, "colab_export"))
        ledger_path = os.path.join(out_dir, "colab_export", "..", "ledger.jsonl")
        with open(ledger_path, "w", encoding="utf-8") as fh:
            fh.write("\n")
        with self.assertRaisesRegex(self.mod.ExportError, "fresh output directory"):
            self.mod.export_dataset(self.repo, ledger_path, self.seeds_path,
                                    self.kf_path, out_dir, run_gitleaks=False)
        with open(ledger_path, encoding="utf-8") as fh:
            self.assertEqual(fh.read(), "\n")

    def test_only_one_export_can_claim_a_fresh_directory(self):
        ledger_path = os.path.join(self.root, "empty-ledger.jsonl")
        with open(ledger_path, "w", encoding="utf-8"):
            pass
        out_dir = os.path.join(self.root, "concurrent-out")
        start = Barrier(2)

        def export():
            start.wait(timeout=10)
            try:
                return self.mod.export_dataset(self.repo, ledger_path, self.seeds_path,
                                               self.kf_path, out_dir, run_gitleaks=False)
            except Exception as exc:
                return exc

        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(lambda _: export(), range(2)))
        self.assertEqual(sum(isinstance(result, dict) for result in results), 1)
        errors = [result for result in results if isinstance(result, Exception)]
        self.assertEqual(len(errors), 1)
        self.assertIsInstance(errors[0], self.mod.ExportError)
        self.assertIn("fresh output directory", str(errors[0]))
        with open(os.path.join(out_dir, "manifest.json"), encoding="utf-8") as fh:
            self.assertEqual(json.load(fh)["exported_total"], 0)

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

    def test_scrub_text_hides_a_long_app_token_whole(self):
        token = "ghs" + "_" + "a_b.c-" * 20 + "eeee"
        self.assertEqual(self.mod.scrub_text(f"sent {token} end"), "sent [REDACTED] end")
        self.assertEqual(self.mod.scrub_text("the ghs_ prefix of an app"), "the ghs_ prefix of an app")

    def test_allowlist_rejects_doubly_prefixed_path(self):
        self.assertTrue(self.mod.is_allowed_himmel_code_path("scripts/foo.sh"))
        self.assertFalse(self.mod.is_allowed_himmel_code_path("a/scripts/foo.sh"))

    def test_resolve_commits_accepts_head_and_fails_closed_on_git_error(self):
        head = run_git(self.repo, "rev-parse", "HEAD")
        self.assertEqual(self.mod.batch_resolve_commits(self.repo, ["HEAD"]).get("HEAD"), head)
        with self.assertRaises(self.mod.ExportError):
            self.mod.batch_resolve_commits(os.path.join(self.root, "no-such-repo"), ["HEAD"])
        short = subprocess.CompletedProcess([], 0, stdout=f"{head} commit\n", stderr="")
        with mock.patch.object(self.mod.subprocess, "run", return_value=short), \
                self.assertRaisesRegex(self.mod.ExportError, "answered 1 of 2 names"):
            self.mod.batch_resolve_commits(self.repo, ["HEAD", "main"])


    def _write_ledger(self, name, rows):
        path = os.path.join(self.root, name)
        with open(path, "w", encoding="utf-8") as fh:
            for row in rows:
                fh.write(json.dumps(row) + "\n")
        return path

    def _finding(self, fid, text, **extra):
        row = {
            "kind": "finding", "head": self.commits[0][0], "branch": "feat/PROJ-100-alpha",
            "finding_id": fid, "model": "codex", "severity": "imp", "verdict": "agreed",
            "file": "scripts/hooks/guard_demo.py", "line": 8, "text": text,
        }
        row.update(extra)
        return row

    def _local_rows(self, out_dir):
        rows = []
        for name in ("train", "val", "test_pr"):
            with open(os.path.join(out_dir, f"{name}.jsonl"), encoding="utf-8") as fh:
                rows.extend(json.loads(line) for line in fh if line.strip())
        return rows

    def _amend_home(self):
        home = os.path.join(self.root, "amend-home")
        os.makedirs(os.path.join(home, ".config", "himmel"), exist_ok=True)
        with open(os.path.join(home, ".config", "himmel", "go-hmac.key"), "w", encoding="utf-8") as fh:
            fh.write("ab" * 32 + "\n")
        return home

    def _signed_amend(self, home, target_head, fid, branch, **set_fields):
        row = {"kind": "amend", "branch": branch, "target_head": target_head, "finding_id": fid,
               "ts": "2026-10-02T10:00:00Z", "set": set_fields}
        auth = os.path.join(HERE, "ledger-amend-auth.js")
        proc = subprocess.run(
            ["node", "-e", "const r=JSON.parse(process.argv[2]);"
             "process.stdout.write(JSON.stringify(require(process.argv[1]).sign(r)))", auth, json.dumps(row)],
            capture_output=True, text=True, check=True, env={"HOME": home, "PATH": os.environ["PATH"]})
        return json.loads(proc.stdout)

    def _label_case(self, with_labels):
        home = self._amend_home()
        head, branch = self.commits[0][0], "feat/PROJ-100-alpha"
        rows = [self._finding("codex-1", "Claim 1: the operator role widens the strict check in check_access.",
                              head=head, branch=branch, ts="2026-10-01T10:00:00Z",
                              reason="confirmed the operator role passes the strict gate in claim 1")]
        if with_labels:
            rows.append(self._signed_amend(home, head, "codex-1", branch, verdict="disproved",
                                           reason_code="scope-creep"))
            rows.append(self._signed_amend(home, head, "codex-1", branch, increment="in"))
        self._publish(self.commits[5][0])
        out = self._out("labels")
        ledger = self._write_ledger("labels-ledger.jsonl", rows)
        self._export(ledger, out, env={"HOME": home})
        return self._local_rows(out), self._remote_rows(out)

    def test_ex1_signed_scope_creep_disproval_exports_reason_code_and_increment(self):
        local, remote = self._label_case(True)
        self.assertEqual([(r["reason_code"], r["in_increment"]) for r in local], [("scope-creep", True)])
        self.assertEqual([(r["reason_code"], r["in_increment"]) for r in remote], [("scope-creep", True)])

    def test_ex2_legacy_unstamped_row_exports_null_labels(self):
        local, remote = self._label_case(False)
        self.assertEqual([(r["reason_code"], r["in_increment"]) for r in local], [(None, None)])
        self.assertEqual([(r["reason_code"], r["in_increment"]) for r in remote], [(None, None)])

    def test_ex3_unsigned_lowering_amend_with_reason_code_is_ignored(self):
        home = self._amend_home()
        head, branch = self.commits[0][0], "feat/PROJ-100-alpha"
        rows = [
            self._finding("codex-1", "Claim 1: the operator role widens the strict check in check_access.",
                          head=head, branch=branch, ts="2026-10-01T10:00:00Z"),
            self._signed_amend(home, head, "codex-1", branch, increment="in"),
            {"kind": "amend", "branch": branch, "target_head": head, "finding_id": "codex-1",
             "ts": "2026-10-03T10:00:00Z", "set": {"verdict": "disproved", "reason_code": "scope-creep"}},
        ]
        self._publish(self.commits[5][0])
        out = self._out("unsigned")
        self._export(self._write_ledger("unsigned-ledger.jsonl", rows), out, env={"HOME": home})
        local = self._local_rows(out)
        self.assertEqual([(r["verdict"], r["reason_code"], r["in_increment"]) for r in local],
                         [("agreed", None, True)])

    def test_ex3_escaped_kind_amend_is_still_filtered(self):
        home = self._amend_home()
        head, branch = self.commits[0][0], "feat/PROJ-100-alpha"
        finding = os.path.join(self.root, "escaped-base.jsonl")
        signed = json.dumps(self._signed_amend(home, head, "codex-1", branch, increment="in"))
        with open(finding, "w", encoding="utf-8") as fh:
            fh.write(json.dumps(self._finding(
                "codex-1", "Claim 1: the operator role widens the strict check in check_access.",
                head=head, branch=branch, ts="2026-10-01T10:00:00Z")) + "\n")
            fh.write(signed.replace('"amend"', '"\\u0061mend"') + "\n")
            fh.write('{"kind": "\\u0061mend", "branch": "%s", "target_head": "%s", "finding_id": "codex-1", '
                     '"ts": "2026-10-03T10:00:00Z", "set": {"verdict": "disproved"}}\n' % (branch, head))
        self.assertNotIn('"amend"', open(finding, encoding="utf-8").read())
        self._publish(self.commits[5][0])
        out = self._out("escaped")
        self._export(finding, out, env={"HOME": home})
        self.assertEqual([r["verdict"] for r in self._local_rows(out)], ["agreed"])

    def test_missing_or_unusable_benchmark_key_fails_closed(self):
        ledger = self._write_ledger("key-ledger.jsonl", [])
        empty_key = os.path.join(self.root, "empty-key.json")
        with open(empty_key, "w", encoding="utf-8") as fh:
            fh.write('{"cases": {}}')
        broken_key = os.path.join(self.root, "broken-key.json")
        with open(broken_key, "w", encoding="utf-8") as fh:
            fh.write("{")
        keys = [("absent", os.path.join(self.root, "no-key.json")),
                ("empty", empty_key), ("broken", broken_key), ("none", None)]
        for label, body in (("non-string-canary", {"canary": {"x": 1}, "cases": {}}),
                            ("list-cases", {"canary": "key-canary", "cases": []})):
            path = os.path.join(self.root, f"{label}.json")
            with open(path, "w", encoding="utf-8") as fh:
                json.dump(body, fh)
            keys.append((label, path))
        for label, key in keys:
            with self.subTest(key=label):
                with self.assertRaisesRegex(self.mod.ExportError, "benchmark"):
                    self.mod.export_dataset(self.repo, ledger, key, self.kf_path,
                                            os.path.join(self.root, f"key-out-{label}"), run_gitleaks=False)

    def test_a_malformed_canary_fails_even_when_other_exclusions_exist(self):
        ledger = self._write_ledger("canary-ledger.jsonl", [])
        for label, canary in (("object", {"x": 1}), ("blank", "  "), ("number", 7)):
            path = os.path.join(self.root, f"canary-{label}.json")
            with open(path, "w", encoding="utf-8") as fh:
                json.dump({"canary": canary, "cases": {"c1": {"base": "a" * 40}}}, fh)
            with self.subTest(canary=label):
                with self.assertRaisesRegex(self.mod.ExportError, "canary"):
                    self.mod.export_dataset(self.repo, ledger, path, self.kf_path,
                                            os.path.join(self.root, f"canary-out-{label}"), run_gitleaks=False)

    def test_amend_order_follows_the_instant_not_the_timestamp_text(self):
        later_utc = "later instant: operator must not pass the strict policy check at all"
        earlier_offset = "earlier instant: widening the role grants unintended privilege everywhere"
        ledger = self._write_ledger("offset-ledger.jsonl", [
            self._finding("codex-1", "The guard allows the operator role despite strict policy.",
                          ts="2026-10-01T07:00:00Z"),
            {"kind": "amend", "ts": "2026-10-01T09:00:00Z", "target_head": self.commits[0][0],
             "finding_id": "codex-1", "set": {"reason": later_utc}},
            {"kind": "amend", "ts": "2026-10-01T10:00:00+02:00", "target_head": self.commits[0][0],
             "finding_id": "codex-1", "set": {"reason": earlier_offset}},
        ])
        out_dir = os.path.join(self.root, "offset-out")
        with self.assertRaisesRegex(self.mod.ExportError, "secret scan unavailable"):
            self.mod.export_dataset(self.repo, ledger, self.seeds_path, self.kf_path, out_dir,
                                    run_gitleaks=False)
        self.assertEqual([r["reason"] for r in self._local_rows(out_dir)], [later_utc])

    def test_fixture_lines_in_surrounding_context_are_excluded(self):
        bench = os.path.join(self.root, "context-bench")
        os.makedirs(os.path.join(bench, "key"))
        os.makedirs(os.path.join(bench, "fixtures"))
        key = os.path.join(bench, "key", "seeds.json")
        with open(key, "w", encoding="utf-8") as fh:
            json.dump({"canary": "context-canary", "cases": {}}, fh)
        with open(os.path.join(bench, "fixtures", "case-01.patch"), "w", encoding="utf-8") as fh:
            fh.write('+++ b/scripts/hooks/guard_demo.py\n+"""Guard demo module: fail-closed policy checker."""\n')
        ledger = self._write_ledger("context-ledger.jsonl", [
            self._finding("codex-1", "The guard allows the operator role despite strict policy.")])
        manifest = self.mod.export_dataset(self.repo, ledger, key, self.kf_path,
                                           os.path.join(self.root, "context-out"), run_gitleaks=False)
        self.assertEqual(manifest["exported_total"], 0)
        self.assertEqual(manifest["excluded_benchmark_overlap"], 1)

    def test_newline_paths_never_reach_the_batch_reader(self):
        head = self.commits[0][0]
        injected = f"scripts/hooks/missing.py\n{self.base_sha}:scripts/hooks/guard_demo.py"
        self.assertFalse(self.mod.is_allowed_himmel_code_path(injected))
        with self.mod.GitBatchReader(self.repo) as reader:
            self.assertIsNone(reader.read_text_blob(head, injected))
            text = reader.read_text_blob(head, "scripts/hooks/guard_demo.py")
        self.assertIn("audit_tag", text)

    def test_replace_refs_do_not_change_reviewed_content(self):
        head = self.commits[0][0]
        run_git(self.repo, "replace", head, self.base_sha)
        with self.mod.GitBatchReader(self.repo) as reader:
            text = reader.read_text_blob(head, "scripts/hooks/guard_demo.py")
        self.assertIn("audit_tag", text)

    def _split_records(self, spec):
        records = []
        for cluster, (pr, count, ts) in enumerate(spec):
            for member in range(count):
                records.append({
                    "row_id": f"r{cluster}-{member}", "ts": ts, "pr": pr, "branch": "",
                    "fingerprint": "", "claim_cluster_id": "", "head": f"h{cluster}-{member}",
                    "rationale_backed": True,
                })
        self.mod.assign_chronological_clusters(records)
        return records

    def _assert_chronological(self, records):
        order = {"train": 0, "val": 1, "test_pr": 2}
        by_time = sorted(records, key=lambda r: r["ts"])
        ranks = [order[r["split"]] for r in by_time]
        self.assertEqual(ranks, sorted(ranks))

    def test_split_is_chronological_when_an_early_cluster_dominates(self):
        records = self._split_records([(1, 20, "2026-10-01"), (2, 1, "2026-10-02"),
                                       (3, 1, "2026-10-03"), (4, 1, "2026-10-04")])
        self._assert_chronological(records)

    def test_three_clusters_still_fill_val(self):
        records = self._split_records([(1, 1, "2026-10-01"), (2, 1, "2026-10-02"), (3, 1, "2026-10-03")])
        self._assert_chronological(records)
        self.assertEqual({r["split"] for r in records}, {"train", "val", "test_pr"})

    def test_heavy_final_cluster_still_fills_val(self):
        records = self._split_records([(1, 1, "2026-10-01"), (2, 1, "2026-10-02"), (3, 20, "2026-10-03")])
        self._assert_chronological(records)
        self.assertEqual({r["split"] for r in records}, {"train", "val", "test_pr"})

    def test_defaults_resolve_from_the_selected_repo_outside_a_worktree(self):
        outside = tempfile.mkdtemp(prefix="cr-export-outside.", dir=self.root)
        cwd = os.getcwd()
        os.chdir(outside)
        try:
            with mock.patch.dict(os.environ):
                os.environ.pop("CR_LEDGER", None)
                top, ledger, seeds, kf = self.mod.default_paths(self.repo)
        finally:
            os.chdir(cwd)
        self.assertEqual(os.path.realpath(top), os.path.realpath(self.repo))
        self.assertEqual(os.path.realpath(ledger),
                         os.path.realpath(os.path.join(self.repo, ".git", "cr-critic-scores.jsonl")))
        self.assertEqual(seeds, os.path.join(top, "scripts", "eval", "review-panel", "key", "seeds.json"))
        self.assertEqual(kf, os.path.join(top, "scripts", "handover", "known-findings.json"))

    def test_known_findings_default_follows_the_layout_of_the_selected_repo(self):
        old = os.path.join(self.repo, "scripts", "cr", "known-findings.json")
        new = os.path.join(self.repo, "scripts", "handover", "known-findings.json")
        for path in (old, new):
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8") as fh:
                fh.write("{}")
            self.assertEqual(os.path.realpath(self.mod.default_paths(self.repo)[3]), os.path.realpath(path))

    def test_explicit_paths_run_outside_any_worktree_without_discovery(self):
        outside = tempfile.mkdtemp(prefix="cr-export-outside.", dir=self.root)
        ledger = self._write_ledger("outside-ledger.jsonl", [])
        argv = ["--repo", self.repo, "--ledger", ledger, "--seeds-key", self.seeds_path,
                "--known-findings", self.kf_path, "--out-dir", self._out("outside"), "--no-gitleaks"]
        out, err = io.StringIO(), io.StringIO()
        cwd = os.getcwd()
        os.chdir(outside)
        try:
            with mock.patch.object(self.mod, "default_paths", side_effect=AssertionError("discovery ran")), \
                    contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = self.mod.main(argv)
        finally:
            os.chdir(cwd)
        self.assertEqual(rc, 0, err.getvalue())

    def test_missing_repo_default_is_a_clean_refusal_not_a_traceback(self):
        outside = tempfile.mkdtemp(prefix="cr-export-outside.", dir=self.root)
        err = io.StringIO()
        cwd = os.getcwd()
        os.chdir(outside)
        try:
            with mock.patch.dict(os.environ, {"GIT_CEILING_DIRECTORIES": self.root}), \
                    contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err):
                rc = self.mod.main(["--out-dir", self._out("norepo")])
        finally:
            os.chdir(cwd)
        self.assertEqual(rc, 2)
        self.assertIn("--repo", err.getvalue())

    def test_fixture_git_ignores_host_config_and_hooks(self):
        hooks = os.path.join(self.root, "host-hooks")
        os.makedirs(hooks)
        marker = os.path.join(self.root, "host-hook-ran")
        hook = os.path.join(hooks, "pre-commit")
        with open(hook, "w", encoding="utf-8") as fh:
            fh.write(f"#!/bin/sh\ntouch {shlex.quote(marker)}\n")
        os.chmod(hook, 0o755)
        gitconfig = os.path.join(self.root, "host-gitconfig")
        with open(gitconfig, "w", encoding="utf-8") as fh:
            quoted = '"' + hooks.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'
            fh.write("[core]\n\thooksPath = " + quoted + "\n")
        with open(os.path.join(self.repo, "isolation.txt"), "w", encoding="utf-8") as fh:
            fh.write("x\n")
        with mock.patch.dict(os.environ, {"GIT_CONFIG_GLOBAL": gitconfig, "GIT_CONFIG_NOSYSTEM": "1"}):
            run_git(self.repo, "add", ".")
            run_git(self.repo, "commit", "-q", "-m", "isolation probe")
            self.assertFalse(os.path.exists(marker))
            host_env = {k: v for k, v in os.environ.items() if k not in GIT_ENV_SCRUB_VARS}
            subprocess.run(["git", "-C", self.repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid",
                            "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "control"],
                           check=True, capture_output=True, env=host_env)
            self.assertTrue(os.path.exists(marker), "control: the host hook must run without isolation")

    def test_latest_amend_by_timestamp_supplies_the_reason(self):
        early = "earlier amend: widening the role grants unintended privilege everywhere"
        late = "later amend: operator must not pass the strict policy check at all"
        ledger = self._write_ledger("order-ledger.jsonl", [
            self._finding("codex-1", "The guard allows the operator role despite strict policy.",
                          ts="2026-10-01T10:00:00Z"),
            {"kind": "amend", "ts": "2026-10-01T10:20:00Z", "target_head": self.commits[0][0],
             "finding_id": "codex-1", "set": {"reason": late}},
            {"kind": "amend", "ts": "2026-10-01T10:05:00Z", "target_head": self.commits[0][0],
             "finding_id": "codex-1", "set": {"reason": early}},
        ])
        out_dir = os.path.join(self.root, "order-out")
        with self.assertRaisesRegex(self.mod.ExportError, "secret scan unavailable"):
            self.mod.export_dataset(self.repo, ledger, self.seeds_path, self.kf_path, out_dir,
                                    run_gitleaks=False)
        self.assertEqual([r["reason"] for r in self._local_rows(out_dir)], [late])

    def test_private_references_are_scrubbed_from_local_claims_and_reasons(self):
        claim = ("Leaks handovers/2026-11/private-note.md, handovers\\2026-11\\win-note.md "
                 "and mail person@example.com into the guard.")
        reason = "Confirmed: the salus/vault/notes.md reference shows the private path in the guard."
        ledger = self._write_ledger("scrub-ledger.jsonl", [self._finding("codex-1", claim, reason=reason)])
        out_dir = os.path.join(self.root, "scrub-out")
        stdout, stderr = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            with self.assertRaisesRegex(self.mod.ExportError, "secret scan unavailable") as refusal:
                self.mod.export_dataset(self.repo, ledger, self.seeds_path, self.kf_path, out_dir,
                                        run_gitleaks=False)
        row = self._local_rows(out_dir)[0]
        everything = json.dumps(row) + str(refusal.exception) + stdout.getvalue() + stderr.getvalue()
        for private in ("private-note.md", "win-note.md", "person@example.com", "salus/vault"):
            self.assertNotIn(private, everything)
        self.assertIn("into the guard", row["claim_text"])


    def _fake_eval(self, body):
        self._n = getattr(self, "_n", 0) + 1
        path = os.path.join(self.root, f"fake-eval-{self._n}.mjs")
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(body + "\n")
        return path

    def _say(self, line):
        return self._fake_eval(f"process.stdout.write({json.dumps(line)});")

    def _bin_dir(self, keep=("git", "node", "gitleaks"), fake_gitleaks=False, fake_git=False):
        self._n = getattr(self, "_n", 0) + 1
        d = os.path.join(self.root, f"bin-{self._n}")
        os.makedirs(d)
        self.control = os.path.join(self.root, "control")
        os.makedirs(self.control, exist_ok=True)
        for name in keep:
            real = shutil.which(name)
            if real is None or (name == "gitleaks" and fake_gitleaks) or (name == "git" and fake_git):
                continue
            os.symlink(real, os.path.join(d, name))
        if fake_gitleaks:
            body = FAKE_GITLEAKS.replace("__PY__", sys.executable).replace("__CTL__", repr(self.control))
            self._write_exec(os.path.join(d, "gitleaks"), body)
        if fake_git:
            body = FAKE_GIT.replace("__PY__", sys.executable).replace("__REAL__", repr(shutil.which("git")))
            self._write_exec(os.path.join(d, "git"), body)
        return d

    def _write_exec(self, path, body):
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(body)
        os.chmod(path, 0o755)

    def _reset_control(self):
        self.control = os.path.join(self.root, "control")
        shutil.rmtree(self.control, ignore_errors=True)
        os.makedirs(self.control)

    def _ctl(self, kind, **cfg):
        os.makedirs(self.control, exist_ok=True)
        with open(os.path.join(self.control, f"{kind}.json"), "w", encoding="utf-8") as fh:
            json.dump(cfg, fh)

    def _argvs(self):
        path = os.path.join(self.control, "argv.jsonl")
        if not os.path.exists(path):
            return []
        with open(path, encoding="utf-8") as fh:
            return [json.loads(line) for line in fh if line.strip()]

    def _report(self, *findings, control=True):
        items = [{"File": "{SRC}/control.txt", "RuleID": "github-pat"}] if control else []
        items.extend({"File": "{SRC}/" + name, "RuleID": rule, "Secret": SENTINEL, "Match": SENTINEL}
                     for name, rule in findings)
        return json.dumps(items)

    def _reset_origin(self):
        for args in (("remote", "remove", "origin"),
                     ("config", "--remove-section", "url.https://github.com/someone/")):
            try:
                run_git(self.repo, *args)
            except subprocess.CalledProcessError:
                pass

    def _publish(self, *shas, origin=PUBLIC_URL):
        self._reset_origin()
        shutil.rmtree(os.path.join(self.repo, ".git", "refs", "himmel-public"), ignore_errors=True)
        if origin is not None:
            run_git(self.repo, "remote", "add", "origin", origin)
        for n, sha in enumerate(shas, 1):
            run_git(self.repo, "update-ref", f"refs/himmel-public/pull/{n}", sha)

    def _commit_lines(self, mutate, message="scripted edit"):
        path = os.path.join(self.repo, "scripts", "hooks", "guard_demo.py")
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
        lines = mutate(lines)
        with open(path, "w", encoding="utf-8") as fh:
            fh.write("\n".join(lines) + "\n")
        run_git(self.repo, "add", ".")
        run_git(self.repo, "commit", "-q", "-m", message)
        return run_git(self.repo, "rev-parse", "HEAD")

    def _claims_ledger(self, name="claims-ledger.jsonl", heads=(0, 3), forbidden=False):
        rows = []
        for i in heads:
            rows.append(self._finding(
                f"codex-{i}", f"Claim {i}: the operator role widens the strict check in check_access.",
                head=self.commits[i][0], branch=f"feat/PROJ-10{i}-x", ts=f"2026-10-0{i + 1}T10:00:00Z",
                reason=f"confirmed the operator role passes the strict gate in claim {i}"))
        if forbidden:
            rows.append(self._finding("codex-9", "Forbidden handover path must never be exported.",
                                      file="handovers/private-note.md", line=1))
        return self._write_ledger(name, rows)

    def _out(self, name):
        self._n = getattr(self, "_n", 0) + 1
        return os.path.join(self.root, f"{name}-{self._n}")

    def _export(self, ledger, out_dir, tools=None, env=None, **kw):
        kw.setdefault("run_gitleaks", True)
        if tools is None:
            tools = self._bin_dir(fake_gitleaks=True)
        envp = {"PATH": tools}
        envp.update(env or {})
        with mock.patch.dict(os.environ, envp):
            return self.mod.export_dataset(self.repo, ledger, self.seeds_path, self.kf_path, out_dir, **kw)

    def _main(self, ledger, out_dir, tools, env=None):
        argv = ["--repo", self.repo, "--ledger", ledger, "--seeds-key", self.seeds_path,
                "--known-findings", self.kf_path, "--out-dir", out_dir]
        out, err = io.StringIO(), io.StringIO()
        cwd = os.getcwd()
        os.chdir(self.repo)
        try:
            envp = {"PATH": tools}
            envp.update(env or {})
            with mock.patch.dict(os.environ, envp), contextlib.redirect_stdout(out), \
                    contextlib.redirect_stderr(err):
                rc = self.mod.main(argv)
        finally:
            os.chdir(cwd)
        return rc, out.getvalue(), err.getvalue()

    def _splits(self, out_dir):
        res = {}
        for sp in ("train", "val", "test_pr"):
            with open(os.path.join(out_dir, f"{sp}.jsonl"), "rb") as fh:
                res[sp] = fh.read()
        return res

    def _remote_rows(self, out_dir):
        rows = []
        for sp in ("train", "val", "test_pr"):
            with open(os.path.join(out_dir, "colab_export", f"{sp}.jsonl"), encoding="utf-8") as fh:
                rows.extend(json.loads(line) for line in fh if line.strip())
        return rows

    def _assert_no_bundle(self, out_dir, control_splits=None, claim_scan=None):
        for name in ("colab_export", "manifest.json"):
            self.assertFalse(os.path.exists(os.path.join(out_dir, name)), name)
        if claim_scan is False:
            self.assertFalse(os.path.exists(os.path.join(out_dir, "claim-scan")))
        if control_splits is not None:
            self.assertEqual(self._splits(out_dir), control_splits)

    def _accepted_control(self, ledger):
        out = self._out("control-out")
        manifest = self._export(ledger, out)
        splits = self._splits(out)
        self._reset_control()
        return manifest, splits

    def test_allowed_route_publishes_claims_labels_context(self):
        ledger = self._claims_ledger(forbidden=True)
        self._publish(self.commits[5][0])
        out = self._out("route")
        manifest = self._export(ledger, out)
        rows = self._remote_rows(out)
        self.assertGreater(len(rows), 0)
        for rec in rows:
            self.assertEqual(set(rec), set(self.mod.REMOTE_FIELDS))
            for key in ("claim_text", "label_tier", "diff_hunk", "surrounding_context"):
                self.assertTrue(rec[key], key)
            self.assertIn(rec["label"], (0, 1))
            self.assertFalse(rec["file_path"].startswith("handovers/"))
        n = len(rows)
        self.assertEqual(manifest["egress"]["decision"], "1945")
        self.assertEqual(manifest["claim_scan"],
                         {"scanner": "gitleaks", "scanned": n, "flagged": 0, "excluded": 0,
                          "rules": [], "control": True})
        self.assertEqual(manifest["remote_records"], n)
        self.assertFalse(os.path.exists(os.path.join(out, "colab_export.uncertified")))
        with open(os.path.join(out, "manifest.json"), encoding="utf-8") as fh:
            self.assertEqual(json.load(fh)["remote_records"], n)

    def test_denied_unknown_or_unreadable_matrix_refuses_remote_bundle(self):
        ledger = self._claims_ledger()
        self._publish(self.commits[5][0])
        _, control_splits = self._accepted_control(ledger)
        cases = [(v, self._say(f"{v}\tx\n"), {}) for v in
                 ("deny", "conditional", "allow+log", "pending-operator", "bogus")]
        cases.append(("rc2", self._fake_eval("process.exit(2)"), {}))
        cases.append(("no-tab", self._say("allow\n"), {}))
        cases.append(("sleeps", self._fake_eval("setTimeout(() => {}, 10000);"), {"EGRESS_EVAL_TIMEOUT_S": 1}))
        cases.append(("no-node", None, {"keep": ("git", "gitleaks")}))
        cases.append(("empty-corpus", None, {"LEDGER_CORPUS": ""}))
        for label, evaluator, opts in cases:
            with self.subTest(case=label):
                self._reset_control()
                keep = opts.get("keep", ("git", "node", "gitleaks"))
                tools = self._bin_dir(keep=keep, fake_gitleaks=True)
                out = self._out("matrix-refused")
                patches = {k: v for k, v in opts.items() if k != "keep"}
                with mock.patch.dict(self.mod.__dict__, patches):
                    with self.assertRaisesRegex(self.mod.ExportError, "egress matrix verdict"):
                        self._export(ledger, out, tools=tools, egress_eval=evaluator)
                self._assert_no_bundle(out, control_splits, claim_scan=False)
                self.assertFalse(os.path.exists(os.path.join(out, "colab_export.uncertified")))
                self.assertEqual(self._argvs(), [])

    def test_policy_not_chosen_by_repo_or_env(self):
        ledger = self._claims_ledger()
        self._publish(self.commits[5][0])
        guard = os.path.join(self.repo, "scripts", "guardrails")
        os.makedirs(guard)
        with open(os.path.join(guard, "egress-matrix.json"), "w", encoding="utf-8") as fh:
            json.dump({"rules": [{"corpus": "*", "provider": "*", "purpose": "*", "verdict": "deny"}]}, fh)
        with open(os.path.join(guard, "egress-matrix-eval.mjs"), "w", encoding="utf-8") as fh:
            fh.write('process.stdout.write("deny\\tx\\n");\n')
        with open(os.path.join(self.repo, ".gitleaks.toml"), "w", encoding="utf-8") as fh:
            fh.write("[allowlist]\npaths = ['''.*''']\n")
        hostile = self._fake_eval('process.stdout.write("deny\\tx\\n"); process.exit(0);')
        env = {"NODE_OPTIONS": f"--require {hostile}", "HIMMEL_EGRESS_MATRIX": "deny",
               "CR_EGRESS_EVAL": "deny", "HIMMEL_GITLEAKS_CONFIG": os.path.join(self.repo, ".gitleaks.toml")}
        expected_cfg = os.path.realpath(os.path.join(HERE, "..", "..", ".gitleaks.toml"))
        tools = self._bin_dir(fake_gitleaks=True)
        manifest = self._export(ledger, self._out("policy-api"), tools=tools, env=env)
        self.assertEqual(manifest["egress"]["decision"], "1945")
        self._reset_control()
        out = self._out("policy-main")
        rc, stdout, stderr = self._main(ledger, out, tools, env=env)
        self.assertEqual(rc, 0, stderr)
        self.assertEqual(json.loads(stdout)["egress"]["decision"], "1945")
        argvs = self._argvs()
        self.assertTrue(argvs)
        for call in argvs:
            self.assertEqual(call["argv"][call["argv"].index("--config") + 1], expected_cfg)

    def test_origin_must_be_the_public_repository(self):
        ledger = self._claims_ledger(heads=(0,))
        tip = self.commits[5][0]
        tools = self._bin_dir(fake_gitleaks=True)
        accept = [
            "https://github.com/yotamleo-org/Himmel.git", "https://github.com/yotamleo-org/Himmel",
            "git@github.com:yotamleo-org/Himmel.git", "git@github.com:yotamleo-org/Himmel",
            "ssh://git@github.com/yotamleo-org/Himmel.git", "ssh://git@github.com/yotamleo-org/himmel",
        ]
        for url in accept:
            with self.subTest(accept=url):
                self._publish(tip, origin=url)
                manifest = self._export(ledger, self._out("origin-ok"), tools=tools)
                self.assertEqual(manifest["remote_records"], 1)
        refuse = [
            "https://github.com/someone/Himmel.git", "https://github.com/yotamleo-org/Himmel-fork.git",
            "https://github.com.evil.io/yotamleo-org/Himmel.git",
            "https://evil.example/github.com/yotamleo-org/Himmel.git",
            "git@evil.example:yotamleo-org/Himmel", "https://user:tok@github.com/yotamleo-org/Himmel.git",
            "https://github.com/yotamleo-org/Himmel.git/x",
        ]
        special = {
            "no-origin": lambda: self._publish(tip, origin=None),
            "pushurl": lambda: (self._publish(tip), run_git(
                self.repo, "config", "remote.origin.pushurl", "https://github.com/someone/Himmel.git")),
            "pushinsteadof": lambda: (self._publish(tip), run_git(
                self.repo, "config", "url.https://github.com/someone/.pushInsteadOf",
                "https://github.com/yotamleo-org/")),
        }
        cases = [(url, (lambda u=url: self._publish(tip, origin=u)), url) for url in refuse]
        cases += [(k, v, "https://github.com/someone/Himmel.git") for k, v in special.items()]
        for label, setup, secret in cases:
            with self.subTest(refuse=label):
                setup()
                out = self._out("origin-bad")
                with self.assertRaisesRegex(self.mod.ExportError,
                                            "origin is not the public himmel repository") as refusal:
                    self._export(ledger, out, tools=tools)
                self.assertNotIn(secret, str(refusal.exception))
                self.assertNotIn("tok", str(refusal.exception))
                rc, _, stderr = self._main(ledger, self._out("origin-bad-main"), tools)
                self.assertEqual(rc, 2)
                self.assertNotIn(secret, stderr)
                self.assertNotIn("tok", stderr)
                self._assert_no_bundle(out)
        with self.subTest(ambient="GIT_DIR"):
            other = os.path.join(self.root, "other-repo")
            os.makedirs(other)
            run_git(other, "init", "-q", "-b", "main")
            run_git(other, "commit", "-q", "--allow-empty", "-m", "x")
            run_git(other, "remote", "add", "origin", PUBLIC_URL)
            run_git(other, "update-ref", "refs/himmel-public/pull/1", run_git(other, "rev-parse", "HEAD"))
            self._publish(tip, origin="https://github.com/someone/Himmel.git")
            with self.assertRaisesRegex(self.mod.ExportError, "origin is not the public himmel repository"):
                self._export(ledger, self._out("origin-gitdir"), tools=tools,
                             env={"GIT_DIR": os.path.join(other, ".git")})

    def test_published_refs_gate(self):
        tip = self.commits[5][0]
        ledger = self._claims_ledger()
        tools = self._bin_dir(fake_gitleaks=True)
        with self.subTest(case="bogus-ref"):
            self._publish(tip)
            bogus = os.path.join(self.repo, ".git", "refs", "himmel-public", "pull", "2")
            with open(bogus, "w", encoding="utf-8") as fh:
                fh.write("1" * 40 + "\n")
            with self.assertRaisesRegex(self.mod.ExportError, "published refs unreadable"):
                self._export(ledger, self._out("refs"), tools=tools)
        with self.subTest(case="timeout"):
            self._publish(tip)
            slow = self._bin_dir(fake_gitleaks=True, fake_git=True)
            with mock.patch.object(self.mod, "GIT_PUBLISH_TIMEOUT_S", 1):
                with self.assertRaisesRegex(self.mod.ExportError, "published refs unreadable"):
                    self._export(ledger, self._out("refs"), tools=slow)
        with self.subTest(case="only-under-refs-remotes"):
            self._publish()
            run_git(self.repo, "update-ref", "refs/remotes/origin/pr/1", tip)
            with self.assertRaisesRegex(self.mod.ExportError, "fetch the public refs first"):
                self._export(ledger, self._out("refs"), tools=tools)
            run_git(self.repo, "update-ref", "-d", "refs/remotes/origin/pr/1")
        with self.subTest(case="zero-published"):
            self._publish(self.base_sha)
            with self.assertRaisesRegex(self.mod.ExportError, "fetch the public refs first"):
                self._export(ledger, self._out("refs"), tools=tools)
        with self.subTest(case="mixed-head"):
            self._reset_control()
            self._publish(self.commits[1][0])
            out = self._out("mixed")
            manifest = self._export(ledger, out, tools=tools)
            self.assertEqual(manifest["remote_records"], 1)
            self.assertEqual(manifest["claim_scan"]["scanned"], 1)
            self.assertEqual(manifest["remote_excluded_unpublished_head"], 1)
            self.assertEqual(manifest["remote_excluded_unpublished_base"], 0)
            names = os.listdir(os.path.join(out, "claim-scan"))
            self.assertTrue(all(n.startswith("r000000.") or n == "control.txt" for n in names), names)
            self.assertEqual(len(self._local_rows(out)), 2)
        with self.subTest(case="unpublished-base"):
            self._reset_control()
            flag = "LEGACY_UNPUBLISHED_FLAG = 1"
            run_git(self.repo, "checkout", "-q", "-b", "side", self.base_sha)
            side = self._commit_lines(lambda lines: lines + [flag], "side commit")
            run_git(self.repo, "checkout", "-q", "main")
            rows = [
                {"kind": "round-scope", "branch": "feat/PROJ-100-alpha", "head": self.commits[0][0],
                 "from": side, "round": 1},
                self._finding("codex-0", "Claim 0: the operator role widens the strict check in check_access.",
                              head=self.commits[0][0], reason="confirmed the operator role passes the strict gate"),
                self._finding("codex-1", "Claim 1: the operator role widens the strict check in check_access.",
                              head=self.commits[1][0], branch="feat/PROJ-101-beta"),
            ]
            ledger2 = self._write_ledger("base-ledger.jsonl", rows)
            self._publish(tip)
            out = self._out("base")
            manifest = self._export(ledger2, out, tools=tools)
            self.assertEqual(manifest["remote_excluded_unpublished_base"], 1)
            self.assertEqual(manifest["remote_excluded_unpublished_head"], 0)
            for directory, _, filenames in os.walk(out):
                rel = os.path.relpath(directory, out)
                if rel.split(os.sep)[0] not in ("colab_export", "claim-scan"):
                    continue
                for filename in filenames:
                    with open(os.path.join(directory, filename), encoding="utf-8") as fh:
                        self.assertNotIn("LEGACY_UNPUBLISHED_FLAG", fh.read())
            local = {r["finding_id"]: r for r in self._local_rows(out)}
            self.assertIn("LEGACY_UNPUBLISHED_FLAG", local["codex-0"]["diff_hunk"])

    def test_a_later_round_scope_row_does_not_change_an_earlier_findings_base(self):
        tip = self.commits[5][0]
        run_git(self.repo, "checkout", "-q", "-b", "side", self.base_sha)
        side = self._commit_lines(lambda lines: lines + ["LATER_ROUND_BASE = 1"], "side commit")
        run_git(self.repo, "checkout", "-q", "main")
        head = self.commits[0][0]
        scope = {"kind": "round-scope", "branch": "feat/PROJ-100-alpha", "head": head}
        rows = [
            dict(scope, round=1, **{"from": self.base_sha, "ts": "2026-10-01T09:00:00Z"}),
            self._finding("codex-0", "Claim 0: the operator role widens the strict check in check_access.",
                          head=head, ts="2026-10-01T10:00:00Z",
                          reason="confirmed the operator role passes the strict gate"),
            dict(scope, round=2, **{"from": side, "ts": "2026-10-02T09:00:00Z"}),
        ]
        ledger = self._write_ledger("later-scope.jsonl", rows)
        self._publish(tip)
        manifest = self._export(ledger, self._out("later-scope"))
        self.assertEqual(manifest["remote_records"], 1)
        self.assertEqual(manifest["remote_excluded_unpublished_base"], 0)

    def test_flagged_or_unavailable_claim_scan_refuses_remote_bundle(self):
        ledger = self._claims_ledger(heads=(0, 3))
        self._publish(self.commits[5][0])
        _, control_splits = self._accepted_control(ledger)
        unavailable = [
            ("rc2", {"rc": 2, "report": self._report()}),
            ("rc0", {"rc": 0, "report": self._report()}),
            ("bad-json", {"rc": 1, "report": "{not json"}),
            ("no-report", {"rc": 1, "report": None}),
            ("dict-report", {"rc": 1, "report": "{}"}),
            ("unmapped-file", {"rc": 1, "report": self._report(("other.txt", "generic-api-key"))}),
            ("no-control", {"rc": 1, "report": "[]"}),
        ]
        for label, cfg in unavailable:
            with self.subTest(unavailable=label):
                self._reset_control()
                self._ctl("claim-scan", **cfg)
                out = self._out("unavail")
                with self.assertRaisesRegex(self.mod.ExportError, "per-claim secret scan unavailable"):
                    self._export(ledger, out)
                self._assert_no_bundle(out, control_splits)
                self.assertFalse(os.path.exists(os.path.join(out, "colab_export.uncertified")))
        with self.subTest(unavailable="no-gitleaks-binary"):
            self._reset_control()
            out = self._out("unavail")
            with self.assertRaisesRegex(self.mod.ExportError, "per-claim secret scan unavailable"):
                self._export(ledger, out, tools=self._bin_dir(keep=("git", "node")))
            self._assert_no_bundle(out, control_splits)
        with self.subTest(unavailable="timeout"):
            self._reset_control()
            self._ctl("claim-scan", sleep=5)
            out = self._out("unavail")
            with mock.patch.object(self.mod, "CLAIM_SCAN_TIMEOUT_S", 1):
                with self.assertRaisesRegex(self.mod.ExportError, "per-claim secret scan unavailable"):
                    self._export(ledger, out)
            self._assert_no_bundle(out, control_splits)
        with self.subTest(precheck="missing-config"):
            out = self._out("precheck")
            with mock.patch.object(self.mod, "GITLEAKS_CONFIG", os.path.join(self.root, "absent.toml")):
                with self.assertRaisesRegex(self.mod.ExportError, "Colab export refused: secret scan unavailable"):
                    self._export(ledger, out)
            self._assert_no_bundle(out, control_splits)
        with self.subTest(precheck="no-gitleaks-flag"):
            out = self._out("precheck")
            with self.assertRaisesRegex(self.mod.ExportError, "Colab export refused: secret scan unavailable"):
                self._export(ledger, out, run_gitleaks=False)
            self._assert_no_bundle(out, control_splits)

    def test_flagged_claims_are_excluded_not_fatal(self):
        ledger = self._claims_ledger(heads=(0, 3))
        self._publish(self.commits[5][0])
        for label, name, rule in (("json", "r000000.json", "gcp-api-key"),
                                  ("decoded", "r000000.surrounding_context.txt", "generic-api-key")):
            with self.subTest(flagged=label):
                self._reset_control()
                self._ctl("claim-scan", rc=1, report=self._report((name, rule)))
                out = self._out("mixed")
                manifest = self._export(ledger, out)
                self.assertEqual(manifest["excluded_secret_scan"], 1)
                self.assertEqual(manifest["remote_records"], 1)
                self.assertEqual(manifest["claim_scan"],
                                 {"scanner": "gitleaks", "scanned": 2, "flagged": 1, "excluded": 1,
                                  "rules": [rule], "control": True})
                self.assertEqual(len(self._remote_rows(out)), 1)
                for directory, _, filenames in os.walk(os.path.join(out, "colab_export")):
                    for filename in filenames:
                        with open(os.path.join(directory, filename), encoding="utf-8") as fh:
                            body = fh.read()
                        self.assertNotIn("Claim 0:", body)
                self.assertIn("Claim 3:", self._remote_rows(out)[0]["claim_text"])
                with open(os.path.join(out, "manifest.json"), encoding="utf-8") as fh:
                    self.assertNotIn(SENTINEL, fh.read())
                self.assertFalse(os.path.exists(os.path.join(out, "colab_export.uncertified")))
                self.assertEqual(len(self._local_rows(out)), 2)

    def test_all_claims_flagged_refuses_remote_bundle(self):
        ledger = self._claims_ledger(heads=(0, 3))
        self._publish(self.commits[5][0])
        _, control_splits = self._accepted_control(ledger)
        self._ctl("claim-scan", rc=1, report=self._report(("r000000.json", "gcp-api-key"),
                                                          ("r000001.json", "generic-api-key")))
        out = self._out("all-flagged")
        with self.assertRaisesRegex(self.mod.ExportError, "flagged all 2 claim") as refusal:
            self._export(ledger, out)
        self.assertIn("gcp-api-key", str(refusal.exception))
        self.assertNotIn(SENTINEL, str(refusal.exception))
        self._assert_no_bundle(out, control_splits)
        self.assertFalse(os.path.exists(os.path.join(out, "colab_export.uncertified")))

    def test_flagged_claim_plus_failing_bundle_scan_stays_closed(self):
        ledger = self._claims_ledger(heads=(0, 3))
        self._publish(self.commits[5][0])
        _, control_splits = self._accepted_control(ledger)
        self._ctl("claim-scan", rc=1, report=self._report(("r000000.json", "gcp-api-key")))
        self._ctl("bundle", rc=1, stdout=SENTINEL, stderr=SENTINEL)
        out = self._out("bundle-fail")
        with self.assertRaises(self.mod.ExportError) as refusal:
            self._export(ledger, out)
        self.assertNotIn(SENTINEL, str(refusal.exception))
        self._assert_no_bundle(out, control_splits)

    @unittest.skipUnless(shutil.which("gitleaks"), "gitleaks not on PATH")
    def test_decoded_field_secret_refuses(self):
        real = self._bin_dir()
        line = f'    api_key = "{HEXKEY}"'
        sha = self._commit_lines(lambda lines: lines[:7] + [line] + lines[7:], "add key line")
        self._publish(sha)
        ledger = self._write_ledger("decoded-ledger.jsonl", [
            self._finding("codex-1", "The guard allows the operator role despite strict policy.", head=sha)])
        out = self._out("decoded")
        with self.assertRaises(self.mod.ExportError) as refusal:
            self._export(ledger, out, tools=real)
        self.assertIn("flagged all 1 claim", str(refusal.exception))
        self.assertIn("generic-api-key", str(refusal.exception))
        self.assertNotIn(HEXKEY, str(refusal.exception))
        self.assertFalse(os.path.exists(os.path.join(out, "colab_export")))
        with self.subTest(inline_allow=True):
            sha2 = self._commit_lines(
                lambda lines: [ln + f"  # {ALLOW_MARK}" if HEXKEY in ln else ln for ln in lines], "allow marker")
            self._publish(sha2)
            ledger2 = self._write_ledger("decoded-ledger-2.jsonl", [
                self._finding("codex-1", "The guard allows the operator role despite strict policy.", head=sha2)])
            out2 = self._out("decoded")
            with self.assertRaises(self.mod.ExportError) as refusal2:
                self._export(ledger2, out2, tools=real)
            self.assertIn("generic-api-key", str(refusal2.exception))
            self.assertNotIn(HEXKEY, str(refusal2.exception))

    @unittest.skipUnless(shutil.which("gitleaks"), "gitleaks not on PATH")
    def test_real_gitleaks_flags_a_claim(self):
        text = f"The guard leaks {AIZA} in the operator path."
        survived = self.mod.scrub_claim_text(self.mod.strip_finding_decorations(text))
        self.assertIn(AIZA, survived)
        self._publish(self.commits[5][0])
        ledger = self._write_ledger("aiza-ledger.jsonl", [self._finding("codex-1", text)])
        real = self._bin_dir()
        with self.assertRaisesRegex(self.mod.ExportError, "gcp-api-key") as refusal:
            self._export(ledger, self._out("aiza"), tools=real)
        self.assertNotIn(AIZA, str(refusal.exception))
        rc, stdout, stderr = self._main(ledger, self._out("aiza-main"), real)
        self.assertEqual(rc, 2)
        self.assertNotIn(AIZA, stderr + stdout)

    @unittest.skipUnless(shutil.which("gitleaks"), "gitleaks not on PATH")
    def test_real_gitleaks_control_detected(self):
        rec = {k: "" for k in self.mod.REMOTE_FIELDS}
        rec.update({"row_id": "abc123", "split": "train", "severity": "imp", "critic_slug": "codex",
                    "file_path": "scripts/hooks/guard_demo.py", "line": 8,
                    "claim_text": "The guard allows the operator role despite strict policy.",
                    "label": 1, "label_tier": "real_defect", "rationale_backed": True})
        out_dir = self._out("scan-claims")
        os.makedirs(out_dir)
        with mock.patch.dict(os.environ, {"PATH": self._bin_dir()}):
            scanned, flagged = self.mod.scan_claims([json.dumps(rec, ensure_ascii=False)], [rec], out_dir)
        self.assertEqual((scanned, flagged), (1, {}))

    def test_each_claim_scanned_as_published_bytes(self):
        ledger = self._claims_ledger()
        self._publish(self.commits[5][0])
        self._reset_control()
        self._ctl("claim-scan", copy_source=True, rc=1, report=self._report())
        out = self._out("bytes")
        self._export(ledger, out)
        copy = os.path.join(self.control, "copy-claim-scan")
        lines = {}
        for sp in ("train", "val", "test_pr"):
            with open(os.path.join(out, "colab_export", f"{sp}.jsonl"), encoding="utf-8") as fh:
                lines[sp] = fh.read().splitlines()
        expected = {"control.txt"}
        staged = sorted(n for n in os.listdir(copy) if n.endswith(".json"))
        self.assertEqual(len(staged), len(self._remote_rows(out)))
        for name in staged:
            with open(os.path.join(copy, name), encoding="utf-8") as fh:
                content = fh.read()
            rec = json.loads(content)
            self.assertIn(content, lines[rec["split"]])
            expected.add(name)
            prefix = name[:-len(".json")]
            for field in self.mod.REMOTE_TEXT_FIELDS:
                if rec[field]:
                    fname = f"{prefix}.{field}.txt"
                    expected.add(fname)
                    with open(os.path.join(copy, fname), encoding="utf-8") as fh:
                        self.assertEqual(fh.read(), rec[field])
        self.assertEqual(set(os.listdir(copy)), expected)
        kinds = {a["kind"]: a for a in self._argvs()}
        self.assertEqual(set(kinds), {"claim-scan", "bundle"})
        self.assertFalse(kinds["claim-scan"]["uncertified_exists"])
        cfg_path = os.path.realpath(os.path.join(HERE, "..", "..", ".gitleaks.toml"))
        for kind, call in kinds.items():
            argv = call["argv"]
            for flag in ("--no-git", "--no-banner", "--redact", "--ignore-gitleaks-allow"):
                self.assertIn(flag, argv, (kind, flag))
            self.assertEqual(argv[argv.index("--config") + 1], cfg_path)
            self.assertEqual(argv[argv.index("--gitleaks-ignore-path") + 1], argv[argv.index("--source") + 1])
        argv = kinds["claim-scan"]["argv"]
        self.assertEqual(argv[argv.index("--report-format") + 1], "json")
        self.assertEqual(argv[argv.index("--report-path") + 1], os.path.join(out, "claim-scan-report.json"))
        self.assertNotIn("--report-path", kinds["bundle"]["argv"])
        self.assertNotIn("--report-format", kinds["bundle"]["argv"])

    def test_row_id_collision_stages_and_refuses_cleanly(self):
        head = self.commits[0][0]
        rows = [self._finding("codex-1", f"Collision claim {i}: the operator role widens the strict check.", head=head)
                for i in range(2)]
        ledger = self._write_ledger("collision-ledger.jsonl", rows)
        self._publish(self.commits[5][0])
        out = self._out("collide")
        manifest = self._export(ledger, out)
        self.assertEqual(manifest["claim_scan"]["scanned"], 2)
        names = os.listdir(os.path.join(out, "claim-scan"))
        self.assertTrue(any(n.startswith("r000000.") for n in names))
        self.assertTrue(any(n.startswith("r000001.") for n in names))
        real_open = os.open

        def failing_open(path, *args, **kw):
            if "/claim-scan/" in os.fspath(path):
                raise FileExistsError(path)
            return real_open(path, *args, **kw)

        out2 = self._out("stage-fail")
        with mock.patch.object(self.mod.os, "open", failing_open):
            with self.assertRaisesRegex(self.mod.ExportError, "claim scan staging failed"):
                self._export(ledger, out2)
        self.assertEqual(len(self._local_rows(out2)), 2)
        self._assert_no_bundle(out2)
        out3 = self._out("stage-fail-main")
        with mock.patch.object(self.mod.os, "open", failing_open):
            rc, _, stderr = self._main(ledger, out3, self._bin_dir(fake_gitleaks=True))
        self.assertEqual(rc, 2)
        self.assertIn("claim scan staging failed", stderr)

    def test_second_bundle_scan_failure_leaves_no_publishable_bundle(self):
        ledger = self._claims_ledger()
        self._publish(self.commits[5][0])
        self._bin_dir(fake_gitleaks=True)
        self._ctl("bundle", rc=1, stdout=SENTINEL, stderr=SENTINEL)
        out = self._out("second")
        with self.assertRaisesRegex(self.mod.ExportError, r"gitleaks check failed \(rc=1\)") as refusal:
            self._export(ledger, out)
        self.assertNotIn(SENTINEL, str(refusal.exception))
        self.assertFalse(os.path.exists(os.path.join(out, "manifest.json")))
        self.assertFalse(os.path.exists(os.path.join(out, "colab_export")))
        self.assertTrue(os.path.isdir(os.path.join(out, "colab_export.uncertified")))

    def test_refusal_diagnostics_carry_no_private_text(self):
        sha = self._commit_lines(lambda lines: lines[:7] + [f'    NOTE = "{SENTINEL}"'] + lines[7:], "note")
        ledger = self._write_ledger("sentinel-ledger.jsonl", [self._finding(
            "codex-1", f"The guard widens roles, see {SENTINEL}.", head=sha,
            reason=f"confirmed widening, sentinel {SENTINEL} noted here")])
        scenarios = {
            "matrix": {"eval": self._say(f"deny\t{SENTINEL}\n")},
            "origin": {"origin": "https://github.com/someone/Himmel.git"},
            "refs": {"bogus": True},
            "flagged": {"scan": {"rc": 1, "report": self._report(("r000000.json", "gcp-api-key")),
                                 "stdout": SENTINEL, "stderr": SENTINEL}},
            "unavailable": {"scan": {"rc": 2, "report": self._report(), "stdout": SENTINEL, "stderr": SENTINEL}},
            "bundle": {"bundle": {"rc": 1, "stdout": SENTINEL, "stderr": SENTINEL}},
        }
        local_names = {"train.jsonl", "val.jsonl", "test_pr.jsonl", "claim-scan",
                       "claim-scan-report.json", "colab_export.uncertified"}
        for label, sc in scenarios.items():
            with self.subTest(path=label):
                self._reset_control()
                self._publish(sha, origin=sc.get("origin", PUBLIC_URL))
                if sc.get("bogus"):
                    with open(os.path.join(self.repo, ".git", "refs", "himmel-public", "pull", "2"),
                              "w", encoding="utf-8") as fh:
                        fh.write("1" * 40 + "\n")
                for kind in ("scan", "bundle"):
                    if kind in sc:
                        self._ctl("claim-scan" if kind == "scan" else "bundle", **sc[kind])
                tools = self._bin_dir(fake_gitleaks=True)
                out = self._out("diag")
                patches = {"EGRESS_EVAL": sc["eval"]} if "eval" in sc else {}
                with mock.patch.dict(self.mod.__dict__, patches):
                    with self.assertRaises(self.mod.ExportError) as refusal:
                        self._export(ledger, out, tools=tools)
                    self.assertNotIn(SENTINEL, str(refusal.exception))
                    rc, stdout, stderr = self._main(ledger, self._out("diag-main"), tools)
                self.assertEqual(rc, 2)
                self.assertNotIn(SENTINEL, stdout + stderr)
                self.assertFalse(os.path.exists(os.path.join(out, "colab_export")))
                self.assertFalse(os.path.exists(os.path.join(out, "manifest.json")))
                for name in os.listdir(out):
                    self.assertIn(name, local_names)

    def _archive(self, name, rows):
        src = self._write_ledger(name + ".src", rows)
        dest = os.path.join(self.root, name)
        subprocess.run(["zstd", "-q", "-o", dest, "--", src], check=True)
        os.unlink(src)
        return dest

    def _local_splits(self, ledger):
        out_dir = self._out("archive-out")
        with self.assertRaisesRegex(self.mod.ExportError, "secret scan unavailable"):
            self.mod.export_dataset(self.repo, ledger, self.seeds_path, self.kf_path, out_dir,
                                    run_gitleaks=False)
        splits = {}
        for name in ("train", "val", "test_pr"):
            with open(os.path.join(out_dir, f"{name}.jsonl"), encoding="utf-8") as fh:
                splits[name] = fh.read()
        return splits, self._local_rows(out_dir)

    def _archive_fixture(self):
        rows = [self._finding(f"codex-{i}", f"Claim number {i} about the operator role check.",
                              ts=f"2026-10-0{i}T00:00:00Z", head=self.commits[i - 1][0])
                for i in range(1, 6)]
        amend = {"kind": "amend", "ts": "2026-10-09T00:00:00Z", "target_head": self.commits[0][0],
                 "finding_id": "codex-1", "set": {"verdict": "disproved"}}
        return rows, amend

    @unittest.skipUnless(shutil.which("zstd"), "zstd not on PATH")
    def test_compacted_archives_are_merged_with_the_live_ledger_without_duplicates(self):
        rows, amend = self._archive_fixture()
        expected, _ = self._local_splits(self._write_ledger("union.jsonl", rows + [amend]))
        self._archive("cr.2026-10-archive.jsonl.zst", rows[:3])
        self._archive("cr.jsonl.g00000001-x.jsonl.zst", rows[1:4])
        splits, exported = self._local_splits(self._write_ledger("cr.jsonl", rows[3:] + [amend]))
        self.assertEqual(sorted(r["finding_id"] for r in exported), [f"codex-{i}" for i in range(1, 6)])
        self.assertEqual({r["finding_id"]: r["label"] for r in exported}["codex-1"], 0)
        self.assertEqual(splits, expected)

    def test_live_only_export_ignores_unrelated_siblings(self):
        rows, amend = self._archive_fixture()
        alone, _ = self._local_splits(self._write_ledger("alone.jsonl", rows + [amend]))
        live = self._write_ledger("cr.jsonl", rows + [amend])
        for sibling in ("cr.jsonl.lock", "other.2026-10.jsonl.zst", "cr-old.jsonl.zst", "cr.jsonl.zst",
                        "cr.jsonl.g00000001-x.jsonl.zst.tmp"):
            with open(os.path.join(self.root, sibling), "w", encoding="utf-8") as fh:
                fh.write("not a zstd frame")
        splits, exported = self._local_splits(live)
        self.assertEqual(len(exported), 5)
        self.assertEqual(splits, alone)

    @unittest.skipUnless(shutil.which("zstd"), "zstd not on PATH")
    def test_an_unreadable_archive_fails_the_export_instead_of_dropping_rows(self):
        rows, _ = self._archive_fixture()
        live = self._write_ledger("cr.jsonl", rows[3:])
        archive = self._archive("cr.2026-10-archive.jsonl.zst", rows[:3])
        with open(archive, "rb") as fh:
            whole = fh.read()
        with open(self._archive("blank.zst", []), "rb") as fh:
            no_rows = fh.read()
        no_zstd = self._bin_dir(keep=("git", "node"))
        cases = (("corrupt", b"not a zstd frame", None), ("truncated", whole[:-5], None),
                 ("empty", b"", None), ("empty-frame", no_rows, None), ("no-zstd", whole, no_zstd))
        for name, data, path in cases:
            with self.subTest(name):
                with open(archive, "wb") as fh:
                    fh.write(data)
                out_dir = self._out(f"refused-{name}")
                with mock.patch.dict(os.environ, {"PATH": path} if path else {}):
                    with self.assertRaisesRegex(self.mod.ExportError, "cr.2026-10-archive.jsonl.zst"):
                        self.mod.export_dataset(self.repo, live, self.seeds_path, self.kf_path,
                                                out_dir, run_gitleaks=False)
                self.assertEqual(os.listdir(out_dir), [])


class TestContextBudget(unittest.TestCase):
    def setUp(self):
        self.mod = load_exporter()

    def test_round_scope_pick_uses_the_greatest_eligible_timestamp_not_file_order(self):
        scopes = [
            {"ts": "2026-10-03T00:00:00Z", "from": "newer"},
            {"ts": "2026-10-01T00:00:00Z", "from": "older"},
        ]
        self.assertEqual(self.mod.pick_round_scope(scopes, "2026-10-04T00:00:00Z")["from"], "newer")
        self.assertEqual(self.mod.pick_round_scope(scopes, "2026-10-02T00:00:00Z")["from"], "older")

    def test_the_reviewed_line_stays_inside_the_context_budget(self):
        text = "\n".join(f"x{i} " + "y" * 120 for i in range(1, 80))
        for target in (3, 40, 79):
            with self.subTest(target=target):
                ctx = self.mod.extract_surrounding_context(text, target)
                self.assertLessEqual(len(ctx), 4200)
                self.assertIn(f"\n{target}: x{target} ", "\n" + ctx)

    def test_a_single_overlong_reviewed_line_is_cut_not_dropped(self):
        ctx = self.mod.extract_surrounding_context("a\n" + "z" * 9000 + "\nc", 2)
        self.assertLessEqual(len(ctx), 4200)
        self.assertIn("2: zzz", ctx)

    def test_a_short_file_is_unchanged(self):
        ctx = self.mod.extract_surrounding_context("a\nb\nc", 2)
        self.assertEqual(ctx, "1: a\n2: b\n3: c")


if __name__ == "__main__":
    unittest.main()
