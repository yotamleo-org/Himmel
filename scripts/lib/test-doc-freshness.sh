#!/usr/bin/env bash
# Hermetic test suite for scripts/lib/doc-freshness.sh.
# Builds throwaway git repos; asserts findings + always-exit-0. Exit 0 if all pass.
# shellcheck disable=SC2034,SC2016,SC2317,SC2329,SC1090
set -uo pipefail
LIBDIR="$(cd "$(dirname "$0")" && pwd)"
LIB="$LIBDIR/doc-freshness.sh"
# shellcheck source=fixture-tempdir.sh
# shellcheck disable=SC1091
. "$LIBDIR/fixture-tempdir.sh"
_fail=0
run_test() { local name="$1" body="$2" rc=0; ( eval "$body" ) || rc=$?; if [ "$rc" -eq 0 ]; then printf '  PASS  %s\n' "$name"; else printf '  FAIL  %s (rc=%s)\n' "$name" "$rc"; _fail=$((_fail+1)); fi; }

setup_repo() {
  R=$(fixture_mktemp_dir) || return 1; git -C "$R" init -q -b main
  git -C "$R" config user.email t@t; git -C "$R" config user.name t
  mkdir -p "$R/scripts/hooks" "$R/scripts/jira" "$R/docs/internals"
  printf '# strength\ttrigger\tpath-regex\trequired-doc\n'                        >  "$R/scripts/hooks/doc-guard-map.tsv"
  printf 'advise\tmodify\t^scripts/hooks/\tdocs/internals/enforcement.md\n'       >> "$R/scripts/hooks/doc-guard-map.tsv"
  printf 'advise\tmodify\t^scripts/(jira|bitbucket)/\tdocs/internals/jira-plugin.md\n' >> "$R/scripts/hooks/doc-guard-map.tsv"
  : > "$R/docs/internals/enforcement.md"
  : > "$R/docs/internals/jira-plugin.md"
  git -C "$R" add -A; git -C "$R" commit -q -m "chore: seed"
  BASE=$(git -C "$R" rev-parse HEAD)
}

detect() { ( . "$LIB"; df_detect "$@" ); }

run_test "drift-catch: feat touches mapped source, doc untouched → finding" '
  setup_repo || exit 1
  echo x >> "$R/scripts/hooks/some-hook.sh"
  git -C "$R" add -A; git -C "$R" commit -q -m "feat: add hook"
  out=$(cd "$R" && detect "$BASE..HEAD"); rc=$?
  [ "$rc" -eq 0 ] || exit 1
  grep -q "docs/internals/enforcement.md" <<< "$out" || exit 1
'

run_test "doc-presence suppression: doc ALSO touched → no finding" '
  setup_repo || exit 1
  echo x >> "$R/scripts/hooks/some-hook.sh"
  echo y >> "$R/docs/internals/enforcement.md"
  git -C "$R" add -A; git -C "$R" commit -q -m "feat: add hook + doc"
  out=$(cd "$R" && detect "$BASE..HEAD")
  [ -z "$out" ] || exit 1
'

run_test "changelog scoping: chore-only change → no finding" '
  setup_repo || exit 1
  echo x >> "$R/scripts/hooks/some-hook.sh"
  git -C "$R" add -A; git -C "$R" commit -q -m "chore: tweak hook"
  out=$(cd "$R" && detect "$BASE..HEAD")
  [ -z "$out" ] || exit 1
'

run_test "mixed feat+chore on same file → shippable wins → finding" '
  setup_repo || exit 1
  echo a >> "$R/scripts/hooks/some-hook.sh"
  git -C "$R" add -A; git -C "$R" commit -q -m "chore: tweak"
  echo b >> "$R/scripts/hooks/some-hook.sh"
  git -C "$R" add -A; git -C "$R" commit -q -m "feat: extend"
  out=$(cd "$R" && detect "$BASE..HEAD")
  grep -q "enforcement.md" <<< "$out" || exit 1
'

run_test "SECOND advise row fires under set -e (critic #1): jira change → jira-plugin.md" '
  setup_repo || exit 1
  echo x >> "$R/scripts/jira/thing.ts"
  git -C "$R" add -A; git -C "$R" commit -q -m "feat: jira thing"
  out=$( cd "$R" && ( set -euo pipefail; . "$LIB"; df_detect "$BASE..HEAD" ) ); rc=$?
  [ "$rc" -eq 0 ] || exit 1
  grep -q "docs/internals/jira-plugin.md" <<< "$out" || exit 1
'

run_test "a long list of changed files still names its doc under pipefail" '
  setup_repo || exit 1
  for i in $(seq 5000); do : > "$R/scripts/hooks/a-hook-with-a-long-file-name-$i.sh"; done
  git -C "$R" add -A; git -C "$R" commit -q -m "feat: many hooks"
  out=$( cd "$R" && ( set -euo pipefail; . "$LIB"; df_detect "$BASE..HEAD" ) ) || exit 1
  grep -q "docs/internals/enforcement.md" <<< "$out" || exit 1
'

run_test "missing map → inert, exit 0, no output" '
  setup_repo; rm -f "$R/scripts/hooks/doc-guard-map.tsv"
  echo x >> "$R/scripts/hooks/some-hook.sh"
  git -C "$R" add -A; git -C "$R" commit -q -m "feat: x"
  out=$(cd "$R" && detect "$BASE..HEAD"); rc=$?
  [ "$rc" -eq 0 ] && [ -z "$out" ]
