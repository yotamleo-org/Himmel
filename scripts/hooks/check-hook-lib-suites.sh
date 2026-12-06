#!/usr/bin/env bash
# Run the scripts/hooks + scripts/lib node:test suites.
#
# Both suites are the spec for a SECURITY gate (the settings.json hook wirers
# and the shared settings lock) and, until this hook existed, no runner on any
# machine or in any pipeline invoked them. wire-hook-bash.test.mjs was 6-of-7
# RED on committed main for a full day and five consecutive chain workers read,
# discussed and deferred that file while it was broken.
#
# WHY PRE-COMMIT ONLY, HISTORICALLY:
# Actions was off on the then-private repo and the public mirror lacked
# .claude/settings.json (the wire-hook-bash fixture source), so a ci.yml step
# could not run this at all. Both premises died 2026-09-09 — origin is now the
# public repo with Actions on every PR, and .claude/settings.json is tracked
# there — so `lanes-and-trust-suites` in ci.yml now calls this script too
#. Pre-commit remains the fast local gate; CI is the surface a
# bypassed or skipped local hook can no longer dodge.
#
# HOOK_LIB_TEST_REPORT_DIR (set only by the ci.yml step, never by pre-commit):
# each glob also writes a scripts/ci/node-suite-reporter.mjs report into that
# directory, <dir>/hooks.jsonl and <dir>/lib.jsonl, which
# scripts/ci/js-suite-manifest.mjs turns into the job's per-file lines. Unset,
# the script runs exactly as without it.
set -uo pipefail

report_dir="${HOOK_LIB_TEST_REPORT_DIR:-}"
reporter=""
if [ -n "$report_dir" ]; then
  ci_dir=$(cd "$(dirname "$0")/../ci" && pwd) || { echo "check-hook-lib-suites: cannot find scripts/ci beside this script" >&2; exit 1; }
  reporter="$ci_dir/node-suite-reporter.mjs"
  mkdir -p "$report_dir" || { echo "check-hook-lib-suites: cannot create HOOK_LIB_TEST_REPORT_DIR $report_dir" >&2; exit 1; }
fi

repo_root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
cd "$repo_root" || { echo "check-hook-lib-suites: cannot cd to $repo_root" >&2; exit 1; }

unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_PREFIX \
      GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_CONFIG_PARAMETERS

if ! command -v node >/dev/null 2>&1; then
  echo "check-hook-lib-suites: node not found — cannot run the hook/lib suites" >&2
  exit 1
fi

status=0
for glob in \
  'scripts/hooks/*.test.mjs' \
  'scripts/lib/*.test.mjs'
do
  # shellcheck disable=SC2086
  if ! ls $glob >/dev/null 2>&1; then
    echo "check-hook-lib-suites: no suite matched $glob" >&2
    status=1
    continue
  fi
  report_flags=()
  if [ -n "$report_dir" ]; then
    name="${glob#scripts/}"
    report_flags=(--test-reporter="$reporter" --test-reporter-destination="$report_dir/${name%%/*}.jsonl"
                  --test-reporter=spec --test-reporter-destination=stdout)
  fi
  if ! out=$(node --test ${report_flags[@]+"${report_flags[@]}"} "$glob" 2>&1); then
    echo "check-hook-lib-suites: FAILED $glob" >&2
    echo "$out" >&2
    status=1
  else
    echo "  ok  $glob"
  fi
done

exit "$status"
