#!/usr/bin/env python3
"""apply-test-cuts.py — apply a list of test cuts to the tree, the one deterministic way.

A cut is applied by this tool from a list, never by hand. Deciding that a test names no real bug is
a reader's job and is done before the list exists; this tool only applies the list and refuses
whatever it cannot apply safely. It never edits product code and never deletes a shared helper or
test data: it lists helpers that look unused afterwards, for a later PR with its own proof.

Usage:
  apply-test-cuts.py --cut-list FILE [--root DIR] [--apply] [--verify-suite]
                     [--plan-json FILE] [--count-list FILE]... [--list FILE]...
                     [--regret-manifest FILE --batch ID [--cut-commit SHA|PENDING] [--cut-date YYYY-MM-DD|PENDING]]

  Without --apply this is a dry run: the report names every file it would delete, every row or test
  it would remove, every table entry it would update, every place that still names a deleted file,
  and the helpers that look unused afterwards; nothing is written. --apply writes exactly that.
  Exit: 0 clean, 1 a refusal, a dangling reference or a failed verification, 2 usage.

Cut list: tab-separated, one cut per line, '#' comments and blank lines ignored.
    suite <TAB> WHOLE-FILE
    suite <TAB> row_label_or_test_title [<TAB> occurrence [<TAB> shortcut-tag]]
  suite       repo-relative path. A line number is never a target and is refused.
  WHOLE-FILE  delete the suite file and its rows in the suite lists.
  shell       target = the row's label, exactly as written in the file. Cut only when the row
              passes the strict "only compares" rule below.
  JS/TS       target = the full test title, enclosing describe() titles joined with " > ".
  Python      target = the dotted name, "Class.test_name" or "test_name".
  occurrence  1-based; required when the title occurs more than once, otherwise optional.
  shortcut-tag  with --count-list: lower that (suite, tag) count by one per cut row.

The "only compares" rule for a shell row (docs spec section 7), applied to every row:
  1. the row is one complete line (no continuation, no open quote or heredoc around it);
  2. its label appears on exactly one line of the file;
  3. the line holds no command, subshell, pipe, redirect or substitution, and the helper it calls is
     defined once in the suite, runs no program but echo, printf and grep, writes nothing but a
     pass/fail counter, and prints a result. A helper that cannot be read that way counts as
     running something, and the row is refused.
Also refused: a row inside a loop, a row whose removal would leave an empty block, and a result
that no longer passes `bash -n`.

--regret-manifest FILE writes one row per cut suite in the cuts file `standing-table.py regret --cuts`
reads: batch, suite, cut_commit, cut_date, product files (the files the suite names before the cut,
found by standing-table.py's own matcher). The commit and date do not exist until the cut merges, so
they default to PENDING; fill them in after the merge. `regret` refuses a row still holding PENDING.

Every cut (whole file, row or test) is refused for a trust-path suite (by pattern, by sibling, or marked trust-path in suite-tiers.tsv). A whole-file cut is also refused for a suite
paired with a wired hook, and any cut for a file that is not named like a test. After the cut the tree is scanned: any surviving file that still
names a deleted suite fails the run.

--verify-suite runs each trimmed suite on a scratch copy of the tree before and after its cuts: it
must be green both times and the count of passed checks must drop by exactly the number of rows
cut; anything else fails the run and nothing is written. Each suite gets a fresh copy for each of
its two runs, so one that leaves files behind cannot colour the other run or another suite. A .sh suite runs with bash, a .py suite is
executed as a script (it must run its own tests, as unittest.main() does; a pytest-only file is not
supported), and a JS/TS suite runs with node --test. A skipped test is not a pass.
"""
import argparse
import ast
import atexit
import contextlib
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
JS_HELPER = os.path.join(HERE, "apply-test-cuts-js.mjs")

TRUST_FILES = ("scripts/ci/ci-trust-paths.txt", "scripts/ci/ci-trust-paths-core.txt")
NAMED_LISTS = (
    "scripts/ci/suite-tiers.tsv",
    "scripts/ci/suite-durations.tsv",
    "scripts/ci/suite-reasons.tsv",
    "scripts/ci/macos-poc-suites.txt",
    "scripts/ci/parallel-deny.txt",
    "scripts/ci/tree-invariant-suites.txt",
    "scripts/ci/interaction-x3-exclusions.txt",
    "scripts/ci/live-write-exempt.txt",
    "scripts/ci/pr-job-gates.txt",
    "scripts/ci/workflow-red-list.txt",
    "scripts/lint/shell-lint-baseline.tsv",
    "scripts/lint/no-tmp-literal-allow.tsv",
    "scripts/lint/ticket-ref-allow.tsv",
    "scripts/lint/swallowed-errors-baseline.txt",
    "scripts/lint/comment-baseline.tsv",
    "scripts/lint/flag-parity-baseline.tsv",
    ".github/workflows/docs-check.yml",
)
SKIP_DIRS = {".git", "node_modules"}
MAX_SCAN_BYTES = int(os.environ.get("CUT_TOOL_MAX_SCAN_BYTES", "64000000"))

SHELL_EXT = (".sh",)
PY_EXT = (".py",)
JS_EXT = (".js", ".mjs", ".cjs", ".jsx", ".ts", ".tsx", ".mts", ".cts")
TEST_NAME = re.compile(
    r"^(test[-_].+\.(sh|py|mjs|cjs|js|ts|mts|cts|tsx|jsx)|.+[-_.](test|spec)\.(sh|py|mjs|cjs|js|ts|mts|cts|tsx|jsx)|.+_test\.py)$"
)
LINE_NUMBER_TARGET = re.compile(r"^(?:L|line\s*)?\d+$|:\d+$", re.I)


class Refusal(Exception):
    pass


def check_inside(root, rel):
    """rel must be spelled canonically (the trust and tier checks read the spelling) and resolve inside root."""
    if os.path.isabs(rel) or rel != os.path.normpath(rel) or rel.startswith("../") or rel in ("", "."):
        raise Refusal(f"{rel}: not a clean repo-relative path (no './', '//', '..' or trailing '/')")
    base = os.path.realpath(root)
    real = os.path.realpath(os.path.join(root, rel))
    if real != base and not real.startswith(base + os.sep):
        raise Refusal(f"{rel}: resolves outside the checkout ({real})")
    if os.path.relpath(real, base) != rel:
        raise Refusal(f"{rel}: reaches its file through a symlink (the real path is {os.path.relpath(real, base)}); name the real path, which is what the trust checks read")


class Tree:
    def __init__(self, root):
        self.root = root
        self.overlay = {}
        self.base = {}
        self._tracked = None

    def abs(self, rel):
        return os.path.join(self.root, rel)

    def tracked(self):
        if self._tracked is None:
            out = None
            if os.path.exists(os.path.join(self.root, ".git")):
                r = subprocess.run(["git", "-C", self.root, "ls-files", "-z"], capture_output=True)
                if r.returncode == 0:
                    out = [p for p in r.stdout.decode("utf-8", "surrogateescape").split("\0") if p]
            if out is None:
                out = []
                for d, dirs, files in os.walk(self.root):
                    dirs[:] = [x for x in dirs if x not in SKIP_DIRS]
                    for f in files:
                        out.append(os.path.relpath(os.path.join(d, f), self.root))
            self._tracked = sorted(p for p in out if os.path.lexists(self.abs(p)))
        return self._tracked

    def inside(self, rel):
        check_inside(self.root, rel)

    def exists(self, rel):
        if rel in self.overlay:
            return self.overlay[rel] is not None
        return os.path.isfile(self.abs(rel)) and not os.path.islink(self.abs(rel))

    def read(self, rel):
        if rel in self.overlay:
            return self.overlay[rel]
        try:
            with open(self.abs(rel), "rb") as f:
                text = f.read().decode("utf-8", "surrogateescape")
        except OSError:
            self.base.setdefault(rel, None)
            return None
        self.base.setdefault(rel, text)
        return text

    def survivors(self):
        return [p for p in self.tracked() if self.overlay.get(p, "") is not None]


