#!/usr/bin/env bash
# shellcheck disable=SC2015
# Promise: a ticket a commit on main cites is classified, never a fresh build row; the all-version `# overdue-proof` and `# close-track` comments, the default fill-order record and the ND_STALE=1 pass stay inert and local.
# Fixture only (mirror, git main, logging gh stub); NEXT_DISPATCH overrides the script under test. bash 3.2-safe.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${NEXT_DISPATCH:-$HERE/next-dispatchable.sh}"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in: $2)" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1 (found '$3' in: $2)" ;; *) pass "$1" ;; esac; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi; }
KP=HIMMEL
TAB="$(printf '\t')"

TMP_ROOT="$(. "$HERE/../../lib/himmel-tmp.sh" && himmel_tmp_root)" && mkdir -p "$TMP_ROOT" || exit 1
WORK="$(mktemp -d "$TMP_ROOT/next-dispatch-close-track.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" HANDOVER_DIR="$WORK/ho" USER_SLUG=tester
mkdir -p "$HOME" "$HANDOVER_DIR" "$WORK/b"
export TICKET_STATUS_STATE_DIR="$WORK/ts-none" HIMMEL_ADMISSIONS_LEDGER="$WORK/ledger-none.jsonl"
export NEXT_DISPATCH_BODY_CACHE=off HIMMEL_CORE_CHECK_BATCH=off NEXT_DISPATCH_NOW=1796000000

mkdir -p "$WORK/notcore-stub"
cat > "$WORK/notcore-stub/index.js" <<'NCEOF'
const a = process.argv.slice(2);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
NCEOF
export NEXT_DISPATCH_JIRA_CLI="$WORK/notcore-stub/index.js"

GR="$WORK/git-main"; mkdir -p "$GR"
gc() { git -C "$GR" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
git -C "$GR" init -q -b main && gc commit -q --allow-empty -m "init" || { echo "FAIL: could not build the fixture main"; exit 1; }
commit() { printf '%s\n' "$2" > "$WORK/msg.txt"; gc commit -q --allow-empty -F "$WORK/msg.txt" || fail "could not commit: $1"; }
export NEXT_DISPATCH_GIT_DIR="$GR" NEXT_DISPATCH_MAIN_REF=main

commit whole "fix(x): [${KP}-30] shipped whole (#100)

## Ticket coverage

- ${KP}-30 shipped: done
- ${KP}-32 shipped as well: done

completes-ticket: yes"
commit replay "feat(t3): [${KP}-11400] [${KP}-12089] slim worker and harden provider overrides (#6758)

## Scope

- Add the checked worker profile.

## Ticket coverage

- worker profile and override hardening: done
- Codex manifest/role generation after ${KP}-12096: deferred →
${KP}-12096
- VM role launch and live effective context measurement: owed →
proof by 2026-12-12

Remaining: Codex manifest/role generation after ${KP}-12096; live VM role launch proof.

completes-ticket: no"
commit proofslice "feat(x): [${KP}-40] proof slice (#101)

## Ticket coverage

- the slice: done
- the replay: owed → proof by 2020-02-01

Completes ticket: no"
commit lostpart "feat(x): [${KP}-50] part one (#102)

## Ticket coverage

- part one: done
- the rest: deferred → ${KP}-51

Completes ticket: no"
commit handedopen "feat(x): [${KP}-52] part one (#103)

## Ticket coverage

- part one: done
- the rest: deferred → ${KP}-53

Completes ticket: no"
commit handedful "feat(x): [${KP}-54] part one (#104)

## Ticket coverage

- part one: done
- the rest: deferred → ${KP}-55

Completes ticket: no"
commit fulfils "fix(x): [${KP}-55] did the deferred part anyway (#105)

completes-ticket: yes"
commit codeslice "feat(x): [${KP}-60] code slice (#106)

Remaining: edit scripts/lib/rest60.sh

completes-ticket: no"

M="$WORK/jira-mirror/HIMMEL"; mkdir -p "$M"
printf 'v1.0.1\tfalse\t\n' > "$WORK/jira-mirror/HIMMEL.versions.tsv"
mk() {
    printf -- '---\nkey: "%s"\ntype: "Task"\nstatus: "%s"\nstatusCategory: "x"\npriority: "Medium"\nlabels: []\nfixVersions: ["v1.0.1"]\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# %s: %s\n\n## Description\n\n%s\n\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n' \
        "$1" "$2" "$1" "$3" "$4" > "$M/$1.md"
}
mk ${KP}-30 "To Do" "shipped whole, ticket still open" "Edit scripts/lib/s30.sh."
mk ${KP}-31 "To Do" "never built" "Edit scripts/lib/s31.sh."
mk ${KP}-32 "To Do" "cited by a coverage line only" "Edit scripts/lib/s32.sh."
mk ${KP}-40 "To Do" "merged slice, proof owed" "Edit scripts/lib/s40.sh."
mk ${KP}-50 "In Progress" "remainder handed to a wont-do ticket" "Edit scripts/lib/s50.sh."
mk ${KP}-51 "Won't Do" "the closed target" "Edit scripts/lib/s51.sh."
mk ${KP}-52 "In Progress" "remainder handed to an open ticket" "Edit scripts/lib/s52.sh."
mk ${KP}-53 "To Do" "the open target" "Edit scripts/lib/s53.sh."
mk ${KP}-54 "In Progress" "remainder handed to a ticket a commit fulfils" "Edit scripts/lib/s54.sh."
mk ${KP}-55 "Won't Do" "closed, but a commit on main did the work" "Edit scripts/lib/s55.sh."
mk ${KP}-60 "To Do" "merged code slice, code remains" "Edit scripts/lib/s60.sh."
mk ${KP}-12089 "In Progress" "the PR 6758 replay" "Edit scripts/lib/s12089.sh."

export GH_LOG="$WORK/gh.log"; : > "$GH_LOG"
cat > "$WORK/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
case "$1 $2" in
    "pr list") exit 0 ;;
    "pr view") exit 1 ;;
