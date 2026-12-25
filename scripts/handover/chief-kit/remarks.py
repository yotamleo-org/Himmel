#!/usr/bin/env python3
import argparse
import datetime
import fcntl
import json
import os
import pathlib
import re
import sqlite3
import subprocess
import sys

KIT = pathlib.Path(__file__).resolve().parent
REDACT = KIT.parent.parent / "lib" / "redact.sh"
TITLE = "Epoch % chief%"
STATES = ("open", "given", "done", "answered", "replaced")
NEEDS_PLACE = ("given", "done", "replaced")
PLACE = re.compile(
    r"[A-Z][A-Z0-9]*-\d+|(PR ?|#)\d+|(thread|mcp|message):\S+|decision \d+|[im]\d+|\S*/\S+"
)
REPEAT_MIN = 80
RESIDUE_MIN = 40


def fail(text):
    sys.exit("remarks: " + text)


def read(path):
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text().splitlines() if line]


def append(path, rows):
    with path.open("a") as out:
        for row in rows:
            out.write(json.dumps(row, ensure_ascii=False) + "\n")
        out.flush()
        os.fsync(out.fileno())


def flat(text):
    return " ".join(re.sub(r"</?pasted_content[^>]*>", " ", text).split())


def redact(text):
    done = subprocess.run(
        ["bash", "-c", '. "$1" && redact_high "$2" && printf x', "bash", str(REDACT), text],
        capture_output=True, text=True,
    )
    if done.returncode != 0 or not done.stdout.endswith("x"):
        fail("secret shapes could not be checked, nothing stored")
    return done.stdout[:-1]


def t3_store():
    store = pathlib.Path(os.environ.get("T3_USERDATA") or os.path.expanduser("~/.t3/userdata")) / "statev2.sqlite"
    return store, sqlite3.connect(store.resolve().as_uri() + "?mode=ro", uri=True)


def chief_session(session):
    _, db = t3_store()
    found = db.execute(
        "select t.title from orchestration_v2_projection_provider_threads p "
        "join orchestration_v2_projection_threads t on t.thread_id = p.thread_id "
        "where t.title like ? and json_extract(p.payload_json, '$.nativeThreadRef.nativeId') = ?",
        (TITLE, session),
    ).fetchone()
    return found is not None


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
    store = None
    try:
        store, db = t3_store()
        found = db.execute(
            "select m.thread_id, m.payload_json from orchestration_v2_projection_messages m "
            "join orchestration_v2_projection_threads t on t.thread_id = m.thread_id "
            "where t.title like ? and m.role = 'user' and m.created_at >= ? order by m.created_at, m.message_id",
            (TITLE, since),
        ).fetchall()
    except sqlite3.Error as error:
        fail(f"the T3 store {store} could not be read: {error}")
    for thread, payload in found:
        message = json.loads(payload)
        if message.get("createdBy") == "user" and not message.get("senderThreadId"):
            yield thread, message


def collect(bucket, since):
    path = bucket / "messages.jsonl"
    stored = read(path)
    meta = bucket / "since"
    since = since or (meta.read_text().strip() if meta.exists() else "")
    if not since:
        fail("the first collect needs --since <YYYY-MM-DDTHH:MM, UTC>")
    meta.write_text(since + "\n")
    known = {m["id"] for m in stored}
    new = []
    for thread, message in typed(since):
        if message["id"] in known:
            continue
        row = {
            "n": f"m{len(stored) + 1}",
            "id": message["id"],
            "thread": thread,
            "at": message["createdAt"],
            "text": redact(message.get("text") or ""),
        }
        names = [a.get("name") or a.get("id") for a in message.get("attachments") or []]
        if names:
            row["attachments"] = names
        link(row, stored)
        known.add(row["id"])
        stored.append(row)
        new.append(row)
    append(path, new)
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
    if len(rest.strip()) < RESIDUE_MIN:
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
    text = flat(text)
    return text if len(text) <= width else text[: width - 3] + "..."


def message_line(message):
    return f"NOT HANDLED {message['n']} {message['at'][5:16]} {short(message['text'])}"


def item_line(row):
    tail = "".join(f" {word} {row[key]}" for word, key in (("to", "to"), ("->", "where")) if row.get(key))
    return f"{row['state']} {row['item']} ({row['msg']}) {short(row['ask'], 90)}{tail}"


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
    if row["state"] in NEEDS_PLACE and not PLACE.fullmatch(row["where"]):
        fail(f"{row['state']} needs --where with a place to look: a ticket, PR, thread, decision, item or path")
    row["msg_id"] = next(m["id"] for m in messages if m["n"] == row["msg"])
    row["item"] = opt.item or f"i{len(rows) + 1}"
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


def brief(messages, rows):
    left = len(unhandled(messages, rows))
    still = sum(r["state"] == "open" for r in rows.values())
    head = f"{len(messages)} remarks, {left} not handled, {still} open"
    return "\n".join([head] + listing(messages, rows, limit=6))


def hook():
    if not chief_session(json.load(sys.stdin)["session_id"]):
        return
    bucket = handover_bucket()
    if not bucket:
        print("remarks: no single bucket holds them, run remarks.py brief --bucket <bucket>")
        return
    with (bucket / "remarks" / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        messages, _ = collect(bucket / "remarks", "")
        print("What Yotam typed, kept by code:")
        print(brief(messages, items(bucket / "remarks")))
        print(f"Row for one: python3 -I {__file__} row --bucket {bucket} --msg mN --ask '...' --state open")


def find(messages, rows, word):
    word = word.lower()
    hits = {m["n"] for m in messages if word in m["text"].lower()}
    hits |= {r["msg"] for r in rows.values() if word in (r["ask"] + " " + r["where"]).lower()}
    for message in messages:
        if message["n"] not in hits:
            continue
        extra = "".join(f" {key.replace('_', ' ')} {message[key]}" for key in ("repeat_of", "contains") if key in message)
        print(f"{message['n']} {message['at']} {message['thread']} {message['id']}{extra}")
        print(message["text"])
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
            print(f"remarks: not read at this start ({type(error).__name__}); run remarks.py brief")
        return
    if not opt.bucket:
        fail("--bucket is needed")
    if not os.path.isdir(opt.bucket):
        fail(f"bucket directory {opt.bucket} does not exist")
    bucket = pathlib.Path(opt.bucket).resolve() / "remarks"
    if bucket.is_relative_to(KIT.parents[2]):
        fail("these messages are private: the bucket must not be inside this checkout")
    bucket.mkdir(exist_ok=True)
    with (bucket / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if opt.command in ("collect", "brief"):
            messages, new = collect(bucket, opt.since)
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
            print(f"{len(new)} new; {brief(messages, rows).splitlines()[0]}; {repeats} repeats")
        else:
            print(brief(messages, rows))


if __name__ == "__main__":
    main()