def sha(text):
    return hashlib.sha256(text.encode("utf-8", "surrogateescape")).hexdigest()


def is_trust_pattern_line(line):
    return bool(line.strip()) and not line.lstrip().startswith("#")


def trust_patterns(tree):
    pats = []
    for rel in TRUST_FILES:
        text = tree.read(rel)
        if text is None:
            raise Refusal(f"trust list {rel} is unreadable: refusing every whole-file cut")
        for line in text.split("\n"):
            if is_trust_pattern_line(line):
                try:
                    pats.append(re.compile(line.strip()))
                except re.error as e:
                    raise Refusal(f"trust list {rel} holds a pattern that does not compile ({e}): {line.strip()}")
    if not pats:
        raise Refusal("the trust lists hold no usable pattern: refusing every whole-file cut")
    return pats


def trust_owned(tree, suite, pats):
    """The suite's path matches a trust pattern, or it is the sibling of a trust-path file (same
    directory, the file's stem equals the suite's stem after dropping test- and trailing -words)."""
    if any(p.search(suite) for p in pats):
        return "its path matches a trust-path pattern"
    d = os.path.dirname(suite)
    stem = os.path.basename(suite)
    stem = re.sub(r"^test[-_]", "", stem)
    stem = re.sub(r"\.[^.]*$", "", stem)
    stem = re.sub(r"(?:[.-](?:test|spec)|_test)$", "", stem)
    sib = {}
    for p in tree.tracked():
        if os.path.dirname(p) == d and not TEST_NAME.match(os.path.basename(p)) and any(x.search(p) for x in pats):
            sib[re.sub(r"\.[^.]*$", "", os.path.basename(p))] = p
    while stem:
        if stem in sib:
            return f"it is the sibling of the trust-path file {sib[stem]}"
        if "-" not in stem:
            break
        stem = re.sub(r"-[^-]*$", "", stem)
    return None


def wired_hook_scripts(tree):
    names = set()
    for rel in ("scripts/hooks/wire-hook-bash.mjs", "scripts/hooks/wire-plugin-hook-bash.mjs"):
        text = tree.read(rel)
        if text is None:
            raise Refusal(f"{rel} is unreadable, so a hook suite cannot be told from a wired hook's pair: refusing")
        names.update(re.findall(r"'([A-Za-z0-9_.-]+\.sh)'", text))
    return names


HOOK_DIRS = ("scripts/hooks", "marketplace/plugins/himmel-ops/hooks")


def paired_hook(tree, suite):
    d, base = os.path.split(suite)
    if d not in HOOK_DIRS:
        return None
    m = re.match(r"^test-(.+)\.sh$", base) or re.match(r"^(.+)\.test\.mjs$", base)
    if not m:
        return None
    hook = m.group(1) + ".sh"
    return hook if hook in wired_hook_scripts(tree) else None


def parse_cut_list(text):
    cuts = []
    seen = set()
    for n, raw in enumerate(text.split("\n"), 1):
        line = raw.rstrip("\r")
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        f = line.split("\t")
        if len(f) < 2 or len(f) > 4 or not f[0].strip() or f[1] == "":
            raise Refusal(f"cut list line {n}: expected suite<TAB>target[<TAB>occurrence[<TAB>tag]]: {line!r}")
        suite, target = f[0].strip(), f[1]
        occ = None
        if len(f) >= 3 and f[2].strip():
            if not re.fullmatch(r"[1-9][0-9]*", f[2].strip()):
                raise Refusal(f"cut list line {n}: occurrence must be a positive integer: {f[2]!r}")
            occ = int(f[2])
        tag = f[3].strip() if len(f) == 4 and f[3].strip() else None
        if suite.startswith("/") or ".." in suite.split("/") or suite != os.path.normpath(suite) or LINE_NUMBER_TARGET.search(suite):
            raise Refusal(f"cut list line {n}: the suite must be a clean repo-relative path, never absolute, '..' or path:line: {suite!r}")
        if target != "WHOLE-FILE" and LINE_NUMBER_TARGET.match(target.strip()):
            raise Refusal(f"cut list line {n}: a line number is never a target (name the row by its label or the test by its title): {target!r}")
        key = (suite, target, occ or 1)
        if key in seen:
            raise Refusal(f"cut list line {n}: the same cut is listed twice: {suite} :: {target}")
        seen.add(key)
        cuts.append({"suite": suite, "target": target, "occ": occ, "tag": tag, "line": n})
    if not cuts:
        raise Refusal("the cut list holds no cut")
    by_suite = {}
    for c in cuts:
        by_suite.setdefault(c["suite"], []).append(c)
    for s, cs in by_suite.items():
        if any(c["target"] == "WHOLE-FILE" for c in cs) and len(cs) > 1:
            raise Refusal(f"{s}: a WHOLE-FILE cut is listed together with other cuts of the same suite")
    return by_suite


def kind_of(suite):
    if suite.endswith(SHELL_EXT):
        return "shell"
    if suite.endswith(PY_EXT):
        return "python"
    if suite.endswith(JS_EXT):
        return "js"
    return None


DEF_A = re.compile(r"^(\s*)([A-Za-z_][\w:.-]*)\s*\(\)\s*(.*)$")
DEF_B = re.compile(r"^(\s*)function\s+([A-Za-z_][\w:.-]*)\s*(?:\(\))?\s*(.*)$")
HEREDOC = re.compile(r"<<(-?)\s*(['\"]?)([A-Za-z_][\w]*)\2")
CALL = re.compile(r"^\s*([A-Za-z_][\w:.-]*)(?=\s)")
COUNTER_NAME = re.compile(
    r"(?i)^(?:(?:tests?|num|n|total)_?)?(?:pass(?:ed|es)?|fail(?:ed|s|ures?)?|ok|errs?|errors?|bad|good|ran|total|count|tests?|n)(?:_?(?:count|cnt|total|n))?$"
)
BAD = re.compile(r"\$\((?!\()|`|<\(|>\(|\"\$@\"|\$@|\$\{@|\$\*|\beval\b|\b(?:ba)?sh\s+-c\b|\bsource\b|^\s*\.\s|<<(?!<)|\bprintf\s+-v\b")
SUBSCRIPT_EFFECT = re.compile(r"\$\{!?[A-Za-z_]\w*\[[^\]]*(?:\+\+|--|[-+*/%]?=(?!=))[^\]]*\]")
ARRAY_ASSIGN = re.compile(r"\$\{[A-Za-z_]\w*(?:\[[^\]]*\])?:?=")
ASSIGN_TARGET = re.compile(r"([A-Za-z_]\w*)\s*(?:\+\+|--|[-+*/%]?=(?!=))")
PREPOST_TARGET = re.compile(r"(?:\+\+|--)\s*([A-Za-z_]\w*)")
REPORTS = re.compile(r"\b(?:pass|fail|ok|not_ok)\b|(?i:PASS|FAIL|not ok)")
SAFE_REDIR = re.compile(r"(?:\d*>&\d+|\d*>\s*/dev/null|&>\s*/dev/null|\d*>&-)")
ALLOWED_WORDS = {"echo", "printf", "return", ":", "true", "false", "[", "[[", "((", "local", "grep", "fi", "esac", "case", "in", "}", "{"}
LEAD = ("then", "else", "do", "if", "elif", "!", "{")


