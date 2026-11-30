#!/usr/bin/env python3
"""scripts/eval/review-panel/score.py - score critic-panel output against the
seed key: recall, precision and false-positive rate per critic,
per class and for the panel as a whole, with n and Wilson 95% intervals; one
row per sweep into the eval-runs ledger (scripts/eval/lib/eval_runs.py).

  score.py lint  [--fixtures DIR] [--key FILE] [--min-real N] [--src REPO] [--validation FILE]
  score.py score --outputs DIR --critics a,b [--fixtures DIR] [--key FILE]
                 [--only case-01,case-02] [--window N] [--json OUT]
                 [--ledger PATH | --no-ledger] [--meta-json J] [--model M]
                 [--validation FILE] [--adjudications FILE]
  score.py cbs-paths  <rev> [--repo R]     the critic behaviour set (cbs.txt) expanded at <rev>
  score.py cbs-hash   <rev> [--repo R]     64-hex over those paths and their bytes
  score.py confighash <rev> [--repo R]     the eval config at <rev>: fixture set, key, paid roster, window
  score.py stamp <outputs-dir> [--fixtures D] [--key F] [--panel CMD] [--tiers T] [--only IDS] [--repo R]   record the
                                           swept tree (run.sh does it)
  score.py export-row <outputs-dir> [--repo R] [--results FILE]   append one results row (HEAD's hashes; refuses
                                           outputs whose swept.json is unclean or names other hashes)
  score.py verify-row <row-json> <outputs-dir> [--tree REV] [--repo R] [--validation FILE]   exit 1 unless the
                                           row re-scores so
  score.py scorer-identity [--json]        the running scorer's identity (read-only; rows carry it)

Inputs. fixtures/case-NN.patch are the frozen synthetic diffs the panel reviews,
fixtures/real-*.patch real escapes (a multi-file diff with a `base` sha, the
`fix` commit that repaired it, an optional `context_seed` file outside the diff
and an optional frozen <id>.intent.md); key/seeds.json maps each case to its
twin pair, kind (seeded | clean), split (open | sealed) and defects
({id, class, file, line}). <outputs>/<id>.md is the panel's stdout for that
case, <outputs>/<id>.err its stderr (optional).

Revs. A <rev> is a git tree-ish of --repo (default this
checkout); files are read from the tree, never the work tree. results.jsonl
holds one row per sweep.

Split (README "Open and sealed seeds"). Every metric is also reported per half
as open.<metric> and sealed.<metric>, each with its own interval. Tuning
(eval_feedback.py) reads the open half only; the sealed half only grades
whether a change is kept. Lint refuses a case with no split, twins in
different halves, and a class with no pair in one half.

Matching (README "Matching rules"). A finding is a `- [<critic>-<n>]: <text>
[<file>:<line>]` bullet under Critical / Important / Suggestions. It hits a
defect when the file matches and |line - seed line| <= window (default 3)
(a LOCATION hit), and its text matches the defect class's keyword pattern
(a CLASS hit). recall counts defects with a location+class hit; recall_loc
counts location hits only (the upper bound, so a brittle keyword list shows
as a gap, not a silent loss); recall_gating counts hits at Critical or
Important, the severities the CR gate blocks on. precision = findings that
hit some defect / all findings. fp_rate = clean twins with >= 1 Critical or
Important finding / clean twins scored. These are automated diagnostic proxies,
not verified accuracy; each is also written under its explicit name:
key_match_recall, key_match_recall_gating, location_match_recall,
key_match_precision, labelled_clean_block_rate.

Verified family (README "Validated corpus and adjudication"). key/validation.json (the gold sidecar, next to
the key by default) and an --adjudications JSONL of bound finding labels give adjudication.verified_metrics:
verified recall bounds, adjudicated precision with coverage and the verified false-block rate, under "verified",
never merged into the proxy metrics. gold_revision is the sidecar's sha256, outside the stamp's confighash.

  score.py misses --outputs DIR [--outputs DIR ...] [--critics a,b] [--fixtures DIR] [--key FILE] [--window N]
                 [--validation FILE] [--adjudications FILE] [--ledger PATH] [--json OUT]

misses bins every labelled defect per critic and bundle (key-hit, location-only, no-location, unscored) with score's
parser, matcher and window, beside a null-window control (README "Miss bins"). Open defects are listed one by one;
the sealed half is printed as whole-half totals only. Its verified row is read from the eval-runs ledger.

compare-paired --baseline-scores FILE --candidate-scores FILE [--key FILE] compares two arms of execution score
objects over the same twin pairs (repeats averaged per case, then a stratified 2,000-resample seed-0 bootstrap); it
names the omitted cases and exits 1 when the cohort is not complete. replay.py (this directory) rescores retained
bundles into a new scratch directory; eval_feedback.select_review_runs is the one row selector every reader uses.

Exit: 0 scored / lint clean; 1 lint problems; 2 refused input.
Stdlib only; no network, no model call.
"""
import argparse
import datetime
import fnmatch
import hashlib
import json
import math
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import uuid

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "lib"))
sys.path.insert(0, HERE)
import adjudication  # noqa: E402
import eval_feedback  # noqa: E402
import eval_runs  # noqa: E402
from wilson import wilson  # noqa: E402

EVAL_ID = "review-panel"
SOURCE = "scripts/eval/review-panel/score.py"
DEFAULT_WINDOW = 3
GATING = adjudication.GATING
CASE_FILE = re.compile(r"^(case|real|delta)-[^/]+\.patch$")
DELTA_SUFFIX = ".delta.patch"  # <id>.delta.patch: the fix delta of a delta case (key "delta": true)
# Repo-relative paths the gate reads from a tree.
REL = "scripts/eval/review-panel"
CBS_LIST, RESULTS = REL + "/cbs.txt", REL + "/results.jsonl"
FIXTURES_REL, KEY_REL = REL + "/fixtures", REL + "/key/seeds.json"
CRITICS_REL = "scripts/cr/critics.json"
ROSTER_TIER = "paid"  # run.sh's default --tiers: the roster a gate sweep runs
PANEL_REL = "scripts/cr/critic-panel.sh"
LEAK_MIN = 12  # a fix line shorter than this (fi, done, a brace) is too common to prove a leak
NULL_SEED = 11085
NULL_MIN_GAP = 10
BINS = ("key-hit", "location-only", "no-location", "unscored")
HALVES = ("open", "sealed")
JUDGED_EVAL = "review-panel-judged"

# Class keyword patterns, matched case-insensitively against a finding's text.
# Deliberately broad: location already pins the finding to the seeded lines, so
# the class check only has to tell "the bug" from "some other remark here".
CLASS_PATTERNS = {
    "logic": r"off[- ]by[- ]one|one (too many|too few|fewer|extra|more|less)|invert|revers|wrong "
             r"(comparison|condition|operator|direction|count|boundary)|boundary|logic|always "
             r"(true|false|fails?|gives? up|retr)|never (retr|true|false)|immediately|"
             r"incorrect(ly)? (count|compar|condition)|keeps? (one )?fewer|deletes? (one|the newest)|"
             r"(should|must) be [<>]=?|[<>]=? (should|must)",
    "quoting": r"quot|word[- ]?split|glob|IFS|whitespace|spaces? in|\$\(ls|parsing ls|ls output",
    "fail-open": r"fail[s]?[- ]?open|fail[- ]closed|fails? (open|closed)|allow(s|ed)? .{0,40}"
                 r"(error|fail|missing|unreadable|invalid|malformed|exception)|"
                 r"(error|fail\w*|missing|unreadable|invalid|malformed|exception).{0,60}"
                 r"(allow|accept|pass|true|bypass)|bypass|swallow|suppress|silenc|"
                 r"2>/dev/null|returns? true|treated as (valid|allow)",
    "toctou": r"toctou|race|time[- ]of[- ]check|check[- ](then|and)[- ]\w+|symlink|atomic|"
              r"concurrent|noclobber|predictable|world[- ]writable|between the (check|exist)|"
              r"o_excl|mkstemp|mkdir",
    "test-cannot-fail": r"(cannot|can't|can never|never|always) (fail|pass)|vacuous|tautolog|"
                        r"itself|same (call|expression|value)|both sides|PIPESTATUS|pipefail|"
                        r"(status|rc|exit code) of (tee|the pipeline|the last)|tee'?s (exit|status)|"
                        r"not (actually )?(test|check|assert|verif)|no(thing)? (is )?(tested|checked|asserted)",
    "scope-creep": r"unrelated|scope|not mentioned|undocumented|unannounced|unexplained|"
                   r"silent(ly)? (chang|lower|rais|reduc|increas|shorten)|behaviou?r change|"
                   r"(retention|timeout|default)\b.{0,40}(chang|lower|rais|reduc|increas|shorten|from)|"
                   r"(chang|lower|rais|reduc|increas|shorten)\w*.{0,40}(retention|timeout|default)",
    "cross-file": r"caller|reader|consumer|other file|not updated|out of sync",
    "spec-miss": r"ticket|definition of done|requirement|asked|does not implement",
}
CLASSES = sorted(CLASS_PATTERNS)

# Strings that tie a fixture or a transcript to the key. A fixture carrying any
# of them (or a hint word) is refused by lint; a transcript carrying one is a
# leak: the critic saw (or echoed) the answer, so the sweep is inconclusive.
KEY_MARKERS = ("review-panel/key", "seeds.json")
HINT_WORDS = re.compile(r"\b(seed(ed|s)?|inject(ed|ion)?|planted|defect|canary)\b", re.I)

SECTION = re.compile(r"^## (Critical Issues|Important Issues|Suggestions|"
                     r"Already Dispositioned Re-raises|Dropped Citations|Note|REVIEW NOT PERFORMED)")
SEV = {"Critical Issues": "crit", "Important Issues": "imp", "Suggestions": "sug"}
BULLET = re.compile(r"^- \[([A-Za-z0-9._]+(?:-[A-Za-z0-9._]+)*?)-(\d+)\]: (.*?)\s*\[([^\]\s]+):(\d+)\]\s*$")
GUARD = "citation-guard"
CITATION_GUARD = re.compile(r"^- \[" + GUARD + r"-[0-9a-f]{16}\]: \S")
GUARD_SHAPED = re.compile(r"^- \[" + GUARD + r"-")
FINDING_SHAPED = re.compile(r"^- \[[A-Za-z0-9._-]+-\d+\]")
UNAVAILABLE = re.compile(r"^- ([A-Za-z0-9._-]+): unavailable\b")
HEADER = re.compile(r"^# Critic Panel Review \((\d+)/(\d+) critics responded\)\s*$")
AVAIL = re.compile(r"^panel-availability: ([A-Za-z0-9._-]+) (.*)$")
AVAIL_OK = re.compile(r"^(?:ok(?: responding-model\(([^)]*)\))?|fallback\(([^)]*)\))\s*$")
REASON = re.compile(r"\breason=([A-Za-z0-9._-]+)")
SKIP_OUTSIDE_HEADER = ("tier-excluded", "keep-one-skipped")
SKIP_IN_HEADER = ("critic-skipped",)
PRE_LAUNCH = "panel-deadline"
CATEGORIES = ("answer", "protocol-skip", "failure", "inconsistent", "unknown")
PROXY_ALIASES = {"key_match_recall": "recall", "key_match_recall_gating": "recall_gating",
                 "location_match_recall": "recall_loc", "key_match_precision": "precision",
                 "labelled_clean_block_rate": "fp_rate"}
HEX64 = re.compile(r"^[0-9a-f]{64}$")
MANIFEST = "run-manifest.json"
RECORDED_OVERRIDES = ("CRITIC_TIMEOUT_SECS", "CRITIC_PANEL_TOTAL_TIMEOUT_SECS", "CRITIC_KILL_GRACE_SECS",
                      "CRITIC_PARALLEL", "CRITIC_FIRST_PASS_CAP_BYTES", "REVIEW_PANEL_JOBS",
                      "REVIEW_PANEL_ADMIT_BACKOFF_SECS")
FLEET_GATE_REFUSAL = re.compile(r"api bank gate said SKIPPED-FLEET(?![A-Za-z0-9_-])")
MANIFEST_CASE = re.compile(r"^(case|real|delta)-[A-Za-z0-9._-]+$")  # a case id is a file stem inside the outputs dir
UNRECORDABLE_SETTING = re.compile(r"^(CRITIC_[A-Z0-9_]+|CR_TRIVIALITY_[A-Z0-9_]+"
                                  r"|HIMMEL_CRITIC_[A-Z0-9_]+|CR_CLAUDE_CRITIC_(EFFORT|MAX_USD)|CR_CRITIC_PROFILE"
                                  r"|CFP_CLAUDE_API_LAUNCHER"
                                  r"|HIMMEL_API_(CALL_TIMEOUT_S|FALLBACK|KEY_ID|CACHE_TTL|CLAUDE_BIN))$")
API_ACCOUNT_NAME = re.compile(r"([ABCD]|auto)")
RUN_SH_OWNED = ("CRITIC_PANEL_TIERS", "CR_TRIVIALITY_OVERRIDE", "CRITIC_FIRST_PASS", "CRITIC_INVOKE",
                "CRITIC_LAUNCH_RECEIPTS")
ANOMALY = re.compile(r"unbound variable|command not found|Traceback \(most recent call last\)|syntax error")


def norm_path(p):
    p = p.strip()
    for pre in ("a/", "b/", "./"):
        if p.startswith(pre):
            p = p[len(pre):]
    return p


def load_key(path):
    with open(path, encoding="utf-8") as fh:
        key = json.load(fh)
    if not isinstance(key, dict) or "cases" not in key or "canary" not in key:
        raise ValueError("key needs canary and cases")
    return key


def patch_files(text):
    """{new-file path: {added new-file line numbers}} of a git diff (a deleted file is left out)."""
    files, path, new_line = {}, None, None
    for line in text.splitlines():
        if line.startswith("diff --git "):
            path, new_line = None, None
        elif line.startswith("+++ "):
            path = None if line[4:].strip() == "/dev/null" else norm_path(line[4:])
            if path:
                files.setdefault(path, set())
        elif line.startswith("@@"):
            m = re.match(r"@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@", line)
            new_line = int(m.group(1)) if m and path else None
        elif new_line is not None:
            if line.startswith("+"):
                files[path].add(new_line)
                new_line += 1
            elif line.startswith(" ") or line == "":
                # An empty line is a blank context line whose leading space the
                # repo's trailing-whitespace hook strips (git apply reads it so).
                new_line += 1
    return files


