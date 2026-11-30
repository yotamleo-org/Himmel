"""never_remote — the floor of what an AFK `run` request may never name.

Installed root-owned next to the helper, so a config cannot remove it; changing it
takes a himmel PR plus a re-install at the station. `/etc/himmel/afk-sudo.json`
may only ADD patterns (`never_remote_extra`).

One word set per request: every argv element and its whitespace-split words, the words
of each file argument and stdin, each also in its trimmed, `key=value`, path-normalised,
realpath'd and basename forms (links resolve before `..`, as the kernel opens a path).
A word that derives more than MAX_FORMS forms, or whose path the kernel cannot walk (`landing`: a walk that fails for
any reason but a missing name or a name under a non-directory), is refused as `oversize`. secret-read and
approval-system are membership tests on that set; main-history tests the same forms one command at a time (`units`),
so words spread over a lint's arguments or a brief's lines are not a push. Co-occurrence over-blocks (an unrelated
`main` next to `git push -f`); that cost is accepted.

disk-wipe and guards-off judge what a command runs (the command model, below `RULES`): a word inside a path, an
argument, a quoted string, a `cd` target or a text the command only reads is never a wipe or a guard switch.
"""
import fnmatch
import itertools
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
            if name is None:  # the end of a link target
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
    # A bare word (`rm`) only names a path under cwd if that path exists; else cwd `/` makes `/rm`.
    if "/" not in w and not w.startswith(HOME_FORMS) and not os.path.lexists(n):
        return set()
    try:
        r = landing(p)  # realpath of the joined path: `link/..` is the link target's parent
    except ValueError:  # a NUL in the word (a binary file's text): it names no path, the lexical form is all there is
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
            if v[0] == "=":  # a leading = run derives the word after it once, not one form per =
                todo.append((v.lstrip("="), False))
            elif "=" in v:
                todo.append((v.split("=", 1)[1], False))
            if v[0] in "+:" and len(v) > 1:  # a refspec: +main forces main, :main deletes it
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


def units(argv, texts, cwd, home, lines=None):
    """The facts of each command main-history judges: the argv, and each line of a file copy or stdin, read both as
    written and with each backslash and newline dropped (a heuristic: the shell keeps them in a comment or single
    quotes). A line that expands a `$` word also holds the facts of the argv words and of every line of the text that
    binds a value (a `key=value` word, whose quoted or array value spans words, and lines while a `(` it opens stays
    open, or a `for`, `select`, `set` or `read` line), which a script reads through its arguments and variables. The
    argv also holds the force, main and main-ref facts of every file copy and the stdin, which a program it runs may
    read as arguments (`xargs git push --force origin` with `main` on stdin), but never their program or push words.
    `lines` names the texts read line by line (default: every text); the command model passes only the code a command
    runs, so a doc or a brief a command reads is data. None for a word with too many forms."""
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
    for t in texts if lines is None else lines:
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


def _guards_off(ws, home):
    # A worktree copy is the worker's own to change; the primary checkout and the live settings are not.
    main = {w for w in ws if "/.claude/worktrees/" not in w}
    if _any(main, GUARD_FILES) or "hooks.json" in ws or _any(ws, GUARD_FLAGS):
        return True
    if any(re.fullmatch(r"HIMMEL_\w*_OK=1|\w*_BYPASS\w*=1", w) for w in ws):
        return True
    return any(fnmatch.fnmatchcase(w, "telegram-bridge*") for w in ws) and bool({"stop", "disable", "mask", "kill"} & ws)


RULES = (("secret-read", _secret_read), ("disk-wipe", _disk_wipe), ("main-history", _main_history),
         ("approval-system", _approval_system), ("guards-off", _guards_off))

SHELLS = frozenset(("sh", "bash", "dash", "zsh", "ksh", "mksh", "ash", "yash"))
INTERP = re.compile(r"(python|pypy|perl|ruby|lua|php|node|nodejs|bun|deno|tclsh|Rscript|osascript)[0-9.]*|[gmn]?awk")
WRAPPERS = frozenset(("env", "sudo", "doas", "timeout", "nice", "nohup", "setsid", "stdbuf", "ionice", "chrt", "taskset",
                      "time", "command", "builtin", "exec", "xargs", "flock", "watch", "unbuffer", "rtk", "nsenter",
                      "chroot", "runuser", "su", "systemd-run", "tmux", "screen", "script", "parallel", "strace",
                      "ltrace", "unshare", "firejail", "bwrap", "ssh", "sg", "setpriv", "caffeinate", "systemd-inhibit",
                      "konsole", "xterm", "busybox"))
KEYWORDS = frozenset(("if", "then", "else", "elif", "fi", "do", "done", "while", "until", "!", "{", "}", "time",
                      "function", "coproc"))
WRITE_ALL = frozenset(("rm", "rmdir", "unlink", "shred", "truncate", "touch", "chmod", "chown", "chgrp", "chattr",
                       "setfacl", "mkdir", "mkfifo", "mknod", "tee", "sponge", "patch", "mv", "vi", "vim", "nvim", "nano",
                       "emacs", "ed", "ex", "code"))
WRITE_DEST = frozenset(("cp", "ln", "install", "rsync", "scp"))
GIT_WRITES = frozenset(("checkout", "restore", "reset", "apply", "am", "mv", "rm", "clean", "stash", "merge", "pull",
                        "rebase", "switch", "cherry-pick", "revert", "clone", "init"))
READERS = frozenset(("grep", "egrep", "fgrep", "rg", "ugrep", "cat", "head", "tail", "less", "more", "sed", "awk", "echo",
                     "printf", "journalctl", "ls", "stat", "wc", "jq"))
