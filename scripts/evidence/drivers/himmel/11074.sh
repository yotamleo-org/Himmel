#!/usr/bin/env bash
# evidence: A Claude hook (https://code.claude.com/docs/en/hooks) that is added without an entry in the hook list makes the check fail, and the check names the hook. With the entry added, the check passes again.
# verify: feature
# mutate: scripts/parity/hook-inventory.mjs::if (!listed.has(key)) problems.push(`hook without a row:
# not-shown: The state per harness, which is checked on our own computers.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tmp="$(mktemp -d "${TMPDIR:?}/hooks-11074.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/.claude" "$tmp/scripts/parity/fixtures" || fail "no copy"
cp .claude/settings.json "$tmp/.claude/settings.json" || fail "no settings to copy"
for file in marketplace/plugins/*/hooks/hooks.json; do
  { mkdir -p "$tmp/${file%/*}" && cp "$file" "$tmp/$file"; } || fail "no plugin hooks to copy"
done
echo "copy: the real hook settings, in a temp folder"

add='const fs = require("fs"); const f = process.argv[1]; const s = JSON.parse(fs.readFileSync(f, "utf8"));
s.hooks.PreToolUse.push({ matcher: "Bash", hooks: [{ type: "command", command: "bash /hooks/demo-new-hook.sh" }] });
fs.writeFileSync(f, JSON.stringify(s));'

tool="$PWD/scripts/parity/hook-inventory.mjs"
list="$tmp/scripts/parity/fixtures/hook-inventory.tsv"
if [ ! -f "$tool" ] || ! cp scripts/parity/fixtures/hook-inventory.tsv "$list" 2>/dev/null; then
  node -e "$add" "$tmp/.claude/settings.json" || fail "could not add a hook"
  echo "added: demo-new-hook, and there is no hook list to compare it with"
  fail "a new hook goes unnoticed"
fi

check() {
  out="$(node "$tool" --root "$tmp" 2>&1)"
  rc=$?
}

check
echo "before: exit $rc with the hooks as they are"
[ "$rc" -eq 0 ] || fail "the hook list does not match the hooks"

node -e "$add" "$tmp/.claude/settings.json" || fail "could not add a hook"
check
echo "added: exit $rc with one new hook and no entry"
[ "$rc" -eq 1 ] || fail "a new hook goes unnoticed"
printf '%s\n' "$out" | grep -qF 'hook without a row: demo-new-hook' || fail "the new hook is not named"
echo "named: the check says demo-new-hook has no row"

printf 'demo-new-hook\tPreToolUse\tBash\topen\n' >> "$list"
check
echo "listed: exit $rc with the entry added"
[ "$rc" -eq 0 ] || fail "the check still fails with the entry added"
echo "EVIDENCE-CLAIM holds"
