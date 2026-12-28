#!/usr/bin/env bash
# Promise: ready-check.sh keeps a recording and a lane paper of an earlier head only over clean merges of main, and refuses every other head.
# shellcheck disable=SC2059  # the key prefix is spliced into printf format strings on purpose
# shellcheck disable=SC2015,SC2030,SC2031,SC2034,SC2153,SC2154
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
set -uo pipefail
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

DISP_HOME="$tmp/disp-home"; mkdir -p "$DISP_HOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$DISP_HOME/.config/himmel/go-hmac.key"

mk() { git -C "$REPO" commit-tree "$@" </dev/null; }
tree_with() {
    local base="$1" path="$2" text="$3" idx blob
    idx="$tmp/idx"; rm -f "$idx"
    GIT_INDEX_FILE="$idx" git -C "$REPO" read-tree "$base"
    blob=$(printf '%s\n' "$text" | git -C "$REPO" hash-object -w --stdin)
    GIT_INDEX_FILE="$idx" git -C "$REPO" update-index --add --cacheinfo "100644,$blob,$path"
    GIT_INDEX_FILE="$idx" git -C "$REPO" write-tree
}
join() { mk -m "Merge main" -p "$1" -p "$2" "$(git -C "$REPO" merge-tree --write-tree "$1" "$2" | head -n 1)"; }
onto_main() { git -C "$REPO" push -qf origin "$1:refs/heads/main" && git -C "$REPO" update-ref refs/remotes/origin/main "$1"; }

P="$SHA"
M0=$(git -C "$REPO" rev-parse "$P^")
M1=$(mk -m "chore: main moves" -p "$M0" "$(tree_with "$M0" main-a.txt a)")
M2=$(mk -m "chore: main moves again" -p "$M1" "$(tree_with "$M1" main-b.txt b)")
ONE=$(join "$P" "$M1")
TWO=$(join "$ONE" "$M2")
BYTE=$(mk -m "Merge main" -p "$P" -p "$M1" "$(tree_with "$ONE" docs/fixture.md 'the PR head!')")
MC=$(mk -m "chore: main adds the file" -p "$M0" "$(tree_with "$M0" docs/fixture.md 'main text')")
HAND=$(mk -m "Merge main" -p "$P" -p "$MC" "$(tree_with "$P" docs/fixture.md 'solved by hand')")
PV=$(mk -m "feat(x): [$KP-1] a version" -p "$P" "$(tree_with "$P" plugin.json '{"version": "0.4.2"}')")
MV=$(mk -m "chore: main bumps" -p "$M0" "$(tree_with "$M0" plugin.json '{"version": "0.4.3"}')")
HANDV=$(mk -m "Merge main" -p "$PV" -p "$MV" "$(tree_with "$PV" plugin.json '{"version": "0.4.4"}')")
SIDE=$(mk -m "feat(x): [$KP-1] another branch" -p "$M0" "$(tree_with "$M0" docs/side.md s)")
Q=$(mk -m "feat(x): [$KP-1] own commit" -p "$P" "$(tree_with "$P" docs/own.md o)")
OWN=$(join "$Q" "$M1")

mirror="$tmp/ev-mirror"; mkdir -p "$mirror" "$tmp/evbin"
printf '## Proof\n\nRun the suite and read the output.\n' > "$mirror/$KP-100.md"
EV_COMMENTS="$tmp/ev-comments.json"
cat > "$tmp/evbin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    "api repos/"*"/issues/"*"/comments"*) cat "$EV_COMMENTS"; exit 0 ;;
esac
exec "$EV_NEXT" "$@"
STUB
chmod +x "$tmp/evbin/gh"
recorded() {
    jq -n --arg b "$(printf 'before and after\n[manifest.json](u) sha256 \140%064d\140\n\n<!-- himmel:evidence-%s -->\n' 7 "$1")" \
        '[{author_association:"MEMBER",html_url:"https://example.invalid/c/1",body:$b}]' > "$EV_COMMENTS"
}

