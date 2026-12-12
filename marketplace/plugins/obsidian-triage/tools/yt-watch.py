#!/usr/bin/env python3
"""yt-watch.py - on-demand, cookieless "watch this YouTube video".

The ad-hoc sibling of the harvest path: yt-scrapling-meta.py supplies metadata
and the yt-dlp transcript, and with --visual this adds a yt-dlp download at 720p
or lower plus ffmpeg scene-change frames. No cookie and no Gemini/Grok/XAI key:
the caller (Claude) reads the transcript and the frames itself.

Prints one JSON object: the yt-scrapling-meta.py result plus
  "frames": [absolute jpg path, ...], "frames_error": null | str
(or the helper's {"status": "login_wall"|"removed"|"skipped"|"error", ...}
untouched). Exit 0 when the helper's status is ok, else the helper's exit code;
2 for a bad id or URL.

Frames come from lib/frame-sampler.py (scene detect at 0.28, pHash dedup, a 4-frame
uniform fallback for smooth clips, cap 6); its ffmpeg call uses `-fps_mode vfr`
because ffmpeg 9 rejects the old `-vsync` outright.

With --slug and --evidence-dir the transcript is written to
<evidence-dir>/<slug>.transcript.md before anything summarises it. When the
helper found no captions, the yt-dlp original-language caption track is tried
(a machine-translated track answering HTTP 429 fails the helper's whole call,
which is how telegram-3728 lost its transcript), then whisper on the audio
under the shared GPU lock.

`--meta-json FILE` stands in for the helper (tests).
"""
import argparse
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from urllib.parse import parse_qs, urlparse

VIDEO_ID_RE = re.compile(r"^[A-Za-z0-9_-]{6,20}$")
YT_HOSTS = {"youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"}
HELPER = Path(__file__).with_name("yt-scrapling-meta.py")
HELPER_TIMEOUT = 300
DOWNLOAD_TIMEOUT = int(os.environ.get("YT_WATCH_DOWNLOAD_TIMEOUT", "900"))
WHISPER_TIMEOUT = int(os.environ.get("YT_WATCH_WHISPER_TIMEOUT", "1800"))
HERE_LIB = Path(__file__).resolve().parent / "lib"


def video_id_of(url):
    """The video id of a youtube.com/watch or youtu.be URL, else None."""
    p = urlparse(url)
    host = (p.hostname or "").lower()
    if host == "youtu.be":
        vid = p.path.lstrip("/").split("/")[0]
    elif host in YT_HOSTS:
        vid = (parse_qs(p.query).get("v") or [""])[0]
        if not vid and p.path.startswith(("/shorts/", "/live/", "/embed/")):
            vid = p.path.split("/")[2] if p.path.count("/") >= 2 else ""
    else:
        return None
    return vid if VIDEO_ID_RE.match(vid) else None


def scrapling_python():
    override = os.environ.get("YT_SCRAPLING_PYTHON", "").strip()
    if override:
        return override
    py = Path(os.environ.get("HOME") or Path.home()) / ".himmel" / "scrapling-venv" / "bin" / "python"
    return str(py) if py.exists() else None


def helper_result(video_id, vault):
    """(result dict, exit code) from yt-scrapling-meta.py."""
    py = scrapling_python()
    if py is None:
        return {"status": "error", "detail": "scrapling venv missing"}, 3
    cmd = [py, str(HELPER), "--video-id", video_id]
    if vault:
        cmd += ["--vault", vault]
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=HELPER_TIMEOUT)
    except (subprocess.TimeoutExpired, OSError) as e:
        return {"status": "error", "detail": f"helper: {type(e).__name__}"}, 6
    try:
        return json.loads(proc.stdout), proc.returncode
    except ValueError:
        return {"status": "error", "detail": f"helper unparseable output (rc={proc.returncode})"}, 6


def download_argv(ytdlp, video_id, out_template):
    return [ytdlp, "--no-config", "--no-playlist",
            "-f", "bv*[height<=720]+ba/b[height<=720]",
            "--merge-output-format", "mp4",
            "-o", out_template, "--", f"https://www.youtube.com/watch?v={video_id}"]


