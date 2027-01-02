#!/usr/bin/env python3
"""Tell of a security fault that the maker of something Himmel carries has published.

Usage: maker-advisories.py [repo-root]           (default: this checkout)
       maker-advisories.py --carried <owner/repo>    print what we carry of one maker
Asks GitHub for the published advisories of every maker named in scripts/upstreams.json,
scripts/plugin-upstreams.json, the marketplace, and the VENDORED.md and UPSTREAM_PIN files.
Keeps ONE issue open with the faults that reach our version, and closes it when none is left.
A fault the open issue does not name yet gets a fresh issue and the old one is closed:
the chief hears of new issues, not of a changed text.
A fault repaired in an older version than ours is no alert. One that does not reach what we
carry gets a row in scripts/upstreams/advisory-reads.json: the advisory, the reason and, as
"carried", the list that --carried prints. The row counts only while that list is the same.
Variables: GH_TOKEN (issues:write), DRY_RUN=1 (print the writing gh commands instead of running them).
Exit: 0 done, 1 a maker could not be asked, a carried folder names none, or GitHub refused a write, 2 our own lists cannot be read.
"""

import json
import os
import re
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

LABEL = "maker-security"
TITLE = "A maker published a security fault in something Himmel carries"
PER_PAGE = 100
READS = "scripts/upstreams/advisory-reads.json"
REPO = r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?"
MAKER = re.compile(
    rf"(?:upstream_repo[:=]\s*|Source:\s*`|Upstream:\*\*\s*`|vendored_from=)"
    rf"(?:https://github\.com/)?({REPO})(?:\.git)?(?=[\s`@])"
)
COMMIT = re.compile(r"\b[0-9a-f]{40}\b")
ADVISORY = re.compile(r"GHSA(?:-[a-z0-9]{4}){3}")
BOUND = re.compile(r"(<=|>=|<|>|=)\s*v?(\d+(?:\.\d+)*)(?:[\s,]+|$)")
REPAIRED = re.compile(r"\s*(?:>=\s*)?v?(\d+(?:\.\d+)+)(?: \[Beta\])?(?: and above)?\s*")
LINK = re.compile(r"\| https://github\.com/\S+/security/advisories/(GHSA(?:-[a-z0-9]{4}){3}) \|")
ONE = re.compile(r"(?:[A-Za-z-]*v)?(\d+(?:\.\d+)+)")


def gh(*words):
    return subprocess.run(["gh", *words], capture_output=True, text=True, check=False)


def plain(text):
    return re.sub(r"[^A-Za-z0-9 ._/<>=,;-]", "", str(text))[:100]


def number(pin):
    found = ONE.fullmatch(pin)
    return tuple(int(part) for part in found[1].split(".")) if found else None


def repaired(version, text):
    """True when the maker names one repaired version and ours is not below it."""
    found = REPAIRED.fullmatch(text)
    fixed = tuple(int(part) for part in found[1].split(".")) if found else ()
    return bool(fixed) and (version[0] >= 2000) == (fixed[0] >= 2000) and version >= fixed


def in_range(version, text):
    """True or False, or None when the two cannot be compared (a date like 2026.9.24 against 0.23.4 as well)."""
    text = text.strip()
    if number(text):
        text = f"= {text}"
    bounds = list(BOUND.finditer(text))
    if not text or "".join(bound[0] for bound in bounds) != text:
        return None
    for sign, limit in (bound.groups() for bound in bounds):
        other = tuple(int(part) for part in limit.split("."))
        if (version[0] >= 2000) != (other[0] >= 2000):
            return None
        size = max(len(version), len(other))
        mine, theirs = (v + (0,) * (size - len(v)) for v in (version, other))
        order = (mine > theirs) - (mine < theirs)
        if order not in {"<": (-1,), "<=": (-1, 0), ">": (1,), ">=": (0, 1), "=": (0,)}[sign]:
            return False
    return True


def reaches(version, vulnerability):
    hit = in_range(version, vulnerability.get("vulnerable_version_range") or "")
    return False if hit is None and repaired(version, vulnerability.get("patched_versions") or "") else hit


def github_repo(url):
    return re.sub(r"^https://github\.com/|\.git$", "", url)


