#!/usr/bin/env python3
"""whose-red.py: says whether a pull request is red only because main is broken, and which merge broke main. It merges and takes back nothing.

Usage: whose-red.py round       for the merge service: look when a change came back red, at most once in 10 minutes, then join
       whose-red.py look        read the newest ended runs, name main's open breaks, write one answer for each red change
       whose-red.py say <pr>    print the answer for a change
       whose-red.py join        join each handed-in change with main whose red was only main's and has ended, and hand it in again
Page: docs/internals/whose-red.md
"""
import io
import json
import os
import re
import signal
import subprocess
import sys
import time
import zipfile
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
STATE = Path.home() / ".himmel/state/whose-red"
SERVICE = Path.home() / ".himmel/state/merge-green"
HOURS = 12
READ = 10
PAUSE = 600
SUMMARY = {"tests", "ci-gate"}
GOOD = {"SUCCESS", "SKIPPED", "NEUTRAL"}
OPEN = {None, "", "PENDING", "EXPECTED"}
COLOUR = re.compile(r"\x1b\[[0-9;]*m")
TESTED_WITH = re.compile(r"^HEAD is now at \w+ Merge [0-9a-f]{40} into ([0-9a-f]{40})", re.MULTILINE)
SHELL = re.compile(r"^\[(PASS|FAIL|FLAKE|TIMEOUT|CAP EXCEEDED)\] (\S+)")
PART = re.compile(r"^== (?:bun:)?((?:package:)?[\w.-]+/[\w./-]+)$")
PULL = re.compile(r"refs/(?:remotes/)?pull/(\d+)/merge")
GO = re.compile(r"^(ok|FAIL)\s+(\S+/\S+)\s+[0-9.(]")
CHECK = re.compile(r"^(PASS|FAIL) \d+ s: (.+)$")
CUT_SHORT = re.compile(r"^(home-canary: FAIL (?!runner exited rc=1$)|\[(NEVER-RAN|STILL-RUNNING)\] )")
SUITE = re.compile(r"^  (\S+) \(")
RED = re.compile(r"back: \d+ checks are red")
STEP_FAILED = "##[error]Process completed with exit code"
BAD = re.compile(r"\bFAIL(ED)?\b|^not ok|\(fail\)|[✗✖]")
COUNTS = re.compile(r"^\W*(\d+ fail(ed)?|fail(ed|s|ures)?\W+\d+|.*\bpass(ed)?\b.*\bfail(ed)?\b.*|.*\b\d+ (failed|failures?|failure\(s))\W*$", re.IGNORECASE)
VARIES = re.compile(r"/(home|tmp|__w)/\S+|\b[0-9a-f]{7,64}\b|\b[0-9.]+ ?m?s\b")


started = Counter()


def call(*args, ok=(0,), raw=False, give=None):
    started[args[0]] += 1
    done = subprocess.run(args, cwd=ROOT, capture_output=True, timeout=120, check=False, input=give)
    if done.returncode not in ok:
        raise RuntimeError(f"{' '.join(args[:4])} failed: {done.stderr.decode(errors='replace').strip()[-200:]}")
    return done.stdout if raw else done.stdout.decode(errors="replace").strip()


def git(*args, **kw):
    return call("git", *args, **kw)


def api(path, *more, **kw):
    return call("gh", "api", f"repos/{{owner}}/{{repo}}/{path}", *more, **kw)


def graph(query, *more):
    return json.loads(call("gh", "api", "graphql", "-f", f"query={query}", *more))["data"]


def failing(lines):
    """The lines that name what failed, each with the further indented line below it, without what differs from run to run."""
    found = set()
    for i, line in enumerate(lines):
        if not BAD.search(line.strip()) or COUNTS.match(line) or line.strip() == "FAIL":
            continue
        below = lines[i + 1] if i + 1 < len(lines) else ""
        deeper = len(below) - len(below.lstrip()) > len(line) - len(line.lstrip())
        found.add(VARIES.sub("*", f"{line.strip()} {below.strip() if deeper else ''}".strip())[:300])
    return found


def plain(text):
    return [COLOUR.sub("", x[29:]) for x in text.splitlines()]


def more_failed(text):
    """The job failed in a way that no test of it names: a run cut short, a broken rule of the runner, a second red step."""
    lines = plain(text)
    return any(CUT_SHORT.match(x) for x in lines) or sum(x.startswith(STEP_FAILED) for x in lines) > 1


