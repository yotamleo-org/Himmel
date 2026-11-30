#!/usr/bin/env bash
set -u
unset KILL_TREE_SWEEPS KILL_TREE_MAX_DEPTH

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
KILL_TREE_LIB="$REPO/scripts/lib/kill-tree.sh"
MARK="$$"
# shellcheck source=/dev/null
. "$REPO/scripts/lib/himmel-tmp.sh"
W="$(himmel_tmp_mkdir test-kill-tree)" || exit 1
ROOT=""
PASS=0
FAIL=0

cleanup() {
  [ -z "$ROOT" ] || kill -KILL "$ROOT" 2>/dev/null || true
  pkill -KILL -f "sleep 600\.$MARK$" 2>/dev/null || true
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

sleepers() {
  local out rc
  out="$(pgrep -f "sleep 600\.$MARK$" 2>/dev/null)"
  rc=$?
  if [ "$rc" -gt 1 ]; then echo pgrep-error; return; fi
  printf '%s' "$out" | grep -c .
}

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
if [ "$BEFORE" -gt 0 ] 2>/dev/null; then BEFORE=many; fi
check "forker tree is live before the kill (sleepers exist)" "many" "$BEFORE"

# shellcheck source=/dev/null
. "$KILL_TREE_LIB"
kill_tree "$ROOT"
sleep 1

check "kill_tree returns with the root dead" "dead" \
  "$(if kill -0 "$ROOT" 2>/dev/null; then echo alive; else echo dead; fi)"
check "no late-forked sleeper survives a stopped tree" "0" "$(sleepers)"

mkdir "$W/fake" || exit 1
cat > "$W/fake/ps" <<'EOF'
#!/usr/bin/env bash
n=$(( $(cat "$FAKE_N" 2>/dev/null || echo 0) + 1 )) # read-sink-ok: scratch folder this test made
echo "$n" > "$FAKE_N"
f="$FAKE_DIR/t$n"
[ -f "$f" ] || f="$FAKE_DIR/t4"
cat "$f" # read-sink-ok: scratch folder this test made
EOF
chmod +x "$W/fake/ps"
sleep 600.$MARK & PID_R=$!
sleep 600.$MARK & PID_A=$!
sleep 600.$MARK & PID_B=$!
printf '%s 1\n' "$PID_R" > "$W/fake/t1"
printf '%s 1\n%s %s\n' "$PID_R" "$PID_A" "$PID_R" > "$W/fake/t2"
printf '%s 1\n%s %s\n%s %s\n' "$PID_R" "$PID_A" "$PID_R" "$PID_B" "$PID_A" > "$W/fake/t3"
cp "$W/fake/t3" "$W/fake/t4"
( PATH="$W/fake:$PATH" FAKE_DIR="$W/fake" FAKE_N="$W/fake/n" kill_tree "$PID_R" )
sleep 0.5
check "a pid first seen in the third snapshot is still stopped and killed" "dead" \
  "$(if kill -0 "$PID_B" 2>/dev/null; then echo alive; else echo dead; fi)"
check "the fake ps was read until a pass found nothing new" "4" "$(cat "$W/fake/n")"

echo "kill-tree rows: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
