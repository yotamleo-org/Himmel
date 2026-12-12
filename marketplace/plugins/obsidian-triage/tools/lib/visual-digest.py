#!/usr/bin/env python3
"""visual-digest.py - one vision call per clip -> an inline `### Visual Digest`.

Also holds the shared clip-artifact helpers the media fetchers use:
  gpu_lock()                    one flock for every GPU job (whisper, local vision)
  write_transcript_artifact()   _evidence/<slug>.transcript.md, BEFORE any summary
  upsert_h3()                   replace or append one `### <heading>` block in a note
  mark_stage_done()             visual_digest/transcript stage done in the note frontmatter

Provider order: local-ollama, then anthropic, then openai-codex. Every call is
checked against scripts/guardrails/egress-matrix.json for corpus luna-clippings;
Gemini, OpenRouter and google-gemini-api are refused here whatever the matrix says.

CLI: visual-digest.py --note NOTE.md --slug S [--carousel] [--providers a,b]
                      [--work-dir DIR] MEDIA...
"""
import argparse
import base64
import contextlib
import datetime
import fcntl
import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import shutil
import urllib.parse
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
CORPUS = "luna-clippings"
PURPOSE = "vision"
LOCAL_PROVIDERS = ("local-ollama",)
FALLBACK_PROVIDERS = ("anthropic", "openai-codex")
DEFAULT_PROVIDERS = LOCAL_PROVIDERS
RETRY_BASE_S = 900
RETRY_MAX_S = 21600
HARD_DENY = frozenset({"google-gemini", "gemini", "google-gemini-api", "openrouter"})
OLLAMA_URL = os.environ.get("OLLAMA_HOST_URL", "http://127.0.0.1:11434")
OLLAMA_MODELS = ("gemma4:26b", "qwen3.6:27b")
OLLAMA_MAX_IMAGES = 4
OLLAMA_EMPTY_RETRIES = 3
OLLAMA_RETRY_WAIT_S = 10
OLLAMA_TIMEOUT = int(os.environ.get("VISUAL_DIGEST_OLLAMA_TIMEOUT", "600"))
CLI_TIMEOUT = int(os.environ.get("VISUAL_DIGEST_CLI_TIMEOUT", "600"))
DETAIL_MAX = 3
PROMPT = """You are describing a short clip from still frames. The first images are numbered contact sheets
(tiles numbered in reading order), followed by full-size detail frames.
Write exactly three sections, markdown, nothing else:

**Visual Thesis:** one or two sentences on what the clip shows and argues.
**UI/CV Mechanism & Motion:** how the interface, algorithm or scene works and how it changes across the numbered frames.
**Verbatim Code/Diagram Text:** text, code or diagram labels copied exactly from the detail frames, in a fenced block; write "none" if there is none. Never guess unreadable text.
"""


def _load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), HERE / f"{name}.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def gpu_lock_path():
    """Same file for cron (no XDG_RUNTIME_DIR in its env) and interactive jobs."""
    base = os.environ.get("XDG_RUNTIME_DIR")
    if not base:
        run_dir = Path(f"/run/user/{os.getuid()}")
        base = str(run_dir) if run_dir.is_dir() else str(Path.home() / ".cache")
    return Path(base) / "luna" / "gpu.lock"


@contextlib.contextmanager
def gpu_lock(path=None):
    """Exclusive flock held for the block; blocks until the previous GPU job ends."""
    p = Path(path) if path else gpu_lock_path()
    p.parent.mkdir(parents=True, exist_ok=True)
    with open(p, "a") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(f, fcntl.LOCK_UN)


def find_matrix():
    env = os.environ.get("HIMMEL_EGRESS_MATRIX")
    if env:
        return Path(env)
    for parent in HERE.parents:
        cand = parent / "scripts" / "guardrails" / "egress-matrix.json"
        if cand.is_file():
            return cand
    return None


