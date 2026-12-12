#!/usr/bin/env python3
"""Write local CR datasets, and a remote Colab bundle only when every gate passes.

The ledger is read together with its <stem>.*.jsonl.zst archives (needs zstd).

Local splits are always written first. A nonempty remote bundle needs, in order:
a working secret scan, an `allow` verdict from the egress matrix for
himmel-code x google-colab x training (Decision 1945), claims whose head and
diff base are reachable from refs/himmel-public/* of the public origin, a clean
control-checked per-claim gitleaks scan, and a clean scan of the staged bundle.
Any failure exits 2 and leaves the local splits and no colab_export/.
"""

import argparse
import collections
import datetime
import difflib
import fnmatch
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys

SEP = "\x1f"

_HERE = os.path.dirname(os.path.realpath(__file__))
LEDGER_CORPUS = "himmel-code"
AMEND_AUTH = os.path.join(_HERE, "ledger-amend-auth.js")
EGRESS_EVAL = os.path.realpath(os.path.join(_HERE, "..", "guardrails", "egress-matrix-eval.mjs"))
GITLEAKS_CONFIG = os.path.realpath(os.path.join(_HERE, "..", "..", ".gitleaks.toml"))
PUBLIC_ORIGIN_RE = re.compile(
    r"(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)"
    r"([A-Za-z0-9._-]+/[A-Za-z0-9._-]+?)(?:\.git)?"
)
PUBLIC_REPO_SLUG = "yotamleo-org/himmel"  # env-literal-ok: the pinned public repo identity is the security gate
PUBLIC_REFS = "refs/himmel-public/*"
REMOTE_FIELDS = (
    "row_id",
    "split",
    "severity",
    "critic_slug",
    "file_path",
    "line",
    "claim_text",
    "diff_hunk",
    "surrounding_context",
    "label",
    "strict_defect_label",
    "label_tier",
    "rationale_backed",
    "reason",
    "claim_cluster_id",
    "reason_code",
    "in_increment",
)
REMOTE_TEXT_FIELDS = ("claim_text", "diff_hunk", "surrounding_context", "reason", "file_path")
EGRESS_EVAL_TIMEOUT_S = 30
GIT_PUBLISH_TIMEOUT_S = 60
CLAIM_SCAN_TIMEOUT_S = 300
KNOWN_VERDICTS = ("allow", "allow+log", "conditional", "pending-operator", "deny")
STAGED_FILE_RE = re.compile(r"r(\d{6})\.(?:json|[a-z_]+\.txt)")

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


def clean_git_env():
    """Return a copy of os.environ with all repository-redirecting GIT_* variables removed."""
    env = dict(os.environ)
    for k in GIT_ENV_SCRUB_VARS:
        env.pop(k, None)
    return env

ALLOWED_HIMMEL_CODE_PREFIXES = (
    "scripts/",
    "docs/",
    "marketplace/",
    "plugins/",
    "templates/",
    "packaging/",
    ".github/",
    ".claude/",
    ".agents/",
    ".codex/",
)
ALLOWED_HIMMEL_CODE_EXACT = {
    "README.md",
    "CLAUDE.md",
    "AGENTS.md",
    "package.json",
    ".pre-commit-config.yaml",
    ".coderabbit.yaml",
}
FORBIDDEN_PATH_SEGMENTS = (
    "handovers/",
    "salus",
    "luna-personal",
    "gmail",
    "voice-audio",
    ".env",
    "secrets/",
    "credentials",
)

SEVERITY_MAP = {
    "crit": "crit",
    "critical": "crit",
    "imp": "imp",
    "important": "imp",
    "major": "imp",
    "sug": "sug",
    "minor": "sug",
    "suggestion": "sug",
}

BOILERPLATE_REASON_RE = re.compile(
    r"^("
    r"adjudicated( by /pr-check| round \d+)?\b.*|"
    r"thread resolved (after|by)\b.*|"
    r"promoted from agreed: no re-raise\b.*|"
    r"verdict appended after adjudication.*|"
    r"confirmed (and )?fixed( same round| by a later commit.*)?|"
    r"fixed (by /pr-check.*|(in|at|by) [0-9a-f]{7,40}(\s*\([^)]*\))?\.?)|"
    r"real gap,\s*deferred then fixed.*|"
    r"auto-promoted.*|"
    r"resolved in commit.*"
    r")$",
    re.IGNORECASE,
)
CEILING_REASON_RE = re.compile(r"^accepted ceiling c-\d+\b", re.IGNORECASE)
BRANCH_TICKET_RE = re.compile(r"([A-Za-z][A-Za-z0-9]+-\d+)")
FUNC_HEADER_RE = re.compile(
    r"^(\s*(?:async\s+def|def|class|function)\s+[A-Za-z_][A-Za-z0-9_]*|"
    r"\s*[A-Za-z_][A-Za-z0-9_]*\s*\(\)\s*\{|"
    r"##\s+\S)"
)

HOME_PATH_RE = re.compile(r"(?:/home/|/Users/|C:/Users/)[A-Za-z0-9._-]+")
EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}")
PRIVATE_REF_RE = re.compile(
    r"(?:[A-Za-z0-9_.~-]+[/\\])*(?:handovers[/\\]|salus|luna-personal|voice-audio|gmail)[A-Za-z0-9_.~/\\-]*",
    re.IGNORECASE,
)
SECRET_PATTERNS = (
    (re.compile(r"ya29\.[A-Za-z0-9._-]+"), "[REDACTED]"),
    (re.compile(r"sk-[A-Za-z0-9][A-Za-z0-9_-]{15,}"), "[REDACTED]"),
    (re.compile(r"gh[pousr]_[A-Za-z0-9]{20,}"), "[REDACTED]"),
    (re.compile(r"AKIA[0-9A-Z]{16}"), "[REDACTED]"),
    (re.compile(r"(Bearer|bearer)\s+[A-Za-z0-9._~+/=-]{16,}"), r"\1 [REDACTED]"),
    (re.compile(r"[0-9]{8,10}:[A-Za-z0-9_-]{35}"), "[REDACTED]"),
    (
        re.compile(r"([Aa][Pp][Ii][_-]?[Kk]ey|[Tt]oken|[Ss]ecret)\s*[:=]\s*[A-Za-z0-9._-]{12,}"),
        r"\1=[REDACTED]",
    ),
)


