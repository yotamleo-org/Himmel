#!/usr/bin/env bash
# evidence: bulk-call.sh --cancel refuses a pid that only has the task lock file open, and without /proc it stops the real lock holder through a request file and signals no pid from the pid file.
# not-shown: the real API call (the no-procfs half runs a copy of the tree with /proc/ renamed and a stub launcher) and a real macOS host; the full bulk-call suite covers the call paths
# mutate: scripts/api-lane/bulk-call.sh:68
set -u
repo="$PWD"
[ -f "$repo/scripts/api-lane/bulk-call.sh" ] || { echo "setup: bulk-call.sh is absent"; exit 2; }
w="$(mktemp -d "${HOME:?}/himmel_tmp/ev-7252.XXXXXX" 2>/dev/null || { mkdir -p "$HOME/himmel_tmp" && mktemp -d "$HOME/himmel_tmp/ev-7252.XXXXXX"; })" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
bin="$w/bin"; mkdir -p "$bin"
for t in bash cat dirname basename readlink perl sed head sleep pgrep ps awk tr wc mkdir chmod rm date stat id uname mktemp grep kill env df mount cut sort find ls mv cp touch printf node timeout setsid; do
  p="$(command -v "$t" 2>/dev/null)" && [ -x "$p" ] && ln -s "$p" "$bin/$t"
done
holder="" other="" run="" third=""
trap 'kill "$holder" "$other" "$run" "$third" 2>/dev/null; rm -rf "$w"' EXIT
export PATH="$bin" HIMMEL_TMP_ROOT="$w"
[ -z "$(command -v flock)" ] || { echo "setup: flock is still on the PATH"; exit 2; }
fb="$repo/scripts/lib/flock-fallback/flock"
bc="$repo/scripts/api-lane/bulk-call.sh"
root="$(cd "$w" && pwd -P)/claude-$(id -u)"; mkdir -p "$root"; chmod 700 "$root"
id=ev7252
mkdir -p "$root/bulk-$id"
bash -c 'exec 9>"$1"; "$2" -n 9 || exit 1; echo $$ > "$3"; exec sleep 60' _ "$root/bulk-$id.lock" "$fb" "$root/bulk-$id/pid" &
holder=$!; disown "$holder"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$root/bulk-$id/pid" ] && break; sleep 1; done
[ -s "$root/bulk-$id/pid" ] || { echo "setup: the holder never took the lock"; exit 2; }
bad=""
echo "== a pid that has the lock file open on fd 9 but does not hold the lock"
bash -c 'exec 9<"$1"; : > "$2"; exec sleep 60' _ "$root/bulk-$id.lock" "$w/opened" & other=$!; disown "$other"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$w/opened" ] && break; sleep 1; done
[ -e "$w/opened" ] || { echo "setup: the bystander never opened the lock file"; exit 2; }
echo "$other" > "$root/bulk-$id/pid"
out="$(bash "$bc" --cancel "$id" 2>&1)"; rc=$?
printf '%s\n' "$out" | sed "s|$w|<scratch>|g;s/^/   /"
sleep 1
echo "   exit $rc, bystander alive: $(kill -0 "$other" 2>/dev/null && echo yes || echo no)"
[ "$rc" = 3 ] && [[ $out == *"not the lock holder"* ]] && kill -0 "$other" 2>/dev/null || bad="$bad bystander-signalled-or-wrong-exit"
echo "== the real holder"
echo "$holder" > "$root/bulk-$id/pid"
bash "$bc" --cancel "$id" 2>&1 | sed "s|$w|<scratch>|g;s/^/   /"; rc=${PIPESTATUS[0]}
sleep 1
echo "   exit $rc, holder alive: $(kill -0 "$holder" 2>/dev/null && echo yes || echo no)"
[ "$rc" = 0 ] && ! kill -0 "$holder" 2>/dev/null || bad="$bad holder-not-cancelled"
echo "== without /proc: a real running call, with another pid written into its pid file"
tree="$w/tree"
{ mkdir -p "$tree" && cp -R "$repo/scripts" "$tree/"; } || { echo "setup: cannot copy scripts/"; exit 2; }
nbc="$tree/scripts/api-lane/bulk-call.sh"
sed 's#/proc/#/noproc/#g' "$repo/scripts/api-lane/bulk-call.sh" > "$nbc" || { echo "setup: cannot hide /proc"; exit 2; }
printf '#!/usr/bin/env bash\n: > "%s"\nexec sleep 60\n' "$w/called" > "$tree/scripts/api-lane/claude-api.sh"
echo 'an unquoted expansion' > "$w/class.md"
echo "$w/class.md" > "$w/paths.txt"
id=ev7252b
bash "$nbc" --task-id "$id" --class-file "$w/class.md" --paths-file "$w/paths.txt" --model claude-haiku-5-5 --max-budget-usd 0.05 --timeout 40 > "$w/run.out" 2>&1 &
run=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$w/called" ] && [ -s "$root/bulk-$id/pid" ] && break; sleep 1; done
[ -e "$w/called" ] || { sed "s|$w|<scratch>|g;s/^/   /" "$w/run.out"; echo "setup: the call never started"; exit 2; }
sleep 60 & third=$!; disown "$third"
echo "$third" > "$root/bulk-$id/pid"
bash "$nbc" --cancel "$id" 2>&1 | sed "s|$w|<scratch>|g;s/^/   /"; rc=${PIPESTATUS[0]}
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do kill -0 "$run" 2>/dev/null || break; sleep 1; done
alive="$(kill -0 "$run" 2>/dev/null && echo yes || echo no)"
status="$(grep -o '"status": *"[A-Z]*"' "$root/bulk-$id/bulk-$id.json" 2>/dev/null)"
echo "   cancel exit $rc, call still running: $alive, artifact $status"
echo "   pid-file process alive: $(kill -0 "$third" 2>/dev/null && echo yes || echo no)"
[ "$rc" = 0 ] && [ "$alive" = no ] && [[ $status == *CANCELLED* ]] || bad="$bad call-not-cancelled-without-proc"
kill -0 "$third" 2>/dev/null || bad="$bad pid-file-process-signalled"
if [ -z "$bad" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails:$bad"; exit 1
