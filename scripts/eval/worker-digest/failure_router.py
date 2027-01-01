#!/usr/bin/env python3
"""scripts/eval/worker-digest/failure_router.py - the failure router.

Reads the worker-failures ledger (worker_ledger.py writes it), finds the class keys that
recur across distinct workers, and routes each through failure-routes.table.json
(spec 4.2, as data): a Jira ticket on recurrence, a comment on a later one, a
memory-inbox candidate for classifier denials. Deterministic, local, no model.

  failure_router.py route [--dry-run] [--ledger P] [--state P] [--log P] [--inbox P]
                          [--table P] [--now ISO] [--jira-bin P] [--backfill [--covered FILE]] [--intake-batch FILE]
  failure_router.py closable [--ledger P] [--state P] [--log P] [--table P] [--now ISO] [--jira-bin P] [--gh-bin P]
  failure_router.py check-body <file>     the body alphabet check, exit 1 on a refusal

RECURRENCE (spec 4.1): a class recurs at the table row's threshold in DISTINCT workers
within window_days. A worker is one session, however it was started. A ticket names it by the
old launcher's label where the row has one, else by the start of the session id. Agent-
behaviour classes count only rows whose agent.role is worker or whose agent.id is
main; a row marked any_role (suite/*) counts every role. Rows that fail the
worker_ledger.py validator are ignored.

ONE TICKET PER CAUSE: all classifier categories are one kind, and a guard renamed from -leg- to -worker-
is one kind. A new ticket needs the table's threshold and at least min_workers distinct workers, else
skipped:under-bar. For denied/*
kinds only workers that never got past a refusal (row key stopped) count toward a new ticket. One run files
at most max_new tickets, the largest kinds first; the rest is skipped:run-limit and comes up again. Before a
new ticket the router also looks for an open ticket that names the guard or script. Before filing, the router looks for a ticket of the same kind, open or closed: by its
fl-<slug> label, by the tickets its state and log already name, and by the guard or suite name in a
failure-loop ticket's title.

A YES FIRST: until the file $HIMMEL_FAILURE_ROUTES_GO (else ~/.himmel/state/failure-routes.go) exists, a
live run reads Jira and writes nothing there. It writes <state>.plan.md (would file, comment, reopen,
close, and what could not be checked) and tells the chief.

DECISIONS, one decision-log line each (P4 contract): filed | commented | reopened |
recurred-after-done | skipped:<why>. A class whose window workers were all acted on
before makes no decision; a decision equal to the class's last one on
the same workers writes no second line. Never-routed and signal-only rows (the
traj/red-before-green and traj/claim-unverified classes among them) decide nothing.

  log    $HIMMEL_FAILURE_ROUTES_LOG, else ~/.himmel/state/failure-routes.log.jsonl
         {ts, class, workers, decision, ticket}, one O_APPEND write per line. Before a Jira
         comment or create a kind=route-intent row {class, workers, intent} (no decision key,
         so readers skip it) is written first; if that write fails nothing is sent and the
         decision is skipped:log-error. JIRA_PROJECT_KEY is required (no default) unless --dry-run.
  state  $HIMMEL_FAILURE_ROUTES_STATE, else ~/.himmel/state/failure-routes.json
         class -> ticket and counts; flock, temp then rename
  inbox  $HIMMEL_FAILURE_INBOX, else --inbox (<bucket>/failure-loop/memory-inbox.md);
         one `- ` line per class ever, under flock; none when neither is set

JIRA (the himmel CLI by absolute path; --jira-bin replaces it, as the tests' stub):
a --jql label search over every status before any create, one Task per class with
labels failure-loop + fl-<slug> and no fixVersion, at most one comment a day per
ticket, and at most max_new new tickets a run, largest first; the rest wait for a later run. Once enough sessions fail
after the router first saw a ticket Done, it gets a comment and goes back to the backlog; a denied/* kind
(a guard's refusal) gets the comment only, and a ticket ended won't do or cancelled gets nothing. FAIL CLOSED: an unreadable state file, a search error, a CLI error or a
body outside the alphabet files nothing and logs skipped:<why>. slug() is lossy (case,
punctuation, past char 60), so a class with no ticket of its own whose fl-<slug> is
shared with another known class (ledger window or state) logs skipped:slug-collision
rather than adopt the other class's ticket.

CLOSING is a person's: nothing here closes a ticket. `closable` lists the open failure-loop tickets whose
classes have no row for window_days while rows from unlabelled sessions kept arriving, and whose suite (if
the class names one) passed in the newest main CI or daily timing run that ran it. A silence longer than the
daily digest reads back (7 days) loses rows for good, so it voids the proof. It reads only.

--dry-run reads only: it prints the would-be decisions and writes no file and makes
no Jira call, the search included.

--backfill replaces the ledger-window scan with the decision log's PENDING classes:
a `capped` row with no later filed, commented, recurred-after-done, skipped:noise or skipped:covered
row (the daily create cap, now gone, left them unrouted). Each is judged on the ledger rows of the
window that ended at its last capped row, then goes through the same decide() path, so the fail-closed
rules, the slug-collision skip and the decision-equal skip apply. A class the table no longer routes
ends skipped:noise; a class in the --covered file (<class><TAB><Jira key or sha>, already fixed or
covered) ends skipped:covered carrying that ref; neither calls Jira. A class with no ledger row in
its window ends skipped:no-evidence (a missing record, not a table verdict). A class that ends on
another skipped:<why> stays pending and is retried by the next backfill.

--intake-batch FILE (read and append access) replaces the per-ticket intake notification with one line per filed
ticket appended to FILE: <key><TAB><class><TAB><last-seen date>. The chief summary still goes once. A line
whose append fails is kept in the class's state as `owed`, the run exits 1, and the next --intake-batch run
writes it. A part-written line is cut off again, and a line the file already holds is not written twice.
"""

import argparse
import fcntl
import json
import os
import re
import shlex
import socket
import subprocess
import sys
import tempfile
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import worker_ledger  # noqa: E402