class ExportError(RuntimeError):
    """Raised when an export or safety invariant fails."""


def scrub_text(text):
    """Remove local filesystem user paths and credential-shaped tokens from text."""
    if not text:
        return ""
    cleaned = HOME_PATH_RE.sub("$HOME", str(text))
    for rx, repl in SECRET_PATTERNS:
        cleaned = rx.sub(repl, cleaned)
    return cleaned


def scrub_claim_text(text):
    return PRIVATE_REF_RE.sub("[PRIVATE_REF]", EMAIL_RE.sub("[EMAIL]", scrub_text(text)))


def normalize_file_anchor(path):
    """Canonicalize a repository-relative file path."""
    val = str(path or "").strip().replace("\\", "/")
    while val.startswith("./"):
        val = val[2:]
    if val.startswith("a/") or val.startswith("b/"):
        val = val[2:]
    val = re.sub(r":(?:l)?\d+(?:-\d+)?$", "", val, flags=re.IGNORECASE)
    return val


def is_allowed_himmel_code_path(path):
    """Return True only if path belongs strictly to the public himmel-code tree."""
    norm = normalize_file_anchor(path)
    if not norm or norm != str(path) or norm.startswith("/") or ".." in norm.split("/"):
        return False
    if any(ch in norm for ch in "\r\n\0"):
        return False
    low = norm.lower()
    for bad in FORBIDDEN_PATH_SEGMENTS:
        if bad in low:
            return False
    if norm in ALLOWED_HIMMEL_CODE_EXACT:
        return True
    return any(norm.startswith(p) for p in ALLOWED_HIMMEL_CODE_PREFIXES)


def strip_finding_decorations(raw_text):
    """Strip critic bullet prefix and trailing [file:line] coordinate from finding text."""
    txt = scrub_claim_text(raw_text or "").replace("\r\n", "\n").strip()
    txt = re.sub(r"^\s*-\s*\[[^\]]+\]\s*:\s*", "", txt)
    txt = re.sub(r"\s*\[[^\]\r\n]+:\d+(?:-\d+)?\]\s*$", "", txt)
    return txt.strip()


def _is_code_token(token):
    core = re.sub(r"^[^A-Za-z0-9_$]+|[^A-Za-z0-9_$]+$", "", token)
    if not core:
        return False
    if re.search(r"[a-z][A-Z]", core):
        return True
    if "_" in core:
        return True
    return bool(re.match(r"^[A-Za-z0-9_$]+(?:\.[A-Za-z0-9_$]+)+$", core))


def normalize_claim_for_cluster(raw_text):
    """Critic-agnostic normalized claim text matching finding-fingerprint semantics."""
    claim = strip_finding_decorations(raw_text)
    parts = re.split(r"(`[^`]*`)", claim)
    folded = []
    for idx, part in enumerate(parts):
        if idx % 2 == 1:
            folded.append(part)
        else:
            pieces = re.split(r"([^A-Za-z0-9_$.]+)", part)
            folded.append(
                "".join(
                    p if (pidx % 2 == 0 and _is_code_token(p)) else p.lower()
                    for pidx, p in enumerate(pieces)
                )
            )
    return re.sub(r"\s+", " ", "".join(folded)).strip()


def claim_cluster_digest(file_path, raw_text):
    """Compute a critic-independent SHA-256 digest over file anchor and normalized claim."""
    anchor = normalize_file_anchor(file_path)
    norm_claim = normalize_claim_for_cluster(raw_text)
    if not norm_claim:
        return ""
    return hashlib.sha256(f"{anchor} {norm_claim}".encode("utf-8")).hexdigest()[:24]


def is_substantive_reason(reason):
    """Return True when a disposition reason carries human/author technical rationale."""
    rsn = str(reason or "").strip()
    if not rsn:
        return False
    if CEILING_REASON_RE.match(rsn):
        return True
    if BOILERPLATE_REASON_RE.match(rsn):
        return False
    words = [w for w in re.split(r"\s+", rsn) if w]
    return len(words) >= 5 and len(rsn) >= 20


