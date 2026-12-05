#!/usr/bin/env bash
# selector: tree-scan
# Suite for scripts/docs/check-llms-links.sh.
#
# Every case builds a throwaway git repo and points the script at it through
# CLAUDE_PROJECT_DIR, which is how repo_root() resolves ROOT. That makes each
# invariant testable in isolation — including the two that cannot be exercised
# against the real tree without committing a violation: an untracked link and a
# link into a PRIVATE_PATHS carve-out.
#
# The carve-out lists are supplied by a stub scripts/lib/public-clone-paths.sh
# inside the fixture repo, so the suite asserts the PUBLIC-PROJECTION behaviour
# rather than whichever tokens the real lib happens to carry today. Its absence
# is a case too: that is the public clone, where tracked-ness is the whole test.
#
# Platform guard (posix-bash): pure POSIX bash 3.2+ plus git/mktemp.
#
# Usage: bash scripts/docs/test-check-llms-links.sh
# Exit:  0 = every case passed, 1 = at least one failed (all are reported).
# shellcheck disable=SC2016
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/check-llms-links.sh"

# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HERE/../lib/fixture-tempdir.sh"

FIXTURE_LIST=$(mktemp "${TMPDIR:-/tmp}/himmel-fixture-list.XXXXXX") || exit 1
_d=''
trap 'while IFS= read -r _d; do [ -n "$_d" ] && rm -rf "$_d"; done <"$FIXTURE_LIST"; rm -f "$FIXTURE_LIST"' EXIT
tracked_fixture_dir() {
    local d
    d=$(fixture_mktemp_dir) || return 1
    printf '%s\n' "$d" >>"$FIXTURE_LIST"
    printf '%s\n' "$d"
}

pass=0
fail=0

ok() { pass=$((pass + 1)); }
bad() { echo "FAIL: $*" >&2; fail=$((fail + 1)); }

setup_repo() {
  R=$(tracked_fixture_dir) || return 1
  git -C "$R" init -q
  git -C "$R" config user.email t@t
  git -C "$R" config user.name t
  mkdir -p "$R/docs/setup"
  echo 'real' > "$R/docs/configuration.md"
  echo 'real' > "$R/docs/setup/updating.md"
  git -C "$R" add docs/configuration.md docs/setup/updating.md
  git -C "$R" commit -q -m init
}

run_check() {
  RC=0
  OUT=$(CLAUDE_PROJECT_DIR="$R" HIMMEL_PUBLIC_REMOTE=fixture-org/Himmel \
    bash "$SCRIPT" "$1" 2>&1) || RC=$?
}

expect() {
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

expect_silent_about() {
  case "$OUT" in
    *"$1"*)
      bad "$2: output should not mention '$1'"
      printf '%s\n' "$OUT" | sed 's/^/    /' >&2
      ;;
    *) ok ;;
  esac
}

stub_carve_outs() {
  mkdir -p "$R/scripts/lib"
  cat > "$R/scripts/lib/public-clone-paths.sh" <<'STUB'
PRIVATE_PATHS="docs/secret-runbook.md handovers"
DETECTOR_DROP="docs/specs/"
STUB
}

setup_repo || exit 1
printf 'himmel router\n\n- [config](docs/configuration.md)\n' > "$R/llms.txt"
run_check llms.txt
expect 0 "green: a tracked link and a doc inside budget"
expect_says "budget 3/60 lines" "green: budget is reported for llms.txt"

setup_repo || exit 1
i=0
: > "$R/docs/setup/install.md"
while [ "$i" -lt 200 ]; do
  echo "line $i with several ordinary words in it" >> "$R/docs/setup/install.md"
  i=$((i + 1))
done
run_check docs/setup/install.md
expect 0 "budget: skipped for a non-llms.txt basename"
expect_says "budget n/a (not llms.txt)" "budget: says it skipped"

setup_repo || exit 1
printf '[cfg](../configuration.md) and [upd](updating.md)\n' > "$R/docs/setup/migrating.md"
run_check docs/setup/migrating.md
expect 0 "links: resolve relative to the DOCUMENT, not the repo root"

setup_repo || exit 1
printf '[channels](docs/setup/updating.md#release-channels)\n' > "$R/llms.txt"
run_check llms.txt
expect 0 "links: an anchor fragment is stripped before the existence test"

setup_repo || exit 1
printf '[gh](https://example.invalid/x) [m](mailto:a@b.invalid) [a](#top)\n' > "$R/llms.txt"
run_check llms.txt
expect 0 "links: absolute URLs, mailto and bare anchors are skipped"