WRITE_REDIRS = (">", ">>", ">|", "&>", "&>>", "<>")
OPS = ("&>>", "<<<", "<<-", ";;&", "&&", "||", "|&", ";;", ";&", "<<", "<>", "<&", ">&", ">>", ">|", "&>", ";", "&", "|",
       "(", ")", "<", ">")
BYPASS_ENV = re.compile(r"HIMMEL_\w*_OK=1|\w*_BYPASS\w*=1")
WRITE_API = re.compile(r"writeFile|appendFile|copyFile|cpSync|renameSync|unlink|rmSync|mkdirSync|symlink|createWriteStream|"
                       r"write_text|write_bytes|json\.dump\b|shutil\.|os\.(replace|rename|remove|unlink|symlink|makedirs)|"
                       r"open\([^)\n]*[\"'][wax+]|syswrite|File\.write|>\s*\$|\bprint\s*\{")
SPAWN_API = re.compile(r"spawn|exec|system\s*\(|subprocess|Popen|child_process|environ|process\.env\.\w+\s*=|`")
ASSIGN = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)(\[[^\]]*\])?\+?=")
NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*|[0-9@*#?$!-]")
MARK = re.compile(r"\x01([^\x00\x02]*)\x00([^\x02]*)\x02|\x03(\d+)\x04")
OPAQUE, TEMP = "\x05", "\x06"
BUDGET = 20000


class _Bad(Exception):
    """A text the command model cannot read (an open quote, an open `$(`)."""


def _bt_end(text, i):
    """The index just past the backtick that closes one opened before i."""
    while i < len(text):
        if text[i] == "\\":
            i += 2
            continue
        if text[i] == "`":
            return i + 1
        i += 1
    raise _Bad()


def _dq_end(text, i):
    """The index just past the `"` that closes one opened before i."""
    while i < len(text):
        c = text[i]
        if c == "\\":
            i += 2
        elif c == '"':
            return i + 1
        elif text.startswith("$(", i):
            i = _close(text, i + 2)
        elif c == "`":
            i = _bt_end(text, i + 1)
        else:
            i += 1
    raise _Bad()


HEREDOC = re.compile(r"<<(-?)[ \t]*(?:'([^'\n]*)'|\"([^\"\n]*)\"|\\?([^\s;&|<>()]+))")


def _close(text, i, opener="(", closer=")"):
    """The index just past the closer that matches an opener before i, past quoted text, comments and here-doc bodies.
    In `${…}` (opener `{`) only a nested `${` opens."""
    depth, docs = 1, []
    while i < len(text):
        c = text[i]
        if c == "\\":
            i += 2
            continue
        if c == "\n" and docs:
            i += 1
            for strip, delim in docs:
                while i < len(text):
                    j = text.find("\n", i)
                    line, i = (text[i:], len(text)) if j < 0 else (text[i:j], j + 1)
                    if (line.lstrip("\t") if strip else line) == delim:
                        break
            docs = []
            continue
        if c == "#" and opener == "(" and (i == 0 or text[i - 1] in " \t\n;&|("):
            j = text.find("\n", i)
            i = len(text) if j < 0 else j
            continue
        if text.startswith("<<<", i):
            i += 3
            continue
        if text.startswith("$'", i):
            j = i + 2
            while j < len(text) and text[j] != "'":
                j += 2 if text[j] == "\\" else 1
            i = j + 1
            continue
        if c == "<" and opener == "(" and text.startswith("<<", i):
            m = HEREDOC.match(text, i)
            if m:
                docs.append((m.group(1) == "-", next(g for g in m.groups()[1:] if g is not None)))
                i = m.end()
                continue
        if c == "'":
            j = text.find("'", i + 1)
            if j < 0:
                raise _Bad()
            i = j + 1
            continue
        if c == '"':
            i = _dq_end(text, i + 1)
            continue
        if c == "`":
            i = _bt_end(text, i + 1)
            continue
        if text.startswith("$(", i) and opener == "{":
            i = _close(text, i + 2)
            continue
        if text.startswith("${", i) and opener == "{":
            depth += 1
            i += 2
            continue
        if c == opener and opener == "(":
            depth += 1
        elif c == closer:
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    raise _Bad()


def _subs_in(body, subs):
    """The `$(…)` and backtick texts of an unquoted here-doc body, which the shell runs."""
    i = 0
    while i < len(body):
        if body[i] == "\\":
            i += 2
        elif body.startswith("$(", i):
            j = _close(body, i + 2)
            subs.append(body[i + 2:j - 1])
            i = j
        elif body[i] == "`":
            j = _bt_end(body, i + 1)
            subs.append(body[i + 1:j - 1])
            i = j
        else:
            i += 1


def _lex(text, subs):
    """Shell tokens: ("w", value, raw) words, ("op", s), ("redir", s) and ("doc", here-doc) items. A value keeps each
    `$name` and `${name…}` as a VAR mark and each `$(…)`, backtick and `<(…)` as a SUB mark into subs."""
    text = re.sub(r"[\x00-\x07]", "�", text)
    toks, docs, n, i = [], [], len(text), 0
    val, raw, word = [], [], False

    def sub(inner):
        subs.append(inner)
        return f"\x03{len(subs) - 1}\x04"

    def dollar(i, dq=False):
        nxt = text[i + 1:i + 2]
        if nxt == "(":
            j = _close(text, i + 2)
            return sub(text[i + 2:j - 1]), j
        if nxt == "{":
            j = _close(text, i + 2, "{", "}")
            inner = text[i + 2:j - 1]
            m = NAME.match(inner, 1 if inner[:1] in "#!" and len(inner) > 1 else 0)
            if inner[:1] == "#" or not m:
                return OPAQUE, j
            rest = re.sub(r"^\[[^\]]*\]", "", inner[m.end():])
            default = rest[2:] if rest[:2] in (":-", ":=", ":+") else rest[1:] if rest[:1] in "-=+" and rest else ""
            default = default.strip(chr(34) + chr(39))
            return f"\x01{m.group(0)}\x00{OPAQUE if re.search(r'[$`\\\s]', default) else default}\x02", j
        if nxt == "'" and not dq:
            j = i + 2
            while j < n and text[j] != "'":
                j += 2 if text[j] == "\\" else 1
            if j >= n:
                raise _Bad()
            return text[i + 2:j].replace("\\n", "\n").replace("\\t", "\t").replace("\\'", "'"), j + 1
        m = NAME.match(text, i + 1)
        if m:
            return f"\x01{m.group(0)}\x00\x02", m.end()
        return "$", i + 1

    def flush():
        nonlocal val, raw, word
        if word:
            v, r = "".join(val), "".join(raw)
            if toks and toks[-1][0] == "redir" and toks[-1][1] in ("<<", "<<-"):
                d = {"delim": MARK.sub("", v), "quoted": any(c in r for c in "'\"\\"), "strip": toks[-1][1] == "<<-",
                     "body": None, "subs": []}
                toks[-1] = ("doc", d)
                docs.append(d)
            else:
                toks.append(("w", v, r))
        val, raw, word = [], [], False

    def bodies(i):
        for d in docs:
            if d["body"] is not None:
                continue
            lines = []
            while i < n:
                j = text.find("\n", i)
                line, i = (text[i:], n) if j < 0 else (text[i:j], j + 1)
                if (line.lstrip("\t") if d["strip"] else line) == d["delim"]:
                    break
                lines.append(line)
            d["body"] = "\n".join(lines)
            if not d["quoted"]:
                _subs_in(d["body"], d["subs"])
        return i

    while i < n:
        c = text[i]
        if c == "\\":
            if text[i + 1:i + 2] != "\n" and i + 1 < n:
                val.append(text[i + 1])
                raw.append(text[i:i + 2])
                word = True
            i += 2
        elif c == "'":
            j = text.find("'", i + 1)
            if j < 0:
                raise _Bad()
            val.append(text[i + 1:j])
            raw.append(text[i:j + 1])
            word, i = True, j + 1
        elif c == '"':
            j = i + 1
            while True:
                if j >= n:
                    raise _Bad()
                d = text[j]
                if d == '"':
                    j += 1
                    break
                if d == "\\" and text[j + 1:j + 2] in ('"', "\\", "$", "`", "\n"):
                    val.append(text[j + 1] if text[j + 1] != "\n" else "")
                    j += 2
                elif d == "$":
                    mk, j = dollar(j, True)
                    val.append(mk)
                elif d == "`":
                    k = _bt_end(text, j + 1)
                    val.append(sub(text[j + 1:k - 1].replace("\\`", "`")))
                    j = k
                else:
                    val.append(d)
                    j += 1
            raw.append(text[i:j])
            word, i = True, j
        elif c == "$" and text[i + 1:i + 2] == '"':
            i += 1
        elif c == "$":
            mk, j = dollar(i)
            val.append(mk)
            raw.append(text[i:j])
            word, i = True, j
        elif c == "`":
            k = _bt_end(text, i + 1)
            val.append(sub(text[i + 1:k - 1].replace("\\`", "`")))
            raw.append(text[i:k])
            word, i = True, k
        elif c in "<>" and text[i + 1:i + 2] == "(":
            j = _close(text, i + 2)
            sub(text[i + 2:j - 1])
            val.append(OPAQUE)
            raw.append(text[i:j])
            word, i = True, j
        elif c == "#" and not word:
            j = text.find("\n", i)
            i = n if j < 0 else j
        elif c in " \t\r":
            flush()
            i += 1
        elif c == "\n":
            flush()
            toks.append(("op", "\n"))
            i = bodies(i + 1)
        else:
            op = next((o for o in OPS if text.startswith(o, i)), None)
            if op is None:
                val.append(c)
                raw.append(c)
                word, i = True, i + 1
                continue
            if op[0] in "<>" or op.startswith("&>"):
                if word and "".join(raw).isdigit():
                    val, raw, word = [], [], False
                flush()
                toks.append(("redir", op))
            else:
                flush()
                toks.append(("op", op))
            i += len(op)
    flush()
    bodies(n)
    return toks


def _new_cmd(words=()):
    return {"words": list(words), "redirs": [], "docs": [], "here": [], "prev": None, "arrays": []}


def _commands(toks):
    """The simple commands of a token list; a command after `|` names the one before it (`prev`)."""
    out, cur, redir, i = [], _new_cmd(), None, 0
    while i < len(toks):
        t = toks[i]
        if t[0] == "w":
            w = (t[1], t[2])
            m = ASSIGN.match(w[0])
            if redir:
                (cur["here"] if redir == "<<<" else cur["redirs"]).append(w if redir == "<<<" else (redir, w))
                redir = None
            elif m and m.end() == len(w[0]) and toks[i + 1:i + 2] == [("op", "(")]:
                j, vals = i + 2, []
                while j < len(toks) and toks[j] != ("op", ")"):
                    if toks[j][0] == "w":
                        vals.append(toks[j][1])
                    j += 1
                cur["words"].append(w)
                cur["arrays"].append((m.group(1), vals))
                i = j + 1
                continue
            else:
                cur["words"].append(w)
        elif t[0] == "redir":
            redir = t[1]
        elif t[0] == "doc":
            cur["docs"].append(t[1])
        else:
            if cur["words"] or cur["redirs"] or cur["docs"]:
                out.append(cur)
            nxt = _new_cmd()
            if t[1] in ("|", "|&"):
                nxt["prev"] = cur
            cur, redir = nxt, None
        i += 1
    if cur["words"] or cur["redirs"] or cur["docs"]:
        out.append(cur)
    return out


class _Env:
    """What a text's words can expand to: its bindings (name → [(value, subs)]), positional args, the cwd and every
    directory a `cd` in the text may have moved to."""

    def __init__(self, home, cwd, binds=None, pos=(), bases=None):
        self.home, self.cwd = home, cwd
        self.binds = {k: list(v) for k, v in (binds or {}).items()}
        self.pos = list(pos)
        self.bases = list(bases or [cwd])
        self.overflow = False

    def child(self, pos=None):
        env = _Env(self.home, self.cwd, self.binds, self.pos if pos is None else pos, self.bases)
        env.overflow = self.overflow
        return env


def _expand(val, subs, env, depth=0):
    """The values a word can take, at most 32: each VAR by its bindings (then the positional args, $HOME and $PWD,
    else OPAQUE), each SUB as TEMP (a mktemp) or OPAQUE, plus the absolute words an echo or printf in it prints."""
    outs, pos = [""], 0
    for m in MARK.finditer(val):
        lit, pos = val[pos:m.start()], m.end()
        if m.group(3) is not None:
            k = int(m.group(3))
            inner = re.split(r"[|;&<>\n]", subs[k] if k < len(subs) else "", maxsplit=1)[0].split()
            opts = [TEMP if "mktemp" in inner else OPAQUE] + [w.strip(TRIM) for w in inner[1:] if inner[0] in ("echo", "printf")
                                                             and w.strip(TRIM).startswith(("/", "~"))]
        else:
            opts = _var(m.group(1), m.group(2), env, depth)
        outs = [o + lit + x for o in outs for x in opts][:32]
    return [o + val[pos:] for o in outs]


def _var(name, default, env, depth):
    if depth > 4 or not name:
        return [OPAQUE]
    if name in env.binds:
        vals = [b for b in env.binds[name] if b[0]] or env.binds[name]
        out = [x for v, s in vals[-8:] for x in _expand(v, s, env, depth + 1)]
    elif name.isdigit() and name != "0":
        k = int(name) - 1
        out = list(env.pos[k]) if k < len(env.pos) else [OPAQUE]
    elif name in "@*":
        out = [x for p in env.pos for x in p] or [OPAQUE]
    elif name == "HOME":
        out = [env.home]
    elif name == "PWD":
        out = [env.cwd]
    else:
        out = [OPAQUE]
    return (out + ([default] if default else []))[:32] or [""]


def _cands(word, subs, env):
    out = []
    for t in _expand(word[0], subs, env):
        out.append(t)
        if any(c.isspace() for c in t):
            out += t.split()
    return list(dict.fromkeys(out))


def _tforms(v, base, home):
    """The absolute forms of a target path: joined to base, normalised and walked as the kernel walks it. None when the
    kernel cannot walk it, so the caller fails closed."""
    p = v
    for pre in HOME_FORMS:
        if p == pre or p.startswith(pre + "/"):
            p = home + p[len(pre):]
            break
    if not p.startswith("/"):
        p = os.path.join(base, p)
    try:
        r = landing(p)
    except ValueError:
        return {os.path.normpath(p)}
    return None if r is None else {os.path.normpath(p), r}


def _bases(v, env, extra=()):
    return [env.cwd] if v.startswith(("/", "~", "$HOME")) else env.bases + list(extra)


def _real_top(w, home):
    """_top, but a top-level name only when it is a directory that is there: `rm -f "$X/name"` with X empty is no
    wipe."""
    if not _top(w, home):
        return False
    base = w[:-2] if w.endswith("/*") else w
    n = re.sub(r"^/+", "/", os.path.normpath(base)) if base else "/"
    return w.startswith(("~", "$")) or n in ("/", home) or os.path.isdir(n)


def _top_target(t, env):
    if not t or OPAQUE in t or TEMP in t:
        return False
    if env.overflow and not t.startswith(("/", "~", "$HOME")):
        return True
    if _real_top(t, env.home):
        return True
    for base in _bases(t, env):
        if "/" not in t and t not in (".", "..", "*", ".*") and not os.path.lexists(os.path.join(base, t)):
            continue
        forms = _tforms(t, base, env.home)
        if forms is None or any(_real_top(f, env.home) for f in forms):
            return True
    return False


def _device(t, env, opaque):
    """A disk device, as named or as its path lands. An unknown value counts only when opaque is set and it is the whole
    target (a disk tool on `"$dev"`, not `dd of="$dir/img"`)."""
    v = t.split("=", 1)[1] if "=" in t and t.startswith(("-", "of=", "if=")) else t
    if TEMP in v:
        return False
    if OPAQUE in v:
        return opaque and v.strip("/") == OPAQUE
    if _any({v}, DISK_DEVS):
        return True
    if "/" in v:
        for base in _bases(v, env):
            if _any(_tforms(v, base, env.home) or (), DISK_DEVS):
                return True
    return False


def _guard(t, env, extra=()):
    if TEMP in t or not t:
        return False
    if OPAQUE in t:
        return "/.claude/worktrees/" not in t and (_any({t}, GUARD_FILES) or t.endswith("/hooks.json"))
    v = t.split("=", 1)[1] if t.startswith("-") and "=" in t else t
    if env.overflow and not v.startswith(("/", "~", "$HOME")):
        return True
    for base in _bases(v, env, extra):
        forms = _tforms(v, base, env.home)
        if forms is None:
            return True
        if any("/.claude/worktrees/" not in f and (_any({f}, GUARD_FILES) or os.path.basename(f) == "hooks.json")
               for f in forms):
            return True
    return False


def _operands(args, cands):
    """The candidates of every non-option argument (all of them after `--`)."""
    out, dashdash = [], False
    for a, c in zip(args, cands):
        if not dashdash and a[0] == "--":
            dashdash = True
        elif dashdash or not (a[0].startswith("-") and len(a[0]) > 1):
            out.append(c)
    return out


def _opt_value(args, cands, shorts, longs):
    """The candidates of an option's value: `-o X`, `-oX`, `--output X` and `--output=X`."""
    out = []
    for i, a in enumerate(args):
        v = a[0]
        if v in shorts or v in longs:
            out += cands[i + 1] if i + 1 < len(cands) else []
        elif any(v.startswith(lg + "=") for lg in longs):
            out.append(v.split("=", 1)[1])
        elif any(v.startswith(s) and len(v) > len(s) and not v.startswith("--") for s in shorts):
            out.append(v[2:])
    return out


def _write_targets(p, args, cands, env):
    """(candidates, extra bases) of the paths a program writes: every operand of a writer, a copy's destination, an
    in-place edit's files, dd's of=, curl's -o and a git write's paths (against its -C)."""
    ops = _operands(args, cands)
    flat = lambda ls: [t for x in ls for t in x]  # noqa: E731
    vals = [a[0] for a in args]
    if p in WRITE_ALL:
        return flat(ops), ()
    if p in WRITE_DEST:
        tdir = _opt_value(args, cands, ("-t",), ("--target-directory",))
        if tdir:
            return tdir, ()
        if p == "install" and "-d" in vals:
            return flat(ops), ()
        return (ops[-1] if len(ops) >= 2 else []), ()
    if p == "sed" and any(v.startswith("--in-place") or (v[:1] == "-" and v[1:2] != "-" and "i" in v[1:]) for v in vals):
        script = any(v in ("-e", "-f", "--expression", "--file") or v.startswith(("--expression=", "--file=")) for v in vals)
        return flat(ops if script else ops[1:]), ()
    if p in ("perl", "ruby") and any(v[:1] == "-" and v[1:2] != "-" and "i" in v[1:] for v in vals):
        return flat(ops), ()
    if p.endswith("awk") and "inplace" in vals:
        return flat(ops[1:]), ()
    if p in ("yq", "sponge") and "-i" in vals:
        return flat(ops), ()
    if p == "dd":
        return [t[3:] for t in flat(cands) if t.startswith("of=")], ()
    if p == "curl":
        return _opt_value(args, cands, ("-o",), ("--output",)), ()
    if p == "wget":
        return _opt_value(args, cands, ("-O",), ("--output-document",)), ()
    if p == "git":
        extra, i = [], 0
        while i < len(args) and args[i][0].startswith("-"):
            if args[i][0] in ("-C", "-c") and i + 1 < len(args):
                if args[i][0] == "-C":
                    extra += [os.path.join(env.cwd, t) for t in cands[i + 1] if OPAQUE not in t and TEMP not in t]
                i += 1
            i += 1
        if i < len(args) and args[i][0] in GIT_WRITES:
            return flat(_operands(args[i + 1:], cands[i + 1:])), tuple(extra)
    return [], ()


class _Ctx:
    def __init__(self, home, files, stdin):
        self.home, self.files, self.stdin = home, files, stdin
        self.hits, self.code, self.seen, self.budget = set(), set(), set(), BUDGET


def _loose(text, env, ctx, depth):
    """The word-set rules over one text the model cannot follow (a non-shell program, an unreadable text): a disk tool
    or device anywhere; rm only as a quoted word beside a quoted top-level path (`["rm", "-rf", "/"]`); each quoted
    string with a space judged as the shell command it may be (`os.system("rm -rf /")`); a guard path only in code that
    calls a write API, a bypass flag or assignment only in code that spawns a process or sets the environment."""
    ws = word_set([], [text], env.cwd, env.home)
    if ws is None:
        ctx.hits.update(("disk-wipe", "guards-off"))
        return
    quoted = set(re.findall(r"[\"'`]([^\"'`\n]{1,4096})[\"'`]", text))
    if _any(ws, DISK_CMDS) or _any(ws, DISK_DEVS) or ("rm" in quoted and any(_real_top(q, env.home) for q in quoted)) or \
            ("btrfs" in ws and "delete" in ws and any(w == "/" or fnmatch.fnmatchcase(w, "/@*") for w in ws)):
        ctx.hits.add("disk-wipe")
    main = {w for w in ws | quoted if "/.claude/worktrees/" not in w}
    if WRITE_API.search(text) and (_any(main, GUARD_FILES) or any(os.path.basename(w) == "hooks.json" for w in main)):
        ctx.hits.add("guards-off")
    words = ws | quoted
    if SPAWN_API.search(text) and (any(BYPASS_ENV.fullmatch(w) or any(f in w for f in GUARD_FLAGS) for w in words) or (
            any(fnmatch.fnmatchcase(w, "telegram-bridge*") for w in words) and bool({"stop", "disable", "mask", "kill"} & words))):
        ctx.hits.add("guards-off")
    if depth < 8:
        for q in quoted:
            if " " in q.strip():
                _walk(q, env, ctx, depth + 1)


def _walk(text, env, ctx, depth, loose=False):
    """Judge every command a shell text runs."""
    if loose or depth > 8:
        _loose(text, env, ctx, depth)
        return
    subs = []
    try:
        cmds = _commands(_lex(text, subs))
    except _Bad:
        _loose(text, env, ctx, depth + 1)
        return
    env = env.child()
    for c in cmds:
        _bind(c, subs, env)
    for c in cmds:
        _command(c, subs, env, ctx, depth)
    for s in subs:
        _walk(s, env, ctx, depth + 1)
    for c in cmds:
        for d in c["docs"]:
            for s in d["subs"]:
                _walk(s, env, ctx, depth + 1)


def _bind(c, subs, env):
    """Record what a command binds: assignments, arrays, `export`-style words, `for … in`, `read` and `set --`; and
    each directory a `cd` moves to."""
    ws, k = c["words"], 0
    while k < len(ws) and (ws[k][0] in KEYWORDS or ASSIGN.match(ws[k][0])):
        m = ASSIGN.match(ws[k][0])
        if m:
            env.binds.setdefault(m.group(1), []).append((ws[k][0][m.end():], subs))
        k += 1
    for name, vals in c["arrays"]:
        env.binds.setdefault(name, []).extend((v, subs) for v in vals)
    prog, rest = (ws[k][0], ws[k + 1:]) if k < len(ws) else ("", [])
    if prog in ("export", "local", "declare", "typeset", "readonly"):
        for w in rest:
            m = ASSIGN.match(w[0])
            if m:
                env.binds.setdefault(m.group(1), []).append((w[0][m.end():], subs))
    elif prog in ("for", "select") and len(rest) > 1 and rest[1][0] == "in":
        env.binds.setdefault(rest[0][0], []).extend((w[0], subs) for w in rest[2:])
    elif prog in ("read", "mapfile", "readarray"):
        here = [(h[0], subs) for h in c["here"]] or [(OPAQUE, subs)]
        for w in rest:
            if not w[0].startswith("-") and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", w[0]):
                env.binds.setdefault(w[0], []).extend(here)
    elif prog == "set" and any(w[0] == "--" for w in rest):
        i = [w[0] for w in rest].index("--")
        new = [_cands(w, subs, env) for w in rest[i + 1:]]
        env.pos = [list(dict.fromkeys((new[k] if k < len(new) else []) + (env.pos[k] if k < len(env.pos) else [])))
                   for k in range(max(len(env.pos), len(new)))]
    elif prog in ("cd", "pushd"):
        ops = [w for w in rest if not w[0].startswith("-")]
        for t in (_cands(ops[0], subs, env) if ops else [env.home]):
            if OPAQUE not in t and TEMP not in t:
                for base in list(env.bases):
                    for f in _tforms(t, base, env.home) or ():
                        if f not in env.bases:
                            if len(env.bases) >= 32:
                                env.overflow = True
                            else:
                                env.bases.append(f)


def _command(c, subs, env, ctx, depth):
    for op, w in c["redirs"]:
        if op in WRITE_REDIRS:
            for t in _cands(w, subs, env):
                if _device(t, env, False):
                    ctx.hits.add("disk-wipe")
                if _guard(t, env):
                    ctx.hits.add("guards-off")
    _argv(c["words"], subs, env, ctx, depth, c, None)


def _argv(words, subs, env, ctx, depth, c, via):
    """Judge one command's words: skip keywords and assignments (a bypass assignment counts), find the program."""
    ctx.budget -= 1
    if ctx.budget <= 0:
        raise _Bad()
    k = 0
    while k < len(words) and (words[k][0] in KEYWORDS or ASSIGN.match(words[k][0])):
        if ASSIGN.match(words[k][0]) and any(BYPASS_ENV.fullmatch(t) for t in _cands(words[k], subs, env)):
            ctx.hits.add("guards-off")
        k += 1
    if k >= len(words) or words[k][0] in ("for", "select", "case", "in", "esac"):
        return
    args = words[k + 1:]
    cands = [_cands(a, subs, env) for a in args]
    for t in _expand(words[k][0], subs, env):
        computed = OPAQUE in t or TEMP in t
        p = "" if computed else os.path.basename(t)
        _prog(p, args, cands, subs, env, ctx, depth, c, via)
        if not computed and "/" in t:
            _run_path(t, args, cands, env, ctx, depth)


def _prog(p, args, cands, subs, env, ctx, depth, c, via):
    hits, flat = ctx.hits, [t for x in cands for t in x]
    words = set(flat) | {p}
    if (p == "" or p.startswith("claude")) and any(f in t for t in flat for f in GUARD_FLAGS):
        hits.add("guards-off")
    if p in ("export", "declare", "typeset", "readonly", "local", "env") and any(BYPASS_ENV.fullmatch(t) for t in flat):
        hits.add("guards-off")
    if p not in READERS and any(fnmatch.fnmatchcase(t, "telegram-bridge*") for t in flat) and \
            {"stop", "disable", "mask", "kill"} & words:
        hits.add("guards-off")
    recursive = any(re.fullmatch(r"-[A-Za-z]*[rR][A-Za-z]*|--recursive", a[0]) for a in args)
    whole = [t for a in args for t in _expand(a[0], subs, env)]
    if p == "" and any(_device(t, env, False) or (recursive and _top_target(t, env)) for t in whole):
        hits.add("disk-wipe")
    if p == "rm":
        targets = [t for x in _operands(args, cands) for t in x]
        if via == "xargs":
            targets += _piped(c, subs, env, ctx)
        if any(_top_target(t, env) for t in targets):
            hits.add("disk-wipe")
    if p == "find":
        vals = [a[0] for a in args]
        execs = [vals[j + 1] for j, v in enumerate(vals[:-1]) if v in ("-exec", "-execdir", "-ok", "-okdir")]
        lead = len(list(itertools.takewhile(lambda v: not v.startswith(("-", "(", "!")), vals)))
        roots = [t for x in cands[:lead] for t in x]
        if ("-delete" in vals or any(os.path.basename(e) == "rm" for e in execs)) and any(_top_target(t, env) for t in roots):
            hits.add("disk-wipe")
    if p == "btrfs" and "delete" in words and any(t == "/" or fnmatch.fnmatchcase(t, "/@*") for t in flat):
        hits.add("disk-wipe")
    disk_tool = _any({p}, DISK_CMDS) or p in ("shred", "badblocks") or \
        (p == "cryptsetup" and bool({"luksFormat", "luksErase"} & words))
    if disk_tool and any(_device(t, env, True) for t in flat):
        hits.add("disk-wipe")
    targets, extra = _write_targets(p, args, cands, env)
    if any(_device(t, env, p == "dd") for t in targets):
        hits.add("disk-wipe")
    if any(_guard(t, env, extra) for t in targets):
        hits.add("guards-off")
    if p in SHELLS:
        _shell(args, cands, env, ctx, depth, c, subs)
    elif p in ("source", ".") and cands:
        _script(cands[0], cands[1:], env, ctx, depth, False)
    elif p == "eval":
        vals = [_expand(a[0], subs, env) for a in args]
        combos = list(itertools.islice(itertools.product(*vals), 33))
        if len(combos) > 32:
            ctx.hits.update(("disk-wipe", "guards-off"))
        for combo in combos[:32]:
            _walk(" ".join(combo), env, ctx, depth + 1)
    elif p == "trap":
        for a in [a for a in args if not a[0].startswith("-")][:1]:
            for t in _expand(a[0], subs, env):
                _walk(t, env, ctx, depth + 1)
    elif p in WRAPPERS or p == "find":
        starts = [j for j, a in enumerate(args) if not a[0].startswith("-") and not ASSIGN.match(a[0])][:4]
        if p == "find":
            starts = [j + 1 for j, a in enumerate(args) if a[0] in ("-exec", "-execdir", "-ok", "-okdir")]
        for j in starts:
            _argv(args[j:], subs, env, ctx, depth + 1, c, p)
        for t in flat:
            if any(ch.isspace() for ch in t):
                _walk(t, env, ctx, depth + 1)
    elif INTERP.fullmatch(p):
        _interp(p, args, cands, env, ctx, depth, c, subs)


def _piped(c, subs, env, ctx):
    """The words a command reads on its stdin: the command before a `|`, a here-doc or here-string, else the request's
    stdin."""
    out = [t for h in c["here"] for t in _cands(h, subs, env)] + [t for d in c["docs"] for t in d["body"].split()]
    out += [t for f in _redirected(c, subs, env, ctx) for t in _xargs_words(f[1])]
    if c["prev"] is not None:
        out += [t for w in c["prev"]["words"][1:] for t in _cands(w, subs, env)]
    elif not c["here"] and not c["docs"] and ctx.stdin is not None:
        out += _xargs_words(ctx.stdin[1])
    return out


def _redirected(c, subs, env, ctx):
    """The (index, text) of every request file a `< file` redirect feeds the command."""
    return list(dict.fromkeys(h for op, w in c["redirs"] if op in ("<", "<>") for t in _cands(w, subs, env)
                              for h in _find_all(t, env, ctx)))


def _xargs_words(text):
    """The operands xargs reads from text: its quotes removed, as shlex reads them (plain words on an open quote)."""
    try:
        return shlex.split(text)
    except ValueError:
        out = []
        for line in text.split("\n"):
            try:
                out += shlex.split(line)
            except ValueError:
                out += line.split() + [w.strip("\"'") for w in line.split()]
        return out


def _stdin_code(c, subs, env, ctx, depth, loose):
    """Judge the code a program reads on its stdin."""
    sources = [h[0] for h in c["here"]] + [d["body"] for d in c["docs"]]
    for f in _redirected(c, subs, env, ctx):
        ctx.code.add(f[0])
        sources.append(f[1])
    if c["prev"] is not None:
        prev = c["prev"]["words"]
        sources.append(" ".join(t for w in prev[1:] for t in _cands(w, subs, env)[:1]))
        for w in prev[1:]:
            _script(_cands(w, subs, env), [], env, ctx, depth, loose, quiet=True)
    if not c["here"] and not c["docs"] and c["prev"] is None and ctx.stdin is not None:
        ctx.code.add(ctx.stdin[0])
        sources.append(ctx.stdin[1])
    for s in sources:
        _walk(s, env, ctx, depth + 1, loose)


def _shell(args, cands, env, ctx, depth, c, subs):
    """A shell: its -c string, its script operand or, with neither (or -s), its stdin."""
    j, code, stdin = 0, False, False
    while j < len(args):
        v = args[j][0]
        if v == "--":
            j += 1
            break
        if v[:1] not in "-+" or len(v) < 2:
            break
        if v.startswith("--"):
            j += 2 if v in ("--rcfile", "--init-file") else 1
            continue
        code |= "c" in v[1:]
        stdin |= "s" in v[1:]
        j += 2 if v[1:] in ("o", "O") else 1
    rest = cands[j:]
    if code:
        for t in _expand(args[j][0], subs, env) if rest else []:
            _walk(t, env.child(rest[2:]), ctx, depth + 1)
    elif rest and not stdin:
        _script(rest[0], rest[1:], env, ctx, depth, False)
    else:
        _stdin_code(c, subs, env, ctx, depth, False)


def _interp(p, args, cands, env, ctx, depth, c, subs):
    """A non-shell interpreter: the word-set rule over its code (a -c/-e string, an awk program, its script, its stdin)."""
    awk, j = p.endswith("awk"), 0
    while j < len(args):
        v = args[j][0]
        if v == "--":
            j += 1
            break
        if v[:1] != "-" or v == "-":
            break
        if awk and v == "-f":
            _script(cands[j + 1] if j + 1 < len(cands) else [], [], env, ctx, depth, True)
            return
        if v == "-m":
            return
        if not awk and re.fullmatch(r"-[A-Za-z]*[ceEpr]", v):
            for t in _expand(args[j + 1][0], subs, env) if j + 1 < len(args) else []:
                _walk(t, env, ctx, depth + 1, True)
            return
        j += 2 if awk and v in ("-v", "-F", "-i") else 1
    rest = cands[j:]
    if rest and rest[0] != ["-"]:
        if awk:
            for t in _expand(args[j][0], subs, env):
                _walk(t, env, ctx, depth + 1, True)
        else:
            _script(rest[0], rest[1:], env, ctx, depth, True)
    else:
        _stdin_code(c, subs, env, ctx, depth, True)


def _find(t, env, ctx):
    """The (index, text) of the request's file a path names, else None."""
    return next(iter(_find_all(t, env, ctx)), None)


def _find_all(t, env, ctx):
    """Every (index, text) of the request's files a path can name: one, or past the directory cap every file whose
    path ends in it."""
    if OPAQUE in t or TEMP in t:
        return []
    for base in _bases(t, env):
        for f in _tforms(t, base, env.home) or ():
            if f in ctx.files:
                return [ctx.files[f]]
    if env.overflow and not t.startswith(("/", "~")):
        tail = "/" + os.path.normpath(t)
        return [h for f, h in ctx.files.items() if f.endswith(tail)]
    return []


def _script(op, rest, env, ctx, depth, loose, quiet=False):
    """Judge a script file a program runs (a shell's, `source`'s, an interpreter's operand) with rest as its args. A
    script whose text the request does not carry fails closed on a guard path among its args."""
    hits = list(dict.fromkeys(h for t in op for h in _find_all(t, env, ctx)))
    if not hits:
        if not quiet and any(_guard(t, env) for x in rest for t in x):
            ctx.hits.add("guards-off")
        return
    for hit in hits:
        ctx.code.add(hit[0])
        key = (hit[0], loose, tuple(x[0] if x else "" for x in rest))
        if key not in ctx.seen:
            ctx.seen.add(key)
            _walk(hit[1], env.child(rest), ctx, depth + 1, loose)


def _run_path(t, args, cands, env, ctx, depth):
    """A program named by a path: when it is a file the request carries, judge its text by its #! line."""
    hit = _find(t, env, ctx)
    if hit is None:
        return
    first = hit[1].split("\n", 1)[0]
    words = first[2:].split() if first.startswith("#!") else []
    prog = os.path.basename(words[0]) if words else "sh"
    if prog == "env" and len(words) > 1:
        prog = os.path.basename(next((w for w in words[1:] if not w.startswith("-")), "sh"))
    _script([t], cands, env, ctx, depth, prog not in SHELLS)


def _model(argv, texts, cwd, home, paths, line):
    """(the disk-wipe and guards-off hits, the texts main-history reads as lines) by the command model, or
    (None, None) when it gives up, so the word-set rules judge."""
    legacy = paths is None
    paths = [None] * len(texts) if legacy else list(paths) + [None] * (len(texts) - len(paths))
    files = {p: (i, texts[i]) for i, p in enumerate(paths[:len(texts)]) if p is not None}
    free = [i for i, p in enumerate(paths[:len(texts)]) if p is None]
    stdin = (free[-1], texts[free[-1]]) if free and line is None and not legacy else None
    ctx, env = _Ctx(home, files, stdin), _Env(home, cwd)
    try:
        if line is not None:
            _walk(line, env, ctx, 0)
            return ctx.hits, [texts[i] for i in sorted(ctx.code)] + [line]
        clean = [re.sub(r"[\x00-\x07]", "�", a) for a in argv]
        _argv([(a, a) for a in clean], [], env, ctx, 0, _new_cmd(), None)
        if legacy:
            for t in texts:
                _walk(t, env, ctx, 0)
            return ctx.hits, None
        return ctx.hits, [texts[i] for i in sorted(ctx.code)]
    except (_Bad, RecursionError, IndexError, KeyError, TypeError, ValueError):
        return None, None


def check(argv, texts, cwd, home, extra=(), paths=None, line=None, loose=False):
    """The name of the first rule the request trips, else None. `extra` only adds patterns. `paths` names the file
    each text was read from (None: the stdin, or on a grant the command itself, given as `line`, the shell text it
    runs); with neither, every text is judged as code. `loose` keeps the word-set rules for every rule."""
    ws = word_set(argv, texts, cwd, home)
    if ws is None:
        return "oversize"
    hits, lines = (None, None) if loose else _model(argv, texts, cwd, home, paths, line)
    for name, rule in RULES:
        if hits is not None and rule in (_disk_wipe, _guards_off):
            hit = name in hits
        elif rule is _main_history:
            hit = rule(units(argv, texts, cwd, home, lines), home)
        else:
            hit = rule(ws, home)
        if hit:
            return name
    if any(isinstance(p, str) and p and _any(ws, (p,)) for p in extra):
        return "extra"
    return None
