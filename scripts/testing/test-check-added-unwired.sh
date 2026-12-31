#!/usr/bin/env bash
# Tests for check-added-unwired.sh's test-*.sh branch: a suite outside himmel's scan
# roots counts as wired when a .github/workflows run step names its repo path (an
# adopter repo runs its suites from CI, not from scripts/ci/run-shell-tests.sh).
#
# Usage: bash scripts/testing/test-check-added-unwired.sh
# shellcheck disable=SC2015  # ok/no never fail, so A && ok || no is a safe if/else here
# shellcheck disable=SC2016  # the printf bodies are literal fixture text, not expansions
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$HERE/check-added-unwired.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/check-added-unwired.XXXXXX")" || exit 1
[ -d "$T" ] || exit 1
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { echo "  PASS  $1"; pass=$((pass+1)); }
no() { echo "  FAIL  $1"; fail=$((fail+1)); }

cat > "$T/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -s "$LANG_SEEN" ] || { printenv LANG || echo unset; } >"$LANG_SEEN" ;; esac' DEBUG
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    : > "$T/lang-seen"
    env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$T/lang-probe.sh" LANG_SEEN="$T/lang-seen" \
        bash "$CHECK" >/dev/null 2>&1 </dev/null
    lang_seen="$lang_seen$(cat "$T/lang-seen")|"
done
if [ "$lang_seen" = 'C|en_US.UTF-8|unset|' ]; then ok "14008 every check starts with a language"; else no "14008 every check starts with a language: want 'C|en_US.UTF-8|unset|', got '$lang_seen'"; fi

WF_RUN='name: ci
on: push
jobs:
  wyoming:
    runs-on: ubuntu-latest
    steps:
      - run: bash wyoming/test-x.sh'
WF_OTHER='name: ci
on: push
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - run: echo hello'
WF_ENV='name: ci
on: push
jobs:
  wyoming:
    runs-on: ubuntu-latest
    steps:
      - name: x
        env:
          run: bash wyoming/test-x.sh'

mkrepo() {
  local R="$1" wf="$2" sub="${3:-}"
  mkdir -p "$R/scripts/testing" "$R/scripts/lint" "$R/wyoming"
  cp "$CHECK" "$R/scripts/testing/check-added-unwired.sh"
  cp "$HERE/check-live-caller.sh" "$R/scripts/testing/check-live-caller.sh"
  cp "$HERE/../lint/ticket-ref-allow.tsv" "$R/scripts/lint/"
  git init -q -b main "$R" || exit 1
  git -C "$R" config user.email t@t || exit 1
  git -C "$R" config user.name t || exit 1
  git -C "$R" add -A && git -C "$R" commit -q -m "chore: base" || exit 1
  git -C "$R" checkout -q -b feat/x || exit 1
  printf '#!/usr/bin/env bash\n' > "$R/wyoming/test-x.sh" || exit 1
  if [ -n "$wf" ]; then
    mkdir -p "$R/.github/workflows/$sub" || exit 1
    printf '%s\n' "$wf" > "$R/.github/workflows/$sub/ci.yml" || exit 1
  fi
  git -C "$R" add -A && git -C "$R" commit -q -m "feat: add wyoming suite" || exit 1
}

echo "== W workflow run-step wiring =="
R="$T/wired"; mkrepo "$R" "$WF_RUN"
rc=0; out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD wyoming/test-x.sh 2>&1) || rc=$?
{ [ "$rc" -eq 0 ] && grep -qx 'ADDED-UNWIRED OK' <<<"$out"; } \
  && ok "W1 a suite a workflow run step names is wired" || no "W1 not wired (rc=$rc): $out"

R="$T/unwired"; mkrepo "$R" "$WF_OTHER"
rc=0; out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD wyoming/test-x.sh 2>&1) || rc=$?
{ [ "$rc" -eq 1 ] && grep -q 'UNWIRED wyoming/test-x.sh (suite)' <<<"$out"; } \
  && ok "W2 a suite no workflow names is still UNWIRED" || no "W2 (rc=$rc): $out"

R="$T/env-key"; mkrepo "$R" "$WF_ENV"
rc=0; out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD wyoming/test-x.sh 2>&1) || rc=$?
{ [ "$rc" -eq 1 ] && grep -q 'UNWIRED wyoming/test-x.sh (suite)' <<<"$out"; } \
  && ok "W3 a run key under env: is not a run step" || no "W3 (rc=$rc): $out"

