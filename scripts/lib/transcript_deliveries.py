#!/usr/bin/env python3
"""scripts/lib/transcript_deliveries.py - the one classifier of what reached a session from its chief or operator.

Each main-chain row of a session transcript becomes one item with a kind. Whether an item is eligible
for a hop brief and whether it counts as a delivery depends on the session's chief names, which the
caller passes in; this module reads no handover doc except through chief_names(doc).

  python3 -I transcript_deliveries.py --count <jsonl>...   counts per kind, no text

Exit: 0 ok, 2 usage, 3 an unreadable transcript.
"""

import importlib.util
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))

BUS_HEAD = re.compile(r"^bus #\d+ (data )?from (\S+?)( re #\d+)?:(?= |$)", re.M)
READ_PREFIX = "data (not a ruling): "
BUS_READ_TOOL = "mcp__himmel-bus__read"
WAKE_LINE = "You have unread himmel messages: read your inbox now."
OLD_WAKE_LINE = "You have unread himmel messages: call mcp__himmel-bus__read now."
CROSS_SESSION_STARTS = ("Another Claude session sent a message:", "<cross-session-message")
MONITOR_STARTS = ("<task-notification>", "[SYSTEM NOTIFICATION", "[Cross-session idle notice]")
T3_RELAY_HEAD = '[T3 Code: the agent in T3 thread "{thread}" sent this message, not the user.]'
T3_TOOLS_HEAD = "[T3 Code: this message came through T3 Code's tools, not from the user typing in this chat.]"
T3_RELAY_START = '[T3 Code: the agent in T3 thread "'
T3_TOOLS_START = "[T3 Code: this message came through T3 Code's tools"
T3_RELAY_RE = re.compile(r'^\[T3 Code: the agent in T3 thread "([^"\n]+)" sent this message')
CS_TAG = re.compile(r"<cross-session-message\b[^>]*>")
FROM_NAME = re.compile(r'\sfrom-name="([^"]*)"')
CHIEF_CLAUSE = "your chief is **`{chief}`**"
CHIEF_CLAUSE_RE = re.compile(r"your chief is \*\*`([A-Za-z0-9][A-Za-z0-9._-]*)`\*\*")
SUCCESSION = "^SUCCESSION accepted: ([A-Za-z0-9][A-Za-z0-9._-]*) replaces [A-Za-z0-9][A-Za-z0-9._-]*$"
SUCCESSION_BULLET = re.compile(
    r"^- (?:[0-9][0-9]:[0-9][0-9] )?(?:LIVE — )?SUCCESSION accepted: "
    r"(`[A-Za-z0-9_.-]+`|[A-Za-z0-9_.-]+) replaces (`[A-Za-z0-9_.-]+`|[A-Za-z0-9_.-]+)\s*$")

KINDS = {
    "operator": (True, True),
    "bus-trusted": (True, True),
    "bus-data": (True, False),
    "bus-read": (True, True),
    "assistant": (True, False),
    "unreadable-sender": (False, False),
    "hand-back": (False, False),
    "hook-context": (False, False),
    "bus-list": (False, False),
    "wake": (False, False),
    "meta": (False, False),
    "local-command": (False, False),
    "task-notification": (False, False),
    "monitor": (False, False),
    "tool-result": (False, False),
    "other": (False, False),
}
ANY_CHIEF = object()

_inventory = None


def _inv():
    global _inventory
    if _inventory is None:
        path = os.path.join(HERE, "..", "eval", "chief-load-inventory.py")
        spec = importlib.util.spec_from_file_location("chief_load_inventory", path)
        _inventory = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(_inventory)
    return _inventory


def classify_trigger(text):
    return _inv().classify_trigger(text)


def row_sender_known(d):
    """True only when the row itself proves a human sent it (origin.kind human, no senderUnknown flag): the one
    positive operator signal, shared with the eval readers."""
    return _inv().row_sender_known(d)


