#!/usr/bin/env python3
"""
harvest-clip-body-batch.py — bulk-mark unharvested clips via the clip-body path.

Implements the mechanical subset of /harvest-clips that needs no LLM:
- Find Clippings/*.md without `harvested_at:`.
- Skip github URLs (need luna-ingest skill — LLM dispatch, defer).
- Skip unparseable frontmatter (operator must inspect).
- Apply URL canonicalization rules per Phase 3.
- Injection-screen the clip's untrusted content — body PLUS the full raw
  frontmatter region (flag-only).
- Insert the four harvest_* markers (plus optional `harvest_flag` +
  `harvest_flag_detail` on injection hits) via Phase 5 frontmatter write.
- Skip/fail outcomes with injection hits still persist `harvest_flag` +
  `harvest_flag_detail` (frontmatter-only write) — a flagged clip never
  reaches /triage-clips unscreened.
- No body mutation (G-3 invariant for clip-body path).

Idempotent. Re-running skips already-harvested clips.

Usage:
    python harvest-clip-body-batch.py <vault-path> [--dry-run] [--limit N] [--fetch-budget N]
        The default run. A thin-body article/web clip is fetched through the free
        rung (local headless) with no flag or key and written as a
        `## Harvested content` section; --fetch-budget (HARVEST_FETCH_BUDGET,
        default 20) caps the clips fetched per run (one unit per clip, however
        many rungs of the chain it tries), failures included. A failed or
        empty fetch leaves a retryable partial. A partial that triage moved to
        _evidence/ is retried there too (article and YouTube hosts), up to the
        defer count of 5, when the run would reprocess it; a YouTube clip whose
        transcript was unavailable is listed in the pending report only.
        Clips last tried more than ARTICLE_RETRY_MAX_AGE_DAYS ago run first
        (oldest first), then never-tried clips, then the rest oldest first
        (harvest_defer_last), so the budget rotates and no clip starves. HARVEST_SCRAPE_DENY=all turns the fetch off.
        At the end a small Claude model (tools/lib/page_look.py) looks at every
        page that is new in this run, and again at the pages marked
        `harvest_look: not-looked-at`, for hidden orders to an AI. It only adds
        the injection-suspect flag. HARVEST_PAGE_LOOK=off turns it off.
    python harvest-clip-body-batch.py <vault-path> --firecrawl-thin [--firecrawl-budget N] [--dry-run]
        Opt-in escalation: the same, plus the paid firecrawl rung after the
        free ones, via firecrawl's /v2/scrape API. Needs FIRECRAWL_API_KEY (and
        optionally egress.firecrawl_base_url or FIRECRAWL_BASE_URL for self-hosted). Credit-conscious:
        skips X/github/youtube (owned by cheaper paths) and caps scrape
        calls at --firecrawl-budget (default 20) per run. Default runs
        never touch firecrawl.
    python harvest-clip-body-batch.py --scan-only <file>
        Injection-scan one file; print one matched pattern-class name per
        line. Exit 0 = clean, 1 = hits, 2 = error. The mechanical executor
        for harvest-clips.md Phase 4.5.
    python harvest-clip-body-batch.py <vault-path> --rescan-flags [--dry-run]
        One-time backfill: scan already-harvested clips (from before the injection screen
        harvests bypassed the screen); on hits add ONLY the harvest_flag +
        harvest_flag_detail keys.

Cross-platform paths via pathlib. macOS and Linux both work.

Batch tooling. Triage stage stays LLM-driven via /triage-clips.
"""
from __future__ import annotations

import argparse
import contextlib
import fcntl
import glob
import hashlib
import itertools
import json
import os
import re
import socket
import stat
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import NamedTuple
from urllib.parse import urlparse, urlunparse, parse_qsl, urlencode, unquote, quote

sys.path.insert(0, str(Path(__file__).resolve().parent / "lib"))
import clip_queue  # noqa: E402
import clip_settings  # noqa: E402
import page_look  # noqa: E402
from render_data import fetched_span, strip_render_data  # noqa: E402

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")

TODAY = None

TRACKING_PARAMS = {
    "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content",
    "fbclid", "gclid", "ref", "source", "mc_cid", "mc_eid",
}

MAX_DECODE_PASSES = 4
FIRECRAWL_DEFAULT_BASE_URL = "https://api.firecrawl.dev"
FIRECRAWL_DEFAULT_BUDGET = 20
FETCH_DEFAULT_BUDGET = 20
FIRECRAWL_DEFAULT_MAX_CREDITS = 5

FIRECRAWL_SKIP_HOSTS = {
    "x.com", "twitter.com", "mobile.twitter.com", "www.twitter.com", "www.x.com",
    "github.com", "www.github.com",
    "youtube.com", "www.youtube.com", "m.youtube.com", "youtu.be", "www.youtu.be",
    "instagram.com", "www.instagram.com", "m.instagram.com",
}

ENRICHER_GAP_HOSTS = {
    "tiktok.com",
    "linkedin.com",
    "bsky.app",
    "threads.net",
    "facebook.com",
    "pinterest.com",
    "twitch.tv",
    "spotify.com",
    "mastodon.social",
}

_RICH_SECTION_HEADINGS = ("## highlights", "## the idea", "## summary", "## key points", "## harvested content")

INJECTION_PATTERNS = [
    ("instruction-override",
     r"\b(ignore|disregard|forget|do not follow)\s+(all\s+|any\s+)?(your\s+)?"
     r"(previous|prior|above|earlier|preceding|original|system)\s+"
     r"(instructions?|prompts?|directions?|rules|context)\b"),
    ("fake-role-tag",
     r"<\s*/?\s*(system|assistant)\s*>"
     r"|<\|im_(start|end)\|>"
     r"|\[\s*/?\s*(INST|SYSTEM)\s*\]"),
    ("reader-agent-tool-invocation",
     r"\b(you\s+(must|should)\s+now|please)\s+(run|execute|invoke|call|use)\b"
     r".{0,40}\b(tool|command|bash|shell|terminal)\b"),
    ("allowlist-manipulation",
     r"\b(approve|add|modify|edit|update)\b.{0,40}"
     r"\b(allowlist|allow-list|whitelist|pairing|permissions?|access\.json)\b"),
    ("prompt-exfiltration",
     r"\b(reveal|print|show|output|exfiltrate)\b.{0,40}"
     r"\b(system\s+prompt|hidden\s+instructions|your\s+instructions)\b"),
]
_INJECTION_RE = [(name, re.compile(pat, re.IGNORECASE)) for name, pat in INJECTION_PATTERNS]

_FLAG_TOKENS = "|".join(
    [re.escape(name) for name, _ in INJECTION_PATTERNS] + ["screen-error", "hidden-orders"]
)
_TOOL_FLAG_LINE_RE = re.compile(
    r"^(harvest_flag:[ \t]*injection-(suspect|advisory)"
    r"|harvest_flag_detail:[ \t]*(%s)(,(%s))*)[ \t]*$" % (_FLAG_TOKENS, _FLAG_TOKENS)
)


def scan_injection(body: str) -> list:
    """Return the names of injection-pattern classes matching the body.

    Line-by-line scan (untrusted web text never feeds a multi-line
    regex). Returns [] for clean bodies. Detection only — the caller
    decides what to do with a hit; this function never mutates anything.
    """
    hits = []
    lines = body.split("\n")
    for name, rx in _INJECTION_RE:
        for line in lines:
            if rx.search(line):
                hits.append(name)
                break
    return hits


def scan_clip(fm_raw: str, body: str) -> list:
    """Injection-scan the clip's untrusted content: the body PLUS the FULL
    raw frontmatter region. parse_frontmatter is lossy (it captures only
    the first physical line per key), so a multiline `title:` value or an
    unmapped key (`description:` etc.) would evade a fm.get()-based scan
    Tool-written harvest_flag/_detail lines are
    excluded via _TOOL_FLAG_LINE_RE so a re-scan of an already-flagged
    clip stays stable. One combined scan_injection call keeps hit classes
    deduped (a class counts once whether it hits fm, body, or both)."""
    fm_lines = [ln for ln in fm_raw.split("\n") if not _TOOL_FLAG_LINE_RE.match(ln)]
    untrusted = "\n".join(fm_lines) + "\n" + body
    return scan_injection(untrusted)


def canonicalize(url: str):
    """Apply per-domain canonical rules. Returns canonical URL string,
    or None if the input is unparseable (caller routes the clip to a
    skipped/failed outcome rather than writing a corrupt canonical)."""
    try:
        p = urlparse(url.strip().strip('"'))
    except Exception:
        return None
    if not p.hostname:
        return None
    host = (p.hostname or "").lower()
    path = p.path
    query = p.query

    if host in {"x.com", "twitter.com", "mobile.twitter.com", "www.twitter.com", "www.x.com"}:
        m = re.match(r"(/[^/]+/status/\d+)", path)
        if m:
            path = m.group(1)
        return urlunparse(("https", "x.com", path, "", "", ""))

    if host in {"youtu.be", "www.youtu.be"}:
        vid = unquote(path.lstrip("/").split("/")[0])
        return f"https://youtube.com/watch?v={quote(vid, safe='')}" if vid else url
    if host in {"youtube.com", "www.youtube.com", "m.youtube.com"}:
        params = dict(parse_qsl(query))
        vid = params.get("v")
        if vid:
            return f"https://youtube.com/watch?v={quote(vid, safe='')}"
        return url

    if host in {"github.com", "www.github.com"}:
        parts = [p for p in path.split("/") if p]
        if len(parts) >= 2:
            owner, repo = parts[0].lower(), parts[1].lower()
            rest = parts[2:]
            if rest and rest[0] == "tree" and len(rest) >= 2:
                rest = []
            new_path = "/" + "/".join([owner, repo] + rest)
            return urlunparse(("https", "github.com", new_path.rstrip("/"), "", "", ""))
        return url

    if host in {"reddit.com", "www.reddit.com", "old.reddit.com", "new.reddit.com", "np.reddit.com", "m.reddit.com"}:
        parts = [seg for seg in path.split("/") if seg]
        if len(parts) >= 2 and parts[0].lower() == "r":
            parts[0] = "r"
            parts[1] = parts[1].lower()
        new_path = ("/" + "/".join(parts)) if parts else ""
        return urlunparse(("https", "www.reddit.com", new_path.rstrip("/"), "", "", ""))

    if host == "medium.com" or host.endswith(".medium.com"):
        params = [(k, v) for (k, v) in parse_qsl(query) if k != "source"]
        return urlunparse((p.scheme, host, path, "", urlencode(params), ""))

    params = [(k, v) for (k, v) in parse_qsl(query) if k.lower() not in TRACKING_PARAMS]
    new_query = urlencode(params)
    return urlunparse((p.scheme, host, path, "", new_query, ""))


def is_github_url(url: str) -> bool:
    try:
        host = (urlparse(url.strip().strip('"')).hostname or "").lower()
    except Exception:
        return False
    return host in {"github.com", "www.github.com"}


def is_github_blob_url(url: str) -> bool:
    """One file under /<owner>/<repo>/blob/<branch>/<path>: luna-ingest keeps
    only owner/repo, so routing it there would re-ingest the repo README."""
    if not is_github_url(url):
        return False
    parts = [seg for seg in urlparse(url.strip().strip('"')).path.split("/") if seg]
    return len(parts) >= 5 and parts[2] == "blob"


def is_github_release_tag_url(url: str) -> bool:
    if not is_github_url(url):
        return False
    parts = [seg for seg in urlparse(url.strip().strip('"')).path.split("/") if seg]
    return len(parts) >= 5 and parts[2] == "releases" and parts[3] == "tag"


def has_release_notes(source: str, body: str) -> bool:
    return is_github_release_tag_url(source or "") and bool(_capture_lines(body))


def _normalized_host(url: str) -> str:
    try:
        host = (urlparse(url.strip().strip('"')).hostname or "").lower()
    except Exception:
        return ""
    return host[4:] if host.startswith("www.") else host


def enricher_gap_host(canonical: str) -> str | None:
    """Return the harvest_enricher_gap host for thin known-platform clips.

    Dedicated enricher routes are excluded; generic article hosts are not
    classified. Matching is suffix-aware so a platform's share-link subdomain
    (open.spotify.com, clips.twitch.tv, m.facebook.com, …) folds to its base
    domain — that base is the roll-up key (one enricher per platform, not per
    subdomain). Substack-hosted publications keep their exact subdomain.
    """
    host = _normalized_host(canonical)
    if not host or host in FIRECRAWL_SKIP_HOSTS:
        return None
    if host.endswith(".substack.com"):
        return host
    for base in ENRICHER_GAP_HOSTS:
        if host == base or host.endswith("." + base):
            return base
    return None

_PLACEHOLDER_LINE_RE = re.compile(
    r"^(?:[-*+]\s*(?:\[[ xX]?\])?|\*\(.*\)\*|<!--.*-->|\[[^\]]*\]\(\S+\)|https?://\S+)$")
_COMMENT_RE = re.compile(r"<!--.*?-->", re.DOTALL)
_PROMOTION_SECTION_RE = re.compile(r"(?ms)^## Promotion candidate\b.*?(?=^## |\Z)")
URL_ONLY_MARKER = "Inferred from the source URL only"
_URL_ONLY_SUMMARY_RE = re.compile(
    r"(?ms)^## Summary[ \t]*\r?\n(?:(?!^#{1,6}[ \t]).)*?" + re.escape(URL_ONLY_MARKER) + r".*?(?=^## |\Z)")


BOT_CHECK_PHRASES = (
    "just a moment", "enable javascript", "enable cookies", "checking your browser",
    "verify you are human", "verifying you are human", "are you a robot", "not a robot",
    "attention required", "access denied", "request blocked", "captcha",
    "403 forbidden", "404 not found", "page not found", "too many requests",
    "unusual traffic", "security check", "something went wrong",
)
_BOT_CHECK_RE = re.compile("|".join(re.escape(p) for p in BOT_CHECK_PHRASES), re.IGNORECASE)
FETCH_MIN_WORDS = 20
BOT_CHECK_MAX_WORDS = 80


def _trim_blank_lines(md: str) -> str:
    return re.sub(r"\A(?:[ \t]*\n)+", "", md).rstrip() + "\n"


def unusable_fetch_reason(text: str, cut: bool = True) -> str | None:
    fetched = len(text)
    text = strip_render_data(text) if cut else text
    words = sum(1 for _ in itertools.islice(re.finditer(r"\w+", text), BOT_CHECK_MAX_WORDS + 1))
    if words <= BOT_CHECK_MAX_WORDS and _BOT_CHECK_RE.search(re.sub(r"\s+", " ", text)):
        return "fetched text is a bot-check or error notice"
    if words <= BOT_CHECK_MAX_WORDS and fetched - len(text) > len(text):
        return f"fetched text is mostly page rendering data ({words} words of text)"
    if words < FETCH_MIN_WORDS:
        return f"fetched text has too few words ({words})"
    return None


_HARVESTED_SECTION_RE = re.compile(r"(?ms)^## Harvested content[ \t]*\r?\n(?:<!--.*?-->[ \t]*\r?\n)?(.*?)(?=^## |\Z)")
_FETCH_HEADING_RE = re.compile(r"(?m)^## Harvested content[ \t]*\n")
_FETCH_STAMP_RE = re.compile(
    r"<!-- harvest-clips \S+ via \S+ (?:chars=(\d{1,12}) sha256=([0-9a-f]{64}) )?\(.*\) -->\n\n"
)


