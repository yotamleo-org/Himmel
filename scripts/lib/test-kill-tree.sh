#!/usr/bin/env bash
# test-kill-tree.sh. kill_tree on a REAL nested process tree that keeps forking
# while it is being killed (a synthetic `ps` table cannot reproduce the
# reparent-to-init escape). Run: bash scripts/lib/test-kill-tree.sh
set -u

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
KILL_TREE_LIB="$REPO/scripts/lib/kill-tree.sh"
MARK="$$"
W="$(mktemp -d "${TMPDIR:-/tmp}/test-kill-tree.XXXXXX")" || exit 1
ROOT=""
PASS=0
FAIL=0

cleanup() {
  [ -z "$ROOT" ] || kill -CONT "$ROOT" 2>/dev/null || true
  pkill -CONT -f "sleep 600\.$MARK" 2>/dev/null || true
  pkill -KILL -f "sleep 600\.$MARK" 2>/dev/null || true
  [ -z "$ROOT" ] || kill -KILL "$ROOT" 2>/dev/null || true
  rm -rf "$W"
}
trap cleanup EXIT

check() {
  if [ "$2" = "$3" ]; then
    PASS=$((PASS + 1)); echo "PASS - $1"
  else
    FAIL=$((FAIL + 1)); echo "FAIL - $1 (expected '$2', got '$3')"
  fi
}

sleepers() { pgrep -f "sleep 600\.$MARK" 2>/dev/null | wc -l | tr -d ' '; }

cat > "$W/forker.sh" <<EOF
#!/usr/bin/env bash
i=0
while [ "\$i" -lt 4000 ]; do
  sleep 600.$MARK &
  sleep 0.005
  i=\$((i + 1))
done
EOF
bash "$W/forker.sh" &
ROOT=$!
sleep 0.5

BEFORE="$(sleepers)"
if [ "$BEFORE" -gt 0 ]; then BEFORE=many; fi
check "forker tree is live before the kill (sleepers exist)" "many" "$BEFORE"

# shellcheck source=/dev/null
. "$KILL_TREE_LIB"
kill_tree "$ROOT"
sleep 1

check "kill_tree returns with the root dead" "dead" \
  "$(if kill -0 "$ROOT" 2>/dev/null; then echo alive; else echo dead; fi)"
check "no late-forked sleeper survives a stopped tree" "0" "$(sleepers)"

echo "kill-tree rows: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
