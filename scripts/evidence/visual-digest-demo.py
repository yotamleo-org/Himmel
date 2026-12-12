#!/usr/bin/env python3
"""Sandboxed before/after demo: visual digest + artifact-first transcripts.

Three clips in a scratch vault (never the live luna vault, never /tmp):
  smooth   a silent 20 s single-shot demo (mandelbrot zoom), no cut anywhere
  carousel an IG-shaped carousel: four code/diagram slides + one reel with Hebrew speech,
           driven through the real ig-media-fetch.py enrich_batch (download stubbed)
  youtube  telegram-3728 (video 40nk5ZWOueE), through the real yt-watch.py

Before = the old behaviour (scene threshold 0.35 sampler, no digest, helper-only transcript).
After  = this change. RED controls: a denied provider is refused, and the same two GPU jobs
overlap when the lock is removed.

Usage: visual-digest-demo.py [--skip-youtube] [--demo-dir DIR]
Writes DEMO_DIR/report.md and prints it.
"""
import argparse
import contextlib
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path
from types import SimpleNamespace

REPO = Path(__file__).resolve().parents[2]
TOOLS = REPO / "marketplace" / "plugins" / "obsidian-triage" / "tools"
LIVE_VAULT = Path.home() / "Documents" / "luna"
YT_ID = "40nk5ZWOueE"
YT_SLUG = "telegram-3728-youtube-from-youtube-com-watch"
SLIDES = [
    ("def fetch(url, retries=3):\n    for n in range(retries):\n        r = http.get(url)\n"
     "        if r.ok:\n            return r.json()\n    raise Timeout(url)"),
    "$ docker run --gpus all \\\n    -v ./models:/models \\\n    ollama/ollama:0.9",
    "client -> proxy -> cache -> origin\n   KV cache hit = 0.1x cost",
    "SELECT user_id, COUNT(*)\nFROM events\nWHERE ts > now() - '7 days'\nGROUP BY 1;",
]


def load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class Vram:
    """Peak GPU memory (MiB) while a block runs."""

    def __init__(self):
        self.peak = 0
        self._stop = threading.Event()

    def _poll(self):
        while not self._stop.is_set():
            p = subprocess.run(["nvidia-smi", "--query-gpu=memory.used", "--format=csv,noheader,nounits"],
                               capture_output=True, text=True)
            with contextlib.suppress(ValueError):
                self.peak = max(self.peak, int(p.stdout.split()[0]))
            self._stop.wait(0.4)

    def __enter__(self):
        self.base = subprocess.run(["nvidia-smi", "--query-gpu=memory.used", "--format=csv,noheader,nounits"],
                                   capture_output=True, text=True).stdout.split()[0]
        self._t = threading.Thread(target=self._poll, daemon=True)
        self._t.start()
        return self

    def __exit__(self, *a):
        self._stop.set()
        self._t.join()


def sh(*cmd, **kw):
    return subprocess.run([str(c) for c in cmd], capture_output=True, text=True, **kw)


def excerpt(text, n=420):
    text = " ".join(text.split())
    return text if len(text) <= n else text[:n] + " ..."


def section(note_text, heading):
    import re
    m = re.search(rf"(?ms)^### {heading}\b.*?(?=^#{{1,3}} |\Z)", note_text)
    return m.group(0).strip() if m else None


def make_assets(clips):
    clips.mkdir(parents=True, exist_ok=True)
    smooth = clips / "smooth.mp4"
    if not smooth.is_file():
        sh("ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "mandelbrot=s=640x360:r=25", "-t", "20",
           "-pix_fmt", "yuv420p", smooth, check=True)
    from PIL import Image, ImageDraw, ImageFont
    try:
        font = ImageFont.truetype("DejaVuSansMono.ttf", 30)
    except OSError:
        font = ImageFont.load_default(30)
    slides = []
    for i, text in enumerate(SLIDES, start=1):
        p = clips / f"{i:02d}.jpg"
        im = Image.new("RGB", (1080, 1080), (18, 22, 30))
        ImageDraw.Draw(im).multiline_text((60, 60), text, font=font, fill=(235, 235, 235), spacing=10)
        im.save(p, quality=90)
        slides.append(p)
    speech = clips / "speech.wav"
    if not speech.is_file():
        r = sh("yt-dlp", "--no-config", "--no-playlist", "-x", "--audio-format", "wav",
               "--download-sections", "*30-70", "-o", str(clips / "speech.%(ext)s"), "--",
               f"https://www.youtube.com/watch?v={YT_ID}")
        if r.returncode != 0 or not speech.is_file():
            raise SystemExit(f"could not fetch the speech sample: {r.stderr[-300:]}")
    reel = clips / "05.mp4"
    if not reel.is_file():
        sh("ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "mandelbrot=s=540x960:r=25", "-i", speech,
           "-shortest", "-pix_fmt", "yuv420p", "-c:a", "aac", reel, check=True)
    return smooth, slides + [reel]


