#!/usr/bin/env bash
# Prepare and verify a local resume artifact for a checkpointed T3 worker.
# Linux-only for Antigravity exports, which require memfd and /proc/self/fd.
# hop-brief exit codes pass through. Wrapper refusals: 10 opt-out, 11 worker doc,
# 12 worktree/checkpoint, 13 transcript adapter. Input or setup errors use 2.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=../lib/context-defaults-switch.sh
. "$here/../lib/context-defaults-switch.sh"
if context_defaults_off; then
    echo "prepare-t3-resume: context defaults are off" >&2
    exit 10
fi
# shellcheck source=../lib/load-dotenv.sh
. "$here/../lib/load-dotenv.sh"
load_dotenv HANDOVER_DIR || exit 2
# shellcheck source=../lib/handover-path.sh
. "$here/../lib/handover-path.sh"
root="$(handover_root)" || exit 11
command -v python3 >/dev/null 2>&1 || {
    echo "prepare-t3-resume: python3 is required" >&2
    exit 2
}
exec python3 -I - "$here/../handover" "$root" "$@" <<'PY'
import argparse
from contextlib import ExitStack
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import stat
import subprocess
import sys
import tempfile
import unicodedata


def refuse(code, message):
    print(f"prepare-t3-resume: {message}", file=sys.stderr)
    raise SystemExit(code)


def worker_doc(chief, thread, root):
    fleet = json.loads(chief.with_suffix(".fleet.json").read_text())
    workers = fleet.get("workers")
    if workers is None:
        workers = fleet.get("legs", [])
    matches = [row.get("doc") for row in workers if row.get("t3_thread") == thread]
    if len(matches) != 1 or not isinstance(matches[0], str):
        refuse(11, "expected one worker doc in the chief fleet")
    doc = Path(matches[0])
    if not doc.is_absolute():
        refuse(11, "worker doc is outside the handover root")
    doc = doc.resolve()
    if not doc.is_relative_to(root):
        refuse(11, "worker doc is outside the handover root")
    if not doc.is_file() or doc.suffix != ".md":
        refuse(11, "worker doc is not a Markdown file")
    return doc


def thread_details(thread):
    db = os.environ.get("T3_CTX_DB", str(Path(os.environ.get("T3CODE_HOME", Path.home() / ".t3"))
                                          / "userdata/statev2.sqlite"))
    sql = f"""
SELECT t.payload_json ->> '$.worktreePath' AS worktree,
       COALESCE(pth.driver, pth.provider) AS driver,
       pth.payload_json ->> '$.nativeThreadRef.nativeId' AS native_id
FROM orchestration_v2_projection_threads t
JOIN orchestration_v2_projection_provider_threads pth
  ON pth.provider_thread_id = t.active_provider_thread_id
WHERE t.thread_id = CAST(X'{thread.encode().hex()}' AS TEXT)
  AND t.deleted_at IS NULL AND t.thread_id NOT LIKE 'import:%'
"""
    read = subprocess.run([os.environ.get("T3_CTX_SQLITE3", "sqlite3"), "-readonly",
                           "-cmd", ".timeout 2000", "-json", db, sql],
                          capture_output=True, text=True, check=True)
    rows = json.loads(read.stdout or "[]")
    if len(rows) != 1:
        refuse(2, "expected one active T3 provider thread")
    return rows[0]


