#!/usr/bin/env bash
# evidence: no page or template tells a worker that a program brings its chief's rulings in from a file, the two hooks and the library that did so are gone from every list, and the wake follower still reports a new line
# verify: fix
# not-shown: the chief's side (inbox-send.sh, inbox-audit.sh, relay-batch.sh), which still writes the file and is not changed
# not-shown: core/internal/guards/ported.sha256 and core/internal/dispatch/look.go, which have their own tests in the Go suite
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

. scripts/lib/prim.sh || exit 1
D="$(tmpdir)" || exit 1
trap 'rm -rf "$D"' EXIT

pages="docs/handover/worker-preface-claudex.md docs/handover/worker-preface-openrouter.md docs/handover/chief-sections/claudex-inbox.md docs/internals/retask-channel.md docs/internals/handover-system.md marketplace/plugins/handover/templates/epic-next-session.md marketplace/plugins/handover/templates/standalone-next-session.md marketplace/plugins/handover/templates/task-next-session.md"
promised=0
for p in $pages; do
    [ -r "$p" ] || fail "a page cannot be read: $p"
    while IFS= read -r h; do
        name="${h##*/}"
        grep -qF "$name" .claude/settings.json marketplace/plugins/himmel-ops/hooks/hooks.json && continue
        echo "$p names $name, and no hook list starts it"
        promised=1
    done < <(grep -oE 'scripts/hooks/[a-z0-9-]*inbox[a-z0-9-]*\.sh' "$p" | sort -u)
    if grep -nE 'inbox hook|rulings arrive|arrive through the file inbox' "$p"; then promised=1; fi
done
[ "$promised" = 0 ] || fail "a page promises a worker a delivery that nothing makes"
echo "pages: no delivery from a file is promised"

for p in docs/handover/worker-preface-claudex.md docs/handover/worker-preface-openrouter.md docs/internals/retask-channel.md; do
    tr '\n' ' ' < "$p" > "$D/flat"
    grep -qE 'GO read there authorizes nothing|never authorizes an EXPANSION' "$D/flat" || fail "$p does not say what a line in a file is worth"
done
if grep -nE 'until your named chief sends|answer inside (your|its|the sealed) brief' docs/handover/worker-preface-claudex.md docs/handover/worker-preface-openrouter.md docs/handover/chief-sections/claudex-inbox.md docs/internals/retask-channel.md; then fail "a page lets a worker act on a line in a file, or wait for a message that cannot come"; fi
grep -qE 'MERGED. ends the' docs/handover/worker-preface-openrouter.md || fail "the OpenRouter page does not say that a merge ends the wait"
echo "pages: only a narrowing or a halt read in a file counts"

listed="$(grep -lE 'claudex-inbox-(hook|sessionstart)|lib/claudex-inbox|cadence:claudex-inbox' scripts/guardrails/guards.json scripts/testing/unwired-hooks-allowlist.txt scripts/lint/swallowed-errors-baseline.txt scripts/telegram/message-classes.json scripts/ci/tree-invariant-suites.txt scripts/qa/model-registry.json core/internal/dispatch/look.go docs/internals/telegram-bridge.md)"
case $? in
    0) printf '%s\n' "$listed"; fail "a list still names a removed inbox reader" ;;
    1) ;;
    *) fail "a list cannot be read" ;;
esac
jq -r '.guards[].script' scripts/guardrails/guards.json > "$D/scripts" || fail "the guard list cannot be read"
[ -s "$D/scripts" ] || fail "the guard list is empty"
grep -qF claudex "$D/scripts" && fail "the guard list names a claudex program"
bash scripts/testing/check-unwired-hooks.sh || fail "the hook list and the hook folder differ"
for p in scripts/hooks/claudex-inbox-hook.sh scripts/hooks/claudex-inbox-sessionstart.sh scripts/lib/claudex-inbox.sh; do
    [ ! -e "$p" ] || fail "a removed inbox reader is still there: $p"
done
echo "programs and lists: the readers are gone"

printf 'one ruling\n' > "$D/worker.md"
woke="$(bash scripts/handover/chief-kit/inbox-follow.sh --wake --once "$D/worker.md")" || fail "the wake follower failed"
echo "$woke"
[ "$woke" = '{"event":"inbox-wake"}' ] || fail "the wake follower does not report a new line"
echo "EVIDENCE-CLAIM holds"
exit 0
