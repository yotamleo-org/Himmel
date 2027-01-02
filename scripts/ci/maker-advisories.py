#!/usr/bin/env python3
"""Tell of a security fault that the maker of something Himmel carries has published.

Usage: maker-advisories.py [repo-root]    (default: this checkout)
Asks GitHub for the published advisories of every maker named in scripts/upstreams.json,
scripts/plugin-upstreams.json, the marketplace, and the VENDORED.md and UPSTREAM_PIN files.
Keeps ONE issue open with the faults that reach our version, and closes it when none is left.
A fault the open issue does not name yet gets a fresh issue and the old one is closed:
the chief hears of new issues, not of a changed text.
A fault that does not reach what we carry gets a row in scripts/upstreams/advisory-reads.json.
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
ONE = re.compile(r"(?:[A-Za-z-]*v)?(\d+(?:\.\d+)+)")


def gh(*words):
    return subprocess.run(["gh", *words], capture_output=True, text=True, check=False)


def plain(text):
    return re.sub(r"[^A-Za-z0-9 ._/<>=,;-]", "", str(text))[:100]


def number(pin):
    found = ONE.fullmatch(pin)
    return tuple(int(part) for part in found[1].split(".")) if found else None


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


def github_repo(url):
    return re.sub(r"^https://github\.com/|\.git$", "", url)


def carried(root):
    """Every (maker, pin) with the names we carry it under, and the folders that name no maker."""
    found, silent = {}, []

    def add(name, maker, pin):
        found.setdefault((maker, pin or ""), set()).add(name)

    for row in json.loads((root / "scripts/upstreams.json").read_text())["entries"]:
        add(row["name"], row["tracked_repo"], row.get("pinned_commit") or row.get("synced_base"))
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
            )
    listed = subprocess.run(
        ["git", "-C", root, "ls-files", "--", "*VENDORED.md", "*UPSTREAM_PIN"],
        capture_output=True, text=True, check=True,
    ).stdout.splitlines()
    for path in listed:
        text = (root / path).read_text()
        makers = list(MAKER.finditer(text))
        if not makers:
            silent.append(f"{path}: names no maker")
        for maker in makers:
            rest = text[maker.end():]
            commit = COMMIT.search(rest)
            version = re.match(r"@(\d[\w.+-]*)", rest) or re.search(r"(?m)^version=(\S+)", text)
            pin = version[1] if version else commit[0] if commit else ""
            add(str(Path(path).parent), maker[1], pin)
    return found, silent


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
        reach = [in_range(version, r) for r in ranges] if version else []
        if version and ranges and not any(hit is not False for hit in reach):
            continue
        if dated and row["published_at"] < since:
            continue
        if not ADVISORY.fullmatch(row["ghsa_id"]):
            return [], [f"{name} ({maker}): an advisory without a number"]
        fixed = [v.get("patched_versions") or "none yet" for v in row.get("vulnerabilities") or []]
        faults.append({
            "advisory": row["ghsa_id"],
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
    body = "\n".join([
        "| What | Severity | Advisory | We carry | Affected | First fixed | Reaches us |",
        "|---|---|---|---|---|---|---|",
        *(f"| {line} |" for line in lines),
        "",
        *(f"Not checked: {line}\n" for line in failed),
        "To repair: take the fixed version. If a fault does not reach what we carry, add a row with its "
        f"number and the reason to `{READS}`. \"Please read\": our pin is a commit older than the advisory, "
        "or our version and the range cannot be compared. The nightly fork-drift run keeps this issue current and closes it.",
    ])
    if issue and is_open[0]["body"].replace("\r\n", "\n").strip() == body:
        return True
    if issue and set(ADVISORY.findall(body)) <= set(ADVISORY.findall(is_open[0]["body"])):
        return True if failed else write("issue", "edit", issue, "--body", body)
    made = write("label", "create", LABEL, "--color", "B60205", "--force",
                 "--description", "A maker published a security fault in something Himmel carries")
    made = made and write("issue", "create", "--title", TITLE, "--label", LABEL, "--body", body)
    if made and issue:
        return write("issue", "close", issue, "--comment", "A new fault came in. The newer issue holds the whole list.")
    return made


def main():
    if sys.argv[1:] in (["-h"], ["--help"]):
        print(__doc__.strip())
        return 0
    root = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).parents[2]).resolve()
    try:
        pins, silent = carried(root)
        read = {row["advisory"]: row["reason"].strip() for row in json.loads((root / READS).read_text())["reads"]}
        if not all(read.values()):
            raise ValueError("a row without a reason")
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as fault:
        print(f"maker-advisories: our own lists cannot be read: {fault!r}", file=sys.stderr)
        return 2
    lines, failed = [], silent
    with ThreadPoolExecutor(8) as pool:
        for faults, no_answer in pool.map(look, sorted(pins.items(), key=lambda item: item[0])):
            for fault in faults:
                if fault["advisory"] in read:
                    print(f"read before: {fault['advisory']}: {read[fault['advisory']]}")
                else:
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
