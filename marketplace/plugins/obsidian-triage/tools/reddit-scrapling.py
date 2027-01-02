#!/usr/bin/env python3
"""reddit-scrapling.py - a public Reddit post with its comments, no login.

Sibling of yt-scrapling-meta.py. One plain Scrapling fetch of the post's page:
no cookies, no profile, no browser (Reddit answers a headless browser with a
403). The page carries the post and its first comments, up to about 25, most
liked first; the rest load later and are not read.

Prints one JSON object:

  {"status": "ok", "title", "author", "subreddit", "score", "total", "shown",
   "markdown"}
  {"status": "no_post"|"error", "detail": str}

`markdown` is the post, `## Author's comments` (each below the comment it
answers) and `## Best comments`. Every word from Reddit is blockquoted.

Exit: 0 ok, 3 scrapling not installed, 5 no_post, 6 error.
`--from-html FILE` skips the fetch (tests).
"""
import argparse
import json
import re
import sys
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urlparse

TIMEOUT_S = 30
MAX_OTHERS = 15
CONTENT_ID = re.compile(r"^(t[13]_\w+)-(?:comment|post)-rtjson-content$")
VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"}
BLOCKS = {"p", "div", "ul", "ol", "blockquote", "pre", "table", "tr", "h1", "h2", "h3", "h4", "h5", "h6"}


class Page(HTMLParser):
    """Collects the post, the comments' attributes and the text of each."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.post = None
        self.comments = []
        self.text = {}
        self.inside = None
        self.depth = 0
        self.href = None
        self.pre = 0

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == "shreddit-post" and self.post is None:
            self.post = a
        elif tag == "shreddit-comment":
            self.comments.append(a)
        if self.inside is None:
            m = CONTENT_ID.match(a.get("id") or "")
            if m and m[1] not in self.text:
                self.inside, self.depth = m[1], 1
                self.text[m[1]] = []
            return
        out = self.text[self.inside]
        if tag not in VOID:
            self.depth += 1
        if tag == "pre":
            self.pre += 1
        if tag == "br":
            out.append("\n")
        elif tag == "li":
            out.append("\n- ")
        elif tag in BLOCKS:
            out.append("\n\n")
        elif tag == "a":
            self.href = a.get("href")
        elif tag == "img" and a.get("src"):
            out.append(f"\n\n[picture]({a['src']})")

    def handle_endtag(self, tag):
        if self.inside is None or tag in VOID:
            return
        out = self.text[self.inside]
        if tag == "a" and self.href:
            if self.href.startswith("http") and self.href not in "".join(out[-3:]):
                out.append(f" ({self.href})")
            self.href = None
        elif tag == "pre":
            self.pre -= 1
        self.depth -= 1
        if self.depth == 0:
            self.inside, self.pre = None, 0

    def handle_data(self, data):
        if self.inside is None:
            return
        out = self.text[self.inside]
        if not self.pre:
            data = re.sub(r"\s+", " ", data)
            if not out or out[-1][-1].isspace():
                data = data.lstrip()
        if data:
            out.append(data)

    def body(self, thing_id):
        t = re.sub(r"(?<!-)[ \t]+\n", "\n", "".join(self.text.get(thing_id, [])))
        return re.sub(r"\n{3,}", "\n\n", t).replace("\n- \n\n", "\n- ").strip("\n").rstrip()


def number(value):
    try:
        return int(value or 0)
    except ValueError:
        return 0


def quote(text):
    return "\n".join(f"> {line}" if line else ">" for line in re.split(r"\r\n|[\n\r\u2028\u2029]", text))


def name(attrs):
    return re.sub(r"[^\w-]", "", attrs.get("author") or "") or "unknown"


def entry(c, body, role=""):
    url = f"https://www.reddit.com{c['permalink']}" if re.match(r"^/r/[\w/-]+$", c.get("permalink") or "") else ""
    return f"**u/{name(c)}**{f' ({role})' if role else ''} {url}".rstrip() + f"\n\n{quote(body)}"


def read_page(html):
    page = Page()
    page.feed(html)
    if page.post is None or not page.post.get("post-title"):
        return {"status": "no_post", "detail": "the page holds no post (gone, private, or the address is not one of a post)"}
    post = page.post
    author = (post.get("author") or "").replace("[deleted]", "")
    body = page.body(post.get("id") or "")
    link = post.get("content-href") or ""
    lines = [quote(" ".join(post["post-title"].split())), quote(body) if body else "_(the post has no text of its own)_"]
    if re.fullmatch(r"https?://[^\s<>]+", link) and "/comments/" not in link:
        lines.append(f"Link of the post: {link}")

    texts = {c.get("thingid"): page.body(c.get("thingid") or "") for c in page.comments}
    comments = [c for c in page.comments if texts[c.get("thingid")] and "is-mod-distinguished" not in c]
    by_id = {c["thingid"]: c for c in comments}
    shown = set()
    own = []
    for c in comments:
        if not author or c.get("author") != author or c["thingid"] in shown:
            continue
        asked = by_id.get(c.get("parentid"))
        if asked and asked["thingid"] not in shown:
            own.append(entry(asked, texts[asked["thingid"]]))
            shown.add(asked["thingid"])
        own.append(entry(c, texts[c["thingid"]], "author"))
        shown.add(c["thingid"])
    others = sorted((c for c in comments if c["thingid"] not in shown), key=lambda c: -number(c.get("score")))[:MAX_OTHERS]
    shown.update(c["thingid"] for c in others)
    if own:
        lines += ["## Author's comments", *own]
    if others:
        lines += ["## Best comments", *(entry(c, texts[c["thingid"]]) for c in others)]
    total = number(post.get("comment-count"))
    if total and not shown:
        lines += ["## Best comments", f"_({total} comments stand below this post; they could not be read without a login)_"]
    elif total > len(shown):
        lines.append(f"_({len(shown)} of {total} comments stand here; the others were not saved)_")
    return {"status": "ok", "title": post["post-title"], "author": author, "subreddit": post.get("subreddit-name") or "",
            "score": number(post.get("score")), "total": total, "shown": len(shown), "markdown": "\n\n".join(lines)}


def fetch(url):
    from scrapling.fetchers import Fetcher
    post = re.search(r"/comments/(\w+)", url)
    if post:
        url = f"https://www.reddit.com/comments/{post[1]}/"
    page = Fetcher.get(url, timeout=TIMEOUT_S, stealthy_headers=True)
    if page.status != 200:
        raise RuntimeError(f"HTTP {page.status}")
    if "/comments/" not in urlparse(str(page.url)).path:
        raise RuntimeError("the address does not lead to a post")
    return page.body.decode("utf-8", "replace") if isinstance(page.body, bytes) else str(page.body)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    ap.add_argument("--url", required=True)
    ap.add_argument("--from-html")
    args = ap.parse_args(argv)
    try:
        parts = urlparse(args.url)
        if parts.scheme != "https" or parts.hostname != "www.reddit.com":
            raise ValueError("not an https://www.reddit.com address")
        out = read_page(Path(args.from_html).read_text("utf-8") if args.from_html else fetch(args.url))
    except ImportError:
        out, rc = {"status": "error", "detail": "scrapling is not installed"}, 3
    except (OSError, RuntimeError, ValueError) as e:
        out, rc = {"status": "error", "detail": f"{type(e).__name__}: {e}"[:200]}, 6
    else:
        rc = 0 if out["status"] == "ok" else 5
    print(json.dumps(out, ensure_ascii=False))
    return rc


if __name__ == "__main__":
    sys.exit(main())
