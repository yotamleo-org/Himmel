#!/usr/bin/env bash
# evidence: the commit check accepts the three root rule files as they are, refuses a hand edit to one copy of the shared rules and refuses a GEMINI.md that no longer sends the reader to AGENTS.md.
# mutate: scripts/hooks/check-agents-md-fresh.sh::GEMINI.md must send the reader
# not-shown: the size limits of the check, and whether an agent follows the rules (https://github.com/yotamleo-org/Himmel)
# verify: fix
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-rule-files.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

git init -q "$w/repo" || fail "no scratch repository"
cp "$src/AGENTS.md" "$src/CLAUDE.md" "$src/GEMINI.md" "$w/repo/" || fail "a root rule file is missing"
cd "$w/repo" || fail "no scratch folder"
touch .himmel-dev
git add AGENTS.md CLAUDE.md GEMINI.md || fail "the rule files were not staged"

gate() {
    bash "$src/scripts/hooks/check-agents-md-fresh.sh" > "$w/out" 2>&1
    rc=$?
    sed 's/^/   /' "$w/out"
}

echo "1. the three files as they are"
gate
[ "$rc" -eq 0 ] || fail "the files of this version are refused"

echo "2. one copy of the shared rules edited by hand"
awk '{ print } $0 == "<!-- shared-rules:start -->" { print "An extra rule in one copy only." }' CLAUDE.md > "$w/edited" || fail "no edit"
cp "$w/edited" CLAUDE.md || fail "the edit was not written"
git add CLAUDE.md || fail "the edit was not staged"
gate
[ "$rc" -eq 1 ] || fail "two different copies of the shared rules are not refused"
cp "$src/CLAUDE.md" CLAUDE.md || fail "CLAUDE.md was not restored"
git add CLAUDE.md || fail "CLAUDE.md was not restaged"

echo "3. GEMINI.md without the pointer"
echo '# Gemini rules' > GEMINI.md
git add GEMINI.md || fail "GEMINI.md was not staged"
gate
[ "$rc" -eq 1 ] || fail "a GEMINI.md that does not name AGENTS.md is not refused"

echo "EVIDENCE-CLAIM holds"
