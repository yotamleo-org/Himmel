#!/usr/bin/env bash
# launch-guard-ok-file: folder checked by launch-guard-check.sh in headed-arm-worker.sh
# scripts/handover/chief-kit/headed-arm-worker.sh - versioned WORKER launcher
# A thin wrapper around scripts/handover/headed-arm.sh that
# pins every worker arm to the standard --autocompact 200000 ceiling (a native-lane
# Sonnet 5.5 or Opus 5 launch on a profile with sonnetAutocompact or
# opusAutocompact pins that profile's own ceiling instead) - the window
# itself measures 1M regardless (docs/internals/lane-calibration.md "What a
# plain launch reports") - and adds the worker-only env the chief lane does not
# need.
#
# WHY: workers were
# ALREADY on the standard window today - the mechanism is the
# model-id suffix (`<model>[1m]` + `--autocompact auto` = 1M; no suffix =
# standard - see docs/internals/lane-calibration.md "Context mode" and
# headed-arm.sh's own --context handling, which this wrapper reuses rather
# than forking). What was missing was a fail-closed PIN: the resolved worker argv
# must carry the cost-driving `--autocompact` (200000, or the profile's Sonnet 5.5
# or Opus 5 ceiling), not merely lack a [1m] model suffix. WORKER_SESSION_CONTEXT=1m therefore refuses with an actionable exit 2.
# The raw model string is still headed-arm.sh's concern: a caller handing this
# wrapper an already-[1m]-suffixed model gets it forwarded unchanged, and
# headed-arm.sh strips it under standard mode (test-headed-arm-worker.sh asserts
# this end-to-end).
#
# Folds the two prior ad-hoc kit-local copies (headed-arm-worker.sh,
# headed-arm-worker-cwd.sh - identical except an WORKER_SESSION_REPO override) into ONE
# versioned script: WORKER_SESSION_REPO now maps onto headed-arm.sh's own
# HEADED_ARM_REPO seam instead of a second, parallel repo-root variable.
#
# Usage: headed-arm-worker.sh [--dry-run] [--fleet <manifest>] <session-name> <handover-doc> \
#                           <signal-file> <deadline-epoch> <log> [model]
# Run detached, stderr kept in a file beside the log:
#   setsid nohup bash headed-arm-worker.sh --fleet <manifest> ... <log> <model> >>"<log>.launcher.out" 2>&1 &
# A real launch first appends `LAUNCH-START <session> epoch=<s>` to <log>. Exit 0 appends `LAUNCH-OK <session>
# <outcome>`; every non-zero exit, the seam guard's exit 96 included, appends one `LAUNCH-REFUSED <session> <reason>`
# line there and in the owning chief's console inbox (--chief, else HIMMEL_CONSOLE_NAME) when that inbox exists.
# chief-kit/launch-confirm.sh --since <epoch> reads the lines after that attempt's LAUNCH-START to confirm it started.
# Once a launch passes its checks the launcher writes <signal-file> itself, so the chief never touches it; a launch that
# cannot write it is refused (`cannot write the start signal`, exit 2).
#
# --dry-run: prints the argv this would hand to headed-arm.sh (name, doc,
# signal, deadline, log, model, resolved context) plus the worker env this
# wrapper adds, and exits 0 without touching the signal/deadline wait loop,
# the claim lock, or konsole. It runs, read only, the fleet admission a real launch makes
# before it claims a slot (the manifest reference, a paused fleet, a family that already owns
# the worker or ticket), so those refusals exit 10 under --dry-run too. The test seam - but not the ONLY proof: the
# suite also drives the real (non-dry) path with KONSOLE_CMD/PGREP_CMD stubs
# (the same seams headed-arm.sh's own suite uses) to confirm the launched
# argv matches what --dry-run predicted.
#
# --ignore-denials: launch a worker even though it has an un-acked
# SHIP-STEP / PAUSE-RISK classifier-denial page on record. WITHOUT it the launch
# is refused, exit 14, with a message naming `ack-denial.sh <worker>` (the normal
# fix: review why the worker was parked, then ack it). The check keys on the
# session name and on the worktree slug in the handover doc's resume_cwd, reads
# only the page/ack records under ${HIMMEL_DENIAL_ACK_DIR:-~/.himmel/state/
# denial-acks} (never the denial log), and fails open: no record, an acked one,
# a REPEAT, or an unreadable record launches. Exit 14 joins 2 usage, 10 fleet
# cap, 11 bank exhausted, 12 macOS whitespace. Exit 18: the session folder (WORKER_SESSION_REPO, else
# HEADED_ARM_REPO, else this checkout, after the resume_cwd fold) does not load the himmel guard hooks;
# UNGUARDED_LAUNCH_OK=1 in the launching shell launches it anyway with one WARN.
#
# --headless (or WORKER_SESSION_HEADLESS=1 in the launching shell, the flag
# wins): the same launch with no konsole - the worker runs as a Claude Code
# background session (headed-arm.sh adds --bg), and its env goes into the
# per-worker settings file because the session inherits the claude daemon's env,
# not ours. Needs a profile; native lane only. End a headless leg: `kill <pid>`
# (the pid= in the log's `headless=1` line, or `claude agents --json`), then
# `claude rm <short-id>`. Where -p vs --bg fits which job: docs/internals/headless-modes.md.
# A headless worker cannot pass seams to chokepoints: the seam
# guard ignores the per-worker settings file and refuses (exit 96) whenever a
# seam differs from the claude daemon's env, so merge-on-green.sh and go.sh
# refuse there. Use a headed worker for anything that ships.
#
# Platform guard: POSIX bash 3.2+, same as headed-arm.sh
# itself (konsole is Linux/KDE-only).
#
# Seams: HEADED_ARM_WORKER_TARGET overrides the headed-arm.sh path this wrapper
# execs (default: ../headed-arm.sh next to this script) so a suite can point
# it at a fixture without touching PATH. HEADED_ARM_WORKER_PREFLIGHT overrides
# the scripts/lib/usage-preflight.sh path the fleet-size cap below calls
# (default: ../../lib/usage-preflight.sh next to this script), same reason.
# HEADED_ARM_UNAME overrides the platform worker_propagate_env's whitespace
# refusal branches on (default: real `uname -s`) - the same seam name and
# idiom headed-arm.sh itself defines and its own suite already overrides
# with HEADED_ARM_UNAME=Linux/Darwin; resolved again HERE because this
# wrapper is a separate process that must settle that decision before it
# ever execs into headed-arm.sh.
#
# --brake-off: lift the hourly spending brake for this one launch, the bypass daemon's go-code route
# (docs/internals/bypass-launch-route.md). Only its bank preflight calls run with CADENCE_USAGE_BURST_CAP=off
# (fleet_brake_lift_env in scripts/lib/fleet-launch.sh); the worker never inherits it. Refused with exit 2 unless the
# launch is headed, native-lane, --profile worker-impl, with no --judge, --consult or --relay, and the launching
# environment (/proc/$$/environ, read by the seam guard's _csg_has_marker) is readable and carries no Claude Code marker.
#
# Exit 96: the seam guard refused - this launcher's own guard, or the bank preflight's (a preflight exit 96 refuses
# the launch; BANK-STALE and BANK-UNKNOWN still fall through).
#
# Exit 10: the fleet-size cap refused the launch - see the
# preflight call below - or managed fleet control refused it: fleet-launch.sh
# cannot be loaded, fleet_launch_prepare refused (the fleet-paused refusal
# note; under --dry-run, fleet_runtime.py admit refused the same way), or the
# managed hand-off to headed-arm.sh refused. Exit 11: the $LANE bank is
# exhausted (SKIPPED-BANK) - same preflight call, distinct refusal reason.
# Exit 12: on macOS, worker_propagate_env refused a worker-process
# env value that contains whitespace other than a space - neither
# HEADED_ARM_LAUNCHER_ENV's whitespace-split token list nor its
# newline-separated HEADED_ARM_LAUNCHER_ENV_LINES can carry it, and macOS has no
# other channel for it (a plain export never reaches an `open -a` worker there).
# A value whose only whitespace is spaces rides HEADED_ARM_LAUNCHER_ENV_LINES.
# On any other platform, plain-export inheritance already carries such a
# value, so worker_propagate_env leaves it there instead of refusing - see its
# own doc comment below. All three exit codes are distinct from
# headed-arm.sh's own exit codes (0-9 and 13), since this wrapper never
# reaches headed-arm.sh in any of these cases.
#
# --lane: native (default), claudex,
# openrouter or deepseek (see lane_registry below; glm refuses).
# OpenRouter uses HEADED_ARM_WORKER_OPENROUTER_BIN (default ../../claude-openrouter),
# the same recorder/profile shim, a pinned Sonnet 5.5 slug and WORKER_SESSION_LANE=openrouter.
# Its backend credit floor replaces subscription-bank admission, not fleet admission.
# --lane claudex (or
# WORKER_SESSION_LANE=claudex in the launching shell - the flag wins if both are
# given) routes the worker through scripts/claude-codex on the codex weekly
# bank instead of the Claude subscription bank: it routes headed-arm.sh's
# HEADED_ARM_LAUNCHER through the preface shim to the claudex binary (seam:
# HEADED_ARM_WORKER_CLAUDEX_BIN, default ../../claude-codex), turns on the `script`
# tty recorder (HEADED_ARM_RECORDER=1 - load-bearing: konsole -e output is
# otherwise lost and a silent claudex death is undiagnosable), and exports
# CLAUDEX_LANE_OK=1 + CLAUDE_CODE_EFFORT_LEVEL=${CLAUDE_CODE_EFFORT_LEVEL:-${WORKER_SESSION_EFFORT:-xhigh}}
# (an explicit value wins, then WORKER_SESSION_EFFORT, then decision 223's gpt-6.1-sol default) into the
# launched process via HEADED_ARM_LAUNCHER_ENV. An empty/omitted MODEL
# defaults to gpt-6.1-sol for this lane (native's own --judge default,
# claude-opus-5-5, is a Claude tier and would defeat the point of
# switching lanes). Context stays this wrapper's standard pin:
# --autocompact 200000 is the worker's ceiling; scripts/claude-codex's
# own CLAUDE_CODE_AUTO_COMPACT_WINDOW=272000 default never applies because
# `exec claude "$@"` forwards the CLI flag, which wins. An unknown lane
# name is a usage error (exit 2), not a silent fallback to native.
#
# --profile: applies a named plugin profile
# from scripts/lanes/plugin-profiles.json to the launched worker, plus the worker
# preface (docs/handover/worker-preface.md) and the lean-SessionStart switch. Also
# settable as WORKER_SESSION_PROFILE in the launching shell; the flag wins if both are
# given, same precedence as --lane. A launch that supplies NO profile (no
# --profile, no WORKER_SESSION_PROFILE, and neither --relay nor --judge, which force one)
# is REFUSED with exit 2 unless --no-profile is passed: an
# unprofiled worker silently runs without the standing preface and without the
# lean plugin set, its launch log indistinguishable from a profiled one, and
# it cannot know what it was not given. --no-profile is the explicit opt-out
# for a brief that carries the preface pasted in itself; it conflicts (exit 2)
# with any resolved profile (--profile, WORKER_SESSION_PROFILE, --relay, --judge) rather
# than silently dropping one, and the real launch records it in the launch
# log. Under --no-profile NOTHING else changes: no settings file is written,
# no env is exported, and the argv handed to headed-arm.sh is byte-identical
# to what it was before --profile existed (a suite case pins exactly that).
# Given a profile, three things happen:
#   1. plugin-profiles.mjs resolves the name to an enabledPlugins map, written
#      as a settings JSON next to the launch log (the per-uid chief work dir
#      the chief already owns), and HEADED_ARM_LAUNCHER is pointed at
#      scripts/lanes/worker-claude-launcher.sh, which PREPENDS `--settings <that
#      file>` to headed-arm.sh's fixed argv. headed-arm.sh itself is untouched.
#   2. The same shim prepends `--append-system-prompt-file <worker-preface>`, so
#      the invariant worker rules ride the system prompt instead of being retyped
#      into every brief. This worker-preface is a per-worker concatenation of
#      docs/handover/worker-preface.md, exactly one channel block (native,
#      claudex or openrouter) and the launch line, written next to the launch
#      log at real-launch time. On the native lane the
#      brief's own contract (the brief up to but excluding its `## Results`
#      tail, or the whole file if it has none) does NOT ride this preface -
#      measured, riding it re-pays the contract on EVERY API call
#      (contract x calls), 25-30x costlier over a typical worker than
#      re-injecting it only after a compaction (contract x (compactions+1)).
#      Instead it is written to its own per-worker <name>.worker-contract.md, and a
#      SessionStart hook with `"matcher": "compact"` is added to the
#      generated settings beside the launch log to read it back in whenever a
#      compaction fires - the `load <brief> and continue` first turn is the
#      only thing still compactable, and this hook re-supplies the contract
#      the moment it would otherwise be lost.
#   3. HIMMEL_LEAN_WORKER_SESSION=1 is exported, which silences the three advisory
#      SessionStart hooks (where-are-we, qmd staleness, graphify freshness) a
#      worker never acts on. inject-initiative.sh deliberately still speaks.
#   4. When the profile declares an mcpServers allowlist,
#      plugin-profiles.mjs's definitions are written as a second JSON next to
#      the settings file. Readiness writes both inside its private attempt directory.
#      The shim additionally prepends `--mcp-config
#      <that file> --strict-mcp-config` — stripping every MCP server NOT
#      named there, including the user-level ones (graphify, obsidian-vault,
#      context7 in ~/.claude.json) that were the bulk of the un-measured
#      first-turn floor and that a plugin profile alone cannot touch. A
#      profile with no mcpServers field changes nothing here (no file, no
#      flags); an unresolvable name refuses (exit 2) rather than launching
#      without it.
# WHY the worker profiles are thin: the measured floor is schema-shaped, not
# roster-shaped (~40k of a 74.3k first-turn floor is tool + MCP schemas), so a
# "profile by skill set" would resolve to the same manifest. worker-eval and
# worker-docs exist to carry a different context setting, not a different roster
# (the one difference: worker-docs keeps lean-skills on the native lane, where the
# others drop it): a profile's sonnetAutocompact / sonnetContextGuard apply to the
# native lane on a claude-sonnet-5 model only. A profile's opusAutocompact /
# opusContextGuard apply the same way to the native lane on a claude-opus-5 model only.
# See the _comment in plugin-profiles.json.
# --profile composes with --lane claudex: the shim prepends
# profile flags, then execs scripts/claude-codex via WORKER_SESSION_CLAUDE_BIN. The
# backend and its guarded argument screen remain in the launch path.
# Seams: HEADED_ARM_WORKER_PROFILES overrides the plugin-profiles.mjs resolver
# path, HEADED_ARM_WORKER_PREFACE the preface file, HEADED_ARM_WORKER_SHIM the
# launcher shim - all script-relative by default, all so the suite can drive
# the real code against fixtures.
#
# --relay: launches the Sonnet relay half of a split chief.
# Forces --profile chief-relay (a real --profile conflicts, exit 2); an
# empty MODEL defaults to claude-sonnet-5-5 and WORKER_SESSION_EFFORT defaults low, both
# only under this flag. Exports HIMMEL_CONSOLE_RELAY=1, the marker
# inbox-send.sh's Guard C already refuses --token under and the Task 26
# write-deny hook will key writes off - a distinct signal from the profile.
#
# --judge: launches a judge
# session through this SAME launcher rather than a separate mechanism. Forces
# --profile console-judge (a real --profile conflicts, exit 2, same shape as
# --relay above); an empty MODEL defaults to claude-opus-5-5 at medium effort
# (high when the doc carries an Effort exception line of high or xhigh),
# but only on the native lane. HIMMEL_CONSOLE_LEG=1 is
# already exported for every worker, so Guard E (go.sh refuses under it,
# merge-on-green.sh demands a chief GO) already covers a judge. A judge
# also gets HIMMEL_CONSOLE_JUDGE=1, the marker the plugin
# hook guard-judge-writes.sh keys its write-deny on. What DOES differ from a
# plain leg: no IMPL_GUARD_OK/INLINE_IMPL_OK (a judge does not implement),
# a raised HIMMEL_READ_CLAMP_LINES (independent reading is the job), and the
# judge preface instead of the worker preface.
#
# WORKER_SESSION_SUPPRESS_CR_TRIGGER: set in the launching shell to
# suppress the CodeRabbit auto-trigger for this one worker - see the
# WORKER_SESSION_REPO-style fold below for the mechanism. CodeRabbit is best effort
# the knob exists so a chief can skip the review on a PR
# that will never get one (machine-generated class), never to ration or
# sequence it. Opt-out, default ON: unset changes nothing.
#
# WORKER_SESSION_API_LANE=on: set in the launching shell to give this worker HIMMEL_API_LANE=on
# and HIMMEL_API_ACCOUNT=auto, so the PR critic runs on API credit. Opt-in,
# default OFF: unset changes nothing. WORKER_SESSION_API_ACCOUNT=<A, B, C, D or auto>
# (with the seam on) names the account instead of auto.
set -u
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_LAUNCH_REFUSAL_SKIP=0 _LAUNCH_REFUSAL_FWD=0 _LAUNCH_REFUSAL_CAUSE='' _LAUNCH_REFUSAL_LINE=''
_LAUNCH_ATTEMPT_ID='' _LAUNCH_OUTCOME='' _LAUNCH_OUTCOME_FILE=''
for _lr_a in "$@"; do [ "$_lr_a" != --dry-run ] || _LAUNCH_REFUSAL_SKIP=1; done
unset _lr_a
_LR_NAME='' _LR_LOG='' _LR_CHIEF="${HIMMEL_CONSOLE_NAME:-}"
_lr_scan() {
    local n=0
    while [ "$#" -gt 0 ]; do
        if [ "$n" -eq 0 ]; then
            case "$1" in
                --chief) _LR_CHIEF="${2:-}"; shift; [ "$#" -eq 0 ] || shift; continue ;;
                --fleet|--lane|--profile|--rm-release|--context-guard) shift; [ "$#" -eq 0 ] || shift; continue ;;
                --*) shift; continue ;;
            esac
        fi
        n=$((n + 1))
        [ "$n" -ne 1 ] || _LR_NAME="$1"
        [ "$n" -ne 5 ] || _LR_LOG="$1"
        shift
    done
}
_lr_scan "$@"
if [ "$_LAUNCH_REFUSAL_SKIP" -ne 1 ] && [ -n "$_LR_LOG" ]; then
    printf '%s LAUNCH-START %s epoch=%s\n' "$(date +%F_%T)" "${_LR_NAME:-<unnamed>}" "$(date +%s)" >> "$_LR_LOG"
fi 2>/dev/null
# shellcheck disable=SC2329  # called from _launch_refusal_exit, which only the EXIT trap invokes
_launch_refused_notify() {
    local name="$_LR_NAME" log="$_LR_LOG" chief="$_LR_CHIEF" reason root inbox guard_rc=0
    [ -n "$name" ] || name='<unnamed>'
    reason="$_LAUNCH_REFUSAL_LINE"
    [ -n "$reason" ] || reason="${_LAUNCH_REFUSAL_CAUSE:-refused} (exit $1, full refusal on the launcher stderr)"
    reason="$(printf '%s' "$reason" | tr '\n' ' ' | LC_ALL=C tr -d '\000-\037')"
    [ -z "$log" ] || printf '%s LAUNCH-REFUSED %s %s\n' "$(date +%F_%T)" "$name" "$reason" >> "$log"
    case "$chief" in ''|.|..|*[!A-Za-z0-9._-]*) return 0 ;; esac
    [ "${HIMMEL_TEST_FIXTURE:-}" != 1 ] || [ -n "${BRIDGE_ROOT:-}" ] || return 0
    root="${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}"
    bash "$_csg_dir/../../lib/test-run-guard" check --quiet launch-refused-route "$root" || guard_rc=$?
    [ "$guard_rc" != 77 ] || return 0
    # shellcheck source=scripts/lib/merge-block-alert.sh
    . "$_csg_dir/../../lib/merge-block-alert.sh" || return 0
    inbox="$(_mba_chief_inbox_path "$root" "$chief")" || return 0
    _mba_append_if_exists "$inbox" "- $(date +%H:%M) LAUNCH-REFUSED $name $reason${log:+ (log $log)}"
    return 0
}
_launch_refusal_note() { _LAUNCH_REFUSAL_CAUSE="$1"; _LAUNCH_REFUSAL_LINE="${2:-}"; return 0; }
# shellcheck disable=SC2329  # invoked by the EXIT trap below, which the full handler replaces once the seam guard passes
_lr_guard_exit() {
    local rc=$?
    [ "$rc" -ne 0 ] && [ "$_LAUNCH_REFUSAL_SKIP" -ne 1 ] || return 0
    [ -n "$_LAUNCH_REFUSAL_LINE" ] || _launch_refusal_note seam-guard "the chokepoint seam guard refused this launch environment"
    _launch_refused_notify "$rc"
}
trap '_lr_guard_exit 2>/dev/null' EXIT
_csg_lib="$_csg_dir/../../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "headed-arm-worker.sh: cannot load $_csg_lib - refusing" >&2
    _launch_refusal_note seam-guard "cannot load $_csg_lib"
    exit 96
fi
chokepoint_seam_guard scripts/handover/chief-kit/headed-arm-worker.sh || exit 96

# shellcheck disable=SC2329  # called from _launch_refusal_exit, which only the EXIT trap invokes
_lr_json() {
    local s="${2%%$'\n'*}"
    [ -n "$s" ] || { printf null; return 0; }
    s="$(printf '%s' "$s" | LC_ALL=C tr -c '[:print:]' '?')" || return 1
    s="$(printf '%s' "${s:0:$1}" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')" || return 1
    printf '"%s"' "$s"
}
# shellcheck disable=SC2329  # called by the EXIT trap and the attempt start
_lr_phase() {
    case "$1" in
        brief-lint|chief-mismatch|denial-unacked|handover-root|stamp-failed|unguarded-checkout|worktree-missing) echo brief-validation ;;
        bank-exhausted|fleet-admission|fleet-cap|fleet-duplicate|fleet-paused|seam-guard) echo usage-preflight ;;
        bus-register|bus-name-too-long) echo bus-registration ;;
        headed-arm|dedup-indeterminate|konsole-up-claude-unseen|signal|start-signal) echo handoff ;;
        manifest) echo manifest ;;
        *) echo unknown ;;
    esac
}
# shellcheck disable=SC2329  # called by the EXIT trap and the attempt start
_lr_row() {
    local ts host name line aid cause phase row
    ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)" || return 0
    [ -n "$ts" ] || return 0
    host="$(_lr_json 64 "${HOSTNAME:-}")" || return 0
    name="$(_lr_json 128 "${NAME:-}")" || return 0
    line="$(_lr_json 200 "$_LAUNCH_REFUSAL_LINE")" || return 0
    aid="$(_lr_json 80 "$_LAUNCH_ATTEMPT_ID")" || return 0
    cause="${_LAUNCH_REFUSAL_CAUSE:-other}"
    if [ "$1" = attempt-started ]; then phase=unknown; line=null; else phase="$(_lr_phase "$cause")"; fi
    row="{\"v\":2,\"ts\":\"$ts\",\"host\":$host,\"source\":\"headed-arm-worker\",\"kind\":\"launch-attempt\",\"name\":$name,\"attempt_id\":$aid,\"phase\":\"$phase\",\"outcome\":\"$1\",\"cause\":\"$cause\",\"rc\":$2,\"line\":$line}"
    { mkdir -p "$HOME/.himmel" && printf '%s\n' "$row" >> "$HOME/.himmel/launch-refusals.jsonl"; } 2>/dev/null
    return 0
}
_launch_attempt_start() {
    [ "${DRY_RUN:-0}" != 1 ] && [ "$_LAUNCH_REFUSAL_SKIP" -ne 1 ] && [ -n "${HOME:-}" ] || return 0
    _LAUNCH_ATTEMPT_ID="$(date -u +%Y%m%dT%H%M%SZ 2>/dev/null)-$$-${RANDOM}${RANDOM}"  # swallow-ok: a failed date leaves the pid and random parts, still one id per attempt
    _LAUNCH_REFUSAL_CAUSE=''
    return 0
}
# shellcheck disable=SC2329  # invoked by the EXIT trap
_launch_refusal_exit() {
    local rc=$?
    if [ "${DRY_RUN:-0}" != 1 ] && [ "$_LAUNCH_REFUSAL_SKIP" -ne 1 ]; then
        if [ "$rc" -ne 0 ]; then _launch_refused_notify "$rc"
        elif [ -n "${LOG:-$_LR_LOG}" ]; then
            printf '%s LAUNCH-OK %s %s\n' "$(date +%F_%T)" "${NAME:-${_LR_NAME:-<unnamed>}}" "${_LAUNCH_OUTCOME:-indeterminate}" >> "${LOG:-$_LR_LOG}"
        fi
    fi
    [ "${READINESS_PRE_HANDOFF:-0}" -ne 1 ] || _readiness_release
    [ -z "$_LAUNCH_OUTCOME_FILE" ] || rm -f "$_LAUNCH_OUTCOME_FILE" 2>/dev/null
    [ "${DRY_RUN:-0}" != 1 ] && [ "$_LAUNCH_REFUSAL_SKIP" -ne 1 ] && [ -n "${HOME:-}" ] || return 0
    local outcome="$_LAUNCH_OUTCOME"
    if [ -z "$outcome" ]; then
        [ "$rc" -ne 0 ] || [ -n "$_LAUNCH_ATTEMPT_ID" ] || return 0
        if [ "$rc" -ne 0 ]; then outcome=refused; else outcome=indeterminate; fi
    fi
    if [ "${FLEET_LAUNCH_MANAGED:-false}" = true ]; then
        local settled
        case "$outcome" in
            launched) fleet_launch_outcome launched || outcome=indeterminate ;;
            *)
                if settled=$(fleet_launch_op finish); then
                    case "$(printf '%s\n' "$settled" | jq -r .phase)" in
                        refused)
                            outcome=refused
                            if [ "$(printf '%s\n' "$settled" | jq -r .cause)" = fleet-paused ]; then _launch_refusal_note fleet-paused; fi ;;
                        launched) [ "$outcome" != refused ] || outcome=indeterminate ;;
                        *) outcome=indeterminate ;;
                    esac
                else outcome=indeterminate
                fi ;;
        esac
        if [ "$outcome" = refused ]; then
            fleet_launch_release || echo 'headed-arm-worker: reservation remains protected' >&2
        fi
    fi
    _lr_row "$outcome" "$rc"
    return 0
}
trap '_launch_refusal_exit 2>/dev/null' EXIT

HEADED_ARM_UNAME="${HEADED_ARM_UNAME:-$(uname -s 2>/dev/null)}"
export HEADED_ARM_UNAME

usage() {
    echo "usage: headed-arm-worker.sh [--dry-run] [--headless] [--code-mode] [--brake-off] [--fleet <manifest>] [--ignore-denials] [--no-prior-art-check] [--lane native|claudex|openrouter|deepseek] (--profile <name[,name...]> | --no-profile) [--relay] [--judge] [--consult] [--rm-release <R>] [--chief <name>] [--rewrite-chief] [--context-guard compact|handoff|none] <session-name> <handover-doc> <signal-file> <deadline-epoch> <log> [model]" >&2
    echo "  --rewrite-chief: a brief that names another chief than --chief / HIMMEL_CONSOLE_NAME is refused; with this flag an unrun brief's chief name and RETASK nonce are rewritten in place to the launching chief instead" >&2
    echo "  --code-mode: opt this one worker into Claude Code's experimental Code Mode (CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1 for its claude only); a plain native --profile worker only, and it runs without Remote Control, which Code Mode cannot share a session with" >&2
    echo "  --context-guard: the worker context guard (default none = off, except a Sonnet launch on a profile that sets one: worker-impl hands off, worker-eval compacts); see docs/internals/worker-context-guard.md" >&2
    echo "  --brake-off: the go-code lift of the hourly spending brake for this one launch, from the bypass queue; a headed, native-lane --profile worker-impl launch from an environment with no Claude Code marker only" >&2
}

_worker_line_has() {
    case $'\n'"${HEADED_ARM_LAUNCHER_ENV_LINES:-}"$'\n' in
        *$'\n'"$1="*) return 0 ;;
    esac
    return 1
}