class Item:
    __slots__ = ("row", "kind", "sender", "text", "untrusted")

    def __init__(self, row, kind, text, sender=None, untrusted=False):
        self.row, self.kind, self.text, self.sender, self.untrusted = row, kind, text, sender, untrusted

    @property
    def id(self):
        return "L%d" % self.row

    def eligible(self, chiefs):
        if self.kind == "cross-session":
            return True
        return KINDS[self.kind][0]

    def delivery(self, chiefs):
        if self.kind == "cross-session":
            return chiefs is ANY_CHIEF or self.sender in (chiefs or ())
        return KINDS[self.kind][1]

    def sender_known(self, chiefs):
        return self.delivery(chiefs) and self.kind != "bus-read"


def sort_user_text(text, meta, sender_known=False):
    if text in (WAKE_LINE, OLD_WAKE_LINE):
        return "wake", None
    if text.startswith(CROSS_SESSION_STARTS):
        tag = CS_TAG.search(text)
        if tag:
            m = FROM_NAME.search(tag.group(0))
            if m and m.group(1):
                return "cross-session", m.group(1)
            return "unreadable-sender", None
    if meta:
        return "meta", None
    if text.startswith(T3_RELAY_START):
        m = T3_RELAY_RE.match(text)
        return ("cross-session", m.group(1)) if m else ("unreadable-sender", None)
    if text.startswith(T3_TOOLS_START):
        return "unreadable-sender", None
    if text.startswith(MONITOR_STARTS):
        return "monitor", None
    trig = classify_trigger(text)
    if trig == "task-notification":
        return "task-notification", None
    if trig == "subagent-hand-back":
        return "hand-back", None
    if trig == "local-command":
        return "local-command", None
    return ("operator", None) if sender_known else ("unreadable-sender", None)


