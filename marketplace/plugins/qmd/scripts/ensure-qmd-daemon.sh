#!/usr/bin/env bash
# ensure-qmd-daemon.sh - bring up the shared qmd HTTP MCP daemon if it is not
# already serving http://localhost:8181/mcp. Wired as the qmd plugin's SessionStart hook.
set -u

unit_url="${QMD_MCP_URL:-}"
QMD_MCP_URL="${QMD_MCP_URL:-http://localhost:8181/mcp}"
QMD_CURL="${QMD_CURL:-curl}"
QMD_START_TIMEOUT="${QMD_START_TIMEOUT:-20}"
QMD_PS="${QMD_PS:-ps}"
QMD_RSS_CEILING_MB="${QMD_RSS_CEILING_MB:-4096}"
QMD_RECYCLE_COOLDOWN_MIN="${QMD_RECYCLE_COOLDOWN_MIN:-30}"
case "$QMD_RECYCLE_COOLDOWN_MIN" in ''|*[!0-9]*) QMD_RECYCLE_COOLDOWN_MIN=30 ;; esac
case "$QMD_RSS_CEILING_MB" in ''|*[!0-9]*) QMD_RSS_CEILING_MB=0 ;; esac
QMD_RSS_CEILING_MB=$((10#$QMD_RSS_CEILING_MB))
QMD_RECYCLE_COOLDOWN_MIN=$((10#$QMD_RECYCLE_COOLDOWN_MIN))

QMD_SYSTEMCTL="${QMD_SYSTEMCTL:-systemctl}"
QMD_UNIT_DIR="${QMD_UNIT_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user}"

QMD_INDEX_NAME="${QMD_INDEX_NAME:-index}"
case "$QMD_INDEX_NAME" in
  *[!A-Za-z0-9._-]*|'')
    echo "ensure-qmd-daemon: ERROR - QMD_INDEX_NAME must match [A-Za-z0-9._-]+, got '$QMD_INDEX_NAME'." >&2 # t13b-ok: message text only, starts nothing
    exit 1 ;;
esac
if [ "$QMD_INDEX_NAME" = index ]; then
  idx_sfx=""
  boot_unit="qmd-daemon.service"  # t13b-ok: the boot unit's name only, starts nothing
else
  idx_sfx="-$QMD_INDEX_NAME"
  boot_unit="qmd-daemon-$QMD_INDEX_NAME.service"  # t13b-ok: the boot unit's name only, starts nothing
fi
mcp_stem="mcp$idx_sfx"
shared_port=8181
url_port() {
  local h="${1#*://}" p
  h="${h%%[/?#]*}"
  h="${h##*@}"
  case "$h" in \[*) h="${h#*]}" ;; esac
  case "$h" in *:*) p="${h##*:}" ;; *) return 1 ;; esac
  case "$p" in ''|*[!0-9]*) return 1 ;; esac
  p="${p#"${p%%[!0]*}"}"
  [ -n "$p" ] && [ "${#p}" -le 5 ] && [ "$p" -le 65535 ] || return 1
  echo "$p"
}
url_port_n=""
if [ "$QMD_INDEX_NAME" != index ]; then
  if [ -z "$unit_url" ]; then
    echo "ensure-qmd-daemon: ERROR - the named index '$QMD_INDEX_NAME' needs its own QMD_MCP_URL (its own port, e.g. http://localhost:8183/mcp); the default URL is the shared server's." >&2 # t13b-ok: message text only, starts nothing
    exit 1
  fi
  url_port_n="$(url_port "$QMD_MCP_URL")" || {
    echo "ensure-qmd-daemon: ERROR - QMD_MCP_URL '$QMD_MCP_URL' must name a numeric port 1-65535 for the named index '$QMD_INDEX_NAME'." >&2 # t13b-ok: message text only, starts nothing
    exit 1
  }
  if [ "$url_port_n" -eq "$shared_port" ]; then
    echo "ensure-qmd-daemon: ERROR - the named index '$QMD_INDEX_NAME' cannot use port $shared_port, the shared server's; set QMD_MCP_URL to the index's own port." >&2 # t13b-ok: message text only, starts nothing
    exit 1
  fi
fi
boot_before="himmel-recover.service"

unit_env_line() {
  local v="$2"
  case "$v" in *[[:cntrl:]]*) echo "ensure-qmd-daemon: $1 holds a control character; not writing the boot unit" >&2; return 1 ;; esac  # t13b-ok: message text only, starts nothing
  v="${v//\\/\\\\}"; v="${v//\"/\\\"}"; v="${v//%/%%}"
  printf 'Environment="%s=%s"\n' "$1" "$v"
}

unit_env_lines() {
  local f
  [ "$QMD_INDEX_NAME" = index ] || unit_env_line QMD_INDEX_NAME "$QMD_INDEX_NAME" || return 1
  [ -z "$unit_url" ] || unit_env_line QMD_MCP_URL "$unit_url" || return 1
  for f in QMD_HTTP_TOKEN_FILE QMD_HTTP_AUTH_FILE; do
    [ -n "${!f:-}" ] || continue
    case "${!f}" in
      /*) ;;
      *) echo "ensure-qmd-daemon: $f must be an absolute path to go into the boot unit" >&2; return 1 ;;  # t13b-ok: message text only, starts nothing
    esac
    unit_env_line "$f" "${!f}" || return 1
  done
  [ -z "${QMD_WAIT_TRIES:-}" ] || case "$QMD_WAIT_TRIES" in
    *[!0-9]*) echo "ensure-qmd-daemon: QMD_WAIT_TRIES must be digits to go into the boot unit" >&2; return 1 ;;  # t13b-ok: message text only, starts nothing
    *) unit_env_line QMD_WAIT_TRIES "$QMD_WAIT_TRIES" ;;
  esac
}

off_flag_line() {
  local f="${QMD_DAEMON_OFF_FLAG:-}"
  [ -n "$f" ] && [ "$f" != "$HOME/.himmel/state/qmd-daemon.off" ] || return 0
  case "$f" in
    /*) unit_env_line QMD_DAEMON_OFF_FLAG "$f" ;;
    *) echo "ensure-qmd-daemon: QMD_DAEMON_OFF_FLAG must be an absolute path to go into the boot unit" >&2; return 1 ;;  # t13b-ok: message text only, starts nothing
  esac
}

write_boot_unit() {
  local unit="$1" exec_line="$2" env_lines="$3" stem="${1##*/}" index desc
  stem="${stem%.service}"
  index="${stem#qmd-daemon}"; index="${index#-}"
  desc="Himmel qmd search server (starts before the chief and workers)"
  [ -z "$index" ] || desc="Himmel qmd search server, $index index"
  {
    printf '[Unit]\n'
    printf 'Description=%s\n' "$desc"
    [ -n "$index" ] || printf 'Before=%s\n' "$boot_before"
    printf 'ConditionEnvironment=!QMD_DAEMON_DISABLED=1\n'  # t13b-ok: writes a unit line, starts nothing
    printf 'StartLimitIntervalSec=300\n'
    printf 'StartLimitBurst=5\n'
    printf '\n[Service]\n'
    printf 'Type=forking\n'
    printf 'PIDFile=%%t/%s.pid\n' "$stem"
    printf 'Restart=on-failure\n'
    printf 'RestartSec=5\n'
    printf 'TimeoutStartSec=120\n'
    printf 'Environment=QMD_UNIT_PIDFILE=%%t/%s.pid\n' "$stem"
    printf 'Environment=PATH=%%h/.bun/bin:/usr/local/bin:/usr/bin:/bin\n'
    [ -z "$env_lines" ] || printf '%s\n' "$env_lines"
    printf '%s\n' "ExecCondition=/bin/sh -c 'test ! -e \"\$\${QMD_DAEMON_OFF_FLAG:-\$\$HOME/.himmel/state/qmd-daemon.off}\"'"  # t13b-ok: writes a unit line, starts nothing
    printf '%s\n' "$exec_line"
    printf '\n[Install]\n'
    printf 'WantedBy=default.target\n'
  } > "$unit.$$.tmp" && mv "$unit.$$.tmp" "$unit" && return 0
  echo "ensure-qmd-daemon: cannot write $unit" >&2  # t13b-ok: message text only, starts nothing
  return 1
}