TABLE = os.path.join(HERE, "failure-routes.table.json")
PLAYBOOK = os.path.join(HERE, "..", "..", "..", "docs", "internals", "stuck-playbook.md")
GO_ENV = "HIMMEL_FAILURE_ROUTES_GO"
LOG_ENV, STATE_ENV, INBOX_ENV = "HIMMEL_FAILURE_ROUTES_LOG", "HIMMEL_FAILURE_ROUTES_STATE", "HIMMEL_FAILURE_INBOX"
SOURCE = "scripts/eval/worker-digest/failure_router.py"
NOTIFY_ENV = "FAILURE_ROUTER_NOTIFY_CMD"
NOTIFY = os.path.join(HERE, "failure-route-notify.sh")
DROPPED = ("won't do", "wont do", "cancelled", "canceled")
DONE = ("done", "closed", "resolved") + DROPPED
JIRA_TIMEOUT = 60
MAX_BODY_WORKERS = 300
MAX_BODY_REFS = 200

CLASS = re.compile(r"^(denied|suite|blocked|error|run_error|traj)/[A-Za-z0-9._:+-]{1,80}$")
SUB = r"[A-Za-z0-9._:+-]{1,80}"
NAME_RX = r"(N\d+[a-z]?|[0-9a-f]{8})"
WORKERS = re.compile(r"^%s(, %s)*$" % (NAME_RX, NAME_RX))
KEYS = re.compile(r"^(none|[A-Z][A-Z0-9]+-\d+(, [A-Z][A-Z0-9]+-\d+)*)$")
PRS = re.compile(r"^(none|#\d+(, #\d+)*)$")
TICKET = re.compile(r"^[A-Z][A-Z0-9]+-\d+$")
PROJECT = re.compile(r"^[A-Z][A-Z0-9]+$")
SHAPE = ("## Impact", "Workers lost time to the same failure class, so the harness repeats a defect.",
         "## What", "The daily failure review found this class recurring in distinct workers.",
         "## Why", "A failure that recurs across workers is a harness defect, not one worker's mistake.",
         "## Plan", "1. Find the cause of the recurring failure class and fix it at the source.",
         "## DoD", "- The class stops recurring in the failure review.",
         "## Proof", "The next daily failure review shows the class gone against today's count.",
         "## Agent detail")
HEADS = ("Failure-loop recurrence (router).", "Failure-loop recurrence update.", "") + SHAPE
INBOX_LINE = re.compile(r"^- \d{4}-\d{2}-\d{2} (denied|suite|blocked|error|run_error|traj)/%s workers=\d+ "
                        r"topic=[a-z0-9-]+\.md: candidate line, classifier denials recurred, check the allow-rule shape$"
                        % SUB)


def now_utc(s=None):
    if not s:
        return datetime.now(timezone.utc).replace(microsecond=0)
    t = datetime.fromisoformat(s.replace("Z", "+00:00"))
    return (t if t.tzinfo else t.replace(tzinfo=timezone.utc)).astimezone(timezone.utc)


def iso(t):
    return t.strftime("%Y-%m-%dT%H:%M:%SZ")


def slug(cls):
    return re.sub(r"[^a-z0-9-]", "-", cls.lower())[:60]


def label_of(row):
    return row["leg"] or row["session"][:8]


def sessions(rows):
    return sorted({r["session"] for r in rows})


def failed_at(row):
    """When the failure happened; the row's own time (when it was written) if the digest gave none."""
    ms = row["last_ts"]
    return datetime.fromtimestamp(ms / 1000, timezone.utc) if ms else now_utc(row["ts"])


def load_table(path):
    with open(path, encoding="utf-8") as fh:
        t = json.load(fh)
    for r in t["routes"]:
        if r["route"] not in ("ticket", "never", "signal-only"):
            raise ValueError("table route %r is not ticket|never|signal-only" % r["route"])
    return t


def fits(pattern, cls):
    return cls.startswith(pattern[:-1]) if pattern.endswith("*") else cls == pattern


def keep(row, when):
    if when == "identical_retry":
        return (row.get("identical_retry") or 0) >= 1
    if when == "recovered":
        return row.get("recovered") is True and not row.get("identical_retry")
    if when == "final_red":
        return row.get("final_red") is True
    return True


CLEARS = ("filed", "commented", "reopened", "recurred-after-done", "skipped:noise", "skipped:covered")
REF = re.compile(r"^([A-Z][A-Z0-9]+-\d+|[0-9a-f]{7,40})$")


def capped_pending(log):
    pend = {}
    if not os.path.exists(log):
        return pend
    with open(log, encoding="utf-8") as fh:
        for line in fh:
            try:
                r = json.loads(line)
                dec, cls, ts = r.get("decision"), r.get("class"), r.get("ts")
                if not (isinstance(dec, str) and isinstance(cls, str)):
                    continue
                if dec == "capped":
                    now_utc(ts)
                    pend[cls] = ts
                elif dec in CLEARS:
                    pend.pop(cls, None)
            except (ValueError, TypeError, AttributeError):
                continue
    return pend


def load_covered(path):
    out = {}
    with open(path, encoding="utf-8") as fh:
        for n, line in enumerate(fh, 1):
            if not line.strip():
                continue
            cls, _, ref = line.rstrip("\n").partition("\t")
            if not (CLASS.match(cls) and REF.match(ref)):
                raise ValueError("covered file line %d is not <class><TAB><Jira key or sha>" % n)
            out[cls] = ref
    return out


def read_ledger(path, cutoff, now):
    """Valid rows inside the window, by class."""
    by = {}
    if not os.path.exists(path):
        return by
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            try:
                r = json.loads(line)
            except json.JSONDecodeError:
                continue
            if worker_ledger.validate(r):
                continue
            try:
                if not cutoff <= now_utc(r["ts"]) <= now:
                    continue
            except ValueError:
                continue
            by.setdefault(r["class"], []).append(r)
    return by


def firing(table, cls, rows):
    """(route row, sorted distinct workers, the counted rows) when the class fires, else None."""
    if cls.startswith("denied/"):
        row = next((t for t in table["routes"] if fits(t["match"], cls) and t["route"] == "ticket" and not t.get("when")), None)
        own = [r for r in rows if r["agent"]["role"] == "leg" or r["agent"]["id"] == "main"]
        stuck = [r for r in own if r.get("stopped")]
        if row and table.get("stuck_workers") and len(sessions(stuck)) >= table["stuck_workers"]:
            if len(sessions(own)) < row["threshold"]:
                retry = next((t for t in table["routes"] if fits(t["match"], cls) and t.get("when") == "identical_retry"),
                             None)
                if retry and len(sessions([r for r in stuck if keep(r, "identical_retry")])) >= retry["threshold"]:
                    row = retry
                else:
                    row = dict(row, row=table["stuck_row"])
            return row, sessions(own), own
    for t in table["routes"]:
        if not fits(t["match"], cls):
            continue
        when = t.get("when")
        if t["route"] != "ticket":
            if when is None:
                return None
            continue
        counted = [r for r in rows if keep(r, when) and (t.get("any_role") or r["agent"]["role"] == "leg"
                                                          or r["agent"]["id"] == "main")]
        workers = sessions(counted)
        if len(workers) >= t["threshold"]:
            return t, workers, counted
        if when is None:
            return None
    return None


