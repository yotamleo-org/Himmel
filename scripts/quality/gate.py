#!/usr/bin/env python3
"""gate.py: the quality gate of a project, on this computer. Page: docs/guide/quality-gate.md

Usage: gate.py settings          the commands of this project, one JSON line
       gate.py try <file>        runs the commands a QA agent proposes once on the main branch, and says which are green there
       gate.py accept <file>     shows them and asks you, then the same, and keeps the green ones; only in your own terminal
       gate.py run               secret scan, lint and tests for the last commit, and a note of the result for exactly this commit
       gate.py check [<commit>]  reads that note

<file> is JSON with "setup", "lint", "tests" and "change_tests"; each one command as text, or null.
In "change_tests" {files} stands for the changed files and {base} for the commit where the branch left main.
Exit: 0 green; 1 red, or no green note; 2 not possible, the reason is printed; 3 this is for the user.
"""
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

STEERING = ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES",
            "GIT_PREFIX", "BASH_ENV", "ENV", "SHELLOPTS", "BASHOPTS", "CDPATH")
for name in [n for n in os.environ if n in STEERING or n.startswith(("GIT_CONFIG", "BASH_FUNC_"))]:
    os.environ.pop(name)

LONGEST = 100_000  # Linux starts no program with one argument over 128 KiB
HERE = Path(__file__).resolve().parent
KEYS = {"setup": "HIMMEL_GATE_SETUP", "lint": "HIMMEL_GATE_LINT", "tests": "HIMMEL_GATE_TESTS", "change_tests": "HIMMEL_GATE_CHANGE_TESTS"}


def stop(why, code=2):
    print(f"gate: {why}", file=sys.stderr)
    sys.exit(code)


def git(*args, ok=(0,), cwd=None):
    done = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True, errors="replace", check=False)
    if done.returncode not in ok:
        stop(f"git {args[0]} failed: {done.stderr.strip()[-200:]}")
    return done.stdout.strip() if "-z" not in args else done.stdout


def notes():
    return Path(git("rev-parse", "--path-format=absolute", "--git-common-dir")) / "himmel-gate"


def main_branch():
    for ref in ("refs/remotes/origin/HEAD", "refs/heads/main", "refs/heads/master", "refs/remotes/origin/main", "refs/remotes/origin/master"):
        if git("rev-parse", "--verify", "-q", ref, ok=(0, 1)):
            return ref
    stop("no main branch was found to compare with")


def settings():
    """Only from the files of settings: a variable of the session changes nothing."""
    script = '. "$1/load-dotenv.sh" && shift && load_dotenv --no-env "$@" && for k in "$@"; do printf "%s\\0" "${!k:-}"; done'
    done = subprocess.run(["bash", "-c", script, "_", str(HERE.parent / "lib"), *KEYS.values()], capture_output=True, text=True, check=False)
    values = done.stdout.split("\0")
    if done.returncode or len(values) != len(KEYS) + 1:
        stop(f"the settings cannot be read: {done.stderr.strip()[-200:]}")
    return {part: value for part, value in zip(KEYS, values) if value}


def proposal(name):
    try:
        found = json.loads(Path(name).read_text(encoding="utf-8"))
    except (OSError, ValueError) as e:
        stop(f"{name} cannot be read as JSON ({type(e).__name__})")
    wanted = {part: found.get(part) for part in KEYS} if isinstance(found, dict) else {}
    for part, command in wanted.items():
        if command is not None and (not isinstance(command, str) or not command.strip() or re.search(r"[\x00-\x1f\x7f]", command.strip())):
            stop(f'"{part}" in {name} is neither one line of text nor null')
    wanted = {part: command.strip() for part, command in wanted.items() if command}
    for part, command in wanted.items():
        if " #" in command or command[0] in "\"'#":
            stop(f'"{part}" in {name} cannot be kept as a setting: leave out " #", and start it with a word')
    if not set(wanted) - {"setup"}:
        stop(f"{name} proposes no lint and no tests")
    return wanted


