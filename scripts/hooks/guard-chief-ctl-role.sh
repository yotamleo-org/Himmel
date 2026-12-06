#!/usr/bin/env bash
# guard-chief-ctl-role.sh - PreToolUse hook (matcher "Bash"): authority verbs and chief registration run
# only from the chief registered in chief-target.json, and fail CLOSED when that cannot be proven.
#
# Gated command shapes (any segment of the command, behind env/exec/command/nohup/time/sudo, bash/sh -c):
#   chief-ctl[.sh] ship|rule|priority|halt|answer   proof required
#   chief-target.sh register                        proof required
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
#                 provider-thread row whose thread is the threadId of an active mode=t3 entry. provider_session_id
#                 is never consulted.
# A missing or unreadable chief-target.json, an unreadable T3 database or an empty session_id means no proof.
#
# Bypass (operator, set in the LAUNCHING shell; a per-call prefix does not reach the hook):
#   CHIEF_CTL_ROLE_OK=1 claude        proves the role; it never allows `retire` text overrides or the
#                                     --succeed-token-file argument.
# Env seams: CP_STATE_DIR (default ~/.himmel/state/cp), GUARD_CHIEF_CTL_T3_DB (default
#   ${T3CODE_HOME:-~/.t3}/userdata/statev2.sqlite).
# Exit 0 allow; 2 deny. Platform: bash 3.2-safe; python3 (sqlite3 module).
set -uo pipefail

input=""
IFS= read -r -d '' input 2>/dev/null  # swallow-ok: read -d '' returns 1 at end of input
if [ -z "$input" ]; then
    echo "guard-chief-ctl-role: DENIED - the hook input is empty, so the command cannot be inspected (fail closed)" >&2
    exit 2
fi
if ! plain=$(LC_ALL=C tr -d "'\"\\\\" <<< "$input"); then
    echo "guard-chief-ctl-role: DENIED - tr failed, so the command text cannot be normalised (fail closed)" >&2
    exit 2
fi
case "$plain" in
    *chief-ctl*|*chief-target*|*chief.sh*|*HIMMEL_CP_TOKEN_FILE*|*CHIEF_CTL_ROLE_OK*|*succeed-token-file*) ;;
    *) case "$input" in *'\u'*|*"\$'"*|*'$\"'*|*'\\\n'*) ;; *) exit 0 ;; esac ;;
esac

if ! command -v python3 >/dev/null 2>&1; then
    echo "guard-chief-ctl-role: DENIED - python3 is missing, so the caller's role cannot be proven (fail closed)" >&2
    exit 2
fi

read -r -d '' PY <<'PYEOF' || true  # swallow-ok: read -d '' returns 1 at the heredoc end
import hashlib, json, os, re, shlex, sqlite3, sys

