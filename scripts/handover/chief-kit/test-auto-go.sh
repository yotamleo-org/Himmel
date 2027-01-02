#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016  # A && B || C is intentional in check()/contains(), as in test-ready-go.sh; the backticks in the Live state and RETASK fixtures are literal
# Promise: auto-go.sh never answers WOULD-GO or writes a GO file unless every GO check holds.
# test-auto-go.sh runs part a; test-auto-go-b.sh to -g.sh run --part b to g.
KP=HIMMEL
set -uo pipefail
auto_go_part=a
if [ "${1:-}" = --part ]; then
    case "${2:-}" in
        a|b|c|d|e|f|g) auto_go_part="$2" ;;
        *) echo "test-auto-go.sh: --part takes a, b, c or d, or e, f or g" >&2; exit 2 ;;
    esac
    shift 2
fi
_part() { [ "$auto_go_part" = "$1" ]; }

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${AUTO_GO_UNDER_TEST:-$HERE/auto-go.sh}"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_CONSOLE_RELAY CHIEF_SESSION_NAME GH_CMD STUB_LAND_FROM STUB_LAND_TO 2>/dev/null || true

tmp="$(mktemp -d "${TMPDIR:-/tmp}/auto-go-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd)"
export HOME="$tmp/home"; mkdir -p "$HOME"
export HANDOVER_DIR="$tmp/root"; mkdir -p "$HANDOVER_DIR"
export USER_SLUG=u
export HIMMEL_CEILINGS_LEDGER="$tmp/no-ceilings-ledger.tsv"
case "$HIMMEL_CEILINGS_LEDGER" in "$tmp"/*) ;; *) echo "FAIL: the ceilings ledger escapes the temp dir"; exit 1 ;; esac
unset HIMMEL_BUCKET_DIR

fails=0; failrows=""
check()   { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); failrows="$failrows$1 | "; }; }
contains() { grep -qF -e "$3" <<< "$2" && echo "ok - $1" || { echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); failrows="$failrows$1 | "; }; }
lacks()    { grep -qF -e "$3" <<< "$2"; case $? in
                1) echo "ok - $1" ;;
                0) echo "FAIL - $1: output contains [$3]"; fails=$((fails+1)); failrows="$failrows$1 | " ;;
                *) echo "FAIL - $1: grep errored"; fails=$((fails+1)); failrows="$failrows$1 | " ;;
            esac; }

# shellcheck source=scripts/handover/chief-kit/testlib-ready-pass.sh
# shellcheck disable=SC1091
. "$HERE/testlib-ready-pass.sh"
ready_pass_bin "$tmp/ready-bin"
export READY_STUB_DEFAULT_BODY='## Ticket coverage\n- ask: done\n\nRemaining: the docs follow\n\nRED then GREEN: the new row failed before the change\n'

VBUCKET="$(basename "$(dirname "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)")")"
ANCHOR="$tmp/anchors/$VBUCKET"
VBUCKET="$(printf '%s' "$VBUCKET" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
mkdir -p "$tmp/anchors"
git init -q --bare "$tmp/origin.git"
git init -q "$ANCHOR"
mkdir -p "$ANCHOR/scripts/lib" "$ANCHOR/scripts/guardrails"
cp "$HERE/../../lib/go-gate.sh" "$ANCHOR/scripts/lib/go-gate.sh"
mkdir -p "$ANCHOR/scripts/cr"
cp "$HERE/../../cr/impacted-suites.sh" "$HERE/../../cr/anchor-handoff.sh" "$ANCHOR/scripts/cr/"
cp "$HERE/../../lib/review-default-base.sh" "$ANCHOR/scripts/lib/"
cp "$HERE/../../lib/pr_remainder.py" "$ANCHOR/scripts/lib/pr_remainder.py"
cp "$HERE/../../lib/ticket-status.sh" "$HERE/../../lib/required-checks.sh" "$HERE/../../lib/prim.sh" "$HERE/../../lib/status-marker.sh" "$ANCHOR/scripts/lib/"
printf '[]\n' > "$ANCHOR/scripts/guardrails/himmel-adapters.json"
printf '[]\n' > "$ANCHOR/scripts/guardrails/himmel-adopted.json"
mkdir -p "$ANCHOR/scripts/evidence"
git -C "$ANCHOR" add -A
git -C "$ANCHOR" -c user.name=t -c user.email=t@t commit -q -m init
git -C "$ANCHOR" remote add origin "$tmp/origin.git"
git -C "$ANCHOR" push -q origin HEAD:refs/heads/main 2>/dev/null
git -C "$tmp/origin.git" symbolic-ref HEAD refs/heads/main
export READY_GO_ANCHOR="$ANCHOR" READY_CHECK_ANCHOR="$ANCHOR" AUTO_GO_ANCHOR="$ANCHOR"
AUDIT="$HANDOVER_DIR/u/$VBUCKET/auto-go.jsonl"
VDIR="$HANDOVER_DIR/u/$VBUCKET/verdicts"

mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
stub_cwd_nwo() {
    if [ "$(pwd -P)" = "$(cd "$AUTO_GO_ANCHOR" && pwd -P)" ]; then printf 'o/r\n'
    elif git rev-parse --git-dir >/dev/null 2>&1; then printf 'some/other\n'
    else echo "failed to run git: fatal: not a git repository (or any parent up to mount point /)" >&2; exit 1; fi
}
if [ "${STUB_CWD_GH:-0}" = 1 ]; then
    case "$*" in
        "repo view --json nameWithOwner"*|"repo view --json defaultBranchRef"*) stub_cwd_nwo >/dev/null ;;
        "repo view o/r --json defaultBranchRef"*) ;;
        "pr view 77 -R o/r "*) ;;
        "pr view "*"--json state,headRefOid,baseRefName"*)
            echo "GraphQL: Could not resolve to a PullRequest with the number of 77. (repository.pullRequest)" >&2; exit 1 ;;
    esac
    case "$*" in "repo view --json nameWithOwner"*) stub_cwd_nwo; exit 0 ;; esac
fi
case "$*" in
    "repo view --json nameWithOwner"*) [ "${STUB_NWO_FAIL:-0}" = 1 ] && { printf '%s\n' "${STUB_GH_ERR:-}" >&2; exit 1; }; printf '%s\n' "${STUB_NWO:-o/r}"; exit 0 ;;
    "repo view "*"--json defaultBranchRef"*) printf 'main\n'; exit 0 ;;
    "pr view "*"--json state,headRefOid,baseRefName"*)
        [ "${STUB_VIEW_FAIL:-0}" = 1 ] && { printf '%s\n' "${STUB_GH_ERR:-}" >&2; exit 1; }
        jq -n --arg s "${STUB_PR_STATE:-OPEN}" --arg h "${STUB_PR_HEAD:-$READY_STUB_HEAD}" --arg b "${STUB_PR_BASE:-main}" \
            --arg body "$(printf '%b' "${READY_STUB_BODY-}")" --arg title "${STUB_VIEW_TITLE-fix(x): [@@KP@@-1] t (#1)}" \
            '{state: $s, headRefOid: $h, baseRefName: $b, body: $body, title: $title}'; exit 0 ;;
    "pr view "*"--json headRefOid,state,title"*) jq -c '. + {title: "chore: keyless"}' "$STUB_GC/head-$3.json" 2>/dev/null || exit 1; exit 0 ;;
    "pr view "*"--json headRefOid,state"*) cat "$STUB_GC/head-$3.json" 2>/dev/null || exit 1; exit 0 ;;  # read-sink-ok: the stub reads its own fixture dir
    "pr view "*"--json title,body"*)
        jq -nc --arg t "${STUB_TITLE:-fix(x): [@@KP@@-1] t (#1)}" --arg b "$(printf '%b' "${READY_STUB_BODY-}")" '{title: $t, body: $b}'; exit 0 ;;
    "pr view "*"--json title"*)
        [ "${STUB_TITLE_NEEDS_R:-0}" = 1 ] && case "$*" in "pr view 77 -R o/r --json title"*) ;; *) echo "no git remotes found" >&2; exit 1 ;; esac
        printf '%s\n' "${STUB_TITLE:-fix(x): [@@KP@@-1] t (#1)}"; exit 0 ;;
    # a keyed title makes ready-check read the head and author; neither stub answers them otherwise and the two bounce the call forever
    "pr view "*"--json headRefOid --jq"*) printf '%s\n' "$READY_STUB_HEAD"; exit 0 ;;
    "pr view "*"--json author"*) printf 'someone\n'; exit 0 ;;
    *"contents/scripts/ci/ci-trust-paths.txt"*) printf '^scripts/ci/\n'; exit 0 ;;
    "api repos/"*"/pulls/"*"/commits"*)
        [ "${STUB_COMMITS_FAIL:-0}" = 1 ] && exit 1
        [ -z "${STUB_LAND_FROM:-}" ] || { mkdir -p "$STUB_LAND_TO" && cp -R "$STUB_LAND_FROM"/. "$STUB_LAND_TO"/; } || exit 1
        printf '%s\n' "${STUB_COMMIT_MSG:-fix(x): [@@KP@@-1] t}"; exit 0 ;;
    "api repos/"*"/pulls/"*"/files --paginate"*) printf '%s\t\n' "${STUB_FILE:-scripts/x.sh}"; exit 0 ;;
    *"pulls/"*"changed_files"*) printf '%s|1\n' "$READY_STUB_HEAD"; exit 0 ;;
esac
self=$(cd "$(dirname "$0")" && pwd)
IFS=:
for d in $PATH; do
    [ "$d" = "$self" ] && continue
    [ -x "$d/gh" ] && exec "$d/gh" "$@"
done
exit 1
STUB
sed -i.kpbak "s/@@KP@@/$KP/g" "$tmp/bin/gh"; rm -f "$tmp/bin/gh".kpbak  # prim-ok: test fixture placeholder fill
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$tmp/ready-bin:$PATH"

cat > "$tmp/jira" <<'STUB'
#!/usr/bin/env bash
[ "${STUB_JIRA_FAIL:-0}" = 1 ] && exit 1
[ "$1" = get ] || exit 2
v="STUB_LABELS_${2//-/_}"
case " $* " in *" --json "*) jq -n --arg k "$2" --arg l "${!v:-}" '{key: $k, fields: {labels: ($l | split(", "))}}'; exit ;; esac
printf '%s\tTask\t%s\tsummary\n' "$2" "${STUB_JIRA_STATUS:-In Review}"
[ -z "${!v:-}" ] || printf 'Labels: %s\n' "${!v}"
exit 0
STUB
chmod +x "$tmp/jira"
export READY_PASS_JIRA_NEXT="$tmp/jira"

mkdir -p "$tmp/gc"
cat > "$tmp/cpjira" <<'STUB'
#!/usr/bin/env bash
f="$STUB_GC/$1-$2.txt"
[ -f "$f" ] || exit 1
cat "$f"  # read-sink-ok: the stub reads its own fixture dir
exit 0
STUB
chmod +x "$tmp/cpjira"
export STUB_GC="$tmp/gc" CHAIN_PLAN_JIRA_CMD="$tmp/cpjira"

cat > "$tmp/bus" <<'STUB'
#!/usr/bin/env bash
[ "${STUB_BUS_FAIL:-0}" = 1 ] && { echo "bus: no such peer" >&2; exit 1; }
[ "$1" = send ] || exit 2
[ -z "${STUB_BUS_LAND_FROM:-}" ] || { mkdir -p "$STUB_BUS_LAND_TO" && cp -R "$STUB_BUS_LAND_FROM"/. "$STUB_BUS_LAND_TO"/; } || exit 1
if [ "${STUB_BUS_TOKFAIL:-0}" = 1 ]; then
    echo send >> "$STUB_BUS_DIR/sends"
    case "$3" in "${TMPDIR:-/tmp}"/*) ;; *) exit 2 ;; esac
    printf 'bus: rejected token %s: %s\n' "$(sed -n 's/^Your token `\(.*\)`\.$/\1/p' "$3")" "$(tr '\n' ' ' < "$3")" >&2; exit 1
fi
printf '%s\n' "$2" > "$STUB_BUS_DIR/to"
cp "$3" "$STUB_BUS_DIR/body"
echo send >> "$STUB_BUS_DIR/sends"
echo "sent #7 to $2"
STUB
cat > "$tmp/census" <<'STUB'
#!/usr/bin/env bash
[ -z "${STUB_CENSUS_LAND_FROM:-}" ] || { mkdir -p "$STUB_CENSUS_LAND_TO" && cp -R "$STUB_CENSUS_LAND_FROM"/. "$STUB_CENSUS_LAND_TO"/; } || exit 1
[ -z "${STUB_SESSION-x}" ] || printf '4242\t%s\tclaude-sonnet-5-5\t\n' "${STUB_SESSION:-@@KP@@-1-N1-feature-2026-10-31}"
STUB
sed -i.kpbak "s/@@KP@@/$KP/g" "$tmp/census"; rm -f "$tmp/census".kpbak  # prim-ok: test fixture placeholder fill
chmod +x "$tmp/bus" "$tmp/census"
mkdir -p "$tmp/busdir"
export AUTO_GO_BUS="$tmp/bus" AUTO_GO_CENSUS="$tmp/census" STUB_BUS_DIR="$tmp/busdir"

VSCOPE="u/$VBUCKET"
mkdir -p "$HOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
verdict() {
    local vf="$VDIR/$1/${4:-judge-$1}.md" vmac
    mkdir -p "$VDIR/$1"
    printf '# VERDICT %s - judge\n\n## Reason (scope asked)\n\nq\n\n## Verdict\n\n%s\n\npr: %s\nmodel: claude-opus-5-6\neffort: high\n\nreason\n\n## Evidence checked\n\ne\n' "$1" "$2" "${3:-77}" > "$vf"
    [ "${5:-1}" = 1 ] || return 0
    # shellcheck disable=SC2094  # the mac is computed from $vf's body before it is appended to
    # read-sink-ok: $vf is a verdict file this test just wrote under its own temp dir
    vmac="$(bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$HERE/../../lib/go-gate.sh" "$VSCOPE" "$1" "$(basename "$vf" .md)" < "$vf")" || { echo "FAIL: cannot sign $vf" >&2; return 1; }
    printf 'mac: %s\n' "$vmac" >> "$vf"
}

READY_REPO="$tmp/ready-repo"
git init -q "$READY_REPO"
cd "$READY_REPO" || { echo "FAIL: cd $READY_REPO" >&2; exit 1; }
export HIMMEL_REPO="$READY_REPO"
LEDGER="$(git rev-parse --path-format=absolute --git-common-dir)/cr-critic-scores.jsonl"

rgit() { git -C "$READY_REPO" -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }
mkdir -p "$READY_REPO/scripts/ci" "$READY_REPO/docs"
printf '^scripts/ci/\n' > "$READY_REPO/scripts/ci/ci-trust-paths.txt"
printf 'x\n' > "$READY_REPO/scripts/ci/x.sh"
rgit add -A && rgit commit -qm seed
printf 'c\n' > "$READY_REPO/docs/c.md"
rgit add -A && rgit commit -qm base
number_far_from_both_ends() { case "$(rgit rev-parse HEAD)" in [4-9ab]*) return 0 ;; *) return 1 ;; esac; }
basen=0
until number_far_from_both_ends; do
    basen=$((basen + 1))
    rgit commit -q --amend -m "base $basen"
done
JUDGED=$(rgit rev-parse HEAD)
rgit update-ref refs/remotes/origin/main "$JUDGED^"
ready_pass_origin "$READY_REPO" "$JUDGED^"
rgit update-ref refs/remotes/origin/main "$JUDGED"
SHA=$(ready_pass_repo "$READY_REPO") || { echo "FAIL: ready_pass_repo" >&2; exit 1; }
SHA2=$(ready_pass_repo "$READY_REPO" 2) || { echo "FAIL: ready_pass_repo" >&2; exit 1; }
rgit update-ref refs/remotes/origin/main "$JUDGED^"
export READY_STUB_HEAD="$SHA" READY_STUB_BRANCH=b
check "ready-check's owner-review line over the ready-pass fixture" "$(ready_pass_owner_review)" "$READY_PASS_OWNER_LINE"
NDOC=$(ready_pass_merge_main "$READY_REPO") || { echo "FAIL: ready_pass_merge_main" >&2; exit 1; }
rgit checkout -q -b plain "$JUDGED"
printf 'more\n' >> "$READY_REPO/docs/c.md"; rgit add -A && rgit commit -qm docs
NPLAIN=$(rgit rev-parse HEAD)
rgit checkout -q -
rgit checkout -q -b trust "$JUDGED"
printf 'y\n' >> "$READY_REPO/scripts/ci/x.sh"; rgit add -A && rgit commit -qm trust
NTRUST=$(rgit rev-parse HEAD)
rgit checkout -q -
rgit checkout -q -b docs2 "$NDOC"
NDOC2=$(ready_pass_merge_main "$READY_REPO")
CH=()
for _ in 3 4 5 6 7 8 9 10; do CH+=("$(ready_pass_merge_main "$READY_REPO")"); done
rgit checkout -q -
RB=$(rgit symbolic-ref --short HEAD)
rgit checkout -q -b psib "$JUDGED"
printf 's\n' >> "$READY_REPO/docs/s.md"; rgit add -A && rgit commit -qm psib; PSIB=$(rgit rev-parse HEAD)
printf 'x\n' >> "$READY_REPO/docs/s.md"; rgit add -A && rgit commit -qm px; PX=$(rgit rev-parse HEAD)
j3n=0
while :; do
    rgit checkout -q -B jh3 "$NDOC"
    printf 'j3 %s\n' "$j3n" > "$READY_REPO/docs/j3.md"; rgit add -A && rgit commit -qm "j3 $j3n"; J3=$(rgit rev-parse HEAD)
    [[ "$J3" > "$JUDGED" ]] && break
    j3n=$((j3n + 1))
done
J3C=$(ready_pass_merge_main "$READY_REPO")
while :; do
    rgit checkout -q -B hbh "$JUDGED"
    HB=$(ready_pass_merge_main "$READY_REPO")
    [[ "$HB" < "$JUDGED" ]] && break
done
HBN=$(ready_pass_merge_main "$READY_REPO")
rgit checkout -q "$RB"
MAINTIP=$(rgit rev-parse refs/remotes/origin/main)
R13=$(ready_pass_proof "$READY_REPO" "$JUDGED" refactor) || { echo "FAIL: ready_pass_proof" >&2; exit 1; }
F13=$(ready_pass_proof "$READY_REPO" "$JUDGED" fix) || { echo "FAIL: ready_pass_proof" >&2; exit 1; }
U13=$(ready_pass_commit "$READY_REPO" "$R13" scripts/x.sh x) || { echo "FAIL: ready_pass_commit" >&2; exit 1; }
M13=$(ready_pass_commit "$READY_REPO" "$R13" docs/m13.md m) || { echo "FAIL: ready_pass_commit" >&2; exit 1; }
V13=$(ready_pass_commit "$READY_REPO" "$U13" docs/m13.md m) || { echo "FAIL: ready_pass_commit" >&2; exit 1; }
V13=$(rgit commit-tree -p "$U13" -p "$M13" -m "merge main" "$V13^{tree}") || { echo "FAIL: commit-tree V13" >&2; exit 1; }
D13=$(ready_pass_commit "$READY_REPO" "$R13" "$READY_PASS_PROOF") || { echo "FAIL: ready_pass_commit" >&2; exit 1; }
for h13 in "$R13" "$F13" "$V13" "$D13"; do rgit update-ref "refs/heads/p13-$h13" "$h13"; done
SIDE="$tmp/side"
git clone -q "$READY_REPO" "$SIDE"
sgit() { git -C "$SIDE" -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }
sgit checkout -q -b asib "$NDOC"; printf 'a\n' > "$SIDE/docs/a.md"; sgit add -A && sgit commit -qm asib; ASIB=$(sgit rev-parse HEAD)
sgit update-ref refs/remotes/origin/main "$MAINTIP"
sgit checkout -q -b aside "$NDOC2"; ASIDE=$(ready_pass_merge_main "$SIDE")
git -C "$ANCHOR" fetch -q "$READY_REPO" '+refs/heads/*:refs/ready/*'
git -C "$ANCHOR" fetch -q "$SIDE" '+refs/heads/*:refs/side/*'
rgit update-ref refs/fx11956/sha "$SHA"
git -C "$ANCHOR" fetch -q "$READY_REPO" refs/fx11956/sha:refs/fx11956/sha
git -C "$ANCHOR" update-ref refs/remotes/origin/main "$(sgit rev-parse refs/remotes/origin/main)"
ln -s "$LEDGER" "$(git -C "$ANCHOR" rev-parse --path-format=absolute --git-common-dir)/cr-critic-scores.jsonl"
ready_pass_ledger "$READY_REPO" "$SHA" "$SHA2" "$JUDGED" "$NDOC" "$NPLAIN" "$NTRUST" "$NDOC2" "${CH[@]}" "$PSIB" "$PX" "$J3" "$J3C" "$HB" "$HBN" "$ASIB" "$ASIDE" "$R13" "$F13" "$U13" "$V13" "$D13"
cp "$LEDGER" "$tmp/ledger.base"

CHIEF="$tmp/chief.md"
WORKER="$tmp/$KP-1-N1-feature-2026-10-31.md"
FLEET="$tmp/chief.fleet.json"
write_fixtures() {
    {
        # shellcheck disable=SC2016  # the backticks are the Live state entry's literal markers
        printf '# chief\n\n## Live state\n\nworkers: `N1:CS-N1-tok1:lock:1`\n'
        [ -z "${2:-}" ] || printf '%s\n' "$2"
        printf 'queue: none\n\n## Results\n'
    } > "$CHIEF"
    case "${3:-}" in
        '> **Completes ticket:**'*) printf '# worker\n\n%s\n' "$3" > "$WORKER" ;;
        *) printf '# worker\n\n> **Completes ticket:** no\n%s\n' "${3:-}" > "$WORKER" ;;
    esac
    printf '{"schema":1,"workers":[{"doc":"%s","label":"N1","lane":"%s","added":"2026-10-31T00:00:00Z"}]}\n' "$WORKER" "${1:-native}" > "$FLEET"
}
reset() {
    unset STUB_NWO STUB_NWO_FAIL STUB_VIEW_FAIL STUB_PR_STATE STUB_PR_HEAD STUB_PR_BASE STUB_TITLE STUB_FILE STUB_COMMIT_MSG \
          STUB_COMMITS_FAIL STUB_JIRA_FAIL STUB_VIEW_TITLE STUB_LABELS_HIMMEL_1 STUB_LABELS_HIMMEL_2 2>/dev/null || true
    export READY_STUB_HEAD="$SHA"
    cp "$tmp/ledger.base" "$LEDGER"
    printf '[]\n' > "$ANCHOR/scripts/guardrails/himmel-adapters.json"
    printf '[]\n' > "$ANCHOR/scripts/guardrails/himmel-adopted.json"
    write_fixtures native
}
reset

run()    { OUT=$(bash "$SCRIPT" --doc "$CHIEF" --fleet "$FLEET" --worker N1 "$@" 2>&1); RC=$?; }
rawrun() { OUT=$(bash "$SCRIPT" "$@" 2>&1); RC=$?; }
audit_rows() { if [ -f "$AUDIT" ]; then wc -l < "$AUDIT" | tr -d ' '; else echo 0; fi; }
last_row()   { tail -n 1 "$AUDIT" 2>/dev/null; }
nogo()       { check "$1: no GO file written" "$(find "$HANDOVER_DIR" -path '*/.locks*' -type f 2>/dev/null | wc -l | tr -d ' ')" "0"; }
esc() {
    check    "$1: exit 10" "$RC" "10"
    contains "$1: ESCALATE auto-go $2" "$OUT" "ESCALATE auto-go $2 "
    lacks    "$1: no WOULD-GO" "$OUT" "WOULD-GO"
    check    "$1: audit outcome escalate" "$(last_row | jq -r .outcome)" "escalate"
    check    "$1: audit names the failed check" "$(last_row | jq -r '[.checks[] | select(.result == "fail")][0].n')" "$2"
    nogo     "$1"
}
if _part a; then

