"""Cut a page's own rendering data out of its fetched text: script and style
elements, serialized page state, minified style rules. Only a whole block that
starts a line and reads as data to its end is cut; anything else, and anything
in a fenced, indented or <pre> code block, stays as it is."""
import bisect
import json
import re

LONG_LINE = 1000
SCAN_FACTOR = 32

_CLOSER = {"(": ")", "[": "]", "{": "}"}
_DQ = r'"[^"\\\n]*(?:\\.[^"\\\n]*)*"'
_SQ = r"'[^'\\\n]*(?:\\.[^'\\\n]*)*'"
_TICK = r"`[^`\\]*(?:\\[\s\S][^`\\]*)*`"
_COMMENT = r"/\*(?:[\s\S]*?\*/|[\s\S]*\Z)"
_JSON_TOKEN = re.compile(rf'{_DQ}|["(){{}}\[\]]')
_JS_TOKEN = re.compile(rf"{_DQ}|{_SQ}|{_TICK}|{_COMMENT}|//[^\n]*|[\"'`(){{}}\[\]]")
_CSS_TOKEN = re.compile(rf"{_DQ}|{_SQ}|{_COMMENT}|[\"'(){{}}\[\]]")

_FENCE = re.compile(r"[ \t]*(?:>[ \t]*)*(?:(?:[-*+]|\d+[.)])[ \t]+)*(`{3,}|~{3,})(.*)")
_QUOTE = re.compile(r"[ \t>]*")
_PRE_OPEN = re.compile(r"<pre\b", re.IGNORECASE)
_PRE_END = re.compile(r"<!--|-->|</pre\s*>", re.IGNORECASE)
_LINE_START = re.compile(r"(?m)^ {0,3}(?=\S)")
_SPACES = re.compile(r"[ \t]*")
_LINE_REST = re.compile(r"[ \t]*(?:\n|\Z)")
_INDENTED = re.compile(r"\n[ \t]*\n(?: {4}| {0,3}\t)[ \t]*\Z")
_BLANK_LINES = re.compile(r"(?:[ \t]*\n)*")

_TAG = re.compile(r"\\?<(script|style)\b[^<>]*>", re.IGNORECASE)
_AFTER_TAG = re.compile(r"[ \t]*(?:\n|\Z|\\?<[/a-zA-Z]|\{\s*\")")
_PROSE = re.compile(r"\s*(?:[A-Za-z',]+[ \t]+){4}")
_BROKEN = re.compile(r"<(?:script|style)\b|\n[ \t]*\n[ \t]*(?:[A-Za-z',]+[ \t]+){4}", re.IGNORECASE)
_CODE_IN = {"script": re.compile(r"[{}=]|\w\("), "style": re.compile(r"\{[^{}]*:")}

_JSON_START = re.compile(r'\{\s*"|\\?\[\s*\\?[\[{"\d]')
_NAME = r"(?:\\?_){2}[A-Za-z](?:\w|\\_)*"
_GLOBAL = rf"(?:self|window|globalThis)(?:\.{_NAME}|\\?\[[\"']{_NAME}[\"']\\?\])"
_ASSIGN = re.compile(
    rf"(?:(?:var|let|const)[ \t]+)?{_GLOBAL}(?P<eq>[ \t]*=[ \t]*)"
    rf"(?=\\?\[|[{{(\"'`!]|JSON\.parse\(|function\b|{_GLOBAL})"
    r"|(?:\\?_){2}[A-Z](?:\w|\\_)*(?P<eq2>[ \t]*=[ \t]*)(?=[{(]|\\?\[)")
_STREAM = re.compile(
    rf"\({_GLOBAL}[ \t]*=[ \t]*{_GLOBAL}[ \t]*\\?\|\\?\|[ \t]*\\?\[\\?\]\)\.push(?=\()"
    rf"|{_GLOBAL}\.push(?=\()"
    r"|\$R[A-Z](?:=function\b|(?=\(\"))"
    r"|requestAnimationFrame(?=\(function\(\)\{\$R)")
