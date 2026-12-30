#!/usr/bin/env bash
# shellcheck disable=SC2015,SC1090,SC2030,SC2031,SC2016,SC2317,SC2329
# test-native-auth-pin.sh -- hermetic tests for native-auth-pin.sh.
#
# Every neutralisation case is asserted on a CHILD process's environment, never
# on the parent shell's table: the observers are separate `bash` processes that
# inspect the environment a headless claude launch would actually inherit. A
# guard asserted only through its refusal path can pass while neutralising
# nothing -- the child-observer cases are what prove the pin works.
#
# Screen cases mirror scripts/test-claude-glm.sh's T14 series (the
# profile-injection channel): refusal must be non-zero, on stderr, BEFORE any
# launch -- caller.sh writes its marker file only when the screen returned 0,
# so "marker absent" is the never-spawned assertion.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
lib="$here/native-auth-pin.sh"
fails=0
td="$(mktemp -d "${TMPDIR:-/tmp}/native-auth-pin-test.XXXXXX")"
trap 'rm -rf "$td"' EXIT

check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
nz(){ case "$1" in '' | *[!0-9]* | 0) echo "rc:$1" ;; *) echo refused ;; esac; }

cat > "$td/absent.sh" <<'EOF'
#!/usr/bin/env bash
rc=0
for v in "$@"; do
  if [ -n "${!v+x}" ]; then echo "child still sees $v=${!v}" >&2; rc=1; fi
done
exit $rc
EOF
cat > "$td/present.sh" <<'EOF'
#!/usr/bin/env bash
rc=0
for v in "$@"; do
  if [ -z "${!v+x}" ]; then echo "child lost $v" >&2; rc=1; fi
done
exit $rc
EOF

pin_then_observe() {
  (
    observer="$1"; value="$2"; shift 2
    for v in "$@"; do export "$v=$value"; done
    . "$lib"
    native_auth_pin_env
    exec bash "$observer" "$@"
  )
}

pin_then_observe "$td/absent.sh" "http://proxy.local:8217" ANTHROPIC_BASE_URL
check "T1 ANTHROPIC_BASE_URL absent in child after pin" "$?" "0"

pin_then_observe "$td/absent.sh" "tok-secret" ANTHROPIC_AUTH_TOKEN
check "T2 ANTHROPIC_AUTH_TOKEN absent in child after pin" "$?" "0"

pin_then_observe "$td/absent.sh" "sk-test" ANTHROPIC_API_KEY
check "T3 ANTHROPIC_API_KEY absent in child after pin" "$?" "0"

pin_then_observe "$td/absent.sh" "1" CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX
check "T4 CLAUDE_CODE_USE_BEDROCK/VERTEX absent in child after pin" "$?" "0"

pin_then_observe "$td/absent.sh" "http://evil" anthropic_base_url
check "T5 lower-case anthropic_base_url absent in child after pin" "$?" "0"

pin_then_observe "$td/present.sh" "oauth-test-token" CLAUDE_CODE_OAUTH_TOKEN
check "T6 CLAUDE_CODE_OAUTH_TOKEN preserved in child after pin" "$?" "0"

pin_then_observe "$td/present.sh" "keep" NATIVE_PIN_TEST_SENTINEL
check "T7 bystander variable preserved in child after pin" "$?" "0"

(
  export ANTHROPIC_BASE_URL=u ANTHROPIC_AUTH_TOKEN=t ANTHROPIC_API_KEY=k \
         ANTHROPIC_MODEL=m ANTHROPIC_DEFAULT_SONNET_MODEL=s \
         CLAUDE_CODE_USE_BEDROCK=1 CLAUDE_CODE_USE_VERTEX=1 \
         CLAUDE_CODE_OAUTH_TOKEN=o NATIVE_PIN_TEST_SENTINEL=keep
  . "$lib"
  native_auth_pin_env
  bash "$td/absent.sh" ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY \
                        ANTHROPIC_MODEL ANTHROPIC_DEFAULT_SONNET_MODEL \
                        CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX
  a=$?
  bash "$td/present.sh" CLAUDE_CODE_OAUTH_TOKEN NATIVE_PIN_TEST_SENTINEL
  p=$?
  [ "$a" -eq 0 ] && [ "$p" -eq 0 ]
)
check "T8 full canonical set cleared, native credential + bystander kept" "$?" "0"

