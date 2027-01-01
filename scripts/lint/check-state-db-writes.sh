#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.

set -uo pipefail
export LC_ALL=C

usage() { echo "usage: check-state-db-writes.sh [--root <dir>] [--names] [<file>...]" >&2; exit 2; }

root="" names=0 files=()
while [ $# -gt 0 ]; do
    case "$1" in
        --root)  [ $# -ge 2 ] && [ -z "$root" ] || usage; root="$2"; shift 2 ;;
        --names) names=1; shift ;;
        -*)      usage ;;
        *)       files+=("$1"); shift ;;
    esac
done

if [ -z "$root" ]; then
    root="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/../.." && pwd)" || usage
fi
root="$(cd "$root" 2>/dev/null && pwd)" || { echo "check-state-db-writes: no such root" >&2; exit 2; }

NAME_RE='himmel-state\.db|HIMMEL_STATE_DB_DIR'
TELEMETRY_RE='himmel-telemetry\.db|HIMMEL_TELEMETRY_DB_DIR'
TELEMETRY_API_RE='openTelemetryWriter|backupTelemetryHistory'
GATE_RE="$TELEMETRY_RE|scripts/telemetry/|[.][.]/telemetry/"

scope() {
    local f="${1#./}" rel
    case "$f" in /*) ;; *) [ -e "$f" ] || f="$root/$f" ;; esac
    rel="${f#"$root"/}"
    case "$rel" in
        scripts/lint/check-state-db-writes.sh|scripts/lint/test-check-state-db-writes.sh) return ;;
        scripts/*|marketplace/*) ;;
        *) return ;;
    esac
    case "$rel" in
        *.sh|*.bash|*.mjs|*.js|*.cjs|*.ts|*.tsx|*.mts|*.py) ;;
        *) return ;;
    esac
    [ -f "$root/$rel" ] && printf '%s\n' "$rel"
}

list() {
    if [ "${#files[@]}" -gt 0 ]; then
        local f
        for f in "${files[@]}"; do scope "$f"; done
    else
        local d
        for d in scripts marketplace; do
            [ -d "$root/$d" ] || continue
            find "$root/$d" -type f \( -name '*.sh' -o -name '*.bash' -o -name '*.mjs' -o -name '*.js' \
                -o -name '*.cjs' -o -name '*.ts' -o -name '*.tsx' -o -name '*.mts' -o -name '*.py' \) -not -path '*/node_modules/*' -print |
                while IFS= read -r p; do scope "$p"; done
        done
    fi
}

targets="$(list | sort -u)" || exit 2
rc=0

if [ "$names" -eq 1 ]; then
    name_targets=()
    unreadable=""
    while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        case "$rel" in scripts/state/*|scripts/*/test-*|scripts/test-*|scripts/evidence/drivers/*) continue ;; esac
        [ -r "$root/$rel" ] || { unreadable="$rel"; break; }
        name_targets+=("$rel")
    done <<EOF
$targets
EOF
    if [ "${#name_targets[@]}" -gt 0 ]; then
        (cd "$root" && printf '%s\0' "${name_targets[@]}" |
            xargs -0 sh -c "grep -lE -e \"\$0\" -- \"\$@\"; [ \$? -le 1 ]" "$NAME_RE") ||
            { echo "check-state-db-writes: cannot search the targets" >&2; exit 2; }
    fi
    [ -z "$unreadable" ] || { echo "check-state-db-writes: cannot read $unreadable" >&2; exit 2; }
    exit 0
fi

db_opens() {
    python3 - "$root/$1" "$1" "$2" "$3" <<'PYTHON'
import re
import sys

file, rel, label, pattern = sys.argv[1:]
source = open(file, encoding="utf-8").read()
name = re.compile(pattern)
# Direct bindings and alias chains cover the usual split path / open pattern.
bindings = set()
assignments = re.findall(r"(?m)(?:^|[;\n])\s*(?:export\s+)?(?:const\s+|let\s+|var\s+)?(\w+)\s*(?::[^=\n]+)?=([^;\n]*(?:\n[ \t]+[^;\n]*)*)", source)
def mentions(value):
    return name.search(value) or any(re.search(r"(?<![\w])" + re.escape(b) + r"(?![\w]|\s*[.\[])", value) for b in bindings)

for _ in range(len(assignments)):
    added = {key for key, value in assignments if mentions(value)} - bindings
    if not added:
        break
    bindings.update(added)

forms = {"DatabaseSync": "DatabaseSync", "Database": "Database", "Database.open": "Database", "sqlite3.connect": "sqlite3.connect"}
for original, alias in re.findall(r"\b(DatabaseSync|Database)\s*(?:as|:)\s*(\w+)", source):
    forms[alias] = original
    if original == "Database":
        forms[alias + ".open"] = original
for alias in re.findall(r"(?m)^\s*import\s+sqlite3\s+as\s+(\w+)", source):
    forms[alias + ".connect"] = "sqlite3.connect"

def expression(start):
    # Parentheses inside string literals do not terminate the call.
    depth = 1
    quote = None
    escape = False
    for end in range(start, len(source)):
        c = source[end]
        if quote:
            if escape:
                escape = False
            elif c == "\\":
                escape = True
            elif c == quote:
                quote = None
        elif c in ("'", '"', "`"):
            quote = c
        elif c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return source[start:end]
    return source[start:]

def report(offset, form):
    print(f"{label} {rel}:{source.count(chr(10), 0, offset)+1} {form}")

def is_bracketed_writer_access(match):
    return (match[0][1:-1] in ("openTelemetryWriter", "backupTelemetryHistory")
            and re.search(r"(?:[\w$)\]]|\?\.)\s*\[\s*$", match.string[: match.start()])
            and re.match(r"\s*\]", match.string[match.end() :]))

def blank(match, strings):
    text = match[0]
    if not strings and text[0] in "\"'`":
        return text
    if is_bracketed_writer_access(match):
        return text
    return re.sub(r"[^\n]", " ", text)

lexeme = r"""(?s)"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`"""
if rel.endswith((".py", ".sh", ".bash")):
    lexeme += r"|(?<![^\s;])\#[^\n]*"
else:
    lexeme += r"|/\*.*?\*/|//[^\n]*"
uncommented = re.sub(lexeme, lambda m: blank(m, False), source)
code = uncommented if rel.endswith((".sh", ".bash")) else re.sub(lexeme, lambda m: blank(m, True), source)

writer = r"\b(?:openTelemetryWriter|backupTelemetryHistory)\b"
if rel.endswith((".sh", ".bash")):
    writer = r"(?:(?<=[{,.])\s*%s|%s(?=\s*[(},:])|(?<=\[)\s*\\?[\"']%s)" % (writer, writer, writer)
for call in re.finditer(writer, code) if label == "TELEMETRY-DB-WRITE" else ():
    if re.search(r"telemetry/(?:db|ingest-t3)(?:\.mjs)?", uncommented):
        report(call.start(), "telemetry writer API")

for spelling, driver in forms.items():
    for call in re.finditer(r"(?<![\w.])" + re.escape(spelling) + r"\s*\(", source):
        expr = expression(call.end())
        if not mentions(expr):
            continue
        masked = re.sub(r"""(?s)"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`|/\*.*?\*/|//[^\n]*""", " ", expr)
        options = re.search(r",\s*\{([^{}]*)\}\s*$", masked)
        property_name = "readOnly" if driver == "DatabaseSync" else "readonly"
        readonly = (options and re.findall(r"\b" + property_name + r"\s*:\s*(\w+)", options[1]) == ["true"]
                    if driver != "sqlite3.connect"
                    else re.search(r"mode=ro(?:[&'\" ]|$)", expr) and re.search(r",\s*uri\s*=\s*True\b", masked))
        if not readonly:
            report(call.start(), driver)

# Shell/CLI continuation lines belong to one invocation.
for line in re.finditer(r"(?m)^(?:[^\n]*\\\n)*[^\n]*", source):
    expr = line[0].replace("\\\n", " ")
    if re.search(r"\bsqlite3\s+", expr) and mentions(expr) and not re.search(r"(?<!\S)-readonly(?!\S)", expr):
        report(line.start(), "sqlite3")
PYTHON
}