def provider_allowed(provider, corpus=CORPUS, purpose=PURPOSE, matrix=None):
    """First-match-wins over the egress matrix rules, then its default. Fails closed;
    with no matrix on disk only local-ollama (zero egress) is allowed."""
    if provider in HARD_DENY:
        return False
    path = matrix or find_matrix()
    if path is None or not Path(path).is_file():
        return provider == "local-ollama"
    try:
        m = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return False
    for r in m.get("rules", []):
        if all(r.get(k) in ("*", v) for k, v in (("corpus", corpus), ("provider", provider), ("purpose", purpose))):
            return r.get("verdict") in ("allow", "allow+log")
    return m.get("default") in ("allow", "allow+log")


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


NO_PROXY = urllib.request.build_opener(urllib.request.ProxyHandler({}), _NoRedirect)


def _b64(p):
    return base64.b64encode(Path(p).read_bytes()).decode()


def ollama_models():
    """Vision-capable local models, preferred first."""
    forced = os.environ.get("VISUAL_DIGEST_OLLAMA_MODEL")
    if forced:
        return [forced]
    found = []
    for name in OLLAMA_MODELS:
        req = urllib.request.Request(f"{OLLAMA_URL}/api/show", json.dumps({"model": name}).encode(),
                                     {"Content-Type": "application/json"})
        try:
            with NO_PROXY.open(req, timeout=20) as r:
                if "vision" in (json.load(r).get("capabilities") or []):
                    found.append(name)
        except (OSError, ValueError):
            continue
    if not found:
        raise RuntimeError("no_ollama_vision_model")
    return found


def _ollama_chat(model, images, prompt):
    body = {"model": model, "stream": False, "think": False, "keep_alive": 0,
            "options": {"temperature": 0.2, "num_ctx": 8192},
            "messages": [{"role": "user", "content": prompt, "images": [_b64(i) for i in images[:OLLAMA_MAX_IMAGES]]}]}
    req = urllib.request.Request(f"{OLLAMA_URL}/api/chat", json.dumps(body).encode(),
                                 {"Content-Type": "application/json"})
    for _ in range(OLLAMA_EMPTY_RETRIES):
        with NO_PROXY.open(req, timeout=OLLAMA_TIMEOUT) as r:
            content = json.load(r)["message"]["content"]
        if content.strip():
            return content
        time.sleep(OLLAMA_RETRY_WAIT_S)
    raise RuntimeError("empty_response")


def call_ollama(images, prompt):
    """Each vision-capable local model in turn; the next one only after the first fails or stays empty.
    local-ollama is the zero-egress route, so a non-loopback OLLAMA_HOST_URL is refused."""
    if urllib.parse.urlparse(OLLAMA_URL).hostname not in ("127.0.0.1", "localhost", "::1"):
        raise RuntimeError("ollama_host_not_loopback")
    errors = []
    with gpu_lock():
        for model in ollama_models():
            try:
                text = _ollama_chat(model, images, prompt)
                normalize_digest(text)
                return text, model
            except (OSError, ValueError, RuntimeError) as e:
                errors.append(f"{model}:{e}")
    raise RuntimeError("; ".join(errors))


def _repo_script(rel):
    for parent in HERE.parents:
        if (parent / rel).is_file():
            return parent / rel
    return None


def call_claude(images, prompt):
    """claude -p, preflighted per the billing rule, JSON output, explicit permission mode."""
    pre = _repo_script("scripts/lib/usage-preflight.sh")
    if pre is None:
        raise RuntimeError("usage_preflight_missing")
    pf = subprocess.run(["bash", str(pre)], capture_output=True, text=True, timeout=120)
    v = pf.stdout.split()
    if pf.returncode != 0 or "PROCEED" not in v:
        raise RuntimeError(f"claude_preflight:{v[-1] if v else 'none'}")
    model = os.environ.get("VISUAL_DIGEST_CLAUDE_MODEL", "sonnet")
    listing = "\n".join(f"- {i}" for i in images)
    scopes = sorted({f"Read(/{Path(i).resolve().parent}/**)" for i in images})
    cmd = ["claude", "-p", "--output-format", "json", "--permission-mode", "dontAsk",
           "--allowedTools", *scopes, "--model", model,
           f"{prompt}\nRead these image files in order, then answer:\n{listing}"]
    p = subprocess.run(cmd, capture_output=True, text=True, timeout=CLI_TIMEOUT)
    if p.returncode != 0:
        raise RuntimeError(f"claude_rc{p.returncode}")
    d = json.loads(p.stdout)
    if d.get("is_error"):
        raise RuntimeError("claude_error")
    return d["result"], f"claude-{model}"


