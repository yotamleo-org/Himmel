#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check()/contains(), as in test-go.sh
# scripts/handover/chief-kit/test-ready-go.sh - suite for ready-go.sh, the
# chief's one-call READY turn. One row per output line:
#   1. usage: bad pr / sha / half a --to,--token pair -> exit 2.
#   2. clean PR: ready-check lines, READY-GO PASS, COVERAGE, TRUST: none, TICKET,
#      NEXT go.sh, and the exact SENDMESSAGE GO line.
#   3. no --to/--token: the GO line is skipped, never guessed.
#   4. no CR-ledger row at the head: a note; a merge state that is not clean: exit 4, no GO line.
#   5. trust-path hit: TRUST: hit <path>, no plain GO line, the --trust-reviewed route.
#   6. trust list unreadable: TRUST: refused, exit 5, no GO line.
#   7. ticket: a Done ticket and an unreadable one print their state, a key-less title prints none.
#   8. --ledger appends one bullet to a chief doc; a failing run appends nothing.
#   9. read-only: no GO file is written under the handover root.
#
# Platform guard: POSIX bash 3.2+.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${READY_GO_UNDER_TEST:-$HERE/ready-go.sh}"
unset HIMMEL_CONSOLE_LEG CHIEF_SESSION_NAME 2>/dev/null || true

tmp="$(mktemp -d "${TMPDIR:-/tmp}/ready-go-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd)"
export HOME="$tmp/home"; mkdir -p "$HOME"
export HANDOVER_DIR="$tmp/root"; mkdir -p "$HANDOVER_DIR"

fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { printf '%s' "$2" | grep -qF -e "$3" && echo "ok - $1" || { echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); }; }
lacks()    { printf '%s' "$2" | grep -qF -e "$3"; case $? in
                1) echo "ok - $1" ;;
                0) echo "FAIL - $1: output contains [$3]"; fails=$((fails+1)) ;;
                *) echo "FAIL - $1: grep errored"; fails=$((fails+1)) ;;
            esac; }

# shellcheck source=scripts/handover/chief-kit/testlib-ready-pass.sh
# shellcheck disable=SC1091
. "$HERE/testlib-ready-pass.sh"
ready_pass_bin "$tmp/ready-bin"

ANCHOR="$tmp/anchor"
git init -q --bare "$tmp/origin.git"
git init -q "$ANCHOR"
mkdir -p "$ANCHOR/scripts/lib"
cp "$HERE/../../lib/go-gate.sh" "$ANCHOR/scripts/lib/go-gate.sh"
mkdir -p "$ANCHOR/scripts/cr"
cp "$HERE/../../cr/impacted-suites.sh" "$HERE/../../cr/anchor-handoff.sh" "$ANCHOR/scripts/cr/"
cp "$HERE/../../lib/review-default-base.sh" "$ANCHOR/scripts/lib/"
cp "$HERE/../../lib/pr_remainder.py" "$ANCHOR/scripts/lib/pr_remainder.py"
cp "$HERE/../../lib/ticket-status.sh" "$HERE/../../lib/required-checks.sh" "$HERE/../../lib/prim.sh" "$HERE/../../lib/status-marker.sh" "$ANCHOR/scripts/lib/"
cp "$HERE/../../lib/interaction-call.sh" "$HERE/../../lib/timeout-bin.sh" "$HERE/../../lib/himmel-tmp.sh" "$HERE/../../lib/handover-path.sh" "$ANCHOR/scripts/lib/"
sed 's/^INTERACTION_GATE=.*/INTERACTION_GATE=shadow/' "$HERE/../../lib/interaction-gate.sh" > "$ANCHOR/scripts/lib/interaction-gate.sh"
mkdir -p "$ANCHOR/scripts/evidence"
git -C "$ANCHOR" add -A
git -C "$ANCHOR" -c user.name=t -c user.email=t@t commit -q -m init
git -C "$ANCHOR" remote add origin "$tmp/origin.git"
git -C "$ANCHOR" push -q origin HEAD:refs/heads/main 2>/dev/null
git -C "$tmp/origin.git" symbolic-ref HEAD refs/heads/main
git -C "$ANCHOR" fetch -q origin
git -C "$ANCHOR" remote set-head origin main >/dev/null
export READY_GO_ANCHOR="$ANCHOR"
export READY_CHECK_ANCHOR="$ANCHOR"

mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
if [ -n "${STUB_REPO_CWD:-}" ]; then
    case "$*" in
        "repo view"*|"pr view "*"--json title"*)
            case " $* " in
                *" -R "*|*" --repo "*) ;;
                *) [ "$(pwd -P)" = "$STUB_REPO_CWD" ] || { echo "gh: the repo here is not himmel" >&2; exit 1; } ;;
            esac ;;
    esac
fi
case "${STUB_GH_RL:-}:$*" in
    1:*|trust:"repo view --json nameWithOwner"*|trust:"repo view --json defaultBranchRef"*)
        echo "GraphQL: API rate limit already exceeded for user ID 1. (RATE_LIMIT)" >&2; exit 1 ;;
esac
case "$*" in
    "repo view --json nameWithOwner"*) printf 'o/r\n'; exit 0 ;;
    "repo view --json defaultBranchRef"*) printf 'main\n'; exit 0 ;;
    "pr view "*"--json title"*) printf '%s\n' "${STUB_TITLE:-fix(x): [ACME-1] t (#1)}"; exit 0 ;;
    # a keyed title makes ready-check read the head and author; neither stub answers them otherwise and the two bounce the call forever
    "pr view "*"--json headRefOid --jq"*) printf '%s\n' "$READY_STUB_HEAD"; exit 0 ;;
    "pr view "*"--json author"*) printf 'someone\n'; exit 0 ;;
    "pr view "*"--json baseRefName"*) printf '%s\n' "${STUB_BASE:-}"; exit 0 ;;
    *"contents/scripts/ci/ci-trust-paths.txt"*)
        [ "${STUB_TRUST_LIST_FAIL:-0}" = 1 ] && { echo "boom" >&2; exit 1; }
        printf '^scripts/ci/\n'; exit 0 ;;
    *"contents/.claude/settings.json"*) printf '{"env":{"HIMMEL_REPO":"x"}}\n'; exit 0 ;;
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
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$tmp/ready-bin:$PATH"

cat > "$tmp/jira" <<'STUB'
#!/usr/bin/env bash
[ "${STUB_JIRA_FAIL:-0}" = 1 ] && exit 1
case " $* " in *" --json "*) printf '{"key":"%s","fields":{"labels":[]}}\n' "$2"; exit 0 ;; esac
printf '%s\tTask\t%s\tsummary\n' "$2" "${STUB_JIRA_STATUS:-In Review}"
STUB
chmod +x "$tmp/jira"
export READY_PASS_JIRA_NEXT="$tmp/jira"

READY_REPO="$tmp/ready-repo"
git init -q "$READY_REPO"
cd "$READY_REPO" || { echo "FAIL: cd $READY_REPO" >&2; exit 1; }
export HIMMEL_REPO="$READY_REPO"

SHA=$(ready_pass_repo "$READY_REPO") || { echo "FAIL: ready_pass_repo" >&2; exit 1; }
SHA2=$(ready_pass_repo "$READY_REPO" 2) || { echo "FAIL: ready_pass_repo" >&2; exit 1; }
export READY_STUB_HEAD="$SHA"
check "ready-check's owner-review line over the ready-pass fixture" "$(ready_pass_owner_review)" "$READY_PASS_OWNER_LINE"
ready_pass_ledger "$READY_REPO" "$SHA"

run() { OUT=$(bash "$SCRIPT" "$@" 2>&1); RC=$?; }

for args in "" "77" "x1 $SHA" "077 $SHA" "77 ${SHA%?}" "77 ${SHA}0" "77 0123456789ABCDEF0123456789abcdef01234567" \
            "--to worker 77 $SHA" "--token t 77 $SHA" "--to a/b --token t 77 $SHA"; do
    # shellcheck disable=SC2086  # word-splitting the args string IS the point
    run $args
    check "usage: [$args] -> exit 2" "$RC" "2"
done

