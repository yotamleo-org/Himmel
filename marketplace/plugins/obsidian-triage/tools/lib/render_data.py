"""Cut a page's own rendering data out of its fetched text, whole paragraphs only.
A paragraph goes when all of it is data: complete script or style elements, lines
of serialized page state that carry a page mark, or a known page-state name given
a JSON value. A docs site's data dump goes too, when it is the page's last
line: JSON objects only, the first with docsConfig and deployment. From the end
of a paragraph of prose only page state goes. Nothing goes between the first and last code mark of the page (three
backticks or tildes, a pre tag), after a lone one, after the last when the
fence lines are odd in number, or from an indented paragraph."""
import json
import re

_NAMES = "__NEXT_DATA__|__NUXT__|__INITIAL_STATE__|__PRELOADED_STATE__|__APOLLO_STATE__|__next_f|__next_s"
_LEAD = re.compile(rf"(?:self|window|globalThis)\.(?:{_NAMES})(?: ?= ?|\.push\()")
_PAGE_MARKS = ({"props", "page", "query"}, {"props", "buildId"})
_ELEMENT = re.compile(r"\s*<(script|style)\b[^<>]*>(?:(?!<(?:script|style)\b)[\s\S])*?</\1\s*>", re.IGNORECASE)
_CODE_MARK = re.compile(r"(?m)^.*(?:`{3}|~{3}|</?pre\b).*$", re.IGNORECASE)
_BREAK = re.compile(r"(\r?\n(?:[ \t\r]*\n)+)")
_FENCE_RUN = re.compile(r"`{3,}|~{3,}")
_PRE_TAG = re.compile(r"</?pre\b")
_QUOTE = re.compile(r"(?: {0,3}> ?)*")
_ITEM = re.compile(r"(?:[-*+]|\d{1,9}[.)]) {1,4}(?=\S)")
_TAGGED_STATE = re.compile(r"\s*<script\b[^<>]*>([^<]*)</script\s*>\s*", re.IGNORECASE)
_INDENTED = re.compile(r" {4}| {0,3}\t")
_MARKDOWN_ESCAPE = re.compile(r"\\(.)")


def _state_line(line):
    line = line.strip().replace("\\_", "_")
    lead = _LEAD.match(line)
    rest = line[lead.end():] if lead else line
    if rest[:1] not in ("{", "["):
        return False
    try:
        value, end = json.JSONDecoder(strict=False).raw_decode(rest)
    except (ValueError, RecursionError):
        return False
    if lead:
        return rest[end:] in ((")", ");") if lead.group().endswith("(") else ("", ";"))
    return end == len(rest) and isinstance(value, dict) and any(marks <= set(value) for marks in _PAGE_MARKS)


def _elements(text):
    pos = 0
    while element := _ELEMENT.match(text, pos):
        pos = element.end()
    return pos > 0 and not text[pos:].strip()


def _is_data(part):
    if not part.strip() or _INDENTED.match(part.lstrip("\r\n")):
        return False
    return _elements(part) or all(_state_line(line) or _elements(line) for line in part.split("\n") if line.strip())


def _is_site_dump(line):
    if line[:1] != "{" or "\n" in line:
        return False
    plain = _MARKDOWN_ESCAPE.sub(lambda m: m[0] if m[1] in '"\\/bfnrtu' else m[1], line)
    decoder, values, pos = json.JSONDecoder(strict=False), [], 0
    while pos < len(plain):
        if plain[pos] != "{":
            return False
        try:
            value, pos = decoder.raw_decode(plain, pos)
        except (ValueError, RecursionError):
            return False
        values.append(value)
    return {"docsConfig", "deployment"} <= set(values[0])


_ENDS_PROSE = re.compile(r"\s*(?:#{1,6}(?:\s|$)|([-*_])(?:\s*\1){2,}$)")
_HARVESTED = re.compile(r"(?m)^## Harvested content[ \t]*\n<!-- harvest-clips [^\n]* via [^\n]* \(.*\) -->[ \t]*\n")
_SOURCE = re.compile(r"(?m)^## Source(?:[ \t]+#+)?[ \t]*$")
_FOOT_LINK = re.compile(r"\s*(?:\[[^\]\n]*\]\(<?((?:[^()\s>]|\([^()\s>]*\))+)>?\)|<?(https?://[^\s>]+)>?)[ \t]*(?:\n|$)")
_COMMENTED_MARK = re.compile(r"<!--(?:(?!-->)[\s\S])*?(?:`{3}|~{3}|</?pre\b)", re.IGNORECASE)


