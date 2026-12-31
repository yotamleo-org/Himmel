#!/usr/bin/env bash
# guard-chief-ctl-role.sh - PreToolUse hook (matcher "Bash"): authority verbs and chief registration run
# only from the chief registered in chief-target.json, and fail CLOSED when that cannot be proven.
#
# Gated command shapes (any segment of the command, behind env/exec/command/nohup/time/sudo, bash/sh -c):
#   chief-ctl[.sh] ship|rule|priority|halt|answer   proof required
#   chief-target.sh register|pass-on                proof required; pass-on: the primary chief's T3 thread only
#   chief-target.sh retire                          denied for every hooked session, whatever its proof, unless
#                                                   the operator launched the session with CHIEF_CTL_ROLE_OK=1
#   chief.sh new|next                               proof required; a segment that names chief.sh and
#                                                   cannot be parsed is denied
# Read verbs (show, digest), `chief-target.sh confirm`, `chief.sh wrap|overflow` are not matched.
#
# Text overrides are denied outright: any HIMMEL_CP_TOKEN_FILE= or CHIEF_CTL_ROLE_OK= assignment word, and any
# --succeed-token-file argument, in the command (chief.sh passes that argument itself, where no hook sees it).
#
# Proof, either of:
#   native chief: $HIMMEL_CP_TOKEN_FILE names a regular file under <cp dir>/auth whose sha256 equals the
#                 token_sha256 of a native-waiter entry. An immediate replacement rotates it, so the predecessor's
#                 token (stale epoch) no longer matches; a staged succession keeps the predecessor token until
#                 the successor confirms.
#   T3 chief:     the hook input session_id equals json_extract(payload_json, '$.nativeThreadRef.nativeId') of a
#                 provider-thread row of an active mode=t3 entry whose nwo is the repo the verb acts for (its
#                 script's repo; --nwo for register). provider_session_id is never consulted.
# A missing or unreadable chief-target.json, an unreadable T3 database or an empty session_id means no proof.
#
# Bypass (operator, set in the LAUNCHING shell; a per-call prefix does not reach the hook):
#   CHIEF_CTL_ROLE_OK=1 claude        proves the role; it never allows `retire` text overrides or the
#                                     --succeed-token-file argument.
# Env seams: CP_STATE_DIR (default ~/.himmel/state/cp), GUARD_CHIEF_CTL_T3_DB (default
#   ${T3CODE_HOME:-~/.t3}/userdata/statev2.sqlite).
# Exit 0 allow; 2 deny. Platform: bash 3.2-safe; python3 (sqlite3 module).
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -uo pipefail

input=""
IFS= read -r -d '' input 2>/dev/null  # swallow-ok: read -d '' returns 1 at end of input
if [ -z "$input" ]; then
    echo "guard-chief-ctl-role: DENIED - the hook input is empty, so the command cannot be inspected (fail closed)" >&2
    exit 2
fi
strip_quoting() {
    local LC_ALL IFS parts
    LC_ALL=C
    # shellcheck disable=SC2141
    IFS="'\"\\"
    set -f
    # shellcheck disable=SC2206
    parts=($input)
    IFS=''
    plain="${parts[*]-}"
    set +f
}
strip_quoting
case "$plain" in
    *chief-ctl*|*chief-target*|*chief.sh*|*thread-doc*|*HIMMEL_CP_TOKEN_FILE*|*CHIEF_CTL_ROLE_OK*|*succeed-token-file*) ;;
    *) case "$input" in *'\u'*|*"\$'"*|*'$\"'*|*'\\\n'*) ;; *) exit 0 ;; esac ;;
esac

if ! command -v python3 >/dev/null 2>&1; then
    echo "guard-chief-ctl-role: DENIED - python3 is missing, so the caller's role cannot be proven (fail closed)" >&2
    exit 2
fi

if false; then : <<'PYEOF'
import hashlib, json, os, re, shlex, shutil, sqlite3, subprocess, sys

AUTH_VERBS = {"ship", "rule", "priority", "halt", "answer"}
WRAPPERS = {"env", "exec", "command", "nohup", "time", "sudo", "builtin"}
SHELLS = {"bash", "sh", "zsh", "dash", "ksh"}
NAMES = re.compile(r"chief-ctl|chief-target|chief\.sh")
OVERRIDE = re.compile(r"(^|[\s;&|(`'\"{])(HIMMEL_CP_TOKEN_FILE|CHIEF_CTL_ROLE_OK)\+?=")
SOURCE_SET = re.compile(r"(?:^|[\s;&|(`'\"{]|-[A-Za-z]*S)(CHIEF_TARGET_THREAD_LIST|CP_STATE_DIR|T3_SEND_BIN|T3_USERDATA|"
                        r"T3CODE_HOME|T3_ACP_MCP_NODE|T3_ACP_MCP_ENTRYPOINT|HOME)\+?=")