for args in "" "--dry-run 77" "--dry-run x1 $SHA" "--dry-run 077 $SHA" "--dry-run 77 ${SHA%?}" "--dry-run 77 ${SHA}0" \
            "--dry-run 77 0123456789ABCDEF0123456789abcdef01234567" "--dry-run --repo o/r 77 $SHA" "--bogus --dry-run 77 $SHA"; do
    # shellcheck disable=SC2086  # word-splitting the args string IS the point
    rawrun --doc "$CHIEF" --fleet "$FLEET" --worker N1 $args
    check "usage: [$args] -> exit 2" "$RC" "2"
done
rawrun --fleet "$FLEET" --worker N1 --dry-run 77 "$SHA";  check "usage: no --doc -> exit 2" "$RC" "2"
rawrun --doc "$CHIEF" --worker N1 --dry-run 77 "$SHA";    check "usage: no --fleet -> exit 2" "$RC" "2"
rawrun --doc "$CHIEF" --fleet "$FLEET" --dry-run 77 "$SHA"; check "usage: no --worker -> exit 2" "$RC" "2"
check    "usage errors write no audit row" "$(audit_rows)" "0"

HIMMEL_CONSOLE_RELAY=1 run --dry-run 77 "$SHA"
check "relay: exit 3" "$RC" "3"
OUT=$(HIMMEL_CONSOLE_LEG=1 env -u AUTO_GO_ANCHOR -u AUTO_GO_BUS -u AUTO_GO_CENSUS -u GH_CMD -u JIRA_CMD bash "$SCRIPT" --doc "$CHIEF" --fleet "$FLEET" --worker N1 --dry-run 77 "$SHA" 2>&1); RC=$?
check "chief-spawned worker: exit 3" "$RC" "3"
check "exit 3 writes no audit row" "$(audit_rows)" "0"
nogo  "exit 3"
OUT=$(env -u HIMMEL_CONSOLE_LEG -u AUTO_GO_ANCHOR -u AUTO_GO_BUS -u AUTO_GO_CENSUS -u GH_CMD -u JIRA_CMD HIMMEL_CONSOLE_JUDGE_NOVERDICT=1 bash "$SCRIPT" --doc "$CHIEF" --fleet "$FLEET" --worker N1 77 "$SHA" 2>&1); RC=$?
check    "desk (LEG unset, marker set): exit 3" "$RC" "3"
contains "desk (LEG unset, marker set): the chief-worker refusal" "$OUT" "chief-spawned worker"
check    "desk (LEG unset, marker set): no audit row" "$(audit_rows)" "0"
nogo     "desk (LEG unset, marker set)"
OUT=$(env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE_NOVERDICT -u AUTO_GO_ANCHOR -u AUTO_GO_BUS -u AUTO_GO_CENSUS -u GH_CMD -u JIRA_CMD HIMMEL_CONSOLE_JUDGE=1 bash "$SCRIPT" --doc "$CHIEF" --fleet "$FLEET" --worker N1 77 "$SHA" 2>&1); RC=$?
check    "judge (LEG and marker unset, JUDGE=1): exit 3" "$RC" "3"
contains "judge (LEG and marker unset, JUDGE=1): the chief-worker refusal" "$OUT" "chief-spawned worker"
check    "judge (LEG and marker unset, JUDGE=1): no audit row" "$(audit_rows)" "0"
nogo     "judge (LEG and marker unset, JUDGE=1)"

LIBTREE="$tmp/nolib"
mkdir -p "$LIBTREE/scripts/handover/chief-kit" "$LIBTREE/scripts/lib"
mkdir -p "$LIBTREE/scripts/cr"
cp "$SCRIPT" "$LIBTREE/scripts/handover/chief-kit/auto-go.sh"
cp "$HERE/../../lib/go-gate.sh" "$HERE/../../lib/handover-path.sh" "$HERE/../../lib/chokepoint-seam-guard.sh" "$LIBTREE/scripts/lib/"
cp "$HERE/../../lib/flock.sh" "$LIBTREE/scripts/lib/"
cp -R "$HERE/../../lib/flock-fallback" "$LIBTREE/scripts/lib/"
cp "$HERE/../../cr/anchor-handoff.sh" "$LIBTREE/scripts/cr/"
OUT=$(bash "$LIBTREE/scripts/handover/chief-kit/auto-go.sh" --doc "$CHIEF" --fleet "$FLEET" --worker N1 --dry-run 77 "$SHA" 2>&1); RC=$?
check    "no git-clean.sh: exit 1" "$RC" "1"
contains "no git-clean.sh: names the library" "$OUT" "scripts/lib/git-clean.sh"
lacks    "no git-clean.sh: no answer given" "$OUT" "WOULD-GO"
check    "no git-clean.sh: writes no audit row" "$(audit_rows)" "0"
cp "$HERE/../../lib/git-clean.sh" "$LIBTREE/scripts/lib/"
lib56() {
    sed -E "/^${1:-no_such} ?\\(\\) [({]\$/,/^[)}]\$/d" "$HERE/../../lib/go-gate.sh" > "$LIBTREE/scripts/lib/go-gate.sh"
    OUT=$([ -z "${1:-}" ] || { eval "$1() { return 0; }"; export -f "${1?}"; }; bash "$LIBTREE/scripts/handover/chief-kit/auto-go.sh" --doc "$CHIEF" --fleet "$FLEET" --worker N1 77 "$SHA" 2>&1); RC=$?
}
lib56
lacks    "11956-A15 control: the whole library loads" "$OUT" "cannot load scripts/lib/go-gate.sh"
for h in go_header_lines go_covering_go go_head_go go_judge_pending_holds go_earlier_nogo; do
    lib56 "$h"
    check    "11956-A15 no $h: only that helper is gone" "$(grep -c "^$h" "$LIBTREE/scripts/lib/go-gate.sh"):$(grep -cE '^(go_header_lines|go_covering_go|go_head_go|go_judge_pending_holds|go_earlier_nogo)\(\)' "$LIBTREE/scripts/lib/go-gate.sh")" "0:4"
    check    "11956-A15 no $h: exit 1" "$RC" "1"
    contains "11956-A15 no $h: names the library" "$OUT" "cannot load scripts/lib/go-gate.sh"
    nogo     "11956-A15 no $h"
    check    "11956-A15 no $h: nothing sent" "$(cat "$tmp/busdir/to" 2>/dev/null || echo none)" "none"
done

run --dry-run 77 "$SHA"
check    "clean: exit 0" "$RC" "0"
check    "clean: exactly WOULD-GO <pr> <head>" "$OUT" "WOULD-GO 77 $SHA"
check    "clean: one audit row" "$(audit_rows)" "1"
check    "clean: row pr/head/worker" "$(last_row | jq -r '[.pr, .head, .worker] | join(" ")')" "77 $SHA N1"
check    "clean: row outcome would-go" "$(last_row | jq -r .outcome)" "would-go"
check    "clean: checks 1-6 and 8 pass, in order" "$(last_row | jq -r '[.checks[] | select(.result != "pred-at-go") | .n] | join(",")')" "1,2,3,4,5,6,8"
check    "clean: check 5 (no judge needed) passes" "$(last_row | jq -r '.checks[] | select(.n == 5) | .result')" "pass"
check    "clean: no --graph is check7=pred-at-go" "$(last_row | jq -r '.checks[] | select(.n == 7) | .result')" "pred-at-go"
check    "clean: no GO written, so no qid, delta, go_file or bus" "$(last_row | jq -r '[.qid, .delta, .go_file, .bus] | map(tostring) | join(",")')" "null,null,null,null"
nogo     "clean"
run --dry-run 77 "$SHA"
check    "a second run appends a second row" "$(audit_rows)" "2"

export READY_STUB_TITLE='fix(x): ['"$KP"'-1] a partial change'
READY_STUB_BODY=$'## Ticket coverage\n- ask: done\n\nRED then GREEN: the new row failed before the change\n' run --dry-run 77 "$SHA"
check    "contract no, no remainder: exit 0" "$RC" "0"
check    "contract no, no remainder: WOULD-GO" "$OUT" "WOULD-GO 77 $SHA"
check    "contract no, no remainder: no verdict record written" "$(find "$VDIR" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
export READY_STUB_BODY=$'## Ticket coverage\n- ask: done\n\nRemaining: the docs follow\n\nRED then GREEN: the new row failed before the change\n'
run --dry-run 77 "$SHA"
check    "contract no, with a Remaining line: exit 0" "$RC" "0"
check    "contract no, with a Remaining line: WOULD-GO" "$OUT" "WOULD-GO 77 $SHA"
unset READY_STUB_BODY
write_fixtures native "" "" ; printf '# worker\n\n> **Completes ticket:** yes\n' > "$WORKER"
run --dry-run 77 "$SHA"
check    "contract yes, no remainder: exit 0" "$RC" "0"
check    "contract yes, no remainder: WOULD-GO" "$OUT" "WOULD-GO 77 $SHA"
unset READY_STUB_TITLE
reset

write_fixtures claudex;  run --dry-run 77 "$SHA";  esc "check 1 claudex worker" 1
write_fixtures unknown;  run --dry-run 77 "$SHA";  esc "check 1 lane unknown (never guessed native)" 1
write_fixtures native;   rawrun --doc "$CHIEF" --fleet "$FLEET" --worker N9 --dry-run 77 "$SHA"
check "check 1 worker not in the manifest: exit 10" "$RC" "10"
contains "check 1 worker not in the manifest: ESCALATE auto-go 1" "$OUT" "ESCALATE auto-go 1 "
reset
printf '[{"nwo":"o/r","merge_allowed":true,"himmel_branch":"x"}]\n' > "$ANCHOR/scripts/guardrails/himmel-adapters.json"
run --dry-run 77 "$SHA";  esc "check 1 adapter repo" 1
reset
printf '[{"nwo":"O/R","merge_allowed":false}]\n' > "$ANCHOR/scripts/guardrails/himmel-adopted.json"
run --dry-run 77 "$SHA";  esc "check 1 adopted repo (case-insensitive, merge_allowed irrelevant)" 1
reset
printf 'not json\n' > "$ANCHOR/scripts/guardrails/himmel-adopted.json"
run --dry-run 77 "$SHA";  esc "check 1 unreadable allowlist" 1
reset
rm -f "$ANCHOR/scripts/guardrails/himmel-adapters.json"
run --dry-run 77 "$SHA";  esc "check 1 a missing allowlist file (eligibility cannot be shown)" 1
reset
rm -f "$ANCHOR/scripts/guardrails/himmel-adopted.json"
run --dry-run 77 "$SHA";  esc "check 1 a missing adopted allowlist file" 1
reset
STUB_NWO=other/repo run --dry-run 77 "$SHA"
check "check 1 a repo outside the allowlists passes" "$RC" "0"
reset; STUB_NWO_FAIL=1 run --dry-run 77 "$SHA";  esc "check 1 gh cannot name the repo" 1
mkdir -p "$tmp/briefdir"
reset; rawrun --doc "$CHIEF" --fleet "$tmp/briefdir" --worker N1 --dry-run 77 "$SHA";  esc "check 1 a fleet manifest that is a directory" 1
reset

printf '{"schema":1,"workers":[{"doc":"%s","label":"N1","lane":"native","added":"2026-10-31T00:00:00Z"}]}\n' "$WORKER" > "$FLEET"
run --dry-run 77 "$SHA"
check    "check 1 a workers manifest resolves the worker (exit 0)" "$RC" "0"
contains "check 1 a workers manifest: WOULD-GO" "$OUT" "WOULD-GO 77 $SHA"
printf '# chief\n\n## Live state\n\nworkers: `N1:CS-N1-tok1:lock:1`\nqueue: none\n\n## Results\n' > "$CHIEF"
run --dry-run 77 "$SHA"
check    "check 1 a workers manifest still resolves (exit 0)" "$RC" "0"
printf '{"schema":1,"legs":[{"doc":"%s","label":"N1","lane":"claudex","added":"2026-10-31T00:00:00Z"}],"workers":[{"doc":"%s","label":"N1","lane":"native","added":"2026-10-31T00:00:00Z"}]}\n' "$WORKER" "$WORKER" > "$FLEET"
run --dry-run 77 "$SHA"
check    "check 1 with both arrays the workers one wins (native passes, exit 0)" "$RC" "0"
reset; printf '{"schema":1,"legs":[{"doc":"%s","label":"N1","lane":"native","added":"2026-10-31T00:00:00Z"}]}\n' "$WORKER" > "$FLEET"
run --dry-run 77 "$SHA";  esc "check 1 an old legs manifest is refused" 1
reset

STUB_PR_STATE=CLOSED run --dry-run 77 "$SHA";  esc "check 2 PR not open" 2
reset; STUB_PR_HEAD=$SHA2 run --dry-run 77 "$SHA";  esc "check 2 head moved" 2
reset; STUB_PR_BASE=feat/parent run --dry-run 77 "$SHA";  esc "check 2 base is not the default branch" 2
reset; STUB_VIEW_FAIL=1 run --dry-run 77 "$SHA";  esc "check 2 unreadable gh" 2
reset

mkdir -p "$tmp/nogit" "$tmp/otherclone"; git init -q "$tmp/otherclone"
cd "$tmp/nogit" || exit 1
STUB_CWD_GH=1 run --dry-run 77 "$SHA"
check    "10828 a non-git cwd: checks 1 and 2 pass" "$(last_row | jq -r '[.checks[] | select(.n <= 2) | "\(.n)=\(.result)"] | join(",")')" "1=pass,2=pass"
cd "$tmp/otherclone" || exit 1
STUB_CWD_GH=1 run --dry-run 77 "$SHA"
check    "10828 a cwd in another repo's clone: checks 1 and 2 pass" "$(last_row | jq -r '[.checks[] | select(.n <= 2) | "\(.n)=\(.result)"] | join(",")')" "1=pass,2=pass"
cd "$READY_REPO" || exit 1
reset; STUB_VIEW_FAIL=1 STUB_GH_ERR="GraphQL: Could not resolve to a PullRequest with the number of 77. (repository.pullRequest)" run --dry-run 77 "$SHA"
esc      "10828 a failed PR read" 2
contains "10828 a failed PR read: the ESCALATE line carries gh's error" "$OUT" "ESCALATE auto-go 2 cannot read the PR or the default branch of o/r (gh: GraphQL: Could not resolve to a PullRequest with the number of 77."
reset; STUB_VIEW_FAIL=1 STUB_GH_ERR="HTTP 403: API rate limit exceeded (https://api.github.com/graphql?access_token=ghp_SECRET0123456789abcdef)" run --dry-run 77 "$SHA"
contains "10828 a failed PR read: the 403 reason is kept" "$OUT" "HTTP 403: API rate limit exceeded (https://api.github.com/graphql"
lacks    "10828 a failed PR read: no URL query is kept" "$OUT" "access_token"
lacks    "10828 a failed PR read: no token is kept" "$OUT" "ghp_SECRET"
app_tok="ghs""_$(printf 'a_b.c-%.0s' $(seq 1 20))eeee"
reset; STUB_VIEW_FAIL=1 STUB_GH_ERR="HTTP 401: bad credentials for $app_tok" run --dry-run 77 "$SHA"
contains "6573 a failed PR read: the 401 reason is kept" "$OUT" "HTTP 401: bad credentials for"
lacks    "6573 a failed PR read: nothing of a long app token is kept" "$OUT" "eeee"
reset; STUB_NWO_FAIL=1 STUB_GH_ERR="failed to run git: fatal: not a git repository" run --dry-run 77 "$SHA"
esc      "10828 a failed repo-name read" 1
contains "10828 a failed repo-name read: the ESCALATE line carries gh's error" "$OUT" "(gh: failed to run git: fatal: not a git repository)"
reset

git -C "$READY_REPO" rev-parse --git-common-dir >/dev/null
READY_STUB_MSS=DIRTY run --dry-run 77 "$SHA";  esc "check 3 ready-check FAIL (the merge state is not clean)" 3
contains "check 3 names the failing line" "$OUT" "[FAIL] 1."
reset