L_CACHE="$tmp/l22-cache"; L_LOGS="$L_CACHE/launch-logs"
L_ROOT="$tmp/l22-root"
L_BR=feat/"$kp"-100-thing
L_SCOPE=tester/tp-anchor
L_DIR="$L_ROOT/lane/$L_SCOPE/verdicts/lane-pr$PR"
mkdir -p "$L_LOGS" "$L_ROOT"
printf 'headed-arm-worker: profile=worker-impl lane=claudex model=gpt-6.1-sol role=worker session=%s-100-N7-thing session_id=s1 branch=%s repo=tp-anchor launched=2026-11-28T10:00:00Z\n' "$KP" "$L_BR" > "$L_LOGS/w.log"
lane_reset() { rm -rf "$L_ROOT/lane"; mkdir -p "$L_DIR"; }
lane_paper() {
    local f="$L_DIR/$1.md" mac
    {
        # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
        printf '# VERDICT lane-pr%s - %s\n\nwriter-session: s\nwritten-at: 2026-11-28T10:00:00Z\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %s\n' "$PR" "$1" "$2" "$3" "$PR"
        printf 'model: claude-opus-5-5\neffort: high\nlane-rubric: R1-R4\n\nR1-R4 read\n'
    } > "$f"
    mac=$(HOME="$DISP_HOME" bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" "$L_SCOPE" "lane-pr$PR" "$1" < "$f") || mac=x # read-sink-ok: $f is the fixture this function just wrote under the suite's temp dir
    printf 'mac: %s\n' "$mac" >> "$f"
}

go() {
    local next
    next="$tmp/bin/gh"
    : > "$GH_LOG"
    rc=0
    out="$(export HANDOVER_DIR="$L_ROOT" USER_SLUG=tester EV_COMMENTS EV_NEXT="$next" PATH="$tmp/evbin:$PATH"; SHA="$HEAD"; RUN_HOME="$DISP_HOME" RUN_LAUNCH_CACHE="$L_CACHE" RUN_JIRA_MIRROR="$mirror" run 2>&1)" || rc=$?
    ev_line=$(grep -F ' 25. ' <<< "$out" || true)
    lane_line=$(grep -F ' 22. ' <<< "$out" || true)
    base_reads=$(grep -c '\[\.base\.ref' "$GH_LOG" || true)
}
both() {
    reset_stubs
    onto_main "${MAIN:-$M2}"
    export STUB_OR_BASE_SHA="${BASE:-${MAIN:-$M2}}"
    HEAD="$1"
    recorded "$2"
    lane_reset
    lane_paper lane GO "$2"
    go
}
kept() {
    contains "$1: point 25 passes" "$ev_line" "[PASS] 25. evidence: ok https://example.invalid/c/1 (recorded at $2, only clean merges of main since)"
    contains "$1: point 22 passes and names the paper head" "$lane_line" "lane verdict GO for $2 (only clean merges of main since), model claude-opus-5-5"
}
refused() {
    contains "$1: point 25 fails as for this head" "$ev_line" "[FAIL] 25. evidence: FAIL no trusted before/after evidence for head ${HEAD:0:12}"
    contains "$1: point 22 fails" "$lane_line" "[FAIL] 22."
}

MAIN="$M1"; both "$ONE" "$P"; kept "J1 one clean merge" "$P"
carried_reads=$base_reads
MAIN="$M2"; both "$TWO" "$P"; kept "J1 two clean merges" "$P"

both "$P" "$P"
contains "I2 paper at the head: point 25 passes" "$ev_line" "[PASS] 25. evidence: ok https://example.invalid/c/1"
notcontains "I2 paper at the head: point 25 names no other head" "$ev_line" "recorded at"
contains "I2 paper at the head: point 22 passes" "$lane_line" "lane verdict GO for $P, model"
check "I2 paper at the head: fewer base reads than a carried paper" "$([ "$base_reads" -lt "$carried_reads" ] && echo yes || echo no)" "yes"

MAIN="$M1"; both "$BYTE" "$P"; refused "J2 one altered byte in the merge"
MAIN="$MC"; both "$HAND" "$P"; refused "J3 a conflict solved by hand"
MAIN="$MV"; both "$HANDV" "$PV"; refused "J3 a version line solved by hand"
MAIN="$M1"; both "$ONE" "$SIDE"; refused "J4 a paper of another branch"
MAIN="$M1"; both "$OWN" "$P"; refused "J6 an own commit after the paper"
MAIN="$M1"; BASE="$M0"; both "$ONE" "$P"; refused "J8 the base does not hold the merged commit"
unset BASE
STUB_OR_BASE_FAIL=1; export STUB_OR_BASE_FAIL
MAIN="$M1"; both "$ONE" "$P"
unset STUB_OR_BASE_FAIL
refused "J5 the base cannot be read"

reset_stubs
onto_main "$M1"
export STUB_OR_BASE_SHA="$M1"
HEAD="$ONE"; recorded "$P"; lane_reset; lane_paper lane GO "$P"
mv "$tmp/repo-origin.git" "$tmp/repo-origin.away"
git -C "$REPO" update-ref -d refs/remotes/origin/main
go
mv "$tmp/repo-origin.away" "$tmp/repo-origin.git"
refused "J5 main cannot be read"

MAIN="$M2"; export STUB_OR_BASE_SHA="$M2"
reset_stubs; onto_main "$M2"; export STUB_OR_BASE_SHA="$M2"
HEAD="$TWO"; recorded "$P"; lane_reset; lane_paper lane GO "$P"; lane_paper later NO-GO "$ONE"
go
contains "J7 a NO-GO between the paper and the head" "$lane_line" "[FAIL] 22."
contains "J7 ...is named for its head" "$lane_line" "is NO-GO for head $ONE"
lane_reset; lane_paper lane GO "$P"; lane_paper later NO-GO "$TWO"
go
contains "J7 a NO-GO at the head" "$lane_line" "is NO-GO for head $TWO"

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
else
    echo "FAIL: $fails"
    exit 1
fi