R="$T/examples"; mkrepo "$R" "$WF_RUN" examples
rc=0; out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD wyoming/test-x.sh 2>&1) || rc=$?
{ [ "$rc" -eq 1 ] && grep -q 'UNWIRED wyoming/test-x.sh (suite)' <<<"$out"; } \
  && ok "W4 a workflow under .github/workflows/examples/ never runs" || no "W4 (rc=$rc): $out"

echo "== R runner classification =="
# shellcheck disable=SC2016 # literal runner source lines
mkrunnerrepo() {
  local R="$1" hdr="$2"
  mkdir -p "$R/scripts/testing" "$R/scripts/lint" "$R/scripts/handover" "$R/scripts/ci"
  cp "$CHECK" "$R/scripts/testing/check-added-unwired.sh"
  cp "$HERE/check-live-caller.sh" "$R/scripts/testing/check-live-caller.sh"
  cp "$HERE/../lint/ticket-ref-allow.tsv" "$R/scripts/lint/"
  cp "$HERE/../handover/suite-coverage.sh" "$R/scripts/handover/suite-coverage.sh"
  {
    echo 'SUITE_TIMEOUT=$(_suite_num SUITE_TIMEOUT "${SUITE_TIMEOUT:-600}" 600)'
    echo '_suite_timeout_for() {'; echo '  case "${1#./}" in'
    printf '%s\n' "$hdr"; echo "      printf '1' ;;"
    echo '    *)'; echo "      printf '%s' \"\$SUITE_TIMEOUT\" ;;"; echo '  esac'; echo '}'
    echo 'SKIP_LIST="'; echo 'scripts/zzz/test-z.sh  # x'; echo 'scripts/foo/test-skip.sh  # move to tier daily after stabilization'; echo '"'
    echo 'SUITE_TIER_DEFAULT="'; echo 'scripts/zzz/test-z.sh  extended  # x'; echo '"'
  } > "$R/scripts/ci/run-shell-tests.sh"
  printf 'scripts/foo/test-timing.sh\tdaily\ttiming\n' > "$R/scripts/ci/suite-tiers.tsv"
  git init -q -b main "$R" || exit 1
  git -C "$R" config user.email t@t || exit 1
  git -C "$R" config user.name t || exit 1
  git -C "$R" add -A && git -C "$R" commit -q -m "chore: base" || exit 1
  git -C "$R" checkout -q -b feat/x || exit 1
  mkdir -p "$R/scripts/foo" && printf '#!/usr/bin/env bash\n' > "$R/scripts/foo/test-y.sh" || exit 1
  cp "$R/scripts/foo/test-y.sh" "$R/scripts/foo/test-skip.sh" || exit 1
  cp "$R/scripts/foo/test-y.sh" "$R/scripts/foo/test-timing.sh" || exit 1
  git -C "$R" add -A && git -C "$R" commit -q -m "feat: add suite" || exit 1
}
R="$T/runner-ok"; mkrunnerrepo "$R" '    scripts/foo/test-y.sh)'
rc=0; out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD scripts/foo/test-y.sh 2>&1) || rc=$?
{ [ "$rc" -eq 0 ] && grep -qx 'ADDED-UNWIRED OK' <<<"$out"; } \
  && ok "R1 a suite the runner classifies is wired" || no "R1 (rc=$rc): $out"

rc=0; out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD scripts/foo/test-skip.sh 2>&1) || rc=$?
{ [ "$rc" -eq 1 ] && grep -q 'UNWIRED scripts/foo/test-skip.sh (suite)' <<<"$out"; } \
  && ok "R3 daily in the skip reason is not a daily schedule" || no "R3 (rc=$rc): $out"
rc=0; out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD scripts/foo/test-timing.sh 2>&1) || rc=$?
{ [ "$rc" -eq 0 ] && grep -qx 'ADDED-UNWIRED OK' <<<"$out"; } \
  && ok "R4 a real daily schedule is wired" || no "R4 (rc=$rc): $out"

R="$T/runner-bad"; mkrunnerrepo "$R" '    scripts/foo/test-y.sh)  # tier daily'
rc=0; out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD scripts/foo/test-y.sh 2>&1) || rc=$?
{ [ "$rc" -eq 1 ] && grep -q 'UNWIRED scripts/foo/test-y.sh (suite)' <<<"$out" && grep -q 'rc=2: .*unrecognised line' <<<"$out"; } \
  && ok "R2 a helper error that says 'tier daily' is not read as wired, and its line is shown" || no "R2 (rc=$rc): $out"