telemetry_closure() {
    python3 - "$root" "$1" 3<<<"$targets" <<'PYTHON'
import ast
import functools
import hashlib
import os
import re
import shlex
import subprocess
import sys

root, mode_closure = sys.argv[1], sys.argv[2]
with os.fdopen(3, encoding="utf-8") as handle:
    targets_blob = handle.read()
targets = [t for t in targets_blob.split("\n") if t]

ROOTS = [
    "scripts/handover/chief-kit/ready-check.sh",
    "scripts/handover/chief-kit/go.sh",
    "scripts/lib/go-gate.sh",
    "scripts/handover/merge-on-green.sh",
]
GATE_CLOSURE_CEILING = "open row in the ceilings ledger"
GATE_RE = re.compile(r"himmel-telemetry\.db|HIMMEL_TELEMETRY_DB_DIR|scripts/telemetry/|\.\./telemetry/")
ALLOWED_EXPORTS = set(
    "HEAD MISSING HOOK_TOOL readFreshToolRows readT3ToolTelemetry readToolHealthTelemetry readPhaseCostTelemetry "
    "readLegTrajectoryTelemetry readStoreCoverage readUsageTelemetry readEvalTelemetry readHookTelemetry "
    "readJsonlTelemetryRollups telemetryStoreExists uiReadsTelemetry".split()
)
JS_EXT = (".mjs", ".js", ".cjs", ".ts", ".tsx", ".mts")
failed = set()


def report(line):
    if line not in failed:
        failed.add(line)
        print(line)


@functools.lru_cache(maxsize=None)
def read(rel):
    with open(os.path.join(root, rel), encoding="utf-8", errors="strict") as handle:
        return handle.read()


consumers = set()
edges = {}
allow_path = os.path.join(root, "scripts/lint/telemetry-lint-allow.tsv")
if os.path.exists(allow_path):
    with open(allow_path, encoding="utf-8") as handle:
        for number, line in enumerate(handle, 1):
            line = line.rstrip("\n")
            if not line or line.startswith("#"):
                continue
            row = line.split("\t")
            if row[0] == "consumer" and len(row) >= 3 and row[1] and row[2]:
                consumers.add(row[1])
            elif row[0] == "gate-edge" and len(row) >= 5 and row[1] and row[2] and row[3] and row[4]:
                edges[(row[1], row[2])] = [] if row[3] == "-" else row[3].split(",")
            else:
                report("TELEMETRY-LINT-ALLOW scripts/lint/telemetry-lint-allow.tsv:%d malformed row" % number)


class ParseError(Exception):
    pass


_UNSET = object()


class Word:
    __slots__ = ("start", "end", "parts", "raw", "_literal", "has_indirect")

    def __init__(self, start):
        self.start = start
        self.end = start
        self.parts = []
        self.raw = ""
        self._literal = _UNSET
        self.has_indirect = False

    @property
    def literal(self):
        val = self._literal
        if val is _UNSET:
            parts = self.parts
            val = "".join(p[1] for p in parts) if all(p[0] == "lit" for p in parts) else None
            self._literal = val
        return val


class Command:
    __slots__ = ("words", "heredocs", "stdin", "scope", "heredocs_pending")

    def __init__(self):
        self.words = []
        self.heredocs = []
        self.stdin = None
        self.scope = ()
        self.heredocs_pending = False


ANSI_C = {"a": "\a", "b": "\b", "e": "\x1b", "E": "\x1b", "f": "\f", "n": "\n", "r": "\r", "t": "\t", "v": "\v", "\\": "\\", "'": "'", '"': '"', "?": "?"}
ESCAPE_RE = re.compile(r"\\(?:x([0-9a-fA-F]{1,2})|u\{([0-9a-fA-F]+)\}|u([0-9a-fA-F]{1,4})|U([0-9a-fA-F]{1,8})|([0-7]{1,3})|c(.)|(.))", re.S)


def code_point(number):
    return chr(number) if number <= 0x10FFFF else "?"


def ansi_c(body):
    def decode(m):
        hex2, braced, hex4, hex8, octal, control, other = m.groups()
        if octal:
            return chr(int(octal, 8) & 0xFF)
        if braced:
            return m[0]
        if hex2 or hex4 or hex8:
            return code_point(int(hex2 or hex4 or hex8, 16))
        if control:
            return chr(ord(control) & 0x1F)
        return ANSI_C.get(other, "\\" + other)

    # A NUL ends the string.
    return ESCAPE_RE.sub(decode, body).split("\0")[0]


SHELL_BLANK_RE = re.compile(r"[ \t\r]+")
SHELL_HEREDOC_SCAN_RE = re.compile(r"[\\$`]")
SHELL_WORD_RUN_RE = re.compile(r"""[^ \t\r\n;&|<>()\\'"`$]+""")
SHELL_DOUBLE_RUN_RE = re.compile(r'[^"\\`$]+')
SHELL_BRACE_VAR_RE = re.compile(r"^([A-Za-z_]\w*|[0-9@*])(\[0\])?$")
SHELL_BRACE_INDIRECT_RE = re.compile(r"^![A-Za-z_]\w*$")
SHELL_DOLLAR_VAR_RE = re.compile(r"[A-Za-z_]\w*|[0-9@*#?$!-]")
SHELL_FUNC_PARENS_RE = re.compile(r"\(\s*\)")
SHELL_REDIRECT_RE = re.compile(r"&>>?|<<<|<<-?|<&|>&|>>|<>|>\||<|>")
SHELL_HEREDOC_STRIP_RE = re.compile(r"""['"\\]""")
SHELL_ESAC_RE = re.compile(r"esac(?![\w-])")
SHELL_CASE_END_RE = re.compile(r";;&|;;|;&")


class Shell:
    KEYWORDS = {"if", "then", "elif", "else", "fi", "while", "until", "do", "done", "!", "{", "}", "time", "coproc"}

    def __init__(self, text, base=0):
        self.s = text
        self.i = 0
        self.n = len(text)
        self.commands = []
        self.comments = []
        self.pending = []
        self.fd = None
        self._anchors = {}

    def peek(self, k=0):
        j = self.i + k
        return self.s[j] if j < self.n else ""

    def skip_blank(self):
        while self.i < self.n:
            c = self.s[self.i]
            if c in " \t\r":
                self.i = SHELL_BLANK_RE.match(self.s, self.i).end()
            elif c == "\\" and self.peek(1) == "\n":
                self.i += 2
            elif c == "#" and (self.i == 0 or self.s[self.i - 1] in " \t\r\n;&|()"):
                j = self.s.find("\n", self.i)
                j = self.n if j < 0 else j
                self.comments.append((self.i, j))
                self.i = j
            else:
                break

    def newline(self):
        self.i += 1
        while self.pending:
            delim, quoted, dash, command = self.pending.pop(0)
            start = self.i
            body = []
            while True:  # t13b-ok: parser loop over finite input, each pass advances, exits or raises
                if self.i >= self.n:
                    raise ParseError("unterminated heredoc " + delim)
                j = self.s.find("\n", self.i)
                j = self.n if j < 0 else j
                line = self.s[self.i : j]
                self.i = j + 1
                if (line.lstrip("\t") if dash else line) == delim:
                    break
                body.append(line)
            text = "\n".join(body) + "\n"
            command.heredocs.append((text, quoted, start))
            if not quoted:
                self.scan_substitutions(text, start)

    def scoped(self, before, mark):
        for command in self.commands[before:]:
            command.scope = (mark,) + command.scope

    def scan_substitutions(self, text, base):
        k = 0
        n = len(text)
        while k < n:
            m = SHELL_HEREDOC_SCAN_RE.search(text, k)
            if m is None:
                break
            k = m.start()
            c = text[k]
            if c == "\\":
                k += 2
                continue
            if c == "$":
                if text.startswith("$(", k) and not text.startswith("$((", k):
                    inner = Shell(self.s)
                    inner.i = base + k + 2
                    inner.parse(")")
                    inner.scoped(0, base + k)
                    self.commands += inner.commands
                    k = inner.i - base
                    continue
                k += 1
                continue
            # c == "`"
            j = k + 1
            while j < n and text[j] != "`":
                j += 2 if text[j] == "\\" else 1
            if j >= n:
                raise ParseError("unterminated backtick")
            inner = Shell(self.s[: base + j])
            inner.i = base + k + 1
            inner.parse(None)
            inner.scoped(0, base + k)
            self.commands += inner.commands
            k = j + 1

    def word(self):
        w = Word(self.i)
        s, n = self.s, self.n
        while self.i < n:
            c = s[self.i]
            if c in " \t\r\n;&|<>()":
                if c in "<>" and self.peek(1) == "(":
                    self.i += 2
                    before = len(self.commands)
                    self.parse(")")
                    self.scoped(before, w.start)
                    w.parts.append(("sub", None))
                    continue
                if c == "(" and w.parts and w.parts[-1][0] == "lit" and w.parts[-1][1].endswith(("?", "*", "+", "@", "!")):
                    self.balanced("(", ")")
                    w.parts.append(("other", "extglob"))
                    continue
                break
            if c == "\\":
                if self.peek(1) == "\n":
                    self.i += 2
                    continue
                w.parts.append(("lit", self.peek(1)))
                self.i += 2
            elif c == "'":
                j = s.find("'", self.i + 1)
                if j < 0:
                    raise ParseError("unterminated single quote")
                w.parts.append(("lit", s[self.i + 1 : j]))
                self.i = j + 1
            elif c == '"':
                self.double(w)
            elif c == "`":
                self.backtick(w)
            elif c == "$":
                self.dollar(w, quoted=False)
            else:
                m = SHELL_WORD_RUN_RE.match(s, self.i)
                w.parts.append(("lit", m[0]))
                self.i = m.end()
        w.end = self.i
        w.raw = s[w.start : w.end]
        return w

    def double(self, w):
        self.i += 1
        w.parts.append(("lit", ""))
        s, n = self.s, self.n
        while True:  # t13b-ok: parser loop over finite input, each pass advances, exits or raises
            if self.i >= n:
                raise ParseError("unterminated double quote")
            c = s[self.i]
            if c == '"':
                self.i += 1
                return
            if c == "\\":
                nxt = self.peek(1)
                if nxt != "\n":
                    w.parts.append(("lit", nxt if nxt in '$`"\\' else "\\" + nxt))
                self.i += 2
            elif c == "`":
                self.backtick(w)
            elif c == "$":
                self.dollar(w, quoted=True)
            else:
                m = SHELL_DOUBLE_RUN_RE.match(s, self.i)
                w.parts.append(("lit", m[0]))
                self.i = m.end()

    def backtick(self, w):
        j = self.i + 1
        while j < self.n and self.s[j] != "`":
            j += 2 if self.s[j] == "\\" else 1
        if j >= self.n:
            raise ParseError("unterminated backtick")
        inner = Shell(self.s[: j])
        inner.i = self.i + 1
        inner.parse(None)
        inner.scoped(0, self.i)
        self.commands += inner.commands
        self.i = j + 1
        w.parts.append(("sub", None))

    def balanced(self, open_, close):
        depth = 0
        w = Word(self.i)
        while self.i < self.n:
            c = self.s[self.i]
            if c == "\\":
                self.i += 2
                continue
            if c == "'":
                j = self.s.find("'", self.i + 1)
                if j < 0:
                    raise ParseError("unterminated single quote")
                self.i = j + 1
                continue
            if c == '"':
                self.double(w)
                continue
            if c == "`":
                self.backtick(w)
                continue
            if c == "$" and self.peek(1) == "(" and self.peek(2) != "(":
                self.dollar(w, quoted=False)
                continue
            if c == open_:
                depth += 1
            elif c == close:
                depth -= 1
                if depth == 0:
                    self.i += 1
                    return
            self.i += 1
        raise ParseError("unbalanced " + open_)

    def dollar(self, w, quoted):
        nxt = self.peek(1)
        if nxt == "(" and self.peek(2) == "(":
            self.i += 1
            self.balanced("(", ")")
            w.parts.append(("other", "arith"))
        elif nxt == "(":
            self.i += 2
            before = len(self.commands)
            self.parse(")")
            self.scoped(before, self.i)
            w.parts.append(("sub", None))
        elif nxt == "{":
            start = self.i
            self.i += 1
            self.balanced("{", "}")
            body = self.s[start + 2 : self.i - 1]
            if SHELL_BRACE_VAR_RE.match(body):
                w.parts.append(("var", body))
            elif SHELL_BRACE_INDIRECT_RE.match(body):
                w.has_indirect = True
                w.parts.append(("indirect", self.s[start : self.i]))
            else:
                w.parts.append(("other", self.s[start : self.i]))
        elif nxt == "'" and not quoted:
            j = self.i + 2
            while j < self.n and self.s[j] != "'":
                j += 2 if self.s[j] == "\\" else 1
            if j >= self.n:
                raise ParseError("unterminated $'")
            w.parts.append(("lit", ansi_c(self.s[self.i + 2 : j])))
            self.i = j + 1
        else:
            m = SHELL_DOLLAR_VAR_RE.match(self.s, self.i + 1)
            if m:
                w.parts.append(("var", m[0]))
                self.i = m.end()
            else:
                w.parts.append(("lit", "$"))
                self.i += 1

    def parse(self, until):
        cur = Command()

        def flush():
            nonlocal cur
            if cur.words or cur.heredocs:
                self.commands.append(cur)
            cur = Command()

        while True:  # t13b-ok: parser loop over finite input, each pass advances, exits or raises
            self.skip_blank()
            if self.i >= self.n:
                flush()
                if until:
                    raise ParseError("missing " + until)
                return
            c = self.s[self.i]
            if c == "\n":
                had_heredoc = cur
                self.newline()
                if had_heredoc.words or had_heredoc.heredocs:
                    self.commands.append(had_heredoc)
                    cur = Command()
                continue
            if c == ";":
                if until == "case" and self.peek(1) in (";", "&"):
                    flush()
                    return
                self.i += 1
                flush()
                continue
            if c == ")":
                flush()
                if until == ")":
                    self.i += 1
                    return
                raise ParseError("unexpected )")
            if c == "(":
                if self.peek(1) == "(" and not cur.words:
                    self.balanced("(", ")")
                    continue
                m = SHELL_FUNC_PARENS_RE.match(self.s, self.i)
                if m and len(cur.words) >= 1:
                    self.i = m.end()
                    cur = Command()
                    continue
                if cur.words and cur.words[-1].raw.endswith("="):
                    self.array()
                    continue
                self.i += 1
                flush()
                before = len(self.commands)
                self.parse(")")
                self.scoped(before, self.i)
                continue
            if c in "<>" and self.peek(1) != "(" or (c == "&" and self.peek(1) == ">"):
                self.redirect(cur)
                continue
            if c in "&|":
                self.i += 2 if self.peek(1) in "&|" else 1
                flush()
                continue
            w = self.word()
            if w.end == w.start:
                raise ParseError("cannot read at offset %d" % self.i)
            if w.raw.isdigit() and self.peek() in "<>":
                self.fd = w.raw
                continue
            if not cur.words and w.raw in self.KEYWORDS:
                continue
            if not cur.words and w.raw == "esac" and until == "case":
                self.i = w.start
                flush()
                return
            if not cur.words and w.raw == "[[":
                self.double_bracket()
                continue
            if not cur.words and w.raw == "case":
                self.case()
                continue
            cur.words.append(w)

    def redirect(self, cur):
        m = SHELL_REDIRECT_RE.match(self.s, self.i)
        op = m[0]
        self.i = m.end()
        fd, self.fd = self.fd, None
        if op.startswith("<") and int(fd or 0) == 0:
            cur.stdin = op
        self.skip_blank()
        target = self.word()
        if op in ("<<", "<<-"):
            raw = target.raw
            quoted = any(q in raw for q in "'\"\\")
            self.pending.append((SHELL_HEREDOC_STRIP_RE.sub("", raw), quoted, op == "<<-", cur))
            cur.heredocs_pending = True

    def array(self):
        self.i += 1
        while True:  # t13b-ok: parser loop over finite input, each pass advances, exits or raises
            self.skip_blank()
            if self.i >= self.n:
                raise ParseError("unterminated array")
            if self.s[self.i] == "\n":
                self.newline()
                continue
            if self.s[self.i] == ")":
                self.i += 1
                return
            w = self.word()
            if w.end == w.start:
                raise ParseError("bad array")

    def double_bracket(self):
        while True:  # t13b-ok: parser loop over finite input, each pass advances, exits or raises
            self.skip_blank()
            if self.i >= self.n:
                raise ParseError("unterminated [[")
            if self.s[self.i] == "\n":
                self.newline()
                continue
            if self.s[self.i] in "&|<>()":
                self.i += 1
                continue
            w = self.word()
            if w.end == w.start:
                raise ParseError("cannot read inside [[ at offset %d" % self.i)
            if w.raw == "]]":
                return

    def case(self):
        self.skip_blank()
        self.word()
        while True:  # t13b-ok: parser loop over finite input, each pass advances, exits or raises
            self.skip_blank()
            if self.peek() == "\n":
                self.newline()
                continue
            break
        if self.word().raw != "in":
            raise ParseError("case without in")
        while True:  # t13b-ok: parser loop over finite input, each pass advances, exits or raises
            self.skip_blank()
            if self.i >= self.n:
                raise ParseError("unterminated case")
            if self.peek() == "\n":
                self.newline()
                continue
            if SHELL_ESAC_RE.match(self.s, self.i):
                self.i += 4
                return
            if self.peek() == "(":
                self.i += 1
            while True:  # t13b-ok: parser loop over finite input, each pass advances, exits or raises
                self.skip_blank()
                if self.peek() == ")":
                    self.i += 1
                    break
                if self.peek() == "|":
                    self.i += 1
                    continue
                w = self.word()
                if w.end == w.start:
                    raise ParseError("bad case pattern")
            self.parse("case")
            m = SHELL_CASE_END_RE.match(self.s, self.i)
            if m:
                self.i = m.end()


JS_ESCAPES = {"b": "\b", "f": "\f", "n": "\n", "r": "\r", "t": "\t", "v": "\v", "\n": "", "\r": "", "\u2028": "", "\u2029": ""}
JS_WS_RE = re.compile(r"\s+")
JS_DQUOTE_STOP_RE = re.compile(r'["\\\n]')
JS_SQUOTE_STOP_RE = re.compile(r"['\\\n]")
JS_TMPL_STOP_RE = re.compile(r"[\\`$]")
JS_REGEX_STOP_RE = re.compile(r"[\n\\\[\]/]")
JS_ID_RE = re.compile(r"[\w$]+")
JS_REGEX_PREV_IDS = frozenset(("return", "typeof", "case", "do", "else", "in", "of", "throw", "new", "delete", "void", "await", "yield"))


def js_unescape(m):
    idx = m.lastindex
    if idx == 7:
        other = m[7]
        return JS_ESCAPES.get(other, other)
    if idx == 5:
        return chr(int(m[5], 8))
    if idx == 1:
        s = m[1]
        return chr(int(s, 16)) if len(s) == 2 else m[0][1:]
    if idx == 2:
        return code_point(int(m[2], 16))
    if idx == 3:
        s = m[3]
        return code_point(int(s, 16)) if len(s) == 4 else m[0][1:]
    if idx == 4:
        return m[0][1:]
    if idx == 6:
        return "c" + m[6]
    return m[0][1:]


def js_string(source, i):
    if source.startswith("\\\r\n", i):
        return "", i + 3
    m = ESCAPE_RE.match(source, i)
    if not m:
        return "", i + 1
    return js_unescape(m), m.end()


@functools.lru_cache(maxsize=None)
def js_tokens(source):
    tokens, comments = [], []
    i, n = 0, len(source)
    braces = []

    def template(i):
        start = i
        value = []
        while True:  # t13b-ok: parser loop over finite input, each pass advances, exits or raises
            m = JS_TMPL_STOP_RE.search(source, i)
            if m is None:
                raise ParseError("unterminated template at %d" % start)
            pos = m.start()
            if pos > i:
                value.append(source[i:pos])
            ch = source[pos]
            if ch == "`":
                return pos + 1, "".join(value), False
            if ch == "\\":
                text, i = js_string(source, pos)
                value.append(text)
                continue
            if pos + 1 < n and source[pos + 1] == "{":
                return pos + 2, "".join(value), True
            value.append("$")
            i = pos + 1

    while i < n:
        c = source[i]
        if c.isspace():
            i = JS_WS_RE.match(source, i).end()
        elif c == "/" and i + 1 < n and source[i + 1] == "/":
            j = source.find("\n", i + 2)
            j = n if j < 0 else j
            comments.append((i, j))
            i = j
        elif c == "/" and i + 1 < n and source[i + 1] == "*":
            j = source.find("*/", i + 2)
            if j < 0:
                raise ParseError("unterminated comment")
            comments.append((i, j + 2))
            i = j + 2
        elif c in "\"'":
            stop_re = JS_DQUOTE_STOP_RE if c == '"' else JS_SQUOTE_STOP_RE
            j = i + 1
            m = stop_re.search(source, j)
            if m is None:
                raise ParseError("unterminated string")
            pos = m.start()
            ch = source[pos]
            if ch == c:
                tokens.append(("str", source[j:pos], i))
                i = pos + 1
            elif ch == "\n":
                raise ParseError("unterminated string")
            else:
                value = [source[j:pos]]
                j = pos
                while True:  # t13b-ok: parser loop over finite input, each pass advances, exits or raises
                    text, j = js_string(source, j)
                    value.append(text)
                    m = stop_re.search(source, j)
                    if m is None:
                        raise ParseError("unterminated string")
                    pos = m.start()
                    ch = source[pos]
                    if pos > j:
                        value.append(source[j:pos])
                    if ch == c:
                        tokens.append(("str", "".join(value), i))
                        i = pos + 1
                        break
                    if ch == "\n":
                        raise ParseError("unterminated string")
                    j = pos
        elif c == "`":
            j, value, more = template(i + 1)
            tokens.append(("tmpl" if more else "str", value, i))
            if more:
                braces.append(0)
            i = j
        elif c == "/":
            prev = tokens[-1] if tokens else None
            regex = prev is None or (prev[0] == "punct" and prev[1] not in (")", "]", "}")) or (
                prev[0] == "id" and prev[1] in JS_REGEX_PREV_IDS
            )
            if regex:
                j, cls = i + 1, False
                while j < n:
                    m = JS_REGEX_STOP_RE.search(source, j)
                    if m is None:
                        j = n
                        break
                    j = m.start()
                    ch = source[j]
                    if ch == "\n":
                        break
                    if ch == "\\":
                        j += 2
                        continue
                    if ch == "[":
                        cls = True
                    elif ch == "]":
                        cls = False
                    elif ch == "/" and not cls:
                        break
                    j += 1
                if j < n and source[j] == "/":
                    tokens.append(("regex", "", i))
                    i = j + 1
                    continue
            tokens.append(("punct", c, i))
            i += 1
        elif c.isalnum() or c in "_$":
            m = JS_ID_RE.match(source, i)
            tokens.append(("id", m[0], i))
            i = m.end()
        else:
            if braces and c == "{":
                braces[-1] += 1
            if braces and c == "}":
                if braces[-1] == 0:
                    j, value, more = template(i + 1)
                    tokens.append(("tmpl", value, i))
                    if not more:
                        braces.pop()
                    i = j
                    continue
                braces[-1] -= 1
            tokens.append(("punct", c, i))
            i += 1
    return tuple(plain_members(tokens)), tuple(comments)


def plain_members(tokens):
    out = []
    for token in tokens:
        kind, value, off = token
        if kind == "punct" and value == "." and out and out[-1][:2] == ("punct", "?"):
            out.pop()
        elif kind == "punct" and value in ("(", "[") and out and out[-1][:2] == ("punct", "."):
            out.pop()
        elif (kind, value) == ("punct", "]") and [t[:2] for t in out[-3:]] == [("id", "module"), ("punct", "["), ("str", "require")]:
            off = out[-1][2]
            out[-2:] = [("punct", ".", off), ("id", "require", off)]
            continue
        out.append(token)
    return out


def js_imports(tokens):
    def val(k):
        return tokens[k][1] if 0 <= k < len(tokens) else ""

    def kind(k):
        return tokens[k][0] if 0 <= k < len(tokens) else ""

    def punct(k, chars):
        return kind(k) == "punct" and val(k) in chars

    def group_end(k):
        depth = 0
        while k < len(tokens):
            if punct(k, "({["):
                depth += 1
            elif punct(k, ")}]"):
                depth -= 1
                if depth == 0:
                    return k
            k += 1
        return k

    def brace_names(k):
        names = []
        end = group_end(k)
        k += 1
        while k < end:
            if punct(k, "."):
                names.append("...")
            elif punct(k, "["):
                names.append("[computed]")
            elif kind(k) in ("id", "str"):
                name = val(k)
                if name == "type" and kind(k + 1) == "id":
                    k += 1
                    name = val(k)
                names.append(name)
            while k < end and not punct(k, ","):
                if punct(k, "({["):
                    k = group_end(k)
                k += 1
            k += 1
        return names, end

    def destructured(k):
        j = k - 1
        if val(j) == "await":
            j -= 1
        if not punct(j, "=") or not punct(j - 1, "}"):
            return None
        j -= 1
        depth = 0
        while j >= 0:
            if punct(j, ")}]"):
                depth += 1
            elif punct(j, "({["):
                depth -= 1
                if depth == 0:
                    break
            j -= 1
        return brace_names(j)[0] if j >= 0 and punct(j, "{") else None

    for k, (tk, v, off) in enumerate(tokens):
        if tk != "id" or v not in ("import", "export", "require", "load"):
            continue
        if k > 0 and tokens[k - 1][1] == "." and not (v == "require" and k > 1 and tokens[k - 2][1] == "module"):
            continue
        if v in ("import", "export"):
            nxt = val(k + 1)
            if v == "import" and nxt == "(":
                if kind(k + 2) == "str" and val(k + 3) in (")", ","):
                    yield "import()", val(k + 2), destructured(k), off
                else:
                    yield "import()", None, None, off
                continue
            if v == "import" and nxt == ".":
                continue
            if v == "import" and kind(k + 1) == "str":
                yield "import", nxt, None, off
                continue
            if v == "export" and nxt not in ("{", "*", "type"):
                continue
            names, j, namespace = [], k + 1, False
            while j < len(tokens) and val(j) not in ("from", ";", "="):
                if val(j) == "{":
                    found, j = brace_names(j)
                    names += found
                elif val(j) == "*":
                    namespace = True
                elif v == "import" and kind(j) == "id" and val(j) != "type" and val(j - 1) != "as":
                    namespace = True
                j += 1
            if val(j) == "from" and kind(j + 1) == "str":
                yield v + " from", val(j + 1), None if namespace else names, off
        elif v in ("require", "load") and val(k + 1) == "(":
            if val(k - 1) == "function":
                continue
            if kind(k + 2) == "str" and val(k + 3) in (")", ","):
                yield v + "()", val(k + 2), destructured(k), off
            elif v == "require":
                yield v + "()", None, None, off


def line_of(source, offset):
    return source.count("\n", 0, offset) + 1


NON_NL_RE = re.compile(r"[^\n]+")
TELEMETRY_SPEC_RE = re.compile(r"(?:^|/)scripts/telemetry/([^/]+)$")
JS_STEM_RE = re.compile(r"\.(mjs|js)$")
API_ATTACHED_LONG_RE = re.compile(r"^--(?:eval|print)=(.*)$", re.S)
API_ATTACHED_SHORT_RE = re.compile(r"^-[ep](.*[^A-Za-z0-9].*)$", re.S)
API_EVAL_FLAG_RE = re.compile(r"^(?:--eval|--print|-[A-Za-z]*[ep])$")
API_PRINT_SHORT_RE = re.compile(r"^-[A-Za-z]*p$")


def strip(source, spans):
    if not spans:
        return source
    parts = []
    pos = 0
    for a, b in spans:
        if a < pos:
            a = pos
        if b <= a:
            continue
        if a > pos:
            parts.append(source[pos:a])
        chunk = source[a:b]
        if "\n" in chunk:
            parts.append(NON_NL_RE.sub(lambda m: " " * len(m[0]), chunk))
        else:
            parts.append(" " * (b - a))
        pos = b
    if pos < len(source):
        parts.append(source[pos:])
    return "".join(parts)


def telemetry_specifier(rel, spec):
    if spec.startswith("."):
        resolved = os.path.normpath(os.path.join(os.path.dirname(rel), spec))
    else:
        resolved = os.path.normpath(spec)
    m = TELEMETRY_SPEC_RE.search("/" + resolved)
    return m[1] if m else None


def leading_literal(word):
    if word.literal is not None:
        return word.literal
    lead = ""
    for part in word.parts:
        if part[0] != "lit":
            break
        lead += part[1]
    return lead


INLINE_VALUE_FLAGS = {
    "node": frozenset((
        "-C", "--conditions", "-r", "--require",
        "--import", "--loader", "--experimental-loader", "--input-type", "--env-file",
        "--env-file-if-exists", "--title", "--max-old-space-size", "--max-semi-space-size",
        "--stack-trace-limit", "--diagnostic-dir", "--cpu-prof-dir", "--cpu-prof-name",
        "--cpu-prof-interval", "--heap-prof-dir", "--heap-prof-name", "--heap-prof-interval",
        "--heapsnapshot-signal", "--heapsnapshot-near-heap-limit", "--redirect-warnings", "--report-directory",
        "--report-filename", "--report-signal", "--trace-event-categories", "--trace-event-file-pattern",
        "--trace-require-module", "--watch-path", "--watch-kill-signal", "--test-name-pattern",
        "--test-skip-pattern", "--test-reporter", "--test-reporter-destination", "--test-shard",
        "--test-concurrency", "--test-timeout", "--test-random-seed", "--test-rerun-failures",
        "--test-global-setup", "--test-coverage-branches", "--test-coverage-functions", "--test-coverage-lines",
        "--test-coverage-include", "--test-coverage-exclude", "--dns-result-order", "--openssl-config",
        "--icu-data-dir", "--tls-cipher-list", "--tls-keylog", "--v8-pool-size",
        "--inspect-publish-uid", "--secure-heap", "--secure-heap-min", "--max-http-header-size",
        "--max-old-space-size-percentage", "--network-family-autoselection-attempt-timeout", "--allow-fs-read", "--allow-fs-write",
        "--disable-proto", "--disable-warning", "--unhandled-rejections", "--use-largepages",
        "--localstorage-file", "--process-timeout", "--snapshot-blob", "--run",
        "--build-sea", "--build-snapshot-config", "--experimental-sea-config", "--experimental-package-map",
        "--experimental-test-tag-filter", "--bench-isolation", "--bench-name-pattern", "--bench-reporter",
        "--bench-reporter-destination", "--bench-samples", "--bench-warmup", "--vfs-load",
        "--config-file", "--report-dir", "--test-isolation",
    )),
    "bun": frozenset((
        "--conditions", "-r", "--require", "--import",
        "--loader", "--env-file", "--title", "--cpu-prof-dir",
        "--cpu-prof-name", "--cpu-prof-interval", "--heap-prof-dir", "--heap-prof-name",
        "--heap-prof-interval", "--redirect-warnings", "--watch-kill-signal", "--dns-result-order",
        "--max-http-header-size", "--disable-warning", "--unhandled-rejections", "-F",
        "--filter", "--shell", "--elide-lines", "--preload",
        "-c", "--config", "-d", "--define",
        "--drop", "--feature", "-l", "--cwd",
        "--port", "--install", "--fetch-preconnect", "--console-depth",
        "--user-agent", "--cron-title", "--cron-period", "--main-fields",
        "--extension-order", "--tsconfig-override", "--jsx-factory", "--jsx-fragment",
        "--jsx-import-source", "--jsx-runtime",
    )),
}


def check_api(rel, source, offset_base, text):
    tokens, _ = js_tokens(text)
    for form, spec, names, off in js_imports(tokens):
        line = line_of(source, offset_base + off)
        if spec is None:
            if form == "import()" or form == "require()":
                if "telemetry/" in text:
                    report("TELEMETRY-READ-API %s:%d non-literal %s" % (rel, line, form))
            continue
        module = telemetry_specifier(rel, spec)
        if module is None:
            continue
        stem = JS_STEM_RE.sub("", module)
        if stem == "db" or stem == "backup" or stem.startswith("ingest-"):
            report("TELEMETRY-READ-API %s:%d %s of %s" % (rel, line, form, module))
        elif names is None:
            report("TELEMETRY-READ-API %s:%d namespace %s of %s" % (rel, line, form, module))
        else:
            for name in names:
                if name not in ALLOWED_EXPORTS:
                    report("TELEMETRY-READ-API %s:%d %s names %s of %s" % (rel, line, form, name, module))


@functools.lru_cache(maxsize=None)
def shell_parse(source):
    parser = Shell(source)
    parser.parse(None)
    return parser


for rel in targets:
    if rel.startswith("scripts/telemetry/") or rel in consumers:
        continue
    try:
        source = read(rel)
        if "telemetry" not in source and ("\\" not in source or "telemetry" not in ESCAPE_RE.sub(js_unescape, source)):
            continue
        if rel.endswith(JS_EXT):
            check_api(rel, source, 0, source)
        elif rel.endswith((".sh", ".bash")):
            for command in shell_parse(source).commands:
                runner = next((i for i, w in enumerate(command.words) if w.literal is not None and w.literal.rsplit("/", 1)[-1] in ("node", "bun")), None)
                if runner is not None:
                    for body, _, offset in command.heredocs:
                        check_api(rel, source, offset, body)
                    words, index = command.words, runner + 1
                    value_flags = INLINE_VALUE_FLAGS[words[runner].literal.rsplit("/", 1)[-1]]
                    while index < len(words):
                        word = words[index]
                        flag = leading_literal(word)
                        if flag.startswith("--"):
                            name, equals, value = flag.partition("=")
                            flag = name.replace("_", "-") + equals + value
                        if word.literal is None and not flag.startswith("-"):
                            break
                        if word.literal is not None and (flag in ("--", "-") or not flag.startswith("-")):
                            break
                        nxt = words[index + 1] if index + 1 < len(words) else None
                        if word.literal is None:
                            inspected = [word]
                            attached_value = any(part[0] == "lit" and "=" in part[1] for part in word.parts)
                            if not attached_value and nxt is not None and not leading_literal(nxt).startswith("-"):
                                inspected.append(nxt)
                                index += 1
                            for operand in inspected:
                                try:
                                    check_api(rel, source, operand.start, "".join(part[1] for part in operand.parts if part[0] == "lit"))
                                except ParseError:
                                    pass
                            index += 1
                            continue
                        attached = API_ATTACHED_LONG_RE.match(flag) or API_ATTACHED_SHORT_RE.match(flag)
                        if attached:
                            check_api(rel, source, word.start, attached[1])
                        elif API_EVAL_FLAG_RE.match(flag):
                            following = leading_literal(nxt) if nxt is not None else ""
                            printing = flag == "--print" or API_PRINT_SHORT_RE.match(flag)
                            modifier = following.startswith("-") if printing else following in ("-p", "--print")
                            if nxt is not None and nxt.literal is not None:
                                try:
                                    check_api(rel, source, nxt.start, nxt.literal)
                                except ParseError:
                                    if not modifier:
                                        raise
                            if not modifier:
                                index += 1
                        elif flag in value_flags:
                            index += 1
                        index += 1
    except (ParseError, UnicodeDecodeError, OSError) as error:
        report("TELEMETRY-READ-API %s unparseable: %s" % (rel, error))


def tracked_files():
    try:
        top = subprocess.run(["git", "-C", root, "rev-parse", "--show-toplevel"], capture_output=True, text=True)
        if top.returncode or os.path.realpath(top.stdout.strip()) != os.path.realpath(root):
            return None
        listing = subprocess.run(["git", "-C", root, "ls-files", "-z"], capture_output=True, text=True, check=True)
        return set(listing.stdout.split("\0"))
    except OSError:
        return None


TRACKED = tracked_files()
REAL_ROOT = os.path.realpath(root)


@functools.lru_cache(maxsize=None)
def on_disk(path):
    return os.path.isfile(os.path.join(root, path))


@functools.lru_cache(maxsize=None)
def exists(rel):
    if rel.startswith("..") or os.path.isabs(rel):
        return False
    if TRACKED is not None and rel not in TRACKED:
        return False
    return on_disk(rel)


def squash(text):
    out, stack, k = [], [], 0
    while k < len(text):
        c, pair, top = text[k], text[k : k + 2], stack[-1] if stack else ""
        step, closing = 1, False
        if top in ("'", "$'") and c != "\\":
            closing = c == "'"
        elif c == "\\" and top != "'" and pair != "\\\n":
            step = 2
        elif c == '"' and top == '"':
            closing = True
        elif c == '"' and top not in ("'", "$'"):
            stack.append(c)
        elif pair == "$(" or (c == "(" and top == "("):
            stack.append("(")
            step = 2 if c == "$" else 1
        elif c == ")" and top == "(":
            closing = True
        elif top not in ('"', "'", "$'") and (c == "'" or pair == "$'"):
            stack.append("$'" if c == "$" else "'")
            step = 2 if c == "$" else 1
        elif c.isspace() and top not in ('"', "'", "$'"):
            if c == "\n" and text[k - 1 : k] != "\\":
                out.append("␤")
            elif out and not out[-1].endswith(" "):
                out.append(" ")
            k += 1
            continue
        out.append(text[k : k + step])
        if closing:
            stack.pop()
        k += step
    return "".join(out).strip().replace("\n", "␤").replace("\t", "\\t")


INTERPRETERS = frozenset(("bash", "sh", "node", "bun", "python", "python3"))
SCRIPT_SUFFIX = (".sh", ".bash", ".py") + JS_EXT
PRELOAD_FLAGS = ("--require", "-r", "--import", "--loader", "--experimental-loader")
UNKNOWN_DIR = "?"
CHILD_FUNCTIONS = frozenset(("spawn", "spawnSync", "execFile", "execFileSync", "exec", "execSync", "fork"))
WRAPPER_CMDS = frozenset(("command", "builtin", "exec", "nohup", "setsid", "env", "nice", "timeout", "stdbuf", "xargs"))
DECL_CMDS = frozenset(("local", "export", "readonly", "declare", "typeset"))
WRAPPER_VALUE_FLAGS = frozenset(("-u", "-k", "-s", "-n", "-I", "-a", "-C", "-P", "-L", "-d"))
PY_CHILDREN = {("subprocess", n) for n in ("run", "Popen", "check_output", "call", "check_call", "getoutput", "getstatusoutput")} | {("os", "system"), ("os", "popen")}
STDLIB_MODULES = getattr(sys, "stdlib_module_names", ())
PY_VALUE_FUNCS = frozenset(("str", "Path", "pathlib.Path", "os.fspath", "os.path.abspath", "os.path.realpath", "os.path.join", "os.path.dirname"))
PY_JOIN_FUNCS = frozenset(("os.path.join", "Path", "pathlib.Path"))


OS_EXEC = {"execv", "execve", "execvp", "execvpe", "execl", "execle", "execlp", "execlpe"}
PY_CHILDREN |= {("os", n) for n in OS_EXEC}


def joined(here, parts):
    """path.join over constant values: (text, anchored) or None. Anchored is repo-relative."""
    if not parts:
        return None
    anchored, out = False, []
    for n, part in enumerate(parts):
        if part is not None and part[0] == "s":
            if part[2] and n == 0:
                anchored = True
            elif part[2]:
                return None
            out.append(part[1])
        elif n:
            return None
    if parts[0] is None:
        # An unknown base followed by scripts/... names a repo file.
        if not out or out[0].split("/")[0] != "scripts":
            return None
        anchored = True
    return ("s", os.path.normpath(os.path.join(*out)) if out else here or ".", anchored)


def telemetry_join(parts):
    """A join whose literal segments spell a telemetry path."""
    text = "/".join(p[1] if p is not None and p[0] == "s" else "?" for p in parts) + "/"
    return GATE_RE.search(text) or GATE_RE.search(os.path.normpath(text) + "/")


class JsValues:
    def __init__(self, rel, tokens):
        self.here = os.path.dirname(rel)
        self.tokens = tokens
        self.base_tokens = tokens
        self.decls, self.options, self.busy = {}, set(), set()
        self.cache = {}
        self._cycle = False
        self._named_move_cache = {}
        n = len(tokens)
        for k, (tk, v, _) in enumerate(tokens):
            if tk == "id":
                if v in ("const", "let", "var") and k + 1 < n and tokens[k + 1][0] == "id":
                    j = k + 2
                    while j < n and tokens[j][1] not in ("=", ";", "of", "in"):
                        j += 1
                    if j < n and tokens[j][1] == "=":
                        self.decls.setdefault(tokens[k + 1][1], []).append(j + 1)
                elif k + 3 < n and tokens[k + 1][1] == "." and tokens[k + 2][1] == "cwd" and tokens[k + 3][1] == "=" and (k + 4 >= n or tokens[k + 4][1] != "="):
                    self.options.add(v)

    def kind(self, i):
        return self.tokens[i][0] if 0 <= i < len(self.tokens) else ""

    def text(self, i):
        return self.tokens[i][1] if 0 <= i < len(self.tokens) else ""

    def mark(self, i):
        return self.tokens[i][1] if 0 <= i < len(self.tokens) and self.tokens[i][0] == "punct" else ""

    def group(self, i):
        """Argument values of the bracket opening at i, and the index after it."""
        tokens = self.tokens
        n = len(tokens)
        depth, items, start, j = 0, [], i + 1, i
        while j < n:
            tk, v, _ = tokens[j]
            if tk == "punct":
                if v in ("(", "[", "{"):
                    depth += 1
                elif v in (")", "]", "}"):
                    depth -= 1
                    if depth == 0:
                        break
                elif v == "," and depth == 1:
                    items.append(self.whole(start, j))
                    start = j + 1
            j += 1
        if j > start:
            items.append(self.whole(start, j))
        return items, j + 1

    def whole(self, start, end):
        value, j = self.expr(start)
        return value if j == end else None

    def expr(self, i):
        tokens = self.tokens
        n = len(tokens)
        value, i = self.primary(i)
        while i < n:  # t13b-ok: each pass consumes tokens of a finite list
            tk, v, _ = tokens[i]
            if tk != "punct":
                return value, i
            if v == "+":
                right, i = self.primary(i + 1)
                value = ("s", value[1] + right[1], value[2]) if value and right and value[0] == right[0] == "s" and not right[2] else None
            elif (v == "|" or v == "?") and i + 1 < n and tokens[i + 1][0] == "punct" and tokens[i + 1][1] == v:
                right, i = self.expr(i + 2)
                value = value if value and value[1] else right
            elif v in (".", "(", "[", "?"):
                return None, i
            else:
                return value, i
        return value, i

    def primary(self, i):
        tokens = self.tokens
        n = len(tokens)
        if i < 0 or i >= n:
            return None, i + 1
        tk, v, _ = tokens[i]
        if tk == "str":
            return ("s", v, False), i + 1
        if tk == "punct" and v == "[":
            items, j = self.group(i)
            return ("list", items), j
        if tk != "id":
            return None, i + 1
        if v == "__dirname":
            return ("s", self.here or ".", True), i + 1
        if v == "process" and i + 2 < n and tokens[i + 2][1] == "execPath":
            return ("s", "node", False), i + 3
        if v == "import" and i + 4 < n and tokens[i + 2][1] == "meta" and tokens[i + 4][1] == "dirname":
            return ("s", self.here or ".", True), i + 5
        if v == "new" and i + 2 < n and tokens[i + 1][1] == "URL" and tokens[i + 2][1] == "(":
            items, j = self.group(i + 2)
            spec = items[0] if items else None
            if spec and spec[0] == "s" and any(t[1] == "import" for t in tokens[i:j]):
                return ("s", os.path.normpath(os.path.join(self.here, spec[1])), True), j
            return None, j
        if v == "path" and i + 2 < n and tokens[i + 1][1] == "." and tokens[i + 2][1] in ("join", "resolve", "dirname"):
            i, v = i + 2, tokens[i + 2][1]
        if i + 1 < n and tokens[i + 1][1] == "(" and v in ("join", "resolve", "dirname", "fileURLToPath", "String"):
            if v == "fileURLToPath" and i + 2 < n and tokens[i + 2][1] == "import":
                return ("s", os.path.join(self.here, "?"), True), self.group(i + 1)[1]
            items, j = self.group(i + 1)
            if v in ("join", "resolve"):
                return joined(self.here, items), j
            value = items[0] if len(items) == 1 else None
            if v == "dirname" and value and value[0] == "s":
                value = ("s", os.path.dirname(value[1]) or ".", value[2])
            return value, j
        return self.name(v), i + 1

    def name(self, name):
        if name in self.cache:
            return self.cache[name]
        if name in self.busy:
            self._cycle = True
            return None
        decls = self.decls.get(name)
        if decls is None:
            return None
        saved_cycle = self._cycle
        saved_tokens = self.tokens
        self._cycle = False
        self.busy.add(name)
        self.tokens = self.base_tokens
        try:
            found = [self.expr(i)[0] for i in decls]
        finally:
            self.tokens = saved_tokens
            self.busy.discard(name)
        res = found[0] if all(f == found[0] for f in found) else None
        if not self._cycle:
            self.cache[name] = res
        self._cycle = saved_cycle or self._cycle
        return res

    def evaluate(self, toks):
        """The constant value of one argument's own token list."""
        saved = self.tokens
        self.tokens = toks
        try:
            return self.whole(0, len(toks))
        finally:
            self.tokens = saved

    def object_name(self, name):
        tokens = self.base_tokens
        n = len(tokens)
        return name in self.decls and all(0 <= i < n and tokens[i][1] == "{" for i in self.decls[name])

    def may_move(self, toks):
        """Can this options argument set the child's working directory?"""
        if not toks:
            return False
        texts = [t[1] for t in toks]
        if texts[0] == "{":
            for i, t in enumerate(texts):
                if t == "cwd" and texts[i - 1] in ("{", ",") and texts[i + 1 : i + 2] in ([","], ["}"]):
                    return True
                if texts[i : i + 3] == [".", ".", "."] and i + 3 < len(texts) and toks[i + 3][0] == "id":
                    if self.named_move(texts[i + 3]):
                        return True
            return False
        return len(toks) == 1 and toks[0][0] == "id" and self.named_move(texts[0])

    def named_move(self, name):
        """True when a const object bound to this name, or name.cwd =, carries a cwd."""
        cached = self._named_move_cache.get(name)
        if cached is not None:
            return cached
        if name in self.options:
            self._named_move_cache[name] = True
            return True
        tokens = self.base_tokens
        n = len(tokens)
        for i in self.decls.get(name, ()):
            if i >= n or tokens[i][0] != "punct" or tokens[i][1] != "{":
                continue
            depth = 0
            for j in range(i, n):
                tk, v, _ = tokens[j]
                if tk == "punct":
                    if v in ("{", "(", "["):
                        depth += 1
                    elif v in ("}", ")", "]"):
                        depth -= 1
                        if depth == 0:
                            break
                elif depth == 1 and v == "cwd" and j > 0 and tokens[j - 1][1] in ("{", ","):
                    self._named_move_cache[name] = True
                    return True
        self._named_move_cache[name] = False
        return False


def dotted_name(node):
    if isinstance(node, ast.Name):
        return node.id
    if isinstance(node, ast.Attribute):
        parts = [node.attr]
        cur = node.value
        while isinstance(cur, ast.Attribute):
            parts.append(cur.attr)
            cur = cur.value
        if isinstance(cur, ast.Name):
            parts.append(cur.id)
            parts.reverse()
            return ".".join(parts)
    return None


class PySummary:
    __slots__ = ("sys_path_added", "pinned", "import_events", "decls", "cwd_names", "path_exprs", "child_calls")

    def __init__(self, sys_path_added, pinned, import_events, decls, cwd_names, path_exprs, child_calls):
        self.sys_path_added = sys_path_added
        self.pinned = pinned
        self.import_events = import_events
        self.decls = decls
        self.cwd_names = cwd_names
        self.path_exprs = path_exprs
        self.child_calls = child_calls


@functools.lru_cache(maxsize=None)
def py_parse_summary(source):
    tree = ast.parse(source)
    sys_path_added = []
    pinned = False
    loaders = {"importlib.import_module", "__import__"}
    subproc_modules = {"subprocess"}
    os_modules = {"os"}
    subproc_names = {}
    decls = {}
    cwd_names = set()
    path_exprs = []
    walk_imports_and_calls = []
    walk_calls = []

    for node in ast.walk(tree):
        if isinstance(node, ast.Call):
            fname = dotted_name(node.func)
            if fname in ("sys.path.insert", "sys.path.append"):
                value = node.args[-1] if node.args else None
                if isinstance(value, ast.Constant) and isinstance(value.value, str):
                    sys_path_added.append(os.path.normpath(value.value))
                else:
                    pinned = True
            if fname in PY_JOIN_FUNCS:
                path_exprs.append(("join", node))
            walk_imports_and_calls.append(("call", node, fname))
            walk_calls.append(node)
        elif isinstance(node, ast.Import):
            for a in node.names:
                if a.name == "importlib" and a.asname:
                    loaders.add(a.asname + ".import_module")
                elif a.name == "subprocess":
                    subproc_modules.add(a.asname or a.name)
                elif a.name == "os":
                    os_modules.add(a.asname or a.name)
            walk_imports_and_calls.append(("import", node, None))
        elif isinstance(node, ast.ImportFrom):
            if node.module == "importlib":
                for a in node.names:
                    if a.name == "import_module":
                        loaders.add(a.asname or a.name)
            elif node.module in ("subprocess", "os"):
                for a in node.names:
                    if a.name == "*":
                        subproc_names.update({n: (m, n) for m, n in PY_CHILDREN if m == node.module})
                    else:
                        subproc_names[a.asname or a.name] = (node.module, a.name)
            walk_imports_and_calls.append(("from", node, None))
        elif isinstance(node, ast.Assign):
            for target in node.targets:
                if isinstance(target, ast.Name):
                    decls.setdefault(target.id, []).append(node.value)
                elif isinstance(target, ast.Subscript) and isinstance(target.value, ast.Name) and isinstance(target.slice, ast.Constant) and target.slice.value == "cwd":
                    cwd_names.add(target.value.id)
        elif isinstance(node, ast.AnnAssign) and node.value:
            target = node.target
            if isinstance(target, ast.Name):
                decls.setdefault(target.id, []).append(node.value)
            elif isinstance(target, ast.Subscript) and isinstance(target.value, ast.Name) and isinstance(target.slice, ast.Constant) and target.slice.value == "cwd":
                cwd_names.add(target.value.id)
        elif isinstance(node, ast.BinOp) and isinstance(node.op, ast.Div):
            path_exprs.append(("div", node))

    import_events = tuple(
        (kind, node)
        for kind, node, fname in walk_imports_and_calls
        if kind != "call" or fname in loaders
    )
    child_calls = []
    for node in walk_calls:
        func, module, name = node.func, None, None
        if isinstance(func, ast.Attribute) and isinstance(func.value, ast.Name):
            module = "subprocess" if func.value.id in subproc_modules else "os" if func.value.id in os_modules else None
            name = func.attr
        elif isinstance(func, ast.Name) and func.id in subproc_names:
            module, name = subproc_names[func.id]
        if (module, name) in PY_CHILDREN:
            child_calls.append((node, module, name))

    return PySummary(
        tuple(sys_path_added),
        pinned,
        import_events,
        decls,
        frozenset(cwd_names),
        tuple(path_exprs),
        tuple(child_calls),
    )


class PyValues:
    def __init__(self, rel, decls, cwd_names):
        self.here = os.path.dirname(rel)
        self.decls, self.busy, self.cwd_names = decls, set(), cwd_names
        self.cache = {}
        self._cycle = False

    def value(self, node):
        if isinstance(node, ast.Constant):
            return ("s", node.value, False) if isinstance(node.value, str) else None
        if isinstance(node, (ast.List, ast.Tuple)):
            return ("list", [self.value(e) for e in node.elts])
        if isinstance(node, ast.Name):
            if node.id == "__file__":
                return ("s", os.path.join(self.here, "?"), True)
            if node.id in self.cache:
                return self.cache[node.id]
            if node.id in self.busy:
                self._cycle = True
                return None
            decls = self.decls.get(node.id)
            if decls is None:
                return None
            saved_cycle = self._cycle
            self._cycle = False
            self.busy.add(node.id)
            found = [self.value(v) for v in decls]
            self.busy.discard(node.id)
            res = found[0] if all(f == found[0] for f in found) else None
            if not self._cycle:
                self.cache[node.id] = res
            self._cycle = saved_cycle or self._cycle
            return res
        if isinstance(node, ast.BoolOp) and isinstance(node.op, ast.Or):
            found = [self.value(v) for v in node.values]
            return next((v for v in found if v and v[1]), found[-1])
        if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Div):
            return joined(self.here, [self.value(node.left), self.value(node.right)])
        if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Add):
            left, right = self.value(node.left), self.value(node.right)
            if left and right and left[0] == right[0] == "list":
                return ("list", left[1] + right[1])
            if left and right and left[0] == right[0] == "s" and not right[2]:
                return ("s", left[1] + right[1], left[2])
            return None
        if isinstance(node, ast.Attribute) and node.attr == "parent":
            return self.parent(self.value(node.value))
        if isinstance(node, ast.Subscript) and isinstance(node.value, ast.Attribute) and node.value.attr == "parents":
            index = node.slice.value if isinstance(node.slice, ast.Constant) and isinstance(node.slice.value, int) else -1
            found = self.value(node.value.value)
            for _ in range(index + 1):
                found = self.parent(found)
            return found if index >= 0 else None
        if isinstance(node, ast.Call):
            if isinstance(node.func, ast.Attribute) and node.func.attr in ("resolve", "absolute") and not node.args:
                return self.value(node.func.value)
            func = dotted_name(node.func)
            if func in PY_VALUE_FUNCS:
                args = [self.value(a) for a in node.args]
                if func in ("str", "Path", "pathlib.Path", "os.fspath", "os.path.abspath", "os.path.realpath") and len(args) == 1:
                    return args[0]
                if func in PY_JOIN_FUNCS:
                    return joined(self.here, args)
                if func == "os.path.dirname" and len(args) == 1:
                    return self.parent(args[0])
        return None

    def parent(self, value):
        if not value or value[0] != "s":
            return None
        return ("s", os.path.dirname(value[1]) or ".", value[2])

    def may_move(self, expr):
        """Can **expr carry cwd=?"""
        if isinstance(expr, ast.Dict):
            return any(self.may_move(v) if k is None else isinstance(k, ast.Constant) and k.value == "cwd" for k, v in zip(expr.keys, expr.values))
        if isinstance(expr, ast.Call) and dotted_name(expr.func) == "dict":
            return any(k.arg == "cwd" for k in expr.keywords)
        if isinstance(expr, ast.Name):
            if expr.id in self.cwd_names:
                return True
            if expr.id in self.busy:
                return False
            self.busy.add(expr.id)
            found = any(self.may_move(v) for v in self.decls.get(expr.id, ()))
            self.busy.discard(expr.id)
            return found
        return False


