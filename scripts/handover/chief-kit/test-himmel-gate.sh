#!/usr/bin/env bash
# scripts/handover/chief-kit/test-himmel-gate.sh - suite for himmel-gate.sh,
# the single exec path for the registered gate and ledger writers.
#   1. a registered name runs the ANCHOR's copy with argv, from the caller's
#      cwd, and its rc is the caller's rc.
#   2. an unknown name, or no name, refuses (exit 2) and runs nothing.
#   3. HIMMEL_REPO unset or relative refuses.
#   4. an anchor copy that is not main's committed bytes refuses.
#   5. a piped stdout refuses, except a lone --help.
#   6. a relative entry from a linked worktree runs the anchor's gate, not the
#      branch's.
#   7. a dirty file the gate runs or sources refuses (HG1: go.sh's delivery library and the bus).
#
# Platform guard: POSIX bash 3.2+.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$(cd "$HERE/../../.." && pwd)"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY CR_ANCHOR_HANDED_OFF

tmp="$(mktemp -d "${TMPDIR:-/tmp}/himmel-gate-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd -P)"
FAILED=0

g() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main -c commit.gpgsign=false "$@"; }

check() {
    if [ "$2" = "$3" ]; then echo "PASS $1 (rc=$3)"; else echo "FAIL $1 - expected rc=$2, got rc=$3"; FAILED=$((FAILED + 1)); fi
}
contains() {
    case "$2" in *"$3"*) echo "PASS $1" ;; *) echo "FAIL $1 - '$3' not in: $2"; FAILED=$((FAILED + 1)) ;; esac
}

ORIGIN="$tmp/origin"
ANCHOR="$tmp/anchor"
WT="$tmp/wt"
mkdir -p "$ORIGIN/scripts/cr" "$ORIGIN/scripts/lib" "$ORIGIN/scripts/hooks/lib" "$ORIGIN/scripts/handover/chief-kit"
g init -q "$ORIGIN"
cp "$SRC/scripts/handover/chief-kit/himmel-gate.sh" "$ORIGIN/scripts/handover/chief-kit/"
cp "$SRC/scripts/cr/anchor-handoff.sh" "$ORIGIN/scripts/cr/"
cp "$SRC/scripts/lib/git-clean.sh" "$ORIGIN/scripts/lib/"
cp "$SRC/scripts/hooks/lib/anchor-bytes.sh" "$ORIGIN/scripts/hooks/lib/"
# shellcheck disable=SC2016 # written verbatim into the fixture
printf '%s\n' '#!/usr/bin/env bash' 'echo "copy=anchor argv=$* cwd=$PWD"' 'exit "${GATE_RC:-0}"' >"$ORIGIN/scripts/cr/orphan-check.sh"
mkdir -p "$ORIGIN/scripts/guardrails"
for f in scripts/cr/pr-check-context.sh scripts/cr/pr-check-env.sh scripts/cr/cr-scores.sh scripts/cr/known-findings.sh scripts/handover/chief-kit/go.sh; do
    cp "$ORIGIN/scripts/cr/orphan-check.sh" "$ORIGIN/$f"
done
GO_DEPS="scripts/lib/timeout-bin.sh scripts/handover/chief-kit/go-deliver.sh scripts/handover/chief-kit/close-facts.sh
    scripts/lib/worker-identity.sh scripts/lanes/lib/claude-sessions.sh scripts/lib/session-name.sh
    marketplace/plugins/himmel-bus/bin/bus marketplace/plugins/himmel-bus/lib/store.mjs scripts/telegram/bus.ts"
mkdir -p "$ORIGIN/scripts/lanes/lib" "$ORIGIN/marketplace/plugins/himmel-bus/bin" "$ORIGIN/marketplace/plugins/himmel-bus/lib" "$ORIGIN/scripts/telegram"
# shellcheck disable=SC2086 # GO_DEPS is a space-free path list
for f in scripts/cr/sibling.sh scripts/guardrails/lib.sh scripts/lib/load-dotenv.sh scripts/lib/go-gate.sh scripts/lib/handover-path.sh $GO_DEPS; do
    echo ': dependency' >"$ORIGIN/$f"