run --contract yes --to ACME-9-worker --token BE-N1-abc 77 "$SHA"
check "clean: exit 0" "$RC" "0"
contains "clean: ready-check lines pass through" "$OUT" "NOTE 4. recorded for this head"
contains "clean: READY-GO PASS" "$OUT" "READY-GO PASS"
contains "clean: TRUST none" "$OUT" "TRUST: none"
contains "clean: TICKET key and status" "$OUT" "TICKET: ACME-1 In Review"
contains "clean: NEXT is the relative form the chief allow rule matches" "$OUT" "NEXT: bash scripts/handover/chief-kit/go.sh --contract yes 77 $SHA"
lacks "clean: NEXT carries no absolute path" "$OUT" "bash $HERE"
check "clean: the NEXT line is exactly the relative GO command" "$(printf '%s\n' "$OUT" | grep '^NEXT:')" "NEXT: bash scripts/handover/chief-kit/go.sh --contract yes 77 $SHA"
contains "clean: exact GO line" "$OUT" "SENDMESSAGE to=ACME-9-worker :: GO 77 $SHA, token BE-N1-abc"

run --contract yes 77 "$SHA"
check "no pair: exit 0" "$RC" "0"
lacks "no pair: no SENDMESSAGE to=" "$OUT" "SENDMESSAGE to="
contains "no pair: says it skipped" "$OUT" "SENDMESSAGE skipped"

FOREIGN="$tmp/foreign"; git init -q "$FOREIGN"
RG_REPO_CWD=$(cd "$READY_REPO" && pwd -P)
OUT=$(cd "$FOREIGN" && STUB_REPO_CWD="$RG_REPO_CWD" bash "$SCRIPT" --contract yes --to worker --token tok 77 "$SHA" 2>&1); RC=$?
check    "foreign cwd: exit 0" "$RC" "0"
contains "foreign cwd: TRUST none, the repo read found himmel" "$OUT" "TRUST: none"
contains "foreign cwd: the title read found the PR" "$OUT" "TICKET: ACME-1 In Review"
contains "foreign cwd: the GO line is printed" "$OUT" "SENDMESSAGE to=worker :: GO 77 $SHA, token tok"

export READY_STUB_HEAD="$SHA2"
run --contract yes --to worker --token tok 77 "$SHA2"
check "no CR row: exit 0" "$RC" "0"
contains "no CR row: ready-check says so" "$OUT" "NOTE 4. no reading recorded for this head"
export READY_STUB_HEAD="$SHA"

READY_STUB_MSS=DIRTY run --contract yes --to worker --token tok 77 "$SHA"
check "not clean: exit 4" "$RC" "4"
contains "not clean: ready-check names check 1" "$OUT" "[FAIL] 1."
contains "not clean: READY-GO FAIL" "$OUT" "READY-GO FAIL"
lacks "not clean: no GO line" "$OUT" "SENDMESSAGE"
lacks "not clean: no NEXT" "$OUT" "NEXT:"

export STUB_FILE=scripts/ci/ci-trust-paths.txt
run --contract yes --to worker --token tok 77 "$SHA"
check "trust hit: exit 0" "$RC" "0"
contains "trust hit: TRUST names the path" "$OUT" "TRUST: hit scripts/ci/ci-trust-paths.txt"
lacks "trust hit: no plain GO line" "$OUT" "SENDMESSAGE"
contains "trust hit: routes through the judge" "$OUT" "go.sh --trust-reviewed <judge qid> --contract yes 77 $SHA"
contains "trust hit: the judge route is the relative form" "$OUT" "run: bash scripts/handover/chief-kit/go.sh --trust-reviewed <judge qid> --contract yes 77 $SHA"
lacks "trust hit: the judge route carries no absolute path" "$OUT" "bash $HERE"
unset STUB_FILE

export STUB_TRUST_LIST_FAIL=1
run --contract yes --to worker --token tok 77 "$SHA"
check "trust refused: exit 4" "$RC" "4"
contains "trust refused: ready-check names check 12" "$OUT" "[FAIL] 12."
lacks "trust refused: no GO line" "$OUT" "SENDMESSAGE"
unset STUB_TRUST_LIST_FAIL

export STUB_JIRA_STATUS=Done
run --contract yes --to worker --token tok 77 "$SHA"
contains "ticket: a Done ticket shows Done" "$OUT" "TICKET: ACME-1 Done"
unset STUB_JIRA_STATUS
export STUB_JIRA_FAIL=1
run --contract yes --to worker --token tok 77 "$SHA"
contains "ticket: unreadable shows UNKNOWN" "$OUT" "TICKET: ACME-1 UNKNOWN"
unset STUB_JIRA_FAIL
export STUB_TITLE="chore: no key here"
run --contract yes --to worker --token tok 77 "$SHA"
contains "ticket: a key-less title shows none" "$OUT" "TICKET: none"
unset STUB_TITLE

