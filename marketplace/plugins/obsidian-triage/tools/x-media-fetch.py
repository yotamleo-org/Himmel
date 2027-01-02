#!/usr/bin/env python3
"""x-media-fetch.py - deterministic X/Twitter media enrichment rung.

Parity sibling of ig-media-fetch.py. The clip harvest pipeline
stores a tweet's TEXT + media metadata only: X media is referenced by URL
(`<video ... src="https://video.twimg.com/...">`, `![Image](https://pbs.twimg.com/media/...)`)
and NEVER downloaded, so a tweet whose substance is the media (a video/GIF demo,
an animated UI element, a caption-less visual) leaves nothing searchable behind.
This rung captures it. For X clips whose body carries a video.twimg.com /
pbs.twimg.com/media/ reference and which carry no media_enriched_at: marker:

  - Download the tweet's media with Scrapling, NO cookie (the Scrapling-first rule:
    x-scrapling-media.py reads the status page and its video.twimg.com
    requests; curl / ffmpeg-HLS fetch the items).
  - Video items (incl. GIF-like tweet_video): ffmpeg -> mono 16kHz WAV -> local
    faster-whisper transcript. A SOUNDLESS video (the common tweet_video GIF -
    e.g. an animated UI element) has no audio to transcribe, so its first frame
    is screenshotted into the vault as a slide instead, then vision-digested -
    this is the path that recovers the purely-visual X ideas.
  - Image items: ffmpeg recompress <=1600px JPEG, copy into the vault at
    Clippings/_media/<clip-slug>/slide-NN.jpg, embed under ### Slides.
  - Videos NEVER enter the vault; only the transcript TEXT (or a screenshot
    frame for a soundless GIF) is written.
  - Write ONE ## Crawled content section (create, or extend the existing one)
    under the media_* marker namespace: media_enriched_at / media_enrichment_status
    / media_last_error. Scoped-G-3: everything outside the tool-owned region is
    byte-identical post-write, else revert.
  - Retryable failures park the clip with x_media_pending: true (parity with the
    IG rung's ig_media_pending); a verified success clears it.

  --apply-digest <clip> --digest-file <tmp>: the mechanical slide-digest applier
    (agent reads images/frames, tool writes the ### Slide digest H3 + strips the
    pending marker). Scoped-G-3 (reconstruction check + fm_raw hash immutability)
    + revert-on-failure.

Media/audio/transcripts never leave the
machine. Run under `uv run --python 3.12`.

Subtitles first, with provenance:
  - A clip with no twimg body reference and no media_probe_at gets ONE
    api.fxtwitter.com probe (within --limit): a video stamps media_probe_result:
    video + media_video_duration_s and the clip proceeds; photos only stamp
    media_probe_result: photo and the clip proceeds; no media at all stamps
    media_probe_result: no-video + media_probe_at so it is never re-probed
    (frontmatter-only, scoped-G-3). --reprobe-no-video is the one-time backfill
    that probes the no-video stamps again (it only counts unless --live is
    given). Every probe and stamp/skip decision
    appends a JSON line to ~/.himmel/state/x-media-probe.jsonl
    (override HIMMEL_X_MEDIA_PROBE_LOG).
  - For a video clip, yt-dlp --skip-download tries the platform's English
    subtitle track (manual first, then auto) into the cache; the VTT is cleaned and
    used when its coverage (last cue end / duration) reaches --min-sub-coverage.
    That path needs NO cookies. Otherwise the Scrapling -> ffmpeg -> whisper path
    runs, and the preflight is demanded only then.
  - media_transcript_source / media_video_duration_s / media_transcript_coverage
    and a `<!-- source: ... -->` line under ### Transcript record where the text
    came from and how much of the video it covers.

X Article backfill (--backfill-articles [--apply]): dry run by default; see
tools/README.md.

Exit codes: 0 run completed (may include failed/partial clips), 1 bad usage,
2 preflight (missing ffmpeg or the scrapling venv), 3 scoped-G-3 verify
failed / reverted (used by --apply-digest and --flag-screen).
"""
import argparse
import datetime
import hashlib
import importlib.util
import html
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "lib"))
import clip_queue  # noqa: E402
import clip_settings  # noqa: E402

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")

TODAY = datetime.date.today().isoformat()
PROV_RE = re.compile(r"(?m)^<!-- media-enriched \S+ via x-media -->[ \t]*$")
RATE_LIMIT_S = 0 if os.environ.get("X_MEDIA_NO_SLEEP") else 10
PROBE_DELAY_S = (0 if os.environ.get("X_MEDIA_NO_SLEEP")
                 else float(os.environ.get("X_MEDIA_REPROBE_DELAY_S") or 1))
DEFAULT_LIMIT = 10
OLDEST_SHARE = 0.5
MAX_TRIES = 3
MEDIA_FETCH_REV = "1"
CLIP_ERRORS = ("scrapling:no_media",)
NETWORK_ERRORS = ("scrapling:download_error", "scrapling:download_timeout")
RECURRING_ERRORS = ("scrapling:login_wall",)
RECOVERY_SPENT_S = 5
SLIDE_CAP = 20
ARTICLE_SLIDE_CAP = 60
LONG_EDGE_MAX = 1600
DEFAULT_WHISPER_MODEL = None
FALLBACK_WHISPER_LABEL = "base"
DOWNLOAD_TIMEOUT = 180
MEDIA_MAX_BYTES = 500 * 1024 * 1024
SCRAPLING_HINT = (
    "\n  or install the cookieless Scrapling backend (needs a python 3.11.5+ for the venv; python3.12 is an example): "
    "python3.12 -m venv --clear ~/.himmel/scrapling-venv ; ~/.himmel/scrapling-venv/bin/pip "
    "install --require-hashes -r <plugin>/tools/requirements-scrapling.txt ; "
    "~/.himmel/scrapling-venv/bin/python -m patchright install chromium")
FFMPEG_TIMEOUT = int(os.environ.get("X_MEDIA_FFMPEG_TIMEOUT", "300"))
FRAME_TIMEOUT = int(os.environ.get("X_MEDIA_FRAME_TIMEOUT", str(FFMPEG_TIMEOUT)))
WHISPER_TIMEOUT = 1800
YTDLP_TIMEOUT = int(os.environ.get("X_MEDIA_YTDLP_TIMEOUT", "180"))
BUDGET_S = int(os.environ.get("X_MEDIA_BUDGET_S", "420"))
RUN_DEADLINE = None
FXT_TIMEOUT = 20


def _wait_s(name, default_ms):
    """The helper's millisecond wait (same env name and fallback), in seconds."""
    try:
        value = int(os.environ.get(name, ""))
    except ValueError:
        value = 0
    return (value if value > 0 else default_ms) / 1000


MIN_FETCH_S = (_wait_s("X_MEDIA_ARTICLE_WAIT_MS", 15000)
               + _wait_s("X_MEDIA_SETTLE_MS", 8000) + 10)
FXT_BASE = "https://api.fxtwitter.com"
DEFAULT_MIN_SUB_COVERAGE = 90
PARA_WORDS = 80

X_URL_RE = re.compile(
    r"^https?://(?:www\.|mobile\.|m\.)?(?:x|twitter)\.com/([^/]+)/status/(\d+)"
)
TWIMG_MEDIA_RE = re.compile(r"video\.twimg\.com|pbs\.twimg\.com/media/")
IMAGE_EXTS = {".jpg", ".jpeg", ".png", ".webp"}
VIDEO_EXTS = {".mp4", ".mov", ".m4v", ".webm"}

MEDIA_KEYS = ["media_enriched_at", "media_enrichment_status", "media_last_error",
              "media_probe_at", "media_probe_result", "media_video_duration_s",
              "media_transcript_source", "media_transcript_coverage",
              "media_probe_rev", "media_tries", "media_blocked_rev", "media_attempted_at"]
PRESERVE_KEYS = set(MEDIA_KEYS[3:])
HARVEST_FLAG_KEYS = ["harvest_flag", "harvest_flag_detail"]

def parse_frontmatter(text: str):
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


def read_clip(path: Path):
    """Read a clip; normalize CRLF -> LF for ALL internal processing (parked X
    clips may be CRLF; an LF-only parse would silently skip them and defeat the
    backfill). Returns (text, has_crlf). Read with newline="" (NOT read_text,
    whose universal-newline translation would strip every \r before the has_crlf
    test and silently downgrade a CRLF clip to LF on re-emit)."""
    with path.open("r", encoding="utf-8", newline="") as f:
        raw = f.read()
    has_crlf = "\r\n" in raw
    return (raw.replace("\r\n", "\n") if has_crlf else raw), has_crlf


def write_clip(path: Path, text: str, has_crlf: bool, expect: str = None) -> bool:
    """Write a clip, re-emitting CRLF when the original used it. With `expect`,
    write only while the note still reads that way, else return False. ATOMIC:
    write to a temp file in the SAME directory, fsync,
    then os.replace() onto the destination - so a mid-write crash / disk-full /
    I/O error can never truncate the existing note (a bare write_text truncates
    before writing, and the G-3 revert never runs when the write call itself
    dies). os.replace is atomic within a filesystem."""
    out = text.replace("\n", "\r\n") if has_crlf else text
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=".x-media-", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as f:
            f.write(out)
            f.flush()
            os.fsync(f.fileno())
        if expect is not None and read_clip(path)[0] != expect:
            os.unlink(tmp)
            return False
        os.replace(tmp, path)
        return True
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def is_x_source(src: str):
    """Return {"shortcode": <status-id>, "url": <canonical x.com url>} for an
    x.com/twitter.com status source, else None. shortcode is the numeric status
    id (the per-tweet cache/dir key)."""
    m = X_URL_RE.match((src or "").strip().strip('"'))
    if not m:
        return None
    user, status_id = m.group(1), m.group(2)
    return {"shortcode": status_id,
            "url": f"https://x.com/{user}/status/{status_id}"}


def _single_twimg_video(body: str) -> bool:
    """True when the body's video.twimg.com refs name exactly one video id
    (resolution variants share an id). A ref with no parseable id is unknown,
    so not single: the subs-only path cannot prove it covers every video."""
    refs = re.findall(r"video\.twimg\.com[^\s\"')<>]*", body)
    ids = {m.group(1) for r in refs
           if (m := re.match(r"video\.twimg\.com/[^/]+/([^/.?]+)", r))}
    return bool(refs) and len(ids) == 1 and all(
        re.match(r"video\.twimg\.com/[^/]+/[^/.?]+", r) for r in refs)


def _has_twimg_media(body: str) -> bool:
    """The clip body references at least one downloadable X media item."""
    return TWIMG_MEDIA_RE.search(body) is not None


def _cap(seconds: float) -> float:
    if RUN_DEADLINE is None:
        return seconds
    return max(0.1, min(seconds, RUN_DEADLINE - time.monotonic()))


def _budget_spent() -> bool:
    return RUN_DEADLINE is not None and time.monotonic() >= RUN_DEADLINE


def _no_room_for_fetch() -> bool:
    return RUN_DEADLINE is not None and RUN_DEADLINE - time.monotonic() < MIN_FETCH_S + RATE_LIMIT_S


def _budget_cut(n_selected: int) -> bool:
    """The budget, not the clip, ended this clip's work. The run's first clip
    had the whole run to itself, so its timeout stays recorded: unrecorded, it
    would head the queue and spend every later run too. The 1 s slack covers a
    subprocess deadline computed a moment before RUN_DEADLINE."""
    return (n_selected > 1 and RUN_DEADLINE is not None
            and time.monotonic() >= RUN_DEADLINE - 1)


def _report_unstarted(unstarted: int):
    if unstarted:
        print(f"x-media-fetch: {unstarted} not started (budget {BUDGET_S}s "
              f"spent; X_MEDIA_BUDGET_S=0 for no budget)")


def _tried(fm: dict) -> bool:
    return str(fm.get("media_last_error", "")).strip().strip('"') not in ("", "null")


HELPER_MISS_ERRORS = ("scrapling:download_error", "scrapling:no_media")


def _helper_miss(fm: dict) -> bool:
    return str(fm.get("media_last_error", "")).strip().strip('"') in HELPER_MISS_ERRORS


def _source_gone(fm: dict) -> bool:
    return (str(fm.get("enrichment_state", "")).strip().strip('"') == "degraded_terminal"
            and str(fm.get("terminal_reason", "")).strip().strip('"') == "source_gone")


def _value(fm: dict, key: str) -> str:
    return str(fm.get(key, "")).strip().strip('"')


def _ended(fm: dict) -> bool:
    return _source_gone(fm) or _value(fm, "media_enrichment_status") == "unavailable"


def _held(fm: dict) -> bool:
    """The last failure comes again until MEDIA_FETCH_REV moves."""
    return (_value(fm, "media_last_error") in RECURRING_ERRORS
            and _value(fm, "media_blocked_rev") == MEDIA_FETCH_REV)


def mark_terminal(fm_raw: str, reason: str) -> str:
    lines = [ln for ln in fm_raw.rstrip("\n").split("\n")
             if not ln.startswith(("enrichment_state:", "terminal_reason:"))]
    return "\n".join(lines + ["enrichment_state: degraded_terminal",
                              f"terminal_reason: {reason}"])


def mark_source_gone(fm_raw: str) -> str:
    """The post is confirmed deleted: a terminal state, out of the pending queue."""
    return mark_terminal(fm_raw, "source_gone")


