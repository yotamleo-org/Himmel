#!/usr/bin/env python3
"""One pass: a session note for every T3 Code thread that finished a turn, and for every session of Codex, Gemini or Grok Build in a terminal.

Usage: t3_session_notes.py <state folder> < a JSON list of the projects Himmel is set up in
Exit: 0 done, or T3 Code is not there or not running, 1 at least one project or session could not be read or one note was not written.

Of T3 Code, only T3 Code's own commands are asked (t3 thread list, t3 thread show), and only for projects with a notes vault.
The note, its secret scan and the rule for private folders are those of scripts/hooks/end-session-wiki.sh.
"""
import datetime
import hashlib
import json
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import terminal_sessions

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


def write_thread(project, vault, thread, folder):
    shown = t3("show", thread, "--messages", "100000")
    about = shown["thread"]
    said = [(message["role"], message["text"]) for message in shown["messages"] if message["role"] in ("user", "assistant") and message["text"]]
    with terminal_sessions.as_thread(about["createdAt"], said, about["updatedAt"]) as file:
        write_note(project, vault, thread, folder, file.name)


def write_note(project, vault, session, folder, transcript):
    given = ["env", "-u", "CLAUDE_CODE_ENTRYPOINT", f"CLAUDE_PROJECT_DIR={project}", f"LUNA_VAULT_PATH={vault}"]
    switch = setting_of(project, SWITCH)
    if switch:
        given.append(f"{SWITCH}={switch}")
    payload = {"hook_event_name": "Stop", "session_id": session, "transcript_path": transcript, "cwd": folder}
    run = subprocess.run([*given, "bash", WRITER], input=json.dumps(payload), capture_output=True, text=True, timeout=600)
    if "was NOT saved" in run.stderr:
        raise RuntimeError(run.stderr.strip().splitlines()[-1])


def mark_of(state, session):
    return os.path.join(state, "threads", hashlib.sha256(session.encode()).hexdigest()[:20])


def text_of(path):
    try:
        with open(path, encoding="utf-8") as file:
            return file.read()
    except FileNotFoundError:
        return ""


def project_around(folder, projects):
    """The innermost project of the list around the folder; a folder in a worktree counts as the same folder of its main checkout."""
    place = os.path.realpath(folder)
    git = subprocess.run(["git", "-C", place, "rev-parse", "--path-format=absolute", "--git-common-dir", "--show-toplevel"], capture_output=True, text=True, timeout=60)
    shared, top = (git.stdout.splitlines() + ["", ""])[:2]
    main = os.path.realpath(os.path.dirname(shared))
    if git.returncode == 0 and os.path.basename(shared) == ".git" and os.path.realpath(top) != main:
        known = subprocess.run(["git", "-C", main, "worktree", "list", "--porcelain"], capture_output=True, text=True, timeout=60).stdout.splitlines()
        if f"worktree {top}" not in known:
            return None
        place = os.path.normpath(os.path.join(main, os.path.relpath(place, os.path.realpath(top))))
    return max((project for project in projects if os.path.commonpath([project, place]) == project), key=len, default=None)


def write_terminal(agent, path, known, projects, vaults):
    """Nothing is written for a session in a private folder, or one whose project has no vault."""
    session, folders = terminal_sessions.session_of(agent, path, known) or (None, [""])
    if not os.path.isdir(folders[0]):
        return
    project = project_around(folders[0], projects)
    if project not in vaults or any(private(folder) for folder in folders):
        return
    if agent == "grok":
        with terminal_sessions.as_thread(*terminal_sessions.grok_messages(path)) as file:
            write_note(project, vaults[project], session, folders[0], file.name)
    else:
        write_note(project, vaults[project], session, folders[0], path)


def terminals(projects, vaults, state, since, problems):
    if not vaults:
        return
    began = datetime.datetime.strptime(since, "%Y-%m-%dT%H:%M:%S.%fZ").replace(tzinfo=datetime.timezone.utc).timestamp()
    for agent, path, known, now in terminal_sessions.changed_since(began, problems):
        mark = mark_of(state, path)
        if text_of(mark) == now:
            continue
        try:
            write_terminal(agent, path, known, projects, vaults)
        except (RuntimeError, OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.TimeoutExpired) as error:
            problems.append(f"{path}: {type(error).__name__}: {error}")
            continue
        with open(mark, "w", encoding="utf-8") as file:
            file.write(now)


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
        mark = mark_of(state, row["threadId"])
        if text_of(mark) == row["latestRunId"]:
            continue
        folder = t3("show", row["threadId"], "--messages", "0")["thread"]["worktreePath"] or project
        if os.path.isdir(folder) and not private(folder):
            try:
                write_thread(project, vault, row["threadId"], folder)
            except (RuntimeError, subprocess.TimeoutExpired) as error:
                if CLOSED in str(error):
                    raise
                problems.append(f"{project}: {error}")
                continue
        with open(mark, "w", encoding="utf-8") as file:
            file.write(row["latestRunId"])
    return True


def told(problems):
    for problem in problems:
        print(f"t3-session-notes: {problem}", file=sys.stderr)
    return 1 if problems else 0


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
    projects = [os.path.realpath(target["path"]) for target in json.load(sys.stdin)]
    vaults = {project: setting_of(project, "LUNA_VAULT_PATH") for project in projects if os.path.isdir(project) and notes_wanted(project)}
    terminals(projects, {project: vault for project, vault in vaults.items() if vault}, state, since, problems)
    for project in projects:
        try:
            if one_project(project, state, since, before, problems):
                read.append(project)
        except (RuntimeError, OSError, ValueError, KeyError, subprocess.TimeoutExpired) as error:
            if CLOSED in str(error):
                print(f"t3-session-notes: {error}")
                return told(problems)
            if UNKNOWN not in str(error):
                problems.append(f"{project}: {error}")
    with open(covered + ".new", "w", encoding="utf-8") as file:
        file.writelines(path + "\n" for path in read)
    os.replace(covered + ".new", covered)
    return told(problems)


sys.exit(main())
