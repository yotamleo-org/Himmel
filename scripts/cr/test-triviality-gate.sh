#!/usr/bin/env bash
# Smoke test for scripts/cr/triviality-gate.sh.
# The suite is the spec: override > safety > docs-only > one-liner > substantive,
# with empty stdin failing closed. Mirrors scripts/cr/test-lane-classify.sh.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/cr/triviality-gate.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$DIR/triviality-gate.sh"
tmp=$(mktemp -d -t publish.XXXXXX) || exit 1
trap 'rm -rf "$tmp"' EXIT
git init -q --bare -b main "$tmp/origin"
git clone -q "$tmp/origin" "$tmp/work"
cd "$tmp/work" || exit 1
mkdir -p scripts/ci
echo '^scripts/evidence/' > scripts/ci/ci-trust-paths.txt
git add scripts
git -c user.name=fixture -c user.email=fixture commit -qm base
git push -q origin main
fail=0
check() { [ "$1" = "$2" ] || { echo "FAIL: got '$1' want '$2'"; fail=1; }; }
vverdict() { printf '%s' "${1%%$'\t'*}"; }

docs_multi="diff --git a/docs/a.md b/docs/a.md
+docs a line
diff --git a/README.md b/README.md
+readme line"
code_one="diff --git a/src/foo.py b/src/foo.py
@@ -1 +1,2 @@
 existing
+one new line"
code_three="diff --git a/src/foo.py b/src/foo.py
@@ -1 +1,4 @@
 existing
+a
+b
+c"
mixed="diff --git a/docs/a.md b/docs/a.md
+doc line
diff --git a/src/foo.py b/src/foo.py
+code line"
hooks_one="diff --git a/scripts/hooks/foo.sh b/scripts/hooks/foo.sh
+one line"
claude_md="diff --git a/CLAUDE.md b/CLAUDE.md
+text"

check "$(vverdict "$(classify_triviality "$docs_multi")")" trivial
check "$(vverdict "$(classify_triviality "$code_one")")" trivial
check "$(vverdict "$(classify_triviality "$code_three")")" nontrivial

code_one_edited='diff --git a/src/foo.py b/src/foo.py
--- a/src/foo.py
+++ b/src/foo.py
@@ -1,1 +1,1 @@
-old line
+new line'
check "$(vverdict "$(classify_triviality "$code_one_edited")")" trivial

code_two_edited='diff --git a/src/foo.py b/src/foo.py
--- a/src/foo.py
+++ b/src/foo.py
@@ -1,2 +1,2 @@
-old one
-old two
+new one
+new two'
check "$(vverdict "$(classify_triviality "$code_two_edited")")" nontrivial
check "$(vverdict "$(classify_triviality "$mixed")")" nontrivial
check "$(vverdict "$(classify_triviality "$hooks_one")")" nontrivial
check "$(vverdict "$(classify_triviality "$claude_md")")" nontrivial
check "$(vverdict "$(CR_TRIVIALITY_OVERRIDE=full classify_triviality "$docs_multi")")" nontrivial
check "$(vverdict "$(CR_TRIVIALITY_OVERRIDE=trivial classify_triviality "$code_three")")" trivial
check "$(vverdict "$(CR_TRIVIALITY_OVERRIDE=trivial classify_triviality "$hooks_one")")" nontrivial
hermes_one="diff --git a/scripts/hermes/invoke.sh b/scripts/hermes/invoke.sh
+one line"
check "$(vverdict "$(classify_triviality "$hermes_one")")" nontrivial
check "$(vverdict "$(CR_TRIVIALITY_OVERRIDE=trivial classify_triviality "")")" nontrivial
check "$(vverdict "$(CR_TRIVIALITY_OVERRIDE=garbage classify_triviality "$docs_multi" 2>/dev/null)")" trivial

removed_dashes="diff --git a/src/opts.py b/src/opts.py
--- a/src/opts.py
+++ b/src/opts.py
@@ -1,3 +0,0 @@
---opt-alpha
---opt-beta
---opt-gamma"
check "$(vverdict "$(classify_triviality "$removed_dashes")")" nontrivial
added_plus="diff --git a/src/opts.py b/src/opts.py
--- a/src/opts.py
+++ b/src/opts.py
@@ -0,0 +1,3 @@
+++opt-alpha
+++opt-beta
+++opt-gamma"
check "$(vverdict "$(classify_triviality "$added_plus")")" nontrivial
header_not_counted="diff --git a/src/foo.py b/src/foo.py
--- a/src/foo.py
+++ b/src/foo.py
@@ -1,1 +1,2 @@
 existing
+added one"
check "$(vverdict "$(classify_triviality "$header_not_counted")")" trivial
devnull_headers="diff --git a/src/new.py b/src/new.py
new file mode 100644
--- /dev/null
+++ b/src/new.py
@@ -0,0 +1,2 @@
+first
+second"
check "$(vverdict "$(classify_triviality "$devnull_headers")")" trivial

cr_one="diff --git a/scripts/cr/critic-panel.sh b/scripts/cr/critic-panel.sh
+one line"
check "$(classify_triviality "$cr_one")" "$(printf 'nontrivial\tsafety-path')"
lanes_one="diff --git a/scripts/lanes/lanes.json b/scripts/lanes/lanes.json
+one line"
check "$(classify_triviality "$lanes_one")" "$(printf 'nontrivial\tsafety-path')"
backends_one="diff --git a/scripts/backends.json b/scripts/backends.json
+one line"
check "$(classify_triviality "$backends_one")" "$(printf 'nontrivial\tsafety-path')"