DYNAMIC = re.compile(r"[$`]")
EXPANDS = re.compile(r"[$`{*?\[]")
BRACE_WORD = re.compile(r"^[^/{]*\{[^/]*?(?:,|\.\.)")
ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*\+?=")
CD_WORD = re.compile(r"(?:^|[\s;&|(`{])(?:cd|pushd|popd)(?:\s|$)")
CMD_EXPAND = re.compile(r"(?:^|[;&|\n({`])\s*(?:[A-Za-z_][A-Za-z0-9_]*\+?=\S*\s+)*[$`]")
ENV_INJECT = re.compile(r"(?:^|[\s;&|(`{])(?:BASH_ENV|ENV|BASH_FUNC_[^\s=]*)\+?=")
PATH_SET = re.compile(r"(?:^|[\s;&|(`{])PATH\+?=")
ENV_CHDIR = re.compile(r"chdir|(?:^|[\s'\"S])--c(?:h(?:d(?:ir?)?)?)?(?:[=\s]|$)|(?:^|\s)-[A-Za-z]*C")


def ansi_body(body):
    s = re.sub(r"\\c(.)", lambda x: chr(ord(x.group(1)) & 31), body)
    try:
        s = s.encode("latin-1", "backslashreplace").decode("unicode_escape")
    except (UnicodeError, ValueError):
        pass
    return "'" + s.replace("'", "'\\''") + "'"


def normalize(cmd):
    out = []
    state = "out"
    i, n = 0, len(cmd)
    while i < n:
        c = cmd[i]
        nxt = cmd[i + 1] if i + 1 < n else ""
        if state == "single":
            out.append(c)
            if c == "'":
                state = "out"
            i += 1
        elif c == "\\" and nxt == "\n":
            i += 2
        elif c == "\\" and nxt:
            out.append(c + nxt)
            i += 2
        elif state == "double":
            out.append(c)
            if c == '"':
                state = "out"
            i += 1
        elif c == "'":
            out.append(c)
            state = "single"
            i += 1
        elif c == '"':
            out.append(c)
            state = "double"
            i += 1
        elif c == "$" and nxt == "'":
            j = i + 2
            while j < n and cmd[j] != "'":
                j += 2 if cmd[j] == "\\" else 1
            if j < n:
                out.append(ansi_body(cmd[i + 2:j]))
                i = j + 1
            else:
                out.append(c)
                i += 1
        elif c == "$" and nxt == '"':
            out.append('"')
            state = "double"
            i += 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def deny(msg):
    sys.stderr.write("guard-chief-ctl-role: DENIED - " + msg + "\n")
    sys.stderr.write("Run it from the registered chief session; the operator may launch the session with "
                     "CHIEF_CTL_ROLE_OK=1 (set in the launching shell, a per-call prefix does not reach the hook).\n")
    sys.exit(2)


REDIR_OP = re.compile(r"^(?:<<<|<<|<>|>>|>&|<&|>\||&>>?|[<>])$")
NAMED_FD = re.compile(r"^\{.*\}$", re.S)
BRACE_REDIR = re.compile(r"\}\s*[<>]")
REDIR_TEXT = re.compile(r"(?:[0-9]*|\{[^\s{}]*\})(?:<<<|<<|<>|>>|>&[0-9-]*|<&[0-9-]*|>\||[<>])|&>>?")


def drop_redirections(toks):
    out = []
    i = 0
    while i < len(toks):
        t = toks[i]
        if REDIR_OP.match(t):
            i += 2
        elif (t.isdigit() or NAMED_FD.match(t)) and i + 1 < len(toks) and REDIR_OP.match(toks[i + 1]):
            i += 3
        else:
            out.append(t)
            i += 1
    return out


ENV_LONG = {"unset": 1, "chdir": 1, "argv0": 1, "split-string": 2, "default-signal": 0,
            "ignore-signal": 0, "block-signal": 0, "ignore-environment": 0, "null": 0,
            "debug": 0, "list-signal-handling": 0}
ENV_SHORT_ARG = "uCPa"
ENV_ESCAPE = re.compile(r"\\(.)", re.S)


def env_decode(s):
    def one(m):
        c = m.group(1)
        if c in "_tnrvf":
            return " "
        return "" if c == "c" else c
    return ENV_ESCAPE.sub(one, s)


def env_split_payloads(toks):
    out = []
    for i, t in enumerate(toks):
        if os.path.basename(t) != "env":
            continue
        j = i + 1
        while j < len(toks):
            a = toks[j]
            if ASSIGN.match(a):
                j += 1
                continue
            if not a.startswith("-") or a in ("-", "--"):
                break
            payload = None
            if a.startswith("--"):
                name, eq, val = a[2:].partition("=")
                kinds = {ENV_LONG[k] for k in ENV_LONG if name and k.startswith(name)}
                if 2 in kinds or (len(name) >= 2 and "split-string".startswith(name)):
                    if eq:
                        payload, j = val, j + 1
                    else:
                        payload, j = (toks[j + 1] if j + 1 < len(toks) else ""), j + 2
                elif 1 in kinds and not eq:
                    j += 2
                else:
                    j += 1
            else:
                body = a[1:]
                nxt = j + 1
                for k, ch in enumerate(body):
                    if ch == "S" or ch in ENV_SHORT_ARG:
                        rest = body[k + 1:]
                        if rest:
                            val = rest
                        else:
                            val = toks[j + 1] if j + 1 < len(toks) else ""
                            nxt = j + 2
                        if ch == "S":
                            payload = val
                        break
                j = nxt
            if payload is not None:
                out.append(env_decode(payload) + " " + " ".join(toks[j:]))
    return out


