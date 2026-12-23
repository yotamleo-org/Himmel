#!/usr/bin/env python3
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
from unittest import mock

LIB = Path(__file__).resolve().parent.parent / "tools" / "lib"
os.environ["LUNA_STATE_DIR"] = tempfile.mkdtemp(prefix="vd-state-")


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

    def test_a_video_with_more_than_60_cuts_yields_frames_from_its_last_section(self):
        plain, red = [], []
        for i, src in enumerate(CUT_SOURCES):
            for parts, extra in ((plain, ""), (red, ",colorchannelmixer=gg=0:bb=0")):
                part = self.tmp / f"{i}-{len(extra)}.mp4"
                ffmpeg("-f", "lavfi", "-t", "0.4", "-i", f"{src}=s=320x240:r=25",
                       "-vf", f"format=gbrp{extra},format=yuv420p,setsar=1", str(part))
                parts.append(part)
        order = [plain[i % len(plain)] for i in range(64)] + red[:6]
        listing = self.tmp / "list.txt"
        listing.write_text("".join(f"file '{p}'\n" for p in order))
        clip = self.tmp / "long.mp4"
        ffmpeg("-f", "concat", "-safe", "0", "-i", str(listing), "-c", "copy", str(clip))
        frames = FS.sample_video(clip, self.tmp / "out")["frames"]
        means = [subprocess.run(["ffmpeg", "-v", "error", "-i", str(f), "-vf", "scale=1:1:flags=area",
                                 "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
                                capture_output=True, check=True).stdout for f in frames]
        self.assertTrue(any(r > 20 and g < 10 and b < 10 for r, g, b in means), [list(m) for m in means])

    def test_a_scene_pull_that_times_out_falls_back_to_frames_across_the_clip(self):
        clip = self.tmp / "smooth.mp4"
        make_smooth(clip, 20)
        real = FS._run

        def slow(cmd, *args, **kw):
            if any("gt(scene" in str(c) for c in cmd):
                raise subprocess.TimeoutExpired(cmd, 1)
            return real(cmd, *args, **kw)

        with mock.patch.object(FS, "_run", slow):
            info = FS.sample_video(clip, self.tmp / "out")
        self.assertEqual((info["method"], len(info["frames"])), ("uniform", 4))
        self.assertEqual(max(p.name for p in info["frames"]), "uniform_90.jpg")

    def test_a_scene_pull_writes_a_bounded_number_of_frames(self):
        clip = self.tmp / "reel.mp4"
        make_fast_cuts(clip)
        for duration in (7.7, None):
            FS.scene_frames(clip, self.tmp / "out", limit=1, duration=duration)
            written = list((self.tmp / "out").glob("scene_*.jpg"))
            self.assertTrue(0 < len(written) <= 5, (duration, len(written)))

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

    def test_lock_path_does_not_depend_on_login_state(self):
        with mock.patch.dict(os.environ, {"HOME": "/x/home", "XDG_RUNTIME_DIR": "/x/run"}):
            with_login = VD.gpu_lock_path()
            del os.environ["XDG_RUNTIME_DIR"]
            without_login = VD.gpu_lock_path()
        self.assertEqual(str(with_login), "/x/home/.cache/luna/gpu.lock")
        self.assertEqual(without_login, with_login)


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
                   "local-ollama": lambda i, p: called.append("ollama") or ("**Visual Thesis:** x\n**UI/CV Mechanism & Motion:** y\n**Verbatim Code/Diagram Text:** none", "stub-model")}
        text, prov, model, _ = VD.vision_call(["img"], providers=("google-gemini", "local-ollama"), callers=callers)
        self.assertEqual((prov, model, called), ("local-ollama", "stub-model", ["ollama"]))

    def test_provider_failure_falls_through_to_next(self):
        def boom(i, p):
            raise RuntimeError("down")
        callers = {"local-ollama": boom, "anthropic": lambda i, p: ("**Visual Thesis:** x\n**UI/CV Mechanism & Motion:** y\n**Verbatim Code/Diagram Text:** none", "claude-x")}
        self.assertEqual(VD.vision_call(["i"], providers=("local-ollama", "anthropic"), callers=callers)[1], "anthropic")

    def test_ollama_retries_an_empty_reply(self):
        import io
        import json as _json
        replies = iter(["", "", "**Visual Thesis:** x\n**UI/CV Mechanism & Motion:** y\n**Verbatim Code/Diagram Text:** none"])

        def fake_urlopen(req, timeout=0):
            return io.BytesIO(_json.dumps({"message": {"content": next(replies)}}).encode())

        img = Path(tempfile.mkdtemp(prefix="vd-img-")) / "a.jpg"
        self.addCleanup(shutil.rmtree, img.parent, True)
        img.write_bytes(b"x")
        with mock.patch.object(VD.NO_PROXY, "open", fake_urlopen), \
                mock.patch.object(VD, "ollama_models", lambda: ["m"]), \
                mock.patch.object(VD, "OLLAMA_RETRY_WAIT_S", 0), \
                mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": str(img.parent)}):
            text, model = VD.call_ollama([str(img)], "p")
            self.assertEqual(model, "m")

    def test_ollama_tries_the_second_model_when_the_first_stays_empty(self):
        import io
        import json as _json
        asked = []

        def fake_urlopen(req, timeout=0):
            model = _json.loads(req.data)["model"]
            asked.append(model)
            return io.BytesIO(_json.dumps({"message": {"content": "" if model == "big" else "**Visual Thesis:** x\n**UI/CV Mechanism & Motion:** y\n**Verbatim Code/Diagram Text:** none"}}).encode())

        img = Path(tempfile.mkdtemp(prefix="vd-img-")) / "a.jpg"
        self.addCleanup(shutil.rmtree, img.parent, True)
        img.write_bytes(b"x")
        with mock.patch.object(VD.NO_PROXY, "open", fake_urlopen), \
                mock.patch.object(VD, "ollama_models", lambda: ["big", "small"]), \
                mock.patch.object(VD, "OLLAMA_RETRY_WAIT_S", 0), \
                mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": str(img.parent)}):
            self.assertEqual(VD.call_ollama([str(img)], "p")[1], "small")
        self.assertEqual(asked, ["big"] * VD.OLLAMA_EMPTY_RETRIES + ["small"])

    @mock.patch.dict(os.environ, {"HIMMEL_BILLED_OK": "1"})
    def test_claude_fallback_runs_the_usage_preflight_first(self):
        calls = []

        def fake_run(cmd, **kw):
            calls.append(cmd)
            out = "SKIPPED-BANK\n" if cmd[0] == "bash" else '{"result": "digest", "is_error": false}'
            return subprocess.CompletedProcess(cmd, 0, stdout=out, stderr="")

        with mock.patch.object(VD, "_repo_script", lambda rel: Path("/x/usage-preflight.sh")), \
                mock.patch.object(VD.subprocess, "run", fake_run):
            with self.assertRaises(RuntimeError) as ctx:
                VD.call_claude(["a.jpg"], "p")
        self.assertIn("SKIPPED-BANK", str(ctx.exception))
        self.assertEqual([c[0] for c in calls], ["bash"])

    @mock.patch.dict(os.environ, {"HIMMEL_BILLED_OK": "1"})
    def test_claude_fallback_after_proceed_is_json_with_an_explicit_permission_mode(self):
        calls = []

        def fake_run(cmd, **kw):
            calls.append(cmd)
            out = "PROCEED\n" if cmd[0] == "bash" else '{"result": "digest", "is_error": false}'
            return subprocess.CompletedProcess(cmd, 0, stdout=out, stderr="")

        with mock.patch.object(VD, "_repo_script", lambda rel: Path("/x/usage-preflight.sh")), \
                mock.patch.object(VD.subprocess, "run", fake_run):
            text, model = VD.call_claude(["a.jpg"], "p")
        self.assertEqual(text, "digest")
        self.assertEqual([c[0] for c in calls], ["bash", "claude"])
        cmd = calls[1]
        self.assertEqual(cmd[cmd.index("--output-format") + 1], "json")
        self.assertEqual(cmd[cmd.index("--permission-mode") + 1], "dontAsk")
        self.assertNotIn("bypassPermissions", cmd)

    @mock.patch.dict(os.environ, {"HIMMEL_BILLED_OK": ""})
    def test_billed_fallbacks_refuse_without_the_opt_in(self):
        with mock.patch.object(VD.subprocess, "run") as run:
            with self.assertRaisesRegex(RuntimeError, "HIMMEL_BILLED_OK"):
                VD.call_claude(["a.jpg"], "p")
        run.assert_not_called()

    @mock.patch.dict(os.environ, {"HIMMEL_BILLED_OK": "1"})
    def test_codex_fallback_cannot_read_outside_the_frame_directory(self):
        with mock.patch.object(VD.subprocess, "run") as run:
            with self.assertRaisesRegex(RuntimeError, "codex_refused"):
                VD.vision_call(["a.jpg"], providers=("openai-codex",))
        run.assert_not_called()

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

    def test_artifact_and_injected_note_are_queued(self):
        tmp = Path(tempfile.mkdtemp(prefix="vd-queue-"))
        self.addCleanup(shutil.rmtree, tmp, True)
        note = tmp / "n.md"
        note.write_text("---\npending_stages: [transcript]\n---\nb\n")
        art = VD.write_transcript_artifact(tmp / "_evidence", "s", "hello", "u", "m")
        VD.inject_transcript(note, "hello")
        queued = (Path(os.environ["LUNA_STATE_DIR"]) / "qmd-dirty-paths.queue").read_text().splitlines()
        self.assertIn(str(art.resolve()), queued)
        self.assertIn(str(note.resolve()), queued)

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
class BatchDeferralTest(unittest.TestCase):
    NOTE = "---\ntitle: t\npending_stages: [visual_digest]\nenrichment_state: text_ready\n---\n\n# t\n\n## Source\nx\n"

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="vd-defer-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.clip = self.tmp / "smooth.mp4"
        make_smooth(self.clip, 12)
        self.note = self.tmp / "n.md"
        self.note.write_text(self.NOTE)
        self.calls = []

        def empty_local(images, prompt):
            self.calls.append("local")
            raise RuntimeError("empty_response")

        def fallback(name):
            def fn(images, prompt):
                self.calls.append(name)
                return "**Visual Thesis:** x\n**UI/CV Mechanism & Motion:** y\n**Verbatim Code/Diagram Text:** none", name
            return fn

        self.callers = {"local-ollama": empty_local, "anthropic": fallback("claude"), "openai-codex": fallback("codex")}

    def test_batch_run_with_empty_local_model_defers_and_never_calls_claude_or_codex(self):
        rep = VD.run(self.note, "smooth", [self.clip], work_dir=self.tmp / "w", callers=self.callers)
        self.assertTrue(rep["deferred"])
        self.assertEqual(self.calls, ["local"])
        text = self.note.read_text()
        self.assertNotIn("### Visual Digest", text)
        self.assertIn("pending_stages: [visual_digest]", text)
        self.assertIn("attempt_count: 1", text)
        self.assertIn("next_retry_at: ", text)
        self.assertIn("enrichment_state: text_ready", text)
        self.assertEqual(text.split("\n---\n", 1)[1], self.NOTE.split("\n---\n", 1)[1])

    def test_a_deferred_clip_is_skipped_until_its_retry_time_and_backs_off(self):
        VD.run(self.note, "smooth", [self.clip], work_dir=self.tmp / "w", callers=self.callers)
        again = VD.run(self.note, "smooth", [self.clip], work_dir=self.tmp / "w", callers=self.callers)
        self.assertEqual(again, {"slug": "smooth", "skipped": "retry_not_due"})
        self.assertEqual(self.calls, ["local"])
        first = VD.defer_stage(self.NOTE, "visual_digest", "e", now=VD.datetime.datetime(2026, 1, 1, tzinfo=VD.datetime.timezone.utc))
        second = VD.defer_stage(first, "visual_digest", "e", now=VD.datetime.datetime(2026, 1, 1, tzinfo=VD.datetime.timezone.utc))
        self.assertIn("next_retry_at: 2026-01-01T00:15:00Z", first)
        self.assertIn("next_retry_at: 2026-01-01T00:30:00Z", second)
        self.assertIn("attempt_count: 2", second)

    def test_success_after_a_deferral_resets_the_retry_fields(self):
        deferred = VD.defer_stage(self.NOTE, "visual_digest", "e")
        done = VD.mark_stage_done(deferred, "visual_digest")
        self.assertIn("attempt_count: 0", done)
        self.assertNotIn("next_retry_at", done)

    def test_interactive_flag_allows_the_fallback_and_the_digest_is_written(self):
        rep = VD.run(self.note, "smooth", [self.clip], work_dir=self.tmp / "w", callers=self.callers,
                     allow_fallback=True)
        self.assertEqual(self.calls, ["local", "claude"])
        self.assertEqual(rep["provider"], "anthropic")
        self.assertIn("### Visual Digest", self.note.read_text())

    def test_interactive_failure_raises_instead_of_deferring(self):
        self.callers["anthropic"] = self.callers["openai-codex"] = self.callers["local-ollama"]
        with self.assertRaises(RuntimeError):
            VD.run(self.note, "smooth", [self.clip], work_dir=self.tmp / "w", callers=self.callers,
                   allow_fallback=True)
        self.assertEqual(self.note.read_text(), self.NOTE)