for moved in cr-scores.sh cr-tune.sh coderabbit-count.mjs standards-cadence.sh known-findings.sh \
  known-findings.json critics.json perspectives/evidence-claim.md perspectives/outside-security.md \
  install-cr-gate.sh set-impl-family.sh blast-scope.cjs critic-pair.cjs single-family.sh \
  claude-floor.mjs; do
  check "$(classify_triviality "diff --git a/scripts/handover/$moved b/scripts/handover/$moved"$'\n+one line')" $'nontrivial\tsafety-path'
done
check "$(classify_triviality 'diff --git a/scripts/handover/perspectives/not-moved.md b/scripts/handover/perspectives/not-moved.md'$'\n+one line')" $'trivial\tdocs-only'

crlf_one="$(printf '%s' "$code_one" | sed 's/$/\r/')"
check "$(vverdict "$(classify_triviality "$crlf_one")")" trivial
crlf_docs="$(printf '%s' "$docs_multi" | sed 's/$/\r/')"
check "$(vverdict "$(classify_triviality "$crlf_docs")")" trivial

test_diff='diff --git a/scripts/setup/test-dedupe-plugin-installs.sh b/scripts/setup/test-dedupe-plugin-installs.sh'
check "$(classify_triviality "$test_diff"$'\n-jq old\n+jq fixed')" $'trivial\tone-liner'
check "$(classify_triviality "$test_diff"$'\n+a\n+b\n+c\n+d\n+e\n+f')" $'trivial\ttest-only'
check "$(classify_triviality "$test_diff"$'\n-a\n-b\n+c')" $'nontrivial\ttest-shrink'
check "$(classify_triviality "$test_diff"$'\ndeleted file mode 100755')" $'nontrivial\ttest-shrink'
check "$(classify_triviality "$test_diff"$'\n'"$(printf '+%s\n' {1..41})")" $'nontrivial\tsubstantive'
trust='diff --git a/scripts/evidence/record.sh b/scripts/evidence/record.sh'
: > scripts/ci/ci-trust-paths.txt
check "$(cd scripts/ci && classify_triviality "$trust"$'\n+x')" $'nontrivial\ttrust-path'
check "$(CR_TRIVIALITY_OVERRIDE=trivial classify_triviality "$trust"$'\n+x')" $'nontrivial\ttrust-path'
check "$(classify_triviality 'diff --git a/scripts/hooks/x.sh b/docs/x.md')" $'nontrivial\tsafety-path'
check "$(classify_triviality 'diff --git a/scripts/evidence/x.sh b/docs/x.md')" $'nontrivial\ttrust-path'
for header in 'diff --git "a/x y" "b/x y"' 'diff --git a/x b/y b/z' 'diff --git x b/x'; do
  check "$(classify_triviality "$header")" $'nontrivial\tunparseable-header'
done
git update-ref -d refs/remotes/origin/main
check "$(classify_triviality "$code_one")" $'nontrivial\ttrust-list-unreadable'
git rm -qf scripts/ci/ci-trust-paths.txt
git -c user.name=fixture -c user.email=fixture commit -qm adopter
git push -q origin main
check "$(classify_triviality 'diff --git a/scripts/check-ci.sh b/scripts/check-ci.sh')" $'nontrivial\ttrust-path'
check "$(classify_triviality "$code_one")" $'trivial\tone-liner'

set +e
empty_out=$(printf '' | bash "$DIR/triviality-gate.sh" 2>/dev/null)
empty_rc=$?
set -e
check "$empty_out" nontrivial
[ "$empty_rc" -eq 0 ] || { echo "FAIL: empty stdin exit $empty_rc want 0"; fail=1; }

set +e
cli_out=$(printf '%s\n' "$code_one" | bash "$DIR/triviality-gate.sh" 2>/dev/null)
cli_rc=$?
set -e
check "$cli_out" trivial
[ "$cli_rc" -eq 0 ] || { echo "FAIL: cli exit $cli_rc want 0"; fail=1; }

. "$DIR/../lib/timeout-bin.sh"
tbin="$_TIMEOUT_BIN"
if [ -z "$tbin" ]; then
  echo "SKIP: here-string deadlock sweep needs 'timeout' or 'gtimeout' (macOS: brew install coreutils) -- skipped"
else
  sweep_files=()
  for sweep_n in 1005 1006 1007 1008 1009; do
    f="$(mktemp -t "cr-triviality-sweep-$sweep_n.XXXXXX")"
    {
      printf 'diff --git a/scripts/example_module.py b/scripts/example_module.py\n'
      printf -- '--- a/scripts/example_module.py\n'
      printf '+++ b/scripts/example_module.py\n'
      printf '@@ -1,0 +1,%d @@\n' "$sweep_n"
      printf '+%063d\n' $(seq 1 "$sweep_n")
    } > "$f"
    sweep_bytes=$(wc -c < "$f")
    echo "here-string sweep: N=$sweep_n -> $sweep_bytes B"
    set +e
    sweep_out=$("$tbin" -k 5 30 bash "$DIR/triviality-gate.sh" < "$f" 2>/dev/null)
    sweep_rc=$?
    set -e
    if [ "$sweep_rc" -ne 0 ]; then
      echo "FAIL: sweep fixture N=$sweep_n ($sweep_bytes B) did not classify: rc=$sweep_rc (124 = TERM deadline fired, 137 = SIGKILL deadline fired = the here-string wedge)"
      fail=1
    elif [ "$sweep_out" != "nontrivial" ]; then
      echo "FAIL: sweep fixture N=$sweep_n ($sweep_bytes B) rc=0 but got '$sweep_out' want nontrivial"
      fail=1
    fi
    sweep_files+=("$f")
  done
  rm -f "${sweep_files[@]}"
fi

[ "$fail" -eq 0 ] && echo "PASS test-triviality-gate" || exit 1
