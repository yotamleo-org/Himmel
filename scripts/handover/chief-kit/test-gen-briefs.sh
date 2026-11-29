#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in the pass/fail reporting lines, as in test-brief-lint.sh
# test-gen-briefs.sh — Exercises gen-briefs.py on a fixture workers
# JSON: the briefs it writes pass brief-lint.sh (the arming-time check
# headed-arm-worker runs), the launcher carries the hook-integrity bypass export
# only for hook=true, bad input is refused, nothing is overwritten. The worktree
# step is stubbed (GEN_BRIEFS_WORKTREE_CMD) and every path is a fixture: no real
# bucket, worktree or launch. GEN_BRIEFS overrides the script under test (the
# RED control: a missing script fails every row). bash 3.2-safe.
#
# Run: bash scripts/handover/chief-kit/test-gen-briefs.sh
set -u
KP=HIMMEL
export UNGUARDED_LAUNCH_OK=1
unset CLAUDE_GLM_CONFIG_DIR  # the classifier reads it for its claude-glm lists: an inherited one would redirect every salus row
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${GEN_BRIEFS:-$HERE/gen-briefs.py}"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3')" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1 (found '$3')" ;; *) pass "$1" ;; esac; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/gen-briefs-test.XXXXXX")" || exit 1
# Physical path: gen-briefs.py resolves a relative --repo through getcwd, which names /private/var/... on macOS, not the logical TMPDIR.
WORK="$(cd "$WORK" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home-top"; mkdir -p "$HOME" "$WORK/handovers" "$WORK/h" "$WORK/hr"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY
arm_manifest() {
    local m="$1/chief.fleet.json"
    [ -f "$m" ] || { bash "$HERE/fleet-manifest.sh" control init "$m" --target 4 && bash "$HERE/fleet-manifest.sh" control set "$m" --mode active --expect-gen 1; } >/dev/null 2>&1
    bash "$HERE/fleet-manifest.sh" add "$m" "$2" --lane native --pending >/dev/null 2>&1
    printf '%s' "$m"
}
BUCKET="$WORK/bucket"; REPO="$WORK/repo"; mkdir -p "$REPO"
# No bus identity, so relay-batch never reaches the real himmel-bus store.
unset HIMMEL_BUS_NAME
export HIMMEL_CORE_CHECK_BATCH=off

cat > "$WORK/wt.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$WT_LOG"
w="$PWD/.claude/worktrees/$(printf '%s' "$1" | tr / +)"; mkdir -p "$w"
[ ! -e "$PWD/.git" ] || printf 'gitdir: %s\n' "$PWD/.git" > "$w/.git"
[ "$1" = "fix/fail-me" ] && exit 1
echo "created worktree $1"
EOF
chmod +x "$WORK/wt.sh"
export WT_LOG="$WORK/wt.log" GEN_BRIEFS_WORKTREE_CMD="$WORK/wt.sh"
export GEN_BRIEFS_MIRROR="$WORK/mirror"; mkdir -p "$GEN_BRIEFS_MIRROR"  # the proof check reads this fixture mirror, never the real one
export TICKET_STATUS_STATE_DIR="$WORK/state-empty"  # the partial-merge block reads status-events.jsonl here, never the real one
mkdir -p "$WORK/state-empty"; : > "$WORK/state-empty/status-events.jsonl"
printf '#!/usr/bin/env bash\nexit 1\n' > "$WORK/gh-down.sh"; chmod +x "$WORK/gh-down.sh"
export GEN_BRIEFS_GH_CMD="$WORK/gh-down.sh"
export GEN_BRIEFS_NO_WT_CHECK=1 # the older rows use a fixture --repo with no real worktrees; the bucket and worktree-guard rows unset it
# The core gate asks the jira CLI (release core-check, spec-check) per key. This suite points GEN_BRIEFS_JIRA_CLI at a
# fixture stand-in over the fixture mirror, so it needs no built scripts/jira/dist (untracked, absent in CI).
mkdir -p "$WORK/stub-jira"
cat > "$WORK/stub-jira/index.js" <<'EOF'
const fs = require('fs');
const a = process.argv.slice(2);
const opt = (n) => { const i = a.indexOf(n); return i < 0 ? null : a[i + 1]; };
const mirror = opt('--mirror');
const ticket = (k) => {
  let t;
  try { t = fs.readFileSync(mirror + '/' + k + '.md', 'utf8'); } catch (e) { return null; }
  const f = (n) => ((t.match(new RegExp('^' + n + ': (.*)$', 'm')) || [])[1] || '').replace(/"/g, '');
  return { type: f('type'), prio: f('priority'), labels: f('labels') };
};
if (a[0] === 'release' && a[1] === 'core-check') {
  const paths = (opt('--paths') || '').split(',').filter(Boolean);
  const abs = paths.find((p) => p.startsWith('/'));  // the real CLI throws on an absolute --paths (core.ts expandPaths)
  if (abs) { console.error('release core-check: --paths takes repository-relative paths; ' + abs + ' is absolute'); process.exit(1); }
  const hit =paths.find((p) => /^(scripts\/handover\/|marketplace\/plugins\/himmel-bus\/)/.test(p));
  for (const k of a.slice(a.indexOf('--key') + 1)) {
    const t = ticket(k);
    if (!t) console.log((fs.existsSync(process.env.CG_STUB_UNKNOWN + '/' + k) ? 'UNKNOWN ' : 'NOT-CORE ') + k);  // only a key the suite marks is a mirror miss
    else if (t.labels.includes('core') && !hit && a.includes('--docs-only') && paths.length > 0 && paths.every((p) => p.startsWith('docs/') || p.endsWith('.md'))) console.log('BYPASS ' + k + ' design label-only core ticket, docs-only Writes');
    else if (fs.existsSync(process.env.CG_STUB_NEEDS + '/' + k)) process.stdout.write(fs.readFileSync(process.env.CG_STUB_GOLDEN, 'utf8'));
    else if (t.type === 'Bug' && /^(Highest|Blocker)$/.test(t.prio)) console.log('BYPASS ' + k + ' emergency Bug at ' + t.prio);
    else if (t.type === 'Bug') console.log('BYPASS ' + k + ' bug a Bug is not gated');
    else if (hit) console.log('CORE ' + k + ' ' + hit);
    else if (t.labels.includes('core')) console.log('CORE ' + k + ' label core');
    else console.log('NOT-CORE ' + k);
  }
} else if (a[0] === 'release' && a[1] === 'spec-check') {
  let missing = 0;
  for (const k of a.slice(a.indexOf('--mirror') + 2)) {
    let r = '';
    if (process.env.CG_STUB_SPECLINE && fs.existsSync(process.env.CG_STUB_SPECLINE + '/' + k)) { console.log(fs.readFileSync(process.env.CG_STUB_SPECLINE + '/' + k, 'utf8').trim()); continue; }
    try { r = fs.readFileSync(process.env.CG_STUB_SIGNED + '/' + k, 'utf8').trim(); } catch (e) { missing = 1; }
    console.log(r ? 'SPEC ok ' + k + ' ' + r : 'NO-SPEC ' + k);
  }
  process.exit(missing);
} else if (a[0] === 'release' && a[1] === 'bucket-check') {
  for (const k of a.slice(a.indexOf('--mirror') + 2)) console.log('IN ' + k + ' current=v1.1.3 via=mirror');
} else if (a[0] === 'mirror') {
  if (process.env.MIRROR_LOG) fs.appendFileSync(process.env.MIRROR_LOG, 'mirror ' + a.join(' ') + ' project=' + process.env.JIRA_PROJECT_KEY + '\n');
  const src = process.env.MIRROR_FRESH;
  if (src && fs.existsSync(src)) for (const f of fs.readdirSync(src)) fs.copyFileSync(src + '/' + f, opt('--root') + '/' + f);
} else if (a[0] === 'live-test' && a[1] === '--json') {
  if (process.env.LT_STUB_RC) { console.error('stub jira: live-test failed'); process.exit(Number(process.env.LT_STUB_RC)); }
  process.stdout.write(fs.readFileSync(process.env.LT_STUB_FILE || (process.env.LT_FIXTURES + '/live-test-none.json'), 'utf8'));
} else {
  console.error('stub jira: unknown command ' + a.join(' '));
  process.exit(2);
}
EOF
export GEN_BRIEFS_JIRA_CLI="$WORK/stub-jira/index.js" CG_STUB_SIGNED="$WORK/cg-signed" CG_STUB_UNKNOWN="$WORK/cg-unknown"; mkdir -p "$CG_STUB_UNKNOWN"
LT_FIXTURES="$(cd "$HERE/../../jira/src/fixtures" && pwd)"; export LT_FIXTURES
export CG_STUB_NEEDS="$WORK/cg-needs" CG_STUB_GOLDEN="$HERE/../../jira/src/release/fixtures/bypass-needs-spec.line"; mkdir -p "$CG_STUB_NEEDS"
# brief-lint.sh (run on every generated brief, and by the launcher) asks the same stand-in over the same fixture mirror
export BRIEF_LINT_JIRA_CLI="$GEN_BRIEFS_JIRA_CLI" BRIEF_LINT_MIRROR="$GEN_BRIEFS_MIRROR"
cat > "$WORK/stub-route.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$ROUTE_LOG"
case "$1" in
fold-list)
    b="$(basename "$3")"
    if [ -f "$ROUTE_STUB/$b.fail" ]; then cat "$ROUTE_STUB/$b.fail" >&2; exit 1; fi
    [ ! -f "$ROUTE_STUB/$b.fold" ] || cat "$ROUTE_STUB/$b.fold" ;;
round-status)
    if [ -f "$ROUTE_STUB/$2.fail" ]; then cat "$ROUTE_STUB/$2.fail" >&2; exit 1; fi
    if [ -f "$ROUTE_STUB/$2.json" ]; then cat "$ROUTE_STUB/$2.json"; else printf '{"key":"%s","spec":1,"plan":0,"writer":1,"next":"full","why":"spec round 2: full; plan round 1: full"}\n' "$2"; fi ;;
*) echo "stub route: unknown verb $*" >&2; exit 2 ;;
esac
EOF
chmod +x "$WORK/stub-route.sh"
export GEN_BRIEFS_ROUTE_CMD="$WORK/stub-route.sh" ROUTE_LOG="$WORK/route.log" ROUTE_STUB="$WORK/route-stub"; mkdir -p "$ROUTE_STUB"

cat > "$WORK/workers.json" <<'EOF'
[
 {"label":"N901","completes":"yes","keys":["HIMMEL-9001"],"slug":"plain-fix","branch":"fix/himmel-9001-plain-fix","title":"a plain fix","desc":"fix the plain thing","why":"it is broken","prior":"HIMMEL-9000 (the earlier fix). Source: `git log -3 -- scripts/x`.","writes":"scripts/x/","scope":"`scripts/x/`","scope_short":"scripts/x","commit":"fix(x): [HIMMEL-9001] fix the plain thing"},
 {"label":"N902","completes":"yes","keys":["HIMMEL-9002","HIMMEL-9003"],"slug":"hook-fix","branch":"fix/himmel-9002-hook-fix","title":"a hook fix","desc":"fix the hook thing","why":"the hook is broken","prior":"none found (qmd jira-himmel hook thing)","writes":"scripts/hooks/h.sh","scope":"`scripts/hooks/h.sh`","scope_short":"h.sh","hook":true,"judge":true,"env":true,"commit":"fix(hooks): [HIMMEL-9002] fix the hook","extra":"GREEN controls stay."}
]
EOF

run() { python3 "$SUT" "$WORK/workers.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$BUCKET" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/w" --deadline 1791475000 "$@"; }

out="$(run --manifest "$BUCKET/fleet.json" 2>&1)"; rc=$?
[ "$rc" = 0 ] && pass "a valid workers file generates (rc 0)" || fail "rc=$rc: $out"
D1="$BUCKET/HIMMEL-9001-N901-plain-fix-2026-10-08.md"
D2="$BUCKET/HIMMEL-9002-N902-hook-fix-2026-10-08.md"
[ -f "$D1" ] && [ -f "$D2" ] && pass "one brief per worker, named <KEY>-<label>-<slug>-<date>.md" || fail "briefs missing in $BUCKET"
bash "$HERE/brief-lint.sh" "$D1" 2>"$WORK/lint1.err"; rc=$?
[ "$rc" = 0 ] && pass "brief 1 passes brief-lint.sh" || fail "brief 1 brief-lint rc=$rc: $(cat "$WORK/lint1.err")"
bash "$HERE/brief-lint.sh" "$D2" 2>"$WORK/lint2.err"; rc=$?
[ "$rc" = 0 ] && pass "brief 2 (none found (<query>) prior art) passes brief-lint.sh" || fail "brief 2 brief-lint rc=$rc: $(cat "$WORK/lint2.err")"

# Every generated brief tells its worker to run the named notes search and graph lookup and cite them
for b in "$D1" "$D2"; do
    BD="$(tr '\n' ' ' < "$b" | tr -s ' ')"
    has "$(basename "$b") carries the jira-himmel notes search" "$BD" "scripts/lib/qmd-bounded.sh query -c jira-himmel"
    has "$(basename "$b") carries the luna notes search" "$BD" "scripts/lib/qmd-bounded.sh query -c luna"
    has "$(basename "$b") carries the graph-lookup directive" "$BD" "scripts/graphify/worker-graph.sh explain"
    has "$(basename "$b") names the graph-qmd: Results bullet" "$BD" "graph-qmd: <what each returned and whether used>"
    lacks "$(basename "$b") leaves no <topic> placeholder" "$BD" "<topic>"
    lacks "$(basename "$b") leaves no <symbol> placeholder" "$BD" "<symbol>"
done
# the directive names the leg's own query and symbol: the title and first Writes path by default, search_query/search_symbol when set
has "brief 1 defaults the notes query to the title" "$(tr '\n' ' ' < "$D1" | tr -s ' ')" 'query -c luna "a plain fix"'
has "brief 1 defaults the graph symbol to the first Writes path" "$(tr '\n' ' ' < "$D1" | tr -s ' ')" 'worker-graph.sh explain "scripts/x/"'
has "brief 1 tells the worker to send each search alone" "$(tr '\n' ' ' < "$D1" | tr -s ' ')" 'Send each search as its own tool call, with no other call in the same response'
has "brief 1 tells the worker to run the search wrapper as the whole command" "$(tr '\n' ' ' < "$D1" | tr -s ' ')" 'Run the wrapper as the whole command: no '"\`cd\`"', pipe, redirect or chained command'
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["search_query"]="brief prior art cite duty"; l[0]["search_symbol"]="brief-lint.sh"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/named.json"
nout="$(python3 "$SUT" "$WORK/named.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/named-bucket" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/wn" --deadline 1791475000 2>&1)"; rc=$?
NB="$(tr '\n' ' ' < "$WORK/named-bucket/$KP-9001-N901-plain-fix-2026-10-08.md" | tr -s ' ')"
bash "$HERE/brief-lint.sh" "$WORK/named-bucket/HIMMEL-9001-N901-plain-fix-2026-10-08.md" 2>"$WORK/lintn.err"; lrc=$?
{ [ "$rc" = 0 ] && [ "$lrc" = 0 ]; } && pass "a leg that names its search_query and search_symbol generates and lints" || fail "named-search generation rc=$rc lint rc=$lrc: $nout $(cat "$WORK/lintn.err")"
has "the named notes query reaches both collections" "$NB" 'query -c jira-himmel "brief prior art cite duty"'
has "the named notes query reaches the luna collection" "$NB" 'query -c luna "brief prior art cite duty"'
has "the named graph symbol reaches the directive" "$NB" 'worker-graph.sh explain "brief-lint.sh"'
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["writes"]="none named"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/nowrites.json"
python3 "$SUT" "$WORK/nowrites.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/nowrites-bucket" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/wnw" --deadline 1791475000 >/dev/null 2>&1; rc=$?
NW="$(tr '\n' ' ' < "$WORK/nowrites-bucket/$KP-9001-N901-plain-fix-2026-10-08.md" 2>/dev/null | tr -s ' ')"
bash "$HERE/brief-lint.sh" "$WORK/nowrites-bucket/HIMMEL-9001-N901-plain-fix-2026-10-08.md" 2>"$WORK/lint-nw.err"; lrc=$?
{ [ "$rc" = 0 ] && [ "$lrc" = 0 ]; } && pass "a no-writes leg generates and lints" || fail "no-writes rc=$rc lint rc=$lrc: $(cat "$WORK/lint-nw.err")"
has "a no-writes leg says it has no graph lookup" "$NW" "no graph lookup"
lacks "a no-writes leg never asks the graph to explain none" "$NW" 'explain "none"'
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["writes"]="Makefile scripts/x/"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/rootfile.json"
python3 "$SUT" "$WORK/rootfile.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/rootfile-bucket" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/wrf" --deadline 1791475000 >/dev/null 2>&1
has "a root-level Writes file (no slash, no dot) still gets the graph lookup" "$(tr '\n' ' ' < "$WORK/rootfile-bucket/$KP-9001-N901-plain-fix-2026-10-08.md" 2>/dev/null)" 'worker-graph.sh explain "Makefile"'
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["writes"]="none named"; l[0]["search_symbol"]="gen-briefs.py"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/nowrites-sym.json"
python3 "$SUT" "$WORK/nowrites-sym.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/nwsym-bucket" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/wns" --deadline 1791475000 >/dev/null 2>&1
has "a no-writes leg that names a search_symbol gets the graph lookup" "$(tr '\n' ' ' < "$WORK/nwsym-bucket/$KP-9001-N901-plain-fix-2026-10-08.md" 2>/dev/null)" 'worker-graph.sh explain "gen-briefs.py"'
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["search_query"]="has <topic> in it"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/badq.json"
python3 "$SUT" "$WORK/badq.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/badq-bucket" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/wq" --deadline 1791475000 >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && pass "a search_query with an angle bracket is refused (rc 1)" || fail "bad search_query rc=$rc"
# shellcheck disable=SC2016  # the command substitution must stay literal text in the fixture
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["search_symbol"]="$(touch /tmp/x)"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/subst.json"
python3 "$SUT" "$WORK/subst.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/subst-bucket" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/ws" --deadline 1791475000 >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && pass "a search_symbol with a command substitution is refused (rc 1)" || fail "command-substitution search_symbol rc=$rc"
# shellcheck disable=SC2016  # literal command substitution and backticks in the fixture title
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["title"]="fix $(touch /tmp/x) and `id`"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/dtitle.json"
python3 "$SUT" "$WORK/dtitle.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/dtitle-bucket" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/wd" --deadline 1791475000 >/dev/null 2>&1; rc=$?
DT="$(tr '\n' ' ' < "$WORK/dtitle-bucket/$KP-9001-N901-plain-fix-2026-10-08.md" 2>/dev/null)"
{ [ "$rc" = 0 ] && case "$DT" in *'query -c luna "fix (touch /tmp/x) and id"'*) true ;; *) false ;; esac; } \
    && pass "a title with command substitution is sanitized in the default query, never pasted live" || fail "title substitution rc=$rc: $DT"

# every brief tells a worker a new suite needs no row, and no longer grants one
has "brief 1 says a new suite needs no row" "$(tr '\n' ' ' < "$D1" | tr -s ' ')" "A new test suite needs no row in scripts/ci/suite-tiers.tsv or scripts/ci/suite-durations.tsv"
has "brief 2 says a new suite needs no row" "$(tr '\n' ' ' < "$D2" | tr -s ' ')" "A new test suite needs no row in scripts/ci/suite-tiers.tsv or scripts/ci/suite-durations.tsv"
lacks "brief 1 no longer grants a new suite its own rows" "$(tr '\n' ' ' < "$D1" | tr -s ' ')" "name the rows in READY"

# contract item 3: a worker runs locally only the RED rows it builds; every other impacted suite is CI-gated
B1="$(tr '\n' ' ' < "$D1" | tr -s ' ')"
lacks "brief 1 no longer tells the worker to run the full suite of every touched file" "$B1" "the full suite of every file you touched"
has "brief 1 hands every other impacted suite --check accepts on to CI as SUITE <p> = CI" "$B1" "write \`SUITE <p> = CI\` for every other impacted suite you did not change and \`--check\` accepts"
lacks "brief 1 no longer lists suites as SKIP CI-gated per decision 101" "$B1" "SKIP CI-gated per decision 101"
has "brief 1 points at the one statement of the rule" "$B1" "scripts/cr/pr-check-ref/33-step3-impacted.md"
has "brief 1 routes VM-only checks through the VM queue" "$B1" "VM queue"
has "brief 1 forbids run-shell-tests.sh full or sharded locally" "$B1" "never run run-shell-tests.sh full or sharded locally"
has "brief 1 limits local runs to the RED rows, changed suites and refused suites" "$B1" "Run locally the RED rows of the item you build, the suites you changed or added, and every suite \`--check\` refuses \`= CI\` for"

# the three most-refused shapes are taught where the worker first meets them (7370, 7371, 7372)
has "brief 1 teaches the exact quiet-run RED command, nothing inside the backticks after the suite" "$B1" "run it as \`bash scripts/quiet-run.sh suite -- bash <test-*.sh>\` with nothing appended"
has "brief 1 names the quiet-run log path to Read" "$B1" "Read the log path its ERR line prints"
has "brief 1 teaches the Edit tool / python3 -I <file> shape" "$B1" "run as \`python3 -I <file>\`"
has "brief 1 teaches the SWEEP record grammar and its write command" "$B1" "write its \`SWEEP [<id>@<head>] class=… :: sites=…\` line (a one-site finding: \`:: single-site search=git grep …\`) with \`bash scripts/cr/write-verdicts.sh sweep --branch <b> --from-file <f>\`"
has "brief 1 teaches the single-site search form for a one-site finding" "$B1" ":: single-site search=git grep"

# the wrap step checks the queue lock: the brief's wrap command carries --queue-doc with THIS worker's doc
has "brief 1 wrap command passes --queue-doc with its own doc" "$(cat "$D1")" "wrap-subtree-check.sh --queue-doc $D1"
has "brief 2 wrap command passes --queue-doc with its own doc" "$(cat "$D2")" "wrap-subtree-check.sh --queue-doc $D2"
has "the worker preface's HALT/WRAP step passes --queue-doc" "$(tr '\n' ' ' < "$HERE/../../../docs/handover/worker-preface.md" | tr -s ' ')" "wrap-subtree-check.sh --queue-doc <doc>"

# the arming gate lints every brief, so a generated brief must also
# arm through the launcher itself (dry-run reaches the gate before it exits).
# (a copy whose resume_cwd is a plain directory: the worktree check is a later gate and the copy leaves D1 alone; the lint needs an absolute one)
unset HIMMEL_CONSOLE_NAME
printf '%s\n' '#!/usr/bin/env bash' 'echo PROCEED' > "$WORK/preflight.sh"
mkdir -p "$WORK/arm"; sed "s|^resume_cwd:.*|resume_cwd: $WORK|" "$D1" > "$WORK/arm/HIMMEL-9001-N901-copy.md"
rc=0; arm_out="$(HEADED_ARM_WORKER_PREFLIGHT="$WORK/preflight.sh" WORKER_SESSION_REPO="$WORK" bash "$HERE/headed-arm-worker.sh" --dry-run --fleet "$(arm_manifest "$WORK/arm" "$WORK/arm/$KP-9001-N901-copy.md")" --profile worker-impl $KP-9001-N901 "$WORK/arm/$KP-9001-N901-copy.md" "$WORK/arm/signal" 9999999999 "$WORK/arm/log" claude-sonnet-5-5 2>&1)" || rc=$?
[ "$rc" = 0 ] && pass "a generated brief arms through headed-arm-worker.sh (brief-lint gate)" || fail "generated brief refused by headed-arm-worker.sh rc=$rc: $arm_out"

b1="$(cat "$D1" 2>/dev/null)"; b2="$(cat "$D2" 2>/dev/null)"
has "the brief names the chief" "$b1" "HIMMEL-nextleg-2026-10-08BZ-roadmap-chief"
has "the brief carries a nonce in the chief letter's shape" "$b1" "BZ-N901-"
has "the brief names the base sha" "$b1" "4ccb59dd6de2eba962c75f136096cd7b721ae312"
has "the brief names the worktree under the repo" "$b1" "$REPO/.claude/worktrees/fix+himmel-9001-plain-fix"
has "the brief carries the handover root" "$b1" "$WORK/handovers"
has "a two-key worker's Why lists both tickets' get commands" "$b2" "get HIMMEL-9003"
has "a hook worker's brief says it is launched with the bypass" "$b2" "hook-integrity bypass flag"
lacks "a plain worker's brief does not" "$b1" "hook-integrity bypass flag"
has "a judge worker's brief announces the opus judge" "$b2" "chief runs an opus judge"
has "the other worker's scope is listed under 'other live workers'" "$b1" "N902 (h.sh)"
has "the brief puts the write list on its own '> **Writes:**' line" "$(grep -c '^> \*\*Writes:\*\* ' "$D1")" "1"
[ "$(grep '^> \*\*Writes:\*\* ' "$D1")" = "> **Writes:** scripts/x/" ] && pass "the Writes line is the scope's paths only" || fail "the Writes line is not exactly the scope's paths: $(grep '^> \*\*Writes:\*\* ' "$D1")"
lacks "the Writes line carries no backtick prose" "$(grep '^> \*\*Writes:\*\* ' "$D1")" '`'
# a worker flagged for CI, infra or the environment gets a RED-first line requiring a real-environment fixture.
has "a flagged worker's brief requires a fixture copied from the real environment" "$b2" "copied from the real environment"
lacks "an unflagged worker's brief does not" "$b1" "copied from the real environment"

l1="$(cat "$BUCKET/launch-N901.sh" 2>/dev/null)"; l2="$(cat "$BUCKET/launch-N902.sh" 2>/dev/null)"
lacks "a plain worker's launcher has NO bypass export" "$l1" "HIMMEL_HOOK_INTEGRITY_BYPASS_OK"
lacks "a hook worker's launcher exports no bypass (the profile carries it)" "$l2" "HIMMEL_HOOK_INTEGRITY_BYPASS_OK"
has "a hook worker's launcher picks the maintainer-hooks profile" "$l2" "--profile maintainer-hooks"
has "a hook worker's brief carries the profile line" "$b2" "> profile: maintainer-hooks"
has "a hook worker's brief carries the hook-edit Maintainer line" "$b2" "> **Maintainer:** hook-edit — HIMMEL-9002 edits pinned hooks"
lacks "a plain worker's brief carries no profile line" "$b1" "profile: maintainer"
lacks "a plain worker's brief carries no Maintainer line" "$b1" "**Maintainer:**"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["hook"]=True; l[0]["profile"]="worker-docs"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/hp.json"
rm -rf "$WORK/hp-out"; rc=0; python3 "$SUT" "$WORK/hp.json" --base 4ccb59d --chief BZ --bucket "$WORK/hp-out" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/hp.err" || rc=$?
{ [ "$rc" = 1 ] && grep -q "maintainer-hooks" "$WORK/hp.err"; } && pass "a hook worker with another explicit profile is refused, naming maintainer-hooks" || fail "hook worker + worker-docs rc=$rc: $(cat "$WORK/hp.err")"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["hook"]=True; l[0]["lane"]="claudex"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/hl.json"
rm -rf "$WORK/hl-out"; rc=0; python3 "$SUT" "$WORK/hl.json" --base 4ccb59d --chief BZ --bucket "$WORK/hl-out" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/hl.err" || rc=$?
{ [ "$rc" = 1 ] && grep -q "native" "$WORK/hl.err"; } && pass "a hook worker on a non-native lane is refused, naming the native lane" || fail "hook worker + claudex rc=$rc: $(cat "$WORK/hl.err")"
has "the launcher passes the real manifest to headed-arm-worker.sh" "$l1" "$REPO/scripts/handover/chief-kit/headed-arm-worker.sh --fleet $BUCKET/fleet.json --profile worker-impl --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief"
has "the launcher passes the deadline and model" "$l1" "1791475000"
has "the launcher is syntactically valid bash" "$(bash -n "$BUCKET/launch-N901.sh" 2>&1 && echo ok)" "ok"
[ -x "$BUCKET/launch-N901.sh" ] && pass "launchers are executable" || fail "launcher not executable"
has "it prints one manifest add per worker" "$out" "fleet-manifest.sh add $BUCKET/fleet.json $D2"
{ printf '%s\n' "$out" | grep -Fxq "launch with: bash $BUCKET/launch-N901.sh" && printf '%s\n' "$out" | grep -Fxq "launch with: bash $BUCKET/launch-N902.sh"; } \
    && pass "H1: it prints one launcher per line" || fail "H1: the launch lines are not one per line: $(printf '%s\n' "$out" | grep 'launch with')"
# the printed add line carries --lane, so the manifest never stores lane unknown.
has "the add line for a default worker carries --lane native" "$out" "fleet-manifest.sh add $BUCKET/fleet.json $D1 --lane native"
has "and so does the second worker's" "$out" "fleet-manifest.sh add $BUCKET/fleet.json $D2 --lane native"
# The printed lines, run as printed from the repo root, build a manifest relay-batch resolves.
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
# fleet-manifest.sh takes a util-linux flock (its PLATFORM GUARD): without one no manifest row is written, so the relay rows have nothing to read.
if command -v flock >/dev/null 2>&1; then
printf '%s\n' "$out" | grep '^bash scripts/handover/chief-kit/fleet-manifest.sh add ' > "$WORK/adds.txt"
while IFS= read -r addline; do (cd "$REPO_ROOT" && eval "$addline" >/dev/null 2>&1); done < "$WORK/adds.txt"
cp "$BUCKET/fleet.json" "$WORK/chief.fleet.json" 2>/dev/null
# shellcheck disable=SC2016  # the backticks are literal markers in the Live state
printf '## Live state\nlegs: `N901:tok1:lock:1` `N902:tok2:lock:2`\n' > "$WORK/chief.md"
cat > "$WORK/census.sh" <<'EOC'
#!/usr/bin/env bash
printf '1\tHIMMEL-9001-N901-plain-fix-2026-10-08\tm\t0\n2\tHIMMEL-9002-N902-hook-fix-2026-10-08\tm\t0\n'
EOC
rb="$(RELAY_BATCH_CENSUS="$WORK/census.sh" bash "$HERE/relay-batch.sh" "$WORK/chief.md" --successor X-chief 2>&1)"
lacks "relay-batch on a gen-briefs-built manifest prints no UNRESOLVED-LANE" "$rb" "UNRESOLVED-LANE"
has "relays the first worker" "$rb" "SENDMESSAGE to=HIMMEL-9001-N901-plain-fix-2026-10-08"
has "and relays the second worker" "$rb" "SENDMESSAGE to=HIMMEL-9002-N902-hook-fix-2026-10-08"
else
  echo "SKIP relay-batch rows (no flock on this host, so fleet-manifest.sh writes no row)"
fi
# the sidecar Telegram /launch-worker checks is written with the launcher.
side="$(cat "$BUCKET/fleet.launchers.sha256" 2>/dev/null)"
# hashlib, not sha256sum: macOS ships shasum only.
sha_of() { python3 -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$1"; }
has "the sha256 sidecar records launcher 1 at write time" "$side" "$(sha_of "$BUCKET/launch-N901.sh")  $BUCKET/launch-N901.sh"
has "and launcher 2" "$side" "$(sha_of "$BUCKET/launch-N902.sh")  $BUCKET/launch-N902.sh"
has "it created both worktrees via the seam" "$(paste -sd, "$WORK/wt.log")" "fix/himmel-9001-plain-fix,fix/himmel-9002-hook-fix"
[ -f "$WORK/workers.json.out" ] && pass "the .out file records the nonces" || fail "no .out file"
has "nothing was launched (no signal files)" "$(ls "$WORK/w" 2>&1)" "No such file"

# A chief that runs only the launcher must still leave the worker in the manifest,
# added BEFORE the arm. The launcher runs against a fixture repo (real fleet-manifest.sh and libs,
# stub headed-arm-worker.sh) with `sleep` stubbed off the PATH.
if command -v flock >/dev/null 2>&1; then
R7811="$WORK/repo7811"; mkdir -p "$R7811/scripts/handover/chief-kit" "$WORK/bin7811"
cp -R "$REPO_ROOT/scripts/lib" "$R7811/scripts/lib"
cp "$HERE/fleet-manifest.sh" "$R7811/scripts/handover/chief-kit/fleet-manifest.sh"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\n' "$WORK/arm7811.log" > "$R7811/scripts/handover/chief-kit/headed-arm-worker.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/bin7811/sleep"; chmod +x "$WORK/bin7811/sleep"
python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket "$WORK/b7811" --repo "$R7811" --handover-root "$WORK/h" --no-worktree --manifest "$WORK/b7811/f7811.fleet.json" >/dev/null 2>&1
PATH="$WORK/bin7811:$PATH" bash "$WORK/b7811/launch-N901.sh" >/dev/null 2>&1; rc7811=$?
[ "$rc7811" -eq 0 ] && pass "the generated launcher exits 0" || fail "the generated launcher exited $rc7811"
d7811="$(find "$WORK/b7811" -maxdepth 1 -name "$KP-9001-N901-plain-fix-*.md" 2>/dev/null | head -n1)"
[ -n "$d7811" ] && bash "$HERE/fleet-manifest.sh" list "$WORK/b7811/f7811.fleet.json" 2>&1 | grep -Fxq -- "$d7811" && pass "the generated launcher leaves its exact worker doc in the fleet manifest" || fail "the fleet manifest does not list the exact worker doc [$d7811]"
l7811="$(cat "$WORK/b7811/launch-N901.sh" 2>/dev/null)"
add_pos="${l7811%%fleet-manifest.sh add*}"; arm_pos="${l7811%%headed-arm-worker.sh*}"
[ "${#add_pos}" -lt "${#arm_pos}" ] && pass "the launcher adds the worker to the manifest before it arms" || fail "manifest add does not precede the arm in the launcher"
PATH="$WORK/bin7811:$PATH" bash "$WORK/b7811/launch-N901.sh" >/dev/null 2>&1; rc7811=$?
[ "$rc7811" -eq 0 ] && pass "the re-run launcher exits 0" || fail "the re-run launcher exited $rc7811"
[ "$(bash "$HERE/fleet-manifest.sh" list "$WORK/b7811/f7811.fleet.json" 2>&1 | grep -c N901)" = 1 ] && pass "running the launcher twice adds the worker once" || fail "launcher re-run duplicated the manifest row"
# A failed manifest add stops the launch: the arm never runs.
R7811f="$WORK/repo7811f"; mkdir -p "$R7811f/scripts/handover/chief-kit"
cp -R "$REPO_ROOT/scripts/lib" "$R7811f/scripts/lib"
printf '#!/usr/bin/env bash\nexit 1\n' > "$R7811f/scripts/handover/chief-kit/fleet-manifest.sh"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\n' "$WORK/arm7811f.log" > "$R7811f/scripts/handover/chief-kit/headed-arm-worker.sh"
python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket "$WORK/b7811f" --repo "$R7811f" --handover-root "$WORK/h" --no-worktree --manifest "$WORK/b7811f/f7811f.fleet.json" >/dev/null 2>&1
has "the launcher for the failed-add check carries the manifest add" "$(cat "$WORK/b7811f/launch-N901.sh" 2>/dev/null)" "fleet-manifest.sh"
PATH="$WORK/bin7811:$PATH" bash "$WORK/b7811f/launch-N901.sh" >/dev/null 2>&1; rc7811f=$?
[ "$rc7811f" -ne 0 ] && pass "a failed manifest add makes the launcher exit non-zero" || fail "launcher exited 0 after a failed manifest add"
[ ! -s "$WORK/arm7811f.log" ] && pass "a failed manifest add stops the launch before the arm" || fail "the arm ran after a failed manifest add"
python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket "$WORK/b7811n" --repo "$R7811" --handover-root "$WORK/h" --no-worktree >/dev/null 2>&1; rc7811n=$?
[ "$rc7811n" -eq 0 ] && pass "generation without --manifest succeeds" || fail "generation without --manifest exited $rc7811n"
has "the launcher generated without --manifest still arms" "$(cat "$WORK/b7811n/launch-N901.sh" 2>/dev/null)" "headed-arm-worker.sh"
lacks "a launcher generated without --manifest adds nothing" "$(cat "$WORK/b7811n/launch-N901.sh" 2>/dev/null)" "fleet-manifest.sh"
else
  echo "SKIP launcher manifest rows (no flock on this host)"
fi

# --- refusals ---------------------------------------------------------------
run >/dev/null 2>"$WORK/again.err"; rc=$?
[ "$rc" = 1 ] && pass "re-running over existing briefs refuses (rc 1)" || fail "overwrite rc=$rc"

rm -rf "$BUCKET"
sed 's/"prior":"HIMMEL-9000[^"]*"/"prior":"none"/' "$WORK/workers.json" > "$WORK/bare.json"
python3 "$SUT" "$WORK/bare.json" --base 4ccb59d --chief BZ --bucket "$BUCKET" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/bare.err"; rc=$?
[ "$rc" = 1 ] && pass "a bare 'none' prior art is refused (rc 1)" || fail "bare none rc=$rc"
[ ! -e "$BUCKET/launch-N901.sh" ] && pass "and nothing is written for it" || fail "wrote files for an invalid worker"

printf '[{"label":"N903","keys":["HIMMEL-1"]}]\n' > "$WORK/short.json"
python3 "$SUT" "$WORK/short.json" --base 4ccb59d --chief BZ --bucket "$BUCKET" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/short.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'missing' "$WORK/short.err" && pass "a worker missing required keys is refused" || fail "missing keys rc=$rc"

python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --console BZ --bucket "$WORK/b-oldflag" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/oldflag.err"; rc=$?
[ "$rc" = 2 ] && grep -q 'unrecognized arguments: --console' "$WORK/oldflag.err" && [ ! -e "$WORK/b-oldflag/launch-N901.sh" ] && pass "the retired --console flag is refused (rc 2, nothing written)" || fail "--console rc=$rc"

sed 's#fix/himmel-9001-plain-fix#fix/fail-me#' "$WORK/workers.json" > "$WORK/wtfail.json"
python3 "$SUT" "$WORK/wtfail.json" --base 4ccb59d --chief BZ --bucket "$WORK/b2" --repo "$REPO" --handover-root "$WORK/h" >/dev/null 2>"$WORK/wtfail.err"; rc=$?
[ "$rc" = 1 ] && [ ! -e "$WORK/b2/launch-N901.sh" ] && pass "a failed worktree writes no brief for that worker" || fail "worktree failure rc=$rc"

mkdir -p "$WORK/b3"; : > "$WORK/b3/launch-N901.sh"
python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket "$WORK/b3" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/coll.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'launch-N901.sh already exists' "$WORK/coll.err" && [ ! -s "$WORK/b3/launch-N901.sh" ] && ! ls "$WORK/b3"/*.md >/dev/null 2>&1 && pass "an existing launcher is refused before anything is written" || fail "launcher collision rc=$rc"

python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); d=dict(l[0]); d["label"]="N999"; d["keys"]=["HIMMEL-9999"]; l.append(d); json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/dupbr.json"
python3 "$SUT" "$WORK/dupbr.json" --base 4ccb59d --chief BZ --bucket "$WORK/b4" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/dupbr.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'duplicate worker branches' "$WORK/dupbr.err" && pass "two workers sharing a branch are refused" || fail "dup branch rc=$rc"

# shellcheck disable=SC2016  # the backticks are literal token delimiters
brief_tok() { sed -n 's/^> \*\*RETASK:\*\* your nonce is `\([^`]*\)`.*/\1/p' "$1"; }
rec_of() { HANDOVER_DIR="$1" bash "$HERE/worker-token.sh" "$2" "$3" 2>/dev/null; }
gbrgo() {
    python3 "$SUT" "$1" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$2" --date 2026-10-08 --repo "$REPO" --handover-root "$3" --work-dir "$WORK/w-gbr" --deadline 1791475000 2>&1
}
GBRS="HIMMEL-9001-N901-plain-fix-2026-10-08.md"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/gbr.json"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["branch"]="fix/fail-me"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/gbr.json" "$WORK/gbr-fail.json" || fail "GBR1c: the failing-worktree fixture was not written"
GB1D="$WORK/handovers/u/gbr1"
t="$(gbrgo "$WORK/gbr-fail.json" "$GB1D" "$WORK/handovers")"; rc=$?
[ "$rc" != 0 ] && pass "GBR1c: a run whose worktree step fails dies" || fail "GBR1c: expected a failure: $t"
has "GBR1c: and it dies at the worktree step" "$t" "worktree"
has "GBR1c: and records no token" "$(rec_of "$WORK/handovers" gen "$GB1D/$GBRS")" "state=none"
t="$(gbrgo "$WORK/gbr.json" "$GB1D" "$WORK/handovers")"; rc=$?
g1="$(brief_tok "$GB1D/$GBRS")"
{ [ "$rc" = 0 ] && [ -n "$g1" ] && [ "$(rec_of "$WORK/handovers" current "$GB1D/$GBRS")" = "$g1" ]; } && pass "GBR1: the brief's token is the record's current token" || fail "GBR1: rc=$rc brief='$g1': $t"
[ "$(rec_of "$WORK/handovers" tokens "$GB1D/$GBRS")" = "1 $g1" ] && pass "GBR1: the record holds one generation" || fail "GBR1: tokens: $(rec_of "$WORK/handovers" tokens "$GB1D/$GBRS")"
rm -f "$GB1D/$GBRS" "$GB1D/launch-N901.sh"
t="$(gbrgo "$WORK/gbr.json" "$GB1D" "$WORK/handovers")"; rc=$?
{ [ "$rc" = 0 ] && [ "$(brief_tok "$GB1D/$GBRS")" = "$g1" ] && [ "$(rec_of "$WORK/handovers" tokens "$GB1D/$GBRS")" = "1 $g1" ]; } && pass "GBR1c: a re-run mints the same token and no second generation" || fail "GBR1c: rc=$rc: $t"
mkdir -p "$WORK/handovers-ambient" "$WORK/handovers-x"
GB2D="$WORK/handovers-x/u/gbr2"
t="$(HANDOVER_DIR="$WORK/handovers-ambient" gbrgo "$WORK/gbr.json" "$GB2D" "$WORK/handovers-x")"; rc=$?
g2="$(brief_tok "$GB2D/$GBRS")"
{ [ "$rc" = 0 ] && [ -n "$g2" ] && [ "$(rec_of "$WORK/handovers-x" current "$GB2D/$GBRS")" = "$g2" ]; } && pass "GBR2: the mint reads --handover-root, not the ambient HANDOVER_DIR" || fail "GBR2: rc=$rc brief='$g2': $t"
GB3D="$WORK/gbr3-outside"
t="$(gbrgo "$WORK/gbr.json" "$GB3D" "$WORK/handovers")"; rc=$?
g3="$(brief_tok "$GB3D/$GBRS")"
{ [ "$rc" = 0 ] && [ -n "$g3" ] && [ "$(rec_of "$WORK/handovers" current "$GB3D/$GBRS")" = "$g3" ]; } && pass "GBR3: a bucket outside the handover root still reads one stable token" || fail "GBR3: rc=$rc brief='$g3': $t"

# The nonce <letter>-<label>-<hex> must stay inside the vault token grammar (1-3 upper-case letters, label N + 1-5 digits).
tok() { # <name> <stderr fragment> <gen-briefs args...>: refused, rc 1, nothing written
    local n="$1" frag="$2"; shift 2
    rm -rf "$WORK/bt-tok"
    python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --bucket "$WORK/bt-tok" --repo "$REPO" --handover-root "$WORK/h" --no-worktree "$@" >/dev/null 2>"$WORK/tok.err"; rc=$?
    if [ "$rc" = 1 ] && grep -q "$frag" "$WORK/tok.err" && ! ls "$WORK/bt-tok"/* >/dev/null 2>&1; then pass "$n"; else fail "$n (rc=$rc, err: $(cat "$WORK/tok.err"))"; fi
}
tok "a 4-letter --letter is refused" "letter" --chief BZ --letter ABCD
tok "a lower-case --letter is refused" "letter" --chief BZ --letter bz
tok "an explicitly empty --letter is refused" "letter" --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --letter ""
tok "a letter derived from the chief name that is 4 letters long is refused" "letter" --chief HIMMEL-nextleg-2026-10-08ABCD-roadmap-chief
python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --letter ABC --bucket "$WORK/bt-ok" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q 'ABC-N901-' "$WORK/bt-ok"/HIMMEL-9001-N901-*.md && pass "a 3-letter --letter is accepted and minted" || fail "3-letter letter rc=$rc"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["label"]="N123456"; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/lbl6.json"
python3 "$SUT" "$WORK/lbl6.json" --base 4ccb59d --chief BZ --bucket "$WORK/bt-lbl" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/lbl6.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'label' "$WORK/lbl6.err" && pass "a 6-digit worker label is refused" || fail "6-digit label rc=$rc"

# A per-worker lane key is carried through and validated.
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["lane"]="claudex"; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/lane-ok.json"
lout="$(python3 "$SUT" "$WORK/lane-ok.json" --base 4ccb59d --chief BZ --bucket "$WORK/b5" --repo "$REPO" --handover-root "$WORK/h" --no-worktree --manifest "$WORK/b5/f5.json" 2>&1)"
has "a worker's lane key is printed as --lane" "$lout" "--lane claudex"
# The launcher itself carries the lane, so a claudex worker needs no hand edit that breaks the sidecar sha.
has "a claudex worker's launcher passes --lane claudex" "$(cat "$WORK/b5/launch-N901.sh")" "--lane claudex "
has "and its sidecar sha matches the launcher bytes" "$(cat "$WORK/b5/f5.launchers.sha256" 2>/dev/null)" "$(sha_of "$WORK/b5/launch-N901.sh")  $WORK/b5/launch-N901.sh"
python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket "$WORK/b5n" --repo "$REPO" --handover-root "$WORK/h" --no-worktree --manifest "$WORK/b5n/f5n.json" >/dev/null 2>&1; rc5n=$?
[ "$rc5n" -eq 0 ] && pass "a native worker's generation succeeds" || fail "native worker generation exited $rc5n"
has "a native worker's launcher has an arm line to check" "$(grep 'headed-arm-worker.sh' "$WORK/b5n/launch-N901.sh" 2>/dev/null)" "headed-arm-worker.sh"
lacks "a native worker's arm line has no --lane (its manifest add line carries --lane native)" "$(grep 'headed-arm-worker.sh' "$WORK/b5n/launch-N901.sh")" "--lane"
has "and its sidecar sha matches the launcher bytes" "$(cat "$WORK/b5n/f5n.launchers.sha256" 2>/dev/null)" "$(sha_of "$WORK/b5n/launch-N901.sh")  $WORK/b5n/launch-N901.sh"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["lane"]="Bad Lane"; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/lane-bad.json"
python3 "$SUT" "$WORK/lane-bad.json" --base 4ccb59d --chief BZ --bucket "$WORK/b6" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/lane-bad.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'lane' "$WORK/lane-bad.err" && [ ! -e "$WORK/b6/launch-N901.sh" ] && pass "an invalid lane is refused before anything is written" || fail "bad lane rc=$rc"
# A non-string lane (a JSON number) is refused too, not a TypeError after the artifacts are written.
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["lane"]=123; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/lane-num.json"
python3 "$SUT" "$WORK/lane-num.json" --base 4ccb59d --chief BZ --bucket "$WORK/b7" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/lane-num.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'lane' "$WORK/lane-num.err" && [ ! -e "$WORK/b7/launch-N901.sh" ] && pass "a numeric lane is refused before anything is written" || fail "numeric lane rc=$rc"
# A trailing newline is not a lowercase word: the whole value must match.
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["lane"]="native\n"; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/lane-nl.json"
python3 "$SUT" "$WORK/lane-nl.json" --base 4ccb59d --chief BZ --bucket "$WORK/b8" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/lane-nl.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'lane' "$WORK/lane-nl.err" && [ ! -e "$WORK/b8/launch-N901.sh" ] && pass "a lane with a trailing newline is refused" || fail "newline lane rc=$rc"

# an ab_arm key writes the brief ruling line, exports WORKER_SESSION_AUTOCOMPACT_AB in the launcher
# and passes --arm on the printed manifest add line; a bad value is refused; no key changes nothing.
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["ab_arm"]="400k"; l[0]["profile"]="worker-docs"; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/ab-ok.json"
about="$(python3 "$SUT" "$WORK/ab-ok.json" --base 4ccb59d --chief BZ --bucket "$WORK/b9" --repo "$REPO" --handover-root "$WORK/h" --no-worktree --manifest "$WORK/b9/f9.json" 2>&1)"
abdoc="$(cat "$WORK/b9/$KP-9001-N901-plain-fix-"*.md 2>/dev/null)"
has "ab_arm 400k: the brief carries the ruling line" "$abdoc" "> **Context:** ab-400k — operator-ruling: the operator sanctioned this A/B arm"
has "ab_arm 400k: the launcher exports WORKER_SESSION_AUTOCOMPACT_AB=400000" "$(cat "$WORK/b9/launch-N901.sh" 2>/dev/null)" "export WORKER_SESSION_AUTOCOMPACT_AB=400000"
has "ab_arm 400k: the manifest add line passes --arm 400k" "$about" "--arm 400k"
bash "$HERE/brief-lint.sh" "$WORK/b9/HIMMEL-9001-N901-plain-fix-"*.md 2>"$WORK/lint-ab.err"; rc=$?
[ "$rc" = 0 ] && pass "ab_arm brief passes brief-lint.sh" || fail "ab_arm brief-lint rc=$rc: $(cat "$WORK/lint-ab.err")"
lacks "no ab_arm: the plain brief has no Context line" "$b1" "> **Context:** ab-"
lacks "no ab_arm: the plain launcher exports no arm" "$l1" "WORKER_SESSION_AUTOCOMPACT_AB"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["ab_arm"]="500k"; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/ab-bad.json"
python3 "$SUT" "$WORK/ab-bad.json" --base 4ccb59d --chief BZ --bucket "$WORK/b10" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/ab-bad.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'ab_arm' "$WORK/ab-bad.err" && [ ! -e "$WORK/b10/launch-N901.sh" ] && pass "an invalid ab_arm is refused before anything is written" || fail "bad ab_arm rc=$rc"
# an A/B arm on a profile that gives a Sonnet launch its own ceiling is refused here, not printed as a launcher
# the wrapper would refuse; the same arm on a non-native lane (no Sonnet ceiling there) or on worker-docs is fine.
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["ab_arm"]="200k"; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/ab-impl.json"
python3 "$SUT" "$WORK/ab-impl.json" --base 4ccb59d --chief BZ --bucket "$WORK/b10b" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/ab-impl.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'Sonnet ceiling' "$WORK/ab-impl.err" && [ ! -e "$WORK/b10b/launch-N901.sh" ] && pass "an ab_arm on worker-impl with a Sonnet model is refused naming the Sonnet ceiling" || fail "ab_arm on worker-impl rc=$rc: $(cat "$WORK/ab-impl.err")"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["ab_arm"]="200k"; l[0]["profile"]="worker-eval"; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/ab-eval.json"
python3 "$SUT" "$WORK/ab-eval.json" --base 4ccb59d --chief BZ --bucket "$WORK/b10c" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/ab-eval.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'Sonnet ceiling' "$WORK/ab-eval.err" && pass "an ab_arm on worker-eval with a Sonnet model is refused" || fail "ab_arm on worker-eval rc=$rc"

# an opus (or fable) worker needs a tier {category, reason}; without it nothing is
# written (exit 1), with it the brief carries the Tier line headed-arm-worker.sh's own gate accepts.
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["model"]="claude-opus-5-5"; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/opus-no.json"
python3 "$SUT" "$WORK/opus-no.json" --base 4ccb59d --chief BZ --bucket "$WORK/b11" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/opus-no.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'tier' "$WORK/opus-no.err" && [ ! -e "$WORK/b11/launch-N901.sh" ] && ! ls "$WORK/b11"/*.md >/dev/null 2>&1 && pass "an opus worker without a tier is refused and nothing is written" || fail "opus without tier rc=$rc"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["model"]="claude-opus-5-5"; l[0]["tier"]={"category":"design","reason":"multi-step design: the gate shape is open"}; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/opus-ok.json"
python3 "$SUT" "$WORK/opus-ok.json" --base 4ccb59d --chief BZ --bucket "$WORK/b12" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/opus-ok.err"; rc=$?
[ "$rc" = 0 ] && pass "an opus worker with a tier generates (rc 0)" || fail "opus with tier rc=$rc: $(cat "$WORK/opus-ok.err")"
TD="$(find "$WORK/b12" -name "$KP-9001-N901-plain-fix-*.md" 2>/dev/null | head -n 1)"
has "the opus brief carries the Tier line" "$(cat "$TD" 2>/dev/null)" "> **Tier:** opus — design: multi-step design: the gate shape is open"
# the launcher's own gate is the check: a copy without resume_cwd (as in the arming row above) arms, not refused.
mkdir -p "$WORK/tier-arm"; sed "s|^resume_cwd:.*|resume_cwd: $WORK|" "$TD" > "$WORK/tier-arm/HIMMEL-9001-N901-copy.md"
rc=0; tier_out="$(HEADED_ARM_WORKER_PREFLIGHT="$WORK/preflight.sh" WORKER_SESSION_REPO="$WORK" bash "$HERE/headed-arm-worker.sh" --dry-run --fleet "$(arm_manifest "$WORK/tier-arm" "$WORK/tier-arm/$KP-9001-N901-copy.md")" --profile worker-impl $KP-9001-N901 "$WORK/tier-arm/$KP-9001-N901-copy.md" "$WORK/tier-arm/signal" 9999999999 "$WORK/tier-arm/log" claude-opus-5-5 2>&1)" || rc=$?
[ "$rc" = 0 ] && pass "headed-arm-worker.sh's Tier gate accepts the generated opus brief" || fail "opus brief refused by headed-arm-worker.sh rc=$rc: $tier_out"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["model"]="claude-opus-5-5"; l[0]["tier"]={"category":"cheap","reason":"x"}; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/tier-badcat.json"
python3 "$SUT" "$WORK/tier-badcat.json" --base 4ccb59d --chief BZ --bucket "$WORK/b13" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/tier-badcat.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'tier.category' "$WORK/tier-badcat.err" && pass "a tier category outside the four tags is refused" || fail "bad tier category rc=$rc"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["model"]="claude-opus-5-5"; l[0]["tier"]={"category":"design","reason":"  "}; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/tier-blank.json"
python3 "$SUT" "$WORK/tier-blank.json" --base 4ccb59d --chief BZ --bucket "$WORK/b14" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/tier-blank.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'tier.reason' "$WORK/tier-blank.err" && pass "a blank tier reason is refused" || fail "blank tier reason rc=$rc"
lacks "a sonnet worker's brief has no Tier line" "$b1" "**Tier:**"

# A lane worker (lane other than native or claudex) cannot read the state repo, so a worker whose
# text points at a path under the handover root is refused and nothing is written; a native or claudex worker may.
SPEC="$WORK/handovers/yotamleo/himmel/specs/plan/2026-08-10-plan.md"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["lane"]="openrouter"; l[0]["model"]="claude-sonnet-5-5"; l[0]["why"]="Read this first - it is the spec: "+sys.argv[3]; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/lane-spec.json" "$SPEC"
python3 "$SUT" "$WORK/lane-spec.json" --base 4ccb59d --chief BZ --bucket "$WORK/b15" --repo "$REPO" --handover-root "$WORK/handovers" --no-worktree >/dev/null 2>"$WORK/lane-spec.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'handover root' "$WORK/lane-spec.err" && [ ! -e "$WORK/b15/launch-N901.sh" ] && ! ls "$WORK/b15"/*.md >/dev/null 2>&1 && pass "a lane worker pointing at a handover-root path is refused and nothing is written" || fail "lane worker spec path rc=$rc"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["lane"]="openrouter"; l[0]["model"]="claude-sonnet-5-5"; l[0]["tier"]={"category":"design","reason":"spec at "+sys.argv[3]}; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/lane-tier.json" "$SPEC"
python3 "$SUT" "$WORK/lane-tier.json" --base 4ccb59d --chief BZ --bucket "$WORK/b18" --repo "$REPO" --handover-root "$WORK/handovers" --no-worktree >/dev/null 2>"$WORK/lane-tier.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'tier.reason' "$WORK/lane-tier.err" && pass "a lane-worker tier.reason naming a handover-root path is refused" || fail "lane worker tier reason rc=$rc"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["why"]="Read this first - it is the spec: "+sys.argv[3]; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/native-spec.json" "$SPEC"
python3 "$SUT" "$WORK/native-spec.json" --base 4ccb59d --chief BZ --bucket "$WORK/b16" --repo "$REPO" --handover-root "$WORK/handovers" --no-worktree >/dev/null 2>"$WORK/native-spec.err"; rc=$?
[ "$rc" = 0 ] && pass "a native worker may point at a handover-root path (rc 0)" || fail "native spec path rc=$rc: $(cat "$WORK/native-spec.err")"
# A claudex worker runs with the native worker-impl settings, the project's additionalDirectories and the qmd MCP config, so it reads the handover root too.
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["lane"]="claudex"; l[0]["why"]="Read this first - it is the spec: "+sys.argv[3]; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/claudex-spec.json" "$SPEC"
python3 "$SUT" "$WORK/claudex-spec.json" --base 4ccb59d --chief BZ --bucket "$WORK/b19" --repo "$REPO" --handover-root "$WORK/handovers" --no-worktree >/dev/null 2>"$WORK/claudex-spec.err"; rc=$?
[ "$rc" = 0 ] && grep -q -- "$SPEC" "$WORK/b19"/*.md 2>/dev/null && pass "a claudex worker may point at a handover-root path (rc 0, path kept in the brief)" || fail "claudex spec path rc=$rc: $(cat "$WORK/claudex-spec.err")"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["lane"]="claudex"; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/lane-ok.json"
python3 "$SUT" "$WORK/lane-ok.json" --base 4ccb59d --chief BZ --bucket "$WORK/b17" --repo "$REPO" --handover-root "$WORK/handovers" --no-worktree >/dev/null 2>"$WORK/lane-ok.err"; rc=$?
[ "$rc" = 0 ] && pass "a lane worker with no handover-root path generates (rc 0)" || fail "lane worker clean rc=$rc: $(cat "$WORK/lane-ok.err")"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["lane"]="openrouter"; l[0]["model"]="claude-sonnet-5-5"; l[0]["writes"]=sys.argv[3]; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/lane-writes.json" "$SPEC"
python3 "$SUT" "$WORK/lane-writes.json" --base 4ccb59d --chief BZ --bucket "$WORK/lane-writes" --repo "$REPO" --handover-root "$WORK/handovers" --no-worktree >/dev/null 2>"$WORK/lane-writes.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'handover root' "$WORK/lane-writes.err" && [ ! -e "$WORK/lane-writes/launch-N901.sh" ] && pass "the new writes field preserves the lane handover-root restriction" || fail "lane writes restriction rc=$rc"
# A non-native worker with no model key takes the lane's model: no native model argument in the launcher, the lane model in the brief header.
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["lane"]="claudex"; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/lane-nomodel.json"
python3 "$SUT" "$WORK/lane-nomodel.json" --base 4ccb59d --chief BZ --bucket "$WORK/b20" --repo "$REPO" --handover-root "$WORK/handovers" --no-worktree >/dev/null 2>"$WORK/lane-nomodel.err"; rc=$?
[ "$rc" = 0 ] && [ -s "$WORK/b20/launch-N901.sh" ] && [ -n "$(find "$WORK/b20" -name "$KP-9001-N901-*.md")" ] && pass "a claudex worker with no model key generates its brief and launcher (rc 0)" || fail "claudex no-model rc=$rc: $(cat "$WORK/lane-nomodel.err")"
# claudex is a live lane: nothing the generator writes or prints calls it dormant.
lacks "a claudex worker's brief carries no dormant text" "$(tr '[:upper:]' '[:lower:]' < "$(find "$WORK/b20" -name "$KP-9001-N901-*.md" | head -n 1)")" "dormant"
lacks "a claudex worker's launcher carries no dormant text" "$(tr '[:upper:]' '[:lower:]' < "$WORK/b20/launch-N901.sh")" "dormant"
lacks "a claudex worker's generation prints no dormant text" "$(tr '[:upper:]' '[:lower:]' < "$WORK/lane-nomodel.err")" "dormant"
lacks "a claudex worker with no model key passes no native model argument" "$(cat "$WORK/b20/launch-N901.sh")" "claude-sonnet-5-5"
lacks "a claudex worker with no model key leaves the lane default to headed-arm-worker" "$(cat "$WORK/b20/launch-N901.sh")" "gpt-6.1-sol"
has "its brief header names the lane model and the lane" "$(cat "$WORK/b20"/$KP-9001-N901-*.md)" "gpt-6.1-sol, claudex"
# A claudex worker's named model is the launcher's trailing model argument, and headed-arm-worker.sh hands it to
# scripts/claude-codex as CODEX_MODEL: the launcher's own arguments, run as a dry run.
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["lane"]="claudex"; l[0]["model"]="gpt-6-astra"; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/lane-astra.json"
python3 "$SUT" "$WORK/lane-astra.json" --base 4ccb59d --chief BZ --bucket "$WORK/b20a" --repo "$REPO" --handover-root "$WORK/handovers" --no-worktree >/dev/null 2>&1
has "a claudex worker with a model key passes it as the launcher's model argument" "$(grep -F headed-arm-worker.sh "$WORK/b20a/launch-N901.sh")" '.log" gpt-6-astra >'
mkdir -p "$WORK/astra-arm"; sed "s|^resume_cwd:.*|resume_cwd: $WORK|" "$(find "$WORK/b20a" -name "$KP-9001-N901-*.md" | head -n 1)" > "$WORK/astra-arm/$KP-9001-N901-copy.md"
rc=0; astra_out="$(HEADED_ARM_WORKER_PREFLIGHT="$WORK/preflight.sh" WORKER_SESSION_REPO="$WORK" bash "$HERE/headed-arm-worker.sh" --dry-run --fleet "$(arm_manifest "$WORK/astra-arm" "$WORK/astra-arm/$KP-9001-N901-copy.md")" --lane claudex --profile worker-impl $KP-9001-N901 "$WORK/astra-arm/$KP-9001-N901-copy.md" "$WORK/astra-arm/signal" 9999999999 "$WORK/astra-arm/log" gpt-6-astra 2>&1)" || rc=$?
[ "$rc" = 0 ] && pass "the generated claudex brief arms with the named model" || fail "claudex brief refused by headed-arm-worker.sh rc=$rc: $astra_out"
has "and the named model reaches the worker as CODEX_MODEL" "$astra_out" "CODEX_MODEL=gpt-6-astra"
lacks "and the claudex launch prints no dormant warning" "$(printf '%s' "$astra_out" | tr '[:upper:]' '[:lower:]')" "dormant"
# An effort key exports WORKER_SESSION_EFFORT in the launcher.
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["lane"]="claudex"; l[0]["effort"]="high"; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/lane-effort.json"
python3 "$SUT" "$WORK/lane-effort.json" --base 4ccb59d --chief BZ --bucket "$WORK/b21" --repo "$REPO" --handover-root "$WORK/handovers" --no-worktree >/dev/null 2>&1
has "an effort key exports WORKER_SESSION_EFFORT in the launcher" "$(cat "$WORK/b21/launch-N901.sh")" "export WORKER_SESSION_EFFORT=high"
# An opus model on a non-native lane is refused before anything is written.
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["lane"]="claudex"; l[0]["model"]="claude-opus-5-5"; l[0]["tier"]={"category":"design","reason":"multi-step design"}; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/lane-opus.json"
python3 "$SUT" "$WORK/lane-opus.json" --base 4ccb59d --chief BZ --bucket "$WORK/b22" --repo "$REPO" --handover-root "$WORK/handovers" --no-worktree >/dev/null 2>"$WORK/lane-opus.err"; rc=$?
[ "$rc" = 1 ] && grep -q 'lane' "$WORK/lane-opus.err" && [ ! -e "$WORK/b22/launch-N901.sh" ] && pass "an opus model on a non-native lane is refused before anything is written" || fail "opus on claudex rc=$rc"

# The scope's LAST completes-ticket value becomes one dedicated machine-readable
# line (merge-on-green.sh reads it from the worker doc); a scope stating neither writes no line.
ct_brief() { # <scope text> <bucket>
    python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0].pop("completes", None); l[0]["scope"]=sys.argv[3]; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/ct.json" "$1" || { fail "completes-ticket fixture setup failed"; return 1; }
    python3 "$SUT" "$WORK/ct.json" --base 4ccb59d --chief BZ --bucket "$2" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/ct.err" || fail "completes-ticket scope generation rc=$?: $(cat "$WORK/ct.err")"
    cat "$2"/HIMMEL-9001-N901-plain-fix-*.md 2>/dev/null
}
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["writes"]="scripts/wr/a.sh docs/writes-only.md"; l[0].pop("completes", None); l[0]["scope"]="scripts/wr-context/read.sh. Stay off scripts/lib/. completes-ticket: no"; l[0]["prior"]="'"$KP"'-9000: docs/prior.md"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/wr.json"
python3 "$SUT" "$WORK/wr.json" --base 4ccb59d --chief BZ --bucket "$WORK/wr1" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/wr.err"; wr_rc=$?
[ "$wr_rc" = 0 ] && pass "explicit ticket Writes text generates" || fail "explicit Writes generation rc=$wr_rc: $(cat "$WORK/wr.err")"
wr_brief="$(cat "$WORK/wr1"/$KP-9001-N901-plain-fix-*.md 2>/dev/null)"
wr_line="$(printf '%s\n' "$wr_brief" | grep '^> \*\*Writes:\*\* ')"
[ "$wr_line" = "> **Writes:** scripts/wr/a.sh docs/writes-only.md" ] && pass "Writes derives only from the ticket Writes text, never scope or prior" || fail "Writes must use the explicit writes key only: $wr_line"
wr_note="$(printf '%s\n' "$wr_brief" | grep '^> \*\*Writes note:\*\* ')"
has "Writes note retains scope context" "$wr_note" "scripts/wr-context/read.sh"
has "Writes note retains stay-off paths" "$wr_note" "Stay off scripts/lib/"
has "Writes note retains prior art paths" "$wr_note" "docs/prior.md"
has "the original prior art field stays" "$wr_brief" "> **Prior art:** HIMMEL-9000: docs/prior.md"
has "the original scope field stays" "$wr_brief" "> **Scope / do not:** your Writes: scripts/wr-context/read.sh. Stay off scripts/lib/. completes-ticket: no"
lacks "the scope line no longer says a write onto another holder's file is denied" "$wr_brief" "A write onto a file another holder has is denied"
# shellcheck disable=SC2016 # literal backticks in the expected brief text
has "the scope line says a free file outside Writes is claimed and recorded" "$wr_brief" 'a write onto a free file outside your Writes is claimed, recorded and named on your PR'"'"'s `outside-writes:` line for review'
lacks "the scope line no longer says writes are confined" "$wr_brief" "writes confined to"
lacks "the scope line no longer says stay off the other workers' files" "$wr_brief" "Stay off those"

cat > "$WORK/ov-gh.sh" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "pr list" ] && [ -n "${OV_FIXTURE:-}" ] && { cat "$OV_FIXTURE"; exit 0; }
exit 1
EOF
chmod +x "$WORK/ov-gh.sh"
cat > "$WORK/ov-prs.json" <<'EOF'
[{"number":4242,"title":"outside fix","headRefName":"contrib/x","isCrossRepository":true,"files":[{"path":"scripts/wr/a.sh"},{"path":"docs/other.md"}]},
 {"number":4243,"title":"our fix","headRefName":"fix/himmel-1-y","isCrossRepository":false,"files":[{"path":"scripts/unrelated/z.sh"}]},
 {"number":4244,"title":"the worker's own PR","headRefName":"fix/himmel-9001-plain-fix","isCrossRepository":false,"files":[{"path":"scripts/wr/a.sh"}]}]
EOF
cat > "$WORK/ov-none.json" <<'EOF'
[{"number":4243,"title":"our fix","headRefName":"fix/himmel-1-y","isCrossRepository":false,"files":[{"path":"scripts/unrelated/z.sh"}]}]
EOF
ovgen() {
    OV_FIXTURE="$2" GEN_BRIEFS_GH_CMD="$1" python3 "$SUT" "$3" --base 4ccb59d --chief BZ --bucket "$4" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >"$WORK/ov.out" 2>&1; OV_RC=$?
}
ovgen "$WORK/ov-gh.sh" "$WORK/ov-prs.json" "$WORK/wr.json" "$WORK/ov1"
[ "$OV_RC" = 0 ] && pass "a wave whose Writes overlap an open PR generates (rc 0)" || fail "overlap generation rc=$OV_RC: $(cat "$WORK/ov.out")"
OV1="$(cat "$WORK"/ov1/*-N901-plain-fix-*.md 2>/dev/null)"
has "the brief names the open PR that changes a Writes file" "$OV1" '> **Overlaps:** PR #4242'
has "an outside PR is marked as an outside contributor's" "$OV1" 'PR #4242 (outside contributor) also changes scripts/wr/a.sh'
has "the brief says to merge forward if they land first" "$OV1" 'Merge forward if they land first'
lacks "the Overlaps line names no PR that shares no Writes file" "$OV1" '#4243'
lacks "the Overlaps line names none of the worker's own PR" "$OV1" '#4244'
lacks "the brief no longer says a write onto a held file is denied" "$OV1" 'A write onto a file another holder has is denied'
has "the outside-writes sentence stays" "$OV1" "named on your PR's \`outside-writes:\` line for review"
bash "$HERE/brief-lint.sh" "$WORK"/ov1/*-N901-plain-fix-*.md 2>"$WORK/ovlint.err"; rc=$?
[ "$rc" = 0 ] && pass "a brief with an Overlaps line passes brief-lint.sh" || fail "overlaps brief-lint rc=$rc: $(cat "$WORK/ovlint.err")"
[ "$(printf '%s\n' "$OV1" | grep -c '^> \*\*Writes:\*\* ')" = 1 ] && pass "the Overlaps line adds no second Writes line" || fail "Writes line count changed"
ovgen "$WORK/ov-gh.sh" "" "$WORK/wr.json" "$WORK/ov2"
[ "$OV_RC" = 0 ] && pass "a failing gh does not stop generation (rc 0)" || fail "failing-gh generation rc=$OV_RC: $(cat "$WORK/ov.out")"
has "a failing gh gives unknown (gh failed)" "$(cat "$WORK"/ov2/*-N901-plain-fix-*.md 2>/dev/null)" 'Overlaps:** unknown (gh failed)'
ovgen "$WORK/ov-gh.sh" "$WORK/ov-none.json" "$WORK/wr.json" "$WORK/ov3"
[ "$OV_RC" = 0 ] && pass "a wave with no overlap generates (rc 0)" || fail "no-overlap generation rc=$OV_RC: $(cat "$WORK/ov.out")"
has "no overlap says none seen at launch" "$(cat "$WORK"/ov3/*-N901-plain-fix-*.md 2>/dev/null)" 'Overlaps:** none seen at launch'
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["writes"]="scripts/x/"; l[1]["writes"]="scripts/x/y.sh scripts/hooks/h.sh"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/ov-wave.json"
cat > "$WORK/ov-dir.json" <<'EOF'
[{"number":4250,"title":"t","headRefName":"fix/a","isCrossRepository":false,"files":[{"path":"scripts/x/deep/q.sh"}]}]
EOF
ovgen "$WORK/ov-gh.sh" "$WORK/ov-dir.json" "$WORK/ov-wave.json" "$WORK/ov4"
[ "$OV_RC" = 0 ] && pass "a two-worker wave with a directory overlap generates (rc 0)" || fail "wave generation rc=$OV_RC: $(cat "$WORK/ov.out")"
OV4A="$(cat "$WORK"/ov4/*-N901-plain-fix-*.md 2>/dev/null)"
OV4B="$(cat "$WORK"/ov4/*-N902-hook-fix-*.md 2>/dev/null)"
has "a Writes directory matches a PR file under it" "$OV4A" 'PR #4250 also changes scripts/x/deep/q.sh'
has "a worker names the sibling that also writes under its directory" "$OV4A" 'worker N902 also writes scripts/x/y.sh'
has "the sibling names the first worker back" "$OV4B" 'worker N901 also writes scripts/x/y.sh'
lacks "the sibling with no PR overlap names no PR" "$OV4B" 'PR #4250'
ovgen "$WORK/ov-gh.sh" "" "$WORK/ov-wave.json" "$WORK/ov5"
[ "$OV_RC" = 0 ] && pass "a wave with a failing gh generates (rc 0)" || fail "wave failing-gh generation rc=$OV_RC: $(cat "$WORK/ov.out")"
OV5A="$(cat "$WORK"/ov5/*-N901-plain-fix-*.md 2>/dev/null)"
has "a failing gh still says unknown for the PRs" "$OV5A" 'Overlaps:** unknown (gh failed)'
has "a failing gh still names the wave sibling" "$OV5A" 'worker N902 also writes scripts/x/y.sh'
cat > "$WORK/ov-fork.json" <<'EOF'
[{"number":4260,"title":"fork","headRefName":"fix/himmel-9001-plain-fix","isCrossRepository":true,"files":[{"path":"scripts/wr/a.sh"}]}]
EOF
ovgen "$WORK/ov-gh.sh" "$WORK/ov-fork.json" "$WORK/wr.json" "$WORK/ov6"
has "a fork PR on the same branch name still counts as an overlap" "$(cat "$WORK"/ov6/*-N901-plain-fix-*.md 2>/dev/null)" 'PR #4260 (outside contributor) also changes scripts/wr/a.sh'
has "the brief carries the Conflicts resolved duty" "$OV1" '## Conflicts resolved'
has "the duty says to merge forward and never rebase" "$OV1" 'git merge origin/main'
lacks "the duty asks for no hand-written Results bullet" "$OV1" 'Append the same lines as one Results bullet'
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0].pop("writes",None); json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/wr-empty.json"
python3 "$SUT" "$WORK/wr-empty.json" --base 4ccb59d --chief BZ --bucket "$WORK/wr-empty" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/wr-empty.err"; wr_rc=$?
[ "$wr_rc" = 1 ] && grep -q "Writes" "$WORK/wr-empty.err" && ! find "$WORK/wr-empty" -name '*.md' 2>/dev/null | grep -q . && pass "missing writes is refused by the brief-lint run, never inferred holds, and no brief is kept" || fail "missing writes rc=$wr_rc: $(cat "$WORK/wr-empty.err")"
ct_count() { printf '%s\n' "$1" | grep -c '^> \*\*Completes ticket:\*\* '; }
ct_no="$(ct_brief 'one PR. completes-ticket: no' "$WORK/ct1")"
has "scope ending completes-ticket: no writes the no line" "$ct_no" "> **Completes ticket:** no"
[ "$(ct_count "$ct_no")" = 1 ] && pass "exactly one Completes ticket line (no)" || fail "Completes ticket line count (no) = $(ct_count "$ct_no")"
ct_yes="$(ct_brief 'one PR. completes-ticket: yes' "$WORK/ct2")"
has "scope ending completes-ticket: yes writes the yes line" "$ct_yes" "> **Completes ticket:** yes"
[ "$(ct_count "$ct_yes")" = 1 ] && pass "exactly one Completes ticket line (yes)" || fail "Completes ticket line count (yes) = $(ct_count "$ct_yes")"
ct_last="$(ct_brief 'completes-ticket: yes in the middle, but later completes-ticket: no' "$WORK/ct3")"
has "the LAST completes-ticket value wins" "$ct_last" "> **Completes ticket:** no"
lacks "an earlier, overridden value writes no yes line" "$ct_last" "> **Completes ticket:** yes"
ct_refuse() {
    local f="$WORK/ctr-$1.json" b="$WORK/ctr-b-$1" o rc=0
    python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0].pop("completes", None); l[0]["writes"]=sys.argv[4]; exec(sys.argv[3]); json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$f" "$2" "${3:-scripts/x/}" || { fail "ct_refuse $1 fixture setup failed"; return 1; }
    [ ! -e "$f.out" ] && pass "ct_refuse $1: no workers .out before the run" || fail "ct_refuse $1: stale $f.out"
    o="$(python3 "$SUT" "$f" --base 4ccb59d --chief BZ --bucket "$b" --repo "$REPO" --handover-root "$WORK/handovers" --no-worktree 2>&1)" || rc=$?
    [ "$rc" = 1 ] && pass "ct_refuse $1: rc 1" || fail "ct_refuse $1: rc=$rc: $o"
    has "ct_refuse $1: the refusal names N901" "$o" "N901"
    has "ct_refuse $1: the refusal says no completes-ticket answer" "$o" "no completes-ticket answer"
    lacks "ct_refuse $1: the refusal is no traceback" "$o" "Traceback"
    [ -z "$(find "$b" -type f -print -quit 2>/dev/null)" ] && pass "ct_refuse $1: nothing in the bucket" || fail "ct_refuse $1: wrote $(find "$b" -type f)"
    [ ! -e "$f.out" ] && pass "ct_refuse $1: no workers .out written" || fail "ct_refuse $1: wrote $f.out"
}
ct_refuse noans-second 'l[1]["completes"]="no"; l.reverse()'
ct_refuse noans-first 'l[1]["completes"]="no"'
ct_refuse noans-design 'del l[1:]' "$WORK/handovers/specs/designs/$KP-9001-x.md"
# The Ship step states the same value and the matching merge command (one value per brief).
lacks "a completes-ticket: no brief states no 'completes-ticket: yes' anywhere" "$ct_no" "completes-ticket: yes"
ship_no="$(printf '%s\n' "$ct_no" | grep '^> 4\. Ship:')"
lacks "a completes-ticket: no Ship step has no --jira-transition" "$ship_no" "--jira-transition"
has "a completes-ticket: no Ship step merges bare" "$ship_no" 'merge-on-green.sh`'
has "a completes-ticket: no Ship step leaves the ticket In Progress" "$ship_no" "In Progress"
ship_yes="$(printf '%s\n' "$ct_yes" | grep '^> 4\. Ship:')"
has "a completes-ticket: yes Ship step keeps --jira-transition" "$ship_yes" "merge-on-green.sh --jira-transition"
has "a completes-ticket: yes Ship step states yes" "$ship_yes" "completes-ticket: yes"
ship_last="$(printf '%s\n' "$ct_last" | grep '^> 4\. Ship:')"
lacks "the LAST value (no) also drives the Ship step" "$ship_last" "--jira-transition"
has "the LAST value (no) writes the bare-merge Ship wording" "$ship_last" "completes-ticket: no (leave the ticket In Progress after the merge)"
# shellcheck disable=SC2016 # literal backticks in the expected brief text
for shape_case in "yes:$ship_yes" "no:$ship_no"; do
    shape_name="${shape_case%%:*}"; shape_ship="${shape_case#*:}"
    has "the $shape_name Ship step names the deferred shape" "$shape_ship" '`- <ask>: deferred → KEY` coverage line'
    has "the $shape_name Ship step names the owed shape" "$shape_ship" '`- <ask>: owed → chief|operator|proof by YYYY-MM-DD`, at most 14 days out'
done
# shellcheck disable=SC2016 # literal backticks in the expected brief text
has "the yes Ship step names the relative merge spelling" "$ship_yes" '`bash scripts/handover/merge-on-green.sh --jira-transition`'
# shellcheck disable=SC2016 # literal backticks in the expected brief text
has "the no Ship step names the relative merge spelling" "$ship_no" '`bash scripts/handover/merge-on-green.sh`'
# shellcheck disable=SC2016 # literal backticks in the expected brief text
has "the yes Ship step ends the merge with the --go GO file" "$ship_yes" 'then `--go <the GO file'
# shellcheck disable=SC2016 # literal backticks in the expected brief text
has "the no Ship step ends the merge with the --go GO file" "$ship_no" 'then `--go <the GO file'
for any_dir_case in "yes:$ship_yes" "no:$ship_no"; do
    any_dir_name="${any_dir_case%%:*}"; any_dir_ship="${any_dir_case#*:}"
    # shellcheck disable=SC2016 # literal backticks in the expected brief text
    has "the $any_dir_name Ship step types the merge as one bare command from the current directory" "$any_dir_ship" 'one bare command from the directory you are in, never after `cd` or joined with `&&`'
    lacks "the $any_dir_name Ship step does not say worktree root" "$any_dir_ship" "worktree root"
done
tpl_file="$(dirname "$0")/../../../docs/handover/worker-brief-template.md"
lacks "the brief template does not say the merge runs from the worktree root" "$(cat "$tpl_file")" "worktree root, followed by"
# shellcheck disable=SC2016 # literal backticks in the expected template text
has "the brief template says one bare command from any directory" "$(tr -d '\n>' < "$tpl_file" | tr -s ' ')" 'one bare command from the directory the worker is in, never after `cd` or joined with `&&`'
has "the brief template says the completes-ticket answer is required" "$(tr -d '\n>' < "$tpl_file" | tr -s ' ')" 'The answer is required: gen-briefs.py refuses a worker entry that states none'
# A claudex worker's classifier refuses merge-path actions, so its Ship step ends at READY: no
# merge command anywhere in the brief, the chief is named as the merger, and the worker waits
# for MERGED. A native worker of the same scope keeps the merge step (asserted above).
cx_brief() { # <completes value> <bucket>
    python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["lane"]="claudex"; l[0].pop("completes", None); l[0]["scope"]="one PR. completes-ticket: "+sys.argv[3]; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/cx.json" "$1" || { fail "claudex ship fixture setup failed"; return 1; }
    python3 "$SUT" "$WORK/cx.json" --base 4ccb59d --chief BZ --bucket "$2" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/cx.err" || fail "claudex ship generation rc=$?: $(cat "$WORK/cx.err")"
    cat "$2"/HIMMEL-9001-N901-plain-fix-*.md 2>/dev/null
}
cx_no="$(cx_brief no "$WORK/cx1")"
ship_cx="$(printf '%s\n' "$cx_no" | grep '^> 4\. Ship:')"
lacks "a claudex Ship step has no merge-on-green.sh" "$ship_cx" "merge-on-green.sh"
lacks "a claudex Ship step has no merge-on-GO clause" "$ship_cx" "Merge only on GO"
has "a claudex Ship step names the chief as the merger" "$ship_cx" "the chief merges"
has "a claudex Ship step waits for MERGED" "$ship_cx" "MERGED #<pr>"
has "a claudex Ship step still ends at READY" "$ship_cx" 'READY <pr> <full-40-hex-head> GREEN'
has "a claudex completes-ticket: no Ship step keeps the clause" "$ship_cx" "completes-ticket: no"
lacks "the claudex brief carries no merge-on-green.sh anywhere" "$cx_no" "merge-on-green.sh"
cx_yes="$(cx_brief yes "$WORK/cx2")"
ship_cxy="$(printf '%s\n' "$cx_yes" | grep '^> 4\. Ship:')"
lacks "a claudex completes-ticket: yes Ship step has no merge-on-green.sh" "$ship_cxy" "merge-on-green.sh"
has "a claudex completes-ticket: yes Ship step keeps the clause" "$ship_cxy" "completes-ticket: yes"
bash "$HERE/brief-lint.sh" "$WORK"/cx1/HIMMEL-9001-N901-plain-fix-*.md 2>"$WORK/lint-cx.err"; rc=$?
[ "$rc" = 0 ] && pass "a claudex brief with the chief-merges Ship step passes brief-lint.sh" || fail "claudex brief-lint rc=$rc: $(cat "$WORK/lint-cx.err")"
bash "$HERE/brief-lint.sh" "$WORK"/ct1/HIMMEL-9001-N901-plain-fix-*.md 2>"$WORK/lint-ct.err"; rc=$?
[ "$rc" = 0 ] && pass "a brief with the Completes ticket line passes brief-lint.sh" || fail "Completes ticket brief-lint rc=$rc: $(cat "$WORK/lint-ct.err")"

# READY is a bullet only and the merge is no message, on every lane.
lane_brief() { # <lane> <completes value> <bucket>
    python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["lane"]=sys.argv[3]; l[0].pop("completes", None); l[0]["scope"]="one PR. completes-ticket: "+sys.argv[4]
if sys.argv[3] not in ("native","claudex"): l[0]["model"]="claude-sonnet-5-5"
json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/ln.json" "$1" "$2" || { fail "lane brief fixture setup failed"; return 1; }
    python3 "$SUT" "$WORK/ln.json" --base 4ccb59d --chief BZ --bucket "$3" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/ln.err" || fail "lane brief generation rc=$?: $(cat "$WORK/ln.err")"
    cat "$3"/HIMMEL-9001-N901-plain-fix-*.md 2>/dev/null
}
bullet_rows() { # <label> <ship line> <expect no MERGED step: 1|0> <expect no second-key: 1|0>
    local ship="$2"
    [ -n "$ship" ] && pass "$1: brief has a Ship step" || fail "$1: brief has no Ship step"
    lacks "$1: no READY message" "$ship" "to the chief quoting your token"
    # shellcheck disable=SC2016 # literal backticks in the expected brief text
    [ "$3" = 1 ] && lacks "$1: no MERGED step" "$ship" 'MERGED, `cd` out'
    [ "$4" = 1 ] && lacks "$1: no second-key message" "$ship" "say so after MERGED"
    has "$1: READY bullet named" "$ship" "never a message"
}
ship_ln_n="$(lane_brief native yes "$WORK/ln1" | grep '^> 4\. Ship:')"
bullet_rows "native yes" "$ship_ln_n" 1 1
ship_ln_nn="$(lane_brief native no "$WORK/ln2" | grep '^> 4\. Ship:')"
bullet_rows "native no" "$ship_ln_nn" 1 0
ship_ln_c="$(lane_brief claudex yes "$WORK/ln3" | grep '^> 4\. Ship:')"
bullet_rows "claudex yes" "$ship_ln_c" 0 1
# shellcheck disable=SC2016 # literal text in the expected brief
has "claudex: chief's MERGED message kept" "$ship_ln_c" 'MERGED #<pr> → <sha>'
ship_ln_o="$(lane_brief openrouter yes "$WORK/ln4" | grep '^> 4\. Ship:')"
bullet_rows "openrouter yes" "$ship_ln_o" 1 1
pre=$(grep -n 'READY <pr> <full head> GREEN' "$HERE/../../../docs/handover/worker-preface.md")
pb=0
for t in "$pre" "$ship_ln_n"; do
    case "$t" in *"never a message"*"bullet"*|*"bullet"*"never a message"*) pb=$((pb + 1)) ;; esac
done
[ "$pb" = 2 ] && pass "preface and brief agree: READY never a message" || fail "preface and brief agree: READY never a message (both must say bullet and never a message; $pb of 2 do)"

# JUDGE-REQUEST has one channel per lane, and the worker docs point at it.
hd="$HERE/../../../docs/handover"
grep 'JUDGE-REQUEST' "$hd/worker-preface.md" | grep -qF 'worker-sections/judge-request.md' && pass "preface: JUDGE-REQUEST points at its section" || fail "preface: JUDGE-REQUEST does not point at worker-sections/judge-request.md"
jr="$hd/worker-sections/judge-request.md"
jrok=0; [ -r "$jr" ] && jrok=1
for w in 'SendMessage' 'send' 'at READY' 'once per head'; do
    [ -r "$jr" ] && grep -qF -- "$w" "$jr" || jrok=0
done
[ "$jrok" = 1 ] && pass "judge-request section: channel per lane" || fail "judge-request section: missing or lacks SendMessage, send, at READY, once per head"
for l in claudex openrouter; do
    grep 'JUDGE-REQUEST' "$hd/worker-preface-$l.md" | grep -qF 'send' && pass "$l preface: JUDGE-REQUEST on the bus" || fail "$l preface: JUDGE-REQUEST not on the bus"
done
# The claudex "Only ... go by bus" list must itself name JUDGE-REQUEST (it spans two lines).
only="$(tr '\n' ' ' < "$hd/worker-preface-claudex.md" | grep -oE 'Only `[^.]*go by bus' | head -1)"
case "$only" in *'JUDGE-REQUEST'*) pass "claudex preface: the Only-by-bus list names JUDGE-REQUEST" ;; *) fail "claudex preface: the Only-by-bus list omits JUDGE-REQUEST ($only)" ;; esac
# The chief's READY fallback: a READY whose head has no judge dispatches one before any GO.
grep -qF 'dispatch the judge now, before any GO' "$hd/chief-sections/merges.md" && pass "merges: READY fallback dispatches the judge" || fail "merges: READY fallback does not say to dispatch the judge now, before any GO"

# A completes-ticket value other than yes or no is refused (it used to fall through to the closing
# merge): nothing is written, and the message names the worker label and the value. Case is ignored.
# shellcheck disable=SC2016  # the backticks are literal characters in the value under test
for bad in partial maybe yess '"no"' '`yes`'; do
    rm -rf "$WORK/ctb-out"
    python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0].pop("completes", None); l[0]["scope"]="one PR. completes-ticket: "+sys.argv[3]; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/ctb.json" "$bad"
    python3 "$SUT" "$WORK/ctb.json" --base 4ccb59d --chief BZ --bucket "$WORK/ctb-out" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/ctb.err"; rc=$?
    [ "$rc" = 1 ] && grep -q "N901" "$WORK/ctb.err" && grep -qF -- "$bad" "$WORK/ctb.err" && pass "completes-ticket: $bad is refused naming the worker and the value" || fail "completes-ticket: $bad rc=$rc: $(cat "$WORK/ctb.err")"
    [ ! -e "$WORK/ctb-out/launch-N901.sh" ] && ! ls "$WORK/ctb-out"/*.md >/dev/null 2>&1 && pass "and nothing is written for $bad" || fail "files written for completes-ticket: $bad"
done
ct_mixed="$(ct_brief 'one PR. completes-ticket: YES' "$WORK/ct5")"
has "an upper-case YES still writes the yes line" "$ct_mixed" "> **Completes ticket:** yes"
ct_mixed="$(ct_brief 'one PR. completes-ticket: No' "$WORK/ct6")"
has "a mixed-case No still writes the no line" "$ct_mixed" "> **Completes ticket:** no"
ct_nl="$(ct_brief "one PR. completes-ticket:
no" "$WORK/ct7")"
has "a value on the next line is read, not refused as empty" "$ct_nl" "> **Completes ticket:** no"
# A bad value earlier in the scope is refused even when a good one comes last.
rm -rf "$WORK/ctb-early"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0].pop("completes", None); l[0]["scope"]="completes-ticket: partial, later completes-ticket: no"; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/ctb.json"
python3 "$SUT" "$WORK/ctb.json" --base 4ccb59d --chief BZ --bucket "$WORK/ctb-early" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/ctb.err"; rc=$?
[ "$rc" = 1 ] && pass "an earlier bad value is refused even when the last value is no" || fail "early bad value rc=$rc"

ct1_gen() {
    python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0].pop("completes", None); l[0].update(json.loads(sys.argv[3])); json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/ct1w.json" "$2" || { fail "10195 fixture setup failed"; return 1; }
    rm -rf "$1"
    python3 "$SUT" "$WORK/ct1w.json" --base 4ccb59d --chief BZ --bucket "$1" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/ct1w.err"; ct1_rc=$?
    ct1_out="$(cat "$1"/*-N901-plain-fix-*.md 2>/dev/null)"
}
ct1_gen "$WORK/ct10195a" '{"desc":"fix the plain thing. Completes ticket: no"}'
[ "$ct1_rc" = 0 ] && pass "10195 a description ending Completes ticket: no is accepted" || fail "10195 desc no rc=$ct1_rc: $(cat "$WORK/ct1w.err")"
has "10195 a description ending Completes ticket: no writes the no header" "$ct1_out" "> **Completes ticket:** no"
lacks "10195 a description ending Completes ticket: no leaves no yes header" "$ct1_out" "> **Completes ticket:** yes"
lacks "10195 a description ending Completes ticket: no states no completes-ticket: yes" "$ct1_out" "completes-ticket: yes"
lacks "10195 a description ending Completes ticket: no has no --jira-transition anywhere" "$ct1_out" "--jira-transition"
ct1_gen "$WORK/ct10195b" '{"completes":"no"}'
has "10195 an explicit completes key no writes the no header" "$ct1_out" "> **Completes ticket:** no"
lacks "10195 an explicit completes key no has no --jira-transition anywhere" "$ct1_out" "--jira-transition"
ct1_gen "$WORK/ct10195c" '{"completes":"yes","desc":"fix the plain thing. Completes ticket: yes"}'
[ "$ct1_rc" = 0 ] && has "10195 an explicit key and a description that agree keep the yes header" "$ct1_out" "> **Completes ticket:** yes" || fail "10195 agreeing sources rc=$ct1_rc: $(cat "$WORK/ct1w.err")"
# shellcheck disable=SC2016  # the backticks are literal characters in the value under test
ct1_gen "$WORK/ct10195d" '{"completes":"no","scope":"`scripts/x/` completes-ticket: no"}'
[ "$ct1_rc" = 0 ] && has "10195 an explicit key and a scope that agree write the no header" "$ct1_out" "> **Completes ticket:** no" || fail "10195 agreeing key and scope rc=$ct1_rc: $(cat "$WORK/ct1w.err")"
# shellcheck disable=SC2016  # the backticks are literal characters in the value under test
for dis in '{"desc":"fix it. Completes ticket: no","scope":"`scripts/x/` completes-ticket: yes"}' \
           '{"completes":"no","desc":"fix it. Completes ticket: yes"}' \
           '{"completes":"yes","scope":"`scripts/x/` completes-ticket: no"}'; do
    ct1_gen "$WORK/ct10195e" "$dis"
    [ "$ct1_rc" = 1 ] && grep -q "N901" "$WORK/ct1w.err" && grep -qi "completes" "$WORK/ct1w.err" && pass "10195 disagreeing sources are refused naming the label and completes: $dis" || fail "10195 disagreement rc=$ct1_rc: $(cat "$WORK/ct1w.err") for $dis"
    [ -z "$ct1_out" ] && pass "10195 and no brief is written for the disagreement" || fail "10195 a brief was written for $dis"
done
for baddesc in 'fix it. Completes ticket: partial' 'fix it. Completes ticket: noo'; do
    ct1_gen "$WORK/ct10195g" "{\"desc\":\"$baddesc\"}"
    [ "$ct1_rc" = 1 ] && grep -q "N901" "$WORK/ct1w.err" && grep -qi "completes" "$WORK/ct1w.err" && pass "10195 a description ending '$baddesc' is refused, not read as yes" || fail "10195 bad description value rc=$ct1_rc: $(cat "$WORK/ct1w.err") for $baddesc"
done
for nodesc in 'fix it. Completes ticket: no (the chief closes it after the merge)' 'fix it. Completes ticket: no. The chief closes it.' 'fix it. completes-ticket: no'; do
    ct1_gen "$WORK/ct10195h" "{\"desc\":\"$nodesc\"}"
    [ "$ct1_rc" = 0 ] && has "10195 a description saying no in the form '$nodesc' writes the no header" "$ct1_out" "> **Completes ticket:** no" || fail "10195 desc form rc=$ct1_rc: $(cat "$WORK/ct1w.err") for $nodesc"
    lacks "10195 a description saying no in the form '$nodesc' has no --jira-transition" "$ct1_out" "--jira-transition"
    ct1_gen "$WORK/ct10195i" "{\"desc\":\"$nodesc\",\"scope\":\"scripts/x/ completes-ticket: yes\"}"
    [ "$ct1_rc" = 1 ] && grep -q "N901" "$WORK/ct1w.err" && grep -qi "completes" "$WORK/ct1w.err" && pass "10195 the same description against a yes scope is refused" || fail "10195 desc form against scope rc=$ct1_rc: $(cat "$WORK/ct1w.err") for $nodesc"
done
ct1_gen "$WORK/ct10195f" '{"completes":"partial"}'
[ "$ct1_rc" = 1 ] && grep -q "N901" "$WORK/ct1w.err" && grep -qi "completes" "$WORK/ct1w.err" && pass "10195 an explicit completes value other than yes or no is refused" || fail "10195 bad explicit value rc=$ct1_rc: $(cat "$WORK/ct1w.err")"

# Windows and WSL are dropped: a worker whose title, desc, why or scope names them is refused (rc 1,
# nothing written) unless it sets platform_removal AND its title says it removes something.
# pl_gen <title> <field> <value> [platform_removal]: one worker with <field> set to <value>.
pl_gen() {
    rm -rf "$WORK/pl-out"
    python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0][sys.argv[3]]=sys.argv[4]
if len(sys.argv)>5: l[0]["platform_removal"]=True if sys.argv[5]=="yes" else sys.argv[5]
json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/pl.json" "$@"
    python3 "$SUT" "$WORK/pl.json" --base 4ccb59d --chief BZ --bucket "$WORK/pl-out" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/pl.err"
}
pl_written() { [ -n "$(find "$WORK/pl-out" -type f -print -quit 2>/dev/null)" ]; }
pl_complete() { ls "$WORK/pl-out"/*.md >/dev/null 2>&1 && ls "$WORK/pl-out"/launch-*.sh >/dev/null 2>&1; }
pl_gen title 'AG-UI session name handles Windows cwd separators'; rc=$?
[ "$rc" = 1 ] && grep -q "N901" "$WORK/pl.err" && grep -qi "windows" "$WORK/pl.err" && ! pl_written && pass "a worker titled with Windows is refused, naming the worker, nothing written" || fail "windows title rc=$rc: $(cat "$WORK/pl.err")"
pl_gen desc 'run the WSL codex lane'; rc=$?
[ "$rc" = 1 ] && ! pl_written && pass "a desc naming WSL is refused" || fail "wsl desc rc=$rc"
pl_gen scope 'the .ps1 twin'; rc=$?
[ "$rc" = 1 ] && ! pl_written && pass "a scope naming a .ps1 file is refused" || fail "ps1 scope rc=$rc"
pl_gen writes 'scripts/old.ps1'; rc=$?
[ "$rc" = 1 ] && ! pl_written && pass "the new writes field preserves the dropped-platform restriction" || fail "ps1 writes rc=$rc"
pl_gen why 'it breaks under Git Bash'; rc=$?
[ "$rc" = 1 ] && ! pl_written && pass "a why naming Git Bash is refused" || fail "git bash why rc=$rc"
pl_gen title 'Remove Windows leftovers' yes; rc=$?
[ "$rc" = 0 ] && pl_complete && pass "a Windows removal worker with platform_removal true is accepted" || fail "removal worker rc=$rc: $(cat "$WORK/pl.err")"
pl_gen title 'Fix Windows leftovers' yes; rc=$?
[ "$rc" = 1 ] && grep -q "platform_removal" "$WORK/pl.err" && ! pl_written && pass "platform_removal true on a non-removal title is refused" || fail "non-removal platform_removal rc=$rc: $(cat "$WORK/pl.err")"
for bad in false yes 1; do
    pl_gen title 'Remove Windows leftovers' "$bad"; rc=$?
    case "$bad" in yes) want=0 ;; *) want=1 ;; esac
    [ "$rc" = "$want" ] && pass "platform_removal $bad on a removal title exits $want (only boolean true is the exemption)" || fail "platform_removal $bad rc=$rc"
done
for bad in 'Fix Windows dropdown rendering' 'Fix the Windows cleanroom'; do
    pl_gen title "$bad" yes; rc=$?
    [ "$rc" = 1 ] && ! pl_written && pass "platform_removal true on '$bad' is refused (no removal verb)" || fail "'$bad' with platform_removal rc=$rc"
done
for good in 'Drop Windows support' 'Sweep Windows leftovers' 'Retire the WSL lane' 'Delete the .ps1 twins' 'Clean up Windows paths' 'Removing Windows code'; do
    pl_gen title "$good" yes; rc=$?
    [ "$rc" = 0 ] && pl_complete && pass "platform_removal true on '$good' is accepted" || fail "'$good' with platform_removal rc=$rc: $(cat "$WORK/pl.err")"
done
for ok in 'Close WRAPPED chief windows' 'Stop worker windows piling up' 'Spread work over 5-hour windows' 'Trim the context-windows report'; do
    pl_gen title "$ok"; rc=$?
    [ "$rc" = 0 ] && pl_complete && pass "'$ok' is chief wording, not the OS" || fail "'$ok' refused rc=$rc: $(cat "$WORK/pl.err")"
done
# Fail closed: with the pattern file gone the script exits 2 rather than briefing unfiltered.
NF="$WORK/nopat"; mkdir -p "$NF"; cp "$SUT" "$NF/gen-briefs.py"; cp "$HERE/salus_marked.py" "$HERE/holds.py" "$HERE/proof_staging.py" "$HERE/minerva_siblings.py" "$NF/"
python3 "$NF/gen-briefs.py" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket "$NF/out" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && pass "a missing pattern file exits 2" || fail "missing pattern file rc=$rc"
pl_gen title 'Remove runtime Windows compatibility'; rc=$?
[ "$rc" = 1 ] && ! pl_written && pass "'runtime Windows' is not excused by the time-window qualifier" || fail "runtime Windows rc=$rc"
for ok in 'cap the context window' 'widen the time window' 'Windowed rate limit' 'the context windows budget'; do
    pl_gen title "$ok"; rc=$?
    [ "$rc" = 0 ] && pl_complete && pass "'$ok' is not a platform mention" || fail "'$ok' refused rc=$rc: $(cat "$WORK/pl.err")"
done

# Every worker and chief pays these two files on every turn: keep the always-on core small
# (rarely-read rules live in docs/handover/worker-sections/ and chief-sections/).
HANDOVER_DOCS="${HANDOVER_DOCS:-$HERE/../../../docs/handover}"
if budget_out="$(bash "$HERE/../../ci/check-doc-byte-budgets.sh" docs/handover/worker-preface.md docs/handover/chief-template.md 2>&1)"; then
    printf '%s\n' "$budget_out"
    pass "worker-preface.md and chief-template.md are within their byte budgets"
else
    printf '%s\n' "$budget_out"
    fail "worker-preface.md or chief-template.md is over its byte budget or cannot be measured"
fi

tr '\n' ' ' < "$HANDOVER_DOCS/worker-preface.md" | grep -Eq 'ONE +turn.*text-only turn' \
    && pass "worker-preface.md tells a worker to batch tool calls into ONE turn and skip text-only turns" \
    || fail "worker-preface.md lacks the batch-tool-calls / no text-only turn rule"

# The renamed templates are regular files and the old paths are gone.
for pair in leg-preface.md:worker-preface.md console-template.md:chief-template.md leg-brief-template.md:worker-brief-template.md; do
    old="${pair%%:*}"; new="${pair##*:}"
    [ -f "$HANDOVER_DOCS/$new" ] && [ ! -L "$HANDOVER_DOCS/$new" ] && pass "$new is a regular file" || fail "$new is missing or not a regular file"
    [ ! -e "$HANDOVER_DOCS/$old" ] && [ ! -L "$HANDOVER_DOCS/$old" ] && pass "$old is gone" || fail "$old still exists"
done
# A worker launched through the launcher's default preface path (the plain
# worker branch, last of the role defaults) gets the worker preface.
# shellcheck disable=SC2016  # $HERE is the launcher's literal text, matched not expanded
launch_preface="$(sed -n 's#.*PREFACE:-\$HERE/../../../\(docs/handover/[a-z-]*\.md\)}.*#\1#p' "$HERE/headed-arm-worker.sh" | tail -n 1)"
[ -n "$launch_preface" ] && cmp -s "$HERE/../../../$launch_preface" "$HANDOVER_DOCS/worker-preface.md" \
    && pass "the launcher's default preface ($launch_preface) is the worker preface, byte for byte" \
    || fail "the launcher's default preface (${launch_preface:-unparsed}) is not the worker preface"

# --- bare --bucket resolves under the handover root; --no-worktree needs a real worktree ---
# (the rows above stub the worktree step, so they skip the existing-worktree check)
mkdir -p "$WORK/hr/tester" "$WORK/gitcwd"
git -C "$WORK/gitcwd" init -q 2>/dev/null
rc=0; (cd "$WORK/gitcwd" && USER_SLUG=tester python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket himmel --repo "$REPO" --handover-root "$WORK/hr" --no-worktree --manifest "$WORK/hr/tester/himmel/fb.json" >"$WORK/bb.out" 2>"$WORK/bb.err") || rc=$?
[ "$rc" = 0 ] && [ -f "$WORK/hr/tester/himmel/launch-N901.sh" ] && pass "a bare --bucket resolves to <handover-root>/<user>/<bucket>" || fail "bare bucket rc=$rc: $(cat "$WORK/bb.err")"
[ ! -e "$WORK/gitcwd/himmel" ] && pass "and writes no stray dir under the cwd" || fail "stray himmel/ dir under the cwd"
grep -q -- "$WORK/hr/tester/himmel/HIMMEL-9001-N901" "$WORK/hr/tester/himmel/launch-N901.sh" 2>/dev/null && pass "the launcher passes an absolute doc path" || fail "launcher doc path not absolute"
rc=0; (cd "$WORK" && python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket ./gitcwd/rel --repo "$REPO" --handover-root "$WORK/hr" --no-worktree >"$WORK/rel.out" 2>"$WORK/rel.err") || rc=$?
[ "$rc" = 1 ] && grep -q 'inside a git checkout' "$WORK/rel.err" && [ ! -e "$WORK/gitcwd/rel" ] && pass "a path --bucket inside a git checkout (outside the handover root) is refused" || fail "git-checkout bucket rc=$rc: $(cat "$WORK/rel.err")"
ln -s "$WORK/gitcwd" "$WORK/hr/tester/link"
rc=0; python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket "$WORK/hr/tester/link/sub" --repo "$REPO" --handover-root "$WORK/hr" --no-worktree >/dev/null 2>"$WORK/lnk.err" || rc=$?
[ "$rc" = 1 ] && grep -q 'inside a git checkout' "$WORK/lnk.err" && [ ! -e "$WORK/gitcwd/sub" ] && pass "a bucket under a handover-root symlink into a git checkout is refused" || fail "symlink bucket rc=$rc: $(cat "$WORK/lnk.err")"
rc=0; python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket "$WORK/hr/tester/abs" --repo "$REPO" --handover-root "$WORK/hr" --no-worktree >/dev/null 2>&1 || rc=$?
[ "$rc" = 0 ] && pass "RED control: an absolute --bucket works unchanged" || fail "absolute bucket rc=$rc"
rc=0; (unset GEN_BRIEFS_NO_WT_CHECK; python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket "$WORK/nw" --repo "$REPO" --handover-root "$WORK/hr" --no-worktree >"$WORK/nw.out" 2>"$WORK/nw.err") || rc=$?
[ "$rc" = 1 ] && [ ! -e "$WORK/nw/launch-N901.sh" ] && pass "--no-worktree with a missing worktree exits 1 and writes nothing" || fail "no-worktree rc=$rc"
has "and prints the exact worktree.sh line" "$(cat "$WORK/nw.err")" "bash scripts/worktree.sh new fix/himmel-9001-plain-fix --no-prune"
NWREPO="$WORK/nwrepo"; git init -q "$NWREPO" && git -C "$NWREPO" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$NWREPO" worktree add -q "$NWREPO/.claude/worktrees/fix+himmel-9001-plain-fix" -b fix/himmel-9001-plain-fix 2>/dev/null
git -C "$NWREPO" worktree add -q "$NWREPO/.claude/worktrees/fix+himmel-9002-hook-fix" -b fix/himmel-9002-hook-fix 2>/dev/null
rc=0; (unset GEN_BRIEFS_NO_WT_CHECK; python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket "$WORK/hr/tester/nw2" --repo "$NWREPO" --handover-root "$WORK/hr" --no-worktree >/dev/null 2>"$WORK/nw2.err") || rc=$?
[ "$rc" = 0 ] && pass "RED control: --no-worktree with existing worktrees works unchanged" || fail "existing worktrees rc=$rc: $(cat "$WORK/nw2.err")"

# --- an adopted repo (a git checkout with no chief-kit of its own): the worktree is made by
# himmel's _new-worktree.sh run inside the adopter, and the launcher names himmel's kit and exports the
# adopter worktree as WORKER_SESSION_REPO (headed-arm.sh starts the session in that dir) ---
KIT="$WORK/kit"; mkdir -p "$KIT/scripts/handover/chief-kit"
mkdir -p "$KIT/scripts/ci"
cp "$SUT" "$HERE/salus_marked.py" "$HERE/holds.py" "$HERE/proof_staging.py" "$HERE/minerva_siblings.py" "$HERE/mirror_heal.py" "$HERE/platform-dropped.re" "$HERE/size-override.sh" "$HERE/worker-token.sh" "$KIT/scripts/handover/chief-kit/"
cp "$HERE/../../ci/ci-trust-paths.txt" "$HERE/../../ci/pr-size-bands.tsv" "$KIT/scripts/ci/"
mkdir -p "$KIT/scripts/lib"; cp "$HERE/../../lib/flags.py" "$HERE/../../lib/flags.tsv" "$HERE/../../lib/go-gate.sh" "$HERE/../../lib/handover-path.sh" "$KIT/scripts/lib/"
cp "$HERE/brief-lint.sh" "$KIT/scripts/handover/chief-kit/"; cp -R "$HERE/../../lib/." "$KIT/scripts/lib/"
export ADP_WT_LOG="$WORK/adp-wt.log"
cat > "$KIT/scripts/_new-worktree.sh" <<'EOF'
#!/usr/bin/env bash
case "$2" in
--no-install) ;;
--resume) [ "$3" = --no-install ] || [ "$3" = --check ] || { echo "_new-worktree.sh stub: unexpected 3rd argument [$3]" >&2; exit 64; } ;;
*) echo "_new-worktree.sh stub: unexpected 2nd argument [$2]" >&2; exit 64 ;;
esac
printf '%s|%s|%s%s\n' "$PWD" "$1" "$2" "${3:+|$3}" >> "$ADP_WT_LOG"
if [ "$2" = --resume ]; then
    [ "$3" = --check ] && { echo "${ADP_CHECK_WORD:-origin}"; exit 0; }
    w="$PWD/.claude/worktrees/${1//\//+}"
    git worktree add -q "$w" "$1"
    echo "RESUMED $w $1 $(git -C "$w" rev-parse HEAD) only-local"
    exit 0
fi
git worktree add -q "$PWD/.claude/worktrees/${1//\//+}" -b "$1"
EOF
ADP="$WORK/adapter"; git init -q "$ADP" && git -C "$ADP" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
ADPBASE="$(git -C "$ADP" rev-parse HEAD)"
rc=0; env -u GEN_BRIEFS_WORKTREE_CMD python3 "$KIT/scripts/handover/chief-kit/gen-briefs.py" "$WORK/workers.json" --base "$ADPBASE" --chief BZ --bucket "$WORK/hr/tester/adp" --repo "$ADP" --handover-root "$WORK/hr" --work-dir "$WORK/w" --deadline 1791475000 --manifest "$WORK/hr/tester/adp/adp.fleet.json" >"$WORK/adp.out" 2>"$WORK/adp.err" || rc=$?
[ "$rc" = 0 ] && pass "an adopted repo generates (rc 0)" || fail "adopted repo rc=$rc: $(cat "$WORK/adp.err") $(cat "$WORK/adp.out")"
has "the adopter worktree is made by himmel's _new-worktree.sh run inside the adopter, without the install step" "$(cat "$WORK/adp-wt.log" 2>/dev/null)" "$ADP|fix/himmel-9001-plain-fix|--no-install"
has "and so is the second worker's" "$(cat "$WORK/adp-wt.log" 2>/dev/null)" "$ADP|fix/himmel-9002-hook-fix|--no-install"
al="$(cat "$WORK/hr/tester/adp/launch-N901.sh" 2>/dev/null)"
has "the adopter launcher names himmel's headed-arm-worker.sh and manifest" "$al" "$KIT/scripts/handover/chief-kit/headed-arm-worker.sh --fleet $WORK/hr/tester/adp/adp.fleet.json --profile worker-impl"
lacks "and not a copy under the adopter" "$al" "$ADP/scripts/handover/chief-kit/"
has "the adopter launcher exports the adopter worktree as WORKER_SESSION_REPO" "$al" "export WORKER_SESSION_REPO=$ADP/.claude/worktrees/fix+himmel-9001-plain-fix"
has "the adopter launcher's manifest add uses himmel's fleet-manifest.sh" "$al" "$KIT/scripts/handover/chief-kit/fleet-manifest.sh add"
has "the adopter brief's ticket-read line uses himmel's jira CLI" "$(cat "$WORK"/hr/tester/adp/$KP-9001-N901-plain-fix-*.md 2>/dev/null)" "node $KIT/scripts/jira/dist/index.js get $KP-9001"
lacks "RED control: a himmel-repo launcher exports no WORKER_SESSION_REPO" "$l1" "WORKER_SESSION_REPO"
AB="$(tr '\n' ' ' < "$WORK"/hr/tester/adp/$KP-9001-N901-plain-fix-*.md | tr -s ' ')"
has "the adopter brief searches luna" "$AB" 'query -c luna "a plain fix"'
has "the adopter brief says it has no Jira mirror" "$AB" "no Jira mirror"
has "the adopter brief says it has no graph lookup" "$AB" "no graph lookup"
lacks "the adopter brief names no jira-himmel search" "$AB" "-c jira-himmel"
lacks "the adopter brief names no worker-graph lookup" "$AB" "worker-graph.sh"
bash "$HERE/brief-lint.sh" "$WORK"/hr/tester/adp/HIMMEL-9001-N901-plain-fix-*.md 2>"$WORK/lint-adp.err"; rc=$?
[ "$rc" = 0 ] && pass "the adopter brief passes brief-lint.sh" || fail "adopter brief brief-lint rc=$rc: $(cat "$WORK/lint-adp.err")"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["worktree_mode"]="resume"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/rs-resume.json"
git -C "$ADP" worktree remove --force "$ADP/.claude/worktrees/fix+himmel-9001-plain-fix"
: > "$ADP_WT_LOG"
rc=0; env -u GEN_BRIEFS_WORKTREE_CMD python3 "$KIT/scripts/handover/chief-kit/gen-briefs.py" "$WORK/rs-resume.json" --base "$ADPBASE" --chief BZ --bucket "$WORK/hr/tester/adp-rs" --repo "$ADP" --handover-root "$WORK/hr" --work-dir "$WORK/w" --deadline 1791475000 >"$WORK/adp-rs.out" 2>"$WORK/adp-rs.err" || rc=$?
[ "$rc" = 0 ] && has "10776 G4 the adopter worktree is resumed by _new-worktree.sh --resume --no-install" "$(cat "$ADP_WT_LOG")" "$ADP|fix/himmel-9001-plain-fix|--resume|--no-install" || fail "10776 G4 rc=$rc: $(cat "$WORK/adp-rs.err")"
has "10776 G4 the adopter brief says where it resumes" "$(cat "$WORK"/hr/tester/adp-rs/$KP-9001-N901-*.md 2>/dev/null)" "resumes at \`$ADPBASE\` (only-local)"
git -C "$ADP" worktree remove --force "$ADP/.claude/worktrees/fix+himmel-9001-plain-fix"
for word in origin none unknown; do
    t="$(unset GEN_BRIEFS_NO_WT_CHECK GEN_BRIEFS_WORKTREE_CMD; ADP_CHECK_WORD=$word python3 "$KIT/scripts/handover/chief-kit/gen-briefs.py" "$WORK/rs-resume.json" --base "$ADPBASE" --chief BZ --bucket "$WORK/hr/tester/adp-nw-$word" --repo "$ADP" --handover-root "$WORK/hr" --no-worktree 2>&1)"; rc=$?
    case "$word" in
    none) has "10776 G5.$word: a branch nowhere is told to create it" "$t" "fix/himmel-9001-plain-fix --no-install"; lacks "10776 G5.$word: and not to resume it" "$t" "--resume" ;;
    *) has "10776 G5.$word: the hint names resume" "$t" "fix/himmel-9001-plain-fix --resume --no-install" ;;
    esac
    [ "$word" != unknown ] || has "10776 G5.unknown: says origin could not be reached" "$t" "origin could not be reached"
done
git -C "$ADP" worktree add -q "$ADP/.claude/worktrees/fix+himmel-9001-plain-fix" fix/himmel-9001-plain-fix
t="$(unset GEN_BRIEFS_NO_WT_CHECK GEN_BRIEFS_WORKTREE_CMD; python3 "$KIT/scripts/handover/chief-kit/gen-briefs.py" "$WORK/rs-resume.json" --base "$ADPBASE" --chief BZ --bucket "$WORK/hr/tester/adp-nw-ok" --repo "$ADP" --handover-root "$WORK/hr" --no-worktree 2>&1)"; rc=$?
[ "$rc" = 0 ] && pass "10776 G6 --no-worktree with an existing resume worktree generates" || fail "10776 G6 rc=$rc: $t"
has "10776 G6 the brief names the tip the worktree is at" "$(cat "$WORK"/hr/tester/adp-nw-ok/$KP-9001-N901-*.md 2>/dev/null)" "resumes at \`$ADPBASE\` (existing worktree)"
lacks "10776 G6 and does not claim to be cut from the base" "$(cat "$WORK"/hr/tester/adp-nw-ok/$KP-9001-N901-*.md 2>/dev/null)" "cut from"
# A salus-marked repo (a .salus marker, or a phi-roots entry) searches nothing: a query would send the ticket title off the machine.
SAL="$WORK/salus-repo"; git init -q "$SAL"; : > "$SAL/.salus"
rc=0; GEN_BRIEFS_WORKTREE_CMD="$WORK/wt.sh" GEN_BRIEFS_NO_WT_CHECK=1 python3 "$KIT/scripts/handover/chief-kit/gen-briefs.py" "$WORK/workers.json" --base "$ADPBASE" --chief BZ --bucket "$WORK/hr/tester/sal" --repo "$SAL" --handover-root "$WORK/hr" --work-dir "$WORK/w" --deadline 1791475000 >"$WORK/sal.out" 2>"$WORK/sal.err" || rc=$?
[ "$rc" = 0 ] && pass "a .salus-marked repo generates (rc 0)" || fail "salus repo rc=$rc: $(cat "$WORK/sal.err")"
SB="$(tr '\n' ' ' < "$WORK"/hr/tester/sal/$KP-9001-N901-plain-fix-*.md 2>/dev/null | tr -s ' ')"
lacks "the salus brief names no luna search" "$SB" "query -c luna"
lacks "the salus brief names no jira-himmel search" "$SB" "-c jira-himmel"
lacks "the salus brief names no worker-graph lookup" "$SB" "worker-graph.sh"
has "the salus brief says in words that it searches nothing" "$SB" "no notes search"
bash "$HERE/brief-lint.sh" "$WORK"/hr/tester/sal/HIMMEL-9001-N901-plain-fix-*.md 2>"$WORK/lint-sal.err"; rc=$?
[ "$rc" = 0 ] && pass "the salus brief passes brief-lint.sh" || fail "salus brief brief-lint rc=$rc: $(cat "$WORK/lint-sal.err")"
PHI="$WORK/phi-repo"; git init -q "$PHI"; mkdir -p "$WORK/home/.config/claude-codex"; printf '%s\n' "$PHI" > "$WORK/home/.config/claude-codex/phi-roots"
rc=0; HOME="$WORK/home" GEN_BRIEFS_WORKTREE_CMD="$WORK/wt.sh" GEN_BRIEFS_NO_WT_CHECK=1 python3 "$KIT/scripts/handover/chief-kit/gen-briefs.py" "$WORK/workers.json" --base "$ADPBASE" --chief BZ --bucket "$WORK/hr/tester/phi" --repo "$PHI" --handover-root "$WORK/hr" --work-dir "$WORK/w" --deadline 1791475000 >"$WORK/phi.out" 2>"$WORK/phi.err" || rc=$?
PB="$(tr '\n' ' ' < "$WORK"/hr/tester/phi/$KP-9001-N901-plain-fix-*.md 2>/dev/null)"
has "a phi-roots repo says it searches nothing" "$PB" "no notes search"
lacks "and names no luna search" "$PB" "query -c luna"
WTR="$WORK/wt-marked-repo"; git init -q "$WTR"; mkdir -p "$WTR/.claude/worktrees/fix+himmel-9001-plain-fix"; : > "$WTR/.claude/worktrees/fix+himmel-9001-plain-fix/.salus"
rc=0; GEN_BRIEFS_WORKTREE_CMD="$WORK/wt.sh" GEN_BRIEFS_NO_WT_CHECK=1 python3 "$KIT/scripts/handover/chief-kit/gen-briefs.py" "$WORK/workers.json" --base "$ADPBASE" --chief BZ --bucket "$WORK/hr/tester/wtm" --repo "$WTR" --handover-root "$WORK/hr" --work-dir "$WORK/w" --deadline 1791475000 >"$WORK/wtm.out" 2>"$WORK/wtm.err" || rc=$?
has "a marker on the worker's own worktree (the repo unmarked) makes that worker's brief search nothing" "$(tr '\n' ' ' < "$WORK"/hr/tester/wtm/$KP-9001-N901-plain-fix-*.md 2>/dev/null)" "no notes search"
DEN="$WORK/deny-repo"; git init -q "$DEN"; mkdir -p "$WORK/home2/.config/claude-glm"; printf '%s\n' "$DEN" > "$WORK/home2/.config/claude-glm/egress-denylist"
rc=0; HOME="$WORK/home2" GEN_BRIEFS_WORKTREE_CMD="$WORK/wt.sh" GEN_BRIEFS_NO_WT_CHECK=1 python3 "$KIT/scripts/handover/chief-kit/gen-briefs.py" "$WORK/workers.json" --base "$ADPBASE" --chief BZ --bucket "$WORK/hr/tester/den" --repo "$DEN" --handover-root "$WORK/hr" --work-dir "$WORK/w" --deadline 1791475000 >"$WORK/den.out" 2>"$WORK/den.err" || rc=$?
has "an egress-denylist repo says it searches nothing" "$(tr '\n' ' ' < "$WORK"/hr/tester/den/$KP-9001-N901-plain-fix-*.md 2>/dev/null)" "no notes search"
# The generator and the lint share one classifier, so they agree on a linked worktree outside a marked primary and on a repo that holds a listed root.
GPR="$WORK/marked-primary"; git init -q "$GPR"; : > "$GPR/.salus"; git -C "$GPR" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q --allow-empty -m init
git -C "$GPR" worktree add -q "$WORK/outside-wt" -b outside-wt
rc=0; GEN_BRIEFS_WORKTREE_CMD="$WORK/wt.sh" GEN_BRIEFS_NO_WT_CHECK=1 python3 "$KIT/scripts/handover/chief-kit/gen-briefs.py" "$WORK/workers.json" --base "$ADPBASE" --chief BZ --bucket "$WORK/hr/tester/owt" --repo "$WORK/outside-wt" --handover-root "$WORK/hr" >/dev/null 2>"$WORK/owt.err" || rc=$?
OB="$(tr '\n' ' ' < "$WORK"/hr/tester/owt/$KP-9001-N901-plain-fix-*.md 2>/dev/null)"
has "a linked worktree outside a marked primary: the brief says it searches nothing" "$OB" "no notes search"
lacks "and names no luna search" "$OB" "query -c luna"
bash "$HERE/brief-lint.sh" "$WORK"/hr/tester/owt/HIMMEL-9001-N901-plain-fix-*.md 2>"$WORK/lint-owt.err"; rc=$?
[ "$rc" = 0 ] && pass "and the lint agrees (passes it)" || fail "outside-worktree brief brief-lint rc=$rc: $(cat "$WORK/lint-owt.err")"
HLR="$WORK/holds-root"; git init -q "$HLR"; mkdir -p "$HLR/vault" "$WORK/home3/.config/claude-codex"; printf '%s\n' "$HLR/vault" > "$WORK/home3/.config/claude-codex/phi-roots"
rc=0; HOME="$WORK/home3" GEN_BRIEFS_WORKTREE_CMD="$WORK/wt.sh" GEN_BRIEFS_NO_WT_CHECK=1 python3 "$KIT/scripts/handover/chief-kit/gen-briefs.py" "$WORK/workers.json" --base "$ADPBASE" --chief BZ --bucket "$WORK/hr/tester/hlr" --repo "$HLR" --handover-root "$WORK/hr" >/dev/null 2>"$WORK/hlr.err" || rc=$?
has "a repo that holds a listed root: the brief says it searches nothing" "$(tr '\n' ' ' < "$WORK"/hr/tester/hlr/$KP-9001-N901-plain-fix-*.md 2>/dev/null)" "no notes search"
HOME="$WORK/home3" bash "$HERE/brief-lint.sh" "$WORK"/hr/tester/hlr/HIMMEL-9001-N901-plain-fix-*.md 2>"$WORK/lint-hlr.err"; rc=$?
[ "$rc" = 0 ] && pass "and the lint agrees (passes it)" || fail "holds-root brief brief-lint rc=$rc: $(cat "$WORK/lint-hlr.err")"
ADP2="$WORK/adapter2"; git init -q "$ADP2"
rc=0; (unset GEN_BRIEFS_NO_WT_CHECK; python3 "$KIT/scripts/handover/chief-kit/gen-briefs.py" "$WORK/workers.json" --base "$ADPBASE" --chief BZ --bucket "$WORK/hr/tester/adp2" --repo "$ADP2" --handover-root "$WORK/hr" --no-worktree >/dev/null 2>"$WORK/adp2.err") || rc=$?
has "an adopter --no-worktree refusal prints himmel's _new-worktree.sh line, not a worktree.sh the adopter lacks" "$(cat "$WORK/adp2.err")" "$KIT/scripts/_new-worktree.sh fix/himmel-9001-plain-fix --no-install"
[ "$rc" = 1 ] && [ ! -e "$WORK/hr/tester/adp2/launch-N901.sh" ] && pass "and exits 1 writing no launcher" || fail "adopter no-worktree refusal rc=$rc"
rc=0; (cd "$WORK" && unset GEN_BRIEFS_NO_WT_CHECK; python3 "$KIT/scripts/handover/chief-kit/gen-briefs.py" "$WORK/workers.json" --base "$ADPBASE" --chief BZ --bucket "$WORK/hr/tester/adp3" --repo adapter --handover-root "$WORK/hr" --no-worktree >/dev/null 2>"$WORK/adp3.err") || rc=$?
has "a relative --repo still exports an absolute worktree path" "$(cat "$WORK/hr/tester/adp3/launch-N901.sh" 2>/dev/null)" "export WORKER_SESSION_REPO=$ADP/.claude/worktrees/fix+himmel-9001-plain-fix"

# --- the rm kind: a release-manager brief filled from docs/handover/rm-brief-template.md ---
cat > "$WORK/rm.json" <<EOF
[
 {"kind":"rm","label":"N910","keys":["HIMMEL-9010"],"slug":"rm","release":"R1","versions":"v1 + v2, current v1","epoch":3,"state_dir":"$WORK/hr/tester/himmel/release/R1","mode":"observe"}
]
EOF
: > "$WT_LOG"
# an rm worker with an ab_arm is refused: its launcher applies no A/B arm
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["ab_arm"]="400k"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/rm.json" "$WORK/rm-ab.json"
rc=0; python3 "$SUT" "$WORK/rm-ab.json" --base 4ccb59d --chief BZ --bucket "$WORK/rmb-ab" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/hr" --work-dir "$WORK/w" --deadline 1791475000 >/dev/null 2>"$WORK/rm-ab.err" || rc=$?
[ "$rc" = 1 ] && grep -q 'ab_arm' "$WORK/rm-ab.err" && [ ! -e "$WORK/rmb-ab/launch-N910.sh" ] && pass "an rm worker with an ab_arm is refused before anything is written" || fail "rm ab_arm rc=$rc"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["release"]="r"*120; l[0]["state_dir"]=sys.argv[3]+"/"+"r"*120; json.dump(l,open(sys.argv[2],"w"))' "$WORK/rm.json" "$WORK/rm-long.json" "$WORK/hr/tester/himmel/release"
rc=0; python3 "$SUT" "$WORK/rm-long.json" --base 4ccb59d --chief BZ --bucket "$WORK/rmb-long" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/hr" --work-dir "$WORK/w" --deadline 1791475000 >/dev/null 2>"$WORK/rm-long.err" || rc=$?
[ "$rc" = 1 ] && grep -q '128' "$WORK/rm-long.err" && [ ! -e "$WORK/rmb-long/launch-N910.sh" ] && pass "9537 e: an rm worker whose name is over the bus limit is refused naming 128, nothing written" || fail "9537 e: rm over-limit rc=$rc: $(cat "$WORK/rm-long.err")"
rmout="$(python3 "$SUT" "$WORK/rm.json" --base 4ccb59d --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/rmb" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/hr" --work-dir "$WORK/w" --deadline 1791475000 --manifest "$WORK/rmb/rmf.json" 2>&1)"; rc=$?
[ "$rc" = 0 ] && pass "an rm worker generates (rc 0)" || fail "rm rc=$rc: $rmout"
RMD="$WORK/rmb/HIMMEL-9010-N910-rm-R1-2026-10-08.md"
[ -f "$RMD" ] && [ -f "$WORK/rmb/launch-N910.sh" ] && pass "an rm worker writes <KEY>-<label>-rm-<R>-<date>.md and its launcher" || fail "rm files missing in $WORK/rmb"
[ ! -s "$WT_LOG" ] && pass "an rm worker creates no worktree" || fail "worktree stub called: $(cat "$WT_LOG")"
RMB="$(sed 's/^> *//' "$RMD" 2>/dev/null | tr '\n' ' ' | tr -s ' ')"
has "the rm brief carries the release and its versions" "$RMB" 'Release manager for R1 (v1 + v2, current v1)'
has "the rm brief names the lease epoch to acquire" "$RMB" '--expect-epoch 3'
has "the rm brief names the state directory" "$RMB" "State directory \`$WORK/hr/tester/himmel/release/R1\`"
has "the rm brief carries a minted token in the RM shape" "$RMB" 'BZ-RM-R1-'
has "the rm brief carries the opus tier line" "$RMB" '**Tier:** opus'
has "the rm brief resumes in the release scratch dir" "$(head -3 "$RMD" 2>/dev/null)" "/.cache/himmel/rm/R1/scratch"
if sed 's/REQ <id>/REQ/' "$RMD" 2>/dev/null | grep -Eq '<[A-Za-z$]'; then fail "the rm brief keeps an unfilled placeholder: $(sed 's/REQ <id>/REQ/' "$RMD" | grep -E '<[A-Za-z$]' | head -2)"; else pass "the rm brief keeps no unfilled placeholder"; fi
RML="$(cat "$WORK/rmb/launch-N910.sh" 2>/dev/null)"
has "the rm launcher arms the release-manager profile for its release" "$RML" '--profile release-manager --rm-release R1'
has "the rm launcher skips the prior-art lint an rm brief has no field for" "$RML" '--no-prior-art-check'
has "the printed manifest line is native" "$rmout" "--lane native"
rmbad() { # <name> <python edit> <stderr fragment>: refused, rc 1, nothing written
    local n="$1" edit="$2" frag="$3"
    rm -rf "$WORK/rmbad" "$WORK/rmbad.json"
    python3 -I -c "import json,sys; l=json.load(open(sys.argv[1])); d=l[0]; $edit; json.dump(l,open(sys.argv[2],'w'))" "$WORK/rm.json" "$WORK/rmbad.json" || { fail "$n (fixture setup failed)"; return; }
    python3 "$SUT" "$WORK/rmbad.json" --base 4ccb59d --chief BZ --bucket "$WORK/rmbad" --repo "$REPO" --handover-root "$WORK/h" >/dev/null 2>"$WORK/rmbad.err"; rc=$?
    if [ "$rc" = 1 ] && grep -q "$frag" "$WORK/rmbad.err" && ! ls "$WORK/rmbad"/* >/dev/null 2>&1; then pass "$n"; else fail "$n (rc=$rc, err: $(cat "$WORK/rmbad.err"))"; fi
}
rmbad "an rm worker with a release holding a slash is refused" 'd["release"]="a/b"' "release"
rmbad "an rm worker with a non-integer epoch is refused" 'd["epoch"]="three"' "epoch"
rmbad "an rm worker with a negative epoch is refused" 'd["epoch"]=-1' "epoch"
rmbad "an rm worker with a mode other than observe or live is refused" 'd["mode"]="dry"' "mode"
rmbad "an rm worker missing its state_dir is refused" 'del d["state_dir"]' "state_dir"
rmbad "an rm worker on a non-native lane is refused" 'd["lane"]="claudex"' "lane"
rmbad "an rm worker whose state_dir names another release is refused" 'd["state_dir"]="/h/tester/himmel/release/R2"' "must end in release/R1"
rmbad "an rm worker whose state_dir is not under a release directory is refused" 'd["state_dir"]="/h/tester/himmel/R1"' "must end in release/R1"
rmbad "an rm worker on a non-opus model is refused" 'd["model"]="claude-sonnet-5-5"' "opus"

# --- every brief's front matter parses as YAML and the description reads back as the folded text ---
fm_desc() { # <doc>: the parsed description of the doc's front matter, or PARSE-ERROR
    python3 -I -c 'import sys,yaml
t=open(sys.argv[1],encoding="utf-8").read().split("\n---\n")[0].lstrip("-\n")
try: print(yaml.safe_load(t)["description"],end="")
except Exception: print("PARSE-ERROR",end="")' "$1"
}
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["desc"]="Operator ask: x\nsay \"y\""; l[0]["label"]="N911"; l[0]["slug"]="colon-desc"; json.dump(l,open(sys.argv[2],"w"),ensure_ascii=False)' "$WORK/workers.json" "$WORK/y-colon.json"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["desc"]="café \U0001F680 ok"; l[0]["label"]="N912"; l[0]["slug"]="utf-desc"; json.dump(l,open(sys.argv[2],"w"),ensure_ascii=False)' "$WORK/workers.json" "$WORK/y-utf.json"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["label"]="N914"; l[0]["slug"]="plain-desc"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/y-plain.json"
for f in y-colon y-utf y-plain; do
    python3 "$SUT" "$WORK/$f.json" --base 4ccb59d --chief BZ --bucket "$WORK/yb" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/hr" --work-dir "$WORK/w" --deadline 1791475000 >/dev/null 2>"$WORK/$f.err" || fail "$f generates (err: $(cat "$WORK/$f.err"))"
done
YC="$(ls "$WORK"/yb/*-N911-*.md 2>/dev/null)"; YU="$(ls "$WORK"/yb/*-N912-*.md 2>/dev/null)"
[ "$(fm_desc "$YC")" = 'Operator ask: x say "y"' ] && pass "a desc with a colon and a newline parses back to the folded text" || fail "colon desc parsed as: $(fm_desc "$YC")"
[ "$(fm_desc "$YU")" = "caf$(printf '\303\251') $(printf '\360\237\232\200') ok" ] && pass "a non-ASCII desc parses back unchanged" || fail "utf desc parsed as: $(fm_desc "$YU")"
lacks "and its raw description line holds no \\u escape" "$(grep '^description:' "$YU" 2>/dev/null)" '\u'
[ "$(fm_desc "$(ls "$WORK"/yb/*-N914-*.md 2>/dev/null)")" = "fix the plain thing" ] && pass "a plain desc still parses to itself" || fail "plain desc parsed as: $(fm_desc "$(ls "$WORK"/yb/*-N914-*.md 2>/dev/null)")"
[ "$(fm_desc "$RMD")" = 'Release manager for R1 (v1 + v2, current v1): run the armed verb, STATUS, BURN-DOWN or READY' ] && pass "the rm brief's description parses back to the template text" || fail "rm desc parsed as: $(fm_desc "$RMD")"
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["versions"]="v1 \"q\" \\ z"; l[0]["label"]="N913"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/rm.json" "$WORK/rm-q.json"
python3 "$SUT" "$WORK/rm-q.json" --base 4ccb59d --chief BZ --bucket "$WORK/rmq" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/hr" --work-dir "$WORK/w" --deadline 1791475000 >/dev/null 2>"$WORK/rm-q.err" || fail "the quoting rm generates (err: $(cat "$WORK/rm-q.err"))"
[ "$(fm_desc "$(ls "$WORK"/rmq/*-N913-*.md 2>/dev/null)")" = 'Release manager for R1 (v1 "q" \ z): run the armed verb, STATUS, BURN-DOWN or READY' ] && pass "an rm versions string holding a quote and a backslash parses back unchanged" || fail "rm quoting desc parsed as: $(fm_desc "$(ls "$WORK"/rmq/*-N913-*.md 2>/dev/null)")"

# --- a brief naming VM work carries the guest-exec line; one that does not stays without it ---
python3 -I -c "import json,sys; l=json.load(open(sys.argv[1])); l[0]['why']='the install must be proven on a test VM first'; json.dump(l,open(sys.argv[2],'w'))" "$WORK/workers.json" "$WORK/vmlegs.json"
rc=0; python3 "$SUT" "$WORK/vmlegs.json" --base 4ccb59d --chief BZ --bucket "$WORK/vmb" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/hr" --work-dir "$WORK/w" --deadline 1791475000 >"$WORK/vm.out" 2>&1 || rc=$?
[ "$rc" = 0 ] && pass "a workers file naming VM work generates (rc 0)" || fail "vm workers rc=$rc: $(cat "$WORK/vm.out")"
VMB1="$(tr '\n' ' ' < "$WORK/vmb/$KP-9001-N901-plain-fix-2026-10-08.md" 2>/dev/null | tr -s ' ')"
VMB2="$(tr '\n' ' ' < "$WORK/vmb/$KP-9002-N902-hook-fix-2026-10-08.md" 2>/dev/null | tr -s ' ')"
has "a brief naming VM work says to drive the guest only through guest-exec.sh" "$VMB1" "drive the guest only through guest-exec.sh"
lacks "a brief that names no VM work does not carry the guest-exec line" "$VMB2" "guest-exec.sh"
bash "$HERE/brief-lint.sh" "$WORK/vmb/HIMMEL-9001-N901-plain-fix-2026-10-08.md" 2>"$WORK/vmlint.err"; rc=$?
[ "$rc" = 0 ] && pass "the VM brief passes brief-lint.sh" || fail "vm brief brief-lint rc=$rc: $(cat "$WORK/vmlint.err")"

# --- a grants list renders a Pre-granted follow-ups block; a grant reaching a forbidden path or a bypass is refused ---
python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])); l[0]["grants"]=[{"text":"add the RED row to the harness suite","paths":["scripts/handover/chief-kit/test-gen-briefs.sh"]},{"text":"mirror the change in the twin","paths":["scripts/a.sh","scripts/b.sh"]}]; json.dump(l[:1],open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/gr.json" || fail "grants fixture setup failed"
python3 "$SUT" "$WORK/gr.json" --base 4ccb59d --chief BZ --bucket "$WORK/gr" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/gr.err"; rc=$?
[ "$rc" = 0 ] && pass "a worker with grants generates (rc 0)" || fail "grants rc=$rc: $(cat "$WORK/gr.err")"
GR="$(cat "$WORK"/gr/$KP-9001-N901-plain-fix-*.md 2>/dev/null)"
has "a brief with grants carries the Pre-granted follow-ups block" "$GR" "> **Pre-granted follow-ups**"
# shellcheck disable=SC2016 # literal backticks in the sed pattern
GR_NONCE="$(sed -n 's/^> \*\*RETASK:\*\* your nonce is `\([^`]*\)`.*/\1/p' "$WORK"/gr/HIMMEL-9001-N901-plain-fix-*.md)"
if [ -n "$GR_NONCE" ]; then has "the grants block binds the ruling to the worker's own nonce" "$GR" "\`RULING $GR_NONCE grant=<Gn> :: <action>\`"; else fail "no RETASK nonce in the grants brief"; fi
# shellcheck disable=SC2016 # literal backticks in the expected brief text
has "G1 names its text and backticked path" "$GR" '> - G1 add the RED row to the harness suite: `scripts/handover/chief-kit/test-gen-briefs.sh`'
# shellcheck disable=SC2016 # literal backticks in the expected brief text
has "G2 lists every path it names" "$GR" '> - G2 mirror the change in the twin: `scripts/a.sh`, `scripts/b.sh`'
has "an off-grant ruling gets a needs-rebrief FINDING" "$GR" "FINDING needs-rebrief <Gn>"
# shellcheck disable=SC2016 # literal backticks in the expected brief text
lacks "the grants block no longer says the chief runs holds.py grant" "$GR" 'Your chief runs `holds.py grant`'
has "the chief records the ruling and the worker acts on it" "$GR" 'Your chief records the ruling, and you act on it once you have it.'
bash "$HERE/brief-lint.sh" "$WORK"/gr/HIMMEL-9001-N901-plain-fix-*.md 2>"$WORK/grlint.err"; rc=$?
[ "$rc" = 0 ] && pass "the grants brief passes brief-lint.sh" || fail "grants brief brief-lint rc=$rc: $(cat "$WORK/grlint.err")"
lacks "a worker without grants carries no grants block" "$ct_no" "Pre-granted follow-ups"
grbad() { # <name> <python edit of the grant g> <stderr fragment>
    rm -rf "$WORK/grbad" "$WORK/grbad.json"
    python3 -I -c "import json,sys; l=json.load(open(sys.argv[1])); g={'text':'fix the twin','paths':['scripts/a.sh']}; $2; l[0]['grants']=[g]; json.dump(l[:1],open(sys.argv[2],'w'))" "$WORK/workers.json" "$WORK/grbad.json" || { fail "$1 (fixture setup failed)"; return; }
    python3 "$SUT" "$WORK/grbad.json" --base 4ccb59d --chief BZ --bucket "$WORK/grbad" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/grbad.err"; rc=$?
    if [ "$rc" = 1 ] && grep -q -- "$3" "$WORK/grbad.err" && ! ls "$WORK/grbad"/* >/dev/null 2>&1; then pass "$1"; else fail "$1 (rc=$rc, err: $(cat "$WORK/grbad.err"))"; fi
}
grbad "a grant with no paths is refused" 'g["paths"]=[]' "must name its paths"
grbad "a grant naming a settings file is refused" 'g["paths"]=[".claude/settings.json"]' "settings, CI-workflow or trust path"
grbad "a grant naming a CI workflow is refused" 'g["paths"]=[".github/workflows/ci.yml"]' "settings, CI-workflow or trust path"
grbad "a grant naming a ci-trust-paths file is refused" 'g["paths"]=["scripts/handover/chief-kit/brief-lint.sh"]' "settings, CI-workflow or trust path"
grbad "a grant whose text names a bypass is refused" 'g["text"]="skip review with SKIP_CR"' "never carries a bypass"
grbad "a grant whose text names an amend is refused" 'g["text"]="amend the first commit"' "never carries a bypass"
grbad "a grant with a glob path is refused" 'g["paths"]=["scripts/*.sh"]' "literal repo-relative file path"
grbad "a grant with a parent-relative path is refused" 'g["paths"]=["../x.sh"]' "literal repo-relative file path"
grbad "a dot-prefixed spelling of a workflow path is refused" 'g["paths"]=["./.github/workflows/ci.yml"]' "literal repo-relative file path"
grbad "a doubled-slash spelling of a trust path is refused" 'g["paths"]=["scripts/handover//chief-kit/brief-lint.sh"]' "literal repo-relative file path"
grbad "a grant path with a trailing slash is refused" 'g["paths"]=["scripts/"]' "literal repo-relative file path"
grbad "a grant path naming the repo root is refused" 'g["paths"]=["."]' "literal repo-relative file path"
mkdir -p "$REPO/grantdir" || fail "grantdir fixture setup failed"
grbad "a grant path naming an existing directory is refused" 'g["paths"]=["grantdir"]' "literal repo-relative file path"
grbad "a grant path holding a backtick is refused" 'g["paths"]=["scripts/a`.sh"]' "literal repo-relative file path"
grbad "a grant whose text names a short-flag force push is refused" 'g["text"]="git push -f origin main"' "never carries a bypass"
grbad "a grant whose text names a spaced force push is refused" 'g["text"]="force push the branch"' "never carries a bypass"
grbad "a grant whose text holds a backtick is refused" 'g["text"]="fix "+chr(96)+"x"' "<placeholder>"
grbad "a grant whose text holds a control character is refused" 'g["text"]="fix\tthe twin"' "<placeholder>"
grbad "a grant with a placeholder in its text is refused" 'g["text"]="edit <file>"' "<placeholder>"
grbad "a grant with an extra key is refused" 'g["why"]="x"' "exactly {text, paths}"

python3 "$SUT" >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && pass "no arguments is a usage error (rc 2)" || fail "usage rc=$rc"

# --- a ticket whose body lacks a DoD or a Proof is refused, the ticket printed for the chief to fix ---
pm() { # <KEY> <body>: a mirror ticket with that Description
    printf -- '---\nkey: %s\n---\n# %s: t\n\n## Description\n\n%s\n\n## Comments\n\nnone\n' "$1" "$1" "$2" > "$GEN_BRIEFS_MIRROR/$1.md"
}
PROOF_TAIL=$'\n\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n'
pm HIMMEL-9001 $'Edit scripts/x.\n\nDoD\n- the row is green\n'
pm HIMMEL-9002 "Edit scripts/hooks/h.sh.$PROOF_TAIL"
pm HIMMEL-9003 "Edit the hook.$PROOF_TAIL"
rc=0; python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket "$WORK/pb" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/pb.err" || rc=$?
[ "$rc" = 1 ] && pass "proof: a ticket with a DoD but no Proof is refused (rc 1)" || fail "proof: no-Proof rc=$rc"
has "proof: the refusal names the ticket and the missing section" "$(cat "$WORK/pb.err")" "HIMMEL-9001 lacks Proof"
has "proof: the refusal prints the ticket body for the chief to fix" "$(cat "$WORK/pb.err")" "Edit scripts/x."
lacks "proof: a ticket that has both is not named" "$(cat "$WORK/pb.err")" "HIMMEL-9002 lacks"
[ ! -e "$WORK/pb/launch-N901.sh" ] && pass "proof: nothing is written for a refused ticket" || fail "proof: wrote files for a refused ticket"
pm HIMMEL-9001 "Edit scripts/x.$PROOF_TAIL"
rc=0; python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket "$WORK/pb" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/pb.err" || rc=$?
[ "$rc" = 0 ] && pass "proof: tickets that all have DoD and Proof generate" || fail "proof: complete tickets rc=$rc: $(cat "$WORK/pb.err")"
pm HIMMEL-9003 $'Edit the hook.\n\nDoD\n- the row is green\n\nProof\nTBD\n'
rc=0; python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket "$WORK/pb2" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/pb2.err" || rc=$?
[ "$rc" = 1 ] && has "proof: a placeholder Proof on the second key of a worker is refused" "$(cat "$WORK/pb2.err")" "HIMMEL-9003 lacks Proof" || fail "proof: placeholder rc=$rc"
rm -f "$GEN_BRIEFS_MIRROR/HIMMEL-9003.md"
rc=0; python3 "$SUT" "$WORK/workers.json" --base 4ccb59d --chief BZ --bucket "$WORK/pb3" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/pb3.err" || rc=$?
[ "$rc" = 0 ] && has "proof: a ticket missing from the mirror warns and does not refuse (mirror lag)" "$(cat "$WORK/pb3.err")" "HIMMEL-9003" || fail "proof: absent mirror rc=$rc"

# --- an optional inherited key renders the Inherited PR block; a bad value is refused ---
inh_gen() { # <python expr for the inherited value, or -: writes N901 alone into $WORK/inh; sets inh_rc
    rm -rf "$WORK/inh" "$WORK/inh.json" "$WORK/inh.err"
    inh_rc=1
    python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]
if sys.argv[3] != "-": l[0]["inherited"]=eval(sys.argv[3])
json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/inh.json" "$1" || return 1
    python3 "$SUT" "$WORK/inh.json" --base 4ccb59d --chief BZ --bucket "$WORK/inh" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/inh.err"; inh_rc=$?
}
inh_gen "{'pr': 4033, 'authors': ['Ada Lovelace', 'Alan Turing'], 'mode': 'takeover'}"
inh_brief="$(cat "$WORK/inh"/$KP-9001-N901-plain-fix-*.md 2>/dev/null)"
[ "$inh_rc" = 0 ] && pass "a worker with a valid inherited key generates (rc 0)" || fail "inherited worker rc=$inh_rc: $(cat "$WORK/inh.err")"
has "a worker with inherited renders the Inherited PR block" "$inh_brief" "> **Inherited PR (the resume of an \`ORPHAN PR\`"
has "the Inherited PR block names the PR number" "$inh_brief" "PR \`4033\`"
has "the Inherited PR block names every original author" "$inh_brief" "by \`Ada Lovelace, Alan Turing\`"
has "the Inherited PR block carries the mode" "$inh_brief" "Mode: \`takeover\`"
has "the Inherited PR block keeps the disposition rule" "$inh_brief" "**Before the first push, decide a disposition**"
inh_gen -
plain_brief="$(cat "$WORK/inh"/$KP-9001-N901-plain-fix-*.md 2>/dev/null)"
[ "$inh_rc" = 0 ] && [ -n "$plain_brief" ] && lacks "a worker without inherited renders no Inherited PR block" "$plain_brief" "Inherited PR" || fail "plain worker rc=$inh_rc or no brief written"
inhbad() { # <name> <python expr for the inherited value>: refused, rc 1, nothing written
    inh_gen "$2"
    if [ "$inh_rc" = 1 ] && grep -q "inherited" "$WORK/inh.err" && ! ls "$WORK/inh"/*.md >/dev/null 2>&1; then pass "$1"; else fail "$1 (rc=$inh_rc, err: $(cat "$WORK/inh.err"))"; fi
}
inhbad "an inherited key that is not an object is refused" "'4033'"
inhbad "an inherited key with an empty authors list is refused" "{'pr': 4033, 'authors': [], 'mode': 'resume'}"
inhbad "an inherited key with authors as a bare string is refused" "{'pr': 4033, 'authors': 'Ada', 'mode': 'resume'}"
inhbad "an inherited key with a pr that is not an integer is refused" "{'pr': '4033', 'authors': ['Ada'], 'mode': 'resume'}"
inhbad "an inherited key with a mode other than resume or takeover is refused" "{'pr': 4033, 'authors': ['Ada'], 'mode': 'fork'}"
inhbad "an inherited key with no mode is refused" "{'pr': 4033, 'authors': ['Ada']}"

# A worker whose scope Writes name scripts/config-ui/ launches with worker-e2e (worker-impl plus the
# Playwright MCP server) and its brief says how to look at the page; any other worker stays on worker-impl.
ui_gen() { # <scope prefix or -> <profile key or ->: one worker generated into $WORK/ui
    rm -rf "$WORK/ui"; ui_rc=1
    python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]
if sys.argv[3] != "-": l[0]["writes"]=sys.argv[3]
if sys.argv[4] != "-": l[0]["profile"]=sys.argv[4]
json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/ui.json" "$1" "$2" || return 1
    python3 "$SUT" "$WORK/ui.json" --base 4ccb59d --chief BZ --bucket "$WORK/ui" --repo "$REPO" --handover-root "$WORK/h" --no-worktree >/dev/null 2>"$WORK/ui.err"; ui_rc=$?
    ui_launch="$(cat "$WORK/ui"/launch-N901.sh 2>/dev/null)"; ui_brief="$(cat "$WORK/ui"/$KP-9001-N901-plain-fix-*.md 2>/dev/null)"
}
ui_mcp() { # the mcp= field a dry-run launch with <profile> reports for the generated brief
    mkdir -p "$WORK/uiarm"; sed "s|^resume_cwd:.*|resume_cwd: $WORK|" "$WORK/ui"/HIMMEL-9001-N901-plain-fix-*.md > "$WORK/uiarm/HIMMEL-9001-N901-copy.md"
    HEADED_ARM_WORKER_PREFLIGHT="$WORK/preflight.sh" WORKER_SESSION_REPO="$WORK" bash "$HERE/headed-arm-worker.sh" --dry-run --fleet "$(arm_manifest "$WORK/uiarm" "$WORK/uiarm/$KP-9001-N901-copy.md")" --profile "$1" $KP-9001-N901 "$WORK/uiarm/$KP-9001-N901-copy.md" "$WORK/uiarm/signal" 9999999999 "$WORK/uiarm/log" claude-sonnet-5-5 2>&1 | grep -o ' mcp=[^ ]*'
}
ui_gen "Writes scripts/config-ui/page.ts." -
[ "$ui_rc" = 0 ] && pass "a config-ui worker generates (rc 0)" || fail "config-ui worker rc=$ui_rc: $(cat "$WORK/ui.err")"
has "a config-ui worker's launcher arms worker-e2e" "$ui_launch" "--profile worker-e2e --chief BZ"
has "a config-ui worker's brief says the chief starts himmelctl ui from the worker's own worktree" "$ui_brief" "from YOUR worktree"
has "a config-ui worker's brief tells the worker to ask for the URL and never start the UI itself" "$ui_brief" "ask for it, never start it yourself"
lacks "a config-ui worker's brief hands out no standing agent-session bypass" "$ui_brief" "allow-agent-session"
has "a config-ui worker's brief says to open the URL with the browser MCP headless" "$ui_brief" "browser MCP headless"
lacks "a config-ui worker's brief never sends a browser screenshot to the scratch dir (outside the server's output root)" "$ui_brief" "save screenshots to your scratch dir"
has "a config-ui worker's brief names a relative browser output filename" "$ui_brief" "a relative filename"
has "a config-ui worker's brief names the .playwright-mcp output root" "$ui_brief" ".playwright-mcp"
has "a config-ui worker's brief cites the server-returned artifact path" "$ui_brief" "the path the server returns"
has "a config-ui worker's brief navigates over HTTP, never file://" "$ui_brief" "never a file:// URL"
ui_launch_profile="$(printf '%s' "$ui_launch" | grep -o -e '--profile [a-z0-9-]*')"
has "the dry-run launch of a config-ui worker lists playwright among its MCP servers" "$(ui_mcp "${ui_launch_profile#--profile }")" "playwright"
ui_gen "Writes scripts/config-ui/page.ts." worker-bus
has "an explicit worker profile key wins over the config-ui choice" "$ui_launch" "--profile worker-bus --chief BZ"
has "the explicit-profile worker's brief was written" "$ui_brief" "> **Writes:**"
lacks "and a worker off the browser profile gets no browser line" "$ui_brief" "UI work:"
ui_gen - -
[ "$ui_rc" = 0 ] && pass "a non-UI worker generates (rc 0)" || fail "non-UI worker rc=$ui_rc: $(cat "$WORK/ui.err")"
has "a non-UI worker's launcher stays on worker-impl" "$ui_launch" "--profile worker-impl --chief BZ"
has "the non-UI worker's brief was written" "$ui_brief" "> **Writes:**"
lacks "a non-UI worker's brief has no browser line" "$ui_brief" "UI work:"

# A worker whose Writes are all under docs/ or are *.md defaults to worker-docs; one code path,
# a missing Writes line, or a config-ui path keeps its profile; worker-eval is only an explicit key.
ui_gen "Writes docs/internals/a.md and README.md." -
has "a docs-only worker's launcher arms worker-docs" "$ui_launch" "--profile worker-docs --chief BZ"
ui_gen "Writes docs/internals/ (a.md)." -
has "a docs/ dir worker arms worker-docs" "$ui_launch" "--profile worker-docs --chief BZ"
ui_gen "Writes docs/internals/a.md and scripts/lib/x.sh." -
has "a worker writing docs and one script stays on worker-impl" "$ui_launch" "--profile worker-impl --chief BZ"
for unk in "src/main.py" "Makefile" "LICENSE"; do
  ui_gen "Writes docs/internals/a.md and $unk." -
  has "a docs path plus an unrecognised path ($unk) stays on worker-impl" "$ui_launch" "--profile worker-impl --chief BZ"
done
ui_gen "Writes docs/internals/a.md and scripts/config-ui/page.ts." -
has "a docs plus config-ui worker keeps worker-e2e" "$ui_launch" "--profile worker-e2e --chief BZ"
ui_gen "Writes docs/internals/a.md." worker-eval
has "an explicit worker-eval key wins over the docs default" "$ui_launch" "--profile worker-eval --chief BZ"
ui_gen "Writes docs/internals/a.md." worker-impl
has "an explicit worker-impl key wins over the docs default" "$ui_launch" "--profile worker-impl --chief BZ"
ui_launch_profile="$(printf '%s' "$ui_launch" | grep -o -e '--profile [a-z0-9-]*')"
ui_mcp_impl="$(ui_mcp "${ui_launch_profile#--profile }")"
has "the dry-run launch of a non-UI worker reports its MCP servers" "$ui_mcp_impl" 'mcp=["qmd","himmel-bus"]'
lacks "the dry-run launch of a non-UI worker lists no playwright" "$ui_mcp_impl" "playwright"
ui_gen - 'Bad;x'
[ "$ui_rc" = 1 ] && grep -q 'profile' "$WORK/ui.err" && [ ! -e "$WORK/ui/launch-N901.sh" ] && pass "an invalid worker profile is refused before anything is written" || fail "bad profile rc=$ui_rc"

# The brief names every merged contract=no PR of its ticket and the PR body's Remaining: text, so merged work is never redone.
mkdir -p "$WORK/pm-state"
cat > "$WORK/pm-state/status-events.jsonl" <<'EOF'
{"ts":"t","event":"merge","key":"HIMMEL-9101","pr":"4313","head":"aaa","contract":"no","result":"noop"}
{"ts":"t","event":"derive","key":"HIMMEL-9101","pr":"4313","result":"moved","rule":"D3"}
{"ts":"t","event":"merge","key":"HIMMEL-9101","pr":"4313","result":"moved","rule":"D3"}
{"ts":"t","event":"merge","key":"HIMMEL-9101","pr":"4320","head":"bbb","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-9101","pr":"4340","head":"eee","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-9101","pr":"4350","head":"fff","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-9101","pr":"4375","head":"h75","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-9101","pr":"4376","head":"h76","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-9101","pr":"4330","head":"ccc","contract":"yes","result":"moved"}
{"ts":"t","event":"merge","key":"HIMMEL-9102","pr":"4399","head":"ddd","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-9101","pr":"4360","head":"g60","contract":"no","result":"pending","stage":"pre-merge"}
{"ts":"t","event":"merge","key":"HIMMEL-9101","pr":"4370","head":"g70","contract":"no","result":"pending","stage":"pre-merge"}
{"ts":"t","event":"merge","key":"HIMMEL-9101","pr":"4380","head":"g80","contract":"no","result":"pending","stage":"pre-merge"}
{"ts":"t","event":"merge","key":"HIMMEL-9101","pr":"4380","head":"g80","result":"not-merged","stage":"policy-refused"}
EOF
cat > "$WORK/mrgh-stub.sh" <<'EOF'
#!/usr/bin/env bash
# the merge-rows filter's gh seam: `pr view <n> --json state,headRefOid --jq ...`; PR 4380 answers MERGED, so only its not-merged row keeps it out
case "$3" in
    4360) echo "OPEN g60" ;;
    4370) echo "MERGED g70" ;;
    4380) echo "MERGED g80" ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$WORK/mrgh-stub.sh"
cat > "$WORK/gh-stub.sh" <<'EOF'
#!/usr/bin/env bash
case "$3" in
    4370) printf 'Remaining: the kill-after-merge slice\n' ;;
    4313) printf 'Slice C1a of the thing.\n\nRemaining: slices C1b and C4 (the {brace} readers)\n' ;;
    4320) printf 'No remaining line here.\n' ;;
    4340) printf 'Remaining:\n\nAn unrelated section follows.\n' ;;
    4375) printf '## Summary\nslice one\n\n## Ticket coverage\n- slice one: done\n- rest: deferred \xe2\x86\x92 HIMMEL-9\n' ;;
    4376) printf '## Ticket coverage\n- slice one: done\n' ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$WORK/gh-stub.sh"
cat > "$WORK/pm.json" <<'EOF'
[{"label":"N911","completes":"yes","keys":["HIMMEL-9101"],"slug":"pm-fix","branch":"fix/himmel-9101-pm-fix","title":"a partial ticket","desc":"d","why":"w","prior":"HIMMEL-9000 (the earlier fix). Source: `git log -3 -- scripts/x`.","writes":"scripts/x/","scope":"`scripts/x/`","scope_short":"scripts/x","commit":"fix(x): [HIMMEL-9101] f"},
 {"label":"N912","completes":"yes","keys":["HIMMEL-9103"],"slug":"pm-none","branch":"fix/himmel-9103-pm-none","title":"a clean ticket","desc":"d","why":"w","prior":"HIMMEL-9000 (the earlier fix). Source: `git log -3 -- scripts/x`.","writes":"scripts/x/","scope":"`scripts/x/`","scope_short":"scripts/x","commit":"fix(x): [HIMMEL-9103] f"}]
EOF
pm_out="$(MERGE_ROWS_GH="$WORK/mrgh-stub.sh" TICKET_STATUS_STATE_DIR="$WORK/pm-state" GEN_BRIEFS_GH_CMD="$WORK/gh-stub.sh" python3 "$SUT" "$WORK/pm.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/pm-bucket" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/pmw" --deadline 1791475000 2>&1)"; pm_rc=$?
[ "$pm_rc" = 0 ] && pass "a ticket with partial merges generates (rc 0)" || fail "partial-merge gen rc=$pm_rc: $pm_out"
PM1="$(tr '\n' ' ' < "$WORK/pm-bucket/$KP-9101-N911-pm-fix-2026-10-08.md" | tr -s ' ')"
has "the brief names the merged contract=no PR and its Remaining: text" "$PM1" "PR \`#4313\`: Remaining: slices C1b and C4 (the {brace} readers)"
has "a partial PR whose body has no Remaining: line is marked as needing a chief note" "$PM1" "PR \`#4320\`: needs a chief note"
has "an empty Remaining: line does not borrow the text of the next line" "$PM1" "PR \`#4340\`: needs a chief note"
has "a PR whose body gh cannot read says so, not that it has no Remaining: line" "$PM1" "PR \`#4350\`: needs a chief note (its body could not be read)"
has "a coverage-only partial PR carries its deferred line as the remainder" "$PM1" "PR \`#4375\`: Remaining: rest: deferred → HIMMEL-9"
has "a partial PR whose coverage has only done lines is marked as needing a chief note and names the missing line" "$PM1" "PR \`#4376\`: needs a chief note (its body has no \`Remaining:\` line and no \`deferred -> <KEY>\` line under \`## Ticket coverage\`)"
lacks "a contract=yes merge row is not listed as a partial" "$PM1" '#4330'
has "a pre-merge row whose PR GitHub reports MERGED is named (a kill after the merge keeps the record)" "$PM1" "PR \`#4370\`: Remaining: the kill-after-merge slice"
lacks "a pre-merge row whose PR is still open is not named" "$PM1" '#4360'
lacks "a pre-merge row followed by a not-merged row is not named" "$PM1" '#4380'
lacks "another ticket's partial merge is not listed" "$PM1" '#4399'
bash "$HERE/brief-lint.sh" "$WORK/pm-bucket/HIMMEL-9101-N911-pm-fix-2026-10-08.md" 2>"$WORK/lintpm.err"; rc=$?
[ "$rc" = 0 ] && pass "the partial-merge brief passes brief-lint.sh" || fail "partial-merge brief-lint rc=$rc: $(cat "$WORK/lintpm.err")"
lacks "a ticket with no partial merge gets no Already merged block" "$(cat "$WORK/pm-bucket/$KP-9103-N912-pm-none-2026-10-08.md")" "Already merged"
# a status log that exists but cannot be read is reported, not read as "no partial merges"
mkdir -p "$WORK/pm-state-bad/status-events.jsonl"
pm_bad="$(TICKET_STATUS_STATE_DIR="$WORK/pm-state-bad" GEN_BRIEFS_GH_CMD="$WORK/gh-stub.sh" python3 "$SUT" "$WORK/pm.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/pm-bucket2" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/pmw2" --deadline 1791475000 2>&1)"
has "an unreadable status log is warned about, not silently read as empty" "$pm_bad" "status-events.jsonl is unreadable"

# The shared reader itself (scripts/lib/pr_remainder.py): one answer line per body, in ready-check.sh's grammar
# (the key follows the arrow and ends the line; anything else stays remaining work).
RDR="$HERE/../../lib/pr_remainder.py"
T=$'\t'
rdr() { printf '%b' "$2" | python3 -I "$RDR" "$1"; }
same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }
check() { same "$1" "$3" "$2"; }
H=$'## Ticket coverage\n'
same "reader: a body with neither form is none" "$(rdr $KP-1 'just a summary')" "none"
same "reader: a Remaining: line stays remaining" "$(rdr $KP-1 'Remaining: slice 2')" "remaining${T}slice 2"
same "reader: Remaining: is read in any case, indented" "$(rdr $KP-1 '  remaining: slice 2')" "remaining${T}slice 2"
same "reader: an empty Remaining: line records nothing" "$(rdr $KP-1 'Remaining:\n\nnot this')" "none"
same "reader: a deferred arrow line hands off" "$(rdr $KP-1 "$H- rest: deferred → $KP-9")" "handed-off${T}$KP-9${T}rest: deferred → $KP-9"
same "reader: the ascii arrow and a trailing period hand off" "$(rdr $KP-1 "$H- rest: deferred -> $KP-9.")" "handed-off${T}$KP-9${T}rest: deferred -> $KP-9."
same "reader: a deferred line with no key stays remaining" "$(rdr $KP-1 "$H- rest: deferred -> later")" "remaining${T}rest: deferred -> later"
same "reader: a key that is not last stays remaining" "$(rdr $KP-1 "$H- rest: deferred -> after $KP-9 merges, stays here")" "remaining${T}rest: deferred -> after $KP-9 merges, stays here"
same "reader: a key that is not first stays remaining" "$(rdr $KP-1 "$H- rest: deferred -> slice-2 then $KP-9 too")" "remaining${T}rest: deferred -> slice-2 then $KP-9 too"
same "reader: two keys on one line stay remaining" "$(rdr $KP-1 "$H- rest: deferred -> $KP-9, $KP-10")" "remaining${T}rest: deferred -> $KP-9, $KP-10"
same "reader: a deferral to the ticket itself stays remaining" "$(rdr $KP-1 "$H- rest: deferred -> $KP-1")" "remaining${T}rest: deferred -> $KP-1"
same "reader: the own key is compared upper-cased" "$(rdr himmel-1 "$H- rest: deferred -> $KP-1")" "remaining${T}rest: deferred -> $KP-1"
same "reader: a lower-case key in the body is named upper-cased" "$(rdr $KP-1 "$H- rest: deferred -> himmel-9")" "handed-off${T}$KP-9${T}rest: deferred -> himmel-9"
same "reader: two lines naming one ticket name it once" "$(rdr $KP-1 "$H- a: deferred -> $KP-9\n- b: deferred -> $KP-9")" "handed-off${T}$KP-9${T}a: deferred -> $KP-9; b: deferred -> $KP-9"
same "reader: two lines naming two tickets name both in order" "$(rdr $KP-1 "$H- a: deferred -> $KP-9\n- b: deferred -> $KP-10")" "handed-off${T}$KP-9, $KP-10${T}a: deferred -> $KP-9; b: deferred -> $KP-10"
same "reader: one handed-off line and one keyless line stay remaining" "$(rdr $KP-1 "$H- a: deferred -> $KP-9\n- b: deferred -> later")" "remaining${T}a: deferred -> $KP-9; b: deferred -> later"
same "reader: a Remaining: line beside a handed-off line stays remaining" "$(rdr $KP-1 "Remaining: x\n$H- a: deferred -> $KP-9")" "remaining${T}x; a: deferred -> $KP-9"
same "reader: a * bullet is read and its marker dropped" "$(rdr $KP-1 "$H* a: deferred -> $KP-9")" "handed-off${T}$KP-9${T}a: deferred -> $KP-9"
same "reader: a + bullet is read and its marker dropped" "$(rdr $KP-1 "$H+ a: deferred -> $KP-9")" "handed-off${T}$KP-9${T}a: deferred -> $KP-9"
same "reader: the coverage heading and the word deferred match in any case" "$(rdr $KP-1 "## TICKET COVERAGE\n- a: DEFERRED -> $KP-9")" "handed-off${T}$KP-9${T}a: DEFERRED -> $KP-9"
same "reader: a deferred line outside the coverage section is not read" "$(rdr $KP-1 "- a: deferred -> $KP-9")" "none"
same "reader: a level-one heading ends the coverage section" "$(rdr $KP-1 "$H- a: done\n# Other\n- b: deferred -> $KP-9")" "none"
same "reader: a level-two heading ends the coverage section" "$(rdr $KP-1 "$H- a: done\n## Other\n- b: deferred -> $KP-9")" "none"
same "reader: a level-three heading stays inside the coverage section" "$(rdr $KP-1 "$H### Sub\n- b: deferred -> $KP-9")" "handed-off${T}$KP-9${T}b: deferred -> $KP-9"
same "reader: an empty heading ends the coverage section" "$(rdr $KP-1 "$H##\n- b: deferred -> $KP-9")" "none"
same "reader: a #123 reference line is not a heading" "$(rdr $KP-1 "$H#4587 merged\n- b: deferred -> $KP-9")" "handed-off${T}$KP-9${T}b: deferred -> $KP-9"
same "reader: a tab inside the text does not split the answer line" "$(rdr $KP-1 'Remaining: a\tb')" "remaining${T}a b"
if python3 -I "$RDR" >/dev/null 2>&1 </dev/null; then fail "reader: no key argument is a usage error"; else pass "reader: no key argument is a usage error"; fi
if python3 -I "$RDR" HIMMEL-1 extra >/dev/null 2>&1 </dev/null; then fail "reader: a second argument is a usage error"; else pass "reader: a second argument is a usage error"; fi

# ---- the PR size projection (own block) ----
PS="$WORK/ps"; mkdir -p "$PS/scripts/big" "$PS/scripts/mid" "$PS/scripts/few" "$PS/scripts/hooks" "$PS/scripts/forty" "$PS/src"
for n in $(seq 1 41); do echo "$n" > "$PS/scripts/big/f$n.txt"; echo "$n" > "$PS/scripts/hooks/guard-$n.sh"; echo "$n" > "$PS/src/m$n.py"; done
for n in $(seq 1 40); do echo "$n" > "$PS/scripts/forty/f$n.txt"; done
for n in $(seq 1 41); do echo "$n" > "$PS/r$n.rt"; done; echo readme > "$PS/README.md"
# directory, wildcard-segment and nested shapes: files only under a subdirectory, a g-*.sh glob with a g-dir/ look-alike,
# a ** with a zero-directory match, and 41 two-character names for ?
mkdir -p "$PS/scripts/tree/sub" "$PS/scripts/xs/g-dir" "$PS/scripts/dd" "$PS/scripts/hl/a/b" "$PS/scripts/q"
for n in $(seq 1 41); do echo "$n" > "$PS/scripts/tree/sub/f$n.txt"; echo "$n" > "$PS/scripts/xs/g-dir/f$n.sh"; echo "$n" > "$PS/scripts/hl/a/b/f$n.txt"; done
for n in 1 2 3; do echo "$n" > "$PS/scripts/xs/g-$n.sh"; done
echo x > "$PS/scripts/dd/x.sh"; for n in $(seq 1 40); do mkdir -p "$PS/scripts/dd/d$n"; echo x > "$PS/scripts/dd/d$n/x.sh"; done
for n in $(seq 0 40); do echo "$n" > "$(printf '%s/scripts/q/f%02d.txt' "$PS" "$n")"; done
for n in $(seq 1 25); do echo "$n" > "$PS/scripts/mid/f$n.txt"; done
for n in 1 2 3; do echo "$n" > "$PS/scripts/few/f$n.txt"; done
mkdir -p "$PS/scripts/ci"; for n in $(seq 1 25); do echo "$n" > "$PS/scripts/ci/t$n.sh"; done  # 25 files under a ci-trust-paths.txt pattern
if git init -q "$PS" && git -C "$PS" add -A && git -C "$PS" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m base && PSBASE="$(git -C "$PS" rev-parse HEAD)"; then
    pass "the size-projection fixture repo holds a base commit"
else
    fail "the size-projection fixture repo could not be committed; the rows below cannot be trusted"
    PSBASE=0000000000000000000000000000000000000000
fi
export HIMMEL_CONFIG_DIR="$WORK/no-conf"
ps_workers() { # <name> <dir/> [extra json members]
    cat > "$WORK/ps-$1.json" <<PSEOF
[{"label":"N921","completes":"yes","keys":["HIMMEL-9201"],"slug":"size","branch":"fix/himmel-9201-size","title":"a sized fix","desc":"d","why":"w","prior":"HIMMEL-9000 (the earlier fix). Source: \`git log -3 -- scripts/x\`.","writes":"$2","scope":"\`$2\`","scope_short":"${2:-none}","commit":"fix(x): [HIMMEL-9201] f"$3}]
PSEOF
}
psrun() { python3 "$SUT" "$WORK/ps-$1.json" --base "$PSBASE" --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/ps-bucket-$1${2:-}" --date 2026-10-08 --repo "$PS" --handover-root "$WORK/handovers" --work-dir "$WORK/psw-$1${2:-}" --deadline 1791475000 2>&1; }
ps_brief() { ls "$WORK/ps-bucket-$1${2:-}"/HIMMEL-9201-*.md 2>/dev/null; }
ps_workers glob 'scripts/hooks/guard-*.sh' ''; ps_workers mixed 'scripts/few/ src/' ''; ps_workers forty scripts/forty/ ''
ps_workers rootglob '*.rt' ''; ps_workers rootfile 'README.md' ''
ps_workers treeglob 'scripts/tree/*' ''; ps_workers segglob 'scripts/xs/g-*.sh' ''; ps_workers ddglob 'scripts/dd/**/x.sh' ''
ps_workers hlglob 'scripts/hl/**' ''; ps_workers qglob 'scripts/q/f??.txt' ''; ps_workers prose 'scripts/forty/ and/or' ''
ps_workers dotslash './scripts/big/*' ''; ps_workers slashglob 'scripts/tree/*/' ''; ps_workers paren 'scripts/few/ README.md (src/ and more)' ''
ps_workers abspath 'scripts/forty/ /abs/path/note.md' ''
ps_workers new41 "$(for n in $(seq 1 41); do printf 'scripts/newd/n%s.txt ' "$n"; done)" ''
ps_workers absent 'scripts/new/a.sh scripts/new/b.sh' '';ps_workers nonamed 'none named' ''; ps_workers emptyw '' ''
ps_workers big scripts/big/ ''; ps_workers bulk scripts/big/ ',"bulk":"mechanical"'; ps_workers mid scripts/mid/ ''; ps_workers few scripts/few/ ''; ps_workers badbulk scripts/few/ ',"bulk":"yes"'

OV="$HERE/size-override.sh"; SEL="$WORK/handovers/.locks/size-escalate.tsv"
PSHOME="$WORK/ps-home"; mkdir -p "$PSHOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$PSHOME/.config/himmel/go-hmac.key"
sel_count() { grep -c "^SIZE-ESCALATE" "$SEL" 2>/dev/null || true; }
sel_last() { tail -n 1 "$SEL" 2>/dev/null; }  # read-sink-ok: the test's own mktemp ledger
ps_workers trustsoft scripts/ci/ ''
ps_workers huge "$(for n in $(seq 1 301); do printf 'scripts/newd/n%s.txt ' "$n"; done)" ''
ps_workers bulkhuge "$(for n in $(seq 1 301); do printf 'scripts/newd/n%s.txt ' "$n"; done)" ',"bulk":"mechanical"'
SZK=$(printf 'HIMMEL-%s' 9201)
TAB=$(printf '\t')
rm -f "$SEL"

pso="$(psrun big)"; rc=$?
[ "$rc" = 0 ] && pass "size estimate: a Writes dir of 41 tracked files writes the brief (rc 0)" || fail "41 files: rc=$rc: $pso"
[ -n "$(ps_brief big)" ] && pass "size estimate: the 41-file brief is written" || fail "41-file brief missing"
has "size estimate: the warning names the 40-file hard max" "$pso" "over the 40-file hard max"
has "size estimate: the warning names the pr-size-bands.tsv hard row" "$pso" "pr-size-bands.tsv row hard"
has "size estimate: the warning says how many files the Writes expand to" "$pso" "41 files"
has "size estimate: the warning calls the count an estimate" "$pso" "an estimate"
check "size estimate: the 41-file brief writes one SIZE-ESCALATE row" 1 "$(sel_count)"
has "size estimate: the row is an estimate for the key, the worker and 41 files, band hard" "$(sel_last)" "estimate${TAB}HIMMEL-9201${TAB}N921${TAB}41${TAB}no${TAB}band=hard ref= "
pso="$(psrun big again)"; rc=$?
[ "$rc" = 0 ] && check "size estimate: a second run of the 41-file worker adds no row" 1 "$(sel_count)" || fail "41 files again: rc=$rc: $pso"
pso="$(psrun mid)"; rc=$?
[ "$rc" = 0 ] && pass "size estimate: 25 files (soft max only) write the brief (rc 0)" || fail "25 files: rc=$rc: $pso"
has "size estimate: 25 files: a warning names the 20-file soft max" "$pso" "over the 20-file soft max"
check "size estimate: 25 files off a trust path write no row" 1 "$(sel_count)"
pso="$(psrun few)"; rc=$?
[ "$rc" = 0 ] && pass "size estimate: 3 files write the brief (rc 0)" || fail "3 files: rc=$rc: $pso"
lacks "size estimate: 3 files: no size warning" "$pso" "warning:"
check "size estimate: 3 files write no row" 1 "$(sel_count)"
pso="$(psrun forty)"; rc=$?
[ "$rc" = 0 ] && pass "size estimate: a Writes dir of exactly 40 files writes the brief (rc 0)" || fail "exactly 40 files: rc=$rc: $pso"
lacks "size estimate: exactly 40 files: no hard-max message" "$pso" "hard max"
check "size estimate: exactly 40 files write no row" 1 "$(sel_count)"

pso="$(psrun trustsoft)"; rc=$?
[ "$rc" = 0 ] && pass "size estimate: a trust-path brief of 25 files writes the brief (rc 0)" || fail "trust-path 25 files: rc=$rc: $pso"
[ -n "$(ps_brief trustsoft)" ] && pass "size estimate: the trust-path brief is written" || fail "trust-path brief missing"
has "size estimate: the trust-path warning names the 20-file soft max" "$pso" "touch a trust path (ci-trust-paths.txt), over the 20-file soft max"
check "size estimate: the trust-path brief writes one more row" 2 "$(sel_count)"
has "size estimate: the trust-path row is an estimate at band soft with trust yes" "$(sel_last)" "estimate${TAB}HIMMEL-9201${TAB}N921${TAB}25${TAB}yes${TAB}band=soft ref= "

PSBASE_GOOD="$PSBASE"; PSBASE="4ccb59dd6de2eba962c75f136096cd7b721ae312"  # a sha this fixture repo does not hold
pso="$(psrun few nobase)"; rc=$?
[ "$rc" = 0 ] && pass "size estimate: a base git cannot read writes the brief (rc 0)" || fail "unreadable base: rc=$rc: $pso"
has "size estimate: the unreadable-base warning says the Writes cannot be projected" "$pso" "warning: worker N921 Writes cannot be projected"
check "size estimate: the unreadable base writes one more row" 3 "$(sel_count)"
has "size estimate: the unreadable-base row is an estimate with trust unknown" "$(sel_last)" "estimate${TAB}HIMMEL-9201${TAB}N921${TAB}0${TAB}unknown"
pso="$(psrun glob nobase-glob)"; rc=$?
[ "$rc" = 0 ] && pass "size estimate: a glob over a base git cannot read writes the brief (rc 0)" || fail "unreadable base, glob worker: rc=$rc: $pso"
has "size estimate: the glob unreadable-base warning says the Writes cannot be projected" "$pso" "cannot be projected"
PSBASE="$PSBASE_GOOD"

pso="$(psrun bulk)"; rc=$?
[ "$rc" = 0 ] && pass "size estimate: bulk: mechanical, 41 files write the brief (rc 0)" || fail "bulk 41: rc=$rc: $pso"
has "size estimate: the bulk row says bulk, band hard" "$(sel_last)" "bulk${TAB}HIMMEL-9201${TAB}N921${TAB}41${TAB}no${TAB}band=hard ref= "
n_before="$(sel_count)"
pso="$(psrun bulkhuge)"; rc=$?
[ "$rc" = 0 ] && pass "size estimate: bulk: mechanical, 301 files write the brief (rc 0)" || fail "bulk 301: rc=$rc: $pso"
[ -n "$(ps_brief bulkhuge)" ] && pass "size estimate: the bulk 301-file brief is written" || fail "bulk 301-file brief missing"
check "size estimate: the bulk 301-file brief writes one row" $((n_before + 1)) "$(sel_count)"
has "size estimate: the bulk 301-file row says band coderabbit" "$(sel_last)" "bulk${TAB}HIMMEL-9201${TAB}N921${TAB}301${TAB}no${TAB}band=coderabbit ref= "

pso="$(psrun huge)"; rc=$?
[ "$rc" = 0 ] && pass "size estimate: 301 files write the brief (rc 0)" || fail "301 files: rc=$rc: $pso"
[ -n "$(ps_brief huge)" ] && pass "size estimate: the 301-file brief is written" || fail "301-file brief missing"
has "size estimate: the 301-file row says band coderabbit" "$(sel_last)" "estimate${TAB}HIMMEL-9201${TAB}N921${TAB}301${TAB}no${TAB}band=coderabbit ref= "
lacks "size estimate: the 301-file warning names no operator route" "$pso" "/op size-approval"
lacks "size estimate: the 301-file warning names no operator verb" "$pso" "size-override.sh operator"
lacks "size estimate: the 301-file warning does not say split the ticket" "$pso" "split the ticket"

pso="$(psrun badbulk)"; rc=$?
[ "$rc" = 1 ] && pass "bulk other than mechanical is refused (rc 1)" || fail "bulk yes: rc=$rc: $pso"
[ "$rc" != 1 ] || has "the bulk refusal names the bulk key" "$pso" "bulk"

printf 'SIZE-OVERRIDE\t1\tHIMMEL-9201\tN921\t41\t0\tno\tconsole:chief-x\tkeep whole\t\n' >> "$SEL"
n_before="$(sel_count)"
pso="$(HOME="$PSHOME" psrun big unsigned)"; rc=$?
[ "$rc" = 0 ] && pass "size estimate: an unsigned override row is no cover, the brief is still written (rc 0)" || fail "unsigned override: rc=$rc: $pso"
lacks "size estimate: an unsigned override row covers nothing (the warning names no override)" "$pso" "kept whole by"
check "size estimate: an unsigned override row leaves the rows as they were (band already shown)" "$n_before" "$(sel_count)"
pso="$(HOME="$WORK/no-key-home" psrun big nokey)"; rc=$?
[ "$rc" = 0 ] && has "size estimate: a check that cannot read the GO key warns and the brief is still written" "$pso" "size-override.sh check could not run" || fail "no GO key: rc=$rc: $pso"
pso="$(HOME="$PSHOME" HIMMEL_CONSOLE_LEG=1 bash "$OV" record "$SZK" N921 --files 41 --reason "worker says so" --root "$WORK/handovers" 2>&1)"; rc=$?
[ "$rc" = 3 ] && pass "size estimate: a worker cannot sign an override (rc 3)" || fail "worker record: rc=$rc: $pso"
pso="$(HOME="$PSHOME" env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CHIEF_SESSION_NAME=chief-t bash "$OV" record "$SZK" N921 --files 41 --reason "one scripted rename, split would break it" --root "$WORK/handovers" 2>&1)"; rc=$?
[ "$rc" = 0 ] && pass "size estimate: the chief signs an override" || fail "chief record: rc=$rc: $pso"
rm -f "$SEL.keep"; grep -v "^SIZE-ESCALATE" "$SEL" > "$SEL.keep"; cp "$SEL.keep" "$SEL"
pso="$(HOME="$PSHOME" psrun big covered)"; rc=$?
[ "$rc" = 0 ] && pass "size estimate: a chief-signed override for the 41-file count writes the brief (rc 0)" || fail "signed override: rc=$rc: $pso"
has "size estimate: the warning names the override" "$pso" "one scripted rename"
check "size estimate: a count a chief record covers writes no row" 0 "$(sel_count)"

for sh in "glob:41 files" "mixed:44 files" "rootglob:41 files" "treeglob:41 files" "ddglob:41 files" "hlglob:41 files" "qglob:41 files" "dotslash:41 files" "slashglob:41 files" "new41:41 files"; do
    pw="${sh%%:*}"; pc="${sh#*:}"
    pso="$(psrun "$pw")"; rc=$?
    case "$pw" in
        rootglob|dotslash)
            [ "$rc" = 1 ] && has "size estimate: the $pw brief is refused by brief-lint, not by the size check" "$pso" "brief-lint refuses the brief" || fail "$pw: rc=$rc: $pso" ;;
        *) [ "$rc" = 0 ] && pass "size estimate: the $pw Writes list is estimated, not refused (rc 0)" || fail "$pw: rc=$rc: $pso" ;;
    esac
    has "size estimate: the $pw warning counts $pc" "$pso" "$pc"
    has "size estimate: the $pw warning names the hard max" "$pso" "hard max"
done
for pw in rootfile segglob prose paren abspath; do
    pso="$(psrun "$pw")"; rc=$?
    [ "$rc" = 0 ] && pass "size estimate: the $pw Writes list is under the bands (rc 0)" || fail "$pw: rc=$rc: $pso"
    lacks "size estimate: the $pw list names no hard max" "$pso" "hard max"
done
lacks "a tracked repository-root file counts as tracked (no unverified report)" "$(psrun rootfile rootfile2)" "name no file tracked at base"
for pw in absent nonamed; do
    pso="$(psrun "$pw")"; rc=$?
    [ "$rc" = 0 ] && pass "size estimate: $pw Writes list is reported, not refused (rc 0)" || fail "$pw: rc=$rc: $pso"
    has "$pw: the report names the rule" "$pso" "warning: worker N921 Writes name no file tracked at base"
done
pso="$(psrun emptyw)"; rc=$?
[ "$rc" = 1 ] && has "size estimate: an empty Writes list is refused by brief-lint, not the size check" "$pso" "brief-lint refuses the brief" || fail "emptyw: rc=$rc: $pso"
lacks "emptyw: the size check does not refuse it" "$pso" "hard max"
has "emptyw: the report names the rule" "$pso" "warning: worker N921 Writes name no file tracked at base"

check "no pr_size_gate in gen-briefs.py" 0 "$(grep -c pr_size_gate "$SUT")"
pso="$(HIMMEL_FLAG_PR_SIZE_GATE=maybe psrun big gv)"; rc=$?
[ "$rc" = 0 ] && pass "a stale pr_size_gate value changes nothing (rc 0)" || fail "stale flag value: rc=$rc: $pso"

pso="$(python3 "$KIT/scripts/handover/chief-kit/gen-briefs.py" "$WORK/ps-big.json" --base "$PSBASE" --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/ps-bucket-kit" --date 2026-10-08 --repo "$PS" --handover-root "$WORK/handovers-kit" --work-dir "$WORK/psw-kit" --deadline 1791475000 2>&1)"; rc=$?
[ "$rc" = 0 ] && has "an adopted kit writes the brief and warns of the estimate" "$pso" "over the 40-file hard max" || fail "adopted kit: rc=$rc: $pso"
unset HIMMEL_CONFIG_DIR

# --- S2a: with stacked_series on, a writer's `series: [<label>, ...]` writes ONE brief (Series line, grant line, the union of
# the items' Writes) and creates the ledger through series-ledger.py; the named workers get no brief or launcher. Flag off: the key is ignored. ---
export HIMMEL_CONFIG_DIR="$WORK/no-conf"; unset HIMMEL_FLAG_STACKED_SERIES
SRP="HIMMEL-9000 (the earlier fix). Source: \`git log -3 -- scripts/sa\`."
cat > "$WORK/sr-base.json" <<SREOF
[
 {"label":"N931","keys":["HIMMEL-9301"],"slug":"sr-a","branch":"feat/himmel-9301-sr-a","title":"series writer","desc":"d","why":"w","prior":"$SRP","writes":"scripts/sa/a.sh","scope":"\`scripts/sa/a.sh\` completes-ticket: no","scope_short":"a.sh","commit":"feat(sa): [HIMMEL-9301] a","series":["N932","N933"],"series_grant":{"family":"scripts/sa/","decision":388}},
 {"label":"N932","keys":["HIMMEL-9302"],"slug":"sr-b","branch":"feat/himmel-9302-sr-b","title":"series item b","desc":"d","why":"w","prior":"$SRP","writes":"scripts/sa/b.sh","scope":"\`scripts/sa/b.sh\` completes-ticket: no","scope_short":"b.sh","commit":"feat(sa): [HIMMEL-9302] b"},
 {"label":"N933","keys":["HIMMEL-9303"],"slug":"sr-c","branch":"feat/himmel-9303-sr-c","title":"series item c","desc":"d","why":"w","prior":"$SRP","writes":"scripts/sa/c.sh","scope":"\`scripts/sa/c.sh\` completes-ticket: no","scope_short":"c.sh","commit":"feat(sa): [HIMMEL-9303] c"}
]
SREOF
srmut() { # <name> <python statements editing the worker list w>: sr-<name>.json from the base
    python3 -I -c 'import json, sys; w = json.load(open(sys.argv[1])); exec(sys.argv[3]); json.dump(w, open(sys.argv[2], "w"))' "$WORK/sr-base.json" "$WORK/sr-$1.json" "$2"
}
srrun() { # <name> [flag value, default 1]
    HIMMEL_FLAG_STACKED_SERIES="${2:-1}" python3 "$SUT" "$WORK/sr-$1.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/sr-b-$1" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/srw-$1" --deadline 1791475000 2>&1
}
srledger() { python3 -I "$HERE/series-ledger.py" read --ledger "$1" 2>&1; }
srsummary() { printf '%s' "$1" | python3 -I -c 'import json, sys; d = json.load(sys.stdin); print(",".join(i["key"] for i in d["items"]), ",".join(i["state"] for i in d["items"]), ",".join(",".join(i["writes"]) for i in d["items"]), d["writer"], d["completes_ticket"], d["grant"], sep="|")'; }
srbad() { # <name> <python edit> <stderr fragment>: refused, rc 1, no brief, no launcher, no ledger
    srmut "$1" "$2"
    local o rc=0; o="$(srrun "$1")" || rc=$?
    [ "$rc" = 1 ] && has "S2a: $1 refusal names its cause" "$o" "$3" || fail "S2a: $1 rc=$rc: $o"
    lacks "S2a: $1 refusal is no traceback" "$o" "Traceback"
    [ -z "$(find "$WORK/sr-b-$1" -type f -print -quit 2>/dev/null)" ] && pass "S2a: $1 refusal writes no brief, launcher or ledger" || fail "S2a: $1 wrote $(find "$WORK/sr-b-$1" -type f)"
}

srmut ok 'pass'
sro="$(srrun ok)"; rc=$?
[ "$rc" = 0 ] && pass "S2a: a series writer with stacked_series on generates (rc 0)" || fail "S2a ok rc=$rc: $sro"
SRB="$WORK/sr-b-ok"; SRD="$SRB/HIMMEL-9301-N931-sr-a-2026-10-08.md"; SRL="$SRB/series/HIMMEL-9301-N931.json"
[ -f "$SRD" ] && pass "S2a: the writer's brief is written" || fail "S2a: no brief $SRD"
[ ! -e "$SRB/launch-N932.sh" ] && [ ! -e "$SRB/launch-N933.sh" ] && [ -z "$(find "$SRB" -name "$KP-9302-*" -o -name "$KP-9303-*")" ] && pass "S2a: the named workers get no brief and no launcher" || fail "S2a: a named worker got a file: $(ls "$SRB")"
[ -f "$SRB/launch-N931.sh" ] && pass "S2a: the writer gets its launcher" || fail "S2a: no writer launcher"
srbrief="$(cat "$SRD" 2>/dev/null)"  # read-sink-ok: SRD is a fixture path under this test's own mktemp dir
has "S2a: the Series line carries the sid, the ledger path and the series.md path" "$srbrief" "> **Series:** HIMMEL-9301-N931 $SRL — read docs/handover/worker-sections/series.md"
has "S2a: the grant line names the family and the operator decision" "$srbrief" "> **Series grant:** scripts/sa/ (operator decision 388)"
has "S2a: the Writes line is the union of the items' Writes" "$srbrief" "> **Writes:** scripts/sa/a.sh scripts/sa/b.sh scripts/sa/c.sh"
has "S2a: the ledger holds the three items planned, their writes, the brief doc as writer, one completes value and the grant" "$(srsummary "$(srledger "$SRL")")" "HIMMEL-9301,HIMMEL-9302,HIMMEL-9303|planned,planned,planned|scripts/sa/a.sh,scripts/sa/b.sh,scripts/sa/c.sh|$SRD|no|scripts/sa/ (operator decision 388)"
bash "$HERE/brief-lint.sh" "$SRD" 2>"$WORK/srlint.err"; rc=$?
[ "$rc" = 0 ] && pass "S2a: the series brief passes brief-lint.sh" || fail "S2a: series brief brief-lint rc=$rc: $(cat "$WORK/srlint.err")"
lacks "S2a: the .out file lists no named worker" "$(cat "$WORK/sr-ok.json.out" 2>/dev/null)" "\"label\": \"N932\""

# the brief gen-briefs wrote is read by the real next-dispatchable.sh: the Series line parses and the series worker holds the files
mkdir -p "$WORK/sr-nd/HIMMEL"
printf 'v1.0.1\tfalse\t\n' > "$WORK/sr-nd/HIMMEL.versions.tsv"
printf -- '---\nkey: "HIMMEL-9390"\ntype: "Task"\nstatus: "To Do"\nstatusCategory: "x"\npriority: "High"\nlabels: []\nfixVersions: ["v1.0.1"]\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# HIMMEL-9390: wants a series file\n\n## Description\n\nEdit scripts/sa/a.sh please.\n\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n' > "$WORK/sr-nd/HIMMEL/HIMMEL-9390.md"
printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/sr-gh"; chmod +x "$WORK/sr-gh"
printf '{"schema":1,"legs":[{"doc":"%s","label":"N931"}]}\n' "$SRD" > "$SRB/fleet.json"
srnd="$(HIMMEL_FLAG_STACKED_SERIES=1 NEXT_DISPATCH_JIRA_CLI="$GEN_BRIEFS_JIRA_CLI" NEXT_DISPATCH_MIRROR="$WORK/sr-nd/HIMMEL" NEXT_DISPATCH_GH_CMD="$WORK/sr-gh" bash "$HERE/next-dispatchable.sh" --workers-from "$SRB/fleet.json" --no-classify --why 2>"$WORK/srnd.err")"; rc=$?
[ "$rc" = 0 ] && pass "S2a: next-dispatchable exits 0 on the written series (rc 0)" || fail "S2a: next-dispatchable rc=$rc: $srnd"
has "S2a: next-dispatchable lists the series writer as the holder a colliding candidate stacks on" "$srnd" "STACKABLE HIMMEL-9390 $SRD"
lacks "S2a: next-dispatchable reports no unreadable ledger or doc for the written series" "$(cat "$WORK/srnd.err")" "unreadable"

# Each follow-on worker's own scope, "Do not" lines and commit text reach its ledger item (series-next.sh start prints
# them from there); the writer's item and a follow-on with no "Do not" line record no do_not key
srmut itemscope 'w[1]["scope"] = "scripts/sa/b.sh Do not touch scripts/x. Never edit scripts/y. completes-ticket: no"'
sro="$(srrun itemscope)"; rc=$?
[ "$rc" = 0 ] && pass "8583: a follow-on worker whose scope carries Do-not lines generates (rc 0)" || fail "8583: itemscope rc=$rc: $sro"
SRIL="$(ls "$WORK"/sr-b-itemscope/series/*.json)"
srit() { srledger "$SRIL" | python3 -I -c 'import json, sys; d = json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }
check_eq() { [ "$2" = "$3" ] && pass "$1" || fail "$1: [$2] != [$3]"; }
check_eq "8583: follow-on B's ledger item records its do-not lines, one entry each" "$(srit 'd["items"][1].get("do_not")')" "['Do not touch scripts/x.', 'Never edit scripts/y.']"
check_eq "8583: follow-on B's ledger item records its scope without the do-not lines" "$(srit 'd["items"][1].get("scope")')" 'scripts/sa/b.sh completes-ticket: no'
check_eq "8583: follow-on B's ledger item records its commit text" "$(srit 'd["items"][1].get("commit_text")')" "feat(sa): [HIMMEL-9302] b"
check_eq "8583: follow-on C with no Do-not line records scope and commit text and no do_not key" "$(srit '(d["items"][2].get("scope"), d["items"][2].get("commit_text"), "do_not" in d["items"][2])')" "('\`scripts/sa/c.sh\` completes-ticket: no', 'feat(sa): [HIMMEL-9303] c', False)"
check_eq "8583: the writer's own item records none of the three (its brief carries them)" "$(srit '[k for k in ("scope", "do_not", "commit_text") if k in d["items"][0]]')" "[]"
check_eq "8583: the Writes of the items are unchanged by the scope text" "$(srsummary "$(srledger "$SRIL")" | cut -d'|' -f3)" "scripts/sa/a.sh,scripts/sa/b.sh,scripts/sa/c.sh"

srbad mixed 'w[2]["scope"] ="scripts/sa/c.sh completes-ticket: yes"' "completes-ticket"
srbad nogrant 'w[0]["series_grant"] = {"family": "scripts/sa/"}' "decision"
srbad nograntkey 'del w[0]["series_grant"]' "decision"
srbad compact 'w[0]["context_guard"] = "compact"' "compact mode"
srbad fifth 'w += [dict(w[2], label="N93%d" % i, keys=["HIMMEL-930%d" % i], slug="sr-x%d" % i, branch="feat/himmel-930%d-sr-x%d" % (i, i)) for i in (4, 5)]; w[0]["series"] = ["N932", "N933", "N934", "N935"]' "at most 4"
srbad unknown 'w[0]["series"] = ["N932", "N999"]' "N999"
srbad nocompl 'w[2]["scope"]="scripts/sa/c.sh"' "worker N933 ($KP-9303): no completes-ticket answer"
[ ! -e "$WORK/sr-nocompl.json.out" ] && pass "S2a: nocompl refusal writes no workers .out" || fail "S2a: nocompl wrote sr-nocompl.json.out"
srbad proofmember 'w[2]["kind"] = "proof"; w[2]["staged"] = True' "series names 'N933'"
srbad dupkey 'w[2]["keys"] = ["HIMMEL-9302"]' "more than once"

# a manifest outside the bucket would hide the ledger from next-dispatchable.sh, which reads series/ beside the manifest
srmut mfout 'pass'
mfo="$(HIMMEL_FLAG_STACKED_SERIES=1 python3 "$SUT" "$WORK/sr-mfout.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/sr-b-mfout" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/srw-mfout" --deadline 1791475000 --manifest "$WORK/elsewhere.fleet.json" 2>&1)"; rc=$?
[ "$rc" = 1 ] && has "S2a: a manifest outside the bucket is refused" "$mfo" "not in the bucket" || fail "S2a: manifest outside the bucket rc=$rc: $mfo"
has "G5: the series refusal keeps the series reason" "$mfo" "series ledgers"
[ -z "$(find "$WORK/sr-b-mfout" -type f -print -quit 2>/dev/null)" ] && pass "S2a: the manifest refusal writes no brief, launcher or ledger" || fail "S2a: the manifest refusal wrote $(find "$WORK/sr-b-mfout" -type f)"
srmut mfin 'pass'
mfi="$(HIMMEL_FLAG_STACKED_SERIES=1 python3 "$SUT" "$WORK/sr-mfin.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/sr-b-mfin" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/srw-mfin" --deadline 1791475000 --manifest "$WORK/sr-b-mfin/x.fleet.json" 2>&1)"; rc=$?
[ "$rc" = 0 ] && [ -f "$WORK/sr-b-mfin/series/HIMMEL-9301-N931.json" ] && pass "S2a: a manifest in the bucket writes the ledger beside it (rc 0)" || fail "S2a: manifest in the bucket rc=$rc: $mfi"

# a ledger that already exists is exit 4 from the verb: a refusal, not a traceback, and no brief
srmut exists 'pass'
mkdir -p "$WORK/sr-b-exists/series"
python3 -I "$HERE/series-ledger.py" create --ledger "$WORK/sr-b-exists/series/HIMMEL-9301-N931.json" --sid HIMMEL-9301-N931 --completes-ticket no --writer /elsewhere.md
o="$(srrun exists)"; rc=$?
[ "$rc" = 1 ] && has "S2a: an existing ledger is a refusal that names it" "$o" "already exists" || fail "S2a: existing ledger rc=$rc: $o"
lacks "S2a: an existing ledger is no traceback" "$o" "Traceback"
[ -z "$(find "$WORK/sr-b-exists" -name '*.md' -print -quit)" ] && pass "S2a: an existing ledger leaves no brief" || fail "S2a: a brief was written beside an existing ledger"

# flag off: the series keys are ignored: one brief per worker, no ledger, and the writer's brief is the one a workers file without the keys gets
srmut off 'pass'
sroff="$(srrun off 0)"; rc=$?
[ "$rc" = 0 ] && pass "S2a: stacked_series off generates (rc 0)" || fail "S2a off rc=$rc: $sroff"
[ -f "$WORK/sr-b-off/HIMMEL-9302-N932-sr-b-2026-10-08.md" ] && [ ! -e "$WORK/sr-b-off/series" ] && pass "S2a: flag off writes a brief per worker and no ledger" || fail "S2a: flag off wrote: $(find "$WORK/sr-b-off")"
srmut plain 'for x in w: x.pop("series", None); x.pop("series_grant", None)'
srrun plain 0 >/dev/null
norm() { sed -E 's#BZ-N[0-9]+-[0-9a-f]{8}#NONCE#g; s#sr-b-[a-z]+#BUCKET#g' "$1"; }
[ "$(norm "$WORK/sr-b-off/$KP-9301-N931-sr-a-2026-10-08.md")" = "$(norm "$WORK/sr-b-plain/$KP-9301-N931-sr-a-2026-10-08.md")" ] && pass "S2a: flag off, the writer's brief is byte-identical to the one without the series keys (I8)" || fail "S2a: flag off changed the writer's brief"
lacks "S2a: flag off, the brief carries no Series line" "$(cat "$WORK/sr-b-off/$KP-9301-N931-sr-a-2026-10-08.md")" "**Series"
unset HIMMEL_CONFIG_DIR

# ---- the core gate (spec section 3 and 4) ----
# gen-briefs asks the jira CLI (the fixture stand-in above) per key, always (there is no flag): a core build
# leg with no signed minerva spec is refused; a bypass (design leg, Bug, emergency) passes with one core-gate.jsonl row; a mirror
# miss and a core-check that cannot run refuse.
CG="$WORK/cg"; mkdir -p "$CG/mirror" "$CG/specs" "$CG_STUB_SIGNED"
export HIMMEL_CONFIG_DIR="$WORK/no-conf"
printf '{"lastSync":"2026-11-01T00:00:00Z"}\n' > "$CG/mirror/.cursor.json"
cg_mirror() { # <KEY> <type> <priority> <labels json array>: a mirror ticket the proof check and core-check both read
    printf -- '---\nkey: "%s"\nstatus: "To Do"\ntype: "%s"\npriority: "%s"\nlabels: %s\n---\n# %s: t\n\n## Description\n\nEdit the thing.\n\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n\n## Comments\n\nnone\n' "$1" "$2" "$3" "$4" "$1" > "$CG/mirror/$1.md"
}
cg_workers() { # <name> <key> <writes> [extra json members]
    cat > "$CG/$1.json" <<CGEOF
[{"label":"N941","completes":"yes","keys":["$2"],"slug":"cg","branch":"feat/himmel-9400-cg","title":"a core fix","desc":"d","why":"w","prior":"HIMMEL-9000 (the earlier fix). Source: \`git log -3 -- scripts/x\`.","writes":"$3","scope":"\`$3\`","scope_short":"x","commit":"feat(x): [$2] f"$4}]
CGEOF
}
cgrun() { # <name>: the same bucket per name, so a re-run is a re-run
    GEN_BRIEFS_MIRROR="$CG/mirror" python3 "$SUT" "$CG/$1.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$CG/b-$1" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$CG/w-$1" --deadline 1791475000 2>&1
}
cg_brief() { ls "$CG/b-$1"/*-N941-cg-2026-10-08.md 2>/dev/null; }
cg_log() { printf '%s' "$CG/b-$1/core-gate.jsonl"; }
cg_rows() { [ -f "$(cg_log "$1")" ] && grep -c "\"key\": \"$2\"" "$(cg_log "$1")" || echo 0; }
cg_field() { python3 -I -c 'import json, sys; [print(r.get(sys.argv[3])) for r in map(json.loads, open(sys.argv[1])) if r["key"] == sys.argv[2]]' "$(cg_log "$1")" "$2" "$3" 2>/dev/null; }
cg_sign() { # <name> <key>: the stand-in's spec-check answers SPEC ok for that key, with this spec path and record id
    mkdir -p "$CG/specs/$1"
    printf '# %s: a fixture design\n' "$2" > "$CG/specs/$1/spec-$1-2026-11-01.md"
    printf '%s O-R1-%s\n' "$CG/specs/$1/spec-$1-2026-11-01.md" "$1" > "$CG_STUB_SIGNED/$2"
}

CORE_WRITES="scripts/handover/chief-kit/next-dispatchable.sh"
cg_mirror HIMMEL-9411 Task Medium '[]'
cg_workers nospec HIMMEL-9411 "$CORE_WRITES" ''
cgo="$(cgrun nospec)"; rc=$?
[ "$rc" = 1 ] && has "a build leg with core Writes and no spec exits 1 naming the missing spec" "$cgo" "HIMMEL-9411 is core" || fail "a build leg with core Writes and no spec exits 1 naming the missing spec (rc=$rc): $cgo"
has "the refusal names the spec-check line (NO-SPEC <KEY>)" "$cgo" "NO-SPEC HIMMEL-9411"
has "the refusal names the matched path" "$cgo" "$CORE_WRITES"
has "the refusal says how to sign: minerva, then jira release operator spec" "$cgo" "run minerva, then jira release operator spec"
[ -z "$(cg_brief nospec)" ] && [ ! -e "$CG/b-nospec/launch-N941.sh" ] && pass "a refused core worker gets no brief and no launcher" || fail "a refused core worker was written"
[ "$(cg_rows nospec $KP-9411)" = 1 ] && [ "$(cg_field nospec $KP-9411 outcome)" = refused ] && pass "the refusal appends one refused row" || fail "refused row: $(cat "$(cg_log nospec)" 2>/dev/null)"
cgo="$(cgrun nospec)"; rc=$?
[ "$rc" = 1 ] && [ "$(cg_rows nospec $KP-9411)" = 1 ] && pass "a re-run reaching the same outcome for the same key and brief appends no second row" || fail "re-run rows=$(cg_rows nospec $KP-9411) rc=$rc"

cg_sign one HIMMEL-9412
cg_mirror HIMMEL-9412 Task Medium '[]'
cg_workers signed HIMMEL-9412 "$CORE_WRITES" ''
cgo="$(cgrun signed)"; rc=$?
[ "$rc" = 0 ] && pass "a core build leg with a signed spec generates (rc 0)" || fail "signed rc=$rc: $cgo"
has "the signed brief carries a Spec: line with the spec path and record id" "$(cat "$(cg_brief signed)" 2>/dev/null)" "> **Spec:** HIMMEL-9412 $CG/specs/one/spec-one-2026-11-01.md (O-R1-"
[ "$(cg_rows signed $KP-9412)" = 1 ] && [ "$(cg_field signed $KP-9412 outcome)" = spec ] && pass "the signed spec appends one spec row" || fail "spec row: $(cat "$(cg_log signed)" 2>/dev/null)"
BRIEF_LINT_MIRROR="$CG/mirror" bash "$HERE/brief-lint.sh" "$(cg_brief signed)" 2>"$CG/lint.err"; rc=$?
[ "$rc" = 0 ] && pass "the signed brief passes brief-lint.sh" || fail "signed brief-lint rc=$rc: $(cat "$CG/lint.err")"

cg_mirror HIMMEL-9413 Task Medium '["core"]'
cg_workers design HIMMEL-9413 "docs/internals/core-gate-fixture.md" ''
cgo="$(cgrun design)"; rc=$?
[ "$rc" = 0 ] && pass "a label-only design leg (docs-only Writes) passes (rc 0)" || fail "design rc=$rc: $cgo"
has "the design leg's brief carries a Core gate bypass=design line" "$(cat "$(cg_brief design)" 2>/dev/null)" "> **Core gate:** HIMMEL-9413 bypass=design"
[ "$(cg_rows design $KP-9413)" = 1 ] && [ "$(cg_field design $KP-9413 outcome)" = bypass ] && [ "$(cg_field design $KP-9413 bypass)" = design ] && pass "the design leg appends one bypass row of kind design" || fail "design row: $(cat "$(cg_log design)" 2>/dev/null)"

NK=HIMMEL-9640
cg_mirror HIMMEL-9640 Task Medium '[]'
touch "$CG_STUB_NEEDS/HIMMEL-9640"
cg_workers needs HIMMEL-9640 "$CORE_WRITES" ''
cgo="$(cgrun needs)"; rc=$?
[ "$rc" = 1 ] && has "a BYPASS-NEEDS-SPEC key is refused naming the missing record" "$cgo" "no spec-review record for HIMMEL-9640" || fail "a BYPASS-NEEDS-SPEC key is refused naming the missing record (rc=$rc): $cgo"
has "the BYPASS-NEEDS-SPEC refusal says the bypass waives the signature, never the spec" "$cgo" "waives the signature, never the spec"
lacks "the BYPASS-NEEDS-SPEC refusal is not a CORE-CHECK-FAILED" "$cgo" "CORE-CHECK-FAILED"
[ -z "$(cg_brief needs)" ] && [ ! -e "$CG/b-needs/launch-N941.sh" ] && pass "a BYPASS-NEEDS-SPEC worker gets no brief and no launcher" || fail "a BYPASS-NEEDS-SPEC worker was written"
[ "$(cg_rows needs $NK)" = 1 ] && [ "$(cg_field needs $NK outcome)" = refused ] && [ "$(cg_field needs $NK bypass)" = operator ] && pass "the refusal appends one refused row with bypass set" || fail "needs row: $(cat "$(cg_log needs)" 2>/dev/null)"
[ "$(python3 -I -c 'import json, sys; print(*[len(json.loads(l)) for l in open(sys.argv[1])])' "$(cg_log needs)" 2>/dev/null)" = 9 ] && pass "the refused row has exactly the nine keys" || fail "needs row keys: $(cat "$(cg_log needs)" 2>/dev/null)"
cgo="$(cgrun needs)"; rc=$?
[ "$rc" = 1 ] && [ "$(cg_rows needs $NK)" = 1 ] && pass "a re-run of the BYPASS-NEEDS-SPEC refusal appends no second row" || fail "needs re-run rows=$(cg_rows needs $NK) rc=$rc"
cg_mirror HIMMEL-9640 Task Medium '["core"]'
cg_workers needsdesign HIMMEL-9640 "docs/internals/core-gate-fixture.md" ''
cgo="$(cgrun needsdesign)"; rc=$?
[ "$rc" = 0 ] && [ "$(cg_field needsdesign $NK bypass)" = design ] && pass "a docs-only design leg for a key with no spec is still allowed" || fail "needs design rc=$rc: $cgo $(cat "$(cg_log needsdesign)" 2>/dev/null)"
export CG_SPECS_DIR="$CG/specs/needs"; mkdir -p "$CG_SPECS_DIR"
for f in HIMMEL-9640-spec.md HIMMEL-9640-plan.md HIMMEL-9640-critic-spec-r1.md; do printf '# fixture\n' > "$CG_SPECS_DIR/$f"; done
cgo_with="$(cgrun needs)"; rc_with=$?
rm -f "$CG_SPECS_DIR/"*
cgo_without="$(cgrun needs)"; rc_without=$?
[ "$rc_with" = "$rc_without" ] && [ "$cgo_with" = "$cgo_without" ] && [ "$rc_with" = 1 ] && pass "gen-briefs decides nothing from spec files: the same answer with the fixture specs removed" || fail "specs changed the answer: rc $rc_with vs $rc_without: [$cgo_with] vs [$cgo_without]"
rm -f "$CG_STUB_NEEDS/HIMMEL-9640"

export CG_STUB_SPECLINE="$WORK/cg-specline"; mkdir -p "$CG_STUB_SPECLINE"
SK=HIMMEL-9477
SL_CORE="worker N941: $SK is core ($CORE_WRITES)"
cg_mirror "$SK" Task Medium '[]'
sl_gen() {
    printf '%s\n' "$2" > "$CG_STUB_SPECLINE/$SK"
    cg_workers "$1" "$SK" "$CORE_WRITES" ''
    cgo="$(cgrun "$1")"; rc=$?
}
sl_gen sno 'SPEC-NEEDS-OPERATOR HIMMEL-9477 /state/specs/HIMMEL-9477-spec.md C-R1-9477 O-M1-9477'
{ [ "$rc" = 1 ] && [ -z "$(cg_brief sno)" ]; } && has "SPEC-NEEDS-OPERATOR from the stub CLI refuses the worker and names the governing record and the chief signature" "$cgo" \
    "$SL_CORE and needs the operator's own signature (O-M1-9477): the chief's signature C-R1-9477 does not count; see jira release signer-check $SK, then the operator signs it (jira release operator spec <release> ... --signer operator --supersedes C-R1-9477)" \
    || fail "SPEC-NEEDS-OPERATOR refusal (rc=$rc): $cgo"
lacks "the SPEC-NEEDS-OPERATOR refusal is not a CORE-CHECK-FAILED" "$cgo" "CORE-CHECK-FAILED"
[ "$(cg_rows sno $SK)" = 1 ] && [ "$(cg_field sno $SK outcome)" = refused ] && [ "$(cg_field sno $SK spec_check)" = "$(cat "$CG_STUB_SPECLINE/$SK")" ] \
    && pass "the SPEC-NEEDS-OPERATOR refusal appends one refused row carrying the line" || fail "sno row: $(cat "$(cg_log sno)" 2>/dev/null)"
sl_gen ssu 'SPEC-SIGNER-UNKNOWN HIMMEL-9477 C-R1-9477 release v1.1.3 chain unreadable'
{ [ "$rc" = 1 ] && [ -z "$(cg_brief ssu)" ]; } && has "SPEC-SIGNER-UNKNOWN refuses naming the why" "$cgo" \
    "$SL_CORE and its chief signature C-R1-9477 cannot be checked: signer records unreadable: release v1.1.3 chain unreadable; repair the release named, then re-run" \
    || fail "SPEC-SIGNER-UNKNOWN refusal (rc=$rc): $cgo"
lacks "the SPEC-SIGNER-UNKNOWN refusal never says run minerva" "$cgo" "minerva"
[ "$(cg_field ssu $SK outcome)" = refused ] && pass "the SPEC-SIGNER-UNKNOWN refusal appends a refused row" || fail "ssu row: $(cat "$(cg_log ssu)" 2>/dev/null)"
mkdir -p "$CG/specs/sl"; printf '# %s: a fixture design\n' "$SK" > "$CG/specs/sl/spec.md"
sl_gen sokc "SPEC ok $SK $CG/specs/sl/spec.md C-R1-9477"
[ "$rc" = 0 ] && [ -n "$(cg_brief sokc)" ] && pass "R1 twin: a chief-signed SPEC ok generates" || fail "chief-signed SPEC ok rc=$rc: $cgo"
sl_gen soko "SPEC ok $SK $CG/specs/sl/spec.md O-R1-9477"
[ "$rc" = 0 ] && [ -n "$(cg_brief soko)" ] && pass "R3 twin: an operator-signed SPEC ok generates" || fail "operator-signed SPEC ok rc=$rc: $cgo"
n=0
while IFS=$'\t' read -r want line; do
    n=$((n + 1)); sl_gen "fx$n" "$line"; erc=1
    case "$want" in
        none) exp='CORE-CHECK-FAILED spec-check printed no parseable line for HIMMEL-9477' ;;
        'SPEC ok '*) exp="$SL_CORE"; erc=0 ;;
        SPEC-STALE\ *|NO-SPEC\ *) exp="$SL_CORE and has no signed minerva spec: $line;" ;;
        SPEC-NEEDS-OPERATOR\ *) sig="${want#* sig=}"; sig="${sig%% *}"
            exp="$SL_CORE and needs the operator's own signature (${want#* governing=}): the chief's signature $sig does not count;" ;;
        SPEC-SIGNER-UNKNOWN\ *) sig="${want#* sig=}"; sig="${sig%% *}"
            exp="$SL_CORE and its chief signature $sig cannot be checked: signer records unreadable: ${want#* why=};" ;;
        *) exp="no such answer: $want" ;;
    esac
    if [ "$erc" = 0 ]; then
        { [ "$rc" = 0 ] && [ -n "$(cg_brief "fx$n")" ]; } && pass "fixture line $n parses to its answer: $want" || fail "fixture [$line] want [$want] (rc=$rc want 0): $cgo"
    else
        { [ "$rc" = 1 ] && case "$cgo" in *"$exp"*) true ;; *) false ;; esac; } && pass "fixture line $n parses to its answer: $want" || fail "fixture [$line] want [$want] (rc=$rc want 1, missing '$exp'): $cgo"
    fi
done < "$HERE/fixtures/spec-check-lines.txt"
[ "$n" -ge 11 ] && pass "every line of fixtures/spec-check-lines.txt parses to its expected answer, the spaced path included; a cut line is no answer ($n lines)" \
    || fail "the fixture held $n lines, want at least 11"
rm -f "$CG_STUB_SPECLINE/$SK"

# an absolute Writes path under the handover root is a relative non-core stand-in, never a --paths argument (the CLI refuses absolute ones)
cg_mirror HIMMEL-9440 Task Medium '["core"]'
cg_workers absdesign HIMMEL-9440 "$WORK/handovers/specs/core-gate-fixture.md" ''
cgo="$(cgrun absdesign)"; rc=$?
[ "$rc" = 0 ] && pass "a label-only leg writing an absolute handover-root .md is a design leg (rc 0)" || fail "absolute design rc=$rc: $cgo"
[ "$(cg_field absdesign $KP-9440 bypass)" = design ] && pass "the absolute-path design leg appends one bypass row of kind design" || fail "absolute design row: $(cat "$(cg_log absdesign)" 2>/dev/null)"

LK_FIX="$HERE/fixtures/leg-kind-lines.txt"
LK_DESIGN="$(sed -n 1p "$LK_FIX" 2>/dev/null)"; LK_BUILD="$(sed -n 2p "$LK_FIX" 2>/dev/null)"
lk_lines() { grep -E '^> \*\*Leg kind:\*\*' "$1" 2>/dev/null; }
lk_case() {
    local name="$1" key="$2" writes="$3" want="$4" what="$5"
    cg_mirror "$key" Task Medium '[]'
    cg_workers "$name" "$key" "$writes" ''
    cgo="$(cgrun "$name")"; rc=$?
    got="$(lk_lines "$(cg_brief "$name")")"
    if [ "$rc" != 0 ]; then fail "$what (rc=$rc): $cgo"
    elif [ "$got" = "$want" ]; then pass "$what"
    else fail "$what (got '$got', want '$want')"; fi
}
lk_case lkdesign HIMMEL-9441 "$WORK/handovers/specs/lk-spec.md $WORK/handovers/specs/lk-plan.md" "$LK_DESIGN" "a leg writing two bucket .md files renders the fixture's design line"
lk_case lkbuild HIMMEL-9442 "scripts/x.sh" "$LK_BUILD" "a leg writing scripts/x.sh renders the fixture's build line"
lk_case lkdocs HIMMEL-9443 "docs/guide.md" "$LK_BUILD" "a docs-only leg writing a repo path renders the build line"
lk_case lkstray HIMMEL-9444 "$WORK/handovers/specs/lk-spec.md /opt/elsewhere/lk.md" "$LK_BUILD" "a bucket file plus a stray absolute path outside the root renders the build line"
got="$(lk_lines "$RMD")"
[ -f "$RMD" ] && [ -z "$got" ] && pass "an rm brief renders no Leg kind line" || fail "rm brief Leg kind: '$got' ($RMD)"
NWB="$WORK/nowrites-bucket/HIMMEL-9001-N901-plain-fix-2026-10-08.md"
got="$(lk_lines "$NWB")"
[ -f "$NWB" ] && [ -z "$got" ] && pass "a Writes: none named leg renders no Leg kind line" || fail "none named Leg kind: '$got' ($NWB)"
lkbad=0
for n in lkdesign lkbuild lkdocs lkstray signed; do
    while IFS= read -r ln; do grep -Fxq -- "$ln" "$LK_FIX" || lkbad=1; done <<LKEOF
$(lk_lines "$(cg_brief "$n")")
LKEOF
    [ -n "$(lk_lines "$(cg_brief "$n")")" ] || lkbad=1
done
[ "$lkbad" = 0 ] && pass "every rendered Leg kind line is a line of fixtures/leg-kind-lines.txt (grep -Fx)" || fail "a rendered Leg kind line is not in $LK_FIX"

cg_mirror HIMMEL-9414 Bug Medium '[]'
cg_workers bug HIMMEL-9414 "$CORE_WRITES" ''
cgo="$(cgrun bug)"; rc=$?
[ "$rc" = 0 ] && pass "a Bug on core Writes passes (rc 0)" || fail "bug rc=$rc: $cgo"
has "the Bug's brief carries a Core gate bypass=bug line" "$(cat "$(cg_brief bug)" 2>/dev/null)" "> **Core gate:** HIMMEL-9414 bypass=bug"
[ "$(cg_rows bug $KP-9414)" = 1 ] && [ "$(cg_field bug $KP-9414 bypass)" = bug ] && pass "the Bug appends one bypass row of kind bug" || fail "bug row: $(cat "$(cg_log bug)" 2>/dev/null)"

cg_mirror HIMMEL-9415 Bug Highest '[]'
cg_workers emergency HIMMEL-9415 "$CORE_WRITES" ''
cgo="$(cgrun emergency)"; rc=$?
[ "$rc" = 0 ] && pass "an emergency (a Bug at Highest) on core Writes passes (rc 0)" || fail "emergency rc=$rc: $cgo"
has "the emergency's brief carries a Core gate bypass=emergency line" "$(cat "$(cg_brief emergency)" 2>/dev/null)" "> **Core gate:** HIMMEL-9415 bypass=emergency"
[ "$(cg_rows emergency $KP-9415)" = 1 ] && [ "$(cg_field emergency $KP-9415 bypass)" = emergency ] && pass "the emergency appends one bypass row of kind emergency" || fail "emergency row: $(cat "$(cg_log emergency)" 2>/dev/null)"

# a design leg whose Writes match core-paths is refused, never bypassed (a SKILL.md under the bus plugin is a docs file in a core directory)
cg_mirror HIMMEL-9416 Task Medium '["core"]'
cg_workers designcore HIMMEL-9416 "marketplace/plugins/himmel-bus/SKILL.md" ''
cgo="$(cgrun designcore)"; rc=$?
[ "$rc" = 1 ] && has "a design leg writing core code is refused, not bypassed" "$cgo" "HIMMEL-9416 is core" || fail "design-core rc=$rc: $cgo"
[ -z "$(cg_brief designcore)" ] && [ "$(cg_field designcore $KP-9416 outcome)" = refused ] && pass "the refused design-core leg writes no brief and one refused row" || fail "design-core: $(cat "$(cg_log designcore)" 2>/dev/null)"

# a free-text bypass is refused naming the key (the key is in the mirror, so the refusal is the bypass key and nothing else)
cg_mirror HIMMEL-9417 Task Medium '[]'
cg_workers cb HIMMEL-9417 "$CORE_WRITES" ',"core_bypass":"operator said so"'
cgo="$(cgrun cb)"; rc=$?
[ "$rc" = 1 ] && has "a worker carrying core_bypass is refused naming it" "$cgo" "core_bypass is refused" || fail "core_bypass rc=$rc: $cgo"
cg_workers bp HIMMEL-9417 "$CORE_WRITES" ',"bypass":"emergency"'
cgo="$(cgrun bp)"; rc=$?
[ "$rc" = 1 ] && has "a worker carrying bypass is refused naming it" "$cgo" "bypass is refused" || fail "bypass rc=$rc: $cgo"
[ -z "$(cg_brief cb)$(cg_brief bp)" ] && pass "a worker carrying a bypass key gets no brief" || fail "a bypass-key worker was written"

# a mirror miss: the worker is refused (neither core nor a bypass can be proven), one unknown row
touch "$CG_STUB_UNKNOWN/HIMMEL-9418"  # the stand-in answers UNKNOWN for a marked key; any other key it has no mirror file for is NOT-CORE
cg_workers miss HIMMEL-9418 "$CORE_WRITES" ''
cgo="$(cgrun miss)"; rc=$?
[ "$rc" = 1 ] && has "a mirror miss is refused" "$cgo" "HIMMEL-9418" || fail "mirror miss rc=$rc: $cgo"
[ "$(cg_rows miss $KP-9418)" = 1 ] && [ "$(cg_field miss $KP-9418 outcome)" = unknown ] && pass "the mirror miss appends one unknown row" || fail "unknown row: $(cat "$(cg_log miss)" 2>/dev/null)"

# a core-check that cannot run is a refusal
cg_mirror HIMMEL-9419 Task Medium '[]'
cg_workers nodist HIMMEL-9419 "$CORE_WRITES" ''
cgo="$(GEN_BRIEFS_JIRA_CLI="$CG/no-dist/index.js" cgrun nodist)"; rc=$?
[ "$rc" = 1 ] && has "no dist/: CORE-CHECK-FAILED" "$cgo" "CORE-CHECK-FAILED" || fail "no dist on rc=$rc: $cgo"
[ "$(cg_field nodist $KP-9419 outcome)" = failed ] && pass "no dist/ appends a failed row" || fail "failed row: $(cat "$(cg_log nodist)" 2>/dev/null)"
[ -z "$(cg_brief nodist)" ] && pass "a core-check that cannot run writes no brief" || fail "a brief was written with no dist"
printf '// valid JavaScript that exits 0 and prints no verdict line\n' > "$CG/junk.js"
cgo="$(GEN_BRIEFS_JIRA_CLI="$CG/junk.js" cgrun nodist)"; rc=$?
[ "$rc" = 1 ] && has "a core-check that prints nothing parseable is CORE-CHECK-FAILED" "$cgo" "CORE-CHECK-FAILED" || fail "unparseable rc=$rc: $cgo"
printf "console.log('BYPASS HIMMEL-9419');\n" > "$CG/truncated.js"
cgo="$(GEN_BRIEFS_JIRA_CLI="$CG/truncated.js" cgrun nodist)"; rc=$?
[ "$rc" = 1 ] && has "a truncated BYPASS line (no kind, no reason) is CORE-CHECK-FAILED, never a bypass" "$cgo" "CORE-CHECK-FAILED" || fail "truncated BYPASS rc=$rc: $cgo"
[ -z "$(cg_brief nodist)" ] && pass "a truncated BYPASS line writes no brief" || fail "a brief was written for a truncated BYPASS line"

# no flag exists: the old flag variable set to 0 changes nothing, so a core key with no signed spec is still refused
# (the old flag-off row, which generated the brief, is a refusal now), and so are a mirror miss and a missing CLI
cg_mirror HIMMEL-9421 Task Medium '[]'
cg_workers off HIMMEL-9421 "$CORE_WRITES" ''
cgo="$(HIMMEL_FLAG_CORE_GATE=0 cgrun off)"; rc=$?
[ "$rc" = 1 ] && has "the old flag variable set to 0: a core build leg with no spec is refused" "$cgo" "HIMMEL-9421 is core" || fail "old flag 0 rc=$rc: $cgo"
[ -z "$(cg_brief off)" ] && [ "$(cg_rows off $KP-9421)" = 1 ] && pass "the refusal writes no brief and one refused row" || fail "old flag 0 wrote a brief or a wrong log: $(cat "$(cg_log off)" 2>/dev/null)"
cg_sign two HIMMEL-9421
cg_workers on9421 HIMMEL-9421 "$CORE_WRITES" ''
cgo="$(cgrun on9421)"; rc=$?
[ "$rc" = 0 ] && pass "the same worker with a signed spec generates (rc 0)" || fail "on9421 rc=$rc: $cgo"

WS="$WORK/handovers/yotamleo/himmel/specs"; mkdir -p "$WS/designs" "$WS/ledgers/spec-rounds"
NOLEDGER_KEY="HIMMEL-9432" EMPTY_KEY="HIMMEL-9439"
# shellcheck disable=SC2016  # the instruction line's backticks are literal product text
INSTR='each kind-scoped id is a `## Ticket coverage` line: `- <kind>:<id>: done` or `- <kind>:<id>: deferred → HIMMEL-<n>` (for example `spec:F1` and `plan:F1` are separate)'
cg_signed_at() {
    printf '%s O-R1-%s\n' "$2" "$1" > "$CG_STUB_SIGNED/$1"
}
cg_mirror HIMMEL-9431 Task Medium '[]'; cg_signed_at HIMMEL-9431 "$WS/designs/HIMMEL-9431-fold.md"
printf -- '- m-a (minor) spec r3 %s\n- c1 (minor; out-of-closure) spec r4 %s\n- F1 (minor) spec r3 %s\n- F1 (medium) plan r3 %s\n' "$WS/designs/HIMMEL-9431-fold.md.critic-spec-r3.md" "$WS/designs/HIMMEL-9431-fold.md.critic-spec-r4.md" "$WS/designs/HIMMEL-9431-fold.md.critic-spec-r3.md" "$WS/designs/HIMMEL-9431-fold.md.critic-plan-r3.md" > "$ROUTE_STUB/HIMMEL-9431-fold.md.fold"
cg_workers r13 HIMMEL-9431 "$CORE_WRITES" ''
: > "$ROUTE_LOG"; cgo="$(cgrun r13)"; rc=$?
B13="$(cat "$(cg_brief r13)" 2>/dev/null)"
[ "$rc" = 0 ] && pass "R13: a signed key with folded findings generates (rc 0)" || fail "R13 rc=$rc: $cgo"
has "R13: the brief carries the Folded critic findings heading" "$B13" "## Folded critic findings"
has "R13: the brief carries the first fold-list line" "$B13" "- m-a (minor) spec r3 $WS/designs/HIMMEL-9431-fold.md.critic-spec-r3.md"
has "R13: the brief carries the second fold-list line" "$B13" "- c1 (minor; out-of-closure) spec r4 $WS/designs/HIMMEL-9431-fold.md.critic-spec-r4.md"
has "folded kind collisions reach brief: complete SPEC F1 provenance" "$B13" "- F1 (minor) spec r3 $WS/designs/HIMMEL-9431-fold.md.critic-spec-r3.md"
has "folded kind collisions reach brief: complete PLAN F1 provenance" "$B13" "- F1 (medium) plan r3 $WS/designs/HIMMEL-9431-fold.md.critic-plan-r3.md"
has "R13: the block ends with the Ticket coverage instruction line" "$B13" "$INSTR"
has "R13: the stand-in saw fold-list --spec <the SPEC ok path>" "$(cat "$ROUTE_LOG")" "fold-list --spec $WS/designs/HIMMEL-9431-fold.md"
BRIEF_LINT_MIRROR="$CG/mirror" bash "$HERE/brief-lint.sh" "$(cg_brief r13)" 2>"$CG/lint13.err"; rc=$?
[ "$rc" = 0 ] && pass "R13: the brief with the folded block passes brief-lint.sh" || fail "R13 brief-lint rc=$rc: $(cat "$CG/lint13.err")"
cg_mirror HIMMEL-9432 Task Medium '[]'; cg_signed_at HIMMEL-9432 "$WS/designs/HIMMEL-9432-fold.md"
cg_workers r13none HIMMEL-9432 "$CORE_WRITES" ''
cgo="$(cgrun r13none)"; rc=$?
B13N="$(cat "$(cg_brief r13none)" 2>/dev/null)"
[ "$rc" = 0 ] && has "R13 sibling: a key with no ledger gets none recorded" "$B13N" "> **Folded critic findings:** none recorded ($NOLEDGER_KEY has no round ledger)" || fail "R13 sibling rc=$rc: $cgo"
lacks "R13 sibling: no Folded critic findings heading when nothing is folded" "$B13N" "## Folded critic findings"
printf '{"v":1}\n' > "$WS/ledgers/spec-rounds/HIMMEL-9439.jsonl"
cg_mirror HIMMEL-9439 Task Medium '[]'; cg_signed_at HIMMEL-9439 "$WS/designs/HIMMEL-9439-fold.md"
cg_workers r13empty HIMMEL-9439 "$CORE_WRITES" ''
cgo="$(cgrun r13empty)"; rc=$?
[ "$rc" = 0 ] && has "R13 sibling: a key whose ledger folds nothing says so" "$(cat "$(cg_brief r13empty)" 2>/dev/null)" "> **Folded critic findings:** none recorded (${EMPTY_KEY}'s ledger folds no finding)" || fail "R13 empty-ledger rc=$rc: $cgo"
cg_mirror HIMMEL-9433 Task Medium '[]'; cg_signed_at HIMMEL-9433 "$WS/designs/HIMMEL-9687-borrowed.md"
printf -- '- m-z (minor) spec r3 %s\n' "$WS/designs/HIMMEL-9687-borrowed.md.critic-spec-r3.md" > "$ROUTE_STUB/HIMMEL-9687-borrowed.md.fold"
cg_workers r13b HIMMEL-9433 "$CORE_WRITES" ''
: > "$ROUTE_LOG"; cgo="$(cgrun r13b)"; rc=$?
[ "$rc" = 0 ] && has "R13b: the brief carries the borrowed spec's folded line" "$(cat "$(cg_brief r13b)" 2>/dev/null)" "- m-z (minor) spec r3" || fail "R13b rc=$rc: $cgo"
has "R13b: the stand-in saw the SPEC ok path" "$(cat "$ROUTE_LOG")" "fold-list --spec $WS/designs/HIMMEL-9687-borrowed.md"
lacks "R13b: no fold-list path built from the worker's key" "$(grep '^fold-list' "$ROUTE_LOG")" "HIMMEL-9433"
cg_mirror HIMMEL-9438 Task Medium '[]'; cg_signed_at HIMMEL-9438 "$WS/designs/HIMMEL-9438-fold.md"
printf 'HIMMEL-9438 ledger line 3 does not parse; restore it from the state repo history\n' > "$ROUTE_STUB/HIMMEL-9438-fold.md.fail"
cg_workers r13fail HIMMEL-9438 "$CORE_WRITES" ''
cgo="$(cgrun r13fail)"; rc=$?
[ "$rc" = 1 ] && has "R13: a failing fold-list refuses the brief naming its error" "$cgo" "HIMMEL-9438 ledger line 3 does not parse" || fail "R13 fold-list failure rc=$rc: $cgo"
[ -z "$(cg_brief r13fail)" ] && pass "R13: a failing fold-list writes no brief" || fail "R13: a brief was written though fold-list failed"

T13='HIMMEL-9434 has had its writer rounds'
cg_mirror HIMMEL-9434 Task Medium '[]'
printf '{"key":"HIMMEL-9434","spec":5,"plan":5,"writer":5,"next":"none","why":"spec round 6: HIMMEL-9434 spec round 6 needs a blocking finding in round 5 of either kind; plan round 6: HIMMEL-9434 plan round 6 needs a blocking finding in round 5 of either kind"}\n' > "$ROUTE_STUB/HIMMEL-9434.json"
cg_workers r14 HIMMEL-9434 "$WS/designs/HIMMEL-9434-x.md" ''
: > "$ROUTE_LOG"; cgo="$(cgrun r14)"; rc=$?
[ "$rc" = 1 ] && has "R14: a writer leg at next=none is refused with T13" "$cgo" "$T13" || fail "R14 rc=$rc: $cgo"
for hint in 'normal signing' '--spec' 'canonical spec' '--plan' 'distinct canonical plan' 'both actual latest paired' '--verdict' 'verified carry' 'frozen bytes unchanged'; do
    has "exhausted writer verified carry hint: $hint" "$cgo" "$hint"
done
[ -z "$(cg_brief r14)" ] && [ ! -e "$CG/b-r14/launch-N941.sh" ] && pass "R14: the refused writer leg gets no brief and no launcher" || fail "R14: a brief was written for a key with no rounds left"
has "R14: round-status is asked for the key over the path's specs root" "$(cat "$ROUTE_LOG")" "round-status HIMMEL-9434 --specs $WS --json"
printf '{"key":"HIMMEL-9434","spec":6,"plan":6,"writer":6,"next":"none","why":"spec round 7: HIMMEL-9434 writer round 7 needs a round-critical record with the operator'\''s words (--decision and --quote; under decision 1418 a chief decision file quotes them and gives its reason)"}\n' > "$ROUTE_STUB/HIMMEL-9434.json"
cgo="$(cgrun r14)"; rc=$?
[ "$rc" = 1 ] && has "exhausted blocking writer keeps its actual authority route" "$cgo" "needs a round-critical record with the operator's words (--decision and --quote; under decision 1418 a chief decision file quotes them and gives its reason)" || fail "R14 blocking rc=$rc: $cgo"
lacks "exhausted blocking writer does not suggest verified carry" "$cgo" "verified carry"
printf '{"key":"HIMMEL-9434","spec":5,"plan":5,"writer":5,"next":"none","why":"no round opens","critical_open":[{"id":"O1","class":"spend-grant"}]}\n' > "$ROUTE_STUB/HIMMEL-9434.json"
cgo="$(cgrun r14)"; rc=$?
[ "$rc" = 1 ] && has "exhausted critical writer needs the operator ruling" "$cgo" "operator rules on open operator-critical findings first (round-critical)" || fail "R14 critical rc=$rc: $cgo"
lacks "exhausted critical writer does not suggest verified carry" "$cgo" "verified carry"
cg_mirror HIMMEL-9435 Task Medium '[]'
cg_workers r14full HIMMEL-9435 "$WS/designs/HIMMEL-9435-x.md" ''
cgo="$(cgrun r14full)"; rc=$?
[ "$rc" = 0 ] && [ -n "$(cg_brief r14full)" ] && pass "R14 sibling: a writer leg at next=full gets its brief" || fail "R14 sibling rc=$rc: $cgo"
lacks "R14 sibling: next=full adds no Round line" "$(cat "$(cg_brief r14full)" 2>/dev/null)" "> **Round:**"
cg_mirror HIMMEL-9437 Task Medium '[]'
printf '{"key":"HIMMEL-9437","spec":5,"plan":5,"writer":5,"next":"closure","why":"spec round 6: closure; plan round 6: HIMMEL-9437 plan round 6 needs a blocking finding in round 5 of either kind"}\n' > "$ROUTE_STUB/HIMMEL-9437.json"
cg_workers r14closure HIMMEL-9437 "$WS/designs/HIMMEL-9437-x.md" ''
cgo="$(cgrun r14closure)"; rc=$?
[ "$rc" = 0 ] && has "R14: next=closure adds the Round line" "$(cat "$(cg_brief r14closure)" 2>/dev/null)" "> **Round:** HIMMEL-9437 writer round 6 is a closure check: dispatch the critic with chief-route.ts closure-pack" || fail "R14 closure rc=$rc: $cgo"

cg_mirror HIMMEL-9687 Task Medium '[]'
cg_workers r14b HIMMEL-9687 "$WS/designs/HIMMEL-96870-x.md" ''
cgo="$(cgrun r14b)"; rc=$?
[ "$rc" = 1 ] && has "R14b: a path whose key is HIMMEL-96870 is refused for HIMMEL-9687 with T14" "$cgo" "a writer leg writes only its own keys' specs: $WS/designs/HIMMEL-96870-x.md is HIMMEL-96870" || fail "R14b rc=$rc: $cgo"
[ -z "$(cg_brief r14b)" ] && pass "R14b: the foreign-key writer leg gets no brief" || fail "R14b: a brief was written for a foreign key"
cg_workers r14bok HIMMEL-9687 "$WS/designs/HIMMEL-9687-x.md" ''
cgo="$(cgrun r14bok)"; rc=$?
[ "$rc" = 0 ] && [ -n "$(cg_brief r14bok)" ] && pass "R14b sibling: Writes naming HIMMEL-9687-x.md get the brief" || fail "R14b sibling rc=$rc: $cgo"
cg_workers r14bplan HIMMEL-9687 "$WS/plans/2026-11-04-HIMMEL-9687-x-plan.md" ''
: > "$ROUTE_LOG"; cgo="$(cgrun r14bplan)"; rc=$?
[ "$rc" = 0 ] && has "R14b: a date-prefixed plan takes its key from inside the name" "$(cat "$ROUTE_LOG")" "round-status HIMMEL-9687 --specs $WS --json" || fail "R14b date-prefixed plan rc=$rc: $cgo"
cg_workers r14bplanx HIMMEL-9687 "$WS/plans/2026-11-04-HIMMEL-96870-x-plan.md" ''
cgo="$(cgrun r14bplanx)"; rc=$?
[ "$rc" = 1 ] && has "R14b: a date-prefixed plan of another key is refused with T14" "$cgo" "a writer leg writes only its own keys' specs: $WS/plans/2026-11-04-HIMMEL-96870-x-plan.md is HIMMEL-96870" || fail "R14b date-prefixed foreign plan rc=$rc: $cgo"
cg_workers r14bfolder HIMMEL-9687 "$WS/HIMMEL-9687/notes.md" ''
cgo="$(cgrun r14bfolder)"; rc=$?
[ "$rc" = 0 ] && [ -n "$(cg_brief r14bfolder)" ] && pass "R14b: a folder-form path specs/<KEY>/ takes the folder's key" || fail "R14b folder form rc=$rc: $cgo"
cg_workers r14bdeep HIMMEL-9687 "$WS/HIMMEL-9687/sub/notes.md" ''
cgo="$(cgrun r14bdeep)"; rc=$?
[ "$rc" = 0 ] && [ -n "$(cg_brief r14bdeep)" ] && pass "R14b: a deeper path in specs/<KEY>/ still takes the folder's key" || fail "R14b deep folder rc=$rc: $cgo"
cg_workers r14bdeepx HIMMEL-9435 "$WS/HIMMEL-9687/sub/HIMMEL-9435-x.md" ''
cgo="$(cgrun r14bdeepx)"; rc=$?
[ "$rc" = 1 ] && has "R14b: a file named for the worker's key inside another key's folder is refused with T14" "$cgo" "a writer leg writes only its own keys' specs: $WS/HIMMEL-9687/sub/HIMMEL-9435-x.md is HIMMEL-9687" || fail "R14b deep foreign folder rc=$rc: $cgo"
cg_workers r14bnokey HIMMEL-9687 "$WS/designs/notes.md" ''
cgo="$(cgrun r14bnokey)"; rc=$?
[ "$rc" = 1 ] && has "R14b: a writer-leg path with no key is refused" "$cgo" "$WS/designs/notes.md has no ticket key" || fail "R14b no-key rc=$rc: $cgo"

cg_mirror HIMMEL-9436 Task Medium '[]'
printf 'HIMMEL-9436 ledger line 2 does not parse; restore it from the state repo history\n' > "$ROUTE_STUB/HIMMEL-9436.fail"
cg_workers r11 HIMMEL-9436 "$WS/designs/HIMMEL-9436-x.md" ''
cgo="$(cgrun r11)"; rc=$?
[ "$rc" = 1 ] && has "R11-brief: an unreadable ledger refuses the writer brief naming the error" "$cgo" "HIMMEL-9436 ledger line 2 does not parse" || fail "R11-brief rc=$rc: $cgo"
[ -z "$(cg_brief r11)" ] && pass "R11-brief: the unreadable-ledger writer leg gets no brief" || fail "R11-brief: a brief was written over an unreadable ledger"
rm -f "$ROUTE_STUB/HIMMEL-9436.fail"
cg_workers r11ok HIMMEL-9436 "$WS/designs/HIMMEL-9436-x.md" ''
cgo="$(cgrun r11ok)"; rc=$?
[ "$rc" = 0 ] && [ -n "$(cg_brief r11ok)" ] && pass "R11-brief sibling: the same ledger readable gets the brief" || fail "R11-brief sibling rc=$rc: $cgo"

unset HIMMEL_CONFIG_DIR

# ---- single-writer barrier: the Writes line gen-briefs writes and holds.py parse (the barrier's one parser) read the same paths
cat > "$WORK/agree.py" <<'PYEOF'
import importlib.util, os, sys
here = sys.argv[1]
sys.path.insert(0, here)
import holds
spec = importlib.util.spec_from_file_location('gen_briefs', os.path.join(here, 'gen-briefs.py'))
gb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gb)
table = [
    ('scripts/handover/chief-kit/holds.py scripts/lib/chief-context.sh', 'scripts/handover/chief-kit/holds.py scripts/lib/chief-context.sh'),
    ('scripts/handover/chief-kit/ (a.sh, sub/b.sh)', 'scripts/handover/chief-kit/a.sh scripts/handover/chief-kit/sub/b.sh'),
    ('Do not touch scripts/lib/x.sh. Edit scripts/y.sh and docs/a.md', 'scripts/y.sh docs/a.md'),
    ('`scripts/z.sh`, CLAUDE.md, README.md', 'scripts/z.sh CLAUDE.md README.md'),
    ('Impacted suites scripts/handover/test-x.sh. Edit scripts/q.sh', 'scripts/q.sh'),
    # a parenthesised path (the caller's own search hint) drops from the line: scripts/lib/ is not written
    ('find and fix the caller in scripts/c.sh (git grep -n foo scripts/lib/)', 'scripts/c.sh'),
    ('none named', 'none named'),
    # Writes lines taken from live briefs
    ('.claude/settings.json scripts/hooks/retrieval-nudge.sh scripts/hooks/test-retrieval-nudge.sh', '.claude/settings.json scripts/hooks/retrieval-nudge.sh scripts/hooks/test-retrieval-nudge.sh'),
    ('.claude/skills/ .claude/commands/ .claude/agents/ marketplace/plugins/ marketplace/.claude-plugin/marketplace.json scripts/eval/routing/ scripts/eval/README.md', '.claude/skills/ .claude/commands/ .claude/agents/ marketplace/plugins/ marketplace/.claude-plugin/marketplace.json scripts/eval/routing/ scripts/eval/README.md'),
    ('docs/setup/user-scope-claude-md-template.md scripts/agents-md/preamble.md templates/luna-second-brain/_CLAUDE.md templates/luna-second-brain/docs/', 'docs/setup/user-scope-claude-md-template.md scripts/agents-md/preamble.md templates/luna-second-brain/_CLAUDE.md templates/luna-second-brain/docs/'),
    ('.github/workflows/macos-cadence.yml scripts/ci/test-macos-cadence-concurrency.sh scripts/ci/suite-tiers.tsv scripts/ci/suite-durations.tsv', '.github/workflows/macos-cadence.yml scripts/ci/test-macos-cadence-concurrency.sh scripts/ci/suite-tiers.tsv scripts/ci/suite-durations.tsv'),
]
bad = 0
for scope, expected in table:
    line = gb.write_paths(scope)
    parsed = ' '.join(p for _k, p in holds.parse_text('> **Writes:** ' + line)) if line != 'none named' else 'none named'
    ok = line == expected and parsed == expected
    print(('agree' if ok else 'DIFF') + ' | ' + scope + ' | want ' + expected + ' | got ' + line + ' | parsed ' + parsed)
    bad += not ok
sys.exit(1 if bad else 0)
PYEOF
agree="$(cd "$REPO" && python3 -I "$WORK/agree.py" "$HERE" 2>&1)"; rc=$?
[ "$rc" = 0 ] && pass "gen-briefs write_paths and holds.py parse agree on all $(printf '%s\n' "$agree" | grep -c '^agree') real Writes lines" || fail "gen-briefs and holds.py parse disagree: $agree"

mk98() {
    python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; w=l[0]; exec(sys.argv[3]); json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$2" "$1" "${3:-}"
}
gen98() {
    python3 "$SUT" "$1" --base 4ccb59d --chief BZ --bucket "$2" --repo "$REPO" --handover-root "$WORK/handovers" --date 2026-10-08 --no-worktree "${@:3}" >"$WORK/g98.out" 2>"$WORK/g98.err"
}
pm HIMMEL-9801 "Edit the thing.$PROOF_TAIL"
ABS98="$WORK/handovers/yotamleo/himmel/specs/plan/HIMMEL-9801-p98.md"
mk98 'w["keys"]=["HIMMEL-9801"]; w["writes"]=sys.argv[4]' "$WORK/a98.json" "$ABS98"
gen98 "$WORK/a98.json" "$WORK/ba98"; rc=$?
A98="$WORK/ba98/HIMMEL-9801-N901-plain-fix-2026-10-08.md"
[ "$rc" = 0 ] && pass "9598 a: a bucket-absolute Writes list generates" || fail "9598 a: rc=$rc: $(cat "$WORK/g98.err")"
[ "$(grep '^> \*\*Writes:\*\* ' "$A98" 2>/dev/null)" = "> **Writes:** $ABS98" ] && pass "9598 a: the Writes line keeps the bucket-absolute path" || fail "9598 a: Writes line is [$(grep '^> \*\*Writes:\*\* ' "$A98" 2>/dev/null)]"
HANDOVER_DIR="$WORK/handovers" bash "$HERE/brief-lint.sh" "$A98" 2>"$WORK/a98.lint"; rc=$?
[ "$rc" = 0 ] && pass "9598 a: that brief passes brief-lint.sh" || fail "9598 a: brief-lint rc=$rc: $(cat "$WORK/a98.lint")"

pm HIMMEL-9802 $'Edit scripts/x.\n\nDoD\n- the row is green\n'
mkdir -p "$WORK/fresh98"; : > "$WORK/mirror98.log"
printf -- '---\nkey: HIMMEL-9802\n---\n# HIMMEL-9802: t\n\n## Description\n\nEdit scripts/x.%s\n\n## Comments\n\nnone\n' "$PROOF_TAIL" > "$WORK/fresh98/HIMMEL-9802.md"
mk98 'w["keys"]=["HIMMEL-9802"]' "$WORK/b98.json"
MIRROR_FRESH="$WORK/fresh98" MIRROR_LOG="$WORK/mirror98.log" gen98 "$WORK/b98.json" "$WORK/bb98"; rc=$?
[ "$rc" = 0 ] && pass "9598 b: a ticket edited after the last mirror refresh passes the Proof check" || fail "9598 b: rc=$rc: $(cat "$WORK/g98.err")"
has "9598 b: the refresh ran the incremental mirror for the ticket's project" "$(cat "$WORK/mirror98.log")" "project=HIMMEL"
pm HIMMEL-9802 $'Edit scripts/x.\n\nDoD\n- the row is green\n'
MIRROR_FRESH="" MIRROR_LOG="$WORK/mirror98.log" gen98 "$WORK/b98.json" "$WORK/bb98x"; rc=$?
[ "$rc" = 1 ] && has "9598 b: a ticket still lacking Proof after the refresh is refused" "$(cat "$WORK/g98.err")" "HIMMEL-9802 lacks Proof" || fail "9598 b: still-stale rc=$rc"
[ ! -e "$WORK/bb98x/launch-N901.sh" ] && pass "9598 b: nothing is written for it" || fail "9598 b: wrote a launcher for a refused ticket"
: > "$WORK/mirror98.log"
mk98 'w["keys"]=["HIMMEL-9801"]' "$WORK/b98ok.json"
MIRROR_LOG="$WORK/mirror98.log" gen98 "$WORK/b98ok.json" "$WORK/bb98ok"; rc=$?
{ [ "$rc" = 0 ] && [ ! -s "$WORK/mirror98.log" ]; } && pass "9598 b: a ticket whose mirror row is complete runs no refresh" || fail "9598 b: rc=$rc, refresh log [$(cat "$WORK/mirror98.log")]"

mk98 'w["keys"]=["HIMMEL-9801"]; w["slug"]="-".join(["wordy"]*30)' "$WORK/c101.json"
gen98 "$WORK/c101.json" "$WORK/bc101" --manifest "$WORK/bc101/c101-fleet.json"; rc=$?
[ "$rc" = 0 ] && pass "9537 a: a slug too long for the bus is trimmed, not refused" || fail "9537 a: rc=$rc: $(cat "$WORK/g98.err")"
C101="$(find "$WORK/bc101" -name '*-N901-*.md' -print -quit 2>/dev/null)"; C101="$(basename "$C101" .md)"
[ -n "$C101" ] && [ "${#C101}" -le 120 ] && pass "9537 a: the trimmed name and its -RESUME form fit the bus limit (${#C101} + 8 of 128)" || fail "9537 a: name [$C101] is ${#C101} characters"
case "$C101" in HIMMEL-9801-N901-wordy-*wordy-2026-10-08) pass "9537 a: the key, label and date are intact and the slug ends on a whole word";; *) fail "9537 a: name [$C101] lost its key, label, date or cut a word";; esac
has "9537 a: the trim is printed" "$(cat "$WORK/g98.out")" "trimmed"
has "9537 a: the printed manifest add line names the trimmed doc" "$(cat "$WORK/g98.out")" "$C101.md"
has "9537 a: the launcher names the trimmed doc" "$(cat "$WORK/bc101/launch-N901.sh" 2>/dev/null)" "$C101.md"
has "9537 a: the branch is the one given" "$(cat "$WORK/bc101/$C101.md" 2>/dev/null)" "fix/himmel-9001-plain-fix"
mk98 'w["keys"]=["HIMMEL-9801"]; w["slug"]="s"*200' "$WORK/c102.json"
gen98 "$WORK/c102.json" "$WORK/bc102"; rc=$?
C102="$(basename "$(find "$WORK/bc102" -name '*-N901-*.md' -print -quit 2>/dev/null)" .md)"
[ "$rc" = 0 ] && [ "${#C102}" -eq 120 ] && pass "9537 b: a slug with no word boundary is cut to exactly the room left (120 characters)" || fail "9537 b: rc=$rc name [$C102]"
BUSMAX_GB="$(sed -n 's/^BUS_NAME_MAX = \([0-9]*\)$/\1/p' "$SUT")"
BUSMAX_STORE="$(sed -n 's/^export const SESSION_NAME = .*{0,\([0-9]*\)}\$\/;$/\1/p' "$HERE/../../../marketplace/plugins/himmel-bus/lib/store.mjs" | awk '{print $1+1}')"
[ -n "$BUSMAX_GB" ] && [ "$BUSMAX_GB" = "$BUSMAX_STORE" ] && pass "9537 d: BUS_NAME_MAX is the bus validator's limit ($BUSMAX_STORE)" || fail "9537 d: BUS_NAME_MAX [$BUSMAX_GB] != store.mjs [$BUSMAX_STORE]"
gen98 "$WORK/a98.json" "$WORK/bc104" --manifest "$WORK/bc104/c104-fleet.json"; rc=$?
C104="$WORK/bc104/HIMMEL-9801-N901-plain-fix-2026-10-08.md"
{ [ "$rc" = 0 ] && [ -f "$C104" ]; } && pass "9537 c: a short slug keeps its name byte for byte" || fail "9537 c: rc=$rc"
lacks "9537 c: a short slug prints no trim" "$(cat "$WORK/g98.out")" "trimmed"
has "9537 c: the printed manifest add line matches the doc name" "$(cat "$WORK/g98.out")" "$C104"
has "9537 c: the launcher names the same doc" "$(cat "$WORK/bc104/launch-N901.sh" 2>/dev/null)" "$C104"

OPUS98='w["keys"]=["HIMMEL-9801"]; w["model"]="claude-opus-5-5"; w["tier"]={"category":"design","reason":"multi-step design: x"}'
mk98 "$OPUS98; w[\"context_1m\"]=\"decision 844: the operator wants the 1M window on this ticket\"" "$WORK/d98.json"
gen98 "$WORK/d98.json" "$WORK/bd98"; rc=$?
D98="$WORK/bd98/HIMMEL-9801-N901-plain-fix-2026-10-08.md"
[ "$rc" = 0 ] && pass "9598 d: an opus worker with context_1m generates" || fail "9598 d: rc=$rc: $(cat "$WORK/g98.err")"
has "9598 d: the brief carries the Context line headed-arm-worker.sh greps" "$(cat "$D98" 2>/dev/null)" "> **Context:** 1m — operator-ruling: decision 844: the operator wants the 1M window on this ticket"
has "9598 d: the launcher exports WORKER_SESSION_CONTEXT=1m" "$(cat "$WORK/bd98/launch-N901.sh" 2>/dev/null)" "export WORKER_SESSION_CONTEXT=1m"
mkdir -p "$WORK/d98arm"; sed "s|^resume_cwd:.*|resume_cwd: $WORK|" "$D98" > "$WORK/d98arm/d98-copy.md"
rc=0; d98_out="$(WORKER_SESSION_CONTEXT=1m HEADED_ARM_WORKER_PREFLIGHT="$WORK/preflight.sh" WORKER_SESSION_REPO="$WORK" bash "$HERE/headed-arm-worker.sh" --dry-run --fleet "$(arm_manifest "$WORK/d98arm" "$WORK/d98arm/d98-copy.md")" --profile worker-impl d98-N901 "$WORK/d98arm/d98-copy.md" "$WORK/d98arm/signal" 9999999999 "$WORK/d98arm/log" claude-opus-5-5 2>&1)" || rc=$?
[ "$rc" = 0 ] && pass "9598 d: headed-arm-worker.sh accepts the generated 1m brief under WORKER_SESSION_CONTEXT=1m" || fail "9598 d: launcher refused rc=$rc: $d98_out"
mk98 "$OPUS98" "$WORK/d98n.json"
gen98 "$WORK/d98n.json" "$WORK/bd98n"
lacks "9598 d: an opus worker with no context_1m gets no Context line" "$(cat "$WORK/bd98n"/*-N901-plain-fix-2026-10-08.md 2>/dev/null)" "**Context:**"
lacks "9598 d: and its launcher exports no context override" "$(cat "$WORK/bd98n/launch-N901.sh" 2>/dev/null)" "WORKER_SESSION_CONTEXT"
d98bad() {
    mk98 "$1" "$WORK/d98b.json"
    gen98 "$WORK/d98b.json" "$WORK/bd98b"; rc=$?
    [ "$rc" = 1 ] && grep -qF -- "$2" "$WORK/g98.err" && pass "9598 d: context_1m with [$1] is refused: $2" || fail "9598 d: [$1] rc=$rc: $(cat "$WORK/g98.err")"
    rm -rf "$WORK/bd98b"
}
d98bad "$OPUS98; w[\"context_1m\"]=\"decision 844: 1M\"; w[\"ab_arm\"]=\"200k\"; w[\"profile\"]=\"worker-docs\"" "cannot both be set"
d98bad 'w["keys"]=["HIMMEL-9801"]; w["context_1m"]="decision 844: 1M"; w["lane"]="claudex"' "context_1m is native-lane only"
d98bad "$OPUS98; w[\"context_1m\"]=\"  \"" "context_1m must be a non-blank"

mk98 'w.pop("prior"); w["keys"]=["HIMMEL-9801"]; w["inherited"]={"pr":4242,"authors":["someone"],"mode":"resume"}' "$WORK/e98.json"
gen98 "$WORK/e98.json" "$WORK/be98"; rc=$?
E98="$WORK/be98/HIMMEL-9801-N901-plain-fix-2026-10-08.md"
[ "$rc" = 0 ] && pass "9598 e: a resume worker with no prior key generates" || fail "9598 e: rc=$rc: $(cat "$WORK/g98.err")"
has "9598 e: its Prior art line names the query that found nothing" "$(cat "$E98" 2>/dev/null)" "> **Prior art:** none found (a plain fix)"
HANDOVER_DIR="$WORK/handovers" bash "$HERE/brief-lint.sh" "$E98" 2>"$WORK/e98.lint"; rc=$?
[ "$rc" = 0 ] && pass "9598 e: that brief passes brief-lint.sh" || fail "9598 e: brief-lint rc=$rc: $(cat "$WORK/e98.lint")"
mk98 'w.pop("prior"); w["keys"]=["HIMMEL-9801"]; w["inherited"]={"pr":4242,"authors":["someone"],"mode":"takeover"}' "$WORK/e98t.json"
gen98 "$WORK/e98t.json" "$WORK/be98t"; rc=$?
[ "$rc" = 1 ] && pass "9598 e: a takeover with no prior key is still refused" || fail "9598 e: takeover rc=$rc"

mk98 'w["keys"]=["HIMMEL-9801"]; w.pop("writes")' "$WORK/f98.json"
gen98 "$WORK/f98.json" "$WORK/bf98"; rc=$?
[ "$rc" != 0 ] && has "9598 f: a brief with an empty Writes line is refused by the lint gen-briefs runs" "$(cat "$WORK/g98.err")" "brief-lint" || fail "9598 f: empty-Writes brief generated, rc=$rc"
[ ! -e "$WORK/bf98/launch-N901.sh" ] && ! ls "$WORK/bf98"/*.md >/dev/null 2>&1 && pass "9598 f: neither a launcher nor a brief is left for it" || fail "9598 f: files left in $WORK/bf98: $(ls "$WORK/bf98" 2>&1)"

cat > "$WORK/lintfail.py" <<'PYEOF'
import importlib.util, os, subprocess, sys
here, out = sys.argv[1], sys.argv[2]
sys.path.insert(0, here)
spec = importlib.util.spec_from_file_location('gen_briefs', os.path.join(here, 'gen-briefs.py'))
gb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gb)
bad = 0
for exc in (subprocess.TimeoutExpired('bash', 120), FileNotFoundError('bash')):
    doc = os.path.join(out, type(exc).__name__ + '.md')
    open(doc, 'w').write('x')
    def boom(*a, **k):
        raise exc
    gb.subprocess.run = boom
    try:
        gb.lint_brief(doc, {'label': 'N1'}, '/h')
    except SystemExit:
        pass
    except Exception as e:
        print('uncaught ' + type(e).__name__)
        bad += 1
    if os.path.exists(doc):
        print('brief left behind: ' + doc)
        bad += 1
sys.exit(1 if bad else 0)
PYEOF
mkdir -p "$WORK/lintfail"
lf="$(python3 -I "$WORK/lintfail.py" "$HERE" "$WORK/lintfail" 2>&1)"; rc=$?
[ "$rc" = 0 ] && pass "a brief-lint timeout or start failure leaves no brief behind" || fail "lint failure path: $lf"

mk98 'w["keys"]=["HIMMEL-9801"]; w["writes"]="scripts/x/ /etc/outside98.md "+sys.argv[4]' "$WORK/g98o.json" "$WORK/handovers/../esc98/y.md"
gen98 "$WORK/g98o.json" "$WORK/bg98o"; rc=$?
[ "$rc" = 0 ] && [ "$(grep '^> \*\*Writes:\*\* ' "$WORK/bg98o"/*-N901-plain-fix-2026-10-08.md 2>/dev/null)" = "> **Writes:** scripts/x/" ] && pass "9598 a: an absolute path outside the handover root, and one with .., stay off the Writes line" || fail "9598 a: outside paths rc=$rc, Writes [$(grep -h '^> \*\*Writes:\*\* ' "$WORK/bg98o"/*.md 2>/dev/null)]"

srmut lintref 'pass'
rc=0; o="$(BRIEF_LINT_JIRA_CLI="$WORK/no-such-cli.js" srrun lintref)" || rc=$?
{ [ "$rc" = 1 ] && case "$o" in *"brief-lint refuses"*) true ;; *) false ;; esac; } && pass "9598 f: a series writer brief lint refuses exits 1" || fail "9598 f: series lint refusal rc=$rc: $o"
[ -z "$(find "$WORK/sr-b-lintref" -type f \( -name '*.md' -o -name 'launch-*' -o -path '*/series/*' \) -print -quit 2>/dev/null)" ] && pass "9598 f: and leaves no brief, launcher, series ledger or lock behind" || fail "9598 f: left $(find "$WORK/sr-b-lintref" -type f)"

ltmk() { python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; w=l[0]; exec(sys.argv[3]); json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/lt-$1.json" "$2"; }
ltrun() { python3 "$SUT" "$WORK/lt-$1.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/lt-b-$1" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/lt-w-$1" --deadline 1791475000 2>&1; }
ltbrief() { cat "$WORK/lt-b-$1"/*-N901-*.md 2>/dev/null; }
LT_OK="$LT_FIXTURES/live-test-ok.json"

ltmk jira 'w["live_test"]="jira"; w["model"]="claude-opus-5-5"; w["tier"]={"category":"design","reason":"multi-step design: x"}'
o="$(LT_STUB_FILE="$LT_OK" ltrun jira)"; rc=$?
[ "$rc" = 0 ] && has "I10 a live_test jira worker gets the Live test line with HTEST and own=<its keys>" "$(ltbrief jira)" "> **Live test:** jira HTEST own=HIMMEL-9001 — every Jira write this session makes goes to HTEST; the jira CLI refuses any other project except this brief's own tickets. Create with --project HTEST." || fail "I10 live_test jira rc=$rc: $o"
lt_order="$(ltbrief jira | grep -e '^> \*\*Tier:\*\*' -e '^> \*\*Live test:\*\*' -e '^> \*\*Why' | cut -c1-14 | tr '\n' '|')"
[ "$lt_order" = '> **Tier:** op|> **Live test:|> **Why (read |' ] && pass "I10 the Live test line comes after the Tier line and before the Why" || fail "I10 line order: $lt_order"
ltmk jnone 'w["live_test"]="jira"'
o="$(ltrun jnone)"; rc=$?
{ [ "$rc" = 1 ] && [ -z "$(ltbrief jnone)" ]; } && has "I10 live_test jira with no valid test project dies naming jira.testProject" "$o" "himmelctl config set jira.testProject" || fail "I10 no test project rc=$rc: $o"
has "I10 the no-test-project death carries the verb's problem" "$o" "no JIRA_TEST_PROJECT is set"
ltmk jwork 'w["live_test"]="jira"'
o="$(LT_STUB_FILE="$LT_FIXTURES/live-test-work.json" ltrun jwork)"; rc=$?
[ "$rc" = 1 ] && has "I10 live_test jira with a work project configured dies with the verb's problem" "$o" "HIMMEL is a work project" || fail "I10 work project rc=$rc: $o"
for v in '"yes"' 'True' '{"none":""}' '{"none":"a\nb"}' '{"jira":"x"}'; do
    ltmk unk 'w["live_test"]='"$v"
    rm -rf "$WORK/lt-b-unk"; o="$(LT_STUB_FILE="$LT_OK" ltrun unk)"; rc=$?
    { [ "$rc" = 1 ] && [ -z "$(ltbrief unk)" ]; } && has "I10 an unknown live_test value $v dies" "$o" "live_test" || fail "I10 unknown live_test $v rc=$rc: $o"
done
ltmk lnone 'w["live_test"]={"none":"reads Jira, writes nothing"}; w["scope"]+=" then create throwaway test tickets in HTEST"'
o="$(LT_STUB_FILE="$LT_OK" ltrun lnone)"; rc=$?
[ "$rc" = 0 ] && has "I10 a none override prints the Live test none line with its reason" "$(ltbrief lnone)" "> **Live test:** none — reads Jira, writes nothing" || fail "I10 none override rc=$rc: $o"
has "I10 a worker with live_test none is not scanned by the tripwire" "$(ltbrief lnone)" "throwaway test tickets in HTEST"
n=0
for f in 'w["scope"]+=" then create THROWAWAY test tickets"' 'w["desc"]+=" against Live JIRA"' 'w["why"]+=" the throwaway ticket stays"' 'w["extra"]="run jira Transition on it"' 'w["tier"]={"category":"design","reason":"a jira comment probe"}; w["model"]="claude-opus-5-5"'; do
    n=$((n + 1)); ltmk trip$n "$f"
    o="$(LT_STUB_FILE="$LT_OK" ltrun trip$n)"; rc=$?
    { [ "$rc" = 1 ] && [ -z "$(ltbrief trip$n)" ] && case "$o" in *'live_test: "jira"'*'live_test: {"none": "<reason>"}'*) true ;; *) false ;; esac; } \
        && pass "I10 tripwire: an unmarked worker matching phrase row $n dies and asks for live_test" || fail "I10 tripwire row $n rc=$rc: $o"
done
ltmk tripkey 'w["prior"]+=" Fixture tickets live in HTEST-3."'
o="$(LT_STUB_FILE="$LT_OK" ltrun tripkey)"; rc=$?
[ "$rc" = 1 ] && has "I10 tripwire: an unmarked worker naming the configured test key dies naming it" "$o" "HTEST" || fail "I10 tripwire key rc=$rc: $o"
printf '{"context": false, "own_keys": [], "test_project": "TEST", "problem": null, "jira_configured": true}\n' > "$WORK/lt-key-test.json"
ltmk keyword 'w["scope"]+=" and run the tests; TESTS and TESTING stay green"'
o="$(LT_STUB_FILE="$WORK/lt-key-test.json" ltrun keyword)"; rc=$?
[ "$rc" = 0 ] && pass "I10 tripwire: test project key TEST does not match the words tests, TESTS or TESTING" || fail "I10 key TEST vs tests rc=$rc: $o"
ltmk keyhit 'w["scope"]+=" and close TEST-4"'
o="$(LT_STUB_FILE="$WORK/lt-key-test.json" ltrun keyhit)"; rc=$?
[ "$rc" = 1 ] && pass "I10 tripwire: test project key TEST matches TEST-4" || fail "I10 key TEST-4 rc=$rc: $o"
ltmk vfj 'w["live_test"]="jira"'
o="$(LT_STUB_RC=1 ltrun vfj)"; rc=$?
{ [ "$rc" = 1 ] && [ -z "$(ltbrief vfj)" ]; } && has "I10 the verb failing dies like CORE-CHECK-FAILED for a live_test jira worker" "$o" "CORE-CHECK-FAILED jira live-test" || fail "I10 verb failure (jira worker) rc=$rc: $o"
ltmk vfu ''
o="$(LT_STUB_RC=1 ltrun vfu)"; rc=$?
{ [ "$rc" = 1 ] && [ -z "$(ltbrief vfu)" ]; } && has "I10 the verb failing dies like CORE-CHECK-FAILED for an unmarked worker (the key scan never skips)" "$o" "CORE-CHECK-FAILED jira live-test" || fail "I10 verb failure (unmarked) rc=$rc: $o"
printf 'not json\n' > "$WORK/lt-junk.json"
ltmk vjunk ''
o="$(LT_STUB_FILE="$WORK/lt-junk.json" ltrun vjunk)"; rc=$?
[ "$rc" = 1 ] && has "I10 a verb answer that does not parse dies like CORE-CHECK-FAILED" "$o" "CORE-CHECK-FAILED jira live-test" || fail "I10 unparseable verb rc=$rc: $o"
printf '{}\n' > "$WORK/lt-empty.json"
ltmk vempty ''
o="$(LT_STUB_FILE="$WORK/lt-empty.json" ltrun vempty)"; rc=$?
[ "$rc" = 1 ] && has "I10 a verb answer with no test_project field dies like CORE-CHECK-FAILED" "$o" "no test_project field" || fail "I10 empty verb object rc=$rc: $o"
lacks "I10 control: an unmarked worker with no phrase generates with no Live test line" "$b1" "**Live test:**"
# shellcheck disable=SC2016  # python source in single quotes
lt16="$(python3 -I -c '
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("gen_briefs", os.path.join(sys.argv[1], "gen-briefs.py"))
gb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gb)
rows = [l.rstrip("\n").split("\t") for l in open(sys.argv[2], encoding="utf-8") if l.strip("\n")]
bad = [r for r in rows if ("accept" if gb.own_keys_ok(r[0]) else "refuse") != r[1]]
print("%d rows, %d wrong %r" % (len(rows), len(bad), bad))
sys.exit(1 if bad or len(rows) < 10 else 0)' "$HERE" "$LT_FIXTURES/own-keys.tsv" 2>&1)"; rc=$?
[ "$rc" = 0 ] && pass "I16 the own= check accepts and refuses every own-keys.tsv row like parseOwnKeys ($lt16)" || fail "I16 own_keys_ok vs own-keys.tsv: $lt16"
ltmk x1 'w["keys"]=["X-1"]; w["live_test"]="jira"'
o="$(LT_STUB_FILE="$LT_OK" ltrun x1)"; rc=$?
{ [ "$rc" = 1 ] && [ -z "$(ltbrief x1)" ]; } && has "I16 X-1 passes the workers.json key check but dies at the own= check" "$o" "own=X-1" || fail "I16 X-1 rc=$rc: $o"
ltmk two 'w["keys"]=["HIMMEL-1","LUNA-22"]; w["live_test"]="jira"'
o="$(LT_STUB_FILE="$LT_OK" ltrun two)"; rc=$?
[ "$rc" = 0 ] && has "I16 HIMMEL-1,LUNA-22 passes the own= check onto the line" "$(ltbrief two)" "> **Live test:** jira HTEST own=HIMMEL-1,LUNA-22 — " || fail "I16 two keys rc=$rc: $o"

S8_READTOK=ghp_READTOKEN0123456789
mkdir -p "$WORK/s8root" "$WORK/s8tt" "$WORK/s8bin"
printf 'himmel_github_token_vm2=%s\n' "$S8_READTOK" > "$WORK/s8root/.env"
ln -s "$HERE/fixtures/gh-two-token-stub.sh" "$WORK/s8tt/gh"
S8LOG="$WORK/s8.log"
cat > "$WORK/s8bin/gh-fixture" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${GH_READ_QUIET:-unset}" > "$S8_QUIET_FILE"
case "$1 $2" in
    "pr view") printf 'Remaining: S5 stays open\n' ;;
    "pr list") printf '[{"number":7,"title":"t","headRefName":"b","files":[],"isCrossRepository":false}]\n' ;;
esac
EOF
chmod +x "$WORK/s8bin/gh-fixture"
cat > "$WORK/s8reads.py" <<'EOF'
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("gen_briefs", os.path.join(sys.argv[1], "gen-briefs.py"))
gb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gb)
rem = gb.pr_remaining("9", sys.argv[2], ("KEY-1",))
opn = gb.read_open_prs(sys.argv[2])
print("REM=%r OPEN=%s" % (rem, "none" if opn is None else len(opn)))
EOF
S8ENV=(env -u GEN_BRIEFS_GH_CMD -u GH_TOKEN -u GITHUB_TOKEN -u himmel_github_token_vm2 -u CREDENTIALS_DIRECTORY -u GH_READ_NO_MAIN_FALLBACK
    GH_READ_ENV_ROOT="$WORK/s8root" PATH="$WORK/s8tt:$PATH" GH_STUB_READ_TOKEN="$S8_READTOK" GHLOG="$S8LOG" HIMMEL_SECRETS_KEYRING=off
    GH_STUB_DELEGATE="$WORK/s8bin/gh-fixture" S8_QUIET_FILE="$WORK/s8quiet")
s8cnt() { grep -c -E -- "$1" "$S8LOG" || true; }
: > "$S8LOG"
s8o="$("${S8ENV[@]}" GH_STUB_MAINFAIL=rate python3 -I "$WORK/s8reads.py" "$HERE" "$REPO" 2>&1)"
has "S8b pr_remaining and read_open_prs both answer under a spent main token" "$s8o" "REM='S5 stays open' OPEN=1"
[ "$(s8cnt '^tok=read argv=pr view 9 ')" = 1 ] && pass "S8b the body read rides the read token" || fail "S8b body read not on the read token: $(cat "$S8LOG")"
[ "$(s8cnt '^tok=read argv=pr list --state open --limit 200 ')" = 1 ] && pass "S8b the open-PR read rides the read token" || fail "S8b open-PR read not on the read token: $(cat "$S8LOG")"
[ "$(s8cnt '^tok=main')" = 0 ] && pass "S8b no read rides the main token" || fail "S8b a read rode the main token: $(cat "$S8LOG")"
[ "$(cat "$WORK/s8quiet" 2>/dev/null)" = 1 ] && pass "S8b the gh child runs with GH_READ_QUIET=1" || fail "S8b GH_READ_QUIET not set on the gh child: $(cat "$WORK/s8quiet" 2>/dev/null)"
: > "$S8LOG"; rm -f "$WORK/s8quiet"
s8o="$("${S8ENV[@]}" GH_STUB_MAINFAIL=rate GEN_BRIEFS_GH_CMD="$WORK/s8bin/gh-fixture" python3 -I "$WORK/s8reads.py" "$HERE" "$REPO" 2>&1)"
has "S8b control: GEN_BRIEFS_GH_CMD set still wins and answers" "$s8o" "REM='S5 stays open' OPEN=1"
[ ! -s "$S8LOG" ] && pass "S8b control: GEN_BRIEFS_GH_CMD set leaves the two-token stub uncalled" || fail "S8b control: the stub was called: $(cat "$S8LOG")"
[ "$(cat "$WORK/s8quiet" 2>/dev/null)" = 1 ] && pass "S8b control: GEN_BRIEFS_GH_CMD set runs its gh child with GH_READ_QUIET=1" || fail "S8b control: GH_READ_QUIET not set: $(cat "$WORK/s8quiet" 2>/dev/null)"
mkdir -p "$WORK/s8 sp/scripts/handover/chief-kit" "$WORK/s8 sp/scripts/lib"
cp "$HERE/gen-briefs.py" "$HERE/salus_marked.py" "$HERE/holds.py" "$HERE/proof_staging.py" "$HERE/minerva_siblings.py" "$HERE/platform-dropped.re" "$WORK/s8 sp/scripts/handover/chief-kit/"
cp "$HERE/../../lib/gh-read.sh" "$HERE/../../lib/timeout-bin.sh" "$HERE/../../lib/load-dotenv.sh" "$HERE/../../lib/env_alias.py" "$HERE/../../lib/pr_remainder.py" "$WORK/s8 sp/scripts/lib/"
: > "$S8LOG"
s8o="$("${S8ENV[@]}" GH_STUB_MAINFAIL=rate python3 -I "$WORK/s8reads.py" "$WORK/s8 sp/scripts/handover/chief-kit" "$REPO" 2>&1)"
has "S8b a checkout path with a space still runs the default helper" "$s8o" "REM='S5 stays open' OPEN=1"
[ "$(s8cnt '^tok=read ')" = 2 ] && pass "S8b the spaced-path run rides the read token" || fail "S8b spaced-path reads: $(cat "$S8LOG")"
mkdir -p "$WORK/s8emptyroot"
: > "$WORK/s8emptyroot/.env"
: > "$S8LOG"
s8o="$("${S8ENV[@]}" GH_READ_ENV_ROOT="$WORK/s8emptyroot" GH_STUB_MAINFAIL= python3 -I "$WORK/s8reads.py" "$HERE" "$REPO" 2>&1)"
has "S8b control, no read token: both reads still answer" "$s8o" "REM='S5 stays open' OPEN=1"
[ "$(s8cnt '^tok=main argv=pr view 9 ')" = 1 ] && pass "S8b control, no read token: the body read logs tok=main" || fail "S8b control: body read not on main: $(cat "$S8LOG")"
[ "$(s8cnt '^tok=main argv=pr list --state open --limit 200 ')" = 1 ] && pass "S8b control, no read token: the open-PR read logs tok=main" || fail "S8b control: open-PR read not on main: $(cat "$S8LOG")"
[ "$(s8cnt '^tok=read')" = 0 ] && pass "S8b control, no read token: no read rides the read token" || fail "S8b control: a read rode the read token: $(cat "$S8LOG")"

PF_ROOT="$WORK/handovers"; mkdir -p "$PF_ROOT/specs/audits"
PF_EV="$PF_ROOT/specs/audits/HIMMEL-1-proof.md"
PF_KEYS="HIMMEL-1"
cg_mirror HIMMEL-1 Task Medium '[]'
cg_mirror HIMMEL-9801 Task Medium '["core"]'
cat > "$CG/pf-base.json" <<PFEOF
{"kind":"proof","label":"N941","keys":["HIMMEL-1"],"slug":"cg","branch":"feat/himmel-9400-cg","title":"prove the thing","desc":"d","why":"w","prior":"HIMMEL-9000 (the earlier fix). Source: \`git log -3 -- scripts/x\`.","writes":"$PF_EV","scope":"read only, the evidence goes in the bucket","scope_short":"proof","extra":"post the verdict with jira comment"}
PFEOF
pfmk() {
    python3 -I -c 'import json,sys; w=json.load(open(sys.argv[1])); R=sys.argv[4]; exec(sys.argv[3]); json.dump([w],open(sys.argv[2],"w"))' "$CG/pf-base.json" "$CG/$1.json" "$2" "$PF_ROOT"
}
pf_lines() { if [ -f "$WORK/$1" ]; then wc -l < "$WORK/$1" | tr -d ' '; else echo 0; fi; }
pf_contract() { awk '/^> \*\*Contract:\*\*/{f=1} f&&!/^> /{exit} f' "$1"; }
pf_head() { awk '/^> \*\*You are/{f=1} /^> \*\*Why/{exit} f' "$1"; }

pfmk p1 'pass'
o="$(cgrun p1)"; rc=$?
PB="$(cg_brief p1)"
[ "$rc" = 0 ] && [ -f "$PB" ] && pass "P1 a kind proof entry with bucket-only Writes generates (rc 0)" || fail "P1 proof entry rc=$rc: $o"
PBT="$(cat "$PB" 2>/dev/null)"
if printf '%s\n' "$PBT" | grep -qE '^requirements-sha256 HIMMEL-1=[0-9a-f]{64}$'; then pass "P1 generated proof freezes original requirement identity"; else fail "P1 generated proof has no original requirement binding"; fi
has "P1 the brief carries the Proof leg line" "$PBT" "> **Proof leg:** HIMMEL-1"
has "P1 the brief carries Completes ticket: no" "$PBT" "> **Completes ticket:** no"
has "P1 the brief carries the literal Contract header" "$PBT" "> **Contract:**"
has "P1 no live_test key renders the proof default Live test line" "$PBT" "> **Live test:** none — proof leg: one verdict comment on its own key"
lacks "P1 the brief carries no Leg kind line" "$PBT" "> **Leg kind:**"
PC="$(pf_contract "$PB")"
has "P1 the Contract fetches and fast-forwards" "$PC" 'git merge --ff-only origin/main'
has "P1 the Contract records main= and station=" "$PC" 'main=<'
has "P1 the Contract records station=" "$PC" 'station=<'
# shellcheck disable=SC2016  # the backticks are literal text in the brief
has "P1 the Contract allows VERDICT CLOSE only when every row is MET" "$PC" '`VERDICT CLOSE` only when every row is MET'
has "P1 the Contract makes a guard denial OWED" "$PC" 'a guard denial, tool error, usage error or skipped row is OWED'
has "P1 the Contract names the PROOF VERDICT comment line" "$PC" 'PROOF VERDICT'
has "P1 the Contract carries the extra text" "$PC" 'post the verdict with jira comment'
has "P1 the Contract pastes the status read" "$PC" 'status --porcelain'
has "P1 the Contract pastes the unpushed-commits read" "$PC" 'log --oneline origin/main..HEAD'
has "P1 the Contract pastes the PR-list read" "$PC" 'gh pr list --head'
PSC="$(grep '^> \*\*Scope / do not:\*\*' "$PB" 2>/dev/null)"
has "P1 the Scope line's your Writes names only the evidence path" "$PSC" "your Writes: $PF_EV."
# shellcheck disable=SC2016  # the backticks are literal text in the brief
PSC_TAIL='. No settings, CI workflows, SKIP_CR, --no-verify, bisect or old-commit checkout; READ ONLY `scripts/hooks/lib/` and anything in `scripts/ci/ci-trust-paths.txt`. Remove any fixture you create under the real HOME before you wrap.'
case "$PSC" in
    "> **Scope / do not:** your Writes: $PF_EV. No repo edit, commit, push, PR or merge; a write outside Writes is a FINDING to the chief, never a claim. Other live workers and their files: "*"$PSC_TAIL") pass "P1 the Scope line opens and closes with the fixed proof text, nothing added around it" ;;
    *) fail "P1 the Scope line differs from the fixed proof text: $PSC" ;;
esac
has "P1 the Scope line says a stray write is a FINDING" "$PSC" 'a FINDING to the chief, never a claim'
# shellcheck disable=SC2034  # POV and PHD are read through eval in the loop below
POV="$(grep '^> \*\*Overlaps:\*\*' "$PB" 2>/dev/null)"
# shellcheck disable=SC2034
PHD="$(pf_head "$PB")"
for blk in PC PSC POV PHD; do
    eval "bt=\${$blk}"
    [ -n "$bt" ] && pass "P1 the $blk block was cut out of the brief (the absence rows are not vacuous)" || fail "P1 the $blk block is empty"
    bl="$(printf '%s' "$bt" | tr '[:upper:]' '[:lower:]')"
    lacks "P1 $blk carries no merge-on-green" "$bt" "merge-on-green"
    lacks "P1 $blk carries no worker-pr-open" "$bt" "worker-pr-open"
    lacks "P1 $blk carries no outside-writes" "$bt" "outside-writes"
    lacks "P1 $blk carries no merge forward (any case)" "$bl" "merge forward"
    lacks "P1 $blk carries no READY" "$bt" "READY"
done

ln -s "$REPO" "$PF_ROOT/lnk"
pf_refuse() {
    local name="$1" wl rl o rc
    pfmk "$name" "w['writes']=$2"
    wl="$(pf_lines wt.log)"; rl="$(pf_lines route.log)"
    o="$(cgrun "$name")"; rc=$?
    case "$o" in *"worker N941: a proof brief writes only .md files in a specs/audits/ directory under $PF_ROOT; its Writes name $3") ok=1 ;; *) ok=0 ;; esac
    [ "$rc" = 1 ] && [ "$ok" = 1 ] && pass "P2 $name: refused, naming $3" || fail "P2 $name: rc=$rc out=$o"
    [ -z "$(find "$CG/b-$name" -type f -print -quit 2>/dev/null)" ] && pass "P2 $name: no brief, launcher or ledger written" || fail "P2 $name: left $(find "$CG/b-$name" -type f)"
    [ "$(pf_lines wt.log)" = "$wl" ] && [ "$(pf_lines route.log)" = "$rl" ] && pass "P2 $name: no worktree call and no round-status call" || fail "P2 $name: a seam was called"
}
pf_refuse p2rel "'scripts/x.sh'" 'scripts/x.sh'
pf_refuse p2abs "'/srv/elsewhere/repo/scripts/x.sh'" '/srv/elsewhere/repo/scripts/x.sh'
pf_refuse p2none "'none named'" 'none named'
pf_refuse p2mix "R+'/specs/audits/a.md docs/y.md'" 'docs/y.md'
pf_refuse p2drop "R+'/specs/audits/a.md /abs/outside/x.sh'" '/abs/outside/x.sh'
pf_refuse p2link "R+'/lnk/specs/audits/x.md'" "$PF_ROOT/lnk/specs/audits/x.md"
pf_refuse p2dots "R+'/../himmel/specs/audits/x.md'" "$PF_ROOT/../himmel/specs/audits/x.md"
pf_refuse p2json "R+'/specs/audits/x.json'" "$PF_ROOT/specs/audits/x.json"
pf_refuse p2key "R+'/specs/HIMMEL-1/proof.md'" "$PF_ROOT/specs/HIMMEL-1/proof.md"
pf_refuse p2design "R+'/specs/designs/HIMMEL-1-proof.md'" "$PF_ROOT/specs/designs/HIMMEL-1-proof.md"
pf_refuse p2slash "R+'/specs/audits/x.md/'" "$PF_ROOT/specs/audits/x.md/"
pf_refuse p2glob "R+'/specs/audits/x.md*'" "$PF_ROOT/specs/audits/x.md*"
mkdir -p "$PF_ROOT/symroot/specs" "$PF_ROOT/specs/designs"
ln -s "$PF_ROOT/specs/designs" "$PF_ROOT/symroot/specs/audits"
pf_refuse p2sym "R+'/symroot/specs/audits/x.md'" "$PF_ROOT/symroot/specs/audits/x.md"
pfmk p2empty "w['writes']='()'"
o="$(cgrun p2empty)"; rc=$?
{ [ "$rc" = 1 ] && has "P2 a Writes with no token names no evidence file" "$o" "worker N941: a proof brief names no evidence file"; } || fail "P2 empty Writes rc=$rc: $o"

pf_key() {
    pfmk "$1" "$2"
    o="$(cgrun "$1")"; rc=$?
    [ "$rc" = 1 ] && has "P3 kind proof refuses $3" "$o" "worker N941: kind proof refuses $3 (a proof leg opens no PR and writes no repo file)" || fail "P3 $3 rc=$rc: $o"
}
pf_key p3grants "w['grants']=[{'text':'t','paths':['scripts/x.sh']}]" grants
pf_key p3inh "w['inherited']={'pr':1,'authors':['a'],'mode':'resume'}" inherited
pf_key p3series "w['series']=['N942']" series
pf_key p3hook "w['hook']=True" hook
pfmk p3yes "w['scope']='read only. completes-ticket: yes'"
o="$(cgrun p3yes)"; rc=$?
[ "$rc" = 1 ] && has "P3 a completes-ticket: yes scope is refused with the chief-validates text" "$o" "worker N941: a proof brief never completes its ticket; the chief validates and closes fully proven work" || fail "P3 completes yes rc=$rc: $o"

pfmk p4proof "w['keys']=['HIMMEL-9801']"
pfmk p4plain "w['keys']=['HIMMEL-9801']; del w['kind']; w['completes']='no'; w['commit']='docs(x): [HIMMEL-9801] f'; w['live_test']={'none':'x'}"
o1="$(cgrun p4proof)"; rc1=$?; o2="$(cgrun p4plain)"; rc2=$?
{ [ "$rc1" = 0 ] && [ "$rc2" = 0 ]; } && pass "P4 the proof entry and the same entry without a kind both generate under a core key" || fail "P4 rc=$rc1/$rc2: $o1 $o2"
same="$(python3 -I -c 'import json,sys; a,b=(json.load(open(f))[0] for f in sys.argv[1:3]); print(all(a.get(k,"native" if k=="lane" else None)==b.get(k,"native" if k=="lane" else None) for k in ("model","profile","lane")), a["profile"])' "$CG/p4proof.json.out" "$CG/p4plain.json.out" 2>&1)"
[ "$same" = "True worker-docs" ] && pass "P4 the same model, profile and lane (worker-docs)" || fail "P4 model/profile/lane differ: $same"
cl1="$(grep '^> \*\*Core gate:\*\*' "$(cg_brief p4proof)" 2>/dev/null)"; cl2="$(grep '^> \*\*Core gate:\*\*' "$(cg_brief p4plain)" 2>/dev/null)"
{ [ -n "$cl1" ] && [ "$cl1" = "$cl2" ]; } && pass "P4 the same Core gate line with and without the kind" || fail "P4 Core gate lines: [$cl1] vs [$cl2]"
[ "$(lk_lines "$(cg_brief p4plain)")" = "$LK_DESIGN" ] && [ -z "$(lk_lines "$(cg_brief p4proof)")" ] && pass "P4 only the entry without the kind carries the design Leg kind line" || fail "P4 Leg kind: proof [$(lk_lines "$(cg_brief p4proof)")] plain [$(lk_lines "$(cg_brief p4plain)")]"

MS_ROOT="$WORK/handovers"; MS_DIR="$WS/designs"; MS_PLANS="$WS/plans"
ms_expect() {
    local n
    printf '%s\n%s\n%s\n' "$1/$2.estimate.json" "$1/$2.html" "$3/$2.md"
    for n in 1 2 3 4 5 6; do printf '%s\n%s\n' "$1/$2.md.critic-spec-r$n.md" "$1/$2.md.critic-plan-r$n.md"; done
}
ms_workers() {
    local ks="" k ka; IFS=, read -r -a ka <<< "$2"
    for k in "${ka[@]}"; do ks="$ks\"$k\","; done
    cat > "$CG/$1.json" <<MSEOF
[{"label":"N941","completes":"yes","keys":[${ks%,}],"slug":"cg","branch":"feat/himmel-9400-cg","title":"a core design","desc":"d","why":"w","prior":"HIMMEL-9000 (the earlier fix). Source: \`git log -3 -- scripts/x\`.","writes":"$3","scope":"design the thing","scope_short":"x","commit":"docs(x): [${2%%,*}] f"}]
MSEOF
}
ms_gen() { ms_workers "$1" "$2" "$3"; cgo="$(cgrun "$1")"; rc=$?; }
ms_has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
ms_line() { grep -m1 '^> \*\*Writes:\*\* ' "$1" 2>/dev/null; }
ms_added() { ms_line "$1" | sed 's/^> \*\*Writes:\*\* //' | tr ' ' '\n' | grep -vxF -- "$2"; }
ms_next() { sed -n '/^> \*\*Writes:\*\* /{n;p;}' "$1" 2>/dev/null; }
cat > "$WORK/ms_check.py" <<'MSPY'
import importlib.util, os, re, sys
mode, here, rest = sys.argv[1], sys.argv[2], sys.argv[3:]
sys.path.insert(0, here)
lines = [l.strip() for l in sys.stdin.read().splitlines() if l.strip()]
if mode == 'r4':
    key, specdir, plansdir, root = rest
    spec = importlib.util.spec_from_file_location('gen_briefs', os.path.join(here, 'gen-briefs.py'))
    gb = importlib.util.module_from_spec(spec); spec.loader.exec_module(gb)
    root = os.path.realpath(root)
    bad = [p for p in lines if not (os.path.isabs(p) and os.path.commonpath((root, os.path.realpath(p))) == root
                                    and os.path.dirname(p) in (specdir, plansdir) and gb.spec_key(p) == key)]
    print('checked=%d bad=%s' % (len(lines), ' '.join(bad))); sys.exit(1 if bad or not lines else 0)
if mode == 'r5':
    import holds
    got = set(p for k, p in holds.parse_text(open(rest[0]).read()) if k == 'file')
    miss = [p for p in lines if p not in got]
    print('parsed=%d missing=%s' % (len(lines) - len(miss), ' '.join(miss))); sys.exit(1 if miss or not lines else 0)
if mode == 'r5ctl':
    import holds
    got = [p for k, p in holds.parse_text('> **Writes:** ' + rest[0])]
    print('paths=%s' % ' '.join(got)); sys.exit(0 if got and rest[0] not in got else 1)
if mode == 'r6':
    import minerva_siblings as m
    cap = int(re.search(r'CRITIC_ROUND_CAP = (\d+)', open(rest[0]).read()).group(1))
    print('cap=%d rounds=%d' % (cap, m.ROUNDS)); sys.exit(0 if m.ROUNDS >= cap + 1 else 1)
if mode == 'r8':
    series = re.compile(re.search(r'const SERIES = /(.*)/;', open(rest[0]).read()).group(1))
    name = rest[1]
    ret = [os.path.basename(p) for p in lines if '.critic-' in os.path.basename(p)]
    bad = [n for n in ret if not (n.startswith(name) and series.match(n[len(name):]))]
    print('returns=%d bad=%s' % (len(ret), ' '.join(bad))); sys.exit(1 if bad or not ret else 0)
if mode == 'r10':
    ts, spec = rest
    problems = []
    if '["design", "designs", "spec"]' not in open(ts).read():
        problems.append('chief-route.ts lost the design folder list')
    page = [p for p in lines if p.endswith('.html')]
    plan = [p for p in lines if os.path.dirname(p).endswith('/plans')]
    if len(page) != 1 or page[0][:-len('.html')] + '.md' != spec:
        problems.append('the page does not map to the spec')
    if len(plan) != 1 or os.path.join(os.path.dirname(os.path.dirname(plan[0])), os.path.basename(os.path.dirname(spec)), os.path.basename(plan[0])) != spec:
        problems.append('the plan does not map to the spec')
    print('problems=' + '; '.join(problems)); sys.exit(1 if problems else 0)
sys.exit(2)
MSPY
msck() { python3 -I "$WORK/ms_check.py" "$@" 2>&1; }

MS_K=HIMMEL-9461; MS_SPEC="$MS_DIR/$MS_K-x.md"
cg_mirror $MS_K Task Medium '["core"]'
ms_gen ms1 $MS_K "$MS_SPEC"
MS1="$(cg_brief ms1)"
ms_want="$(ms_expect "$MS_DIR" "$MS_K-x" "$MS_PLANS" | tr '\n' ' ')"
{ [ "$rc" = 0 ] && [ "$(ms_line "$MS1")" = "> **Writes:** $MS_SPEC ${ms_want% }" ]; } && pass "R1 a design entry's Writes names its spec and the 15 minerva siblings, in order" || fail "R1 rc=$rc Writes=[$(ms_line "$MS1")] out=$cgo"
lacks "R1 control: no path of another stem" "$(ms_line "$MS1")" "$MS_K-y"
lacks "R1 control: no r7 return" "$(ms_line "$MS1")" "-r7."

cg_mirror HIMMEL-9462 Task Medium '[]'; cg_workers ms2build HIMMEL-9462 "scripts/x.sh" ''; cgrun ms2build >/dev/null
cg_mirror HIMMEL-9463 Task Medium '["core"]'; ms_gen ms2audit HIMMEL-9463 "$MS_ROOT/specs/audits/HIMMEL-9463-a.md"; rc2a=$rc
cg_mirror HIMMEL-9464 Task Medium '["core"]'; ms_gen ms2key HIMMEL-9464 "$WS/HIMMEL-9464/x-spec.md"; rc2k=$rc
ms2_ok=1
for b in "$(cg_brief ms2build)" "$(cg_brief ms2audit)" "$(cg_brief ms2key)" "$PB" "$RMD" "$NWB"; do
    [ -f "$b" ] || { ms2_ok=0; continue; }
    case "$(cat "$b")" in *".estimate.json"*|*"> **Minerva files:**"*) ms2_ok=0 ;; esac
done
{ [ "$rc2a" = 0 ] && [ "$rc2k" = 0 ] && [ "$ms2_ok" = 1 ]; } && pass "R2 no sibling and no Minerva files line for a build, proof, audit-only design, specs/<KEY>/ design, rm or none-named brief" || fail "R2 rc=$rc2a/$rc2k ok=$ms2_ok"

MS3K=HIMMEL-9465; MS3="$MS_DIR/$MS3K-x"
cg_mirror $MS3K Task Medium '["core"]'
ms_gen ms3bare $MS3K "$MS3.md $MS3.estimate.json $MS3.html"
B3="$(cg_brief ms3bare)"
{ [ "$rc" = 0 ] && ms_has "$(cat "$B3" 2>/dev/null)" "> **Core gate:** $MS3K bypass=design" && [ "$(lk_lines "$B3")" = "$LK_DESIGN" ]; } && pass "R3 a bare estimate and page beside the spec: rc 0, bypass=design, design Leg kind line" || fail "R3 bare rc=$rc: $cgo"
ms_gen ms3tick $MS3K "\`$MS3.md\` \`$MS3.estimate.json\` \`$MS3.html\`"
B3T="$(cg_brief ms3tick)"
{ [ "$rc" = 0 ] && ms_has "$(cat "$B3T" 2>/dev/null)" "> **Core gate:** $MS3K bypass=design" && [ "$(lk_lines "$B3T")" = "$LK_DESIGN" ]; } && pass "R3 the same names in backticks: rc 0, bypass=design, design Leg kind line" || fail "R3 backticks rc=$rc: $cgo"
for b in "$B3" "$B3T"; do
    r3n="$(ms_line "$b" | sed 's/^> \*\*Writes:\*\* //' | tr ' ' '\n' | grep -c .)"
    r3d="$(ms_line "$b" | sed 's/^> \*\*Writes:\*\* //' | tr ' ' '\n' | sort | uniq -d)"
    { [ "$r3n" = 16 ] && [ -z "$r3d" ]; } && pass "R3 a sibling the ticket names is on the Writes line once (16 distinct paths)" || fail "R3 Writes line has a duplicate or the wrong count ($r3n paths, repeated [$r3d]): $(ms_line "$b")"
done
mkdir -p "$WORK/outside-ms/specs/designs"; : > "$WORK/outside-ms/real.json"
ln -s "$WORK/outside-ms" "$MS_ROOT/lnk-ms"; ln -s "$WORK/outside-ms/real.json" "$MS_DIR/$MS3K-sym.estimate.json"
ms3_refused() {
    ms_gen "$1" $MS3K "$2"
    { [ "$rc" = 1 ] && [ -z "$(cg_brief "$1")" ] && ms_has "$cgo" "$MS3K is core"; } && pass "R3 control: $3 is refused as before" || fail "R3 control $3 rc=$rc: $cgo"
}
ms3_refused ms3data "$MS3.md $MS_DIR/$MS3K-data.json" "a non-sibling .json beside the spec"
ms3_refused ms3list "$MS_DIR/ ($MS3K-x.md, $MS3K-x.estimate.json)" "the absolute dir/ (a, b) list form"
ms3_refused ms3out "$WORK/outside-ms/specs/designs/$MS3K-x.md $WORK/outside-ms/specs/designs/$MS3K-x.estimate.json" "a spec and estimate outside the handover root"
ms3_refused ms3lnk "$MS_ROOT/lnk-ms/specs/designs/$MS3K-x.md $MS_ROOT/lnk-ms/specs/designs/$MS3K-x.estimate.json" "a spec and estimate reached through a symlink out of the root"
ms3_refused ms3sym "$MS_DIR/$MS3K-sym.md $MS_DIR/$MS3K-sym.estimate.json" "an estimate that is a symlink to a file outside the root"
cg_mirror HIMMEL-9469 Task Medium '["core"]'
ms_gen ms3flip HIMMEL-9469 "docs/foo.md; grep scripts/ (x.sh, y.sh) -n"
{ [ "$rc" = 1 ] && [ -z "$(cg_brief ms3flip)" ] && ms_has "$cgo" "HIMMEL-9469 is core"; } && pass "R3 control: a Writes text whose read-only strip leaves build paths stays a build leg, refused as core" || fail "R3 control read-only strip rc=$rc: $cgo"
cg_mirror HIMMEL-9470 Task Medium '["core"]'
ms_gen ms3ro HIMMEL-9470 "docs/foo.md (grep -n x $MS_DIR/HIMMEL-9470-x.md) $MS_DIR/HIMMEL-9470-x.estimate.json"
{ [ "$rc" = 1 ] && [ -z "$(cg_brief ms3ro)" ] && ms_has "$cgo" "HIMMEL-9470 is core"; } && pass "R3 control: a spec named only in a read-only clause exempts no sibling, refused as core" || fail "R3 control spec in a read-only clause rc=$rc: $cgo"
ms_gen ms3symonly $MS3K "$MS_DIR/$MS3K-sym.md"
B3S="$(cg_brief ms3symonly)"
r3s_est="$(ms_added "$B3S" x | grep -cxF "$MS_DIR/$MS3K-sym.estimate.json")"
r3s_page="$(ms_added "$B3S" x | grep -cxF "$MS_DIR/$MS3K-sym.html")"
{ [ "$rc" = 0 ] && [ "$r3s_est" = 0 ] && [ "$r3s_page" = 1 ]; } && pass "R3 a spec whose estimate is a symlink out of the root generates, naming its other siblings but not the estimate" || fail "R3 symlinked estimate left to the generator rc=$rc estimate=$r3s_est page=$r3s_page: $cgo"

ms_added "$MS1" "$MS_SPEC" > "$WORK/ms1.added"
o="$(msck r4 "$HERE" "$MS_K" "$MS_DIR" "$MS_PLANS" "$MS_ROOT" < "$WORK/ms1.added")"; rc=$?
{ [ "$rc" = 0 ] && ms_has "$o" "checked=15 "; } && pass "R4 each of the 15 added paths is absolute, under the root, in the spec's or plans directory and carries the key" || fail "R4 rc=$rc: $o"
o="$(printf '%s\n' "$MS_DIR/$MS3K-x.estimate.json" | msck r4 "$HERE" "$MS_K" "$MS_DIR" "$MS_PLANS" "$MS_ROOT")"; rc=$?
{ [ "$rc" = 1 ] && ms_has "$o" "bad=$MS_DIR/$MS3K-x.estimate.json"; } && pass "R4 control: a path of another key fails on the key" || fail "R4 control rc=$rc: $o"
o="$(msck r5 "$HERE" "$MS1" < "$WORK/ms1.added")"; rc=$?
{ [ "$rc" = 0 ] && ms_has "$o" "parsed=15 "; } && pass "R5 holds.parse_text reads each of the 15 added paths as a file hold" || fail "R5 rc=$rc: $o"
o="$(msck r5ctl "$HERE" "$MS_DIR/$MS_K-x.md.critic-spec-r*.md")"; rc=$?
[ "$rc" = 0 ] && pass "R5 control: a glob parses to a cut path, not the glob" || fail "R5 control rc=$rc: $o"
TSROUTE="$HERE/../../telegram/chief-route.ts"; TSSIGN="$HERE/../../jira/src/release/spec-sign.ts"
o="$(msck r6 "$HERE" "$TSROUTE")"; rc=$?
[ "$rc" = 0 ] && pass "R6 ROUNDS is at least the critic round cap + 1 ($o)" || fail "R6 rc=$rc: $o"
sed 's/CRITIC_ROUND_CAP = [0-9]*;/CRITIC_ROUND_CAP = 6;/' "$TSROUTE" > "$WORK/chief-route-cap6.ts"
o="$(msck r6 "$HERE" "$WORK/chief-route-cap6.ts")"; rc=$?
{ [ "$rc" = 1 ] && ms_has "$o" "cap=6 rounds=6"; } && pass "R6 control: a cap of 6 leaves ROUNDS short" || fail "R6 control rc=$rc: $o"
o="$(msck r8 "$HERE" "$TSSIGN" "$MS_K-x.md" < "$WORK/ms1.added")"; rc=$?
{ [ "$rc" = 0 ] && ms_has "$o" "returns=12 "; } && pass "R8 all 12 critic return names match spec-sign's SERIES" || fail "R8 rc=$rc: $o"
o="$(printf '%s\n' "$MS_DIR/$MS_K-x.md.critic-spec-1.md" | msck r8 "$HERE" "$TSSIGN" "$MS_K-x.md")"; rc=$?
{ [ "$rc" = 1 ] && ms_has "$o" "bad=$MS_K-x.md.critic-spec-1.md"; } && pass "R8 control: .critic-spec-1.md does not match SERIES" || fail "R8 control rc=$rc: $o"
o="$(msck r10 "$HERE" "$TSROUTE" "$MS_SPEC" < "$WORK/ms1.added")"; rc=$?
[ "$rc" = 0 ] && pass "R10 the page and the plan map back to the spec by chief-route's rules" || fail "R10 rc=$rc: $o"
sed 's/\["design", "designs", "spec"\]/[]/' "$TSROUTE" > "$WORK/chief-route-nolist.ts"
o="$(msck r10 "$HERE" "$WORK/chief-route-nolist.ts" "$MS_SPEC" < "$WORK/ms1.added")"; rc=$?
{ [ "$rc" = 1 ] && [ "$o" = "problems=chief-route.ts lost the design folder list" ]; } && pass "R10 control: chief-route.ts without the folder list fails the check, and only that" || fail "R10 control rc=$rc: $o"

cg_mirror HIMMEL-9466 Task Medium '["core"]'
ms_gen ms7 HIMMEL-9466 "$MS_DIR/HIMMEL-9466-x.md $MS_PLANS/HIMMEL-9466-x-plan.md"
B7="$(cg_brief ms7)"
{ [ "$rc" = 0 ] && ms_added "$B7" "$MS_DIR/HIMMEL-9466-x.md" | grep -qxF "$MS_DIR/HIMMEL-9466-x.estimate.json" && ! ms_added "$B7" x | grep -qxF "$MS_PLANS/HIMMEL-9466-x.md"; } && pass "R7 a plan of the key already on the line gets no second plan sibling, and the estimate is still named" || fail "R7 rc=$rc Writes=[$(ms_line "$B7")]"
cg_mirror HIMMEL-9467 Task Medium '["core"]'; cg_mirror HIMMEL-9468 Task Medium '["core"]'
ms_gen ms7two HIMMEL-9467,HIMMEL-9468 "$MS_DIR/HIMMEL-9467-x.md $MS_PLANS/HIMMEL-9468-y-plan.md"
B7T="$(cg_brief ms7two)"
{ [ "$rc" = 0 ] && ms_added "$B7T" x | grep -qxF "$MS_PLANS/HIMMEL-9467-x.md"; } && pass "R7 control: a plan of another key leaves the spec's own plan sibling in" || fail "R7 control rc=$rc Writes=[$(ms_line "$B7T")] out=$cgo"

MS_ROUNDS="$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import minerva_siblings as m; print(m.ROUNDS)' "$HERE" 2>/dev/null)"
MS_LINE="> **Minerva files:** the Writes line also names this spec's minerva files (estimate, page, plan, critic returns r1-r${MS_ROUNDS:-?} beside the spec); they are part of your Writes, whatever the Writes note or Scope says."
[ -n "$MS_ROUNDS" ] && [ "$(ms_next "$MS1")" = "$MS_LINE" ] && pass "R9 the Minerva files line follows the Writes line, its round range built from ROUNDS" || fail "R9 line after Writes is [$(ms_next "$MS1")] want [$MS_LINE]"
r9c=1
for b in "$(cg_brief ms2build)" "$(cg_brief ms2audit)" "$(cg_brief ms2key)" "$PB" "$RMD" "$NWB"; do
    [ -f "$b" ] && case "$(cat "$b")" in *"> **Minerva files:**"*) r9c=0 ;; esac
done
[ "$r9c" = 1 ] && pass "R9 control: no build, proof, audit-only design, specs/<KEY>/ design, rm or none-named brief carries the line" || fail "R9 control: a brief without added paths carries the Minerva files line"

cat > "$WORK/pf5.py" <<'PFPY'
import re, shlex, sys
tpl, brief, doc, extra, envline, keys = sys.argv[1:7]
m = re.search(r'<!-- proof-contract-start -->\n(.*?)\n<!-- proof-contract-end -->', open(tpl).read(), re.S)
if not m:
    print('no proof-contract markers in the template'); sys.exit(1)
text = m.group(1)
for slot, val in (('{doc}', shlex.quote(doc)), ('{keys}', keys), ('{extra}', extra), ('{envline}', envline)):
    if slot not in text:
        print('slot %s missing from the template section' % slot); sys.exit(1)
    text = text.replace(slot, val)
out, on = [], False
for ln in open(brief).read().split('\n'):
    on = on or ln.startswith('> **Contract:**')
    if on and not ln.startswith('> '):
        break
    if on:
        out.append(ln)
if '\n'.join(out) != text:
    print('the template section and the rendered Contract differ'); sys.exit(1)
PFPY
o="$(python3 -I "$WORK/pf5.py" "$HERE/../../../docs/handover/worker-brief-template.md" "$PB" "$PB" 'post the verdict with jira comment' '' "$PF_KEYS" 2>&1)"; rc=$?
[ "$rc" = 0 ] && pass "P5 the template's Proof leg Contract equals the rendered Contract" || fail "P5 parity rc=$rc: $o"

DOD_9556='- A grouping table of the denials, each group marked allowed or kept, with the reason.
- In a VM session, a worker merges a throwaway trust-path PR on a valid go.sh GO file with no classifier refusal.
- In a VM session, a kept-refused shape still refuses.
- docs/setup/settings-template.json carries the change.'
PROOF_9556='RED then GREEN on the DoD rows. A settings-template row in the existing settings suite fails on main at the base and passes at the head once docs/setup/settings-template.json carries the allowed shapes. The grouping table (each group marked allowed or kept, with its reason) is in the PR. The two VM rows are run on a test VM with the exact commands the PR lists: a worker merges a throwaway trust-path PR on a valid go.sh GO file with no classifier refusal, and one kept-refused shape still refuses.'
gmk() {
    printf -- '---\nkey: "%s"\nstatus: "In Progress"\ntype: "Task"\npriority: "Medium"\nlabels: []\n---\n# %s: t\n\n## Description\n\nWrites: none (chief-run proof, no code)\n\nDoD\n%s\n\nProof\n%s\n%s\n\n## Comments\n\nnone\n' "$1" "$1" "$2" "$3" "${4:-}" > "$CG/mirror/$1.md"
}
gmk HIMMEL-9811 "$DOD_9556" "$PROOF_9556"
gmk HIMMEL-9812 "$DOD_9556" "$PROOF_9556" "Staging: none"
gmk HIMMEL-9813 "- the row is green" "A RED row that fails before the change."
gmk HIMMEL-9814 "- the row is green" "A RED row that fails before the change."
gmk HIMMEL-9815 "$DOD_9556" "$PROOF_9556" "Staging: none"
gmk HIMMEL-9816 "- the row is green" "A RED row that fails before the change."
mkdir -p "$WORK/g-state" "$WORK/g-state-empty"
for pair in 9813:7001 9815:7002 9816:7003; do
    printf '{"ts":"t","event":"merge","key":"HIMMEL-%s","pr":"%s","head":"h%s","contract":"no","result":"noop"}\n' "${pair%%:*}" "${pair##*:}" "${pair##*:}" >> "$WORK/g-state/status-events.jsonl"
done
cat > "$WORK/g-gh.sh" <<'EOF'
#!/usr/bin/env bash
case "$3" in
    7001) printf '## Ticket coverage\n\n- a throwaway PR run: owed \xe2\x86\x92 chief by 2026-11-25\n' ;;
    7002) printf 'Remaining: S3 (chief-run, no code)\n\n## Ticket coverage\n\n- a throwaway PR run: owed \xe2\x86\x92 chief by 2026-11-25\n' ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$WORK/g-gh.sh"
gnone() { [ -z "$(cg_brief "$1")" ]; }

pfmk g1 "w['keys']=['HIMMEL-9811']"
o="$(cgrun g1)"; rc=$?
[ "$rc" = 1 ] && pass "G1 a proof worker whose key needs staging is refused without staged" || fail "G1 rc=$rc: $o"
has "G1 the refusal names guest-credential" "$o" "guest-credential"
has "G1 and throwaway-repo" "$o" "throwaway-repo"
has "G1 and go-file" "$o" "go-file"
gnone g1 && pass "G1 no brief is written" || fail "G1 a brief was written"
pfmk g2 "w['keys']=['HIMMEL-9811']; w['staged']=True"
o="$(cgrun g2)"; rc=$?
[ "$rc" = 0 ] && pass "G2 the same worker with staged: true generates" || fail "G2 rc=$rc: $o"
G2T="$(cat "$(cg_brief g2)" 2>/dev/null)"
has "G2 the brief carries the Staging needed before launch block" "$G2T" "> **Staging needed before launch:**"
has "G2 naming guest-credential" "$G2T" "HIMMEL-9811 guest-credential (operator,"
has "G2 and throwaway-repo" "$G2T" "HIMMEL-9811 throwaway-repo (operator,"
has "G2 and go-file" "$G2T" 'HIMMEL-9811 go-file (chief, "GO file")'
pfmk g3a "w['keys']=['HIMMEL-9814']; del w['kind']; w['staged']=True; w['commit']='docs(x): [HIMMEL-9814] f'; w['live_test']={'none':'x'}"
o="$(cgrun g3a)"; rc=$?
[ "$rc" = 1 ] && has "G3 staged without kind proof is refused" "$o" "staged applies to kind proof only" || fail "G3a rc=$rc: $o"
pfmk g3b "w['keys']=['HIMMEL-9814']; w['staged']='yes'"
o="$(cgrun g3b)"; rc=$?
[ "$rc" = 1 ] && has "G3 a non-boolean staged is refused naming its type" "$o" "staged must be the JSON boolean true or false, not a str" || fail "G3b rc=$rc: $o"
pfmk g4 "w['keys']=['HIMMEL-9812']"
o="$(cgrun g4)"; rc=$?
[ "$rc" = 0 ] && pass "G4 Staging: none and no staged: the brief is written" || fail "G4 rc=$rc: $o"
lacks "G4 and carries no staging block" "$(cat "$(cg_brief g4)" 2>/dev/null)" "Staging needed before launch"
pfmk g5 "w['keys']=['HIMMEL-9813']"
o="$(TICKET_STATUS_STATE_DIR="$WORK/g-state" GEN_BRIEFS_GH_CMD="$WORK/g-gh.sh" cgrun g5)"; rc=$?
[ "$rc" = 1 ] && pass "G5 a need only in a chief-owed text refuses an unstaged proof worker" || fail "G5 rc=$rc: $o"
has "G5 and names throwaway-repo" "$o" "HIMMEL-9813 throwaway-repo"
pfmk g6 "w['keys']=['HIMMEL-9899']"
o="$(cgrun g6)"; rc=$?
[ "$rc" = 1 ] && has "G6 a key absent from the mirror is refused as unknown" "$o" "unknown (mirror file absent)" || fail "G6 rc=$rc: $o"
pfmk g7 "w['keys']=['HIMMEL-9814']"
o="$(TICKET_STATUS_STATE_DIR="$WORK/pm-state-bad" cgrun g7)"; rc=$?
[ "$rc" = 1 ] && has "G7 an unreadable status log is refused as unknown" "$o" "unknown (status log unreadable)" || fail "G7 rc=$rc: $o"
o="$(TICKET_STATUS_STATE_DIR="$WORK/g-state-empty" cgrun g7)"; rc=$?
[ "$rc" = 1 ] && has "G7b a missing status log is refused as unknown for a proof worker" "$o" "unknown (status log missing)" || fail "G7b rc=$rc: $o"
cg_workers g7n HIMMEL-9814 scripts/x/a.sh ''
o="$(TICKET_STATUS_STATE_DIR="$WORK/g-state-empty" cgrun g7n)"; rc=$?
[ "$rc" = 0 ] && pass "G7b the same missing log does not refuse a non-proof worker" || fail "G7b non-proof rc=$rc: $o"
pfmk g8 "w['keys']=['HIMMEL-9816']"
o="$(TICKET_STATUS_STATE_DIR="$WORK/g-state" GEN_BRIEFS_GH_CMD="$WORK/g-gh.sh" cgrun g8)"; rc=$?
[ "$rc" = 1 ] && has "G8 an unread PR body is refused as unknown" "$o" "unknown (PR #7003 body unread)" || fail "G8 rc=$rc: $o"
pfmk g8b "w['keys']=['HIMMEL-9814']"
o="$(GEN_BRIEFS_TICKET_POLICY_CLI="$WORK/no-such-cli.mjs" cgrun g8b)"; rc=$?
[ "$rc" = 1 ] && has "G8b a missing ticket-policy CLI is refused as unknown" "$o" "unknown (ticket-policy sections unreadable)" || fail "G8b rc=$rc: $o"
pfmk g9 "w['keys']=['HIMMEL-9814']; w['staged']=True"
o="$(cgrun g9)"; rc=$?
[ "$rc" = 0 ] && pass "G9 staged: true on a key with no need writes the brief" || fail "G9 rc=$rc: $o"
has "G9 and warns" "$o" "staged: true but no staging need found"
pfmk g10 "w['keys']=['HIMMEL-9815']"
o="$(TICKET_STATUS_STATE_DIR="$WORK/g-state" GEN_BRIEFS_GH_CMD="$WORK/g-gh.sh" cgrun g10)"; rc=$?
G10_NEEDS="$(cat "$HERE/fixtures/proof-staging-expected.txt")"
[ "$rc" = 1 ] && has "G10 the refusal names exactly the needs next-dispatchable lists for the same inputs (shared expected list)" "$o" "needs staging before a proof leg: HIMMEL-9815 $G10_NEEDS (operator, \"throwaway PR\"); stage each" || fail "G10 rc=$rc: $o"

test_generator_mixed_proof_staging_and_selected_text() {
    local id=test_generator_mixed_proof_staging_and_selected_text k o rc t
    mkdir -p "$WORK/gm-state"; : > "$WORK/gm-state/status-events.jsonl"
    for k in 9821 9822 9823 9824; do gmk "HIMMEL-$k" "- the row is green" "A RED row that fails before the change."; done
    for pair in 9821:7011 9821:7012 9823:7012 9823:7013 9822:7011 9824:7011 9824:7019; do
        printf '{"ts":"t","event":"merge","key":"HIMMEL-%s","pr":"%s","head":"h%s","contract":"no","result":"noop"}\n' "${pair%%:*}" "${pair##*:}" "${pair##*:}" >> "$WORK/gm-state/status-events.jsonl"
    done
    cat > "$WORK/gm-gh.sh" <<'EOF'
#!/usr/bin/env bash
case "$3" in
    7011) printf '## Ticket coverage\n- sign the spec: owed -> chief by 2026-11-20\n- run proof with a guest credential: owed -> proof by 2026-11-18\n' ;;
    7012) printf '## Ticket coverage\n- run sibling proof: owed -> proof by 2026-11-25\n' ;;
    7013) printf '## Ticket coverage\n- run proof with a guest credential: owed -> proof by 2026-11-18\n- sign the spec: owed -> chief by 2026-11-20\n' ;;
    *) exit 1 ;;
esac
EOF
    chmod +x "$WORK/gm-gh.sh"
    for k in 9821 9822 9823; do
        pfmk "gm$k" "w['keys']=['HIMMEL-$k']"
        o="$(TICKET_STATUS_STATE_DIR="$WORK/gm-state" GEN_BRIEFS_GH_CMD="$WORK/gm-gh.sh" cgrun "gm$k")"; rc=$?
        [ "$rc" = 1 ] && pass "$id HIMMEL-$k unstaged proof worker is refused" || fail "$id HIMMEL-$k unstaged rc=$rc: $o"
        has "$id HIMMEL-$k the refusal names guest-credential" "$o" "HIMMEL-$k guest-credential (operator,"
        gnone "gm$k" && pass "$id HIMMEL-$k no brief is written" || fail "$id HIMMEL-$k a brief was written"
    done
    pfmk gm9822s "w['keys']=['HIMMEL-9822']; w['staged']=True"
    o="$(TICKET_STATUS_STATE_DIR="$WORK/gm-state" GEN_BRIEFS_GH_CMD="$WORK/gm-gh.sh" cgrun gm9822s)"; rc=$?
    [ "$rc" = 0 ] && pass "$id staged mixed-only proof worker generates" || fail "$id staged rc=$rc: $o"
    t="$(cat "$(cg_brief gm9822s)" 2>/dev/null)"
    has "$id the staged brief carries the staging block" "$t" "> **Staging needed before launch:**"
    has "$id naming guest-credential" "$t" "HIMMEL-9822 guest-credential (operator,"
    has "$id Already merged quotes the selected chief line" "$t" "PR \`#7011\`: Remaining: sign the spec: owed -> chief by 2026-11-20"
    lacks "$id Already merged does not quote the proof line as the remainder" "$t" "PR \`#7011\`: Remaining: run proof"
    pfmk gm9824 "w['keys']=['HIMMEL-9824']"
    o="$(TICKET_STATUS_STATE_DIR="$WORK/gm-state" GEN_BRIEFS_GH_CMD="$WORK/gm-gh.sh" cgrun gm9824)"; rc=$?
    [ "$rc" = 1 ] && has "$id an unread PR beside the mixed one stays unknown" "$o" "unknown (PR #7019 body unread)" || fail "$id read error rc=$rc: $o"
    has "$id and the mixed PR's need is still named" "$o" "HIMMEL-9824 guest-credential (operator,"
}
test_generator_mixed_proof_staging_and_selected_text

test_generator_resume_worktree() {
    local id="10776" rwt="$WORK/wt-resume.sh" rb="$WORK/rs-bucket" t sha
    cat > "$rwt" <<'EOF'
#!/usr/bin/env bash
printf '%s|%s\n' "$1" "${2:-}" >> "$WT_LOG"
w="$PWD/.claude/worktrees/$(printf '%s' "$1" | tr / +)"; mkdir -p "$w"
if [ "${2:-}" = resume ]; then
    rm -rf "$PWD/.claude/rs-$(printf '%s' "$1" | tr / +).git" "$w/.git"
    git init -q --separate-git-dir "$PWD/.claude/rs-$(printf '%s' "$1" | tr / +).git" "$w"
    git -C "$w" -c user.name=t -c user.email=t@t commit -q --allow-empty -m r
    [ "${RS_BAD_SHA:-0}" = 1 ] && { echo "RESUMED $w $1 0000000000000000000000000000000000000000 only-origin"; exit 0; }
    echo "RESUMED $w $1 $(git -C "$w" rev-parse HEAD) only-origin"
else
    echo "created worktree $1"
fi
EOF
    chmod +x "$rwt"
    rsgo() {
        local f="$1" b="$2"; shift 2
        rm -rf "$b"; : > "$WT_LOG"
        env "$@" GEN_BRIEFS_WORKTREE_CMD="$rwt" python3 "$SUT" "$f" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief BZ --bucket "$b" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/w" --deadline 1791475000 2>&1
    }
    python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["worktree_mode"]="resume"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/rs-resume.json"
    t="$(rsgo "$WORK/rs-resume.json" "$rb" RS_X=1)"; local rc=$?
    [ "$rc" = 0 ] && pass "$id G1 a worktree_mode resume worker generates" || fail "$id G1 rc=$rc: $t"
    has "$id G1 the stub was called as <branch> resume" "$(cat "$WT_LOG")" "fix/himmel-9001-plain-fix|resume"
    sha="$(git -C "$REPO/.claude/worktrees/fix+himmel-9001-plain-fix" rev-parse HEAD 2>/dev/null)"
    has "$id G1 the brief says where it resumes" "$(cat "$rb"/$KP-9001-N901-*.md 2>/dev/null)" "resumes at \`$sha\` (only-origin)"
    lacks "$id G1 and no longer claims to be cut from the base" "$(cat "$rb"/$KP-9001-N901-*.md 2>/dev/null)" "cut from"
    rm -rf "$REPO/.claude/worktrees/fix+himmel-9001-plain-fix"
    t="$(rsgo "$WORK/workers.json" "$rb" RS_X=1)"; rc=$?
    [ "$rc" = 0 ] && [ "$(cat "$WT_LOG")" = $'fix/himmel-9001-plain-fix|\nfix/himmel-9002-hook-fix|' ] && pass "$id G1.ctl no worktree_mode: the new path, called as before" || fail "$id G1.ctl rc=$rc log=$(cat "$WT_LOG"): $t"
    has "$id G1.ctl the brief is cut from the base" "$(cat "$rb"/$KP-9001-N901-*.md 2>/dev/null)" "cut from \`4ccb59dd6de2eba962c75f136096cd7b721ae312\`"
    rm -rf "$REPO/.claude/worktrees/fix+himmel-9001-plain-fix"
    python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["worktree_mode"]="bogus"; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/rs-bogus.json"
    t="$(rsgo "$WORK/rs-bogus.json" "$rb" RS_X=1)"; rc=$?
    [ "$rc" = 1 ] && has "$id G2 a bad worktree_mode is refused naming the label" "$t" "N901" && [ -z "$(ls "$rb" 2>/dev/null)" ] && [ ! -s "$WT_LOG" ] && pass "$id G2 nothing written, no worktree call" || fail "$id G2 rc=$rc: $t"
    python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))[:1]; l[0]["inherited"]={"pr":4242,"authors":["a-person"],"mode":"resume"}; json.dump(l,open(sys.argv[2],"w"))' "$WORK/workers.json" "$WORK/rs-inh.json"
    t="$(rsgo "$WORK/rs-inh.json" "$rb" RS_X=1)"; rc=$?
    [ "$rc" = 0 ] && has "$id G3 inherited resume without worktree_mode calls resume" "$(cat "$WT_LOG")" "fix/himmel-9001-plain-fix|resume" || fail "$id G3 rc=$rc: $t"
    rm -rf "$REPO/.claude/worktrees/fix+himmel-9001-plain-fix"
    t="$(rsgo "$WORK/rs-resume.json" "$rb" RS_BAD_SHA=1)"; rc=$?
    [ "$rc" = 1 ] && has "$id G1.sha a worktree whose HEAD is not the printed sha writes no brief" "$t" "RESUMED" && [ -z "$(ls "$rb"/$KP-9001-N901-*.md 2>/dev/null)" ] && pass "$id G1.sha refused, no brief" || fail "$id G1.sha rc=$rc: $t"
    rm -rf "$REPO/.claude/worktrees/fix+himmel-9001-plain-fix"
    RSC="$WORK/rs-chk"; mkdir -p "$RSC/scripts/handover/chief-kit"; git init -q "$RSC"; : > "$RSC/scripts/handover/chief-kit/headed-arm-worker.sh"
    # shellcheck disable=SC2016  # the stand-in's body is literal text
    printf '#!/usr/bin/env bash\n[ "$2" = --check ] && echo "${RS_CHECK_WORD:-origin}"\n' > "$RSC/scripts/worktree.sh"
    t="$(unset GEN_BRIEFS_NO_WT_CHECK GEN_BRIEFS_WORKTREE_CMD; RS_CHECK_WORD=origin python3 "$SUT" "$WORK/rs-resume.json" --base 4ccb59d --chief BZ --bucket "$WORK/rs-nw" --repo "$RSC" --handover-root "$WORK/handovers" --no-worktree 2>&1)"; rc=$?
    [ "$rc" = 1 ] && has "$id G5 a branch on origin: the hint names worktree.sh resume" "$t" "bash scripts/worktree.sh resume fix/himmel-9001-plain-fix" || fail "$id G5 plain rc=$rc: $t"
    t="$(unset GEN_BRIEFS_NO_WT_CHECK GEN_BRIEFS_WORKTREE_CMD; RS_CHECK_WORD=none python3 "$SUT" "$WORK/rs-resume.json" --base 4ccb59d --chief BZ --bucket "$WORK/rs-nw2" --repo "$RSC" --handover-root "$WORK/handovers" --no-worktree 2>&1)"; rc=$?
    [ "$rc" = 1 ] && has "$id G5 a branch nowhere: the hint names worktree.sh new" "$t" "bash scripts/worktree.sh new fix/himmel-9001-plain-fix --no-prune" || fail "$id G5 plain none rc=$rc: $t"
}
test_generator_resume_worktree

cat > "$WORK/wt-gw.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$WT_LOG"
w="$PWD/.claude/worktrees/$(printf '%s' "$1" | tr / +)"; mkdir -p "$w/.claude" "$w/scripts/hooks" "$w/scripts/lib"
[ ! -e "$PWD/.git" ] || printf 'gitdir: %s\n' "$PWD/.git" > "$w/.git"
printf '. "$(dirname "$0")/../lib/g-lib.sh"\n' > "$w/scripts/hooks/guard-g.sh"
printf '# g-lib\n' > "$w/scripts/lib/g-lib.sh"
printf '%s\n' '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"node \"$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js\" \"$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh\""}]}]}}' > "$w/.claude/settings.json"
echo "created worktree $1"
EOF
chmod +x "$WORK/wt-gw.sh"
gb1_run() {
    python3 -I -c 'import json,sys
w=json.load(open(sys.argv[1]))[0]
w.update(label=sys.argv[3], keys=[sys.argv[4]], slug="gb1-" + sys.argv[3].lower(), branch="fix/gb1-" + sys.argv[3].lower(), writes="scripts/lib/g-lib.sh", hook=sys.argv[5] == "true")
json.dump([w], open(sys.argv[2], "w"))' "$WORK/workers.json" "$WORK/gb1-$1.json" "$1" "$2" "$3"
    HIMMEL_HOOK_INTEGRITY_BYPASS_OK="$4" GEN_BRIEFS_WORKTREE_CMD="$WORK/wt-gw.sh" python3 "$SUT" "$WORK/gb1-$1.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$WORK/gb1-bucket-$1" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/handovers" --work-dir "$WORK/gb1-w-$1" --deadline 1791475000 2>&1
}
gout="$(gb1_run N905 "$KP-9005" false 1)"; grc=$?
{ [ "$grc" = 1 ] && case "$gout" in *'brief-lint refuses the brief'*) true ;; *) false ;; esac && [ ! -e "$WORK/gb1-bucket-N905/$KP-9005-N905-gb1-n905-2026-10-08.md" ]; } \
    && pass "GB1 a hook:false worker writing a guard-run lib is refused under an inherited bypass, no brief kept" || fail "GB1 hook:false rc=$grc: $gout"
gout="$(gb1_run N906 "$KP-9006" true '')"; grc=$?
{ [ "$grc" = 0 ] && grep -Fq -- '--profile maintainer-hooks' "$WORK/gb1-bucket-N906/launch-N906.sh" 2>/dev/null && ! grep -Fq 'HIMMEL_HOOK_INTEGRITY_BYPASS_OK' "$WORK/gb1-bucket-N906/launch-N906.sh" 2>/dev/null; } \
    && pass "GB1 the same worker with hook:true generates under a blank bypass and its launcher arms the profile that carries it" || fail "GB1 hook:true rc=$grc: $gout"

G="$WORK/g10356"; mkdir -p "$G"
GS=HIMMEL-9001-N901-plain-fix-2026-10-08
g_run() {
    local n="$1" wf="$2" b="$3" m="$4"; shift 4
    mkdir -p "$G/in-$n"; cp "$wf" "$G/in-$n/workers.json"
    python3 "$SUT" "$G/in-$n/workers.json" --base 4ccb59d --chief BZ --bucket "$b" --date 2026-10-08 --repo "$REPO" --handover-root "$WORK/hr" --work-dir "$G/w-$n" --deadline 1791475000 --manifest "$m" "$@" >"$G/$n.out" 2>"$G/$n.err"
}
g_none() {
    [ -z "$(find "$2" -type f -print -quit 2>/dev/null)" ] && [ ! -e "${3%.json}.launchers.sha256" ] && [ ! -e "$G/in-$1/workers.json.out" ]
}
fr_resolve() {
    python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import fleet_runtime as f
try:
    f.resolve(sys.argv[2], sys.argv[3]); print("ok")
except f.Refused as e:
    print("Refused %s" % e)
except Exception as e:
    print(type(e).__name__)' "$HERE/../../lib" "$1" "$2" 2>&1
}
g_run g1 "$WORK/gbr.json" "$G/b1" "$G/x.fleet.json" --no-worktree; g1rc=$?
{ [ "$g1rc" = 1 ] && g_none g1 "$G/b1" "$G/x.fleet.json"; } && pass "G1: an ordinary worker's manifest in the bucket's parent is refused (rc 1), nothing written" || fail "G1: rc=$g1rc: $(cat "$G/g1.err")"
has "G1: the refusal says the manifest is not in the bucket" "$(cat "$G/g1.err")" "not in the bucket"
has "G1: the refusal names the fleet runtime" "$(cat "$G/g1.err")" "fleet runtime"
lacks "G1: the refusal does not call it a symlink" "$(cat "$G/g1.err")" "is a symlink"
g_run g1c "$WORK/gbr.json" "$G/b1c" "$G/b1c/x.fleet.json" --no-worktree; g1crc=$?
{ [ "$g1crc" = 0 ] && grep -Fq -- "--fleet $G/b1c/x.fleet.json" "$G/b1c/launch-N901.sh" 2>/dev/null; } && pass "G1c: a manifest in the bucket generates and the launcher passes it" || fail "G1c: rc=$g1crc: $(cat "$G/g1c.err")"
g_run g2 "$WORK/rm.json" "$G/b2" "$G/x2.fleet.json"; rc=$?
{ [ "$rc" = 1 ] && g_none g2 "$G/b2" "$G/x2.fleet.json" && grep -q 'not in the bucket' "$G/g2.err"; } && pass "G2: a release-manager worker's manifest outside the bucket is refused (rc 1), nothing written" || fail "G2: rc=$rc: $(cat "$G/g2.err")"
g_run g2c "$WORK/rm.json" "$G/b2c" "$G/b2c/x.fleet.json"; rc=$?
{ [ "$rc" = 0 ] && [ -f "$G/b2c/launch-N910.sh" ]; } && pass "G2c: a release-manager worker with its manifest in the bucket generates" || fail "G2c: rc=$rc: $(cat "$G/g2c.err")"
mkdir -p "$G/b3" "$G/b3c"; printf '{"schema":1,"legs":[]}\n' > "$G/real3.fleet.json"
ln -s "$G/real3.fleet.json" "$G/b3/x.fleet.json"; cp "$G/real3.fleet.json" "$G/b3c/x.fleet.json"
g_run g3 "$WORK/gbr.json" "$G/b3" "$G/b3/x.fleet.json" --no-worktree; g3rc=$?
{ [ "$g3rc" = 1 ] && [ "$(find "$G/b3" -mindepth 1 -print)" = "$G/b3/x.fleet.json" ] && [ ! -e "$G/in-g3/workers.json.out" ]; } && pass "G3: a symlinked manifest in the bucket is refused (rc 1), the bucket holds only the symlink" || fail "G3: rc=$g3rc, bucket [$(find "$G/b3" -mindepth 1 -print | tr '\n' ' ')]: $(cat "$G/g3.err")"
has "G3: the refusal says the manifest is a symlink" "$(cat "$G/g3.err")" "is a symlink"
lacks "G3: the refusal does not say it is outside the bucket" "$(cat "$G/g3.err")" "not in the bucket"
g_run g3c "$WORK/gbr.json" "$G/b3c" "$G/b3c/x.fleet.json" --no-worktree; rc=$?
[ "$rc" = 0 ] && pass "G3c: the same path as a plain file generates" || fail "G3c: rc=$rc: $(cat "$G/g3c.err")"
r="$(fr_resolve "$G/b1/$GS.md" "$G/x.fleet.json")"
{ [ "$g1rc" = 1 ] && [ "$r" = "Refused conflicting manifest locator" ]; } && pass "G4: the generator and the fleet runtime both refuse the G1 manifest" || fail "G4: G1 generator rc=$g1rc, runtime [$r]"
r="$(fr_resolve "$G/b3/$GS.md" "$G/b3/x.fleet.json")"
{ [ "$g3rc" = 1 ] && [ "$r" = "Refused symlink state" ]; } && pass "G4: the generator and the fleet runtime both refuse the G3 manifest" || fail "G4: G3 generator rc=$g3rc, runtime [$r]"
r="$(fr_resolve "$G/b1c/$GS.md" "$G/b1c/x.fleet.json")"
{ [ "$g1crc" = 0 ] && [ "$r" = "FileNotFoundError" ]; } && pass "G4c: the fleet runtime does not refuse the G1c manifest (it reads fleet-control.json next)" || fail "G4c: G1c generator rc=$g1crc, runtime [$r]"

REAL_SLEEP="$(command -v sleep)"
LB="$WORK/l-bin"; LBR="$WORK/l-bin-setsid"; LST="$WORK/l-stubs"; mkdir -p "$LB" "$LBR" "$LST"
printf '#!/usr/bin/env bash\nexec %s 0.1\n' "$REAL_SLEEP" > "$LB/sleep"
printf '#!/usr/bin/env bash\nexec "$@"\n' > "$LB/setsid"
cp "$LB/sleep" "$LBR/sleep"; chmod +x "$LB/sleep" "$LB/setsid" "$LBR/sleep"
cat > "$LST/refuse.sh" <<'EOF'
#!/usr/bin/env bash
echo "headed-arm-worker: launch refused (fleet-paused)" >&2
exit 10
EOF
cat > "$LST/refuse-late.sh" <<EOF
#!/usr/bin/env bash
$REAL_SLEEP 1
echo "headed-arm-worker: launch refused (fleet-paused)" >&2
exit 10
EOF
cat > "$LST/stay.sh" <<EOF
#!/usr/bin/env bash
d="\$(dirname "\$0")"
echo \$\$ > "\$d/arm.pid"
end=\$(( \$(date +%s) + 30 ))
while [ ! -e "\$d/release" ] && [ "\$(date +%s)" -lt "\$end" ]; do $REAL_SLEEP 0.2; done
exit 0
EOF
cat > "$LST/hold.sh" <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do case "$1" in --no-prior-art-check) shift ;; --*) shift 2 ;; *) break ;; esac; done
touch -t 200001010000 "$3"
python3 -c 'import os,sys; print(int(os.stat(sys.argv[1]).st_mtime))' "$3" > "$3.mtime"
echo "headed-arm-worker: refusing to launch: a write hold holds scripts/x" >&2
exit 2
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$LST/zero.sh"
LS=HIMMEL-9001-N901-plain-fix-2026-10-08; LSR=HIMMEL-9010-N910-rm-R1-2026-10-08
l_gen() {
    local r="$WORK/l-$1"; mkdir -p "$r/repo/scripts/handover/chief-kit"
    cp "$LST/$3" "$r/repo/scripts/handover/chief-kit/headed-arm-worker.sh"
    python3 "$SUT" "$2" --base 4ccb59d --chief BZ --bucket "$r/b" --date 2026-10-08 --repo "$r/repo" --handover-root "$WORK/hr" --work-dir "$r/w" --deadline 1791475000 ${4:+"$4"} >"$r/gen.out" 2>"$r/gen.err" || fail "$1: generation failed: $(cat "$r/gen.err")"
}
l_run() {
    lo="$(PATH="$1:$PATH" bash "$WORK/l-$2/b/launch-$3.sh" 2>&1)"; lrc=$?
}
l_refused() {
    [ "$lrc" = "$4" ] && pass "$1: the launcher exits $4" || fail "$1: the launcher exited $lrc: $lo"
    has "$1: the launcher prints the arm's tail" "$lo" "headed-arm-worker: launch refused (fleet-paused)"
    has "$1: the launcher prints REFUSED with the arm's status" "$lo" "REFUSED sig-$3 rc=$4"
    lacks "$1: the launcher does not print fired" "$lo" "fired"
    [ -z "$(find "$WORK/l-$2/w" -name 'sig-*' -print -quit 2>/dev/null)" ] && pass "$1: no signal file is created" || fail "$1: a signal file exists: $(ls "$WORK/l-$2/w")"
}
l_fired() {
    { [ "$lrc" = 0 ] && [ -e "$WORK/l-$2/w/sig-$3" ]; } && has "$1: the launcher exits 0, touches the signal and prints fired" "$lo" "fired sig-$3" || fail "$1: rc=$lrc: $lo"
}
l_alive() {
    p="$(cat "$WORK/l-$2/repo/scripts/handover/chief-kit/arm.pid" 2>/dev/null)"
    { [ -n "$p" ] && kill -0 "$p" 2>/dev/null; } && pass "$1: the arm is still running when the launcher returns" || fail "$1: the arm [$p] was not running at the cap"
    : > "$WORK/l-$2/repo/scripts/handover/chief-kit/release"
}
l_gen l1 "$WORK/gbr.json" refuse.sh --no-worktree; l_run "$LB" l1 N901; l_refused L1 l1 "$LS" 10
has "L: the L1 worker launcher is syntactically valid bash" "$(bash -n "$WORK/l-l1/b/launch-N901.sh" 2>&1 && echo ok)" "ok"
l_gen l1d "$WORK/gbr.json" refuse-late.sh --no-worktree; l_run "$LB" l1d N901; l_refused L1d l1d "$LS" 10
if command -v setsid >/dev/null 2>&1; then
    l_gen l1r "$WORK/gbr.json" refuse.sh --no-worktree; l_run "$LBR" l1r N901; l_refused L1r l1r "$LS" 10
else
    echo "SKIP L1r (no setsid)"
fi
l_gen l1c "$WORK/gbr.json" stay.sh --no-worktree; l_run "$LB" l1c N901; l_alive L1c l1c; l_fired L1c l1c "$LS"
l_gen l2 "$WORK/rm.json" refuse.sh; l_run "$LB" l2 N910; l_refused L2 l2 "$LSR" 10
has "L: the L2 release-manager launcher is syntactically valid bash" "$(bash -n "$WORK/l-l2/b/launch-N910.sh" 2>&1 && echo ok)" "ok"
l_gen l2c "$WORK/rm.json" stay.sh; l_run "$LB" l2c N910; l_alive L2c l2c; l_fired L2c l2c "$LSR"
l_gen l2d "$WORK/rm.json" zero.sh; l_run "$LB" l2d N910; l_fired L2d l2d "$LSR"
l_gen l3 "$WORK/gbr.json" hold.sh --no-worktree; l_run "$LB" l3 N901
[ "$lrc" = 2 ] && pass "L3: a write-hold refusal makes the launcher exit 2" || fail "L3: the launcher exited $lrc: $lo"
has "L3: the launcher prints the arm's refusal reason" "$lo" "refusing to launch"
has "L3: the launcher prints REFUSED with the arm's status" "$lo" "REFUSED sig-$LS rc=2"
lacks "L3: the launcher does not print fired" "$lo" "fired"
s3="$WORK/l-l3/w/sig-$LS"
[ "$(python3 -c 'import os,sys; print(int(os.stat(sys.argv[1]).st_mtime))' "$s3" 2>&1)" = "$(cat "$s3.mtime" 2>/dev/null)" ] && pass "L3: the launcher leaves the arm's own signal file untouched" || fail "L3: the signal mtime changed after the arm wrote it"
l_gen l3c "$WORK/gbr.json" zero.sh --no-worktree; l_run "$LB" l3c N901; l_fired L3c l3c "$LS"

printf '\n%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
