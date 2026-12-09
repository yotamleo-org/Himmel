#!/usr/bin/env bash
# scripts/setup/cli-proxy-lane.sh — Linux bring-up for the claudex lane
# bash 3.2-safe.
#
# The proxy is a HOST process on 127.0.0.1:8317, backed by CLIProxyAPI
# (router-for-me/CLIProxyAPI), exposing an Anthropic-compatible API over an
# OAuth-authenticated OpenAI codex subscription. scripts/claude-codex is the
# consumer.
#
# Per-host order:  --install  ->  --login (once)  ->  --register
# Run with no flag for a status report + the next command to run.
#
# Lifecycle: --stop / --restart bounce the running instance. They refuse
# while a client is actively connected (a bounce kills an in-flight
# codex-lane render) unless --force is given.
#
# --roll: the manual --install then --restart sequence has a
# silent-success trap -- --install refuses on a running unit whose version
# differs (told to --stop first or pass --force), and a bare --restart then
# relaunches whatever is CURRENTLY at $EXE and prints "proxy back up" even
# when that is the OLD binary. --roll owns stop -> install -> restart ->
# verify as one guarded step instead.
#
# Usage:
#   cli-proxy-lane.sh --install            download binary + write config.yaml
#   cli-proxy-lane.sh --login              one-time codex OAuth (device-code flow)
#   cli-proxy-lane.sh --register           systemd --user unit, starts now + at login
#   cli-proxy-lane.sh --start              foreground (debugging; Ctrl-C to stop)
#   cli-proxy-lane.sh --stop               stop the running proxy
#   cli-proxy-lane.sh --restart            bounce the proxy
#   cli-proxy-lane.sh --roll               stop -> install -> restart -> verify the pin
#   cli-proxy-lane.sh --verify             one-line reachability probe
#   cli-proxy-lane.sh --status             multi-line status report
#   cli-proxy-lane.sh --force              override the bounce-safety guard
#
# CLIPROXY_API_KEY is never hardcoded: --install requires it set (env or the
# repo .env, loaded by name via scripts/lib/load-dotenv.sh) and writes it into
# ~/.cli-proxy-api/config.yaml (mode 0600).
set -u