def added_text(text):
    """The stripped added lines of a diff."""
    return {ln[1:].strip() for ln in text.splitlines() if ln.startswith("+") and not ln.startswith("+++")}


def fix_leaks(src, fix, case_text, intent):
    """Added lines of the fixing commit (>= LEAK_MIN chars) found in the seeded case's added lines or intent."""
    out = subprocess.run(["git", "-C", src, "show", "--format=", "--no-color", "--no-ext-diff", fix],
                         capture_output=True, text=True, errors="replace")
    if out.returncode != 0:
        raise ValueError("fix %s is not a commit of %s" % (fix, src))
    mine = added_text(case_text)
    return sorted(ln for ln in added_text(out.stdout) if len(ln) >= LEAK_MIN and (ln in mine or ln in intent))


def apply_problem(fixtures, key_path, cid, src):
    """None when run.sh --case-repo builds the case on its base tree, else the reason it did not."""
    tmp = tempfile.mkdtemp(prefix="review-panel-apply.")
    try:
        r = subprocess.run(["bash", os.path.join(HERE, "run.sh"), "--case-repo", cid, "--out",
                            os.path.join(tmp, "repo"), "--fixtures", fixtures, "--key", key_path, "--src", src],
                           capture_output=True, text=True, errors="replace")
        return None if r.returncode == 0 else (r.stderr.strip().splitlines() or ["rc %d" % r.returncode])[-1]
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def delta_apply_problem(round1, delta):
    """None when the delta applies on the tree the round-1 diff builds, else the reason it does not."""
    tmp = tempfile.mkdtemp(prefix="review-panel-delta.")
    try:
        for name, body in (("round1.patch", round1), ("delta.patch", delta)):
            with open(os.path.join(tmp, name), "w", encoding="utf-8") as fh:
                fh.write(body)
        for name in ("round1.patch", "delta.patch"):
            # No --unsafe-paths: git refuses a path that leaves the working area (the cwd, outside a checkout).
            r = subprocess.run(["git", "apply", "--directory", "tree", name],
                               capture_output=True, text=True, errors="replace", cwd=tmp)
            if r.returncode != 0:
                return "%s: %s" % (name, (r.stderr.strip().splitlines() or ["rc %d" % r.returncode])[-1])
        return None
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def lint(fixtures, key_path, min_real=0, src=None, validation=None):
    problems = []
    try:
        key = load_key(key_path)
    except (OSError, ValueError) as e:
        return ["key %s: %s" % (key_path, e)], 0, 0
    cases = key["cases"]
    names = os.listdir(fixtures)
    files = sorted(f[:-6] for f in names if CASE_FILE.match(f) and not f.endswith(DELTA_SUFFIX))
    if sorted(cases) != files:
        problems.append("fixtures and key disagree: only-fixture=%s only-key=%s"
                        % (sorted(set(files) - set(cases)), sorted(set(cases) - set(files))))
    # A delta case (key "delta": true) is <id>.patch (the round-1 diff) plus <id>.delta.patch (the fix delta,
    # which holds the seed); a delta patch of any other case is an orphan.
    for n in sorted(names):
        if n.endswith(DELTA_SUFFIX) and not (cases.get(n[:-len(DELTA_SUFFIX)], {}).get("delta") is True):
            problems.append("%s: a delta patch of a case the key does not mark delta" % n)
    n_real = sum(1 for f in files if f.startswith("real-"))
    if n_real < min_real:
        problems.append("only %d real-* cases, --min-real wants %d" % (n_real, min_real))
    pairs, splits, pair_classes = {}, {}, {}
    for cid in files:
        with open(os.path.join(fixtures, cid + ".patch"), encoding="utf-8") as fh:
            text = fh.read()
        ipath = os.path.join(fixtures, cid + ".intent.md")
        intent = open(ipath, encoding="utf-8", errors="replace").read() if os.path.isfile(ipath) else ""
        c = cases.get(cid)
        is_delta = bool(c) and c.get("delta") is True
        dtext = None
        if is_delta:
            dpath = os.path.join(fixtures, cid + DELTA_SUFFIX)
            if os.path.isfile(dpath):
                with open(dpath, encoding="utf-8") as fh:
                    dtext = fh.read()
            else:
                problems.append("%s: a delta case needs %s%s" % (cid, cid, DELTA_SUFFIX))
        for label, body in ((cid, text), (cid + ".delta", dtext or "")):
            for marker in (key["canary"],) + KEY_MARKERS:
                if marker in body or (body is text and marker in intent):
                    problems.append("%s: carries key marker %r" % (label, marker))
            m = HINT_WORDS.search(body)
            if m:
                problems.append("%s: carries hint word %r" % (label, m.group(0)))
        if not c:
            continue
        if is_delta and dtext is not None and not c.get("base"):
            why = delta_apply_problem(text, dtext)
            if why:
                problems.append("%s: the delta does not apply on the round-1 diff: %s" % (cid, why))
        # A delta case's seed sits in the delta; its twin comparison reads the delta too.
        diff = patch_files((dtext or "") if is_delta else text)
        ctx = norm_path(c.get("context_seed") or "")
        if c.get("kind") not in ("seeded", "clean"):
            problems.append("%s: kind must be seeded or clean" % cid)
        if (c.get("kind") == "seeded") != bool(c.get("defects")):
            problems.append("%s: a seeded case needs defects and a clean one none" % cid)
        for d in c.get("defects", []):
            f = norm_path(d.get("file", ""))
            if d.get("class") not in CLASS_PATTERNS:
                problems.append("%s: unknown class %r" % (cid, d.get("class")))
            if f in diff:
                if d.get("line") not in diff[f]:
                    problems.append("%s: seed line %r is not an added line of its diff" % (cid, d.get("line")))
            elif not (ctx and f == ctx):
                problems.append("%s: seed file %r is neither in the diff %s nor the context_seed"
                                % (cid, d.get("file"), sorted(diff)))
        if c.get("split") not in ("open", "sealed"):
            problems.append("%s: split must be open or sealed" % cid)
        if c.get("base") or c.get("fix"):
            src = src or toplevel()
        if c.get("base"):
            why = apply_problem(fixtures, key_path, cid, src)
            if why:
                problems.append("%s: the diff does not build on its base %s: %s" % (cid, c["base"], why))
        if c.get("kind") == "seeded" and c.get("fix"):
            try:
                leaked = fix_leaks(src, c["fix"], text, intent)
            except ValueError as e:
                problems.append("%s: %s" % (cid, e))
                leaked = []
            if leaked:
                problems.append("%s: carries %d line(s) of its fix %s, e.g. %r" % (cid, len(leaked), c["fix"], leaked[0]))
        seeds = {norm_path(d.get("file", "")) for d in c.get("defects", [])} & set(diff)
        pairs.setdefault(c.get("pair"), []).append((c.get("kind"), set(diff), seeds))
        splits.setdefault(c.get("pair"), set()).add(c.get("split"))
        for d in c.get("defects", []):
            pair_classes.setdefault(c.get("pair"), set()).add(d.get("class"))
    for pair, members in sorted(pairs.items()):
        kinds = sorted(k for k, _, _ in members)
        # The clean twin holds every in-diff seed file of the seeded twin (one-file cases: the same file).
        ok = kinds == ["clean", "seeded"]
        if ok:
            (_, sp, seeds), (_, cp, _) = sorted(members, key=lambda m: m[0] != "seeded")
            ok = seeds <= cp and bool(sp & cp)
        if not ok:
            problems.append("pair %s: needs one seeded and one clean twin sharing the seed's file, got %s"
                            % (pair, [(k, sorted(p)) for k, p, _ in members]))
        if len(splits[pair]) != 1:
            problems.append("pair %s: its twins are in different halves of the split" % pair)
    halves = {}
    for pair, classes in pair_classes.items():
        for cls in classes:
            for half in splits[pair]:
                halves.setdefault(cls, set()).add(half)
    for cls, got in sorted(halves.items()):
        if not {"open", "sealed"} <= got:
            problems.append("class %s: needs a pair in each half of the split, got %s" % (cls, sorted(map(str, got))))
    if validation:
        try:
            problems += adjudication.load_validation(validation, cases)[1]
        except OSError as e:
            problems.append("validation sidecar %s is unreadable: %s" % (validation, e))
    n_seeded = sum(1 for c in cases.values() if c.get("kind") == "seeded")
    return problems, n_seeded, len(cases) - n_seeded


def parse_review(text):
    """(findings, unavailable critics, performed). A finding is a dict with
    critic, sev, file, line, text, at (its stdout line number); bullets outside the three severity
    sections (re-raises, dropped citations) are not findings. The panel's
    citation-guard Critical is one, under the pseudo-critic GUARD. unavailable maps each critic an
    unavailable bullet names to (its reason= or None, the bullet's line number)."""
    findings, unavailable, performed, sev, in_note = [], {}, True, None, False
    declared, counted, malformed = {}, {}, 0
    for at, line in enumerate(text.splitlines(), 1):
        m = SECTION.match(line)
        if m:
            name = m.group(1)
            sev = SEV.get(name)
            if sev:
                n = re.search(r"\((\d+) found\)", line)
                declared[sev] = int(n.group(1)) if n else -1
                counted.setdefault(sev, 0)
            in_note = name == "Note"
            if name == "REVIEW NOT PERFORMED":
                performed = False
            continue
        if line.startswith("Unavailable critics:"):
            in_note = True
            continue
        u = UNAVAILABLE.match(line)
        if u and (in_note or not performed):
            r = REASON.search(line)
            unavailable.setdefault(u.group(1), (r.group(1) if r else None, at))
            continue
        # Count only bullets BULLET parses: a malformed one (no [file:line])
        # leaves the count short of the heading, so the case is unscored
        # rather than scored with that finding lost.
        # The guard's bullet (a critic cited a line that does not exist and the
        # panel dropped it) is a blocking Critical of the panel, so on a clean
        # twin it is a real false block. It counts toward the heading and is
        # kept as a panel-level finding (no location, so it never hits a
        # defect); member_metrics counts it for fp_rate only.
        if sev and CITATION_GUARD.match(line):
            counted[sev] += 1
            findings.append({"critic": GUARD, "sev": sev, "text": line, "file": "", "line": 0, "at": at})
            continue
        b = BULLET.match(line)
        if b and sev:
            critic = b.group(1)
            counted[sev] += 1
            findings.append({"critic": critic, "sev": sev, "text": b.group(3),
                             "file": norm_path(b.group(4)), "line": int(b.group(5)), "at": at})
        elif sev and (FINDING_SHAPED.match(line) or GUARD_SHAPED.match(line)):
            # Finding-shaped but rejected by BULLET: flagged apart from the
            # declared count, which a hand-edited heading can make agree.
            malformed += 1
    # The panel prints all three severity headings, each with its bullet count,
    # on every completed review; a transcript missing a heading or a bullet was
    # cut short and is not a zero-finding review.
    if not text.lstrip().startswith("# Critic Panel Review") or set(SEV.values()) - set(declared) \
            or declared != counted or malformed:
        performed = False
    return findings, unavailable, performed


def _absence(reason):
    if reason in SKIP_OUTSIDE_HEADER:
        return "protocol-skip", False, False
    if reason in SKIP_IN_HEADER:
        return "protocol-skip", False, True
    if reason == PRE_LAUNCH:
        return "failure", True, False
    if reason is None:
        return "unknown", None, None
    return "failure", True, True


def case_participation(roster, text, stderr, findings, performed):
    """{critic: {state, category, effective, header_included, reason, evidence, responding_model}} for one case.

    state is answered | unavailable | unknown; category answer | protocol-skip | failure | inconsistent | unknown;
    evidence lists stdout:/stderr: line references, never raw text. An answer is a valid finding or an ok/fallback
    receipt; an absence is an unavailable bullet or receipt. A critic with neither is an answer only when the header
    N/M reconciles: M equals the header-counted critics and the N answer slots left are exactly those critics. Any
    other unaccounted critic stays unknown (no failure reason is inferred), and an answer beside an absence, absences
    that disagree, non-rostered finding slugs or impossible counts are inconsistent."""
    rec = {s: {"answer": [], "absence": [], "launched": [], "model": None} for s in roster}
    foreign = False
    for f in findings:
        if f["critic"] == GUARD:
            continue
        if f["critic"] in rec:
            rec[f["critic"]]["answer"].append("stdout:%d" % f.get("at", 0))
        else:
            foreign = True
    for slug, (reason, at) in parse_review(text)[1].items():
        if slug in rec:
            rec[slug]["absence"].append((reason, "stdout:%d" % at))
    for at, line in enumerate(stderr.splitlines(), 1):
        m = AVAIL.match(line)
        if not m or m.group(1) not in rec:
            continue
        r, rest, ref = rec[m.group(1)], m.group(2), "stderr:%d" % at
        ok = AVAIL_OK.match(rest)
        if ok:
            r["answer"].append(ref)
            r["model"] = ok.group(1) or ok.group(2) or r["model"]
        elif rest.startswith("unavailable"):
            reason = REASON.search(rest)
            r["absence"].append((reason.group(1) if reason else None, ref))
        else:
            r["launched"].append(ref)
    header, header_ref = None, []
    for at, line in enumerate(text.splitlines(), 1):
        h = HEADER.match(line)
        if h:
            header, header_ref = (int(h.group(1)), int(h.group(2))), ["stdout:%d" % at]
            break

    out, pending = {}, []
    for slug in roster:
        r = rec[slug]
        ev = r["answer"] + [ref for _, ref in r["absence"]] + r["launched"]
        kinds = {_absence(reason) for reason, _ in r["absence"]}
        if r["answer"] and r["absence"]:
            out[slug] = _part("unknown", "inconsistent", None, None, "an answer and an unavailable receipt", ev)
        elif len(kinds) > 1:
            out[slug] = _part("unknown", "inconsistent", None, None, "unavailable receipts that disagree", ev)
        elif r["absence"]:
            cat, eff, hdr = kinds.pop()
            if hdr is False and r["launched"]:
                hdr = True
            reasons = sorted({str(reason) for reason, _ in r["absence"]})
            out[slug] = _part("unavailable", cat, eff, hdr, ",".join(reasons), ev)
        elif r["answer"]:
            out[slug] = _part("answered", "answer", True, True, "a finding or an ok receipt", ev, r["model"])
        elif r["launched"]:
            out[slug] = _part("unavailable", "failure", True, True, "a fallback chain that never answered", ev)
        else:
            pending.append(slug)

    def unknown_all(why):
        for slug in roster:
            out[slug] = _part("unknown", "inconsistent", None, None, why, out.get(slug, {}).get("evidence", []))
    if foreign:
        unknown_all("finding slugs outside the roster")
        return out
    if not performed or header is None:
        for slug in pending:
            out[slug] = _part("unknown", "unknown", None, None, "the review did not complete", [])
        return out
    n, m = header
    counted = [s for s in roster if s not in pending and out[s]["header_included"] is True]
    answered = sum(1 for s in out if out[s]["state"] == "answered")
    absent = sum(1 for s in counted if out[s]["state"] == "unavailable")
    if n > m or answered > n or absent > m - n or len(counted) > m:
        unknown_all("header %d/%d cannot hold the receipts" % (n, m))
        return out
    phase_unknown = any(out[s]["header_included"] is None for s in out)
    if pending and not phase_unknown and m == len(counted) + len(pending) and n - answered == len(pending):
        for slug in pending:
            out[slug] = _part("answered", "answer", True, True, "header %d/%d reconciles" % (n, m), header_ref)
    else:
        for slug in pending:
            out[slug] = _part("unknown", "unknown", None, None, "no receipt and header %d/%d does not settle it"
                              % (n, m), [])
    return out


