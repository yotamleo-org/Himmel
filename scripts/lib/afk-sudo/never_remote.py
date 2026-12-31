"""never_remote — the floor of what an AFK `run` request may never name.

Installed root-owned next to the helper, so a config cannot remove it; changing it
takes a himmel PR plus a re-install at the station. `/etc/himmel/afk-sudo.json`
may only ADD patterns (`never_remote_extra`).

One word set per request: every argv element and its whitespace-split words, the words
of each file argument and stdin, each also in its trimmed, `key=value`, path-normalised,
realpath'd and basename forms (links resolve before `..`, as the kernel opens a path).
A word that derives more than MAX_FORMS forms, or whose path the kernel cannot walk (`landing`: a walk that fails for
any reason but a missing name or a name under a non-directory), is refused as `oversize`. Every rule is a membership test on that set, so
there is no shell syntax or word order to model and no shape list to keep closing; main-history tests the same forms
one command at a time (`units`), so words spread over a lint's arguments or a brief's lines are not a push.
For a brief-lint run alone, guards-off reads a text line by line for commands that change a guard file, not for a mention.
For one plain call of a known writer (`WRITERS`), the text it writes down is data for every rule but main-history.
Co-occurrence over-blocks (an unrelated `main` next to `git push -f`); that cost
is accepted.
"""
import fnmatch
import hashlib
import os
import re
import shlex
import stat

TRIM = "\"'`;&|(){}<>,"
HOME_FORMS = ("~", "$HOME", "${HOME}")
MAX_FORMS = 64


def landing(p):
    """Where the kernel lands for the absolute path p, or None when the walk fails. The walk is done here, a name at a
    time with lstat and readlink as the kernel does it, because realpath's is not: non-strict it keeps a link it cannot
    lstat (path past PATH_MAX, a name past NAME_MAX, EACCES) as a plain name and pops it lexically on a later `..`, and
    before 3.13 strict and ALLOW_MISSING alike pop a `..` after a non-directory, where the kernel gives ENOTDIR.
    A missing name walks on as the directory `install -D` creates, so a later `..` pops it and a later link is
    followed. A name under a non-directory is never reached and stays lexical (`f/x`). None: a `..` after a
    non-directory, a non-directory followed only by `/` or `.` (`f/` is not the file `f`), a link target that meets a
    non-directory, more than 40 links, and every other error."""
    path, todo, depth, links, bare = "/", p.split("/")[::-1], 0, 0, None
    try:
        while todo:
            name = todo.pop()
            if name is None:
                depth -= 1
                continue
            if name in ("", ".", ".."):
                mode = _mode(path)
                if mode == 0 or mode > 0 and stat.S_ISDIR(mode):
                    path = os.path.dirname(path) if name == ".." else path
                elif name == ".." or depth:
                    return None
                elif mode > 0:
                    bare = path
                continue
            new = os.path.join(path, name)
            mode = _mode(new)
            if mode < 0 and depth:
                return None
            if mode <= 0 or not stat.S_ISLNK(mode):
                path = new
                continue
            links += 1
            if links > 40:
                return None
            target = os.readlink(new)
            todo += [None] + target.split("/")[::-1]
            depth += 1
            if target.startswith("/"):
                path = "/"
    except OSError:
        return None
    return None if path == bare else path


def _mode(path):
    """lstat's st_mode of path; 0 for a missing name, -1 for a name under a non-directory; any other error raises."""
    try:
        return os.lstat(path).st_mode
    except FileNotFoundError:
        return 0
    except NotADirectoryError:
        return -1

DISK_CMDS = ("mkfs", "mkfs.*", "wipefs", "blkdiscard", "sgdisk", "sfdisk", "fdisk", "parted", "luksFormat", "luksErase")
DISK_DEVS = ("/dev/sd*", "/dev/hd*", "/dev/vd*", "/dev/xvd*", "/dev/nvme*", "/dev/mmcblk*", "/dev/md*", "/dev/dm-*",
             "/dev/mapper/*", "/dev/disk/*")
