#!/usr/bin/env python3
"""scripts/eval/worker-digest/failure_review.py - the daily failure review.

One LLM-free pass over the worker-failures ledger: run the failure router, summarise the last 24 h,
write the digest, tell the operator in one Telegram line when something happened.

  failure_review.py [--live] [--ledger P] [--state P] [--log P] [--inbox P] [--table P] [--now ISO]
                    [--jira-bin P] [--out-dir D] [--vault V] [--notify-cmd C]

ROUTING: failure_router.py route, whose own window (14 d, >= threshold distinct workers) decides
recurrence. DRY-RUN BY DEFAULT: the router reads only, files nothing and calls no Jira. --live
routes for real (tickets, comments, memory-inbox candidates); the cadence passes it only when it
was armed with --live (judge note on PR #2020: burn in on dry-run before live filing).

DIGEST (the section "## Failure review"), over the ledger rows of the last 24 h:
  - top classes with their rows and workers, each (new) when the ledger has no earlier row of it,
    else (recurring);
  - what was routed (or would be, on a dry run), what the router skipped;
  - the trajectory signals, minus traj/claim-unverified and traj/red-before-green (unreliable), which are left out of every count;
  - the friction subsection, whose run also appends the friction eval-runs row (friction.py --record);
  - the eval feedback subsection (scripts/eval/lib/eval_feedback.py run): the change a result past its
    threshold raised and the before/after of an earlier change. Change records (HIMMEL_EVAL_CHANGES_LEDGER,
    default ~/.himmel/eval-changes.jsonl) are written on every run;
    the memory-inbox line of a learning change only on --live. FAILURE_REVIEW_FEEDBACK="" turns it off.
  Written to <out-dir>/failure-review-<local date>.md (the morning report reads it) and, with
  --vault, upserted into <vault>/50-Journal/Daily/<local date>.md. Beside the markdown the same figures go to
  <out-dir>/failure-review-<local date>.json: window {start, end}, mode, totals, classes[] (class,
  kind, rows, workers count, workers_sample of at most 5 names, recurring, route) and routing[] (decision, class,
  ticket, workers), for the report's table.
  out-dir: --out-dir, else $HIMMEL_FAILURE_REVIEW_DIR, else ~/.himmel/state/failure-review.

TELEGRAM: one line through the notifier (--notify-cmd, else $FAILURE_REVIEW_NOTIFY_CMD, else
scripts/luna/vault-stall-alert.sh, the existing operator DM path) when a live run routed something
or a class appeared that the ledger never saw before. A quiet day sends nothing. A dry run's
would-be routing does not send, nor does a live run's before the router's go file exists: the router keeps
no state on either, so it would repeat daily.
DELIVERY is kept in <state file>.notify.json beside the router state (--state, else
$HIMMEL_FAILURE_ROUTES_STATE, else ~/.himmel/state/failure-routes.json), under flock, temp then
rename: {pending, sent}. The router state advances before the send, so the line is saved in pending
as soon as the router returns, before the digest is written, and the next run sends it again until
one is delivered. The name appends to the whole state filename, so states differing only in extension
never share it; an older v1 <stem>.notify.json is moved to it (as v2) on first use. A delivered new
class is recorded in sent and not named again for 24 h; a failed send records nothing there. An
unreadable state file is kept aside as <file>.unreadable.<unique> and a fresh one started.

Exit 0 on a written digest, 1 when the router failed (the digest still says so), 2 on bad input,
3 when the Telegram line was due but not delivered (the digest is still written; the cadence alerts).
"""

import argparse
import contextlib
import fcntl
import io
import json
import os
import re
import subprocess
import sys
import tempfile
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "..", "lib"))
import eval_feedback  # noqa: E402
import failure_router  # noqa: E402