_worker_propagate_one() {
    _worker_prop_name="$1"
    _worker_prop_value="$2"
    case "$_worker_prop_value" in
        *[[:space:]]*)
            if [ "$HEADED_ARM_UNAME" = "Darwin" ]; then
                _worker_prop_nospace="${_worker_prop_value// /}"
                case "$_worker_prop_nospace" in
                    *[[:space:]]*)
                        echo "headed-arm-worker: refusing to propagate $_worker_prop_name: value contains whitespace other than a space, which no launcher env channel can carry" >&2
                        exit 12
                        ;;
                esac
                export "$_worker_prop_name=$_worker_prop_value"
                set -f
                for _worker_prop_tok in ${HEADED_ARM_LAUNCHER_ENV:-}; do
                    case "$_worker_prop_tok" in
                        "$_worker_prop_name="*)
                            set +f
                            unset -v _worker_prop_name _worker_prop_value _worker_prop_nospace _worker_prop_tok
                            return
                            ;;
                    esac
                done
                set +f
                if _worker_line_has "$_worker_prop_name"; then
                    unset -v _worker_prop_name _worker_prop_value _worker_prop_nospace _worker_prop_tok
                    return
                fi
                HEADED_ARM_LAUNCHER_ENV_LINES="${HEADED_ARM_LAUNCHER_ENV_LINES:+$HEADED_ARM_LAUNCHER_ENV_LINES
}$_worker_prop_name=$_worker_prop_value"
                export HEADED_ARM_LAUNCHER_ENV_LINES
                unset -v _worker_prop_name _worker_prop_value _worker_prop_nospace _worker_prop_tok
                return
            fi
            echo "headed-arm-worker: $_worker_prop_name value contains whitespace - leaving it to plain-export inheritance instead of HEADED_ARM_LAUNCHER_ENV (whose token list cannot carry it); harmless on $HEADED_ARM_UNAME, which inherits this process's environment directly" >&2
            export "$_worker_prop_name=$_worker_prop_value"
            unset -v _worker_prop_name _worker_prop_value
            return
            ;;
    esac
    export "$_worker_prop_name=$_worker_prop_value"
    set -f
    for _worker_prop_tok in ${HEADED_ARM_LAUNCHER_ENV:-}; do
        case "$_worker_prop_tok" in
            "$_worker_prop_name="*)
                set +f
                unset -v _worker_prop_name _worker_prop_value _worker_prop_tok
                return
                ;;
        esac
    done
    set +f
    if _worker_line_has "$_worker_prop_name"; then
        unset -v _worker_prop_name _worker_prop_value _worker_prop_tok
        return
    fi
    HEADED_ARM_LAUNCHER_ENV="${HEADED_ARM_LAUNCHER_ENV:+$HEADED_ARM_LAUNCHER_ENV }$_worker_prop_name=$_worker_prop_value"
    export HEADED_ARM_LAUNCHER_ENV
    unset -v _worker_prop_name _worker_prop_value _worker_prop_tok
}

worker_propagate_env() {
    _worker_propagate_one "$1" "$2"
}

worker_env_drop_token() {
    _worker_drop_one "$1"
}

_worker_drop_one() {
    _worker_drop_kept=""
    set -f
    for _worker_drop_tok in ${HEADED_ARM_LAUNCHER_ENV:-}; do
        case "$_worker_drop_tok" in
            "$1="*) ;;
            *) _worker_drop_kept="${_worker_drop_kept:+$_worker_drop_kept }$_worker_drop_tok" ;;
        esac
    done
    set +f
    [ -n "${HEADED_ARM_LAUNCHER_ENV:-}" ] && HEADED_ARM_LAUNCHER_ENV="$_worker_drop_kept"
    unset -v _worker_drop_kept _worker_drop_tok
}

worker_env_drop_prefix() {
    _worker_drop_kept=""
    set -f
    for _worker_drop_tok in ${HEADED_ARM_LAUNCHER_ENV:-}; do
        case "$_worker_drop_tok" in
            "$1"*=*) ;;
            *) _worker_drop_kept="${_worker_drop_kept:+$_worker_drop_kept }$_worker_drop_tok" ;;
        esac
    done
    set +f
    [ -n "${HEADED_ARM_LAUNCHER_ENV:-}" ] && HEADED_ARM_LAUNCHER_ENV="$_worker_drop_kept"
    unset -v _worker_drop_kept _worker_drop_tok
}

DRY_RUN=0
RELAY=0
REWRITE_CHIEF=0
JUDGE=0
CONSULT=0
RM=0
RM_RELEASE=""
READONLY_ROLE=0
NO_PROFILE=0
IGNORE_DENIALS=0
NO_PRIOR_ART_CHECK=0
CODE_MODE=0
HEADLESS=0
[ "${WORKER_SESSION_HEADLESS:-}" = "1" ] && HEADLESS=1
LANE="${WORKER_SESSION_LANE:-native}"
: "${WORKER_SESSION_EFFORT:=}"
PROFILE="${WORKER_SESSION_PROFILE:-}"
CHIEF_FLAG=""
CONTEXT_GUARD="${HIMMEL_WORKER_SESSION_CONTEXT_MODE:-}"
FLEET_MANIFEST=""
BRAKE_OFF=0
unset HEADED_ARM_BRAKE_OFF
worker_env_drop_token HEADED_ARM_BRAKE_OFF
while :; do
    case "${1:-}" in
        --dry-run) DRY_RUN=1; shift ;;
        --brake-off) BRAKE_OFF=1; shift ;;
        --relay) RELAY=1; shift ;;
        --rewrite-chief) REWRITE_CHIEF=1; shift ;;
        --judge) JUDGE=1; shift ;;
        --consult) CONSULT=1; shift ;;
        --ignore-denials) IGNORE_DENIALS=1; shift ;;
        --no-profile) NO_PROFILE=1; shift ;;
        --no-prior-art-check) NO_PRIOR_ART_CHECK=1; shift ;;
        --headless) HEADLESS=1; shift ;;
        --code-mode) CODE_MODE=1; shift ;;
        --fleet)
            if [ "$#" -lt 2 ] || [ -z "${2:-}" ]; then usage; exit 2; fi
            FLEET_MANIFEST="$2"; shift 2 ;;
        --lane)
            if [ "$#" -lt 2 ]; then
                usage
                echo "headed-arm-worker: --lane requires a value (native, claudex, openrouter or deepseek)" >&2
                exit 2
            fi
            LANE="$2"; shift 2 ;;
        --profile)
            if [ "$#" -lt 2 ]; then
                usage
                echo "headed-arm-worker: --profile requires a value (a profile name from scripts/lanes/plugin-profiles.json; run \`node scripts/lanes/plugin-profiles.mjs --list\`)" >&2
                exit 2
            fi
            PROFILE="$2"; shift 2 ;;
        --chief)
            if [ "$#" -lt 2 ]; then
                usage
                echo "headed-arm-worker: --chief requires a value (the owning chief's session name)" >&2
                exit 2
            fi
            CHIEF_FLAG="$2"; shift 2 ;;
        --console)
            usage
            echo "headed-arm-worker: --console was renamed to --chief" >&2
            exit 2 ;;
        --rm-release)
            if [ "$#" -lt 2 ]; then
                usage
                echo "headed-arm-worker: --rm-release requires a value (the release the manager is bound to, e.g. v1.1.3)" >&2
                exit 2
            fi
            RM_RELEASE="$2"; shift 2 ;;
        --context-guard)
            if [ "$#" -lt 2 ]; then
                usage
                echo "headed-arm-worker: --context-guard requires a value (compact, handoff or none)" >&2
                exit 2
            fi
            CONTEXT_GUARD="$2"; shift 2 ;;
        *) break ;;
    esac
done

if [ "$BRAKE_OFF" -eq 1 ]; then
    _bo_why=''
    if [ "$JUDGE" -ne 0 ]; then _bo_why='--judge'
    elif [ "$CONSULT" -ne 0 ]; then _bo_why='--consult'
    elif [ "$RELAY" -ne 0 ]; then _bo_why='--relay'
    elif [ "$HEADLESS" -ne 0 ]; then _bo_why='--headless'
    elif [ "$LANE" != native ]; then _bo_why="the lane is $LANE, not native"
    elif [ "$NO_PROFILE" -ne 0 ] || [ "$PROFILE" != worker-impl ]; then _bo_why="the profile is ${PROFILE:-<none>}, not worker-impl"
    elif [ ! -r "/proc/$$/environ" ]; then _bo_why="cannot read /proc/$$/environ"
    elif _csg_has_marker "/proc/$$/environ"; then _bo_why='the launching environment carries a Claude Code marker'
    fi
    if [ -n "$_bo_why" ]; then
        echo "headed-arm-worker: brake-off refused: $_bo_why (the hourly-brake lift is for the bypass queue's headed, native-lane --profile worker-impl launch only)" >&2
        _launch_refusal_note brake-off "brake-off refused: $_bo_why"
        exit 2
    fi
    unset -v _bo_why
fi

if [ "$RELAY" -eq 1 ]; then
    if [ -n "$PROFILE" ] && [ "$PROFILE" != "chief-relay" ]; then
        usage
        echo "headed-arm-worker: --relay forces --profile chief-relay (got: $PROFILE)" >&2
        exit 2
    fi
    PROFILE="chief-relay"
fi

if [ "$JUDGE" -eq 1 ]; then
    if [ -n "$PROFILE" ] && [ "$PROFILE" != "console-judge" ]; then
        usage
        echo "headed-arm-worker: --judge forces --profile console-judge (got: $PROFILE)" >&2
        exit 2
    fi
    PROFILE="console-judge"
fi