def shell_inside_flags(lines):
    """flags[i] is True when line i starts inside a heredoc, an open quote or a continuation."""
    flags = [False] * len(lines)
    heredoc = None
    quote = None
    cont = False
    for i, line in enumerate(lines):
        flags[i] = bool(heredoc or quote or cont)
        if heredoc:
            body = line.lstrip("\t") if heredoc[1] else line
            if body.rstrip("\r") == heredoc[0]:
                heredoc = None
            continue
        cont = False
        pending = None
        j, n = 0, len(line)
        while j < n:
            c = line[j]
            if quote == "'":
                if c == "'":
                    quote = None
            elif quote == '"':
                if c == "\\":
                    j += 1
                elif c == '"':
                    quote = None
            elif c == "\\":
                if j == n - 1:
                    cont = True
                j += 1
            elif c == "'":
                quote = "'"
            elif c == '"':
                quote = '"'
            elif c == "#" and (j == 0 or line[j - 1] in " \t;"):
                break
            elif line.startswith("<<", j) and not line.startswith("<<<", j):
                m = HEREDOC.match(line, j)
                if m:
                    pending = (m.group(3), bool(m.group(1)))
                    j = m.end() - 1
            j += 1
        if pending and not quote:
            heredoc = pending
    return flags


def scan_row_line(line):
    """Tokenize one shell line. Raises Refusal on anything that is not a bare call with plain arguments."""
    if re.search(r"\$\(\(|\$\{[A-Za-z_]\w*(?:\[[^\]]*\])?:?[=?]|\$\{[^}]*@P", line) or SUBSCRIPT_EFFECT.search(line):
        raise Refusal("the line holds an arithmetic or an assigning parameter expansion, or an array subscript with a side effect")
    toks = []
    cur = None
    i, n = 0, len(line)

    def push():
        nonlocal cur
        if cur is not None:
            toks.append(cur)
            cur = None

    while i < n:
        c = line[i]
        if c in " \t":
            push()
            i += 1
            continue
        if cur is None:
            if c == "#":
                break
            cur = {"raw": "", "inner": None, "pieces": 0}
        if c in ";&|<>()":
            raise Refusal(f"the line holds the shell operator {c!r}")
        if c == "`":
            raise Refusal("the line holds a command substitution")
        if c == "\\":
            if i == n - 1:
                raise Refusal("the line continues on the next")
            cur["raw"] += line[i:i + 2]
            cur["pieces"] += 1
            cur["inner"] = None
            i += 2
            continue
        if c in "'\"":
            q = c
            j = i + 1
            while j < n:
                if q == '"' and line[j] == "\\":
                    j += 2
                    continue
                if q == '"' and (line[j] == "`" or line.startswith("$(", j)):
                    raise Refusal("the line holds a command substitution")
                if line[j] == q:
                    break
                j += 1
            if j >= n:
                raise Refusal("the line holds an unclosed quote")
            inner = line[i + 1:j]
            fresh = cur["raw"] == ""
            cur["raw"] += line[i:j + 1]
            cur["pieces"] += 1
            cur["inner"] = inner if (fresh and cur["pieces"] == 1) else None
            i = j + 1
            continue
        cur["raw"] += c
        cur["pieces"] += 1
        cur["inner"] = None
        i += 1
    push()
    return toks


def find_defs(lines):
    defs = {}
    for i, line in enumerate(lines):
        m = DEF_A.match(line) or DEF_B.match(line)
        if m and (m.group(3).startswith("{") or m.group(3) == ""):
            defs.setdefault(m.group(2), []).append((i, len(m.group(1)), m.group(3)))
    return defs


def function_body(lines, d):
    """The body text of the function defined at d=(line, indent, rest), or None when it cannot be read."""
    i, indent, rest = d
    if rest == "":
        if i + 1 >= len(lines) or not lines[i + 1].strip().startswith("{"):
            return None
        i += 1
        rest = lines[i].strip()
    rest = rest[1:]
    stripped = rest.rstrip()
    if stripped.endswith("}"):
        return stripped[:-1]
    body = [rest]
    for j in range(i + 1, min(i + 200, len(lines))):
        ln = lines[j]
        if ln.strip() == "}" and len(ln) - len(ln.lstrip()) == indent:
            return "\n".join(body)
        body.append(ln)
    return None


def helper_ok(name, lines, defs, memo, stack=()):
    """(True, '') when the helper only compares and reports; else (False, why)."""
    if name in memo:
        return memo[name]
    if name in stack:
        return (False, f"{name} calls itself")
    if len(defs.get(name, [])) != 1:
        res = (False, f"{name} is not defined exactly once in the suite")
        memo[name] = res
        return res
    body = function_body(lines, defs[name][0])
    if body is None:
        res = (False, f"the body of {name} cannot be read")
    else:
        res = body_ok(name, body, lines, defs, memo, stack + (name,))
    memo[name] = res
    return res


def body_ok(name, body, lines, defs, memo, stack):
    if BAD.search(body):
        return (False, f"{name} runs a substitution, eval, source, $@ or a heredoc")
    if ARRAY_ASSIGN.search(body):
        return (False, f"{name} assigns a variable or an array element through a ${{X:=...}} expansion")
    if SUBSCRIPT_EFFECT.search(body):
        return (False, f"{name} changes a variable inside an array subscript")
    for arith in re.findall(r"\$\(\((.*?)\)\)", body, re.S):
        for tgt in ASSIGN_TARGET.findall(arith) + PREPOST_TARGET.findall(arith):
            if not COUNTER_NAME.match(tgt):
                return (False, f"{name} writes the variable {tgt} inside $(( )), which is not a pass/fail counter")
    if not REPORTS.search(body):
        return (False, f"{name} does not print a pass/fail result")
    prints = bool(re.search(r"\b(?:echo|printf)\b", body))
    calls_printer = False
    for raw in body.split("\n"):
        text = re.sub(r"(?:^|\s)#.*$", "", raw).strip()
        if not text:
            continue
        text = SAFE_REDIR.sub(" ", text)
        if ">" in text:
            return (False, f"{name} writes to a file or stream other than stderr")
        for frag in re.split(r";;|;|&&|\|\||\||&", text):
            frag = frag.strip()
            changed = True
            while changed and frag:
                changed = False
                for lead in LEAD:
                    if frag == lead:
                        frag = ""
                        changed = True
                    elif frag.startswith(lead + " "):
                        frag = frag[len(lead) + 1:].strip()
                        changed = True
            m = re.match(r"^[^\s()]*\)\s*(.*)$", frag)
            if m:
                frag = m.group(1).strip()
            if not frag or frag in ("}", "{", "fi", "esac", "done"):
                continue
            word = frag.split()[0]
            if word.startswith("((") or frag.startswith("(("):
                for tgt in ASSIGN_TARGET.findall(frag) + PREPOST_TARGET.findall(frag):
                    if not COUNTER_NAME.match(tgt):
                        return (False, f"{name} writes the variable {tgt}, which is not a pass/fail counter")
                continue
            m = re.match(r"^([A-Za-z_]\w*)(\+=|=)(.*)$", frag)
            if m:
                if not COUNTER_NAME.match(m.group(1)):
                    return (False, f"{name} writes the variable {m.group(1)}, which is not a pass/fail counter")
                continue
            if word in ALLOWED_WORDS:
                continue
            if word in defs:
                ok, why = helper_ok(word, lines, defs, memo, stack)
                if not ok:
                    return (False, f"{name} calls {word}: {why}")
                calls_printer = True
                continue
            return (False, f"{name} runs {word}, which is not a comparison")
    if not (prints or calls_printer):
        return (False, f"{name} prints nothing")
    return (True, "")


