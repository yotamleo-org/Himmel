#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in the pass/fail reporting lines, as in test-brief-lint.sh
# Run: bash scripts/handover/chief-kit/test-next-dispatchable.sh
# selector: names testlib-next-dispatchable-series.sh testlib-next-dispatchable-predicates.sh testlib-next-dispatchable-fixtures.sh owe.sh readiness.sh status-drift.sh version-status-audit.sh series-ledger.py priority.sh tick.sh waiter.md tracker.py ticket-status.sh platform-dropped.re focus-refresh.sh fleet-manifest.sh queue-lock.sh proof-staging-expected.txt spec-check-lines.txt bypass-needs-spec.line jira-comments-stub.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${NEXT_DISPATCH:-$HERE/next-dispatchable.sh}"
# shellcheck source=scripts/handover/chief-kit/testlib-next-dispatchable-fixtures.sh
. "$HERE/testlib-next-dispatchable-fixtures.sh" || exit 1

fails=0
KP=HIMMEL

REAL_HOME="$HOME"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/next-dispatch-test.XXXXXX")" || exit 1
DISK=""
trap 'rm -rf "$WORK" ${DISK:+"$DISK"}' EXIT
# shellcheck source=scripts/lib/himmel-tmp.sh
# shellcheck disable=SC1091
DISK="$(. "$HERE/../../lib/himmel-tmp.sh" && himmel_tmp_mkdir next-dispatch-test)" || { echo "FAIL - no disk folder for the temp folder rows"; exit 1; }
{ . "$HERE/../../lib/testlib-config-isolation.sh" && isolate_himmel_config "$WORK"; } || { echo "FAIL - config isolation unavailable" >&2; exit 1; }
export HOME="$WORK/home" HANDOVER_DIR="$WORK/h" USER_SLUG=tester
unset HIMMEL_FILL_ORDER
mkdir -p "$HOME" "$HANDOVER_DIR"
export TICKET_STATUS_STATE_DIR="$WORK/ts-none"
export HIMMEL_ADMISSIONS_LEDGER="$WORK/ledger-none.jsonl"
GN="$WORK/git-none"; mkdir -p "$GN"
git -C "$GN" init -q -b main && git -C "$GN" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m "init" \
    || { echo "FAIL: could not build the fixture main"; exit 1; }
export NEXT_DISPATCH_GIT_DIR="$GN" NEXT_DISPATCH_MAIN_REF=main NEXT_DISPATCH_BODY_CACHE=off
M="$WORK/jira-mirror/HIMMEL"; mkdir -p "$M"
mkdir -p "$WORK/notcore-stub"
cat > "$WORK/notcore-stub/index.js" <<'NCEOF'
const a = process.argv.slice(2);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
NCEOF
export NEXT_DISPATCH_JIRA_CLI="$WORK/notcore-stub/index.js"

mk HIMMEL-1 "To Do" Medium '[]' '["v1.0.2"]' '[]' "free later version" "Edit scripts/lib/alpha.sh only."
mk HIMMEL-2 "To Do" Medium '[]' '["v1.0.1"]' '[]' "free earlier version" "Edit scripts/lib/beta.sh only."
mk HIMMEL-3 "To Do" High '[]' '["v1.0.1"]' '[]' "collides with an open PR" "Edit scripts/lib/pr-held.sh please."
mk HIMMEL-4 "To Do" High '[]' '["v1.0.1"]' '[]' "collides with a live worker" "Edit scripts/handover/chief-kit/live-file.sh please."
mk HIMMEL-5 "To Do" High '["operator-decision"]' '["v1.0.1"]' '[]' "decision pending" "Edit scripts/lib/gamma.sh."
mk HIMMEL-6 "To Do" High '["blocked"]' '["v1.0.1"]' '[]' "blocked label" "Edit scripts/lib/delta.sh."
mk HIMMEL-7 "In Progress" High '[]' '["v1.0.1"]' '[]' "already started" "Edit scripts/lib/eps.sh."
mk HIMMEL-8 "To Do" High '[]' '["v1.0.1"]' '["blocked by HIMMEL-1"]' "blocked by an open ticket" "Edit scripts/lib/zeta.sh."
mk HIMMEL-9 "To Do" Highest '[]' '["v1.0.1"]' '[]' "a hook ticket" "Edit scripts/hooks/some-hook.sh."
mk HIMMEL-10 "To Do" High '[]' '["v1.0.1"]' '[]' "refused by the classifier" "Edit scripts/lib/eta.sh."
printf 'v1.0.1\tfalse\t\nv1.0.2\tfalse\t\nv1.0.0\ttrue\t2026-01-01\n' > "$WORK/jira-mirror/HIMMEL.versions.tsv"

cat > "$WORK/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_ARGS"
[ -f "$GH_FAIL" ] && exit 1
if [ "$2" = view ]; then cat "$PR_BODY_DIR/$3" 2>/dev/null || exit 1; exit 0; fi
if [ "$2" = list ]; then
    case "$*" in *merged*) [ -f "$MERGED_FAIL" ] && exit 1; cat "$MERGED_TSV" ;; *headRefName*) cat "$PRS_TSV" ;; *) echo 4242 ;; esac
else echo scripts/lib/pr-held.sh; fi
EOF
cat > "$WORK/classify" <<'EOF'
#!/usr/bin/env bash
for k in "$@"; do
    case "$k" in
        HIMMEL-2) printf '%s\tCLOUD-OK\tstub\n' "$k" ;;
        HIMMEL-9) printf '%s\tHOOK-BYPASS\tstub\n' "$k" ;;
        HIMMEL-10) printf '%s\tBLOCKED\tstub\n' "$k" ;;
        *) printf '%s\tLOCAL-NATIVE\tstub\n' "$k" ;;
    esac
done
EOF
chmod +x "$WORK/gh" "$WORK/classify"
export GH_FAIL="$WORK/gh.fail"
export GH_ARGS="$WORK/gh.args"
: > "$GH_ARGS"
export PRS_TSV="$WORK/prs.tsv"
export MERGED_TSV="$WORK/merged.tsv" MERGED_FAIL="$WORK/merged.fail"
: > "$MERGED_TSV"
printf '4242\tfix(x): an outside change to a held file\tcontributor/pr-held\ttrue\t2026-01-01T00:00:00Z\n4243\tfix(x): [HIMMEL-7] already started\tfix/himmel-7-started\n4244\tfix(x): [HIMMEL-52] in review\tfix/himmel-52-y\n' > "$PRS_TSV"

WORKER="$WORK/HIMMEL-99-N1-live.md"
# shellcheck disable=SC2016  # the backticks are literal doc text, not a command substitution
printf '# live\n> **Scope / do not:** writes confined to `scripts/handover/chief-kit/live-file.sh` and its test.\n' > "$WORKER"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}]}\n' "$WORKER" > "$WORK/fleet.json"
seed HIMMEL-99 N1 "$WORKER" scripts/handover/chief-kit/live-file.sh  # the register, not the doc's scope line, says what N1 writes

run() { NEXT_DISPATCH_MIRROR="$M" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" --classify "$@" 2>/dev/null; }

out="$(run --workers-from "$WORK/fleet.json")"
has "a free To Do ticket is listed" "$out" "HIMMEL-1	"
has "a CLOUD-OK ticket is listed as CLOUD" "$out" "CLOUD	HIMMEL-2"
has "a hook ticket is LOCAL and tagged hook" "$out" "HIMMEL-9	Highest"
has "the hook ticket carries the hook tag" "$(printf '%s\n' "$out" | grep "$KP-9	")" "	hook"
has "the listed line names the touched files" "$out" "files=scripts/lib/beta.sh"
has "a ticket colliding with an open PR (an outside one) is listed" "$out" "HIMMEL-3	"
has "an open PR's file is printed as an overlap, not a drop" "$out" "# overlap HIMMEL-3 scripts/lib/pr-held.sh with open PR 4242"
has "a ticket colliding with a live worker's scope is listed" "$out" "HIMMEL-4	"
has "a live worker's file is printed as an overlap" "$out" "# overlap HIMMEL-4 scripts/handover/chief-kit/live-file.sh with live worker N1"
lacks "an operator-decision ticket is excluded" "$out" "HIMMEL-5	"
lacks "a blocked-label ticket is excluded" "$out" "HIMMEL-6	"
lacks "a ticket not in To Do is excluded" "$out" "HIMMEL-7	"
lacks "a ticket blocked by an open ticket is excluded" "$out" "HIMMEL-8	"
lacks "a BLOCKED classification is dropped" "$out" "HIMMEL-10	"
first="$(printf '%s\n' "$out" | grep -v '^#' | head -n 1 | cut -f2)"
[ "$first" = "$KP"-9 ] && pass "ranked: earliest version, then priority first" || fail "ranked first is '$first' (want $KP-9)"
order="$(printf '%s\n' "$out" | grep -v '^#' | cut -f2 | paste -sd, -)"
[ "$order" = "HIMMEL-9,HIMMEL-3,HIMMEL-4,HIMMEL-2,HIMMEL-1" ] && pass "ranked: the lower version first" || fail "order is '$order'"

top1="$(run --top 1 --workers-from "$WORK/fleet.json" | grep -vc '^#')"
[ "$top1" = 1 ] && pass "--top caps the list" || fail "--top 1 printed $top1 lines"

cat > "$WORK/gh-tmp" <<'EOF'
#!/usr/bin/env bash
ls "$HIMMEL_TMP_ROOT" >> "$TMPSEEN" 2>/dev/null
echo "child ${TMPDIR-unset}" >> "$TMPSEEN"
exec "$REALSTUB" "$@"
EOF
chmod +x "$WORK/gh-tmp"
env -u TMPDIR HIMMEL_TMP_ROOT="$DISK/root" TMPSEEN="$WORK/tmpseen" REALSTUB="$WORK/gh" \
    NEXT_DISPATCH_MIRROR="$M" NEXT_DISPATCH_GH_CMD="$WORK/gh-tmp" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" \
    bash "$SUT" --classify --workers-from "$WORK/fleet.json" >/dev/null 2>&1
tmpseen="$(cat "$WORK/tmpseen")"
has "no TMPDIR: the output buffer is in the disk temp folder" "$tmpseen" "next-dispatch-out."
has "no TMPDIR: the flags file is in the disk temp folder" "$tmpseen" "next-dispatch-flags."
has "no TMPDIR: the programs it starts get the disk temp folder" "$tmpseen" "child $DISK/root"

: > "$GH_FAIL"
unk="$(run --workers-from "$WORK/fleet.json")"
has "a failing gh is reported, not treated as no PRs" "$unk" "open PRs unknown"
unk_rows="$(printf '%s\n' "$unk" | grep -vc '^#')"
[ "$unk_rows" = 0 ] && pass "a failing gh lists no row: an unread PR list could hold any ticket's files" || fail "a failing gh still listed $unk_rows row(s)"
rm -f "$GH_FAIL"

nc="$(run --no-classify --workers-from "$WORK/fleet.json")"
has "--no-classify lists survivors as LOCAL?" "$nc" "LOCAL?	HIMMEL-1"

printf 'scripts/lib/alpha.sh\n' > "$WORK/held.txt"
hl="$(run --held "$WORK/held.txt" --workers-from "$WORK/fleet.json")"
has "--held lists a colliding ticket" "$hl" "HIMMEL-1	"
has "--held prints the overlap" "$hl" "# overlap HIMMEL-1 scripts/lib/alpha.sh with held list"

bash "$SUT" --bogus >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && pass "an unknown flag is a usage error (rc 2)" || fail "unknown flag rc=$rc"

bash "$SUT" --top 0 >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && pass "--top 0 is a usage error (rc 2)" || fail "--top 0 rc=$rc"
bash "$SUT" --top x >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && pass "--top non-numeric is a usage error (rc 2)" || fail "--top x rc=$rc"

M2="$WORK/m2/HIMMEL"; mkdir -p "$M2"
M_SAVE="$M"; M="$M2"
mk HIMMEL-20 "To Do" Highest '[]' '[]' '[]' "blocked by classifier a" "Edit scripts/lib/a1.sh."
mk HIMMEL-21 "To Do" Highest '[]' '[]' '[]' "blocked by classifier b" "Edit scripts/lib/a2.sh."
mk HIMMEL-22 "To Do" Highest '[]' '[]' '[]' "blocked by classifier c" "Edit scripts/lib/a3.sh."
mk HIMMEL-23 "To Do" High '[]' '[]' '[]' "survivor" "Edit scripts/lib/a4.sh."
mk HIMMEL-24 "To Do" Medium '[]' '[]' '["blocked by HIMMEL-9999"]' "unknown blocker" "Edit scripts/lib/a5.sh."
M="$M_SAVE"
cat > "$WORK/classify2" <<'EOF'
#!/usr/bin/env bash
for k in "$@"; do
    case "$k" in
        HIMMEL-20|HIMMEL-21|HIMMEL-22) printf '%s\tBLOCKED\tstub\n' "$k" ;;
        *) printf '%s\tLOCAL-NATIVE\tstub\n' "$k" ;;
    esac
done
EOF
chmod +x "$WORK/classify2"
ch="$(NEXT_DISPATCH_MIRROR="$M2" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --top 1 2>/dev/null)"
has "a BLOCKED first chunk does not hide a later survivor" "$ch" "LOCAL	HIMMEL-23"
lacks "a ticket with an unknown blocker is excluded" "$ch" "HIMMEL-24	"

M3="$WORK/m3/HIMMEL"; mkdir -p "$M3"
M_SAVE="$M"; M="$M3"
mk HIMMEL-30 "To Do" Highest '[]' '[]' '[]' "first on shared file" "Edit scripts/lib/shared.sh."
mk HIMMEL-31 "To Do" High '[]' '[]' '[]' "second on shared file" "Edit scripts/lib/shared.sh too."
mk HIMMEL-32 "To Do" Medium '[]' '[]' '[]' "independent" "Edit scripts/lib/other.sh."
M="$M_SAVE"
sh3="$(NEXT_DISPATCH_MIRROR="$M3" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify 2>/dev/null)"
has "the top ticket on a shared file is listed" "$sh3" "HIMMEL-30	"
has "a second ticket on the same file is not listed with it: listed, its shared file an overlap" "$sh3" "# overlap HIMMEL-31 "
has "an independent ticket is still listed" "$sh3" "HIMMEL-32	"

lu="$(run --workers-from "$WORK/no-such-fleet.json")"
has "an unreadable manifest is reported in the header" "$lu" "live workers unknown"
printf '{"schema":1,"workers":[{"doc":"%s/gone.md","label":"N2"}]}\n' "$WORK" > "$WORK/fleet-gone.json"
lg="$(run --workers-from "$WORK/fleet-gone.json")"
has "an unreadable worker doc is reported in the header" "$lg" "live workers unknown"
lacks "a readable manifest is not reported unknown" "$out" "live workers unknown"

printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}]}\n' "$WORKER" > "$WORK/fleet-w.json"
ow="$(run --workers-from "$WORK/fleet-w.json")"
has "a workers manifest still lists a free ticket" "$ow" "HIMMEL-1	"
has "a workers manifest excludes a ticket colliding with a live worker's scope: listed, its shared file an overlap" "$ow" "# overlap HIMMEL-4 "
lacks "a workers manifest is not reported unknown" "$ow" "live workers unknown"
printf '{"schema":1,"legs":[{"doc":"%s/gone.md","label":"N2"}],"workers":[{"doc":"%s","label":"N1"}]}\n' "$WORK" "$WORKER" > "$WORK/fleet-both.json"
ob="$(run --workers-from "$WORK/fleet-both.json")"
has "a manifest with both arrays reads the workers one (the colliding ticket excluded): listed, its shared file an overlap" "$ob" "# overlap HIMMEL-4 "
lacks "a manifest with both arrays is not reported unknown" "$ob" "live workers unknown"
printf '{"schema":1,"legs":[{"doc":"%s","label":"N1"}]}\n' "$WORKER" > "$WORK/fleet-legs.json"
off="$(run --workers-from "$WORK/fleet-legs.json")"
has "a legs-only manifest is reported unknown" "$off" "live workers unknown"
offw="$(run --workers-from "$WORK/fleet-w.json")"
has "a workers manifest still excludes the colliding ticket: listed, its shared file an overlap" "$offw" "# overlap $KP-4 "
lacks "a workers manifest is not reported unknown" "$offw" "live workers unknown"

M4="$WORK/m4/HIMMEL"; mkdir -p "$M4"
M_SAVE="$M"; M="$M4"
mk HIMMEL-40 "To Do" High '[]' '[]' '[]' "touches package.json" "Bump a dep in package.json."
mk HIMMEL-41 "To Do" High '[]' '[]' '[]' "touches a plugin" "Edit plugins/foo/run.sh."
M="$M_SAVE"
printf 'package.json\nplugins/foo\n' > "$WORK/held4.txt"
rh="$(NEXT_DISPATCH_MIRROR="$M4" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --held "$WORK/held4.txt" 2>/dev/null)"
has "a held root file excludes a ticket naming it: listed, its shared file an overlap" "$rh" "# overlap HIMMEL-40 "
has "a held plugins/ path excludes a ticket naming it: listed, its shared file an overlap" "$rh" "# overlap HIMMEL-41 "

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
rs="$(NEXT_DISPATCH_MIRROR="$M5" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --workers-from "$WORK/fleet5.json" 2>/dev/null)"
has "an In Progress ticket with no worker and no PR is listed as RESUME" "$rs" "RESUME	HIMMEL-50"
has "an In Review orphan is listed as RESUME" "$rs" "RESUME	HIMMEL-51"
has "a RESUME row carries the last stays-open comment line" "$rs" "last=Ticket stays open: slice 3 still owed."
lacks "an In Progress ticket with an open PR is not listed" "$rs" "HIMMEL-52	"
lacks "an In Progress ticket with a live worker is not listed" "$rs" "HIMMEL-53	"
lacks "an Epic is never a RESUME row" "$rs" "HIMMEL-54	"
lacks "a parked ticket is not listed" "$rs" "HIMMEL-55	"
lacks "a blocked-label In Progress ticket is not listed" "$rs" "HIMMEL-57	"
order5="$(printf '%s\n' "$rs" | grep -v '^#' | cut -f2 | paste -sd, -)"
[ "$order5" = "HIMMEL-50,HIMMEL-51,HIMMEL-56" ] && pass "RESUME rows rank before To Do" || fail "order5 is '$order5'"

ro="$(NEXT_DISPATCH_MIRROR="$M5" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --resume-only --owners "$KP-51" 2>/dev/null)"
has "--resume-only lists a RESUME row" "$ro" "RESUME	HIMMEL-50"
lacks "--resume-only drops a ticket named by --owners" "$ro" "HIMMEL-51	"
lacks "--resume-only lists no To Do row" "$ro" "HIMMEL-56	"
lacks "an In Progress ticket with an unresolved blocker is not listed" "$ro" "HIMMEL-58	"
rl="$(NEXT_DISPATCH_MIRROR="$M5" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --resume-only --workers-from "$WORK/no-such-fleet.json" 2>/dev/null)"
has "an unreadable manifest is reported on the RESUME read" "$rl" "live workers unknown"
lacks "an unreadable manifest lists no RESUME row" "$rl" "RESUME	"