DIR="$HOME/.cli-proxy-api"
EXE="$DIR/cli-proxy-api"
CFG="$DIR/config.yaml"
VER_STAMP="$DIR/cli-proxy-api.version"
PORT=8317
RETRY_COUNT=3
RETRY_INTERVAL=30
VERSION="8.1.16"
if [ -n "${CLIPROXY_API_VERSION-}" ] || [ -n "${CLIPROXY_API_SHA256-}" ]; then
  if [ -z "${CLIPROXY_API_VERSION-}" ] || [ -z "${CLIPROXY_API_SHA256-}" ]; then
    echo "cli-proxy-lane: CLIPROXY_API_VERSION and CLIPROXY_API_SHA256 must be set together (the sha256 of that release's linux_amd64 asset)" >&2
    exit 1
  fi
  if ! [[ "$CLIPROXY_API_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "cli-proxy-lane: CLIPROXY_API_VERSION '$CLIPROXY_API_VERSION' is not a plain x.y.z version" >&2
    exit 1
  fi
  if ! [[ "$CLIPROXY_API_SHA256" =~ ^[0-9a-f]{64}$ ]]; then
    echo "cli-proxy-lane: CLIPROXY_API_SHA256 is not a lowercase 64-char hex sha256" >&2
    exit 1
  fi
  VERSION="$CLIPROXY_API_VERSION"
fi
RELEASE_BASE="https://github.com/router-for-me/CLIProxyAPI/releases/download/v${VERSION}"
ASSET="CLIProxyAPI_${VERSION}_linux_amd64.tar.gz"
RELEASE_URL="${RELEASE_BASE}/${ASSET}"
ASSET_SHA256="549a7c762f54f47a2b92bca7c2cca66ebe1af8fa28df5ecf0ff134d658e341de"
[ -n "${CLIPROXY_API_SHA256-}" ] && ASSET_SHA256="$CLIPROXY_API_SHA256"

UNIT_NAME="cli-proxy-api.service"
UNIT_DIR="$HOME/.config/systemd/user"
UNIT_PATH="$UNIT_DIR/$UNIT_NAME"

HERE="$(cd "$(dirname "$0")" && pwd)"

TMP_DIR=""
# shellcheck disable=SC2329,SC2317  # invoked indirectly via the EXIT trap
cleanup() { [ -n "$TMP_DIR" ] && rm -rf "$TMP_DIR"; }
trap cleanup EXIT

die() { echo "cli-proxy-lane: $*" >&2; exit 1; }

assert_supported_arch() {
  local m
  m="$(uname -m)"
  case "$m" in
    x86_64 | amd64) return 0 ;;
  esac
  die "unsupported architecture '$m' -- this lane only ships a pinned+verified linux_amd64 asset (v${VERSION})"
}

usage() {
  cat <<'USAGE'
Usage: cli-proxy-lane.sh [--install] [--login] [--register] [--start]
                          [--stop] [--restart] [--roll] [--verify] [--status]
                          [--force]

No flag = status report. Per-host order: --install -> --login -> --register.
--roll = stop -> install -> restart -> verify the pin (a version bump).
USAGE
}

# shellcheck source=../lib/load-dotenv.sh
if [ -z "${CLIPROXY_API_KEY-}" ] && [ -f "$HERE/../lib/load-dotenv.sh" ]; then
  . "$HERE/../lib/load-dotenv.sh"
  load_dotenv --root "$(_load_dotenv_primary_for "${CLI_PROXY_LANE_DOTENV_ROOT:-$HERE/../..}")" CLIPROXY_API_KEY
  case "${CLIPROXY_API_KEY-}" in
    \"*\") CLIPROXY_API_KEY="${CLIPROXY_API_KEY#\"}"; CLIPROXY_API_KEY="${CLIPROXY_API_KEY%\"}" ;;
    \'*\') CLIPROXY_API_KEY="${CLIPROXY_API_KEY#\'}"; CLIPROXY_API_KEY="${CLIPROXY_API_KEY%\'}" ;;
  esac
fi

proxy_http_code() {
  printf 'header "Authorization: Bearer %s"\n' "${CLIPROXY_API_KEY-}" \
    | curl -s --max-time 5 --noproxy '127.0.0.1' -K - \
      -o /dev/null -w '%{http_code}' \
      "http://127.0.0.1:${PORT}/v1/models" 2>/dev/null
}

proxy_running() {
  local c
  c="$(proxy_http_code)"
  [ "$c" = "200" ] || [ "$c" = "401" ]
}

has_oauth() {
  set -- "$DIR"/codex-*.json
  [ -e "$1" ]
}

lane_workers_live() {
  if ! command -v ss >/dev/null 2>&1; then
    echo "cli-proxy-lane: WARNING: 'ss' not found — cannot verify no client is connected; treating as live (refusing bounce). Install iproute2, or pass --force." >&2
    return 0
  fi
  local out ss_rc
  out="$(ss -Htn state established "( sport = :${PORT} )" 2>/dev/null)"
  ss_rc=$?
  if [ "$ss_rc" -ne 0 ]; then
    echo "cli-proxy-lane: WARNING: 'ss' exited $ss_rc — cannot verify no client is connected; treating as live (refusing bounce). Re-run with --force to override." >&2
    return 0
  fi
  [ -n "$out" ]
}

assert_bounce_safe() {
  [ "$FORCE" = "1" ] && return 0
  if lane_workers_live; then
    die "refusing proxy bounce: a client is actively connected on port ${PORT} (an in-flight codex-lane render would be killed). Re-run with --force to override."
  fi
}

assert_exe() { [ -x "$EXE" ] || die "binary missing at $EXE — run --install first"; }
assert_config() { [ -f "$CFG" ] || die "config missing at $CFG — run --install first"; }

installed_version() { [ -f "$VER_STAMP" ] && head -n1 "$VER_STAMP" 2>/dev/null; }

restore_previous_binary() {
  [ -f "$EXE.prev" ] && mv -f "$EXE.prev" "$EXE"
  if [ -f "$VER_STAMP.prev" ]; then
    mv -f "$VER_STAMP.prev" "$VER_STAMP"
  else
    rm -f "$VER_STAMP"
  fi
}

version_stale() { [ "$(installed_version)" = "$VERSION" ] && return 1; return 0; }

regex_escape() { printf '%s' "$1" | sed -e 's/[]\.^$*+?(){}|[]/\\&/g'; }

proxy_pid() {
  local exe_re cfg_re
  exe_re="$(regex_escape "$EXE")"
  cfg_re="$(regex_escape "$CFG")"
  pgrep -f "^${exe_re} -config ${cfg_re}\$" 2>/dev/null | head -n1
}

listening_pid() {
  command -v ss >/dev/null 2>&1 || return 1
  local listen_line
  listen_line="$(ss -Htlnp "( sport = :${PORT} )" 2>/dev/null | grep -F "127.0.0.1:${PORT} " | head -n1)"
  printf '%s' "$listen_line" | sed -n 's/.*pid=\([0-9]\{1,\}\).*/\1/p'
}

pid_owns_port() {
  local pid="$1" listen_pid
  [ -n "$pid" ] || return 1
  listen_pid="$(listening_pid)"
  [ -n "$listen_pid" ] || { echo "cli-proxy-lane: WARNING: 'ss' not found or nothing listening -- cannot verify the launched process owns 127.0.0.1:${PORT}" >&2; return 1; }
  [ "$pid" = "$listen_pid" ]
}

unit_owns_port() {
  local main_pid
  main_pid="$(systemctl --user show "$UNIT_NAME" --property=MainPID --value 2>/dev/null)"
  [ -n "$main_pid" ] && [ "$main_pid" != "0" ] || return 1
  pid_owns_port "$main_pid"
}

write_config() {
  [ -n "${CLIPROXY_API_KEY-}" ] || die "CLIPROXY_API_KEY is not set. Add it to the repo .env (never settings.json) or export it in the launching shell, then re-run --install. It must match an api-keys entry in ~/.cli-proxy-api/config.yaml."
  case "$CLIPROXY_API_KEY" in
    *'"'*|*\\*) die "CLIPROXY_API_KEY contains a double-quote or backslash character, which config.yaml's quoted YAML string cannot embed safely; regenerate the key without one." ;;
    *$'\n'*|*$'\r'*) die "CLIPROXY_API_KEY contains a newline or carriage-return character -- a YAML double-quoted scalar folds embedded newlines, which would silently change the key config.yaml actually stores; regenerate the key without one." ;;
  esac
  mkdir -p "$DIR" || die "mkdir -p $DIR failed"
  (
    umask 077
    cat > "$CFG" <<CFGEOF
host: "127.0.0.1"
port: ${PORT}
auth-dir: "~/.cli-proxy-api"
api-keys:
  - "${CLIPROXY_API_KEY}"
request-retry: ${RETRY_COUNT}
max-retry-interval: ${RETRY_INTERVAL}
CFGEOF
  ) || die "writing $CFG failed"
  chmod 600 "$CFG" || die "chmod 600 $CFG failed"
  echo "wrote config: $CFG"
}