class GitBatchReader:
    """Persistent git cat-file --batch reader for fast, hermetic historical blob reads."""

    def __init__(self, repo):
        self.repo = repo
        self._proc = subprocess.Popen(
            ["git", "--no-replace-objects", "-C", repo, "cat-file", "--batch"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            env=clean_git_env(),
        )
        self._cache = {}

    def close(self):
        if self._proc is None:
            return
        try:
            if self._proc.stdin:
                self._proc.stdin.close()
            if self._proc.stdout:
                self._proc.stdout.close()
            self._proc.wait(timeout=5)
        except OSError:
            pass
        self._proc = None

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        self.close()

    def read_object(self, spec):
        """Return (obj_type, data_bytes) or (None, None) when missing."""
        if any(ch in spec for ch in "\r\n\0"):
            return (None, None)
        if spec in self._cache:
            return self._cache[spec]
        self._proc.stdin.write((spec + "\n").encode("utf-8"))
        self._proc.stdin.flush()
        header = self._proc.stdout.readline().decode("utf-8", errors="replace").strip()
        if not header or header.endswith(" missing"):
            res = (None, None)
            if len(self._cache) < 8192:
                self._cache[spec] = res
            return res
        parts = header.split()
        if len(parts) < 3:
            return (None, None)
        obj_type = parts[1]
        size = int(parts[2])
        payload = self._proc.stdout.read(size)
        self._proc.stdout.read(1)
        res = (obj_type, payload)
        if len(self._cache) < 8192:
            self._cache[spec] = res
        return res

    def first_parent(self, commit_sha):
        """Extract the first parent SHA from a commit object."""
        otype, raw = self.read_object(f"{commit_sha}^{{commit}}")
        if otype != "commit" or not raw:
            return None
        for line in raw.decode("utf-8", errors="replace").splitlines():
            if line == "":
                break
            if line.startswith("parent "):
                return line[7:].strip()
        return None

    def read_text_blob(self, commit_sha, rel_path):
        """Read UTF-8 text of rel_path at commit_sha, or None if absent."""
        if not commit_sha or not rel_path:
            return None
        otype, raw = self.read_object(f"{commit_sha}:{rel_path}")
        if otype != "blob" or raw is None:
            return None
        return raw.decode("utf-8", errors="replace")


def batch_resolve_commits(repo, candidates):
    """Return dict mapping candidate commit refs to verified 40-char commit SHAs."""
    clean = sorted(
        {
            c.strip()
            for c in candidates
            if isinstance(c, str) and c.strip() and not c.strip().startswith("-") and not re.search(r"\s", c.strip())
        }
    )
    if not clean:
        return {}
    proc = subprocess.run(
        ["git", "--no-replace-objects", "-C", repo, "cat-file", "--batch-check=%(objectname) %(objecttype)"],
        input="\n".join(clean) + "\n",
        capture_output=True,
        text=True,
        check=False,
        env=clean_git_env(),
    )
    if proc.returncode != 0:
        raise ExportError(f"git cat-file --batch-check failed (rc={proc.returncode})")
    out = {}
    for req_ref, resp_line in zip(clean, proc.stdout.splitlines()):
        parts = resp_line.split()
        if len(parts) == 2 and parts[1] == "commit":
            out[req_ref] = parts[0]
            out[parts[0]] = parts[0]
    return out


def extract_surrounding_context(file_text, target_line, max_chars=4200):
    """Build numbered prologue + enclosing function context around target_line."""
    if not file_text:
        return ""
    lines = file_text.splitlines()
    total = len(lines)
    if total == 0:
        return ""
    line_no = max(1, min(int(target_line or 1), total))

    prologue_end = min(25, total)
    func_start = max(1, line_no - 28)
    for idx in range(line_no - 1, max(-1, line_no - 90), -1):
        if FUNC_HEADER_RE.match(lines[idx]):
            func_start = max(1, idx + 1 - 3)
            break
    window_end = min(total, max(line_no + 32, func_start + 50))

    blocks = []
    if func_start > prologue_end + 2:
        prologue_fmt = [f"{i}: {lines[i - 1]}" for i in range(1, prologue_end + 1)]
        window_fmt = [f"{i}: {lines[i - 1]}" for i in range(func_start, window_end + 1)]
        blocks.append("\n".join(prologue_fmt) + "\n...\n" + "\n".join(window_fmt))
    else:
        merged_end = max(prologue_end, window_end)
        merged_fmt = [f"{i}: {lines[i - 1]}" for i in range(1, merged_end + 1)]
        blocks.append("\n".join(merged_fmt))

    joined = scrub_text("\n".join(blocks))
    if len(joined) <= max_chars:
        return joined
    kept = list(range(func_start, window_end + 1))
    while len(kept) > 1:
        kept.remove(max(kept, key=lambda i: (abs(i - line_no), i)))
        joined = scrub_text("\n".join(f"{i}: {lines[i - 1]}" for i in kept))
        if len(joined) <= max_chars:
            return joined
    return scrub_text(f"{line_no}: {lines[line_no - 1]}")[:max_chars]


def extract_diff_hunk(base_text, head_text, rel_path, target_line, max_chars=3600):
    """Compute unified diff between base_text and head_text, focusing near target_line."""
    b_lines = (base_text or "").splitlines()
    h_lines = (head_text or "").splitlines()
    diff_lines = list(
        difflib.unified_diff(
            b_lines,
            h_lines,
            fromfile=f"a/{rel_path}",
            tofile=f"b/{rel_path}",
            lineterm="",
            n=4,
        )
    )
    if not diff_lines:
        return ""
    header = diff_lines[:2]
    hunks = []
    cur = []
    cur_start = 1
    cur_end = 1
    hunk_re = re.compile(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@")
    for ln in diff_lines[2:]:
        m = hunk_re.match(ln)
        if m:
            if cur:
                hunks.append((cur_start, cur_end, cur))
            cur = [ln]
            cur_start = int(m.group(1))
            span = int(m.group(2)) if m.group(2) is not None else 1
            cur_end = cur_start + max(1, span)
        else:
            cur.append(ln)
    if cur:
        hunks.append((cur_start, cur_end, cur))
    if not hunks:
        return ""

    tline = int(target_line or 1)
    hunks.sort(
        key=lambda h: 0 if (h[0] - 8 <= tline <= h[1] + 8) else min(abs(tline - h[0]), abs(tline - h[1]))
    )
    picked = list(header)
    for _, _, hbody in hunks[:2]:
        picked.extend(hbody)
    out = scrub_text("\n".join(picked))
    if len(out) > max_chars:
        return out[:max_chars]
    return out


def load_benchmark_exclusions(seeds_key_path):
    """Load commit SHAs, canary token, and added-line fingerprints from the frozen benchmark."""
    forbidden_shas = set()
    forbidden_added_lines = set()
    if not seeds_key_path or not os.path.isfile(seeds_key_path):
        raise ExportError("benchmark key not found; benchmark exclusion cannot be verified")

    try:
        with open(seeds_key_path, encoding="utf-8") as fh:
            doc = json.load(fh)
    except (OSError, ValueError):
        raise ExportError("benchmark key is unreadable; benchmark exclusion cannot be verified") from None
    if not isinstance(doc, dict):
        raise ExportError("benchmark key is malformed; benchmark exclusion cannot be verified")
    canary = ""
    if "canary" in doc:
        raw_canary = doc["canary"]
        canary = raw_canary.strip() if isinstance(raw_canary, str) else ""
        if not canary:
            raise ExportError("benchmark key canary is malformed; benchmark exclusion cannot be verified")
    cases = doc.get("cases", {})
    if not isinstance(cases, dict):
        raise ExportError("benchmark key is malformed; benchmark exclusion cannot be verified")
    for case_obj in cases.values():
        if not isinstance(case_obj, dict):
            continue
        for sha_field in ("base", "fix", "head"):
            val = str(case_obj.get(sha_field) or "").strip()
            if val:
                forbidden_shas.add(val)

    fixtures_dir = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(seeds_key_path))), "fixtures")
    if os.path.isdir(fixtures_dir):
        for name in sorted(os.listdir(fixtures_dir)):
            if not name.endswith(".patch"):
                continue
            p = os.path.join(fixtures_dir, name)
            if not os.path.isfile(p):
                continue
            with open(p, encoding="utf-8", errors="replace") as fh:
                for ln in fh:
                    if ln.startswith("+") and not ln.startswith("+++"):
                        stripped = ln[1:].strip()
                        if len(stripped) >= 28:
                            forbidden_added_lines.add(stripped)
    if not (canary or forbidden_shas or forbidden_added_lines):
        raise ExportError("benchmark key carries no exclusion signal; benchmark exclusion cannot be verified")
    return canary, forbidden_shas, forbidden_added_lines


