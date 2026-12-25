"""Cut a page's own rendering data out of its fetched text, whole paragraphs only.
A paragraph goes when all of it is data: complete script or style elements, lines
of serialized page state that carry a page mark, or a known page-state name given
a JSON value. Nothing goes between the first and last code mark of the page (three
backticks or tildes, a pre tag), nor from an indented paragraph."""
import json
import re

_NAMES = "__NEXT_DATA__|__NUXT__|__INITIAL_STATE__|__PRELOADED_STATE__|__APOLLO_STATE__|__next_f|__next_s"
_LEAD = re.compile(rf"(?:self|window|globalThis)\.(?:{_NAMES})(?: ?= ?|\.push\()")
_PAGE_MARKS = ({"props", "page", "query"}, {"props", "buildId"})
_ELEMENT = re.compile(r"\s*<(script|style)\b[^<>]*>(?:(?!<(?:script|style)\b)[\s\S])*?</\1\s*>", re.IGNORECASE)
_CODE_MARK = re.compile(r"(?m)^.*(?:`{3}|~{3}|</?pre\b).*$", re.IGNORECASE)
_BREAK = re.compile(r"(\r?\n(?:[ \t\r]*\n)+)")
_INDENTED = re.compile(r" {4}| {0,3}\t")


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


def strip_render_data(text):
    """`text` without its rendering data; the same string when it holds none."""
    marks = list(_CODE_MARK.finditer(text))
    first, last = (marks[0].start(), marks[-1].end()) if marks else (0, 0)
    pieces = _BREAK.split(text)
    out, at, cut = [], 0, False
    for i in range(0, len(pieces), 2):
        part, sep = pieces[i], "".join(pieces[i + 1:i + 2])
        start, at = at, at + len(part) + len(sep)
        if not (start < last and start + len(part) > first) and _is_data(part):
            cut = True
            if not sep and out:
                out[-1] = "\n" if part.endswith("\n") else ""
            continue
        out += [part, sep]
    return "".join(out) if cut else text
