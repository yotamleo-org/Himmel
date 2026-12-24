#!/usr/bin/env bash
# shellcheck disable=SC2034  # GEN/R used inside eval'd test body strings
# shellcheck disable=SC2016  # single-quoted test bodies intentionally contain $
# shellcheck disable=SC2317,SC2329  # fixture fns called via eval inside run_test
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
GEN="${GEN_CHANGELOG_UNDER_TEST:-$HERE/gen-changelog.sh}"
# shellcheck disable=SC1091
. "$HERE/lib/fixture-tempdir.sh"

new_repo() {
  R=$(fixture_mktemp_dir) || return 1
  git -C "$R" init -q
  git -C "$R" config user.email t@t
  git -C "$R" config user.name t
}

commit() {
  git -C "$R" commit -q --allow-empty -m "$1" || exit 1
}

TK=HIMM; TK="${TK}EL"
_failures=0
run_test() {
  local name="$1" body="$2" rc=0 errd errf
  errd=$(fixture_mktemp_dir) || { printf '  FAIL  %s (no temp dir)\n' "$name"; _failures=$((_failures + 1)); return 0; }
  errf="$errd/err"
  ( eval "$body" ) 2>"$errf" || rc=$?
  if [ "$rc" -eq 0 ]; then
    printf '  PASS  %s\n' "$name"
  else
    printf '  FAIL  %s (subshell rc=%s)\n' "$name" "$rc"
    sed -n '1,20s/^/        stderr: /p' "$errf"
    _failures=$((_failures + 1))
  fi
  rm -rf -- "$errd"
}

run_test "a scoped feat reads as a bold headline under its area, with no commit prefix" '
  new_repo && commit "feat(config-ui): [$TK-1] the run page shows a live board (#12)" && cd "$R" || exit 1
  bash "$GEN" || exit 1
  grep -qx "### Added" CHANGELOG.md &&
  grep -qx "#### Config UI" CHANGELOG.md &&
  grep -qxF -- "- **The run page shows a live board**" CHANGELOG.md &&
  ! grep -q "feat(" CHANGELOG.md
'

run_test "areas group in alphabetical order, newest commit first inside an area" '
  new_repo && commit "feat(jira): older jira thing" && commit "feat(telegram): telegram thing" &&
  commit "feat(jira): newer jira thing" && cd "$R" || exit 1
  bash "$GEN" || exit 1
  grep -nE "^(#### |- )" CHANGELOG.md | sed -E "s/^[0-9]+://" > got.txt
  printf "%s\n" "#### Jira" "- **Newer jira thing**" "- **Older jira thing**" "#### Telegram" "- **Telegram thing**" > want.txt
  diff want.txt got.txt
'

run_test "a User summary in the commit body becomes a one or two sentence summary" '
  new_repo && cd "$R" || exit 1
  git commit -q --allow-empty -m "feat(jira): jira create needs no Sector by default" -m "## User summary

Jira create now works on a site with no Sector field. Nothing to configure. A third sentence is dropped.

## Why

internal detail" || exit 1
  bash "$GEN" || exit 1
  grep -qxF -- "- **Jira create needs no Sector by default** — Jira create now works on a site with no Sector field. Nothing to configure." CHANGELOG.md &&
  ! grep -q "third sentence" CHANGELOG.md && ! grep -q "internal detail" CHANGELOG.md
'

run_test "a summary that carries jargon is dropped and the clean headline stays" '
  new_repo && cd "$R" || exit 1
  git commit -q --allow-empty -m "feat(jira): jira create needs no Sector" -m "## User summary

Run scripts/jira/create.sh --no-sector to skip it." || exit 1
  bash "$GEN" || exit 1
  grep -qxF -- "- **Jira create needs no Sector**" CHANGELOG.md && ! grep -q "create.sh" CHANGELOG.md
'

run_test "a user-facing headline with a script path, flag, hook name or ticket id moves to Under the hood" '
  new_repo && cd "$R" || exit 1
  commit "feat(jira): scripts/jira/create.sh accepts a new flag"
  commit "fix(jira): create takes --no-sector"
  commit "fix(telegram): guard-send-file denies a path outside the bus"
  commit "fix(telegram): a stray $TK-123 label is gone"
  commit "fix(telegram): the stop verb only obeys its owner"
  bash "$GEN" || exit 1
  sed -n "/^### Fixed/,/^### Under the hood/p" CHANGELOG.md > fixed.txt
  grep -qF "The stop verb only obeys its owner" fixed.txt &&
  ! grep -qE "create.sh|--no-sector|guard-send-file" CHANGELOG.md &&
  ! grep -q "^### Added" CHANGELOG.md &&
  grep -qx "### Under the hood" CHANGELOG.md