def _note_attempt(path: Path):
    """Stamp the clip's turn, so a limited run takes the others first."""
    try:
        text, has_crlf = read_clip(path)
        _fm, fm_raw, body, present = parse_frontmatter(text)
        if not present:
            return
        stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        lines = [ln for ln in fm_raw.rstrip("\n").split("\n")
                 if not ln.startswith("media_attempted_at:")]
        new_fm_raw = "\n".join(lines + [f"media_attempted_at: {stamp}"])
        write_clip(path, f"---\n{new_fm_raw}\n---\n{body}", has_crlf, expect=text)
    except (OSError, UnicodeError) as exc:
        print(f"x {path.name}: turn not noted ({exc})", file=sys.stderr)


def _reserve_oldest(cands: list, limit: int) -> list:
    """Put the oldest waiting clips, tried before or not, into a limited run,
    alternating with the queue
    head so a run cut by its budget has reached both ends. cands rows are
    (path, x, probe, tried, date_clipped, helper_miss, attempted_at) in queue
    order; the longest without a turn counts as oldest, then date_clipped."""
    if limit <= 0 or len(cands) <= limit:
        return cands
    reserved = int(limit * OLDEST_SHARE)
    oldest = sorted(cands, key=lambda c: (c[6], c[4] or "9999"))[:reserved]
    taken = {c[0] for c in oldest}
    rest = [c for c in cands if c[0] not in taken]
    head = rest[:limit - len(oldest)]
    first, second = (oldest, head) if head and head[0][3] else (head, oldest)
    out = []
    for i in range(max(len(first), len(second))):
        out += first[i:i + 1] + second[i:i + 1]
    return out + rest[len(head):]


def already_media_enriched(fm_raw: str) -> bool:
    return bool(re.search(r"^media_enriched_at:[\s]*\S", fm_raw, re.MULTILINE))


def upsert_media_markers(fm_raw: str, markers: dict) -> str:
    """Replace any existing media_* key in place; append the rest after the last
    non-empty frontmatter line. A None value drops the key."""
    lines = fm_raw.split("\n")
    seen = set()
    out = []
    for line in lines:
        matched = None
        for k in MEDIA_KEYS:
            if line.startswith(k + ":"):
                matched = k
                break
        if matched is None:
            out.append(line)
            continue
        seen.add(matched)
        if matched not in markers and matched in PRESERVE_KEYS:
            out.append(line)
            continue
        if markers.get(matched) is None:
            continue
        out.append(f"{matched}: {markers[matched]}")
    insert_idx = len(out)
    for i in range(len(out) - 1, -1, -1):
        if out[i].strip():
            insert_idx = i + 1
            break
    tail = []
    for k in MEDIA_KEYS:
        if k in seen or markers.get(k) is None:
            continue
        tail.append(f"{k}: {markers[k]}")
    return "\n".join(out[:insert_idx] + tail + out[insert_idx:])


def upsert_harvest_flag(fm_raw: str, detail: str) -> str:
    """Replace any existing harvest_flag / harvest_flag_detail line in place;
    append the pair after the last non-empty frontmatter line otherwise.
    Idempotent: a re-screen replaces the flag rather than duplicating the key."""
    markers = {"harvest_flag": "injection-suspect", "harvest_flag_detail": detail}
    lines = fm_raw.split("\n")
    seen = set()
    out = []
    for line in lines:
        matched = None
        for k in HARVEST_FLAG_KEYS:
            if line.startswith(k + ":"):
                matched = k
                break
        if matched is None:
            out.append(line)
            continue
        seen.add(matched)
        out.append(f"{matched}: {markers[matched]}")
    insert_idx = len(out)
    for i in range(len(out) - 1, -1, -1):
        if out[i].strip():
            insert_idx = i + 1
            break
    tail = [f"{k}: {markers[k]}" for k in HARVEST_FLAG_KEYS if k not in seen]
    return "\n".join(out[:insert_idx] + tail + out[insert_idx:])


def set_x_media_pending(fm_raw: str) -> str:
    """Set x_media_pending: true (idempotent - replace in place, else append
    after the last non-empty frontmatter line). Unlike the IG rung - where the
    HARVEST layer parks ig_media_pending - X selection is body-twimg-based, so
    THIS rung parks a retryable/partial X clip with x_media_pending: true as an
    operator breadcrumb (the clip stays selectable regardless, since it carries
    no media_enriched_at)."""
    lines = fm_raw.split("\n")
    for i, ln in enumerate(lines):
        if ln.startswith("x_media_pending:"):
            lines[i] = "x_media_pending: true"
            return "\n".join(lines)
    insert_idx = len(lines)
    for i in range(len(lines) - 1, -1, -1):
        if lines[i].strip():
            insert_idx = i + 1
            break
    return "\n".join(lines[:insert_idx] + ["x_media_pending: true"]
                     + lines[insert_idx:])


def drop_x_media_pending(fm_raw: str) -> str:
    """Remove any x_media_pending: line from the frontmatter. A verified
    enrichment success (or a permanent failure that releases the clip) clears the
    breadcrumb. Frontmatter-only; no-op when absent."""
    lines = [ln for ln in fm_raw.split("\n")
             if not ln.startswith("x_media_pending:")]
    return "\n".join(lines)

def _emit_stderr_tail(label: str, stderr: str):
    """Emit a one-line, truncated (~200 char) tail of a failed subprocess'
    stderr so a silent tool failure is diagnosable instead of collapsing to a
    bare taxonomy token."""
    tail = (stderr or "").strip().replace("\n", " ")
    if tail:
        print(f"{label}: {tail[-200:]}", file=sys.stderr)


def _home() -> Path:
    home = os.environ.get("HOME")
    return Path(home) if home else Path.home()


def cache_root() -> Path:
    return _home() / ".luna" / "x-media"


def scrapling_python():
    """The python of the scrapling venv (tools/requirements-scrapling.txt), or
    None when it is not installed. X_SCRAPLING_PYTHON overrides (tests)."""
    override = (os.environ.get("X_SCRAPLING_PYTHON") or "").strip()
    if override:
        return override
    py = _home() / ".himmel" / "scrapling-venv" / "bin" / "python"
    return str(py) if py.is_file() else None


