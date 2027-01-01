#!/usr/bin/python3 -I
"""Print the paths a qmd collection would index, by its index.yml rules.

  qmd-collection-files.py --config <index.yml> <collection> [<path>...]

Each <path> is relative to the collection's root. A path is printed when
`qmd update` would index it: it matches the collection's `pattern`, matches
none of its `ignore` globs, has no dot-segment, and sits under none of
node_modules, .git, .cache, vendor, dist or build (the fork's
reindexCollectionIn, src/store.ts). Legacy collections use a pure relative predicate, so deleted paths still
print. Curated membership also checks the filesystem; the sampler can
request pure deleted-path bookkeeping explicitly.

The reader knows only the shape qmd writes: a top-level `collections:` map of
collections with `path`, `pattern` (one double-quoted glob),
`ignore` (a list of double-quoted globs), and optional curated membership
and prefix lists. Globs may use `*` (stops at `/`),
`**` (a whole segment, crosses `/`) and `{a,b}`. Any other shape, glob syntax
or path form exits 2, so a changed format fails loud instead of guessing.
"""

import os
import stat
from pathlib import Path
import re
import sys

EXCLUDED_DIRS = frozenset(("node_modules", ".git", ".cache", "vendor", "dist", "build"))
QUOTED = re.compile(r'"([^"\\]*)"')
NAME = re.compile(r"[A-Za-z0-9._-]+")


class Refused(Exception):
    pass


def read_rules(config, collection):
    try:
        with open(config, encoding="utf-8") as fh:
            lines = fh.read().split("\n")
    except OSError as err:
        raise Refused(f"cannot read {config}: {err.strerror}") from err
    except ValueError as exc:
        raise Refused(f"{config}: not UTF-8 text") from exc
    in_collections = False
    current = None
    seen = set()
    pattern = None
    ignore = None
    in_ignore = None
    root = mode = None
    prefixes = {}
    for num, line in enumerate(lines, 1):
        where = f"{config}:{num}"
        if not line.strip() or line.lstrip(" ").startswith("#"):
            continue
        if "\t" in line or "\r" in line:
            raise Refused(f"{where}: tab or carriage return")
        body = line.lstrip(" ")
        indent = len(line) - len(body)
        if indent == 0:
            in_collections = body == "collections:"
            current = None
            in_ignore = None
            continue
        if not in_collections:
            continue
        if indent == 2:
            name = body[:-1] if body.endswith(":") else ""
            if not NAME.fullmatch(name):
                raise Refused(f"{where}: expected a collection name")
            if name in seen:
                raise Refused(f"{where}: collection {name} defined twice")
            seen.add(name)
            current = name
            in_ignore = None
            continue
        if current != collection:
            continue
        if indent == 4:
            key, sep, value = body.partition(":")
            value = value.strip()
            in_ignore = None
            if not sep:
                raise Refused(f"{where}: expected key: value")
            if key == "path" and root is None:
                root = value.strip('"').strip("'")
                continue
            if key == "membership_mode" and mode is None:
                mode = value.strip('"').strip("'")
                if mode != "luna-curated" or collection != "luna":
                    raise Refused(f"{where}: unsupported membership mode {mode!r}")
                continue
            if key in ("curated_allow_prefixes", "curated_deny_prefixes") and key not in prefixes and not value:
                prefixes[key] = []
                in_ignore = prefixes[key]
                continue
            if key == "pattern" and pattern is None:
                match = QUOTED.fullmatch(value)
                if not match:
                    raise Refused(f"{where}: pattern must be one double-quoted glob")
                pattern = match.group(1)
                continue
            if key == "ignore" and ignore is None and value == "":
                ignore = []
                in_ignore = ignore
                continue
            raise Refused(f"{where}: unexpected key {key!r} in collection {collection}")
        if indent == 6 and in_ignore is not None and body.startswith("- "):
            match = QUOTED.fullmatch(body[2:].strip())
            if match:
                in_ignore.append(match.group(1))
            elif in_ignore is not ignore and re.fullmatch(r"[A-Za-z0-9._/-]+/", body[2:].strip()):
                in_ignore.append(body[2:].strip())
            else:
                raise Refused(f"{where}: expected one literal prefix or double-quoted ignore glob")
            continue
        raise Refused(f"{where}: unexpected line in collection {collection}")
    if collection not in seen:
        raise Refused(f"{config}: no collection {collection}")
    if pattern is None:
        raise Refused(f"{config}: collection {collection} has no pattern")
    if mode:
        if set(prefixes) != {"curated_allow_prefixes", "curated_deny_prefixes"} or not all(prefixes.values()):
            raise Refused(f"{config}: curated mode needs nonempty allow and deny prefixes")
        for entries in prefixes.values():
            for prefix in entries:
                if not prefix.endswith("/"):
                    raise Refused(f"{config}: prefix must end in /")
                check_path(prefix[:-1])
                if not re.fullmatch(r"handovers/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/specs/(?:[A-Za-z0-9._-]+/)*", prefix):
                    raise Refused(f"{config}: invalid curated prefix {prefix!r}")
        return Rules(pattern, ignore or [], root, prefixes)
    if prefixes:
        raise Refused(f"{config}: curated prefixes require luna-curated mode")
    return Rules(pattern, ignore or [], root, None)


