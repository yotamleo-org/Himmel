#!/usr/bin/env bash
# Smoke test for migrate-v1-to-v2.sh.
#
# Usage: bash marketplace/plugins/handover/scripts/test-migrate-v1-to-v2.sh
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
set -uo pipefail
SLUG="hbtest$$"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MIGRATE="$SCRIPT_DIR/migrate-v1-to-v2.sh"
[ -x "$MIGRATE" ] || chmod +x "$MIGRATE"

pass=0
fail=0

fixture_setup() {
  local dir="$1"
  rm -rf "$dir"
  mkdir -p "$dir/handovers/$SLUG/epics" "$dir/handovers/$SLUG/standalones"

  mkdir -p "$dir/handovers/$SLUG/epics/#15-rename-himmel-and-jira/tasks"
  cat > "$dir/handovers/$SLUG/epics/#15-rename-himmel-and-jira/master-plan.md" <<'EOF'
---
template_version: 1
---
# #15 — rename-himmel-and-jira

**Status:** done
**Jira:** ACME-15
EOF

  mkdir -p "$dir/handovers/$SLUG/standalones/#3-legacy-item"
  cat > "$dir/handovers/$SLUG/standalones/#3-legacy-item/brief.md" <<'EOF'
---
template_version: 1
---
# #3 — legacy-item

**Status:** done
EOF

  printf "# Counter\nNext: 16\n" > "$dir/handovers/$SLUG/counter.md"
}

assert_dir_exists() {
  if [ -d "$1" ]; then
    pass=$((pass+1))
  else
    echo "FAIL: dir missing: $1"
    fail=$((fail+1))
  fi
}

assert_dir_absent() {
  if [ ! -d "$1" ]; then
    pass=$((pass+1))
  else
    echo "FAIL: dir should be gone: $1"
    fail=$((fail+1))
  fi
}

assert_grep() {
  local file="$1" pattern="$2"
  if grep -q "$pattern" "$file" 2>/dev/null; then
    pass=$((pass+1))
  else
    echo "FAIL: pattern '$pattern' not in $file"
    fail=$((fail+1))
  fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fixture_setup "$TMP"
"$MIGRATE" --root "$TMP" --no-jira-create --quiet >/dev/null 2>&1 || true
assert_dir_exists "$TMP/handovers/$SLUG/epics/ACME-15-rename-himmel-and-jira"
assert_dir_absent "$TMP/handovers/$SLUG/epics/#15-rename-himmel-and-jira"
assert_grep "$TMP/handovers/$SLUG/epics/ACME-15-rename-himmel-and-jira/master-plan.md" "template_version: 2"
assert_grep "$TMP/handovers/$SLUG/epics/ACME-15-rename-himmel-and-jira/master-plan.md" "^jira: ACME-15"

assert_dir_exists "$TMP/handovers/$SLUG/standalones/#3-legacy-item"
assert_grep "$TMP/handovers/$SLUG/standalones/#3-legacy-item/brief.md" "pending_jira_link: true"

"$MIGRATE" --root "$TMP" --no-jira-create --quiet >/dev/null 2>&1 || true
assert_dir_exists "$TMP/handovers/$SLUG/epics/ACME-15-rename-himmel-and-jira"
assert_dir_absent "$TMP/handovers/$SLUG/epics/#15-rename-himmel-and-jira"

TMP4="$(mktemp -d "${TMPDIR:-/tmp}/migrate-test4.XXXXXX")" || exit 1
trap 'rm -rf "$TMP" "$TMP4"' EXIT
fixture_setup "$TMP4/root"
mkdir -p "$TMP4/root/handovers/$SLUG/epics/#15-rename-himmel-and-jira/tasks/#16-unkeyed-task" "$TMP4/bin" "$TMP4/bodies"
printf -- '---\ntemplate_version: 1\n---\n# #16 — unkeyed-task\n\n**Status:** open\n' \
  > "$TMP4/root/handovers/$SLUG/epics/#15-rename-himmel-and-jira/tasks/#16-unkeyed-task/brief.md"
cat > "$TMP4/bin/jira" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "create" ] || exit 0
n=$(ls "$STUB_DIR/bodies" | wc -l | tr -d ' ')
body=""; prev=""
for a in "$@"; do
  case "$prev" in
    --desc-file) body="$(cat "$a")" ;;
    --desc) body="$a" ;;
  esac
  prev="$a"