def step(part, command, where, log):
    print(f"gate: {part}: {command if len(command) < 300 else command[:300] + ' ...'}", flush=True)
    began = time.time()
    with log.open("ab") as out:
        out.write(f"== {part}: {command}\n".encode())
        out.flush()
        code = subprocess.run(["bash", "-c", command], cwd=where, stdin=subprocess.DEVNULL, stdout=out, stderr=out, check=False).returncode
    print(f"gate: {part}: {'green' if code == 0 else f'RED (exit {code})'}", flush=True)
    return {"part": part, "command": command, "green": code == 0, "seconds": round(time.time() - began, 1)}


def for_change(command, base, where):
    """The command with its values, or None when it cannot take this change: no file is left, or too many."""
    files = git("diff", "--name-only", "-z", "--diff-filter=d", base, "HEAD", cwd=where).split("\0")
    files = [f for f in files if f]
    if "{files}" in command and not files:
        return None
    values = {"{files}": " ".join(shlex.quote(f) for f in files), "{base}": base}
    full = re.sub(r"\{files\}|\{base\}", lambda found: values[found.group()], command)
    return full if len(full.encode()) < LONGEST else None


def tests_of(chosen, base, where):
    command = chosen.get("change_tests") and for_change(chosen["change_tests"], base, where)
    return ("change_tests", command) if command else ("tests", chosen.get("tests"))


def try_it(wanted):
    """Each command once on the main branch, in a fresh folder beside the project."""
    notes().mkdir(exist_ok=True)
    log = notes() / "try.log"
    log.write_bytes(b"")
    room = Path(tempfile.mkdtemp(prefix="himmel-gate-"))
    tree = room / "main"
    git("worktree", "add", "-q", "--detach", str(tree), main_branch())
    try:
        if "setup" in wanted and not step("setup", wanted["setup"], tree, log)["green"]:
            stop(f"the set-up fails on the main branch, so nothing else was tried. Its output: {log}", 1)
        good = {}
        for part in ("lint", "tests", "change_tests"):
            command = wanted.get(part)
            if command and part == "change_tests":
                last = git("rev-parse", "--verify", "-q", "HEAD~1", ok=(0, 1), cwd=tree)
                command = for_change(command, last, tree) if last else None
                if not command:
                    print("gate: change_tests: not tried, it cannot take the last commit of the main branch (no file is left in it, or too many)")
            if command and step(part, command, tree, log)["green"]:
                good[part] = wanted[part]
    finally:
        git("worktree", "remove", "--force", str(tree), ok=(0, 128))
        shutil.rmtree(room, ignore_errors=True)
    if "setup" in wanted and good:
        good["setup"] = wanted["setup"]
    print(f"gate: the whole output: {log}")
    return good


def accept(name):
    wanted = proposal(name)
    if not (sys.stdin.isatty() and sys.stdout.isatty()):
        stop(f"only the user keeps these commands, in their own terminal, in the folder of the project: python3 scripts/quality/gate.py accept {shlex.quote(name)}", 3)
    if not shutil.which("himmelctl"):
        stop("the command himmelctl was not found; run the himmel install again")
    print("These commands run now on your main branch, with your rights. The green ones are kept and run from then on before a change is called ready:")
    for part, command in wanted.items():
        print(f"  {part}: {command}")
    if input("Run them, and keep the green ones for this project? [y/N] ").strip().lower() not in ("y", "yes"):
        stop("nothing ran and nothing was kept", 1)
    good = try_it(wanted)
    if not good:
        stop("none of the commands is green on the main branch, so nothing was kept", 1)
    for part, command in good.items():
        done = subprocess.run(["himmelctl", "config", "set", KEYS[part], command, "--layer", "project"], check=False)
        if done.returncode:
            stop(f"{part} was not kept (himmelctl ended with {done.returncode})", 3 if done.returncode == 3 else 2)
    print("gate: kept in .himmel/project.conf. Commit that file, so that everybody in the project has it.")