STUB_LABELS_HIMMEL_1="ui, held" run --dry-run 77 "$SHA";  esc "check 4 held label" 4
for lab in operator-gated operator-decision operator operator-present; do
    reset; STUB_LABELS_HIMMEL_1="$lab" run --dry-run 77 "$SHA";  esc "check 4 label $lab" 4
done
reset; STUB_TITLE='fix(x): ['"$KP"'-1]['"$KP"'-2] t (#1)' STUB_LABELS_HIMMEL_2=held run --dry-run 77 "$SHA";  esc "check 4 a second key in the title is held" 4
reset; STUB_LABELS_HIMMEL_1="ui, needs-docs" run --dry-run 77 "$SHA"
check "check 4 an unrelated label passes" "$RC" "0"
reset; STUB_JIRA_FAIL=1 run --dry-run 77 "$SHA";  esc "check 4 unreadable Jira (never a pass)" 4
reset; STUB_TITLE='fix(x): no key here' run --dry-run 77 "$SHA";  esc "check 4 a title with no ticket key is unreadable" 4
reset; STUB_TITLE_NEEDS_R=1 run --dry-run 77 "$SHA"
check "10828 check 4 reads the title with the repo named (a gh that needs -R still passes)" "$RC" "0"
for hold in 'merge-hold: #77' 'merge-hold: 77' 'merge-hold: '"$KP"'-1' 'merge-hold: all' 'merge-hold: #12, #77'; do
    reset; write_fixtures native "$hold"; run --dry-run 77 "$SHA";  esc "check 4 [$hold]" 4
done
reset; write_fixtures native 'merge-hold: #99 '"$KP"'-9'; run --dry-run 77 "$SHA"
check "check 4 a merge-hold naming another PR and key passes" "$RC" "0"
reset; write_fixtures native 'merge-hold: none'; run --dry-run 77 "$SHA"
check "check 4 merge-hold: none passes" "$RC" "0"
reset; printf 'merge-hold: all\n' >> "$CHIEF"; run --dry-run 77 "$SHA"
check "check 4 a merge-hold line outside ## Live state is not read" "$RC" "0"
reset; write_fixtures native "" '> **Merge:** chief'; run --dry-run 77 "$SHA";  esc "check 4 brief says Merge: chief" 4
reset; mkdir -p "$tmp/briefdir"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1","lane":"native","added":"2026-10-31T00:00:00Z"}]}\n' "$tmp/briefdir" > "$FLEET"
run --dry-run 77 "$SHA";  esc "check 4 a brief that grep cannot read" 4
reset; rawrun --doc "$tmp/briefdir" --fleet "$FLEET" --worker N1 --dry-run 77 "$SHA";  esc "check 4 a chief doc that is a directory" 4
reset; rawrun --doc "$tmp/no-such-chief.md" --fleet "$FLEET" --worker N1 --dry-run 77 "$SHA";  esc "check 4 a missing chief doc" 4
reset

STUB_FILE=scripts/ci/x.sh run --dry-run 77 "$SHA";  esc "check 5 trust-path hit with no judge verdict" 5
contains "check 5 names the path" "$OUT" "scripts/ci/x.sh"
reset

LA="$HERE/../../cr/ledger-append.sh"
FHEAD=1080d424a81d7cb754e1abd312fa3d87467863b7
dout=$(CR_LEDGER="$LEDGER" bash "$LA" finding --branch b --head "$FHEAD" --model gpt-6.1-sol --id census-reset-1 \
    --severity imp --file scripts/x.sh --line 23 --verdict deferred --reason-code pre-existing \
    --reason "Pre-existing defect outside the approved scope; a follow-up is linked but not dispositioned" \
    --deferred-to "$KP"-6352 --fu-class hardening --fu-why no-check --text "an Important finding the worker deferred itself" 2>&1) \
    || { echo "FAIL: fixture finding was not written: $dout" >&2; exit 1; }
run --dry-run 77 "$SHA";  esc "check 6 deferred Important with no disposition" 6
reset

STUB_FILE=VERSION run --dry-run 77 "$SHA";  esc "check 8 changes the root VERSION file" 8
reset; STUB_FILE=plugins/x/VERSION run --dry-run 77 "$SHA"
check "check 8 a nested VERSION file is not a release cut" "$RC" "0"
reset; STUB_COMMIT_MSG=$'fix(x): ['"$KP"$'-1] t\n\nFixes-main-red: run=123' run --dry-run 77 "$SHA";  esc "check 8 declared fix for a red main" 8
reset; STUB_COMMITS_FAIL=1 run --dry-run 77 "$SHA";  esc "check 8 unreadable commit list" 8
reset; STUB_FILE=VERSION STUB_LABELS_HIMMEL_1=held run --dry-run 77 "$SHA";  esc "order: held label and VERSION escalate at 4, not 8" 4
reset

fi
NOW() { date -u +%Y-%m-%dT%H:%M:%SZ; }
graph_with()    { printf '{"generated_at":"%s","jira_links":"ok","nodes":[{"id":"#77","pr":77,"key":"'"$KP"'-1","head":"%s"}],"edges":[]}\n' "$(NOW)" "$SHA" > "$tmp/graph.json"; }
graph_without() { printf '{"generated_at":"%s","jira_links":"ok","nodes":[{"id":"#12","pr":12,"key":"'"$KP"'-3","head":"x"}],"edges":[]}\n' "$(NOW)" > "$tmp/graph.json"; }
printf '{"headRefOid":"%s","state":"OPEN"}\n' "$SHA" > "$tmp/gc/head-77.json"
: > "$tmp/gc/links-$KP-1.txt"
if _part a; then
graph_with
run --graph "$tmp/graph.json" --dry-run 77 "$SHA"
check    "check 7 a graph listing the PR, go-check OK: exit 0" "$RC" "0"
check    "check 7 go-check OK is a pass" "$(last_row | jq -r '.checks[] | select(.n == 7) | .result')" "pass"
graph_without
run --graph "$tmp/graph.json" --dry-run 77 "$SHA"
check    "check 7 a graph that does not list the PR: exit 0" "$RC" "0"
check    "check 7 not listed is check7=pred-at-go" "$(last_row | jq -r '.checks[] | select(.n == 7) | .result')" "pred-at-go"
printf 'not json\n' > "$tmp/graph.json"
run --graph "$tmp/graph.json" --dry-run 77 "$SHA";  esc "check 7 unreadable graph" 7
run --graph "$tmp/no-such-graph.json" --dry-run 77 "$SHA";  esc "check 7 missing graph file" 7
run --graph "$tmp/briefdir" --dry-run 77 "$SHA";  esc "check 7 a chain graph that is a directory" 7
graph_with
printf '{"headRefOid":"%s","state":"OPEN"}\n' "$SHA2" > "$tmp/gc/head-77.json"
run --graph "$tmp/graph.json" --dry-run 77 "$SHA";  esc "check 7 go-check REFUSE (the graph is stale against the live head)" 7
printf '{"headRefOid":"%s","state":"OPEN"}\n' "$SHA" > "$tmp/gc/head-77.json"
printf '{"generated_at":"%s","jira_links":"unreadable","nodes":[{"id":"#77","pr":77,"key":"'"$KP"'-1","head":"%s"}],"edges":[]}\n' "$(NOW)" "$SHA" > "$tmp/graph.json"
run --graph "$tmp/graph.json" --dry-run 77 "$SHA";  esc "check 7 go-check REFUSE (jira_links unreadable)" 7
reset

check "no run wrote anything under .locks" "$([ -e "$HANDOVER_DIR/.locks" ] && echo present || echo absent)" "absent"
check "audit rows are JSON lines" "$(jq -e . "$AUDIT" >/dev/null 2>&1 && echo yes || echo no)" "yes"
check "auto-go.sh reads no flag" "$(grep -cE 'himmel_flag|himmelFlag|HIMMEL_FLAG_|lib/flags' "$HERE/auto-go.sh" 2>/dev/null)" "0"
grep -vE '^[[:space:]]*(#|$)' "$HERE/../../ci/ci-trust-paths.txt" > "$tmp/trust.re"
check "auto-go.sh is a trust path" "$(printf 'scripts/handover/chief-kit/auto-go.sh\n' | grep -cEf "$tmp/trust.re")" "1"
fi
GOF="$HANDOVER_DIR/.locks/go/77.$SHA"
JLINE='This touches a guard/gate, so the chief runs an opus judge before GO.'
gofresh() { rm -rf "$HANDOVER_DIR/.locks" "$VDIR" "$HANDOVER_DIR/u/$VBUCKET/judge-pending"; rm -f "$AUDIT" "$tmp/busdir/to" "$tmp/busdir/body"; reset; }
gofile() { [ -f "${1:-$GOF}" ] && echo yes || echo no; }
bust()   { cat "$tmp/busdir/to" 2>/dev/null || echo none; }
q() { last_row | jq -r "$1"; }
dry_nothing() {
    check "$1: no GO file" "$(gofile)" "no"
    check "$1: nothing sent on the bus" "$(bust)" "none"
}
if _part a; then

gofresh; run 77 "$SHA"
check    "A1b ordinary: exit 0" "$RC" "0"
check    "A1b ordinary: GO-SENT <pr> <head> to <label> bus=<#n> qid=none" "$OUT" "GO-SENT 77 $SHA to N1 bus=#7 qid=none"
check    "A1b ordinary: the GO file exists" "$(gofile)" "yes"
contains "A1b ordinary: the GO file binds the head" "$(cat "$GOF" 2>/dev/null)" "head=$SHA"
contains "A1b ordinary: the GO file is signed" "$(cat "$GOF" 2>/dev/null)" "mac="
duplicate_sends=$(wc -l < "$tmp/busdir/sends")
first_out="$OUT"; first_rows=$(audit_rows)
run 77 "$SHA"
check "duplicate exact-head READY: exit 0 from recorded GO" "$RC" "0"
check "duplicate exact-head READY: no second bus send" "$(wc -l < "$tmp/busdir/sends")" "$duplicate_sends"
check "duplicate exact-head READY: replay the same receipt" "$OUT" "$first_out"
check "duplicate exact-head READY: no second audit entry" "$(audit_rows)" "$first_rows"
lacks    "A1b ordinary: a plain GO carries no trust-reviewed line" "$(cat "$GOF" 2>/dev/null)" "trust-reviewed="
check    "A1b ordinary: bus message goes to the worker's live session" "$(bust)" "$KP-1-N1-feature-2026-10-31"
BODY=$(cat "$tmp/busdir/body" 2>/dev/null)
contains "A1b ordinary: bus message is GO <pr> <head> - merge with: bash" "$BODY" "GO 77 $SHA - merge with: bash "
contains "A1b ordinary: bus message names the GO file" "$BODY" "--go $GOF"
contains "A1b ordinary: bus message quotes the worker's token" "$BODY" "\`CS-N1-tok1\`"
lacks    "A1b ordinary: completes-ticket no leaves the Jira transition off" "$BODY" "--jira-transition"
check    "A1b ordinary: audit outcome go" "$(q .outcome)" "go"
check    "A1b ordinary: audit go_file" "$(q .go_file)" "$GOF"
check    "A1b ordinary: audit bus" "$(q .bus)" "#7"
check    "A1b ordinary: audit qid and delta are null" "$(q '[.qid, .delta] | map(tostring) | join(",")')" "null,null"
check    "A1b ordinary: audit checks 1-6 and 8 pass" "$(q '[.checks[] | select(.result != "pred-at-go" and .result != "pass") | .n] | length')" "0"
check    "A1b ordinary: the signed GO record names auto-go and script" "$(grep -l -x 'model: auto-go' "$VDIR"/go-pr-77/*.md 2>/dev/null | xargs grep -l -x 'effort: script' 2>/dev/null | wc -l | tr -d ' ')" "1"
gofresh; write_fixtures native "" '> **Completes ticket:** yes'; run 77 "$SHA"
contains "A1b completes-ticket yes adds --jira-transition" "$(cat "$tmp/busdir/body" 2>/dev/null)" "--jira-transition --go $GOF"

gofresh
export REAL_FLOCK
REAL_FLOCK="$(type -P flock || echo "$HERE/../../lib/flock-fallback/flock")"
export MEET="$tmp/meet"
mkdir "$MEET"
cat > "$MEET/flock" <<'STUB'
#!/usr/bin/env bash
[ "$*" = 8 ] || exec "$REAL_FLOCK" "$@"
await_file() {
    for ((i=0; i<600; i++)); do [ -f "$MEET/$1" ] && return 0; sleep 0.1; done
    exit 2
}
if [ "$USER_SLUG" = u ]; then
    "$REAL_FLOCK" 8 || exit 2
    touch "$MEET/held"
    await_file tried
else
    await_file held
    "$REAL_FLOCK" -n 8
    echo $? > "$MEET/tried"
    exec "$REAL_FLOCK" 8
fi
STUB
chmod +x "$MEET/flock"
before_sends=$(wc -l < "$tmp/busdir/sends")
PATH="$MEET:$PATH" bash "$SCRIPT" --doc "$CHIEF" --fleet "$FLEET" --worker N1 77 "$SHA" > "$tmp/first" 2>&1 & first=$!
PATH="$MEET:$PATH" USER_SLUG=u2 bash "$SCRIPT" --doc "$CHIEF" --fleet "$FLEET" --worker N1 77 "$SHA" > "$tmp/second" 2>&1 & second=$!
wait "$first"; first_rc=$?
wait "$second"; second_rc=$?
check "two scopes: the second caller finds the lock held" "$(cat "$MEET/tried")" "1"
check "two scopes: one approval and one refusal" "$first_rc,$second_rc" "0,10"
contains "two scopes: delivery needs reconciliation" "$(cat "$tmp/second")" "ESCALATE auto-go 9 "
check "two scopes: one send" "$(( $(wc -l < "$tmp/busdir/sends") - before_sends ))" "1"
check "two scopes: the GO file exists" "$(gofile)" "yes"

export READY_STUB_TITLE='fix(x): ['"$KP"'-1] a partial change'
BODY_REST=$'## Ticket coverage\n- ask: done\n\nRemaining: the docs follow\n\nRED then GREEN: the new row failed before the change\n'
BODY_CLEAN=$'## Ticket coverage\n- ask: done\n\nRED then GREEN: the new row failed before the change\n'
BODY_OWED=$'## Ticket coverage\n- ask: done\n\n11061 live proof: owed \xe2\x86\x92 proof by 2026-12-05\n\nRED then GREEN: the new row failed before the change\n'
BRIEF_YES='> **Completes ticket:** yes'
fi
mline() { head -n 1 "$tmp/busdir/body" 2>/dev/null; }
if _part a; then
gofresh; write_fixtures native "" "$BRIEF_YES"; READY_STUB_BODY="completes-ticket: no"$'\n'"$BODY_REST" run 77 "$SHA"
check    "C1 body no over brief yes: exit 0" "$RC" "0"
lacks    "C1 body no over brief yes: the GO message has no --jira-transition" "$(mline)" "--jira-transition"
contains "C1 body no over brief yes: the GO message names why" "$(cat "$tmp/busdir/body" 2>/dev/null)" "contract no: contract no from the PR body, brief says yes; merge without --jira-transition"
contains "C1 body no over brief yes: the GO message names the GO file" "$(cat "$tmp/busdir/body" 2>/dev/null)" "--go $GOF"
check    "C6 body no over brief yes: check 3 audit reason" "$(q '.checks[] | select(.n == 3) | .reason')" "contract no from the PR body, brief says yes"
gofresh; write_fixtures native "" "$BRIEF_YES"; READY_STUB_BODY=$'completes-ticket: no\n## Ticket coverage\n- ask: done\n\nRED then GREEN: the new row failed before the change\n' run --dry-run 77 "$SHA"
check    "C8 body no over brief yes, no Remaining line: exit 0" "$RC" "0"
check    "C8 body no over brief yes, no Remaining line: ready-go runs under contract no" "$(q '.checks[] | select(.n == 3) | .reason')" "contract no from the PR body, brief says yes"
gofresh; write_fixtures native "" "$BRIEF_YES"; READY_STUB_BODY="completes-ticket: yes"$'\n'"$BODY_CLEAN" run 77 "$SHA"
contains "C2 body yes, brief yes, no remainder: the GO message carries --jira-transition" "$(cat "$tmp/busdir/body" 2>/dev/null)" "--jira-transition --go $GOF"
check    "C2 body yes, brief yes: no check 3 reason" "$(q '.checks[] | select(.n == 3) | .reason // "none"')" "none"
gofresh; write_fixtures native "" "$BRIEF_YES"; READY_STUB_BODY=$'completes-ticket: yes\ncompletes-ticket: no\n'"$BODY_CLEAN" run --dry-run 77 "$SHA"
esc      "A8 body names yes and no, brief yes" 3
contains "A8 body names yes and no: says so" "$OUT" "the PR body names both completes-ticket: yes and no"
gofresh; write_fixtures native "" "$BRIEF_YES"; READY_STUB_BODY="$BODY_REST" run 77 "$SHA"
check    "A2 no body line, a Remaining line, brief yes: exit 0" "$RC" "0"
lacks    "A2 a Remaining line, brief yes: the merge line has no --jira-transition" "$(mline)" "--jira-transition"
contains "A2 a Remaining line, brief yes: the message says why" "$(cat "$tmp/busdir/body" 2>/dev/null)" "contract no: the PR body leaves a remainder (remaining); merge without --jira-transition"
check    "A2 a Remaining line, brief yes: check 3 audit reason" "$(q '.checks[] | select(.n == 3) | .reason')" "the PR body leaves a remainder (remaining)"
gofresh; write_fixtures native "" "$BRIEF_YES"; READY_STUB_BODY="$BODY_OWED" run 77 "$SHA"
check    "A1 the PR 5894 shape (an owed line, no completes-ticket line), brief yes: exit 0" "$RC" "0"
lacks    "A1 the PR 5894 shape: the merge line has no --jira-transition" "$(mline)" "--jira-transition"
contains "A1 the PR 5894 shape: the message says why" "$(cat "$tmp/busdir/body" 2>/dev/null)" "contract no: the PR body leaves a remainder (remaining); merge without --jira-transition"
gofresh; write_fixtures native "" "$BRIEF_YES"; READY_STUB_BODY="$BODY_CLEAN" run 77 "$SHA"
contains "A3 brief yes, a clean body: the flag stays" "$(mline)" "--jira-transition --go $GOF"
check    "A3 brief yes, a clean body: no check 3 reason" "$(q '.checks[] | select(.n == 3) | .reason // "none"')" "none"
gofresh; printf '# worker\n\n## Results\n' > "$WORKER"; READY_STUB_BODY="$BODY_REST" run 77 "$SHA"
check    "A5 no brief line, no body line, a Remaining line: exit 0" "$RC" "0"
lacks    "A5 no contract on record: the merge line has no --jira-transition" "$(mline)" "--jira-transition"
contains "A5 no contract on record: the message says so" "$(cat "$tmp/busdir/body" 2>/dev/null)" "contract no: no contract on record; merge without --jira-transition"
check    "A5 no contract on record: check 3 audit reason" "$(q '.checks[] | select(.n == 3) | .reason')" "no contract on record"
gofresh; printf '# worker\n\n## Results\n' > "$WORKER"; READY_STUB_BODY="$BODY_CLEAN" run --dry-run 77 "$SHA"
check    "A5 no contract on record, a clean body: exit 0" "$RC" "0"
check    "A5 no contract on record, a clean body: ready-go runs under contract no" "$(q '.checks[] | select(.n == 3) | .reason')" "no contract on record"
gofresh; write_fixtures native "" "$BRIEF_YES"; READY_STUB_BODY="completes-ticket: yes"$'\n'"$BODY_REST" run --dry-run 77 "$SHA"
esc      "A6 body yes plus a Remaining line, brief yes" 3
contains "A6 body yes plus a Remaining line: says so" "$OUT" "the PR body says completes-ticket: yes but leaves a remainder (remaining)"
gofresh; write_fixtures native "" "$BRIEF_YES"; STUB_VIEW_TITLE='fix(x): no ticket key here' READY_STUB_BODY="$BODY_CLEAN" run --dry-run 77 "$SHA"
esc      "A7 no [KEY] in the title" 3
contains "A7 no [KEY] in the title: says the remainder is unreadable" "$OUT" "remainder unreadable"
gofresh; write_fixtures native "" "$BRIEF_YES"; cp "$ANCHOR/scripts/lib/pr_remainder.py" "$tmp/pr_remainder.keep"
printf 'import sys\nsys.exit(2)\n' > "$ANCHOR/scripts/lib/pr_remainder.py"; READY_STUB_BODY="$BODY_CLEAN" run --dry-run 77 "$SHA"
cp "$tmp/pr_remainder.keep" "$ANCHOR/scripts/lib/pr_remainder.py"
esc      "A7 the reader exits 2" 3
contains "A7 the reader exits 2: says the remainder is unreadable" "$OUT" "remainder unreadable"
for variant in 'completes-ticket: maybe' '  completes-ticket: no' $'```\ncompletes-ticket: no\n```' $'~~~\ncompletes-ticket: no\n~~~' $'```\nunclosed\ncompletes-ticket: no' $'```\n~~~\ncompletes-ticket: no\n~~~\n```' $'````\n```\ncompletes-ticket: no\n```\n````'; do
    gofresh; write_fixtures native "" "$BRIEF_YES"; READY_STUB_BODY=$'RED then GREEN: the new row failed before the change\n\n'"$variant"$'\n'"$BODY_CLEAN" run 77 "$SHA"
    contains "C5 ignored body line [$(printf '%s' "$variant" | tr '\n' '|')], brief yes: the brief's yes stands" "$(cat "$tmp/busdir/body" 2>/dev/null)" "--jira-transition --go $GOF"