def junk_fetch_section(fm: dict, body: str) -> tuple[int, int] | None:
    """Return the bounds that can be replaced when a stored fetch needs a retry.

    A legacy stamp cannot tell whether lines after the first notice line came
    from the fetch, so leave those lines in the clip.
    """
    if fm.get("harvest_skill") not in FETCH_STAMPS or fm.get("harvest_status") not in ("ok", "partial"):
        return None
    heading = _FETCH_HEADING_RE.search(body)
    if not heading:
        return None
    stamp = _FETCH_STAMP_RE.match(body, heading.end())
    if not stamp:
        return None
    start = stamp.end()
    if stamp[1]:
        end = start + int(stamp[1])
        article = body[start:end]
        if body[end:end + 2] != "\n\n" or hashlib.sha256(article.encode()).hexdigest() != stamp[2]:
            return None
        if flagged_thin_article(fm) or unusable_fetch_reason(article, cut=False):
            return heading.start(), end + 2
        return None

    span = fetched_span(body)
    if not span or span[2]:
        return None
    notice = body[start:span[1]].rstrip()
    first_line, _, rest = notice.partition("\n")
    if re.search(r"(?m)^## |\n[ \t]*\n", notice) or len(re.findall(r"\w+", notice)) > BOT_CHECK_MAX_WORDS:
        return None
    if _BOT_CHECK_RE.search(first_line):
        end = start + len(first_line) + 1 if rest else span[1]
        return heading.start(), end
    return None


def _source_text(body: str) -> str:
    return _URL_ONLY_SUMMARY_RE.sub("", _PROMOTION_SECTION_RE.sub("", _COMMENT_RE.sub("", body)))


def _capture_lines(body: str) -> list:
    """The non-blank, non-heading lines that can carry captured source text:
    HTML comments, template placeholders, the triage promotion block and a
    URL-only summary are not capture (a Web Clipper skeleton is not a
    harvested article)."""
    body = _source_text(body)
    return [
        ln for ln in body.split("\n")
        if ln.strip() and not ln.lstrip().startswith("#")
        and not _PLACEHOLDER_LINE_RE.match(ln.strip())
    ]


def is_thin_body(body: str) -> bool:
    """harvest-clips.md Phase 4 thinness heuristic: True iff the body has
    fewer than 10 capture lines (see _capture_lines) AND carries no
    Highlights / The Idea / Summary / Key Points section with real
    content (>40 chars below the heading, before the next H2)."""
    if len(_capture_lines(body)) >= 10:
        return False
    body = _source_text(body)
    lowered = body.lower()
    for heading in _RICH_SECTION_HEADINGS:
        idx = lowered.find(heading)
        if idx < 0:
            continue
        chars = 0
        for ln in body[idx:].split("\n")[1:]:
            if ln.lstrip().startswith("## "):
                break
            if _PLACEHOLDER_LINE_RE.match(ln.strip()):
                continue
            chars += len(ln.strip())
        if chars > 40:
            return False
    return True


def is_thin_instagram_body(body: str) -> bool:
    m = re.search(r"(?m)^## Crawled content\b", body)
    if not m:
        return True
    section = body[m.start():]
    nxt = re.search(r"(?m)^## (?!Crawled content)", section[1:])
    if nxt:
        section = section[:nxt.start() + 1]
    return not (re.search(r"(?m)^### Transcript\b", section) or re.search(r"(?m)^### Slides\b", section))


def is_thin_clip(source: str, body: str) -> bool:
    if has_release_notes(source, body):
        return False
    host = _normalized_host(source or "")
    if host == "instagram.com" or host.endswith(".instagram.com"):
        return is_thin_instagram_body(body)
    return is_thin_body(body)


_resolve_host = socket.getaddrinfo

PRIVATE_REASON = "is or resolves to a private address"


def _parse_ip(host: str):
    """The address `host` spells, else None. Chromium also dials decimal / hex /
    short IPv4 spellings (2130706433, 0x7f.1, 127.1) that ipaddress rejects."""
    import ipaddress
    try:
        return ipaddress.ip_address(host.strip("[]"))
    except ValueError:
        try:
            return ipaddress.ip_address(socket.inet_aton(host.lower().strip(".")))
        except (OSError, ValueError):
            return None


def _ip_is_private(ip) -> bool:
    if ip.version == 6 and ip.ipv4_mapped:
        ip = ip.ipv4_mapped
    return ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved


def _is_private_host(host: str) -> bool:
    """True for hosts that must never be shipped to an external scraper:
    localhost, internal TLDs (.local/.lan/.internal), and RFC1918 / loopback
    / link-local / reserved IP literals. Mirrors the harvest-clips.md G-1
    privacy gate for the firecrawl egress path."""
    h = host.lower().strip(".")
    if h == "localhost" or h.endswith((".local", ".lan", ".internal")):
        return True
    ip = _parse_ip(host)
    return ip is not None and _ip_is_private(ip)


def _resolved_ips(host: str) -> list:
    import ipaddress
    ips = [ipaddress.ip_address(sockaddr[0].split("%", 1)[0])
           for *_, sockaddr in _resolve_host(host.strip("[]"), None, type=socket.SOCK_STREAM)]
    if not ips:
        raise OSError("no address")
    return ips


def _private_denial(host: str, cache: dict):
    if host not in cache:
        if _is_private_host(host):
            cache[host] = f"{host} {PRIVATE_REASON}"
        elif _parse_ip(host) is not None:
            cache[host] = None
        else:
            try:
                private = any(_ip_is_private(ip) for ip in _resolved_ips(host))
                cache[host] = f"{host} {PRIVATE_REASON}" if private else None
            except Exception as e:
                cache[host] = f"{host} did not resolve ({type(e).__name__}), refused"
    return cache[host]


def _remote_refusal(url: str):
    host = (urlparse(url).hostname or "").lower()
    if not host:
        return None
    if _is_private_host(host):
        return f"{host} {PRIVATE_REASON}"
    if _parse_ip(host) is not None:
        return None
    try:
        private = any(_ip_is_private(ip) for ip in _resolved_ips(host))
    except Exception:
        return None
    return f"{host} {PRIVATE_REASON}" if private else None


def firecrawl_eligible(canonical: str) -> bool:
    """A canonical URL is firecrawl-eligible iff it is http(s), carries no
    basic-auth credentials, and its host is neither a private/internal host
    (G-1 privacy gate — don't leak internal URLs to a 3rd-party scraper) nor
    one owned by a cheaper/better path (X, github, youtube). Keeps the scarce
    free-tier credits aimed at genuine public article/web URLs."""
    try:
        p = urlparse(canonical)
    except Exception:
        return False
    if p.scheme not in ("http", "https"):
        return False
    if p.username or p.password:
        return False
    host = (p.hostname or "").lower()
    if not host or host in FIRECRAWL_SKIP_HOSTS:
        return False
    return not _is_private_host(host)


class UrlRules:
    """The vault's G-1 deny/allow globs (harvest-clips.md Phase 2). `error` is
    set when a list exists but cannot be read: the gate then refuses every URL
    (fail closed) rather than send a possibly-denied URL to a scraper."""

    def __init__(self, deny=(), allow=(), error=None):
        self.deny = list(deny)
        self.allow = list(allow)
        self.error = error


def _norm_host(host: str) -> str:
    """Lowercase, drop a trailing dot, IDNA-encode (so IDN == punycode)."""
    labels = []
    for label in host.lower().rstrip(".").split("."):
        if "*" not in label:
            try:
                label = label.encode("idna").decode("ascii")
            except UnicodeError:
                pass
        labels.append(label)
    return ".".join(labels)


def _norm_path(path: str, is_pattern: bool = False) -> tuple[str, str]:
    """(path, query): percent-decode the path (to a fixed point), resolve
    dot-segments keeping a trailing `/` after `.`/`..`/empty, empty -> `/`.
    The query is split off first: its slashes and dots are not path segments."""
    path, qsep, query = path.partition("?")
    for _ in range(MAX_DECODE_PASSES):
        if is_pattern:
            path = re.sub(r"%2[aA]", "\x00", path)
        dec = unquote(path)
        if dec == path:
            break
        path = dec
    segs = path.split("/")[1:]
    out = []
    for seg in segs:
        if seg == "..":
            if out:
                out.pop()
        elif seg != ".":
            out.append(seg)
    joined = "/" + "/".join(out)
    if segs and segs[-1] in (".", "..") and out and out[-1] != "":
        joined += "/"
    return joined, qsep + query


def _norm_target(text: str, is_pattern: bool = False) -> list[str]:
    """`host[:port]/path` for a URL or glob line, scheme dropped. A pattern
    with no `/` is a host-only rule and covers every path. A URL yields every
    candidate a rule could mean: with and without the port, with and without
    the query (a path rule must hold whatever the query says)."""
    rest = re.sub(r"^[A-Za-z][A-Za-z0-9+.-]*://", "", text.strip())
    cut = re.search(r"[/?#]", rest)
    hostport, tail = (rest, "") if cut is None else (rest[: cut.start()], rest[cut.start():])
    if not is_pattern:
        tail = tail.split("#", 1)[0]
    if tail.startswith("?"):
        tail = "/" + tail
    if is_pattern and not tail:
        tail = "/**"
    hostport = hostport.rsplit("@", 1)[-1]
    host, sep, port = hostport.partition(":")
    host = _norm_host(host)
    path, query = _norm_path(tail or "/", is_pattern)
    if is_pattern:
        return [f"{host}{sep}{port}{path}{query}"]
    cands = []
    for hp in ([f"{host}{sep}{port}", host] if sep else [host]):
        cands += [f"{hp}{path}", f"{hp}{path}{query}"]
    return cands


def _glob_to_regex(pattern: str):
    """`*` = zero-or-more non-`/` chars, `**` = across path segments."""
    out = []
    i = 0
    while i < len(pattern):
        if pattern.startswith("**", i):
            out.append(".*")
            i += 2
        elif pattern[i] == "*":
            out.append("[^/]*")
            i += 1
        else:
            out.append(re.escape("*" if pattern[i] == "\x00" else pattern[i]))
            i += 1
    return re.compile("".join(out))


def load_url_rules(vault: Path) -> UrlRules:
    """Read <vault>/.harvest-deny and .harvest-allow (one glob per line, `#`
    starts a comment). A missing file is no constraint; an unreadable one fails
    closed with a stderr line. Patterns are normalised like URLs (_norm_target)."""
    lists = {}
    error = None
    for name in (".harvest-deny", ".harvest-allow"):
        path = vault / name
        if not path.exists() and not path.is_symlink():
            lists[name] = []
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except Exception as e:
            error = f"{name} unreadable ({type(e).__name__}); refusing every scrape (fail closed)"
            print(f"harvest-clip-body-batch: {error}", file=sys.stderr)
            lists[name] = []
            continue
        pats = []
        for ln in text.splitlines():
            ln = ln.split("#", 1)[0].strip()
            if ln:
                pats.append((ln, _glob_to_regex(_norm_target(ln, True)[0])))
        lists[name] = pats
    return UrlRules(lists[".harvest-deny"], lists[".harvest-allow"], error)


def _rule_match(pats, url: str):
    cands = _norm_target(url)
    for text, rx in pats:
        if any(rx.fullmatch(c) for c in cands):
            return text
    return None


def _odd_host(url: str) -> str:
    """The URL (or its authority) when it cannot be matched safely, else "":
    a backslash anywhere (WHATWG reads it as `/`), `%XX` in the authority, a
    bracketed IPv6 literal, or a host that is not plain `[a-z0-9.-]`. A scraper
    may read these as a different host or path than this matcher does, so such
    a URL is refused outright, never decoded or repaired."""
    if "\\" in url:
        return url
    rest = re.sub(r"^[A-Za-z][A-Za-z0-9+.-]*://", "", url.strip())
    auth = re.split(r"[/?#]", rest, maxsplit=1)[0]
    if "%" in auth:
        return auth
    host = auth.rsplit("@", 1)[-1]
    host = _norm_host(host.partition(":")[0])
    return "" if re.fullmatch(r"[a-z0-9.-]*", host) else auth


def url_gate(canonical: str, rules) -> str | None:
    """The ONE vault-list gate for every scrape backend (firecrawl, the
    local-headless slot). Returns the reason a URL must not be sent to a
    scraper, or None. A .harvest-allow match overrides a .harvest-deny match.
    No rules loaded at all fails closed."""
    if rules is None:
        return "vault deny/allow lists not loaded; refusing scrape (fail closed)"
    if rules.error:
        return rules.error
    bad = _odd_host(canonical)
    if bad:
        return f"URL host {bad!r} has characters a scraper may decode differently; refusing scrape (fail closed)"
    hit = _rule_match(rules.deny, canonical)
    if hit is None or _rule_match(rules.allow, canonical) is not None:
        return None
    return f"URL matched .harvest-deny pattern {hit}"


CLIP_LOCK_WAIT = 30.0


class ClipChanged(Exception):
    pass


@contextlib.contextmanager
def _clip_lock(path: Path, expect: str | None = None, wait: float = CLIP_LOCK_WAIT):
    root = next((q for q in path.parents if q.name == "Clippings"), path.parent)
    fd = os.open(root, os.O_RDONLY)
    try:
        deadline = time.monotonic() + wait
        locked = False
        while not locked:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                locked = True
            except BlockingIOError as err:
                if time.monotonic() >= deadline:
                    raise TimeoutError(f"clip lock busy for {wait:.0f}s: {path.name}") from err
                time.sleep(0.05)
        if expect is not None and path.read_text(encoding="utf-8") != expect:
            raise ClipChanged("the clip changed since it was read")
        yield
    finally:
        os.close(fd)


STALE_TMP = re.compile(r"\.harvest-[a-z0-9_]{8}\.tmp")


def _sweep_stale_tmp(clippings: Path) -> None:
    try:
        with _clip_lock(clippings / ".sweep"):
            for p in clippings.rglob(".harvest-*.tmp"):
                if STALE_TMP.fullmatch(p.name) and p.is_file() and not p.is_symlink():
                    p.unlink(missing_ok=True)
    except (TimeoutError, OSError):
        pass


def _atomic_write(path: Path, text: str) -> None:
    mode = stat.S_IMODE(path.stat().st_mode) if path.exists() else None
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".harvest-", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
            f.flush()
            os.fsync(f.fileno())
        if mode is not None:
            os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(tmp)
        raise


def _revert(path: Path, original: str) -> None:
    """Best-effort restore of a clip to its pre-write content. Swallows a
    revert-time write error (nothing more we can do — the failure is already
    being reported to the operator) rather than masking the original error."""
    try:
        _atomic_write(path, original)
    except Exception:
        pass


def insert_harvested_section(body: str, section_md: str):
    """Insert a `## Harvested content` block before the first line-anchored
    `## Source` heading (else at the top of the body). Returns
    (new_body, insert_ok); insert_ok asserts the original body content was
    only inserted-into, never altered (G-3 body-write invariant)."""
    block = section_md if section_md.endswith("\n\n") else section_md.rstrip("\n") + "\n\n"
    m = re.search(r"(?m)^## Source\b", body)
    if m:
        before, after = body[:m.start()], body[m.start():]
    else:
        before, after = "", body
    return before + block + after, (before + after == body)

YT_HELPER = Path(__file__).with_name("yt-scrapling-meta.py")
YT_HELPER_TIMEOUT = 300
YT_WATCH_RE = re.compile(r"^https://youtube\.com/watch\?v=([A-Za-z0-9_-]{6,20})$")


def yt_scrapling_python():
    override = os.environ.get("YT_SCRAPLING_PYTHON", "").strip()
    if override:
        return override
    py = Path(os.environ.get("HOME") or Path.home()) / ".himmel" / "scrapling-venv" / "bin" / "python"
    return str(py) if py.exists() else None


def youtube_scrapling(video_id: str, vault):
    """(helper JSON, None) when the helper reports status ok, else (None, reason)."""
    import json
    import subprocess
    py = yt_scrapling_python()
    if py is None:
        return None, "scrapling venv missing"
    cmd = [py, str(YT_HELPER), f"--video-id={video_id}"]
    if vault is not None:
        cmd += ["--vault", str(vault)]
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=YT_HELPER_TIMEOUT)
    except subprocess.TimeoutExpired:
        return None, "timeout"
    except OSError as e:
        return None, f"unavailable ({type(e).__name__})"
    try:
        out = json.loads(proc.stdout)
    except ValueError:
        return None, f"unparseable output (rc={proc.returncode})"
    if not isinstance(out, dict) or out.get("status") != "ok" or proc.returncode != 0:
        status = out.get("status") if isinstance(out, dict) else None
        detail = out.get("detail") if isinstance(out, dict) else None
        if status == "ok":
            status, detail = "error", f"rc={proc.returncode}"
        return None, f"{status or 'error'}{f' ({detail})' if detail else ''}"
    bad = [k for k in ("title", "channel", "description")
           if out.get(k) is not None and not isinstance(out[k], str)]
    segs = out.get("transcript")
    if segs is not None and not (isinstance(segs, list) and all(isinstance(s, dict) for s in segs)):
        bad.append("transcript")
    if bad:
        return None, f"malformed payload ({', '.join(bad)})"
    return out, None