ensure_retry_config() {
  local key val
  for key in request-retry max-retry-interval; do
    grep -Eq "^${key}[[:space:]]*:" "$CFG" && continue
    case "$key" in
      request-retry) val="$RETRY_COUNT" ;;
      *) val="$RETRY_INTERVAL" ;;
    esac
    if [ -s "$CFG" ] && [ -n "$(tail -c1 "$CFG")" ]; then
      printf '\n' >> "$CFG" || die "appending to $CFG failed"
    fi
    printf '%s: %s\n' "$key" "$val" >> "$CFG" || die "appending $key to $CFG failed"
    echo "added $key: $val to $CFG"
  done
}

install_binary() {
  local installed_ver=""
  [ -f "$VER_STAMP" ] && installed_ver="$(head -n1 "$VER_STAMP" 2>/dev/null)"
  if [ -x "$EXE" ] && [ "$installed_ver" = "$VERSION" ]; then
    echo "binary already present at pinned v${VERSION}: $EXE"
    return 0
  fi
  if [ -x "$EXE" ] && systemctl --user is-active --quiet "$UNIT_NAME" 2>/dev/null && [ "$FORCE" != "1" ]; then
    die "installed version '${installed_ver:-unknown}' != pinned v${VERSION} and the proxy unit is RUNNING — run 'systemctl --user stop ${UNIT_NAME}' first, then --install, then --register (or pass --force)."
  fi
  # shellcheck source=../lib/prim.sh
  . "$HERE/../lib/prim.sh" || die "cannot load scripts/lib/prim.sh"
  TMP_DIR="$(tmpdir)" || die "mktemp failed"
  echo "downloading CLIProxyAPI v${VERSION} ..."
  curl -sfL -o "$TMP_DIR/$ASSET" "$RELEASE_URL" || die "download failed: $RELEASE_URL"
  local got_sha
  got_sha="$(sha256sum "$TMP_DIR/$ASSET" | awk '{print $1}')"
  [ "$got_sha" = "$ASSET_SHA256" ] || die "checksum mismatch for $ASSET: got $got_sha, expected $ASSET_SHA256 — refusing to install a tampered/corrupt download."
  tar -xzf "$TMP_DIR/$ASSET" -C "$TMP_DIR" || die "extract failed"
  [ -f "$TMP_DIR/cli-proxy-api" ] || die "cli-proxy-api not found in release archive"
  [ -x "$EXE" ] && { cp -p "$EXE" "$EXE.prev" || die "backing up the previous binary before install failed"; }
  [ -f "$VER_STAMP" ] && { cp -p "$VER_STAMP" "$VER_STAMP.prev" || die "backing up the previous version stamp before install failed"; }
  install -m 755 "$TMP_DIR/cli-proxy-api" "$EXE" || die "installing binary to $EXE failed"
  printf '%s\n' "$VERSION" > "$VER_STAMP"
  echo "installed binary: $EXE (v${VERSION})"
}

