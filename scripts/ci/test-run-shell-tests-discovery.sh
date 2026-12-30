#!/usr/bin/env bash
# scripts/ci/test-run-shell-tests-discovery.sh — the run-shell-tests.sh cases
# about the SCAN ROOT and the environment the run measured, rather than about
# the suites themselves.
#
#   18. SKIP_LIST scan-root invariance: a directory-qualified
#       entry skips its suite identically under a full scan, a scoped scan of
#       its own directory, a trailing-slash spelling of that root and --list --
#       byte-identical [SKIP] lines -- with controls proving the skip stays
#       selective, matches on a "/" boundary rather than a substring, does not
#       reach a same-basename suite in another directory, holds under a
#       SYMLINKED scan root (where `find` drops the "scripts/" component), and
#       matches a '*' table entry literally rather than as a glob (probed
#       through SUITE_TIER, which really uses the shared predicate), does the
#       same for a caller-supplied --skip-extra entry, and keeps --skip-extra
#       SCAN-ROOT-relative rather than suffix-matched. 18j does the same
#       collision check for SUITE_REQUIRE_TOOL; Case 12c (in
#       test-run-shell-tests.sh) covers SUITE_CONDITIONAL. 18k/18l target the
#       sibling discovery bug on that same symlinked root:
#       pre-fix, `find` never descends into a symlinked scan root at all, so
#       discovery returns EMPTY and the runner exits 1 before 18h's verdict
#       comparison is ever reached; 18k asserts the suites under the link
#       actually EXECUTED, 18l asserts --list plans them identically through
#       the link path as through the physical root. 18m is a no-regression
#       PIN rather than a red-first case: it proves the fix's `-H`
#       (dereference the scan-root ARGUMENT only) never widened into `-L`
#       (follow every symlink `find` walks past), by planting a symlink one
#       level below a physical, non-linked scan root and asserting the suite
#       behind it is NOT discovered, alongside a real sibling suite that IS.
#       18m-R is that pin's RED control: it runs the same
#       fixture against a scratch `-L` mutant of the runner through the
#       RED-control contract, so the `-H` vs `-L` distinction 18m claims is
#       EXECUTED, not just asserted in prose.
#   21. A run that measured its own ENVIRONMENT, not the tests:
#       a scan root deleted or replaced mid-run aborts, and a run whose
#       failures are overwhelmingly rc=127 reports CONTAMINATED rather than
#       posting a fabricated tally.
#
# These two are cheap (~4s together); they are their own file for SIZE, not
# for speed — they were 941 lines of the pre-split file. The rest of the
# family is test-run-shell-tests.sh (the core cases), -timing.sh (16, 20) and
# the three -rotation*.sh suites; shared fixtures are in
# run-shell-tests-fixture.sh.
#
# Platform guard: bash-only, like every suite in this family; Linux/macOS.
#
# Usage: bash scripts/ci/test-run-shell-tests-discovery.sh
#
# Exit codes: 0 — all cases passed; 1 — at least one failed.
set -uo pipefail

# shellcheck source=run-shell-tests-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "$0")" && pwd)/run-shell-tests-fixture.sh"

echo "== Case 18: SKIP_LIST parity across scan roots =="
sb18=$(mktemp -d "${TMPDIR:-/tmp}/cr-2260-skiplist.XXXXXX") || {
  fail "2260/18: could not create the Case 18 sandbox (mktemp -d failed)"
  sb18=""
}
if [ -n "$sb18" ]; then
mkdir -p "$sb18/scripts/statusline" "$sb18/scripts/xstatusline" "$sb18/scripts/nested"

