#!/usr/bin/env bash
# Smoke test for scripts/sessions-reindex.sh.
# Usage: bash scripts/test-sessions-reindex.sh
# shellcheck disable=SC2015  # `cond && pass || fail` is the intended idiom here; pass never fails
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/sessions-reindex.sh"
[ -r "$SCRIPT" ] || { echo "FAIL: script not found at $SCRIPT"; exit 1; }

FAILED=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; FAILED=1; }

VAULT="$(mktemp -d)"
trap 'rm -rf "$VAULT"' EXIT
mkdir -p "$VAULT/sessions/2026/05" "$VAULT/sessions/2026/06"

note() {
    cat > "$VAULT/sessions/$1" <<EOF
---
date: $4
type: $2
repo: $3
---
body
EOF
}
note "2026/05/2026-05-10-1200-himmel-main.md" session himmel 2026-05-10T12:00:00Z # leak-allow: hostname smoke-test fixture note for this project's own private repo
note "2026/06/2026-06-02-0900-himmel-main.md" session himmel 2026-06-02T09:00:00Z # leak-allow: hostname second fixture note reusing the same private repo name
note "2026/06/2026-06-03-1000-salus-master.md"   session salus     2026-06-03T10:00:00Z
note "2026/06/some-concept.md" note himmel 2026-06-04T10:00:00Z # leak-allow: hostname fixture asserting a non-session note is skipped
printf -- '---\ntype: backfill-index\n---\n' > "$VAULT/sessions/_backfill-old.md"
printf -- '---\ntype: repo-hub\n---\n\n# himmel\n\nCURATED PROSE KEEP ME\n' > "$VAULT/sessions/himmel.md" # leak-allow: hostname pre-existing hub fixture keyed on this project's private repo
mkdir -p "$VAULT/30-Resources"
printf -- '---\ntype: note\n---\n# ext-repo\n' > "$VAULT/30-Resources/ext-repo.md"
note "2026/06/2026-06-05-1100-ext-repo-main.md" session ext-repo 2026-06-05T11:00:00Z
DECOY_REPO_FIXTURE="himmel"  # leak-allow: hostname expanded below so the heredoc body's source text carries no literal repo name
cat > "$VAULT/sessions/2026/06/2026-06-06-1200-himmel-main.md" <<NOTE # leak-allow: hostname heredoc target filename for this fixture note
---
date: 2026-06-06T12:00:00Z
type: session
repo: $DECOY_REPO_FIXTURE
---
Quoted transcript discussing frontmatter:
repo: evil
type: decoy
NOTE

bash "$SCRIPT" --vault "$VAULT" >/dev/null 2>&1

IDX="$VAULT/sessions/_index.md"
[ -f "$IDX" ] && pass "_index.md created" || fail "_index.md not created"

for b in 2026-05-10-1200-himmel-main 2026-06-02-0900-himmel-main 2026-06-03-1000-salus-master; do # leak-allow: hostname loop over the fixture basenames defined above
    grep -q "\[\[$b\]\]" "$IDX" && pass "indexed $b" || fail "missing $b in index"
done
grep -q '\[\[some-concept\]\]' "$IDX" && fail "non-session note wrongly indexed" || pass "non-session note skipped"
grep -q '\[\[_backfill-old\]\]' "$IDX" && fail "index-note wrongly indexed" || pass "index note skipped"

grep -q '^count: 5' "$IDX" && pass "count is 5" || fail "count wrong ($(grep '^count:' "$IDX"))" # leak-allow: hostname assertion on the generated index count, no hostname text here

if [ "$(grep -n '^## 2026-06' "$IDX" | cut -d: -f1)" -lt "$(grep -n '^## 2026-05' "$IDX" | cut -d: -f1)" ]; then
    pass "months sorted newest-first"
else
    fail "months not newest-first"
fi
if [ "$(grep -n '\[\[2026-06-06-1200-himmel-main\]\]' "$IDX" | cut -d: -f1)" -lt "$(grep -n '\[\[2026-06-02-0900-himmel-main\]\]' "$IDX" | cut -d: -f1)" ]; then # leak-allow: hostname ordering check on the same fixture note names
    pass "within-month newest-first"
else
    fail "within-month not newest-first"
