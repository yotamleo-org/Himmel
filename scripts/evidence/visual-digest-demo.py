#!/usr/bin/env python3
# standalone-cli: operator — re-run the before/after evidence demo by hand
"""Sandboxed before/after demo: visual digest + artifact-first transcripts.

Three clips in a scratch vault (never the live luna vault, never a RAM-backed temp dir):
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
        args = SimpleNamespace(vault=vault, budget=0, whisper_model=ig.DEFAULT_WHISPER_MODEL, visual_digest=flag,
                         digest_allow_fallback=False)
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


def shim_dir(demo):
    """claude and codex stand-ins that record being run; PATH-first so any call is caught."""
    d = demo / "shims"
    d.mkdir(exist_ok=True)
    marker = demo / "fallback-called.txt"
    marker.unlink(missing_ok=True)
    for name in ("claude", "codex"):
        p = d / name
        p.write_text(f"#!/bin/sh\necho {name} >> {marker}\nexit 1\n")
        p.chmod(0o755)
    return d, marker


def red_controls(vd, demo, smooth, report):
    note = new_note(demo / "vault", "demo-red", "https://example.invalid/red", ["visual_digest"])
    r = sh(sys.executable, "-I", TOOLS / "lib" / "visual-digest.py", "--note", note, "--slug", "demo-red",
           "--providers", "google-gemini,openrouter,google-gemini-api", smooth)
    denied = {"exit": r.returncode, "output": excerpt(r.stdout, 300),
              "digest_written": "### Visual Digest" in note.read_text()}
    shims, marker = shim_dir(demo)
    batch_note = new_note(demo / "vault", "demo-batch-defer", "https://example.invalid/batch", ["visual_digest"])
    body_before = batch_note.read_text().split("\n---\n", 1)[1]
    r2 = sh(sys.executable, "-I", TOOLS / "lib" / "visual-digest.py", "--note", batch_note, "--slug", "demo-batch-defer",
            smooth, env={**os.environ, "OLLAMA_HOST_URL": "http://127.0.0.1:9", "PATH": f"{shims}:{os.environ['PATH']}"})
    text = batch_note.read_text()
    batch = {"exit": r2.returncode, "output": excerpt(r2.stdout, 300), "fallback_calls": marker.read_text().split()
             if marker.exists() else [], "digest_written": "### Visual Digest" in text,
             "body_unchanged": text.split("\n---\n", 1)[1] == body_before,
             "state": [ln for ln in text.splitlines() if ln.startswith(("pending_stages", "attempt_count", "next_retry_at",
                                                                         "enrichment_state"))]}
    report["red"] = {"denied": denied, "batch_defer": batch,
                     "overlap_without_lock": overlap_probe(vd, demo, locked=False),
                     "overlap_with_lock": overlap_probe(vd, demo, locked=True)}


def tree_hash(root, skip=()):
    import hashlib
    h = hashlib.sha256()
    for p in sorted(Path(root).rglob("*")):
        if p.is_file() and p.name not in skip:
            h.update(str(p.relative_to(root)).encode())
            h.update(p.read_bytes())
    return h.hexdigest()


def scanner_check(demo, source_artifact, report):
    """Every _evidence/ scanner against a vault that holds a .transcript.md artifact and the same
    vault without it: the output must match and the artifact must not change."""
    base = demo / "vault-scan"
    shutil.rmtree(base, ignore_errors=True)
    notes = {"plain.md": "---\ntitle: plain\nsource: https://example.com/a\ntype: article\nprocessed: true\n"
                         "triaged_at: 2026-12-11\nevidence_kind:\n  - concepts\n---\n\n# plain\n\nA body with enough words "
                         "to count as real content for the thin-body check, written plainly.\n",
             "partial.md": "---\ntitle: partial\nsource: https://example.com/thin\ntype: article\nprocessed: true\n"
                           "triaged_at: 2026-12-11\nharvest_status: partial\nharvest_flag: thin-body\n---\n\n# partial\n"}
    vaults = {}
    for label in ("with", "without"):
        ev = base / label / "Clippings" / "_evidence"
        ev.mkdir(parents=True)
        for name, body in notes.items():
            (ev / name).write_text(body)
        if label == "with":
            (ev / "plain.transcript.md").write_text(source_artifact)
        vaults[label] = base / label
    py, node = sys.executable, shutil.which("node")
    artifact = vaults["with"] / "Clippings" / "_evidence" / "plain.transcript.md"

    def cmds(v):
        return [
            ("harvest-clip-body-batch --dry-run", [py, TOOLS / "harvest-clip-body-batch.py", v, "--dry-run"]),
            ("harvest-clip-body-batch --reflag-silent-partials --dry-run",
             [py, TOOLS / "harvest-clip-body-batch.py", v, "--reflag-silent-partials", "--dry-run"]),
            ("harvest-clip-body-batch --rescan-flags --no-second-opinion",
             [py, TOOLS / "harvest-clip-body-batch.py", v, "--rescan-flags", "--no-second-opinion"]),
            ("clip-funnel", [node, TOOLS / "clip-funnel.mjs", "--vault", v, "--as-of", "2026-12-12"]),
            ("synthesize-stubs (dry-run)", [node, TOOLS / "synthesize-stubs.mjs", v]),
            ("daily-timeline", [node, TOOLS / "daily-timeline.mjs", "--vault", v, "--date", "2026-12-11"]),
            ("apply-clip-actions (dry-run)", [node, TOOLS / "apply-clip-actions.mjs", "--vault", v]),
            ("dedup-sweep --report-only", [node, TOOLS / "dedup-sweep.mjs", "--vault", v, "--report-only"]),
            ("ig-media-fetch --dry-run --include-evidence",
             [py, TOOLS / "ig-media-fetch.py", v, "--dry-run", "--include-evidence"]),
            ("x-media-fetch --dry-run --include-evidence",
             [py, TOOLS / "x-media-fetch.py", v, "--dry-run", "--include-evidence"]),
        ]

    rows = []
    for (name, cmd_with), (_, cmd_without) in zip(cmds(vaults["with"]), cmds(vaults["without"])):
        a = sh(*cmd_with, env={**os.environ, "HOME": str(demo / "home")})
        b = sh(*cmd_without, env={**os.environ, "HOME": str(demo / "home")})
        norm = lambda r, v: (r.stdout + r.stderr).replace(str(v), "<vault>")
        rows.append({"tool": name, "rc_with": a.returncode, "rc_without": b.returncode,
                     "same_output": norm(a, vaults["with"]) == norm(b, vaults["without"]),
                     "mentions_artifact": "transcript" in norm(a, vaults["with"]).lower(),
                     "artifact_untouched": artifact.read_text() == source_artifact,
                     "vault_changed": tree_hash(vaults["with"], skip=(artifact.name,)) != tree_hash(vaults["without"])})
    thin = sh(node, TOOLS / "is-thin-cli.mjs", artifact)
    rows.append({"tool": "is-thin-cli on the artifact", "rc_with": thin.returncode, "rc_without": None,
                 "same_output": None, "mentions_artifact": None, "artifact_untouched": True,
                 "vault_changed": False, "output": excerpt(thin.stdout + thin.stderr, 120)})
    report["scanners"] = rows


def render(report):
    L = ["# Visual digest demo", ""]
    s = report["smooth"]
    L += ["## 1. Silent smooth-motion demo (20 s, no cuts)", "",
          f"- Before: scene threshold 0.35 gave **{s['before_frames']}** frame(s); no digest.",
          f"- After: {s['after']['sampler']} sampler gave **{s['after']['frames']}** frames, {s['after']['images_sent']} images sent; "
          f"`{s['after']['provider']}:{s['after']['model']}` took **{s['after']['seconds']} s**, "
          f"peak VRAM {s['vram_peak_mib']} MiB (base {s['vram_base_mib']}).",
          f"- Note state: {s['state']}", "", "```text", excerpt(s["digest"] or "MISSING", 900), "```", ""]
    c = report["carousel"]
    L += ["## 2. IG carousel (4 slides + 1 reel with speech), through ig-media-fetch.py enrich_batch", ""]
    for k in ("before", "after"):
        v = c[k]
        L.append(f"- {k}: {v['seconds']} s; Visual Digest={v['has_visual_digest']}, Transcript={v['has_transcript']}, "
                 f"slides-pending-digest marker={v['pending_marker']}, transcript artifact={v['artifact']}, "
                 f"peak VRAM {v['vram_peak_mib']} MiB; state {v['state']}")
    L += ["", "Transcript artifact stamps:", "", "```text", c["after"]["artifact_stamps"] or "MISSING", "```", "",
          "Transcript excerpt:", "", "```text", excerpt(c["after"]["transcript"] or "MISSING", 300), "```", "",
          "Digest:", "", "```text", excerpt(c["after"]["digest"] or "MISSING", 900), "```", ""]
    if "youtube" in report:
        y = report["youtube"]
        L += ["## 3. YouTube talk (telegram-3728, Hebrew, 33 min), through yt-watch.py", "",
              f"- Before: helper transcript segments={y['before']['transcript_segments']}, error=`{y['before']['transcript_error']}`.",
              f"- After: transcript via `{y['transcript_method']}`, artifact={y['artifact']}, frames={y['frames']}, "
              f"Visual Digest={y['has_visual_digest']}, Transcript block={y['has_transcript']}; "
              f"{y['seconds']} s total incl. 720p download, peak VRAM {y['vram_peak_mib']} MiB.",
              f"- Vision call: `{(y['visual_digest'] or {}).get('provider')}:{(y['visual_digest'] or {}).get('model')}` "
              f"{(y['visual_digest'] or {}).get('seconds')} s; error={y['visual_digest_error']}", "",
              "Artifact stamps:", "", "```text", y["artifact_stamps"] or "MISSING", "```", "",
              "Transcript excerpt:", "", "```text", excerpt(y["transcript"], 300), "```", "",
              "Digest:", "", "```text", excerpt(y["digest"] or "MISSING", 900), "```", ""]
    r = report["red"]
    d, b = r["denied"], r["batch_defer"]
    L += ["## RED controls", "",
          f"- Denied providers (google-gemini, openrouter, google-gemini-api): exit {d['exit']} "
          f"(must be non-zero), digest written={d['digest_written']} (must be False); output `{d['output']}`",
          f"- Batch run, local Ollama unreachable, `claude` and `codex` shims on PATH: exit {b['exit']} "
          f"(3 = deferred), fallback calls={b['fallback_calls']} (must be empty), digest written={b['digest_written']} "
          f"(must be False), body unchanged={b['body_unchanged']}; state {b['state']}",
          f"- Two GPU jobs without the lock overlap: **{r['overlap_without_lock']}** (must be True)",
          f"- Two GPU jobs with the lock overlap: **{r['overlap_with_lock']}** (must be False)", ""]
    if "scanners" in report:
        L += ["## `_evidence/` scanners vs a `.transcript.md` artifact", "",
              "Each tool runs on a scratch vault with the artifact and on the same vault without it. "
              "`same output` must be True; `state differs` compares what the tool wrote with the artifact left out, and must be False.", "",
              "| tool | rc with / without | same output | state differs |", "| --- | --- | --- | --- |"]
        for s in report["scanners"]:
            L.append(f"| {s['tool']} | {s['rc_with']} / {s['rc_without']} | {s['same_output']} | {s['vault_changed']} |")
        thin = report["scanners"][-1]
        L += ["", f"is-thin-cli output on the artifact: `{thin.get('output', '')}`", ""]
    return "\n".join(L)


def scanners_ok(report):
    rows = report["scanners"][:-1]
    return all(s["same_output"] and s["rc_with"] == s["rc_without"] == 0 and s["artifact_untouched"]
               and not s["vault_changed"] for s in rows)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--skip-youtube", action="store_true")
    ap.add_argument("--only-scanners", action="store_true", help="run just the scanner check")
    ap.add_argument("--demo-dir", type=Path, default=Path.home() / "himmel_tmp" / "visual-digest-demo")
    a = ap.parse_args()
    demo = a.demo_dir.resolve()
    if str(demo).startswith("/" + "tmp") or LIVE_VAULT in (demo, *demo.parents):
        raise SystemExit("refusing: the demo dir must be scratch outside the RAM temp dir and the live vault")
    demo.mkdir(parents=True, exist_ok=True)
    vd = load(TOOLS / "lib" / "visual-digest.py", "visual_digest")
    fs = load(TOOLS / "lib" / "frame-sampler.py", "frame_sampler")
    (demo / "home").mkdir(exist_ok=True)
    report = {}
    if a.only_scanners:
        report = json.loads((demo / "report.json").read_text()) if (demo / "report.json").is_file() else {}
    else:
        smooth, carousel_files = make_assets(demo / "clips")
        run_smooth(vd, fs, demo, smooth, report)
        run_carousel(vd, demo, carousel_files, report)
        if not a.skip_youtube:
            run_youtube(vd, demo, report, Path.home() / ".himmel" / "scrapling-venv" / "bin" / "python")
        red_controls(vd, demo, smooth, report)
    art = vd.write_transcript_artifact(demo / "artifact", "plain", "hello from a transcript",
                                       "https://example.com/a", "faster-whisper:large-v3-turbo")
    scanner_check(demo, art.read_text(), report)
    (demo / "report.json").write_text(json.dumps(report, indent=1, default=str))
    md = render(report) if "smooth" in report else json.dumps(report["scanners"], indent=1)
    (demo / "report.md").write_text(md)
    print(md)
    if "red" not in report:
        return 0 if scanners_ok(report) else 1
    red = report["red"]
    ok = (red["denied"]["exit"] != 0 and not red["denied"]["digest_written"] and red["batch_defer"]["exit"] == 3
          and not red["batch_defer"]["fallback_calls"] and not red["batch_defer"]["digest_written"]
          and red["batch_defer"]["body_unchanged"] and red["overlap_without_lock"]
          and not red["overlap_with_lock"] and report["smooth"]["before_frames"] < 3 and scanners_ok(report))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