def read_log(text):
    """The tests that passed in one job, each that failed with its failing lines, those that passed on the second try, and the check that ran a test.

    No lines: nobody can compare it.
    """
    lines = plain(text)
    at_end = any(x.startswith("red: ") or x.endswith("test files or packages, all green") for x in lines)
    passed, failed, part, name = set(), {}, {}, ""
    chance, twice, inside, listed = set(), set(), {}, False
    for i, line in enumerate(lines):
        listed = line == "Failed suites:" or (listed and bool(SUITE.match(line)))
        if listed and (m := SUITE.match(line)):
            failed.setdefault(m[1], set())
            if name.startswith("check "):
                inside[m[1]] = name
        elif m := SHELL.match(line):
            if m[1] == "PASS":
                passed.add(m[2])
                continue
            (chance if m[1] == "FLAKE" else twice).add(m[2])
            end = next((j for j in range(i + 1, len(lines)) if not lines[j].startswith(("    ", "----- ", "[RED-SKIP]"))), len(lines))
            failed.setdefault(m[2], set()).update(failing(lines[i + 1:end]) if m[1] == "FAIL" else ())
        elif m := PART.match(line):
            name = m[1]
            part[name] = []
        elif m := GO.match(line):
            if m[1] == "ok":
                passed.add(f"go {m[2]}")
            else:
                failed[f"go {m[2]}"] = failing(part.get(name, []))
            name = "go"
            part[name] = []
        elif m := CHECK.match(line):
            name = f"check {m[2]}"
            if m[1] == "PASS":
                passed.add(name)
            part[name] = [] if m[1] == "PASS" else [line]
        elif line.startswith("red: "):
            for test in line[5:].split():
                test = test.removeprefix("bun:")
                failed.setdefault(test, set()).update(failing(part.get(test, [])))
        else:
            part.setdefault(name, []).append(line)
    for check, rows in part.items():
        if check.startswith("check ") and rows[:1] and CHECK.match(rows[0]):
            if check not in inside.values():
                failed[check] = failing(rows[1:])
        elif at_end and check and not check.startswith(("check ", "go")) and check not in failed:
            passed.add(check)
    chance -= twice
    failed |= {name: set() for name in chance}
    return passed - failed.keys(), failed, chance, inside


def red_jobs(rows):
    """The jobs that did not end well, for all red runs in one question."""
    ids = [x for r in rows if r["conclusion"] != "success" for x in ("-f", f"ids[]={r['suite']}")]
    nodes = graph("query($ids:[ID!]!){nodes(ids:$ids){... on CheckSuite{id checkRuns(first:100,filterBy:{checkType:LATEST}){nodes{name conclusion}}}}}", *ids)["nodes"] if ids else []
    return {n["id"]: [c["name"] for c in n["checkRuns"]["nodes"] if c["conclusion"] not in GOOD] for n in nodes if n}


def read_run(row, jobs):
    """One ended try of a run, as evidence: which main it was tested with, what passed, what failed. A log that does not name its change or main is none."""
    with zipfile.ZipFile(io.BytesIO(api(f"actions/runs/{row['id']}/attempts/{row['try']}/logs", raw=True))) as z:
        logs = {m[1]: z.read(n).decode(errors="replace") for n in z.namelist() if (m := re.fullmatch(r"-?\d+_(.*)\.txt", n))}
    passed, failed, chance, twice, inside, red = set(), {}, set(), set(), {}, []
    for text in logs.values():
        good, bad, lucky, within = read_log(text)
        passed |= good
        chance |= lucky
        twice |= bad.keys() - lucky
        inside |= within
        for name, lines in bad.items():
            failed.setdefault(name, set()).update(lines)
    if row["conclusion"] != "success":
        if row["suite"] not in jobs:
            raise RuntimeError("GitHub did not name its red jobs")
        red = [j for j in jobs[row["suite"]] if j not in SUMMARY]
        for job in red:
            text = logs.get(job.replace("/", "_"), "")
            if not read_log(text)[1] or more_failed(text):
                failed[f"job {job}"] = set()
    base, change = row["head"], 0
    if row["flow"] == "pr.yml":
        start = "\n".join(x[29:] for text in logs.values() for x in text.splitlines()[:400])
        base, pull = TESTED_WITH.search(start), PULL.search(start)
        if not base or not pull:
            return {**row, "base": "", "change": 0, "passed": [], "failed": {}, "jobs": red}
        base, change = base[1], int(pull[1])
    return {**row, "base": base, "change": change, "passed": sorted(passed - failed.keys()), "failed": {k: sorted(v) for k, v in failed.items()},
            "chance": sorted(chance - twice), "inside": inside, "jobs": red}