setup_repo || exit 1
i=0
: > "$R/llms.txt"
while [ "$i" -lt 61 ]; do
  echo "x" >> "$R/llms.txt"
  i=$((i + 1))
done
run_check llms.txt
expect 1 "RED budget: 61 lines exceeds the 60-line cap"
expect_says "budget: 61 lines exceeds 60" "RED budget: names the line overrun"

setup_repo || exit 1
: > "$R/llms.txt"
i=0
while [ "$i" -lt 43 ]; do
  echo "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi" >> "$R/llms.txt"
  i=$((i + 1))
done
run_check llms.txt
expect 1 "RED budget: 602 words exceeds the 600-word cap while inside the line cap"
expect_says "words exceeds 600" "RED budget: names the word overrun"

setup_repo || exit 1
printf 'see handovers/yotamleo/notes.md\n' > "$R/llms.txt"
run_check llms.txt
expect 1 "RED forbidden: a handovers/ state path"
expect_says "forbidden (handover state path)" "RED forbidden: names the handover class"

setup_repo || exit 1
printf '[enf](docs/internals/enforcement.md)\n' > "$R/llms.txt"
run_check llms.txt
expect 1 "RED forbidden: a docs/internals/ link"
expect_says "forbidden (internal docs link)" "RED forbidden: names the internals class"

setup_repo || exit 1
printf '[gotchas](../internals/environment-gotchas.md)\n' > "$R/docs/setup/install.md"
run_check docs/setup/install.md
expect 1 "RED forbidden: a ../internals/ link from docs/setup/"
expect_says "forbidden (internal docs link)" "RED forbidden: names the class after resolution"

setup_repo || exit 1
git -C "$R" remote add origin https://github.com/fixture-org/widget-private.git
printf 'clone widget-private, then run the installer\n' > "$R/llms.txt"
run_check llms.txt
expect 1 "RED forbidden: the private remote's repo name appears in the doc"
expect_says "forbidden (private repo name)" "RED forbidden: names the private-repo class"
expect_silent_about "widget-private" "RED forbidden: the report does not repeat the leak"

setup_repo || exit 1
git -C "$R" remote add origin https://github.com/fixture-org/Widget-Private.git
printf 'clone widget-private, then run the installer\n' > "$R/llms.txt"
run_check llms.txt
expect 1 "RED forbidden: the private name matches case-insensitively"

setup_repo || exit 1
git -C "$R" remote add origin https://github.com/fixture-org/Himmel.git
printf 'himmel is a harness for Claude Code\n' > "$R/llms.txt"
run_check llms.txt
expect 0 "forbidden: the class is skipped when origin already is the public remote"

setup_repo || exit 1
printf 'himmel is a harness for Claude Code\n' > "$R/llms.txt"
run_check llms.txt
expect 0 "forbidden: no origin remote means no private name to check"

setup_repo || exit 1
printf 'clone it to /home/fixture/code/himmel\n' > "$R/llms.txt"
run_check llms.txt
expect 1 "RED forbidden: an absolute operator-personal home path"
expect_says "forbidden (absolute home path)" "RED forbidden: names the home-path class"

setup_repo || exit 1
printf 'macOS: /Users/fixture/himmel and Windows: C:\\Users\\fixture\\himmel\n' > "$R/llms.txt"
run_check llms.txt
expect 1 "RED forbidden: /Users/ and C:\\Users\\ home paths"

setup_repo || exit 1
printf '[ghost](docs/never-written.md)\n' > "$R/llms.txt"
run_check llms.txt
expect 1 "RED link: target is not tracked at HEAD"
expect_says "is not tracked at HEAD" "RED link: names untracked-ness"

setup_repo || exit 1
printf '[cfg](../../docs/configuration.md)\n' > "$R/llms.txt"
run_check llms.txt
expect 1 "RED link: traversal above the repository root is not clamped into a pass"
expect_says "traverses above the repository root" "RED link: names the traversal"

setup_repo || exit 1
printf '[cfg](../../../configuration.md)\n' > "$R/docs/setup/migrating.md"
run_check docs/setup/migrating.md
expect 1 "RED link: traversal above root from a nested document"

setup_repo || exit 1
echo 'untracked' > "$R/docs/scratch.md"
printf '[scratch](docs/scratch.md)\n' > "$R/llms.txt"
run_check llms.txt
expect 1 "RED link: exists on disk but is untracked — existence is not the test"