def call_codex(images, prompt):
    cmd = ["codex", "exec", "--skip-git-repo-check", "-s", "read-only"]
    for i in images:
        cmd += ["-i", str(i)]
    cmd += ["--", prompt]
    p = subprocess.run(cmd, capture_output=True, text=True, timeout=CLI_TIMEOUT)
    if p.returncode != 0 or not p.stdout.strip():
        raise RuntimeError(f"codex_rc{p.returncode}")
    return p.stdout.strip(), "codex"


CALLERS = {"local-ollama": call_ollama, "anthropic": call_claude, "openai-codex": call_codex}


def vision_call(images, providers=DEFAULT_PROVIDERS, prompt=PROMPT, callers=None):
    """-> (text, provider, model, seconds). Every provider is egress-checked before it is called."""
    callers = callers or CALLERS
    errors = []
    for prov in providers:
        if not provider_allowed(prov):
            errors.append(f"{prov}:egress_denied")
            continue
        fn = callers.get(prov)
        if fn is None:
            errors.append(f"{prov}:unknown")
            continue
        t0 = time.monotonic()
        try:
            text, model = fn(images, prompt)
            normalize_digest(text)
        except Exception as e:
            errors.append(f"{prov}:{type(e).__name__}:{e}")
            continue
        return text, prov, model, round(time.monotonic() - t0, 1)
    raise RuntimeError("no_provider: " + "; ".join(errors))


LABELS = ("Visual Thesis", "UI/CV Mechanism & Motion", "Verbatim Code/Diagram Text")


def normalize_digest(raw):
    """Body holding the three labelled parts, in order; a missing part reads `none`."""
    text = re.sub(r"(?s)<think>.*?</think>", "", raw).strip()
    marks = []
    for lab in LABELS:
        m = re.search(r"(?mi)^[ \t#>*_-]*" + re.escape(lab) + r"[ \t*_]*[:\-]?[ \t*_]*\n?", text)
        marks.append((m.start(), m.end()) if m else None)
    if not any(marks):
        raise RuntimeError("unparseable_digest")
    out, parts = [], []
    for i, lab in enumerate(LABELS):
        if marks[i] is None:
            out.append(f"**{lab}:** none")
            parts.append("none")
            continue
        end = min([m[0] for m in marks[i + 1:] if m and m[0] >= marks[i][1]] or [len(text)])
        part = text[marks[i][1]:end].strip() or "none"
        out.append(f"**{lab}:**" + ("\n" if part.startswith("```") else " ") + part)
        parts.append(part)
    if all(p.lower() == "none" for p in parts[:2]):
        raise RuntimeError("unparseable_digest")
    joined = "\n\n".join(out)
    if joined.count("```") % 2:
        joined = re.sub(r"\n*```\s*\Z", "", joined) if joined.rstrip().endswith("```") else joined + "\n```"
    return joined


def render_digest(raw, provider, model):
    return (f"<!-- visual-digest {datetime.date.today().isoformat()} via {provider}:{model} -->\n"
            + normalize_digest(raw))


def upsert_h3(body, heading, content):
    """Replace the `### heading` block, else append it to the media section
    (## Crawled content / ## Harvested content), else before ## Source, else at the end."""
    block = f"### {heading}\n{content.strip()}\n"
    pat = re.compile(rf"(?ms)^### {re.escape(heading)}(?:[ \t]+#+)?[ \t]*$.*?(?=^#{{1,3}} |\Z)")
    if pat.search(body):
        return pat.sub(lambda m: block + "\n", body, count=1)
    m = re.search(r"(?m)^## (?:Crawled|Harvested) content\b", body)
    if m:
        nxt = re.search(r"(?m)^## ", body[m.end():])
        at = m.end() + nxt.start() if nxt else len(body)
        return body[:at].rstrip("\n") + "\n\n" + block + ("\n" + body[at:] if nxt else "")
    s = re.search(r"(?m)^## Source\b", body)
    if s:
        return body[:s.start()] + f"## Crawled content\n{block}\n" + body[s.start():]
    return body.rstrip("\n") + f"\n\n## Crawled content\n{block}"