HEADING = "## Failure review"
EXCLUDED = {"traj/claim-unverified": "verify_before_claim", "traj/red-before-green": "red_before_green"}
ROUTED = ("filed", "commented", "reopened", "recurred-after-done", "would-file", "would-comment", "would-reopen")
LIVE_LINE = re.compile(r"^failure-router: (\S+) workers=(\d+) (\S+)(?: (\S+))?$")
REASON_LINE = re.compile(r"^failure-router: (\S+) reason: (.+)$")
TOP = 10
SAMPLE = 5
NOTIFIER = os.path.join(HERE, "..", "..", "luna", "vault-stall-alert.sh")


def worker_key(worker):
    m = re.match(r"^N(\d+)", worker)
    return (int(m.group(1)) if m else 0, worker)


def names_of(rows):
    """One name per session, in worker order."""
    return sorted({r["session"]: failure_router.label_of(r) for r in rows}.values(), key=worker_key)


def session_count(by_class):
    return len({r["session"] for rs in by_class.values() for r in rs})


def run_router(a):
    """(rc, decisions, inbox classes). Decisions are dicts {class, workers, decision, ticket}."""
    argv = ["route", "--now", failure_router.iso(a.now)]
    for flag, val in (("--ledger", a.ledger), ("--state", a.state), ("--log", a.log), ("--inbox", a.inbox),
                      ("--table", a.table), ("--jira-bin", a.jira_bin),
                      ("--gh-bin", os.environ.get("FAILURE_REVIEW_GH"))):
        if val:
            argv += [flag, val]
    if not a.live:
        argv.append("--dry-run")
    inbox = a.inbox or os.environ.get(failure_router.INBOX_ENV)
    before = inbox_lines(inbox)
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        rc = failure_router.main(argv)
    decisions, boxed = [], []
    for line in out.getvalue().splitlines():
        if a.live:
            m = LIVE_LINE.match(line)
            if m:
                decisions.append({"class": m.group(1), "workers": int(m.group(2)), "decision": m.group(3),
                                  "ticket": m.group(4)})
            m = REASON_LINE.match(line)
            if m and decisions and decisions[-1]["class"] == m.group(1):
                decisions[-1]["reason"] = m.group(2)
            continue
        try:
            d = json.loads(line)
        except ValueError:
            continue
        decisions.append(d)
        if d.get("inbox"):
            boxed.append(d["class"])
    if a.live:
        boxed = [ln.split(" ")[2] for ln in inbox_lines(inbox)[len(before):] if len(ln.split(" ")) > 2]
    return rc, decisions, boxed