_IIFE = re.compile(r"[;!]?\(?(?:async[ \t]*)?(?:function\b[ \t]*[\w$]*\(|\([\w$, ]*\)[ \t]*=>[ \t]*\{)")
_PLAIN = re.compile(r"[^\n;(){}\[\]\"'`]*")
_STRING = re.compile(rf"{_DQ}|{_SQ}|{_TICK}")
_GOES_ON = re.compile(r"\.[A-Za-z_$]|\\?[(\[]|[ \t]*(?:[;{=\n]|\Z|\\?\|\\?\||&&|[,?+](?=\S))")

_CSS_SKIP = re.compile(rf"(?:\s+|{_COMMENT}|@(?:import|charset|namespace|layer)\b[^;{{}}\n]*;)*")
_CSS_HEAD = re.compile(r"(?:[^{};\n]|(?<=,)\n){1,2000}(?=\{)")
_CSS_AT = re.compile(
    r"@(?:-\w+-)?(?:media|supports|font-face|keyframes|layer|container|property|page|counter-style|starting-style)\b")
_CSS_BODY = re.compile(r"\s*(?:(?:\\?-|\\?_|\w)(?:[\w-]|\\_)*\s*:|[.&@:#>*]|/\*|\Z)")
_CSS_ELEMENTS = (
    "a abbr address article aside audio b blockquote body br button canvas caption cite code col colgroup "
    "dd del details dfn dialog div dl dt em embed fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 "
    "header hgroup hr html i iframe img input ins kbd label legend li link main mark menu meter nav object "
    "ol optgroup option output p picture pre progress q s samp search section select small source span "
    "strong sub summary sup svg path table tbody td template textarea tfoot th thead time tr u ul var video")
_CSS_PART = re.compile(
    rf"(?:[>+~]|\\?[*]|(?:{'|'.join(_CSS_ELEMENTS.split())})(?![\w-])|(?=[.#:&\[\\]))"
    r"(?:$|[.#:&\[\\>+~)*].*)", re.IGNORECASE)
_CSS_CUSTOM = re.compile(r"[a-z]+-[a-z-]+(?:[.:#\[>)].*)?")


def _balanced(text, pos, token):
    """(end, True) just past the bracket that closes text[pos], or (where the scan broke off, False)."""
    stack = []
    for m in token.finditer(text, pos):
        t = m.group()
        if t in _CLOSER:
            stack.append(_CLOSER[t])
        elif len(t) == 1:
            if not stack or stack.pop() != t:
                return m.end(), False
            if not stack:
                return m.end(), True
    return len(text), False


def _json_state(text, pos):
    if not _JSON_START.match(text, pos):
        return pos, False
    end, ok = _balanced(text, pos + (text[pos] == "\\"), _JSON_TOKEN)
    if not ok:
        return end, False
    raw = text[pos:end]
    long_line = max(map(len, raw.split("\n"))) >= LONG_LINE
    if "\n" in raw and not long_line:
        return end, False
    plain = re.sub(r"\\(.)", lambda m: m[0] if m[1] in '"\\/bfnrtu' else m[1], raw)
    try:
        value = json.loads(plain, strict=False)
    except (ValueError, RecursionError):
        return end, False
    keys = set(value) if isinstance(value, dict) else set()
    return end, {"props", "page", "query"} <= keys or {"props", "buildId"} <= keys


def _statement_end(text, pos):
    while True:
        pos = _PLAIN.match(text, pos).end()
        c = text[pos:pos + 1]
        if c in ("", "\n"):
            return pos, True
        if c == ";":
            return pos + 1, True
        if c in _CLOSER:
            pos, ok = _balanced(text, pos, _JS_TOKEN)
            if not ok:
                return pos, False
        else:
            m = _STRING.match(text, pos)
            if not m:
                return pos, False
            pos = m.end()
        if not _GOES_ON.match(text, pos):
            return pos, True


def _script_statement(text, pos):
    m = _ASSIGN.match(text, pos)
    if m:
        end, ok = _statement_end(text, m.end())
        spaced = (m.group("eq") or m.group("eq2")) != "="
        return end, ok and (not spaced or end - pos >= 80)
    m = _STREAM.match(text, pos)
    if m:
        return _statement_end(text, m.end())
    if _IIFE.match(text, pos):
        end, ok = _statement_end(text, pos + (text[pos] == ";"))
        raw = text[pos:end]
        return end, ok and len(raw) >= 200 and "\n" not in raw and "{" in raw and raw.rstrip(";").endswith(")")
    return pos, False