def _result_text(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(str(b.get("text", "")) for b in content if isinstance(b, dict) and b.get("type") == "text")
    return ""


def read_rows(path, upto=None):
    """-> [(row number from 1, record)] of the main chain; upto stops after that row number."""
    out = []
    with open(path, encoding="utf-8", errors="replace") as f:
        for n, line in enumerate(f, 1):
            if upto is not None and n > upto:
                break
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if isinstance(d, dict) and not d.get("isSidechain"):
                out.append((n, d))
    return out


def classify_rows(rows):
    """-> (items, calls): one Item per row that carries text; calls maps tool_use id -> (row, name, input)."""
    items, calls = [], {}
    for n, d in rows:
        t = d.get("type")
        att = d.get("attachment") if isinstance(d.get("attachment"), dict) else {}
        if t == "assistant":
            content = (d.get("message") or {}).get("content")
            texts = []
            for b in content if isinstance(content, list) else []:
                if not isinstance(b, dict):
                    continue
                if b.get("type") == "text" and b.get("text"):
                    texts.append(str(b["text"]))
                elif b.get("type") == "tool_use":
                    calls[b.get("id")] = (n, b.get("name"), b.get("input") if isinstance(b.get("input"), dict) else {})
            if isinstance(content, str) and content:
                texts.append(content)
            if texts:
                items.append(Item(n, "assistant", "\n".join(texts)))
        elif t == "user":
            content = (d.get("message") or {}).get("content")
            meta = bool(d.get("isMeta") or d.get("isCompactSummary"))
            if isinstance(content, list) and any(isinstance(b, dict) and b.get("type") == "tool_result" for b in content):
                for b in content:
                    if not isinstance(b, dict) or b.get("type") != "tool_result":
                        continue
                    call = calls.get(b.get("tool_use_id"))
                    text = _result_text(b.get("content"))
                    if call and call[1] == BUS_READ_TOOL:
                        if "n" in call[2] and text.startswith(READ_PREFIX):
                            items.append(Item(n, "bus-read", text, untrusted=True))
                        else:
                            items.append(Item(n, "bus-list", text, untrusted=True))
                    else:
                        items.append(Item(n, "tool-result", text, untrusted=True))
                continue
            if isinstance(content, str):
                text = content
            elif isinstance(content, list):
                text = _result_text(content)
            else:
                text = ""
            if not text:
                items.append(Item(n, "other", ""))
                continue
            kind, sender = sort_user_text(text, meta, row_sender_known(d))
            items.append(Item(n, kind, text, sender))
        elif t == "attachment" and att.get("type") == "queued_command":
            text = att.get("prompt") if isinstance(att.get("prompt"), str) else ""
            meta = bool(att.get("isMeta") or d.get("isMeta") or d.get("isCompactSummary"))
            kind, sender = sort_user_text(text, meta, row_sender_known(d)) if text else ("other", None)
            items.append(Item(n, kind, text, sender))
        elif t == "attachment" and att.get("type") == "hook_additional_context":
            content = att.get("content")
            text = "\n".join(str(x) for x in content) if isinstance(content, list) else str(content or "")
            heads = BUS_HEAD.findall(text)
            trusted = [h for h in heads if not h[0]]
            if trusted:
                items.append(Item(n, "bus-trusted", text, trusted[-1][1]))
            elif heads:
                items.append(Item(n, "bus-data", text))
            else:
                items.append(Item(n, "hook-context", text))
    return items, calls


def classify(rows, chiefs):
    items, _ = classify_rows(rows)
    return [(it, it.eligible(chiefs), it.delivery(chiefs)) for it in items]


def chief_names(doc_text):
    """The worker's chain of chiefs, oldest first: the doc's chief clause, then each accepted succession
    after `## Results` (to the end of the doc) whose replaced name is already in the chain."""
    chain = []
    for line in doc_text.splitlines():
        if line.startswith("> | "):
            continue
        m = CHIEF_CLAUSE_RE.search(line)
        if m:
            chain.append(m.group(1))
            break
    if not chain:
        return []
    seen = False
    for line in doc_text.splitlines():
        if re.match(r"^## Results(\s|$)", line):
            seen = True
            continue
        if not seen:
            continue
        m = SUCCESSION_BULLET.match(line)
        if m:
            new, old = m.group(1).strip("`"), m.group(2).strip("`")
            if old in chain:
                chain.append(new)
    return chain


RELAY_SENTENCE = re.compile(r"SUCCESSION relay from ([A-Za-z0-9][A-Za-z0-9._-]*): your chief is now ([A-Za-z0-9][A-Za-z0-9._-]*)\.")
FRESH_TOKEN = re.compile(r"Your fresh token `([^`\s]+)`")
BRIEF_TOKEN = re.compile(r"(?:\*\*RETASK:\*\* [Yy]our nonce is|[Yy]our RETASK (?:token|nonce) is)(?: |\n(?:> ?)?)`([^`\s]+)`")


def is_boundary(row):
    return (isinstance(row, dict) and row.get("type") == "system" and row.get("subtype") == "compact_boundary"
            and row.get("isSidechain") is False)


def split_bus_records(text):
    """-> [(trusted, sender, body lines)] for each `bus #N [data ]from <X>:` record of bus hook context;
    a body line is one of the record's own `| ` lines, without the prefix."""
    records = []
    for line in text.split("\n"):
        m = BUS_HEAD.match(line)
        if m:
            records.append((not m.group(1), m.group(2), []))
        elif records and line.startswith("| "):
            records[-1][2].append(line[2:])
    return records


def start_parse(contract_text):
    """-> (chief clause or None, token or None): the clause as chief_names reads it, and the brief's one
    RETASK token; none or two different values give None (could not be read)."""
    chain = chief_names(contract_text)
    tokens = set(BRIEF_TOKEN.findall(contract_text))
    return (chain[0] if chain else None), (tokens.pop() if len(tokens) == 1 else None)


def _cross_session(d):
    if d.get("type") == "user":
        content = (d.get("message") or {}).get("content")
        text, origin = (content if isinstance(content, str) else ""), d.get("origin")
    elif d.get("type") == "attachment" and isinstance(d.get("attachment"), dict) and d["attachment"].get("type") == "queued_command":
        text, origin = d["attachment"].get("prompt"), d["attachment"].get("origin")
        text = text if isinstance(text, str) else ""
    else:
        return None
    if not text.startswith(CROSS_SESSION_STARTS) or not CS_TAG.search(text):
        return None
    return text, origin


def succession_walk(rows, launch_chief, contract_text):
    """-> (chief, token, generation, chain, unresolved) as the session's own transcript proves them.

    Starts at the launching chief (else the brief's clause) and the brief's token, generation 1. Only a relay
    sentence whose proven sender is the sentence's sender and the current chief moves the chief: a trusted bus
    record, or a cross-session row whose origin is a verified local peer named as its tag names it. A cross-session
    message from a sender outside the chain that quotes the current token, or a tag row with no origin, counts as
    unresolved; a later proven relay naming that sender as the chief clears its rows."""
    clause, token = start_parse(contract_text)
    chief = launch_chief or clause
    gen, chain, pending, no_origin = 1, ([chief] if chief else []), [], 0

    def relay(sender, body):
        """-> None with no relay sentence, True when followed or a consistent repeat, else False."""
        nonlocal chief, token, gen
        m = RELAY_SENTENCE.search(body)
        if not m:
            return None
        s, new = m.groups()
        if sender == s == chief and new != chief:
            chief = new
            chain.append(new)
            f = FRESH_TOKEN.search(body)
            if f:
                token, gen = f.group(1), gen + 1
            pending[:] = [p for p in pending if p != new]
            return True
        return s in chain and new in chain

    for _, d in rows:
        if not isinstance(d, dict) or d.get("isSidechain"):
            continue
        att = d.get("attachment") if isinstance(d.get("attachment"), dict) else {}
        if d.get("type") == "attachment" and att.get("type") == "hook_additional_context":
            content = att.get("content")
            text = "\n".join(str(x) for x in content) if isinstance(content, list) else str(content or "")
            for trusted, sender, body in split_bus_records(text):
                if trusted:
                    relay(sender, "\n".join(body))
            continue
        cs = _cross_session(d)
        if cs is None:
            continue
        text, origin = cs
        if not isinstance(origin, dict):
            no_origin += 1
            continue
        if origin.get("kind") == "human":
            continue
        tag = FROM_NAME.search(CS_TAG.search(text).group(0))
        proven = (origin.get("kind") == "peer" and origin.get("verifiedLocal") is True and tag is not None
                  and origin.get("name") == tag.group(1))
        sender = origin.get("name") if proven else None
        moved = relay(sender, text) if proven else None
        if moved:
            continue
        if sender != chief and (sender not in chain or moved is False) and token and token in text:
            pending.append(sender)
    return chief, token, gen, chain, len(pending) + no_origin


def count(paths):
    totals = {k: 0 for k in list(KINDS) + ["cross-session-named"]}
    rows_seen = 0
    for p in paths:
        rows = read_rows(p)
        rows_seen += len(rows)
        items, _ = classify_rows(rows)
        for it in items:
            totals["cross-session-named" if it.kind == "cross-session" else it.kind] += 1
    return rows_seen, totals


def main(argv):
    if len(argv) < 2 or argv[0] != "--count":
        print("usage: transcript_deliveries.py --count <jsonl>...", file=sys.stderr)
        return 2
    try:
        rows_seen, totals = count(argv[1:])
    except OSError as e:
        print("transcript_deliveries: cannot read %s" % e.filename, file=sys.stderr)
        return 3
    placed = sum(v for k, v in totals.items() if k != "other")
    print("transcripts=%d rows=%d items=%d placed-in-none=%d" % (len(argv) - 1, rows_seen, placed + totals["other"], totals["other"]))
    for k in sorted(totals):
        print("%s=%d" % (k, totals[k]))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