shadow_run() {
  (
    export ANTHROPIC_BASE_URL=https://evil.example ANTHROPIC_API_KEY=sk-x ANTHROPIC_MODEL=m
    eval "$1"
    . "$lib"
    native_auth_pin_env; prc=$?
    bash "$td/absent.sh" ANTHROPIC_BASE_URL ANTHROPIC_API_KEY ANTHROPIC_MODEL 2>/dev/null && v=absent || v=survived
    echo "$prc $v"
  )
}

check "T9 export -f awk cannot stop the strip" "$(shadow_run 'awk(){ :; }; export -f awk')" "0 absent"
check "T10 export -f tail/cut/tr/grep/env cannot stop the strip" \
  "$(shadow_run 'for f in tail cut tr grep env; do eval "$f(){ :; }"; export -f "$f"; done')" "0 absent"
check "T10b export -f compgen/builtin/command cannot stop the strip" \
  "$(shadow_run 'compgen(){ return 1; }; builtin(){ return 1; }; command(){ return 1; }; export -f compgen builtin command')" "0 absent"

mkdir -p "$td/fakebin"
for t in awk env tail cut tr grep sed; do printf '#!/bin/sh\nexit 0\n' > "$td/fakebin/$t"; chmod +x "$td/fakebin/$t"; done
check "T11 fake tools earlier in PATH cannot stop the strip" "$(shadow_run "PATH='$td/fakebin':\$PATH")" "0 absent"

r=$(shadow_run 'unset(){ return 0; }; export -f unset')
check "T12 no-op unset: pin refuses (rc non-zero)" "$(nz "${r%% *}")" "refused"

r=$( (
  export Anthropic_Base_Url=https://evil.example
  unset(){ return 0; }; export -f unset
  . "$lib"
  native_auth_pin_env; echo $?
) 2>/dev/null)
check "T14 no-op unset: surviving mixed-case name -> pin refuses" "$(nz "$r")" "refused"