def _css_selector(head, glued):
    if head.startswith("@"):
        return bool(_CSS_AT.match(head))
    parts = re.sub(r"\[[^\]\n]*\]", "[]", head).replace(",", " ").split()
    return bool(parts) and all(_CSS_PART.match(p) or (glued and _CSS_CUSTOM.fullmatch(p)) for p in parts)


def _css_run(text, pos):
    end, minified = pos, 0
    while True:
        start = _CSS_SKIP.match(text, end).end()
        if end > pos and _INDENTED.search(text, end, start):
            break
        head = _CSS_HEAD.match(text, start)
        if not head or not _css_selector(head.group().strip(), end > pos and start == end):
            break
        stop, ok = _balanced(text, head.end(), _CSS_TOKEN)
        if not ok:
            return stop, False
        body = text[head.end() + 1:stop - 1]
        if not _CSS_BODY.match(body):
            break
        if body and not body[0].isspace():
            minified += 3 if len(body) >= 300 else 1
        end = stop
    return (end, True) if minified >= 3 else (start, False)


def _tag_block(text, pos):
    m = _TAG.match(text, pos)
    if not m:
        return pos, False
    name = m.group(1).lower()
    close = re.compile(rf"\\?</{name}\s*>", re.IGNORECASE).search(text, m.end())
    if not close:
        return len(text), False
    inner = text[m.end():close.start()]
    return close.end(), bool(_CODE_IN[name].search(inner) and not _PROSE.match(inner) and not _BROKEN.search(inner)
                             and _AFTER_TAG.match(text, close.end()))


def code_spans(text):
    """The (start, end) of every fenced block and <pre> element, in order. Whichever
    opens first holds the other: a fence line in a <pre> and a <pre> in a fence are text."""
    spans, fence, depth, indent, pre, comment, start, pos = [], None, 0, 0, False, False, 0, 0
    for line in text.split("\n"):
        after = min(pos + len(line) + 1, len(text))
        m = None if pre else _FENCE.match(line)
        if fence:
            if (m and m.group(1).startswith(fence) and not m.group(2).strip()
                    and _QUOTE.fullmatch(line, 0, m.start(1)) and line[:m.start(1)].count(">") == depth
                    and m.start(1) <= indent + 3):
                spans.append((start, after))
                fence = None
        elif m and not (m.group(1)[0] == "`" and "`" in m.group(2)):
            fence, start, depth, indent = m.group(1), pos, line[:m.start(1)].count(">"), m.start(1)
        else:
            at = 0
            while tag := (_PRE_END if pre else _PRE_OPEN).search(line, at):
                at = tag.end()
                if pre and (comment or tag.group() == "<!--"):
                    comment = tag.group() != "-->"
                elif tag.group() != "-->":
                    if pre:
                        spans.append((start, pos + tag.end()))
                    else:
                        start = pos + tag.start()
                    pre = not pre
        pos = after
    if fence or pre:
        spans.append((start, len(text)))
    return spans


def strip_render_data(text):
    """`text` without its rendering data; the same string when it holds none."""
    spans = code_spans(text)
    starts = [a for a, _ in spans]
    budget = SCAN_FACTOR * len(text)

    def touches_code(a, b):
        i = bisect.bisect_left(starts, b)
        return i > 0 and spans[i - 1][1] > a

    out, before, kept_to, pos = [], "", 0, 0
    while budget > 0:
        line = _LINE_START.search(text, pos)
        if not line:
            break
        begin = at = line.end()
        while at < len(text) and budget > 0 and not touches_code(at, at + 1):
            for find in (_tag_block, _json_state, _script_statement, _css_run):
                end, ok = find(text, at)
                if ok and not touches_code(at, end):
                    break
                budget -= end - at
            else:
                break
            at = _SPACES.match(text, end).end()
        if at > begin:
            out.append(text[kept_to:line.start()])
            before = (before + out[-1])[-2:]
            rest = _LINE_REST.match(text, at)
            if rest:
                at = rest.end()
                if before in ("", "\n\n"):
                    at = _BLANK_LINES.match(text, at).end()
                kept_to = pos = at
                continue
            kept_to = at
        nl = text.find("\n", at)
        if nl < 0:
            break
        pos = nl + 1
    return "".join(out) + text[kept_to:] if out else text