def inbox_lines(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return [ln.rstrip("\n") for ln in fh if ln.startswith("- ")]
    except (OSError, TypeError):
        return []


def build(a, rows, seen_before, rc, decisions, boxed):
    """(section text, new classes)."""
    mode = "live" if a.live else "dry-run"
    since = a.now - timedelta(hours=24)
    out = [HEADING, "",
           "- window: %s to %s (24 h), mode: %s" % (failure_router.iso(since), failure_router.iso(a.now), mode)]
    fails = {c: r for c, r in rows.items() if c not in EXCLUDED}
    new = sorted(c for c, rs in fails.items() if not c.startswith("traj/") and c not in seen_before
                 and (not c.startswith("suite/") or any(failure_router.keep(r, "final_red") for r in rs)))
    n = sum(len(r) for r in fails.values())
    if not n:
        out.append("- no failures in the last 24 h")
    else:
        out.append("- failures: %d rows, %d classes, %d workers" % (n, len(fails), session_count(fails)))
    if rc != 0:
        out.append("- router: failed (rc %d), see the cadence log" % rc)

    classes = sorted((c for c in fails if not c.startswith("traj/")), key=lambda c: (-len(fails[c]), c))
    out += ["", "### Top classes", ""]
    for c in classes[:TOP]:
        names = names_of(fails[c])
        more = " and %d more" % (len(names) - SAMPLE) if len(names) > SAMPLE else ""
        out.append("- %s: %d rows, workers %s%s (%s)" % (c, len(fails[c]), ", ".join(names[:SAMPLE]), more,
                                                     "new" if c in new else "recurring"))
    if len(classes) > TOP:
        out.append("- and %d more classes" % (len(classes) - TOP))
    if not classes:
        out.append("- none")

    out += ["", "### Routing (%s)" % mode, ""]
    try:
        days = "%s d" % failure_router.load_table(a.table or failure_router.TABLE)["window_days"]
    except (OSError, ValueError, KeyError):
        days = "the router window"
    routed = [d for d in decisions if d["decision"] in ROUTED]
    skipped = [d for d in decisions if d["decision"].startswith("skipped:")]
    if routed:
        out += ["- %s %s%s (workers %d in %s)" % (d["decision"], d["class"], " " + d["ticket"] if d.get("ticket") else "",
                                               d["workers"], days) for d in routed]
    else:
        out.append("- routed: none")
    if boxed:
        out.append("- memory-inbox candidates: %s" % ", ".join(boxed))
    small = [d for d in skipped if d["decision"] == "skipped:under-bar"]
    if small:
        out.append("- under the bar, no ticket: %s" % ", ".join("%s (%d workers)" % (d["class"], d["workers"])
                                                             for d in small))
    later = [d["class"] for d in skipped if d["decision"] == "skipped:run-limit"]
    if later:
        out.append("- waiting for a later run: %s" % ", ".join(later))
    plain = [d for d in skipped if not d.get("reason") and d not in small and d["class"] not in later]
    if plain:
        out.append("- skipped: %s" % ", ".join("%s (%s)" % (d["class"], d["decision"][8:]) for d in plain))
    if skipped:
        why = {}
        for d in skipped:
            if d.get("reason"):
                why.setdefault((d["decision"][8:], d["reason"]), []).append(d["class"])
        out += ["- skipped, %s: %s: %s" % (k[0], k[1], ", ".join(v)) for k, v in why.items()]

    out += ["", "### Trajectory signals", ""]
    traj = sorted(c for c in fails if c.startswith("traj/"))
    out += ["- %s: %d" % (c, len(fails[c])) for c in traj] or ["- none"]
    out.append("- excluded for now: %s" % ", ".join(sorted(EXCLUDED.values())))
    route = {}
    for d in decisions:
        route.setdefault(d["class"], d["decision"])
    rows_json = []
    for c in classes:
        names = names_of(fails[c])
        rows_json.append({"class": c, "kind": c.split("/")[0], "rows": len(fails[c]), "workers": len(names),
                          "workers_sample": names[:SAMPLE], "recurring": c not in new,
                          "route": route.get(c) or route.get(failure_router.cause_of(c))})
    data = {"window": {"start": failure_router.iso(since), "end": failure_router.iso(a.now)}, "mode": mode,
            "totals": {"rows": n, "classes": len(fails),
                       "workers": session_count(fails)},
            "classes": rows_json,
            "routing": [{"decision": d["decision"], "class": d["class"], "ticket": d.get("ticket"),
                         "workers": d.get("workers")} for d in decisions]}
    return "\n".join(out) + "\n", new, n, len(fails), routed, boxed, data


TOP_NEW = 3


def count(n, one, many):
    return "%d %s" % (n, one if n == 1 else many)


def plain_line(day, live, n, k, filed, pending, fresh, rows, done, digest):
    """The one Telegram line: '<cadence>: <result>. Cause: <why>. Do: <step>. Log: <path>'."""
    result = "%s in %s over 24 h; %s" % (count(n, "failure", "failures"), count(k, "class", "classes"),
                                         "%s filed" % count(filed, "ticket", "tickets") if live else
                                         "dry run, nothing filed (%d would be)" % filed)
    if pending:
        result += "; undelivered earlier: %s" % ", ".join(pending)
    if fresh:
        top = sorted(fresh, key=lambda c: (-len(rows.get(c, [])), c))[:TOP_NEW]
        cause = "%s first seen today (a class is tool/kind of failure): %s%s" % (
            count(len(fresh), "new class", "new classes"),
            ", ".join("%s (%s)" % (c, count(len(rows.get(c, [])), "failure", "failures")) for c in top),
            " and %d more" % (len(fresh) - len(top)) if len(fresh) > len(top) else "")
        step = ("open the digest and triage what the router filed" if live and filed else
                "open the digest and file a ticket for any class that matters, else nothing")
    elif done:
        cause = "recurring classes reached the filing threshold"
        step = "triage the new tickets named in the digest" if live else "nothing"
    else:
        cause = "an earlier alert was not delivered"
        step = "nothing"
    return "failure review %s (%s): %s. Cause: %s. Do: %s. Log: %s" % (
        day, "live" if live else "dry-run", result, cause, step, digest)


def friction_part(a):
    """The friction subsection: refusals by source and class with the 7-day trend, from
    scripts/eval/friction/friction.py. FAILURE_REVIEW_FRICTION_CMD overrides the command (an empty value
    turns it off); a failure leaves one line and never fails the review."""
    cmd = os.environ.get("FAILURE_REVIEW_FRICTION_CMD")
    if cmd == "":
        return ""
    argv = cmd.split() if cmd else [sys.executable, "-I", os.path.join(HERE, "..", "friction", "friction.py"),
                                     "--repo", os.path.join(HERE, "..", "..", ".."), "--record"]
    try:
        r = subprocess.run(argv + ["--section", "--now", failure_router.iso(a.now)], capture_output=True,
                           text=True, timeout=120)
    except (OSError, subprocess.SubprocessError) as e:
        return "\n### Friction\n\n- unavailable: %s\n" % type(e).__name__
    if r.returncode != 0:
        return "\n### Friction\n\n- unavailable: rc %d\n" % r.returncode
    return "\n" + r.stdout


def feedback_part(a):
    """The eval feedback subsection: what eval_feedback.run wrote this run. A failure leaves one line and never
    fails the review."""
    if os.environ.get("FAILURE_REVIEW_FEEDBACK") == "":
        return ""
    inbox = (a.inbox or os.environ.get(failure_router.INBOX_ENV)) if a.live else None
    try:
        recs = eval_feedback.run(inbox=inbox)
    except (OSError, ValueError, KeyError) as e:
        return "\n### Eval feedback\n\n- unavailable: %s\n" % type(e).__name__
    lines = ["- %s" % eval_feedback.describe(r) for r in recs] or ["- no change and nothing to re-measure"]
    return "\n### Eval feedback\n\n" + "\n".join(lines) + "\n"


def closable_part(a):
    """The tickets a person can close, on a live run only: a dry run makes no Jira call."""
    project = os.environ.get("JIRA_PROJECT_KEY", "")
    if not a.live or not failure_router.PROJECT.match(project):
        return ""
    ask = argparse.Namespace(now=failure_router.iso(a.now), ledger=a.ledger, state=state_file(a),
                             log=a.log or os.environ.get(failure_router.LOG_ENV)
                             or os.path.expanduser("~/.himmel/state/failure-routes.log.jsonl"),
                             gh_bin=os.environ.get("FAILURE_REVIEW_GH") or "gh")
    try:
        lines = failure_router.closable(ask, failure_router.load_table(a.table or failure_router.TABLE), project,
                                        [a.jira_bin] if a.jira_bin else failure_router.default_jira())
    except (OSError, ValueError, KeyError) as e:
        lines = ["- unavailable: %s" % type(e).__name__]
    return "\n### Can close (a person closes these; this review closes none)\n\n" + "\n".join(lines) + "\n"


def state_file(a):
    return os.path.abspath(a.state or os.environ.get(failure_router.STATE_ENV) or os.path.expanduser(
        "~/.himmel/state/failure-routes.json"))


def notify_path(a):
    return state_file(a) + ".notify.json"


def legacy_notify_path(a):
    return os.path.splitext(state_file(a))[0] + ".notify.json"


def load_notify(path):
    """(state, ok). A missing file is an empty state; anything unreadable is not ok."""
    if not os.path.exists(path):
        return {"v": 2, "pending": [], "sent": {}}, True
    try:
        with open(path, encoding="utf-8") as fh:
            s = json.load(fh)
        if not (isinstance(s, dict) and isinstance(s.get("pending"), list) and isinstance(s.get("sent"), dict)
                and all(isinstance(p, str) for p in s["pending"])):
            return None, False
        return s, True
    except (OSError, ValueError):
        return None, False


def write_atomic(path, text):
    d = os.path.dirname(os.path.abspath(path))
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".failure-review.", dir=d)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write(text)
    os.replace(tmp, path)