M9="$WORK/m9/HIMMEL"; mkdir -p "$M9"
M_SAVE="$M"; M="$M9"
mk HIMMEL-60 "In Progress" Medium '[]' '[]' '[]' "orphan beside a scope-less worker" "Edit scripts/lib/s1.sh."
mk HIMMEL-61 "In Progress" Medium '[]' '[]' '[]' "owned by a scope-less worker" "Edit scripts/lib/s2.sh."
mk HIMMEL-62 "In Progress" Medium '[]' '[]' '[]' "owned by a worker whose doc is gone" "Edit scripts/lib/s3.sh."
mk HIMMEL-64 "In Progress" Medium '[]' '[]' '[]' "bundle sibling, no PR yet" "Edit scripts/lib/s4.sh."
mk HIMMEL-65 "IN CI" Medium '[]' '[]' '[]' "bundle sibling in CI, no PR" "Edit scripts/lib/s5.sh."
M="$M_SAVE"
BUNDLE9="$WORK/HIMMEL-63-N12-bundle-RESUME.md"; printf '# RESUME — HIMMEL-63 / 64 / 65 — worker N12\n\nno scope named here\n' > "$BUNDLE9"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N12"}]}\n' "$BUNDLE9" > "$WORK/fleet9c.json"
r9c="$(NEXT_DISPATCH_MIRROR="$M9" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --resume-only --workers-from "$WORK/fleet9c.json" 2>/dev/null)"
has "a scope-less bundle worker still lets an unrelated orphan list as RESUME" "$r9c" "RESUME	HIMMEL-60"
lacks "a scope-less bundle worker owns the sibling its title names (In Progress, no PR)" "$r9c" "HIMMEL-64	"
lacks "a scope-less bundle worker owns a sibling its title lists as a bare number (IN CI, no PR)" "$r9c" "HIMMEL-65	"
NOSCOPE9="$WORK/HIMMEL-61-N10-no-scope.md"; printf '# live\nno scope named here\n' > "$NOSCOPE9"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N10"}]}\n' "$NOSCOPE9" > "$WORK/fleet9.json"
r9="$(NEXT_DISPATCH_MIRROR="$M9" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --workers-from "$WORK/fleet9.json" 2>/dev/null)"
has "9321: a scope-less live worker still lists the orphan nobody owns as RESUME" "$r9" "RESUME	HIMMEL-60"
lacks "9321: the scope-less live worker owns its own key, so that ticket is no RESUME row" "$r9" "HIMMEL-61	"
has "9321: the scope-less worker still reads as unknown files on the header" "$r9" "live workers unknown"
r9o="$(NEXT_DISPATCH_MIRROR="$M9" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --resume-only --workers-from "$WORK/fleet9.json" 2>/dev/null)"
has "9321: --resume-only with a scope-less live worker lists the orphan" "$r9o" "RESUME	HIMMEL-60"
lacks "9321: --resume-only with a scope-less live worker drops the ticket it owns" "$r9o" "HIMMEL-61	"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N10"},{"doc":"%s/HIMMEL-62-N11-gone.md","label":"N11"}]}\n' "$NOSCOPE9" "$WORK" > "$WORK/fleet9b.json"
r9b="$(NEXT_DISPATCH_MIRROR="$M9" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --resume-only --workers-from "$WORK/fleet9b.json" 2>/dev/null)"
lacks "9335 flip311: a worker doc that cannot be read withholds the orphan too (N1 sets owners_unknown)" "$r9b" "RESUME	HIMMEL-60"
lacks "9321: a worker doc that cannot be read still owns the key in its name" "$r9b" "HIMMEL-62	"
M_SAVE="$M"; M="$M9"
mk HIMMEL-66 "In Progress" Medium '[]' '[]' '[]' "paren title: the head key" "Edit scripts/lib/p1.sh."
mk HIMMEL-67 "In Progress" Medium '[]' '[]' '[]' "paren title: first plus-key" "Edit scripts/lib/p2.sh."
mk HIMMEL-68 "In Progress" Medium '[]' '[]' '[]' "paren title: second plus-key" "Edit scripts/lib/p3.sh."
mk HIMMEL-69 "In Progress" Medium '[]' '[]' '[]' "predecessor title: kept" "Edit scripts/lib/p4.sh."
mk HIMMEL-70 "In Progress" Medium '[]' '[]' '[]' "predecessor title: dropped by the resume" "Edit scripts/lib/p5.sh."
mk HIMMEL-72 "In Progress" Medium '[]' '[]' '[]' "named on a Ticket line only" "Edit scripts/lib/p6.sh."
mk HIMMEL-73 "IN CI" Medium '[]' '[]' '[]' "named on a Ticket line only, in CI" "Edit scripts/lib/p7.sh."
mk HIMMEL-74 "In Progress" Medium '[]' '[]' '[]' "named on the description line only" "Edit scripts/lib/p8.sh."
mk HIMMEL-75 "In Progress" Medium '[]' '[]' '[]' "named on a Ticket line of a worker that has a Writes line" "Edit scripts/lib/p9.sh."
mk HIMMEL-76 "In Progress" Medium '[]' '[]' '[]' "unrelated orphan beside the widened owners" "Edit scripts/lib/p10.sh."
M="$M_SAVE"
PAREN9="$WORK/HIMMEL-66-N13-paren-RESUME.md"; printf '# RESUME — HIMMEL-66 (+67, +68) — worker N13\n\nno scope named here\n' > "$PAREN9"
PRED9="$WORK/HIMMEL-69-N14-pred-2026-11-05.md"; printf '# bundle — HIMMEL-69 / 70 — worker N14\n' > "$PRED9"
SUCC9="$WORK/HIMMEL-69-N14b-pred-2026-11-05-RESUME.md"; printf '# RESUME — HIMMEL-69 — worker N14b\n\n> **Prior art:** the original doc HIMMEL-69-N14-pred-2026-11-05.md (contract, scope).\n' > "$SUCC9"
TKT9="$WORK/HIMMEL-71-N15-ticket-line-2026-11-05.md"; printf '# N15 resume\n\n## Identity\n\nTicket HIMMEL-71 with HIMMEL-72, HIMMEL-73; HIMMEL-77 stays open for acceptance.\n' > "$TKT9"
DESC9="$WORK/HIMMEL-78-N16-desc-2026-11-05.md"; printf -- '---\ndescription: Resume of N16 (HIMMEL-78), prior art HIMMEL-74.\n---\n\n# N16 resume\n' > "$DESC9"
WR9="$WORK/HIMMEL-79-N17-writes-2026-11-05.md"; printf '# N17\n> **Writes:** scripts/lib/other9.sh\nTicket HIMMEL-79 with HIMMEL-75.\n' > "$WR9"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N13"},{"doc":"%s","label":"N14b"},{"doc":"%s","label":"N15"},{"doc":"%s","label":"N16"},{"doc":"%s","label":"N17"}]}\n' "$PAREN9" "$SUCC9" "$TKT9" "$DESC9" "$WR9" > "$WORK/fleet9d.json"
r9d="$(NEXT_DISPATCH_MIRROR="$M9" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --resume-only --top 40 --workers-from "$WORK/fleet9d.json" 2>/dev/null)"
has "9321: widened owners still let an unrelated orphan list as RESUME" "$r9d" "RESUME	HIMMEL-76"
lacks "9321: a parenthesised title owns its first +key" "$r9d" "HIMMEL-67	"
lacks "9321: a parenthesised title owns its second +key" "$r9d" "HIMMEL-68	"
lacks "9321: a resume owns the sibling its predecessor doc title named and the resume dropped" "$r9d" "HIMMEL-70	"
lacks "9321: a scope-less worker owns a sibling named on its Ticket line only" "$r9d" "HIMMEL-72	"
lacks "9321: a scope-less worker owns a sibling named on its Ticket line only (IN CI)" "$r9d" "HIMMEL-73	"
lacks "9321: a scope-less worker owns a key named on its description line" "$r9d" "HIMMEL-74	"
has "9321: a worker that has a Writes line does not own the keys on its Ticket line" "$r9d" "RESUME	HIMMEL-75"
SIBM9="$WORK/m9sib"; mkdir -p "$SIBM9"
SIBDOC9="$SIBM9/HIMMEL-71-N15-ticket-line-2026-11-05.md"; cp "$TKT9" "$SIBDOC9"
SIBPRED9="$SIBM9/HIMMEL-69-N14-pred-2026-11-05.md"; cp "$PRED9" "$SIBPRED9"
SIBSUCC9="$SIBM9/HIMMEL-69-N14b-pred-2026-11-05-RESUME.md"; cp "$SUCC9" "$SIBSUCC9"
SIBPAREN9="$SIBM9/HIMMEL-66-N13-paren-RESUME.md"; cp "$PAREN9" "$SIBPAREN9"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N15"},{"doc":"%s","label":"N14b"},{"doc":"%s","label":"N13"}]}\n' "$SIBDOC9" "$SIBSUCC9" "$SIBPAREN9" > "$SIBM9/HIMMEL-nextleg-2026-11-05MA-roadmap-chief.fleet.json"
printf '{"schema":1,"workers":[]}\n' > "$SIBM9/HIMMEL-nextleg-2026-11-05MB-roadmap-chief.fleet.json"
r9s="$(NEXT_DISPATCH_MIRROR="$M9" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --resume-only --top 40 --workers-from "$SIBM9/HIMMEL-nextleg-2026-11-05MB-roadmap-chief.fleet.json" 2>/dev/null)"
has "9321: a sibling chief's widened owners still let an unrelated orphan list" "$r9s" "RESUME	HIMMEL-76"
lacks "9321: a sibling chief's parenthesised title owns its +key" "$r9s" "HIMMEL-68	"
lacks "9321: a sibling chief's resume owns the key its predecessor title named" "$r9s" "HIMMEL-70	"
lacks "9321: a sibling chief's scope-less worker owns a Ticket-line sibling" "$r9s" "HIMMEL-73	"
: > "$GH_FAIL"
rf="$(NEXT_DISPATCH_MIRROR="$M5" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --resume-only 2>/dev/null)"
rm -f "$GH_FAIL"
has "a failed open-PR read is reported on the RESUME read" "$rf" "open PRs unknown"
lacks "a failed open-PR read lists no RESUME row" "$rf" "RESUME	"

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
printf '4300\tfix(x): [HIMMEL-70] merged\tfix/himmel-70-m\n4301\tfix(x): [HIMMEL-73] merged\tfix/himmel-73-m\n4302\tfix(x): [HIMMEL-71] earlier\tfix/himmel-71-e\n4303\tfix(x): [HIMMEL-740] lookalike\tfix/himmel-740-l\n4304\tfix(x): [HIMMEL-75] story merged\tfix/himmel-75-m\n' > "$MERGED_TSV"
printf '4310\tfix(x): [HIMMEL-71] open\tfix/himmel-71-o\n' > "$PRS_TSV"
rc6() { NEXT_DISPATCH_MIRROR="$M6" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --resume-only --workers-from "$WORK/fleet6.json" 2>/dev/null; }
: > "$GH_ARGS"
r6="$(rc6)"
gh_repos="$(grep -o -e '--repo [^ ]*' "$GH_ARGS" | sort -u)"
merged_repos="$(grep -e '--state merged' "$GH_ARGS" | grep -o -e '--repo [^ ]*' | sort -u)"
if [ "$gh_repos" = "--repo yotamleo-org/Himmel" ] && [ "$merged_repos" = "--repo yotamleo-org/Himmel" ]; then pass "every gh read, the merged search included, names the canonical repo slug"
else fail "every gh read, the merged search included, names the canonical repo slug (got: ${gh_repos//$'\n'/ } / merged: ${merged_repos//$'\n'/ })"; fi
has "an IN CI ticket with a merged PR and no worker is a MERGED-NOT-CLOSED row" "$r6" "MERGED-NOT-CLOSED	HIMMEL-70"
lacks "an IN CI ticket with an open PR is not listed (even with an earlier merged one)" "$r6" "HIMMEL-71	"
has "an IN CI ticket with no PR is a RESUME row" "$r6" "RESUME	HIMMEL-72"
lacks "an IN CI ticket with a live worker is not listed" "$r6" "HIMMEL-73	"
has "a merged PR citing a lookalike key does not close the ticket" "$r6" "RESUME	HIMMEL-74"
has "an IN CI Story with a merged PR is a MERGED-NOT-CLOSED row" "$r6" "MERGED-NOT-CLOSED	HIMMEL-75"
lacks "an IN CI Story with a merged PR is not a RESUME row" "$r6" "RESUME	HIMMEL-75"
: > "$MERGED_FAIL"
r6f="$(rc6)"
rm -f "$MERGED_FAIL"
has "a failed merged-PR read is reported" "$r6f" "merged PRs unknown"
lacks "a failed merged-PR read lists no IN CI row" "$r6f" "HIMMEL-7"
: > "$MERGED_TSV"
printf '4242\tfix(x): an outside change to a held file\tcontributor/pr-held\ttrue\t2026-01-01T00:00:00Z\n4243\tfix(x): [HIMMEL-7] already started\tfix/himmel-7-started\n4244\tfix(x): [HIMMEL-52] in review\tfix/himmel-52-y\n' > "$PRS_TSV"

W="$WORK/ts/workers"; mkdir -p "$W"
MW="$WORK/mw/HIMMEL"; mkdir -p "$MW"
M_SAVE="$M"; M="$MW"
mk HIMMEL-60 "To Do" Medium '[]' '[]' '[]' "wrapped with a brief" "Edit scripts/lib/w1.sh."
mk HIMMEL-61 "To Do" Highest '[]' '[]' '[]' "plain to do" "Edit scripts/lib/w2.sh."
mk HIMMEL-62 "To Do" High '["held"]' '[]' '[]' "wrapped and held" "Edit scripts/lib/w3.sh."
mk HIMMEL-63 "In Review" High '[]' '[]' '[]' "done write pending" "Edit scripts/lib/w4.sh."
mk HIMMEL-64 "To Do" High '[]' '[]' '[]' "wrapped without a brief" "Edit scripts/lib/w5.sh."
mk HIMMEL-65 "To Do" High '[]' '[]' '[]' "merged, mirror still To Do" "Edit scripts/lib/w6.sh."
M="$M_SAVE"
printf '{"key":"HIMMEL-60","state":"wrapped","resume_brief":"/x/HIMMEL-60-RESUME.md"}\n' > "$W/HIMMEL-60.json"
printf '{"key":"HIMMEL-62","state":"wrapped","resume_brief":"/x/HIMMEL-62-RESUME.md"}\n' > "$W/HIMMEL-62.json"
printf '{"key":"HIMMEL-64","state":"wrapped"}\n' > "$W/HIMMEL-64.json"
printf '{"ts":"t","event":"merge","key":"HIMMEL-63","contract":"yes","result":"miss","stage":"transition"}\n{"ts":"t","event":"merge","key":"HIMMEL-65","contract":"yes","result":"ok"}\n' > "$WORK/ts/status-events.jsonl"
rw="$(NEXT_DISPATCH_MIRROR="$MW" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --workers-dir "$W" --workers-from "$WORK/fleet5.json" 2>/dev/null)"
has "a wrapped To Do with a resume brief is a RESUME row" "$rw" "RESUME	HIMMEL-60"
has "the RESUME row carries the resume brief" "$(printf '%s\n' "$rw" | grep "$KP-60	")" "brief=/x/HIMMEL-60-RESUME.md"
lacks "a wrapped To Do is never also an ordinary To Do row" "$rw" "LOCAL	HIMMEL-60"
lacks "a held wrapped To Do is not offered" "$rw" "HIMMEL-62	"
lacks "a ticket whose Done write is pending is never a RESUME row" "$rw" "HIMMEL-63	"
has "a wrapped To Do without a brief stays an ordinary To Do row" "$rw" "LOCAL	HIMMEL-64"
lacks "a To Do ticket whose contract=yes merge is recorded is never dispatched" "$rw" "HIMMEL-65	"
orderw="$(printf '%s\n' "$rw" | grep -v '^#' | cut -f2 | paste -sd, -)"
[ "$orderw" = "HIMMEL-60,HIMMEL-61,HIMMEL-64" ] && pass "a wrapped RESUME row ranks before To Do" || fail "orderw is '$orderw'"
rd="$(TICKET_STATUS_STATE_DIR="$WORK/ts" NEXT_DISPATCH_MIRROR="$MW" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --resume-only --workers-from "$WORK/fleet5.json" 2>/dev/null)"
has "the workers dir defaults to the status state dir's" "$rd" "RESUME	HIMMEL-60"

M6="$WORK/jira-mirror6/HIMMEL"; mkdir -p "$M6"
M_SAVE="$M"; M="$M6"
mk HIMMEL-70 "To Do" High '[]' '[]' '[]' "WSL station triage" "Edit scripts/lib/p70.sh only."
mk HIMMEL-71 "To Do" High '["windows-removal"]' '[]' '[]' "WSL station triage removal" "Edit scripts/lib/p71.sh only."
mk HIMMEL-72 "To Do" High '[]' '[]' '[]' "Handle Windows cwd separators" "Edit scripts/lib/p72.sh only."
mk HIMMEL-73 "To Do" High '[]' '[]' '[]' "cap the context window" "Edit scripts/lib/p73.sh only."
mk HIMMEL-74 "To Do" High '[]' '[]' '[]' "Windowed rate limit" "Edit scripts/lib/p74.sh only."
mk HIMMEL-75 "To Do" High '[]' '[]' '[]' "Close WRAPPED chief windows and worker windows" "Edit scripts/lib/p75.sh only."
mk HIMMEL-76 "To Do" High '[]' '[]' '[]' "Spread work over 5-hour windows" "Edit scripts/lib/p76.sh only."
mk HIMMEL-77 "To Do" High '[]' '[]' '[]' "Trim the context-windows report" "Edit scripts/lib/p77.sh only."
M="$M_SAVE"
pw="$(NEXT_DISPATCH_MIRROR="$M6" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --no-classify 2>/dev/null)"; pw_rc=$?
[ "$pw_rc" = 0 ] && pass "the platform-filter run exits 0" || fail "platform-filter run rc=$pw_rc"
lacks "a WSL candidate is omitted" "$pw" "HIMMEL-70	"
lacks "a Windows candidate is omitted" "$pw" "HIMMEL-72	"
has "a windows-removal labelled candidate is kept" "$pw" "HIMMEL-71	"
has "a 'context window' title is kept" "$pw" "HIMMEL-73	"
has "a 'Windowed' title is kept" "$pw" "HIMMEL-74	"
has "a 'chief windows' title is kept" "$pw" "HIMMEL-75	"
has "a '5-hour windows' title is kept" "$pw" "HIMMEL-76	"
has "a 'context-windows' title is kept" "$pw" "HIMMEL-77	"
has "the skipped line counts and names the skipped keys" "$pw" "# skipped 2 windows/wsl ticket(s): HIMMEL-70 HIMMEL-72"
pw0="$(run --workers-from "$WORK/fleet.json")"; pw0_rc=$?
[ "$pw0_rc" = 0 ] && pass "the unrelated run exits 0" || fail "unrelated run rc=$pw0_rc"
lacks "no skipped line when nothing matched" "$pw0" "# skipped"

NF="$WORK/nopat"; mkdir -p "$NF/scripts/handover/chief-kit" "$NF/scripts/lib"
for nf_lib in fleet_runtime.py gh-quota.sh gh-graphql-budget.sh prim.sh timeout-bin.sh canon-path.sh pr_remainder.py delivered.py; do
    cp "$(dirname "$SUT")/../../lib/$nf_lib" "$NF/scripts/lib/$nf_lib"
done
cp "$SUT" "$NF/scripts/handover/chief-kit/next-dispatchable.sh"
cp "$HERE/proof_staging.py" "$NF/scripts/handover/chief-kit/proof_staging.py"
cp "$HERE/../proof_staging.py" "$NF/scripts/handover/proof_staging.py"
env -u HIMMEL_QUOTA_DIR NEXT_DISPATCH_MIRROR="$M6" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$NF/scripts/handover/chief-kit/next-dispatchable.sh" --no-classify >/dev/null 2>&1; nf_rc=$?
[ "$nf_rc" = 2 ] && pass "a missing pattern file exits 2" || fail "missing pattern file rc=$nf_rc"