install_boot_unit() {
  local self unit env_lines off_line
  self="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/ensure-qmd-daemon.sh" || return 1  # t13b-ok: this script's own path, starts nothing
  unit="$QMD_UNIT_DIR/$boot_unit"
  env_lines="$(unit_env_lines)" || return 1
  off_line="$(off_flag_line)" || return 1
  [ -z "$off_line" ] || env_lines="${env_lines:+$env_lines
}$off_line"
  mkdir -p "$QMD_UNIT_DIR" || return 1
  write_boot_unit "$unit" "ExecStart=/usr/bin/env bash \"${self//%/%%}\"" "$env_lines" || return 1
  "$QMD_SYSTEMCTL" --user daemon-reload || { echo "ensure-qmd-daemon: systemctl --user daemon-reload failed" >&2; return 1; }  # t13b-ok: reloads unit files, starts nothing
  "$QMD_SYSTEMCTL" --user enable "$boot_unit" || { echo "ensure-qmd-daemon: systemctl --user enable $boot_unit failed" >&2; return 1; }  # t13b-ok: enables the boot unit this mode exists to install
  ! unit_loaded "$boot_unit" || hand_over "$boot_unit" || return 1
  echo "ensure-qmd-daemon: installed and enabled $unit (runs $self at login$([ "$QMD_INDEX_NAME" = index ] && echo ", before $boot_before")); re-run after the plugin path changes"  # t13b-ok: message text only, starts nothing
}

boot_show() { "$QMD_SYSTEMCTL" --user show -p "$1" --value "$2" 2>/dev/null; }

unit_loaded() {
  local dir file
  dir="$(cd -- "$QMD_UNIT_DIR" 2>/dev/null && pwd)" || return 1
  file="${dir/#\/\///}/$1"
  [ -f "$file" ] && [ "$(boot_show FragmentPath "$1")" = "$file" ]
}

server_port() {
  local index=index port="$shared_port" http=0 command="" program
  program="${1##*/}"
  case "${program%.exe}" in
    qmd) shift ;;
    bun|node) case "${2##*/}" in qmd|qmd.js) shift 2 ;; *) return 1 ;; esac ;;
    *) return 1 ;;
  esac
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --index|--port|--host)
        [ "$#" -ge 2 ] || return 1
        case "$1" in --index) index="$2" ;; --port) port="$2" ;; esac
        shift ;;
      --index=*) index="${1#*=}" ;;
      --port=*) port="${1#*=}" ;;
      --host=*) ;;
      --http) http=1 ;;
      mcp) [ -z "$command" ] || return 1; command=mcp ;;
      *) return 1 ;;
    esac
    shift
  done
  [ "$command$http" = mcp1 ] && [ "$index" = "$QMD_INDEX_NAME" ] && echo "$port"
}

server_pid() {
  { set +x; } 2>/dev/null  # other processes' arguments stay out of a trace; every caller runs this in a subshell
  local dir word
  local -a argv
  for dir in "${QMD_PROC:-/proc}"/[0-9]*; do
    [ -O "$dir" ] || continue
    argv=()
    while IFS= read -r -d '' word; do argv+=("$word"); done 2>/dev/null < "$dir/cmdline"
    [ "${#argv[@]}" -gt 1 ] && [ "$(server_port "${argv[@]}")" = "$1" ] || continue
    echo "${dir##*/}"
    return 0
  done
  return 1
}

serves_from_unit() {
  local main host="${3#*://}"
  case "$("$QMD_CURL" -g -s -m 2 "${3%%://*}://${host%%/*}/health" 2>/dev/null)" in *'"status":"ok"'*) ;; *) return 1 ;; esac
  main="$(boot_show MainPID "$1")"
  [ "$(boot_show ActiveState "$1")" = active ] && [ -n "$main" ] && [ "$(server_pid "$2")" = "$main" ]
}

wait_serving() {
  local tries
  case "${QMD_WAIT_TRIES:-}" in ''|*[!0-9]*) tries=10 ;; *) tries=$((10#$QMD_WAIT_TRIES)) ;; esac
  while :; do
    serves_from_unit "$1" "$2" "$3" && return 0
    tries=$((tries - 1))
    [ "$tries" -gt 0 ] || return 1
    sleep 1
  done
}

# The values stay in the pipe: no shell variable and no trace holds another setting of the unit.
unit_url() {
  boot_show Environment "$1" | LC_ALL=C awk '
    { s = s (NR > 1 ? "\n" : "") $0 }
    END {
      n = length(s)
      for (i = 1; i <= n + 1; i++) {
        c = substr(s, i, 1)
        if (c == "\\") { i++; w = w substr(s, i, 1) }
        else if (q != "") { if (c == q) q = ""; else w = w c }
        else if (c == "" || c == " ") {
          if (index(w, "QMD_MCP_URL=") == 1) { print substr(w, 13); exit }
          w = ""
        }
        else if (c == "\"" || c == "\047") { if (c == "\047") sub(/[$]$/, "", w); q = c }
        else w = w c
      }
    }'
}

hand_over() {
  local unit="$1" stem="${1%.service}" port="$shared_port" url pid main tasks QMD_INDEX_NAME=index
  if ! unit_loaded "$unit"; then
    echo "ensure-qmd-daemon: systemd does not use $QMD_UNIT_DIR/$unit; no server was moved" >&2  # t13b-ok: message text only, starts nothing
    return 1
  fi
  url="$(unit_url "$unit")"
  if [ "$stem" != qmd-daemon ]; then
    QMD_INDEX_NAME="${stem#qmd-daemon-}"
    port="$(url_port "$url")" || { echo "ensure-qmd-daemon: $unit names no usable QMD_MCP_URL; no server was moved" >&2; return 1; }  # t13b-ok: message text only, starts nothing
  fi
  url="${url:-http://localhost:$shared_port/mcp}"
  pid="$(server_pid "$port")"
  main="$(boot_show MainPID "$unit")"
  case "$main" in ''|0|*[!0-9]*) main="" ;; esac
  if [ -n "$main" ] && [ "${pid:-$main}" = "$main" ]; then
    wait_serving "$unit" "$port" "$url" && return 0
    pid="$main"
  fi
  tasks="$(boot_show TasksCurrent "$unit")"
  case "$tasks" in ''|0|*[!0-9]*) tasks="" ;; esac
  if [ -z "$pid$tasks" ]; then
    [ "$(boot_show SubState "$unit")" != exited ] || "$QMD_SYSTEMCTL" --user stop "$unit"  # t13b-ok: clears the stale active state of a unit with no process, starts nothing
    return
  fi
  "$QMD_SYSTEMCTL" --user restart "$unit" && wait_serving "$unit" "$port" "$url" && return 0  # t13b-ok: moves the one running qmd server of this index into its unit
  pid="$(server_pid "$port")"
  echo "ensure-qmd-daemon: $unit does not serve its index after the restart${pid:+, the server is PID $pid}. Look: journalctl --user -u $unit, then run this again" >&2  # t13b-ok: message text only, starts nothing
  return 1
}