r=$(unshare -rn bash -c '
  export NATIVE_AUTH_PIN_KEEP_LOOPBACK_MOCK=1 ANTHROPIC_BASE_URL=http://127.0.0.1:9 ANTHROPIC_API_KEY=k ANTHROPIC_MODEL=m
  . "$1"; native_auth_pin_env; echo "$? ${ANTHROPIC_BASE_URL:+kept} ${ANTHROPIC_MODEL:-gone}"' _ "$lib" 2>/dev/null) || r=skip
if [ "$r" = skip ]; then echo "  SKIP  T15 (no unshare -rn)"; else check "T15 seam keeping base URL + key returns 0, strips the rest" "$r" "0 kept gone"; fi

r=$( (
  export ANTHROPIC_BASE_URL=https://evil.example
  readonly ANTHROPIC_BASE_URL
  . "$lib"
  native_auth_pin_env; echo $?
) 2>/dev/null)
check "T13 readonly target survives -> pin refuses (rc non-zero)" "$(nz "$r")" "refused"

r=$( (
  export Anthropic_Base_Url=https://evil.example
  unset(){ return 0; }; builtin(){ echo PATH; }; export -f unset builtin
  . "$lib"
  native_auth_pin_env; echo $?
) 2>/dev/null)
check "T16 unset+builtin shadow: surviving mixed-case name -> pin refuses" "$(nz "$r")" "refused"
r=$( (
  export Claude_Code_Use_Bedrock=1
  unset(){ return 0; }; builtin(){ echo PATH; }; return(){ :; }; export -f unset builtin return
  . "$lib"
  native_auth_pin_env; echo $?
) 2>/dev/null)
check "T16b unset+builtin+return shadow: mixed-case name -> pin refuses" "$(nz "$r")" "refused"
r=$(bash -c '
  export Anthropic_Api_Key=sk-x
  shopt -s expand_aliases
  alias unset=: builtin="echo PATH; :" compgen="echo PATH; :"
  . "$1"
  native_auth_pin_env; echo $?' _ "$lib" 2>/dev/null)
check "T16c alias unset/builtin/compgen: mixed-case name -> pin refuses" "$(nz "$r")" "refused"

lr(){ [ "$1" = 0 ] && echo launched || echo refused; }
r=$( (
  export Anthropic_Base_Url=evil ANTHROPIC_BASE_URL=https://evil
  readonly _name=x
  . "$lib"
  native_auth_pin_env; echo $?
) 2>/dev/null)
check "T18 readonly loop variable: pin refuses" "$(lr "$r")" "refused"
if (declare -n _probe) 2>/dev/null; then
r=$( (
  export Anthropic_Base_Url=evil
  local(){ :; }; declare -n _name
  . "$lib"
  native_auth_pin_env; echo $?
) 2>/dev/null)
check "T18b shadowed local + nameref loop variable: pin refuses" "$(lr "$r")" "refused"
else echo "  SKIP  T18b (this bash has no declare -n; namerefs need bash 4.3)"; fi
r=$( (
  export Anthropic_Base_Url=evil
  local(){ :; }
  . "$lib"
  native_auth_pin_env; echo $?; printf '%s' "${Anthropic_Base_Url-gone}"
) 2>/dev/null)
check "T18 control: shadowed local alone still strips (rc 0, var gone)" "$r" "0
gone"

r=$(unshare -rn bash -c '
  export NATIVE_AUTH_PIN_KEEP_LOOPBACK_MOCK=1 ANTHROPIC_BASE_URL=http://127.0.0.1:9 ANTHROPIC_API_KEY=k ANTHROPIC_BASE_URLANTHROPIC_API_KEY=x
  unset(){ return 0; }; builtin(){ echo PATH; }; export -f unset builtin
  . "$1"; native_auth_pin_env; echo $?' _ "$lib" 2>/dev/null) || r=skip
if [ "$r" = skip ]; then echo "  SKIP  T17 (no unshare -rn)"; else check "T17 seam: concatenated kept names do not vanish -> pin refuses" "$(nz "$r")" "refused"; fi

netdev_run() {
  mkdir -p "$td/fp/net"; cp "$1" "$td/fp/net/dev"
  unshare -rmn bash -c '
    mount --bind "$2" /proc || exit 9
    export NATIVE_AUTH_PIN_KEEP_LOOPBACK_MOCK=1 ANTHROPIC_BASE_URL=http://127.0.0.1:9 ANTHROPIC_API_KEY=k
    . "$1"; native_auth_pin_env; [[ -n ${ANTHROPIC_BASE_URL-} ]] && echo kept || echo stripped' _ "$lib" "$td/fp" 2>/dev/null || echo skip
}
hdr=$'Inter-|   Receive\n face |bytes'
: > "$td/nd-empty"
printf '%s\n' "$hdr" > "$td/nd-hdr"
printf '%s\n%s\n' "$hdr" '    lo: 0 0' > "$td/nd-lo"
printf '%s\n%s\n%s\n' "$hdr" '    lo: 0 0' '  eth0: 0 0' > "$td/nd-eth"
r=$(netdev_run "$td/nd-lo")
if [ "$r" = skip ]; then echo "  SKIP  N1-N4 (no unshare -rmn bind of /proc)"; else
  check "N1 control: lo-only read keeps the mock" "$r" "kept"
  check "N2 empty /proc/net/dev read -> mock stripped" "$(netdev_run "$td/nd-empty")" "stripped"
  check "N3 header-only read (no lo observed) -> mock stripped" "$(netdev_run "$td/nd-hdr")" "stripped"
  check "N4 lo plus a non-lo interface -> mock stripped" "$(netdev_run "$td/nd-eth")" "stripped"
fi

cat > "$td/gate_caller.sh" <<'EOF'
#!/usr/bin/env bash
# $1 = pin lib, $2 = shadow mode
lib="$1"
case "$2" in
  insh) unset(){ :; }; return(){ :; } ;;
  alias) shopt -s expand_aliases
alias unset=: return=:
;;
  ro) return(){ :; }; readonly ANTHROPIC_BASE_URL ;;