def new_runs():
    since = (datetime.now(timezone.utc) - timedelta(hours=HOURS)).strftime("%Y-%m-%dT%H:%M:%SZ")
    rows = []
    for flow, more in (("pr.yml", "&event=pull_request"), ("ci.yml", "&branch=main")):
        rows += api(f"actions/workflows/{flow}/runs?status=completed&per_page=100&created=>{since}{more}", "--paginate", "--jq",
                    '.workflow_runs[]|select(.conclusion|IN("success","failure","timed_out"))|select(.event!="merge_group")'
                    f'|{{id,try:.run_attempt,conclusion,head:.head_sha,suite:.check_suite_node_id,at:.updated_at,flow:"{flow}"}}|@json').splitlines()
    return [json.loads(r) for r in rows]


class Main:
    """main's merges in order: the place of each, and the change it brought."""

    def __init__(self):
        rows = [x.split(" ", 1) for x in git("log", "--first-parent", "--reverse", "-n", "2000", "--format=%H %s", "origin/main").splitlines()]
        self.place = {sha: i for i, (sha, _) in enumerate(rows)}
        self.sha = [sha for sha, _ in rows]
        self.change = [int(m[1]) if (m := re.search(r"\(#(\d+)\)$", s)) else 0 for _, s in rows]
        self.merged = {n: i for i, n in enumerate(self.change) if n}
        self.own = {}

    def learn(self, runs):
        """The commits of each red change that are not on main."""
        red = {(r["change"], r["head"]) for r in runs if r["change"] and r["conclusion"] != "success"}
        if not red:
            return
        git("fetch", "-q", "origin", *sorted({f"refs/pull/{pr}/head" for pr, _ in red}))
        rows = [x.split() for x in git("rev-list", "--parents", "--ignore-missing", *sorted({h for _, h in red}), "^origin/main").splitlines()]
        above = {sha: parents for sha, *parents in rows}
        for _, head in red:
            seen, todo = set(), [head]
            while todo:
                if (sha := todo.pop()) in above and sha not in seen:
                    seen.add(sha)
                    todo += above[sha]
            self.own[head] = seen


def stacked(one, two, main):
    """The two versions share a commit that is not on main, so a common fault can be theirs. Not known counts as shared."""
    a, b = main.own.get(one), main.own.get(two)
    return not a or not b or bool(a & b)


def find_break(name, lines, run, runs, main):
    """main's break behind one failure, or None when it may be the change's own fault.

    Main itself or a change that shares no commit with this one failed with the same lines, and the test did not pass on a main between the two.
    One pass between them is allowed: the change that repairs main passes before it is merged. On the very same main only
    main's own pass counts: several changes can carry the repair.
    """
    here = main.place.get(run["base"])
    if here is None or not lines:
        return None
    others = [(main.place[r["base"]], r) for r in runs if r["base"] in main.place and (r["change"] != run["change"] or not r["change"])]
    group = run.get("inside", {}).get(name)
    good = [(at, r["change"]) for at, r in others if name in r["passed"] or group in r["passed"]]

    def passed(low, high):
        who = {change for at, change in good if low <= at <= high}
        return 0 in who or len(who) > 1

    def healthy(low, high):
        return any(at == low and not change for at, change in good) if low == high else passed(low, high)

    seen = [(at, r["change"], r["head"]) for at, r in others if r is not run and set(lines) <= set(r["failed"].get(name, ())) and not healthy(*sorted((at, here)))]
    if run["change"] and not any(c == 0 for _, c, _ in seen) and all(stacked(run["head"], head, main) for _, _, head in seen):
        return None
    first, last = min([here, *(at for at, _, _ in seen)]), max([here, *(at for at, _, _ in seen)])
    before = max((at for at, _ in good if at < first), default=None)
    repaired = [main.merged[c] for at, c in good if at >= first and main.merged.get(c, -1) > last]
    return {"test": name, "lines": sorted(lines)[:5], "seen": sorted({c for _, c, _ in seen} | {run["change"]}),
            "suspects": [main.change[i] or main.sha[i][:12] for i in range(before + 1, first + 1)] if before is not None else [],
            "ended": passed(last + 1, len(main.sha)) or bool(repaired), "first": first, "last": last}


