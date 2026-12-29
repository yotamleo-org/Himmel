#!/usr/bin/env python3
"""check-packed-files.py: the one packed form in the tree is a gz with plain text inside.

Runs in the current folder, like the secret scan. A tracked file passes when neither
its name nor its first bytes say "packed", or when both say gz and it is one gz stream
with a bare header (as `gzip -n` writes it) and at most MAX_TEXT_BYTES of text. Every
other packed form it knows is named and refused, and so is a gz whose contents are packed,
start like a program or document, or have a first line over FIRST_LINE_BYTES.

With `--read-text <gitleaks>` it instead gives the text of every tracked file, unpacked
where the file is an accepted gz, to that scanner as streams without file names, and
prints file, line and rule of a find.
The scanner cuts a stream at a blank line, or anywhere when none comes within 25,000 bytes,
so the text goes in as pieces under that size, and each piece overlaps the one before by
at least OVERLAP_BYTES: a value up to that length is whole in one of them.
Each stream ends with a made-up value, and only its find proves that all of it was read.
A file with NUL bytes is read twice, without them (UTF-16 text) and with a space for each,
and counted by its ending.
A refused packed file and a link are not read, only counted.
Of a go.sum line that is exactly module path, version and checksum, the checksum is left out.
A private key block longer than the overlap is a find by itself, no piece would hold it whole.

Exit: 0 every file passes; 1 a file is refused, or with --read-text has a find; 2 the file
list or a file cannot be read, or a stream was not read to its end, or the arguments are
wrong. --read-text refuses no file.
"""
import bisect
import collections
import concurrent.futures
import json
import os
import re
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

STREAM_BYTES = 8 * 1024 * 1024
PIECE_BYTES = 24_000
OVERLAP_BYTES = 10_000
GAP = b"\n" * 8
FOUND = 3
GO_SUM_LINE = re.compile(rb"^([a-z0-9-]+(?:\.[a-z0-9-]+)+(?:/[A-Za-z0-9._~+!-]+)*"
                         rb" v[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.+-]+)?(?:/go\.mod)?) h1:[A-Za-z0-9+/]{43}=$", re.MULTILINE)
PRIVATE_KEY_BLOCK = re.compile(rb"-----BEGIN[ A-Z0-9_-]{0,100}PRIVATE KEY(?: BLOCK)?-----[^-]*-----END")
END_MARK = b"1234567890:" + b"Ab1_-" * 7 + b"\n"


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


def pieces(text):
    """(line, piece) pairs of at most PIECE_BYTES, cut and begun at a line where there is one."""
    at, line = 0, 1
    while len(text) > at + PIECE_BYTES:
        end = text.rfind(b"\n", at + PIECE_BYTES // 2, at + PIECE_BYTES) + 1 or at + PIECE_BYTES
        after = text.rfind(b"\n", at, end - OVERLAP_BYTES) + 1 or end - OVERLAP_BYTES
        yield line, text[at:end]
        line += text.count(b"\n", at, after)
        at = after
    yield line, text[at:]


def finds_in(scanner, files):
    """(path, line, rule) for each find in these (path, text) pairs, read as one stream."""
    parts, starts, sources, line = [GAP], [], [], 1 + len(GAP)
    for path, text in files:
        for first, piece in pieces(text):
            starts.append(line)
            sources.append((path, first))
            parts.append(piece + GAP)
            line += piece.count(b"\n") + len(GAP)
    run = subprocess.run([scanner, "stdin", "--config", ".gitleaks.toml", "--redact", "--no-banner", "--log-level", "error",
                          "--exit-code", str(FOUND), "--report-format", "json", "--report-path", "-"],
                         input=b"".join(parts) + END_MARK, capture_output=True, check=False)
    if run.returncode != FOUND:
        raise ValueError(f"the scanner ended with {run.returncode}")
    finds = [(find["StartLine"], find["RuleID"]) for find in json.loads(run.stdout)]
    if not any(at == line for at, _ in finds):
        raise ValueError("the scanner did not read a stream to its end")
    places = set()
    for at, rule in finds:
        if at < line:
            i = bisect.bisect(starts, at) - 1
            path, first = sources[i]
            places.add((path, first + at - starts[i], rule))
    return sorted(places)


def by_ending(counter):
    return ", ".join(f"{n} {ascii(kind)[1:-1]}" for kind, n in sorted(counter.items())) or "none"


def read_text(scanner, entries):
    streams, size, count, long_keys = [[]], 0, 0, []
    with_nul, other = collections.Counter(), collections.Counter()
    for meta, path in entries:
        if not meta.startswith("100"):
            other["link"] += 1
            continue
        with open(path, "rb") as f:
            data = f.read()
        packed = forms_of_name(path) or form_of_bytes(data)
        if packed and not refusal(path, data):
            data, packed = zlib.decompress(data, 31), None
        ending = os.path.splitext(path)[1] or "no ending"
        if packed:
            other[ending] += 1
            continue
        plain = data.replace(b"\0", b"")
        long_keys += [(path, plain.count(b"\n", 0, key.start()) + 1, "private-key-longer-than-the-overlap")
                      for key in PRIVATE_KEY_BLOCK.finditer(plain) if len(key[0]) > OVERLAP_BYTES]
        if b"\0" in data:
            with_nul[ending] += 1
            bare = data.replace(b"\0", b"")
            streams[-1].append((path, bare))
            size += len(bare)
            data = data.replace(b"\0", b" ")
        else:
            count += 1
        if path.rsplit("/", 1)[-1] == "go.sum":
            data = GO_SUM_LINE.sub(rb"\1", data)
        if size + len(data) > STREAM_BYTES and streams[-1]:
            streams.append([])
            size = 0
        streams[-1].append((path, data))
        size += len(data)
    with concurrent.futures.ThreadPoolExecutor(os.cpu_count()) as pool:
        finds = [find for part in pool.map(lambda files: finds_in(scanner, files), streams) for find in part]
    finds += long_keys
    for path, line, rule in finds:
        print(f"FOUND {path!r} line {line}: {rule}")
    print(f"check-packed-files: {count} text files read in {len(streams)} streams, {len(finds)} finds")
    print("with a NUL byte, read:", by_ending(with_nul))
    print("not text, not read:", by_ending(other))
    return 1 if finds else 0


def main():
    listed = subprocess.run(["git", "ls-files", "-s", "-z"], capture_output=True, check=False)
    entries = [e.split("\t", 1) for e in os.fsdecode(listed.stdout).split("\0") if e]
    if listed.returncode or not entries:
        print("check-packed-files: cannot list the tracked files", file=sys.stderr)
        return 2
    if sys.argv[1:2] == ["--read-text"] and len(sys.argv) == 3:
        try:
            return read_text(sys.argv[2], entries)
        except (OSError, ValueError, TypeError, KeyError) as e:
            print(f"check-packed-files: the text was not read: {e}", file=sys.stderr)
            return 2
    if sys.argv[1:]:
        print("usage: check-packed-files.py [--read-text <gitleaks>]", file=sys.stderr)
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