setup_repo || exit 1
stub_carve_outs
echo 'private' > "$R/docs/secret-runbook.md"
git -C "$R" add docs/secret-runbook.md scripts/lib/public-clone-paths.sh
git -C "$R" commit -q -m private
printf '[runbook](docs/secret-runbook.md)\n' > "$R/llms.txt"
run_check llms.txt
expect 1 "RED link: tracked, but carved out by PRIVATE_PATHS"
expect_says "targets a PRIVATE_PATHS entry" "RED link: names the PRIVATE_PATHS carve-out"

setup_repo || exit 1
stub_carve_outs
mkdir -p "$R/docs/specs"
echo 'spec' > "$R/docs/specs/plan.md"
git -C "$R" add docs/specs/plan.md scripts/lib/public-clone-paths.sh
git -C "$R" commit -q -m specs
printf '[plan](docs/specs/plan.md)\n' > "$R/llms.txt"
run_check llms.txt
expect 1 "RED link: tracked, but dropped by DETECTOR_DROP"
expect_says "targets a DETECTOR_DROP path" "RED link: names the DETECTOR_DROP drop"

setup_repo || exit 1
stub_carve_outs
mkdir -p "$R/docs/specs"
echo 'spec' > "$R/docs/specs/plan.md"
git -C "$R" add docs/specs/plan.md scripts/lib/public-clone-paths.sh
git -C "$R" commit -q -m specs-dir
printf '[specs](docs/specs)\n' > "$R/llms.txt"
run_check llms.txt
expect 1 "a link to the bare carved-out directory is rejected"
expect_says "targets a DETECTOR_DROP path" "names the DETECTOR_DROP class for the bare directory"

setup_repo || exit 1
stub_carve_outs
echo 'sibling' > "$R/docs/specs-other.md"
git -C "$R" add docs/specs-other.md scripts/lib/public-clone-paths.sh
git -C "$R" commit -q -m specs-sibling
printf '[other](docs/specs-other.md)\n' > "$R/llms.txt"
run_check llms.txt
expect 0 "a sibling path sharing the carved-out directory's name prefix is still accepted"

setup_repo || exit 1
stub_carve_outs
echo 'public' > "$R/docs/handovers-explained.md"
git -C "$R" add docs/handovers-explained.md scripts/lib/public-clone-paths.sh
git -C "$R" commit -q -m anchor
printf '[hx](docs/handovers-explained.md)\n' > "$R/llms.txt"
run_check llms.txt
expect 0 "carve-outs: membership is anchored, not a bare prefix match"

setup_repo || exit 1
printf '[config](docs/configuration.md)\n' > "$R/llms.txt"
run_check llms.txt
expect 0 "carve-outs: absent lib degrades to tracked-ness alone"
expect_says "carve-outs from none (public clone" "carve-outs: says the lib was absent"

setup_repo || exit 1
stub_carve_outs
git -C "$R" add scripts/lib/public-clone-paths.sh
git -C "$R" commit -q -m lib
printf '[config](docs/configuration.md)\n' > "$R/llms.txt"
run_check llms.txt
expect_says "carve-outs from scripts/lib/public-clone-paths.sh" "carve-outs: names the lib when present"

setup_repo || exit 1
run_check does-not-exist.txt
expect 1 "misuse: a missing target file is an error, not a pass"
expect_says "no such file" "misuse: names the missing file"

setup_repo || exit 1
printf 'handovers/x.md\n[ghost](docs/never-written.md)\n' > "$R/llms.txt"
run_check llms.txt
expect 1 "reporting: multiple violations in one file"
expect_says "forbidden (handover state path)" "reporting: first violation printed"
expect_says "is not tracked at HEAD" "reporting: second violation printed too"

stub_code() {
  mkdir -p "$R/scripts/himmelctl" "$R/marketplace/plugins/ops/commands"
  printf "case 'install':\ncase 'scope':\n# --scope --fix\nHIMMEL_UPDATE_CHANNEL=stable\n" > "$R/scripts/himmelctl/bin.js"
  echo 'doctor' > "$R/marketplace/plugins/ops/commands/doctor.md"
  git -C "$R" add scripts marketplace
  git -C "$R" commit -q -m code
}

named_llms() {
  printf '%s\n' \
    'Run `node himmel/scripts/himmelctl/bin.js install --scope user`, then `himmelctl scope set`.' \
    'Use `/ops:doctor --fix`; channel from `HIMMEL_UPDATE_CHANNEL`; code in `scripts/himmelctl/bin.js`.' \
    > "$R/llms.txt"
}

