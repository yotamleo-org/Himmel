#!/usr/bin/env bash
# no-result-rerun.sh <run id> — one rerun of a red pull request run in which no job reached a result.
# no-result-rerun.sh clean reads home-canary status from stdin and rejects leaks and stops.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
usage() { echo "usage: no-result-rerun.sh <run id> | clean < status-file" >&2; exit 2; }

if [ "${1:-}" = clean ]; then
  [ "$#" -eq 1 ] || usage
  awk -F= '
    BEGIN {
      n = split("runner_timeout=0 token_in_output=0 env_read=0 witness=ok account_home=ok", rows, " ")
      for (i = 1; i <= n; i++) { split(rows[i], kv, "="); want[kv[1]] = rows[i] }
    }
    $1 in want { seen[$1]++; if ($0 != want[$1]) bad = 1 }
    END { for (k in want) if (seen[k] != 1) bad = 1; exit bad }' || exit 1
  exit 0
fi

[ "$#" -eq 1 ] || usage
case "$1" in ''|*[!0-9]*) usage ;; esac
run="$1"
no() { echo "no-result-rerun: no rerun of run $run: $*"; exit 0; }
err() { echo "no-result-rerun: no rerun of run $run: $*" >&2; exit 1; }
list() { gh api --paginate "repos/{owner}/{repo}/actions/runs/$run/$1?per_page=100"; }

jobs=$(list attempts/1/jobs) || err "cannot read the jobs"
open=$(printf '%s' "$jobs" | jq -r '.jobs[] | select(.conclusion != "success" and .conclusion != "skipped") | .name | gsub("[\r\n]"; " ")') || err "cannot read the jobs"
listed=$(list artifacts) || err "cannot read the artifacts"
records=$(printf '%s' "$listed" | jq -r '.artifacts[].name') || err "cannot read the artifacts"

shard_re='^shell-unit-shard \(ubuntu-latest, ([0-9]+)\)$'
bun_re='^bun-suites \(([a-z0-9-]+), ubuntu-latest\)$'
count=0
while IFS= read -r job; do
  case "$job" in ''|'shell-unit (ubuntu-latest)'|'bun-suites (ubuntu-latest)'|ci-gate) continue ;; esac
  record=''
  if [[ $job =~ $shard_re ]]; then
    record="no-result-shard${BASH_REMATCH[1]}-attempt1"
  elif [[ $job =~ $bun_re ]]; then
    record="no-result-bun-${BASH_REMATCH[1]}-attempt1"
  fi
  if [ -z "$record" ] || ! grep -qxF -- "$record" <<<"$records"; then
    no "job '$job' left no no-result record"
  fi
  count=$((count + 1))
done <<<"$open"
[ "$count" -gt 0 ] || no "no failed job left a no-result record"

exec bash "$HERE/rerun-head.sh" --exact-run "$run"