def shell_structural_refusal(lines, i):
    def neighbour(step):
        j = i + step
        while 0 <= j < len(lines):
            s = lines[j].strip()
            if s and not s.startswith("#"):
                return s
            j += step
        return ""

    prev, nxt = neighbour(-1), neighbour(1)
    opens = re.search(r"(?:\bthen|\bdo|\belse|\{|;;|\))$", prev) or prev.endswith("in")
    closes = re.match(r"^(?:fi|done|esac|\}|else|elif|;;)(?:\b|$)", nxt)
    if opens and closes:
        return "removing it would leave an empty block"
    return None


def shell_cut(suite, text, targets, report):
    lines = text.split("\n")
    if bash_syntax_error(text):
        raise Refusal(f"{suite}: the suite does not pass bash -n before the cut")
    flags = shell_inside_flags(lines)
    defs = find_defs(lines)
    memo = {}
    drop = {}
    for t in targets:
        label = t["target"]
        if len(label) < 4:
            raise Refusal(f"{suite} :: {label!r}: a label shorter than 4 characters is not a safe name")
        hits = [i for i, ln in enumerate(lines) if label in ln]
        if len(hits) != 1:
            raise Refusal(f"{suite} :: {label}: the label appears on {len(hits)} lines, not exactly one")
        i = hits[0]
        line = lines[i]
        if i in drop:
            raise Refusal(f"{suite} :: {label}: the line is already selected by the cut {drop[i][0]!r}")
        if flags[i]:
            raise Refusal(f"{suite} :: {label}: the line sits inside a heredoc, an open quote or a continuation")
        if line.rstrip().endswith("\\"):
            raise Refusal(f"{suite} :: {label}: the line continues on the next")
        try:
            toks = scan_row_line(line)
        except Refusal as e:
            raise Refusal(f"{suite} :: {label}: {e}")
        m = CALL.match(line)
        if not m or not toks:
            raise Refusal(f"{suite} :: {label}: the line is not a bare helper call")
        name = m.group(1)
        if name in ("if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done", "case", "esac", "echo", "printf",
                    "local", "export", "cd", "return", "exit", "source", "eval", "trap", "set", "read", "declare", "unset"):
            raise Refusal(f"{suite} :: {label}: {name} is a shell word, not a helper the suite defines")
        quoted = [t2 for t2 in toks[1:] if t2["inner"] is not None and t2["inner"] == label]
        if len(quoted) != 1:
            raise Refusal(f"{suite} :: {label}: the label is not exactly one quoted argument of the call")
        ok, why = helper_ok(name, lines, defs, memo)
        if not ok:
            raise Refusal(f"{suite} :: {label}: the helper does not only compare ({why})")
        if inside_loop(lines, i):
            raise Refusal(f"{suite} :: {label}: the row sits inside a loop, so one line can count more than once")
        if row_may_run_other_than_once(lines, defs, i):
            raise Refusal(f"{suite} :: {label}: the row sits inside a function called more than once")
        why = shell_structural_refusal(lines, i)
        if why:
            raise Refusal(f"{suite} :: {label}: {why}")
        drop[i] = (label, line, name)
    new = [ln for i, ln in enumerate(lines) if i not in drop]
    new_text = "\n".join(new)
    if bash_syntax_error(new_text):
        raise Refusal(f"{suite}: the suite does not pass bash -n after the cut")
    removed = [{"label": v[0], "line_no": i + 1, "text": v[1]} for i, v in sorted(drop.items())]
    helpers = sorted({v[2] for v in drop.values()})
    left = new_text
    for h in helpers:
        calls = len(re.findall(rf"(?m)^\s*{re.escape(h)}\s", left))
        if calls == 0:
            report["unused_helpers"].append(f"{suite}: the helper {h}() is no longer called")
    return new_text, removed


LOOP_OPEN = re.compile(r"(?:^|[;&|({]\s*|\b(?:then|do|else)\s+)(?:for|while|until|select)\b")
LOOP_CLOSE = re.compile(r"(?:^|[;&|)}]\s*)done\b")


def inside_loop(lines, idx):
    depth = 0
    for ln in lines[:idx]:
        code = re.sub(r"\"(?:[^\"\\]|\\.)*\"|'[^']*'", '""', ln)
        code = re.sub(r"(?:^|\s)#.*$", "", code).strip()
        depth += len(LOOP_OPEN.findall(code))
        depth = max(0, depth - len(LOOP_CLOSE.findall(code)))
    return depth > 0


def function_ranges(lines, defs):
    out = []
    for name, entries in defs.items():
        for (i, indent, _rest) in entries:
            for j in range(i + 1, len(lines)):
                if lines[j].strip() == "}" and len(lines[j]) - len(lines[j].lstrip()) == indent:
                    out.append((name, i, j))
                    break
    return out


def row_may_run_other_than_once(lines, defs, idx):
    ranges = function_ranges(lines, defs)
    for name, i, end in ranges:
        if i < idx < end:
            sites = [k for k, ln in enumerate(lines) if k != i and re.search(rf"(?<![\w-]){re.escape(name)}(?![\w-])", ln)]
            if len(sites) != 1:
                return True
            k = sites[0]
            code = re.sub(r"\"(?:[^\"\\]|\\.)*\"|'[^']*'", '""', lines[k])
            if inside_loop(lines, k) or LOOP_OPEN.search(code) or any(a < k < b for _n, a, b in ranges):
                return True
            return False
    return False


def bash_syntax_error(text):
    with tempfile.TemporaryDirectory(prefix="cut-tool-") as d:
        p = os.path.join(d, "s.sh")
        with open(p, "wb") as f:
            f.write(text.encode("utf-8", "surrogateescape"))
        r = subprocess.run(["bash", "-n", p], capture_output=True)
        return r.returncode != 0


def py_cut(suite, text, targets):
    try:
        tree = ast.parse(text)
    except SyntaxError as e:
        raise Refusal(f"{suite}: unparseable Python ({e.msg}, line {e.lineno})")
    found = []

    def visit(body, prefix, parent):
        for node in body:
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name.startswith("test"):
                found.append((".".join(prefix + [node.name]), node, parent))
            elif isinstance(node, ast.ClassDef):
                visit(node.body, prefix + [node.name], node)

    visit(tree.body, [], tree)
    lines = text.split("\n")
    drop = []
    groups = {}
    for t in targets:
        title = t["target"]
        hits = [h for h in found if h[0] == title]
        if not hits:
            raise Refusal(f"{suite} :: {title}: no test of that exact name")
        if t["occ"] is None and len(hits) > 1:
            raise Refusal(f"{suite} :: {title}: ambiguous, {len(hits)} tests share the name; give the occurrence")
        occ = t["occ"] or 1
        if occ > len(hits):
            raise Refusal(f"{suite} :: {title}: occurrence {occ} asked, only {len(hits)} exist")
        _, node, parent = hits[occ - 1]
        if any(d[2] is node for d in drop):
            raise Refusal(f"{suite} :: {title}: the same test is selected twice")
        for dec in node.decorator_list:
            if re.search(r"parametri[sz]e|subTest|\bddt\b|data_provider", ast.get_source_segment(text, dec) or ""):
                raise Refusal(f"{suite} :: {title}: a parametrized test counts as many passes, not one")
        start = min([node.lineno] + [d.lineno for d in node.decorator_list])
        drop.append((start, node.end_lineno, node, parent, title))
        groups.setdefault(title, [len(hits), set()])[1].add(id(node))
    for title, (total, picked) in groups.items():
        if len(picked) != total:
            raise Refusal(f"{suite} :: {title}: {total} definitions share the name and Python runs only the last, so cutting some of them can expose a shadowed one; cut every occurrence or none")
    for parent in {id(d[3]): d[3] for d in drop}.values():
        gone = {id(d[2]) for d in drop if d[3] is parent}
        body = [n for n in parent.body if id(n) not in gone and not (isinstance(n, ast.Expr) and isinstance(getattr(n, "value", None), ast.Constant))]
        if not isinstance(parent, ast.Module) and not body:
            raise Refusal(f"{suite}: the cut would leave the class {parent.name} empty")
    drop.sort(key=lambda d: d[0], reverse=True)
    removed = []
    for start, end, _node, _parent, title in drop:
        lo, hi = start - 1, end
        if lo > 0 and hi < len(lines) and lines[lo - 1].strip() == "" and lines[hi].strip() == "":
            hi += 1
        removed.append({"label": title, "line_no": start, "text": lines[start - 1]})
        del lines[lo:hi]
    new = "\n".join(lines)
    try:
        ast.parse(new)
    except SyntaxError as e:
        raise Refusal(f"{suite}: the file would not parse after the cut ({e.msg})")
    removed.sort(key=lambda r: r["line_no"])
    return new, removed