M7="$WORK/jira-mirror7/HIMMEL"; mkdir -p "$M7"
M_SAVE="$M"; M="$M7"
mk HIMMEL-140 "To Do" Medium '[]' '["v1.0.1"]' '[]' "tier4 early version" "Edit scripts/lib/q1.sh only."
mk HIMMEL-141 "To Do" Highest '[]' '["v1.0.2"]' '[]' "tier5 later version" "Edit scripts/lib/q2.sh only."
mk HIMMEL-130 "To Do" Medium '["security"]' '["v1.0.1"]' '[]' "tier3 security label" "Edit scripts/lib/q3.sh only."
mk HIMMEL-131 "To Do" High '[]' '["v1.0.1"]' '[]' "tier3 high bug" "Edit scripts/lib/q4.sh only."
retype "$M7/HIMMEL-131.md" Bug
mk HIMMEL-132 "To Do" Medium '[]' '[]' '[]' "medium bug is not tier3" "Edit scripts/lib/q5.sh only."
retype "$M7/HIMMEL-132.md" Bug
mk HIMMEL-120 "To Do" Low '["operator-directed"]' '["v1.0.1"]' '[]' "tier2 operator directed" "Edit scripts/lib/q6.sh only."
mk HIMMEL-110 "To Do" Low '["must-v1.0.1"]' '[]' '[]' "tier1 by label" "Edit scripts/lib/q7.sh only."
mk HIMMEL-111 "To Do" Low '[]' '[]' '[]' "tier1 second on the line" "Edit scripts/lib/q8.sh only."
mk HIMMEL-112 "To Do" Low '[]' '[]' '[]' "tier1 first on the line" "Edit scripts/lib/q9.sh only."
mk HIMMEL-113 "To Do" Low '[]' '[]' '[]' "listed but cloud only" "Edit scripts/lib/q10.sh only."
mk HIMMEL-150 "In Progress" Low '[]' '[]' '[]' "orphan in progress" "Edit scripts/lib/q11.sh only."
mk HIMMEL-170 "To Do" Low '[]' '[]' '[]' "named only in a bracket" "Edit scripts/lib/q12.sh only."
mk HIMMEL-171 "To Do" Low '[]' '[]' '[]' "part of a dotted number" "Edit scripts/lib/q13.sh only."
M="$M_SAVE"
printf 'v1.0.1\tfalse\t\nv1.0.2\tfalse\t\n' > "$WORK/jira-mirror7/HIMMEL.versions.tsv"
CDOC="$WORK/chief-doc.md"
printf '# chief\n\n## Live state\n\nlegs: none\npriority: K1 | 112 SCORECARD | 111 113(CLOUD) | 9999\nqueue: none\n\n## Later\n\npriority: 140\n' > "$CDOC"
run7() { NEXT_DISPATCH_MIRROR="$M7" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify "$@" 2>/dev/null; }
o7="$(run7 --top 20 --doc "$CDOC" | grep -v '^#' | grep -v '^RESUME' | cut -f2 | paste -sd, -)"
[ "$o7" = "HIMMEL-131,HIMMEL-120,HIMMEL-130,HIMMEL-140,HIMMEL-112,HIMMEL-111,HIMMEL-110,HIMMEL-141,HIMMEL-132,HIMMEL-170,HIMMEL-171" ] && pass "one ticket per tier on shuffled input comes out in band order, tier order inside a band" || fail "tier order is '$o7'"
lacks "a (CLOUD) entry on the priority line is excluded from local output" "$o7" "HIMMEL-113"
o7b="$(run7 --doc "$CDOC" --priority-pool-only --owners "$KP-999" | grep -v '^#' | cut -f2 | paste -sd, -)"
[ "$o7b" = "HIMMEL-131,HIMMEL-120,HIMMEL-130,HIMMEL-140,HIMMEL-112,HIMMEL-111,HIMMEL-110" ] && pass "--priority-pool-only lists tiers 1-4 only, the earliest version before versionless pool rows; a later version stays out" || fail "pool-only is '$o7b'"
lacks "--priority-pool-only prints no RESUME row" "$(run7 --doc "$CDOC" --priority-pool-only)" "RESUME"$'\t'
printf '# chief\n\n## Live state\n\n**priority:** K1 | 112 SCORECARD | 111 113 (CLOUD) | [PR 170] since 10.171\nqueue: none\n' > "$WORK/chief-doc-bold.md"
o7d="$(run7 --doc "$WORK/chief-doc-bold.md" --priority-pool-only --owners "$KP-999" | grep -v '^#' | cut -f2 | paste -sd, -)"
[ "$o7d" = "HIMMEL-131,HIMMEL-120,HIMMEL-130,HIMMEL-140,HIMMEL-112,HIMMEL-111,HIMMEL-110" ] && pass "a bold **priority:** line with '113 (CLOUD)' and bracketed or dotted numbers ranks as written" || fail "bold-line pool is '$o7d'"
o7c="$(run7 --priority-pool-only --owners "$KP-999" |grep -v '^#' | cut -f2 | paste -sd, -)"
[ "$o7c" = "HIMMEL-131,HIMMEL-120,HIMMEL-130,HIMMEL-140,HIMMEL-110" ] && pass "without --doc the pool is the labels, tiers 2-3 and the rest of the earliest version" || fail "no-doc pool is '$o7c'"
M31="$WORK/jira-mirror31/HIMMEL"; mkdir -p "$M31"
M_SAVE="$M"; M="$M31"
mk HIMMEL-310 "To Do" Low '["must-v2.0.0"]' '[]' '[]' "must label of the current version" "Edit scripts/lib/m1.sh only."
mk HIMMEL-311 "To Do" Low '["must-v1.1.3"]' '[]' '[]' "must label of another version" "Edit scripts/lib/m2.sh only."
mk HIMMEL-312 "To Do" Low '["must-v2.0.1"]' '[]' '[]' "must label of a later version" "Edit scripts/lib/m3.sh only."
M="$M_SAVE"
printf 'v2.0.0\tfalse\t\nv2.0.1\tfalse\t\n' > "$WORK/jira-mirror31/HIMMEL.versions.tsv"
o31="$(NEXT_DISPATCH_MIRROR="$M31" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --priority-pool-only --owners "$KP-999" 2>/dev/null | grep -v '^#' | cut -f2 | paste -sd, -)"
[ "$o31" = "HIMMEL-310" ] && pass "only the must label of the current version is tier 1; another version's must label stays out of the pool" || fail "must-label pool is '$o31'"
M8="$WORK/jira-mirror8/HIMMEL"; mkdir -p "$M8"
M_SAVE="$M"; M="$M8"
mk HIMMEL-160 "To Do" Highest '[]' '["v1.0.1"]' '[]' "only tier5" "Edit scripts/lib/w1.sh only."
M="$M_SAVE"
e8="$(NEXT_DISPATCH_MIRROR="$M8" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --priority-pool-only --owners "$KP-999" 2>/dev/null)"; e8_rc=$?
[ "$e8_rc" = 0 ] && pass "an empty pool exits 0" || fail "empty pool rc=$e8_rc"
has "an empty pool prints POOL-EMPTY" "$e8" "POOL-EMPTY"
lacks "an empty pool prints no dispatchable ticket row" "$(printf '%s\n' "$e8" | grep -v '^NEXT-TIER')" "HIMMEL-160"
M9="$WORK/jira-mirror9/HIMMEL"; mkdir -p "$M9"
M_SAVE="$M"; M="$M9"
mk HIMMEL-20 "To Do" Low '["operator-directed"]' '[]' '[]' "pool ticket the classifier blocks" "Edit scripts/lib/w2.sh only."
M="$M_SAVE"
e9="$(NEXT_DISPATCH_MIRROR="$M9" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --priority-pool-only --owners "$KP-999" 2>/dev/null)"
has "a pool whose tickets are all classified BLOCKED prints POOL-EMPTY" "$e9" "POOL-EMPTY"

M11="$WORK/jira-mirror11/HIMMEL"; mkdir -p "$M11"
M_SAVE="$M"; M="$M11"
mk HIMMEL-401 "In Progress" Low '[]' '[]' '[]' "resume keyed first on the line" "Edit scripts/lib/s1.sh only."
mk HIMMEL-402 "To Do" Low '[]' '[]' '[]' "todo keyed second on the line" "Edit scripts/lib/s2.sh only."
mk HIMMEL-403 "In Progress" Low '["operator-directed"]' '[]' '[]' "resume tier 2" "Edit scripts/lib/s3.sh only."
mk HIMMEL-404 "To Do" Low '["operator-directed"]' '[]' '[]' "todo tier 2" "Edit scripts/lib/s4.sh only."
mk HIMMEL-405 "In Progress" Low '[]' '[]' '[]' "resume tier 5 is not pool" "Edit scripts/lib/s5.sh only."
mk HIMMEL-406 "In Progress" Low '[]' '[]' '[]' "resume keyed cloud with a space" "Edit scripts/lib/s6.sh only."
mk HIMMEL-407 "To Do" Low '[]' '[]' '[]' "todo keyed cloud with a space" "Edit scripts/lib/s7.sh only."
mk HIMMEL-408 "To Do" Low '[]' '[]' '[]' "keyed on a bold priority line" "Edit scripts/lib/s8.sh only."
mk HIMMEL-409 "To Do" Low '[]' '[]' '[]' "keyed only under a later heading" "Edit scripts/lib/s9.sh only."
mk HIMMEL-410 "In Progress" Low '[]' '[]' '[]' "resume keyed with a worker" "Edit scripts/lib/s10.sh only."
mk HIMMEL-411 "To Do" Low '[]' '[]' '[]' "named only in a plus annotation" "Edit scripts/lib/s11.sh only."
mk HIMMEL-412 "To Do" Low '[]' '[]' '[]' "named only in a bare annotation" "Edit scripts/lib/s12.sh only."
mk HIMMEL-413 "To Do" Low '[]' '[]' '[]' "keyed head of an annotated entry" "Edit scripts/lib/s13.sh only."
mk HIMMEL-414 "To Do" Low '[]' '[]' '[]' "second number of a plus run" "Edit scripts/lib/s14.sh only."
mk HIMMEL-415 "To Do" Low '[]' '[]' '[]' "bare number in a paren with no plus" "Edit scripts/lib/s15.sh only."
mk HIMMEL-416 "To Do" Low '[]' '[]' '[]' "prefixed key inside a paren" "Edit scripts/lib/s16.sh only."
M="$M_SAVE"
LEG11="$WORK/HIMMEL-410-N11-live.md"; printf '> **Writes:** none named\n# live\n' > "$LEG11"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N11"}]}\n' "$LEG11" > "$WORK/fleet11.json"
run11() { NEXT_DISPATCH_MIRROR="$M11" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify "$@" 2>/dev/null; }
D11="$WORK/chief-doc11.md"
printf '# chief\n\n## Live state\n\npriority: 401 402 406 407(CLOUD) | 410 413(NOTE +411 and 2026 plan)\n' > "$D11"
rows11() { grep -v '^#' | cut -f1,2 | tr '\t' ':' | paste -sd, -; }
o11="$(run11 --doc "$D11" --workers-from "$WORK/fleet11.json" --priority-pool-only | rows11)"
[ "$o11" = "RESUME:HIMMEL-401,RESUME:HIMMEL-406,LOCAL:HIMMEL-402,LOCAL:HIMMEL-413,LOCAL:HIMMEL-411,RESUME:HIMMEL-403,LOCAL:HIMMEL-404" ] && pass "pool-only: tier 1-3 RESUME rows lead their tier's To Do rows" || fail "pool-only with RESUME is '$o11'"
lacks "pool-only: a tier-5 In Progress ticket is not a pool row" "$o11" "HIMMEL-405"
lacks "pool-only: a worker-less pool key with a live worker is not a RESUME row" "$o11" "HIMMEL-410"
lacks "pool-only: a 'NNN (CLOUD)' To Do ticket is excluded" "$o11" "HIMMEL-407"
printf '# chief\n\n## Live state\n\n**priority:** 408 | 407 (CLOUD) 406 (CLOUD)\n\n## Later\n\npriority: 409\n' > "$D11"
b11="$(run11 --doc "$D11" --workers-from "$WORK/fleet11.json" --priority-pool-only | rows11)"
[ "$b11" = "LOCAL:HIMMEL-408,RESUME:HIMMEL-403,LOCAL:HIMMEL-404" ] && pass "a bold **priority:** line is read, a 'NNN (CLOUD)' token is excluded, a priority: under a later heading is not" || fail "bold-line pool is '$b11'"
printf '# chief\n\n## Live state\n\npriority: 413(NOTE +411 414) 400(verify 415 HIMMEL-416) 412x\n' > "$D11"
p11="$(run11 --doc "$D11" --workers-from "$WORK/fleet11.json" --priority-pool-only | rows11)"
has "a number right after a plus inside parens is a key" "$p11" "HIMMEL-411"
has "every number from a plus to the closing paren is a key" "$p11" "HIMMEL-414"
lacks "a bare number inside parens with no plus is not a key" "$p11" "HIMMEL-415"
has "a HIMMEL-NNNN inside parens is a key" "$p11" "HIMMEL-416"
lacks "a key glued to letters is not a key" "$p11" "HIMMEL-412"
printf '# chief\n\n## Live state\n\npriority: 402\n' > "$D11"
e11="$(NEXT_DISPATCH_MIRROR="$M11" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --doc "$D11" --top 1 --workers-from "$WORK/fleet11.json" --priority-pool-only 2>/dev/null | rows11)"
[ "$e11" = "LOCAL:HIMMEL-402" ] && pass "pool-only: --top caps RESUME and To Do rows together" || fail "top-capped pool is '$e11'"
r11="$(NEXT_DISPATCH_MIRROR="$M11" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --doc "$D11" --workers-from "$WORK/fleet11.json" --priority-pool-only --resume-only 2>/dev/null | rows11)"
[ "$r11" = "RESUME:HIMMEL-403" ] && pass "pool-only with --resume-only prints only RESUME rows and no POOL-EMPTY" || fail "pool-only resume-only is '$r11'"
M12="$WORK/jira-mirror12/HIMMEL"; mkdir -p "$M12"
M_SAVE="$M"; M="$M12"
mk HIMMEL-420 "In Progress" Low '["must-v1.0.1"]' '[]' '[]' "only a worker-less pool ticket" "Edit scripts/lib/t1.sh only."
M="$M_SAVE"
printf 'v1.0.1\tfalse\t\n' > "$WORK/jira-mirror12/HIMMEL.versions.tsv"  # the must label names the current version, so the mirror needs one
x12="$(NEXT_DISPATCH_MIRROR="$M12" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --priority-pool-only --owners "$KP-999" 2>/dev/null)"
has "pool-only: a worker-less pool ticket alone is a RESUME row" "$x12" "RESUME	HIMMEL-420"
lacks "pool-only: a pool with only a RESUME row is not POOL-EMPTY" "$x12" "POOL-EMPTY"
n12="$(NEXT_DISPATCH_MIRROR="$M12" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --priority-pool-only 2>"$WORK/n12.err")"
lacks "pool-only: no worker source (no --owners, no --workers-from) offers no RESUME row" "$n12" "RESUME"$'\t'
has "pool-only: no worker source says why on stderr" "$(cat "$WORK/n12.err")" "no worker source"
printf '# chief\n\n## Live state\n\nnothing here\n\n## Later\n\npriority: 408\n' > "$D11"
l11="$(run11 --doc "$D11" --workers-from "$WORK/fleet11.json" --priority-pool-only | rows11)"
lacks "a priority: line only under a later heading keys nothing" "$l11" "HIMMEL-408"
mkdir -p "$WORK/cl11"; printf '# chief\n\n## Live state\n\npriority: 401 402\n' > "$WORK/cl11/doc.md"
printf '%s\tHIMMEL-401\tsess\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$WORK/cl11/cloud-sessions.tsv"
c11="$(run11 --doc "$WORK/cl11/doc.md" --workers-from "$WORK/fleet11.json" --priority-pool-only | rows11)"
lacks "pool-only: a cloud-owned In Progress ticket is not offered" "$c11" "HIMMEL-401"
printf '%s\tHIMMEL-401\tsess\n' "2020-01-01T00:00:00Z" > "$WORK/cl11/cloud-sessions.tsv"
c11b="$(run11 --doc "$WORK/cl11/doc.md" --workers-from "$WORK/fleet11.json" --priority-pool-only | rows11)"
lacks "pool-only: a 2020 cloud row with no end event still owns its ticket" "$c11b" "RESUME:HIMMEL-401"
M13="$WORK/jira-mirror13/HIMMEL"; mkdir -p "$M13"
M_SAVE="$M"; M="$M13"
mk HIMMEL-421 "In Progress" Low '["must-v1.0.1"]' '[]' '[]' "port the hook to powershell" "Edit scripts/lib/u1.sh only."
mk HIMMEL-422 "In Progress" Low '["must-v1.0.1","residual-depth-1"]' '[]' '[]' "a residual one" "Edit scripts/lib/u2.sh only."
mk HIMMEL-423 "In Progress" Low '["must-v1.0.1"]' '[]' '[]' "an ordinary pool ticket" "Edit scripts/lib/u3.sh only."
M="$M_SAVE"
printf 'v1.0.1\tfalse\t\n' > "$WORK/jira-mirror13/HIMMEL.versions.tsv"  # the must label names the current version, so the mirror needs one
f13="$(NEXT_DISPATCH_MIRROR="$M13" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --priority-pool-only --owners "$KP-999" 2>/dev/null)"
lacks "pool-only: a dropped-platform In Progress ticket is not a RESUME row" "$f13" "HIMMEL-421"
has "pool-only: a residual-depth In Progress ticket stays a RESUME row, started work stays dispatchable" "$f13" "RESUME	$KP-422"
has "pool-only: an ordinary worker-less pool ticket is still a RESUME row" "$f13" "RESUME	HIMMEL-423"

has "a pool shorter than the free slots prints pool=<n>/<slots>,LOW" "$(run7 --doc "$CDOC" --priority-pool-only --owners "$KP-999" --top 8)" "pool=7/8,LOW"
p10="$(run7 --doc "$CDOC" --priority-pool-only --owners "$KP-999" --top 4)"
has "a pool that fills the slots prints pool=<n>/<slots>" "$p10" "pool=4/4"
lacks "a pool that fills the slots is not LOW" "$p10" "LOW"
e10="$(NEXT_DISPATCH_MIRROR="$M8" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --priority-pool-only --owners "$KP-999" --top 8 2>/dev/null)"
has "an empty pool prints pool=0/<slots>,LOW" "$e10" "pool=0/8,LOW"
has "an empty pool lists the next-tier candidate on a NEXT-TIER row" "$e10" "NEXT-TIER	HIMMEL-160"

M30="$WORK/jira-mirror30/HIMMEL"; mkdir -p "$M30"
M_SAVE="$M"; M="$M30"
mk HIMMEL-801 "To Do" Low '[]' '["v1.0.1"]' '[]' "unlabelled current version" "Edit scripts/lib/cv1.sh only."
mk HIMMEL-802 "To Do" Highest '[]' '["v1.0.2"]' '[]' "later version" "Edit scripts/lib/cv2.sh only."
mk HIMMEL-803 "To Do" Low '["ps3-blocker"]' '["v1.0.1"]' '[]' "labelled current version" "Edit scripts/lib/cv3.sh only."
mk HIMMEL-804 "To Do" Medium '[]' '[]' '[]' "versionless" "Edit scripts/lib/cv4.sh only."
mk HIMMEL-805 "To Do" Low '[]' '["v1.0.1"]' '["blocked by HIMMEL-806"]' "current version, blocked by an open ticket" "Edit scripts/lib/cv5.sh only."
mk HIMMEL-806 "In Progress" Low '[]' '["v1.0.1"]' '[]' "the open blocker" "Edit scripts/lib/cv6.sh only."
M="$M_SAVE"
printf 'v1.0.1\tfalse\t\nv1.0.2\tfalse\t\n' > "$WORK/jira-mirror30/HIMMEL.versions.tsv"
printf '# chief\n\n## Live state\n\npriority: \n' > "$WORK/chief-doc30.md"
run30() { NEXT_DISPATCH_MIRROR="$M30" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify "$@" 2>/dev/null; }
o30="$(run30 --doc "$WORK/chief-doc30.md" --priority-pool-only --owners "$KP-806" --top 7 --dispositions)"
r30="$(printf '%s\n' "$o30" | grep -v '^#' | grep -v '^POOL-EMPTY' | cut -f1,2 | tr '\t' ':' | paste -sd, -)"
[ "$r30" = "LOCAL:HIMMEL-803,LOCAL:HIMMEL-801" ] && pass "(8134) an unlabelled current-version To Do ticket is a pool row after the labelled one, with an empty priority line" || fail "(8134) pool is '$r30'"
lacks "(8134) the current-version ticket is not dropped as outside the priority pool" "$(printf '%s\n' "$o30" | grep "^# disposition $KP-801 ")" "outside the priority pool"
lacks "(8134) a later-version ticket is not offered while the current version has work" "$r30" "HIMMEL-802"
lacks "(8134) a versionless ticket is not offered while the current version has work" "$r30" "HIMMEL-804"
lacks "(8134) a current-version ticket blocked by an open ticket is not offered" "$r30" "HIMMEL-805"
has "(8134) the pool count reads the current-version row" "$o30" "pool=2/7,LOW"

