#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CI_YML="${CI_YML:-$ROOT/.github/workflows/ci.yml}"
POLICY_YML="${POLICY_YML:-$ROOT/.github/workflows/pr-policy.yml}"
REQUIRED_FILE="${REQUIRED_CONTEXTS_FILE:-$ROOT/scripts/ci/fixtures/ci-go-gate-required-contexts.txt}"

python3 -I - "$CI_YML" "$POLICY_YML" "$REQUIRED_FILE" <<'PY'
import json, os, re, subprocess, sys

ci_yml, policy_yml, required_file = sys.argv[1], sys.argv[2], sys.argv[3]
fails = 0


def ok(m):
    print("ok - " + m)


def bad(m):
    global fails
    fails += 1
    print("FAIL - " + m, file=sys.stderr)


def read(path):
    try:
        return open(path).read()
    except OSError:
        return None


def job_block(text, job):
    m = re.search(r"^  %s:\s*\n(.*?)(?=^  [A-Za-z0-9_-]+:\s*(?:#.*)?$|\Z)" % re.escape(job), text, re.M | re.S)
    return m.group(1) if m else None


def field(block, key):
    m = re.search(r"^    %s:\s*(.*)$" % re.escape(key), block, re.M)
    return m.group(1).strip() if m else None


def env_value(block, key):
    m = re.search(r"^          %s:\s*(.*)$" % re.escape(key), block, re.M)
    return m.group(1).strip() if m else None


def run_script(block):
    m = re.search(r"^        run: \|\n((?:          .*\n|\n)+)", block, re.M)
    if not m:
        return None
    return "\n".join(l[10:] for l in m.group(1).split("\n"))


ci = read(ci_yml) or ""
required_contexts = [l.strip() for l in open(required_file) if l.strip()]
gate = job_block(ci, "ci-gate")

if gate is None:
    bad("C1 ci.yml has no ci-gate job")
    print("test-ci-gate: FAILED", file=sys.stderr)
    sys.exit(1)

if field(gate, "name") is None and (field(gate, "if") or "").replace(" ", "") == "${{always()}}":
    ok("C1 ci-gate keeps its literal job id as the context and runs on every outcome")
else:
    bad("C1 ci-gate must have no name expression and `if: ${{ always() }}` (name=%r if=%r)" % (field(gate, "name"), field(gate, "if")))

if "actions/checkout" not in gate and re.search(r"^    permissions:\s*\{\}\s*$", gate, re.M):
    ok("C2 ci-gate checks out nothing and holds no token permission")
else:
    bad("C2 ci-gate must not check out code and must declare `permissions: {}`")

needs = field(gate, "needs") or ""
needs_list = [n.strip() for n in needs.strip("[] ").split(",") if n.strip()]
required_jobs = (env_value(gate, "REQUIRED") or "").split()
optional_jobs = (env_value(gate, "OPTIONAL") or "").split()

if sorted(needs_list) == sorted(required_jobs + optional_jobs) and len(set(needs_list)) == len(needs_list) and needs_list:
    ok("C3 needs is exactly the REQUIRED and OPTIONAL lists")
else:
    bad("C3 needs %r differs from REQUIRED+OPTIONAL %r" % (sorted(needs_list), sorted(required_jobs + optional_jobs)))

all_jobs = re.findall(r"^  ([A-Za-z0-9_-]+):\s*(?:#.*)?$", ci.split("\njobs:\n", 1)[1], re.M)
covered_by_aggregator = {"shell-unit-shard", "bun-suites"}
excluded = {"guard-corpus-full", "ci-gate"} | covered_by_aggregator
unlisted = sorted(j for j in all_jobs if not j.startswith("fail-fast-") and j not in excluded and j not in needs_list)
if unlisted:
    bad("C4 jobs neither gated by ci-gate nor excluded: " + " ".join(unlisted))
else:
    ok("C4 every non-twin job is gated by ci-gate or covered through its aggregator")
stale = sorted(j for j in needs_list if j not in all_jobs)
if stale:
    bad("C4 ci-gate needs jobs that do not exist: " + " ".join(stale))

alias = {"bun-suites": "bun-suites-result"}
standalone = ("codeowner-review-gate", "pr-title-lint", "pr-policy-gate", "ci-gate")
uncovered = []
for ctx in required_contexts:
    if ctx in standalone:
        continue
    job = alias.get(ctx.split(" (")[0], ctx.split(" (")[0])
    if job not in required_jobs:
        uncovered.append(ctx)
if uncovered:
    bad("C5 legacy required contexts not in ci-gate REQUIRED: " + "; ".join(uncovered))
else:
    ok("C5 every legacy required ci.yml context is a REQUIRED job of ci-gate")

script = run_script(gate)
if not script:
    bad("C6 ci-gate has no run script")
else:
    def verdict(results):
        needs_json = json.dumps({j: {"result": r, "outputs": {}} for j, r in results.items()})
        env = {"PATH": os.environ.get("PATH", ""), "NEEDS_JSON": needs_json,
               "REQUIRED": " ".join(required_jobs), "OPTIONAL": " ".join(optional_jobs)}
        return subprocess.run(["bash", "-c", script], env=env, capture_output=True, text=True).returncode

    base = {j: "success" for j in required_jobs + optional_jobs}
    problems = []
    if verdict(base) != 0:
        problems.append("all success is red")
    skipped_opt = dict(base, **{j: "skipped" for j in optional_jobs})
    if verdict(skipped_opt) != 0:
        problems.append("skipped optional jobs are red")
    for j in required_jobs:
        for r in ("failure", "cancelled", "skipped"):
            if verdict(dict(base, **{j: r})) == 0:
                problems.append("required %s=%s is green" % (j, r))
        missing = dict(base)
        del missing[j]
        if verdict(missing) == 0:
            problems.append("required %s missing is green" % j)
    for j in optional_jobs:
        for r in ("failure", "cancelled"):
            if verdict(dict(base, **{j: r})) == 0:
                problems.append("optional %s=%s is green" % (j, r))
        missing = dict(base)
        del missing[j]
        if verdict(missing) == 0:
            problems.append("optional %s missing is green" % j)
    if problems:
        bad("C6 " + "; ".join(problems[:8]) + ("; %d more" % (len(problems) - 8) if len(problems) > 8 else ""))
    else:
        ok("C6 ci-gate is green only when every required job succeeded and no optional job failed, was cancelled or went missing")

