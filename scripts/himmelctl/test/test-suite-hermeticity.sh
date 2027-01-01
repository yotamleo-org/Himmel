#!/usr/bin/env bash
# test-suite-hermeticity.sh: structural guard; static checks that suites pin HOME and the two himmelctl paths for node children,
# plus an opt-in runtime canary. A static check cannot enumerate every leak shape.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

REPO_ROOT="$(git rev-parse --show-toplevel)"
REAL_TEST_DIR="$REPO_ROOT/scripts/himmelctl/test"

# shellcheck source=_hermetic-home.sh
# shellcheck disable=SC1091
. "$REAL_TEST_DIR/_hermetic-home.sh"

if command -v sha256sum >/dev/null 2>&1; then
  _sha256() { sha256sum "$1" | awk '{print $1}'; }
elif command -v shasum >/dev/null 2>&1; then
  _sha256() { shasum -a 256 "$1" | awk '{print $1}'; }
else
  echo "test-suite-hermeticity.sh: FATAL — neither sha256sum nor shasum found on PATH" >&2
  exit 1
fi

canary_snapshot() {
  local p
  for p in "$@"; do
    if [ -f "$p" ]; then _sha256 "$p"; else echo "ABSENT"; fi
  done
}

canary_run() {
  local p1="$1" p2="$2" p3="$3"; shift 3
  [ "$1" = "--" ] && shift
  local before after drift=0
  before=$(canary_snapshot "$p1" "$p2" "$p3")
  "$@"
  local rc=$?
  after=$(canary_snapshot "$p1" "$p2" "$p3")
  if [ "$before" != "$after" ]; then
    local paths=("$p1" "$p2" "$p3")
    local i=0
    while [ "$i" -lt 3 ]; do
      local b a
      b=$(printf '%s\n' "$before" | sed -n "$((i+1))p")
      a=$(printf '%s\n' "$after" | sed -n "$((i+1))p")
      if [ "$b" != "$a" ]; then
        echo "DRIFT ${paths[$i]}: $b -> $a"
        drift=1
      fi
      i=$((i+1))
    done
  fi
  [ "$drift" -eq 0 ] && [ "$rc" -eq 0 ]
}

