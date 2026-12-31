#!/usr/bin/env bash
# evidence: a round start on a 100-line change that gained a 300-line proof script is not stopped by the growth breaker, the proof script is in the increment the reviewers read, and a program that grows by 220 lines is still stopped.
# verify: fix
# mutate: scripts/cr/review-round.sh::scripts/evidence/drivers/*) return 0 ;;
# not-shown: the live /pr-check panel, and the tests and fixtures exclusions, which the unit suite covers
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-14231.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/fh" "$w/bin"
export HOME="$w/fh" GIT_CONFIG_GLOBAL="$w/fh/.gitconfig" GIT_CONFIG_NOSYSTEM=1
unset DBUS_SESSION_BUS_ADDRESS CR_LEDGER
git config --global user.name t
git config --global user.email t
git config --global init.defaultBranch main

cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "${2:-}" in
    'repos/{owner}/{repo}') echo main ;;
    'repos/{owner}/{repo}/compare/'*) echo ahead ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$w/bin/gh"
export PATH="$w/bin:$PATH"

rr="$src/scripts/cr/review-round.sh"
la="$src/scripts/cr/ledger-append.sh"
[ -f "$rr" ] && [ -f "$la" ] || fail "setup: no review-round.sh or ledger-append.sh"

repo="$w/repo"
git init -q "$repo" || fail "setup: repo"
cd "$repo" || fail "setup: cd"
git commit -q --allow-empty -m seed || fail "setup: seed"
base="$(git rev-parse HEAD)"
grow() {
    mkdir -p "$(dirname "$1")"
    awk -v n="$2" 'BEGIN { for (i = 1; i <= n; i++) print "line " i }' >> "$1"
    { git add "$1" && git commit -q -m "grow $1 by $2"; } || fail "setup: commit"
    h="$(git rev-parse HEAD)"
}
start() {
    bash "$rr" start --branch "$b" --head "$h" --base-sha "$base" >"$w/out" 2>"$w/err"
    rc=$?
    echo "   exit $rc"
    sed -n 's/.*\(SCOPE-GROWTH BREAKER\)/\1/p' "$w/err" | sed 's#(.*)##' | cut -c1-160 | sed 's#^#   #'
}
first_round() {
    b="feat/$1"
    git checkout -q -b "$b" "$base" || fail "setup: branch"
    grow lib/a.sh 100
    start
    [ "$rc" -eq 0 ] || fail "setup: round 1 exited $rc"
    bash "$la" avail --branch "$b" --head "$h" --model codex --status ok >/dev/null 2>&1 || fail "setup: avail"
}

proof=scripts/evidence/drivers/himmel/1.sh

echo "== 1. a 100-line change gains a 300-line proof script, then round 2 starts"
first_round proof
grow "$proof" 300
start
proof_rc=$rc
listed=""
read -r _ kind from <"$w/out"
if [ "$kind" = increment ]; then
    listed="$(git diff --name-only "$from" "$h")"
    echo "   in the increment: $listed"
fi

echo
echo "== 2. the same change gains a 300-line proof script and 220 program lines"
first_round program
grow "$proof" 300
grow lib/a.sh 220
start
program_rc=$rc

bad=""
[ "$proof_rc" -eq 0 ] || bad="$bad proof-script-start-exit-$proof_rc-not-0"
[ "$listed" = "$proof" ] || bad="$bad proof-script-not-in-the-increment"
[ "$program_rc" -eq 8 ] || bad="$bad program-growth-exit-$program_rc-not-8"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
