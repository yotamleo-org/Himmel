#!/usr/bin/env bash
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
bun-audit-issues.sh: one GitHub issue per published security fault in a package of a bun.lock.
Usage: bun-audit-issues.sh [repo-root]    (default: this checkout)
GitHub's own alerts do not cover bun.lock, so nobody else tells of these faults.
Opens an issue for a fault that has none, and closes its own issue of a fault that is gone.
Variables: GH_TOKEN (issues:write), DRY_RUN=1 (print the writing gh commands instead of running them).
Exit: 0 done, 1 an audit or a read failed (nothing is written then), or a write failed.
EOF
  exit 0 ;;
esac

ROOT="${1:-$(cd "$(dirname "$0")/../.." && pwd -P)}"
LABEL=bun-security
run() { if [ "${DRY_RUN:-0}" = 1 ]; then printf 'DRY: %s\n' "$*"; else "$@"; fi; }

locks="$(git -C "$ROOT" ls-files -- 'bun.lock' '*/bun.lock')" && [ -n "$locks" ] || { echo "bun-audit-issues: found no bun.lock under $ROOT" >&2; exit 1; }
faults=""
while IFS= read -r lock; do
  dir="$(dirname "$lock")"
  report="$(cd "$ROOT/$dir" && bun audit --json)"
  rows="$(jq -er --arg d "$dir" 'def only(chars): tostring | gsub("[^A-Za-z0-9 ._/" + chars + "-]"; "") | .[0:100];
    if type != "object" then error("no report") else . end | [to_entries[] | .key as $p | .value[]
      | (.url | tostring | capture("^https://github[.]com/advisories/(?<id>GHSA(-[a-z0-9]{4}){3})$") // error("no advisory address")) as {$id}
      | "\(.severity | only("")) security fault in \($p | only("@")), used in \($d) (\($id))\thttps://github.com/advisories/\($id)\taffected: \(.vulnerable_versions | only("<>=|*^~"))"] | join("\n")' <<< "$report")" ||
    { echo "bun-audit-issues: the audit of $dir gave no report; no issue is changed" >&2; exit 1; }
  echo "$dir: $(grep -c . <<< "$rows") fault(s)"
  [ -z "$rows" ] || faults="$faults$rows"$'\n'
done <<< "$locks"
faults="$(sort -t$'\t' -u -k1,1 <<< "$faults")"

open="$(gh issue list --app github-actions --label "$LABEL" --state open --limit 500 --json number,title --jq '.[] | [.number, .title] | @tsv')" ||
  { echo "bun-audit-issues: cannot read the open issues; no issue is changed" >&2; exit 1; }
rc=0
if [ -n "$faults" ]; then
  run gh label create "$LABEL" --color B60205 --description "A published security fault in a package of a bun.lock" --force || rc=1
fi
while IFS=$'\t' read -r title url range; do
  [ -n "$title" ] || continue
  ! grep -Fxq -- "$title" < <(cut -f2 <<< "$open") || continue
  run gh issue create --title "$title" --label "$LABEL" --body "$url, $range. To repair: raise the package in that folder, or write here why the fault does not reach us and leave the issue open. The nightly fork-drift run closes this issue when the fault is gone." || rc=1
done <<< "$faults"
while IFS=$'\t' read -r number title; do
  [ -n "$number" ] || continue
  ! grep -Fxq -- "$title" < <(cut -f1 <<< "$faults") || continue
  run gh issue close "$number" --comment "The audit no longer finds this fault." || rc=1
done <<< "$open"
exit "$rc"