def lib_module(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), HERE_LIB / f"{name}.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def audio_argv(ytdlp, video_id, out_template):
    return [ytdlp, "--no-config", "--no-playlist", "-f", "ba/b", "-x", "--audio-format", "wav",
            "-o", out_template, "--", f"https://www.youtube.com/watch?v={video_id}"]


def orig_captions(video_id):
    """Text of the original-language caption track, or None."""
    ytdlp = shutil.which("yt-dlp")
    if not ytdlp:
        return None
    with tempfile.TemporaryDirectory(prefix="yt-orig-") as d:
        try:
            subprocess.run([ytdlp, "--no-config", "--skip-download", "--no-playlist", "--write-auto-subs",
                            "--write-subs", "--sub-langs", ".*-orig", "--sub-format", "json3",
                            "-o", str(Path(d) / "%(id)s.%(ext)s"), "--",
                            f"https://www.youtube.com/watch?v={video_id}"],
                           capture_output=True, text=True, timeout=HELPER_TIMEOUT)
            track = sorted(Path(d).glob(f"{video_id}.*.json3"))
            events = json.loads(track[0].read_text(encoding="utf-8")).get("events", []) if track else []
        except (subprocess.TimeoutExpired, OSError, ValueError):
            return None
    lines = ["".join(seg.get("utf8", "") for seg in e.get("segs", [])).strip() for e in events]
    text = "\n".join(ln for ln in lines if ln)
    return text or None


def whisper_text(video_id):
    """(text, model) from yt-dlp audio + transcribe.py, or (None, None)."""
    ytdlp, uv = shutil.which("yt-dlp"), shutil.which("uv")
    if not (ytdlp and uv):
        return None, None
    with tempfile.TemporaryDirectory(prefix="yt-whisper-") as d:
        model_file = Path(d) / "model.txt"
        try:
            dl = subprocess.run(audio_argv(ytdlp, video_id, str(Path(d) / "audio.%(ext)s")),
                                capture_output=True, text=True, timeout=DOWNLOAD_TIMEOUT)
            wav = Path(d) / "audio.wav"
            if dl.returncode != 0 or not wav.is_file():
                return None, None
            tr = subprocess.run([uv, "run", "--python", "3.12", "--with-requirements",
                                 str(Path(__file__).with_name("requirements-whisper.txt")),
                                 "python", str(Path(__file__).with_name("transcribe.py")), str(wav)],
                                capture_output=True, text=True, timeout=WHISPER_TIMEOUT,
                                env={**os.environ, "X_TRANSCRIBE_MODEL_FILE": str(model_file)})
        except (subprocess.TimeoutExpired, OSError):
            return None, None
        text = tr.stdout.strip()
        if tr.returncode != 0 or not text:
            return None, None
        return text, (model_file.read_text().strip() if model_file.is_file() else "faster-whisper")


def attach_transcript(out, video_id, slug, evidence_dir, whisper=True):
    """Write the transcript artifact; sets out["transcript_artifact"] and ["transcript_method"]."""
    segs = out.get("transcript") or []
    if segs:
        text = "\n".join((f"[{s['ts']}] " if s.get("ts") else "") + s["tx"] for s in segs)
        method = "yt-dlp-captions"
    else:
        text, method = orig_captions(video_id), "yt-dlp-captions-orig"
        if not text and whisper:
            text, model = whisper_text(video_id)
            method = f"faster-whisper:{model}"
        if text:
            out["transcript"], out["transcript_error"] = [{"ts": "0:00", "tx": text}], None
    out["transcript_method"] = method if text else None
    out["transcript_artifact"] = None
    if text:
        try:
            art = lib_module("visual-digest").write_transcript_artifact(
                evidence_dir, slug, text, f"https://www.youtube.com/watch?v={video_id}",
                method, language=out.get("transcript_lang"))
            out["transcript_artifact"] = str(art)
        except OSError as e:
            out["transcript_artifact_error"] = f"artifact_io_error: {e.strerror or type(e).__name__}"