done
gofresh; printf '# worker\n\n> **Completes ticket:** no\n\n## Results\n%s\n' "$BRIEF_YES" > "$WORKER"; READY_STUB_BODY="$BODY_CLEAN" run 77 "$SHA"
check    "B1 brief no, a yes under Results, a clean body: exit 0" "$RC" "0"
lacks    "B1 a yes under Results: no merge line with --jira-transition" "$(mline)" "--jira-transition"
gofresh; printf '# worker\n\n%s\n> **Completes ticket:** no\n' "$BRIEF_YES" > "$WORKER"; READY_STUB_BODY="$BODY_CLEAN" run 77 "$SHA"
check    "B2 a brief with a yes and a no line, a clean body: exit 0" "$RC" "0"
lacks    "B2 a brief with a yes and a no line: no merge line with --jira-transition" "$(mline)" "--jira-transition"
gofresh; write_fixtures native "" "$BRIEF_YES"; READY_STUB_BODY="$BODY_CLEAN"$'\n## Remaining\n- the docs follow\n' run 77 "$SHA"
check    "B3 brief yes, a list under a Remaining heading: exit 0" "$RC" "0"
lacks    "B3 a list under a Remaining heading: the merge line has no --jira-transition" "$(mline)" "--jira-transition"
contains "B3 a list under a Remaining heading: the message says why" "$(cat "$tmp/busdir/body" 2>/dev/null)" "contract no: the PR body leaves a remainder (remaining); merge without --jira-transition"
gofresh; printf '# worker\n\n%s\n\n## Results\n> **Completes ticket:** no\n' "$BRIEF_YES" > "$WORKER"; READY_STUB_BODY="$BODY_CLEAN" run 77 "$SHA"
contains "B4 brief yes, a no only under Results: the flag stays" "$(mline)" "--jira-transition --go $GOF"
gofresh; write_fixtures native ""; READY_STUB_BODY="completes-ticket: yes"$'\n'"$BODY_REST" run --dry-run 77 "$SHA"
esc      "C7 body yes over brief no" 3
contains "C7 body yes over brief no: names the body's yes" "$OUT" "the PR body says completes-ticket: yes"
contains "C7 body yes over brief no: names the brief's no" "$OUT" "the brief says no"
lacks    "C7 body yes over brief no: ready-go did not run" "$OUT" "[FAIL] 17"
unset READY_STUB_TITLE
fi
if _part b; then
gofresh

gofresh; verdict q1 "**GO** for head \`$SHA\`."
STUB_FILE=scripts/ci/x.sh run --dry-run 77 "$SHA"
check    "A1b dry-run with a judge GO: WOULD-GO" "$OUT" "WOULD-GO 77 $SHA"
check    "A1b dry-run: check 5 passes" "$(q '.checks[] | select(.n == 5) | .result')" "pass"
dry_nothing "A1b dry-run"

gofresh; verdict q1 "**GO** for head \`$SHA\`."
STUB_FILE=scripts/ci/x.sh run 77 "$SHA"
check    "A1b trust hit + judge GO: exit 0" "$RC" "0"
check    "A1b trust hit + judge GO: GO-SENT names the qid" "$OUT" "GO-SENT 77 $SHA to N1 bus=#7 qid=q1"
contains "A1b trust hit + judge GO: the GO file is trust-reviewed by the judge's qid" "$(cat "$GOF" 2>/dev/null)" "trust-reviewed=q1"
check    "A1b trust hit + judge GO: audit qid" "$(q .qid)" "q1"
check    "A1b trust hit + judge GO: audit delta stays null (a GO at the head itself)" "$(q .delta)" "null"
gofresh; verdict q1 "**GO** for head \`$SHA\`."; verdict q2 "**GO** for head \`$SHA\`."
STUB_FILE=scripts/ci/x.sh run 77 "$SHA"
check    "A1b two qids with GO at the head: exit 0" "$RC" "0"
gofresh; verdict q1 "**GO** for head \`$SHA\`."; verdict q2 "**NO-GO** for head \`$SHA\`."
STUB_FILE=scripts/ci/x.sh run 77 "$SHA";  esc "A1b a GO and a NO-GO at the head" 5
gofresh; verdict q1 "**GO** for head \`$SHA\`." 78
STUB_FILE=scripts/ci/x.sh run 77 "$SHA";  esc "A1b a GO that names another PR" 5
gofresh; verdict q1 "**GO** for head \`$SHA\`." 77 judge-q1 0
STUB_FILE=scripts/ci/x.sh run 77 "$SHA";  esc "A1b an unsigned GO" 5
gofresh; verdict q1 "**GO** for head \`$SHA\`."; verdict q3 "no verdict line here"
STUB_FILE=scripts/ci/x.sh run 77 "$SHA";  esc "A1b a GO beside an unparsed verdict of the PR" 5
gofresh; verdict q1 "**GO** for head \`$SHA2\`."
STUB_FILE=scripts/ci/x.sh run 77 "$SHA";  esc "A1b a GO at another head that no delta carries" 5

gofresh; write_fixtures native "" "> $JLINE"; run 77 "$SHA";  esc "A1b judge brief with no verdict" 5
gofresh; write_fixtures native "" "> $JLINE"; verdict q1 "**GO** for head \`$SHA\`."; run 77 "$SHA"
check    "A1b judge brief + judge GO: exit 0" "$RC" "0"
contains "A1b judge brief + judge GO: the GO is trust-reviewed" "$(cat "$GOF" 2>/dev/null)" "trust-reviewed=q1"

DOCS_NEED="every changed file is under docs/ or is a .md file"
gofresh; STUB_FILE=docs/x.md run 77 "$SHA";  esc "A1b docs PR with no verdict" 5
contains "A1b docs PR with no verdict: says what it needs" "$OUT" "$DOCS_NEED"
lacks    "A1b docs PR with no verdict: no decision number" "$OUT" "decision 286"
gofresh; STUB_FILE=README.md run 77 "$SHA";  esc "A1b a *.md file anywhere is a docs PR" 5
contains "A1b a *.md file anywhere: says what it needs" "$OUT" "$DOCS_NEED"
lacks    "A1b a *.md file anywhere: no decision number" "$OUT" "decision 286"
gofresh; verdict q1 "**GO** for head \`$SHA\`."; STUB_FILE=docs/x.md run 77 "$SHA"
check    "A1b docs PR + docs judge GO: exit 0" "$RC" "0"
C5WHY=$(last_row | jq -r '.checks[] | select(.n == 5) | .reason')
contains "A1b docs PR + docs judge GO: says what it needs" "$C5WHY" "$DOCS_NEED"
lacks    "A1b docs PR + docs judge GO: no decision number" "$C5WHY" "decision 286"
gofresh; run 77 "$SHA"
check    "A1b a non-docs PR needs no verdict (ordinary GO)" "$RC" "0"

run13() { STUB_PR_HEAD="$1" READY_STUB_HEAD="$1" run 77 "$1"; }
gofresh; run13 "$R13";  esc "13383 a new refactoring script with no verdict" 5
contains "13383 a new refactoring script: says what it needs" "$OUT" "refactoring proof"
gofresh; verdict q1 "**GO** for head \`$R13\`."; run13 "$R13"
check    "13383 a refactoring proof + judge GO: exit 0" "$RC" "0"
contains "13383 a refactoring proof + judge GO: the GO is trust-reviewed" "$(cat "$HANDOVER_DIR/.locks/go/77.$R13" 2>/dev/null)" "trust-reviewed=q1"
gofresh; run13 "$F13"
check    "13383 a fix proof needs no verdict" "$RC" "0"
rgit push -qf origin "$R13:refs/heads/main"
gofresh; run13 "$U13";  esc "13383 runtime code with an unchanged refactoring script" 5
rgit push -qf origin "$M13:refs/heads/main"
AMAIN=$(git -C "$ANCHOR" rev-parse refs/remotes/origin/main)
git -C "$ANCHOR" update-ref refs/remotes/origin/main "$M13"
check    "13383 setup: the later head is a clean merge of main" "$(bash -c '. "$1"; go_clean_main_merge "$2" "$3" "$4"' _ "$HERE/../../lib/go-gate.sh" "$ANCHOR" "$U13" "$V13")" "$M13"
gofresh; verdict q1 "**GO** for head \`$U13\`."; run13 "$V13";  esc "13383 a judge's GO at an earlier head is not carried for a refactoring" 5
check    "13383 ...and no no-op record is written" "$([ -e "$VDIR/q1/delta-noop-$V13.md" ] && echo yes || echo no)" "no"
git -C "$ANCHOR" update-ref refs/remotes/origin/main "$AMAIN"
gofresh; run13 "$D13"
check    "13383 a removed refactoring script needs no verdict" "$RC" "0"
rgit push -qf origin "$MAINTIP:refs/heads/main" && rgit fetch -q origin '+refs/heads/main:refs/remotes/origin/main'

gofresh; verdict qj "**GO** for head \`$JUDGED\`."
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC READY_STUB_HEAD=$NDOC run --dry-run 77 "$NDOC"
check    "A1b carried judge, dry-run: WOULD-GO" "$OUT" "WOULD-GO 77 $NDOC"
check    "A1b carried judge, dry-run: no no-op record" "$([ -e "$VDIR/qj/delta-noop-$NDOC.md" ] && echo yes || echo no)" "no"
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC READY_STUB_HEAD=$NDOC run 77 "$NDOC"
check    "A1b carried judge: exit 0" "$RC" "0"
check    "A1b carried judge: a delta no-op record is written for the new head" "$([ -e "$VDIR/qj/delta-noop-$NDOC.md" ] && echo yes || echo no)" "yes"
check    "A1b carried judge: audit qid" "$(q .qid)" "qj"
check    "A1b carried judge: audit delta none" "$(q .delta)" "none"
contains "A1b carried judge: the GO file is trust-reviewed by the carried qid" "$(cat "$HANDOVER_DIR/.locks/go/77.$NDOC" 2>/dev/null)" "trust-reviewed=qj"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."
HIMMEL_TMP_ROOT=relative/scratch STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC READY_STUB_HEAD=$NDOC run 77 "$NDOC";  esc "A1b a refused judge scratch root stops the carry" 9
contains "A1b a refused judge scratch root: the answer names the cause and the operator action" "$OUT" "set HIMMEL_TMP_ROOT to a disk directory"
check    "A1b a refused judge scratch root writes no no-op record" "$([ -e "$VDIR/qj/delta-noop-$NDOC.md" ] && echo yes || echo no)" "no"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NTRUST READY_STUB_HEAD=$NTRUST run 77 "$NTRUST";  esc "A1b a trust-path delta is not carried" 5
check    "A1b a trust-path delta writes no no-op record" "$([ -e "$VDIR/qj/delta-noop-$NTRUST.md" ] && echo yes || echo no)" "no"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NPLAIN READY_STUB_HEAD=$NPLAIN run 77 "$NPLAIN";  esc "13392 V9 a commit after the judge's GO that is no merge of main" 5
check    "13392 V9 ...writes no no-op record" "$([ -e "$VDIR/qj/delta-noop-$NPLAIN.md" ] && echo yes || echo no)" "no"
contains "13392 V9 ...and says a judge must rule on this head" "$OUT" "so a judge must rule on ${NPLAIN:0:8} itself"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; verdict qn "**NO-GO** for head \`$NDOC\`."
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC READY_STUB_HEAD=$NDOC run 77 "$NDOC";  esc "A1b a NO-GO at the head beats a carried GO" 5
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; verdict qn "**NO-GO** for head \`$JUDGED\`."
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC READY_STUB_HEAD=$NDOC run 77 "$NDOC";  esc "A1b a NO-GO by another qid at the judged head refuses the carry" 5
check    "A1b a NO-GO at the judged head: no no-op record" "$([ -e "$VDIR/qj/delta-noop-$NDOC.md" ] && echo yes || echo no)" "no"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; verdict qn "**NO-GO** for head \`$NDOC\`."
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC2 READY_STUB_HEAD=$NDOC2 run 77 "$NDOC2";  esc "A1b a NO-GO by another qid at an intermediate head refuses the carry" 5
check    "A1b a NO-GO at an intermediate head: no no-op record" "$([ -e "$VDIR/qj/delta-noop-$NDOC2.md" ] && echo yes || echo no)" "no"

gofresh; verdict qj "**GO** for head \`$JUDGED\`."; mkdir -p "$HANDOVER_DIR"; printf 'x\n' > "$HANDOVER_DIR/.locks"
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC2 READY_STUB_HEAD=$NDOC2 run 77 "$NDOC2"
contains "A1b go.sh refuses after a carry: the answer names the no-op record it left" "$OUT" "delta no-op record for qj"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; mkdir -p "$HANDOVER_DIR"; printf 'x\n' > "$HANDOVER_DIR/.locks"
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC READY_STUB_HEAD=$NDOC run 77 "$NDOC"
rm -rf "$HANDOVER_DIR/.locks"; verdict qn "**NO-GO** for head \`$JUDGED\`."
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC2 READY_STUB_HEAD=$NDOC2 run 77 "$NDOC2";  esc "A1b a NO-GO at the judged head refuses a carry that can start from a no-op record" 5
contains "A1b a carry that can start from a no-op record: the refusal names the NO-GO" "$OUT" "holds a NO-GO"
rm -f "$VDIR/qj/judge-qj.md"; rm -f "$AUDIT"
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC2 READY_STUB_HEAD=$NDOC2 run 77 "$NDOC2";  esc "A1b a NO-GO at the judged head refuses a carry whose only record is the no-op" 5
contains "A1b a carry whose only record is the no-op: the refusal names the NO-GO" "$OUT" "holds a NO-GO"
fi
noop() {
    local nvf="$VDIR/qj/delta-noop-$1.md" nmac
    mkdir -p "$VDIR/qj"
    # shellcheck disable=SC2016  # the backticks are literal text in the verdict file
    printf '# VERDICT qj - delta-noop-%s\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: %s\nmodel: auto-go\neffort: script\ndelta: no-op\ndelta-judged: %s\ndelta-class: none\ndelta-main: %s\n\nevidence\n' "$1" "$1" "${3:-77}" "$2" "$(git -C "$ANCHOR" merge-base "$1" refs/remotes/origin/main)" > "$nvf"
    # shellcheck disable=SC2094  # the mac is computed from $nvf's body before it is appended to
    # read-sink-ok: $nvf is a verdict file this test just wrote under its own temp dir
    nmac="$(bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$HERE/../../lib/go-gate.sh" "$VSCOPE" qj "delta-noop-$1" < "$nvf")" || return 1
    printf 'mac: %s\n' "$nmac" >> "$nvf"
}
hverdict() {
    local vf="$VDIR/$1/${5:-judge-$1}.md" vmac
    mkdir -p "$VDIR/$1"
    printf '# VERDICT %s - judge\n\nwritten-at: %s\n\n## Verdict\n\n%s\n\npr: 77\nmodel: claude-opus-5-6\neffort: high\n%s\n\nclass: other\nclass-reason: CI was not finished\n\n## Evidence checked\n\ne\n' "$1" "$3" "$2" "$4" > "$vf"
    # shellcheck disable=SC2094  # the mac is computed from $vf's body before it is appended to
    # read-sink-ok: $vf is a verdict file this test just wrote under its own temp dir
    vmac="$(bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$HERE/../../lib/go-gate.sh" "$VSCOPE" "$1" "$(basename "$vf" .md)" < "$vf")" || { echo "FAIL: cannot sign $vf" >&2; return 1; }
    printf 'mac: %s\n' "$vmac" >> "$vf"
}
ksha() { bash -c '. "$1"; _go_sha256 < "$2"' _ "$HERE/../../lib/go-gate.sh" "$VDIR/qk/judge-qk.md"; }
if _part b; then
T1_AG=2026-11-01T00:00:00Z T2_AG=2026-11-02T00:00:00Z
gofresh; hverdict qk "**NO-GO** for head \`$SHA\`." "$T1_AG" "nogo-cause: ci"
hverdict qj "**GO** for head \`$SHA\`." "$T2_AG" "supersedes: qk/judge-qk:$(ksha)"
STUB_FILE=scripts/ci/x.sh run --dry-run 77 "$SHA";  esc "11542 S1: a named NO-GO at the current head escalates, never WOULD-GO" 5
gofresh; hverdict qk "**NO-GO** for head \`$SHA\`." "$T1_AG" "nogo-cause: ci"
hverdict qj "**GO** for head \`$SHA\`." "$T2_AG" ""
STUB_FILE=scripts/ci/x.sh run --dry-run 77 "$SHA";  esc "11542 S2: an unnamed NO-GO at the current head escalates" 5
gofresh; hverdict qk "**NO-GO** for head \`$JUDGED\`." "$T1_AG" "nogo-cause: ci"
hverdict qj "**GO** for head \`$JUDGED\`." "$T2_AG" ""
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC READY_STUB_HEAD=$NDOC run --dry-run 77 "$NDOC";  esc "11542 9845-a: K's older NO-GO at the carried root that qj's GO does not name refuses the carry" 5
gofresh; hverdict qk "**NO-GO** for head \`$JUDGED\`." "$T1_AG" "nogo-cause: ci"
hverdict qj "**GO** for head \`$JUDGED\`." "$T2_AG" "supersedes: qk/judge-qk:$(ksha)"
noop "$NDOC" "$JUDGED"
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC READY_STUB_HEAD=$NDOC run --dry-run 77 "$NDOC"
check    "11542 9845-a2: a no-op record at the head resting on qj's GO naming K, dry-run: WOULD-GO" "$OUT" "WOULD-GO 77 $NDOC"
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC READY_STUB_HEAD=$NDOC run 77 "$NDOC"
check    "11542 9845-a2: go.sh writes the GO (exit 0)" "$RC" "0"
check    "11542 9845-a2: the GO file stands" "$(gofile "$HANDOVER_DIR/.locks/go/77.$NDOC")" "yes"
gofresh; hverdict qk "**NO-GO** for head \`$JUDGED\`." "$T1_AG" "nogo-cause: ci"
hverdict qj "**GO** for head \`$JUDGED\`." "$T2_AG" "supersedes: qk/judge-qk:$(ksha)"
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC READY_STUB_HEAD=$NDOC run --dry-run 77 "$NDOC"
check    "11542 C1: qj's GO at the root names K's older ci NO-GO there, no qj record at the head, dry-run: WOULD-GO" "$OUT" "WOULD-GO 77 $NDOC"
check    "11542 C1: dry-run writes no no-op record" "$([ -e "$VDIR/qj/delta-noop-$NDOC.md" ] && echo yes || echo no)" "no"
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC READY_STUB_HEAD=$NDOC run 77 "$NDOC"
check    "11542 C1: the non-dry run exits 0" "$RC" "0"
check    "11542 C1: it writes delta-noop-<head>" "$([ -e "$VDIR/qj/delta-noop-$NDOC.md" ] && echo yes || echo no)" "yes"
check    "11542 C1: ...and go.sh's GO stands beside it, so no record is left by a refusal" "$(gofile "$HANDOVER_DIR/.locks/go/77.$NDOC")" "yes"