SECRETS = ("/etc/shadow", "/etc/gshadow", "*/.ssh/id_*", "*/.gnupg", "*/.gnupg/*", "*/.claude/.credentials.json",
           "*/.claude/channels/*/.env", ".env", "totp.seed",
           "*/.aws/credentials", ".netrc", ".git-credentials", "*/gh/hosts.yml", "*/.docker/config.json",
           "*/.kube/config", ".npmrc", ".pypirc", ".env.*")
FORCE = ("--force*", "--delete", "+*", ":*")
PROTECTED = ("main", "master", "*/main", "*/master", "*:main", "*:master", "refs/heads/main", "refs/heads/master")
HIMMEL_DIRS = ("/etc/himmel", "/usr/local/libexec/himmel", "/var/lib/himmel", "/var/log/himmel")
GUARD_FILES = ("*/.claude/settings*.json", "*/scripts/hooks", "*/scripts/hooks/*")
GUARD_FLAGS = ("--dangerously-skip-permissions", "bypassPermissions")
APPEND_RESULTS = "scripts/handover/chief-kit/append-results.sh"
OWE = "scripts/handover/chief-kit/owe.sh"
JIRA = "scripts/jira/dist/index.js"
WRITERS = ((APPEND_RESULTS, "bash"), (OWE, "bash"), (JIRA, "node"))
OWE_TEXT = ("--text", "--reason", "--ruling")
JIRA_TEXT = ("--desc", "--description")
PLAIN_LINE = re.compile(r"""(?:[A-Za-z0-9_./:@%+,= \t-]|'[^'\0]*'|"[^"$`\\\0]*")*""")
LINT_FLAGS = ("--core-only", "--judge", "--skip-bucket")
LINT_SCRIPT = "scripts/handover/chief-kit/brief-lint.sh"
LAUNCHERS = (("bash",), ("/bin/bash",), ("/usr/bin/bash",), ("/usr/bin/env", "bash"))
WORD_BREAK = re.compile(r"[\s()\[\]{},;=:<>|&`]+")
READ_ONLY = re.compile(r"\s*(?:cat|head|tail|wc|grep|ls|stat|diff)\s[^;&|`$<>()]*$")
LIST_ITEM = re.compile(r"\s*(?:[-+]|\d+[.)])\s[^;&|`$<>]*$")
MARKDOWN = re.compile(r"\s*(?:>|[-+*|#]|\d+[.)])")
QUOTED_PATH = re.compile(r"`[^`\s;&|$()<>]+`")
CALL = re.compile(r"[\w\]]\(|\(\s*[\"'`]")
MUTATOR = re.compile(r"(?<![\w.-])(?:rm|rmdir|mv|cp|ln|tee|chmod|chown|chattr|dd|install|rsync|truncate|shred|touch|unlink|mkdir"
                     r"|patch|ed|ex|sponge|xargs|tar|unzip|curl|wget|sort)(?![\w./-])"
                     r"|(?<![\w.-])(?:sed|perl|ruby|awk)(?![\w./-]).*?\s(?:-[a-zA-Z]*i|--in-place)"
                     r"|(?<![\w.-])git(?:\s+-[cC]\s+\S+|\s+-\S+)*\s+(?:checkout|restore|rm|mv|apply|reset|clean|stash)\b"
                     r"|\s-(?:delete|exec|execdir)\b"
                     r"|\b(?:open|write\w*|remove|unlink|rename|replace|rmtree|copy\w*|move|chmod|symlink|truncate)\(")
USE = r"(?:\$\{{?|[(,]\s*){0}(?![\w-])|(?<![\w-]){0}\.(?:write_text|write_bytes|unlink|rename|replace|chmod|symlink_to|touch)\b"
REDIRECT = re.compile(r"(?<![=-])>(?!&[0-9-])[>|&]?[ \t]*(?!/dev/null\b)([^\s;&|<>()]+)")
BINDS = re.compile(r"(?<![\w-])([A-Za-z_]\w*)(?:\[[^\]]*\])?[ \t]*\+?=|\bfor[ \t]+(\w+)[ \t]+in\b|\bread[ \t]+(?:-\w+[ \t]+)*((?:\w+[ \t]*)+)|\bset[ \t]+(--)")
OFF_SWITCH = re.compile(r"(?:^|[;&|({]|\$\()[ \t]*(?:(?:export|env|sudo|readonly|typeset|declare|then|do|else|if|elif|while|until|time|!)[ \t]+(?:-\w+[ \t]+)*"
                        r"|[A-Za-z_]\w*=\S*[ \t]+)*(?:HIMMEL_\w*_OK|\w*_BYPASS\w*)=1\b")
