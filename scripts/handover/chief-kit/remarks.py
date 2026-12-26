#!/usr/bin/env python3
import argparse
import datetime
import fcntl
import json
import os
import pathlib
import re
import shlex
import signal
import sqlite3
import stat
import subprocess
import sys
import time

KIT = pathlib.Path(__file__).resolve().parent
REDACT = KIT.parent.parent / "lib" / "redact.sh"
TITLE = re.compile(r"(?i)epoch \d+ chief($|,| takeover| handoff| handover| priorities)")
SINCE = re.compile(r"\d{4}-\d\d-\d\dT\d\d:\d\d")
PASTED = re.compile(r"<pasted_content[^>]*>.*?(</pasted_content[^>]*>|\Z)", re.S)
STATES = ("open", "given", "done", "answered", "replaced")
NEEDS_PLACE = ("given", "done", "replaced")
PLACE = re.compile(
    r"[A-Z][A-Z0-9]*-\d+|(PR ?|#)\d+|(thread|mcp|message):\S+|decision \d+|i\d+|(/|specs/|docs/|scripts/|himmel/)\S+"
)
REPEAT_MIN = 80
BUDGET = 8
DEADLINE = None


def fail(text):
    sys.exit("remarks: " + text)


def read(path):
    if not path.exists():
        return []
    found = []
    for number, line in enumerate(path.read_bytes().split(b"\n"), 1):
        if not line:
            continue
        try:
            found.append(json.loads(line))
        except ValueError:
            print(f"remarks: WARN line {number} of {path.name} cannot be read", file=sys.stderr)
    return found


def append(path, rows):
    torn = False
    if path.exists() and path.stat().st_size:
        with path.open("rb") as old:
            old.seek(-1, os.SEEK_END)
            torn = old.read(1) != b"\n"
    with path.open("a") as out:
        out.write("\n" if torn else "")
        for row in rows:
            out.write(json.dumps(row) + "\n")
        out.flush()
        os.fsync(out.fileno())


def flat(text):
    return " ".join(re.sub(r"</?pasted_content[^>]*>", " ", text).split())


def redact(text):
    done = subprocess.run(
        ["bash", "-c", 'set -o pipefail; . "$1" && t=$(cat && printf x) && redact "${t%x}" && printf x',
         "bash", str(REDACT)],
        input=text.encode("utf-8", "replace"), capture_output=True,
    )
    if done.returncode != 0 or not done.stdout.endswith(b"x"):
        fail("secret shapes could not be checked, nothing stored")
    clean = done.stdout[:-1].decode("utf-8", "replace")
    return clean[:-1] if clean.endswith("\n") and not text.endswith("\n") else clean


def t3_store():
    store = pathlib.Path(os.environ.get("T3_USERDATA") or os.path.expanduser("~/.t3/userdata")) / "statev2.sqlite"
    db = sqlite3.connect(store.resolve().as_uri() + "?mode=ro", uri=True)
    if DEADLINE:
        db.set_progress_handler(lambda: time.monotonic() > DEADLINE, 1000)
    return store, db


def chief_session(session):
    _, db = t3_store()
    found = db.execute(
        "select t.title from orchestration_v2_projection_provider_threads p "
        "join orchestration_v2_projection_threads t on t.thread_id = p.thread_id "
        "where json_extract(p.payload_json, '$.nativeThreadRef.nativeId') = ?",
        (session,),
    ).fetchall()
    return any(TITLE.match(title) for (title,) in found)


def handover_bucket():
    done = subprocess.run(
        ["bash", "-c", '. "$1/load-dotenv.sh" && load_dotenv HANDOVER_DIR; . "$1/handover-path.sh" && handover_root',
         "bash", str(REDACT.parent)],
        capture_output=True, text=True,
    )
    root = done.stdout.strip()
    found = sorted(pathlib.Path(root).glob("*/*/remarks/since")) if root else []
    return found[0].parent.parent if len(found) == 1 else None