if [ "$CONSULT" -eq 1 ]; then
    if [ "$JUDGE" -eq 1 ] || [ "$RELAY" -eq 1 ] || [ "$NO_PROFILE" -eq 1 ]; then
        usage
        echo "headed-arm-worker: --consult refuses --judge, --relay and --no-profile (a consult is its own role and needs the requested profile)" >&2
        exit 2
    fi
    if [ -z "$PROFILE" ]; then
        usage
        echo "headed-arm-worker: --consult refuses an empty profile: pass --profile <name[,name...]> (the plugin set to consult with)" >&2
        exit 2
    fi
    _consult_rest="$PROFILE,"
    while [ -n "$_consult_rest" ]; do
        _consult_m="${_consult_rest%%,*}"; _consult_rest="${_consult_rest#*,}"
        case "$_consult_m" in
            operator|bare|chief|chief-relay|console-judge|release-manager)
                usage
                echo "headed-arm-worker: --consult refuses profile \"$_consult_m\": non-additive or role profiles cannot back a consult (got: $PROFILE)" >&2
                exit 2
                ;;
        esac
    done
    if [ "$LANE" != "native" ]; then
        usage
        echo "headed-arm-worker: --consult refuses --lane $LANE: the read-only envelope is native-lane only (claudex settings-deny parity is unverified, so it fails closed)" >&2
        exit 2
    fi
    _consult_raw="${WORKER_SESSION_REPO:-${HEADED_ARM_REPO:-$(dirname "$0")/../../..}}"
    if ! _consult_repo="$(cd -P "$_consult_raw" 2>/dev/null && pwd -P)"; then
        usage
        echo "headed-arm-worker: --consult cannot resolve its repo ($_consult_raw): refusing" >&2
        exit 2
    fi
    case "$_consult_repo/" in
        */.claude/worktrees/*)
            usage
            echo "headed-arm-worker: --consult refuses a worker worktree cwd (effective repo $_consult_repo is under .claude/worktrees/): launch it from the chief's own checkout" >&2
            exit 2
            ;;
    esac
    if [ "$(uname -s)" = "Linux" ]; then
        if ! command -v "${CONSULT_BWRAP_BIN:-bwrap}" >/dev/null 2>&1 || ! command -v "${CONSULT_SOCAT_BIN:-socat}" >/dev/null 2>&1; then
            usage
            echo "headed-arm-worker: --consult needs bwrap (bubblewrap) AND socat on PATH for its Bash sandbox: install both, then relaunch" >&2
            exit 2
        fi
    fi
    CONSULT_REPO_CANON="$_consult_repo"
    unset -v _consult_raw _consult_repo
    if [ -n "${HEADED_ARM_WORKER_CLAUDE_BIN:-}" ]; then
        echo "headed-arm-worker: --consult refuses HEADED_ARM_WORKER_CLAUDE_BIN=$HEADED_ARM_WORKER_CLAUDE_BIN: a consult runs the PATH claude, which honours its --setting-sources confinement" >&2
        exit 2
    fi
    if [ -n "${HEADED_ARM_WORKER_SYSTEMD_RUN:-}" ]; then
        echo "headed-arm-worker: --consult refuses HEADED_ARM_WORKER_SYSTEMD_RUN=$HEADED_ARM_WORKER_SYSTEMD_RUN: a consult only runs the system /usr/bin/systemd-run" >&2
        exit 2
    fi
    _consult_kit="$(cd -P "$(dirname "$0")" && pwd -P)"
    for _consult_pair in "HEADED_ARM_WORKER_TARGET ../headed-arm.sh" "HEADED_ARM_WORKER_PROFILES ../../lanes/plugin-profiles.mjs"; do
        _consult_var="${_consult_pair%% *}"; _consult_rel="${_consult_pair#* }"
        _consult_val="${!_consult_var:-}"
        _consult_want="$(cd -P "$_consult_kit/$(dirname "$_consult_rel")" && pwd -P)/$(basename "$_consult_rel")"
        _consult_got="$_consult_want"
        [ -z "$_consult_val" ] || _consult_got="$(cd -P "$(dirname "$_consult_val")" 2>/dev/null && pwd -P)/$(basename "$_consult_val")"
        if [ "$_consult_got" != "$_consult_want" ]; then
            echo "headed-arm-worker: --consult refuses $_consult_var=$_consult_val: only $_consult_want is the in-repo file a consult may run" >&2
            exit 2
        fi
        printf -v "$_consult_var" '%s' "$_consult_want"
    done
    unset -v _consult_kit _consult_pair _consult_var _consult_rel _consult_val _consult_got _consult_want
    set -f
    for _consult_tok in ${HEADED_ARM_LAUNCHER_ENV:-}; do
        case "$_consult_tok" in
            PATH=*)
                set +f
                echo "headed-arm-worker: --consult refuses a PATH token in HEADED_ARM_LAUNCHER_ENV ($_consult_tok): a consult's claude comes from a pinned PATH, never the caller's" >&2
                exit 2
                ;;
            BASH_ENV=*|ENV=*|SHELLOPTS=*|BASHOPTS=*|PS4=*|CDPATH=*|GLOBIGNORE=*|BASH_FUNC_*)
                set +f
                echo "headed-arm-worker: --consult refuses a bash startup token in HEADED_ARM_LAUNCHER_ENV (${_consult_tok%%=*}): a consult's launcher runs on a clean bash" >&2
                exit 2
                ;;
            LD_PRELOAD=*|LD_LIBRARY_PATH=*|LD_AUDIT=*|NODE_OPTIONS=*)
                set +f
                echo "headed-arm-worker: --consult refuses a loader or node preload token in HEADED_ARM_LAUNCHER_ENV (${_consult_tok%%=*}): a consult's binaries load no caller code" >&2
                exit 2
                ;;
        esac
        case "${_consult_tok%%=*}" in
            "$_consult_tok"|''|[0123456789]*|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_]*)
                set +f
                echo "headed-arm-worker: --consult refuses a token that is not NAME=VALUE in HEADED_ARM_LAUNCHER_ENV ($_consult_tok): the launch site would run it as a command" >&2
                exit 2
                ;;
        esac
    done
    set +f
    unset -v _consult_tok
    unset -v HEADED_ARM_RECORDER
fi

[ "$JUDGE" -eq 1 ] || [ "$CONSULT" -eq 1 ] && READONLY_ROLE=1

if [ "$NO_PROFILE" -eq 1 ] && [ -n "$PROFILE" ]; then
    usage
    echo "headed-arm-worker: --no-profile conflicts with the profile requested via --profile, WORKER_SESSION_PROFILE, --relay or --judge (got: $PROFILE)" >&2
    exit 2
fi

lane_registry() {
    LANE_BIN_NAME=""; LANE_BIN_OVERRIDE=""; LANE_CHANNEL=sendmessage
    LANE_PREFACE=""; LANE_BANK_GATE="$1"; LANE_REFUSE=""
    case "$1" in
        native) ;;
        claudex)
            LANE_BIN_NAME=claude-codex; LANE_BIN_OVERRIDE="${HEADED_ARM_WORKER_CLAUDEX_BIN:-}"
            LANE_CHANNEL="file"; LANE_PREFACE=claudex ;;
        openrouter)
            LANE_BIN_NAME=claude-openrouter; LANE_BIN_OVERRIDE="${HEADED_ARM_WORKER_OPENROUTER_BIN:-}"
            LANE_CHANNEL="file"; LANE_PREFACE=openrouter ;;
        deepseek)
            LANE_BIN_NAME=claude-deepseek; LANE_BIN_OVERRIDE="${HEADED_ARM_WORKER_DEEPSEEK_BIN:-}"
            LANE_CHANNEL="file"; LANE_PREFACE=claudex; LANE_BANK_GATE=openrouter ;;
        glm) LANE_REFUSE="glm has no launcher contract yet" ;;
        *) return 1 ;;
    esac
}
if ! lane_registry "$LANE"; then
    usage
    echo "headed-arm-worker: unknown lane: $LANE (expected native, claudex, openrouter or deepseek)" >&2
    exit 2
fi
if [ -n "$LANE_REFUSE" ]; then
    usage
    echo "headed-arm-worker: --lane $LANE refused: $LANE_REFUSE" >&2
    exit 2
fi

if [ -n "$CHIEF_FLAG" ]; then
    case "$CHIEF_FLAG" in
        .|..)
            usage
            echo "headed-arm-worker: --chief: name must not be '.' or '..' (got: $CHIEF_FLAG)" >&2
            exit 2
            ;;
        *[!A-Za-z0-9._-]*)
            usage
            echo "headed-arm-worker: --chief: name must contain only letters, digits, '.', '_' or '-' (got: $CHIEF_FLAG)" >&2
            exit 2
            ;;
    esac
fi

if [ "$HEADLESS" -eq 1 ]; then
    if [ "$NO_PROFILE" -eq 1 ]; then
        usage
        echo "headed-arm-worker: --headless needs a profile (the worker's env rides in the profile's settings file); drop --no-profile" >&2
        exit 2
    fi
    if [ "$LANE" != "native" ]; then
        usage
        echo "headed-arm-worker: --headless supports the native lane only (got: $LANE)" >&2
        exit 2
    fi
    export HEADED_ARM_HEADLESS=1
else
    unset HEADED_ARM_HEADLESS
fi

if [ "$#" -lt 5 ]; then
    usage
    exit 2
fi

NAME="$1"; DOC="$2"; SIGNAL="$3"; DEADLINE="$4"; LOG="$5"; MODEL="${6:-}"
_LR_NAME="$NAME" _LR_LOG="$LOG"
_launch_attempt_start
if [ "$DRY_RUN" -ne 1 ]; then
    # shellcheck source=scripts/lib/fleet-launch.sh
    . "$_csg_dir/../../lib/fleet-launch.sh" || exit 10
    _fl_err="$(mktemp "${TMPDIR:-/tmp}/headed-arm-fleet.XXXXXX" 2>/dev/null)" || _fl_err=/dev/null  # swallow-ok: no temp file loses only the reason text, the refusal still exits 10
    _fl_rc=0 _fl_line=''
    FLEET_LAUNCH_WORKER_INTENT=1 fleet_launch_prepare "$DOC" "$NAME" "$FLEET_MANIFEST" "$_LAUNCH_ATTEMPT_ID" "$LANE" 2>"$_fl_err" || _fl_rc=$?
    if [ "$_fl_err" != /dev/null ]; then
        cat -- "$_fl_err" >&2
        _fl_line="$(sed -n 's/^fleet-runtime: //p' "$_fl_err" | tail -n 1)"
        rm -f -- "$_fl_err"
    fi
    if [ "$_fl_rc" -ne 0 ]; then
        _launch_refusal_note fleet-paused "$_fl_line"
        exit 10
    fi
    unset -v _fl_err _fl_rc _fl_line
else
    _fl_scope="$(FLEET_LAUNCH_WORKER_INTENT=1 python3 -I "$_csg_dir/../../lib/fleet_runtime.py" admit --doc "$DOC" --manifest "$FLEET_MANIFEST" --name "$NAME")" || exit 10
fi
if [ "$DRY_RUN" -ne 1 ]; then _lr_row attempt-started null; fi

if [ -z "$PROFILE" ] && [ "$NO_PROFILE" -eq 0 ] && [ -f "$DOC" ]; then
    # shellcheck disable=SC2016  # backticks in the sed regex are literal
    PROFILE="$(head -n 60 "$DOC" | sed -n -E 's/^[>* -]*profile:[[:space:]]*`?([A-Za-z0-9._,-]+)`?[[:space:]]*$/\1/p' | head -n 1)"  # read-sink-ok: DOC is the handover doc this launcher was asked to arm
fi

case ",$PROFILE," in
    *,release-manager,*)
        if [ "$PROFILE" != "release-manager" ]; then
            usage
            echo "headed-arm-worker: profile \"release-manager\" cannot be composed in a profile list (got: $PROFILE)" >&2
            exit 2
        fi
        RM=1
        ;;
esac
if [ "$RM" -eq 1 ]; then
    if [ "$LANE" != "native" ]; then
        usage
        echo "headed-arm-worker: --profile release-manager refuses --lane $LANE: the release manager is native-lane only" >&2
        exit 2
    fi
    case "$RM_RELEASE" in
        "" | . | .. | *[!A-Za-z0-9._-]*)
            usage
            echo "headed-arm-worker: --profile release-manager requires --rm-release <R> (letters, digits, '.', '_' or '-'; got: ${RM_RELEASE:-<none>})" >&2
            exit 2
            ;;
    esac
    READONLY_ROLE=1
elif [ -n "$RM_RELEASE" ]; then
    usage
    echo "headed-arm-worker: --rm-release is only for --profile release-manager (got profile: ${PROFILE:-<none>})" >&2
    exit 2
fi

if [ -z "$PROFILE" ] && [ "$NO_PROFILE" -eq 0 ]; then
    usage
    echo "headed-arm-worker: refusing an unprofiled launch: pass --profile <name> (or set WORKER_SESSION_PROFILE; names: \`node scripts/lanes/plugin-profiles.mjs --list\`) so the worker gets docs/handover/worker-preface.md and the lean plugin set. Pass --no-profile only when the brief itself carries the preface pasted in." >&2
    exit 2
fi

MAINT_ACTION="" MAINT_GRANTS="" MAINT_DECISION="" MAINT_PROFILE=""
_maint_dir="$(cd "$(dirname "$0")" && pwd)"
_maint_list="$_maint_dir/maintainer-actions.tsv"
# shellcheck source=scripts/lib/chief-context.sh
# shellcheck disable=SC1091
. "$_maint_dir/../../lib/chief-context.sh"
_maint_row() {
    [ -r "$_maint_list" ] || return 0
    awk -F'\t' -v c="$1" -v v="$2" '/^#/ || NF < 6 { next } $c == v { print; exit }' "$_maint_list"
}
_maint_holds_grants() {
    local g
    [ "$1" != "-" ] || return 1
    for g in $1; do [ "${!g:-}" = "1" ] || return 1; done
}
_maint_refuse() { echo "headed-arm-worker: refusing a maintainer launch: $*" >&2; exit 2; }
_maint_text="" _maint_act=""
if [ -n "$PROFILE" ] && [ -f "$DOC" ]; then
    _maint_text="$(head -n 60 "$DOC" | grep -E '^[>* -]*\*\*Maintainer:\*\*' | head -n 1)"  # read-sink-ok: DOC is the handover doc this launcher was asked to arm; swallow-ok: no match is a brief with no Maintainer line
fi
if [ -n "$_maint_text" ]; then
    _maint_re='^[>* -]*\*\*Maintainer:\*\*[[:space:]]+([A-Za-z0-9][A-Za-z0-9-]*)[[:space:]]+—[[:space:]]+(.*[^[:space:]])[[:space:]]*$'
    if [[ $_maint_text =~ $_maint_re ]]; then _maint_act="${BASH_REMATCH[1]}"; fi
fi
_maint_hit="" _maint_p=""
for _maint_p in ${PROFILE//,/ }; do
    [ -z "$(_maint_row 6 "$_maint_p")" ] || _maint_hit="$_maint_p"
done
if [ -n "$_maint_hit" ] && [ "$PROFILE" != "$_maint_hit" ]; then
    _maint_refuse "profile \"$_maint_hit\" cannot be composed in a profile list (got: $PROFILE)"
elif [ -n "$_maint_hit" ]; then
    _maint_prow="$(_maint_row 6 "$_maint_hit")"
    _maint_row_act="$(printf '%s' "$_maint_prow" | cut -f1)"
    _maint_row_grants="$(printf '%s' "$_maint_prow" | cut -f2)"
    if _maint_holds_grants "$_maint_row_grants"; then
        echo "headed-arm-worker: profile $_maint_hit replaced by worker-impl: the launching shell already holds the grant of action $_maint_row_act (the bypass-queue route), so the session carries no maintainer marker" >&2
        PROFILE="worker-impl"
    else
        chief_context_is_chief || _maint_refuse "profile $_maint_hit is launched only by the chief (HIMMEL_CONSOLE=1 and no HIMMEL_CONSOLE_LEG in the launching shell)"
        if [ "$JUDGE" -ne 0 ] || [ "$RELAY" -ne 0 ] || [ "$CONSULT" -ne 0 ] || [ "$RM" -ne 0 ] || [ "$HEADLESS" -ne 0 ] || [ "$LANE" != "native" ]; then
            _maint_refuse "profile $_maint_hit is a native, headed, plain launch only (not --lane $LANE, --judge, --relay, --consult, a release manager or --headless)"
        fi
        [ -n "$_maint_text" ] || _maint_refuse "profile $_maint_hit needs the brief line \`> **Maintainer:** $_maint_row_act — <reason>\` in its first 60 lines"
        [ -n "$_maint_act" ] || _maint_refuse "the brief's Maintainer line is not \`> **Maintainer:** <action> — <reason>\` with a reason"
        if [ "$_maint_act" != "$_maint_row_act" ]; then
            if [ -z "$(_maint_row 1 "$_maint_act")" ]; then
                _maint_refuse "action \"$_maint_act\" is not on the reviewed list scripts/handover/chief-kit/maintainer-actions.tsv"
            fi
            _maint_refuse "the brief's action \"$_maint_act\" does not match profile $_maint_hit, whose action is $_maint_row_act"
        fi
        MAINT_ACTION="$_maint_row_act" MAINT_GRANTS="$_maint_row_grants" MAINT_PROFILE="$_maint_hit"
        MAINT_DECISION="$(printf '%s' "$_maint_prow" | cut -f3)"
    fi
elif [ -n "$_maint_text" ]; then
    _maint_arow="$(_maint_row 1 "$_maint_act")"
    if [ -n "$_maint_arow" ] && _maint_holds_grants "$(printf '%s' "$_maint_arow" | cut -f2)"; then
        :
    elif [ -z "$_maint_act" ]; then
        _maint_refuse "the brief's Maintainer line is not \`> **Maintainer:** <action> — <reason>\` with a reason"
    elif [ -z "$_maint_arow" ]; then
        _maint_refuse "action \"$_maint_act\" is not on the reviewed list scripts/handover/chief-kit/maintainer-actions.tsv"
    else
        _maint_refuse "the brief names action $_maint_act, so its profile line must be $(printf '%s' "$_maint_arow" | cut -f6) (got: $PROFILE)"
    fi
fi
unset -v _maint_text _maint_re _maint_hit _maint_p _maint_prow _maint_row_act _maint_row_grants _maint_arow _maint_dir

if [ "$CODE_MODE" -eq 1 ]; then
    case ",$PROFILE," in *,readiness,*) _cm_readiness=1 ;; *) _cm_readiness=0 ;; esac
    if [ "$LANE" != "native" ] || [ -z "$PROFILE" ] || [ "$NO_PROFILE" -ne 0 ] || [ "$CONSULT" -ne 0 ] || [ "$JUDGE" -ne 0 ] \
        || [ "$RELAY" -ne 0 ] || [ "$RM" -ne 0 ] || [ "$HEADLESS" -ne 0 ] || [ "$_cm_readiness" -ne 0 ]; then
        echo "headed-arm-worker: refusing --code-mode: it is for a plain, headed, native --profile worker only (not --lane $LANE, --no-profile, --consult, --judge, --relay, a release manager, --headless or the readiness role)" >&2
        exit 2
    fi
    unset -v _cm_readiness
fi

READINESS=0 READINESS_DOC="" READINESS_VERSION=""
case ",$PROFILE," in
    *,readiness,*)
        if [ "$PROFILE" != "readiness" ]; then
            echo "headed-arm-worker: refusing a launch: profile \"readiness\" cannot be composed in a profile list (got: $PROFILE)" >&2
            exit 2
        fi
        READINESS=1
        ;;
esac
if [ "$READINESS" -eq 1 ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
        FLEET_LAUNCH_MANAGED="$(printf '%s\n' "$_fl_scope" | jq -r .managed)" || exit 10
    fi
    if [ "$LANE" != "native" ] || [ "$CONSULT" -ne 0 ] || [ "$JUDGE" -ne 0 ] || [ "$RELAY" -ne 0 ] || [ "$RM" -ne 0 ] \
        || [ "$HEADLESS" -ne 0 ] || [ "$NO_PROFILE" -ne 0 ] || [ -n "$FLEET_MANIFEST" ]; then
        echo "headed-arm-worker: refusing the readiness role: it is a native, headed, plain launch only (not --lane $LANE, --consult, --judge, --relay, a release manager, --headless, --no-profile or --fleet)" >&2
        exit 2
    fi
    _ready_base="$(basename -- "$DOC")"
    _ready_first="$(head -n 1 "$DOC" 2>/dev/null)"  # read-sink-ok: DOC is the handover doc this launcher was asked to arm; swallow-ok: an unreadable first line reads as not-front-matter and refuses
    if [ -L "$DOC" ] || [ ! -f "$DOC" ] || [ "$_ready_first" != "---" ] \
        || ! [[ "$_ready_base" =~ ^readiness-([A-Za-z0-9][A-Za-z0-9._-]*)\.md$ ]]; then
        echo "headed-arm-worker: refusing the readiness role: $DOC must be a regular, non-symlink doc named readiness-<VERSION>.md that opens on a front-matter '---' line" >&2
        exit 2
    fi
    READINESS_VERSION="${BASH_REMATCH[1]}"
    READINESS_DOC="$(cd -P "$(dirname -- "$DOC")" 2>/dev/null && pwd -P)/$_ready_base" || READINESS_DOC=""  # swallow-ok: an unresolvable doc leaves a non-absolute path, refused on the next line
    case "$READINESS_DOC" in /*) ;; *) echo "headed-arm-worker: refusing the readiness role: cannot resolve $DOC" >&2; exit 2 ;; esac
    DOC="$READINESS_DOC"
    unset -v _ready_base _ready_first
    READINESS_DELIVERED_HOOKS=0 READINESS_DELIVERED_STDIO=0 READINESS_DELIVERED_GUARD=0 READINESS_DELIVERED_SUPERVISOR=0 READINESS_DELIVERED_REAPER=0
    _ready_missing=""
    [ "$READINESS_DELIVERED_HOOKS" -eq 1 ] || _ready_missing="$_ready_missing session-hooks"
    [ "$READINESS_DELIVERED_STDIO" -eq 1 ] || _ready_missing="$_ready_missing stdio-server"
    [ "$READINESS_DELIVERED_GUARD" -eq 1 ] || _ready_missing="$_ready_missing guard"
    [ "$READINESS_DELIVERED_SUPERVISOR" -eq 1 ] || _ready_missing="$_ready_missing supervisor"
    { [ "${WORKER_SESSION_READINESS_PORT:-copy}" != jira ] || [ "$READINESS_DELIVERED_REAPER" -eq 1 ]; } || _ready_missing="$_ready_missing credential-reaper"
    _ready_fx_root="" _ready_fx_why=""
    _ready_fx_stat() { stat -c "$1" -- "$3" 2>/dev/null || stat -f "$2" -- "$3" 2>/dev/null; }
    _ready_inside() {
        local p="$2" d
        [ -n "$p" ] || return 1
        if [ -d "$p" ]; then d="$(cd -P "$p" 2>/dev/null && pwd -P)" || return 1  # swallow-ok: an unresolvable directory is not inside the root and refuses
        else
            [ ! -L "$p" ] || return 1
            d="$(cd -P "$(dirname -- "$p")" 2>/dev/null && pwd -P)/$(basename -- "$p")" || return 1  # swallow-ok: an unresolvable parent is not inside the root and refuses
        fi
        case "$d" in "$1"|"$1"/*) return 0 ;; esac
        return 1
    }
    _ready_fixture_check() {
        local f="${WORKER_SESSION_READINESS_FIXTURE:-}" m v var mk=""
        [ -n "$f" ] || { _ready_fx_why="no fixture root is named (WORKER_SESSION_READINESS_FIXTURE)"; return 1; }
        case "$f" in /*) ;; *) _ready_fx_why="the fixture root $f is not an absolute path"; return 1 ;; esac
        _ready_fx_root="$(cd -P "$f" 2>/dev/null && pwd -P)" || { _ready_fx_why="the fixture root $f is not a directory"; return 1; }  # swallow-ok: the reason is carried in _ready_fx_why and printed by the refusal
        [ "$_ready_fx_root" != / ] || { _ready_fx_why="the fixture root cannot be /"; return 1; }
        m="$(_ready_fx_stat %a %Lp "$_ready_fx_root")"
        case "$m" in ''|*[!0-7]*) _ready_fx_why="the fixture root's mode cannot be read"; return 1 ;; esac
        { [ "$(_ready_fx_stat %u %u "$_ready_fx_root")" = "$(id -u)" ] && [ $((8#$m & 8#22)) -eq 0 ]; } \
            || { _ready_fx_why="the fixture root is not this user's or is group/world writable"; return 1; }
        if [ -f "$_ready_fx_root/.himmel-readiness-fixture" ] && [ ! -L "$_ready_fx_root/.himmel-readiness-fixture" ]; then
            mk="$(head -c 64 "$_ready_fx_root/.himmel-readiness-fixture" 2>/dev/null)"  # swallow-ok: an unreadable marker reads empty and refuses below
        fi
        [ "$mk" = "himmel-readiness-fixture-v1" ] || { _ready_fx_why="the fixture root carries no valid .himmel-readiness-fixture marker"; return 1; }
        if ! v="$(set -o pipefail; if command -v getent >/dev/null 2>&1; then getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6; else python3 -I -c 'import os, pwd; print(pwd.getpwuid(os.getuid()).pw_dir)' 2>/dev/null; fi)" ||
            [ -z "$v" ] || ! v="$(cd -P "$v" 2>/dev/null && pwd -P)"; then
            _ready_fx_why="the account's real home cannot be resolved (passwd lookup), so the fixture root cannot be checked against it"
            return 1
        fi
        case "$v" in "$_ready_fx_root"|"$_ready_fx_root"/*) _ready_fx_why="the fixture root contains the account's real home ($v)"; return 1 ;; esac
        for var in HOME XDG_RUNTIME_DIR HANDOVER_DIR KONSOLE_CMD HEADED_ARM_WORKER_PREFLIGHT HEADED_ARM_WORKER_CLAUDE_BIN; do
            v="${!var:-}"
            case "$v" in /*) ;; *) _ready_fx_why="$var must be an absolute path inside the fixture root"; return 1 ;; esac
            _ready_inside "$_ready_fx_root" "$v" || { _ready_fx_why="$var=$v is outside the fixture root"; return 1; }
        done
        v="${CLAUDE_CONFIG_DIR:-}"
        case "$v" in
            '') ;;
            /*) _ready_inside "$_ready_fx_root" "$v" || { _ready_fx_why="CLAUDE_CONFIG_DIR=$v is outside the fixture root"; return 1; } ;;
            *) _ready_fx_why="CLAUDE_CONFIG_DIR must be an absolute path inside the fixture root"; return 1 ;;
        esac
        if [ "${FLEET_LAUNCH_MANAGED:-false}" = true ]; then
            v="${HEADED_ARM_WORKER_TARGET:-}"
            case "$v" in /*) ;; *) _ready_fx_why="a managed doc needs HEADED_ARM_WORKER_TARGET inside the fixture root (the in-repo headed-arm.sh would run the real usage preflight)"; return 1 ;; esac
            _ready_inside "$_ready_fx_root" "$v" || { _ready_fx_why="a managed doc needs HEADED_ARM_WORKER_TARGET inside the fixture root (got $v; the in-repo headed-arm.sh would run the real usage preflight)"; return 1; }
        fi
        _ready_inside "$_ready_fx_root" "$READINESS_DOC" || { _ready_fx_why="the doc $READINESS_DOC is outside the fixture root"; return 1; }
        if [ "${WORKER_SESSION_READINESS_PORT:-copy}" = jira ]; then
            case "${WORKER_SESSION_READINESS_PRIMARY_CLI:-}" in /*) ;; *) _ready_fx_why="the jira client must be an absolute path inside the fixture root"; return 1 ;; esac
            _ready_inside "$_ready_fx_root" "$WORKER_SESSION_READINESS_PRIMARY_CLI" || { _ready_fx_why="the jira client $WORKER_SESSION_READINESS_PRIMARY_CLI is outside the fixture root"; return 1; }
        fi
        if [ -n "${WORKER_SESSION_READINESS_CATALOG:-}" ]; then
            case "$WORKER_SESSION_READINESS_CATALOG" in /*) ;; *) _ready_fx_why="the host catalog must be an absolute path inside the fixture root"; return 1 ;; esac
            _ready_inside "$_ready_fx_root" "$WORKER_SESSION_READINESS_CATALOG" || { _ready_fx_why="the host catalog $WORKER_SESSION_READINESS_CATALOG is outside the fixture root"; return 1; }
        fi
        return 0
    }
    if [ -n "$_ready_missing" ]; then
        if ! _ready_fixture_check; then
            echo "headed-arm-worker: refusing the readiness role: its delivery is not registered (missing:$_ready_missing), so a launch is refused until each piece lands; only an isolated fixture root may launch it, and this one is refused: $_ready_fx_why" >&2
            exit 2
        fi
    else
        _ready_fx_root=""
    fi
    if [ -n "$_ready_fx_root" ]; then export HEADED_ARM_CLAUDE_CLI="$HEADED_ARM_WORKER_CLAUDE_BIN"; fi
    _ready_kit="$(cd -P "$(dirname "$0")" && pwd -P)"
    for _ready_pair in "HEADED_ARM_WORKER_TARGET ../headed-arm.sh" "HEADED_ARM_WORKER_PROFILES ../../lanes/plugin-profiles.mjs"; do
        _ready_var="${_ready_pair%% *}"; _ready_rel="${_ready_pair#* }"
        _ready_val="${!_ready_var:-}"
        [ -n "$_ready_val" ] || continue
        _ready_want="$(cd -P "$_ready_kit/$(dirname "$_ready_rel")" && pwd -P)/$(basename "$_ready_rel")"
        _ready_got="$(cd -P "$(dirname "$_ready_val")" 2>/dev/null && pwd -P)/$(basename "$_ready_val")" || _ready_got=""  # swallow-ok: an unresolvable override never equals the in-repo file and is refused below
        if [ "$_ready_got" = "$_ready_want" ]; then
            printf -v "$_ready_var" '%s' "$_ready_want"
        elif [ -z "$_ready_fx_root" ] || ! _ready_inside "$_ready_fx_root" "$_ready_val"; then
            echo "headed-arm-worker: refusing the readiness role: $_ready_var=$_ready_val is neither the in-repo file ($_ready_want) nor inside a valid fixture root" >&2
            exit 2
        fi
    done
    unset -v _ready_kit _ready_pair _ready_var _ready_rel _ready_val _ready_want _ready_got _ready_missing WORKER_SESSION_READINESS_FIXTURE
fi

case ",$PROFILE," in
    *,worker-vm,*)
        if ! node -e '
const fs = require("fs");
const [regFile, doc] = process.argv.slice(1);
const reg = JSON.parse(fs.readFileSync(regFile, "utf8"));
const text = fs.readFileSync(doc, "utf8");
const named = Object.entries(reg).some(([vm, e]) => e.os === "ubuntu" && e.kind !== "station"
    && new RegExp("(^|[^A-Za-z0-9_-])" + vm + "($|[^A-Za-z0-9_-])").test(text));
process.exit(named ? 0 : 1);
' "${HEADED_ARM_WORKER_VMS_JSON:-$(dirname "$0")/../../lib/vms.json}" "$DOC" 2>/dev/null; then
            echo "headed-arm-worker: refusing a worker-vm launch: $DOC names no registered test VM (a key of scripts/lib/vms.json that is an ubuntu guest and not a station, e.g. ubuntu_new). Name the VM in the brief." >&2
            exit 2
        fi
        ;;
esac

if [ "$RELAY" -eq 0 ] && [ "$CONSULT" -eq 0 ] && [ -f "$DOC" ] \
    && grep -Eq '^> \*\*(Contract|Completion condition):\*\*' "$DOC"; then
    # shellcheck source=../../lib/worker-identity.sh
    . "$(dirname "$0")/../../lib/worker-identity.sh"
    if [ -z "$(worker_description_field "$DOC")" ] && ! worker_doc_has_run "$DOC"; then
        echo "headed-arm-worker: refusing launch: $DOC has no front-matter 'description:' line. Add one plain-language line saying what this worker is doing and why between the leading '---' lines (the first must be the file's first line, no blank line or BOM before it), e.g. 'description: Add a description line to every worker brief' (docs/handover/worker-brief-template.md)." >&2
        exit 2
    fi
fi

if [ "$RELAY" -eq 0 ] && [ "$CONSULT" -eq 0 ] && [ -f "$DOC" ]; then
    lint_core_only=""
    [ "$NO_PRIOR_ART_CHECK" -eq 1 ] && lint_core_only="--core-only"
    lint_judge=""
    [ "$JUDGE" -eq 1 ] && lint_judge="--judge"
    lint_rc=0
    lint_grants=()
    for _lint_g in $MAINT_GRANTS; do [ "$_lint_g" = "-" ] || lint_grants+=("$_lint_g=1"); done
    prior_art_err="$(env ${lint_grants[@]+"${lint_grants[@]}"} bash "$(dirname "$0")/brief-lint.sh" ${lint_core_only:+"$lint_core_only"} ${lint_judge:+"$lint_judge"} "$DOC" 2>&1)" || lint_rc=$?
    [ "$lint_rc" -eq 0 ] || _launch_refusal_note brief-lint "$prior_art_err"
    if [ "$lint_rc" -ne 0 ]; then
        case "$prior_art_err" in
            *HIMMEL_HOOK_INTEGRITY_BYPASS_OK*) echo "headed-arm-worker: a brief whose Writes name files the pinned guards run launches on profile maintainer-hooks, with the line \`> **Maintainer:** hook-edit — <reason>\` (scripts/handover/chief-kit/maintainer-actions.tsv)" >&2 ;;
        esac
    fi
    if [ "$lint_rc" -eq 3 ] || { [ "$lint_rc" -ne 0 ] && [ "$NO_PRIOR_ART_CHECK" -eq 1 ]; }; then
        echo "headed-arm-worker: refusing launch: $prior_art_err" >&2
        exit 2
    elif [ "$lint_rc" -ne 0 ] && case "$prior_art_err" in *'Writes'*) true ;; *) false ;; esac; then
        echo "headed-arm-worker: refusing launch: $prior_art_err" >&2
        exit 2
    elif [ "$lint_rc" -ne 0 ]; then
        echo "headed-arm-worker: refusing launch: $prior_art_err (fill the Prior art line, or pass --no-prior-art-check to launch without it)" >&2
        exit 2
    else
        grep -F 'bypass=' <<< "$prior_art_err" >&2 || true  # swallow-ok: no bypass line means nothing to show
    fi
fi

if [ "$RELAY" -eq 1 ]; then
    [ -z "$MODEL" ] && MODEL=claude-sonnet-5-5
    : "${WORKER_SESSION_EFFORT:=low}"
    export WORKER_SESSION_EFFORT
fi

EFFORT_ROLE_SOURCE=""
if [ "$CONSULT" -eq 1 ] && [ "$LANE" = "native" ]; then
    [ -z "$MODEL" ] && MODEL=claude-sonnet-5-5
    CLAUDE_CODE_EFFORT_LEVEL="${HIMMEL_CONSOLE_JUDGE_EFFORT:-medium}"
    EFFORT_ROLE_SOURCE=consult
fi
if [ "$JUDGE" -eq 1 ] && [ "$LANE" = "native" ]; then
    [ -z "$MODEL" ] && MODEL=claude-opus-5-5
    JUDGE_DEFAULT_EFFORT=medium
    grep -Eq '^> \*\*Effort exception:\*\* (high|xhigh) ' "$DOC" 2>/dev/null && JUDGE_DEFAULT_EFFORT=high
    CLAUDE_CODE_EFFORT_LEVEL="${HIMMEL_CONSOLE_JUDGE_EFFORT:-$JUDGE_DEFAULT_EFFORT}"
    EFFORT_ROLE_SOURCE=judge
fi
if [ "$RM" -eq 1 ]; then
    [ -z "$MODEL" ] && MODEL=claude-opus-5-5
    CLAUDE_CODE_EFFORT_LEVEL="${HIMMEL_RM_EFFORT:-medium}"
    EFFORT_ROLE_SOURCE=release-manager
fi
[ "$LANE" != "native" ] || MODEL="${MODEL:-claude-sonnet-5-5}"
ASKED_MODEL="$MODEL"

HERE="$(cd "$(dirname "$0")" && pwd)"
HEADED_ARM="${HEADED_ARM_WORKER_TARGET:-$HERE/../headed-arm.sh}"

if [ "$IGNORE_DENIALS" -eq 0 ] && [ -r "$HERE/denial-ack-lib.sh" ]; then
    # shellcheck source=scripts/handover/chief-kit/denial-ack-lib.sh
    . "$HERE/denial-ack-lib.sh"
    for _den_label in "$NAME" "$(denial_doc_label "$DOC" 2>/dev/null)"; do
        [ -n "$_den_label" ] || continue
        _den_key="$(denial_key "$_den_label")" || continue
        if _den_hit="$(denial_unacked "$_den_key")"; then
            _launch_refusal_note denial-unacked "an un-acked ${_den_hit%% *} classifier denial (x${_den_hit##* }) is on record for $_den_key"
            echo "headed-arm-worker: refusing to launch $NAME: an un-acked ${_den_hit%% *} classifier denial (x${_den_hit##* }) is on record for $_den_key. Review why the worker was parked, then run: bash $HERE/ack-denial.sh $_den_key   (or pass --ignore-denials to launch anyway)" >&2
            exit 14
        fi
    done
    unset _den_label _den_key _den_hit
fi

unset -v HEADED_ARM_LAUNCHER_ENV_LINES
if [ -z "${HANDOVER_DIR:-}" ]; then
    unset -f handover_root 2>/dev/null || true
    # shellcheck source=scripts/lib/load-dotenv.sh
    # shellcheck disable=SC1091
    if . "$HERE/../../lib/load-dotenv.sh" 2>/dev/null; then
        load_dotenv HANDOVER_DIR 2>/dev/null || true
    fi
    # shellcheck source=scripts/lib/handover-path.sh
    # shellcheck disable=SC1091
    if . "$HERE/../../lib/handover-path.sh" 2>/dev/null; then
        _worker_handover_root="$(handover_root 2>/dev/null)" || _worker_handover_root=""
        [ -n "$_worker_handover_root" ] && worker_propagate_env HANDOVER_DIR "$_worker_handover_root"
        unset -v _worker_handover_root
    fi
fi

[ -n "${HANDOVER_DIR:-}" ] && worker_propagate_env HANDOVER_DIR "$HANDOVER_DIR"

_worker_phys_path() {
    local p="$1" tail="" base q=""
    case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
    while if [ "${2:-}" = enter ]; then ! q="$(cd -P -- "$p" 2>/dev/null && pwd -P)"; else [ ! -d "$p" ]; fi; do # swallow-ok: a failed probe climbs to the parent
        base="${p##*/}"
        [ -n "$base" ] || { p="${p%/}"; [ -n "$p" ] || break; continue; }
        tail="/$base$tail"
        p="${p%/*}"
        [ -n "$p" ] || p="/"
    done
    if [ "${2:-}" = enter ]; then p="$q"; else p="$(cd -P "$p" 2>/dev/null && pwd -P)" || return 1; fi
    [ "$p" = "/" ] && p=""
    printf '%s%s\n' "$p" "$tail"
}
_worker_rcwd="$(awk '
    /^---[[:space:]]*$/ { fm++; if (fm == 2) exit; next }
    fm == 1 && /^resume_cwd:[[:space:]]*/ { sub(/^resume_cwd:[[:space:]]*/, ""); print; exit }
' "$DOC" 2>/dev/null)"
_worker_rcwd="${_worker_rcwd%"${_worker_rcwd##*[![:space:]]}"}"
_worker_rcwd="${_worker_rcwd#\'}"; _worker_rcwd="${_worker_rcwd%\'}"
_worker_rcwd="${_worker_rcwd#\"}"; _worker_rcwd="${_worker_rcwd%\"}"
case "$_worker_rcwd" in \~|\~/*) _worker_rcwd="${HOME:-}${_worker_rcwd#\~}" ;; esac
_worker_rcwd_phys="" _worker_rcwd_shape="" _worker_rcwd_failed=0
_worker_rc_scratch=0 _worker_rc_claude=0 _worker_rc_top=""
if [ -n "$_worker_rcwd" ]; then
    _worker_rcwd_phys="$(_worker_phys_path "$_worker_rcwd")" || _worker_rcwd_failed=1
    _worker_rcwd_shape="$_worker_rcwd_phys"
    if [ "$_worker_rcwd_failed" -eq 1 ]; then
        _worker_rcwd_shape="$(_worker_phys_path "$_worker_rcwd" enter)"
    fi
    case "$_worker_rcwd_shape" in
        */.cache/himmel/verdicts//scratch|*/.cache/himmel/verdicts/*/*/scratch)
            [ "$_worker_rcwd_failed" -ne 0 ] || _worker_rc_scratch=1
            ;;
        */.cache/himmel/verdicts/*/scratch) _worker_rc_scratch=1 ;;
    esac
    case "$_worker_rcwd" in */.claude/worktrees/*) _worker_rc_claude=1 ;; esac
fi
_worker_vroot="${HANDOVER_DIR:-}"
if [ -z "$_worker_vroot" ] && command -v handover_root >/dev/null 2>&1; then
    _worker_vroot="$(handover_root 2>/dev/null)" || _worker_vroot=""
fi
if [ -n "$_worker_rcwd" ] && [ -n "$_worker_vroot" ]; then
    _worker_vroot_phys="$(_worker_phys_path "$_worker_vroot")" || _worker_vroot_phys=""
    if [ -n "$_worker_rcwd_phys" ] && [ -n "$_worker_vroot_phys" ]; then
        case "$_worker_rcwd_phys" in
        "$_worker_vroot_phys"|"$_worker_vroot_phys"/*)
            _launch_refusal_note handover-root "the doc's resume_cwd ($_worker_rcwd -> $_worker_rcwd_phys) is inside the handover root ($_worker_vroot_phys)"
            echo "headed-arm-worker: refusing to launch $NAME: the doc's resume_cwd ($_worker_rcwd -> $_worker_rcwd_phys) is inside the handover root ($_worker_vroot_phys), which an Obsidian vault indexes file by file. Judge scratch belongs under ~/.cache/himmel/verdicts/<qid>/; a worker belongs in a worktree under its repo's .claude/worktrees." >&2
            exit 15
            ;;
        esac
    fi
fi
# shellcheck source=../../lib/git-clean.sh
. "$HERE/../../lib/git-clean.sh"
if [ -d "$_worker_rcwd_phys" ]; then
    _worker_rc_top="$(git_clean -C "$_worker_rcwd_phys" rev-parse --show-toplevel 2>/dev/null)" || _worker_rc_top="" # swallow-ok: an unverified toplevel cannot qualify
fi
case "$_worker_rc_claude" in
1)
    if [ -z "$_worker_rc_top" ] || [ "$_worker_rc_top" != "$_worker_rcwd_phys" ]; then
        _worker_wt_base="${_worker_rcwd%/}"; _worker_wt_base="${_worker_wt_base##*/}"
        _launch_refusal_note worktree-missing "the doc's resume_cwd ($_worker_rcwd) is not an existing git worktree"
        _worker_wt_branch="${_worker_wt_base/+//}"
        _worker_wt_repo="${_worker_rcwd%%/.claude/worktrees/*}"
        if [ -f "$_worker_wt_repo/scripts/worktree.sh" ]; then
            _worker_resume_cmd="bash scripts/worktree.sh resume $_worker_wt_branch"
        else
            _worker_resume_cmd="bash $HERE/../../_new-worktree.sh $_worker_wt_branch --resume --no-install"
        fi
        _worker_wt_word=none
        _worker_wt_common="$(git_clean -C "$_worker_wt_repo" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || _worker_wt_common="" # swallow-ok: empty is an unverified repo, which gets the old hint
        _worker_wt_self="$(git_clean -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || _worker_wt_self="" # swallow-ok: empty leaves the registry check alone to vouch for the repo
        if [ -n "$_worker_wt_common" ] && { [ "$_worker_wt_common" = "$_worker_wt_self" ] \
            || bash "$HERE/../register-state.sh" --check --repo-path "${_worker_wt_common%/.git}" >/dev/null 2>&1; }; then
            _worker_wt_word="$(cd "$_worker_wt_repo" && bash "$HERE/../../_new-worktree.sh" "$_worker_wt_branch" --resume --check 2>/dev/null)" || _worker_wt_word=unknown  # swallow-ok: a failed check is the word unknown, which the hint says out loud
        fi
        unset -v _worker_wt_common _worker_wt_self
        case "$_worker_wt_word" in
        local|origin|both) _worker_wt_fix="Resume it first, from the repo's primary checkout: $_worker_resume_cmd" ;;
        none) _worker_wt_fix="Create it first, from the repo's primary checkout: bash scripts/worktree.sh new $_worker_wt_branch --no-prune" ;;
        *) _worker_wt_fix="Resume it first, from the repo's primary checkout (origin could not be reached to check the branch; resume fetches it and refuses if it cannot): $_worker_resume_cmd" ;;
        esac
        echo "headed-arm-worker: refusing to launch $NAME: the doc's resume_cwd ($_worker_rcwd) is not an existing git worktree. $_worker_wt_fix" >&2
        exit 2
    fi
    ;;
