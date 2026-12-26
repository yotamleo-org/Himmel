#!/usr/bin/env python3
"""Read the current checkout and private work list. No fetch, repair or cleanup."""
import csv
from concurrent.futures import ThreadPoolExecutor
import hashlib
from importlib.util import module_from_spec, spec_from_file_location
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import time

SCRIPTS = Path(__file__).resolve().parents[1]
spec = spec_from_file_location("owners", SCRIPTS / "handover/chief-kit/branch-owners.py")
owners = module_from_spec(spec)
spec.loader.exec_module(owners)
git = owners.git
HOME = Path.home() / ".himmel"
PREVIOUS = HOME / "state/station-checks/nightly/dropped-work.json"
SHA = re.compile("[0-9a-f]{40}")
KINDS = ("working copies", "missing work", "unowned", "stalled")


def opened(repo):
    rows = json.loads(owners.gh(repo, "pr", "list", "--state", "open", "--limit", "1000",
                               "--json", "number,headRefOid"))
    if not isinstance(rows, list) or len(rows) >= 1000:
        raise ValueError
    prs = {int(p["number"]): p["headRefOid"] for p in rows}
    if len(prs) != len(rows) or not all(SHA.fullmatch(h) for h in prs.values()):
        raise ValueError
    return prs


def merged(repo, main, heads, missing):
    """the heads whose work is on main: the same tree, or a merged pull request that was not taken back"""
    with tempfile.TemporaryDirectory() as scratch:
        done = owners.landed(repo, main, heads, str(Path(scratch) / "merge.json"))
    if heads - done:
        try:
            PREVIOUS.parent.mkdir(parents=True, exist_ok=True)
            done |= owners.commit_prs(repo, "main", heads - done, str(PREVIOUS.with_name("dropped-work-shipped.json")),
                                      owners.reverts(repo, main)[0])[0]
        except owners.Unread:
            if "merged pull requests" not in missing:
                missing.append("merged pull requests")
    return heads & done


def inventory(repo, prs, findings, missing):
    main = git(repo, "rev-parse", "--verify", "origin/main^{commit}").strip()
    if git(repo, "rev-parse", "--is-shallow-repository").strip() != "false":
        raise ValueError
    refs = git(repo, "for-each-ref", "--no-merged=" + main, "--format=%(objectname) %(refname)",
               "refs/heads", "refs/remotes", "refs/mac", "refs/stash")
    places = {}
    for line in refs.splitlines():
        head, name = line.split(" ", 1)
        places.setdefault(head, []).append(name)
    for line in git(repo, "fsck", "--connectivity-only", "--no-reflogs", "--no-progress",
                    "--dangling", limit=600).splitlines():
        if line.startswith("dangling commit "):
            places.setdefault(line.split()[2], []).append("unreferenced commit")
    trees = owners.worktrees(repo)
    with ThreadPoolExecutor(4) as pool:
        for (path, branch, head), dirty in zip(trees, pool.map(owners.uncommitted, (t[0] for t in trees))):
            gone = dirty == "unread" and not os.path.isdir(path)
            if gone:
                findings.append((0, path, "prune or restore a listed worktree"))
            elif dirty != "no":
                findings.append((0, path, "save working changes" if dirty == "yes" else "inspect unreadable worktree"))
                if dirty == "unread" and "a worktree" not in missing:
                    missing.append("a worktree")
            if not branch and not owners.is_ancestor(repo, head, main):
                places.setdefault(head, []).append(path)
    held = set(prs.values())
    if places and held:
        available = git(repo, "cat-file", "--batch-check=%(objectname) %(objecttype)",
                        stdin="".join(h + "\n" for h in held))
        local = [r.split()[0] for r in available.splitlines() if r.endswith(" commit")]
        if local:
            held.update(git(repo, "rev-list", *local, "--not", main).split())
    left = set(places) - held
    left -= merged(repo, main, left, missing)
    for head in left:
        findings.append((1, ", ".join(sorted(places[head])) + " @" + head, "compare with main and assign a role"))
    return held | set(git(repo, "rev-list", *left, "--not", main).split() if left else ())


def table(path, columns):
    with path.open(newline="") as src:
        reader = csv.DictReader(src, delimiter="\t", quoting=csv.QUOTE_NONE)
        if not columns.issubset(reader.fieldnames or ()):
            raise ValueError
        for row in reader:
            if any(row[k] is None for k in columns):
                raise ValueError
            yield row


