#!/usr/bin/env python3
"""Tests for tools/lib/frame-sampler.py and tools/lib/visual-digest.py.

Hermetic: ffmpeg lavfi sources stand in for clips and the vision providers are
stubs. Needs ffmpeg/ffprobe and Pillow; skips cleanly without them.
Run via tests/test-visual-digest.sh or directly.
"""
import importlib.util
import multiprocessing
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

LIB = Path(__file__).resolve().parent.parent / "tools" / "lib"


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), LIB / f"{name}.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


FS = load("frame-sampler")
VD = load("visual-digest")
HAVE_FFMPEG = bool(shutil.which("ffmpeg") and shutil.which("ffprobe"))
try:
    import PIL  # noqa: F401
    HAVE_PIL = True
except ImportError:
    HAVE_PIL = False

CUT_SOURCES = ("testsrc2", "mandelbrot", "life", "rgbtestsrc", "smptebars", "gradients",
               "cellauto", "sierpinski", "testsrc", "yuvtestsrc", "pal75bars")


def ffmpeg(*args):
    subprocess.run(["ffmpeg", "-v", "error", "-y", *args], check=True)


def make_smooth(path, seconds=20):
    ffmpeg("-f", "lavfi", "-i", "mandelbrot=s=640x360:r=25", "-t", str(seconds), "-pix_fmt", "yuv420p", str(path))


def make_fast_cuts(path):
    cmd, graph = [], ""
    for i, src in enumerate(CUT_SOURCES):
        cmd += ["-f", "lavfi", "-t", "0.7", "-i", f"{src}=s=320x240:r=25"]
        graph += f"[{i}:v]format=yuv420p,setsar=1[v{i}];"
    graph += "".join(f"[v{i}]" for i in range(len(CUT_SOURCES))) + f"concat=n={len(CUT_SOURCES)}:v=1[o]"
    ffmpeg(*cmd, "-filter_complex", graph, "-map", "[o]", str(path))


@unittest.skipUnless(HAVE_FFMPEG, "ffmpeg/ffprobe missing")
class SamplerTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="vd-sampler-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def test_no_cut_video_falls_back_to_four_uniform_frames(self):
        clip = self.tmp / "smooth.mp4"
        make_smooth(clip, 20)
        info = FS.sample_video(clip, self.tmp / "out")
        self.assertEqual(len(info["frames"]), 4)
        self.assertEqual(info["method"], "uniform")
        self.assertEqual(sorted(p.name for p in info["frames"]),
                         ["uniform_20.jpg", "uniform_45.jpg", "uniform_70.jpg", "uniform_90.jpg"])

    def test_fast_cut_reel_is_capped_at_six_after_dedup(self):
        clip = self.tmp / "reel.mp4"
        make_fast_cuts(clip)
        info = FS.sample_video(clip, self.tmp / "out")
        self.assertEqual(info["method"], "scene")
        self.assertGreater(info["scene_survivors"], FS.CAP_VIDEO)
        self.assertEqual(len(info["frames"]), FS.CAP_VIDEO)

    def test_dedup_drops_identical_frames(self):
        clip = self.tmp / "smooth.mp4"
        make_smooth(clip, 2)
        one = self.tmp / "a.jpg"
        ffmpeg("-i", str(clip), "-frames:v", "1", str(one))
        two = self.tmp / "b.jpg"
        shutil.copy(one, two)
        self.assertEqual(FS.dedup([one, two]), [one])

    def test_carousel_cap_is_ten(self):
        slides = []
        for i, src in enumerate(CUT_SOURCES):
            p = self.tmp / f"s{i}.jpg"
            ffmpeg("-f", "lavfi", "-i", f"{src}=s=320x240:r=25", "-frames:v", "1", str(p))
            slides.append(p)
        self.assertLessEqual(len(FS.sample_slides(slides, FS.CAP_CAROUSEL)), FS.CAP_CAROUSEL)
        self.assertEqual(len(FS.spread(list(range(30)), FS.CAP_CAROUSEL)), 10)

    @unittest.skipUnless(HAVE_PIL, "Pillow missing")
    def test_contact_sheets_are_numbered_2x3_and_at_most_two(self):
        frames = []
        for i in range(8):
            p = self.tmp / f"f{i}.jpg"
            ffmpeg("-f", "lavfi", "-i", f"testsrc2=s=320x240:r=25", "-frames:v", "1", str(p))
            frames.append(p)
        sheets = FS.contact_sheets(frames, self.tmp / "sheets")
        self.assertEqual(len(sheets), 2)
        from PIL import Image
        with Image.open(sheets[0]) as im:
            self.assertEqual(im.width, FS.TILE_W * FS.SHEET_COLS)


def hold_lock(args):
    lock, log, tag = args
    os.environ["XDG_RUNTIME_DIR"] = str(Path(lock).parent)
    with VD.gpu_lock(lock):
        with open(log, "a") as f:
            f.write(f"{tag} in {time.monotonic():.4f}\n")
        time.sleep(0.4)
        with open(log, "a") as f:
            f.write(f"{tag} out {time.monotonic():.4f}\n")