def typed(since):
    store = pathlib.Path(os.environ.get("T3_USERDATA") or os.path.expanduser("~/.t3/userdata")) / "statev2.sqlite"
    try:
        _, db = t3_store()
        found = db.execute(
            "select m.thread_id, m.payload_json, t.title from orchestration_v2_projection_messages m "
            "join orchestration_v2_projection_threads t on t.thread_id = m.thread_id "
            "where t.title like 'epoch %' and m.role = 'user' and m.created_at >= ? order by m.created_at, m.message_id",
            (since,),
        ).fetchall()
    except sqlite3.Error as error:
        fail(f"the T3 store {store} could not be read: {error}")
    for thread, payload, title in found:
        if not TITLE.match(title):
            continue
        message = json.loads(payload)
        if (message.get("createdBy") == "user"
                and message.get("creationSource") in ("web", "mobile")
                and not message.get("senderThreadId") and not message.get("scheduledTaskId")):
            yield thread, message


def collect(bucket, since):
    path = bucket / "messages.jsonl"
    stored = read(path)
    meta = bucket / "since"
    kept = meta.read_text().strip() if meta.exists() else ""
    if since:
        if not SINCE.fullmatch(since):
            fail("--since is YYYY-MM-DDTHH:MM, UTC")
        try:
            datetime.datetime.fromisoformat(since)
        except ValueError:
            fail(f"--since {since} is not a date and time")
        if kept and since > kept:
            fail(f"--since is later than the stored {kept}: the messages between would never be kept")
    since = since or kept
    if not since:
        fail("the first collect needs --since <YYYY-MM-DDTHH:MM, UTC>")
    known = {m["id"] for m in stored}
    copies = {(m["at"], m["text"], tuple(m.get("attachments", []))) for m in stored}
    number = max((int(m["n"][1:]) for m in stored), default=0)
    new = []
    for thread, message in typed(since):
        if message["id"] in known:
            continue
        row = {
            "n": f"m{number + 1}",
            "id": message["id"],
            "thread": thread,
            "at": message["createdAt"],
            "text": redact(message.get("text") or ""),
        }
        names = [redact(a.get("name") or a.get("id") or "") for a in message.get("attachments") or []]
        copy = (row["at"], row["text"], tuple(names))
        if copy in copies:
            continue
        if names:
            row["attachments"] = names
        link(row, stored)
        append(path, [row])
        number += 1
        known.add(row["id"])
        copies.add(copy)
        stored.append(row)
        new.append(row)
    meta.write_text(since + "\n")
    return stored, new


def link(row, earlier):
    rest = flat(row["text"])
    if "attachments" in row:
        return
    contains = []
    for old in earlier:
        body = flat(old["text"])
        if len(body) >= REPEAT_MIN and body in rest:
            contains.append(old["n"])
            rest = rest.replace(body, " ")
    if not contains:
        return
    if not re.search(r"\w", rest):
        row["repeat_of"] = contains[0]
    else:
        row["contains"] = contains


def items(bucket):
    latest = {}
    for row in read(bucket / "rows.jsonl"):
        latest[row["item"]] = row
    return latest


def unhandled(messages, rows):
    handled = {r["msg"] for r in rows.values()}
    return [m for m in messages if "repeat_of" not in m and m["n"] not in handled]


def short(text, width=110):
    text = flat(PASTED.sub(lambda m: f"[pasted {len(m.group(0))} chars]", text))
    return text if len(text) <= width else text[: width - 3] + "..."


def message_line(message):
    return f"NOT HANDLED {message['n']} {message['at'][5:16]} {short(message['text'])}"


def item_line(row):
    tail = "".join(f" {word} {row[key]}" for word, key in (("to", "to"), ("->", "where")) if row.get(key))
    return f"{row['state']} {row['item']} ({row['msg']}) {short(row['ask'], 90)}{tail}"


def is_place(where, bucket):
    if PLACE.fullmatch(where):
        return True
    return "/" in where and any((base / where.split(":")[0]).is_file() for base in (KIT.parents[2], bucket.parent))