def segments(cmd):
    lex = shlex.shlex(cmd.replace("\n", " ; "), posix=True, punctuation_chars=True)
    lex.whitespace_split = True
    lex.commenters = ""
    segs, cur = [], []
    for tok in lex:
        if tok and all(c in "();<>|&" for c in tok):
            if REDIR_OP.match(tok):
                cur.append(tok)
            elif tok in ("(", ")") or "|" in tok or "&" in tok or ";" in tok:
                if cur:
                    segs.append(cur)
                cur = []
            else:
                cur.append(tok)
        else:
            cur.append(tok)
    if cur:
        segs.append(cur)
    return segs


def strip_prefix(toks):
    toks = list(toks)
    while toks:
        t = toks[0]
        if ASSIGN.match(t) or t in ("!", "{", "if", "then", "do", "else", "while", "until", "export"):
            toks.pop(0)
        elif os.path.basename(t) in WRAPPERS:
            toks.pop(0)
            while toks and (toks[0].startswith("-") or ASSIGN.match(toks[0])):
                toks.pop(0)
        else:
            break
    return toks


def unescape_dq(s):
    return re.sub(r"\\([$`\"\\])", r"\1", s.replace("\\\n", ""))


def classify_both(text, found, depth):
    plain = unescape_dq(text)
    forms = []
    for form in (text, plain, normalize(text), normalize(plain)):
        if form not in forms:
            forms.append(form)
    for form in forms:
        classify(form, found, depth)


ANSI_ANY = re.compile(r"\$'((?:[^'\\]|\\.)*)'", re.S)
SEGMENT_SPLIT = re.compile(r"[\n;&|()`{}]")
WORD_SPLIT = re.compile(r"[\s;&|()`{}<>=]+")
STUCK_FLAG = re.compile(r"^-[A-Za-z]*S(?=chief)")


def marks_stripped(text):
    text = unescape_dq(text)
    text = ANSI_ANY.sub(lambda m: ansi_body(m.group(1)), text)
    return re.sub(r"[\\'\"$]", "", text)


def strip_marks(text):
    return REDIR_TEXT.sub(" ", marks_stripped(text))
GATED_AFTER = {
    "chief-ctl": AUTH_VERBS,
    "chief-target.sh": {"register", "retire", "pass-on"},
    "chief.sh": {"new", "next"},
}


ENV_WORD = re.compile(r"(?:^|[\s;&|()`'\"])(?:\S*/)?env(?:[\s'\"]|$)")
ENV_SPLIT_OPT = re.compile(r"(?:^|[\s'\"])(?:-[A-Za-z]*S|--s)")
SAFE_VERBS = {"show", "digest", "confirm", "wrap"}


def gated_canon(word):
    base = os.path.basename(STUCK_FLAG.sub("", word))
    canon = "chief-ctl" if base.startswith("chief-ctl") else base
    return canon if canon in GATED_AFTER else None


def scan_quote_stripped(text, found):
    classified = {item[1] for item in found}
    texts = [text]
    plain = marks_stripped(text)
    env_split = bool(ENV_WORD.search(plain) and ENV_SPLIT_OPT.search(plain))
    if env_split:
        texts.append(env_decode(unescape_dq(text)))
    for tx in texts:
        chunks = SEGMENT_SPLIT.split(strip_marks(tx))
        whole = marks_stripped(tx)
        if BRACE_REDIR.search(whole):
            chunks.append(whole)
        for seg in chunks:
            words = WORD_SPLIT.split(seg)
            for idx, w in enumerate(words):
                canon = gated_canon(w)
                if not canon:
                    continue
                verbs = GATED_AFTER[canon]
                for later in words[idx + 1:]:
                    if later in verbs and canon + " " + later not in classified:
                        found.append(("unparsed", ""))
                        return
    if env_split:
        words = WORD_SPLIT.split(marks_stripped(texts[-1]))
        for idx, w in enumerate(words[:-1]):
            if gated_canon(w) and words[idx + 1] and words[idx + 1] not in SAFE_VERBS:
                found.append(("unparsed", ""))
                return


def classify(cmd, found, depth=0):
    if depth > 4:
        found.append(("unparsed", ""))
        return
    for seg in segments(cmd):
        found.append(("seen", "", seg))
        bare = drop_redirections(seg)
        for payload in env_split_payloads(bare):
            classify_both("env " + payload, found, depth + 1)
        toks = strip_prefix(bare)
        if not toks:
            continue
        prog = os.path.basename(toks[0])
        full_rest = None
        if prog in SHELLS:
            rest = toks[1:]
            full_rest = rest
            for i, t in enumerate(rest[:-1]):
                if re.fullmatch(r"-[A-Za-z]*c[A-Za-z]*", t):
                    classify_both(rest[i + 1], found, depth + 1)
            rest = [t for t in rest if not t.startswith("-")]
            if not rest:
                continue
            toks = strip_prefix(rest)
            if not toks:
                continue
            prog = os.path.basename(toks[0])
        args = toks[1:]
        argv = args
        if full_rest is not None and toks[0] in full_rest:
            argv = full_rest[full_rest.index(toks[0]) + 1:]
        if prog == "eval":
            classify_both(" ".join(args), found, depth + 1)
        elif prog.startswith("chief-ctl"):
            verb = next((a for a in args if not a.startswith("-")), "")
            if EXPANDS.search(verb):
                found.append(("unparsed", ""))
            elif verb in AUTH_VERBS:
                found.append(("proof", "chief-ctl " + verb, run_info("ctl", toks[0], full_rest)))
        elif prog == "chief-target.sh":
            verb = next((a for a in args if not a.startswith("-")), "")
            if EXPANDS.search(verb) or (verb in GATED_AFTER[prog] and any(EXPANDS.search(a) for a in argv)):
                found.append(("unparsed", ""))
            elif verb == "register":
                found.append(("proof", "chief-target.sh register", register_args(argv)))
            elif verb == "retire":
                found.append(("retire", "chief-target.sh retire", None))
            elif verb == "pass-on":
                found.append(("proof", "chief-target.sh pass-on", run_info("pass", toks[0], full_rest)))
        elif prog == "chief.sh":
            verb = next((a for a in args if a in ("new", "next", "wrap", "overflow")), "")
            first = next((a for a in args if not a.startswith("-")), "")
            if EXPANDS.search(first) or (not verb and any(DYNAMIC.search(a) for a in args)):
                found.append(("unparsed", ""))
            elif verb in ("new", "next"):
                info = run_info(verb, toks[0], full_rest)
                if verb == "new":
                    info.update(new_args(argv))
                found.append(("proof", "chief.sh " + verb, info))
        elif any(NAMES.search(t) for t in seg):
            named = next(i for i, t in enumerate(seg) if NAMES.search(t))
            words = [w for a in seg[named:] for w in (re.split(r"[{},]", a) if "{" in a else [a])]
            after = drop_redirections(seg[named + 1:])
            if (any(w in ("new", "next", "register", "retire", "pass-on") or w in AUTH_VERBS for w in words)
                    or (after and gated_canon(seg[named]) and BRACE_WORD.search(after[0]))):
                found.append(("unparsed", ""))