gofresh; verdict qj "**GO** for head \`$JUDGED\`."
noop "$NDOC" "$JUDGED"; noop "$NDOC2" "$NDOC"
check    "A1b chain: the two no-op records exist" "$(set -- "$VDIR"/qj/delta-noop-*; echo $#)" "2"
verdict qn "**NO-GO** for head \`$JUDGED\`."
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC2 READY_STUB_HEAD=$NDOC2 run 77 "$NDOC2";  esc "A1b a no-op chain of two: a NO-GO at the root refuses (head with the record)" 5
contains "A1b a no-op chain of two (head with the record): the refusal names the NO-GO" "$OUT" "holds a NO-GO"
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=${CH[0]} READY_STUB_HEAD=${CH[0]} run 77 "${CH[0]}";  esc "A1b a no-op chain of two: a NO-GO at the root refuses (carry loop)" 5
gofresh; verdict qj "**GO** for head \`$JUDGED\`."
noop "$NDOC" "$JUDGED"; noop "$NDOC2" "$NDOC"; noop "${CH[0]}" "$NDOC2"; noop "${CH[1]}" "${CH[0]}"; noop "${CH[2]}" "${CH[1]}"
noop "${CH[3]}" "${CH[2]}"; noop "${CH[4]}" "${CH[3]}"; noop "${CH[5]}" "${CH[4]}"; noop "${CH[6]}" "${CH[5]}"
check    "A1b chain: nine no-op records exist" "$(set -- "$VDIR"/qj/delta-noop-*; echo $#)" "9"
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=${CH[6]} READY_STUB_HEAD=${CH[6]} run 77 "${CH[6]}";  esc "A1b a no-op chain past the hop cap refuses" 5
contains "A1b a no-op chain past the hop cap: the refusal says so" "$OUT" "hops"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; verdict qn "**GO** for head \`$JUDGED\`."; mkdir -p "$VDIR/qn/bad.md"
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC READY_STUB_HEAD=$NDOC run 77 "$NDOC";  esc "A1b an unreadable verdict file refuses the carry" 5
rm -rf "$HANDOVER_DIR/.locks"
verdict qn "**NO-GO** for head \`$NDOC\`."
STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC2 READY_STUB_HEAD=$NDOC2 run 77 "$NDOC2"
contains "A1b retry over a left no-op record: ESCALATE auto-go 5" "$OUT" "ESCALATE auto-go 5 "
rgit push -qf origin "$M13:refs/heads/main"
git -C "$ANCHOR" update-ref refs/remotes/origin/main "$M13"
gofresh; verdict qj "**GO** for head \`$U13\`."; noop "$V13" "$U13"
run13 "$V13";  esc "13383 a refactoring with only a carry record at its head" 5
contains "13383 ...and says that no judge ruled on this head" "$OUT" "no judge verdict rules GO for head $V13"
gofresh; verdict qj "**GO** for head \`$U13\`."; noop "$V13" "$U13"; verdict qk "**GO** for head \`$V13\`."
run13 "$V13"
check    "13383 a carry record listed before a judge's GO at the same head: exit 0" "$RC" "0"
contains "13383 a carry record listed before a judge's GO at the same head: the GO is trust-reviewed" "$(cat "$HANDOVER_DIR/.locks/go/77.$V13" 2>/dev/null)" "trust-reviewed=qk"
git -C "$ANCHOR" update-ref refs/remotes/origin/main "$AMAIN"
rgit push -qf origin "$MAINTIP:refs/heads/main" && rgit fetch -q origin '+refs/heads/main:refs/remotes/origin/main'
fi
hrun() { STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$1 READY_STUB_HEAD=$1 run 77 "$1"; }
sent() {
    check "$1: exit 0" "$RC" "0"
    check "$1: GO-SENT" "$OUT" "GO-SENT 77 $2 to N1 bus=#7 qid=$3"
}
drun() { STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$1 READY_STUB_HEAD=$1 run --dry-run 77 "$1"; }
would() {
    check "$1: exit 0" "$RC" "0"
    check "$1: WOULD-GO" "$OUT" "WOULD-GO 77 $2"
}
if _part e; then
RGK="$tmp/rgk"; mkdir -p "$RGK/scripts/handover/chief-kit"
for rgkd in "$HERE/../.."/*; do [ "$(basename "$rgkd")" = handover ] || ln -s "$rgkd" "$RGK/scripts/$(basename "$rgkd")"; done
for rgkf in "$HERE/.."/*; do [ "$(basename "$rgkf")" = chief-kit ] || ln -s "$rgkf" "$RGK/scripts/handover/$(basename "$rgkf")"; done
for rgkf in "$HERE"/*; do case "$(basename "$rgkf")" in ready-go.sh|delta-class.sh) ;; *) ln -s "$rgkf" "$RGK/scripts/handover/chief-kit/$(basename "$rgkf")" ;; esac; done
# shellcheck disable=SC2016  # the wrapper's own $@ stays literal
printf '#!/usr/bin/env bash\nexec bash "%s/delta-class.sh" "$@"\n' "$HERE" > "$RGK/scripts/handover/chief-kit/delta-class.sh"
printf '#!/usr/bin/env bash\nprintf "TRUST: hit scripts/ci/x.sh\\nREFACTOR-PROOF: no\\nREADY-GO PASS\\n"\n' > "$RGK/scripts/handover/chief-kit/ready-go.sh"
check "8478 check 5 alone: the cwd does not hold the head" "$(git -C "$READY_REPO" cat-file -e "$ASIDE^{commit}" 2>/dev/null && echo yes || echo no)" "no"
gofresh; verdict qj "**GO** for head \`$NDOC2\`."
rgk_keep="$SCRIPT"; SCRIPT="$RGK/scripts/handover/chief-kit/auto-go.sh"
drun "$ASIDE"; would "8478 check 5 alone classifies the delta in the anchor checkout (the cwd never holds the head)" "$ASIDE"
SCRIPT="$rgk_keep"
git -C "$SIDE" push -q "$READY_REPO/.git/ready-pass-origin.git" "$ASIDE:refs/pull/77/head"
gofresh; verdict qj "**GO** for head \`$NDOC2\`."
drun "$ASIDE"; would "8478 the delta is classified in the anchor checkout (a head only it holds)" "$ASIDE"
gofresh; verdict qj "**GO** for head \`$NDOC2\`."; verdict qn "**NO-GO** for head \`$ASIB\`."
drun "$ASIDE"; would "8478 the NO-GO order is read in the anchor checkout (a NO-GO beside the judged head)" "$ASIDE"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; verdict qn "**NO-GO** for head \`dead00000000000000000000000000000000beef\`."
hrun "$NDOC"; esc "8478 git rc 128 ordering a NO-GO head" 5
contains "8478 git rc 128: the refusal names the git exit" "$OUT" "git exit 128"
gofresh; verdict qj "**GO** for head \`$NDOC\`."; verdict qn "**NO-GO** for head \`$JUDGED\`."
hrun "$NDOC2"; sent "8478 a NO-GO at an ancestor of the judged head" "$NDOC2" qj
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; noop "$NDOC" "$JUDGED"
hrun "$NDOC"; sent "8478 a GO at the head resting on a no-op record" "$NDOC" qj
check    "8478 a GO at the head resting on a no-op record: audit delta none" "$(q .delta)" "none"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."
noop "$NDOC" "$JUDGED"; noop "$NDOC2" "$NDOC"; noop "${CH[0]}" "$NDOC2"; noop "${CH[1]}" "${CH[0]}"; noop "${CH[2]}" "${CH[1]}"
noop "${CH[3]}" "${CH[2]}"; noop "${CH[4]}" "${CH[3]}"; noop "${CH[5]}" "${CH[4]}"
drun "${CH[5]}"; would "8478 a no-op chain of exactly 8 hops" "${CH[5]}"
gofresh; noop "$NDOC" "$NDOC2"; noop "$NDOC2" "$NDOC"
hrun "$NDOC2"; esc "8478 a cycle of no-op records" 5
contains "8478 a cycle of no-op records: the refusal says so" "$OUT" "cycle"
gofresh; verdict qj "**GO** for head \`$JUDGED\`." 77 a-judge-qj; mkdir -p "$VDIR/qj/delta-noop-$JUDGED.md"
hrun "$NDOC"; esc "8478 an unreadable no-op record" 5
contains "8478 an unreadable no-op record: the refusal names it" "$OUT" "cannot read the delta no-op record"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; verdict qj "**GO** for head \`$J3\`." 77 judge-qj-j3; verdict qn "**NO-GO** for head \`$NDOC\`."
hrun "$J3C"; sent "8478 a NO-GO after one judged head, another judged head carries" "$J3C" qj
gofresh; verdict qj "**GO** for head \`$NDOC\`."; noop "$PSIB" "$NDOC"; noop "$PX" "$PSIB"; verdict qn "**NO-GO** for head \`$PSIB\`."
hrun "$PX"; esc "8478 a NO-GO at a middle hop of the chain" 5
contains "8478 a NO-GO at a middle hop: the refusal names the NO-GO" "$OUT" "holds a NO-GO"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; noop "$NDOC" "$JUDGED"; verdict qn "**NO-GO** for head \`$JUDGED\`."
verdict qj "**GO** for head \`$NDOC\`." 77 judge-qj-ndoc
hrun "$NDOC"; sent "8478 a real GO at the head beside a stale no-op record" "$NDOC" qj
check    "8478 a real GO at the head: audit delta null" "$(q .delta)" "null"
gofresh; noop "$NDOC" "$JUDGED"; noop "$JUDGED" ""
hrun "$NDOC"; esc "8478 a no-op chain whose root holds only a no-op record" 5
contains "8478 a root with no real GO: the refusal says so" "$OUT" "no real"
gofresh; verdict qj "**GO** for head \`$JUDGED\`." 77 judge-qj 0; noop "$NDOC" "$JUDGED"
hrun "$NDOC"; esc "8478 a no-op chain whose root GO is unsigned" 5
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; noop "$NDOC" "$JUDGED"
rc=0; why=$(bash -c '. "$1"; go_trust_verdict "$2" qj "$3" "$4" 77' _ "$HERE/../../lib/go-gate.sh" "$HANDOVER_DIR" "$NDOC" "$AUTO_GO_ANCHOR") || rc=$?
check "carry without checkout context refuses" "$rc" 2
contains "carry without checkout context names missing authority" "$why" "checkout"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; noop "$NDOC" "$JUDGED" 78; noop "$NDOC2" "$NDOC"
hrun "$NDOC2"; esc "carry with an intermediate record for another PR refuses" 5
contains "carry names intermediate scope mismatch" "$OUT" "scope"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; noop "$NDOC" "$JUDGED"; noop "$NDOC2" "$NDOC"
sed '/^mac: /d' "$VDIR/qj/delta-noop-$NDOC.md" > "$tmp/unsigned-hop" && mv "$tmp/unsigned-hop" "$VDIR/qj/delta-noop-$NDOC.md"
hrun "$NDOC2"; esc "carry with an unsigned intermediate record refuses" 5
contains "carry names unauthenticated hop" "$OUT" "mac"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; noop "$HB" "$JUDGED"
drun "$HBN"; would "8717 a no-op head that sorts before the real GO head does not take the carry (dry run)" "$HBN"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; noop "$HB" "$JUDGED"
hrun "$HBN"; sent "8717 a no-op head that sorts before the real GO head does not take the carry (real run)" "$HBN" qj
rawrun; contains "8478 usage shows [--dry-run]" "$OUT" "[--dry-run] <pr-number>"

gofresh; mkdir -p "$HANDOVER_DIR"; printf 'x\n' > "$HANDOVER_DIR/.locks"; run 77 "$SHA"
check    "A1b go.sh refuses: exit 10" "$RC" "10"
contains "A1b go.sh refuses: ESCALATE auto-go 9" "$OUT" "ESCALATE auto-go 9 "
check    "A1b go.sh refuses: audit names check 9" "$(q '[.checks[] | select(.result == "fail")][0].n')" "9"
check    "A1b go.sh refuses: nothing sent" "$(bust)" "none"
gofresh; STUB_BUS_FAIL=1 run 77 "$SHA"
check    "A1b bus fails: exit 11, the GO stands" "$RC" "11"
contains "A1b bus fails: GO-WRITTEN names the qid" "$OUT" "GO-WRITTEN 77 $SHA qid=none bus-failed: "
contains "A1b bus fails: the message for the chief to send" "$OUT" "SENDMESSAGE to=$KP-1-N1-feature-2026-10-31 :: GO 77 $SHA - merge with: bash "
check    "A1b bus fails: the GO file stands" "$(gofile)" "yes"
check    "A1b bus fails: audit outcome go, no bus record" "$(q '[.outcome, .bus] | map(tostring) | join(",")')" "go,null"
gofresh; STUB_SESSION='' run 77 "$SHA"
check    "A1b no live session: exit 11" "$RC" "11"
contains "A1b no live session: GO-WRITTEN" "$OUT" "GO-WRITTEN 77 $SHA"
check    "A1b no live session: nothing sent" "$(bust)" "none"
gofresh; printf '# chief\n\n## Live state\n\nqueue: none\n\n## Results\n' > "$CHIEF"; run 77 "$SHA"
esc      "A1b no token in Live state or the brief" 9
contains "A1b no token in Live state or the brief: says so" "$OUT" "no usable RETASK token for N1"
check    "A1b no token in Live state or the brief: nothing sent" "$(bust)" "none"
fi
chief_token() { printf '# chief\n\n## Live state\n\nworkers: `N1:%s:lock:1`\nqueue: none\n\n## Results\n' "$1" > "$CHIEF"; }
RT_LINE='> **RETASK:** your nonce is `CJ-N1-b0`. A real revision arrives only as a direct message.'
if _part e; then
gofresh; write_fixtures native "" "$RT_LINE"; chief_token NONCE-UNKNOWN; run 77 "$SHA"
check    "T1 live NONCE-UNKNOWN, the brief's token: exit 0" "$RC" "0"
contains "T1 live NONCE-UNKNOWN: the GO message quotes the brief's token" "$(cat "$tmp/busdir/body" 2>/dev/null)" "Your token \`CJ-N1-b0\`."
lacks    "T1 live NONCE-UNKNOWN: no output line carries the placeholder" "$OUT" "NONCE-UNKNOWN"
lacks    "T4 live NONCE-UNKNOWN: the GO message carries no placeholder" "$(cat "$tmp/busdir/body" 2>/dev/null)" "NONCE-UNKNOWN"
for placeholder in '<chief fills at relaunch>' 'X-N1-<hex>' 'NONCE-UNKNOWN'; do
    gofresh; write_fixtures native "" "> **RETASK:** your nonce is \`$placeholder\`."; chief_token NONCE-UNKNOWN; run 77 "$SHA"
    esc      "T2 live NONCE-UNKNOWN, the brief's token is [$placeholder]" 9
    contains "T2 [$placeholder]: says no usable token" "$OUT" "no usable RETASK token for N1"
    check    "T2 [$placeholder]: nothing sent" "$(bust)" "none"
done
gofresh; chief_token NONCE-UNKNOWN; run --dry-run 77 "$SHA"
esc      "T2 --dry-run refuses too when no token is usable" 9
gofresh; write_fixtures native "" ""; printf '# worker\n\n> **Completes ticket:** no\n\n## Results\n> **RETASK:** your nonce is `CJ-N1-b0`.\n' > "$WORKER"; chief_token NONCE-UNKNOWN; run 77 "$SHA"
esc      "T3 a token only below ## Results counts as none" 9

fi
if _part c || _part d; then
FK="$tmp/fk"; mkdir -p "$FK/scripts/handover/chief-kit"
ln -s "$HERE/../../../marketplace" "$FK/marketplace"
for fkd in "$HERE/../.."/*; do [ "$(basename "$fkd")" = handover ] || ln -s "$fkd" "$FK/scripts/$(basename "$fkd")"; done
for fkf in "$HERE/.."/*; do [ "$(basename "$fkf")" = chief-kit ] || ln -s "$fkf" "$FK/scripts/handover/$(basename "$fkf")"; done
for fkf in "$HERE"/*; do [ "$(basename "$fkf")" = go.sh ] || ln -s "$fkf" "$FK/scripts/handover/chief-kit/$(basename "$fkf")"; done
# shellcheck disable=SC2016  # the stub's own $@ and $? must stay literal
printf '#!/usr/bin/env bash\nbash "%s/go.sh" "$@"; rc=$?; echo "go: trailing note"; exit $rc\n' "$HERE" > "$FK/scripts/handover/chief-kit/go.sh"
gofresh
OUT=$(bash "$FK/scripts/handover/chief-kit/auto-go.sh" --doc "$CHIEF" --fleet "$FLEET" --worker N1 77 "$SHA" 2>&1); RC=$?
check    "A1b go.sh exit 0, GO path not last: exit 10" "$RC" "10"
contains "A1b go.sh exit 0, GO path not last: ESCALATE auto-go 9" "$OUT" "ESCALATE auto-go 9 "
contains "A1b go.sh exit 0, GO path not last: names where a GO file may stand" "$OUT" ".locks/go/77.$SHA"
check    "A1b go.sh exit 0, GO path not last: the GO file stands" "$(gofile)" "yes"
contains "A1b go.sh exit 0, GO path not last: the audit row records the path" "$(q '.go_file')" ".locks/go/77.$SHA"

for p6rc in 12 4; do
    rm -f "$tmp/p6-argv.log"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\necho "go: refusing stub exit %s" >&2\nexit %s\n' "$tmp/p6-argv.log" "$p6rc" "$p6rc" > "$FK/scripts/handover/chief-kit/go.sh"
    gofresh
    OUT=$(bash "$FK/scripts/handover/chief-kit/auto-go.sh" --doc "$CHIEF" --fleet "$FLEET" --worker N1 77 "$SHA" 2>&1); RC=$?
    check    "P6 go.sh exit $p6rc: auto-go exit 10" "$RC" "10"
    case "$p6rc" in
        12) contains "P6 go.sh exit 12: ESCALATE auto-go 7" "$OUT" "ESCALATE auto-go 7 "
            contains "P6 go.sh exit 12: the escalation carries the refusal" "$OUT" "refusing stub exit 12"
            check    "P6 go.sh exit 12: the audit row names check 7 as the failed one" "$(q '[.checks[] | select(.result == "fail") | .n] | join(",")')" "7" ;;
        *)  contains "P6 go.sh exit $p6rc: still ESCALATE auto-go 9 (control)" "$OUT" "ESCALATE auto-go 9 " ;;
    esac
    lacks    "P6 go.sh exit $p6rc: auto-go never passes --pred-override" "$(cat "$tmp/p6-argv.log" 2>/dev/null)" "--pred-override"
    contains "P6 go.sh exit $p6rc: auto-go passes --no-deliver" "$(cat "$tmp/p6-argv.log" 2>/dev/null)" "--no-deliver"
done

gofresh; mkdir -p "$(dirname "$AUDIT")"; printf 'keep\n' > "$tmp/victim.jsonl"; ln -s "$tmp/victim.jsonl" "$AUDIT"
run --dry-run 77 "$SHA"
check    "A1b symlinked audit target (dry-run): exit 1" "$RC" "1"
check    "A1b symlinked audit target: the target is untouched" "$(cat "$tmp/victim.jsonl")" "keep"
lacks    "A1b symlinked audit target: no answer given" "$OUT" "WOULD-GO"
run 77 "$SHA"
check    "A1b symlinked audit target (real run): exit 1" "$RC" "1"
dry_nothing "A1b symlinked audit target (real run)"
rm -f "$AUDIT" "$tmp/victim.jsonl"; ln -s "$tmp/no-such-victim.jsonl" "$AUDIT"; run --dry-run 77 "$SHA"
check    "A1b dangling symlink as audit target: exit 1" "$RC" "1"
check    "A1b dangling symlink as audit target: the target is not created" "$([ -e "$tmp/no-such-victim.jsonl" ] && echo yes || echo no)" "no"
rm -f "$AUDIT"; mkdir -p "$AUDIT"; run --dry-run 77 "$SHA"
check    "A1b directory as audit target: exit 1" "$RC" "1"
rmdir "$AUDIT"

AG="$HERE/auto-go.sh"
check    "A1b auto-go.sh calls the chokepoint seam guard with its registry key" "$(grep -cx 'chokepoint_seam_guard scripts/handover/chief-kit/auto-go.sh || exit 96' "$AG")" "1"
check    "A1b auto-go.sh hands a relative entry off to the anchor" "$(grep -cE '^\. .*anchor-handoff\.sh' "$AG")" "1"
check    "A1b the registry names every seam auto-go.sh reads" "$(jq -r '."scripts/handover/chief-kit/auto-go.sh".seam_env_vars // [] | sort | join(",")' "$HERE/../../chokepoints.json")" "AUTO_GO_ANCHOR,AUTO_GO_BUS,AUTO_GO_CENSUS,GH_CMD,JIRA_CMD"

reset
TTREAD=ghp_READTOKEN0123456789
mkdir -p "$tmp/ttroot" "$tmp/emptyroot" "$tmp/tt" "$tmp/himmelcfg"
printf 'himmel_github_token_vm2=%s\n' "$TTREAD" > "$tmp/ttroot/.env"
: > "$tmp/emptyroot/.env"
ln -s "$HERE/fixtures/gh-two-token-stub.sh" "$tmp/tt/gh"
# shellcheck disable=SC2016  # the delegate's own ${PATH#...} and "$@" must stay literal
printf '#!/usr/bin/env bash\nPATH="${PATH#%s:}" exec "%s/bin/gh" "$@"\n' "$tmp/tt" "$tmp" > "$tmp/ttdelegate"
chmod +x "$tmp/ttdelegate"
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY
TTLOG="$tmp/tt.log"
fi
ttn() { grep -c -E -- "$1" "$TTLOG"; }
ttseen() { [ "$(ttn "$1")" -ge 1 ] && echo yes || echo no; }
ttrun() {
    local root="$1" ttnow tttok ttbucket; shift
    : > "$TTLOG"
    rm -rf "$tmp/ttquota"; mkdir -p "$tmp/ttquota"
    ttnow=$(date +%s)
    for tttok in main read; do
        for ttbucket in graphql core; do
            printf '%s\t%s\t5000\t5000\t%s\t%s\tok\n' "$tttok" "$ttbucket" "$((ttnow + 3600))" "$ttnow"
        done
    done > "$tmp/ttquota/quota.tsv"
    OUT=$(env "$@" GH_READ_ENV_ROOT="$root" HIMMEL_QUOTA_DIR="$tmp/ttquota" HIMMEL_SECRETS_KEYRING=off HIMMEL_CONFIG_DIR="$tmp/himmelcfg" PATH="$tmp/tt:$PATH" \
        GH_STUB_DELEGATE="$tmp/ttdelegate" GH_STUB_READ_TOKEN="$TTREAD" GHLOG="$TTLOG" \
        bash "${AG_SCRIPT:-$SCRIPT}" --doc "$CHIEF" --fleet "$FLEET" --worker N1 --dry-run 77 "$SHA" 2>&1); RC=$?
}
tt_main_reads_besides_the_crd_branch_read() { grep '^tok=main ' "$TTLOG" | grep -vc -e 'argv=pr view 77 --json headRefName -q .headRefName' -e 'argv=api repos/{owner}/{repo}/branches/main/protection/required_status_checks'; }
if _part c; then
ttrun "$tmp/ttroot" GH_STUB_MAINFAIL=rate GH_STUB_MAINFAIL_BUCKET=core
check    "8691 main REST core spent: exit 0" "$RC" "0"
check    "8691 main REST core spent: exactly WOULD-GO <pr> <head>" "$OUT" "WOULD-GO 77 $SHA"
check    "8691 main REST core spent: no read rides the main token but cr-disposition's branch read, its ready-go child's reads included" "$(tt_main_reads_besides_the_crd_branch_read)" "0"
check    "8691 main REST core spent: the repo name read logs tok=read" "$(ttseen '^tok=read argv=repo view --json nameWithOwner')" "yes"
check    "8691 main REST core spent: the PR state read logs tok=read" "$(ttseen '^tok=read argv=pr view 77 -R o/r --json state,headRefOid,baseRefName')" "yes"
check    "10828 the default-branch read names the repo and logs tok=read" "$(ttseen '^tok=read argv=repo view o/r --json defaultBranchRef')" "yes"
check    "8691 main REST core spent: the title read logs tok=read" "$(ttseen '^tok=read argv=pr view 77 -R o/r --json title')" "yes"
check    "8691 main REST core spent: the file listing read logs tok=read" "$(ttseen '^tok=read argv=api repos/o/r/pulls/77/files')" "yes"
check    "8691 main REST core spent: the commit list read logs tok=read" "$(ttseen '^tok=read argv=api repos/o/r/pulls/77/commits')" "yes"
ttrun "$tmp/ttroot" GH_STUB_MAINFAIL=rate
check    "8691 main spent in every bucket, read token alive: exit 0" "$RC" "0"
check    "8691 main spent in every bucket, read token alive: exactly WOULD-GO <pr> <head>" "$OUT" "WOULD-GO 77 $SHA"
check    "8691 main spent in every bucket: the classic-protection read is the one main call, once" "$(grep -cF 'tok=main argv=api repos/{owner}/{repo}/branches/main/protection/required_status_checks' "$TTLOG")" "1"
check    "8691 main spent in every bucket: cr-disposition's branch read logs tok=read" "$(ttseen '^tok=read argv=pr view 77 --json headRefName -q .headRefName')" "yes"
check    "8691 main spent in every bucket: no read rides the main token" "$(grep '^tok=main ' "$TTLOG" | grep -vc 'argv=api repos/{owner}/{repo}/branches/main/protection/required_status_checks')" "0"
ttrun "$tmp/emptyroot"
check    "8691 control, no read token: exit 0" "$RC" "0"
check    "8691 control, no read token: exactly WOULD-GO <pr> <head>" "$OUT" "WOULD-GO 77 $SHA"
check    "8691 control, no read token: no call logs tok=read" "$(ttn '^tok=read ')" "0"
check    "8691 control, no read token: the commit list read logs tok=main" "$(ttseen '^tok=main argv=api repos/o/r/pulls/77/commits')" "yes"

ttrun "$tmp/ttroot" GH_READ_QUIET=1 GH_READ_OFF=1 GH_READ_NO_MAIN_FALLBACK=1
check    "8691 GH_READ_QUIET, GH_READ_OFF and GH_READ_NO_MAIN_FALLBACK inherited: exit 0, not 96" "$RC" "0"
check    "8691 GH_READ_* inherited: exactly WOULD-GO <pr> <head>" "$OUT" "WOULD-GO 77 $SHA"
check    "8691 GH_READ_* inherited: the reads still ride the read token" "$(ttseen '^tok=read argv=api repos/o/r/pulls/77/commits')" "yes"
CA="$tmp/ctlag"; mkdir -p "$CA/scripts/handover/chief-kit"
for cad in "$HERE/../.."/*; do [ "$(basename "$cad")" = handover ] || ln -s "$cad" "$CA/scripts/$(basename "$cad")"; done
for caf in "$HERE/.."/*; do [ "$(basename "$caf")" = chief-kit ] || ln -s "$caf" "$CA/scripts/handover/$(basename "$caf")"; done
for caf in "$HERE"/*; do [ "$(basename "$caf")" = auto-go.sh ] || ln -s "$caf" "$CA/scripts/handover/chief-kit/$(basename "$caf")"; done
grep -v '^unset _GHR_LOAD_DOTENV ' "$SCRIPT" > "$CA/scripts/handover/chief-kit/auto-go.sh"
AG_SCRIPT="$CA/scripts/handover/chief-kit/auto-go.sh" ttrun "$tmp/ttroot" GH_READ_OFF=1
check    "8691 control without the unset line: GH_READ_OFF fails the reads (not WOULD-GO)" "$([ "$OUT" = "WOULD-GO 77 $SHA" ] && echo would-go || echo refused)" "refused"
check    "8691 control without the unset line: the refusal is ESCALATE auto-go 3 (ready-go failed)" "$(printf '%s' "$OUT" | grep -c 'ESCALATE auto-go [0-9]')" "1"
unset AG_SCRIPT
reset

fi
orun() { STUB_PR_HEAD=$1 READY_STUB_HEAD=$1 run "${@:2}" 77 "$1"; }
AROOT=$(git -C "$ANCHOR" rev-list --max-parents=0 HEAD)
MISS=$(printf 'deadbeef%.0s' 1 2 3 4 5)
vat() {
    local vf="$VDIR/$1/judge-$1.md" vmac
    mkdir -p "$VDIR/$1"
    printf '# VERDICT %s - judge\nwritten-at: %s\n\n## Reason (scope asked)\n\nq\n\n## Verdict\n\n%s\n\npr: %s\nmodel: claude-opus-5-6\neffort: high\n\nreason\n\n## Evidence checked\n\ne\n%s\n' "$1" "$3" "$2" "${4:-77}" "${5:-}" > "$vf"
    # read-sink-ok: $vf is a verdict file this test just wrote under its own temp dir
    vmac="$(bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$HERE/../../lib/go-gate.sh" "$VSCOPE" "$1" "judge-$1" < "$vf")" || { echo "FAIL: cannot sign $vf" >&2; return 1; }
    printf 'mac: %s\n' "$vmac" >> "$vf"
}
if _part c; then
gofresh; verdict qn "**NO-GO** for head \`$JUDGED\`."
orun "$NDOC"
esc      "11022 an earlier NO-GO, a new head, no new verdict" 5
contains "11022 the refusal names the NO-GO qid" "$OUT" "verdict qn ruled NO-GO"
contains "11022 the refusal names the head the NO-GO was ruled at" "$OUT" "${JUDGED:0:8}"
gofresh; verdict qn "**NO-GO** for head \`$NDOC\`."
orun "$NDOC"
esc      "11022 a NO-GO at the current head" 5
contains "11022 a NO-GO at the current head: the refusal names the qid" "$OUT" "qn"
gofresh; verdict qn "**NO-GO** for head \`$JUDGED\`."; verdict qg "**GO** for head \`$NDOC\`."
rgit push -qf origin "$JUDGED^:refs/heads/main" && rgit fetch -q origin '+refs/heads/main:refs/remotes/origin/main'
orun "$JUDGED"
esc      "11022 a force-push back to the NO-GO head" 5
rgit push -qf origin "$MAINTIP:refs/heads/main" && rgit fetch -q origin '+refs/heads/main:refs/remotes/origin/main'
gofresh; verdict qn "**NO-GO** for head \`$JUDGED\`."; verdict qg "**GO** for head \`$NDOC\`."
orun "$PSIB"
esc      "11022 a head that descends the NO-GO head but not the GO head" 5
contains "11022 a head off the GO line: the refusal names the qid" "$OUT" "verdict qn ruled NO-GO"
gofresh; verdict qn "no verdict line here"
orun "$NDOC"
esc      "11022 an unparsed verdict of the PR refuses an ordinary PR" 5
gofresh; mkdir -p "$VDIR/ql"
# shellcheck disable=SC2016  # the backticks are literal text in the verdict file
printf '# VERDICT ql - judge\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\nreason\n' "$NDOC" > "$VDIR/ql/judge-ql.md"
orun "$NDOC"
esc      "11022 a legacy NO-GO at the head with no pr: line" 5
contains "11022 a legacy NO-GO: the refusal names the qid" "$OUT" "verdict ql refuses"
gofresh; verdict qn "**NO-GO** for head \`$JUDGED\`." 78
orun "$NDOC"
sent     "11022 a NO-GO of another PR: the ordinary GO" "$NDOC" none
gofresh; verdict qn "**NO-GO** for head \`$JUDGED\`."; verdict qg "**GO** for head \`$NDOC\`."
orun "$NDOC2"
sent     "11022 a later real GO clears the NO-GO, a newer head has no verdict" "$NDOC2" none
lacks    "11022 cleared: a plain GO carries no trust-reviewed line" "$(cat "$HANDOVER_DIR/.locks/go/77.$NDOC2" 2>/dev/null)" "trust-reviewed="
gofresh; verdict qn "**NO-GO** for head \`$JUDGED\`."; verdict qg "**GO** for head \`$NDOC\`." 77 judge-qg 0
orun "$NDOC2"
esc      "11022 an unsigned GO does not clear a NO-GO" 5
contains "11022 an unsigned GO does not clear a NO-GO: the refusal names the NO-GO" "$OUT" "verdict qn ruled NO-GO"
gofresh; verdict qn "**NO-GO** for head \`$JUDGED\`."; vat qg "**GO** for head \`$NDOC\`." 2026-11-24T10:00:00Z 78 "pr: 77"
orun "$NDOC2"
esc      "11022 a GO naming another PR that quotes pr: 77 does not clear a NO-GO" 5
contains "11022 a GO naming another PR does not clear a NO-GO: the refusal names the NO-GO" "$OUT" "verdict qn ruled NO-GO"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; verdict qn "**NO-GO** for head \`$NDOC\`."
noop "$NDOC2" "$JUDGED"
orun "$NDOC2"
esc      "11022 a no-op GO does not clear a NO-GO between the judged head and its own" 5
gofresh; verdict qn "**NO-GO** for head \`$MISS\`."
orun "$NDOC"
esc      "11022 a NO-GO on a missing commit, no GO" 5
contains "11022 a NO-GO on a missing commit: the refusal names the qid" "$OUT" "verdict qn ruled NO-GO"
gofresh; verdict qn "**NO-GO** for head \`$MISS\`."; verdict qg "**GO** for head \`$NDOC\`."
orun "$NDOC" --dry-run
would    "11022 a NO-GO on a missing commit and a real GO at the head" "$NDOC"
check    "11022 a NO-GO on a missing commit and a real GO at the head: audit qid" "$(q .qid)" "qg"
gofresh; verdict qn "**NO-GO** for head \`$PSIB\`."; verdict qg "**GO** for head \`$NDOC\`."
orun "$NDOC"
sent     "11022 a standing NO-GO and a GO at the head" "$NDOC" qg
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; verdict qn "**NO-GO** for head \`$NDOC\`."
orun "$NDOC2"
esc      "11022 a NO-GO after the judged head refuses" 5
contains "11022 a NO-GO after the judged head: the refusal names the qid" "$OUT" "verdict qn ruled NO-GO"
contains "11022 a NO-GO after the judged head: the refusal names its head" "$OUT" "${NDOC:0:8}"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; verdict qn "**NO-GO** for head \`$AROOT\`."
orun "$NDOC" --dry-run
would    "11022 a standing NO-GO off the judged line, a GO that carries" "$NDOC"
check    "11022 the carry: audit qid" "$(q .qid)" "qj"
check    "11022 the carry: audit delta none" "$(q .delta)" "none"
gofresh; verdict q1 "**NO-GO** for head \`$PSIB\`."; verdict q2 "**NO-GO** for head \`$PX\`."
orun "$NDOC"
esc      "11022 two standing NO-GOs" 5
contains "11022 two standing NO-GOs: the refusal names the newest" "$OUT" "verdict q2 ruled NO-GO"
lacks    "11022 two standing NO-GOs: not the older" "$OUT" "verdict q1 ruled NO-GO"
gofresh; verdict q1 "**NO-GO** for head \`$JUDGED\`."; verdict qg "**GO** for head \`$NDOC\`."; verdict q2 "**NO-GO** for head \`$ASIB\`."
orun "$NDOC2"
esc      "11022 one NO-GO cleared and one standing" 5
contains "11022 one cleared and one standing: the refusal names the standing one" "$OUT" "verdict q2 ruled NO-GO"
lacks    "11022 one cleared and one standing: not the cleared one" "$OUT" "verdict q1 ruled NO-GO"
gofresh; vat qa "**NO-GO** for head \`$JUDGED\`." 2026-11-24T10:00:00Z; vat qb "**GO** for head \`$JUDGED\`." 2026-11-24T11:00:00Z
orun "$NDOC"
esc      "11022 a same-head re-judge: a later GO that names nothing does not carry" 5
gofresh; hverdict qa "**NO-GO** for head \`$JUDGED\`." 2026-11-24T10:00:00Z "nogo-cause: ci"
hverdict qb "**GO** for head \`$JUDGED\`." 2026-11-24T11:00:00Z "supersedes: qa/judge-qa:$(bash -c '. "$1"; _go_sha256 < "$2"' _ "$HERE/../../lib/go-gate.sh" "$VDIR/qa/judge-qa.md")"
orun "$NDOC"
sent     "11022 a same-head re-judge: the later GO naming the ci NO-GO carries" "$NDOC" qb
gofresh; vat qa "**NO-GO** for head \`$JUDGED\`." 2026-11-24T12:00:00Z; vat qb "**GO** for head \`$JUDGED\`." 2026-11-24T11:00:00Z
orun "$NDOC"
esc      "11022 a same-head re-judge: a NO-GO written after the GO refuses" 5
fi
if _part d || _part g; then
REALTREE="$(cd "$HERE/../../.." && pwd)"; AGT="$tmp/agtree"
mkdir -p "$AGT/scripts/handover/chief-kit"
ln -s "$REALTREE/marketplace" "$AGT/marketplace"
for e in "$REALTREE"/scripts/*; do [ "${e##*/}" = handover ] || ln -s "$e" "$AGT/scripts/${e##*/}"; done
for e in "$REALTREE"/scripts/handover/*; do [ "${e##*/}" = chief-kit ] || ln -s "$e" "$AGT/scripts/handover/${e##*/}"; done
for e in "$REALTREE"/scripts/handover/chief-kit/*; do [ "${e##*/}" = go.sh ] || ln -s "$e" "$AGT/scripts/handover/chief-kit/${e##*/}"; done
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\nbash "%s" "$@"\nrc=$?\n[ -z "${STUB_GOLAND_FROM:-}" ] || { mkdir -p "$STUB_GOLAND_TO" && cp -R "$STUB_GOLAND_FROM"/. "$STUB_GOLAND_TO"/; } || exit 1\nexit "$rc"\n' "$tmp/ag-argv.log" "$REALTREE/scripts/handover/chief-kit/go.sh" > "$AGT/scripts/handover/chief-kit/go.sh"
fi
if _part d; then
gofresh

verdict qlate "**NO-GO** for head \`$SHA\`."
rm -rf "$tmp/late"; mv "$VDIR/qlate" "$tmp/late"
STUB_LAND_FROM="$tmp/late" STUB_LAND_TO="$VDIR/qlate" run 77 "$SHA"
esc      "11770 a NO-GO landing after check 5" 5
contains "11770 a late NO-GO: the refusal names it" "$OUT" "verdict qlate ruled NO-GO"
check    "11770 a late NO-GO: nothing sent on the bus" "$(bust)" "none"
gofresh

check "AG1 the wrapper parses" "$(bash -n "$AGT/scripts/handover/chief-kit/go.sh" && echo ok)" "ok"
gofresh; rm -f "$tmp/ag-argv.log"
OUT=$(bash "$AGT/scripts/handover/chief-kit/auto-go.sh" --doc "$CHIEF" --fleet "$FLEET" --worker N1 77 "$SHA" 2>&1); RC=$?
check    "AG1 the GO act: exit 0" "$RC" "0"
contains "AG1 go.sh runs with --no-deliver" "$(cat "$tmp/ag-argv.log" 2>/dev/null)" "--no-deliver"

gofresh; write_fixtures native "" "- 10:00 READY 77 $SHA GREEN"
mkdir -p "$HANDOVER_DIR/u/$VBUCKET"; cp "$CHIEF" "$HANDOVER_DIR/u/$VBUCKET/chief-ag.md"; cp "$FLEET" "$HANDOVER_DIR/u/$VBUCKET/chief-ag.fleet.json"
: > "$tmp/busdir/sends"
OUT=$(HIMMEL_BUS_NAME=chief-ag GO_DELIVER_BUS="$tmp/bus" GO_DELIVER_CENSUS="$tmp/census" bash "$SCRIPT" --doc "$CHIEF" --fleet "$FLEET" --worker N1 77 "$SHA" 2>&1); RC=$?
check "AG1c the real go.sh behind auto-go: GO-SENT" "$OUT" "GO-SENT 77 $SHA to N1 bus=#7 qid=none"
check "AG1c exactly one bus record" "$(wc -l < "$tmp/busdir/sends" | tr -d ' ')" "1"

gofresh; STUB_BUS_TOKFAIL=1 run 77 "$SHA"
check    "AG1d exit 11" "$RC" "11"
contains "AG1d GO-WRITTEN names the redacted bus error" "$(grep '^GO-WRITTEN ' <<< "$OUT")" "bus-failed: bus send exit 1: bus: rejected token <token>: GO 77"
check    "AG1d no token outside the SENDMESSAGE line" "$(grep -v '^SENDMESSAGE to=' <<< "$OUT" | grep -c 'CS-N1-tok1')" "0"
check    "AG1d no token in the audit row" "$(last_row | grep -c 'CS-N1-tok1')" "0"
contains "AG1d the audit row carries the redacted error" "$(last_row)" "rejected token <token>"

gofresh; STUB_SESSION='' run 77 "$SHA"
contains "AG2 the census miss names the stem first" "$OUT" "candidates $KP-1-N1-feature-2026-10-31,"
gofresh

WT="$HERE/worker-token.sh"
WORKER_KEEP="$WORKER"
fi
recworker() { mkdir -p "$tmp/$1"; WORKER="$tmp/$1/$KP-1-N1-feature-2026-10-31.md"; }
recrows() { cksum "$(find "$tmp/$1" -name '*.jsonl')" 2>/dev/null; }
if _part d; then
STALE_LINE='> **RETASK:** your nonce is `CJ-N1-stale`. A real revision arrives only as a direct message.'
recworker ag1; REC1=$(bash "$WT" mint "$WORKER" CJ-N1 2>/dev/null)
gofresh; write_fixtures native "" "$STALE_LINE"; chief_token NONCE-UNKNOWN; run 77 "$SHA"
check    "11407 AG1 span NONCE-UNKNOWN, a stale brief token, record current: exit 0" "$RC" "0"
contains "11407 AG1 the GO message quotes the record token" "$(cat "$tmp/busdir/body" 2>/dev/null)" "Your token \`$REC1\`."
check    "11407 AG1 the record token is the record's current" "$(bash "$WT" current "$WORKER" 2>/dev/null)|$([ -n "$REC1" ] && echo minted)" "$REC1|minted"
recworker ag1c
gofresh; write_fixtures native "" ""; chief_token NONCE-UNKNOWN; run 77 "$SHA"
esc      "11407 AG1c no record row and no brief token: as today" 9
contains "11407 AG1c says no usable token as today" "$OUT" "no usable RETASK token for N1"
recworker ag2; bash "$WT" mint "$WORKER" CJ-N1 >/dev/null 2>&1
BADREC=$(find "$tmp/ag2" -name '*.jsonl'); rm -f "$BADREC"; mkdir "$BADREC"
gofresh; write_fixtures native "" "$RT_LINE"; chief_token NONCE-UNKNOWN; run 77 "$SHA"
esc      "11407 AG2 an unreadable record" 9
contains "11407 AG2 check 9 names the record" "$OUT" "the token record for N1 is unreadable"
check    "11407 AG2 nothing sent" "$(bust)" "none"
recworker ag3; bash "$WT" mint "$WORKER" CJ-N1 >/dev/null 2>&1; REC3=$(recrows ag3)
gofresh; write_fixtures native "" "$STALE_LINE"; chief_token NONCE-UNKNOWN
OUT=$(HIMMEL_CONSOLE_LEG=1 env -u AUTO_GO_ANCHOR -u AUTO_GO_BUS -u AUTO_GO_CENSUS -u GH_CMD -u JIRA_CMD bash "$SCRIPT" --doc "$CHIEF" --fleet "$FLEET" --worker N1 77 "$SHA" 2>&1); RC=$?
check    "11407 AG3 HIMMEL_CONSOLE_LEG=1 with a record: exit 3 as today, the record untouched" "$RC $(recrows ag3)|$([ -n "$REC3" ] && echo minted)" "3 $REC3|minted"
WORKER="$WORKER_KEEP"
gofresh
SPY="$tmp/spy"; mkdir -p "$SPY/scripts/handover/chief-kit"
ln -s "$HERE/../../../marketplace" "$SPY/marketplace"
for fkd in "$HERE/../.."/*; do [ "$(basename "$fkd")" = handover ] || ln -s "$fkd" "$SPY/scripts/$(basename "$fkd")"; done
for fkf in "$HERE/.."/*; do [ "$(basename "$fkf")" = chief-kit ] || ln -s "$fkf" "$SPY/scripts/handover/$(basename "$fkf")"; done
for fkf in "$HERE"/*; do [ "$(basename "$fkf")" = go-deliver.sh ] || ln -s "$fkf" "$SPY/scripts/handover/chief-kit/$(basename "$fkf")"; done
printf '. %q || return 1\ngd_worker_token() { printf "%%s\\n" "${4:-<none>}" >> %q; return 1; }\n' "$HERE/go-deliver.sh" "$tmp/spy-root.log" > "$SPY/scripts/handover/chief-kit/go-deliver.sh"
OUT=$(bash "$SPY/scripts/handover/chief-kit/auto-go.sh" --doc "$CHIEF" --fleet "$FLEET" --worker N1 --dry-run 77 "$SHA" 2>&1); RC=$?
EXPROOT=$( . "$HERE/../../lib/handover-path.sh" && . "$HERE/../../lib/go-gate.sh" && go_resolve_root "$ANCHOR" )
check    "11407 AG4 auto-go.sh hands gd_worker_token its own resolved GO root" "$(sort -u "$tmp/spy-root.log" 2>/dev/null)|$([ -n "$EXPROOT" ] && echo resolved)" "$EXPROOT|resolved"
gofresh

fi
ag5_mac() {
    bash -c '. "$1"; go_msg_mac "$2" "$3"' _ "$HERE/../../lib/go-gate.sh" "$@"
}
v1row5() {
    local k; k="$(ag5_mac himmel-retask-keyid-v1 -)" || return 1
    jq -cn --arg s "${WORKER##*/}" --arg k "${k:0:8}" \
        '{v:1,stem:($s|rtrimstr(".md")),gen:1,event:"mint",kind:"dispatch",prefix:"CJ-N1",to:"-",keyid:$k}'
}
if _part d; then
mkdir -p "$tmp/ag5-unrelated"
for mint5 in other unset legacy; do
    mkdir -p "$HANDOVER_DIR/u/ag5-$mint5"
    WORKER="$HANDOVER_DIR/u/ag5-$mint5/${KP}-1-N1-feature-2026-10-31.md"
    if [ "$mint5" = unset ]; then REC5="$(env -u HANDOVER_DIR bash "$WT" mint "$WORKER" CJ-N1 2>/dev/null)"
    else REC5="$(HANDOVER_DIR="$tmp/ag5-unrelated" bash "$WT" mint "$WORKER" CJ-N1 2>/dev/null)"; fi
    gofresh; write_fixtures native "" "$STALE_LINE"; chief_token NONCE-UNKNOWN
    if [ "$mint5" = legacy ]; then
        v1row5 > "$(find "${WORKER%/*}" -name '*.jsonl')"
        stem5="${WORKER##*/}"; stem5="${stem5%.md}"
        h5="$(ag5_mac himmel-retask-v1 "u/ag5-legacy/$stem5|1")"; held5="CJ-N1-${h5:0:8}"
        # shellcheck disable=SC2016
        printf '# worker\n\n> **Completes ticket:** no\n> **RETASK:** your nonce is `%s`.\n\n## Results\n' "$held5" > "$WORKER"
        relay5="$(HANDOVER_DIR="$tmp/ag5-unrelated" HIMMEL_BUS_NAME='' RELAY_BATCH_CENSUS="$tmp/census" bash "$HERE/relay-batch.sh" "$CHIEF" --successor AG5-successor --fresh N1 2>&1)"
        check "AG5: the relay already recorded its pending rotation" "$(bash "$WT" gen "$WORKER" 2>/dev/null)" "current=1 pending=2:AG5-successor state=ok"
        REC5="$(HANDOVER_DIR="$tmp/ag5-unrelated" bash "$WT" rotate "$WORKER" --to AG5-successor 2>/dev/null)"
        contains "AG5: legacy relay quotes held token" "$relay5" "$held5"
        contains "AG5: legacy relay offers fresh token" "$relay5" "$REC5"
        printf -- '- 10:05 SUCCESSION accepted: AG5-successor replaces X\n' >> "$WORKER"
    fi
    run 77 "$SHA"
    check "AG5: $mint5 GO succeeds" "$RC" 0
    check "AG5: $mint5 has a nonempty minted token" "$([ -n "$REC5" ] && echo yes)" yes
    contains "AG5: $mint5 GO quotes the held token across roots" "$(cat "$tmp/busdir/body" 2>/dev/null)" "Your token \`$REC5\`."
