#!/usr/bin/env bash
# detach.sh — run a command detached from the caller so it survives the caller
# returning AND exiting.
#
# Source this, then: detach_run <cmd> [args...]
#
# Why: a SessionEnd hook spawns slow best-effort work (a where-are-we ledger
# refresh, an LLM crystallization) and MUST return immediately — the harness
# cancels a hook that overruns its budget (the recurring "Hook cancelled").
# Two things have to hold for that:
#
#   1. The spawn must not block, and — just as important — the caller's eventual
#      EXIT must not wait for the child. On Linux `setsid` starts the child in a
#      NEW session so neither a wait nor a process-group teardown can reach it
#      (proven by the crystallizer detach-survival test). macOS ships no
#      `setsid`; there `disown` removes the job from this shell's table so the
#      exit never waits for it; that is the portable, deterministic fix and it
#      composes with `setsid` where present.
#   2. Stdin is bounded to /dev/null so a child that prompts EOFs out instead of
#      hanging; stdout/stderr to /dev/null so the child never holds the hook's
#      output pipe open.
#
# CONSTRAINT: detached SessionEnd work must be self-contained host
# tooling (node/git/curl). It must NOT depend on headless `claude` print/--bg
# modes — those bill to a separate, volatile bucket and a detached
# failure is silent. If a SessionEnd step ever needs an LLM (e.g. the
# crystallizer), migrate it to an ARMED-session model (a scheduled INTERACTIVE
# `claude` via the arm-resume scheduler), not a fire-and-forget child here.
#
# bash 3.2-safe (`disown` is a 3.2 builtin; it is guarded so a non-bash sh that
# happens to source this still degrades to a plain background job).
# DETACH_NO_SETSID=1 forces the no-setsid fallback even where setsid exists — a
# test seam so the disown branch (the fix, which only matters on
# setsid-less platforms) is exercisable on a Linux CI box that has setsid.
#
# HIMMEL_DETACH_INLINE=1 turns every detach_run in the process
# tree into a plain synchronous call. The bounded Stop worker sets it on the
# jobs it runs: work that has ALREADY been serialised by the queue must not
# fan back out of it, or the bound buys nothing. Nothing else sets it, so the
# Codex lane and any adopter without the queue see today's behaviour exactly.
#
# BASH_SOURCE is a bash array, and `${BASH_SOURCE[0]}` is a hard parse error in
# dash — the header above promises this file still degrades cleanly when a
# non-bash `sh` sources it, so the resolution is gated rather than
# unconditional. With no bash the dir stays empty and detach_queued takes its
# documented fallback instead of resolving a wrong path.
_DETACH_LIB_DIR=""
if [ -n "${BASH_VERSION:-}" ]; then
    _DETACH_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || _DETACH_LIB_DIR=""
fi

detach_run() {
    if [ "${HIMMEL_DETACH_INLINE:-}" = "1" ]; then
        "$@" </dev/null >/dev/null 2>&1
        return 0
    fi
    if [ -z "${DETACH_NO_SETSID:-}" ] && command -v setsid >/dev/null 2>&1; then
        setsid "$@" </dev/null >/dev/null 2>&1 &
    else
        "$@" </dev/null >/dev/null 2>&1 &
    fi
    disown 2>/dev/null || true
    return 0
}

detach_queued() {
    _dq_key="$1"
    shift
    _dq_cleanup=""
    if [ "${1:-}" = "--cleanup" ]; then
        _dq_cleanup="$2"
        shift 2
    fi
    if [ "${HIMMEL_DETACH_INLINE:-}" = "1" ]; then
        "$@" </dev/null >/dev/null 2>&1
        return 0
    fi
    _dq_script="${_DETACH_LIB_DIR:-}/../hooks/stop-queue.mjs"
    if [ "${HIMMEL_STOP_QUEUE_OFF:-}" != "1" ] && [ -n "${_DETACH_LIB_DIR:-}" ] \
        && [ -f "$_dq_script" ] && command -v node >/dev/null 2>&1; then
        if [ -n "$_dq_cleanup" ]; then
            node "$_dq_script" enqueue --key "$_dq_key" --cleanup "$_dq_cleanup" -- "$@" </dev/null >/dev/null 2>&1 && return 0
        else
            node "$_dq_script" enqueue --key "$_dq_key" -- "$@" </dev/null >/dev/null 2>&1 && return 0
        fi
    fi
    detach_run "$@"
}
