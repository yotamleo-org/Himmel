#!/usr/bin/env python3
"""session-shape.py - print the files of a list that have the shape of a recorded session, or that cannot be read.

Usage: session-shape.py <root> <base commit | none> <NUL-separated list> [<folder that holds the copies>]
       session-shape.py --one <path> <file>   prints "clean" when the file is neither
"""

import gzip
import hashlib
import io
import json
import os
import re
import subprocess
import sys
import tarfile
import zipfile
import zlib

WINDOW = 8192
SQLITE = b"SQLite format 3\0"
SEALED = (b"\x28\xb5\x2f\xfd", b"\xfd7zXZ\0", b"BZh", b"7z\xbc\xaf\x27\x1c", b"Rar!\x1a\x07", b"\x04\x22\x4d\x18", b"\x37\x7f\x06\x82",b"\x37\x7f\x06\x83", b"\xd9\xd5\x05\xf9\x20\xa1\x63\xd7",
          *(bytes([first]) + b"\x2a\x4d\x18" for first in range(0x50, 0x60)))
SELF_EXTRACTING = (b"Rar!\x1a\x07", b"7z\xbc\xaf\x27\x1c")
STORE_NAME = re.compile(rb"(?:^|/)(?:state(?:v2|_\d+)?|logs_\d+)\.(?:sqlite3?|db)[^/]*$", re.I)
STORE_TABLE = re.compile(
    rb"CREATE TABLE\s+(?:IF NOT EXISTS\s+)?[\"'`\[]?"
    rb"(?:orchestration_\w+|projection_\w+|threads?|thread_\w+|sessions?|messages?|logs)\b", re.I)
MARKS = re.compile(
    rb'"(?:sessionId|session_id|parentUuid|leafUuid|snapshot|message|role|payload|payload_json|item|itemId|threadId|thread_id|step_index)"')
TOKEN = re.compile(r'"[^"\\]*(?:\\.[^"\\]*)*"|["{}\[\],]', re.S)
RECORD = re.compile(rb'\{ ?"')
JUNK = b"\xef\xbb\xbf \t\r\n"
JSON = json.JSONDecoder(strict=False)
CODEX_ROWS = ("session_meta", "response_item", "event_msg", "turn_context", "compacted")
CODEX_ITEMS = ("item.started", "item.updated", "item.completed")
CLAUDE_STREAM = ("system", "user", "assistant", "result", "stream_event")


def whole(path):
    with open(os.open(path, os.O_RDONLY | os.O_NONBLOCK), "rb") as f:
        return f.read() or b""


def value_at(head):
    text, stack, end, tail = head.decode("utf-8", "replace"), [], 0, ""
    for match in TOKEN.finditer(text):
        token = match.group()
        if token == '"':
            break
        if token in "{[":
            stack.append("}" if token == "{" else "]")
        elif token in "}]" and stack:
            stack.pop()
        elif token != ",":
            continue
        end = match.start() if token == "," else match.end()
        tail = "".join(reversed(stack))
        if not stack:
            break
    try:
        return JSON.decode(text[:end] + tail)
    except (ValueError, RecursionError):
        return None


def claude(row):
    kind, message = row.get("type"), row.get("message")
    if isinstance(row.get("sessionId"), str) and any(k in row for k in ("type", "message", "uuid", "timestamp", "display")):
        return True
    if "session_id" in row and (kind in CLAUDE_STREAM or ("ts" in row and "text" in row)):
        return True
    if ("parentUuid" in row and "isSidechain" in row) or ("leafUuid" in row and kind == "summary"):
        return True
    if kind == "file-history-snapshot" and "snapshot" in row:
        return True
    return isinstance(kind, str) and isinstance(message, dict) and ("role" in message or "content" in message)


def codex(row):
    kind = row.get("type")
    if kind in CODEX_ROWS and isinstance(row.get("payload"), dict):
        return True
    if kind in CODEX_ITEMS and isinstance(row.get("item"), dict) and "type" in row["item"]:
        return True
    return (kind == "thread.started" and "thread_id" in row) or (kind == "message" and "role" in row and "content" in row)


def t3(row):
    if isinstance(row.get("itemId"), str) and ("position" in row or "type" in row):
        return True
    if "payload_json" in row and any(k in row for k in ("thread_id", "turn_item_id", "stream_id", "event_type")):
        return True
    return isinstance(row.get("thread"), dict) and "threadId" in row["thread"] and "items" in row


def antigravity(row):
    return isinstance(row.get("step_index"), (int, float)) and isinstance(row.get("created_at"), str)