def carried(root):
    """Every (maker, pin) with the names we carry it under, what we carry of each maker, and the folders that name none."""
    found, parts, silent = {}, {}, []

    def add(name, maker, pin, pieces=None):
        found.setdefault((maker, pin or ""), set()).add(name)
        parts.setdefault(maker, set()).update(pieces or [name])

    for row in json.loads((root / "scripts/upstreams.json").read_text())["entries"]:
        pin = row.get("pinned_commit") or row.get("synced_base")
        if "installed_pin" in row:
            before, after = row["installed_pin"]["template"].split("{version}")
            text = (root / row["installed_pin"]["file"]).read_text()
            pin = re.search(re.escape(before) + r"([^\s\"]+)" + re.escape(after), text)[1]
        add(row["name"], row["tracked_repo"], pin)
    for name, row in json.loads((root / "scripts/plugin-upstreams.json").read_text()).items():
        if isinstance(row, dict):
            add(name, row["upstream_repo"], row.get("synced_base") or row.get("ref"))
    market = json.loads((root / "marketplace/.claude-plugin/marketplace.json").read_text())
    for plugin in market["plugins"]:
        source = plugin["source"]
        if isinstance(source, dict):
            add(
                plugin["name"],
                github_repo(source.get("url") or source["repo"]),
                source.get("sha") or source.get("ref"),
                [(plugin["name"], source.get("path", ""), source.get("sha") or source.get("ref") or "HEAD")],
            )
    listed = subprocess.run(
        ["git", "-C", root, "ls-files"], capture_output=True, text=True, check=True,
    ).stdout.splitlines()
    for path in listed:
        if not path.endswith(("VENDORED.md", "UPSTREAM_PIN")):
            continue
        folder = str(Path(path).parent)
        text = (root / path).read_text()
        makers = list(MAKER.finditer(text))
        if not makers:
            silent.append(f"{path}: names no maker")
        for maker in makers:
            rest = text[maker.end():]
            commit = COMMIT.search(rest)
            version = re.match(r"@(\d[\w.+-]*)", rest) or re.search(r"(?m)^version=(\S+)", text)
            pin = version[1] if version else commit[0] if commit else ""
            add(folder, maker[1], pin, [file for file in listed if file.startswith(f"{folder}/")])
    return found, parts, silent


def ask(path):
    """The pages of GitHub's answer, or None. A maker can refuse a workflow's token and still answer without one."""
    for _ in range(3):
        answer = gh("api", "--paginate", "--slurp", path)
        if answer.returncode == 0:
            return json.loads(answer.stdout)
    status = re.search(r"HTTP \d{3}", answer.stderr)
    print(f"maker-advisories: asking again without a token, {path}: {status[0] if status else 'no status'}", file=sys.stderr)
    answer = subprocess.run(
        ["curl", "--disable", "-sS", "--fail", "--max-time", "30", f"https://api.github.com/{path}"],
        capture_output=True, text=True, check=False,
    )
    page = json.loads(answer.stdout) if answer.returncode == 0 else None
    return None if page is None or len(page) == PER_PAGE else [page]


def published(maker):
    """The maker's published advisories, or None when GitHub gave no usable answer."""
    try:
        pages = ask(f"repos/{maker}/security-advisories?state=published&per_page={PER_PAGE}")
        rows = [row for page in pages for row in page]
        return [r for r in rows if r["state"] == "published" and not r.get("withdrawn_at")]
    except (ValueError, TypeError, KeyError):
        return None


def commit_date(maker, commit):
    try:
        return ask(f"repos/{maker}/commits/{commit}")[0]["commit"]["committer"]["date"]
    except (ValueError, TypeError, KeyError):
        return ""


def files(maker, parts):
    """What we carry of one maker, file by file, or None when GitHub does not list a folder of it."""
    listed = {part for part in parts if isinstance(part, str)}
    for name, path, ref in parts - listed:
        try:
            tree = ask(f"repos/{maker}/git/trees/{ref}{':' + path if path else ''}?recursive=1")[0]
            if tree["truncated"]:
                return None
            listed |= {f"{name}: {path}/{file['path']}" for file in tree["tree"] if file["type"] != "tree"}
        except (ValueError, TypeError, KeyError):
            return None
    return sorted(listed)


def look(item):
    """The faults of one maker that reach our pin, and what could not be checked."""
    (maker, pin), names = item
    name = ", ".join(sorted(names))
    rows = published(maker)
    if rows is None:
        return [], [f"{name} ({maker}): GitHub gave no usable answer"]
    version = number(pin)
    dated = bool(rows and COMMIT.fullmatch(pin))
    since = commit_date(maker, pin) if dated else ""
    if dated and not since:
        return [], [f"{name} ({maker}): the date of our commit cannot be read"]
    faults = []
    for row in rows:
        ranges = [v.get("vulnerable_version_range") or "" for v in row.get("vulnerabilities") or []]
        reach = [reaches(version, v) for v in row.get("vulnerabilities") or []] if version else []
        if version and ranges and not any(hit is not False for hit in reach):
            continue
        if dated and row["published_at"] < since:
            continue
        if not ADVISORY.fullmatch(row["ghsa_id"]):
            return [], [f"{name} ({maker}): an advisory without a number"]
        fixed = [v.get("patched_versions") or "none yet" for v in row.get("vulnerabilities") or []]
        faults.append({
            "advisory": row["ghsa_id"],
            "maker": maker,
            "line": " | ".join([
                name,
                plain(row.get("severity") or "unknown"),
                f"https://github.com/{maker}/security/advisories/{row['ghsa_id']}",
                pin[:10] if dated else plain(pin) or "not recorded",
                f"`{plain('; '.join(ranges)) or 'not said'}`",
                f"`{plain('; '.join(fixed)) or 'not said'}`",
                "yes" if any(reach) else "please read",
            ]),
        })
    return faults, []


