"""Find the passages a test pins: a cut there would turn a suite red.

Two sources, both read from the checkout:
  1. the ALLOW rows of the dropped-terms suite: `file<TAB>whole line` a page keeps on purpose;
  2. the literal strings on assertion lines (has, lacks, grep, includes ...) of every suite that
     names a lane file by its path, or by its file name unless that name is generic.
A passage is pinned when it carries an allowed line or contains an asserted literal. Paths a suite
builds from variables, and assertions written as regular expressions, are not seen: a red suite
still drops the cut that broke it.
"""
import collections
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pa_lib  # noqa: E402

ALLOW_SCRIPT = "scripts/docs/test-docs-dropped-terms.sh"
SUITE = re.compile(r"(^|/)(test-[^/]*\.sh|[^/]*-test\.sh|test_[^/]*\.py|[^/]*\.test\.(mjs|js|ts))$")
ASSERT = re.compile(r"\b(has|lacks|assert_has|assert_lacks|assert_contains|assert_not_contains|ref_has|grep|includes|toContain|contains)\b")
LITERAL = re.compile(r"""'([^'\n]{6,})'|"((?:[^"\\\n]|\\.){6,})\"""")
DOC_TOKEN = re.compile(r"[\w.@+/$-]+\.mdc?\b")


def allow_rows(repo, rel=ALLOW_SCRIPT):
    path = os.path.join(repo, rel)
    if not os.path.isfile(path):
        return {}
    out, tag = collections.defaultdict(set), None
    for line in pa_lib.read_text(path).split("\n"):
        if tag is None:
            m = re.search(r"read -r -d '' ALLOW <<'(\w+)'", line)
            tag = m.group(1) if m else None
        elif line == tag:
            break
        elif "\t" in line:
            f, text = line.split("\t", 1)
            out[f].add(text.rstrip())
    return out


def suite_literals(text):
    out = set()
    for line in text.split("\n"):
        if not ASSERT.search(line):
            continue
        for m in LITERAL.finditer(line):
            lit = (m.group(1) or m.group(2)).replace('\\"', '"')
            lit = lit.strip()
            if not lit.startswith("$") and len(lit) >= 8 and (" " in lit or len(lit) >= 16):
                out.add(lit)
    return out


class Pins:
    def __init__(self, repo, allow_script=ALLOW_SCRIPT):
        self.allow = allow_rows(repo, allow_script)
        self.by_name = collections.defaultdict(list)
        self.suites = {}
        for rel in pa_lib.repo_files(repo):
            if not SUITE.search(rel) or not os.path.isfile(os.path.join(repo, rel)):
                continue
            text = pa_lib.read_text(os.path.join(repo, rel))
            tokens = set(DOC_TOKEN.findall(text))
            self.suites[rel] = (tokens, None, text)
            for t in tokens:
                self.by_name[os.path.basename(t)].append(rel)
        self._lits = {}

    def literals(self, rel):
        if rel not in self._lits:
            self._lits[rel] = suite_literals(self.suites[rel][2])
        return self._lits[rel]

    def readers(self, file):
        name = os.path.basename(file)
        out = []
        for rel in dict.fromkeys(self.by_name.get(name, [])):
            if name in pa_lib.GENERIC_NAMES and not any(file in t for t in self.suites[rel][0]):
                continue
            out.append(rel)
        return out

    def reason(self, file, lines):
        """Why this passage is pinned, or None."""
        allowed = self.allow.get(file, set())
        for ln in lines:
            if ln.rstrip() in allowed and ln.strip():
                return f"allow row in {ALLOW_SCRIPT}"
        text = "\n".join(lines)
        for rel in self.readers(file):
            for lit in sorted(self.literals(rel)):
                if lit in text:
                    return f"{rel} asserts {lit[:50]!r}"
        return None
