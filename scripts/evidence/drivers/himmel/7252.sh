#!/usr/bin/env bash
# evidence: bulk-call.sh --cancel finds the task-lock holder without flock on the PATH and without /proc (lsof stands in), signals only that holder, and refuses a pid that merely sits in the pid file.
# not-shown: the real API call and the /proc branch of a Linux host (the driver runs a copy of the tree with /proc/ renamed, so every host takes the no-procfs path); the full bulk-call suite covers both
# mutate: scripts/api-lane/bulk-call.sh:72
set -u
repo="$PWD"
[ -f "$repo/scripts/api-lane/bulk-call.sh" ] || { echo "setup: bulk-call.sh is absent"; exit 2; }
w="$(mktemp -d "${HOME:?}/himmel_tmp/ev-7252.XXXXXX" 2>/dev/null || { mkdir -p "$HOME/himmel_tmp" && mktemp -d "$HOME/himmel_tmp/ev-7252.XXXXXX"; })" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
bin="$w/bin"; mkdir -p "$bin"
for t in bash cat dirname basename readlink perl lsof sed head sleep pgrep ps awk tr wc mkdir chmod rm date stat id uname mktemp grep kill env df mount cut sort find ls mv cp touch printf node; do
  [ "$t" = lsof ] && [ -x /usr/sbin/lsof ] && continue
  p="$(command -v "$t" 2>/dev/null)" && [ -x "$p" ] && ln -s "$p" "$bin/$t"
done
holder="" other=""
trap 'kill "$holder" "$other" 2>/dev/null; rm -rf "$w"' EXIT
export PATH="$bin" HIMMEL_TMP_ROOT="$w"
[ -z "$(command -v flock)" ] || { echo "setup: flock is still on the PATH"; exit 2; }
fb="$repo/scripts/lib/flock-fallback/flock"
tree="$w/tree"
{ mkdir -p "$tree" && cp -R "$repo/scripts" "$tree/"; } || { echo "setup: cannot copy scripts/"; exit 2; }
bc="$tree/scripts/api-lane/bulk-call.sh"
sed 's#/proc/#/noproc/#g' "$repo/scripts/api-lane/bulk-call.sh" > "$bc" || { echo "setup: cannot hide /proc"; exit 2; }
root="$(cd "$w" && pwd -P)/claude-$(id -u)"; mkdir -p "$root"; chmod 700 "$root"
id=ev7252
mkdir -p "$root/bulk-$id"
bash -c 'exec 9>"$1"; "$2" -n 9 || exit 1; echo $$ > "$3"; exec sleep 60' _ "$root/bulk-$id.lock" "$fb" "$root/bulk-$id/pid" &
holder=$!; disown "$holder"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$root/bulk-$id/pid" ] && break; sleep 1; done
[ -s "$root/bulk-$id/pid" ] || { echo "setup: the holder never took the lock"; exit 2; }
bad=""
echo "== a pid-file pid that is NOT the lock holder"
sleep 60 & other=$!; disown "$other"
echo "$other" > "$root/bulk-$id/pid"
out="$(bash "$bc" --cancel "$id" 2>&1)"; rc=$?
printf '%s\n' "$out" | sed "s|$w|<scratch>|g;s/^/   /"
echo "   exit $rc, bystander alive: $(kill -0 "$other" 2>/dev/null && echo yes || echo no)"
[ "$rc" = 3 ] && [[ $out == *"not the lock holder"* ]] && kill -0 "$other" 2>/dev/null || bad="$bad bystander-signalled-or-wrong-exit"
echo "== the real holder"
echo "$holder" > "$root/bulk-$id/pid"
bash "$bc" --cancel "$id" 2>&1 | sed "s|$w|<scratch>|g;s/^/   /"; rc=${PIPESTATUS[0]}
sleep 1
echo "   exit $rc, holder alive: $(kill -0 "$holder" 2>/dev/null && echo yes || echo no)"
[ "$rc" = 0 ] && ! kill -0 "$holder" 2>/dev/null || bad="$bad holder-not-cancelled"
if [ -z "$bad" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails:$bad"; exit 1