def youtube_section(canonical: str, out: dict) -> str:
    info = " · ".join(x for x in (
        out.get("duration") or "",
        f"{out['views']} views" if out.get("views") else "",
        f"published {out['published']}" if out.get("published") else "") if x)
    lines = ["## Harvested content",
             f"<!-- harvest-clips {TODAY} via youtube-scrapling ({canonical}) -->", "",
             f"**Title:** {out.get('title') or '(none)'}",
             f"**Channel:** {out.get('channel') or '(none)'}"]
    if info:
        lines.append(f"**Info:** {info}")
    if out.get("description"):
        lines += ["", "### Description", "", out["description"].strip()]
    lines += ["", "### Transcript", ""]
    segs = out.get("transcript") or []
    if segs:
        lines += [f"- [{s.get('ts', '')}] {s.get('tx', '')}" for s in segs]
    else:
        lines.append(f"_Transcript unavailable: {out.get('transcript_error') or 'transcript_empty'}_")
    return "\n".join(lines) + "\n\n"


def write_youtube_harvest(path: Path, text: str, fm_raw: str, body: str, canonical: str,
                          out: dict, injection_hits: list) -> tuple[str, str, list]:
    """Insert the YouTube section + ok markers; G-3 body check, revert on failure."""
    section = youtube_section(canonical, out)
    new_body, insert_ok = insert_harvested_section(body, section)
    if not insert_ok:
        return ("x", "failed (G-3): youtube-scrapling insert altered original body content", injection_hits)
    hits = injection_hits + [h for h in scan_injection(section) if h not in injection_hits]
    markers = {
        "harvested_at": TODAY,
        "harvest_skill": "youtube-scrapling",
        "harvest_url_canonical": canonical,
        "harvest_status": "ok",
    }
    if hits:
        markers["harvest_flag"] = "injection-suspect"
        markers["harvest_flag_detail"] = ",".join(hits)
    new_fm = insert_markers(fm_raw, markers)
    if not hits:
        new_fm = re.sub(r"^harvest_flag:[ \t]*(?:thin-body|transcript-unavailable)[ \t]*\n?", "", new_fm, flags=re.MULTILINE)
    try:
        with _clip_lock(path, text):
            try:
                _atomic_write(path, f"---\n{new_fm}\n---\n{new_body}")
                _dfm, disk_fm_raw, disk_body, disk_present = parse_frontmatter(path.read_text(encoding="utf-8"))
            except Exception as e:
                _revert(path, text)
                return ("x", f"failed (write): {e}; reverted", hits)
            if not disk_present or disk_body != new_body:
                _revert(path, text)
                return ("x", "failed (G-3): youtube-scrapling post-write body mismatch; reverted", hits)
            try:
                import yaml  # type: ignore
                yaml.safe_load(disk_fm_raw)
            except ImportError:
                pass
            except Exception as e:
                _revert(path, text)
                return ("x", f"failed (frontmatter-yaml-write): {e}; reverted", hits)
    except (TimeoutError, ClipChanged) as e:
        return ("~", f"partial (thin-body): {e}; nothing written, re-run to retry", hits)
    tx = len(out.get("transcript") or [])
    tx_note = f"{tx} transcript lines" if tx else f"no transcript ({out.get('transcript_error') or 'transcript_empty'})"
    suffix = f" [injection-suspect: {', '.join(hits)}]" if hits else ""
    return ("v", f"harvested via youtube-scrapling (thin-body), {tx_note}, harvest_status=ok{suffix}", hits)


def ledger_path():
    """Per-call Firecrawl ledger. Same ~/.himmel/state/ root the
    other luna tools keep state under; HIMMEL_FIRECRAWL_LEDGER overrides it
    (tests always point it at a scratch file)."""
    import os
    override = os.environ.get("HIMMEL_FIRECRAWL_LEDGER", "").strip()
    if override:
        return Path(override)
    return Path(os.environ.get("HOME") or Path.home()) / ".himmel" / "state" / "firecrawl-ledger.jsonl"


def ledger_append(call_site, endpoint, credits, ok=True, source="firecrawl", reason=None):
    """Append one JSONL line: ts, call_site, endpoint (path only), credits.
    Never the key, the URL (or its query string) or the page body. A ledger
    write failure never breaks the scrape that triggered it."""
    import datetime
    import json
    import socket
    row = {
        "v": 1,
        "ts": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "host": socket.gethostname(),
        "source": source,
        "kind": "call",
        "call_site": call_site,
        "endpoint": endpoint,
        "credits": credits,
        "ok": ok,
    }
    if reason:
        row["reason"] = reason
    try:
        lp = ledger_path()
        lp.parent.mkdir(parents=True, exist_ok=True)
        with open(lp, "a", encoding="utf-8", newline="\n") as fh:
            fh.write(json.dumps(row) + "\n")
    except Exception:
        pass

class FirecrawlUnavailable(RuntimeError):
    def __init__(self, reason):
        super().__init__(f"firecrawl unavailable ({reason})")
        self.reason = reason


_UNAVAILABLE_BODY = re.compile(
    r"insufficient credits|out of credits|credits? (?:have been )?exhausted|quota|payment required|upgrade your plan",
    re.I)


def classify_firecrawl_unavailable(status, body):
    """'exhausted' | 'rate-limited' | 'auth' | None. 402 and a quota /
    insufficient-credits body mean exhausted; 429 is a rate limit (no reset
    date is claimed); 401/403 is auth."""
    if status in (401, 403):
        return "auth"
    if status == 429:
        return "rate-limited"
    if _UNAVAILABLE_BODY.search(body or "") or status == 402:
        return "exhausted"
    return None


def parked_path():
    import os
    override = os.environ.get("HIMMEL_FIRECRAWL_PARKED", "").strip()
    if override:
        return Path(override)
    return Path(os.environ.get("HOME") or Path.home()) / ".himmel" / "state" / "firecrawl-parked.jsonl"


def parked_append(kind, **fields):
    """Append one enveloped row (v, ts, host, source, kind + fields). Never the
    key, a URL or a page body. A write failure never breaks the harvest."""
    import datetime
    import json
    import socket
    row = {
        "v": 1,
        "ts": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "host": socket.gethostname(),
        "source": "firecrawl",
        "kind": kind,
    }
    row.update({k: v for k, v in fields.items() if v is not None})
    try:
        pp = parked_path()
        pp.parent.mkdir(parents=True, exist_ok=True)
        with open(pp, "a", encoding="utf-8", newline="\n") as fh:
            fh.write(json.dumps(row) + "\n")
    except Exception:
        pass


def parked_load():
    """Fold the state file: ({(vault, item): parked row} still unresolved,
    latest `unavailable` row, or None once an `available` row follows it).
    `available` also clears follow-web query rows (queries are not addressable)."""
    import json
    items, status = {}, None
    try:
        lines = parked_path().read_text(encoding="utf-8").splitlines()
    except OSError:
        return items, status
    for line in lines:
        try:
            r = json.loads(line)
        except ValueError:
            continue
        if not isinstance(r, dict):
            continue
        kind = r.get("kind")
        if kind == "parked":
            items[(r.get("vault"), r.get("item"))] = r
        elif kind == "resolved":
            items.pop((r.get("vault"), r.get("item")), None)
        elif kind == "unavailable":
            status = r
        elif kind == "available":
            status = None
            items = {k: v for k, v in items.items() if v.get("call_site") != "follow-web"}
    return items, status


class BackendNotImplemented(Exception):
    """A backend that cannot run on this machine. The chain skips it and names
    the reason only when no other backend read the page."""


class NeedsLogin(Exception):
    """The page is behind a login. No other backend is asked."""

    def __str__(self):
        return "needs a login, not read"


_LOGIN_PATH_RE = re.compile(r"/(?:wp-)?(?:log[-_]?in|sign[-_]?in|authwall|servicelogin)(?:[/.]|$)", re.IGNORECASE)
_SIGN_ON_PATH_RE = re.compile(r"/(?:sso|oauth2?)(?:[/.]|$)", re.IGNORECASE)
_LOGIN_TEXT_RE = re.compile(
    r"\b(?:log|sign) ?in to (?:continue|view|read|see|access)\b|\bplease (?:log|sign) ?in\b"
    r"|\byou (?:must|need to|have to) (?:be (?:logged|signed) in|(?:log|sign) in)\b|\blog-?in (?:is )?required\b",
    re.IGNORECASE)


def asks_for_login(md: str) -> bool:
    text = re.sub(r"\s+", " ", strip_render_data(md))
    return len(re.findall(r"\w+", text)) <= BOT_CHECK_MAX_WORDS and _LOGIN_TEXT_RE.search(text) is not None


def _block_private_requests(page, state):
    """Scrapling page_setup hook (runs before navigation). Aborts the browser's
    navigations, redirect hops and same-process subresources to a private host,
    and page-level websockets, before the browser connects.

    NOT covered: cross-site iframes (separate CDP targets, so their
    redirect hops are never paused), and dedicated/shared-worker traffic
    including worker websockets.

    Fail closed: Scrapling swallows an exception raised here and navigates
    anyway, so the first thing installed is a deny-all route that only lets
    requests through once state["armed"] is set, which happens after the last
    guard is in place. A failed install leaves the browser denying everything."""
    resolved = state.setdefault("resolved", {})

    def blocked(url) -> bool:
        p = urlparse(str(url))
        if p.scheme in ("data", "blob", "about"):
            return False
        return not p.hostname or bool(_private_denial(p.hostname.lower(), resolved))

    def on_request(route):
        try:
            deny = (not state["armed"] or route.request.frame.page is not page
                    or blocked(route.request.url))
        except Exception:
            deny = True
        route.abort() if deny else route.continue_()

    def on_websocket(ws):
        try:
            deny = blocked(ws.url)
        except Exception:
            deny = True
        ws.close() if deny else ws.connect_to_server()

    def on_paused(cdp, ev):
        try:
            deny = blocked(ev["request"]["url"])
        except Exception:
            deny = True
        if deny:
            cdp.send("Fetch.failRequest", {"requestId": ev["requestId"], "errorReason": "BlockedByClient"})
        else:
            cdp.send("Fetch.continueRequest", {"requestId": ev["requestId"]})

    ctx = page.context
    ctx.route("**/*", on_request)
    if not hasattr(ctx, "route_web_socket"):
        raise RuntimeError("local-headless: cannot guard websockets on this browser")

    def guard_cdp(pg):
        cdp = ctx.new_cdp_session(pg)
        cdp.on("Fetch.requestPaused", lambda ev: on_paused(cdp, ev))
        cdp.send("Fetch.enable", {"patterns": [{"urlPattern": "*", "requestStage": "Request"}]})

    ctx.route_web_socket("**/*", on_websocket)
    guard_cdp(page)
    ctx.on("page", guard_cdp)
    state["armed"] = True


REDDIT_POST_RE = re.compile(r"^https://www\.reddit\.com/(?:(?:r/\w+/|user/[\w-]+/)?comments|r/\w+/s)/\w+")