0)
    if [ "$_worker_rc_scratch" -eq 0 ]; then
        case "$_worker_rcwd_shape" in
        */worktrees|*/worktrees/*|*-worktrees|*-worktrees/*|*-wt|*-wt/*)
            if [ -z "$_worker_rc_top" ] || [ "$_worker_rc_top" != "$_worker_rcwd_phys" ]; then
                _launch_refusal_note worktree-missing "the doc's resume_cwd ($_worker_rcwd) is not an existing git worktree"
                echo "headed-arm-worker: refusing to launch $NAME: the doc's resume_cwd ($_worker_rcwd) is not an existing git worktree. Its branch cannot be read from this path: from the repo's primary checkout, resume the branch's worktree (bash scripts/worktree.sh resume <branch>; in a repo without that script, bash $HERE/../../_new-worktree.sh <branch> --resume --no-install) and set resume_cwd to it, or restore the worktree at $_worker_rcwd." >&2
                exit 2
            fi
            ;;
        esac
    fi
    ;;
esac
if [ -z "${WORKER_SESSION_REPO:-}" ] && [ -z "${HEADED_ARM_REPO:-}" ] && [ "$CONSULT" -ne 1 ] \
    && [ -n "$_worker_rc_top" ] && [ "$_worker_rc_top" = "$_worker_rcwd_phys" ]; then
    _worker_rc_git="$(git_clean -C "$_worker_rcwd_phys" rev-parse --absolute-git-dir 2>/dev/null)" || _worker_rc_git="" # swallow-ok: an unreadable git dir cannot establish a linked worktree
    _worker_rc_common="$(git_clean -C "$_worker_rcwd_phys" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || _worker_rc_common="" # swallow-ok: an unreadable common dir cannot establish a linked worktree
    if [ -n "$_worker_rc_git" ] && [ -n "$_worker_rc_common" ]; then
        _worker_rc_git="$(cd -P -- "$_worker_rc_git" 2>/dev/null && pwd -P)" || _worker_rc_git="" # swallow-ok: an unresolvable git dir cannot establish a linked worktree
        _worker_rc_common="$(cd -P -- "$_worker_rc_common" 2>/dev/null && pwd -P)" || _worker_rc_common="" # swallow-ok: an unresolvable common dir cannot establish a linked worktree
    fi
    if [ -n "$_worker_rc_git" ] && [ -n "$_worker_rc_common" ] && [ "$_worker_rc_git" != "$_worker_rc_common" ]; then
        _worker_self_common="$(git_clean -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || _worker_self_common="" # swallow-ok: the registry can still vouch for the repo
        if [ -n "$_worker_self_common" ]; then
            _worker_self_common="$(cd -P -- "$_worker_self_common" 2>/dev/null && pwd -P)" || _worker_self_common="" # swallow-ok: the registry can still vouch for the repo
        fi
        if [ "$_worker_rc_common" = "$_worker_self_common" ] \
            || bash "$HERE/../register-state.sh" --check --repo-path "${_worker_rc_common%/.git}" >/dev/null 2>&1; then
            _worker_rc_state=1
            if [ "$_worker_rc_claude" -eq 0 ]; then
                _worker_rc_state=0
                bash "$HERE/../../lib/launch-guard-check.sh" --state-repo "$_worker_rcwd_phys" >/dev/null 2>&1 || _worker_rc_state=$?
            fi
            if [ "$_worker_rc_state" -eq 1 ]; then
                HEADED_ARM_REPO="$_worker_rcwd_phys"
                export HEADED_ARM_REPO
                case "$DOC" in /*) ;; *) DOC="$PWD/$DOC" ;; esac
            fi
        fi
    fi
    unset -v _worker_rc_git _worker_rc_common _worker_self_common _worker_rc_state
fi
_judge_doc=""; _judge_qid=""
if [ "$JUDGE" -eq 1 ]; then
    _judge_doc="$(_worker_phys_path "$DOC")" || _judge_doc=""
    if [ "$_worker_rc_scratch" -eq 1 ] && [ "$_worker_rcwd_failed" -eq 0 ]; then
        _judge_qid="${_worker_rcwd_phys%/scratch}"; _judge_qid="${_judge_qid##*/}"
        case "$_judge_qid" in "" | *[!A-Za-z0-9._-]*) _judge_qid="" ;; esac
    fi
fi
_rm_doc=""
[ "$RM" -eq 1 ] && { _rm_doc="$(_worker_phys_path "$DOC")" || _rm_doc=""; }
unset -f _worker_phys_path
_stamp_wt=""
[ "$READONLY_ROLE" -eq 0 ] && [ "$RELAY" -eq 0 ] && [ "$RM" -eq 0 ] && [ "$READINESS" -eq 0 ] && [ "$_worker_rc_scratch" -eq 0 ] \
    && _stamp_wt="$_worker_rcwd_phys"
unset -v _worker_rcwd _worker_rcwd_phys _worker_rcwd_shape _worker_rcwd_failed _worker_rc_scratch _worker_rc_claude _worker_rc_top _worker_vroot _worker_vroot_phys _worker_wt_base
_lg_dir="${WORKER_SESSION_REPO:-${HEADED_ARM_REPO:-$HERE/../../..}}"
_lg_phys="$(cd -P -- "$_lg_dir" 2>/dev/null && pwd -P)" || _lg_phys=""  # swallow-ok: an unresolvable folder is passed raw, the check then exits 2 and refuses
_lg_reason="$(bash "$HERE/../../lib/launch-guard-check.sh" "${_lg_phys:-$_lg_dir}")"; _lg_rc=$?
if [ "$_lg_rc" -ne 0 ]; then
    case "$_lg_rc" in
        1) ;;
        2) _lg_reason="folder cannot be resolved" ;;
        *) _lg_reason="launch-guard-check failed (rc $_lg_rc)" ;;
    esac
    if [ "${UNGUARDED_LAUNCH_OK:-}" = "1" ]; then
        echo "WARN unguarded launch of $NAME in ${_lg_phys:-$_lg_dir} ($_lg_reason; UNGUARDED_LAUNCH_OK=1)" >&2
        [ -z "$_lg_phys" ] || export HIMMEL_LAUNCH_GUARD_WARNED="$_lg_phys"
    else
        _launch_refusal_note unguarded-checkout "${_lg_phys:-$_lg_dir} does not load the himmel guard hooks ($_lg_reason)"
        echo "headed-arm-worker: refusing to launch $NAME: ${_lg_phys:-$_lg_dir} does not load the himmel guard hooks ($_lg_reason). Launch from a himmel checkout or worktree, register the repo and wire the user guard layer (himmelctl ensure), or set UNGUARDED_LAUNCH_OK=1 in the launching shell to launch it unguarded." >&2
        exit 18
    fi
fi
unset -v _lg_dir _lg_phys _lg_reason _lg_rc

PROFILES_MJS="${HEADED_ARM_WORKER_PROFILES:-$HERE/../../lanes/plugin-profiles.mjs}"
CONTEXT="standard"
RESOLVED_AUTOCOMPACT="200000"
DESIGN_CONTEXT_REASON=""
CONTEXT_SOURCE="operator-ruling"
SONNET_CEILING=0
SONNET_SHARE=""
OPUS_CEILING=0
_sonnet_field=0
_opus_field=0
OPUS_SHARE=""
GUARD_FROM_PROFILE=0
if [ -n "$PROFILE" ]; then
    if ! _worker_context_json="$(node "$PROFILES_MJS" "$PROFILE" --context)" \
        || ! CONTEXT="$(printf '%s' "$_worker_context_json" | jq -er '.contextMode | select(. == "standard" or . == "1m")')" \
        || ! RESOLVED_AUTOCOMPACT="$(printf '%s' "$_worker_context_json" | jq -er '.autocompact | select(type == "number" and . >= 200000 and . <= 1000000 and floor == .)')"; then
        echo "headed-arm-worker: --profile $PROFILE: context resolver failed; refusing launch" >&2
        exit 2
    fi
    if [ "$CONTEXT" = "1m" ]; then
        CONTEXT_SOURCE="profile $PROFILE contextMode 1m"
        DESIGN_CONTEXT_REASON="$CONTEXT_SOURCE"
    elif [ "$RESOLVED_AUTOCOMPACT" != "200000" ]; then
        echo "headed-arm-worker: standard profile must resolve autocompact 200000" >&2
        exit 2
    fi
    if [ "$CONTEXT" = "standard" ] && [ "$LANE" = "native" ]; then
        case "$MODEL" in
            claude-sonnet-5*)
                if _sonnet_ceiling="$(printf '%s' "$_worker_context_json" | jq -er '.sonnetAutocompact | select(type == "number" and . >= 200000 and . <= 850000 and floor == .)')"; then
                    RESOLVED_AUTOCOMPACT="$_sonnet_ceiling"; _sonnet_field=1
                    [ "$_sonnet_ceiling" = "200000" ] || SONNET_CEILING=1
                    SONNET_SHARE="$(printf '%s' "$_worker_context_json" | jq -r '.sonnetContextShare | select(type == "number" and . >= 1 and . <= 100 and floor == .)')"
                    if [ -z "$CONTEXT_GUARD" ]; then
                        CONTEXT_GUARD="$(printf '%s' "$_worker_context_json" | jq -r '.sonnetContextGuard // empty')"
                        [ -z "$CONTEXT_GUARD" ] || GUARD_FROM_PROFILE=1
                    fi
                fi ;;
            claude-opus-5*)
                if [ -z "${WORKER_SESSION_AUTOCOMPACT_AB:-}" ] \
                    && _opus_ceiling="$(printf '%s' "$_worker_context_json" | jq -er '.opusAutocompact | select(type == "number" and . >= 200000 and . <= 850000 and floor == .)')"; then
                    RESOLVED_AUTOCOMPACT="$_opus_ceiling"; _opus_field=1
                    [ "$_opus_ceiling" = "200000" ] || OPUS_CEILING=1
                    OPUS_SHARE="$(printf '%s' "$_worker_context_json" | jq -r '.opusContextShare | select(type == "number" and . >= 1 and . <= 100 and floor == .)')"
                    if [ -z "$CONTEXT_GUARD" ]; then
                        CONTEXT_GUARD="$(printf '%s' "$_worker_context_json" | jq -r '.opusContextGuard // empty')"
                        [ -z "$CONTEXT_GUARD" ] || GUARD_FROM_PROFILE=1
                    fi
                fi ;;
        esac
    fi
    if [ "$_sonnet_field" = "1" ] || [ "$_opus_field" = "1" ]; then
        if [ -r "$HERE/../../lanes/lib/context-defaults.sh" ] && . "$HERE/../../lanes/lib/context-defaults.sh" && ! context_defaults_enabled; then
            if [ "$_sonnet_field" = "1" ] && _off_ceiling="$(printf '%s' "$_worker_context_json" | jq -er '.defaultsOff.sonnetAutocompact | select(type == "number" and . >= 200000 and . <= 850000 and floor == .)')"; then
                RESOLVED_AUTOCOMPACT="$_off_ceiling"; SONNET_CEILING=1
                SONNET_SHARE="$(printf '%s' "$_worker_context_json" | jq -r '.defaultsOff.sonnetContextShare | select(type == "number" and . >= 1 and . <= 100 and floor == .)')"
            fi
            if [ "$_opus_field" = "1" ] && _off_ceiling="$(printf '%s' "$_worker_context_json" | jq -er '.defaultsOff.opusAutocompact | select(type == "number" and . >= 200000 and . <= 850000 and floor == .)')"; then
                RESOLVED_AUTOCOMPACT="$_off_ceiling"; OPUS_CEILING=1
                OPUS_SHARE="$(printf '%s' "$_worker_context_json" | jq -r '.defaultsOff.opusContextShare | select(type == "number" and . >= 1 and . <= 100 and floor == .)')"
            fi
        fi
    fi
fi
export HEADED_ARM_CONTEXT_PROFILE="$PROFILE"
_CONTEXT_BRIEF_REASON="$(grep -m1 -E '^> \*\*Context:\*\* 1m — operator-ruling: ' "$DOC" 2>/dev/null | sed -E 's/^> \*\*Context:\*\* 1m — operator-ruling: //; s/^[[:space:]]+//; s/[[:space:]]+$//')"
if [ "${WORKER_SESSION_CONTEXT:-}" = "1m" ]; then
    CONTEXT="1m"
    RESOLVED_AUTOCOMPACT="auto"
    SONNET_CEILING=0
    OPUS_CEILING=0
    [ "$GUARD_FROM_PROFILE" != "1" ] || CONTEXT_GUARD=""
    CONTEXT_SOURCE="operator-ruling"
    DESIGN_CONTEXT_REASON="$_CONTEXT_BRIEF_REASON"
fi

AB_ARM=""
AB_REASON=""
_ab_in="${WORKER_SESSION_AUTOCOMPACT_AB:-}"
unset -v WORKER_SESSION_AUTOCOMPACT_AB HEADED_ARM_AB_AUTOCOMPACT HEADED_ARM_SONNET_AUTOCOMPACT HEADED_ARM_OPUS_AUTOCOMPACT
worker_env_drop_token WORKER_SESSION_AUTOCOMPACT_AB
worker_env_drop_token HEADED_ARM_AB_AUTOCOMPACT
worker_env_drop_token HEADED_ARM_SONNET_AUTOCOMPACT
worker_env_drop_token HEADED_ARM_OPUS_AUTOCOMPACT
case "$_ab_in" in
    '') ;;
    200000) AB_ARM="200k" ;;
    400000) AB_ARM="400k" ;;
    *)
        echo "headed-arm-worker: WORKER_SESSION_AUTOCOMPACT_AB must be 200000 or 400000, got: $_ab_in" >&2
        exit 2 ;;
esac
if [ -n "$AB_ARM" ] && { [ "$CONTEXT" != "standard" ] || [ "$RESOLVED_AUTOCOMPACT" != "200000" ]; }; then
    if [ "$SONNET_CEILING" = "1" ]; then
        echo "headed-arm-worker: refusing worker launch: WORKER_SESSION_AUTOCOMPACT_AB=$_ab_in needs the standard 200000 context, but profile $PROFILE gives this Sonnet launch the profile's Sonnet ceiling $RESOLVED_AUTOCOMPACT; run the A/B arm on a profile without one (worker-docs)" >&2
    else
        echo "headed-arm-worker: refusing worker launch: WORKER_SESSION_AUTOCOMPACT_AB=$_ab_in needs the standard 200000 context (got context=$CONTEXT autocompact=$RESOLVED_AUTOCOMPACT); the A/B arm never combines with a 1m opt-in" >&2
    fi
    exit 2
fi
if [ "$AB_ARM" = "400k" ]; then
    AB_REASON="$(grep -m1 -E '^> \*\*Context:\*\* ab-400k — operator-ruling: ' "$DOC" 2>/dev/null | sed -E 's/^> \*\*Context:\*\* ab-400k — operator-ruling: //; s/^[[:space:]]+//; s/[[:space:]]+$//')"
    if [ -z "$AB_REASON" ]; then
        echo "headed-arm-worker: refusing worker launch: WORKER_SESSION_AUTOCOMPACT_AB=400000 needs '> **Context:** ab-400k — operator-ruling: <reason>' in $DOC" >&2
        exit 2
    fi
    RESOLVED_AUTOCOMPACT="400000"
fi
unset -v _ab_in

WORKER_SESSION_ENV_SCRUB="CHIEF_CONTEXT HIMMEL_CONSOLE_JUDGE_EFFORT HIMMEL_CONSOLE_JUDGE_DOC HIMMEL_CONSOLE_JUDGE_QID HIMMEL_RELEASE_MANAGER HIMMEL_RM_DOC HIMMEL_RM_RELEASE HIMMEL_RM_EFFORT HIMMEL_CONSOLE HIMMEL_JIRA_LIVE_TEST"
for _worker_env_scrub in $WORKER_SESSION_ENV_SCRUB; do
    unset "$_worker_env_scrub"
    worker_env_drop_token "$_worker_env_scrub"
done
unset -v _worker_env_scrub

for _worker_env_scrub in \
    HIMMEL_WORKER_COMPACT_DIR HEADED_ARM_COMPACT_DIR \
    WORKER_SESSION_PROFILE_SETTINGS WORKER_SESSION_PROFILE_PREFACE WORKER_SESSION_PROFILE_MCP_CONFIG WORKER_SESSION_PROFILE_NO_SETTING_SOURCES WORKER_SESSION_ID WORKER_SESSION_REMOTE_CONTROL WORKER_SESSION_CODE_MODE \
    WORKER_SESSION_PROFILE_READINESS WORKER_SESSION_RENDER_ARGV HIMMEL_READINESS; do
    unset -v "$_worker_env_scrub"
    worker_env_drop_token "$_worker_env_scrub"
done
unset -v _worker_env_scrub

# shellcheck source=scripts/lib/chief-context.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/chief-context.sh"
for _worker_env_scrub in $(chief_context_worker_env_unset_names); do
    case "$_worker_env_scrub" in
        HANDOVER_DIR|HIMMEL_CONSOLE_NAME|CLAUDE_CODE_EFFORT_LEVEL|WORKER_SESSION_EFFORT|HEADED_ARM_UNAME) continue ;;
        HIMMEL_CONSOLE_LEG) continue ;;
        WRITE_HOLD_OK) [ -z "${HIMMEL_CONSOLE_LEG:-}" ] && continue ;;
        WORKER_SESSION_API_LANE|WORKER_SESSION_API_ACCOUNT) [ -z "${HIMMEL_CONSOLE_LEG:-}" ] && continue ;;
        HIMMEL_WORKER_SESSION_CONTEXT_MODE) continue ;;
        HIMMEL_HOOK_INTEGRITY_BYPASS_OK) [ -z "${HIMMEL_MAINTAINER_ACTION:-}" ] && continue ;;
        WORKER_SESSION_PROFILE_SETTINGS|WORKER_SESSION_PROFILE_PREFACE|WORKER_SESSION_PROFILE_MCP_CONFIG) continue ;;
        HEADED_ARM_LAUNCHER_ENV) continue ;;
        HEADED_ARM_LAUNCHER_ENV_LINES) continue ;;
    esac
    unset -v "$_worker_env_scrub"
    worker_env_drop_token "$_worker_env_scrub"
done
unset -v _worker_env_scrub

if [ -n "$PROFILE" ]; then
    worker_propagate_env HIMMEL_WORKER_SESSION_PROFILE "$PROFILE"
fi

if [ "$LANE" = "native" ] && [ -n "${HEADED_ARM_WORKER_CLAUDE_BIN:-}" ]; then
    worker_propagate_env WORKER_SESSION_CLAUDE_BIN "$HEADED_ARM_WORKER_CLAUDE_BIN"
fi
unset -v HEADED_ARM_WORKER_CLAUDE_BIN
worker_env_drop_token HEADED_ARM_WORKER_CLAUDE_BIN

CONTEXT_REASON=""
if [ "$RESOLVED_AUTOCOMPACT" != "200000" ] && [ "$AB_ARM" != "400k" ] && [ "$SONNET_CEILING" != "1" ] && [ "$OPUS_CEILING" != "1" ]; then
    CONTEXT_REASON="$DESIGN_CONTEXT_REASON"
    CONTEXT_REASON="$(printf '%s' "$CONTEXT_REASON" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    if [ -z "$CONTEXT_REASON" ]; then
        echo "headed-arm-worker: refusing worker launch: resolved argv lacks the required --autocompact 200000 ceiling (got --autocompact $RESOLVED_AUTOCOMPACT). unset WORKER_SESSION_CONTEXT and retry, or add '> **Context:** 1m — operator-ruling: <reason>' to $DOC for a sanctioned opt-in; use a chief arm, not a worker, for unsanctioned 1m context." >&2
        exit 2
    fi
    [ "$RESOLVED_AUTOCOMPACT" != "auto" ] || export CHIEF_CONTEXT=1m
fi
[ "$AB_ARM" != "400k" ] || export HEADED_ARM_AB_AUTOCOMPACT=400000
[ "$SONNET_CEILING" != "1" ] || export HEADED_ARM_SONNET_AUTOCOMPACT="$RESOLVED_AUTOCOMPACT"
[ "$OPUS_CEILING" != "1" ] || export HEADED_ARM_OPUS_AUTOCOMPACT="$RESOLVED_AUTOCOMPACT"

TIER_GATE=""
case "$MODEL" in
    claude-opus-*|anthropic/claude-opus-*) TIER_GATE="opus" ;;
    claude-fable-*|anthropic/claude-fable-*) TIER_GATE="fable" ;;
esac
if [ -n "$TIER_GATE" ]; then
    TIER_REASON="$(grep -m1 -E "^> \*\*Tier:\*\* $TIER_GATE — " "$DOC" 2>/dev/null | sed -E "s/^> \*\*Tier:\*\* $TIER_GATE — //")"
    TIER_REASON="$(printf '%s' "$TIER_REASON" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    if [ -z "$TIER_REASON" ]; then
        echo "headed-arm-worker: refusing $TIER_GATE launch: $DOC has no '> **Tier:** $TIER_GATE — <category>: <reason>' line (CLAUDE.md: raise effort before tier). Sanctioned reasons: multi-step design; a FINDING the chief could not verify at Sonnet; a Sonnet worker returned the work as above its tier; a standing operator ruling on model choice. Category tags (exact lowercase): design|unverified-finding|tier-return|operator-ruling." >&2
        exit 2
    fi
    case "$TIER_REASON" in
        *:*) ;;
        *)
            echo "headed-arm-worker: refusing $TIER_GATE launch: $DOC's Tier reason must open with one of the four sanctioned category tags (exact lowercase) followed by ': ' and non-blank free text: design|unverified-finding|tier-return|operator-ruling." >&2
            exit 2
            ;;
    esac
    TIER_CATEGORY="${TIER_REASON%%:*}"
    TIER_REASON="${TIER_REASON#*:}"
    case "$TIER_CATEGORY" in
        design|unverified-finding|tier-return|operator-ruling) ;;
        *)
            echo "headed-arm-worker: refusing $TIER_GATE launch: $DOC's Tier reason must open with one of the four sanctioned category tags (exact lowercase) followed by ': ' and non-blank free text: design|unverified-finding|tier-return|operator-ruling." >&2
            exit 2
            ;;
    esac
    TIER_REASON="$(printf '%s' "$TIER_REASON" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    if [ -z "$TIER_REASON" ]; then
        echo "headed-arm-worker: refusing $TIER_GATE launch: $DOC's Tier reason has category '$TIER_CATEGORY' but no free text after the colon." >&2
        exit 2
    fi
fi

LIVE_TEST_OWN=""
_live_test_line=""
[ ! -r "$DOC" ] || _live_test_line="$(grep -m1 -E '^> \*\*Live test:\*\* jira ' "$DOC")"
if [ -n "$_live_test_line" ]; then
    LIVE_TEST_OWN="$(printf '%s\n' "$_live_test_line" | sed -nE 's/^> \*\*Live test:\*\* jira [^ ]+ own=([^ ]*)( .*)?$/\1/p')"
    _parse_own_keys_re='^(none|[A-Z][A-Z0-9]+-[0-9]+(,[A-Z][A-Z0-9]+-[0-9]+)*)$'
    if ! [[ "$LIVE_TEST_OWN" =~ $_parse_own_keys_re ]]; then
        echo "headed-arm-worker: refusing worker launch: $DOC's Live test line has own=$LIVE_TEST_OWN, which is neither none nor a comma list of KEY-n ticket keys" >&2
        exit 2
    fi
    if [ "$HEADLESS" -eq 1 ]; then
        echo "headed-arm-worker: refusing --headless launch: $DOC carries a '> **Live test:** jira' line; a live-test worker runs headed, so its marker sits in the claude process's own environment" >&2
        exit 2
    fi
    worker_propagate_env HIMMEL_JIRA_LIVE_TEST "$LIVE_TEST_OWN"
fi
unset -v _live_test_line _parse_own_keys_re

EFFORT_REC="$(grep -m1 -E '^> \*\*Effort-record:\*\* ' "$DOC" 2>/dev/null | sed -E 's/^> \*\*Effort-record:\*\* //; s/[[:space:]]+$//')" || EFFORT_REC=""
if [ -n "$EFFORT_REC" ]; then
    EFFORT_WHY=""
    EFFORT_JSON=""
    if [ ! -r "$EFFORT_REC" ]; then
        EFFORT_WHY="record not readable: $EFFORT_REC"
    elif ! EFFORT_JSON="$(node "$HERE/../../lanes/effort-route.mjs" "$EFFORT_REC" 2>&1)"; then
        EFFORT_WHY="effort-route failed: $(printf '%s' "$EFFORT_JSON" | head -n 1)"
    else
        EFFORT_LINE="$(printf '%s' "$EFFORT_JSON" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{process.stdout.write(JSON.parse(s).advisory||"")}catch(e){}})' 2>/dev/null)" || EFFORT_LINE=""
        if [ -n "$EFFORT_LINE" ]; then
            echo "headed-arm-worker: advisory: recommended $EFFORT_LINE; launching WORKER_SESSION_EFFORT=${WORKER_SESSION_EFFORT:-<unset>}" >&2
        else
            EFFORT_WHY="effort-route output not parseable"
        fi
    fi
    [ -z "$EFFORT_WHY" ] || echo "headed-arm-worker: advisory: unavailable ($EFFORT_WHY)" >&2
fi

if [ -n "${WORKER_SESSION_REPO:-}" ]; then
    HEADED_ARM_REPO="$WORKER_SESSION_REPO"
    export HEADED_ARM_REPO
fi

if [ -n "${WORKER_SESSION_SUPPRESS_CR_TRIGGER:-}" ]; then
    worker_propagate_env CR_TRIGGER_SUPPRESS 1
fi

if [ "${WORKER_SESSION_API_LANE:-}" = "on" ]; then
    case "${WORKER_SESSION_API_ACCOUNT:-auto}" in
        [ABCD]|auto) ;;
        *)
            echo "headed-arm-worker: WORKER_SESSION_API_ACCOUNT must be A, B, C, D or auto" >&2
            exit 2
            ;;
    esac
    worker_propagate_env HIMMEL_API_LANE on
fi
if [ "${WORKER_SESSION_API_LANE:-}" = "on" ] && [ -n "${WORKER_SESSION_API_ACCOUNT:-}" ]; then
    worker_propagate_env HIMMEL_API_ACCOUNT "$WORKER_SESSION_API_ACCOUNT"
elif [ "${WORKER_SESSION_API_LANE:-}" = "on" ]; then
    worker_propagate_env HIMMEL_API_ACCOUNT auto
fi

if [ "$READONLY_ROLE" -ne 1 ] && [ "$READINESS" -eq 0 ]; then
    worker_propagate_env IMPL_GUARD_OK 1
    worker_propagate_env INLINE_IMPL_OK 1
fi
worker_propagate_env HIMMEL_CONSOLE_LEG 1
# shellcheck source=../../lib/worker-identity.sh
. "$HERE/../../lib/worker-identity.sh"
HOLD_KEY="" HOLD_DOC="" HOLD_LABEL=""
if [ "$RELAY" -eq 0 ] && [ "$READONLY_ROLE" -eq 0 ]; then
    if [[ "$(basename -- "$DOC")" =~ ([A-Z][A-Z0-9]*-[0-9]+) ]]; then
        HOLD_KEY="${BASH_REMATCH[1]}"
        HOLD_DOC="$DOC"
        case "$HOLD_DOC" in /*) ;; *) HOLD_DOC="$PWD/$HOLD_DOC" ;; esac
        HOLD_LABEL="$(worker_label "$DOC")"
        worker_propagate_env HIMMEL_HOLD_KEY "$HOLD_KEY"
        worker_propagate_env HIMMEL_HOLD_DOC "$HOLD_DOC"
        worker_propagate_env HIMMEL_HOLD_LABEL "$HOLD_LABEL"
    fi
    [ -z "${WRITE_HOLD_OK:-}" ] || worker_propagate_env WRITE_HOLD_OK "$WRITE_HOLD_OK"
fi
[ "$JUDGE" -eq 1 ] && worker_propagate_env HIMMEL_CONSOLE_JUDGE 1
if [ "$JUDGE" -eq 1 ]; then
    case "$_judge_doc" in /*) worker_propagate_env HIMMEL_CONSOLE_JUDGE_DOC "$_judge_doc" ;; esac
    [ -n "$_judge_qid" ] && worker_propagate_env HIMMEL_CONSOLE_JUDGE_QID "$_judge_qid"
fi
if [ "$RM" -eq 1 ]; then
    worker_propagate_env HIMMEL_RELEASE_MANAGER 1
    case "$_rm_doc" in /*) worker_propagate_env HIMMEL_RM_DOC "$_rm_doc" ;; esac
    worker_propagate_env HIMMEL_RM_RELEASE "$RM_RELEASE"
fi
_chief_name_ok() {
    case "$1" in
        ''|.|..|*[!A-Za-z0-9._-]*) return 1 ;;
        *) return 0 ;;
    esac
}
worker_env_drop_token HIMMEL_CONSOLE_NAME
_chief_explicit=""
if [ -n "$CHIEF_FLAG" ]; then
    CHIEF_NAME="$CHIEF_FLAG"; _chief_explicit="$CHIEF_FLAG"
elif _chief_name_ok "${HIMMEL_CONSOLE_NAME:-}"; then
    CHIEF_NAME="$HIMMEL_CONSOLE_NAME"; _chief_explicit="$HIMMEL_CONSOLE_NAME"
else
    CHIEF_NAME=""
    # shellcheck source=../../lib/session-name.sh
    # shellcheck disable=SC1091
    if . "$HERE/../../lib/session-name.sh" 2>/dev/null; then
        _detected_chief_name="$(current_session_name 2>/dev/null)" || _detected_chief_name=""
        _chief_name_ok "$_detected_chief_name" && CHIEF_NAME="$_detected_chief_name"
        unset -v _detected_chief_name
    fi
fi
if [ -n "$CHIEF_NAME" ]; then
    worker_propagate_env HIMMEL_CONSOLE_NAME "$CHIEF_NAME"
else
    unset HIMMEL_CONSOLE_NAME
fi
BUS_CHIEF="$CHIEF_NAME"
_LR_CHIEF="$CHIEF_NAME"
if [ "$RELAY" -eq 0 ] && [ "$READONLY_ROLE" -eq 0 ] && [ -f "$DOC" ] && [ -r "$DOC" ]; then
    _cc_refuse() {
        _launch_refusal_note chief-mismatch "$1"
        echo "headed-arm-worker: refusing launch: $1" >&2
        exit 2
    }
    _cc_lib="$(dirname "$0")/../../lib"
    _cc_letter_re='[0-9]{4}-[0-9]{2}-[0-9]{2}([A-Z]+)-'
    # shellcheck disable=SC2016  # the backticks are literal brief text
    _cc_nonce="$(sed -n 's/^> \*\*RETASK:\*\* your nonce is `\([^`]*\)`.*/\1/p' "$DOC" | head -1)"
    _cc_launch_letter=""
    if [[ "$_chief_explicit" =~ $_cc_letter_re ]]; then _cc_launch_letter="${BASH_REMATCH[1]}"; fi
    [ "$REWRITE_CHIEF" -eq 0 ] || [ -n "$_chief_explicit" ] || _cc_refuse "--rewrite-chief: no explicit launching chief (pass --chief <name>) for $DOC"
    _cc_rc=0
    _cc_chain="$(python3 -I -B -c 'import sys