def upsert(note, section):
    """Replace the note's "## Failure review" section (up to the next "## " heading), else append it."""
    lines = note.split("\n")
    start = next((i for i, ln in enumerate(lines) if ln.rstrip() == HEADING), None)
    if start is None:
        return note.rstrip("\n") + "\n\n" + section
    end = next((i for i in range(start + 1, len(lines)) if lines[i].startswith("## ")), len(lines))
    tail = "\n".join(lines[end:])
    return "\n".join(lines[:start]) + "\n" + section + ("\n" + tail if tail else "")


def daily_note(vault, day, section):
    path = os.path.join(vault, "50-Journal", "Daily", "%s.md" % day)
    if os.path.isfile(path):
        with open(path, encoding="utf-8") as fh:
            note = fh.read()
    else:
        try:
            with open(os.path.join(vault, "_Templates", "Daily-Note.md"), encoding="utf-8") as fh:
                note = fh.read().replace("{{date}}", day)
        except OSError:
            note = "---\ndate: %s\ntype: daily\n---\n\n# %s\n" % (day, day)
    write_atomic(path, upsert(note, section))
    return path


def write_outputs(a, day, section, data):
    digest = os.path.join(a.out_dir, "failure-review-%s.md" % day)
    write_atomic(digest, section)
    print("failure-review: wrote %s" % digest)
    sidecar = os.path.join(a.out_dir, "failure-review-%s.json" % day)
    write_atomic(sidecar, json.dumps(data, indent=1) + "\n")
    print("failure-review: wrote %s" % sidecar)
    if a.vault:
        print("failure-review: daily note %s" % daily_note(a.vault, day, section))