esac
exit 64
EOF
cat > "$WORK/gh-fail" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
case "$*" in
    *rateLimit* | "api -i user"*) printf 'HTTP/2.0 200 OK\r\nX-Ratelimit-Remaining: 4000\r\nX-Ratelimit-Reset: %s\r\n\r\n{}\n' "$(($(date +%s) + 1800))"; exit 0 ;;
esac
echo 'GraphQL: API rate limit already exceeded for user ID 1.' >&2
exit 1
EOF
export CLASSIFY_LOG="$WORK/classify.log"; : > "$CLASSIFY_LOG"
cat > "$WORK/classify" <<'EOF'
#!/usr/bin/env bash
for k in "$@"; do printf '%s\tLOCAL-NATIVE\tstub\n' "$k"; done
EOF
cat > "$WORK/classify-fail" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CLASSIFY_LOG"
exit 1
EOF
chmod +x "$WORK/gh" "$WORK/gh-fail" "$WORK/classify" "$WORK/classify-fail"
printf '{"schema":1,"workers":[]}\n' > "$WORK/b/fleet.json"

run() { NEXT_DISPATCH_MIRROR="$M" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" --classify --workers-from "$WORK/b/fleet.json" --owners "${KP}-999" "$@" 2>/dev/null; }
rows() { printf '%s\n' "$1" | grep -v '^#' || true; }
first_row_line() { printf '%s\n' "$1" | grep -n -m1 -v '^#' | cut -d: -f1; }

out="$(run --top 20)"
lacks "I14 PR 6758 replay: the partial ticket is no pool-done-candidate" "$out" "# pool-done-candidate ${KP}-12089"
has "I14 PR 6758 replay: the partial ticket is a RESUME row with its remainder" "$out" "RESUME${TAB}${KP}-12089${TAB}"
has "I14 PR 6758 replay: the row names the merged slice" "$out" "partial=PR #6758 merged"
has "I14 PR 6758 replay: the close-track line counts it as in progress" "$out" "${TAB}IN-PROGRESS${TAB}${KP}-12089${TAB}partial PR #6758: "
lacks "I14 a To Do ticket with a merged partial slice is never a fresh row" "$(rows "$out")" "LOCAL${TAB}${KP}-60${TAB}"
lacks "I14 and is not a done candidate" "$out" "# pool-done-candidate ${KP}-60"
has "I14 it is a RESUME row" "$out" "RESUME${TAB}${KP}-60${TAB}"
has "I14 and a PARTIAL-TODO close-track line" "$out" "${TAB}PARTIAL-TODO${TAB}${KP}-60${TAB}partial PR #106: edit scripts/lib/rest60.sh"
has "I14 a complete commit citing a To Do key by its coverage line is read from the body" "$out" "# pool-done-candidate ${KP}-32 a merged PR on main cites [${KP}-32] in its ticket coverage"
has "I25 a To Do ticket cited on main is a done candidate, not a build row" "$out" "# pool-done-candidate ${KP}-30 a merged PR on main cites [${KP}-30] in its subject"
lacks "I25 and never a LOCAL row" "$(rows "$out")" "${KP}-30${TAB}"
has "I25 MERGED-NOT-CLOSED close-track line for the complete merge" "$out" "# close-track${TAB}MERGED-NOT-CLOSED${TAB}${KP}-30${TAB}merged on main "
has "I25 a To Do ticket with no merged PR is UNBUILT: the unchanged fresh row" "$out" "LOCAL${TAB}${KP}-31${TAB}"
check "I25 the UNBUILT row keeps its layout (first field LOCAL, no new token)" "LOCAL" "$(printf '%s\n' "$out" | awk -F'\t' -v k="${KP}-31" '$2 == k { print $1 }')"
has "I25 proof-only: a MERGED-PROOF-OWED close-track line" "$out" "# close-track${TAB}MERGED-PROOF-OWED${TAB}${KP}-40${TAB}merged PR #101, proof open"
lacks "I25 the proof-only ticket is no fresh build row" "$(rows "$out")" "LOCAL${TAB}${KP}-40${TAB}"

has "I15 a remainder handed to a Won't Do target is LOST-DEFERRAL" "$out" "# close-track${TAB}LOST-DEFERRAL${TAB}${KP}-50${TAB}${KP}-50 -> ${KP}-51 (Won't Do)"
lacks "I15 and is never HANDED-OFF" "$out" "HANDED-OFF ${KP}-50"
has "I15 a remainder handed to an open ticket stays HANDED-OFF" "$out" "HANDED-OFF ${KP}-52: remainder on ${KP}-53"
has "I15 a target closed but fulfilled by a commit on main stays HANDED-OFF" "$out" "HANDED-OFF ${KP}-54: remainder on ${KP}-55"
lacks "I15 and prints no LOST-DEFERRAL for it" "$out" "${TAB}${KP}-54${TAB}${KP}-54 -> "
why50="$(NEXT_DISPATCH_MIRROR="$M" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --why-ticket ${KP}-50 --mirror "$M" 2>/dev/null)"
has "I15 --why-ticket names the lost-deferral gate" "$why50" "lost-deferral: remainder on ${KP}-51 closed unfulfilled (Won't Do)"
why52="$(NEXT_DISPATCH_MIRROR="$M" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --why-ticket ${KP}-52 --mirror "$M" 2>/dev/null)"
has "I15 --why-ticket keeps the plain hand-off gate for an open target" "$why52" "drop: remainder on ${KP}-53"
why54="$(NEXT_DISPATCH_MIRROR="$M" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --why-ticket ${KP}-54 --mirror "$M" 2>/dev/null)"
has "I15 --why-ticket keeps it for a target that a commit on main completes" "$why54" "drop: remainder on ${KP}-55"

OWEB="$WORK/b"
n=1
while [ "$n" -le 17 ]; do
    d="$(printf '2020-01-%02d' "$n")"
    case "$n" in
        3) bash "$HERE/owe.sh" add --bucket "$OWEB" --chief fx --kind proof --text "key null: check ${KP}-9003 later" --metadata "{\"due\":\"$d\"}" > /dev/null ;;
        *) bash "$HERE/owe.sh" add --bucket "$OWEB" --chief fx --kind proof --key "${KP}-90$(printf '%02d' "$n")" --text "run the replay $n" --metadata "{\"due\":\"$d\"}" > /dev/null ;;
    esac
    n=$((n + 1))