def _batch_module():
    """harvest-clip-body-batch.py: the backend routing lives there."""
    import importlib.util
    path = Path(__file__).with_name("harvest-clip-body-batch.py")
    spec = importlib.util.spec_from_file_location("harvest_clip_body_batch", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def scrapling_permitted(vault: Path, url: str) -> bool:
    """Backend routing for the Scrapling slot, under its harvest name
    `local-headless`: the HARVEST_SCRAPE_DENY kill switch, then the vault's
    .harvest-backends (an unreadable file fails closed)."""
    killed = {n.strip() for n in (os.environ.get("HARVEST_SCRAPE_DENY") or "").split(",")}
    if killed & {"all", "local-headless"}:
        return False
    routes = _batch_module().load_backend_routes(vault)
    if routes.error:
        return False
    hit = routes.match(url)
    if hit is None:
        return True
    mode, names = hit
    return ("local-headless" in names) == (mode == "only")


def preflight(scrapling: bool):
    """ffmpeg and the Scrapling backend (the only backend, cookieless)."""
    missing = [b for b in ("ffmpeg",) if shutil.which(b) is None]
    if missing or not scrapling:
        print(
            "x-media-fetch: " +
            ("missing required binaries: ffmpeg" if missing else
             "no cookieless Scrapling backend") +
            ("" if scrapling else SCRAPLING_HINT),
            file=sys.stderr,
        )
        sys.exit(2)


def _natural_key(p: Path):
    """Natural-sort key: split the filename into digit / non-digit runs and
    compare digit runs numerically, so UNPADDED media filenames
    order 1 < 2 < 10. A plain lexicographic sort puts 10.jpg before 2.jpg,
    corrupting media order AND the mixed-tweet video item indices."""
    return [int(t) if t.isdigit() else t.lower()
            for t in re.split(r"(\d+)", p.name)]


MEDIA_HOSTS = ("video.twimg.com", "pbs.twimg.com")
HLS_SEG_EXTS = {".m4s", ".mp4", ".m4a", ".m4v", ".ts", ".aac"}
HLS_PLAYLIST_MAX_BYTES = 4 * 1024 * 1024
URI_ATTR_RE = re.compile(r'URI="([^"]*)"')
LONG_VIDEO_S = 600
SEG_BATCH = 16
KEEP_UNTIL_WRITTEN = "keep"


def _media_url_ok(url: str) -> bool:
    """https on a media host, the netloc exactly that host: no userinfo, no
    port, nothing a URL parser and curl could read differently."""
    p = urllib.parse.urlparse(url)
    return p.scheme == "https" and p.netloc.lower() in MEDIA_HOSTS


def _curl(pairs, deadline: float, max_bytes: int = MEDIA_MAX_BYTES,
          parallel: bool = False):
    """Fetch [(url, path)] in ONE curl run: every URL must pass _media_url_ok
    first, curl follows no redirect, speaks only https, and refuses a file over
    max_bytes. Returns None or an error token."""
    if not pairs or not all(_media_url_ok(u) for u, _ in pairs):
        return "download_error"
    cmd = ["curl", "-fsSL", "--fail-early", "--max-redirs", "0", "--proto", "=https",
           "--max-time", "120", "--max-filesize", str(max_bytes)]
    if parallel:
        cmd += ["--parallel", "--parallel-max", "8"]
    for url, path in pairs:
        cmd += ["-o", str(path), url]
    left = deadline - time.monotonic()
    if left <= 0:
        return "download_timeout"
    try:
        got = subprocess.run(cmd, capture_output=True, text=True, timeout=left)
    except subprocess.TimeoutExpired:
        return "download_timeout"
    except OSError:
        return "curl_missing"
    if got.returncode != 0 or not all(Path(p).is_file() and Path(p).stat().st_size
                                      for _, p in pairs):
        _emit_stderr_tail("curl", got.stderr)
        return "download_error"
    return None


def _hls_attrs(line: str) -> dict:
    """The KEY=value attribute list of an #EXT-X tag line."""
    rest = line.split(":", 1)[1] if ":" in line else ""
    return {k: v.strip('"') for k, v in
            re.findall(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)', rest)}


def _uri_count(line: str) -> int:
    """How many URI attributes a tag line carries. Raises ValueError when one
    is not a plain quoted URI="...": an unquoted or doubled URI would reach
    ffmpeg un-rewritten, and it would open it as a local file."""
    n = line.count("URI=")
    if n != len(URI_ATTR_RE.findall(line)):
        raise ValueError("HLS URI attribute not quoted")
    return n


def _one_uri(line: str):
    """The match of a tag line's one quoted URI; ValueError on none or two."""
    if _uri_count(line) != 1:
        raise ValueError("HLS tag without exactly one URI")
    return URI_ATTR_RE.search(line)


def _hls_media(text: str, base: str, work: Path, tag: str):
    """A media playlist rewritten to local files: (playlist text, [(url, path)])
    for its init map and segments. Raises ValueError on an encrypted playlist,
    an unusable segment extension, a URI off the media hosts, or a master-only
    STREAM-INF tag."""
    out, pairs, local = [], [], {}

    def localise(uri):
        url = urllib.parse.urljoin(base, uri)
        if not _media_url_ok(url):
            raise ValueError(f"off-host HLS URI {url[:80]}")
        if url not in local:
            ext = Path(urllib.parse.urlparse(url).path).suffix.lower()
            if ext not in HLS_SEG_EXTS:
                raise ValueError(f"HLS segment extension {ext!r}")
            local[url] = work / f"{tag}{len(local):05d}{ext}"
            pairs.append((url, local[url]))
        return local[url].name

    for raw in text.splitlines():
        line = raw.strip()
        if not line:
            continue
        if line.startswith("#"):
            if line.startswith(("#EXT-X-STREAM-INF", "#EXT-X-I-FRAME-STREAM-INF")):
                raise ValueError("nested playlist tag in a media playlist")
            if line.startswith(("#EXT-X-KEY", "#EXT-X-SESSION-KEY")):
                if _hls_attrs(line).get("METHOD", "NONE") != "NONE":
                    raise ValueError("encrypted HLS")
                continue
            if line.startswith("#EXT-X-MAP"):
                m = _one_uri(line)
                line = line[:m.start(1)] + localise(m.group(1)) + line[m.end(1):]
            elif _uri_count(line):
                continue
            out.append(line)
        else:
            out.append(localise(line))
    return "\n".join(out) + "\n", pairs


def _hls_seconds(text: str) -> float:
    return sum(float(s) for s in re.findall(r"(?m)^#EXTINF:(\d+(?:\.\d+)?)", text))


def _hls_variant(text: str):
    """(stream-inf line, uri, audio media line or None) for the highest-
    BANDWIDTH video variant (one with a RESOLUTION; an audio-only variant only
    when there is none) of a master playlist, or None if it lists none."""
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    best = None
    for i, line in enumerate(lines):
        if line.startswith("#EXT-X-STREAM-INF") and i + 1 < len(lines) \
                and not lines[i + 1].startswith("#"):
            attrs = _hls_attrs(line)
            bw = attrs.get("BANDWIDTH", "0")
            rank = ("RESOLUTION" in attrs, int(bw) if bw.isdigit() else 0)
            if best is None or rank > best[0]:
                best = (rank, line, lines[i + 1])
    if best is None:
        return None
    group = _hls_attrs(best[1]).get("AUDIO")
    audio = [ln for ln in lines if ln.startswith("#EXT-X-MEDIA")
             and _hls_attrs(ln).get("TYPE") == "AUDIO"
             and _hls_attrs(ln).get("GROUP-ID") == group and URI_ATTR_RE.search(ln)] if group else []
    pick = next((ln for ln in audio if _hls_attrs(ln).get("DEFAULT") == "YES"), audio[0] if audio else None)
    return best[1], best[2], pick


def _resolve_hls(url: str, work: Path, deadline: float):
    """Pre-resolve an HLS master (or media) playlist into work/: every playlist,
    init map and segment is fetched by _curl (media hosts only, no redirect),
    and work/master.m3u8 names only those local files. ffmpeg then reads it
    with the file protocol alone, so no playlist entry or redirect can make it
    open a network address. Returns None or an error token."""
    src = work / "src.m3u8"
    err = _curl([(url, src)], deadline, HLS_PLAYLIST_MAX_BYTES)
    if err:
        return err
    text = src.read_text(encoding="utf-8", errors="replace")
    try:
        variant = _hls_variant(text)
        if variant is None:
            body, pairs = _hls_media(text, url, work, "s")
            master = body
            long = _hls_seconds(text) > LONG_VIDEO_S
        else:
            inf, v_uri, audio = variant
            if _uri_count(inf):
                raise ValueError("EXT-X-STREAM-INF with a URI")
            v_url = urllib.parse.urljoin(url, v_uri)
            got = [(v_url, work / "v.src.m3u8")]
            if audio:
                a_url = urllib.parse.urljoin(url, _one_uri(audio).group(1))
                if a_url == v_url:
                    audio = None
                else:
                    got.append((a_url, work / "a.src.m3u8"))
            err = _curl(got, deadline, HLS_PLAYLIST_MAX_BYTES)
            if err:
                return err
            tagged = [(purl, ppath.read_text(encoding="utf-8", errors="replace"), tag)
                      for (purl, ppath), tag in zip(got, ("v", "a"))]
            long = _hls_seconds(tagged[-1][1]) > LONG_VIDEO_S
            audio_only = long and audio is not None
            if audio_only:
                tagged = tagged[1:]
            pairs = []
            for purl, ptext, tag in tagged:
                body, more = _hls_media(ptext, purl, work, tag)
                (work / f"{tag}.m3u8").write_text(body, encoding="utf-8")
                pairs += more
            if audio_only:
                master = body
            else:
                master = "#EXTM3U\n"
                if audio:
                    m = _one_uri(audio)
                    master += audio[:m.start(1)] + "a.m3u8" + audio[m.end(1):] + "\n"
                master += f"{inf}\nv.m3u8\n"
    except ValueError as e:
        print(f"  ffmpeg-hls: refused: {e}", file=sys.stderr)
        return "download_error"
    if not pairs:
        return "download_error"
    _reset_stale_segments(work, pairs)
    if long:
        (work / KEEP_UNTIL_WRITTEN).touch()
    err = _fetch_whole_segments(pairs, deadline, SEG_BATCH if long else 1)
    if err:
        return err
    (work / "master.m3u8").write_text(master, encoding="utf-8")
    return None


def _reset_stale_segments(work: Path, pairs):
    ledger = work / "urls.txt"
    listing = "".join(f"{p.name}\t{u}\n" for u, p in pairs)
    if not ledger.is_file() or ledger.read_text(encoding="utf-8") != listing:
        for _u, p in pairs:
            p.unlink(missing_ok=True)
        ledger.write_text(listing, encoding="utf-8")
    for _u, p in pairs:
        p.with_name(p.name + ".part").unlink(missing_ok=True)


def _fetch_whole_segments(pairs, deadline: float, step: int):
    total = sum(p.stat().st_size for _, p in pairs if p.is_file())
    todo = [pair for pair in pairs if not pair[1].is_file()]
    for i in range(0, len(todo), step):
        chunk = todo[i:i + step]
        parts = [(u, p.with_name(p.name + ".part")) for u, p in chunk]
        share_of_cap = max(1, (MEDIA_MAX_BYTES - total) // len(parts))
        err = _curl(parts, deadline, share_of_cap, parallel=len(parts) > 1)
        if err:
            return err
        for (_u, p), (_u, part) in zip(chunk, parts):
            part.replace(p)
            total += p.stat().st_size
        if total >= MEDIA_MAX_BYTES:
            print(f"  ffmpeg-hls: segments reach the {MEDIA_MAX_BYTES}-byte cap, refused", file=sys.stderr)
            return "download_error"
    return None


def _fetch_item(item: dict, target: Path):
    """One media item into target: curl for a direct file; for an HLS master
    playlist, _resolve_hls then ffmpeg (stream copy) over the local copy.
    Returns None or an error token."""
    url = str(item.get("url", ""))
    if not _media_url_ok(url):
        return "download_error"
    if not item.get("hls"):
        return _curl([(url, target)], time.monotonic() + _cap(DOWNLOAD_TIMEOUT))
    work = target.with_name(target.name + ".hls")
    work.mkdir(parents=True, exist_ok=True)
    try:
        err = _ffmpeg_hls(url, work, target)
    except BaseException:
        shutil.rmtree(work, ignore_errors=True)
        raise
    if err != "download_resumable" and not (err is None and (work / KEEP_UNTIL_WRITTEN).exists()):
        shutil.rmtree(work, ignore_errors=True)
    return err


def _kept_segments(work: Path):
    ledger = work / "urls.txt"
    if not ledger.is_file():
        return 0, 0
    names = [ln.split("\t", 1)[0] for ln in ledger.read_text(encoding="utf-8").splitlines()]
    return sum(1 for n in names if (work / n).is_file()), len(names)


def _resumable(work: Path):
    kept, listed = _kept_segments(work)
    if not kept:
        return "download_timeout"
    print(f"  ffmpeg-hls: {kept}/{listed} segments kept for the next run", file=sys.stderr)
    return "download_resumable"


def _ffmpeg_hls(url: str, work: Path, target: Path):
    deadline = time.monotonic() + _cap(DOWNLOAD_TIMEOUT)
    err = _resolve_hls(url, work, deadline)
    if err == "download_timeout":
        return _resumable(work)
    if err:
        return err
    label = "ffmpeg-hls"
    cmd = ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error",
           "-protocol_whitelist", "file", "-i", str(work / "master.m3u8"),
           "-c", "copy", "-fs", str(MEDIA_MAX_BYTES), "-y", str(target)]
    try:
        got = subprocess.run(cmd, capture_output=True, text=True,
                             timeout=max(0.1, deadline - time.monotonic()))
    except subprocess.TimeoutExpired:
        return _resumable(work)
    except OSError:
        return "ffmpeg_missing"
    if got.returncode != 0 or not target.is_file() or target.stat().st_size == 0:
        _emit_stderr_tail(label, got.stderr)
        return "download_error"
    if target.stat().st_size >= MEDIA_MAX_BYTES:
        print(f"  {label}: stream reached the {MEDIA_MAX_BYTES}-byte cap, refused", file=sys.stderr)
        target.unlink()
        return "download_error"
    return None


def download_media_scrapling(x: dict, py: str):
    """Primary backend: x-scrapling-media.py reads the status page
    with NO cookie and returns its media URLs; each is fetched in tweet order as
    NN.ext. Returns (files, None) or (None, error)."""
    dest = cache_root() / x["shortcode"]
    if dest.exists():
        for child in dest.iterdir():
            if child.is_dir() and child.suffix == ".hls":
                continue
            if child.is_dir():
                shutil.rmtree(child)
            else:
                child.unlink()
    dest.mkdir(parents=True, exist_ok=True)
    helper = str(Path(__file__).with_name("x-scrapling-media.py"))
    try:
        proc = subprocess.run([py, helper, "--url", x["url"], "--status-id", x["shortcode"]],
                              capture_output=True, text=True, timeout=_cap(DOWNLOAD_TIMEOUT))
    except subprocess.TimeoutExpired:
        return None, "download_timeout"
    except OSError:
        return None, "scrapling_missing"
    try:
        out = json.loads(proc.stdout)
    except ValueError:
        out = {"status": "error", "detail": "unparseable helper output"}
    status = out.get("status")
    if status != "ok":
        if proc.returncode == 3:
            return None, "scrapling_missing"
        if status not in ("removed", "login_wall", "no_media"):
            _emit_stderr_tail("x-scrapling-media", proc.stderr + str(out.get("detail", "")))
            return None, "download_error"
        return None, status
    files = []
    for n, item in enumerate(out.get("items") or [], start=1):
        target = dest / f"{n:02d}{'.mp4' if item.get('kind') == 'video' else '.jpg'}"
        error = _fetch_item(item, target)
        if error:
            return None, error
        files.append(target)
    if not files:
        return None, "no_media"
    return files, None


def drop_kept_segments(x: dict):
    for work in (cache_root() / x["shortcode"]).glob("*.hls"):
        shutil.rmtree(work, ignore_errors=True)


def fetch_media(x: dict, scrapling):
    """Scrapling, cookieless. A miss is returned as scrapling:<error> (deferred,
    stays pending), except removed. Returns (files, error, backend)."""
    files, error = download_media_scrapling(x, scrapling)
    if files:
        return files, None, "scrapling"
    return None, (error if error == "removed" else f"scrapling:{error}"), "scrapling"


def classify(files):
    return {
        "images": [f for f in files if f.suffix.lower() in IMAGE_EXTS],
        "videos": [f for f in files if f.suffix.lower() in VIDEO_EXTS],
    }



def _visual_digest_lib():
    spec = importlib.util.spec_from_file_location(
        "visual_digest", Path(__file__).with_name("lib") / "visual-digest.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def emit_transcript_artifact(args, p, transcripts, source, method, expected=None):
    try:
        _visual_digest_lib().emit_transcripts(args.vault, p.stem, transcripts, source, method, expected)
    except OSError as e:
        print(f"~ transcript artifact not written for {p.name}: {e}", file=sys.stderr)


def finish_enrichment(args, p, slug, videos, transcripts):
    if not args.visual_digest:
        return
    try:
        rep = _visual_digest_lib().finish_clip(p, slug, args.vault, [v for _, v in videos], bool(transcripts),
                                               allow_fallback=args.digest_allow_fallback)
        if rep and (rep.get("deferred") or rep.get("skipped")):
            print(f"  visual digest deferred: {rep.get('error') or rep['skipped']}")
        elif rep:
            print(f"  visual digest: {rep['provider']}:{rep['model']} {rep['seconds']}s "
                  f"({rep['frames']} frames, {rep['images_sent']} images)")
    except Exception as e:
        print(f"~ visual digest failed for {p.name}: {e}", file=sys.stderr)


def _media_dir(vault: Path, slug: str) -> Path:
    return vault / "Clippings" / "_media" / slug


def write_markers(path: Path, text: str, fm_raw: str, body: str, has_crlf: bool,
                  status: str, error: str, permanent: bool, extra: dict = None):
    """Write frontmatter-only with media enrichment markers. Re-reads after the
    write and verifies the BODY is byte-for-byte identical to the pre-write body
    (Scoped-G-3) and that the frontmatter parses carrying every marker key just
    written. Reverts and returns False on any mismatch; True on a verified write.

    permanent=True (removed/404): stamp media_enriched_at (the media is gone, so
    the clip converges) and RELEASE x_media_pending. A retryable failure instead
    PARKS x_media_pending: true so the clip is retried on a later run."""
    markers = {}
    if status:
        markers["media_enrichment_status"] = status
    if error:
        markers["media_last_error"] = error
    if permanent:
        markers["media_enriched_at"] = TODAY
    markers.update(extra or {})
    new_fm_raw = upsert_media_markers(fm_raw, markers)
    if permanent:
        new_fm_raw = mark_source_gone(drop_x_media_pending(new_fm_raw))
    else:
        new_fm_raw = set_x_media_pending(new_fm_raw)
    new_text = f"---\n{new_fm_raw}\n---\n{body}"
    write_clip(path, new_text, has_crlf)
    disk_text, _ = read_clip(path)
    disk_fm, _, disk_body, disk_present = parse_frontmatter(disk_text)
    if not (disk_present and disk_body == body
            and all(k in disk_fm for k in markers)):
        write_clip(path, text, has_crlf)
        return False
    return True

def fmt_duration(seconds) -> str:
    s = int(seconds)
    return f"{s // 60}:{s % 60:02d}"


PROBE_MEDIA = ("video", "video+media", "photo")
PROBE_REV = 2


def _pct(s: str) -> float:
    """argparse type: a finite percentage in [0, 100]."""
    v = float(s)
    if not 0 <= v <= 100:
        raise argparse.ArgumentTypeError(f"{s!r} is not a percentage in 0..100")
    return v


def _fxt_url(x: dict) -> str:
    m = X_URL_RE.match(x["url"])
    return f"{FXT_BASE}/{m.group(1)}/status/{x['shortcode']}"


def _article_media(tweet: dict):
    """(videos, photos) of an X Article: its cover plus embedded media, which
    fxtwitter lists under tweet.article and not under tweet.media."""
    article = tweet.get("article") or {}
    entities = article.get("media_entities") or []
    if not isinstance(entities, list):
        raise TypeError("article media_entities is not a list")
    videos, photos, seen = [], [], set()
    for entity in [article.get("cover_media")] + entities:
        if not entity:
            continue
        info = entity.get("media_info") or {}
        key = str(entity.get("media_id") or info)
        if key in seen:
            continue
        seen.add(key)
        if info.get("__typename") in ("ApiVideo", "ApiGif"):
            videos.append({"duration": float(info.get("duration_millis") or 0) / 1000})
        elif info.get("original_img_url"):
            photos.append(info)
    return videos, photos


def fxt_probe(x: dict):
    """ONE api.fxtwitter.com call for an X status. Returns
    (result, duration_s, (n_videos, n_photos)):
    "video" (a lone video; + summed duration, None when fxtwitter gave none),
    "video+media" (photos plus a video, or several videos), "photo" (photos and
    no video), "no-video" (no media at all),
    "gone" (the post is 404 - permanent, like no-video) or "error" (transient:
    the caller stamps NOTHING so the clip is probed again). The counts are
    (0, 0) when the payload gave none. Seam:
    X_MEDIA_FXT_CMD runs "<cmd> <api-url>" and reads the JSON from its stdout."""
    url = _fxt_url(x)
    try:
        t = _cap(FXT_TIMEOUT)
        override = os.environ.get("X_MEDIA_FXT_CMD")
        if override:
            p = subprocess.run(shlex.split(override) + [url], capture_output=True,
                               text=True, timeout=t)
            raw = p.stdout
        else:
            req = urllib.request.Request(url, headers={
                "Accept": "application/json", "User-Agent": "x-media-fetch/1.0"})
            with urllib.request.urlopen(req, timeout=t) as r:
                raw = r.read().decode("utf-8", "replace")
        data = json.loads(raw)
    except Exception as e:
        if getattr(e, "code", None) == 404:
            return "gone", None, (0, 0)
        print(f"fxtwitter probe {x['shortcode']}: {str(e)[:120]}", file=sys.stderr)
        return "error", None, (0, 0)
    if not isinstance(data, dict):
        return "error", None, (0, 0)
    if data.get("code") == 404:
        return "gone", None, (0, 0)
    tweet = data.get("tweet")
    if data.get("code") != 200 or not isinstance(tweet, dict):
        return "error", None, (0, 0)
    try:
        media = tweet.get("media")
        if media is None:
            media = {}
        videos = media.get("videos")
        photos = media.get("photos")
        if not all(v is None or isinstance(v, list) for v in (videos, photos)):
            return "error", None, (0, 0)
        art_videos, art_photos = _article_media(tweet)
        videos, photos = (videos or []) + art_videos, (photos or []) + art_photos
        counts = (len(videos), len(photos))
        if not videos:
            return ("photo" if photos else "no-video"), None, counts
        total = sum(float(v.get("duration") or 0) for v in videos)
        dur = int(round(total)) if total > 0 else None
    except (AttributeError, TypeError, ValueError, OverflowError):
        return "error", None, (0, 0)
    return ("video" if len(videos) == 1 and not photos else "video+media"), dur, counts


TAG_RE = re.compile(r"<[^>]*>")
CUE_RE = re.compile(
    r"^(?:\d+:)?\d{2}:\d{2}\.\d{3}\s+-->\s+(?:(\d+):)?(\d{2}):(\d{2})\.(\d{3})")


def clean_vtt(vtt: str):
    """Clean a WebVTT track to sentence-bounded paragraphs. Returns
    (text, last_cue_end_s). Strips every inline tag (<X-word-ms ...>, <c>,
    <00:00:01.000>), the WEBVTT header, NOTE/STYLE blocks, cue ids and timing
    lines, and collapses the suffix/prefix overlap between ADJACENT cues only
    (rolling captions; >= 2 words, or the whole cue) - no global seen-set, so a
    short line that legitimately recurs survives. Cue text
    is untrusted (the post author writes it): tags/comments are stripped after
    entity-decoding too, and a paragraph never starts with a markdown control
    character."""
    lines, last_end, in_cue, prev_full = [], 0.0, False, []
    for raw in vtt.replace("\r\n", "\n").split("\n"):
        line = raw.strip()
        m = CUE_RE.match(line)
        if m:
            h, mm, ss, ms = m.groups()
            last_end = max(last_end,
                           int(h or 0) * 3600 + int(mm) * 60 + int(ss) + int(ms) / 1000)
            in_cue = True
            continue
        if not line:
            in_cue = False
            continue
        if not in_cue:
            continue
        t = TAG_RE.sub("", html.unescape(TAG_RE.sub("", line))).replace("<", "")
        t = re.sub(r"\s+", " ", t).strip()
        if not t:
            continue
        full = words = t.split()
        for k in range(min(len(prev_full), len(words)), 0, -1):
            if prev_full[-k:] == words[:k] and (k >= 2 or k == len(words)):
                words = words[k:]
                break
        prev_full = full
        if words:
            lines.append(" ".join(words))
    sentences = []
    for s in re.split(r"(?<=[.!?])\s+", " ".join(lines)):
        words = s.split()
        for i in range(0, len(words), 2 * PARA_WORDS):
            sentences.append(" ".join(words[i:i + 2 * PARA_WORDS]))
    paras, cur, n = [], [], 0
    for s in sentences:
        if not s:
            continue
        cur.append(s)
        n += len(s.split())
        if n >= PARA_WORDS:
            paras.append(" ".join(cur))
            cur, n = [], 0
    if cur:
        paras.append(" ".join(cur))
    paras = ["\\" + p if p[:1] in "#>-`|" else p for p in paras]
    return "\n\n".join(paras), last_end


def fetch_subs(x: dict, min_coverage: float, duration_hint):
    """Try the post's English platform subtitle track via yt-dlp --skip-download
    (no cookies, no media download). Manual track first, then auto. Returns
    {"index","text","source","lang","coverage","duration"} or None (no yt-dlp, no
    track, several videos, unknown duration, or coverage below `min_coverage`) -
    the caller then takes the Scrapling -> whisper path."""
    yt = shutil.which("yt-dlp")
    if not yt:
        return None
    d = cache_root() / f"{x['shortcode']}-subs"
    for source, flag in (("platform-subs", "--write-subs"),
                         ("auto-subs", "--write-auto-subs")):
        if d.exists():
            shutil.rmtree(d)
        d.mkdir(parents=True)
        cmd = [yt, "--skip-download", flag, "--sub-langs", "en.*",
               "--sub-format", "vtt", "--no-simulate", "--print", "duration",
               "--no-warnings", "-o", str(d / "%(id)s"), x["url"]]
        try:
            proc = subprocess.run(cmd, capture_output=True, text=True,
                                  timeout=_cap(YTDLP_TIMEOUT))
        except subprocess.TimeoutExpired:
            print("yt-dlp(subs): timed out", file=sys.stderr)
            return None
        vtts = sorted(d.glob("*.vtt"))
        if proc.returncode != 0 or not vtts:
            if proc.returncode != 0:
                _emit_stderr_tail("yt-dlp(subs)", proc.stderr)
            continue
        if len({v.name.split(".")[0] for v in vtts}) > 1:
            print("yt-dlp(subs): several videos in one post; using whisper",
                  file=sys.stderr)
            return None
        vtt = next((v for v in vtts if v.name.endswith(".en.vtt")), vtts[0])
        text, last_end = clean_vtt(vtt.read_text(encoding="utf-8", errors="replace"))
        durations = []
        for ln in proc.stdout.split("\n"):
            try:
                durations.append(float(ln.strip()))
            except ValueError:
                pass
        duration = durations[0] if durations else duration_hint
        if not text or not duration:
            continue
        raw_cov = min(100.0, last_end / duration * 100)
        coverage = int(round(raw_cov))
        if raw_cov < min_coverage:
            print(f"yt-dlp(subs): {source} coverage {coverage}% below "
                  f"{min_coverage:g}%; using whisper", file=sys.stderr)
            continue
        parts = vtt.stem.split(".", 1)
        return {"index": 1, "text": text, "source": source,
                "lang": parts[1] if len(parts) > 1 else "en",
                "coverage": coverage, "duration": int(round(duration))}
    return None


def prov_line(t: dict) -> str:
    """The one provenance comment under ### Transcript: where the text came from
    and how much of the video it covers."""
    src = t["source"] + (f" ({t['lang']})" if t.get("lang") else "")
    parts = [src,
             f"coverage {t['coverage']}%" if t.get("coverage") is not None
             else "coverage unknown"]
    if t.get("duration"):
        parts.append(fmt_duration(t["duration"]))
    return "<!-- source: " + ", ".join(parts) + " -->"

def extract_wav(video: Path, wav: Path) -> bool:
    """Transcode video -> mono 16kHz WAV. The WAV lives in a caller-owned temp
    dir; the video NEVER enters the vault."""
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        return False
    cmd = [ffmpeg, "-y", "-i", str(video), "-ac", "1", "-ar", "16000",
           "-vn", str(wav)]
    try:
        p = subprocess.run(cmd, capture_output=True, text=True,
                           timeout=_cap(FFMPEG_TIMEOUT))
    except subprocess.TimeoutExpired:
        return False
    if p.returncode != 0:
        _emit_stderr_tail("ffmpeg(wav)", p.stderr)
        return False
    return wav.is_file()


def whisper_transcribe(wav: Path, model: str, meta=None):
    """Run the sibling transcribe.py under `uv run --python 3.12` with
    faster-whisper; return the stripped stdout transcript, or None on failure.
    When `meta` is a dict, the last segment end (seconds, from the helper's
    X_TRANSCRIBE_META_FILE side channel) lands in meta["end_s"] if available,
    and meta["no_speech"] says whether the run succeeded and heard nobody speak."""
    helper = Path(__file__).with_name("transcribe.py")
    uv = shutil.which("uv")
    if not uv:
        return None
    cmd = [uv, "run", "--python", "3.12", "--with-requirements",
           str(Path(__file__).with_name("requirements-whisper.txt")),
           "python", str(helper), str(wav)] + ([model] if model else [])
    meta_path = wav.with_suffix(".meta")
    model_path = wav.with_suffix(".model")
    try:
        p = subprocess.run(cmd, capture_output=True, text=True,
                           timeout=_cap(WHISPER_TIMEOUT),
                           env={**os.environ,
                                "X_TRANSCRIBE_META_FILE": str(meta_path),
                                "X_TRANSCRIBE_MODEL_FILE": str(model_path)})
    except subprocess.TimeoutExpired:
        return None
    if p.returncode != 0:
        _emit_stderr_tail("whisper", p.stderr)
        return None
    if meta is not None:
        meta["no_speech"] = not p.stdout.strip()
        try:
            meta["end_s"] = float(meta_path.read_text().strip())
        except (OSError, ValueError):
            pass
        try:
            meta["model"] = model_path.read_text().strip() or None
        except OSError:
            pass
    return p.stdout.strip() or None


def _has_audio_stream(video: Path) -> bool:
    """True if the video carries an audio stream (probe: decode one audio frame
    via -map 0:a:0 -f null). Returns False ONLY on conclusive proof - ffmpeg
    reporting the 0:a:0 map "matches no streams". Every other failure (no ffmpeg,
    timeout, decode error, corrupt media) reports True so the caller keeps the
    conservative failed/partial path instead of silently replacing a lost
    transcript with a screenshot. The probe subprocess is pinned to LC_ALL=C/
    LANG=C so the substring match is locale-independent - the env override is
    load-bearing; a localized ffmpeg build would otherwise disable the fallback."""
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        return True
    cmd = [ffmpeg, "-i", str(video), "-map", "0:a:0", "-frames:a", "1",
           "-f", "null", "-"]
    try:
        p = subprocess.run(cmd, capture_output=True, text=True,
                           timeout=_cap(FFMPEG_TIMEOUT),
                           env={**os.environ, "LC_ALL": "C", "LANG": "C"})
    except subprocess.TimeoutExpired:
        print(f"ffmpeg(probe): timed out after {FFMPEG_TIMEOUT}s",
              file=sys.stderr)
        return True
    if p.returncode == 0:
        return True
    if "matches no streams" in (p.stderr or ""):
        return False
    _emit_stderr_tail("ffmpeg(probe)", p.stderr)
    return True


def soundless_video_frame(video: Path, no_speech: bool = False):
    """Screenshot fallback for a soundless GIF-like video (the common X
    tweet_video - e.g. an animated UI element): extract the first frame NEXT TO
    the video in the download cache (never the vault; render_slides copies it in)
    and return the frame Path. Returns None when the video has an audio stream
    (genuine transcription failure - caller keeps partial semantics) or the
    extraction fails. no_speech: the sound was heard out and nobody speaks."""
    if not no_speech and _has_audio_stream(video):
        return None
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        return None
    frame = video.with_suffix(".frame.jpg")
    cmd = [ffmpeg, "-y", "-i", str(video), "-frames:v", "1", str(frame)]
    try:
        p = subprocess.run(cmd, capture_output=True, text=True,
                           timeout=_cap(FRAME_TIMEOUT))
    except subprocess.TimeoutExpired:
        print(f"ffmpeg(frame): timed out after {FRAME_TIMEOUT}s",
              file=sys.stderr)
        return None
    if p.returncode != 0:
        _emit_stderr_tail("ffmpeg(frame)", p.stderr)
        return None
    return frame if frame.is_file() else None


def transcribe_videos(videos, model):
    """videos: list of (item_index, Path) in tweet media order. Returns
    (results, no_speech, failed) where results is [{"index": item_index, "text": t}]
    for each video that transcodes + transcribes, no_speech is the list of
    item_index values in which nobody speaks, and failed is the list of
    item_index values whose transcode/transcribe dropped out. item_index is the
    item's 1-based position in the FULL media set, so a mixed-tweet video block
    is labeled by its item index; a lone video is index 1. Videos NEVER enter the
    vault; only the transcript TEXT is written."""
    out = []
    no_speech = []
    failed = []
    for idx, video in videos:
        with tempfile.TemporaryDirectory() as td:
            wav = Path(td) / "audio.wav"
            if not extract_wav(video, wav):
                failed.append(idx)
                continue
            meta = {}
            text = whisper_transcribe(wav, model, meta)
            if text:
                out.append({"index": idx, "text": text,
                            "source": "whisper-" + (meta.get("model") or model
                                                    or FALLBACK_WHISPER_LABEL),
                            "end_s": meta.get("end_s")})
            elif meta.get("no_speech"):
                no_speech.append(idx)
            else:
                failed.append(idx)
    return out, no_speech, failed

def recompress_slide(src: Path, dst: Path) -> bool:
    """Recompress one image to a <=LONG_EDGE_MAX-px long-edge JPEG at ~q80. The
    min() scale filter naturally skips enlarging an already-smaller image."""
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        return False
    cmd = [ffmpeg, "-y", "-i", str(src),
           "-vf",
           "scale='min(%d,iw)':'min(%d,ih)':force_original_aspect_ratio=decrease"
           % (LONG_EDGE_MAX, LONG_EDGE_MAX),
           "-qscale:v", "5", str(dst)]
    try:
        p = subprocess.run(cmd, capture_output=True, text=True,
                           timeout=_cap(FFMPEG_TIMEOUT))
    except subprocess.TimeoutExpired:
        return False
    if p.returncode != 0:
        _emit_stderr_tail("ffmpeg(slide)", p.stderr)
        return False
    return dst.is_file()


def render_slides(images, slug, vault, cap=SLIDE_CAP):
    """Copy up to `cap` recompressed slides into
    vault/Clippings/_media/<slug>/slide-NN.jpg; return (embeds, failed) where
    embeds is the ordered ![[Clippings/_media/<slug>/slide-NN.jpg]] lines and
    failed is the list of 1-based SOURCE positions whose recompress dropped out.
    Surviving slides are renumbered SEQUENTIALLY (slide-01..slide-0K, no gaps) -
    a failed source does not burn a slide number - so the compacted numbering
    matches the --apply-digest docstring. The vault-absolute embed paths survive
    an /archive-clips move of the clip note."""
    media_dir = _media_dir(vault, slug)
    media_dir.mkdir(parents=True, exist_ok=True)
    embeds = []
    failed = []
    out_n = 0
    for src_i, src in enumerate(images[:cap], start=1):
        dst = media_dir / f"slide-{out_n + 1:02d}.jpg"
        if not recompress_slide(src, dst):
            failed.append(src_i)
            continue
        out_n += 1
        embeds.append(f"![[Clippings/_media/{slug}/slide-{out_n:02d}.jpg]]")
    return embeds, failed

def render_crawled(transcripts, slide_embeds, caption):
    """Build a full ## Crawled content section body: an optional caption, one
    ### Transcript block per transcribed video (labeled by item index when slides
    are also present, i.e. a mixed tweet), then a ### Slides block with the embeds
    + the <!-- slides-pending-digest --> marker."""
    lines = ["## Crawled content", f"<!-- media-enriched {TODAY} via x-media -->", ""]
    if caption:
        lines += [caption, ""]
    for t in transcripts:
        if slide_embeds:
            lines += ["### Transcript"] + ([t["prov"]] if t.get("prov") else []) \
                + [f"**Item {t['index']} (video):**", t["text"], ""]
        else:
            lines += ["### Transcript"] + ([t["prov"]] if t.get("prov") else []) \
                + [t["text"], ""]
    if slide_embeds:
        lines += ["### Slides"] + slide_embeds + ["<!-- slides-pending-digest -->", ""]
    while lines and lines[-1] == "":
        lines.pop()
    return "\n".join(lines)


def _strip_crawled(body: str) -> str:
    """Return `body` with its ## Crawled content section removed and blank runs
    collapsed. Scoped-G-3 compares this before/after the write: everything
    OUTSIDE the tool-owned crawled section must be byte-identical."""
    m = re.search(r"(?m)^## Crawled content\b", body)
    if not m:
        outside = body
    else:
        rest = body[m.end():]
        nxt = re.search(r"(?m)^## (?!Crawled content)", rest)
        end = m.end() + (nxt.start() if nxt else len(rest))
        outside = body[:m.start()] + body[end:]
    return re.sub(r"\n{3,}", "\n\n", outside).strip()


def _strip_prior_media(body: str) -> str:
    """Remove any x-media-written ### Transcript / ### Slides / ### Slide digest
    block (the pending-digest marker rides inside ### Slides) from an existing
    ## Crawled content section, so a re-selected PARTIAL clip re-renders cleanly
    instead of accreting duplicate H3 blocks on retry. Byte-identical no-op when
    the section carries no such block (fresh clip, or a caption-only section)."""
    m = re.search(r"(?m)^## Crawled content\b", body)
    if not m:
        return body
    rest = body[m.end():]
    nxt = re.search(r"(?m)^## (?!Crawled content)", rest)
    end = m.end() + (nxt.start() if nxt else len(rest))
    head, section, after = body[:m.end()], body[m.end():end], body[end:]
    stripped = re.sub(
        r"(?ms)^### (?:Transcript|Slides|Slide digest)\b.*?(?=^### |^## |\Z)",
        "", section)
    if stripped == section:
        return body
    stripped = re.sub(r"\n{3,}", "\n\n", stripped)
    return head + stripped + after


def _drop_descriptor(slides_failed, videos_failed) -> str:
    """Human descriptor of the dropped media on a PARTIAL run, e.g.
    "slides 3,5 failed; video 2 failed" - fed into media_last_error and the loud
    per-clip line so a partial loss is never silent."""
    parts = []
    if slides_failed:
        parts.append("slide%s %s failed" % (
            "s" if len(slides_failed) > 1 else "",
            ",".join(str(i) for i in slides_failed)))
    if videos_failed:
        parts.append("video%s %s failed" % (
            "s" if len(videos_failed) > 1 else "",
            ",".join(str(i) for i in videos_failed)))
    return "; ".join(parts)


def _splice_crawled(body: str, section: str) -> str:
    """Upsert into an existing ## Crawled content (splice the new ### H3 block(s)
    in before the section end, keeping any existing caption) OR insert the fresh
    `section` before ## Source (else append). `section` is the full
    render_crawled output."""
    m = re.search(r"(?m)^## Crawled content\b", body)
    if m:
        rest = body[m.end():]
        nxt = re.search(r"(?m)^## (?!Crawled content)", rest)
        cut = m.end() + (nxt.start() if nxt else len(rest))
        head, after = body[:cut], body[cut:]
        h3 = re.search(r"(?m)^### ", section)
        blocks = (section[h3.start():] if h3 else section).rstrip("\n")
        if not PROV_RE.search(body[m.start():cut]):
            blocks = f"<!-- media-enriched {TODAY} via x-media -->\n\n" + blocks
        sep = "" if head.endswith("\n\n") else ("\n" if head.endswith("\n") else "\n\n")
        return head + sep + blocks + "\n" + after
    src = re.search(r"(?m)^## Source\b", body)
    if src:
        before, after = body[:src.start()], body[src.start():]
        sep = "" if before.endswith("\n\n") or before == "" else (
            "\n" if before.endswith("\n") else "\n\n")
        return before + sep + section + "\n\n" + after
    return body.rstrip("\n") + "\n\n" + section + "\n"


def _count_try(path: Path, error: str, network_up: bool):
    """Record one failed night on a clip; the last one gives it an end state.
    A failure the network could have caused counts only when the same run
    fetched another clip in full."""
    recurring = error in RECURRING_ERRORS and network_up
    counted = error in CLIP_ERRORS or (network_up and (
        error in NETWORK_ERRORS or error == "no_media_content" or error.startswith("partial_media:")))
    if not (counted or recurring):
        return
    text, has_crlf = read_clip(path)
    fm, fm_raw, body, present = parse_frontmatter(text)
    if not present or already_media_enriched(fm_raw) or _value(fm, "media_last_error") != error:
        return
    markers = {"media_enrichment_status": _value(fm, "media_enrichment_status") or None,
               "media_last_error": error}
    if recurring:
        markers["media_blocked_rev"] = MEDIA_FETCH_REV
    else:
        try:
            tries = int(_value(fm, "media_tries") or 0) + 1
        except ValueError:
            tries = 1
        markers["media_tries"] = tries
        if tries >= MAX_TRIES:
            markers["media_enrichment_status"] = "unavailable"
    new_fm_raw = upsert_media_markers(fm_raw, markers)
    given_up = markers.get("media_enrichment_status") == "unavailable"
    if given_up:
        new_fm_raw = drop_x_media_pending(new_fm_raw)
        if _value(fm, "needs_thread").lower() != "true":
            new_fm_raw = mark_terminal(new_fm_raw, "media_unavailable")
    written = f"---\n{new_fm_raw}\n---\n{body}"
    if not write_clip(path, written, has_crlf, expect=text):
        print(f"x {path.name}: changed while the try was counted, not counted tonight", file=sys.stderr)
        return
    disk = read_clip(path)[0]
    disk_fm, _, disk_body, disk_present = parse_frontmatter(disk)
    if not (disk_present and disk_body == body
            and all((k in disk_fm) == (v is not None) for k, v in markers.items())):
        if disk == written:
            write_clip(path, text, has_crlf)
            print(f"x {path.name}: try count REVERTED", file=sys.stderr)
        else:
            print(f"x {path.name}: changed while the try was counted, left as it is", file=sys.stderr)
    elif given_up:
        print(f"x {path.name}: given up after {MAX_TRIES} tries ({error})")


def write_crawled(path: Path, text: str, fm_raw: str, body: str, section: str,
                  has_crlf: bool, status: str = "ok", last_error: str = "null",
                  enriched: bool = True, extra: dict = None) -> bool:
    """Splice the ## Crawled content section into `body`, write the media_*
    markers, then re-read and verify: the new body is exactly what we wrote, the
    frontmatter still parses carrying every marker, and everything OUTSIDE the
    crawled section is byte-identical (scoped-G-3). Revert and return False on any
    mismatch; return True on a verified write.

    Full success (enriched=True) sets media_enriched_at and CLEARS
    x_media_pending. A PARTIAL write (enriched=False) writes the section for the
    media that DID survive but sets status=partial + a partial_media: last_error,
    withholds media_enriched_at, and PARKS x_media_pending: true so the clip stays
    selectable and is retried. Prior x-media H3 blocks are stripped first so a
    partial retry re-renders cleanly instead of duplicating."""
    new_body = _splice_crawled(_strip_prior_media(body), section)
    markers = {
        "media_enrichment_status": status,
        "media_last_error": last_error,
    }
    if enriched:
        markers["media_enriched_at"] = TODAY
    markers.update(extra or {})
    fm_raw = re.sub(r"(?m)^harvest_look:[ \t]*clean[ \t]*$", "harvest_look: not-looked-at", fm_raw)
    new_fm_raw = upsert_media_markers(fm_raw, markers)
    if enriched:
        new_fm_raw = drop_x_media_pending(new_fm_raw)
    else:
        new_fm_raw = set_x_media_pending(new_fm_raw)
    new_text = f"---\n{new_fm_raw}\n---\n{new_body}"
    write_clip(path, new_text, has_crlf)
    disk_text, _ = read_clip(path)
    disk_fm, _, disk_body, disk_present = parse_frontmatter(disk_text)
    ok = (disk_present
          and disk_body == new_body
          and all((k in disk_fm) == (v is not None) for k, v in markers.items())
          and _strip_crawled(body) == _strip_crawled(disk_body))
    if not ok:
        write_clip(path, text, has_crlf)
        return False
    return True

def _still_pending(path: Path) -> bool:
    try:
        fm = parse_frontmatter(read_clip(path)[0])[0]
    except (OSError, UnicodeError):
        return False
    return fm is not None and _value(fm, "x_media_pending").lower() == "true"


def find_clips(vault: Path, include_evidence: bool, include_done: bool = False):
    """Discover selectable clips. --include-evidence and --include-done are
    ORTHOGONAL pool switches (each opens exactly one gated pool, neither implies
    the other): the default inbox scan excludes _synthesis / _rejected /
    _deferred / _done / _evidence; --include-evidence adds _evidence (never its
    _rejected subfolder); --include-done adds the graduated _done pool, of which
    a clip that still waits for its media is always taken. A full
    historical backfill therefore passes BOTH flags."""
    root = vault / "Clippings"
    if not root.is_dir():
        return []
    out = []
    for p in sorted(root.rglob("*.md")):
        parts = p.parts
        if "_synthesis" in parts or p.name == "_deferred.md" or p.name.endswith(".transcript.md"):
            continue
        if "_done" in parts and not include_done and not _still_pending(p):
            continue
        if "_evidence" in parts:
            if not include_evidence:
                continue
            if "_rejected" in parts:
                continue
        out.append(p)
    return out


def is_selected(fm: dict, fm_raw: str, body: str):
    """Select an X clip that (1) has an x.com/twitter.com status source, (2) is
    not already media-enriched, and (3) references downloadable X media in its
    body. A PARTIAL / x_media_pending clip is still selectable through the same
    predicate: it carries no media_enriched_at and its original twimg refs
    remain, so it is retried until it fully enriches or the media is gone."""
    x = is_x_source(fm.get("source", ""))
    if not x or _ended(fm):
        return None
    if already_media_enriched(fm_raw):
        return None
    if not _has_twimg_media(body) and fm.get("media_probe_result") not in PROBE_MEDIA:
        return None
    return x


def is_probe_candidate(fm: dict, fm_raw: str, body: str):
    """An X clip with no media_enriched_at, no twimg body reference
    and no media_probe_at yet - one fxtwitter call decides whether it has a video.
    Once stamped it is never probed again, except a clip stamped "gone" that is
    still flagged pending: one more call makes it terminal."""
    x = is_x_source(fm.get("source", ""))
    if (not x or _ended(fm) or already_media_enriched(fm_raw)
            or _has_twimg_media(body)):
        return None
    left_pending = (fm.get("media_probe_result") == "gone"
                    and str(fm.get("x_media_pending", "")).strip().lower() == "true")
    if fm.get("media_probe_at") and not left_pending:
        return None
    return None if clip_settings.x_api_chosen() else x


def write_probe(path: Path, text: str, fm_raw: str, body: str, has_crlf: bool,
                markers: dict) -> bool:
    """Frontmatter-only probe stamp, scoped-G-3: re-read and require the body
    byte-identical and every marker present; revert and return False otherwise."""
    new_fm_raw = upsert_media_markers(fm_raw, markers)
    if markers.get("media_probe_result") == "gone":
        new_fm_raw = mark_source_gone(drop_x_media_pending(new_fm_raw))
    write_clip(path, f"---\n{new_fm_raw}\n---\n{body}", has_crlf)
    disk_text, _ = read_clip(path)
    disk_fm, _, disk_body, disk_present = parse_frontmatter(disk_text)
    if not (disk_present and disk_body == body
            and all(k in disk_fm for k in markers)):
        write_clip(path, text, has_crlf)
        return False
    return True


def _probe_log_path() -> Path:
    override = os.environ.get("HIMMEL_X_MEDIA_PROBE_LOG")
    return Path(override) if override else _home() / ".himmel" / "state" / "x-media-probe.jsonl"


def log_probe_event(kind: str, **fields) -> None:
    rec = {"v": 1, "ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
           "host": urllib.parse.urlparse(FXT_BASE).hostname,
           "source": "x-media-fetch", "kind": kind, **fields}
    try:
        path = _probe_log_path()
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "a", encoding="utf-8") as f:
            f.write(json.dumps(rec, ensure_ascii=False) + "\n")
    except OSError as e:
        print(f"x-media-fetch: probe log not written: {str(e)[:120]}", file=sys.stderr)


def _log_decision(x: dict, relpath: str, action: str, reason: str) -> None:
    log_probe_event("decision", clip=x["shortcode"], path=relpath,
                    action=action, reason=reason)


def _probe_logged(x: dict, relpath: str):
    result, duration, counts = fxt_probe(x)
    log_probe_event("probe", clip=x["shortcode"], path=relpath, url=_fxt_url(x),
                    result=result, videos=counts[0], photos=counts[1])
    return result, duration


def probe_clip(p: Path, x: dict, relpath: str) -> str:
    """Probe one clip and stamp the result. Returns the fxtwitter result, or
    "error" when nothing was (or could be) stamped."""
    result, duration = _probe_logged(x, relpath)
    if result == "error":
        print(f"? {relpath}: probe failed (will retry next run)")
        _log_decision(x, relpath, "skip", "probe-error-retry-next-run")
        return "error"
    text, has_crlf = read_clip(p)
    _fm, fm_raw, body, present = parse_frontmatter(text)
    if not present:
        _log_decision(x, relpath, "skip", "no-frontmatter")
        return "error"
    markers = {"media_probe_at": TODAY, "media_probe_result": result}
    if result == "no-video":
        markers["media_probe_rev"] = PROBE_REV
    if result in PROBE_MEDIA and duration:
        markers["media_video_duration_s"] = duration
    if not write_probe(p, text, fm_raw, body, has_crlf, markers):
        print(f"marker write REVERTED - probe NOT recorded for {relpath}",
              file=sys.stderr)
        _log_decision(x, relpath, "skip", "marker-write-reverted")
        return "error"
    print(f"? {relpath}: probe {markers['media_probe_result']}")
    _log_decision(x, relpath, "stamp", f"probe-{result}")
    return result


def _is_article(fm: dict) -> bool:
    return str(fm.get("tweet_is_article", "")).strip().strip('"') == "true"


def _probe_current(fm: dict) -> bool:
    return str(fm.get("media_probe_rev", "")).strip() == str(PROBE_REV)


def reprobe_no_video(args) -> int:
    todo = []
    sources = clip_settings.load_sources(args.vault)
    for p in find_clips(args.vault, args.include_evidence, args.include_done):
        try:
            text, _crlf = read_clip(p)
        except Exception:
            continue
        fm, fm_raw, _body, present = parse_frontmatter(text)
        if not present or fm.get("media_probe_result") != "no-video":
            continue
        if clip_settings.off_reason(sources, fm):
            continue
        if args.backfill_articles and (not _is_article(fm) or _probe_current(fm)):
            continue
        x = is_x_source(fm.get("source", ""))
        if x and not already_media_enriched(fm_raw) and not clip_settings.x_api_chosen():
            todo.append((p, x))
    capped = todo[: args.limit] if args.limit > 0 else todo
    if args.dry_run or not args.live:
        print(f"x-media-fetch: {len(capped)} clip(s) stamped no-video would be "
              f"re-probed (no probe without --live)")
        if len(todo) > len(capped):
            print(f"x-media-fetch: {len(todo) - len(capped)} more no-video clip(s) "
                  f"remain (capped by --limit; pass --limit 0 for all)")
        return 0
    restamped = kept = probed = 0
    for p, x in clip_queue.tracking(capped, lambda c: c[0]):
        relpath = p.relative_to(args.vault).as_posix()
        if PROBE_DELAY_S > 0 and not _budget_spent():
            time.sleep(_cap(PROBE_DELAY_S))
        if _budget_spent():
            break
        result, duration = _probe_logged(x, relpath)
        if result == "error" and _budget_spent():
            break
        probed += 1
        if args.backfill_articles and result in ("no-video", "gone"):
            text, has_crlf = read_clip(p)
            _fm, fm_raw, body, present = parse_frontmatter(text)
            if present:
                write_probe(p, text, fm_raw, body, has_crlf,
                            {"media_probe_rev": PROBE_REV})
        if result not in PROBE_MEDIA:
            kept += 1
            _log_decision(x, relpath, "skip",
                          "still-no-video" if result == "no-video"
                          else f"probe-{result}-keep-stamp")
            continue
        text, has_crlf = read_clip(p)
        _fm, fm_raw, body, present = parse_frontmatter(text)
        markers = {"media_probe_at": TODAY, "media_probe_result": result}
        if duration:
            markers["media_video_duration_s"] = duration
        if present and write_probe(p, text, fm_raw, body, has_crlf, markers):
            restamped += 1
            print(f"? {relpath}: re-probed no-video -> {result}")
            _log_decision(x, relpath, "stamp", f"reprobe-{result}")
        else:
            kept += 1
            _log_decision(x, relpath, "skip", "marker-write-reverted")
    print(f"x-media-fetch: reprobe-no-video: {probed} re-probed, "
          f"{restamped} re-stamped as media, {kept} left as no-video")
    if probed < len(capped):
        print(f"x-media-fetch: {len(capped) - probed} not re-probed (budget "
              f"{BUDGET_S}s spent; X_MEDIA_BUDGET_S=0 for no budget)")
    if len(todo) > len(capped):
        print(f"x-media-fetch: {len(todo) - len(capped)} more no-video clip(s) "
              f"remain (capped by --limit; pass --limit 0 for all)")
    return probed


def _article_recovery(args) -> int:
    """Restore the links and embeds older article sections dropped
    (fxtwitter-enrich.mjs --recover-articles)."""
    node = shutil.which("node")
    if not node:
        print("x-media-fetch: node not found; article links NOT recovered",
              file=sys.stderr)
        return 1
    cmd = [node, str(Path(__file__).with_name("fxtwitter-enrich.mjs")),
           "--vault", str(args.vault), "--recover-articles",
           "--limit", str(max(0, args.limit))]
    if args.apply:
        cmd.append("--apply")
    sys.stdout.flush()
    return subprocess.run(cmd).returncode


def backfill_inventory(args):
    """Print what --backfill-articles would do, per state. Reads only."""
    reprobe = enrich = done = text_only = 0
    for p in find_clips(args.vault, True, True):
        try:
            text, _crlf = read_clip(p)
        except Exception:
            continue
        fm, fm_raw, body, present = parse_frontmatter(text)
        if not present or not _is_article(fm) or not is_x_source(fm.get("source", "")):
            continue
        rel = p.relative_to(args.vault).as_posix()
        if already_media_enriched(fm_raw):
            done += 1
        elif fm.get("media_probe_result") == "no-video" and not _probe_current(fm):
            reprobe += 1
            print(f"PLAN {rel} -- re-probe")
        elif is_probe_candidate(fm, fm_raw, body):
            reprobe += 1
            print(f"PLAN {rel} -- probe")
        elif is_selected(fm, fm_raw, body):
            enrich += 1
            print(f"PLAN {rel} -- enrich")
        else:
            text_only += 1
    print(f"x-media-fetch: backfill-articles: {reprobe} to re-probe, {enrich} "
          f"to enrich, {done} already enriched, {text_only} without media "
          f"(dry run; pass --apply to write)")


def parse_args(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("vault", type=Path, nargs="?")
    ap.add_argument("--limit", type=int, default=DEFAULT_LIMIT)
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--include-evidence", action="store_true")
    ap.add_argument("--reprobe-no-video", action="store_true",
                    help="one-time backfill: probe again the clips stamped "
                         "media_probe_result: no-video and re-stamp those that "
                         "have media; writes nothing unless --live is given "
                         "(honours --limit)")
    ap.add_argument("--live", action="store_true",
                    help="with --reprobe-no-video: probe and re-stamp for real")
    ap.add_argument("--backfill-articles", action="store_true",
                    help="X Article backfill over the active, _evidence/ and "
                         "_done/ pools: restore dropped links/embeds, re-probe "
                         "no-video stamps, enrich media. Dry run unless "
                         "--apply; --limit caps each step")
    ap.add_argument("--apply", action="store_true",
                    help="with --backfill-articles: write")
    ap.add_argument("--include-done", action="store_true",
                    help="also scan _done/ graduated clips (the backfill pass)")
    ap.add_argument("--whisper-model", default=DEFAULT_WHISPER_MODEL)
    ap.add_argument("--digest-allow-fallback", action="store_true",
                    help="with --visual-digest, interactive runs only: Claude/Codex when local vision fails")
    ap.add_argument("--visual-digest", action="store_true",
                    help="after a clip is written: stage state, one vision call, ### Visual Digest")
    ap.add_argument("--min-sub-coverage", type=_pct,
                    default=DEFAULT_MIN_SUB_COVERAGE, metavar="PCT",
                    help="use platform subtitles only when they cover at least "
                         "this percent of the video, else fall back to whisper")
    ap.add_argument("--clean-vtt", type=Path, default=None, metavar="VTT",
                    help="print the cleaned transcript of a VTT file and exit")
    ap.add_argument("--apply-digest", type=Path, default=None, metavar="CLIP")
    ap.add_argument("--digest-file", type=Path, default=None, metavar="FILE")
    ap.add_argument("--repair-provenance", type=Path, default=None, metavar="CLIP")
    ap.add_argument("--flag-screen", type=Path, default=None, metavar="CLIP")
    ap.add_argument("--detail", default=None, metavar="DETAIL")
    return ap.parse_args(argv)


def _sound_hold_file() -> Path:
    """A computer that wants videos with sound checked by eye creates this file,
    empty. The first such clip to be tried is named in it by its full path, and
    every other one stays pending until the file is removed."""
    return _home() / ".himmel" / "state" / "x-media-sound-hold"


def _sound_held(clip: str) -> bool:
    """Claims the empty hold for this clip. Appends, so of two runs at once the
    first line wins; never creates the file, so a removed hold stays removed."""
    hold = _sound_hold_file()
    try:
        if not hold.read_text(encoding="utf-8").strip():
            fd = os.open(hold, os.O_WRONLY | os.O_APPEND)
            try:
                os.write(fd, (clip + "\n").encode("utf-8"))
            finally:
                os.close(fd)
        names = [n for n in hold.read_text(encoding="utf-8").split("\n") if n.strip()]
    except FileNotFoundError:
        return False
    return names[:1] != [clip]


def _has_crawled_transcript(text: str) -> bool:
    norm = text.replace("\r\n", "\n")
    m = re.search(r"(?m)^## Crawled content[ \t]*$", norm)
    if not m:
        return False
    rest = norm[m.end():]
    nxt = re.search(r"(?m)^## ", rest)
    section = rest[:nxt.start()] if nxt else rest
    return re.search(r"(?m)^### Transcript[ \t]*$", section) is not None


def _release_sound_hold(clip: Path):
    """Empties the hold again when the clip it names got no transcript, so there
    is nothing to check by eye and the next video with sound may claim it."""
    hold = _sound_hold_file()
    try:
        if (hold.read_text(encoding="utf-8").split("\n")[0] != str(clip)
                or _has_crawled_transcript(clip.read_text(encoding="utf-8"))):
            return
        os.close(os.open(hold, os.O_WRONLY | os.O_TRUNC))
    except FileNotFoundError:
        pass


def _fetch_clip_subs_or_media(p, x, args, scrapling):
    text0, _crlf0 = read_clip(p)
    fm0, _raw0, body0, present0 = parse_frontmatter(text0)
    fm0 = fm0 or {}
    try:
        dur_hint = int(fm0.get("media_video_duration_s", ""))
    except ValueError:
        dur_hint = None
    subs = None
    if (present0 and not re.search(r"pbs\.twimg\.com/media/", body0)
            and (_single_twimg_video(body0)
                 or fm0.get("media_probe_result") == "video")):
        subs = fetch_subs(x, args.min_sub_coverage, dur_hint)
    if subs:
        files, error, backend = [], None, "subs"
    else:
        preflight(bool(scrapling))
        files, error, backend = fetch_media(x, scrapling)
    return fm0, dur_hint, subs, files, error, backend


def _record_fetch_error(p, x, relpath, error, misses):
    text, has_crlf = read_clip(p)
    _fm, fm_raw, body, _present = parse_frontmatter(text)
    permanent = error == "removed"
    status = "deferred" if error.startswith("scrapling:") else "failed"
    if write_markers(p, text, fm_raw, body, has_crlf,
                     status=status, error=error, permanent=permanent):
        if permanent:
            drop_kept_segments(x)
        misses.append((p, error))
        print(f"x {relpath}: {status} ({error})")
    else:
        print(f"marker write REVERTED - failure NOT recorded for "
              f"{relpath}", file=sys.stderr)


def _check_sound_hold(p, relpath, subs, videos, sound_tried):
    if _sound_hold_file().exists() and (subs or any(_has_audio_stream(f) for _, f in videos)):
        if _sound_held(str(p.resolve())):
            text, has_crlf = read_clip(p)
            _fm, fm_raw, body, _present = parse_frontmatter(text)
            if not write_markers(p, text, fm_raw, body, has_crlf,
                                 status="deferred", error="sound_held",
                                 permanent=False):
                print(f"marker write REVERTED - hold NOT recorded for "
                      f"{relpath}", file=sys.stderr)
            print(f"- {relpath}: video with sound, held for the eye check")
            return True
        sound_tried.append(p.resolve())
    return False


def _collect_transcripts(videos, subs, dur_hint, whisper_model):
    expected_videos = len(videos)
    transcripts, no_speech, videos_failed = (
        transcribe_videos(videos, whisper_model) if videos
        else ([], [], []))
    if subs:
        transcripts, no_speech, videos_failed, expected_videos = [subs], [], [], 1
    elif len(transcripts) == 1:
        t0 = transcripts[0]
        t0["duration"] = dur_hint
        if dur_hint and t0.get("end_s") is not None:
            t0["coverage"] = min(100, int(round(t0["end_s"] / dur_hint * 100)))
    for t in transcripts:
        t["prov"] = prov_line(t)
    return transcripts, no_speech, videos_failed, expected_videos


def _fallback_video_screenshots(files, images, videos, no_speech, videos_failed):
    screenshot_image_positions = set()
    screenshots_taken = 0
    if videos_failed or no_speech:
        vmap = dict(videos)
        screenshots = {}
        still_failed = []
        for idx in sorted(videos_failed + no_speech):
            frame = soundless_video_frame(vmap[idx], idx in no_speech)
            if frame is None:
                still_failed.append(idx)
            else:
                screenshots[idx] = frame
        videos_failed = still_failed
        if screenshots:
            screenshots_taken = len(screenshots)
            rebuilt_images = []
            for i, f in enumerate(files, start=1):
                if i in screenshots:
                    rebuilt_images.append(screenshots[i])
                    screenshot_image_positions.add(len(rebuilt_images))
                elif f.suffix.lower() in IMAGE_EXTS:
                    rebuilt_images.append(f)
            images = rebuilt_images
    return images, videos_failed, screenshot_image_positions, screenshots_taken


def _slide_qual_suffix(screenshot_image_positions, cap, recompress_failed, total_images, expected_images):
    video_frame_slides = sum(
        1 for pos in screenshot_image_positions
        if pos <= cap and pos not in recompress_failed)
    capped_out = total_images - expected_images
    quals = []
    if video_frame_slides:
        quals.append(f"{video_frame_slides} video-frame")
    if capped_out:
        quals.append(f"{capped_out} capped")
    return " ({})".format(", ".join(quals)) if quals else ""


def _transcript_meta_and_note(transcripts):
    extra = {}
    if transcripts and len({t["source"] for t in transcripts}) == 1:
        extra["media_transcript_source"] = transcripts[0]["source"]
    if transcripts:
        extra["media_transcript_coverage"] = None
    if len(transcripts) == 1:
        t1 = transcripts[0]
        if t1.get("duration"):
            extra["media_video_duration_s"] = t1["duration"]
        if t1.get("coverage") is not None:
            extra["media_transcript_coverage"] = t1["coverage"]
    src_note = (f" [{transcripts[0]['source']}"
                + (f" {transcripts[0]['coverage']}%"
                   if transcripts[0].get("coverage") is not None else "")
                + "]" if len(transcripts) == 1 else "")
    return extra, src_note


def _finish_holds_and_misses(sound_tried, misses, network_up):
    for claimed in sound_tried:
        _release_sound_hold(claimed)
    for p, error in misses:
        try:
            with clip_queue.tracked(p):
                _count_try(p, error, network_up=network_up)
        except Exception as e:
            print(f"FAIL {p.name}: try not counted: {e}", file=sys.stderr)


def enrich_batch(args, selected, matched_total, remaining, run):
    """Download media, transcode/transcribe any video items, recompress + copy
    images into the vault, then write ONE ## Crawled content section per clip
    under the scoped-G-3 contract. Videos (incl. mixed-tweet video items) go
    through whisper only and are NEVER copied into the vault; a soundless GIF-like
    video falls back to a first-frame screenshot slide. Only transcript TEXT and
    image/frame files are written. Marker namespace is media_*.

    Per-clip isolation: the whole per-clip body is wrapped so an unexpected error
    on one clip is reported loudly and counted failed, never aborting the batch. A
    clip whose media only PARTIALLY survived is written honestly as
    media_enrichment_status: partial and KEEPS x_media_pending for retry."""
    import time
    enriched = 0
    partial = 0
    failed = 0
    held = 0
    sound_tried = []
    n_selected = 0
    misses = []
    py = scrapling_python()
    scrapling = py if py and scrapling_permitted(args.vault, "https://x.com/") else None
    for p, x in clip_queue.tracking(selected, lambda c: c[0]):
        if RATE_LIMIT_S > 0:
            if not _budget_spent():
                time.sleep(_cap(RATE_LIMIT_S))
            if _budget_spent():
                run["unstarted"] += 1
                continue
        n_selected += 1
        _note_attempt(p)
        relpath = p.relative_to(args.vault).as_posix()
        try:
            fm0, dur_hint, subs, files, error, backend = _fetch_clip_subs_or_media(
                p, x, args, scrapling)
            if error == "scrapling:download_timeout" and _budget_cut(n_selected + run["shared"]):
                print(f"- {relpath}: cut by the budget, left for the next run")
                run["cut"] += 1
                continue
            if error:
                _record_fetch_error(p, x, relpath, error, misses)
                failed += 1
                continue
            images = classify(files)["images"]
            videos = [(i, f) for i, f in enumerate(files, start=1)
                      if f.suffix.lower() in VIDEO_EXTS]
            if _check_sound_hold(p, relpath, subs, videos, sound_tried):
                held += 1
                continue
            transcripts, no_speech, videos_failed, expected_videos = _collect_transcripts(
                videos, subs, dur_hint, args.whisper_model)
            images, videos_failed, screenshot_image_positions, screenshots_taken = (
                _fallback_video_screenshots(files, images, videos, no_speech, videos_failed))
            expected_videos -= screenshots_taken
            slug = f"{p.stem}-{x['shortcode']}"
            cap = ARTICLE_SLIDE_CAP if _is_article(fm0) else SLIDE_CAP
            expected_images = len(images[:cap])
            media_dir = _media_dir(args.vault, slug)
            media_pre_existed = media_dir.exists()
            slide_embeds, slides_failed = (
                render_slides(images, slug, args.vault, cap) if images else ([], []))
            recompress_failed = set(slides_failed)
            if (videos_failed or slides_failed) and _budget_cut(n_selected + run["shared"]):
                if not media_pre_existed:
                    shutil.rmtree(media_dir, ignore_errors=True)
                print(f"- {relpath}: cut by the budget, left for the next run")
                run["cut"] += 1
                continue
            qual_suffix = _slide_qual_suffix(
                screenshot_image_positions, cap, recompress_failed, len(images), expected_images)
            text, has_crlf = read_clip(p)
            fm, fm_raw, body, present = parse_frontmatter(text)
            if not present:
                print(f"x {relpath}: no frontmatter")
                failed += 1
                continue
            if transcripts:
                emit_transcript_artifact(args, p, transcripts, fm.get("source", "").strip('"'),
                                         "+".join(sorted({t["source"] for t in transcripts})), expected_videos)
            if not transcripts and not slide_embeds:
                if not write_markers(p, text, fm_raw, body, has_crlf,
                                     status="failed", error="no_media_content",
                                     permanent=False,
                                     extra=({"media_transcript_source": "none"}
                                            if expected_videos else None)):
                    print(f"marker write REVERTED - failure NOT recorded for "
                          f"{relpath}", file=sys.stderr)
                misses.append((p, "no_media_content"))
                print(f"x {relpath}: no transcript/slides")
                failed += 1
                continue
            section = render_crawled(transcripts, slide_embeds, None)
            extra, src_note = _transcript_meta_and_note(transcripts)
            is_partial = (len(slide_embeds) < expected_images
                          or len(transcripts) < expected_videos)
            if is_partial:
                descriptor = _drop_descriptor(slides_failed, videos_failed)
                ok = write_crawled(p, text, fm_raw, body, section, has_crlf,
                                   status="partial",
                                   last_error="partial_media:" + descriptor,
                                   enriched=False, extra=extra)
                if ok:
                    print(f"~ {relpath}: partial "
                          f"({len(slide_embeds)}/{expected_images} slides"
                          f"{qual_suffix}, "
                          f"{len(transcripts)}/{expected_videos} transcripts; "
                          f"{descriptor})")
                    finish_enrichment(args, p, slug, videos, transcripts)
                    misses.append((p, "partial_media:" + descriptor))
                    partial += 1
                else:
                    _cleanup_orphan_media(media_dir, slide_embeds,
                                          media_pre_existed, relpath)
                    failed += 1
            elif write_crawled(p, text, fm_raw, body, section, has_crlf,
                               extra=extra):
                drop_kept_segments(x)
                print(f"v {relpath}: {len(slide_embeds)} slides{qual_suffix} + "
                      f"{len(transcripts)} transcript{src_note}"
                      f"{'' if backend == 'subs' else f' [{backend}]'}")
                finish_enrichment(args, p, slug, videos, transcripts)
                enriched += 1
            else:
                _cleanup_orphan_media(media_dir, slide_embeds,
                                      media_pre_existed, relpath)
                failed += 1
        except Exception as e:
            print(f"FAIL {relpath}: unexpected: {e}", file=sys.stderr)
            failed += 1
            continue
    _finish_holds_and_misses(sound_tried, misses, enriched > 0 or held > 0)
    if run["probed"]:
        print(f"x-media-fetch: probed {run['probed']}, {n_selected} selected")
    print(f"\nx-media-fetch: {n_selected} selected, {enriched} enriched, "
          f"{partial} partial, {failed} failed")
    if held:
        print(f"x-media-fetch: {held} held (video with sound; remove "
              f"{_sound_hold_file()} once the first is checked)")
    if remaining > 0:
        print(f"x-media-fetch: {matched_total} matched, {n_selected} "
              f"processed, {remaining} remaining (capped by --limit; pass "
              f"--limit 0 for all)")
    _report_unstarted(run["unstarted"] + run["cut"])


def _cleanup_orphan_media(media_dir: Path, slide_embeds, pre_existed: bool,
                          relpath: str):
    """A G-3-reverted write leaves the clip body clean but the recompressed slide
    JPEGs already sit in Clippings/_media/<slug>/ - orphans with no clip
    referencing them. Remove the media dir we created THIS pass (only if it did
    not pre-exist, so a prior run's slides are never nuked) and note it."""
    if slide_embeds and not pre_existed and media_dir.exists():
        shutil.rmtree(media_dir, ignore_errors=True)
        print(f"x {relpath}: G-3 verify failed (reverted; orphan _media cleaned)")
    else:
        print(f"x {relpath}: G-3 verify failed (reverted)")


def _sha(s: str) -> str:
    return hashlib.sha256(s.encode("utf-8")).hexdigest()


def run_apply_digest(clip: Path, digest_file: Path) -> int:
    """Mechanical slide-digest applier (scoped-G-3). The agent reads the slide
    images/frames and writes the digest TEXT to `digest_file` (untrusted ->
    treated as data, never executed); the tool inserts exactly ONE ### Slide
    digest H3 inside ## Crawled content (where the pending marker sat) and strips
    the single <!-- slides-pending-digest --> marker. Scoped-G-3 is enforced two
    ways: (1) the reconstruction check proves the transform is exactly one H3
    added + one marker removed; (2) the post-write fm_raw hash equality proves the
    frontmatter is byte-identical (the digest only ever touches the body). Reverts
    to baseline on any violation. Exit 0 success, 1 usage, 3 (reverted) on G-3
    failure."""
    if digest_file is None or not clip.is_file() or not digest_file.is_file():
        print("x-media-fetch --apply-digest: need <clip> and --digest-file "
              "<existing file>", file=sys.stderr)
        return 1
    text, has_crlf = read_clip(clip)
    baseline = _sha(text)
    fm, fm_raw, body, present = parse_frontmatter(text)
    if not present:
        print("x-media-fetch --apply-digest: no frontmatter", file=sys.stderr)
        return 1
    marker = "<!-- slides-pending-digest -->"
    if body.count(marker) != 1:
        print("x-media-fetch --apply-digest: expected exactly one pending "
              "marker; found %d" % body.count(marker), file=sys.stderr)
        return 1
    prov_m = PROV_RE.search(body)
    if prov_m is None or body.index(marker) < prov_m.end():
        print("x-media-fetch --apply-digest: pending marker is not inside an "
              "x-media crawled section (no 'via x-media' provenance before it); "
              "refusing", file=sys.stderr)
        return 1
    digest = digest_file.read_text(encoding="utf-8").strip()
    digest = digest.replace(marker, "[slides-pending-digest]")
    h3 = "### Slide digest\n" + digest + "\n"
    idx = body.index(marker)
    new_body = body[:idx] + h3 + "\n" + body[idx + len(marker):]
    new_body = new_body.replace(marker, "", 1) if marker in new_body else new_body
    reconstructed = new_body.replace(h3 + "\n", marker, 1)
    if reconstructed != body:
        print("x-media-fetch --apply-digest: scoped-G-3 reconstruction "
              "mismatch; refusing", file=sys.stderr)
        return 3
    new_text = f"---\n{fm_raw}\n---\n{new_body}"
    write_clip(clip, new_text, has_crlf)
    disk, _ = read_clip(clip)
    dfm, dfm_raw, dbody, dpresent = parse_frontmatter(disk)
    ok = dpresent and dbody == new_body and _sha(dfm_raw) == _sha(fm_raw)
    if not ok:
        write_clip(clip, text, has_crlf)
        if _sha(read_clip(clip)[0]) != baseline:
            print("x-media-fetch --apply-digest: REVERT FAILED", file=sys.stderr)
        print("x-media-fetch --apply-digest: post-write verify failed; "
              "reverted", file=sys.stderr)
        return 3
    print(f"OK apply-digest {clip.name}: 1 ### Slide digest H3 added, marker stripped")
    return 0


def _vault_root_from_clip(clip: Path) -> Path:
    """Vault root = the directory above the clip's Clippings/ ancestor (the
    clip lives at <vault>/Clippings/..., possibly nested under a pool like
    _done/2026-05/). Walk parents rather than assume a fixed depth."""
    for p in clip.resolve().parents:
        if p.name == "Clippings":
            return p.parent
    return clip.resolve().parent


def run_repair_provenance(clip: Path) -> int:
    """One-time mechanical repair for clips already written by
    the pre-fix _splice_crawled: a ### Slides block + exactly one
    <!-- slides-pending-digest --> marker were spliced into a PRE-EXISTING
    ## Crawled content section (e.g. from an earlier fxtwitter pass) with NO
    <!-- media-enriched ... via x-media --> provenance comment, so
    --apply-digest's provenance guard refuses them forever. Not applicable
    (exit 1, no write) when there is no ## Crawled content section, no
    ### Slides block + exactly one pending marker inside it, or the section
    already carries x-media provenance.

    Anti-forgery: BEFORE stamping provenance, every
    ![[Clippings/_media/<slug>/slide-NN.jpg]] embed in the ### Slides block
    must resolve to a file that actually exists on disk (relative to the
    vault root derived from the clip's own path) - a bare Slides block with no
    embeds, or an embed pointing at a missing file, is refused. This prevents
    laundering a forged/planted marker into one --apply-digest will accept.

    Scoped-G-3: a reconstruction check (removing exactly the inserted
    provenance text reproduces the pre-write body byte-for-byte) plus fm_raw
    hash immutability, mirroring run_apply_digest. Reverts on any violation.
    Exit 0 repaired, 1 usage/not-applicable, 3 G-3 failure."""
    if not clip.is_file():
        print("x-media-fetch --repair-provenance: clip not found: %s" % clip,
              file=sys.stderr)
        return 1
    text, has_crlf = read_clip(clip)
    _fm, fm_raw, body, present = parse_frontmatter(text)
    if not present:
        print("x-media-fetch --repair-provenance: no frontmatter",
              file=sys.stderr)
        return 1
    m = re.search(r"(?m)^## Crawled content\b", body)
    if not m:
        print("x-media-fetch --repair-provenance: no ## Crawled content "
              "section; not applicable", file=sys.stderr)
        return 1
    rest = body[m.end():]
    nxt = re.search(r"(?m)^## (?!Crawled content)", rest)
    sec_end = m.end() + (nxt.start() if nxt else len(rest))
    section = body[m.start():sec_end]
    marker = "<!-- slides-pending-digest -->"
    marker_re = re.compile(r"(?m)^" + re.escape(marker) + r"[ \t]*$")
    slides_m = re.search(r"(?m)^### Slides[ \t]*$", section)
    if slides_m:
        after_slides = section[slides_m.end():]
        nxt_h = re.search(r"(?m)^#{2,3} ", after_slides)
        slides_end = slides_m.end() + (nxt_h.start() if nxt_h else len(after_slides))
        slides_block = section[slides_m.start():slides_end]
    else:
        slides_block = ""
    if not slides_m or len(marker_re.findall(slides_block)) != 1:
        print("x-media-fetch --repair-provenance: no ### Slides block + "
              "exactly one pending marker line in the ### Slides block; not "
              "applicable", file=sys.stderr)
        return 1
    if PROV_RE.search(section):
        print("x-media-fetch --repair-provenance: section already carries "
              "x-media provenance; not applicable", file=sys.stderr)
        return 1
    embeds = re.findall(r"(?m)^!\[\[(Clippings/_media/[^\]]+?)\]\]$",
                        slides_block)
    vault_root = _vault_root_from_clip(clip)
    media_root = (vault_root / "Clippings" / "_media").resolve()

    def _contained_slide(embed: str) -> bool:
        try:
            p = (vault_root / embed).resolve()
        except (OSError, RuntimeError):
            return False
        return p.is_relative_to(media_root) and p.is_file()

    missing = [e for e in embeds if not _contained_slide(e)]
    if not embeds or missing:
        print("x-media-fetch --repair-provenance: refusing - referenced "
              "slide file(s) missing on disk: %s"
              % (", ".join(missing) if missing else "(no slide embeds found)"),
              file=sys.stderr)
        return 1
    slides_abs = m.start() + slides_m.start()
    before, after = body[:slides_abs], body[slides_abs:]
    sep = "" if before.endswith("\n\n") else ("\n" if before.endswith("\n") else "\n\n")
    prov = f"<!-- media-enriched {TODAY} via x-media -->"
    inserted = sep + prov + "\n\n"
    new_body = before + inserted + after
    reconstructed = new_body.replace(inserted, "", 1)
    if reconstructed != body:
        print("x-media-fetch --repair-provenance: scoped-G-3 reconstruction "
              "mismatch; refusing", file=sys.stderr)
        return 3
    new_text = f"---\n{fm_raw}\n---\n{new_body}"
    write_clip(clip, new_text, has_crlf)
    disk, _ = read_clip(clip)
    _dfm, dfm_raw, dbody, dpresent = parse_frontmatter(disk)
    ok = dpresent and dbody == new_body and _sha(dfm_raw) == _sha(fm_raw)
    if not ok:
        write_clip(clip, text, has_crlf)
        print("x-media-fetch --repair-provenance: post-write verify failed; "
              "reverted", file=sys.stderr)
        return 3
    print(f"OK repair-provenance {clip.name}: x-media provenance inserted "
          f"before ### Slides")
    return 0


def run_flag_screen(clip: Path, detail: str) -> int:
    """Mechanical injection re-screen writer (Step 5). The Step-5 scanner
    (harvest-clip-body-batch --scan-only) is READ-ONLY; when it HITS, the agent
    hands the comma-joined pattern-class names (or `screen-error` on a fail-closed
    scanner error) here and the TOOL writes ONLY harvest_flag: injection-suspect +
    harvest_flag_detail: <detail> into the frontmatter. Same verified-write
    discipline as write_markers: baseline text, re-read from disk, body
    byte-identity, revert on any mismatch. Idempotent. The body is never touched.
    Exit 0 verified, 1 usage, 3 reverted."""
    if not detail or not clip.is_file():
        print("x-media-fetch --flag-screen: need <clip> and --detail "
              "<comma-classes|screen-error>", file=sys.stderr)
        return 1
    text, has_crlf = read_clip(clip)
    fm, fm_raw, body, present = parse_frontmatter(text)
    if not present:
        print("x-media-fetch --flag-screen: no frontmatter", file=sys.stderr)
        return 1
    new_fm_raw = upsert_harvest_flag(fm_raw, detail)
    new_text = f"---\n{new_fm_raw}\n---\n{body}"
    write_clip(clip, new_text, has_crlf)
    disk_text, _ = read_clip(clip)
    disk_fm, _, disk_body, disk_present = parse_frontmatter(disk_text)
    ok = (disk_present and disk_body == body
          and disk_fm.get("harvest_flag") == "injection-suspect"
          and disk_fm.get("harvest_flag_detail") == detail)
    if not ok:
        write_clip(clip, text, has_crlf)
        print("x-media-fetch --flag-screen: post-write verify failed; "
              "reverted", file=sys.stderr)
        return 3
    print(f"OK flag-screen {clip.name}: harvest_flag=injection-suspect "
          f"detail={detail}")
    return 0


def _dispatch_single_clip_mode(args):
    if args.apply_digest is not None:
        sys.exit(run_apply_digest(args.apply_digest, args.digest_file))
    if args.repair_provenance is not None:
        with clip_queue.tracked(args.repair_provenance):
            rc = run_repair_provenance(args.repair_provenance)
        sys.exit(rc)
    if args.flag_screen is not None:
        sys.exit(run_flag_screen(args.flag_screen, args.detail))
    if args.clean_vtt is not None:
        print(clean_vtt(args.clean_vtt.read_text(encoding="utf-8",
                                                 errors="replace"))[0])
        sys.exit(0)


def _select_candidates(args, sources):
    clips = find_clips(args.vault, args.include_evidence, args.include_done)
    cands = []
    for p in clips:
        try:
            text, _has_crlf = read_clip(p)
        except Exception:
            continue
        fm, fm_raw, body, present = parse_frontmatter(text)
        if not present or (args.backfill_articles and not _is_article(fm)):
            continue
        if clip_settings.off_reason(sources, fm):
            continue
        if args.limit > 0 and _held(fm):
            continue
        x = is_selected(fm, fm_raw, body)
        probe = False
        if not x:
            x = is_probe_candidate(fm, fm_raw, body)
            probe = True
        if x:
            cands.append((p, x, probe, _tried(fm),
                          str(fm.get("date_clipped", "")).strip().strip('"'),
                          _helper_miss(fm), _value(fm, "media_attempted_at")))
    cands.sort(key=lambda c: c[4], reverse=True)
    cands.sort(key=lambda c: (c[3], c[5], c[2]))
    cands = _reserve_oldest(cands, args.limit)
    cands = [c[:3] for c in cands]
    matched_total = len(cands)
    cands = cands[: args.limit] if args.limit > 0 else cands
    remaining = matched_total - len(cands)
    return cands, matched_total, remaining


def _print_dry_run_plan(vault, cands, matched_total, remaining):
    selected = [(p, x) for p, x, probe in cands if not probe]
    for p, x in selected:
        print(f"PLAN {p.relative_to(vault).as_posix()} -- "
              f"would fetch status/{x['shortcode']} [dry-run]")
    nprobe = len(cands) - len(selected)
    if nprobe:
        print(f"x-media-fetch: {nprobe} clip(s) would be probed via "
              f"fxtwitter (no probe in --dry-run)")
    print(f"\nx-media-fetch: {len(selected)} selected, 0 enriched "
          f"(dry_run=True)")
    if remaining > 0:
        print(f"x-media-fetch: {matched_total} matched, {len(selected)} "
              f"processed, {remaining} remaining (capped by --limit; pass "
              f"--limit 0 for all)")


def _stream_candidates(vault, cands, run):
    """Each candidate in queue order, probed only when it needs it, so a clip
    its probe finds is enriched before the next probe spends the budget.
    After the first, a clip starts only with room for one bounded fetch."""
    started = 0
    for i, (p, x, probe) in enumerate(cands):
        if _budget_spent():
            run["unstarted"] += len(cands) - i
            return
        if probe:
            if PROBE_DELAY_S > 0:
                time.sleep(_cap(PROBE_DELAY_S))
                if _budget_spent():
                    run["unstarted"] += len(cands) - i
                    return
            run["probed"] += 1
            with clip_queue.tracked(p):
                probed = probe_clip(p, x, p.relative_to(vault).as_posix())
            if probed == "error" and _budget_spent():
                run["unstarted"] += len(cands) - i
                return
            if probed not in PROBE_MEDIA:
                _note_attempt(p)
                continue
            if _budget_spent():
                run["unstarted"] += len(cands) - i
                return
        if (started or run["shared"]) and _no_room_for_fetch():
            run["unstarted"] += len(cands) - i
            return
        started += 1
        yield p, x


def main():
    args = parse_args(sys.argv[1:])
    _dispatch_single_clip_mode(args)
    if args.vault is None or not args.vault.is_dir():
        print("x-media-fetch: vault path required (or not a dir)", file=sys.stderr)
        sys.exit(1)
    if args.apply and not args.backfill_articles:
        print("x-media-fetch: --apply needs --backfill-articles", file=sys.stderr)
        sys.exit(1)
    try:
        sources = clip_settings.load_sources(args.vault)
    except ValueError as e:
        print(f"x-media-fetch: {e}", file=sys.stderr)
        sys.exit(1)
    off = clip_settings.off_reason(sources, {"source": "https://x.com/", "clipped_via": "any"})
    if off:
        print(f"x-media-fetch: {off}: nothing to do")
        sys.exit(0)
    global RUN_DEADLINE
    recover_rc = 0
    shared_budget = False
    if args.backfill_articles:
        args.include_evidence = args.include_done = True
        args.apply = args.apply and not args.dry_run
        started_at = time.monotonic()
        RUN_DEADLINE = started_at + BUDGET_S if args.apply and BUDGET_S > 0 else None
        recover_rc = _article_recovery(args)
        if not args.apply:
            backfill_inventory(args)
            sys.exit(1 if recover_rc else 0)
        args.live = True
        reprobed = reprobe_no_video(args)
        shared_budget = reprobed > 0 or time.monotonic() - started_at > RECOVERY_SPENT_S
    elif args.reprobe_no_video:
        reprobe_no_video(args)
        sys.exit(0)
    cands, matched_total, remaining = _select_candidates(args, sources)

    if args.dry_run:
        _print_dry_run_plan(args.vault, cands, matched_total, remaining)
        sys.exit(0)

    if BUDGET_S > 0 and RUN_DEADLINE is None:
        RUN_DEADLINE = time.monotonic() + BUDGET_S
    run = {"probed": 0, "unstarted": 0, "cut": 0, "shared": shared_budget}
    enrich_batch(args, _stream_candidates(args.vault, cands, run), matched_total, remaining, run)
    if recover_rc:
        print("x-media-fetch: article link recovery reported failures",
              file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