DOC="$tmp/x-chief.md"
printf '# c\n\n## Results\n- 10:00 LIVE - start\n' > "$DOC"
run --contract yes --ledger "$DOC" --to worker --token tok 77 "$SHA"
check "ledger: exit 0" "$RC" "0"
contains "ledger: LEDGER line printed" "$OUT" "LEDGER: appended"
contains "ledger: bullet in the doc" "$(cat "$DOC")" "ready-go PR 77 $SHA: ready-check PASS, trust none, ticket ACME-1"
before=$(wc -l < "$DOC")
READY_STUB_MSS=DIRTY run --contract yes --ledger "$DOC" --to worker --token tok 77 "$SHA"
check "ledger: a failing run appends nothing" "$(wc -l < "$DOC")" "$before"
run --contract yes --ledger "$tmp/missing.md" 77 "$SHA"
check "ledger: missing doc -> exit 2" "$RC" "2"

check "read-only: no GO file written" "$(ls -A "$HANDOVER_DIR/.locks/go" 2>/dev/null)" ""

for rg_phase in shadow enforce; do
    sed "s/^INTERACTION_GATE=.*/INTERACTION_GATE=$rg_phase/" "$HERE/../../lib/interaction-gate.sh" > "$ANCHOR/scripts/lib/interaction-gate.sh"
    check "RG1 $rg_phase: the ordinary anchor's library carries that phase line" "$(grep -c "^INTERACTION_GATE=$rg_phase\$" "$ANCHOR/scripts/lib/interaction-gate.sh")" "1"
    run --contract yes --to ACME-9-worker --token BE-N1-abc 77 "$SHA"
    check    "RG1 $rg_phase: ordinary clean case exit 0" "$RC" "0"
    contains "RG1 $rg_phase: ordinary clean case still prints READY-GO PASS" "$OUT" "READY-GO PASS"
    lacks    "RG1 $rg_phase: no item-19 line on a non-harness anchor" "$OUT" "19. interaction"
    lacks    "RG1 $rg_phase: no interaction NEXT line" "$OUT" "NEXT: interaction with main"
    contains "RG1 $rg_phase: the GO NEXT line is kept" "$OUT" "NEXT: bash scripts/handover/chief-kit/go.sh --contract yes 77 $SHA"
done
sed 's/^INTERACTION_GATE=.*/INTERACTION_GATE=shadow/' "$HERE/../../lib/interaction-gate.sh" > "$ANCHOR/scripts/lib/interaction-gate.sh"

export READY_STUB_TITLE='fix(x): [ACME-1] a partial change'
run --to worker --token tok --contract no 77 "$SHA"
check "contract no, no remainder: exit 0" "$RC" "0"
contains "contract no, no remainder: a note says that the ticket stays open" "$OUT" "NOTE 17. ACME-1 stays open"
export READY_STUB_BODY=$'## Ticket coverage\n- ask: done\n\nRemaining: the docs follow\n\nRED then GREEN: the new row failed before the change\n'
run --to worker --token tok --contract no 77 "$SHA"
check "contract no, with Remaining: exit 0" "$RC" "0"
contains "contract no, with Remaining: NEXT carries --contract no" "$OUT" "/go.sh --contract no 77 $SHA"
unset READY_STUB_BODY
run --to worker --token tok --contract yes 77 "$SHA"
contains "contract yes: NEXT carries --contract yes" "$OUT" "/go.sh --contract yes 77 $SHA"
run --to worker --token tok 77 "$SHA"
check "keyed title, no --contract: exit 4" "$RC" "4"
contains "keyed title, no --contract: names the flag" "$OUT" "--contract yes|no"
lacks "keyed title, no --contract: no NEXT" "$OUT" "NEXT:"
export STUB_FILE=scripts/ci/ci-trust-paths.txt
run --to worker --token tok --contract yes 77 "$SHA"
contains "trust hit: the judge route carries --contract" "$OUT" "go.sh --trust-reviewed <judge qid> --contract yes 77 $SHA"
unset STUB_FILE
run --contract maybe 77 "$SHA"
check "contract maybe: exit 2" "$RC" "2"
unset READY_STUB_TITLE