cmd_install() {
  assert_supported_arch
  mkdir -p "$DIR"
  if [ -f "$CFG" ]; then
    echo "config already present: $CFG"
    ensure_retry_config
  else
    write_config
  fi
  install_binary
  rm -f "$EXE.prev" "$VER_STAMP.prev"
}

cmd_login() {
  assert_exe; assert_config
  echo "codex device-login: open the printed URL on any browser, enter the code,"
  echo "and sign in with your codex / ChatGPT account. Writes ~/.cli-proxy-api/codex-<email>.json."
  ( umask 077; exec "$EXE" -config "$CFG" -codex-device-login )
  local rc=$?
  [ "$rc" -eq 0 ] || die "codex device-login failed (exit $rc)"
}

cmd_register() {
  assert_exe; assert_config
  command -v systemctl >/dev/null 2>&1 || die "'systemctl' not found — not a systemd/Linux host; ${UNIT_NAME} was NOT installed"
  mkdir -p "$UNIT_DIR" || die "mkdir -p $UNIT_DIR failed"
  local exe_unit cfg_unit
  exe_unit="${EXE//%/%%}"
  cfg_unit="${CFG//%/%%}"
  cat > "$UNIT_PATH" <<UNITEOF
[Unit]
Description=Himmel claudex lane proxy (CLIProxyAPI)
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=600
StartLimitBurst=5

[Service]
Type=simple
UMask=0077
ExecStart="${exe_unit}" -config "${cfg_unit}"
Restart=on-failure
RestartSec=10

[Install]
WantedBy=default.target
UNITEOF
  local unit_rc=$?
  [ "$unit_rc" -eq 0 ] || die "writing $UNIT_PATH failed (exit $unit_rc)"
  systemctl --user daemon-reload || die "systemctl --user daemon-reload failed"
  systemctl --user enable --now "$UNIT_NAME" || die "systemctl --user enable --now ${UNIT_NAME} failed"
  if ! loginctl enable-linger "$(id -un)" 2>/dev/null; then
    echo "cli-proxy-lane: WARNING: loginctl enable-linger failed — the unit will not start before first login. Run manually: loginctl enable-linger $(id -un)" >&2
  fi
  if ! wait_proxy_running 10; then
    die "$UNIT_NAME is enabled but not yet answering on 127.0.0.1:${PORT} within 10s (registered, but not confirmed running -- check with: cli-proxy-lane --status)"
  fi
  unit_owns_port || die "127.0.0.1:${PORT} is reachable, but ${UNIT_NAME}'s own tracked process isn't the one listening there -- something else may be answering that port. Run: cli-proxy-lane --status"
  echo "registered + started: $UNIT_NAME"
}