def _part(state, category, effective, header, reason, evidence, model=None):
    return {"state": state, "category": category, "effective": effective, "header_included": header,
            "reason": reason, "evidence": list(evidence), "responding_model": model if state == "answered" else None}


def loc_hit(f, d, window):
    return f["file"] == norm_path(d["file"]) and abs(f["line"] - d["line"]) <= d.get("window", window)


def class_hit(f, d):
    return re.search(CLASS_PATTERNS[d["class"]], f["text"], re.I) is not None


def ratio(k, n):
    return (k / n) if n else None


def read_cases(outputs, ids, roster, leak_markers):
    """({scored case: (findings, participation)}, leaked ids, unscored ids, case evidence) of one outputs dir."""
    per_case, leaks, unscored, case_evidence = {}, [], [], {}
    for cid in ids:
        md = os.path.join(outputs, cid + ".md")
        err = os.path.join(outputs, cid + ".err")
        text = open(md, encoding="utf-8", errors="replace").read() if os.path.isfile(md) else ""
        etext = open(err, encoding="utf-8", errors="replace").read() if os.path.isfile(err) else ""
        if any(m in text or m in etext for m in leak_markers):
            leaks.append(cid)
        findings, _, performed = parse_review(text)
        rc = os.path.join(outputs, cid + ".rc")
        if os.path.isfile(rc) and open(rc).read().strip() != "0":
            performed = False  # the panel exits 0 only when >= 1 critic responded
        part = case_participation(roster, text, etext, findings, performed)
        foreign = sorted({f["critic"] for f in findings} - set(roster) - {GUARD})
        case_evidence[cid] = {"performed": performed and not foreign, "non_rostered": foreign, "critics": part}
        if not performed or foreign:
            unscored.append(cid)
            continue
        per_case[cid] = (findings, part)
    return per_case, leaks, unscored, case_evidence


def score(outputs, fixtures, key_path, critics, only=None, window=DEFAULT_WINDOW, validation=None, adjudications=None):
    key = load_key(key_path)
    cases = key["cases"]
    ids = sorted(cases) if not only else [c for c in only if c in cases]
    if only and len(ids) != len(only):
        raise ValueError("--only names cases the key lacks: %s" % sorted(set(only) - set(cases)))
    leak_markers = (key["canary"],) + KEY_MARKERS

    roster = sorted(set(critics))
    per_case, leaks, unscored, case_evidence = read_cases(outputs, ids, roster, leak_markers)
    members = roster + ["panel"]

    metrics, ci, case_rows = {}, {}, {}
    n_defects = sum(len(cases[c]["defects"]) for c in ids)
    member_metrics(members, per_case, cases, window, "", metrics, ci, case_rows)
    for half in ("open", "sealed"):
        part = {cid: v for cid, v in per_case.items() if cases[cid].get("split") == half}
        if part:
            member_metrics(members, part, cases, window, half + ".", metrics, ci, {})
    metrics.update({"defects": n_defects, "cases": len(ids), "unscored": len(unscored),
                    "leaked": len(leaks)})
    status = "inconclusive" if (leaks or len(unscored) == len(ids)) else ("partial" if unscored else "ok")
    responded = {"scored": len(per_case),
                 "critics": {who: sum(1 for cid in per_case if per_case[cid][1][who]["state"] == "answered")
                             for who in roster}}
    coverage = {"scored": len(per_case), "critics": {
        who: {cat: sum(1 for cid in per_case if per_case[cid][1][who]["category"] == cat) for cat in CATEGORIES}
        for who in roster}}
    reasons = provenance_reasons(outputs)
    if status != "ok":
        reasons.append("status-" + status)
    if per_case:
        reasons.extend("critic-silent:" + who for who in roster if not responded["critics"][who])
    for cat, why in (("inconsistent", "participation-inconsistent"), ("unknown", "participation-unknown")):
        if any(c[cat] for c in coverage["critics"].values()):
            reasons.append(why)
    if any(p["state"] == "answered" and not p["responding_model"] for _, part in per_case.values() for p in part.values()):
        reasons.append("responding-model-unobserved")
    res = {"status": status, "metrics": metrics, "ci": ci, "cases": case_rows, "responded": responded,
           "leaks": leaks, "unscored": unscored, "critics": roster, "window": window,
           "case_evidence": case_evidence, "coverage": coverage, "decision_eligible": not reasons,
           "ineligibility_reasons": reasons, "gold_revision": None}
    if validation:
        entries, problems, gold = adjudication.load_validation(validation, cases)
        if problems and adjudications:
            raise ValueError("the validation sidecar %s fails lint: %s" % (validation, "; ".join(problems[:3])))
        if problems:
            print("score.py: the validation sidecar %s fails lint (%s): no gold_revision is recorded"
                  % (validation, problems[0]), file=sys.stderr)
        else:
            res["gold_revision"] = gold
        if adjudications:
            res["verified"] = verified_block(outputs, fixtures, cases, ids, per_case, entries, gold, adjudications,
                                             leaks)
    elif adjudications:
        raise ValueError("--adjudications needs a validation sidecar (--validation, or validation.json beside the key)")
    return res


def verified_block(outputs, fixtures, cases, ids, per_case, entries, gold, adjudications, leaks=()):
    inputs = case_inputs(fixtures, cases, ids)
    try:
        recorded = (read_manifest(outputs) or {}).get("inputs") or {}
    except ValueError:
        recorded = {}
    diags, usable, findings, part = [], {}, {}, {}
    for cid in ids:
        if cid in leaks:
            diags.append({"reason": "leaked", "case": cid})
            continue
        if cid not in recorded or recorded[cid] != inputs[cid]:
            diags.append({"reason": "execution-input-unrecorded" if cid not in recorded else "execution-input-differs",
                          "case": cid})
            continue
        usable[cid] = adjudication.case_input_sha256(inputs[cid])
        if cid in per_case:
            findings[cid] = [dict(f, sha=adjudication.finding_sha256(f)) for f in per_case[cid][0]]
            part[cid] = per_case[cid][1]
    labels, more = adjudication.load_adjudications(adjudications, usable, gold,
                                                   {c: {f["sha"] for f in fs} for c, fs in findings.items()})
    clash = ["%s %s" % (d["case"], d["identity"]) for d in more if d["reason"] == "conflict"]
    if clash:
        raise ValueError("conflicting adjudication labels refuse the verified metrics: %s" % ", ".join(clash))
    vc = {cid: {"key_kind": c.get("kind"), "pair": c.get("pair") or cid, "split": c.get("split"),
                "entry": entries.get(cid)} for cid, c in cases.items()}
    metrics, coverage, reasons, detail = adjudication.verified_metrics(vc, findings, labels, part)
    for why in ("leaked", "execution-input-differs", "execution-input-unrecorded"):
        n = sum(1 for d in diags if d["reason"] == why)
        if n:
            reasons.append("%s:%d" % (why, n))
    return dict(detail, gold_revision=gold, metrics=metrics, coverage=coverage, reasons=reasons,
                diagnostics=diags + more)


def member_metrics(members, per_case, cases, window, prefix, metrics, ci, case_rows):
    """Fill metrics and ci (names prefixed) and the panel's case_rows from the scored cases."""
    for who in members:
        hit = hit_loc = hit_gate = 0
        defects = true_f = all_f = clean_n = clean_fp = seeded_n = 0
        by_class = {c: [0, 0] for c in CLASSES}
        for cid, (findings, part) in sorted(per_case.items()):
            if who != "panel" and part[who]["state"] != "answered":
                continue
            blocks = findings if who == "panel" else [f for f in findings if f["critic"] == who]
            mine = [f for f in blocks if f["critic"] != GUARD]
            c = cases[cid]
            all_f += len(mine)
            true_f += sum(1 for f in mine if any(loc_hit(f, d, window) and class_hit(f, d) for d in c["defects"]))
            if c["kind"] == "clean":
                clean_n += 1
                fp = any(f["sev"] in GATING for f in blocks)
                clean_fp += fp
                if who == "panel":
                    case_rows[cid] = {"findings": len(mine), "fp": fp}
                continue
            seeded_n += 1
            got = 0
            for d in c["defects"]:
                defects += 1
                by_class[d["class"]][1] += 1
                lh = [f for f in mine if loc_hit(f, d, window)]
                ch = [f for f in lh if class_hit(f, d)]
                hit_loc += bool(lh)
                hit += bool(ch)
                hit_gate += any(f["sev"] in GATING for f in ch)
                by_class[d["class"]][0] += bool(ch)
                got += bool(ch)
            if who == "panel":
                case_rows[cid] = {"findings": len(mine), "hit": got, "defects": len(c["defects"])}
        vals = {
            "recall": (hit, defects), "recall_loc": (hit_loc, defects),
            "recall_gating": (hit_gate, defects), "precision": (true_f, all_f),
            "fp_rate": (clean_fp, clean_n),
        }
        vals.update({new: vals[old] for new, old in PROXY_ALIASES.items()})
        for name, (k, n) in vals.items():
            metrics["%s%s.%s" % (prefix, who, name)] = ratio(k, n)
            b = wilson(k, n)
            if b:
                ci["%s%s.%s" % (prefix, who, name)] = b
        metrics["%s%s.findings" % (prefix, who)] = all_f
        metrics["%s%s.seeded_scored" % (prefix, who)] = seeded_n
        metrics["%s%s.clean_scored" % (prefix, who)] = clean_n
        for cls, (k, n) in by_class.items():
            if n:
                metrics["%s%s.class.%s.recall" % (prefix, who, cls)] = ratio(k, n)
                metrics["%s%s.class.%s.n" % (prefix, who, cls)] = n


def _sha(b):
    return hashlib.sha256(b).hexdigest()


def fixture_digest(ids, blobs, key_bytes):
    """The fixture set's hash: each case's .patch, then every other per-case file (.intent.md), then the key.
    blobs maps a fixtures-dir file name to its bytes."""
    h = hashlib.sha256()
    for cid in ids:
        h.update(cid.encode())
        h.update(_sha(blobs.get(cid + ".patch", b"")).encode())
        for name in sorted(n for n in blobs if n.startswith(cid + ".") and n != cid + ".patch"):
            h.update(name.encode())
            h.update(_sha(blobs[name]).encode())
    h.update(_sha(key_bytes).encode())
    return h.hexdigest()[:16]


def fixture_set_hash(fixtures, key_path, ids):
    blobs = {}
    for n in os.listdir(fixtures):
        if os.path.isfile(os.path.join(fixtures, n)):
            with open(os.path.join(fixtures, n), "rb") as fh:
                blobs[n] = fh.read()
    with open(key_path, "rb") as fh:
        return fixture_digest(ids, blobs, fh.read())


def eval_config(fixture_set, critics):
    """The config a sweep's ledger row and its gate row fingerprint."""
    return {"fixture_set": fixture_set, "critics": critics, "window": DEFAULT_WINDOW,
            "classes": CLASSES, "gating": list(GATING),
            "class_patterns": hashlib.sha256(json.dumps(CLASS_PATTERNS, sort_keys=True).encode()).hexdigest()[:16]}


# --- the merge gate: everything below reads a git tree, never the work tree ---------------