GLOB_TILDE_RE = re.compile(r"[*?~]")
LITERAL_DEFAULT_RE = re.compile(r"^\$\{[A-Za-z_]\w*:-([A-Za-z][\w.-]*)\}$")
ASSIGN_RE = re.compile(r"^([A-Za-z_]\w*)\+?=(.*)$", re.S)
_ANCHOR_SRC = r"(?:\$0|\$\{0\}|\$\{BASH_SOURCE\[0\]\}|\$BASH_SOURCE|\$\{BASH_SOURCE\[0\]:-\$0\}|\$\{BASH_SOURCE:-\$0\})"
_ANCHOR_QUIET = r"(?:\s+2>/dev/null)?"
ANCHOR_HERE_RES = (
    re.compile(r'^"?\$\((?:CDPATH=(?:\x27\x27|"")? )?cd(?: --)? "\$\(dirname (?:-- )?"' + _ANCHOR_SRC + r'"\)"' + _ANCHOR_QUIET + r" && pwd(?: -P)?\)\"?$"),
    re.compile(r'^"?\$\(dirname (?:-- )?"?' + _ANCHOR_SRC + r'"?\)"?$'),
    re.compile(r'^"?\$\{(?:0|BASH_SOURCE\[0\])%/\*\}"?$'),
)
ANCHOR_TOP_RE = re.compile(r'^"?\$\(git rev-parse --show-toplevel' + _ANCHOR_QUIET + r'\)"?$')
ANCHOR_SELF_DEFAULT_RE = re.compile(r'^"?\$\{([A-Za-z_]\w*):-([\w./-]+)\}"?$')
ANCHOR_REF_RE = re.compile(r'^"?\$\{?([A-Za-z_]\w*)\}?((?:/[\w.-]+)+)"?$')
DEFAULT_VAL_RE = re.compile(r"^[A-Za-z][\w.-]*\Z")
ASSIGN_PREFIX_RE = re.compile(r"^[A-Za-z_]\w*\+?=")
ASSIGN_PREFIX_IDX_RE = re.compile(r"^[A-Za-z_]\w*(\[.*?\])?\+?=", re.S)
ENV_ASSIGN_RE = re.compile(r"^[A-Za-z_]\w*=")
ENV_SHORT_C_RE = re.compile(r"^-[i0v]*C(.*)$", re.S)
ENV_LONG_C_RE = re.compile(r"^--c(?:h(?:d(?:i(?:r)?)?)?)?(?:=(.*))?$", re.S)
NODE_OPTIONS_RE = re.compile(r"^NODE_OPTIONS\+?=")
JS_ATTACHED_EVAL_RE = re.compile(r"^(?:--eval|--print|-e|-p)=(.*)$", re.S)
SHELL_NOEXEC_RE = re.compile(r"^-[a-z]*n[a-z]*$")
SHELL_C_FLAG_RE = re.compile(r"^-[a-z]*c$")
TELEMETRY_CI_RE = re.compile(r"telemetry", re.I)
_CP_MODULE = r"""['"`](?:node:)?child_process['"`]"""
_CP_LOADER = r"(?:=\s*(?:await\s+)?(?:require|import)\s*\(\s*|from\s+)"
JS_CP_MODULE_RE = re.compile(r"(?:\b(?:const|let|var)\s+|\bimport\s+\*\s+as\s+|\bimport\s+)([\w$]+)\s*" + _CP_LOADER + _CP_MODULE)
JS_CP_DESTRUCT_RE = re.compile(r"\{([^}]*)\}\s*" + _CP_LOADER + _CP_MODULE)
JS_AS_COLON_RE = re.compile(r"\s+as\s+|:")
JS_DESTRUCT_VAR_RE = re.compile(r"\{([^}]*)\}\s*=\s*([\w$]+)\b")
JS_CP_PROMISIFY_RE = re.compile(r"\b(?:const|let|var)\s+([\w$]+)\s*=\s*(?:(?:util\.)?promisify\(\s*)?(?:([\w$]+)\.)?([\w$]+)\b")
PY_COMMENT_RE = re.compile(r"(?m)^\s*#.*$")