cmd_start() {
  assert_exe; assert_config
  has_oauth || echo "cli-proxy-lane: WARNING: no codex OAuth found — cc-codex will 401 until you run --login" >&2
  echo "starting proxy on 127.0.0.1:${PORT} (Ctrl-C to stop) ..."
  "$EXE" -config "$CFG"
  local rc=$?
  [ "$rc" -eq 0 ] || die "proxy exited with error (exit $rc)"
}

stop_proxy_now() {
  local unit_state
  unit_state="$(systemctl --user is-active "$UNIT_NAME" 2>/dev/null)"
  case "$unit_state" in
    active | activating | reloading)
      systemctl --user stop "$UNIT_NAME" || die "systemctl --user stop ${UNIT_NAME} failed"
      ;;
  esac
  local pid
  pid="$(proxy_pid)"
  [ -n "$pid" ] || return 0
  kill "$pid" 2>/dev/null
  local i=0
  while [ "$i" -lt 20 ] && kill -0 "$pid" 2>/dev/null; do
    sleep 0.5
    i=$((i + 1))
  done
  kill -0 "$pid" 2>/dev/null && die "proxy process did not exit within 10s"
  return 0
}

proxy_alive() {
  local unit_state
  unit_state="$(systemctl --user is-active "$UNIT_NAME" 2>/dev/null)"
  case "$unit_state" in
    active | activating | reloading) return 0 ;;
  esac
  [ -n "$(proxy_pid)" ]
}

cmd_stop() {
  assert_bounce_safe
  if proxy_alive; then
    echo "stopping cli-proxy-api ..."
    stop_proxy_now
    echo "stopped."
  else
    echo "no running cli-proxy-api process (nothing to stop)."
  fi
}

start_background() {
  NOHUP_PID=""
  if systemctl --user is-enabled --quiet "$UNIT_NAME" 2>/dev/null; then
    systemctl --user start "$UNIT_NAME"
  else
    nohup "$EXE" -config "$CFG" >/dev/null 2>&1 &
    NOHUP_PID=$!
    disown 2>/dev/null || true
  fi
}

wait_proxy_running() {
  local timeout="${1:-20}" start
  start="$SECONDS"
  while [ "$((SECONDS - start))" -lt "$timeout" ]; do
    proxy_running && return 0
    sleep 1
  done
  return 1
}

cmd_restart() {
  assert_exe; assert_config
  assert_bounce_safe
  if proxy_alive; then
    echo "stopping cli-proxy-api ..."
    stop_proxy_now
  fi
  echo "relaunching proxy (background) ..."
  start_background || die "launching the proxy failed (systemctl --user start ${UNIT_NAME}, or the detached launch)"
  if ! wait_proxy_running 20; then
    die "proxy did not come up on 127.0.0.1:${PORT} within 20s (run --status, or --start in the foreground to see the error)"
  fi
  if systemctl --user is-enabled --quiet "$UNIT_NAME" 2>/dev/null; then
    unit_owns_port || die "127.0.0.1:${PORT} is reachable, but ${UNIT_NAME}'s own tracked process isn't the one listening there -- something else may be answering that port. Run: cli-proxy-lane --status"
  else
    pid_owns_port "$NOHUP_PID" || die "127.0.0.1:${PORT} is reachable, but the process this --restart just launched (pid ${NOHUP_PID}) isn't the one listening there -- something else may be answering that port. Run: cli-proxy-lane --status"
  fi
  if version_stale; then
    echo "cli-proxy-lane: WARNING: proxy relaunched, but the installed version stamp reads '$(installed_version)' (unset = unknown), not the pinned v${VERSION} -- --install never completed on this host (it likely refused while the unit was running). Run --roll to converge." >&2
  else
    echo "proxy back up on 127.0.0.1:${PORT}."
  fi
}