cat > "$sb18/scripts/statusline/test-usage-fetch-scheduled.sh" <<EOF
#!/usr/bin/env bash
: > "$sb18/ran-skiplisted"
exit 0
EOF
cat > "$sb18/scripts/statusline/test-2260-control.sh" <<EOF
#!/usr/bin/env bash
: > "$sb18/ran-control"
exit 0
EOF
cat > "$sb18/scripts/xstatusline/test-usage-fetch-scheduled.sh" <<EOF
#!/usr/bin/env bash
: > "$sb18/ran-boundary"
exit 0
EOF
cat > "$sb18/scripts/nested/test-plugin-test.sh" <<EOF
#!/usr/bin/env bash
: > "$sb18/ran-namesake"
exit 0
EOF
chmod +x "$sb18/scripts/statusline"/*.sh "$sb18/scripts/xstatusline"/*.sh "$sb18/scripts/nested"/*.sh

probe18() {
  rm -f "$sb18/ran-skiplisted" "$sb18/ran-control" "$sb18/ran-boundary" "$sb18/ran-namesake"
  out18=$(env -u SUITE_TIER_MODE bash "$RUNNER" "$1" 2>&1); rc18=$?
  ran18_skiplisted=no; [ -e "$sb18/ran-skiplisted" ] && ran18_skiplisted=yes
  ran18_control=no;    [ -e "$sb18/ran-control" ]    && ran18_control=yes
  ran18_boundary=no;   [ -e "$sb18/ran-boundary" ]   && ran18_boundary=yes
  ran18_namesake=no;   [ -e "$sb18/ran-namesake" ]   && ran18_namesake=yes
  skipline18=$(grep -F '[SKIP]' <<< "$out18" | grep -F 'statusline/test-usage-fetch-scheduled.sh')
  return 0
}

echo "== Case 18a: full scan skips the listed suite =="
probe18 "$sb18/scripts"
out18a=$out18; rc18a=$rc18; skipline18a=$skipline18
if [ "$rc18a" -eq 0 ]; then
  pass "2260/18a: full scan -> exit 0"
else
  fail "2260/18a: expected exit 0 got $rc18a; output: $out18a"
fi
if [ "$ran18_skiplisted" = no ]; then
  pass "2260/18a: full scan — SKIP_LISTed suite did not execute"
else
  fail "2260/18a: sentinel present — the SKIP_LISTed suite ran under a full scan; output: $out18a"
fi
if grepq "$skipline18a" -F "$sb18/scripts/statusline/test-usage-fetch-scheduled.sh" \
   && grepq "$skipline18a" -F 'needs network + the OpenRouter test key'; then
  pass "2260/18a: full scan — loud [SKIP] line names the suite AND carries its ledger reason"
else
  fail "2260/18a: expected a [SKIP] line naming the suite with its reason, got: '$skipline18a'"
fi
if [ "$ran18_control" = yes ] && [ "$ran18_boundary" = yes ]; then
  pass "2260/18a: full scan — both controls ran (the skip is selective, not a blanket)"
else
  fail "2260/18a: controls did not run (control=$ran18_control boundary=$ran18_boundary); output: $out18a"
fi

echo "== Case 18b: scoped scan skips the same suite identically (the regression) =="
probe18 "$sb18/scripts/statusline"
out18b=$out18; rc18b=$rc18; skipline18b=$skipline18
if [ "$rc18b" -eq 0 ]; then
  pass "2260/18b: scoped scan -> exit 0"
else
  fail "2260/18b: expected exit 0 got $rc18b; output: $out18b"
fi
if [ "$ran18_skiplisted" = no ]; then
  pass "2260/18b: scoped scan — SKIP_LISTed suite did not execute (this is the assertion that FAILS on the pre-fix runner)"
else
  fail "2260/18b: sentinel present — a scoped scan RAN the SKIP_LISTed suite; the scan-root-relative match went inert. Output: $out18b"
fi
if [ -n "$skipline18a" ] && [ "$skipline18b" = "$skipline18a" ]; then
  pass "2260/18b: scoped and full scans emit a BYTE-IDENTICAL [SKIP] line (parity, reason included)"
else
  fail "2260/18b: scoped/full [SKIP] lines differ.
  full:   '$skipline18a'
  scoped: '$skipline18b'"
fi
if [ "$ran18_control" = yes ]; then
  pass "2260/18b: scoped scan — the unlisted control still ran"
else
  fail "2260/18b: the unlisted control did not run under the scoped root; output: $out18b"
fi

echo "== Case 18c: a path-component near-miss is not skipped =="
probe18 "$sb18/scripts/xstatusline"
if [ "$ran18_boundary" = yes ] && [ -z "$skipline18" ]; then
  pass "2260/18c: 'xstatusline/test-usage-fetch-scheduled.sh' RAN — the entry matches on a '/' boundary, not a substring"
else
  fail "2260/18c: the near-miss suite was skipped (ran=$ran18_boundary skipline='$skipline18'); output: $out18"
fi

echo "== Case 18d: trailing-slash scoped root gives the same verdict =="
probe18 "$sb18/scripts/statusline/"
if [ "$ran18_skiplisted" = no ] && [ "$skipline18" = "$skipline18a" ]; then
  pass "2260/18d: trailing-slash scoped root — identical [SKIP] verdict"
else
  fail "2260/18d: trailing-slash root diverged (ran=$ran18_skiplisted line='$skipline18'); output: $out18"
fi

echo "== Case 18e: --list reports the same scoped skip =="
out18e=$(env -u SUITE_TIER_MODE bash "$RUNNER" --list "$sb18/scripts/statusline" 2>&1); rc18e=$?
if [ "$rc18e" -eq 0 ] \
   && grepq "$out18e" -F "[SKIP] $sb18/scripts/statusline/test-usage-fetch-scheduled.sh" \
   && grepq "$out18e" -F "[RUN ] $sb18/scripts/statusline/test-2260-control.sh"; then
  pass "2260/18e: --list over the scoped root plans the skip and the control identically"
else
  fail "2260/18e: --list plan disagrees (rc=$rc18e); output: $out18e"
fi

echo "== Case 18h: a symlinked scan root gives the same verdict =="
ln -s "$sb18/scripts/statusline" "$sb18/link-statusline" 2>/dev/null || true
if [ -L "$sb18/link-statusline" ]; then
  probe18 "$sb18/link-statusline"
  if [ "$ran18_skiplisted" = no ] && [ -n "$skipline18" ]; then
    pass "2260/18h: symlinked scan root — SKIP_LISTed suite still did not execute"
  else
    fail "2260/18h: symlinked scan root ran the SKIP_LISTed suite (ran=$ran18_skiplisted line='$skipline18'); output: $out18"
  fi
  if [ "$ran18_control" = yes ]; then
    pass "2260/18h: symlinked scan root — the unlisted control still ran"
  else
    fail "2260/18h: the unlisted control did not run under the symlinked root; output: $out18"
  fi
else
  [ -e "$sb18/link-statusline" ] && rm -rf "$sb18/link-statusline"
  echo "  SKIP  2260/18h: cannot create a real symlink on this host — the spelling under test is unreachable here, so this assertion did NOT run"
fi

echo "== Case 18k: a symlinked scan root discovers and runs its suites =="
if [ -L "$sb18/link-statusline" ]; then
  probe18 "$sb18/link-statusline"
  if [ "$rc18" -eq 0 ]; then
    pass "2508/18k: symlinked scan root -> exit 0"
  else
    fail "2508/18k: expected exit 0 got $rc18; output: $out18"
  fi
  if [ "$ran18_control" = yes ]; then
    pass "2508/18k: symlinked scan root — the unlisted control suite actually EXECUTED (discovery found it)"
  else
    fail "2508/18k: control sentinel absent — the symlinked root discovered nothing to run; output: $out18"
  fi
  if ! grepq "$out18" -F 'no test suites discovered'; then
    pass "2508/18k: symlinked scan root — runner never hit the empty-discovery guard"
  else
    fail "2508/18k: runner reported no suites discovered under the symlinked root; output: $out18"
  fi
else
  echo "  SKIP  2508/18k: cannot create a real symlink on this host — the spelling under test is unreachable here, so this assertion did NOT run"
fi

echo "== Case 18l: --list over a symlinked scan root plans the same suites as the physical root =="
if [ -L "$sb18/link-statusline" ]; then
  out18l=$(env -u SUITE_TIER_MODE bash "$RUNNER" --list "$sb18/link-statusline" 2>&1); rc18l=$?
  # shellcheck disable=SC2001  # ${var//pattern/} can't take $sb18's own "/"s
  plan18e=$(sed "s#$sb18/scripts/statusline/##g" <<< "$out18e" | grep -E '^\[(SKIP|RUN )\]')
  # shellcheck disable=SC2001  # see above
  plan18l=$(sed "s#$sb18/link-statusline/##g" <<< "$out18l" | grep -E '^\[(SKIP|RUN )\]')
  if [ "$rc18l" -eq 0 ] \
     && grepq "$out18l" -F "[SKIP] $sb18/link-statusline/test-usage-fetch-scheduled.sh" \
     && grepq "$out18l" -F "[RUN ] $sb18/link-statusline/test-2260-control.sh" \
     && [ "$plan18l" = "$plan18e" ]; then
    pass "2508/18l: --list over the symlinked root plans the same suites, through the link path, as --list over the physical root"
  else
    fail "2508/18l: --list plan over the symlinked root disagrees with the physical-root plan (rc=$rc18l).
  physical: '$plan18e'
  symlink:  '$plan18l'
  output: $out18l"
  fi
else
  echo "  SKIP  2508/18l: cannot create a real symlink on this host — the spelling under test is unreachable here, so this assertion did NOT run"
fi

echo "== Case 18m: a symlink INSIDE the tree is not followed -- -H is not -L =="
mkdir -p "$sb18/scripts/inner" "$sb18/link-target"
cat > "$sb18/scripts/inner/test-2508-real.sh" <<EOF
#!/usr/bin/env bash
: > "$sb18/ran-2508-real"
exit 0
EOF
cat > "$sb18/link-target/test-2508-linked.sh" <<EOF
#!/usr/bin/env bash
: > "$sb18/ran-2508-linked"
exit 0
EOF
chmod +x "$sb18/scripts/inner/test-2508-real.sh" "$sb18/link-target/test-2508-linked.sh"
ln -s "$sb18/link-target" "$sb18/scripts/inner/linked-suite" 2>/dev/null || true
if [ -L "$sb18/scripts/inner/linked-suite" ]; then
  rm -f "$sb18/ran-2508-real" "$sb18/ran-2508-linked"
  out18m=$(env -u SUITE_TIER_MODE bash "$RUNNER" "$sb18/scripts" 2>&1); rc18m=$?
  if [ "$rc18m" -eq 0 ]; then
    pass "2508/18m: full scan with an interior symlink present -> exit 0"
  else
    fail "2508/18m: expected exit 0 got $rc18m; output: $out18m"
  fi
  if [ -e "$sb18/ran-2508-real" ]; then
    pass "2508/18m: the real, non-symlinked sibling suite ran (the row is not vacuous)"
  else
    fail "2508/18m: the positive control did not run -- the fixture discovered nothing; output: $out18m"
  fi
  if [ ! -e "$sb18/ran-2508-linked" ]; then
    pass "2508/18m: the suite reached only through an INTERIOR symlink did NOT run -- -H does not widen to -L"
  else
    fail "2508/18m: the interior-symlink suite ran -- discovery followed a symlink below the scan root; output: $out18m"
  fi
  out18m_list=$(env -u SUITE_TIER_MODE bash "$RUNNER" --list "$sb18/scripts" 2>&1); rc18m_list=$?
  if [ "$rc18m_list" -ne 0 ]; then
    fail "2508/18m: --list exited $rc18m_list -- a failed plan proves nothing about what it omits; output: $out18m_list"
  elif ! grepq "$out18m_list" -F 'test-2508-real.sh'; then
    fail "2508/18m: --list did not name the positive control -- degenerate/empty plan, the negative assertion below would pass vacuously; output: $out18m_list"
  elif ! grepq "$out18m_list" -F 'test-2508-linked.sh'; then
    pass "2508/18m: --list agrees -- the real sibling IS planned and the interior-symlinked suite is not"
  else
    fail "2508/18m: --list named the interior-symlinked suite; output: $out18m_list"
  fi

  mut18r_root=$(mktemp -d "${TMPDIR:-/tmp}/rst-18m-red.XXXXXX") || mut18r_root=""
  if [ -z "$mut18r_root" ]; then
    fail "2508/18m-R: mktemp failed -- could not build the -L mutant scratch root"
  else
    mut18r_repo="$(cd "$(dirname "$RUNNER")/.." && cd .. && pwd)"
    mkdir -p "$mut18r_root/scripts/ci"
    ln -s "$mut18r_repo/scripts/lib" "$mut18r_root/scripts/lib" 2>/dev/null || true
    mut18r="$mut18r_root/scripts/ci/run-shell-tests.sh"
    # shellcheck disable=SC2016  # literal source text of the runner, not an
    mut18r_old='find -H "$scan"'
    # shellcheck disable=SC2016  # see above
    mut18r_new='find -L "$scan"'
    RC_OLD="$mut18r_old" RC_NEW="$mut18r_new" awk '
      BEGIN { o = ENVIRON["RC_OLD"]; n = ENVIRON["RC_NEW"] }
      {
        out = ""; line = $0
        while ((p = index(line, o)) > 0) {
          out = out substr(line, 1, p - 1) n
          line = substr(line, p + length(o))
        }
        print out line
      }
    ' "$RUNNER" > "$mut18r"
    mut18r_pre=$(grep -oF "$mut18r_old" "$RUNNER" | wc -l | tr -d ' ')
    mut18r_post_old=$(grep -oF "$mut18r_old" "$mut18r" | wc -l | tr -d ' ')
    mut18r_post_new=$(grep -oF "$mut18r_new" "$mut18r" | wc -l | tr -d ' ')
    mut18r_difflines=$(diff "$RUNNER" "$mut18r" | grep -c '^[<>]')
    if [ "$mut18r_pre" != "1" ] || [ "$mut18r_post_old" != "0" ] \
       || [ "$mut18r_post_new" != "1" ] || [ "$mut18r_difflines" != "2" ]; then
      fail "2508/18m-R: mutation anchor '$mut18r_old' did not match EXACTLY once in $RUNNER -- occurrences before=$mut18r_pre, after: old=$mut18r_post_old new=$mut18r_post_new, changed diff lines=$mut18r_difflines (want 1/0/1/2). A stale anchor would leave the mutant unmutated and this control would pass vacuously."
    else
      rm -f "$sb18/ran-2508-real" "$sb18/ran-2508-linked"
      red_control_run --cwd "$sb18" -- env -u SUITE_TIER_MODE bash "$mut18r" "$sb18/scripts"
      ran18r_real=not-ran;   [ -e "$sb18/ran-2508-real" ]   && ran18r_real=ran
      ran18r_linked=not-ran; [ -e "$sb18/ran-2508-linked" ] && ran18r_linked=ran
      if red_control_assert --label "2508/18m-R" \
        --expect-rc 0 \
        --observed     "real=$ran18r_real linked=$ran18r_linked" \
        --expect-wrong "real=ran linked=ran" \
        --correct      "real=ran linked=not-ran" \
        --note "a -L runner descends through the INTERIOR symlink and runs the suite behind it, so 18m's negative assertion above really does distinguish the narrow -H the fix shipped from -L -- a claim 18m previously made only in prose"; then
        pass "2508/18m-R: the -L mutant follows the interior symlink -- 18m's -H-is-not-L claim is executed, not asserted"
      else
        fail "2508/18m-R: the RED control did not confirm (see the FAIL line above) -- 18m cannot be shown to distinguish -H from -L"
      fi
      rm -f "$sb18/ran-2508-real" "$sb18/ran-2508-linked"
    fi
    rm -rf "$mut18r_root"
  fi

  rm -f "$sb18/scripts/inner/linked-suite"
else
  [ -e "$sb18/scripts/inner/linked-suite" ] && rm -rf "$sb18/scripts/inner/linked-suite"
  echo "  SKIP  2508/18m: cannot create a real symlink on this host — the spelling under test is unreachable here, so this assertion did NOT run"
fi
rm -rf "$sb18/scripts/inner" "$sb18/link-target"

echo "== Case 18g: a same-basename suite in another directory is not skipped =="
probe18 "$sb18/scripts"
if [ "$ran18_namesake" = yes ]; then
  pass "2260/18g: 'scripts/nested/test-plugin-test.sh' RAN — entries match the whole path, not the basename"
else
  fail "2260/18g: the namesake suite was skipped by the scripts/test-plugin-test.sh entry; output: $out18"
fi

echo "== Case 18i: --skip-extra is scan-root-relative, not suffix-matched =="
rm -f "$sb18/ran-skiplisted" "$sb18/ran-control" "$sb18/ran-boundary" "$sb18/ran-namesake"
out18i=$(env -u SUITE_TIER_MODE bash "$RUNNER" "$sb18/scripts" --skip-extra test-2260-control.sh 2>&1)
rc18i=$?
if [ "$rc18i" -eq 0 ] && [ -e "$sb18/ran-control" ] \
   && ! grepq "$out18i" -F 'skipped via --skip-extra'; then
  pass "2260/18i: --skip-extra 'test-2260-control.sh' matched nothing at this scan root — the nested suite still ran"
else
  fail "2260/18i: --skip-extra suffix-matched a nested suite (rc=$rc18i); output: $out18i"
fi
rm -f "$sb18/ran-control"
out18i2=$(env -u SUITE_TIER_MODE bash "$RUNNER" "$sb18/scripts/statusline" --skip-extra test-2260-control.sh 2>&1)
if [ ! -e "$sb18/ran-control" ] && grepq "$out18i2" -F 'skipped via --skip-extra'; then
  pass "2260/18i: --skip-extra still skips the suite whose scan-root-relative path IS the entry"
else
  fail "2260/18i: --skip-extra failed to skip its own scan-root-relative entry; output: $out18i2"
fi

echo "== Case 18j: a capability entry does not reach a same-basename suite elsewhere =="
mkdir -p "$sb18/scripts/nested"
cat > "$sb18/scripts/test-cap-collide.sh" <<EOF
#!/usr/bin/env bash
: > "$sb18/ran-cap-top"
exit 0
EOF
cat > "$sb18/scripts/nested/test-cap-collide.sh" <<EOF
#!/usr/bin/env bash
: > "$sb18/ran-cap-nested"
exit 0
EOF
chmod +x "$sb18/scripts/test-cap-collide.sh" "$sb18/scripts/nested/test-cap-collide.sh"
rm -f "$sb18/ran-cap-top" "$sb18/ran-cap-nested"
out18j=$(SUITE_REQUIRE_TOOL='scripts/test-cap-collide.sh  himmel-absent-tool-2260  # collision probe' \
         env -u SUITE_TIER_MODE bash "$RUNNER" "$sb18/scripts" 2>&1)
rc18j=$?
if [ "$rc18j" -eq 0 ] && [ ! -e "$sb18/ran-cap-top" ] && [ -e "$sb18/ran-cap-nested" ]; then
  pass "2260/18j: the capability entry skipped only its own suite; the nested namesake ran"
else
  fail "2260/18j: capability entry over-reached or under-reached (rc=$rc18j top=$([ -e "$sb18/ran-cap-top" ] && echo ran || echo skipped) nested=$([ -e "$sb18/ran-cap-nested" ] && echo ran || echo skipped)); output: $out18j"
fi
rm -f "$sb18/scripts/test-cap-collide.sh" "$sb18/scripts/nested/test-cap-collide.sh"

echo "== Case 18f: a glob in a suite table is matched literally, not expanded =="
rm -f "$sb18/ran-skiplisted" "$sb18/ran-control" "$sb18/ran-boundary"
out18f=$(SUITE_REQUIRE_TOOL='*  himmel-absent-tool-2260  # glob probe' \
         env -u SUITE_TIER_MODE bash "$RUNNER" "$sb18/scripts/statusline" 2>&1)
rc18f=$?
if [ "$rc18f" -eq 0 ] && [ -e "$sb18/ran-control" ] \
   && ! grepq "$out18f" -F 'himmel-absent-tool-2260'; then
  pass "2260/18f: a '*' SUITE_REQUIRE_TOOL entry matched nothing — suite_entry_matches compares literally"
else
  fail "2260/18f: a '*' table entry behaved as a wildcard through suite_entry_matches (rc=$rc18f); output: $out18f"
fi

echo "== Case 18f2: a glob in --skip-extra is matched literally =="
rm -f "$sb18/ran-skiplisted" "$sb18/ran-control" "$sb18/ran-boundary"
out18f2=$(env -u SUITE_TIER_MODE bash "$RUNNER" "$sb18/scripts/statusline" --skip-extra '*' 2>&1)
rc18f2=$?
if [ "$rc18f2" -eq 0 ] \
   && [ -e "$sb18/ran-control" ] \
   && ! grepq "$out18f2" -F 'skipped via --skip-extra'; then
  pass "2260/18f2: --skip-extra '*' skipped nothing — the entry is compared literally"
else
  fail "2260/18f2: --skip-extra '*' behaved as a wildcard (rc=$rc18f2); output: $out18f2"
fi

rm -rf "$sb18"
fi


echo "== Case 21: vanished scan root / rc=127 contamination =="

mk_gh21() {
  cat > "$1" <<GHEOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$2"
exit 0
GHEOF
  chmod +x "$1"
}

sb21a=$(mktemp -d "${TMPDIR:-/tmp}/rst-case21a.XXXXXX")
if [ -z "$sb21a" ] || [ ! -d "$sb21a" ]; then
  fail "21a: mktemp -d produced no sandbox — refusing to build fixture paths on an empty root"
  exit 1
fi
gh21a="$sb21a.gh"
gh21a_log="$sb21a.gh.log"
mk_gh21 "$gh21a" "$gh21a_log"
rm -f "$gh21a_log"

cat > "$sb21a/test-01-nuke.sh" <<NUKEEOF
#!/usr/bin/env bash
set -uo pipefail
target='$sb21a'
case "\$target" in
  */rst-case21a.??????) ;;
  *) echo "refusing to delete an unexpected path: \$target" >&2; exit 1 ;;