read_older_unit() {
  local unit="$1" index="${1##*/}" f one before="Before=$boot_before"$'\n' desc="(starts before the chief and workers)"
  index="${index%.service}"; index="${index#qmd-daemon}"; index="${index#-}"
  [ -z "$index" ] || { before=""; desc=", $index index"; }
  exec_line="$(grep -m1 '^ExecStart=' "$unit")"
  env_lines=""
  for f in QMD_INDEX_NAME QMD_MCP_URL QMD_HTTP_TOKEN_FILE QMD_HTTP_AUTH_FILE QMD_WAIT_TRIES; do
    one="$(grep -m1 "^Environment=\"$f=..*\"\$" "$unit")" && env_lines="$env_lines$one"$'\n'
  done
  case "$index:$env_lines" in
    :*QMD_INDEX_NAME=*) return 1 ;;
    :*|"$index:Environment=\"QMD_INDEX_NAME=$index\""$'\n''Environment="QMD_MCP_URL='*) ;;
    *) return 1 ;;
  esac
  grep -qE '^ExecStart=/usr/bin/env bash "/([^"\\%]|%%)+/ensure-qmd-daemon\.sh"$' <<< "$exec_line" || return 1
  [ -n "$index" ] || desc=" $desc"
  printf '[Unit]\nDescription=Himmel qmd search server%s\n%s\n[Service]\nType=oneshot\nRemainAfterExit=yes\nTimeoutStartSec=120\n%s\n%s%s\n\n[Install]\nWantedBy=default.target\n' \
    "$desc" "$before" 'Environment=PATH=%h/.bun/bin:/usr/local/bin:/usr/bin:/bin' "$env_lines" "$exec_line" | cmp -s - "$unit"
}

upgrade_boot_unit() {
  local unit="$1" exec_line runs env_lines off_line=""
  if [ -L "$unit" ] || ! read_older_unit "$unit"; then
    echo "ensure-qmd-daemon: $unit is an older form with edits of its own; left alone. Replace it: --install-boot-unit" >&2  # t13b-ok: message text only, starts nothing
    return 1
  fi
  env_lines="${env_lines%$'\n'}"
  runs="${exec_line#*\"}"; runs="${runs%\"}"; runs="${runs//%%/%}"
  if ! grep -q 'QMD_UNIT_PIDFILE' "$runs" 2>/dev/null; then
    echo "ensure-qmd-daemon: $unit ran $runs, which is missing or too old; it now runs $self" >&2  # t13b-ok: message text only, starts nothing
    exec_line="ExecStart=/usr/bin/env bash \"${self//%/%%}\""
  fi
  [ -n "$manager_env" ] || off_line="$(off_flag_line)" || return 1
  [ -z "$off_line" ] || env_lines="${env_lines:+$env_lines
}$off_line"
  backup="$(mktemp "$unit.older.XXXXXX")" && cp -p "$unit" "$backup" && write_boot_unit "$unit" "$exec_line" "$env_lines"
}

