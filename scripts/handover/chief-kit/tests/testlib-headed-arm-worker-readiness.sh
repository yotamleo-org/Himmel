# shellcheck shell=bash
# sourced-lib: only ever sourced by test-headed-arm-worker-d.sh and -e.sh
# shellcheck disable=SC2015,SC2034,SC2154,SC2329  # the parts that source this file set, read and call what it defines
# scripts/handover/chief-kit/tests/testlib-headed-arm-worker-readiness.sh - the readiness launch fixture (section 17s)
# that test-headed-arm-worker-d.sh and -e.sh share. Sourced after testlib-headed-arm-worker.sh, never run.

export HEADED_ARM_CPUSLICE=off
haw_ready26_env
haw_consult_env

HERE="$LAUNCH_TREE/scripts/handover/chief-kit"; SCRIPT="$HERE/headed-arm-worker.sh"; HEADED_ARM="$HERE/../headed-arm.sh"
RS="$tmp/rs"; mkdir -p "$RS/hdir/u/r" "$RS/home/.claude" "$RS/repo" "$RS/bin" "$RS/primary/scripts/jira/dist" "$RS/primary-broken/scripts/jira/dist"
printf '#!/usr/bin/env bash\nexit 0\n' > "$RS/bin/claude"; chmod 755 "$RS/bin/claude"
RS_OUT="$tmp/rs-outside"; mkdir -p "$RS_OUT/canary-bin"; chmod 755 "$RS_OUT"
RS_CANARY_LOG="$RS_OUT/canary.log"; : > "$RS_CANARY_LOG"
for rs_c in claude curl; do
  printf '%s\n' '#!/usr/bin/env bash' "echo \"$rs_c \$*\" >> \"$RS_CANARY_LOG\"" 'exit 22' > "$RS_OUT/canary-bin/$rs_c"; chmod 755 "$RS_OUT/canary-bin/$rs_c"
done
rs_canary() { wc -l < "$RS_CANARY_LOG" 2>/dev/null | tr -d ' ' || true; }
rs_defsig=()
if env --default-signal=INT true >/dev/null 2>&1; then rs_defsig=(--default-signal=INT); fi
printf 'himmel-readiness-fixture-v1' > "$RS/.himmel-readiness-fixture"; chmod 600 "$RS/.himmel-readiness-fixture"; chmod 755 "$RS"
printf '%s\n' '#!/usr/bin/env bash' 'echo PROCEED' > "$RS/proceed-preflight.sh"; chmod 755 "$RS/proceed-preflight.sh"
rs_hook='{"hooks":{"PostToolUse":[{"hooks":[{"type":"command","command":"bash scripts/handover/queue-lock.sh self-heartbeat"}]}]}}'
printf '%s\n' "$rs_hook" > "$RS/home/.claude/settings.json"
mkdir -p "$RS/home-nohook/.claude" "$RS/home-off/.claude" "$RS/home-bad/.claude"
printf '{"hooks":{}}\n' > "$RS/home-nohook/.claude/settings.json"
printf '{"disableAllHooks":true,"hooks":{"PostToolUse":[{"hooks":[{"type":"command","command":"bash scripts/handover/queue-lock.sh self-heartbeat"}]}]}}\n' > "$RS/home-off/.claude/settings.json"
printf 'not json\n' > "$RS/home-bad/.claude/settings.json"
RS_QL="$(cd "$HERE/.." && pwd -P)/queue-lock.sh"
RS_SECRET="FAKE-SENTINEL-TOKEN-0000"
printf '%s\n' "import { appendFileSync } from 'node:fs'; appendFileSync('$RS/init-calls.log', 'init\n');" \
  "export const baseUrl = () => 'http://127.0.0.1:9';" "export const projectKey = () => 'FIXT';" \
  "export function authHeader() { return 'Basic ' + Buffer.from('fixture@example.invalid:$RS_SECRET').toString('base64'); }" > "$RS/primary/scripts/jira/dist/client.js"
