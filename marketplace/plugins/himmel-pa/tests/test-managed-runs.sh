#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+, node, git.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
PKG="$(cd "$HERE/.." && pwd)"
TOP="$(git -C "$PKG" rev-parse --show-toplevel)"
FAIL=0
fail() { echo "FAIL: $1" >&2; FAIL=1; }

WORK="$(mktemp -d "${TMPDIR:-.}/himmel-pa-r44.XXXXXX")" || { echo "FAIL: scratch dir" >&2; exit 2; }
cleanup() { exec 7<&- 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT

node --test "$HERE/test-managed-runs.mjs" || fail "node suite"

REAL_STATE="$(node -e 'process.stdout.write(require("os").userInfo().homedir)')/.local/state/himmel"
REAL_RUN="/run/user/$(id -u)/himmel"
snapshot() {
  node -e '
    const fs = require("fs");
    for (const dir of process.argv.slice(1)) {
      try {
        const st = fs.statSync(dir);
        console.log(dir, st.mtimeMs, fs.readdirSync(dir).join(","));
      } catch (error) {
        console.log(dir, "absent");
      }
    }
  ' "$REAL_STATE" "$REAL_RUN"
}
BEFORE_REAL="$(snapshot)"

entry_check() {
  local file="$1" runner="$2" out rc line pid waited timedout=0
  rm -rf "${WORK:?}/home" "${WORK:?}/run" "${WORK:?}/stdin"
  mkdir -p "$WORK/home" "$WORK/run"
  mkfifo "$WORK/stdin"
  exec 7<>"$WORK/stdin"
  printf 'sentinel\n' >&7
  HOME="$WORK/home" XDG_RUNTIME_DIR="$WORK/run" "$runner" "$file" <&7 >"$WORK/entry.out" 2>&1 &
  pid=$!
  waited=0
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge 50 ]; then
      kill "$pid" 2>/dev/null
      timedout=1
      fail "R44 $file did not exit within 10 seconds"
      break
    fi
    sleep 0.2
    waited=$((waited + 1))
  done
  wait "$pid" 2>/dev/null
  rc=$?
  out="$(cat "$WORK/entry.out")"
  rm -f "$WORK/entry.out"
  [ "$timedout" -eq 1 ] || [ "$rc" -eq 0 ] || fail "R44 $file exited $rc"
  [ -z "$out" ] || fail "R44 $file printed output"
  line=""
  read -r -t 2 -u 7 line || true
  [ "$line" = "sentinel" ] || fail "R44 $file read stdin"
  exec 7<&-
  [ -z "$(find "$WORK/home" "$WORK/run" -mindepth 1 2>/dev/null)" ] || fail "R44 $file left a file or socket"
}

for src in "$PKG"/src/*.mjs; do
  [ -e "$src" ] || continue
  entry_check "$src" node
  count="$(grep -c 'realFs' "$src")"
  case "$count" in 0|2) ;; *) fail "R54 $src binds realFs $count times" ;; esac
  if grep -nE "from '(node:)?fs(/promises)?'|node:fs/promises|require\(|createRequire|import\(" "$src" | grep -vE "^[0-9]+:import \* as realFs from 'node:fs';$" >/dev/null; then
    fail "R54 $src names a file API outside realFs"
  fi
done
for src in "$PKG"/src/*.py; do
  [ -e "$src" ] || continue
  entry_check "$src" python3
done

[ "$(snapshot)" = "$BEFORE_REAL" ] || fail "R44 the real managedPaths directories changed"

git -C "$TOP" grep -nE "(import|from|require).*himmel-pa/src" -- . ":!marketplace/plugins/himmel-pa" >/dev/null
case "$?" in
  1) ;;
  0) fail "R44 an import of himmel-pa/src exists outside the package" ;;
  *) fail "R44 git grep could not run" ;;
esac

if [ -e "$HERE/test_broker.py" ]; then
  python3 -m unittest discover -s "$HERE" -p 'test_broker.py' || fail "python suite"
fi

[ "$FAIL" -eq 0 ] || exit 1
echo "himmel-pa suites passed"