def expand_braces(glob):
    start = glob.find("{")
    if start < 0:
        if "}" in glob or "," in glob:
            raise Refused(f"glob {glob!r}: a comma or brace outside {{a,b}}")
        return [glob]
    depth = 0
    cuts = []
    for i in range(start, len(glob)):
        ch = glob[i]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                break
        elif ch == "," and depth == 1:
            cuts.append(i)
    else:
        raise Refused(f"glob {glob!r}: unclosed brace")
    if not cuts:
        raise Refused(f"glob {glob!r}: a brace without a comma")
    head, tail = glob[:start], glob[i + 1:]
    if "}" in head or "," in head:
        raise Refused(f"glob {glob!r}: a comma or brace outside {{a,b}}")
    bounds = [start] + cuts + [i]
    out = []
    for lo, hi in zip(bounds, bounds[1:]):
        out.extend(expand_braces(head + glob[lo + 1:hi] + tail))
    return out


def glob_regex(glob):
    alternatives = []
    for alt in expand_braces(glob):
        if any(ch in alt for ch in "?[]()!\\"):
            raise Refused(f"glob {glob!r}: syntax beyond * ** {{a,b}}")
        segments = alt.split("/")
        if any(seg in ("", ".", "..") for seg in segments):
            raise Refused(f"glob {glob!r}: an empty, . or .. segment")
        parts = []
        for i, seg in enumerate(segments):
            last = i == len(segments) - 1
            if seg == "**":
                parts.append(".+" if last else "(?:[^/]+/)*")
                continue
            if "**" in seg:
                raise Refused(f"glob {glob!r}: ** must be a whole segment")
            if seg == "*":
                parts.append("[^/]+")
            else:
                parts.append("[^/]*".join(re.escape(piece) for piece in seg.split("*")))
            if not last:
                parts.append("/")
        alternatives.append("".join(parts))
    return re.compile("|".join(f"(?:{alt})" for alt in alternatives))


def check_path(path):
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in path):
        raise Refused(f"path {path!r}: a control character")
    segments = path.split("/")
    if any(seg in ("", ".", "..") for seg in segments):
        raise Refused(f"path {path!r}: not a normalised relative path")
    return segments


def indexed(path, include, excludes):
    segments = check_path(path)
    if any(seg.startswith(".") for seg in segments):
        return False
    if any(seg in EXCLUDED_DIRS for seg in segments[:-1]):
        return False
    if not include.fullmatch(path):
        return False
    return not any(rx.fullmatch(path) for rx in excludes)


class Rules:
    def __init__(self, pattern, ignore, root, prefixes):
        self.include = glob_regex(pattern)
        self.excludes = [glob_regex(glob) for glob in ignore]
        self.prefixes = prefixes
        self.config_root = root
        self.root = None
        if prefixes is not None:
            self.root = canonical_root(root)

    def admits(self, path, *, deleted=False, historical=False):
        if not indexed(path, self.include, self.excludes):
            return False
        if self.prefixes is None:
            return True
        if not path.endswith(".md") or "\\" in path:
            return False
        segments = check_path(path)
        if any(path.startswith(p) for p in self.prefixes["curated_deny_prefixes"]):
            return False
        if not any(path.startswith(p) for p in self.prefixes["curated_allow_prefixes"]):
            if {"handovers", "sessions"}.intersection(segments[:-1]):
                return False
        if historical:
            return True
        current = self.root
        for i, segment in enumerate(segments):
            current = current / segment
            try:
                mode = current.lstat().st_mode
            except FileNotFoundError:
                return deleted
            except OSError as err:
                raise Refused(f"cannot inspect {current}: {err}") from err
            if not (stat.S_ISREG(mode) if i == len(segments) - 1 else stat.S_ISDIR(mode)):
                return False
        return True

    def directory_admitted(self, path):
        if any(path.startswith(prefix) for prefix in self.prefixes["curated_deny_prefixes"]):
            return False
        if {"handovers", "sessions"}.intersection(path.rstrip("/").split("/")):
            return any(path.startswith(prefix) or prefix.startswith(path)
                       for prefix in self.prefixes["curated_allow_prefixes"])
        return True

    def files(self):
        if self.root is None:
            raise Refused("--scan requires curated mode")
        for directory, dirs, files in os.walk(self.root, followlinks=False, onerror=scan_error):
            dirs[:] = [d for d in dirs if not d.startswith(".") and d not in EXCLUDED_DIRS
                       and not (Path(directory) / d).is_symlink()
                       and self.directory_admitted((Path(directory) / d).relative_to(self.root).as_posix() + "/")]
            for file in files:
                path = (Path(directory) / file).relative_to(self.root).as_posix()
                if self.admits(path):
                    yield path


