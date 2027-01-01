#!/usr/bin/env python3
"""Find private account facts without putting the rules in a forge query or report."""
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess as sp
import sys

RULES = Path.home() / ".himmel/own-limits-rules.json"
GH = Path(__file__).resolve().parents[1] / "lib/gh-read.sh"
PREVIOUS = Path.home() / ".himmel/state/station-checks/nightly/own-limits.json"
REPO = "repos/{owner}/{repo}/"
SHA = re.compile("[0-9a-f]{40}")
ERRORS = (OSError, ValueError, KeyError, TypeError, IndexError, AttributeError, sp.SubprocessError)


def rules():
    with os.fdopen(os.open(RULES, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)) as src:
        info = os.fstat(src.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise ValueError
        terms = json.load(src)
    if not isinstance(terms, list) or not terms:
        raise ValueError
    for row in terms:
        if not isinstance(row, list) or not row or not all(
                isinstance(s, str) and s.strip() and not re.search(r"[\n\r\x00]", s) for s in row):
            raise ValueError
        if not any(re.search(r"[^\W\d_]", s) for s in row):
            raise ValueError
    return {i: [s.casefold() for s in row] for i, row in enumerate(terms, 1)}


def git(*args, data=None, codes=(0,)):
    r = sp.run(["git", "--no-optional-locks", *args], input=data, capture_output=True, timeout=600,
               env=dict(os.environ, LC_ALL="C"))
    if r.returncode not in codes:
        raise ValueError
    return r.stdout


def api(endpoint, *args):
    out = sp.run(["bash", GH, "api", endpoint, *args], stdin=sp.DEVNULL, capture_output=True,
                 check=True, timeout=180, env=dict(os.environ, GH_READ_NO_MAIN_FALLBACK="1"))
    return json.loads(out.stdout)


def pages(endpoint):
    batch = api(REPO + endpoint + "?per_page=100", "--paginate", "--slurp")
    if not isinstance(batch, list) or not batch or not all(isinstance(p, list) for p in batch):
        raise ValueError
    return [r for page in batch for r in page]


class Scan:
    def __init__(self, terms):
        self.terms = terms
        self.hits = set()
        self.missing = []

    def check(self, where, body, selected=None, start=1):
        if body is None:
            return
        for line, text in enumerate(body.split("\n"), start):
            text = text.removesuffix("\r")
            lowered = text.casefold()
            for number in self.terms if selected is None else selected:
                if all(word in lowered for word in self.terms[number]):
                    seen = json.dumps(sorted(self.terms[number])) + text
                    content = hashlib.sha256(seen.encode(errors="replace")).hexdigest()
                    self.hits.add((where, line, number, content))

    def tree(self, main):
        patterns = "\n".join(max(row, key=len) for row in self.terms.values()).encode() + b"\n"
        grep = ("grep", "--no-color", "-I", "-n", "-z")
        records = git(*grep, "-i", "-F", "-f", "-", main, "--", data=patterns, codes=(0, 1))
        records += git(*grep, "-G", "-e", "[^[:print:][:space:]]", main, "--", codes=(0, 1))
        start = 0
        while start < len(records):
            end = records.index(b"\n", records.index(b"\0", start))
            name, number, line = records[start:end].split(b"\0", 2)
            start = end + 1
            path = name.split(b":", 1)[1].decode(errors="replace")
            if any(word in path.casefold() for row in self.terms.values() for word in row):
                path = "file name withheld " + hashlib.sha256(path.encode()).hexdigest()[:12]
            self.check(f"main {path}:{int(number)}", line.decode(errors="replace"), start=int(number))

    def pull(self, number, head):
        name = f"PR #{number}"
        path = f"pulls/{number}"
        pr = api(REPO + path)
        if pr["head"]["sha"] != head or pr["state"] != "open":
            raise ValueError
        self.check(name + " title", pr["title"])
        self.check(name + " body", pr["body"])
        for endpoint, label, expected in (
            (f"issues/{number}/comments", "comment", pr["comments"]),
            (path + "/comments", "inline", pr["review_comments"]),
            (path + "/reviews", "review", None),
            (path + "/commits", "commit", pr["commits"]),
            (path + "/files", "file", pr["changed_files"]),
        ):
            try:
                rows = pages(endpoint)
                if expected is not None and len(rows) != expected:
                    self.missing.append(name + " short " + label + " list")
                for row in rows:
                    if label == "commit":
                        self.check(name + " commit " + object_id(row), row["commit"]["message"])
                    elif label == "file":
                        if row["status"] == "removed" and ("patch" in row or row.get("changes") == 0):
                            if "patch" in row:
                                self.check(name + " removal " + object_id(row), row["patch"])
                        else:
                            sha = object_id(row)
                            try:
                                raw = git("cat-file", "blob", sha)
                            except ValueError as err:
                                obj = api(REPO + "git/blobs/" + sha)
                                if object_id(obj) != sha or obj["encoding"] != "base64":
                                    raise ValueError from err
                                raw = base64.b64decode("".join(obj["content"].split()), validate=True)
                                if len(raw) != obj["size"]:
                                    raise ValueError from err
                            if b"\0" not in raw:
                                self.check(name + " blob " + sha, raw.decode(errors="replace"))
                    else:
                        self.check(f"{name} {label} {int(row['id'])}", row["body"])
            except ERRORS:
                self.missing.append(name + " " + label)

    def merged(self, selected):
        query = """query($owner:String!, $name:String!, $endCursor:String) {
          repository(owner:$owner, name:$name) {
            pullRequests(states:MERGED, first:100, after:$endCursor) {
              nodes { number title body }
              pageInfo { hasNextPage endCursor }
            }
          }
        }"""
        cursor, more = [], True
        while more:
            page = api("graphql", "-F", "owner={owner}", "-F", "name={repo}", "-f", "query=" + query, *cursor)
            result = page["data"]["repository"]["pullRequests"]
            if page.get("errors"):
                raise ValueError
            more = result["pageInfo"]["hasNextPage"]
            if more:
                cursor = ["-f", "endCursor=" + result["pageInfo"]["endCursor"]]
            for pr in result["nodes"]:
                name = f"merged PR #{int(pr['number'])}"
                self.check(name + " title", pr["title"], selected)
                self.check(name + " body", pr["body"], selected)

    def run(self):
        try:
            main = git("rev-parse", "--verify", "origin/main^{commit}").decode().strip()
            if git("rev-parse", "--is-shallow-repository").strip() != b"false":
                self.missing.append("shallow main history")
            self.tree(main)
            if object_id(api(REPO + "git/ref/heads/main")["object"]) != main:
                self.missing.append("refresh origin/main")
        except ERRORS:
            self.missing.append("main tree or remote tip")
        try:
            for pr in pages("pulls"):
                number = int(pr["number"])
                try:
                    self.pull(number, object_id(pr["head"]))
                except ERRORS:
                    self.missing.append(f"PR #{number}")
        except ERRORS:
            self.missing.append("open pull requests")
        selected = {hit[2] for hit in self.hits}
        if selected:
            try:
                self.merged(selected)
            except ERRORS:
                self.missing.append("merged pull requests")
        try:
            log = git("log", "--no-show-signature", "--format=%H%x00%B%x00", "origin/main").split(b"\0")
            for sha, message in zip(log[::2], log[1::2]):
                self.check("main commit " + sha.strip().decode(), message.decode(errors="replace"))
        except ERRORS:
            self.missing.append("main commit messages")


def object_id(row):
    if not SHA.fullmatch(row["sha"]):
        raise ValueError
    return row["sha"]


def reported():
    try:
        row = json.loads(PREVIOUS.read_text())
        unsent = row.get("unsent") or PREVIOUS.with_suffix(".unsent").exists()
        return set() if unsent and row.get("state") == "found" else set(row["report"]["reported"])
    except ERRORS:
        return set()


def key(hit):
    return hashlib.sha256(json.dumps([hit[0], hit[1], hit[3]]).encode()).hexdigest()


def never_set_up():
    try:
        return json.loads(PREVIOUS.read_text())["report"].get("setup") is False
    except FileNotFoundError:
        return True
    except ERRORS:
        return False


def main():
    if not os.path.lexists(RULES) and never_set_up():
        print("not set up", file=sys.stderr)
        print(json.dumps({"count": 0, "complete": True, "setup": False, "reported": sorted(reported())}))
        return 0
    try:
        scan = Scan(rules())
    except ERRORS:
        print(json.dumps({"count": 0, "complete": False,
                          "unread": ["missing or invalid private ~/.himmel/own-limits-rules.json"],
                          "reported": sorted(reported())}))
        return 2
    scan.run()
    old = reported()
    new = [hit for hit in scan.hits if key(hit) not in old]
    print(json.dumps({"count": len(new), "complete": not scan.missing, "unread": scan.missing,
                      "locations": sorted(scan.hits),
                      "reported": sorted(old if scan.missing else {key(hit) for hit in scan.hits})}))
    return 2 if scan.missing else int(bool(new))


if __name__ == "__main__":
    sys.exit(main())