echo "== H test helpers: one definition with the ticket-key gate =="
H=HIMMEL
mkhelperrepo() {
  local R="$1" helper="$2" suite="$3"
  mkdir -p "$R/scripts/testing" "$R/scripts/lint" "$R/${helper%/*}"
  cp "$CHECK" "$R/scripts/testing/check-added-unwired.sh"
  cp "$HERE/check-live-caller.sh" "$R/scripts/testing/check-live-caller.sh"
  cp "$HERE/../lint/check-history-comments.sh" "$HERE/../lint/ticket-refs.awk" "$HERE/../lint/ticket-ref-allow.tsv" "$R/scripts/lint/"
  git init -q -b main "$R" || exit 1
  git -C "$R" config user.email t@t || exit 1
  git -C "$R" config user.name t || exit 1
  git -C "$R" add -A && git -C "$R" commit -q -m "chore: base" || exit 1
  git -C "$R" checkout -q -b feat/x || exit 1
  printf 'mk %s-1 Task "To Do"\n' "$H" > "$R/$helper" || exit 1
  # shellcheck disable=SC2016 # the suite's own source line, expanded when it runs
  [ -z "$suite" ] || printf '#!/usr/bin/env bash\n. "$(dirname "$0")/%s"\n' "${helper##*/}" > "$R/$suite" || exit 1
  git -C "$R" add -A && git -C "$R" commit -q -m "feat: add helper" || exit 1
}
R="$T/helper-testlib"; mkhelperrepo "$R" scripts/x/testlib-foo.sh scripts/x/test-foo.sh
rc=0; out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD scripts/x/testlib-foo.sh 2>&1) || rc=$?
{ [ "$rc" -eq 0 ] && grep -qx 'ADDED-UNWIRED OK' <<<"$out"; } \
  && ok "H1 a testlib- helper a suite sources is wired" || no "H1 (rc=$rc): $out"
rc=0; out=$(cd "$R" && bash scripts/lint/check-history-comments.sh --range main 2>&1) || rc=$?
[ "$rc" -eq 0 ] && ok "H2 the same testlib- helper's fixture key passes the ticket-key gate" || no "H2 (rc=$rc): $out"

R="$T/helper-underscore"; mkhelperrepo "$R" scripts/x/test_foo_lib.sh scripts/x/test-foo.sh
rc=0; out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD scripts/x/test_foo_lib.sh 2>&1) || rc=$?
{ [ "$rc" -eq 0 ] && grep -qx 'ADDED-UNWIRED OK' <<<"$out"; } \
  && ok "H3 a test_ helper (a test file to the ticket-key gate) a suite sources is wired" || no "H3 (rc=$rc): $out"
rc=0; out=$(cd "$R" && bash scripts/lint/check-history-comments.sh --range main 2>&1) || rc=$?
[ "$rc" -eq 0 ] && ok "H4 the same test_ helper's fixture key passes the ticket-key gate" || no "H4 (rc=$rc): $out"

R="$T/helper-orphan"; mkhelperrepo "$R" scripts/x/testlib-bar.sh ""
rc=0; out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD scripts/x/testlib-bar.sh 2>&1) || rc=$?
{ [ "$rc" -eq 1 ] && grep -q 'UNWIRED scripts/x/testlib-bar.sh (script)' <<<"$out"; } \
  && ok "H5 a testlib- helper no suite sources is still UNWIRED" || no "H5 (rc=$rc): $out"

R="$T/helper-norow"; mkhelperrepo "$R" scripts/x/testlib-foo.sh scripts/x/test-foo.sh
awk -F'\t' '$1 != "test"' "$HERE/../lint/ticket-ref-allow.tsv" > "$R/scripts/lint/ticket-ref-allow.tsv" || no "H6 setup: removing the test row failed"
rc=0; out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD scripts/x/testlib-foo.sh 2>&1) || rc=$?
{ [ "$rc" -eq 2 ] && grep -q 'no test row' <<<"$out"; } \
  && ok "H6 a rule list without the test row cannot evaluate (exit 2)" || no "H6 (rc=$rc): $out"