done
WORKER="$WORKER_KEEP"

fi
pending() {
    local d="${4:-$HANDOVER_DIR/u/$VBUCKET/judge-pending}" pr="${PENDING_PR:-77}"
    mkdir -p "$d"
    printf 'qid: %s\npr: %s\nhead: %s\ndispatched-at: %s\ndispatched-epoch: %s\nspec: %s\n' \
        "$1" "$pr" "$2" "$(date -u -d "@$3" +%Y-%m-%dT%H:%M:%SZ)" "$3" "$tmp/spec-$1.json" > "$d/$pr.$2.$1"
}
if _part f || _part g; then
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY
PNOW=$(date +%s)
PDIR="$HANDOVER_DIR/u/$VBUCKET/judge-pending"
fi
if _part f; then
gofresh; pending qp "$SHA" "$((PNOW - 60))"; run 77 "$SHA"
esc      "11785-R1 an open marker at the head, no verdict" 5
contains "11785-R1 the refusal is judge-pending" "$OUT" "ESCALATE auto-go 5 judge-pending: judge qp was dispatched for head ${SHA:0:8}"
check    "11785-R1 nothing sent on the bus" "$(bust)" "none"
fi
PAT() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
if _part f; then
gofresh; pending qp "$SHA" "$((PNOW - 120))"; vat qp "**GO** for head \`$SHA\`." "$(PAT "$((PNOW - 60))")"; run 77 "$SHA"
sent     "11785-R2 a GO of the qid at the head, written after the dispatch, answers the marker" "$SHA" none
gofresh; pending qp "$SHA" "$((PNOW - 120))"; vat qp "**NO-GO** for head \`$SHA\`." "$(PAT "$((PNOW - 60))")"; run 77 "$SHA"
esc      "11785-R3 a NO-GO of the qid at the head answers the marker" 5
contains "11785-R3 the refusal names the NO-GO" "$OUT" "NO-GO"
contains "11785-R3 the refusal names the qid" "$OUT" "qp"
lacks    "11785-R3 the refusal is not judge-pending" "$OUT" "judge-pending"
gofresh; pending qp "$MISS" "$((PNOW - 60))"; run 77 "$SHA"
esc      "11785-R4 a marker at another head of the PR holds this head" 5
contains "11785-R4 the refusal names the marker head" "$OUT" "judge-pending: judge qp was dispatched for head ${MISS:0:8}"
gofresh; pending qp "$SHA" "$((PNOW - 60))"; vat qp "**GO** for head \`$SHA\`." "$(PAT "$((PNOW - 120))")"; run 77 "$SHA"
esc      "11785-R5 a GO written before the dispatch (a re-dispatch) does not answer" 5
contains "11785-R5 the refusal is judge-pending" "$OUT" "ESCALATE auto-go 5 judge-pending: judge qp"
gofresh; rm -rf "$tmp/land"; pending qp "$SHA" "$((PNOW - 60))" "$tmp/land"
STUB_LAND_FROM="$tmp/land" STUB_LAND_TO="$PDIR" run 77 "$SHA"
esc      "11785-R6 a marker landing after check 5" 5
contains "11785-R6 the second read refuses" "$OUT" "ESCALATE auto-go 5 judge-pending: judge qp was marked for head ${SHA:0:8} after check 5; no GO written"
check    "11785-R6 nothing sent on the bus" "$(bust)" "none"
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; rm -rf "$tmp/land"; pending qp "$NDOC" "$((PNOW - 60))" "$tmp/land"
STUB_LAND_FROM="$tmp/land" STUB_LAND_TO="$PDIR" STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC READY_STUB_HEAD=$NDOC run 77 "$NDOC"
contains "11785-R6 a carry: the second read refuses" "$OUT" "was marked for head ${NDOC:0:8} after check 5; no GO written"
check    "11785-R6 a carry: no no-op record is written" "$([ -e "$VDIR/qj/delta-noop-$NDOC.md" ] && echo yes || echo no)" "no"
gofresh; pending qp "$SHA" "$((PNOW - 60))"; grep -v '^spec: ' "$PDIR/77.$SHA.qp" > "$tmp/cut"; mv "$tmp/cut" "$PDIR/77.$SHA.qp"; run 77 "$SHA"
esc      "11785-R7 a malformed marker" 5
contains "11785-R7 the refusal says the markers cannot be read" "$OUT" "ESCALATE auto-go 5 cannot read the judge-pending markers: "
gofresh; PENDING_PR=78 pending qp "$SHA" "$((PNOW - 60))"; run 77 "$SHA"
sent     "11785-R8 a marker of another PR does not hold this PR" "$SHA" none
gofresh; pending qp "$SHA" "$((PNOW - 3601))"; run 77 "$SHA"
esc      "11785-R9 a marker past the bound" 5
contains "11785-R9 the refusal carries the stale suffix" "$OUT" "and has no verdict yet; stale past 60 min, see the duty sweep"
run --dry-run 77 "$SHA"
esc      "11785-R9 --dry-run refuses on the marker too" 5
contains "11785-R9 --dry-run: the stale suffix" "$OUT" "; stale past 60 min, see the duty sweep"
REAL_DATE="$(command -v date)"; mkdir -p "$tmp/dateshim"
printf '#!/usr/bin/env bash\n[ "$*" = "+%%s" ] && { printf "%%s\\n" "$DATE_SHIM_NOW"; exit 0; }\nexec %s "$@"\n' "$REAL_DATE" > "$tmp/dateshim/date"
chmod +x "$tmp/dateshim/date"
PE=$((PNOW - 10000))
gofresh; pending qp "$SHA" "$((PE - 3600))"; PATH="$tmp/dateshim:$PATH" DATE_SHIM_NOW=$PE run --dry-run 77 "$SHA"
contains "11785-R9 exactly 3600 s old carries the stale suffix" "$OUT" "; stale past 60 min, see the duty sweep"
gofresh; pending qp "$SHA" "$((PE - 3599))"; PATH="$tmp/dateshim:$PATH" DATE_SHIM_NOW=$PE run --dry-run 77 "$SHA"
contains "11785-R9 3599 s old refuses" "$OUT" "ESCALATE auto-go 5 judge-pending: judge qp"
lacks    "11785-R9 3599 s old carries no stale suffix" "$OUT" "stale past"
gofresh; pending qa "$SHA" "$((PNOW - 60))"; pending qz "$SHA" "$((PNOW - 3601))"; run --dry-run 77 "$SHA"
contains "11785-R9 with two open markers the oldest one speaks" "$OUT" "judge-pending: judge qz was dispatched for head ${SHA:0:8}"
contains "11785-R9 and it carries the stale suffix" "$OUT" "; stale past 60 min, see the duty sweep"
gofresh; pending qp "$SHA" "$((PE - 3500))"; PATH="$tmp/dateshim:$PATH" DATE_SHIM_NOW=$PE run --dry-run 77 "$SHA"
contains "11785-R9 3500 s old refuses" "$OUT" "ESCALATE auto-go 5 judge-pending: judge qp"
lacks    "11785-R9 3500 s old carries no stale suffix" "$OUT" "stale past"
case "$HANDOVER_DIR" in "$tmp"/*) echo "ok - 11785-E1 sandbox: the handover root the generator gets lies under this suite's temp dir" ;;
    *) echo "FAIL - 11785-E1 sandbox: HANDOVER_DIR $HANDOVER_DIR escapes $tmp"; exit 1 ;; esac
gofresh
jq -n --arg h "$SHA" '{qid: "je77a", ticket: "'"${KP}"'-1", pr: 77, head: $h, question: "Is PR 77 ready to merge?",
    reason: "the E1 end-to-end row", prior: "ticket ${KP}-1 read", tier: {category: "operator-ruling", reason: "a fixture"}}' > "$tmp/e1spec.json"
E1OUT=$(cd "$READY_REPO" && python3 "$HERE/gen-judge-brief.py" "$tmp/e1spec.json" --chief HIMMEL-nextleg-2026-10-31Z-test-chief --dispatch-json 2>"$tmp/e1.err"); E1RC=$?
check    "11785-E1 the generator dispatches" "$E1RC:$(printf '%s' "$E1OUT" | jq -r .subagent_type 2>/dev/null)" "0:judge-ro"
check    "11785-E1 the generator wrote the marker" "$([ -f "$PDIR/77.$SHA.je77a" ] && echo yes || echo no)" "yes"
cp "$PDIR/77.$SHA.je77a" "$tmp/e1marker"
run 77 "$SHA"
esc      "11785-E1 auto-go refuses while the judge runs" 5
contains "11785-E1 the refusal names the generator's qid" "$OUT" "judge-pending: judge je77a was dispatched for head ${SHA:0:8}"
E1SCR="$(. "$HERE/../../lib/himmel-tmp.sh" && himmel_judge_scratch_root)" || { echo "FAIL: no judge scratch root" >&2; exit 1; }
[ -d "$E1SCR" ] || (umask 077; mkdir -p "$E1SCR") || { echo "FAIL: cannot create $E1SCR" >&2; exit 1; }
E1EV="$(mktemp -d "$E1SCR/auto-go-e1.XXXXXX")" || { echo "FAIL: mktemp -d in $E1SCR failed" >&2; exit 1; }
printf 'the E1 judge read the PR\n' > "$E1EV/evidence.md"
sleep 1
bash "$HERE/../write-verdict.sh" je77a GO "$SHA" --pr 77 --evidence-file "$E1EV/evidence.md" --model m --effort e >/dev/null 2>"$tmp/e1wv.err"; E1RC=$?
rm -rf "$E1EV"
check    "11785-E1 the real writer records the GO" "$E1RC" "0"
check    "11785-E1 the writer keeps the marker" "$([ -e "$PDIR/77.$SHA.je77a" ] && echo kept || echo removed)" "kept"
run 77 "$SHA"
sent     "11785-E1 auto-go sends the GO once the verdict landed" "$SHA" none
cp "$tmp/e1marker" "$PDIR/77.$SHA.je77a"
run --dry-run 77 "$SHA"
would    "11785-E1 a leftover marker the real record answers holds nothing" "$SHA"

fi
wrun() { OUT=$(bash "$AGT/scripts/handover/chief-kit/auto-go.sh" --doc "$CHIEF" --fleet "$FLEET" --worker N1 "$@" 2>&1); RC=$?; }
if _part g; then
mkdir -p "$tmp/rmshim"; REAL_RM="$(command -v rm)"
printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" != "%s" ] || exit 1; done\nexec %s "$@"\n' "$GOF" "$REAL_RM" > "$tmp/rmshim/rm"
chmod +x "$tmp/rmshim/rm"
W4LINE="ESCALATE auto-go 9 GO file $GOF stands unsent after a failed withdraw: delete it now, silent-go-merge.sh may merge on it after 45 min (judge qw marked for head ${SHA:0:8})"

gofresh; rm -rf "$tmp/goland"; pending qw "$SHA" "$((PNOW - 60))" "$tmp/goland"
STUB_GOLAND_FROM="$tmp/goland" STUB_GOLAND_TO="$PDIR" wrun 77 "$SHA"
esc      "12288-R1 a marker landing while go.sh writes the GO" 5
contains "12288-R1 the third read withdraws" "$OUT" "ESCALATE auto-go 5 judge-pending: GO withdrawn, nothing sent: judge qw was marked for head ${SHA:0:8} while the GO was being written"
check    "12288-R1 no GO file is left" "$(gofile)" "no"
check    "12288-R1 nothing sent on the bus" "$(bust)" "none"
check    "12288-R1 the audit row is an escalate" "$(q '.outcome')" "escalate"
check    "12288-R1 the audit row names no GO file" "$(q '.go_file // "null"')" "null"

gofresh; pending qs "$SHA" "$((PNOW - 60))"; vat qs "**GO** for head \`$SHA\`." "$(PAT "$((PNOW - 60))")"; run 77 "$SHA"
esc      "12288-R2 a verdict in the dispatch's own second does not answer" 5
contains "12288-R2 the refusal is judge-pending" "$OUT" "ESCALATE auto-go 5 judge-pending: judge qs"

gofresh; rm -rf "$tmp/goland"; pending qm "$SHA" "$((PNOW - 60))" "$tmp/goland"
grep -v '^spec: ' "$tmp/goland/77.$SHA.qm" > "$tmp/cut"; mv "$tmp/cut" "$tmp/goland/77.$SHA.qm"
STUB_GOLAND_FROM="$tmp/goland" STUB_GOLAND_TO="$PDIR" wrun 77 "$SHA"
esc      "12288-R3 an unreadable marker at the third read" 5
contains "12288-R3 the GO is withdrawn" "$OUT" "ESCALATE auto-go 5 cannot read the judge-pending markers (GO withdrawn, nothing sent): "
check    "12288-R3 no GO file is left" "$(gofile)" "no"
check    "12288-R3 nothing sent on the bus" "$(bust)" "none"

gofresh; rm -rf "$tmp/goland"; pending qw "$SHA" "$((PNOW - 60))" "$tmp/goland"
PATH="$tmp/rmshim:$PATH" STUB_GOLAND_FROM="$tmp/goland" STUB_GOLAND_TO="$PDIR" wrun 77 "$SHA"
check    "12288-R4 a GO file that cannot be deleted: exit 10" "$RC" "10"
check    "12288-R4 the whole check-9 line, action before cause" "$(grep -c -xF -e "$W4LINE" <<< "$OUT")" "1"
check    "12288-R4 the audit row is an escalate at 9" "$(last_row | jq -r '[.checks[] | select(.result == "fail")][0].n')" "9"
check    "12288-R4 the GO file stands" "$(gofile)" "yes"
check    "12288-R4 nothing sent on the bus" "$(bust)" "none"
check    "12288-R4 the audit row names the standing file" "$(q '.go_file')" "$GOF"

run 77 "$SHA"
check    "12288-R11 after a failed withdraw, an open marker: exit 10" "$RC" "10"
contains "12288-R11 the first read refuses" "$OUT" "ESCALATE auto-go 5 judge-pending: judge qw was dispatched for head ${SHA:0:8}"
check    "12288-R11 nothing sent while the marker is open" "$(bust)" "none"
vat qw "**GO** for head \`$SHA\`." "$(PAT "$((PNOW - 30))")"; run 77 "$SHA"
check    "12288-R11 after the verdict: exit 10" "$RC" "10"
contains "12288-R11 the reconcile refuses the standing file" "$OUT" "ESCALATE auto-go 9 GO already exists at $GOF"
check    "12288-R11 nothing sent after the verdict" "$(bust)" "none"

gofresh; verdict qj "**GO** for head \`$JUDGED\`."; rm -rf "$tmp/goland"; pending qw "$NDOC" "$((PNOW - 60))" "$tmp/goland"
STUB_CENSUS_LAND_FROM="$tmp/goland" STUB_CENSUS_LAND_TO="$PDIR" STUB_FILE=scripts/ci/x.sh STUB_PR_HEAD=$NDOC READY_STUB_HEAD=$NDOC run 77 "$NDOC"
esc      "12288-R5 a carried GO is withdrawn too" 5
contains "12288-R5 the third read refuses" "$OUT" "GO withdrawn, nothing sent: judge qw was marked for head ${NDOC:0:8} while the GO was being written"
check    "12288-R5 no GO file is left" "$(gofile "$HANDOVER_DIR/.locks/go/77.$NDOC")" "no"
check    "12288-R5 nothing sent on the bus" "$(bust)" "none"

gofresh; wrun 77 "$SHA"
sent     "12288-R6 no marker: the wrapper path still sends" "$SHA" none
check    "12288-R6 the re-read is logged" "$(q '.checks[] | select(.n == 9) | .reason')" "judge-pending re-read after the GO write: none open"

gofresh; STUB_BUS_TOKFAIL=1 run 77 "$SHA"
check    "12288-R6b bus failed: exit 11" "$RC" "11"
contains "12288-R6b the check-9 reason starts with the re-read" "$(q '.checks[] | select(.n == 9) | .reason')" "judge-pending re-read after the GO write: none open; GO written; bus: "

gofresh; rm -rf "$tmp/goland"; pending qw "$SHA" "$((PNOW - 60))" "$tmp/goland"
STUB_GOLAND_FROM="$tmp/goland" STUB_GOLAND_TO="$PDIR" wrun 77 "$SHA"
check    "12288-R7 setup: withdrawn" "$(gofile)" "no"
vat qw "**GO** for head \`$SHA\`." "$(PAT "$((PNOW - 30))")"; run 77 "$SHA"
sent     "12288-R7 a re-run after the verdict lands sends the GO" "$SHA" none

gofresh; rm -rf "$tmp/goland"; pending qw "$SHA" "$((PNOW - 60))" "$tmp/goland"
STUB_SESSION='' STUB_GOLAND_FROM="$tmp/goland" STUB_GOLAND_TO="$PDIR" wrun 77 "$SHA"
esc      "12288-R8 no live session: the GO is still withdrawn" 5
lacks    "12288-R8 no GO-WRITTEN line" "$OUT" "GO-WRITTEN "
lacks    "12288-R8 no SENDMESSAGE line" "$OUT" "SENDMESSAGE to="
check    "12288-R8 no GO file is left" "$(gofile)" "no"

gofresh; rm -rf "$tmp/goland"; pending qw "$SHA" "$((PNOW - 60))" "$tmp/goland"
STUB_CENSUS_LAND_FROM="$tmp/goland" STUB_CENSUS_LAND_TO="$PDIR" run 77 "$SHA"
esc      "12288-R9 a marker landing during the session lookup" 5
contains "12288-R9 the third read withdraws" "$OUT" "ESCALATE auto-go 5 judge-pending: GO withdrawn, nothing sent: judge qw was marked for head ${SHA:0:8}"
check    "12288-R9 no GO file is left" "$(gofile)" "no"
check    "12288-R9 nothing sent on the bus" "$(bust)" "none"

gofresh; rm -rf "$tmp/goland"; pending qw "$SHA" "$((PNOW - 60))" "$tmp/goland"
STUB_BUS_LAND_FROM="$tmp/goland" STUB_BUS_LAND_TO="$PDIR" run 77 "$SHA"
sent     "12288-R10 a marker landing during the bus send does not stop the GO (D6 residual)" "$SHA" none
check    "12288-R10 the marker did land" "$([ -e "$PDIR/77.$SHA.qw" ] && echo yes || echo no)" "yes"

git -C "$ANCHOR" merge-base --is-ancestor "$JUDGED" "$SHA"; check "11956 setup: JUDGED is an ancestor of SHA" "$?" "0"
git -C "$ANCHOR" merge-base --is-ancestor "$SHA" "$JUDGED"; check "11956 setup: SHA is not an ancestor of JUDGED" "$?" "1"
at56() { STUB_PR_HEAD=$1 READY_STUB_HEAD=$1 run 77 "$1"; }
go56() { vat qg "**GO** for head \`$1\`." "$(PAT "$((PNOW - 60))")"; }

gofresh; pending qp "$JUDGED" "$((PNOW - 60))"; run 77 "$SHA"
esc      "11956-A1 a judge still runs on the earlier head" 5
contains "11956-A1 the refusal names the earlier head" "$OUT" "judge-pending: judge qp was dispatched for head ${JUDGED:0:8}"
check    "11956-A1 nothing sent on the bus" "$(bust)" "none"
gofresh; pending qp "$JUDGED" "$((PNOW - 120))"; go56 "$NDOC"; at56 "$NDOC2"
sent     "11956-A2 a real GO between the two heads covers the marker" "$NDOC2" none
gofresh; pending qp "$JUDGED" "$((PNOW - 120))"; go56 "$NDOC"; at56 "$NDOC"
sent     "11956-A3 a real GO at the head covers the marker" "$NDOC" none
gofresh; pending qp "$PSIB" "$((PNOW - 60))"; at56 "$NDOC"
esc      "11956-A4 a marker at a sibling head holds" 5
contains "11956-A4 the refusal names the sibling" "$OUT" "judge-pending: judge qp was dispatched for head ${PSIB:0:8}"
gofresh; pending qp "$PSIB" "$((PNOW - 120))"; go56 "$NDOC"; at56 "$NDOC"
sent     "11956-A5 a real GO at the head clears a sibling marker" "$NDOC" none
gofresh; verdict qj "**GO** for head \`$JUDGED\`."; pending qp "$NDOC" "$((PNOW - 60))"; STUB_FILE=scripts/ci/x.sh at56 "$NDOC2"
esc      "11956-A6 a no-op carry does not clear a running judge" 5
contains "11956-A6 the refusal is judge-pending" "$OUT" "judge-pending: judge qp was dispatched for head ${NDOC:0:8}"
check    "11956-A6 no carry record is written" "$([ -e "$VDIR/qj/delta-noop-$NDOC2.md" ] && echo yes || echo no)" "no"
gofresh; rm -rf "$tmp/goland"; pending qp "$JUDGED" "$((PNOW - 60))" "$tmp/goland"
STUB_LAND_FROM="$tmp/goland" STUB_LAND_TO="$PDIR" run 77 "$SHA"
esc      "11956-A7 the marker lands after check 5" 5
contains "11956-A7 no GO is written" "$OUT" "after check 5; no GO written"
gofresh; rm -rf "$tmp/goland"; pending qp "$JUDGED" "$((PNOW - 60))" "$tmp/goland"
STUB_GOLAND_FROM="$tmp/goland" STUB_GOLAND_TO="$PDIR" wrun 77 "$SHA"
esc      "11956-A8 the marker lands while go.sh runs" 5
contains "11956-A8 the GO is withdrawn" "$OUT" "GO withdrawn, nothing sent"
check    "11956-A8 nothing sent on the bus" "$(bust)" "none"
gofresh; pending qp "$JUDGED" "$((PNOW - 120))"; vat qp "**NO-GO** for head \`$JUDGED\`." "$(PAT "$((PNOW - 60))")"; run 77 "$SHA"
esc      "11956-A9 the judge ruled NO-GO at the earlier head" 5
contains "11956-A9 the refusal names the NO-GO" "$OUT" "verdict qp ruled NO-GO"
lacks    "11956-A9 the refusal is not judge-pending" "$OUT" "judge-pending"
gofresh; pending qp "$JUDGED" "$((PNOW - 3601))"; run --dry-run 77 "$SHA"
esc      "11956-A10 a stale marker still holds" 5
contains "11956-A10 the refusal says stale" "$OUT" "stale past 60 min"
gofresh; vat qn "**NO-GO** for head \`$JUDGED\`." "$(PAT "$((PNOW - 60))")" 78 "pr: 77"; run 77 "$SHA"
sent     "11956-A11 another PR's NO-GO that quotes this PR does not hold" "$SHA" none
gofresh; rm -rf "$tmp/goland"; pending qp "$JUDGED" "$((PNOW - 60))" "$tmp/goland"
STUB_BUS_LAND_FROM="$tmp/goland" STUB_BUS_LAND_TO="$PDIR" run 77 "$SHA"
sent     "11956-A12 a marker landing during the bus send does not stop the GO" "$SHA" none
check    "11956-A12 the marker did land" "$([ -e "$PDIR/77.$JUDGED.qp" ] && echo yes || echo no)" "yes"
gofresh; vat qn "**NO-GO** for head \`$JUDGED\`." "$(PAT "$((PNOW - 60))")"
mkdir -p "$tmp/badhdr"; rm -f "$tmp/badhdr.asked"
printf '#!/usr/bin/env bash\n[ "$*" != "-qxF -e pr: 77" ] || { echo asked >> "%s"; exit 2; }\nexec "%s" "$@"\n' "$tmp/badhdr.asked" "$(command -v grep)" > "$tmp/badhdr/grep"; chmod +x "$tmp/badhdr/grep"
PATH="$tmp/badhdr:$PATH" run 77 "$SHA"
esc      "11956-A14 a failed header match is a read failure" 5
contains "11956-A14 the refusal names the record" "$OUT" "cannot read the verdict $VDIR/qn/"
check    "11956-A14 the stub was asked" "$([ -s "$tmp/badhdr.asked" ] && echo yes || echo no)" "yes"
check    "11956-A14 nothing sent on the bus" "$(bust)" "none"

A13T="$tmp/a13tree"; mkdir -p "$A13T/scripts/lib" "$A13T/scripts/handover/chief-kit"; ln -s "$REALTREE/marketplace" "$A13T/marketplace"
for e in "$AGT"/scripts/*; do case "${e##*/}" in lib|handover) ;; *) ln -s "$e" "$A13T/scripts/${e##*/}" ;; esac; done
for e in "$REALTREE"/scripts/lib/*; do [ "${e##*/}" = go-gate.sh ] || ln -s "$e" "$A13T/scripts/lib/${e##*/}"; done
for e in "$AGT"/scripts/handover/*; do [ "${e##*/}" = chief-kit ] || ln -s "$e" "$A13T/scripts/handover/${e##*/}"; done
for e in "$AGT"/scripts/handover/chief-kit/*; do ln -s "$e" "$A13T/scripts/handover/chief-kit/${e##*/}"; done
cat > "$A13T/scripts/lib/go-gate.sh" <<EOF
. "$REALTREE/scripts/lib/go-gate.sh"
eval "\$(declare -f go_judge_pending | sed '1s/^go_judge_pending /_a13_pending /')"
go_judge_pending() {
    local o rc=0
    o=\$(_a13_pending "\$@") || rc=\$?
    if [ "\$3" = "$SHA" ] && [ -f "$GOF" ] && [ -d "$tmp/m56" ]; then mkdir -p "$PDIR" && cp -R "$tmp/m56"/. "$PDIR"/ && rm -rf "$tmp/m56"; fi
    [ -z "\$o" ] || printf '%s\n' "\$o"
    return "\$rc"
}
EOF
gofresh; rm -rf "$tmp/m56"; pending qp "$SHA" "$((PNOW - 60))" "$tmp/m56"
check    "11956-A13 setup: the marker waits in staging" "$([ -f "$tmp/m56/77.$SHA.qp" ] && echo yes || echo no):$([ -e "$PDIR/77.$SHA.qp" ] && echo yes || echo no)" "yes:no"
OUT=$(bash "$A13T/scripts/handover/chief-kit/auto-go.sh" --doc "$CHIEF" --fleet "$FLEET" --worker N1 77 "$SHA" 2>&1); RC=$?
check    "11956-A13 the marker landed between the two reads" "$([ -f "$PDIR/77.$SHA.qp" ] && [ ! -d "$tmp/m56" ] && echo landed || echo waiting)" "landed"
esc      "11956-A13 a marker at the head itself, after the third check read it" 5
contains "11956-A13 the GO is withdrawn" "$OUT" "GO withdrawn, nothing sent: judge qp was marked for head ${SHA:0:8}"
check    "11956-A13 nothing sent on the bus" "$(bust)" "none"