printf '// fake primary CLI\n' > "$RS/primary/scripts/jira/dist/index.js"
printf '%s\n' "export const baseUrl = () => { throw new Error('JIRA_BASE_URL is not set'); };" "export const projectKey = () => 'FIXT';" "export const authHeader = () => 'Basic x';" > "$RS/primary-broken/scripts/jira/dist/client.js"
printf '// fake primary CLI\n' > "$RS/primary-broken/scripts/jira/dist/index.js"
rs_n=0
RS_FLAGS=()
RS_PROFILE=readiness
RS_HOME="$RS/home"
RS_DOC_KIND=plain
rs_status() { env HANDOVER_DIR="$RS/hdir" XDG_RUNTIME_DIR="$RS_D/xdg" bash "$RS_QL" status "$RS_DOC" 2>/dev/null | tail -n 1; }
rs_attempts() { find "$RS_D/xdg/himmel-readiness" -mindepth 1 2>/dev/null | wc -l | tr -d ' '; }
rs_lockdir() { find "$RS/hdir/.locks/queue" -maxdepth 1 -name "*$(basename "$RS_DOC" .md | tr -c 'A-Za-z0-9_\n-' '-')*.lock" 2>/dev/null | head -n 1; }
rs_managed_prepare() {
  local mf="$RS_DOC_DIR/x.fleet.json" ac="$RS_DOC_DIR/fleet-control.json"
  bash "$HERE/fleet-manifest.sh" control init "$mf" --target 4 >/dev/null 2>&1 || return 1
  jq '.mode = "active" | .generation = 2' "$ac" > "$ac.tmp" && mv "$ac.tmp" "$ac" || return 1
  bash "$HERE/fleet-manifest.sh" add "$mf" "$(cd "$RS_DOC_DIR" && pwd -P)/$(basename "$RS_DOC")" --lane native --pending >/dev/null 2>&1
}
rs_run_wrapper() {
  cd "$rs_cwd" && exec env ${rs_defsig[@]+"${rs_defsig[@]}"} PATH="$RS/bin:$RS_OUT/canary-bin:$PATH" IMPL_GUARD_OK='' HIMMEL_CONSOLE_LEG='' HOME="$RS_HOME" CLAUDE_CONFIG_DIR="$RS_HOME/.claude" XDG_RUNTIME_DIR="$RS_D/xdg" HANDOVER_DIR="$RS/hdir" \
    CLAUDE_CODE_SESSION_ID="launcher-scope-$rs_n" HEADED_ARM_WORKER_CLAUDE_BIN="$RS/bin/claude" \
    HEADED_ARM_WORKER_TARGET="$HEADED_ARM" HEADED_ARM_WORKER_PREFLIGHT="$RS/proceed-preflight.sh" \
    KONSOLE_CMD="$RS_D/konsole" PGREP_CMD="$RS_D/pgrep" WORKER_SESSION_REPO="$RS/repo" HEADED_ARM_LOCK_DIR="$RS_D/locks" HEADED_ARM_PROC="$RS_D/proc" \
    WORKER_SESSION_READINESS_FIXTURE="$RS" RS_QL="$RS_QL" "$@" bash "$SCRIPT" ${RS_FLAGS[@]+"${RS_FLAGS[@]}"} --profile "$RS_PROFILE" "$RS_NAME" "$rs_arg" "$RS_D/signal-never" "$PAST" "${RS_LOG_DIR:-$RS_D}/log" claude-sonnet-5-5 > "$RS_D/out" 2>&1
}
rs_launch() {
  rs_n=$((rs_n + 1))
  RS_DOC_DIR="$RS/hdir/u/r"
  [ "${RS_MANAGED:-0}" != 1 ] || { RS_DOC_DIR="$RS/hdir/m$rs_n"; mkdir -p "$RS_DOC_DIR"; }
  [ "${RS_DOC_OUTSIDE:-0}" != 1 ] || { RS_DOC_DIR="$tmp/rs-outside/docs"; mkdir -p "$RS_DOC_DIR"; }
  RS_D="$RS/c$rs_n"; RS_DOC="$RS_DOC_DIR/readiness-v1.$rs_n.0.md"; RS_NAME="${RS_NAME_FIXED:-PROJ-9999-rs$rs_n}"
  mk_launch_stubs "$RS_D" "$RS_NAME"; mkdir -p "$RS_D/xdg"; chmod 700 "$RS_D/xdg"
  case "${RS_PGREP:-}" in
    pre)
      printf '%s\n' '#!/usr/bin/env bash' 'exit 2' > "$RS_D/pgrep"
      ;;
    post)
      cat > "$RS_D/pgrep" <<'PGREP_EOF'