upgrade_boot_units() {
  local unit rc=0 self manager_env backup i
  local -a units=() upgraded=() backups=()
  self="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/ensure-qmd-daemon.sh" || return 1  # t13b-ok: this script's own path, starts nothing
  manager_env="$("$QMD_SYSTEMCTL" --user show-environment 2>/dev/null | sed -n '/^QMD_DAEMON_OFF_FLAG=/p'; exit "${PIPESTATUS[0]}")" || { echo "ensure-qmd-daemon: the systemd user manager does not answer; no unit was changed" >&2; return 1; }  # t13b-ok: message text only, starts nothing
  for unit in "$QMD_UNIT_DIR"/qmd-daemon.service "$QMD_UNIT_DIR"/qmd-daemon-*.service; do
    if grep -qsx 'RemainAfterExit=yes' "$unit"; then
      unit_loaded "${unit##*/}" || { echo "ensure-qmd-daemon: systemd does not use $unit; left alone" >&2; rc=1; continue; }  # t13b-ok: message text only, starts nothing
      upgrade_boot_unit "$unit" || { rc=1; continue; }
      upgraded+=("$unit"); backups+=("$backup")
    fi
    ! grep -qs '^Environment=QMD_UNIT_PIDFILE=' "$unit" || units+=("$unit")
  done
  [ "${#units[@]}" -gt 0 ] || return "$rc"
  if ! "$QMD_SYSTEMCTL" --user daemon-reload; then  # t13b-ok: reloads unit files, starts nothing
    for ((i = 0; i < ${#upgraded[@]}; i++)); do mv "${backups[i]}" "${upgraded[i]}"; done
    echo "ensure-qmd-daemon: systemctl --user daemon-reload failed; the older units were put back, run this again" >&2  # t13b-ok: message text only, starts nothing
    return 1
  fi
  for ((i = 0; i < ${#upgraded[@]}; i++)); do
    echo "ensure-qmd-daemon: upgraded ${upgraded[i]}: systemd now restarts the qmd server when it dies. The older file is ${backups[i]}"  # t13b-ok: message text only, starts nothing
  done
  for unit in "${units[@]}"; do hand_over "${unit##*/}" || rc=1; done
  return "$rc"
}

boot_mono() {
  local t
  t="$(boot_show "$2" "$1")" || return 1
  case "$t" in ''|*[!0-9]*) return 1 ;; esac
  echo "$((10#$t))"
}

first_journaled() {
  "${QMD_JOURNALCTL:-journalctl}" --user -b -q -o export --user-unit="$1" \
    MESSAGE_ID=7d4958e842da4a758f6c1cdc7b36dcc5 MESSAGE_ID=39f53479d3a045ac8e11786248231fbf 2>/dev/null |
    awk -F= -v want="$2" '$1 == "__MONOTONIC_TIMESTAMP" { t = $2 } $1 == "MESSAGE_ID" && (want == "" || $2 == want) { print t; exit }'
}

boot_order_check() {
  local before q c
  before="$(boot_show Before "$boot_unit")"
  case " $before " in
    *" $boot_before "*) ;;
    *) echo "boot-order: $boot_unit does not order before $boot_before (Before=${before:-none}); run --install-boot-unit"; return 1 ;;
  esac
  q="$(boot_mono "$boot_unit" ActiveEnterTimestampMonotonic)" || { echo "boot-order: cannot read the start time of $boot_unit"; return 1; }
  c="$(boot_mono "$boot_before" ExecMainStartTimestampMonotonic)" || { echo "boot-order: cannot read the start time of $boot_before"; return 1; }
  if [ "$q" -eq 0 ]; then
    echo "boot-order: $boot_unit did not start this boot"
    return 1
  fi
  if [ "$c" -eq 0 ]; then
    echo "boot-order: $boot_before did not start this boot (nothing to order against); $boot_unit started at ${q}us since boot"
    return 0
  fi
  q="$(first_journaled "$boot_unit" 39f53479d3a045ac8e11786248231fbf)"
  c="$(first_journaled "$boot_before" "")"
  if [ -z "$q" ] || [ -z "$c" ]; then
    echo "boot-order: the journal of this boot does not hold the first starts of $boot_unit and $boot_before; cannot tell the order"
    return 1
  fi
  if [ "$q" -le "$c" ]; then
    echo "boot-order: $boot_unit started before $boot_before (${q}us < ${c}us since boot, first starts in the journal)"
    return 0
  fi
  echo "boot-order: $boot_unit started AFTER $boot_before (${q}us > ${c}us since boot, first starts in the journal)"
  return 1
}

case "${1:-}" in
  --install-boot-unit) install_boot_unit; exit $? ;;
  --upgrade-boot-units) upgrade_boot_units; exit $? ;;
  --boot-order-check) boot_order_check; exit $? ;;
esac

QMD_DAEMON_OFF_FLAG="${QMD_DAEMON_OFF_FLAG:-$HOME/.himmel/state/qmd-daemon.off}"
unit_pidfile="${QMD_UNIT_PIDFILE:-}"
nothing_started_rc=0
[ -z "$unit_pidfile" ] || nothing_started_rc=1
if [ "${QMD_DAEMON_DISABLED:-}" = "1" ] || [ -e "$QMD_DAEMON_OFF_FLAG" ]; then
  echo "ensure-qmd-daemon: INFO - qmd is OFF by operator choice; not launching. Turn it back on: bash \"$(dirname -- "${BASH_SOURCE[0]}")/qmd-daemon-switch.sh\" on (or remove $QMD_DAEMON_OFF_FLAG / unset QMD_DAEMON_DISABLED)"
  [ "${1:-}" = "--recycle-if-stale" ] && exit 10  # t13b-ok: exit code only, starts nothing
  exit "$nothing_started_rc"
fi

PROBE_TIMEOUT=2
WAIT_TRIES="${QMD_WAIT_TRIES:-5}"
case "$WAIT_TRIES" in ''|*[!0-9]*) WAIT_TRIES=5 ;; esac
WAIT_TRIES=$((10#$WAIT_TRIES))
[ "$WAIT_TRIES" -gt 0 ] || WAIT_TRIES=5
PORT_WAIT_TRIES=15
swap_wait="${QMD_SWAP_WAIT:-30}"
case "$swap_wait" in ''|*[!0-9]*) swap_wait=30 ;; esac
swap_wait=$((10#$swap_wait))

INIT_PAYLOAD='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"ensure-qmd-daemon","version":"1"}}}'

probe_body() {
  local tok
  tok="$(bash "$(dirname "${BASH_SOURCE[0]}")/qmd-auth-headers.sh" --token-for "$QMD_MCP_URL" 2>/dev/null)"
  if [ -n "$tok" ]; then
    printf 'header = "Authorization: Bearer %s"\n' "$tok" | "$QMD_CURL" -q -s -m "$PROBE_TIMEOUT" --noproxy '*' -g -X POST \
      -K - \
      -H 'Content-Type: application/json' \
      -H 'Accept: application/json, text/event-stream' \
      -d "$INIT_PAYLOAD" \
      "$QMD_MCP_URL" 2>/dev/null
    return
  fi
  "$QMD_CURL" -s -m "$PROBE_TIMEOUT" -X POST \
    -H 'Content-Type: application/json' \
    -H 'Accept: application/json, text/event-stream' \
    -d "$INIT_PAYLOAD" \
    "$QMD_MCP_URL" 2>/dev/null
}

http_code() {
  "$QMD_CURL" -s -m "$PROBE_TIMEOUT" -o /dev/null -w '%{http_code}' "$@" 2>/dev/null
}

alive_auth_required() {
  local hostport="${QMD_MCP_URL#*://}" health
  hostport="${hostport%%/*}"
  [ "$(http_code -X POST -H 'Content-Type: application/json' \
    -H 'Accept: application/json, text/event-stream' \
    -d "$INIT_PAYLOAD" "$QMD_MCP_URL")" = 401 ] || return 1
  health="$("$QMD_CURL" -s -m "$PROBE_TIMEOUT" "${QMD_MCP_URL%%://*}://$hostport/health" 2>/dev/null)"
  case "$health" in
    *'"status":"ok"'*'"uptime":'*) return 0 ;;
    *) return 1 ;;
  esac
}

is_qmd_shaped() {
  printf '%s' "$1" | grep -Eq '"serverInfo"[[:space:]]*:[[:space:]]*\{[^}]*"name"[[:space:]]*:[[:space:]]*"qmd"'
}

resolve_qmd() {
  bun_root="${BUN_INSTALL:-$HOME/.bun}"
  bun_js="$bun_root/install/global/node_modules/@tobilu/qmd/dist/cli/qmd.js"
  if [ -f "$bun_js" ] && command -v bun >/dev/null 2>&1; then
    QMD_BIN="bun"
    QMD_BIN_ARG1="$bun_js"
    return 0
  fi
  QMD_BIN_ARG1=""
  if [ -x "$bun_root/bin/qmd" ]; then
    QMD_BIN="$bun_root/bin/qmd"
    return 0
  fi
  if [ -f "$bun_root/bin/qmd.exe" ]; then
    QMD_BIN="$bun_root/bin/qmd.exe"
    return 0
  fi
  if command -v qmd >/dev/null 2>&1; then
    QMD_BIN="qmd"
    return 0
  fi
  return 1
}

qmd_state_dir="${XDG_CACHE_HOME:-$HOME/.cache}/qmd"
pidfile="$qmd_state_dir/$mcp_stem.pid"
recycle_lock="$qmd_state_dir/recycle$idx_sfx.lock"
recycle_stamp="$qmd_state_dir/recycle$idx_sfx.stamp"
recycle_log="$qmd_state_dir/recycle$idx_sfx.log"

args_name_index() {
  local -a words
  local w prev="" got=index
  read -r -a words <<EOF
$1
EOF
  for w in "${words[@]:-}"; do
    [ "$prev" != --index ] || got="$w"
    case "$w" in --index=*) got="${w#--index=}" ;; esac
    prev="$w"
  done
  [ "$got" = "$QMD_INDEX_NAME" ]
}

qmd_rss() {
  local row rss etime args
  row="$("$QMD_PS" -o rss= -o etime= -o args= -p "$1" 2>/dev/null)" || return 1
  case "$row" in *qmd*mcp*) ;; *) return 1 ;; esac
  read -r rss etime args <<EOF
