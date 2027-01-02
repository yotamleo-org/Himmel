#!/usr/bin/env bash
# scripts/ci/timing-daily.sh -- the body of .github/workflows/timing-daily.yml.
# Platform guard: bash 3.2+; --ci-hours needs GNU date and gh (the job runs on Linux).
# Exit: 0 nothing to act on; 1 a daily suite failed, a cap alert was seen, or an alert source (--alerts file, main CI run list or alert files) could not be read; 2 usage error.
# shellcheck disable=SC2016 # the summary's backticks are literal markdown
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
timing-daily.sh: run the suites tagged `daily` and report time cap alerts; a red run is the alert.
Usage: timing-daily.sh [--no-run] [--alerts FILE]... [--ci-hours N]
--no-run: do not run suites. --alerts: read CAP-ALERT lines from FILE. --ci-hours: read them from
the cap-alerts files of main's CI runs of the last N hours (needs GNU date and gh).
Variables: TIMING_DAILY_RUNNER, TIMING_DAILY_SCAN (default scripts/), GH_TOKEN, GITHUB_STEP_SUMMARY.
Exit: 0 nothing to act on, 1 a daily suite failed, an alert asks for a larger cap or an alert source was unreadable,
2 usage.
EOF
  exit 2 ;;
esac

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUNNER="${TIMING_DAILY_RUNNER:-$ROOT/scripts/ci/run-shell-tests.sh}"
SCAN="${TIMING_DAILY_SCAN:-$ROOT/scripts}"

no_run=0
ci_hours=""
alert_files=()
while [ $# -gt 0 ]; do
  case "$1" in
    --no-run) no_run=1; shift ;;
    --alerts) [ $# -ge 2 ] || { echo "timing-daily: --alerts needs a file" >&2; exit 2; }
              alert_files+=("$2"); shift 2 ;;
    --ci-hours) [ $# -ge 2 ] || { echo "timing-daily: --ci-hours needs a number" >&2; exit 2; }
                ci_hours="$2"; shift 2 ;;
    *) echo "usage: timing-daily.sh [--no-run] [--alerts FILE]... [--ci-hours N]" >&2; exit 2 ;;
  esac
done
case "$ci_hours" in ''|*[!0-9]*) [ -z "$ci_hours" ] || { echo "timing-daily: --ci-hours must be a whole number" >&2; exit 2; } ;; esac

out=""
run_rc=0
if [ "$no_run" -eq 0 ]; then
  out="$(SUITE_TIER_MODE=daily bash "$RUNNER" "$SCAN" 2>&1)"
  run_rc=$?
  printf '%s\n' "$out"
fi

src_rc=0
alerts=""
add_alerts() { [ -z "$1" ] || alerts="${alerts:+$alerts
}$1"; }
alert_lines() { grep -E 'CAP-ALERT [^ ]+ \(ran' || true; } # swallow-ok: a source with no alert line is the common case

add_alerts "$(printf '%s\n' "$out" | alert_lines)"
for f in ${alert_files[@]+"${alert_files[@]}"}; do
  if [ -f "$f" ] && [ -r "$f" ]; then
    add_alerts "$(alert_lines < "$f")"
  else
    echo "timing-daily: cannot read $f" >&2
    src_rc=1
  fi
done
if [ -n "$ci_hours" ]; then
  # shellcheck source=../lib/prim.sh
  # shellcheck disable=SC1091
  . "$ROOT/scripts/lib/prim.sh" || exit 1
  got="$(tmpdir)" || exit 1
  trap 'rm -rf "$got"' EXIT
  since="$(date -u -d "$ci_hours hours ago" +%Y-%m-%dT%H:%M:%SZ)"
  not_cancelled_or_skipped_ids='.[] | select(.event != "pull_request" and .conclusion != "cancelled" and .conclusion != "skipped") | .databaseId'
  recent() { gh run list --workflow ci.yml --status completed --created ">=$since" --json databaseId,conclusion,event --jq "$not_cancelled_or_skipped_ids" "$@"; }
  if main_ids="$(recent --branch main --limit 500)" && queue_ids="$(recent --event merge_group --limit 50)"; then
    for id in $(printf '%s\n' "$main_ids" "$queue_ids" | sort -u); do
      mkdir -p "$got/$id"
      if names="$(gh api "repos/{owner}/{repo}/actions/runs/$id/artifacts?per_page=100" --paginate --jq '.artifacts[].name')" &&
        { ! grep -q '^cap-alerts-' <<< "$names" || gh run download "$id" --pattern 'cap-alerts-*' --dir "$got/$id" > /dev/null; } &&
        found="$(find "$got/$id" -type f -exec cat {} +)"; then
        add_alerts "$(printf '%s\n' "$found" | alert_lines)"
      else
        echo "timing-daily: the cap alerts of run $id could not be read" >&2
        src_rc=1
      fi
    done
  else
    echo "timing-daily: gh run list failed; the last ${ci_hours}h of main CI was not read" >&2
    src_rc=1
  fi
fi

would="$(printf '%s\n' "$alerts" | awk '
  { i = index($0, "CAP-ALERT "); if (!i) next
    rest = substr($0, i + 10); split(rest, a, " "); suite = a[1]
    if (!match(rest, /cap [0-9]+s/)) next
    cap = substr(rest, RSTART + 4, RLENGTH - 5) + 0
    seen[suite]++; if (cap > mx[suite]) mx[suite] = cap }
  END { for (s in seen) printf "WOULD-CHANGE %s cap %ds -> %ds (%d alert line(s))\n", s, mx[s], mx[s] * 2, seen[s] }' | sort)"

report="$(
  echo '== timing-daily =='
  if [ "$no_run" -eq 1 ]; then echo "daily run: skipped (--no-run)"; else echo "daily run: rc=$run_rc"; fi
  [ "$src_rc" -eq 0 ] || echo "alert sources: not all read"
  if [ -n "$would" ]; then printf '%s\n' "$would"; else echo "no cap alerts"; fi
)"
printf '%s\n' "$report"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  printf '### timing-daily\n\n```\n%s\n```\n' "$report" >> "$GITHUB_STEP_SUMMARY" 2>/dev/null || true # swallow-ok: an unwritable summary must not change the verdict
fi

[ "$run_rc" -eq 0 ] && [ "$src_rc" -eq 0 ] && [ -z "$would" ]