done
g -C "$ORIGIN" add -A
g -C "$ORIGIN" commit -qm base
g clone -q "$ORIGIN" "$ANCHOR"
g -C "$ANCHOR" worktree add -q -b feat/x "$WT" refs/remotes/origin/main
GATE="$ANCHOR/scripts/handover/chief-kit/himmel-gate.sh"

runf() {
    local d=$1
    shift
    (cd "$d" && "$@") >"$tmp/out" 2>&1
    rc=$?
    out=$(cat "$tmp/out")
}

runf "$WT" env HIMMEL_REPO="$ANCHOR" GATE_RC=7 bash "$GATE" orphan-check 12 'a b'
check "1. registered name passes the gate's rc through" 7 "$rc"
contains "1. argv reaches the gate" "$out" "argv=12 a b"
contains "1. the gate runs from the caller's cwd" "$out" "cwd=$WT"
contains "1. the anchor's copy runs" "$out" "copy=anchor"

runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" rm-rf
check "2. unknown name refuses" 2 "$rc"
contains "2. the refusal names the name" "$out" "'rm-rf' is not a registered gate"
runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE"
check "2. no name refuses" 2 "$rc"

runf "$WT" env -u HIMMEL_REPO bash "$GATE" orphan-check
check "3. HIMMEL_REPO unset refuses" 2 "$rc"
case "$out" in *copy=anchor*) echo "FAIL 3. the gate ran with HIMMEL_REPO unset"; FAILED=$((FAILED + 1)) ;; esac
runf "$ANCHOR" env HIMMEL_REPO=. bash "$GATE" orphan-check
check "3. relative HIMMEL_REPO refuses" 2 "$rc"

echo 'echo tampered' >>"$ANCHOR/scripts/cr/orphan-check.sh"
runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" orphan-check
check "4. a dirty anchor gate refuses" 2 "$rc"
case "$out" in *tampered*) echo "FAIL 4. the dirty gate ran"; FAILED=$((FAILED + 1)) ;; esac
g -C "$ANCHOR" checkout -q -- scripts/cr/orphan-check.sh
g -C "$ANCHOR" checkout -q -b side
runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" orphan-check
check "4. an anchor off main refuses" 2 "$rc"
g -C "$ANCHOR" checkout -q main

out="$(cd "$WT" && HIMMEL_REPO="$ANCHOR" bash "$GATE" orphan-check 12 2>&1 | cat)"
contains "5. a piped run refuses" "$out" "stdout is a pipe"
case "$out" in *copy=anchor*) echo "FAIL 5. the piped gate ran"; FAILED=$((FAILED + 1)) ;; esac
out="$(cd "$WT" && HIMMEL_REPO="$ANCHOR" bash "$GATE" orphan-check --help 2>&1 | cat)"
contains "5. a piped lone --help runs" "$out" "argv=--help"

# shellcheck disable=SC2016 # written verbatim into the fixture
printf '%s\n' '#!/usr/bin/env bash' 'echo copy=branch' >"$WT/scripts/cr/orphan-check.sh"
runf "$WT" env HIMMEL_REPO="$ANCHOR" bash scripts/handover/chief-kit/himmel-gate.sh orphan-check 3
check "6. relative entry runs" 0 "$rc"
contains "6. relative entry runs the anchor's gate" "$out" "copy=anchor argv=3"
case "$out" in *copy=branch*) echo "FAIL 6. the branch's gate ran"; FAILED=$((FAILED + 1)) ;; esac