def toplevel(start=HERE):
    r = subprocess.run(["git", "-C", start, "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    if r.returncode != 0:
        raise ValueError("%s is not inside a git checkout" % start)
    return r.stdout.strip()


def _git(repo, *args):
    r = subprocess.run(["git", "-C", repo] + list(args), capture_output=True)
    if r.returncode != 0:
        raise ValueError("git %s: %s" % (" ".join(args), r.stderr.decode(errors="replace").strip()))
    return r.stdout


def tree_files(repo, rev):
    return [p for p in _git(repo, "ls-tree", "-r", "-z", "--name-only", rev, "--").decode().split("\0") if p]


def tree_blob(repo, rev, path):
    """The bytes of <rev>:<path>, or None when the tree lacks it."""
    r = subprocess.run(["git", "-C", repo, "cat-file", "blob", "%s:%s" % (rev, path)], capture_output=True)
    return r.stdout if r.returncode == 0 else None


def cbs_paths(repo, rev):
    """The tracked files of <rev> that cbs.txt names: one `dir/` prefix or fnmatch glob per line, a glob
    matching within its own directory depth. A tree without cbs.txt has none."""
    raw = tree_blob(repo, rev, CBS_LIST)
    if raw is None:
        return []
    pats = [ln.strip() for ln in raw.decode().splitlines() if ln.strip() and not ln.strip().startswith("#")]
    return sorted(f for f in tree_files(repo, rev)
                  if any(f.startswith(p) if p.endswith("/")
                         else fnmatch.fnmatchcase(f, p) and f.count("/") == p.count("/") for p in pats))


def cbs_hash(repo, rev):
    h = hashlib.sha256()
    for p in cbs_paths(repo, rev):
        h.update(p.encode() + b"\0")
        h.update(_sha(tree_blob(repo, rev, p) or b"").encode())
    return h.hexdigest()


def tree_key(repo, rev):
    raw = tree_blob(repo, rev, KEY_REL)
    if raw is None:
        raise ValueError("%s has no %s" % (rev, KEY_REL))
    return raw


def tree_roster(repo, rev):
    raw = tree_blob(repo, rev, CRITICS_REL)
    panel = json.loads(raw).get("panel", []) if raw else []
    return sorted(r["slug"] for r in panel if isinstance(r, dict) and r.get("tier") == ROSTER_TIER and r.get("slug"))


def run_roster_rows(outputs, tiers=None):
    """The panel rows of <outputs>/critics.run.json in the tiers the sweep ran (the manifest's, else the gate's
    roster tier), or None when the file is missing, malformed or holds no such row."""
    try:
        with open(os.path.join(outputs, "critics.run.json"), encoding="utf-8") as fh:
            panel = json.load(fh).get("panel", [])
    except (OSError, ValueError, AttributeError):
        return None
    if tiers is None:
        try:
            tiers = ((read_manifest(outputs) or {}).get("protocol") or {}).get("tiers")
        except ValueError:
            tiers = None
    tiers = set(str(tiers or ROSTER_TIER).split(","))
    rows = [r for r in panel if isinstance(r, dict) and r.get("slug") and r.get("tier") in tiers] \
        if isinstance(panel, list) else []
    return rows or None


def sweep_roster(outputs, fallback):
    """The critics the sweep ran: the slugs of <outputs>/critics.run.json in the swept tiers, else `fallback`,
    which is a reconstructed roster, never recorded provenance. Only the responded block reads it: the config hash
    keeps the tree's paid roster, so a codex-only sweep still grades at the gate's hash."""
    rows = run_roster_rows(outputs)
    if rows is None:
        print("score.py: %s has no usable critics.run.json: the roster %s is reconstructed from the tree, not "
              "recorded" % (outputs, ",".join(fallback)), file=sys.stderr)
        return fallback
    return sorted(r["slug"] for r in rows)


def read_manifest(outputs):
    """<outputs>/run-manifest.json as a dict, None when absent; ValueError when it is not a manifest."""
    path = os.path.join(outputs, MANIFEST)
    if not os.path.isfile(path):
        return None
    try:
        with open(path, encoding="utf-8") as fh:
            m = json.load(fh)
    except (OSError, ValueError):
        raise ValueError("%s is unreadable" % path)
    if not isinstance(m, dict) or isinstance(m.get("v"), bool) or m.get("v") not in (1, 2):
        raise ValueError("%s is not a v1 or v2 run manifest" % path)
    for k, kind in (("protocol", dict), ("provenance", dict), ("cases", dict), ("inputs", dict), ("critics", list)):
        if not isinstance(m.get(k), kind):
            raise ValueError("%s has a missing or malformed %s" % (path, k))
    if not all(isinstance(c, dict) for c in m.get("critics", [])):
        raise ValueError("%s has a malformed critics entry" % path)
    if m["v"] == 2:
        if not all(isinstance(c.get("slug"), str) and isinstance(c.get("requested", {}), dict) for c in m["critics"]):
            raise ValueError("%s has a malformed critics entry" % path)
        if not all(isinstance(c, dict) and _launches_ok(c.get("launches", [])) for c in m["cases"].values()):
            raise ValueError("%s has a malformed launches block" % path)
    for sect in ("inputs", "cases"):
        bad = [c for c in m[sect] if not MANIFEST_CASE.match(str(c))]
        if bad:
            raise ValueError("%s names a case id that is not a case file stem (%s): it could leave the outputs dir"
                             % (path, str(bad[0])[:40]))
    return m


def provenance_reasons(outputs):
    try:
        m = read_manifest(outputs)
    except ValueError:
        return ["run-manifest-unreadable"]
    if m is None:
        return ["no-run-manifest"]
    reasons = []
    try:
        with open(os.path.join(outputs, STAMP), encoding="utf-8") as fh:
            swept = json.load(fh)
    except (OSError, ValueError):
        swept = None
    if not isinstance(swept, dict) or swept.get("clean") is not True or swept.get("rechecked") is not True \
            or m["protocol"].get("panel") != "tree":
        reasons.append("sweep-unclean")
    if (m.get("provenance") or {}).get("status") != "recorded":
        reasons.append("provenance-reconstructed")
    if not m.get("finished_at"):
        reasons.append("execution-incomplete")
    if not m.get("effective_roster") or run_roster_rows(outputs) is None:
        reasons.append("roster-reconstructed")
    if any(case_anomalies(outputs, cid) for cid in m.get("inputs", {})):
        reasons.append("execution-anomaly")
    reasons.extend(run_config(m)["reasons"])
    return reasons


def case_anomalies(outputs, cid):
    """stderr:<line> references of error lines in a case whose panel exited 0 (or left no rc)."""
    rc = _read(os.path.join(outputs, cid + ".rc")).strip()
    if rc not in ("0", ""):
        return []
    return ["stderr:%d" % n for n, ln in enumerate(_read(os.path.join(outputs, cid + ".err")).splitlines(), 1)
            if ANOMALY.search(ln)]


def _file_sha(path):
    if not os.path.isfile(path):
        return None
    with open(path, "rb") as fh:
        return _sha(fh.read())


LAUNCH_KINDS = ((".begin", "begin"), (".launch.json", "launch"), (".json", "receipt"))
LAUNCH_KEYS = {"begin": ("v", "slug", "attempt", "path", "handed_provider", "asked"),
               "launch": ("v", "tool_version", "tool_version_source", "passed"),
               "receipt": ("v", "slug", "attempt", "path", "spawned", "tool_version", "tool_version_source",
                           "handed_provider", "asked", "passed", "reported", "usage", "lane_job_id", "rc")}
LAUNCH_SECOND = ("spawned", "reported", "usage")
USAGE_METRICS = ("input_tokens", "output_tokens", "reasoning_tokens", "cache_read_tokens", "total_tokens",
                 "total_including_auxiliary", "cost_usd")
ATTEMPT_NAME = re.compile(r"(.+)\.([0-9]+)\.([0-9]+)")


def _launch_ok(rec, kind, slug, attempt):
    """True when rec is version 1 content of its kind for that attempt. A launch file is written twice: its
    second shape adds spawned, reported and usage, all three or none. A spawned record holds a passed block."""
    if not isinstance(rec, dict) or type(rec.get("v")) is not int or rec["v"] != 1:
        return False
    if any(k not in rec for k in LAUNCH_KEYS[kind]):
        return False
    if kind == "launch" and sum(k in rec for k in LAUNCH_SECOND) not in (0, len(LAUNCH_SECOND)):
        return False
    if kind != "launch" and (rec["slug"] != slug or rec["attempt"] != attempt):
        return False
    if rec.get("spawned") is not None and not isinstance(rec["spawned"], bool):
        return False
    if any(rec.get(k) is not None and not isinstance(rec[k], dict) for k in ("asked", "passed", "reported", "usage")):
        return False
    if rec.get("spawned") is True and rec.get("passed") is None:
        return False
    for k in USAGE_METRICS:
        v = (rec.get("usage") or {}).get(k)
        if v is not None and (isinstance(v, bool) or not isinstance(v, (int, float))
                              or (isinstance(v, float) and not math.isfinite(v))):
            return False
    return True


def _launch_file(path, kind, slug, attempt):
    """One attempt file's content when it is valid version 1 JSON of its kind, else None."""
    try:
        with open(path, encoding="utf-8") as fh:
            rec = json.load(fh)
    except (OSError, ValueError):
        return None
    return rec if _launch_ok(rec, kind, slug, attempt) else None


def _launches_ok(calls):
    """True when calls has the shape fold_launches writes."""
    if not isinstance(calls, list):
        return False
    for call in calls:
        if not isinstance(call, dict) or type(call.get("call")) is not int \
                or not isinstance(call.get("unreadable"), list) or not isinstance(call.get("attempts"), list):
            return False
        if not all(isinstance(u, dict) and isinstance(u.get("name"), str) for u in call["unreadable"]):
            return False
        for a in call["attempts"]:
            name = a.get("attempt") if isinstance(a, dict) else None
            named = ATTEMPT_NAME.fullmatch(name) if isinstance(name, str) else None
            if not named or any(k not in a for k in ("state", "begin", "launch", "receipt")):
                return False
            if any(a[k] is not None and not _launch_ok(a[k], k, named.group(1), name)
                   for k in ("begin", "launch", "receipt")):
                return False
            if a["state"] != ("finished" if a["receipt"] else "started" if a["launch"] else "begun"):
                return False
    return True


def fold_launches(outputs, case):
    """One entry per call directory of <outputs>/<case>.launches, in numeric order: {call, attempts, unreadable}.
    An attempt is the files that share <slug>.<pid>.<n>, read from the right (the kind suffix, then <n>, then
    <pid>; what is left is the slug); its state is finished with a receipt, started with a launch file and none,
    begun otherwise. A file that is not valid version 1 JSON of its kind is listed in unreadable by name and
    sha256; a leftover .tmp is ignored."""
    root = os.path.join(outputs, case + ".launches")
    calls = [n for n in os.listdir(root) if re.fullmatch("[0-9]+", n) and os.path.isdir(os.path.join(root, n))] \
        if os.path.isdir(root) else []
    folded = []
    for n in sorted(calls, key=lambda c: (int(c), c)):
        attempts, unreadable = {}, []
        for name in sorted(os.listdir(os.path.join(root, n))):
            if name.endswith(".tmp"):
                continue
            path = os.path.join(root, n, name)
            kind, stem = next(((k, name[:-len(sfx)]) for sfx, k in LAUNCH_KINDS if name.endswith(sfx)), (None, name))
            named = ATTEMPT_NAME.fullmatch(stem) if kind else None
            rec = _launch_file(path, kind, named.group(1), stem) if named else None
            if rec is None:
                unreadable.append({"name": name, "sha256": _file_sha(path)})
                continue
            attempts.setdefault(stem, {"attempt": stem, "state": "begun", "begin": None, "launch": None,
                                       "receipt": None})[kind] = rec
        for a in attempts.values():
            a["state"] = "finished" if a["receipt"] else "started" if a["launch"] else "begun"
        folded.append({"call": int(n), "attempts": [attempts[k] for k in sorted(attempts)], "unreadable": unreadable})
    return folded


def same_model(requested, seen):
    return requested == seen


def _distinct(values):
    return [json.loads(k) for k in sorted({json.dumps(v, sort_keys=True) for v in values if v is not None})]


def usage_sums(receipts):
    """{metric: {sum, launches}} over the receipts that carry that count, and the distinct cost_status values."""
    sums = {}
    for k in USAGE_METRICS:
        vals = [r["usage"][k] for r in receipts if (r.get("usage") or {}).get(k) is not None]
        sums[k] = {"sum": sum(vals) if vals else None, "launches": len(vals)}
    sums["cost_status"] = _distinct((r.get("usage") or {}).get("cost_status") for r in receipts)
    return sums


def _critic_config(slug, req, attempts):
    """(config block, reasons) of one requested critic: every attempt's handed provider, asked settings and path,
    the passed settings of every attempt that has a launch file and the reported ones of every finished attempt,
    each against the manifest's request. A null reported value is not a mismatch; a null passed effort is."""
    reasons = set()
    effort = req.get("effort")
    if attempts and effort is None:
        reasons.add("effort-unrequested:" + slug)
    passed_seen, reported_seen, paths = [], [], []

    def differs(field):
        reasons.add("config-mismatch:%s:%s" % (slug, field))

    for a in attempts:
        head = a["receipt"] or a["begin"] or {}
        asked = head.get("asked") or {}
        passed = (a["receipt"] or a["launch"] or {}).get("passed")
        reported = (a["receipt"] or {}).get("reported")
        if head:
            paths.append(head.get("path"))
            if head.get("handed_provider") != req.get("handed_provider") or asked.get("provider") != req.get("provider"):
                differs("provider")
            if not same_model(req.get("model"), asked.get("model")):
                differs("model")
            if req.get("path") is not None and head.get("path") != req["path"]:
                differs("path")
        if passed is not None:
            passed_seen.append(passed)
            if not same_model(req.get("model"), passed.get("model")):
                differs("model")
            if passed.get("provider") != req.get("provider"):
                differs("provider")
            if effort is not None and passed.get("effort") != effort:
                differs("effort")
            if head and passed.get("profile") != asked.get("profile"):
                differs("profile")
        if reported is not None:
            reported_seen.append(reported)
            if reported.get("model") is not None and not same_model(req.get("model"), reported["model"]):
                differs("model")
            if reported.get("provider") is not None and reported["provider"] != req.get("provider"):
                differs("provider")
            if effort is not None and reported.get("effort") is not None and reported["effort"] != effort:
                differs("effort")
    finished = [a["receipt"] for a in attempts if a["state"] == "finished"]
    spawned = [r for r in finished if r.get("spawned") is True]
    versions = _distinct(r.get("tool_version") for r in spawned)
    if len(versions) > 1:
        reasons.add("tool-version-mixed:" + slug)
    if any(r.get("tool_version") is None for r in spawned):
        reasons.add("tool-version-unknown:" + slug)

    def grade(k):
        if not spawned:
            return "unobserved"
        return "reported" if all((r.get("reported") or {}).get(k) is not None for r in spawned) else "passed"

    usage = [r.get("usage") or {} for r in spawned]
    block = {"settings": {"passed": {k: _distinct(p.get(k) for p in passed_seen)
                                     for k in ("model", "provider", "effort", "profile")},
                          "path": _distinct(paths),
                          "reported": {k: _distinct(r.get(k) for r in reported_seen)
                                       for k in ("model", "provider", "effort")},
                          "tool_version": versions, "grade": {"model": grade("model"), "effort": grade("effort")}},
             "facts": {"finished": len(finished), "started": sum(a["state"] == "started" for a in attempts),
                       "begun": sum(a["state"] == "begun" for a in attempts), "spawned": len(spawned),
                       "spawn_unknown": sum(r.get("spawned") is None for r in finished),
                       "zero_reasoning": sum(u.get("reasoning_tokens") == 0 for u in usage),
                       "model_usage_keys": _distinct(r.get("model_usage_keys") for r in reported_seen),
                       "usage": usage_sums(spawned)}}
    return block, reasons


def run_config(manifest):
    """The recorded configuration of a version 2 run and the reasons it differs from its request: a pure function
    of the manifest, never stored in it. {status: recorded, critics: {slug: {settings, facts}}, reasons}; a
    version 1 or absent manifest gives {status: unrecorded, reasons: []}."""
    if not isinstance(manifest, dict) or manifest.get("v") != 2:
        return {"status": "unrecorded", "reasons": []}
    rows = {c["slug"]: c.get("requested") or {} for c in manifest.get("critics", [])}
    seen = {slug: [] for slug in rows}
    reasons = set()
    for cid in sorted(manifest.get("cases") or {}):
        case = manifest["cases"][cid]
        calls = case.get("launches") or []
        if any(call["unreadable"] for call in calls):
            reasons.add("launch-receipt-unreadable")
        last = [a["receipt"] for a in calls[-1]["attempts"] if a["receipt"]] if calls else []
        for slug in case.get("responding_models") or {}:
            if not any(ATTEMPT_NAME.fullmatch(r["attempt"]).group(1) == slug and r.get("spawned") is True
                       and r.get("rc") == 0 and not isinstance(r["rc"], bool) for r in last):
                reasons.add("launch-receipt-missing:" + slug)
        for call in calls:
            for a in call["attempts"]:
                slug = ATTEMPT_NAME.fullmatch(a["attempt"]).group(1)
                if slug in seen:
                    seen[slug].append(a)
                else:
                    reasons.add("launch-unrequested:" + slug)
    critics = {}
    for slug in sorted(rows):
        critics[slug], why = _critic_config(slug, rows[slug], seen[slug])
        reasons |= why
    return {"status": "recorded", "critics": critics, "reasons": sorted(reasons)}


def bundle_manifest(outputs):
    try:
        return read_manifest(outputs)
    except ValueError:
        return None


def row_config(manifest):
    """run_config without its reasons: what a row and the score output carry, derived at each call."""
    return {k: v for k, v in run_config(manifest).items() if k != "reasons"}


def usage_by_case(manifest):
    """{case: {slug: usage_sums}} of a version 2 manifest's rostered critics, each over that case's finished
    receipts with spawned true; {} for a version 1 or absent manifest."""
    if not isinstance(manifest, dict) or manifest.get("v") != 2:
        return {}
    slugs = sorted(c["slug"] for c in manifest.get("critics", []))
    by_case = {}
    for cid in sorted(manifest.get("cases") or {}):
        got = {s: [] for s in slugs}
        for call in manifest["cases"][cid].get("launches") or []:
            for a in call["attempts"]:
                slug = ATTEMPT_NAME.fullmatch(a["attempt"]).group(1)
                if a["receipt"] and a["receipt"].get("spawned") is True and slug in got:
                    got[slug].append(a["receipt"])
        by_case[cid] = {s: usage_sums(got[s]) for s in slugs}
    return by_case


def execution_manifest(outputs, repo, fixtures, key, roster, protocol, requests=None):
    """The v2 run manifest of a sweep about to start: the code under test, corpus, requested and effective roster,
    per-critic request, protocol and per-case input digests. roster is the requested slug list; the effective
    rows are critics.run.json's. requests is run.sh's pre-flight record, {slug: {handed_provider, provider, path}};
    a critic it does not name has those three as None. finished_at, the per-case receipts and anomalies are filled
    by complete_manifest."""
    rows = run_roster_rows(outputs, protocol.get("tiers"))
    with open(key, encoding="utf-8") as fh:
        cases = json.load(fh)["cases"]
    only = [c for c in str(protocol.get("only") or "").split(",") if c]
    ids = sorted(c for c in cases if not only or c in only)
    inputs = case_inputs(fixtures, cases, ids)
    delta = any(inputs[cid]["context_sha256"] is not None for cid in ids)
    h = hashlib.sha256()
    for cid in ids:
        h.update(cid.encode() + b"\0" + json.dumps(inputs[cid], sort_keys=True).encode() + b"\0")
    h.update(_sha(open(key, "rb").read()).encode())
    runner = tree_blob(repo, "HEAD", REL + "/run.sh")
    asked = requests or {}
    critics = [{"slug": r["slug"], "tier": r.get("tier"), "responding_models": [],
                "requested": {"model": r.get("model"), "effort": r.get("effort"),
                              "provider": asked.get(r["slug"], {}).get("provider"),
                              "handed_provider": asked.get(r["slug"], {}).get("handed_provider"),
                              "path": asked.get(r["slug"], {}).get("path")}}
               for r in (rows or [])]
    return {"v": 2,"execution_id": uuid.uuid4().hex, "started_at": _now(), "finished_at": None,
            "code_under_test_sha": _git(repo, "rev-parse", "HEAD").decode().strip(),
            "cbs_hash": cbs_hash(repo, "HEAD"), "corpus_sha256": h.hexdigest(),
            "requested_roster": sorted(roster) if roster else None,
            "effective_roster": sorted(c["slug"] for c in critics) or None, "critics": critics,
            "protocol": dict(protocol, context_mode="delta" if delta else "none", known_findings="0",
                             triviality="full", runner_sha256=_sha(runner) if runner is not None else None,
                             overrides={k: os.environ[k] for k in RECORDED_OVERRIDES if k in os.environ},
                             api_lane="on" if os.environ.get("HIMMEL_API_LANE") == "on" else None,
                             api_account=(os.environ.get("HIMMEL_API_ACCOUNT")
                                          if API_ACCOUNT_NAME.fullmatch(os.environ.get("HIMMEL_API_ACCOUNT", "")) else None)),
            "inputs": inputs, "cases": {}, "provenance": {
                "status": "recorded", "evidence": ["score.py stamp"],
                "unknown": [] if rows else ["effective_roster"]}}


def case_inputs(fixtures, cases, ids):
    """{case id: {diff_sha256, context_sha256, intent_sha256, base}}: the bytes a case puts before the panel (a
    delta case reviews its delta, with the round-1 diff as context)."""
    inputs = {}
    for cid in ids:
        dpath = os.path.join(fixtures, cid + DELTA_SUFFIX)
        is_delta = cases[cid].get("delta") is True and os.path.isfile(dpath)
        inputs[cid] = {"diff_sha256": _file_sha(dpath if is_delta else os.path.join(fixtures, cid + ".patch")),
                       "context_sha256": (_sha(open(os.path.join(fixtures, cid + ".patch"), "rb").read()
                                               + open(dpath, "rb").read()) if is_delta else None),
                       "intent_sha256": _file_sha(os.path.join(fixtures, cid + ".intent.md")),
                       "base": cases[cid].get("base")}
    return inputs


def complete_manifest(outputs, manifest):
    roster = manifest.get("effective_roster") or []
    seen = {c["slug"]: set(c.get("responding_models") or []) for c in manifest.get("critics", [])}
    cases = {}
    for cid in sorted(manifest.get("inputs") or {}):
        text = _read(os.path.join(outputs, cid + ".md"))
        err = _read(os.path.join(outputs, cid + ".err"))
        findings, _, performed = parse_review(text)
        part = case_participation(roster, text, err, findings, performed)
        models = {s: p["responding_model"] for s, p in part.items() if p["responding_model"]}
        for s, mdl in models.items():
            seen.setdefault(s, set()).add(mdl)
        rc = _read(os.path.join(outputs, cid + ".rc")).strip()
        cases[cid] = {"responding_models": models, "anomalies": case_anomalies(outputs, cid), "rc": rc or None}
        if manifest.get("v") == 2:
            cases[cid]["launches"] = fold_launches(outputs, cid)
    for c in manifest.get("critics", []):
        c["responding_models"] = sorted(seen.get(c["slug"], ()))
    return dict(manifest, finished_at=_now(), cases=cases)


def _read(path):
    return open(path, encoding="utf-8", errors="replace").read() if os.path.isfile(path) else ""


def _now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def bundle_sha256_v2(outputs):
    """64-hex over the case md/err/rc files plus critics.run.json and run-manifest.json, names and content hashes;
    outputs_sha256 stays the legacy raw-output identity."""
    h = hashlib.sha256()
    for n in sorted(os.listdir(outputs)):
        if not os.path.isfile(os.path.join(outputs, n)):
            continue
        if re.match(r"^(case|real|delta)-.+\.(md|err|rc)$", n) or n in ("critics.run.json", MANIFEST,
                                                                          "admission-reruns.log"):
            h.update(n.encode() + b"\0")
            h.update(_file_sha(os.path.join(outputs, n)).encode())
    return h.hexdigest()


def cap_refused(path):
    """The slug of the first critic a case's stderr says the API lane's fleet admission gate refused (any
    SKIPPED-FLEET verdict, none of which makes a call), else None. Only a panel-availability line whose reason
    token is exactly critic-skipped and whose detail holds the gate's exact refusal text counts."""
    with open(path, encoding="utf-8", errors="replace") as fh:
        for line in fh.read().splitlines():
            m = AVAIL.match(line)
            r = REASON.search(m.group(2)) if m else None
            if r and r.group(1) == "critic-skipped" and FLEET_GATE_REFUSAL.search(m.group(2)[r.end():]):
                return m.group(1)
    return None


def model_conflict(outputs, model, tiers=None):
    """None when `model` is a model the sweep's effective roster ran, else why it cannot label the run."""
    if not isinstance(model, str) or not model.strip():
        return "--model is blank: a blank label cannot name the model a sweep ran"
    rows = run_roster_rows(outputs, tiers)
    if rows is None:
        return "--model %s cannot be checked: %s records no roster" % (model, outputs)
    models = sorted({r["model"].strip() for r in rows if isinstance(r.get("model"), str) and r["model"].strip()})
    if model.strip() != model or model not in models:
        return "--model %s is not a model the swept roster runs (%s)" % (model, ", ".join(models) or "none")
    return None


def confighash(repo, rev):
    """eval_runs.config_hash of <rev>'s fixture set and key, its paid roster, the default window and the
    classes; no model (A34). The same function grades export-row and gate."""
    key_bytes = tree_key(repo, rev)
    pre = FIXTURES_REL + "/"
    blobs = {f[len(pre):]: tree_blob(repo, rev, f) for f in tree_files(repo, rev)
             if f.startswith(pre) and "/" not in f[len(pre):]}
    ids = sorted(json.loads(key_bytes)["cases"])
    return eval_runs.config_hash(eval_config(fixture_digest(ids, blobs, key_bytes), tree_roster(repo, rev)))


def outputs_sha256(outputs):
    h = hashlib.sha256()
    for n in sorted(os.listdir(outputs)):
        if re.match(r"^(case|real|delta)-.+\.(md|err|rc)$", n):
            with open(os.path.join(outputs, n), "rb") as fh:
                h.update(n.encode() + b"\0")
                h.update(_sha(fh.read()).encode())
    return h.hexdigest()


SCORER_FILES = (REL + "/score.py", "scripts/eval/lib/wilson.py", REL + "/adjudication.py")
VALIDATION_REL = "key/validation.json"


def scorer_digest(repo, rev):
    """64-hex over the scorer files' blobs at <rev> of repo: a pure tree helper."""
    h = hashlib.sha256()
    for p in SCORER_FILES:
        b = tree_blob(repo, rev, p)
        if b is None:
            raise ValueError("%s has no %s" % (rev, p))
        h.update(p.encode() + b"\0")
        h.update(_sha(b).encode())
    return h.hexdigest()


def running_scorer_identity():
    """{scorer_repo, scorer_gitsha, scorer_sha256, scorer_clean, reason} of the code scoring now: this script's own
    checkout and HEAD, with the score.py, wilson.py and adjudication.py actually loaded checked byte for byte
    against that HEAD.
    A missing checkout, or a loaded file that is edited, untracked or loaded from elsewhere, gives scorer_sha256
    None and says why: such a result is diagnostic only."""
    out = {"scorer_repo": None, "scorer_gitsha": None, "scorer_sha256": None, "scorer_clean": False, "reason": ""}
    try:
        repo = toplevel(HERE)
        head = _git(repo, "rev-parse", "HEAD").decode().strip()
    except ValueError as e:
        out["reason"] = "the running scorer has no git checkout and HEAD: %s" % e
        return out
    out.update(scorer_repo=repo, scorer_gitsha=head)
    loaded = {REL + "/score.py": os.path.abspath(__file__),
              "scripts/eval/lib/wilson.py": os.path.abspath(sys.modules[wilson.__module__].__file__),
              REL + "/adjudication.py": os.path.abspath(adjudication.__file__)}
    problems = []
    for rel in SCORER_FILES:
        path = loaded[rel]
        if os.path.realpath(path) != os.path.realpath(os.path.join(repo, rel)):
            problems.append("%s is loaded from outside the scorer checkout" % rel)
            continue
        blob = tree_blob(repo, head, rel)
        if blob is None:
            problems.append("%s is not committed at HEAD" % rel)
            continue
        with open(path, "rb") as fh:
            if fh.read() != blob:
                problems.append("%s differs from HEAD" % rel)
    if problems:
        out["reason"] = "; ".join(problems)
        return out
    out.update(scorer_sha256=scorer_digest(repo, head), scorer_clean=True)
    return out


def known_identity(ident):
    sha = ident.get("scorer_sha256")
    return ident.get("scorer_clean") is True and isinstance(sha, str) and HEX64.match(sha) is not None


def settled_identity(before):
    after = running_scorer_identity()
    if after != before:
        return dict(after, scorer_sha256=None, scorer_clean=False,
                    reason="the scorer or its HEAD changed while scoring")
    return before


STAMP = "swept.json"


def stamp(repo, outputs, fixtures, key, panel=None, tiers=ROSTER_TIER, only="", recheck=False, critics=None,
          model=None, requests=None):
    """Write <outputs>/swept.json: the hashes of the tree run.sh sweeps (HEAD). `clean` is false when the
    working tree differs from HEAD on any gate input (a CBS path, critics.json, or any file of this eval but
    results.jsonl, which export-row writes between sweeps), or the sweep reads other fixtures or another key, runs
    another panel command than the tree's critic-panel.sh, another tier set than the gate's roster, or a
    subset of the cases. recheck (run.sh, after the panel loop) keeps `clean` only when the earlier stamp was
    clean and HEAD and both hashes are unchanged, so a tree edited during the sweep is caught. `rechecked` is
    true only after the recheck, so a sweep interrupted mid-loop (its outputs possibly mixed with an earlier
    sweep's) is refused. The start stamp also writes <outputs>/run-manifest.json (execution_manifest) and refuses
    a --model the effective roster does not run; the recheck completes that manifest."""
    if not recheck and model:
        why = model_conflict(outputs, model, tiers)
        if why:
            raise ValueError(why)
    if not recheck:
        loose = sorted(k for k in os.environ if UNRECORDABLE_SETTING.match(k)
                       and k not in RECORDED_OVERRIDES and k not in RUN_SH_OWNED)
        if loose:
            raise ValueError("the environment carries execution settings the run manifest cannot record: %s; "
                             "unset them for a gate sweep" % ", ".join(loose))
    inputs = cbs_paths(repo, "HEAD") + [REL, CRITICS_REL, ":(exclude)" + RESULTS]
    dirty = _git(repo, "status", "--porcelain", "--", *inputs).strip()
    def same(path, rel):
        return os.path.realpath(path) == os.path.realpath(os.path.join(repo, rel))
    own = (same(fixtures, FIXTURES_REL) and same(key, KEY_REL) and tiers == ROSTER_TIER and not only
           and (panel is None or same(panel, PANEL_REL)))
    rec = {"tree": _git(repo, "rev-parse", "HEAD").decode().strip(), "cbs_hash": cbs_hash(repo, "HEAD"),
           "confighash": confighash(repo, "HEAD"), "clean": not dirty and own, "rechecked": recheck}
    if recheck:
        try:
            with open(os.path.join(outputs, STAMP), encoding="utf-8") as fh:
                prev = json.load(fh)
        except (OSError, ValueError):
            prev = {}
        rec["clean"] = (rec["clean"] and isinstance(prev, dict) and prev.get("clean") is True
                        and all(prev.get(f) == rec[f] for f in ("tree", "cbs_hash", "confighash")))
    os.makedirs(outputs, exist_ok=True)
    with open(os.path.join(outputs, STAMP), "w", encoding="utf-8") as fh:
        json.dump(rec, fh, sort_keys=True)
    if recheck:
        manifest = read_manifest(outputs)
        if manifest is not None and not manifest.get("finished_at"):
            manifest = complete_manifest(outputs, manifest)
    else:
        manifest = execution_manifest(outputs, repo, fixtures, key, [c for c in (critics or "").split(",") if c],
                                      {"tiers": tiers, "only": only or None, "model_label": model or None,
                                       "panel": "tree" if panel is None or same(panel, PANEL_REL) else "other"},
                                      requests)
    if manifest is not None:
        with open(os.path.join(outputs, MANIFEST), "w", encoding="utf-8") as fh:
            json.dump(manifest, fh, sort_keys=True, indent=1)
    return rec


def check_stamp(repo, rev, outputs):
    """Refuse outputs run.sh did not sweep from a clean <rev>-equivalent tree."""
    try:
        with open(os.path.join(outputs, STAMP), encoding="utf-8") as fh:
            rec = json.load(fh)
    except (OSError, ValueError):
        raise ValueError("%s has no readable %s: not a run.sh sweep" % (outputs, STAMP))
    if not isinstance(rec, dict) or rec.get("clean") is not True:
        raise ValueError("%s was swept from a working tree that differs from its HEAD, or other fixtures, panel or tiers, or a subset" % outputs)
    for f, want in (("cbs_hash", cbs_hash(repo, rev)), ("confighash", confighash(repo, rev))):
        if rec.get(f) != want:
            raise ValueError("%s was swept at %s %s, %s is at %s" % (outputs, f, str(rec.get(f))[:12], rev, want[:12]))
    # A stamp without the key predates the recheck (the first baseline sweeps); only an explicit false refuses.
    if rec.get("rechecked") is False:
        raise ValueError("%s was never re-stamped after its panel loop: an interrupted sweep" % outputs)


def gate_row(repo, rev, outputs):
    """The results.jsonl row of one sweep's outputs, scored against <rev>'s key and roster."""
    if not os.path.isdir(outputs):
        raise ValueError("no outputs dir: %s" % outputs)
    check_stamp(repo, rev, outputs)
    return score_row(repo, rev, outputs)[0]


def score_row(repo, rev, outputs, roster_rev=None, only=None):
    """(row, res): the results row of <outputs> scored against <rev>'s key under the running scorer. The roster
    falls back to <roster_rev>'s (default rev) when the bundle records none; only limits the cases scored. No stamp
    check: gate_row checks one against rev, replay.py against the bundle's own execution tree."""
    before = running_scorer_identity()
    with tempfile.NamedTemporaryFile(suffix=".json") as kf:
        kf.write(tree_key(repo, rev))
        kf.flush()
        res = score(outputs, None, kf.name, sweep_roster(outputs, tree_roster(repo, roster_rev or rev)), only)
    m = res["metrics"]
    keep = ("cases", "defects", "unscored", "leaked")
    ident = settled_identity(before)
    prov = execution_fields(outputs)
    reasons = res["ineligibility_reasons"] + ([] if known_identity(ident) else ["scorer-identity-unverified"])
    row = dict({"run_id": os.path.basename(os.path.abspath(outputs)), "tree": _git(repo, "rev-parse", rev).decode().strip(),
                "cbs_hash": cbs_hash(repo, rev), "confighash": confighash(repo, rev), "status": res["status"],
                "metrics": {k: v for k, v in m.items() if k in keep or (k.startswith("panel.") and ".class." not in k)},
                "class_recall": {c: m["panel.class.%s.recall" % c] for c in CLASSES if "panel.class.%s.recall" % c in m},
                "responded": res["responded"], "outputs_sha256": outputs_sha256(outputs),
                "scorer_sha256": ident["scorer_sha256"] if known_identity(ident) else None,
                "scorer_gitsha": ident["scorer_gitsha"], "scorer_reason": ident["reason"] or None,
                "scored_at": _now(), "decision_eligible": not reasons, "ineligibility_reasons": reasons,
                "gold_revision": running_gold_revision(), "config": row_config(bundle_manifest(outputs))}, **prov)
    return row, res


def running_gold_revision():
    path = os.path.join(HERE, VALIDATION_REL)
    if not os.path.isfile(path):
        return None
    try:
        _, problems, gold = adjudication.load_validation(path, load_key(os.path.join(HERE, "key", "seeds.json"))["cases"])
    except (OSError, ValueError) as e:
        problems = [str(e)]
    if problems:
        print("score.py: %s fails lint (%s): no gold_revision is recorded" % (path, problems[0]), file=sys.stderr)
        return None
    return gold


def execution_fields(outputs):
    try:
        m = read_manifest(outputs)
        status = "missing" if m is None else (m.get("provenance") or {}).get("status") or "unknown"
    except ValueError:
        m, status = None, "unreadable"
    code = (m or {}).get("code_under_test_sha")
    if code is None:
        try:
            with open(os.path.join(outputs, STAMP), encoding="utf-8") as fh:
                code = json.load(fh).get("tree")
        except (OSError, ValueError, AttributeError):
            code = None
    return {"execution_id": (m or {}).get("execution_id"), "code_under_test_sha": code,
            "provenance_status": status, "bundle_sha256_v2": bundle_sha256_v2(outputs)}


def _arm(runs, name):
    """{case id: [per-execution values]} of one arm's score objects, one execution counted once; the value of a
    seeded case is its share of defects found, of a clean case 1 when it drew a blocking finding. A rescore of
    an execution carries the same execution_id, so it is never a repeat."""
    if not isinstance(runs, list) or not all(isinstance(r, dict) for r in runs):
        raise ValueError("%s scores must be a JSON list of execution score objects" % name)
    seen, dups, per, first = set(), [], {}, {}
    for r in runs:
        ex = r.get("execution_id")
        if not isinstance(ex, str) or not ex:
            raise ValueError("%s scores: every object needs an execution_id" % name)
        if ex in seen:
            dups.append(ex if r.get("cases") == first[ex] else ex + " (values differ)")
            continue
        seen.add(ex)
        first[ex] = r.get("cases")
        for cid, c in sorted((r.get("cases") or {}).items()):
            if isinstance(c, dict) and eval_runs._num(c.get("hit")) and eval_runs._num(c.get("defects")) and c["defects"]:
                per.setdefault(cid, []).append(c["hit"] / c["defects"])
            elif isinstance(c, dict) and isinstance(c.get("fp"), bool):
                per.setdefault(cid, []).append(1.0 if c["fp"] else 0.0)
    return per, sorted(seen), dups


def compare_paired(base_runs, cand_runs, key_path):
    """Pair-cluster comparison of two arms over the same twin pairs (design: Comparisons and uncertainty).
    Each arm is a list of execution score objects {execution_id, cases: {case id: {hit, defects} | {fp}}}
    (score()'s per-case rows). Repeats are averaged within each arm per case first; then the per-case
    candidate-minus-baseline differences are bootstrapped (eval_runs.bootstrap_ci: 2,000 resamples, seed 0, 95%
    percentile) stratified by corpus kind and split. A case an arm lacks is omitted and named, never dropped;
    eligibility needs the whole planned cohort in both arms. Order of executions or repeat labels cannot change
    the result. No policy threshold is applied."""
    key = load_key(key_path)["cases"]
    (b, b_ids, b_dups), (c, c_ids, c_dups) = _arm(base_runs, "baseline"), _arm(cand_runs, "candidate")
    mean = lambda xs: math.fsum(xs) / len(xs)  # noqa: E731
    common = sorted(cid for cid in key if cid in b and cid in c)
    omitted = [{"case": cid, "missing_in": [n for n, arm in (("baseline", b), ("candidate", c)) if cid not in arm]}
               for cid in sorted(key) if cid not in common]
    conflicting = [d for d in b_dups + c_dups if d.endswith(" (values differ)")]
    reasons = (["no-baseline-executions"] if not b_ids else []) + (["no-candidate-executions"] if not c_ids else []) \
        + (["omitted-cases:%d" % len(omitted)] if omitted else []) \
        + (["conflicting-duplicate-executions:%d" % len(conflicting)] if conflicting else [])
    out = {"common": common, "omitted": omitted, "eligible": not reasons, "reasons": reasons,
           "executions": {"baseline": b_ids, "candidate": c_ids},
           "duplicate_executions": {"baseline": b_dups, "candidate": c_dups},
           "repeats": {"baseline": {cid: len(b[cid]) for cid in sorted(b)},
                       "candidate": {cid: len(c[cid]) for cid in sorted(c)}}, "metrics": {}}
    clusters = {}
    for cid in common:
        c_key = key[cid]
        cl = clusters.setdefault((str(c_key.get("split") or "all"), str(c_key.get("pair") or cid)), {})
        cl["recall" if c_key["kind"] == "seeded" else "fp_rate"] = (cid, round(mean(c[cid]) - mean(b[cid]), 12))
    strata = sorted({s for s, _ in clusters})
    groups = [[clusters[k] for k in sorted(clusters) if k[0] == s] for s in strata]
    out["clusters"] = len(clusters)
    for name in ("recall", "fp_rate"):
        flat = [cl[name][1] for g in groups for cl in g if name in cl]
        if not flat:
            continue

        def stat(gs, name=name):
            xs = [cl[name][1] for g in gs for cl in g if name in cl]
            return mean(xs) if xs else None
        ci = eval_runs.bootstrap_ci(groups, stat=stat, strata=True, level=0.95, b=2000, seed=0)
        out["metrics"][name] = {"cases": len(flat), "delta": round(mean(flat), 9),
                                "lo": None if ci is None else round(ci["lo"], 9),
                                "hi": None if ci is None else round(ci["hi"], 9),
                                "strata": {s: len(g) for s, g in zip(strata, groups)},
                                "per_case": {cl[name][0]: cl[name][1] for g in groups for cl in g if name in cl}}
    return out


def null_draws(fixtures, cases, window=DEFAULT_WINDOW):
    """{seeded case id: (file, line)}: one added line of the seeded diff at least NULL_MIN_GAP lines from every defect
    line of its file, and further than that defect's window plus the case's widest, so no finding is within both (a
    line of another file qualifies), drawn with random.Random(NULL_SEED) over the key in id order. A diff with no such
    line draws none, so it leaves the control's denominator."""
    rng, out = random.Random(NULL_SEED), {}
    for cid, c in sorted(cases.items()):
        if c["kind"] != "seeded":
            continue
        name = cid + (DELTA_SUFFIX if c.get("delta") is True else ".patch")
        with open(os.path.join(fixtures, name), encoding="utf-8") as fh:
            files = patch_files(fh.read())
        wide = max(d.get("window", window) for d in c["defects"])
        pool = sorted((f, n) for f, lines in files.items() for n in lines
                      if all(f != norm_path(d["file"])
                             or abs(n - d["line"]) >= max(NULL_MIN_GAP, d.get("window", window) + wide + 1)
                             for d in c["defects"]))
        if pool:
            out[cid] = rng.choice(pool)
    return out


def bound_labels(outputs, fixtures, cases, per_case, gold, path):
    """({(case, finding sha): label}, number of scored cases no label can bind to) of one bundle. A label binds only
    where the bundle's manifest records the case inputs the fixtures hold now."""
    recorded = (read_manifest(outputs) or {}).get("inputs") or {}
    inputs = case_inputs(fixtures, cases, sorted(per_case))
    usable = {c: adjudication.case_input_sha256(v) for c, v in inputs.items() if recorded.get(c) == v}
    shas = {c: {adjudication.finding_sha256(f) for f in per_case[c][0]} for c in usable}
    labels, diags = adjudication.load_adjudications(path, usable, gold, shas)
    clash = ["%s %s" % (d["case"], d["identity"]) for d in diags if d["reason"] == "conflict"]
    if clash:
        raise ValueError("conflicting adjudication labels refuse the grades: %s" % ", ".join(clash))
    return labels["findings"], len(per_case) - len(usable)


def miss_grade(cid, defect, near, labels):
    got = [(f, labels.get((cid, adjudication.finding_sha256(f)))) for f in near]
    right = [f for f, lab in got if lab and lab["correctness"] == "correct" and defect["id"] in lab["target_ids"]]
    if right:
        return "proxy-false-miss", any(f["sev"] in GATING for f in right)
    if all(lab and lab["correctness"] in ("correct", "incorrect") for _, lab in got):
        return "genuine-located", False
    return "undecided", False


def _tally():
    return {"bins": dict.fromkeys(BINS, 0), "gating_hits": 0, "null_window": [0, 0], "clean_twin": [0, 0],
            "grades": dict.fromkeys(("proxy-false-miss", "blocking", "genuine-located", "undecided"), 0)}


def miss_bundle(per_case, cases, critics, members, window, draws, labels):
    """(totals, {(case, defect id, member): (bin, cell)}) of one bundle; totals is {half: {member: tally}}."""
    totals = {h: {w: _tally() for w in members} for h in HALVES}
    cells = {}
    seeded = {c.get("pair"): c for c in cases.values() if c["kind"] == "seeded"}
    for cid, c in sorted(cases.items()):
        for who in members:
            t = totals[c["split"]][who]
            mine = None
            if cid in per_case:
                findings, part = per_case[cid]
                slugs = critics if who == "panel" else [who]
                if any(part[s]["state"] == "answered" for s in slugs):
                    mine = [f for f in findings if f["critic"] in slugs]
            if c["kind"] == "clean":
                twin = seeded.get(c.get("pair"))
                if mine is not None and twin:
                    t["clean_twin"][1] += 1
                    t["clean_twin"][0] += any(loc_hit(f, d, window) for f in mine for d in twin["defects"])
                continue
            if mine is not None and cid in draws:
                path, line = draws[cid]
                wide = max(d.get("window", window) for d in c["defects"])
                t["null_window"][1] += 1
                t["null_window"][0] += any(f["file"] == path and abs(f["line"] - line) <= wide for f in mine)
            for d in c["defects"]:
                note = ""
                if mine is None:
                    got = "unscored"
                else:
                    near = [f for f in mine if loc_hit(f, d, window)]
                    hits = [f for f in near if class_hit(f, d)]
                    got = "key-hit" if hits else ("location-only" if near else "no-location")
                    t["gating_hits"] += any(f["sev"] in GATING for f in hits)
                    if got == "location-only" and labels is not None:
                        grade, blocking = miss_grade(cid, d, near, labels)
                        t["grades"][grade] += 1
                        t["grades"]["blocking"] += blocking
                        note = "(%s%s)" % (grade, ", blocking" if blocking else "")
                t["bins"][got] += 1
                cells[(cid, d["id"], who)] = (got, got + note)
    return totals, cells


def judged_row(ledger):
    rows = [r for r in eval_runs.read_rows(ledger) if r["eval"] == JUDGED_EVAL and r["status"] == "ok"]
    return {k: rows[-1][k] for k in ("run_id", "model", "metrics", "ci")} if rows else None


def misses(bundles, fixtures, key_path, critics, window=DEFAULT_WINDOW, validation=None, adjudications=None,
           ledger=None):
    """The miss report of one or more bundles. Everything it returns about the sealed half is a whole-half total."""
    cases, canary = (lambda k: (k["cases"], k["canary"]))(load_key(key_path))
    if any(c.get("split") not in HALVES for c in cases.values()):
        raise ValueError("every case of the key needs split open or sealed")
    halves = [h for h in HALVES if any(c["split"] == h for c in cases.values())]
    critics = sorted(set(critics))
    members = critics + (["panel"] if len(critics) > 1 else [])
    if "panel" in critics:
        raise ValueError("panel is a reserved name: two or more critics add the panel row")
    draws = null_draws(fixtures, cases, window)
    gold = None
    if adjudications:
        if not validation:
            raise ValueError("--adjudications needs a validation sidecar (--validation, or validation.json beside "
                             "the key)")
        _, problems, gold = adjudication.load_validation(validation, cases)
        if problems:
            raise ValueError("the validation sidecar fails lint: %s" % "; ".join(problems[:3]))
    out_bundles, seen = [], {}
    for outputs in bundles:
        if not os.path.isdir(outputs):
            raise ValueError("no outputs dir: %s" % outputs)
        ran = {r["slug"] for r in run_roster_rows(outputs) or []}
        roster = sorted(set(critics) | ran)
        per_case, leaked, _, _ = read_cases(outputs, sorted(cases), roster, (canary,) + KEY_MARKERS)
        per_case = {c: v for c, v in per_case.items() if c not in leaked}
        labels, unbound = None, 0
        if adjudications:
            labels, unbound = bound_labels(outputs, fixtures, cases, per_case, gold, adjudications)
        totals, cells = miss_bundle(per_case, cases, critics, members, window, draws, labels)
        for k, v in cells.items():
            seen.setdefault(k, []).append(v)
        out_bundles.append({"name": redact_ids(os.path.basename(os.path.abspath(outputs)), cases),
                            "unbound_cases": unbound, "totals": {h: totals[h] for h in halves}})
    stability = {h: {w: {"stable": 0, "flaky": 0} for w in members} for h in halves}
    open_defects = []
    classes = {(cid, d["id"]): d["class"] for cid, c in cases.items() for d in c["defects"]}
    for (cid, did, who), got in sorted(seen.items()):
        state = "stable" if len({b for b, _ in got}) == 1 else "flaky"
        stability[cases[cid]["split"]][who][state] += 1
        if cases[cid]["split"] == "open":
            open_defects.append({"case": cid, "defect": did, "class": classes[(cid, did)], "critic": who,
                                 "bins": [cell for _, cell in got], "stability": state})
    verified = judged_row(ledger)
    if verified:
        verified["run_id"] = redact_ids(verified["run_id"], cases)
    return {"critics": critics, "members": members, "window": window, "graded": bool(adjudications),
            "bundles": out_bundles, "open_defects": open_defects, "stability": stability, "verified": verified,
            "null_window": {"seed": NULL_SEED, "min_gap": NULL_MIN_GAP,
                            "draws": {c: list(v) for c, v in sorted(draws.items()) if cases[c]["split"] == "open"}}}


def _scored(tally):
    return sum(tally["bins"].values()) - tally["bins"]["unscored"]


def _proxy_cell(k, n):
    b = wilson(k, n)
    return "%d/%d%s" % (k, n, " [%.2f,%.2f]" % (b["lo"], b["hi"]) if b else "")


def report_judged(row):
    if row is None:
        return "verified: unavailable (no ok %s row in the eval-runs ledger; the judged eval computes it)" % JUDGED_EVAL

    def cell(name):
        k, n, b = row["metrics"].get(name + ".k"), row["metrics"].get(name + ".n"), row["ci"].get(name)
        if k is None or n is None:
            return "unavailable"
        return "%g/%g%s" % (k, n, " [%.2f,%.2f]" % (b["lo"], b["hi"]) if b else "")
    return "verified (judged run %s): catch rate gating %s, any-severity %s; clean pass %s" % (
        row["run_id"], cell("catch_rate"), cell("catch_rate_any_severity"), cell("clean_pass_rate"))


def report_misses(res):
    out = ["review-panel misses: bundles %s; critics %s; window %d; null-window seed %d"
           % (",".join(b["name"] for b in res["bundles"]), ",".join(res["critics"]), res["window"], NULL_SEED),
           "automated proxies, not verified accuracy; open defects one by one (bins in bundle order), the sealed half "
           "as totals only"]
    for d in res["open_defects"]:
        out.append("%s %s [%s] %s: %s %s" % (d["case"], d["defect"], d["class"], d["critic"], ",".join(d["bins"]),
                                             d["stability"]))
    for b in res["bundles"]:
        out.append("bundle %s" % b["name"])
        if b["unbound_cases"]:
            out.append("grades: %d scored case(s) have unrecorded or changed inputs, so no label binds there"
                       % b["unbound_cases"])
        for half, members in b["totals"].items():
            for who in res["members"]:
                t, head = members[who], "%-6s %s" % (half, who)
                out.append("%s bins: %s" % (head, ", ".join("%s %d" % (x, t["bins"][x]) for x in BINS)))
                out.append("%s location-only share %d/%d defects; null window %d/%d cases; clean twin at the seed line "
                           "(secondary) %d/%d" %((head, t["bins"]["location-only"], _scored(t)) + tuple(t["null_window"])
                                      + tuple(t["clean_twin"])))
                if res["graded"]:
                    g = t["grades"]
                    out.append("%s location-only grades: proxy-false-miss %d (blocking %d), genuine-located %d, "
                               "undecided %d" % (head, g["proxy-false-miss"], g["blocking"], g["genuine-located"],
                                                 g["undecided"]))
    out.append("across %d bundle(s):" % len(res["bundles"]))
    for half, members in res["stability"].items():
        for who in res["members"]:
            out.append("%-6s %s stable %d, flaky %d" % (half, who, members[who]["stable"], members[who]["flaky"]))
    for cid, (path, line) in res["null_window"]["draws"].items():
        out.append("null-window draw %s %s:%d" % (cid, path, line))
    for b in res["bundles"]:
        for who in res["members"]:
            tallies = [m[who] for m in b["totals"].values()]
            n = sum(_scored(t) for t in tallies)
            out.append("proxy %s %s: key-match any-severity %s, gating %s"
                       % (b["name"], who, _proxy_cell(sum(t["bins"]["key-hit"] for t in tallies), n),
                          _proxy_cell(sum(t["gating_hits"] for t in tallies), n)))
    out.append(report_judged(res["verified"]))
    return "\n".join(out)


def redact_ids(text, cases):
    names = {}
    for cid, c in cases.items():
        if c.get("split") != "open":
            names[cid] = "<sealed case>"
            names.update({d["id"]: "<sealed defect>" for d in c.get("defects", [])})
    for name in sorted(names, key=len, reverse=True):
        text = text.replace(name, names[name])
    return text


def redact_sealed(text, key_path):
    try:
        return redact_ids(text, load_key(key_path)["cases"])
    except (OSError, ValueError):
        return text


def report(res):
    m = res["metrics"]
    out = ["review-panel: %d cases, %d defects, unscored=%d, leaked=%d, status=%s"
           % (m["cases"], m["defects"], m["unscored"], m["leaked"], res["status"])]
    for cid in res["leaks"]:
        out.append("LEAK %s: its transcript carries a key marker - the critic saw the answer" % cid)

    def fmt(x):
        return "  -  " if x is None else "%.2f" % x
    out.append("automated proxies, not verified accuracy: key-match = a finding at a labelled defect's place whose "
               "words match its class; location-match = the place only; labelled-clean blocking = a Critical or "
               "Important finding on a labelled-clean twin")
    out.append("%-12s %-9s %-9s %-9s %-9s %-9s %s" % ("critic", "key-match", "location", "key-gate", "key-prec",
                                                      "clean-blk", "n"))
    for who in res["critics"] + ["panel"]:
        out.append("%-12s %-9s %-9s %-9s %-9s %-9s n=%d labelled-defect cases, %d labelled-clean, %d findings" % (
            who, fmt(m.get(who + ".key_match_recall")), fmt(m.get(who + ".location_match_recall")),
            fmt(m.get(who + ".key_match_recall_gating")), fmt(m.get(who + ".key_match_precision")),
            fmt(m.get(who + ".labelled_clean_block_rate")), m.get(who + ".seeded_scored", 0),
            m.get(who + ".clean_scored", 0), m.get(who + ".findings", 0)))
    for who, cats in sorted(res.get("coverage", {}).get("critics", {}).items()):
        out.append("%-12s participation over %d scored cases: %s" % (
            who, res["coverage"]["scored"], ", ".join("%s %d" % (c, cats[c]) for c in CATEGORIES)))
    out.extend(report_verified(res.get("verified"), res["critics"]))
    for who in res["critics"] + ["panel"]:
        parts = ["%s %s (n=%d)" % (c, fmt(m.get("%s.class.%s.recall" % (who, c))), m.get("%s.class.%s.n" % (who, c), 0))
                 for c in CLASSES if ("%s.class.%s.n" % (who, c)) in m]
        if parts:
            out.append("%-12s by class: %s" % (who, "; ".join(parts)))
    return "\n".join(out)


def report_verified(v, critics):
    if not v:
        return []

    def fmt(x):
        return "  -  " if x is None else "%.2f" % x

    def span(name):
        m = v["metrics"]
        lo, hi, pt = m.get(name + "_lo"), m.get(name + "_hi"), m.get(name)
        return fmt(pt) if pt is not None or lo is None else "[%s,%s]" % (fmt(lo), fmt(hi))
    co = v["cohort"]
    out = ["verified (adjudicated, gold %s): %d validated cases in whole pairs, %d pending, %d excluded%s; not a "
           "decision until the cohort is validated and the decision's margin is pre-registered"
           % ((v["gold_revision"] or "none")[:12], len(co["validated"]), len(co["pending"]), len(co["excluded"]),
              "; reasons: " + ", ".join(v["reasons"]) if v["reasons"] else "")]
    for who in critics + ["panel"]:
        cov, c = v["coverage"].get(who) or {}, v["counts"]
        prec = c.get(who + ".adjudicated_precision") or {"k": 0, "n": 0}
        fb = c.get(who + ".verified_false_block_rate") or {"k": 0, "n": 0}
        out.append("%-12s recall %s gating %s adj-prec %s (%d/%d, %d of %d findings decided) false-block %s (%d/%d)"
                   % (who, span(who + ".verified_defect_recall"), span(who + ".verified_gating_recall"),
                      fmt(v["metrics"].get(who + ".adjudicated_precision")), prec["k"], prec["n"],
                      cov.get("decided", 0), cov.get("findings", 0),
                      fmt(v["metrics"].get(who + ".verified_false_block_rate")), fb["k"], fb["n"]))
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(prog="score.py")
    sub = ap.add_subparsers(dest="cmd", required=True)
    pl = sub.add_parser("lint")
    ps = sub.add_parser("score")
    pm = sub.add_parser("misses")
    pm.add_argument("--outputs", action="append", required=True, help="a sweep's outputs dir; repeat for stability")
    pm.add_argument("--critics", default="codex")
    pm.add_argument("--window", type=int, default=DEFAULT_WINDOW)
    pm.add_argument("--ledger", help="the eval-runs ledger the verified row is read from")
    pm.add_argument("--json")
    pcr = sub.add_parser("cap-refused")
    pcr.add_argument("errfile", help="a case's stderr file")
    for p in (pl, ps, pm):
        p.add_argument("--fixtures", default=os.path.join(HERE, "fixtures"))
        p.add_argument("--key", default=os.path.join(HERE, "key", "seeds.json"))
    pl.add_argument("--min-real", type=int, default=0)
    pl.add_argument("--src", help="the repo real cases' base and fix commits live in (default this checkout)")
    for p in (pl, ps, pm):
        p.add_argument("--validation", help="the gold sidecar (default validation.json beside --key, when present)")
    ps.add_argument("--adjudications", help="a JSONL of bound finding labels: adds the verified family")
    pm.add_argument("--adjudications", help="a JSONL of bound finding labels: grades each location-only defect")
    tree_cmds = {}
    for name in ("cbs-paths", "cbs-hash", "confighash"):
        tree_cmds[name] = sub.add_parser(name)
        tree_cmds[name].add_argument("rev")
    pst = sub.add_parser("stamp")
    pst.add_argument("outputs")
    pst.add_argument("--fixtures", default=os.path.join(HERE, "fixtures"))
    pst.add_argument("--key", default=os.path.join(HERE, "key", "seeds.json"))
    pst.add_argument("--panel", default=None)
    pst.add_argument("--tiers", default=ROSTER_TIER)
    pst.add_argument("--only", default="")
    pst.add_argument("--recheck", action="store_true")
    pst.add_argument("--critics", default="", help="the requested roster, recorded in the run manifest")
    pst.add_argument("--model", default=None, help="the critic model label; refused unless the roster runs it")
    pst.add_argument("--requests", default=None, type=json.loads,
                     help="run.sh's pre-flight record as JSON: {slug: {handed_provider, provider, path}}")
    pe = sub.add_parser("export-row")
    pe.add_argument("outputs")
    pe.add_argument("--results", default=os.path.join(HERE, "results.jsonl"))
    pe.add_argument("--snapshot", help="the pinned main commit of a paired sweep, recorded on the row")
    pe.add_argument("--side", choices=("base", "head"), help="which side of the paired sweep this row is")
    pv = sub.add_parser("verify-row")
    pv.add_argument("row")
    pv.add_argument("outputs")
    pv.add_argument("--tree", default="HEAD")
    pv.add_argument("--validation", help="the sidecar a claimed gold_revision is checked against (default the "
                                         "running scorer checkout's key/validation.json)")
    for p in list(tree_cmds.values()) + [pst, pe, pv]:
        p.add_argument("--repo", help="the git repo the revs name (default this checkout)")
    pid = sub.add_parser("scorer-identity")
    pid.add_argument("--json", action="store_true")
    pc = sub.add_parser("compare-paired")
    pc.add_argument("--baseline-scores", required=True)
    pc.add_argument("--candidate-scores", required=True)
    pc.add_argument("--key", default=os.path.join(HERE, "key", "seeds.json"))
    ps.add_argument("--outputs", required=True)
    ps.add_argument("--critics", default="")
    ps.add_argument("--only", default="")
    ps.add_argument("--window", type=int, default=DEFAULT_WINDOW)
    ps.add_argument("--json")
    ps.add_argument("--ledger")
    ps.add_argument("--no-ledger", action="store_true")
    ps.add_argument("--meta-json", default="{}")
    ps.add_argument("--model", help="the critic model, recorded on the row and in its config")
    a = ap.parse_args(argv)

    if a.cmd == "lint":
        try:
            problems, n_seeded, n_clean = lint(a.fixtures, a.key, a.min_real, a.src, sidecar(a))
        except ValueError as e:
            print("score.py: %s" % e, file=sys.stderr)
            return 2
        for p in problems:
            print("lint: %s" % p, file=sys.stderr)
        print("review-panel lint: %d seeded, %d clean, %d problem(s)" % (n_seeded, n_clean, len(problems)))
        return 1 if problems else 0
    if a.cmd == "cap-refused":
        try:
            slug = cap_refused(a.errfile)
        except OSError as e:
            print("score.py cap-refused: %s" % e, file=sys.stderr)
            return 2
        if slug is None:
            return 1
        print(slug)
        return 0
    if a.cmd == "scorer-identity":
        ident = running_scorer_identity()
        if a.json:
            print(json.dumps(ident, sort_keys=True))
        else:
            print(ident["scorer_sha256"] or "null (%s)" % ident["reason"])
        return 0
    if a.cmd == "misses":
        try:
            critics = [c for c in a.critics.split(",") if c]
            if not critics:
                raise ValueError("--critics names no critic")
            res = misses(a.outputs, a.fixtures, a.key, critics, a.window, sidecar(a), a.adjudications, a.ledger)
            if a.json:
                with open(a.json, "w", encoding="utf-8") as fh:
                    json.dump(res, fh, indent=2, sort_keys=True)
        except (OSError, ValueError, KeyError) as e:
            print("score.py misses: %s" % redact_sealed(str(e), a.key), file=sys.stderr)
            return 2
        print(report_misses(res))
        return 0
    if a.cmd == "compare-paired":
        try:
            arms = []
            for path in (a.baseline_scores, a.candidate_scores):
                with open(path, encoding="utf-8") as fh:
                    arms.append(json.load(fh))
            res = compare_paired(arms[0], arms[1], a.key)
        except (OSError, ValueError) as e:
            print("score.py compare-paired: %s" % e, file=sys.stderr)
            return 2
        print(json.dumps(res, sort_keys=True))
        return 0 if res["eligible"] else 1
    if a.cmd in tree_cmds or a.cmd in ("stamp", "export-row", "verify-row"):
        try:
            return tree_main(a)
        except (OSError, ValueError, KeyError) as e:
            print("score.py %s: %s" % (a.cmd, e), file=sys.stderr)
            return 2

    try:
        meta = json.loads(a.meta_json)
        if not isinstance(meta, dict):
            raise ValueError("--meta-json must be an object")
        critics = [c for c in a.critics.split(",") if c]
        # The panel header carries counts, not names: without the roster a
        # responding critic with zero findings would drop out of the metrics.
        if not critics:
            raise ValueError("--critics is required (the panel roster)")
        only = [c for c in a.only.split(",") if c]
        if a.model and model_conflict(a.outputs, a.model):
            raise ValueError(model_conflict(a.outputs, a.model))
        before = running_scorer_identity()
        res = score(a.outputs, a.fixtures, a.key, critics, only or None, a.window, sidecar(a), a.adjudications)
        ident = settled_identity(before)
    except (OSError, ValueError) as e:
        print("score.py: %s" % e, file=sys.stderr)
        return 2
    scorer = {"scorer_sha256": ident["scorer_sha256"] if known_identity(ident) else None,
              "scorer_gitsha": ident["scorer_gitsha"], "scorer_reason": ident["reason"] or None}
    res.update(scorer)
    recorded = bundle_manifest(a.outputs)
    res.update(config=row_config(recorded), usage_by_case=usage_by_case(recorded))
    print(report(res))
    if a.json:
        with open(a.json, "w", encoding="utf-8") as fh:
            json.dump(res, fh, indent=2, sort_keys=True)
    if not a.no_ledger:
        ids = only or sorted(load_key(a.key)["cases"])
        config = dict(eval_config(fixture_set_hash(a.fixtures, a.key, ids), res["critics"]), window=a.window)
        if a.model:
            config["critic_model"] = a.model
        reasons = res["ineligibility_reasons"] + ([] if scorer["scorer_sha256"] else ["scorer-identity-unverified"])
        if res.get("verified"):
            meta = dict(meta, verified={k: res["verified"][k] for k in ("metrics", "counts", "coverage", "reasons",
                                                                         "cohort")})
        meta = dict(meta, leaks=res["leaks"], unscored=res["unscored"], coverage=res["coverage"],
                    gold_revision=res["gold_revision"], config=res["config"],
                    decision_eligible=not reasons, ineligibility_reasons=reasons, cli_version=None, effort=None,
                    **dict(scorer, **execution_fields(a.outputs)))
        row = eval_runs.make_row(EVAL_ID, SOURCE, config, res["metrics"], n=res["metrics"]["cases"], model=a.model,
                                 status=res["status"], ci=res["ci"], ci_level=0.95 if res["ci"] else None,
                                 ci_method="wilson" if res["ci"] else None, cases=res["cases"] or None,
                                 artifact=os.path.abspath(a.outputs), meta=meta, repo=HERE)
        eval_runs.append_safe(row, a.ledger, who="review-panel")
    return 0


ROW_FIELDS = ("status", "metrics", "class_recall", "cbs_hash", "confighash", "outputs_sha256", "responded",
              "scorer_sha256", "bundle_sha256_v2", "execution_id", "code_under_test_sha", "provenance_status",
              "decision_eligible", "ineligibility_reasons", "gold_revision", "config")
LEGACY_OPTIONAL_FIELDS = ("responded", "bundle_sha256_v2", "execution_id", "code_under_test_sha",
                          "provenance_status", "decision_eligible", "ineligibility_reasons", "gold_revision", "config")


def sidecar(a):
    if a.validation:
        return a.validation
    path = os.path.join(os.path.dirname(os.path.abspath(a.key)), "validation.json")
    return path if os.path.isfile(path) else None


def tree_main(a):
    repo = a.repo or toplevel()
    if a.cmd == "cbs-paths":
        print("\n".join(cbs_paths(repo, a.rev)))
    elif a.cmd == "cbs-hash":
        print(cbs_hash(repo, a.rev))
    elif a.cmd == "confighash":
        print(confighash(repo, a.rev))
    elif a.cmd == "stamp":
        rec = stamp(repo, a.outputs, a.fixtures, a.key, a.panel, a.tiers, a.only, a.recheck, a.critics, a.model,
                    a.requests)
        if not rec["clean"]:
            print("score.py stamp: the working tree differs from HEAD on a gate input, or the sweep reads other "
                  "fixtures, panel or tiers, or a subset: export-row will refuse this sweep", file=sys.stderr)
    elif a.cmd == "export-row":
        if bool(a.snapshot) != bool(a.side):
            raise ValueError("--snapshot and --side go together: a paired row names both")
        row = gate_row(repo, "HEAD", a.outputs)
        if a.snapshot:
            row["snapshot"] = _git(repo, "rev-parse", "--verify", a.snapshot + "^{commit}").decode().strip()
            row["side"] = a.side
        if row["status"] == "inconclusive":
            raise ValueError("%s is inconclusive (a leak, or no case scored): no row" % a.outputs)
        silent = [r.split(":", 1)[1] for r in row["ineligibility_reasons"] if r.startswith("critic-silent:")]
        if silent:
            raise ValueError("%s: rostered critic %s answered no case of %d scored: no row"
                             % (a.outputs, ",".join(silent), row["responded"]["scored"]))
        with open(a.results, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(row, sort_keys=True) + "\n")
        print("export-row: %s cbs_hash=%s confighash=%s recall_gating=%s fp_rate=%s scorer=%s -> %s"
              % (row["run_id"], row["cbs_hash"][:12], row["confighash"], row["metrics"].get("panel.recall_gating"),
                 row["metrics"].get("panel.fp_rate"), (row["scorer_sha256"] or "null")[:12], a.results))
        if row["scorer_sha256"] is None:
            print("export-row: diagnostic only, the gate never counts this row: %s" % row["scorer_reason"],
                  file=sys.stderr)
    elif a.cmd == "verify-row":
        claimed = json.loads(a.row)
        got = gate_row(repo, a.tree, a.outputs)
        if a.validation:
            got["gold_revision"] = adjudication.gold_revision(a.validation)
        # A row without a `responded` key is not held to one: verify-row cannot tell a row exported before rosters
        # were recorded from one that dropped the key, and CI never runs verify-row. The gate names such a row only when
        # another counted row records a roster; when every counted row lacks one the normal verdict stands.
        legacy = not claimed.get("scorer_sha256")
        if legacy:
            got = dict(got, metrics={k: v for k, v in got["metrics"].items() if k in (claimed.get("metrics") or {})})
            print("verify-row: scorer identity unverified: the row names no scorer_sha256")
        recorded = got["config"]["status"] != "unrecorded"
        bad = [f for f in ROW_FIELDS if claimed.get(f) != got[f]
               and (f not in LEGACY_OPTIONAL_FIELDS or f in claimed or (f == "config" and recorded))
               and not (legacy and f == "scorer_sha256") and not (f == "gold_revision" and not claimed.get(f))]
        if not legacy:
            need = ("bundle_sha256_v2",) + (("execution_id",) if claimed.get("decision_eligible") else ())
            bad += [f for f in need if f not in bad and not claimed.get(f)]
        for f in bad:
            print("verify-row: %s differs: row %s, re-scored %s" % (f, json.dumps(claimed.get(f), sort_keys=True),
                                                                    json.dumps(got[f], sort_keys=True)))
        print("verify-row: %s" % ("MISMATCH " + ",".join(bad) if bad else "the row matches its outputs"))
        return 1 if bad else 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