LEGACY_PENDING = ("needs_thread", "x_media_pending", "ig_media_pending", "evidence_pending")


def take_stages(lines):
    """pending_stages as a list, read from the inline `[a, b]` form or a block `- a` list;
    a block list's item lines are removed from `lines` so the key can be rewritten inline."""
    for i, ln in enumerate(lines):
        if not ln.startswith("pending_stages:"):
            continue
        raw = ln.split(":", 1)[1].strip().strip("[] ")
        items = [s.strip().strip("\"'") for s in raw.split(",") if s.strip()]
        j = i + 1
        end = i + 1
        while j < len(lines) and (not lines[j].strip() or lines[j].startswith((" ", "\t")) or lines[j].startswith("- ")):
            item = lines[j].strip()
            if item.startswith("- "):
                items.append(item[2:].strip().strip("\"'"))
            j += 1
            if item:
                end = j
        del lines[i + 1:end]
        return items
    return []


def mark_stage_done(text, stage, now=None):
    """Frontmatter-only edit using the enrichment-state field names (enrichment_state,
    pending_stages, last_error, state_updated_at, enriched_at). Direct write until the
    Slice 2A helper lands; switching to it is a follow-up."""
    now = now or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    m = re.match(r"(?s)\A---\n(.*?)\n---\n", text)
    if not m:
        return text
    lines = m.group(1).split("\n")

    def get(k):
        for ln in lines:
            if ln.startswith(k + ":"):
                return ln.split(":", 1)[1].strip()
        return None

    def put(k, v):
        for i, ln in enumerate(lines):
            if ln.startswith(k + ":"):
                lines[i] = f"{k}: {v}"
                return
        lines.append(f"{k}: {v}")

    stages = [s for s in take_stages(lines) if s != stage]
    legacy = any((get(k) or "").lower() == "true" for k in LEGACY_PENDING)
    put("pending_stages", "[" + ", ".join(stages) + "]")
    put("state_updated_at", now)
    if not stages and not legacy:
        put("enrichment_state", "enriched")
        put("enriched_at", now)
        put("last_error", '""')
    elif (get("enrichment_state") or "stub") == "stub":
        put("enrichment_state", "text_ready")
    if stage == "visual_digest":
        if get("attempt_count") is not None:
            put("attempt_count", "0")
        lines = [ln for ln in lines if not ln.startswith("next_retry_at:")]
    return "---\n" + "\n".join(lines) + "\n---\n" + text[m.end():]


def _utc(ts=None):
    return (ts or datetime.datetime.now(datetime.timezone.utc)).strftime("%Y-%m-%dT%H:%M:%SZ")


def defer_stage(text, stage, error, now=None):
    """Leave `stage` pending after a failed attempt: frontmatter only (attempt_count,
    next_retry_at with doubling backoff, last_error, state_updated_at); the body is untouched."""
    now = now or datetime.datetime.now(datetime.timezone.utc)
    m = re.match(r"(?s)\A---\n(.*?)\n---\n", text)
    if not m:
        return text
    lines = m.group(1).split("\n")

    def get(k):
        for ln in lines:
            if ln.startswith(k + ":"):
                return ln.split(":", 1)[1].strip()
        return None

    def put(k, v):
        for i, ln in enumerate(lines):
            if ln.startswith(k + ":"):
                lines[i] = f"{k}: {v}"
                return
        lines.append(f"{k}: {v}")

    try:
        attempts = int(get("attempt_count") or 0) + 1
    except ValueError:
        attempts = 1
    stages = take_stages(lines)
    if stage not in stages:
        stages.append(stage)
    wait = min(RETRY_MAX_S, RETRY_BASE_S * 2 ** (attempts - 1))
    put("pending_stages", "[" + ", ".join(stages) + "]")
    if (get("enrichment_state") or "") == "enriched":
        put("enrichment_state", "text_ready")
    put("attempt_count", str(attempts))
    put("next_retry_at", _utc(now + datetime.timedelta(seconds=wait)))
    put("last_error", json.dumps(" ".join(str(error).split())[:200]))
    put("state_updated_at", _utc(now))
    return "---\n" + "\n".join(lines) + "\n---\n" + text[m.end():]


