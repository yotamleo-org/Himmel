#!/usr/bin/env python3
"""related-notes.py: name up to three vault notes related to one clip (/triage-clips Phase 4).

Usage: related-notes.py <vault> <clip>

Searches the local notes index (qmd collection "luna") with the words of the
clip's title and tags, never its body. Changes nothing in the vault. Prints one of:
  [[<note path without .md>]]        one line per note, best first
  NONE                               the search ran and found no fitting note
  SEARCH-UNAVAILABLE: <reason>       no search ran; use the tag and title index
Exit: 0 for all three, 2 for a wrong call.
"""

import json
import os
import re
import subprocess
import sys
from pathlib import Path

LINKS = 3
MIN_SCORE = "0.35"
NOT_NOTES = {"Clippings", "sessions", "handovers", "_Templates", "graphify-out"}


def query_words(text, fallback):
    head = re.match(r"---\r?\n(.*?)\r?\n---", text, re.S)
    front = head[1] if head else ""
    title = re.search(r"(?m)^title:[ \t]*(\S.*)$", front)
    tags = re.search(r"(?m)^tags:(.*(?:\r?\n[ \t]*- .*)*)", front)
    words = re.findall(r"[^\W_]+", f"{title[1] if title else fallback} {tags[1] if tags else ''}")
    return " ".join(dict.fromkeys(w for w in words if not re.fullmatch(r"\d{5,}", w)))[:300]


def search_script():
    roots = [Path(__file__).resolve().parents[4]]
    if os.environ.get("HIMMEL_REPO"):
        roots.append(Path(os.environ["HIMMEL_REPO"]))
    return next((s for r in roots if (s := r / "scripts/lib/qmd-bounded.sh").is_file()), None)


def related(vault, clip):
    script = search_script()
    if not script:
        return ["SEARCH-UNAVAILABLE: no himmel checkout found; set HIMMEL_REPO to it"]
    words = query_words(clip.read_text(encoding="utf-8", errors="replace"), clip.stem)
    if not words:
        return ["NONE"]
    run = subprocess.run(
        ["bash", str(script), "query", "-c", "luna", "-n", "60", "--candidate-limit", "120",
         "--min-score", MIN_SCORE, "--format", "json", words],
        stdin=subprocess.DEVNULL, capture_output=True, text=True, check=False,
        env={**os.environ, "QMD_TIMEOUT_SECS": "60"})
    if run.returncode == 75:
        return ["SEARCH-UNAVAILABLE: the notes index is busy"]
    try:
        hits = json.loads(run.stdout) if run.returncode == 0 else None
    except ValueError:
        hits = None
    if not isinstance(hits, list):
        return [f"SEARCH-UNAVAILABLE: the notes search ended with {run.returncode} and no result list"]
    links = []
    for hit in hits:
        rel = hit["file"].removeprefix("qmd://luna/")
        if rel.split("/")[0] in NOT_NOTES or not rel.endswith(".md"):
            continue
        if re.search(r"[\[\]|#^]", rel) or not (vault / rel).is_file():
            continue
        link = f"[[{rel[:-3]}]]"
        if link not in links:
            links.append(link)
    return links[:LINKS] or ["NONE"]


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