class Closure:
    def __init__(self):
        # soft: reached only through a computed child. Such a file is checked for
        # telemetry, but its own unresolved words are not required to be classified.
        self.lenient = False
        self.soft = set()
        self.dirs = {}
        self.queue = []
        self.entered = set()
        self.chains = {}
        self.defaults = {}
        self.moved = set()
        self.scope = ()
        self.traps = []
        self.chdir = None
        self._chdir_info = {}

    def add(self, rel, parent=None):
        dirs = {os.path.dirname(rel)} | self.dirs.get(parent, set())
        if parent is not None and self.chdir not in (None, UNKNOWN_DIR):
            dirs |= set(self.cwd_dirs(parent))
        if parent is not None and (self.chdir == UNKNOWN_DIR or self.has_moved(parent)):
            self.enter_moved(rel)
        upgrade = rel in self.soft and not self.lenient
        if upgrade:
            self.soft.discard(rel)
        elif rel not in self.dirs and self.lenient:
            self.soft.add(rel)
        if rel in self.dirs and dirs <= self.dirs[rel] and not upgrade:
            return
        self.dirs.setdefault(rel, set()).update(dirs)
        self.chains[rel] = self.chains.get(parent, []) + [rel]
        real = os.path.relpath(os.path.realpath(os.path.join(root, rel)), REAL_ROOT)
        if real.startswith("scripts/telemetry/"):
            report("TELEMETRY-GATE-ISOLATION %s resolves under scripts/telemetry/ (chain %s)" % (rel, " -> ".join(self.chains[rel])))
        if rel not in self.queue:
            self.queue.append(rel)

    def fail(self, rel, line, what):
        if self.lenient:
            return
        report("TELEMETRY-GATE-UNCLASSIFIED %s:%d %s (chain %s)" % (rel, line, what, " -> ".join(self.chains[rel])))

    def exception(self, rel, line, text, why):
        text = squash(text)
        if len(text) > 160:
            text = "%s ... sha256:%s" % (text[:100], hashlib.sha256(text.encode()).hexdigest()[:16])
        if (rel, text) in edges:
            for target in edges[(rel, text)]:
                if exists(target):
                    self.add(target, rel)
                else:
                    self.fail(rel, line, "row target %s is missing or untracked: %s" % (target, text))
            return edges[(rel, text)]
        self.fail(rel, line, "%s: %s" % (why, text))
        return []

    def search_dirs(self, rel):
        return sorted(self.dirs[rel] - {""}) + [""]

    def cwd_dirs(self, rel):
        dirs = self.search_dirs(rel)
        if self.chdir in (None, UNKNOWN_DIR):
            return dirs
        rooted, path = self.chdir
        return [os.path.normpath(path)] if rooted else [os.path.normpath(os.path.join(d, path)) for d in dirs]

    def cwd_unknown(self, rel):
        if self.chdir == UNKNOWN_DIR:
            return True
        return not (self.chdir and self.chdir[0]) and self.has_moved(rel)

    def set_chdir(self, rel, word, anchors):
        cur = self.chdir
        value = None if word is None else word.literal
        if word is None or cur == UNKNOWN_DIR:
            self.chdir = UNKNOWN_DIR
        elif value is not None and os.path.isabs(value):
            under = os.path.relpath(os.path.normpath(value), root)
            self.chdir = UNKNOWN_DIR if under.startswith("..") or GLOB_TILDE_RE.search(value) else (True, under)
        elif value is not None:
            if GLOB_TILDE_RE.search(value):
                self.chdir = UNKNOWN_DIR
            elif cur is None:
                self.chdir = (False, os.path.normpath(value))
            else:
                self.chdir = (cur[0], os.path.normpath(os.path.join(cur[1], value)))
        else:
            parts = [p for p in word.parts if not (p[0] == "lit" and p[1] == "")]
            name = parts[0][1] if parts and parts[0][0] == "var" else None
            rest = "".join(p[1] for p in parts[1:]) if all(p[0] == "lit" for p in parts[1:]) else None
            if name in anchors and rest is not None and (not rest or rest.startswith("/")):
                self.chdir = (True, os.path.normpath(anchors[name] + rest))
            else:
                self.chdir = UNKNOWN_DIR

    def edge(self, rel, line, text, path, suffixes=("",), dirs=None):
        dirs = self.search_dirs(rel) if dirs is None else dirs
        if len(suffixes) > 1 and any(os.path.isfile(os.path.join(root, d, path, "package.json")) for d in dirs):
            return self.exception(rel, line, text, "package directory preload")
        found = [os.path.normpath(os.path.join(d, path + suffix)) for d in dirs for suffix in suffixes]
        found = [candidate for candidate in found if exists(candidate)]
        for candidate in found:
            self.add(candidate, rel)
        if not found:
            return self.exception(rel, line, text, "missing or untracked target")
        return found

    def literal_default_of(self, rel, word):
        if len(word.parts) == 2 and word.parts[0] == ("lit", ""):
            part = word.parts[1]
        elif len(word.parts) == 1:
            part = word.parts[0]
        else:
            return None
        if part[0] == "var":
            value = self.defaults.get(rel, {}).get(part[1])
        else:
            m = LITERAL_DEFAULT_RE.match(part[1] or "") if part[0] == "other" else None
            value = m[1] if m else None
        return value

    def _anchors_and_defaults(self, rel, parser):
        here = os.path.dirname(rel) or "."
        cached = parser._anchors.get(here)
        if cached is not None:
            return cached
        assigns = {}
        for command in parser.commands:
            words = command.words
            if not words:
                continue
            start = 1 if words[0].raw in DECL_CMDS else 0
            for idx in range(start, len(words)):
                raw = words[idx].raw
                if "=" in raw:
                    m = ASSIGN_RE.match(raw)
                    if m:
                        assigns.setdefault(m[1], []).append(m[2])
                        continue
                if not raw.startswith("-"):
                    break
        resolved = {}
        pending = []
        new_defaults = {}
        for name, values in assigns.items():
            const_val = None
            refs = []
            anchor_ok = True
            def_val = None
            def_ok = True
            for value in values:
                if "$" not in value:
                    anchor_ok = False
                    def_ok = False
                    break
                if any(p.match(value) for p in ANCHOR_HERE_RES):
                    def_ok = False
                    if const_val is None:
                        const_val = here
                    elif const_val != here:
                        anchor_ok = False
                        break
                    continue
                if ANCHOR_TOP_RE.match(value):
                    def_ok = False
                    if const_val is None:
                        const_val = "."
                    elif const_val != ".":
                        anchor_ok = False
                        break
                    continue
                m = ANCHOR_SELF_DEFAULT_RE.match(value)
                if m and m[1] == name:
                    raw_def = m[2]
                    val = os.path.normpath(raw_def)
                    if const_val is None:
                        const_val = val
                    elif const_val != val:
                        anchor_ok = False
                        def_ok = False
                        break
                    if def_ok:
                        if DEFAULT_VAL_RE.match(raw_def):
                            if def_val is None:
                                def_val = raw_def
                            elif def_val != raw_def:
                                def_ok = False
                        else:
                            def_ok = False
                    continue
                def_ok = False
                m = ANCHOR_REF_RE.match(value)
                if m:
                    refs.append((m[1], m[2]))
                else:
                    anchor_ok = False
                    break
            if def_ok and def_val is not None:
                new_defaults[name] = def_val
            if anchor_ok and (const_val is not None or refs):
                pending.append((name, const_val, refs))
        for _ in range(4):
            if not pending:
                break
            next_pending = []
            changed = False
            for item in pending:
                name, const_val, refs = item
                if not refs:
                    resolved[name] = const_val
                    changed = True
                    continue
                val = const_val
                ok = True
                for ref_name, suffix in refs:
                    base = resolved.get(ref_name)
                    if base is None:
                        ok = False
                        break
                    cand = os.path.normpath(base + suffix)
                    if val is None:
                        val = cand
                    elif val != cand:
                        ok = False
                        break
                if ok:
                    resolved[name] = val
                    changed = True
                else:
                    next_pending.append(item)
            if not changed:
                break
            pending = next_pending
        res = (resolved, new_defaults)
        parser._anchors[here] = res
        return res

    def anchors(self, rel, parser):
        resolved, new_defaults = self._anchors_and_defaults(rel, parser)
        if new_defaults:
            self.defaults.setdefault(rel, {}).update(new_defaults)
        return resolved

    def resolve_word(self, rel, word, anchors, bind):
        literal = word.literal
        if literal is not None:
            return literal if literal and not os.path.isabs(literal) and not GLOB_TILDE_RE.search(literal) else None
        parts = [p for p in word.parts if not (p[0] == "lit" and p[1] == "")]
        if not parts or parts[0][0] != "var" or any(p[0] != "lit" for p in parts[1:]):
            return None
        name, rest = parts[0][1], "".join(p[1] for p in parts[1:])
        if name in bind and not rest:
            return bind[name][0]
        if name in anchors and rest.startswith("/"):
            return "./" + os.path.relpath(os.path.join(root, anchors[name] + rest), os.path.join(root, os.path.dirname(rel)))
        return None

    def cwd_relative(self, word, bind):
        if word.literal is not None:
            return True
        parts = [p for p in word.parts if not (p[0] == "lit" and p[1] == "")]
        return len(parts) == 1 and parts[0][0] == "var" and bind.get(parts[0][1], ("", False))[1]

    def shell(self, rel, source, base, full, anchors, bind):
        parser = shell_parse(source)
        if anchors is None:
            anchors = self.anchors(rel, parser)
        if bind and any(self.moves_positionals(command) for command in parser.commands):
            bind = {}
        outer, traps, self.traps = self.scope, self.traps, []
        for command in parser.commands:
            self.scope = outer + command.scope
            self.command(rel, source, base, full, anchors, bind, command)
        for scope, code, offset in self.traps:
            self.scope = scope
            self.shell(rel, code, offset, full, anchors, bind)
        self.scope, self.traps = outer, traps
        return parser.comments

    def moves_positionals(self, command):
        words = command.words
        idx = 0
        n_words = len(words)
        while idx < n_words and (words[idx].literal in ("command", "builtin") or ("=" in words[idx].raw and ASSIGN_PREFIX_RE.match(words[idx].raw))):
            idx += 1
        if idx >= n_words or words[idx].literal not in ("set", "shift"):
            return False
        if words[idx].literal == "shift":
            return True
        args = iter(words[idx + 1 :])
        for word in args:
            flag = word.literal
            if flag is None or flag in ("-", "--") or not flag.startswith(("-", "+")):
                return True
            if flag.endswith("o"):
                next(args, None)
        return False

    def command(self, rel, source, base, full, anchors, bind, command):
        outer = self.chdir
        try:
            self.command_words(rel, source, base, full, anchors, bind, command)
        finally:
            self.chdir = outer

    def command_words(self, rel, source, base, full, anchors, bind, command):
        words = command.words

        def line(w):
            return line_of(full, base + w.start)

        for w in words:
            if w.has_indirect:
                for part in w.parts:
                    if part[0] == "indirect":
                        self.exception(rel, line(w), part[1], "indirect expansion")
        def options(w):
            if w.raw.startswith("NODE_OPTIONS"):
                self.node_options(rel, line(w), source[w.start : w.end], w, anchors, bind)

        idx = 0
        n_words = len(words)
        while idx < n_words and "=" in words[idx].raw and ASSIGN_PREFIX_IDX_RE.match(words[idx].raw):
            options(words[idx])
            idx += 1
        if idx < n_words and words[idx].raw in DECL_CMDS:
            for j in range(idx + 1, n_words):
                options(words[j])
            return
        if idx:
            words = words[idx:]
        while words:
            name = words[0].literal
            if name in WRAPPER_CMDS:
                rest = words[1:]
                if name == "command" and rest and (rest[0].literal or "").startswith(("-v", "-V")):
                    return
                def dashed(w):
                    return w.literal.startswith("-") if w.literal is not None else name == "env" and leading_literal(w).startswith("-")

                while rest and (dashed(rest[0]) or ("=" in rest[0].raw and ENV_ASSIGN_RE.match(rest[0].raw))):
                    options(rest[0])
                    takes = rest[0].literal in WRAPPER_VALUE_FLAGS
                    if name == "env":
                        flag = leading_literal(rest[0])
                        short = ENV_SHORT_C_RE.match(flag)
                        long_ = ENV_LONG_C_RE.match(flag)
                        match = short or long_
                        if match and rest[0].literal is None:
                            self.chdir = UNKNOWN_DIR
                            takes = False
                        elif match and match[1]:
                            attached = Word(rest[0].start)
                            attached.parts, attached.raw, attached.end = [("lit", match[1])], match[1], rest[0].end
                            self.set_chdir(rel, attached, anchors)
                            takes = False
                        elif match and (long_ and "=" in flag):
                            self.chdir = UNKNOWN_DIR
                            takes = False
                        elif match:
                            self.set_chdir(rel, rest[1] if len(rest) > 1 else None, anchors)
                            takes = True
                        elif rest[0].literal is None and flag.startswith("-"):
                            self.chdir = UNKNOWN_DIR
                    rest = rest[2 if takes else 1 :]
                if name == "timeout" and rest:
                    rest = rest[1:]
                words = rest
                continue
            break
        if not words:
            return
        first = words[0]
        name = first.literal
        if name in ("cd", "pushd"):
            self.moved.add((rel, self.scope))
        if name is None:
            default_name = self.literal_default_of(rel, first)
            if default_name:
                name = default_name
                literal = Word(first.start)
                literal.end, literal.raw, literal.parts = first.end, first.raw, [("lit", name)]
                words = [literal] + list(words[1:])
        base_name = (name or "").rsplit("/", 1)[-1]
        if name == "eval":
            self.exception(rel, line(first), source[first.start : words[-1].end], "eval")
        elif name in ("source", "."):
            if len(words) < 2:
                self.fail(rel, line(first), "source without a word")
                return
            sourced = self.file_edge(rel, line(first), source[first.start : words[1].end], words[1], anchors, bind)
            if any(self.changes_directory(target, self.search_dirs(rel), set()) for target in sourced):
                self.moved.add((rel, self.scope))
        elif base_name in INTERPRETERS and (name == base_name or name.startswith(("/bin/", "/usr/"))):
            self.interpreter(rel, source, base, full, anchors, bind, command, words, line)
        elif name == "trap":
            args = [w for w in words[1:] if not (w.literal or "").startswith("-") or w.literal == "-"]
            if len(args) >= 2:
                code = args[0].literal
                if code is None:
                    self.exception(rel, line(first), source[first.start : args[0].end], "non-literal trap")
                elif code != "-":
                    self.traps.append((self.scope, code, base + args[0].start))
        elif name is None:
            self.exception(rel, line(first), first.raw, "variable or substitution in command position")
            for target in words[1:]:
                self.script_arg(rel, line(first), target, anchors, bind)
        elif "/" in name and not name.startswith(("/bin/", "/usr/", "/sbin/")):
            self.exception(rel, line(first), first.raw, "path in command position")
        if base_name not in INTERPRETERS:
            for k in range(1, len(words) - 1):
                if words[k].literal in INTERPRETERS:
                    target = words[k + 1]
                    if any(p[0] == "var" for p in target.parts) or (target.literal or "").endswith(SCRIPT_SUFFIX):
                        self.file_edge(rel, line(first), source[words[k].start : target.end], target, anchors, bind)

    def changes_directory(self, rel, dirs, seen):
        if rel in seen or not exists(rel):
            return False
        seen.add(rel)
        info = self._chdir_info.get(rel)
        if info is None:
            try:
                parser = shell_parse(read(rel))
            except (ParseError, UnicodeDecodeError, OSError, RecursionError):
                self._chdir_info[rel] = (True, (), None)
                return True
            anchors, new_defaults = self._anchors_and_defaults(rel, parser)
            if new_defaults:
                self.defaults.setdefault(rel, {}).update(new_defaults)
            entries = []
            for command in parser.commands:
                if command.scope:
                    continue
                words = command.words
                idx = 0
                n_words = len(words)
                while idx < n_words and (words[idx].literal in ("command", "builtin") or ("=" in words[idx].raw and ASSIGN_PREFIX_RE.match(words[idx].raw))):
                    idx += 1
                if idx >= n_words:
                    continue
                head = words[idx].literal
                if head in ("cd", "pushd"):
                    entries.append(("cd", None))
                    break
                if head in ("source", ".") and idx + 1 < n_words:
                    path = self.resolve_word(rel, words[idx + 1], anchors, {})
                    if path is None:
                        text = squash("%s %s" % (words[idx].raw, words[idx + 1].raw))
                        entries.append(("edges", tuple(edges.get((rel, text), ()))))
                    else:
                        entries.append(("path", path))
            info = (False, tuple(entries), new_defaults)
            self._chdir_info[rel] = info
        else:
            if info[0]:
                return True
            if info[2]:
                self.defaults.setdefault(rel, {}).update(info[2])
        dirs = [os.path.dirname(rel)] + dirs
        for kind, arg in info[1]:
            if kind == "cd":
                return True
            targets = arg if kind == "edges" else [os.path.normpath(os.path.join(d, arg)) for d in dirs]
            if any(self.changes_directory(target, dirs, seen) for target in targets):
                return True
        return False

    def enter_moved(self, rel):
        if rel not in self.entered:
            self.entered.add(rel)
            self.moved.add((rel, ()))
            if rel in self.dirs and rel not in self.queue:
                self.queue.append(rel)

    def has_moved(self, rel):
        if not self.moved:
            return False
        return any((rel, self.scope[:k]) in self.moved for k in range(len(self.scope) + 1))

    def script_arg(self, rel, line, word, anchors, bind):
        tail = ""
        for part in word.parts:
            tail = tail + part[1] if part[0] == "lit" else ""
        named = tail.endswith(SCRIPT_SUFFIX)
        if named:
            self.file_edge(rel, line, word.raw, word, anchors, bind)

    def file_edge(self, rel, line, text, word, anchors, bind, suffixes=("",)):
        path = self.resolve_word(rel, word, anchors, bind)
        if path is None:
            return self.exception(rel, line, text, "unresolved word")
        dirs = None
        if self.cwd_relative(word, bind):
            if self.cwd_unknown(rel):
                return self.exception(rel, line, text, "relative path after a directory change")
            if self.chdir is not None:
                dirs = self.cwd_dirs(rel)
        return self.edge(rel, line, squash(text), path, suffixes, dirs)

    def node_options(self, rel, line, text, word, anchors, bind):
        if not NODE_OPTIONS_RE.match(word.raw):
            return
        if word.literal is None:
            self.exception(rel, line, text, "non-literal NODE_OPTIONS")
            return
        flags = iter(shlex.split(word.literal.partition("=")[2]))
        for flag in flags:
            option, joined, value = flag.partition("=")
            if option in PRELOAD_FLAGS:
                value = value if joined else next(flags, "")
                preload = Word(word.start)
                preload.parts, preload.raw, preload.end = [("lit", value)], value, word.end
                self.preload(rel, line, text, preload, anchors, bind)

    def preload(self, rel, line, text, word, anchors, bind):
        if word.literal is not None and not word.literal.startswith((".", "/", "file:")):
            return
        if (word.literal or "").startswith("file:"):
            self.exception(rel, line, text, "file URL preload")
        else:
            self.file_edge(rel, line, text, word, anchors, bind, ("", ".js", ".cjs", "/index.js", "/index.cjs"))

    def interpreter(self, rel, source, base, full, anchors, bind, command, words, line):
        interp = words[0].literal.rsplit("/", 1)[-1]
        args = words[1:]
        shell = interp in ("bash", "sh")
        python = interp.startswith("python")
        k = 0
        evaluated = False
        while k < len(args):
            flag = args[k].literal
            if flag is None or not flag.startswith("-") or flag == "-":
                break
            attached = None if shell or python else JS_ATTACHED_EVAL_RE.match(flag)
            if attached:
                self.inline(rel, line(words[0]), attached[1], "js")
                evaluated = True
                k += 1
                continue
            if not shell and flag in ("--version", "--help", "-h", "-V" if python else "-v"):
                return
            if shell and SHELL_NOEXEC_RE.match(flag):
                return
            code_flag = (shell and SHELL_C_FLAG_RE.match(flag)) or (python and flag == "-c") or (not shell and not python and flag in ("-e", "-p", "--eval", "--print"))
            if code_flag:
                if k + 1 >= len(args) or args[k + 1].literal is None:
                    end = args[k + 1].end if k + 1 < len(args) else args[k].end
                    self.exception(rel, line(words[0]), source[words[0].start : end], "non-literal inline code")
                    return
                code = args[k + 1].literal
                if shell:
                    extra = args[k + 2 :]
                    bound = {}
                    for number, w in enumerate(extra[1:], 1):
                        value = self.resolve_word(rel, w, anchors, bind)
                        if value is not None:
                            bound[str(number)] = (value, self.cwd_relative(w, bind))
                    outer = self.scope
                    self.scope = outer + (("code", base + args[k + 1].start),)
                    self.shell(rel, code, base + args[k + 1].start, full, anchors, bound)
                    self.scope = outer
                else:
                    self.inline(rel, line(words[0]), code, "py" if python else "js")
                if shell or python:
                    return
                evaluated = True
                k += 2
                continue
            if python and flag == "-m":
                module = args[k + 1].literal if k + 1 < len(args) else None
                stem = (module or "").replace(".", "/")
                elsewhere = (self.chdir is not None or self.has_moved(rel)) and stem.split("/")[0] not in STDLIB_MODULES
                if module is None or elsewhere or exists(stem + ".py") or exists(stem + "/__main__.py"):
                    self.exception(rel, line(words[0]), source[words[0].start : args[-1].end], "python module")
                return
            if not shell and not python:
                option, joined, value = flag.partition("=")
                if option in PRELOAD_FLAGS:
                    preload = None
                    if joined:
                        preload = Word(args[k].start)
                        preload.parts, preload.raw, preload.end = [("lit", value)], value, args[k].end
                    elif k + 1 < len(args):
                        preload = args[k + 1]
                    if preload is not None:
                        self.preload(rel, line(words[0]), source[words[0].start : preload.end], preload, anchors, bind)
            k += 2 if flag in ("-o", "-W", "-X") + PRELOAD_FLAGS else 1
        rest = args[k:]
        if evaluated and not (rest and (rest[0].literal or "").endswith(SCRIPT_SUFFIX)):
            return
        if interp == "bun" and rest and rest[0].literal in ("run", "test"):
            rest = rest[1:]
        if not rest or rest[0].literal == "-":
            if command.heredocs and command.stdin in ("<<", "<<-"):
                for body, _, offset in command.heredocs:
                    if shell:
                        self.shell(rel, body, offset, full, anchors, bind)
                    else:
                        self.inline(rel, line_of(full, base + offset), body, "py" if python else "js")
            else:
                self.exception(rel, line(words[0]), source[words[0].start : words[-1].end], "interpreter reads code the lint cannot see")
            return
        self.file_edge(rel, line(words[0]), source[words[0].start : rest[0].end], rest[0], anchors, bind)

    def child_command(self, rel, line, text, moved=False):
        code = "\n" * (line - 1) + text
        outer = self.chdir
        if moved:
            self.chdir = UNKNOWN_DIR
        try:
            self.shell(rel, code, 0, code, None, {})
        except (ParseError, ValueError, RecursionError) as error:
            self.fail(rel, line, "unparseable subprocess command: %s" % error)
        finally:
            self.chdir = outer

    def child_dynamic(self, rel, line, call):
        if TELEMETRY_CI_RE.search(call):
            self.exception(rel, line, call, "non-literal subprocess command")

    def segmented(self, rel, line, parts):
        if telemetry_join(parts):
            report("TELEMETRY-GATE-ISOLATION %s:%d (chain %s)" % (rel, line, " -> ".join(self.chains[rel])))

    def constant_argv(self, rel, values):
        """argv from constant values; repo-anchored script paths become edges."""
        argv = []
        for value in values:
            if value is None or value[0] != "s":
                argv.append(None)
            elif value[2]:
                if value[1].endswith(SCRIPT_SUFFIX) and exists(value[1]):
                    outer, self.lenient = self.lenient, True
                    self.add(value[1], rel)
                    self.lenient = outer
                argv.append(None)
            else:
                argv.append(value[1])
        return argv

    def body_edges(self, rel, line, argv, moved):
        """Literal targets of a `bash -c` body whose later arguments are dynamic."""
        for k, word in enumerate(argv):
            if word is None:
                return
            if word.rsplit("/", 1)[-1] not in ("bash", "sh"):
                continue
            for j in range(k + 1, len(argv) - 1):
                if argv[j] is None or not argv[j].startswith("-"):
                    return
                if SHELL_C_FLAG_RE.match(argv[j]) and argv[j + 1] is not None:
                    outer, self.lenient = self.lenient, not moved
                    try:
                        self.child_command(rel, line, argv[j + 1], moved)
                    finally:
                        self.lenient = outer
                    return

    def child_argv(self, rel, line, argv, call, as_shell=False, moved=False):
        if None in argv:
            self.body_edges(rel, line, argv, moved)
            known = argv[: argv.index(None)]
            self.child_dynamic(rel, line, call)
            if not any(w.endswith(SCRIPT_SUFFIX) for w in known):
                return
            argv = known
        self.child_command(rel, line, " ".join(argv if as_shell else map(shlex.quote, argv)), moved)

    def javascript_children(self, rel, source, tokens, values, line):
        modules = set(JS_CP_MODULE_RE.findall(source))
        names = {}
        for group in JS_CP_DESTRUCT_RE.findall(source):
            for part in group.split(","):
                bits = [b.strip() for b in JS_AS_COLON_RE.split(part.strip())]
                if bits[0] in CHILD_FUNCTIONS:
                    names[bits[-1]] = bits[0]
        if modules:
            if any(name.endswith("$") for name in modules):
                for name in list(modules):
                    for group in re.findall(r"\{([^}]*)\}\s*=\s*" + re.escape(name) + r"\b", source):
                        for part in group.split(","):
                            bits = [b.strip() for b in part.split(":")]
                            if bits[0] in CHILD_FUNCTIONS:
                                names[bits[-1]] = bits[0]
            else:
                for group, var_name in JS_DESTRUCT_VAR_RE.findall(source):
                    if var_name in modules or any(var_name.startswith(name + "$") for name in modules):
                        for part in group.split(","):
                            bits = [b.strip() for b in part.split(":")]
                            if bits[0] in CHILD_FUNCTIONS:
                                names[bits[-1]] = bits[0]
        for alias, qualifier, target in JS_CP_PROMISIFY_RE.findall(source):
            if qualifier in modules and target in CHILD_FUNCTIONS:
                names[alias] = target
            elif not qualifier and target in names:
                names[alias] = names[target]

        n_tokens = len(tokens)

        def kind(i):
            return tokens[i][0] if 0 <= i < n_tokens else ""

        def value(i):
            return tokens[i][1] if 0 <= i < n_tokens else ""

        def split(toks, i):
            depth, parts, current = 0, [], []
            while i < len(toks):
                tk, v, _ = toks[i]
                if tk == "punct" and v in ("(", "[", "{"):
                    depth += 1
                    if depth == 1:
                        i += 1
                        continue
                elif tk == "punct" and v in (")", "]", "}"):
                    depth -= 1
                    if depth == 0:
                        break
                elif tk == "punct" and v == "," and depth == 1:
                    parts.append(current)
                    current = []
                    i += 1
                    continue
                current.append(toks[i])
                i += 1
            if current:
                parts.append(current)
            return parts

        def scalar(toks):
            if len(toks) == 1 and toks[0][0] == "str":
                return toks[0][1]
            if len(toks) == 3 and toks[0][1] == "process" and toks[1][1] == "." and toks[2][1] == "execPath":
                return "node"
            return None

        def cwd_option(toks):
            for i in range(len(toks) - 2):
                if toks[i][1] == "cwd" and toks[i + 1][1] == ":":
                    inherited = toks[i + 2][0] == "id" and toks[i + 2][1] in ("undefined", "null") and (i + 3 >= len(toks) or toks[i + 3][1] in (",", "}"))
                    if not inherited:
                        return True
            return False

        def shell_option(toks):
            return any(a[1] == "shell" and b[1] == ":" and c[1] != "false" for a, b, c in zip(toks, toks[1:], toks[2:]))

        for k, (tk, v, off) in enumerate(tokens):
            if tk != "id" or (v not in CHILD_FUNCTIONS and v not in names):
                continue
            if value(k + 1) != "(" or value(k - 1) == "function":
                continue
            function = None
            if value(k - 1) == ".":
                direct = value(k - 2) == ")" and kind(k - 3) == "str" and value(k - 3).replace("node:", "") == "child_process" and value(k - 5) == "require"
                if v in CHILD_FUNCTIONS and ((kind(k - 2) == "id" and value(k - 2) in modules) or direct):
                    function = v
            elif v in names:
                function = names[v]
            if function is None:
                continue
            at = line or line_of(source, off)
            args = split(tokens, k + 1)
            end = k + 1
            depth = 0
            while end < n_tokens:
                if tokens[end][0] == "punct" and tokens[end][1] in ("(", "[", "{"):
                    depth += 1
                elif tokens[end][0] == "punct" and tokens[end][1] in (")", "]", "}"):
                    depth -= 1
                    if depth == 0:
                        break
                end += 1
            call = squash(source[off : (tokens[end][2] + 1 if end < n_tokens else len(source))])
            if not args:
                self.exception(rel, at, call, "subprocess without a command")
                continue
            moved = any(cwd_option(a) or values.may_move(a) for a in args[1:])

            def evaluate(toks):
                found = scalar(toks)
                return ("s", found, False) if found is not None else values.evaluate(toks)

            # The telemetry-text refusal reads the arguments as written. Folding guesses
            # past unknown operands and reassignments, so it only adds child edges.
            written = [args[0]]
            if function not in ("exec", "execSync") and len(args) > 1 and args[1] and args[1][0][1] != "{":
                written += split(args[1], 0) if args[1][0][1] == "[" else [args[1]]
            if any(scalar(toks) is None for toks in written):
                self.child_dynamic(rel, at, call)

            if function in ("exec", "execSync"):
                code = self.constant_argv(rel, [evaluate(args[0])])[0]
                if code is not None:
                    self.child_command(rel, at, code, moved)
                continue
            command = self.constant_argv(rel, [evaluate(args[0])])[0]
            items = []
            if len(args) > 1 and args[1] and args[1][0][1] == "[":
                items = self.constant_argv(rel, [evaluate(e) for e in split(args[1], 0)])
            elif len(args) > 1 and args[1] and args[1][0][1] != "{":
                found = evaluate(args[1])
                if found and found[0] == "list":
                    items = self.constant_argv(rel, found[1])
                elif not (len(args[1]) == 1 and values.object_name(args[1][0][1])):
                    items = [None]
            argv = (["node", command] if function == "fork" else [command]) + items
            self.child_argv(rel, at, argv, call, any(shell_option(a) for a in args[1:]) and function != "fork", moved)

    def python_children(self, rel, summary, values, line):
        if not summary.child_calls:
            return

        def scalar(expr):
            if isinstance(expr, ast.Constant) and isinstance(expr.value, str):
                return expr.value
            if dotted_name(expr) == "sys.executable":
                return "python3"
            return None

        def written(expr):
            """Is the argument literal as written? PyValues ignores scope, so a name is not."""
            if isinstance(expr, (ast.List, ast.Tuple)):
                return all(scalar(e) is not None for e in expr.elts)
            if isinstance(expr, ast.BinOp) and isinstance(expr.op, ast.Add):
                return written(expr.left) and written(expr.right)
            return scalar(expr) is not None

        def sequence(expr):
            if isinstance(expr, ast.BinOp) and isinstance(expr.op, ast.Add):
                text = values.value(expr)
                if text and text[0] == "s":
                    return self.constant_argv(rel, [text])
                return sequence(expr.left) + sequence(expr.right)
            if isinstance(expr, (ast.List, ast.Tuple)):
                out = []
                for e in expr.elts:
                    text = scalar(e)
                    out += [text] if text is not None else self.constant_argv(rel, [values.value(e)])
                return out
            text = scalar(expr)
            if text is not None:
                return [text]
            found = values.value(expr)
            return self.constant_argv(rel, found[1] if found and found[0] == "list" else [found])

        for node, module, name in summary.child_calls:
            at = line or node.lineno
            moved = any(k.arg == "cwd" and not (isinstance(k.value, ast.Constant) and k.value.value is None)
                        or k.arg is None and values.may_move(k.value) for k in node.keywords)
            if name in OS_EXEC:
                if len(node.args) < 2:
                    self.child_dynamic(rel, at, ast.unparse(node))
                    continue
                items = sequence(node.args[1])[1:] if name.startswith("execv") else [sequence(a)[0] for a in node.args[2:]]
                self.child_argv(rel, at, sequence(node.args[0])[:1] + items, ast.unparse(node), moved=moved)
                continue
            first = node.args[0] if node.args else next((k.value for k in node.keywords if k.arg in ("args", "cmd", "command")), None)
            if first is None:
                self.exception(rel, at, ast.unparse(node), "subprocess without a command")
                continue
            shell = module == "os" or name in ("getoutput", "getstatusoutput") or any(
                k.arg == "shell" and not (isinstance(k.value, ast.Constant) and not k.value.value) for k in node.keywords)
            # As in javascript_children: a folded value only adds a child edge.
            if (scalar(first) is None) if shell else not written(first):
                self.child_dynamic(rel, at, ast.unparse(node))
            items = sequence(first)
            if shell:
                # With shell=True the first element of a list is the command text.
                if items and items[0] is not None:
                    self.child_command(rel, at, items[0], moved)
            else:
                self.child_argv(rel, at, items, ast.unparse(node), moved=moved)

    def inline(self, rel, line, code, kind):
        try:
            if kind == "py":
                self.python(rel, code, line)
            else:
                self.javascript(rel, code, line)
        except (ParseError, SyntaxError, ValueError) as error:
            self.fail(rel, line, "unparseable inline %s: %s" % (kind, error))

    def python(self, rel, source, line=None):
        summary = py_parse_summary(source)
        here = os.path.dirname(rel)
        inline = line is not None
        search = (self.cwd_dirs(rel) if inline else [here]) + list(summary.sys_path_added)
        pinned = summary.pinned
        for kind, node in summary.import_events:
            names, dirs = [], search
            if kind == "call":
                value = node.args[0] if node.args else None
                if isinstance(value, ast.Constant) and isinstance(value.value, str) and not value.value.startswith("."):
                    names = [value.value]
                else:
                    self.exception(rel, line or node.lineno, ast.unparse(node), "non-literal or relative dynamic import")
            elif kind == "import":
                names = [a.name for a in node.names]
            elif kind == "from":
                prefix = node.module + "." if node.module else ""
                names = ([node.module] if node.module else []) + [prefix + a.name for a in node.names]
                if node.level:
                    base = here
                    for _ in range(node.level - 1):
                        base = os.path.dirname(base)
                    dirs = [base]
            if inline and not pinned and self.cwd_unknown(rel) and any(name.split(".")[0] not in STDLIB_MODULES for name in names):
                self.exception(rel, line, ast.unparse(node), "import after a directory change")
                continue
            for name in names:
                parts = name.split(".")
                if pinned and not inline and parts[0] not in STDLIB_MODULES and not any(
                        exists(os.path.normpath(os.path.join(d, parts[0]) + tail)) for d in dirs for tail in (".py", "/__init__.py")):
                    self.exception(rel, node.lineno, ast.unparse(node), "import after a computed sys.path entry")
                    break
                for d in dirs:
                    packages = [os.path.join(d, *parts[:i], "__init__.py") for i in range(1, len(parts) + 1)]
                    for candidate in [os.path.join(d, *parts) + ".py"] + packages:
                        norm_cand = os.path.normpath(candidate)
                        if exists(norm_cand):
                            self.add(norm_cand, rel)
                for candidate in ["/".join(parts) + ".py", "/".join(parts) + "/__init__.py"]:
                    if here and exists(candidate) and candidate not in self.dirs:
                        self.fail(rel, line or node.lineno, "import resolves to a tracked file outside the search path: %s" % name)
        if summary.path_exprs or summary.child_calls:
            values = PyValues(rel, summary.decls, summary.cwd_names)
            for kind, node in summary.path_exprs:
                if kind == "div":
                    parts, left = [], node
                    while isinstance(left, ast.BinOp) and isinstance(left.op, ast.Div):
                        parts.insert(0, values.value(left.right))
                        left = left.left
                    parts.insert(0, values.value(left))
                else:
                    parts = [values.value(a) for a in node.args]
                self.segmented(rel, line or node.lineno, parts)
            self.python_children(rel, summary, values, line)

    def javascript(self, rel, source, line=None):
        tokens, comments = js_tokens(source)
        for form, spec, _, off in js_imports(tokens):
            at = line or line_of(source, off)
            if form == "load()":
                continue
            if spec is None:
                text = squash(source[off:].split("\n", 1)[0])
                self.exception(rel, at, text, "non-literal " + form)
                continue
            if spec.lower().startswith("file:"):
                self.exception(rel, at, "%s %s" % (form, spec), "file URL import")
                continue
            if not spec.startswith((".", "/")):
                continue
            inline = line is not None
            if inline and spec.startswith(".") and self.cwd_unknown(rel):
                self.exception(rel, at, "%s %s" % (form, spec), "relative import after a directory change")
                continue

            targets, why = [], None
            for base in self.cwd_dirs(rel) if inline else [os.path.dirname(rel)]:
                stem = os.path.normpath(os.path.join(base, spec))
                if on_disk(stem):
                    found = [stem]
                elif on_disk(stem + "/package.json"):
                    why = "package directory import"
                    break
                else:
                    tries = [stem + e for e in JS_EXT] + [stem + "/index" + e for e in JS_EXT]
                    if stem.endswith(".js"):
                        tries += [stem[:-3] + ".ts", stem[:-3] + ".tsx"]
                    found = [candidate for candidate in tries if on_disk(candidate)]
                    if not found or form == "require()":
                        found += [c for c in (stem + ".json", stem + ".node", stem + "/index.json", stem + "/index.node") if on_disk(c)]
                if len(found) > 1:
                    why = "ambiguous import target"
                    break
                if found and not exists(found[0]):
                    why = "missing or untracked target"
                    break
                targets += found
            if why or not targets:
                self.exception(rel, at, "%s %s" % (form, spec), why or "missing or untracked target")
            else:
                for target in targets:
                    self.add(target, rel)
        values = None
        n_tokens = len(tokens)
        for k, (tk, v, off) in enumerate(tokens):
            if tk == "id" and v in ("join", "resolve") and k + 1 < n_tokens and tokens[k + 1][1] == "(":
                if values is None:
                    values = JsValues(rel, tokens)
                parts = values.group(k + 1)[0]
                if telemetry_join(parts):
                    report("TELEMETRY-GATE-ISOLATION %s:%d (chain %s)" % (rel, line or line_of(source, off), " -> ".join(self.chains[rel])))
        if "child_process" in source:
            if values is None:
                values = JsValues(rel, tokens)
            self.javascript_children(rel, source, tokens, values, line)
        return comments

    def run(self):
        for gate in ROOTS:
            if exists(gate):
                self.add(gate)
            else:
                report("TELEMETRY-GATE-UNCLASSIFIED %s missing gate root" % gate)
        while self.queue:
            rel = self.queue.pop(0)
            self.moved = {m for m in self.moved if m[0] != rel}
            if rel in self.entered:
                self.moved.add((rel, ()))
            self.lenient = rel in self.soft
            try:
                source = read(rel)
                if rel.endswith(JS_EXT):
                    clean = strip(source, self.javascript(rel, source))
                elif rel.endswith(".py"):
                    self.python(rel, source)
                    clean = PY_COMMENT_RE.sub("", source)
                elif rel.endswith(".json"):
                    clean = source
                elif rel.endswith((".sh", ".bash")) or source.startswith(("#!/usr/bin/env bash", "#!/bin/bash", "#!/bin/sh")):
                    clean = strip(source, self.shell(rel, source, 0, source, None, {}))
                else:
                    self.fail(rel, 1, "unknown file type")
                    clean = source
            except (ParseError, SyntaxError, ValueError, OSError, RecursionError) as error:
                self.fail(rel, 1, "parse failure: %s" % error)
                continue
            m = GATE_RE.search(clean)
            if m:
                number = clean.count("\n", 0, m.start()) + 1
                report("TELEMETRY-GATE-ISOLATION %s:%d (chain %s)" % (rel, number, " -> ".join(self.chains[rel])))