def retry_due(text, now=None):
    """False while the note's next_retry_at is still in the future."""
    m = re.search(r"(?m)^next_retry_at:\s*(\S+)\s*$", text.split("\n---\n", 1)[0])
    if not m:
        return True
    try:
        due = datetime.datetime.strptime(m.group(1).strip("\"'"), "%Y-%m-%dT%H:%M:%SZ").replace(
            tzinfo=datetime.timezone.utc)
    except ValueError:
        return True
    return due <= (now or datetime.datetime.now(datetime.timezone.utc))


def write_transcript_artifact(evidence_dir, slug, text, source, method, coverage="full", language=None):
    """_evidence/<slug>.transcript.md, with source/coverage/method stamps. Returns its Path."""
    d = Path(evidence_dir)
    d.mkdir(parents=True, exist_ok=True)
    dst = d / f"{slug}.transcript.md"
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    head = ["---", "type: transcript", "processed: true", f"slug: {slug}", f"source: {json.dumps(str(source))}",
            f"coverage: {json.dumps(coverage)}", f"method: {json.dumps(method)}"]
    if language:
        head.append(f"language: {language}")
    head += [f"created: {stamp}", "---", "", f"# Transcript: {slug}", "", text.strip(), ""]
    tmp = dst.with_suffix(".md.tmp")
    tmp.write_text("\n".join(head), encoding="utf-8")
    os.replace(tmp, dst)
    return dst


def run(note, slug, media, carousel=False, providers=None, work_dir=None, callers=None, allow_fallback=False,
        sampled=False, videos=()):
    """Sample frames, one vision call, write the digest into `note`, mark the stage done.
    -> report dict (frames, provider, model, seconds).

    Batch default (allow_fallback False): local models only, whatever `providers` asks for. When they
    fail, stay empty or answer off-format the clip is deferred (stage stays pending, attempt_count and
    next_retry_at move, body untouched) and the report carries "deferred": True; a note whose
    next_retry_at is still ahead is skipped. allow_fallback True adds the Claude and Codex providers
    and raises on failure. `sampled` means `media` is already the chosen frames; `videos` are extra
    clips sampled alongside a carousel's slides."""
    wanted = tuple(providers) if providers else LOCAL_PROVIDERS + FALLBACK_PROVIDERS
    providers = wanted if allow_fallback else tuple(p for p in wanted if p not in FALLBACK_PROVIDERS) or LOCAL_PROVIDERS
    note = Path(note)
    if not allow_fallback and not retry_due(note.read_text(encoding="utf-8")):
        return {"slug": slug, "skipped": "retry_not_due"}
    work = Path(work_dir) if work_dir else Path(tempfile.mkdtemp(prefix=f"vdigest-{slug}-"))
    try:
        return _digest(note, slug, [Path(m) for m in media], carousel, providers, work, callers,
                       allow_fallback, sampled, videos)
    finally:
        if not work_dir:
            shutil.rmtree(work, ignore_errors=True)


