"""The sessions that Codex, Gemini and Grok Build keep on disk when the user starts them in a terminal.

Left out: sessions of T3 Code, sub-agents, and runs of a script without a person (codex exec, agy -p, grok in headless mode).
Claude Code is not here, its own hook writes the note.
"""
import glob
import json
import os
import re
import sqlite3
import stat
import tempfile
import urllib.parse

NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")


def codex_files():
    home = os.getenv("CODEX_HOME") or os.path.expanduser("~/.codex")
    return [(path, None) for path in glob.glob(os.path.join(glob.escape(home), "sessions", "*", "*", "*", "rollout-*.jsonl"))]


def codex(path, _):
    with open(path, encoding="utf-8", errors="replace") as file:
        first = json.loads(file.readline())
    if first["type"] != "session_meta":
        raise ValueError("its first line does not describe a session")
    about = first["payload"]
    if about.get("originator") in ("T3 Code", "codex_exec") or about.get("parent_thread_id") or about.get("source") == "exec" or about.get("thread_source", "user") != "user" or isinstance(about.get("source"), dict):
        return None
    return about["id"], [about["cwd"]]


def gemini_files():
    home = os.path.expanduser("~/.gemini/antigravity-cli")
    index = os.path.join(home, "conversation_summaries.db")
    if not os.path.isfile(index):
        return []
    known = sqlite3.connect(f"file:{urllib.parse.quote(index)}?mode=ro", uri=True, timeout=10)
    try:
        rows = known.execute("SELECT conversation_id, workspace_uris FROM conversation_summaries WHERE parent_conversation_id = '' AND non_top_level = 0").fetchall()
    finally:
        known.close()
    found = [(os.path.join(home, "brain", session, ".system_generated", "logs", "transcript.jsonl"), (session, folders)) for session, folders in rows
             if isinstance(session, str) and NAME.fullmatch(session)]
    return [(path, about) for path, about in found if os.path.isfile(path)]


def gemini(_, about):
    session, folders = about
    places = [urllib.parse.urlsplit(folder) for folder in json.loads(folders)]
    if any(place.scheme != "file" or place.netloc for place in places):
        return None
    return (session, [urllib.parse.unquote(place.path) for place in places]) if places else None


def grok_files():
    home = os.getenv("GROK_HOME") or os.path.expanduser("~/.grok")
    return [(path, None) for path in glob.glob(os.path.join(glob.escape(home), "sessions", "*", "*", "chat_history.jsonl"))]


def grok_summary(path):
    summary = os.path.join(os.path.dirname(path), "summary.json")
    if not stat.S_ISREG(os.lstat(summary).st_mode):
        raise ValueError("its summary.json is no regular file")
    with open(summary, encoding="utf-8") as file:
        return json.load(file)


def grok(path, _):
    about = grok_summary(path)
    if about.get("session_kind") in ("headless", "subagent") or str(about.get("request_id")).startswith("t3-"):
        return None
    return about["info"]["id"], [about["info"]["cwd"]]


ABOUT = {"codex": codex, "gemini": gemini, "grok": grok}


def changed_since(since, problems):
    """(agent, file, what the list says about it, mark) of each session file that changed after <since>, in seconds. No file is opened."""
    for agent, files in (("codex", codex_files), ("gemini", gemini_files), ("grok", grok_files)):
        try:
            found = files()
        except (OSError, sqlite3.Error) as error:
            problems.append(f"the sessions of {agent} could not be listed: {error}")
            continue
        for path, known in found:
            try:
                about = os.lstat(path)
            except FileNotFoundError:
                continue
            if stat.S_ISREG(about.st_mode) and about.st_mtime >= since:
                yield agent, path, known, f"{about.st_mtime_ns}:{about.st_size}"


def session_of(agent, path, known):
    """(session, folders), or None for a session that gets no note."""
    found = ABOUT[agent](path, known)
    if found is None:
        return None
    session, folders = found
    if not NAME.fullmatch(session) or not folders or not all(re.fullmatch(r"/[^\0\r\n]*", folder) for folder in folders):
        raise ValueError("it names no session and folder that can be used")
    return session, folders


def grok_messages(path):
    """(role, text) of what the user and the agent said, and the times the session began and last went on."""
    about = grok_summary(path)
    said = []
    with open(path, encoding="utf-8") as file:
        for line in file:
            row = json.loads(line)
            text = row.get("content")
            if isinstance(text, list):
                text = "\n".join(part.get("text", "") for part in text)
            if row.get("type") in ("user", "assistant") and text:
                said.append((row["type"], text))
    return about["created_at"], said, about["updated_at"]


def as_thread(began, said, ended):
    """A temporary file in the form that scripts/lib/session-transcript.sh reads; the caller closes it."""
    lines = [{"type": "t3_thread", "timestamp": began}]
    lines += [{"message": {"role": role, "content": [{"type": "text", "text": text}]}} for role, text in said]
    lines.append({"type": "t3_thread", "timestamp": ended})
    file = tempfile.NamedTemporaryFile("w", encoding="utf-8", prefix="t3-session-notes.", suffix=".jsonl")
    file.writelines(json.dumps(line) + "\n" for line in lines)
    file.flush()
    return file