echo "== P proof runner wiring =="
R="$T/proof-wiring"; mkrepo "$R" ""
proof=scripts/proof/checks
ticket=ab9/42
flat=AB9-42
ordinary=scripts/ordinary.sh
mkdir -p "$R/$proof/ab9/nested" "$R/$proof/AB9" || exit 1
for path in "$proof/$ticket.sh" "$proof/ab9/other.sh" "$proof/ab9/nested/42.sh" "$proof/$ticket.mjs" "$proof/$flat.sh" "$proof/AB9/42.sh" "$ordinary"; do
  printf '\n' > "$R/$path" || exit 1
done
git -C "$R" add -A && git -C "$R" commit -qm "feat: add proof cases" || exit 1
without_runner=$(git -C "$R" rev-parse HEAD) || exit 1
printf '%s\n' 'CHECKS=scripts/another-directory' > "$R/scripts/proof/run.sh" || exit 1
git -C "$R" add -A && git -C "$R" commit -qm "feat: add runner for another directory" || exit 1
wrong_directory=$(git -C "$R" rev-parse HEAD) || exit 1
printf '# CHECKS=%s\n' "$proof" > "$R/scripts/proof/run.sh" || exit 1
git -C "$R" add -A && git -C "$R" commit -qm "fix: comment out the proof directory" || exit 1
commented_directory=$(git -C "$R" rev-parse HEAD) || exit 1
printf 'CHECKS=%s\n' "$proof" > "$R/scripts/proof/run.sh" || exit 1
git -C "$R" add -A && git -C "$R" commit -qm "fix: point runner at proof checks" || exit 1

rc=0; out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD "$proof/$ticket.sh" 2>&1) || rc=$?
{ [ "$rc" -eq 0 ] && grep -qx 'ADDED-UNWIRED OK' <<<"$out"; } \
  && ok "P1 the runner discovers a check at project/number" || no "P1 (rc=$rc): $out"

unwired_proof_case() {
  local ref="$1" path="$2" label="$3" rc=0 out
  out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh "$ref" "$path" 2>&1) || rc=$?
  { [ "$rc" -eq 1 ] && grep -qF "UNWIRED $path (script)" <<<"$out"; } \
    && ok "$label" || no "$label (rc=$rc): $out"
}
unwired_proof_case HEAD "$proof/ab9/other.sh" "P2 a non-numeric name is still UNWIRED"
unwired_proof_case HEAD "$proof/ab9/nested/42.sh" "P3 a deeper nested check is still UNWIRED"
unwired_proof_case HEAD "$proof/$ticket.mjs" "P4 a non-shell script is still UNWIRED"
unwired_proof_case "$without_runner" "$proof/$ticket.sh" "P5 a check without a runner at the ref is still UNWIRED"
unwired_proof_case HEAD "$ordinary" "P6 an ordinary unwired script is still UNWIRED"
unwired_proof_case "$wrong_directory" "$proof/$ticket.sh" "P7 a runner for a different directory leaves the check UNWIRED"
unwired_proof_case "$commented_directory" "$proof/$ticket.sh" "P8 a commented runner directory leaves the check UNWIRED"
unwired_proof_case HEAD "$proof/$flat.sh" "P9 the old flat key name is still UNWIRED"
unwired_proof_case HEAD "$proof/AB9/42.sh" "P10 an upper-case project directory is still UNWIRED"

echo "== Z evidence driver wiring =="
R="$T/driver-wiring"; mkrepo "$R" ""
drv=scripts/evidence/drivers
mkdir -p "$R/$drv/test" || exit 1
printf '\n' > "$R/$drv/test/1.sh" || exit 1
printf '\n' > "$R/$drv/x.sh" || exit 1
git -C "$R" add -A && git -C "$R" commit -qm "feat: add drivers" || exit 1
without_record=$(git -C "$R" rev-parse HEAD) || exit 1
mkdir -p "$R/scripts/evidence" || exit 1
printf '%s\n' 'DRIVERS=scripts/evidence/drivers' > "$R/scripts/evidence/record.sh" || exit 1
git -C "$R" add -A && git -C "$R" commit -qm "feat: add record" || exit 1

rc=0; out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD "$drv/test/1.sh" 2>&1) || rc=$?
{ [ "$rc" -eq 0 ] && grep -qx 'ADDED-UNWIRED OK' <<<"$out"; } \
  && ok "z1 a driver at project/number is wired by the DRIVERS line" || no "z1 (rc=$rc): $out"