BRIDGE_STOP = re.compile(r"\b(?:systemctl\b.*\b(?:stop|disable|mask|kill)|p?kill)\b")


def _path_forms(w, cwd, home):
    """The absolute forms of a path-like word: ~ and $HOME expanded, joined to cwd, normalised, realpath'd if it exists.
    None when the kernel cannot walk the path (`landing`), so the caller fails closed."""
    p = w
    for pre in HOME_FORMS:
        if p == pre or p.startswith(pre + "/"):
            p = home + p[len(pre):]
            break
    if not p.startswith("/"):
        p = os.path.join(cwd, p)
    n = os.path.normpath(p)
    if "/" not in w and not w.startswith(HOME_FORMS) and not os.path.lexists(n):
        return set()
    try:
        r = landing(p)
    except ValueError:
        return {n}
    return None if r is None else {n, r}


def _forms(w, pathy, cwd, home):
    """Every form of one word, or None when it derives more than MAX_FORMS (a crafted word)."""
    out, seen, todo = set(), set(), [(w, pathy)]
    while todo:
        w, pathy = todo.pop()
        for v in {w, w.strip(TRIM)}:
            if not v or (v, pathy) in seen:
                continue
            seen.add((v, pathy))
            if len(seen) > MAX_FORMS:
                return None
            out.add(v)
            if v[0] == "=":
                todo.append((v.lstrip("="), False))
            elif "=" in v:
                todo.append((v.split("=", 1)[1], False))
            if v[0] in "+:" and len(v) > 1:
                todo.append((v[1:], False))
            if len(v) <= 4096 and (pathy or "/" in v or v.startswith(HOME_FORMS)):
                forms = _path_forms(v, cwd, home)
                if forms is None:
                    return None
                for f in forms:
                    out.add(f)
                    if os.path.basename(f):
                        out.add(os.path.basename(f))
    return out


def word_set(argv, texts, cwd, home):
    """The word set of a request, or None when one word derives too many forms."""
    todo = [(w, True) for w in argv]
    for a in argv:
        todo += [(w, False) for w in a.split()]
    for t in texts:
        todo += [(w, False) for w in t.split()]
    ws, done = set(), set()
    for item in todo:
        if item in done:
            continue
        done.add(item)
        forms = _forms(item[0], item[1], cwd, home)
        if forms is None:
            return None
        ws |= forms
    return ws


def _any(ws, pats):
    return any(fnmatch.fnmatchcase(w, p) for w in ws for p in pats)


def _top(w, home):
    """A word that is `/`, a top-level directory, or the operator's home itself, or a glob of one."""
    if w in ("~", "~/", "~/*", "$HOME", "${HOME}", "$HOME/", "${HOME}/", "$HOME/*", "${HOME}/*"):
        return True
    base = w[:-2] if w.endswith("/*") else w
    n = re.sub(r"^/+", "/", os.path.normpath(base)) if base else "/"
    return n in ("/", home) or (bool(re.fullmatch(r"/[^/]+", n)) and not os.path.isfile(n))


def _disk_wipe(ws, home):
    ws = ws | {w.replace("\\", "") for w in ws if w.strip("\\")}
    if _any(ws, DISK_CMDS) or _any(ws, DISK_DEVS):
        return True
    if "rm" in ws and any(_top(w, home) for w in ws):
        return True
    return "btrfs" in ws and "delete" in ws and any(w == "/" or fnmatch.fnmatchcase(w, "/@*") for w in ws)


def _secret_read(ws, home):
    return (_any(ws, SECRETS) or {"secret-tool", "lookup"} <= ws or {"gh", "auth", "token"} <= ws
            or {"himmel-secrets", "get"} <= ws)