class ReviewFixesTest(unittest.TestCase):
    GOOD = "**Visual Thesis:** x\n**UI/CV Mechanism & Motion:** y\n**Verbatim Code/Diagram Text:** none"

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="vd-fixes-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def test_block_style_pending_stages_is_rewritten_inline_without_leftover_items(self):
        t = "---\ntitle: t\npending_stages:\n  - transcript\n  - visual_digest\n---\nbody\n"
        out = VD.mark_stage_done(t, "transcript")
        self.assertIn("pending_stages: [visual_digest]", out)
        self.assertNotIn("  - ", out)

    def test_a_transcript_heading_with_a_longer_name_is_not_replaced(self):
        body = "## Crawled content\n### Transcript Notes\nmine\n\n### Transcript\nold\n"
        out = VD.upsert_h3(body, "Transcript", "new")
        self.assertIn("### Transcript Notes\nmine", out)
        self.assertIn("### Transcript\nnew", out)
        self.assertNotIn("old", out)

    def test_finishing_the_transcript_stage_keeps_the_vision_retry_fields(self):
        t = ("---\npending_stages: [transcript, visual_digest]\nattempt_count: 2\n"
             "next_retry_at: 2099-01-01T00:00:00Z\n---\nb\n")
        kept = VD.mark_stage_done(t, "transcript")
        self.assertIn("attempt_count: 2", kept)
        self.assertIn("next_retry_at: 2099-01-01T00:00:00Z", kept)
        cleared = VD.mark_stage_done(kept, "visual_digest")
        self.assertIn("attempt_count: 0", cleared)
        self.assertNotIn("next_retry_at", cleared)

    def test_deferring_an_enriched_legacy_note_reopens_its_state(self):
        t = "---\nenrichment_state: enriched\nenriched_at: 2026-01-01T00:00:00Z\n---\nb\n"
        out = VD.defer_stage(t, "visual_digest", "empty_response")
        self.assertIn("enrichment_state: text_ready", out)
        self.assertIn("pending_stages: [visual_digest]", out)

    @unittest.skipUnless(HAVE_FFMPEG and HAVE_PIL, "ffmpeg or Pillow missing")
    def test_an_off_format_reply_defers_instead_of_clearing_the_stage(self):
        note = self.tmp / "n.md"
        note.write_text("---\npending_stages: [visual_digest]\n---\n\n# t\n")
        clip = self.tmp / "c.mp4"
        make_smooth(clip, 12)
        callers = {"local-ollama": lambda images, prompt: ("I cannot describe this.", "m")}
        rep = VD.run(note, "c", [clip], work_dir=self.tmp / "w", callers=callers)
        self.assertTrue(rep["deferred"])
        text = note.read_text()
        self.assertIn("pending_stages: [visual_digest]", text)
        self.assertNotIn("### Visual Digest", text)

    @unittest.skipUnless(HAVE_FFMPEG and HAVE_PIL, "ffmpeg or Pillow missing")
    def test_explicit_cloud_providers_still_need_the_fallback_flag(self):
        note = self.tmp / "n.md"
        note.write_text("---\npending_stages: [visual_digest]\n---\n\n# t\n")
        clip = self.tmp / "c.mp4"
        make_smooth(clip, 12)
        calls = []

        def cloud(images, prompt):
            calls.append("cloud")
            return self.GOOD, "cloud"

        def local(images, prompt):
            calls.append("local")
            raise RuntimeError("empty_response")

        callers = {"local-ollama": local, "anthropic": cloud, "openai-codex": cloud}
        rep = VD.run(note, "c", [clip], providers=["anthropic", "openai-codex"], work_dir=self.tmp / "w",
                     callers=callers)
        self.assertTrue(rep["deferred"])
        self.assertEqual(calls, ["local"])

    def test_block_list_with_a_blank_line_between_items_is_fully_consumed(self):
        t = "---\npending_stages:\n  - transcript\n\n  - visual_digest\ntitle: t\n---\nb\n"
        out = VD.mark_stage_done(t, "transcript")
        self.assertIn("pending_stages: [visual_digest]", out)
        self.assertNotIn("  - ", out)
        self.assertIn("title: t", out)

    def test_ollama_requests_bypass_any_configured_proxy(self):
        proxied = [h for h in VD.NO_PROXY.handlers if isinstance(h, VD.urllib.request.ProxyHandler) and h.proxies]
        self.assertEqual(proxied, [])

    def test_an_off_format_local_reply_falls_through_to_the_next_provider(self):
        callers = {"local-ollama": lambda i, p: ("no headings at all", "m"),
                   "anthropic": lambda i, p: (self.GOOD, "claude")}
        seen = []
        callers = {k: (lambda f, k=k: lambda i, p: (seen.append(k), f(i, p))[1])(f) for k, f in callers.items()}
        with mock.patch.object(VD, "provider_allowed", lambda p: True):
            text, prov, model, _ = VD.vision_call(["x.jpg"], ("local-ollama", "anthropic"), callers=callers)
        self.assertEqual((prov, seen), ("anthropic", ["local-ollama", "anthropic"]))

    def test_an_empty_template_reply_is_not_a_digest(self):
        with self.assertRaises(RuntimeError):
            VD.normalize_digest("**Visual Thesis:**\n**UI/CV Mechanism & Motion:**\n**Verbatim Code/Diagram Text:** none")

    def test_a_transcript_heading_with_closing_hashes_is_replaced(self):
        out = VD.upsert_h3("## Crawled content\n### Transcript ###\nold\n", "Transcript", "new")
        self.assertEqual(out.count("### Transcript"), 1)
        self.assertNotIn("old", out)

    def test_an_off_format_first_local_model_hands_over_to_the_second(self):
        import io
        import json as _json
        asked = []

        def fake_open(req, timeout=0):
            model = _json.loads(req.data)["model"]
            asked.append(model)
            reply = "sorry" if model == "big" else self.GOOD
            return io.BytesIO(_json.dumps({"message": {"content": reply}}).encode())

        img = self.tmp / "a.jpg"
        img.write_bytes(b"x")
        with mock.patch.object(VD.NO_PROXY, "open", fake_open), \
                mock.patch.object(VD, "OLLAMA_URL", "http://127.0.0.1:11434"), \
                mock.patch.object(VD, "ollama_models", lambda: ["big", "small"]), \
                mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": str(self.tmp)}):
            self.assertEqual(VD.call_ollama([str(img)], "p")[1], "small")
        self.assertEqual(asked, ["big", "small"])

    def test_ollama_requests_do_not_follow_redirects(self):
        handler = next(h for h in VD.NO_PROXY.handlers if type(h).__name__ == "_NoRedirect")
        req = VD.urllib.request.Request("http://127.0.0.1:11434/api/chat")
        self.assertIsNone(handler.redirect_request(req, None, 302, "Found", {}, "http://elsewhere.example.test/"))

    def test_a_remote_ollama_host_is_refused_as_not_local(self):
        with mock.patch.object(VD, "OLLAMA_URL", "http://ollama.example.test:11434"):
            with self.assertRaises(RuntimeError) as cm:
                VD.call_ollama([], "p")
        self.assertIn("ollama_host_not_loopback", str(cm.exception))

    def test_partial_transcripts_stamp_partial_coverage(self):
        art = VD.emit_transcripts(self.tmp, "clip", [{"index": 1, "text": "a"}], "src", "m", expected=2)
        self.assertIn('coverage: "partial"', art.read_text())
        art = VD.emit_transcripts(self.tmp, "clip2", [{"index": 1, "text": "a"}], "src", "m", expected=1)
        self.assertIn('coverage: "full"', art.read_text())

    @unittest.skipUnless(HAVE_FFMPEG and HAVE_PIL, "needs ffmpeg and Pillow")
    def test_a_run_without_a_work_dir_leaves_no_temp_directory(self):
        clip = self.tmp / "c.mp4"
        make_smooth(clip, 12)
        note = self.tmp / "n.md"
        note.write_text("---\npending_stages: [visual_digest]\n---\n\n# t\n")
        scratch = self.tmp / "scratch"
        scratch.mkdir()
        with mock.patch.object(tempfile, "tempdir", str(scratch)):
            VD.run(note, "c", [clip], callers={"local-ollama": lambda i, p: (self.GOOD, "m")})
        self.assertEqual(list(scratch.iterdir()), [])

    @unittest.skipUnless(HAVE_FFMPEG and HAVE_PIL, "needs ffmpeg and Pillow")
    def test_sampled_frames_skip_carousel_dedup_and_a_mixed_carousel_adds_video_frames(self):
        from PIL import Image
        frames = []
        for n in range(4):
            f = self.tmp / f"f{n}.jpg"
            Image.new("RGB", (64, 64), (10, 10, 10)).save(f)
            frames.append(f)
        note = self.tmp / "n.md"
        note.write_text("---\npending_stages: [visual_digest]\n---\n\n# t\n")
        rep = VD.run(note, "c", frames, sampled=True, work_dir=self.tmp / "w1",
                     callers={"local-ollama": lambda i, p: (self.GOOD, "m")})
        self.assertEqual(rep["frames"], 4)
        slides = []
        for n, colour in enumerate(((200, 0, 0), (0, 200, 0))):
            s = self.tmp / f"slide-{n}.jpg"
            Image.effect_noise((64, 64), 80 + n * 60).convert("RGB").save(s)
            slides.append(s)
        clip = self.tmp / "reel.mp4"
        make_smooth(clip, 12)
        note.write_text("---\npending_stages: [visual_digest]\n---\n\n# t\n")
        rep = VD.run(note, "c", slides, carousel=True, videos=[clip], work_dir=self.tmp / "w2",
                     callers={"local-ollama": lambda i, p: (self.GOOD, "m")})
        self.assertGreater(rep["frames"], len(slides))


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