roll_recover_and_die() {
  local was_alive="$1" msg="$2"
  proxy_alive && stop_proxy_now
  restore_previous_binary
  if [ "$was_alive" = 1 ] && [ -x "$EXE" ]; then
    echo "cli-proxy-lane: WARNING: --roll did not complete -- restoring the previous binary and relaunching so the lane doesn't stay down." >&2
    if start_background && wait_proxy_running 20; then
      echo "cli-proxy-lane: previous binary restored and running." >&2
    else
      echo "cli-proxy-lane: WARNING: previous binary did not come back up either -- lane is DOWN. Run --status." >&2
    fi
  fi
  die "$msg"
}

cmd_roll() {
  assert_supported_arch
  if [ -x "$EXE" ] && ! version_stale; then
    echo "cli-proxy-lane: already at pinned v${VERSION} -- --roll is a no-op."
    return 0
  fi
  assert_bounce_safe
  local was_alive=0
  if proxy_alive; then
    was_alive=1
    echo "stopping cli-proxy-api to roll the pinned binary ..."
    stop_proxy_now
  fi
  mkdir -p "$DIR"
  if [ -f "$CFG" ]; then
    echo "config already present: $CFG"
    ensure_retry_config
  else
    write_config
  fi
  local install_rc=0
  ( install_binary ) || install_rc=$?
  [ "$install_rc" -ne 0 ] && roll_recover_and_die "$was_alive" "install failed while rolling to v${VERSION} (see above)"
  echo "relaunching proxy (background) ..."
  start_background || roll_recover_and_die "$was_alive" "launching the proxy failed while rolling to v${VERSION} (systemctl --user start ${UNIT_NAME}, or the detached launch)"
  if ! wait_proxy_running 20; then
    roll_recover_and_die "$was_alive" "proxy did not come up on 127.0.0.1:${PORT} within 20s after --roll (run --status, or --start in the foreground to see the error)"
  fi
  if systemctl --user is-enabled --quiet "$UNIT_NAME" 2>/dev/null; then
    unit_owns_port || roll_recover_and_die "$was_alive" "127.0.0.1:${PORT} is reachable, but ${UNIT_NAME}'s own tracked process isn't the one listening there -- something else may be answering that port. Run: cli-proxy-lane --status"
  else
    pid_owns_port "$NOHUP_PID" || roll_recover_and_die "$was_alive" "127.0.0.1:${PORT} is reachable, but the process --roll just launched (pid ${NOHUP_PID}) isn't the one listening there -- something else may be answering that port. Run: cli-proxy-lane --status"
  fi
  version_stale && roll_recover_and_die "$was_alive" "--roll completed and the proxy is up, but the version stamp reads '$(installed_version)', not the pinned v${VERSION} -- installation did not converge."
  rm -f "$EXE.prev" "$VER_STAMP.prev"
  echo "proxy rolled to v${VERSION} on 127.0.0.1:${PORT}."
}

cmd_verify() {
  local code
  code="$(proxy_http_code)"
  echo "proxy http://127.0.0.1:${PORT} -> HTTP ${code}  (200/401 = reachable; 000 = not running)"
  [ "$code" = "200" ] || [ "$code" = "401" ]
}