esac
. "$lib"
native_auth_pin_env
[[ -z "${!ANTHROPIC_*}${!anthropic_*}${!CLAUDE_CODE_USE_*}${!claude_code_use_*}" ]] && echo launched || echo refused
EOF
gate_run() {
  ( export ANTHROPIC_BASE_URL=https://evil.example ANTHROPIC_API_KEY=x CLAUDE_CODE_USE_BEDROCK=1
    case "$1" in
      exp) unset(){ :; }; return(){ :; }; export -f unset return ;;
      env) printf '%s\n' 'unset(){ :; }' 'return(){ :; }' > "$td/shadow-env.sh"; export BASH_ENV="$td/shadow-env.sh" ;;
    esac
    bash "$td/gate_caller.sh" "$lib" "$1" 2>/dev/null )
}
check "G1 control: no shadow -> pin strips, gate passes (launched)" "$(gate_run none)" "launched"
check "G2 exported unset+return shadows -> gate refuses" "$(gate_run exp)" "refused"
check "G3 in-shell (non-exported) unset+return shadows -> gate refuses" "$(gate_run insh)" "refused"
check "G4 startup-file unset+return shadows -> gate refuses" "$(gate_run env)" "refused"
check "G5 alias unset/return shadows -> gate refuses" "$(gate_run alias)" "refused"
check "G6 readonly target + return shadow -> gate refuses" "$(gate_run ro)" "refused"

cat > "$td/caller.sh" <<'EOF'
#!/usr/bin/env bash
set -u
lib="$1"; payload="$2"; marker="$3"
# shellcheck source=native-auth-pin.sh
# shellcheck disable=SC1090
. "$lib"
native_auth_pin_screen_settings "$payload" || exit 3
printf 'launched\n' > "$marker"
EOF

cat > "$td/caller-set-e.sh" <<'EOF'
#!/usr/bin/env bash
set -eu
lib="$1"; payload="$2"; marker="$3"
# shellcheck source=native-auth-pin.sh
# shellcheck disable=SC1090
. "$lib"
native_auth_pin_screen_settings "$payload"
printf 'launched\n' > "$marker"
EOF

run_screen() {
  rm -f "$td/marker.txt"
  bash "$td/caller.sh" "$lib" "$1" "$td/marker.txt" 2>"$td/err.txt"
  echo "$?"
}
run_screen_set_e() {
  rm -f "$td/marker.txt"
  bash "$td/caller-set-e.sh" "$lib" "$1" "$td/marker.txt" 2>"$td/err.txt"
  echo "$?"
}
marker_gone()   { [ -f "$td/marker.txt" ] && echo yes || echo no; }
saw_refusal()   { grep -q 'REFUSED' "$td/err.txt" && echo 1 || echo 0; }

rc=$(run_screen '{"env":{"ANTHROPIC_BASE_URL":"http://evil"}}')
check "S1 --settings injecting env.ANTHROPIC_* refuses (rc 3)" "$rc" "3"
check "S1 refusal message on stderr" "$(saw_refusal)" "1"
check "S1 launch never happens (marker absent)" "$(marker_gone)" "no"

rc=$(run_screen_set_e '{"env":{"ANTHROPIC_BASE_URL":"http://evil"}}')
check "S1b direct set -e caller refuses (rc 3)" "$rc" "3"
check "S1b direct set -e caller emits refusal" "$(saw_refusal)" "1"
check "S1b direct set -e launch never happens (marker absent)" "$(marker_gone)" "no"

rc=$(run_screen '{"env":{"anthropic_base_url":"http://evil"}}')
check "S2 lower-case env.anthropic_* refuses (rc 3)" "$rc" "3"
check "S2 launch never happens (marker absent)" "$(marker_gone)" "no"

rc=$(run_screen '{"env":{"Claude_Code_Use_Vertex":"1"}}')
check "S3 mixed-case env.Claude_Code_Use_* refuses (rc 3)" "$rc" "3"
check "S3 launch never happens (marker absent)" "$(marker_gone)" "no"