$row
EOF
  case "$rss" in ''|*[!0-9]*) return 1 ;; esac
  args_name_index "$args" || return 1
  last_args="$args"
  echo "$rss $etime"
}

args_port() {
  local -a words
  local w prev="" got=""
  read -r -a words <<EOF
$1
EOF
  for w in "${words[@]:-}"; do
    [ "$prev" != --port ] || got="$w"
    case "$w" in --port=*) got="${w#--port=}" ;; esac
    prev="$w"
  done
  case "$got" in ''|*[!0-9]*) return 1 ;; esac
  [ "${#got}" -le 9 ] && echo "$((10#$got))"
}

index_serves() {
  local pid
  [ "$QMD_INDEX_NAME" = index ] && return 0
  pid="$(head -n1 "$pidfile" 2>/dev/null)"
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  qmd_rss "$pid" >/dev/null || return 1
  [ "$(args_port "$last_args")" = "$url_port_n" ]
}

check_ceiling() {
  local pid row rss_kb etime now last ceiling_kb
  [ "$QMD_RSS_CEILING_MB" -gt 0 ] || return 0
  [ -f "$pidfile" ] || return 0
  pid="$(cat "$pidfile" 2>/dev/null)"
  case "$pid" in ''|*[!0-9]*) return 0 ;; esac
  row="$(qmd_rss "$pid")" || return 0
  rss_kb="${row%% *}"
  etime="${row#* }"
  ceiling_kb=$((QMD_RSS_CEILING_MB * 1024))
  [ "$rss_kb" -gt "$ceiling_kb" ] || return 0
  now="$(date +%s)"
  last="$(cat "$recycle_stamp" 2>/dev/null)"
  case "$last" in ''|*[!0-9]*) last=0 ;; esac
  if [ $((now - last)) -lt $((QMD_RECYCLE_COOLDOWN_MIN * 60)) ]; then
    echo "ensure-qmd-daemon: qmd daemon (PID $pid) RSS $((rss_kb / 1024)) MB > ceiling ${QMD_RSS_CEILING_MB} MB, but it was recycled under ${QMD_RECYCLE_COOLDOWN_MIN} min ago - cooldown, not recycling again" >&2  # t13b-ok: log text only, starts nothing
    return 0
  fi
  # prim-ok: the plugin installs without scripts/lib, so prim.sh is absent; this is a non-blocking mkdir try-lock with its own stale clear, and with_lock would wait instead of yielding
  if ! mkdir "$recycle_lock" 2>/dev/null; then
    last="$(cat "$recycle_lock/at" 2>/dev/null)"
    case "$last" in
      ''|*[!0-9]*) [ -n "$(find "$recycle_lock" -maxdepth 0 -mmin +2 2>/dev/null)" ] || return 0 ;; # gnu-ok: BSD find has -maxdepth and -mmin too
      *) [ $((now - last)) -gt 120 ] || return 0 ;;
    esac
    rm -rf "$recycle_lock"
    echo "ensure-qmd-daemon: cleared a stale recycle lock; the next session start recycles the daemon (RSS $((rss_kb / 1024)) MB > ceiling ${QMD_RSS_CEILING_MB} MB)" >&2  # t13b-ok: log text only, starts nothing
    return 0
  fi
  last="$(cat "$recycle_stamp" 2>/dev/null)"
  case "$last" in ''|*[!0-9]*) last=0 ;; esac
  if [ $((now - last)) -lt $((QMD_RECYCLE_COOLDOWN_MIN * 60)) ]; then
    rm -rf "$recycle_lock"
    return 0
  fi
  echo "$now" > "$recycle_lock/at"
  echo "$now" > "$recycle_stamp"
  echo "ensure-qmd-daemon: qmd daemon (PID $pid, up $etime) RSS $((rss_kb / 1024)) MB > ceiling ${QMD_RSS_CEILING_MB} MB - recycling it in the background (log: $recycle_log)" >&2  # t13b-ok: log text; the recycler restarts the existing qmd server through the normal start path, bounded
  if command -v setsid >/dev/null 2>&1; then
    setsid bash "$0" --recycle "$pid" </dev/null >>"$recycle_log" 2>&1 &
  else
    bash "$0" --recycle "$pid" </dev/null >>"$recycle_log" 2>&1 &
  fi
}

if [ "${1:-}" = "--recycle" ]; then
  pid="${2:-}"
  echo "$(date '+%Y-%m-%d %H:%M:%S') recycle: SIGTERM qmd daemon PID $pid"  # t13b-ok: log text only, starts nothing
  if qmd_rss "$pid" >/dev/null; then
    kill -TERM "$pid" 2>/dev/null
    w=0
    while [ "$w" -lt 30 ] && kill -0 "$pid" 2>/dev/null; do
      w=$((w + 1))
      sleep 1
    done
    if kill -0 "$pid" 2>/dev/null; then
      echo "recycle: PID $pid still alive after 30s - SIGKILL"
      kill -KILL "$pid" 2>/dev/null
    fi
  else
    echo "recycle: PID $pid is no longer a qmd mcp process - skipping the kill"
  fi
  bash "$0"
  rc=$?
  echo "$(date '+%Y-%m-%d %H:%M:%S') recycle: restart rc=$rc"
  rm -rf "$recycle_lock"
  exit "$rc"
fi

file_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }

etime_secs() {
  local t="$1" d=0 h=0 a b c m s
  case "$t" in *-*) d="${t%%-*}"; t="${t#*-}" ;; esac
  IFS=: read -r a b c <<EOF
