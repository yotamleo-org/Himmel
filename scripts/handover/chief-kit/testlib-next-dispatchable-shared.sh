# shellcheck shell=bash
# shellcheck disable=SC2016,SC2034  # the $ names in the stubs are literal text, and the sourcing file uses the values

PART_M="$M"
M5="$WORK/m5/HIMMEL"; mkdir -p "$M5"
M_SAVE="$M"; M="$M5"
mk HIMMEL-50 "In Progress" Medium '[]' '[]' '[]' "orphan in progress" "Edit scripts/lib/r1.sh.

## Comments

### Op - 2026-10-15

Slice 2 merged.
Ticket stays open: slice 3 still owed.
Unrelated closing remark."
mk HIMMEL-51 "In Review" Low '[]' '[]' '[]' "orphan in review" "Edit scripts/lib/r2.sh."
mk HIMMEL-52 "In Progress" High '[]' '[]' '[]' "has an open PR" "Edit scripts/lib/r3.sh."
mk HIMMEL-53 "In Progress" High '[]' '[]' '[]' "has a live worker" "Edit scripts/lib/r4.sh."
mk HIMMEL-54 "In Progress" High '[]' '[]' '[]' "an epic" "Edit scripts/lib/r5.sh."
retype "$M5/HIMMEL-54.md" Epic
mk HIMMEL-55 "In Progress" High '["parked"]' '[]' '[]' "parked" "Edit scripts/lib/r6.sh."
mk HIMMEL-56 "To Do" Highest '[]' '[]' '[]' "plain to do" "Edit scripts/lib/r7.sh."
mk HIMMEL-57 "In Progress" High '["blocked"]' '[]' '[]' "blocked label" "Edit scripts/lib/r8.sh."
mk HIMMEL-58 "In Progress" High '[]' '[]' '["blocked by HIMMEL-56"]' "unresolved blocker" "Edit scripts/lib/r9.sh."
M="$M_SAVE"
LEG5="$WORK/HIMMEL-53-N9-live.md"; printf '> **Writes:** none named\n# live\n' > "$LEG5"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N9"}]}\n' "$LEG5" > "$WORK/fleet5.json"

M6="$WORK/m6/HIMMEL"; mkdir -p "$M6"
M_SAVE="$M"; M="$M6"
mk HIMMEL-70 "IN CI" Medium '[]' '[]' '[]' "in ci merged pr" "Edit scripts/lib/c1.sh."
mk HIMMEL-71 "IN CI" Medium '[]' '[]' '[]' "in ci open pr" "Edit scripts/lib/c2.sh."
mk HIMMEL-72 "IN CI" Medium '[]' '[]' '[]' "in ci no pr" "Edit scripts/lib/c3.sh."
mk HIMMEL-73 "IN CI" Medium '[]' '[]' '[]' "in ci merged pr live worker" "Edit scripts/lib/c4.sh."
mk HIMMEL-74 "IN CI" Medium '[]' '[]' '[]' "in ci lookalike merged key only" "Edit scripts/lib/c5.sh."
mk HIMMEL-75 "IN CI" Medium '[]' '[]' '[]' "in ci story with a merged pr" "Edit scripts/lib/c6.sh."
retype "$M6/HIMMEL-75.md" Story
M="$M_SAVE"
LEG6="$WORK/HIMMEL-73-N9-live.md"; printf '> **Writes:** none named\n# live\n' > "$LEG6"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N9"}]}\n' "$LEG6" > "$WORK/fleet6.json"

cat > "$WORK/gh-dd" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$DD_DIR/gh.args"
if [ "$1" = api ]; then
    for a in "$@"; do case "$a" in */pulls/*/files) p="$a" ;; esac; done
    n="${p#*/pulls/}"; n="${n%/files}"
    if [ -f "$DD_DIR/fail-$n" ]; then echo 'gh: HTTP 406: diff exceeded the maximum number of files (300)' >&2; exit 1; fi
    cat "$DD_DIR/files-$n"; exit 0
fi
if [ "$1 $2" = "pr diff" ]; then  # the old read: a PR over 300 files fails
    if [ -f "$DD_DIR/fail-$3" ]; then echo 'gh: HTTP 406: diff exceeded the maximum number of files (300)' >&2; exit 1; fi
    cat "$DD_DIR/files-$3"; exit 0
fi
if [ "$2" = list ]; then
    case "$*" in *merged*) ;; *headRefName*) cat "$DD_DIR/prs.tsv" ;; *) cut -f1 "$DD_DIR/prs.tsv" ;; esac