def new_note(vault, stem, source, stages):
    note = vault / "Clippings" / "_evidence" / f"{stem}.md"
    note.parent.mkdir(parents=True, exist_ok=True)
    note.write_text(f"---\ntitle: {stem}\nsource: {source}\ntype: demo\nenrichment_state: text_ready\n"
                    f"pending_stages: [{', '.join(stages)}]\n---\n\n# {stem}\n\n{source}\n\n## Source\n{source}\n",
                    encoding="utf-8")
    return note


def run_smooth(vd, fs, demo, smooth, report):
    old = demo / "smooth-before"
    shutil.rmtree(old, ignore_errors=True)
    old.mkdir(parents=True)
    sh("ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", smooth, "-vf", "select='gt(scene,0.35)'",
       "-fps_mode", "vfr", "-q:v", "3", old / "frame_%04d.jpg")
    before = len(list(old.glob("*.jpg")))
    note = new_note(demo / "vault", "demo-smooth", "https://example.invalid/smooth", ["visual_digest"])
    with Vram() as vram:
        rep = vd.run(note, "demo-smooth", [smooth], work_dir=demo / "smooth-after")
    text = note.read_text(encoding="utf-8")
    report["smooth"] = {"before_frames": before, "after": rep, "vram_base_mib": vram.base, "vram_peak_mib": vram.peak,
                        "digest": section(text, "Visual Digest"),
                        "state": [ln for ln in text.splitlines() if ln.startswith(("enrichment_state", "pending_stages"))]}


def run_carousel(vd, demo, files, report):
    ig = load(TOOLS / "ig-media-fetch.py", "ig_media_fetch")
    ig.fetch_media = lambda meta, scrapling: (files, None, "demo caption", "local")
    ig.preflight = lambda s: None
    ig.scrapling_python = lambda: "stub"
    ig.scrapling_permitted = lambda v, u: True
    ig.RATE_LIMIT_S = 0
    out = {}
    for label, flag in (("before", False), ("after", True)):
        vault = demo / f"vault-ig-{label}"
        shutil.rmtree(vault, ignore_errors=True)
        note = new_note(vault, "demo-ig-carousel", "https://www.instagram.com/p/DEMOcarousel1/",
                        ["transcript", "visual_digest"])
        args = SimpleNamespace(vault=vault, budget=0, whisper_model=ig.DEFAULT_WHISPER_MODEL, visual_digest=flag)
        t0 = time.monotonic()
        with Vram() as vram:
            ig.enrich_batch(args, [(note, {"kind": "carousel", "shortcode": "DEMOcarousel1"})], 1, 0)
        text = note.read_text(encoding="utf-8")
        art = vault / "Clippings" / "_evidence" / "demo-ig-carousel.transcript.md"
        out[label] = {"seconds": round(time.monotonic() - t0, 1), "vram_peak_mib": vram.peak,
                      "has_visual_digest": "### Visual Digest" in text, "has_transcript": "### Transcript" in text,
                      "pending_marker": "<!-- slides-pending-digest -->" in text,
                      "artifact": art.is_file(), "artifact_stamps": art.read_text().split("---")[1].strip() if art.is_file() else None,
                      "digest": section(text, "Visual Digest"), "transcript": section(text, "Transcript"),
                      "state": [ln for ln in text.splitlines() if ln.startswith(("enrichment_state", "pending_stages"))]}
    report["carousel"] = out