esac
cd / || exit 1
rm -rf "\$target"
exit 0
NUKEEOF
for n in 02 03 04; do
  cat > "$sb21a/test-$n-victim.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
  chmod +x "$sb21a/test-$n-victim.sh"
done
chmod +x "$sb21a/test-01-nuke.sh"

out21a=$(GH_CMD="$gh21a" bash "$RUNNER" "$sb21a" --pr 2517 2>&1)
rc21a=$?

if [ "$rc21a" -eq 3 ]; then
  pass "21a: a vanished scan root aborts with exit 3"
else
  fail "21a: expected exit 3, got $rc21a; output: $out21a"
fi
if grepq "$out21a" -F 'ABORTED: scan root vanished'; then
  pass "21a: says ABORTED: scan root vanished"
else
  fail "21a: expected 'ABORTED: scan root vanished'; output: $out21a"
fi
if grepq "$out21a" -F '== Summary =='; then
  fail "21a: a Summary was rendered for a run whose tree had vanished; output: $out21a"
else
  pass "21a: no Summary block is rendered"
fi
if [ -s "$gh21a_log" ]; then
  fail "21a: the after-report was POSTED despite the vanished root; gh.log='$(cat "$gh21a_log" 2>/dev/null)'"
else
  pass "21a: --pr 2517 given, but nothing was posted"