def _short_force(w):
    """-f, -d and a short-flag cluster carrying one (-fu, -df). No regex: a backtracking one is quadratic on a 64 KiB word."""
    return w[:1] == "-" and w[1:].isascii() and w[1:].isalnum() and ("f" in w or "d" in w)


def _runs(ws, prog):
    """A word that names prog, with any quotes and backslashes in it dropped (`g'i't`, `\\git`, `/usr/bin/git`) and cut
    at the shell's and a script's punctuation (`$(git`, `` `git ``, `os.system("git`)."""
    return any(os.path.basename(p) == prog for w in ws for p in re.split(r"[^\w./-]+", re.sub(r"[\"'\\]", "", w)))


def _flags(ws):
    if ws is None:
        return None
    return frozenset(k for k, hit in (
        ("push", "push" in ws), ("force", _any(ws, FORCE) or any(_short_force(w) for w in ws)),
        ("main", _any(ws, PROTECTED)), ("DELETE", "DELETE" in ws), ("ref-main", any("refs/heads/main" in w for w in ws)),
        ("repo", "repo" in ws), ("delete", "delete" in ws), ("git", _runs(ws, "git")), ("gh", _runs(ws, "gh"))) if hit)


def _computed(words):
    """A `$` or backtick word in shell text, which may name any program, after any wrapper or assignment word."""
    return any("$" in w or "`" in w for w in words)


def _binding_words(text):
    """The words of every line that binds a value, and of the lines an open `(` carries that value over."""
    out, depth = [], 0
    for line in text.split("\n"):
        words = line.split()
        if depth > 0 or "=" in line or words[:1] in (["for"], ["select"], ["set"], ["read"]):
            out += words
            depth = max(depth, 0) + line.count("(") - line.count(")")
    return out


def units(argv, texts, cwd, home):
    """The facts of each command main-history judges: the argv, and each line of a file copy or stdin, read both as
    written and with each backslash and newline dropped (a heuristic: the shell keeps them in a comment or single
    quotes). A line that expands a `$` word also holds the facts of the argv words and of every line of the text that
    binds a value (a `key=value` word, whose quoted or array value spans words, and lines while a `(` it opens stays
    open, or a `for`, `select`, `set` or `read` line), which a script reads through its arguments and variables. The
    argv also holds the force, main and main-ref facts of every file copy and the stdin, which a program it runs may
    read as arguments (`xargs git push --force origin` with `main` on stdin), but never their program or push words.
    None for a word with too many forms."""
    memo = {}

    def facts(items):
        out = set()
        for item in items:
            if item not in memo:
                memo[item] = _forms(item[0], item[1], cwd, home)
            if memo[item] is None:
                return None
            out |= memo[item]
        return _flags(out)

    scripts = [a.split() for a in argv + [a.replace("\\\n", "") for a in argv]]
    args = facts([(w, True) for w in argv] + [(w, False) for s in scripts for w in s])
    if args is not None and any(len(s) > 1 and _computed(s) for s in scripts):
        args |= {"computed"}
    data = [facts([(w, False) for w in t.split()]) for t in texts]
    yield None if args is None or None in data else args.union(*(d & {"force", "main", "ref-main"} for d in data))
    for t in texts:
        reads = {t, t.replace("\\\n", "")}
        assigned = facts([(w, False) for text in reads for w in _binding_words(text)])
        for text in reads:
            for line in text.split("\n"):
                words = line.split()
                f = facts([(w, False) for w in words])
                if f is not None and _computed(words):
                    f |= {"computed"}
                if f is not None and "$" in line:
                    f = None if args is None or assigned is None else f | (args | assigned) - {"computed"}
                yield f


def _main_history(units, home):
    for f in units:
        if f is None:
            return True
        if {"push", "force", "main"} <= f and f & {"git", "computed"}:
            return True
        if ({"DELETE", "ref-main"} <= f or {"repo", "delete"} <= f) and f & {"gh", "computed"}:
            return True
    return False


def _approval_system(ws, home):
    if any(w == d or w.startswith(d + "/") for w in ws for d in HIMMEL_DIRS):
        return True
    return _any(ws, ("/etc/sudoers*", "*/afk-sudo/install.sh")) or "visudo" in ws