gofresh; rm -rf "$tmp/m56"; pending qp "$SHA" "$((PNOW - 60))" "$tmp/m56"; vat qg "**GO** for head \`$SHA\`." "$(PAT "$((PNOW - 60))")"
mkdir -p "$tmp/badsel"; printf '#!/usr/bin/env bash\n[ "$*" != "-m1 ^%s " ] || exit 2\nexec "%s" "$@"\n' "$SHA" "$(command -v grep)" > "$tmp/badsel/grep"; chmod +x "$tmp/badsel/grep"
check    "11956-A13b setup: the marker waits in staging" "$([ -f "$tmp/m56/77.$SHA.qp" ] && echo yes || echo no):$([ -e "$PDIR/77.$SHA.qp" ] && echo yes || echo no)" "yes:no"
OUT=$(PATH="$tmp/badsel:$PATH" bash "$A13T/scripts/handover/chief-kit/auto-go.sh" --doc "$CHIEF" --fleet "$FLEET" --worker N1 77 "$SHA" 2>&1); RC=$?
check    "11956-A13b the marker landed between the two reads" "$([ -f "$PDIR/77.$SHA.qp" ] && [ ! -d "$tmp/m56" ] && echo landed || echo waiting)" "landed"
esc      "11956-A13b another qid's GO at the head and a failing grep do not hide the marker" 5
contains "11956-A13b the GO is withdrawn" "$OUT" "GO withdrawn, nothing sent: judge qp was marked for head ${SHA:0:8}"
check    "11956-A13b no GO file is left" "$([ -e "$GOF" ] && echo yes || echo no)" "no"
check    "11956-A13b nothing sent on the bus" "$(bust)" "none"
fi
if _part d; then