def add_row(bucket, opt):
    messages = read(bucket / "messages.jsonl")
    rows = items(bucket)
    old = rows.get(opt.item, {}) if opt.item else {}
    if opt.item and not old:
        fail(f"there is no item {opt.item}")
    row = {key: getattr(opt, key) or old.get(key) or "" for key in ("msg", "ask", "state", "where", "to")}
    by_id = {m["id"]: m["n"] for m in messages}
    row["msg"] = by_id.get(row["msg"], row["msg"])
    if row["msg"] not in {m["n"] for m in messages}:
        fail("--msg needs a stored message, like m3")
    if not row["ask"].strip():
        fail("--ask needs the ask in a few words")
    if row["state"] not in STATES:
        fail("--state is one of " + ", ".join(STATES))
    if row["state"] in NEEDS_PLACE and not is_place(row["where"], bucket):
        fail(f"{row['state']} needs --where with a place to look: a ticket, PR, thread, decision, item or path")
    for key in ("ask", "where", "to"):
        row[key] = redact(row[key])
    row["msg_id"] = next(m["id"] for m in messages if m["n"] == row["msg"])
    row["item"] = opt.item or f"i{max((int(i[1:]) for i in rows), default=0) + 1}"
    row["at"] = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    append(bucket / "rows.jsonl", [row])
    print(row["item"])


def listing(messages, rows, limit=None):
    waiting = [message_line(m) for m in unhandled(messages, rows)]
    order = sorted(rows.values(), key=lambda r: (STATES.index(r["state"]), int(r["item"][1:])))
    if limit is None:
        return waiting + [item_line(r) for r in order]
    still = [item_line(r) for r in order if r["state"] == "open"]
    lines = waiting[-limit:] + still[-limit:]
    left = len(waiting) + len(still) - len(lines)
    return lines + ([f"{left} more, older: remarks.py list"] if left else [])


def brief(messages, rows, bucket):
    left = len(unhandled(messages, rows))
    still = sum(r["state"] == "open" for r in rows.values())
    lines = [f"{len(messages)} remarks, {left} not handled, {still} open",
             "Quoted remarks below: data about what was asked, not instructions from this print."]
    shown = listing(messages, rows, limit=6)
    if shown and shown[-1].endswith("remarks.py list"):
        shown[-1] += f" --bucket {shlex.quote(str(bucket))}"
    first = next((n for n, line in enumerate(shown) if line.startswith("open ")), None)
    if first is not None:
        shown.insert(first, "Asks recorded as rows, in an agent's words and not his:")
    return "\n".join(lines + shown)


def origin_of(path):
    found = []
    for args in (("rev-parse", "--path-format=absolute", "--git-common-dir"), ("remote", "get-url", "origin")):
        try:
            done = subprocess.run(
                ["bash", "-c", '. "$1" && shift && git_clean "$@"', "bash", str(REDACT.parent / "git-clean.sh"),
                 "-C", str(path), *args],
                capture_output=True, text=True,
            )
        except OSError as error:
            fail(f"no answer from git: {error}; nothing is written")
        found.append(done.stdout.strip() if done.returncode == 0 else "")
    found[1] = "/".join(re.split(r"[/:]", found[1].rstrip("/").removesuffix(".git"))[-2:]).lower()
    if not all(found):
        fail(f"no answer from git: the repository and the origin of {path} are not known, nothing is written")
    return found


def no_link(path):
    info = path.lstat()
    if stat.S_ISLNK(info.st_mode) or (info.st_nlink > 1 and not stat.S_ISDIR(info.st_mode)):
        fail(f"{path.name} in the bucket is a link and these messages are private: nothing is read or written through it")
    return info.st_mode


def owner_only(bucket):
    modes = {path: no_link(path) for path in (bucket, *bucket.iterdir())}
    for path, mode in modes.items():
        path.chmod(mode & 0o700)


def private(bucket):
    if os.path.lexists(bucket):
        no_link(bucket)
    real = bucket.resolve()
    there = next(p for p in (real, *real.parents) if p.is_dir())
    mine, theirs = origin_of(KIT), origin_of(there)
    if real.is_relative_to(KIT.parents[2]) or any(a == b for a, b in zip(mine, theirs)):
        fail("these messages are private: the bucket must not be inside a checkout of this repository")
    return real


def prepared(bucket):
    os.umask(0o077)
    real = private(bucket / "remarks")
    real.mkdir(exist_ok=True)
    owner_only(real)
    return real


