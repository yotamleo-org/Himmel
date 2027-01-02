#!/usr/bin/env python3
"""x-scrapling-media.py - cookieless X status media lookup.

Sibling of ig-scrapling-media.py. Fetches a public x.com status page with
Scrapling's stealth fetcher (NO cookies), records every video.twimg.com URL the
page loads, and pulls the status's own media out of its <article> (a quoted
post's nested <article> is cut out). Prints one JSON object:

  {"status": "ok", "items": [{"kind": "video"|"image", "url": str, "hls": bool}]}
  {"status": "login_wall"|"removed"|"no_media"|"error", "detail": str}

The fetch never waits for network idle (x.com does not reach it): it waits for
the <article> (X_MEDIA_ARTICLE_WAIT_MS, default 15000), then lets images and
HLS playlists settle (X_MEDIA_SETTLE_MS, default 8000).

A video is a direct https://video.twimg.com/...mp4 when the page carries one;
a streamed (blob:) video resolves to its HLS master playlist from the captured
network URLs, matched by the media id in its poster (hls: true). A poster that
is a picture of its own names no id: such a video gets the one playlist no
poster names, and only when it is the page's only such video.

Exit: 0 ok, 3 scrapling not installed, 4 login_wall/no_media, 5 removed,
6 fetch error. Runs under the scrapling venv python (requirements-scrapling.txt);
x-media-fetch.py calls it as a subprocess and downloads the items itself.

`--from-html FILE [--net-log FILE]` skips the fetch and extracts from a recorded
page plus its recorded video.twimg.com URLs, one per line (tests).
"""
import argparse
import html as htmllib
import importlib.util
import json
import os
import re
import sys
from pathlib import Path
from urllib.parse import urlparse

TIMEOUT_MS = 60000
VIDEO_HOST = "video.twimg.com"
ARTICLE_OPEN = re.compile(r"<article\b")
ARTICLE_TAG = re.compile(r"<article\b|</article>")
MEDIA_TAG = re.compile(r"<video\b[^>]*>(?:.*?</video>)?|<img\b[^>]*>", re.S)
ATTR = re.compile(r'\b(src|poster)="([^"]*)"')
SOURCE_SRC = re.compile(r'<source\b[^>]*\bsrc="([^"]*)"')
IMAGE_RE = re.compile(r"^https://pbs\.twimg\.com/media/([A-Za-z0-9_-]+)(?:\.(?:jpe?g|png|webp))?(?:\?(.*))?$")
POSTER_ID = re.compile(r"/(?:amplify_video_thumb|ext_tw_video_thumb)/(\d+)/")
MASTER_RE = re.compile(r"^https://video\.twimg\.com/(?:amplify_video|ext_tw_video)/(\d+)/(?:pu/)?pl/[A-Za-z0-9_-]+\.m3u8(?:\?.*)?$")


def _https_host(u, host):
    p = urlparse(u or "")
    return p.scheme == "https" and (p.hostname or "").lower() == host


def _article_body(page_html, start):
    """The <article> opened just before `start`, up to its own close, with
    every nested <article> (a quoted post) cut out. None when it never closes."""
    parts, depth, cut = [], 0, start
    for t in ARTICLE_TAG.finditer(page_html, start):
        if t.group(0) != "</article>":
            if depth == 0:
                parts.append(page_html[cut:t.start()])
            depth += 1
        elif depth:
            depth -= 1
            if depth == 0:
                cut = t.end()
        else:
            parts.append(page_html[cut:t.start()])
            return "".join(parts)
    return None


def main_article(page_html, status_id):
    """The status's own <article> with any quoted post's nested <article> cut
    out, so its media before AND after the quote is kept. None
    when no article names it. The article is identified by its own permalink,
    which may sit after the quoted post (a focal tweet's timestamp)."""
    own = re.compile(rf"/status/{status_id}(?![0-9])")
    for m in ARTICLE_OPEN.finditer(page_html):
        region = _article_body(page_html, m.end())
        if region is not None and own.search(region):
            return region
    return None


def _image(src):
    """pbs.twimg.com/media/<id> as a large JPEG: x-media-fetch.py stores every
    image item as NN.jpg, and pbs serves any media id in format=jpg."""
    m = IMAGE_RE.match(src)
    return f"https://pbs.twimg.com/media/{m.group(1)}?format=jpg&name=large" if m else None


def _hls_master(media_id, net_urls):
    for u in net_urls:
        m = MASTER_RE.match(u)
        if m and m.group(1) == media_id:
            return u
    return None


def _attrs(tag):
    return {k: htmllib.unescape(v) for k, v in ATTR.findall(tag.split(">", 1)[0])}


def _mp4(tag, attrs):
    src = attrs.get("src") or ""
    if not src:
        s = SOURCE_SRC.search(tag)
        src = htmllib.unescape(s.group(1)) if s else ""
    return src if _https_host(src, VIDEO_HOST) and urlparse(src).path.endswith(".mp4") else None


