#!/usr/bin/env bash
# scripts/ci/test-ci-push-concurrency.sh -- regression suite for the top-level
# `concurrency:` block of .github/workflows/ci.yml.
#
# Three run classes get DISJOINT groups: a newer push to a PR cancels that
# PR's superseded run (one group per PR number, so two PRs never touch each
# other); the first attempts of the push runs on main share one group, so one
# runs and the newest merge waits; every cron / dispatch run and every re-run
# keeps a unique per-run group. Only a PR run is cancelled in progress.
# Pure text assertions over
# the workflow file (trailing YAML comments stripped, so a comment cannot satisfy
# a policy check); the group expression is then EVALUATED for sample events to
# prove the disjointness, and where PyYAML is importable the parsed values are
# asserted too. No network.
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
  *"github.event_name == 'pull_request' && format('pr-{0}', github.event.pull_request.number)"*)
    ok "pull_request runs are grouped per PR number" ;;
  *) bad "pull_request runs are not grouped per PR number; group='$group'" ;;
esac
case "$group" in
  *"github.event_name == 'push' && github.run_attempt == 1 && 'main-push'"*) ok "first attempts of push runs share one group" ;;
  *) bad "push runs are not grouped as main-push; group='$group'" ;;
esac
case "$group" in
  *"|| github.run_id"*) ok "other runs fall back to a unique group (run_id)" ;;
  *) bad "other runs do not get a unique group; group='$group'" ;;
esac
if [ "$cancel" = "\${{ github.event_name == 'pull_request' }}" ]; then
  ok "cancel-in-progress is scoped to pull_request only (sweeps are never cancelled)"
else
  bad "cancel-in-progress is not scoped to pull_request only; got '$cancel'"
fi

push_trigger="$(awk '/^on:/ {f=1; next} f && /^[^ #]/ {f=0} f' "$CI_YML" | awk '$0 == "  push:" {f=1; next} f && /^  [^ #]/ {f=0} f' | grep -v '^[[:space:]]*#')"
if [ "$push_trigger" = "    branches: [main]" ]; then
  ok "ci.yml runs on a push to main only"
else
  bad "ci.yml push: trigger is not limited to branches: [main]; got '$push_trigger'"
fi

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

def ctx(event, run_id, ref="refs/heads/x", pr=None, attempt=1):
    return {"github": NS(event_name=event, run_id=run_id, ref=ref, run_attempt=attempt,
                         event=NS(action="synchronize", label=NS(name=""), pull_request=NS(number=pr)))}

group, cancel, bun = sys.argv[1], sys.argv[2], sys.argv[3]
runs = {
    "pr5-a":    ctx("pull_request", 1001, ref="refs/pull/5/merge", pr=5),
    "pr5-b":    ctx("pull_request", 1002, ref="refs/pull/5/merge", pr=5),
    "pr6":      ctx("pull_request", 1003, ref="refs/pull/6/merge", pr=6),
    "main-a":   ctx("schedule", 1004, ref="refs/heads/main"),
    "main-b":   ctx("schedule", 1005, ref="refs/heads/main"),
    "nightly":  ctx("schedule", 5, ref="refs/heads/main"),
    "dispatch": ctx("workflow_dispatch", 1006, ref="refs/heads/main"),
    "dispatch-b": ctx("workflow_dispatch", 1009, ref="refs/heads/main"),
    "push-a":   ctx("push", 1007, ref="refs/heads/main"),
    "push-b":   ctx("push", 1008, ref="refs/heads/main"),
    "rerun":    ctx("push", 1007, ref="refs/heads/main", attempt=2),
    "sweep-re": ctx("schedule", 1004, ref="refs/heads/main", attempt=2),
}
try:
    g = {k: evaluate(group, c) for k, c in runs.items()}
    c = {k: evaluate(cancel, x) for k, x in runs.items()}
    b = {k: re.sub(r"\$\{\{.*?\}\}", lambda m: evaluate(m.group(0), x), bun) for k, x in runs.items()}