M10="$WORK/jira-mirror10/HIMMEL"; mkdir -p "$M10"
M_SAVE="$M"; M="$M10"
mk HIMMEL-300 "To Do" Medium '[]' '["v1.0.1"]' '[]' "operator work" "Edit scripts/lib/rd0.sh only."
mk HIMMEL-301 "To Do" Medium '["residual-depth-0"]' '["v1.0.1"]' '[]' "explicit depth 0" "Edit scripts/lib/rd0b.sh only."
mk HIMMEL-302 "To Do" Medium '["residual-depth-1"]' '["v1.0.1"]' '[]' "depth one residual" "Edit scripts/lib/rd1.sh only."
mk HIMMEL-303 "To Do" Medium '["residual-depth-2"]' '["v1.0.1"]' '[]' "depth two residual" "Edit scripts/lib/rd2.sh only."
M="$M_SAVE"
RDOC="$WORK/chief-rd.md"
printf '# chief\n\n## Live state\n\n- residual-must HIMMEL-302 (security)\n' > "$RDOC"
RDOC_NONE="$WORK/chief-rd-none.md"
printf '# chief\n\n## Live state\n\n- priority: 300\n' > "$RDOC_NONE"
rdrun() { NEXT_DISPATCH_MIRROR="$M10" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" --classify "$@" 2>/dev/null; }
r1="$(rdrun --doc "$RDOC_NONE")"
has "residual-depth: a ticket with no depth label is listed" "$r1" "HIMMEL-300"
has "residual-depth: depth 0 is listed" "$r1" "HIMMEL-301"
lacks "residual-depth: depth 1 without a residual-must ruling is excluded" "$r1" "HIMMEL-302"
lacks "residual-depth: depth 2 without a ruling is excluded" "$r1" "HIMMEL-303"
r2="$(rdrun --doc "$RDOC")"
has "residual-depth: depth 1 with a residual-must ruling is listed" "$r2" "HIMMEL-302"
lacks "residual-depth: a residual-must for depth 1 does not release depth 2" "$r2" "HIMMEL-303"
r3="$(rdrun)"
lacks "residual-depth: with no --doc, depth 1 is excluded" "$r3" "HIMMEL-302"
printf '# chief\n\n- residual-must HIMMEL-303 (data loss)\n' > "$RDOC"
r4="$(rdrun --doc "$RDOC")"
has "residual-depth: a residual-must ruling releases a depth-2 ticket too" "$r4" "HIMMEL-303"
printf '# chief\n\n## Results\n\n- 07:12 residual-must HIMMEL-302 (security)\n' > "$RDOC"
r5="$(rdrun --doc "$RDOC")"
has "residual-depth: an append-results timestamped residual-must bullet admits its ticket" "$r5" "HIMMEL-302"
lacks "residual-depth: a timestamped residual-must bullet does not release another ticket" "$r5" "HIMMEL-303"

M14="$WORK/jira-mirror14/HIMMEL"; mkdir -p "$M14"
M_SAVE="$M"; M="$M14"
for n in 1 2 3 4 5 6; do mk "HIMMEL-40$n" "To Do" Medium '[]' '["v1.0.1"]' '[]' "pool work $n" "Edit scripts/lib/cls$n.sh only."; done
M="$M_SAVE"
DOC14="$WORK/console14.md"
printf '# chief\n\n## Live state\n\n- priority: 401 402 403 404 405 406\n' > "$DOC14"
cat > "$WORK/classify14" <<'EOF'
#!/usr/bin/env bash
printf 'S\n' >> "$CLASSIFY_LOG"
for _ in $(seq 100); do [ "$(grep -c '^S$' "$CLASSIFY_LOG")" -ge 2 ] && break; sleep 0.1; done
for k in "$@"; do
    printf 'K\n' >> "$CLASSIFY_LOG"
    if [ "$k" = HIMMEL-401 ] && [ -f "$REFUSE_401" ]; then printf '%s\tBLOCKED\tstub\n' "$k"; else printf '%s\tLOCAL-NATIVE\tstub\n' "$k"; fi
done
printf 'E\n' >> "$CLASSIFY_LOG"
EOF
chmod +x "$WORK/classify14"
export CLASSIFY_LOG="$WORK/classify14.log" REFUSE_401="$WORK/refuse401"; : > "$CLASSIFY_LOG"
run14() { NEXT_DISPATCH_MIRROR="$M14" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify14" bash "$SUT" --classify --doc "$DOC14" --priority-pool-only --owners "$KP-999" --top 2 2>/dev/null | cut -f2 | grep '^HIMMEL' | tr '\n' ' '; }
o14="$(run14)"
keys14="$(grep -c '^K$' "$CLASSIFY_LOG")"; calls14="$(grep -c '^S$' "$CLASSIFY_LOG")"
peak14="$(awk '/^S$/{c++; if(c>m)m=c} /^E$/{c--} END{print m+0}' "$CLASSIFY_LOG")"
[ "$keys14" -ge 2 ] && [ "$keys14" -le 4 ] && pass "classify sees 2..2*--top keys ($keys14)" || fail "classify saw $keys14 keys for --top 2"
[ "$calls14" -eq 2 ] && [ "$peak14" -eq 2 ] && pass "classify makes at most 2 calls, at most 2 in flight (calls=$calls14 peak=$peak14)" || fail "classify calls=$calls14 peak=$peak14"
[ "$o14" = "HIMMEL-401 HIMMEL-402 " ] && pass "parallel classify keeps rank order" || fail "rank order wrong: $o14"
: > "$REFUSE_401"; : > "$CLASSIFY_LOG"
o14="$(run14)"
[ "$o14" = "HIMMEL-402 HIMMEL-403 " ] && pass "a refused row is skipped and rank order holds" || fail "refusal order wrong: $o14"

M20="$WORK/jira-mirror20/HIMMEL"; mkdir -p "$M20"
M_SAVE="$M"; M="$M20"
mk HIMMEL-701 "To Do" Medium '[]' '["v1.0.1"]' '[]' "named by a wrapped worker" "Edit scripts/lib/wrapped-held.sh only."
mk HIMMEL-702 "To Do" Medium '[]' '["v1.0.1"]' '[]' "named only in boilerplate" "Edit scripts/lib/readonly-boiler.sh only."
mk HIMMEL-703 "To Do" Medium '[]' '["v1.0.1"]' '[]' "inside a live write scope" "Edit scripts/lib/own-scope.sh only."
mk HIMMEL-704 "To Do" Medium '[]' '["v1.0.1"]' '[]' "named after Other live workers" "Edit scripts/lib/other-workers.sh only."
mk HIMMEL-705 "To Do" Medium '[]' '["v1.0.1"]' '[]' "under a dir a worker describes in prose" "Edit scripts/lib/prose-dir/other.sh only."
M="$M_SAVE"
cp "$WORK/jira-mirror/HIMMEL.versions.tsv" "$WORK/jira-mirror20/HIMMEL.versions.tsv"
LEGW="$WORK/HIMMEL-98-N8-wrapped.md"
LEGB="$WORK/HIMMEL-97-N9-live.md"
# shellcheck disable=SC2016  # the backticks are literal doc text
printf '# wrapped\n> **Scope / do not:** writes confined to `scripts/lib/wrapped-held.sh`.\n\n## Results\n- 10:00 LIVE - go\n- 11:00 READY 1 abc GREEN\n- 12:00 WRAPPED - merged\n' > "$LEGW"
# shellcheck disable=SC2016
printf '# live\n> **Scope / do not:** writes confined to `scripts/lib/own-scope.sh` and its test. completes-ticket: yes. Other live legs: `scripts/lib/other-workers.sh`. No settings; READ ONLY `scripts/lib/readonly-boiler.sh`.\n\n## Results\n- 10:00 LIVE - go\n- 12:30 SUCCESSION accepted: x\n' > "$LEGB"
LEGP="$WORK/HIMMEL-96-N7-prose.md"
# shellcheck disable=SC2016
printf '# prose\n> **Scope / do not:** writes confined to `scripts/lib/prose-dir/ (the new command + tests)`.\n\n## Results\n- 10:00 LIVE - go\n' > "$LEGP"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N8"},{"doc":"%s","label":"N9"},{"doc":"%s","label":"N7"}]}\n' "$LEGW" "$LEGB" "$LEGP" > "$WORK/fleet20.json"
run20() { NEXT_DISPATCH_MIRROR="$M20" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" --classify --no-classify --workers-from "$WORK/fleet20.json" 2>/dev/null; }
seed HIMMEL-97 N9 "$LEGB" scripts/lib/own-scope.sh
f1="$(run20)"
has "fix1: a ticket on a WRAPPED worker's file is listed" "$f1" "HIMMEL-701	"
has "fix1: a ticket on a file named only in READ ONLY prose is listed" "$f1" "HIMMEL-702	"
has "fix1: a ticket on a live worker's write scope is held: listed, its shared file an overlap" "$f1" "# overlap HIMMEL-703 "
has "fix1: a ticket on a file after Other live workers is listed" "$f1" "HIMMEL-704	"
has "fix1: a directory a worker describes in prose is a note, not a held file" "$f1" "HIMMEL-705	"
# shellcheck disable=SC2016
printf '# parked\n> **Scope / do not:** writes confined to `scripts/lib/wrapped-held.sh`.\n\n## Results\n- 10:00 LIVE - go\n- 12:00 WRAPPED - merged\n- 13:00 PARKED-USAGE - relaunched, waiting for RESUME\n' > "$LEGW"
seed HIMMEL-98 N8 "$LEGW" scripts/lib/wrapped-held.sh  # the parked worker's launch row; the wrapped step above held nothing
has "a PARKED-USAGE tail after an old WRAPPED still holds the worker's files: listed, its shared file an overlap" "$(run20)" "# overlap HIMMEL-701 "

M21="$WORK/jira-mirror21/HIMMEL"; mkdir -p "$M21"
M_SAVE="$M"; M="$M21"
mk HIMMEL-97 "To Do" Medium '[]' '["v1.0.1"]' '[]' "owned by the live worker" "Edit scripts/lib/fresh-a.sh only."
mk HIMMEL-52 "To Do" Medium '[]' '["v1.0.1"]' '[]' "owned by an open PR" "Edit scripts/lib/fresh-b.sh only."
mk HIMMEL-710 "To Do" Medium '[]' '["v1.0.1"]' '[]' "unowned" "Edit scripts/lib/fresh-c.sh only."
M="$M_SAVE"
cp "$WORK/jira-mirror/HIMMEL.versions.tsv" "$WORK/jira-mirror21/HIMMEL.versions.tsv"
f2="$(NEXT_DISPATCH_MIRROR="$M21" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --no-classify --workers-from "$WORK/fleet20.json" 2>/dev/null)"
lacks "fix2: a ticket whose key is a live worker's is not offered" "$f2" "HIMMEL-97	"
lacks "fix2: a ticket whose key is in an open PR title is not offered" "$f2" "HIMMEL-52	"
has "fix2: an unowned ticket is offered" "$f2" "HIMMEL-710	"

M22="$WORK/jira-mirror22/HIMMEL"; mkdir -p "$M22"
M_SAVE="$M"; M="$M22"
mk HIMMEL-720 "To Do" Medium '["operator-directed"]' '["v1.0.1"]' '[]' "directed in the earliest version" "Edit scripts/lib/t3a.sh only."
mk HIMMEL-721 "To Do" Medium '["operator-directed"]' '["v1.0.2"]' '[]' "directed in a later version" "Edit scripts/lib/t3b.sh only."
mk HIMMEL-722 "To Do" Medium '["operator-directed"]' '[]' '[]' "directed with no version" "Edit scripts/lib/t3c.sh only."
mk HIMMEL-723 "To Do" High '["security"]' '["v1.0.2"]' '[]' "security in a later version" "Edit scripts/lib/t3d.sh only."
mk HIMMEL-724 "To Do" Medium '["operator-gated"]' '["v1.0.1"]' '[]' "gated on the operator" "Edit scripts/lib/t3e.sh only."
mk HIMMEL-725 "To Do" Medium '[]' '["v1.0.1"]' '[]' "Parked: revisit later" "Edit scripts/lib/t3f.sh only."
mk HIMMEL-726 "To Do" Medium '[]' '["v1.0.1"]' '[]' "plain earliest-version work" "Edit scripts/lib/t3g.sh only."
M="$M_SAVE"
cp "$WORK/jira-mirror/HIMMEL.versions.tsv" "$WORK/jira-mirror22/HIMMEL.versions.tsv"
run22() { NEXT_DISPATCH_MIRROR="$M22" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --no-classify "$@" 2>/dev/null; }
f3="$(run22 --priority-pool-only --owners "$KP"-999)"
has "fix3: operator-directed in the earliest unreleased version is in the pool" "$f3" "HIMMEL-720	"
lacks "fix3: operator-directed in a later version is not in the pool" "$f3" "HIMMEL-721	"
lacks "fix3: operator-directed with no version is not in the pool" "$f3" "HIMMEL-722	"
lacks "fix3: a later-version security ticket is not in the pool" "$f3" "HIMMEL-723	"
f3b="$(run22)"
has "fix3: a later-version operator-directed ticket still lists as backlog" "$f3b" "HIMMEL-721	"
lacks "fix3: operator-gated is excluded" "$f3b" "HIMMEL-724	"
lacks "fix3: a Parked: title is excluded" "$f3b" "HIMMEL-725	"
has "fix3: plain earliest-version work is listed" "$f3b" "HIMMEL-726	"

M23="$WORK/jira-mirror23/HIMMEL"; mkdir -p "$M23"
M_SAVE="$M"; M="$M23"
mk HIMMEL-730 "To Do" Medium '[]' '["v1.0.1"]' '[]' "names a ghost file" "Edit scripts/handover/tick-ghost-6478.sh only."
mk HIMMEL-731 "To Do" Medium '[]' '["v1.0.1"]' '[]' "names a real file" "Edit scripts/handover/chief-kit/next-dispatchable.sh only."
M="$M_SAVE"
cp "$WORK/jira-mirror/HIMMEL.versions.tsv" "$WORK/jira-mirror23/HIMMEL.versions.tsv"
f5="$(NEXT_DISPATCH_MIRROR="$M23" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --no-classify 2>/dev/null)"
has "fix5: a ticket naming a missing file draws a warn line" "$f5" "# warn: HIMMEL-730 names scripts/handover/tick-ghost-6478.sh"
lacks "fix5: a ticket naming an existing file draws none" "$f5" "# warn: HIMMEL-731"

M30="$WORK/jira-mirror30/HIMMEL"; mkdir -p "$M30"
M_SAVE="$M"; M="$M30"
mk HIMMEL-801 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a story with no blocker" "Edit scripts/lib/story.sh only."
retype "$M30/HIMMEL-801.md" Story
mk HIMMEL-802 "To Do" Medium '["residual-depth-1"]' '["v1.0.1"]' '[]' "residual the RM kept" "Edit scripts/lib/kept.sh only."
mk HIMMEL-803 "To Do" Medium '["residual-depth-1"]' '["v1.0.1"]' '[]' "residual the RM deferred" "Edit scripts/lib/deferred.sh only."
mk HIMMEL-808 "To Do" Medium '["residual-depth-1"]' '["v1.0.1"]' '[]' "residual with an unknown ledger kind" "Edit scripts/lib/typo.sh only."
mk HIMMEL-809 "To Do" Medium '["residual-depth-1"]' '["v1.0.1"]' '[]' "residual with a plain admission row" "Edit scripts/lib/plain.sh only."
mk HIMMEL-811 "To Do" High '["residual-depth-1"]' '["v1.0.1"]' '[]' "residual placed at filing by rule H" "Edit scripts/lib/filed.sh only."
mk HIMMEL-812 "To Do" Low '["residual-depth-2","proposed-v1.0.1"]' '[]' '[]' "depth-2 residual that only proposes v1.0.1" "Edit scripts/lib/proposed.sh only."
mk HIMMEL-810 "To Do" Medium '[]' '["v1.0.1"]' '[]' "names a new extensionless file a worker holds" "Add scripts/lib/Brewfile only."
mk HIMMEL-804 "To Do" Medium '[]' '["v1.0.1"]' '[]' "mentions trees a worker and a PR write in" "Read scripts/handover/chief-kit/ and scripts/lib/ for context; edit scripts/lib/new-thing.sh."
mk HIMMEL-805 "To Do" Medium '[]' '["v1.0.1"]' '[]' "first of two naming a tree" "See docs/guide/ then edit scripts/lib/d1.sh."
mk HIMMEL-806 "To Do" Medium '[]' '["v1.0.1"]' '[]' "second of two naming a tree" "See docs/guide/ then edit scripts/lib/d2.sh."
mk HIMMEL-807 "To Do" Medium '[]' '["v1.0.1"]' '[]' "an epic" "Edit scripts/lib/epic.sh."
retype "$M30/HIMMEL-807.md" Epic
mk HIMMEL-3 "To Do" High '[]' '["v1.0.1"]' '[]' "collides with an open PR" "Edit scripts/lib/pr-held.sh please."
mk HIMMEL-4 "To Do" High '[]' '["v1.0.1"]' '[]' "collides with a live worker" "Edit scripts/handover/chief-kit/live-file.sh please."
mk HIMMEL-5 "To Do" High '["operator-decision"]' '["v1.0.1"]' '[]' "decision pending" "Edit scripts/lib/gamma.sh."
mk HIMMEL-8 "To Do" High '[]' '["v1.0.1"]' '["blocked by HIMMEL-801"]' "blocked by an open ticket" "Edit scripts/lib/zeta.sh."
mk HIMMEL-10 "To Do" High '[]' '["v1.0.1"]' '[]' "refused by the classifier" "Edit scripts/lib/eta.sh."
mk HIMMEL-52 "To Do" Medium '[]' '["v1.0.1"]' '[]' "owned by an open PR" "Edit scripts/lib/fresh-b.sh only."
mk HIMMEL-99 "To Do" Medium '[]' '["v1.0.1"]' '[]' "owned by the live worker" "Edit scripts/lib/fresh-a.sh only."
M="$M_SAVE"
cp "$WORK/jira-mirror/HIMMEL.versions.tsv" "$WORK/jira-mirror30/HIMMEL.versions.tsv"
printf '{"ts":"t","version":"v1.0.1","key":"HIMMEL-802","kind":"rm-admit","actor":"rm","by":"rm-session"}\n{"ts":"t","version":"v1.0.1","key":"HIMMEL-803","kind":"rm-admit","actor":"rm"}\n{"ts":"t2","version":"v1.0.1","key":"HIMMEL-803","kind":"deferral","actor":"rm"}\n{"ts":"t","version":"v1.0.2","key":"HIMMEL-804","kind":"rm-admit","actor":"rm"}\n{"ts":"t","version":"v1.0.1","key":"HIMMEL-808","kind":"rm-admitt","actor":"rm"}\n{"ts":"t","version":"v1.0.1","key":"HIMMEL-809","gate":"intake","actor":"rm"}\n{"ts":"t","version":"v1.0.1","key":"HIMMEL-811","kind":"filed","actor":"create","ground":"rules:serious:High"}\n' > "$WORK/ledger30.jsonl"
run30() { HIMMEL_ADMISSIONS_LEDGER="$WORK/ledger30.jsonl" NEXT_DISPATCH_MIRROR="$M30" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" --classify --top 20 --workers-from "$WORK/fleet.json" "$@" 2>/dev/null; }
v1="$(run30)"
has "version: a Story with no blocker is offered" "$v1" "HIMMEL-801	"
has "version: a residual the RM admitted (ledger row) is offered without residual-must" "$v1" "HIMMEL-802	"
lacks "version: a residual whose latest ledger row is a deferral is not offered" "$v1" "HIMMEL-803	"
lacks "version: a residual whose ledger row has an unknown kind is not offered" "$v1" "HIMMEL-808	"
lacks "version: a residual with a kindless intake row is not offered (only an rm-admit or override row admits)" "$v1" "HIMMEL-809	"
has "(R22) a residual whose latest ledger row is a filed row (rule H at filing) is offered without residual-must" "$v1" "HIMMEL-811	"
lacks "(R33b) a depth-2 residual that only proposes the version, with no ledger row, is not offered" "$v1" "HIMMEL-812	"
has "collision: a directory named on the candidate side collides with nothing" "$v1" "HIMMEL-804	"
has "collision: two candidates naming the same directory are both offered" "$v1" "HIMMEL-805	"
has "collision: and the second is offered too" "$v1" "HIMMEL-806	"
has "overlap: a concrete file in a live worker's write scope is listed, not held" "$v1" "HIMMEL-4	"
has "overlap: and the live worker's file is printed" "$v1" "# overlap HIMMEL-4 scripts/handover/chief-kit/live-file.sh with live worker N1"
has "overlap: a concrete file equal to an open PR's file is listed, not held" "$v1" "HIMMEL-3	"
has "overlap: and the open PR's file is printed" "$v1" "# overlap HIMMEL-3 scripts/lib/pr-held.sh with open PR 4242"
has "drops: a per-reason summary of the active version is printed" "$v1" "# dropped from v1.0.1:"
w1="$(run30 --why)"
has "why: an overlap names the file and its holder, and where the scope came from" "$w1" "# overlap HIMMEL-3 scripts/lib/pr-held.sh with open PR 4242 (from description)"
has "why: a worker overlap names the worker" "$w1" "# overlap HIMMEL-4 scripts/handover/chief-kit/live-file.sh with live worker N1 (from description)"
has "why: an open blocker is named" "$w1" "# drop HIMMEL-8 blocker HIMMEL-801"
has "why: an exclusion label is named" "$w1" "# drop HIMMEL-5 label operator-decision"
has "why: a type is named" "$w1" "# drop HIMMEL-807 type Epic"
has "why: a residual depth is named" "$w1" "# drop HIMMEL-803 residual-depth 1"
has "why: a classification refusal is named" "$w1" "# drop HIMMEL-10 classification BLOCKED"
has "why: an open-PR owner is named" "$w1" "# drop HIMMEL-52 owned by open PR"
has "why: a live-worker owner is named" "$w1" "# drop HIMMEL-99 owned by live worker"
lacks "why: without --why no per-ticket line is printed" "$v1" "# drop HIMMEL-"
printf 'scripts/lib/Brewfile\n' > "$WORK/held30.txt"
has "overlap: a new extensionless file equal to a held path is listed with the overlap" "$(run30 --held "$WORK/held30.txt")" "# overlap HIMMEL-810 scripts/lib/Brewfile with held list"

printf '{"ts":"t","version":"v1.0.1","key":"HIMMEL-811","kind":"override","actor":"operator"}\n' >> "$WORK/ledger30.jsonl"
M_SAVE="$M"; M="$M30"; mk HIMMEL-811 "To Do" Medium '["residual-depth-1"]' '["v1.0.1"]' '[]' "residual the operator overrode" "Edit scripts/lib/override.sh only."; M="$M_SAVE"
has "version: a residual with an override row is offered" "$(run30)" "HIMMEL-811	"

HD7064="$WORK/hd7064"; CD7064="$WORK/cache7064"; mkdir -p "$HD7064" "$CD7064" "$WORK/home7064"
printf 'HANDOVER_DIR=%s\n' "$HD7064" > "$CD7064/.env"
printf '{"ts":"t","version":"v1.0.1","key":"HIMMEL-802","kind":"rm-admit","actor":"rm"}\n' > "$HD7064/admissions-ledger.jsonl"
denv="$(env -u HANDOVER_DIR -u HIMMEL_ADMISSIONS_LEDGER HOME="$WORK/home7064" HIMMELCTL_CACHE_DIR="$CD7064" NEXT_DISPATCH_MIRROR="$M30" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" --classify --top 20 --workers-from "$WORK/fleet.json" 2>/dev/null)"
has "env: a ledger under a HANDOVER_DIR set only in .env admits its residual" "$denv" "HIMMEL-802	"

WS="$WORK/ts-story/workers"; mkdir -p "$WS"
MS="$WORK/mstory/HIMMEL"; mkdir -p "$MS"
M_SAVE="$M"; M="$MS"
mk HIMMEL-66 "To Do" Medium '[]' '[]' '[]' "wrapped story with a brief" "Edit scripts/lib/w6.sh."
retype "$MS/HIMMEL-66.md" Story
mk HIMMEL-67 "To Do" Medium '[]' '[]' '[]' "wrapped epic with a brief" "Edit scripts/lib/w7.sh."
retype "$MS/HIMMEL-67.md" Epic
M="$M_SAVE"
printf '{"key":"HIMMEL-66","state":"wrapped","resume_brief":"/x/HIMMEL-66-RESUME.md"}\n' > "$WS/HIMMEL-66.json"
printf '{"key":"HIMMEL-67","state":"wrapped","resume_brief":"/x/HIMMEL-67-RESUME.md"}\n' > "$WS/HIMMEL-67.json"
rs7="$(NEXT_DISPATCH_MIRROR="$MS" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --workers-dir "$WS" --workers-from "$WORK/fleet5.json" 2>/dev/null)"
has "story: a wrapped To Do Story with a resume brief is a RESUME row" "$rs7" "RESUME	HIMMEL-66"
lacks "story: a wrapped Epic is still never a RESUME row" "$rs7" "HIMMEL-67	"

RP="$WORK/replay-fx"
kp_materialize "$HERE/fixtures/dispatcher-replay" "$RP" "$KP" || exit 1
eval_corpus_clean() {
    local root="$HERE/../../.." rc
    jq -er '.q' "$root/scripts/eval/retrieval-eval/questions.jsonl" > "$WORK/eval-questions.txt" || return 2
    grep -i -n -F -f "$WORK/eval-questions.txt" \
        "$root/scripts/himmel-doctor.sh" "$RP/mirror/HIMMEL/HIMMEL-6140.md"
    rc=$?
    [ "$rc" -eq 1 ]
}
if eval_corpus_clean; then
    pass "replay: corpus inputs do not contain retrieval-eval question text"
else
    fail "replay: corpus inputs contain retrieval-eval question text or could not be checked"
fi
sed "s#@@FIXTURE@@#$RP#" "$RP/fleet.json" > "$WORK/replay-fleet.json"
cat > "$WORK/replay-gh" <<EOF
#!/usr/bin/env bash
if [ "\$2" = list ]; then
    case "\$*" in *headRefName*) cat "$RP/prs.tsv" ;; *) cut -f1 "$RP/prs.tsv" ;; esac
else awk -F'\t' -v n="\$3" '\$1 == n {print \$2}' "$RP/pr-files.tsv"; fi
EOF
chmod +x "$WORK/replay-gh"
cp -R "$RP/mirror" "$WORK/replay-mirror"
for f in "$WORK"/replay-mirror/HIMMEL/*.md; do printf '\n\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n' >> "$f"; done
rp="$(NEXT_DISPATCH_MIRROR="$WORK/replay-mirror/HIMMEL" NEXT_DISPATCH_GH_CMD="$WORK/replay-gh" bash "$SUT" --no-classify --top 80 --doc "$RP/chief.md" --workers-from "$WORK/replay-fleet.json" 2>/dev/null)"
has "replay: a ticket the 'Do not touch' fence of a live worker hid is offered" "$rp" "HIMMEL-6034	"
has "replay: a directory-wide scope described in parentheses is a note, not a held file" "$rp" "HIMMEL-6485	"
lacks "replay: a ticket whose key is a live worker's is not offered" "$rp" "HIMMEL-4999	"
has "replay: a ticket really held by a live worker stays held: listed, its shared file an overlap" "$rp" "# overlap HIMMEL-6484 "
n113="$(printf '%s\n' "$rp" | grep -c "	v1.1.3	")"
[ "$n113" -ge 5 ] && pass "replay: at least 5 v1.1.3 rows ($n113)" || fail "replay: at least 5 v1.1.3 rows (got $n113)"

M24="$WORK/jira-mirror24/HIMMEL"; mkdir -p "$M24"
M_SAVE="$M"; M="$M24"
mk HIMMEL-740 "To Do" Medium '["operator-directed"]' '["v1.1.3"]' '[]' "directed in the first live version" "Edit scripts/lib/t6a.sh only."
mk HIMMEL-741 "To Do" Medium '["operator-directed"]' '["v1.1.4"]' '[]' "directed in a later live version" "Edit scripts/lib/t6b.sh only."
M="$M_SAVE"
cp "$RP/mirror/HIMMEL.versions.tsv" "$WORK/jira-mirror24/HIMMEL.versions.tsv"
f6="$(NEXT_DISPATCH_MIRROR="$M24" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --no-classify --priority-pool-only --owners "$KP"-999 2>/dev/null)"
lacks "archived: the pool is not empty" "$f6" "POOL-EMPTY"
has "archived: the pool holds exactly the operator-directed ticket of the first live version (tier 2)" "$f6" "# pool=1/"
has "archived: the pool row is the v1.1.3 operator-directed ticket" "$f6" "HIMMEL-740	Medium	v1.1.3"
lacks "archived: the first live version's ticket is not parked as NEXT-TIER" "$f6" "NEXT-TIER	HIMMEL-740"
lacks "archived: a later live version's operator-directed ticket is not in the pool" "$f6" "HIMMEL-741	"

M25="$WORK/jira-mirror25/HIMMEL"; mkdir -p "$M25"
M_SAVE="$M"; M="$M25"
mk HIMMEL-750 "To Do" Medium '[]' '["v1.0.1"]' '[]' "inside a Never edit tree" "Edit scripts/ci/nd-never-a.sh only."
mk HIMMEL-751 "To Do" Medium '[]' '["v1.0.1"]' '[]' "inside a Do NOT touch tree" "Edit scripts/hooks/nd-never-b.sh only."
mk HIMMEL-752 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a tree named only in a Touches note" "Edit scripts/ci/nd-touch-c.sh only."
mk HIMMEL-753 "To Do" Medium '[]' '["v1.0.1"]' '[]' "the worker's own file" "Edit scripts/handover/nd-own.sh only."
mk HIMMEL-754 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a file a Touches sentence really writes" "Edit scripts/ci/nd-touch-d.sh only."
M="$M_SAVE"
cp "$WORK/jira-mirror/HIMMEL.versions.tsv" "$WORK/jira-mirror25/HIMMEL.versions.tsv"
LEGN="$WORK/HIMMEL-95-N5-never.md"
LEGT="$WORK/HIMMEL-94-N4-touches.md"
# shellcheck disable=SC2016  # the backticks are literal doc text
printf '# never\n> **Scope / do not:** writes confined to Writes confined to the suite files `scripts/handover/nd-own.sh`. Never edit: .github/workflows/*, scripts/ci/*, scripts/lib/*. Do NOT TOUCH scripts/hooks/*. Fix shape: stat. completes-ticket: yes. Stay off those.\n\n## Results\n- 10:00 LIVE - go\n' > "$LEGN"
printf '# touches\n> **Scope / do not:** writes confined to Writes confined to scripts/handover/nd-own.sh, and two rows each in scripts/ci/suite-tiers.tsv and scripts/ci/suite-durations.tsv. Never edit scripts/hooks/, scripts/lib/, .github/. Impacted suites: scripts/ci/test-suite-tiers.sh. Touches scripts/ci/, a ci-trust-paths pattern: say so in READY (trust-reviewed GO). completes-ticket: no. Stay off those.\n\n## Results\n- 10:00 LIVE - go\n' > "$LEGT"
LEGU="$WORK/HIMMEL-93-N3-touches-real.md"
printf '# touches-real\n> **Scope / do not:** writes confined to scripts/handover/nd-own.sh. Touches scripts/ci/nd-touch-d.sh to update a ci-trust-paths pattern. completes-ticket: no.\n\n## Results\n- 10:00 LIVE - go\n' > "$LEGU"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N5"},{"doc":"%s","label":"N4"},{"doc":"%s","label":"N3"}]}\n' "$LEGN" "$LEGT" "$LEGU" > "$WORK/fleet25.json"
seed HIMMEL-95 N5 "$LEGN" scripts/handover/nd-own.sh
seed HIMMEL-94 N4 "$LEGT" scripts/ci/suite-tiers.tsv scripts/ci/suite-durations.tsv
seed HIMMEL-93 N3 "$LEGU" scripts/ci/nd-touch-d.sh
f25="$(NEXT_DISPATCH_MIRROR="$M25" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --no-classify --workers-from "$WORK/fleet25.json" 2>/dev/null)"
has "never-edit: a ticket inside a 'Never edit' tree is offered" "$f25" "HIMMEL-750	"
has "never-edit: a ticket inside a 'Do NOT TOUCH' tree (verb in capitals too) is offered" "$f25" "HIMMEL-751	"
has "never-edit: a ticket inside a tree named only in a 'Touches <dir>, a trust-path pattern' note is offered" "$f25" "HIMMEL-752	"
has "never-edit: a ticket on the worker's own named file stays held: listed, its shared file an overlap" "$f25" "# overlap HIMMEL-753 "
has "never-edit: a file a 'Touches <file> ... pattern' sentence really writes stays held: listed, its shared file an overlap" "$f25" "# overlap HIMMEL-754 "

FX="$WORK/held-fx"; kp_materialize "$HERE/fixtures/held-paths" "$FX" "$KP" || exit 1
M26="$WORK/jira-mirror26/HIMMEL"; mkdir -p "$M26"
M_SAVE="$M"; M="$M26"
mk HIMMEL-860 "To Do" Medium '[]' '["v1.0.1"]' '[]' "n3558 real file" "Edit docs/adoption-trail.html only."
mk HIMMEL-861 "To Do" Medium '[]' '["v1.0.1"]' '[]' "under the scripts/ a grep searched" "Edit scripts/check-ci.sh only."
mk HIMMEL-862 "To Do" Medium '[]' '["v1.0.1"]' '[]' "under the scripts/lib/ trust note" "Edit scripts/lib/nd-trust-free.sh only."
mk HIMMEL-863 "To Do" Medium '[]' '["v1.0.1"]' '[]' "n3543 single-writer file" "Edit scripts/config-ui/nd-other.ts only."
mk HIMMEL-864 "To Do" Medium '[]' '["v1.0.1"]' '[]' "n3557 real command dir" "Edit marketplace/plugins/himmel-ops/commands/nd-report.md only."
mk HIMMEL-865 "To Do" Medium '[]' '["v1.0.1"]' '[]' "n3557 real script dir" "Edit scripts/report/nd-run.sh only."
mk HIMMEL-866 "To Do" Medium '[]' '["v1.0.1"]' '[]' "n3557 impacted-suites file" "Edit scripts/eval/friction/test-friction.sh only."
mk HIMMEL-867 "To Do" Medium '[]' '["v1.0.1"]' '[]' "n3557 gitleaks-gate read" "Edit scripts/lib/nd-redact-free.sh only."
mk HIMMEL-868 "To Do" Medium '[]' '["v1.0.1"]' '[]' "negative control file in a written dir" "Edit scripts/ci/nd-neg-other.sh only."
mk HIMMEL-869 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a path the neg control only greps" "Edit scripts/handover/nd-neg-grepped.sh only."
mk HIMMEL-870 "To Do" Medium '[]' '["v1.0.1"]' '[]' "writes-line file" "Edit docs/nd-writes-line.html only."
mk HIMMEL-871 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a path only the scope line prose names" "Edit scripts/lib/nd-wl-reader.sh only."
mk HIMMEL-872 "To Do" Medium '[]' '["v1.0.1"]' '[]' "under a dir the front-matter description quotes" "Edit scripts/lib/nd-fm-free.sh only."
mk HIMMEL-873 "To Do" Medium '[]' '["v1.0.1"]' '[]' "the front-matter worker's real file" "Edit docs/nd-frontmatter.html only."
mk HIMMEL-875 "To Do" Medium '[]' '["v1.0.1"]' '[]' "the file listed after a command-word name" "Edit docs/nd-find.html only."
mk HIMMEL-876 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a sibling the command-word name must not hold" "Edit scripts/handover/nd-sibling.sh only."
mk HIMMEL-877 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a path after a prose find on a scope line" "Edit scripts/nd-b.sh only."
mk HIMMEL-878 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a path after prose on a Writes line" "Edit scripts/nd-e.sh only."
mk HIMMEL-879 "To Do" Medium '[]' '["v1.0.1"]' '[]' "the file this worker's own SINGLE-WRITER note names" "Edit scripts/nd-d.sh only."
mk HIMMEL-880 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a dir a flagged bare grep reads" "Edit scripts/nd-read/nd-x.sh only."
mk HIMMEL-881 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a path on the continuation of a wrapped Writes block" "Edit scripts/nd-i.sh only."
mk HIMMEL-882 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a path after a path segment named find" "Edit scripts/nd-y.sh only."
mk HIMMEL-883 "To Do" Medium '[]' '["v1.0.1"]' '[]' "under a dir the description names without a command word" "Edit scripts/nd-fm-desc/nd-z.sh only."
mk HIMMEL-884 "To Do" Medium '[]' '["v1.0.1"]' '[]' "under a dir a find -delete writes" "Edit scripts/nd-del/nd-q.sh only."
mk HIMMEL-885 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a file after a flag and the word in" "Edit scripts/nd-p.sh only."
M="$M_SAVE"
cp "$WORK/jira-mirror/HIMMEL.versions.tsv" "$WORK/jira-mirror26/HIMMEL.versions.tsv"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N3558"},{"doc":"%s","label":"N3543"},{"doc":"%s","label":"N3557"},{"doc":"%s","label":"N3578"},{"doc":"%s","label":"N3579"},{"doc":"%s","label":"N3580"},{"doc":"%s","label":"N3581"},{"doc":"%s","label":"N3582"},{"doc":"%s","label":"N3583"},{"doc":"%s","label":"N3584"},{"doc":"%s","label":"N3585"},{"doc":"%s","label":"N3586"}]}\n' \
    "$FX/HIMMEL-7377-N3558-adoption-trail-narrow-panel.md" "$FX/HIMMEL-3111-N3543-config-secrets-journey.md" "$FX/HIMMEL-7131-N3557-himmel-report-command.md" \
    "$FX/HIMMEL-7469-N3578-neg-control.md" "$FX/HIMMEL-7469-N3579-writes-line.md" "$FX/HIMMEL-7469-N3580-frontmatter-description.md" "$FX/HIMMEL-7469-N3581-command-word-in-path.md" \
    "$FX/HIMMEL-7469-N3582-prose-before-path.md" "$FX/HIMMEL-7469-N3583-writes-line-prose.md" "$FX/HIMMEL-7469-N3584-writes-wrapped.md" "$FX/HIMMEL-7469-N3585-no-scope.md" "$FX/HIMMEL-7469-N3586-command-segment.md" > "$WORK/fleet26.json"
seed HIMMEL-7377 N3558 "$FX/HIMMEL-7377-N3558-adoption-trail-narrow-panel.md" docs/adoption-trail.html
seed HIMMEL-7469 N3579 "$FX/HIMMEL-7469-N3579-writes-line.md" docs/nd-writes-line.html scripts/handover/nd-writes-line.sh
seed HIMMEL-7469 N3580 "$FX/HIMMEL-7469-N3580-frontmatter-description.md" docs/nd-frontmatter.html
seed HIMMEL-7469 N3581 "$FX/HIMMEL-7469-N3581-command-word-in-path.md" scripts/handover/nd-find-tool.sh docs/nd-find.html
seed HIMMEL-7469 N3582 "$FX/HIMMEL-7469-N3582-prose-before-path.md" scripts/nd-a.sh scripts/nd-b.sh scripts/nd-p.sh scripts/nd-d.sh
seed HIMMEL-7469 N3583 "$FX/HIMMEL-7469-N3583-writes-line-prose.md" scripts/nd-c.sh scripts/nd-e.sh
seed HIMMEL-7469 N3584 "$FX/HIMMEL-7469-N3584-writes-wrapped.md" scripts/nd-h.sh scripts/nd-i.sh
seed HIMMEL-7469 N3586 "$FX/HIMMEL-7469-N3586-command-segment.md" scripts/nd-y.sh
f26="$(NEXT_DISPATCH_MIRROR="$M26" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --no-classify --top 50 --workers-from "$WORK/fleet26.json" 2>"$WORK/f26.err")"
has "held-paths: N3558 still holds its one real file docs/adoption-trail.html: listed, its shared file an overlap" "$f26" "# overlap HIMMEL-860 "
has "held-paths: N3558's quoted 'grep -rl adoption-trail scripts/' does not hold scripts/check-ci.sh" "$f26" "HIMMEL-861	"
has "held-paths: N3543's 'Trust path (scripts/lib/)' note does not hold scripts/lib/" "$f26" "HIMMEL-862	"
has "held-paths: N3543's SINGLE-WRITER note holds nothing (the open PR holds that file)" "$f26" "HIMMEL-863	"
has "held-paths: N3557's command dir is a note, not a held file" "$f26" "HIMMEL-864	"
has "held-paths: N3557's script dir is a note, not a held file" "$f26" "HIMMEL-865	"
has "held-paths: N3557's 'Impacted suites:' file is run, not written" "$f26" "HIMMEL-866	"
has "held-paths: N3557's 'find what the gitleaks gate or scripts/lib uses' read does not hold scripts/lib/" "$f26" "HIMMEL-867	"
has "held-paths: negative control: scripts/ci/ on a write list is a note, not a held file" "$f26" "HIMMEL-868	"
has "held-paths: negative control: the path that worker only greps is free" "$f26" "HIMMEL-869	"
has "held-paths: a worker with a Writes line holds the files on it: listed, its shared file an overlap" "$f26" "# overlap HIMMEL-870 "
has "held-paths: a worker with a Writes line holds nothing the scope line prose names" "$f26" "HIMMEL-871	"
has "held-paths: a front-matter description quoting 'writes confined to' holds nothing" "$f26" "HIMMEL-872	"
has "held-paths: that worker still holds the file on its real scope line: listed, its shared file an overlap" "$f26" "# overlap HIMMEL-873 "
has "held-paths: the file listed after a command-word name is still held: listed, its shared file an overlap" "$f26" "# overlap HIMMEL-875 "
has "held-paths: a command-word name does not hold its whole directory" "$f26" "HIMMEL-876	"
has "held-paths: a path after 'find and fix the caller in' prose on a scope line is held: listed, its shared file an overlap" "$f26" "# overlap HIMMEL-877 "
has "held-paths: a Writes line is never cleaned: a path after prose on it is held: listed, its shared file an overlap" "$f26" "# overlap HIMMEL-878 "
has "held-paths: this worker's own SINGLE-WRITER note holds the file it names: listed, its shared file an overlap" "$f26" "# overlap HIMMEL-879 "
has "held-paths: a bare 'grep -rl needle scripts/nd-read/' read holds nothing" "$f26" "HIMMEL-880	"
has "held-paths: a path on the continuation line of a wrapped Writes block is held: listed, its shared file an overlap" "$f26" "# overlap HIMMEL-881 "
has "held-paths: a path after a path segment named find is held: listed, its shared file an overlap" "$f26" "# overlap HIMMEL-882 "
has "held-paths: a path the front-matter description names (no command word before it) holds nothing" "$f26" "HIMMEL-883	"
has "held-paths: a find -delete dir is a note, not a held file" "$f26" "HIMMEL-884	"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N3585"}]}\n' "$FX/$KP-7469-N3585-no-scope.md" > "$WORK/fleet26b.json"
f26b="$(NEXT_DISPATCH_MIRROR="$M26" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --no-classify --top 50 --workers-from "$WORK/fleet26b.json" 2>"$WORK/f26.err")"
has "held-paths: a live worker that yields no held paths is named on stderr" "$(cat "$WORK/f26.err")" "live worker N3585 yields no held paths"
has "held-paths: a live worker that yields no held paths makes the live workers unknown on the stdout header" "$f26b" "live workers unknown"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N3587"}]}\n' "$FX/$KP-7469-N3587-none-named.md" > "$WORK/fleet27.json"
f27="$(NEXT_DISPATCH_MIRROR="$M26" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --no-classify --top 50 --workers-from "$WORK/fleet27.json" 2>/dev/null)"
lacks "held-paths: an explicit 'Writes: none named' worker is a real empty scope, not unknown" "$f27" "live workers unknown"
has "held-paths: a path after 'replace grep -P in' is a write, not a read: listed, its shared file an overlap" "$f26" "# overlap HIMMEL-885 "


DD="$HERE/fixtures/dispatch-disposition"
export DD_DIR="$WORK/dd"; mkdir -p "$DD_DIR"
MD="$WORK/jira-mirror-dd/HIMMEL"; mkdir -p "$MD"
M_SAVE="$M"; M="$MD"
mk HIMMEL-901 "To Do" Medium '[]' '["v1.0.1"]' '[]' "pre-rename path, the new spelling is held" "Edit scripts/handover/console-kit/dd-old.sh only."
mk HIMMEL-902 "To Do" Medium '[]' '["v1.0.1"]' '[]' "stale pre-rename path nobody holds" "Edit scripts/handover/console-kit/dd-stale.sh only."
mk HIMMEL-903 "To Do" Medium '[]' '["v1.0.1"]' '[]' "new path, the old spelling is held" "Edit scripts/handover/chief-kit/dd-newn.sh only."
mk HIMMEL-904 "To Do" Medium '[]' '["v1.0.1"]' '["blocked by HIMMEL-910"]' "blocker is Done live, In Progress in the mirror" "Edit scripts/lib/dd-904.sh only."
mk HIMMEL-905 "To Do" Medium '[]' '["v1.0.1"]' '["blocked by HIMMEL-911"]' "blocker is live" "Edit scripts/lib/dd-905.sh only."
mk HIMMEL-906 "To Do" Medium '[]' '["v1.0.1"]' '[]' "classifier BLOCKED, blocker Done live" "Edit scripts/lib/dd-906.sh only."
mk HIMMEL-907 "To Do" Medium '[]' '["v1.0.1"]' '[]' "classifier BLOCKED, blocker live" "Edit scripts/lib/dd-907.sh only."
mk HIMMEL-910 "In Progress" Medium '["parked"]' '[]' '[]' "blocker, Done live" "Edit scripts/lib/dd-910.sh only."
mk HIMMEL-911 "In Progress" Medium '["parked"]' '[]' '[]' "blocker, live" "Edit scripts/lib/dd-911.sh only."
mk HIMMEL-920 "To Do" Medium '[]' '["v1.0.1"]' '[]' "dir mentioned: .github/workflows" "Edit .github/workflows/dd-a.yml only."
mk HIMMEL-921 "To Do" Medium '[]' '["v1.0.1"]' '[]' "dir mentioned: scripts/ci" "Edit scripts/ci/dd-b.sh only."
mk HIMMEL-922 "To Do" Medium '[]' '["v1.0.1"]' '[]' "dir mentioned: claude-hud" "Edit marketplace/plugins/claude-hud/dd-c.sh only."
mk HIMMEL-923 "To Do" Medium '[]' '["v1.0.1"]' '[]' "dir mentioned: scripts/config-ui" "Edit scripts/config-ui/dd-d.sh only."
mk HIMMEL-924 "To Do" Medium '[]' '["v1.0.1"]' '[]' "inside the writes-confined-to list" "Edit scripts/dd-in/dd-e.sh only."
mk HIMMEL-925 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a file on the writes-confined-to list" "Edit scripts/dd-own.sh only."
mk HIMMEL-930 "To Do" Medium '[]' '["v1.0.1"]' '[]' "file of the PR before the unreadable one" "Edit scripts/lib/dd-pr1.sh only."
mk HIMMEL-931 "To Do" Medium '[]' '["v1.0.1"]' '[]' "file of the PR after the unreadable one" "Edit scripts/lib/dd-pr3.sh only."
mk HIMMEL-932 "To Do" Medium '[]' '["v1.0.1"]' '[]' "the old name of a file a PR renames" "Edit scripts/lib/dd-old-name.sh only."
mk HIMMEL-940 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "orphan in progress" "Edit scripts/lib/dd-940.sh only."
mk HIMMEL-951 "To Do" Medium '["operator-decision"]' '["v1.0.1"]' '[]' "waits on an operator question" "Edit scripts/lib/dd-951.sh only."
mk HIMMEL-960 "To Do" Medium '[]' '["v1.0.1"]' '[]' "names a directory with a held file in it" "Tidy the helpers under scripts/lib/dd-ov/."
mk HIMMEL-961 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a hook ticket naming a directory with a held file in it" "Edit scripts/hooks/dd-hk.sh and tidy scripts/lib/dd-ov2/."
mk HIMMEL-962 "To Do" Medium '[]' '["v1.0.1"]' '[]' "names a directory without its slash" "Tidy the helpers in scripts/lib."
M="$M_SAVE"
cp "$WORK/jira-mirror/HIMMEL.versions.tsv" "$WORK/jira-mirror-dd/HIMMEL.versions.tsv"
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
cat > "$WORK/classify-dd" <<'EOF'
#!/usr/bin/env bash
for k in "$@"; do
    case "$k" in
        HIMMEL-906) printf '%s\tBLOCKED\tscripts/lib/dd-906.sh is held (routed HIMMEL-912 in an earlier run)\n' "$k" ;;
        HIMMEL-907) printf '%s\tBLOCKED\tscripts/lib/dd-907.sh is held (routed HIMMEL-913 in an earlier run)\n' "$k" ;;
        HIMMEL-961) printf '%s\tBLOCKED\tscripts/lib/dd-ov2/ contains held scripts/lib/dd-ov2/y.sh (open PR 5001) — one writer per file\n' "$k" ;;
        HIMMEL-960) printf '%s\tBLOCKED\tscripts/lib/dd-ov/ contains held scripts/lib/dd-ov/x.sh (open PR 5001) — one writer per file\n' "$k" ;;
        *) printf '%s\tLOCAL-NATIVE\tstub\n' "$k" ;;
    esac
done
EOF
cat > "$WORK/jira-dd" <<'EOF'
#!/usr/bin/env bash
[ "$1" = get ] || exit 2
st="$(awk -v k="$2" '$1 == k {sub(/^[^ ]+ /, ""); print}' "$DD_DIR/live.txt")"
[ -n "$st" ] || exit 1
printf '%s\tTask\t%s\tlive\n' "$2" "$st"
EOF
chmod +x "$WORK/gh-dd" "$WORK/classify-dd" "$WORK/jira-dd"
printf 'HIMMEL-910 Done\nHIMMEL-911 In Progress\nHIMMEL-912 Done\nHIMMEL-913 In Progress\n' > "$DD_DIR/live.txt"
printf '5001\tfix(x): [HIMMEL-9101] one\tfix/himmel-9101-one\n5002\tfix(x): [HIMMEL-9102] huge\tfix/himmel-9102-huge\n5003\tfix(x): [HIMMEL-9103] three\tfix/himmel-9103-three\n' > "$DD_DIR/prs.tsv"
printf 'scripts/lib/dd-pr1.sh\nscripts/lib/dd-ov/x.sh\nscripts/lib/dd-ov2/y.sh\n' > "$DD_DIR/files-5001"
printf 'scripts/lib/dd-huge.sh\n' > "$DD_DIR/files-5002"
printf 'scripts/lib/dd-pr3.sh\nscripts/lib/dd-new-name.sh\nscripts/lib/dd-old-name.sh\n' > "$DD_DIR/files-5003"
kp_materialize "$DD" "$WORK/dd-fx" "$KP" || exit 1
sed "s#@@FIXTURE@@#$WORK/dd-fx#" "$WORK/dd-fx/fleet.json" > "$WORK/dd-fleet.json"
printf 'scripts/handover/chief-kit/dd-old.sh\nscripts/handover/chief-kit/dd-newn.sh\n' > "$WORK/dd-held.txt"
seed HIMMEL-7044 N3901 "$WORK/dd-fx/HIMMEL-7044-N3901-mentions.md" scripts/dd-own.sh  # its list also names scripts/dd-in/: a tree, noted and not held
rundd() { NEXT_DISPATCH_MIRROR="$MD" NEXT_DISPATCH_GH_CMD="$WORK/gh-dd" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-dd" NEXT_DISPATCH_JIRA_CMD="$WORK/jira-dd" bash "$SUT" --classify --top 50 --held "$WORK/dd-held.txt" --workers-from "$WORK/dd-fleet.json" "$@" 2>"$WORK/dd.err"; }
dd_out="$(rundd --dispositions)"
has "dispositions: a pre-rename path overlaps its new spelling, naming the holder" "$dd_out" "# overlap HIMMEL-901 scripts/handover/console-kit/dd-old.sh with held list"
has "dispositions: the overlapping ticket is listed, not a collision class" "$dd_out" "# disposition HIMMEL-901 listed LOCAL"
has "dispositions: a new path overlaps the old spelling held" "$dd_out" "# overlap HIMMEL-903 scripts/handover/chief-kit/dd-newn.sh with held list"
has "dispositions: a stale pre-rename path nobody holds is listed" "$dd_out" "LOCAL	HIMMEL-902"
has "dispositions: a blocker Done in the live read does not drop the ticket" "$dd_out" "LOCAL	HIMMEL-904"
has "dispositions: a live blocker stays dropped and is named" "$dd_out" "# disposition HIMMEL-905 blocker HIMMEL-911 (In Progress"
lacks "dispositions: a classifier BLOCKED is never lifted, even when a key in its held path is Done live" "$dd_out" "LOCAL	HIMMEL-906"
has "dispositions: a classifier BLOCKED on a held path keeps its reason" "$dd_out" "# disposition HIMMEL-906 classification BLOCKED: scripts/lib/dd-906.sh is held (routed HIMMEL-912"
lacks "dispositions: a classifier BLOCKED whose key in the held path is live is not listed" "$dd_out" "LOCAL	HIMMEL-907"
has "dispositions: a classifier BLOCKED names its blocker" "$dd_out" "# disposition HIMMEL-907 classification BLOCKED: scripts/lib/dd-907.sh is held (routed HIMMEL-913"
has "scope: a directory a live brief mentions outside its list holds nothing (.github/workflows)" "$dd_out" "LOCAL	HIMMEL-920"
has "scope: a mentioned scripts/ci holds nothing" "$dd_out" "LOCAL	HIMMEL-921"
has "scope: a mentioned vendored plugin dir holds nothing" "$dd_out" "LOCAL	HIMMEL-922"
has "scope: a mentioned single-writer dir holds nothing" "$dd_out" "LOCAL	HIMMEL-923"
lacks "scope: a directory on the list is a note, not a held file" "$dd_out" "# disposition HIMMEL-924 collision "
has "scope: a file on the list is an overlap, not a drop" "$dd_out" "# overlap HIMMEL-925 scripts/dd-own.sh with live worker"
has "prs: the PRs are read through the paginated files API" "$(cat "$DD_DIR/gh.args")" "api --paginate repos/yotamleo-org/Himmel/pulls/5001/files"
has "prs: the files of the PR before the unreadable one overlap" "$dd_out" "# overlap HIMMEL-930 scripts/lib/dd-pr1.sh with open PR 5001"
has "prs: the files of the PR after the unreadable one overlap" "$dd_out" "# overlap HIMMEL-931 scripts/lib/dd-pr3.sh with open PR 5003"
has "prs: a renamed file's previous name overlaps" "$dd_out" "# overlap HIMMEL-932 scripts/lib/dd-old-name.sh with open PR 5003"
has "prs: the files read asks for previous_filename" "$(cat "$DD_DIR/gh.args")" "previous_filename"
lacks "prs: no PR is unknown when every files read succeeds" "$dd_out" "open PR files unknown"
has "dispositions: a directory ticket with a held file under it is dropped, naming the file and its holder" "$dd_out" "# disposition HIMMEL-960 classification BLOCKED: scripts/lib/dd-ov/ contains held scripts/lib/dd-ov/x.sh (open PR 5001)"
lacks "dispositions: a directory ticket with a held file under it is never listed" "$dd_out" "LOCAL	HIMMEL-960"
has "dispositions: a hook ticket naming a directory with a held file under it is dropped, naming the holder" "$dd_out" "# disposition HIMMEL-961 classification BLOCKED: scripts/lib/dd-ov2/ contains held scripts/lib/dd-ov2/y.sh (open PR 5001)"
lacks "dispositions: a hook ticket naming a directory with a held file under it is never listed" "$dd_out" "LOCAL	HIMMEL-961"
printf '%s\n' "$dd_out" | grep -Eq '^LOCAL.HIMMEL-962.*files=scripts/lib/$' && pass "files: a directory named without its slash keeps the slash" || fail "files: a directory named without its slash lost the slash"
export DDU="$WORK/ddu"; mkdir -p "$DDU"
cp "$DD_DIR/live.txt" "$DD_DIR/prs.tsv" "$DD_DIR/files-5001" "$DD_DIR/files-5003" "$DDU/"
: > "$DDU/fail-5002"
ddu_out="$(DD_DIR="$DDU" rundd --dispositions)" && pass "prs: the run with an unreadable PR exits 0" || fail "prs: the run with an unreadable PR failed"
has "prs: the unreadable PR is named overlap unknown" "$ddu_out" "# overlap unknown for PR 5002"
lacks "prs: one unreadable PR does not mark every open PR unknown" "$ddu_out" "open PRs unknown"
has "prs: the files of the PR before the unreadable one still overlap" "$ddu_out" "# overlap HIMMEL-930 scripts/lib/dd-pr1.sh with open PR 5001"
has "prs: the files of the PR after the unreadable one still overlap" "$ddu_out" "# overlap HIMMEL-931 scripts/lib/dd-pr3.sh with open PR 5003"
has "prs: RESUME rows are still listed while a PR's files are unreadable" "$ddu_out" "RESUME	HIMMEL-940"
has "prs: To Do rows are still listed while a PR's files are unreadable" "$ddu_out" "LOCAL	HIMMEL-902"
has "prs: a To Do row beside an unreadable PR is listed" "$ddu_out" "# disposition HIMMEL-902 listed LOCAL"
export DD3K="$WORK/dd3k"; mkdir -p "$DD3K"
cp "$DD_DIR/live.txt" "$DD3K/live.txt"
printf '5101\tfix(x): [HIMMEL-9104] vast\tfix/himmel-9104-vast\n' > "$DD3K/prs.tsv"
seq 1 3000 | sed 's#^#scripts/lib/dd-vast-#' > "$DD3K/files-5101"
dd3k_out="$(DD_DIR="$DD3K" rundd --dispositions)" && pass "prs: the 3000-file run exits 0" || fail "prs: the 3000-file run failed"
has "prs: a PR listing 3000 files is named overlap unknown" "$dd3k_out" "# overlap unknown for PR 5101"
has "prs: a PR listing 3000 files does not suppress RESUME rows" "$dd3k_out" "RESUME	HIMMEL-940"
has "dispositions: a listed ticket says so" "$dd_out" "# disposition HIMMEL-902 listed LOCAL"
has "dispositions: a worker-less In Progress ticket is a RESUME row while every PR is readable" "$dd_out" "RESUME	HIMMEL-940"
has "dispositions: an in-progress ticket beside an unreadable PR is a listed RESUME row" "$ddu_out" "# disposition HIMMEL-940 listed RESUME"
has "dispositions: a label drop names the label" "$dd_out" "# disposition HIMMEL-951 label operator-decision"
dd_n="$(printf '%s\n' "$dd_out" | grep -c '^# disposition ')"
[ "$dd_n" = 21 ] && pass "dispositions: one line per open v1.0.1 ticket (21)" || fail "dispositions: $dd_n lines for 21 open v1.0.1 tickets"
ddu_n="$(printf '%s\n' "$ddu_out" | grep -c '^# disposition ')"
[ "$ddu_n" = 21 ] && pass "dispositions: an unreadable PR still leaves one line per ticket (21)" || fail "dispositions: $ddu_n lines with an unreadable PR, expected 21"
dd_plain="$(rundd)"
lacks "dispositions: a plain run prints none" "$dd_plain" "# disposition "


M="$WORK/jira-mirror-proof/HIMMEL"; mkdir -p "$M"
MK_BARE=1 mk HIMMEL-9101 "To Do" High '[]' '["v1.0.1"]' '[]' "has a DoD but no Proof" $'Edit scripts/lib/proof-a.sh.\n\nDoD\n- the row is green\n'
MK_BARE=1 mk HIMMEL-9102 "To Do" High '[]' '["v1.0.1"]' '[]' "has neither DoD nor Proof" "Edit scripts/lib/proof-b.sh."
mk HIMMEL-9103 "To Do" High '[]' '["v1.0.1"]' '[]' "has both" "Edit scripts/lib/proof-c.sh."
MK_BARE=1 mk HIMMEL-9104 "To Do" High '[]' '["v1.0.1"]' '[]' "Proof is a placeholder" $'Edit scripts/lib/proof-d.sh.\n\nDoD\n- the row is green\n\nProof\nTBD\n'
printf 'v1.0.1\tfalse\t\n' > "$WORK/jira-mirror-proof/HIMMEL.versions.tsv"
proof_run() { NEXT_DISPATCH_MIRROR="$M" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" HANDOVER_DIR="$WORK/proof-handover" bash "$SUT" --classify --no-classify --top 20 "$@" 2>/dev/null; }
proof_out="$(proof_run)"
has "proof: a ticket with DoD and Proof is listed" "$proof_out" "HIMMEL-9103	"
lacks "proof: a ticket with no Proof section is not listed" "$proof_out" "HIMMEL-9101	"
lacks "proof: a ticket with neither section is not listed" "$proof_out" "HIMMEL-9102	"
lacks "proof: a placeholder Proof is not a Proof" "$proof_out" "HIMMEL-9104	"
has "proof: the refusal names the missing section" "$proof_out" "# NO-PROOF HIMMEL-9101 missing Proof"
has "proof: the refusal names both missing sections" "$proof_out" "# NO-PROOF HIMMEL-9102 missing DoD, Proof"
has "proof: the refusal carries the title for the chief to fix" "$proof_out" "has a DoD but no Proof"
lacks "proof: a ticket that passes gets no refusal line" "$proof_out" "NO-PROOF HIMMEL-9103"
has "proof --why: the drop reason is the missing section" "$(proof_run --why)" "# drop HIMMEL-9101 proof missing: Proof"
[ ! -e "$WORK/proof-handover" ] && pass "proof: the read-only listing parks nothing in the handover intake queue" || fail "proof: the listing wrote to the handover dir"

M="$WORK/jira-mirror-writes-note/HIMMEL"; mkdir -p "$M"
mk HIMMEL-9201 "To Do" High '[]' '["v1.0.1"]' '[]' "the worker's actual file" "Edit docs/nd-note-own.md."
mk HIMMEL-9202 "To Do" High '[]' '["v1.0.1"]' '[]' "a directory only the parenthetical names" "Edit scripts/lib/nd-note-free.sh."
mk HIMMEL-9203 "To Do" High '[]' '["v1.0.1"]' '[]' "a directory only Writes note names" "Edit scripts/config-ui/nd-note-free.ts."
mk HIMMEL-9204 "To Do" High '[]' '["v1.0.1"]' '[]' "a write after the parenthetical" "Edit docs/nd-note-after.md."
printf 'v1.0.1\tfalse\t\n' > "$WORK/jira-mirror-writes-note/HIMMEL.versions.tsv"
NOTE_WORKER="$WORK/HIMMEL-9299-N920-live.md"
printf '%s\n' '> **Writes:** docs/nd-note-own.md (no scripts/lib file until the chief rules) docs/nd-note-after.md' '> **Writes note:** scripts/config-ui/ is held by another worker; writes confined to scripts/config-ui/.' > "$NOTE_WORKER"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N920"}]}\n' "$NOTE_WORKER" > "$WORK/fleet-note.json"
note_out="$(run --no-classify --workers-from "$WORK/fleet-note.json" --why)"
has "Writes note: parenthetical scripts/lib never holds its subtree" "$note_out" "LOCAL?	HIMMEL-9202"
has "Writes note: a separate note holds nothing even with a legacy scope phrase" "$note_out" "LOCAL?	HIMMEL-9203"
has "Writes note: the real file before the parenthetical still overlaps" "$note_out" "# overlap HIMMEL-9201 docs/nd-note-own.md with live worker N920"
has "Writes note: the real file after the parenthetical still overlaps" "$note_out" "# overlap HIMMEL-9204 docs/nd-note-after.md with live worker N920"
lacks "Writes note: a parenthetical directory produces no wide-hold warning" "$note_out" "# warn: N920 holds directory scripts/lib"
printf '%s\n' '> **Writes:** scripts/lib scripts/lib/' '> **Writes note:** docs/nd-note-own.md' > "$NOTE_WORKER"
note_wide="$(run --no-classify --workers-from "$WORK/fleet-note.json" --why)"
has "Writes note: a bare directory still overlaps its subtree" "$note_wide" "# overlap HIMMEL-9202 scripts/lib/nd-note-free.sh with live worker N920"
[ "$(printf '%s\n' "$note_wide" | grep -c '^# warn: N920 holds directory scripts/lib/$')" = 1 ] && pass "Writes note: --why warns once per held directory" || fail "Writes note: --why must warn once for scripts/lib/: $note_wide"
case "$note_wide" in "# source mirror_age_min="*) pass "Writes note: the age header comes before the directory warning" ;; *) fail "Writes note: the age header is not first (got: ${note_wide%%$'\n'*})" ;; esac
lacks "Writes note: normal output has no directory warning" "$(run --no-classify --workers-from "$WORK/fleet-note.json")" "# warn: N920 holds directory"
printf '%s\n' '> **Writes:** none named' '> **Writes note:** writes confined to scripts/lib/.' > "$NOTE_WORKER"
note_empty="$(run --no-classify --workers-from "$WORK/fleet-note.json" --why)"
has "Writes note: an explicit empty Writes ignores note paths" "$note_empty" "LOCAL?	HIMMEL-9202"
lacks "Writes note: an explicit empty Writes is not unknown" "$note_empty" "live workers unknown"
printf '%s\n' '> **Scope / do not:** writes confined to docs/nd-note-own.md.' '> **Writes note:** writes confined to scripts/lib/.' > "$NOTE_WORKER"
seed HIMMEL-9299 N920 "$NOTE_WORKER" docs/nd-note-own.md  # the scope-line shape is not parsed any more: the register carries what the older brief named
note_legacy="$(run --no-classify --workers-from "$WORK/fleet-note.json" --why)"
has "Writes note: a note is ignored in the older-brief fallback too" "$note_legacy" "LOCAL?	HIMMEL-9202"
has "Writes note: the older-brief fallback still overlaps its own file" "$note_legacy" "# overlap HIMMEL-9201 docs/nd-note-own.md with live worker N920"

DC_DIR="$WORK/jira-mirror-done-cat"; M="$DC_DIR/HIMMEL"; mkdir -p "$M"
printf 'v1.0.1\tfalse\t\n' > "$DC_DIR/HIMMEL.versions.tsv"
printf -- '---\nkey: "HIMMEL-9301"\ntype: "Task"\nstatus: "wont do"\nstatusCategory: "Done"\npriority: "High"\nlabels: []\nfixVersions: ["v1.0.1"]\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# HIMMEL-9301: closed as wont do\n\n## Description\n\nEdit scripts/lib/wontdo.sh.\n' > "$M/HIMMEL-9301.md"
mk HIMMEL-9302 "To Do" High '[]' '["v1.0.1"]' '["HIMMEL-9301"]' "blocked only by a wont do ticket" "Edit scripts/lib/after-wontdo.sh."
dc_out="$(run --no-classify)"; dc_rc=$?
[ "$dc_rc" = 0 ] && pass "Done category: the dispatcher exits 0" || fail "Done category: the dispatcher exited $dc_rc"
has "Done category: a blocker in a Done-category status (wont do) is resolved" "$dc_out" "LOCAL?	HIMMEL-9302"
printf -- '---\nkey: "HIMMEL-9303"\ntype: "Task"\nstatus: "wont do"\nstatusCategory: "Done"\npriority: "High"\nlabels: []\nfixVersions: ["v1.0.1"]\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# HIMMEL-9303: stale wont do\n\n## Description\n\nEdit scripts/lib/stale.sh.\n' > "$M/HIMMEL-9303.md"
mk HIMMEL-9304 "To Do" High '[]' '["v1.0.1"]' '["HIMMEL-9303"]' "blocked by a reopened ticket" "Edit scripts/lib/after-reopen.sh."
# shellcheck disable=SC2016  # the $ names are literal text of the fake Jira CLI, expanded when it runs
printf '#!/usr/bin/env bash\n[ "$1" = get ] || exit 2\nprintf "%%s\\tTask\\t%%s\\tt\\n" "$2" "$LIVE_STATUS"\n' > "$WORK/jira-live"; chmod +x "$WORK/jira-live"
reopen_out="$(NEXT_DISPATCH_JIRA_CMD="$WORK/jira-live" LIVE_STATUS="In Progress" run --no-classify)"; reopen_rc=$?
[ "$reopen_rc" = 0 ] && pass "Done category: reopened live run exits 0" || fail "Done category: reopened live run exited $reopen_rc"
lacks "Done category: a mirror wont do blocker reopened live still blocks" "$reopen_out" "HIMMEL-9304"
closed_out="$(NEXT_DISPATCH_JIRA_CMD="$WORK/jira-live" LIVE_STATUS="wont do" run --no-classify)"; closed_rc=$?
[ "$closed_rc" = 0 ] && pass "Done category: live wont do run exits 0" || fail "Done category: live wont do run exited $closed_rc"
has "Done category: a mirror wont do blocker still wont do live is resolved" "$closed_out" "LOCAL?	HIMMEL-9304"
archived_out="$(NEXT_DISPATCH_JIRA_CMD="$WORK/jira-live" LIVE_STATUS="Archived" run --no-classify)"; archived_rc=$?
[ "$archived_rc" = 0 ] && pass "Done category: live Archived run exits 0" || fail "Done category: live Archived run exited $archived_rc"
lacks "Done category: an unlisted live status (Archived) holds the dependent" "$archived_out" "HIMMEL-9304"
dispo_out="$(run --no-classify --priority-pool-only --owners "$KP-999" --dispositions)"; dispo_rc=$?
[ "$dispo_rc" = 0 ] && pass "Done category: --dispositions exits 0" || fail "Done category: --dispositions exited $dispo_rc"
lacks "Done category: --dispositions does not list a wont do ticket" "$dispo_out" "HIMMEL-9301"
has "Done category: --dispositions lists an open ticket" "$dispo_out" "# disposition HIMMEL-9302 "
M="$WORK/jira-mirror/HIMMEL"

CAP_DIR="$WORK/jira-mirror-cap"; M="$CAP_DIR/HIMMEL"; mkdir -p "$M"
printf 'v1.0.1\tfalse\t\n' > "$CAP_DIR/HIMMEL.versions.tsv"
cap_blockers=""
for n in $(seq 9400 9469); do
    mk "HIMMEL-$n" "In Progress" High '[]' '["v1.0.1"]' '[]' "cap blocker $n" "Edit scripts/lib/cap-$n.sh."
    cap_blockers="${cap_blockers:+$cap_blockers, }\"HIMMEL-$n\""
done
mk HIMMEL-9500 "To Do" High '[]' '["v1.0.1"]' "[$cap_blockers]" "blocked by 70 mirror-open tickets" "Edit scripts/lib/cap-dependent.sh."
CAP_LOG="$WORK/jira-cap.log"; : > "$CAP_LOG"
# shellcheck disable=SC2016  # the $ names are literal text of the fake Jira CLI, expanded when it runs
printf '#!/usr/bin/env bash\n[ "$1" = get ] || exit 2\nprintf "%%s\\n" "$2" >> "$CAP_LOG"\nprintf "%%s\\tTask\\tDone\\tt\\n" "$2"\n' > "$WORK/jira-cap"; chmod +x "$WORK/jira-cap"
cap_out="$(NEXT_DISPATCH_JIRA_CMD="$WORK/jira-cap" CAP_LOG="$CAP_LOG" run --no-classify --why)"; cap_rc=$?
[ "$cap_rc" = 0 ] && pass "live cap: the 70-blocker run exits 0" || fail "live cap: the 70-blocker run exited $cap_rc"
[ "$(sort -u "$CAP_LOG" | grep -c .)" = 70 ] && pass "live cap: all 70 blocker keys are read live" || fail "live cap: expected 70 live reads, got $(sort -u "$CAP_LOG" | grep -c .)"
lacks "live cap: a ticket whose 70 blockers are all Done live is not dropped for a blocker" "$cap_out" "# drop HIMMEL-9500 blocker"
has "live cap: that ticket is a collision-free candidate" "$cap_out" "1 To Do candidate(s), 1 collision-free"
M="$WORK/jira-mirror/HIMMEL"

LB_DIR="$WORK/jira-mirror-lb"; M="$LB_DIR/HIMMEL"; mkdir -p "$M"
printf 'v1.0.1\tfalse\t\n' > "$LB_DIR/HIMMEL.versions.tsv"
mk HIMMEL-9601 "Done" High '[]' '["v1.0.1"]' '[]' "blocker Done in the mirror, open live" "Edit scripts/lib/lb-9601.sh."
mk HIMMEL-9602 "To Do" High '[]' '["v1.0.1"]' '["HIMMEL-9601"]' "blocked by a reopened ticket" "Edit scripts/lib/lb-9602.sh."
mk HIMMEL-9603 "In Progress" High '[]' '["v1.0.1"]' '[]' "blocker open in the mirror, unreadable live" "Edit scripts/lib/lb-9603.sh."
mk HIMMEL-9604 "To Do" High '[]' '["v1.0.1"]' '["HIMMEL-9603"]' "blocked by an unreadable ticket" "Edit scripts/lib/lb-9604.sh."
mk HIMMEL-9605 "To Do" High '[]' '["v1.0.1"]' '["HIMMEL-9699"]' "blocked by a ticket the mirror lacks" "Edit scripts/lib/lb-9605.sh."
mk HIMMEL-9606 "Done" High '[]' '["v1.0.1"]' '[]' "blocker Done in the mirror and live" "Edit scripts/lib/lb-9606.sh."
mk HIMMEL-9607 "To Do" High '[]' '["v1.0.1"]' '["HIMMEL-9606"]' "blocked by a ticket Done everywhere" "Edit scripts/lib/lb-9607.sh."
mk HIMMEL-9608 "In Progress" High '[]' '["v1.0.1"]' '[]' "blocker open in the mirror, Done live" "Edit scripts/lib/lb-9608.sh."
mk HIMMEL-9609 "To Do" High '[]' '["v1.0.1"]' '["HIMMEL-9608"]' "blocked by a ticket the mirror lags" "Edit scripts/lib/lb-9609.sh."
mk HIMMEL-9611 "Done" High '[]' '["v1.0.1"]' '[]' "blocker Done in the mirror, open live, read only for a RESUME row" "Edit scripts/lib/lb-9611.sh."
mk HIMMEL-9612 "In Progress" High '[]' '["v1.0.1"]' '["HIMMEL-9611"]' "an orphan whose mirror-Done blocker is reopened live" "Edit scripts/lib/lb-9612.sh."
mk HIMMEL-9613 "In Progress" High '[]' '["v1.0.1"]' '["HIMMEL-9606"]' "an orphan whose blocker is Done everywhere" "Edit scripts/lib/lb-9613.sh."
cat > "$WORK/jira-lb" <<'EOF'
#!/usr/bin/env bash
[ "$1" = get ] || exit 2
case "$2" in
    HIMMEL-9601|HIMMEL-9611) st="In Progress" ;;
    HIMMEL-9603|HIMMEL-9699) exit 1 ;;
    *) st="Done" ;;
esac
printf '%s\tTask\t%s\tt\n' "$2" "$st"
EOF
chmod +x "$WORK/jira-lb"
python3 -I -c 'import os, sys, time; t = time.time() - 5400; [os.utime(p, (t, t)) for p in sys.argv[1:]]' "$M"/*.md || fail "live blockers: setting the fixture's age failed"  # a controlled mirror age for the header row below (no touch -d: BSD and GNU differ)
lb_out="$(NEXT_DISPATCH_JIRA_CMD="$WORK/jira-lb" run --no-classify --why)"; lb_rc=$?
[ "$lb_rc" = 0 ] && pass "live blockers: the run exits 0" || fail "live blockers: the run exited $lb_rc"
has "live blockers: a blocker Done in the mirror but open live drops the candidate" "$lb_out" "# drop HIMMEL-9602 blocker HIMMEL-9601 (reopened live)"
has "live blockers: a failed live read is blocker-unknown" "$lb_out" "# drop HIMMEL-9604 blocker-unknown HIMMEL-9603"
has "live blockers: a blocker missing from the mirror and unreadable live is blocker-unknown" "$lb_out" "# drop HIMMEL-9605 blocker-unknown HIMMEL-9699"
lacks "live blockers: an unreadable blocker is never listed" "$lb_out" "LOCAL?	HIMMEL-9604"
has "live blockers: a blocker Done in the mirror and live is cleared" "$lb_out" "LOCAL?	HIMMEL-9607"
has "live blockers: a blocker open in the mirror but Done live is cleared" "$lb_out" "LOCAL?	HIMMEL-9609"
lacks "live blockers: a RESUME row whose mirror-Done blocker is reopened live is not listed" "$lb_out" "RESUME	HIMMEL-9612"
has "live blockers: a RESUME row whose blocker is Done everywhere is listed" "$lb_out" "RESUME	HIMMEL-9613"
has "live blockers: the header shows the mirror's age" "$lb_out" "# source mirror_age_min=90"
has "live blockers: the header counts the live reads of the run" "$lb_out" "# source live_reads=6"
case "$lb_out" in "# source mirror_age_min=90"*) pass "live blockers: the age header is the first line, ahead of every warning" ;; *) fail "live blockers: the age header is not first (got: ${lb_out%%$'\n'*})" ;; esac
nomirror_out="$(NEXT_DISPATCH_MIRROR="$WORK/no-such-mirror" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" --classify --no-classify 2>&1)"; nomirror_rc=$?
[ "$nomirror_rc" = 3 ] && pass "missing mirror: the dispatcher exits 3" || fail "missing mirror: the dispatcher exited $nomirror_rc"
has "missing mirror: the error says so" "$nomirror_out" "mirror missing"
M="$WORK/jira-mirror-ur/HIMMEL"; mkdir -p "$M"
mk HIMMEL-9690 "To Do" High '[]' '["v1.0.1"]' '[]' "an unreadable mirror file" "Edit scripts/lib/ur-9690.sh."
chmod 000 "$M/HIMMEL-9690.md"
if [ -r "$M/HIMMEL-9690.md" ]; then
    pass "unreadable mirror file: skipped (this user can read a mode 000 file)"
else
    ur_out="$(NEXT_DISPATCH_MIRROR="$M" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" --classify --no-classify 2>&1)"; ur_rc=$?
    [ "$ur_rc" = 3 ] && pass "unreadable mirror file: the dispatcher exits 3" || fail "unreadable mirror file: the dispatcher exited $ur_rc"
    has "unreadable mirror file: the error says so" "$ur_out" "mirror missing or unreadable"
fi
chmod 600 "$M/HIMMEL-9690.md"
M="$WORK/jira-mirror/HIMMEL"

M7="$WORK/m7/HIMMEL"; mkdir -p "$M7"
M_SAVE="$M"; M="$M7"
mk HIMMEL-80 "In Progress" High '[]' '[]' '[]' "held by a live worker scope" "Edit scripts/lib/rh1.sh."
mk HIMMEL-81 "In Progress" High '[]' '[]' '[]' "free in work" "Edit scripts/lib/rh2.sh."
mk HIMMEL-82 "In Progress" Low '[]' '[]' '[]' "held by the listed 81" "Edit scripts/lib/rh2.sh."
M="$M_SAVE"
LEG7="$WORK/HIMMEL-79-N8-live.md"; printf '> **Writes:** scripts/lib/rh1.sh\n# live\n' > "$LEG7"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N8"}]}\n' "$LEG7" > "$WORK/fleet7.json"
rh() { NEXT_DISPATCH_MIRROR="$M7" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify "$@" --workers-from "$WORK/fleet7.json" 2>/dev/null; }
rh_full="$(rh)"; rh_full_rc=$?
check "the full pass exits 0" "0" "$rh_full_rc"
has "a RESUME row a live worker's scope names gets an overlap line" "$rh_full" "# overlap HIMMEL-80 scripts/lib/rh1.sh with live worker N8"
has "a RESUME row another listed RESUME row names gets an overlap line" "$rh_full" "# overlap HIMMEL-82 scripts/lib/rh2.sh with listed HIMMEL-81"
has "a RESUME row a live worker's scope names is still offered as RESUME" "$rh_full" "RESUME	HIMMEL-80"
has "a RESUME row a listed ticket names is still offered as RESUME" "$rh_full" "RESUME	HIMMEL-82"
has "the free RESUME row is still offered" "$rh_full" "RESUME	HIMMEL-81"
rh_only="$(rh --resume-only)"; rh_only_rc=$?
check "--resume-only exits 0" "0" "$rh_only_rc"
has "--resume-only prints the worker overlap on the RESUME row too" "$rh_only" "# overlap HIMMEL-80 scripts/lib/rh1.sh with live worker N8"

MI="$WORK/jira-mirror-intake/HIMMEL"; mkdir -p "$MI"
M_SAVE="$M"; M="$MI"
mk HIMMEL-901 "To Do" Medium '["operator-directed"]' '[]' '[]' "operator asked for this, no version" "Edit scripts/lib/in1.sh only."
mk HIMMEL-902 "To Do" High '[]' '[]' '[]' "a high bug, no version" "Edit scripts/lib/in2.sh only."
retype "$MI/HIMMEL-902.md" Bug
mk HIMMEL-903 "To Do" Medium '["backlog","residual-depth-1"]' '[]' '[]' "a residual-depth-1 backlog ticket" "Edit scripts/lib/in3.sh only."
mk HIMMEL-904 "To Do" Medium '["backlog"]' '[]' '[]' "a plain backlog ticket" "Edit scripts/lib/in4.sh only."
mk HIMMEL-905 "To Do" Low '["scope-v1.0.1"]' '[]' '[]' "scoped to the current version, no fixVersion" "Edit scripts/lib/in5.sh only."
mk HIMMEL-906 "To Do" Medium '["operator-directed"]' '["v1.0.1"]' '[]' "operator work already in the version" "Edit scripts/lib/in6.sh only."
mk HIMMEL-907 "Done" Medium '["operator-directed"]' '[]' '[]' "operator work, closed" "Edit scripts/lib/in7.sh only."
mk HIMMEL-8173 "To Do" Medium '[]' '["v1.0.1"]' '[]' "hook comments stop citing Windows jq.exe, MSYS and Defender rationale" "Edit scripts/lib/in8.sh only."
mk HIMMEL-909 "To Do" Medium '[]' '["v1.0.1"]' '[]' "Windows service stops unexpectedly" "Edit scripts/lib/in9.sh only."
mk HIMMEL-910 "To Do" Medium '[]' '["v1.0.1"]' '[]' "Remove the WSL station triage" "Edit scripts/lib/in10.sh only."
mk HIMMEL-911 "To Do" High '["backlog"]' '[]' '[]' "Windows installer crashes on start" "Edit scripts/lib/in11.sh only."
retype "$MI/HIMMEL-911.md" Bug
mk HIMMEL-912 "To Do" Medium '[]' '["v1.0.1"]' '[]' "Windows service crashes after device removal" "Edit scripts/lib/in12.sh only."
mk HIMMEL-913 "To Do" Medium '["proposed-v1.0.1"]' '[]' '[]' "filed with a proposed version, INTAKE queued" "Edit scripts/lib/in13.sh only."
mk HIMMEL-914 "To Do" Medium '["backlog","proposed-backlog"]' '[]' '[]' "filed to the backlog with INTAKE queued" "Edit scripts/lib/in14.sh only."
mk HIMMEL-915 "To Do" Medium '[]' '["v1.0.1"]' '[]' "Windows installer fails after removal of a device" "Edit scripts/lib/in15.sh only."
mk HIMMEL-916 "To Do" Medium '["backlog","proposed-v1.2.0"]' '[]' '[]' "proposed to a later version, INTAKE queued toward it" "Edit scripts/lib/in16.sh only."
mk HIMMEL-917 "To Do" Medium '["operator-directed","backlog","proposed-v1.2.0"]' '[]' '[]' "operator work already proposed to a later version" "Edit scripts/lib/in17.sh only."
mk HIMMEL-918 "To Do" Medium '["operator-directed","backlog"]' '[]' '[]' "operator work the operator sent to the backlog" "Edit scripts/lib/in18.sh only."
mk HIMMEL-919 "To Do" High '["backlog"]' '[]' '[]' "a high bug the door ruled to the backlog" "Edit scripts/lib/in19.sh only."
retype "$MI/HIMMEL-919.md" Bug
mk "$KP-920" "Backlog" High '[]' '[]' '[]' "a high bug filed with --backlog" "Edit scripts/lib/in20.sh only."
retype "$MI/$KP-920.md" Bug
M="$M_SAVE"
printf 'v1.0.1\tfalse\t\n' > "$WORK/jira-mirror-intake/HIMMEL.versions.tsv"
runi() { NEXT_DISPATCH_MIRROR="$MI" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify "$@" 2>/dev/null; }
oi="$(runi --priority-pool-only --owners "$KP-999" --top 7)"; oi_rc=$?
check "(8170) the intake dispatch exits 0" "0" "$oi_rc"
has "(8170) a pool short of the slots with versionless operator work reads INTAKE:<m>" "$oi" "# pool=3/7,INTAKE:4"
lacks "(8170) the pool line is not a bare LOW while INTAKE is non-zero" "$(printf '%s\n' "$oi" | grep '^# pool=')" "LOW"
lacks "(8170) a windows title with a removal verb elsewhere in it is still dropped" "$oi" "LOCAL	HIMMEL-909"
lacks "(8170) a windows title that only mentions removal is still dropped" "$oi" "LOCAL	HIMMEL-912"
lacks "(8170) a bug that reports a failure after the removal of a device is still dropped" "$oi" "LOCAL	HIMMEL-915"
lacks "(8170) a versionless High bug on the dropped platform is not an intake candidate" "$(printf '%s\n' "$oi" | grep '^# intake')" "HIMMEL-911"
has "(8170) a title that opens with a removal verb is kept" "$oi" "LOCAL	HIMMEL-910"
has "(8170) the intake line names operator-directed, High+ Bug, scope-label and proposed-version tickets with the version" "$oi" "# intake 4 for v1.0.1: HIMMEL-901 HIMMEL-902 HIMMEL-905 HIMMEL-913"
lacks "(8170) a residual-depth-1 backlog ticket is not an intake candidate" "$(printf '%s\n' "$oi" | grep '^# intake')" "HIMMEL-903"
lacks "(R16) a versionless operator-directed ticket labelled backlog is not an intake candidate" "$(printf '%s\n' "$oi" | grep '^# intake')" "HIMMEL-918"
lacks "(R16) a versionless High bug labelled backlog is not an intake candidate" "$(printf '%s\n' "$oi" | grep '^# intake')" "HIMMEL-919"
lacks "13091: a versionless High Bug in status Backlog is not an intake candidate" "$(printf '%s\n' "$oi" | grep '^# intake')" "$KP-920"
lacks "(8170) a plain versionless backlog ticket is not an intake candidate" "$(printf '%s\n' "$oi" | grep '^# intake')" "HIMMEL-904"
lacks "(8170) a ticket proposed to the backlog is not an intake candidate" "$(printf '%s\n' "$oi" | grep '^# intake')" "HIMMEL-914"
lacks "(8170) a ticket proposed to a version other than the earliest open one is not an intake candidate" "$(printf '%s\n' "$oi" | grep '^# intake')" "HIMMEL-916"
lacks "(8170) an operator-directed ticket proposed to another version is not an intake candidate either" "$(printf '%s\n' "$oi" | grep '^# intake')" "HIMMEL-917"
lacks "(8170) an operator-directed ticket already in a version is not an intake candidate" "$(printf '%s\n' "$oi" | grep '^# intake')" "HIMMEL-906"
lacks "(8170) a closed versionless ticket is not an intake candidate" "$(printf '%s\n' "$oi" | grep '^# intake')" "HIMMEL-907"
has "(8170) a removal ticket with a windows title (HIMMEL-8173) is not dropped by the platform filter" "$oi" "LOCAL	HIMMEL-8173"
lacks "(8170) a mirror with no intake candidate prints no intake field" "$(run30 --doc "$WORK/chief-doc30.md" --priority-pool-only --top 7)" "INTAKE"

od="$(runi --dispositions --top 1000)"
has "(8336) a --dispositions run prints the intake line with the version" "$od" "# intake 4 for v1.0.1: HIMMEL-901 HIMMEL-902 HIMMEL-905 HIMMEL-913"

MN="$WORK/jira-mirror-nov/HIMMEL"; mkdir -p "$MN"; cp "$MI"/*.md "$MN"/
printf 'v1.0.1\ttrue\t\n' > "$WORK/jira-mirror-nov/HIMMEL.versions.tsv"
runn() { NEXT_DISPATCH_MIRROR="$MN" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify "$@" 2>/dev/null; }
on="$(runn --priority-pool-only --owners "$KP-999" --top 7)"
has "(8336) with no open version the intake line names the keys and no version" "$on" "# intake 2: HIMMEL-901 HIMMEL-902"
lacks "(8336) with no open version the intake line never reads 'for no open version'" "$on" "no open version"

check_fill_order_override() {
    local mirror=$1 record=$2 rp inv plain overridden absent
    local -a args
    if [ -f "$HERE/priority.sh" ]; then
        require_ok rp env -u HIMMEL_FILL_ORDER USER_SLUG=tester bash "$HERE/priority.sh" path || return 1
        rp=$RESULT_OUT
        if [ -n "$rp" ]; then
            mkdir -p "$(dirname "$rp")" && cp "$record" "$rp" || return 1
        fi
    fi
    for inv in "--top 20 --owners $KP-999" "--top 20 --owners $KP-999 --priority-pool-only" "--owners $KP-999 --resume-only" "--owners $KP-999 --priority-pool-only --resume-only"; do
        read -r -a args <<< "$inv" || return 1
        plain=$(unset HIMMEL_FILL_ORDER && fo_run "$mirror" "${args[@]}") || return 1
        overridden=$(HIMMEL_FILL_ORDER="$record" fo_run "$mirror" "${args[@]}") || return 1
        check "fill-order-default: the record at the resolved path ranks with no line or flag, as HIMMEL_FILL_ORDER does ($inv)" "$(printf '%s\n' "$overridden" | grep -v '^# fill-order ')" "$(printf '%s\n' "$plain" | grep -v '^# fill-order ')"
        check "fill-order-default: the header names the record at the resolved path ($inv)" "# fill-order r2 $rp overlay=none" "$(printf '%s\n' "$plain" | grep '^# fill-order ')"
        mv "$rp" "$rp.off" || return 1
        absent=$(unset HIMMEL_FILL_ORDER && fo_run "$mirror" "${args[@]}")
        mv "$rp.off" "$rp" || return 1
        [ "$(printf '%s\n' "$plain" | grep -v '^# fill-order ')" != "$(printf '%s\n' "$absent" | grep -v '^# fill-order ')" ] \
            && pass "fill-order-default: the record really moves the order, with no line or flag ($inv)" \
            || fail "fill-order-default: the record really moves the order, with no line or flag ($inv)"
    done
}
export -f check_fill_order_override
NS="$WORK/ns"; mkdir -p "$NS/bin"
NS_REAL_NODE="$(command -v node)"
cat > "$NS/bin/node" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    */scripts/lanes/cloud-route.mjs)
        echo "$*" >> "$NS_SORT_LOG"
        for key; do case "$key" in ACME-2001) printf '%s\tHOOK-BYPASS\tstub\n' "$key" ;; ACME-*) printf '%s\tLOCAL-NATIVE\tstub\n' "$key" ;; esac; done
        exit 0 ;;
    */scripts/jira/dist/index.js)
        [ "${2:-}" = get ] || exit 2
        shift 2
        echo "$*" >> "$NS_JIRA_LOG.calls"
        many=$#
        if [ -n "${NS_OLD:-}" ]; then
            [ "$many" -gt 1 ] || sleep 2
            set -- "$1"; many=1
        fi
        [ "$many" = 1 ] || printf '\036batch\n'
        for key; do
            echo "$key" >> "$NS_JIRA_LOG"
            st="$(awk -v k="$key" '$1 == k {sub(/^[^ ]+ /, ""); print}' "$NS_STATUS")"
            [ "$st" != '!' ] || exit 1
            [ "$st" != '~' ] || exec sleep 30
            line="$(printf '%s\tTask\t%s\tlive' "$key" "${st:-To Do}")"
            [ "$many" = 1 ] || printf '\036%s %d\n' "$key" "$((${#line} + 1))"
            printf '%s\n' "$line"
        done
        exit 0 ;;
