#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# shellcheck disable=SC2015,SC2034,SC2153,SC2154  # SC2015: A && B || C is intentional in check()/contains()/ends_with()/not_contains(); the rest: assigned in the sourced testlibs
# test-headed-arm-worker-e.sh - part five of the headed-arm-worker.sh suite (later sections of the first part and of d).
# Promise: a worker launch keeps its seeded settings, gates and lineage rows, and a signalled readiness launch leaves no lease behind.
# Platform guard: POSIX bash 3.2+, as headed-arm.sh (konsole is Linux/KDE-only).
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../../lib/testlib-stand-in-program.sh"
unset WORKER_SESSION_REMOTE_CONTROL WORKER_SESSION_DOC WORKER_SESSION_ATTEMPT_ID

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=tests/testlib-headed-arm-worker.sh
. "$HERE/tests/testlib-headed-arm-worker.sh" || { printf 'FAIL - %s (tests/testlib-headed-arm-worker.sh missing, unreadable or failing to load)\n' "$(basename "$0")"; exit 1; }

rs_rc=0
(
# shellcheck source=tests/testlib-headed-arm-worker-readiness.sh
. "$HERE/tests/testlib-headed-arm-worker-readiness.sh" || { printf 'FAIL - %s (tests/testlib-headed-arm-worker-readiness.sh missing, unreadable or failing to load)\n' "$(basename "$0")"; exit 1; }

cat > "$RS/capture-signal.sh" <<'CAPTURE_SIGNAL_EOF'
_capture_signal_sent=0
_capture_signal_fault() {
  if [ "${READINESS:-0}" = 1 ] && [ -n "${_ready_acq:-}" ] && [ "${_ready_acq_rc:-1}" = 0 ] && [ "$_capture_signal_sent" = 0 ]; then
    _capture_signal_sent=1
    _capture_signal_self="$(exec sh -c 'echo $PPID')"
    kill -"${CAPTURE_SIG:-TERM}" "$_capture_signal_self"
  fi
}
trap _capture_signal_fault DEBUG
CAPTURE_SIGNAL_EOF
cat > "$RS/pid-signal.sh" <<'PID_SIGNAL_EOF'
_pid_signal_sent=0
_pid_signal_fault() {
  if [ "${READINESS:-0}" = 1 ] && [ "$BASH_COMMAND" = 'READINESS_ACQ_PID=$!' ] && [ "$_pid_signal_sent" = 0 ]; then
    _pid_signal_sent=1
    _pid_signal_self="$(exec sh -c 'echo $PPID')"
    kill -TERM "$_pid_signal_self"
  fi
}
trap _pid_signal_fault DEBUG
PID_SIGNAL_EOF
for rs_sig_pair in TERM:143 HUP:129 INT:130; do
  rs_sig="${rs_sig_pair%%:*}"
  if [ "$rs_sig" = INT ] && [ "${#rs_defsig[@]}" -eq 0 ]; then echo "SKIP - 17s INT rows (env --default-signal is absent: a background job cannot receive SIGINT here)"; continue; fi
  rs_launch BASH_ENV="$RS/capture-signal.sh" CAPTURE_SIG="$rs_sig"
  check "17s $rs_sig at acquire response: the wrapper ends with ${rs_sig_pair##*:}" "$RS_RC" "${rs_sig_pair##*:}"
  check "17s $rs_sig at acquire response: the known owned lease is released" "$(rs_status)" "free"
  check "17s $rs_sig at acquire response: private attempt files are removed" "$(rs_attempts)" "0"
  check "17s $rs_sig at acquire response: no child reached konsole" "$([ -e "$RS_D/record" ] && echo launched || echo no)" "no"
done

for rs_second in TERM HUP INT; do
  if [ "$rs_second" = INT ] && [ "${#rs_defsig[@]}" -eq 0 ]; then continue; fi
  rs_repeat_mark="$RS/repeat-$rs_second"
  RS_SECOND_SIGNAL="$rs_second" RS_SIGNAL_AFTER="$rs_repeat_mark" rs_launch "${rs_slow[@]}" SLOW_MARK="$rs_repeat_mark" SLOW_SECS=2
  check "17s TERM+$rs_second during cleanup: the acquire was running" "$([ -e "$rs_repeat_mark" ] && echo yes)" "yes"
  check "17s TERM+$rs_second during cleanup: the second signal reached the live wrapper" "$RS_SECOND_SENT" "1"
  check "17s TERM+$rs_second during cleanup: the original exit status is preserved" "$RS_RC" "143"
  sleep 3
  check "17s TERM+$rs_second during cleanup: no late lease or attempt survives" \
    "$(rs_status):$(rs_attempts):$([ -n "$(rs_lockdir)" ] && echo lockdir || echo none)" "free:0:none"
  check "17s TERM+$rs_second during cleanup: no child reached konsole" "$([ -e "$RS_D/record" ] && echo yes || echo no)" "no"
done
for rs_sig_pair in TERM:143 HUP:129 INT:130; do
  rs_sig="${rs_sig_pair%%:*}"
  if [ "$rs_sig" = INT ] && [ "${#rs_defsig[@]}" -eq 0 ]; then continue; fi
  rm -f "$RS/slow-mark-$rs_sig"
  RS_SIGNAL="$rs_sig" RS_SIGNAL_AFTER="$RS/slow-mark-$rs_sig" rs_launch "${rs_slow[@]}" SLOW_MARK="$RS/slow-mark-$rs_sig" SLOW_SECS=1
  check "17s $rs_sig while the acquire runs: the wrapper ends with ${rs_sig_pair##*:}" "$RS_RC" "${rs_sig_pair##*:}"
  check "17s $rs_sig while the acquire runs: the stretched acquire was running when the signal landed" "$([ -e "$RS/slow-mark-$rs_sig" ] && echo yes)" "yes"
  rs_free_and_gone "$rs_sig while the acquire runs"
  sleep 2
  check "17s $rs_sig while the acquire runs: still free after the stretched acquire has finished (no lease for a token nobody holds)" "$(rs_status):$(rs_attempts):$([ -n "$(rs_lockdir)" ] && echo lockdir || echo none)" "free:0:none"
done
rm -f "$RS/slow-mark-succ"
RS_SIGNAL_AFTER="$RS/slow-mark-succ" rs_launch "${rs_slow[@]}" SLOW_MARK="$RS/slow-mark-succ" SLOW_SECS=1 SLOW_SUCCESSOR_DOC="$RS/hdir/u/r/readiness-v1.$((rs_n + 1)).0.md"
check "17s TERM while the acquire runs, with a successor: the wrapper ends with 143" "$RS_RC" "143"
sleep 2
check "17s TERM while the acquire runs, with a successor: the successor still holds the lock afterwards" \
  "$(rs_status):$(jq -r .session "$(rs_lockdir)/owner.json" 2>/dev/null || true)" "status: FRESH:successor-token-for-test"
check "17s TERM while the acquire runs, with a successor: the attempt directory is removed and nothing launched" "$(rs_attempts):$([ -e "$RS_D/record" ] && echo launched || echo no)" "0:no"
rm -f "$RS/slow-mark-pid"
rs_launch "${rs_slow[@]}" SLOW_MARK="$RS/slow-mark-pid" SLOW_SECS=1 BASH_ENV="$RS/pid-signal.sh"
check "17s TERM between the acquire's fork and its pid capture: the wrapper ends with 143" "$RS_RC" "143"
sleep 2
check "17s TERM between the acquire's fork and its pid capture: free, nothing left, nothing launched" \
  "$(rs_status):$(rs_attempts):$([ -e "$RS_D/record" ] && echo launched || echo no)" "free:0:no"
check "17s canary (part e): no launch executed the outside claude or curl on PATH" "$(rs_canary)" "0"
exit "$fails"
) || rs_rc=$?
fails=$((fails + rs_rc))

anchor7795="$(dirname "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)")"
xdg17b="$tmp/xdg17b"; mkdir -p "$xdg17b"; chmod 700 "$xdg17b"
himmel17g="$(cd "$HERE/../../.." && pwd)"
some_doc_canon="$(cd -P "$(dirname "$some_doc")" && pwd -P)/$(basename "$some_doc")"
: > "$tmp/settings.json"

d17r="$tmp/c17r"; mk_launch_stubs "$d17r" "PROJ-9999-relay"; mkdir -p "$tmp/repo17r"
rc=0
HEADED_ARM_WORKER_TARGET="$HEADED_ARM" \
HEADED_ARM_WORKER_PREFLIGHT="$PROCEED_PREFLIGHT" \
KONSOLE_CMD="$d17r/konsole" PGREP_CMD="$d17r/pgrep" \
WORKER_SESSION_REPO="$tmp/repo17r" HEADED_ARM_LOCK_DIR="$d17r/locks" HEADED_ARM_PROC="$d17r/proc" \
  bash "$SCRIPT" --relay "PROJ-9999-relay" "$fixture17b" "$d17r/signal-never" "$PAST" "$d17r/log" >/dev/null 2>&1 || rc=$?
wait_record "$d17r" || true
check "full launch --relay: exit 0" "$rc" "0"
check "full launch --relay: settings deny only the default Artifact" \
  "$(jq -c '.permissions.deny // "none"' "$d17r/PROJ-9999-relay.leg-settings.json" 2>/dev/null)" '["Artifact"]'

rc=0
node "$HERE/../../lanes/plugin-profiles.mjs" worker-impl > "$tmp/resolved-leg.json" || rc=$?
check "--dry-run worker-impl: resolver succeeds" "$rc" "0"
rc=0
node -e 'const j=require(process.argv[1]); if (!j.permissions?.allow.includes("Bash(bash scripts/cr/ledger-append.sh:*)")) process.exit(1)' "$tmp/resolved-leg.json" || rc=$?
check "--dry-run worker-impl: resolved settings carry permissions.allow" "$rc" "0"

rc=0
bareprof="$(bash "$SCRIPT" --dry-run --profile bare PROJ-9999-bare some/doc.md "$tmp/nosig" 99999999999 "$tmp/bare.log" claude-sonnet-5 2>&1)" || rc=$?
check "--dry-run bare: exit 0" "$rc" "0"
contains "--dry-run bare: names profile and settings" "$bareprof" \
  "profile=bare settings=$tmp/PROJ-9999-bare.leg-settings.json"
rc=0
node "$HERE/../../lanes/plugin-profiles.mjs" bare > "$tmp/resolved-bare.json" || rc=$?
check "--dry-run bare: resolver succeeds" "$rc" "0"
rc=0
node -e 'const j=require(process.argv[1]); if (JSON.stringify(j.permissions) !== "{\"deny\":[\"Artifact\"]}") process.exit(1)' "$tmp/resolved-bare.json" || rc=$?
check "--dry-run bare: resolved settings carry only the default Artifact deny" "$rc" "0"

envprof="$(WORKER_SESSION_PROFILE=worker-impl bash "$SCRIPT" --dry-run PROJ-9999-leg some/doc.md "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-sonnet-5 2>&1)"
contains "WORKER_SESSION_PROFILE=worker-impl is honoured like the flag" "$envprof" "profile=worker-impl"

rc=0; out="$(bash "$SCRIPT" --dry-run --profile no-such-profile PROJ-9999-leg some/doc.md "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-sonnet-5 2>&1)" || rc=$?
check "an unknown profile name is refused with exit 2" "$rc" "2"

if [ -n "$_TIMEOUT_BIN" ]; then
    rc=0; out="$("$_TIMEOUT_BIN" 5 bash "$SCRIPT" --profile 2>&1)" || rc=$?
    check "usage: --profile with no value -> exit 2 (not an infinite loop)" "$rc" "2"
else
    echo "SKIP - usage: --profile with no value (hang-guard row needs GNU timeout/gtimeout)"
fi


lane17e="$tmp/lane17e"; mkdir -p "$lane17e"
cat > "$lane17e/profiles.mjs" <<'PROFILE_EOF'
import { appendFileSync } from 'node:fs';
switch (process.argv[3]) {
  case '--context': console.log('{"contextMode":"standard","autocompact":200000}'); break;
  case '--mcp-servers': console.log('["qmd"]'); break;
  case '--mcp-config': console.log('{"mcpServers":{}}'); break;
  default: appendFileSync(new URL('./calls', import.meta.url), process.argv.slice(2).join(' ') + '\n'); console.log('{"enabledPlugins":{}}');
}
PROFILE_EOF
HEADED_ARM_WORKER_PROFILES="$lane17e/profiles.mjs" bash "$SCRIPT" --dry-run --lane native --profile worker-impl PROJ-9998-leg some/doc.md "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-sonnet-5-5 >/dev/null 2>&1 || true
check "17e launcher passes its lane to the resolver" "$(cat "$lane17e/calls" 2>/dev/null)" "worker-impl --lane native"


mcpfile="$tmp/leg-mcp.json"
printf '{"mcpServers":{"qmd":{"type":"http","url":"http://localhost:8181/mcp"}}}' > "$mcpfile"
rm -f "$tmp/shim-record"
rc=0
WORKER_SESSION_CLAUDE_BIN="$shim_rec" WORKER_SESSION_PROFILE_SETTINGS='' WORKER_SESSION_PROFILE_PREFACE='' WORKER_SESSION_PROFILE_MCP_CONFIG="$mcpfile" \
  bash "$SHIM" --model claude-sonnet-5 --autocompact 200000 -n PROJ-9999-leg "load doc" || rc=$?
check "shim: mcp-config exit 0" "$rc" "0"
check "shim: prepends --mcp-config + --strict-mcp-config, rest of argv preserved" \
  "$(cat "$tmp/shim-record" 2>/dev/null || true)" \
  "--mcp-config $mcpfile --strict-mcp-config --model claude-sonnet-5 --autocompact 200000 -n PROJ-9999-leg load doc"

rm -f "$tmp/shim-record"
rc=0
WORKER_SESSION_CLAUDE_BIN="$shim_rec" WORKER_SESSION_PROFILE_SETTINGS='' WORKER_SESSION_PROFILE_PREFACE='' WORKER_SESSION_PROFILE_MCP_CONFIG='' \
  bash "$SHIM" --model claude-sonnet-5 --autocompact 200000 -n PROJ-9999-leg "load doc" || rc=$?
check "shim: no WORKER_SESSION_PROFILE_MCP_CONFIG -> argv byte-identical (no mcp flags)" \
  "$(cat "$tmp/shim-record" 2>/dev/null || true)" \
  "--model claude-sonnet-5 --autocompact 200000 -n PROJ-9999-leg load doc"