'

run_test "internal scopes and chore/docs/test types fold into counted Under the hood lines, never a raw subject" '
  new_repo && cd "$R" || exit 1
  for n in $(seq 1 20); do commit "fix(hooks): the config guard denies path $n"; done
  commit "feat(ci): cancel superseded runs"
  commit "chore(deps): bump a pin"
  commit "docs(setup): reword a page"
  commit "feat(telegram): users can mute a chat"
  bash "$GEN" || exit 1
  sed -n "/^### Under the hood/,\$p" CHANGELOG.md > hood.txt
  grep -qxF -- "- Hooks: 20 changes" hood.txt &&
  grep -qxF -- "- Everything else: 3 changes across 3 areas" hood.txt &&
  ! grep -qE "config guard|cancel superseded|bump a pin|reword" CHANGELOG.md &&
  grep -qF "Users can mute a chat" CHANGELOG.md
'

run_test "a jargon headline takes its plain first sentence from the User summary" '
  new_repo && cd "$R" || exit 1
  git commit -q --allow-empty -m "fix(doctor): C80 batch the status-drift pass" -m "## User summary

The doctor now finishes its status check in seconds on a large backlog. Nothing to configure." || exit 1
  bash "$GEN" || exit 1
  grep -qxF -- "- **The doctor now finishes its status check in seconds on a large backlog** — Nothing to configure." CHANGELOG.md &&
  ! grep -q "C80" CHANGELOG.md
'

run_test "an unscoped feat or fix with jargon folds into Under the hood, a clean one stays" '
  new_repo && cd "$R" || exit 1
  commit "feat: tick.sh reports a new field"
  commit "fix: shiny repair"
  bash "$GEN" || exit 1
  ! grep -q "tick.sh" CHANGELOG.md && grep -qxF -- "- shiny repair" CHANGELOG.md &&
  grep -qxF -- "- Everything else: 1 change across 1 area" CHANGELOG.md
'

run_test "an unscoped feat, fix or untyped subject keeps its heading, an unscoped chore goes under the hood" '
  new_repo && cd "$R" || exit 1
  commit "feat: shiny thing"
  commit "fix: shiny repair"
  commit "chore: scaffold"
  commit "random no-type subject"
  bash "$GEN" || exit 1
  printf "%s\n" "### Added" "- shiny thing" "" "### Fixed" "- shiny repair" "" "### Other" "- random no-type subject" "" "### Under the hood" "" "Internal work and changes too technical to describe here; the git log has the per-commit record." "" "- Everything else: 1 change across 1 area" > want.txt
  sed -n "/^### Added/,\$p" CHANGELOG.md | diff want.txt -
'

run_test "an unscoped docs, refactor, test, ci or Dependabot subject goes under the hood, never a raw subject" '
  new_repo && cd "$R" || exit 1
  commit "docs: reword a page"
  commit "refactor: move a helper"
  commit "test: cover a case"
  commit "ci: pin the image"
  commit "chore(deps):: Bump av from 18.0.0 to 18.1.0 in /tools"
  commit "feat(jira): a clean thing"
  bash "$GEN" || exit 1
  ! grep -qE "reword|move a helper|cover a case|pin the image|Bump av" CHANGELOG.md &&
  ! grep -q "^### Changed" CHANGELOG.md && ! grep -q "^### Other" CHANGELOG.md &&
  grep -qxF -- "- Everything else: 5 changes across 5 areas" CHANGELOG.md
'

run_test "a plain non-conventional subject stays under Other, a jargon one goes under the hood" '
  new_repo && cd "$R" || exit 1
  commit "Revert the pre-push change for tick.sh"
  commit "random no-type subject"
  bash "$GEN" || exit 1
  ! grep -q "tick.sh" CHANGELOG.md && grep -qxF -- "- random no-type subject" CHANGELOG.md &&
  grep -qxF -- "- Everything else: 1 change across 1 area" CHANGELOG.md