setup_repo || exit 1
stub_code
named_llms
run_check llms.txt
expect 0 "named things: flags, verbs, env var, slash command and path that exist pass"

setup_repo || exit 1
stub_code
named_llms
printf 'Pass `--no-such-flag` too.\n' >> "$R/llms.txt"
run_check llms.txt
expect 1 "RED named things: an unknown flag"
expect_says "flag '--no-such-flag'" "RED named things: names the flag"

setup_repo || exit 1
stub_code
named_llms
printf 'Then `himmelctl vanish`.\n' >> "$R/llms.txt"
run_check llms.txt
expect 1 "RED named things: an unknown himmelctl verb"
expect_says "verb 'vanish'" "RED named things: names the verb"

setup_repo || exit 1
stub_code
named_llms
printf 'Set `HIMMEL_NO_SUCH_VAR`.\n' >> "$R/llms.txt"
run_check llms.txt
expect 1 "RED named things: an unknown env var"
expect_says "env var 'HIMMEL_NO_SUCH_VAR'" "RED named things: names the env var"

setup_repo || exit 1
stub_code
named_llms
printf 'Run `/ops:ghost`.\n' >> "$R/llms.txt"
run_check llms.txt
expect 1 "RED named things: an unknown slash command"

setup_repo || exit 1
stub_code
named_llms
printf 'Run `/wrong:doctor`.\n' >> "$R/llms.txt"
run_check llms.txt
expect 1 "RED named things: a real command under the wrong plugin namespace"

setup_repo || exit 1
stub_code
named_llms
printf 'Read `scripts/missing/gone.sh`.\n' >> "$R/llms.txt"
run_check llms.txt
expect 1 "RED named things: a repo path that is not tracked"
expect_says "repo path 'scripts/missing/gone.sh'" "RED named things: names the path"

setup_repo || exit 1
stub_code
named_llms
printf 'Read `gone.mjs`.\n' >> "$R/llms.txt"
run_check llms.txt
expect 1 "RED named things: a bare file name with no tracked match"

setup_repo || exit 1
stub_code
printf 'Pass `--no-such-flag` and `scripts/missing/gone.sh`.\n' > "$R/docs/setup/install.md"
run_check docs/setup/install.md
expect 0 "named things: skipped for a non-llms.txt basename"

REAL_ROOT=$(cd "$HERE/../.." && pwd)
for needle in 'himmelctl ui' 'docs/ui.md' 'board.mjs' 'tracker.py'; do
  if grep -Fq -- "$needle" "$REAL_ROOT/llms.txt"; then ok; else bad "real llms.txt does not name: $needle"; fi
done
if [ -f "$REAL_ROOT/docs/ui.md" ]; then
  page_ids=$(grep '^  { id:' "$REAL_ROOT/scripts/config-ui/public/nav.js" | grep -o 'id: "[^"]*"' | sed 's/id: "\(.*\)"/\1/')
  if [ -n "$page_ids" ]; then ok; else bad "no page ids read from config-ui nav.js (extraction drifted)"; fi
  for page in $page_ids; do
    if grep -Fq -- "#/$page" "$REAL_ROOT/docs/ui.md" ||
       { [ "$page" = fleet ] && grep -Fq -- '/agui/' "$REAL_ROOT/docs/ui.md"; }; then ok; else bad "docs/ui.md does not describe page: $page"; fi
  done
else
  bad "docs/ui.md is missing"
fi

RC=0
OUT=$(bash "$SCRIPT" 2>&1) || RC=$?
expect 0 "real llms.txt: budget, links, flags, verbs, env vars and paths all hold"

if grep -Fq -- '(docs/README.md)' "$REAL_ROOT/llms.txt"; then ok; else bad "real llms.txt does not link docs/README.md"; fi
if docs_pages=$(git -C "$REAL_ROOT" ls-files ':(glob)docs/*.md') && [ -n "$docs_pages" ]; then ok; else bad "no top-level docs pages enumerated (git ls-files failed or empty)"; fi
for page in $docs_pages; do
  base=${page#docs/}
  [ "$base" = README.md ] && continue
  if grep -Fq -- "($base)" "$REAL_ROOT/docs/README.md" || grep -Fq -- "(./$base)" "$REAL_ROOT/docs/README.md"; then ok; else bad "docs/README.md does not link top-level page: $base"; fi
done

echo "test-check-llms-links: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
