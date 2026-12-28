#!/usr/bin/env bash
# Keep the operator's stdin separate from the embedded program. Only the two
# explicit commands and the settings step of uninstall can change a file.
set -uo pipefail
case "$1" in
    --doctor|--update)
        if [ ! -e "$HOME/.himmel/station.json" ] && [ ! -L "$HOME/.himmel/station.json" ]; then
            for file in "$HOME/.codex/AGENTS.md" "$HOME/.gemini/GEMINI.md" "$HOME/.claude/CLAUDE.md"; do
                if [ ! -L "${file%/*}" ] && [ ! -L "$file" ] && [ -f "$file" ] && grep -qF 'HIMMEL:station-facts' "$file" 2>/dev/null; then
                    echo "Station facts: installed but station.json is missing."
                    exit 1
                fi
            done
            exit 0
        fi ;;
esac
exec python3 -I - "$@" 3<&0 <<'PY'
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import sys
import tempfile
from contextlib import ExitStack

home = Path(os.environ["HOME"])
source = home / ".himmel/station.json"
targets = [home / p for p in (".codex/AGENTS.md", ".gemini/GEMINI.md", ".claude/CLAUDE.md")]
marker = b"HIMMEL:station-facts"
begin = re.compile(rb"<!-- BEGIN HIMMEL:station-facts ([0-9a-f]{64}) ([01]) ([01]) -->\n")
end = b"<!-- END HIMMEL:station-facts -->\n"
command = "bash scripts/station-facts.sh --install"


def need(ok, reason="invalid station.json"):
    if not ok:
        raise ValueError(reason)


def render():
    need(source.is_file() and not source.is_symlink() and not source.parent.is_symlink(),
         "missing or unsafe station.json")
    with source.open("rb") as f:
        data = f.read(65537)
    need(len(data) <= 65536, "station.json exceeds 64 KiB")
    obj = json.loads(data.decode("utf-8"))
    need(isinstance(obj, dict) and set(obj) == {"version", "facts"})
    need(not isinstance(obj["version"], bool) and obj["version"] == 1)
    need(isinstance(obj["facts"], list) and obj["facts"])
    lines = ["Facts about this computer, for work in Himmel and the vault only."]
    seen = set()
    for fact in obj["facts"]:
        need(isinstance(fact, dict) and set(fact) == {"id", "text", "checked"})
        need(all(isinstance(v, str) for v in fact.values()))
        ident, text, checked = fact["id"], fact["text"], fact["checked"]
        need(re.fullmatch(r"[a-zA-Z][a-zA-Z0-9_-]*", ident) and ident not in seen)
        seen.add(ident)
        need(re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2} (seen on this computer|[a-f0-9]{7,40})", checked))
        try:
            datetime.date.fromisoformat(checked[:10])
        except ValueError:
            raise ValueError("invalid station.json date") from None
        need(text and not re.search(r"[\x00-\x1f\x7f-\x9f\u2028\u2029]", text))
        need(marker not in text.encode() and len(text.encode()) <= 200)
        lines.append(f"{ident}: {text}")
    body = ("\n".join(lines) + "\n").encode()
    return b"<!-- BEGIN " + marker + b" " + hashlib.sha256(body).hexdigest().encode(), body


def scan(path, data, install):
    # Same fence rules as unwire-user-claude-md. Offsets refer to original bytes.
    need(b"\r" not in data, f"{path} has carriage returns at line ends")
    fence = None
    marks = []
    pos = 0
    for line in data.splitlines(keepends=True):
        match = re.match(rb"^ {0,3}(`{3,}|~{3,})(.*)", line)
        if match:
            run, rest = match.groups()
            if fence is None:
                if run.startswith(b"~") or b"`" not in rest:
                    fence = run
            elif run.startswith(fence) and not rest.strip(b" \t"):
                fence = None
        if marker in line:
            need(not fence, f"{path} has a marker inside a code fence")
            marks.append((pos, line))
        pos += len(line)
    need(not (install and fence), f"{path} ends inside a code fence")
    if not marks:
        return None
    first, header = marks[0]
    last, footer = marks[-1]
    match = begin.fullmatch(header)
    need(len(marks) == 2 and match and footer == end, f"{path} has malformed markers")
    checksum, front, created = match.groups()
    body = data[first + len(header):last]
    need(hashlib.sha256(body).hexdigest().encode() == checksum, f"{path} block changed (checksum)")
    return data[:first], body, data[last + len(end):], front, created