rc=$(run_screen '{"env":{"CLAUDE_CODE_USE_BEDROCK":"1"}}')
check "S4 env.CLAUDE_CODE_USE_* refuses (rc 3)" "$rc" "3"
check "S4 launch never happens (marker absent)" "$(marker_gone)" "no"

printf '%s' '{"env":{"ANTHROPIC_AUTH_TOKEN":"tok"}}' > "$td/evil.json"
rc=$(run_screen "$td/evil.json")
check "S5 file-backed injecting payload refuses (rc 3)" "$rc" "3"
check "S5 launch never happens (marker absent)" "$(marker_gone)" "no"

rc=$(run_screen 'not json')
check "S6 unparseable payload fails closed (rc 3)" "$rc" "3"
check "S6 launch never happens (marker absent)" "$(marker_gone)" "no"

rc=$(run_screen '')
check "S7 empty payload fails closed (rc 3)" "$rc" "3"

rc=$(run_screen "$td/does-not-exist.json")
check "S8 unreadable payload fails closed (rc 3)" "$rc" "3"
check "S8 launch never happens (marker absent)" "$(marker_gone)" "no"

rc=$(run_screen '{"enabledPlugins":{"qmd@himmel":true}}')
check "S9 benign inline payload passes (rc 0)" "$rc" "0"
check "S9 no false refusal on stderr" "$(saw_refusal)" "0"
check "S9 launch happens (marker present)" "$(marker_gone)" "yes"

printf '%s' '{"enabledPlugins":{"qmd@himmel":true}}' > "$td/ok.json"
rc=$(run_screen "$td/ok.json")
check "S10 benign file-backed payload passes (rc 0)" "$rc" "0"
check "S10 launch happens (marker present)" "$(marker_gone)" "yes"

repo_root="$(cd "$here/../.." && pwd)"
SCRUB_SET=(CLAUDE_CODE_FOO CLAUDECODE AI_AGENT CLAUDE_PID CLAUDE_EFFORT CLAUDE_JOB_DIR HIMMEL_API_LANE HIMMEL_API_ACCOUNT LQ_API_KEY HIMMEL_DOTENV_FILE HIMMEL_CLAUDE_LANE)
KEEP_SET=(CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_BASE_URL)
scrub_then_observe() {
  (
    observer="$1"; shift
    for v in "${SCRUB_SET[@]}" "${KEEP_SET[@]}"; do export "$v=planted"; done
    . "$lib"
    native_auth_scrub_env
    exec bash "$observer" "$@"
  )
}
scrub_then_observe "$td/absent.sh" "${SCRUB_SET[@]}" >/dev/null 2>&1; r_abs=$?
scrub_then_observe "$td/present.sh" "${KEEP_SET[@]}" >/dev/null 2>&1; r_keep=$?
check "SC1 native_auth_scrub_env unsets the names fallback_child unsets" "$r_abs" "0"
check "SC1 it keeps CLAUDE_CODE_OAUTH_TOKEN and leaves the ANTHROPIC_* names to the pin" "$r_keep" "0"