done
bash "$HERE/owe.sh" add --bucket "$OWEB" --chief fx --kind proof --key ${KP}-9099 --text "not due yet" --metadata '{"due":"2099-01-01"}' > /dev/null
out2="$(run --top 20)"
has "I16 the overdue header carries an uncapped total, the listed count and the cut" "$out2" "# overdue-proof total=19 listed=15 cut=4"
check "I16 exactly 15 overdue rows follow it" "15" "$(printf '%s\n' "$out2" | grep -c "^# overdue-proof${TAB}")"
has "I16 a key-null row takes the first key in its text" "$out2" "# overdue-proof${TAB}${KP}-9003${TAB}-${TAB}owed:o3${TAB}key null: check ${KP}-9003 later"
check "I16 the first open row is listed first" "owed:o1" "$(printf '%s\n' "$out2" | grep "^# overdue-proof${TAB}" | head -n 1 | cut -f4)"
lacks "I16 the last proof is beyond the listing cap" "$out2" "${KP}-9099"
check "I16 the header has the exact layout" "1" "$(printf '%s\n' "$out2" | grep -c '^# overdue-proof total=[0-9]* listed=[0-9]* cut=[0-9]*$')"
has "I16 the close-track header names all seven subs" "$out2" " lost-deferral=1 proof-failed-on-done=0 merged-proof-owed=1 merged-not-closed=1 cited-done=1 in-progress=1 partial-todo=1"
n_over="$(first_row_line "$out2")"
n_last_section="$(printf '%s\n' "$out2" | grep -n -E "^# (overdue-proof|close-track)" | tail -n 1 | cut -d: -f1)"
[ -n "$n_over" ] && [ -n "$n_last_section" ] && [ "$n_last_section" -lt "$n_over" ] && pass "I16 both sections print ahead of the first dispatchable row" || fail "I16 both sections print ahead of the first dispatchable row (last section line $n_last_section, first row line $n_over)"
awk_first="$(printf '%s\n' "$out2" | awk '/^# (overdue-proof|close-track)/ { print $2 }' | sort -u | tr '\n' ' ')"
check "I16 every new line's second whitespace field is a lowercase word, so pool_sig takes no key from it" "close-track overdue-proof " "$awk_first"
only="$(run --top 20 --priority-pool-only)"
has "I16 --priority-pool-only does not filter the overdue section by tier" "$only" "# overdue-proof total=19"
lacks "I16 a resume-only run prints neither section" "$(run --resume-only)" "# overdue-proof"