def _amend_instant(ts):
    try:
        parsed = datetime.datetime.fromisoformat(str(ts or "").strip().replace("Z", "+00:00"))
    except ValueError:
        return 0.0
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=datetime.timezone.utc)
    return parsed.timestamp()


def load_known_findings_rules(known_findings_path):
    """Load deterministic known-findings classes for baseline matching."""
    if not known_findings_path or not os.path.isfile(known_findings_path):
        return []
    with open(known_findings_path, encoding="utf-8") as fh:
        doc = json.load(fh)
    compiled = []
    for cls in doc.get("classes") or []:
        if not isinstance(cls, dict) or not cls.get("id"):
            continue
        pat = cls.get("match")
        rx = re.compile(pat, re.IGNORECASE) if isinstance(pat, str) and pat else None
        compiled.append(
            {
                "id": cls["id"],
                "kind": cls.get("kind") or "unknown",
                "globs": list(cls.get("globs") or []),
                "rx": rx,
            }
        )
    return compiled


def match_known_findings(rules, file_path, claim_text):
    """Return matching known-findings class ids and kinds for (file_path, claim_text)."""
    hits = []
    for rule in rules:
        if rule["globs"] and not any(_glob_match(file_path, g) for g in rule["globs"]):
            continue
        if rule["rx"] is not None and rule["rx"].search(claim_text):
            hits.append({"id": rule["id"], "kind": rule["kind"]})
    return hits


def _glob_match(path, pattern):
    if "**/" in pattern:
        alt = pattern.replace("**/", "")
        if fnmatch.fnmatch(path, alt):
            return True
    return fnmatch.fnmatch(path, pattern)


class UnionFind:
    """Disjoint-set structure for leak-free PR, ticket-chain, and fingerprint clustering."""

    def __init__(self, n):
        self.parent = list(range(n))

    def find(self, x):
        while self.parent[x] != x:
            self.parent[x] = self.parent[self.parent[x]]
            x = self.parent[x]
        return x

    def union(self, a, b):
        ra, rb = self.find(a), self.find(b)
        if ra != rb:
            if ra < rb:
                self.parent[rb] = ra
            else:
                self.parent[ra] = rb


def assign_chronological_clusters(records, train_frac=0.70, val_frac=0.15):
    """Group records by PR, branch ticket, and claim fingerprint, then split chronologically."""
    n = len(records)
    if n == 0:
        return
    uf = UnionFind(n)
    seen_keys = {}

    for idx, rec in enumerate(records):
        keys = []
        if rec.get("pr") is not None:
            keys.append(f"pr:{rec['pr']}")
        branch = rec.get("branch") or ""
        if branch:
            keys.append(f"branch:{branch.lower()}")
            m = BRANCH_TICKET_RE.search(branch)
            if m:
                keys.append(f"ticket:{m.group(1).upper()}")
        fp = rec.get("fingerprint") or ""
        if fp:
            keys.append(f"fp:{fp}")
        cdigest = rec.get("claim_cluster_id") or ""
        if cdigest:
            keys.append(f"claim:{cdigest}")
        if rec.get("head"):
            keys.append(f"head:{rec['head']}")

        for k in keys:
            if k in seen_keys:
                uf.union(seen_keys[k], idx)
            else:
                seen_keys[k] = idx

    clusters = collections.defaultdict(list)
    for idx in range(n):
        clusters[uf.find(idx)].append(idx)

    ordered_clusters = []
    for root_idx, member_indices in clusters.items():
        min_ts = min((records[i].get("ts") or "") for i in member_indices)
        rat_count = sum(1 for i in member_indices if records[i]["rationale_backed"])
        gid = hashlib.sha256(
            ",".join(sorted(records[i]["row_id"] for i in member_indices)).encode("utf-8")
        ).hexdigest()[:12]
        ordered_clusters.append((min_ts, gid, member_indices, max(1, rat_count)))

    ordered_clusters.sort(key=lambda item: (item[0], item[1]))
    total_weight = sum(item[3] for item in ordered_clusters)
    num_clusters = len(ordered_clusters)

    splits = []
    cum_weight = 0
    for _, _, _, weight in ordered_clusters:
        frac = cum_weight / total_weight
        if frac < train_frac:
            splits.append("train")
        elif frac < train_frac + val_frac:
            splits.append("val")
        else:
            splits.append("test_pr")
        cum_weight += weight

    if num_clusters == 2:
        splits = ["train", "test_pr"]
    elif num_clusters >= 3:
        splits[-1] = "test_pr"
        if "val" not in splits:
            first_test = splits.index("test_pr")
            splits[first_test if first_test < num_clusters - 1 else first_test - 1] = "val"
    else:
        splits = ["train"]

    for (_, gid, member_indices, _), split in zip(ordered_clusters, splits):
        for i in member_indices:
            records[i]["group_id"] = f"grp-{gid}"
            records[i]["split"] = split


def verify_zero_cluster_leakage(records):
    """Raise ExportError if any group_id, branch, or claim_cluster_id spans multiple splits."""
    for field in ("group_id", "claim_cluster_id"):
        seen = {}
        for rec in records:
            val = rec.get(field)
            if not val:
                continue
            sp = rec["split"]
            if val in seen and seen[val] != sp:
                raise ExportError(f"Split leakage detected on {field}={val}: {seen[val]} vs {sp}")
            seen[val] = sp