def _lints(argv, cwd, trust, cmd):
    """The text of the trusted brief-lint.sh when argv alone runs it on one brief, else None. It reads the brief as data.
    `trust` is (checkout, sha256): the script must resolve inside that checkout and hold those bytes."""
    checkout, pin = trust or ("", "")
    if any(c in a for a in [*argv, cmd or ""] for c in "\r\n"):
        return None
    for launcher in LAUNCHERS:
        if argv[:len(launcher)] == list(launcher):
            argv = argv[len(launcher):]
            break
    if (not pin or not checkout or not os.path.isabs(checkout) or not argv
            or sum(a not in LINT_FLAGS for a in argv[1:]) != 1 or any(a.startswith("-") and a not in LINT_FLAGS for a in argv)):
        return None
    root = os.path.realpath(checkout)
    trusted = os.path.join(root, LINT_SCRIPT)
    if os.path.realpath(trusted) != trusted or os.path.realpath(os.path.join(cwd, argv[0])) != trusted:
        return None
    try:
        with open(trusted, "rb") as f:
            body = f.read()
    except OSError:
        return None
    return body.decode("utf-8", "replace") if hashlib.sha256(body).hexdigest() == pin else None


def _written(writer, args):
    """The indexes of the arguments the writer only writes down. An argument that starts with `-` is none, and neither is
    a READY-TO-SIGN bullet, whose file names append-results.sh hands on to be read."""
    if writer == APPEND_RESULTS:
        found = [1] if len(args) == 2 and "READY-TO-SIGN" not in args[1] else []
    elif writer == JIRA and args[:1] == ["comment"]:
        found = [2] if len(args) > 2 and not args[1].startswith("-") else []
    else:
        flags = OWE_TEXT if writer == OWE else JIRA_TEXT if args[:1] in (["create"], ["edit"]) else ()
        found = [i for i in range(1, len(args)) if args[i - 1] in flags]
    return {i for i in found if not args[i].startswith("-")}


def _writer_sets(argv, texts, cwd, home, checkout, cmd):
    """The word sets of a request that is one plain call of a known writer inside `checkout`, else None: the call without
    the text it writes down, with every other file copy and the stdin, and then each line of the writer itself."""
    line = argv[2] if cmd is None and len(argv) == 3 and argv[:2] == ["bash", "-c"] else cmd
    if line is not None:
        if not PLAIN_LINE.fullmatch(line):
            return None
        argv = shlex.split(line)
    if argv and re.fullmatch(r"JIRA_PROJECT_KEY=[A-Z][A-Z0-9]*", argv[0]):
        argv = argv[1:]
    if not checkout or len(argv) < 2:
        return None
    root, script = os.path.realpath(checkout), os.path.realpath(os.path.join(cwd, argv[1]))
    writer = next((w for w, program in WRITERS if argv[0] == program and script == os.path.join(root, w)), None)
    if writer is None:
        return None
    try:
        with open(script, "rb") as f:
            body = f.read().decode("utf-8", "replace")
    except OSError:
        return None
    written = _written(writer, argv[2:])
    call = argv[:2] + [a for i, a in enumerate(argv[2:]) if i not in written]
    return ([word_set(call, [t for t in texts if t not in (cmd, body)], cwd, home)]
            + [word_set([], [part], cwd, home) for part in body.replace("\\\n", "").split("\n")])


def _guard_word(words, cwd, home):
    for w in words:
        forms = _forms(w, False, cwd, home)
        if forms is None or "hooks.json" in forms or _any({f for f in forms if "/.claude/worktrees/" not in f}, GUARD_FILES):
            return True
    return False


def _inert(line, cwd, home):
    """Whether a line that names a guard file cannot hand that path to a program: a comment, a plain read, a list item,
    or markdown that names it only alone in backticks. Anything else may be a command, so it is refused."""
    if re.match(r"\s*#", line) or READ_ONLY.match(line):
        return True
    if CALL.search(line):
        return False
    if LIST_ITEM.match(QUOTED_PATH.sub(" ", line)):
        return True
    rest = re.sub(r"[\"'\\]", "", QUOTED_PATH.sub(" ", line))
    return bool(MARKDOWN.match(line)) and not _guard_word(rest.split() + WORD_BREAK.split(rest), cwd, home)