rc=0
out="$(WORKER_SESSION_CLAUDE_BIN="$shim_rec" WORKER_SESSION_PROFILE_MCP_CONFIG="$tmp/no-such-mcp.json" bash "$SHIM" --model x 2>&1)" || rc=$?
check "shim: a missing mcp-config file refuses with exit 2" "$rc" "2"
contains "shim: refusal names the missing mcp file" "$out" "$tmp/no-such-mcp.json"

rm -f "$tmp/shim-argv"
rc=0
WORKER_SESSION_CLAUDE_BIN="$shim_argv" WORKER_SESSION_PROFILE_SETTINGS="$tmp/settings.json" WORKER_SESSION_PROFILE_PREFACE='' WORKER_SESSION_PROFILE_MCP_CONFIG='' WORKER_SESSION_PROFILE_NO_SETTING_SOURCES=1 \
  bash "$SHIM" --model claude-sonnet-5 -n PROJ-9999-leg "load doc" || rc=$?
check "shim: no-setting-sources exit 0" "$rc" "0"
check "shim: WORKER_SESSION_PROFILE_NO_SETTING_SOURCES=1 prepends --setting-sources with an EMPTY value" \
  "$(cat "$tmp/shim-argv" 2>/dev/null || true)" \
  "[--settings][$tmp/settings.json][--setting-sources][][--model][claude-sonnet-5][-n][PROJ-9999-leg][load doc]"
for nss in '' 0 yes; do
  rm -f "$tmp/shim-argv"
  WORKER_SESSION_CLAUDE_BIN="$shim_argv" WORKER_SESSION_PROFILE_SETTINGS='' WORKER_SESSION_PROFILE_PREFACE='' WORKER_SESSION_PROFILE_MCP_CONFIG='' WORKER_SESSION_PROFILE_NO_SETTING_SOURCES="$nss" \
    bash "$SHIM" --model claude-sonnet-5 "load doc" || true
  check "shim: WORKER_SESSION_PROFILE_NO_SETTING_SOURCES='$nss' adds no --setting-sources" \
    "$(cat "$tmp/shim-argv" 2>/dev/null || true)" "[--model][claude-sonnet-5][load doc]"
done
rm -f "$tmp/shim-argv"
(unset WORKER_SESSION_PROFILE_NO_SETTING_SOURCES; WORKER_SESSION_CLAUDE_BIN="$shim_argv" WORKER_SESSION_PROFILE_SETTINGS='' WORKER_SESSION_PROFILE_PREFACE='' WORKER_SESSION_PROFILE_MCP_CONFIG='' \
  bash "$SHIM" --model claude-sonnet-5 "load doc") || true
check "shim: WORKER_SESSION_PROFILE_NO_SETTING_SOURCES unset adds no --setting-sources" \
  "$(cat "$tmp/shim-argv" 2>/dev/null || true)" "[--model][claude-sonnet-5][load doc]"
for over in '--setting-sources user,project' '--setting-sources=user'; do
  rm -f "$tmp/shim-argv"; rc=0
  # shellcheck disable=SC2086 # $over splits into the flag and its value on purpose
  WORKER_SESSION_CLAUDE_BIN="$shim_argv" WORKER_SESSION_PROFILE_SETTINGS='' WORKER_SESSION_PROFILE_PREFACE='' WORKER_SESSION_PROFILE_MCP_CONFIG='' WORKER_SESSION_PROFILE_NO_SETTING_SOURCES=1 \
    bash "$SHIM" --model claude-sonnet-5 $over "load doc" 2>/dev/null || rc=$?
  check "shim: =1 with a caller '$over' refuses (exit 2)" "$rc" "2"
  check "shim: =1 with a caller '$over' execs nothing" "$(cat "$tmp/shim-argv" 2>/dev/null || true)" ""
done
rm -f "$tmp/shim-argv"
WORKER_SESSION_CLAUDE_BIN="$shim_argv" WORKER_SESSION_PROFILE_SETTINGS='' WORKER_SESSION_PROFILE_PREFACE='' WORKER_SESSION_PROFILE_MCP_CONFIG='' WORKER_SESSION_PROFILE_NO_SETTING_SOURCES='' \
  bash "$SHIM" --setting-sources user "load doc" || true
check "shim: no marker, a caller --setting-sources passes through" \
  "$(cat "$tmp/shim-argv" 2>/dev/null || true)" "[--setting-sources][user][load doc]"