def summary_rx(template):
    parts = re.split(r"(\{sub\}|\{workers\})", template)
    return re.compile("^" + "".join(SUB if p == "{sub}" else r"\d+" if p == "{workers}" else re.escape(p)
                                    for p in parts) + "$")


def check_body(text, table=None):
    """Problems; empty = every line is a fixed line or a known label with a value in its alphabet."""
    table = table or load_table(TABLE)
    rows = {t["row"] for t in table["routes"]} | {table.get("stuck_row")}
    p = []
    for n, line in enumerate(text.split("\n"), 1):
        if line in HEADS:
            continue
        m = re.match(r"^- ([A-Za-z ()0-9]+): (.*)$", line)
        label, val = (m.group(1), m.group(2)) if m else (None, None)
        good = {"class": lambda v: CLASS.match(v), "workers": lambda v: WORKERS.match(v),
                "tickets": lambda v: KEYS.match(v), "PRs": lambda v: PRS.match(v),
                "not listed": lambda v: re.match(r"^\d+ more tickets or PRs, see the digest$", v),
                "route": lambda v: v in rows, "playbook entry names the hook": lambda v: v in ("yes", "no")}
        if label and re.match(r"^distinct workers \(\d+ d\)$", label):
            ok = re.match(r"^\d+$", val)
        else:
            ok = label in good and good[label](val)
        if not ok:
            p.append("line %d is outside the body alphabet" % n)
    return p


def build_body(table, t, cls, workers, counted, update):
    names = {r["session"]: label_of(r) for r in counted}
    tickets = sorted({r["ticket"] for r in counted if r["ticket"]})
    prs = sorted({r["pr"] for r in counted if r["pr"]})
    out = [HEADS[1], ""]
    if not update:
        out = []
        for line in SHAPE:
            out += [line] if line.startswith("## ") else [line, ""]
        out += [HEADS[0], ""]
    out += ["- class: %s" % cls,
           "- distinct workers (%d d): %d" % (table["window_days"], len(workers)),
           "- workers: %s" % ", ".join(sorted(names[w] for w in workers)[:MAX_BODY_WORKERS])]
    if not update:
        cut = max(len(tickets) - MAX_BODY_REFS, 0) + max(len(prs) - MAX_BODY_REFS, 0)
        tickets, prs = tickets[:MAX_BODY_REFS], prs[:MAX_BODY_REFS]
        out += ["- tickets: %s" % (", ".join(tickets) or "none"),
                "- PRs: %s" % (", ".join("#%d" % n for n in prs) or "none")]
        if cut:
            out.append("- not listed: %d more tickets or PRs, see the digest" % cut)
        if t.get("playbook"):
            hook = cls.partition("/")[2]
            try:
                with open(PLAYBOOK, encoding="utf-8") as fh:
                    named = hook in fh.read()
            except OSError:
                named = False
            out.append("- playbook entry names the hook: %s" % ("yes" if named else "no"))
        out.append("- route: %s" % t["row"])
    return "\n".join(out) + "\n"


def primary_root():
    try:
        common = subprocess.run(["git", "-C", HERE, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                capture_output=True, text=True, timeout=15, check=True).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return None
    return os.path.dirname(common) or None


def default_jira():
    root = primary_root()
    cli = os.path.join(root, "scripts", "jira", "dist", "index.js") if root else ""
    return ["node", cli] if os.path.isfile(cli) else None


def excerpt(text):
    """The first non-empty line of a failure, cut so it fits one digest line."""
    for line in (text or "").splitlines():
        if line.strip():
            return line.strip()[:120]
    return ""


def refusal(text):
    """The line that says why the CLI failed: the first stderr line that is not part of a title warning.

    The CLI prints `jira: warning: ...` and its multi-line title template before it refuses, so the
    first line is the warning, not the refusal."""
    skip = ("jira: warning:", "Ticket title", "  ", "Sectors:", "Leave out")
    for line in (text or "").splitlines():
        if line.strip() and not line.startswith(skip):
            return line.strip()[:200]
    return excerpt(text)


TITLE_MAX = 90


def fit_title(title, sector):
    """A title the CLI's template check accepts: the Sector first, no internal name, at most TITLE_MAX characters.

    {sub} carries a tool or hook name (error/Bash:usage:ready-check, suite/test-x.sh): its ':', '_' and
    '.' would read as a second prefix, an internal name or a file path."""
    t = re.sub(r"[:_.]+", " ", title)
    t = re.sub(r"\s+", " ", t).strip()
    t = (sector + ": " if sector else "") + t
    if len(t) > TITLE_MAX:
        t = t[:TITLE_MAX + 1].rsplit(" ", 1)[0].rstrip(" ,;-")
    return t


JIRA_ERR = ""


def jira(argv, args):
    """stdout on rc 0, else None with JIRA_ERR holding why. The CLI finds its .env through the cwd's git
    repo, and cron starts in $HOME, so it always runs from the primary checkout."""
    global JIRA_ERR
    JIRA_ERR = ""
    if not argv:
        JIRA_ERR = "no jira CLI found"
        return None
    try:
        r = subprocess.run(argv + args, capture_output=True, text=True, timeout=JIRA_TIMEOUT, cwd=primary_root())
    except (OSError, subprocess.SubprocessError) as e:
        JIRA_ERR = excerpt(str(e))
        return None
    if r.returncode != 0:
        JIRA_ERR = refusal(r.stderr) or excerpt(r.stdout) or "exit %d" % r.returncode
        return None
    return r.stdout


def with_file(text, fn):
    fd, path = tempfile.mkstemp(prefix="failure-route-", suffix=".md")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
        return fn(path)
    finally:
        os.unlink(path)


def load_state(path):
    """(state, ok). A missing file is an empty state; anything unreadable is not ok."""
    if not os.path.exists(path):
        return {"v": 1, "classes": {}}, True
    try:
        with open(path, encoding="utf-8") as fh:
            s = json.load(fh)
        if not (isinstance(s, dict) and isinstance(s.get("classes"), dict)):
            return None, False
        s.pop("created", None)
        return s, True
    except (OSError, ValueError):
        return None, False


def save_state(path, s):
    d = os.path.dirname(os.path.abspath(path))
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".failure-routes.", dir=d)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        json.dump(s, fh, indent=1, sort_keys=True)
    os.replace(tmp, path)