def main(argv=None):
    ap = argparse.ArgumentParser(prog="failure_review.py", description=__doc__.split("\n")[0])
    ap.add_argument("--live", action="store_true")
    for f in ("--ledger", "--state", "--log", "--inbox", "--table", "--now", "--jira-bin", "--vault"):
        ap.add_argument(f)
    ap.add_argument("--out-dir", default=os.environ.get("HIMMEL_FAILURE_REVIEW_DIR")
                    or os.path.expanduser("~/.himmel/state/failure-review"))
    ap.add_argument("--notify-cmd", default=os.environ.get("FAILURE_REVIEW_NOTIFY_CMD") or NOTIFIER)
    a = ap.parse_args(argv)
    try:
        a.now = failure_router.now_utc(a.now)
    except ValueError:
        print("failure-review: --now %r is not an ISO time" % a.now, file=sys.stderr)
        return 2
    day = a.now.astimezone().strftime("%Y-%m-%d")
    ledger = failure_router.worker_ledger.ledger_path(a.ledger)
    since = a.now - timedelta(hours=24)
    try:
        rows = failure_router.read_ledger(ledger, since, a.now)
        older = failure_router.read_ledger(ledger, datetime(1970, 1, 1, tzinfo=timezone.utc),
                                           since - timedelta(microseconds=1))
    except OSError as e:
        print("failure-review: cannot read the ledger: %s" % e, file=sys.stderr)
        return 2
    a.ledger = ledger
    rc, decisions, boxed = run_router(a)
    section, new, n, k, routed, boxed, data = build(a, rows, set(older), rc, decisions, boxed)
    section += closable_part(a)
    section += friction_part(a)
    section += feedback_part(a)
    npath = notify_path(a)
    os.makedirs(os.path.dirname(npath), exist_ok=True)
    with open(npath + ".lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        legacy = legacy_notify_path(a)
        # Only a v1 file is legacy: every file this version writes is v2, so another state's new sidecar that
        # happens to carry this legacy name (routes.json.notify.json for routes.json.state) is never taken.
        # Sibling states share the legacy file but not npath's lock, so the carry is serialised by a second lock
        # on the legacy name (always taken after npath's, never before: no cycle) and the file re-read under it.
        # An extensionless state names the same file both ways: nothing to carry, and a second lock would self-deadlock.
        if legacy != npath and not os.path.exists(npath):
            with open(legacy + ".lock", "a") as llock:
                fcntl.flock(llock, fcntl.LOCK_EX)
                old, old_ok = load_notify(legacy)
                if old_ok and old.get("v") == 1 and os.path.exists(legacy):
                    old["v"] = 2
                    write_atomic(npath, json.dumps(old, indent=1, sort_keys=True) + "\n")
                    os.unlink(legacy)
        ns, ns_ok = load_notify(npath)
        if not ns_ok:
            # Kept aside under a unique name, never overwritten; a fresh state keeps this run's undelivered lines.
            fd, kept = tempfile.mkstemp(prefix=os.path.basename(npath) + ".unreadable.", dir=os.path.dirname(npath))
            os.close(fd)
            os.replace(npath, kept)
            print("failure-review: %s is unreadable; kept as %s" % (npath, kept), file=sys.stderr)
            ns = {"v": 2, "pending": [], "sent": {}}
        ns["v"] = 2
        sent = {}
        for c, t in ns["sent"].items():
            try:
                if failure_router.now_utc(t) >= since:
                    sent[c] = t
            except (AttributeError, TypeError, ValueError):
                pass
        # What this run has to say: its live routing, and the new classes not yet delivered in the window.
        done = (["%s %s%s" % (d["decision"], d["class"], " " + d["ticket"] if d.get("ticket") else "")
                 for d in routed] + ["inbox %s" % c for c in boxed]) \
            if a.live and os.path.isfile(failure_router.go_path()) else []
        fresh = [c for c in new if c not in sent]
        pending = [p for p in ns["pending"] if p not in done and p not in ["new %s" % c for c in fresh]]
        line = None
        if done or fresh or pending:
            line = plain_line(day, a.live, n, k, len([d for d in decisions if d["decision"] == ("filed" if a.live else "would-file")]),
                              pending, fresh, rows, bool(done), os.path.join(a.out_dir, "failure-review-%s.md" % day))
            # Saved as soon as the router returns: a run that dies before or during the send leaves its line.
            ns["pending"] = pending + done + ["new %s" % c for c in fresh]
            ns["sent"] = sent
            write_atomic(npath, json.dumps(ns, indent=1, sort_keys=True) + "\n")
        write_outputs(a, day, section, data)
        if line:
            try:
                ok = subprocess.run([a.notify_cmd, line], capture_output=True, timeout=60,
                                    env=dict(os.environ, HIMMEL_ALERT_KIND="failure-review")).returncode == 0
            except (OSError, subprocess.SubprocessError):
                ok = False
            print("failure-review: telegram %s" % ("sent" if ok else "NOT delivered"),
                  file=sys.stdout if ok else sys.stderr)
            if ok:
                ns["pending"] = []
                for c in fresh + [p[4:] for p in pending if p.startswith("new ")]:
                    sent[c] = failure_router.iso(a.now)
                write_atomic(npath, json.dumps(ns, indent=1, sort_keys=True) + "\n")
            if rc == 0 and not ok:
                return 3
    return 1 if rc != 0 else 0


if __name__ == "__main__":
    sys.exit(main())