UNKNOWN_SUITE = "\u0000?"


def unknown_title_matches(test_title, target):
    rx = ".+".join(re.escape(piece) for piece in test_title.split(UNKNOWN_SUITE))
    return re.fullmatch(rx, target, re.S) is not None


def js_cut(suite, text, targets, root):
    if not os.path.exists(JS_HELPER):
        raise Refusal("apply-test-cuts-js.mjs is missing: JS/TS cuts cannot be parsed")
    with tempfile.TemporaryDirectory(prefix="cut-tool-") as d:
        p = os.path.join(d, os.path.basename(suite))
        with open(p, "wb") as f:
            f.write(text.encode("utf-8", "surrogateescape"))
        r = subprocess.run(["node", JS_HELPER, root, p], capture_output=True, text=True)
    if r.returncode != 0:
        raise Refusal(f"{suite}: the JS parser step failed: {r.stderr.strip() or r.returncode}")
    try:
        data = json.loads(r.stdout)
    except ValueError:
        raise Refusal(f"{suite}: the JS parser step printed no JSON")
    if "error" in data:
        raise Refusal(f"{suite}: {data['error']}")
    tests = data["tests"]
    u16 = text.encode("utf-16-le", "surrogatepass")
    picks = []
    for t in targets:
        title = t["target"]
        hits = [x for x in tests if x["title"] == title]
        dynamic = [x for x in tests if x["title"] is None]
        unknown = [x for x in tests if x["title"] and UNKNOWN_SUITE in x["title"] and unknown_title_matches(x["title"], title)]
        if unknown:
            raise Refusal(f"{suite} :: {title}: a test at line {unknown[0]['line']} sits under a suite whose title is not a plain string and could have this title")
        if not hits:
            raise Refusal(f"{suite} :: {title}: no test of that exact title" + (f" ({len(dynamic)} tests have a title that is not a plain string)" if dynamic else ""))
        if t["occ"] is None and len(hits) > 1:
            raise Refusal(f"{suite} :: {title}: ambiguous, {len(hits)} tests share the title; give the occurrence")
        occ = t["occ"] or 1
        if occ > len(hits):
            raise Refusal(f"{suite} :: {title}: occurrence {occ} asked, only {len(hits)} exist")
        x = hits[occ - 1]
        if any(pk[0] == x["start"] for pk in picks):
            raise Refusal(f"{suite} :: {title}: the same test is selected twice")
        if not x["removable"]:
            raise Refusal(f"{suite} :: {title}: cannot be removed safely ({x['why']})")
        picks.append((x["start"], x["end"], title, x["line"]))
    picks.sort(reverse=True)
    removed = []
    for start, end, title, line in picks:
        before = u16[:start * 2].decode("utf-16-le", "surrogatepass")
        after = u16[end * 2:].decode("utf-16-le", "surrogatepass")
        ls = before.rfind("\n") + 1
        le = after.find("\n")
        le = len(after) if le < 0 else le
        if before[ls:].strip() == "" and after[:le].strip() == "":
            before = before[:ls]
            after = after[le + 1:] if le < len(after) else ""
        prev, nxt = before.rstrip(), after.lstrip()
        if prev and nxt and prev[-1] not in ";{" and nxt[0] in "([`+-*/":
            raise Refusal(f"{suite} :: {title}: removing it would join the statement before it to the one after it (no semicolon, and the next line starts with {nxt[0]!r})")
        removed.append({"label": title, "line_no": line, "text": text.split("\n")[line - 1]})
        u16 = (before + after).encode("utf-16-le", "surrogatepass")
    removed.sort(key=lambda r: r["line_no"])
    return u16.decode("utf-16-le", "surrogatepass"), removed


def prune_list(rel, text, suites):
    """Remove the lines of a list that name a deleted suite by its full path. Returns (new_text, removed_lines)."""
    keep, gone = [], []
    for line in text.split("\n"):
        body = line.split("#", 1)[0] if not rel.endswith(".yml") else line
        hit = False
        if body.strip():
            for s in suites:
                if rel.endswith(".yml"):
                    if re.match(r"^\s*-\s*\{", line) and re.search(rf"\bpath:\s*{re.escape(s)}\s*[,}}]", line):
                        hit = True
                elif rel.endswith(".tsv"):
                    if body.split("\t")[0].strip() == s:
                        hit = True
                elif re.search(rf"(?:^|[\t ,]){re.escape(s)}(?:$|[\t ,])", body):
                    hit = True
        (gone if hit else keep).append(line)
    return "\n".join(keep), gone


def lower_counts(rel, text, suite, tag, n):
    out, hit = [], False
    for line in text.split("\n"):
        f = line.split("\t")
        if len(f) >= 3 and f[0] == suite and f[1] == tag and re.fullmatch(r"[0-9]+", f[2]):
            hit = True
            left = int(f[2]) - n
            if left < 0:
                raise Refusal(f"{rel}: {suite} {tag} holds {f[2]}, fewer than the {n} cut rows that held one")
            if left == 0:
                continue
            f[2] = str(left)
            line = "\t".join(f)
        out.append(line)
    if not hit:
        raise Refusal(f"{rel}: no row for {suite} {tag}, but a cut row names that shortcut")
    return "\n".join(out)


def local_hit(line, bare, alive):
    """A bare-name match counts unless the literal path in front of it names another surviving file."""
    for m in bare.finditer(line):
        j = m.start()
        while j > 0 and re.match(r"[\w./$-]", line[j - 1]):
            j -= 1
        prefix = line[j:m.start()]
        if prefix and "$" not in prefix and not prefix.startswith(".") and prefix + m.group(0) in alive:
            continue
        return True
    return False


def scan_references(tree, deleted):
    """{deleted suite: [path:line: text, ...]} for every surviving file that still names a deleted suite."""
    if not deleted:
        return {}
    survivors = tree.survivors()
    alive_names = {}
    for p in survivors:
        alive_names.setdefault(os.path.basename(p), []).append(p)
    pats = {}
    for s in deleted:
        base = os.path.basename(s)
        bare = re.compile(rf"(?<![\w.-]){re.escape(base)}(?![\w-])")
        if alive_names.get(base):
            parent = os.path.basename(os.path.dirname(s))
            pat = rf"(?<!\w){re.escape(s)}(?![\w-])" + (rf"|(?<![\w.-]){re.escape(parent)}/{re.escape(base)}(?![\w-])" if parent else "")
            pats[s] = (re.compile(pat), bare)
        else:
            pats[s] = (bare, None)
    alive_set = set(survivors)
    refs = {s: [] for s in deleted}
    unscanned = []
    for p in survivors:
        if os.path.islink(tree.abs(p)):
            continue
        if p not in tree.overlay and os.path.getsize(tree.abs(p)) > MAX_SCAN_BYTES:
            unscanned.append(f"{p} (larger than {MAX_SCAN_BYTES} bytes)")
            continue
        text = tree.read(p)
        if text is None:
            unscanned.append(f"{p} (unreadable)")
            continue
        if "\0" in text:
            continue
        for s, (rx, local) in pats.items():
            near = local is not None
            for n, line in enumerate(text.split("\n"), 1):
                if rx.search(line) or (near and local_hit(line, local, alive_set)):
                    refs[s].append(f"{p}:{n}: {line.strip()[:160]}")
    if unscanned:
        raise Refusal("the reference scan could not read " + ", ".join(unscanned[:5]) + (f" and {len(unscanned) - 5} more" if len(unscanned) > 5 else "") + ": refusing, since a dangling reference could hide there")
    return {s: v for s, v in refs.items() if v}