def _bound(lines, cwd, home):
    """The names a line binds to a value that names a guard file, over the lines an open `(` carries it on."""
    names, open_names, depth = set(), [], 0
    for line in lines:
        here = BINDS.findall(line)
        if here or depth > 0:
            open_names += [n for m in here for g in m for n in g.split()]
            depth = max(depth + line.count("(") - line.count(")"), 0)
            if _guard_word(re.sub(r"[()\[\],]", " ", line).replace("=", " ").split(), cwd, home):
                names |= {"@" if n == "--" else n for n in open_names}
            if not depth:
                open_names = []
    return names


def _mutating_text(text, cwd, home):
    """Whether a command in text changes a guard file or sets an off switch: per line, plus a guard path bound to a
    name or entered with `cd` and then changed on another line."""
    text = re.sub(r"\\\n", "", text)
    text = re.sub(r"(\||&&)[ \t]*\n", r"\1 ", text)
    raw = text.split("\n")
    lines = [re.sub(r"[\"'\\]", "", line) for line in raw]
    changed, entered = [], False
    for line, bare in zip(raw, lines):
        if OFF_SWITCH.search(bare):
            return True
        if any(f in bare for f in GUARD_FLAGS) and re.search(r"(?<![\w.-])claude(?![\w./-])", bare):
            return True
        if "telegram-bridge" in bare and BRIDGE_STOP.search(bare):
            return True
        targets = REDIRECT.findall(bare)
        if targets and _guard_word(targets, cwd, home):
            return True
        mutates = bool(MUTATOR.search(bare))
        named = _guard_word(bare.split() + WORD_BREAK.split(bare), cwd, home)
        if named and (mutates or not _inert(line, cwd, home)):
            return True
        if mutates or targets:
            changed.append(bare)
        entered |= named and bool(re.search(r"(?<![\w-])(?:cd|pushd)\s", bare))
    if not changed:
        return False
    if entered:
        return True
    names = _bound(lines, cwd, home)
    return any(re.search(r"\$[@*0-9]" if n == "@" else USE.format(re.escape(n)), c) for n in names for c in changed)


def _guards_off(ws, home):
    main = {w for w in ws if "/.claude/worktrees/" not in w}
    if ".claude" in ws and _any(ws, ("settings*.json",)):
        return True
    if _any(main, GUARD_FILES) or "hooks.json" in ws or _any(ws, GUARD_FLAGS):
        return True
    if any(re.fullmatch(r"HIMMEL_\w*_OK=1|\w*_BYPASS\w*=1", w) for w in ws):
        return True
    return any(fnmatch.fnmatchcase(w, "telegram-bridge*") for w in ws) and bool({"stop", "disable", "mask", "kill"} & ws)


RULES = (("disk-wipe", _disk_wipe), ("secret-read", _secret_read), ("main-history", _main_history),
         ("approval-system", _approval_system), ("guards-off", _guards_off))


def check(argv, texts, cwd, home, extra=(), trust=None, cmd=None, checkout=None):
    """The name of the first rule the request trips, else None. `extra` only adds patterns; `trust` pins the
    brief-lint.sh that is excepted, `cmd` is the command string when the request is one, and `checkout` is the one
    whose `WRITERS` are known."""
    ws = word_set(argv, texts, cwd, home)
    sets = _writer_sets(argv, texts, cwd, home, checkout, cmd) or [ws]
    if ws is None or None in sets:
        return "oversize"
    for name, rule in RULES:
        script = _lints(argv, cwd, trust, cmd) if rule is _guards_off else None
        if script is not None:
            own = word_set(argv, [], cwd, home)
            if own is None or rule(own, home) or any(_mutating_text(t, cwd, home) for t in texts if t != script):
                return name
        elif any(rule(s, home) for s in ([units(argv, texts, cwd, home)] if rule is _main_history else sets)):
            return name
    if any(isinstance(p, str) and p and _any(ws, (p,)) for p in extra):
        return "extra"
    return None