def run_youtube(vd, demo, report, helper_py):
    vault = demo / "vault-yt"
    shutil.rmtree(vault, ignore_errors=True)
    live = LIVE_VAULT / "Clippings" / "_evidence" / f"{YT_SLUG}.md"
    note = vault / "Clippings" / "_evidence" / f"{YT_SLUG}.md"
    note.parent.mkdir(parents=True)
    shutil.copy(live, note)
    t0 = time.monotonic()
    helper = sh(helper_py, TOOLS / "yt-scrapling-meta.py", "--video-id", YT_ID)
    meta = json.loads(helper.stdout.strip().splitlines()[-1])
    before = {"transcript_segments": len(meta.get("transcript") or []), "transcript_error": meta.get("transcript_error"),
              "seconds": round(time.monotonic() - t0, 1)}
    t0 = time.monotonic()
    with Vram() as vram:
        r = sh(sys.executable, "-I", TOOLS / "yt-watch.py", "--video-id", YT_ID, "--visual", "--out-dir", demo / "yt",
               "--slug", YT_SLUG, "--evidence-dir", vault / "Clippings" / "_evidence", "--note", note, "--no-whisper")
    out = json.loads(r.stdout) if r.stdout.strip() else {"error": r.stderr[-400:]}
    text = note.read_text(encoding="utf-8")
    art = vault / "Clippings" / "_evidence" / f"{YT_SLUG}.transcript.md"
    report["youtube"] = {"before": before, "seconds": round(time.monotonic() - t0, 1), "vram_peak_mib": vram.peak,
                         "frames": len(out.get("frames") or []), "frames_error": out.get("frames_error"),
                         "transcript_method": out.get("transcript_method"), "artifact": art.is_file(),
                         "artifact_stamps": art.read_text().split("---")[1].strip() if art.is_file() else None,
                         "visual_digest": out.get("visual_digest"), "visual_digest_error": out.get("visual_digest_error"),
                         "has_transcript": "### Transcript" in text, "has_visual_digest": "### Visual Digest" in text,
                         "digest": section(text, "Visual Digest"),
                         "transcript": (section(text, "Transcript") or "")[:600]}


def overlap_probe(vd, demo, locked):
    """Two jobs of 0.6 s each against the same lock path; True when they ran at the same time."""
    log = demo / ("locked.log" if locked else "unlocked.log")
    log.unlink(missing_ok=True)
    lock = demo / "run" / "luna" / "gpu.lock"
    code = (
        "import importlib.util,sys,time,contextlib\n"
        f"s=importlib.util.spec_from_file_location('vd',{str(TOOLS / 'lib' / 'visual-digest.py')!r})\n"
        "m=importlib.util.module_from_spec(s);s.loader.exec_module(m)\n"
        f"cm=m.gpu_lock({str(lock)!r}) if {locked!r} else contextlib.nullcontext()\n"
        "with cm:\n"
        f"    open({str(log)!r},'a').write('in %f\\n'%time.monotonic());time.sleep(0.6)\n"
        f"    open({str(log)!r},'a').write('out %f\\n'%time.monotonic())\n")
    procs = [subprocess.Popen([sys.executable, "-I", "-c", code]) for _ in range(2)]
    for p in procs:
        p.wait()
    kinds = [ln.split()[0] for ln in log.read_text().splitlines()]
    return kinds != ["in", "out", "in", "out"]


def red_controls(vd, demo, smooth, report):
    note = new_note(demo / "vault", "demo-red", "https://example.invalid/red", ["visual_digest"])
    before = note.read_text()
    r = sh(sys.executable, "-I", TOOLS / "lib" / "visual-digest.py", "--note", note, "--slug", "demo-red",
           "--providers", "google-gemini,openrouter,google-gemini-api", smooth)
    report["red"] = {"denied_providers_exit": r.returncode, "denied_providers_output": excerpt(r.stdout, 300),
                     "note_unchanged": note.read_text() == before,
                     "overlap_without_lock": overlap_probe(vd, demo, locked=False),
                     "overlap_with_lock": overlap_probe(vd, demo, locked=True)}