LIST_MARK = "\0"
FD_WORD = re.compile(r"^\{\w+(?:\[.*\])?\}$", re.S)


def list_word(t):
    return (t[:1] == "{" and t[-1:] == "}" and ("," in t or ".." in t) and not FD_WORD.match(t)
            and bool(t.strip("{},")))


def list_call(seg):
    at = next((i for i, t in enumerate(seg) if gated_canon(t)), len(seg))
    toks = strip_prefix(drop_redirections([LIST_MARK + t if i > at and list_word(t) else t for i, t in enumerate(seg)]))
    while toks and os.path.basename(toks[0]) in SHELLS | {"eval"}:
        toks = strip_prefix([t for t in toks[1:] if not t.startswith("-")])
    canon = gated_canon(toks[0]) if toks else None
    if not canon:
        return False
    for a in toks[1:]:
        if a.startswith(LIST_MARK):
            inner = a[2:-1]
            if EXPANDS.search(inner) or any(w in GATED_AFTER[canon] for w in inner.split(",")):
                return True
        elif not a.startswith("-"):
            return canon == "chief-target.sh" and a in GATED_AFTER[canon] and any(b.startswith(LIST_MARK) for b in toks)
    return False


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        h.update(fh.read())
    return h.hexdigest()


RO_UNWRAP = {"command", "nohup", "time"}
SED_SCRIPT = re.compile(r"(?:\d+|\$|/[^/\\]*/)?(?:,(?:\d+|\$|/[^/\\]*/))?!?p")
GIT_EXEC = ("--output", "--ext-diff", "--textconv")
FIND_FLAGS = frozenset(
    "-name -iname -path -ipath -wholename -iwholename -lname -ilname -regex -iregex -type -maxdepth -mindepth "
    "-print -print0 -newer -newermt -size -mtime -atime -ctime -mmin -amin -cmin -perm -user -group -empty "
    "-readable -writable -executable -not -and -or -a -o -prune -follow -xdev -mount -depth -true -false "
    "-links -inum -samefile -nouser -nogroup -L -H -P".split())


def spec(shorts, valued, longs):
    return (shorts, valued, frozenset(longs.split()))


GREP = spec("abcEFGHhIiLlnoPqRrsTUuvwxyz0123456789", "efmABCdD",
            "--ignore-case --no-ignore-case --invert-match --word-regexp --line-regexp --count --files-with-matches "
            "--files-without-match --max-count --only-matching --quiet --silent --no-messages --with-filename "
            "--no-filename --line-number --recursive --dereference-recursive --include --exclude --exclude-dir "
            "--regexp --file --extended-regexp --fixed-strings --basic-regexp --perl-regexp --after-context "
            "--before-context --context --text --color --colour --null --initial-tab --byte-offset --label "
            "--directories --devices --binary-files --group-separator --no-group-separator")
