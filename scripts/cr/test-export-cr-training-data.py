#!/usr/bin/env python3
"""Unit tests for scripts/cr/export-cr-training-data.py."""

import contextlib
import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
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


def run_git(repo, *args):
    env = dict(os.environ)
    for k in GIT_ENV_SCRUB_VARS:
        env.pop(k, None)
    proc = subprocess.run(
        ["git", "-C", repo, "-c", "core.hooksPath=/dev/null", "-c", "user.name=test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false", *args],
        capture_output=True,
        text=True,
        check=True,
        env=env,
    )
    return proc.stdout.strip()


class TestExportCrTrainingData(unittest.TestCase):
    def setUp(self):
        self.mod = load_exporter()
        self.root = subprocess.check_output(
            ["bash", "-c", 'source "$1"; himmel_tmp_mkdir cr-export-test', "bash",
             os.path.join(HERE, "../lib/himmel-tmp.sh")], text=True
        ).strip()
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
        shutil.rmtree(self.root)

    def test_missing_benchmark_key_refuses_even_empty_ledger(self):
        ledger = os.path.join(self.root, "empty.jsonl")
        open(ledger, "w").close()
        with self.assertRaisesRegex(self.mod.ExportError, "benchmark"):
            self.mod.export_dataset(self.repo, ledger, self.seeds_path + ".missing",
                                    self.kf_path, os.path.join(self.root, "out"), False)

    def test_malformed_benchmark_key_refuses_even_empty_ledger(self):
        ledger = os.path.join(self.root, "empty.jsonl")
        open(ledger, "w").close()
        valid_case = {"kind": "clean", "pair": "demo", "split": "sealed", "defects": []}
        invalid = [
            ("   ", {"case": valid_case}),
            (123, {"case": valid_case}),
            ("synthetic", {"case": valid_case, "bad": None}),
            ("synthetic", {"case": {}}),
            ("synthetic", {"case": dict(valid_case, base=123)}),
            ("synthetic", {"case": dict(valid_case, head=" ")}),
            ("synthetic", {"case": dict(valid_case, fix="not-a-commit")}),
        ]
        for idx, (canary, cases) in enumerate(invalid):
            with self.subTest(idx=idx):
                with open(self.seeds_path, "w") as fh:
                    json.dump({"canary": canary, "cases": cases}, fh)
                with self.assertRaisesRegex(self.mod.ExportError, "benchmark"):
                    self.mod.export_dataset(self.repo, ledger, self.seeds_path,
                        self.kf_path, os.path.join(self.root, f"out-{idx}"), False)

    def test_seeded_cases_require_usable_exclusion_evidence(self):
        ledger = os.path.join(self.root, "empty.jsonl")
        open(ledger, "w").close()
        seed = {"kind": "seeded", "pair": "demo", "split": "sealed",
                "defects": [{"id": "d1", "class": "logic", "file": "scripts/hooks/demo.py", "line": 1}]}
        with open(os.path.join(self.bench_dir, "fixtures", "short.patch"), "w") as fh:
            fh.write("+short\n")
        with open(os.path.join(self.bench_dir, "fixtures", "delta.delta.patch"), "w") as fh:
            fh.write("+SYNTHETIC_DELTA_FINGERPRINT = 123456789\n")
        invalid = [
            {"case-01": dict(seed, defects=[])},
            {"case-01": dict(seed, defects=[], base=self.frozen_sha)},
            {"missing": seed},
            {"short": seed},
            {"case-01": seed, "missing": seed},
            {"case-01": dict(seed, delta=True)},
        ]
        for idx, cases in enumerate(invalid):
            with self.subTest(idx=idx):
                with open(self.seeds_path, "w") as fh:
                    json.dump({"canary": "synthetic", "cases": cases}, fh)
                with self.assertRaisesRegex(self.mod.ExportError, "benchmark"):
                    self.mod.export_dataset(self.repo, ledger, self.seeds_path,
                        self.kf_path, os.path.join(self.root, f"invalid-{idx}"), False)

        for idx, cases in enumerate(({"case-01": seed}, {"missing": dict(seed, base=self.frozen_sha)},
                                     {"delta": dict(seed, delta=True)})):
            with self.subTest(valid=idx):
                with open(self.seeds_path, "w") as fh:
                    json.dump({"canary": "synthetic", "cases": cases}, fh)
                result = self.mod.export_dataset(self.repo, ledger, self.seeds_path,
                    self.kf_path, os.path.join(self.root, f"valid-{idx}"), False)
                self.assertEqual(result["exported_total"], 0)

    def test_frozen_fixture_in_context_is_excluded(self):
        fixture = os.path.join(self.bench_dir, "fixtures", "context.patch")
        with open(fixture, "w") as fh:
            fh.write('+"""Guard demo module: fail-closed policy checker."""\n')
        ledger = os.path.join(self.root, "ledger.jsonl")
        row = {"kind": "finding", "head": self.commits[0][0], "finding_id": "test-1",
               "model": "test", "file": "scripts/hooks/guard_demo.py", "line": 7,
               "verdict": "agreed", "text": "Synthetic finding", "reason": "Technical rationale"}
        with open(ledger, "w") as fh:
            fh.write(json.dumps(row) + "\n")
        result = self.mod.export_dataset(self.repo, ledger, self.seeds_path,
                                         self.kf_path, os.path.join(self.root, "out"), False)
        self.assertEqual(result["excluded_benchmark_overlap"], 1)

    def test_chronological_splits_reserve_validation_before_test(self):
        records = [{"row_id": str(i), "pr": 1 if i < 20 else i,
                    "ts": f"2026-01-{i+1:02}T00:00:00Z", "rationale_backed": True}
                   for i in range(24)]
        self.mod.assign_chronological_clusters(records)
        order = {"train": 0, "val": 1, "test_pr": 2}
        splits = [order[r["split"]] for r in records]
        self.assertEqual(splits, sorted(splits))
        self.assertEqual(set(splits), {0, 1, 2})
        records = [{"row_id": str(i), "pr": i if i < 2 else 2,
                    "ts": f"2026-01-{i+1:02}T00:00:00Z", "rationale_backed": True}
                   for i in range(24)]
        self.mod.assign_chronological_clusters(records)
        self.assertEqual({r["split"] for r in records}, {"train", "val", "test_pr"})

    def test_default_paths_follow_selected_repo(self):
        with mock.patch.dict(os.environ, {"CR_LEDGER": ""}):
            repo, ledger, seeds, known = self.mod.default_paths(self.repo)
        self.assertEqual(repo, self.repo)
        self.assertEqual(ledger, os.path.join(self.repo, ".git", "cr-critic-scores.jsonl"))
        self.assertTrue(seeds.startswith(self.repo + os.sep))
        self.assertTrue(known.startswith(self.repo + os.sep))

    def test_newline_paths_rejected_at_batch_boundary(self):
        with self.mod.GitBatchReader(self.repo) as reader:
            with self.assertRaises(self.mod.ExportError):
                reader.read_text_blob(self.base_sha, "scripts/hooks/a\nb.py")
            self.assertIn("POLICY_MODE", reader.read_text_blob(self.base_sha, "scripts/hooks/guard_demo.py"))

    def test_historical_blob_reads_ignore_replace_refs(self):
        run_git(self.repo, "replace", self.base_sha, self.commits[0][0])
        with self.mod.GitBatchReader(self.repo) as reader:
            self.assertNotIn("audit_tag", reader.read_text_blob(self.base_sha, "scripts/hooks/guard_demo.py"))

    def test_context_budget_keeps_reviewed_line(self):
        source = "\n".join(["long prologue " * 100] * 40 + ["reviewed_line = True"] + ["tail"] * 20)
        context = self.mod.extract_surrounding_context(source, 41, max_chars=200)
        self.assertIn("41: reviewed_line = True", context)
        self.assertLessEqual(len(context), 200)

    def test_later_scope_does_not_change_earlier_finding_base(self):
        head = self.commits[0][0]
        ledger = os.path.join(self.root, "ledger.jsonl")
        rows = [
            {"kind": "round-scope", "branch": "demo", "head": head, "base_sha": self.base_sha},
            {"kind": "finding", "branch": "demo", "head": head, "finding_id": "test-1",
             "model": "test", "file": "scripts/hooks/guard_demo.py", "line": 7,
             "verdict": "agreed", "text": "Synthetic finding", "reason": "Technical rationale"},
            {"kind": "round-scope", "branch": "demo", "head": head, "base_sha": head},
        ]
        with open(ledger, "w") as fh:
            for row in rows:
                fh.write(json.dumps(row) + "\n")
        out = os.path.join(self.root, "out")
        with self.assertRaisesRegex(self.mod.ExportError, "unproven claim prose"):
            self.mod.export_dataset(self.repo, ledger, self.seeds_path, self.kf_path, out, False)
        with open(os.path.join(out, "train.jsonl")) as fh:
            self.assertIn("+    audit_tag", json.load(fh)["diff_hunk"])

    def test_changed_verdict_does_not_reuse_prior_label_reason(self):
        head = self.commits[0][0]
        ledger = os.path.join(self.root, "ledger.jsonl")
        rows = [
            {"kind": "finding", "head": head, "finding_id": "test-1",
             "model": "test", "file": "scripts/hooks/guard_demo.py", "line": 7,
             "verdict": "agreed", "text": "Synthetic finding", "reason": "Prior positive rationale supported the original label"},
            {"kind": "amend", "target_head": head, "finding_id": "test-1",
             "set": {"verdict": "disproved", "reason": "Adjudicated by /pr-check"}},
        ]
        with open(ledger, "w") as fh:
            for row in rows:
                fh.write(json.dumps(row) + "\n")
        out = os.path.join(self.root, "out")
        with self.assertRaisesRegex(self.mod.ExportError, "validation split is empty"):
            self.mod.export_dataset(self.repo, ledger, self.seeds_path, self.kf_path, out, False)
        with open(os.path.join(out, "train.jsonl")) as fh:
            row = json.load(fh)
        self.assertEqual(row["label"], 0)
        self.assertFalse(row["rationale_backed"])
        self.assertNotIn("Prior positive rationale", row["reason"])

    def test_reasonless_verdict_change_clears_previous_reason(self):
        head = self.commits[0][0]
        ledger = os.path.join(self.root, "ledger.jsonl")
        rows = [
            {"kind": "finding", "head": head, "finding_id": "test-1",
             "model": "test", "file": "scripts/hooks/guard_demo.py", "line": 7,
             "verdict": "agreed", "text": "Synthetic finding", "reason": "Prior positive rationale supported the original label"},
            {"kind": "amend", "target_head": head, "finding_id": "test-1",
             "set": {"verdict": "disproved"}},
        ]
        with open(ledger, "w") as fh:
            for row in rows:
                fh.write(json.dumps(row) + "\n")
        out = os.path.join(self.root, "out")
        with self.assertRaisesRegex(self.mod.ExportError, "unproven claim prose"):
            self.mod.export_dataset(self.repo, ledger, self.seeds_path, self.kf_path, out, False)
        with open(os.path.join(out, "train.jsonl")) as fh:
            row = json.load(fh)
        self.assertEqual(row["label"], 0)
        self.assertFalse(row["rationale_backed"])
        self.assertEqual(row["reason"], "")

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
        with self.assertRaisesRegex(self.mod.ExportError, "unproven claim prose"):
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

                def scan_staging(directory):
                    for filename in os.listdir(directory):
                        with open(os.path.join(directory, filename), encoding="utf-8") as fh:
                            remote_artifacts.append(fh.read())

                stdout, stderr = io.StringIO(), io.StringIO()
                with mock.patch.object(self.mod, "run_gitleaks_check", scan_staging), \
                        contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                    with self.assertRaisesRegex(self.mod.ExportError, "unproven claim prose") as refusal:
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
        self.assertIn("unproven claim prose", proc.stderr)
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
            with self.assertRaisesRegex(self.mod.ExportError, "unproven claim prose"):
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
        with open(self.seeds_path) as fh:
            benchmark_key = fh.read()
        contents = {ledger: "\n\n", seeds: benchmark_key, known: '{"classes": []}'}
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