class GpuLockTest(unittest.TestCase):
    def test_two_gpu_jobs_never_overlap(self):
        tmp = Path(tempfile.mkdtemp(prefix="vd-lock-"))
        self.addCleanup(shutil.rmtree, tmp, True)
        lock, log = str(tmp / "luna" / "gpu.lock"), str(tmp / "log.txt")
        with multiprocessing.Pool(2) as pool:
            pool.map(hold_lock, [(lock, log, "a"), (lock, log, "b")])
        events = [ln.split() for ln in Path(log).read_text().splitlines()]
        self.assertEqual([e[1] for e in events], ["in", "out", "in", "out"])
        self.assertLessEqual(float(events[1][2]), float(events[2][2]))

    def test_lock_path_follows_xdg_runtime_dir(self):
        old = os.environ.get("XDG_RUNTIME_DIR")
        os.environ["XDG_RUNTIME_DIR"] = "/x/run"
        try:
            self.assertEqual(str(VD.gpu_lock_path()), "/x/run/luna/gpu.lock")
        finally:
            if old is None:
                del os.environ["XDG_RUNTIME_DIR"]
            else:
                os.environ["XDG_RUNTIME_DIR"] = old


class EgressTest(unittest.TestCase):
    def test_allowed_providers(self):
        for prov in ("local-ollama", "anthropic", "openai-codex"):
            self.assertTrue(VD.provider_allowed(prov), prov)

    def test_denied_providers_are_refused(self):
        for prov in ("google-gemini", "gemini", "google-gemini-api", "openrouter", "alibaba", "unknown-vendor"):
            self.assertFalse(VD.provider_allowed(prov), prov)

    def test_denied_provider_is_never_called(self):
        called = []
        callers = {"google-gemini": lambda i, p: called.append("gemini") or ("x", "m")}
        with self.assertRaises(RuntimeError) as ctx:
            VD.vision_call(["img"], providers=("google-gemini",), callers=callers)
        self.assertEqual(called, [])
        self.assertIn("egress_denied", str(ctx.exception))

    def test_fallback_skips_denied_and_uses_next_allowed(self):
        called = []
        callers = {"google-gemini": lambda i, p: called.append("gemini") or ("x", "m"),
                   "local-ollama": lambda i, p: called.append("ollama") or ("ok", "stub-model")}
        text, prov, model, _ = VD.vision_call(["img"], providers=("google-gemini", "local-ollama"), callers=callers)
        self.assertEqual((text, prov, model, called), ("ok", "local-ollama", "stub-model", ["ollama"]))

    def test_provider_failure_falls_through_to_next(self):
        def boom(i, p):
            raise RuntimeError("down")
        callers = {"local-ollama": boom, "anthropic": lambda i, p: ("ok", "claude-x")}
        self.assertEqual(VD.vision_call(["i"], providers=("local-ollama", "anthropic"), callers=callers)[1], "anthropic")

    def test_ollama_retries_an_empty_reply(self):
        import io
        import json as _json
        replies = iter(["", "", "described"])

        def fake_urlopen(req, timeout=0):
            return io.BytesIO(_json.dumps({"message": {"content": next(replies)}}).encode())

        img = Path(tempfile.mkdtemp(prefix="vd-img-")) / "a.jpg"
        self.addCleanup(shutil.rmtree, img.parent, True)
        img.write_bytes(b"x")
        saved = (VD.urllib.request.urlopen, VD.ollama_model, VD.OLLAMA_RETRY_WAIT_S, os.environ.get("XDG_RUNTIME_DIR"))
        VD.urllib.request.urlopen, VD.ollama_model, VD.OLLAMA_RETRY_WAIT_S = fake_urlopen, (lambda: "m"), 0
        os.environ["XDG_RUNTIME_DIR"] = str(img.parent)
        try:
            self.assertEqual(VD.call_ollama([str(img)], "p"), ("described", "m"))
        finally:
            VD.urllib.request.urlopen, VD.ollama_model, VD.OLLAMA_RETRY_WAIT_S = saved[:3]
            if saved[3] is None:
                del os.environ["XDG_RUNTIME_DIR"]
            else:
                os.environ["XDG_RUNTIME_DIR"] = saved[3]

    def test_missing_matrix_allows_only_local(self):
        old = os.environ.get("HIMMEL_EGRESS_MATRIX")
        os.environ["HIMMEL_EGRESS_MATRIX"] = "/nonexistent/m.json"
        try:
            self.assertTrue(VD.provider_allowed("local-ollama"))
            self.assertFalse(VD.provider_allowed("anthropic"))
        finally:
            if old is None:
                del os.environ["HIMMEL_EGRESS_MATRIX"]
            else:
                os.environ["HIMMEL_EGRESS_MATRIX"] = old