esac
exec "$NS_REAL_NODE" "$@"
EOF
chmod +x "$NS/bin/node"
export NS_REAL_NODE NS_SORT_LOG="$NS/sort.log" NS_JIRA_LOG="$NS/jira.log" NS_STATUS="$NS/status.txt"

ns_run() {
    local mir="$1" flag="$2"; shift 2
    : > "$NS_SORT_LOG"; : > "$NS_JIRA_LOG"; : > "$NS_JIRA_LOG.calls"
    PATH="$NS/bin:$PATH" HIMMEL_FLAG_STACKED_SERIES="$flag" NEXT_DISPATCH_MIRROR="$mir" NEXT_DISPATCH_GH_CMD="$WORK/gh" \
        NEXT_DISPATCH_PR_SNAPSHOT=off bash "$SUT" "$@" 2>/dev/null
}
ns_reads() { LC_ALL=C sort "$NS_JIRA_LOG" | paste -sd, -; }
ns_row() { printf '%s\n' "$1" | grep -E "^(LOCAL|LOCAL\?|CLOUD|SERIES|DESIGN)	([^	]*	)?$2" | head -n 1; }
ns_mirror() { M="$NS/$1/ACME"; mkdir -p "$M"; printf 'v1.0.1\tfalse\t\n' > "$NS/$1/ACME.versions.tsv"; }

