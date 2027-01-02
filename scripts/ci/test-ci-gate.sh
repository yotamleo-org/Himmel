#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CI_YML="${CI_YML:-$ROOT/.github/workflows/ci.yml}"
REQUIRED_FILE="${REQUIRED_CONTEXTS_FILE:-$ROOT/scripts/ci/fixtures/ci-go-gate-required-contexts.txt}"

python3 -I - "$CI_YML" "$REQUIRED_FILE" <<'PY'
import json, os, re, subprocess, sys
import yaml

ci_yml, required_file = sys.argv[1], sys.argv[2]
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
excluded = {"main-sweep-report", "ci-gate"} | covered_by_aggregator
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

workflows = os.path.dirname(ci_yml)
pr = read(os.environ.get("PR_YML") or os.path.join(workflows, "pr.yml")) or ""
tests = job_block(pr, "tests") or ""
script, problems = run_script(tests), []
if "queue-touched" not in re.split(r"[\[\], ]+", field(tests, "needs") or "") or field(tests, "if") != "${{ always() }}":
    problems.append("it must wait for queue-touched and run on every outcome")
if field(job_block(pr, "queue-touched") or "", "if") != "${{ github.event_name == 'merge_group' }}":
    problems.append("queue-touched must run for a merge queue, and only there")
green = {"PATH": os.environ["PATH"], "PICK": "success", "PART": "success", "PARTS": '["1/1"]', "GO": "skipped", "MODULES": "", "LINT": "skipped",
         "LINT_TOOLS": "", "ARCH": "skipped", "PACKAGE": "", "PROGRAM": "skipped", "DIGESTS": ""}
for event, want in (("merge_group", ("success",)), ("pull_request", ("success", "skipped"))):
    for result in ("success", "failure", "cancelled", "skipped"):
        rc = subprocess.run(["bash", "-eo", "pipefail", "-c", script or "exit 9"], env=dict(green, GITHUB_EVENT_NAME=event, QUEUE=result), capture_output=True).returncode
        if (rc == 0) != (result in want):
            problems.append("queue-touched=%s gives the wrong verdict for %s" % (result, event))
if problems:
    bad("C7 tests of pr.yml: " + "; ".join(problems))
else:
    ok("C7 tests of pr.yml counts the checks that only a merge queue adds")

# The required checks of main's ruleset. A merge queue waits for each, and one that never reports fails the merge.
ruleset = ["leak-classes", "secret-scan", "security-scan", "lint", "tests", "codeowner-review-gate", "lockfile-release-age"]
found = {c: [] for c in ruleset}
for f in sorted(os.listdir(workflows)):
    head, _, jobs = (read(os.path.join(workflows, f)) or "").partition("\njobs:\n")
    if not re.search(r"^  merge_group:", head, re.M):
        continue
    for j in re.findall(r"^  ([A-Za-z0-9_-]+):\s*(?:#.*)?$", jobs, re.M):
        name = field(job_block(jobs, j), "name") or j
        for c in ruleset:
            if name == c:
                found[c].append(f)
wrong = ["%s: %s" % (c, ", ".join(v) or "no workflow") for c, v in found.items() if len(v) != 1]
if wrong:
    bad("C8 a merge queue needs each required check from exactly one workflow: " + "; ".join(wrong))
else:
    ok("C8 each required check reports to a merge queue from exactly one workflow")

lint = job_block(pr, "lint") or ""
runs = {n: (re.search(r"^      - name: %s\n        if: (.*)$" % re.escape(n), lint, re.M) or [None, None])[1] for n in ("lints of the changed lines", "The title is one that main can take")}
if runs == {"lints of the changed lines": "${{ github.event_name != 'merge_group' }}", "The title is one that main can take": "${{ !cancelled() && github.event_name == 'pull_request' }}"}:
    ok("C9 a merge queue repeats neither the lints of a change's own lines nor the title")
else:
    bad("C9 the lint of pr.yml reads commit messages or a title in a merge queue: %r" % runs)

