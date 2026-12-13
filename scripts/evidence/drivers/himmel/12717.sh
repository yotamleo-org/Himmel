#!/usr/bin/env bash
# evidence: the clip digest refuses the Codex fallback, samples a video with more than 60 scene cuts to its end, and puts the GPU lock under ~/.cache/luna.
# not-shown: a real vision model, Codex or Claude call (a stub codex stands in); two processes contending for the lock
# not-shown: a clip with no probeable duration and more than 241 scene cuts, which still loses its tail (deferred to a follow-up)
set -u

root="$PWD/marketplace"
lib="$root/plugins/obsidian-triage/tools/lib"
for f in "$lib/frame-sampler.py" "$lib/visual-digest.py"; do
    [ -f "$f" ] || { echo "setup: $f is absent"; exit 2; }
done
command -v ffmpeg >/dev/null 2>&1 || { echo "setup: no ffmpeg"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-12717.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/bin" || { echo "setup: no scratch directories"; exit 2; }
printf '#!/bin/sh\n: > "%s/codex-ran"\necho stub digest\n' "$w" > "$w/bin/codex"
chmod +x "$w/bin/codex"

cat > "$w/probe.py" <<'PY'
import importlib.util
import os
import subprocess
import sys
from pathlib import Path

lib, w = Path(sys.argv[1]), Path(sys.argv[2])


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), lib / f"{name}.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def ffmpeg(*args):
    subprocess.run(["ffmpeg", "-v", "error", "-y", *args], check=True)


fs, vd = load("frame-sampler"), load("visual-digest")
bad = []

print("1. Codex fallback, billed opt-in set, a stub codex on PATH")
try:
    vd.call_codex([str(w / "frame.jpg")], "describe")
    answer = "answered"
except RuntimeError as e:
    answer = str(e)
ran = (w / "codex-ran").exists()
print(f"   result: {answer}; codex was run: {ran}")
if ran or not answer.startswith("codex_refused"):
    bad.append("codex-ran")

print("2. a video with 70 scene cuts, the last 6 of them red")
sources = ("testsrc2", "mandelbrot", "life", "rgbtestsrc", "smptebars", "gradients",
           "cellauto", "sierpinski", "testsrc", "yuvtestsrc", "pal75bars")
plain, red = [], []
for i, src in enumerate(sources):
    for parts, extra in ((plain, ""), (red, ",colorchannelmixer=gg=0:bb=0")):
        part = w / f"{i}-{len(extra)}.mp4"
        ffmpeg("-f", "lavfi", "-t", "0.4", "-i", f"{src}=s=320x240:r=25",
               "-vf", f"format=gbrp{extra},format=yuv420p,setsar=1", str(part))
        parts.append(part)
order = [plain[i % len(plain)] for i in range(64)] + red[:6]
listing = w / "list.txt"
listing.write_text("".join(f"file '{p}'\n" for p in order))
clip = w / "long.mp4"
ffmpeg("-f", "concat", "-safe", "0", "-i", str(listing), "-c", "copy", str(clip))
frames = fs.sample_video(clip, w / "out")["frames"]
tail = 0
for f in frames:
    r, g, b = subprocess.run(["ffmpeg", "-v", "error", "-i", str(f), "-vf", "scale=1:1:flags=area",
                              "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
                             capture_output=True, check=True).stdout
    tail += r > 20 and g < 10 and b < 10
print(f"   sampled frames: {len(frames)}, from the red last section: {tail}")
if not tail:
    bad.append("tail-dropped")

print("3. GPU lock path with XDG_RUNTIME_DIR set")
os.environ["XDG_RUNTIME_DIR"] = str(w / "run")
path = os.path.relpath(vd.gpu_lock_path(), w)
print(f"   under the scratch dir: {path} (relative)")
if path != str(Path("home", ".cache", "luna", "gpu.lock")):
    bad.append("lock-path")

if bad:
    print("EVIDENCE-CLAIM fails: " + " ".join(bad))
    sys.exit(1)
print("EVIDENCE-CLAIM holds")
PY

HOME="$w/home" PATH="$w/bin:$PATH" HIMMEL_BILLED_OK=1 python3 -I -B "$w/probe.py" "$lib" "$w"
