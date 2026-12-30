#!/usr/bin/env bash
# evidence: The review-panel stamp's loose-setting rule lets the fallback through only when it is exactly the default word off (run with https://www.python.org/).
# verify: fix
# mutate: scripts/eval/review-panel/score.py::k == "HIMMEL_API_FALLBACK" and os.environ[k]
# not-shown: A whole stamp of a real sweep and the recorded manifest; the suite shows them (https://github.com/).
set -uo pipefail

setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }
out="$(python3 -I - scripts/eval/review-panel/score.py <<'PY'
import ast, os, sys

tree = ast.parse(open(sys.argv[1], encoding="utf-8").read())
ns = {"os": os, "re": __import__("re")}
want = ("UNRECORDABLE_SETTING", "RECORDED_OVERRIDES", "RUN_SH_OWNED")
for node in tree.body:
    if isinstance(node, ast.Assign) and any(getattr(t, "id", "") in want for t in node.targets):
        exec(compile(ast.Module([node], []), "score", "exec"), ns)
stamp = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "stamp")
loose = next(n for n in ast.walk(stamp)
             if isinstance(n, ast.Assign) and getattr(n.targets[0], "id", "") == "loose")
code = compile(ast.Module([loose], []), "score", "exec")
for value in ("off", "on", "0", "false", "OFF", " "):
    os.environ.clear()
    os.environ["HIMMEL_API_FALLBACK"] = value
    exec(code, ns)
    print("refused" if ns["loose"] else "accepted", repr(value))
PY
)" || setup_error "the rule could not be read"
echo "$out"
want="$(printf "accepted 'off'\nrefused 'on'\nrefused '0'\nrefused 'false'\nrefused 'OFF'\nrefused ' '")"
if [ "$out" = "$want" ]; then
    echo "EVIDENCE-CLAIM holds"
else
    echo "EVIDENCE-CLAIM fails: the rule does not accept exactly off"
    exit 1
fi
