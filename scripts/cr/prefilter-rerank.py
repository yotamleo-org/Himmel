#!/usr/bin/env python3
"""Post-critic shadow-mode confidence annotator for code-review findings."""

import argparse
import bisect
import collections
import hashlib
import importlib.util
import json
import math
import os
import re
import socket
import sys
import tempfile
import time

os.environ["CUDA_VISIBLE_DEVICES"] = ""
os.environ["ORT_DISABLE_ALL_TELEMETRY"] = "1"
os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["TRANSFORMERS_OFFLINE"] = "1"

HERE = os.path.dirname(os.path.abspath(__file__))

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

PANEL_SECTION_RE = re.compile(r"^##\s+(Critical Issues|Important Issues|Suggestions)\b")
PANEL_SECTION_SEV = {
    "Critical Issues": "crit",
    "Important Issues": "imp",
    "Suggestions": "sug",
}
PANEL_BULLET_RE = re.compile(
    r"^-\s*\[([A-Za-z0-9._-]+)-(\d+)\]:\s*(.*?)\s*\[([^\]\s]+):(\d+(?:-\d+)?)\]\s*$"
)
CITATION_RE = re.compile(r"\s*\[[^\]\s]+:\d+(?:-\d+)?\]\s*$")
MODE_ENV = "HIMMEL_CR_PREFILTER_MODE"
DEMOTE_TAG = "[prefilter-demoted]"
DEMOTE_ACTIONS = ("shadow_demote_sug", "shadow_suppress_reraise")


def block_outbound_network():
    def _denied(*_args, **_kwargs):
        raise OSError("prefilter-rerank: outbound network access is forbidden at runtime")

    socket.create_connection = _denied
    socket.socket.connect = _denied
    socket.socket.connect_ex = _denied


