#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+, python3 and shfmt for shell files.

set -uo pipefail
export LC_ALL=C

[ $# -gt 0 ] || { echo "usage: check-test-tmp-cleanup.sh <file.test.ts|test-*.sh>..." >&2; exit 2; }
have_shell=0
for f in "$@"; do
    case "$f" in *.test.ts) ;; *.sh) have_shell=1 ;; *) echo "check-test-tmp-cleanup: $f is not a .test.ts or .sh file, cannot evaluate" >&2; exit 2 ;; esac
    [ -f "$f" ] && [ -r "$f" ] || { echo "check-test-tmp-cleanup: cannot read $f, cannot evaluate" >&2; exit 2; }
done

shell_rc=0
if [ "$have_shell" = 1 ]; then
    python3 -I - "$@" <<'PY'
import json
import os
import re
import subprocess
import sys

def calls(node, root=""):
    if isinstance(node, list):
        for item in node:
            yield from calls(item)
    elif isinstance(node, dict):
        if node.get("Type") == "CallExpr":
            yield node, root
        for key, child in node.items():
            if key == "Value" and "Name" in node and isinstance(child, dict):
                parts = child.get("Parts", [])
                if len(parts) == 1 and parts[0]["Type"] == "DblQuoted":
                    parts = parts[0].get("Parts", [])
                if len(parts) == 1 and parts[0]["Type"] == "CmdSubst":
                    stmts = parts[0].get("Stmts", [])
                    if len(stmts) == 1:
                        yield from calls(stmts[0].get("Cmd"), node["Name"]["Value"])
                        yield from calls(stmts[0].get("Redirs"))
                        continue
            yield from calls(child)

def unwrap(args):
    while args and args[0] in ("command", "env", "builtin"):
        wrapper = args.pop(0)
        if wrapper == "env":
            while args and (args[0].startswith("-") or "=" in args[0]):
                flag = args.pop(0)
                if args and (flag in ("--unset", "--chdir") or re.fullmatch(r"-[i0v]*[uC]", flag)):
                    args.pop(0)
        else:
            while args and args[0] in ("-p", "--"):
                args.pop(0)
    return args

def commands(source):
    tree = json.loads(subprocess.check_output(["shfmt", "-ln", "bash", "--to-json"], input=source))
    for call, root in calls(tree):
        raw = [source[w["Pos"]["Offset"]:w["End"]["Offset"]].decode() for w in call.get("Args", [])]
        words = unwrap([w[1:-1] if w.startswith(("'", '"')) and w.endswith(w[0]) else w for w in raw])
        if words:
            yield words, raw[-len(words):], root, call["Pos"]

def removals(action, double):
    if double:
        action = re.sub(r'\\(["\\])', r'\1', action)
    for words, raw, _, _ in commands(action.encode()):
        if words[0] != "rm":
            continue
        recursive = False
        for word, token in zip(words[1:], raw[1:]):
            recursive |= word == "--recursive" or bool(re.fullmatch(r"-[fRr]*[rR][fRr]*", word))
            delayed = double and word.startswith("\\$")
            if not recursive or (token.startswith("'") and (not double or delayed)):
                continue
            if delayed:
                word = word[1:]
            yield word, double and not delayed

def check(path):
    with open(path, "rb") as stream:
        source = stream.read()
    roots = []
    action = ""
    for words, raw, root, pos in commands(source):
        cmd, *args = words
        if os.path.basename(cmd) == "mktemp" and any(w == "--directory" or re.fullmatch(r"-[A-Za-z]*d[A-Za-z]*", w) for w in args):
            roots.append((root, pos))
        if cmd != "trap" or not args or re.fullmatch(r"-[pPl]+", args[0]):
            continue
        if args[0] == "--":
            args.pop(0)
        if not args:
            continue
        reset = len(args) == 1 or args[0].isdigit()
        if not {"EXIT", "exit", "0"}.intersection(args if reset else args[1:]):
            continue
        action = "" if reset else args[0]
        double = raw[-len(args)].startswith('"')
        registered = pos["Offset"]
    removed = dict(removals(action, double)) if action and roots else {}
    failed = False
    for root, pos in roots:
        names = ("$" + root, "${" + root + "}")
        if not root or not any(name in removed and (not removed[name] or registered > pos["Offset"]) for name in names):
            print(f"{path}:{pos['Line']}: temp dir with no cleanup: {root or 'unassigned'}")
            failed = True
    return failed

failed = False
for path in sys.argv[1:]:
    if path.endswith(".sh"):
        try:
            failed |= check(path)
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            print(f"{path}: cannot evaluate: {error}", file=sys.stderr)
            sys.exit(2)