def _generated_foot(after, urls):
    link = _FOOT_LINK.match(after)
    return bool(link) and (link[1] or link[2]).rstrip("/") in {u.rstrip("/") for u in urls if u}


def fetched_span(body, source=""):
    """Where the fetched text of a stored note starts and ends, as
    `(start, end, "")`. `(start, len(body), why)` when an end is not certain,
    None when the note has no harvested section."""
    heads = list(_HARVESTED.finditer(body))
    if not heads:
        return None
    start = heads[0].end()
    rest = body[start:]
    urls = [source] + re.findall(r"\((https?://.*)\) -->", heads[0].group())
    feet = [m for m in _SOURCE.finditer(rest) if not _left_open(rest[:m.start()])]
    ends = [m.start() for m in feet if len(feet) == 1 and _generated_foot(rest[m.end():], urls)]
    why = ""
    if len(heads) > 1:
        why = "more than one harvested heading"
    elif _left_open(body[:heads[0].start()]):
        why = "a code block is open above the harvested heading"
    elif len(ends) != 1:
        why = "no single ## Source link to the clip's own address ends the fetched text"
    elif _COMMENTED_MARK.search(rest[:ends[0]]):
        why = "a code mark inside a comment"
    return start, len(body) if why else start + ends[0], why


def _left_open(text):
    """True when a code block is still open at the end of `text`. A fence opens
    at most three spaces right of the text or list item it stands in, and ends
    with a bare fence of its kind, as long, as deeply quoted and no further in."""
    fence, in_pre, items, quotes, prose = None, False, [], 0, False
    for line in text.lower().split("\n"):
        line = line.expandtabs(4).rstrip()
        if in_pre:
            in_pre = (_PRE_TAG.findall(line) or ["<pre"])[-1] == "<pre"
            continue
        if not line:
            prose = False
            continue
        quote = _QUOTE.match(line)[0]
        line, depth = line[len(quote):], quote.count(">")
        indent = len(line) - len(line.lstrip())
        if fence:
            mark, quoted, item = fence
            if depth == quoted and indent <= item + 3 and line.strip().startswith(mark) and not line.strip().strip(mark[0]):
                fence = None
            continue
        if depth != quotes:
            items, quotes = [], depth
        if not prose or _ENDS_PROSE.match(line):
            items, prose = [i for i in items if i <= indent], False
        while (item := _ITEM.match(line, indent)) and indent - max([i for i in items if i <= indent], default=0) <= 3:
            items, indent = [i for i in items if i <= indent] + [item.end()], item.end()
        base = max([i for i in items if i <= indent], default=0)
        if indent - base > 3:
            continue
        runs = _FENCE_RUN.findall(line)
        ticks = line.startswith("```", indent) and "`" not in line.strip().lstrip("`")
        prose = not _ENDS_PROSE.match(line)
        if len(runs) % 2 or ticks or line.startswith("~~~", indent):
            prose = False
            fence = (runs[0] if line.startswith(runs[0], indent) else runs[-1], depth, base)
        elif tags := _PRE_TAG.findall(line):
            if tags[0] == "</pre":
                return True
            in_pre, prose = tags[-1] == "<pre", False
    return bool(fence) or in_pre


def _without_state_tail(part):
    """A paragraph of prose without the page state glued to its end."""
    text = part.rstrip()
    lines = text.split("\n")
    end = len(lines)
    while end > 1 and not _INDENTED.match(lines[end - 1]) and _is_state(lines[end - 1]):
        end -= 1
    if end == len(lines):
        return part
    return "\n".join(lines[:end]).removesuffix("\r") + part[len(text):]


def _is_state(line):
    tagged = _TAGGED_STATE.fullmatch(line)
    return _state_line(tagged[1] if tagged else line)


def strip_render_data(text):
    """`text` without its rendering data; the same string when it holds none."""
    marks = list(_CODE_MARK.finditer(text))
    unclosed = _left_open(text)
    first, last = (marks[0].start(), len(text) if unclosed else marks[-1].end()) if marks else (0, 0)
    pieces = _BREAK.split(text)
    out, at, cut = [], 0, False
    body_end = len(text.rstrip())
    for i in range(0, len(pieces), 2):
        part, sep = pieces[i], "".join(pieces[i + 1:i + 2])
        start, at = at, at + len(part) + len(sep)
        dump = not unclosed and start + len(part) >= body_end and _is_site_dump(part.strip("\r\n").rstrip())
        if not (start < last and start + len(part) > first):
            if dump or _is_data(part):
                cut = True
                continue
            prose = _without_state_tail(part)
            cut, part = cut or prose != part, prose
        out += [part, sep]
    return "".join(out) if cut else text