except Exception as e:  # a group that does not evaluate cannot be disjoint
    print(f"FAIL - group/cancel expression does not evaluate: {e!r}")
    sys.exit(1)

errs = []
if b["pr5-a"] != b["pr5-b"] or b["pr5-a"] == b["pr6"]:
    errs.append("bun-suites: the runs of one PR do not have one group of their own")
others = ("push-a", "push-b", "main-a", "main-b", "nightly", "dispatch", "dispatch-b")
if len({b[k] for k in others}) != len(others):
    errs.append("bun-suites: two runs that are no PR share a group, so a waiting job gets cancelled")
if g["pr5-a"] != g["pr5-b"]: errs.append("two runs of one PR do not share a group")
if g["pr5-a"] == g["pr6"]: errs.append("two PRs share a group")
if g["main-a"] == g["main-b"]: errs.append("two main cron runs share a group (one would queue behind the other)")
if len({g["nightly"], g["dispatch"], g["pr5-a"], g["pr6"], g["main-a"], g["main-b"]}) != 6:
    errs.append("a cron / dispatch group collides with another class")
if g["push-a"] != g["push-b"]: errs.append("two push runs on main do not share a group")
if len({g[k] for k in ("push-a", "rerun", "pr5-a", "pr6", "main-a", "main-b", "nightly", "dispatch")}) != 8:
    errs.append("the push group or a re-run collides with another class")
for k in ("push-a", "push-b", "rerun"):
    if c[k] != "False": errs.append(f"{k} cancels in progress (got {c[k]})")
for k in ("pr5-a", "pr6"):
    if c[k] != "True": errs.append(f"{k} does not cancel in progress (got {c[k]})")
for k in ("main-a", "main-b", "nightly", "dispatch"):
    if c[k] != "False": errs.append(f"{k} cancels in progress (got {c[k]})")
if errs:
    print("FAIL - " + "; ".join(errs) + f"; groups={g}")
    sys.exit(1)
print(f"ok - PR / push / main-cron / nightly+dispatch groups are disjoint; only PRs cancel in progress; groups={g}")
PY
then :; else bad "resolved-group disjointness check failed (see output above)"; fi

if python3 -c 'import yaml' >/dev/null 2>&1; then
  parsed="$(python3 - "$CI_YML" <<'PY'
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
c = d.get("concurrency") or {}
on = d.get("on", d.get(True)) or {}
print(c.get("group"))
print(c.get("cancel-in-progress"))
print("push" in on)
PY
)"
  want="ci-\${{ github.event_name == 'pull_request' && format('pr-{0}', github.event.pull_request.number) || github.event_name == 'push' && github.run_attempt == 1 && 'main-push' || github.run_id }}
\${{ github.event_name == 'pull_request' }}
True"
  if [ "$parsed" = "$want" ]; then ok "parsed YAML: group, cancel-in-progress match and there is a push trigger"
  else bad "parsed YAML mismatch; got: $parsed"; fi
else
  echo "skip - PyYAML not importable; parsed-YAML assertion not run"
fi

plan_job="$(awk '/^  plan:/ {f=1; print; next} f && /^  [a-z0-9-]+:/ {f=0} f' "$CI_YML" | sed 's/[[:space:]][[:space:]]*#.*$//')"
first_step="$(awk '/^    steps:/ {f=1; next} f && /^      - / {n++} f && n==1 {print} f && n==2 {exit}' <<< "$plan_job")"
if grep -qE 'run:[[:space:]]*sleep([[:space:]]|$)' <<< "$plan_job"; then
  bad "plan job still carries a debounce sleep step"
elif grep -q 'actions/checkout@' <<< "$first_step"; then
  ok "plan's first step is actions/checkout with zero debounce sleep"
else
  bad "plan's first step is not actions/checkout; first step: $(tr '\n' ' ' <<< "$first_step")"
fi
case "$plan_job" in
  *$'\n    if:'*) bad "plan job is conditional again, so cron and dispatch runs get no shard plan" ;;
  *) ok "plan job runs on every event, so cron and dispatch runs get the shard plan" ;;
esac

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed" >&2
exit 1