def scan_error(err):
    raise Refused(f"cannot scan vault: {err}")


def canonical_root(root):
    try:
        if not root:
            raise ValueError("missing path")
        path = Path(root).expanduser().resolve(strict=True)
        if not path.is_dir() or not os.access(path, os.R_OK | os.X_OK):
            raise ValueError("not a readable directory")
        return path
    except (OSError, RuntimeError, ValueError) as err:
        raise Refused(f"cannot read curated vault root {root!r}: {err}") from err


def configured_collections(content, config):
    section = re.search(r"^collections:\s*\n(.*?)(?=^[^ #\n]|\Z)", content, re.M | re.S)
    if not section:
        raise Refused(f"{config}: missing collections section")
    return re.findall(r"^  ([A-Za-z0-9._-]+):\s*$", section.group(1), re.M)


def curated_count(config, ref):
    try:
        with open(config, encoding="utf-8") as fh:
            content = fh.read()
    except OSError as err:
        raise Refused(f"cannot read {config}: {err}") from err
    if not re.search(r"^    (?:membership_mode|curated_allow_prefixes|curated_deny_prefixes):", content, re.M):
        return -1
    rules = read_rules(config, "luna")
    if rules.prefixes is None:
        raise Refused(f"{config}: curated metadata without curated luna mode")
    try:
        cutoff = (int(ref[1:]) * 1_000_000_000 if ref.startswith("@")
                  else os.stat(ref).st_mtime_ns if ref else -1)
        count = sum((rules.root / path).stat().st_mtime_ns > cutoff for path in rules.files())
        for name in configured_collections(content, config):
            if name in ("luna", "luna-archive"):
                continue
            other = read_rules(config, name)
            root = canonical_root(other.config_root)
            for directory, dirs, files in os.walk(root, followlinks=False, onerror=scan_error):
                dirs[:] = [d for d in dirs if not d.startswith(".") and d not in EXCLUDED_DIRS
                           and not (Path(directory) / d).is_symlink()]
                for file in files:
                    absolute = Path(directory) / file
                    if absolute.is_file() and not absolute.is_symlink() and other.admits(absolute.relative_to(root).as_posix()):
                        count += absolute.stat().st_mtime_ns > cutoff
        return count
    except OSError as err:
        raise Refused(f"cannot scan curated vault: {err}") from err


def compare_active(config, collection, lines):
    rules = read_rules(config, collection)
    expected = set(rules.files())
    actual = set()
    for line in lines:
        line = line.rstrip("\n")
        if line == f"No files found in collection: {collection}":
            continue
        _, sep, path = line.partition(f"qmd://{collection}/")
        if not sep or not path:
            raise Refused("unrecognized qmd ls output; cannot verify active paths")
        actual.add(path)
    try:
        with open(config, encoding="utf-8") as fh:
            others = set(configured_collections(fh.read(), config)) - {collection, "luna-archive"}
    except OSError as err:
        raise Refused(f"cannot read {config}: {err}") from err
    return int(actual != expected or bool(others))


def main(argv):
    try:
        if len(argv) == 3 and argv[0] == "--compare-active":
            return compare_active(argv[1], argv[2], sys.stdin)
        if len(argv) >= 2 and argv[0] == "--curated-count":
            print(curated_count(argv[1], argv[2] if len(argv) == 3 else ""))
            return 0
        if len(argv) < 3 or argv[0] != "--config":
            raise Refused("usage: qmd-collection-files.py --config <index.yml> <collection> [--root|--scan|<path>...]")
        config, collection, paths = argv[1], argv[2], argv[3:]
        rules = read_rules(config, collection)
        if paths == ["--root"]:
            if not rules.config_root:
                raise Refused(f"{config}: collection {collection} has no path")
            keep = [str(Path(rules.config_root).expanduser())]
        elif paths == ["--scan"]:
            keep = list(rules.files())
        else:
            deleted = paths[:1] == ["--deleted"]
            if deleted:
                paths = paths[1:]
            keep = [path for path in paths if rules.admits(path, deleted=deleted)]
    except Refused as err:
        print(f"ERR qmd-collection-files: {err}", file=sys.stderr)
        return 2
    for path in keep:
        print(path)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