def shaped(value):
    rows = value if isinstance(value, list) else [value]
    if isinstance(value, dict) and isinstance(value.get("items"), list):
        rows = rows + value["items"]
    return any(isinstance(row, dict) and (claude(row) or codex(row) or t3(row) or antigravity(row)) for row in rows)


def recorded(head):
    head = head.lstrip(JUNK)
    if head[:1] in (b"{", b"[") and shaped(value_at(head)):
        return True
    return mostly_rows(head.split(b"\n"))


def mostly_rows(lines):
    rows = others = 0
    for line in lines:
        start = RECORD.search(line)
        if start and MARKS.search(line) and shaped(value_at(line[start.start():])):
            rows += 1
        elif line.strip() and not start:
            others += 1
    return rows > 0 and rows >= others


def store(name, head):
    if STORE_NAME.search(name) or STORE_TABLE.search(head.replace(b"\0", b"")):
        return True
    page = int.from_bytes(head[16:18], "big")
    return head[100:101] != b"\r" or page == 1 or page > len(head)


def parts(data):
    found, part, size = [], [], 0
    for line in data.split(b"\n"):
        part.append(line)
        size += len(part[-1]) + 1
        if size >= WINDOW:
            found.append(part)
            part, size = [], 0
    if found:
        found[-1] += part
    return found


def document(data):
    data = data.lstrip(JUNK)
    if data[:1] not in (b"{", b"["):
        return False
    try:
        return shaped(JSON.decode(data.decode("utf-8", "replace").rstrip()))
    except (ValueError, RecursionError):
        return False


def tar(data):
    try:
        tarfile.TarInfo.frombuf(data[:512], "utf-8", "surrogateescape")
    except tarfile.HeaderError:
        return False
    return True


def holds(name, data):
    if data.startswith(b"\x1f\x8b"):
        return holds(name, gzip.decompress(data))
    if any(mark in data for mark in SELF_EXTRACTING):
        return True
    if tar(data):
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:", ignore_zeros=True) as packed:
            return any(holds(os.fsencode(m.name), packed.extractfile(m).read()) for m in packed if m.isfile())
    zipped = data.startswith(b"PK\x03\x04")
    if not data.startswith(SQLITE) and (zipped or zipfile.is_zipfile(io.BytesIO(data))):
        with zipfile.ZipFile(io.BytesIO(data)) as packed:
            found = any(holds(os.fsencode(f.filename), packed.read(f)) for f in packed.infolist())
        if found or zipped:
            return found
    if data.startswith(SEALED):
        return True
    if data.startswith(SQLITE):
        return store(name, data[:WINDOW])
    if data.startswith((b"\xff\xfe", b"\xfe\xff")):
        data = data.decode("utf-16", "ignore").encode("utf-8", "ignore")
    if MARKS.search(data) is None:
        return False
    return recorded(data[:WINDOW]) or any(mostly_rows(part) for part in parts(data)) or document(data)


def suspect(name, read):
    try:
        return holds(name, read())
    except (OSError, EOFError, ValueError, RuntimeError, zlib.error, zipfile.BadZipFile, tarfile.TarError):
        return True


def session(name, path):
    return suspect(name, lambda: whole(path))


def committed(base):
    if base == b"none":
        return {}
    out = subprocess.run(["git", "ls-tree", "-r", "-z", base], capture_output=True, check=True).stdout
    rows = (row.split(b"\t", 1) for row in out.split(b"\0") if row)
    return {name: meta.split()[2].decode() for meta, name in rows}


def unchanged(path, name, blobs):
    if os.path.islink(path):
        name = os.path.relpath(os.path.realpath(path), os.path.realpath(b"."))
    if name not in blobs:
        return False
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError:
        return False
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest() == blobs[name]


def main(root, base, listing, copies=None):
    with open(listing, "rb") as f:
        names = [n[2:] if n.startswith(b"./") else n for n in f.read().split(b"\0") if n]
    copies = os.path.abspath(copies) if copies else None
    os.chdir(root)
    hits = []
    for name in names:
        path = os.path.join(copies, name) if copies else name
        if copies and os.path.islink(path):
            path = name
        if session(name, path):
            hits.append((name, path))
    blobs = committed(base) if hits else {}
    left = [name for name, path in hits if not unchanged(path, name, blobs)]
    sys.stdout.buffer.write(b"".join(name + b"\0" for name in left))


if __name__ == "__main__":
    args = [os.fsencode(a) for a in sys.argv[1:]]
    if args[:1] == [b"--one"]:
        if not session(*args[1:]):
            print("clean")
    else:
        main(*args)
