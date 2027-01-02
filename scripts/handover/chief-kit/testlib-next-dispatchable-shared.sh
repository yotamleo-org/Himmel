# shellcheck shell=bash
# shellcheck disable=SC2016,SC2034  # the $ names in the stubs are literal text, and the sourcing file uses the values

PART_M="$M"
M5="$WORK/m5/HIMMEL"; mkdir -p "$M5"
M_SAVE="$M"; M="$M5"
mk "$KP-50" "In Progress" Medium '[]' '[]' '[]' "orphan in progress" "Edit scripts/lib/r1.sh.

## Comments

### Op - 2026-10-15

Slice 2 merged.
Ticket stays open: slice 3 still owed.
Unrelated closing remark."
mk "$KP-51" "In Review" Low '[]' '[]' '[]' "orphan in review" "Edit scripts/lib/r2.sh."
mk "$KP-52" "In Progress" High '[]' '[]' '[]' "has an open PR" "Edit scripts/lib/r3.sh."
mk "$KP-53" "In Progress" High '[]' '[]' '[]' "has a live worker" "Edit scripts/lib/r4.sh."
mk "$KP-54" "In Progress" High '[]' '[]' '[]' "an epic" "Edit scripts/lib/r5.sh."
retype "$M5/$KP-54.md" Epic
mk "$KP-55" "In Progress" High '["parked"]' '[]' '[]' "parked" "Edit scripts/lib/r6.sh."
mk "$KP-56" "To Do" Highest '[]' '[]' '[]' "plain to do" "Edit scripts/lib/r7.sh."
mk "$KP-57" "In Progress" High '["blocked"]' '[]' '[]' "blocked label" "Edit scripts/lib/r8.sh."
mk "$KP-58" "In Progress" High '[]' '[]' '["blocked by '"$KP"'-56"]' "unresolved blocker" "Edit scripts/lib/r9.sh."
M="$M_SAVE"
LEG5="$WORK/$KP-53-N9-live.md"; printf '> **Writes:** none named\n# live\n' > "$LEG5"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N9"}]}\n' "$LEG5" > "$WORK/fleet5.json"

M6="$WORK/m6/HIMMEL"; mkdir -p "$M6"
M_SAVE="$M"; M="$M6"
mk "$KP-70" "IN CI" Medium '[]' '[]' '[]' "in ci merged pr" "Edit scripts/lib/c1.sh."
mk "$KP-71" "IN CI" Medium '[]' '[]' '[]' "in ci open pr" "Edit scripts/lib/c2.sh."
mk "$KP-72" "IN CI" Medium '[]' '[]' '[]' "in ci no pr" "Edit scripts/lib/c3.sh."
mk "$KP-73" "IN CI" Medium '[]' '[]' '[]' "in ci merged pr live worker" "Edit scripts/lib/c4.sh."
mk "$KP-74" "IN CI" Medium '[]' '[]' '[]' "in ci lookalike merged key only" "Edit scripts/lib/c5.sh."
mk "$KP-75" "IN CI" Medium '[]' '[]' '[]' "in ci story with a merged pr" "Edit scripts/lib/c6.sh."
retype "$M6/$KP-75.md" Story
M="$M_SAVE"
LEG6="$WORK/$KP-73-N9-live.md"; printf '> **Writes:** none named\n# live\n' > "$LEG6"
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

cat > "$WORK/holds-log.py" <<'EOF'
import os, runpy, sys
with open(os.environ['HOLDS_LOG'], 'a') as f:
    f.write(sys.argv[1] + '\n')
sys.argv = [os.environ['STUB_REAL_HOLDS']] + sys.argv[1:]
runpy.run_path(os.environ['STUB_REAL_HOLDS'], run_name='__main__')
EOF

mkdoc "$WORK/$KP-790-N5-series.md" 2 ""
mkfleet "$WORK/fleet-s.json" "N5:$WORK/$KP-790-N5-series.md"
printf '# live\nno scope named here\n' > "$WORK/$KP-795-N10-noscope.md"
mkfleet "$WORK/fleet-s10.json" "N5:$WORK/$KP-790-N5-series.md" "N10:$WORK/$KP-795-N10-noscope.md"
newmir s1fam
mk "$KP-870" "To Do" High '[]' '["v1.0.1"]' '[]' "a sub-task in docs/handover" "Edit docs/handover/fa-85.md."
mk "$KP-871" "To Do" High '[]' '["v1.0.1"]' '[]' "another sub-task in docs/handover" "Edit docs/handover/sub/fb-85.md."
for k in 870 871; do retype "$M/HIMMEL-$k.md" "Sub-task"; reparent "$M/HIMMEL-$k.md" "$KP-860"; done
S1FAM="$M"
M="$PART_M"