# A check that the queue leaves out needs its line and its reason on the page.
page = read(os.path.join(workflows, "../../docs/internals/ci-merge-flow.md")) or ""
table = page.partition("### Where each check runs in the queue\n")[2].partition("\n## ")[0]
lines = [l for l in table.splitlines() if l.startswith("| `")]
there = []
for f in sorted(os.listdir(workflows)):
    head, _, jobs = (read(os.path.join(workflows, f)) or "").partition("\njobs:\n")
    if re.search(r"^  (pull_request|pull_request_review|push):", head, re.M):
        there += ["`%s` %s" % (f, j) for j in re.findall(r"^  ([A-Za-z0-9_-]+):\s*(?:#.*)?$", jobs, re.M)]
named = []
for l in lines:
    first, where = [c.strip() for c in l.strip("|").split("|")][:2]
    f, _, jobs = first.partition(" ")
    named += ["%s %s" % (f, j) for j in jobs.split(", ")] if len(where) > 10 else []
if there and sorted(there) == sorted(named):
    ok("C10 the page says for each job of a pull request or of main where the queue runs it, or why not")
else:
    bad("C10 docs/internals/ci-merge-flow.md: not named %s; named but gone or twice %s" % (sorted(set(there) - set(named)), sorted(set(n for n in named if n not in there or named.count(n) > 1))))


def starts(docs, f, seen=()):
    on = docs[f].get(True, docs[f].get("on"))
    events = {on} if isinstance(on, str) else set(on or ())
    if "workflow_call" in events:
        events.remove("workflow_call")
        for g in docs:
            if g not in seen and any(j.get("uses") == "./.github/workflows/" + f for j in docs[g]["jobs"].values()):
                events |= starts(docs, g, seen + (f,))
    return events


def joined(expr):
    parts, depth = [""], 0
    for token in re.findall(r"'[^']*'|&&|\|\||.", re.sub(r"^\$\{\{|\}\}$", "", str(expr).strip()), re.S):
        depth += (token == "(") - (token == ")")
        if depth == 0 and token == "||":
            return []
        if depth == 0 and token == "&&":
            parts.append("")
        else:
            parts[-1] += token
    return [p.strip() for p in parts]


def never(texts):
    docs, dead = {f: yaml.safe_load(t) for f, t in texts.items()}, []
    for f in sorted(docs):
        events = starts(docs, f)
        for name, job in docs[f]["jobs"].items():
            for where in [job] + job.get("steps", []):
                for part in joined(where.get("if", "")):
                    m = re.fullmatch(r"github\.event_name == '(\w+)'", part)
                    if m and m.group(1) not in events:
                        dead.append("%s %s%s" % (f, name, "" if where is job else ": %s" % (where.get("id") or where.get("name") or where.get("run") or where.get("uses"))))
    return dead


texts = {f: read(os.path.join(workflows, f)) for f in os.listdir(workflows) if f.endswith((".yml", ".yaml"))}
texts["ci.yml"] = ci
dead = never(texts)
if dead:
    bad("C11 can never start, its event does not start the workflow: " + "; ".join(dead))
else:
    ok("C11 no job or step waits for an event that never starts its workflow")

planted = {"called.yml": "on: workflow_call\njobs:\n  a:\n    steps:\n      - {id: by-caller, if: github.event_name == 'push'}\n      - {id: by-nobody, if: github.event_name == 'schedule'}\n",
           "calls.yml": """on: {push: {}, workflow_dispatch: {}}
jobs:
  job-dead: {if: "github.event_name == 'merge_group'"}
  job-calls: {uses: ./.github/workflows/called.yml}
  steps:
    steps:
      - {id: dead, if: "${{ !cancelled() && github.event_name == 'pull_request' }}"}
      - {id: either, if: "github.event_name == 'pull_request' || always()"}
      - {id: inner-either, if: "always() && (github.event_name == 'pull_request' || failure())"}
      - {id: negated, if: "!(github.event_name == 'pull_request') && github.event_name != 'schedule'"}
      - {id: alive, if: "${{ github.event_name == 'push' && success() }}"}
"""}
found_dead = never(planted)
if found_dead == ["called.yml a: by-nobody", "calls.yml job-dead", "calls.yml steps: dead"]:
    ok("C11 control: a planted dead job and step are named, one with ||, a negated one and one whose event exists are not")
else:
    bad("C11 control: named %r" % found_dead)

sys.exit(1 if fails else 0)
PY
rc=$?
if [ "$rc" -ne 0 ]; then echo "test-ci-gate: FAILED" >&2; exit 1; fi
echo "test-ci-gate: all passed"