NS_M_SAVE="$M"; NS_PRS_SAVE="$(cat "$PRS_TSV")"; : > "$PRS_TSV" # read-sink-ok: the fixture file this suite writes in its own scratch folder

ns_mirror twenty
mk ACME-2001 "To Do" Medium '[]' '["v1.0.1"]' '[]' "hook one" "Edit scripts/hooks/ns-hook.sh only."
for n in 2002 2003; do mk "ACME-$n" "To Do" Medium '[]' '["v1.0.1"]' '[]' "ns $n" "Edit scripts/lib/ns$n.sh only."; done
mk ACME-2004 "To Do" Medium '[]' '["v1.0.1"]' '["blocked by ACME-2030"]' "blocked live" "Edit scripts/lib/ns2004.sh only."
mk ACME-2005 "To Do" Medium '[]' '["v1.0.1"]' '["blocked by ACME-2006"]' "blocked by a row" "Edit scripts/lib/ns2005.sh only."
n=2006; while [ "$n" -le 2020 ]; do mk "ACME-$n" "To Do" Medium '[]' '["v1.0.1"]' '[]' "ns $n" "Edit scripts/lib/ns$n.sh only."; n=$((n + 1)); done
mk ACME-2030 "Done" Medium '[]' '[]' '[]' "blocker" "Edit scripts/lib/ns2030.sh only."
printf 'ACME-2002 Done\nACME-2003 !\nACME-2030 In Progress\n' > "$NS_STATUS"
NS_M="$M"