NOFL="$tmp/noflock"; mkdir -p "$NOFL"
ln -s /bin/* "$NOFL"/ 2>/dev/null; ln -sf /usr/bin/* "$NOFL"/ 2>/dev/null
rm -f "$NOFL/flock" "$NOFL"/perl* # prim-ok: hides the lock backends from PATH, takes no lock
ln -sf "$(command -v node)" "$NOFL/node"
NOFLPATH="$tmp/bin:$tmp/ready-bin:$NOFL"
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/decoy"; chmod +x "$tmp/decoy"
check    "no flock backend: setup hides flock and perl" "$(PATH="$NOFLPATH"; type -P flock perl)" "" # prim-ok: asserts the backends are hidden, takes no lock
NOREAD="ESCALATE auto-go 3 ready-go.sh exit 4: READY-GO: not evaluated"
cp "$tmp/decoy" "$NOFL/himmel_flock"
gofresh; PATH="$NOFLPATH" run --dry-run 77 "$SHA"
contains "no flock backend, dry run: the facts are not read, no GO" "$OUT" "$NOREAD"
gofresh; PATH="$NOFLPATH" run 77 "$SHA"
esc      "no flock backend, decoy himmel_flock on PATH" 3
contains "no flock backend, decoy himmel_flock on PATH: the refusal" "$OUT" "$NOREAD"
rm -f "$NOFL/himmel_flock"
gofresh
fi
# shellcheck disable=SC2329
himmel_flock() { return 0; }; export -f himmel_flock
if _part d; then
PATH="$NOFLPATH" run 77 "$SHA"; unset -f himmel_flock
esc      "no flock backend, inherited himmel_flock function" 3
contains "no flock backend, inherited himmel_flock function: the refusal" "$OUT" "$NOREAD"
fi

if [ "$fails" -eq 0 ]; then echo "test-auto-go.sh: all rows passed"; exit 0; fi
echo "test-auto-go.sh: $fails row(s) failed: $failrows" >&2
exit 1
