#!/usr/bin/env python3
"""One pass: a session note for every T3 Code thread that finished a turn, whichever agent did the work.

Usage: t3_session_notes.py <state folder> < a JSON list of the projects Himmel is set up in
Exit: 0 done, or T3 Code is not there or not running, 1 at least one project could not be read or one note was not written.

Only T3 Code's own commands are asked (t3 thread list, t3 thread show), and only for projects with a notes vault.
The note, its secret scan and the rule for private folders are those of scripts/hooks/end-session-wiki.sh.
"""
import datetime
import hashlib
import json
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
WRITER = os.path.join(ROOT, "scripts", "hooks", "end-session-wiki.sh")
NOTE_LIB = os.path.join(ROOT, "scripts", "lib", "session-note.sh")
T3 = os.getenv("T3_SEND_BIN") or "t3"
SWITCH = "CLAUDE_END_SESSION_WIKI"
CLOSED = "No running T3 Code server"
UNKNOWN = "No T3 Code project matches"
ENDED = {"idle", "completed", "interrupted", "failed", "cancelled", "rolled_back"}


def t3(*args):
    try:
        run = subprocess.run([T3, "thread", *args, "--json"], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=300)
    except FileNotFoundError:
        raise RuntimeError(f"{CLOSED}: {T3} is not installed") from None
    if run.returncode != 0:
        raise RuntimeError(run.stderr.strip() or f"t3 thread {args[0]} exited {run.returncode}")
    return json.loads(run.stdout)


def settings_files(project):
    return (os.path.join(project, ".claude", "settings.local.json"), os.path.join(project, ".claude", "settings.json"),
            os.path.expanduser("~/.claude/settings.json"))


def notes_wanted(project):
    """True where the note writer is wired; connecting a vault without session notes leaves it out."""
    for name in settings_files(project):
        try:
            with open(name, encoding="utf-8-sig") as file:
                if "end-session-wiki.sh" in json.dumps(json.load(file)["hooks"]["SessionEnd"]):
                    return True
        except (OSError, ValueError, KeyError, TypeError):
            continue
    return False


def setting_of(project, key):
    """The value Claude Code would hand to the hook from the env block of its settings; None without one."""
    for name in settings_files(project):
        try:
            with open(name, encoding="utf-8-sig") as file:
                value = json.load(file).get("env", {}).get(key)
        except (OSError, ValueError, AttributeError):
            continue
        if value:
            return value
    return None


def private(folder):
    """True unless the check says plainly that the folder is not one to leave out."""
    check = subprocess.run(["bash", "-c", '. "$1" && without_left_out_paths "$2" inside', "_", NOTE_LIB, folder],
                           stdin=subprocess.DEVNULL, capture_output=True, timeout=60)
    return check.returncode != 10


def own_project(project, rows):
    """T3 Code answers for a folder inside a project with that project; only the project's own folder counts."""
    try:
        above = t3("list", "--project", os.path.dirname(project))
    except RuntimeError as error:
        if UNKNOWN in str(error):
            return True
        raise
    return not above or above[0]["projectId"] != rows[0]["projectId"]


def write_note(project, vault, thread, folder):
    shown = t3("show", thread, "--messages", "100000")
    about = shown["thread"]
    lines = [{"type": "t3_thread", "timestamp": about["createdAt"]}]
    for message in shown["messages"]:
        if message["role"] in ("user", "assistant") and message["text"]:
            lines.append({"message": {"role": message["role"], "content": [{"type": "text", "text": message["text"]}]}})
    lines.append({"type": "t3_thread", "timestamp": about["updatedAt"]})
    given = ["env", "-u", "CLAUDE_CODE_ENTRYPOINT", f"CLAUDE_PROJECT_DIR={project}", f"LUNA_VAULT_PATH={vault}"]
    switch = setting_of(project, SWITCH)
    if switch:
        given.append(f"{SWITCH}={switch}")
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", prefix="t3-session-notes.", suffix=".jsonl") as file:
        file.writelines(json.dumps(line) + "\n" for line in lines)
        file.flush()
        payload = {"hook_event_name": "Stop", "session_id": thread, "transcript_path": file.name, "cwd": folder}
        run = subprocess.run([*given, "bash", WRITER], input=json.dumps(payload), capture_output=True, text=True, timeout=600)
    if "was NOT saved" in run.stderr:
        raise RuntimeError(run.stderr.strip().splitlines()[-1])


def one_project(project, state, since, before, problems):
    """Writes what is due. True when this project's threads are read here, so the agents' own hooks leave them."""
    vault = setting_of(project, "LUNA_VAULT_PATH")
    if not vault or not notes_wanted(project) or not os.path.isdir(project) or private(project):
        return False
    rows = t3("list", "--project", project)
    if rows and project not in before and not own_project(project, rows):
        return False
    for row in rows:
        if row["status"] not in ENDED or not row["latestRunId"] or row["updatedAt"] < since:
            continue
        mark = os.path.join(state, "threads", hashlib.sha256(row["threadId"].encode()).hexdigest()[:20])
        try:
            with open(mark, encoding="utf-8") as file:
                if file.read() == row["latestRunId"]:
                    continue
        except FileNotFoundError:
            pass
        folder = t3("show", row["threadId"], "--messages", "0")["thread"]["worktreePath"] or project
        if os.path.isdir(folder) and not private(folder):
            try:
                write_note(project, vault, row["threadId"], folder)
            except (RuntimeError, subprocess.TimeoutExpired) as error:
                if CLOSED in str(error):
                    raise
                problems.append(f"{project}: {error}")
                continue
        with open(mark, "w", encoding="utf-8") as file:
            file.write(row["latestRunId"])
    return True


def main():
    state = sys.argv[1]
    os.umask(0o077)
    os.makedirs(os.path.join(state, "threads"), exist_ok=True)
    start = os.path.join(state, "since")
    if not os.path.exists(start):
        with open(start, "w", encoding="utf-8") as file:
            file.write(datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z"))
    with open(start, encoding="utf-8") as file:
        since = file.read().strip()
    covered = os.path.join(state, "covered")
    try:
        with open(covered, encoding="utf-8") as file:
            before = file.read().splitlines()
    except FileNotFoundError:
        before = []
    problems, read = [], []
    for target in json.load(sys.stdin):
        project = os.path.realpath(target["path"])
        try:
            if one_project(project, state, since, before, problems):
                read.append(project)
        except (RuntimeError, OSError, ValueError, KeyError, subprocess.TimeoutExpired) as error:
            if CLOSED in str(error):
                print(f"t3-session-notes: {error}")
                return 0
            if UNKNOWN not in str(error):
                problems.append(f"{project}: {error}")
    with open(covered + ".new", "w", encoding="utf-8") as file:
        file.writelines(path + "\n" for path in read)
    os.replace(covered + ".new", covered)
    for problem in problems:
        print(f"t3-session-notes: {problem}", file=sys.stderr)
    return 1 if problems else 0


sys.exit(main())
