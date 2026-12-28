#!/usr/bin/env bash
# evidence: a packet whose real use is a help call, a test suite, an effect missing from the log or a free-word waiver is refused; one that started the feature goes through.
# verify: feature
# mutate: scripts/cr/real-use.py::faults += command_faults(commands)
# not-shown: a live judge subagent (https://docs.claude.com/en/docs/claude-code/sub-agents) or a real review panel; the check itself is started, no model is asked
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || exit 2
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY
# shellcheck source=scripts/lib/prim.sh
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
w=$(cd "$w" && pwd) || exit 2
trap 'rm -rf "$w" 2>/dev/null' EXIT
mkdir -p "$w/h" "$w/repo/scripts/cr" "$w/repo/docs" || exit 2
cp scripts/cr/real-use.py "$w/repo/scripts/cr/" || exit 2
export HOME="$w/h"

cd "$w/repo" || exit 2
git init -q -b main . || exit 2
git config user.email t@t && git config user.name t && git config commit.gpgsign false || exit 2
printf 'review-packet.md\n' > .gitignore
git add -A && git commit -q -m base || exit 2
git checkout -q -b feat && printf 'echo ok\n' > scripts/x.sh || exit 2
git add scripts/x.sh && git commit -q -m feature || exit 2
head=$(git rev-parse HEAD) || exit 2
printf 'run of %s\nthe tool printed the new line\n' "$head" > "$w/use.log" || exit 2

packet() {
    printf '## real use\nmachine: a test machine\ncommand: %s\nlog: %s\neffect: it printed the new line.\nseen: %s\n' "$1" "$w/use.log" "$2" > review-packet.md
}

ask() {
    python3 -I scripts/cr/real-use.py --head "$head" --branch feat > "$w/ask.out" 2>&1
    rc=$?
}

refused() {
    ask
    printf '%s: rc=%s\n' "$1" "$rc"
    if [ "$rc" != 1 ] || ! grep -qF -- "$2" "$w/ask.out"; then
        fail "$1 was not refused"
    fi
}

packet 'bash scripts/x.sh --help' 'printed the new line'
refused 'a help call' 'is a help call'
packet 'bash scripts/test-x.sh' 'printed the new line'
refused 'a test suite' 'runs a test suite'
packet 'bash scripts/x.sh' 'printed something else'
refused 'an effect the log does not show' 'does not show'
printf 'real use: none, because the machine was busy\n' > review-packet.md
refused 'a waiver in free words' 'takes one of'

packet 'bash scripts/x.sh' 'printed the new line'
ask
printf 'a packet of a real use: rc=%s\n' "$rc"
[ "$rc" = 0 ] || fail "a complete packet was refused"
echo 'EVIDENCE-CLAIM holds'