'

run_test "all-rows-inert (target docs absent) → warn once on stderr, no finding" '
  setup_repo; rm -f "$R/docs/internals/enforcement.md" "$R/docs/internals/jira-plugin.md"
  echo x >> "$R/scripts/hooks/some-hook.sh"
  git -C "$R" add -A; git -C "$R" commit -q -m "feat: x"
  err=$(cd "$R" && ( . "$LIB"; df_detect "$BASE..HEAD" ) 2>&1 >/dev/null)
  rc=$?; [ "$rc" -eq 0 ] || exit 1
  grep -qi "no live advise rows" <<< "$err" || exit 1
'

run_test "range parameterization: three-dot range works" '
  setup_repo || exit 1
  git -C "$R" checkout -q -b feat/x
  echo x >> "$R/scripts/hooks/some-hook.sh"
  git -C "$R" add -A; git -C "$R" commit -q -m "feat: add hook"
  out=$(cd "$R" && detect "main...HEAD")
  grep -q "enforcement.md" <<< "$out" || exit 1
'

run_test "three-dot range: main-side feat commit is NOT a false positive (critic #3)" '
  setup_repo || exit 1
  git -C "$R" checkout -q -b feat/x
  echo b >> "$R/scripts/hooks/branch.sh"
  git -C "$R" add -A; git -C "$R" commit -q -m "chore: branch-only tweak"
  git -C "$R" checkout -q main
  echo m >> "$R/scripts/hooks/main-only.sh"
  git -C "$R" add -A; git -C "$R" commit -q -m "feat: main-only hook"
  git -C "$R" checkout -q feat/x
  out=$(cd "$R" && detect "main...HEAD")
  [ -z "$out" ] || exit 1
'

pages_the_real_map_names_for() {
  local f d
  setup_repo || return 1
  cp "$LIBDIR/../hooks/doc-guard-map.tsv" "$R/scripts/hooks/doc-guard-map.tsv"
  while IFS=$'\t' read -r _ _ _ d; do
    [ -n "$d" ] || continue
    mkdir -p "$R/$(dirname "$d")"; echo page > "$R/$d"
  done < "$R/scripts/hooks/doc-guard-map.tsv"
  git -C "$R" add -A; git -C "$R" commit -q -m "chore: pages"
  BASE=$(git -C "$R" rev-parse HEAD)
  for f in "$@"; do mkdir -p "$R/$(dirname "$f")"; echo x >> "$R/$f"; done
  git -C "$R" add -A; git -C "$R" commit -q -m "feat: change"
  (cd "$R" && bash "$LIB" "$BASE..HEAD") | cut -f2 | sort | paste -sd' ' -
}

run_test "real map: a changed uninstaller names the uninstall page (#9844)" '
  out=$(pages_the_real_map_names_for scripts/uninstall.sh docs/setup/updating.md) || exit 1
  [ "$out" = "docs/setup/uninstall.md" ] || { echo "got: $out"; exit 1; }
'

run_test "real map: a changed list of checks names first steps and troubleshooting (#9714)" '
  out=$(pages_the_real_map_names_for scripts/guardrails/checks.json docs/setup/install.md) || exit 1
  [ "$out" = "docs/getting-started.md docs/troubleshooting.md" ] || { echo "got: $out"; exit 1; }
'

run_test "real map: changed session notes name first steps and the notes page (#10048)" '
  out=$(pages_the_real_map_names_for scripts/luna/t3_session_notes.py docs/setup/install.md) || exit 1
  [ "$out" = "docs/getting-started.md docs/luna/README.md" ] || { echo "got: $out"; exit 1; }
'

run_test "worker gate: HIMMEL_DOC_FRESHNESS grammar" '
  ( . "$LIB"
    HIMMEL_DOC_FRESHNESS="" df_worker_active advise && exit 1
    HIMMEL_DOC_FRESHNESS=1 df_worker_active advise || exit 1
    HIMMEL_DOC_FRESHNESS=all df_worker_active morning || exit 1
    HIMMEL_DOC_FRESHNESS="advise,morning" df_worker_active session && exit 1
    HIMMEL_DOC_FRESHNESS="advise,morning" df_worker_active advise || exit 1
    HIMMEL_DOC_FRESHNESS=off df_worker_active advise && exit 1
    exit 0 )
'

run_test "df_worker_active extra grammar: 0/false/no off, true/on/yes on, UPPERCASE normalised" '
  ( . "$LIB"
    HIMMEL_DOC_FRESHNESS=0     df_worker_active advise   && exit 1
    HIMMEL_DOC_FRESHNESS=false df_worker_active advise   && exit 1
    HIMMEL_DOC_FRESHNESS=no    df_worker_active advise   && exit 1
    HIMMEL_DOC_FRESHNESS=true  df_worker_active advise   || exit 1
    HIMMEL_DOC_FRESHNESS=on    df_worker_active advise   || exit 1
    HIMMEL_DOC_FRESHNESS=yes   df_worker_active morning  || exit 1
    HIMMEL_DOC_FRESHNESS=ALL   df_worker_active morning  || exit 1
    HIMMEL_DOC_FRESHNESS=OFF   df_worker_active advise   && exit 1
    exit 0 )
'

if [ "$_fail" -eq 0 ]; then echo "OK: all cases passed"; exit 0; else echo "FAIL: $_fail case(s)"; exit 1; fi