fi
if [ -d "$sb21a" ]; then
  fail "21a: the nuke suite did not actually remove the scan root — the case tested nothing"
else
  pass "21a: the scan root really was deleted mid-run"
fi
rm -f "$gh21a" "$gh21a_log"

sb21b=$(mktemp -d "${TMPDIR:-/tmp}/rst-case21b.XXXXXX")
if [ -z "$sb21b" ] || [ ! -d "$sb21b" ]; then
  fail "21b: mktemp -d produced no sandbox — refusing to build fixture paths on an empty root"
  exit 1
fi
gh21b="$sb21b/gh"
gh21b_log="$sb21b/gh.log"
mk_gh21 "$gh21b" "$gh21b_log"
rm -f "$gh21b_log"
n=1
while [ "$n" -le 12 ]; do
  cat > "$sb21b/test-127-$n.sh" <<'SHEOF'
#!/usr/bin/env bash
himmel_2517_no_such_command_anywhere
SHEOF
  chmod +x "$sb21b/test-127-$n.sh"
  n=$((n + 1))
done

out21b=$(GH_CMD="$gh21b" bash "$RUNNER" "$sb21b" --pr 2517 2>&1)
rc21b=$?

if [ "$rc21b" -eq 4 ]; then
  pass "21b: an all-rc=127 failure set exits 4"
