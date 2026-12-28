#!/usr/bin/env bash
# evidence: suite-coverage.sh says the four extended suites run in PR CI and the daily-tier suites do not, every tracked JS/TS test file has a CI runner, and the other-js-suites job runs the files its new runner_for arms name and blocks ci-gate.
# verify: fix
# mutate: scripts/handover/suite-coverage.sh::tier_rows+="$path"
# not-shown: the other-js-suites job green on a real pull request, which only GitHub's own run shows (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

broken() { echo "driver setup or selector failure: $1 (no claim)"; exit 2; }

src="$(cd "${EVIDENCE_REPO:-.}" && pwd -P)" || broken "EVIDENCE_REPO unreadable"
cd "$src" || broken "cd"
w="$(mktemp -d "${TMPDIR:?}/ev-14112.XXXXXX")" || broken "mktemp" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""

extended="scripts/test-check-ci.sh scripts/handover/test-arm-resume-1879.sh scripts/handover/test-arm-resume-1879-b.sh scripts/handover/test-arm-resume-identity.sh"
daily="$(awk -F '\t' '!/^#/ && $2 == "daily" {print $1}' scripts/ci/suite-tiers.tsv)"
[ -n "$daily" ] || broken "no daily row in suite-tiers.tsv"
for s in $extended; do
    line="$(bash scripts/handover/suite-coverage.sh "$s")" || broken "suite-coverage.sh $s"
    echo "[$line]"
    case "$line" in "$s: runs in PR CI"*) ;; *) bad="$bad coverage:$s" ;; esac
done
while IFS= read -r s; do
    line="$(bash scripts/handover/suite-coverage.sh "$s")" || broken "suite-coverage.sh $s"
    echo "[$line]"
    case "$line" in "$s: not in PR CI (tier daily"*) ;; *) bad="$bad coverage:$s" ;; esac
done <<< "$daily"

eval "$(sed -n '/^runner_for() {$/,/^}$/p' scripts/cr/impacted-suites.sh)"
declare -F runner_for >/dev/null || broken "runner_for not found"
find . -name node_modules -prune -o -type f -print | sed 's|^\./||' | grep -E '\.(test|spec)\.[cm]?[jt]sx?$' | sort > "$w/tests" || broken "listing the test files"
[ -s "$w/tests" ] || broken "no test files listed"
n=0
while IFS= read -r f; do
    case "$f" in scripts/telemetry/tests/*/*) ;; scripts/telemetry/tests/*.test.mjs) continue ;; esac
    runner_for "$f" >/dev/null 2>&1 || n=$((n + 1))
done < "$w/tests"
echo "JS/TS test files without a CI runner (scripts/telemetry/tests is read from the job below): $n"
[ "$n" -eq 0 ] || bad="$bad unrun:$n"

apart="$(python3 -I - "$src" <<'PY'
import pathlib, re, shlex, sys
root = pathlib.Path(sys.argv[1])
ci = (root / ".github/workflows/ci.yml").read_text()
if "\n  other-js-suites:\n" not in ci:
    print("ci.yml has no other-js-suites job")
    sys.exit(0)
job = ci[ci.index("\n  other-js-suites:\n"):ci.index("\n  guardrail-matrices:\n")]
gate = ci[ci.index("\n  ci-gate:\n"):]
if not re.search(r"needs: \[[^]]*\bother-js-suites\b", gate) or not re.search(r"REQUIRED: .*\bother-js-suites\b", gate):
    print("ci-gate does not require other-js-suites")
ran = set()
for step in re.split(r"\n      - ", job):
    run = re.search(r"run: .*live-witness\.sh\" run --label \S+ -- (.*)", step)
    if not run:
        continue
    cwd = re.search(r"working-directory: (\S+)", step)
    base = root / cwd.group(1) if cwd else root
    for glob in [a for a in shlex.split(run.group(1)) if not a.startswith("-") and re.search(r"\.test\.[cm]?[jt]s$", a)]:
        ran.update(p.relative_to(root).as_posix() for p in base.glob(glob.removeprefix("./")) if not p.name.startswith("."))
body = (root / "scripts/cr/impacted-suites.sh").read_text()
body = body[body.index("runner_for() {"):body.index("runner_known_markers() {")]
arms = body[body.index("        scripts/api-lane/*.test.mjs"):body.rindex("        *)\n")]
mapped = set()
for line in arms.split("\n"):
    if re.match(r"^        \S+\)$", line):
        for pat in line.strip()[:-1].split("|"):
            mapped.update(p.relative_to(root).as_posix() for p in root.glob(pat))
apart = {p.relative_to(root).as_posix() for p in root.glob("scripts/telemetry/tests/*.test.mjs")}
if not apart or not apart <= ran:
    print("the job leaves out: %s" % sorted(apart - ran))
ran -= apart
if not ran or ran != mapped:
    print("job only: %s; runner_for only: %s" % (sorted(ran - mapped), sorted(mapped - ran)))
PY
)" || broken "comparing the job with runner_for"
if [ -n "$apart" ]; then echo "$apart"; bad="$bad job"; else echo "the job and its runner_for arms name the same files"; fi

if [ -z "$bad" ]; then echo 'EVIDENCE-CLAIM holds'; exit 0; fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