def scan(base, where, log):
    """The project's own rules for the secret scan count here too."""
    if not shutil.which("gitleaks"):
        stop("gitleaks was not found, and without it no secret scan runs; install it and try again")
    rules = [p for p in (where / ".gitleaks.toml", where / ".himmel/gitleaks.toml", HERE.parent / "precommit-packs/gitleaks-default.toml") if p.is_file()]
    newer = subprocess.run(["gitleaks", "git", "--help"], capture_output=True, check=False).returncode == 0
    words = ["gitleaks", "git" if newer else "detect", "--redact", "--no-banner", f"--log-opts={base}..HEAD", *(["--config", str(rules[0])] if rules else [])]
    return step("secrets", shlex.join(words), where, log)


def run():
    where = Path(git("rev-parse", "--show-toplevel"))
    if git("status", "--porcelain", cwd=where):
        stop("there are changes that are not committed; the gate looks at a commit")
    commit = git("rev-parse", "HEAD", cwd=where)
    base = git("merge-base", main_branch(), "HEAD", ok=(0, 1), cwd=where)
    if not base or base == commit:
        stop("this commit is on the main branch already; there is no change to look at")
    chosen = settings()
    part, tests = tests_of(chosen, base, where)
    if not tests and chosen.get("change_tests"):
        stop(f"the tests for a change cannot take this one: it only deletes files, or it has too many; set {KEYS['tests']} to the command for all tests", 1)
    notes().mkdir(exist_ok=True)
    (notes() / f"{commit}.json").unlink(missing_ok=True)
    log = notes() / f"{commit}.log"
    log.write_bytes(b"")
    steps = [scan(base, where, log)]
    for name, command in (("lint", chosen.get("lint")), (part, tests)):
        if command:
            steps.append(step(name, command, where, log))
        else:
            print(f"gate: {name}: no command is set for this project")
    if git("rev-parse", "HEAD", cwd=where) != commit or git("status", "--porcelain", cwd=where):
        stop("a command changed files of the project or the commit, so there is no result; the files are as it left them", 1)
    green = all(s["green"] for s in steps)
    note = {"commit": commit, "base": base, "green": green, "settings": chosen, "steps": steps, "at": int(time.time())}
    fresh = notes() / f"{commit}.json.new"
    fresh.write_text(json.dumps(note, indent=1) + "\n", encoding="utf-8")
    fresh.replace(notes() / f"{commit}.json")
    red = [s["part"] for s in steps if not s["green"]]
    print(f"gate: {commit[:12]} is {'green' if green else 'RED: ' + ', '.join(red)}. The whole output: {log}")
    sys.exit(0 if green else 1)


def check(name):
    commit = git("rev-parse", "--verify", "-q", f"{name}^{{commit}}", ok=(0, 1, 128))
    if not commit:
        stop(f"{name} is no commit of this project")
    try:
        note = json.loads((notes() / f"{commit}.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        stop(f"{commit[:12]} did not go through the quality gate; run: python3 scripts/quality/gate.py run", 1)
    if note.get("settings") != settings():
        stop(f"the commands of the gate changed after {commit[:12]} went through it; run it again", 1)
    if note.get("green") is not True:
        red = ", ".join(s["part"] for s in note.get("steps", []) if not s.get("green"))
        stop(f"{commit[:12]} is red: {red}", 1)
    print(f"gate: {commit[:12]} is green: {', '.join(s['part'] for s in note['steps'])}")


def main(args):
    what, rest = (args[0], args[1:]) if args else ("", [])
    if what == "settings" and not rest:
        print(json.dumps(settings()))
    elif what == "try" and len(rest) == 1:
        sys.exit(0 if try_it(proposal(rest[0])) else 1)
    elif what == "accept" and len(rest) == 1:
        accept(rest[0])
    elif what == "run" and not rest:
        run()
    elif what == "check" and len(rest) < 2:
        check(rest[0] if rest else "HEAD")
    else:
        print(__doc__.strip(), file=sys.stderr)
        sys.exit(2)


main(sys.argv[1:])