sys.path.insert(0, sys.argv[1])
import transcript_deliveries as t
print("\n".join(t.chief_names(open(sys.argv[2], encoding="utf-8").read())))' "$_cc_lib" "$DOC" 2>/dev/null)" || _cc_rc=$?
    [ "$_cc_rc" -eq 0 ] || _cc_refuse "$DOC: cannot read the chief chain"
    _cc_brief="$(printf '%s\n' "$_cc_chain" | tail -n 1)"
    if [ -z "$_cc_brief" ]; then
        _cc_head="$(sed '/^## Results/q' "$DOC")"
        case "$_cc_head" in
            *'your chief is'*) _cc_refuse "$DOC has a chief clause the launcher cannot read" ;;
        esac
        echo "headed-arm-worker: note: chief check skipped (no chief clause)" >&2
    elif [ -z "$_chief_explicit" ]; then
        echo "headed-arm-worker: note: chief check skipped (no explicit launching chief)" >&2
    elif [ "$_cc_brief" = "$_chief_explicit" ]; then
        if [ -n "$_cc_launch_letter" ] && [ -n "$_cc_nonce" ] && [ "${_cc_nonce%%-*}" != "$_cc_launch_letter" ]; then
            echo "headed-arm-worker: note: $DOC's nonce letter ${_cc_nonce%%-*} differs from the launcher's $_cc_launch_letter" >&2
        fi
    elif [ "$REWRITE_CHIEF" -eq 0 ]; then
        _cc_refuse "$DOC names chief $_cc_brief, the launcher is $_chief_explicit"
    else
        # shellcheck source=../../lib/worker-identity.sh
        . "$(dirname "$0")/../../lib/worker-identity.sh"
        [ ! -L "$DOC" ] || _cc_refuse "--rewrite-chief: $DOC is a symlink"
        ! worker_doc_has_run "$DOC" || _cc_refuse "--rewrite-chief: $DOC has already run (a resumed worker keeps its token)"
        [ -n "$_cc_nonce" ] || _cc_refuse "--rewrite-chief: $DOC has no RETASK line"
        _cc_rest="${_cc_nonce#*-}"; _cc_tail="${_cc_rest##*-}"
        case "$_cc_nonce" in *-*-*) ;; *) _cc_refuse "--rewrite-chief: the nonce $_cc_nonce in $DOC has no <letter>-<middle>-<8 hex> shape" ;; esac
        { [ "${#_cc_tail}" -eq 8 ] && case "$_cc_tail" in *[!0-9a-f]*) false ;; *) true ;; esac; } \
            || _cc_refuse "--rewrite-chief: the nonce $_cc_nonce in $DOC does not end in 8 hex"
        _cc_new_letter="${_cc_launch_letter:-${_cc_nonce%%-*}}"
        _cc_hex="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
        [ "${#_cc_hex}" -eq 8 ] || _cc_refuse "--rewrite-chief: could not read 4 random bytes for the new nonce"
        _cc_new_nonce="$_cc_new_letter-${_cc_rest%-*}-$_cc_hex"
        if [ "$DRY_RUN" -eq 1 ]; then
            echo "would rewrite chief $_cc_brief to $_chief_explicit"
        else
            _cc_tmp="$(mktemp "$(dirname "$DOC")/.rewrite-chief.XXXXXX")" || _cc_refuse "--rewrite-chief: cannot create a temp file beside $DOC"
            # shellcheck disable=SC2016  # the python source is one literal argument
            if python3 -I -B -c 'import re, shutil, sys
sys.path.insert(0, sys.argv[1])
import transcript_deliveries as t
doc, old, new, onon, nnon, out = sys.argv[2:8]
lines = open(doc, encoding="utf-8", newline="").read().splitlines(True)
in_results = False
clause_done = False
for i, line in enumerate(lines):
    if re.match(r"^## Results(\s|$)", line):
        in_results = True
    if not in_results:
        line = line.replace(onon, nnon)
    if not clause_done and not line.startswith("> | ") and t.CHIEF_CLAUSE_RE.search(line):
        line = line.replace("your chief is **`%s`**" % old, "your chief is **`%s`**" % new, 1)
        clause_done = True
    lines[i] = line
open(out, "w", encoding="utf-8", newline="").write("".join(lines))
shutil.copymode(doc, out)' "$_cc_lib" "$DOC" "$_cc_brief" "$_chief_explicit" "$_cc_nonce" "$_cc_new_nonce" "$_cc_tmp" && mv -f "$_cc_tmp" "$DOC"; then  # prim-ok: renamed over the same path so the queue-lock path never changes
                _cc_msg="rewrote chief $_cc_brief to $_chief_explicit; new RETASK nonce $_cc_new_nonce (record it in the chief doc's Live state)"
                echo "$_cc_msg"
                [ -z "$LOG" ] || echo "$_cc_msg" >> "$LOG"
            else
                rm -f "$_cc_tmp"
                _cc_refuse "--rewrite-chief: could not rewrite $DOC"
            fi
        fi
    fi
    unset -f _cc_refuse
    unset -v _cc_lib _cc_letter_re _cc_nonce _cc_launch_letter _cc_rc _cc_chain _cc_brief _cc_head _cc_rest _cc_tail _cc_new_letter _cc_hex _cc_new_nonce _cc_tmp _cc_msg
fi
unset -v _chief_explicit
for _worker_bus_var in $(compgen -v HIMMEL_BUS_); do
    unset -v "$_worker_bus_var"
done
unset -v _worker_bus_var HEADED_ARM_BUS
worker_env_drop_prefix HIMMEL_BUS_
worker_env_drop_token HEADED_ARM_BUS
unset -v CHIEF_NAME
unset -f _chief_name_ok
case "$CONTEXT_GUARD" in
    ''|none) CONTEXT_GUARD="" ;;
    compact|handoff) ;;
    *)
        echo "headed-arm-worker: --context-guard / HIMMEL_WORKER_SESSION_CONTEXT_MODE must be compact or handoff, or none for off (got ${CONTEXT_GUARD})" >&2
        exit 2
        ;;
esac
worker_env_drop_token HIMMEL_WORKER_SESSION_CONTEXT_MODE
if [ -n "$CONTEXT_GUARD" ]; then
    worker_propagate_env HIMMEL_WORKER_SESSION_CONTEXT_MODE "$CONTEXT_GUARD"
else
    unset -v HIMMEL_WORKER_SESSION_CONTEXT_MODE
fi
unset -v CONTEXT_GUARD
worker_env_drop_token HIMMEL_WORKER_SESSION_AUTOCOMPACT
worker_propagate_env HIMMEL_WORKER_SESSION_AUTOCOMPACT "$RESOLVED_AUTOCOMPACT"
if [ "$SONNET_CEILING" = "1" ] && [ -n "$SONNET_SHARE" ]; then
    worker_propagate_env HIMMEL_WORKER_SESSION_CONTEXT_SHARE "$SONNET_SHARE"
fi
if [ "$OPUS_CEILING" = "1" ] && [ -n "$OPUS_SHARE" ]; then
    worker_propagate_env HIMMEL_WORKER_SESSION_CONTEXT_SHARE "$OPUS_SHARE"
fi
[ "$READONLY_ROLE" -eq 1 ] && worker_propagate_env HIMMEL_READ_CLAMP_LINES 4000
[ "$RELAY" -eq 1 ] && worker_propagate_env HIMMEL_CONSOLE_RELAY 1
export HEADED_ARM_REQUIRED_AUTOCOMPACT="$RESOLVED_AUTOCOMPACT"