def answer(run, runs, main):
    found = {name: find_break(name, lines, run, runs, main) for name, lines in run["failed"].items()}
    own = sorted(n for n, b in found.items() if not b)
    breaks = [b for b in found.values() if b]
    return {"head": run["head"], "jobs": run["jobs"], "own": own, "chance": [n for n in own if n in run.get("chance", ())], "breaks": breaks,
            "ended": bool(breaks) and not own and all(b["ended"] for b in breaks)}


def checks(pr):
    """The change as GitHub has it now, and how each of its checks ended. Two workflows can use the same name."""
    now = json.loads(call("gh", "pr", "view", str(pr), "--json", "state,headRefOid,baseRefName,mergeable,statusCheckRollup"))
    return now, [(c.get("name") or c.get("context"), c.get("conclusion") or c.get("state")) for c in now["statusCheckRollup"]]


def add_other_reds(answers):
    """The red checks of these versions that the read runs do not hold: nobody compared them, so they are the change's own. One question for all."""
    asked = {pr: a for pr, a in answers.items() if not a["own"]}
    if not asked:
        return
    each = " ".join(f"p{pr}:pullRequest(number:{pr}){{headRefOid commits(last:1){{nodes{{commit{{statusCheckRollup{{contexts(first:100){{pageInfo{{hasNextPage}} "
                    "nodes{... on CheckRun{name conclusion} ... on StatusContext{context state}}}}}}}}" for pr in asked)
    now = graph(f"query($o:String!,$r:String!){{repository(owner:$o,name:$r){{{each}}}}}", "-F", "o={owner}", "-F", "r={repo}")["repository"]
    for pr, a in asked.items():
        one = now.get(f"p{pr}")
        rollup = one and one["commits"]["nodes"][0]["commit"]["statusCheckRollup"]
        if one and one["headRefOid"] != a["head"]:
            a["moved"] = True
            continue
        if not rollup or rollup["contexts"]["pageInfo"]["hasNextPage"]:
            own = ["its other checks, which could not be read"]
        else:
            ends = [(c.get("name") or c.get("context"), c.get("conclusion") or c.get("state")) for c in rollup["contexts"]["nodes"]]
            if a.get("unread") and any(end in OPEN for _, end in ends):
                del answers[pr]
                continue
            own = sorted({f"check {n}" for n, end in ends if end not in GOOD | OPEN and n not in SUMMARY | set(a["jobs"])})
        if own:
            a |= {"own": own, "ended": False}


def suspects(b):
    who = b["suspects"]
    if not who:
        return "no earlier pass is known"
    names = ", ".join(f"#{w}" if isinstance(w, int) else w for w in who[:6])
    return names if len(who) <= 6 else f"{names} and {len(who) - 6} more"


def words(pr, a):
    rows = []
    chance = a.get("chance", [])
    if a.get("moved") and a.get("unread"):
        rows.append(f"#{pr} at {a['head'][:12]}: has a newer version by now. Hand that one in")
    elif not a["own"] and not a["breaks"]:
        rows.append(f"#{pr} at {a['head'][:12]}: its checks are no longer red. Hand it in again")
    elif repair := [n for n in a["own"] if n not in chance]:
        rows.append(f"#{pr} at {a['head'][:12]}: yours to repair: {', '.join(repair)}")
    elif chance:
        rows.append(f"#{pr} at {a['head'][:12]}: red by chance. When your change has nothing to do with the test, start the red job again and give the test a ticket")
    elif a.get("left"):
        rows.append(f"#{pr} at {a['head'][:12]}: not yours, and main is repaired. Join main and hand it in again. By itself it was not joined: it {a['left']}")
    elif a["ended"]:
        rows.append(f"#{pr} at {a['head'][:12]}: not yours, and main is repaired. Join main; a handed-in change is joined by itself")
    else:
        rows.append(f"#{pr} at {a['head'][:12]}: not yours. main is broken, so do nothing")
    rows += [f"  failed once and passed on the second try: {n}" for n in chance]
    rows += [f"  main's: {b['test']}{' (repaired)' if b['ended'] else ''}, broken by one of: {suspects(b)}" for b in a["breaks"]]
    return "\n".join(rows)


