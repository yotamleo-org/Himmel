#!/usr/bin/env python3
"""check-packed-files.py: the one packed form in the tree is a gz with plain text inside.

Runs in the current folder, like the secret scan. A tracked file passes when neither
its name nor its first bytes say "packed", or when both say gz and it is one gz stream
with a bare header (as `gzip -n` writes it) and at most MAX_TEXT_BYTES of text. Every
other packed form it knows is named and refused, and so is a gz whose contents are packed,
start like a program or document, or have a first line over FIRST_LINE_BYTES.

Exit: 0 every file passes; 1 a file is refused; 2 the file list cannot be read.
"""
import os
import subprocess
import sys
import zlib

MAX_TEXT_BYTES = 64 * 1024 * 1024

# https://github.com/mholt/archives matches archive names by format.
ANYWHERE_IN_NAME = {".7z": "7z", ".br": "br", ".bz2": "bz2", ".gz": "gz", ".lz4": "lz4", ".rar": "rar", ".s2": "sz",
                    ".sz": "sz", ".tar": "tar", ".xz": "xz", ".zip": "zip", ".zst": "zst", ".zz": "zz"}
AT_END_OF_NAME = {".lz": "lz", ".mz": "mz"}

PACKED_STARTS = (("gz", b"\x1f\x8b"), ("bz2", b"BZh"), ("xz", b"\xfd7zXZ\0"),
                 ("7z", b"7z\xbc\xaf\x27\x1c"), ("rar", b"Rar!\x1a\x07"), ("zst", b"\x28\xb5\x2f\xfd"),
                 ("lz4", b"\x04\x22\x4d\x18"), ("lz", b"LZIP"), ("sz", b"\xff\x06\0\0sNaPpY"), ("mz", b"\xff\x06\0\0MinLz"),
                 ("ar", b"!<arch>"), ("cab", b"MSCF"), ("cab", b"ISc("), ("crx", b"Cr24"), ("rpm", b"\xed\xab\xee\xdb"),
                 ("Z", b"\x1f\x9d"), ("Z", b"\x1f\xa0"),
                 *(("zip", b"PK" + bytes((a, b))) for a in (3, 5, 7) for b in (4, 6, 8)))
TAR_MAGIC, TAR_MAGIC_AT = b"ustar", 257
HEAD = 512

# https://github.com/h2non/filetype distinguishes application headers even in UTF-8 data.
PROGRAM_STARTS = (b"%PDF", b"MZ", b"CWS", b"FWS", b"{\\rtf", b"%!", b"SQLi", b"NES\x1a", b"\x7fELF", b"dex\n", b"dey\n")
MARKS_INSIDE = ((128, b"DICM"), (32769, b"CD001"))
# https://github.com/gitleaks/gitleaks/blob/master/sources/common.go sets maxPeekSize.
FIRST_LINE_BYTES = 25_000


def forms_of_name(name):
    base = name.rsplit("/", 1)[-1].lower()
    return ({form for end, form in ANYWHERE_IN_NAME.items() if end in base}
            | {form for end, form in AT_END_OF_NAME.items() if base.endswith(end)})


def has_tar_sum(data):
    """The first 512 bytes carry their own sum in octal, counted with spaces in its place."""
    head, field = data[:512], data[148:156].strip(b" \0")
    if len(head) < 512 or not field or field.strip(b"01234567"):
        return False
    rest = head[:148] + b" " * 8 + head[156:]
    return int(field, 8) in (sum(rest), sum(b - 256 if b > 127 else b for b in rest))


def form_of_bytes(data):
    for form, start in PACKED_STARTS:
        if data.startswith(start):
            return form
    return "tar" if data.startswith(TAR_MAGIC, TAR_MAGIC_AT) or has_tar_sum(data) else None


def is_plain_text(data):
    if data.startswith(PROGRAM_STARTS) or any(data.startswith(mark, at) for at, mark in MARKS_INSIDE):
        return False
    try:
        data.decode("utf-8")
    except UnicodeDecodeError:
        return False
    return b"\0" not in data


def refusal(name, data):
    """Why this file is refused, or None."""
    named, form = forms_of_name(name), form_of_bytes(data)
    if not named and not form:
        return None
    if not named:
        return f"its contents are packed ({form}), its name does not say so"
    if named != {"gz"}:
        return f"its name says {' + '.join(sorted(named))}, only gz is accepted"
    if form != "gz":
        return "its name says gz, its contents are not"
    if data[3:4] != b"\0":
        return "its gz header holds more than it needs, pack it with gzip -n"
    stream = zlib.decompressobj(31)
    try:
        text = stream.decompress(data, MAX_TEXT_BYTES)
    except zlib.error as e:
        return f"it does not unpack: {e}"
    if not stream.eof or stream.unused_data:
        return f"it is cut off, has more data after its end, or holds over {MAX_TEXT_BYTES} bytes"
    if form_of_bytes(text):
        return f"its contents are packed again ({form_of_bytes(text)})"
    if not is_plain_text(text):
        return "its contents are not plain text"
    if len(text) > FIRST_LINE_BYTES and b"\n" not in text[:FIRST_LINE_BYTES]:
        return f"the first line of its contents is over {FIRST_LINE_BYTES} bytes long"
    return None


def main():
    listed = subprocess.run(["git", "ls-files", "-s", "-z"], capture_output=True, check=False)
    entries = [e.split("\t", 1) for e in os.fsdecode(listed.stdout).split("\0") if e]
    if listed.returncode or not entries:
        print("check-packed-files: cannot list the tracked files", file=sys.stderr)
        return 2
    regular = [path for meta, path in entries if meta.startswith("100")]
    packed, refused = 0, 0
    for path in regular:
        with open(path, "rb") as f:
            data = f.read(HEAD)
            named, form = forms_of_name(path), form_of_bytes(data)
            if not named and not form:
                continue
            if named == {"gz"} and form == "gz" and data[3:4] == b"\0":
                data += f.read()
        packed += 1
        why = refusal(path, data)
        if why:
            refused += 1
            print(f"REFUSED {path!r}: {why}")
    print(f"check-packed-files: {len(regular)} files, {packed} packed, {refused} refused")
    if refused:
        print("Commit the plain file, or pack its text with gzip -n under a name that ends in .gz.")
        print("A name counts as packed when it holds one of these anywhere:", *ANYWHERE_IN_NAME, "or ends in", *AT_END_OF_NAME)
    return 1 if refused else 0


if __name__ == "__main__":
    sys.exit(main())