def render(report):
    L = ["# Visual digest demo", ""]
    s = report["smooth"]
    L += ["## 1. Silent smooth-motion demo (20 s, no cuts)", "",
          f"- Before: scene threshold 0.35 gave **{s['before_frames']}** frame(s); no digest.",
          f"- After: {s['after']['sampler']} sampler gave **{s['after']['frames']}** frames, {s['after']['images_sent']} images sent; "
          f"`{s['after']['provider']}:{s['after']['model']}` took **{s['after']['seconds']} s**, "
          f"peak VRAM {s['vram_peak_mib']} MiB (base {s['vram_base_mib']}).",
          f"- Note state: {s['state']}", "", "```", excerpt(s["digest"] or "MISSING", 900), "```", ""]
    c = report["carousel"]
    L += ["## 2. IG carousel (4 slides + 1 reel with speech), through ig-media-fetch.py enrich_batch", ""]
    for k in ("before", "after"):
        v = c[k]
        L.append(f"- {k}: {v['seconds']} s; Visual Digest={v['has_visual_digest']}, Transcript={v['has_transcript']}, "
                 f"slides-pending-digest marker={v['pending_marker']}, transcript artifact={v['artifact']}, "
                 f"peak VRAM {v['vram_peak_mib']} MiB; state {v['state']}")
    L += ["", "Transcript artifact stamps:", "", "```", c["after"]["artifact_stamps"] or "MISSING", "```", "",
          "Transcript excerpt:", "", "```", excerpt(c["after"]["transcript"] or "MISSING", 300), "```", "",
          "Digest:", "", "```", excerpt(c["after"]["digest"] or "MISSING", 900), "```", ""]
    if "youtube" in report:
        y = report["youtube"]
        L += ["## 3. YouTube talk (telegram-3728, Hebrew, 33 min), through yt-watch.py", "",
              f"- Before: helper transcript segments={y['before']['transcript_segments']}, error=`{y['before']['transcript_error']}`.",
              f"- After: transcript via `{y['transcript_method']}`, artifact={y['artifact']}, frames={y['frames']}, "
              f"Visual Digest={y['has_visual_digest']}, Transcript block={y['has_transcript']}; "
              f"{y['seconds']} s total incl. 720p download, peak VRAM {y['vram_peak_mib']} MiB.",
              f"- Vision call: `{(y['visual_digest'] or {}).get('provider')}:{(y['visual_digest'] or {}).get('model')}` "
              f"{(y['visual_digest'] or {}).get('seconds')} s; error={y['visual_digest_error']}", "",
              "Artifact stamps:", "", "```", y["artifact_stamps"] or "MISSING", "```", "",
              "Transcript excerpt:", "", "```", excerpt(y["transcript"], 300), "```", "",
              "Digest:", "", "```", excerpt(y["digest"] or "MISSING", 900), "```", ""]
    r = report["red"]
    L += ["## RED controls", "",
          f"- Denied providers (google-gemini, openrouter, google-gemini-api): exit {r['denied_providers_exit']} "
          f"(must be non-zero), note unchanged={r['note_unchanged']}; output `{r['denied_providers_output']}`",
          f"- Two GPU jobs without the lock overlap: **{r['overlap_without_lock']}** (must be True)",
          f"- Two GPU jobs with the lock overlap: **{r['overlap_with_lock']}** (must be False)", ""]
    return "\n".join(L)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--skip-youtube", action="store_true")
    ap.add_argument("--demo-dir", type=Path, default=Path.home() / "himmel_tmp" / "visual-digest-demo")
    a = ap.parse_args()
    demo = a.demo_dir.resolve()
    if str(demo).startswith("/tmp") or LIVE_VAULT in (demo, *demo.parents):
        raise SystemExit("refusing: the demo dir must be scratch outside /tmp and the live vault")
    demo.mkdir(parents=True, exist_ok=True)
    vd = load(TOOLS / "lib" / "visual-digest.py", "visual_digest")
    fs = load(TOOLS / "lib" / "frame-sampler.py", "frame_sampler")
    smooth, carousel_files = make_assets(demo / "clips")
    report = {}
    run_smooth(vd, fs, demo, smooth, report)
    run_carousel(vd, demo, carousel_files, report)
    if not a.skip_youtube:
        run_youtube(vd, demo, report, Path.home() / ".himmel" / "scrapling-venv" / "bin" / "python")
    red_controls(vd, demo, smooth, report)
    (demo / "report.json").write_text(json.dumps(report, indent=1, default=str))
    md = render(report)
    (demo / "report.md").write_text(md)
    print(md)
    red = report["red"]
    ok = (red["denied_providers_exit"] != 0 and red["note_unchanged"] and red["overlap_without_lock"]
          and not red["overlap_with_lock"] and report["smooth"]["before_frames"] < 3)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
