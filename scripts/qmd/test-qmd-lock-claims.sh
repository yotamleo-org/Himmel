#!/usr/bin/env bash
# Promise: of two callers that claim a qmd lock at the same moment, one gets in, also where mkdir says yes to both.
# race LABEL LOCK SITE ALIVE PROGRAM...: CACHE in PROGRAM is the folder with the locks; SITE holder is LOCK itself, clear the guard for removing it once its holder is dead.
# selector: names ensure-qmd-daemon.sh qmd-daemon-switch.sh qmd-embed-model.sh testlib-late-mkdir.sh
set -uo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
plugin="$repo_root/marketplace/plugins/qmd/scripts"
# shellcheck source=scripts/lib/testlib-late-mkdir.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/testlib-late-mkdir.sh"
work="$(mktemp -d -t qmd-lock-claims.XXXXXX)" || exit 1
trap 'kill "$server" 2>/dev/null; rm -rf "$work"' EXIT
sleep 600 &
server=$!
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; }

stubs="$work/stubs"
mkdir -p "$stubs"
stub() { { printf '#!/usr/bin/env bash\n'; cat; } > "$stubs/$1"; chmod +x "$stubs/$1"; }
stub inside <<'EOF_STUB'
echo in >> "$S/$1.been"
: > "$S/$1.in.$$"
for i in $(seq 300); do
  set -- "$1" "$S/$1".in.*
  if [ "$#" -gt 2 ]; then : > "$S/$1.overlap"; break; fi
  if [ "$i" -gt 30 ] && { [ "$MODE" != late ] || [ -e "$S/lost" ]; }; then break; fi
  sleep 0.1
done
"$REAL_RM" -f "$S/$1.in.$$"
EOF_STUB
stub qmd <<'EOF_STUB'
inside holder
EOF_STUB
stub pgrep <<'EOF_STUB'
inside holder
EOF_STUB
stub sqlite3 <<'EOF_STUB'
exit 0
EOF_STUB
stub systemctl <<'EOF_STUB'
exit 1
EOF_STUB
stub curl <<'EOF_STUB'
[ "$ALIVE" = 1 ] || exit 7
printf '{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"qmd","version":"2.5.2"}}}'
EOF_STUB
stub ps <<'EOF_STUB'
case "$*" in
  *rss=*) echo '7340032 10:00:00 bun /x/qmd.js mcp --http --port 8181' ;;
  *etime=*) echo '10:00:00 bun /x/qmd.js mcp --http --port 8181' ;;
  *) inside holder; echo 'sleep 600' ;;
esac
EOF_STUB
stub setsid <<'EOF_STUB'
"$REAL_RM" -rf "$LOCK"
EOF_STUB
stub cat <<'EOF_STUB'
case "$*" in */recycle.stamp) [ ! -d "$LOCK" ] || inside holder ;; esac
exec "$REAL_CAT" "$@"
EOF_STUB
stub rmdir <<'EOF_STUB'
"$REAL_RMDIR" "$@" && exit 0
[ "$1" != "$CONTESTED" ] || [ ! -d "$1" ] || : > "$S/lost"
exit 1
EOF_STUB
stub date <<'EOF_STUB'
if [ "$*" = +%s ] && [ "$MODE" = slow ] && [ ! -d "$LOCK" ]; then echo 1; exit 0; fi
exec "$REAL_DATE" "$@"
EOF_STUB
stub head <<'EOF_STUB'
case "$*" in */mcp.pid) if [ -d "$LOCK" ]; then "$REAL_CAT" "$LOCK/at" > "$S/at"; inside holder; exit 0; fi ;; esac
exec "$REAL_HEAD" "$@"
EOF_STUB
stub rm <<'EOF_STUB'
if [ "$*" = "-rf $LOCK" ] && [ "$("$REAL_CAT" "$LOCK/pid" 2>/dev/null)" = 2147483646 ]; then inside clear; fi
exec "$REAL_RM" "$@"
EOF_STUB

real_rm="$(type -P rm)" real_cat="$(type -P cat)" real_head="$(type -P head)" real_rmdir="$(type -P rmdir)" real_date="$(type -P date)"
call() {
  env -i HOME="$d/home" TMPDIR="$d" S="$d" LOCK="$lock" REAL_RM="$real_rm" REAL_CAT="$real_cat" REAL_HEAD="$real_head" \
    REAL_RMDIR="$real_rmdir" REAL_DATE="$real_date" MODE="$mode" CONTESTED="$cache/$contested" \
    ALIVE="$alive" QMD_DAEMON_OFF_FLAG="${off_flag:-$d/home/off}" QMD_MCP_URL=http://127.0.0.1:9/mcp QMD_WAIT_TRIES=1 QMD_STALE_LOCK_WAIT=15 \
    PATH="$d/bin:$stubs:$PATH" bash "$@"
}