def helper_candidates(tree, deleted, old_texts):
    """Files a deleted suite named that now look unused. Listed only; never deleted."""
    helperish = re.compile(r"(fixtures?/|[-_.](fixture|helper|lib|shim|mock|stub|common|data)[-_.]|testlib|/lib/|/shims?/)", re.I)
    survivors = tree.survivors()
    texts = None
    cands = {}
    for s in deleted:
        text = old_texts.get(s) or ""
        toks = set(re.findall(r"[A-Za-z0-9_./$-]+\.(?:sh|bash|mjs|cjs|js|ts|py|json|tsv|txt|yml|yaml)\b", text))
        toks |= set(re.findall(r"[A-Za-z0-9_.$/-]*fixtures?/[A-Za-z0-9_./-]+", text))
        for t in toks:
            tail = re.sub(r"^[\$A-Za-z_{}()\"]*/?", "", t) if t.startswith("$") else t.lstrip("./")
            for p in survivors:
                if p in cands or p == s:
                    continue
                if (p == tail or p.endswith("/" + tail)) and helperish.search(p) and not TEST_NAME.match(os.path.basename(p)):
                    cands[p] = s
    out = []
    for p, s in sorted(cands.items()):
        base = os.path.basename(p)
        rx = re.compile(rf"(?<![\w.-]){re.escape(base)}(?![\w-])")
        if texts is None:
            texts = {}
            for q in survivors:
                if os.path.islink(tree.abs(q)):
                    continue
                if q not in tree.overlay and os.path.getsize(tree.abs(q)) > MAX_SCAN_BYTES:
                    continue
                tx = tree.read(q)
                if tx and "\0" not in tx:
                    texts[q] = tx
        users = [q for q, tx in texts.items() if q != p and rx.search(tx)]
        if not users:
            out.append(f"{p} (named by the deleted {s}; no surviving file names it)")
    return out


def build_plan(root, by_suite, extra_lists, count_lists):
    tree = Tree(root)
    for rel in list(extra_lists) + list(count_lists):
        tree.inside(rel)
    report = {"delete": [], "rows": [], "tables": [], "references": {}, "unused_helpers": [], "notes": [], "changes": {}, "row_cuts": {}}
    old_texts = {}
    deleted = []
    errors = []
    pats = None
    for suite in sorted(by_suite):
        cuts = by_suite[suite]
        try:
            tree.inside(suite)
            if not tree.exists(suite):
                raise Refusal(f"{suite}: no such file in the tree")
            if os.path.islink(tree.abs(suite)):
                raise Refusal(f"{suite}: is a symlink")
            if not TEST_NAME.match(os.path.basename(suite)):
                raise Refusal(f"{suite}: not named like a test, so it may be a shared helper or test data; this tool never deletes or trims those")
            if pats is None:
                pats = trust_patterns(tree)
            owner = trust_owned(tree, suite, pats)
            whole = cuts[0]["target"] == "WHOLE-FILE"
            if owner:
                raise Refusal(f"{suite}: a trust-path suite is never {'deleted' if whole else 'trimmed'} by this tool ({owner})")
            tiers = tree.read("scripts/ci/suite-tiers.tsv")
            if tiers is None:
                raise Refusal("scripts/ci/suite-tiers.tsv is unreadable, so a trust-path mark cannot be ruled out: refusing every cut")
            for row in tiers.split("\n"):
                f = row.split("\t")
                if len(f) >= 3 and f[0] == suite and f[2].strip() == "trust-path":
                    raise Refusal(f"{suite}: the tier table marks it trust-path, so this tool never {'deletes' if whole else 'trims'} it")
            text = tree.read(suite)
            if text is None:
                raise Refusal(f"{suite}: unreadable (a directory, or no permission to read it)")
            if whole:
                hook = paired_hook(tree, suite)
                if hook:
                    raise Refusal(f"{suite}: the paired suite of the wired hook {hook} is never deleted by this tool")
                old_texts[suite] = text
                tree.overlay[suite] = None
                deleted.append(suite)
                report["delete"].append(suite)
                continue
            kind = kind_of(suite)
            if kind is None:
                raise Refusal(f"{suite}: row and test cuts need a .sh, .py or JS/TS suite")
            if "\0" in text:
                raise Refusal(f"{suite}: not a text file")
            if kind == "shell":
                new, removed = shell_cut(suite, text, cuts, report)
            elif kind == "python":
                new, removed = py_cut(suite, text, cuts)
            else:
                new, removed = js_cut(suite, text, cuts, root)
            for r in removed:
                report["rows"].append({"suite": suite, **r})
            report["row_cuts"][suite] = len(removed)
            tree.overlay[suite] = new
        except Refusal as e:
            errors.append(str(e))
    if errors:
        report["errors"] = errors
        return tree, report, deleted

    if deleted:
        for rel in list(NAMED_LISTS) + extra_lists + list(count_lists):
            text = tree.read(rel)
            if text is None:
                continue
            new, gone = prune_list(rel, text, deleted)
            if gone:
                tree.overlay[rel] = new
                for g in gone:
                    report["tables"].append(f"{rel}: remove {g.strip()[:140]}")
    for rel in tree.overlay:
        try:
            tree.inside(rel)
        except Refusal as e:
            errors.append(str(e))
    for suite, cuts in by_suite.items():
        for tag in sorted({c["tag"] for c in cuts if c["tag"]}):
            n = sum(1 for c in cuts if c["tag"] == tag)
            if not count_lists:
                errors.append(f"{suite}: a cut names the shortcut tag {tag!r} but no --count-list was given")
                continue
            for rel in count_lists:
                text = tree.read(rel)
                if text is None:
                    errors.append(f"{rel}: unreadable count list")
                    continue
                try:
                    tree.overlay[rel] = lower_counts(rel, text, suite, tag, n)
                    report["tables"].append(f"{rel}: lower {suite} {tag} by {n}")
                except Refusal as e:
                    errors.append(str(e))
    try:
        refs = scan_references(tree, deleted)
    except Refusal as e:
        errors.append(str(e))
        refs = {}
    if refs:
        report["references"] = refs
        for s, v in refs.items():
            errors.append(f"{s}: {len(v)} surviving place(s) still name the deleted suite")
    report["unused_helpers"] += helper_candidates(tree, deleted, old_texts) if deleted else []
    if errors:
        report["errors"] = errors
    for rel, new in tree.overlay.items():
        report["changes"][rel] = {"action": "delete", "sha256": None} if new is None else {"action": "modify", "sha256": sha(new)}
    return tree, report, deleted