fi
EOF
chmod +x "$WORK/gh-dd"
printf '#!/usr/bin/env bash\n[ "$1" = get ] || exit 2\nprintf "%%s\\tTask\\t%%s\\tt\\n" "$2" "$LIVE_STATUS"\n' > "$WORK/jira-live"; chmod +x "$WORK/jira-live"
export PR_BODY_DIR="$WORK/prbody"; mkdir -p "$PR_BODY_DIR"

CG="$WORK/cg"; mkdir -p "$CG/core" "$CG/spec"
mkdir -p "$WORK/cg-stub"
cat > "$WORK/cg-stub/index.js" <<'EOF'
const fs = require('fs');
const a = process.argv.slice(2);
const dir = process.env.CG;
fs.appendFileSync(dir + '/calls.log', a.join(' ') + ' (cwd ' + process.cwd() + ')\n');
let mode = '';
try { mode = fs.readFileSync(dir + '/mode', 'utf8').trim(); } catch (e) { /* no mode: answer normally */ }
const opt = (n) => { const i = a.indexOf(n); return i < 0 ? null : a[i + 1]; };
const line = (sub, k) => { try { return fs.readFileSync(dir + '/' + sub + '/' + k, 'utf8').trim(); } catch (e) { return ''; } };
if (a[0] === 'release' && a[1] === 'core-check') {
  if (mode === 'exit3') { console.error('boom'); process.exit(3); }
  if (mode === 'junk') { console.log('this is not a verdict'); process.exit(0); }
  for (const k of a.slice(a.indexOf('--key') + 1)) console.log(line('core', k) || 'NOT-CORE ' + k);
} else if (a[0] === 'release' && a[1] === 'spec-check') {
  if (mode === 'spec3') { console.error('boom'); process.exit(3); }
  let bad = 0;
  for (const k of a.slice(a.indexOf('--mirror') + 2)) { const l = line('spec', k); if (!l.startsWith('SPEC ok')) bad = 1; console.log(l || 'NO-SPEC ' + k); }
  process.exit(bad);
} else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
EOF
export CG
newmir cg
for n in 901 902 903 904 905 906; do mk "HIMMEL-$n" "To Do" High '[]' '["v1.0.1"]' '[]' "cg $n" "Edit scripts/lib/cg$n.sh please."; done
printf 'CORE HIMMEL-901 label core\n' > "$CG/core/HIMMEL-901"; printf 'NO-SPEC HIMMEL-901\n' > "$CG/spec/HIMMEL-901"
printf 'CORE HIMMEL-902 label core\n' > "$CG/core/HIMMEL-902"; printf 'SPEC-STALE HIMMEL-902 core paths changed since the spec\n' > "$CG/spec/HIMMEL-902"
printf 'CORE HIMMEL-903 label core\n' > "$CG/core/HIMMEL-903"; printf 'SPEC ok HIMMEL-903 specs/designs/x.md abc123\n' > "$CG/spec/HIMMEL-903"
printf 'BYPASS HIMMEL-904 bug a Bug is not gated\n' > "$CG/core/HIMMEL-904"
printf 'UNKNOWN HIMMEL-906\n' > "$CG/core/HIMMEL-906"
CGM="$M"
M="$PART_M"

cat > "$WORK/holds-log.py" <<'EOF'
import os, runpy, sys
with open(os.environ['HOLDS_LOG'], 'a') as f:
    f.write(sys.argv[1] + '\n')
sys.argv = [os.environ['STUB_REAL_HOLDS']] + sys.argv[1:]
runpy.run_path(os.environ['STUB_REAL_HOLDS'], run_name='__main__')
EOF

mkdoc "$WORK/HIMMEL-790-N5-series.md" 2 ""
mkfleet "$WORK/fleet-s.json" "N5:$WORK/HIMMEL-790-N5-series.md"
printf '# live\nno scope named here\n' > "$WORK/HIMMEL-795-N10-noscope.md"
mkfleet "$WORK/fleet-s10.json" "N5:$WORK/HIMMEL-790-N5-series.md" "N10:$WORK/HIMMEL-795-N10-noscope.md"
newmir s1fam
mk HIMMEL-870 "To Do" High '[]' '["v1.0.1"]' '[]' "a sub-task in docs/handover" "Edit docs/handover/fa-85.md."
mk HIMMEL-871 "To Do" High '[]' '["v1.0.1"]' '[]' "another sub-task in docs/handover" "Edit docs/handover/sub/fb-85.md."
for k in 870 871; do retype "$M/HIMMEL-$k.md" "Sub-task"; reparent "$M/HIMMEL-$k.md" HIMMEL-860; done
S1FAM="$M"
M="$PART_M"