def _unnamed_id(page_html, net_urls):
    """The media id of the page's only streamed video whose poster names none
    (a cover picture of its own): the one loaded playlist no poster names.
    None when the page leaves a choice."""
    tags = [t for t in MEDIA_TAG.findall(page_html) if t.startswith("<video")]
    unnamed = [t for t in tags
               if not _mp4(t, _attrs(t)) and not POSTER_ID.search(_attrs(t).get("poster", ""))]
    loaded = {m.group(1) for m in map(MASTER_RE.match, net_urls) if m}
    left = loaded - set(POSTER_ID.findall(page_html))
    return left.pop() if len(unnamed) == 1 and len(left) == 1 else None


def extract_media(page_html, status_id, net_urls):
    region = main_article(page_html, status_id)
    if region is None:
        return {"status": "no_media", "detail": "no article for this status"}
    items = []
    for tag in MEDIA_TAG.finditer(region):
        t = tag.group(0)
        attrs = _attrs(t)
        if t.startswith("<img"):
            u = _image(attrs.get("src", ""))
            if u:
                items.append({"kind": "image", "url": u, "hls": False})
            continue
        src = _mp4(t, attrs)
        if src:
            items.append({"kind": "video", "url": src, "hls": False})
            continue
        pid = POSTER_ID.search(attrs.get("poster", ""))
        media_id = pid.group(1) if pid else _unnamed_id(page_html, net_urls)
        master = _hls_master(media_id, net_urls) if media_id else None
        if not master:
            return {"status": "error", "detail": "video without a direct mp4 or a captured HLS playlist"}
        items.append({"kind": "video", "url": master, "hls": True})
    if not items:
        return {"status": "no_media", "detail": "status article carries no media"}
    return {"status": "ok", "items": items}


def classify_page(final_url, status):
    path = urlparse(final_url or "").path
    if path.startswith(("/i/flow/login", "/login", "/account/access")):
        return {"status": "login_wall", "detail": path}
    if status == 404:
        return {"status": "removed", "detail": "HTTP 404"}
    if status and status >= 400:
        return {"status": "error", "detail": f"HTTP {status}"}
    return None


def _batch_module():
    """harvest-clip-body-batch.py, for its private-host request guard."""
    path = Path(__file__).with_name("harvest-clip-body-batch.py")
    spec = importlib.util.spec_from_file_location("harvest_clip_body_batch", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _wait_ms(name, default):
    """A positive millisecond wait from the environment. Playwright reads a
    timeout of 0 as "no timeout", so 0 and junk fall back to the default."""
    try:
        value = int(os.environ.get(name, ""))
    except ValueError:
        return default
    return value if value > 0 else default


def _await_media(page):
    """Scrapling page_action: the status <article>, then a bounded settle. A
    timeout is normal (removed or login pages have no article, x.com may never
    go idle); the page is extracted as it stands."""
    for wait in (
            lambda: page.wait_for_selector(
                "article", state="attached", timeout=_wait_ms("X_MEDIA_ARTICLE_WAIT_MS", 15000)),
            lambda: page.wait_for_load_state(
                "networkidle", timeout=_wait_ms("X_MEDIA_SETTLE_MS", 8000))):
        try:
            wait()
        except Exception:
            pass


def fetch(url):
    """(html, final_url, status, net_urls). ImportError when scrapling is missing."""
    from scrapling.fetchers import StealthyFetcher
    batch = _batch_module()
    state = {"armed": False}
    net = []

    def setup(pg):
        batch._block_private_requests(pg, state)
        pg.on("response", lambda r: net.append(r.url) if _https_host(r.url, VIDEO_HOST) else None)

    page = StealthyFetcher.fetch(
        url, headless=True, network_idle=False, timeout=TIMEOUT_MS,
        page_action=_await_media, page_setup=setup, additional_args={"service_workers": "block"})
    if not state["armed"]:
        raise RuntimeError("private-host guard did not install")
    final = str(getattr(page, "url", "") or url)
    if batch._is_private_host((urlparse(final).hostname or "").lower()):
        raise RuntimeError("redirected to a private host")
    page_html = getattr(page, "html_content", None) or ""
    return page_html, final, getattr(page, "status", 200), net


EXIT = {"ok": 0, "login_wall": 4, "no_media": 4, "removed": 5, "error": 6}


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--url")
    ap.add_argument("--status-id", required=True)
    ap.add_argument("--from-html", type=Path)
    ap.add_argument("--net-log", type=Path)
    ap.add_argument("--final-url", default=None)
    args = ap.parse_args(argv)
    if not args.status_id.isdigit():
        ap.error("--status-id must be numeric")
    if args.from_html:
        page_html, final, status = args.from_html.read_text(encoding="utf-8"), args.final_url, 200
        net = args.net_log.read_text(encoding="utf-8").split() if args.net_log else []
    else:
        if not args.url:
            ap.error("--url or --from-html is required")
        try:
            page_html, final, status, net = fetch(args.url)
        except ImportError:
            print(json.dumps({"status": "error", "detail": "scrapling not installed"}))
            return 3
        except Exception as e:
            print(json.dumps({"status": "error", "detail": f"{type(e).__name__}: {str(e)[:120]}"}))
            return 6
    out = classify_page(final, status) or extract_media(page_html, args.status_id, net)
    print(json.dumps(out))
    return EXIT[out["status"]]


if __name__ == "__main__":
    sys.exit(main())