def update_note(out, note, slug, out_dir, allow_fallback=False):
    """--note: inject ### Transcript, then one ### Visual Digest from the sampled frames."""
    digest = lib_module("visual-digest")
    if out.get("transcript_artifact"):
        digest.inject_transcript(note, "\n".join(s["tx"] for s in out["transcript"]))
    if out.get("frames"):
        try:
            work = (out_dir or Path(out["frames"][0]).parent.parent) / "digest"
            out["visual_digest"] = digest.run(note, slug, out["frames"], work_dir=work, sampled=True,
                                             allow_fallback=allow_fallback)
        except Exception as e:
            out["visual_digest_error"] = f"{type(e).__name__}: {e}"


def extract_frames(video_id, out_dir):
    """([frame paths], None) or ([], error)."""
    ytdlp, ffmpeg = shutil.which("yt-dlp"), shutil.which("ffmpeg")
    if not ytdlp:
        return [], "yt_dlp_missing"
    if not ffmpeg:
        return [], "ffmpeg_missing"
    out_dir.mkdir(parents=True, exist_ok=True)
    frames_dir = out_dir / "frames"
    frames_dir.mkdir(exist_ok=True)
    for pat in ("scene_*.jpg", "uniform_*.jpg", "frame_*.jpg"):
        for stale in frames_dir.glob(pat):
            stale.unlink()
    with tempfile.TemporaryDirectory(prefix="yt-watch-", dir=out_dir) as d:
        try:
            dl = subprocess.run(download_argv(ytdlp, video_id, str(Path(d) / "%(id)s.%(ext)s")),
                                capture_output=True, text=True, timeout=DOWNLOAD_TIMEOUT)
        except subprocess.TimeoutExpired:
            return [], "download_timeout"
        videos = sorted(Path(d).glob(f"{video_id}.*"))
        if dl.returncode != 0 or not videos:
            return [], f"download_failed: {dl.stderr.strip()[-200:]}"
        try:
            info = lib_module("frame-sampler").sample_video(videos[0], frames_dir)
        except subprocess.TimeoutExpired:
            return [], "ffmpeg_timeout"
    frames = sorted(str(Path(p).resolve()) for p in info["frames"])
    return frames, (None if frames else "no_scene_frames")


def main(argv=None):
    ap = argparse.ArgumentParser()
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument("--video-id")
    src.add_argument("--url")
    ap.add_argument("--visual", action="store_true")
    ap.add_argument("--out-dir", type=Path)
    ap.add_argument("--vault")
    ap.add_argument("--meta-json", type=Path)
    ap.add_argument("--slug")
    ap.add_argument("--evidence-dir", type=Path)
    ap.add_argument("--no-whisper", action="store_true")
    ap.add_argument("--note", type=Path, help="clip note: gets ### Transcript and ### Visual Digest")
    ap.add_argument("--allow-fallback", action="store_true",
                    help="with --note, interactive only: Claude/Codex when local vision fails")
    args = ap.parse_args(argv)
    vid = args.video_id if args.video_id else video_id_of(args.url)
    if not vid or not VIDEO_ID_RE.match(vid):
        ap.error("not a YouTube video id or URL")
    if args.meta_json:
        out, rc = json.loads(args.meta_json.read_text(encoding="utf-8")), 0
    else:
        out, rc = helper_result(vid, args.vault)
    if out.get("status") == "ok":
        out["frames"], out["frames_error"] = [], None
        if args.slug and args.evidence_dir:
            attach_transcript(out, vid, args.slug, args.evidence_dir, whisper=not args.no_whisper)
        if args.visual:
            out_dir = args.out_dir or Path(tempfile.mkdtemp(prefix=f"yt-watch-{vid}-"))
            try:
                out["frames"], out["frames_error"] = extract_frames(vid, out_dir)
            except OSError as e:
                out["frames"], out["frames_error"] = [], f"frames_io_error: {e.strerror or type(e).__name__}"
        if args.note:
            update_note(out, args.note, args.slug or args.note.stem, args.out_dir, args.allow_fallback)
    print(json.dumps(out, ensure_ascii=False))
    return rc


if __name__ == "__main__":
    sys.exit(main())
