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
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
CORPUS = "luna-clippings"
PURPOSE = "vision"
DEFAULT_PROVIDERS = ("local-ollama", "anthropic", "openai-codex")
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
    base = os.environ.get("XDG_RUNTIME_DIR") or str(Path.home() / ".cache")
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


def _b64(p):
    return base64.b64encode(Path(p).read_bytes()).decode()


def ollama_model():
    forced = os.environ.get("VISUAL_DIGEST_OLLAMA_MODEL")
    if forced:
        return forced
    for name in OLLAMA_MODELS:
        req = urllib.request.Request(f"{OLLAMA_URL}/api/show", json.dumps({"model": name}).encode(),
                                     {"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=20) as r:
                if "vision" in (json.load(r).get("capabilities") or []):
                    return name
        except (OSError, ValueError):
            continue
    raise RuntimeError("no_ollama_vision_model")


def call_ollama(images, prompt):
    model = ollama_model()
    body = {"model": model, "stream": False, "think": False, "keep_alive": 0,
            "options": {"temperature": 0.2, "num_ctx": 8192},
            "messages": [{"role": "user", "content": prompt, "images": [_b64(i) for i in images[:OLLAMA_MAX_IMAGES]]}]}
    req = urllib.request.Request(f"{OLLAMA_URL}/api/chat", json.dumps(body).encode(),
                                 {"Content-Type": "application/json"})
    with gpu_lock():
        for attempt in range(OLLAMA_EMPTY_RETRIES):
            with urllib.request.urlopen(req, timeout=OLLAMA_TIMEOUT) as r:
                content = json.load(r)["message"]["content"]
            if content.strip():
                return content, model
            time.sleep(OLLAMA_RETRY_WAIT_S)
    raise RuntimeError("empty_response")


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
    v = subprocess.run(["bash", str(pre)], capture_output=True, text=True, timeout=120).stdout.split()
    if "PROCEED" not in v:
        raise RuntimeError(f"claude_preflight:{v[-1] if v else 'none'}")
    model = os.environ.get("VISUAL_DIGEST_CLAUDE_MODEL", "sonnet")
    listing = "\n".join(f"- {i}" for i in images)
    cmd = ["claude", "-p", "--output-format", "json", "--permission-mode", "dontAsk",
           "--allowedTools", "Read", "--model", model,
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
    out = []
    for i, lab in enumerate(LABELS):
        if marks[i] is None:
            out.append(f"**{lab}:** none")
            continue
        end = min([m[0] for m in marks[i + 1:] if m and m[0] > marks[i][1]] or [len(text)])
        part = text[marks[i][1]:end].strip() or "none"
        out.append(f"**{lab}:**" + ("\n" if part.startswith("```") else " ") + part)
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
    pat = re.compile(rf"(?ms)^### {re.escape(heading)}\b.*?(?=^#{{1,3}} |\Z)")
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

    raw = (get("pending_stages") or "").strip("[] ")
    stages = [s.strip().strip("\"'") for s in raw.split(",") if s.strip()]
    stages = [s for s in stages if s != stage]
    legacy = any((get(k) or "").lower() == "true" for k in LEGACY_PENDING)
    put("pending_stages", "[" + ", ".join(stages) + "]")
    put("state_updated_at", now)
    if not stages and not legacy:
        put("enrichment_state", "enriched")
        put("enriched_at", now)
        put("last_error", '""')
    elif (get("enrichment_state") or "stub") == "stub":
        put("enrichment_state", "text_ready")
    return "---\n" + "\n".join(lines) + "\n---\n" + text[m.end():]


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


def run(note, slug, media, carousel=False, providers=DEFAULT_PROVIDERS, work_dir=None, callers=None):
    """Sample frames, one vision call, write the digest into `note`, mark the stage done.
    -> report dict (frames, provider, model, seconds)."""
    fs = _load("frame-sampler")
    work = Path(work_dir) if work_dir else Path(tempfile.mkdtemp(prefix=f"vdigest-{slug}-"))
    media = [Path(m) for m in media]
    if carousel:
        frames = fs.sample_slides(media)
        method = "slides"
    else:
        info = fs.sample_video(media[0], work / "frames")
        frames, method = info["frames"], info["method"]
    if not frames:
        raise RuntimeError("no_frames")
    sheets = fs.contact_sheets(frames, work)
    details = fs.detail_frames(frames, DETAIL_MAX, carousel=carousel)
    images = [str(p) for p in sheets[:1] + details + sheets[1:]]
    raw, prov, model, secs = vision_call(images, providers, callers=callers)
    note = Path(note)
    text = note.read_text(encoding="utf-8")
    fm = re.match(r"(?s)\A(---\n.*?\n---\n)(.*)\Z", text)
    head, body = (fm.group(1), fm.group(2)) if fm else ("", text)
    body = upsert_h3(body, "Visual Digest", render_digest(raw, prov, model))
    note.write_text(mark_stage_done(head + body, "visual_digest"), encoding="utf-8")
    return {"slug": slug, "frames": len(frames), "sampler": method, "images_sent": len(images),
            "provider": prov, "model": model, "seconds": secs}


def inject_transcript(note, text):
    """### Transcript block in the note body, then the transcript stage done."""
    note = Path(note)
    raw = note.read_text(encoding="utf-8")
    fm = re.match(r"(?s)\A(---\n.*?\n---\n)(.*)\Z", raw)
    head, body = (fm.group(1), fm.group(2)) if fm else ("", raw)
    note.write_text(mark_stage_done(head + upsert_h3(body, "Transcript", text), "transcript"), encoding="utf-8")


def emit_transcripts(vault, stem, transcripts, source, method):
    """Artifact for a fetcher's [{"index", "text"}] transcripts; the file is named after the clip note."""
    parts = ([f"**Item {t['index']}:**\n{t['text']}" for t in transcripts]
             if len(transcripts) > 1 else [transcripts[0]["text"]])
    return write_transcript_artifact(Path(vault) / "Clippings" / "_evidence", stem,
                                     "\n\n".join(parts), source, method)


def finish_clip(note, slug, vault, videos, has_transcript):
    """After a fetcher has written a clip: mark the transcript stage done, then digest its
    slides (or first video). -> run() report, or None when there is nothing to digest."""
    note = Path(note)
    if has_transcript:
        note.write_text(mark_stage_done(note.read_text(encoding="utf-8"), "transcript"), encoding="utf-8")
    slides = sorted((Path(vault) / "Clippings" / "_media" / slug).glob("slide-*.jpg"))
    if slides:
        return run(note, slug, slides, carousel=True)
    if videos:
        return run(note, slug, [videos[0]])
    return None


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("media", nargs="+", type=Path)
    ap.add_argument("--note", required=True, type=Path)
    ap.add_argument("--slug", required=True)
    ap.add_argument("--carousel", action="store_true")
    ap.add_argument("--providers", default=",".join(DEFAULT_PROVIDERS))
    ap.add_argument("--work-dir", type=Path)
    a = ap.parse_args(argv)
    try:
        rep = run(a.note, a.slug, a.media, a.carousel, tuple(a.providers.split(",")), a.work_dir)
    except Exception as e:
        print(json.dumps({"slug": a.slug, "error": f"{type(e).__name__}: {e}"}))
        return 1
    print(json.dumps(rep))
    return 0


if __name__ == "__main__":
    sys.exit(main())