unwired_proof_case "$without_record" "$drv/test/1.sh" "z2 a driver without the DRIVERS line is UNWIRED"
unwired_proof_case HEAD "$drv/x.sh" "z3 a driver not at project/number is UNWIRED"

echo "== C a .py file, a dead island and the standalone-cli line (which caller counts: test-check-live-caller.sh) =="
R="$T/live"
mkdir -p "$R/scripts/testing" "$R/scripts/lint" "$R/scripts/ci" "$R/scripts/handover" "$R/scripts/cr" "$R/scripts/tools" "$R/scripts/observability"
cp "$CHECK" "$R/scripts/testing/check-added-unwired.sh"
cp "$HERE/check-live-caller.sh" "$R/scripts/testing/check-live-caller.sh"
cp "$HERE/../lint/ticket-ref-allow.tsv" "$R/scripts/lint/"
printf 'bash scripts/handover/wired.sh\n' > "$R/scripts/ci/run-shell-tests.sh"
printf '#!/usr/bin/env bash\nbash scripts/ci/check-foo.sh\nbash scripts/tools/lonely-gate.sh\nbash scripts/tools/gate-x.sh\n' > "$R/scripts/handover/wired.sh"
printf '{"b":"scripts/cr/prefilter-rerank2.py"}\n' > "$R/scripts/observability/ledgers.json"
git init -q -b main "$R" || exit 1
git -C "$R" config user.email t@t || exit 1
git -C "$R" config user.name t || exit 1
git -C "$R" add -A && git -C "$R" commit -q -m "chore: base" || exit 1
git -C "$R" checkout -q -b feat/x || exit 1
printf '#!/usr/bin/env bash\n# standalone-cli: operator — run by hand when rotating keys\n:\n' > "$R/scripts/tools/opcli.sh"
printf '#!/usr/bin/env bash\n# standalone-cli: operator — run by hand when rotating keys\n:\n' > "$R/scripts/tools/opcli2.sh"
printf '#!/usr/bin/env bash\n# standalone-cli: chief — run by hand\n:\n' > "$R/scripts/tools/lonely-gate.sh"
printf '#!/usr/bin/env bash\n# standalone-cli: chief — run by hand\n:\n' > "$R/scripts/tools/gate-x.sh"
printf '#!/usr/bin/env bash\n# standalone-cli: operator — run by hand\n:\n' > "$R/scripts/ci/check-foo.sh"
printf '#!/usr/bin/env bash\n:\n' > "$R/scripts/tools/islandB.sh"
printf '#!/usr/bin/env bash\nbash scripts/tools/islandB.sh\n' > "$R/scripts/tools/islandA.sh"
printf 'x\n' > "$R/scripts/cr/prefilter-rerank2.py"
git -C "$R" add -A && git -C "$R" commit -q -m "feat: add tools" || exit 1

added() {
  local want="$1" label="$2" rc=0 out
  shift 2
  out=$(cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD "$@" 2>&1) || rc=$?
  [ "$rc" -eq "$want" ] && ok "$label" || no "$label (rc=$rc want $want): $out"
}
added 1 "C3 RED: the prefilter-rerank2.py shape (named only by ledgers.json) is UNWIRED" scripts/cr/prefilter-rerank2.py
added 1 "C9 GUARD (passes on main too): a dead island A -> B fails both" scripts/tools/islandA.sh scripts/tools/islandB.sh
added 0 "C14 GREEN: a standalone-cli: operator declaration on an ordinary name" scripts/tools/opcli.sh
added 1 "C15 RED: standalone-cli on scripts/ci/check-foo.sh is refused" scripts/ci/check-foo.sh
added 1 "C16b RED: standalone-cli on a gate- prefixed name is refused" scripts/tools/gate-x.sh
added 1 "C16 RED: standalone-cli on a *-gate.sh name is refused" scripts/tools/lonely-gate.sh
rc=0; out=$(cd "$R" && ADDED_UNWIRED_PR_BODY=$'## Summary\nx\n\nRemaining: the shadow rows accumulate after merge\n' bash scripts/testing/check-added-unwired.sh HEAD scripts/tools/opcli2.sh 2>&1) || rc=$?
{ [ "$rc" -eq 1 ] && grep -q 'accumulation' <<<"$out"; } \
  && ok "C17 RED: standalone-cli is refused when Remaining: promises accumulation" || no "C17 (rc=$rc): $out"