disp="$(run --top 20 --dispositions)"
base="$(printf '%s\n' "$disp" | grep -v -E "^# (overdue-proof|close-track)")"
with_row="$(printf '%s\nSTACKABLE %s-990 scripts/lib/x990.sh\n' "$disp" "$KP")"
without_row="$(printf '%s\nSTACKABLE %s-990 scripts/lib/x990.sh\n' "$base" "$KP")"
tick() { printf '%s\n' "$1" | bash "$HERE/tick.sh" --pool-dispositions 2>/dev/null; }
t_with="$(tick "$with_row")"; t_without="$(tick "$without_row")"
has "I16 the pool fixture carries a disposition row, so # pool-counts prints real counts" "$t_with" "# pool-counts "
lacks "I16 and not the ? placeholder" "$t_with" "# pool-counts ?"
check "I16 # pool-counts is byte-equal with and without the new sections" "$(printf '%s\n' "$t_without" | grep '^# pool-counts')" "$(printf '%s\n' "$t_with" | grep '^# pool-counts')"
check "I16 # pool-dispatchable is byte-equal with and without the new sections" "$(printf '%s\n' "$t_without" | grep '^# pool-dispatchable')" "$(printf '%s\n' "$t_with" | grep '^# pool-dispatchable')"
has "I16 the fixture holds a STACKABLE row, so the pool-keys compare is never vacuous" "$t_with" "STACKABLE ${KP}-990"
strip_keys() { printf '%s\n' "$1" | grep '^# pool-keys ' | sed -E 's/^# pool-keys [0-9]+ /# pool-keys /' | sort; }
check "I16 # pool-keys is equal as line-number-stripped kind-and-key sets" "$(strip_keys "$t_without")" "$(strip_keys "$t_with")"
inserted="$(( $(printf '%s\n' "$with_row" | wc -l) - $(printf '%s\n' "$without_row" | wc -l) ))"
raw_with="$(printf '%s\n' "$t_with" | grep '^# pool-keys ' | grep STACKABLE | awk '{ print $3 }')"
raw_without="$(printf '%s\n' "$t_without" | grep '^# pool-keys ' | grep STACKABLE | awk '{ print $3 }')"
check "I16 the raw numbered line moved by the inserted line count" "$inserted" "$((raw_with - raw_without))"