race() {
  local label="$1" name="$2" site="$3" alive="$4" mode d lock contested cache met i
  shift 4
  for mode in once late; do
    new_home "$name"
    contested="$name"
    if [ "$site" = clear ]; then
      contested="$name.reclaim"
      mkdir "$lock"
      echo 2147483646 > "$lock/pid"
    fi
    late_mkdir "$d/bin" "$contested" "$mode" || fail "$label, $mode mkdir: stand-in mkdir"
    local pids=()
    for i in 1 2; do
      if [ "$i" = 2 ] && [ -n "$rival" ]; then
        off_flag="$d/never-off" call "$rival" > "$d/out.$i" 2>&1 &
      else
        call "${@//CACHE/$cache}" > "$d/out.$i" 2>&1 &
      fi
      pids+=($!)
    done
    wait "${pids[@]}"
    for _ in $(seq 50); do [ -e "$lock" ] || break; sleep 0.1; done
    met=$(find "$d/bin" -name 'looked.*' | grep -c .)
    if [ "$met" -ge 2 ] && [ -s "$d/$site.been" ]; then
      pass "$label, $mode mkdir: two callers claim it at the same moment"
    else
      fail "$label, $mode mkdir: no race: $met met, $(cat "$d"/out.?)"
    fi
    if [ -e "$d/$site.overlap" ]; then
      fail "$label, $mode mkdir: both got in"
    elif [ "$mode" = late ] && [ ! -e "$d/lost" ]; then
      fail "$label, $mode mkdir: no caller stepped back"
    else
      pass "$label, $mode mkdir: one of two gets in"
    fi
    if [ ! -e "$lock" ] && [ ! -e "$lock.reclaim" ]; then
      pass "$label, $mode mkdir: nothing is left behind"
    else
      fail "$label, $mode mkdir: left $(ls -A "$cache"); $(cat "$d"/out.?)"
    fi
  done
}

beside_start() {
  local rival="$plugin/ensure-qmd-daemon.sh"
  race "$@"
}

new_home() {
  d="$(mktemp -d "$work/race.XXXXXX")" || exit 1
  cache="$d/home/.cache/qmd"
  lock="$cache/$1"
  mkdir -p "$cache" "$d/bin"
  echo "$server" > "$cache/mcp.pid"
  touch -t 202001010000 "$cache/mcp.pid"
  : > "$cache/index.sqlite"; : > "$cache/copy.sqlite"; : > "$cache/stamp"
}

slow_start() {
  local mode=slow contested=recycle.lock alive=0 d cache lock at
  new_home recycle.lock
  call "$plugin/ensure-qmd-daemon.sh" --recycle-if-stale "$cache/stamp" > "$d/out" 2>&1
  at="$(cat "$d/at" 2>/dev/null)"
  if [ "${at:-0}" -gt 1 ]; then
    pass 'restart after a build: a pause before the lock is taken does not make it look old'
  else
    fail "restart after a build: the new lock says '$at', $(cat "$d/out")"
  fi
}

unwritable() {
  local label="$1" mode=once contested=embed-swap.lock alive=0 d cache lock
  shift
  new_home embed-swap.lock
  cat > "$d/bin/mkdir" <<EOF_STUB
#!/usr/bin/env bash
[ "\$1" != "$lock" ] || exit 0
exec "$(type -P mkdir)" "\$@"
EOF_STUB
  chmod +x "$d/bin/mkdir"
  call "${@//CACHE/$cache}" > "$d/out" 2>&1
  if grep -q 'nobody holds it' "$d/out" && [ ! -e "$d/holder.been" ]; then
    pass "$label: a lock that cannot be written is not blamed on another program"
  else
    fail "$label: a lock that cannot be written: $(cat "$d/out")"
  fi
}

rival=''
races=()
side() { "$@" > "$work/races.${#races[@]}" 2>&1 & races+=($!); }
side race 'start' embed-swap.lock holder 0 "$plugin/ensure-qmd-daemon.sh"
side race 'start, old lock' embed-swap.lock clear 0 "$plugin/ensure-qmd-daemon.sh"
side race 'off' embed-swap.lock holder 0 "$plugin/qmd-daemon-switch.sh" off
side race 'off, old lock' embed-swap.lock clear 0 "$plugin/qmd-daemon-switch.sh" off
side race 'swap' embed-swap.lock holder 0 "$repo_root/scripts/luna/qmd-embed-model.sh" swap --copy CACHE/copy.sqlite
side race 'swap, old lock' embed-swap.lock clear 0 "$repo_root/scripts/luna/qmd-embed-model.sh" swap --copy CACHE/copy.sqlite
side race 'restart over the memory limit' recycle.lock holder 1 "$plugin/ensure-qmd-daemon.sh"
side race 'restart after a build' recycle.lock holder 0 "$plugin/ensure-qmd-daemon.sh" --recycle-if-stale CACHE/stamp
side beside_start 'swap beside a start' embed-swap.lock holder 0 "$repo_root/scripts/luna/qmd-embed-model.sh" swap --copy CACHE/copy.sqlite
side beside_start 'off beside a start' embed-swap.lock holder 0 "$plugin/qmd-daemon-switch.sh" off
side slow_start
side unwritable start "$plugin/ensure-qmd-daemon.sh"
side unwritable swap "$repo_root/scripts/luna/qmd-embed-model.sh" swap --copy CACHE/copy.sqlite

wait "${races[@]}"
cat "$work"/races.*
passed=$(cat "$work"/races.* | grep -c '^  PASS  ')
failures=$(cat "$work"/races.* | grep -c '^  FAIL  ')
echo "$passed passed, $failures failed"
[ "$failures" -eq 0 ] && [ "$passed" -eq 63 ]
