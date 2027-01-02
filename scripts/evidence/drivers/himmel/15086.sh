#!/usr/bin/env bash
# evidence: no live file names the unused program that should choose models, its GitHub job, its queue entry and its weekly updates are gone, and a change in the program that stays still starts its Go tests, in a pull request and in the queue
# verify: fix
# mutate: scripts/ci/pick-tests.sh::if (path ~ /^core\//) pick("go:core", "go code changed: " path)
# not-shown: a real run of the merge queue on GitHub
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

if [ ! -e .git ]; then
    { git init -q . && git add -Af . && git -c user.name=ev -c user.email=ev -c commit.gpgsign=false commit -qm tree; } || fail "no git checkout"
fi
name=controlplane
hits="$(git grep -lF -e "$name" -e "Control plane" -- . ':!docs/decisions' ':!docs/releases' ':!docs/migration' ':!*CHANGELOG*' ':!scripts/evidence/drivers')"
case $? in
    1) echo "live files that name it: none" ;;
    0) echo "live files that name it: $(printf '%s\n' "$hits" | wc -l | tr -d ' ')"; fail "the program, or a list that names it, is still there" ;;
    *) fail "the files cannot be searched" ;;
esac
drivers="$(git grep -lF "$name/" -- scripts/evidence/drivers ':!scripts/evidence/drivers/himmel/*086.sh')"
[ -z "$drivers" ] || fail "a recorded proof still needs the program"

picked="$(bash scripts/ci/pick-tests.sh core/internal/cli/main.go 2>&1)" || fail "the picker of tests gives no answer"
echo "a pull request that changes core/: $(printf '%s\n' "$picked" | cut -f1 | grep '^go:' | tr '\n' ' ')"
printf '%s\n' "$picked" | cut -f1 | grep -qx go:core || fail "a change in core/ starts no Go tests"

. scripts/lib/prim.sh || fail "scripts/lib/prim.sh is missing"
box="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$box"' EXIT
git clone -q --shared . "$box/repo" || fail "no copy of the repository"
g() { git -C "$box/repo" -c user.name=ev -c user.email=ev -c commit.gpgsign=false "$@"; }
echo new > "$box/repo/core/new.go"
g add -A
g commit -q --no-verify -m change || fail "no made-up change"
read -ra checks <<< "$(sed -n 's/.*touched\.sh "[$]BASE" \(.*\) > .*/\1/p' .github/workflows/queue-touched.yml)"
[ "${#checks[@]}" -gt 0 ] || fail "the queue asks for no checks"
touched="$(cd "$box/repo" && bash scripts/ci/touched.sh HEAD^1 "${checks[@]}" 2>&1)" || { echo "$touched"; fail "the queue gets no answer"; }
echo "the queue, for the same change: $(printf '%s' "$touched" | tr '\n' ' ')"
[ "$touched" = core=true ] || fail "the queue does not start the checks of core/"
echo "EVIDENCE-CLAIM holds"