def write(*words):
    if os.environ.get("DRY_RUN") == "1":
        print("DRY: gh " + " ".join(words))
        return True
    answer = gh(*words)
    if answer.returncode:
        print(f"maker-advisories: gh {words[0]} {words[1]} failed: {answer.stderr.strip()}", file=sys.stderr)
    return answer.returncode == 0


def place(line):
    return line.split(" | ")[0], LINK.search(line)[1]


def unchecked(line, failed):
    """True when this run could not look at the maker or the folder of an old line."""
    names = line.split(" | ")[0].split(", ")
    maker = line.split("https://github.com/")[1].split("/security/")[0]
    return any(f" ({maker}): " in text or text.startswith(tuple(f"{name}/" for name in names)) for text in failed)


def keep_issue(lines, failed):
    asked = gh("issue", "list", "--app", "github-actions", "--label", LABEL, "--state", "open",
               "--limit", "1", "--json", "number,body")
    if asked.returncode:
        print("maker-advisories: cannot read the open issue; nothing is written", file=sys.stderr)
        return False
    is_open = json.loads(asked.stdout)
    issue = str(is_open[0]["number"]) if is_open else ""
    if not lines:
        if issue and not failed:
            return write("issue", "close", issue, "--comment", "No published fault reaches what we carry any more.")
        return True
    before = is_open[0]["body"].replace("\r\n", "\n").strip() if issue else ""
    told = [line[2:-2] for line in before.split("\n") if LINK.search(line)]
    here = {place(line) for line in lines}
    lines = lines + [line for line in told if place(line) not in here and unchecked(line, failed)]
    body = "\n".join([
        "| What | Severity | Advisory | We carry | Affected | First fixed | Reaches us |",
        "|---|---|---|---|---|---|---|",
        *(f"| {line} |" for line in lines),
        "",
        *(f"Not checked: {line}\n" for line in failed),
        "To repair: take the fixed version. If a fault does not reach what we carry, add a row with its "
        f"number, the reason and what we carry of that maker to `{READS}`. \"Please read\": our pin is a commit older than the advisory, "
        "or our version and the range cannot be compared. The nightly fork-drift run keeps this issue current and closes it.",
    ])
    if before == body:
        return True
    if issue and {place(line)[1] for line in lines} <= {place(line)[1] for line in told}:
        return write("issue", "edit", issue, "--body", body)
    made = write("label", "create", LABEL, "--color", "B60205", "--force",
                 "--description", "A maker published a security fault in something Himmel carries")
    made = made and write("issue", "create", "--title", TITLE, "--label", LABEL, "--body", body)
    if made and issue:
        return write("issue", "close", issue, "--comment", "A new fault came in. The newer issue holds the whole list.")
    return made


def main():
    if sys.argv[1:] in (["-h"], ["--help"], ["--carried"]):
        print(__doc__.strip())
        return 0
    only = sys.argv[2] if sys.argv[1:2] == ["--carried"] else ""
    root = Path(sys.argv[1] if len(sys.argv) > 1 and not only else Path(__file__).parents[2]).resolve()
    try:
        pins, parts, silent = carried(root)
        if only:
            listed = files(only, parts[only])
            print(json.dumps(listed, indent=2))
            return 0 if listed else 1
        read = {row["advisory"]: row for row in json.loads((root / READS).read_text())["reads"]}
        if not all(row["reason"].strip() and row["carried"] for row in read.values()):
            raise ValueError("a row without a reason or without what we carry")
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as fault:
        print(f"maker-advisories: our own lists cannot be read: {fault!r}", file=sys.stderr)
        return 2
    lines, failed, now = [], silent, {}
    with ThreadPoolExecutor(8) as pool:
        for faults, no_answer in pool.map(look, sorted(pins.items(), key=lambda item: item[0])):
            for fault in faults:
                row, maker = read.get(fault["advisory"]), fault["maker"]
                if row and maker not in now:
                    now[maker] = files(maker, parts[maker])
                    if now[maker] is None:
                        failed.append(f"{maker}: GitHub does not list the files we carry")
                if row and now[maker] == sorted(row["carried"]):
                    print(f"read before: {fault['advisory']}: {row['reason']}")
                    continue
                if row:
                    print(f"read before, but that list is not what we carry now: {fault['advisory']}")
                lines.append(fault["line"])
            failed += no_answer
    print(f"{len({maker for maker, _ in pins})} makers asked, {len(lines)} published fault(s) reach us")
    for line in lines:
        print(f"FAULT: {line}")
    for line in failed:
        print(f"not checked: {line}")
    wrote = keep_issue(lines, failed)
    return 0 if wrote and not failed else 1


if __name__ == "__main__":
    sys.exit(main())