$t
EOF
  if [ -n "$c" ]; then h=$a; m=$b; s=$c; else m=$a; s=$b; fi
  case "$d$h$m$s" in ''|*[!0-9]*) return 1 ;; esac
  echo $(( (10#$d * 24 + 10#$h) * 3600 + 10#$m * 60 + 10#$s ))
}

pid_is_ours() {
  local row etime args secs
  row="$("$QMD_PS" -o etime= -o args= -p "$1" 2>/dev/null)" || return 1
  read -r etime args <<EOF
$row
EOF
  case "$args" in *qmd*mcp*--http*) ;; *) return 1 ;; esac
  args_name_index "$args" || return 1
  secs="$(etime_secs "$etime")" || return 1
  [ $(( $(date +%s) - secs )) -le $(($2 + 2)) ]
}

recycle_lock_stale() {
  local at
  at="$(cat "$recycle_lock/at" 2>/dev/null)"
  case "$at" in
    ''|*[!0-9]*) [ -n "$(find "$recycle_lock" -maxdepth 0 -mmin +2 2>/dev/null)" ] ;; # gnu-ok: BSD find has -maxdepth and -mmin too
    *) [ $(( $(date +%s) - at )) -gt 120 ] ;;
  esac
}

answers_mcp() {
  local reply
  reply="$(probe_body)"
  [ -n "$reply" ] && is_qmd_shaped "$reply"
}

unserved_reason() {
  if alive_auth_required; then
    echo "$1: server is up but rejected the MCP token - not reporting it as serving" >&2
  else
    echo "$1: the qmd server is running but answers no MCP initialize - not reporting it as serving" >&2
  fi
}

stale_recycle() {
  local stamp="$1" who="ensure-qmd-daemon" # t13b-ok: message prefix text only, starts nothing
  local stamp_m pf_m pid lock_wait term_wait w took=0 verdict=1
  case "$stamp" in '') echo "$who: --recycle-if-stale needs the build stamp path" >&2; return 2 ;; esac
  stamp_m="$(file_mtime "$stamp")"
  case "$stamp_m" in ''|*[!0-9]*) echo "$who: cannot read the build stamp $stamp - not recycling" >&2; return 1 ;; esac
  lock_wait="${QMD_STALE_LOCK_WAIT:-20}"; term_wait="${QMD_STALE_TERM_WAIT:-30}"
  case "$lock_wait" in ''|*[!0-9]*) lock_wait=20 ;; esac
  case "$term_wait" in ''|*[!0-9]*) term_wait=30 ;; esac

  read_pidfile() {
    pid="$(head -n1 "$pidfile" 2>/dev/null)"
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    pf_m="$(file_mtime "$pidfile")"
    case "$pf_m" in ''|*[!0-9]*) return 1 ;; esac
  }

  read_pidfile || { echo "$who: no usable pidfile ($pidfile) - cannot tell which process is the qmd server; not signalling anything" >&2; return 1; }
  if [ "$pf_m" -ge "$stamp_m" ]; then
    if pid_is_ours "$pid" "$pf_m"; then
      answers_mcp && index_serves && return 0
      unserved_reason "$who"
      return 1
    fi
    echo "$who: the pidfile is newer than $stamp but PID $pid is not the qmd HTTP server that wrote it - cannot verify" >&2
    return 1
  fi

  mkdir -p "$qmd_state_dir" 2>/dev/null
  w=0
  # prim-ok: the plugin installs without scripts/lib, so with_lock is absent; a bounded mkdir retry that clears a stale lock itself
  while ! mkdir "$recycle_lock" 2>/dev/null; do
    if recycle_lock_stale; then
      rm -rf "$recycle_lock"
      echo "$who: cleared a stale recycle lock - not restarting now; run --recycle-if-stale again" >&2
      return 1
    fi
    w=$((w + 1))
    if [ "$w" -gt "$lock_wait" ]; then
      echo "$who: another recycler holds $recycle_lock - not restarting the qmd server now" >&2
      return 1
    fi
    sleep 1
  done
  echo "$$" > "$recycle_lock/owner"
  # shellcheck disable=SC2064 # expand now: the lock path and our pid are fixed for this run
  trap "[ \"\$(cat '$recycle_lock/owner' 2>/dev/null)\" = '$$' ] && rm -rf '$recycle_lock'" EXIT
  date +%s > "$recycle_lock/at"

  read_pidfile || { echo "$who: the pidfile vanished while waiting for the lock - cannot verify" >&2; return 1; }
  if [ "$pf_m" -lt "$stamp_m" ] && pid_is_ours "$pid" "$pf_m"; then
    echo "$(date '+%Y-%m-%d %H:%M:%S') recycle-if-stale: SIGTERM qmd server PID $pid (older than $stamp)"
    kill -TERM "$pid" 2>/dev/null
    took=0
    while [ "$took" -lt "$term_wait" ] && kill -0 "$pid" 2>/dev/null; do
      took=$((took + 1))
      sleep 1
    done
    if kill -0 "$pid" 2>/dev/null; then
      if pid_is_ours "$pid" "$pf_m"; then
        echo "recycle-if-stale: PID $pid still alive after ${term_wait}s - SIGKILL"
        kill -KILL "$pid" 2>/dev/null
        took=0
        while [ "$took" -lt 5 ] && kill -0 "$pid" 2>/dev/null; do took=$((took + 1)); sleep 1; done
      else
        echo "recycle-if-stale: PID $pid no longer passes the identity check - not sending SIGKILL"
      fi
    fi
  fi

  bash "$0" || echo "$who: the start path failed" >&2
  w=0
  while [ "$w" -lt 10 ]; do
    if read_pidfile && [ "$pf_m" -ge "$stamp_m" ] && pid_is_ours "$pid" "$pf_m" && answers_mcp && index_serves; then verdict=0; break; fi
    w=$((w + 1))
    sleep 1
  done
  if [ "$verdict" -ne 0 ]; then
    echo "$who: no qmd server newer than $stamp is serving after the recycle" >&2
    unserved_reason "$who"
  fi
  return "$verdict"
}

if [ "${1:-}" = "--recycle-if-stale" ]; then
  stale_recycle "${2:-}"
  exit $?
fi

if [ -n "$unit_pidfile" ] && pid="$(server_pid "${url_port_n:-$shared_port}")"; then
  echo "ensure-qmd-daemon: taking over from the qmd server PID $pid that runs outside $boot_unit" >&2  # t13b-ok: message text only, starts nothing
  kill -TERM "$pid" 2>/dev/null
  w=0
  while [ "$w" -lt 30 ] && kill -0 "$pid" 2>/dev/null; do w=$((w + 1)); sleep 1; done
fi