def active_roles(roles):
    holders = set()
    for role, ids in roles.items():
        if not isinstance(ids, list) or not role.strip() or role in ("-", "none") or re.match(
                r"(?i)(thread:|mcp:|[0-9a-f]{8}-[0-9a-f]{4}-)", role):
            raise ValueError
        holders.update(ids)
    if holders.intersection(roles) or not roles or any(not isinstance(i, str) or not i for i in holders):
        raise ValueError
    live = set()
    if holders:
        cmd = owners.command("BRANCH_OWNERS_THREADS", "bash scripts/t3/thread-list.sh")
        threads = json.loads(owners.run(cmd + ["--census"], SCRIPTS.parent))["threads"]
        if not isinstance(threads, list):
            raise ValueError
        live = {t["threadId"] for t in threads if t["state"] in ("running", "waiting", "blocked")}
        if live.intersection(roles):
            raise ValueError
    return {role for role, ids in roles.items() if not ids or live.intersection(ids)}


def work(settings, prs, unshipped, findings, missing):
    folder = Path(settings["status"]).expanduser()
    roles = active_roles(settings["roles"])
    delay = int(settings.get("stale_hours", 24)) * 3600
    now = int(time.time())
    previous = owners.load(str(PREVIOUS)).get("report", {}).get("steps", {})
    steps = {}

    def track(key, action, since, where):
        digest = hashlib.sha256(action.encode()).hexdigest()
        old = previous.get(key)
        if old:
            since = old[1] if old[0] == digest else now
        steps[key] = [digest, since]
        if now - since >= delay:
            findings.append((3, where, "advance or reassign the unchanged next step"))

    unowned = 0
    with (folder / "ledger/ledger.jsonl").open() as src:
        for line in src:
            row = json.loads(line)
            if row["state"] in ("letgo", "done"):
                continue
            if row["state"] not in ("open", "running", "waiting"):
                raise ValueError
            key = str(row["id"])
            where = "ledger " + key + " " + str(row.get("where") or "")
            if row.get("owner") not in roles:
                unowned += 1
                findings.append((2, where, "assign a role with a live holder"))
            if row["state"] == "waiting":
                track("ledger:" + key, row.get("next") or "", int(row["ts"]), where)

    claimed = set()
    for r in table(folder / "state/open-prs.tsv", {"pr", "head", "who"}):
        n = int(r["pr"].lstrip("#"))
        if (n in prs and r["who"] in roles and re.fullmatch("[0-9a-f]{8,40}", r["head"])
                and prs[n].startswith(r["head"])):
            claimed.add(n)
    for n in prs.keys() - claimed:
        findings.append((2, f"PR #{n} @{prs[n]}", "record a role for this head"))
    finished = [r for r in table(folder / "state/finished-branches.tsv", {"head", "finished", "next", "rows"})
                if r["finished"] == "yes"]
    if not all(SHA.fullmatch(r["head"]) for r in finished):
        raise ValueError
    waiting = {r["head"] for r in finished} & unshipped - set(prs.values())
    main = git(".", "rev-parse", "--verify", "origin/main^{commit}").strip() if waiting else ""
    landed = merged(".", main, waiting, missing) if waiting else set()
    for r in finished:
        head = r["head"]
        if head in prs.values() or head in unshipped and head not in landed:
            track(head, r["next"], now, r["rows"] + " @" + head)
        elif head not in unshipped and not owners.succeeds(".", "cat-file", "-e", head + "^{commit}"):
            findings.append((1, r["rows"] + " @" + head, "locate the missing finished commit"))
    return steps, unowned


def main():
    os.umask(0o077)
    if not (HOME / "dropped-work.json").exists():
        print(json.dumps({"count": 0, "complete": True, "setup": False}))
        return 0
    findings, missing, prs, unshipped = [], [], {}, set()
    result = {}
    errors = (owners.Unread, OSError, ValueError, TypeError, KeyError, AttributeError, IndexError, csv.Error)
    try:
        prs = opened(".")
    except errors:
        missing.append("open pull requests")
    try:
        unshipped = inventory(".", prs, findings, missing)
    except errors as error:
        missing.append("Git inventory")
        result["why"] = repr(error)[:500]
    try:
        settings = json.loads((HOME / "dropped-work.json").read_text())
        result["steps"], result["unowned_rows"] = work(settings, prs, unshipped, findings, missing)
    except errors:
        missing.append("dropped-work.json, role census or work lists")
    if missing:
        old = owners.load(str(PREVIOUS)).get("report", {}).get("steps", {})
        result["steps"] = {**old, **result.get("steps", {})}
    findings.sort()
    full = PREVIOUS.with_name("dropped-work-all.txt")
    full.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", dir=full.parent, delete=False, errors="replace") as out:
        out.writelines(f"{KINDS[kind]}\t{where}\t{action}\n" for kind, where, action in findings)
    os.replace(out.name, full)
    kinds = {name: [f[1:] for f in findings if f[0] == kind] for kind, name in enumerate(KINDS)}
    result.update(count=len(findings), complete=not missing, unread=missing, all=str(full),
                  kinds={name: {"count": len(rows), "first": rows[:20]} for name, rows in kinds.items()})
    print(json.dumps(result, sort_keys=True))
    return 2 if missing else int(bool(findings))


if __name__ == "__main__":
    sys.exit(main())