ns="$(ns_run "$NS_M" 0 --top 8 --why)"
check "11797: a plain run over 20 candidates starts the sorting 0 times" 0 "$(grep -c . "$NS_SORT_LOG")"
check "11797: it reads live only the blockers and the tickets printed or dropped at print, once each" \
    "ACME-2001,ACME-2002,ACME-2003,ACME-2006,ACME-2007,ACME-2008,ACME-2009,ACME-2010,ACME-2011,ACME-2030" "$(ns_reads)"
check "11797: 8 rows are printed" 8 "$(printf '%s\n' "$ns" | grep -cE '^(LOCAL|LOCAL\?|CLOUD)	')"
check "11797: the tickets of one step are read together, and those behind an unreadable one in the next call" \
    "ACME-2001 ACME-2002 ACME-2003 ACME-2007 ACME-2008 ACME-2009 ACME-2010|ACME-2006 ACME-2030|ACME-2007 ACME-2008 ACME-2009 ACME-2010|ACME-2011|" \
    "$(LC_ALL=C sort "$NS_JIRA_LOG.calls" | tr '\n' '|')"
has "11797: the list says how many tickets it read for its rows" "$ns" "# source row_reads=8"
has "11797: a ticket that is live To Do prints LOCAL" "$ns" "LOCAL	ACME-2006	"
check "11797: a ticket on scripts/hooks/ has hook" hook "$(ns_row "$ns" ACME-2001 | awk -F'\t' '{print $NF}')"
lacks "11797: a ticket off scripts/hooks/ has no hook" "$(ns_row "$ns" ACME-2006)" "	hook"
lacks "11797: a live Done ticket is not listed" "$ns" "LOCAL	ACME-2002	"
has "11797: and it is dropped with its live status" "$ns" "# drop ACME-2002 live status Done"
has "11797: the next candidate gets its slot" "$ns" "LOCAL	ACME-2011	"
lacks "11797: and no more than that" "$ns" "LOCAL	ACME-2012	"
has "11797: an unreadable ticket prints LOCAL?" "$ns" "LOCAL?	ACME-2003	"
has "11797: a blocker that is live open still drops its ticket" "$ns" "# drop ACME-2004 blocker ACME-2030 (reopened live)"