def append_inbox(path, line):
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    with open(path, "a", encoding="utf-8") as fh:
        fcntl.flock(fh, fcntl.LOCK_EX)
        fh.write(line + "\n")


def queue_owed(a, state):
    """Deliver pending rows together, retaining them in state until the batch closes successfully."""
    pending = {cls: c["owed"].encode() for cls, c in state["classes"].items() if c.get("owed")}
    if not pending:
        return True
    try:
        with open(a.intake_batch, "a+b", buffering=0) as fh:
            fcntl.flock(fh, fcntl.LOCK_EX)
            fh.seek(0)
            have = fh.read()
            tail = have.rpartition(b"\n")[2]
            if tail and any(line.startswith(tail) for line in pending.values()):
                have = have[:-len(tail)]
                fh.truncate(len(have))
            rows = set(have.splitlines(True))
            data = b"\n" if have and not have.endswith(b"\n") else b""
            data += b"".join(line for line in pending.values() if line not in rows)
            if data:
                try:
                    if fh.write(data) != len(data):
                        raise OSError("short write")
                except OSError:
                    fh.truncate(len(have))
                    raise
    except OSError as e:
        for cls, line in pending.items():
            print("failure-router: %s %s is filed but its intake batch line was not written, "
                  "kept for the next --intake-batch run: %s" % (cls, line.decode().split("\t")[0], e))
        return False
    for cls in pending:
        del state["classes"][cls]["owed"]
    save_state(a.state, state)
    return True


def notify(a, *args):
    """Run the notifier (chief <text> | intake <key> <why>); a failure is said on stderr, never fatal."""
    try:
        cmd = shlex.split(a.notify_cmd) if a.notify_cmd else ["bash", NOTIFY]
        r = subprocess.run(cmd + list(args), capture_output=True, text=True, timeout=JIRA_TIMEOUT)
    except (ValueError, OSError, subprocess.SubprocessError) as e:
        print("failure-router: notify %s failed: %s" % (args[0], excerpt(str(e))), file=sys.stderr)
        return
    if r.returncode != 0:
        print("failure-router: notify %s failed: %s" % (args[0], excerpt(r.stderr) or "exit %d" % r.returncode),
              file=sys.stderr)


def cause_of(cls):
    """The kind a ticket is about: one guard is one kind, whatever its refusals are called."""
    if cls.startswith("denied/classifier:"):
        return "denied/classifier:all"
    return cls.replace("-leg-", "-worker-") if cls.startswith("denied/") else cls


DENIED_TITLES = ("retype past", "is hit by most", "denied workers", "denials", "permission prompts")


def plain_words(text):
    return re.sub(r"[:_.]+", " ", text).lower()


def named(cls, every):
    """Failure-loop tickets whose title names this kind's guard or suite."""
    family, _, sub_name = cls.partition("/")
    if family == "denied":
        name, marks = sub_name.partition(":")[0].replace("-leg-", "-worker-"), DENIED_TITLES
    elif family == "suite":
        name, marks = sub_name, ("left red",)
    else:
        return []
    rx = re.compile(r"(?<![\w-])%s(?![\w-])" % re.escape(plain_words(name)))
    return [k for k, (_, title) in sorted(every.items())
            if any(m in title.lower() for m in marks)
            and rx.search(plain_words(title.replace("-leg-", "-worker-") if family == "denied" else title))]


def script_of(cls):
    """The guard, script or suite a kind is about, when its name is specific enough to search a title for."""
    family, _, sub_name = cls.partition("/")
    if family == "error":
        sub_name = sub_name[len("Bash:usage:"):] if sub_name.startswith("Bash:usage:") else ""
    elif family not in ("denied", "suite"):
        return ""
    elif family == "denied":
        sub_name = sub_name.partition(":")[0]
    return sub_name if "-" in sub_name and sub_name != "permission-prompt" else ""


def open_named(jbin, project, cls):
    """[(key, status)] of the open tickets whose title names it; None when the list fails."""
    name = script_of(cls)
    if not name:
        return []
    out = jira(jbin, ["list", "--jql", 'project = %s AND statusCategory != Done AND summary ~ "\\"%s\\""'
                      % (project, plain_words(name)), "--limit", "10"])
    if out is None:
        return None
    rx = re.compile(r"(?<![\w-])%s(?![\w-])" % re.escape(plain_words(name)))
    rows = [ln.split("\t") for ln in out.splitlines()]
    return [(f[0], f[2].strip().lower()) for f in rows
            if len(f) > 3 and TICKET.match(f[0]) and f[2].strip().lower() not in DONE and rx.search(plain_words(f[3]))]


def ticket_kinds(state, ok, log):
    """ticket -> the classes the state file and the decision log name it for."""
    kinds = {}
    for cls, c in (state["classes"].items() if ok else ()):
        if c.get("ticket"):
            kinds.setdefault(c["ticket"], set()).add(cls)
    if os.path.exists(log):
        with open(log, encoding="utf-8") as fh:
            for line in fh:
                try:
                    r = json.loads(line)
                    if r.get("ticket") and CLASS.match(r.get("class") or ""):
                        kinds.setdefault(r["ticket"], set()).add(r["class"])
                except (ValueError, TypeError, AttributeError):
                    continue
    return kinds


def all_tickets(jbin, project):
    """key -> (status, title) for every failure-loop ticket, any status; None when the list fails."""
    out = jira(jbin, ["list", "--jql", 'project = %s AND labels = "failure-loop"' % project, "--limit", "500"])
    if out is None:
        return None
    rows = [ln.split("\t") for ln in out.splitlines()]
    return {f[0]: (f[2].strip().lower(), f[3] if len(f) > 3 else "") for f in rows if len(f) > 2 and TICKET.match(f[0])}