rm -f "$OWEB/owed.jsonl" "$OWEB/owed.jsonl.lock"
FO_PATH="$(bash "$HERE/priority.sh" path)"
out3="$(run --top 20)"
has "I16 with no owed row the proof-only partial ticket is the one overdue row, by its merged PR" "$out3" "# overdue-proof total=1 listed=1 cut=0"
has "I16 its row names the PR" "$out3" "# overdue-proof${TAB}${KP}-40${TAB}-${TAB}pr:#101${TAB}"
check "I23 with no flag and no line the absent default record is named by the last line" "# fill-order absent $FO_PATH" "$(printf '%s\n' "$out3" | tail -n 1)"
printf '{"op":"add","id":"o1","kind":"step","actor":"proof","key":"%s-40","source_pr":101,"text":"settled"}\n{"op":"close","ref":"o1","key":"validated:o2"}\n' "$KP" > "$OWEB/owed.jsonl" || exit 1
settled="$(run --top 20)" || exit 1
lacks "a settled ledger proof stays out of the PR fallback" "$settled" "pr:#101"
lacks "a settled ledger proof stays out of close-track" "$settled" "MERGED-PROOF-OWED${TAB}${KP}-40"
commit mixed "feat(x): [${KP}-40] handoff (#107)

## Ticket coverage

- the rest: deferred → ${KP}-51