body="$(probe_body)"
if { [ -n "$body" ] && is_qmd_shaped "$body"; } || alive_auth_required; then
  if [ -n "$unit_pidfile" ]; then
    echo "ensure-qmd-daemon: ERROR - a qmd server outside $boot_unit still answers on $QMD_MCP_URL; stop it, then start the unit again." >&2  # t13b-ok: message text only, starts nothing
    exit 1
  fi
  if ! index_serves; then
    echo "ensure-qmd-daemon: ERROR - $QMD_MCP_URL answers, but it is not the '$QMD_INDEX_NAME' index's server (no live $pidfile naming --index $QMD_INDEX_NAME); set QMD_MCP_URL to that index's own port." >&2 # t13b-ok: message text only, starts nothing
    exit 1
  fi
  check_ceiling
  exit 0
fi
if [ -n "$body" ]; then
  echo "ensure-qmd-daemon: ERROR - a process is listening on $QMD_MCP_URL but it is NOT qmd" >&2
  echo "  (the MCP initialize reply has no qmd serverInfo). Port 8181 is taken by another service." >&2
  echo "  Free the port or stop that service, then start a fresh session." >&2
  exit 1
fi

supervised_by=""
[ -n "$unit_pidfile" ] || ! unit_loaded "$boot_unit" || supervised_by="$(boot_show PIDFile "$boot_unit")"
if [ "${supervised_by##*/}" = "${boot_unit%.service}.pid" ]; then
  verb=start
  [ "$(boot_show SubState "$boot_unit")" != exited ] || verb=restart
  "$QMD_SYSTEMCTL" --user "$verb" "$boot_unit" >&2  # t13b-ok: the supervised start of the one qmd server, a no-op while it runs
  i=0
  while [ "$i" -lt "$WAIT_TRIES" ]; do
    { answers_mcp || alive_auth_required; } && index_serves && exit 0
    i=$((i + 1))
    [ "$i" -ge "$WAIT_TRIES" ] || sleep 1
  done
  echo "ensure-qmd-daemon: ERROR - $boot_unit does not serve $QMD_MCP_URL. Look: journalctl --user -u $boot_unit" >&2  # t13b-ok: message text only, starts nothing
  exit 1
fi

qmd_cfg="${QMD_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd}/$QMD_INDEX_NAME.yml"
remote_models=0
unset QMD_OPENAI_API_KEY JINA_API_KEY JINA_API
provider_key=""
tune_provider="" tune_batch="" tune_conc="" tune_queue=""
env_models="$(printf '%s' "${QMD_EMBED_MODEL:-}${QMD_RERANK_MODEL:-}${QMD_GENERATE_MODEL:-}" | tr '[:upper:]' '[:lower:]')"
case "$env_models" in *openai:*) remote_models=1 ;; esac
if [ "$remote_models" -eq 0 ] && grep -Eqis '^[^#]*(openai:|\\)' "$qmd_cfg"; then
  remote_models=1
fi
if [ "$remote_models" -eq 1 ]; then
  key_env_file="${QMD_DAEMON_ENV_FILE:-$HOME/.himmel/state/qmd-daemon.env}" # t13b-ok: variable assignment of a file path, starts nothing
  if [ -f "$key_env_file" ]; then
    # shellcheck disable=SC2012  # the mode string is the point; the path is fixed
    case "$(ls -ld "$key_env_file" 2>/dev/null | cut -c1-10)" in
      -rw-------|-r--------) ;;
      *)
        echo "ensure-qmd-daemon: ERROR - $key_env_file holds the provider key but is readable by others - NOT starting qmd (chmod 600 it)." >&2 # t13b-ok: message text only, starts nothing
        exit 1 ;;
    esac
    provider_key="$(sed -n 's/^QMD_OPENAI_API_KEY=//p' "$key_env_file" | head -n 1)"
    tune_provider="$(sed -n 's/^QMD_OPENAI_PROVIDER=//p' "$key_env_file" | head -n 1)"
    tune_batch="$(sed -n 's/^QMD_OPENAI_EMBED_BATCH_SIZE=//p' "$key_env_file" | head -n 1)"
    tune_conc="$(sed -n 's/^QMD_OPENAI_EMBED_CONCURRENCY=//p' "$key_env_file" | head -n 1)"
    tune_queue="$(sed -n 's/^QMD_QUERY_MAX_QUEUED=//p' "$key_env_file" | head -n 1)"
  fi
  qmd_gate="${QMD_JINA_GATE:-$(dirname -- "${BASH_SOURCE[0]}")/../../../../scripts/qmd/qmd-jina-gate.mjs}"
  if [ ! -f "$qmd_gate" ] || ! command -v node >/dev/null 2>&1; then
    echo "ensure-qmd-daemon: ERROR - $qmd_cfg names a remote model but the egress gate ($qmd_gate) or node is missing - NOT starting qmd." >&2 # t13b-ok: message text only, starts nothing
    echo "  Run from a himmel checkout (scripts/qmd/qmd-jina-gate.mjs) or switch the models back to local hf: URIs." >&2
    exit 1
  fi
  qmd_db="${INDEX_PATH:-${XDG_CACHE_HOME:-$HOME/.cache}/qmd/$QMD_INDEX_NAME.sqlite}"
  if ! QMD_GATE_REQUIRE_KEY=1 QMD_OPENAI_API_KEY="$provider_key" node "$qmd_gate" "$qmd_cfg" "$qmd_db" >&2; then
    echo "ensure-qmd-daemon: ERROR - the egress matrix refuses this index's remote model - NOT starting qmd." >&2 # t13b-ok: message text only, starts nothing
    exit 1
  fi
fi

swap_lock="$qmd_state_dir/embed-swap.lock"
swap_lock_stale() {
  local p
  p="$(cat "$1/pid" 2>/dev/null)"
  case "$p" in
    ''|*[!0-9]*) [ -n "$(find "$1" -maxdepth 0 -mmin +1 2>/dev/null)" ] ;;
    *) ! kill -0 "$p" 2>/dev/null ;;
  esac
}
swap_lock_reclaim() {
  if [ -n "$(find "$swap_lock.reclaim" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then
    rmdir "$swap_lock.reclaim" 2>/dev/null
  fi
  # prim-ok: the plugin installs without scripts/lib; a one-shot mkdir try-lock serializing the stale clear, a loser just returns
  mkdir "$swap_lock.reclaim" 2>/dev/null || return 0
  if swap_lock_stale "$swap_lock"; then
    rm -rf "$swap_lock"
  fi
  rmdir "$swap_lock.reclaim" 2>/dev/null
  return 0
}
mkdir -p "$qmd_state_dir" 2>/dev/null
# prim-ok: the plugin installs without scripts/lib; the swap lock is held across processes with a role file; a contended start of the same index or an off start exits at once, any other start retries it
if ! mkdir "$swap_lock" 2>/dev/null; then
  swap_pid="$(cat "$swap_lock/pid" 2>/dev/null)"
  if swap_lock_stale "$swap_lock"; then
    swap_lock_reclaim
  fi
  swap_role=""
  swap_i=0
  swap_max=8
  swap_step=0.25
  while :; do
    swap_role="$(cat "$swap_lock/role" 2>/dev/null)"
    case "$swap_role" in
      ensure)
        swap_holder="$(cat "$swap_lock/index" 2>/dev/null)"
        [ "${swap_holder:-index}" != "$QMD_INDEX_NAME" ] || exit "$nothing_started_rc"
        swap_max="$swap_wait"
        swap_step=1 ;;
      off) exit "$nothing_started_rc" ;;
      swap) break ;;
    esac
    if swap_lock_stale "$swap_lock"; then swap_lock_reclaim; fi
    # prim-ok: the plugin installs without scripts/lib; a bounded retry of the same swap lock above
    if mkdir "$swap_lock" 2>/dev/null; then swap_role=mine; break; fi
    swap_i=$((swap_i + 1))
    if [ "$swap_i" -ge "$swap_max" ]; then break; fi
    sleep "$swap_step"
  done
  if [ "$swap_role" = ensure ]; then
    echo "ensure-qmd-daemon: ERROR - another index's start has held $swap_lock for ${swap_wait}s; NOT starting the '$QMD_INDEX_NAME' index." >&2 # t13b-ok: message text only, starts nothing
    exit 1
  fi
  if [ "$swap_role" != mine ]; then
    echo "ensure-qmd-daemon: an embed-model swap is in progress (pid ${swap_pid:-unknown}, $swap_lock) - NOT starting the qmd daemon." >&2 # t13b-ok: refusal message text, starts nothing
    echo "  Starting it now would serve queries against a half-swapped index. Retry once the swap finishes;" >&2
    echo "  if that pid is gone, remove the lock directory." >&2
    exit 1
  fi