def backup(path):
    name = path.with_name(path.name + ".himmel-station-backup")
    need(not name.is_symlink() and (not name.exists() or
         (name.is_file() and name.stat().st_nlink == 1)), f"unsafe backup for {path}")
    return name


def read(path):
    need(not path.parent.is_symlink() and not path.is_symlink(), f"symlink at {path} or its folder")
    if not path.exists():
        return None
    need(path.is_file(), f"{path} is not a regular file")
    need(path.stat().st_nlink == 1, f"{path} has hard links")
    return path.read_bytes()


def unchanged(path, old):
    backup(path)
    need(read(path) == old, f"{path} changed since it was read")


def stage(stack, path, old, new):
    path.parent.mkdir(mode=0o700, exist_ok=True)
    unchanged(path, old)
    folder = Path(stack.enter_context(tempfile.TemporaryDirectory(dir=path.parent)))
    if new is not None:
        staged = folder / "new"
        staged.write_bytes(new)
        staged.chmod(stat.S_IMODE(path.stat().st_mode) if old is not None else 0o600)
    if old is not None:
        saved = folder / "old"
        saved.write_bytes(old)
        saved.chmod(0o600)
    return folder


def swap(folder, path, old, new):
    if old is not None:
        (folder / "old").replace(backup(path))
    unchanged(path, old)
    if new is None:
        path.unlink()
    elif old is None:
        os.link(folder / "new", path)
    else:
        (folder / "new").replace(path)
    if old is not None:
        print(f"Backup: {backup(path)}")


def main(mode, *args):
    need(mode in ("--install", "--remove", "--update", "--doctor", "--uninstall"), "unknown mode")
    paths = targets
    if mode == "--uninstall":
        paths = [Path(args[0])]
        need(paths[0] in targets, "unexpected uninstall path")
    install = mode == "--install"
    checking = mode in ("--update", "--doctor")
    if install:
        need(os.isatty(3) and sys.stdout.isatty(), "installation needs a terminal")
    if install or checking:
        header, body = render()
        need(len(header) + len(b" 0 0 -->\n") + len(body) + len(end) <= 1536,
             "station facts block exceeds 1536 bytes")
    changes = []
    originals = {}
    notices = []
    for path in paths:
        old = read(path)
        originals[path] = old
        data = old or b""
        found = scan(path, data, install)
        if found:
            before, previous, after, front, created = found
        elif install:
            front = b"1" if data and not data.endswith(b"\n") else b"0"
            created = b"1" if old is None else b"0"
            before = data + (b"\n" if front == b"1" else b"")
            after = b""
        else:
            if checking:
                notices.append(f"{path} missing (not installed)")
            continue
        if checking:
            if previous != body:
                notices.append(f"{path} old")
            continue
        backup(path)
        if install:
            block = header + b" " + front + b" " + created + b" -->\n" + body + end
            new = before + block + after
            print(f"{path} ({'unchanged' if old == new else 'install'})", flush=True)
            if found and previous != body:
                for line in previous.splitlines():
                    if line not in body.splitlines():
                        print("Replacing", repr(line.decode("utf-8", "replace")), flush=True)
            sys.stdout.buffer.write(block)
            sys.stdout.flush()
        else:
            if front == b"1" and not after and before.endswith(b"\n"):
                before = before[:-1]
            new = before + after
            if not new and created == b"1":
                new = None
        if new != old:
            changes.append((path, old, new))
    if checking:
        if notices:
            print("Station facts: " + ", ".join(notices) + (". Run " + command if mode == "--update" else ""))
        return
    if not changes:
        print("Station facts: already current." if install else "Station facts: not installed.")
        return
    if install:
        print("Write these blocks? Type yes: ", end="", flush=True)
        need(os.fdopen(3, "rb").readline() == b"yes\n", "installation cancelled")
        need(render() == (header, body), "station.json changed since it was read")
    if mode == "--uninstall" and args[1] == "1":
        print(f"DRY: would remove station facts from {paths[0]}")
        return
    with ExitStack() as stack:
        folders = [stage(stack, *change) for change in changes]
        for path, old in originals.items():
            unchanged(path, old)
        for folder, change in zip(folders, changes):
            swap(folder, *change)


try:
    main(*sys.argv[1:])
except (OSError, ValueError, RecursionError) as error:
    # Never echo JSON or decoder diagnostics into doctor or update logs.
    reason = str(error) if type(error) is ValueError else "unreadable file or invalid station.json"
    print("Station facts: " + reason, file=sys.stderr)
    sys.exit(1)
PY