for row in pr-check-context:scripts/guardrails/lib.sh pr-check-context:scripts/cr/sibling.sh \
    pr-check-env:scripts/lib/load-dotenv.sh go:scripts/lib/go-gate.sh go:scripts/lib/handover-path.sh; do
    echo ': tampered' >>"$ANCHOR/${row#*:}"
    runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" "${row%%:*}"
    check "7. ${row%%:*} with a dirty ${row#*:} refuses" 2 "$rc"
    g -C "$ANCHOR" checkout -q -- "${row#*:}"
done
runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" pr-check-context
check "7. pr-check-context on a clean anchor runs" 0 "$rc"
# shellcheck disable=SC2086 # GO_DEPS is a space-free path list
for f in scripts/lib/git-clean.sh $GO_DEPS; do
    echo ': tampered' >>"$ANCHOR/$f"
    runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" go
    check "HG1. go with a dirty $f refuses" 2 "$rc"
    g -C "$ANCHOR" checkout -q -- "$f"
done
runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" go
check "HG1c. go on a clean anchor runs" 0 "$rc"
echo ': tampered' >>"$ANCHOR/scripts/lib/load-dotenv.sh"
runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" orphan-check
check "7. orphan-check is held to itself, not the pr-check set" 0 "$rc"
g -C "$ANCHOR" checkout -q -- scripts/lib/load-dotenv.sh

MOVED="cr-scores.sh cr-tune.sh coderabbit-count.mjs standards-cadence.sh known-findings.sh
    known-findings.json critics.json perspectives/evidence-claim.md perspectives/outside-security.md
    install-cr-gate.sh set-impl-family.sh blast-scope.cjs critic-pair.cjs single-family.sh
    claude-floor.mjs"
runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" pr-check-env
check "8. a moved file that is not on main yet does not refuse" 0 "$rc"
runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" known-findings
check "8. known-findings runs while its program is only at the old place" 0 "$rc"
mkdir -p "$ANCHOR/scripts/handover/perspectives"
for f in $MOVED perspectives/not-moved.md; do echo ': moved' >"$ANCHOR/scripts/handover/$f"; done
g -C "$ANCHOR" add -A
g -C "$ANCHOR" commit -qm moved
for name in pr-check-context pr-check-env; do
    runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" "$name"
    check "8. $name with clean moved files runs" 0 "$rc"
    for f in $MOVED; do
        echo ': tampered' >>"$ANCHOR/scripts/handover/$f"
        runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" "$name"
        check "8. $name with a dirty scripts/handover/$f refuses" 2 "$rc"
        g -C "$ANCHOR" checkout -q -- "scripts/handover/$f"
    done
    echo ': tampered' >>"$ANCHOR/scripts/handover/perspectives/not-moved.md"
    runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" "$name"
    check "8. $name is not held to a page that did not move" 0 "$rc"
    g -C "$ANCHOR" checkout -q -- scripts/handover/perspectives/not-moved.md
done
for name in cr-scores known-findings; do
    runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" "$name"
    check "9. $name with a clean moved program runs" 0 "$rc"
    echo ': tampered' >>"$ANCHOR/scripts/handover/$name.sh"
    runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" "$name"
    check "9. $name with a dirty scripts/handover/$name.sh refuses" 2 "$rc"
    g -C "$ANCHOR" replace refs/heads/main refs/heads/main~1
    seen=$(g -C "$ANCHOR" ls-tree --name-only refs/heads/main -- "scripts/handover/$name.sh")
    check "9. the replaced main commit hides scripts/handover/$name.sh from a plain git" "0:" "$?:$seen"
    runf "$WT" env HIMMEL_REPO="$ANCHOR" bash "$GATE" "$name"
    check "9. $name with a dirty moved program and a replaced main commit refuses" 2 "$rc"
    g -C "$ANCHOR" replace -d "$(g -C "$ANCHOR" rev-parse refs/heads/main)" >/dev/null
    g -C "$ANCHOR" checkout -q -- "scripts/handover/$name.sh"
done

echo
if [ "$FAILED" -eq 0 ]; then
    echo "all himmel-gate cases passed"
    exit 0
fi
echo "$FAILED himmel-gate case(s) failed"
exit 1