RO_SPECS = {
    "grep": GREP, "egrep": GREP, "fgrep": GREP,
    "rg": spec("iInlLvwxsSuUcoqFHhaNpP", "efgmtTABCMrjdE",
               "--ignore-case --smart-case --case-sensitive --line-number --no-line-number --with-filename "
               "--no-filename --files-with-matches --files-without-match --count --count-matches --fixed-strings "
               "--word-regexp --line-regexp --invert-match --only-matching --quiet --hidden --no-ignore --glob "
               "--iglob --type --type-not --max-count --regexp --context --after-context --before-context "
               "--max-depth --follow --heading --no-heading --column --json --files --type-list --no-messages "
               "--multiline --color --sort --sortr --null --text --unrestricted --max-filesize --replace "
               "--no-config --engine --trim --vimgrep --stats --colors --pretty"),
    "sort": spec("bdfghiMnrsuVzcCm", "ktS",
                 "--ignore-leading-blanks --dictionary-order --ignore-case --general-numeric-sort "
                 "--human-numeric-sort --ignore-nonprinting --month-sort --numeric-sort --reverse --version-sort "
                 "--stable --unique --zero-terminated --key --field-separator --buffer-size --check --merge "
                 "--parallel"),
    "head": spec("qvz0123456789", "nc", "--lines --bytes --quiet --silent --verbose --zero-terminated"),
    "tail": spec("qvz0123456789", "nc", "--lines --bytes --quiet --silent --verbose --zero-terminated"),
    "cat": spec("AbEnsTvet", "", "--show-all --number-nonblank --show-ends --number --squeeze-blank --show-tabs "
                                  "--show-nonprinting"),
    "wc": spec("lwcmL", "", "--lines --words --bytes --chars --max-line-length"),
    "ls": spec("aAlhdRtrSFp1isnLUcuXvgGoQbBkmxCfq", "",
               "--all --almost-all --human-readable --recursive --reverse --size --directory --inode --classify "
               "--color --numeric-uid-gid --dereference"),
    "jq": spec("rnceCMSsRajJ", "", "--raw-output --null-input --compact-output --exit-status --slurp --raw-input "
                                   "--sort-keys --color-output --monochrome-output --ascii-output --join-output "
                                   "--tab --indent --arg --argjson --args --jsonargs --raw-output0 --seq --stream"),
    "uniq": spec("cdDiuz", "fsw", "--count --repeated --ignore-case --unique --skip-fields --skip-chars "
                                  "--check-chars --zero-terminated"),
    "cut": spec("nsz", "bcdf", "--bytes --characters --delimiter --fields --complement --only-delimited "
                               "--output-delimiter --zero-terminated"),
    "tr": spec("cdst", "", "--complement --delete --squeeze-repeats --truncate-set1"),
    "nl": spec("", "bdfhilnpsvw", ""),
    "column": spec("tx", "sco", ""),
    "fold": spec("bs", "w", "--bytes --spaces --width"),
    "rev": spec("", "", ""),
}


def ro_word(prog):
    if "/" not in prog:
        return prog
    head, _, tail = prog.rpartition("/")
    return tail if head in ("/usr/bin", "/bin") else ""


def flags_ok(args, sp):
    shorts, valued, longs = sp
    for a in args:
        if a == "--":
            return True
        if a.startswith("--"):
            if a.split("=", 1)[0] not in longs:
                return False
        elif a.startswith("-") and len(a) > 1:
            for ch in a[1:]:
                if ch in valued:
                    break
                if ch not in shorts:
                    return False
    return True


def git_ok(args):
    i = 0
    while i < len(args) and args[i] in ("-C", "--no-pager"):
        i += 2 if args[i] == "-C" else 1
    if i >= len(args) or args[i] not in ("show", "log", "diff"):
        return False
    for a in args[i + 1:]:
        n = a.split("=", 1)[0]
        if a.startswith("--") and any(k.startswith(n) and len(n) > 2 or n.startswith(k) for k in GIT_EXEC):
            return False
    return True


def sed_ok(args):
    opts = [a for a in args if a.startswith("-")]
    rest = [a for a in args if not a.startswith("-")]
    return bool(opts and all(o in ("-n", "-E", "-r", "--quiet", "--silent", "--regexp-extended") for o in opts)
                and any(o in ("-n", "--quiet", "--silent") for o in opts)
                and rest and SED_SCRIPT.fullmatch(rest[0]))


def ro_ok(toks):
    toks = list(toks)
    while toks and toks[0] in RO_UNWRAP:
        toks.pop(0)
    if not toks:
        return False
    name, args = ro_word(toks[0]), toks[1:]
    if name == "find":
        return all(a in FIND_FLAGS or re.fullmatch(r"-[0-9]+[A-Za-z]?", a) or not a.startswith("-") for a in args)
    if name == "sed":
        return sed_ok(args)
    if name == "git":
        return git_ok(args)
    sp = RO_SPECS.get(name)
    return bool(sp) and flags_ok(args, sp) and not (name == "jq" and any("input_filename" in a for a in args))


def simple_shell(cmd):
    if re.search(r"[\\`]|\$\(|\$'|\$\"|<<|<\(|>\(", cmd):
        return False
    q, prev = None, " "
    for c in cmd:
        if q:
            if c == q:
                q = None
        elif c in "'\"":
            q = c
        elif c == "#" and prev in " \t\n;&|()":
            return False
        prev = c
    return q is None


ANCHORED_VAR = re.compile(r"\$(?:(HOME|PWD|TMPDIR|XDG_CONFIG_HOME|XDG_DATA_HOME|XDG_CACHE_HOME)|\{(HOME|PWD|TMPDIR|XDG_CONFIG_HOME|XDG_DATA_HOME|XDG_CACHE_HOME)\})/")


def unsafe_text(text):
    q, prev, skip = None, " ", 0
    for i, c in enumerate(text):
        if i < skip:
            prev = c
            continue
        if c == "$" and q != "'" and text[i + 1:i + 2] not in ("", " ", "\t", "\n", "'", '"', ";", "|", "&", ")"):
            m = ANCHORED_VAR.match(text, i)
            if not m or (m.group(1) or m.group(2)) == "IFS":
                return True
            skip = m.end()
        elif q == "'":
            if c == "'":
                q = None
        elif q == '"':
            if c == '"':
                q = None
        elif c in "'\"":
            q = c
        elif c in "{}":
            return True
        elif c in "*?[" and prev in " \t":
            return True
        elif c == ">" and not re.match(r">?\s*/dev/null\b|&[0-9-]", text[i + 1:]):
            return True
        prev = c
    return False