def valid_threshold(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def load_calibration(model_dir):
    cal_path = os.path.join(model_dir, "calibration.json")
    if not os.path.isfile(cal_path):
        return {}, "uncalibrated"
    with open(cal_path, encoding="utf-8") as fh:
        cal = json.load(fh)
    if not isinstance(cal, dict):
        return {}, "uncalibrated"
    return cal, "calibrated" if valid_threshold(cal.get("threshold")) else "uncalibrated"


def default_model_dir():
    """Return the local directory holding gitignored prefilter ONNX weights."""
    env = (os.environ.get("HIMMEL_CR_PREFILTER_DIR") or "").strip()
    if env:
        return env
    return os.path.join(os.path.expanduser("~"), ".himmel", "models", "cr-prefilter")


def maybe_reexec_into_model_venv(model_dir):
    """Re-exec into <model_dir>/.venv/bin/python once when system Python lacks onnxruntime."""
    if os.environ.get("_HIMMEL_PREFILTER_REEXEC") == "1":
        return
    if (
        importlib.util.find_spec("onnxruntime") is not None
        and importlib.util.find_spec("tokenizers") is not None
    ):
        return
    venv_py = os.path.join(model_dir, ".venv", "bin", "python")
    if os.path.isfile(venv_py) and os.access(venv_py, os.X_OK):
        os.environ["_HIMMEL_PREFILTER_REEXEC"] = "1"
        os.execv(venv_py, [venv_py, os.path.abspath(__file__), *sys.argv[1:]])


def load_exporter_helpers():
    """Load shared claim-normalization and git-context helpers from export-cr-training-data.py."""
    exp_path = os.path.join(HERE, "export-cr-training-data.py")
    if not os.path.isfile(exp_path):
        return None
    spec = importlib.util.spec_from_file_location("export_cr_training_data", exp_path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def strip_claim(raw_text):
    """Strip critic slug bullet prefix and trailing [file:line] citation."""
    txt = str(raw_text or "").replace("\r\n", "\n").strip()
    txt = re.sub(r"^\s*-\s*\[[^\]]+\]\s*:\s*", "", txt)
    txt = re.sub(r"\s*\[[^\]\r\n]+:\d+(?:-\d+)?\]\s*$", "", txt)
    return txt.strip()


def normalize_claim_pair_key(file_path, claim_text, exp_mod=None):
    """Return canonical (file, normalized_claim) tuple for deterministic re-raise matching."""
    if exp_mod is not None:
        return (
            exp_mod.normalize_file_anchor(file_path),
            exp_mod.normalize_claim_for_cluster(claim_text),
        )
    fp = str(file_path or "").strip().lstrip("./")
    cl = re.sub(r"\s+", " ", strip_claim(claim_text).lower()).strip()
    return (fp, cl)


def parse_panel_markdown(md_path):
    """Parse findings from critic-panel.sh Markdown output."""
    rows = []
    cur_sev = None
    with open(md_path, encoding="utf-8") as fh:
        for line_idx, raw_line in enumerate(fh):
            line = raw_line.rstrip("\r\n")
            sec_m = PANEL_SECTION_RE.match(line)
            if sec_m:
                cur_sev = PANEL_SECTION_SEV[sec_m.group(1)]
                continue
            if line.startswith("## "):
                cur_sev = None
                continue
            if cur_sev is None:
                continue
            bm = PANEL_BULLET_RE.match(line)
            if not bm:
                continue
            slug, num, body, fpath, line_tok = bm.groups()
            first_line = int(line_tok.split("-")[0])
            rows.append(
                {
                    "finding_id": f"{slug}-{num}",
                    "severity": cur_sev,
                    "file_path": fpath,
                    "line": first_line,
                    "claim_text": body.strip(),
                    "md_line": line_idx,
                }
            )
    return rows


def tag_markdown_lines(md_path, line_indexes):
    with open(md_path, encoding="utf-8") as fh:
        lines = fh.readlines()
    for idx in line_indexes:
        text = lines[idx].rstrip("\n")
        cite = CITATION_RE.search(text)
        lines[idx] = f"{text[:cite.start()]} {DEMOTE_TAG}{text[cite.start():]}" + lines[idx][len(text):]
    fd, tmp_path = tempfile.mkstemp(dir=os.path.dirname(os.path.abspath(md_path)))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.writelines(lines)
        os.replace(tmp_path, md_path)
    finally:
        if os.path.exists(tmp_path):
            os.remove(tmp_path)


def enrich_rows_from_git(rows, repo, head_sha, exp_mod):
    """Populate missing diff_hunk and surrounding_context from repo at head_sha."""
    if not repo or not head_sha or exp_mod is None:
        return
    resolved = exp_mod.batch_resolve_commits(repo, [head_sha]).get(head_sha)
    if not resolved:
        return
    with exp_mod.GitBatchReader(repo) as reader:
        parent_sha = reader.first_parent(resolved)
        for r in rows:
            if r.get("diff_hunk") and r.get("surrounding_context"):
                continue
            fp = exp_mod.normalize_file_anchor(r.get("file_path") or r.get("file") or "")
            if not fp:
                continue
            h_blob = reader.read_text_blob(resolved, fp)
            b_blob = reader.read_text_blob(parent_sha, fp) if parent_sha else None
            if h_blob is None and b_blob is None:
                continue
            tline = int(r.get("line") or 1)
            if not r.get("diff_hunk"):
                r["diff_hunk"] = exp_mod.extract_diff_hunk(b_blob, h_blob, fp, tline)
            if not r.get("surrounding_context"):
                r["surrounding_context"] = exp_mod.extract_surrounding_context(
                    h_blob if h_blob is not None else b_blob,
                    tline,
                )


def format_encoder_inputs(row):
    """Build provenance-free (query, document) strings for cross-encoder scoring."""
    fpath = str(row.get("file_path") or row.get("file") or "").strip()
    line_no = int(row.get("line") or 1)
    claim = strip_claim(row.get("claim_text") or row.get("text") or "")
    diff_hunk = str(row.get("diff_hunk") or "")[:1300]
    surrounding = str(row.get("surrounding_context") or "")[:1500]
    query = f"Code review claim on {fpath} (line {line_no}): {claim}"
    doc = (
        f"File: {fpath}\n"
        f"Reviewed Diff Hunk:\n{diff_hunk}\n\n"
        f"Surrounding File Context:\n{surrounding}"
    )
    return query, doc


class StubBackend:
    """Deterministic linear keyword scorer for hermetic unit testing."""

    def __init__(self, model_dir, threshold_override=None):
        cfg_path = os.path.join(model_dir, "stub_weights.json")
        cfg = {}
        if os.path.isfile(cfg_path):
            with open(cfg_path, encoding="utf-8") as fh:
                cfg = json.load(fh)
        self.model_id = cfg.get("model_id", "linear_stub")
        self.calibration_status = (
            "calibrated" if valid_threshold(cfg.get("threshold")) and threshold_override is None else "uncalibrated"
        )
        self.threshold = (
            float(threshold_override)
            if threshold_override is not None
            else float(cfg.get("threshold", 0.45))
        )
        self.bias = float(cfg.get("bias", 0.0))
        self.pos_terms = [t.lower() for t in cfg.get("positive_terms", [])]
        self.neg_terms = [t.lower() for t in cfg.get("negative_terms", [])]

    def score_one(self, row):
        q, d = format_encoder_inputs(row)
        combined = f"{q}\n{d}".lower()
        logit = self.bias
        for t in self.pos_terms:
            if t in combined:
                logit += 1.2
        for t in self.neg_terms:
            if t in combined:
                logit -= 1.5
        return 1.0 / (1.0 + math.exp(-logit))


class ScopeCreepHead:
    """Shadow-only scope-creep scorer: a linear term head read from <model-dir>/scope_creep.json."""

    def __init__(self, cfg_path):
        with open(cfg_path, encoding="utf-8") as fh:
            cfg = json.load(fh)
        self.bias = float(cfg.get("bias", 0.0))
        self.pos_terms = [t.lower() for t in cfg.get("positive_terms", [])]
        self.neg_terms = [t.lower() for t in cfg.get("negative_terms", [])]

    def score_one(self, row):
        q, d = format_encoder_inputs(row)
        combined = f"{q}\n{d}".lower()
        logit = self.bias
        logit += 1.2 * sum(1 for t in self.pos_terms if t in combined)
        logit -= 1.5 * sum(1 for t in self.neg_terms if t in combined)
        return 1.0 / (1.0 + math.exp(-logit))


class OnnxCrossEncoderBackend:
    """Local INT8 ONNX CPU cross-encoder backend."""

    def __init__(self, model_dir, threshold_override=None, max_threads=8):
        import numpy as np
        import onnxruntime as ort
        from tokenizers import Tokenizer

        self._np = np
        cal, self.calibration_status = load_calibration(model_dir)
        if threshold_override is not None:
            self.calibration_status = "uncalibrated"

        self.model_id = cal.get("model_id", "local-int8-onnx")
        self.max_length = int(cal.get("max_length", 768))
        if self.max_length < 1:
            raise RuntimeError(f"calibration max_length must be >= 1, got {self.max_length}")
        self.threshold = (
            float(threshold_override)
            if threshold_override is not None
            else float(cal.get("threshold", 0.35))
        )

        tok_path = os.path.join(model_dir, "tokenizer.json")
        onnx_path = os.path.join(model_dir, "model_int8.onnx")
        self.tokenizer = Tokenizer.from_file(tok_path)
        self.tokenizer.no_padding()
        self.tokenizer.enable_truncation(max_length=self.max_length)

        opts = ort.SessionOptions()
        opts.intra_op_num_threads = max(1, min(int(max_threads), os.cpu_count() or 4))
        opts.inter_op_num_threads = 1
        opts.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
        self.session = ort.InferenceSession(
            onnx_path,
            sess_options=opts,
            providers=["CPUExecutionProvider"],
        )
        self.input_names = {inp.name for inp in self.session.get_inputs()}

    def score_one(self, row):
        np = self._np
        q, d = format_encoder_inputs(row)
        enc = self.tokenizer.encode(q, d)
        n_ids, n_mask = len(enc.ids), len(enc.attention_mask)
        if n_ids > self.max_length or n_mask > self.max_length or n_ids != n_mask:
            raise RuntimeError(
                f"tokenizer encoding exceeds max_length={self.max_length} "
                f"(ids={n_ids}, attention_mask={n_mask}); refusing to run ONNX"
            )
        ids = np.array([enc.ids], dtype=np.int64)
        mask = np.array([enc.attention_mask], dtype=np.int64)
        feed = {"input_ids": ids}
        if "attention_mask" in self.input_names:
            feed["attention_mask"] = mask
        if "token_type_ids" in self.input_names:
            feed["token_type_ids"] = np.zeros_like(ids)
        logits = self.session.run(None, feed)[0]
        flat = np.asarray(logits, dtype=np.float64).reshape(-1)
        if flat.size == 1:
            val = float(flat[0])
            return 1.0 / (1.0 + math.exp(-max(-40.0, min(40.0, val))))
        e0 = math.exp(float(flat[0]) - float(max(flat[0], flat[1])))
        e1 = math.exp(float(flat[1]) - float(max(flat[0], flat[1])))
        return e1 / (e0 + e1)


def is_escape_protected(row):
    """Return True when finding carries an escape-class or deferred-escape tag."""
    for key in ("escape_class", "fu_class", "deferred_escape"):
        val = row.get(key)
        if isinstance(val, bool) and val:
            return True
        if isinstance(val, str) and val.strip():
            return True
    for key in ("tags", "labels"):
        tags = row.get(key)
        if isinstance(tags, list):
            for t in tags:
                s = str(t).lower()
                if "escape" in s or s.startswith("class-"):
                    return True
    return False


def decide_shadow_action(sev, escape_flag, is_reraise, score, threshold, backend_active):
    """Apply hard blocking/escape protection and shadow-only sug annotation rules."""
    if sev in ("crit", "imp"):
        return "keep_blocking", "blocking_severity"
    if escape_flag:
        return "keep_protected", "escape_class"
    if sev is None:
        return "keep_unscored", "unknown_severity"
    if not backend_active or score is None:
        return "keep_unscored", None
    if is_reraise and score < threshold:
        return "shadow_suppress_reraise", None
    if score < threshold:
        return "shadow_demote_sug", None
    return "keep_sug", None


SHADOW_LEDGER_ENV = "HIMMEL_CR_PREFILTER_SHADOW_LOG"
REAL_VERDICTS = frozenset(("agreed", "fixed", "deferred"))
FP_VERDICTS = frozenset(("disproved",))
TABLE_OUTCOMES = ("agreed", "fixed", "disproved", "deferred")
TABLE_GROUPS = ("keep", "demote", "unscored", "uncalibrated", "ambiguous")
TABLE_COLUMNS = TABLE_OUTCOMES + ("unresolved", "missing", "ambiguous")
PROXY_DEFINITION = (
    "precision, recall, fp_cut_pct and critical_defect_recall treat agreed, fixed and deferred as a proxy "
    "for real; an agreed, fixed or deferred finding is not a verified defect. The suggestions table keeps "
    "them apart: resolved = agreed + fixed + disproved."
)


def file_sha256(path):
    if not path or not os.path.isfile(path):
        return None
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def model_weights_path(model_dir, backend_status):
    if backend_status == "active_onnx_int8_cpu":
        return os.path.join(model_dir, "model_int8.onnx")
    if backend_status == "active_stub":
        return os.path.join(model_dir, "stub_weights.json")
    return None


def predicted_action(score, threshold):
    if score is None or threshold is None:
        return "unscored"
    return "keep" if score >= threshold else "demote"


def build_shadow_row(row, pr, head, model_sha, backend, score, sev, calibration, ts, mode, action, reason, demoted):
    threshold = backend.threshold if backend is not None else None
    return {
        "v": 1,
        "ts": ts,
        "host": socket.gethostname(),
        "source": "prefilter-rerank",
        "kind": "prefilter-shadow",
        "mode": mode,
        "pr": row.get("pr") if row.get("pr") is not None else pr,
        "head": row.get("head") or head,
        "finding_id": row.get("finding_id"),
        "model_sha256": model_sha,
        "threshold": threshold,
        "raw_score": score,
        "predicted_action": predicted_action(score, threshold),
        "severity": sev,
        "calibration_status": calibration if backend is not None else "uncalibrated",
        "action": action,
        "protected_reason": reason,
        "annotation": "not_written" if demoted else "none",
    }


def append_shadow_rows_or_warn(path, rows):
    if not rows:
        return
    try:
        os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
        payload = "".join(json.dumps(r, sort_keys=True) + "\n" for r in rows)
        with open(path, "a", encoding="utf-8") as fh:
            fh.write(payload)
    except OSError as exc:
        sys.stderr.write(f"prefilter-rerank: shadow log not written ({exc})\n")


def _head_key(head):
    return str(head or "").strip().lower()


def _read_jsonl(path):
    out = []
    with open(path, encoding="utf-8") as fh:
        for ln in fh:
            if not ln.strip():
                continue
            try:
                obj = json.loads(ln)
            except ValueError:
                continue
            if isinstance(obj, dict):
                out.append(obj)
    return out


def _severity(value):
    return SEVERITY_MAP.get(str(value or "").strip().lower())


def _amend_key(branch, head, r):
    return (
        branch or "",
        _head_key(head),
        r.get("finding_id"),
        r.get("artifact") or "diff",
        r.get("perspective") or "off",
    )


def _head_matches(head, heads):
    if not re.fullmatch(r"[a-f0-9]{7,39}", head):
        return [head]
    start = bisect.bisect_left(heads, head)
    end = bisect.bisect_right(heads, head.ljust(40, "f"))
    return heads[start:end] or [head]


def load_ledger_verdicts(ledger_path, predictions):
    rows = _read_jsonl(ledger_path)
    known = {_head_key(r.get("head")) for r in predictions}
    known.update(_head_key(r.get("head")) for r in rows if r.get("kind") == "finding")
    known.update(_head_key(r.get("target_head") or r.get("head")) for r in rows if r.get("kind") == "amend")
    heads = sorted(head for head in known if re.fullmatch(r"[a-f0-9]{40}", head))
    instances = collections.defaultdict(set)
    scopes = collections.Counter()
    ambiguous = set()
    for r in rows:
        if r.get("kind") != "finding":
            continue
        matches = _head_matches(_head_key(r.get("head")), heads)
        for head in matches:
            key = _amend_key(r.get("branch"), head, r)
            if len(matches) > 1:
                ambiguous.add((head, r.get("finding_id")))
            if key not in instances:
                scopes[key[1:]] += 1
            identity = (r.get("file"), r.get("line"), r.get("fingerprint"), r.get("model"))
            instances[key].add((identity, r.get("verdict") or "", _severity(r.get("severity"))))

    amends = collections.defaultdict(list)
    for r in rows:
        if r.get("kind") == "amend" and isinstance(r.get("set"), dict):
            matches = _head_matches(_head_key(r.get("target_head") or r.get("head")), heads)
            for head in matches:
                amends[_amend_key("", head, r)].append((r, len(matches) > 1))

    outcomes = collections.defaultdict(set)
    for (branch, head, fid, artifact, perspective), findings in instances.items():
        key = (head, fid)
        changes = {}
        candidates = amends.get(("", head, fid, artifact, perspective), ())
        for amend, uncertain in sorted(candidates, key=lambda pair: str(pair[0].get("ts") or "")):
            if amend.get("branch") and amend["branch"] != branch:
                continue
            across_branches = not amend.get("branch") and scopes[(head, fid, artifact, perspective)] > 1
            if uncertain or len(findings) > 1 or across_branches:
                ambiguous.add(key)
                for _, verdict, severity in findings:
                    outcomes[key].add((verdict, severity))
                    if "severity" in amend["set"]:
                        outcomes[key].add((verdict, _severity(amend["set"]["severity"])))
            else:
                changes.update(amend["set"])
        for _, verdict, severity in findings:
            if "severity" in changes:
                severity = _severity(changes["severity"])
            outcomes[key].add((changes.get("verdict", verdict) or "", severity))

    found = {}
    for key, values in outcomes.items():
        found[key] = {
            "verdict": next(iter(values))[0] if len(values) == 1 else None,
            "ambiguous": key in ambiguous or len(values) > 1,
            "severities": {sev for _, sev in values if sev},
        }
    return found, heads


def _ratio(num, den, scale=1.0, digits=4):
    return round(scale * num / den, digits) if den else None


def _usable(r):
    return r.get("calibration_status") == "calibrated" and r.get("predicted_action") in ("keep", "demote")


def _agreed_value(rows, field):
    values = {r[field] for r in rows if r.get(field)}
    if not values:
        return "unknown"
    return values.pop() if len(values) == 1 else "ambiguous"


def _suggestion_report(table, not_suggestion, severity_unknown):
    by_prediction = {}
    for group in TABLE_GROUPS:
        cells = {name: table[group][name] for name in TABLE_COLUMNS}
        cells["total"] = sum(cells.values())
        cells["resolved"] = cells["agreed"] + cells["fixed"] + cells["disproved"]
        cells["disproved_rate"] = _ratio(cells["disproved"], cells["resolved"])
        by_prediction[group] = cells
    disproved = sum(by_prediction[g]["disproved"] for g in ("keep", "demote"))
    resolved = sum(by_prediction[g]["resolved"] for g in ("keep", "demote"))
    return {
        "total": sum(cells["total"] for cells in by_prediction.values()),
        "not_suggestion": not_suggestion,
        "severity_unknown": severity_unknown,
        "by_prediction": by_prediction,
        "severity_only_baseline": {
            "disproved": disproved,
            "resolved": resolved,
            "disproved_rate": _ratio(disproved, resolved),
        },
    }


def eval_shadow(shadow_path, ledger_path):
    predictions = _read_jsonl(shadow_path)
    verdicts, heads = load_ledger_verdicts(ledger_path, predictions)
    groups = collections.defaultdict(list)
    ambiguous_heads = set()
    c = collections.Counter(input_rows=0, excluded_unkeyed=0, superseded_rows=0, shadow_rows=0,
                            excluded_uncalibrated=0, excluded_unscored=0, unmatched_in_ledger=0,
                            unresolved_verdict=0, ambiguous=0, joined=0, tp=0, fp=0, tn=0, fn=0)
    for r in sorted(predictions, key=lambda r: (_usable(r), str(r.get("ts") or ""))):
        c["input_rows"] += 1
        if not _head_key(r.get("head")) or r.get("finding_id") is None:
            c["excluded_unkeyed"] += 1
            continue
        head = _head_key(r.get("head"))
        matches = _head_matches(head, heads)
        if len(matches) == 1:
            head = matches[0]
        else:
            ambiguous_heads.add(head)
        groups[(head, r.get("finding_id"))].append(r)
    table = collections.defaultdict(collections.Counter)
    actions = collections.defaultdict(lambda: {"action": collections.Counter(), "annotation": collections.Counter()})
    not_suggestion = severity_unknown = crit_real = crit_kept = 0
    critical_ambiguous = False
    for key, rows in groups.items():
        r = rows[-1]
        c["shadow_rows"] += 1
        c["superseded_rows"] += len(rows) - 1
        peers = [x for x in rows if _usable(x) == _usable(r)
                 and x.get("calibration_status") == r.get("calibration_status")]
        collided = _usable(r) and len({x["predicted_action"] for x in peers}) > 1
        led = verdicts.get(key)
        predicted_severities = {_severity(x.get("severity")) for x in peers} - {None}
        severities = (led and led["severities"]) or predicted_severities
        if collided or (led and led["ambiguous"]):
            severities = severities | predicted_severities
        severity = next(iter(severities)) if len(severities) == 1 else None

        if collided:
            group = "ambiguous"
        elif r.get("calibration_status") != "calibrated":
            group = "uncalibrated"
        else:
            group = r["predicted_action"] if _usable(r) else "unscored"
        for field in ("action", "annotation"):
            actions[group][field][_agreed_value(peers, field)] += 1

        if key[0] in ambiguous_heads or (led and led["ambiguous"]):
            outcome = "ambiguous"
            if _usable(r) and ("crit" in severities or key[0] in ambiguous_heads):
                critical_ambiguous = True
        elif led is None:
            outcome = "missing"
        else:
            outcome = led["verdict"] if led["verdict"] in TABLE_OUTCOMES else "unresolved"
        if severity == "sug":
            table[group][outcome] += 1
        elif severity is None:
            severity_unknown += 1
        else:
            not_suggestion += 1

        if r.get("calibration_status") != "calibrated":
            c["excluded_uncalibrated"] += 1
        elif collided:
            c["ambiguous"] += 1
            if "crit" in severities:
                critical_ambiguous = True
        elif not _usable(r):
            c["excluded_unscored"] += 1
        elif outcome == "ambiguous":
            c["ambiguous"] += 1
        elif led is None:
            c["unmatched_in_ledger"] += 1
        elif led["verdict"] not in REAL_VERDICTS | FP_VERDICTS:
            c["unresolved_verdict"] += 1
        else:
            real = led["verdict"] in REAL_VERDICTS
            kept = r["predicted_action"] == "keep"
            c["joined"] += 1
            c[("tp" if real else "fp") if kept else ("fn" if real else "tn")] += 1
            if real and severity == "crit":
                crit_real += 1
                crit_kept += kept
    return {
        "counts": dict(c),
        "precision": _ratio(c["tp"], c["tp"] + c["fp"]),
        "recall": _ratio(c["tp"], c["tp"] + c["fn"]),
        "fp_cut_pct": _ratio(c["tn"], c["tn"] + c["fp"], scale=100.0, digits=2),
        "critical_defect_recall": None if critical_ambiguous else _ratio(crit_kept, crit_real),
        "critical_defects_joined": crit_real,
        "note": "real = agreed|fixed|deferred, false positive = disproved; calibrated rows only",
        "proxy_definition": PROXY_DEFINITION,
        "suggestions": _suggestion_report(table, not_suggestion, severity_unknown),
        "actions_by_prediction": {group: {k: dict(v) for k, v in fields.items()} for group, fields in actions.items()},
    }


def percentile(sorted_vals, pct):
    if not sorted_vals:
        return 0.0
    idx = min(len(sorted_vals) - 1, max(0, int(math.ceil((pct / 100.0) * len(sorted_vals))) - 1))
    return round(float(sorted_vals[idx]), 3)


def _parse_args(argv):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--input-jsonl", default=None, help="Input findings JSONL file (or - for stdin).")
    ap.add_argument("--panel-markdown", default=None, help="Parse findings from critic-panel Markdown file.")
    ap.add_argument("--output-jsonl", default=None, help="Output path for shadow-annotated JSONL (or -).")
    ap.add_argument(
        "--shadow-log",
        default=os.environ.get(SHADOW_LEDGER_ENV) or None,
        help="Append one content-free score/decision row per finding to this JSONL (opt-in; env "
        + SHADOW_LEDGER_ENV + ").",
    )
    ap.add_argument(
        "--tag-in-place",
        action="store_true",
        help="In active mode (the default; env " + MODE_ENV + "=shadow turns it off), tag demoted sug bullets in the --panel-markdown file.",
    )
    ap.add_argument("--pr", default=None, help="PR number recorded on shadow-log rows.")
    ap.add_argument("--eval-shadow", default=None, help="Shadow-log JSONL to join against --ledger and report on.")
    ap.add_argument("--ledger", default=None, help="CR ledger JSONL holding the author verdicts (with --eval-shadow).")
    ap.add_argument("--model-dir", default=None, help="Override model weights directory.")
    ap.add_argument("--backend", choices=("auto", "onnx", "stub"), default="auto")
    ap.add_argument("--threshold", type=float, default=None, help="Override confidence threshold for sug.")
    ap.add_argument("--repo", default=None, help="Optional git repo root for context enrichment.")
    ap.add_argument("--head", default=None, help="Optional reviewed commit SHA for context enrichment.")
    ap.add_argument(
        "--prior-disproved-claim",
        action="append",
        default=[],
        help="Prior disproved 'file_path|claim_text' entry for re-raise tagging.",
    )
    ap.add_argument(
        "--prior-disproved-jsonl",
        default=None,
        help="Optional JSONL of prior disproved findings for re-raise tagging.",
    )
    return ap.parse_args(argv)


def _load_input_rows(args, exp_mod):
    if args.panel_markdown:
        rows = parse_panel_markdown(args.panel_markdown)
    elif args.input_jsonl == "-":
        rows = [json.loads(ln) for ln in sys.stdin if ln.strip()]
    else:
        with open(args.input_jsonl, encoding="utf-8") as fh:
            rows = [json.loads(ln) for ln in fh if ln.strip()]

    if args.repo and args.head:
        enrich_rows_from_git(rows, args.repo, args.head, exp_mod)
    return rows


def _load_prior_disproved(args, exp_mod):
    prior_disproved = set()
    for raw_pair in args.prior_disproved_claim:
        if "|" in raw_pair:
            fp, cl = raw_pair.split("|", 1)
            prior_disproved.add(normalize_claim_pair_key(fp, cl, exp_mod))
    if args.prior_disproved_jsonl and os.path.isfile(args.prior_disproved_jsonl):
        with open(args.prior_disproved_jsonl, encoding="utf-8") as fh:
            for ln in fh:
                if ln.strip():
                    pr = json.loads(ln)
                    if pr.get("verdict") == "disproved" or pr.get("label") == 0:
                        prior_disproved.add(
                            normalize_claim_pair_key(
                                pr.get("file_path") or pr.get("file"),
                                pr.get("claim_text") or pr.get("text"),
                                exp_mod,
                            )
                        )
    return prior_disproved


def _open_backend(args, model_dir, onnx_file, tok_file):
    if args.backend == "stub":
        return StubBackend(model_dir, threshold_override=args.threshold), "active_stub", 0
    if args.backend in ("auto", "onnx"):
        if os.path.isfile(onnx_file) and os.path.isfile(tok_file):
            if (
                importlib.util.find_spec("onnxruntime") is not None
                and importlib.util.find_spec("tokenizers") is not None
            ):
                return OnnxCrossEncoderBackend(model_dir, threshold_override=args.threshold), "active_onnx_int8_cpu", 0
            if args.backend == "onnx":
                sys.stderr.write("prefilter-rerank: onnxruntime/tokenizers unavailable\n")
                return None, None, 2
            return None, "noop_missing_runtime", 0
        if args.backend == "onnx":
            sys.stderr.write(f"prefilter-rerank: missing model_int8.onnx or tokenizer.json in {model_dir}\n")
            return None, None, 2
    return None, "noop_missing_weights", 0


def _load_scope_head(model_dir):
    scope_cfg = os.path.join(model_dir, "scope_creep.json")
    if not os.path.isfile(scope_cfg):
        return None
    try:
        return ScopeCreepHead(scope_cfg)
    except (OSError, ValueError, TypeError, AttributeError):
        sys.stderr.write("prefilter-rerank: scope_creep.json unreadable; shadow_scope_creep stays null\n")
        return None


def main(argv=None):
    args = _parse_args(argv)
    mode = os.environ.get(MODE_ENV, "active")
    if mode not in ("active", "shadow"):
        sys.stderr.write("prefilter-rerank: unknown " + MODE_ENV + " (want active or shadow); using shadow mode\n")
        mode = "shadow"

    if args.eval_shadow:
        if not args.ledger:
            sys.stderr.write("prefilter-rerank: --eval-shadow needs --ledger\n")
            return 2
        sys.stdout.write(json.dumps(eval_shadow(args.eval_shadow, args.ledger), indent=2, sort_keys=True) + "\n")
        return 0

    if not args.output_jsonl:
        sys.stderr.write("prefilter-rerank: --output-jsonl is required\n")
        return 2
    if not args.input_jsonl and not args.panel_markdown:
        sys.stderr.write("prefilter-rerank: one of --input-jsonl or --panel-markdown is required\n")
        return 2

    model_dir = args.model_dir or default_model_dir()
    onnx_file = os.path.join(model_dir, "model_int8.onnx")
    tok_file = os.path.join(model_dir, "tokenizer.json")
    if args.backend in ("auto", "onnx") and os.path.isfile(onnx_file) and os.path.isfile(tok_file):
        maybe_reexec_into_model_venv(model_dir)

    block_outbound_network()
    exp_mod = load_exporter_helpers()
    rows = _load_input_rows(args, exp_mod)
    prior_disproved = _load_prior_disproved(args, exp_mod)
    backend, backend_status, backend_rc = _open_backend(args, model_dir, onnx_file, tok_file)
    if backend_rc:
        return backend_rc
    scope_head = _load_scope_head(model_dir)

    backend_calibration = backend.calibration_status if backend is not None else "not_scored"
    latencies_ms = []
    action_counts = collections.Counter()
    annotated = []
    shadow_rows = []
    demoted_lines = []
    tag_pending = []
    shadow_head = args.head
    if args.shadow_log and args.repo and args.head and exp_mod is not None:
        shadow_head = exp_mod.batch_resolve_commits(args.repo, [args.head]).get(args.head) or args.head
    model_sha = None
    if args.shadow_log:
        try:
            model_sha = file_sha256(model_weights_path(model_dir, backend_status))
        except OSError as exc:
            sys.stderr.write(f"prefilter-rerank: model hash unavailable for the shadow log ({exc})\n")
    shadow_ts = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())

    for row in rows:
        md_line = row.pop("md_line", None)
        out_row = dict(row)
        sev = SEVERITY_MAP.get(str(row.get("severity") or "").strip().lower())
        out_row["severity"] = sev if sev else row.get("severity")
        fpath = row.get("file_path") or row.get("file") or ""
        ctext = row.get("claim_text") or row.get("text") or ""
        is_reraise = normalize_claim_pair_key(fpath, ctext, exp_mod) in prior_disproved
        esc_flag = is_escape_protected(row)

        score = None
        if backend is not None and sev is not None:
            t0 = time.perf_counter()
            score = round(float(backend.score_one(row)), 6)
            latencies_ms.append((time.perf_counter() - t0) * 1000.0)

        action, prot_reason = decide_shadow_action(
            sev=sev,
            escape_flag=esc_flag,
            is_reraise=is_reraise,
            score=score,
            threshold=backend.threshold if backend is not None else None,
            backend_active=(backend is not None),
        )
        action_counts[action] += 1
        out_row["confidence_score"] = score
        out_row["shadow_mode"] = mode != "active"
        demoted = mode == "active" and backend_calibration == "calibrated" and action in DEMOTE_ACTIONS
        out_row["prefilter_demoted"] = demoted
        if demoted and md_line is not None:
            demoted_lines.append(md_line)
        out_row["shadow_action"] = action
        out_row["protected_reason"] = prot_reason
        out_row["prior_disproved_reraise"] = is_reraise
        out_row["shadow_scope_creep"] = (
            round(float(scope_head.score_one(row)), 6) if scope_head is not None else None
        )
        out_row["backend_status"] = backend_status
        out_row["calibration_status"] = backend_calibration if score is not None else "not_scored"
        annotated.append(out_row)
        if args.shadow_log:
            shadow_rows.append(
                build_shadow_row(
                    row, args.pr, shadow_head, model_sha, backend, score, sev,
                    backend_calibration, shadow_ts, mode, action, prot_reason, demoted,
                )
            )
            if demoted and md_line is not None:
                tag_pending.append(shadow_rows[-1])

    try:
        if args.tag_in_place and demoted_lines:
            tag_markdown_lines(args.panel_markdown, demoted_lines)
            for shadow_row in tag_pending:
                shadow_row["annotation"] = "written"
    finally:
        if args.shadow_log:
            append_shadow_rows_or_warn(args.shadow_log, shadow_rows)

    if args.output_jsonl == "-":
        for r in annotated:
            sys.stdout.write(json.dumps(r, ensure_ascii=False) + "\n")
    else:
        with open(args.output_jsonl, "w", encoding="utf-8") as fh:
            for r in annotated:
                fh.write(json.dumps(r, ensure_ascii=False) + "\n")
        sorted_lat = sorted(latencies_ms)
        summary = {
            "backend_status": backend_status,
            "calibration_status": backend_calibration if latencies_ms else "not_scored",
            "model_id": backend.model_id if backend is not None else None,
            "threshold": backend.threshold if backend is not None else None,
            "shadow_mode": mode != "active",
            "total_findings": len(annotated),
            "actions": dict(action_counts),
            "latency_ms": {
                "scored_count": len(sorted_lat),
                "total_ms": round(sum(sorted_lat), 2),
                "p50_ms": percentile(sorted_lat, 50),
                "p95_ms": percentile(sorted_lat, 95),
            },
        }
        sys.stdout.write(json.dumps(summary, indent=2, sort_keys=True) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
