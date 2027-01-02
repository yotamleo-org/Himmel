#!/usr/bin/env bash
# Promise: the page for a refused command shows only refusals that can still happen, and its skill lists the same ones.
# selector: names docs/internals/stuck-playbook.md marketplace/plugins/himmel-ops/skills/stuck-playbook/SKILL.md scripts/handover/pr-merge.sh scripts/handover/merge-on-green.sh scripts/handover/wrap-subtree-check.sh scripts/_new-worktree.sh scripts/hooks/check-main-ref-transaction.sh scripts/hooks/block-edit-on-main.sh scripts/hooks/hook-integrity.js
# Usage: bash scripts/docs/test-stuck-playbook-true.sh [<page> [<skill>]]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PAGE="${1:-$ROOT/docs/internals/stuck-playbook.md}"
SKILL="${2:-$ROOT/marketplace/plugins/himmel-ops/skills/stuck-playbook/SKILL.md}"

fail=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n       %s\n' "$1" "$2"; }

on_page="$(sed -n 's/^## Symptom: //p' "$PAGE")"
in_skill="$(sed -n 's/^- \*\*\(.*\)\*\* → .*/\1/p' "$SKILL")"
if [ -n "$on_page" ] && [ "$on_page" = "$in_skill" ]; then
  ok "the skill lists the same symptoms as the page"
else
  bad "the skill lists the same symptoms as the page" "$(diff <(printf '%s\n' "$on_page") <(printf '%s\n' "$in_skill") | head -n 6)"
fi

gone=""
while IFS= read -r path; do
  [ -e "$ROOT/$path" ] || [ -e "$ROOT/templates/luna-second-brain/$path" ] || gone="$gone $path"
done < <(cat "$PAGE" "$SKILL" | grep -oE 'scripts/[A-Za-z0-9_./-]+\.(sh|js|mjs|py)' | grep -v '/dist/' | sort -u)
if [ -z "$gone" ]; then ok "every script it names exists"; else bad "every script it names exists" "$gone"; fi

same() {
  if grep -qF -- "$1" "$PAGE" && grep -qF -- "$1" "$ROOT/$2"; then
    ok "the page and $2 say: $1"
  else
    bad "the page and $2 say: $1" "one of them has other words"
  fi
}
same 'maps to a merged PR' scripts/_new-worktree.sh
same 'refusing to update refs/heads/main' scripts/hooks/check-main-ref-transaction.sh
same 'cannot determine branch for' scripts/hooks/block-edit-on-main.sh
same 'MAIN-RED advisory:' scripts/handover/merge-on-green.sh
same 'WITHHELD:' scripts/handover/wrap-subtree-check.sh
same 'on-disk content no longer matches the' scripts/hooks/hook-integrity.js
same 'a PR merge was blocked' scripts/handover/pr-merge.sh

old="$(cat "$PAGE" "$SKILL" | grep -nEi 'attestation|free private repo|exit(s)? 22|already MERGED|block-jira-compound-write|step 0' | cut -c1-120)"
if [ -z "$old" ]; then ok "no refusal that nothing gives any more"; else bad "no refusal that nothing gives any more" "$old"; fi

[ "$fail" -eq 0 ] && { echo "PASS: stuck playbook"; exit 0; }
echo "$fail failure(s)"
exit 1