def top_pieces(cmd):
    pieces, start, q, i, n = [], 0, None, 0, len(cmd)
    while i < n:
        c = cmd[i]
        if q:
            if c == q:
                q = None
        elif c in "'\"":
            q = c
        elif c in "()":
            return None
        elif c in ";\n":
            pieces.append((cmd[start:i], ";"))
            start = i + 1
        elif c == "|":
            j = i + 1
            if j < n and cmd[j] in "|&":
                j += 1
            pieces.append((cmd[start:i], cmd[i:j]))
            start, i = j, j - 1
        elif c == "&" and (i == 0 or cmd[i - 1] not in "<>") and not (i + 1 < n and cmd[i + 1] == ">"):
            j = i + 2 if i + 1 < n and cmd[i + 1] == "&" else i + 1
            pieces.append((cmd[start:i], cmd[i:j]))
            start, i = j, j - 1
        i += 1
    pieces.append((cmd[start:], ""))
    return pieces


def strip_readonly(cmd, names=NAMES):
    if not simple_shell(cmd):
        return None
    pieces = top_pieces(cmd)
    if pieces is None:
        return None
    keep = []
    for text, _ in pieces:
        if not text.strip():
            continue
        try:
            toks = drop_redirections(shlex.split(text, posix=True))
        except ValueError:
            return None
        if unsafe_text(text) or not ro_ok(toks):
            return None
        keep.append((text, bool(names.search(text))))
    if not any(named for _, named in keep):
        return None
    return "\n".join(text for text, named in keep if not named)


def flag_values(argv, flags):
    seen = {f: [] for f in flags}
    bad = False
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in seen:
            if i + 1 >= len(argv):
                bad = True
            else:
                seen[a].append(argv[i + 1])
            i += 2
            continue
        if any(a.startswith(f + "=") for f in flags):
            bad = True
        i += 1
    return seen, bad


def register_args(argv):
    seen, bad = flag_values(argv, ("--mode", "--thread", "--nwo"))
    out = {"kind": "register", "bad": bad}
    for flag, key in (("--mode", "mode"), ("--thread", "thread"), ("--nwo", "nwo")):
        vals = seen[flag]
        if len(vals) > 1 or any(DYNAMIC.search(v) for v in vals):
            out["bad"] = True
        out[key] = vals[0] if len(vals) == 1 else ""
    return out


def run_info(kind, script, full_rest):
    return {"kind": kind, "bad": False, "script": script, "shell": full_rest is not None}


def new_args(argv):
    seen, bad = flag_values(argv, ("--project",))
    vals = seen["--project"]
    if len(vals) > 1 or any(DYNAMIC.search(v) or v.startswith("~") for v in vals):
        bad = True
    return {"bad": bad, "project": vals[0] if len(vals) == 1 else ""}


def repo_nwo(directory):
    if not isinstance(directory, str) or not directory or not os.path.isdir(directory):
        return ""
    try:
        out = subprocess.run(["git", "-C", directory, "remote", "get-url", "origin"], capture_output=True,
                             text=True, timeout=5).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ""
    m = re.search(r"[:/]([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+?)(?:\.git)?/?$", out)
    return (m.group(1) + "/" + m.group(2)).lower() if m else ""


def script_nwo(info, payload):
    word = info["script"]
    if not word or DYNAMIC.search(word) or word.startswith("~"):
        return ""
    cwd = payload.get("cwd") or os.getcwd()
    moved = payload.get("_cd")
    if "/" in word:
        if moved and not os.path.isabs(word):
            return ""
        path = os.path.join(cwd, word)
    else:
        path = os.path.join(cwd, word) if info["shell"] and not moved and os.path.isfile(os.path.join(cwd, word)) else ""
        if not path and not payload.get("_path_set"):
            dirs = os.environ.get("PATH", "").split(os.pathsep)
            if all(os.path.isabs(d) for d in dirs):
                path = shutil.which(word, path=os.pathsep.join(dirs)) or ""
        if not path:
            return ""
    d = os.path.dirname(os.path.realpath(path))
    while d and not os.path.isdir(d) and d != os.path.dirname(d):
        d = os.path.dirname(d)
    return repo_nwo(d)


def target_nwo(info, payload):
    if info["bad"] or payload.get("_inject"):
        return ""
    if info["kind"] == "register":
        return info["nwo"].lower()
    nwo = script_nwo(info, payload)
    project = info.get("project")
    if info["kind"] == "new" and project:
        if not os.path.isabs(project) and payload.get("_cd"):
            return ""
        if repo_nwo(os.path.join(payload.get("cwd") or os.getcwd(), project)) != nwo:
            return ""
    return nwo


def has_active_chief(entries, nwo):
    for e in entries:
        if e.get("state") == "retired":
            continue
        n = e.get("nwo")
        if not isinstance(n, str) or n.lower() == nwo:
            return True
    return False