def print_report(report, apply, out):
    w = lambda s="": print(s, file=out)
    w("apply-test-cuts: " + ("APPLY" if apply else "DRY RUN (nothing is written)"))
    for s in report["delete"]:
        w(f"DELETE FILE   {s}")
    for r in report["rows"]:
        w(f"REMOVE        {r['suite']} :: {r['label']}   (line {r['line_no']})")
    for t in report["tables"]:
        w(f"TABLE EDIT    {t}")
    for n in report["notes"]:
        w(f"NOTE          {n}")
    w("REFERENCES still naming a deleted suite: " + ("none" if not report["references"] else ""))
    for s, v in report["references"].items():
        for line in v:
            w(f"  {s}  <-  {line}")
    w("UNUSED HELPER CANDIDATES (never deleted here; clean up in a separate PR with its own proof): " + ("none" if not report["unused_helpers"] else ""))
    for u in report["unused_helpers"]:
        w(f"  {u}")
    for e in report.get("errors", []):
        w(f"REFUSED       {e}")


SUMMARY = (
    re.compile(r"(\d+)\s+passed\b", re.I),
    re.compile(r"^(?:\S+\s+)?pass\s+(\d+)\s*$", re.I | re.M),
)
UNITTEST_RAN = re.compile(r"^Ran\s+(\d+)\s+tests?\b", re.M)
UNITTEST_RESULT = re.compile(r"^(?:OK|FAILED)\s*(?:\(([^)]*)\))?\s*$", re.M)
UNITTEST_NOT_PASSED = re.compile(r"\b(?:skipped|expected failures)=(\d+)")
TAP_SKIP = re.compile(r"#\s*(?:SKIP|TODO)\b", re.I)
PASS_LINE = re.compile(r"^\s*(?:ok\b|PASS\b|✓|\[PASS\])", re.M)


def count_passes(output, rx=None):
    if rx:
        c = re.compile(rx, re.M)
        m = c.findall(output)
        if not m:
            return None
        if c.groups:
            last = m[-1]
            return int(last if isinstance(last, str) else last[0])
        return len(m)
    for s in SUMMARY:
        m = s.findall(output)
        if m:
            return int(m[-1])
    ran = UNITTEST_RAN.findall(output)
    if ran:
        result = UNITTEST_RESULT.findall(output)
        return int(ran[-1]) - (sum(int(x) for x in UNITTEST_NOT_PASSED.findall(result[-1])) if result else 0)
    n = sum(1 for m in PASS_LINE.finditer(output) if not TAP_SKIP.search(output[m.start():output.find("\n", m.end()) if output.find("\n", m.end()) >= 0 else len(output)]))
    return n if n else None


def run_suite(scratch, suite, timeout, rx):
    if suite.endswith(".sh"):
        cmd = ["bash", suite]
    elif suite.endswith(".py"):
        cmd = [sys.executable, suite]
    else:
        cmd = ["node", "--test", suite]
    try:
        r = subprocess.run(cmd, cwd=scratch, capture_output=True, text=True, timeout=timeout, errors="replace", env=scrubbed_env())
    except subprocess.TimeoutExpired:
        return None, None, "timed out"
    out = r.stdout + "\n" + r.stderr
    return r.returncode, count_passes(out, rx), out[-400:]


def scrubbed_env():
    """The environment with every GIT_* variable removed, so a caller's GIT_DIR, GIT_WORK_TREE or GIT_INDEX_FILE cannot point scratch git work at the live checkout.
    TMPDIR is the verify run dir when there is one: a suite's own temp dir must sit where test-run-guard accepts a test's scratch, whatever TMPDIR the caller had."""
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    root = verify_tmp_root()
    if root:
        env["TMPDIR"] = root
    return env


_VERIFY_TMP = []


def verify_tmp_root():
    """The one disk-backed run dir under himmel_tmp that holds every scratch copy and suite temp dir of this run, or None when scripts/lib/himmel-tmp.sh cannot make one.
    scripts/lib/test-run-guard refuses a test whose scratch is outside <home>/himmel_tmp/run.* (an unset TMPDIR is a RAM-backed dir), so a suite that writes through it
    fails in the copy while it is green in a run dir. Made once, removed at exit; None leaves the caller's TMPDIR as it was."""
    if not _VERIFY_TMP:
        lib = os.path.join(HERE, os.pardir, "lib", "himmel-tmp.sh")
        d = None
        if os.path.isfile(lib):
            r = subprocess.run(["bash", "-c", '. "$1" && himmel_tmp_mkdir run', "_", lib], capture_output=True, text=True)
            d = r.stdout.strip() if r.returncode == 0 and r.stdout.strip() else None
        _VERIFY_TMP.append(d)
        if d:
            atexit.register(shutil.rmtree, d, ignore_errors=True)
    return _VERIFY_TMP[0]


def scratch_link_target_or_none(tree, src, d):
    target = os.readlink(src)
    real = os.path.realpath(os.path.join(os.path.dirname(src), target))
    rel = os.path.relpath(real, tree.root)
    if rel == ".." or rel.startswith(".." + os.sep):
        return None
    return os.path.join(d, rel) if os.path.isabs(target) else target