def summary_step_if_ok(text):
    blocks = re.split(r"(?m)^(?=      - )", text)
    hit = [b for b in blocks if "pr_user_summary.py" in b]
    if not hit:
        return False
    ifs = re.findall(r"(?m)^        if:.*$", hit[0])
    return len(ifs) == 1 and ifs[0].strip() == "if: github.event.pull_request.user.login != 'dependabot[bot]'"

pol = read(policy_yml)
if pol is None:
    bad("P1 pr-policy.yml does not exist")
else:
    on_block = pol.split("\njobs:\n", 1)[0]
    types_pr = re.search(r"^  pull_request:\s*\n    types:\s*\[(.*?)\]", on_block, re.M | re.S)
    types_rv = re.search(r"^  pull_request_review:\s*\n    types:\s*\[(.*?)\]", on_block, re.M | re.S)
    want_pr = ["edited", "opened", "ready_for_review", "reopened", "synchronize"]
    got_pr = sorted(t.strip() for t in types_pr.group(1).split(",")) if types_pr else []
    if got_pr == want_pr and types_rv and "pull_request_target" not in pol and "workflow_run" not in pol:
        ok("P1 pr-policy.yml runs on every pull_request type and on review events, never on a privileged trigger")
    else:
        bad("P1 triggers wrong (pull_request types %r, review %r)" % (got_pr, bool(types_rv)))

    jobs_part = pol.split("\njobs:\n", 1)[1] if "\njobs:\n" in pol else ""
    job_ids = re.findall(r"^  ([A-Za-z0-9_-]+):\s*$", jobs_part, re.M)
    blk = job_block(pol, "pr-policy-gate") or ""
    if job_ids == ["pr-policy-gate"] and field(blk, "name") == "pr-policy-gate" and field(blk, "if") is None:
        ok("P2 one job pr-policy-gate with a literal name and no job-level skip")
    else:
        bad("P2 jobs %r name=%r if=%r" % (job_ids, field(blk, "name"), field(blk, "if")))

    step_ifs = re.findall(r"^        if:\s*(.*)$", blk, re.M)
    if all("event_name" not in s and "action" not in s for s in step_ifs):
        ok("P3 no step is gated on the event, so a review-event run cannot report green past a red pull_request run")
    else:
        bad("P3 a step is gated on the event: %r" % step_ifs)

    uses = re.findall(r"uses:\s*(\S+)", pol)
    if uses and all(re.search(r"@[0-9a-f]{40}$", u) for u in uses):
        ok("P4 every action is pinned to a full commit sha")
    else:
        bad("P4 unpinned action in %r" % uses)

    run_bodies = re.findall(r"run: \|\n((?:          .*\n)+)", blk)
    leaks = [b for b in run_bodies if "${{" in b]
    if not leaks:
        ok("P5 no event-derived value is interpolated into a run script")
    else:
        bad("P5 ${{ }} inside a run script")

    wants = {
        "title lint": "scripts/lib/check-pr-title.sh",
        "code-owner review": "scripts/ci/codeowner-review-gate.mjs",
        "plugin version bump": "check-plugin-drift.sh",
        "user summary": "scripts/lib/pr_user_summary.py",
    }
    missing = [k for k, v in wants.items() if v not in pol]
    if missing:
        bad("P6 pr-policy-gate lacks: " + ", ".join(missing))
    else:
        ok("P6 pr-policy-gate runs title lint, code-owner review and the live-base plugin version bump")

    workspace_code = re.findall(r"(?:bash|node|sh|python3)\s+(?:-\S+\s+)*(?:\./)?scripts/\S+", pol)
    if workspace_code:
        bad("P8 a step runs code from the PR workspace: " + "; ".join(workspace_code))
    else:
        ok("P8 every checker runs from the base tip, never from the PR checkout")

    if "base.sha" in pol or "BASE_SHA" in pol:
        bad("P10 a checker is bound to the event-time base sha while the checkers come from the live base tip")
    else:
        ok("P10 every checker and the ref it reads share the live base tip")

    if "event.pull_request.title" in pol:
        bad("P9 the title comes from the event payload; read the live title so a late run never reports a stale one")
    else:
        ok("P9 the PR title is read live at run time")

    if summary_step_if_ok(pol):
        ok("P11 the user-summary step skips only dependabot[bot]")
    else:
        bad("P11 the user-summary step's if: is not the dependabot-only skip")

    mutated = pol.replace("!= 'dependabot[bot]'", "!= 'yotamleo'")
    if mutated != pol and not summary_step_if_ok(mutated):
        ok("P11m the if: check rejects a step that skips another author")
    else:
        bad("P11m the if: check accepts a mutated author skip")

    if re.search(r"^permissions:\n  contents: read\n  pull-requests: read\n", pol, re.M):
        ok("P7 token permissions are read-only")
    else:
        bad("P7 permissions block is not read-only contents and pull-requests")

sys.exit(1 if fails else 0)
PY
rc=$?
if [ "$rc" -ne 0 ]; then echo "test-ci-gate: FAILED" >&2; exit 1; fi
echo "test-ci-gate: all passed"