def search(jbin, project, cls):
    global JIRA_ERR
    out = jira(jbin, ["list", "--jql", 'project = %s AND labels = "fl-%s"' % (project, slug(cls)), "--limit", "5"])
    if out is None:
        return None
    hits = []
    for line in out.splitlines():
        if not line.strip():
            continue
        f = line.split("\t")
        if len(f) < 3 or not TICKET.match(f[0]):
            JIRA_ERR = "unexpected output: " + excerpt(line)
            return None
        hits.append((f[0], f[2].strip().lower()))
    return hits


def acted(c, workers):
    """Record the workers a decision acted on, so the same workers never fire twice but new ones do."""
    c["acted"] = sorted(set(c.get("acted", [])) | set(workers))


def carried(classes, cls):
    """What the entries under a cause's earlier class names already said."""
    old = [c for k, c in sorted(classes.items()) if cause_of(k) == cls]
    entry = {"inbox": True} if any(c.get("inbox") for c in old) else {}
    last = max((c for c in old if c.get("last_comment_day")), key=lambda c: c["last_comment_day"], default={})
    entry.update((k, last[k]) for k in ("ticket", "last_comment_day", "open_at") if last.get(k))
    return entry


def decide(a, table, cls, t, workers, counted, c, state, state_ok, today, jbin, project, intent, collide=False,
           known=(), every=None):
    """(decision, ticket). Mutates the class entry c.

    intent(kind) logs the send before it happens and returns False when the log write failed:
    no Jira write is made without it."""
    global JIRA_ERR
    if not state_ok:
        return "skipped:state-unreadable", None
    if c.get("ticket") and c.get("last_comment_day") == today:
        return "skipped:comment-daily", c["ticket"]
    if collide and not c.get("ticket"):
        return "skipped:slug-collision", None
    bar = max(t["threshold"], table.get("min_workers", 1))
    if cls.startswith("denied/") and table.get("stuck_workers"):
        bar = table["stuck_workers"]
    if a.dry_run:
        if c.get("ticket"):
            return "would-comment", c["ticket"]
        if len(sessions([r for r in counted if r.get("stopped")]) if cls.startswith("denied/") else workers) < bar:
            return "skipped:under-bar", None
        if a.new_tickets >= table.get("max_new", a.new_tickets + 1):
            return "skipped:run-limit", None
        a.new_tickets += 1
        return "would-file", None
    if every is None:
        return "skipped:search-error", c.get("ticket")
    hits = search(jbin, project, cls)
    if hits is None:
        return "skipped:search-error", c.get("ticket")
    hits += [(k, every[k][0]) for k in known if k in every and k not in dict(hits)]
    if c.get("ticket") and c["ticket"] not in dict(hits):
        out = jira(jbin, ["list", "--jql", "project = %s AND key = %s" % (project, c["ticket"]), "--limit", "1"])
        if out is None:
            return "skipped:search-error", c["ticket"]
        hits += [(f[0], f[2].strip().lower()) for f in (ln.split("\t") for ln in out.splitlines())
                 if len(f) > 2 and f[0] == c["ticket"]]
    if not any(s not in DONE for _, s in hits) and not any(s in DROPPED for _, s in hits):
        others = open_named(jbin, project, cls)
        if others is None:
            return "skipped:search-error", c.get("ticket")
        hits += [(k, s) for k, s in others if k not in dict(hits)]
    keys = [k for k, _ in hits]
    if c.get("ticket") and c["ticket"] not in keys:
        return "skipped:ticket-unverified", c["ticket"]
    status = dict(hits)
    still_open = [k for k in keys if status[k] not in DONE]
    key = c.get("ticket") if c.get("ticket") in still_open else (still_open or [c.get("ticket") or (keys or [None])[0]])[0]
    every_worker = workers
    if key:
        c["ticket"] = key
        reopen = False
        if status[key] in DONE:
            since = c.setdefault("done_since", c.get("open_at") or iso(a.clock))
            back = [r for r in counted if failed_at(r) > now_utc(since)
                    and (r.get("stopped") or not cls.startswith("denied/"))]
            if status[key] in DROPPED or len(sessions(back)) < bar:
                acted(c, workers)
                return "recurred-after-done", key
            counted, workers = back, sessions(back)
            reopen = not cls.startswith("denied/")
        else:
            c.pop("done_since", None)
            c["open_at"] = iso(a.clock)
        if a.preview:
            return "would-reopen" if reopen else "would-comment", key
        body = build_body(table, t, cls, workers, counted, True)
        if check_body(body, table):
            return "skipped:alphabet", key
        if not intent("comment"):
            return "skipped:log-error", key
        if reopen and jira(jbin, ["transition", key, "Backlog"]) is None:
            return "skipped:jira-error", key
        if with_file(body, lambda f: jira(jbin, ["comment", key, "--comment-file", f])) is None:
            return "skipped:jira-error", key
        acted(c, every_worker)
        c["last_comment_day"] = today
        if reopen:
            c.pop("done_since", None)
            c["open_at"] = iso(a.clock)
        elif c.get("done_since"):
            c["done_since"] = iso(a.clock)
        return "reopened" if reopen else "commented", key
    if cls.startswith("denied/"):
        counted = [r for r in counted if r.get("stopped")]
        workers = sessions(counted)
    if len(workers) < bar:
        return "skipped:under-bar", None
    if a.new_tickets >= table.get("max_new", len(workers) + a.new_tickets + 1):
        return "skipped:run-limit", None
    a.new_tickets += 1
    if a.preview:
        return "would-file", None
    sub = cls.partition("/")[2]
    title = t["summary"].replace("{sub}", sub).replace("{workers}", str(len(workers)))
    body = build_body(table, t, cls, workers, counted, False)
    if check_body(body, table) or not summary_rx(t["summary"]).match(title):
        return "skipped:alphabet", None
    if not intent("file"):
        return "skipped:log-error", None
    sector = ["--sector", table["sector"]] if table.get("sector") else []
    place = ["--backlog", "--proposed-version", "backlog", "--why", "filed by the daily failure review, awaiting triage"]
    out = with_file(body, lambda f: jira(jbin, ["create", "--type", "Task", "--title", fit_title(title, table.get("sector")), "--desc-file", f,
                                                 "--labels", "failure-loop,fl-%s,standalone" % slug(cls)]
                                         + sector + place + ["--project", project]))
    m = re.search(r"^Created ([A-Z][A-Z0-9]+-\d+)$", out or "", re.M)
    if not m:
        if out is not None:
            JIRA_ERR = "unexpected output: " + excerpt(out)
        return "skipped:jira-error", None
    c["ticket"] = m.group(1)
    c.pop("done_since", None)
    c["open_at"] = iso(a.clock)
    acted(c, every_worker)
    return "filed", m.group(1)