#!/usr/bin/env bash
if [ -e "$(dirname "$0")/confirmable" ]; then exit 2; fi
exit 1
PGREP_EOF
      ;;
  esac
  [ "${RS_PRE_CONFIRM:-0}" != 1 ] || : > "$RS_D/confirmable"
  case "$RS_DOC_KIND" in
    symlink) fx_brief "# target $rs_n" > "$RS/hdir/u/r/target-$rs_n.md"; ln -s "$RS/hdir/u/r/target-$rs_n.md" "$RS_DOC" ;;
    nofm) printf '# no front matter\n> **Prior art:** none found (qmd -c jira-himmel "fixture")\n' > "$RS_DOC" ;;
    oddname) RS_DOC="$RS_DOC_DIR/not-a-readiness-doc-$rs_n.md"; fx_brief "# odd name $rs_n" > "$RS_DOC" ;;
    *) fx_brief "# readiness v1.$rs_n.0 fixture" > "$RS_DOC" ;;
  esac
  [ "${RS_MANAGED:-0}" != 1 ] || rs_managed_prepare || echo "FAIL - 17s: the managed fleet fixture could not be built"
  RS_RC=0
  rs_arg="$RS_DOC"; rs_cwd="$PWD"
  [ "${RS_DOC_REL:-0}" != 1 ] || { rs_cwd="$(dirname "$RS_DOC")"; rs_arg="$(basename "$RS_DOC")"; }
  if [ -n "${RS_BG_UNTIL:-}" ]; then
    rs_run_wrapper "$@" &
    RS_BG_PID=$! RS_BG_D="$RS_D"
    local i=0
    while [ ! -e "$RS_BG_UNTIL" ] && [ "$i" -lt 400 ]; do
      sleep 0.05
      i=$((i + 1))
    done
    [ -e "$RS_BG_UNTIL" ]
    return
  fi
  if [ -n "${RS_SIGNAL_AFTER:-}" ]; then
    rs_run_wrapper "$@" &
    rs_pid=$!
    rs_i=0; while [ ! -e "$RS_SIGNAL_AFTER" ] && [ "$rs_i" -lt 400 ]; do sleep 0.05; rs_i=$((rs_i + 1)); done
    kill -"${RS_SIGNAL:-TERM}" "$rs_pid" 2>/dev/null
    RS_SECOND_SENT=0
    if [ -n "${RS_SECOND_SIGNAL:-}" ]; then
      sleep 0.2
      kill -"$RS_SECOND_SIGNAL" "$rs_pid" 2>/dev/null && RS_SECOND_SENT=1
    fi
    wait "$rs_pid" || RS_RC=$?
  else
    ( rs_run_wrapper "$@" ) || RS_RC=$?
  fi
  rs_launch_result
}
rs_bg_finish() {
  RS_D="$RS_BG_D" RS_RC=0
  wait "$RS_BG_PID" || RS_RC=$?
  rs_launch_result
}
rs_launch_result() {
  [ -z "${RS_DEBUG:-}" ] || { echo "--- rs$rs_n rc=$RS_RC"; cat "$RS_D/out"; }
  [ "$RS_RC" -ne 0 ] || wait_record "$RS_D" || true
  RS_SID="$(grep -oE 'WORKER_SESSION_ID=[0-9a-f-]{36}' "$RS_D/record" 2>/dev/null | head -n 1 | cut -d= -f2)" # swallow-ok: a launch that was refused leaves no record; the rows assert on the empty id
  RS_A="$RS_D/xdg/himmel-readiness/$RS_SID"
}
rs_decode() { local el; while IFS= read -r -d '' el; do printf '[%s]' "$el"; done; printf '\n'; }
rs_msg() { contains "17s $1" "$(cat "$RS_D/out" 2>/dev/null)" "$2"; } # swallow-ok: a missing output makes the contains row fail
rs_refused() {
  check "17s refuses $1: non-zero exit" "$([ "$RS_RC" -ne 0 ] && echo yes || echo no)" "yes"
  check "17s refuses $1: never reached konsole" "$([ -e "$RS_D/record" ] && echo launched || echo no)" "no"
  check "17s refuses $1: the queue lock is still free (nothing acquired)" "$(rs_status)" "free"
  check "17s refuses $1: no private attempt directory is left behind" "$(rs_attempts)" "0"
  check "17s refuses $1: no lock directory was created" "$([ -n "$(rs_lockdir)" ] && echo yes || echo no)" "no"
}

rs_free_and_gone() {
  check "17s $1: the launcher's own lease is released" "$(rs_status)" "free"
  check "17s $1: the attempt directory (transport included) is removed" "$(rs_attempts)" "0"
  check "17s $1: konsole was never reached" "$([ -e "$RS_D/record" ] && echo launched || echo no)" "no"
}

mkdir -p "$RS/slowdate"; RS_REAL_DATE="$(command -v date)"
cat > "$RS/slowdate/date" <<'SLOWDATE_EOF'
#!/usr/bin/env bash
# a test shim in front of date: ONLY the first date call of an on-behalf queue acquire is stretched. SLOW_SUCCESSOR_DOC makes a
# successor take that doc's lock inside the stretch (our acquire has not created its lock yet, so it is the one refused)
if [ "${QUEUE_LOCK_ON_BEHALF:-}" = 1 ] && [ -n "${SLOW_MARK:-}" ] && [ ! -e "$SLOW_MARK" ]; then
  : > "$SLOW_MARK"
  [ -z "${SLOW_SUCCESSOR_DOC:-}" ] || env -u QUEUE_LOCK_ON_BEHALF bash "$RS_QL" acquire "$SLOW_SUCCESSOR_DOC" successor-token-for-test >/dev/null 2>&1
  sleep "${SLOW_SECS:-1}"
fi
exec "$RS_REAL_DATE" "$@"
SLOWDATE_EOF
chmod 755 "$RS/slowdate/date"
rs_slow=(PATH="$RS/slowdate:$RS/bin:$RS_OUT/canary-bin:$PATH" RS_REAL_DATE="$RS_REAL_DATE")