if mode_closure == "1":
    closure = Closure()
    closure.run()

sys.exit(1 if failed else 0)
PYTHON
}

has_re() { grep -qE -- "$1" <<<"$text"; }

while IFS= read -r rel; do
    [ -z "$rel" ] || [ -r "$root/$rel" ] || { echo "check-state-db-writes: cannot read $rel" >&2; exit 2; }
done <<EOF
$targets
EOF
matching=""
if [ -n "$targets" ]; then
    matching="$(cd "$root" && printf '%s\n' "$targets" | tr '\n' '\0' |
        xargs -0 sh -c "grep -lE -e \"\$0\" -- \"\$@\"; [ \$? -le 1 ]" "$NAME_RE|$TELEMETRY_API_RE|$GATE_RE")" ||
        { echo "check-state-db-writes: cannot search the targets" >&2; exit 2; }
fi

while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    case "${rel##*/}" in
        ready-check.sh|go.sh|go-gate.sh|merge-on-green.sh)
            if grep -nE "$GATE_RE" "$root/$rel" >/dev/null; then
                echo "TELEMETRY-GATE-ISOLATION $rel:$(grep -nE "$GATE_RE" "$root/$rel" | head -1 | cut -d: -f1)"
                rc=1
            fi ;;
    esac
    case "$rel" in
        scripts/telemetry/*) ;;
        *)
            if grep -qE "$TELEMETRY_RE|$TELEMETRY_API_RE" "$root/$rel"; then
                if ! hits="$(db_opens "$rel" TELEMETRY-DB-WRITE "$TELEMETRY_RE")"; then
                    echo "TELEMETRY-DB-WRITE scan failed: $rel" >&2; rc=1
                elif [ -n "$hits" ]; then printf '%s\n' "$hits"; rc=1; fi
            fi ;;
    esac
    case "$rel" in scripts/state/*) continue ;; esac
    state_hits=""
    while IFS= read -r hit; do
        n="${hit%%:*}"; text="${hit#*:}"
        form=""
        if has_re 'sqlite3[[:space:]]' && ! has_re '-readonly'; then
            form="sqlite3"
        elif has_re 'DatabaseSync[[:space:]]*\(' && ! has_re 'readOnly:[[:space:]]*true'; then
            form="DatabaseSync"
        elif has_re '(^|[^A-Za-z0-9_])Database[[:space:]]*\(' && ! has_re 'readonly:[[:space:]]*true'; then
            form="Database"
        elif has_re 'sqlite3\.connect[[:space:]]*\(' && ! has_re 'mode=ro'; then
            form="sqlite3.connect"
        fi
        if [ -n "$form" ]; then
            state_hits="$state_hits
STATE-DB-WRITE $rel:$n $form"
        fi
    done <<EOF
$(grep -nE "$NAME_RE" "$root/$rel" 2>/dev/null)
EOF
    if grep -qE "$NAME_RE" "$root/$rel" && case "$rel" in scripts/*/test-*|scripts/test-*) false ;; esac; then
        if ! hits="$(db_opens "$rel" STATE-DB-WRITE "$NAME_RE")"; then
            echo "STATE-DB-WRITE scan failed: $rel" >&2; rc=1
        else state_hits="$state_hits
$hits"; fi
    fi
    case "$state_hits" in *STATE-DB-WRITE*) rc=1; printf '%s\n' "$state_hits" | grep . | sort -u ;; esac
done <<EOF
$matching
EOF

closure=0
for gate in scripts/handover/chief-kit/ready-check.sh scripts/handover/chief-kit/go.sh \
    scripts/lib/go-gate.sh scripts/handover/merge-on-green.sh; do
    [ -f "$root/$gate" ] && closure=1
done
[ "$root" = "$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/../.." && pwd)" ] && closure=1
telemetry_closure "$closure" || rc=1

[ "$rc" -eq 0 ] && echo "state-db-writes: ok"
exit "$rc"
