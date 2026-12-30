#!/usr/bin/env bash
# native-auth-pin.sh -- the native-auth chokepoint for headless claude.
# Source it and call its entry points wherever a cadence launches claude
# in print mode, so a launch is never silently proxied off native auth.

native_auth_pin_guest_files() {
  NATIVE_AUTH_PIN_GUEST_ID=/etc/instabox/identity
  NATIVE_AUTH_PIN_GUEST_ENV=/run/instabox/secrets/env
  NATIVE_AUTH_PIN_GUEST_ID_OWNER=0
  NATIVE_AUTH_PIN_GUEST_ENV_OWNER=$EUID
}

native_auth_pin_guest_sealed() {
  [[ -n $(/usr/bin/find "$1" -maxdepth 0 -type f -user "$2" ! -perm -0020 ! -perm -0002 2>/dev/null) ]]
}

native_auth_pin_guest_key() {
  local NATIVE_AUTH_PIN_GUEST_ID NATIVE_AUTH_PIN_GUEST_ENV NATIVE_AUTH_PIN_GUEST_ID_OWNER NATIVE_AUTH_PIN_GUEST_ENV_OWNER _token _want
  native_auth_pin_guest_files
  [ "${ANTHROPIC_BASE_URL-}" = "https://openrouter.ai/api" ] || return 1
  _token=${ANTHROPIC_AUTH_TOKEN-}
  [[ $_token == ibsec_* && $_token != *[!A-Za-z0-9_-]* ]] || return 1
  native_auth_pin_guest_sealed "$NATIVE_AUTH_PIN_GUEST_ID" "$NATIVE_AUTH_PIN_GUEST_ID_OWNER" || return 1
  native_auth_pin_guest_sealed "$NATIVE_AUTH_PIN_GUEST_ENV" 0 ||
    native_auth_pin_guest_sealed "$NATIVE_AUTH_PIN_GUEST_ENV" "$NATIVE_AUTH_PIN_GUEST_ENV_OWNER" || return 1
  _want="export OPENROUTER_TEST_API_KEY="
  /usr/bin/grep -qxF -e "$_want$_token" -e "$_want'$_token'" -e "$_want\"$_token\"" "$NATIVE_AUTH_PIN_GUEST_ENV" 2>/dev/null
}

native_auth_pin_guest_keeps() {
  [ "$1" = ANTHROPIC_BASE_URL ] || [ "$1" = ANTHROPIC_AUTH_TOKEN ]
}

native_auth_pin_left() {
  local _name _guest=0 _left
  _left="${!anthropic_*}${!CLAUDE_CODE_USE_*}${!claude_code_use_*}"
  native_auth_pin_guest_key && _guest=1
  for _name in "${!ANTHROPIC_@}"; do
    if [ "$_guest" = 1 ] && native_auth_pin_guest_keeps "$_name"; then continue; fi
    _left+=$_name
  done
  printf '%s' "$_left"
}

native_auth_pin_env() {
  unset -f unset 2>/dev/null
  local IFS=$'\n' _name _failed _keep_mock _keep_guest _nd _line _n _nonlo _sawlo
  _failed=0 _keep_mock=0 _keep_guest=0 _n=0 _nonlo=0 _sawlo=0
  native_auth_pin_guest_key && _keep_guest=1
  if [[ "${NATIVE_AUTH_PIN_KEEP_LOOPBACK_MOCK:-}" = 1 && -r /proc/net/dev ]]; then
    _nd=$(</proc/net/dev) || { _nd=; _nonlo=1; }
    for _line in $_nd; do
      _n=$((_n + 1))
      [[ $_n -le 2 ]] && continue
      _line=${_line%%:*}
      _line=${_line// /}
      if [[ $_line = lo ]]; then _sawlo=1; else _nonlo=1; fi
    done
    if [[ $_nonlo = 0 && $_sawlo = 1 ]]; then
      case "${ANTHROPIC_BASE_URL:-}" in
        *@*) ;;
        http://127.0.0.1 | http://127.0.0.1[:/]* | http://localhost | http://localhost[:/]*) _keep_mock=1 ;;
      esac
    fi
  fi
  _name=_name
  [[ ${!_name} == _name ]] || _failed=1
  for _name in "${!A@}" "${!a@}" "${!C@}" "${!c@}"; do
    case "$_name" in
      [Aa][Nn][Tt][Hh][Rr][Oo][Pp][Ii][Cc]_* | [Cc][Ll][Aa][Uu][Dd][Ee]_[Cc][Oo][Dd][Ee]_[Uu][Ss][Ee]_*) ;;
      *) continue ;;
    esac
    if [[ $_keep_mock = 1 ]]; then
      case "$_name" in ANTHROPIC_BASE_URL | ANTHROPIC_API_KEY) continue ;; esac
    fi
    if [ "$_keep_guest" = 1 ] && native_auth_pin_guest_keeps "$_name"; then continue; fi
    unset "$_name" || _failed=1
  done
  _name=_name
  [[ ${!_name} == _name ]] || _failed=1
  for _name in "${!A@}" "${!a@}" "${!C@}" "${!c@}"; do
    case "$_name" in
      [Aa][Nn][Tt][Hh][Rr][Oo][Pp][Ii][Cc]_* | [Cc][Ll][Aa][Uu][Dd][Ee]_[Cc][Oo][Dd][Ee]_[Uu][Ss][Ee]_*) ;;
      *) continue ;;
    esac
    if [[ $_keep_mock = 1 ]]; then
      case "$_name" in ANTHROPIC_BASE_URL | ANTHROPIC_API_KEY) continue ;; esac
    fi
    if [ "$_keep_guest" = 1 ] && native_auth_pin_guest_keeps "$_name"; then continue; fi
    _failed=1
  done
  [[ $_failed = 0 ]]
}

native_auth_scrub_env() {
  local v
  for v in $(compgen -e); do
    case "$v" in
      CLAUDE_CODE_OAUTH_TOKEN) ;;
      CLAUDECODE | AI_AGENT | CLAUDE_PID | CLAUDE_EFFORT | CLAUDE_JOB_DIR | CLAUDE_CODE_* | HIMMEL_API_* | LQ_API_* | HIMMEL_DOTENV_FILE | HIMMEL_CLAUDE_LANE) unset "$v" ;;
    esac
  done
}

native_auth_pin_screen_settings() {
  local _payload="${1:-}" _rc
  command -v node >/dev/null 2>&1 || {
    echo "native-auth-pin: REFUSED - cannot screen the --settings payload (node not found); an unscreened payload might pull headless claude off native auth." >&2
    return 3
  }
  if node -e '
const s = process.argv[1];
const inline = s.trim().charAt(0) === "{";
let j;
try {
  j = JSON.parse(inline ? s : require("fs").readFileSync(s, "utf8"));
} catch (e) { process.exit(2); }
for (const k of Object.keys((j && j.env) || {})) {
  const u = k.toUpperCase();
  if (u.indexOf("ANTHROPIC_") === 0 || u.indexOf("CLAUDE_CODE_USE_") === 0) process.exit(3);
}
process.exit(0);
' "$_payload"; then
    return 0
  else
    _rc=$?
    echo "native-auth-pin: REFUSED - --settings payload sets env.ANTHROPIC_* / env.CLAUDE_CODE_USE_* (or is unparseable/unreadable, node rc=$_rc); it would pull headless claude off native auth." >&2
    return 3
  fi
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  echo "usage: native-auth-pin.sh is a sourceable library -- source it, then call native_auth_pin_env or native_auth_pin_screen_settings <payload>" >&2
  exit 2
fi