def first_chief(extra, payload, entries, threads):
    if extra["kind"] not in ("register", "new"):
        return "this command is not a first-chief registration"
    if extra["bad"]:
        return "the command's arguments cannot be read unambiguously"
    cwd = payload.get("cwd") or os.getcwd()
    if payload.get("_cd"):
        return "the command changes directory, so the repo it runs in cannot be proven"
    if payload.get("_inject"):
        return "the command sets BASH_ENV, ENV or BASH_FUNC_, which can run code before the script is opened"
    if extra["kind"] == "register":
        if extra["mode"] != "t3":
            return "only --mode t3 may register itself"
        if not extra["thread"] or extra["thread"] not in threads:
            return "--thread is not this session's own T3 thread"
        nwo = extra["nwo"].lower()
        if nwo != repo_nwo(cwd):
            return "--nwo is not the repo the caller stands in"
    else:
        if not threads:
            return "this session has no T3 thread"
        base = extra["project"]
        if base and not os.path.isabs(base):
            base = os.path.join(cwd, base)
        nwo = repo_nwo(base or cwd)
        if nwo != script_nwo(extra, payload):
            return "chief.sh is not in the repo chief.sh new would act for"
    if not re.fullmatch(r"[a-z0-9._-]+/[a-z0-9._-]+", nwo):
        return "the repo's owner/name cannot be determined"
    if has_active_chief(entries, nwo):
        return nwo + " already has an active chief"
    return None


def proof(payload, cp_dir, info):
    if os.environ.get("CHIEF_CTL_ROLE_OK") == "1":
        return None
    missing = False
    try:
        with open(os.path.join(cp_dir, "chief-target.json")) as fh:
            doc = json.load(fh)
        chiefs = doc["chiefs"]
        if not isinstance(chiefs, dict):
            raise ValueError("chiefs")
    except FileNotFoundError:
        chiefs, missing = {}, True
    except (OSError, ValueError, KeyError, TypeError):
        return "chief-target.json is missing or unreadable, so no chief is registered"
    entries = [e for e in chiefs.values() if isinstance(e, dict)]
    handing = info["kind"] == "pass"
    if handing and payload.get("_source_set"):
        return "the command sets a variable that would choose T3's record or the list the script reads"
    first = info["kind"] in ("register", "new")
    if first and len(entries) != len(chiefs):
        info = dict(info, bad=True)
    if missing and not first:
        return "chief-target.json is missing or unreadable, so no chief is registered"
    tok = os.environ.get("HIMMEL_CP_TOKEN_FILE", "")
    reason = "no role token and no matching T3 thread"
    if tok and not handing:
        auth = os.path.realpath(os.path.join(cp_dir, "auth"))
        real = os.path.realpath(tok)
        if os.path.islink(tok) or not real.startswith(auth + os.sep) or not os.path.isfile(real):
            reason = "HIMMEL_CP_TOKEN_FILE is not a regular file under the cp auth dir"
        else:
            try:
                digest = sha256_file(real)
            except OSError:
                digest = ""
            for e in entries:
                if e.get("mode") == "native-waiter" and digest and e.get("token_sha256") == digest:
                    return None
            reason = "the role token does not match the current epoch of any registered native chief"
    sid = payload.get("session_id")
    if not isinstance(sid, str) or not sid:
        return reason + "; the hook input has no session_id"
    try:
        con = sqlite3.connect("file:" + t3_db() + "?mode=ro", uri=True, timeout=2.0)
        try:
            rows = con.execute(
                "SELECT t.thread_id FROM orchestration_v2_projection_provider_threads pth "
                "JOIN orchestration_v2_projection_threads t ON t.active_provider_thread_id = pth.provider_thread_id "
                "WHERE json_extract(pth.payload_json, '$.nativeThreadRef.nativeId') = ?", (sid,)).fetchall()
        finally:
            con.close()
    except sqlite3.Error:
        return reason + "; the T3 thread database is unreadable"
    threads = {r[0] for r in rows}
    target = target_nwo(info, payload)
    mine = [e for e in entries if e.get("primary") is True] if handing else entries
    for e in mine:
        n = e.get("nwo")
        if (target and e.get("mode") == "t3" and e.get("state") == "active" and e.get("threadId") in threads
                and isinstance(n, str) and n.lower() == target):
            return None
    why = first_chief(info, payload, entries, threads)
    if first and why is None:
        return None
    return (reason + "; this session is not the thread of a chief registered for the repo this command acts for"
            + ("; only the primary chief passes its registration on" if handing else "")
            + ("; " + why if first else ""))


THREAD_DOC = re.compile(r"(?<![A-Za-z0-9_-])thread-doc\.sh")
THREAD_DOC_WRITE = re.compile(r"\bset\b|[$`]")
THREAD_DOC_SET = re.compile(
    r"bash +(?:[A-Za-z0-9_./-]*/)?thread-doc\.sh +set +--thread +([A-Za-z0-9:_%-][A-Za-z0-9:._%-]{0,199}) +--doc +"
    r"(?:/[A-Za-z0-9_./:@%+=,-]*|'/[^'\\\n]*'|\"/[^\"$`\\\n]*\")")


def deny_thread_doc(msg):
    sys.stderr.write("guard-chief-ctl-role: DENIED - thread-doc.sh set: " + msg + "\n")
    sys.stderr.write("A T3 thread sets only its own record, as one plain command: "
                     "bash scripts/handover/chief-kit/thread-doc.sh set --thread <own thread id> --doc <absolute path>\n")
    sys.exit(2)