OK_LINE = re.compile(r"\[(PASS|FAIL|FLAKE)\] (\S+)")
JS_LINE = re.compile(r"(?:\u2713|\u276f|\u00d7|##\[group\]) *(\S+\.(?:ts|mjs|js))(?=[ :]|$)")
ANSI = re.compile(r"(?:\x1b|\^\[)\[[0-9;]*m")
RUN_WORKFLOWS = ("ci.yml", "pr.yml", "timing-daily.yml")
MAX_GAP = timedelta(days=7)


def gh_json(gh, args):
    try:
        r = subprocess.run([gh] + args, capture_output=True, text=True, timeout=300, cwd=HERE)
        return r.stdout if r.returncode == 0 else None
    except (OSError, subprocess.SubprocessError):
        return None


RUN_LOG = os.path.join(HERE, "..", "..", "lib", "run-log.sh")


def run_log(gh, rid):
    """The run's log, read job by job; None when any of it is missing (the job is named on stderr)."""
    try:
        script = 'gh() { command "$0" "$@"; }; . "$1" || exit 1; shift; run_log_read "$@"'
        r = subprocess.run(["bash", "-c", script, gh, RUN_LOG, rid, ""], capture_output=True, text=True, timeout=900, cwd=HERE)
    except (OSError, subprocess.SubprocessError):
        return None
    if r.returncode != 0:
        sys.stderr.write(r.stderr)
        return None
    return r.stdout


def newest_runs(gh):
    """The newest finished main run of each workflow as (createdAt, id, log lines, green jobs), newest first."""
    runs = []
    for workflow in RUN_WORKFLOWS:
        try:
            listed = json.loads(gh_json(gh, ["run", "list", "--workflow", workflow, "--branch", "main", "--status",
                                             "completed", "--limit", "10", "--json",
                                             "databaseId,conclusion,createdAt"]))
            run = next((r for r in listed if r["conclusion"] not in ("cancelled", "skipped")), None)
            if not run:
                continue
            rid = str(run["databaseId"])
            log = run_log(gh, rid)
            if not log:
                return []
            green = set((gh_json(gh, ["api", "repos/{owner}/{repo}/actions/runs/%s/jobs?per_page=30" % rid, "--paginate",
                                      "--jq", '.jobs[] | select(.conclusion == "success") | .name']) or "").splitlines())
            runs.append((run["createdAt"], rid, ANSI.sub("", log).splitlines(), green))
        except (ValueError, KeyError, TypeError):
            return []
    return sorted(runs, reverse=True, key=lambda r: r[0])


def suite_green(runs, path, tracked):
    """The id of the newest run that names the suite file, when it passed there, else None."""
    base = os.path.basename(path)
    for _, rid, lines, green in runs:
        verdicts = []
        for line in lines:
            if base not in line:
                continue
            m = OK_LINE.search(line)
            if m and m.group(2) == path:
                verdicts.append(m.group(1) == "PASS")
                continue
            m = JS_LINE.search(line)
            if m and [p for p in tracked if p == m.group(1) or p.endswith("/" + m.group(1))] == [path]:
                verdicts.append(not m.group(0).startswith(("\u00d7", "\u276f")) and line.split("\t")[0] in green)
        if verdicts:
            return rid if all(verdicts) else None
    return None


def closable(a, table, project, jbin):
    """Lines for a person: the open failure-loop tickets that could close, each with its proof. Reads only."""
    now = now_utc(a.now)
    window = timedelta(days=table["window_days"])
    start = now - window
    state, ok = load_state(a.state)
    kinds = ticket_kinds(state, ok, a.log)
    out = jira(jbin, ["list", "--jql", 'project = %s AND labels = "failure-loop" AND statusCategory != Done' % project,
                      "--limit", "500"])
    if out is None:
        return ["- unavailable: the ticket list failed: %s" % JIRA_ERR]
    open_keys = [ln.split("\t")[0] for ln in out.splitlines() if TICKET.match(ln.split("\t")[0])]
    if not open_keys:
        return ["- no open failure-loop ticket"]
    by = read_ledger(a.ledger, datetime(1970, 1, 1, tzinfo=timezone.utc), now)
    seen = {}
    for cls, rows in by.items():
        for k in {cls, cause_of(cls)}:
            seen[k] = max([now_utc(r["ts"]) for r in rows] + ([seen[k]] if k in seen else []))
    live = sorted(now_utc(r["ts"]) for rows in by.values() for r in rows if not r["leg"] and now_utc(r["ts"]) >= start)
    marks = [start] + live + [now]
    gap = max(b - x for x, b in zip(marks, marks[1:]))
    if not live or gap > MAX_GAP:
        return ["- nothing proposed, counter not shown working: %d rows with no old label in %d days, longest gap %d days"
                % (len(live), window.days, gap.days)]
    lines = ["- counter: %d rows from sessions with no old label (T3 threads have none) on %d days of the last %d, "
             "longest gap %d days" % (len(live), len({t.date() for t in live}), window.days, gap.days)]
    try:
        with open(os.path.join(worker_ledger.default_state_dir(), worker_ledger.STATUS_FILE), encoding="utf-8") as fh:
            last = json.load(fh)["attempt"]
        if last.get("state") != "ok":
            lines.append("- close none of these yet: the last session digest ended %s with %s sessions not yet read"
                         % (last.get("state"), last.get("deferred")))
    except (OSError, ValueError, KeyError, AttributeError):
        lines.append("- caution: the session digest status is unreadable")
    try:
        tracked = subprocess.run(["git", "-C", HERE, "ls-files", "--full-name", ":/"], capture_output=True, text=True,
                                 timeout=60, check=True).stdout.splitlines()
    except (OSError, subprocess.SubprocessError):
        tracked = []
    runs, noisy, unknown, unproven, ready = None, 0, [], [], []
    for key in sorted(open_keys, key=lambda k: int(k.rsplit("-", 1)[1])):
        classes = sorted({cause_of(c) for c in kinds.get(key, ())})
        if not classes:
            unknown.append(key)
            continue
        if any(c in seen and seen[c] >= start for c in classes):
            noisy += 1
            continue
        proof = []
        for cls in classes:
            head, _, sub = cls.partition("/")
            proof.append("%s, %s" % (cls, "last row %s (%d days quiet)" % (seen[cls].date(), (now - seen[cls]).days)
                                     if cls in seen else "no row in the ledger"))
            if head != "suite" or "." not in sub:
                continue
            if runs is None:
                runs = newest_runs(a.gh_bin)
            paths = [p for p in tracked if os.path.basename(p) == sub]
            greens = [(p, suite_green(runs, p, tracked)) for p in paths]
            if not greens or not all(rid for _, rid in greens):
                unproven.append(key)
                break
            proof += ["%s green in run %s" % g for g in greens]
        else:
            ready.append("- %s: %s" % (key, "; ".join(proof)))
    lines += ready or ["- none can close today"]
    lines.append("- not proposed: %d with rows in the last %d days, %d with a suite not shown green (%s), "
                 "%d with no known kind (%s)" % (noisy, window.days, len(unproven), ", ".join(unproven) or "none",
                                               len(unknown), ", ".join(unknown) or "none"))
    return lines