pin4152="$tmp/pin4152"; mkdir -p "$pin4152/scripts/lanes" "$pin4152/standin"
link_all_but consult-env.sh "$pin4152/scripts/lanes" "$HERE"/../../lanes/*
ln -s "$HERE/../../lib" "$HERE/../../codex" "$pin4152/scripts/"
cat > "$pin4152/scripts/lanes/consult-env.sh" <<PIN_ENV_EOF
. "$HERE/../../lanes/consult-env.sh"
eval "real_\$(declare -f consult_pin_path)"
consult_pin_path() {
    local p h
    p="\$(real_consult_pin_path)"
    h="\$(eval echo "~\$(PATH=/usr/bin:/bin; id -un)")"
    case "\$p" in
        "\$h/.local/bin:"*"$tmp/"*) printf '%s\n' "$pin4152/empty" ;;
        "\$h/.local/bin:"*) printf '%s\n' "$pin4152/standin:\${p#"\$h/.local/bin:"}" ;;
        "$tmp/"*) printf '%s\n' "\$p" ;;
        *) printf '%s\n' "$pin4152/empty" ;;
    esac
}
PIN_ENV_EOF
printf '%s\n' '#!/bin/sh' ": > '$pin4152/standin/ran'" 'echo "0.0.0 (stand-in)"' > "$pin4152/standin/claude"
chmod 755 "$pin4152/standin/claude"
rc=0; out="$(unset WORKER_SESSION_CLAUDE_BIN; PATH="$fake4152/bin:$PATH" HOME="$fake4152/home" WORKER_SESSION_PROFILE_SETTINGS='' WORKER_SESSION_PROFILE_PREFACE='' WORKER_SESSION_PROFILE_MCP_CONFIG='' WORKER_SESSION_PROFILE_NO_SETTING_SOURCES=1 \
  bash "$pin4152/scripts/lanes/worker-claude-launcher.sh" --version 2>&1)" || rc=$?
check "shim 4152: =1 execs the pinned claude (a stand-in in the passwd-home slot)" \
  "$rc $([ -e "$pin4152/standin/ran" ] && echo ran || echo not-run)" "0 ran"
check "shim 4152: =1 never execs a claude placed early on the caller's PATH" "$([ -e "$fake4152/bin/ran" ] && echo ran || echo not-run)" "not-run"
check "shim 4152: =1 never execs a claude in the caller's \$HOME/.local/bin" "$([ -e "$fake4152/home/.local/bin/ran" ] && echo ran || echo not-run)" "not-run"
rm -f "$fake4152/bin/ran"
rc=0; (unset WORKER_SESSION_CLAUDE_BIN; PATH="$fake4152/bin:$PATH" WORKER_SESSION_PROFILE_SETTINGS='' WORKER_SESSION_PROFILE_PREFACE='' WORKER_SESSION_PROFILE_MCP_CONFIG='' WORKER_SESSION_PROFILE_NO_SETTING_SOURCES='' \
  bash "$SHIM" --version) >/dev/null 2>&1 || rc=$?
check "shim 4152: no marker, the shim exits with the PATH claude's rc 0" "$rc" "0"
check "shim 4152: no marker, the caller's PATH claude still runs" "$([ -e "$fake4152/bin/ran" ] && echo ran || echo not-run)" "ran"

mcphome="$tmp/mcp-home"; mkdir -p "$mcphome"
cat > "$mcphome/.claude.json" <<'HOME_EOF'
{"mcpServers": {"qmd": {"type": "http", "url": "http://localhost:8181/mcp"}, "graphify": {"type": "stdio", "command": "graphify-mcp"}, "context7": {"type": "http", "url": "http://context7.example/mcp"}}}
HOME_EOF

full_launch_mcp() {
  local suf="$1" name="$2" prof="$3" homedir="${4:-$HOME}"
  local d="$tmp/c18$suf"; mk_launch_stubs "$d" "$name"; mkdir -p "$tmp/repo18$suf"
  rc=0
  PLUGIN_PROFILES_REGISTRY="$mcpreg" HOME="$homedir" \
  HEADED_ARM_WORKER_TARGET="$HEADED_ARM" HEADED_ARM_WORKER_PREFLIGHT="$PROCEED_PREFLIGHT" \
  KONSOLE_CMD="$d/konsole" PGREP_CMD="$d/pgrep" \
  WORKER_SESSION_REPO="$tmp/repo18$suf" HEADED_ARM_LOCK_DIR="$d/locks" HEADED_ARM_PROC="$d/proc" \
    bash "$SCRIPT" --profile "$prof" "$name" "$some_doc" "$d/signal-never" "$PAST" "$d/log" "claude-sonnet-5" >/dev/null 2>&1 || rc=$?
  wait_record "$d" || true
}

full_launch_mcp a "PROJ-4441-leg" mcp-empty
check "mcpServers=[]: full launch exit 0" "$rc" "0"
check "mcpServers=[]: mcp config file is exactly {\"mcpServers\":{}}" \
  "$(cat "$tmp/c18a/PROJ-4441-leg.leg-mcp.json" 2>/dev/null || true)" '{"mcpServers":{}}'
env18a="$(cat "$tmp/c18a/env-record" 2>/dev/null || true)"
contains "mcpServers=[]: WORKER_SESSION_PROFILE_MCP_CONFIG reaches the launched environment" "$env18a" "WORKER_SESSION_PROFILE_MCP_CONFIG=$tmp/c18a/PROJ-4441-leg.leg-mcp.json"

full_launch_mcp b "PROJ-4442-leg" mcp-qmd "$mcphome"
check "mcpServers=[qmd]: full launch exit 0" "$rc" "0"
mcpout_b="$(cat "$tmp/c18b/PROJ-4442-leg.leg-mcp.json" 2>/dev/null || true)"
contains "mcpServers=[qmd]: file carries the plugin manifest's qmd definition, which beats the home file's copy" "$mcpout_b" '"qmd":{"type":"http","url":"http://localhost:8181/mcp","headersHelper":'
not_contains "mcpServers=[qmd]: graphify is NOT copied despite being in the source file" "$mcpout_b" "graphify"
not_contains "mcpServers=[qmd]: context7 is NOT copied despite being in the source file" "$mcpout_b" "context7"

full_launch_mcp c "PROJ-4443-leg" mcp-missing "$mcphome"
check "mcpServers=[no-such-server]: refused with exit 2" "$rc" "2"
if [ -e "$tmp/c18c/PROJ-4443-leg.leg-mcp.json" ]; then
  echo "FAIL - mcpServers=[no-such-server]: a config file must not exist"; fails=$((fails+1))
else
  echo "ok - mcpServers=[no-such-server]: no config file written"
fi

full_launch_mcp d "PROJ-4444-leg" mcp-none
check "no mcpServers field: full launch exit 0" "$rc" "0"
if [ -e "$tmp/c18d/PROJ-4444-leg.leg-mcp.json" ]; then
  echo "FAIL - no mcpServers field: a config file must not exist"; fails=$((fails+1))
else
  echo "ok - no mcpServers field: no config file written"
fi
env18d="$(cat "$tmp/c18d/env-record" 2>/dev/null || true)"
not_contains "no mcpServers field: no WORKER_SESSION_PROFILE_MCP_CONFIG in the launched environment" "$env18d" "WORKER_SESSION_PROFILE_MCP_CONFIG="

rc=0; out="$(PLUGIN_PROFILES_REGISTRY="$mcpreg" HOME="$mcphome" bash "$SCRIPT" --dry-run --profile mcp-missing PROJ-9999-leg some/doc.md "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-sonnet-5 2>&1)" || rc=$?
check "dry-run: an unresolvable mcpServers name is refused with exit 2" "$rc" "2"

dryempty="$(PLUGIN_PROFILES_REGISTRY="$mcpreg" HOME="$mcphome" bash "$SCRIPT" --dry-run --profile mcp-empty PROJ-9999-leg some/doc.md "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-sonnet-5 2>&1)"
contains "dry-run mcpServers=[]: reports mcp=[] and the would-be mcp-config path" "$dryempty" "mcp=[] mcp-config=$tmp/PROJ-9999-leg.leg-mcp.json"

drynone="$(PLUGIN_PROFILES_REGISTRY="$mcpreg" bash "$SCRIPT" --dry-run --profile mcp-none PROJ-9999-leg some/doc.md "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-sonnet-5 2>&1)"
contains "dry-run: no mcpServers field reports mcp=null mcp-config=<none>" "$drynone" "mcp=null mcp-config=<none>"

doc_no_tier="$tmp/tier-doc-none.md"
fx_brief '# fixture brief' '> no tier line here' > "$doc_no_tier"
doc_tier_fable="$tmp/tier-doc-fable.md"
fx_brief '# fixture brief' '> **Tier:** fable — tier-return: a Sonnet worker returned the work as above its tier' > "$doc_tier_fable"

rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_no_tier" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-opus-5 2>&1)" || rc=$?
check "tier gate: opus without a Tier line is refused with exit 2" "$rc" "2"
contains "tier gate: refusal names the CLAUDE.md sentence" "$out" "raise effort before tier"
contains "tier gate: refusal names reason 1 (multi-step design)" "$out" "multi-step design"
contains "tier gate: refusal names reason 2 (unverifiable FINDING)" "$out" "a FINDING the chief could not verify at Sonnet"
contains "tier gate: refusal names reason 3 (above-tier return)" "$out" "a Sonnet worker returned the work as above its tier"
contains "tier gate: refusal names the three category tags" "$out" "design|unverified-finding|tier-return"

rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_no_tier" "$tmp/nosig" 99999999999 "$tmp/worker.log" "claude-opus-5[1m]" 2>&1)" || rc=$?
check "tier gate: a [1m] suffix does not dodge the opus match" "$rc" "2"
contains "tier gate: [1m]-suffixed refusal still names the sentence" "$out" "raise effort before tier"

rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_no_tier" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-fable-5-1 2>&1)" || rc=$?
check "tier gate: fable without a Tier line is refused with exit 2" "$rc" "2"
contains "tier gate: fable refusal names the CLAUDE.md sentence" "$out" "raise effort before tier"

rc=0; out="$(PROMPT_TARGET_OK=1 bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_tier_opus" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-opus-5 2>&1)" || rc=$?
check "tier gate: opus with a design: Tier line proceeds (dry-run exit 0)" "$rc" "0"
contains "tier gate: dry-run report carries tier-category=design for opus" "$out" "tier-category=design"
contains "tier gate: dry-run report carries tier-reason= for opus" "$out" "tier-reason=multi-step design"

rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_tier_fable" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-fable-5-1 2>&1)" || rc=$?
check "tier gate: fable with a tier-return: Tier line proceeds (dry-run exit 0)" "$rc" "0"
contains "tier gate: dry-run report carries tier-category=tier-return for fable" "$out" "tier-category=tier-return"
contains "tier gate: dry-run report carries tier-reason= for fable" "$out" "tier-reason=a Sonnet worker returned the work as above its tier"

rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_no_tier" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-sonnet-5 2>&1)" || rc=$?
check "tier gate: sonnet without a Tier line is unaffected (dry-run exit 0)" "$rc" "0"
not_contains "tier gate: sonnet dry-run report carries no tier-reason=" "$out" "tier-reason="


doc_tier_opus_blank="$tmp/tier-doc-opus-blank.md"
fx_brief '# fixture brief' '> **Tier:** opus —    ' > "$doc_tier_opus_blank"

rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_tier_opus_blank" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-opus-5 2>&1)" || rc=$?
check "tier gate: a whitespace-only Tier reason is refused with exit 2" "$rc" "2"
contains "tier gate: whitespace-only refusal names the CLAUDE.md sentence" "$out" "raise effort before tier"

doc_tier_opus_bare="$tmp/tier-doc-opus-bare.md"
fx_brief '# fixture brief' '> **Tier:** opus — because I prefer it' > "$doc_tier_opus_bare"
rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_tier_opus_bare" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-opus-5 2>&1)" || rc=$?
check "tier gate (a): bare free text with no category tag is refused with exit 2" "$rc" "2"
contains "tier gate (a): refusal names the three category tags" "$out" "design|unverified-finding|tier-return"

doc_tier_opus_finding="$tmp/tier-doc-opus-finding.md"
fx_brief '# fixture brief' '> **Tier:** opus — unverified-finding: a memory leak the chief could not repro at Sonnet' > "$doc_tier_opus_finding"
rc=0; out="$(PROMPT_TARGET_OK=1 bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_tier_opus_finding" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-opus-5 2>&1)" || rc=$?
check "tier gate (c): unverified-finding: Tier line proceeds (dry-run exit 0)" "$rc" "0"
contains "tier gate (c): dry-run report carries tier-category=unverified-finding" "$out" "tier-category=unverified-finding"

doc_tier_opus_return="$tmp/tier-doc-opus-return.md"
fx_brief '# fixture brief' '> **Tier:** opus — tier-return: a Sonnet worker returned the work as above its tier' > "$doc_tier_opus_return"
rc=0; out="$(PROMPT_TARGET_OK=1 bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_tier_opus_return" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-opus-5 2>&1)" || rc=$?
check "tier gate (d): tier-return: Tier line proceeds (dry-run exit 0)" "$rc" "0"
contains "tier gate (d): dry-run report carries tier-category=tier-return" "$out" "tier-category=tier-return"

doc_tier_opus_wrongcase="$tmp/tier-doc-opus-wrongcase.md"
fx_brief '# fixture brief' '> **Tier:** opus — Design: multi-step design' > "$doc_tier_opus_wrongcase"
rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_tier_opus_wrongcase" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-opus-5 2>&1)" || rc=$?
check "tier gate (e): wrong-case category tag (Design:) is refused with exit 2" "$rc" "2"
contains "tier gate (e): refusal names the three category tags" "$out" "design|unverified-finding|tier-return"

doc_tier_opus_emptytext="$tmp/tier-doc-opus-emptytext.md"
fx_brief '# fixture brief' '> **Tier:** opus — design:' > "$doc_tier_opus_emptytext"
rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_tier_opus_emptytext" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-opus-5 2>&1)" || rc=$?
check "tier gate (f): a category tag with empty free text is refused with exit 2" "$rc" "2"
contains "tier gate (f): refusal names the empty-text problem" "$out" "no free text after"

doc_tier_opus_notag_colon="$tmp/tier-doc-opus-notag-colon.md"
fx_brief '# fixture brief' '> **Tier:** opus — design' > "$doc_tier_opus_notag_colon"
rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_tier_opus_notag_colon" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-opus-5 2>&1)" || rc=$?
check "tier gate (g): a bare sanctioned tag with no colon is refused with exit 2" "$rc" "2"
contains "tier gate (g): refusal names the three category tags" "$out" "design|unverified-finding|tier-return"

doc_tier_opus_ruling="$tmp/tier-doc-opus-ruling.md"
fx_brief '# fixture brief' '> **Tier:** opus — operator-ruling: run only Opus 5.5 (operator 2026-09-22, chief A)' > "$doc_tier_opus_ruling"
rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_tier_opus_ruling" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-opus-5-5 2>&1)" || rc=$?
check "tier gate (h): operator-ruling: Tier line proceeds (dry-run exit 0)" "$rc" "0"
contains "tier gate (h): dry-run report carries tier-category=operator-ruling" "$out" "tier-category=operator-ruling"
contains "tier gate (h): dry-run report carries the ruling as tier-reason=" "$out" "tier-reason=run only Opus 5.5 (operator 2026-09-22, chief A)"

doc_tier_opus_ruling_blank="$tmp/tier-doc-opus-ruling-blank.md"
fx_brief '# fixture brief' '> **Tier:** opus — operator-ruling:   ' > "$doc_tier_opus_ruling_blank"
rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_tier_opus_ruling_blank" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-opus-5-5 2>&1)" || rc=$?
check "tier gate (i): operator-ruling: with blank free text is refused with exit 2" "$rc" "2"
contains "tier gate (i): refusal names the empty-text problem" "$out" "no free text after"

doc_tier_opus_ruling_case="$tmp/tier-doc-opus-ruling-case.md"
fx_brief '# fixture brief' '> **Tier:** opus — Operator-ruling: run only Opus 5.5' > "$doc_tier_opus_ruling_case"
rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_tier_opus_ruling_case" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-opus-5-5 2>&1)" || rc=$?
check "tier gate (j): wrong-case Operator-ruling: is refused with exit 2" "$rc" "2"
contains "tier gate (j): refusal lists the four category tags" "$out" "design|unverified-finding|tier-return|operator-ruling"

rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_no_tier" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-opus-5-5 2>&1)" || rc=$?
check "tier gate (k): opus-5-5 without a Tier line is still refused with exit 2" "$rc" "2"
contains "tier gate (k): missing-line refusal lists the four category tags" "$out" "design|unverified-finding|tier-return|operator-ruling"
contains "tier gate (k): missing-line refusal names the operator-ruling reason" "$out" "a standing operator ruling on model choice"

rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_no_tier" "$tmp/nosig" 99999999999 "$tmp/worker.log" 2>&1)" || rc=$?
check "tier gate (l): a native launch with no model and no Tier line runs Sonnet (dry-run exit 0)" "$rc" "0"
contains "tier gate (l): the no-model launch names claude-sonnet-5-6" "$out" "claude-sonnet-5-6"
not_contains "tier gate (l): the no-model launch is not Opus" "$out" "claude-opus-"
rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-9999-leg "$doc_tier_opus" "$tmp/nosig" 99999999999 "$tmp/worker.log" 2>&1)" || rc=$?
check "tier gate (l): a native launch with no model and an opus Tier line proceeds (dry-run exit 0)" "$rc" "0"
contains "tier gate (l): a no-model launch with a Tier line still runs Sonnet" "$out" "claude-sonnet-5-6"
not_contains "tier gate (l): a no-model launch with a Tier line is still not Opus" "$out" "claude-opus-"

TTL_RECORD_PREFLIGHT="$tmp/ttl-record-preflight.sh"
# shellcheck disable=SC2016  # deliberately unexpanded: written literally, evaluated when the stub runs.
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$FLEET_RESERVE_TTL" > "$TTL_RECORD_OUT"' 'echo PROCEED' > "$TTL_RECORD_PREFLIGHT"
chmod 755 "$TTL_RECORD_PREFLIGHT"

d24a="$tmp/c24a"; mk_launch_stubs "$d24a" "PROJ-1111-ttl"; mkdir -p "$tmp/repo24a"
future24=$(( $(date +%s) + 500 ))
touch "$d24a/signal-now"
ttl_out24a="$tmp/ttl24a-seen"
rc=0
TTL_RECORD_OUT="$ttl_out24a" IMPL_GUARD_OK='' \
HEADED_ARM_WORKER_TARGET="$HEADED_ARM" HEADED_ARM_WORKER_PREFLIGHT="$TTL_RECORD_PREFLIGHT" \
KONSOLE_CMD="$d24a/konsole" PGREP_CMD="$d24a/pgrep" \
WORKER_SESSION_REPO="$tmp/repo24a" HEADED_ARM_LOCK_DIR="$d24a/locks" HEADED_ARM_PROC="$d24a/proc" \
  bash "$SCRIPT" --profile worker-impl "PROJ-1111-ttl" "$some_doc" "$d24a/signal-now" "$future24" "$d24a/log" "claude-sonnet-5" >/dev/null 2>&1 || rc=$?
wait_record "$d24a" || true
ttl_seen24a="$(cat "$ttl_out24a" 2>/dev/null || echo NONE)"
check "TTL export: full launch, future deadline: exit 0" "$rc" "0"
if [ "$ttl_seen24a" != NONE ] && [ "$ttl_seen24a" -ge 550 ] 2>/dev/null && [ "$ttl_seen24a" -le 560 ] 2>/dev/null; then
  echo "ok - TTL export: future deadline -> FLEET_RESERVE_TTL ~= deadline - now + 60 ($ttl_seen24a)"
else
  echo "FAIL - TTL export: future deadline -> expected 550-560, got [$ttl_seen24a]"
  fails=$((fails+1))
fi

d24b="$tmp/c24b"; mk_launch_stubs "$d24b" "PROJ-2222-ttlfloor"; mkdir -p "$tmp/repo24b"
ttl_out24b="$tmp/ttl24b-seen"
rc=0
TTL_RECORD_OUT="$ttl_out24b" IMPL_GUARD_OK='' \
HEADED_ARM_WORKER_TARGET="$HEADED_ARM" HEADED_ARM_WORKER_PREFLIGHT="$TTL_RECORD_PREFLIGHT" \
KONSOLE_CMD="$d24b/konsole" PGREP_CMD="$d24b/pgrep" \
WORKER_SESSION_REPO="$tmp/repo24b" HEADED_ARM_LOCK_DIR="$d24b/locks" HEADED_ARM_PROC="$d24b/proc" \
  bash "$SCRIPT" --profile worker-impl "PROJ-2222-ttlfloor" "$some_doc" "$d24b/signal-never" "$PAST" "$d24b/log" "claude-sonnet-5" >/dev/null 2>&1 || rc=$?
wait_record "$d24b" || true
check "TTL export: past deadline floors to 60" "$(cat "$ttl_out24b" 2>/dev/null || echo NONE)" "60"

slots25a="$tmp/slots25a"; mkdir -p "$slots25a/PROJ-3333-release"
printf '%s\n' "$(( $(date +%s) + 1800 ))" > "$slots25a/PROJ-3333-release/expires"
d25a="$tmp/c25a"; mk_launch_stubs "$d25a" "PROJ-3333-release"; mkdir -p "$tmp/repo25a"
rc=0
HIMMEL_FLEET_SLOTS="$slots25a" run_worker "$d25a" "$tmp/repo25a" "PROJ-3333-release" "claude-sonnet-5" "$SKIPPED_USAGE_PREFLIGHT" >/dev/null 2>&1 || rc=$?
n=0; while [ "$n" -lt 10 ]; do sleep 0.05; n=$((n+1)); done
if [ -d "$slots25a/PROJ-3333-release" ]; then
  echo "FAIL - SKIPPED-BANK: reservation not released after refusal"
  fails=$((fails+1))
else
  echo "ok - SKIPPED-BANK: reservation released after refusal (this call's own, created by admission before the bank check ran)"
fi

slots25b="$tmp/slots25b"; mkdir -p "$slots25b/PROJ-4444-noown"
printf '%s\n' "$(( $(date +%s) + 1800 ))" > "$slots25b/PROJ-4444-noown/expires"
d25b="$tmp/c25b"; mk_launch_stubs "$d25b" "PROJ-4444-noown"; mkdir -p "$tmp/repo25b"
rc=0
HIMMEL_FLEET_SLOTS="$slots25b" run_worker "$d25b" "$tmp/repo25b" "PROJ-4444-noown" "claude-sonnet-5" "$SKIPPED_FLEET_PREFLIGHT" >/dev/null 2>&1 || rc=$?
n=0; while [ "$n" -lt 10 ]; do sleep 0.05; n=$((n+1)); done
if [ -d "$slots25b/PROJ-4444-noown" ]; then
  echo "ok - SKIPPED-FLEET: a same-name reservation is left untouched (never held one of its own to release)"
else
  echo "FAIL - SKIPPED-FLEET: a same-name reservation was removed - would delete a DIFFERENT pending arm's duplicate-refused slot"
  fails=$((fails+1))
fi

primary26="$tmp/primary26"
mkdir -p "$primary26/handovers" && git -C "$primary26" init -q
d26="$tmp/c26"; mk_launch_stubs "$d26" "PROJ-3155-worker"; mkdir -p "$tmp/repo26"
rc=0
( cd "$primary26" && \
  IMPL_GUARD_OK='' HIMMEL_CONSOLE_LEG='' HANDOVER_DIR='' \
  HEADED_ARM_WORKER_TARGET="$HEADED_ARM" HEADED_ARM_WORKER_PREFLIGHT="$PROCEED_PREFLIGHT" \
  KONSOLE_CMD="$d26/konsole" PGREP_CMD="$d26/pgrep" \
  WORKER_SESSION_REPO="$tmp/repo26" HEADED_ARM_LOCK_DIR="$d26/locks" HEADED_ARM_PROC="$d26/proc" \
    bash "$SCRIPT" --profile worker-impl "PROJ-3155-worker" "$some_doc" "$d26/signal-never" "$PAST" "$d26/log" "claude-sonnet-5" \
) >/dev/null 2>&1 || rc=$?
wait_record "$d26" || true
env26="$(cat "$d26/env-record" 2>/dev/null || true)"
check "HANDOVER_DIR e2e: full launch, chief cwd has inline handovers/: exit 0" "$rc" "0"
contains "HANDOVER_DIR e2e: worker env carries the chief's resolved root verbatim" "$env26" "HANDOVER_DIR=$primary26/handovers"

mode_b26="$tmp/modeb26"; mkdir -p "$mode_b26/repo/handovers" "$mode_b26/dotenv-root" "$mode_b26/explicit-root"
git -C "$mode_b26/repo" init -q
printf 'HANDOVER_DIR=%s\n' "$mode_b26/dotenv-root" > "$mode_b26/repo/.env"
for variant26b in dotenv explicit; do
  d26b="$tmp/c26b-$variant26b"; mk_launch_stubs "$d26b" "PROJ-4416-$variant26b"
  want26b="$mode_b26/dotenv-root"; launch_env26b=''
  if [ "$variant26b" = explicit ]; then want26b="$mode_b26/explicit-root"; launch_env26b="$want26b"; fi
  rc=0
  ( cd "$mode_b26/repo" && \
    IMPL_GUARD_OK='' HIMMEL_CONSOLE_LEG='' HANDOVER_DIR="$launch_env26b" \
    HEADED_ARM_WORKER_TARGET="$HEADED_ARM" HEADED_ARM_WORKER_PREFLIGHT="$PROCEED_PREFLIGHT" \
    KONSOLE_CMD="$d26b/konsole" PGREP_CMD="$d26b/pgrep" \
    WORKER_SESSION_REPO="$tmp/repo26" HEADED_ARM_LOCK_DIR="$d26b/locks" HEADED_ARM_PROC="$d26b/proc" \
      bash "$SCRIPT" --profile worker-impl "PROJ-4416-$variant26b" "$some_doc" "$d26b/signal-never" "$PAST" "$d26b/log" "claude-sonnet-5" \
  ) >/dev/null 2>&1 || rc=$?
  wait_record "$d26b" || true
  env26b="$(cat "$d26b/env-record" 2>/dev/null || true)"
  check "PROJ-4416 ($variant26b): full launch exits 0" "$rc" "0"
  contains "PROJ-4416 ($variant26b): worker env carries [$want26b]" "$env26b" "HANDOVER_DIR=$want26b"
  not_contains "PROJ-4416 ($variant26b): worker env never carries the inline stub" "$env26b" "HANDOVER_DIR=$mode_b26/repo/handovers"
done

home26="$tmp/home26"; mkdir -p "$home26"
bin26="$tmp/bin26"; mkdir -p "$bin26"
cat > "$bin26/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
    "repo view")
        json=""
        while [ $# -gt 0 ]; do
            case "$1" in --json) json="$2" ;; esac
            shift
        done
        case "$json" in
            nameWithOwner) printf '%s' "o/r" ;;
            *) exit 90 ;;
        esac ;;
    *) exit 91 ;;
esac
STUB
chmod +x "$bin26/gh"
# shellcheck source=testlib-ready-pass.sh
. "$HERE/testlib-ready-pass.sh"
ready_pass_bin "$tmp/ready26"
export READY_STUB_PRED_KEYLESS=1
sha26=$(ready_pass_repo "$primary26") || sha26=""
ready_pass_ledger "$primary26" "$sha26"
check "ready-check's owner-review line over the ready-pass fixture" "$(PATH="$tmp/ready26:$PATH" READY_STUB_HEAD="$sha26" ready_pass_owner_review)" "$READY_PASS_OWNER_LINE"
go_root26="$(cd "$primary26" && HANDOVER_DIR="$primary26/handovers" bash -c '. "$1/../../lib/handover-path.sh" && . "$1/../../lib/go-gate.sh" && go_resolve_root "$1/../../.."' _ "$HERE" 2>/dev/null)" || go_root26=""
case "$go_root26" in
  "$tmp"/?*) echo "ok - HANDOVER_DIR e2e: resolved GO root [$go_root26] is inside the suite's temp dir"; go_root26_ok=1 ;;
  *) echo "FAIL - HANDOVER_DIR e2e: resolved GO root [$go_root26] is not inside the suite's temp dir [$tmp] - refusing to write a GO"; fails=$((fails+1)); go_root26_ok=0 ;;
esac
if [ "$go_root26_ok" -eq 1 ]; then
  go_out26="$(cd "$primary26" && HIMMEL_REPO="$primary26" HOME="$home26" USER_SLUG=u READY_STUB_HEAD="$sha26" PATH="$tmp/ready26:$bin26:$PATH" HIMMEL_CONSOLE_LEG='' HIMMEL_CONSOLE_RELAY='' HANDOVER_DIR="$primary26/handovers" bash "$HERE/go.sh" --contract yes 26260 "$sha26" 2>/dev/null)"
else
  go_out26="SKIPPED: unsafe GO root"
fi
worker_handover_dir26="$(printf '%s\n' "$env26" | sed -n 's/^HANDOVER_DIR=//p')"
worktree26="$tmp/worktree26"; mkdir -p "$worktree26"
gate_script26="$tmp/gate26.sh"
cat > "$gate_script26" <<EOF
#!/usr/bin/env bash
set -u
. "$HERE/../../lib/handover-path.sh"
. "$HERE/../../lib/go-gate.sh"
root="\$(handover_root)" || exit 9
go_gate 26260 "$sha26" "\$root" "o/r"
EOF
chmod 755 "$gate_script26"
rc2=0
( cd "$worktree26" && HOME="$home26" USER_SLUG=u HANDOVER_DIR="$worker_handover_dir26" bash "$gate_script26" ) >/dev/null 2>&1 || rc2=$?
check "HANDOVER_DIR e2e: go.sh wrote the GO from the chief cwd" "${go_out26##*$'\n'}" "$primary26/handovers/.locks/go/26260.$sha26"
check "HANDOVER_DIR e2e: go_gate resolved from a linked worktree (HANDOVER_DIR only) finds the GO" "$rc2" "0"

args27=(PROJ-9999-leg some/doc.md "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-sonnet-5)
rc=0; out="$(bash "$SCRIPT" --dry-run "${args27[@]}" 2>&1)" || rc=$?
check "27a no profile, no opt-out (dry-run): refused with exit 2" "$rc" "2"
contains "27a refusal names --profile" "$out" "--profile"
contains "27a refusal names the --no-profile opt-out" "$out" "--no-profile"
not_contains "27a nothing would exec" "$out" "would exec"

d27="$tmp/c27"; mk_launch_stubs "$d27" "PROJ-2727-leg"; mkdir -p "$tmp/repo27"
rc=0
RUN_WORKER_ARGS='' run_worker "$d27" "$tmp/repo27" "PROJ-2727-leg" "claude-sonnet-5" >/dev/null 2>&1 || rc=$?
check "27b no profile, no opt-out (real launch): refused with exit 2" "$rc" "2"
sleep 0.3
check "27b refused launch never reached konsole" "$([ -e "$d27/record" ] && echo launched || echo none)" "none"
check "27b refused launch wrote no settings file" "$([ -e "$d27/PROJ-2727-leg.leg-settings.json" ] && echo wrote || echo none)" "none"

# shellcheck disable=SC2086
rc=0; out="$(bash "$SCRIPT" --dry-run --no-profile "${args27[@]}" 2>&1)" || rc=$?
check "27c --no-profile: launches (dry-run exit 0)" "$rc" "0"
check "27c --no-profile: dry-run report is exactly four lines (effort line + three)" "$(printf '%s\n' "$out" | wc -l | tr -d '[:space:]')" "4"
not_contains "27c --no-profile: no profile line" "$out" "profile="

d27c="$tmp/c27c"; mk_launch_stubs "$d27c" "PROJ-2728-worker"; mkdir -p "$tmp/repo27c"
rc=0
RUN_WORKER_ARGS='--no-profile' run_worker "$d27c" "$tmp/repo27c" "PROJ-2728-worker" "claude-sonnet-5" >/dev/null 2>&1 || rc=$?
wait_record "$d27c" || true
check "27d --no-profile (real launch): exit 0" "$rc" "0"
contains "27d --no-profile records the deliberate opt-out in the launch log" "$(cat "$d27c/log" 2>/dev/null || true)" "--no-profile"
not_contains "27d --no-profile: no preface flag reached claude" "$(cat "$d27c/record" 2>/dev/null || true)" "--append-system-prompt-file"

# shellcheck disable=SC2086
rc=0; out="$(bash "$SCRIPT" --dry-run --no-profile --profile worker-impl "${args27[@]}" 2>&1)" || rc=$?
check "27e --no-profile with --profile: refused with exit 2" "$rc" "2"
# shellcheck disable=SC2086
rc=0; out="$(WORKER_SESSION_PROFILE=worker-impl bash "$SCRIPT" --dry-run --no-profile "${args27[@]}" 2>&1)" || rc=$?
check "27e --no-profile with WORKER_SESSION_PROFILE: refused with exit 2" "$rc" "2"
rc=0; out="$(bash "$SCRIPT" --dry-run --no-profile --relay PROJ-9999-leg some/doc.md "$tmp/nosig" 99999999999 "$tmp/worker.log" 2>&1)" || rc=$?
check "27e --no-profile with --relay: refused with exit 2" "$rc" "2"
rc=0; out="$(bash "$SCRIPT" --dry-run --no-profile --judge PROJ-9999-leg "$doc_tier_judge" "$tmp/nosig" 99999999999 "$tmp/worker.log" 2>&1)" || rc=$?
check "27e --no-profile with --judge: refused with exit 2" "$rc" "2"
contains "27e --no-profile with --judge: the refusal names --no-profile (not the Tier gate)" "$out" "--no-profile"

# shellcheck disable=SC2086
rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl "${args27[@]}" 2>&1)" || rc=$?
check "27f --profile worker-impl: launches" "$rc" "0"
# shellcheck disable=SC2086
rc=0; out="$(WORKER_SESSION_PROFILE=worker-impl bash "$SCRIPT" --dry-run "${args27[@]}" 2>&1)" || rc=$?
check "27f WORKER_SESSION_PROFILE=worker-impl (env seam, no flag): launches" "$rc" "0"
contains "27f WORKER_SESSION_PROFILE=worker-impl: profile applied" "$out" "profile=worker-impl"
# shellcheck disable=SC2086
rc=0; out="$(WORKER_SESSION_PROFILE=worker-impl bash "$SCRIPT" --dry-run --profile bare "${args27[@]}" 2>&1)" || rc=$?
contains "27f flag wins over WORKER_SESSION_PROFILE" "$out" "profile=bare"
rc=0; out="$(bash "$SCRIPT" --dry-run --relay PROJ-9999-leg some/doc.md "$tmp/nosig" 99999999999 "$tmp/worker.log" 2>&1)" || rc=$?
check "27f --relay alone (forces chief-relay): launches" "$rc" "0"
contains "27f --relay: forced profile applied" "$out" "profile=chief-relay"
rc=0; out="$(bash "$SCRIPT" --dry-run --judge PROJ-9999-leg "$doc_tier_judge" "$tmp/nosig" 99999999999 "$tmp/worker.log" 2>&1)" || rc=$?
check "27f --judge alone (forces console-judge): launches" "$rc" "0"
contains "27f --judge: forced profile applied" "$out" "profile=console-judge"
rc=0; out="$(bash "$SCRIPT" --dry-run --judge PROJ-9999-leg "$doc_tier_judge" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-opus-5-5 2>&1)" || rc=$?
check "27f --judge on Opus 5.5: refused with exit 2" "$rc" "2"
contains "27f --judge on Opus 5.5: the model check refuses it" "$out" "judge-preface.md is written for Opus 5.6"
rc=0; out="$(bash "$SCRIPT" --dry-run --judge PROJ-9999-leg "$doc_tier_judge" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-sonnet-5-5 2>&1)" || rc=$?
check "27f --judge on Sonnet 5.5: refused with exit 2" "$rc" "2"
contains "27f --judge on Sonnet 5.5: the model check refuses it" "$out" "judge-preface.md is written for Sonnet 5.6"
rc=0; out="$(bash "$SCRIPT" --dry-run --judge PROJ-9999-leg "$doc_tier_judge" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-sonnet-5-6 2>&1)" || rc=$?
check "27f --judge on Sonnet 5.6: launches" "$rc" "0"

# shellcheck disable=SC2086
rc=0; out="$(WORKER_SESSION_PROFILE='' bash "$SCRIPT" --dry-run "${args27[@]}" 2>&1)" || rc=$?
check "27g empty WORKER_SESSION_PROFILE is not a profile: refused with exit 2" "$rc" "2"
# shellcheck disable=SC2086
rc=0; out="$(bash "$SCRIPT" --dry-run --profile '' "${args27[@]}" 2>&1)" || rc=$?
check "27g --profile '' is not a profile: refused with exit 2" "$rc" "2"


check "28a no launch record exists for a session that was never launched" "$([ -e "$LL_DIR/PROJ-3270-N1-dry.log" ] && echo present || echo none)" "none"

rc=0; out="$(bash "$SCRIPT" --dry-run --profile worker-impl PROJ-3270-N1-dry "$some_doc" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-sonnet-5-5 2>&1)" || rc=$?
check "28b --dry-run exits 0" "$rc" "0"
check "28b --dry-run writes no launch record" "$([ -e "$LL_DIR/PROJ-3270-N1-dry.log" ] && echo present || echo none)" "none"

d28="$tmp/c28"; mk_launch_stubs "$d28" "PROJ-3270-N2-real"; mkdir -p "$tmp/repo28"
rc=0
CANARY_SECRET=hunter2-canary ANTHROPIC_API_KEY=sk-canary-not-real \
  run_worker "$d28" "$tmp/repo28" "PROJ-3270-N2-real" "claude-sonnet-5" >/dev/null 2>&1 || rc=$?
wait_record "$d28" || true
check "28c real --profile worker-impl launch: exit 0" "$rc" "0"
rec28="$(ll_line PROJ-3270-N2-real)"
check "28c launch record is exactly one line" "$(ll_line PROJ-3270-N2-real | wc -l | tr -d '[:space:]')" "1"
check "28c record carries the profile field the cohort reader matches" "$(printf '%s\n' "$rec28" | awk '{for(i=1;i<=NF;i++) if($i=="profile=worker-impl"){f=1}} END{print f+0}')" "1"
contains "28c record names the session" "$rec28" " session=PROJ-3270-N2-real "
contains "28c record names the role" "$rec28" " role=worker "
contains "28c record names the lane" "$rec28" " lane=native "
contains "28c record names the model" "$rec28" " model=claude-sonnet-5 "
check "28c record ends with an ISO-8601 UTC launch time" "$(printf '%s\n' "$rec28" | grep -Ec ' launched=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$')" "1"
not_contains "28c record holds no env value (canary secret)" "$rec28" "hunter2-canary"
not_contains "28c record holds no env value (canary key)" "$rec28" "sk-canary-not-real"
check "28c record carries only the fixed launch-metadata keys" "$(printf '%s\n' "$rec28" | tr ' ' '\n' | sed 1d | cut -d= -f1 | paste -sd, -)" "profile,lane,model,role,session,session_id,launched"

r28w="$tmp/Repo28W"; mkdir -p "$r28w"; git -C "$r28w" init -q
git -C "$r28w" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$r28w" worktree add -q "$tmp/repo28w-x" -b feat/x 2>/dev/null
git -C "$r28w" worktree add -q "$tmp/repo28w-plus" -b 'feat/x+y' 2>/dev/null
git -C "$r28w" worktree add -q --detach "$tmp/repo28w-det" 2>/dev/null
d28w="$tmp/c28w"; mk_launch_stubs "$d28w" "PROJ-3270-N8-wt"
rc=0; run_worker "$d28w" "$tmp/repo28w-x" "PROJ-3270-N8-wt" "claude-sonnet-5" >/dev/null 2>&1 || rc=$?
wait_record "$d28w" || true
check "28c-wt real launch from a linked worktree on feat/x: exit 0" "$rc" "0"
rec28w="$(ll_line PROJ-3270-N8-wt)"
contains "28c-wt record names the branch and the repo before launched=" "$rec28w" " branch=feat/x repo=repo28w launched="
check "28c-wt record's key set gains branch and repo" "$(printf '%s\n' "$rec28w" | tr ' ' '\n' | sed 1d | cut -d= -f1 | paste -sd, -)" "profile,lane,model,role,session,session_id,branch,repo,launched"
nb28() {
  local rc=0 rec
  mk_launch_stubs "$2" "$4"
  ( cd "$tmp" && run_worker "$2" "$3" "$4" "claude-sonnet-5" >/dev/null 2>&1 ) || rc=$?
  wait_record "$2" || true
  rec="$(ll_line "$4")"
  check "28c-nb $1: exit 0" "$rc" "0"
  contains "28c-nb $1: the launch is still recorded" "$rec" " session=$4 "
  not_contains "28c-nb $1: no branch= field" "$rec" " branch="
  not_contains "28c-nb $1: no repo= field" "$rec" " repo="
  contains "28c-nb $1: the arm log WARNs" "$(cat "$2/log" 2>/dev/null || true)" "WARN launch record has no branch"
}
nb28 "detached HEAD" "$tmp/c28nd" "$tmp/repo28w-det" "PROJ-3270-N9-det"
nb28 "feat/x+y is outside the pattern" "$tmp/c28np" "$tmp/repo28w-plus" "PROJ-3270-N10-plus"

d28b="$tmp/c28b"; mk_launch_stubs "$d28b" "PROJ-3270-N3-noprof"; mkdir -p "$tmp/repo28b"
RUN_WORKER_ARGS='--no-profile' run_worker "$d28b" "$tmp/repo28b" "PROJ-3270-N3-noprof" "claude-sonnet-5" >/dev/null 2>&1 || true
wait_record "$d28b" || true
rec28b="$(ll_line PROJ-3270-N3-noprof)"
contains "28d --no-profile launch is recorded as profile=none" "$rec28b" " profile=none "
contains "28d --no-profile launch is still role=worker" "$rec28b" " role=worker "

d28c="$tmp/c28c"; mk_launch_stubs "$d28c" "PROJ-3270-N4-relay"; mkdir -p "$tmp/repo28c"
RUN_WORKER_ARGS='--relay' run_worker "$d28c" "$tmp/repo28c" "PROJ-3270-N4-relay" >/dev/null 2>&1 || true
wait_record "$d28c" || true
rec28c="$(ll_line PROJ-3270-N4-relay)"
contains "28e --relay launch is recorded with its forced profile" "$rec28c" " profile=chief-relay "
contains "28e --relay launch is recorded role=relay" "$rec28c" " role=relay "

d28d="$tmp/c28d"; mk_launch_stubs "$d28d" "PROJ-3270-N5-judge"; mkdir -p "$tmp/repo28d"
RUN_WORKER_ARGS='--judge' run_worker "$d28d" "$tmp/repo28d" "PROJ-3270-N5-judge" "claude-sonnet-5-6" >/dev/null 2>&1 || true
wait_record "$d28d" || true
rec28d="$(ll_line PROJ-3270-N5-judge)"
contains "28f --judge launch is recorded with its forced profile" "$rec28d" " profile=console-judge "
contains "28f --judge launch is recorded role=judge" "$rec28d" " role=judge "

d28e="$tmp/c28e"; mk_launch_stubs "$d28e" "PROJ-3795-N1-binleak"; mkdir -p "$tmp/repo28e"
rc=0
HIMMEL_CONSOLE_JUDGE_QID=ambient-sibling HIMMEL_CONSOLE_JUDGE_DOC="$tmp/ambient-sibling-judge-1.md" \
WORKER_SESSION_CLAUDE_BIN="$tmp/stale-claude-codex-bin" \
  RUN_WORKER_ARGS='--judge' run_worker "$d28e" "$tmp/repo28e" "PROJ-3795-N1-binleak" "claude-sonnet-5-6" >/dev/null 2>&1 || rc=$?
wait_record "$d28e" || true
env28e="$(cat "$d28e/env-record" 2>/dev/null || true)"
check "full --judge launch, ambient WORKER_SESSION_CLAUDE_BIN: exit 0" "$rc" "0"
contains "full --judge launch, ambient WORKER_SESSION_CLAUDE_BIN: env-record was actually produced (judge still gets its medium default)" "$(cat "$d28e/record" 2>/dev/null || true)" "--effort medium"
not_contains "full --judge launch, ambient WORKER_SESSION_CLAUDE_BIN: does not reach the armed process env" "$env28e" "WORKER_SESSION_CLAUDE_BIN=$tmp/stale-claude-codex-bin"
contains "full --judge launch exports HIMMEL_CONSOLE_JUDGE=1 (guard-judge-writes.sh marker)" "$env28e" "HIMMEL_CONSOLE_JUDGE=1"
mkdir -p "$tmp/home4608/.cache/himmel/verdicts/Q4608/scratch"
printf -- '---\nresume_cwd: %s\ndescription: x\ntemplate_version: 3\n---\n> **Prior art:** none found (qmd -c jira-himmel "fixture")\n' "$tmp/home4608/.cache/himmel/verdicts/Q4608/scratch" > "$tmp/c4608-doc.md"
d4608="$tmp/c4608"; mk_launch_stubs "$d4608" "PROJ-4608-N1-bind"; mkdir -p "$tmp/repo4608"
rc=0
some_doc="$tmp/c4608-doc.md" RUN_WORKER_ARGS="--judge" run_worker "$d4608" "$tmp/repo4608" "PROJ-4608-N1-bind" "claude-sonnet-5-6" >/dev/null 2>&1 || rc=$?
wait_record "$d4608" || true
env4608="$(cat "$d4608/env-record" 2>/dev/null || true)"
check "full --judge launch with a verdicts scratch resume_cwd: exit 0" "$rc" "0"
contains "--judge launch exports its own doc" "$env4608" "HIMMEL_CONSOLE_JUDGE_DOC=$tmp/c4608-doc.md"
contains "--judge launch exports its qid" "$env4608" "HIMMEL_CONSOLE_JUDGE_QID=Q4608"
contains "PROJ-4608 control: the env-record was produced by a judge launch" "$env4608" "HIMMEL_CONSOLE_JUDGE=1"
not_contains "full --judge launch (other doc) carries no binding to a qid it cannot derive" "$env28e" "HIMMEL_CONSOLE_JUDGE_QID="
not_contains "an ambient sibling qid never reaches a judge whose qid is underivable" "$env28e" "ambient-sibling"
not_contains "an ambient sibling doc never reaches the armed judge" "$env28e" "HIMMEL_CONSOLE_JUDGE_DOC=$tmp/ambient-sibling-judge-1.md"

d28f="$tmp/c28f"; mk_launch_stubs "$d28f" "PROJ-3795-N2-binleak-profile"; mkdir -p "$tmp/repo28f"
rc=0
WORKER_SESSION_CLAUDE_BIN="$tmp/stale-claude-codex-bin" \
  RUN_WORKER_ARGS='--profile worker-impl' run_worker "$d28f" "$tmp/repo28f" "PROJ-3795-N2-binleak-profile" "claude-sonnet-5" >/dev/null 2>&1 || rc=$?
wait_record "$d28f" || true
env28f="$(cat "$d28f/env-record" 2>/dev/null || true)"
check "full --profile worker-impl launch, ambient WORKER_SESSION_CLAUDE_BIN: exit 0" "$rc" "0"
contains "full --profile worker-impl launch, ambient WORKER_SESSION_CLAUDE_BIN: env-record was actually produced (WORKER_SESSION_PROFILE_SETTINGS still resolved)" "$env28f" "WORKER_SESSION_PROFILE_SETTINGS="
not_contains "full --profile worker-impl launch, ambient WORKER_SESSION_CLAUDE_BIN: does not reach the armed process env" "$env28f" "WORKER_SESSION_CLAUDE_BIN=$tmp/stale-claude-codex-bin"

# shellcheck disable=SC2317,SC2329  # _as_claude is invoked indirectly, through RUN_WORKER_WRAP
_as_claude() { (exec -a claude bash -c '"$@"; exit $?' _ "$@"); }
d28g="$tmp/c28g"; mk_launch_stubs "$d28g" "PROJ-3795-N3-effortleak"; mkdir -p "$tmp/repo28g"
rc=0
CLAUDE_CODE_EFFORT_LEVEL=low HEADED_ARM_WORKER_PREFLIGHT="$PROCEED_PREFLIGHT" \
  RUN_WORKER_ARGS='--judge' RUN_WORKER_WRAP=_as_claude run_worker "$d28g" "$tmp/repo28g" "PROJ-3795-N3-effortleak" "claude-sonnet-5-6" >/dev/null 2>&1 || rc=$?
wait_record "$d28g" || true
env28g="$(cat "$d28g/env-record" 2>/dev/null || true)"
check "full --judge launch, ambient CLAUDE_CODE_EFFORT_LEVEL=low: exit 0" "$rc" "0"
contains "full --judge launch, ambient CLAUDE_CODE_EFFORT_LEVEL=low: judge still gets medium" "$(cat "$d28g/record" 2>/dev/null || true)" "--effort medium"
not_contains "full --judge launch, ambient CLAUDE_CODE_EFFORT_LEVEL=low: ambient low never reaches the armed process" "$env28g" "CLAUDE_CODE_EFFORT_LEVEL=low"

d28h="$tmp/c28h"; mk_launch_stubs "$d28h" "PROJ-3795-N4-effortoverride"; mkdir -p "$tmp/repo28h"
rc=0
HIMMEL_CONSOLE_JUDGE_EFFORT=low \
  RUN_WORKER_ARGS='--judge' run_worker "$d28h" "$tmp/repo28h" "PROJ-3795-N4-effortoverride" "claude-sonnet-5-6" >/dev/null 2>&1 || rc=$?
wait_record "$d28h" || true
check "full --judge launch, explicit HIMMEL_CONSOLE_JUDGE_EFFORT: exit 0" "$rc" "0"
contains "full --judge launch, explicit HIMMEL_CONSOLE_JUDGE_EFFORT: the override wins" "$(cat "$d28h/record" 2>/dev/null || true)" "--effort low"
not_contains "full --judge launch, explicit HIMMEL_CONSOLE_JUDGE_EFFORT: the medium default is not also present" "$(cat "$d28h/record" 2>/dev/null || true)" "--effort medium"
d28hi="$tmp/c28hi"; mk_launch_stubs "$d28hi" "PROJ-3795-N4-effortoverridehigh"; mkdir -p "$tmp/repo28hi"
rc=0
HIMMEL_CONSOLE_JUDGE_EFFORT=high \
  RUN_WORKER_ARGS='--judge' run_worker "$d28hi" "$tmp/repo28hi" "PROJ-3795-N4-effortoverridehigh" "claude-sonnet-5-6" >/dev/null 2>&1 || rc=$?
wait_record "$d28hi" || true
check "full --judge launch, explicit HIMMEL_CONSOLE_JUDGE_EFFORT=high: exit 0" "$rc" "0"
contains "full --judge launch, explicit HIMMEL_CONSOLE_JUDGE_EFFORT=high: the explicit high wins" "$(cat "$d28hi/record" 2>/dev/null || true)" "--effort high"

d28j="$tmp/c28j"; mk_launch_stubs "$d28j" "PROJ-6918-N1-consolemarker"; mkdir -p "$tmp/repo28j"
rc=0
HIMMEL_CONSOLE=1 \
  RUN_WORKER_ARGS='--profile worker-impl' run_worker "$d28j" "$tmp/repo28j" "PROJ-6918-N1-consolemarker" "claude-sonnet-5" >/dev/null 2>&1 || rc=$?
wait_record "$d28j" || true
env28j="$(cat "$d28j/env-record" 2>/dev/null || true)"
check "full worker launch, ambient HIMMEL_CONSOLE=1: exit 0" "$rc" "0"
contains "full worker launch, ambient HIMMEL_CONSOLE=1: env-record was actually produced" "$env28j" "HIMMEL_CONSOLE_LEG=1"
not_contains "full worker launch, ambient HIMMEL_CONSOLE=1: the chief marker never reaches the worker" "$env28j" "HIMMEL_CONSOLE=1"

d28i="$tmp/c28i"; mk_launch_stubs "$d28i" "PROJ-3795-N5-seamscrub"; mkdir -p "$tmp/repo28i"
rc=0
HEADED_ARM_WORKER_CLAUDE_BIN="$tmp/test-claude-stub" HIMMEL_CONSOLE_JUDGE_EFFORT=medium \
  RUN_WORKER_ARGS='--judge' run_worker "$d28i" "$tmp/repo28i" "PROJ-3795-N5-seamscrub" "claude-sonnet-5-6" >/dev/null 2>&1 || rc=$?
wait_record "$d28i" || true
env28i="$(cat "$d28i/env-record" 2>/dev/null || true)"
check "full --judge launch, both seams set: exit 0" "$rc" "0"
contains "full --judge launch, both seams set: WORKER_SESSION_CLAUDE_BIN takes the seam's value" "$env28i" "WORKER_SESSION_CLAUDE_BIN=$tmp/test-claude-stub"
contains "full --judge launch, both seams set: effort override applied" "$(cat "$d28i/record" 2>/dev/null || true)" "--effort medium"
not_contains "full --judge launch, both seams set: HEADED_ARM_WORKER_CLAUDE_BIN itself never reaches the armed process (cannot leak into a nested arm)" "$env28i" "HEADED_ARM_WORKER_CLAUDE_BIN="
not_contains "full --judge launch, both seams set: HIMMEL_CONSOLE_JUDGE_EFFORT itself never reaches the armed process (cannot leak into a nested arm)" "$env28i" "HIMMEL_CONSOLE_JUDGE_EFFORT="

judge_doc_canon="$(cd -P "$(dirname "$some_doc")" && pwd -P)/$(basename "$some_doc")"
check "28f --judge launch does not gain the handover-doc Edit allow (judge never implements)" \
  "$(jq --arg f "$judge_doc_canon" '(.permissions.allow // []) | any(. == ("Edit(/" + $f + ")"))' "$d28d/PROJ-3270-N5-judge.leg-settings.json" 2>/dev/null)" \
  "false"

d17b_doc="$tmp/sibling-doc.md"
fx_brief '# sibling fixture doc' > "$d17b_doc"
d17b="$tmp/c17b"; mk_launch_stubs "$d17b" "PROJ-3334-leg"; mkdir -p "$tmp/repo17b"
IMPL_GUARD_OK='' HIMMEL_LEAN_WORKER_SESSION='' \
HEADED_ARM_WORKER_TARGET="$HEADED_ARM" \
HEADED_ARM_WORKER_PREFLIGHT="$PROCEED_PREFLIGHT" \
KONSOLE_CMD="$d17b/konsole" PGREP_CMD="$d17b/pgrep" \
WORKER_SESSION_REPO="$tmp/repo17b" HEADED_ARM_LOCK_DIR="$d17b/locks" HEADED_ARM_PROC="$d17b/proc" \
  bash "$SCRIPT" --profile worker-impl "PROJ-3334-leg" "$d17b_doc" "$d17b/signal-never" "$PAST" "$d17b/log" "claude-sonnet-5" >/dev/null 2>&1 || true
wait_record "$d17b" || true
d17b_doc_canon="$(cd -P "$(dirname "$d17b_doc")" && pwd -P)/$(basename "$d17b_doc")"
check "a worker's settings grant Edit on its OWN doc" \
  "$(jq --arg f "$d17b_doc_canon" '(.permissions.allow // []) | any(. == ("Edit(/" + $f + ")"))' "$d17b/PROJ-3334-leg.leg-settings.json" 2>/dev/null)" \
  "true"
check "a worker's settings do NOT grant Edit on a SIBLING worker's doc in the same bucket" \
  "$(jq --arg f "$some_doc_canon" '(.permissions.allow // []) | any(. == ("Edit(/" + $f + ")"))' "$d17b/PROJ-3334-leg.leg-settings.json" 2>/dev/null)" \
  "false"

d28e="$tmp/c28e"; mk_launch_stubs "$d28e" "PROJ-3270-N2-real"; mkdir -p "$tmp/repo28e"
run_worker "$d28e" "$tmp/repo28e" "PROJ-3270-N2-real" "claude-sonnet-5" >/dev/null 2>&1 || true
wait_record "$d28e" || true
check "28g a relaunch of the same session appends a second line" "$(ll_line PROJ-3270-N2-real | wc -l | tr -d '[:space:]')" "2"

d28f="$tmp/c28f"; mk_launch_stubs "$d28f" "PROJ-3270-N6-blocked"; mkdir -p "$tmp/repo28f"
: > "$tmp/not-a-dir"
rc=0
HIMMELCTL_CACHE_DIR="$tmp/not-a-dir" run_worker "$d28f" "$tmp/repo28f" "PROJ-3270-N6-blocked" "claude-sonnet-5" >/dev/null 2>&1 || rc=$?
wait_record "$d28f" || true
check "28h an unwritable record dir does not stop the launch (exit 0)" "$rc" "0"
check "28h ... and the launch still reached konsole" "$([ -s "$d28f/record" ] && echo launched || echo none)" "launched"
contains "28h ... and the launch log says the record was not written" "$(cat "$d28f/log" 2>/dev/null || true)" "launch record NOT written"

lr_bucket="$tmp/lr-bucket"; mkdir -p "$lr_bucket"
printf '{"family":"lr"}\n' > "$lr_bucket/fleet-control.json"
export BRIDGE_ROOT="$HOME/.claude/handover/bridge"
lr_inbox="$BRIDGE_ROOT/consoles/lr-chief.md"
mkdir -p "${lr_inbox%/*}"; : > "$lr_inbox"
lr_run() {
  local d="$1" n="$2" doc="$3"; shift 3
  lr_rc=0
  lr_out="$(HIMMEL_CONSOLE_NAME=lr-chief IMPL_GUARD_OK='' HIMMEL_CONSOLE_LEG='' HEADED_ARM_WORKER_TARGET="$HEADED_ARM" \
    HEADED_ARM_WORKER_PREFLIGHT="$PROCEED_PREFLIGHT" KONSOLE_CMD="$d/konsole" PGREP_CMD="$d/pgrep" \
    WORKER_SESSION_REPO="$tmp/repo29" HEADED_ARM_LOCK_DIR="$d/locks" HEADED_ARM_PROC="$d/proc" \
    bash "$SCRIPT" --profile worker-impl "$@" "$n" "$doc" "$d/signal-never" "$PAST" "$d/log" claude-sonnet-5 2>&1)" || lr_rc=$?
}
mkdir -p "$tmp/repo29"
lr_doc="$lr_bucket/PROJ-29-N1-nomanifest.md"
fx_brief '# PROJ-29 — fixture — worker N1 (claude-sonnet-5)' > "$lr_doc"
d29a="$tmp/c29a"; mk_launch_stubs "$d29a" "PROJ-29-N1-nomanifest"
lr_since=$(date +%s); lr_run "$d29a" PROJ-29-N1-nomanifest "$lr_doc"
check "29a a managed worker with no manifest reference is refused (exit 10)" "$lr_rc" "10"
contains "29a ... the launch log carries the LAUNCH-REFUSED line with the cause" "$(cat "$d29a/log" 2>/dev/null)" "LAUNCH-REFUSED PROJ-29-N1-nomanifest fleet-paused: managed worker has no manifest reference"
contains "29a ... and the chief inbox carries it" "$(cat "$lr_inbox")" "LAUNCH-REFUSED PROJ-29-N1-nomanifest fleet-paused: managed worker has no manifest reference"
check "29a ... and konsole was never reached" "$([ -s "$d29a/record" ] && echo launched || echo none)" "none"
contains "29a ... and the log opens on the attempt's LAUNCH-START line" "$(head -n 1 "$d29a/log" 2>/dev/null)" "LAUNCH-START PROJ-29-N1-nomanifest epoch="
lr_rc=0; lr_out="$(PGREP_CMD="$d29a/pgrep" bash "$HERE/launch-confirm.sh" --since "$lr_since" --chief lr-chief --secs 1 PROJ-29-N1-nomanifest "$d29a/log" 2>&1)" || lr_rc=$?
check "29a ... and launch-confirm reports the refused attempt (exit 1)" "$lr_rc" "1"
contains "29a ... naming the launcher's reason" "$lr_out" "LAUNCH-UNCONFIRMED PROJ-29-N1-nomanifest the launcher refused: fleet-paused: managed worker has no manifest reference"
lr_wt_doc="$tmp/lr-wt-doc.md"
{ printf -- '---\nresume_cwd: %s\ndescription: x\n---\n' "$tmp/repo29/.claude/worktrees/feat+missing-29"; printf '%s\n' '> **Prior art:** none found (qmd -c jira-himmel "fixture")'; } > "$lr_wt_doc"
d29b="$tmp/c29b"; mk_launch_stubs "$d29b" "PROJ-29-N2-noworktree"
lr_run "$d29b" PROJ-29-N2-noworktree "$lr_wt_doc"
check "29b a brief whose resume_cwd worktree is missing is refused (exit 2)" "$lr_rc" "2"
contains "29b ... the launch log carries the LAUNCH-REFUSED line with the cause" "$(cat "$d29b/log" 2>/dev/null)" "LAUNCH-REFUSED PROJ-29-N2-noworktree the doc's resume_cwd ($tmp/repo29/.claude/worktrees/feat+missing-29) is not an existing git worktree"
contains "29b ... and the chief inbox carries it" "$(cat "$lr_inbox")" "LAUNCH-REFUSED PROJ-29-N2-noworktree the doc's resume_cwd"
d29c="$tmp/c29c"; mk_launch_stubs "$d29c" "PROJ-29-N1-nomanifest"
lr_before="$(wc -l < "$lr_inbox")"
lr_run "$d29c" PROJ-29-N1-nomanifest "$lr_doc" --dry-run
check "29c --dry-run refuses the no-manifest launch the real launch refuses (exit 10)" "$lr_rc" "10"
contains "29c ... with the same cause" "$lr_out" "managed worker has no manifest reference"
lr_run "$d29c" PROJ-29-N2-noworktree "$lr_wt_doc" --dry-run
check "29c --dry-run refuses the missing-worktree launch (exit 2)" "$lr_rc" "2"
check "29c ... and a dry run writes no launch log" "$([ -e "$d29c/log" ] && echo wrote || echo none)" "none"
check "29c ... and no inbox line" "$(wc -l < "$lr_inbox")" "$lr_before"
lr_rc=0; HIMMEL_CONSOLE_NAME=lr-chief bash "$SCRIPT" --profile worker-impl PROJ-29-N3-short "$lr_doc" >/dev/null 2>&1 || lr_rc=$?
check "29d a usage refusal exits 2" "$lr_rc" "2"
contains "29d ... and the chief inbox names the session" "$(cat "$lr_inbox")" "LAUNCH-REFUSED PROJ-29-N3-short"
lr_other_inbox="${lr_inbox%/*}/inherited-chief.md"; : > "$lr_other_inbox"
lr_inh_log="$tmp/inherited-29h.log"
lr_rc=0; HIMMEL_CONSOLE_NAME=lr-chief LOG="$lr_inh_log" NAME=inherited-session CHIEF_NAME=inherited-chief bash "$SCRIPT" --profile worker-impl PROJ-29-N8-inherit "$lr_doc" >/dev/null 2>&1 || lr_rc=$?
check "29h a usage refusal with LOG, NAME and CHIEF_NAME exported exits 2" "$lr_rc" "2"
check "29h ... never writes the inherited LOG" "$([ -e "$lr_inh_log" ] && echo wrote || echo none)" "none"
check "29h ... never routes to the inherited CHIEF_NAME" "$(wc -c < "$lr_other_inbox" | tr -d ' ')" "0"
not_contains "29h ... never names the inherited NAME" "$(cat "$lr_inbox")" "inherited-session"
contains "29h ... names the scanned session to the scanned chief" "$(cat "$lr_inbox")" "LAUNCH-REFUSED PROJ-29-N8-inherit"
lr_form="$(sed -n '/^setsid nohup bash scripts\/handover\/chief-kit\/headed-arm-worker.sh/,/&$/p' "$HERE/../../../docs/handover/chief-sections/dispatching-workers.md")"
contains "29e the documented launch form passes --fleet" "$lr_form" "--fleet"
not_contains "29e the documented launch form no longer sends stderr to /dev/null" "$lr_form" ">/dev/null 2>&1"
contains "29e the documented launch form logs stderr" "$lr_form" "2>&1 &"
lr_tpl="$(sed -n '/^4\. Launch:/,/^5\. /p' "$HERE/../../../docs/handover/chief-sections/dispatch.md")"
contains "29e the chief template's launch line passes --fleet" "$lr_tpl" "--fleet"
contains "29e the chief template's launch line runs launch-confirm.sh" "$lr_tpl" "launch-confirm.sh"
not_contains "29e the chief template's launch line no longer sends stderr to /dev/null" "$lr_tpl" ">/dev/null 2>&1"
d29f="$tmp/c29f"; mk_launch_stubs "$d29f" "PROJ-29-N6-ok"; mkdir -p "$tmp/repo29f"
lr_since=$(date +%s); lr_rc=0; run_worker "$d29f" "$tmp/repo29f" "PROJ-29-N6-ok" "claude-sonnet-5" >/dev/null 2>&1 || lr_rc=$?
check "29f a launch that starts its session exits 0" "$lr_rc" "0"
contains "29f ... and closes its attempt with LAUNCH-OK" "$(cat "$d29f/log" 2>/dev/null)" "LAUNCH-OK PROJ-29-N6-ok launched"
lr_rc=0; lr_out="$(PGREP_CMD="$d29f/pgrep" bash "$HERE/launch-confirm.sh" --since "$lr_since" --secs 2 PROJ-29-N6-ok "$d29f/log" 2>&1)" || lr_rc=$?
check "29f ... and launch-confirm confirms it" "$lr_out" "LAUNCH-CONFIRMED PROJ-29-N6-ok pid=9001"
mk_anchorless_tree "$tmp/tree29g"; rm "$tmp/tree29g/scripts/lib/chokepoint-seam-guard.sh"; mkdir -p "$tmp/c29g"
lr_rc=0; HIMMEL_CONSOLE_NAME=lr-chief bash "$tmp/tree29g/scripts/handover/chief-kit/headed-arm-worker.sh" --profile worker-impl PROJ-29-N7-noguard "$lr_doc" "$tmp/c29g/sig" 1 "$tmp/c29g/log" claude-sonnet-5 >/dev/null 2>&1 || lr_rc=$?
check "29g a launch the seam guard refuses exits 96" "$lr_rc" "96"
contains "29g ... and its log opens the attempt" "$(cat "$tmp/c29g/log" 2>/dev/null)" "LAUNCH-START PROJ-29-N7-noguard epoch="
contains "29g ... and closes it with LAUNCH-REFUSED" "$(cat "$tmp/c29g/log" 2>/dev/null)" "LAUNCH-REFUSED PROJ-29-N7-noguard cannot load"
contains "29g ... and the chief inbox carries it" "$(cat "$lr_inbox")" "LAUNCH-REFUSED PROJ-29-N7-noguard cannot load"


l1_launch() {
  local tree="$tmp/tree-l1-$1" name="PROJ-9631-N1-l1$1" doc
  mk_anchorless_tree "$tree"
  rm "$tree/scripts/lib/fleet-reservation-key.sh"
  # shellcheck disable=SC2016
  printf '. %q\nif [ %q = every ] || [ ! -e %q ]; then echo x >> %q; rm -rf "$SLOTS/.admit"; fi\n' \
    "$(cd "$HERE/../../lib" && pwd)/fleet-reservation-key.sh" "$2" "$tree/fired" "$tree/fired" > "$tree/scripts/lib/fleet-reservation-key.sh"
  printf '%s\n' '#!/usr/bin/env bash' "touch '$tree/target-ran'" 'exit 0' > "$tree/target.sh"
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$tree/ps"
  chmod 755 "$tree/target.sh" "$tree/ps"; mkdir -p "$tree/proc"
  mkdir -p "$tmp/l1-$1"; doc="$tmp/l1-$1/$name.md"; fx_brief "# $name" > "$doc"
  l1_manifest="$tmp/l1-$1/fleet.json"
  bash "$HERE/fleet-manifest.sh" control init "$l1_manifest" --target 4 >/dev/null || return 1
  bash "$HERE/fleet-manifest.sh" control set "$l1_manifest" --mode active --expect-gen 1 >/dev/null || return 1
  bash "$HERE/fleet-manifest.sh" add "$l1_manifest" "$doc" --lane native --pending >/dev/null || return 1
  l1_tree="$tree" l1_log="$tmp/log-l1-$1" l1_rc=0
  FLEET_ADMIT_LAUNCH_WAIT_SECS=10 FLEET_PS_CMD="$tree/ps" FLEET_PROC="$tree/proc" CADENCE_USAGE_SKIP_REFRESH=1 \
    CADENCE_USAGE_CACHE="$tmp/no-native-cache" HEADED_ARM_WORKER_TARGET="$tree/target.sh" \
    HEADED_ARM_WORKER_PREFLIGHT="$tree/scripts/lib/usage-preflight.sh" \
    bash "$SCRIPT" --no-profile --fleet "$l1_manifest" "$name" "$doc" "$tmp/sig-l1-$1" "$PAST" "$l1_log" claude-sonnet-5-5 >/dev/null 2>&1 || l1_rc=$?
  l1_cause="$(jq -rs --arg n "$name" '[.[] | select(.name == $n)] | last | .cause' "$HOME/.himmel/launch-refusals.jsonl" 2>/dev/null)"
  [ -e "$tree/fired" ] || grep -E 'bank-preflight|fleet-runtime|refusing' "$l1_log" 2>/dev/null | tail -4
}
if ! command -v flock >/dev/null 2>&1; then
  echo "SKIP - L1/L1c: fleet-manifest.sh needs util-linux flock, absent here"
else
l1_launch every every
check "L1 the whole-lock loss trigger fired" yes "$([ -e "$l1_tree/fired" ] && echo yes || echo no)"
check "L1 a lock lost on every pass: exit 10" 10 "$l1_rc"
check "L1 ... recorded as an admission refusal, not a pause" fleet-admission "$l1_cause"
check "L1 ... the log holds the preflight's lost-lock refusal" yes "$(grep -qF 'was lost during admission (pre-reserve) and the re-admissions did not keep it' "$l1_log" && echo yes || echo no)"
check "L1 ... and never the fleet cap" no "$(grep -qE 'fleet-size cap reached|FLEET_CAP_OK' "$l1_log" && echo yes || echo no)"
l1_launch once once
check "L1c the whole-lock loss trigger fired once" 1 "$(grep -c x "$l1_tree/fired" 2>/dev/null)"
check "L1c a lock lost once: the launch passes the preflight" no "$(grep -q 'fleet admission refused' "$l1_log" && echo yes || echo no)"
check "L1c ... after one re-admission" yes "$(grep -qF 'admission lock lost (pre-reserve) — re-running admission (1 of 2)' "$l1_log" && echo yes || echo no)"
check "L1c ... and the launch reaches its target" yes "$([ -e "$l1_tree/target-ran" ] && echo yes || echo no)"
check "L1 control: a launch refused on every pass never reaches its target" no "$([ -e "$tmp/tree-l1-every/target-ran" ] && echo yes || echo no)"
fi

mt_dry() {
  local doc="$1" mt_envs=(); shift
  read -r -a mt_envs <<< "${MT_ENV-HIMMEL_CONSOLE=1}"
  env -u HIMMEL_CONSOLE -u HIMMEL_CONSOLE_LEG -u HIMMEL_HOOK_INTEGRITY_BYPASS_OK -u HIMMEL_MAINTAINER_ACTION -u WORKER_SESSION_PROFILE ${mt_envs[@]+"${mt_envs[@]}"} \
    bash "${MT_SCRIPT:-$SCRIPT}" --dry-run "$@" PROJ-9999-leg "$doc" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-sonnet-5-5 2>&1
}
mt_hooks_doc="$tmp/mt-hooks.md";   fx_brief '# fixture brief' '> profile: maintainer-hooks' '> **Maintainer:** hook-edit — fixture hook fix' > "$mt_hooks_doc"
mt_noline_doc="$tmp/mt-noline.md"; fx_brief '# fixture brief' '> profile: maintainer-hooks' > "$mt_noline_doc"
mt_other_doc="$tmp/mt-other.md";   fx_brief '# fixture brief' '> profile: maintainer-hooks' '> **Maintainer:** upkeep-vm — fixture vm upkeep' > "$mt_other_doc"
mt_noreason_doc="$tmp/mt-noreason.md"; fx_brief '# fixture brief' '> profile: maintainer-hooks' '> **Maintainer:** hook-edit —' > "$mt_noreason_doc"
mt_wrongprof_doc="$tmp/mt-wrongprof.md"; fx_brief '# fixture brief' '> profile: worker-impl' '> **Maintainer:** hook-edit — fixture hook fix' > "$mt_wrongprof_doc"
mt_plain_doc="$tmp/mt-plain.md";   fx_brief '# fixture brief' '> profile: worker-impl' > "$mt_plain_doc"

rc=0; out="$(mt_dry "$mt_hooks_doc")" || rc=$?
check "54a chief + brief naming hook-edit on maintainer-hooks: exit 0" "$rc" "0"
contains "54a the launch prints the maintainer line (action, profile, decision, grants)" "$out" "maintainer: action=hook-edit profile=maintainer-hooks decision=1465 grants=HIMMEL_HOOK_INTEGRITY_BYPASS_OK"
d54="$tmp/c54"; mk_launch_stubs "$d54" "PROJ-3545-N1-maint"; mkdir -p "$tmp/repo54"
some_doc_54="$some_doc"; some_doc="$mt_hooks_doc"
rc=0; RUN_WORKER_ARGS='' RUN_WORKER_WRAP="env -u HIMMEL_HOOK_INTEGRITY_BYPASS_OK -u HIMMEL_MAINTAINER_ACTION HIMMEL_CONSOLE=1" \
  run_worker "$d54" "$tmp/repo54" "PROJ-3545-N1-maint" "claude-sonnet-5" >/dev/null 2>&1 || rc=$?
some_doc="$some_doc_54"
wait_record "$d54" || true
check "54a real launch from the chief's shell, no bypass in it: exit 0" "$rc" "0"
contains "54a the launch log carries the maintainer line" "$(cat "$d54/log" 2>/dev/null || true)" "maintainer: action=hook-edit profile=maintainer-hooks decision=1465 grants=HIMMEL_HOOK_INTEGRITY_BYPASS_OK"
not_contains "54a the cost cohort's launch record stays one line without it" "$(ll_line PROJ-3545-N1-maint)" "maintainer:"
set54="$(sed -n 's/^WORKER_SESSION_PROFILE_SETTINGS=//p' "$d54/env-record" 2>/dev/null | head -n 1)"
check "54a the grant rides the profile's settings file, not the launching shell" "$(jq -r '.env.HIMMEL_HOOK_INTEGRITY_BYPASS_OK // "none"' "$set54" 2>/dev/null)" "1"

rc=0; out="$(mt_dry "$mt_other_doc")" || rc=$?
check "54b an action absent from the list: exit 2" "$rc" "2"
contains "54b ... naming the list" "$out" "maintainer-actions.tsv"
rc=0; out="$(mt_dry "$mt_noline_doc")" || rc=$?
check "54b no Maintainer line: exit 2" "$rc" "2"
contains "54b ... naming the missing line" "$out" "> **Maintainer:**"
rc=0; out="$(mt_dry "$mt_noreason_doc")" || rc=$?
check "54b an empty reason: exit 2" "$rc" "2"
rc=0; out="$(MT_ENV='' mt_dry "$mt_hooks_doc")" || rc=$?
check "54b a shell without the chief marker: exit 2" "$rc" "2"
contains "54b ... saying only the chief launches it" "$out" "chief"
rc=0; out="$(MT_ENV='HIMMEL_CONSOLE=1 HIMMEL_CONSOLE_LEG=1' MT_SCRIPT="$LAUNCH_TREE/scripts/handover/chief-kit/headed-arm-worker.sh" mt_dry "$mt_hooks_doc")" || rc=$?
check "54b a worker's shell (worker marker set): exit 2" "$rc" "2"
mt_agy_dir="$tmp/mt-agy"; mkdir -p "$mt_agy_dir"
stand_in_program "$(command -v bash)" "$mt_agy_dir/agy"
# shellcheck disable=SC2016  # the single quotes hold the chain command for a child shell
[ "$("$mt_agy_dir/agy" -c '. "$1"; agy_lane_role; :' agy "$HERE/../../lib/go-gate.sh" 2>/dev/null)" = worker ] || { echo "FAIL: calibration: the worker chain does not print worker"; exit 1; }
rc=0
# shellcheck disable=SC2016  # the single quotes hold the chain command for a child shell
out="$("$mt_agy_dir/agy" -c '"$@"; rc=$?; exit $rc' agy env -u HIMMEL_CONSOLE_LEG -u HIMMEL_HOOK_INTEGRITY_BYPASS_OK -u HIMMEL_MAINTAINER_ACTION -u WORKER_SESSION_PROFILE HIMMEL_CONSOLE=1 \
  bash "$SCRIPT" --dry-run PROJ-9999-leg "$mt_hooks_doc" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-sonnet-5-5 2>&1)" || rc=$?
check "54b an Antigravity worker chain, the chief marker typed and no worker marker: exit 2" "$rc" "2"
contains "54b ... saying only the chief launches it" "$out" "launched only by the chief"
rc=0; out="$(mt_dry "$mt_hooks_doc" --headless)" || rc=$?
check "54b --headless: exit 2" "$rc" "2"
rc=0; out="$(mt_dry "$mt_hooks_doc" --lane deepseek)" || rc=$?
check "54b a non-native lane: exit 2" "$rc" "2"
rc=0; out="$(mt_dry "$mt_hooks_doc" --profile maintainer-hooks,worker-docs)" || rc=$?
check "54b the maintainer profile in a comma list: exit 2" "$rc" "2"
rc=0; out="$(mt_dry "$mt_hooks_doc" --judge)" || rc=$?
check "54b --judge with the maintainer profile: exit 2" "$rc" "2"
rc=0; out="$(mt_dry "$mt_wrongprof_doc")" || rc=$?
check "54b a Maintainer line on worker-impl: exit 2" "$rc" "2"
contains "54b ... naming the profile to pick" "$out" "maintainer-hooks"

rc=0; out="$(env -u HIMMEL_CONSOLE_LEG -u HIMMEL_MAINTAINER_ACTION HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 bash "$SCRIPT" --dry-run PROJ-9999-leg "$mt_hooks_doc" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-sonnet-5-5 2>&1)" || rc=$?
check "54c the bypass-queue shell + a maintainer brief: exit 0" "$rc" "0"
contains "54c ... launches on worker-impl" "$out" "profile=worker-impl"
not_contains "54c ... with no maintainer line" "$out" "maintainer: action="
rc=0; out="$(env -u HIMMEL_CONSOLE_LEG -u HIMMEL_MAINTAINER_ACTION HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 bash "$SCRIPT" --dry-run PROJ-9999-leg "$mt_wrongprof_doc" "$tmp/nosig" 99999999999 "$tmp/worker.log" claude-sonnet-5-5 2>&1)" || rc=$?
check "54c the bypass-queue shell + a Maintainer line on worker-impl: exit 0" "$rc" "0"

mt_tree="$tmp/mt-tree"; mk_anchorless_tree "$mt_tree"
rm "$mt_tree/scripts/handover/chief-kit/maintainer-actions.tsv"
awk -F'\t' 'BEGIN { OFS = "\t" } /^#/ { print; next } { $2 = "-"; print }' "$HERE/maintainer-actions.tsv" > "$mt_tree/scripts/handover/chief-kit/maintainer-actions.tsv"
rc=0; out="$(MT_SCRIPT="$mt_tree/scripts/handover/chief-kit/headed-arm-worker.sh" mt_dry "$mt_hooks_doc")" || rc=$?
check "54e a list whose grants differ from the profile's settings env: exit 2" "$rc" "2"
contains "54e ... naming the mismatch" "$out" "settings env"
mt_repo_root="$(cd "$HERE/../../.." && pwd)"
mt_hookw_doc="$tmp/mt-hookw.md"
printf '%s\n' '---' "resume_cwd: $mt_repo_root" 'description: fixture brief' '---' '> **Prior art:** none found (qmd -c jira-himmel "fixture")' '' \
  '> profile: maintainer-hooks' '> **Maintainer:** hook-edit — fixture hook fix' '> **Writes:** scripts/hooks/block-worker-write-fence.sh' > "$mt_hookw_doc"
mt_hookw_plain_doc="$tmp/mt-hookw-plain.md"
printf '%s\n' '---' "resume_cwd: $mt_repo_root" 'description: fixture brief' '---' '> **Prior art:** none found (qmd -c jira-himmel "fixture")' '' \
  '> profile: worker-impl' '> **Writes:** scripts/hooks/block-worker-write-fence.sh' > "$mt_hookw_plain_doc"
rc=0; out="$(mt_dry "$mt_hookw_doc")" || rc=$?
check "54f a hook-editing brief on maintainer-hooks launches from the chief's shell with no bypass in it: exit 0" "$rc" "0"
contains "54f ... and the launch is the maintainer one" "$out" "maintainer: action=hook-edit"
rc=0; out="$(mt_dry "$mt_hookw_plain_doc")" || rc=$?
check "54f control: the same Writes on worker-impl with no grant is refused: exit 2" "$rc" "2"
contains "54f ... and the refusal names profile maintainer-hooks" "$out" "maintainer-hooks"
rc=0; out="$(mt_dry "$mt_plain_doc")" || rc=$?
check "54d a plain worker-impl brief: exit 0" "$rc" "0"
not_contains "54d ... prints no maintainer line" "$out" "maintainer: action="

if command -v flock >/dev/null 2>&1; then
  live_census="$tmp/live-worker-census"
  printf '%s\n' '#!/bin/bash' > "$live_census"
  for n in 1 2 3 4 5 6; do printf 'echo "%s claude -n HIMMEL-sim-N%s --autocompact 200000"\n' "$((4194290 + n))" "$n" >> "$live_census"; done
  chmod 755 "$live_census"
  rc=0; out="$(WORKER_SESSION_REMOTE_CONTROL=HIMMEL-sim-N1 WORKER_SESSION_DOC="$tmp/live-worker-doc.md" \
    WORKER_SESSION_ATTEMPT_ID=20261130T000000Z-1-1 HIMMEL_CONSOLE_LEG=1 FLEET_PS_CMD="$live_census" bash "$HERE/test-headed-arm-worker.sh" --fleet-rows-only 2>&1)" || rc=$?
  check 'live worker: the fleet rows pass under a simulated worker environment' 0 "$rc"
  not_contains 'live worker: no fleet row fails under a simulated worker environment' "$out" 'FAIL - fleet'
fi
repo58="$(CDPATH='' cd -- "$HERE/../../.." && pwd -P)"
for cmd58 in "bash scripts/handover/worker-start.sh" "bash $repo58/scripts/handover/worker-start.sh"; do
  json58="$(jq -cn --arg c "$cmd58 $tmp/h58/N1-doc.md 0123abc effort=high model=claude-sonnet-5-5" --arg d "$repo58" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}')"
  for hook58 in auto-approve-safe-bash block-read-secrets; do
    rc58=0
    out58="$(printf '%s' "$json58" | bash "$repo58/scripts/hooks/$hook58.sh" 2>/dev/null)" || rc58=$?
    check "58 R15 $hook58 exits 0 on ${cmd58#bash }" "$rc58" "0"
    check "58 R15 ... and neither denies nor asks" "$(printf '%s' "$out58" | grep -c -E '"(deny|ask)"')" "0"
  done
done

pfdocs56="$HERE/../../../docs/handover"
pf56() {
  local tag="$1" effort="$2" model="$3" wrap="$4" args="$5" d n
  d="$tmp/c56-$tag"; n="PROJ-9956-$tag"
  mk_launch_stubs "$d" "$n"
  WORKER_SESSION_EFFORT="$effort" RUN_WORKER_ARGS="$args" RUN_WORKER_WRAP="$wrap" \
    run_worker "$d" "$himmel17g" "$n" "$model" >/dev/null 2>&1 || true
  wait_record "$d" || true
  printf '%s' "$d/$n.worker-preface.md"
}
ds56="$tmp/ds56-stub"; printf '#!/bin/sh\nexport ANTHROPIC_MODEL=ds56-model\nexit 0\n' > "$ds56"; chmod 755 "$ds56"
p56_native="$(pf56 nat-hi high claude-sonnet-5 "" "--profile worker-impl")"
p56_native_lo="$(pf56 nat-lo low claude-sonnet-5 "" "--profile worker-impl")"
p56_ds="$(pf56 ds-hi high "" "env HEADED_ARM_WORKER_DEEPSEEK_BIN=$ds56" "--lane deepseek --profile worker-impl")"
p56_or="$(pf56 or-hi high "" "env HEADED_ARM_WORKER_OPENROUTER_BIN=$HERE/../../claude-openrouter" "--lane openrouter --profile worker-impl")"
p56_or_lo="$(pf56 or-lo low "" "env HEADED_ARM_WORKER_OPENROUTER_BIN=$HERE/../../claude-openrouter" "--lane openrouter --profile worker-impl")"
d56j="$tmp/c56-judge"; ROLE_DOC="$doc_tier_judge" role_launch "$d56j" "PROJ-9956-judge" "$himmel17g" "" --judge
p56_judge="$d56j/PROJ-9956-judge.worker-preface.md"

exp56() {
  local out="$1" role="$2" block="$3" got="$4"
  { cat "$role" ${block:+"$block"}; printf '\n%s\n' "$(tail -n 1 "$got")"; } > "$out"
}
for row56 in "native:$p56_native:worker-preface-native.md" \
             "deepseek:$p56_ds:worker-preface-claudex.md" "openrouter:$p56_or:worker-preface-openrouter.md"; do
  l56="${row56%%:*}"; rest56="${row56#*:}"; got56="${rest56%%:*}"; blk56="${rest56#*:}"
  exp56 "$tmp/exp56-$l56" "$pfdocs56/worker-preface.md" "$pfdocs56/$blk56" "$got56"
  check "56 R14 $l56 worker preface is core + one block + blank line + launch line, byte for byte" \
    "$(cmp -s "$tmp/exp56-$l56" "$got56" && echo same || echo differs)" "same"
  check "56 R14 $l56 last line is the Worker launch line" "$(tail -n 1 "$got56" | grep -c '^Worker launch: effort=.* model=.*$')" "1"
  for other56 in "# Native coordination" "# Claudex coordination" "# OpenRouter coordination"; do
    want56=0; case "$other56:$blk56" in
      "# Native coordination:worker-preface-native.md"|"# Claudex coordination:worker-preface-claudex.md"|"# OpenRouter coordination:worker-preface-openrouter.md") want56=1 ;;
    esac
    check "56 R14 $l56 holds $other56 exactly when it is its block ($want56)" "$(grep -c -x -F "$other56" "$got56")" "$want56"
  done
  contains "56 C7 $l56 names SUCCESSION accepted:" "$(cat "$got56")" "SUCCESSION accepted:"
  contains "56 C7 $l56 names worker-sections/succession.md" "$(cat "$got56")" "worker-sections/succession.md"
  check "56 C2 $l56 marker bullets are the core's, byte for byte" \
    "$(diff <(sed -n '23,35p;38,43p' "$got56") <(sed -n '23,35p;38,43p' "$pfdocs56/worker-preface.md") >/dev/null && echo same || echo differs)" "same"
done
pair56() {
  local l="$1" a="$2" b="$3"
  check "56 R2 $l same-profile launches differ only in the last line" \
    "$(cmp -s <(sed '$d' "$a") <(sed '$d' "$b") && echo same || echo differs)" "same"
  check "56 R2 $l the two last lines are the two Worker launch lines" \
    "$(tail -n 1 "$a" | sed 's/ model=.*//'),$(tail -n 1 "$b" | sed 's/ model=.*//')" "Worker launch: effort=high,Worker launch: effort=low"
}
pair56 native "$p56_native" "$p56_native_lo"
pair56 openrouter "$p56_or" "$p56_or_lo"

