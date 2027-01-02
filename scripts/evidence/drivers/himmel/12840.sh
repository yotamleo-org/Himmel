#!/usr/bin/env bash
# evidence: taking the review lock removes a dead-PID CodeRabbit snapshot worktree, its branch and an unregistered husk, and keeps a live-PID snapshot
# verify: fix
# mutate: scripts/cr/coderabbit-local.mjs::reapSnapshots(root, stateDir);
set -u
# not-shown: a live CodeRabbit CLI review (https://docs.coderabbit.ai/cli/reference.md); the CLI is stubbed. Also not shown: macOS, and a snapshot a process still holds open

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
tree="$PWD"
[ -f "$tree/scripts/cr/coderabbit-local.mjs" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-12840.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/h"
own="$w/own"
state="$w/state"
mkdir -p "$w/bin" "$state" "$own/scripts" || fail "fixture folders"
cp -R "$tree/scripts/cr" "$tree/scripts/guardrails" "$tree/scripts/lib" "$tree/scripts/lanes" "$tree/scripts/models" "$own/scripts/" || fail "fixture copy"

cat > "$w/bin/coderabbit" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = usage ]; then
    echo '{"type":"status","phase":"usage","includedReviews":{"state":"available","remaining":5}}'
    exit 0
fi
echo '{"type":"complete","status":"review_completed","findings":0}'
STUB
chmod +x "$w/bin/coderabbit" || fail "fixture stub"
export PATH="$w/bin:$PATH"

g() { git -C "$own" -c user.name=t -c user.email=t "$@"; }
{ git init -q -b main "$own" && g add -A && g commit -qm base && g checkout -qb feat; } || fail "fixture repo"
echo change > "$own/a.txt"
{ g add a.txt && g commit -qm change; } || fail "fixture commit"
g remote add origin "https://github.com/yotamleo-org/Himmel.git" || fail "fixture origin"  # env-literal-ok: fixture identity of the one repo the adapter accepts
head=$(g rev-parse --short=12 HEAD) || fail "fixture head"

true & dead=$!
wait "$dead"
gone="$head-$dead-1"
live="$head-$$-1"
husk="$state/snapshot-$head-$dead-2"
g worktree add -q -b "coderabbit-local/$gone" "$state/snapshot-$gone" || fail "dead snapshot"
g worktree add -q -b "coderabbit-local/$live" "$state/snapshot-$live" || fail "live snapshot"
mkdir "$husk" || fail "husk"

rc=0
node --input-type=module -e 'const [cwd, stateDir, adapter] =process.argv.slice(1); const { run } = await import(adapter); process.exit(run({ cwd, stateDir, base: "main" }).outcome === "completed" ? 0 : 1);' \
    "$own" "$state" "$own/scripts/cr/coderabbit-local.mjs" || rc=$?
echo "review: exit $rc"
[ "$rc" = 0 ] || fail "the review did not complete"

there() { if [ -e "$1" ]; then echo present; else echo gone; fi; }
has() { if g rev-parse -q --verify "refs/heads/coderabbit-local/$1" >/dev/null; then echo present; else echo gone; fi; }
echo "dead snapshot: $(there "$state/snapshot-$gone"), its branch: $(has "$gone")"
echo "husk: $(there "$husk")"
echo "live snapshot: $(there "$state/snapshot-$live"), its branch: $(has "$live")"
[ "$(there "$state/snapshot-$gone")$(has "$gone")$(there "$husk")" = gonegonegone ] || fail "a dead-PID leftover survived"
[ "$(there "$state/snapshot-$live")$(has "$live")" = presentpresent ] || fail "a live-PID snapshot was touched"
echo "EVIDENCE-CLAIM holds"