class NoteTest(unittest.TestCase):
    def test_digest_has_the_three_parts_in_order(self):
        out = VD.normalize_digest("**Visual Thesis:** a\n**UI/CV Mechanism & Motion:** b\n**Verbatim Code/Diagram Text:** none")
        self.assertEqual([out.index(f"**{lab}:**") for lab in VD.LABELS], sorted(out.index(f"**{lab}:**") for lab in VD.LABELS))
        self.assertIn("**Visual Thesis:** a", out)

    def test_label_on_its_own_line_and_fenced_code_survive(self):
        raw = ("**Visual Thesis:**\nA slide deck.\n\n**UI/CV Mechanism & Motion:**\nstatic.\n\n"
               "**Verbatim Code/Diagram Text:**\n```python\nx = 1\n```\n\n```bash\nls\n```")
        out = VD.normalize_digest(raw)
        self.assertIn("**Visual Thesis:** A slide deck.", out)
        self.assertIn("**Verbatim Code/Diagram Text:**\n```python\nx = 1\n```", out)
        self.assertIn("```bash\nls\n```", out)

    def test_missing_part_reads_none_and_stray_fence_is_closed(self):
        out = VD.normalize_digest("Visual Thesis: only this\n```")
        self.assertIn("**Verbatim Code/Diagram Text:** none", out)
        self.assertEqual(out.count("```") % 2, 0)

    def test_upsert_is_idempotent_and_lands_in_crawled_content(self):
        body = "# t\n\n## Crawled content\n### Transcript\nhi\n\n## Source\nx\n"
        once = VD.upsert_h3(body, "Visual Digest", "d1")
        twice = VD.upsert_h3(once, "Visual Digest", "d2")
        self.assertEqual(twice.count("### Visual Digest"), 1)
        self.assertIn("d2", twice)
        self.assertNotIn("d1", twice)
        self.assertLess(twice.index("### Visual Digest"), twice.index("## Source"))

    def test_mark_stage_done_enriches_when_last_stage(self):
        note = "---\ntitle: t\npending_stages: [transcript, visual_digest]\nenrichment_state: text_ready\n---\nbody\n"
        mid = VD.mark_stage_done(note, "transcript", now="T1")
        self.assertIn("pending_stages: [visual_digest]", mid)
        self.assertIn("enrichment_state: text_ready", mid)
        end = VD.mark_stage_done(mid, "visual_digest", now="T2")
        self.assertIn("pending_stages: []", end)
        self.assertIn("enrichment_state: enriched", end)
        self.assertIn("enriched_at: T2", end)
        self.assertTrue(end.endswith("body\n"))

    def test_legacy_pending_flag_blocks_enriched(self):
        note = "---\nneeds_thread: true\npending_stages: [visual_digest]\n---\nb\n"
        self.assertNotIn("enrichment_state: enriched", VD.mark_stage_done(note, "visual_digest"))

    def test_transcript_artifact_carries_stamps(self):
        tmp = Path(tempfile.mkdtemp(prefix="vd-art-"))
        self.addCleanup(shutil.rmtree, tmp, True)
        art = VD.write_transcript_artifact(tmp / "_evidence", "telegram-1-x", "hello", "https://y/watch?v=1",
                                           "faster-whisper:large-v3-turbo", coverage="full", language="he")
        self.assertEqual(art.name, "telegram-1-x.transcript.md")
        text = art.read_text()
        for needle in ('source: "https://y/watch?v=1"', 'coverage: "full"', 'method: "faster-whisper:large-v3-turbo"',
                       "language: he", "type: transcript", "hello"):
            self.assertIn(needle, text)


@unittest.skipUnless(HAVE_FFMPEG and HAVE_PIL, "ffmpeg or Pillow missing")
class RunTest(unittest.TestCase):
    def test_run_writes_digest_and_marks_stage(self):
        tmp = Path(tempfile.mkdtemp(prefix="vd-run-"))
        self.addCleanup(shutil.rmtree, tmp, True)
        clip = tmp / "smooth.mp4"
        make_smooth(clip, 12)
        note = tmp / "n.md"
        note.write_text("---\ntitle: t\npending_stages: [visual_digest]\n---\n\n# t\n\n## Source\nx\n")
        seen = {}

        def stub(images, prompt):
            seen["images"] = images
            return ("**Visual Thesis:** fractal\n**UI/CV Mechanism & Motion:** zoom\n"
                    "**Verbatim Code/Diagram Text:** none"), "stub-model"

        rep = VD.run(note, "smooth", [clip], work_dir=tmp / "w", providers=("local-ollama",),
                     callers={"local-ollama": stub})
        text = note.read_text()
        self.assertEqual(text.count("### Visual Digest"), 1)
        self.assertIn("**Visual Thesis:** fractal", text)
        self.assertIn("enrichment_state: enriched", text)
        self.assertEqual(rep["frames"], 4)
        self.assertTrue(seen["images"][0].endswith("sheet_1.jpg"))


if __name__ == "__main__":
    sys.exit(0 if unittest.main(exit=False).result.wasSuccessful() else 1)
