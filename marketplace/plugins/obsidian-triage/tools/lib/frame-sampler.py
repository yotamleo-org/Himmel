#!/usr/bin/env python3
"""frame-sampler.py - pick the few frames that carry a clip, build contact sheets.

Hybrid sampler: ffmpeg scene detect (gt(scene,0.28)) then perceptual-hash dedup.
A smooth single-shot demo (orbit, shader, fluid UI) has no hard cuts, so when
fewer than MIN_SCENE_FRAMES survive on a video longer than SHORT_VIDEO_S, four
uniform frames at 20/45/70/90% replace them. Cap: 6 frames (10 carousel slides).

A 2x3 contact sheet leaves ~187 tokens per frame, so a sheet carries motion and
the visual thesis only; frames with code, slides or diagrams go to the vision
model separately at full size (detail_frames).

CLI: frame-sampler.py <video|image...> --out DIR [--carousel]  -> one JSON object.
"""
import argparse
import json
import math
import shutil
import subprocess
import sys
from pathlib import Path

SCENE_THRESHOLD = 0.28
MIN_SCENE_FRAMES = 3
SHORT_VIDEO_S = 8.0
UNIFORM_PCTS = (0.20, 0.45, 0.70, 0.90)
CAP_VIDEO = 6
CAP_CAROUSEL = 10
DEDUP_MAX_DIST = 6
SCENE_PULL_LIMIT = 60
SHEET_COLS, SHEET_ROWS = 3, 2
TILE_W = 640
TEXT_DENSITY_MIN = 0.05
FFMPEG_TIMEOUT = 300


def _run(cmd, timeout=FFMPEG_TIMEOUT, **kw):
    return subprocess.run(cmd, capture_output=True, timeout=timeout, **kw)


def probe_duration(video):
    """Seconds as float, or None."""
    ffprobe = shutil.which("ffprobe")
    if not ffprobe:
        return None
    try:
        p = _run([ffprobe, "-v", "error", "-show_entries", "format=duration",
                  "-of", "default=nw=1:nk=1", str(video)], text=True)
        return float(p.stdout.strip())
    except (subprocess.TimeoutExpired, ValueError, OSError):
        return None


def _gray32(path):
    """1024 gray bytes of a 32x32 downscale, or None."""
    p = _run([shutil.which("ffmpeg") or "ffmpeg", "-v", "error", "-i", str(path),
              "-vf", "scale=32:32:flags=area,format=gray", "-frames:v", "1",
              "-f", "rawvideo", "-"])
    return p.stdout if p.returncode == 0 and len(p.stdout) == 1024 else None


_COS = [[math.cos((2 * x + 1) * u * math.pi / 64) for x in range(32)] for u in range(8)]