rc=0; out=$(cd "$R" && ADDED_UNWIRED_PR_BODY=$'Remaining: S3b judge proof bar and S3c ready-check wiring\n' bash scripts/testing/check-added-unwired.sh HEAD scripts/tools/opcli2.sh 2>&1) || rc=$?
[ "$rc" -eq 0 ] && ok "C18 GREEN: a plain Remaining: leaves the declaration valid" || no "C18 (rc=$rc): $out"

rc=0; out=$(cd "$R" && ADDED_UNWIRED_PR_BODY=$'## Summary\nx\n\n## Remaining:\n\nThe shadow rows accumulate after merge.\n\n## Notes\nok\n' bash scripts/testing/check-added-unwired.sh HEAD scripts/tools/opcli2.sh 2>&1) || rc=$?
{ [ "$rc" -eq 1 ] && grep -q 'accumulation' <<<"$out"; } \
  && ok "C19 RED: a ## Remaining: heading followed by a blank line still carries the accumulation promise" || no "C19 (rc=$rc): $out"
rc=0; out=$(cd "$R" && ADDED_UNWIRED_PR_BODY=$'## Remaining:\n\nS3b and S3c.\n\n## Notes\nshadow rows accumulate in a later PR\n' bash scripts/testing/check-added-unwired.sh HEAD scripts/tools/opcli2.sh 2>&1) || rc=$?
[ "$rc" -eq 0 ] && ok "C20 GREEN: text under a later heading is not the Remaining: section" || no "C20 (rc=$rc): $out"

echo "== L a hook library read by a script outside scripts/hooks =="
R="$T/hooklib"
mkdir -p "$R/scripts/testing" "$R/scripts/lint" "$R/scripts/tools" "$R/scripts/hooks/lib" "$R/.claude"
cp "$CHECK" "$R/scripts/testing/check-added-unwired.sh"
cp "$HERE/check-live-caller.sh" "$HERE/check-unwired-hooks.sh" "$R/scripts/testing/"
cp "$HERE/../lint/ticket-ref-allow.tsv" "$R/scripts/lint/"
printf '{"a":"bash scripts/tools/started.sh","b":"bash scripts/tools/remarks.sh"}\n' > "$R/.claude/settings.json"
printf '#!/usr/bin/env bash\n. scripts/hooks/lib/read-by-started.sh\n' > "$R/scripts/tools/started.sh"
printf '#!/usr/bin/env bash\n# . scripts/hooks/lib/in-a-comment.sh\n:\n' > "$R/scripts/tools/remarks.sh"
printf '#!/usr/bin/env bash\n. scripts/hooks/lib/read-by-unstarted.sh\n' > "$R/scripts/tools/unstarted.sh"
git init -q -b main "$R" || exit 1
git -C "$R" config user.email t@t || exit 1
git -C "$R" config user.name t || exit 1
mkdir -p "$R/scripts/other" || exit 1
printf '#!/usr/bin/env bash\n. scripts/hooks/lib/read-by-twin.sh\n' > "$R/scripts/other/started.sh" || exit 1
git -C "$R" add -A && git -C "$R" commit -q -m "chore: base" || exit 1
git -C "$R" checkout -q -b feat/x || exit 1
for n in read-by-started read-by-unstarted in-a-comment read-by-twin; do
  printf '#!/usr/bin/env bash\n:\n' > "$R/scripts/hooks/lib/$n.sh"
done
git -C "$R" add -A && git -C "$R" commit -q -m "feat: add libraries" || exit 1
added 0 "L1 GREEN: a library read by a script the settings start" scripts/hooks/lib/read-by-started.sh
added 1 "L2 GUARD (passes on main too): a reader the settings do not start" scripts/hooks/lib/read-by-unstarted.sh
added 1 "L3 GUARD (passes on main too): a started script that names it only in a comment" scripts/hooks/lib/in-a-comment.sh
added 1 "L4 GUARD (passes on main too): an unstarted reader with a started script's file name" scripts/hooks/lib/read-by-twin.sh