export HIMMEL_QUOTA_DIR="$tmp/quota-rg"
STUB_GH_RL=1 run --to worker --token tok 77 "$SHA"
check    "refused: exit 4 (auto-go keeps its path)" "$RC" "4"
contains "refused: the quota line passes through" "$OUT" "QUOTA-PAUSE"
contains "refused: says it was not evaluated" "$OUT" "READY-GO: not evaluated"
lacks    "refused: no READY-GO FAIL" "$OUT" "READY-GO FAIL"
lacks    "refused: no [FAIL] row" "$OUT" "[FAIL]"
lacks    "refused: no GO line" "$OUT" "SENDMESSAGE"
STUB_GH_RL=trust run --contract yes --to worker --token tok 77 "$SHA"
check    "refused repo view: exit 5" "$RC" "5"
contains "refused repo view: the quota line is printed" "$OUT" "QUOTA-PAUSE"
lacks    "refused repo view: no TRUST: refused text" "$OUT" "TRUST: refused"
lacks    "refused repo view: no GO line" "$OUT" "SENDMESSAGE"
run --contract yes --to worker --token tok 77 "$SHA"
check    "control: nothing refused, still exit 0" "$RC" "0"
unset HIMMEL_QUOTA_DIR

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
ttn() { grep -c -E -- "$1" "$TTLOG"; }
ttseen() { [ "$(ttn "$1")" -ge 1 ] && echo yes || echo no; }
ttrun() {
    local root="$1"; shift
    : > "$TTLOG"
    OUT=$(env "$@" GH_READ_ENV_ROOT="$root" HIMMEL_SECRETS_KEYRING=off HIMMEL_CONFIG_DIR="$tmp/himmelcfg" PATH="$tmp/tt:$PATH" \
        GH_STUB_DELEGATE="$tmp/ttdelegate" GH_STUB_READ_TOKEN="$TTREAD" GHLOG="$TTLOG" bash "${RG_SCRIPT:-$SCRIPT}" --contract yes --to worker --token tok 77 "$SHA" 2>&1); RC=$?
}
trust_line() { printf '%s\n' "$OUT" | grep '^TRUST:'; }

run --contract yes --to worker --token tok 77 "$SHA"
HEALTHY_TRUST="$(trust_line)"
ttrun "$tmp/ttroot" GH_STUB_MAINFAIL=rate
check    "8691 main spent: ready-go exits 0" "$RC" "0"
check    "8691 main spent: the TRUST line equals the healthy-main run" "$(trust_line)" "$HEALTHY_TRUST"
check    "8691 main spent: no call rides the main token" "$(grep '^tok=main ' "$TTLOG" | grep -vc 'argv=api repos/{owner}/{repo}/branches/main/protection/required_status_checks')" "0"
check    "8691 main spent: the classic-protection read is the one main call, once" "$(grep -cF 'tok=main argv=api repos/{owner}/{repo}/branches/main/protection/required_status_checks' "$TTLOG")" "1"
check    "8691 main spent: the repo name read logs tok=read" "$(ttseen '^tok=read argv=repo view --json nameWithOwner')" "yes"
check    "8691 main spent: the default branch read logs tok=read" "$(ttseen '^tok=read argv=repo view --json defaultBranchRef')" "yes"
check    "8691 main spent: the title read logs tok=read" "$(ttseen '^tok=read argv=pr view 77 --json title')" "yes"
check    "8691 main spent: the trust list is read twice, both on the read token" "$(ttn '^tok=read argv=api repos/o/r/contents/scripts/ci/ci-trust-paths.txt')" "2"
check    "8691 main spent: the file listing is read twice, both on the read token" "$(ttn '^tok=read argv=api repos/o/r/pulls/77/files')" "2"
ttrun "$tmp/emptyroot"
check    "8691 control, no read token: exit 0" "$RC" "0"
check    "8691 control, no read token: the TRUST line equals the healthy-main run" "$(trust_line)" "$HEALTHY_TRUST"
check    "8691 control, no read token: no call logs tok=read" "$(ttn '^tok=read ')" "0"
check    "8691 control, no read token: the reads log tok=main" "$(ttseen '^tok=main argv=repo view --json nameWithOwner')" "yes"