def write_plan(a, table, project, jbin, go, planned):
    """The list a chief reads before saying yes."""
    path = a.state + ".plan.md"
    out = ["# Failure router: nothing filed yet", "", "To say yes: touch %s" % go]
    for head, dec in (("Would file", "would-file"), ("Would comment", "would-comment"),
                      ("Would reopen", "would-reopen"), ("Would file in a later run", "skipped:run-limit"),
                      ("Counted only, no ticket", "skipped:under-bar")):
        rows = sorted((p for p in planned if p[2] == dec), key=lambda p: (-p[1], p[0]))
        out += ["", "## %s (%d)" % (head, len(rows)), ""]
        out += ["- %s: %d workers%s" % (cls, n, " " + key if key else "") for cls, n, _, key, _ in rows]
    missed = [p for p in planned if p[2].startswith("skipped:") and p[2] not in ("skipped:run-limit", "skipped:under-bar")]
    out += ["", "## Not checked (%d)" % len(missed), ""]
    out += ["- %s: %s%s" % (cls, dec[8:], ", " + why if why else "") for cls, _, dec, _, why in missed]
    out += ["", "## Would close (a person closes)", ""] + closable(a, table, project, jbin)
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(out) + "\n")
    print("failure-router: nothing sent to Jira, the list is %s" % path)
    short = ", the list is incomplete, %d not checked" % len(missed) if missed else ""
    notify(a, "chief", "failure-router: nothing filed%s, read %s and say yes with: touch %s" % (short, path, go))


def go_path():
    return os.environ.get(GO_ENV) or os.path.expanduser("~/.himmel/state/failure-routes.go")