echo "== W browser tests the runner collects by folder and pattern =="
R="$T/pw"
mkdir -p "$R/scripts/testing" "$R/scripts/lint" "$R/scripts/ui/e2e" "$R/scripts/flat" "$R/scripts/dyn" "$R/scripts/plain" "$R/scripts/skip" "$R/scripts/narrow" "$R/scripts/one-line" "$R/scripts/unstarted" "$R/.github/workflows"
printf 'export default {\n  testDir: ".",\n  testMatch: "*.e2e.ts",\n  testIgnore: "draft*",\n};\n' > "$R/scripts/skip/playwright.config.ts"
printf 'export default {\n  testDir: ".",\n  testMatch: "login*.e2e.ts",\n};\n' > "$R/scripts/narrow/playwright.config.ts"
printf 'export default {\n  testDir: ".",\n  testMatch: "*.e2e.ts",\n  projects: [{ name: "a", testIgnore: "draft*" }],\n};\n' > "$R/scripts/one-line/playwright.config.ts"
printf 'export default {\n  testDir: ".",\n  testMatch: "*.e2e.ts",\n};\n' > "$R/scripts/unstarted/playwright.config.ts"
for n in ui/e2e flat dyn skip narrow one-line; do
  printf 'on: pull_request\njobs:\n  e2e:\n    runs-on: ubuntu-latest\n    steps:\n      - working-directory: scripts/%s\n        run: bunx playwright test\n' "$n" > "$R/.github/workflows/${n%%/*}.yml"
done
printf 'on: pull_request\njobs:\n  e2e:\n    runs-on: ubuntu-latest\n    steps:\n      # - run: cd scripts/unstarted\n      - run: cd scripts/elsewhere && bunx playwright test -c scripts/unstarted/other.config.ts\n' > "$R/.github/workflows/elsewhere.yml"
cp "$CHECK" "$HERE/check-live-caller.sh" "$R/scripts/testing/"
cp "$HERE/../lint/ticket-ref-allow.tsv" "$R/scripts/lint/"
printf '// no testIgnore here\nexport default {\n  testDir: "./specs",\n  testMatch: "*.e2e.ts",\n};\n' > "$R/scripts/ui/e2e/playwright.config.ts"
printf 'export default {\n  testDir: ".",\n  testMatch: "*.e2e.ts",\n};\n' > "$R/scripts/flat/playwright.config.ts"
printf 'export default {\n  testDir: ".",\n  testMatch: /e2e/,\n};\n' > "$R/scripts/dyn/playwright.config.ts"
git init -q -b main "$R" || exit 1
git -C "$R" config user.email t@t || exit 1
git -C "$R" config user.name t || exit 1
git -C "$R" add -A && git -C "$R" commit -q -m "chore: base" || exit 1
git -C "$R" checkout -q -b feat/x || exit 1
for n in ui/e2e/specs/in ui/e2e/specs/deep/under ui/e2e/other/out flat/flat dyn/dyn plain/plain skip/draft narrow/other one-line/draft unstarted/new; do
  mkdir -p "$R/scripts/${n%/*}" && printf 'export {}\n' > "$R/scripts/$n.e2e.ts"
done
printf 'export {}\n' > "$R/scripts/ui/e2e/specs/helper.ts"
git -C "$R" add -A && git -C "$R" commit -q -m "feat: add browser tests" || exit 1

added 0 "W1 a browser test in the runner's folder is collected" scripts/ui/e2e/specs/in.e2e.ts
added 0 "W2 and one in a folder below it" scripts/ui/e2e/specs/deep/under.e2e.ts
added 0 "W3 testDir . is the settings file's own folder" scripts/flat/flat.e2e.ts
added 1 "W4 a browser test outside the runner's folder is UNWIRED" scripts/ui/e2e/other/out.e2e.ts
added 1 "W5 a file in the folder that does not match the pattern is UNWIRED" scripts/ui/e2e/specs/helper.ts
added 1 "W6 a browser test with no settings file above it is UNWIRED" scripts/plain/plain.e2e.ts
added 1 "W7 a settings file whose pattern cannot be read collects nothing" scripts/dyn/dyn.e2e.ts
added 1 "W8 a settings file that leaves files out collects nothing" scripts/skip/draft.e2e.ts
added 1 "W9 a browser test whose name the pattern does not match is UNWIRED" scripts/narrow/other.e2e.ts
added 1 "W10 a settings file that leaves files out for one project collects nothing" scripts/one-line/draft.e2e.ts
added 1 "W11 a settings file no workflow starts the runner for collects nothing" scripts/unstarted/new.e2e.ts

echo
echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