ANCHOR_CORE="$tmp/anchor-core"
cp -R "$ANCHOR" "$ANCHOR_CORE"
mkdir -p "$ANCHOR_CORE/scripts/ci"
cp "$HERE/../../ci/ci-trust-paths-core.txt" "$ANCHOR_CORE/scripts/ci/ci-trust-paths-core.txt"
READY_GO_ANCHOR="$ANCHOR_CORE" STUB_FILE=scripts/check-ci.sh run --contract yes --to worker --token tok 77 "$SHA"
HEALTHY_CORE_TRUST="$(trust_line)"
check    "8691 refused read token: the healthy run reaches the core-missing refusal" "$(printf '%s' "$HEALTHY_CORE_TRUST" | grep -c 'TRUST: refused list core-missing ')" "1"
ttrun "$tmp/ttroot" GH_STUB_READFAIL=auth STUB_FILE=scripts/check-ci.sh READY_GO_ANCHOR="$ANCHOR_CORE"
check    "8691 refused read token: the TRUST line equals the healthy-main run" "$(trust_line)" "$HEALTHY_CORE_TRUST"
check    "8691 refused read token: the read token was tried first" "$(ttseen '^tok=read argv=api repos/o/r/contents/.claude/settings.json')" "yes"
check    "8691 refused read token: the retry rides the main token" "$(ttseen '^tok=main argv=api repos/o/r/contents/.claude/settings.json')" "yes"
CT="$tmp/ctl"; mkdir -p "$CT/scripts/handover/chief-kit"
ln -s "$HERE/../../../marketplace" "$CT/marketplace"
for ctd in "$HERE/../.."/*; do [ "$(basename "$ctd")" = handover ] || ln -s "$ctd" "$CT/scripts/$(basename "$ctd")"; done
for ctf in "$HERE/.."/*; do [ "$(basename "$ctf")" = chief-kit ] || ln -s "$ctf" "$CT/scripts/handover/$(basename "$ctf")"; done
for ctf in "$HERE"/*; do [ "$(basename "$ctf")" = ready-go.sh ] || ln -s "$ctf" "$CT/scripts/handover/chief-kit/$(basename "$ctf")"; done
# shellcheck disable=SC2016  # the sed pattern is literal script text
sed 's/GH_READ_QUIET=1 GH="\$GH_BIN"/GH="$GH_BIN"/' "$SCRIPT" > "$CT/scripts/handover/chief-kit/ready-go.sh"
RG_SCRIPT="$CT/scripts/handover/chief-kit/ready-go.sh" ttrun "$tmp/ttroot" GH_STUB_READFAIL=auth STUB_FILE=scripts/check-ci.sh READY_GO_ANCHOR="$ANCHOR_CORE"
check    "8691 control without GH_READ_QUIET=1: the settings JSON is read with the warning" "$(trust_line)" "TRUST: refused list cannot parse .claude/settings.json on main"
unset RG_SCRIPT

ANCHOR_INT="$tmp/anchor-int"
cp -R "$ANCHOR" "$ANCHOR_INT"
cp "$HERE/../../lib/interaction-gate.sh" "$ANCHOR_INT/scripts/lib/interaction-gate.sh"
mkdir -p "$ANCHOR_INT/scripts/handover/chief-kit"
: > "$ANCHOR_INT/scripts/handover/chief-kit/go.sh"
sed 's/^INTERACTION_GATE=.*/INTERACTION_GATE=shadow/' "$HERE/../../lib/interaction-gate.sh" > "$ANCHOR_INT/scripts/lib/interaction-gate.sh"
check "RG1 interaction anchor: the shadow phase line is explicit" "$(grep -c '^INTERACTION_GATE=shadow$' "$ANCHOR_INT/scripts/lib/interaction-gate.sh")" "1"
git -C "$ANCHOR_INT" remote set-url origin https://github.com/o/r.git
git -C "$ANCHOR_INT" config "url.$tmp/origin.git.insteadOf" https://github.com/o/r.git
cat > "$ANCHOR_INT/scripts/handover/chief-kit/current-base-interaction.sh" <<'IHELPER'
#!/usr/bin/env bash
case "${STUB_INTERACTION:-refuse}" in
    ok) printf 'INTERACTION base=%s class=DISJOINT proof=-\n' "$(git -C "$(dirname "$0")/../../.." ls-remote origin refs/heads/main | cut -f1)"; exit 0 ;;
    needs-proof) printf 'INTERACTION-REFUSED reason=needs-proof\nNEXT: bash scripts/handover/chief-kit/current-base-interaction.sh prove %s %s\n' "$2" "$3"; exit 1 ;;
    *) printf 'INTERACTION-REFUSED reason=interaction\nNEXT: bash scripts/handover/chief-kit/current-base-interaction.sh prove %s %s\n' "$2" "$3"; exit 1 ;;