def route(a):
    table = load_table(a.table)
    now = a.clock = now_utc(a.now)
    today = now.strftime("%Y-%m-%d")
    project = os.environ.get("JIRA_PROJECT_KEY")
    if not project and not a.dry_run:
        print("failure-router: JIRA_PROJECT_KEY is required (no default); nothing routed", file=sys.stderr)
        return 1
    if project and not PROJECT.match(project):
        print("failure-router: JIRA_PROJECT_KEY %r is not a project key" % project, file=sys.stderr)
        return 1
    window = timedelta(days=table["window_days"])
    pend, covered = {}, {}
    try:
        if a.backfill:
            pend = {c: now_utc(ts) for c, ts in capped_pending(a.log).items()}
            covered = load_covered(a.covered) if a.covered else {}
            by = read_ledger(a.ledger, min(pend.values()) - window, max(pend.values())) if pend else {}
        else:
            by = read_ledger(a.ledger, now - window, now)
    except OSError as e:
        print("failure-router: cannot read the ledger: %s" % e, file=sys.stderr)
        return 1
    if not a.backfill:
        raw, by = by, {}
        for k, rows in sorted(raw.items()):
            by.setdefault(cause_of(k), []).extend(rows)
    go = go_path()
    a.preview = not a.dry_run and not os.path.isfile(go)
    reads_only = a.dry_run or a.preview
    if a.intake_batch and not reads_only:
        try:
            open(a.intake_batch, "a+b").close()
        except OSError as e:
            print("failure-router: cannot read or write the intake batch file, nothing routed: %s" % e, file=sys.stderr)
            return 1
    jbin = [a.jira_bin] if a.jira_bin else default_jira()
    lock = None
    if not a.dry_run:
        os.makedirs(os.path.dirname(os.path.abspath(a.state)), exist_ok=True)
        lock = open(a.state + ".lock", "a")
        fcntl.flock(lock, fcntl.LOCK_EX)
    try:
        state, state_ok = load_state(a.state)
        every = ()
        known = {}
        for key, classes in sorted(ticket_kinds(state, state_ok, a.log).items()):
            for k in classes:
                known.setdefault(cause_of(k), []).append(key)
        planned = []
        a.new_tickets = 0
        slugs = {}
        for k in set(by) | {cause_of(k) for k in (state["classes"] if state_ok else ())}:
            slugs.setdefault(slug(k), set()).add(k)
        decisions = 0
        failed = False
        sent = []
        if a.backfill:
            seen = {cls: [r for r in by.get(cls, []) if end - window <= now_utc(r["ts"]) <= end] for cls, end in pend.items()}
            fires = {cls: firing(table, cls, seen[cls]) for cls in sorted(pend)}
        else:
            fires = {cls: firing(table, cls, by[cls]) for cls in sorted(by)}
        def weight(c):
            if not fires[c]:
                return 0
            hit = [r for r in fires[c][2] if r.get("stopped")] if c.startswith("denied/") else fires[c][2]
            return len(sessions(hit))

        for cls in sorted((c for c in fires if a.backfill or fires[c]), key=lambda c: (-weight(c), c)):
            special = None
            if fires[cls]:
                t, workers, counted = fires[cls]
            else:
                t, counted = None, seen[cls]
                workers = sessions(counted)
            if a.backfill and cls in covered:
                special = ("skipped:covered", covered[cls])
            elif not fires[cls]:
                special = ("skipped:noise" if counted else "skipped:no-evidence", None)
            n = len(workers)
            if state_ok and cls not in state["classes"]:
                state["classes"][cls] = carried(state["classes"], cls)
            c = state["classes"][cls] if state_ok else {}
            if a.intake_batch and not reads_only and c.get("owed"):
                continue
            if "last_legs" in c:
                c.pop("last_legs")
            if not special and set(workers) <= set(c.get("acted", [])):
                continue
            inbox = a.inbox if not special and t.get("inbox") and state_ok and not c.get("inbox") else None
            if inbox and not reads_only:
                line = ("- %s %s workers=%d topic=%s: candidate line, classifier denials recurred, check the "
                        "allow-rule shape" % (today, cls, n, t["inbox"]))
                if INBOX_LINE.match(line):
                    append_inbox(inbox, line)
                    c["inbox"] = True
            def intent(kind, cls=cls, n=n):
                try:
                    worker_ledger._append(a.log, [{"v": 1, "ts": iso(now), "host": socket.gethostname(),
                                                "source": SOURCE, "kind": "route-intent", "class": cls,
                                                "workers": n, "intent": kind}])
                    return True
                except OSError as e:
                    print("failure-router: cannot log the intent, nothing sent: %s" % e, file=sys.stderr)
                    return False

            if every == () and state_ok and not a.dry_run and not special:
                every = all_tickets(jbin, project)
            if special and state_ok:
                dec, ticket = special
            else:
                dec, ticket = decide(a, table, cls, t, workers, counted, c, state, state_ok, today, jbin, project, intent,
                                     len(slugs.get(slug(cls), ())) > 1,
                                     known.get(cause_of(cls), []) + (named(cls, every) if every else []), None if every == () else every)
            if a.dry_run:
                print(json.dumps({"class": cls, "workers": n, "decision": dec, "ticket": ticket,
                                  "inbox": bool(inbox)}, separators=(",", ":")))
                continue
            if a.preview:
                why = JIRA_ERR if dec in ("skipped:search-error", "skipped:jira-error") else ""
                planned.append((cls, n, dec, ticket, why))
                print("failure-router: %s workers=%d %s%s" % (cls, n, dec, " " + ticket if ticket else ""))
                if why:
                    print("failure-router: %s reason: %s" % (cls, why))
                continue
            if (dec, workers) == (c.get("last_decision"), c.get("last_workers")):
                if state_ok:
                    save_state(a.state, state)
                continue
            worker_ledger._append(a.log, [{"v": 1, "ts": iso(now), "host": socket.gethostname(), "source": SOURCE,
                                        "kind": "route-decision", "class": cls, "workers": n, "decision": dec,
                                        "ticket": ticket}])
            if state_ok:
                c["last_decision"], c["last_workers"] = dec, workers
                if dec == "filed" and a.intake_batch:
                    c["owed"] = "%s\t%s\t%s\n" % (ticket, cls, max(r["ts"] for r in counted)[:10])
                save_state(a.state, state)
            decisions += 1
            failed = failed or dec in ("skipped:search-error", "skipped:jira-error", "skipped:log-error",
                                       "skipped:state-unreadable")
            print("failure-router: %s workers=%d %s%s" % (cls, n, dec, " " + ticket if ticket else ""))
            if dec in ("skipped:search-error", "skipped:jira-error") and JIRA_ERR:
                print("failure-router: %s reason: %s" % (cls, JIRA_ERR))
            if dec in ("filed", "commented", "reopened"):
                sent.append((dec, cls, ticket))
        unqueued = a.intake_batch and state_ok and not reads_only and not queue_owed(a, state)
        for dec, cls, ticket in sent:
            if dec == "filed" and not a.intake_batch:
                notify(a, "intake", ticket, "the daily failure review filed it: class %s recurred in distinct workers" % cls)
        if sent:
            notify(a, "chief", "failure-router: " + ", ".join("%s %s (%s)" % (dec, ticket, cls) for dec, cls, ticket in sent))
        if a.preview:
            write_plan(a, table, project, jbin, go, planned)
        elif not a.dry_run:
            print("failure-router: decisions=%d" % decisions)
            if not (failed or unqueued):
                print("failure-router: nothing here needs the operator")
        return 1 if unqueued else 0
    finally:
        if lock:
            lock.close()


def main(argv=None):
    ap = argparse.ArgumentParser(prog="failure_router.py", description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("route")
    r.add_argument("--dry-run", action="store_true")
    r.add_argument("--ledger")
    r.add_argument("--state", default=os.environ.get(STATE_ENV)
                   or os.path.expanduser("~/.himmel/state/failure-routes.json"))
    r.add_argument("--log", default=os.environ.get(LOG_ENV)
                   or os.path.expanduser("~/.himmel/state/failure-routes.log.jsonl"))
    r.add_argument("--inbox", default=os.environ.get(INBOX_ENV))
    r.add_argument("--table", default=TABLE)
    r.add_argument("--now")
    r.add_argument("--jira-bin")
    r.add_argument("--notify-cmd", default=os.environ.get(NOTIFY_ENV))
    r.add_argument("--backfill", action="store_true")
    r.add_argument("--covered")
    r.add_argument("--intake-batch")
    r.add_argument("--gh-bin", default="gh")
    k = sub.add_parser("closable")
    k.add_argument("--ledger")
    k.add_argument("--state", default=os.environ.get(STATE_ENV)
                   or os.path.expanduser("~/.himmel/state/failure-routes.json"))
    k.add_argument("--log", default=os.environ.get(LOG_ENV)
                   or os.path.expanduser("~/.himmel/state/failure-routes.log.jsonl"))
    k.add_argument("--table", default=TABLE)
    k.add_argument("--now")
    k.add_argument("--jira-bin")
    k.add_argument("--gh-bin", default="gh")
    b = sub.add_parser("check-body")
    b.add_argument("file")
    a = ap.parse_args(argv)
    if a.cmd == "check-body":
        with open(a.file, encoding="utf-8") as fh:
            problems = check_body(fh.read())
        for p in problems:
            print("check-body: %s" % p, file=sys.stderr)
        print("check-body: %s" % ("refused" if problems else "ok"))
        return 1 if problems else 0
    a.ledger = worker_ledger.ledger_path(a.ledger)
    try:
        if a.cmd == "closable":
            project = os.environ.get("JIRA_PROJECT_KEY", "")
            if not PROJECT.match(project):
                print("failure-router: JIRA_PROJECT_KEY is required (no default)", file=sys.stderr)
                return 1
            jbin = [a.jira_bin] if a.jira_bin else default_jira()
            print("\n".join(closable(a, load_table(a.table), project, jbin)))
            return 0
        return route(a)
    except (OSError, ValueError, KeyError) as e:
        print("failure-router: %s" % e, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
