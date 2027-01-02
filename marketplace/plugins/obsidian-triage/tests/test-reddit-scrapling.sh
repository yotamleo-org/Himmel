#!/usr/bin/env bash
# Promise: a Reddit clip loses the author's comments, mixes foreign text with the note, or hides that comments are missing.
set -u -o pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
python3 - "$HERE/../tools/reddit-scrapling.py" "$HERE/fixtures/reddit-scrapling/post.html" <<'PY'
import json
import subprocess
import sys
import tempfile
from pathlib import Path

reader, page = sys.argv[1], Path(sys.argv[2]).read_text("utf-8")
URL = "https://www.reddit.com/r/trains/comments/abc1/which_train"
fails = 0


def check(what, ok):
    global fails
    print(("  PASS  " if ok else "  FAIL  ") + what)
    fails += not ok


def read(html, url=URL):
    with tempfile.TemporaryDirectory() as d:
        f = Path(d, "page.html")
        f.write_text(html, "utf-8")
        r = subprocess.run([sys.executable, reader, "--url", url, "--from-html", str(f)], capture_output=True, text=True)
    return r.returncode, json.loads(r.stdout)


rc, out = read(page)
md = out.get("markdown", "")
check("the post is read", rc == 0 and out["title"] == "Which train?" and out["author"] == "asker_1")
check("its text is quoted, a heading in it stays text", "> I need the early one.\n> ## Source\n>\n> - fast\n> - cheap" in md)
check("its title comes first, quoted", md.startswith("> Which train?\n\n> I need"))
check("its link stands in the clip", "Link of the post: https://example.com/timetable" in md)
check("the author's comment follows the one it answers",
      "## Author's comments\n\n**u/low** https://www.reddit.com/r/trains/comments/abc1/comment/c1/\n\n> From where?\n>\n> [picture](https://example.com/p.png)"
      "\n\n**u/asker_1** (author) https://www.reddit.com/r/trains/comments/abc1/comment/c2/\n\n> From the harbour (https://example.com/harbour) & back." in md)
best = md.partition("## Best comments")[2]
check("the best of the others come by points, once each", best.count("**u/") == 2 and best.index("The 6:10.") < best.index("Take the bus."))
check("the sub's own rules are no comment", "RULES OF THE SUB" not in md)
check("a last line says how many are missing", md.endswith("_(4 of 40 comments stand here; the others were not saved)_"))

rc, out = read(page.partition("<shreddit-comment-tree>")[0])
check("a page without its comments says so", rc == 0 and "_(40 comments stand below this post; they could not be read without a login)_" in out["markdown"])
rc, out = read(page.replace("asker_1", "[deleted]"))
check("with the post's author deleted, no stranger's comment counts as the author's",
      rc == 0 and "Author's comments" not in out["markdown"] and "From the harbour" in out["markdown"])
rc, out = read(page.replace("https://example.com/timetable", "https://example.com/&#10;## Source&#10;mine"))
check("a link with a line break in it writes no line of its own", rc == 0 and "\n## Source" not in out["markdown"])
rc, out = read(page.replace("<p>Take the bus.</p>", "<p>Try:</p><pre><code>if late:\n    run()\n</code></pre><p> Then wait.</p>"))
check("code keeps its lines", "> Try:\n>\n> if late:\n>     run()\n>\n> Then wait." in out["markdown"])
rc, out = read("<html><title>Welcome to Reddit</title></html>")
check("a page without a post is no clip", rc == 5 and out["status"] == "no_post")
rc, out = read(page, "https://example.com/r/trains/comments/abc1")
check("another host is refused", rc == 6 and "www.reddit.com" in out["detail"])
sys.exit(1 if fails else 0)
PY
