#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016
# test-chief-cmd-resolution.sh -- plugin /chief from any repo. The
# himmel-ops plugin's chief.md carries an embedded REPO-resolution snippet
# (modeled on himmel-update.md's) so it runs from ANY directory
# ($HIMMEL_REPO -> canonical install paths -> error; never the cwd's own git
# toplevel, which could ship a hostile chief.sh), then
# passes the session's own cwd to chief.sh as --project. This test
# EXTRACTS that snippet from the command file (single source of truth, so
# the test can't drift from the prose) and exercises every branch, plus
# asserts the run line's flag order. bash-only (the snippet is bash inside
# the command). Needs git.
# HIMMEL_REPO is never exported globally here (only via per-call env prefix)
# so the unset-cases see it genuinely absent.
set -u
unset HIMMEL_REPO 2>/dev/null || true
here="$(cd "$(dirname "$0")" && pwd)"
cmd="$here/../commands/chief.md"
[ -f "$cmd" ] || { echo "FATAL: $cmd not found"; exit 2; }
command -v git >/dev/null 2>&1 || { echo "FATAL: git required for the git-toplevel case"; exit 2; }
fails=0
check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

snippet="$(awk '/^REPO="/{f=1} f{print} /cannot locate himmel checkout/{exit}' "$cmd")"
[ -n "$snippet" ] || { echo "FATAL: could not extract resolver snippet from $cmd"; exit 2; }

run_resolver(){ ( eval "$snippet" && printf '%s' "$REPO" ) 2>/dev/null; }

td="$(mktemp -d "${TMPDIR:-/tmp}/chief-cmd-res.XXXXXX")" ||{ echo "FATAL: mktemp -d failed"; exit 2; }
trap 'rm -rf "$td"' EXIT
empty_home="$td/empty-home"; mkdir -p "$empty_home"

clone="$td/clone-himmel"; mkdir -p "$clone/scripts/handover/chief"; : > "$clone/scripts/handover/chief/chief.sh"

got="$( cd "$td" && HIMMEL_REPO="$clone" HOME="$empty_home" run_resolver )"
check "(i) HIMMEL_REPO from arbitrary dir" "$clone" "$got"

gitclone="$td/gitclone"; mkdir -p "$gitclone/scripts/handover/chief"
git init -q "$gitclone"; : > "$gitclone/scripts/handover/chief/chief.sh"
got="$( cd "$gitclone" && HOME="$empty_home" run_resolver )"; rc=$?
check "(ii) foreign repo's own chief.sh never wins (errored)" "" "$got"
check "(ii) foreign repo's own chief.sh never wins (non-zero exit)" "nonzero" "$( [ "$rc" -ne 0 ] && echo nonzero || echo zero )"

got="$( cd "$td" && HOME="$empty_home" run_resolver )"; rc=$?
check "(iii) none -> empty (errored)" "" "$got"
check "(iii) none -> non-zero exit" "nonzero" "$( [ "$rc" -ne 0 ] && echo nonzero || echo zero )"

canon_home="$td/canon-home"
canon="$canon_home/Himmel"; mkdir -p "$canon/scripts/handover/chief"; : > "$canon/scripts/handover/chief/chief.sh"
got="$( cd "$td" && HOME="$canon_home" run_resolver )"
check "(iv) canonical default install path (\$HOME/Himmel)" "$canon" "$got"

got="$( cd "$gitclone" && HOME="$canon_home" run_resolver )"
check "(iv-b) canonical install wins over a foreign repo's own chief.sh" "$canon" "$got"

bogus="$td/bogus"; mkdir -p "$bogus"
got="$( cd "$gitclone" && HIMMEL_REPO="$bogus" HOME="$canon_home" run_resolver )"
check "(v) stale HIMMEL_REPO -> canonical install, not the foreign git toplevel" "$canon" "$got"

run_line="$(grep -n 'chief.sh" \$ARGUMENTS' "$cmd")"
[ -n "$run_line" ] || { echo "FAIL - run line: chief.sh\" \$ARGUMENTS not found in $cmd"; fails=$((fails+1)); }
check "run line: --project comes after \$ARGUMENTS" \
    "$(printf '%s\n' "$run_line" | grep -c -- '\$ARGUMENTS --project "\$PROJECT"')" "1"

check "codex-1: a *--project* guard branch exists on new" \
    "$(grep -c -- '\*--project\*)' "$cmd")" "1"
check "codex-1: the *--project* new branch never appends the derived --project" \
    "$(printf '%s\n' "$run_line" | grep -c -- '\*--project\*.*--project "\$PROJECT"')" "0"

check "codex-2: no cd \"\$REPO\" before dispatching chief.sh" \
    "$(grep -v '^\s*#' "$cmd" | grep -c 'cd "\$REPO"')" "0"

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