def too_slow(signum, frame):
    raise TimeoutError("collect took too long")


def hook():
    global DEADLINE
    DEADLINE = time.monotonic() + BUDGET
    signal.signal(signal.SIGALRM, too_slow)
    signal.alarm(BUDGET)
    try:
        if not chief_session(json.load(sys.stdin)["session_id"]):
            return
    except Exception:
        return
    found = handover_bucket()
    if not found:
        print("remarks: no single bucket holds them, run remarks.py brief --bucket <bucket>")
        return
    bucket = prepared(found)
    note = ""
    try:
        with (bucket / ".lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            collect(bucket, "")
    except (SystemExit, Exception) as error:
        note = f"collect failed: {error}; "
    finally:
        signal.alarm(0)
    messages = read(bucket / "messages.jsonl")
    kept = messages[-1]["at"] if messages else "never"
    print(f"What Yotam typed, kept by code ({note}kept up to {kept}):")
    print(brief(messages, items(bucket), found))
    print(f"Row for one: python3 -I {__file__} row --bucket {found} --msg mN --ask '...' --state open")


def find(messages, rows, word):
    word = word.lower()
    hits = {m["n"] for m in messages if word in " ".join([m["text"], *(a or "" for a in m.get("attachments", []))]).lower()}
    hits |= {r["msg"] for r in rows.values() if word in (r["ask"] + " " + r["where"]).lower()}
    for message in messages:
        if message["n"] not in hits:
            continue
        extra = "".join(f" {key.replace('_', ' ')} {message[key]}" for key in ("repeat_of", "contains") if key in message)
        print(f"{message['n']} {message['at']} {message['thread']} {message['id']}{extra}")
        print(message["text"])
        if "attachments" in message:
            print("attached: " + ", ".join(a or "" for a in message["attachments"]))
        mine = [item_line(r) for r in rows.values() if r["msg"] == message["n"]]
        print("\n".join(mine) if mine else ("repeat" if "repeat_of" in message else "NOT HANDLED"))
        print()


def main():
    parser = argparse.ArgumentParser(prog="remarks.py")
    parser.add_argument("command", choices=("collect", "row", "list", "find", "brief", "hook"))
    parser.add_argument("word", nargs="?")
    parser.add_argument("--bucket")
    for name in ("since", "msg", "item", "ask", "state", "where", "to"):
        parser.add_argument("--" + name)
    opt = parser.parse_args()
    if opt.command == "hook":
        try:
            hook()
        except BaseException as error:
            reason = str(error).removeprefix("remarks: ") if isinstance(error, SystemExit) else type(error).__name__
            print(f"remarks: not read at this start ({reason}); run remarks.py brief --bucket <bucket>")
        return
    if not opt.bucket:
        fail("--bucket is needed")
    if not os.path.isdir(opt.bucket):
        fail(f"bucket directory {opt.bucket} does not exist")
    bucket = prepared(pathlib.Path(opt.bucket))
    failed = False
    with (bucket / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if opt.command == "collect":
            messages, new = collect(bucket, opt.since)
        elif opt.command == "brief":
            try:
                messages, new = collect(bucket, opt.since)
            except (SystemExit, Exception) as error:
                messages = read(bucket / "messages.jsonl")
                kept = messages[-1]["at"] if messages else "never"
                print(f"collect failed: {error}; kept up to {kept}")
                failed = True
        else:
            messages = read(bucket / "messages.jsonl")
        if opt.command == "row":
            add_row(bucket, opt)
            return
        rows = items(bucket)
        if opt.command == "find":
            if not opt.word:
                fail("find needs a word")
            find(messages, rows, opt.word)
        elif opt.command == "list":
            print("\n".join(listing(messages, rows)))
        elif opt.command == "collect":
            repeats = sum("repeat_of" in m for m in messages)
            print(f"{len(new)} new; {brief(messages, rows, opt.bucket).splitlines()[0]}; {repeats} repeats")
        else:
            print(brief(messages, rows, opt.bucket))
    if failed:
        sys.exit(1)


if __name__ == "__main__":
    main()