def checkpoint(doc, worktree):
    if not worktree or not Path(worktree).is_absolute():
        refuse(12, "worker worktree is missing")
    git = ["git", "--no-optional-locks", "-C", worktree]
    top = subprocess.run([*git, "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    if top.returncode or Path(top.stdout.rstrip("\n")).resolve() != Path(worktree).resolve():
        refuse(12, "recorded worktree is not a Git worktree root")
    head = subprocess.run([*git, "rev-parse", "--verify", "HEAD"], capture_output=True, text=True)
    status = subprocess.run([*git, "status", "--porcelain", "--untracked-files=all", "--ignore-submodules=none"],
                            capture_output=True, text=True)
    sha = head.stdout.strip()
    if head.returncode or status.returncode or status.stdout or not re.fullmatch(r"[a-f0-9]{40}", sha):
        refuse(12, "worker worktree is dirty or cannot be checked")
    if not re.search(rf"^(?:- )?CHECKPOINT {sha} (?:pushed|clean)$", doc.read_text(), re.M):
        refuse(12, "worker doc has no checkpoint for its current HEAD")
    return sha


def transcript(driver, native_id, items):
    if driver == "antigravity":
        if items is None:
            refuse(13, "Antigravity requires --t3-items")
        resolved = items.resolve()
        if any(unicodedata.category(char) == "Cc" for path in (items, resolved) for char in str(path)):
            refuse(3, "Antigravity export path contains a control character")
        return resolved
    if driver not in ("claudeAgent", "codex"):
        refuse(13, "no transcript adapter")
    if not isinstance(native_id, str) or not re.fullmatch(r"[A-Za-z0-9_-]+", native_id):
        refuse(13, "no usable native transcript ID")
    home = Path.home()
    if driver == "claudeAgent":
        paths = home.glob(f".claude/projects/*/{native_id}.jsonl")
    else:
        paths = home.glob(f".codex/sessions/*/*/*/rollout-*-{native_id}.jsonl")
    matches = [path for path in paths if path.is_file()]
    if len(matches) != 1:
        refuse(13, "expected one matching native transcript")
    return matches[0]


def read_export(source):
    try:
        fd = os.open(source, os.O_RDONLY | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as handle:
            if not stat.S_ISREG(os.fstat(handle.fileno()).st_mode):
                refuse(3, "Antigravity transcript must be a regular file")
            return handle.read()
    except OSError:
        refuse(3, "cannot read Antigravity export")


def export_pin(data):
    return hashlib.sha256(data).hexdigest(), len(data)


def validate_items(data, thread):
    try:
        exported = json.loads(data)
    except ValueError:
        refuse(3, "cannot read Antigravity transcript JSON")
    if not isinstance(exported, dict) or not isinstance(exported.get("thread"), dict):
        refuse(13, "Antigravity transcript has no thread metadata")
    if exported["thread"].get("threadId") != thread:
        refuse(13, "Antigravity transcript belongs to a different thread")


def record_export(artifact, snapshot, source, pin, pack_writer=None):
    # Match the writer's records in LF-delimited lines. Carried message text
    # can contain other Unicode separators and must remain in its original line.
    content = artifact.read_text()
    if pack_writer:
        content = pack_writer["unfold"](content)
    lines = content.split("\n")
    old_transcript = f"transcript {snapshot} "
    new_transcript = f"transcript {source} "
    source_prefix = (f"source: pack {old_transcript}row " if pack_writer else
                     f"source: session {snapshot.name} {old_transcript}head ")
    source_index = next((index for index, line in enumerate(lines) if line.startswith(source_prefix)), None)
    if source_index is None:
        refuse(1, "hop-brief artifact has no matching source record")
    source_record = lines[source_index].replace(old_transcript, new_transcript, 1)
    if not pack_writer:
        source_record = source_record.replace(f"session {snapshot.name} ", f"session {pin[0]} ", 1)
        read_index = next((index for index, line in enumerate(lines)
                           if line.startswith("read: python3 -I ") and
                           line.endswith(f"--{old_transcript}--id <item id>")), None)
        if read_index is None:
            refuse(1, "hop-brief artifact has no matching read record")
        lines[read_index] = lines[read_index].replace(old_transcript, new_transcript, 1)
    lines[source_index] = f"{source_record}\nexport-sha256: {pin[0]}\nexport-size-bytes: {pin[1]}"
    content = "\n".join(lines)
    if pack_writer:
        try:
            content = pack_writer["fold_and_cap"](content)
        except pack_writer["Stop"] as error:
            refuse(error.code, "hop-brief pack no longer fits after restoring the source path")
    artifact.write_text(content)


def hop(handover, args, descriptors):
    # Adapter diagnostics can contain fields from the input record. Keep both
    # streams private and relay only the operation and exit code on failure.
    result = subprocess.run([sys.executable, "-I", str(handover / "hop-brief.py"), *args],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, pass_fds=descriptors)
    if result.returncode:
        refuse(result.returncode, f"hop-brief {args[0]} failed (rc={result.returncode})")


def worker_generation(handover, doc):
    gen = subprocess.run(["bash", str(handover / "chief-kit/worker-token.sh"), "gen", str(doc)],
                         capture_output=True, text=True)
    generation = re.match(r"current=(\d+|-) ", gen.stdout)
    if gen.returncode not in (0, 1) or generation is None:
        refuse(2, "cannot read worker generation")
    return generation[1]


def prepare(handover, root, args):
    doc = worker_doc(args.doc, args.thread, root)
    row = thread_details(args.thread)
    worktree = row["worktree"]
    sha = checkpoint(doc, worktree)
    tr = transcript(row["driver"], row["native_id"], args.t3_items)
    generation = worker_generation(handover, doc)

    packing = args.upto is not None
    out = doc.with_name(doc.stem + ("-PACK.md" if packing else "-RESUME.md"))
    pack_writer = None
    pack_args = []
    if packing:
        pack_writer = runpy.run_path(str(handover / "hop-brief.py"))
        chiefs = pack_writer["chief_set"](args.chiefs, doc.read_text())
        pack_args = ["--upto", str(args.upto), "--chiefs", ",".join(chiefs)]
    with ExitStack() as stack:
        temp = stack.enter_context(tempfile.TemporaryDirectory(prefix=".prepare-t3-resume-", dir=doc.parent))
        staged = Path(temp) / out.name
        read_from = tr
        descriptors = ()
        if row["driver"] == "antigravity":
            if sys.platform != "linux" or not hasattr(os, "memfd_create") or not Path("/proc/self/fd").is_dir():
                refuse(2, "Antigravity resume requires Linux with memfd and /proc/self/fd")
            data = read_export(tr)
            validate_items(data, args.thread)
            pin = export_pin(data)
            try:
                fd = os.memfd_create("t3-items")
            except OSError:
                refuse(2, "cannot create the Linux memfd for the Antigravity export")
            buffer = stack.enter_context(os.fdopen(fd, "wb"))
            buffer.write(data)
            buffer.flush()
            descriptors = (buffer.fileno(),)
            read_from = Path(f"/proc/self/fd/{buffer.fileno()}")
        common = ["--transcript", str(read_from), "--deadline", args.deadline]
        hop(handover, ["pack" if packing else "write", *common, "--doc", str(doc),
                       "--worktree", worktree, "--out", str(staged), *pack_args], descriptors)
        if descriptors:
            record_export(staged, read_from, tr, pin, pack_writer)
        verify_args = pack_args if packing else ["--fresh", "--worktree", worktree]
        hop(handover, ["verify", "--pack" if packing else "--brief", str(staged), *common, *verify_args], descriptors)
        if checkpoint(doc, worktree) != sha:
            refuse(12, "worker HEAD moved while preparing the artifact")
        if worker_generation(handover, doc) != generation:
            refuse(12, "worker generation changed while preparing the artifact")
        if descriptors and export_pin(read_export(tr)) != pin:
            refuse(1, "Antigravity export changed since the artifact was written")
        os.replace(staged, out)
    print("hop-brief: ok")
    print(f"RESUME {out} generation={generation}")


parser = argparse.ArgumentParser(description="Prepare a verified T3 resume brief or pack")
parser.add_argument("--doc", type=Path, required=True)
parser.add_argument("--thread", required=True)
parser.add_argument("--t3-items", type=Path)
parser.add_argument("--upto", type=int)
parser.add_argument("--chiefs")
parser.add_argument("--deadline", default="30")
args = parser.parse_args(sys.argv[3:])
if (args.upto is None) != (args.chiefs is None):
    parser.error("--upto and --chiefs must be supplied together")
try:
    prepare(Path(sys.argv[1]), Path(sys.argv[2]).resolve(), args)
except (OSError, ValueError, TypeError, AttributeError, RuntimeError, subprocess.SubprocessError):
    refuse(2, "cannot prepare artifact from the supplied inputs")
PY
