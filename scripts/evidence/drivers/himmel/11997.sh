#!/usr/bin/env bash
# evidence: a worker starts with one worker-start.sh call that takes the queue lock and writes one LIVE bullet, and the preface orders that call instead of three hand steps
# not-shown: the real bank read (a stub answers PROCEED, the sandbox has no network) and the permission rows
# not-shown: the startup turn count of real workers and whether a launched worker is prompted (the live proof after merge)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
w="$(mktemp -d "${HOME:?}/ev-11997.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

preface="docs/handover/worker-preface.md"
echo "the preface's 'Before you start' section"
sed -n '/^## Before you start/,/^## How you work/p' "$preface"
grep -qF 'scripts/handover/worker-start.sh' "$preface" || fail "the preface does not name worker-start.sh"
[ -f scripts/handover/worker-start.sh ] || fail "worker-start.sh does not exist"

anchor="$w/anchor" work="$w/work" hroot="$w/handovers"
mkdir -p "$anchor" "$hroot" || fail "fixture folders"
cp -R scripts "$anchor/" || fail "fixture copy"
printf '#!/bin/sh\necho PROCEED\n' > "$anchor/scripts/lib/usage-preflight.sh" || fail "preflight stub"
for repo in "$anchor" "$work"; do
    git init -q "$repo" || fail "fixture repo"
    git -C "$repo" -c user.email=a@b -c user.name=a commit -q --allow-empty -m base || fail "fixture commit"
done
doc="$hroot/N1-doc.md"
printf '# doc\n\nRETASK token\n\n## Results\n' > "$doc"
export HANDOVER_DIR="$hroot"
base="$(git -C "$work" rev-parse HEAD)"

echo "one call from the worker's own repository"
(cd "$work" && bash "$anchor/scripts/handover/worker-start.sh" "$doc" "$base" effort=medium model=claude-sonnet-5-5) > "$w/out" 2>&1
rc=$?
sed "s|$w|<scratch>|g" "$w/out"
[ "$rc" -eq 0 ] || fail "the call exited $rc"
sed -n '/^## Results/,$p' "$doc"
[ "$(grep -c ' LIVE — started' "$doc")" -eq 1 ] || fail "the doc does not hold exactly one LIVE bullet"

echo "a second call while the lock is held"
(cd "$work" && bash "$anchor/scripts/handover/worker-start.sh" "$doc" "$base" effort=medium model=claude-sonnet-5-5) > "$w/again" 2>&1
rc=$?
echo "exit code: $rc"
[ "$rc" -ne 0 ] || fail "a held lock was taken twice"
[ "$(grep -c ' LIVE — started' "$doc")" -eq 1 ] || fail "a refused call wrote a bullet"
echo "EVIDENCE-CLAIM holds"
exit 0