sm56() { grep -E 'SendMessage|ListAgents' "$1" | sort; }
check "56 R1b openrouter: the SendMessage/ListAgents lines are the openrouter block's own" \
  "$(sm56 "$p56_or" | cmp -s - <(sm56 "$pfdocs56/worker-preface-openrouter.md") && echo same || echo differs)" "same"
check "56 R1c deepseek: the SendMessage/ListAgents lines are the claudex block's own" \
  "$(sm56 "$p56_ds" | cmp -s - <(sm56 "$pfdocs56/worker-preface-claudex.md") && echo same || echo differs)" "same"

check "56 R10 the core holds none of the channel or lane words" \
  "$(grep -c -E 'SendMessage|ListAgents|run_in_background|Monitor|git fetch|pull --ff-only|Merge-forward|then hold, no nudge|overrides' "$pfdocs56/worker-preface.md")" "0"
rc=0; bash "$HERE/../../ci/check-doc-byte-budgets.sh" docs/handover/worker-preface-native.md >/dev/null 2>&1 || rc=$?
check "56 R5 the native block has a byte budget row" "$rc" "0"
rowmax56() { bash "$HERE/../../ci/check-doc-byte-budgets.sh" "docs/handover/$1" 2>&1 | sed -n 's/.* <= \([0-9][0-9]*\)$/\1/p'; }
size56() { printf '%s' "$(( $(wc -c < "$1") - $(tail -n 1 "$1" | wc -c) - 1 ))"; } # read-sink-ok: only called with this test's own composed prompt files under $tmp
check "56 R9 composed native is within core + native rows" \
  "$([ "$(size56 "$p56_native")" -le "$(( $(rowmax56 worker-preface.md) + $(rowmax56 worker-preface-native.md) ))" ] && echo within || echo over)" "within"