check_real_canary() {
  local dir="$1"
  local sandbox
  sandbox=$(mktemp -d "${TMPDIR:-/tmp}/hermeticity-real-canary.XXXXXX") || return 1
  mkdir -p "$sandbox/.himmel" "$sandbox/.claude/himmel"
  local real_home="$HOME"
  [ -f "$real_home/.himmel/config.json" ] && cp "$real_home/.himmel/config.json" "$sandbox/.himmel/config.json"
  [ -f "$real_home/.claude/himmel/state.json" ] && cp "$real_home/.claude/himmel/state.json" "$sandbox/.claude/himmel/state.json"
  [ -f "$real_home/.claude/himmel/install-profile.json" ] && cp "$real_home/.claude/himmel/install-profile.json" "$sandbox/.claude/himmel/install-profile.json"
  local p1="$sandbox/.himmel/config.json"
  local p2="$sandbox/.claude/himmel/state.json"
  local p3="$sandbox/.claude/himmel/install-profile.json"
  local r1="$real_home/.himmel/config.json"
  local r2="$real_home/.claude/himmel/state.json"
  local r3="$real_home/.claude/himmel/install-profile.json"
  local f base before after realBefore realAfter rc=0 suite_rc total=0 crashed=0
  local crashed_names=()
  for f in "$dir"/*.sh; do
    [ -f "$f" ] || continue
    base="$(basename "$f")"
    [ "$base" = "_hermetic-home.sh" ] && continue
    [ "$base" = "test-suite-hermeticity.sh" ] && continue
    total=$((total+1))
    before=$(canary_snapshot "$p1" "$p2" "$p3")
    realBefore=$(canary_snapshot "$r1" "$r2" "$r3")
    HOME="$sandbox" \
      HIMMELCTL_CACHE_DIR="$sandbox/.claude/himmel" \
      HIMMEL_LUNA_CONFIG_PATH="$sandbox/.himmel/config.json" \
      bash "$f" >/dev/null 2>&1
    suite_rc=$?
    after=$(canary_snapshot "$p1" "$p2" "$p3")
    realAfter=$(canary_snapshot "$r1" "$r2" "$r3")
    if [ "$before" != "$after" ]; then
      echo "REAL-CANARY DRIFT (sandbox) while running $base: one of config.json/state.json/install-profile.json moved inside the sandbox"
      rc=1
    fi
    if [ "$realBefore" != "$realAfter" ]; then
      echo "REAL-CANARY DRIFT (OPERATOR'S REAL FILES) while running $base: one of ~/.himmel/config.json, ~/.claude/himmel/state.json, ~/.claude/himmel/install-profile.json moved -- $base escaped the sandbox and wrote to the operator's real home (caught read-only, never watched via a write)"
      rc=1
    fi
    if [ "$suite_rc" -ne 0 ]; then
      crashed=$((crashed+1))
      crashed_names+=("$base")
    fi
  done
  if [ "$crashed" -gt 0 ]; then
    echo "REAL-CANARY VACUITY: $crashed/$total suite(s) exited non-zero inside the sandbox and never reached whatever code would have written -- a suite that crashes early yields NO hermeticity evidence for the code it never ran, the same 'stayed clean' shape as a suite that genuinely never writes. Not counted as a failure here (suite PASS/FAIL is run-shell-tests.sh's job), but a canary PASS over this corpus does not vouch for these: ${crashed_names[*]}"
    if [ "$total" -gt 0 ] && [ "$crashed" -eq "$total" ]; then
      echo "REAL-CANARY NO EVIDENCE: all $total/$total suite(s) crashed before writing anything -- refusing to report PASS over zero evidence"
      rc=1
    fi
  fi
  rm -rf "$sandbox"
  return "$rc"
}

check_sources_helper() {
  local dir="$1"
  local f base missing=()
  for f in "$dir"/*.sh; do
    [ -f "$f" ] || continue
    base="$(basename "$f")"
    [ "$base" = "_hermetic-home.sh" ] && continue
    [ "$base" = "test-suite-hermeticity.sh" ] && continue
    if grep -qE '(^|[^A-Za-z_])HOME=' "$f" && ! grep -qE '^[[:space:]]*(\.|source)[[:space:]]+.*_hermetic-home\.sh' "$f"; then
      missing+=("$base")
    fi
  done
  if [ "${#missing[@]}" -gt 0 ]; then
    echo "MISSING _hermetic-home.sh source line: ${missing[*]}"
    return 1
  fi
  return 0
}

check_dir() {
  local dir="$1"
  python3 - "$dir" << 'PYEOF'
import re, sys, glob, os

target = sys.argv[1]
violations_total = 0
checked = 0
offenders = set()

for path in sorted(glob.glob(os.path.join(target, '*.sh'))):
    # Self-exclude: this guard's own docstring and embedded fixture heredocs
    # (case a/b/c below) deliberately CONTAIN the "$node_bin" "$wizard" idiom
    # as example/fixture text, not a real invocation of anything -- scanning
    # this file would be checking prose, not code.
    if os.path.basename(path) in ('test-suite-hermeticity.sh', '_hermetic-home.sh'):
        continue
    checked += 1
    with open(path, encoding='utf-8', errors='replace') as f:
        raw_lines = f.readlines()
    full_text = ''.join(raw_lines)

    # The path helper winpath() is gone. A call to it gives an empty value, and an
    # empty HIMMELCTL_CACHE_DIR falls through to the operator's real home.
    if re.search(r'(\$\(|`)\s*winpath\b', full_text):
        violations_total += 1
        offenders.add(os.path.basename(path))
        print(f'WINPATH-UNDEFINED in {path}: uses $(winpath ...), which is gone; write the plain path')

    groups = []
    i = 0
    n = len(raw_lines)
    while i < n:
        start = i
        while raw_lines[i].rstrip('\n').endswith('\\') and i + 1 < n:
            i += 1
        groups.append((start, i + 1))
        i += 1

    for (start, end) in groups:
        block = raw_lines[start:end]
        text = ''.join(block)
        # Only a REAL subprocess invocation of bin.js counts -- "$node_bin"
        # immediately followed by "$wizard" is the idiom every suite in this
        # directory uses to spawn it; a bare "$wizard" mention (a
        # file-existence check, or a static grep/awk/cat over bin.js's own
        # source text) is not an invocation and is correctly excluded (its
        # content never runs).
        if not re.search(r'"\$node_bin"\s+"\$wizard"', text):
            continue
        has_cache = 'HIMMELCTL_CACHE_DIR=' in text
        has_luna = 'HIMMEL_LUNA_CONFIG_PATH=' in text
        missing = []
        if not has_cache:
            missing.append('HIMMELCTL_CACHE_DIR')
        if not has_luna:
            missing.append('HIMMEL_LUNA_CONFIG_PATH')
        if not missing:
            continue
        violations_total += 1
        offenders.add(os.path.basename(path))
        print(f'MISSING {"+".join(missing)} in {path}:{start+1}: {block[0].strip()[:110]}')

print('---')
print(f'hermeticity check: {checked} suites scanned in {target}, '
      f'{len(offenders)} with uncovered bin.js invocations ({violations_total} invocation(s))')
if offenders:
    print('OFFENDING SUITES: ' + ' '.join(sorted(offenders)))
    sys.exit(1)
PYEOF
}

if [ "${1-}" != "" ]; then
  check_dir "$1"
  exit $?
fi

fail() { echo "FAIL: $*" >&2; exit 1; }

command -v node >/dev/null 2>&1 || fail "node required"

work=$(mktemp -d "${TMPDIR:-/tmp}/suite-hermeticity-selftest.XXXXXX") || fail "mktemp -d failed"
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/bad"
cat > "$work/bad/test-fake-noniso.sh" << 'EOF'
#!/usr/bin/env bash
# Deliberately non-isolated: HOME= alone, no HIMMELCTL_CACHE_DIR or
# HIMMEL_LUNA_CONFIG_PATH -- the exact pattern this guard exists to catch.
wizard="$repo_root/scripts/himmelctl/bin.js"
out=$(PATH="$c" HOME="$h" HIMMELCTL_INTERACTIVE=0 \
      "$node_bin" "$wizard" install --dry-run </dev/null 2>&1); rc=$?
EOF
set +e
badOut=$(check_dir "$work/bad" 2>&1); badRc=$?
set -e
[ "$badRc" -ne 0 ] \
  || fail "case a: a deliberately non-isolated fixture must FAIL the check (got rc=0): $badOut"
grepq "$badOut" 'MISSING HIMMELCTL_CACHE_DIR+HIMMEL_LUNA_CONFIG_PATH' \
  || fail "case a: expected fixture to be flagged for BOTH missing vars: $badOut"
echo "ok: case a — positive control: a non-isolated bin.js invocation IS flagged"

mkdir -p "$work/good"
cat > "$work/good/test-fake-iso.sh" << 'EOF'
#!/usr/bin/env bash
# Properly isolated: both seams redirected into the suite's own work dir.
wizard="$repo_root/scripts/himmelctl/bin.js"
out=$(PATH="$c" HOME="$h" HIMMELCTL_CACHE_DIR="$h.cache" \
      HIMMEL_LUNA_CONFIG_PATH="$h.cache/luna-config.json" HIMMELCTL_INTERACTIVE=0 \
      "$node_bin" "$wizard" install --dry-run </dev/null 2>&1); rc=$?
EOF
set +e
goodOut=$(check_dir "$work/good" 2>&1); goodRc=$?
set -e
[ "$goodRc" -eq 0 ] \
  || fail "case b: a properly isolated fixture must PASS (got rc=$goodRc): $goodOut"
echo "ok: case b — negative control: a fully-isolated bin.js invocation is NOT flagged"

mkdir -p "$work/empty"
cat > "$work/empty/test-fake-noinvoke.sh" << 'EOF'
#!/usr/bin/env bash
# Never spawns bin.js -- just a static reference (file-existence check),
# which must NOT be mistaken for an invocation.
wizard="$repo_root/scripts/himmelctl/bin.js"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
EOF
set +e
emptyOut=$(check_dir "$work/empty" 2>&1); emptyRc=$?
set -e
[ "$emptyRc" -eq 0 ] \
  || fail "case c: a suite that never spawns bin.js must not be flagged (got rc=$emptyRc): $emptyOut"
echo "ok: case c — a bare \$wizard reference (existence check) is not mistaken for an invocation"

mkdir -p "$work/nowinpath"
cat > "$work/nowinpath/test-fake-nowinpath.sh" << 'EOF'
#!/usr/bin/env bash
# Both vars are assigned, but through a helper that no longer exists, so both
# resolve empty at runtime.
wizard="$repo_root/scripts/himmelctl/bin.js"
out=$(PATH="$c" HOME="$h" HIMMELCTL_CACHE_DIR="$(winpath "$h.cache")" \
      HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h.cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      "$node_bin" "$wizard" install --dry-run </dev/null 2>&1); rc=$?
EOF
set +e
nowpOut=$(check_dir "$work/nowinpath" 2>&1); nowpRc=$?
set -e
[ "$nowpRc" -ne 0 ] \
  || fail "case c2: a file using \$(winpath ...) must FAIL even with both vars textually present (got rc=0): $nowpOut"
grepq "$nowpOut" 'WINPATH-UNDEFINED' \
  || fail "case c2: expected a WINPATH-UNDEFINED finding (got: $nowpOut)"
echo "ok: case c2 — positive control: \$(winpath ...) is flagged even though both vars are textually present"
for call in "\$( winpath h)" "\$(winpath"$'\t'"h)" "\`winpath h\`"; do
  printf '#!/usr/bin/env bash\nx="%s"\n' "$call" > "$work/nowinpath/test-fake-nowinpath.sh"
  set +e
  nowpOut=$(check_dir "$work/nowinpath" 2>&1); nowpRc=$?
  set -e
  { [ "$nowpRc" -ne 0 ] && grepq "$nowpOut" 'WINPATH-UNDEFINED'; } \
    || fail "case c2: the call $call must be flagged too (rc=$nowpRc): $nowpOut"
done
echo "ok: case c2 — the call is flagged with other spacing and in backticks"

set +e
realOut=$(check_dir "$REAL_TEST_DIR" 2>&1); realRc=$?
set -e
[ "$realRc" -eq 0 ] \
  || fail "case d: $REAL_TEST_DIR has uncovered bin.js invocations (run \`test-suite-hermeticity.sh $REAL_TEST_DIR\` for details):
$realOut"
echo "ok: case d — every scripts/himmelctl/test/*.sh bin.js invocation sets both HIMMELCTL_CACHE_DIR and HIMMEL_LUNA_CONFIG_PATH"

fakeReal="$work/canary-real"; mkdir -p "$fakeReal"
p1="$fakeReal/config.json" p2="$fakeReal/state.json" p3="$fakeReal/install-profile.json"
echo '{"seed":true}' > "$p1"
echo '{"seed":true}' > "$p2"
leaky_suite() { echo '{"leaked":"fixture-answer-set"}' > "$p3"; }
set +e
canaryOut=$(canary_run "$p1" "$p2" "$p3" -- leaky_suite 2>&1); canaryRc=$?
set -e
[ "$canaryRc" -ne 0 ] \
  || fail "case e: the canary must FAIL when a targeted file transitions absent->present (got rc=0)"
grepq "$canaryOut" -F "DRIFT $p3: ABSENT ->" \
  || fail "case e: expected a DRIFT line naming $p3's absent->present transition (got: $canaryOut)"
grepq "$canaryOut" -F "DRIFT $p1" \
  && fail "case e: p1 was never touched by leaky_suite -- must not be reported as drifted (got: $canaryOut)"
echo "ok: case e — positive control: the canary catches a write check_dir()'s idiom-matcher cannot see, including absent->present"

clean_suite() { :; }
set +e
canaryCleanOut=$(canary_run "$p1" "$p2" "$p3" -- clean_suite 2>&1); canaryCleanRc=$?
set -e
[ "$canaryCleanRc" -eq 0 ] \
  || fail "case f: the canary must PASS when nothing changed (got rc=$canaryCleanRc): $canaryCleanOut"
echo "ok: case f — negative control: the canary is silent when the three targets don't move"

mkdir -p "$work/nosrc"
cat > "$work/nosrc/test-fake-nosource.sh" << 'EOF'
#!/usr/bin/env bash
# Sets a fake HOME but never sources the shared hermetic-env helper --
# its writes reach the real install record.
h="$(mktemp -d "${TMPDIR:-/tmp}/nosource-fixture.XXXXXX")" || exit 1
out=$(HOME="$h" node -e "console.log(1)")
EOF
set +e
nosrcOut=$(check_sources_helper "$work/nosrc" 2>&1); nosrcRc=$?
set -e
[ "$nosrcRc" -ne 0 ] \
  || fail "case g: a suite faking HOME without sourcing the helper must FAIL (got rc=0): $nosrcOut"
echo "ok: case g — a suite that fakes HOME without sourcing _hermetic-home.sh is flagged"

mkdir -p "$work/mentiononly"
cat > "$work/mentiononly/test-fake-mention-only.sh" << 'EOF'
#!/usr/bin/env bash
# NOTE: the install record comes from _hermetic-home.sh in this directory -- see
# that file for details. (This comment is the ONLY mention in this fixture; there
# is no actual `.`/`source` line below.)
h="$(mktemp -d "${TMPDIR:-/tmp}/mention-only-fixture.XXXXXX")" || exit 1
out=$(HOME="$h" node -e "console.log(1)")
EOF
set +e
mentionOut=$(check_sources_helper "$work/mentiononly" 2>&1); mentionRc=$?
set -e
[ "$mentionRc" -ne 0 ] \
  || fail "case g3: a suite faking HOME with only a COMMENT mentioning _hermetic-home.sh (no actual source line) must FAIL (got rc=0): $mentionOut"
grepq "$mentionOut" -F 'test-fake-mention-only.sh' \
  || fail "case g3: expected the offending file named: $mentionOut"
echo "ok: case g3 — positive control: a suite that fakes HOME and only MENTIONS the helper in a comment (never sources it) is flagged"

mkdir -p "$work/divergent"
cat > "$work/divergent/test-fake-divergent.sh" << 'EOF'
#!/usr/bin/env bash
# Writes into the home folder it is given.
node -e "
const fs = require('fs');
const path = require('path');
const os = require('os');
const dir = path.join(os.homedir(), '.claude', 'himmel');
fs.mkdirSync(dir, { recursive: true });
fs.writeFileSync(path.join(dir, 'install-profile.json'), JSON.stringify({leaked:true}));
"
EOF
cat > "$work/divergent/test-fake-crashes.sh" << 'EOF'
#!/usr/bin/env bash
# Crashes before writing anything -- this is what a genuinely vacuous canary
# run looks like: it "stays clean" only because it never got far enough to
# write, not because it is hermetic.
exit 1
EOF
set +e
divergentOut=$(check_real_canary "$work/divergent" 2>&1); divergentRc=$?
set -e
[ "$divergentRc" -ne 0 ] \
  || fail "case h: check_real_canary must FAIL when a suite writes cacheDir()/install-profile.json (got rc=0)"
grepq "$divergentOut" -F 'test-fake-divergent.sh' \
  || fail "case h: expected the offending file named: $divergentOut"
grepq "$divergentOut" -iF 'vacuity' \
  || fail "case h: expected a VACUITY line for the crashed sibling suite: $divergentOut"
grepq "$divergentOut" -F 'test-fake-crashes.sh' \
  || fail "case h: expected the crashed suite named in the vacuity line: $divergentOut"
echo "ok: case h — positive control: check_real_canary()'s sandbox fires on a write into the home folder, the real operator files were never WRITTEN to prove it (watched read-only as a tripwire, per round 5, but this fixture never touches them), and a sibling suite that crashed before writing anything is called out by name as vacuous evidence rather than silently read as clean"

mkdir -p "$work/allcrash"
cat > "$work/allcrash/test-fake-crash-a.sh" << 'EOF'
#!/usr/bin/env bash
exit 1
EOF
cat > "$work/allcrash/test-fake-crash-b.sh" << 'EOF'
#!/usr/bin/env bash
exit 1
EOF
set +e
allcrashOut=$(check_real_canary "$work/allcrash" 2>&1); allcrashRc=$?
set -e
[ "$allcrashRc" -ne 0 ] \
  || fail "case h2: check_real_canary must FAIL when every suite in the corpus crashed (zero evidence) (got rc=0): $allcrashOut"
grepq "$allcrashOut" -iF 'no evidence' \
  || fail "case h2: expected a NO-EVIDENCE / refuse-to-certify line (got: $allcrashOut)"
echo "ok: case h2 — positive control: check_real_canary() refuses to certify PASS when every suite in the corpus crashed and produced zero hermeticity evidence"

set +e
srcOut=$(check_sources_helper "$REAL_TEST_DIR" 2>&1); srcRc=$?
set -e
[ "$srcRc" -eq 0 ] \
  || fail "case g(real): $REAL_TEST_DIR has suites faking HOME without sourcing _hermetic-home.sh: $srcOut"
echo "ok: case g(real) — every scripts/himmelctl/test/*.sh that fakes HOME sources _hermetic-home.sh"

if [ "${HERMETICITY_REAL_CANARY:-0}" = "1" ]; then
  set +e
  realCanaryOut=$(check_real_canary "$REAL_TEST_DIR" 2>&1); realCanaryRc=$?
  set -e
  [ "$realCanaryRc" -eq 0 ] \
    || fail "case g(real canary): running the real suite corpus wrote outside its sandbox: $realCanaryOut"
  [ -n "$realCanaryOut" ] && echo "$realCanaryOut"
  echo "ok: case g(real canary) — behavioral canary: every real suite in $REAL_TEST_DIR actually ran (against a sandbox seeded from the three real files, never the live ones), and none wrote outside it (HERMETICITY_REAL_CANARY=1)"
  ran_real_canary=1
else
  echo "SKIP: case g(real canary) — the sandboxed real-suite-corpus canary is opt-in (HERMETICITY_REAL_CANARY=1); this run only proves the synthetic canary mechanism (case e/f/h) and the static check, NOT that running the real corpus stays inside its sandbox -- run with HERMETICITY_REAL_CANARY=1, or scripts/ci/run-shell-tests.sh scripts/himmelctl with a before/after sha256 of the three real files, for that proof"
  ran_real_canary=0
fi

if [ "$ran_real_canary" -eq 1 ]; then
  echo "ok - hermeticity guard fires on a bad fixture, stays silent on a good one, the synthetic AND sandboxed-real canaries both catch what the static check can't, and the real suite tree is clean across ALL layers, including the sandboxed real-suite-corpus run (HERMETICITY_REAL_CANARY=1)"
else
  echo "ok - hermeticity guard fires on a bad fixture, stays silent on a good one, and the synthetic canary catches what the static check can't (case h) -- the sandboxed real-suite-corpus canary (case g(real canary)) was SKIPPED this run (opt-in via HERMETICITY_REAL_CANARY=1), so this PASS does NOT itself prove the real suite corpus stays inside its sandbox, only that every layer which DID run is clean"
fi