Completes ticket: no"
mixed="$(run --top 20)" || exit 1
has "a settled proof does not hide a lost handoff" "$mixed" "LOST-DEFERRAL${TAB}${KP}-40${TAB}${KP}-40 -> ${KP}-51"
printf '{"op":"add","id":"o1","kind":"proof","key":"%s-40","text":"%s-40 PR #101: the replay: owed → proof by 2020-02-01"}\n{"op":"close","ref":"o1","key":"validated:o2"}\n' "$KP" "$KP" > "$OWEB/owed.jsonl" || exit 1
legacy="$(run --top 20)" || exit 1
has "the legacy proof prefix identifies the settled PR" "$legacy" "LOST-DEFERRAL${TAB}${KP}-40${TAB}${KP}-40 -> ${KP}-51"
jq -c 'select(.op == "add")' "$OWEB/owed.jsonl" > "$OWEB/legacy" || exit 1
mv "$OWEB/legacy" "$OWEB/owed.jsonl" || exit 1
printf '{"op":"add","id":"o2","kind":"proof","key":"%s-40","text":"revised check"}\n{"op":"close","ref":"o1","superseded_by":"o2"}\n' "$KP" >> "$OWEB/owed.jsonl" || exit 1
successor="$(run --top 20)" || exit 1
has "a rewritten successor keeps the original proof open" "$successor" "MERGED-PROOF-OWED${TAB}${KP}-40"
printf '{"op":"add","id":"o1","kind":"proof","key":"%s-40","text":"%s-40 PR #101: unrelated"}\n{"op":"close","ref":"o1","key":"done"}\n' "$KP" "$KP" > "$OWEB/owed.jsonl" || exit 1
other="$(run --top 20)" || exit 1
has "a PR prefix alone cannot settle the merged proof" "$other" "MERGED-PROOF-OWED${TAB}${KP}-40"
rm -f "$OWEB/owed.jsonl"
case "$FO_PATH" in
    "$HANDOVER_DIR"/tester/*)
        pass "I23 the path comes from priority.sh path under the fixture handover root and slug"
        mkdir -p "$(dirname "$FO_PATH")" && printf 'not json\n' > "$FO_PATH"
        out4="$(run --top 20)"
        has "I23 an existing but unreadable record at that path is read: the header says unreadable" "$(printf '%s\n' "$out4" | tail -n 1)" "# fill-order unreadable $FO_PATH "
        rm -f "$FO_PATH" ;;
    *) fail "I23 the path comes from priority.sh path under the fixture handover root and slug (got $FO_PATH); nothing written there" ;;
esac
out5="$(NEXT_DISPATCH_MIRROR="$M" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" HANDOVER_DIR="$WORK/no-such-root" USER_SLUG='' GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null bash "$SUT" --classify --owners ${KP}-999 --top 20 2>/dev/null)"
check "I23 with no path that resolves the last line says absent none" "# fill-order absent none" "$(printf '%s\n' "$out5" | tail -n 1)"

: > "$GH_LOG"
out6="$(NEXT_DISPATCH_MIRROR="$M" NEXT_DISPATCH_GH_CMD="$WORK/gh" GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" USER_SLUG='' bash "$SUT" --classify --owners ${KP}-999 --top 20 2>/dev/null)"
check "I23 with USER_SLUG unset the prelude makes no forge lookup" "0" "$(grep -c -e '^api user' -e 'api user -q' "$GH_LOG")"
has "I23 the run still names a default record or none" "$(printf '%s\n' "$out6" | tail -n 1)" "# fill-order absent "

: > "$GH_LOG"; : > "$CLASSIFY_LOG"
start_s="$(date +%s)"
stale="$(NEXT_DISPATCH_MIRROR="$M" NEXT_DISPATCH_GH_CMD="$WORK/gh-fail" GH_CMD="$WORK/gh-fail" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-fail" GHQ_PROBE_TIMEOUT=2 bash "$SUT" --classify --workers-from "$WORK/b/fleet.json" --owners ${KP}-999 --top 20 2>/dev/null)"
elapsed=$(( $(date +%s) - start_s ))
has "I24 the failing gh pauses the run and the stale pass answers on line 2" "$(printf '%s\n' "$stale" | sed -n 2p)" "# stale-gh rows="
[ "$elapsed" -le 5 ] && pass "I24 the whole paused run, stale pass included, ends within 5 s (${elapsed}s)" || fail "I24 the whole paused run ends within 5 s (${elapsed}s)"
check "I24 the only non-probe gh call is the one read that tripped the pause: no user-slug lookup, no read in the stale pass" "pr list" "$(grep -v -e rateLimit -e '^api -i user' "$GH_LOG" | cut -c1-7)"
check "I24 the classifier is never called" "0" "$(grep -c . "$CLASSIFY_LOG")"
for w in '# overdue-proof' '# close-track' LOST-DEFERRAL MERGED-PROOF-OWED PROOF-FAILED-ON-DONE UNBUILT; do
    lacks "I24 the stale pass prints no $w" "$stale" "$w"
done
lacks "I24 the stale pass prints no fill-order line" "$stale" "# fill-order"
lacks "I25 the stale pass withholds a To Do key cited on main" "$(rows "$stale")" "${KP}-30${TAB}"
has "I25 the stale pass still offers the unbuilt ticket as a hint-only stale-gh row" "$(printf '%s\n' "$stale" | grep "${TAB}${KP}-31${TAB}")" "${TAB}stale-gh"

for n in $(seq 70 101); do mk "${KP}-$n" "To Do" "cited on main" "Edit scripts/lib/s$n.sh."; done
other() { commit "$1" "feat(x): [${KP}-999] $1 (#$2)

## Ticket coverage

- $3: done

${4:-completes-ticket: yes}"; }
other slice 110 "one small part of ${KP}-70"
other sweep 111 "renamed the helpers of ${KP}-71"
other handoff 112 "the follow-up now sits with ${KP}-72"
commit owedrow "fix(x): [${KP}-73] shipped, a step still owed (#113)"
bash "$HERE/owe.sh" add --bucket "$OWEB" --chief fx --kind step --key ${KP}-73 --text "run it on the other host" > /dev/null || fail "could not add the owed row"
commit whole74 "fix(x): [${KP}-74] shipped (#114)"
commit later74 "fix(x): [${KP}-999] later slice (#115)

Remaining: ${KP}-74 needs its second half."
other closes 116 "the fix for ${KP}-75" "Closes ${KP}-75"
other named 117 "the fix for ${KP}-76" "Completes ticket: yes (${KP}-76)"
other two 118 "the fix for ${KP}-77, ${KP}-78 and ${KP}-79" "Closes ${KP}-77 and ${KP}-78, which ${KP}-79 found."
commit whole80 "fix(x): [${KP}-80] shipped (#119)"
bash "$HERE/owe.sh" add --bucket "$OWEB" --chief fx --kind step --key ${KP}-999 --text "close ${KP}-80 once this is run" > /dev/null || fail "could not add the second owed row"
commit whole81 "fix(x): [${KP}-81] shipped whole (#129)"
commit slice81 "fix(x): [${KP}-81] a later part (#120)

completes-ticket: no"
other done81 121 "${KP}-81"
commit whole82 "fix(x): [${KP}-82] shipped (#122)"
commit later82 "fix(x): [${KP}-999] later slice (#123)

Remaining: ${KP}-82 needs its second half."
other done82 124 "${KP}-82"
commit whole83 "fix(x): [${KP}-83] shipped (#125)"
commit revert83 "Revert \"fix(x): [${KP}-83] shipped (#125)\" (#126)"
commit whole84 "fix(x): [${KP}-84] shipped (#127)"
sha84="$(git -C "$GR" rev-parse HEAD)" && [ -n "$sha84" ] || { sha84=unread; fail "I26 the fixture commit of the last own merge is read"; }
sha84="${sha84:0:7}"
other done84 128 "${KP}-84"
commit whole85 "fix(x): [${KP}-85] shipped (#129)"
commit revert85 "revert(x): [${KP}-85] withdraw it (#130)"
commit whole86 "fix(x): [${KP}-86] shipped (#131)"
commit slice86 "fix(x): [${KP}-86] a later slice (#132)

## Ticket coverage

- ${KP}-86 slice: done

Completes ticket: no"
commit inline87 "fix(x): [${KP}-87] a first slice (#133)

Ticket: ${KP}-87. completes-ticket: no"
other cited88 134 "${KP}-88"
bash "$HERE/owe.sh" add --bucket "$OWEB" --chief fx --kind step --key ${KP}-88 --text "run it on the other host" > /dev/null || fail "could not add the cited key's owed row"
commit section89 "fix(x): [${KP}-89] a first slice (#135)

## Ticket coverage

- ${KP}-89 slice: done

## Remaining

- ${KP}-89 needs its second half."
commit whole90 "fix(x): [${KP}-90] shipped (#136)"
commit section90 "feat(x): [${KP}-999] a slice (#137)

## Ticket coverage

- ${KP}-90 slice: done

## Remaining

- ${KP}-90 needs its second half."
commit wrapped91 "fix(x): [${KP}-91] a first slice (#138)

## Ticket coverage

- first slice: done

Remaining:
${KP}-91 needs its second half."
commit whole92 "fix(x): [${KP}-92] shipped (#139)"
other later92 140 "${KP}-92" "Completes ticket: yes (${KP}-999), follow-up tracked in ${KP}-92"
other aside93 141 "the fix for ${KP}-93" "Completes ticket: yes (${KP}-999), follow-up tracked in ${KP}-93"
commit whole94 "fix(x): [${KP}-94] shipped (#142)"
other denied94 143 "${KP}-94" "completes-ticket: no (${KP}-94)"
commit whole95 "fix(x): [${KP}-95] shipped (#144)"
commit denied95 "feat(x): [${KP}-999] a slice (#145)

completes-ticket: no (${KP}-95)"
commit closes96 "feat(x): [${KP}-999] carries a fix (#146)

Closes ${KP}-96"
commit named97 "feat(x): [${KP}-999] carries another fix (#147)

Completes ticket: yes (${KP}-97)"
commit lower98 "feat(x): [${KP}-999] carries a third fix (#148)

closes $(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')-98

## Ticket coverage

- the fix for ${KP}-98: done"
commit mention99 "fix(x): [${KP}-99] documents the marker (#149)

Document the \`completes-ticket: no\` marker."
commit later100 "fix(x): [${KP}-100] a first slice (#150)

completes-ticket: yes

Ticket: ${KP}-100. completes-ticket: no"
commit coded101 "fix(x): [${KP}-101] a first slice (#151)

## Ticket coverage

- ${KP}-101 slice: done

- \`completes-ticket: no\`: the ticket stays open."
own="$(run --top 60)" || fail "the own-work run failed"
line() { printf '# close-track\tMERGED-NOT-CLOSED\t%s\t' "$1"; }
cited() { printf '# close-track\tCITED-DONE\t%s\t' "$1"; }
lacks "I26 a slice's coverage line for another key is not merged-not-closed" "$own" "$(line ${KP}-70)"
has "I26 a slice's coverage line for another key is cited-done" "$own" "$(cited ${KP}-70)"
lacks "I26 a rename sweep that lists keys is not merged-not-closed" "$own" "$(line ${KP}-71)"
has "I26 a rename sweep that lists keys is cited-done" "$own" "$(cited ${KP}-71)"
lacks "I26 a PR that hands work to a key is not merged-not-closed" "$own" "$(line ${KP}-72)"
has "I26 a PR that hands work to a key is cited-done" "$own" "$(cited ${KP}-72)"
check "I26 the header counts the cited-done rows" "$(printf '%s\n' "$own" | grep -c "$(printf '# close-track\tCITED-DONE\t')")" "$(printf '%s\n' "$own" | sed -n 's/^# close-track total=.* cited-done=\([0-9]*\).*/\1/p')"
lacks "I26 a key with an open owed row is not listed" "$own" "$(line ${KP}-73)"
lacks "I26 a key with an open owed row is not cited-done" "$own" "$(cited ${KP}-73)"
lacks "I26 a key a later Remaining: line names is not listed" "$own" "$(line ${KP}-74)"
lacks "I26 a key a later Remaining: line names is not cited-done" "$own" "$(cited ${KP}-74)"
has "I26 a Closes KEY line is listed" "$own" "$(line ${KP}-75)"
has "I26 a Closes line naming two keys counts the first" "$own" "$(line ${KP}-77)"
has "I26 a Closes line naming two keys counts the second" "$own" "$(line ${KP}-78)"
lacks "I26 a key named later in the Closes sentence is not counted" "$own" "$(line ${KP}-79)"
has "I26 a Completes ticket: yes line naming the key is listed" "$own" "$(line ${KP}-76)"
has "I26 the subject key stays listed" "$own" "$(line ${KP}-30)"
has "I26 an owed row of another key does not hold back a key its text names" "$own" "$(line ${KP}-80)"
has "I26 a partial own merge then another ticket's done is cited-done" "$own" "$(cited ${KP}-81)"
has "I26 a later done after a Remaining: line is cited-done" "$own" "$(cited ${KP}-82)"
lacks "I26 a revert is not own work" "$own" "$(line ${KP}-83)"
has "I26 a reverted ticket's row says so" "$own" "$(cited ${KP}-83)last merge is a revert, check before closing"
lacks "I26 a revert(scope) title is not own work" "$own" "$(line ${KP}-85)"
has "I26 a later merge that says it is not complete ends own work, coverage done or not" "$own" "$(cited ${KP}-86)its own merge says it is not complete, check before closing"
has "I26 a verdict inside a sentence is read" "$own" "$(cited ${KP}-87)its own merge says it is not complete, check before closing"
has "I26 the merged-not-closed row names the last own merge" "$own" "$(line ${KP}-84)merged on main ${sha84}"
lacks "I26 a cited key with an open owed row is not cited-done" "$own" "$(cited ${KP}-88)"
lacks "I26 a cited key with an open owed row is not listed" "$own" "$(line ${KP}-88)"
for n in 89 90 91; do
    lacks "I26 a merge's own remaining work holds ${KP}-$n back from the list" "$own" "$(line ${KP}-$n)"
    lacks "I26 a merge's own remaining work holds ${KP}-$n back from cited-done" "$own" "$(cited ${KP}-$n)"