'

run_test "a hook event or hook file name in a headline moves to Under the hood" '
  new_repo && cd "$R" || exit 1
  commit "fix(doctor): the pre-commit check reports a stale lock"
  commit "fix(doctor): PreToolUse checks no longer double count"
  commit "feat(setup): SessionStart prints the next step"
  commit "fix(setup): a fresh install says what to do next"
  bash "$GEN" || exit 1
  ! grep -qiE "pre-commit|pretooluse|sessionstart" CHANGELOG.md &&
  grep -qF "A fresh install says what to do next" CHANGELOG.md
'

run_test "a breaking-change subject with a bang keeps its scope: an internal scope goes under the hood, a user scope stays" '
  new_repo && cd "$R" || exit 1
  commit "feat(ci)!: change runner defaults"
  commit "feat(jira)!: create asks for a Sector"
  bash "$GEN" || exit 1
  ! grep -q "runner defaults" CHANGELOG.md &&
  grep -qxF -- "- **Create asks for a Sector**" CHANGELOG.md &&
  grep -qxF -- "#### Jira" CHANGELOG.md
'

run_test "an unscoped subject naming a PR number mid-text never reaches a user section" '
  new_repo && cd "$R" || exit 1
  commit "fix: restore behavior from #123 after the update"
  bash "$GEN" || exit 1
  ! grep -q "#123" CHANGELOG.md &&
  grep -qxF -- "- Everything else: 1 change across 1 area" CHANGELOG.md
'

run_test "no Under the hood heading when there is nothing internal" '
  new_repo && commit "feat(jira): a clean thing" && cd "$R" || exit 1
  bash "$GEN" || exit 1
  ! grep -q "Under the hood" CHANGELOG.md
'

run_test "output is deterministic and --check agrees with it" '
  new_repo && commit "feat(jira): one" && commit "fix(hooks): two" && cd "$R" || exit 1
  bash "$GEN" && cp CHANGELOG.md a && bash "$GEN" && diff -q a CHANGELOG.md &&
  [ "$(bash "$GEN" --check)" = "OK gen-changelog: CHANGELOG.md is current" ]
'

run_test "a ticket key and a PR number never reach a user-facing bullet or its summary" '
  new_repo && cd "$R" || exit 1
  git commit -q --allow-empty -m "feat(jira): [$TK-9] add a thing (#4)" -m "## User summary

Adds a thing for $TK-9 users (#4)." || exit 1
  bash "$GEN" || exit 1
  ! grep -qE "$TK|#4" CHANGELOG.md && grep -qF "**Add a thing**" CHANGELOG.md
'

run_test "every bullet of a real-shape range has no jargon" '
  new_repo && cd "$R" || exit 1
  commit "feat(config-ui): the run page shows a live board"
  commit "feat(graphify): ask why and how questions and get rationale first"
  commit "fix(jira): jira create no longer breaks without a Sector field"
  commit "fix(hooks): block-unresolved-cr-merge requires the GO file"
  commit "feat(lanes): scripts/lanes/resolve.mjs --class-table prints the table"
  commit "feat: adapter registry accepts a first-party repo"
  commit "docs: humanizer pass over docs/setup/vms.md (B6)"
  commit "refactor: the last hook callers use the shared primitives library (slice 16)"
  commit "chore(deps):: Bump av from 18.0.0 to 18.1.0 in /tools"
  commit "ci: size CI_MAX_SHARDS from a clean baseline"
  commit "chore: scaffold"
  commit "Revert the pre-push change for tick.sh"
  bash "$GEN" || exit 1
  sed -n "/^### Added/,/^### Under the hood/p" CHANGELOG.md | grep "^- " > bullets.txt
  [ -s bullets.txt ] &&
  ! grep -qiE "scripts/|docs/|\.sh|\.mjs|(^|[ (])--[a-z]|guard-|block-|hooks?([^a-z]|$)|[A-Za-z]+-[0-9]+|#[0-9]+|slice|[A-Z]+_[A-Z]+|pre-push|bump|\(b[0-9]\)|^- (\*\*)?(feat|fix|chore|docs|refactor|test|ci)" bullets.txt
'

if [ "$_failures" -ne 0 ]; then
  printf '%s test(s) failed\n' "$_failures" >&2
  exit 1
fi
echo "all passed"