fi
echo "$QMD_INDEX_NAME" > "$swap_lock/index"
echo ensure > "$swap_lock/role"
echo "$$" > "$swap_lock/pid"
# shellcheck disable=SC2064 # expand now: the lock path is fixed for this run
trap "[ \"\$(cat '$swap_lock/pid' 2>/dev/null)\" = \"$$\" ] && rm -rf '$swap_lock'" EXIT

if ! resolve_qmd; then
  echo "ensure-qmd-daemon: ERROR - qmd is not installed / not on PATH." >&2
  echo "  Install it: bash <himmel-repo>/scripts/lib/qmd-bin.sh install" >&2
  exit 1
fi

port_host="${QMD_MCP_URL#*://}"
port_host="${port_host%%/*}"
port_num="${port_host##*:}"
port_host="${port_host%%:*}"
[ -z "$url_port_n" ] || port_num="$url_port_n"
port_held() {
  if command -v timeout >/dev/null 2>&1; then
    # shellcheck disable=SC2016 # $1/$2 are the inner bash -c's OWN positional
    timeout 1 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$port_host" "$port_num" 2>/dev/null
  else
    (exec 3<>"/dev/tcp/$port_host/$port_num") 2>/dev/null
  fi
}
p=0
while [ "$p" -lt "$PORT_WAIT_TRIES" ] && port_held; do
  p=$((p + 1))
  sleep 1
done

cd "$HOME" 2>/dev/null || cd / || exit 1
[ -n "$provider_key" ] && export QMD_OPENAI_API_KEY="$provider_key"
case "$tune_provider" in ''|*[!A-Za-z0-9._-]*) ;; *) export QMD_OPENAI_PROVIDER="$tune_provider" ;; esac
case "$tune_batch" in ''|*[!0-9]*|0*) ;; *) export QMD_OPENAI_EMBED_BATCH_SIZE="$tune_batch" ;; esac
case "$tune_conc" in ''|*[!0-9]*|0*) ;; *) export QMD_OPENAI_EMBED_CONCURRENCY="$tune_conc" ;; esac
case "$tune_queue" in ''|*[!0-9]*|0*) ;; *) export QMD_QUERY_MAX_QUEUED="$tune_queue" ;; esac
start_rc=0
start_marker="$qmd_state_dir/starting$idx_sfx"
if [ "${QMD_DAEMON_DISABLED:-}" = "1" ] || [ -e "$QMD_DAEMON_OFF_FLAG" ]; then
  echo "ensure-qmd-daemon: INFO - qmd was turned OFF while this start was in progress; not launching."
  exit "$nothing_started_rc"
fi
idx_flag=""
[ "$QMD_INDEX_NAME" = index ] || idx_flag="$QMD_INDEX_NAME"
date +%s > "$start_marker" 2>/dev/null
if command -v timeout >/dev/null 2>&1; then
  start_out="$(timeout -k 5 "$QMD_START_TIMEOUT" "$QMD_BIN" ${QMD_BIN_ARG1:+"$QMD_BIN_ARG1"} ${idx_flag:+--index "$idx_flag" --port "$port_num"} mcp --http --daemon 2>&1)" || start_rc=$? # t13b-ok: the idempotent qmd daemon start this script exists for
else
  start_out="$("$QMD_BIN" ${QMD_BIN_ARG1:+"$QMD_BIN_ARG1"} ${idx_flag:+--index "$idx_flag" --port "$port_num"} mcp --http --daemon 2>&1)" || start_rc=$? # t13b-ok: the idempotent qmd daemon start this script exists for
fi
if [ "$start_rc" -eq 124 ] || [ "$start_rc" -eq 137 ]; then
  echo "ensure-qmd-daemon: ERROR - 'qmd mcp --http --daemon' timed out after ${QMD_START_TIMEOUT}s (killed)." >&2
  echo "  A hung start would stall every new session, so it was bounded and aborted." >&2
  echo "  Check the daemon log: ~/.cache/qmd/$mcp_stem.log" >&2  # t13b-ok: message text only, starts nothing
  rm -f "$start_marker"
  exit 1
fi

i=0
while [ "$i" -lt "$WAIT_TRIES" ]; do
  body="$(probe_body)"
  if { { [ -n "$body" ] && is_qmd_shaped "$body"; } || alive_auth_required; } && index_serves; then
    rm -f "$start_marker"
    [ -n "$unit_pidfile" ] || exit 0
    head -n1 "$pidfile" > "$unit_pidfile"
    exit $?
  fi
  i=$((i + 1))
  if [ "$i" -lt "$WAIT_TRIES" ]; then
    sleep 1
  fi
done

echo "ensure-qmd-daemon: ERROR - started 'qmd mcp --http --daemon' but nothing came alive on $QMD_MCP_URL." >&2
echo "  qmd output was:" >&2
printf '%s\n' "$start_out" | sed 's/^/    /' >&2
if [ -z "${QMD_BIN_ARG1:-}" ]; then
  echo "  (daemon was started via '$QMD_BIN', not 'bun <qmd.js>' - if node's" >&2
  echo "  better-sqlite3 binding is missing, fix with:" >&2
  echo "  bash <himmel-repo>/scripts/lib/qmd-bin.sh install)" >&2
fi
echo "  Check the daemon log: ~/.cache/qmd/$mcp_stem.log" >&2  # t13b-ok: message text only, starts nothing
exit 1
