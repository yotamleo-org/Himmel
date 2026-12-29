#!/usr/bin/env bash
# evidence: bulk-call.sh --cancel stops the real lock holder through a request directory, signals no pid from the pid file, and refuses a FIFO or symlink at the request path.
# not-shown: the real API call (a copy of the tree runs with a stub launcher); the full bulk-call suite covers the call paths
# mutate: scripts/api-lane/bulk-call.sh::mkdir "$req" 2>/dev/null || { [ -d "$req" ] && [ ! -L "$req" ]; }
# billed-exempt: claude-api.sh is only overwritten with a stub in a scratch copy of the tree; no real call
set -u
repo="$PWD"
[ -f "$repo/scripts/api-lane/bulk-call.sh" ] || { echo "setup: bulk-call.sh is absent"; exit 2; }
w="$(mktemp -d "${HOME:?}/himmel_tmp/ev-7252.XXXXXX" 2>/dev/null || { mkdir -p "$HOME/himmel_tmp" && mktemp -d "$HOME/himmel_tmp/ev-7252.XXXXXX"; })" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
bin="$w/bin"; mkdir -p "$bin"
for t in bash cat dirname basename readlink perl sed head sleep pgrep ps awk tr wc mkdir chmod rm date stat id uname mktemp grep kill env df mount cut sort find ls mv cp touch printf node timeout setsid mkfifo ln; do
  p="$(command -v "$t" 2>/dev/null)" && [ -x "$p" ] && ln -s "$p" "$bin/$t"
done
holder="" other="" run="" third=""
trap 'kill "$holder" "$other" "$run" "$third" 2>/dev/null; rm -rf "$w"' EXIT
export PATH="$bin" HIMMEL_TMP_ROOT="$w"
[ -z "$(command -v flock)" ] || { echo "setup: flock is still on the PATH"; exit 2; }
fb="$repo/scripts/lib/flock-fallback/flock"
root="$(cd "$w" && pwd -P)/claude-$(id -u)"; mkdir -p "$root"; chmod 700 "$root"
tree="$w/tree"
{ mkdir -p "$tree" && cp -R "$repo/scripts" "$tree/"; } || { echo "setup: cannot copy scripts/"; exit 2; }
bc="$tree/scripts/api-lane/bulk-call.sh"
stub="$tree/scripts/api-lane/claude-api.sh"
{ rm -f "$stub" && printf '#!/usr/bin/env bash\n: > %q\nexec sleep 60\n' "$w/called" > "$stub" && chmod +x "$stub"; } || { echo "setup: cannot stub claude-api.sh"; exit 2; }
echo 'an unquoted expansion' > "$w/class.md"
echo "$w/class.md" > "$w/paths.txt"
show() { local l; while IFS= read -r l || [ -n "$l" ]; do printf '   %s\n' "${l//"$w"/<scratch>}"; done; }
bad=""
echo "== a real running call; its pid file names another process that has the lock file open on fd 9"
id=ev7252
bash "$bc" --task-id "$id" --class-file "$w/class.md" --paths-file "$w/paths.txt" --model claude-haiku-5-5 --max-budget-usd 0.05 --timeout 40 > "$w/run.out" 2>&1 &
run=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$w/called" ] && [ -s "$root/bulk-$id/pid" ] && break; sleep 1; done
[ -e "$w/called" ] || { show < "$w/run.out"; echo "setup: the call never started"; exit 2; }
bash -c 'exec 9<"$1"; : > "$2"; exec sleep 60' _ "$root/bulk-$id.lock" "$w/opened" & other=$!; disown "$other"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$w/opened" ] && break; sleep 1; done
[ -e "$w/opened" ] || { echo "setup: the bystander never opened the lock file"; exit 2; }
echo "$other" > "$root/bulk-$id/pid"
bash "$bc" --cancel "$id" 2>&1 | show; rc=${PIPESTATUS[0]}
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do kill -0 "$run" 2>/dev/null || break; sleep 1; done
alive="$(kill -0 "$run" 2>/dev/null && echo yes || echo no)"
status="$(grep -o '"status": *"[A-Z]*"' "$root/bulk-$id/bulk-$id.json" 2>/dev/null)"
echo "   cancel exit $rc, call still running: $alive, artifact $status"
echo "   pid-file process alive: $(kill -0 "$other" 2>/dev/null && echo yes || echo no)"
[ "$alive" = yes ] || run=""
[ "$rc" = 0 ] && [ "$alive" = no ] && [[ $status == *CANCELLED* ]] || bad="$bad call-not-cancelled"
kill -0 "$other" 2>/dev/null || bad="$bad pid-file-process-signalled"
echo "== a FIFO, then a symlink, already at the request path"
id=ev7252b
mkdir -p "$root/bulk-$id"
echo run-1 > "$root/bulk-$id/run.id"
bash -c 'exec 9>"$1"; "$2" -n 9 || exit 1; : > "$3"; exec sleep 60' _ "$root/bulk-$id.lock" "$fb" "$w/held" & holder=$!; disown "$holder"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$w/held" ] && break; sleep 1; done
[ -e "$w/held" ] || { echo "setup: the holder never took the lock"; exit 2; }
for kind in fifo symlink; do
  if [ "$kind" = fifo ]; then mkfifo "$root/bulk-$id/cancel.run-1"; else ln -s "$w" "$root/bulk-$id/cancel.run-1"; fi || { echo "setup: cannot plant the $kind"; exit 2; }
  bash "$bc" --cancel "$id" > "$w/cancel.out" 2>&1 & third=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$third" 2>/dev/null || break; sleep 1; done
  if kill -0 "$third" 2>/dev/null; then kill "$third"; rc=blocked; else wait "$third"; rc=$?; fi
  show < "$w/cancel.out"
  echo "   $kind: exit $rc"
  [ "$rc" = 3 ] && grep -q 'cannot request cancel' "$w/cancel.out" || bad="$bad $kind-not-refused"
  third=""
  rm -f "$root/bulk-$id/cancel.run-1"
done
if [ -z "$bad" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails:$bad"; exit 1