fi
grep -q 'Repo hubs:.*\[\[himmel\]\]' "$IDX" && pass "index links repo hubs" || fail "index missing repo-hub links" # leak-allow: hostname assertion the index links this fixture's repo hub
grep -q '\[\[2026-06-05-1100-ext-repo-main\]\]' "$IDX" && pass "ext-repo note indexed despite no hub" || fail "ext-repo note dropped"

[ -f "$VAULT/sessions/salus.md" ] && pass "salus hub created" || fail "salus hub missing"
grep -q 'CURATED PROSE KEEP ME' "$VAULT/sessions/himmel.md" && pass "existing hub not clobbered" || fail "existing hub was clobbered" # leak-allow: hostname assertion the pre-existing hub fixture survives
[ -f "$VAULT/sessions/ext-repo.md" ] && fail "duplicate hub created despite vault-wide ext-repo.md" || pass "no dup hub when <repo>.md exists elsewhere"
[ -f "$VAULT/sessions/evil.md" ] && fail "body repo: line leaked into parsing (evil hub created)" || pass "body repo:/type: lines ignored (frontmatter-scoped)"

bash "$SCRIPT" --vault "$VAULT" >/dev/null 2>&1
grep -q 'CURATED PROSE KEEP ME' "$VAULT/sessions/himmel.md" && pass "idempotent: hub still intact" || fail "second run clobbered hub" # leak-allow: hostname idempotency assertion on the same fixture hub file
grep -q '^count: 5' "$IDX" && pass "idempotent: count stable" || fail "second run changed count"

real_mktemp="$(command -v mktemp)"
mkdir "$VAULT/bin" "$VAULT/tmp"
cat > "$VAULT/bin/mktemp" <<EOF
#!/usr/bin/env bash
echo >> "$VAULT/bin/calls"
[ "\$(wc -l < "$VAULT/bin/calls")" -ne "\$FAIL_AT" ] || exit 1
exec "$real_mktemp" "\$@"
EOF
chmod +x "$VAULT/bin/mktemp"
for at in 1 2 3 4; do
    bash "$SCRIPT" --vault "$VAULT" >/dev/null 2>&1
    before="$(cksum "$VAULT/sessions/himmel.md" "$IDX")" # leak-allow: hostname same pre-existing hub fixture
    : > "$VAULT/bin/calls"
    FAIL_AT=$at TMPDIR="$VAULT/tmp" PATH="$VAULT/bin:$PATH" bash "$SCRIPT" --vault "$VAULT" >/dev/null 2>&1 && fail "temporary file $at missing: the run says it worked" || pass "temporary file $at missing: the run fails"
    [ "$(cksum "$VAULT/sessions/himmel.md" "$IDX")" = "$before" ] && pass "temporary file $at missing: hub note and index stay" || fail "temporary file $at missing: hub note or index was overwritten" # leak-allow: hostname same pre-existing hub fixture
done
[ -z "$(ls -A "$VAULT/tmp")" ] && pass "the files already made are removed" || fail "the files already made stay behind"

ARC="$VAULT/sessions/_archive/_index.md"
[ -e "$ARC" ] && fail "an archive index without archived notes" || pass "no archive, no archive index"
mkdir -p "$VAULT/sessions/_archive/2026-04"
note "_archive/2026-04/2026-04-01-0800-salus-old.md" session salus 2026-04-01T08:00:00Z
for run in first second; do
    bash "$SCRIPT" --vault "$VAULT" >/dev/null 2>&1
    grep -q '2026-04-01-0800-salus-old' "$IDX" && fail "$run run: archived note in the active index" || pass "$run run: archived note not in the active index"
    grep -q '^count: 5' "$IDX" && pass "$run run: active count leaves the archive out" || fail "$run run: active count wrong ($(grep '^count:' "$IDX"))"
    if grep -q '\[\[2026-04-01-0800-salus-old\]\]' "$ARC" && grep -q '^count: 1' "$ARC"; then pass "$run run: archive index lists it"; else fail "$run run: archive index missing or wrong"; fi
done
grep -q '\[\[sessions/_archive/_index\]\]' "$IDX" && pass "active index links the archive index" || fail "active index does not link the archive index"

if [ "$FAILED" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "SOME FAILED"; exit 1