esac
IHELPER
READY_CHECK_ANCHOR="$ANCHOR_INT" STUB_BASE=main STUB_INTERACTION=refuse run --contract yes --to worker --token tok 77 "$SHA"
check    "interaction shadow: a refused status never fails the READY" "$RC" "0"
contains "interaction shadow: the WARN line names the cause" "$OUT" "[WARN] 19. interaction (shadow): interaction"
contains "interaction shadow: ready-go gives advice before the go.sh line" "$OUT" "ADVICE: interaction with main (interaction) - no step before the merge; optional: bash scripts/handover/chief-kit/current-base-interaction.sh prove 77 $SHA"
lacks    "interaction shadow: ready-go asks for no step" "$OUT" "NEXT: interaction with main"
contains "interaction shadow: the go.sh line still follows" "$OUT" "NEXT: bash scripts/handover/chief-kit/go.sh --contract yes 77 $SHA"
READY_CHECK_ANCHOR="$ANCHOR_INT" STUB_BASE=main STUB_INTERACTION=ok run --contract yes --to worker --token tok 77 "$SHA"
check    "interaction pass: exit 0" "$RC" "0"
contains "interaction pass: item 19 reports the class" "$OUT" "[PASS] 19. interaction: ok class=DISJOINT"
lacks    "interaction pass: ready-go adds no interaction NEXT" "$OUT" "NEXT: interaction with main"
READY_CHECK_ANCHOR="$ANCHOR_INT" STUB_BASE=release STUB_INTERACTION=refuse run --contract yes --to worker --token tok 77 "$SHA"
lacks    "interaction scope: a non-default base prints no interaction line" "$OUT" "19. interaction"
READY_CHECK_ANCHOR="$ANCHOR_INT" STUB_BASE=main STUB_INTERACTION=needs-proof run --contract yes --to worker --token tok 77 "$SHA"
check    "RG2 shadow: a needs-proof status never fails the READY" "$RC" "0"
contains "RG2 shadow: the advice names prove" "$OUT" "ADVICE: interaction with main (needs-proof) - no step before the merge; optional: bash scripts/handover/chief-kit/current-base-interaction.sh prove 77 $SHA"
sed 's/^INTERACTION_GATE=.*/INTERACTION_GATE=enforce/' "$HERE/../../lib/interaction-gate.sh" > "$ANCHOR_INT/scripts/lib/interaction-gate.sh"
check "RG1 interaction anchor: the enforce phase line is explicit" "$(grep -c '^INTERACTION_GATE=enforce$' "$ANCHOR_INT/scripts/lib/interaction-gate.sh")" "1"
READY_CHECK_ANCHOR="$ANCHOR_INT" STUB_BASE=main STUB_INTERACTION=needs-proof run --contract yes --to worker --token tok 77 "$SHA"
check    "RG2 enforce: a needs-proof status fails the READY" "$RC" "4"
contains "RG2 enforce: the FAIL line names item 19" "$OUT" "[FAIL] 19. interaction: needs-proof"
contains "RG2 enforce: the INTERACTION-NEXT line names prove" "$OUT" "INTERACTION-NEXT: bash scripts/handover/chief-kit/current-base-interaction.sh prove 77 $SHA"
READY_CHECK_ANCHOR="$ANCHOR_INT" STUB_BASE=main STUB_INTERACTION=refuse run --contract yes --to worker --token tok 77 "$SHA"
check    "interaction enforce: a refused status fails the READY" "$RC" "4"
contains "interaction enforce: the FAIL line names the cause" "$OUT" "[FAIL] 19. interaction: interaction"
lacks    "interaction enforce: no GO line" "$OUT" "SENDMESSAGE"