def t3_db():
    return os.environ.get("GUARD_CHIEF_CTL_T3_DB") or os.path.join(
        os.environ.get("T3CODE_HOME") or os.path.join(os.path.expanduser("~"), ".t3"), "userdata", "statev2.sqlite")


def check_thread_doc(cmd, plains, payload):
    if not any(THREAD_DOC.search(p) for p in plains) or strip_readonly(cmd, THREAD_DOC) is not None:
        return
    m = THREAD_DOC_SET.fullmatch(cmd.strip())
    if not m:
        if any(THREAD_DOC_WRITE.search(p) for p in plains):
            deny_thread_doc("the command is not in the one plain form, so its thread cannot be read")
        return
    if payload.get("agent_id") is not None:
        deny_thread_doc("a helper may not set the record of the thread it runs in")
    sid = payload.get("session_id")
    if not isinstance(sid, str) or not sid:
        deny_thread_doc("the hook input has no session_id")
    try:
        con = sqlite3.connect("file:" + t3_db() + "?mode=ro", uri=True, timeout=2.0)
        try:
            rows = con.execute(
                "SELECT p.thread_id, p.provider_thread_id = t.active_provider_thread_id AND t.archived_at IS NULL "
                "AND t.deleted_at IS NULL FROM orchestration_v2_projection_provider_threads p "
                "LEFT JOIN orchestration_v2_projection_threads t ON t.thread_id = p.thread_id "
                "WHERE json_extract(p.payload_json, '$.nativeThreadRef.nativeId') = ?", (sid,)).fetchall()
        finally:
            con.close()
    except sqlite3.Error:
        deny_thread_doc("the T3 thread database is unreadable")
    if len({r[0] for r in rows}) != 1 or not any(r[1] for r in rows):
        deny_thread_doc("this session does not belong to exactly one open T3 thread")
    if rows[0][0] != m.group(1):
        deny_thread_doc("--thread is not this session's own T3 thread")


def main():
    raw = sys.stdin.read()
    try:
        payload = json.loads(raw)
    except ValueError:
        deny("the hook input is not valid JSON, so the command cannot be inspected (fail closed)")
    if not isinstance(payload, dict):
        deny("the hook input is not an object (fail closed)")
    if payload.get("tool_name") not in (None, "Bash"):
        return
    ti = payload.get("tool_input")
    cmd = ti.get("command") if isinstance(ti, dict) else None
    if not isinstance(cmd, str):
        deny("the hook input has no command string (fail closed)")
    texts = (cmd, normalize(cmd))
    plains = [re.sub(r"['\"\\]", "", t) for t in texts]
    if any("--succeed-token-file" in p for p in plains):
        deny("--succeed-token-file is passed only by chief.sh itself, never typed in a command")
    if any(OVERRIDE.search(t) for t in texts + tuple(plains)):
        deny("a command may not set HIMMEL_CP_TOKEN_FILE or CHIEF_CTL_ROLE_OK; they come from the launching shell")
    check_thread_doc(cmd, plains, payload)
    payload["_inject"] = any(ENV_INJECT.search(p) for p in texts + tuple(plains))
    payload["_path_set"] = any(PATH_SET.search(p) for p in plains)
    payload["_source_set"] = any(SOURCE_SET.search(p) for p in texts + tuple(plains))
    rest = strip_readonly(cmd)
    if rest is not None:
        texts = (rest, normalize(rest))
        plains = [re.sub(r"['\"\\]", "", t) for t in texts]
    found = []
    unreadable = False
    for t in texts:
        try:
            classify(t, found)
        except ValueError:
            unreadable = True
    for t in texts:
        scan_quote_stripped(t, found)
    if any(list_call(item[2]) for item in found if item[0] == "seen"):
        found.append(("unparsed", ""))
    if unreadable and any(NAMES.search(p) for p in plains):
        deny("a segment naming chief-ctl, chief-target.sh or chief.sh cannot be parsed (fail closed)")
    if any(item[0] == "unparsed" for item in found):
        deny("a segment naming chief-ctl, chief-target.sh or chief.sh cannot be parsed (fail closed); type every word after the "
             "script's name out, for example: chief-target.sh pass-on --chief <id> --thread <threadId> --doc <path> --from <id>")
    for item in found:
        if item[0] == "retire" and os.environ.get("CHIEF_CTL_ROLE_OK") != "1":
            deny(item[1] + " is operator-only; run it from the station shell, not from a hooked session")
    cp_dir = os.environ.get("CP_STATE_DIR") or os.path.join(os.path.expanduser("~"), ".himmel", "state", "cp")
    payload["_cd"] = any(CD_WORD.search(p) or CMD_EXPAND.search(p) or (ENV_WORD.search(p) and ENV_CHDIR.search(p))
                         for p in plains)
    for item in found:
        if item[0] == "proof":
            why = proof(payload, cp_dir, item[2])
            if why:
                deny(item[1] + " needs the registered chief: " + why)


main()
PYEOF
fi

printf '%s' "$input" | python3 -I -c 'import sys; text, _ = open(sys.argv[1], encoding="utf-8").read().split("\nif false; then : <<\x27PYEOF\x27\n", 1)[1].split("\nPYEOF\n", 1); exec(text)' "${BASH_SOURCE[0]}"
rc=$?
[ "$rc" -eq 0 ] && exit 0
[ "$rc" -eq 2 ] && exit 2
echo "guard-chief-ctl-role: DENIED - the role check crashed (rc=$rc); fail closed" >&2
exit 2