def _digest(note, slug, media, carousel, providers, work, callers, allow_fallback, sampled, videos):
    fs = _load("frame-sampler")
    if sampled:
        frames, method = media, "pre-sampled"
    elif carousel:
        frames, method = fs.sample_slides(media), "slides"
        for n, v in enumerate(videos):
            frames += fs.sample_video(Path(v), work / f"frames-{n}", cap=2)["frames"]
        frames = fs.spread(frames, fs.CAP_CAROUSEL)
    else:
        info = fs.sample_video(media[0], work / "frames")
        frames, method = info["frames"], info["method"]
    if not frames:
        raise RuntimeError("no_frames")
    sheets = fs.contact_sheets(frames, work)
    details = fs.detail_frames(frames, DETAIL_MAX, carousel=carousel)
    images = [str(p) for p in sheets + details]
    try:
        raw, prov, model, secs = vision_call(images, providers, callers=callers)
        block = render_digest(raw, prov, model)
    except RuntimeError as e:
        if allow_fallback:
            raise
        note.write_text(defer_stage(note.read_text(encoding="utf-8"), "visual_digest", str(e)), encoding="utf-8")
        return {"slug": slug, "deferred": True, "error": str(e)}
    text = note.read_text(encoding="utf-8")
    fm = re.match(r"(?s)\A(---\n.*?\n---\n)(.*)\Z", text)
    head, body = (fm.group(1), fm.group(2)) if fm else ("", text)
    body = upsert_h3(body, "Visual Digest", block)
    note.write_text(mark_stage_done(head + body, "visual_digest"), encoding="utf-8")
    return {"slug": slug, "frames": len(frames), "sampler": method, "images_sent": min(len(images), OLLAMA_MAX_IMAGES) if prov == "local-ollama" else len(images),
            "provider": prov, "model": model, "seconds": secs}


def inject_transcript(note, text):
    """### Transcript block in the note body, then the transcript stage done."""
    note = Path(note)
    raw = note.read_text(encoding="utf-8")
    fm = re.match(r"(?s)\A(---\n.*?\n---\n)(.*)\Z", raw)
    head, body = (fm.group(1), fm.group(2)) if fm else ("", raw)
    note.write_text(mark_stage_done(head + upsert_h3(body, "Transcript", text), "transcript"), encoding="utf-8")


def emit_transcripts(vault, stem, transcripts, source, method, expected=None):
    """Artifact for a fetcher's [{"index", "text"}] transcripts; the file is named after the clip note.
    `expected` is the clip's video count: fewer transcripts than that stamps coverage partial."""
    parts = ([f"**Item {t['index']}:**\n{t['text']}" for t in transcripts]
             if len(transcripts) > 1 else [transcripts[0]["text"]])
    return write_transcript_artifact(Path(vault) / "Clippings" / "_evidence", stem,
                                     "\n\n".join(parts), source, method,
                                     coverage="partial" if expected and len(transcripts) < expected else "full")


def finish_clip(note, slug, vault, videos, has_transcript, allow_fallback=False):
    """After a fetcher has written a clip: mark the transcript stage done, then digest its
    slides (or first video). -> run() report, or None when there is nothing to digest."""
    note = Path(note)
    if has_transcript:
        note.write_text(mark_stage_done(note.read_text(encoding="utf-8"), "transcript"), encoding="utf-8")
    slides = sorted((Path(vault) / "Clippings" / "_media" / slug).glob("slide-*.jpg"))
    if slides:
        return run(note, slug, slides, carousel=True, allow_fallback=allow_fallback, videos=videos[:2])
    if videos:
        return run(note, slug, [videos[0]], allow_fallback=allow_fallback)
    return None


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("media", nargs="+", type=Path)
    ap.add_argument("--note", required=True, type=Path)
    ap.add_argument("--slug", required=True)
    ap.add_argument("--carousel", action="store_true")
    ap.add_argument("--providers", help="comma list; default local-ollama only")
    ap.add_argument("--allow-fallback", action="store_true",
                    help="interactive only: also try Claude (preflighted) and Codex when local fails")
    ap.add_argument("--work-dir", type=Path)
    a = ap.parse_args(argv)
    try:
        rep = run(a.note, a.slug, a.media, a.carousel, a.providers.split(",") if a.providers else None,
                  a.work_dir, allow_fallback=a.allow_fallback)
    except Exception as e:
        print(json.dumps({"slug": a.slug, "error": f"{type(e).__name__}: {e}"}))
        return 1
    print(json.dumps(rep))
    return 3 if rep.get("deferred") else 0


if __name__ == "__main__":
    sys.exit(main())