printf 'ACME-2030 Done\n' > "$NS_STATUS"
nsb="$(ns_run "$NS_M" 0 --top 8)"
has "11797: control: with the blocker Done live, its ticket is listed" "$nsb" "LOCAL	ACME-2004	"
has "11797: control: and the ticket read Done above is listed when it is To Do" "$nsb" "LOCAL	ACME-2002	"

printf 'ACME-2002 Done\nACME-2030 In Progress\n' > "$NS_STATUS"
nsn="$(ns_run "$NS_M" 0 --top 8 --no-classify)"
check "11797: control: --no-classify reads nothing live" "" "$(ns_reads)"
has "11797: control: --no-classify prints LOCAL? from the mirror alone" "$nsn" "LOCAL?	ACME-2002	"

nsc="$(ns_run "$NS_M" 0 --top 8 --classify)"
[ -s "$NS_SORT_LOG" ] && pass "11797: --classify starts the sorting" || fail "11797: --classify started no sorting"
check "11797: control: the sorting gives the same ticket hook" hook "$(ns_row "$nsc" ACME-2001 | awk -F'\t' '{print $NF}')"
for ns_args in "--resume-only --classify" "--classify --resume-only"; do
    read -r ns_a ns_b <<< "$ns_args"
    ns_run "$NS_M" 0 --top 8 "$ns_a" "$ns_b" > /dev/null
    # read-sink-ok: the log this suite's own stand-in wrote
    check "11797: $ns_args neither sorts nor reads live" "|" "$(cat "$NS_SORT_LOG")|$(ns_reads)"
done

printf 'ACME-2002 Done\nACME-2010 ~\nACME-2030 In Progress\n' > "$NS_STATUS"
nst="$(NEXT_DISPATCH_BATCH_S=4 ns_run "$NS_M" 0 --top 8)"
has "batch-stall: statuses read before a stalled one are kept" "$nst" "LOCAL	ACME-2009	"
has "batch-stall: the stalled ticket prints LOCAL?" "$nst" "LOCAL?	ACME-2010	"
: > "$NS_STATUS"
NS_OLD=1 NEXT_DISPATCH_BATCH_S=3 ns_run "$NS_M" 0 --top 8 > /dev/null
ns_old_single="$(grep -cv ' ' "$NS_JIRA_LOG.calls")"  # read-sink-ok: the log this suite's own stand-in wrote
[ "$ns_old_single" -ge 1 ] && [ "$ns_old_single" -lt 6 ] && pass "batch-limit: the key-by-key fallback stops at the batch limit ($ns_old_single single reads)" || fail "batch-limit: the key-by-key fallback read no key or ran past the batch limit ($ns_old_single single reads)"

ns_mirror series
mk ACME-2101 "To Do" Medium '[]' '["v1.0.1"]' '[]' "head" "Edit scripts/lib/ns-x.sh only."
mk ACME-2102 "To Do" Medium '[]' '["v1.0.1"]' '[]' "done joiner" "Edit scripts/lib/ns-x.sh only."
mk ACME-2103 "To Do" Medium '[]' '["v1.0.1"]' '[]' "hook joiner" "Edit scripts/lib/ns-x.sh and scripts/hooks/ns-join.sh."
mk ACME-2104 "To Do" Medium '[]' '["v1.0.1"]' '[]' "no join" "Edit scripts/lib/ns-y.sh only."
printf 'ACME-2102 Done\n' > "$NS_STATUS"
nss="$(ns_run "$M" 1 --top 1 --why)"
has "11797: a ticket that joins a series sets its hook; a live Done one does not join" "$nss" \
    "SERIES	LOCAL	ACME-2101,ACME-2103	Medium	v1.0.1	files=scripts/lib/ns-x.sh,scripts/hooks/ns-join.sh	hook"
has "11797: the live Done joiner is dropped with its live status" "$nss" "# drop ACME-2102 live status Done"
check "11797: a ticket that cannot join a full list is not read" "ACME-2101,ACME-2102,ACME-2103" "$(ns_reads)"

printf 'ACME-2101 !\n' > "$NS_STATUS"
nsq="$(ns_run "$M" 1 --top 1 --dispositions)"
has "11797: a series with one unreadable ticket prints LOCAL?" "$nsq" "SERIES	LOCAL?	ACME-2101,ACME-2102,ACME-2103	"
has "11797: and its dispositions say so" "$nsq" "# disposition ACME-2103 listed SERIES ACME-2101?"

ns_mirror hookhead
mk ACME-2111 "To Do" Medium '[]' '["v1.0.1"]' '[]' "hook head" "Edit scripts/hooks/ns-head.sh only."
mk ACME-2112 "To Do" Medium '[]' '["v1.0.1"]' '[]' "joiner" "Edit scripts/hooks/ns-head.sh only."
: > "$NS_STATUS"
nsh="$(ns_run "$M" 1 --top 1)"
has "11797: a series whose head writes a hook has hook" "$nsh" "SERIES	LOCAL	ACME-2111,ACME-2112	Medium	v1.0.1	files=scripts/hooks/ns-head.sh	hook"

ns_mirror design
cat > "$NS/core.js" <<'EOF'
const a = process.argv.slice(2);
if (a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('CORE ' + k + ' label core');
else { for (const k of a.slice(a.indexOf('--mirror') + 2)) console.log('NO-SPEC ' + k); process.exit(1); }
EOF
for n in 2201 2202; do mk "ACME-$n" "To Do" Medium '[]' '["v1.0.1"]' '[]' "core $n" "Edit scripts/lib/ns$n.sh only."; done
printf 'ACME-2201 Done\n' > "$NS_STATUS"
nsd="$(NEXT_DISPATCH_JIRA_CLI="$NS/core.js" ns_run "$M" 0 --top 1)"
has "11797: a live Done core ticket gives its slot to the next DESIGN row" "$nsd" "DESIGN	ACME-2202	"
lacks "11797: and prints no DESIGN row itself" "$nsd" "DESIGN	ACME-2201	"

M="$NS_M_SAVE"; printf '%s\n' "$NS_PRS_SAVE" > "$PRS_TSV"
bash "$HERE/testlib-next-dispatchable-series.sh" "$WORK" "$REAL_HOME" "$fails" "$M" "$M5" "$WORKER"