done
has "I26 an earlier own merge stands when a later verdict only mentions the key" "$own" "$(line ${KP}-92)"
lacks "I26 a key later in a verdict line is not the merge's own work" "$own" "$(line ${KP}-93)"
has "I26 a key later in a verdict line leaves it cited-done" "$own" "$(cited ${KP}-93)"
for n in 94 95; do
    has "I26 another merge's no verdict naming ${KP}-$n ends its candidate" "$own" "$(cited ${KP}-$n)another ticket's merge says it is not complete, check before closing"
done
for n in 96 97; do
    lacks "I26 another merge's closing word with no coverage entry does not list ${KP}-$n" "$own" "$(line ${KP}-$n)"
    lacks "I26 nor puts ${KP}-$n in cited-done" "$own" "$(cited ${KP}-$n)"
    has "I26 ${KP}-$n is still offered for building" "$(rows "$own")" "LOCAL${TAB}${KP}-$n${TAB}"
done
has "I26 a lower-case Closes line is listed" "$own" "$(line ${KP}-98)"
has "I26 a verdict quoted as code inside prose is no verdict" "$own" "$(line ${KP}-99)"
has "I26 the last verdict wins over an earlier standalone yes" "$own" "$(cited ${KP}-100)its own merge says it is not complete, check before closing"
has "I26 a verdict written as code at the start of its line is read" "$own" "$(cited ${KP}-101)its own merge says it is not complete, check before closing"
rm -f "$OWEB/owed.jsonl" "$OWEB/owed.jsonl.lock"

decoy="$WORK/caller-repo"
cp -R "$GR" "$decoy" || fail "could not build the caller repository"
before="$(git -C "$decoy" rev-parse HEAD)"
(cd "$HERE/../../.." && GIT_DIR="$decoy/.git" GIT_WORK_TREE="$decoy" TMPDIR="$WORK" bash scripts/evidence/drivers/himmel/12547.sh) > "$WORK/proof.out" 2>&1
proof_rc=$?
check "the proof script commits nothing into the caller's repository" "$before" "$(git -C "$decoy" rev-parse HEAD)"
check "the proof script holds under a caller's GIT_DIR: $(tail -n 1 "$WORK/proof.out")" "0" "$proof_rc"

printf '\n%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