else
  fail "21b: expected exit 4, got $rc21b; output: $out21b"
fi
if grepq "$out21b" -F 'CONTAMINATED: 12 of the 12 suites that ran exited rc=127'; then
  pass "21b: names the exact rc=127 share of the whole run"
else
  fail "21b: expected 'CONTAMINATED: 12 of the 12 suites that ran exited rc=127'; output: $out21b"
fi
if [ -s "$gh21b_log" ]; then
  fail "21b: the contaminated SUMMARY was POSTED; gh.log='$(cat "$gh21b_log" 2>/dev/null)'"
else
  pass "21b: --pr 2517 given, but nothing was posted"
fi
rm -rf "$sb21b"

sb21c=$(mktemp -d "${TMPDIR:-/tmp}/rst-case21c.XXXXXX")
if [ -z "$sb21c" ] || [ ! -d "$sb21c" ]; then
  fail "21c: mktemp -d produced no sandbox — refusing to build fixture paths on an empty root"
  exit 1
fi
gh21c="$sb21c/gh"
gh21c_log="$sb21c/gh.log"
mk_gh21 "$gh21c" "$gh21c_log"
rm -f "$gh21c_log"
n=1
while [ "$n" -le 5 ]; do
  cat > "$sb21c/test-127-$n.sh" <<'SHEOF'
