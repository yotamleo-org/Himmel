"""The sessions that Codex, Gemini and Grok Build keep on disk when the user starts them in a terminal.

Left out: sessions of T3 Code, sub-agents, and runs of a script without a person (codex exec, agy -p, grok in headless mode).
Claude Code is not here, its own hook writes the note.
"""
import glob
import json
import os
import sqlite3
import tempfile
import urllib.parse


def stamp(path):
    """Seconds of the last change, and a text that is different after each change."""
    about = os.stat(path)
    return about.st_mtime, f"{about.st_mtime_ns}:{about.st_size}"


def codex_files():
    home = os.getenv("CODEX_HOME") or os.path.expanduser("~/.codex")
    return [(path, None) for path in glob.glob(os.path.join(glob.escape(home), "sessions", "*", "*", "*", "rollout-*.jsonl"))]


def codex(path, _):
    with open(path, encoding="utf-8", errors="replace") as file:
        about = json.loads(file.readline())["payload"]
    if about.get("originator") == "T3 Code" or about.get("source") == "exec" or about.get("thread_source", "user") != "user":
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
    found = [(os.path.join(home, "brain", session, ".system_generated", "logs", "transcript.jsonl"), (session, folders)) for session, folders in rows]
    return [(path, about) for path, about in found if os.path.isfile(path)]


def gemini(_, about):
    session, folders = about
    folders = [urllib.parse.unquote(urllib.parse.urlsplit(folder).path) for folder in json.loads(folders)]
    return (session, folders) if folders else None


def grok_files():
    home = os.getenv("GROK_HOME") or os.path.expanduser("~/.grok")
    return [(path, None) for path in glob.glob(os.path.join(glob.escape(home), "sessions", "*", "*", "chat_history.jsonl"))]


def grok_summary(path):
    with open(os.path.join(os.path.dirname(path), "summary.json"), encoding="utf-8") as file:
        return json.load(file)


def grok(path, _):
    about = grok_summary(path)
    if about.get("session_kind") in ("headless", "subagent") or str(about.get("request_id")).startswith("t3-"):
        return None
    return about["info"]["id"], [about["info"]["cwd"]]


def changed_since(since, problems):
    """(agent, session, folders, file, mark) of each session that went on after <since>, in seconds."""
    for name, files, about in (("codex", codex_files, codex), ("gemini", gemini_files, gemini), ("grok", grok_files, grok)):
        try:
            found = files()
        except (OSError, sqlite3.Error) as error:
            problems.append(f"the sessions of {name} could not be listed: {error}")
            continue
        for path, known in found:
            try:
                changed, mark = stamp(path)
                session = about(path, known) if changed >= since else None
            except (OSError, ValueError, KeyError, TypeError) as error:
                problems.append(f"{path} could not be read: {type(error).__name__}: {error}")
                continue
            if session:
                yield (name, *session, path, mark)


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
