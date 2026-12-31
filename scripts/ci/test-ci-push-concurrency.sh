#!/usr/bin/env bash
# scripts/ci/test-ci-push-concurrency.sh -- regression suite for the top-level
# `concurrency:` block of .github/workflows/ci.yml.
#
# The first attempts of the runs on main share one group, so one runs and the
# newest waits; a run on another ref and every re-run keeps a unique per-run
# group. None of them is cancelled in progress.
# Pure text assertions over
# the workflow file (trailing YAML comments stripped, so a comment cannot satisfy
# a policy check); the group expression is then EVALUATED for sample events to
# prove the disjointness. No network.
#
# Usage: bash scripts/ci/test-ci-push-concurrency.sh
# Exit codes: 0 -- all cases passed; 1 -- at least one failed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CI_YML="${CI_YML:-$ROOT/.github/workflows/ci.yml}"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

block="$(awk '/^concurrency:/ {f=1; print; next} f && /^[^ #]/ {f=0} f' "$CI_YML" | sed 's/[[:space:]][[:space:]]*#.*$//')"

if [ -n "$block" ]; then ok "ci.yml has a workflow-level concurrency: block"
else bad "ci.yml has no workflow-level concurrency: block"; fi

group="$(sed -n 's/^  group:[[:space:]]*//p' <<< "$block")"
cancel="$(sed -n 's/^  cancel-in-progress:[[:space:]]*//p' <<< "$block")"

case "$group" in
  *"github.ref == 'refs/heads/main' && github.run_attempt == 1 && 'main'"*) ok "first attempts of the runs on main share one group" ;;
  *) bad "runs on main are not grouped as main; group='$group'" ;;
esac
case "$group" in
  *"|| github.run_id"*) ok "other runs fall back to a unique group (run_id)" ;;
  *) bad "other runs do not get a unique group; group='$group'" ;;
esac
bun_group="$(sed -n 's/^      group:[[:space:]]*\(bun-suites-.*\)$/\1/p' "$CI_YML")"
bun_suffix="${bun_group##*'matrix.os }}-'}"

if python3 - "$group" "$cancel" "$bun_suffix" <<'PY'
import re, sys
from types import SimpleNamespace as NS

def evaluate(expr, ctx):
    m = re.fullmatch(r"(.*?)\$\{\{\s*(.*?)\s*\}\}", expr.strip())
    prefix, inner = (m.group(1), m.group(2)) if m else ("", expr)
    inner = re.sub(r"format\('([^']*)\{0\}',\s*([^)]*)\)", r"('\1' + str(\2))", inner)
    inner = inner.replace("&&", " and ").replace("||", " or ")
    env = {"__builtins__": {}, "str": str, "vars": NS(CI_GO_LABEL="", CI_GO_GATE="")}
    return prefix + str(eval(inner, env, ctx)) if m else str(eval(inner, env, ctx))

def ctx(event, run_id, ref="refs/heads/x", attempt=1):
    return {"github": NS(event_name=event, run_id=run_id, ref=ref, run_attempt=attempt,
                         event=NS(action="synchronize", label=NS(name=""), pull_request=NS(number=None)))}

group, cancel, bun = sys.argv[1], sys.argv[2], sys.argv[3]
runs = {
    "main-a":   ctx("workflow_dispatch", 1006, ref="refs/heads/main"),
    "main-b":   ctx("workflow_dispatch", 1009, ref="refs/heads/main"),
    "rerun":    ctx("workflow_dispatch", 1006, ref="refs/heads/main", attempt=2),
    "ref-a":    ctx("workflow_dispatch", 1010, ref="refs/heads/release/x"),
    "ref-b":    ctx("workflow_dispatch", 1011, ref="refs/heads/release/x"),
}
try:
    g = {k: evaluate(group, c) for k, c in runs.items()}
    c = {k: evaluate(cancel, x) for k, x in runs.items()}
    b = {k: re.sub(r"\$\{\{.*?\}\}", lambda m: evaluate(m.group(0), x), bun) for k, x in runs.items()}
except Exception as e:  # a group that does not evaluate cannot be disjoint
    print(f"FAIL - group/cancel expression does not evaluate: {e!r}")
    sys.exit(1)

errs = []
others = ("main-a", "main-b", "ref-a", "ref-b")
if len({b[k] for k in others}) != len(others):
    errs.append("bun-suites: two runs share a group, so a waiting job gets cancelled")
if g["main-a"] != g["main-b"]: errs.append("two runs on main do not share a group")
if len({g[k] for k in ("main-a", "rerun", "ref-a", "ref-b")}) != 4:
    errs.append("the group of main, a re-run or another ref collides with another class")
for k in ("main-a", "main-b", "rerun", "ref-a", "ref-b"):
    if c[k] != "False": errs.append(f"{k} cancels in progress (got {c[k]})")
if errs:
    print("FAIL - " + "; ".join(errs) + f"; groups={g}")
    sys.exit(1)
print(f"ok - the groups of main, another ref and a re-run are disjoint; none cancels in progress; groups={g}")
PY
then :; else bad "resolved-group disjointness check failed (see output above)"; fi

plan_job="$(awk '/^  plan:/ {f=1; print; next} f && /^  [a-z0-9-]+:/ {f=0} f' "$CI_YML" | sed 's/[[:space:]][[:space:]]*#.*$//')"
case "$plan_job" in
  *$'\n    if:'*) bad "plan job is conditional again, so a dispatched run gets no shard plan" ;;
  *) ok "plan job runs on every event, so a dispatched run gets the shard plan" ;;
esac

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed" >&2
exit 1
