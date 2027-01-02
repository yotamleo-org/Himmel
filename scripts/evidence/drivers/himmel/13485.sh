#!/usr/bin/env bash
# evidence: a plugin's number can be raised by changing its own manifest alone: with every plugin raised, the generated tooling catalog stays current and the domain-modeling, pstack and higgsfield-prompting plugin tests stay green.
# verify: feature
# mutate: scripts/docs/gen-tooling-catalog.sh::return f"in this repo: {code(rel + '/')}"
# not-shown: the other second places (the higgsfield model check, the luna-mcp package files and the mutate lines of two older drivers), which the suites on GitHub cover (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout."
. ./scripts/lib/prim.sh || fail "no temp folder helper."
w=$(tmpdir) || fail "no scratch folder."
trap 'rm -rf "$w"' EXIT
mkdir "$w/tree" || fail "no scratch tree."
tar cf - --exclude=./.git --exclude=node_modules . | tar xf - -C "$w/tree" || fail "the tree could not be copied."

python3 -I - "$w/tree" <<'PY' || fail "the numbers could not be raised."
import glob, os, re, sys

found = glob.glob(os.path.join(sys.argv[1], "marketplace/plugins/*/.claude-plugin/plugin.json"))
for path in found:
    text = open(path, encoding="utf-8").read()
    text, n = re.subn(r'("version":\s*"\d+\.\d+\.)(\d+)', lambda m: m.group(1) + str(int(m.group(2)) + 1), text, count=1)
    if n != 1:
        sys.exit(f"no plain number in {path}")
    open(path, "w", encoding="utf-8").write(text)
print(f"1. raised the number of {len(found)} plugins in a copy of the tree")
sys.exit(0 if found else 1)
PY

cd "$w/tree" || fail "no scratch tree."
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
{ git init -q . && git add -A; } >/dev/null 2>&1 || fail "the copy could not be made a git repository."
bad=""
if bash scripts/docs/gen-tooling-catalog.sh --check >/dev/null 2>&1; then
    echo "2. tooling catalog: current"
else
    echo "2. tooling catalog: stale"
    bad="catalog"
fi
for name in domain-modeling pstack higgsfield-prompting; do
    if node --test "scripts/lanes/tests/$name-plugin.test.mjs" >/dev/null 2>&1; then
        echo "3. $name plugin test: green"
    else
        echo "3. $name plugin test: red"
        bad="$bad $name"
    fi
done

[ -z "$bad" ] || fail "raised numbers turn these red: $bad"
echo "EVIDENCE-CLAIM holds"
