"""Python side of lib/clip-queue.mjs: after a clip writer changed a note, stamp
its state fields and queue it for the fast index (through clip-queue-cli.mjs, so
the state contract lives in one place)."""
import contextlib
import subprocess
import sys
from pathlib import Path

CLI = Path(__file__).resolve().parent.parent / "clip-queue-cli.mjs"


def _read(path):
    try:
        return Path(path).read_bytes()
    except OSError:
        return None


def queue_note(path, enqueue_only=False):
    cmd = ["node", str(CLI), str(Path(path).resolve())] + (["--enqueue-only"] if enqueue_only else [])
    try:
        subprocess.run(cmd, check=False, timeout=30)
    except (OSError, subprocess.SubprocessError) as e:
        print(f"~ clip not queued for the fast index: {path}: {e}", file=sys.stderr)


@contextlib.contextmanager
def tracked(path, enqueue_only=False):
    """Queue `path` only if the block changed its content."""
    before = _read(path)
    try:
        yield
    finally:
        after = _read(path)
        if after is not None and after != before:
            queue_note(path, enqueue_only)


def tracking(items, path_of=lambda item: item, enabled=True):
    """Iterate `items`, tracking each one's note for the length of the loop body."""
    for item in items:
        with tracked(path_of(item)) if enabled else contextlib.nullcontext():
            yield item