def phash(path):
    """64-bit pHash: 8x8 low-frequency DCT block of a 32x32 gray image vs its median."""
    raw = _gray32(path)
    if raw is None:
        return None
    rows = [[sum(raw[y * 32 + x] * _COS[u][x] for x in range(32)) for u in range(8)]
            for y in range(32)]
    coef = [[sum(rows[y][u] * _COS[v][y] for y in range(32)) for u in range(8)]
            for v in range(8)]
    flat = [c for r in coef for c in r]
    med = sorted(flat[1:])[len(flat[1:]) // 2]
    return sum(1 << i for i, c in enumerate(flat) if c > med)


def hamming(a, b):
    return bin(a ^ b).count("1")


def dedup(paths, max_dist=DEDUP_MAX_DIST):
    """Keep a frame only when it differs from every kept frame by > max_dist bits."""
    kept, hashes = [], []
    for p in paths:
        h = phash(p)
        if h is None:
            continue
        if all(hamming(h, k) > max_dist for k in hashes):
            kept.append(p)
            hashes.append(h)
    return kept


def spread(items, cap):
    """At most cap items, evenly spaced, first and last kept."""
    if len(items) <= cap:
        return list(items)
    if cap == 1:
        return [items[0]]
    return [items[round(i * (len(items) - 1) / (cap - 1))] for i in range(cap)]


def scene_frames(video, out_dir, threshold=SCENE_THRESHOLD, limit=SCENE_PULL_LIMIT):
    out_dir.mkdir(parents=True, exist_ok=True)
    for stale in out_dir.glob("scene_*.jpg"):
        stale.unlink()
    p = _run([shutil.which("ffmpeg") or "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
              "-i", str(video), "-vf", f"select='gt(scene,{threshold})'",
              "-fps_mode", "vfr", "-frames:v", str(limit), "-q:v", "3",
              str(out_dir / "scene_%04d.jpg")])
    return sorted(out_dir.glob("scene_*.jpg")) if p.returncode == 0 else []


def uniform_frames(video, duration, out_dir):
    out_dir.mkdir(parents=True, exist_ok=True)
    got = []
    for pct in UNIFORM_PCTS:
        dst = out_dir / f"uniform_{int(pct * 100):02d}.jpg"
        p = _run([shutil.which("ffmpeg") or "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
                  "-ss", f"{duration * pct:.3f}", "-i", str(video), "-frames:v", "1",
                  "-q:v", "3", str(dst)])
        if p.returncode == 0 and dst.is_file():
            got.append(dst)
    return got


def sample_video(video, out_dir, cap=CAP_VIDEO, duration=None):
    """-> {"frames": [Path], "method": "scene"|"uniform", "scene_survivors": int, "duration": float|None}."""
    out_dir = Path(out_dir)
    duration = duration if duration is not None else probe_duration(video)
    survivors = dedup(scene_frames(video, out_dir))
    n = len(survivors)
    if n < MIN_SCENE_FRAMES and duration and duration > SHORT_VIDEO_S:
        frames = uniform_frames(video, duration, out_dir)
        return {"frames": spread(frames, cap), "method": "uniform",
                "scene_survivors": n, "duration": duration}
    if n == 0:
        frames = uniform_frames(video, duration or 2.0, out_dir)[:1]
        return {"frames": frames, "method": "uniform", "scene_survivors": 0, "duration": duration}
    return {"frames": spread(survivors, cap), "method": "scene",
            "scene_survivors": n, "duration": duration}


def sample_slides(paths, cap=CAP_CAROUSEL):
    return spread(dedup([Path(p) for p in paths]), cap)


def text_density(path):
    """Fraction of strong-gradient pixels at 256 px wide; high for code, slides, diagrams."""
    from PIL import Image, ImageFilter
    with Image.open(path) as im:
        g = im.convert("L")
        g = g.resize((256, max(1, round(256 * g.height / g.width))))
        edges = g.filter(ImageFilter.FIND_EDGES)
        px = edges.tobytes()
        return sum(1 for v in px if v > 40) / len(px)


def detail_frames(frames, limit=3, carousel=False):
    """Frames to send at full size: text-dense ones, densest first. A carousel
    always yields its densest `limit` slides, whatever the density."""
    scored = sorted(((text_density(f), f) for f in frames), key=lambda t: -t[0])
    return [f for d, f in scored if carousel or d >= TEXT_DENSITY_MIN][:limit]


def contact_sheets(frames, out_dir, tile_w=TILE_W):
    """1-2 numbered 2x3 sheets (numbers are 1-based over `frames`). Frames past 12 are dropped."""
    from PIL import Image, ImageDraw
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    per = SHEET_COLS * SHEET_ROWS
    sheets = []
    for s, start in enumerate(range(0, min(len(frames), 2 * per), per), start=1):
        chunk = frames[start:start + per]
        tiles = []
        for f in chunk:
            with Image.open(f) as im:
                im = im.convert("RGB")
                tiles.append(im.resize((tile_w, max(1, round(tile_w * im.height / im.width)))))
        th = max(t.height for t in tiles)
        sheet = Image.new("RGB", (tile_w * SHEET_COLS, th * SHEET_ROWS), (0, 0, 0))
        draw = ImageDraw.Draw(sheet)
        for i, t in enumerate(tiles):
            x, y = (i % SHEET_COLS) * tile_w, (i // SHEET_COLS) * th
            sheet.paste(t, (x, y))
            draw.rectangle([x, y, x + 40, y + 28], fill=(0, 0, 0))
            draw.text((x + 8, y + 8), str(start + i + 1), fill=(255, 255, 0))
        dst = out_dir / f"sheet_{s}.jpg"
        sheet.save(dst, quality=85)
        sheets.append(dst)
    return sheets


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("media", nargs="+", type=Path)
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--carousel", action="store_true")
    a = ap.parse_args(argv)
    if a.carousel:
        frames = sample_slides(a.media)
        info = {"frames": frames, "method": "slides"}
    else:
        info = sample_video(a.media[0], a.out)
        frames = info["frames"]
    info["sheets"] = contact_sheets(frames, a.out) if frames else []
    print(json.dumps({k: ([str(x) for x in v] if isinstance(v, list) else v) for k, v in info.items()}))
    return 0 if frames else 1


if __name__ == "__main__":
    sys.exit(main())
