#!/usr/bin/env python3
"""related-notes.py: find up to 14 vault notes that may be related to one clip (/triage-clips Phase 4).

Usage: related-notes.py <vault> <clip>

Builds a word index (BM25) of the vault's knowledge pages in memory and searches it with the
clip's title, tags and first lines. Starts no other program, opens no connection, changes nothing.
Searched: 30-Resources/ down to one folder below it, 60-Maps/*.md and the person pages 20-Areas/*.md.
Never read: a path that names something private, medical, archived or internal to Himmel, and a
folder in or below one with a .salus marker. Left out: a page with such a tag or a private:/sensitivity: key.
Prints one of:
  [[<note path without .md>]] <start of its text>   one line per note, likeliest first
  NONE                                              the search ran and found no note
  SEARCH-UNAVAILABLE: <reason>                      no search ran; use the tag and title index
Exit: 0 for all three, 2 for a wrong call.
"""

import math
import re
import sys
from collections import Counter
from pathlib import Path

FINDS = 14
PAGES = ("20-Areas/*.md", "30-Resources/*.md", "30-Resources/*/*.md", "60-Maps/*.md")
CLOSED = r"private|salus|health|medical|archive"
CLOSED_PATH = re.compile(rf"{CLOSED}|himmel|handover", re.I)
CLOSED_TAG = re.compile(CLOSED, re.I)
CLOSED_MARKS = (".salus", ".salus-profile")
CLOSED_KEY = re.compile(r"(?mi)^(?:private|sensitivity):(?![ \t]*[\"']?(?:false|no|none|public)\b)")
NO_KNOWLEDGE = re.compile(r"_?index|hot|log|home|readme|ground-truth|sources-trust-tiers|ai-x-follow-.*", re.I)
NO_TITLE = re.compile(r"[ \t\"']*(?:\w+ from [\w-]+\.[\w.-]+(?:/|[\"']?[ \t]*$)|post by @)", re.I)
OWN_SECTIONS = re.compile(
    r"^## (?:Related Notes|Promotion candidate|Why I Saved This|How I Can Use This|Action Items"
    r"|Author's comments|Best comments)[ \t]*\n.*?(?=^## |\Z)", re.S | re.M)
NO_PROSE = re.compile(r"<!--.*?-->|!?\[[^\]\n]*\]\([^)\n]*\)|\[\[[^\]\n]*\]\]|https?://\S+|@\w+", re.S)
STOP = set(
    "a about all an and are as at be but by can com did do does enriched for from fxtwitter get got had has have "
    "he here how http https if in into is it its just me more most my no not now of on one or our out post she so "
    "status text than that the their them then there these they this those to tweet up us using via vs was we were "
    "what when which who why will with would www you your".split())


def words(text):
    found = re.findall(r"[^\W_]+", text.lower())
    return [w[:-1] if len(w) > 4 and w.endswith("s") else w
            for w in found if len(w) > 1 and not w.isdigit() and w not in STOP]


def read_note(path):
    text = path.read_text(encoding="utf-8", errors="replace").lstrip("\ufeff")
    head = re.match(r"---[ \t]*\n(.*?)\n---[ \t]*(?:\n|\Z)", text, re.S)
    front = head[1] if head else ""
    block = re.search(r"(?m)^tags:(.*(?:\n[ \t]*- .*)*)", front)
    tags = re.findall(r"[^\s\[\],\"'#]+", re.sub(r"(?m)^[ \t]*- ", " ", block[1])) if block else []
    return front, tags, text[head.end():] if head else text


def page_paths(vault):
    for pattern in PAGES:
        for path in sorted(vault.glob(pattern)):
            rel = path.relative_to(vault).as_posix()
            if CLOSED_PATH.search(rel) or NO_KNOWLEDGE.fullmatch(path.stem) or re.search(r"[\[\]|#^\n]", rel):
                continue
            if path.resolve() != path or not path.is_file():
                continue
            if any((folder / mark).exists() for folder in path.parents for mark in CLOSED_MARKS):
                continue
            yield rel[:-3], path


def read_pages(vault):
    pages, starts = {}, {}
    for name, path in page_paths(vault):
        front, tags, body = read_note(path)
        if CLOSED_KEY.search(front) or any(CLOSED_TAG.search(t) for t in tags):
            continue
        prose = NO_PROSE.sub(" ", body[:12000])
        pages[name] = Counter(words(path.stem) * 6 + words(" ".join(tags).replace("-", " ")) * 3 + words(prose))
        starts[name] = " ".join(prose.split())[:350]
    return pages, starts


def search(pages, query):
    """The names of the pages that fit the query words, best first (BM25)."""
    query = {w: min(n, 3) for w, n in Counter(query).items()}
    mean = sum(sum(p.values()) for p in pages.values()) / len(pages) or 1
    weight = {}
    for w in query:
        having = sum(w in p for p in pages.values())
        weight[w] = math.log(1 + (len(pages) - having + 0.5) / (having + 0.5))
    score = {}
    for name, page in pages.items():
        length = 1.2 * (0.4 + 0.6 * sum(page.values()) / mean)
        score[name] = sum(n * weight[w] * page[w] * 2.2 / (page[w] + length) for w, n in query.items() if w in page)
    return sorted((name for name in score if score[name] > 0), key=lambda name: -score[name])


def clip_queries(clip):
    """Two queries: title and tags, and the same with the clip's first lines."""
    front, tags, body = read_note(clip)
    title = re.search(r"(?m)^title:(.*)$", front)
    title = title[1] if title else clip.stem
    subject = words("" if NO_TITLE.match(title) else title) * 2 + words(" ".join(tags).replace("-", " "))
    if re.search(r"(?m)^harvest_flag:[ \t]*[\"']?injection", front):
        return [subject]
    return [subject, subject + words(NO_PROSE.sub(" ", OWN_SECTIONS.sub("", body))[:1500])]


def related(vault, clip):
    pages, starts = read_pages(vault)
    if not pages:
        return ["SEARCH-UNAVAILABLE: no knowledge pages in 20-Areas, 30-Resources or 60-Maps"]
    ranked = [search(pages, query)[:FINDS] for query in clip_queries(clip)]
    names = [found[place] for place in range(FINDS) for found in ranked if place < len(found)]
    return [f"[[{name}]] {starts[name]}".rstrip() for name in dict.fromkeys(names)][:FINDS] or ["NONE"]


def main(argv):
    if len(argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    vault = Path(argv[0]).resolve()
    clip = (vault / argv[1]).resolve()
    if vault not in clip.parents:
        print(f"related-notes: the clip is not inside the vault: {clip}", file=sys.stderr)
        return 2
    if not clip.is_file():
        print(f"related-notes: no such clip: {clip}", file=sys.stderr)
        return 2
    print("\n".join(related(vault, clip)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