def run_gitleaks_check(target_dir):
    """Run gitleaks detect --no-git on target_dir and fail closed on any finding."""
    binary = shutil.which("gitleaks")
    if not binary:
        raise ExportError("gitleaks binary not found on PATH; cannot certify Colab export")
    if not os.path.isfile(GITLEAKS_CONFIG):
        raise ExportError("gitleaks config not found; cannot certify Colab export")
    try:
        proc = subprocess.run(
            [binary, "detect", "--no-git", "--source", target_dir, "--config", GITLEAKS_CONFIG,
             "--gitleaks-ignore-path", target_dir, "--no-banner", "--ignore-gitleaks-allow", "--redact"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=CLAIM_SCAN_TIMEOUT_S,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        raise ExportError("gitleaks check failed (unavailable)") from None
    if proc.returncode != 0:
        raise ExportError(f"gitleaks check failed (rc={proc.returncode})")


def colab_training_verdict(egress_eval=None):
    """Return "allow" only when the repo's own matrix evaluator allows the ruled cell."""
    def refuse(word):
        return ExportError(f"Colab export refused: egress matrix verdict {word}")

    if not LEDGER_CORPUS:
        raise refuse("unreadable")
    env = {k: v for k, v in os.environ.items() if not k.startswith("NODE_")}
    try:
        proc = subprocess.run(
            ["node", egress_eval or EGRESS_EVAL, LEDGER_CORPUS, "google-colab", "training"],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=EGRESS_EVAL_TIMEOUT_S,
            env=env,
            check=False,
        )
    except (OSError, ValueError, subprocess.SubprocessError):
        raise refuse("unreadable") from None
    verdict, tab, _ = proc.stdout.partition("\t")
    if proc.returncode != 0 or not tab or verdict not in KNOWN_VERDICTS:
        raise refuse("unreadable")
    if verdict != "allow":
        raise refuse(verdict)
    return verdict


def _git_lines(*args):
    """Run git under a scrubbed environment; return stdout lines or None on any failure."""
    try:
        proc = subprocess.run(
            ["git", *args],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=GIT_PUBLISH_TIMEOUT_S,
            env=clean_git_env(),
            check=False,
        )
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    if proc.returncode != 0:
        return None
    return proc.stdout.splitlines()


def published_commits(repo):
    """Return the set of commits reachable from refs/himmel-public/*, after proving origin is public."""
    refuse = "Colab export refused: cannot prove claims are public: "
    for push in ((), ("--push",)):
        urls = _git_lines("-C", repo, "remote", "get-url", *push, "--all", "origin")
        if not urls:
            raise ExportError(refuse + "origin is not the public himmel repository")
        for url in urls:
            m = PUBLIC_ORIGIN_RE.fullmatch(url)
            if not m or m.group(1).lower() != PUBLIC_REPO_SLUG:
                raise ExportError(refuse + "origin is not the public himmel repository")
    shas = _git_lines("--no-replace-objects", "-C", repo, "rev-list", f"--glob={PUBLIC_REFS}")
    if shas is None:
        raise ExportError(refuse + "published refs unreadable")
    return set(shas)


def project_remote(rec):
    """Return only the fields allowed to leave the machine."""
    return {k: rec[k] for k in REMOTE_FIELDS}


def _stage_write(path, data):
    try:
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        try:
            payload = data.encode("utf-8")
            while payload:
                payload = payload[os.write(fd, payload):]
        finally:
            os.close(fd)
    except (OSError, UnicodeError):
        raise ExportError("claim scan staging failed") from None


def scan_claims(remote_lines, remote_records, out_dir):
    """Scan each remote claim's encoded line and decoded text fields; return (count scanned, {position: rule ids})."""
    unavailable = ExportError("Colab export refused: per-claim secret scan unavailable")
    scan_dir = os.path.join(out_dir, "claim-scan")
    report_path = os.path.join(out_dir, "claim-scan-report.json")
    try:
        os.mkdir(scan_dir, 0o700)
    except OSError:
        raise ExportError("claim scan staging failed") from None
    for pos, (line, rec) in enumerate(zip(remote_lines, remote_records)):
        _stage_write(os.path.join(scan_dir, f"r{pos:06d}.json"), line)
        for field in REMOTE_TEXT_FIELDS:
            if rec.get(field):
                _stage_write(os.path.join(scan_dir, f"r{pos:06d}.{field}.txt"), str(rec[field]))
    control = "gh" + "p_" + "x7Kq2mVn9T" + "zRb4LpWc8J" + "dYf3HsGa6U" + "eN1oQi"
    _stage_write(os.path.join(scan_dir, "control.txt"), control)

    binary = shutil.which("gitleaks")
    if not binary:
        raise unavailable
    try:
        proc = subprocess.run(
            [binary, "detect", "--no-git", "--source", scan_dir, "--config", GITLEAKS_CONFIG,
             "--gitleaks-ignore-path", scan_dir, "--no-banner", "--ignore-gitleaks-allow", "--redact",
             "--report-format", "json", "--report-path", report_path],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=CLAIM_SCAN_TIMEOUT_S,
            check=False,
        )
        if proc.returncode != 1:
            raise unavailable
        with open(report_path, encoding="utf-8") as fh:
            report = json.load(fh)
    except (OSError, ValueError, subprocess.SubprocessError):
        raise unavailable from None
    if not isinstance(report, list):
        raise unavailable
    control_seen = False
    flagged = {}
    for item in report:
        if not isinstance(item, dict):
            raise unavailable
        name = os.path.basename(str(item.get("File") or ""))
        if name == "control.txt":
            control_seen = True
            continue
        m = STAGED_FILE_RE.fullmatch(name)
        if not m or int(m.group(1)) >= len(remote_records):
            raise unavailable
        flagged.setdefault(int(m.group(1)), set()).add(re.sub(r"[^A-Za-z0-9_.-]", "", str(item.get("RuleID") or "")))
    if not control_seen:
        raise unavailable
    return len(remote_records), {p: sorted(r) for p, r in flagged.items()}


def default_paths(repo=None):
    """Resolve repository root, default CR ledger, seeds key, and known-findings paths."""
    git_env = clean_git_env()
    try:
        top = subprocess.run(
            ["git", "-C", repo or ".", "rev-parse", "--show-toplevel"],
            capture_output=True,
            text=True,
            check=True,
            env=git_env,
        ).stdout.strip()
        common = subprocess.run(
            ["git", "-C", top, "rev-parse", "--path-format=absolute", "--git-common-dir"],
            capture_output=True,
            text=True,
            check=True,
            env=git_env,
        ).stdout.strip()
    except (subprocess.CalledProcessError, OSError) as exc:
        raise ExportError("cannot find a git repository for the default paths; pass --repo") from exc
    ledger = os.environ.get("CR_LEDGER") or os.path.join(common, "cr-critic-scores.jsonl")
    seeds = os.path.join(top, "scripts", "eval", "review-panel", "key", "seeds.json")
    kf = os.path.join(top, "scripts", "cr", "known-findings.json")
    return top, ledger, seeds, kf


def ledger_archives(ledger_path):
    """Return the compacted <stem>.*.jsonl.zst files beside the ledger, sorted by name."""
    parent, name = os.path.split(os.path.realpath(ledger_path))
    prefix = name.removesuffix(".jsonl") + "."
    try:
        names = os.listdir(parent)
    except OSError:
        raise ExportError("cannot list the CR ledger directory to look for archives") from None
    return [os.path.join(parent, n) for n in sorted(names) if n.startswith(prefix) and n[len(prefix):].endswith(".jsonl.zst")]


def read_archive_lines(path):
    """Decompress one ledger archive, or raise: a partial corpus must never export silently.

    No output is a failure too, because zstd exits 0 on a 0-byte file.
    """
    refusal = f"cannot read ledger archive {os.path.basename(path)}"
    try:
        proc = subprocess.run(["zstd", "-dcq", "--", path], capture_output=True, text=True,
                              encoding="utf-8", check=False)
    except FileNotFoundError:
        raise ExportError(f"{refusal}: zstd is not installed") from None
    except (OSError, ValueError):
        raise ExportError(refusal) from None
    if proc.returncode != 0 or not proc.stdout:
        raise ExportError(f"{refusal}: corrupt, truncated or empty")
    return [ln for ln in proc.stdout.split("\n") if ln.strip()]


def read_authorised_ledger(ledger_path):
    """Return ledger lines with unsigned lowering amends dropped, via ledger-amend-auth.js filterLines.

    Archived lines come first. A compaction archive repeats the rows it left in the
    live ledger, so identical lines are kept once when an archive is present.
    """
    with open(ledger_path, encoding="utf-8") as fh:
        lines = [ln for ln in fh.read().split("\n") if ln.strip()]
    archives = ledger_archives(ledger_path)
    if archives:
        archived = [ln for path in archives for ln in read_archive_lines(path)]
        lines = list(dict.fromkeys(archived + lines))

    def is_amend(ln):
        try:
            obj = json.loads(ln)
        except ValueError:
            return False
        return isinstance(obj, dict) and obj.get("kind") == "amend"

    if not any(is_amend(ln) for ln in lines):
        return lines
    prog = (
        "const l=JSON.parse(require('fs').readFileSync(0,'utf8'));"
        "process.stdout.write(JSON.stringify(require(process.argv[1]).filterLines(l)))"
    )
    env = {k: v for k, v in os.environ.items() if not k.startswith("NODE_")}
    try:
        proc = subprocess.run(
            ["node", "-e", prog, AMEND_AUTH],
            input=json.dumps(lines),
            capture_output=True,
            text=True,
            timeout=EGRESS_EVAL_TIMEOUT_S,
            env=env,
            check=False,
        )
        if proc.returncode != 0:
            raise ExportError("amend authorisation filter failed; ledger amends cannot be trusted")
        return json.loads(proc.stdout)
    except (OSError, ValueError, subprocess.SubprocessError):
        raise ExportError("amend authorisation filter unavailable; ledger amends cannot be trusted") from None


def pick_round_scope(scopes, finding_ts):
    """Return the latest round-scope row recorded at or before the finding, else the latest row."""
    if not scopes:
        return None
    earlier = [s for s in scopes if str(s.get("ts") or "") and str(s["ts"]) <= finding_ts]
    return max(reversed(earlier), key=lambda s: str(s["ts"])) if finding_ts and earlier else scopes[-1]


def in_increment_flag(value):
    """Map a stamped increment value to True (in), False (outside-delta, pre-existing) or None."""
    if value == "in":
        return True
    if value in ("outside-delta", "pre-existing"):
        return False
    return None


def _ledger_key(head, fid, artifact, perspective):
    return SEP.join([str(head or ""), str(fid or ""), str(artifact or "diff"), str(perspective or "off")])


def export_dataset(
    repo,
    ledger_path,
    seeds_key_path,
    known_findings_path,
    out_dir,
    run_gitleaks=True,
    egress_eval=None,
):
    """Write enriched local splits, then publish a remote bundle only through every egress gate."""
    try:
        os.makedirs(os.path.dirname(os.fspath(out_dir).rstrip(os.sep)) or ".", exist_ok=True)
        os.mkdir(out_dir, mode=0o700)
    except FileExistsError:
        raise ExportError("a fresh output directory is required; the existing path was not changed") from None

    if not os.path.isfile(ledger_path):
        raise ExportError(f"CR ledger not found: {ledger_path}")

    canary, forbidden_shas, forbidden_added_lines = load_benchmark_exclusions(seeds_key_path)
    kf_rules = load_known_findings_rules(known_findings_path)

    raw_rows = []
    for line in read_authorised_ledger(ledger_path):
        try:
            obj = json.loads(line)
        except ValueError:
            continue
        if isinstance(obj, dict):
            raw_rows.append(obj)

    amends = {}
    substantive_reasons = collections.defaultdict(list)
    responding = {}
    round_scopes = {}

    ordered_rows = sorted(
        enumerate(raw_rows),
        key=lambda item: (_amend_instant(item[1].get("ts")) if item[1].get("kind") == "amend" else 0.0, item[0]),
    )
    for r in (row for _, row in ordered_rows):
        kind = r.get("kind")
        if kind == "amend" and isinstance(r.get("set"), dict):
            k = _ledger_key(r.get("target_head"), r.get("finding_id"), r.get("artifact"), r.get("perspective"))
            merged = amends.setdefault(k, {})
            for r_candidate in (r.get("reason"), r["set"].get("reason")):
                if isinstance(r_candidate, str) and r_candidate.strip():
                    merged["reason"] = r_candidate.strip()
                    if is_substantive_reason(r_candidate):
                        substantive_reasons[k].append(r_candidate.strip())
            for sk, sv in r["set"].items():
                if sk != "reason":
                    merged[sk] = sv
        elif kind in ("avail", "attempt") and r.get("responding_model"):
            responding[(r.get("branch"), r.get("head"), r.get("model"), r.get("artifact") or "diff")] = (
                r["responding_model"]
            )
        elif kind == "round-scope" and r.get("head"):
            round_scopes.setdefault((r.get("branch") or "", r["head"]), []).append(r)

    candidate_refs = set()
    for r in raw_rows:
        if r.get("kind") == "finding" and r.get("head"):
            candidate_refs.add(str(r["head"]))
        elif r.get("kind") == "round-scope":
            for fld in ("head", "base_sha", "from"):
                if r.get(fld):
                    candidate_refs.add(str(r[fld]))
    resolved_commits = batch_resolve_commits(repo, candidate_refs)

    stats = collections.Counter()
    exported = []
    export_bases = []
    seen_dedup = set()

    with GitBatchReader(repo) as git_reader:
        for r in raw_rows:
            if r.get("kind") != "finding":
                continue
            stats["total_findings"] += 1
            if r.get("source") == "cr-thread-recorder":
                stats["excluded_thread_inferred"] += 1
                continue
            slug = str(r.get("model") or "").strip()
            if slug in ("citation-guard", "coderabbit-outside"):
                stats["excluded_synthetic_critic"] += 1
                continue

            raw_head = str(r.get("head") or "").strip()
            head_sha = resolved_commits.get(raw_head)
            if not head_sha:
                stats["excluded_missing_commit"] += 1
                continue

            k = _ledger_key(raw_head, r.get("finding_id"), r.get("artifact"), r.get("perspective"))
            eff = dict(r)
            eff.update(amends.get(k, {}))

            verdict = str(eff.get("verdict") or "").strip().lower()
            if verdict not in ("agreed", "fixed", "disproved"):
                stats["excluded_undecided_or_deferred"] += 1
                continue

            raw_text = str(eff.get("text") or "").strip()
            claim_text = strip_finding_decorations(raw_text)
            if not claim_text:
                stats["excluded_empty_text"] += 1
                continue

            file_path = normalize_file_anchor(eff.get("file"))
            if not is_allowed_himmel_code_path(file_path):
                stats["excluded_non_repo_path"] += 1
                continue

            if head_sha in forbidden_shas or raw_head in forbidden_shas:
                stats["excluded_benchmark_overlap"] += 1
                continue
            if canary and canary in raw_text:
                stats["excluded_benchmark_overlap"] += 1
                continue

            dedup_key = (head_sha, str(r.get("finding_id") or ""), file_path, claim_text)
            if dedup_key in seen_dedup:
                stats["excluded_duplicate"] += 1
                continue

            rscope = pick_round_scope(
                round_scopes.get((r.get("branch") or "", raw_head))
                or round_scopes.get((r.get("branch") or "", head_sha)),
                str(r.get("ts") or ""),
            )
            base_sha = None
            round_num = int(eff.get("round") or 0)
            if rscope:
                round_num = round_num or int(rscope.get("round") or 1)
                from_cand = resolved_commits.get(str(rscope.get("from") or ""))
                base_cand = resolved_commits.get(str(rscope.get("base_sha") or ""))
                base_sha = from_cand or base_cand
            if not base_sha:
                base_sha = git_reader.first_parent(head_sha)
            if base_sha and base_sha in forbidden_shas:
                stats["excluded_benchmark_overlap"] += 1
                continue

            head_blob = git_reader.read_text_blob(head_sha, file_path)
            base_blob = git_reader.read_text_blob(base_sha, file_path) if base_sha else None
            if head_blob is None and base_blob is None:
                stats["excluded_missing_blob"] += 1
                continue

            target_line = int(eff.get("line") or 1) if str(eff.get("line") or "").isdigit() else 1
            diff_hunk = extract_diff_hunk(base_blob, head_blob, file_path, target_line)
            surrounding_context = extract_surrounding_context(
                head_blob if head_blob is not None else base_blob,
                target_line,
            )

            if canary and (canary in diff_hunk or canary in surrounding_context):
                stats["excluded_benchmark_overlap"] += 1
                continue
            if forbidden_added_lines and any(
                fl in diff_hunk or fl in surrounding_context for fl in forbidden_added_lines
            ):
                stats["excluded_benchmark_overlap"] += 1
                continue

            own_reason = str(r.get("reason") or "").strip()
            sub_reasons = list(substantive_reasons.get(k, []))
            if is_substantive_reason(own_reason) and own_reason not in sub_reasons:
                sub_reasons.insert(0, own_reason)
            eff_reason = str(eff.get("reason") or "").strip()
            if is_substantive_reason(eff_reason) and eff_reason not in sub_reasons:
                sub_reasons.append(eff_reason)

            rationale_backed = len(sub_reasons) > 0
            best_reason = scrub_claim_text(sub_reasons[-1] if rationale_backed else eff_reason)
            sev = SEVERITY_MAP.get(str(eff.get("severity") or "").lower(), "sug")

            if verdict in ("agreed", "fixed"):
                label = 1
                if rationale_backed:
                    label_tier = "real_defect" if sev in ("crit", "imp") else "nit_concession"
                else:
                    label_tier = (
                        "boilerplate_agreed_blocking" if sev in ("crit", "imp") else "boilerplate_nit_concession"
                    )
            else:
                label = 0
                label_tier = "disproved_with_reason" if rationale_backed else "boilerplate_disproved"

            raw_code = eff.get("reason_code")
            reason_code = raw_code if isinstance(raw_code, str) and raw_code else None
            strict_defect_label = 1 if label_tier == "real_defect" else (0 if label == 0 else None)
            resp_model = responding.get(
                (r.get("branch"), raw_head, slug, r.get("artifact") or "diff"), ""
            )
            critic_full = f"{slug}:{resp_model}" if resp_model else slug
            cdigest = claim_cluster_digest(file_path, raw_text)
            row_id = hashlib.sha256(
                f"{head_sha}:{r.get('finding_id')}:{file_path}:{target_line}".encode("utf-8")
            ).hexdigest()[:16]
            seen_dedup.add(dedup_key)

            export_bases.append(base_sha)
            exported.append(
                {
                    "row_id": row_id,
                    "finding_id": str(r.get("finding_id") or ""),
                    "ts": str(r.get("ts") or ""),
                    "branch": str(r.get("branch") or ""),
                    "pr": eff.get("pr"),
                    "head": head_sha,
                    "round": round_num or 1,
                    "critic_slug": slug,
                    "critic_model": critic_full,
                    "severity": sev,
                    "file_path": file_path,
                    "line": target_line,
                    "claim_text": claim_text,
                    "diff_hunk": diff_hunk,
                    "surrounding_context": surrounding_context,
                    "verdict": verdict,
                    "label": label,
                    "strict_defect_label": strict_defect_label,
                    "label_tier": label_tier,
                    "rationale_backed": rationale_backed,
                    "reason": best_reason,
                    "fingerprint": str(r.get("fingerprint") or ""),
                    "claim_cluster_id": cdigest,
                    "reason_code": reason_code,
                    "in_increment": in_increment_flag(eff.get("increment")),
                    "known_finding_matches": match_known_findings(kf_rules, file_path, claim_text),
                }
            )

    assign_chronological_clusters(exported)
    verify_zero_cluster_leakage(exported)

    split_counts = {"train": 0, "val": 0, "test_pr": 0}
    rationale_split_counts = {"train": 0, "val": 0, "test_pr": 0}
    tier_counts = collections.Counter()

    for sp in ("train", "val", "test_pr"):
        with open(os.path.join(out_dir, f"{sp}.jsonl"), "x", encoding="utf-8",
                  opener=lambda path, flags: os.open(path, flags, 0o600)) as fh:
            for rec in exported:
                if rec["split"] != sp:
                    continue
                split_counts[sp] += 1
                if rec["rationale_backed"]:
                    rationale_split_counts[sp] += 1
                tier_counts[rec["label_tier"]] += 1
                fh.write(json.dumps(rec, ensure_ascii=False) + "\n")

    colab_dir = os.path.join(out_dir, "colab_export")
    extra = {"remote_records": 0}
    if not exported:
        os.mkdir(colab_dir, mode=0o700)
        for sp in ("train", "val", "test_pr"):
            with open(os.path.join(colab_dir, f"{sp}.jsonl"), "x", encoding="utf-8"):
                pass
        if run_gitleaks:
            run_gitleaks_check(colab_dir)
    else:
        if not run_gitleaks or not os.access(GITLEAKS_CONFIG, os.R_OK):
            raise ExportError("Colab export refused: secret scan unavailable")
        colab_training_verdict(egress_eval)
        published = published_commits(repo)
        remote = []
        excluded_head = excluded_base = 0
        for rec, base in zip(exported, export_bases):
            if rec["head"] not in published:
                excluded_head += 1
            elif base is not None and base not in published:
                excluded_base += 1
            else:
                remote.append(project_remote(rec))
        if not remote:
            raise ExportError(
                "Colab export refused: cannot prove claims are public: "
                "no exported claim is on a published commit; fetch the public refs first"
            )
        remote_lines = [json.dumps(p, ensure_ascii=False) for p in remote]
        scanned, flagged = scan_claims(remote_lines, remote, out_dir)
        flagged_rules = sorted({rule for rules in flagged.values() for rule in rules})
        if flagged:
            kept = [(p, ln) for pos, (p, ln) in enumerate(zip(remote, remote_lines)) if pos not in flagged]
            remote = [p for p, _ in kept]
            remote_lines = [ln for _, ln in kept]
            stats["excluded_secret_scan"] = len(flagged)
        if not remote:
            raise ExportError(
                f"Colab export refused: per-claim secret scan flagged all {scanned} claim(s) (rules: {','.join(flagged_rules)})"
            )

        staging_dir = os.path.join(out_dir, "colab_export.uncertified")
        os.mkdir(staging_dir, mode=0o700)
        for sp in ("train", "val", "test_pr"):
            with open(os.path.join(staging_dir, f"{sp}.jsonl"), "x", encoding="utf-8",
                      opener=lambda path, flags: os.open(path, flags, 0o600)) as fh:
                for proj, line in zip(remote, remote_lines):
                    if proj["split"] == sp:
                        fh.write(line + "\n")
        run_gitleaks_check(staging_dir)
        os.rename(staging_dir, colab_dir)
        extra = {
            "remote_records": len(remote),
            "remote_excluded_unpublished_head": excluded_head,
            "remote_excluded_unpublished_base": excluded_base,
            "egress": {"corpus": LEDGER_CORPUS, "provider": "google-colab", "purpose": "training",
                       "verdict": "allow", "decision": "1945"},
            "claim_scan": {"scanner": "gitleaks", "scanned": scanned, "flagged": len(flagged),
                           "excluded": len(flagged), "rules": flagged_rules, "control": True},
        }

    manifest = {
        "total_findings_scanned": stats["total_findings"],
        "exported_total": len(exported),
        "rationale_backed_total": sum(1 for r in exported if r["rationale_backed"]),
        "splits": split_counts,
        "rationale_splits": rationale_split_counts,
        "label_tiers": dict(tier_counts),
        "excluded_benchmark_overlap": stats["excluded_benchmark_overlap"],
        "excluded_non_repo_path": stats["excluded_non_repo_path"],
        "excluded_missing_commit": stats["excluded_missing_commit"],
        "excluded_thread_inferred": stats["excluded_thread_inferred"],
        "excluded_undecided_or_deferred": stats["excluded_undecided_or_deferred"],
        "excluded_secret_scan": stats["excluded_secret_scan"],
        "gitleaks_verified": bool(run_gitleaks),
        **extra,
    }
    with open(os.path.join(out_dir, "manifest.json"), "x", encoding="utf-8") as fh:
        json.dump(manifest, fh, indent=2, sort_keys=True)
    return manifest


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out-dir", required=True, help="Fresh output directory for JSONL splits and manifest; must not exist.")
    ap.add_argument("--repo", default=None, help="Git repository root.")
    ap.add_argument("--ledger", default=None, help="Path to cr-critic-scores.jsonl.")
    ap.add_argument("--seeds-key", default=None, help="Path to frozen review-panel seeds.json for exclusion.")
    ap.add_argument("--known-findings", default=None, help="Path to known-findings.json.")
    ap.add_argument("--no-gitleaks", action="store_true", help="Skip gitleaks check (hermetic tests only; refuses any nonempty remote bundle).")
    args = ap.parse_args(argv)

    try:
        explicit = all((args.repo, args.ledger, args.seeds_key, args.known_findings))
        def_repo, def_ledger, def_seeds, def_kf = (None,) * 4 if explicit else default_paths(args.repo)
        manifest = export_dataset(
            repo=args.repo or def_repo,
            ledger_path=args.ledger or def_ledger,
            seeds_key_path=args.seeds_key or def_seeds,
            known_findings_path=args.known_findings or def_kf,
            out_dir=args.out_dir,
            run_gitleaks=not args.no_gitleaks,
        )
        print(json.dumps(manifest, indent=2, sort_keys=True))
        return 0
    except ExportError as exc:
        sys.stderr.write(f"export-cr-training-data: {exc}\n")
        return 2


if __name__ == "__main__":
    sys.exit(main())