check "56 R9 composed openrouter is within core + openrouter rows" \
  "$([ "$(size56 "$p56_or")" -le "$(( $(rowmax56 worker-preface.md) + $(rowmax56 worker-preface-openrouter.md) ))" ] && echo within || echo over)" "within"

check "56 R14 judge preface is the role preface, a blank line and the launch line" \
  "$({ cat "$pfdocs56/judge-preface.md"; printf '\n%s\n' "$(tail -n 1 "$p56_judge")"; } | cmp -s - "$p56_judge" && echo same || echo differs)" "same"
check "56 R14 judge last line is the Worker launch line" "$(tail -n 1 "$p56_judge" | grep -c '^Worker launch: effort=.* model=.*$')" "1"
check "56 C3 judge preface holds no channel block" \
  "$(grep -c -E '^# (Native|Claudex|OpenRouter) coordination$' "$p56_judge")" "0"
for t56 in SendMessage ListAgents "S1 relay" "SUCCESSION accepted:"; do
  contains "56 C1 composed native worker has $t56" "$(cat "$p56_native")" "$t56"
done
h57="$tmp/h57"; mkdir -p "$h57/ws" "$HOME/.config/himmel"
git -c init.defaultBranch=main init -q "$h57/repo"
git -C "$h57/repo" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m base
h57_ledger="$h57/repo/.git/cr-critic-scores.jsonl"
h57_wt() { git -C "$h57/repo" worktree add -q -b "feat/h57-$1" "$h57/wt-$1"; }
h57_key() { mkdir -p "$HOME/.himmel"; printf '{"policy":{"CR_IMPL_FAMILY_SINCE":"%s"}}\n' "$1" > "$HOME/.himmel/config.json"; }
h57_nokey() { rm -f "$HOME/.himmel/config.json"; }
h57_sign() { printf '%064d\n' 1 > "$HOME/.config/himmel/go-hmac.key"; }
h57_rows() { { jq -r 'select(.kind == "lineage") | "\(.branch) \(.family) \(.model) \(.actor) \(.source)"' "$h57_ledger" 2>/dev/null || true; } | { grep -F -e "$1" || true; }; }
h57_run() {
  local tag="$1" wt="$2" model="$3" args="${4-}" d="$tmp/h57-$1" n="PROJ-1205-$1"
  mk_launch_stubs "$d" "$n"
  printf -- '---\nresume_cwd: %s\ndescription: x\n---\n> **Prior art:** none found (qmd -c jira-himmel "fixture")\n> **Tier:** opus — design: multi-step design\n' "$wt" > "$d.md"
  H57_RC=0
  some_doc="$d.md" RUN_WORKER_ARGS="${args:---no-profile}" run_worker "$d" "$h57/ws" "$n" "$model" >/dev/null 2>"$d/err" || H57_RC=$?
  wait_record "$d" || true
  H57_REC="$(cat "$d/record" 2>/dev/null || true)"; H57_ERR="$(cat "$d/err" 2>/dev/null || true)"
}
h57_sign; h57_key 2026-12-01
h57_wt h1; h57_run h1 "$h57/wt-h1" claude-opus-5-5
check "57 H1 key set, native launch at claude-opus-5-5: exit 0" "$H57_RC" "0"
check "57 H1 ... appends anthropic with actor launcher from source headed-arm" "$(h57_rows feat/h57-h1)" "feat/h57-h1 anthropic claude-opus-5-5 launcher headed-arm"
h57_wt h1y; h57_run h1y "$h57/wt-h1y" "claude-opus-5-5[1m]"
check "57 H1 ... a [1m] suffix still maps to anthropic" "$(h57_rows feat/h57-h1y)" "feat/h57-h1y anthropic claude-opus-5-5[1m] launcher headed-arm"
h57_wt h1z; h57_run h1z "$h57/wt-h1z" claude-opus-5-5
h57_run h1z2 "$h57/wt-h1z" claude-opus-5-5
check "57 H1 ... a relaunch at the same model appends no second row" "$(h57_rows feat/h57-h1z | wc -l | tr -d ' ')" "1"