#!/usr/bin/env bash
himmel_2517_no_such_command_anywhere
SHEOF
  chmod +x "$sb21c/test-127-$n.sh"
  n=$((n + 1))
done

out21c=$(GH_CMD="$gh21c" bash "$RUNNER" "$sb21c" --pr 2517 2>&1)
rc21c=$?

if [ "$rc21c" -eq 1 ] && ! grepq "$out21c" -F 'CONTAMINATED'; then
  pass "21c: five rc=127 failures — ratio met, floor missed — stay an ordinary red run (exit 1)"
else
  fail "21c: expected exit 1 with no CONTAMINATED, got $rc21c; output: $out21c"
fi
if grepq "$out21c" -F ' FAIL: 5' && grepq "$out21c" -F ' PASS: 0' && grepq "$out21c" -F '(rc=127'; then
  pass "21c: the control really produced 5 rc=127 failures and nothing else"
else
  fail "21c: expected 5 failures, 0 passes, all at rc=127; output: $out21c"
fi
if grepq "$(cat "$gh21c_log" 2>/dev/null)" -F 'pr comment 2517'; then
  pass "21c: an ordinary red run still posts its after-report"
else
  fail "21c: expected a post to PR 2517; gh.log='$(cat "$gh21c_log" 2>/dev/null)'"
fi
rm -rf "$sb21c"

sb21d=$(mktemp -d "${TMPDIR:-/tmp}/rst-case21d.XXXXXX")
if [ -z "$sb21d" ] || [ ! -d "$sb21d" ]; then
  fail "21d: mktemp -d produced no sandbox — refusing to build fixture paths on an empty root"
  exit 1
fi
gh21d="$sb21d/gh"
gh21d_log="$sb21d/gh.log"
mk_gh21 "$gh21d" "$gh21d_log"
rm -f "$gh21d_log"
n=1
while [ "$n" -le 12 ]; do
  cat > "$sb21d/test-red-$n.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 1
SHEOF
  chmod +x "$sb21d/test-red-$n.sh"
  n=$((n + 1))
done

