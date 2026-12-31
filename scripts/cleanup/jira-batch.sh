#!/usr/bin/env bash
# jira-batch.sh — Jira project hygiene in batches of at most 20 tickets.
set -uo pipefail

CAP=20
LIST_LIMIT=500

usage() {
  cat <<'USAGE'
Usage: jira-batch.sh plan <stale|version|status>   list the next batch (read-only)
       jira-batch.sh apply <file>                  label each listed ticket

  stale     To Do and created over 90 days ago, no epics        -> label stale
  version   open in a released version, or Done in a later one  -> label version-drift
  status    In Progress without a status change in 14 days, no epics  -> label status-drift

The Jira field "updated" is no measure of age: bulk edits touch nearly every open ticket each week.
plan needs JIRA_PROJECT_KEY. apply writes nothing when the file has over 20 tickets or another label.
Exit: 0 ok, 1 refused, or Jira could not be read or written, 2 usage.
USAGE
}

anchor="$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir)" || exit 1
JIRA=(node "${anchor%/.git}/scripts/jira/dist/index.js")

case "${1:-}" in
  plan)
    : "${JIRA_PROJECT_KEY:?JIRA_PROJECT_KEY is required}"
    p="project = $JIRA_PROJECT_KEY"
    case "${2:-}" in
      stale) label=stale; jql="$p AND issuetype != Epic AND statusCategory = \"To Do\" AND created <= -90d" ;;
      version) label=version-drift
        jql="$p AND ((statusCategory != Done AND fixVersion in releasedVersions()) OR (statusCategory = Done AND fixVersion in unreleasedVersions() AND fixVersion not in (earliestUnreleasedVersion($JIRA_PROJECT_KEY))))" ;;
      status) label=status-drift; jql="$p AND issuetype != Epic AND status = \"In Progress\" AND NOT status CHANGED AFTER -14d" ;;
      *) usage >&2; exit 2 ;;
    esac
    jql="$jql AND (labels is EMPTY OR labels not in (\"$label\")) ORDER BY created ASC"
    listed="$("${JIRA[@]}" list --jql "$jql" --limit "$LIST_LIMIT")" || exit 1
    keys="$(printf '%s\n' "$listed" | cut -f1 | grep -E '^[A-Z][A-Z0-9]*-[0-9]+$' || true)"
    n="$(printf '%s\n' "$keys" | grep -c . || true)"
    k=$(( n < CAP ? n : CAP ))
    more=""
    [ "$n" -lt "$LIST_LIMIT" ] || more="+"
    printf '%s\n' "$keys" | grep . | head -n "$CAP" | sed "s/\$/$(printf '\t')$label/" || true
    echo "# candidates=$n$more batch=$k next-run=$(( n - k ))$more"
    ;;
  apply)
    list="${2:?apply needs the file plan wrote}"
    [ -r "$list" ] || { echo "jira-batch: cannot read $list; nothing written" >&2; exit 2; }
    rows="$(grep -v -e '^#' -e '^[[:space:]]*$' "$list")"
    [ $? -le 1 ] || { echo "jira-batch: cannot read $list; nothing written" >&2; exit 2; }
    n="$(printf '%s\n' "$rows" | grep -c . || true)"
    if [ "$n" -gt "$CAP" ]; then
      echo "jira-batch: REFUSED — $n tickets over the cap of $CAP; nothing written" >&2
      exit 1
    fi
    bad="$(printf '%s\n' "$rows" | grep . | awk -F'\t' '$1 !~ /^[A-Z][A-Z0-9]*-[0-9]+$/ || $2 !~ /^(stale|version-drift|status-drift)$/ || NF != 2' || true)"
    if [ -n "$bad" ]; then
      echo "jira-batch: REFUSED — rows outside <KEY><TAB>stale|version-drift|status-drift; nothing written:" >&2
      printf '%s\n' "$bad" >&2
      exit 1
    fi
    labeled=0
    failed=0
    while IFS="$(printf '\t')" read -r key label; do
      [ -n "$key" ] || continue
      if "${JIRA[@]}" edit "$key" --add-labels "$label" >/dev/null; then
        echo "LABELED $key $label"; labeled=$((labeled + 1))
      else
        echo "FAILED $key $label"; failed=$((failed + 1))
      fi
    done <<< "$rows"
    echo "jira-batch: labeled=$labeled failed=$failed"
    [ "$failed" -eq 0 ]
    ;;
  -h|--help) usage ;;
  *) usage >&2; exit 2 ;;
esac