def reversible(changes, main):
    """The changes that git can take out of today's main without a conflict."""
    shas = [main.sha[main.merged[c]] for c in changes]
    out = call("git", "merge-tree", "--stdin", "--no-messages", give="".join(f"{x} -- origin/main {x}^\n" for x in shas).encode(), ok=(0, 1), raw=True) if shas else b""
    clean = re.findall(rb"(?:^|\0)([01])\0[0-9a-f]{40}\0", out)
    if len(clean) != len(shas):
        raise RuntimeError("git did not answer for each merge")
    return {c for c, good in zip(changes, clean) if good == b"1"}


def load():
    return [json.loads(p.read_text(encoding="utf-8")) for p in (STATE / "runs").glob("*.json")]


def save(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    new = path.with_suffix(".new")
    new.write_text(data, encoding="utf-8")
    new.replace(path)


def open_breaks(runs, main):
    """Each open break of main once, the one seen most often first."""
    found = {}
    for run in runs:
        for name, lines in run["failed"].items():
            b = find_break(name, lines, run, runs, main)
            if b and not b["ended"] and len(b["seen"]) > len(found.get(name, {"seen": ()})["seen"]):
                found[name] = b
    return sorted(found.values(), key=lambda b: -len(b["seen"]))


def handed_back():
    """The changes that the merge service handed back for red checks: the lines of each note."""
    notes = {}
    for note in sorted((SERVICE / "back").glob("[0-9]*")):
        text = note.read_text(encoding="utf-8").splitlines()
        if text and RED.fullmatch(text[-1]) and note.stat().st_mtime > time.time() - HOURS * 3600:
            notes[int(note.name)] = text
    return notes


def kept(pr):
    path = STATE / "answers" / f"{pr}.json"
    return json.loads(path.read_text(encoding="utf-8")) if path.exists() else None


def keep(pr, a):
    a["waits"] = bool(a["breaks"]) and not a["own"] and not a.get("left") and not (SERVICE / "github-queue").exists()
    save(STATE / "answers" / f"{pr}.json", json.dumps(a))


def look():
    started.clear()
    git("fetch", "-q", "origin", "+refs/heads/main:refs/remotes/origin/main")
    old = time.time() - 2 * HOURS * 3600
    for path in (STATE / "runs").glob("*.json"):
        if path.stat().st_mtime < old:
            path.unlink()
    back = {pr: text[0] for pr, text in handed_back().items()}
    rows = [(r, p) for r in new_runs() if not (p := STATE / "runs" / f"{r['id']}-{r['try']}.json").exists()]
    rows.sort(key=lambda x: x[0]["at"], reverse=True)
    rows.sort(key=lambda x: x[0]["head"] not in back.values())
    rows, later = rows[:READ], {r["head"] for r, _ in rows[READ:]}
    jobs = red_jobs([r for r, _ in rows])

    def take(pair):
        try:
            save(pair[1], json.dumps(read_run(pair[0], jobs)))
        except (RuntimeError, zipfile.BadZipFile, subprocess.TimeoutExpired) as e:
            print(f"run {pair[0]['id']} not read: {e}", file=sys.stderr)
            return pair[0]["head"]
        return None

    with ThreadPoolExecutor(6) as pool:
        later |= set(filter(None, pool.map(take, rows)))
    runs, main = load(), Main()
    main.learn(runs)
    newest = {}
    for run in sorted(runs, key=lambda r: (r["at"], r["try"])):
        if run["change"] not in back or run["head"] == back[run["change"]]:
            newest[run["change"]] = run
    answers = {pr: answer(run, runs, main) for pr, run in newest.items() if pr and run["conclusion"] != "success" and pr not in main.merged}
    for pr, head in back.items():
        if pr not in answers and head not in later:
            answers[pr] = {"head": head, "jobs": [], "own": [], "breaks": [], "ended": False, "unread": True}
    add_other_reds(answers)
    for path in (STATE / "answers").glob("*.json"):
        if int(path.stem) not in answers:
            path.unlink()
    for pr, a in answers.items():
        old = kept(pr)
        if a["ended"] and old and old["head"] == a["head"] and old.get("left"):
            a["left"] = old["left"]
        keep(pr, a)
    breaks = open_breaks(runs, main)
    can = reversible(sorted({c for b in breaks for c in b["suspects"] if isinstance(c, int)}), main)
    for b in breaks:
        print(f"main is broken: {b['test']}, seen in {', '.join(f'#{c}' if c else 'a full run' for c in b['seen'])}; one of: {suspects(b)}")
        if back_out := [f"#{c}" for c in b["suspects"] if c in can]:
            print(f"  can be taken back without a conflict: {', '.join(back_out)}, with: bash scripts/handover/take-back.sh open <pr>")
        if stuck := [f"#{c}" for c in b["suspects"] if isinstance(c, int) and c not in can]:
            print(f"  cannot be taken back without a conflict: {', '.join(stuck)}")
    print(f"{len(rows)} runs read, {len(breaks)} open breaks, {sum(started.values())} programs started")


def join_one(pr, head, names, a):
    """The handed-in change, joined with main by GitHub and handed in again once Git shows that the join holds nothing else."""
    now, ends = checks(pr)
    red = {n for n, end in ends if end not in GOOD}
    if now["mergeable"] == "UNKNOWN":
        raise RuntimeError("GitHub does not know yet whether it can be joined")
    if (now["state"], now["headRefOid"], now["baseRefName"], now["mergeable"]) != ("OPEN", head, "main", "MERGEABLE"):
        return False, "is not as it was handed in, left alone"
    if other := red - set(a["jobs"]) - SUMMARY:
        return False, f"has other open or red checks: {', '.join(sorted(other))}"
    api(f"pulls/{pr}/update-branch", "-X", "PUT", "-f", f"expected_head_sha={head}")
    for _ in range(30):
        new = api(f"pulls/{pr}", "--jq", ".head.sha")
        if new != head:
            break
        time.sleep(2)
    else:
        return False, "was not joined by GitHub within a minute"
    git("fetch", "-q", "origin", "+refs/heads/main:refs/remotes/origin/main", f"refs/pull/{pr}/head")
    parents = git("show", "-s", "--format=%P", new).split()
    pure = (len(parents) == 2 and parents[0] == head and not git("rev-list", "-n", "1", parents[1], "^origin/main")
            and git("merge-tree", "--write-tree", "--no-messages", *parents) == git("rev-parse", f"{new}^{{tree}}"))
    if not pure:
        return False, f"has the new version {new}, which is no plain join with main; its builder hands it in"
    hand_in(pr, new, names)
    return True, f"joined with main as {new} and handed in again"


def hand_in(pr, version, names):
    call("bash", "scripts/station-ops/merge-green.sh", "add", pr, version, *names)


def join():
    if (SERVICE / "github-queue").exists():
        return
    for pr, text in handed_back().items():
        a = kept(pr)
        said = dict(re.findall(r"^(reader|judge|guard reader) (.+): none$", "\n".join(text), re.MULTILINE))
        names = [said[who] for who in ("reader", "judge", "guard reader") if who in said]
        if a and a["head"] == text[0] and a["ended"] and not a.get("left") and {"reader", "judge"} <= said.keys():
            try:
                done, words_for_it = join_one(str(pr), text[0], names, a)
            except (RuntimeError, subprocess.TimeoutExpired) as e:
                print(f"#{pr} not joined: {e}", file=sys.stderr)
                continue
            print(f"#{pr} {words_for_it}")
            if not done:
                keep(pr, a | {"left": words_for_it})


def one_round():
    """Nothing is asked of GitHub while no handed-back change waits for an answer or for main. It ends after four minutes, so it holds up no merge for longer."""
    signal.alarm(240)
    asks = [a for pr, text in handed_back().items() if not (a := kept(pr)) or a["head"] != text[0] or (a["waits"] and not a["ended"])]
    mark = STATE / "last-look"
    if asks and not (mark.exists() and time.time() - mark.stat().st_mtime < PAUSE):
        save(mark, "")
        look()
    join()


def main_program(args):
    os.umask(0o077)
    if args == ["round"]:
        one_round()
    elif args == ["look"]:
        look()
    elif args == ["join"]:
        join()
    elif len(args) == 2 and args[0] == "say" and re.fullmatch(r"[1-9][0-9]*", args[1]):
        a = kept(args[1])
        print(words(args[1], a) if a else f"#{args[1]}: no red run of it has been read")
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main_program(sys.argv[1:])