out21d=$(GH_CMD="$gh21d" bash "$RUNNER" "$sb21d" --pr 2517 2>&1)
rc21d=$?

if [ "$rc21d" -eq 1 ] && ! grepq "$out21d" -F 'CONTAMINATED'; then
  pass "21d: twelve ordinary rc=1 failures are not contamination (exit 1)"
else
  fail "21d: expected exit 1 with no CONTAMINATED, got $rc21d; output: $out21d"
fi
if grepq "$out21d" -F ' FAIL: 12'; then
  pass "21d: the control really produced 12 failures (over the floor)"
else
  fail "21d: expected ' FAIL: 12'; output: $out21d"
fi
if grepq "$(cat "$gh21d_log" 2>/dev/null)" -F 'pr comment 2517'; then
  pass "21d: a genuine mass regression still posts its after-report"
else
  fail "21d: expected a post to PR 2517; gh.log='$(cat "$gh21d_log" 2>/dev/null)'"
fi
rm -rf "$sb21d"

sb21e=$(mktemp -d "${TMPDIR:-/tmp}/rst-case21e.XXXXXX")
if [ -z "$sb21e" ] || [ ! -d "$sb21e" ]; then
  fail "21e: mktemp -d produced no sandbox — refusing to build fixture paths on an empty root"
  exit 1
fi
gh21e="$sb21e.gh"
gh21e_log="$sb21e.gh.log"
mk_gh21 "$gh21e" "$gh21e_log"
rm -f "$gh21e_log"

cat > "$sb21e/test-01-swap.sh" <<SWAPEOF
#!/usr/bin/env bash
set -uo pipefail
target='$sb21e'
case "\$target" in
  */rst-case21e.??????) ;;
  *) echo "refusing to delete an unexpected path: \$target" >&2; exit 1 ;;
esac
cd / || exit 1
rm -rf "\$target"
mkdir -p "\$target" || exit 1
exit 0
SWAPEOF
cat > "$sb21e/test-02-victim.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
chmod +x "$sb21e/test-01-swap.sh" "$sb21e/test-02-victim.sh"

out21e=$(GH_CMD="$gh21e" bash "$RUNNER" "$sb21e" --pr 2517 2>&1)
rc21e=$?

if [ "$rc21e" -eq 3 ] && grepq "$out21e" -F 'ABORTED: scan root replaced'; then
  pass "21e: a same-path recreation aborts with exit 3 and says 'replaced', not 'vanished'"
else
  fail "21e: expected exit 3 with 'ABORTED: scan root replaced', got $rc21e; output: $out21e"
fi
if grepq "$out21e" -F '== Summary =='; then
  fail "21e: a Summary was rendered for a run whose tree was swapped; output: $out21e"
else
  pass "21e: no Summary block is rendered"
fi
if [ -s "$gh21e_log" ]; then
  fail "21e: the after-report was POSTED despite the swapped root; gh.log='$(cat "$gh21e_log" 2>/dev/null)'"
else
  pass "21e: --pr 2517 given, but nothing was posted"
fi
if [ -d "$sb21e" ]; then
  pass "21e: a directory really does exist at the path (the existence test would have passed)"
else
  fail "21e: the swap suite left no directory behind — this case degenerated into 21a and proves nothing"
fi
rm -rf "$sb21e"
rm -f "$gh21e" "$gh21e_log"

sb21f=$(mktemp -d "${TMPDIR:-/tmp}/rst-case21f.XXXXXX")
if [ -z "$sb21f" ] || [ ! -d "$sb21f" ]; then
  fail "21f: mktemp -d produced no sandbox — refusing to build fixture paths on an empty root"
  exit 1
fi
gh21f="$sb21f/gh"
gh21f_log="$sb21f/gh.log"
mk_gh21 "$gh21f" "$gh21f_log"
rm -f "$gh21f_log"
n=1
while [ "$n" -le 12 ]; do
  cat > "$sb21f/test-127-$n.sh" <<'SHEOF'
#!/usr/bin/env bash
himmel_2517_no_such_command_anywhere
SHEOF
  chmod +x "$sb21f/test-127-$n.sh"
  n=$((n + 1))
done
n=1
while [ "$n" -le 30 ]; do
  cat > "$sb21f/test-ok-$n.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
  chmod +x "$sb21f/test-ok-$n.sh"
  n=$((n + 1))
done

out21f=$(GH_CMD="$gh21f" bash "$RUNNER" "$sb21f" --pr 2517 2>&1)
rc21f=$?

if [ "$rc21f" -eq 1 ] && ! grepq "$out21f" -F 'CONTAMINATED'; then
  pass "21f: a broad-but-partial rc=127 regression stays an ordinary red run (exit 1)"
else
  fail "21f: expected exit 1 with no CONTAMINATED, got $rc21f; output: $out21f"
fi
if grepq "$out21f" -F ' FAIL: 12' && grepq "$out21f" -F ' PASS: 30'; then
  pass "21f: the control really produced 12 rc=127 failures alongside 30 passes"
else
  fail "21f: expected ' FAIL: 12' and ' PASS: 30'; output: $out21f"
fi
if grepq "$(cat "$gh21f_log" 2>/dev/null)" -F 'pr comment 2517'; then
  pass "21f: a real regression's after-report still reaches the PR"
else
  fail "21f: expected a post to PR 2517; gh.log='$(cat "$gh21f_log" 2>/dev/null)'"
fi
rm -rf "$sb21f"

