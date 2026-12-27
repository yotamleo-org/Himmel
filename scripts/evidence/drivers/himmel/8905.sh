#!/usr/bin/env bash
# verify: fix
# mutate: scripts/ci/version-writers-step.sh::npm test -- src/release/version-writes.test.ts
# tools: bun
# evidence: a pull request that adds a file under scripts/ which writes the Fix Version field and is not listed is stopped by a step of the ci-quick job, while a plain new file passes it
# not-shown: a live Actions run (https://docs.github.com/actions), npm ci and vitest (a stand-in npm runs the one test with bun), and the other tests of that file
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
command -v bun >/dev/null 2>&1 || fail "no bun"
. "$src/scripts/lib/prim.sh" || fail "no shared lib"
w="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/repo/.github/workflows" "$w/bin"
cp -a "$src/scripts" "$w/repo/" || fail "fixture copy"
cp "$src/.github/workflows/ci.yml" "$w/repo/.github/workflows/" || fail "fixture copy"
g() { git -C "$w/repo" -c user.name=ev -c user.email=ev -c commit.gpgsign=false -c core.hooksPath=/dev/null -c gc.auto=0 -c maintenance.auto=false "$@"; }
{ g init -q && g add -A && g commit -qm base; } || fail "base commit"
base="$(g rev-parse HEAD)"

cat >"$w/bin/npm" <<'NPM'
#!/usr/bin/env bash
case "$*" in
    "ci --ignore-scripts") exit 0 ;;
    "test -- src/release/version-writes.test.ts") exec bun test ./src/release/version-writes.test.ts --timeout 120000 -t "every file with a Fix Version" ;;
    *) echo "stand-in npm: unknown call"; exit 2 ;;
esac
NPM
chmod +x "$w/bin/npm"

awk '
    /^  ci-quick:$/ { on = 1; next }
    on && /^  [^ #]/ { on = 0 }
    on && /^      - / { id = $3 }
    on && /^        run: .*(version-writers-step\.sh|version-writes\.test\.ts)/ { sub(/^        run: /, ""); print id "\t" $0 }
' "$w/repo/.github/workflows/ci.yml" >"$w/steps"

pull_request() {
    g reset -q --hard "$base" || fail "fixture reset"
    mkdir -p "$w/repo/${1%/*}"
    printf '%s\n' "$2" >>"$w/repo/$1"
    { g add -A && g commit -qm change; } || fail "fixture commit"
}
job() {
    local id cmd rc=0
    : >"$w/out"
    while IFS=$'\t' read -r id cmd; do
        (cd "$w/repo" && PATH="$w/bin:$PATH" BASE_SHA="$base" bash -e -c "$cmd") >>"$w/out" 2>&1 || rc=1
    done <"$w/steps"
    return "$rc"
}

n="$(grep -c . "$w/steps")"
field="fix""Versions"
echo "1. a pull request adds an unlisted writer: zz-writer.sh"
pull_request scripts/tools/zz-writer.sh "jira edit ABC-1 --set $field=v1"
echo "   steps of ci-quick that run the writer test: $n"
[ "$n" -gt 0 ] || fail "the unlisted writer passes: no step of the always-run job runs the writer test"
while IFS=$'\t' read -r id _; do
    grep -qF "steps.$id.outcome" "$w/repo/.github/workflows/ci.yml" || fail "the job does not report the step's outcome"
done <"$w/steps"
job && fail "the unlisted writer passes the step"
grep -q 'zz-writer\.sh' "$w/out" || fail "the step failed without naming the writer"
echo "   the step stops it and names zz-writer.sh"

echo "2. a pull request adds a plain file under scripts/"
pull_request scripts/tools/zz-plain.sh "echo hello"
job || fail "a plain new file is stopped"
grep -qE '(^| )1 pass' "$w/out" || fail "the writer test did not run"
echo "   the writer test runs and passes"

echo "3. a pull request changes a note outside scripts/"
pull_request docs/zz-note.md "a note"
job || fail "a change outside scripts/ is stopped"
grep -q 'no change under scripts/' "$w/out" || fail "the step did not skip"
echo "   the step installs and runs nothing"
echo "EVIDENCE-CLAIM holds"