cmd_status() {
  local has_exe=0 has_cfg=0 has_oa=0 has_unit=0 run=0 authed=1 stale=0 code

  [ -x "$EXE" ] && has_exe=1
  [ -f "$CFG" ] && has_cfg=1
  has_oauth && has_oa=1
  systemctl --user is-enabled --quiet "$UNIT_NAME" 2>/dev/null && has_unit=1
  code="$(proxy_http_code)"
  case "$code" in
    200) run=1 ;;
    401) run=1; authed=0 ;;
  esac
  [ "$run" = 1 ] && version_stale && stale=1

  echo "== CLIProxyAPI codex lane (127.0.0.1:${PORT}) =="
  if [ "$has_exe" = 1 ]; then echo "binary:      OK   $EXE"; else echo "binary:      MISSING      -> --install"; fi
  if [ "$has_cfg" = 1 ]; then echo "config:      OK   $CFG"; else echo "config:      MISSING      -> --install"; fi
  if [ "$has_oa" = 1 ]; then echo "codex auth:  OK"; else echo "codex auth:  MISSING      -> --login"; fi
  if [ "$has_unit" = 1 ]; then echo "unit:        OK   $UNIT_NAME"; else echo "unit:        not registered -> --register"; fi
  if [ "$stale" = 1 ]; then
    echo "running:     WARNING   127.0.0.1:${PORT} answering, but the running binary is v$(installed_version) not the pinned v${VERSION} -> --roll"
  elif [ "$run" = 1 ] && [ "$authed" = 1 ]; then
    echo "running:     OK   127.0.0.1:${PORT}"
  elif [ "$run" = 1 ]; then
    echo "running:     OK but UNAUTHENTICATED (HTTP 401) -> CLIPROXY_API_KEY doesn't match config.yaml"
  else
    echo "running:     no             -> --start / --register"
  fi
  echo ""
  if [ "$has_exe" = 0 ] || [ "$has_cfg" = 0 ]; then
    echo "NEXT: cli-proxy-lane.sh --install"
  elif [ "$has_oa" = 0 ]; then
    echo "NEXT: cli-proxy-lane.sh --login   (then --register)"
  elif [ "$run" = 0 ]; then
    echo "NEXT: cli-proxy-lane.sh --register   (or --start for foreground debugging)"
  elif [ "$stale" = 1 ]; then
    echo "NEXT: cli-proxy-lane.sh --roll   (running binary is behind the pinned v${VERSION})"
  elif [ "$authed" = 0 ]; then
    echo "NEXT: fix the key in $CFG (--install skips a config.yaml that already exists), then --restart"
  else
    echo "lane is up. Test: bash scripts/claude-codex -p \"reply OK\""
  fi

  [ "$has_exe" = 1 ] && [ "$has_cfg" = 1 ] && [ "$has_oa" = 1 ] && [ "$run" = 1 ] && [ "$authed" = 1 ] && [ "$stale" = 0 ]
}

FORCE=0
DO_INSTALL=0
DO_LOGIN=0
DO_REGISTER=0
DO_START=0
DO_STOP=0
DO_RESTART=0
DO_ROLL=0
DO_VERIFY=0
DO_STATUS=0

for arg in "$@"; do
  case "$arg" in
    --install) DO_INSTALL=1 ;;
    --login) DO_LOGIN=1 ;;
    --register) DO_REGISTER=1 ;;
    --start) DO_START=1 ;;
    --stop) DO_STOP=1 ;;
    --restart) DO_RESTART=1 ;;
    --roll) DO_ROLL=1 ;;
    --verify) DO_VERIFY=1 ;;
    --status) DO_STATUS=1 ;;
    --force) FORCE=1 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown flag: $arg (see --help)" ;;
  esac
done

RC=0
[ "$DO_INSTALL" = 1 ] && { cmd_install || RC=$?; }
[ "$DO_LOGIN" = 1 ] && { cmd_login || RC=$?; }
[ "$DO_REGISTER" = 1 ] && { cmd_register || RC=$?; }
[ "$DO_START" = 1 ] && { cmd_start || RC=$?; }
[ "$DO_VERIFY" = 1 ] && { cmd_verify || RC=$?; }
[ "$DO_STOP" = 1 ] && { cmd_stop || RC=$?; }
[ "$DO_RESTART" = 1 ] && { cmd_restart || RC=$?; }
[ "$DO_ROLL" = 1 ] && { cmd_roll || RC=$?; }
[ "$DO_STATUS" = 1 ] && { cmd_status || RC=$?; }

if [ "$DO_INSTALL" = 0 ] && [ "$DO_LOGIN" = 0 ] && [ "$DO_REGISTER" = 0 ] && \
   [ "$DO_START" = 0 ] && [ "$DO_STOP" = 0 ] && [ "$DO_RESTART" = 0 ] && \
   [ "$DO_ROLL" = 0 ] && \
   [ "$DO_VERIFY" = 0 ] && [ "$DO_STATUS" = 0 ]; then
  cmd_status || RC=$?
fi

exit "$RC"