AUTH_VERBS = {"ship", "rule", "priority", "halt", "answer"}
WRAPPERS = {"env", "exec", "command", "nohup", "time", "sudo", "builtin"}
SHELLS = {"bash", "sh", "zsh", "dash", "ksh"}
NAMES = re.compile(r"chief-ctl|chief-target|chief\.sh")
OVERRIDE = re.compile(r"(^|[\s;&|(`'\"{])(HIMMEL_CP_TOKEN_FILE|CHIEF_CTL_ROLE_OK)\+?=")
DYNAMIC = re.compile(r"[$`]")
ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*\+?=")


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
    "chief-target.sh": {"register", "retire"},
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
    classified = {what for _, what in found}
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
        bare = drop_redirections(seg)
        for payload in env_split_payloads(bare):
            classify_both("env " + payload, found, depth + 1)
        toks = strip_prefix(bare)
        if not toks:
            continue
        prog = os.path.basename(toks[0])
        if prog in SHELLS:
            rest = toks[1:]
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
        if prog == "eval":
            classify_both(" ".join(args), found, depth + 1)
        elif prog.startswith("chief-ctl"):
            verb = next((a for a in args if not a.startswith("-")), "")
            if DYNAMIC.search(verb):
                found.append(("unparsed", ""))
            elif verb in AUTH_VERBS:
                found.append(("proof", "chief-ctl " + verb))
        elif prog == "chief-target.sh":
            verb = next((a for a in args if not a.startswith("-")), "")
            if DYNAMIC.search(verb):
                found.append(("unparsed", ""))
            elif verb == "register":
                found.append(("proof", "chief-target.sh register"))
            elif verb == "retire":
                found.append(("retire", "chief-target.sh retire"))
        elif prog == "chief.sh":
            verb = next((a for a in args if a in ("new", "next", "wrap", "overflow")), "")
            first = next((a for a in args if not a.startswith("-")), "")
            if DYNAMIC.search(first) or (not verb and any(DYNAMIC.search(a) for a in args)):
                found.append(("unparsed", ""))
            elif verb in ("new", "next"):
                found.append(("proof", "chief.sh " + verb))
        elif any(NAMES.search(t) for t in seg):
            named = next(i for i, t in enumerate(seg) if NAMES.search(t))
            if any(a in ("new", "next", "register", "retire") or a in AUTH_VERBS for a in seg[named + 1:]):
                found.append(("unparsed", ""))


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        h.update(fh.read())
    return h.hexdigest()


def proof(payload, cp_dir):
    if os.environ.get("CHIEF_CTL_ROLE_OK") == "1":
        return None
    try:
        with open(os.path.join(cp_dir, "chief-target.json")) as fh:
            doc = json.load(fh)
        chiefs = doc["chiefs"]
        if not isinstance(chiefs, dict):
            raise ValueError("chiefs")
    except (OSError, ValueError, KeyError, TypeError):
        return "chief-target.json is missing or unreadable, so no chief is registered"
    entries = [e for e in chiefs.values() if isinstance(e, dict)]
    tok = os.environ.get("HIMMEL_CP_TOKEN_FILE", "")
    reason = "no role token and no matching T3 thread"
    if tok:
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
    db = os.environ.get("GUARD_CHIEF_CTL_T3_DB") or os.path.join(
        os.environ.get("T3CODE_HOME") or os.path.join(os.path.expanduser("~"), ".t3"), "userdata", "statev2.sqlite")
    try:
        con = sqlite3.connect("file:" + db + "?mode=ro", uri=True, timeout=2.0)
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
    for e in entries:
        if e.get("mode") == "t3" and e.get("state") == "active" and e.get("threadId") in threads:
            return None
    return reason + "; this session is not the registered chief's thread"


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
    found = []
    unreadable = False
    for t in texts:
        try:
            classify(t, found)
        except ValueError:
            unreadable = True
    for t in texts:
        scan_quote_stripped(t, found)
    if unreadable and any(NAMES.search(p) for p in plains):
        deny("a segment naming chief-ctl, chief-target.sh or chief.sh cannot be parsed (fail closed)")
    if any(k == "unparsed" for k, _ in found):
        deny("a segment naming chief-ctl, chief-target.sh or chief.sh cannot be parsed (fail closed)")
    for kind, what in found:
        if kind == "retire" and os.environ.get("CHIEF_CTL_ROLE_OK") != "1":
            deny(what + " is operator-only; run it from the station shell, not from a hooked session")
    cp_dir = os.environ.get("CP_STATE_DIR") or os.path.join(os.path.expanduser("~"), ".himmel", "state", "cp")
    for kind, what in found:
        if kind == "proof":
            why = proof(payload, cp_dir)
            if why:
                deny(what + " needs the registered chief: " + why)


main()
PYEOF

printf '%s' "$input" | python3 -I -c "$PY"
rc=$?
[ "$rc" -eq 0 ] && exit 0
[ "$rc" -eq 2 ] && exit 2
echo "guard-chief-ctl-role: DENIED - the role check crashed (rc=$rc); fail closed" >&2
exit 2
