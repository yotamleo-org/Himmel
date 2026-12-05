#!/usr/bin/env bash
# selector: tree-scan
# shellcheck disable=SC2016,SC2088 # literal backticks, $ and ~ inside single quotes are the fixture text
# Suite for scripts/docs/check-diagram-paths.sh.
#
# GREEN is the real pages: docs/architecture.md and docs/system-design.md must
# pass against this checkout. RED is a copy of a real page with one fault
# planted in a diagram (a path that does not exist, a bare file name, a
# diagram-free page) or a throwaway fixture repo, so the check is shown to fail
# for the reason it claims and not for an unrelated one.
#
# Platform guard (posix-bash): pure POSIX bash 3.2+ plus git/mktemp/awk.
#
# Usage: bash scripts/docs/test-check-diagram-paths.sh
# Exit:  0 = every case passed, 1 = at least one failed (all are reported).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/check-diagram-paths.sh"
REPO="$(cd "$HERE/../.." && pwd)"

# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HERE/../lib/fixture-tempdir.sh"

D=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$D"' EXIT

pass=0
fail=0

ok() { pass=$((pass + 1)); }
bad() { echo "FAIL: $*" >&2; fail=$((fail + 1)); }

run_check() {
  RC=0
  root=$1
  shift
  OUT=$(CLAUDE_PROJECT_DIR="$root" bash "$SCRIPT" "$@" 2>&1) || RC=$?
}

expect_rc() {
  if [ "$RC" -eq "$1" ]; then
    ok
  else
    bad "$2: expected rc=$1, got rc=$RC"
    printf '%s\n' "$OUT" | sed 's/^/    /' >&2
  fi
}

expect_says() {
  case "$OUT" in
    *"$1"*) ok ;;
    *)
      bad "$2: output does not mention '$1'"
      printf '%s\n' "$OUT" | sed 's/^/    /' >&2
      ;;
  esac
}

run_check "$REPO" docs/architecture.md docs/system-design.md
expect_rc 0 "GREEN real pages"
expect_says "docs/architecture.md: 5 diagram(s)" "GREEN counts architecture diagrams"
expect_says "docs/system-design.md:" "GREEN checks system-design"

run_check "$REPO"
expect_rc 0 "GREEN default page set"

cp "$REPO/docs/architecture.md" "$D/planted.md" || exit 1
cat >> "$D/planted.md" <<'PLANT'

```mermaid
flowchart TD
    A["scripts/hooks/this-hook-was-never-written.sh<br/>refuses everything"]
```
PLANT
run_check "$REPO" "$D/planted.md"
expect_rc 1 "RED planted missing path"
expect_says "scripts/hooks/this-hook-was-never-written.sh' does not exist" "RED names the planted path"

cp "$REPO/docs/system-design.md" "$D/planted-sd.md" || exit 1
cat >> "$D/planted-sd.md" <<'PLANT'

```mermaid
flowchart TD
    A["marketplace/plugins/himmel-ops/hooks/gone.json"]
```
PLANT
run_check "$REPO" "$D/planted-sd.md"
expect_rc 1 "RED planted missing path in system-design copy"
expect_says "marketplace/plugins/himmel-ops/hooks/gone.json' does not exist" "RED names the system-design plant"

cp "$REPO/docs/architecture.md" "$D/prose.md" || exit 1
printf '\nSee `scripts/hooks/prose-only-mention.sh` for details.\n' >> "$D/prose.md"
run_check "$REPO" "$D/prose.md"
expect_rc 0 "GREEN a prose-only mention is ignored"

F="$D/repo"
mkdir -p "$F/scripts/hooks" "$F/docs"
echo '#!/bin/sh' > "$F/scripts/hooks/real.sh"
echo '{}' > "$F/scripts/hooks/real.json"
echo 'x' > "$F/.pre-commit-config.yaml"

page() {
  {
    printf '# page\n\n```mermaid\nflowchart TD\n    A["%s"]\n```\n' "$2"
  } > "$F/docs/$1.md"
}

page ok-path 'scripts/hooks/real.sh · scripts/hooks/real.json'
run_check "$F" docs/ok-path.md
expect_rc 0 "GREEN fixture existing paths"

page br 'scripts/hooks/real.sh<br/>scripts/hooks/real.json'
run_check "$F" docs/br.md
expect_rc 0 "GREEN <br/> separates tokens"

page br-alt 'scripts/hooks/real.sh<br>scripts/hooks/absent.sh<br />scripts/hooks/real.json'
run_check "$F" docs/br-alt.md
expect_rc 1 "RED <br> and <br /> still separate tokens, so a missing path is seen"
expect_says "scripts/hooks/absent.sh' does not exist" "RED <br> names the path"

page missing 'scripts/hooks/real.sh<br/>scripts/hooks/absent.sh'
run_check "$F" docs/missing.md
expect_rc 1 "RED fixture missing path"
expect_says "scripts/hooks/absent.sh' does not exist" "RED fixture names the path"

page bare 'real.sh<br/>refuses'
run_check "$F" docs/bare.md
expect_rc 1 "RED bare file name"
expect_says "bare file name 'real.sh'" "RED bare name says so"

page bare-glob 'missing*.sh'
run_check "$F" docs/bare-glob.md
expect_rc 1 "RED bare file-name glob is refused, not skipped"

page tick 'see `scripts/hooks/absent.sh` here'
run_check "$F" docs/tick.md
expect_rc 1 "RED a path wrapped in backticks is still checked"
expect_says "scripts/hooks/absent.sh' does not exist" "RED backtick path is named"

page rootfile '.pre-commit-config.yaml'
run_check "$F" docs/rootfile.md
expect_rc 0 "GREEN root-level file resolves"

page unanchored 'hooks/hooks.json'
run_check "$F" docs/unanchored.md
expect_rc 1 "RED path under no repo root"
expect_says "not under a repo root" "RED unanchored says so"

page glob-hit 'scripts/hooks/real*.sh'
run_check "$F" docs/glob-hit.md
expect_rc 0 "GREEN glob with a match"

page glob-miss 'scripts/hooks/nothing*.sh'
run_check "$F" docs/glob-miss.md
expect_rc 1 "RED glob with no match"

page dir-ok 'scripts/hooks/'
run_check "$F" docs/dir-ok.md
expect_rc 0 "GREEN directory resolves"

page external '~/.himmel/runs.jsonl · $HANDOVER_DIR/x.md · <root>/<slug>/a.md · /handover · PreToolUse/PostToolUse'
run_check "$F" docs/external.md
expect_rc 0 "GREEN user-scope, variable, placeholder, slash command and event pair are skipped"

page generated 'scripts/jira/dist/index.js'
run_check "$F" docs/generated.md
expect_rc 0 "GREEN named generated artifact is exempt"

page generated-other 'scripts/jira/dist/other.js'
run_check "$F" docs/generated-other.md
expect_rc 1 "RED only the named artifact is exempt"

printf '# page\n\nNo picture here, only `scripts/hooks/real.sh`.\n' > "$F/docs/nodiagram.md"
run_check "$F" docs/nodiagram.md
expect_rc 1 "RED page with no diagram"
expect_says "no mermaid diagram" "RED no-diagram says so"

run_check "$F" docs/does-not-exist.md
expect_rc 2 "rc=2 for a missing page"

run_check "$F" docs/missing.md docs/ok-path.md
expect_rc 1 "RED one bad page among several"
expect_says "docs/ok-path.md: 1 diagram(s)" "later page is still checked"

echo "test-check-diagram-paths: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