sys.exit(int(failed))
PY
    shell_rc=$?
    [ "$shell_rc" -le 1 ] || exit 2
fi

awk '
    function regex_end(s, start,   i, c, in_class) {
        for (i = start + 1; i <= length(s); i++) {
            c = substr(s, i, 1)
            if (c == "\\") i++
            else if (c == "[") in_class = 1
            else if (c == "]") in_class = 0
            else if (c == "/" && !in_class) return i
        }
        return start
    }
    function source_line(s,   out, i, c, pair, end) {
        out = prefix
        prefix = ""
        for (i = 1; i <= length(s); i++) {
            c = substr(s, i, 1)
            pair = substr(s, i, 2)
            if (block) {
                if (pair == "*/") { block = 0; i++ }
            } else if (quote != "") {
                if (c == "\\") i++
                else if (c == quote) quote = ""
            } else if (c == "\140" || c == "\047" || c == "\"") {
                quote = c
                if (c == "\140") out = out c
            } else if (pair == "//") break
            else if (pair == "/*") { block = 1; out = out " "; i++ }
            else if (c == "/" && out ~ /(^|[({[,:;=!?&|>]|(^|[^[:alnum:]_$])return)[[:space:]]*$/ && (end = regex_end(s, i)) > i) {
                i = end
                out = out " "
            } else out = out c
        }
        if (quote == "\140") { prefix = out; return "" }
        quote = ""
        return out
    }
    function finish(   i, clean, g) {
        for (i = 1; i <= n; i++) {
            clean = !shared[i] && index(body, "rmSync(" var[i] ",")
            for (g = scope[i]; g && !clean; g = outer[g]) clean = index(teardown[g], "rmSync(" var[i] ",")
            if (var[i] == "" || !clean) {
                printf "%s:%d: temp dir with no cleanup: %s\n", file, line[i], text[i]; bad = 1
            }
        }
    }
    FILENAME ~ /[.]sh$/ { next }
    FNR == 1 {
        finish(); file = FILENAME; n = 0
        body = pending = prev = prefix = quote = ""; setup = closing = depth = eachCall = block = 0
        group = ++serial; for (key in parent) delete parent[key]
        for (key in table) delete table[key]
    }
    {
        code = source_line($0)
        if (code ~ /^[[:space:]]*$/) next
        gsub(/describe([.](skip|only))+[.]each/, "describe.each", code)
        if (code ~ /describe[.]each</) {
            gsub(/=>/, "=", code)
            while (gsub(/<[^<>]*>/, "", code)) {}
        }
        gsub(/describe[.]each\140/, "describe", code)
        gsub(/\140/, "", code)
        gsub(/(^|[;{}[:space:]])(const|let|var)[[:space:]]+/, ";", code)
        gsub(/[[:space:]]/, "", code)
        rest = code
        while (match(rest, /(describe([.](skip|only|each))*|beforeEach|afterEach)?\(|\)/)) {
            t = substr(rest, RSTART, RLENGTH); rest = substr(rest, RSTART + RLENGTH)
            if (t == ")") {
                if (depth in table) { eachCall = 1; delete table[depth] }
                if (depth in parent) { group = parent[depth]; delete parent[depth] }
                depth--
            } else {
                depth++
                if (t ~ /[.]each\($/) table[depth] = 1
                else if (eachCall || t ~ /^describe/) { parent[depth] = group; outer[++serial] = group; group = serial }
                eachCall = 0
                if (t == "beforeEach(") { setup = depth; source = group }
                if (t == "afterEach(") { closing = depth; target = group }
            }
        }
        if (closing) teardown[target] = teardown[target] code
        body = body code
        if (code ~ /mkdtempSync\(/) { pending = prev code; start = FNR }
        else if (pending != "") pending = pending code
        if (pending ~ /mkdtempSync\(join\(tmpdir\(\)/) {
            n++; line[n] = start; text[n] = pending; var[n] = ""; shared[n] = setup; scope[n] = setup ? source : group
            if (match(pending, /[A-Za-z_][A-Za-z0-9_]*=mkdtempSync\(/)) {
                v = substr(pending, RSTART, RLENGTH); sub(/=.*/, "", v); var[n] = v
            }
            pending = ""
        } else if (pending ~ /mkdtempSync\([^;]*;/) pending = ""
        prev = code ~ /=$/ ? code : ""
        if (depth < setup) setup = 0
        if (depth < closing) closing = 0
    }
    END { finish(); exit bad }
' "$@"
rc=$?
[ "$rc" -le 1 ] || { echo "check-test-tmp-cleanup: awk failed, cannot evaluate" >&2; exit 2; }
[ "$rc" -eq 0 ] || exit "$rc"
exit "$shell_rc"