R13=$(ready_pass_proof "$READY_REPO" "$SHA" refactor) || { echo "FAIL: ready_pass_proof" >&2; exit 1; }
F13=$(ready_pass_proof "$READY_REPO" "$SHA" fix) || { echo "FAIL: ready_pass_proof" >&2; exit 1; }
X13=$(ready_pass_proof "$READY_REPO" "$SHA" $'refactor\textra') || { echo "FAIL: ready_pass_proof" >&2; exit 1; }
D13=$(ready_pass_commit "$READY_REPO" "$R13" "$READY_PASS_PROOF") || { echo "FAIL: ready_pass_commit" >&2; exit 1; }
U13=$(ready_pass_commit "$READY_REPO" "$R13" scripts/x.sh x) || { echo "FAIL: ready_pass_commit" >&2; exit 1; }
ready_pass_ledger "$READY_REPO" "$R13" "$F13" "$X13" "$D13" "$U13"
r13_run() { READY_STUB_HEAD="$1" run --contract yes --to worker --token tok 77 "$1"; }
r13_run "$R13"
contains "13383 a new refactoring script: REFACTOR-PROOF yes" "$OUT" "REFACTOR-PROOF: yes"
contains "13383 ...because the header was read" "$OUT" "NOTE refactor proof: $READY_PASS_PROOF says # verify: refactor"
contains "13383 ready-go prints the judge road for it" "$OUT" "NEXT: refactoring proof, or none could be ruled out - no plain GO"
lacks    "13383 ...and no GO line" "$OUT" "SENDMESSAGE to="
r13_run "$F13"
contains "13383 a fix proof script: REFACTOR-PROOF no" "$OUT" "REFACTOR-PROOF: no"
header_fn() { sed -n '/^print_header() {$/,/^}$/p' "$1"; }
h13=$(header_fn "$HERE/ready-check.sh")
if [ -n "$h13" ] && [ "$h13" = "$(header_fn "$HERE/../../evidence/record.sh")" ]; then
    echo "ok - 13383 the ready check reads a header as record.sh does"
else
    echo "FAIL - 13383 the ready check reads a header as record.sh does: the two print_header functions differ"; fails=$((fails+1))
fi
printf '# verify: refactor\n# mutate: scripts/x.sh::a\n# mutate: scripts/x.sh::a\n' > "$tmp/dup-target.sh"
if (eval "$h13"; print_header "$tmp/dup-target.sh") >/dev/null 2>&1; then
    echo "FAIL - 13674 the ready check refuses a doubled mutate target"; fails=$((fails+1))
else
    echo "ok - 13674 the ready check refuses a doubled mutate target"
fi
mkdir -p "$tmp/grepfail"
# shellcheck disable=SC2016
printf '#!/bin/sh\ncase "$1:$*" in -qx:*refactor*) exit 2 ;; esac\nexec %s "$@"\n' "$(command -v grep)" > "$tmp/grepfail/grep"
chmod +x "$tmp/grepfail/grep"
PATH="$tmp/grepfail:$PATH" r13_run "$F13"
contains "13383 a header that cannot be searched: REFACTOR-PROOF yes" "$OUT" "REFACTOR-PROOF: yes"
r13_run "$X13"
contains "13383 a script whose header cannot be parsed: REFACTOR-PROOF yes" "$OUT" "REFACTOR-PROOF: yes"
contains "13383 ...and the NOTE names it" "$OUT" "NOTE refactor proof: cannot parse the header of $READY_PASS_PROOF"
git push -q origin "+$R13:refs/heads/main"
r13_run "$U13"
contains "13383 an unchanged refactoring script of the title's ticket: REFACTOR-PROOF yes" "$OUT" "REFACTOR-PROOF: yes"
READY_STUB_TITLE='fix(x): ['"$KP"'-2]['"$KP"'-1] t (#1)' r13_run "$U13"
contains "13383 the second of two title tickets: REFACTOR-PROOF yes" "$OUT" "REFACTOR-PROOF: yes"
READY_STUB_TITLE='chore(deps): bump x' r13_run "$U13"
contains "13383 a title without a ticket adds no script: REFACTOR-PROOF no" "$OUT" "REFACTOR-PROOF: no"
r13_run "$D13"
contains "13383 a removed refactoring script: REFACTOR-PROOF no" "$OUT" "REFACTOR-PROOF: no"
git push -q origin "+$(git rev-parse "$SHA^"):refs/heads/main"

echo
[ "$fails" -eq 0 ] && { echo "test-ready-go: all passed"; exit 0; }
echo "test-ready-go: $fails FAILED"
exit 1