echo "== Case 26: FAIL_LOG_DIR completion sentinel =="
sb26=$(mktemp -d "${TMPDIR:-/tmp}/rst-case26.XXXXXX") || { fail "26: mktemp failed"; sb26=""; }
if [ -n "$sb26" ]; then
mkdir -p "$sb26/scripts"
printf '#!/usr/bin/env bash\nexit 1\n' > "$sb26/scripts/test-a-red.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$sb26/scripts/test-b-green.sh"
chmod +x "$sb26/scripts/test-a-red.sh" "$sb26/scripts/test-b-green.sh"
FAIL_LOG_DIR="$sb26/logs" env -u SUITE_TIER_MODE bash "$RUNNER" "$sb26/scripts" >/dev/null 2>&1
if [ -f "$sb26/logs/.run-complete" ] && [ -f "$sb26/logs/test-a-red.sh.log" ]; then
  pass "26a: a completed run (one red suite) writes .run-complete beside the failed logs"
else
  fail "26a: expected .run-complete + the red suite's log; ls: $(ls -A "$sb26/logs" 2>&1)"
fi
rm -rf "$sb26/logs"; rm -f "$sb26/scripts/test-a-red.sh"
FAIL_LOG_DIR="$sb26/logs" env -u SUITE_TIER_MODE bash "$RUNNER" "$sb26/scripts" >/dev/null 2>&1
if [ -f "$sb26/logs/.run-complete" ]; then pass "26b: an all-green run still writes .run-complete"
else fail "26b: no sentinel after an all-green run"; fi
printf '#!/usr/bin/env bash\nexit 1\n' > "$sb26/scripts/test-a-red.sh"
# shellcheck disable=SC2016 # the suite body must expand $RST_PIDFILE itself, not this shell
printf '#!/usr/bin/env bash\nkill -9 "$(cat "$RST_PIDFILE")"\nsleep 5\n' > "$sb26/scripts/test-b-green.sh"
chmod +x "$sb26/scripts/test-a-red.sh" "$sb26/scripts/test-b-green.sh"
mkdir -p "$sb26/logs"; : > "$sb26/logs/.run-complete"
# shellcheck disable=SC2016 # the inner bash -c expands $$ and its own args
RST_PIDFILE="$sb26/pid" FAIL_LOG_DIR="$sb26/logs" env -u SUITE_TIER_MODE \
  bash -c 'echo $$ > "$RST_PIDFILE"; exec bash "$0" "$1"' "$RUNNER" "$sb26/scripts" >/dev/null 2>&1
if [ ! -e "$sb26/logs/.run-complete" ] && [ -f "$sb26/logs/test-a-red.sh.log" ]; then
  pass "26c: a runner killed mid-loop leaves the partial logs and NO .run-complete (stale one cleared)"
else
  fail "26c: expected partial logs without the sentinel; ls: $(ls -A "$sb26/logs" 2>&1)"
fi
rm -rf "$sb26/logs" "$sb26/inner"; mkdir -p "$sb26/inner"
printf '#!/usr/bin/env bash\nexit 0\n' > "$sb26/inner/test-inner.sh"; chmod +x "$sb26/inner/test-inner.sh"
# shellcheck disable=SC2016 # the suite body must expand these itself, not this shell
printf '#!/usr/bin/env bash\nbash "$RST_RUNNER" "$RST_INNER" >/dev/null 2>&1 && : > "$RST_MARK"\n' > "$sb26/scripts/test-a-red.sh"
chmod +x "$sb26/scripts/test-a-red.sh"
# shellcheck disable=SC2016 # the inner bash -c expands $$ and its own args
RST_PIDFILE="$sb26/pid" RST_RUNNER="$RUNNER" RST_INNER="$sb26/inner" RST_MARK="$sb26/inner-done" FAIL_LOG_DIR="$sb26/logs" env -u SUITE_TIER_MODE \
  bash -c 'echo $$ > "$RST_PIDFILE"; exec bash "$0" "$1"' "$RUNNER" "$sb26/scripts" >/dev/null 2>&1
if [ ! -e "$sb26/logs/.run-complete" ] && [ -e "$sb26/inner-done" ]; then
  pass "26d: a nested runner sharing FAIL_LOG_DIR does not write the outer run's sentinel"
else
  fail "26d: nested runner wrote .run-complete under a killed outer run; ls: $(ls -A "$sb26/logs" 2>&1)"
fi
rm -rf "$sb26/logs"
printf '#!/usr/bin/env bash\nsleep 2\nexit 1\n' > "$sb26/scripts/test-a-red.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$sb26/scripts/test-b-green.sh"
chmod +x "$sb26/scripts/test-a-red.sh" "$sb26/scripts/test-b-green.sh"
SUITE_RUN_BUDGET=1 FAIL_LOG_DIR="$sb26/logs" env -u SUITE_TIER_MODE bash "$RUNNER" "$sb26/scripts" >"$sb26/budget.out" 2>&1
if [ ! -e "$sb26/logs/.run-complete" ] && grep -q "budget" "$sb26/budget.out"; then
  pass "26e: a run whose SUITE_RUN_BUDGET expired (suites skipped) writes no .run-complete"
else
  fail "26e: expected budget expiry without a sentinel; ls: $(ls -A "$sb26/logs" 2>&1); out: $(head -c 300 "$sb26/budget.out")"
fi
rm -rf "$sb26"
fi

rst_tally