done
printf '%s\n' "$*" > "$STUB_DIR/bodies/$n.args"
printf '%s\n' "$body" > "$STUB_DIR/bodies/$n.body"
echo "Created ACME-90$n"
EOF
chmod +x "$TMP4/bin/jira"
mkdir -p "$TMP4/anchor/scripts/jira/dist"
cat > "$TMP4/anchor/scripts/jira/dist/index.js" <<'EOF'
console.error(process.argv.slice(2).join(' '));
process.exit(4);
EOF
if HIMMEL_REPO="$TMP4/anchor" STUB_DIR="$TMP4" PATH="$TMP4/bin:$PATH" "$MIGRATE" --root "$TMP4/root" --quiet >"$TMP4/out" 2>&1; then pass=$((pass+1)); else echo "FAIL: migration exited non-zero"; fail=$((fail+1)); fi
assert_grep "$TMP4/out" '^WARN.*ACME-90[0-9].*Done.*exit 4'
assert_grep "$TMP4/out" '^transition ACME-90[0-9] Done$'
bodies="$(find "$TMP4/bodies" -name '*.body' | wc -l | tr -d ' ')"
if [ "$bodies" -eq 2 ]; then pass=$((pass+1)); else echo "FAIL: expected 2 create calls, saw $bodies"; fail=$((fail+1)); fi
ANCHOR="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)")"
LINT="$ANCHOR/scripts/jira/dist/plain-block.js"
for b in "$TMP4"/bodies/*.body; do
  [ -f "$b" ] || continue
  for h in '## Impact' '## What' '## Why' '## Plan' '## DoD' '## Agent detail'; do
    assert_grep "$b" "^$h\$"
  done
  if [ -f "$LINT" ] && command -v node >/dev/null 2>&1; then
    lint="$(node --input-type=module -e "const {lintPlainBlock} = await import('file://' + process.argv[1]); const fs = await import('node:fs'); console.log(lintPlainBlock(fs.readFileSync(process.argv[2],'utf8')).join('; '))" "$LINT" "$b" 2>&1)"
    if [ -z "$lint" ]; then pass=$((pass+1)); else echo "FAIL: plain-block lint on $b: $lint"; fail=$((fail+1)); fi
  fi
done
if grep -q -e '--parent ACME-15' "$TMP4"/bodies/*.args; then pass=$((pass+1)); else echo "FAIL: no parented create"; fail=$((fail+1)); fi
for a in "$TMP4"/bodies/*.args; do
  if grep -q -e '--backlog --proposed-version backlog --why [^ ]' "$a"; then pass=$((pass+1)); else echo "FAIL: create not placed with --backlog --proposed-version backlog --why: $a"; fail=$((fail+1)); fi
done

fixture_setup "$TMP4/installed-root"
cp "$MIGRATE" "$TMP4/bin/migrate"
cat > "$TMP4/bin/jira" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  create) echo "Created ACME-940" ;;
  transition) echo "$0 $*" >> "$STUB_DIR/transitions" ;;
esac
EOF
HIMMEL_REPO="" GIT_CEILING_DIRECTORIES="$TMP4" STUB_DIR="$TMP4" PATH="$TMP4/bin:$PATH" "$TMP4/bin/migrate" --root "$TMP4/installed-root" --quiet >"$TMP4/installed-out" 2>&1
assert_grep "$TMP4/transitions" '^/.*/bin/jira transition ACME-940 Done$'

TMP5="$(mktemp -d "${TMPDIR:-/tmp}/migrate-test5.XXXXXX")" || exit 1
trap 'rm -rf "$TMP" "$TMP4" "$TMP5"' EXIT
fixture_setup "$TMP5/root"
mkdir -p "$TMP5/bin"
cat > "$TMP5/bin/jira" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "create" ] || exit 0
echo "Created ACME-950"
echo "Created ACME-950 but INTAKE not queued: no release is declared" >&2
exit 1
EOF
chmod +x "$TMP5/bin/jira"
HIMMEL_REPO="$TMP5/unbuilt" PATH="$TMP5/bin:$PATH" "$MIGRATE" --root "$TMP5/root" --quiet >"$TMP5/out" 2>&1
rc5=$?
assert_grep "$TMP5/out" '^WARN: cannot transition ACME-950 to Done'
if [ "$rc5" -ne 0 ]; then pass=$((pass+1)); else echo "FAIL: a create that failed after the POST must still fail the migration"; fail=$((fail+1)); fi
assert_dir_exists "$TMP5/root/handovers/$SLUG/standalones/ACME-950-legacy-item"
assert_dir_absent "$TMP5/root/handovers/$SLUG/standalones/#3-legacy-item"

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