def scratch_copy(tree):
    d = tempfile.mkdtemp(prefix="cut-tool-scratch-", dir=verify_tmp_root())
    for rel in tree.tracked():
        src = tree.abs(rel)
        dst = os.path.join(d, rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        if os.path.islink(src):
            target = scratch_link_target_or_none(tree, src, d)
            if target is not None:
                os.symlink(target, dst)
        else:
            shutil.copy2(src, dst)
    if os.path.exists(os.path.join(tree.root, ".git")):
        env = {**scrubbed_env(), "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@e", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@e"}
        for args in (["init", "-q"], ["add", "-A"], ["commit", "-q", "--no-verify", "-m", "scratch"]):
            r = subprocess.run(["git", "-C", d, "-c", "commit.gpgsign=false", *args], capture_output=True, env=env)
            if r.returncode != 0:
                shutil.rmtree(d, ignore_errors=True)
                raise Refusal(f"the scratch copy could not be made a git repo (git {args[0]}: {r.stderr.decode(errors='replace').strip()[-160:]})")
    return d


def write_overlay(scratch, overlay):
    for rel in overlay:
        check_inside(scratch, rel)
    for rel, new in overlay.items():
        p = os.path.join(scratch, rel)
        if new is None:
            if os.path.lexists(p):
                os.remove(p)
        else:
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "wb") as f:
                f.write(new.encode("utf-8", "surrogateescape"))


def run_in_fresh_copy(tree, suite, timeout, rx, overlay):
    scratch = scratch_copy(tree)
    try:
        write_overlay(scratch, overlay)
        return run_suite(scratch, suite, timeout, rx)
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


def verify_suites(tree, report, timeout, rx):
    problems = []
    for s in sorted(report["row_cuts"]):
        try:
            (rb, cb, tb) = run_in_fresh_copy(tree, s, timeout, rx, {})
            (ra, ca, ta) = run_in_fresh_copy(tree, s, timeout, rx, tree.overlay)
        except Refusal as e:
            problems.append(str(e))
            continue
        if rb != 0:
            problems.append(f"{s}: not green before the cut (exit {rb}): {tb.strip()[-160:]}")
        elif ra != 0:
            problems.append(f"{s}: not green after the cut (exit {ra}): {ta.strip()[-160:]}")
        elif cb is None or ca is None:
            problems.append(f"{s}: cannot read a pass count (use --pass-regex)")
        elif cb - ca != report["row_cuts"][s]:
            problems.append(f"{s}: the pass count fell by {cb - ca}, not by the {report['row_cuts'][s]} row(s) cut ({cb} -> {ca}): a row leaned on a cut one, or one line counts more than once; the cut to this suite is refused")
        else:
            report["notes"].append(f"{s}: verified green before and after, pass count {cb} -> {ca}")
    return problems


def apply_plan(tree):
    for rel in tree.overlay:
        tree.inside(rel)
    originals = {}
    for rel in sorted(tree.overlay):
        p = tree.abs(rel)
        try:
            with open(p, "rb") as f:
                originals[rel] = f.read()
        except OSError as e:
            raise Refusal(f"{rel}: cannot be read to apply the plan ({e}); nothing was written")
        if rel in tree.base and tree.base[rel] != originals[rel].decode("utf-8", "surrogateescape"):
            raise Refusal(f"{rel}: changed on disk after the plan read it; nothing was written (run the tool again)")
        if not os.access(p if tree.overlay[rel] is not None else os.path.dirname(p), os.W_OK):
            raise Refusal(f"{rel}: not writable; nothing was written")
    done = []
    failed = ""
    try:
        for rel, new in sorted(tree.overlay.items()):
            failed = rel
            p = tree.abs(rel)
            if new is None:
                os.remove(p)
            else:
                with open(p, "wb") as f:
                    f.write(new.encode("utf-8", "surrogateescape"))
            done.append(rel)
    except OSError as e:
        for rel in done:
            with open(tree.abs(rel), "wb") as f:
                f.write(originals[rel])
        raise Refusal(f"{failed}: could not be written ({e}); the files already written were put back")


def drop_staged(path):
    if path:
        with contextlib.suppress(OSError):
            os.remove(path)


def load_named_files():
    import importlib.util
    path = os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", "measurements", "standing-table.py")
    spec = importlib.util.spec_from_file_location("standing_table", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.named_files


def regret_manifest(root, suites, batch, cut_commit, cut_date):
    named_files = load_named_files()
    tree = Tree(root)
    tracked = tree.tracked()
    lines = []
    for suite in sorted(suites):
        files = named_files(tree.read(suite) or "", tracked)
        lines.append("\t".join([batch, suite, cut_commit, cut_date] + ([",".join(files)] if files else [])) + "\n")
    return "".join(lines)


def main(argv):
    ap = argparse.ArgumentParser(description="Apply a list of test cuts (see the module docstring).", add_help=True)
    ap.add_argument("--cut-list", required=True)
    ap.add_argument("--root", default=None)
    ap.add_argument("--apply", action="store_true", help="write the changes; without it the run is a dry run")
    ap.add_argument("--dry-run", action="store_true", help="the default; accepted for clarity")
    ap.add_argument("--verify-suite", action="store_true")
    ap.add_argument("--suite-timeout", type=int, default=900)
    ap.add_argument("--pass-regex", default=None, help="regex over a suite's output: one group = the count, none = count the matching lines")
    ap.add_argument("--plan-json", default=None)
    ap.add_argument("--list", action="append", default=[], help="another suite list to prune (one entry per line)")
    ap.add_argument("--count-list", action="append", default=[], help="a path<TAB>tag<TAB>count list whose counts a cut row's shortcut tag lowers")
    ap.add_argument("--regret-manifest", default=None, help="write the cuts file `standing-table.py regret --cuts` reads")
    ap.add_argument("--batch", default=None)
    ap.add_argument("--cut-commit", default=None)
    ap.add_argument("--cut-date", default=None)
    a = ap.parse_args(argv)
    if not a.regret_manifest and (a.batch or a.cut_commit or a.cut_date):
        print("apply-test-cuts: --batch, --cut-commit and --cut-date need --regret-manifest", file=sys.stderr)
        return 2
    if a.regret_manifest:
        a.cut_commit = a.cut_commit or "PENDING"
        a.cut_date = a.cut_date or "PENDING"
        bad = (None if a.batch and re.fullmatch(r"[A-Za-z0-9._-]+", a.batch) else "--batch ID (letters, digits, . _ -) is required with --regret-manifest",
               None if re.fullmatch(r"PENDING|[0-9a-f]{7,40}", a.cut_commit) else "--cut-commit must be a hex sha or PENDING",
               None if re.fullmatch(r"PENDING|[0-9]{4}-[0-9]{2}-[0-9]{2}", a.cut_date) else "--cut-date must be YYYY-MM-DD or PENDING")
        bad = next((b for b in bad if b), None)
        if bad:
            print("apply-test-cuts: " + bad, file=sys.stderr)
            return 2
    if a.apply and a.dry_run:
        print("apply-test-cuts: --apply and --dry-run are exclusive", file=sys.stderr)
        return 2
    root = a.root
    if root is None:
        r = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True)
        root = r.stdout.strip() if r.returncode == 0 else os.getcwd()
    root = os.path.realpath(root)
    try:
        with open(a.cut_list, "rb") as f:
            by_suite = parse_cut_list(f.read().decode("utf-8"))
    except OSError as e:
        print(f"apply-test-cuts: cannot read the cut list: {e}", file=sys.stderr)
        return 2
    except Refusal as e:
        print(f"REFUSED       {e}")
        return 1
    if a.plan_json and a.regret_manifest and os.path.realpath(a.plan_json) == os.path.realpath(a.regret_manifest):
        print("apply-test-cuts: --plan-json and --regret-manifest name the same file", file=sys.stderr)
        return 2
    if a.plan_json or a.regret_manifest:
        inputs = {os.path.realpath(Tree(root).abs(p)) for p in Tree(root).tracked()} | {os.path.realpath(a.cut_list)}
        for flag, out in (("--plan-json", a.plan_json), ("--regret-manifest", a.regret_manifest)):
            if out and os.path.realpath(out) in inputs:
                print(f"REFUSED       {flag} {out} is a checkout input or the cut list; the plan is never written over it")
                print("apply-test-cuts: refused; nothing was written")
                return 1
    try:
        tree, report, _deleted = build_plan(root, by_suite, a.list, a.count_list)
    except Refusal as e:
        print(f"REFUSED       {e}")
        print("apply-test-cuts: refused; nothing was written")
        return 1
    if not report.get("errors") and a.verify_suite:
        problems = verify_suites(tree, report, a.suite_timeout, a.pass_regex)
        if problems:
            report["errors"] = problems
    print_report(report, a.apply and not report.get("errors"), sys.stdout)
    if a.plan_json:
        with open(a.plan_json, "w") as f:
            json.dump({"changes": report["changes"], "errors": report.get("errors", [])}, f, indent=1, sort_keys=True)
    if report.get("errors"):
        print("apply-test-cuts: refused; nothing was written", file=sys.stdout)
        return 1
    staged = None
    if a.regret_manifest:
        dest = os.path.realpath(a.regret_manifest)
        try:
            if os.path.isdir(dest) or (os.path.exists(dest) and not os.access(dest, os.W_OK)):
                raise OSError("the destination is a directory or not writable")
            text = regret_manifest(root, by_suite, a.batch, a.cut_commit, a.cut_date)
            fd, staged = tempfile.mkstemp(dir=os.path.dirname(dest), prefix=os.path.basename(dest) + ".", suffix=".tmp")
            try:
                umask = os.umask(0)
                os.umask(umask)
                os.fchmod(fd, 0o666 & ~umask)
                with os.fdopen(fd, "w") as f:
                    f.write(text)
            except OSError:
                drop_staged(staged)
                raise
        except (OSError, ImportError, AttributeError) as e:
            print(f"apply-test-cuts: cannot stage the regret manifest {a.regret_manifest}: {e}; nothing was applied", file=sys.stderr)
            return 2
    if a.apply:
        try:
            apply_plan(tree)
        except Refusal as e:
            drop_staged(staged)
            print(f"REFUSED       {e}")
            print("apply-test-cuts: refused; nothing was written")
            return 1
        print("apply-test-cuts: applied")
    if staged:
        try:
            os.replace(staged, dest)
        except OSError as e:
            print(f"apply-test-cuts: cannot publish the regret manifest: {e}", file=sys.stderr)
            return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except BrokenPipeError:
        sys.exit(1)