if [ "$LANE" = "native" ]; then
    EFFORT_SOURCE=""
    PRESET_EFFORT=""
    PRESET_EFFORT_SET=0
    set -f
    for _effort_tok in ${HEADED_ARM_LAUNCHER_ENV:-}; do
        case "$_effort_tok" in
            CLAUDE_CODE_EFFORT_LEVEL=*) PRESET_EFFORT="${_effort_tok#*=}"; PRESET_EFFORT_SET=1 ;;
        esac
    done
    set +f
    AMBIENT_EFFORT=""
    if [ -z "$EFFORT_ROLE_SOURCE" ]; then
        AMBIENT_EFFORT="${CLAUDE_CODE_EFFORT_LEVEL:-}"
        unset CLAUDE_CODE_EFFORT_LEVEL
    fi
    NATIVE_EFFORT_FLAG=""
    _role_effort=""
    [ -z "$EFFORT_ROLE_SOURCE" ] || _role_effort="${CLAUDE_CODE_EFFORT_LEVEL:-}"
    case "$_role_effort" in
        '' | low | medium | high | xhigh | max) ;;
        *) echo "headed-arm-worker: WARNING: $EFFORT_ROLE_SOURCE effort '$_role_effort' is not low, medium, high, xhigh or max; it is ignored" >&2; _role_effort=""; unset CLAUDE_CODE_EFFORT_LEVEL ;;
    esac
    if [ -n "$_role_effort" ]; then
        EFFORT_SOURCE="$EFFORT_ROLE_SOURCE"
        NATIVE_EFFORT_FLAG="$_role_effort"
    else
        case "${WORKER_SESSION_EFFORT:-}" in
            low | medium | high | xhigh | max)
                EFFORT_SOURCE="WORKER_SESSION_EFFORT"
                NATIVE_EFFORT_FLAG="$WORKER_SESSION_EFFORT"
                ;;
        esac
    fi
    if [ -z "$EFFORT_SOURCE" ]; then
        LANES_JSON="${HEADED_ARM_WORKER_LANES_JSON:-$HERE/../../lanes/lanes.json}"
        if [ -f "$LANES_JSON" ]; then
            NATIVE_EFFORT="$(jq -r --arg model "$MODEL" '
                [ .lanes[]? | select(.class == "claude-tier") | . as $lane
                  | select($lane.id == $model or ($model | startswith("claude-" + $lane.id + "-")))
                  | $lane.effort ] | first // empty
            ' "$LANES_JSON" 2>/dev/null)"
            case "$NATIVE_EFFORT" in
                low | medium | high | xhigh | max)
                    EFFORT_SOURCE="lanes.json"
                    NATIVE_EFFORT_FLAG="$NATIVE_EFFORT"
                    ;;
            esac
        fi
    fi
    if [ "$PRESET_EFFORT_SET" -eq 1 ]; then
        EFFORT_SOURCE="HEADED_ARM_LAUNCHER_ENV"
        EFFORT_SHOWN="$PRESET_EFFORT"
        NATIVE_EFFORT_FLAG="$PRESET_EFFORT"
    else
        EFFORT_SHOWN="$NATIVE_EFFORT_FLAG"
    fi
    [ -z "$EFFORT_SOURCE" ] || echo "headed-arm-worker: effort=$EFFORT_SHOWN source=$EFFORT_SOURCE" >&2
    if [ -n "$AMBIENT_EFFORT" ]; then
        if [ -n "$EFFORT_SOURCE" ]; then
            echo "headed-arm-worker: ignored an inherited effort (CLAUDE_CODE_EFFORT_LEVEL, value $AMBIENT_EFFORT); effort=$EFFORT_SHOWN source=$EFFORT_SOURCE" >&2
        else
            echo "headed-arm-worker: ignored an inherited effort (CLAUDE_CODE_EFFORT_LEVEL, value $AMBIENT_EFFORT); effort=settings source=none" >&2
        fi
    fi
    EFFORT_ASKED=""
    case "${WORKER_SESSION_EFFORT:-}" in
        low | medium | high | xhigh | max) EFFORT_ASKED="$WORKER_SESSION_EFFORT" ;;
    esac
    case "$NATIVE_EFFORT_FLAG" in
        '' | low | medium | high | xhigh | max) ;;
        *) echo "headed-arm-worker: WARNING: effort '$NATIVE_EFFORT_FLAG' is not low, medium, high, xhigh or max; the launch passes no --effort flag" >&2; NATIVE_EFFORT_FLAG="" ;;
    esac
    EFFORT_EFFECTIVE="$NATIVE_EFFORT_FLAG"
    if [ -n "$EFFORT_ASKED" ] && [ "$EFFORT_SOURCE" != "HEADED_ARM_LAUNCHER_ENV" ] && [ "$EFFORT_SOURCE" != "consult" ] && [ "$EFFORT_SOURCE" != "judge" ] && [ "$EFFORT_SOURCE" != "release-manager" ] && [ "$EFFORT_EFFECTIVE" != "$EFFORT_ASKED" ]; then
        echo "headed-arm-worker: refusing launch: asked effort=$EFFORT_ASKED (WORKER_SESSION_EFFORT) but the worker would run effort=$EFFORT_EFFECTIVE (source=${EFFORT_SOURCE:-none}); set HEADED_ARM_LAUNCHER_ENV=CLAUDE_CODE_EFFORT_LEVEL=$EFFORT_EFFECTIVE if that is intended" >&2
        exit 2
    fi
    if [ -n "$EFFORT_EFFECTIVE" ] && command -v jq >/dev/null 2>&1; then
        _pin_win_f=""; _pin_win_v=""
        for _pin_f in "${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}/settings.json" "${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}/settings.local.json" \
            "${WORKER_SESSION_REPO:-${HEADED_ARM_REPO:-$HERE/../../..}}/.claude/settings.json" "${WORKER_SESSION_REPO:-${HEADED_ARM_REPO:-$HERE/../../..}}/.claude/settings.local.json"; do
            [ -r "$_pin_f" ] || continue
            _pin_v="$(jq -r '(.env // {}) | if type == "object" and has("CLAUDE_CODE_EFFORT_LEVEL") then (.CLAUDE_CODE_EFFORT_LEVEL | tostring) else empty end' "$_pin_f" 2>/dev/null)" || continue # swallow-ok: an unreadable or non-JSON settings file pins nothing
            if [ -n "$_pin_v" ]; then _pin_win_f="$_pin_f"; _pin_win_v="$_pin_v"; fi
        done
        if [ -n "$_pin_win_v" ] && [ "$_pin_win_v" != "$EFFORT_EFFECTIVE" ]; then
            if [ -n "$PROFILE" ] && [ "$NO_PROFILE" -eq 0 ]; then
                echo "headed-arm-worker: WARNING: $_pin_win_f pins $_pin_win_v in its env block (CLAUDE_CODE_EFFORT_LEVEL); the leg settings file's empty key overrides that pin, so the worker runs at the asked effort=$EFFORT_EFFECTIVE (remove the pin; doctor C90 reports it)" >&2
            else
                echo "headed-arm-worker: WARNING: $_pin_win_f pins $_pin_win_v in its env block (CLAUDE_CODE_EFFORT_LEVEL), which overrides the asked effort=$EFFORT_EFFECTIVE; the worker will run at $_pin_win_v (remove the pin; doctor C90 reports it)" >&2
            fi
        fi
    fi
    if [ -n "$NATIVE_EFFORT_FLAG" ]; then
        unset CLAUDE_CODE_EFFORT_LEVEL
        worker_env_drop_token CLAUDE_CODE_EFFORT_LEVEL
        worker_propagate_env WORKER_SESSION_EFFORT_FLAG "$NATIVE_EFFORT_FLAG"
        worker_propagate_env HIMMEL_ROUTE_EFFORT_FIELD 1
        if [ "$JUDGE" -eq 1 ] || [ "$RM" -eq 1 ]; then worker_propagate_env HIMMEL_VERDICT_EFFORT "$NATIVE_EFFORT_FLAG"; fi
    fi
    _route_ticket=""
    [[ "$NAME" =~ ^([A-Za-z][A-Za-z0-9]*-[0-9]+) ]] && _route_ticket="${BASH_REMATCH[1]}"
    if [ -n "$_route_ticket" ]; then
        _route_leg="${NAME#"$_route_ticket"-}"
        worker_propagate_env HIMMEL_ROUTE_TICKET "$_route_ticket"
        [ "$_route_leg" = "$NAME" ] || worker_propagate_env HIMMEL_ROUTE_LEG "${_route_leg%%-*}"
    fi
    _route_files=""
    if [ -f "$DOC" ]; then
        _route_files="$(awk '
            /^> \*\*Writes:\*\*/ { sub(/^> \*\*Writes:\*\*/, ""); printf "%s ", $0; on = 1; next }
            on && /^> / && !/^> \*\*/ { sub(/^> /, ""); printf "%s ", $0; next }
            on { exit }
        ' "$DOC" | tr -s ' ,`\t' '\n' | grep -v '^$' | paste -sd, - || true)"
    fi
    if [ -n "$_route_files" ] && [ "$_route_files" != "none,named" ]; then
        if _route_facts="$(node "$HERE/../../lanes/route.mjs" facts --files "$_route_files" --repo "${HEADED_ARM_REPO:-$HERE/../../..}")" \
            && _route_trust="$(printf '%s' "$_route_facts" | jq -er '.trust')" \
            && _route_class="$(printf '%s' "$_route_facts" | jq -er '.class // ""')"; then
            worker_propagate_env HIMMEL_ROUTE_TRUST "$_route_trust"
            [ -z "$_route_class" ] || worker_propagate_env HIMMEL_ROUTE_CLASS "$_route_class"
        else
            echo "headed-arm-worker: WARNING: route facts failed; the launch goes on with no HIMMEL_ROUTE_TRUST or HIMMEL_ROUTE_CLASS" >&2
        fi
    fi
fi

if [ "$LANE" != "native" ]; then
    worker_env_drop_token WORKER_SESSION_LANE
    worker_env_drop_token CADENCE_USAGE_LANE
    worker_propagate_env WORKER_SESSION_LANE "$LANE"
    worker_propagate_env CADENCE_USAGE_LANE "$LANE_BANK_GATE"
    worker_propagate_env WORKER_SESSION_DOC "$DOC"
fi

if [ "$LANE" = "claudex" ]; then
    LANE_BIN="${LANE_BIN_OVERRIDE:-$HERE/../../$LANE_BIN_NAME}"
    export HEADED_ARM_LAUNCHER="$LANE_BIN"
    worker_propagate_env CLAUDEX_LANE_OK 1
    worker_propagate_env CLAUDE_CODE_EFFORT_LEVEL "${CLAUDE_CODE_EFFORT_LEVEL:-${WORKER_SESSION_EFFORT:-xhigh}}"
    export HEADED_ARM_RECORDER=1
    [ -z "$MODEL" ] && MODEL="gpt-6.1-sol"
    worker_propagate_env CODEX_MODEL "$MODEL"
fi

if [ "$LANE" = "openrouter" ]; then
    OR_MODEL="${MODEL:-anthropic/claude-sonnet-5.5}"
    OR_MODEL="${OR_MODEL%\[1m\]}"
    case "$OR_MODEL" in
        claude-sonnet-5-5) OR_MODEL=anthropic/claude-sonnet-5.5 ;;
        claude-opus-5-5) OR_MODEL=anthropic/claude-opus-5.5 ;;
        claude-fable-5-1) OR_MODEL=anthropic/claude-fable-5.1 ;;
    esac
    case "$OR_MODEL" in
        anthropic/claude-sonnet-5.5) MODEL=sonnet ;;
        anthropic/claude-opus-5.5) MODEL=opus ;;
        anthropic/claude-fable-5.1) MODEL="$OR_MODEL" ;;
        *) echo "headed-arm-worker: unsupported OpenRouter model: $OR_MODEL (no verified 1M slug; Haiku is not a worker tier)" >&2; exit 2 ;;
    esac
    LANE_BIN="${LANE_BIN_OVERRIDE:-$HERE/../../$LANE_BIN_NAME}"
    export HEADED_ARM_LAUNCHER="$LANE_BIN"
    worker_env_drop_token OPENROUTER_MODEL
    worker_propagate_env OPENROUTER_MODEL "$OR_MODEL"
    worker_propagate_env CLAUDE_CODE_EFFORT_LEVEL "${WORKER_SESSION_EFFORT:-medium}"
    export HEADED_ARM_RECORDER=1
fi

if [ "$LANE" = "deepseek" ]; then
    LANE_BIN="${LANE_BIN_OVERRIDE:-$HERE/../../$LANE_BIN_NAME}"
    export HEADED_ARM_LAUNCHER="$LANE_BIN"
    if [ -z "$MODEL" ]; then
        MODEL="$(sed -n -e 's/^export ANTHROPIC_MODEL=\(.*\)$/\1/p' "$LANE_BIN" 2>/dev/null | head -n 1 | sed -e "s/^'\\(.*\\)'\$/\\1/" -e 's/^"\(.*\)"$/\1/')"
        if [ -z "$MODEL" ]; then
            echo "headed-arm-worker: --lane deepseek: no default model (no ANTHROPIC_MODEL export in $LANE_BIN); pass a model" >&2
            exit 2
        fi
    fi
    export HEADED_ARM_RECORDER=1
fi

NATIVE_BLOCK=""
if [ -n "$PROFILE" ]; then
    PROFILES_MJS="${HEADED_ARM_WORKER_PROFILES:-$HERE/../../lanes/plugin-profiles.mjs}"
    WORKER_SESSION_SHIM="${HEADED_ARM_WORKER_SHIM:-$HERE/../../lanes/worker-claude-launcher.sh}"
    if [ "$CONSULT" -eq 1 ]; then
        _consult_shim="$(cd -P "$(dirname "$WORKER_SESSION_SHIM")" 2>/dev/null && pwd -P)/$(basename "$WORKER_SESSION_SHIM")"
        _consult_shim_want="$(cd -P "$HERE/../../lanes" && pwd -P)/worker-claude-launcher.sh"
        if [ "$_consult_shim" != "$_consult_shim_want" ]; then
            echo "headed-arm-worker: --consult refuses HEADED_ARM_WORKER_SHIM=${HEADED_ARM_WORKER_SHIM:-}: only $_consult_shim_want applies the consult's --setting-sources confinement" >&2
            exit 2
        fi
        WORKER_SESSION_SHIM="$_consult_shim"
        unset -v _consult_shim _consult_shim_want
    fi
    if [ "$READINESS" -eq 1 ]; then
        _ready_shim="$(cd -P "$(dirname "$WORKER_SESSION_SHIM")" 2>/dev/null && pwd -P)/$(basename "$WORKER_SESSION_SHIM")"  # swallow-ok: an unresolvable shim never equals the canonical one and refuses
        _ready_shim_want="$(cd -P "$HERE/../../lanes" && pwd -P)/worker-claude-launcher.sh"
        if [ "$_ready_shim" != "$_ready_shim_want" ]; then
            echo "headed-arm-worker: the readiness role refuses HEADED_ARM_WORKER_SHIM=${HEADED_ARM_WORKER_SHIM:-}: only $_ready_shim_want builds its argv" >&2
            exit 2
        fi
        WORKER_SESSION_SHIM="$_ready_shim"
        unset -v _ready_shim _ready_shim_want
    fi
    if [ "$JUDGE" -eq 1 ]; then
        WORKER_SESSION_PREFACE="${HEADED_ARM_WORKER_PREFACE:-$HERE/../../../docs/handover/judge-preface.md}"
    elif [ "$CONSULT" -eq 1 ]; then
        WORKER_SESSION_PREFACE="${HEADED_ARM_WORKER_PREFACE:-$HERE/../../../docs/handover/consult-preface.md}"
    elif [ "$RM" -eq 1 ]; then
        WORKER_SESSION_PREFACE="${HEADED_ARM_WORKER_PREFACE:-$HERE/../../../docs/handover/rm-preface.md}"
    else
        WORKER_SESSION_PREFACE="${HEADED_ARM_WORKER_PREFACE:-$HERE/../../../docs/handover/worker-preface.md}"
        if [ "$LANE_CHANNEL" != "file" ] && [ "$READINESS" -eq 0 ]; then
            NATIVE_BLOCK="$HERE/../../../docs/handover/worker-preface-native.md"
        fi
    fi
    _worker_log_dir="$(cd "$(dirname "$LOG")" && pwd)" || {
        echo "headed-arm-worker: --profile $PROFILE: cannot resolve log directory for $LOG" >&2
        exit 2
    }
    if [ "$READINESS" -eq 1 ]; then
        READINESS_SID="$(cat /proc/sys/kernel/random/uuid 2>/dev/null || uuidgen 2>/dev/null)"  # swallow-ok: no uuid source leaves an empty id, refused by the shape check below
        READINESS_SID="$(printf '%s' "$READINESS_SID" | tr 'A-F' 'a-f')"
        if ! [[ "$READINESS_SID" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
            echo "headed-arm-worker: refusing the readiness role: no session id could be minted" >&2
            exit 2
        fi
        READINESS_ROOT="${XDG_RUNTIME_DIR:+$XDG_RUNTIME_DIR/himmel-readiness}"
        READINESS_ROOT="${READINESS_ROOT:-/tmp/himmel-readiness-$(id -u)}"
        READINESS_ATTEMPT="$READINESS_ROOT/$READINESS_SID"
        PROFILE_SETTINGS="$READINESS_ATTEMPT/leg-settings.json"
    else
        PROFILE_SETTINGS="$_worker_log_dir/$NAME.leg-settings.json"
    fi
    PROFILE_CONTRACT="$_worker_log_dir/$NAME.worker-contract.md"
    for _worker_need in "$PROFILES_MJS" "$WORKER_SESSION_SHIM" "$WORKER_SESSION_PREFACE" ${NATIVE_BLOCK:+"$NATIVE_BLOCK"}; do
        if [ ! -f "$_worker_need" ]; then
            echo "headed-arm-worker: --profile $PROFILE: required file missing: $_worker_need" >&2
            exit 2
        fi
    done
    _worker_resolve_cwd="${HEADED_ARM_REPO:-$HERE/../../..}"
    [ -d "$_worker_resolve_cwd" ] || _worker_resolve_cwd="$HERE"
    if ! PROFILE_JSON="$(cd "$_worker_resolve_cwd" && node "$PROFILES_MJS" "$PROFILE" --lane "$LANE" 2>&1)"; then
        echo "headed-arm-worker: --profile $PROFILE: resolver failed: $PROFILE_JSON" >&2
        exit 2
    fi
    if [ -z "$PROFILE_JSON" ]; then
        echo "headed-arm-worker: --profile $PROFILE: resolver produced no settings JSON" >&2
        exit 2
    fi
    if [ -z "$MAINT_ACTION" ] && printf '%s' "$PROFILE_JSON" | jq -e 'has("env")' >/dev/null 2>&1; then
        echo "headed-arm-worker: refusing a maintainer launch: profile $PROFILE resolves with an env grant but is no row of scripts/handover/chief-kit/maintainer-actions.tsv" >&2
        exit 2
    fi
    if [ -n "$MAINT_ACTION" ]; then
        _maint_want="$(jq -cn --arg a "$MAINT_ACTION" --arg g "$MAINT_GRANTS" '{HIMMEL_MAINTAINER_ACTION: $a} + ([$g | split(" ")[] | select(. != "-" and . != "") | {(.): "1"}] | add // {})')" || exit 2
        if ! printf '%s' "$PROFILE_JSON" | jq -e --argjson w "$_maint_want" '.env == $w' >/dev/null 2>&1; then
            echo "headed-arm-worker: refusing a maintainer launch: the settings env profile $PROFILE resolves to is not exactly what scripts/handover/chief-kit/maintainer-actions.tsv lists for action $MAINT_ACTION ($_maint_want)" >&2
            exit 2
        fi
        unset -v _maint_want
    fi
    READINESS_RESOLVED_JSON="$PROFILE_JSON"
    if [ "$RELAY" -eq 0 ]; then
        if ! PROFILE_JSON="$(printf '%s' "$PROFILE_JSON" | jq '.permissions.deny = ((.permissions.deny // []) + ["EnterWorktree"])')"; then
            echo "headed-arm-worker: --profile $PROFILE: cannot add the EnterWorktree deny to settings JSON" >&2
            exit 2
        fi
    fi
    _worker_handover_dir_norm=""
    if [ -n "${HANDOVER_DIR:-}" ]; then
        _worker_handover_dir_norm="$(cd -P "$HANDOVER_DIR" 2>/dev/null && pwd -P)"
        if [ -z "$_worker_handover_dir_norm" ]; then
            echo "headed-arm-worker: --profile $PROFILE: HANDOVER_DIR is set but is not a directory" >&2
            exit 2
        fi
    fi
    _worker_doc_path=""
    if [ -n "$DOC" ] && _worker_doc_dir="$(cd -P "$(dirname "$DOC")" 2>/dev/null && pwd -P)"; then
        _worker_doc_path="$_worker_doc_dir/$(basename "$DOC")"
        _worker_doc_is_root_or_ancestor=0
        if [ -z "$_worker_handover_dir_norm" ]; then
            _worker_doc_is_root_or_ancestor=1
        elif [ "$_worker_doc_dir" = "$_worker_handover_dir_norm" ]; then
            _worker_doc_is_root_or_ancestor=1
        else
            case "$_worker_handover_dir_norm" in
                "$_worker_doc_dir"/*)
                    _worker_doc_is_root_or_ancestor=1
                    ;;
            esac
        fi
        if [ "$_worker_doc_is_root_or_ancestor" -eq 1 ]; then
            echo "headed-arm-worker: --profile $PROFILE: worker doc directory ($_worker_doc_dir) is the handover root or an ancestor of it, or HANDOVER_DIR could not be resolved - skipping additionalDirectories grant for it" >&2
        elif [ "$CONSULT" -eq 1 ]; then
            :
        elif ! PROFILE_JSON="$(printf '%s' "$PROFILE_JSON" | jq --arg dir "$_worker_doc_dir" \
            '.permissions.additionalDirectories = ((.permissions.additionalDirectories // []) + [$dir])')"; then
            echo "headed-arm-worker: --profile $PROFILE: cannot add the worker doc's directory to additionalDirectories" >&2
            exit 2
        fi
    fi
    unset -v _worker_doc_is_root_or_ancestor
    if [ "$RELAY" -eq 0 ] && [ -n "$_worker_handover_dir_norm" ]; then
        if ! PROFILE_JSON="$(printf '%s' "$PROFILE_JSON" | jq --arg dir "$_worker_handover_dir_norm" \
            '.permissions.deny = ((.permissions.deny // []) + (["Edit"] | map(. + "(/" + $dir + "/.locks/**)")))')"; then
            echo "headed-arm-worker: --profile $PROFILE: cannot add the .locks deny to settings JSON" >&2
            exit 2
        fi
    fi
    if [ "$RELAY" -eq 0 ] && [ "$READONLY_ROLE" -eq 0 ] && [ -n "$_worker_doc_path" ]; then
        if ! PROFILE_JSON="$(printf '%s' "$PROFILE_JSON" | jq --arg doc "$_worker_doc_path" \
            '.permissions.allow = ((.permissions.allow // []) + ["Edit(/" + $doc + ")"])')"; then
            echo "headed-arm-worker: --profile $PROFILE: cannot add the handover-doc Edit allow to settings JSON" >&2
            exit 2
        fi
    fi
    if [ "$CONSULT" -eq 1 ]; then
        case "$_worker_doc_path/" in
            "$CONSULT_REPO_CANON"/*)
                echo "headed-arm-worker: --consult: the consult doc ($_worker_doc_path) is inside the repo ($CONSULT_REPO_CANON), which the sandbox always write-denies: put the doc under the handover root" >&2
                exit 2
                ;;
        esac
        _cs_home="${CONSULT_SETTINGS_HOME:-$HOME}"
        _CS_SAFE_SANDBOX='["sandbox.enabled","sandbox.failIfUnavailable"]'
        case "$(uname -s)" in
            Darwin) _cs_managed="${CONSULT_MANAGED_SETTINGS:-/Library/Application Support/ClaudeCode/managed-settings.json}" ;;
            *) _cs_managed="${CONSULT_MANAGED_SETTINGS:-/etc/claude-code/managed-settings.json}" ;;
        esac
        _cs_roots="$CONSULT_REPO_CANON"
        # shellcheck source=scripts/lib/git-clean.sh
        . "$HERE/../../lib/git-clean.sh"
        git_env_scrub
        _cs_top="$(git -C "$CONSULT_REPO_CANON" rev-parse --show-toplevel 2>/dev/null)" || _cs_top=""
        _cs_gc="$(git -C "$CONSULT_REPO_CANON" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || _cs_gc=""
        [ -n "$_cs_top" ] && _cs_roots="$_cs_roots
$_cs_top"
        [ -n "$_cs_gc" ] && _cs_roots="$_cs_roots
$(dirname "$_cs_gc")"
        _cs_files="$_cs_managed
$_cs_home/.claude/remote-settings.json
${CLAUDE_CONFIG_DIR:-/nonexistent}/remote-settings.json"
        for _cs_d in "$(dirname "$_cs_managed")"/managed-settings.d/*.json; do
            _cs_files="$_cs_files
$_cs_d"
        done
        _cs_user="$_cs_home/.claude/settings.json"
        [ -n "${CLAUDE_CONFIG_DIR:-}" ] && [ "$CLAUDE_CONFIG_DIR" != "$_cs_home/.claude" ] && _cs_user="$_cs_user
$CLAUDE_CONFIG_DIR/settings.json"
        _cs_seen=""; _cs_proj=""; _cs_local=""
        while IFS= read -r _cs_r; do
            [ -n "$_cs_r" ] || continue
            case "
$_cs_seen
" in *"
$_cs_r
"*) continue ;; esac
            _cs_seen="$_cs_seen
$_cs_r"
            _cs_proj="$_cs_proj
$_cs_r/.claude/settings.json"
            _cs_local="$_cs_local
$_cs_r/.claude/settings.local.json"
        done <<EOF_CS_ROOTS
$_cs_roots
EOF_CS_ROOTS
        _cs_carry=()
        while IFS= read -r _cs_f; do
            [ -f "$_cs_f" ] || continue
            if ! jq -e 'type == "object"' "$_cs_f" >/dev/null 2>&1; then
                echo "headed-arm-worker: --consult: cannot parse $_cs_f, so its hooks and deny rules cannot be carried into the consult: fix or remove it" >&2
                exit 2
            fi
            _cs_carry+=("$_cs_f")
        done <<EOF_CS_CARRY
$_cs_user$_cs_proj$_cs_local
EOF_CS_CARRY
        if ! _cs_carried="$(jq -n '[inputs] | {
              hooks: (reduce (.[] | (.hooks // {}) | to_entries[]) as $h ({}; .[$h.key] = ((.[$h.key] // []) + $h.value))),
              deny: [.[] | (.permissions.deny // [])[]],
              ask: [.[] | (.permissions.ask // [])[]],
              env: (reduce .[] as $s ({}; . + ($s.env // {})) | with_entries(select(.key | startswith("CLAUDE_") | not)))}' \
              ${_cs_carry[@]+"${_cs_carry[@]}"} </dev/null 2>/dev/null)"; then
            echo "headed-arm-worker: --consult: cannot carry the hooks, deny rules and env of: ${_cs_carry[*]-} (a hooks, permissions or env key of the wrong type): fix it" >&2
            exit 2
        fi
        while IFS= read -r _cs_f; do
            [ -f "$_cs_f" ] || continue
            if ! _cs_n="$(jq -r --argjson safe "$_CS_SAFE_SANDBOX" '
                first(
                  ((.permissions.allow // [])[] | select(type == "string" and test("^(Edit|Write|NotebookEdit)(\\(|$)")) | "permissions.allow rule " + .),
                   (if ((.permissions.additionalDirectories // []) | length) > 0 then "permissions.additionalDirectories" else empty end),
                   ((.sandbox // {}) as $sb | $sb | paths(type != "object") as $p
                    | ($p | map(tostring) | join(".")) as $j
                    | select(($safe | index("sandbox." + $j)) == null or ($sb | getpath($p)) != true)
                    | "sandbox." + $j)
                ) // empty' "$_cs_f" 2>/dev/null)"; then
                echo "headed-arm-worker: --consult: cannot parse $_cs_f, so it cannot be shown not to widen the sandbox: fix or remove it" >&2
                exit 2
            fi
            if [ -n "$_cs_n" ]; then
                echo "headed-arm-worker: --consult: managed scope $_cs_f carries $_cs_n, which still loads under --setting-sources, merges into the consult's sandbox and would widen it: remove or scope it" >&2
                exit 2
            fi
            if ! _cs_n="$(jq -r '
                first(
                  ((.env.CLAUDE_CODE_SUBPROCESS_ENV_SCRUB // empty) | tostring | ascii_downcase
                    | select(. != "" and . != "0" and . != "false") | "env.CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"),
                  ((.permissions.defaultMode // empty) | select(. == "bypassPermissions" or . == "acceptEdits")
                    | "permissions.defaultMode " + .),
                  ((.. | objects | keys[] | select(. == "policyHelper" or . == "policyHelpers"))
                    | "key " + .)
                ) // empty' "$_cs_f" 2>/dev/null)"; then
                echo "headed-arm-worker: --consult: cannot parse $_cs_f, so it cannot be shown not to widen the sandbox: fix or remove it" >&2
                exit 2
            fi
            if [ -n "$_cs_n" ]; then
                echo "headed-arm-worker: --consult: managed scope $_cs_f carries $_cs_n, which the consult's own settings cannot override and would widen the sandbox or its permissions" >&2
                exit 2
            fi
        done <<EOF_CS_FILES
$_cs_files
EOF_CS_FILES
        for _cs_f in "$_cs_home/.claude.json" "${CLAUDE_CONFIG_DIR:-/nonexistent}/.claude.json"; do
            [ -f "$_cs_f" ] || continue
            if ! _cs_n="$(jq -r '(.env.CLAUDE_CODE_SUBPROCESS_ENV_SCRUB // empty) | tostring | ascii_downcase
                | select(. != "" and . != "0" and . != "false")' "$_cs_f" 2>/dev/null)"; then
                echo "headed-arm-worker: --consult: cannot parse $_cs_f, so it cannot be shown not to turn on env scrub: fix or remove it" >&2
                exit 2
            fi
            if [ -n "$_cs_n" ]; then
                echo "headed-arm-worker: --consult: $_cs_f sets env.CLAUDE_CODE_SUBPROCESS_ENV_SCRUB, whose sandbox adds write roots (/home /tmp /var ...): remove it" >&2
                exit 2
            fi
        done
        unset -v _cs_f _CS_SAFE_SANDBOX _cs_n _cs_d _cs_r _cs_roots _cs_top _cs_gc _cs_files _cs_home _cs_managed _cs_user _cs_seen _cs_proj _cs_local _cs_carry
        if [ -L "$DOC" ]; then
            echo "headed-arm-worker: --consult: the consult doc must not be a symlink ($DOC): the sandbox binds the resolved file" >&2
            exit 2
        fi
        if [ -z "$_worker_doc_path" ]; then
            echo "headed-arm-worker: --consult: cannot resolve the consult doc path for $DOC" >&2
            exit 2
        fi
        if ! PROFILE_JSON="$(printf '%s' "$PROFILE_JSON" | jq --arg doc "$_worker_doc_path" --arg repo "$CONSULT_REPO_CANON" --argjson c "$_cs_carried" \
            '.hooks = (reduce ((.hooks // {}) | to_entries[]) as $h ($c.hooks; .[$h.key] = ((.[$h.key] // []) + $h.value)))
             | .permissions.deny = ((.permissions.deny // []) + $c.deny + ["Edit","Write","NotebookEdit"] | unique)
             | if ($c.ask | length) > 0 then .permissions.ask = ((.permissions.ask // []) + $c.ask | unique) else . end
             | .permissions.allow = ["Bash(bash scripts/handover/chief-kit/append-results.sh " + $doc + ":*)"]
             | del(.permissions.additionalDirectories)
             | .permissions.defaultMode = "auto"
             | .env = ($c.env + (.env // {}) + {CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: "0"})
             | .sandbox = {enabled: true, failIfUnavailable: true, allowUnsandboxedCommands: false,
                           autoAllowBashIfSandboxed: false,
                           filesystem: {allowWrite: [$doc], denyWrite: [$repo]}}')"; then
            echo "headed-arm-worker: --consult: cannot build the read-only envelope in settings JSON" >&2
            exit 2
        fi
        unset -v _cs_carried
    fi
    unset -v _worker_doc_path _worker_handover_dir_norm
    if [ "$LANE" = "native" ]; then
        if [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "$XDG_RUNTIME_DIR" ]; then
            _restore_base="$XDG_RUNTIME_DIR" _restore_leaf="himmel-restore"
        else
            _restore_base="/tmp" _restore_leaf="himmel-restore-$(id -u)"
        fi
        if ! _restore_base="$(cd "$_restore_base" && pwd -P)"; then
            echo "headed-arm-worker: --profile $PROFILE: cannot resolve the restore base $_restore_base" >&2
            exit 2
        fi
        WORKER_RESTORE_DIR="$_restore_base/$_restore_leaf/$NAME"
        _restore_doc="$(cd "$(dirname "$DOC")" 2>/dev/null && pwd -P)" || _restore_doc="$(dirname "$DOC")" # swallow-ok: a dry run may name a doc that does not exist
        _restore_doc="$_restore_doc/$(basename "$DOC")"
        _worker_contract_cmd="$(printf 'python3 -I %q --doc %q' "$(cd "$HERE/.." && pwd -P)/compact-restore.py" "$_restore_doc")"
        if ! PROFILE_JSON="$(printf '%s' "$PROFILE_JSON" | jq --arg cmd "$_worker_contract_cmd" --arg rule "Read(/$WORKER_RESTORE_DIR/**)" \
            '.hooks.SessionStart = ((.hooks.SessionStart // []) + [{matcher:"compact", hooks:[{type:"command", command:$cmd, timeout:60}]}])
             | .permissions.allow = ((.permissions.allow // []) + [$rule])')"; then
            echo "headed-arm-worker: --profile $PROFILE: cannot add compact-hook to settings JSON" >&2
            exit 2
        fi
        unset -v _restore_base _restore_leaf _restore_doc
        if [ "$CONSULT" -eq 0 ]; then
            _worker_ttl_cmd="$(printf 'bash %q' "$(cd "$HERE/../../hooks" && pwd)/guard-worker-cache-ttl.sh")"
            if ! PROFILE_JSON="$(printf '%s' "$PROFILE_JSON" | jq --arg cmd "$_worker_ttl_cmd" \
                '.hooks.Stop = ((.hooks.Stop // []) + [{hooks:[{type:"command", command:$cmd, timeout:10}]}])')"; then
                echo "headed-arm-worker: --profile $PROFILE: cannot add cache-TTL Stop hook to settings JSON" >&2
                exit 2
            fi
        fi
        if [ -n "$NATIVE_EFFORT_FLAG" ] && ! PROFILE_JSON="$(printf '%s' "$PROFILE_JSON" | jq '.env = ((.env // {}) + {CLAUDE_CODE_EFFORT_LEVEL: ""})')"; then
            echo "headed-arm-worker: --profile $PROFILE: cannot add the empty effort key to settings JSON" >&2
            exit 2
        fi
    fi
    if [ "$READINESS" -eq 1 ]; then
        PROFILE_JSON="$READINESS_RESOLVED_JSON"
        worker_propagate_env WORKER_SESSION_PROFILE_READINESS 1
        worker_propagate_env HIMMEL_READINESS 1
    fi
    worker_propagate_env WORKER_SESSION_PROFILE_SETTINGS "$PROFILE_SETTINGS"
    WORKER_SESSION_PROFILE_PREFACE="$_worker_log_dir/$NAME.worker-preface.md"
    if [ "$READINESS" -eq 1 ]; then
        WORKER_SESSION_PROFILE_PREFACE=""
    else
        worker_propagate_env WORKER_SESSION_PROFILE_PREFACE "$WORKER_SESSION_PROFILE_PREFACE"
    fi
    [ "$CONSULT" -eq 1 ] && worker_propagate_env WORKER_SESSION_PROFILE_NO_SETTING_SOURCES 1
    export HEADED_ARM_LAUNCHER="$WORKER_SESSION_SHIM"
    if [ "$LANE" = "native" ] && [ "$CONSULT" -eq 0 ] && [ "$HEADLESS" -eq 0 ] \
        && [ "$JUDGE" -eq 0 ] && [ "$RELAY" -eq 0 ] && [ "$RM" -eq 0 ] && [ "$READINESS" -eq 0 ]; then
        if [ "$CODE_MODE" -eq 1 ]; then
            worker_propagate_env WORKER_SESSION_CODE_MODE 1
        else
            worker_propagate_env WORKER_SESSION_REMOTE_CONTROL "$NAME"
        fi
    fi
    [ "$CONSULT" -eq 1 ] && export HEADED_ARM_LAUNCHER="${WORKER_SESSION_SHIM%/*}/worker-claude-launcher-consult.sh"
    worker_propagate_env HIMMEL_LEAN_WORKER_SESSION 1
    if ! MCP_NAMES_JSON="$(cd "$_worker_resolve_cwd" && node "$PROFILES_MJS" "$PROFILE" --mcp-servers 2>&1)"; then
        echo "headed-arm-worker: --profile $PROFILE: mcp-servers resolution failed: $MCP_NAMES_JSON" >&2
        exit 2
    fi
    if [ "$MCP_NAMES_JSON" != "null" ]; then
        if ! MCP_CONFIG_JSON="$(cd "$_worker_resolve_cwd" && node "$PROFILES_MJS" "$PROFILE" --mcp-config 2>&1)"; then
            echo "headed-arm-worker: --profile $PROFILE: mcp-config resolution failed: $MCP_CONFIG_JSON" >&2
            exit 2
        fi
        if [ "$READINESS" -eq 1 ]; then
            PROFILE_MCP_CONFIG="$READINESS_ATTEMPT/leg-mcp.json"
        else
            PROFILE_MCP_CONFIG="$_worker_log_dir/$NAME.leg-mcp.json"
        fi
        worker_propagate_env WORKER_SESSION_PROFILE_MCP_CONFIG "$PROFILE_MCP_CONFIG"
    fi
    if [ "$READINESS" -eq 1 ]; then
        READINESS_ADAPTER="$(cd -P "$HERE" && pwd -P)/readiness-tools.mjs"
        if [ "$MCP_NAMES_JSON" = "null" ]; then
            echo "headed-arm-worker: refusing the readiness role: its profile resolved no MCP allowlist" >&2
            exit 2
        fi
        if ! MCP_CONFIG_JSON="$(jq -cn --arg adapter "$READINESS_ADAPTER" --arg startup "$READINESS_ATTEMPT/startup.json" \
            '{mcpServers:{readiness:{command:"node",args:[$adapter,"--startup-config",$startup]}}}')"; then
            echo "headed-arm-worker: refusing the readiness role: cannot build its MCP config" >&2
            exit 2
        fi
        READINESS_CATALOG="${WORKER_SESSION_READINESS_CATALOG:-}"
        READINESS_CATALOG_JSON='{}'
        if [ -n "$READINESS_CATALOG" ]; then
            case "$READINESS_CATALOG" in /*) ;; *) echo "headed-arm-worker: refusing the readiness role: WORKER_SESSION_READINESS_CATALOG must be an absolute path" >&2; exit 2 ;; esac
            { [ -f "$READINESS_CATALOG" ] && [ ! -L "$READINESS_CATALOG" ] && [ "$(_ready_fx_stat %s %z "$READINESS_CATALOG")" -le 16384 ]; } \
                || { echo "headed-arm-worker: refusing the readiness role: the host catalog must be a regular, non-symlink file of at most 16 KiB" >&2; exit 2; }
            # swallow-ok: a jq failure fails this assignment, and the `||` below refuses the launch before anything is written
            READINESS_CATALOG_JSON="$(jq -c 'if type == "object" and (keys | sort) == ["catalog","roots","source_head"] then {source_head, roots, catalog} else error("not exactly source_head, roots and catalog") end' "$READINESS_CATALOG" 2>/dev/null)" \
                || { echo "headed-arm-worker: refusing the readiness role: the host catalog must be a JSON object holding exactly source_head, roots and catalog" >&2; exit 2; }
            printf '%s' "$READINESS_CATALOG_JSON" | node "$READINESS_ADAPTER" --check-catalog >/dev/null 2>&1 \
                || { echo "headed-arm-worker: refusing the readiness role: the host catalog contents are not a valid readiness catalog (the adapter's validator refused them)" >&2; exit 2; }
        fi
    fi
fi

if [ "$LANE_CHANNEL" = "file" ]; then
    CLAUDEX_PREFACE="$HERE/../../../docs/handover/worker-preface-$LANE_PREFACE.md"
    export HEADED_ARM_LAUNCHER="${HEADED_ARM_WORKER_SHIM:-$HERE/../../lanes/worker-claude-launcher.sh}"
    worker_propagate_env WORKER_SESSION_CLAUDE_BIN "$LANE_BIN"
    for _worker_need in "$CLAUDEX_PREFACE" "$HEADED_ARM_LAUNCHER"; do
        if [ ! -f "$_worker_need" ]; then
            echo "headed-arm-worker: --lane claudex: required file missing: $_worker_need" >&2
            exit 2
        fi
    done
    if [ -n "$PROFILE" ]; then
        WORKER_SESSION_PROFILE_PREFACE="$_worker_log_dir/$NAME.worker-preface.md"
        worker_propagate_env WORKER_SESSION_PROFILE_PREFACE "$WORKER_SESSION_PROFILE_PREFACE"
    else
        WORKER_SESSION_PROFILE_PREFACE="$CLAUDEX_PREFACE"
        worker_propagate_env WORKER_SESSION_PROFILE_PREFACE "$WORKER_SESSION_PROFILE_PREFACE"
    fi
fi

WORKER_SESSION_MEMORY_MAX="${HIMMEL_WORKER_SESSION_MEMORY_MAX:-12G}"
case "$WORKER_SESSION_MEMORY_MAX" in
    infinity) ;;
    *)
        if ! [[ "$WORKER_SESSION_MEMORY_MAX" =~ ^[1-9][0-9]*[KMGT]?$ ]]; then
            echo "headed-arm-worker: HIMMEL_WORKER_SESSION_MEMORY_MAX must be a systemd size (e.g. 12G, 256M, infinity), got: $WORKER_SESSION_MEMORY_MAX" >&2
            exit 2
        fi ;;
esac
WORKER_SESSION_SCOPE=()
WORKER_SESSION_SCOPE_WARN=""
WORKER_SESSION_SYSTEMD_RUN=""
if [ "$CONSULT" -eq 1 ]; then
    [ -x /usr/bin/systemd-run ] && WORKER_SESSION_SYSTEMD_RUN=/usr/bin/systemd-run
else
    WORKER_SESSION_SYSTEMD_RUN="${HEADED_ARM_WORKER_SYSTEMD_RUN:-}"
    [ -n "$WORKER_SESSION_SYSTEMD_RUN" ] || WORKER_SESSION_SYSTEMD_RUN="$(command -v systemd-run)" || WORKER_SESSION_SYSTEMD_RUN=""
fi
if [ "$HEADED_ARM_UNAME" != "Linux" ]; then
    WORKER_SESSION_SCOPE_WARN="not Linux ($HEADED_ARM_UNAME)"
elif [ -z "$WORKER_SESSION_SYSTEMD_RUN" ]; then
    WORKER_SESSION_SCOPE_WARN="no systemd-run found"
elif ! "$WORKER_SESSION_SYSTEMD_RUN" --user --scope --quiet -- true >/dev/null 2>&1; then
    WORKER_SESSION_SCOPE_WARN="systemd-run cannot start a user scope"
else
    WORKER_SESSION_SCOPE=("$WORKER_SESSION_SYSTEMD_RUN" --user --scope --quiet -p "MemoryMax=$WORKER_SESSION_MEMORY_MAX" -p "MemorySwapMax=$WORKER_SESSION_MEMORY_MAX" --)
fi

if [ "$LANE" = "native" ] && [ -n "$ASKED_MODEL" ] && [ "$MODEL" != "$ASKED_MODEL" ]; then
    echo "headed-arm-worker: refusing launch: asked model=$ASKED_MODEL but claude would be passed --model $MODEL" >&2
    exit 2
fi

PROMPT_TARGET_NOTES=""
if [ "$READINESS" -eq 0 ]; then
    _pt_files=()
    [ -z "$PROFILE" ] || _pt_files+=("$WORKER_SESSION_PREFACE")
    [ -z "$NATIVE_BLOCK" ] || _pt_files+=("$NATIVE_BLOCK")
    [ "$LANE_CHANNEL" != file ] || _pt_files+=("$CLAUDEX_PREFACE")
    if [ "${#_pt_files[@]}" -gt 0 ]; then
        _pt_model="$MODEL"
        case "$LANE" in
            openrouter) _pt_model="$OR_MODEL" ;;
            deepseek) _pt_model=deepseek ;;
        esac
        if ! PROMPT_TARGET_NOTES="$(bash "$HERE/../../lib/prompt-target.sh" check --model "$_pt_model" "${_pt_files[@]}" 2>&1)"; then
            printf 'headed-arm-worker: refusing launch: %s\n' "${PROMPT_TARGET_NOTES:-prompt-target.sh gave no answer}" >&2
            exit 2
        fi
        [ -z "$PROMPT_TARGET_NOTES" ] || printf '%s\n' "$PROMPT_TARGET_NOTES" >&2
    fi
    unset -v _pt_files _pt_model
fi

if [ -n "$PROFILE" ]; then
    _prompt_effort="${CLAUDE_CODE_EFFORT_LEVEL:-<unset>}"
    [ "$LANE" != native ] || _prompt_effort="${NATIVE_EFFORT_FLAG:-<unset>}"
    set -f
    for _prompt_tok in ${HEADED_ARM_LAUNCHER_ENV:-}; do
        case "$_prompt_tok" in CLAUDE_CODE_EFFORT_LEVEL=*) _prompt_effort="${_prompt_tok#*=}" ;; esac
    done
    set +f
    _prompt_model="$MODEL"
    [ "$LANE" != openrouter ] || _prompt_model="$OR_MODEL"
    WORKER_LAUNCH_IDENTITY="Worker launch: effort=$_prompt_effort model=$_prompt_model"
    unset -v _prompt_effort _prompt_tok _prompt_model
fi

if [ "$DRY_RUN" -eq 1 ]; then
    printf 'headed-arm-worker: would exec: %s %s %s %s %s %s %s %s\n' \
        "$HEADED_ARM" "$NAME" "$DOC" "$SIGNAL" "$DEADLINE" "$LOG" "$MODEL" "$CONTEXT"
    _worker_dry_hd="${HANDOVER_DIR:-<unset>}"
    [ -z "${HANDOVER_DIR:-}" ] || [ -d "$HANDOVER_DIR" ] || _worker_dry_hd='<not-a-directory>'
    _worker_dry_env="${HEADED_ARM_LAUNCHER_ENV:-<none>}"
    _worker_dry_masked="" _worker_dry_mask=0
    set -f
    for _worker_dry_tok in ${HEADED_ARM_LAUNCHER_ENV:-}; do
        case "$_worker_dry_tok" in
            HANDOVER_DIR=*) [ -d "${_worker_dry_tok#HANDOVER_DIR=}" ] || { _worker_dry_tok='HANDOVER_DIR=<not-a-directory>'; _worker_dry_mask=1; } ;;
        esac
        _worker_dry_masked="${_worker_dry_masked:+$_worker_dry_masked }$_worker_dry_tok"
    done
    set +f
    [ "$_worker_dry_mask" -eq 0 ] || _worker_dry_env="$_worker_dry_masked"
    printf 'headed-arm-worker: env IMPL_GUARD_OK=%s INLINE_IMPL_OK=%s HIMMEL_CONSOLE_LEG=%s HEADED_ARM_REPO=%s scrub=%s CHIEF_CONTEXT=%s CR_TRIGGER_SUPPRESS=%s HANDOVER_DIR=%s HIMMEL_CONSOLE_NAME=%s HIMMEL_API_LANE=%s HIMMEL_API_ACCOUNT=%s HIMMEL_WORKER_SESSION_CONTEXT_MODE=%s HIMMEL_WORKER_SESSION_AUTOCOMPACT=%s HIMMEL_WORKER_SESSION_CONTEXT_SHARE=%s HIMMEL_HOLD_KEY=%s HIMMEL_HOLD_DOC=%s HIMMEL_HOLD_LABEL=%s WRITE_HOLD_OK=%s\n' \
        "${IMPL_GUARD_OK:-<unset>}" "${INLINE_IMPL_OK:-<unset>}" "$HIMMEL_CONSOLE_LEG" "${HEADED_ARM_REPO:-<derived by headed-arm.sh>}" \
        "$WORKER_SESSION_ENV_SCRUB" "${CHIEF_CONTEXT:-<unset>}" "${CR_TRIGGER_SUPPRESS:-<unset>}" "$_worker_dry_hd" "${HIMMEL_CONSOLE_NAME:-<unset>}" \
        "${HIMMEL_API_LANE:-<unset>}" "${HIMMEL_API_ACCOUNT:-<unset>}" \
        "${HIMMEL_WORKER_SESSION_CONTEXT_MODE:-<unset>}" "$HIMMEL_WORKER_SESSION_AUTOCOMPACT" "${HIMMEL_WORKER_SESSION_CONTEXT_SHARE:-<unset>}" \
        "${HIMMEL_HOLD_KEY:-<unset>}" "${HIMMEL_HOLD_DOC:-<unset>}" "${HIMMEL_HOLD_LABEL:-<unset>}" "${WRITE_HOLD_OK:-<unset>}"
    if [ "$RELAY" -eq 1 ]; then
        printf 'headed-arm-worker: relay=%s HIMMEL_CONSOLE_RELAY=%s WORKER_SESSION_EFFORT=%s\n' \
            "$RELAY" "$HIMMEL_CONSOLE_RELAY" "$WORKER_SESSION_EFFORT"
    fi
    if [ "$JUDGE" -eq 1 ]; then
        printf 'headed-arm-worker: judge=%s read-clamp-lines=%s preface-source=%s\n' \
            "$JUDGE" "${HIMMEL_READ_CLAMP_LINES:-<unset>}" "$WORKER_SESSION_PREFACE"
    fi
    if [ "$CONSULT" -eq 1 ]; then
        printf 'headed-arm-worker: consult=%s read-clamp-lines=%s preface-source=%s\n' \
            "$CONSULT" "${HIMMEL_READ_CLAMP_LINES:-<unset>}" "$WORKER_SESSION_PREFACE"
    fi
    if [ "$RM" -eq 1 ]; then
        printf 'headed-arm-worker: release-manager=%s readonly-role=%s HIMMEL_RELEASE_MANAGER=%s HIMMEL_RM_DOC=%s HIMMEL_RM_RELEASE=%s read-clamp-lines=%s preface-source=%s\n' \
            "$RM" "$READONLY_ROLE" "$HIMMEL_RELEASE_MANAGER" "${HIMMEL_RM_DOC:-<unset>}" "$HIMMEL_RM_RELEASE" \
            "${HIMMEL_READ_CLAMP_LINES:-<unset>}" "$WORKER_SESSION_PREFACE"
    fi
    printf 'headed-arm-worker: lane=%s launcher=%s launcher-env=%s memory-max=%s scope=%s' \
        "$LANE" "${HEADED_ARM_LAUNCHER:-claude (native default)}" "$_worker_dry_env" \
        "$WORKER_SESSION_MEMORY_MAX" "$([ "${#WORKER_SESSION_SCOPE[@]}" -gt 0 ] && echo yes || echo no)"
    if [ "$LANE_CHANNEL" = "file" ]; then
        printf ' exec-target=%s preface=%s recorder=%s' "$WORKER_SESSION_CLAUDE_BIN" "$WORKER_SESSION_PROFILE_PREFACE" "$HEADED_ARM_RECORDER"
    fi
    printf '\n'
    if [ -n "${HEADED_ARM_LAUNCHER_ENV_LINES:-}" ]; then
        while IFS= read -r _worker_dry_line; do
            case "$_worker_dry_line" in
                HANDOVER_DIR=*) [ -d "${_worker_dry_line#HANDOVER_DIR=}" ] || _worker_dry_line='HANDOVER_DIR=<not-a-directory>' ;;
            esac
            printf 'headed-arm-worker: launcher-env-line: %s\n' "$_worker_dry_line"
        done <<EOF_WORKER_DRY_LINES
$HEADED_ARM_LAUNCHER_ENV_LINES
EOF_WORKER_DRY_LINES
        unset -v _worker_dry_line
    fi
    if [ -n "$PROFILE" ]; then
        printf 'headed-arm-worker: profile=%s settings=%s preface=%s contract=%s lean=%s mcp=%s mcp-config=%s autocompact=%s prompt=%s%s%s\n' \
            "$PROFILE" "$PROFILE_SETTINGS" "$WORKER_SESSION_PROFILE_PREFACE" "$PROFILE_CONTRACT" "$HIMMEL_LEAN_WORKER_SESSION" \
            "$MCP_NAMES_JSON" "${WORKER_SESSION_PROFILE_MCP_CONFIG:-<none>}" "$RESOLVED_AUTOCOMPACT" "$WORKER_LAUNCH_IDENTITY" \
            "${WORKER_SESSION_REMOTE_CONTROL:+ remote-control=$WORKER_SESSION_REMOTE_CONTROL}" \
            "${WORKER_SESSION_CODE_MODE:+ code-mode=$WORKER_SESSION_CODE_MODE}"
    fi
    if [ -n "$MAINT_ACTION" ]; then
        printf 'headed-arm-worker: maintainer: action=%s profile=%s decision=%s grants=%s\n' "$MAINT_ACTION" "$MAINT_PROFILE" "$MAINT_DECISION" "$MAINT_GRANTS"
    fi
    if [ -n "$TIER_GATE" ]; then
        printf 'headed-arm-worker: tier=%s tier-category=%s tier-reason=%s\n' "$TIER_GATE" "$TIER_CATEGORY" "$TIER_REASON"
    fi
    if [ -n "$LIVE_TEST_OWN" ] || [ -n "${HIMMEL_JIRA_LIVE_TEST:-}" ]; then
        printf 'headed-arm-worker: live-test=jira HIMMEL_JIRA_LIVE_TEST=%s\n' "${HIMMEL_JIRA_LIVE_TEST:-<unset>}"
    fi
    if [ -n "$CONTEXT_REASON" ]; then
        printf 'headed-arm-worker: context=1m (%s) context-reason=%s\n' "$CONTEXT_SOURCE" "$CONTEXT_REASON"
    fi
    if [ -n "$AB_ARM" ]; then
        printf 'headed-arm-worker: ab-arm=%s autocompact=%s ab-reason=%s\n' "$AB_ARM" "$RESOLVED_AUTOCOMPACT" "${AB_REASON:-<control>}"
    fi
    if [ "$HEADLESS" -eq 1 ]; then
        printf 'headed-arm-worker: headless=1 launch=%s --bg --permission-mode auto (env merged into %s at launch)\n' \
            "$HEADED_ARM_LAUNCHER" "$PROFILE_SETTINGS"
    fi
    if [ "$BRAKE_OFF" -eq 1 ]; then
        printf 'headed-arm-worker: brake=off\n'
    fi
    exit 0
fi

if [ -n "$_stamp_wt" ]; then
    _stamp_key=0
    # shellcheck source=scripts/lib/load-dotenv.sh
    # swallow-ok: a policy that cannot be read counts as set, so the launch refuses rather than going unstamped
    ( . "$HERE/../../lib/load-dotenv.sh" 2>/dev/null && load_policy --root "$(_load_dotenv_primary_for "$HERE/../..")" CR_IMPL_FAMILY_SINCE 2>/dev/null && [ "${CR_IMPL_FAMILY_SINCE+set}" != set ] ) || _stamp_key=1
    _stamp_rc=0
    bash "$HERE/../../cr/set-impl-family.sh" --model "$MODEL" --source headed-arm --actor launcher --worktree "$_stamp_wt" >/dev/null 2>&1 </dev/null || _stamp_rc=$?
    if [ "$_stamp_rc" -ne 0 ]; then
        if [ "$_stamp_key" -eq 1 ]; then
            _launch_refusal_note stamp-failed "set-impl-family exit $_stamp_rc for $_stamp_wt (CR_IMPL_FAMILY_SINCE is set)"
            echo "headed-arm-worker: refusing to launch $NAME: could not stamp the author model $MODEL on $_stamp_wt (set-impl-family exit $_stamp_rc) and CR_IMPL_FAMILY_SINCE is set. Fix the worktree or the model (detached HEAD 11, bad path 12, unmappable model 10, no signing key 14), or run: bash scripts/cr/set-impl-family.sh --model <id> --actor chief --source headed-arm --worktree <path>" >&2
            exit 2
        fi
        echo "headed-arm-worker: WARN could not stamp the author model $MODEL on $_stamp_wt (set-impl-family exit $_stamp_rc); launching anyway, CR_IMPL_FAMILY_SINCE is unset" >&2
    fi
    unset -v _stamp_key _stamp_rc
fi
unset -v _stamp_wt

_checkpoint_gate=0
if [ -n "$PROFILE" ]; then
    if [ "$READINESS" -eq 0 ]; then
        if ! printf '%s\n' "$PROFILE_JSON" > "$PROFILE_SETTINGS"; then
            echo "headed-arm-worker: --profile $PROFILE: cannot write settings to $PROFILE_SETTINGS" >&2
            exit 2
        fi
        chmod 600 "$PROFILE_SETTINGS" 2>/dev/null || true
    fi
    if [ "$LANE_CHANNEL" = "file" ]; then
        if ! { cat "$WORKER_SESSION_PREFACE" "$CLAUDEX_PREFACE" && printf '\n%s\n' "$WORKER_LAUNCH_IDENTITY"; } > "$WORKER_SESSION_PROFILE_PREFACE"; then
            echo "headed-arm-worker: --lane $LANE: cannot write preface to $WORKER_SESSION_PROFILE_PREFACE" >&2
            exit 2
        fi
        chmod 600 "$WORKER_SESSION_PROFILE_PREFACE" 2>/dev/null || true
    elif [ "$READINESS" -eq 1 ]; then
        :
    else
        if ! { cat "$WORKER_SESSION_PREFACE" ${NATIVE_BLOCK:+"$NATIVE_BLOCK"} && printf '\n%s\n' "$WORKER_LAUNCH_IDENTITY"; } > "$WORKER_SESSION_PROFILE_PREFACE"; then
            echo "headed-arm-worker: --profile $PROFILE: cannot write preface to $WORKER_SESSION_PROFILE_PREFACE" >&2
            exit 2
        fi
        chmod 600 "$WORKER_SESSION_PROFILE_PREFACE" 2>/dev/null || true
        if ! awk '/^## Results/{exit} {print}' "$DOC" > "$PROFILE_CONTRACT"; then
            echo "headed-arm-worker: --profile $PROFILE: cannot write contract to $PROFILE_CONTRACT" >&2
            exit 2
        fi
        chmod 600 "$PROFILE_CONTRACT" 2>/dev/null || true
    fi
    if [ -n "${WORKER_RESTORE_DIR:-}" ] && [ "$READINESS" -eq 0 ] && [ "$LANE_CHANNEL" != "file" ]; then
        for _restore_d in "${WORKER_RESTORE_DIR%/*}" "$WORKER_RESTORE_DIR"; do
            mkdir -m 700 "$_restore_d" 2>/dev/null || true # swallow-ok: an existing directory is checked on the next line
            if [ -L "$_restore_d" ] || [ ! -d "$_restore_d" ] || [ ! -O "$_restore_d" ] \
                || [ "$(stat -c %a "$_restore_d" 2>/dev/null || stat -f %Lp "$_restore_d" 2>/dev/null)" != "700" ]; then # swallow-ok: GNU then BSD stat; an unread mode is not 700 and refuses
                echo "headed-arm-worker: --profile $PROFILE: refusing the restore directory $_restore_d: it must be a directory you own with mode 700" >&2
                exit 2
            fi
        done
        unset -v _restore_d
        _restore_sha="$( { sha256sum "$PROFILE_CONTRACT" 2>/dev/null || shasum -a 256 "$PROFILE_CONTRACT"; } | awk '{print $1}')" # swallow-ok: sha256sum else shasum; an empty hash refuses next
        if [ -z "$_restore_sha" ]; then
            echo "headed-arm-worker: --profile $PROFILE: cannot hash the contract $PROFILE_CONTRACT" >&2
            exit 2
        fi
        worker_env_drop_token HIMMEL_WORKER_CONTRACT
        worker_propagate_env HIMMEL_WORKER_CONTRACT "$PROFILE_CONTRACT"
        worker_env_drop_token HIMMEL_WORKER_CONTRACT_SHA256
        worker_propagate_env HIMMEL_WORKER_CONTRACT_SHA256 "$_restore_sha"
        worker_env_drop_token HIMMEL_WORKER_RESTORE_DIR
        worker_propagate_env HIMMEL_WORKER_RESTORE_DIR "$WORKER_RESTORE_DIR"
        unset -v _restore_sha
        worker_env_drop_token HIMMEL_WORKER_RESTORE_GATE
        if [ "$CONSULT" -eq 0 ] && [ "$READONLY_ROLE" -eq 0 ] && [ "$RELAY" -eq 0 ] && [ -n "${HIMMEL_CONSOLE_NAME:-}" ]; then
            _rg_repo="${HEADED_ARM_REPO:-$HERE/../../..}"
            _rg_common="$(git_clean -C "$_rg_repo" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || _rg_common="" # swallow-ok: a repo git cannot read is not this checkout and gets no gate flag
            _rg_self="$(git_clean -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || _rg_self="" # swallow-ok: an unreadable own checkout compares unequal
            _rg_prefix="$(git_clean -C "$_rg_repo" rev-parse --show-prefix 2>/dev/null)" || _rg_prefix="." # swallow-ok: an unreadable prefix counts as below the root
            if [ -n "$_rg_common" ] && [ "$_rg_common" = "$_rg_self" ] && [ -z "$_rg_prefix" ]; then
                worker_propagate_env HIMMEL_WORKER_RESTORE_GATE 1
                _checkpoint_gate=1
            fi
            unset -v _rg_repo _rg_common _rg_self _rg_prefix
        fi
    fi
    _pf_anchor="${HIMMEL_REPO:-}"
    case "$_pf_anchor" in /*) ;; *)
        _pf_anchor="$(git_clean -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" && _pf_anchor="$(dirname "$_pf_anchor")" || _pf_anchor="" ;; # swallow-ok: no anchor keeps the relative form
    esac
    if [ "$READINESS" -eq 0 ] && [ -n "${HEADED_ARM_REPO:-}" ] && [ -d "$_pf_anchor" ]; then
        _pf_repo_common="$(git_clean -C "$HEADED_ARM_REPO" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || _pf_repo_common="" # swallow-ok: not a git repo is not a himmel checkout
        _pf_anchor_common="$(git_clean -C "$_pf_anchor" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || _pf_anchor_common="" # swallow-ok: an unresolvable anchor compares unequal
        _pf_repo_prefix="$(git_clean -C "$HEADED_ARM_REPO" rev-parse --show-prefix 2>/dev/null)" || _pf_repo_prefix="." # swallow-ok: an unreadable prefix counts as below the root
        if [ -z "$_pf_repo_common" ] || [ "$_pf_repo_common" != "$_pf_anchor_common" ] || [ -n "$_pf_repo_prefix" ]; then
            _pf_esc="$(printf '%s' "$_pf_anchor" | sed -e 's/[\\&#]/\\&/g')"
            if sed -E "s#(^|[ \`(])scripts/#\\1${_pf_esc}/scripts/#g" "$WORKER_SESSION_PROFILE_PREFACE" > "$WORKER_SESSION_PROFILE_PREFACE.abs" \
                && mv "$WORKER_SESSION_PROFILE_PREFACE.abs" "$WORKER_SESSION_PROFILE_PREFACE"; then
                chmod 600 "$WORKER_SESSION_PROFILE_PREFACE" 2>/dev/null || true
            else
                rm -f "$WORKER_SESSION_PROFILE_PREFACE.abs"
                echo "$(date +%F_%T) headed-arm-worker: WARN preface paths not anchored; launching with the relative forms" >> "$LOG"
            fi
            unset -v _pf_esc
        fi
        unset -v _pf_repo_common _pf_anchor_common _pf_repo_prefix
    fi
    unset -v _pf_anchor
    if [ "$READINESS" -eq 0 ] && [ "${WORKER_SESSION_REPO_MAP:-0}" = 1 ]; then
        REPO_MAP_CMD="${HEADED_ARM_WORKER_REPO_MAP:-$HERE/../../graphify/repo-map.py}"
        _rm_timeout="${WORKER_SESSION_REPO_MAP_TIMEOUT:-30}"
        # shellcheck source=scripts/lib/timeout-bin.sh
        . "$HERE/../../lib/timeout-bin.sh" 2>/dev/null
        _rm_graph="<no git repo>"
        if [ -n "${_TIMEOUT_BIN:-}" ] \
            && _rm_common="$(git -C "${HEADED_ARM_REPO:-$HERE/../../..}" rev-parse --path-format=absolute --git-common-dir)" \
            && _rm_graph="$(dirname "$_rm_common")/graphify-out/graph.json" \
            && _rm_map="$("$_TIMEOUT_BIN" -k 5 "$_rm_timeout" "$REPO_MAP_CMD" --graph "$_rm_graph" --max-tokens "${WORKER_SESSION_REPO_MAP_TOKENS:-2000}")" \
            && { printf '%s\n\n' "$_rm_map"; cat "$WORKER_SESSION_PROFILE_PREFACE"; } > "$WORKER_SESSION_PROFILE_PREFACE.map" \
            && mv "$WORKER_SESSION_PROFILE_PREFACE.map" "$WORKER_SESSION_PROFILE_PREFACE"; then
            echo "$(date +%F_%T) headed-arm-worker: repo-map=on graph=$_rm_graph tokens=${WORKER_SESSION_REPO_MAP_TOKENS:-2000}" >> "$LOG"
        else
            _rm_rc=$?
            _rm_why="rc=$_rm_rc"
            [ "$_rm_rc" = 124 ] && _rm_why="timed out after ${_rm_timeout}s"
            [ -n "${_TIMEOUT_BIN:-}" ] || _rm_why="no GNU timeout to bound the generator"
            rm -f "$WORKER_SESSION_PROFILE_PREFACE.map"
            echo "$(date +%F_%T) headed-arm-worker: WARN repo-map not injected (graph=$_rm_graph, $_rm_why); launching without it" >> "$LOG"
        fi
    fi
    if [ "$READINESS" -eq 0 ] && [ -n "${WORKER_SESSION_PROFILE_MCP_CONFIG:-}" ]; then
        if ! printf '%s\n' "$MCP_CONFIG_JSON" > "$WORKER_SESSION_PROFILE_MCP_CONFIG"; then
            echo "headed-arm-worker: --profile $PROFILE: cannot write mcp config to $WORKER_SESSION_PROFILE_MCP_CONFIG" >&2
            exit 2
        fi
        chmod 600 "$WORKER_SESSION_PROFILE_MCP_CONFIG" 2>/dev/null || true
    fi
fi

BANK_PREFLIGHT="${HEADED_ARM_WORKER_PREFLIGHT:-$HERE/../../lib/usage-preflight.sh}"
_release_fleet_reservation() {
    if [ "${FLEET_LAUNCH_MANAGED:-false}" = true ]; then return 0; fi
    local _slots _k
    local -a _keys
    _slots="${HIMMEL_FLEET_SLOTS:-${XDG_RUNTIME_DIR:-/tmp}/himmel-fleet-$(id -u)}"
    if . "$HERE/../../lib/fleet-reservation-key.sh" 2>/dev/null; then
        _keys=("$(fleet_reservation_key "$NAME")" "$(fleet_hash_key "$NAME")")
    else
        _keys=("$NAME")
    fi
    for _k in "${_keys[@]}"; do
        [ -n "$_k" ] || continue
        if [ "$(cat "${_slots:?}/$_k/pid" 2>/dev/null)" = "$$" ]; then
            rm -rf "${_slots:?}/$_k" 2>/dev/null
        fi
    done
    return 0
}
if [ -f "$BANK_PREFLIGHT" ]; then
    _arm_fleet_ttl=$(( DEADLINE - $(date +%s) + 60 ))
    [ "$_arm_fleet_ttl" -ge 60 ] || _arm_fleet_ttl=60
    _pf_err="$(mktemp "${TMPDIR:-/tmp}/headed-arm-worker-pf.XXXXXX" 2>/dev/null)" || _pf_err=""  # swallow-ok: without it the stderr goes to the log and a duplicate reads as the cap, as before
    _pf_lift=(env)
    if [ "$BRAKE_OFF" -eq 1 ]; then
        fleet_brake_lift_env
        _pf_lift=("${FLEET_BRAKE_LIFT_ENV[@]}")
        echo "$(date +%F_%T) headed-arm-worker: hourly spending brake off for this launch ($NAME, go-code route)" >> "$LOG"
    fi
    preflight_token="$("${_pf_lift[@]}" CADENCE_USAGE_WORKER="$NAME" CADENCE_USAGE_LANE="$LANE_BANK_GATE" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_CALLER_PID="$$" FLEET_RESERVE_TTL="$_arm_fleet_ttl" bash "$BANK_PREFLIGHT" 2>>"${_pf_err:-$LOG}")"
    _pf_rc=$?
    _pf_dup=0 _pf_why="" _pf_paused=0 _pf_last=""
    if [ -n "$_pf_err" ]; then
        _pf_last="$(tail -n 1 "$_pf_err")"
        cat "$_pf_err" >> "$LOG" 2>/dev/null  # swallow-ok: a log that cannot be appended to is not a reason to stop the launch
        grep -q 'refusing as a duplicate declared launch' "$_pf_err" 2>/dev/null && _pf_dup=1
        grep -Eq '^fleet-runtime: fleet-paused: fleet-paused( |$)' "$_pf_err" 2>/dev/null && _pf_paused=1
        if ! grep -Eq 'at/over (its own )?cap .*— skipping worker=' "$_pf_err" 2>/dev/null; then
            _pf_why="$(grep -E '^fleet-runtime: fleet-paused:|^bank-preflight: .*(refusing|fleet-paused|could not acquire)' "$_pf_err" | awk '{ printf "%s%s", sep, $0; sep = "; " }')"
        fi
        rm -f "$_pf_err"
    fi
    if [ "$_pf_rc" -eq 96 ]; then
        _release_fleet_reservation
        _launch_refusal_note seam-guard "${_pf_last:-the seam guard refused the bank preflight (exit 96)}"
        echo "$(date +%F_%T) headed-arm-worker: refusing to launch $NAME - the seam guard refused the bank preflight (exit 96), so no fleet admission or bank check ran" >> "$LOG"
        exit 96
    fi
    if [ "$preflight_token" = SKIPPED-FLEET ]; then
        if [ "$_pf_dup" -eq 1 ]; then
            _launch_refusal_note fleet-duplicate
            echo "$(date +%F_%T) headed-arm-worker: refusing to launch $NAME - a fleet reservation for this worker already exists (the fleet has room; the preflight line above names the holder and when it lapses)" >> "$LOG"
        elif [ -n "$_pf_why" ]; then
            if [ "$_pf_paused" -eq 1 ]; then
                _launch_refusal_note fleet-paused "$_pf_why"
            else
                _launch_refusal_note fleet-admission "$_pf_why"
            fi
            echo "$(date +%F_%T) headed-arm-worker: refusing to launch $NAME - fleet admission refused, not the fleet cap: $_pf_why" >> "$LOG"
        else
            _launch_refusal_note fleet-cap
            echo "$(date +%F_%T) headed-arm-worker: refusing to launch $NAME - fleet-size cap reached (bypass: start the chief's claude session with FLEET_CAP_OK=1; from a plain shell outside any claude session the seam guard refuses it with exit 96)" >> "$LOG"
        fi
        exit 10
    fi
    if [ "$preflight_token" = SKIPPED-BANK ]; then
        _release_fleet_reservation
        _launch_refusal_note bank-exhausted
        echo "$(date +%F_%T) headed-arm-worker: refusing to launch $NAME - $LANE lane bank exhausted (park and retry later; see usage-preflight.sh for the parked lane's own bank status)" >> "$LOG"
        exit 11
    fi
fi

_worker_sid=""
if [ "$LANE" = "native" ] && [ -n "$PROFILE" ] && [ "$HEADLESS" -eq 0 ] && [ "$CONSULT" -eq 0 ] \
    && [ ! -L "$DOC" ] && [ "$(head -n 1 "$DOC" 2>/dev/null)" = "---" ]; then  # read-sink-ok: DOC is the handover doc this launcher was asked to arm
    # shellcheck source=scripts/handover/chief-kit/worker-doc-lock.sh
    . "$HERE/worker-doc-lock.sh"
    _worker_sid="$(cat /proc/sys/kernel/random/uuid 2>/dev/null || uuidgen 2>/dev/null)"
    _worker_sid="$(printf '%s' "$_worker_sid" | tr 'A-F' 'a-f')"
    [ "$READINESS" -eq 0 ] || _worker_sid="$READINESS_SID"
    if worker_doc_add_session_id "$DOC" "$_worker_sid"; then
        worker_propagate_env WORKER_SESSION_ID "$_worker_sid"
    elif [ "$READINESS" -eq 1 ]; then
        echo "headed-arm-worker: refusing the readiness role: its session id could not be recorded in $DOC" >&2
        exit 2
    else
        _worker_sid=""
        echo "$(date +%F_%T) headed-arm-worker: WARN session id NOT recorded in $DOC (the digest step falls back to its name search)" >> "$LOG"
    fi
fi

arm_checkpoint_compact() {
    local compact_command compact_doc_dir compact_settings compact_dir
    [ "$_checkpoint_gate" -eq 1 ] && [ "${HIMMEL_WORKER_SESSION_CONTEXT_MODE:-}" = compact ] &&
        [ "$HEADED_ARM_UNAME" = Linux ] && [ -n "$_worker_sid" ] || return 0
    case ",$PROFILE," in *,worker-impl,*) ;; *) return 0 ;; esac
    . "$HERE/../../lanes/lib/context-defaults.sh" || return 1
    context_defaults_enabled || return 0
    . "$HERE/../../lib/prim.sh" || return 1
    compact_doc_dir="$(cd -P -- "$(dirname -- "$DOC")" && pwd -P)" || return 1
    compact_dir="$WORKER_RESTORE_DIR/compact.$_worker_sid"
    compact_command="$(printf 'bash %q' "$HERE/../../hooks/guard-worker-context-handoff.sh")"
    compact_settings="$(jq --arg cmd "$compact_command" '
        .hooks.PostToolUse = ((.hooks.PostToolUse // []) + [
            {matcher:"Bash", hooks:[{type:"command", command:$cmd, timeout:10}]}
        ])' <<< "$PROFILE_JSON")" || return 1
    mkdir -m 700 -- "$compact_dir" || return 1
    if ! atomic_write "$PROFILE_SETTINGS" <<< "$compact_settings"; then
        rmdir -- "$compact_dir"
        return 1
    fi
    DOC="$compact_doc_dir/${DOC##*/}"
    worker_propagate_env HIMMEL_WORKER_COMPACT_DIR "$compact_dir"
    export HEADED_ARM_COMPACT_DIR="$compact_dir"
}
arm_checkpoint_compact ||
    echo "headed-arm-worker: cannot arm checkpoint compaction for $NAME; keeping the current ceiling" >&2

if [ "$NO_PROFILE" -eq 1 ]; then
    echo "$(date +%F_%T) headed-arm-worker: WARN --no-profile: docs/handover/worker-preface.md NOT injected and no plugin profile applied (the brief must carry the preface)" >> "$LOG"
fi

if [ -n "$PROMPT_TARGET_NOTES" ]; then
    echo "$(date +%F_%T) headed-arm-worker: $PROMPT_TARGET_NOTES" >> "$LOG"
fi

if [ -n "$TIER_GATE" ]; then
    echo "$(date +%F_%T) headed-arm-worker: tier=$TIER_GATE tier-category=$TIER_CATEGORY tier-reason=$TIER_REASON" >> "$LOG"
fi
if [ -n "$CONTEXT_REASON" ]; then
    echo "$(date +%F_%T) headed-arm-worker: context=1m ($CONTEXT_SOURCE) context-reason=$CONTEXT_REASON" >> "$LOG"
fi
if [ -n "$AB_ARM" ]; then
    echo "$(date +%F_%T) headed-arm-worker: ab-arm=$AB_ARM autocompact=$RESOLVED_AUTOCOMPACT ab-reason=${AB_REASON:-<control>}" >> "$LOG"
fi

_ll_cache="${HIMMELCTL_CACHE_DIR:-}"
[ -z "$_ll_cache" ] && [ -n "${HOME:-}" ] && _ll_cache="$HOME/.claude/himmel"
if [ -n "$_ll_cache" ]; then
    _ll_role=worker
    [ "$RELAY" -eq 1 ] && _ll_role=relay
    [ "$JUDGE" -eq 1 ] && _ll_role=judge
    [ "$CONSULT" -eq 1 ] && _ll_role=consult
    _ll_asker=""
    [ "$CONSULT" -eq 1 ] && _ll_asker=" chief=${CHIEF_FLAG:-unknown}"
    [ -z "$AB_ARM" ] || _ll_asker="$_ll_asker ab_arm=$AB_ARM"
    _ll_sid=""
    [ -z "$_worker_sid" ] || _ll_sid=" session_id=$_worker_sid"
    _ll_where="" _ll_br="" _ll_rp="" _ll_why=""
    _ll_br_re='^[A-Za-z0-9][A-Za-z0-9._/-]{0,199}$'
    if [ -z "${HEADED_ARM_REPO:-}" ]; then
        _ll_why="the worker runs in no checkout of its own"
    else
        _ll_br=$(git_env_scrub; ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 10} git -C "$HEADED_ARM_REPO" symbolic-ref --quiet --short HEAD 2>/dev/null) || _ll_br="" # swallow-ok: an unread branch is the WARN just below
        if [ -z "$_ll_br" ]; then
            _ll_why="no branch checked out in $HEADED_ARM_REPO"
        elif ! [[ $_ll_br =~ $_ll_br_re ]]; then
            _ll_why="branch '$_ll_br' is outside [A-Za-z0-9][A-Za-z0-9._/-]{0,199}"
        else
            _ll_rp=$( . "$HERE/../../lib/go-gate.sh" 2>/dev/null && go_repo_bucket "$HEADED_ARM_REPO" ) || _ll_rp="" # swallow-ok: no bucket is the WARN just below
            if [ -n "$_ll_rp" ]; then _ll_where=" branch=$_ll_br repo=$_ll_rp"; else _ll_why="the repo of $HEADED_ARM_REPO has no bucket"; fi
        fi
    fi
    [ -z "$_ll_why" ] || echo "$(date +%F_%T) headed-arm-worker: WARN launch record has no branch ($_ll_why)" >> "$LOG"
    if ! ( umask 077 && mkdir -p "$_ll_cache/launch-logs" && \
        printf 'headed-arm-worker: profile=%s lane=%s model=%s role=%s session=%s%s%s launched=%s%s\n' \
            "${PROFILE:-none}" "$LANE" "${MODEL:-default}" "$_ll_role" "$NAME" "$_ll_sid" "$_ll_where" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$_ll_asker" \
            >> "$_ll_cache/launch-logs/$NAME.log" ) 2>/dev/null; then
        echo "$(date +%F_%T) headed-arm-worker: WARN launch record NOT written under $_ll_cache/launch-logs (the cost cohort cannot see this launch)" >> "$LOG"
    fi
fi

if [ -n "$MAINT_ACTION" ]; then
    echo "$(date +%F_%T) headed-arm-worker: maintainer: action=$MAINT_ACTION profile=$MAINT_PROFILE decision=$MAINT_DECISION grants=$MAINT_GRANTS" >> "$LOG"
fi

if [ "$HEADLESS" -eq 1 ] && [ -n "$_ll_cache" ]; then
    export HEADED_ARM_LAUNCH_RECORD="$_ll_cache/launch-logs/$NAME.log"
fi

if [ "$CONSULT" -ne 1 ] && [ -n "${HEADED_ARM_REPO:-}" ]; then
    bash "$HERE/worker-pretrust.sh" "$LANE" "$HEADED_ARM_REPO" \
        || echo "headed-arm-worker: WARN trust pre-accept not applied (see above); the worker may stop at the folder-trust prompt" >&2
fi

BUS_NAME_MAX=128
refuse_name_over_bus_limit() {
    [ "${#NAME}" -gt "$BUS_NAME_MAX" ] || return 0
    BUS_OUT="session name is ${#NAME} characters, over the bus limit of $BUS_NAME_MAX: shorten the slug of $NAME"
    _launch_refusal_note bus-name-too-long "$BUS_OUT"
    echo "$(date +%F_%T) headed-arm-worker: refusing to launch $NAME - $BUS_OUT" >> "$LOG"
    echo "headed-arm-worker: refusing to launch $NAME - $BUS_OUT (bus=FAIL:name too long)"
    echo "headed-arm-worker: refusing to launch $NAME - $BUS_OUT" >&2
    bash "$HERE/append-results.sh" "$DOC" "bus=FAIL:name too long, ${#NAME} over $BUS_NAME_MAX" >/dev/null 2>&1 || true
    exit 2
}
case "${MCP_NAMES_JSON:-}" in
    *'"himmel-bus"'*|null)
        if [ "$HEADLESS" -ne 1 ] && [ -z "$BUS_CHIEF" ]; then
            echo "$(date +%F_%T) headed-arm-worker: $NAME names no chief - not registered on the bus" >> "$LOG"
        elif [ "$HEADLESS" -ne 1 ]; then
            refuse_name_over_bus_limit
            BUS_CLI="${HEADED_ARM_BUS_CLI:-$HERE/../../../marketplace/plugins/himmel-bus/bin/bus}"
            BUS_ROLE=worker
            [ "$JUDGE" -eq 1 ] && BUS_ROLE=judge
            [ "$CONSULT" -eq 1 ] && BUS_ROLE=consult
            BUS_ARGS=(register "$NAME" --role "$BUS_ROLE" --chief "$BUS_CHIEF")
            [ "$BUS_ROLE" != worker ] && [ -n "${WORKER_SESSION_BUS_PAIR:-}" ] && BUS_ARGS+=(--pair "$WORKER_SESSION_BUS_PAIR")
            BUS_SECS="${BUS_EXEC_SECS:-15}"
            case "$BUS_SECS" in ''|*[!0-9]*) BUS_SECS=15 ;; esac
            BUS_SECS=$((10#$BUS_SECS))
            BUS_TMP="$(mktemp "${TMPDIR:-/tmp}/headed-arm-bus.XXXXXX")" || BUS_TMP=/dev/null  # swallow-ok: the output only feeds the refusal text
            "$BUS_CLI" "${BUS_ARGS[@]}" >"$BUS_TMP" 2>&1 &
            BUS_PID=$! BUS_TICKS=0 BUS_RC=0
            while kill -0 "$BUS_PID" 2>/dev/null; do
                if [ "$BUS_TICKS" -ge $((BUS_SECS * 10)) ]; then
                    kill "$BUS_PID" 2>/dev/null
                    BUS_TICKS=0
                    while kill -0 "$BUS_PID" 2>/dev/null && [ "$BUS_TICKS" -lt 10 ]; do
                        sleep 0.1
                        BUS_TICKS=$((BUS_TICKS + 1))
                    done
                    kill -0 "$BUS_PID" 2>/dev/null && kill -9 "$BUS_PID" 2>/dev/null
                    BUS_RC=124
                    break
                fi
                sleep 0.1
                BUS_TICKS=$((BUS_TICKS + 1))
            done
            if [ "$BUS_RC" -eq 124 ]; then
                wait "$BUS_PID" 2>/dev/null
                BUS_OUT="timed out after ${BUS_SECS}s: $(cat "$BUS_TMP" 2>/dev/null)"  # swallow-ok: refusal detail only
            else
                wait "$BUS_PID" 2>/dev/null || BUS_RC=$?
                BUS_OUT="$(cat "$BUS_TMP" 2>/dev/null)"  # swallow-ok: refusal detail only
            fi
            [ "$BUS_TMP" = /dev/null ] || rm -f "$BUS_TMP"
            if [ "$BUS_RC" -eq 0 ]; then
                worker_propagate_env HIMMEL_BUS_NAME "$NAME"
                export HEADED_ARM_BUS=1 HEADED_ARM_BUS_CLI="$BUS_CLI"
            elif [ "${HIMMEL_LAUNCH_UNBOUND_OK:-}" = 1 ] && [ "$BUS_TMP" != /dev/null ] && [[ "$BUS_OUT" != *"name already registered"* ]]; then
                echo "$(date +%F_%T) headed-arm-worker: WARN bus register failed for $NAME - launching unbound (HIMMEL_LAUNCH_UNBOUND_OK=1): $BUS_OUT" >> "$LOG"
                echo "headed-arm-worker: WARN bus register failed for $NAME - launching unbound (HIMMEL_LAUNCH_UNBOUND_OK=1): $BUS_OUT" >&2
            else
                if [ "$BUS_TMP" = /dev/null ]; then
                    BUS_OUT="output lost (mktemp failed) - fix the temp dir and relaunch"
                elif [[ "$BUS_OUT" != *"name already registered"* ]]; then
                    BUS_OUT="${BUS_OUT:-no output} - the bus is broken: fix it, or set HIMMEL_LAUNCH_UNBOUND_OK=1 in the launching shell to launch unbound"
                fi
                echo "$(date +%F_%T) headed-arm-worker: refusing to launch $NAME - bus register failed: $BUS_OUT" >> "$LOG"
                BUS_REASON="$(printf '%s' "$BUS_OUT" | tr '\n>' ' -' | sed 's/WRAPPED//g' | cut -c1-160)"
                _launch_refusal_note bus-register "$BUS_REASON"
                echo "headed-arm-worker: refusing to launch $NAME - bus register failed (bus=FAIL:$BUS_REASON)"
                echo "headed-arm-worker: refusing to launch $NAME - bus register failed: $BUS_OUT" >&2
                bash "$HERE/append-results.sh" "$DOC" "bus=FAIL:$BUS_REASON" >/dev/null 2>&1 || true
                exit 2
            fi
        fi
        ;;
esac
unset -v BUS_NAME_MAX BUS_CLI BUS_ROLE BUS_ARGS BUS_OUT BUS_REASON BUS_CHIEF WORKER_SESSION_BUS_PAIR BUS_SECS BUS_TMP BUS_PID BUS_TICKS BUS_RC HIMMEL_LAUNCH_UNBOUND_OK

unset -v HEADED_ARM_WAKER
if [ "$HEADLESS" -ne 1 ] && [ "$CONSULT" -ne 1 ]; then
    export HEADED_ARM_WAKER="${HEADED_ARM_WORKER_WAKER:-$HERE/../bus-idle-waker.sh}"
fi

export HEADED_ARM_CONTEXT_PID="$$" HEADED_ARM_WORKER_PROFILES="$PROFILES_MJS"
HA_RUN=("$HEADED_ARM")
HA_SH=(bash)
if [ "$CONSULT" -eq 1 ]; then
    # shellcheck source=../../lanes/consult-env.sh
    if ! . "${WORKER_SESSION_SHIM%/*}/consult-env.sh"; then
        echo "headed-arm-worker: --consult cannot load ${WORKER_SESSION_SHIM%/*}/consult-env.sh: refusing" >&2
        exit 2
    fi
    if ! _consult_bash="$(consult_pin_bash)"; then
        echo "headed-arm-worker: --consult needs /usr/bin/bash or /bin/bash: refusing" >&2
        exit 2
    fi
    consult_scrub_args
    HA_RUN=(/usr/bin/env "${CONSULT_SCRUB[@]}" PATH="$(consult_pin_path)" "$_consult_bash" -p "$HEADED_ARM")
    HA_SH=("$_consult_bash" -p)
fi
if [ -n "$WORKER_SESSION_SCOPE_WARN" ] && [ "$DRY_RUN" -eq 0 ]; then
    echo "$(date +%F_%T) headed-arm-worker: WARN memory cap NOT applied for $NAME ($WORKER_SESSION_SCOPE_WARN) - launching uncapped" >> "$LOG"
    echo "headed-arm-worker: WARN memory cap NOT applied for $NAME - launching uncapped (memcap=FAIL:$WORKER_SESSION_SCOPE_WARN)"
    bash "$HERE/append-results.sh" "$DOC" "memcap=FAIL:$WORKER_SESSION_SCOPE_WARN" >/dev/null 2>&1 || true
fi
if [ "${#WORKER_SESSION_SCOPE[@]}" -gt 0 ]; then
    HA_RUN=("${WORKER_SESSION_SCOPE[@]}" "${HA_RUN[@]}")
fi
READINESS_TOKEN="" READINESS_PRE_HANDOFF=0 READINESS_ACQ_PID="" READINESS_ACQ_STATE="" READINESS_ACQ_OUT="" READINESS_REAP_SECS=20
_ready_uuid() { local u; u="$(cat /proc/sys/kernel/random/uuid 2>/dev/null || uuidgen 2>/dev/null)"; printf '%s' "$u" | tr 'A-F' 'a-f'; }  # swallow-ok: an empty attempt id is refused by every reader of the startup config
_ready_private_dir() {
    [ ! -L "$1" ] || return 1
    [ -d "$1" ] || ( umask 077 && mkdir -p -- "$1" ) 2>/dev/null || return 1
    [ -d "$1" ] && [ ! -L "$1" ] && [ "$(_ready_fx_stat %u %u "$1")" = "$(id -u)" ] || return 1
    chmod -- 700 "$1" 2>/dev/null || return 1
    [ "$(_ready_fx_stat %a %Lp "$1")" = 700 ]
}
_readiness_cleanup() {
    case "${READINESS_ATTEMPT:-}" in
        "$READINESS_ROOT"/????????-????-????-????-????????????) rm -rf -- "$READINESS_ATTEMPT" ;;
    esac
}
_readiness_reap_acquire() {
    local pid="${READINESS_ACQ_PID:-}" i=0
    if [ -z "$pid" ] && [ "${READINESS_ACQ_STATE:-}" = starting ]; then pid="${!:-}"; fi
    READINESS_ACQ_PID="" READINESS_ACQ_STATE=""
    [ -n "$pid" ] || return 0
    case " $(jobs -p | tr '\n' ' ') " in *" $pid "*) ;; *) return 0 ;; esac
    while kill -0 "$pid" 2>/dev/null && [ "$i" -lt $((READINESS_REAP_SECS * 10)) ]; do sleep 0.1; i=$((i + 1)); done
    if kill -0 "$pid" 2>/dev/null; then
        echo "headed-arm-worker: WARN the queue acquire for $READINESS_DOC did not finish within ${READINESS_REAP_SECS}s and was stopped; a lease it had already created, or was still publishing, is released by its token next" | tee -a "$LOG" 2>/dev/null
        kill -TERM "$pid" 2>/dev/null
        i=0
        while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 10 ]; do sleep 0.1; i=$((i + 1)); done
        if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid" 2>/dev/null; fi
    fi
    wait "$pid" 2>/dev/null
    return 0
}
_readiness_release() {
    trap '' TERM HUP INT
    _readiness_reap_acquire
    if [ -n "$READINESS_TOKEN" ]; then
        bash "$READINESS_QL" release "$READINESS_DOC" "$READINESS_TOKEN" >/dev/null 2>&1 \
            || echo "headed-arm-worker: the readiness lease on $READINESS_DOC was not released (the lock changed hands or is gone); nothing was force released" >&2
        READINESS_TOKEN=""
    fi
    _readiness_cleanup
}
_readiness_refuse() { echo "headed-arm-worker: refusing the readiness role: $*" >&2; _readiness_cleanup; exit 2; }
if [ "$READINESS" -eq 1 ]; then
    unset -v QUEUE_LOCK_FORCE_RELEASE QUEUE_LOCK_TAKEOVER QUEUE_LOCK_SESSION_SCOPE
    READINESS_QL="$(cd -P "$HERE/.." && pwd -P)/queue-lock.sh"
    READINESS_PORT="${WORKER_SESSION_READINESS_PORT:-copy}"
    READINESS_PRIMARY_CLI="${WORKER_SESSION_READINESS_PRIMARY_CLI:-}"
    case "${WORKER_SESSION_READINESS_REAP_SECS:-}" in
        ''|*[!0-9]*) ;;
        *) [ "$((10#${WORKER_SESSION_READINESS_REAP_SECS}))" -ge 1 ] && [ "$((10#${WORKER_SESSION_READINESS_REAP_SECS}))" -le 60 ] && READINESS_REAP_SECS="$((10#${WORKER_SESSION_READINESS_REAP_SECS}))" ;;
    esac
    unset -v WORKER_SESSION_READINESS_PORT WORKER_SESSION_READINESS_PRIMARY_CLI WORKER_SESSION_READINESS_REAP_SECS WORKER_SESSION_READINESS_CATALOG
    [ -f "$READINESS_QL" ] || _readiness_refuse "queue-lock.sh is missing"
    case "$READINESS_PORT" in
        copy) READINESS_PORT_JSON='{"kind":"copy"}' ;;
        jira)
            case "$READINESS_PRIMARY_CLI" in
                /*/index.js) ;;
                *) _readiness_refuse "the jira port needs WORKER_SESSION_READINESS_PRIMARY_CLI, the absolute path of the primary Jira CLI (index.js)" ;;
            esac
            [ -f "$READINESS_PRIMARY_CLI" ] || _readiness_refuse "the primary Jira CLI $READINESS_PRIMARY_CLI does not exist"
            READINESS_PORT_JSON="$(jq -cn --arg c "$READINESS_ATTEMPT/credentials.json" --arg p "$READINESS_PRIMARY_CLI" '{kind:"jira",credentials_path:$c,primary_cli:$p}')" \
                || _readiness_refuse "cannot build the jira port config"
            ;;
        *) _readiness_refuse "WORKER_SESSION_READINESS_PORT must be copy or jira (got: $READINESS_PORT)" ;;
    esac
    _ready_private_dir "$READINESS_ROOT" || _readiness_refuse "the private attempt root $READINESS_ROOT is not this user's mode-0700 directory"
    ( umask 077 && mkdir -m 700 -- "$READINESS_ATTEMPT" ) 2>/dev/null || _readiness_refuse "cannot create the private attempt directory $READINESS_ATTEMPT"
    READINESS_PRE_HANDOFF=1
    _ready_startup="$(jq -cn --arg sid "$READINESS_SID" --arg attempt "$(_ready_uuid)" --arg version "$READINESS_VERSION" --arg doc "$READINESS_DOC" \
        --arg model "$MODEL" --arg ql "$READINESS_QL" --arg xdg "${XDG_RUNTIME_DIR:-}" --arg hdir "${HANDOVER_DIR:-}" --argjson port "$READINESS_PORT_JSON" --argjson cat "$READINESS_CATALOG_JSON" \
        '{schema:"readiness-startup-v1",attempt_id:$attempt,session_scope:$sid,version:$version,doc:$doc,lane:"native",model:$model,queue_lock:$ql,runtime_dir:$xdg,handover_dir:$hdir,port:$port} + $cat')" \
        || _readiness_refuse "cannot build the private startup config"
    ( umask 077 && set -C && printf '%s\n' "$_ready_startup" > "$READINESS_ATTEMPT/startup.json" ) 2>/dev/null \
        || _readiness_refuse "cannot write the private startup config"
    ( umask 077 && set -C && printf '%s\n' "$PROFILE_JSON" > "$PROFILE_SETTINGS" ) 2>/dev/null \
        || _readiness_refuse "cannot write the private settings"
    ( umask 077 && set -C && printf '%s\n' "$MCP_CONFIG_JSON" > "$PROFILE_MCP_CONFIG" ) 2>/dev/null \
        || _readiness_refuse "cannot write the private MCP config"
    unset -v _ready_startup
    WORKER_SESSION_RENDER_ARGV=1 bash "$WORKER_SESSION_SHIM" --model "$MODEL" --autocompact "$RESOLVED_AUTOCOMPACT" -n "$NAME" "load $DOC and continue" >/dev/null \
        || _readiness_refuse "the launcher refused the generated argv (see above)"
    _ready_cfg="${CLAUDE_CONFIG_DIR:-${HOME:-/nonexistent}/.claude}"
    _ready_proj="${HEADED_ARM_REPO:-$HERE/../../..}"
    _ready_layers="$(jq -cn --arg u "$_ready_cfg/settings.json" --arg p "$_ready_proj/.claude/settings.json" --arg l "$_ready_proj/.claude/settings.local.json" --arg g "$PROFILE_SETTINGS" \
        '{layers:[{name:"user",path:$u},{name:"project",path:$p},{name:"local",path:$l},{name:"generated",path:$g}]}')" \
        || _readiness_refuse "cannot build the settings layers for the self-heartbeat check"
    if ! _ready_c0p="$(printf '%s' "$_ready_layers" | node "$HERE/../../lib/self-heartbeat-settings.mjs" 2>&1)"; then
        _readiness_refuse "the queue self-heartbeat is not effective in the settings this worker loads: $_ready_c0p"
    fi
    unset -v _ready_cfg _ready_proj _ready_layers _ready_c0p
    if [ "$READINESS_PORT" = jira ]; then
        node "$READINESS_ADAPTER" init-credentials "$READINESS_PRIMARY_CLI" "$READINESS_ATTEMPT/credentials.json" >/dev/null \
            || _readiness_refuse "the private jira credentials could not be initialized (see above)"
    fi
    READINESS_TOKEN="$(_ready_uuid)"
    [[ "$READINESS_TOKEN" =~ ^[a-f0-9-]{36}$ ]] || _readiness_refuse "cannot mint the private lease token"
    READINESS_ACQ_OUT="$READINESS_ATTEMPT/acquire.out"
    _ready_acq_rc=0
    READINESS_ACQ_STATE=starting
    ( umask 077 && QUEUE_LOCK_ON_BEHALF=1 exec bash "$READINESS_QL" acquire "$READINESS_DOC" "$READINESS_TOKEN" > "$READINESS_ACQ_OUT" 2>/dev/null ) &  # swallow-ok: stderr can name another holder's token; the exit status is what is acted on
    READINESS_ACQ_PID=$!
    wait "$READINESS_ACQ_PID" || _ready_acq_rc=$?
    READINESS_ACQ_PID="" READINESS_ACQ_STATE=""
    _ready_acq="$(cat -- "$READINESS_ACQ_OUT" 2>/dev/null)"  # swallow-ok: a missing response reads empty, and the exit status and the token confirmation below refuse
    rm -f -- "$READINESS_ACQ_OUT"
    [ "$_ready_acq_rc" -eq 0 ] || _readiness_refuse "the queue lease could not be acquired (it is held, or the queue is unreadable)"
    unset -v _ready_acq_rc
    # shellcheck disable=SC2016  # the backticks around the token are literal text in acquire's output
    _ready_issued_token="$(printf '%s\n' "$_ready_acq" | sed -n 's/^release-token: `\(.*\)`$/\1/p' | tail -n 1)"
    unset -v _ready_acq
    [ "$_ready_issued_token" = "$READINESS_TOKEN" ] || _readiness_refuse "the queue did not confirm the private lease token"
    unset -v _ready_issued_token READINESS_ACQ_OUT
    if ! ( umask 077 && set -C && printf '%s\n' "$READINESS_TOKEN" > "$READINESS_ATTEMPT/lease-token" ) 2>/dev/null; then
        _readiness_release
        echo "headed-arm-worker: refusing the readiness role: the lease token transport could not be written" >&2
        exit 2
    fi
fi

_ha_child="" _ha_sig_early=0
# shellcheck disable=SC2329  # invoked by the trap below
_ha_forward() { if [ -z "$_ha_child" ]; then _ha_sig_early=1; else _LAUNCH_REFUSAL_FWD=1; kill -TERM "$_ha_child" 2>/dev/null; fi; return 0; }
trap _ha_forward TERM HUP INT
_LAUNCH_OUTCOME_FILE="$(mktemp "${TMPDIR:-/tmp}/headed-arm-outcome.XXXXXX" 2>/dev/null)" || _LAUNCH_OUTCOME_FILE=''  # swallow-ok: no temp file means no child word, read as indeterminate
if [ -n "$_LAUNCH_OUTCOME_FILE" ]; then export HEADED_ARM_OUTCOME_FILE="$_LAUNCH_OUTCOME_FILE"; else unset HEADED_ARM_OUTCOME_FILE; fi
[ -e "$SIGNAL" ] || { : >> "$SIGNAL"; } 2>/dev/null
if [ ! -e "$SIGNAL" ]; then
    echo "headed-arm-worker: refusing to launch $NAME - cannot write the start signal $SIGNAL" >&2
    _launch_refusal_note start-signal "cannot write the start signal $SIGNAL"
    _release_fleet_reservation
    exit 2
fi
if [ "${FLEET_LAUNCH_MANAGED:-false}" = true ]; then
    fleet_launch_op handoff >/dev/null || { _launch_refusal_note fleet-paused; exit 10; }
fi
if [ "$READINESS" -eq 1 ] && [ "$_ha_sig_early" -eq 1 ]; then _launch_refusal_note signal; exit 143; fi
_ha_env=()
[ "$BRAKE_OFF" -ne 1 ] || _ha_env=(env HEADED_ARM_BRAKE_OFF=1)
${_ha_env[@]+"${_ha_env[@]}"} "${HA_SH[@]}" -c 'export HEADED_ARM_CONTEXT_PID="$$"; exec "$@"' bash \
    "${HA_RUN[@]}" "$NAME" "$DOC" "$SIGNAL" "$DEADLINE" "$LOG" "$MODEL" "$CONTEXT" <&0 &
_ha_child=$!
READINESS_PRE_HANDOFF=0
if [ "$READINESS" -eq 1 ] && [ "$_ha_sig_early" -eq 1 ]; then _ha_forward; fi
while :; do
    wait "$_ha_child"
    launch_rc=$?
    kill -0 "$_ha_child" 2>/dev/null || break
done
trap - TERM HUP INT
_ha_word="$( [ -n "$_LAUNCH_OUTCOME_FILE" ] && head -n 1 "$_LAUNCH_OUTCOME_FILE" 2>/dev/null)" || _ha_word=''  # swallow-ok: no word reads indeterminate below
if [ "$_LAUNCH_REFUSAL_FWD" -eq 1 ]; then _LAUNCH_OUTCOME=indeterminate; _launch_refusal_note signal
elif [ "$launch_rc" -eq 0 ]; then
    case "$_ha_word" in launched|already-running) _LAUNCH_OUTCOME="$_ha_word" ;; *) _LAUNCH_OUTCOME=indeterminate ;; esac
    _launch_refusal_note headed-arm
elif [ "$launch_rc" -eq 7 ]; then _LAUNCH_OUTCOME=indeterminate; _launch_refusal_note konsole-up-claude-unseen
elif [ "$launch_rc" -eq 9 ]; then _LAUNCH_OUTCOME=refused; _launch_refusal_note dedup-indeterminate
else _launch_refusal_note headed-arm
fi
case "$launch_rc" in 0|7|9) ;; *) _release_fleet_reservation ;; esac
[ "$READINESS" -eq 0 ] || case "$launch_rc:$_LAUNCH_OUTCOME" in
    0:already-running) _readiness_release ;;
    9:refused) [ "$_ha_word" != scan-indeterminate ] || _readiness_release ;;
    0:*|7:*|9:*) ;;
    *) _readiness_release ;;
esac
unset -v _ha_word
if [ -n "$FLEET_MANIFEST" ]; then
    [ "$launch_rc" -eq 0 ] || exit "$launch_rc"
    _fm_arm=()
    [ -z "$AB_ARM" ] || _fm_arm=(--arm "$AB_ARM")
    if ! bash "$HERE/fleet-manifest.sh" add "$FLEET_MANIFEST" --lane "$LANE" ${_fm_arm[@]+"${_fm_arm[@]}"} "$DOC"; then
        echo "headed-arm-worker: launch handed off but fleet manifest update failed: $FLEET_MANIFEST" >&2
        _LAUNCH_OUTCOME=postlaunch-error; _launch_refusal_note manifest
        exit 1
    fi
    exit 0
fi
exit "$launch_rc"