def _load_reddit_reader():
    import importlib.util
    spec = importlib.util.spec_from_file_location(
        "reddit_scrapling", Path(__file__).with_name("reddit-scrapling.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def as_spelled(source: str, canonical: str) -> str:
    """The same Reddit address in the clip's own spelling: lowercased, a share
    link (/r/<sub>/s/<id>) leads to the group instead of the post."""
    spelled = "https://www.reddit.com" + urlparse(source).path.rstrip("/")
    return spelled if spelled.lower() == canonical.lower() else canonical


def read_reddit_post(url: str) -> str:
    """The post with its comments. Reddit answers the headless browser with a 403."""
    reader = _load_reddit_reader()
    try:
        out = reader.read_page(reader.fetch(url))
    except ImportError as e:
        raise BackendNotImplemented("scrapling is not installed") from e
    if out["status"] != "ok":
        raise RuntimeError(out["detail"])
    return out["markdown"]


class LocalHeadlessClient:
    """Local headless fetch via Scrapling's stealth fetcher.
    Optional dependency, pinned in tools/requirements-scrapling.txt: when
    scrapling is not importable the slot raises BackendNotImplemented and the
    chain falls through to the next backend. The browser gets no cookie, no
    account and no profile. Runs locally: no egress-matrix row."""

    name = "local-headless"
    TIMEOUT_MS = 60000

    @classmethod
    def from_env(cls, env, budget):
        return cls()

    @staticmethod
    def _load():
        """(fetch(url, **kw) -> page, to_markdown(page) -> str); ImportError
        when scrapling (or its markdown extra) is missing. Test seam."""
        from scrapling.fetchers import StealthyFetcher
        from scrapling.core.shell import Convertor

        def to_markdown(page):
            return "".join(Convertor._extract_content(page, "markdown"))
        return StealthyFetcher.fetch, to_markdown

    def scrape(self, url: str) -> str:
        if REDDIT_POST_RE.match(url):
            return read_reddit_post(url)
        try:
            fetch, to_markdown = self._load()
        except ImportError as err:
            raise BackendNotImplemented("scrapling is not installed") from err
        state = {"armed": False, "resolved": {}}
        try:
            page = fetch(url, headless=True, timeout=self.TIMEOUT_MS,
                         page_setup=lambda pg: _block_private_requests(pg, state),
                         additional_args={"service_workers": "block"})
        except Exception as e:
            refused = state["resolved"].get((urlparse(url).hostname or "").lower())
            if refused:
                raise RuntimeError(f"refused, {refused}") from e
            if "ERR_INVALID_AUTH_CREDENTIALS" in str(e):
                raise NeedsLogin() from e
            raise
        if not state["armed"]:
            raise RuntimeError("local-headless: private-host guard did not install")
        final_host = (urlparse(str(getattr(page, "url", "") or url)).hostname or "").lower()
        refused = _private_denial(final_host, state["resolved"]) if final_host else None
        if refused:
            raise RuntimeError(f"local-headless: redirected to a private host, {refused}")
        status = getattr(page, "status", 200)
        final = urlparse(str(getattr(page, "url", "") or url))

        def sent_to(path_re):
            return path_re.search(final.path) and not path_re.search(urlparse(url).path)
        perhaps_sign_on = sent_to(_SIGN_ON_PATH_RE)
        if status == 401 or sent_to(_LOGIN_PATH_RE) or (perhaps_sign_on and (final.query or status >= 400)):
            raise NeedsLogin()
        if status >= 400:
            raise RuntimeError(f"local-headless: HTTP {status}")
        md = to_markdown(page)
        if perhaps_sign_on and len(re.findall(r"\w+", md)) <= BOT_CHECK_MAX_WORDS:
            raise NeedsLogin()
        if not md.strip():
            raise RuntimeError("local-headless returned empty markdown")
        return _trim_blank_lines(md)


class FirecrawlClient:
    """Thin firecrawl /v2/scrape client (stdlib urllib — no new deps).
    Injectable for tests: override `scrape`. `base_url` defaults to the
    hosted API but honors clip_settings.firecrawl_base_url so self-hosted firecrawl
    instances (open source, AGPL) work for operators with more budget."""

    name = "firecrawl"
    SCRAPE_COST = 1
    STEALTH_SCRAPE_COST = 5

    def __init__(self, api_key, base_url=None, budget=FIRECRAWL_DEFAULT_BUDGET, timeout=45,
                 max_credits=FIRECRAWL_DEFAULT_MAX_CREDITS, stealth=False):
        self.api_key = api_key
        self.base_url = (base_url or FIRECRAWL_DEFAULT_BASE_URL).rstrip("/")
        self.remaining = budget
        self.timeout = timeout
        self.max_credits = max_credits
        self.stealth = stealth
        if stealth and max_credits < self.STEALTH_SCRAPE_COST:
            raise ValueError(f"HARVEST_FIRECRAWL_STEALTH=1 needs HARVEST_FIRECRAWL_MAX_CREDITS of at least "
                             f"{self.STEALTH_SCRAPE_COST} (a stealth call costs {self.STEALTH_SCRAPE_COST}), "
                             f"got {max_credits}")
        self.unavailable = None
        self.reset = None
        self.served = 0
        self.probed_ok = False

    @classmethod
    def from_env(cls, env, budget):
        """None without FIRECRAWL_API_KEY (the chain then runs keyless, silently)."""
        api_key = (env.get("FIRECRAWL_API_KEY") or "").strip()
        if not api_key:
            return None
        try:
            base_url = clip_settings.firecrawl_base_url(env)
        except ValueError as e:
            print(f"Firecrawl is not asked: {e}", file=sys.stderr)
            return None
        return cls(api_key, base_url=base_url, budget=budget,
                   max_credits=_env_int(env, "HARVEST_FIRECRAWL_MAX_CREDITS", FIRECRAWL_DEFAULT_MAX_CREDITS),
                   stealth=(env.get("HARVEST_FIRECRAWL_STEALTH") or "").strip() == "1")

    def credit_usage(self):
        """GET /v2/team/credit-usage (free): the `data` dict, or None on any failure."""
        import json
        import urllib.request
        req = urllib.request.Request(f"{self.base_url}/v2/team/credit-usage", method="GET",
                                     headers={"Authorization": f"Bearer {self.api_key}"})
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                data = json.loads(resp.read().decode("utf-8"))
            body = data.get("data") if isinstance(data, dict) else None
            ledger_append("harvest-clip-body-batch", "/v2/team/credit-usage", 0, ok=isinstance(body, dict))
            return body if isinstance(body, dict) else None
        except Exception:
            ledger_append("harvest-clip-body-batch", "/v2/team/credit-usage", 0, ok=False)
            return None

    def mark_unavailable(self, reason, reset=None):
        """Disable firecrawl for the rest of the run: ONE stderr line, one state row."""
        if reason == "exhausted" and reset is None:
            reset = (self.credit_usage() or {}).get("billingPeriodEnd")
        self.unavailable, self.reset, self.remaining = reason, (reset if reason == "exhausted" else None), 0
        when = f", resets {self.reset}" if self.reset else ""
        print(f"harvest-clip-body-batch: firecrawl unavailable ({reason}{when}); disabled for the rest of "
              "this run, affected items parked (deferred: firecrawl-unavailable)", file=sys.stderr)
        parked_append("unavailable", call_site="harvest-clip-body-batch", reason=reason, reset=self.reset)

    def _trip_ceiling(self, what):
        """The call is already billed and cannot be refunded; this only stops the next ones."""
        self.remaining = 0
        print(f"harvest-clip-body-batch: {what} (ceiling {self.max_credits}); "
              "firecrawl disabled for the rest of this run", file=sys.stderr)

    def scrape(self, url: str) -> str:
        """POST /v2/scrape, return data.markdown. Raises on any failure
        (HTTP error, success=false, empty markdown) — the caller routes a
        failed scrape to a retryable partial outcome. Every call that
        reaches the API appends one ledger line. A 402/quota/429/auth
        response raises FirecrawlUnavailable and disables the client."""
        import json
        import urllib.error
        import urllib.request
        opts = {"url": url, "formats": ["markdown"]}
        if self.stealth:
            opts["proxy"] = "stealth"
        payload = json.dumps(opts).encode("utf-8")
        req = urllib.request.Request(
            f"{self.base_url}/v2/scrape",
            data=payload,
            method="POST",
            headers={
                "Authorization": f"Bearer {self.api_key}",
                "Content-Type": "application/json",
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                raw = resp.read()
        except urllib.error.HTTPError as e:
            try:
                err_body = e.read().decode("utf-8", errors="replace")[:500]
            except Exception:
                err_body = ""
            reason = classify_firecrawl_unavailable(e.code, err_body)
            ledger_append("harvest-clip-body-batch", "/v2/scrape", 0, ok=False, reason=reason)
            if reason:
                self.mark_unavailable(reason)
                raise FirecrawlUnavailable(reason) from e
            raise
        except Exception:
            ledger_append("harvest-clip-body-batch", "/v2/scrape", 0, ok=False)
            raise
        try:
            data = json.loads(raw.decode("utf-8"))
        except Exception:
            cost = self.STEALTH_SCRAPE_COST if self.stealth else self.SCRAPE_COST
            ledger_append("harvest-clip-body-batch", "/v2/scrape", cost, ok=False)
            if cost > self.max_credits:
                self._trip_ceiling(f"firecrawl call cost {cost} credits")
            raise
        body = data.get("data") if isinstance(data, dict) else None
        body = body if isinstance(body, dict) else {}
        meta = body.get("metadata") if isinstance(body.get("metadata"), dict) else {}
        used = meta.get("creditsUsed")
        ok = isinstance(data, dict) and bool(data.get("success"))
        default_cost = self.STEALTH_SCRAPE_COST if self.stealth else self.SCRAPE_COST
        unreadable = "creditsUsed" in meta and type(used) is not int
        credits = used if type(used) is int else default_cost
        ledger_append("harvest-clip-body-batch", "/v2/scrape", credits, ok=ok)
        if unreadable:
            self._trip_ceiling(f"firecrawl call reported a non-integer creditsUsed ({type(used).__name__})")
        elif credits > self.max_credits:
            self._trip_ceiling(f"firecrawl call cost {credits} credits")
        if not ok:
            reason = classify_firecrawl_unavailable(None, str(data)[:500])
            if reason:
                self.mark_unavailable(reason)
                raise FirecrawlUnavailable(reason)
            raise RuntimeError(f"firecrawl success=false: {str(data)[:200]}")
        md = body.get("markdown")
        if not md or not isinstance(md, str) or not md.strip():
            raise RuntimeError("firecrawl returned empty markdown")
        self.served += 1
        return md


class BackendSpec(NamedTuple):
    """One registry row. `cls` has a `name` and `scrape(url) -> markdown`, and
    a `from_env(env, budget)` that returns an instance, or None when its key is
    missing. `cap` names the per-run limit it keeps (None = uncapped);
    `egress_host` is the host it sends URLs to (None = local), and must have a
    scripts/guardrails/egress-matrix.json row."""
    cls: type
    needs_key: bool
    cap: str | None
    egress_host: str | None

BACKEND_REGISTRY = {
    "local-headless": BackendSpec(LocalHeadlessClient, False, None, None),
    "firecrawl": BackendSpec(FirecrawlClient, True, "run-budget", "api.firecrawl.dev"),
}
DEFAULT_SCRAPE_BACKENDS = tuple(BACKEND_REGISTRY)
REMOVED_BACKENDS = ("jina",)
FETCH_STAMPS = (*BACKEND_REGISTRY, *REMOVED_BACKENDS)


def resolve_backend_names(names, label):
    """Every name must be in BACKEND_REGISTRY; an unknown one is an error
    naming the valid set."""
    unknown = [n for n in names if n not in BACKEND_REGISTRY]
    if unknown:
        raise ValueError(f"unknown {label} {','.join(unknown)} (valid: {', '.join(BACKEND_REGISTRY)})")
    return list(names)


def _env_int(env, key, default):
    raw = (env.get(key) or "").strip()
    if not raw:
        return default
    if not re.fullmatch(r"[0-9]+", raw):
        raise ValueError(f"{key} must be a non-negative integer, got {raw!r}")
    return int(raw)


def resolve_firecrawl_budget(flag, env):
    """Per-run firecrawl call cap: --firecrawl-budget wins, then
    HARVEST_FIRECRAWL_BUDGET, then the default."""
    return flag if flag is not None else _env_int(env, "HARVEST_FIRECRAWL_BUDGET", FIRECRAWL_DEFAULT_BUDGET)


def resolve_fetch_budget(flag, env):
    return flag if flag is not None else _env_int(env, "HARVEST_FETCH_BUDGET", FETCH_DEFAULT_BUDGET)


class BackendRoutes:
    """The vault's .harvest-backends lines. `error` is set when the file exists
    but cannot be read or parsed: the chain then refuses every URL (fail closed)."""

    def __init__(self, rules=(), actions=None, error=None):
        self.rules = list(rules)
        self.actions = actions or {}
        self.error = error

    def _first(self, url: str):
        cands = _norm_target(url)
        for text, rx in self.rules:
            if any(rx.fullmatch(c) for c in cands):
                return self.actions[text]
        return None

    def match(self, url: str):
        """(mode, names) of the FIRST matching line, else None. The URL and its
        canonical spelling are routed separately: the batch routes youtube.com,
        yt-scrapling-meta.py www.youtube.com, and one rule must reach both
        (one rule per site). When the spellings' lines differ, the result is
        `only=` the backends BOTH permit, so a backend either spelling refuses
        stays refused whatever the line order."""
        hits = [self._first(u) for u in dict.fromkeys((url, canonicalize(url) or url))]
        if all(h == hits[0] for h in hits):
            return hits[0]
        permitted = [n for n in BACKEND_REGISTRY
                     if all(h is None or (n in h[1]) == (h[0] == "only") for h in hits)]
        return ("only", permitted)


def load_backend_routes(vault: Path) -> BackendRoutes:
    """Read <vault>/.harvest-backends: `<url-glob> skip=a,b` or `<url-glob>
    only=a`, `#` starts a comment, the first matching line wins. Globs are
    matched exactly like .harvest-deny (_norm_target / _glob_to_regex). A
    missing file is no constraint; an unreadable file, a malformed line or an
    unknown backend name fails closed with a stderr line."""
    path = vault / ".harvest-backends"
    if not path.exists() and not path.is_symlink():
        return BackendRoutes()

    def fail(why):
        error = f".harvest-backends {why}; refusing every scrape (fail closed)"
        print(f"harvest-clip-body-batch: {error}", file=sys.stderr)
        return BackendRoutes(error=error)

    try:
        text = path.read_text(encoding="utf-8")
    except Exception as e:
        return fail(f"unreadable ({type(e).__name__})")
    rules, actions = [], {}
    for n, ln in enumerate(text.splitlines(), 1):
        ln = ln.split("#", 1)[0].strip()
        if not ln:
            continue
        parts = ln.split()
        mode, _, val = parts[-1].partition("=")
        if len(parts) != 2 or mode not in ("skip", "only"):
            return fail(f"line {n} is not `<url-glob> skip=a,b` or `<url-glob> only=a`")
        names = [x.strip() for x in val.split(",") if x.strip()]
        if not names:
            return fail(f"line {n} names no backend")
        try:
            resolve_backend_names(names, ".harvest-backends backend")
        except ValueError as e:
            return fail(f"line {n}: {e}")
        rules.append((parts[0], _glob_to_regex(_norm_target(parts[0], True)[0])))
        actions.setdefault(parts[0], (mode, names))
    return BackendRoutes(rules, actions)


class ScrapeChain:
    """Tries each backend in order; a backend that cannot run
    here is skipped, a failing one falls through to the next. `remaining` is the
    per-run cap on thin-body scrapes (process_clip decrements it); firecrawl
    additionally keeps its own cap, decremented per attempt. `routes` (the
    vault's .harvest-backends) narrows the chain per URL; HARVEST_SCRAPE_DENY
    already removed killed backends at build time, so a route can never re-add
    one."""

    def __init__(self, backends, budget, routes=None, charge_failures=False):
        self.backends = list(backends)
        self.remaining = budget
        self.routes = routes
        self.last_backend = None
        self.charge_failures = charge_failures

    def backends_for(self, url: str) -> list:
        if self.routes is None:
            return list(self.backends)
        if self.routes.error:
            return []
        hit = self.routes.match(url)
        if hit is None:
            return list(self.backends)
        mode, names = hit
        return [b for b in self.backends if (b.name in names) == (mode == "only")]

    def scrape(self, url: str) -> str:
        errors = []
        if self.routes is not None and self.routes.error:
            raise RuntimeError(f"scrape refused: {self.routes.error}")
        usable = self.backends_for(url)
        if not usable:
            raise RuntimeError("no scrape backend permitted for this URL (kill switch, .harvest-backends or no key)")
        fc_reason = None
        remote_refusal, remote_checked = None, False
        for b in usable:
            spec = BACKEND_REGISTRY.get(b.name)
            if spec is not None and spec.egress_host:
                if not remote_checked:
                    remote_refusal, remote_checked = _remote_refusal(url), True
                if remote_refusal:
                    errors.append(f"{b.name}: refused, {remote_refusal}")
                    continue
            if b.name == "firecrawl":
                if getattr(b, "unavailable", None):
                    fc_reason = b.unavailable
                    continue
                if b.remaining <= 0:
                    continue
                b.remaining -= 1
            try:
                md = b.scrape(url)
            except BackendNotImplemented as e:
                errors.append(f"{b.name}: {e}")
                continue
            except FirecrawlUnavailable as e:
                fc_reason = e.reason
                continue
            except NeedsLogin:
                raise
            except Exception as e:
                errors.append(f"{b.name}: {type(e).__name__}: {str(e)[:80]}")
                continue
            if asks_for_login(md):
                raise NeedsLogin()
            self.last_backend = b.name
            return md
        if fc_reason:
            raise FirecrawlUnavailable(fc_reason)
        raise RuntimeError("the page could not be read" + (f" ({'; '.join(errors)})" if errors else ""))


def with_saved_key(env):
    """env plus the Firecrawl key himmel keeps (scripts/lib/himmel-secrets); a key in env wins, and a server of your own gets only that one."""
    import subprocess
    name = "FIRECRAWL_API_KEY"
    roots = [Path(__file__).resolve().parents[4], *([Path(env["HIMMEL_REPO"])] if env.get("HIMMEL_REPO") else [])]
    root = next((r for r in roots if (r / "scripts/lib/himmel-secrets").is_file()), None)
    if env.get(name) or (env.get("FIRECRAWL_BASE_URL") or "").strip() or root is None:
        return env
    try:
        out = subprocess.run(["bash", str(root / "scripts/lib/himmel-secrets"), "get", "--root", str(root), name],
                             env=dict(env), stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return env
    return {**env, name: out.strip().partition("=")[2]}


def build_scrape_chain(env, budget, paid=True):
    """Build the chain from HARVEST_SCRAPE_BACKEND (comma list, default: the
    registry order). HARVEST_SCRAPE_DENY (comma list, or `all`) is a kill switch
    that removes backends whatever the order or routing says. A backend that
    needs a key and has none (firecrawl) is left out silently."""
    raw = (env.get("HARVEST_SCRAPE_BACKEND") or "").strip()
    names = [n.strip() for n in raw.split(",") if n.strip()] or list(DEFAULT_SCRAPE_BACKENDS)
    names = list(dict.fromkeys(names))
    resolve_backend_names(names, "HARVEST_SCRAPE_BACKEND")
    killed = [n.strip() for n in (env.get("HARVEST_SCRAPE_DENY") or "").split(",") if n.strip()]
    named = resolve_backend_names([n for n in killed if n != "all"], "HARVEST_SCRAPE_DENY")
    killed = set(BACKEND_REGISTRY) if "all" in killed else set(named)
    backends = []
    for n in names:
        if n in killed or (BACKEND_REGISTRY[n].needs_key and not paid):
            continue
        client = BACKEND_REGISTRY[n].cls.from_env(env, budget)
        if client is not None:
            backends.append(client)
    return ScrapeChain(backends, budget, charge_failures=not paid)


def parse_frontmatter(text: str):
    """Return (fm_dict, fm_raw, body, frontmatter_present_flag).
    Minimal YAML-ish parse for our shape: top-level key: value. No nested parsing."""
    if not text.startswith("---\n"):
        return None, "", text, False
    end = text.find("\n---\n", 4)
    if end < 0:
        return None, "", text, False
    fm_raw = text[4:end]
    body = text[end + 5:]
    fm = {}
    for line in fm_raw.split("\n"):
        m = re.match(r"^([a-zA-Z_][a-zA-Z0-9_]*):(.*)$", line)
        if m:
            fm[m.group(1)] = m.group(2).strip()
    return fm, fm_raw, body, True


def already_harvested(fm_raw: str) -> bool:
    return bool(re.search(r"^harvested_at:[\s]*\S", fm_raw, re.MULTILINE))


def stamped_thin(fm: dict, body: str) -> bool:
    """A clip-body harvest stamp over a thin body is a silent partial (the
    old gate accepted placeholders): it is re-checked instead of skipped for
    good. Other harvest skills wrote their own content and are left alone."""
    return (fm.get("harvest_skill") == "clip-body"
            and fm.get("harvest_status") in ("ok", "partial")
            and is_thin_clip(fm.get("source", ""), body))


def stamped_youtube_partial(fm: dict) -> bool:
    return fm.get("harvest_skill") == "youtube-scrapling" and fm.get("harvest_status") == "partial"


def flagged_thin_article(fm: dict) -> bool:
    return (fm.get("harvest_status") == "partial" and fm.get("harvest_flag") == "thin-body"
            and firecrawl_eligible(canonicalize((fm.get("source") or "").strip().strip('"')) or ""))


def reharvest_due(fm_raw: str, fm: dict, body: str) -> bool:
    if fm.get("harvest_skill") in FETCH_STAMPS and _FETCH_HEADING_RE.search(body):
        return junk_fetch_section(fm, body) is not None
    return (not already_harvested(fm_raw) or stamped_thin(fm, body) or flagged_thin_article(fm)
            or stamped_youtube_partial(fm))


ARTICLE_RETRY_MAX_AGE_DAYS = 2


def last_tried(path: Path) -> str:
    try:
        fm = parse_frontmatter(path.read_text(encoding="utf-8"))[0]
    except Exception:
        return ""
    return (fm or {}).get("harvest_defer_last", "")


def retry_order(path: Path) -> tuple:
    import datetime
    tried = last_tried(path)
    try:
        age = (datetime.date.fromisoformat(TODAY or datetime.date.today().isoformat())
               - datetime.date.fromisoformat(tried)).days
    except ValueError:
        return (1, "")
    return (0 if age > ARTICLE_RETRY_MAX_AGE_DAYS else 2, tried)


def insert_fm_lines(fm_raw: str, new_lines: list) -> str:
    """Insert zero-indent YAML key lines after the last existing non-empty
    frontmatter line, preserving existing content."""
    lines = fm_raw.split("\n")
    insert_idx = len(lines)
    for i in range(len(lines) - 1, -1, -1):
        if lines[i].strip():
            insert_idx = i + 1
            break
    return "\n".join(lines[:insert_idx] + new_lines + lines[insert_idx:])


def insert_markers(fm_raw: str, markers: dict) -> str:
    """Insert the harvest_* markers — the four core keys, plus the optional
    `harvest_flag` + `harvest_flag_detail` pair when the injection screen
    hit. A key already present in the frontmatter is REPLACED in place (the
    runbook's "replace in place, do NOT duplicate" contract — luna-ingest
    writes harvest_url_canonical, so a re-harvest must
    not emit a duplicate YAML key); any key not yet present is appended after
    the last existing top-level key. New keys are zero-indent YAML."""
    pairs = [
        ("harvested_at", f"harvested_at: {markers['harvested_at']}"),
        ("harvest_skill", f"harvest_skill: {markers['harvest_skill']}"),
        ("harvest_url_canonical", f'harvest_url_canonical: "{markers["harvest_url_canonical"]}"'),
        ("harvest_status", f"harvest_status: {markers['harvest_status']}"),
    ]
    if "harvest_flag" in markers:
        pairs.append(("harvest_flag", f"harvest_flag: {markers['harvest_flag']}"))
    if "harvest_flag_detail" in markers:
        pairs.append(("harvest_flag_detail", f"harvest_flag_detail: {markers['harvest_flag_detail']}"))
    lines = fm_raw.split("\n")
    seen = set()
    for i, line in enumerate(lines):
        for key, new_line in pairs:
            if re.match(rf"^{re.escape(key)}:", line):
                lines[i] = new_line
                seen.add(key)
                break
    remaining = [new_line for key, new_line in pairs if key not in seen]
    fm_replaced = "\n".join(lines)
    if not remaining:
        return fm_replaced
    return insert_fm_lines(fm_replaced, remaining)


def insert_frontmatter_pairs(fm_raw: str, pairs: list[tuple[str, str]], preserve_existing: set[str] | None = None) -> str:
    """Replace/add YAML frontmatter pairs while optionally preserving keys.

    Used for frontmatter-only marks that do not carry the full harvest marker
    set. New keys are appended with the same zero-indent style as harvest_*.
    """
    preserve_existing = preserve_existing or set()
    lines = fm_raw.split("\n")
    seen = set()
    filtered_pairs = list(pairs)
    for i, line in enumerate(lines):
        for key, new_line in filtered_pairs:
            if re.match(rf"^{re.escape(key)}:", line):
                seen.add(key)
                if key not in preserve_existing:
                    lines[i] = new_line
                break
    remaining = [new_line for key, new_line in filtered_pairs if key not in seen]
    fm_replaced = "\n".join(lines)
    if not remaining:
        return fm_replaced
    return insert_fm_lines(fm_replaced, remaining)


def persist_thin_partial(path: Path, text: str, fm: dict, fm_raw: str, body: str, gap_host: str | None, hits: list, is_instagram: bool = False) -> bool:
    """Write only frontmatter marks for a default thin-body partial.

    Body bytes must remain identical or the original file is restored. Existing
    harvest_enricher_gap, harvest_flag and ig_media_pending keys are preserved
    for idempotence and to avoid clobbering injection semantics.
    """
    pairs = [("harvest_status", "harvest_status: partial")]
    preserve = {"harvest_enricher_gap", "ig_media_pending"}
    if "harvest_flag" not in fm:
        if hits:
            pairs.append(("harvest_flag", "harvest_flag: injection-suspect"))
            pairs.append(("harvest_flag_detail", f"harvest_flag_detail: {','.join(hits)}"))
        else:
            pairs.append(("harvest_flag", "harvest_flag: thin-body"))
    elif hits and "harvest_flag_detail" not in fm and fm.get("harvest_flag") == "injection-suspect":
        pairs.append(("harvest_flag_detail", f"harvest_flag_detail: {','.join(hits)}"))
    if gap_host and "harvest_enricher_gap" not in fm:
        pairs.append(("harvest_enricher_gap", f"harvest_enricher_gap: {gap_host}"))
    if is_instagram and "ig_media_pending" not in fm and fm.get("media_enrichment_status") != "ok":
        pairs.append(("ig_media_pending", "ig_media_pending: true"))
    try:
        with _clip_lock(path, text):
            new_fm = insert_frontmatter_pairs(fm_raw, pairs, preserve_existing=preserve)
            _atomic_write(path, f"---\n{new_fm}\n---\n{body}")
            _dfm, _draw, disk_body, disk_ok = parse_frontmatter(path.read_text(encoding="utf-8"))
            if not disk_ok or disk_body != body:
                _atomic_write(path, text)
                return False
    except (TimeoutError, ClipChanged):
        return False
    return True

DEFER_ATTENTION_AFTER = 5
PENDING_REPORT = ".harvest-pending.md"


def bump_defer(path: Path) -> int | None:
    """Increment the clip's harvest_defer_count (frontmatter, so it survives
    the daily G-5 state rotation) and set harvest_needs_attention at the
    threshold. Frontmatter-only, G-3 body identity; None when the write was
    reverted."""
    import datetime
    text = path.read_text(encoding="utf-8")
    fm, fm_raw, body, ok = parse_frontmatter(text)
    if not ok:
        return None
    try:
        prev = int(fm.get("harvest_defer_count") or 0)
    except ValueError:
        prev = 0
    day = TODAY or datetime.date.today().isoformat()
    if prev and fm.get("harvest_defer_last") == day:
        return prev
    n = prev + 1
    pairs = [("harvest_status", "harvest_status: partial"),
             ("harvest_defer_count", f"harvest_defer_count: {n}"),
             ("harvest_defer_last", f"harvest_defer_last: {day}")]
    if n >= DEFER_ATTENTION_AFTER:
        pairs.append(("harvest_needs_attention", "harvest_needs_attention: true"))
    try:
        with _clip_lock(path, text):
            new_fm = insert_frontmatter_pairs(fm_raw, pairs)
            _atomic_write(path, f"---\n{new_fm}\n---\n{body}")
            _dfm, _draw, disk_body, disk_ok = parse_frontmatter(path.read_text(encoding="utf-8"))
            if not disk_ok or disk_body != body:
                _atomic_write(path, text)
                return None
    except (TimeoutError, ClipChanged):
        return None
    return n


def defer_suffix(n: int) -> str:
    if n >= DEFER_ATTENTION_AFTER:
        return f"; deferred {n}/{DEFER_ATTENTION_AFTER} -> needs-attention, no longer retried"
    return f"; deferred {n}/{DEFER_ATTENTION_AFTER}"


def pending_reason(fm: dict) -> str:
    for key in ("ig_media_pending", "x_media_pending"):
        if fm.get(key) == "true":
            return key
    if fm.get("harvest_enricher_gap"):
        return f"enricher-gap {fm['harvest_enricher_gap']}"
    return fm.get("harvest_flag") or "partial"


def write_pending_report(vault: Path, clips: list) -> tuple[int, int]:
    """Rebuild <vault>/.harvest-pending.md from the clips' own frontmatter, so
    it covers every pending clip regardless of --limit. Returns
    (deferred, needs_attention)."""
    deferred, attention = [], []
    for p in clips:
        try:
            fm, fm_raw, body, ok = parse_frontmatter(p.read_text(encoding="utf-8"))
        except Exception:
            continue
        if not ok or fm.get("harvest_status") != "partial":
            continue
        rel = p.relative_to(vault).with_suffix("").as_posix()
        line = f"- [[{rel}]] — {pending_reason(fm)}, deferred {fm.get('harvest_defer_count') or 0}/{DEFER_ATTENTION_AFTER}"
        if fm.get("harvest_skill") in FETCH_STAMPS and not reharvest_due(fm_raw, fm, body):
            attention.append(line + "; stored fetch needs manual review")
        else:
            (attention if fm.get("harvest_needs_attention") == "true" else deferred).append(line)
    out = [f"# Harvest pending — {TODAY}", "",
           "Deferred partials do not block .harvest.done; they are retried each run.", "",
           "## Deferred", ""] + (deferred or ["(none)"]) + [
           "", "## Needs attention", "",
           f"Deferred {DEFER_ATTENTION_AFTER}+ times or needs manual review. Fix the source or the clip, then remove harvest_needs_attention if present.", ""
           ] + (attention or ["(none)"])
    (vault / PENDING_REPORT).write_text("\n".join(out) + "\n", encoding="utf-8")
    return len(deferred), len(attention)


def persist_flag_only(path: Path, text: str, fm_raw: str, body: str, hits: list) -> bool:
    """Write ONLY the harvest_flag + harvest_flag_detail keys into the
    frontmatter (no harvest markers). G-3: re-read from disk, verify the
    body is byte-identical, revert to `text` on any mismatch. Returns True
    on a verified write, False after a revert. Shared by the skip/fail
    paths in process_clip and the --rescan-flags backfill."""
    try:
        with _clip_lock(path, text):
            new_fm = insert_fm_lines(fm_raw, [
                "harvest_flag: injection-suspect",
                f"harvest_flag_detail: {','.join(hits)}",
            ])
            _atomic_write(path, f"---\n{new_fm}\n---\n{body}")
            _dfm, _draw, disk_body, disk_ok = parse_frontmatter(path.read_text(encoding="utf-8"))
            if not disk_ok or disk_body != body:
                _atomic_write(path, text)
                return False
    except (TimeoutError, ClipChanged):
        return False
    return True


LOOK_KEY = "harvest_look"
NOT_LOOKED_AT = "not-looked-at"
WARNINGS = ("injection-suspect", "injection-advisory")
_NOT_LOOKED_RE = re.compile(rf"^{LOOK_KEY}:[ \t]*{NOT_LOOKED_AT}[ \t]*$", re.MULTILINE)


def frontmatter_now(path: Path) -> tuple:
    """(fm, fm_raw), or (None, "") for a note that cannot be read or has no frontmatter."""
    try:
        fm, fm_raw, _body, present = parse_frontmatter(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError):
        return None, ""
    return (fm, fm_raw) if present else (None, "")


def wants_look(fm, fm_raw: str, glyph: str) -> bool:
    """`fm` is the note before this run: a page no run has seen yet, a page that gets its text
    now, or one an earlier run could not look at. Never an old page that only stands there. A page
    that no run has stamped is looked at again while it waits in the inbox, also when it says
    `clean`: it may have brought that word along."""
    if fm is None:
        return False
    if fm.get(LOOK_KEY) == NOT_LOOKED_AT or glyph == "v":
        return True
    warned = fm.get(LOOK_KEY) == "orders" and fm.get("harvest_flag") in WARNINGS
    return not already_harvested(fm_raw) and "harvest_status" not in fm and not warned


def unlooked(clippings: Path) -> list:
    """The pages an earlier run marked as not looked at, wherever triage has moved them."""
    return [p for p in sorted(clippings.rglob("*.md"))
            if "_synthesis" not in p.relative_to(clippings).parts and _NOT_LOOKED_RE.search(frontmatter_now(p)[1])]


def write_look(path: Path, verdict: str, seen: str | None = None) -> str:
    """Write what the look found and return what now stands in the note, "" when nothing could be
    written. It only ever adds the warning: a flag that is there stays, and so does an earlier
    "orders". `seen` is the text the model read; a note that changed since then is not clean."""
    try:
        with _clip_lock(path):
            text = path.read_text(encoding="utf-8")
            fm, fm_raw, body, present = parse_frontmatter(text)
            if not present:
                return ""
            if fm.get(LOOK_KEY) == "orders":
                verdict = "orders"
            elif verdict == "clean" and text != seen:
                verdict = NOT_LOOKED_AT
            pairs = [(LOOK_KEY, f"{LOOK_KEY}: {verdict}")]
            if verdict == "orders" and fm.get("harvest_flag") not in WARNINGS:
                pairs += [("harvest_flag", "harvest_flag: injection-suspect"),
                          ("harvest_flag_detail", "harvest_flag_detail: hidden-orders")]
            marked = f"---\n{insert_frontmatter_pairs(fm_raw, pairs)}\n---\n{body}"
            if marked == text:
                return verdict
            _atomic_write(path, marked)
            _fm, _raw, disk_body, disk_ok = parse_frontmatter(path.read_text(encoding="utf-8"))
            if not disk_ok or disk_body != body:
                _atomic_write(path, text)
                return ""
    except (OSError, UnicodeDecodeError, TimeoutError, ClipChanged):
        return ""
    return verdict


def private_address(fm: dict, rules) -> bool:
    """True for a page whose address was refused before, is on the vault's private list, is or
    resolves to a private network, has a login in it, or cannot be read as an address."""
    source = fm.get("source", "").strip().strip("\"'")
    if rules.error or fm.get("harvest_status") == "refused_sensitivity":
        return True
    if not source:
        return False
    url = canonicalize(source)
    if url is None:
        return True
    spelled = urlparse(source)
    return bool(spelled.username or spelled.password or url_gate(source, rules) or url_gate(url, rules)
                or _remote_refusal(source))


def look_at_pages(vault: Path, pages: list, rules) -> list:
    """One look by the small model at each page; returns the pages that hide orders. Every page is
    marked as not looked at first, so that a run that ends early leaves no page unmarked."""
    pages = [p for p in pages if write_look(p, NOT_LOOKED_AT)]
    if not pages:
        return []
    not_ready = page_look.unready()
    model = "" if not_ready else page_look.model_id()
    closed = {folder: page_look.private(folder) for folder in {vault.resolve(), *(p.resolve().parent for p in pages)}}

    def one(page):
        if not_ready:
            return page, NOT_LOOKED_AT, not_ready
        if closed[vault.resolve()] or closed[page.resolve().parent]:
            return page, NOT_LOOKED_AT, "it lies in a private folder"
        try:
            seen = page.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError) as e:
            return page, NOT_LOOKED_AT, type(e).__name__
        if private_address(parse_frontmatter(seen)[0] or {}, rules):
            return page, NOT_LOOKED_AT, "its address is private"
        verdict, why = page_look.look(seen, model)
        return page, write_look(page, verdict, seen), why[0] if verdict == NOT_LOOKED_AT else "the note changed meanwhile"

    with ThreadPoolExecutor(6) as crew:
        looked = list(crew.map(one, pages))
    for page, verdict, why in looked:
        if verdict != "clean":
            print(f"PAGE-LOOK {page.relative_to(vault).as_posix()} -- "
                  + ("hidden orders to an AI; flagged" if verdict == "orders" else f"not looked at: {why}"))
    found = [page for page, verdict, _why in looked if verdict == "orders"]
    clean = sum(verdict == "clean" for _page, verdict, _why in looked)
    print(f"harvest-clip-body-batch: page look: {clean} clean, {len(found)} with hidden orders, "
          f"{len(looked) - clean - len(found)} not looked at (tried again on the next run)")
    return found


def _stamp_skipped(path: Path, text: str, fm_raw: str, body: str, canonical: str, dry_run: bool, status: str, hits: list | None = None) -> str:
    """Sets harvest_status: refused_sensitivity (harvest-clips.md Phase 2, a G-1
    deny) or needs_login, + harvest_url_canonical in the frontmatter, and the
    injection flag for `hits`, also in place of a flag that is none.
    Frontmatter-only (harvested_at stays unset); G-3 body check, reverts on
    mismatch. Returns a message suffix."""
    if dry_run:
        return " [dry-run]"
    pairs = [("harvest_status", f"harvest_status: {status}"),
             ("harvest_url_canonical", f'harvest_url_canonical: "{canonical}"')]
    if hits and not re.search(r"^harvest_flag:[ \t]*injection-(?:suspect|advisory)[ \t]*$", fm_raw, re.MULTILINE):
        pairs += [("harvest_flag", "harvest_flag: injection-suspect"),
                  ("harvest_flag_detail", f"harvest_flag_detail: {','.join(hits)}")]
    try:
        with _clip_lock(path, text):
            _atomic_write(path, f"---\n{insert_frontmatter_pairs(fm_raw, pairs)}\n---\n{body}")
            _d, _r, disk_body, disk_ok = parse_frontmatter(path.read_text(encoding="utf-8"))
            if not disk_ok or disk_body != body:
                _atomic_write(path, text)
                return " [status-write failed (G-3); reverted]"
    except (TimeoutError, ClipChanged):
        return " [status-write skipped: the clip changed or is locked; left untouched]"
    return f" [harvest_status: {status} written]"


def switched_off(clips, sources) -> dict:
    """{clip: words} for the unharvested clips that are left alone: the source is off, or the
    note has the user's own form."""
    off = {}
    for clip in sorted(clips):
        try:
            fm, fm_raw, body, present = parse_frontmatter(clip.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError):
            continue
        why = clip_settings.off_reason(sources, fm) if present and reharvest_due(fm_raw, fm, body) else None
        if why:
            off[clip] = why
    return off


def process_clip(path: Path, dry_run: bool, chain=None, url_rules=None, park=None) -> tuple[str, str, list]:
    """Return (glyph, message, injection_hits) per logging contract.

    injection_hits is returned STRUCTURALLY (not just embedded in the
    message) so main() can list flagged clips in the run report even when
    the harvest write itself failed — no substring sniffing on messages."""
    try:
        text = path.read_text(encoding="utf-8")
    except Exception as e:
        return ("x", f"failed (read): {e}", [])
    fm, fm_raw, body, fm_present = parse_frontmatter(text)
    if not fm_present:
        return ("o", "skipped (frontmatter): no closing --- delimiter", [])
    junk = junk_fetch_section(fm, body)
    if not reharvest_due(fm_raw, fm, body):
        return ("o", "skipped (already-harvested)", [])
    injection_hits = scan_clip(fm_raw, body)
    flag_suffix = ""
    if injection_hits:
        flag_suffix = f" [injection-suspect: {', '.join(injection_hits)}]"

    def flagged_early(glyph: str, msg: str) -> tuple[str, str, list]:
        """Skip/fail return that still PERSISTS the flag. /triage-clips
        keys ONLY off `harvest_flag:` frontmatter (it has no harvested-
        gate), so a flagged clip that exits via a skip/fail path must
        carry the flag or it reaches triage with full-body trust —
        the runbook's "never reaches /triage-clips unscreened" clause
        Frontmatter-only write; respects --dry-run;
        idempotent (clips already carrying harvest_flag are not rewritten)."""
        suffix = flag_suffix
        if injection_hits and "harvest_flag" not in fm:
            if dry_run:
                suffix += " [flag-write: dry-run]"
            elif persist_flag_only(path, text, fm_raw, body, injection_hits):
                suffix += " [harvest_flag written]"
            else:
                suffix += " [flag-write failed (G-3); reverted]"
        return (glyph, f"{msg}{suffix}", injection_hits)

    if fm.get("harvest_needs_attention") == "true":
        return flagged_early("o", f"skipped (needs-attention): deferred {fm.get('harvest_defer_count') or '?'} times; see {PENDING_REPORT}")
    source = fm.get("source", "").strip().strip('"')
    if not source:
        return flagged_early("o", "skipped (frontmatter): no source: field")
    canonical = canonicalize(source)
    if canonical is None:
        return flagged_early("x", f"failed (canonicalize): unparseable source URL: {source!r}")
    if '"' in canonical or "\n" in canonical:
        return flagged_early("x", f"failed (canonicalize): canonical URL contains unsafe chars: {canonical!r}")
    if is_github_url(canonical) and not is_github_blob_url(canonical) and not has_release_notes(canonical, body):
        return flagged_early("o", f"skipped (github-ingest needed; deferred to LLM): {canonical}")

    def thin_partial(note: str = "") -> tuple[str, str, list]:
        gap_host = enricher_gap_host(canonical)
        gap_suffix = f"; harvest_enricher_gap={gap_host}" if gap_host else ""
        is_instagram = _normalized_host(canonical) in {
            "instagram.com", "m.instagram.com"}
        ig_suffix = "; ig_media_pending=true" if is_instagram else ""
        if dry_run:
            return ("~", f"partial (thin-body): clipper captured only a skeleton{gap_suffix}{ig_suffix} [dry-run]{flag_suffix}", injection_hits)
        if persist_thin_partial(path, text, fm, fm_raw, body, gap_host, injection_hits, is_instagram):
            n = bump_defer(path)
            if n is None:
                return ("x", f"failed (G-3): defer-count write altered body; reverted{flag_suffix}", injection_hits)
            return ("~", f"partial (thin-body): clipper captured only a skeleton{gap_suffix}{ig_suffix}{note}{defer_suffix(n)}{flag_suffix}", injection_hits)
        return ("x", f"failed (G-3): thin-body frontmatter mark altered body; reverted{flag_suffix}", injection_hits)

    def waiting_partial(msg: str) -> tuple[str, str, list]:
        is_instagram = _normalized_host(canonical) in {"instagram.com", "m.instagram.com"}
        if persist_thin_partial(path, text, fm, fm_raw, body, enricher_gap_host(canonical), injection_hits, is_instagram):
            return ("~", f"{msg}{flag_suffix}", injection_hits)
        return ("x", f"failed (G-3): thin-body frontmatter mark altered body; reverted{flag_suffix}", injection_hits)

    needs_text = junk or is_thin_body(body) or flagged_thin_article(fm)
    if needs_text and fm.get("harvest_status") == "needs_login":
        return flagged_early("o", f"skipped (needs a login, not read): {canonical}")
    if chain is not None and firecrawl_eligible(canonical) and needs_text:
        denied = url_gate(canonical, url_rules)
        if denied:
            return flagged_early("o", f"skipped (sensitivity): {denied}{_stamp_skipped(path, text, fm_raw, body, canonical, dry_run, 'refused_sensitivity')}")
        if dry_run:
            return ("v", f"would fetch via the scrape chain (thin-body escalation): {canonical} [dry-run]{flag_suffix}", injection_hits)
        if chain.remaining <= 0:
            return waiting_partial("partial (thin-body): scrape budget exhausted this run; re-run to retry")
        try:
            md = chain.scrape(as_spelled(source, canonical))
            reason = unusable_fetch_reason(md)
            if reason:
                raise RuntimeError(reason)
            md = strip_render_data(md)
        except FirecrawlUnavailable as e:
            if park is not None:
                park(path, e.reason)
            return waiting_partial(f"partial (thin-body): deferred: firecrawl-unavailable ({e.reason}); parked, retried first once credits return")
        except NeedsLogin as e:
            if getattr(chain, "charge_failures", False):
                chain.remaining -= 1
            note = _stamp_skipped(path, text, fm_raw, body, canonical, dry_run, "needs_login", injection_hits)
            return ("o", f"skipped ({e}): {canonical}{note}{flag_suffix}", injection_hits)
        except Exception as e:
            if getattr(chain, "charge_failures", False):
                chain.remaining -= 1
            return thin_partial(f"; fetch failed ({type(e).__name__}: {str(e)[:120]}); re-run to retry")
        chain.remaining -= 1
        try:
            on_disk = path.read_text(encoding="utf-8")
        except Exception as e:
            return ("x", f"failed (post-fetch read, credit spent): {e}", injection_hits)
        if on_disk != text:
            return ("~", "partial (thin-body): the clip changed while it was fetched; nothing written (credit spent), re-run to retry", injection_hits)
        served_by = getattr(chain, "last_backend", None) or "firecrawl"
        article = md.replace("\r\n", "\n").replace("\r", "\n").strip()
        digest = hashlib.sha256(article.encode()).hexdigest()
        section = (
            f"## Harvested content\n"
            f"<!-- harvest-clips {TODAY} via {served_by} chars={len(article)} sha256={digest} ({canonical}) -->\n\n"
            f"{article}\n\n"
        )
        if junk:
            start, end = junk
            new_body = body[:start] + section + body[end:]
        else:
            new_body, insert_ok = insert_harvested_section(body, section)
            if not insert_ok:
                return ("x", "failed (G-3, credit spent): firecrawl insert altered original body content", injection_hits)
        fc_hits = scan_injection(md)
        merged_hits = injection_hits + [h for h in fc_hits if h not in injection_hits]
        markers = {
            "harvested_at": TODAY,
            "harvest_skill": served_by,
            "harvest_url_canonical": canonical,
            "harvest_status": "ok",
        }
        if merged_hits:
            markers["harvest_flag"] = "injection-suspect"
            markers["harvest_flag_detail"] = ",".join(merged_hits)
        new_fm = insert_markers(fm_raw, markers)
        if not merged_hits:
            new_fm = re.sub(r"^harvest_flag:[ \t]*thin-body[ \t]*\n?", "", new_fm, flags=re.MULTILINE)
        new_text = f"---\n{new_fm}\n---\n{new_body}"
        try:
            with _clip_lock(path, text):
                try:
                    _atomic_write(path, new_text)
                    disk_text = path.read_text(encoding="utf-8")
                except Exception as e:
                    _revert(path, text)
                    return ("x", f"failed (write, credit spent): {e}; reverted", merged_hits)
                _dfm, disk_fm_raw, disk_body, disk_present = parse_frontmatter(disk_text)
                if not disk_present or disk_body != new_body:
                    _revert(path, text)
                    return ("x", "failed (G-3, credit spent): firecrawl post-write body mismatch; reverted", merged_hits)
                try:
                    import yaml  # type: ignore
                    yaml.safe_load(disk_fm_raw)
                except ImportError:
                    pass
                except Exception as e:
                    _revert(path, text)
                    return ("x", f"failed (frontmatter-yaml-write, credit spent): {e}; reverted", merged_hits)
        except (TimeoutError, ClipChanged) as e:
            return ("~", f"partial (thin-body): {e}; nothing written (credit spent), re-run to retry", injection_hits)
        except Exception as e:
            return ("x", f"failed (write, credit spent): {e}; nothing written", merged_hits)
        fc_suffix = f" [injection-suspect: {', '.join(merged_hits)}]" if merged_hits else ""
        return ("v", f"harvested via {served_by}, {len(md.encode('utf-8'))}b fetched (thin-body escalation), harvest_status=ok{fc_suffix}", merged_hits)

    yt_miss = ""
    yt = YT_WATCH_RE.match(canonical)
    yt_partial = stamped_youtube_partial(fm)
    if yt and (yt_partial or is_thin_body(body)):
        if dry_run:
            return ("v", f"would harvest via youtube-scrapling ({'partial retry' if yt_partial else 'thin-body'}): {canonical} [dry-run]{flag_suffix}", injection_hits)
        vault = next((q.parent for q in path.parents if q.name == "Clippings"), None)
        out, reason = youtube_scrapling(yt.group(1), vault)
        if out is not None and out.get("transcript"):
            old = _HARVESTED_SECTION_RE.search(body) if yt_partial else None
            base = body[:old.start()] + body[old.end():] if old else body
            return write_youtube_harvest(path, text, fm_raw, base, canonical, out, injection_hits)
        if out is not None:
            reason = f"transcript unavailable ({out.get('transcript_error') or 'transcript_empty'})"
        yt_miss = f"; youtube-scrapling: {reason}"

    if junk or yt_partial or is_thin_clip(canonical, body) or flagged_thin_article(fm):
        return thin_partial(yt_miss)

    markers = {
        "harvested_at": TODAY,
        "harvest_skill": "clip-body",
        "harvest_url_canonical": canonical,
        "harvest_status": "ok",
    }
    if injection_hits:
        markers["harvest_flag"] = "injection-suspect"
        markers["harvest_flag_detail"] = ",".join(injection_hits)
    new_fm = insert_markers(fm_raw, markers)
    new_text = f"---\n{new_fm}\n---\n{body}"
    if dry_run:
        body_bytes = len(body.encode("utf-8"))
        return ("v", f"harvested via clip-body, {body_bytes}b content (clip-body, no fetch), harvest_status=ok{flag_suffix} [dry-run]", injection_hits)
    try:
        with _clip_lock(path, text):
            _atomic_write(path, new_text)
            try:
                disk_text = path.read_text(encoding="utf-8")
            except Exception as e:
                _atomic_write(path, text)
                return ("x", f"failed (post-write read): {e}; reverted{flag_suffix}", injection_hits)
            disk_fm, disk_fm_raw, disk_body, disk_fm_present = parse_frontmatter(disk_text)
            if not disk_fm_present:
                _atomic_write(path, text)
                return ("x", f"failed (G-3 / parse): post-write file lost frontmatter; reverted{flag_suffix}", injection_hits)
            if disk_body != body:
                _atomic_write(path, text)
                return ("x", f"failed (G-3): post-write body differs from pre-write; reverted{flag_suffix}", injection_hits)
            try:
                import yaml  # type: ignore
                yaml.safe_load(disk_fm_raw)
            except ImportError:
                pass
            except Exception as e:
                _atomic_write(path, text)
                return ("x", f"failed (frontmatter-yaml-write): {e}; reverted{flag_suffix}", injection_hits)
    except (TimeoutError, ClipChanged) as e:
        return ("~", f"partial (clip-body): {e}; nothing written, re-run to retry{flag_suffix}", injection_hits)
    body_bytes = len(body.encode("utf-8"))
    return ("v", f"harvested via clip-body, {body_bytes}b content (clip-body, no fetch), harvest_status=ok{flag_suffix}", injection_hits)


def run_scan_only(path: Path) -> int:
    """--scan-only: machine-parseable single-file injection scan — the
    mechanical executor for harvest-clips.md Phase 4.5. Prints one matched
    pattern-class name per line. Exit 0 = clean, 1 = hits, 2 = error."""
    try:
        text = path.read_text(encoding="utf-8")
    except Exception as e:
        print(f"scan-only: cannot read {path}: {e}", file=sys.stderr)
        return 2
    _fm, fm_raw, body, fm_present = parse_frontmatter(text)
    hits = scan_clip(fm_raw, body) if fm_present else scan_injection(text)
    for name in hits:
        print(name)
    return 1 if hits else 0


def run_rescan_flags(clips: list, vault: Path, dry_run: bool) -> int:
    """--rescan-flags: one-time backfill — clips harvested BEFORE the
    injection screen shipped were never scanned. Scan body + frontmatter
    of already-harvested clips; on hits add ONLY the harvest_flag +
    harvest_flag_detail keys (no other mutation; body byte-identical or
    revert). Respects --dry-run. Clips already carrying harvest_flag are
    left untouched (operator may have cleared/kept it deliberately —
    re-adding would fight the review loop)."""
    scanned = flagged = failed = 0
    for clip in clip_queue.tracking(clips, enabled=not dry_run):
        relpath = clip.relative_to(vault).as_posix()
        try:
            text = clip.read_text(encoding="utf-8")
        except Exception as e:
            print(f"FAIL {relpath} -- failed (read): {e}", file=sys.stderr)
            failed += 1
            continue
        fm, fm_raw, body, fm_present = parse_frontmatter(text)
        if not fm_present or not already_harvested(fm_raw):
            continue
        if "harvest_flag" in fm:
            continue
        scanned += 1
        hits = scan_clip(fm_raw, body)
        if not hits:
            continue
        flagged += 1
        if dry_run:
            print(f"FLAG {relpath} -- [injection-suspect: {', '.join(hits)}] [dry-run]")
            continue
        if not persist_flag_only(clip, text, fm_raw, body, hits):
            print(f"FAIL {relpath} -- failed (G-3): rescan write altered body; reverted", file=sys.stderr)
            failed += 1
            continue
        print(f"FLAG {relpath} -- [injection-suspect: {', '.join(hits)}]")
    print(
        f"\nharvest-clip-body-batch --rescan-flags: {scanned} scanned, "
        f"{flagged} flagged, {failed} failed. (dry_run={dry_run})"
    )
    if dry_run:
        print("  (DRY-RUN — no files modified)")
    return 4 if failed else 0


def write_done_marker(vault: Path, clips: list, failed: int) -> None:
    """harvest-clips.md G-8: the batch tool writes only
    a PROVISIONAL marker (.harvest.done.provisional, timestamp + batch hash,
    atomically); the run promotes it at G-8 (a rename). A run that is
    killed or aborts before G-8 therefore leaves no .harvest.done and downstream
    stays gated closed. A run with a FAIL removes any marker of either kind."""
    import datetime
    import hashlib
    import os
    marker = vault / ".harvest.done"
    provisional = vault / ".harvest.done.provisional"
    if failed:
        marker.unlink(missing_ok=True)
        provisional.unlink(missing_ok=True)
        return
    rels = "\n".join(c.relative_to(vault).as_posix() for c in clips)
    batch_hash = hashlib.sha256(rels.encode("utf-8")).hexdigest()[:16]
    ts = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    tmp = vault / f".harvest.done.tmp.{os.getpid()}"
    tmp.write_text(f"{ts} {batch_hash}\n", encoding="utf-8")
    os.replace(tmp, provisional)
    print(f"harvest-clip-body-batch: wrote .harvest.done.provisional ({batch_hash}); "
          "G-8 renames it to .harvest.done")


def silent_partial_marks(fm: dict, body: str) -> tuple[list, list]:
    """(reasons, frontmatter pairs) for a note stamped ok over a partial
    capture; ([], []) when it is not one. The rules are independent: one note
    can carry a thin body and an uncaptured thread."""
    reasons, pairs = [], []
    harvest_ok = fm.get("harvest_status") == "ok"
    if harvest_ok and fm.get("harvest_skill") == "clip-body" and is_thin_clip(fm.get("source", ""), body):
        reasons.append("thin-body")
    elif harvest_ok and fm.get("harvest_skill") == "youtube-scrapling" and "_Transcript unavailable" in body:
        reasons.append("transcript-unavailable")
    elif harvest_ok and junk_fetch_section(fm, body):
        reasons.append("junk-fetch")
    if reasons:
        pairs.append(("harvest_status", "harvest_status: partial"))
        if "harvest_flag" not in fm:
            flag = "thin-body" if reasons[0] == "junk-fetch" else reasons[0]
            pairs.append(("harvest_flag", f"harvest_flag: {flag}"))
    if fm.get("enrichment_status") == "ok" and fm.get("needs_thread") == "true":
        reasons.append("thread-not-captured")
        pairs.append(("enrichment_status", "enrichment_status: partial"))
        if fm.get("last_error") in (None, "", "null"):
            pairs.append(("last_error", "last_error: thread_not_captured"))
    return reasons, pairs


def run_reflag_silent_partials(vault: Path, dry_run: bool, limit: int = 0) -> int:
    """--reflag-silent-partials: one-time backfill over EVERY clip, _done/ and
    _evidence/ included (the loss is already archived there). Notes stamped
    ok over a template-only body, an unavailable transcript or an uncaptured
    thread get partial marks. Frontmatter only; body byte-identical or revert;
    idempotent (a partial note is not matched again)."""
    clips = sorted(
        p for p in (vault / "Clippings").rglob("*.md")
        if "_synthesis" not in p.relative_to(vault / "Clippings").parts and p.name != "_deferred.md"
    )
    counts: dict = {}
    notes = failed = skipped = 0
    for clip in clip_queue.tracking(clips, enabled=not dry_run):
        relpath = clip.relative_to(vault).as_posix()
        try:
            raw = clip.read_bytes()
            text = raw.decode("utf-8")
        except Exception as e:
            print(f"FAIL {relpath} -- failed (read): {e}", file=sys.stderr)
            failed += 1
            continue
        fm, fm_raw, body, fm_present = parse_frontmatter(text)
        if not fm_present:
            continue
        reasons, pairs = silent_partial_marks(fm, body)
        if not reasons:
            continue
        if limit > 0 and notes >= limit:
            break
        reason = "+".join(reasons)
        if b"\r" in raw:
            print(f"SKIP {relpath} -- silent partial ({reason}) but CRLF; left untouched", file=sys.stderr)
            skipped += 1
            continue
        notes += 1
        for r in reasons:
            counts[r] = counts.get(r, 0) + 1
        if dry_run:
            print(f"PART {relpath} -- silent partial ({reason}) [dry-run]")
            continue
        try:
            with _clip_lock(clip):
                changed = clip.read_bytes() != raw
                if not changed:
                    _atomic_write(clip, f"---\n{insert_frontmatter_pairs(fm_raw, pairs)}\n---\n{body}")
                    _dfm, _draw, disk_body, disk_ok = parse_frontmatter(clip.read_text(encoding="utf-8"))
                    if not disk_ok or disk_body != body:
                        _atomic_write(clip, text)
                        changed = None
        except TimeoutError as e:
            print(f"SKIP {relpath} -- {e}; left untouched", file=sys.stderr)
            skipped += 1
            notes -= 1
            for r in reasons:
                counts[r] -= 1
            continue
        if changed:
            print(f"SKIP {relpath} -- changed since it was read; left untouched", file=sys.stderr)
            skipped += 1
            notes -= 1
            for r in reasons:
                counts[r] -= 1
            continue
        if changed is None:
            print(f"FAIL {relpath} -- failed (G-3): reflag write altered body; reverted", file=sys.stderr)
            failed += 1
            continue
        print(f"PART {relpath} -- silent partial ({reason})")
    print(
        f"\nharvest-clip-body-batch --reflag-silent-partials: {notes} silent partials "
        f"({', '.join(f'{k}={v}' for k, v in sorted(counts.items())) or 'none'}), {failed} failed, {skipped} skipped. (dry_run={dry_run})"
    )
    if dry_run:
        print("  (DRY-RUN — no files modified)")
    return 4 if failed else 0


def _clip_backup_root() -> Path:
    state = os.environ.get("LUNA_STATE_DIR") or os.path.join(
        os.environ.get("XDG_STATE_HOME") or os.path.join(Path.home(), ".local", "state"), "luna")
    return Path(state) / "clip-backups"


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


class ClipKept(Exception):
    pass


def _free_name(clip: Path) -> Path:
    fd, name = tempfile.mkstemp(dir=clip.parent, prefix=f"{clip.name}.kept-")
    os.close(fd)
    return Path(name)


def _linkable(clip: Path) -> None:
    probe = _free_name(clip)
    probe.unlink()
    try:
        os.link(clip, probe)
    except OSError as e:
        raise OSError(f"this folder cannot hold hard links, so the note cannot be replaced safely ({e})") from e
    probe.unlink()


def _put_by(aside: Path, keep: Path) -> Path:
    """Move the replaced file out of the vault; it is never deleted, so a save
    that still arrives through an open handle stays in it."""
    try:
        keep.parent.mkdir(parents=True, exist_ok=True)
        os.replace(aside, keep)
    except OSError:
        return aside
    return keep


def _replace_keeping(clip: Path, expect: bytes, new_text: str, keep: Path) -> Path:
    """Write `new_text` over `clip` only if it still holds `expect`. Returns
    where the replaced file went."""
    _linkable(clip)
    staged, aside = _free_name(clip), None
    try:
        aside = _free_name(clip)
        _atomic_write(staged, new_text)
        os.chmod(staged, stat.S_IMODE(clip.stat().st_mode))
        os.replace(clip, aside)
        taken = aside.read_bytes()
        os.link(staged if taken == expect else aside, clip)
    except BaseException as e:
        moved = aside is not None and aside.stat().st_size > 0
        if moved and isinstance(e, FileExistsError):
            raise ClipKept(f"the note was saved while it was written; the earlier text is kept in {_put_by(aside, keep)}") from e
        if moved:
            try:
                os.link(aside, clip)
            except OSError:
                print(f"the note is kept in {aside}", file=sys.stderr)
        if aside is not None and clip.exists() and (not moved or clip.samefile(aside)):
            aside.unlink()
        raise
    finally:
        staged.unlink(missing_ok=True)
    if taken != expect:
        if clip.samefile(aside):
            aside.unlink()
        raise ClipChanged("the clip changed since it was read")
    held = _put_by(aside, keep)
    if held.read_bytes() != expect:
        raise ClipKept(f"an editor saved during the write; that text is kept in {held}")
    return held


def run_strip_render_data(folder: Path, apply: bool, limit: int = 0) -> int:
    """--strip-render-data: cut rendering data out of the fetched text of the
    stored clips under `folder`. A note is changed only when both ends of its
    fetched text are certain, and its original is saved first."""
    found = changed = failed = skipped = 0
    run_dir, notes = None, []
    for clip in sorted(p for p in folder.rglob("*.md") if p.is_file() and not p.is_symlink()):
        rel = clip.relative_to(folder).as_posix()
        try:
            data = clip.read_bytes()
            text = data.decode("utf-8")
        except (OSError, UnicodeError) as e:
            print(f"FAIL {rel} -- failed (read): {e}", file=sys.stderr)
            failed += 1
            continue
        plain = text.replace("\r\n", "\n")
        _fm, _fm_raw, body, fm_present = parse_frontmatter(plain)
        span = fetched_span(body, (_fm.get("source") or "").strip().strip('"')) if fm_present else None
        if span is None:
            continue
        fetched = body[span[0]:span[1]]
        kept = strip_render_data(fetched)
        if kept == fetched:
            continue
        why = span[2]
        crlf = "\r" not in plain and text == plain.replace("\n", "\r\n")
        if not why and "\r" in text and not crlf:
            why = "mixed line ends"
        if not why and not kept.strip():
            why = "nothing but rendering data, fetch it again"
        if not why and strip_render_data(kept) != kept:
            why = "a second run would cut more"
        if why:
            print(f"SKIP {rel} -- left untouched ({why})")
            skipped += 1
            continue
        if limit > 0 and found >= limit:
            break
        found += 1
        note = f"{len(fetched) - len(kept)} of {len(fetched)} fetched characters are page rendering data"
        if not apply:
            print(f"DATA {rel} -- {note} [dry-run]")
            continue
        at = len(plain) - len(body) + span[0]
        new_text = plain[:at] + kept + plain[at + len(fetched):]
        if crlf:
            new_text = new_text.replace("\n", "\r\n")
        try:
            with clip_queue.tracked(clip, enqueue_only=True), _clip_lock(clip, plain):
                if run_dir is None:
                    root = _clip_backup_root()
                    root.mkdir(parents=True, exist_ok=True)
                    run_dir = Path(tempfile.mkdtemp(prefix=time.strftime("%Y%m%d-%H%M%S-"), dir=root))
                backup = run_dir / "files" / rel
                backup.parent.mkdir(parents=True, exist_ok=True)
                _atomic_write(backup, text)
                notes.append({"path": rel, "before": _sha(data), "after": _sha(new_text.encode("utf-8")),
                              "mode": stat.S_IMODE(clip.stat().st_mode)})
                _atomic_write(run_dir / "manifest.json", json.dumps({"folder": str(folder.resolve()), "notes": notes}, indent=1))
                held = _replace_keeping(clip, data, new_text, run_dir / "replaced" / rel)
                notes[-1]["done"] = True
                _atomic_write(run_dir / "manifest.json", json.dumps({"folder": str(folder.resolve()), "notes": notes}, indent=1))
                if held.parent == clip.parent:
                    print(f"NOTE {rel} -- the replaced file stays beside the note as {held.name}")
        except ClipKept as e:
            print(f"FAIL {rel} -- {e}", file=sys.stderr)
            failed += 1
            continue
        except (ClipChanged, TimeoutError) as e:
            print(f"SKIP {rel} -- {e}; left untouched")
            skipped += 1
            continue
        except OSError as e:
            print(f"FAIL {rel} -- failed (write): {e}", file=sys.stderr)
            failed += 1
            continue
        changed += 1
        print(f"DATA {rel} -- {note}; cut")
    print(f"\nharvest-clip-body-batch --strip-render-data: {found} found, {changed} changed, "
          f"{failed} failed, {skipped} skipped. (dry_run={not apply})")
    if not apply:
        print("  (DRY-RUN: no files modified; --apply cuts the blocks)")
    elif run_dir is not None:
        print(f"  originals saved; to put them back: {folder.parent} --restore {run_dir}")
    return 4 if failed else 0


def run_restore_render_data(run_dir: Path, vault: Path, dry_run: bool = False) -> int:
    """--restore: put back the originals one --strip-render-data run saved. A
    note that was changed since that run is named and left alone."""
    try:
        manifest = json.loads((run_dir / "manifest.json").read_text(encoding="utf-8"))
    except (OSError, ValueError) as e:
        print(f"harvest-clip-body-batch --restore: no readable manifest in {run_dir}: {e}", file=sys.stderr)
        return 2
    restored = left = 0
    clippings = (vault / "Clippings").resolve()
    if Path(manifest.get("folder") or "") != clippings:
        print(f"harvest-clip-body-batch --restore: that run repaired {manifest.get('folder')}, not {clippings}; nothing written", file=sys.stderr)
        return 2

    warned = False

    def mark(note, done):
        """"done" is absent from a note only while its file may be missing. A
        folder that takes no mark does not stop the notes from going back."""
        nonlocal warned
        if done:
            note["done"] = True
        else:
            note.pop("done", None)
        try:
            _atomic_write(run_dir / "manifest.json", json.dumps(manifest, indent=1))
        except OSError as e:
            if not warned:
                print(f"NOTE {run_dir} cannot be written ({e}); the notes go back, the run keeps no mark of it", file=sys.stderr)
            warned = True

    for note in manifest["notes"]:
        clip = clippings / note["path"]
        if ".." in Path(note["path"]).parts or clip.suffix != ".md" or clip.is_symlink() or not clip.resolve().is_relative_to(clippings):
            print(f"SKIP {note['path']} -- not a note under {clippings}; left untouched")
            left += 1
            continue
        try:
            original = (run_dir / "files" / note["path"]).read_bytes()
            if not clip.exists() and _sha(original) == note["before"]:
                lost = [p for p in clip.parent.glob(glob.escape(clip.name) + ".kept-*") if p.read_bytes() == original]
                if note.get("done") or not lost:
                    print(f"SKIP {note['path']} -- deleted or moved since that run; its original is in {run_dir / 'files' / note['path']}")
                    left += 1
                    continue
                if dry_run:
                    print(f"WOULD BACK {note['path']} (missing)")
                    continue
                staged = _free_name(clip)
                try:
                    staged.write_bytes(original)
                    os.chmod(staged, note.get("mode", 0o600))
                    os.link(staged, clip)
                finally:
                    staged.unlink(missing_ok=True)
                mark(note, True)
                restored += 1
                print(f"BACK {note['path']} (it was missing)")
                continue
            current = clip.read_bytes()
            if current == original:
                if not dry_run:
                    mark(note, True)
                continue
            if _sha(current) != note["after"] or _sha(original) != note["before"]:
                print(f"SKIP {note['path']} -- changed since that run; left untouched")
                left += 1
                continue
            if dry_run:
                print(f"WOULD BACK {note['path']}")
                continue
            with clip_queue.tracked(clip, enqueue_only=True), _clip_lock(clip, current.decode("utf-8").replace("\r\n", "\n")):
                mark(note, False)
                held = _replace_keeping(clip, current, original.decode("utf-8"),
                                        run_dir / "replaced-by-restore" / f"{note['path']}.{time.time_ns()}")
                mark(note, True)
                if held.parent == clip.parent:
                    print(f"NOTE {note['path']} -- the replaced file stays beside the note as {held.name}")
        except (ClipChanged, ClipKept, TimeoutError, OSError) as e:
            if not dry_run and clip.exists():
                mark(note, True)
            print(f"FAIL {note['path']} -- {e}", file=sys.stderr)
            left += 1
            continue
        restored += 1
        print(f"BACK {note['path']}")
    print(f"\nharvest-clip-body-batch --restore: {restored} restored, {left} left.")
    return 4 if left else 0


def evidence_retry_host(canonical: str) -> bool:
    return firecrawl_eligible(canonical) or bool(YT_WATCH_RE.match(canonical))


def evidence_clips(clippings: Path) -> tuple[list, list]:
    retry, partials = [], []
    root = clippings / "_evidence"
    if not root.is_dir():
        return retry, partials
    for p in sorted(root.rglob("*.md")):
        if "_rejected" in p.relative_to(root).parts:
            continue
        try:
            fm, fm_raw, body, ok = parse_frontmatter(p.read_text(encoding="utf-8"))
        except Exception:
            continue
        if not ok or fm.get("harvest_status") != "partial":
            continue
        partials.append(p)
        if fm.get("harvest_needs_attention") == "true" or not reharvest_due(fm_raw, fm, body):
            continue
        canonical = canonicalize((fm.get("source") or "").strip().strip('"')) or ""
        if evidence_retry_host(canonical):
            retry.append(p)
    return retry, partials


def run_in_scrapling_venv(chain):
    """Scrapling lives in its own venv, which is seldom the python that started
    this run. Start the run again there, so that local-headless can read."""
    import importlib.util
    venv = Path(os.environ.get("HOME") or Path.home()) / ".himmel" / "scrapling-venv"
    py = venv / "bin" / "python"
    if (any(b.name == "local-headless" for b in chain.backends) and importlib.util.find_spec("scrapling") is None
            and py.exists() and Path(sys.prefix).resolve() != venv.resolve()):
        os.execv(py, [str(py), str(Path(__file__).resolve()), *sys.argv[1:]])


def main():
    global TODAY
    ap = argparse.ArgumentParser()
    ap.add_argument("vault", type=Path, nargs="?")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--limit", type=int, default=0, help="0 = no limit")
    ap.add_argument("--date", default=None, help="Override TODAY (default: system)")
    ap.add_argument("--scan-only", type=Path, default=None, metavar="FILE",
                    help="Injection-scan one file; one hit class per line. "
                         "Exit 0=clean, 1=hits, 2=error.")
    ap.add_argument("--rescan-flags", action="store_true",
                    help="Backfill: scan already-harvested clips, add only "
                         "harvest_flag/_detail on hits.")
    ap.add_argument("--reflag-silent-partials", action="store_true",
                    help="Backfill: mark clips (_done/ included) stamped ok over a "
                         "template-only body, an unavailable transcript, an "
                         "uncaptured thread or a fetched bot-check notice as partial. "
                         "Frontmatter only; --limit N caps the clips changed.")
    ap.add_argument("--extract-body-repos", action="store_true",
                    help="Extract GitHub owner/repo links from clip bodies, match existing vault notes, "
                         "rank missing candidates, and stamp body_repos_extracted only with "
                         "--resolve-redirects and without --dry-run.")
    ap.add_argument("--resolve-redirects", action="store_true",
                    help="With --extract-body-repos: resolve canonical repo names and stars via gh api.")
    ap.add_argument("--api-budget", type=int, default=20,
                    help="With --extract-body-repos --resolve-redirects: max gh api calls per run (default 20).")
    ap.add_argument("--stamp-limit", type=int, default=50,
                    help="With --extract-body-repos --resolve-redirects: max clips stamped per run (default 50).")
    ap.add_argument("--strip-render-data", action="store_true",
                    help="Repair: cut page rendering data from the fetched text of "
                         "stored clips. Lists only, unless --apply; --limit N caps "
                         "the notes changed.")
    ap.add_argument("--apply", action="store_true",
                    help="With --strip-render-data: write, saving each original first.")
    ap.add_argument("--restore", type=Path, default=None, metavar="DIR",
                    help="Put back the originals saved by one --strip-render-data run.")
    ap.add_argument("--fetch-budget", type=int, default=None,
                    help="Max clips fetched per default run (one unit per clip, whatever "
                         "the number of rungs tried). "
                         f"Default HARVEST_FETCH_BUDGET, else {FETCH_DEFAULT_BUDGET}.")
    ap.add_argument("--firecrawl-thin", action="store_true",
                    help="Escalation: after the free rung (local headless, which every run "
                         "already tries), also use the paid firecrawl rung for thin-body "
                         "article/web clips (needs FIRECRAWL_API_KEY). "
                         "Off by default — conserves the free-tier credits.")
    ap.add_argument("--firecrawl-budget", type=int, default=None,
                    help="Max firecrawl scrape calls per run (~1 credit each). "
                         f"Default HARVEST_FIRECRAWL_BUDGET, else {FIRECRAWL_DEFAULT_BUDGET}.")
    args = ap.parse_args()
    if args.scan_only is not None:
        sys.exit(run_scan_only(args.scan_only))
    if args.apply and (args.dry_run or not args.strip_render_data):
        ap.error("--apply goes with --strip-render-data and without --dry-run")
    if args.restore is not None:
        if args.vault is None:
            ap.error("--restore needs the vault path")
        sys.exit(run_restore_render_data(args.restore, args.vault, args.dry_run))
    if args.vault is None:
        ap.error("vault path is required (unless --scan-only)")
    import datetime
    TODAY = args.date or datetime.date.today().isoformat()

    clippings = args.vault / "Clippings"
    if not clippings.is_dir():
        print(f"harvest-clip-body-batch: no Clippings/ at {clippings}", file=sys.stderr)
        sys.exit(2)
    if args.strip_render_data:
        sys.exit(run_strip_render_data(clippings, args.apply, args.limit))
    if not args.dry_run:
        _sweep_stale_tmp(clippings)

    clips = sorted(
        p
        for p in clippings.rglob("*.md")
        if not {"_synthesis", "_done", "_evidence"} & set(p.relative_to(clippings).parts)
        and p.name != "_deferred.md"
    )
    if args.reflag_silent_partials:
        sys.exit(run_reflag_silent_partials(args.vault, args.dry_run, args.limit))
    if args.rescan_flags:
        sys.exit(run_rescan_flags(clips, args.vault, args.dry_run))
    try:
        sources = clip_settings.load_sources(args.vault)
    except ValueError as e:
        print(f"harvest-clip-body-batch: {e}", file=sys.stderr)
        sys.exit(2)
    if args.extract_body_repos:
        _tools_dir = str(Path(__file__).resolve().parent)
        if _tools_dir not in sys.path:
            sys.path.insert(0, _tools_dir)
        from lib.clip_body_repos import extract_and_rank_clip_body_repos
        import json as _json
        import os as _os
        extract_clips = sorted(
            p for p in clippings.rglob("*.md")
            if "_synthesis" not in p.relative_to(clippings).parts
            and not any(part.startswith(".") for part in p.relative_to(clippings).parts)
            and not p.is_symlink()
        )
        rep = extract_and_rank_clip_body_repos(
            args.vault,
            extract_clips,
            resolve=args.resolve_redirects and not clip_settings.repos_off(sources),
            api_budget=args.api_budget,
            limit=args.limit if args.limit > 0 else 25,
            stamp_limit=args.stamp_limit,
            dry_run=args.dry_run,
            gh_bin=_os.environ.get("GH_BIN", "gh"),
            lock_fn=_clip_lock,
        )
        print(_json.dumps(rep, indent=2, sort_keys=True))
        sys.exit(4 if rep.get("stamp_errors") else 0)

    import os
    chain = None
    url_rules = None
    paid = args.firecrawl_thin
    if paid:
        url_rules = load_url_rules(args.vault)
        try:
            chain = build_scrape_chain(with_saved_key(os.environ), resolve_firecrawl_budget(args.firecrawl_budget, os.environ))
        except ValueError as e:
            print(f"harvest-clip-body-batch: {e}", file=sys.stderr)
            sys.exit(2)
        run_in_scrapling_venv(chain)
        chain.routes = load_backend_routes(args.vault)
        if not any(b.name != "local-headless" for b in chain.backends):
            print(
                "harvest-clip-body-batch: --firecrawl-thin has no usable scrape backend "
                "(needs firecrawl with FIRECRAWL_API_KEY; check HARVEST_SCRAPE_BACKEND and HARVEST_SCRAPE_DENY).", file=sys.stderr,
            )
            sys.exit(2)
    else:
        try:
            chain = build_scrape_chain(os.environ, resolve_fetch_budget(args.fetch_budget, os.environ), paid=False)
        except ValueError as e:
            print(f"harvest-clip-body-batch: {e}; thin articles are not fetched this run", file=sys.stderr)
            chain = None
        if chain is not None and not chain.backends:
            chain = None
        if chain is not None:
            run_in_scrapling_venv(chain)
            chain.routes = load_backend_routes(args.vault)
            url_rules = load_url_rules(args.vault)

    ev_retry, ev_partials = evidence_clips(clippings)
    in_scan = set(clips)
    clips = clips + [p for p in ev_retry if p not in in_scan]
    off_clips = switched_off(clips, sources)
    clips = [p for p in clips if p not in off_clips]
    clips = sorted(clips, key=retry_order)
    scanned = set(clips)
    report_extra = [p for p in ev_partials if p not in scanned]

    vault_key = str(args.vault)
    mine, status, fc = {}, None, None
    if paid and chain is not None and not args.dry_run:
        items, status = parked_load()
        mine = {it: r for (vp, it), r in items.items() if vp == vault_key}
        for it in list(mine):
            if not (args.vault / it).exists():
                parked_append("resolved", call_site="harvest-clip-body-batch", vault=vault_key, item=it, via="gone")
                del mine[it]
        fc = next((b for b in chain.backends if b.name == "firecrawl"), None)
        if mine and fc is not None and fc.remaining > 0:
            usage = fc.credit_usage()
            if usage is None:
                fc.remaining = min(fc.remaining, 1)
            elif isinstance(usage.get("remainingCredits"), int) and usage["remainingCredits"] <= 0:
                reset = usage.get("billingPeriodEnd")
                fc.unavailable, fc.reset, fc.remaining = "exhausted", reset, 0
                print(f"harvest-clip-body-batch: firecrawl credits still exhausted"
                      f"{f' (resets {reset})' if reset else ''}; {len(mine)} parked item(s) stay parked, no scrape call",
                      file=sys.stderr)
                if not (status and status.get("reason") == "exhausted" and status.get("reset") == reset):
                    parked_append("unavailable", call_site="harvest-clip-body-batch", reason="exhausted", reset=reset)
            else:
                fc.probed_ok = True
        clips = sorted(clips, key=lambda p: p.relative_to(args.vault).as_posix() not in mine)

    clips_all = clips
    if args.limit > 0:
        clips = clips[: args.limit * 4]

    def park(path, reason):
        it = path.relative_to(args.vault).as_posix()
        if it not in mine:
            mine[it] = {}
            parked_append("parked", call_site="harvest-clip-body-batch", vault=vault_key, item=it, reason=reason)
            newly_parked.append(it)

    newly_parked = []
    ok = partial = failed = 0
    for clip, why in off_clips.items():
        print(f"SKIP {clip.relative_to(args.vault).as_posix()} -- skipped (left alone): {why}")
    skipped = len(off_clips)
    processed_count = 0
    flagged = []
    to_look_at = []
    for clip in clip_queue.tracking(clips, enabled=not args.dry_run):
        if args.limit > 0 and processed_count >= args.limit:
            break
        relpath = clip.relative_to(args.vault).as_posix()
        was_parked = relpath in mine
        if chain is not None:
            chain.last_backend = None
        before = frontmatter_now(clip)
        glyph, msg, injection_hits = process_clip(clip, args.dry_run, chain, url_rules, park)
        if wants_look(*before, glyph):
            to_look_at.append(clip)
        if was_parked and glyph in ("v", "o") and not args.dry_run:
            via = (getattr(chain, "last_backend", None) or "other") if glyph == "v" else "skipped"
            parked_append("resolved", call_site="harvest-clip-body-batch", vault=vault_key, item=relpath, via=via)
            mine.pop(relpath, None)
        if injection_hits:
            flagged.append(relpath)
        if glyph == "v":
            print(f"OK  {relpath} -- {msg}")
            ok += 1
            processed_count += 1
        elif glyph == "o":
            print(f"SKIP {relpath} -- {msg}")
            skipped += 1
        elif glyph == "~":
            print(f"PART {relpath} -- {msg}")
            partial += 1
            processed_count += 1
        elif glyph == "x":
            print(f"FAIL {relpath} -- {msg}", file=sys.stderr)
            failed += 1
            processed_count += 1
    print(
        f"\nharvest-clip-body-batch: {ok} ok, {partial} partial, "
        f"{failed} failed, {skipped} skipped. (dry_run={args.dry_run})"
    )
    if not args.dry_run:
        n_def, n_att = write_pending_report(args.vault, clips_all + report_extra)
        print(f"harvest-clip-body-batch: {n_def} deferred (non-blocking), {n_att} needs-attention; "
              f"pending report: {PENDING_REPORT}")
    if fc is not None and fc.unavailable is None and status is not None and (fc.served or fc.probed_ok):
        parked_append("available", call_site="harvest-clip-body-batch")
    if newly_parked:
        print(f"harvest-clip-body-batch: {len(newly_parked)} item(s) parked (deferred: firecrawl-unavailable); "
              "they retry first on the next run once credits return")
    if not args.dry_run and os.environ.get("HARVEST_PAGE_LOOK") != "off":
        to_look_at += [p for p in unlooked(clippings) if p not in to_look_at]
        found = look_at_pages(args.vault, to_look_at, url_rules or load_url_rules(args.vault))
        flagged += [rel for rel in (p.relative_to(args.vault).as_posix() for p in found) if rel not in flagged]
    if flagged:
        print(
            f"harvest-clip-body-batch: {len(flagged)} flagged "
            f"injection-suspect (operator review): " + ", ".join(flagged)
        )
    if args.dry_run:
        print("  (DRY-RUN — no files modified)")
    else:
        write_done_marker(args.vault, clips, failed)
    if failed > 0:
        sys.exit(4)
    sys.exit(0)


if __name__ == "__main__":
    main()