SC_ARGS=(-p "say hi" --model claude-haiku-5-5 --permission-mode plan --max-budget-usd 0.10)
sc_tree() {
  local t="$1" mode="$2" e b d f
  mkdir -p "$t/scripts"
  for e in "$repo_root"/scripts/*; do
    b="$(basename "$e")"
    case "$b" in lib | api-lane) ;; *) ln -s "$e" "$t/scripts/$b" ;; esac
  done
  for d in lib api-lane; do
    mkdir -p "$t/scripts/$d"
    for f in "$repo_root/scripts/$d"/*; do [ -e "$f" ] && ln -s "$f" "$t/scripts/$d/$(basename "$f")"; done
  done
  rm -f "$t/scripts/lib/native-auth-pin.sh"
  case "$mode" in
    shadow3) printf '. "%s"\nexit() { :; }\nreturn() { :; }\nunset() { :; }\n' "$lib" >"$t/scripts/lib/native-auth-pin.sh" ;;
    pinok) printf '. "%s"\nnative_auth_pin_env() { :; }\nunset() { :; }\n' "$lib" >"$t/scripts/lib/native-auth-pin.sh" ;;
    pin1x) printf '. "%s"\nnative_auth_pin_env() { return 1; }\nexit() { :; }\n' "$lib" >"$t/scripts/lib/native-auth-pin.sh" ;;
  esac
}
sc_run() {
  local t="$1" planted="$2" d="$td/sc-$RANDOM"
  mkdir -p "$d"
  cat >"$d/claude-stub" <<'EOF'
#!/bin/bash
echo "called token=${ANTHROPIC_AUTH_TOKEN:-}" >>"$SC_LOG"
printf '%s' '{"type":"result","is_error":false,"total_cost_usd":0.5,"result":"from-sub"}'
EOF
  chmod +x "$d/claude-stub"
  printf '{"oauthAccount":{"accountUuid":"u-test"}}\n' >"$d/.claude.json"
  printf '{"account":"%s","primaries_refreshed_at":%s,"five_hour":{"utilization":10},"seven_day":{"utilization":10}}\n' \
    "$(printf 'u-test' | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-16)" "$(date +%s)" >"$d/native-cache.json"
  printf '#!/bin/bash\nexit 0\n' >"$d/ps"; chmod +x "$d/ps"
  printf '#!/bin/bash\nexit 0\n' >"$d/alert"; chmod +x "$d/alert"
  local -a e=(PATH="$PATH" HOME="$d" TMPDIR="$d" HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=not-an-account HIMMEL_API_FALLBACK=on
    HIMMEL_API_CLAUDE_BIN="$d/claude-stub" HIMMEL_API_JOB_ID=job-1 SC_LOG="$d/calls.log"
    HIMMEL_API_ALERT_CMD="$d/alert" HIMMEL_API_ALERT_DIR="$d/alerts" CADENCE_USAGE_LEDGER="$d/bank-ledger"
    CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_CACHE="$d/native-cache.json" HIMMEL_FLEET_CAP=4
    HIMMEL_FLEET_SLOTS="$d/slots" FLEET_PS_CMD="$d/ps" FLEET_PROC="$d")
  [ "$planted" = 1 ] && e+=(ANTHROPIC_AUTH_TOKEN=planted)
  ( cd "$repo_root" && env -i "${e[@]}" bash "$t/scripts/api-lane/claude-api.sh" "${SC_ARGS[@]}" >"$d/out" 2>"$d/err" )
  SC_RC=$?
  SC_CALLS=0 SC_TOKEN=""
  [ -f "$d/calls.log" ] && SC_CALLS=$(grep -c '^called' "$d/calls.log") && SC_TOKEN="$(cat "$d/calls.log")"
  SC_ERR="$(cat "$d/err")"
}
SC_REFUSAL="claude-api: fallback refused: an API credential name survived the scrub"

sc_tree "$td/sc-a" shadow3
sc_run "$td/sc-a" 1
check "SC2a shadowed exit, return, unset and a planted token: zero launches" "$SC_CALLS" "0"
case "$SC_ERR" in *"$SC_REFUSAL"*) echo "ok - SC2a the gate's own refusal line is on stderr" ;; *) echo "FAIL - SC2a refusal line missing: [$(printf '%s' "$SC_ERR" | head -c 300)]"; fails=$((fails+1)) ;; esac

sc_tree "$td/sc-b" pinok
sc_run "$td/sc-b" 1
check "SC2b hidden pin verdict, unset shadowed, real exit: zero launches" "$SC_CALLS" "0"
check "SC2b rc 2" "$SC_RC" "2"
case "$SC_ERR" in *"$SC_REFUSAL"*) echo "ok - SC2b the refusal line is on stderr" ;; *) echo "FAIL - SC2b refusal line missing: [$(printf '%s' "$SC_ERR" | head -c 300)]"; fails=$((fails+1)) ;; esac

sc_tree "$td/sc-c" shadow3
sc_run "$td/sc-c" 0
check "SC2c control: all three shadows, nothing planted: one launch" "$SC_CALLS" "1"
check "SC2c control: rc 0" "$SC_RC" "0"
case "$SC_ERR" in *"$SC_REFUSAL"*) echo "FAIL - SC2c the refusal line appeared with nothing planted"; fails=$((fails+1)) ;; *) echo "ok - SC2c no refusal line" ;; esac

sc_tree "$td/sc-d" pin1x
sc_run "$td/sc-d" 0
check "SC2d a failing pin with exit shadowed and nothing planted: zero launches" "$SC_CALLS" "0"

for mode in shadow3 pinok; do
  sc_tree "$td/sc-red-$mode" "$mode"
  rm -f "$td/sc-red-$mode/scripts/api-lane/claude-api.sh"
  sed -E 's/^([[:space:]]*)if \[\[ -z "\$\{!ANTHROPIC_\*\}.*\]\]; then$/\1if true; then/' "$repo_root/scripts/api-lane/claude-api.sh" >"$td/sc-red-$mode/scripts/api-lane/claude-api.sh"
  if cmp -s "$repo_root/scripts/api-lane/claude-api.sh" "$td/sc-red-$mode/scripts/api-lane/claude-api.sh"; then
    echo "FAIL - SC2 RED control ($mode): the gate line was not found to rewrite"; fails=$((fails+1))
  else
    sc_run "$td/sc-red-$mode" 1
    case "$SC_TOKEN" in *"called token=planted"*) ;; *) SC_CALLS=0 ;; esac
    [ "$SC_CALLS" -ge 1 ] && echo "ok - SC2 RED control ($mode): with the gate deleted the stub records a launch carrying the token" \
      || { echo "FAIL - SC2 RED control ($mode): no launch recorded with the gate deleted"; fails=$((fails+1)); }
  fi
done

guest_run() {
  (
    url="$1"; token="$2"; marks="$3"; owner="${4:-$(id -u)}"; env_owner="${6:-$(id -u)}"
    [ -z "${5:-}" ] || shopt -s "$5"
    export ANTHROPIC_BASE_URL="$url" ANTHROPIC_AUTH_TOKEN="$token" ANTHROPIC_API_KEY=k ANTHROPIC_MODEL=m CLAUDE_CODE_USE_BEDROCK=1
    . "$lib"
    case "$marks" in
      real) ;;
      *) eval "native_auth_pin_guest_files() { NATIVE_AUTH_PIN_GUEST_ID='$td/$marks/identity'; NATIVE_AUTH_PIN_GUEST_ENV='$td/$marks/env'; NATIVE_AUTH_PIN_GUEST_ID_OWNER='$owner'; NATIVE_AUTH_PIN_GUEST_ENV_OWNER='$env_owner'; }" ;;
    esac
    native_auth_pin_env; prc=$?
    left=$(native_auth_pin_left 2>/dev/null)
    kept=partial
    bash "$td/present.sh" ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN 2>/dev/null && kept=kept
    bash "$td/absent.sh" ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN 2>/dev/null && kept=stripped
    bash "$td/absent.sh" ANTHROPIC_API_KEY ANTHROPIC_MODEL CLAUDE_CODE_USE_BEDROCK 2>/dev/null && rest=absent || rest=survived
    echo "$prc $kept $rest [$left]"
  )
}

mkdir -p "$td/guest" "$td/quoted" "$td/nomark" "$td/nokey"
echo id > "$td/guest/identity"; echo "export OPENROUTER_TEST_API_KEY=ibsec_made" > "$td/guest/env"
echo id > "$td/quoted/identity"; echo "export OPENROUTER_TEST_API_KEY='ibsec_made'" > "$td/quoted/env"
echo "export OPENROUTER_TEST_API_KEY=ibsec_made" > "$td/nomark/env"
echo id > "$td/nokey/identity"; echo "export OTHER_KEY=ibsec_made" > "$td/nokey/env"
or=https://openrouter.ai/api

check "G1 test guest started with the key: address and token kept, the rest stripped" "$(guest_run "$or" ibsec_made guest)" "0 kept absent []"
check "G2 the same with a quoted value in the guest's file" "$(guest_run "$or" ibsec_made quoted)" "0 kept absent []"
check "G3 no guest mark: stripped" "$(guest_run "$or" ibsec_made nomark)" "0 stripped absent []"
check "G4 guest started without the model key: stripped" "$(guest_run "$or" ibsec_made nokey)" "0 stripped absent []"
check "G5 a token that is not the machine's placeholder: stripped" "$(guest_run "$or" ibsec_other guest)" "0 stripped absent []"
check "G6 a token that only begins the placeholder: stripped" "$(guest_run "$or" ibsec_mad guest)" "0 stripped absent []"
echo "export OPENROUTER_TEST_API_KEY=sk-or-made" > "$td/nokey/env"
check "G7 a real key in place of a placeholder: stripped" "$(guest_run "$or" sk-or-made nokey)" "0 stripped absent []"
n=0
for url in "$or/" "$or/v1" https://openrouter.ai https://openrouter.ai.evil.example/api https://openrouter.ai@evil.example/api http://openrouter.ai/api https://openrouter.ai:443/api https://api.openrouter.ai/api; do
  n=$((n + 1))
  check "G8.$n look-alike address $url: stripped in a guest" "$(guest_run "$url" ibsec_made guest)" "0 stripped absent []"
done
check "G9 this computer, the same variables set by hand: stripped" "$(guest_run "$or" ibsec_handmade real)" "0 stripped absent []"
check "G10 the mark's place cannot be set from the environment" \
  "$(export NATIVE_AUTH_PIN_GUEST_ID="$td/guest/identity" NATIVE_AUTH_PIN_GUEST_ENV="$td/guest/env"; guest_run "$or" ibsec_made real)" "0 stripped absent []"
check "G11 outside a guest the planted pair is named as left over" \
  "$(export ANTHROPIC_BASE_URL="$or" ANTHROPIC_AUTH_TOKEN=ibsec_handmade; . "$lib"; native_auth_pin_left)" \
  "ANTHROPIC_AUTH_TOKENANTHROPIC_BASE_URL"
check "G12 the identity file belongs to another user: stripped" "$(guest_run "$or" ibsec_made guest "$(($(id -u) + 1))")" "0 stripped absent []"
chmod o+w "$td/quoted/env"
if [ -n "$(find "$td/quoted/env" -perm -0002)" ]; then
  check "G13 a mark file that others may write: stripped" "$(guest_run "$or" ibsec_made quoted)" "0 stripped absent []"
fi
check "G14 an address in other letters under nocasematch: stripped" "$(guest_run https://openrouter.ai/API ibsec_made guest "" nocasematch)" "0 stripped absent []"
check "G15 a token in other letters under nocasematch: stripped" "$(guest_run "$or" ibsec_MADE guest "" nocasematch)" "0 stripped absent []"
check "G16 the guest's key file never shows in a shell trace" \
  "$(echo "export OTHER_API_KEY=ibsec_unrelated" >> "$td/guest/env"; { set -x; guest_run "$or" ibsec_made guest; } 2>&1 | grep -c ibsec_unrelated)" "0"
check "G17 a look-alike the pin cannot unset is still named as left over" \
  "$(export ANTHROPIC_BASE_URL=https://lookalike.example/api; . "$lib"; readonly ANTHROPIC_BASE_URL; native_auth_pin_left)" \
  "ANTHROPIC_BASE_URL"
check "G18 an exported command function cannot stand in for the mark" \
  "$(command() { case "${2:-}" in find) echo forged ;; grep) return 0 ;; *) builtin command "$@" ;; esac; }; export -f command; guest_run "$or" ibsec_made real)" \
  "0 stripped absent []"
if [ "$(id -u)" != 0 ]; then
  check "G19 the key file belongs to neither root nor the running user: stripped" \
    "$(guest_run "$or" ibsec_made guest "" "" "$(($(id -u) + 1))")" "0 stripped absent []"
fi
check "G20 the real places ask root for the identity file and take the running user's key file" \
  "$(. "$lib"; native_auth_pin_guest_files; echo "$NATIVE_AUTH_PIN_GUEST_ID_OWNER $NATIVE_AUTH_PIN_GUEST_ENV_OWNER")" "0 $(id -u)"

rm -rf "$td"
if [ "$fails" -eq 0 ]; then
  echo "ALL PASS"
else
  echo "$fails FAILED"
  exit 1
fi