h57_wt h2
h57_run h2j "$h57/wt-h2" claude-opus-5-6 "--judge"
check "57 H2 a judge launch is not refused" "$H57_RC" "0"
mkdir -p "$h57/scratch/.cache/himmel/verdicts/Q57/scratch"
h57_run h2s "$h57/scratch/.cache/himmel/verdicts/Q57/scratch" claude-opus-5-6 "--judge"
check "57 H2 a verdicts scratch launch is not refused" "$H57_RC" "0"
check "57 H2 judge and scratch launches appended nothing (a consult shares the judge's READONLY_ROLE gate)" "$(h57_rows feat/h57-h2)" ""

h57_refuses() {
  local why="$1"
  check "57 $why: refused with exit 2" "$H57_RC" "2"
  check "57 $why: the launch never reached konsole" "$H57_REC" ""
  contains "57 $why: the refusal names the stamp" "$H57_ERR" "could not stamp the author model"
}
git -C "$h57/repo" worktree add -q --detach "$h57/wt-det"
h57_run h3d "$h57/wt-det" claude-opus-5-5
h57_refuses "H3 key set, detached HEAD"
h57_run h3m "$h57/wt-h1" "mystery-model-9"
h57_refuses "H3 key set, an unmappable model"
rm -f "$HOME/.config/himmel/go-hmac.key"
h57_wt h3k; h57_run h3k "$h57/wt-h3k" claude-opus-5-5
h57_refuses "H3 key set, no signing key"
h57_sign
h57_key not-a-date
h57_run h3bd "$h57/wt-det" claude-opus-5-5
h57_refuses "H3b invalid key counts as set, detached HEAD"
h57_run h3bm "$h57/wt-h1" "mystery-model-9"
h57_refuses "H3b invalid key counts as set, an unmappable model"
rm -f "$HOME/.config/himmel/go-hmac.key"
h57_wt h3bk; h57_run h3bk "$h57/wt-h3bk" claude-opus-5-5
h57_refuses "H3b invalid key counts as set, no signing key"
h57_sign

h57_nokey
h57_warns() {
  local why="$1"
  check "57 $why: launches, exit 0" "$H57_RC" "0"
  contains "57 $why: the launch reached konsole" "$H57_REC" "--autocompact"
  check "57 $why: exactly one warning line" "$(printf '%s\n' "$H57_ERR" | grep -c 'could not stamp the author model')" "1"
}
h57_run h4d "$h57/wt-det" claude-opus-5-5
h57_warns "H4 key unset, detached HEAD"
h57_run h4m "$h57/wt-h1" "mystery-model-9"
h57_warns "H4 key unset, an unmappable model"
rm -f "$HOME/.config/himmel/go-hmac.key"
h57_wt h4k; h57_run h4k "$h57/wt-h4k" claude-opus-5-5
h57_warns "H4 key unset, no signing key"
h57_sign
h57_run h4n "$tmp/h57-no-such-dir" claude-opus-5-5
check "57 H4 key unset, a resume_cwd that is gone still launches" "$H57_RC" "0"

echo "---"
if [ "$fails" -eq 0 ]; then
  echo "PASS - test-headed-arm-worker-e.sh"
  exit 0
else
  echo "FAIL - test-headed-arm-worker-e.sh ($fails failure(s))"
  exit 1
fi
