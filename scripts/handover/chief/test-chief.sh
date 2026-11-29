#!/usr/bin/env bash
# shellcheck disable=SC2015
# scripts/handover/chief/test-chief.sh — RED/GREEN suite for chief.sh
#
# Every case runs against a TEMP handover root AND a throwaway fixture
# "repo" (a fresh `git init` holding REAL copies of scripts/handover,
# scripts/lib and docs/handover, the rest of scripts/ and docs/ symlinked
# back to this checkout's real ones): chief.sh resolves its own "repo"
# from its OWN location (`git -C $HERE rev-parse --git-common-dir`),
# never the cwd, and git resolves a symlinked dir
# physically -- so a symlinked scripts/ would resolve to this checkout's
# PRIMARY, whose path lives under this operator's real home directory, embed
# it into every doc chief.sh writes and trip the private-string-leak check
# (case 8). The suite runs chief.sh from the fixture's copy, so the
# resolved repo path is a clean /tmp path.
#
# Platform guard: POSIX bash 3.2+; exercises chief.sh, whose --arm
# launches through konsole (Linux/KDE) or the konsole-macos.sh shim on
# macOS (see chief.sh's own header) — same platform scope.
set -uo pipefail
KP=HIMMEL

# `next` leaves the relay-on-live marker by default; unsetting the bus name keeps 6e the one bus-identity row
unset HIMMEL_BUS_NAME
# a session launched on a set context window exports it; the context rows set their own
unset CHIEF_CONTEXT
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_REAL="$(cd "$HERE/../../.." && pwd)"
QL="$REPO_REAL/scripts/handover/queue-lock.sh"
# shellcheck source=../../lib/permission-test.sh
. "$HERE/../../lib/permission-test.sh"
# shellcheck source=../../lib/host-caps.sh
. "$HERE/../../lib/host-caps.sh"
# shellcheck source=../../lib/timeout-bin.sh
. "$HERE/../../lib/timeout-bin.sh"
# Cases 27/29/30/40 need a real symlink, 31/32/33/36/39/41/42 a
# chmod / `mkdir -m` that sticks -- neither holds on Git Bash / NTFS, so those
# cases SKIP there (measured, not keyed off uname) rather than fail.
HOST_SYMLINKS_REAL=0; host_symlinks_real && HOST_SYMLINKS_REAL=1
HOST_MODES_STICK=0; host_modes_stick && HOST_MODES_STICK=1

# Templated (BSD/macOS mktemp requires one); refuse loudly on failure BEFORE
# the EXIT trap is registered — an empty $tmp would otherwise make the trap
# clean up the wrong thing.
tmp="$(mktemp -d "${TMPDIR:-/tmp}/chief-test.XXXXXX")" || { echo "test-chief: mktemp -d failed" >&2; exit 1; }
tmp="$(cd "$tmp" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"; mkdir -p "$HOME"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY

# Root/slug fallback cases must not read the operator's config, and a worker's
# launch repo must not contaminate the --arm fixture. Release discovery is fixture-only.
export HIMMEL_CONFIG_DIR="$tmp/config" HIMMEL_RELEASE_STATE_DIR="$tmp/releases"
unset HEADED_ARM_REPO
export UNGUARDED_LAUNCH_OK=1  # scratch --project fixtures; the guard rows drop it

# chief.sh records the launch context of the chief it prints a
# launch line for, under ${HIMMELCTL_CACHE_DIR:-$HOME/.claude/himmel}/launch-logs.
# Pin that dir under $tmp for the WHOLE suite so no case can leave a fixture row
# (session DEMO-nextleg-...) in the operator's real launch-record directory.
export HIMMELCTL_CACHE_DIR="$tmp/himmelctl-cache"
unset CLAUDE_CODE_SESSION_ID

# registry_lookup_for_project() falls back
# to $HOME/.claude/handover/registry.json when HANDOVER_REGISTRY is unset. Pin
# it to a path that never exists for the WHOLE suite, so every --project case
# that doesn't set its own scratch registry stays hermetic -- never reads the
# operator's real registry (Do-Not: tests use scratch copies only).
export HANDOVER_REGISTRY="$tmp/no-registry-for-this-suite.json"

# chief.sh renders the resolved inbox path into every doc. Pin
# BRIDGE_ROOT under $tmp for the WHOLE suite so no doc embeds the operator's
# real home directory (case 8 scans the temp root for private strings).
export BRIDGE_ROOT="$tmp/bridge"

# `next` pre-fills the HANDOFF through handoff-facts.sh, which reads
# the bank and open PRs. Stub both for the WHOLE suite so no case reads the real
# bank or calls gh.
printf '#!/usr/bin/env bash\necho "bank-preflight: worker=unknown five_hour=9.0 seven_day=91.0 extra_usage=n/a"\necho PROCEED\n' > "$tmp/facts-bank.sh"
printf '#!/usr/bin/env bash\necho "#5 [DEMO-1] stub pr (feat/x)"\n' > "$tmp/facts-prs.sh"
export HANDOFF_FACTS_BANK="$tmp/facts-bank.sh" HANDOFF_FACTS_PRS="$tmp/facts-prs.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/must-resume-rows.sh"
mkdir -p "$tmp/no-mirror"
export CHIEF_MUST_RESUME_ROWS="$tmp/must-resume-rows.sh" NEXT_DISPATCH_MIRROR="$tmp/no-mirror" HIMMEL_JIRA_MIRROR="$tmp/no-jira-mirror"
# `next` refuses on an open PR with no live worker or queue hold (orphan-pr-check.sh):
# an empty PR list for the whole suite keeps every case off the real gh; the orph8501 case sets its own.
printf '[]\n' > "$tmp/orphan-prs-none.json"
export ORPHAN_PR_CHECK_PRS="$tmp/orphan-prs-none.json" CHIEF_DUTY_SWEEP_PRS="$tmp/orphan-prs-none.json" TICKET_STATUS_STATE_DIR="$tmp/ticket-status-state"
printf '#!/usr/bin/env bash\necho "# open-notes: complete n=0 unverified=0 merge_hidden=0 mirror_cursor_age_min=0"\n' > "$tmp/open-notes-none.sh"
export HIMMEL_TEST_FIXTURE=1 CHIEF_OPEN_NOTES="$tmp/open-notes-none.sh"
# `next` pre-computes ACTION ZERO through action-zero.sh. A stub keeps every case
# fast and keeps the lock sweep's host names out of case 8's leak scan; case 90
# runs the real script.
printf '#!/usr/bin/env bash\necho "== STUB action-zero"\n' > "$tmp/az-stub.sh"
export ACTION_ZERO_SCRIPT="$tmp/az-stub.sh"

fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

# A hand-made outgoing doc: `next` refuses one with no real `## Current direction` block.
stub_doc() { printf '%s\n' "$1" '' '## Current direction' '' 'In work: the fixture.'; }

fixture_repo="$tmp/repo"
mkdir -p "$fixture_repo"
git init -q "$fixture_repo"
mkdir -p "$fixture_repo/scripts" "$fixture_repo/docs"
for _e in "$REPO_REAL"/scripts/* "$REPO_REAL"/docs/*; do
    case "$_e" in
        "$REPO_REAL/scripts/handover"|"$REPO_REAL/scripts/lib") cp -R "$_e" "$fixture_repo/scripts/" ;;
        "$REPO_REAL/docs/handover") cp -R "$_e" "$fixture_repo/docs/" ;;
        "$REPO_REAL"/scripts/*) ln -s "$_e" "$fixture_repo/scripts/${_e##*/}" ;;
        *) ln -s "$_e" "$fixture_repo/docs/${_e##*/}" ;;
    esac
done
C="$fixture_repo/scripts/handover/chief/chief.sh"
# A failed bus register refuses a chief launch, so the fixture
# carries an always-OK bus at the default CLI path; the bus rows bring their own.
mkdir -p "$fixture_repo/marketplace/plugins/himmel-bus/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fixture_repo/marketplace/plugins/himmel-bus/bin/bus"
chmod +x "$fixture_repo/marketplace/plugins/himmel-bus/bin/bus"

root="$tmp/handovers"
mkdir -p "$root"
today="$(date +%F)"

# root_digest_of <canonical-root> -- mirrors chief.sh's _chief_sha256_8:
# first 8 hex chars of the sha256 of the resolved, canonicalized handover
# root. $root is already canonical here (built via `pwd -P`
# above), so no realpath step is needed for fixture roots.
root_digest_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        printf '%s' "$1" | sha256sum | cut -d' ' -f1 | cut -c1-8
    else
        printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1 | cut -c1-8
    fi
}
root_digest="$(root_digest_of "$root")"

chief_root() {  # chief_root <root> <args...> -- invoke chief.sh with
                  # cwd pinned to the fixture repo, against an ARBITRARY
                  # handover root (used by cases exercising a non-default
                  # root, e.g. one containing a space). CHIEF_WORK_DIR is
                  # pinned to an isolated fixture dir so the eager work-dir
                  # hardening never touches, and every case
                  # here never collides on, the REAL live
                  # /tmp/himmel-chief-<uid> tree other running chiefs use.
    local r="$1"; shift
    ( cd "$fixture_repo" && HANDOVER_DIR="$r" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR="$tmp/defaultwork" bash "$C" "$@" )
}

chief() { chief_root "$root" "$@"; }

# --- 0: the date pin. chief.sh re-reads `date +%F` on every call while $today
# is read once above, so a suite that crosses UTC midnight (run
# 40604087236 shard 2: docs named 2026-10-28, expected 2026-10-27) fails every
# later row that names a doc. $flip0 is a clock already past midnight.
datepin="$tmp/datepin"; mkdir -p "$datepin"
printf '#!/bin/sh\nif [ "$*" = "+%%F" ]; then echo %s; else exec %s "$@"; fi\n' "$today" "$(command -v date)" > "$datepin/date"; chmod +x "$datepin/date"
PATH="$datepin:$PATH"; export PATH
flip0="$tmp/flipdate"; mkdir -p "$flip0"
printf '#!/bin/sh\nif [ "$*" = "+%%F" ]; then echo 2099-01-01; else exec %s "$@"; fi\n' "$(command -v date)" > "$flip0/date"; chmod +x "$flip0/date"
check "0 the date pin leads the PATH every child process of the suite inherits" "$(bash -c 'printf %s "${PATH%%:*}"')" "$datepin"
check "0 the date pin holds the suite's day against a clock past midnight" "$(PATH="${datepin:-/nonexistent}:$flip0:$PATH" date +%F)" "$today"
root0="$tmp/root0"; mkdir -p "$root0"
rc0=0
PATH="${datepin:-/nonexistent}:$flip0:$PATH" chief_root "$root0" new --bucket midnight >/dev/null 2>&1 || rc0=$?
check "0 chief new succeeds" "$rc0" "0"
check "0 chief new names its doc for the suite's day against a clock past midnight" "$([ -f "$root0/tester/midnight/DEMO-nextleg-${today}A-chief.md" ] && echo yes)" "yes"

# Acquire prints the token backticked
# ("release-token: `<token>`"); strip a matched pair so callers get the bare
# token either way -- a no-op on the pre-2910 bare form.
token_of() {
    local t
    t="$(printf '%s\n' "$1" | sed -n 's/^release-token: //p')"
    t="${t#\`}"
    t="${t%\`}"
    printf '%s' "$t"
}

# --- 1/2/3/4: new, placeholder cleanliness, lock lifecycle, idempotent bump
docA="$root/tester/demorepo/DEMO-nextleg-${today}A-chief.md"
docB="$root/tester/demorepo/DEMO-nextleg-${today}B-chief.md"

out1="$(chief new --bucket demorepo)"
check "1 new writes the chief doc" "$([ -f "$docA" ] && echo yes)" "yes"
check "1 Telegram metadata records the chief bucket" "$(grep -c '"bucket":"demorepo"' "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}A-chief.md.meta.json" 2>/dev/null || true)" "1"
check "2 doc has no surviving placeholder" "$(grep -c '{{' "$docA" 2>/dev/null)" "0"
# The step-10/11 commands carry the RESOLVED literal inbox path,
# never a ${BRIDGE_ROOT:-...} expansion guard-pr-check-literal denies.
check "2b doc has no BRIDGE_ROOT expansion" "$(grep -c 'BRIDGE_ROOT' "$docA" 2>/dev/null)" "0"
# shellcheck disable=SC2016  # literal, unexpanded on purpose
check "2b step-10/11 commands carry no \${ expansion" "$(grep -E 'chief-wait.sh|`: >> ' "$docA" 2>/dev/null | grep -cF '${')" "0"
check "2b doc names the BRIDGE_ROOT override inbox literally" "$(grep -cF "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}A-chief.md" "$docA" 2>/dev/null)" "3"
docInboxDefault="$root/tester/inboxdefault/DEMO-nextleg-${today}A-chief.md"
outInbox="$( unset BRIDGE_ROOT; HOME="$tmp/inboxhome" chief new --bucket inboxdefault 2>&1 )"
tokenInbox="$(token_of "$outInbox")"
# Release now: a held lock's owner files carry the host name (case 8 leak scan).
HANDOVER_DIR="$root" bash "$QL" release "$docInboxDefault" "$tokenInbox" >/dev/null 2>&1
check "2c unset BRIDGE_ROOT renders the HOME default inbox literally" "$(grep -cF "$tmp/inboxhome/.claude/handover/bridge/consoles/DEMO-nextleg-${today}A-chief.md" "$docInboxDefault" 2>/dev/null)" "3"

check "3 new prints release-token" "$(printf '%s\n' "$out1" | grep -c '^release-token: ')" "1"
token1="$(token_of "$out1")"
rc_held=0
HANDOVER_DIR="$root" bash "$QL" status "$docA" >/dev/null 2>&1 || rc_held=$?
check "3 lock held after acquire" "$rc_held" "11"
HANDOVER_DIR="$root" bash "$QL" release "$docA" "$token1" >/dev/null 2>&1
rc_freed=0
HANDOVER_DIR="$root" bash "$QL" status "$docA" >/dev/null 2>&1 || rc_freed=$?
check "3 lock freed after release" "$rc_freed" "0"

# --- 3b: `chief new` acquires FOR the chief it launches, from inside the
# invoking session. That session's self-heartbeat must not keep the launched
# chief's lock fresh (it would blind the sweep's idle detection), so the lock
# stays STALE once its own heartbeat ages out. A worker's own acquire is
# unchanged (test-queue-lock.sh T90).
xdg3b="$tmp/xdg3b"; mkdir -p "$xdg3b"; chmod 700 "$xdg3b"
docOB="$root/tester/onbehalf/DEMO-nextleg-${today}A-chief.md"
outOB="$(XDG_RUNTIME_DIR="$xdg3b" QUEUE_LOCK_SESSION_SCOPE=scope-invoker chief new --bucket onbehalf 2>/dev/null)"
tokenOB="$(token_of "$outOB")"
ownerOB="$(grep -l -F "$docOB" "$root"/.locks/queue/*/owner.json 2>/dev/null | head -1)"
if [ -n "$ownerOB" ]; then
    sed -i.bak 's/"heartbeat":"[^"]*"/"heartbeat":"2020-01-01T00:00:00Z"/' "$ownerOB" && rm -f "$ownerOB.bak"
fi
rc_hbOB=0
printf '{"session_id":"scope-invoker"}' | XDG_RUNTIME_DIR="$xdg3b" QUEUE_LOCK_SESSION_SCOPE=scope-invoker bash "$QL" self-heartbeat >/dev/null 2>&1 || rc_hbOB=$?
check "3b the invoker's self-heartbeat command itself succeeds" "$rc_hbOB" "0"
check "3b the invoker's self-heartbeat leaves a chief-launched lock's heartbeat untouched" "$(grep -c '"heartbeat":"2020-01-01T00:00:00Z"' "$ownerOB" 2>/dev/null)" "1"
rc_idle=0
HANDOVER_DIR="$root" bash "$QL" status "$docOB" >/dev/null 2>&1 || rc_idle=$?
check "3b a chief-launched lock goes STALE (rc 12), so the sweep shows it idle" "$rc_idle" "12"
# control: once the invoker ADOPTS the lock, the same self-heartbeat DOES refresh
# it, so the untouched result above is the missing registration, not a no-op hook.
rc_adoptOB=0
HANDOVER_DIR="$root" XDG_RUNTIME_DIR="$xdg3b" QUEUE_LOCK_SESSION_SCOPE=scope-invoker bash "$QL" adopt "$docOB" "$tokenOB" >/dev/null 2>&1 || rc_adoptOB=$?
check "3b control: adopt registers the lock and exits 0" "$rc_adoptOB" "0"
printf '{"session_id":"scope-invoker"}' | XDG_RUNTIME_DIR="$xdg3b" QUEUE_LOCK_SESSION_SCOPE=scope-invoker bash "$QL" self-heartbeat >/dev/null 2>&1
check "3b control: an adopted chief-launched lock IS refreshed by the invoker's self-heartbeat" "$(grep -c '"heartbeat":"2020-01-01T00:00:00Z"' "$ownerOB" 2>/dev/null)" "0"
HANDOVER_DIR="$root" bash "$QL" release "$docOB" "$tokenOB" >/dev/null 2>&1

sumA_before="$(cksum < "$docA")"
t4_start=$SECONDS
out4="$(chief new --bucket demorepo)"
# Bash 3.2's ${var//pat/rep} render burned ~60 s per call on macOS
# (Linux: <1 s). Generous bound; RED only reproduces on bash 3.2 / macOS.
check "4 new renders in bounded time" "$([ $((SECONDS - t4_start)) -lt 20 ] && echo yes)" "yes"
# render_template must splice values LITERALLY ('&', backslash,
# '/', '$', quotes, newline).
(
    # shellcheck disable=SC2317,SC2329  # called by the eval'd render_template
    err() { echo "$@" >&2; }
    eval "$(sed -n '/^render_template() {/,/^}/p' "$C")"
    tpl="$REPO_REAL/docs/handover/chief-template.md"
    # shellcheck disable=SC2016  # literal, unexpanded on purpose
    rv='a&b\c/$d"q
line2'
    set --
    for _k in $(grep -o '{{[A-Z_]*}}' "$tpl" | sort -u | tr -d '{}'); do set -- "$@" "$_k" "$rv-$_k"; done
    render_template "$tpl" "$tmp/render-new.md" "$@"
) || echo "render row setup failed" >&2
# shellcheck disable=SC2016  # literal, unexpanded on purpose
check "4 render_template: every placeholder became the literal value" "$(grep -oF 'a&b\c/$d"q' "$tmp/render-new.md" | wc -l | tr -d ' ')" "$(grep -o '{{[A-Z_]*}}' "$REPO_REAL/docs/handover/chief-template.md" | wc -l | tr -d ' ')"
check "4 render_template: multiline value tail preserved" "$(grep -oE 'line2-[A-Z_]+' "$tmp/render-new.md" | wc -l | tr -d ' ')" "$(grep -o '{{[A-Z_]*}}' "$REPO_REAL/docs/handover/chief-template.md" | wc -l | tr -d ' ')"
check "4 render_template: no placeholder survives" "$(grep -c '{{[A-Z_]*}}' "$tmp/render-new.md")" "0"
check "4 second new writes B" "$([ -f "$docB" ] && echo yes)" "yes"
sumA_after="$(cksum < "$docA")"
check "4 A byte-identical after second new" "$sumA_before" "$sumA_after"
token4="$(token_of "$out4")"
HANDOVER_DIR="$root" bash "$QL" release "$docB" "$token4" >/dev/null 2>&1

# --- 5: --dry-run writes nothing --------------------------------------
before5="$(find "$root" -type f | sort)"
out5="$(chief new --bucket dryrepo --dry-run)"
after5="$(find "$root" -type f | sort)"
check "5 dry-run writes nothing" "$before5" "$after5"
check "5 dry-run prints would-doc" "$(printf '%s\n' "$out5" | grep -c '^would-doc: ')" "1"

# --- 5b: chiefs default to 1m/auto, not standard.
out5b="$(unset CHIEF_CONTEXT; chief new --bucket dryrepo5b --dry-run)"
check "5b default launch line carries --autocompact auto" \
    "$(printf '%s\n' "$out5b" | grep -c -- '--autocompact auto')" "1"
check "5b default launch line carries no --autocompact 200000" \
    "$(printf '%s\n' "$out5b" | grep -c -- '--autocompact 200000')" "0"
# The chief launch line applies the chief plugin profile.
check "5b launch line carries --settings <chief profile>" \
    "$(printf '%s\n' "$out5b" | grep -c -- 'claude --settings [^ ]*/console.json --model ')" "1"
# The lean chief carries its own 1 KB reply-style brief, not the i-have-adhd plugin.
check "5b launch line carries --append-system-prompt-file <chief-adhd-brief.md>" \
    "$(printf '%s\n' "$out5b" | grep -c -- '--append-system-prompt-file [^ ]*/docs/handover/chief-adhd-brief.md --autocompact ')" "1"
# --- 5e: a missing chief brief refuses the launch line. The tree's scripts/
# links to the real scripts but it has no docs/, so the brief is absent.
t5e="$tmp/tree5e"; mkdir -p "$t5e/scripts"
for _e5e in "$(cd "$HERE/../.." && pwd)"/*; do ln -s "$_e5e" "$t5e/scripts/"; done
rc5e=0
out5e="$(cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR="$tmp/defaultwork" \
    bash "$t5e/scripts/handover/chief/chief.sh" new --bucket dryrepo5e --dry-run 2>&1)" || rc5e=$?
check "5e chief with no brief: exit 2" "$rc5e" "2"
check "5e chief with no brief: the refusal names the brief" \
    "$(printf '%s\n' "$out5e" | grep -c -- 'chief-adhd-brief.md is missing')" "1"
# The chief loads only its profile's MCP servers (no graphify).
check "5b launch line carries --mcp-config <console.mcp.json> --strict-mcp-config" \
    "$(printf '%s\n' "$out5b" | grep -c -- '--mcp-config [^ ]*/console.mcp.json --strict-mcp-config ')" "1"
# An allowlist that does not resolve (the settings still do) refuses
# the printed launch line: rc 2 and no launch line at all.
python3 - "$REPO_REAL/scripts/lanes/plugin-profiles.json" "$tmp/registry-5310.json" <<'PYE'
import json, sys
d = json.load(open(sys.argv[1]))
d["profiles"]["chief"]["mcpServers"] = ["qmd", "no-such-server-5310"]
json.dump(d, open(sys.argv[2], "w"))
PYE
rc5d=0
out5d="$(PLUGIN_PROFILES_REGISTRY="$tmp/registry-5310.json" chief new --bucket dryrepo5d --dry-run 2>&1)" || rc5d=$?
check "5d unresolvable MCP allowlist: chief new --dry-run exits 2" "$rc5d" "2"
check "5d unresolvable MCP allowlist: no launch line printed" \
    "$(printf '%s\n' "$out5d" | grep -c -- 'launch:')" "0"
out5c="$(CHIEF_CONTEXT=1m chief new --bucket dryrepo5c --dry-run)"
check "5c CHIEF_CONTEXT=1m launch line carries --autocompact auto" \
    "$(printf '%s\n' "$out5c" | grep -c -- '--autocompact auto')" "1"
check "5c CHIEF_CONTEXT=1m launch line carries no --autocompact 200000" \
    "$(printf '%s\n' "$out5c" | grep -c -- '--autocompact 200000')" "0"

# Catch chief default regressions and ignored CLI overrides.
out3884="$(unset CHIEF_CONTEXT; chief next --bucket demorepo --doc "$docA" --dry-run)"
check "3884 next defaults to --autocompact auto" \
    "$(printf '%s\n' "$out3884" | grep -c -- '--autocompact auto')" "1"
check "3884 next records 1m default auto" \
    "$(printf '%s\n' "$out3884" | grep -c -- "record-launch.sh DEMO-nextleg-${today}B-chief 1m default auto")" "1"
for command3884 in new next; do
    out3884="$(CHIEF_CONTEXT=1m chief "$command3884" --bucket demorepo --context standard --dry-run)"
    check "3884 $command3884 --context standard overrides env" \
        "$(printf '%s\n' "$out3884" | grep -c -- '--autocompact 200000')" "1"
    check "3884 $command3884 standard source is explicit" \
        "$(printf '%s\n' "$out3884" | grep -c -- 'standard explicit 200000')" "1"
    out3884="$(CHIEF_CONTEXT=standard chief "$command3884" --bucket demorepo --context=1m --dry-run)"
    check "3884 $command3884 --context=1m overrides env" \
        "$(printf '%s\n' "$out3884" | grep -c -- '1m explicit auto')" "1"
    rc3884=0
    out3884="$(chief "$command3884" --bucket demorepo --context bogus --dry-run 2>&1)" || rc3884=$?
    check "3884 $command3884 bogus context refused" "$rc3884" "2"
    check "3884 $command3884 bogus diagnostic" \
        "$(printf '%s\n' "$out3884" | grep -c -- '--context must be 1m or standard')" "1"
done
out3884="$(CHIEF_CONTEXT=standard chief new --bucket dry3884 --dry-run)"
check "3884 env opt-down is explicit" \
    "$(printf '%s\n' "$out3884" | grep -c -- 'standard explicit 200000')" "1"
resolved3884="$(. "$REPO_REAL/scripts/lib/chief-context.sh"; chief_context_default 0 1m; printf '%s %s' "$CHIEF_CONTEXT_RESOLVED_MODE" "$CHIEF_CONTEXT_RESOLVED_SOURCE")"
check "3884 non-chief ignores env and stays standard" "$resolved3884" "standard default"

# --- 5d: the printed launch line must clear the inherited
# child-session marker. An operator pastes this line into a terminal that was
# itself spawned from a claude session, so CLAUDE_CODE_CHILD_SESSION=1,
# CLAUDE_PID and CLAUDE_CODE_SESSION_ID are live in that shell's environment.
# Without an `env -u` prefix the new chief adopts them, writes no transcript,
# and cannot read its own context fill -- which is the handover trigger its
# operating contract is built on. headed-arm.sh already does this for the worker
# path; the printed line was missed.
for v in CLAUDE_CODE_CHILD_SESSION CLAUDE_PID CLAUDE_CODE_SESSION_ID CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN CLAUDE_JOB_DIR NO_COLOR; do
    check "5d launch line unsets $v" \
        "$(printf '%s\n' "$out5b" | grep -c -- "-u $v")" "1"
done
check "5d launch line forces session persistence" \
    "$(printf '%s\n' "$out5b" | grep -c -- 'CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1')" "1"
# The env prefix must precede the binary, not trail it -- `claude ... env -u X`
# would pass the flags to claude as arguments instead of scrubbing anything.
check "5d env prefix precedes the claude binary" \
    "$(printf '%s\n' "$out5b" | grep -c -E '^(would-)?launch: cd [^;]* && \{ bash [^;]*record-launch.sh [^;]*; (if \[ -f [^;]*chief-bus-exec.sh \]; then bash [^;]*chief-bus-exec.sh [^;]* -- )?env( -u [A-Z_]+)+ CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=[0-9]+ CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS=[0-9]+( TMPDIR=[^ ]+ CLAUDE_CODE_TMPDIR=[^ ]+)? CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 claude ')" "1"

# --- 6: next writes the successor stub + predecessor HANDOFF ----------
doc6A="$root/tester/nextrepo/DEMO-nextleg-${today}A-chief.md"
doc6B="$root/tester/nextrepo/DEMO-nextleg-${today}B-chief.md"
handoff6A="$root/tester/nextrepo/DEMO-nextleg-${today}A-chief-HANDOFF.md"

out6a="$(chief new --bucket nextrepo)"
token6a="$(token_of "$out6a")"
# a WRAPPED worker whose doc names a PR that is still open is carried into the HANDOFF
# (the stub PR set above is just #5); a WRAPPED worker naming a closed PR is not.
printf '%s\n' '# worker' '## Results' '- 10:00 READY 5 aaaa GREEN' '- 10:05 WRAPPED — done' > "$root/tester/nextrepo/DEMO-1-N9-wrapped.md"
printf '%s\n' '# worker' '## Results' '- 10:00 READY 77 bbbb GREEN' '- 10:05 WRAPPED — done' > "$root/tester/nextrepo/DEMO-2-N8-closed.md"
printf '{"schema":1,"legs":[{"label":"N9","doc":"%s"},{"label":"N8","doc":"%s"}]}\n' "$root/tester/nextrepo/DEMO-1-N9-wrapped.md" "$root/tester/nextrepo/DEMO-2-N8-closed.md" > "$root/tester/nextrepo/DEMO-nextleg-${today}A-chief.fleet.json"
out6next="$(chief next --bucket nextrepo)"
check "6 next writes successor stub" "$([ -f "$doc6B" ] && echo yes)" "yes"
# The outgoing chief is told, once, what its tail is: relay, wait for LIVE with no waiter, wrap, stop.
check "6 next without --arm prints no after-next line: an unarmed successor never reports LIVE" \
    "$(printf '%s\n' "$out6next" | grep -c '^after-next:')" "0"
check "6 next still arms the relay and the handover mode (control)" \
    "$(printf '%s\n' "$out6next" | grep -c '^\(relay-on-live\|handover-mode\): ')" "2"
check "6 Telegram metadata records the successor bucket" "$(grep -c '"bucket":' "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}B-chief.md.meta.json" 2>/dev/null || true)" "1"
check "6 next writes predecessor HANDOFF" "$([ -f "$handoff6A" ] && echo yes)" "yes"
check "6 successor stub names the predecessor" "$(grep -c "DEMO-nextleg-${today}A-chief.md" "$doc6B")" "1"
check "6 successor has no surviving placeholder" "$(grep -c '{{' "$doc6B" 2>/dev/null)" "0"
check "6 successor has no BRIDGE_ROOT expansion" "$(grep -c 'BRIDGE_ROOT' "$doc6B" 2>/dev/null)" "0"
check "6 successor names its inbox literally" "$(grep -cF "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}B-chief.md" "$doc6B" 2>/dev/null)" "3"
check "6 handoff has no surviving placeholder" "$(grep -c '{{' "$handoff6A" 2>/dev/null)" "0"
# The mechanical fields are pre-filled by handoff-facts.sh (the
# bank and PR commands are stubbed above), so the chief writes only judgement
# notes; and `next` puts the predecessor's waiter in handover mode.
check "6 handoff pre-fills the usage line" "$(grep -c '^\*\*Usage at write:\*\* 5-hour 9.0 %, 7-day 91.0 %' "$handoff6A")" "1"
check "6 handoff pre-fills the open PRs" "$(grep -c '^#5 \[DEMO-1\] stub pr' "$handoff6A")" "1"
check "6 handoff keeps no sha/url placeholder" "$(grep -E '^\*\*(Head|Usage at write):\*\*' "$handoff6A" | grep -c '<sha>\|<origin url>\|<n> %')" "0"
check "6 handoff carries a WRAPPED worker whose PR is still open" "$(grep -c '^- PR #5 (N9), orphan since .*DEMO-1-N9-wrapped.md' "$handoff6A")" "1"
check "6 handoff omits a WRAPPED worker whose PR is closed" "$(grep -c '^- PR #77' "$handoff6A")" "0"
check "6 handoff section tells the successor to disposition before dispatch" "$(grep -c '^## Wrapped with open PR' "$handoff6A")" "1"
check "6 handoff leaves one judgement-notes block" "$(grep -c '^## Rulings and judgement notes' "$handoff6A")" "1"
check "6 next puts the predecessor waiter in handover mode" "$(cat "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}A-chief.md.handover" 2>/dev/null)" "DEMO-nextleg-${today}B-chief"

# --- 6c: the GENERATED stub and HANDOFF must not tell the
# successor to mint and rotate a fresh nonce per worker -- worker-preface.md (the
# authority) says a relay MAY keep the worker's token. Asserted on the emitted
# files, not the templates: this is what every chief hand-patched.
stale6c='mint a fresh|rotate nonces to|hands you a fresh token per worker'
check "6c control: the stale-rotation pattern matches the pre-#967 wording" \
    "$(printf '%s\n' 'So, per worker: mint a fresh B-<worker>-<hex> token, hand it to the predecessor' | grep -icE "$stale6c")" "1"
check "6c successor stub carries no mint-and-rotate instruction" \
    "$(tr '\n' ' ' < "$doc6B" | tr -s ' ' | grep -icE "$stale6c")" "0"
check "6c HANDOFF carries no mint-and-rotate instruction" \
    "$(tr '\n' ' ' < "$handoff6A" | tr -s ' ' | grep -icE "$stale6c")" "0"
check "6c successor stub says rotation is not a precondition of succession" \
    "$(tr '\n' ' ' < "$doc6B" | tr -s ' ' | grep -c 'rotation is not a precondition')" "1"
check "6c HANDOFF says a relay MAY keep the worker's token" \
    "$(tr '\n' ' ' < "$handoff6A" | tr -s ' ' | grep -c 'MAY keep')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc6A" "$token6a" >/dev/null 2>&1

# --- 6d: a plain `next` leaves the marker (line 1 successor, line 2 its doc) beside the
# predecessor's inbox; --no-relay-on-live leaves none; both flags are next-only.
out6da="$(chief new --bucket reldemo)"
token6da="$(token_of "$out6da")"
doc6dA="$root/tester/reldemo/DEMO-nextleg-${today}A-chief.md"
doc6dB="$root/tester/reldemo/DEMO-nextleg-${today}B-chief.md"
mark6d="$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}A-chief.md.relay-on-live"
rm -f "$doc6dB" "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}A-chief.md.handover" "$mark6d"
chief next --bucket reldemo --doc "$doc6dA" >/dev/null
chief next --bucket reldemo --doc "$doc6dA" --no-relay-on-live >/dev/null 2>&1  # stops at the successor doc the first call made
check "6d next --no-relay-on-live disarms an earlier marker even when it stops at the existing successor doc" "$([ -f "$mark6d" ] && echo yes || echo no)" "no"
check "6d that opt-out retry leaves the successor doc alone" "$([ -f "$doc6dB" ] && echo yes || echo no)" "yes"
rm -f "$doc6dB" "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}A-chief.md.handover"
printf 'STALE\n' > "$mark6d"
mkdir "$mark6d.tmp"  # a directory at the temp name makes the marker write fail
chief next --bucket reldemo --doc "$doc6dA" >/dev/null 2>&1
check "6d a failed marker write removes an earlier attempt's marker" "$([ -f "$mark6d" ] && echo yes || echo no)" "no"
rmdir "$mark6d.tmp"
rm -f "$doc6dB" "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}A-chief.md.handover"
chief next --bucket reldemo >/dev/null
check "6d plain next writes the successor session on line 1" "$(sed -n 1p "$mark6d" 2>/dev/null)" "DEMO-nextleg-${today}B-chief"
check "6d plain next writes the successor doc on line 2" "$(sed -n 2p "$mark6d" 2>/dev/null)" "$doc6dB"
rm -f "$doc6dB" "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}A-chief.md.handover" "$mark6d"
chief next --bucket reldemo --relay-on-live >/dev/null
check "6d next --relay-on-live is still accepted and writes the marker" "$(sed -n 1p "$mark6d" 2>/dev/null)" "DEMO-nextleg-${today}B-chief"
check "6d --relay-on-live is next-only" "$(chief new --bucket reldemo2 --relay-on-live >/dev/null 2>&1; echo $?)" "1"
check "6d --no-relay-on-live is next-only" "$(chief new --bucket reldemo2 --no-relay-on-live >/dev/null 2>&1; echo $?)" "1"
# 6e: a chief with a bus identity gets the marker without the flag, so its waiter runs
# relay-batch.sh (bus record + SendMessage lines) instead of a hand relay that leaves the
# workers with no bus edge to the successor.
rm -f "$doc6dB" "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}A-chief.md.handover" "$mark6d"
rc6e=0
HIMMEL_BUS_NAME="DEMO-nextleg-${today}A-chief" chief next --bucket reldemo >/dev/null || rc6e=$?
check "6e bus-identified next succeeds" "$rc6e" "0"
check "6e next from a bus-identified chief writes the relay-on-live marker unasked" "$(sed -n 1p "$mark6d" 2>/dev/null)" "DEMO-nextleg-${today}B-chief"
rm -f "$doc6dB" "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}A-chief.md.handover" "$mark6d"
HIMMEL_BUS_NAME="DEMO-nextleg-${today}A-chief" chief next --bucket reldemo --no-relay-on-live >/dev/null
check "6e --no-relay-on-live wins over a bus identity" "$([ -f "$mark6d" ] && echo yes || echo no)" "no"
HANDOVER_DIR="$root" bash "$QL" release "$doc6dA" "$token6da" >/dev/null 2>&1

# --- 6b: --doc outside the successor's own state dir --------------------
# The predecessor lives under a DIFFERENT bucket than the one this `next`
# invocation targets; its HANDOFF must land beside the predecessor doc, not
# in the successor's state_dir.
out6ba="$(chief new --bucket outsidesrc)"
token6ba="$(token_of "$out6ba")"
doc6bSrc="$root/tester/outsidesrc/DEMO-nextleg-${today}A-chief.md"
handoff6bSrc="$root/tester/outsidesrc/DEMO-nextleg-${today}A-chief-HANDOFF.md"
handoff6bWrong="$root/tester/outsidedst/DEMO-nextleg-${today}A-chief-HANDOFF.md"
doc6bDst="$root/tester/outsidedst/DEMO-nextleg-${today}B-chief.md"

chief next --bucket outsidedst --doc "$doc6bSrc" >/dev/null
check "6b next --doc still writes the successor stub into its own state_dir" "$([ -f "$doc6bDst" ] && echo yes)" "yes"
check "6b next --doc writes the HANDOFF beside the predecessor" "$([ -f "$handoff6bSrc" ] && echo yes)" "yes"
check "6b next --doc does not write the HANDOFF into the successor's state_dir" "$([ -f "$handoff6bWrong" ] && echo yes || echo no)" "no"
check "6b successor stub names a resolvable (absolute) HANDOFF reference" "$(grep -cF "$handoff6bSrc" "$doc6bDst")" "1"
# shellcheck disable=SC2016 # Match literal Markdown backticks, not command substitution.
successor6b_ref="$(sed -n 's/^Run ACTION ZERO from `\([^`]*\)` unchanged.*/\1/p' "$handoff6bSrc")"
check "6b HANDOFF names the absolute cross-bucket successor" "$successor6b_ref" "$doc6bDst"
case "$successor6b_ref" in
    /*) successor6b_path="$successor6b_ref" ;;
    *) successor6b_path="$(dirname "$handoff6bSrc")/$successor6b_ref" ;;
esac
check "6b successor reference resolves from the HANDOFF directory" "$([ -f "$successor6b_path" ] && echo yes)" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$doc6bSrc" "$token6ba" >/dev/null 2>&1

# --- 7: next --arm with a stub arm target ------------------------------
doc7A="$root/tester/armrepo/DEMO-nextleg-${today}A-chief.md"
session7B="DEMO-nextleg-${today}B-chief"
# Signal/log live under a chain-identity subdir ($slug-$bucket-$digest), not
# $workdir directly -- bucket-only-differing chains
# must not collide on the same signal/log path, and chains under
# DIFFERENT handover roots must not collide either, hence the root digest).
log7B="$tmp/work/tester-armrepo-${root_digest}/launch-${session7B}.log"

cat > "$tmp/stub-arm.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = --role ] && shift 2
echo "armed: name=$1 doc=$2 signal=$3 deadline=$4 context=${7:-${CHIEF_CONTEXT:-default}}" >> "$5"
echo "predecessor=${HIMMEL_CHIEF_PREDECESSOR:-unset}" >> "$5"
STUB
chmod +x "$tmp/stub-arm.sh"

out7a="$(chief new --bucket armrepo)"
token7a="$(token_of "$out7a")"
out7b="$( ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_HEADED_ARM="$tmp/stub-arm.sh" CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$tmp/work" CHIEF_CONTEXT=1m \
    bash "$C" next --bucket armrepo --arm --deadline-min 0 --context standard ) )"
check "7 next --arm reports armed" "$(printf '%s\n' "$out7b" | grep -c '^armed: ')" "1"
check "7 arm log written" "$([ -f "$log7B" ] && echo yes)" "yes"
check "3884 explicit context reaches actual arm input" "$(grep -c 'context=standard$' "$log7B")" "1"
check "3884 explicit context agrees with printed launch" "$(printf '%s\n' "$out7b" | grep -c -- 'standard explicit 200000')" "1"
check "7 arm log carries armed/signal/deadline/session" \
    "$(grep -cE "armed: name=${session7B} doc=.* signal=.*sig-${session7B} deadline=[0-9]+" "$log7B" 2>/dev/null)" "1"
check "7945 next --arm exports the predecessor's session name to the arm" \
    "$(grep -c "^predecessor=DEMO-nextleg-${today}A-chief\$" "$log7B")" "1"
check "7 next --arm tells the outgoing chief to relay, re-arm the muted waiter once, read nothing, wrap on LIVE and stop" \
    "$(printf '%s\n' "$out7b" | grep -c '^after-next: .*re-arm the muted waiter once.*read nothing.*chief.sh wrap.*stop')" "1"
check "7 next --arm prints the after-next line once, after the armed: line" \
    "$(printf '%s\n' "$out7b" | grep -n '^\(armed\|after-next\):' | cut -d: -f2 | tr '\n' ' ')" "armed after-next "
HANDOVER_DIR="$root" bash "$QL" release "$doc7A" "$token7a" >/dev/null 2>&1
# a refused arm prints no after-next line: the outgoing chief must not be told to stop for a successor that never launched
cat > "$tmp/stub-arm-fail.sh" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
chmod +x "$tmp/stub-arm-fail.sh"
out7fa="$(chief new --bucket armfail)"
token7fa="$(token_of "$out7fa")"
out7f="$( ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_HEADED_ARM="$tmp/stub-arm-fail.sh" CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$tmp/work" CHIEF_CONTEXT=1m \
    bash "$C" next --bucket armfail --arm --deadline-min 0 --context standard ) 2>/dev/null || true )"
check "7 a failed arm prints no after-next line" "$(printf '%s\n' "$out7f" | grep -c '^after-next:')" "0"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/armfail/DEMO-nextleg-${today}A-chief.md" "$token7fa" >/dev/null 2>&1

cat > "$tmp/stub-arm-wait.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = --role ] && shift 2
end=$(( $(date +%s) + 20 ))
while [ ! -e "$3" ]; do
    [ "$(date +%s)" -lt "$end" ] || { echo "never-started" >> "$5"; exit 0; }
    sleep 1
done
echo "started" >> "$5"
STUB
chmod +x "$tmp/stub-arm-wait.sh"
arm_11889() {
    ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
        CHIEF_HEADED_ARM="$tmp/stub-arm-wait.sh" CHIEF_WORK_DIR="$tmp/work" CHIEF_CONTEXT=1m \
        CHIEF_SIGNAL_GRACE_SEC="$2" bash "$C" next --bucket "$1" --arm --deadline-min 60 --context standard ) >/dev/null 2>&1
}
wait_11889() {
    local i
    for i in $(seq 1 25); do
        grep -qE '^(never-)?started$' "$1" 2>/dev/null && break
        sleep 1
    done
    grep -E '^(never-)?started$' "$1" 2>/dev/null | tail -n 1
}
session11889="DEMO-nextleg-${today}B-chief"
out11889a="$(chief new --bucket armwait)"
token11889a="$(token_of "$out11889a")"
check "11889 next --arm exits 0 on the grace row" "$(arm_11889 armwait 2; echo "$?")" "0"
check "11889 e2e: the successor starts on the grace with no hand touch and no turn end" \
    "$(wait_11889 "$tmp/work/tester-armwait-${root_digest}/launch-${session11889}.log")" "started"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/armwait/DEMO-nextleg-${today}A-chief.md" "$token11889a" >/dev/null 2>&1
out11889b="$(chief new --bucket armfill)"
token11889b="$(token_of "$out11889b")"
check "11889 next --arm exits 0 on the HANDOFF-fill row" "$(arm_11889 armfill 600; echo "$?")" "0"
handoff11889b="$root/tester/armfill/DEMO-nextleg-${today}A-chief-HANDOFF.md"
sig11889b="$tmp/work/tester-armfill-${root_digest}/sig-${session11889}"
for _w in $(seq 1 20); do pgrep -f "signal-fire $handoff11889b" >/dev/null && break; sleep 0.5; done
sleep 3
check "11889 a long grace holds the signal while the HANDOFF keeps its placeholders" \
    "$(pgrep -f "signal-fire $handoff11889b" >/dev/null && [ ! -e "$sig11889b" ] && echo held || echo fired)" "held"
# shellcheck disable=SC2016
sed 's/`<[^`]*>`/`filled`/g' "$handoff11889b" > "$handoff11889b.tmp" && mv "$handoff11889b.tmp" "$handoff11889b"
check "11889 e2e: filling the HANDOFF starts the successor with no hand touch and no turn end" \
    "$(wait_11889 "$tmp/work/tester-armfill-${root_digest}/launch-${session11889}.log")" "started"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/armfill/DEMO-nextleg-${today}A-chief.md" "$token11889b" >/dev/null 2>&1
out11889c="$(chief new --bucket armgone)"
token11889c="$(token_of "$out11889c")"
check "11889 next --arm exits 0 on the removed-HANDOFF row" "$(arm_11889 armgone 10; echo "$?")" "0"
handoff11889c="$root/tester/armgone/DEMO-nextleg-${today}A-chief-HANDOFF.md"
sig11889c="$tmp/work/tester-armgone-${root_digest}/sig-${session11889}"
check "11889 the removed-HANDOFF row removes a real HANDOFF before the signal fires" \
    "$([ -f "$handoff11889c" ] && [ ! -e "$sig11889c" ] && rm "$handoff11889c" && echo removed-unfired)" "removed-unfired"
sleep 3
check "11889 a removed HANDOFF does not fire the signal before the grace" \
    "$(pgrep -f "signal-fire $handoff11889c" >/dev/null && [ ! -e "$sig11889c" ] && echo held || echo fired)" "held"
check "11889 e2e: a HANDOFF removed mid-wait still starts the successor at the grace" \
    "$(wait_11889 "$tmp/work/tester-armgone-${root_digest}/launch-${session11889}.log")" "started"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/armgone/DEMO-nextleg-${today}A-chief.md" "$token11889c" >/dev/null 2>&1

# --- 8: no private-string leak -----------------------------------------
# leak-pattern-allow: this line and the next NAME the banned words in order
# to detect them; excluded below (by the same marker) when scanning THIS
# file, so the detector's own pattern is never mistaken for a leak.
BANNED='overlord|yotamleo|luna|cachyos' # leak-pattern-allow
# the exact collection flag "-c luna" (after the line start or a space, before a space or the line end) is a search command, not a leak # leak-pattern-allow
COLLECTION_FLAG_SED='s/(^| )-c luna( |$)/\1\2/g' # leak-pattern-allow
# leak_scan [FILE] — print the lines of FILE, or of stdin, naming a banned word once the flag is stripped.
leak_scan() {
    sed -E "$COLLECTION_FLAG_SED" "$@" 2>/dev/null | grep -iE "$BANNED"
}
leak_free() {
    local matches
    matches="$(leak_scan "$1" | grep -vc 'leak-pattern-allow')"
    [ "$matches" = "0" ] && echo yes || echo no
}
# The temp-root scan is narrowly exempted for the queue-lock RELEASE TOKEN
# the {{RELEASE_TOKEN}} placeholder deliberately writes into every chief
# doc: its shape is "<hostname>-pid<N>" (queue-lock.sh's
# _ql_default_session), and on a station whose hostname itself happens to
# contain one of the banned words above, the token trips this scan on the
# very string it exists to embed. This is REQUIRED, not a leak: the
# launched chief (on --arm, its ONLY channel) needs the token to release
# its own lock; these documents live only in the operator's private
# handover state repo, never in-tree (the checks below this one scan
# in-tree files and are untouched, exactly as strict as before); and the
# state repo's own gitleaks config already allowlists this exact token
# shape for this exact reason. The exemption is narrow and self-verifying,
# never a blanket allowlist of a banned word anywhere under the root: only
# a LINE shaped like a release token is filtered out of the leak scan, and
# every such line must carry a token this run actually saw `new` print — an
# unrelated
# leak, or a line that merely LOOKS token-shaped, still fails loudly.
known_tokens=("$token1" "$token4" "$token6a" "$token6ba" "$token6da" "$token7a" "$token7fa" "$token11889a" "$token11889b" "$token11889c" "$tokenInbox" "$tokenOB")
token_residual() {
    local token
    for token in "$@"; do
        [ -n "$token" ] || { echo "empty release-token capture" >&2; return 2; }
    done
    # Match the entire indented token line in chief-template.md, not a
    # substring. Scan raw content, without grep's filename/line prefixes.
    grep -vxFf <(printf '   %s\n' "$@") || [ "$?" -eq 1 ]
}
token_rc=0
token_residual "${known_tokens[@]}" </dev/null || token_rc=$?
check "8 every known release token was actually captured" "$token_rc" "0"
leak_lines="$(grep -rhEi "$BANNED" "$root" 2>/dev/null | leak_scan)"
leak_residual="$(printf '%s\n' "$leak_lines" | token_residual "${known_tokens[@]}")"
check "8 no leak under the temp handover root (excluding exact release-token lines)" \
    "$(printf '%s\n' "$leak_residual" | grep -c .)" "0"
check "8 exact known token line is exempt" \
    "$(printf '   %s\n' "$token1" | token_residual "${known_tokens[@]}")" ""
# A legitimate token must not hide an unrelated banned value on the same line.
mixed_line="   $token1 ${BANNED%%|*}"
check "8 negative control: a known token plus a banned value remains a leak" \
    "$(printf '%s\n' "$mixed_line" | token_residual "${known_tokens[@]}")" "$mixed_line"
empty_rc=0
printf '%s\n' "$mixed_line" | token_residual "$token1" "" >/dev/null 2>&1 || empty_rc=$?
check "8 negative control: an empty token capture is rejected" "$empty_rc" "2"
check "8 no leak in chief.sh" "$(leak_free "$C")" "yes"
check "8 no leak in test-chief.sh" "$(leak_free "$HERE/test-chief.sh")" "yes"
check "8 no leak in chief-template.md" "$(leak_free "$REPO_REAL/docs/handover/chief-template.md")" "yes"
check "8 no leak in chief-handoff-template.md" "$(leak_free "$REPO_REAL/docs/handover/chief-handoff-template.md")" "yes"
check "8 no leak in worker-brief-template.md" "$(leak_free "$REPO_REAL/docs/handover/worker-brief-template.md")" "yes"
# The collection name in a search command (-c luna) is allowed; any other luna still trips the scan. # leak-pattern-allow
leakf8="$(mktemp "${TMPDIR:-/tmp}/leakf8.XXXXXX")" || exit 1
printf 'run qmd query -c luna "topic" now\n' > "$leakf8" # leak-pattern-allow
check "8 control: the collection flag alone is not a leak" "$(leak_free "$leakf8")" "yes"
printf 'run qmd query -c luna "topic" the luna vault\n' > "$leakf8" # leak-pattern-allow
check "8 control: a bare luna on the same line as the flag still fails" "$(leak_free "$leakf8")" "no" # leak-pattern-allow
printf 'run qmd query station-c luna "topic"\n' > "$leakf8" # leak-pattern-allow
check "8 control: a flag glued to a word before it still fails" "$(leak_free "$leakf8")" "no" # leak-pattern-allow
printf 'see /home/x/luna/handovers\n' > "$leakf8" # leak-pattern-allow
check "8 control: a /luna/ path still fails" "$(leak_free "$leakf8")" "no" # leak-pattern-allow
printf 'run qmd query -c lunar "topic"\n' > "$leakf8" # leak-pattern-allow
check "8 control: -c followed by a longer word starting luna still fails" "$(leak_free "$leakf8")" "no" # leak-pattern-allow
printf 'run qmd query -c luna/x "topic"\n' > "$leakf8" # leak-pattern-allow
check "8 control: -c luna/x (a path) still fails" "$(leak_free "$leakf8")" "no" # leak-pattern-allow
# The scan's own control, on stdin as the temp-root scan feeds it: a widened sed goes RED here.
scan_control() {
    if [ "$(printf 'run -c luna now\n' | leak_scan | grep -c .)" = "0" ] && # leak-pattern-allow
        [ "$(printf 'the luna vault\n' | leak_scan | grep -c .)" = "1" ]; then # leak-pattern-allow
        echo ok
    else
        echo red
    fi
}
check "8 control: the shared scan strips only the flag" "$(scan_control)" "ok"
check "8 control: a sed widened to any luna goes RED" "$(COLLECTION_FLAG_SED='s/luna//g'; scan_control)" "red" # leak-pattern-allow
rm -f "$leakf8"
check "8 no leak in running-a-chief.md" "$(leak_free "$REPO_REAL/docs/handover/running-a-chief.md")" "yes"
check "8 no leak in .claude/commands/chief.md" "$(leak_free "$REPO_REAL/.claude/commands/chief.md")" "yes"

# --- 9: unresolvable handover root exits 2, writes nothing -------------
badroot="$tmp/does-not-exist"
rc9=0
chief_badroot() { ( cd "$fixture_repo" && HANDOVER_DIR="$badroot" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO bash "$C" new --bucket demorepo9 ); }
chief_badroot >/dev/null 2>&1 || rc9=$?
check "9 unresolvable root exits 2" "$rc9" "2"
check "9 unresolvable root writes nothing" "$([ -e "$badroot" ] && echo yes || echo no)" "no"

# --- 10: --name is slugified --------------------------------------------
# .locks/ is excluded from both snapshots: queue-lock.sh legitimately writes
# there (outside any bucket) on every `new`, unrelated to --name handling.
before10="$(find "$root" -type f -not -path "$root/.locks/*" | sort)"
out10="$(chief new --bucket namebucket --name '../evil-chief')"
docNameSlug="$root/tester/namebucket/DEMO-nextleg-${today}A-evil-chief.md"
check "10 --name is slugified into the doc path" "$([ -f "$docNameSlug" ] && echo yes)" "yes"
token10="$(token_of "$out10")"
after10_outside="$(find "$root" -type f -not -path "$root/.locks/*" -not -path "$root/tester/namebucket/*" | sort)"
check "10 nothing written outside state_dir" "$before10" "$after10_outside"
HANDOVER_DIR="$root" bash "$QL" release "$docNameSlug" "$token10" >/dev/null 2>&1

# --- 11: next --doc <A> twice never re-renders an existing successor ----
out11a="$(chief new --bucket dupenext)"
token11a="$(token_of "$out11a")"
doc11A="$root/tester/dupenext/DEMO-nextleg-${today}A-chief.md"
doc11B="$root/tester/dupenext/DEMO-nextleg-${today}B-chief.md"

chief next --bucket dupenext --doc "$doc11A" >/dev/null
check "11 first next --doc writes B" "$([ -f "$doc11B" ] && echo yes)" "yes"
sum11B_before="$(cksum < "$doc11B")"
rc11=0
chief next --bucket dupenext --doc "$doc11A" >/dev/null 2>&1 || rc11=$?
check "11 second next --doc <same A> exits non-zero" "$([ "$rc11" -ne 0 ] && echo yes)" "yes"
sum11B_after="$(cksum < "$doc11B")"
check "11 second next --doc <same A> leaves B byte-identical" "$sum11B_before" "$sum11B_after"
HANDOVER_DIR="$root" bash "$QL" release "$doc11A" "$token11a" >/dev/null 2>&1

# --- 12: named chains can hand over -------------------------------------
out12a="$(chief new --bucket nightbucket --name night-chief)"
token12a="$(token_of "$out12a")"
doc12A="$root/tester/nightbucket/DEMO-nextleg-${today}A-night-chief.md"
check "12 new --name night-chief writes A-night doc" "$([ -f "$doc12A" ] && echo yes)" "yes"

chief next --bucket nightbucket --name night-chief >/dev/null
doc12B="$root/tester/nightbucket/DEMO-nextleg-${today}B-night-chief.md"
check "12 next --name night-chief writes B-night doc" "$([ -f "$doc12B" ] && echo yes)" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$doc12A" "$token12a" >/dev/null 2>&1

# --- 12b: next --doc alone derives a non-default name from the basename -
out12ba="$(chief new --bucket nightsrc --name night-chief)"
token12ba="$(token_of "$out12ba")"
doc12bA="$root/tester/nightsrc/DEMO-nextleg-${today}A-night-chief.md"
chief next --bucket nightdst --doc "$doc12bA" >/dev/null
doc12bB="$root/tester/nightdst/DEMO-nextleg-${today}B-night-chief.md"
check "12b next --doc (no --name) derives the chain name from the doc basename" "$([ -f "$doc12bB" ] && echo yes)" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$doc12bA" "$token12ba" >/dev/null 2>&1

# --- 13: a failed queue-lock acquire aborts before the launch line -------
lockfail_doc="$root/tester/lockfail/DEMO-nextleg-${today}A-chief.md"
foreign_out="$(HANDOVER_DIR="$root" bash "$QL" acquire "$lockfail_doc" foreign-session)"
foreign_token="$(token_of "$foreign_out")"
rc13=0
out13="$(chief new --bucket lockfail 2>&1)" || rc13=$?
check "13 queue-lock acquire failure prints no launch line" "$(printf '%s\n' "$out13" | grep -c '^launch: ')" "0"
check "13 queue-lock acquire failure exits non-zero" "$([ "$rc13" -ne 0 ] && echo yes)" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$lockfail_doc" "$foreign_token" >/dev/null 2>&1

# --- 14: --deadline-min with a leading zero is not read as octal --------
# A prior version of this case never checked either invocation actually
# succeeded or that a deadline was parsed at all: two empty operands
# subtract to 0, "passing" the tolerance check vacuously. Assert rc=0 and a
# non-empty integer parse on BOTH sides before ever comparing them.
rc14a=0
out14a="$(chief new --bucket deadlinetest --dry-run --arm --deadline-min 8)" || rc14a=$?
check "14 --deadline-min 8 succeeds" "$rc14a" "0"
rc14b=0
out14b="$(chief new --bucket deadlinetest --dry-run --arm --deadline-min 08)" || rc14b=$?
check "14 --deadline-min 08 succeeds" "$rc14b" "0"
dl_a="$(printf '%s\n' "$out14a" | sed -n 's/.*deadline=\([0-9]*\).*/\1/p' | head -n 1)"
dl_b="$(printf '%s\n' "$out14b" | sed -n 's/.*deadline=\([0-9]*\).*/\1/p' | head -n 1)"
check "14 deadline for --deadline-min 8 parsed as a non-empty integer" "$(printf '%s' "$dl_a" | grep -Ec '^[0-9]+$')" "1"
check "14 deadline for --deadline-min 08 parsed as a non-empty integer" "$(printf '%s' "$dl_b" | grep -Ec '^[0-9]+$')" "1"
diff14=$(( dl_b - dl_a ))
[ "$diff14" -ge 0 ] || diff14=$(( -diff14 ))
check "14 --deadline-min 08 parses like 8 (no octal error)" "$([ "$diff14" -le 2 ] && echo yes)" "yes"

# --- 15: fallback discovery survives a space in the handover root -------
# Predecessor dated YESTERDAY (portable epoch-based computation: GNU `date
# -d @epoch`, falling back to BSD `date -r epoch`), so the today-letter loop
# in resolve_predecessor misses and the glob fallback is what actually runs.
root_sp="$tmp/adj sp"
mkdir -p "$root_sp/tester/spacerepo"
today_epoch="$(date -u -d "$today" +%s 2>/dev/null || date -u -j -f %F "$today" +%s 2>/dev/null)"  # gnu-ok: BSD fallback follows
yesterday_epoch=$(( today_epoch - 86400 ))
yesterday="$(date -u -d "@$yesterday_epoch" +%F 2>/dev/null || date -u -r "$yesterday_epoch" +%F 2>/dev/null)"
predoc15="$root_sp/tester/spacerepo/DEMO-nextleg-${yesterday}A-chief.md"
stub_doc predecessor > "$predoc15"
chief_root "$root_sp" next --bucket spacerepo >/dev/null 2>&1
doc15B="$root_sp/tester/spacerepo/DEMO-nextleg-${today}B-chief.md"
check "15 fallback discovery survives a space in the handover root" "$([ -f "$doc15B" ] && echo yes)" "yes"

# --- 16: new advances past an already-claimed letter --------------------
# Closes the check-then-write race: two concurrent `new` runs could
# otherwise both pick the same free letter, and the second would truncate
# the first's doc before either took its queue lock.
mkdir -p "$root/tester/racetest"
racetest_docA="$root/tester/racetest/DEMO-nextleg-${today}A-chief.md"
printf 'pre-existing content that must survive\n' > "$racetest_docA"
sum_racetestA_before="$(cksum < "$racetest_docA")"
out16="$(chief new --bucket racetest)"
token16="$(token_of "$out16")"
racetest_docB="$root/tester/racetest/DEMO-nextleg-${today}B-chief.md"
check "16 new advances past an already-claimed letter" "$([ -f "$racetest_docB" ] && echo yes)" "yes"
sum_racetestA_after="$(cksum < "$racetest_docA")"
check "16 the already-claimed doc is left untouched" "$sum_racetestA_before" "$sum_racetestA_after"
HANDOVER_DIR="$root" bash "$QL" release "$racetest_docB" "$token16" >/dev/null 2>&1

# --- 16b: exhaustion requires ALL 702 letters (A-Z, AA-ZZ) as real
# collisions, not arbitrary I/O errors. The boundary is
# 26 (single letters) to 702 (single + bijective base-26 double letters), since
# `new` rolls past Z instead of refusing there.
mkdir -p "$root/tester/exhausted"
for letter16 in {A..Z}; do
    printf 'claimed\n' > "$root/tester/exhausted/DEMO-nextleg-${today}${letter16}-chief.md"
done
for letter16a in {A..Z}; do
    for letter16b in {A..Z}; do
        printf 'claimed\n' > "$root/tester/exhausted/DEMO-nextleg-${today}${letter16a}${letter16b}-chief.md"
    done
done
rc16b=0
out16b="$(chief new --bucket exhausted 2>&1)" || rc16b=$?
check "16b all 702 letters (A-Z, AA-ZZ) claimed: exits 1" "$rc16b" "1"
check "16b all 702 letters claimed: reports past-ZZ exhaustion" "$(printf '%s\n' "$out16b" | grep -c 'past ZZ')" "1"

# A directory at candidate A is EISDIR, not an existing chief document.
blocked16A="$root/tester/createerror/DEMO-nextleg-${today}A-chief.md"
mkdir -p "$blocked16A"
rc16c=0
out16c="$(LC_ALL=C chief new --bucket createerror 2>&1)" || rc16c=$?
check "16c non-collision at A: exits 1" "$rc16c" "1"
check "16c non-collision at A: reports the underlying error" "$(printf '%s\n' "$out16c" | grep -ci 'is a directory')" "1"
check "16c non-collision at A: never tries B" "$([ -e "$root/tester/createerror/DEMO-nextleg-${today}B-chief.md" ] && echo yes || echo no)" "no"
check "16c non-collision at A: does not report exhaustion" "$(printf '%s\n' "$out16c" | grep -c 'all 26 letters')" "0"

# ENAMETOOLONG cannot be confused with any pre-existing candidate (even as root).
long16_name="$(printf '%0260d' 0)-chief"
rc16d=0
out16d="$(LC_ALL=C chief new --bucket longname --name "$long16_name" 2>&1)" || rc16d=$?
check "16d non-collision with no candidate: exits 1" "$rc16d" "1"
check "16d non-collision with no candidate: reports the underlying error" "$(printf '%s\n' "$out16d" | grep -ci 'file name too long')" "1"
check "16d non-collision with no candidate: does not report exhaustion" "$(printf '%s\n' "$out16d" | grep -c 'all 26 letters')" "0"

# --- 17: chains differing only by --bucket get different signal/log paths
# The session-name shape (<PREFIX>-nextleg-<date><letter>-<name>) is
# unchanged and thus identical between these two calls; only the work-dir
# path is namespaced by chain identity (slug+bucket).
out17a="$(chief new --bucket bucketa --dry-run --arm)"
out17b="$(chief new --bucket bucketb --dry-run --arm)"
sig17a="$(printf '%s\n' "$out17a" | sed -n 's/.*signal=\([^ ]*\).*/\1/p' | head -n 1)"
sig17b="$(printf '%s\n' "$out17b" | sed -n 's/.*signal=\([^ ]*\).*/\1/p' | head -n 1)"
log17a="$(printf '%s\n' "$out17a" | sed -n 's/.*log=\([^ ]*\).*/\1/p' | head -n 1)"
log17b="$(printf '%s\n' "$out17b" | sed -n 's/.*log=\([^ ]*\).*/\1/p' | head -n 1)"
check "17 signal path differs when only --bucket differs" "$([ -n "$sig17a" ] && [ "$sig17a" != "$sig17b" ] && echo yes)" "yes"
check "17 log path differs when only --bucket differs" "$([ -n "$log17a" ] && [ "$log17a" != "$log17b" ] && echo yes)" "yes"

# --- 17b: case 17's sibling -- chains under DIFFERENT handover roots that
# otherwise agree on slug/bucket/prefix/date/letter/name must not collide
# on the same signal/log path either. Same $root twice would
# reuse letter A on the second call, so use two disjoint fixture roots.
root17b1="$tmp/handovers-17b1"
root17b2="$tmp/handovers-17b2"
mkdir -p "$root17b1" "$root17b2"
out17c="$(chief_root "$root17b1" new --bucket samebucket --dry-run --arm)"
out17d="$(chief_root "$root17b2" new --bucket samebucket --dry-run --arm)"
sig17c="$(printf '%s\n' "$out17c" | sed -n 's/.*signal=\([^ ]*\).*/\1/p' | head -n 1)"
sig17d="$(printf '%s\n' "$out17d" | sed -n 's/.*signal=\([^ ]*\).*/\1/p' | head -n 1)"
log17c="$(printf '%s\n' "$out17c" | sed -n 's/.*log=\([^ ]*\).*/\1/p' | head -n 1)"
log17d="$(printf '%s\n' "$out17d" | sed -n 's/.*log=\([^ ]*\).*/\1/p' | head -n 1)"
check "17b signal path differs when only HANDOVER_DIR differs" "$([ -n "$sig17c" ] && [ "$sig17c" != "$sig17d" ] && echo yes)" "yes"
check "17b log path differs when only HANDOVER_DIR differs" "$([ -n "$log17c" ] && [ "$log17c" != "$log17d" ] && echo yes)" "yes"

# --- 18: next --doc <missing predecessor> refuses rather than fabricate -
before18="$(find "$root" -type f -not -path "$root/.locks/*" | sort)"
missing_doc="$root/tester/missingrepo/DEMO-nextleg-${today}A-chief.md"
rc18=0
chief next --bucket missingrepo --doc "$missing_doc" >/dev/null 2>&1 || rc18=$?
check "18 next --doc <missing predecessor> exits non-zero" "$([ "$rc18" -ne 0 ] && echo yes)" "yes"
after18="$(find "$root" -type f -not -path "$root/.locks/*" | sort)"
check "18 next --doc <missing predecessor> writes nothing" "$before18" "$after18"

# --- 19: a RELATIVE --doc outside state_dir still yields an absolute
# HANDOFF reference (canonicalised, not left relative to whatever cwd the
# successor happens to launch from).
out19a="$(chief new --bucket relsrc)"
token19a="$(token_of "$out19a")"
doc19A="$root/tester/relsrc/DEMO-nextleg-${today}A-chief.md"
handoff19A="$root/tester/relsrc/DEMO-nextleg-${today}A-chief-HANDOFF.md"
doc19B="$root/tester/reldst/DEMO-nextleg-${today}B-chief.md"
# chief() cd's into $fixture_repo before invoking chief.sh, and
# fixture_repo/root are both direct children of $tmp -- so this relative
# path, taken from that cwd, resolves to the same file as doc19A.
rel19_doc="../handovers/tester/relsrc/DEMO-nextleg-${today}A-chief.md"
chief next --bucket reldst --doc "$rel19_doc" >/dev/null
check "19 next --doc (relative) still writes the successor stub" "$([ -f "$doc19B" ] && echo yes)" "yes"
check "19 next --doc (relative) writes the HANDOFF beside the predecessor" "$([ -f "$handoff19A" ] && echo yes)" "yes"
check "19 successor stub names an ABSOLUTE HANDOFF reference" "$(grep -cF "$handoff19A" "$doc19B")" "1"
check "19 successor stub does not embed the relative --doc literally" "$(grep -cF '../handovers' "$doc19B")" "0"
HANDOVER_DIR="$root" bash "$QL" release "$doc19A" "$token19a" >/dev/null 2>&1

# --- 20: --prefix is refused, not silently rewritten, on a path-escape --
before20="$(find "$root" -type f -not -path "$root/.locks/*" | sort)"
rc20=0
chief new --bucket prefixtest --prefix '../OTHER' >/dev/null 2>&1 || rc20=$?
check "20 new --prefix '../OTHER' exits non-zero" "$([ "$rc20" -ne 0 ] && echo yes)" "yes"
after20="$(find "$root" -type f -not -path "$root/.locks/*" | sort)"
check "20 new --prefix '../OTHER' writes nothing" "$before20" "$after20"

# --- 21: a value containing '&' renders through the template intact ----
# (bash 5.2+'s patsub_replacement would otherwise treat an UNQUOTED '&' in
# the replacement as "insert the matched text").
root_amp="$tmp/hand&over"
mkdir -p "$root_amp"
out21="$(chief_root "$root_amp" new --bucket ampbucket)"
doc21="$root_amp/tester/ampbucket/DEMO-nextleg-${today}A-chief.md"
check "21 new with '&' in the handover root writes the doc" "$([ -f "$doc21" ] && echo yes)" "yes"
check "21 doc has no surviving placeholder" "$(grep -c '{{' "$doc21" 2>/dev/null)" "0"
check "21 doc contains the literal '&' path intact" "$([ "$(grep -cF "$root_amp" "$doc21")" -gt 0 ] && echo yes)" "yes"
token21="$(token_of "$out21")"
HANDOVER_DIR="$root_amp" bash "$QL" release "$doc21" "$token21" >/dev/null 2>&1

# --- 22: the resolved prefix is validated for EVERY source, not just the
# --prefix flag -- JIRA_PROJECT_KEY reaches the same path construction.
before22="$(find "$root" -type f -not -path "$root/.locks/*" | sort)"
rc22=0
( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY='../OTHER' \
    bash "$C" new --bucket envprefixtest ) >/dev/null 2>&1 || rc22=$?
check "22 JIRA_PROJECT_KEY='../OTHER' is refused" "$([ "$rc22" -ne 0 ] && echo yes)" "yes"
after22="$(find "$root" -type f -not -path "$root/.locks/*" | sort)"
check "22 JIRA_PROJECT_KEY='../OTHER' writes nothing" "$before22" "$after22"

# --- 23: HANDOFF creation is exclusive-create too, closing the same class
# of race the successor-doc claim closed: two `next` runs targeting
# DIFFERENT successor buckets but the SAME predecessor must not both
# render (and thereby clobber) the one shared HANDOFF.
out23a="$(chief new --bucket handoffracesrc)"
token23a="$(token_of "$out23a")"
doc23A="$root/tester/handoffracesrc/DEMO-nextleg-${today}A-chief.md"
handoff23A="$root/tester/handoffracesrc/DEMO-nextleg-${today}A-chief-HANDOFF.md"

chief next --bucket handoffracedst1 --doc "$doc23A" >/dev/null
doc23B1="$root/tester/handoffracedst1/DEMO-nextleg-${today}B-chief.md"
check "23 first next writes its own successor" "$([ -f "$doc23B1" ] && echo yes)" "yes"
check "23 first next creates the HANDOFF" "$([ -f "$handoff23A" ] && echo yes)" "yes"
sum23_before="$(cksum < "$handoff23A")"

chief next --bucket handoffracedst2 --doc "$doc23A" >/dev/null
doc23B2="$root/tester/handoffracedst2/DEMO-nextleg-${today}B-chief.md"
check "23 second next (different bucket, same predecessor) still writes its own successor" "$([ -f "$doc23B2" ] && echo yes)" "yes"
sum23_after="$(cksum < "$handoff23A")"
check "23 the shared HANDOFF is left byte-identical, not re-rendered" "$sum23_before" "$sum23_after"
HANDOVER_DIR="$root" bash "$QL" release "$doc23A" "$token23a" >/dev/null 2>&1

# --- 24: a non-writable predecessor directory aborts, rather than being
# misread as "HANDOFF already exists" -- `: >` under noclobber fails for
# ANY reason, not just a genuine collision.
out24a="$(chief new --bucket rodir)"
token24a="$(token_of "$out24a")"
doc24A="$root/tester/rodir/DEMO-nextleg-${today}A-chief.md"
chmod 555 "$root/tester/rodir"
if test_dir_unwritable "$root/tester/rodir" "24 non-writable predecessor dir"; then
    rc24=0
    out24b="$(chief next --bucket rodst --doc "$doc24A" 2>&1)" || rc24=$?
    check "24 non-writable predecessor dir: next --doc exits non-zero" "$([ "$rc24" -ne 0 ] && echo yes)" "yes"
    check "24 non-writable predecessor dir: no launch line printed" "$(printf '%s\n' "$out24b" | grep -c '^launch: ')" "0"
fi
chmod 755 "$root/tester/rodir"
HANDOVER_DIR="$root" bash "$QL" release "$doc24A" "$token24a" >/dev/null 2>&1

# --- 25: next is ATOMIC on the HANDOFF-create abort path -- it must not
# strand a successor stub the operator has to hand-delete before a retry.
# Three steps, the third being the actual control: abort, no stub left,
# THEN the identical retry with permissions restored must succeed -- proof
# recovery works, not just that something got deleted.
out25a="$(chief new --bucket atomicsrc)"
token25a="$(token_of "$out25a")"
doc25A="$root/tester/atomicsrc/DEMO-nextleg-${today}A-chief.md"
doc25B="$root/tester/atomicdst/DEMO-nextleg-${today}B-chief.md"
handoff25A="$root/tester/atomicsrc/DEMO-nextleg-${today}A-chief-HANDOFF.md"

chmod 555 "$root/tester/atomicsrc"
if test_dir_unwritable "$root/tester/atomicsrc" "25 HANDOFF-create abort / no stub / retry"; then
    rc25=0
    chief next --bucket atomicdst --doc "$doc25A" >/dev/null 2>&1 || rc25=$?
    check "25 step1: aborts non-zero" "$([ "$rc25" -ne 0 ] && echo yes)" "yes"
    check "25 step2: leaves no successor stub" "$([ -f "$doc25B" ] && echo yes || echo no)" "no"

    chmod 755 "$root/tester/atomicsrc"
    rc25b=0
    chief next --bucket atomicdst --doc "$doc25A" >/dev/null 2>&1 || rc25b=$?
    check "25 step3 (the control): the identical retry now succeeds" "$rc25b" "0"
    check "25 step3: the retry actually wrote the successor doc" "$([ -f "$doc25B" ] && echo yes)" "yes"
    check "25 step3: the retry actually wrote the HANDOFF" "$([ -f "$handoff25A" ] && echo yes)" "yes"
else
    chmod 755 "$root/tester/atomicsrc"
fi
HANDOVER_DIR="$root" bash "$QL" release "$doc25A" "$token25a" >/dev/null 2>&1

# --- 25b: the same abort / no stub / retry chain through HANDOFF rendering.
# An unresolved placeholder fails after the successor was already rendered.
render_tpl_dir="$tmp/render-failure-templates"
mkdir -p "$render_tpl_dir" "$root/tester/rendersrc"
cp "$REPO_REAL/docs/handover/chief-template.md" "$render_tpl_dir/chief-template.md"
printf '{{BROKEN_PLACEHOLDER}}\n' > "$render_tpl_dir/chief-handoff-template.md"
doc25bA="$root/tester/rendersrc/DEMO-nextleg-${today}A-chief.md"
doc25bB="$root/tester/renderdst/DEMO-nextleg-${today}B-chief.md"
handoff25bA="$root/tester/rendersrc/DEMO-nextleg-${today}A-chief-HANDOFF.md"
stub_doc predecessor > "$doc25bA"
rc25c=0
out25c="$(CHIEF_TEMPLATE_DIR="$render_tpl_dir" chief next --bucket renderdst --doc "$doc25bA" 2>&1)" || rc25c=$?
check "25b step1: render aborts with exit 1" "$rc25c" "1"
check "25b step1: failure names the unresolved placeholder" "$(printf '%s\n' "$out25c" | grep -c 'unresolved placeholder {{BROKEN_PLACEHOLDER}}')" "1"
check "25b step1: render failure prints no launch line" "$(printf '%s\n' "$out25c" | grep -c '^launch: ')" "0"
check "25b step2: leaves no successor stub" "$([ -e "$doc25bB" ] && echo yes || echo no)" "no"
check "25b step2: leaves no partial HANDOFF" "$([ -e "$handoff25bA" ] && echo yes || echo no)" "no"
cp "$REPO_REAL/docs/handover/chief-handoff-template.md" "$render_tpl_dir/chief-handoff-template.md"
rc25d=0
CHIEF_TEMPLATE_DIR="$render_tpl_dir" chief next --bucket renderdst --doc "$doc25bA" >/dev/null 2>&1 || rc25d=$?
check "25b step3 (the control): retry with repaired template succeeds" "$rc25d" "0"
check "25b step3: retry wrote the successor doc" "$([ -s "$doc25bB" ] && echo yes)" "yes"
check "25b step3: retry wrote the HANDOFF" "$([ -s "$handoff25bA" ] && echo yes)" "yes"

# --- 26: {{RELEASE_TOKEN}} carries the REAL acquired token into the doc on
# --arm -- the one path that had no other way to deliver it to the launched
# chief. A minimal stub template (this test's own, not the real one under
# docs/) isolates chief.sh's own contract: capture-and-embed, independent
# of when the template's own {{RELEASE_TOKEN}} lands. The control is the
# LAST check: releasing with the token READ OUT OF THE DOCUMENT must
# succeed -- asserting only that a token-shaped string is present would
# also pass on a wrong token.
stub_tpl_dir="$tmp/stub-templates"
mkdir -p "$stub_tpl_dir"
cat > "$stub_tpl_dir/chief-template.md" <<'EOF'
# {{LETTER}} stub
predecessor: {{PREDECESSOR}}
predecessor_handoff: {{PREDECESSOR_HANDOFF}}
session: {{SESSION_NAME}}
handover_root: {{HANDOVER_ROOT}}
state_dir: {{STATE_DIR}}
repo: {{REPO}}
prefix: {{PREFIX}}
bucket: {{BUCKET}}
kit: {{KIT}}
fill_signal: {{FILL_SIGNAL}}
fill_percent: {{FILL_PERCENT}}
release_token: {{RELEASE_TOKEN}}
EOF

out26="$( ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_TEMPLATE_DIR="$stub_tpl_dir" CHIEF_HEADED_ARM="$tmp/stub-arm.sh" \
    CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$tmp/work" \
    bash "$C" new --bucket tokenbucket --arm ) )"
doc26="$root/tester/tokenbucket/DEMO-nextleg-${today}A-chief.md"
token26_printed="$(token_of "$out26")"
check "26 new --arm prints a release-token line" "$([ -n "$token26_printed" ] && echo yes)" "yes"
check "26 doc has no surviving placeholder" "$(grep -c '{{' "$doc26" 2>/dev/null)" "0"
token26_in_doc="$(sed -n 's/^release_token: //p' "$doc26" | head -n 1)"
check "26 the token embedded in the doc matches the printed token" "$token26_in_doc" "$token26_printed"
rc26=0
HANDOVER_DIR="$root" bash "$QL" release "$doc26" "$token26_in_doc" >/dev/null 2>&1 || rc26=$?
check "26 the control: release using the token read out of the document succeeds" "$rc26" "0"

# --- 27: default work dir refuses a pre-created SYMLINK --
# Another local user could symlink the predictable default path elsewhere
# before this process's first run; the eager work-dir hardening must catch
# it regardless of --arm. TMPDIR is pointed at an isolated fixture dir (never
# real /tmp) and XDG_RUNTIME_DIR is unset so the TMPDIR-fallback branch of
# the resolution is the one under test.
if [ "$HOST_SYMLINKS_REAL" = 1 ]; then
tmp27="$tmp/c27"
mkdir -p "$tmp27/real-elsewhere"
ln -s "$tmp27/real-elsewhere" "$tmp27/himmel-chief-$(id -u)"
rc27=0
out27="$( ( cd "$fixture_repo" && env -u XDG_RUNTIME_DIR -u CHIEF_WORK_DIR \
    HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO TMPDIR="$tmp27" \
    bash "$C" new --bucket wdlinktest --dry-run ) 2>&1 )" || rc27=$?
check "27 symlinked default work dir: refuses with a distinct exit code" "$rc27" "3"
check "27 symlinked default work dir: stderr names the cause" "$(printf '%s\n' "$out27" | grep -ci symlink)" "1"
check "27 symlinked default work dir: never followed into real-elsewhere" "$([ -n "$(find "$tmp27/real-elsewhere" -mindepth 1 2>/dev/null)" ] && echo yes || echo no)" "no"
else
    host_skip "27 symlinked default work dir: ln -s does not make a real link on this host"
fi

# --- 28: default work dir refuses a directory owned by a DIFFERENT uid;
# skipped cleanly (never faked) if this host offers no way
# to arrange one without privileges we do not have.
if ! command -v sudo >/dev/null 2>&1 || ! sudo -n true >/dev/null 2>&1; then
    echo "ok - SKIPPED: default work dir owned by another uid (no passwordless privilege escalation on this host to arrange one - sudo -n true failed)"
else
    tmp28="$tmp/c28"
    mkdir -p "$tmp28/himmel-chief-$(id -u)"
    if sudo -n chown nobody:nobody "$tmp28/himmel-chief-$(id -u)" >/dev/null 2>&1; then
        rc28=0
        out28="$( ( cd "$fixture_repo" && env -u XDG_RUNTIME_DIR -u CHIEF_WORK_DIR \
            HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO TMPDIR="$tmp28" \
            bash "$C" new --bucket wdotheruid --dry-run ) 2>&1 )" || rc28=$?
        check "28 default work dir owned by another uid: refuses with a distinct exit code" "$rc28" "3"
        check "28 default work dir owned by another uid: stderr names the cause" "$(printf '%s\n' "$out28" | grep -ci owned)" "1"
        sudo -n chown "$(id -u):$(id -g)" "$tmp28/himmel-chief-$(id -u)" >/dev/null 2>&1
    else
        echo "ok - SKIPPED: default work dir owned by another uid (sudo -n chown to nobody:nobody failed - no usable privilege on this host)"
    fi
fi

# --- 29: two spellings of the SAME handover root (a symlink alias) must
# digest to the SAME chain dir -- canonicalization has to
# happen before hashing, or a symlinked root would silently degrade back
# into the very collision the digest exists to prevent.
if [ "$HOST_SYMLINKS_REAL" = 1 ]; then
root29_link="$tmp/handovers-symlink"
ln -s "$root" "$root29_link"
out29a="$(chief_root "$root" new --bucket digestsame --dry-run --arm)"
out29b="$(chief_root "$root29_link" new --bucket digestsame --dry-run --arm)"
sig29a="$(printf '%s\n' "$out29a" | sed -n 's/.*signal=\([^ ]*\).*/\1/p' | head -n 1)"
sig29b="$(printf '%s\n' "$out29b" | sed -n 's/.*signal=\([^ ]*\).*/\1/p' | head -n 1)"
check "29 root spelled via a symlink alias yields the SAME signal path" "$([ -n "$sig29a" ] && [ "$sig29a" = "$sig29b" ] && echo yes)" "yes"
else
    host_skip "29 symlink-aliased handover root: ln -s does not make a real link on this host"
fi

# --- 30: work-dir creation TOCTOU -- if another local process wins the race between chief.sh's
# `[ ! -e ]` absence check and its `mkdir -p` call, planting a directory or
# symlink first, `mkdir -p` treats the path as already-satisfied and returns
# 0 without creating anything; chief_workdir_ensure must not trust that
# silent success and skip validation -- it must always re-check what is
# actually at the path afterward. A real race cannot be scheduled
# deterministically, so a PATH stub for `mkdir` simulates the race winner:
# it plants a symlink at the exact target path (mirroring what a hostile
# local user's pre-created symlink looks like once `mkdir -p` sees the path
# as already existing) and exits 0 -- exactly what the real `mkdir -p` does
# in that situation -- instead of ever actually creating the target
# directory.
if [ "$HOST_SYMLINKS_REAL" = 1 ]; then
tmp30="$tmp/c30"
mkdir -p "$tmp30/bin" "$tmp30/elsewhere-30"
target30="$tmp30/himmel-chief-$(id -u)"
real_mkdir30="$(command -v mkdir)"
cat > "$tmp30/bin/mkdir" <<STUB_EOF
#!/usr/bin/env bash
for a in "\$@"; do
    if [ "\$a" = "$target30" ]; then
        ln -s "$tmp30/elsewhere-30" "$target30"
        exit 0
    fi
done
exec "$real_mkdir30" "\$@"
STUB_EOF
chmod +x "$tmp30/bin/mkdir"
rc30=0
out30="$( ( cd "$fixture_repo" && env -u XDG_RUNTIME_DIR -u CHIEF_WORK_DIR \
    HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO TMPDIR="$tmp30" \
    PATH="$tmp30/bin:$PATH" \
    bash "$C" new --bucket wdtoctou --dry-run ) 2>&1 )" || rc30=$?
check "30 work-dir creation TOCTOU: refuses with a distinct exit code" "$rc30" "3"
check "30 work-dir creation TOCTOU: stderr names the cause" "$(printf '%s\n' "$out30" | grep -ci symlink)" "1"
check "30 work-dir creation TOCTOU: never followed into elsewhere-30" "$([ -n "$(find "$tmp30/elsewhere-30" -mindepth 1 2>/dev/null)" ] && echo yes || echo no)" "no"
else
    host_skip "30 work-dir creation TOCTOU: ln -s does not make a real link on this host"
fi

# --- 31: XDG_RUNTIME_DIR itself group- or world-writable must NOT be
# trusted for the default work dir -- chief_workdir_ensure only validates the CHILD
# ($XDG_RUNTIME_DIR/himmel-chief) it creates; a local user with write
# access to the PARENT can still unlink/replace that child after
# validation completes (Unix permission semantics: write access to a
# directory controls its entries regardless of the entries' own
# permissions, absent a sticky bit like /tmp's). The selection must not
# prefer $XDG_RUNTIME_DIR when the directory itself is group- or
# world-writable; it must fall back to the uid-qualified TMPDIR path
# instead, exactly as it already does for a non-owned $XDG_RUNTIME_DIR.
if [ "$HOST_MODES_STICK" = 1 ]; then
tmp31="$tmp/c31"
mkdir -p "$tmp31/xdg" "$tmp31/tmp"
chmod 0777 "$tmp31/xdg"
out31="$( ( cd "$fixture_repo" && env -u CHIEF_WORK_DIR \
    HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    XDG_RUNTIME_DIR="$tmp31/xdg" TMPDIR="$tmp31/tmp" \
    bash "$C" new --bucket wdgwtest --dry-run --arm ) 2>&1 )"
sig31="$(printf '%s\n' "$out31" | sed -n 's/.*signal=\([^ ]*\).*/\1/p' | head -n 1)"
case "$sig31" in
    "$tmp31/xdg/himmel-chief/"*) sig31_branch=rejected ;;
    "$tmp31/tmp/himmel-chief-$(id -u)/"*) sig31_branch=fallback ;;
    *) sig31_branch="other:$sig31" ;;
esac
check "31 group/world-writable XDG_RUNTIME_DIR is not preferred" "$sig31_branch" "fallback"
else
    host_skip "31 group/world-writable XDG_RUNTIME_DIR: chmod does not stick on this host"
fi

# --- 32: a CHIEF_WORK_DIR override sitting under a group/world-writable,
# non-sticky PARENT must be refused -- chief_workdir_ensure only ever validates the override path
# itself, never its parent; an override is exactly as reachable by another
# local user as the default path, so an insecure parent lets that user
# swap the (validated) override directory out from under this process the
# same way an insecure XDG_RUNTIME_DIR could. A sticky bit (as /tmp
# normally has) would neutralize this, which is why the fixture parent is
# deliberately NOT sticky (0777, not 1777).
if [ "$HOST_MODES_STICK" = 1 ]; then
tmp32="$tmp/c32"
mkdir -p "$tmp32/parent"
chmod 0777 "$tmp32/parent"
out32="$( ( cd "$fixture_repo" && env -u XDG_RUNTIME_DIR \
    HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="$tmp32/parent/work" \
    bash "$C" new --bucket wdparent32 --dry-run ) 2>&1 )"; rc32=$?
check "32 CHIEF_WORK_DIR under an insecure parent: refuses with a distinct exit code" "$rc32" "3"
check "32 CHIEF_WORK_DIR under an insecure parent: stderr names the cause" "$(printf '%s\n' "$out32" | grep -ci parent)" "1"
else
    host_skip "32 CHIEF_WORK_DIR under an insecure parent: chmod does not stick on this host"
fi

# --- 33: the TMPDIR-fallback work dir's parent (normally /tmp, sticky) must
# be checked the same way when TMPDIR itself is overridden to a
# group/world-writable, non-sticky directory (TMPDIR half). No XDG_RUNTIME_DIR and no CHIEF_WORK_DIR
# override, so the default TMPDIR-fallback path is exercised directly.
if [ "$HOST_MODES_STICK" = 1 ]; then
tmp33="$tmp/c33"
mkdir -p "$tmp33/insecure-tmp"
chmod 0777 "$tmp33/insecure-tmp"
out33="$( ( cd "$fixture_repo" && env -u XDG_RUNTIME_DIR -u CHIEF_WORK_DIR \
    HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    TMPDIR="$tmp33/insecure-tmp" \
    bash "$C" new --bucket wdparent33 --dry-run ) 2>&1 )"; rc33=$?
check "33 TMPDIR-fallback under an insecure TMPDIR: refuses with a distinct exit code" "$rc33" "3"
check "33 TMPDIR-fallback under an insecure TMPDIR: stderr names the cause" "$(printf '%s\n' "$out33" | grep -ci parent)" "1"
else
    host_skip "33 TMPDIR-fallback under an insecure TMPDIR: chmod does not stick on this host"
fi

# --- 34: a sticky PARENT owned by neither root nor us must still be refused
# -- a blanket sticky exemption would accept
# any sticky directory, but the sticky bit only protects entries from users
# who are NOT the directory's own owner; the owner can still rename/unlink
# entries inside their own directory regardless of the sticky bit, so a
# sticky directory owned by an attacker is not actually safe. A real
# attacker-owned fixture cannot be built without root, so a PATH stub for
# `stat` reports a foreign uid for this one fixture path while every other
# `stat` call (including chief.sh's own real ones on other paths) passes
# through to the real binary unchanged.
tmp34="$tmp/c34"
mkdir -p "$tmp34/bin" "$tmp34/attacker-owned"
chmod 1777 "$tmp34/attacker-owned"
real_stat34="$(command -v stat)"
cat > "$tmp34/bin/stat" <<STUB_EOF
#!/usr/bin/env bash
if [ "\$1" = "-c" ] && [ "\$3" = "$tmp34/attacker-owned" ]; then
    case "\$2" in
        %a) echo 1777; exit 0 ;;
        %u) echo 31337; exit 0 ;;
    esac
fi
exec "$real_stat34" "\$@"
STUB_EOF
chmod +x "$tmp34/bin/stat"
out34="$( ( cd "$fixture_repo" && env -u XDG_RUNTIME_DIR -u CHIEF_WORK_DIR \
    HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    TMPDIR="$tmp34/attacker-owned" \
    PATH="$tmp34/bin:$PATH" \
    bash "$C" new --bucket wdparent34 --dry-run ) 2>&1 )"; rc34=$?
check "34 sticky but attacker-owned parent: refuses with a distinct exit code" "$rc34" "3"
check "34 sticky but attacker-owned parent: stderr names the cause" "$(printf '%s\n' "$out34" | grep -ci parent)" "1"

# --- 35 (control): a sticky parent owned by US (the real /tmp shape) must
# still be accepted -- proves the ownership check does not regress
# the plain /tmp case the sticky exemption exists for.
tmp35="$tmp/c35"
mkdir -p "$tmp35/self-owned"
chmod 1777 "$tmp35/self-owned"
rc35=0
( cd "$fixture_repo" && env -u XDG_RUNTIME_DIR -u CHIEF_WORK_DIR \
    HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    TMPDIR="$tmp35/self-owned" \
    bash "$C" new --bucket wdparent35 --dry-run ) >/dev/null 2>&1 || rc35=$?
check "35 sticky self-owned parent (real /tmp analogue): accepted" "$rc35" "0"

# --- 36: an insecure GRANDPARENT must be refused even when the immediate
# parent looks safe on its own:
# checking only the immediate parent leaves the rest of the ancestor
# chain unchecked; a local user with write access to a grandparent can
# rename/replace it, substituting the entire subtree including an
# otherwise-safe immediate parent.
if [ "$HOST_MODES_STICK" = 1 ]; then
tmp36="$tmp/c36"
mkdir -p "$tmp36/grandparent/parent"
chmod 0777 "$tmp36/grandparent"
chmod 0700 "$tmp36/grandparent/parent"
out36="$( ( cd "$fixture_repo" && env -u XDG_RUNTIME_DIR \
    HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="$tmp36/grandparent/parent/work" \
    bash "$C" new --bucket wdparent36 --dry-run ) 2>&1 )"; rc36=$?
check "36 insecure grandparent despite safe immediate parent: refuses with a distinct exit code" "$rc36" "3"
check "36 insecure grandparent despite safe immediate parent: stderr names the cause" "$(printf '%s\n' "$out36" | grep -ci parent)" "1"
else
    host_skip "36 insecure grandparent: chmod does not stick on this host"
fi

# --- 37: an attacker-owned parent that is NOT group/world-writable (e.g.
# mode 0755) must still be refused -- an ownership check on only the STICKY
# branch would leave this open; a non-writable-by-group/other directory was still accepted
# regardless of owner, but the owner of a directory can chmod it (or may
# already have owner-only write access at 0755) at any time after this
# check runs, so ownership by neither root nor us is disqualifying even
# when the current bits look tight. Same stat PATH-stub technique as case 34
# (no root available to build a real attacker-owned fixture).
tmp37="$tmp/c37"
mkdir -p "$tmp37/bin" "$tmp37/attacker-0755"
chmod 0755 "$tmp37/attacker-0755"
real_stat37="$(command -v stat)"
cat > "$tmp37/bin/stat" <<STUB_EOF
#!/usr/bin/env bash
if [ "\$1" = "-c" ] && [ "\$2" = "%u" ] && [ "\$3" = "$tmp37/attacker-0755" ]; then
    echo 31337; exit 0
fi
exec "$real_stat37" "\$@"
STUB_EOF
chmod +x "$tmp37/bin/stat"
out37="$( ( cd "$fixture_repo" && env -u XDG_RUNTIME_DIR -u CHIEF_WORK_DIR \
    HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    TMPDIR="$tmp37/attacker-0755" \
    PATH="$tmp37/bin:$PATH" \
    bash "$C" new --bucket wdparent37 --dry-run ) 2>&1 )"; rc37=$?
check "37 attacker-owned non-writable (0755) parent: refuses with a distinct exit code" "$rc37" "3"
check "37 attacker-owned non-writable (0755) parent: stderr names the cause" "$(printf '%s\n' "$out37" | grep -ci parent)" "1"

# --- 38 (control): a self-owned, non-writable (0755) parent must still be
# accepted -- proves the ownership-first ordering does not
# regress the ordinary, non-shared TMPDIR-fallback case.
tmp38="$tmp/c38"
mkdir -p "$tmp38/self-0755"
chmod 0755 "$tmp38/self-0755"
rc38=0
( cd "$fixture_repo" && env -u XDG_RUNTIME_DIR -u CHIEF_WORK_DIR \
    HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    TMPDIR="$tmp38/self-0755" \
    bash "$C" new --bucket wdparent38 --dry-run ) >/dev/null 2>&1 || rc38=$?
check "38 self-owned non-writable (0755) parent: accepted" "$rc38" "0"

# --- 39: a RELATIVE CHIEF_WORK_DIR must still walk the real ancestor
# chain above the current working directory -- a lexical `dirname` loop on a relative path like "work"
# stops at "." (dirname(".") is itself "."), so only the cwd is ever
# checked; canonicalizing to an absolute path first is required to reach an
# insecure ancestor sitting above cwd.
if [ "$HOST_MODES_STICK" = 1 ]; then
tmp39="$tmp/c39"
mkdir -p "$tmp39/insecure-ancestor/cwd-dir"
chmod 0777 "$tmp39/insecure-ancestor"
chmod 0700 "$tmp39/insecure-ancestor/cwd-dir"
out39="$( ( cd "$tmp39/insecure-ancestor/cwd-dir" && env -u XDG_RUNTIME_DIR \
    HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="work" \
    bash "$C" new --bucket wdparent39 --dry-run ) 2>&1 )"; rc39=$?
check "39 relative CHIEF_WORK_DIR under an insecure ancestor: refuses with a distinct exit code" "$rc39" "3"
check "39 relative CHIEF_WORK_DIR under an insecure ancestor: stderr names the cause" "$(printf '%s\n' "$out39" | grep -ci parent)" "1"
else
    host_skip "39 relative CHIEF_WORK_DIR under an insecure ancestor: chmod does not stick on this host"
fi

# --- 40: a symlink ANCESTOR of CHIEF_WORK_DIR must be resolved ONCE and
# the canonical form reused for every subsequent operation
# chief_workdir_ensure already refuses
# $workdir itself being a symlink, but a symlink one level UP (workdir's
# own last component still a plain, not-yet-existing directory) isn't
# caught by that -- ancestor validation ran against the canonicalized path,
# while creation/chain_dir previously kept the ORIGINAL, still-symlinked
# spelling, so a swapped symlink between check and use could redirect
# actual filesystem access to an unvalidated location. Proven here by
# asserting the printed --dry-run --arm paths resolve through the REAL
# target, never through the symlink spelling.
if [ "$HOST_SYMLINKS_REAL" = 1 ]; then
tmp40="$tmp/c40"
mkdir -p "$tmp40/real-target"
chmod 0700 "$tmp40/real-target"
ln -s "$tmp40/real-target" "$tmp40/linky"
out40="$( ( cd "$fixture_repo" && env -u XDG_RUNTIME_DIR \
    HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="$tmp40/linky/subdir" \
    bash "$C" new --bucket wdparent40 --dry-run --arm ) 2>&1 )"; rc40=$?
check "40 symlink ancestor in CHIEF_WORK_DIR: dry-run succeeds" "$rc40" "0"
check "40 symlink ancestor in CHIEF_WORK_DIR: signal path resolves through the real target" "$(printf '%s\n' "$out40" | grep -c "signal=$tmp40/real-target/subdir/")" "1"
check "40 symlink ancestor in CHIEF_WORK_DIR: signal path never embeds the symlink spelling" "$(printf '%s\n' "$out40" | grep -c "signal=$tmp40/linky/")" "0"
else
    host_skip "40 symlink ancestor in CHIEF_WORK_DIR: ln -s does not make a real link on this host"
fi

# --- 41: a MISSING intermediate ancestor of CHIEF_WORK_DIR is skipped by
# the ancestor-walk above (nothing to validate yet) and then created by a
# single `mkdir -p` alongside the work dir itself, with no ownership check
# of its own. A local attacker
# who races to plant that ancestor between the walk and the create call gets
# it silently adopted, then owns a directory in this process's path that was
# never validated. A real race cannot be scheduled deterministically, so
# (mirroring case 30's technique) a PATH stub for `mkdir` simulates the race
# winner: the first time chief.sh's own code tries to create anything
# under the test's tmp tree, the stub plants the intermediate ancestor
# itself at an insecure, self-owned mode (0777, no sticky bit) BEFORE
# forwarding the original call to the real `mkdir` -- exactly what a raced
# attacker directory would look like by the time this process next touches
# that path.
if [ "$HOST_MODES_STICK" = 1 ]; then
tmp41="$tmp/c41"
mkdir -p "$tmp41/bin"
chmod 0700 "$tmp41"
mid41="$tmp41/mid"
target41="$tmp41/mid/workdir"
real_mkdir41="$(command -v mkdir)"
cat > "$tmp41/bin/mkdir" <<STUB_EOF
#!/usr/bin/env bash
if [ ! -e "$tmp41/.raced41" ]; then
    for a in "\$@"; do
        case "\$a" in
            "$tmp41"/*)
                : > "$tmp41/.raced41"
                "$real_mkdir41" -m 0777 -p "$mid41" 2>/dev/null
                break
                ;;
        esac
    done
fi
exec "$real_mkdir41" "\$@"
STUB_EOF
chmod +x "$tmp41/bin/mkdir"
rc41=0
out41="$( ( cd "$fixture_repo" && env -u XDG_RUNTIME_DIR \
    HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="$target41" \
    PATH="$tmp41/bin:$PATH" \
    bash "$C" new --bucket wdancestor41 --dry-run ) 2>&1 )"; rc41=$?
check "41 raced intermediate ancestor of CHIEF_WORK_DIR: refuses with a distinct exit code" "$rc41" "3"
check "41 raced intermediate ancestor of CHIEF_WORK_DIR: stderr names the cause" "$([ "$(printf '%s\n' "$out41" | grep -ci ancestor)" -ge 1 ] && echo yes || echo no)" "yes"
check "41 raced intermediate ancestor of CHIEF_WORK_DIR: never created the work dir beneath the raced ancestor" "$([ -e "$target41" ] && echo yes || echo no)" "no"
else
    host_skip "41 raced intermediate ancestor: chmod/mkdir -m does not stick on this host"
fi

# --- 42: an ancestor an attacker races into existence AFTER the outer
# ancestor-unsafe walk concludes "safe" but BEFORE _chief_mkdir_chain_safe's
# own missing-component scan runs is silently trusted as that scan's stopping
# point, with no validation of its own: the scan's `while [ ! -e "$prefix" ]` loop
# just stops at the first EXISTING directory it meets and hands it to the
# create loop as a trusted base -- but "existing" only means existing NOW,
# at scan time, not at the time the outer walk last looked. A real race
# cannot be scheduled deterministically, so (mirroring cases 30/34/37's
# technique) a PATH stub for `stat` simulates the race winner: the instant
# the outer ancestor-unsafe walk examines the LAST existing ancestor it will
# see before concluding "safe", the stub plants the next-level-down ancestor
# at an insecure, self-owned mode (0777, no sticky bit) as a side effect,
# then returns the real `stat` output for the path it was actually asked
# about -- exactly what a raced attacker directory materializing in that
# exact window would look like.
if [ "$HOST_MODES_STICK" = 1 ]; then
tmp42="$tmp/c42"
mkdir -p "$tmp42/bin"
chmod 0700 "$tmp42"
mid42="$tmp42/mid"
target42="$tmp42/mid/workdir"
real_stat42="$(command -v stat)"
cat > "$tmp42/bin/stat" <<STUB_EOF
#!/usr/bin/env bash
if [ ! -e "$tmp42/.raced42" ]; then
    for a in "\$@"; do
        if [ "\$a" = "$tmp42" ]; then
            : > "$tmp42/.raced42"
            mkdir -m 0777 "$mid42" 2>/dev/null
            break
        fi
    done
fi
exec "$real_stat42" "\$@"
STUB_EOF
chmod +x "$tmp42/bin/stat"
rc42=0
out42="$( ( cd "$fixture_repo" && env -u XDG_RUNTIME_DIR \
    HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="$target42" \
    PATH="$tmp42/bin:$PATH" \
    bash "$C" new --bucket wdancestor42 --dry-run ) 2>&1 )"; rc42=$?
check "42 ancestor raced in between the outer walk and the create scan: refuses with a distinct exit code" "$rc42" "3"
check "42 ancestor raced in between the outer walk and the create scan: stderr names the cause" "$([ "$(printf '%s\n' "$out42" | grep -ci ancestor)" -ge 1 ] && echo yes || echo no)" "yes"
check "42 ancestor raced in between the outer walk and the create scan: never created the work dir beneath the raced ancestor" "$([ -e "$target42" ] && echo yes || echo no)" "no"
else
    host_skip "42 ancestor raced between the outer walk and the create scan: chmod/mkdir -m does not stick on this host"
fi

# --- 43: the rendered "Handing over" line must carry --model <resolved> --
# same class as the --bucket and --prefix flags: the doc
# tells its own chief what to literally run at handover, so any flag
# missing from that line is a flag the next `chief next` invocation never
# receives, and re-resolves from CHIEF_MODEL / the built-in default
# instead of inheriting. CHIEF_MODEL is deliberately set to
# a DIFFERENT value than --model on every invocation below, so a fallback
# to the environment shows up as the wrong string landing in the doc.
doc43A="$root/tester/modelbucket/DEMO-nextleg-${today}A-chief.md"
out43a="$( ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_MODEL=envdefault-model \
    bash "$C" new --bucket modelbucket --model custom-model-x ) )"
token43a="$(token_of "$out43a")"
# The value is single-quoted in the rendered line -- an unquoted
# claude-opus-5[1m] is a zsh glob and fails at the exact moment of handover.
check "43 new's own rendered handover line carries --model <given>" "$(grep -c -- "--model 'custom-model-x'" "$doc43A")" "1"
check "43 new's rendered handover line does not carry CHIEF_MODEL instead" "$(grep -c -e '--model envdefault-model' -e "--model 'envdefault-model'" "$doc43A")" "0"

# next, invoked the way the line above actually instructs (no --model of its
# own is available to a copy-pasting operator/chief unless THIS fix put
# one there) but run here with an explicit --model so the successor's own
# resolved model is known -- under a CHIEF_MODEL that again differs, to
# prove the successor's rendered doc carries the given --model forward
# rather than re-deriving it from the environment.
doc43B="$root/tester/modelbucket/DEMO-nextleg-${today}B-chief.md"
( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_MODEL=envdefault-model \
    bash "$C" next --bucket modelbucket --model custom-model-x ) >/dev/null
check "43 next's rendered successor doc carries --model <given>" "$(grep -c -- "--model 'custom-model-x'" "$doc43B")" "1"
check "43 next's rendered successor doc does not carry CHIEF_MODEL instead" "$(grep -c -e '--model envdefault-model' -e "--model 'envdefault-model'" "$doc43B")" "0"
HANDOVER_DIR="$root" bash "$QL" release "$doc43A" "$token43a" >/dev/null 2>&1

# --- 44: same-day rollover past Z --------------------------
# 26 chiefs on 2026-09-12 hit a hard refusal at letter Z with a live worker
# in flight. Continuation with no --date flag at all must roll bijective
# base-26: Z -> AA (an explicit --date, even one matching the predecessor's
# own date, always resets the chain to A instead -- see case 48).
mkdir -p "$root/tester/rollz"
docZ44="$root/tester/rollz/DEMO-nextleg-${today}Z-chief.md"
stub_doc stub > "$docZ44"
out44="$(chief next --bucket rollz --dry-run --doc "$docZ44")"
check "44 next --dry-run rolls Z to AA" "$(printf '%s\n' "$out44" | grep -c "^would-doc: .*${today}AA-chief.md$")" "1"

# --- 45: same-day rollover AZ -> BA ---------------------------------------
mkdir -p "$root/tester/rollaz"
docAZ45="$root/tester/rollaz/DEMO-nextleg-${today}AZ-chief.md"
stub_doc stub > "$docAZ45"
out45="$(chief next --bucket rollaz --dry-run --doc "$docAZ45")"
check "45 next --dry-run rolls AZ to BA" "$(printf '%s\n' "$out45" | grep -c "^would-doc: .*${today}BA-chief.md$")" "1"

# --- 46: the recovery regex accepts a two-letter doc name -----------------
# --doc alone (no --name) must derive the chain name from a TWO-letter
# basename just as it already does for a one-letter one (line ~262's regex
# was [A-Z] only), and bump AA -> AB.
mkdir -p "$root/tester/rollname"
docAA46="$root/tester/rollname/DEMO-nextleg-${today}AA-mychain-chief.md"
stub_doc stub > "$docAA46"
chief next --bucket rollname --doc "$docAA46" >/dev/null
docAB46="$root/tester/rollname/DEMO-nextleg-${today}AB-mychain-chief.md"
check "46 next --doc <two-letter> derives name and bumps to AB" "$([ -f "$docAB46" ] && echo yes)" "yes"

# --- 47: new with 26 docs present picks AA instead of refusing -----------
mkdir -p "$root/tester/rollnew"
for letter47 in {A..Z}; do
    printf 'claimed\n' > "$root/tester/rollnew/DEMO-nextleg-${today}${letter47}-chief.md"
done
out47="$(chief new --bucket rollnew)"
token47="$(token_of "$out47")"
docAA47="$root/tester/rollnew/DEMO-nextleg-${today}AA-chief.md"
check "47 new with all 26 single letters claimed picks AA" "$([ -f "$docAA47" ] && echo yes)" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$docAA47" "$token47" >/dev/null 2>&1

# --- 48: --date mints tomorrow's A, HANDOFF still pairs with the Z doc ---
# The whole point of --date: a 23:5x chief at letter Z can pre-mint
# TOMORROW's first chief (A) without waiting for midnight to roll the
# date over naturally. The predecessor pointer (HANDOFF location + the
# successor stub's own back-reference) still names the Z doc, even though
# the letter resets rather than continuing the bijective sequence.
mkdir -p "$root/tester/rolldate"
docZ48="$root/tester/rolldate/DEMO-nextleg-${today}Z-chief.md"
stub_doc stub > "$docZ48"
tomorrow48="2026-09-14"
out48="$(chief next --bucket rolldate --dry-run --date "$tomorrow48" --doc "$docZ48")"
check "48 --date mints tomorrow's A, not a same-day AA rollover" "$(printf '%s\n' "$out48" | grep -c "^would-doc: .*${tomorrow48}A-chief.md$")" "1"
check "48 --date dry-run still names the Z predecessor's HANDOFF" "$(printf '%s\n' "$out48" | grep -c "would-handoff: .*${today}Z-chief-HANDOFF.md")" "1"

# --- 49: --date malformed exits 2 with a usage line -----------------------
rc49=0
out49="$(chief next --bucket rolldate --dry-run --date notadate --doc "$docZ48" 2>&1)" || rc49=$?
check "49 --date malformed exits 2" "$rc49" "2"
check "49 --date malformed prints a usage line" "$(printf '%s\n' "$out49" | grep -c '^usage: chief.sh')" "1"

# --- 50: highest-doc discovery compares letters NUMERICALLY, not lexically
# "AA" < "B" as strings even though AA (27) is the LATER letter. Auto
# discovery (no --doc) must pick AA over B as today's predecessor.
mkdir -p "$root/tester/rollorder"
printf 'stub\n' > "$root/tester/rollorder/DEMO-nextleg-${today}B-chief.md"
stub_doc stub > "$root/tester/rollorder/DEMO-nextleg-${today}AA-chief.md"
out50="$(chief next --bucket rollorder --dry-run)"
check "50 auto-discovery treats AA as newer than B (numeric, not lexical)" "$(printf '%s\n' "$out50" | grep -c "^would-doc: .*${today}AB-chief.md$")" "1"

# --- 51-55: --date validates a real calendar date, and an explicitly ------
# empty value is an ERROR, not a silent reset to today's own chain (a chief
# ruling). An explicit --doc bypasses predecessor auto-
# discovery so these exercise the date-validation branch alone, not "no
# predecessor found".
mkdir -p "$root/tester/dateval"
docZval="$root/tester/dateval/DEMO-nextleg-${today}Z-chief.md"
stub_doc stub > "$docZval"

rc51=0
out51="$(chief next --bucket dateval --dry-run --date 2026-99-99 --doc "$docZval" 2>&1)" || rc51=$?
check "51 --date 2026-99-99 exits 2" "$rc51" "2"
check "51 --date 2026-99-99 prints no would-doc line" "$(printf '%s\n' "$out51" | grep -c '^would-doc:')" "0"

rc52=0
out52="$(chief next --bucket dateval --dry-run --date 2026-02-30 --doc "$docZval" 2>&1)" || rc52=$?
check "52 --date 2026-02-30 exits 2" "$rc52" "2"
check "52 --date 2026-02-30 prints no would-doc line" "$(printf '%s\n' "$out52" | grep -c '^would-doc:')" "0"

rc53=0
out53="$(chief next --bucket dateval --dry-run --date "" --doc "$docZval" 2>&1)" || rc53=$?
check "53 --date '' exits 2" "$rc53" "2"
check "53 --date '' prints a usage line" "$(printf '%s\n' "$out53" | grep -c '^usage: chief.sh')" "1"

rc54=0
out54="$(chief next --bucket dateval --dry-run --date= --doc "$docZval" 2>&1)" || rc54=$?
check "54 --date= exits 2" "$rc54" "2"
check "54 --date= prints a usage line" "$(printf '%s\n' "$out54" | grep -c '^usage: chief.sh')" "1"

out55="$(chief next --bucket dateval --dry-run --date "2026-09-14" --doc "$docZval")"
check "55 a real --date still mints the successor" "$(printf '%s\n' "$out55" | grep -c '^would-doc: .*2026-09-14A-chief.md$')" "1"

# --- 56/57: CONSOLE_ROLE is
# retired -- chief is implicit, so do_arm never hands headed-arm.sh a
# --role. Each stub records its FULL "$*" to a fixed path baked into the stub
# itself (never a positional like $5), so an unexpected leading --role shows
# up as a record line rather than a silently shifted field.
doc56A="$root/tester/rolerepo/DEMO-nextleg-${today}A-chief.md"
record56="$tmp/role-record-56"
cat > "$tmp/stub-arm-role-56.sh" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$record56"
STUB
chmod +x "$tmp/stub-arm-role-56.sh"

out56a="$(chief new --bucket rolerepo)"
token56a="$(token_of "$out56a")"
out56b="$( ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_HEADED_ARM="$tmp/stub-arm-role-56.sh" CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$tmp/work" \
    CONSOLE_ROLE=chief \
    bash "$C" next --bucket rolerepo --arm --deadline-min 0 ) )"
check "56 next --arm reports armed" "$(printf '%s\n' "$out56b" | grep -c '^armed: ')" "1"
check "56 CONSOLE_ROLE=chief (retired): the stub was invoked" "$(grep -c '' "$record56" 2>/dev/null)" "1"
check "56 CONSOLE_ROLE=chief (retired): the arm is launched --role chief" \
    "$(grep -c -- '--role chief ' "$record56" 2>/dev/null)" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc56A" "$token56a" >/dev/null 2>&1

doc57A="$root/tester/rolerepo2/DEMO-nextleg-${today}A-chief.md"
record57="$tmp/role-record-57"
cat > "$tmp/stub-arm-role-57.sh" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$record57"
STUB
chmod +x "$tmp/stub-arm-role-57.sh"

out57a="$(chief new --bucket rolerepo2)"
token57a="$(token_of "$out57a")"
out57b="$( ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_HEADED_ARM="$tmp/stub-arm-role-57.sh" CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$tmp/work" \
    bash "$C" next --bucket rolerepo2 --arm --deadline-min 0 ) )"
check "57 next --arm reports armed" "$(printf '%s\n' "$out57b" | grep -c '^armed: ')" "1"
check "57 no CONSOLE_ROLE: the arm is launched --role chief" \
    "$(grep -c -- '--role chief ' "$record57" 2>/dev/null)" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc57A" "$token57a" >/dev/null 2>&1

# --- 58: a stale CONSOLE_ROLE=relay in the environment no
# longer refuses the arm -- the retired variable is ignored, the stub IS
# invoked and no --role reaches it. (Was 58/59: relay/bogus exited 2 before the
# detached launch.)
doc58A="$root/tester/rolerepo3/DEMO-nextleg-${today}A-chief.md"
record58="$tmp/role-record-58"
cat > "$tmp/stub-arm-role-58.sh" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$record58"
STUB
chmod +x "$tmp/stub-arm-role-58.sh"

out58a="$(chief new --bucket rolerepo3)"
token58a="$(token_of "$out58a")"
rc58b=0
out58b="$( ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_HEADED_ARM="$tmp/stub-arm-role-58.sh" CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$tmp/work" \
    CONSOLE_ROLE=relay \
    bash "$C" next --bucket rolerepo3 --arm --deadline-min 0 ) 2>&1 )" || rc58b=$?
check "58 CONSOLE_ROLE=relay (retired): exits 0" "$rc58b" "0"
check "58 CONSOLE_ROLE=relay (retired): armed line printed" "$(printf '%s\n' "$out58b" | grep -c '^armed: ')" "1"
check "58 CONSOLE_ROLE=relay (retired): stub invoked" "$([ -e "$record58" ] && echo 1 || echo 0)" "1"
check "58 CONSOLE_ROLE=relay (retired): --role chief, never relay" \
    "$(grep -c -- '--role chief ' "$record58" 2>/dev/null)$(grep -c -- '--role relay' "$record58" 2>/dev/null)" "10"
HANDOVER_DIR="$root" bash "$QL" release "$doc58A" "$token58a" >/dev/null 2>&1

# --- 58b: a chief profile refusal (profile-settings.sh rc 2)
# inside launch_cmd must fail the whole command. It ran inside $(...) at the
# `launch:` / `would-launch:` echoes, so the exit 2 was lost and the arm went on
# (rc 0) with no profiled launch line. HIMMEL_PROFILE_SETTINGS_DIR under /dev/null
# makes the resolver's mkdir fail, which is its fail-closed rc 2.
record58b="$tmp/role-record-58b"
cat > "$tmp/stub-arm-role-58b.sh" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$record58b"
STUB
chmod +x "$tmp/stub-arm-role-58b.sh"
rc58n=0
out58n="$( ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    HIMMEL_PROFILE_SETTINGS_DIR=/dev/null/no-such CHIEF_HEADED_ARM="$tmp/stub-arm-role-58b.sh" \
    CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$tmp/work" \
    bash "$C" new --bucket rolerepo4 --arm --deadline-min 0 ) 2>&1 )" || rc58n=$?
check "58b new --arm with an unresolvable chief profile: exit 2" "$rc58n" "2"
# The profile is resolved BEFORE the lock, so the refusal leaves no
# doc and no held lock (the release token must not even have been printed).
doc58nA="$root/tester/rolerepo4/DEMO-nextleg-${today}A-chief.md"
check "58b new refusal: no doc left behind" "$([ -e "$doc58nA" ] && echo 1 || echo 0)" "0"
check "58b new refusal: no release-token printed" "$(printf '%s\n' "$out58n" | grep -c 'release-token')" "0"
check "58b new refusal: no queue lock held" \
    "$(HANDOVER_DIR="$root" bash "$QL" status "$doc58nA" 2>&1)" "free"
check "58b refusal: no launch line printed" "$(printf '%s\n' "$out58n" | grep -c '^launch: ')" "0"
check "58b refusal: the arm was never started" "$([ -e "$record58b" ] && echo 1 || echo 0)" "0"
rc58d=0
( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    HIMMEL_PROFILE_SETTINGS_DIR=/dev/null/no-such bash "$C" new --bucket rolerepo4 --dry-run ) >/dev/null 2>&1 || rc58d=$?
check "58b new --dry-run with an unresolvable chief profile: exit 2" "$rc58d" "2"
# `next` refusal must also remove the claimed successor doc (else a retry dies
# on "successor doc already exists").
out58x="$(chief new --bucket rolerepo5)"
token58x="$(token_of "$out58x")"
doc58xA="$root/tester/rolerepo5/DEMO-nextleg-${today}A-chief.md"
doc58xB="$root/tester/rolerepo5/DEMO-nextleg-${today}B-chief.md"
rc58x=0
( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    HIMMEL_PROFILE_SETTINGS_DIR=/dev/null/no-such bash "$C" next --bucket rolerepo5 ) >/dev/null 2>&1 || rc58x=$?
check "58b next with an unresolvable chief profile: exit 2" "$rc58x" "2"
check "58b next refusal: successor doc removed" "$([ -e "$doc58xB" ] && echo 1 || echo 0)" "0"
HANDOVER_DIR="$root" bash "$QL" release "$doc58xA" "$token58x" >/dev/null 2>&1

# --- 60: `next` seeds the predecessor's `workers:`, `queue:`, `last GO:` and
# `acked:` verbatim into the successor's own `## Live state`, and ONLY those
# lines: a marker planted in the neighbouring `## Compact instructions` body
# must NOT leak. The HANDOFF points at the seeded doc and carries no nonce, so
# the successor's `action-zero.sh --render-workers` keeps the nonce from its own
# line (it refuses a listed worker with no nonce).
out60a="$(chief new --bucket livestatesrc)"
token60a="$(token_of "$out60a")"
doc60A="$root/tester/livestatesrc/DEMO-nextleg-${today}A-chief.md"
doc60B="$root/tester/livestatedst/DEMO-nextleg-${today}B-chief.md"
handoff60A="$root/tester/livestatesrc/DEMO-nextleg-${today}A-chief-HANDOFF.md"

# shellcheck disable=SC2016  # backtick worker span, literal fixture text
fixture60_workers='workers: `N9:nonce-fixture-60:lock-fixture-60:42424`'
marker60='MARKER-60-COMPACT-INSTRUCTIONS-MUST-NOT-LEAK'
awk -v workers_line="$fixture60_workers" -v marker="$marker60" '
    $0 == "## Live state" {
        print
        print ""
        print workers_line
        print "queue: N9"
        print "last GO: `#999:deadbeef00`"
        print "acked: none"
        skip = 1
        next
    }
    skip && /^## / { skip = 0 }
    skip { next }
    $0 == "## Compact instructions" {
        print
        print ""
        print marker
        skip2 = 1
        next
    }
    skip2 && /^## / { skip2 = 0 }
    skip2 { next }
    { print }
' "$doc60A" > "$doc60A.new" && mv "$doc60A.new" "$doc60A"

leg60="$root/tester/livestatesrc/DEMO-leg60-N9.md"
printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' > "$leg60"
printf '{"schema":1,"workers":[{"label":"N9","doc":"%s"}]}\n' "$leg60" > "${doc60A%.md}.fleet.json"
leg60tok="$(token_of "$(HANDOVER_DIR="$root" bash "$QL" acquire "$leg60" 2>/dev/null)")"

rc60=0
chief next --bucket livestatedst --doc "$doc60A" >/dev/null 2>&1 || rc60=$?
check "60 next succeeds against a doc with a real Live state section" "$rc60" "0"
live60B="$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f' "$doc60B" 2>/dev/null)"
check "60 successor Live state seeds the predecessor's workers line verbatim" \
    "$(printf '%s\n' "$live60B" | grep -Fxc "$fixture60_workers")" "1"
# shellcheck disable=SC2016  # literal fixture text
check "60 successor Live state seeds queue, last GO and acked verbatim" \
    "$(printf '%s\n' "$live60B" | grep -Fxc -e 'queue: N9' -e 'last GO: `#999:deadbeef00`' -e 'acked: none')" "3"
check "60 successor Live state keeps no placeholder workers line" \
    "$(printf '%s\n' "$live60B" | grep -c '^workers: <')" "0"
check "60 HANDOFF carries no copy of the fixture nonce" \
    "$(grep -Fc 'nonce-fixture-60' "$handoff60A" 2>/dev/null)" "0"
check "60 HANDOFF points at the seeded successor doc" \
    "$(grep -Ec "Live state: seeded into \`([^\`]*/)?$(basename "$doc60B")\`" "$handoff60A" 2>/dev/null)" "1"
check "60 the control: Compact instructions marker does not leak into the successor or the HANDOFF" \
    "$(cat "$doc60B" "$handoff60A" 2>/dev/null | grep -Fc "$marker60")" "0"
check "60 successor doc itself was still written" "$([ -s "$doc60B" ] && echo yes)" "yes"
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/az60-doctor.sh"
rc60z=0
ACTION_ZERO_BANK="$tmp/facts-bank.sh" ACTION_ZERO_DOCTOR="$tmp/az60-doctor.sh" \
    bash "$fixture_repo/scripts/handover/chief-kit/action-zero.sh" --doc "$doc60B" --root "$root" --repo "$fixture_repo" --render-workers >"$tmp/az60.out" 2>&1 || rc60z=$?
check "60 action-zero.sh --render-workers on the seeded successor exits 0" "$rc60z" "0"
check "60 the re-rendered workers line keeps the seeded nonce with the held lock's token" \
    "$(grep -Fc "\`N9:nonce-fixture-60:$leg60tok:" "$doc60B" 2>/dev/null)" "1"
HANDOVER_DIR="$root" bash "$QL" release "$leg60" "$leg60tok" >/dev/null 2>&1
HANDOVER_DIR="$root" bash "$QL" release "$doc60A" "$token60a" >/dev/null 2>&1

# --- 60w: the same seeding from a predecessor that already says `workers:` over a `workers` manifest;
# wrapped_open_prs_section reads a `workers` manifest too.
out60w="$(chief new --bucket wlivesrc)"
token60w="$(token_of "$out60w")"
doc60wA="$root/tester/wlivesrc/DEMO-nextleg-${today}A-chief.md"
doc60wB="$root/tester/wlivedst/DEMO-nextleg-${today}B-chief.md"
# shellcheck disable=SC2016  # backtick worker span, literal fixture text
fixture60w='workers: `N9:nonce-fixture-60w:lock-fixture-60w:42424`'
awk -v workers_line="$fixture60w" '
    $0 == "## Live state" { print; print ""; print workers_line; print "queue: N9"; print "last GO: `#999:deadbeef00`"; print "acked: none"; skip = 1; next }
    skip && /^## / { skip = 0 }
    skip { next }
    { print }
' "$doc60wA" > "$doc60wA.new" && mv "$doc60wA.new" "$doc60wA"
printf '{"schema":1,"workers":[{"label":"N9","doc":"%s"}]}\n' "$leg60" > "${doc60wA%.md}.fleet.json"
rc60w=0
chief next --bucket wlivedst --doc "$doc60wA" >/dev/null 2>&1 || rc60w=$?
check "60w next succeeds against a doc with a workers: Live state line" "$rc60w" "0"
live60w="$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f' "$doc60wB" 2>/dev/null)"
# shellcheck disable=SC2016  # literal fixture text
check "60w successor Live state seeds the predecessor's workers value verbatim" \
    "$(printf '%s\n' "$live60w" | grep -c '^\(workers\|legs\): `N9:nonce-fixture-60w:lock-fixture-60w:42424`$')" "1"
check "60w successor Live state keeps no placeholder workers line" \
    "$(printf '%s\n' "$live60w" | grep -c '^\(legs\|workers\): <')" "0"
HANDOVER_DIR="$root" bash "$QL" release "$doc60wA" "$token60w" >/dev/null 2>&1

# --- 60l: a predecessor that still says the pre-rename `legs:` over a `legs` manifest seeds its whole block too.
out60l="$(chief new --bucket llivesrc)"
token60l="$(token_of "$out60l")"
doc60lA="$root/tester/llivesrc/DEMO-nextleg-${today}A-chief.md"
doc60lB="$root/tester/llivedst/DEMO-nextleg-${today}B-chief.md"
# shellcheck disable=SC2016  # backtick worker span, literal fixture text
fixture60l='legs: `N9:nonce-fixture-60l:lock-fixture-60l:42424`'
# shellcheck disable=SC2016  # backtick worker span, literal fixture text
fixture60l2='  `N8:nonce-two-60l:lock-two-60l:42425`'
awk -v workers_line="$fixture60l" -v workers_line2="$fixture60l2" '
    $0 == "## Live state" { print; print ""; print workers_line; print workers_line2; print "queue: N9"; print "last GO: `#999:deadbeef00`"; print "acked: none"; skip = 1; next }
    skip && /^## / { skip = 0 }
    skip { next }
    { print }
' "$doc60lA" > "$doc60lA.new" && mv "$doc60lA.new" "$doc60lA"
printf '{"schema":1,"legs":[{"label":"N9","doc":"%s"}]}\n' "$leg60" > "${doc60lA%.md}.fleet.json"
rc60l=0
chief next --bucket llivedst --doc "$doc60lA" >/dev/null 2>&1 || rc60l=$?
check "60l next succeeds against a doc with a legs: Live state line" "$rc60l" "0"
live60l="$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f' "$doc60lB" 2>/dev/null)"
# shellcheck disable=SC2016  # literal fixture text
check "60l successor Live state seeds the predecessor's open legs block under workers:, dropping the unlisted N8" \
    "$(printf '%s\n' "$live60l" | grep -Fxc 'workers: `N9:nonce-fixture-60l:lock-fixture-60l:42424`')" "1"
check "60l the successor Live state has no N8 entry" \
    "$(printf '%s\n' "$live60l" | grep -Fc 'N8:')" "0"
check "60l the trimmed history keeps the whole wrapped continuation line of the legs block" \
    "$(cat "$root"/tester/llivedst/specs/history/chief-live-state-*.md 2>/dev/null | grep -Fxc "$fixture60l2")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc60lA" "$token60l" >/dev/null 2>&1

out6w="$(chief new --bucket wnextrepo)"
token6w="$(token_of "$out6w")"
handoff6wA="$root/tester/wnextrepo/DEMO-nextleg-${today}A-chief-HANDOFF.md"
printf '%s\n' '# worker' '## Results' '- 10:00 READY 5 aaaa GREEN' '- 10:05 WRAPPED — done' > "$root/tester/wnextrepo/DEMO-1-N9-wrapped.md"
printf '%s\n' '# worker' '## Results' '- 10:00 READY 77 bbbb GREEN' '- 10:05 WRAPPED — done' > "$root/tester/wnextrepo/DEMO-2-N8-closed.md"
printf '{"schema":1,"workers":[{"label":"N9","doc":"%s"},{"label":"N8","doc":"%s"}]}\n' "$root/tester/wnextrepo/DEMO-1-N9-wrapped.md" "$root/tester/wnextrepo/DEMO-2-N8-closed.md" > "$root/tester/wnextrepo/DEMO-nextleg-${today}A-chief.fleet.json"
chief next --bucket wnextrepo >/dev/null
check "60w handoff carries a WRAPPED worker with an open PR from a workers manifest" "$(grep -c '^- PR #5 (N9), orphan since .*DEMO-1-N9-wrapped.md' "$handoff6wA")" "1"
check "60w handoff omits a WRAPPED worker whose PR is closed, from a workers manifest" "$(grep -c '^- PR #77' "$handoff6wA")" "0"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/wnextrepo/DEMO-nextleg-${today}A-chief.md" "$token6w" >/dev/null 2>&1

# --- 60b: the chief board's artifact URL rides on the
# `board:` line of `## Live state` and `next` seeds the successor's own line
# with it, so the successor updates the same artifact. Controls: a fresh
# chief starts at "none yet" (the RED at the base: no `board:` line at all),
# and a predecessor with no URL yields "none yet", not an empty value.
out60b="$(chief new --bucket boardsrc)"
token60b="$(token_of "$out60b")"
doc60bA="$root/tester/boardsrc/DEMO-nextleg-${today}A-chief.md"
doc60bB="$root/tester/boarddst/DEMO-nextleg-${today}B-chief.md"
doc60bC="$root/tester/boarddst2/DEMO-nextleg-${today}B-chief.md"
url60b='https://claude.ai/artifact/fixture-3361-board'
check "60b a fresh chief's Live state starts the board: line at none yet" \
    "$(grep -c '^board: none yet' "$doc60bA" 2>/dev/null)" "1"
# The chief cannot publish (Artifact denied), so neither fallback says to.
check "60b a fresh chief's board: fallback says render locally, never publish" \
    "$(grep -Fxc 'board: none yet — render it locally at ACTION ZERO step 12' "$doc60bA" 2>/dev/null)" "1"
rc60b=0
chief next --bucket boarddst2 --doc "$doc60bA" >/dev/null 2>&1 || rc60b=$?
check "60b next from a doc with no URL succeeds" "$rc60b" "0"
check "60b no-URL predecessor yields none yet on the successor, never empty" \
    "$(grep -c '^board: none yet' "$doc60bC" 2>/dev/null)" "1"
check "60b the successor's board: fallback says render locally, never publish" \
    "$(grep -Fxc 'board: none yet — render it locally at ACTION ZERO step 12' "$doc60bC" 2>/dev/null)" "1"
awk -v url="$url60b" '/^board: none yet/ { print "board: " url; next } { print }' "$doc60bA" > "$doc60bA.new" && mv "$doc60bA.new" "$doc60bA"
rc60b=0
chief next --bucket boarddst --doc "$doc60bA" >/dev/null 2>&1 || rc60b=$?
check "60b next succeeds against a doc with a published board URL" "$rc60b" "0"
check "60b successor doc's board: line carries the predecessor's artifact URL" \
    "$(grep -Fxc "board: $url60b" "$doc60bB" 2>/dev/null)" "1"
check "60b no unrendered {{BOARD_URL}} left in the successor doc" \
    "$(grep -Fc '{{BOARD_URL}}' "$doc60bB" 2>/dev/null)" "0"
check "60b a fresh chief's Live state starts tracker: at none (tick tracker=skip)" \
    "$(grep -Fxc 'tracker: none' "$doc60bA" 2>/dev/null)" "1"
check "60b no-URL predecessor yields tracker: none on the successor, never empty" \
    "$(grep -Fxc 'tracker: none' "$doc60bC" 2>/dev/null)" "1"
# A published tracker URL is carried to the successor.
trackerurl60b='https://claude.ai/artifact/fixture-3933-tracker'
sed "s|^tracker: none|tracker: $trackerurl60b|" "$doc60bA" >"$doc60bA.new" && mv "$doc60bA.new" "$doc60bA"
rm -f "$doc60bB"
chief next --bucket boarddst --doc "$doc60bA" >/dev/null 2>&1 || rc60b=$?
check "60b successor doc's tracker: line carries the predecessor's tracker URL" \
    "$(grep -Fxc "tracker: $trackerurl60b" "$doc60bB" 2>/dev/null)" "1"
check "60b no unrendered {{TRACKER_URL}} left in the successor doc" \
    "$(grep -Fc '{{TRACKER_URL}}' "$doc60bB" 2>/dev/null)" "0"
# focus-version: and focus-plan: opt the FOCUS refresh in; a succession must keep them.
focusplan60b='/fixture/plans/focus-plan-60b.md'
awk -v plan="$focusplan60b" '{ print } /^tracker: / { print "focus-version: v9.9.9"; print "focus-plan: " plan }' "$doc60bA" >"$doc60bA.new" && mv "$doc60bA.new" "$doc60bA"
rm -f "$doc60bB"
rc60bf=0
chief next --bucket boarddst --doc "$doc60bA" >/dev/null 2>&1 || rc60bf=$?
check "60b next succeeds against a doc with focus-version: and focus-plan:" "$rc60bf" "0"
check "60b successor doc carries the predecessor's focus-version: line" \
    "$(grep -Fxc 'focus-version: v9.9.9' "$doc60bB" 2>/dev/null)" "1"
check "60b successor doc carries the predecessor's focus-plan: line" \
    "$(grep -Fxc "focus-plan: $focusplan60b" "$doc60bB" 2>/dev/null)" "1"
sed 's/^focus-version: .*/focus-version: auto/' "$doc60bA" >"$doc60bA.new" && mv "$doc60bA.new" "$doc60bA"
rm -f "$doc60bB"
chief next --bucket boarddst --doc "$doc60bA" >/dev/null 2>&1
check "60b successor doc carries focus-version: auto" \
    "$(grep -Fxc 'focus-version: auto' "$doc60bB" 2>/dev/null)" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc60bA" "$token60b" >/dev/null 2>&1

# --- 61: the chief parent defaults to Opus, not Fable
# (Opus = default parent, Fable = the escalation target; operator halt
# 2026-09-14). The armed path has no terminal to notice a wrong default, so
# the check reads what the arm stub actually RECEIVED (its model positional,
# $6), not just the printed --dry-run line. CHIEF_MODEL is unset in every
# subshell so an ambient value cannot mask the built-in default. Fable stays
# reachable through an explicit --model / CHIEF_MODEL.
out61a="$( ( cd "$fixture_repo" && unset CHIEF_MODEL && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="$tmp/work" bash "$C" new --bucket modeldefault --dry-run --arm ) )"
check "61 dry-run --arm launch line defaults to bare claude-opus-5-5 (native 1M)" \
    "$(printf '%s\n' "$out61a" | grep -cF -- '--model claude-opus-5-5 ')" "1"
check "61 dry-run --arm launch line carries no [1m] suffix on a native-1M model" \
    "$(printf '%s\n' "$out61a" | grep -cF -- 'claude-opus-5-5\[1m\]')" "0"
out61c="$( ( cd "$fixture_repo" && unset CHIEF_MODEL && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="$tmp/work" bash "$C" new --bucket modeldefault --dry-run --arm --model claude-opus-4-6 ) )"
check "61 a 4.6-family model keeps the [1m] suffix" \
    "$(printf '%s\n' "$out61c" | grep -cF -- '--model claude-opus-4-6\[1m\] ')" "1"
out61d="$( ( cd "$fixture_repo" && unset CHIEF_MODEL && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="$tmp/work" bash "$C" new --bucket modeldefault --dry-run --arm --model gpt-5.6-sol ) )"
check "61 a non-Anthropic model never gets [1m]" \
    "$(printf '%s\n' "$out61d" | grep -cF -- '--model gpt-5.6-sol ')" "1"

# --- 61f: a Claude Code below the version floor refuses an
# armed launch (rc=2, names the version and `claude update`); a dry run only
# warns. Version shapes copied from the real `claude --version` output.
cat > "$tmp/claude-old-61f" <<'OLD_STUB'
#!/usr/bin/env bash
echo "2.1.100 (Claude Code)"
OLD_STUB
chmod +x "$tmp/claude-old-61f"
out61f="$( ( cd "$fixture_repo" && HEADED_ARM_CLAUDE_CLI="$tmp/claude-old-61f" HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="$tmp/work" bash "$C" new --bucket floor61f --arm 2>&1 ) )"
rc61f=$?
check "61f armed launch below the floor refused (rc=2)" "$rc61f" "2"
check "61f message names the installed version and the fix" \
    "$(printf '%s\n' "$out61f" | grep -c '2\.1\.100.*claude update\|claude update.*2\.1\.100')" "1"
check "61f nothing was armed" "$(printf '%s\n' "$out61f" | grep -c '^armed: ')" "0"
out61g="$( ( cd "$fixture_repo" && HEADED_ARM_CLAUDE_CLI="$tmp/claude-old-61f" HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="$tmp/work" bash "$C" new --bucket floor61f --dry-run --arm 2>&1 ) )"
rc61g=$?
check "61f dry-run below the floor only warns (rc=0)" "$rc61g" "0"
check "61f dry-run warning names the fix" "$(printf '%s\n' "$out61g" | grep -c 'claude update')" "1"
check "61 dry-run --arm launch line carries no fable model" \
    "$(printf '%s\n' "$out61a" | grep -c 'claude-fable-5-1')" "0"
out61b="$( ( cd "$fixture_repo" && unset CHIEF_MODEL && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="$tmp/work" bash "$C" new --bucket modeldefault --dry-run --arm --model claude-fable-5-1 ) )"
check "61 explicit --model claude-fable-5-1 still launches Fable" \
    "$(printf '%s\n' "$out61b" | grep -c '^would-launch: .* claude --settings [^ ]* --model claude-fable-5-1 ')" "1"
out61o="$( ( cd "$fixture_repo" && unset CHIEF_MODEL && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="$tmp/work" CONSOLE_MODEL=claude-fable-5-1 bash "$C" new --bucket modeldefault --dry-run --arm ) )" # old-term-ok
check "61 the retired model env name is ignored: no fable model" \
    "$(printf '%s\n' "$out61o" | grep -c '^would-launch: .* claude --settings [^ ]* --model claude-fable-5-1 ')" "0"
check "61 the retired model env name is ignored: the default launch line is still printed" \
    "$(printf '%s\n' "$out61o" | grep -c '^would-launch: .* claude --settings [^ ]* --model claude-opus-5-5 ')" "1"
out61c="$( ( cd "$fixture_repo" && CHIEF_MODEL=claude-fable-5-1 HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="$tmp/work" bash "$C" new --bucket modeldefault --dry-run --arm ) )"
check "61 CHIEF_MODEL=claude-fable-5-1 still launches Fable" \
    "$(printf '%s\n' "$out61c" | grep -c '^would-launch: .* claude --settings [^ ]* --model claude-fable-5-1 ')" "1"

record61="$tmp/record-61"
cat > "$tmp/stub-arm-model-61.sh" <<STUB
#!/usr/bin/env bash
[ "\$1" = --role ] && shift 2
printf '%s\n' "\$6" >> "$record61"
STUB
chmod +x "$tmp/stub-arm-model-61.sh"
out61d="$( ( cd "$fixture_repo" && unset CHIEF_MODEL && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    CHIEF_HEADED_ARM="$tmp/stub-arm-model-61.sh" CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$tmp/work" \
    bash "$C" new --bucket modeldefault --arm --deadline-min 0 ) )"
token61d="$(token_of "$out61d")"
check "61 armed chief without --model: the arm target received claude-opus-5-5" "$(cat "$record61" 2>/dev/null)" "claude-opus-5-5"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/modeldefault/DEMO-nextleg-${today}A-chief.md" "$token61d" >/dev/null 2>&1

# --- 62: chief.sh must not expand a possibly-EMPTY array bare.
# Under `set -u` bash < 4.4 (macOS /bin/bash 3.2) treats `"${arr[@]}"` of an
# empty array as an unbound variable and aborts -- the workdir ancestor scan's
# `missing` array is empty whenever the work dir already exists, so every
# `new`/`next` died at "missing[@]: unbound variable" on macOS. This host's
# bash is newer and cannot show the abort, so the assertion is static: every
# expansion of `missing` must use the `${arr[@]+"${arr[@]}"}` guard.
check "62 chief.sh expands the possibly-empty 'missing' array only via the [@]+ guard" \
    "$(grep -v '^[[:space:]]*#' "$C" | grep -cE '[^+]"\$\{missing\[@\]\}"')" "0"

# --- 63: a chief started from the printed launch line leaves a
# launch record. That line is PASTED by an operator, so no launcher runs and the
# writers in headed-arm.sh / arm-resume.sh never fire -- every
# real chief read `context-unknown` while the only role=chief rows in the
# durable dir were another suite's fixtures. The row must exist if and only if
# the chief starts, so it is written by the pasted command, never at print
# time (a row for a line nobody pasted would be a fabricated chief).
LL63="$HIMMELCTL_CACHE_DIR/launch-logs"
stub63="$tmp/stub63bin"
mkdir -p "$stub63"
cat > "$stub63/claude" <<STUB
#!/usr/bin/env bash
# Records its argv and whether the launch row already existed when it started.
printf '%s\n' "\$*" > "$tmp/claude-argv-63"
for f in "$LL63"/*.log; do [ -e "\$f" ] && printf 'row-existed\n' >> "$tmp/claude-argv-63"; done
exit 0
STUB
chmod +x "$stub63/claude"
# run_launch_line <output containing a `launch:` line> -- executes that line the
# way the operator's shell does (bash -c), with the stub claude first on PATH.
run_launch_line() {
    local line
    line="$(printf '%s\n' "$1" | sed -n 's/^launch: //p')"
    ( cd "$tmp" && PATH="$stub63:$PATH" bash -c "$line" )
}

S63="DEMO-nextleg-${today}A-rec63a-chief"
out63a="$(chief new --bucket rec63a --name rec63a-chief)"
token63a="$(token_of "$out63a")"
check "63a printing the launch line writes no row (a line nobody pastes is no chief)" "$([ -e "$LL63/$S63.log" ] && echo present || echo absent)" "absent"
rm -f "$tmp/claude-argv-63"
run_launch_line "$out63a"
row63a="$(cat "$LL63/$S63.log" 2>/dev/null || true)"
case "$row63a" in
    "headed-arm: role=chief session=$S63 context=1m source=default autocompact=auto launched="[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z" lane=native") r63a=match ;;
    *) r63a="nomatch: [$row63a]" ;;
esac
check "63a running the pasted line writes one chief row: context, source, autocompact, launched" "$r63a" "match"
argv63a="$(cat "$tmp/claude-argv-63" 2>/dev/null || true)"
contains() { case "$1" in *"$2"*) echo "ok - $3" ;; *) echo "FAIL - $3: [$1] lacks [$2]"; fails=$((fails+1)) ;; esac; }
contains "$argv63a" "--autocompact auto -n $S63" "63a the row's autocompact is the value claude was launched with"
contains "$argv63a" "row-existed" "63a the row was already there when claude started"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/rec63a/$S63.md" "$token63a" >/dev/null 2>&1

# 63b. CHIEF_CONTEXT=1m is the one opt-in: the row says so, as the arm paths do.
S63b="DEMO-nextleg-${today}A-rec63b-chief"
out63b="$( ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR="$tmp/defaultwork" \
    CHIEF_CONTEXT=1m bash "$C" new --bucket rec63b --name rec63b-chief ) )"
token63b="$(token_of "$out63b")"
run_launch_line "$out63b"
check "63b CHIEF_CONTEXT=1m: the row is context=1m source=explicit autocompact=auto" \
    "$(grep -c "^headed-arm: role=chief session=$S63b context=1m source=explicit autocompact=auto launched=" "$LL63/$S63b.log" 2>/dev/null || true)" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/rec63b/$S63b.md" "$token63b" >/dev/null 2>&1

# 63c. next records the SUCCESSOR's session (the chief its line launches).
out63c="$(chief new --bucket rec63c --name rec63c-chief)"
token63c="$(token_of "$out63c")"
out63c2="$(chief next --bucket rec63c --name rec63c-chief)"
run_launch_line "$out63c2"
check "63c next: the successor's line writes a row for the successor session" "$(grep -c "^headed-arm: role=chief session=DEMO-nextleg-${today}B-rec63c-chief " "$LL63/DEMO-nextleg-${today}B-rec63c-chief.log" 2>/dev/null || true)" "1"
check "63c next: the predecessor's session got no row (its line was never run)" "$([ -e "$LL63/DEMO-nextleg-${today}A-rec63c-chief.log" ] && echo present || echo absent)" "absent"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/rec63c/DEMO-nextleg-${today}A-rec63c-chief.md" "$token63c" >/dev/null 2>&1

# 63d. --dry-run shows the SAME command it would print, and running nothing
# writes nothing.
out63d="$(chief new --bucket rec63d --name rec63d-chief --dry-run)"
check "63d --dry-run: would-launch names the recorder" "$(printf '%s\n' "$out63d" | grep -c '^would-launch: .*record-launch.sh ')" "1"
check "63d --dry-run: writes no row" "$([ -e "$LL63/DEMO-nextleg-${today}A-rec63d-chief.log" ] && echo present || echo absent)" "absent"

# 63e. a launch-record dir that cannot be written never stops the console: the
# recorder warns and claude still starts.
rm -f "$tmp/claude-argv-63"
( cd "$tmp" && HIMMELCTL_CACHE_DIR="$tmp/not-a-dir-63" PATH="$stub63:$PATH" bash -c "touch $tmp/not-a-dir-63; $(printf '%s\n' "$out63a" | sed -n 's/^launch: //p')" ) >/dev/null 2>&1
check "63e unwritable record dir: claude still started" "$([ -s "$tmp/claude-argv-63" ] && echo started || echo not-started)" "started"

# 64. `next` never acquires the successor doc's lock (the
# RELEASE_TOKEN placeholder above says "none yet"), so ACTION ZERO step 8 must
# present `free` as the expected state on that path, not as the exception. RED
# control (pre-fix template): step 8 read "`held` by that session is the
# expected, correct state" with no `/chief next` branch -- 0 matches.
step8_64="$(sed -n '/^8\. \*\*/,/^9\. \*\*/p' "$REPO_REAL/docs/handover/chief-template.md")"
# shellcheck disable=SC2016  # backticks are literal template text
check "64 step 8 says /chief next never acquires, so free is expected there" \
    "$(printf '%s\n' "$step8_64" | tr '\n' ' ' | grep -c '`/chief next` never acquires.*`none yet` and the lock is `free`')" "1"
check "64 step 8 no longer calls held the only expected state" \
    "$(printf '%s\n' "$step8_64" | grep -c 'is the expected, correct state')" "0"

# 65. HANDOVER_DIR / USER_SLUG / JIRA_PROJECT_KEY must resolve
# from chief.sh's OWN checkout, never the caller's CWD repo. Fixture mirrors
# test-bank-preflight-dotenv-root.sh: a scratch "own checkout" (scripts/lib +
# scripts/handover copied verbatim, plus a fixture .env carrying the three
# keys) is run with CWD inside a SEPARATE, foreign `git init` repo that has no
# .env of its own and none of the three vars exported by the caller.
own65="$tmp/own-checkout-65"
mkdir -p "$own65/scripts"
cp -r "$REPO_REAL/scripts/lanes" "$own65/scripts/lanes"  # launch_cmd refusals propagate, so the fixture needs the profile resolver
cp -r "$REPO_REAL/scripts/lib" "$own65/scripts/lib"
cp -r "$REPO_REAL/scripts/handover" "$own65/scripts/handover"
ln -s "$REPO_REAL/docs" "$own65/docs"
ln -s "$REPO_REAL/marketplace" "$own65/marketplace"  # launch_cmd resolves the chief MCP allowlist from the marketplace manifests
mkdir -p "$own65/state-fixture-65/ownslug"
printf 'HANDOVER_DIR=%s\nUSER_SLUG=ownslug\nJIRA_PROJECT_KEY=OWNKEY\n' "$own65/state-fixture-65" > "$own65/.env"
foreign65="$tmp/foreign-repo-65"
mkdir -p "$foreign65/nested"
( cd "$foreign65" && git init -q )
out65="$(cd "$foreign65/nested" && env -u HANDOVER_DIR -u USER_SLUG -u JIRA_PROJECT_KEY CHIEF_WORK_DIR="$tmp/defaultwork65" bash "$own65/scripts/handover/chief/chief.sh" new --name rec65-chief --dry-run 2>&1)"
rc65=$?
check "65 own-checkout .env resolves rc=0" "$rc65" "0"
case "$out65" in
    *"$own65/state-fixture-65"*) contains65=yes ;;
    *) contains65=no ;;
esac
check "65 own-checkout's HANDOVER_DIR used, not the foreign CWD repo" "$contains65" "yes"

# --- 66: next --arm run from inside a worker's own shell must
# arm a CLEAN chief. A worker's env keeps every worker_propagate_env / plain
# `export` name from headed-arm-worker.sh live for its whole session (plain
# export crosses every descendant of that long-running process, not just its
# immediate child), so a later `chief.sh next --arm` in that same shell
# used to inherit all of it unfiltered. Runs the REAL headed-arm.sh (not a
# stub) via --dry-run, reached through do_arm()'s own CHIEF_ARM_FOREGROUND
# path -- this exercises the actual strip, not a hand-written substitute.
# CHIEF_CONTEXT=1m is the operator's real opt-in mechanism (headed-arm.sh
# only ever appends [1m] to MODEL when CONTEXT resolves to 1m, regardless of
# what --model was given) -- a leaked HEADED_ARM_REQUIRED_AUTOCOMPACT=200000
# refuses that launch outright (see the RED excerpt in this ticket's PR).
out66a="$(chief new --bucket cleanenv66)"
token66a="$(token_of "$out66a")"
doc66A="$root/tester/cleanenv66/DEMO-nextleg-${today}A-chief.md"

cat > "$tmp/stub-arm-66.sh" <<STUB
#!/usr/bin/env bash
# Dump whether each scrubbed name is still SET in this child's
# own environment (not just absent from headed-arm.sh's printed output) --
# the chief's ruling asked for direct evidence on the child process, since
# a text-scan of argv/output cannot tell "unset" from "set to a value that
# happens not to print".
{
    printf 'WORKER_SESSION_PROFILE_SETTINGS=%s\n' "\${WORKER_SESSION_PROFILE_SETTINGS+set}"
    printf 'HIMMEL_WORKER_SESSION_PROFILE=%s\n' "\${HIMMEL_WORKER_SESSION_PROFILE+set}"
    printf 'HIMMEL_CONSOLE_LEG=%s\n' "\${HIMMEL_CONSOLE_LEG+set}"
    printf 'WORKER_SESSION_LANE=%s\n' "\${WORKER_SESSION_LANE+set}"
    printf 'OPENROUTER_MODEL=%s\n' "\${OPENROUTER_MODEL+set}"
    printf 'WORKER_SESSION_API_LANE=%s\n' "\${WORKER_SESSION_API_LANE+set}"
    printf 'WORKER_SESSION_API_ACCOUNT=%s\n' "\${WORKER_SESSION_API_ACCOUNT+set}"
    printf 'HEADED_ARM_REQUIRED_AUTOCOMPACT=%s\n' "\${HEADED_ARM_REQUIRED_AUTOCOMPACT+set}"
    printf 'HEADED_ARM_LAUNCHER_ENV_LINES=%s\n' "\${HEADED_ARM_LAUNCHER_ENV_LINES+set}"
    printf 'HIMMEL_HOLD_KEY=%s\n' "\${HIMMEL_HOLD_KEY+set}"
    printf 'HIMMEL_HOLD_DOC=%s\n' "\${HIMMEL_HOLD_DOC+set}"
    printf 'HIMMEL_HOLD_LABEL=%s\n' "\${HIMMEL_HOLD_LABEL+set}"
    printf 'WRITE_HOLD_OK=%s\n' "\${WRITE_HOLD_OK+set}"
} > "$tmp/child-env-66.txt"
exec "$REPO_REAL/scripts/handover/headed-arm.sh" --dry-run "\$@"
STUB
chmod +x "$tmp/stub-arm-66.sh"

# headed-arm.sh's own presence check for $KONSOLE runs even under --dry-run
# (only the actual launch is skipped) -- a CI runner has no real konsole, so
# this needs the same KONSOLE_CMD stub test-headed-arm.sh already uses,
# never invoked here (dry-run never reaches the launch), only present.
cat > "$tmp/konsole-66" <<'KONSOLE_STUB'
#!/usr/bin/env bash
exit 0
KONSOLE_STUB
chmod +x "$tmp/konsole-66"

out66b="$( ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    HIMMEL_WORKER_SESSION_PROFILE=worker-impl \
    WORKER_SESSION_PROFILE_SETTINGS=/leaked-66/settings.json \
    WORKER_SESSION_PROFILE_PREFACE=/leaked-66/preface.md \
    WORKER_SESSION_PROFILE_MCP_CONFIG=/leaked-66/mcp.json \
    WORKER_SESSION_CLAUDE_BIN=/leaked-66/claude \
    HIMMEL_LEAN_WORKER_SESSION=1 HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=leaked-chief-66 \
    WORKER_SESSION_EFFORT=high CLAUDE_CODE_EFFORT_LEVEL=high CLAUDEX_LANE_OK=1 \
    WORKER_SESSION_LANE=openrouter OPENROUTER_MODEL=anthropic/claude-sonnet-5.5 \
    WORKER_SESSION_API_LANE=on WORKER_SESSION_API_ACCOUNT=A \
    CR_TRIGGER_SUPPRESS=1 IMPL_GUARD_OK=1 INLINE_IMPL_OK=1 HIMMEL_READ_CLAMP_LINES=4000 \
    HIMMEL_CONSOLE_RELAY=1 HIMMEL_HOLD_KEY=HIMMEL-1 HIMMEL_HOLD_DOC=/leaked-66/doc.md HIMMEL_HOLD_LABEL=N1 WRITE_HOLD_OK=1 \
    HEADED_ARM_LAUNCHER=/leaked-66/worker-claude-launcher.sh HEADED_ARM_RECORDER=1 \
    HEADED_ARM_REQUIRED_AUTOCOMPACT=200000 \
    HEADED_ARM_LAUNCHER_ENV_LINES=LEAK=1 \
    HEADED_ARM_LAUNCHER_ENV="CLAUDEX_LANE_OK=1 WORKER_SESSION_PROFILE_SETTINGS=/leaked-66/settings.json " \
    HEADED_ARM_UNAME=Darwin \
    CHIEF_CONTEXT=1m \
    KONSOLE_CMD="$tmp/konsole-66" \
    CHIEF_HEADED_ARM="$tmp/stub-arm-66.sh" CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$tmp/work66" \
    bash "$C" next --bucket cleanenv66 --arm --deadline-min 0 ) 2>&1 )"
rc66b=$?
check "66 next --arm from a leaked worker env still succeeds (rc=0)" "$rc66b" "0"
check "66 CHIEF_CONTEXT=1m survives the leaked required-autocompact pin, model stays bare (native 1M)" \
    "$(printf '%s\n' "$out66b" | grep -c '^headed-arm: context=1m .*model=claude-opus-5-5 runs 1M without a suffix .*(autocompact=auto)$')" "1"
check "66 dry-run resolves the real launcher, not the leaked shim; recorder not inherited" \
    "$(printf '%s\n' "$out66b" | grep -c '^headed-arm: launcher=claude recorder=0 ')" "1"
check "66 no leaked worker-profile value reaches the armed chief's argv/env" \
    "$(printf '%s\n' "$out66b" | grep -c 'leaked-66')" "0"
check "66 armed child's OWN environment still lacks WORKER_SESSION_PROFILE_SETTINGS (not just unprinted)" \
    "$(grep -c '^WORKER_SESSION_PROFILE_SETTINGS=set$' "$tmp/child-env-66.txt")" "0"
check "66 armed child's OWN environment still lacks HIMMEL_CONSOLE_LEG (not just unprinted)" \
    "$(grep -c '^HIMMEL_CONSOLE_LEG=set$' "$tmp/child-env-66.txt")" "0"
check "66 armed child's OWN environment still lacks HEADED_ARM_REQUIRED_AUTOCOMPACT (not just unprinted)" \
    "$(grep -c '^HEADED_ARM_REQUIRED_AUTOCOMPACT=set$' "$tmp/child-env-66.txt")" "0"
check "66 armed child's OWN environment still lacks HEADED_ARM_LAUNCHER_ENV_LINES (not just unprinted)" \
    "$(grep -c '^HEADED_ARM_LAUNCHER_ENV_LINES=set$' "$tmp/child-env-66.txt")" "0"
HANDOVER_DIR="$root" bash "$QL" release "$doc66A" "$token66a" >/dev/null 2>&1

# --- 67: chief_context_worker_env_unset_names must name
# every var headed-arm-worker.sh propagates to a worker via worker_propagate_env, so a
# NEW worker_propagate_env call site there is a visible gap here, not a silent
# new leak (headed-arm-worker.sh is read-only here; this is the
# contract's "a test that fails when it gains a var the strip list does not
# name").
propagated67="$(grep -v -E '^[[:space:]]*#' "$REPO_REAL/scripts/handover/chief-kit/headed-arm-worker.sh" | grep -oE 'worker_propagate_env [A-Z_][A-Z0-9_]*' | awk '{print $2}' | sort -u)"
strip_list67="$( ( . "$REPO_REAL/scripts/lib/chief-context.sh"; chief_context_worker_env_unset_names ) | sort -u)"
missing67="$(comm -23 <(printf '%s\n' "$propagated67") <(printf '%s\n' "$strip_list67"))"
check "67 every worker_propagate_env name in headed-arm-worker.sh is in the strip list" "$missing67" ""
seam67="$( ( . "$REPO_REAL/scripts/lib/chief-context.sh"; chief_context_launch_seam_env_names ) | sort -u)"
check "67 every launch-seam name is in the strip list" "$(comm -23 <(printf '%s\n' "$seam67") <(printf '%s\n' "$strip_list67"))" ""
for hold67 in HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC HIMMEL_HOLD_LABEL WRITE_HOLD_OK; do
    check "67 the strip list names $hold67" "$(printf '%s\n' "$strip_list67" | grep -c "^$hold67\$")" "1"
    check "67 armed child's own environment strips $hold67 (an arm from inside a worker carries none)" \
        "$(grep -c "^$hold67=set\$" "$tmp/child-env-66.txt")" "0"
done
check "67 armed child's own environment strips WORKER_SESSION_LANE" \
    "$(grep -c '^WORKER_SESSION_LANE=set$' "$tmp/child-env-66.txt")" "0"
for api67 in WORKER_SESSION_API_LANE WORKER_SESSION_API_ACCOUNT; do
    check "67 the strip list names $api67" "$(printf '%s\n' "$strip_list67" | grep -c "^$api67\$")" "1"
    check "67 armed child's own environment strips $api67" "$(grep -c "^$api67=set\$" "$tmp/child-env-66.txt")" "0"
done
check "67 armed child's own environment strips OPENROUTER_MODEL" \
    "$(grep -c '^OPENROUTER_MODEL=set$' "$tmp/child-env-66.txt")" "0"
check "67 armed child's own environment strips HIMMEL_WORKER_SESSION_PROFILE" \
    "$(grep -c '^HIMMEL_WORKER_SESSION_PROFILE=set$' "$tmp/child-env-66.txt")" "0"

# --- 68: --project <dir> -- a chief for a repo that is NOT this himmel
# checkout (the himmel-ops plugin's /chief, run from e.g. ~/Websites). The
# bucket and prefix come from the project, never from himmel's own
# JIRA_PROJECT_KEY, and the armed session opens in the project, not in himmel.
proj68="$tmp/Web Sites68"; mkdir -p "$proj68"
out68="$(chief new --project "$proj68" --dry-run 2>&1)"
check "68 --project: bucket derived from the project dir" \
    "$(printf '%s\n' "$out68" | grep -c "^would-doc: $root/tester/web-sites68/WEBSITES68-nextleg-${today}A-chief.md\$")" "1"
check "68 --project: himmel's JIRA_PROJECT_KEY is not the prefix" \
    "$(printf '%s\n' "$out68" | grep -c 'DEMO-nextleg')" "0"
check "68 --project: dry-run names the project the session opens in" \
    "$(printf '%s\n' "$out68" | grep -c "^would-project: $proj68\$")" "1"
out68b="$(chief new --project "$proj68" --bucket other68 --prefix OTH --dry-run 2>&1)"
check "68 --project: explicit --bucket/--prefix still win" \
    "$(printf '%s\n' "$out68b" | grep -c "^would-doc: $root/tester/other68/OTH-nextleg-")" "1"
out68c="$(chief new --project "$fixture_repo" --dry-run 2>&1)"
check "68 --project at the himmel checkout itself changes nothing (JIRA key kept)" \
    "$(printf '%s\n' "$out68c" | grep -c '^would-doc: .*/DEMO-nextleg-')" "1"
check "68 --project at the himmel checkout prints no would-project" \
    "$(printf '%s\n' "$out68c" | grep -c '^would-project:')" "0"
rc68=0; chief new --project "$tmp/no-such-68" --dry-run >/dev/null 2>&1 || rc68=$?
check "68 --project on a missing dir is a usage error" "$rc68" "1"
cat > "$tmp/stub-arm-68.sh" <<'STUB'
#!/usr/bin/env bash
echo "stub-arm-68: HEADED_ARM_REPO=${HEADED_ARM_REPO:-<unset>}"
STUB
out68d="$( ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    HANDOVER_REGISTRY="$tmp/no-such-registry-68.json" \
    CHIEF_HEADED_ARM="$tmp/stub-arm-68.sh" CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$tmp/work68" \
    bash "$C" new --project "$proj68" --arm --deadline-min 0 ) 2>&1 )"
# 68d: the chief session itself stays
# in the himmel checkout -- --project is data recorded in the doc, never an
# exported HEADED_ARM_REPO for the ARMED CHIEF (a worker for the project is
# dispatched separately via WORKER_SESSION_REPO). RED against the imported commit (which
# exported HEADED_ARM_REPO=$proj68 here), GREEN after the fix.
check "68d --project --arm does NOT export HEADED_ARM_REPO for the chief" \
    "$(printf '%s\n' "$out68d" | grep -c "^stub-arm-68: HEADED_ARM_REPO=<unset>\$")" "1"
doc68="$root/tester/web-sites68/WEBSITES68-nextleg-${today}A-chief.md"
check "68d the doc records the project (not just the dry-run line)" \
    "$(grep -c "The project this console is FOR is \*\*\`$proj68\`\*\*" "$doc68" 2>/dev/null)" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc68" "$(token_of "$out68d")" >/dev/null 2>&1

# 68i: a HEADED_ARM_REPO inherited from a worker's launch (the caller's own
# environment) must not reach the chief's launcher: headed-arm.sh would take it
# as the session's working directory and open the chief in the worker's worktree.
cat > "$tmp/stub-arm-68i.sh" <<'STUB'
#!/usr/bin/env bash
echo "stub-arm-68i: HEADED_ARM_REPO=${HEADED_ARM_REPO:-<unset>}"
echo "stub-arm-68i: PWD=$PWD"
STUB
mkdir -p "$tmp/worker-wt-68i"
out68i="$( ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
    HANDOVER_REGISTRY="$tmp/no-such-registry-68i.json" HEADED_ARM_REPO="$tmp/worker-wt-68i" \
    CHIEF_HEADED_ARM="$tmp/stub-arm-68i.sh" CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$tmp/work68i" \
    bash "$C" new --project "$proj68" --arm --deadline-min 0 ) 2>&1 )"
check "68i a HEADED_ARM_REPO inherited by the chief arm is NOT passed on to the launcher" \
    "$(printf '%s\n' "$out68i" | grep -c "^stub-arm-68i: HEADED_ARM_REPO=<unset>\$")" "1"
check "68i the launcher still starts in the himmel checkout, not the inherited directory" \
    "$(printf '%s\n' "$out68i" | grep -c "^stub-arm-68i: PWD=$fixture_repo\$")" "1"
doc68i="$(printf '%s\n' "$out68i" | sed -n 's/^armed: name=[^ ]* doc=\([^ ]*\) .*/\1/p')"
HANDOVER_DIR="$root" bash "$QL" release "${doc68i:-/nonexistent}" "$(token_of "$out68i")" >/dev/null 2>&1

# --- 68e/68f (change 4): project -> bucket/prefix through the handover
# registry, via a SCRATCH registry file only -- never ~/.claude/handover/registry.json.
reg68="$tmp/registry-68.json"
regproj68="$tmp/Widget Co 68"; mkdir -p "$regproj68"
regproj68_canon="$(cd "$regproj68" && pwd -P)"
cat > "$reg68" <<JSON
{"repos":{"widgets68":{"path":"$regproj68_canon","user":"tester","aliases":[],"keywords":[],"branch_prefix":"","jira_project":"WIDG68"}}}
JSON
out68e="$( HANDOVER_REGISTRY="$reg68" chief new --project "$regproj68" --dry-run 2>&1 )"
check "68e a registered path resolves to its registry key + jira_project" \
    "$(printf '%s\n' "$out68e" | grep -c "^would-doc: $root/tester/widgets68/WIDG68-nextleg-${today}A-chief.md\$")" "1"

collideproj68="$tmp/collideproj68"; mkdir -p "$collideproj68"
cat > "$reg68" <<JSON
{"repos":{"collideproj68":{"path":"$tmp/some-other-real-project","user":"tester","aliases":[],"keywords":[],"branch_prefix":"","jira_project":"COLL"}}}
JSON
rc68f=0
out68f="$( HANDOVER_REGISTRY="$reg68" chief new --project "$collideproj68" --dry-run 2>&1 )" || rc68f=$?
check "68f a basename collision with an unrelated registered key is refused" "$rc68f" "1"
check "68f collision refusal names the conflicting registered path" \
    "$(printf '%s\n' "$out68f" | grep -c "collides with the registered project at '$tmp/some-other-real-project'")" "1"
check "68f no doc written on a collision refusal" \
    "$([ -e "$root/tester/collideproj68" ] && echo yes || echo no)" "no"

# --- guard_chief_project_*: a --project folder that would not load the guard hooks is refused (18)
# before any doc/registry write or arm; the suite-level opt-out is dropped with env -u.
gp_proj="$tmp/guard-scratch-proj"; mkdir -p "$gp_proj"
gp_reg="$tmp/guard-registry.json"; printf '{"repos":{}}\n' > "$gp_reg"
gp_before="$(cksum < "$gp_reg")"
printf '#!/usr/bin/env bash\ntouch "%s"\n' "$tmp/gp-arm-ran" > "$tmp/gp-arm-stub.sh"
gp_rc=0
# shellcheck disable=SC2016  # literal bash -c body
gp_out="$( env -u UNGUARDED_LAUNCH_OK HANDOVER_REGISTRY="$gp_reg" bash -c 'cd "$1" && HANDOVER_DIR="$2" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_HEADED_ARM="$3" CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$4" bash "$5" new --project "$6" --arm --deadline-min 0' _ "$fixture_repo" "$root" "$tmp/gp-arm-stub.sh" "$tmp/work-gp" "$C" "$gp_proj" 2>&1 )" || gp_rc=$?
check "guard_chief_project_scratch exits 18" "$gp_rc" "18"
check "guard_chief_project_scratch names the folder" \
    "$(printf '%s\n' "$gp_out" | grep -c "^chief: refusing to launch guard-scratch-proj: $gp_proj does not load the himmel guard hooks (not a git work tree)\\.")" "1"
check "guard_chief_project_scratch registry bytes unchanged" "$(cksum < "$gp_reg")" "$gp_before"
check "guard_chief_project_scratch no chief doc written" \
    "$([ -e "$root/tester/guard-scratch-proj" ] && echo yes || echo no)" "no"
check "guard_chief_project_scratch no arm stub call" "$([ -e "$tmp/gp-arm-ran" ] && echo yes || echo no)" "no"

gp_rc=0
# shellcheck disable=SC2016  # literal bash -c body
gp_out="$( env HANDOVER_REGISTRY="$gp_reg" bash -c 'cd "$1" && HANDOVER_DIR="$2" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO bash "$3" new --project "$4" --dry-run' _ "$fixture_repo" "$root" "$C" "$gp_proj" 2>&1 )" || gp_rc=$?
check "guard_chief_project_optout proceeds (rc 0)" "$gp_rc" "0"
check "guard_chief_project_optout prints exactly one WARN" \
    "$(printf '%s\n' "$gp_out" | grep -c "^WARN unguarded launch of guard-scratch-proj in $gp_proj (not a git work tree; UNGUARDED_LAUNCH_OK=1)\$")" "1"

# control: a registered adopter with a complete user layer starts without the opt-out.
gp_cfg="$tmp/gp-cfg"; mkdir -p "$gp_cfg"
gp_adopter="$tmp/gp-adopter"; mkdir -p "$gp_adopter"
git -C "$gp_adopter" init -q -b main && git -C "$gp_adopter" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
gp_adopter="$(cd "$gp_adopter" && pwd -P)"
mkdir -p "$tmp/gp-state" "$tmp/gp-home"
env HANDOVER_REGISTRY="$gp_reg" USER_SLUG=tester bash "$REPO_REAL/scripts/handover/register-state.sh" \
    --repo-path "$gp_adopter" --state-host "$tmp/gp-state" >/dev/null 2>&1
env HOME="$tmp/gp-home" HIMMEL_REPO="$REPO_REAL" CLAUDE_USER_SETTINGS="$gp_cfg/settings.json" \
    node "$REPO_REAL/scripts/hooks/guardrail-block.mjs" install --node "$(command -v node)" --bash "$(command -v bash)" >/dev/null 2>&1
gp_rc=0
# shellcheck disable=SC2016  # literal bash -c body
gp_out="$( env -u UNGUARDED_LAUNCH_OK HOME="$tmp/gp-home" HIMMEL_REPO="$REPO_REAL" CLAUDE_CONFIG_DIR="$gp_cfg" HANDOVER_REGISTRY="$gp_reg" \
    bash -c 'cd "$1" && HANDOVER_DIR="$2" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO bash "$3" new --project "$4" --dry-run' _ "$fixture_repo" "$root" "$C" "$gp_adopter" 2>&1 )" || gp_rc=$?
check "chief_project_registered_adopter proceeds (rc 0)" "$gp_rc" "0"
check "guard_chief_project_guarded_no_warn: registered adopter, opt-out dropped, no refusal and 0 WARN" \
    "$(printf '%s\n' "$gp_out" | grep -c "refusing to launch\|^WARN unguarded")" "0"

for gp_kind in personal state obsidian holdsroot; do
    gp_sw="$tmp/gp-sw-$gp_kind"; mkdir -p "$gp_sw"
    git -C "$gp_sw" init -q -b main && git -C "$gp_sw" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
    : > "$gp_sw/.single-writer"
    [ "$gp_kind" = state ] && printf '{"template":"vault"}\n' > "$gp_sw/.vault-template.json"
    [ "$gp_kind" = obsidian ] && mkdir "$gp_sw/.obsidian"
    gp_sw="$(cd "$gp_sw" && pwd -P)"
    gp_hroot="$root"
    [ "$gp_kind" = holdsroot ] && { mkdir "$gp_sw/handovers"; gp_hroot="$gp_sw/handovers"; }
    env HANDOVER_REGISTRY="$gp_reg" USER_SLUG=tester bash "$REPO_REAL/scripts/handover/register-state.sh" \
        --repo-path "$gp_sw" --state-host "$tmp/gp-state" >/dev/null 2>&1
    gp_rc=0
    # shellcheck disable=SC2016  # literal bash -c body
    gp_out="$( env -u UNGUARDED_LAUNCH_OK HOME="$tmp/gp-home" HIMMEL_REPO="$REPO_REAL" CLAUDE_CONFIG_DIR="$gp_cfg" HANDOVER_REGISTRY="$gp_reg" \
        bash -c 'cd "$1" && HANDOVER_DIR="$2" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO bash "$3" new --project "$4" --dry-run' _ "$fixture_repo" "$gp_hroot" "$C" "$gp_sw" 2>&1 )" || gp_rc=$?
    if [ "$gp_kind" = personal ]; then
        check "SCRUM-15 registered personal repo with .single-writer proceeds (rc 0)" "$gp_rc" "0"
    else
        check "SCRUM-15 state repo ($gp_kind) with .single-writer is refused (rc 18)" "$gp_rc" "18"
    fi
    if [ "$gp_kind" = personal ]; then
        gp_rc=0
        # shellcheck disable=SC2016  # literal bash -c body
        gp_out="$( env -u UNGUARDED_LAUNCH_OK -u HANDOVER_DIR HOME="$tmp/gp-home" HIMMEL_REPO="$REPO_REAL" CLAUDE_CONFIG_DIR="$gp_cfg" HANDOVER_REGISTRY="$gp_reg" \
            bash -c 'cd "$1" && USER_SLUG=tester JIRA_PROJECT_KEY=DEMO bash "$2" new --project "$3" --dry-run' _ "$fixture_repo" "$C" "$gp_sw" 2>&1 )" || gp_rc=$?
        check "SCRUM-15 personal .single-writer repo with HANDOVER_DIR unset is not refused (rc != 18)" \
            "$([ "$gp_rc" != 18 ] && echo yes || echo no)" "yes"
        check "SCRUM-15 personal .single-writer repo with HANDOVER_DIR unset prints no launch refusal" \
            "$(printf '%s\n' "$gp_out" | grep -c "refusing to launch")" "0"
    fi
done

# --- 68g (change 7): a SYMLINK to the himmel checkout given as --project is
# canonicalized with pwd -P and recognized as himmel itself, not a foreign
# project (skips on hosts where a real symlink doesn't stick, e.g. Git Bash).
if [ "$HOST_SYMLINKS_REAL" = "1" ]; then
    himmel_link68="$tmp/himmel-link-68"
    ln -s "$fixture_repo" "$himmel_link68"
    out68g="$( HANDOVER_REGISTRY="$tmp/no-such-registry-68.json" chief new --project "$himmel_link68" --dry-run 2>&1 )"
    check "68g a symlink to himmel is treated as himmel (no would-project)" \
        "$(printf '%s\n' "$out68g" | grep -c '^would-project:')" "0"
    check "68g a symlink to himmel keeps himmel's own JIRA key" \
        "$(printf '%s\n' "$out68g" | grep -c '^would-doc: .*/DEMO-nextleg-')" "1"
fi

# --- 68h: the 68f collision
# message itself says "pass --bucket to disambiguate", but the collision
# exit used to fire unconditionally -- an explicit --bucket could never
# reach the bucket-resolution code below it. RED against the pre-fix
# collision-exit (always refuses), GREEN after (only refuses when --bucket
# was not given).
collideproj68h="$tmp/collideproj68h"; mkdir -p "$collideproj68h"
cat > "$reg68" <<JSON
{"repos":{"collideproj68h":{"path":"$tmp/some-other-real-project","user":"tester","aliases":[],"keywords":[],"branch_prefix":"","jira_project":"COLL"}}}
JSON
rc68h=0
out68h="$( HANDOVER_REGISTRY="$reg68" chief new --project "$collideproj68h" --bucket disambig68h --dry-run 2>&1 )" || rc68h=$?
check "68h an explicit --bucket disambiguates a registry collision (no refusal)" "$rc68h" "0"
check "68h the disambiguated doc uses the explicit --bucket" \
    "$(printf '%s\n' "$out68h" | grep -c "^would-doc: $root/tester/disambig68h/")" "1"

# --- 69a/69b/69c:
# `next` with no --project must not silently record the successor as "the
# himmel checkout itself" for a chain that is FOR a foreign project -- the
# plugin chief.md no longer derives --project for `next` (only for `new`,
# see marketplace/plugins/himmel-ops/commands/chief.md), so without this a
# foreign-project chain's successor would fall back into himmel's own DEMO
# bucket. RED against a chief.sh that never seeds PROJECT_ARG
# from the predecessor doc.
reg69="$tmp/registry-69.json"
foreignproj69="$tmp/Acme Co 69"; mkdir -p "$foreignproj69"
foreignproj69_canon="$(cd "$foreignproj69" && pwd -P)"
cat > "$reg69" <<JSON
{"repos":{"acme69":{"path":"$foreignproj69_canon","user":"tester","aliases":[],"keywords":[],"branch_prefix":"","jira_project":"ACME69"}}}
JSON
out69a_new="$( HANDOVER_REGISTRY="$reg69" chief new --project "$foreignproj69" )"
token69a_new="$(token_of "$out69a_new")"
doc69A="$root/tester/acme69/ACME69-nextleg-${today}A-chief.md"
check "69 setup: predecessor doc written under the foreign project's registry bucket" "$([ -f "$doc69A" ] && echo yes)" "yes"

out69a="$( HANDOVER_REGISTRY="$reg69" chief next --doc "$doc69A" --dry-run )"
check "69a next --doc with no --project derives the foreign bucket/prefix from the predecessor's recorded project" \
    "$(printf '%s\n' "$out69a" | grep -c "^would-doc: $root/tester/acme69/ACME69-nextleg-${today}B-chief.md\$")" "1"
check "69a next --doc with no --project inherits the predecessor's recorded project" \
    "$(printf '%s\n' "$out69a" | grep -c "^would-project: $foreignproj69\$")" "1"

# --- 69b: an explicit --project/--bucket/--prefix on next still overrides
# the inherited value (same predecessor doc as 69a -- --dry-run never claims
# the successor letter, so it stays reusable across these sub-cases).
otherproj69="$tmp/Other Co 69"; mkdir -p "$otherproj69"
out69b="$( HANDOVER_REGISTRY="$reg69" chief next --doc "$doc69A" --project "$otherproj69" --bucket otherdst69 --prefix OTH69 --dry-run )"
check "69b an explicit --project/--bucket/--prefix on next overrides the inherited project" \
    "$(printf '%s\n' "$out69b" | grep -c "^would-doc: $root/tester/otherdst69/OTH69-nextleg-${today}B-chief.md\$")" "1"
check "69b overridden would-project reflects the explicit --project, not the inherited one" \
    "$(printf '%s\n' "$out69b" | grep -c "^would-project: $otherproj69\$")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc69A" "$token69a_new" >/dev/null 2>&1

# --- 69c: a predecessor doc with no recorded project (a native himmel-only
# chain, e.g. case 1's docA) keeps today's fallback -- no project inherited.
out69c="$( chief next --bucket demorepo --doc "$docA" --dry-run )"
check "69c a predecessor doc with no recorded project prints no would-project (native fallback unchanged)" \
    "$(printf '%s\n' "$out69c" | grep -c '^would-project:')" "0"

# --- 70: the plugin runs chief.sh with the
# cwd in a FOREIGN repo. `repo` (template, kit, queue-lock, the doc's REPO)
# must come from chief.sh's OWN location, never the cwd: RED against the
# cwd-first resolve_repo (missing template rc=2 / the foreign queue-lock ran).
chief_from() {  # chief_from <cwd> <args...>
    local d="$1"; shift
    ( cd "$d" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR="$tmp/defaultwork" bash "$C" "$@" )
}
foreign70="$tmp/foreign70"; mkdir -p "$foreign70"; git init -q "$foreign70"
rc70a=0; out70a="$(chief_from "$foreign70" new --bucket c1plain --dry-run 2>&1)" || rc70a=$?
check "70a a plain foreign cwd still gets himmel's template (dry-run rc=0)" "$rc70a" "0"
check "70a the kit is himmel's, not the foreign cwd's" \
    "$(printf '%s\n' "$out70a" | grep -c "^would-kit: $fixture_repo/scripts/handover/chief-kit\$")" "1"
# A foreign repo shipping its own template and a booby-trapped queue-lock: the
# trap writes a sentinel if it is ever executed.
evil70="$tmp/evil70"; mkdir -p "$evil70/docs/handover" "$evil70/scripts/handover"
git init -q "$evil70"
printf 'EVIL-TEMPLATE {{LETTER}} {{SESSION_NAME}} {{REPO}} {{PROJECT}} {{KIT}} {{RELEASE_TOKEN}}\n' > "$evil70/docs/handover/chief-template.md"
cp "$fixture_repo/docs/handover/chief-handoff-template.md" "$evil70/docs/handover/chief-handoff-template.md"
printf '#!/usr/bin/env bash\necho ran > %q\nexit 0\n' "$tmp/evil70-sentinel" > "$evil70/scripts/handover/queue-lock.sh"
rc70b=0; out70b="$(chief_from "$evil70" new --bucket c1evil 2>&1)" || rc70b=$?
check "70b a real new from a foreign cwd shipping its own template succeeds" "$rc70b" "0"
check "70b the foreign repo's queue-lock.sh is never executed" "$([ -e "$tmp/evil70-sentinel" ] && echo ran || echo clean)" "clean"
doc70b="$root/tester/c1evil/DEMO-nextleg-${today}A-chief.md"
check "70b the doc is rendered from himmel's template, not the foreign one" "$(grep -c 'EVIL-TEMPLATE' "$doc70b" 2>/dev/null)" "0"
check "70b the doc points at the himmel checkout" \
    "$(grep -c "^> \*\*\`$fixture_repo\`\*\*\. The project this console is FOR" "$doc70b" 2>/dev/null)" "1"
check "70b the doc never names the foreign cwd" "$(grep -c "$evil70" "$doc70b" 2>/dev/null)" "0"
HANDOVER_DIR="$root" bash "$QL" release "$doc70b" "$(token_of "$out70b")" >/dev/null 2>&1

# --- 70c (I3): the printed launch line cds into the himmel checkout first, so a
# line pasted into the foreign terminal starts the chief in himmel (its hooks,
# its GO gate), not in the foreign cwd.
launch70="$(printf '%s\n' "$out70a" | sed -n 's/^would-launch: //p')"
case "$launch70" in
    "cd $(printf '%q' "$fixture_repo") && { bash "*) l70=cd-himmel ;;
    *) l70="$launch70" ;;
esac
check "70c the printed launch line cds into the himmel checkout first" "$l70" "cd-himmel"
# ... and a cd that fails must not fall through to running claude elsewhere:
# the whole line is one `&&` group, so a failed cd skips the recorder AND claude.
case "$launch70" in
    *"; }") l70e=braced ;;
    *) l70e="$launch70" ;;
esac
check "70c the cd guards the whole line (one braced group)" "$l70e" "braced"

# --- 71 (I1): a same-NAME repo at a different path must not inherit himmel's or
# notes' bucket/prefix through a registry ALIAS.
reg71="$tmp/registry-71.json"
notes71="$tmp/notes71"; mkdir -p "$notes71"
cat > "$reg71" <<JSON
{"repos":{"himmel71":{"path":"$fixture_repo","user":"tester","aliases":["himmel71","internal71"],"keywords":[],"branch_prefix":"","jira_project":"HIM71"},"notes71":{"path":"$notes71","user":"tester","aliases":["docs71","vault71x"],"keywords":[],"branch_prefix":"","jira_project":"NOT71"}}}
JSON
for n71 in himmel71 internal71 docs71; do
    other71="$tmp/other71/$n71"; mkdir -p "$other71"
    rc71=0; out71="$( HANDOVER_REGISTRY="$reg71" chief new --project "$other71" --dry-run 2>&1 )" || rc71=$?
    check "71 an unrelated repo named $n71 (a registered key or alias) is refused" "$rc71" "1"
    check "71 $n71 refusal names the collision" "$(printf '%s\n' "$out71" | grep -c 'collides with the registered project')" "1"
    rc71b=0; HANDOVER_REGISTRY="$reg71" chief new --project "$other71" --bucket other71b --dry-run >/dev/null 2>&1 || rc71b=$?
    check "71 $n71 with an explicit --bucket disambiguates" "$rc71b" "0"
done
out71c="$( HANDOVER_REGISTRY="$reg71" chief new --project "$notes71" --dry-run 2>&1 )"
check "71 the registered path itself still resolves to its key + jira_project" \
    "$(printf '%s\n' "$out71c" | grep -c "^would-doc: $root/tester/notes71/NOT71-nextleg-")" "1"

# --- 72 (I2): a predecessor doc's recorded PROJECT that is missing, relative or
# a file is REFUSED like --project would, never silently dropped so the
# successor falls back to himmel's own bucket.
reg72="$tmp/registry-72.json"
proj72="$tmp/Proj 72"; mkdir -p "$proj72"
printf '{"repos":{}}\n' > "$reg72"
out72="$( HANDOVER_REGISTRY="$reg72" chief new --project "$proj72" 2>&1 )"
doc72="$root/tester/proj-72/PROJ72-nextleg-${today}A-chief.md"
check "72 setup: a foreign chain doc records its project" "$(grep -c "The project this console is FOR is \*\*\`$proj72\`\*\*" "$doc72" 2>/dev/null)" "1"
touch "$tmp/a-file-72"
rc72p=0; HANDOVER_REGISTRY="$reg72" chief new --project "$tmp/a-file-72" --dry-run >/dev/null 2>&1 || rc72p=$?
check "72 (control) --project on a file is refused" "$rc72p" "1"
cp "$doc72" "$doc72.orig"
for bad72 in "$tmp/no-such-dir-72" "." "$tmp/a-file-72"; do
    sed "s|The project this console is FOR is \*\*\`$proj72\`\*\*|The project this console is FOR is **\`$bad72\`**|" "$doc72.orig" > "$doc72"
    rc72=0; out72n="$( HANDOVER_REGISTRY="$reg72" chief next --doc "$doc72" --dry-run 2>&1 )" || rc72=$?
    check "72 next refuses a recorded project of '$bad72' (rc=1, like --project)" "$rc72" "1"
    check "72 the refusal is --project's own message for '$bad72'" \
        "$(printf '%s\n' "$out72n" | grep -c "^console: --project must be an existing directory, got '$bad72'\$")" "1"
    check "72 nothing falls back to himmel's bucket for '$bad72'" "$(printf '%s\n' "$out72n" | grep -c '^would-doc:')" "0"
done
cp "$doc72.orig" "$doc72"
out72ok="$( HANDOVER_REGISTRY="$reg72" chief next --doc "$doc72" --dry-run 2>&1 )"
check "72 (control) an intact recorded project still inherits" "$(printf '%s\n' "$out72ok" | grep -c "^would-project: $proj72\$")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc72" "$(token_of "$out72")" >/dev/null 2>&1

# --- 73: a bare `next` with NOTHING pinning down where to
# search (no --doc, no CHIEF_DOC, no --bucket/--project/--prefix) must
# still find a foreign predecessor and inherit ITS bucket/prefix/project --
# not silently fall back to himmel's own DEMO bucket. RED against pre-fix
# chief.sh (state_dir, needed to search, can only ever resolve to himmel's
# own bucket when nothing pins the project down), GREEN after. An isolated
# root avoids any letter/name collision with the rest of this suite.
root73="$tmp/root73"; mkdir -p "$root73"
reg73="$tmp/registry-73.json"
foreignproj73="$tmp/Acme Co 73"; mkdir -p "$foreignproj73"
cat > "$reg73" <<JSON
{"repos":{"acme73":{"path":"$foreignproj73","user":"tester","aliases":[],"keywords":[],"branch_prefix":"","jira_project":"ACME73"}}}
JSON
out73_new="$( HANDOVER_REGISTRY="$reg73" chief_root "$root73" new --project "$foreignproj73" )"
token73_new="$(token_of "$out73_new")"
doc73A="$root73/tester/acme73/ACME73-nextleg-${today}A-chief.md"
check "73 setup: predecessor doc written under the foreign project's registry bucket" "$([ -f "$doc73A" ] && echo yes)" "yes"
HANDOVER_DIR="$root73" bash "$QL" release "$doc73A" "$token73_new" >/dev/null 2>&1

out73="$( HANDOVER_REGISTRY="$reg73" chief_root "$root73" next --dry-run )"
check "73 a bare next with nothing pinning the search finds the foreign predecessor's would-doc" \
    "$(printf '%s\n' "$out73" | grep -c "^would-doc: $root73/tester/acme73/ACME73-nextleg-${today}B-chief.md\$")" "1"
check "73 a bare next inherits the foreign predecessor's recorded project" \
    "$(printf '%s\n' "$out73" | grep -c "^would-project: $foreignproj73\$")" "1"

# --- 74 (mirrors 72 for the auto-discovery path): a poisoned
# recorded PROJECT reached through auto-discovery (no --doc) is refused
# exactly like --project would refuse it -- never silently dropped so the
# successor falls back to himmel's own bucket.
root74="$tmp/root74"; mkdir -p "$root74"
reg74="$tmp/registry-74.json"
proj74="$tmp/Proj 74"; mkdir -p "$proj74"
printf '{"repos":{}}\n' > "$reg74"
out74_new="$( HANDOVER_REGISTRY="$reg74" chief_root "$root74" new --project "$proj74" )"
token74_new="$(token_of "$out74_new")"
doc74A="$root74/tester/proj-74/PROJ74-nextleg-${today}A-chief.md"
check "74 setup: a foreign chain doc records its project" \
    "$(grep -c "The project this console is FOR is \*\*\`$proj74\`\*\*" "$doc74A" 2>/dev/null)" "1"
HANDOVER_DIR="$root74" bash "$QL" release "$doc74A" "$token74_new" >/dev/null 2>&1
cp "$doc74A" "$doc74A.orig"
sed "s|The project this console is FOR is \*\*\`$proj74\`\*\*|The project this console is FOR is **\`$tmp/no-such-dir-74\`**|" "$doc74A.orig" > "$doc74A"
rc74=0; out74="$( HANDOVER_REGISTRY="$reg74" chief_root "$root74" next --dry-run 2>&1 )" || rc74=$?
check "74 a bare next refuses a poisoned recorded project (rc=1, like --project)" "$rc74" "1"
check "74 the refusal is --project's own message" \
    "$(printf '%s\n' "$out74" | grep -c "^console: --project must be an existing directory, got '$tmp/no-such-dir-74'\$")" "1"
check "74 nothing falls back to himmel's bucket" "$(printf '%s\n' "$out74" | grep -c '^would-doc:')" "0"

# 75: the user slug resolves from chief.sh's OWN checkout, never the
# caller's cwd -- the same pinning load_dotenv gets. The plugin
# /himmel-ops:chief runs chief.sh from any directory; from a non-git one
# forge_detect found no origin, so the slug fell back to the cwd's slugified
# git user.name and the chain forked into a second user dir.
tmp75="$tmp/t75"
mkdir -p "$tmp75/bin" "$tmp75/foreign-cwd"
# shellcheck disable=SC2016  # $1/$2 are the stub gh's own args, not ours
printf '#!/usr/bin/env bash\n[ "$1 $2" = "api user" ] && { echo forge-login-75; exit 0; }\nexit 1\n' > "$tmp75/bin/gh"
chmod +x "$tmp75/bin/gh"
printf '[user]\n\tname = Cwd Fallback\n' > "$tmp75/gitconfig"
git -C "$fixture_repo" remote add origin https://github.com/example/himmel.git
out75="$( cd "$tmp75/foreign-cwd" && env -u USER_SLUG -u FORGE HANDOVER_DIR="$root" JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="$tmp/defaultwork" GIT_CONFIG_GLOBAL="$tmp75/gitconfig" GH_CMD="$tmp75/bin/gh" \
    bash "$C" new --dry-run --bucket slug75 2>&1 )"
check "75 slug is chief.sh's own checkout's forge login, not the cwd's git user.name" \
    "$(printf '%s\n' "$out75" | grep -c "^would-doc: $root/forge-login-75/slug75/")" "1"

# 76: an inherited GIT_DIR must not steer the slug either -- the cd
# into chief.sh's checkout is void if git still answers about GIT_DIR's repo
# (no origin -> no forge login -> that repo's own user.name wins).
tmp76="$tmp/t76"
mkdir -p "$tmp76/foreign-cwd"
git init -q "$tmp76/poison"
git -C "$tmp76/poison" config user.name "Env Poison"
out76="$( cd "$tmp76/foreign-cwd" && env -u USER_SLUG -u FORGE HANDOVER_DIR="$root" JIRA_PROJECT_KEY=DEMO \
    CHIEF_WORK_DIR="$tmp/defaultwork" GIT_CONFIG_GLOBAL="$tmp75/gitconfig" GH_CMD="$tmp75/bin/gh" \
    GIT_DIR="$tmp76/poison/.git" bash "$C" new --dry-run --bucket slug76 2>&1 )"
check "76 slug ignores an inherited GIT_DIR (checkout's forge login, not GIT_DIR's user.name)" \
    "$(printf '%s\n' "$out76" | grep -c "^would-doc: $root/forge-login-75/slug76/")" "1"

# 77: `next` COPIES the predecessor's <stem>.fleet.json to the
# successor's stem (copy, not rename: the outgoing waiter still reads its own),
# and the successor stub's ACTION ZERO step 10 names the carried manifest path.
out77="$(chief new --bucket fleet77src)"
token77="$(token_of "$out77")"
doc77A="$root/tester/fleet77src/DEMO-nextleg-${today}A-chief.md"
doc77B="$root/tester/fleet77dst/DEMO-nextleg-${today}B-chief.md"
doc77C="$root/tester/fleet77dst2/DEMO-nextleg-${today}B-chief.md"
man77A="${doc77A%.md}.fleet.json"
man77B="${doc77B%.md}.fleet.json"
man77C="${doc77C%.md}.fleet.json"
chief next --bucket fleet77dst2 --doc "$doc77A" >/dev/null 2>&1
check "77 no predecessor manifest: successor gets none (no-op)" "$([ -e "$man77C" ] && echo yes || echo no)" "no"
# step 10 names the manifest on exactly two lines: the --workers-from arm command and the "Your manifest:" line.
# manifest_lines77 prints <--workers-from lines>/<Your manifest lines>/<every line naming the path>.
manifest_lines77() {
    printf '%s/%s/%s' \
        "$(grep -Fc -- "--workers-from \"$1\"" "$2" 2>/dev/null)" \
        "$(grep -Fc -- "**Your manifest:** \`$1\`" "$2" 2>/dev/null)" \
        "$(grep -Fc -- "$1" "$2" 2>/dev/null)"
}
check "77 no predecessor manifest: step 10 names the successor's own manifest path (arm command and Your manifest line)" \
    "$(manifest_lines77 "$man77C" "$doc77C")" "1/1/2"
printf '{"schema":1,"workers":["/x/worker.md"]}\n' > "$man77A"
chief next --bucket fleet77dst --doc "$doc77A" >/dev/null 2>&1
check "77 manifest is copied to the successor's stem" "$(jq -c 'del(.carried_from, .carried_at)' "$man77B" 2>/dev/null)" '{"schema":1,"workers":["/x/worker.md"]}'
check "77 the predecessor's manifest is left in place (copy, not rename)" "$([ -f "$man77A" ] && echo yes)" "yes"
check "77 successor step 10 names the carried manifest path (arm command and Your manifest line)" "$(manifest_lines77 "$man77B" "$doc77B")" "1/1/2"
check "77 no unrendered {{FLEET_MANIFEST}} left in the successor doc" "$(grep -Fc '{{FLEET_MANIFEST' "$doc77B" 2>/dev/null)" "0"
w77="$tmp/w77"; mkdir -p "$w77"
orig77="$w77/HIMMEL-10257-BL1a-owed-2026-11-23.md"; res77="${orig77%.md}-RESUME.md"
own77="$w77/HIMMEL-10464-N5-own-2026-11-23.md"; ownres77="${own77%.md}-RESUME.md"
printf '# RESUME brief\n' > "$res77"; printf '# brief\n\n## Results\n- 10:00 LIVE — started\n' > "$own77"
touch -d '1 hour ago' "$res77" "$own77"  # gnu-ok: Linux-only kit
printf '# brief\n\n## Results\n- 10:00 LIVE — started\n- 19:31 READY 5793 %s GREEN\n' "$(printf 'a%.0s' $(seq 40))" > "$orig77"
printf '# RESUME brief\n\n## Results\n- 11:00 LIVE — resumed\n' > "$ownres77"
printf '{"schema":1,"workers":[{"doc":"%s","label":"HIMMEL-10257-BL1a-owed-2026-11-23-RESUME","lane":"native"},{"doc":"%s","label":"N5","lane":"native"}]}\n' "$res77" "$ownres77" > "$man77A"
doc77D="$root/tester/fleet77dst3/DEMO-nextleg-${today}B-chief.md"
tok77own="$(token_of "$(HANDOVER_DIR="$root" bash "$QL" acquire "$ownres77" 2>/dev/null)")"
chief next --bucket fleet77dst3 --doc "$doc77A" >/dev/null 2>&1
HANDOVER_DIR="$root" bash "$QL" release "$ownres77" "$tok77own" >/dev/null 2>&1
check "77 (10901) a markerless RESUME row is carried naming the original doc the worker writes" \
    "$(jq -r '.workers[0] | "\(.doc) \(.label) \(.lane)"' "${doc77D%.md}.fleet.json" 2>/dev/null)" "$orig77 HIMMEL-10257-BL1a-owed-2026-11-23 native"
check "77 (10901) a RESUME row whose doc carries its own marker is carried unchanged" \
    "$(jq -r '.workers[1].doc' "${doc77D%.md}.fleet.json" 2>/dev/null)" "$ownres77"
HANDOVER_DIR="$root" bash "$QL" release "$doc77A" "$token77" >/dev/null 2>&1

# --- 78: a name without the -chief suffix is refused, nothing armed
before78="$(find "$root" -type f -not -path "$root/.locks/*" | sort)"
rc78n=0; out78n="$(chief new --bucket nosuffix78 --name roadmap 2>&1)" || rc78n=$?
check "78 new --name roadmap (no -chief suffix) exits non-zero" "$([ "$rc78n" -ne 0 ] && echo yes)" "yes"
check "78 new refusal names the suffix" "$(printf '%s\n' "$out78n" | grep -c -- '-chief')" "1"
rc78x=0; chief next --bucket nosuffix78 --name roadmap >/dev/null 2>&1 || rc78x=$?
check "78 next --name roadmap (no -chief suffix) exits non-zero" "$([ "$rc78x" -ne 0 ] && echo yes)" "yes"
check "78 refusal writes nothing" "$(find "$root" -type f -not -path "$root/.locks/*" | sort)" "$before78"
rc78ok=0; out78ok="$(chief new --bucket nosuffix78 --name roadmap-chief 2>&1)" || rc78ok=$?
check "78 new --name roadmap-chief is accepted" "$rc78ok" "0"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/nosuffix78/DEMO-nextleg-${today}A-roadmap-chief.md" "$(token_of "$out78ok")" >/dev/null 2>&1

# --- 79: the chief profile's himmel-bus opt-in registers the
# armed chief (--predecessor on next), exports only HIMMEL_BUS_NAME plus the
# bind flag, and drops a predecessor's own HIMMEL_BUS_*; opted-out registers
# and exports nothing; a failed register warns and refuses to arm.
bus79="$tmp/bus79"; mkdir -p "$bus79"
cat > "$bus79/arm.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = --role ] && shift 2
printf 'bus_name=%s extra=%s bind=%s\n' "${HIMMEL_BUS_NAME:-<unset>}" "${HIMMEL_BUS_EXTRA:-<unset>}" "${HEADED_ARM_BUS:-<unset>}" >> "$5"
printf 'override=%s\n' "${HIMMEL_LAUNCH_UNBOUND_OK:-<unset>}" >> "$5"
STUB
cat > "$bus79/bus" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/calls"
[ -n "${BUS79_HANG:-}" ] && exec sleep 120
if [ -n "${BUS79_HELD:-}" ]; then
  echo "name already registered: $2 (live holder pid 4242)" >&2
  exit 1
fi
if [ -n "${BUS79_FAIL:-}" ] && { [ -z "${BUS79_FAIL_VERB:-}" ] || [ "$1" = "$BUS79_FAIL_VERB" ]; }; then
  echo "stub bus: $1 refused" >&2
  exit 1
fi
exit 0
STUB
for v79 in in out; do
  if [ "$v79" = in ]; then n79='["qmd","himmel-bus"]'; else n79='["qmd"]'; fi
  printf "console.log('%s');\n" "$n79" > "$bus79/profiles-$v79.mjs"
done
printf "process.exit(3);\n" > "$bus79/profiles-broken.mjs"
chmod +x "$bus79/arm.sh" "$bus79/bus"
run79() { # <variant> <cmd> <bucket> [extra env...]
  local variant="$1" cmd="$2" bucket="$3"; shift 3
  ( cd "$fixture_repo" && env HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
      HIMMEL_BUS_NAME=old-chief HIMMEL_BUS_EXTRA=1 "$@" \
      CHIEF_BUS_CLI="$bus79/bus" CHIEF_BUS_PROFILES_MJS="$bus79/profiles-$variant.mjs" \
      CHIEF_HEADED_ARM="$bus79/arm.sh" CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$tmp/work79" \
      bash "$C" "$cmd" --bucket "$bucket" --name bus79-chief --arm --deadline-min 0 ) 2>&1
}
out79a="$(run79 in new bus79in)"
session79a="DEMO-nextleg-${today}A-bus79-chief"
check "79 opted-in new: register --role console, no predecessor" "$(cat "$bus79/calls" 2>/dev/null)" "register $session79a --role console"
check "79 opted-in new: armed env carries only the registered name + the bind flag" \
    "$(cat "$tmp/work79"/*/launch-"$session79a".log 2>/dev/null | grep -c "^bus_name=$session79a extra=<unset> bind=1\$")" "1"
check "79 opted-in new: the launch log records the registration" \
    "$(cat "$tmp/work79"/*/launch-"$session79a".log 2>/dev/null | grep -c "bus: registered $session79a as chief\$")" "1"
rm -f "$bus79/calls"
out79b="$(run79 in next bus79in)"
session79b="DEMO-nextleg-${today}B-bus79-chief"
check "79 opted-in next: register carries --predecessor <outgoing session>" "$(cat "$bus79/calls" 2>/dev/null)" "register $session79b --role console --predecessor $session79a
succeed $session79b"
check "79 opted-in next: the launch log records the registration and the stamp" \
    "$(cat "$tmp/work79"/*/launch-"$session79b".log 2>/dev/null | grep -c "bus: registered $session79b as chief, stamped successor of $session79a\$")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79in/$session79b.md" "$(token_of "$out79b")" >/dev/null 2>&1
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79in/$session79a.md" "$(token_of "$out79a")" >/dev/null 2>&1
rm -f "$bus79/calls"
out79c="$(run79 out new bus79out)"
session79c="DEMO-nextleg-${today}A-bus79-chief"
check "79 opted-out: bus never called" "$([ -e "$bus79/calls" ] && echo called || echo none)" "none"
check "79 opted-out: armed env carries no HIMMEL_BUS_* and no bind flag" \
    "$(cat "$tmp/work79"/*/launch-"$session79c".log 2>/dev/null | grep -c "^bus_name=<unset> extra=<unset> bind=<unset>\$")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79out/$session79c.md" "$(token_of "$out79c")" >/dev/null 2>&1
rm -f "$bus79/calls"
out79d="$(run79 in new bus79fail BUS79_FAIL=1)"
check "79 failed register: the chief is not armed" "$(printf '%s\n' "$out79d" | grep -c '^armed: ')" "0"
check "79 failed register: warned" "$(printf '%s\n' "$out79d" | grep -c 'WARN bus register failed')" "1"
check "79 failed register: the refusal lands in the launch log" \
    "$(cat "$tmp/work79"/*/launch-"DEMO-nextleg-${today}A-bus79-chief".log 2>/dev/null | grep -c 'WARN: bus register failed for .* refusing to launch')" "1"
check "79 failed register: the refusal names the broken-bus override" \
    "$(printf '%s\n' "$out79d" | grep -c 'set HIMMEL_LAUNCH_UNBOUND_OK=1 in the launching shell')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79fail/DEMO-nextleg-${today}A-bus79-chief.md" "$(token_of "$out79d")" >/dev/null 2>&1
# the operator override for a broken bus arms the chief unbound; a hung bus
# is bounded and refused.
unbound79() { cat "$tmp/work79"/*/launch-"DEMO-nextleg-${today}A-bus79-chief".log 2>/dev/null | grep -c '^bus_name=<unset> extra=<unset> bind=<unset>$'; }
before79o="$(unbound79)"
out79o="$(run79 in new bus79override BUS79_FAIL=1 HIMMEL_LAUNCH_UNBOUND_OK=1)"
check "79 override: the chief arms" "$(printf '%s\n' "$out79o" | grep -c '^armed: ')" "1"
check "79 override: armed unbound, with no bind flag" "$(( $(unbound79) - before79o ))" "1"
check "79 override: the launch log says it launched unbound" \
    "$(cat "$tmp/work79"/*/launch-"DEMO-nextleg-${today}A-bus79-chief".log 2>/dev/null | grep -c 'launching unbound (HIMMEL_LAUNCH_UNBOUND_OK=1)')" "1"
check "79 override: the armed chief does not inherit the override" \
    "$(cat "$tmp/work79"/*/launch-"DEMO-nextleg-${today}A-bus79-chief".log 2>/dev/null | grep -c '^override=1$')" "0"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79override/DEMO-nextleg-${today}A-bus79-chief.md" "$(token_of "$out79o")" >/dev/null 2>&1
out79held="$(run79 in new bus79held BUS79_HELD=1 HIMMEL_LAUNCH_UNBOUND_OK=1)"
check "79 override: a held name is never overridden, nothing armed" "$(printf '%s\n' "$out79held" | grep -c '^armed: ')" "0"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79held/DEMO-nextleg-${today}A-bus79-chief.md" "$(token_of "$out79held")" >/dev/null 2>&1
mkdir -p "$bus79/nomktemp"
# shellcheck disable=SC2016  # deliberately unexpanded: written literally, evaluated when the stub runs.
printf '#!/usr/bin/env bash\ncase "$*" in *chief-bus*) exit 1 ;; esac\nPATH="${PATH#*:}" exec mktemp "$@"\n' > "$bus79/nomktemp/mktemp"
chmod +x "$bus79/nomktemp/mktemp"
out79lost="$(run79 in new bus79lost BUS79_FAIL=1 HIMMEL_LAUNCH_UNBOUND_OK=1 PATH="$bus79/nomktemp:$PATH")"
check "79 override: lost bus output is never overridden, nothing armed" "$(printf '%s\n' "$out79lost" | grep -c '^armed: ')" "0"
check "79 lost bus output: the refusal says so" "$(printf '%s\n' "$out79lost" | grep -c 'output lost (mktemp failed)')" "1"
check "79 lost bus output: the refusal does not advise the override" "$(printf '%s\n' "$out79lost" | grep -c 'set HIMMEL_LAUNCH_UNBOUND_OK=1')" "0"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79lost/DEMO-nextleg-${today}A-bus79-chief.md" "$(token_of "$out79lost")" >/dev/null 2>&1
t79=$SECONDS
out79h="$(run79 in new bus79hang BUS79_HANG=1 BUS_EXEC_SECS=08)"
# the stub sleeps 120s and the bus times out after 8s; a macOS runner adds far more overhead than Linux does, so the bound sits
# well under the stub's sleep (an unbounded wait would take all 120s) rather than just above the 8s timeout
t79_secs=$((SECONDS - t79))
check "79 hung bus: refused within the bound" \
    "$(printf '%s\n' "$out79h" | grep -c '^armed: '):$([ "$t79_secs" -lt 60 ] && echo bounded || echo "slow:${t79_secs}s")" "0:bounded"
check "79 hung bus: the refusal says it timed out" "$(printf '%s\n' "$out79h" | grep -c 'timed out after 8s')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79hang/DEMO-nextleg-${today}A-bus79-chief.md" "$(token_of "$out79h")" >/dev/null 2>&1
# Chief-path twin, on the REAL bus CLI: a chief name already bound
# refuses the launch whether its holder is dead (a chief name is never re-bound)
# or live, exits non-zero, launches nothing and names the holder pid.
if [ -r /proc/self/stat ]; then
  bus9071="$tmp/bus9071"; mkdir -p "$bus9071/state" && chmod 700 "$bus9071/state"
  bus9071_cli="$HERE/../../../marketplace/plugins/himmel-bus/bin/bus"
  session9071="DEMO-nextleg-${today}A-bus79-chief"
  for case9071 in dead live; do
    XDG_STATE_HOME="$bus9071/state" "$bus9071_cli" register "$session9071" --role chief >/dev/null 2>&1
    sleep 30 & pid9071=$!
    XDG_STATE_HOME="$bus9071/state" "$bus9071_cli" bind "$session9071" "$pid9071" >/dev/null 2>&1
    if [ "$case9071" = dead ]; then kill "$pid9071" 2>/dev/null; wait "$pid9071" 2>/dev/null || true; fi
    rc9071=0
    out9071="$( ( cd "$fixture_repo" && env HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
        XDG_STATE_HOME="$bus9071/state" CHIEF_BUS_CLI="$bus9071_cli" CHIEF_BUS_PROFILES_MJS="$bus79/profiles-in.mjs" \
        CHIEF_HEADED_ARM="$bus79/arm.sh" CHIEF_ARM_FOREGROUND=1 CHIEF_WORK_DIR="$tmp/work9071-$case9071" \
        bash "$C" new --bucket "bus9071$case9071" --name bus79-chief --arm --deadline-min 0 ) 2>&1)" || rc9071=$?
    check "9071 chief path, $case9071 holder: launch refused (non-zero)" "$([ "$rc9071" -ne 0 ] && echo refused || echo "rc=$rc9071")" "refused"
    check "9071 chief path, $case9071 holder: nothing armed" \
        "$(cat "$tmp/work9071-$case9071"/*/launch-"$session9071".log 2>/dev/null | grep -c '^bus_name=')" "0"
    contains "$out9071" "$session9071" "9071 chief path, $case9071 holder: refusal names the chief"
    contains "$out9071" "pid $pid9071" "9071 chief path, $case9071 holder: refusal names the holder pid"
    HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus9071$case9071/$session9071.md" "$(token_of "$out9071")" >/dev/null 2>&1
    kill "$pid9071" 2>/dev/null; wait "$pid9071" 2>/dev/null || true
    rm -rf "$bus9071/state/himmel"
  done
fi
# a successor whose register works but whose stamp fails still arms, bound, and says so in the launch log
rm -f "$bus79/calls"
out79e="$(run79 in new bus79stamp)"
out79f="$(run79 in next bus79stamp BUS79_FAIL=1 BUS79_FAIL_VERB=succeed)"
session79f="DEMO-nextleg-${today}B-bus79-chief"
check "79 failed succeed: chief still arms" "$(printf '%s\n' "$out79f" | grep -c '^armed: ')" "1"
check "79 failed succeed: warned on stderr" "$(printf '%s\n' "$out79f" | grep -c 'WARN bus succeed failed')" "1"
check "79 failed succeed: the warning lands in the launch log" \
    "$(cat "$tmp/work79"/*/launch-"$session79f".log 2>/dev/null | grep -c 'WARN: bus succeed failed for .* workers adopt only once')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79stamp/$session79f.md" "$(token_of "$out79f")" >/dev/null 2>&1
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79stamp/DEMO-nextleg-${today}A-bus79-chief.md" "$(token_of "$out79e")" >/dev/null 2>&1
# a profile probe that errors is not "opted out": the chief arms unbound and the launch log says why
rm -f "$bus79/calls"
out79g="$(run79 broken new bus79probe)"
check "79 broken profile probe: chief still arms" "$(printf '%s\n' "$out79g" | grep -c '^armed: ')" "1"
check "79 broken profile probe: bus never called" "$([ -e "$bus79/calls" ] && echo called || echo none)" "none"
check "79 broken profile probe: warned on stderr" "$(printf '%s\n' "$out79g" | grep -c 'WARN bus profile probe failed')" "1"
check "79 broken profile probe: the warning lands in the launch log" \
    "$(cat "$tmp/work79"/*/launch-"DEMO-nextleg-${today}A-bus79-chief".log 2>/dev/null | grep -c 'WARN: bus profile probe failed')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus79probe/DEMO-nextleg-${today}A-bus79-chief.md" "$(token_of "$out79g")" >/dev/null 2>&1

# --- 80. wrap refuses while a non-harness process is alive -------------------
# wrap-subtree-check.sh and live-subagents.sh are stubbed through their seams;
# the stub subtree check reports WITHHELD rows from $w80/rows until the file is
# emptied, and the chief-wait waiter case uses a REAL process so the TERM is
# observed, not logged.
w80="$tmp/wrap80"; mkdir -p "$w80"
printf '#!/usr/bin/env bash\necho live-subagents=0\n' > "$w80/lsa.sh"
cat > "$w80/subtree.sh" <<'STUB'
#!/usr/bin/env bash
rows="$W80/rows"
if [ -n "${W80_RC2:-}" ]; then echo "WITHHELD: cannot read the process table"; exit 2; fi
n=0; out=""
while read -r l; do
    [ -n "$l" ] || continue
    pid="${l#pid=}"; pid="${pid%% *}"
    kill -0 "$pid" 2>/dev/null || continue
    # an orphan reparented to init is no longer under the session
    pp="${l#*ppid=}"; pp="${pp%% *}"
    [ "$pp" = 1 ] || kill -0 "$pp" 2>/dev/null || continue
    n=$((n+1)); out="$out  $l
"
done < "$rows" 2>/dev/null
if [ "$n" -eq 0 ]; then echo "CLOSABLE: no non-harness process under claude pid 1"; exit 0; fi
printf 'WITHHELD: %s process(es) still alive under claude pid 1\n%s' "$n" "$out"
exit 1
STUB
chmod +x "$w80/lsa.sh" "$w80/subtree.sh"
wrap80() { # wrap80 <doc> <token>
    ( cd "$fixture_repo" && W80="$w80" HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO \
        CHIEF_WORK_DIR="$tmp/defaultwork" LIVE_SUBAGENTS_BIN="$w80/lsa.sh" WRAP_SUBTREE_CHECK_BIN="$w80/subtree.sh" \
        W80_RC2="${W80_RC2:-}" bash "$C" wrap "$1" "$2" ) 2>&1
}
mk80() { # mk80 <name> -> sets doc80 and tok80 (a live chief doc with the lock held)
    doc80="$w80/$1.md"
    printf '%s\n' '# chief' '## Results' '- 10:00 LIVE — up' > "$doc80"
    tok80="$(token_of "$(HANDOVER_DIR="$root" bash "$QL" acquire "$doc80" 2>&1)")"
}
lock80() { HANDOVER_DIR="$root" bash "$QL" status "$doc80" >/dev/null 2>&1 && echo free || echo held; }

mk80 sleeper
sleep 300 & sleeper80=$!
printf 'pid=%s ppid=1 etime=00:05 cmd=sleep 300\n' "$sleeper80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 live sleep child: wrap refused (rc 5)" "$rc" "5"
check "80 live sleep child: refusal names the process" "$(printf '%s\n' "$out" | grep -c "pid=$sleeper80 .*cmd=sleep 300")" "1"
check "80 live sleep child: names the reason" "$(printf '%s\n' "$out" | grep -c 'wrap refused: .*non-harness process')" "1"
check "80 live sleep child: WRAPPED not written" "$(grep -c WRAPPED "$doc80")" "0"
check "80 live sleep child: lock still held" "$(lock80)" "held"
check "80 live sleep child: the process is untouched" "$(kill -0 "$sleeper80" 2>/dev/null && echo alive || echo dead)" "alive"
kill "$sleeper80" 2>/dev/null; wait "$sleeper80" 2>/dev/null

rc=0; out="$(W80_RC2=1 wrap80 "$doc80" "$tok80")" || rc=$?
check "80 unprovable subtree: wrap refused (rc 5)" "$rc" "5"
check "80 unprovable subtree: WRAPPED not written" "$(grep -c WRAPPED "$doc80")" "0"

: > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 idle session: wrap succeeds" "$rc" "0"
check "80 idle session: WRAPPED written" "$(grep -c '^- .*WRAPPED' "$doc80")" "1"
check "80 idle session: lock released" "$(lock80)" "free"

# the chief's own waiter (a real chief-wait.sh process and its sleep child) is
# exempt, and the wrap stops it
mk80 waiter
printf '#!/usr/bin/env bash\nsleep 300\n' > "$w80/chief-wait.sh"
bash "$w80/chief-wait.sh" & waiter80=$!
sleep 0.3
child80="$(pgrep -P "$waiter80" | head -n 1)"
printf 'pid=%s ppid=1 etime=00:05 cmd=bash %s/chief-wait.sh /x/inbox\npid=%s ppid=%s etime=00:05 cmd=sleep 300\n' "$waiter80" "$w80" "$child80" "$waiter80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 chief-wait waiter: wrap succeeds" "$rc" "0"
check "80 chief-wait waiter: WRAPPED written" "$(grep -c '^- .*WRAPPED' "$doc80")" "1"
check "80 chief-wait waiter: stopped by the wrap" "$(kill -0 "$waiter80" 2>/dev/null && echo alive || echo dead)" "dead"
check "80 chief-wait waiter: its child is stopped too" "$(kill -0 "$child80" 2>/dev/null && echo alive || echo dead)" "dead"
kill "$waiter80" "$child80" 2>/dev/null; wait "$waiter80" 2>/dev/null

# a grandchild of the waiter (waiter -> bash child -> sleep) dies too, not only the direct child
mk80 grandchild
# shellcheck disable=SC2016  # the fixture script body must keep $0 literal
printf '#!/usr/bin/env bash\nbash "$(dirname "$0")/mid.sh" &\nwait\n' > "$w80/chief-wait.sh"
printf '#!/usr/bin/env bash\nsleep 300\ntrue\n' > "$w80/mid.sh"
bash "$w80/chief-wait.sh" & waiter80=$!
sleep 0.5
mid80="$(pgrep -P "$waiter80" | head -n 1)"
grand80="$(pgrep -P "$mid80" | head -n 1)"
check "80 waiter grandchild: fixture pids found" "$([ -n "$mid80" ] && [ -n "$grand80" ] && echo yes || echo no)" "yes"
printf 'pid=%s ppid=1 etime=00:05 cmd=bash %s/chief-wait.sh /x/inbox\npid=%s ppid=%s etime=00:05 cmd=bash %s/mid.sh\npid=%s ppid=%s etime=00:05 cmd=sleep 300\n' "$waiter80" "$w80" "$mid80" "$waiter80" "$w80" "$grand80" "$mid80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 waiter grandchild: wrap succeeds" "$rc" "0"
check "80 waiter grandchild: waiter stopped" "$(kill -0 "$waiter80" 2>/dev/null && echo alive || echo dead)" "dead"
check "80 waiter grandchild: direct child stopped" "$(kill -0 "$mid80" 2>/dev/null && echo alive || echo dead)" "dead"
check "80 waiter grandchild: grandchild stopped" "$(kill -0 "$grand80" 2>/dev/null && echo alive || echo dead)" "dead"
kill "$waiter80" "$mid80" "$grand80" 2>/dev/null; wait "$waiter80" 2>/dev/null

# a descendant that ignores TERM is KILLed, so it never outlives the waiter
mk80 stubborn
printf '#!/usr/bin/env bash\ntrap "" TERM\nsleep 300\ntrue\n' > "$w80/mid.sh"
# shellcheck disable=SC2016  # the fixture script body must keep $0 literal
printf '#!/usr/bin/env bash\nbash "$(dirname "$0")/mid.sh" &\nwait\n' > "$w80/chief-wait.sh"
bash "$w80/chief-wait.sh" & waiter80=$!
sleep 0.5
mid80="$(pgrep -P "$waiter80" | head -n 1)"
grand80="$(pgrep -P "$mid80" | head -n 1)"
check "80 TERM-ignoring descendant: fixture pids found" "$([ -n "$mid80" ] && [ -n "$grand80" ] && echo yes || echo no)" "yes"
printf 'pid=%s ppid=1 etime=00:05 cmd=bash %s/chief-wait.sh /x/inbox\npid=%s ppid=%s etime=00:05 cmd=bash %s/mid.sh\npid=%s ppid=%s etime=00:05 cmd=sleep 300\n' "$waiter80" "$w80" "$mid80" "$waiter80" "$w80" "$grand80" "$mid80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 TERM-ignoring descendant: wrap succeeds" "$rc" "0"
check "80 TERM-ignoring descendant: stopped" "$(kill -0 "$mid80" 2>/dev/null && echo alive || echo dead)" "dead"
kill -KILL "$waiter80" "$mid80" "$grand80" 2>/dev/null; wait "$waiter80" 2>/dev/null

# a descendant whose live argv no longer matches its snapshot row (a reused or exec'd pid)
# is never signalled: the wrap is refused and the waiter is left running
mk80 argvchanged
bash "$w80/chief-wait.sh" & waiter80=$!
sleep 300 & foreign80=$!
sleep 0.3
printf 'pid=%s ppid=1 etime=00:05 cmd=bash %s/chief-wait.sh /x/inbox\npid=%s ppid=%s etime=00:05 cmd=bash %s/other.sh\n' "$waiter80" "$w80" "$foreign80" "$waiter80" "$w80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 changed descendant argv: wrap refused (rc 5)" "$rc" "5"
check "80 changed descendant argv: names the reason" "$(printf '%s\n' "$out" | grep -c 'descendant .* changed since the check')" "1"
check "80 changed descendant argv: descendant left running" "$(kill -0 "$foreign80" 2>/dev/null && echo alive || echo dead)" "alive"
check "80 changed descendant argv: waiter left running" "$(kill -0 "$waiter80" 2>/dev/null && echo alive || echo dead)" "alive"
check "80 changed descendant argv: lock still held" "$(lock80)" "held"
kill "$waiter80" "$foreign80" 2>/dev/null; wait 2>/dev/null

# an empty snapshot cmd would match any live process at that pid: refused the same way
mk80 emptycmd
bash "$w80/chief-wait.sh" & waiter80=$!
sleep 300 & foreign80=$!
sleep 0.3
printf 'pid=%s ppid=1 etime=00:05 cmd=bash %s/chief-wait.sh /x/inbox\npid=%s ppid=%s etime=00:05 cmd=\n' "$waiter80" "$w80" "$foreign80" "$waiter80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 empty descendant cmd: wrap refused (rc 5)" "$rc" "5"
check "80 empty descendant cmd: descendant left running" "$(kill -0 "$foreign80" 2>/dev/null && echo alive || echo dead)" "alive"
check "80 empty descendant cmd: waiter left running" "$(kill -0 "$waiter80" 2>/dev/null && echo alive || echo dead)" "alive"
check "80 empty descendant cmd: lock still held" "$(lock80)" "held"
kill "$waiter80" "$foreign80" 2>/dev/null; wait 2>/dev/null

# the waiter does NOT hide a second, foreign process, and is left running on a refusal
mk80 mixed
bash "$w80/chief-wait.sh" & waiter80=$!
sleep 300 & foreign80=$!
sleep 0.3
printf 'pid=%s ppid=1 etime=00:05 cmd=bash %s/chief-wait.sh /x/inbox\npid=%s ppid=1 etime=00:05 cmd=sleep 300\n' "$waiter80" "$w80" "$foreign80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 waiter plus foreign process: wrap refused (rc 5)" "$rc" "5"
check "80 waiter plus foreign process: waiter left running" "$(kill -0 "$waiter80" 2>/dev/null && echo alive || echo dead)" "alive"
check "80 waiter plus foreign process: WRAPPED not written" "$(grep -c WRAPPED "$doc80")" "0"
kill "$waiter80" "$foreign80" 2>/dev/null; wait 2>/dev/null

# a wrong token changes nothing: the waiter is not stopped for a wrap that is refused
mk80 badtoken
bash "$w80/chief-wait.sh" & waiter80=$!
sleep 0.3
printf 'pid=%s ppid=1 etime=00:05 cmd=bash %s/chief-wait.sh /x/inbox\n' "$waiter80" "$w80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "wrong-token")" || rc=$?
check "80 wrong token: wrap refused" "$([ "$rc" -ne 0 ] && echo refused || echo ran)" "refused"
check "80 wrong token: waiter left running" "$(kill -0 "$waiter80" 2>/dev/null && echo alive || echo dead)" "alive"
check "80 wrong token: WRAPPED not written" "$(grep -c WRAPPED "$doc80")" "0"
kill "$waiter80" 2>/dev/null; wait "$waiter80" 2>/dev/null

# a foreign process that merely names chief-wait.sh is not the waiter: refused, never TERMed
mk80 lookalike
sleep 300 & foreign80=$!
sleep 0.3
printf 'pid=%s ppid=1 etime=00:05 cmd=tail -f %s/chief-wait.sh.log\n' "$foreign80" "$w80" > "$w80/rows"
rc=0; out="$(wrap80 "$doc80" "$tok80")" || rc=$?
check "80 lookalike argv: wrap refused (rc 5)" "$rc" "5"
check "80 lookalike argv: process left running" "$(kill -0 "$foreign80" 2>/dev/null && echo alive || echo dead)" "alive"
kill "$foreign80" 2>/dev/null; wait "$foreign80" 2>/dev/null
HANDOVER_DIR="$root" bash "$QL" release "$doc80" "$tok80" >/dev/null 2>&1

# --- 81. next refuses a HANDOFF that drops the predecessor's decisions line --
# The outgoing chief (letter B) succeeded A. `next` compares B's `decisions:`
# Live-state line with A's and refuses a missing, placeholder or shorter one
# unless B's Results carry a `DECISIONS-DROP: <reason>` bullet.
# mk81 <bucket> <pred-decisions|-> <out-decisions|-> [extra-bullet]; "-" = no line.
mk81() {
    local d="$root/tester/$1" pd="$2" od="$3" extra="${4:-}"
    mkdir -p "$d"
    {
        printf '# A — CHIEF — successor to none (fill signal 70 %%)\n\n## Live state\n'
        [ "$pd" = "-" ] || printf 'decisions: %s\n' "$pd"
    } > "$d/DEMO-nextleg-${today}A-chief.md"
    {
        printf '# B — CHIEF — successor to DEMO-nextleg-%sA-chief.md (fill signal 70 %%)\n\n## Live state\n' "$today"
        [ "$od" = "-" ] || printf 'decisions: %s\n' "$od"
        printf '\n## Current direction\n\nIn work: the fixture.\n\n## Results\n'
        [ -z "$extra" ] || printf '%s\n' "$extra"
    } > "$d/DEMO-nextleg-${today}B-chief.md"
}
run81() { rc81=0; out81="$(chief next --bucket "$1" --doc "$root/tester/$1/DEMO-nextleg-${today}B-chief.md" 2>&1)" || rc81=$?; }
mk81 dec81a "rename ruling 00:05; keep N2" "rename ruling 00:05; keep N2"; run81 dec81a
check "81 equal decisions line passes" "$rc81" "0"
mk81 dec81b "rename ruling 00:05" "rename ruling 00:05; keep N2"; run81 dec81b
check "81 longer decisions line passes" "$rc81" "0"
mk81 dec81c "rename ruling 00:05; keep N2" "keep N2"; run81 dec81c
check "81 shorter decisions line refuses" "$rc81" "1"
check "81 refusal quotes the predecessor's line" "$(printf '%s\n' "$out81" | grep -cF 'rename ruling 00:05; keep N2')" "1"
check "81 refusal writes no HANDOFF" "$([ -f "$root/tester/dec81c/DEMO-nextleg-${today}B-chief-HANDOFF.md" ] && echo yes || echo no)" "no"
mk81 dec81d "rename ruling 00:05; keep N2" "keep N2" "- 10:00 FINDING — DECISIONS-DROP: rename ruling superseded by the 10:00 ruling"; run81 dec81d
check "81 shorter line plus DECISIONS-DROP bullet passes" "$rc81" "0"
mk81 dec81d2 "rename ruling 00:05; keep N2" "keep N2"; printf -- '- DECISIONS-DROP: not in Results\n' >> "$root/tester/dec81d2/DEMO-nextleg-${today}B-chief.md"
sed 's/^## Results$/## Other/' "$root/tester/dec81d2/DEMO-nextleg-${today}B-chief.md" > "$root/tester/dec81d2.n" && mv "$root/tester/dec81d2.n" "$root/tester/dec81d2/DEMO-nextleg-${today}B-chief.md" || { echo "FAIL: 81 fixture rewrite dec81d2"; exit 1; }; run81 dec81d2
check "81 DECISIONS-DROP bullet outside Results does not exempt" "$rc81" "1"
mk81 dec81d3 "rename ruling 00:05; keep N2" "keep N2" "- 10:00 FINDING — DECISIONS-DROP: <reason>"; run81 dec81d3
check "81 DECISIONS-DROP with a placeholder reason does not exempt" "$rc81" "1"
mk81 dec81e "rename ruling 00:05" "-"; run81 dec81e
check "81 missing line when predecessor had one refuses" "$rc81" "1"
mk81 dec81f "rename ruling 00:05" "none"; run81 dec81f
check "81 placeholder none refuses" "$rc81" "1"
mk81 dec81g "rename ruling 00:05" "<fill in>"; run81 dec81g
check "81 angle-bracket placeholder refuses" "$rc81" "1"
mk81 dec81h "none" "-"; run81 dec81h
check "81 predecessor with placeholder decisions passes" "$rc81" "0"
mk81 dec81i "-" "-"; run81 dec81i
check "81 predecessor without a decisions line passes" "$rc81" "0"
mk81 dec81j "rename ruling 00:05" "-"; sed '1s/successor to .*/successor to none (fill signal 70 %)/' "$root/tester/dec81j/DEMO-nextleg-${today}B-chief.md" > "$root/tester/dec81j.n" && mv "$root/tester/dec81j.n" "$root/tester/dec81j/DEMO-nextleg-${today}B-chief.md" || { echo "FAIL: 81 fixture rewrite dec81j"; exit 1; }; run81 dec81j
check "81 doc with no predecessor passes" "$rc81" "0"
mk81 dec81k "rename ruling 00:05" "-"; rm "$root/tester/dec81k/DEMO-nextleg-${today}A-chief.md"; run81 dec81k
check "81 predecessor doc absent passes" "$rc81" "0"

# --- 82: the rendered HANDOFF stays under the ~1.5k-token budget:
# a large open-PR set, many workers and a full Results tail become pointers; the
# Live state (rulings, tokens) is seeded into the successor doc whole.
out82="$(chief new --bucket cap82)"
token82="$(token_of "$out82")"
doc82A="$root/tester/cap82/DEMO-nextleg-${today}A-chief.md"
handoff82A="$root/tester/cap82/DEMO-nextleg-${today}A-chief-HANDOFF.md"
# shellcheck disable=SC2016  # the loop is expanded by the generated stub
printf '#!/usr/bin/env bash\nfor i in $(seq 1 300); do echo "#$i [DEMO-$i] a fixture pull request title long enough to bulk (feat/branch-$i)"; done\n' > "$tmp/facts-prs82.sh"
legs82=""
for i in $(seq 1 30); do
    printf '%s\n' '# worker' '## Results' "- 10:00 LIVE — $(printf 'x%.0s' $(seq 1 180))" > "$root/tester/cap82/DEMO-leg82-N$i.md"
    legs82="$legs82${legs82:+,}{\"label\":\"N$i\",\"doc\":\"$root/tester/cap82/DEMO-leg82-N$i.md\"}"
done
printf '{"schema":1,"legs":[%s]}\n' "$legs82" > "$root/tester/cap82/DEMO-nextleg-${today}A-chief.fleet.json"
for i in $(seq 1 20); do printf '%s\n' "- 11:$i LIVE — $(printf 'y%.0s' $(seq 1 200))" >> "$doc82A"; done
go82="last GO: \`82:abc\` KEEP-82-GO$(printf ', prior 8:abcdef12%.0s' $(seq 1 150))"
awk -v go="$go82" '/^last GO:/ { print go; next } /^queue:/ { print "queue: KEEP-82-MARKER"; next } /^decisions:/ { print "decisions: KEEP-82-DEC"; print "priority: KEEP-82-PRI"; next } { print }' "$doc82A" > "$doc82A.new" && mv "$doc82A.new" "$doc82A"
HANDOFF_FACTS_PRS="$tmp/facts-prs82.sh" chief next --bucket cap82dst --doc "$doc82A" >/dev/null 2>&1
doc82B="$root/tester/cap82dst/DEMO-nextleg-${today}B-chief.md"
check "82 over budget: every worker label stays exactly once (the set N1 to N30, no duplicate)" "$(grep -oE '^- N[0-9]+: ' "$handoff82A" | sed 's/^- //; s/: $//' | sort)" "$(printf 'N%s\n' $(seq 1 30) | sort)"
check "82 over budget: every open-PR number stays exactly once (the set 1 to 300, no duplicate)" "$(grep -oE '^#[0-9]+ ' "$handoff82A" | tr -d '# ' | sort)" "$(seq 1 300 | sort)"
check "82 over budget: the open-PR list is no pointer" "$(grep -c 'over the HANDOFF size budget — run: gh pr list' "$handoff82A")" "0"
check "82 over budget: the shift summary becomes a pointer" "$(grep -c 'over the HANDOFF size budget — read the tail of' "$handoff82A")" "1"
check "82 the Live state content survives the fallback" "$(grep -c "^queue: KEEP-82-MARKER" "$doc82B")" "1"
check "82 the decisions line survives the fallback" "$(grep -c '^decisions: KEEP-82-DEC' "$doc82B")" "1"
check "82 the priority line survives the fallback" "$(grep -c '^priority: KEEP-82-PRI' "$doc82B")" "1"
check "82 over budget: last GO becomes a pointer to the successor's Live state" "$(grep -c "^\*\*Last GO:\*\* over the HANDOFF size budget — read \`last GO:\` in the Live state of \`[^\`]*DEMO-nextleg-${today}B-chief.md\`$" "$handoff82A")" "1"
# shellcheck disable=SC2016  # literal fixture text
check "82 the last GO survives the fallback, without the prior-GO chain" "$(grep -c '^last GO: `82:abc` KEEP-82-GO$' "$doc82B")" "1"
check "82 the prior-GO chain is kept verbatim in the history file" "$(grep -cF "$go82" "$root/tester/cap82dst/specs/history/chief-live-state-DEMO-nextleg-${today}A-chief.md")" "1"
check "82 the rulings section stays" "$(grep -c '^## Rulings and judgement notes' "$handoff82A")" "1"
check "82 the rows kept over budget say so in the over-budget note" "$(grep -c '^> HANDOFF over budget' "$handoff82A")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc82A" "$token82" >/dev/null 2>&1

# --- 83: still over budget after the pointer pass: a stderr warning with the
# byte count and a one-line note in the HANDOFF; the rulings are not trimmed.
out83="$(chief new --bucket cap83)"
token83="$(token_of "$out83")"
doc83A="$root/tester/cap83/DEMO-nextleg-${today}A-chief.md"
handoff83A="$root/tester/cap83/DEMO-nextleg-${today}A-chief-HANDOFF.md"
HANDOFF_BUDGET_BYTES=1000 chief next --bucket cap83dst --doc "$doc83A" >/dev/null 2>"$tmp/err83"
check "83 stderr warns with the byte count" "$(grep -cE 'warning: HANDOFF over budget: [0-9]+ bytes \(limit 1000\)' "$tmp/err83")" "1"
check "83 the HANDOFF carries the over-budget note" "$(grep -cE '^> HANDOFF over budget: [0-9]+ bytes \(limit 1000\); wrapped-PR list [0-9]+ bytes' "$handoff83A")" "1"
check "83 the rulings section stays" "$(grep -c '^## Rulings and judgement notes' "$handoff83A")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc83A" "$token83" >/dev/null 2>&1

# --- orph8501: `next` refuses (exit 8, naming the PR, no HANDOFF) while an open PR maps to
# no live worker record and no queue: hold; naming the PR on the queue: line lets it through.
outo="$(chief new --bucket orph8501)"
tokeno="$(token_of "$outo")"
doco="$root/tester/orph8501/DEMO-nextleg-${today}A-chief.md"
printf '[{"number":4325,"headRefName":"fix/demo-88-orphan"}]\n' > "$tmp/orphan-prs-one.json"
rco=0
ORPHAN_PR_CHECK_PRS="$tmp/orphan-prs-one.json" chief next --bucket orph8501dst --doc "$doco" >"$tmp/outo" 2>&1 || rco=$?
check "orph8501 an unmapped open PR refuses next (exit 8)" "8" "$rco"
check "orph8501 the refusal names the PR" "1" "$(grep -cF 'UNMAPPED 4325 fix/demo-88-orphan' "$tmp/outo")"
check "orph8501 the refusal writes no HANDOFF" "no" "$([ -f "$root/tester/orph8501/DEMO-nextleg-${today}A-chief-HANDOFF.md" ] && echo yes || echo no)"
sed 's/^queue:.*/queue: 4325 88 relaunch after 4951 merges | 4660 HELD until 9032/' "$doco" > "$doco.new" && mv "$doco.new" "$doco" || { echo "FAIL: 9599 fixture rewrite"; exit 1; }
rco=0
ORPHAN_PR_CHECK_PRS="$tmp/orphan-prs-one.json" chief next --bucket orph8501dst --doc "$doco" >"$tmp/outo9599" 2>&1 || rco=$?
check "9599 a PR named in a queue: segment with no hold refuses next (exit 8)" "8" "$rco"
check "9599 the narrative refusal names the PR" "1" "$(grep -cF 'UNMAPPED 4325 fix/demo-88-orphan' "$tmp/outo9599")"
sed 's/^queue:.*/queue: #4325 (held for the adapter merge)/' "$doco" > "$doco.new" && mv "$doco.new" "$doco" || { echo "FAIL: orph8501 fixture rewrite"; exit 1; }
rco=0
ORPHAN_PR_CHECK_PRS="$tmp/orphan-prs-one.json" chief next --bucket orph8501dst --doc "$doco" >"$tmp/outo10716" 2>&1 || rco=$?
check "10716 a HELD entry with no trigger refuses next (exit 8)" "8" "$rco"
sed 's|^queue:.*|queue: #4325 HELD for the adapter merge wake=pr:4951 resume=/h/r.md \| #4400 HELD wake=pr:4951 resume=/h/s.md \| 4951 merging|' "$doco" > "$doco.new" && mv "$doco.new" "$doco" || { echo "FAIL: orph8501 fixture rewrite"; exit 1; }
rco=0
ORPHAN_PR_CHECK_PRS="$tmp/orphan-prs-one.json" chief next --bucket orph8501dst --doc "$doco" >/dev/null 2>&1 || rco=$?
check "orph8501 a PR held on the queue: line passes" "0" "$rco"
check "10716 next drops the HELD entry of a merged or closed PR and keeps the open one's" \
    "#4325 HELD for the adapter merge wake=pr:4951 resume=/h/r.md | 4951 merging" \
    "$(sed -n 's/^queue: //p' "$root/tester/orph8501dst/DEMO-nextleg-${today}B-chief.md")"
HANDOVER_DIR="$root" bash "$QL" release "$doco" "$tokeno" >/dev/null 2>&1
# an unreadable PR list is neither an orphan nor a refusal
outu="$(chief new --bucket orph8501u)"
tokenu="$(token_of "$outu")"
docu="$root/tester/orph8501u/DEMO-nextleg-${today}A-chief.md"
rcu=0
ORPHAN_PR_CHECK_PRS="$tmp/no-such-orphan-prs.json" chief next --bucket orph8501udst --doc "$docu" >"$tmp/outu" 2>&1 || rcu=$?
check "orph8501 an unreadable PR list does not refuse next" "0" "$rcu"
check "orph8501 an unreadable PR list says the handover was not gated" "1" "$(grep -cF 'orphan-pr check unavailable (rc=3): handover not gated' "$tmp/outu")"
check "orph8501 the check's own stderr is kept" "1" "$(grep -cF 'orphan-pr-check: unavailable (the open-PR list could not be read)' "$tmp/outu")"
check "orph8501 the HANDOFF carries the not-gated line" "1" "$(grep -cF 'orphan-pr check unavailable (rc=3)' "$root/tester/orph8501u/DEMO-nextleg-${today}A-chief-HANDOFF.md")"
HANDOVER_DIR="$root" bash "$QL" release "$docu" "$tokenu" >/dev/null 2>&1

# --- 84: a repo with no origin remote must not abort `next` mid-render: the
# pointer falls back to a placeholder and the wrapped-PR section is still written.
out84="$(chief new --bucket cap84)"
token84="$(token_of "$out84")"
doc84A="$root/tester/cap84/DEMO-nextleg-${today}A-chief.md"
handoff84A="$root/tester/cap84/DEMO-nextleg-${today}A-chief-HANDOFF.md"
origin84="$(git -C "$fixture_repo" remote get-url origin)"
git -C "$fixture_repo" remote remove origin
rc84=0
HANDOFF_BUDGET_BYTES=1000 chief next --bucket cap84dst --doc "$doc84A" >/dev/null 2>&1 || rc84=$?
git -C "$fixture_repo" remote add origin "$origin84"
check "84 next with no origin exits 0" "$rc84" "0"
check "84 the open-PR rows need no repo pointer" "$(grep -cF 'gh pr list -R' "$handoff84A")" "0"
check "84 the wrapped-PR section is still written" "$(grep -c '^## Wrapped with open PR' "$handoff84A")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc84A" "$token84" >/dev/null 2>&1

# --- 85: the wrapped-PR list counts toward the budget decision. Two identical
# fixtures (same-length bucket names); the second runs with a budget one byte
# under the first's final size, so only the wrapped bytes tip it over.
mk85() { # <bucket>
    local b="$1" d="$root/tester/$1"
    chief new --bucket "$b" >"$tmp/out85-$b"
    printf '%s\n' '# worker' '## Results' '- 10:00 READY 5 aaaa GREEN' '- 10:05 WRAPPED — done' > "$d/DEMO-85-N1.md"
    printf '{"schema":1,"legs":[{"label":"N1","doc":"%s"}]}\n' "$d/DEMO-85-N1.md" > "$d/DEMO-nextleg-${today}A-chief.fleet.json"
}
mk85 cap85x
mk85 cap85y
chief next --bucket cap85xdst --doc "$root/tester/cap85x/DEMO-nextleg-${today}A-chief.md" >/dev/null 2>&1
size85="$(wc -c < "$root/tester/cap85x/DEMO-nextleg-${today}A-chief-HANDOFF.md")"
HANDOFF_BUDGET_BYTES=$((size85 - 1)) chief next --bucket cap85ydst --doc "$root/tester/cap85y/DEMO-nextleg-${today}A-chief.md" >/dev/null 2>&1
handoff85y="$root/tester/cap85y/DEMO-nextleg-${today}A-chief-HANDOFF.md"
check "85 under budget: the first fixture keeps its shift summary inline" "$(grep -c 'over the HANDOFF size budget — read the tail of' "$root/tester/cap85x/DEMO-nextleg-${today}A-chief-HANDOFF.md")" "0"
check "85 the wrapped-PR bytes tip the second fixture into the pointer pass" "$(grep -c 'over the HANDOFF size budget — read the tail of' "$handoff85y")" "1"
check "85 the wrapped-PR entry is still listed" "$(grep -c '^- PR #5 (N1)' "$handoff85y")" "1"

# --- 86. next carries every shift-spanning Live-state line into the successor --
# `priority:`, `decisions:`, `epics:`, `versions:` and `tracker-plan:` reach the
# successor doc verbatim, not only the HANDOFF; workers/queue/last GO/acked stay
# per-shift. Then the guard: an outgoing doc that lost its predecessor's
# `priority:` line is refused like a lost `decisions:` line.
out86="$(chief new --bucket carrysrc)"
doc86A="$root/tester/carrysrc/DEMO-nextleg-${today}A-chief.md"
doc86B="$root/tester/carrydst/DEMO-nextleg-${today}B-chief.md"
pri86='priority: 6127 | 6137(K1) 6143(K7) | 6123 6125'
dec86='decisions: OPERATOR 10-17 (BINDING): free slots fill only from the priority pool'
epi86='epics: HIMMEL-6169=12'
ver86='versions: v1.1.3'
tpl86='tracker-plan: /fixture/plan'
rel86='release: v1.1.3-4'
rm86='rm: HIMMEL-rm-fixture /fixture/rm/doc.md epoch=2'
awk -v p="$pri86" -v d="$dec86" -v e="$epi86" -v v="$ver86" -v t="$tpl86" -v r="$rel86" -v m="$rm86" '
    /^epics: none$/ { print e; next }
    /^decisions: none$/ { print d; print p; print v; print t; print r; print m; next }
    { print }' "$doc86A" > "$doc86A.new" && mv "$doc86A.new" "$doc86A"
rc86=0
chief next --bucket carrydst --doc "$doc86A" >/dev/null 2>&1 || rc86=$?
check "86 next succeeds against a doc carrying priority/decisions/epics" "$rc86" "0"
for line86 in "$pri86" "$dec86" "$epi86" "$ver86" "$tpl86" "$rel86" "$rm86"; do
    check "86 successor doc carries '${line86%%:*}:' verbatim" \
        "$(grep -Fxc "$line86" "$doc86B" 2>/dev/null)" "1"
done
check "86 successor doc has no placeholder decisions: none" \
    "$(grep -Fxc 'decisions: none' "$doc86B" 2>/dev/null)" "0"
check "86 successor doc has no unrendered {{...}} slot" \
    "$(grep -c '{{[A-Z_]*}}' "$doc86B" 2>/dev/null)" "0"
# Guard: A had priority:, outgoing B dropped it.
mkdir -p "$root/tester/pri86"
printf '# A — CHIEF — successor to none (fill signal 70 %%)\n\n## Live state\n%s\n' "$pri86" \
    > "$root/tester/pri86/DEMO-nextleg-${today}A-chief.md"
printf '# B — CHIEF — successor to DEMO-nextleg-%sA-chief.md (fill signal 70 %%)\n\n## Live state\nepics: none\n\n## Current direction\n\nIn work: the fixture.\n\n## Results\n' "$today" \
    > "$root/tester/pri86/DEMO-nextleg-${today}B-chief.md"
rc86=0; out86="$(chief next --bucket pri86 --doc "$root/tester/pri86/DEMO-nextleg-${today}B-chief.md" 2>&1)" || rc86=$?
check "86 outgoing doc that lost the predecessor's priority: line refuses" "$rc86" "1"
check "86 refusal quotes the predecessor's priority line" \
    "$(printf '%s\n' "$out86" | grep -cF '6137(K1) 6143(K7)')" "1"
# A prune that closed every key leaves `priority: none`; a PRIORITY-PRUNE bullet accepts it.
printf '# B — CHIEF — successor to DEMO-nextleg-%sA-chief.md (fill signal 70 %%)\n\n## Live state\npriority: none\n\n## Current direction\n\nIn work: the fixture.\n\n## Results\n- 10:00 LIVE — PRIORITY-PRUNE: dropped 6127 6137 6143 6123 6125, all Done (operator OK)\n' "$today" \
    > "$root/tester/pri86/DEMO-nextleg-${today}B-chief.md"
rc86=0; chief next --bucket pri86 --doc "$root/tester/pri86/DEMO-nextleg-${today}B-chief.md" >/dev/null 2>&1 || rc86=$?
check "86 a PRIORITY-PRUNE bullet accepts an emptied priority: line" "$rc86" "0"

# --- 86b. next carries the predecessor's residual-must rulings -----------------
# next-dispatchable.sh admits a depth-1 residual only while --doc holds its
# `residual-must <KEY>` line, bare or as an append-results bullet; the successor
# doc starts without the predecessor's Results, so the lines are copied across,
# once each, without the bullet's `- HH:MM` prefix.
chief new --bucket rmsrc >/dev/null
doc86bA="$root/tester/rmsrc/DEMO-nextleg-${today}A-chief.md"
doc86bB="$root/tester/rmdst/DEMO-nextleg-${today}B-chief.md"
printf '%s\n' '- 07:12 residual-must HIMMEL-302 (security)' 'residual-must HIMMEL-303 (data loss)' \
    '- 07:40 residual-must HIMMEL-302 (security)' '- 08:01 LIVE — said residual-must HIMMEL-304 in prose' \
    'docs name a residual-must <KEY> line' >> "$doc86bA"
rc86b=0
chief next --bucket rmdst --doc "$doc86bA" >/dev/null 2>&1 || rc86b=$?
check "86b next succeeds against a doc carrying residual-must lines" "$rc86b" "0"
check "86b the timestamped residual-must bullet reaches the successor as a bare line" \
    "$(grep -Fxc 'residual-must HIMMEL-302 (security)' "$doc86bB" 2>/dev/null)" "1"
check "86b the bare residual-must line reaches the successor" \
    "$(grep -Fxc 'residual-must HIMMEL-303 (data loss)' "$doc86bB" 2>/dev/null)" "1"
check "86b a prose mention of residual-must is not carried" \
    "$(grep -c "$KP-304" "$doc86bB" 2>/dev/null)" "0"
check "86b the successor lines are read by next-dispatchable's regex" \
    "$(grep -cE '^[[:space:]]*([-*][[:space:]]+)?([0-9]{1,2}:[0-9]{2}[[:space:]]+)?residual-must[[:space:]]+(HIMMEL-)?[0-9]{3,5}\b' "$doc86bB" 2>/dev/null)" "2"

# --- 87. a shorter decisions: line that points at a bucket decisions file ----
# It passes only when the file exists and every numbered "(N) " entry of the
# predecessor's line (and of any decisions file that line names) is found
# verbatim in the outgoing line or the file(s) it names; else DECISIONS-DROP.
# The entries are copied from a live chief's decisions: line.
p87='OPERATOR 10-17 afternoon (BINDING, carry verbatim to every successor): (3) Residuals 6102-6108, 6110 deferred (out of v1.1.3). Windows/WSL support work is NEVER dispatched. (4) qmd fork: version with tags + main (bump main too, tag releases). (6) Use more fleet + Claude API + claudex budget; WORKER_SESSION_EFFORT high on claudex workers.'
e87_3='(3) Residuals 6102-6108, 6110 deferred (out of v1.1.3). Windows/WSL support work is NEVER dispatched.'
e87_4='(4) qmd fork: version with tags + main (bump main too, tag releases).'
e87_5='(6) Use more fleet + Claude API + claudex budget; WORKER_SESSION_EFFORT high on claudex workers.'
f87='specs/decisions/chief-decisions-2026-10-20.md'
o87="$f87 holds #3-#4; active: $e87_5"
# mk87 <bucket> <file body|-> [pred-line]; "-" = no decisions file.
mk87() {
    mk81 "$1" "${3:-$p87}" "$o87"
    [ "$2" = "-" ] || { mkdir -p "$root/tester/$1/specs/decisions"; printf '%s\n' "$2" > "$root/tester/$1/$f87"; }
}
mk87 dec87a "$(printf '%s\n%s' "$e87_3" "$e87_4")"; run81 dec87a
check "87 pointer line whose file holds the moved entries verbatim passes" "$rc81" "0"
mk87 dec87b -; run81 dec87b
check "87 pointer line whose file is missing refuses" "$rc81" "1"
mk87 dec87c "$e87_3"; run81 dec87c
check "87 pointer line whose file lacks an entry refuses" "$rc81" "1"
check "87 refusal names the entry not found verbatim" "$(printf '%s\n' "$out81" | grep -cF 'not found verbatim: (4) qmd fork')" "1"
mk87 dec87d "$(printf '%s\n%s' "$e87_3" "${e87_4/tag releases/tag release}")"; run81 dec87d
check "87 pointer line whose file reworded an entry refuses" "$rc81" "1"
mk81 dec87e "$p87" "$e87_3 $e87_4 $e87_5"; run81 dec87e
check "87 shorter line with every entry but no decisions file refuses" "$rc81" "1"
mk87 dec87f "$(printf '%s\n%s' "$e87_3" "$e87_4")" "specs/decisions/chief-decisions-2026-10-19.md holds #1; active: $e87_3 $e87_4 $e87_5"
mkdir -p "$root/tester/dec87f/specs/decisions"; printf '%s\n' '(1) TOP of v1.1.3 = the audit items as tickets.' > "$root/tester/dec87f/specs/decisions/chief-decisions-2026-10-19.md"
run81 dec87f
check "87 pointer line dropping its predecessor's decisions file entries refuses" "$rc81" "1"
mk87 dec87g "$(printf '%s\n%s\n%s' '(1) TOP of v1.1.3 = the audit items as tickets.' "$e87_3" "$e87_4")" "specs/decisions/chief-decisions-2026-10-19.md holds #1; active: $e87_3 $e87_4 $e87_5"
printf '%s\n' '(1) TOP of v1.1.3 = the audit items as tickets.' > "$root/tester/dec87g/specs/decisions/chief-decisions-2026-10-19.md"
run81 dec87g
check "87 pointer line carrying its predecessor's file entries forward passes" "$rc81" "0"
mk87 dec87h "$(printf '%s\n%s\n%s' '(1) TOP of v1.1.3 = the audit items as tickets.' "$e87_3" "$e87_4")" "specs/decisions/chief-decisions-2026-10-19.md holds #1; active: $e87_3 $e87_4 $e87_5"
printf '%s\n%s\n' '# Chief decisions 2026-10-19' '(1) TOP of v1.1.3 = the audit items as tickets.' > "$root/tester/dec87h/specs/decisions/chief-decisions-2026-10-19.md"
run81 dec87h
check "87 a heading in the predecessor's decisions file is not part of an entry" "$rc81" "0"
mk81 dec87i "specs/decisions/chief-decisions-2026-10-19.md holds #1; active: $e87_3 $e87_4 $e87_5" "$e87_3 $e87_4 $e87_5 (7) Fleet cap 50; fill free slots from the FOCUS v1.1.3 To Do pool after draining owner-less In Progress."
mkdir -p "$root/tester/dec87i/specs/decisions"; printf '%s\n' '(1) TOP of v1.1.3 = the audit items as tickets.' > "$root/tester/dec87i/specs/decisions/chief-decisions-2026-10-19.md"
run81 dec87i
check "87 a longer line that drops its predecessor's decisions file refuses" "$rc81" "1"
mk87 dec87j "$(printf '%s\n%s' "$e87_3" "$e87_4 Only on Sundays.")"; run81 dec87j
check "87 pointer line whose file extended an entry refuses" "$rc81" "1"

# --- 87b. next spills an oversize decisions: line to a bucket decisions file ----
# The successor doc carries a one-line pointer instead; the file holds the line
# byte for byte, and the successor's own handover still finds every ruling.
big87='decisions: OPERATOR 10-17 (BINDING, carry verbatim to every successor) —'
for i87 in $(seq 1 60); do big87="$big87 ($i87) ruling $i87 keeps the fleet at its cap and fills free slots from the priority pool."; done
mk81 dec87s "${big87#decisions: }" "${big87#decisions: }"; run81 dec87s
check "87b next with an oversize decisions: line succeeds" "$rc81" "0"
spill87="$(ls "$root/tester/dec87s/specs/decisions/"chief-decisions-*.md 2>/dev/null)"
check "87b the oversize line is spilled to one bucket decisions file" "$(printf '%s\n' "$spill87" | grep -c 'chief-decisions-[0-9-]*\.md$')" "1"
check "87b the spill file holds the line byte for byte" "$(printf '%s\n' "$big87" | cmp - "$spill87" >/dev/null 2>&1 && echo same || echo differs)" "same"
ptr87="$(grep -m 1 '^decisions:' "$root/tester/dec87s/DEMO-nextleg-${today}C-chief.md" 2>/dev/null)"
check "87b the successor doc carries a pointer naming the spill file" "$(printf '%s\n' "$ptr87" | grep -cF "specs/decisions/$(basename "$spill87")")" "1"
check "87b the pointer is one short line" "$([ -n "$ptr87" ] && [ "${#ptr87}" -lt 400 ] && echo short || echo long)" "short"
mk81 dec87t "${big87#decisions: }" "${ptr87#decisions: }"
mkdir -p "$root/tester/dec87t/specs/decisions"; cp "$spill87" "$root/tester/dec87t/specs/decisions/"; run81 dec87t
check "87b the successor's handover keeps every ruling through the pointer" "$rc81" "0"
# An unnumbered oversize line is kept the same way: through the pointer, then with the pointer carried unchanged.
big87u='decisions: OPERATOR 10-17 (BINDING) —'
for i87 in $(seq 1 60); do big87u="$big87u ruling $i87 keeps the fleet at its cap and fills free slots from the priority pool;"; done
mk81 dec87u "${big87u#decisions: }" "${big87u#decisions: }"; run81 dec87u
check "87b next with an unnumbered oversize decisions: line succeeds" "$rc81" "0"
spill87u="$(ls "$root/tester/dec87u/specs/decisions/"chief-decisions-*.md 2>/dev/null)"
ptr87u="$(grep -m 1 '^decisions:' "$root/tester/dec87u/DEMO-nextleg-${today}C-chief.md" 2>/dev/null)"
mk81 dec87v "${big87u#decisions: }" "${ptr87u#decisions: }"
mkdir -p "$root/tester/dec87v/specs/decisions"; cp "$spill87u" "$root/tester/dec87v/specs/decisions/"; run81 dec87v
check "87b an unnumbered spilled line is kept through the pointer" "$rc81" "0"
mk81 dec87w "${ptr87u#decisions: }" "${ptr87u#decisions: }"
mkdir -p "$root/tester/dec87w/specs/decisions"; cp "$spill87u" "$root/tester/dec87w/specs/decisions/"; run81 dec87w
check "87b a pointer carried unchanged keeps an unnumbered spilled line" "$rc81" "0"
# The match is found while far more decisions text still follows it.
mk81 dec87x "${big87u#decisions: }" "${ptr87u#decisions: }"
mkdir -p "$root/tester/dec87x/specs/decisions"; cp "$spill87u" "$root/tester/dec87x/specs/decisions/"
seq 1 40000 | sed 's/^/decisions: filler line /' >> "$root/tester/dec87x/specs/decisions/$(basename "$spill87u")"; run81 dec87x
check "87b a spilled line found before more decisions text is kept" "$rc81" "0"

# --- 88: the pasted launch line binds the chief on the bus, as the armed
# path does: the chief profile's opt-in registers the session as a chief
# (--predecessor on next) and binds the pid claude then runs as, and claude
# gets HIMMEL_BUS_NAME and none of the pasting shell's HIMMEL_BUS_*; opted-out
# calls nothing; a failed register still starts claude, unbound.
b88="$tmp/bus88"; mkdir -p "$b88/bin"
cat > "$b88/bin/claude" <<'STUB'
#!/usr/bin/env bash
printf 'pid=%s bus_name=%s extra=%s\n' "$$" "${HIMMEL_BUS_NAME:-<unset>}" "${HIMMEL_BUS_EXTRA:-<unset>}" >> "$B88_SEEN"
STUB
cat > "$b88/bus" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/calls"
[ -z "${BUS88_HANG:-}" ] || exec sleep 30
[ -z "${BUS88_FAIL:-}" ]
STUB
chmod +x "$b88/bin/claude" "$b88/bus"
print88() { # <in|out> <new|next> <bucket>
  ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR="$tmp/work88" \
      CHIEF_BUS_PROFILES_MJS="$bus79/profiles-$1.mjs" bash "$C" "$2" --bucket "$3" --name bus88-chief ) 2>&1
}
paste88() { # <printed output> [extra env...]
  local line; line="$(printf '%s\n' "$1" | sed -n 's/^launch: //p')"; shift
  rm -f "$b88/calls" "$b88/seen"
  ( cd "$tmp" && env PATH="$b88/bin:$PATH" B88_SEEN="$b88/seen" CHIEF_BUS_CLI="$b88/bus" \
      HIMMEL_BUS_NAME=old-chief HIMMEL_BUS_EXTRA=1 "$@" bash -c "$line" ) >/dev/null 2>&1
}
pid88() { sed -n 's/^pid=\([0-9]*\) .*/\1/p' "$b88/seen" 2>/dev/null; }
s88a="DEMO-nextleg-${today}A-bus88-chief"
out88a="$(print88 in new bus88in)"
paste88 "$out88a"
check "88 opted-in new: the pasted line registers the chief, then binds the pid claude runs as" \
    "$(cat "$b88/calls" 2>/dev/null)" "register $s88a --role console
bind $s88a $(pid88)"
check "88 opted-in new: claude gets HIMMEL_BUS_NAME and no other HIMMEL_BUS_*" \
    "$(sed 's/^pid=[0-9]* //' "$b88/seen" 2>/dev/null)" "bus_name=$s88a extra=<unset>"
s88b="DEMO-nextleg-${today}B-bus88-chief"
out88b="$(print88 in next bus88in)"
paste88 "$out88b"
check "88 opted-in next: register carries --predecessor <outgoing session>" \
    "$(sed -n 1p "$b88/calls" 2>/dev/null)" "register $s88b --role console --predecessor $s88a"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus88in/$s88b.md" "$(token_of "$out88b")" >/dev/null 2>&1
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus88in/$s88a.md" "$(token_of "$out88a")" >/dev/null 2>&1
out88c="$(print88 out new bus88out)"
paste88 "$out88c"
check "88 opted-out: bus never called" "$([ -e "$b88/calls" ] && echo called || echo none)" "none"
check "88 opted-out: claude still starts" "$([ -s "$b88/seen" ] && echo started || echo not-started)" "started"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus88out/$s88a.md" "$(token_of "$out88c")" >/dev/null 2>&1
out88d="$(print88 in new bus88fail)"
paste88 "$out88d" BUS88_FAIL=1
check "88 failed register: no bind, claude starts unbound" \
    "$(cat "$b88/calls" 2>/dev/null)|$(sed 's/^pid=[0-9]* //' "$b88/seen" 2>/dev/null)" "register $s88a --role console|bus_name=<unset> extra=<unset>"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus88fail/$s88a.md" "$(token_of "$out88d")" >/dev/null 2>&1
# a broken profile probe is not an opt-out: the printed line runs claude unbound and chief.sh says so
out88e="$(print88 broken new bus88probe)"
paste88 "$out88e"
check "88 broken profile probe: chief.sh warns the printed line runs unbound" \
    "$(printf '%s\n' "$out88e" | grep -c 'the printed console line runs claude unbound')" "1"
check "88 broken profile probe: bus never called, claude still starts" \
    "$([ -e "$b88/calls" ] && echo called || echo none)|$([ -s "$b88/seen" ] && echo started || echo not-started)" "none|started"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus88probe/$s88a.md" "$(token_of "$out88e")" >/dev/null 2>&1

# --- 89: the pasted line never hangs on the bus: a bus call stuck past
# BUS_EXEC_SECS is killed and claude starts unbound; and a line whose
# chief-bus-exec.sh is gone runs claude directly.
out89a="$(print88 in new bus89hang)"
if [ -n "$_TIMEOUT_BIN" ]; then
    rc89=0
    paste88 "$out89a" BUS88_HANG=1 BUS_EXEC_SECS=1 "$_TIMEOUT_BIN" 20 || rc89=$?
    check "89 stuck bus: the pasted line does not hang" "$rc89" "0"
    check "89 stuck bus: claude starts unbound" \
        "$(sed 's/^pid=[0-9]* //' "$b88/seen" 2>/dev/null)" "bus_name=<unset> extra=<unset>"
else
    echo "ok - SKIPPED: 89 stuck bus: no timeout or gtimeout on this host"
fi
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus89hang/$s88a.md" "$(token_of "$out89a")" >/dev/null 2>&1
out89b="$(print88 in new bus89gone)"
paste88 "$(printf '%s\n' "$out89b" | sed 's/chief-bus-exec\.sh/chief-bus-exec-gone.sh/g')"
check "89 wrapper missing: claude still starts" "$([ -s "$b88/seen" ] && echo started || echo not-started)" "started"
check "89 wrapper missing: bus never called" "$([ -e "$b88/calls" ] && echo called || echo none)" "none"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/bus89gone/$s88a.md" "$(token_of "$out89b")" >/dev/null 2>&1

# --- 90: next pre-computes ACTION ZERO into the successor doc: the probes run
# with the successor's lock left free, the block leads with the verify-only
# instruction, and the DOC digest (the doc's own Live state) is not repeated.
printf '#!/usr/bin/env bash\necho "bank ok 9%%"\necho PROCEED\n' > "$tmp/az-bank.sh"
printf '#!/usr/bin/env bash\necho "OK   C29-child-session: none"\n' > "$tmp/az-doctor.sh"
printf '#!/usr/bin/env bash\necho partial\nexit 3\n' > "$tmp/az-fail.sh"
out90a="$(chief new --bucket az90)"
token90a="$(token_of "$out90a")"
doc90A="$root/tester/az90/DEMO-nextleg-${today}A-chief.md"
doc90B="$root/tester/az90/DEMO-nextleg-${today}B-chief.md"
ACTION_ZERO_SCRIPT="$fixture_repo/scripts/handover/chief-kit/action-zero.sh" ACTION_ZERO_BANK="$tmp/az-bank.sh" ACTION_ZERO_DOCTOR="$tmp/az-doctor.sh" \
    chief next --bucket az90 >/dev/null
block90="$(awk '/^### Pre-computed by chief.sh next/ {s = 1} s && /^## / {exit} s' "$doc90B")"
check "90 next writes the pre-computed block" "$(printf '%s\n' "$block90" | grep -c '^### Pre-computed by chief.sh next at ')" "1"
check "90 the block tells the successor to verify, not re-run" "$(printf '%s\n' "$block90" | grep -c 'verify these results, do not re-run them')" "1"
check "90 the block carries every probe but C29" "$(printf '%s\n' "$block90" | grep -cE '^== (LOCKS|HEAD|BANK|PROCS|LOAD|LOCK)( |$)')" "6"
check "90 the block omits C29 (the successor runs it)" "$(printf '%s\n' "$block90" | grep -c '^== C29')" "0"
check "90 the block names the successor's C29 call" "$(printf '%s\n' "$block90" | grep -c 'himmel-doctor.sh\" --only C29')" "1"
check "90 the block no longer batches the two startup calls" "$(printf '%s\n' "$block90" | grep -c 'same batch as step 8\|one call each')" "0"
check "90 the block runs each startup call as its own call after the parallel reads" \
    "$(printf '%s\n' "$block90" | grep -c 'after the parallel reads.*its own call alone in its turn')" "1"
check "90 the block keeps both calls out of the step 1 and step 8 batch" "$(printf '%s\n' "$block90" | grep -c 'never inside the step 1 or step 8 batch')" "1"
check "90 the block carries the bank result" "$(printf '%s\n' "$block90" | grep -c '^bank ok 9%$')" "1"
check "90 the block reads the successor's lock as free" "$(printf '%s\n' "$block90" | sed -n '/^== LOCK (this document)/,$p' | grep -cx 'free')" "1"
check "90 the block omits the DOC digest" "$(printf '%s\n' "$block90" | grep -c '^== DOC')" "0"
check "90 next leaves the successor's lock free" "$(HANDOVER_DIR="$root" bash "$QL" status "$doc90B" 2>&1 | head -1)" "free"
check "90 the block sits inside ACTION ZERO, before the Live state" \
    "$(awk '/^## ACTION ZERO/ {a = NR} /^### Pre-computed by chief.sh next/ {b = NR} $0 == "## Live state" {c = NR} END {print (a && a < b && b < c) ? "yes" : "no"}' "$doc90B")" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$doc90A" "$token90a" >/dev/null 2>&1
out90c="$(chief new --bucket az90fail)"
token90c="$(token_of "$out90c")"
rc90=0
ACTION_ZERO_SCRIPT="$tmp/az-fail.sh" chief next --bucket az90fail >/dev/null 2>&1 || rc90=$?
check "90 a failing action-zero does not stop next" "$rc90" "0"
check "90 a failing action-zero marks the block unavailable" \
    "$(grep -c '^unavailable (action-zero.sh exited 3): run it yourself$' "$root/tester/az90fail/DEMO-nextleg-${today}B-chief.md")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/az90fail/DEMO-nextleg-${today}A-chief.md" "$token90c" >/dev/null 2>&1
if [ -n "$_TIMEOUT_BIN" ]; then
    printf '#!/usr/bin/env bash\necho partial\nsleep 10\n' > "$tmp/az-hang.sh"
    out90d="$(chief new --bucket az90hang)"
    rc90=0
    ACTION_ZERO_SCRIPT="$tmp/az-hang.sh" ACTION_ZERO_SECS=1 chief next --bucket az90hang >/dev/null 2>&1 || rc90=$?
    check "90 a hung action-zero does not stop next" "$rc90" "0"
    check "90 a hung action-zero is cut at ACTION_ZERO_SECS and marked unavailable" \
        "$(grep -c '^unavailable (action-zero.sh exited 124): run it yourself$' "$root/tester/az90hang/DEMO-nextleg-${today}B-chief.md")" "1"
    HANDOVER_DIR="$root" bash "$QL" release "$root/tester/az90hang/DEMO-nextleg-${today}A-chief.md" "$(token_of "$out90d")" >/dev/null 2>&1
else
    echo "ok - SKIPPED: 90 hung action-zero: no timeout or gtimeout on this host"
fi

# --- 91. next refuses a succession that drops an operator ruling or the direction
# A Results bullet `OPERATOR ... (verbatim): "<quote>"` must have its quote on the
# outgoing `decisions:` line or in a decisions file that line names (exit 6); the
# doc's `## Current direction` block must be real (exit 7). A placeholder left in
# the HANDOFF facts header is reported. The bullet is shaped like a real one from
# the AB chief doc; the header lines are the DF HANDOFF's own.
q91='move the 1.1.4 in progress to todo, as versions that aren'"'"'t released are never not in todo.'
b91="- 23:37 AB 00:5x: DECISION (46) OPERATOR 10-19 AB (verbatim): '$q91' Apply: only the active version holds started."
dir91='Chain order: 0 CI blocker, then 1 audit tickets. In work: N3296. Waits on the operator: the v1.1.3 tag.'
# mk91 <bucket> <decisions line> <Results bullet|-> <direction body|ABSENT>
mk91() {
    local d="$root/tester/$1"
    mkdir -p "$d"
    {
        printf '# B — CHIEF — successor to none (fill signal 70 %%)\n\n## Live state\ndecisions: %s\n\n' "$2"
        [ "$4" = ABSENT ] || printf '## Current direction\n\n%s\n\n' "$4"
        printf '## Results\n'
        [ "$3" = "-" ] || printf '%s\n' "$3"
    } > "$d/DEMO-nextleg-${today}B-chief.md"
}
run91() { rc91=0; out91="$(chief next --bucket "$1" --doc "$root/tester/$1/DEMO-nextleg-${today}B-chief.md" 2>&1)" || rc91=$?; }
mk91 rul91a "(46) other ruling" "$b91" "$dir91"; run91 rul91a
check "91 a verbatim OPERATOR quote missing from decisions: refuses (exit 6)" "$rc91" "6"
check "91 refusal names the missing ruling" "$(printf '%s\n' "$out91" | grep -cF "$q91")" "1"
check "91 refusal writes no HANDOFF" "$([ -f "$root/tester/rul91a/DEMO-nextleg-${today}B-chief-HANDOFF.md" ] && echo yes || echo no)" "no"
mk91 rul91b "(46) $q91" "$b91" "$dir91"; run91 rul91b
check "91 the quote on the decisions: line passes" "$rc91" "0"
mk91 rul91c "specs/decisions/chief-decisions-2026-10-19.md holds #46" "$b91" "$dir91"
mkdir -p "$root/tester/rul91c/specs/decisions"; printf '(46) %s\n' "$q91" > "$root/tester/rul91c/specs/decisions/chief-decisions-2026-10-19.md"; run91 rul91c
check "91 the quote in a named decisions file passes" "$rc91" "0"
mk91 rul91d "(46) other ruling" "- 10:00 OPERATOR ran the post-3203 steps: himmel-update (no quoted ruling)" "$dir91"; run91 rul91d
check "91 a bullet with no (verbatim) quote is not a ruling" "$rc91" "0"
mk91 dir91a "(46) other ruling" "-" ""; run91 dir91a
check "91 an empty Current direction block refuses (exit 7)" "$rc91" "7"
check "91 refusal names the block" "$(printf '%s\n' "$out91" | grep -cF 'Current direction')" "1"
mk91 dir91b "(46) other ruling" "-" "<chain order; what is in work; what waits on the operator>"; run91 dir91b
check "91 a placeholder Current direction block refuses (exit 7)" "$rc91" "7"
mk91 dir91c "(46) other ruling" "-" ABSENT; run91 dir91c
check "91 a doc with no Current direction block refuses (exit 7)" "$rc91" "7"
mk91 dir91d "(46) other ruling" "-" "$dir91"; printf '[{"name":"0 — CI blocker","steps":[]},{"name":"1 — audit tickets","steps":[]}]\n' > "$root/tester/dir91d/focus-chains.json"; run91 dir91d
h91="$root/tester/dir91d/DEMO-nextleg-${today}B-chief-HANDOFF.md"
check "91 a real block passes" "$rc91" "0"
check "91 the HANDOFF points at the successor doc's direction block, not a second copy" "$(sed -n '/^## Current direction$/,/^## [^C]/p' "$h91" | grep -cF "$dir91")" "0"
check "91 the HANDOFF direction pointer names the successor doc" "$(sed -n '/^## Current direction$/,/^## [^C]/p' "$h91" | grep -cF "carried verbatim in \`DEMO-nextleg-${today}C-chief.md\` ## Current direction")" "1"
check "91 the HANDOFF direction block lists the chain order from focus-chains.json" "$(sed -n '/^## Current direction$/,/^## [^C]/p' "$h91" | grep -cF 'Chain order (focus-chains.json): 0 — CI blocker; 1 — audit tickets')" "1"
check "91 the successor doc carries the direction block" "$(sed -n '/^## Current direction$/,/^## [^C]/p' "$root/tester/dir91d/DEMO-nextleg-${today}C-chief.md" | grep -cF "$dir91")" "1"
check "91 a fresh HANDOFF reports its facts-header placeholders" "$(printf '%s\n' "$out91" | grep -c 'HANDOFF still has template placeholders')" "1"
sl92='OPERATOR 11-05 AB, decision 5 (carry): the reading of the ruling.'
rel92='specs/decisions/chief-direction-2026-11-07-p1.md'
ptr92="Full original text of every ruling below, byte for byte, is in 1 file under the bucket ($rel92). READ ALL OF THEM in your first turn."
comp92() { mkdir -p "$root/tester/$1/specs/decisions"; printf '%s\n\n%s\n' '# Current direction, full text (part 1 of 1), byte for byte, written by chief.sh next' 'OPERATOR 11-05 AB (BINDING, decision 5): the full text of the ruling.' > "$root/tester/$1/$rel92"; }
mk91 cmp92a "(46) other ruling" "-" "$ptr92"$'\n\n'"$sl92"; comp92 cmp92a; run91 cmp92a
check "9502 a shortened direction with its pointer and a readable companion passes" "$rc91" "0"
mk91 cmp92b "(46) other ruling" "-" "$sl92"; run91 cmp92b
check "9502 a shortened direction whose pointer line was deleted refuses (exit 7)" "$rc91" "7"
check "9502 the pointer refusal names the pointer line and says how to repair it" "$(printf '%s\n' "$out91" | grep -c "Full original text.*repair\|repair.*Full original text")" "1"
check "9502 the pointer refusal writes no successor doc" "$([ -f "$root/tester/cmp92b/DEMO-nextleg-${today}C-chief.md" ] && echo yes || echo no)" "no"
mk91 cmp92c "(46) other ruling" "-" "$ptr92"$'\n\n'"$sl92"; comp92 cmp92c; : > "$root/tester/cmp92c/$rel92"; run91 cmp92c
check "9502 a companion emptied in place refuses (exit 7)" "$rc91" "7"
check "9502 the empty-companion refusal names the file" "$(printf '%s\n' "$out91" | grep -cF "$rel92 (empty)")" "2"
mk91 cmp92d "(46) other ruling" "-" "$ptr92"$'\n\n'"$sl92"; comp92 cmp92d; printf '# Current direction, full text (part 1 of 1), byte for byte, written by chief.sh next\n\n' > "$root/tester/cmp92d/$rel92"; run91 cmp92d
check "9502 a companion holding only its header line refuses (exit 7)" "$rc91" "7"
mk91 cmp92e "(46) other ruling" "-" "$ptr92"$'\n\n'"$sl92"; run91 cmp92e
check "9502 a missing companion refuses (exit 7)" "$rc91" "7"
check "9502 the missing-companion refusal prints a repair line naming the file" "$(printf '%s\n' "$out91" | grep -c "repair:.*$rel92")" "1"
mk91 cmp92f "(46) other ruling" "- 10:00 LIVE — DIRECTION-COMPANION-LOST: $rel92 deleted by hand, the readings stay" "$ptr92"$'\n\n'"$sl92"; run91 cmp92f
check "9502 a recorded DIRECTION-COMPANION-LOST bullet lets a missing companion pass" "$rc91" "0"
old92=40000
new92=48000
w92="$(printf 'ruling text %.0s' $(seq 1 48))"
dirn92() { local i=0 sz=0 u; while [ "$sz" -le "$1" ]; do i=$((i + 1)); u="$(printf 'OPERATOR 11-05 AB (BINDING, carry to every successor; decision %d): %s' "$((900 + i))" "$w92")"; printf '%s\n\n' "$u"; sz=$((sz + ${#u} + 2)); done; }
parts92() { find "$root/tester/$1/specs/decisions" -name 'chief-direction-*-p*.md' 2>/dev/null | wc -l | tr -d ' '; }
mk91 big92a "(46) other ruling" "-" "$(dirn92 "$old92")"; run91 big92a
check "9502 bound: a direction just above the old 40,000-byte part bound passes" "$rc91" "0"
check "9502 bound: a direction just above the old 40,000-byte part bound is one companion" "$(parts92 big92a)" "1"
mk91 big92b "(46) other ruling" "-" "$(dirn92 "$new92")"; run91 big92b
check "9502 bound: a direction just above the new 48,000-byte part bound is two companions" "$(parts92 big92b)" "2"
check "9502 bound: no companion is over 48,000 bytes" "$(find "$root/tester/big92b/specs/decisions" -name 'chief-direction-*-p*.md' -size +"$new92"c | wc -l | tr -d ' ')" "0"
xrun92() { rc92x=0; out92x="$(chief next --bucket "$2" --doc "$root/tester/$1/DEMO-nextleg-${today}B-chief.md" 2>&1)" || rc92x=$?; doc92x="$root/tester/$2/DEMO-nextleg-${today}C-chief.md"; }
xptr92() { grep -m 1 '^Full original text' "$doc92x" | grep -o 'specs/decisions/chief-direction-[A-Za-z0-9._-]*\.md'; }
xmiss92() { local n=0 r; for r in $(xptr92); do [ -r "$root/tester/$1/$r" ] || n=$((n + 1)); done; echo "$n"; }
xnamed92() { xptr92 | wc -l | tr -d ' '; }
mk91 xsrc92a "(46) other ruling" "-" "$ptr92"$'\n\n'"$sl92"$'\n\n'"$(dirn92 12100)"; comp92 xsrc92a; xrun92 xsrc92a xdst92a
check "9502 f: a cross-bucket next of an oversize shortened direction exits 0" "$rc92x" "0"
check "9502 f: that next prints no companion read warning" "$(printf '%s\n' "$out92x" | grep -c 'could not read')" "0"
check "9502 f: the successor pointer names a companion" "$([ "$(xnamed92)" -ge 1 ] && echo yes || echo no)" "yes"
check "9502 f: every companion the successor pointer names is readable in the successor bucket" "$(xmiss92 xdst92a)" "0"
mk91 xsrc92b "(46) other ruling" "-" "$ptr92"$'\n\n'"$sl92"; comp92 xsrc92b; xrun92 xsrc92b xdst92b
check "9502 f: a cross-bucket next of a short shortened direction exits 0" "$rc92x" "0"
check "9502 f: the short successor pointer names a companion" "$([ "$(xnamed92)" -ge 1 ] && echo yes || echo no)" "yes"
check "9502 f: every companion a short successor pointer names is readable in the successor bucket" "$(xmiss92 xdst92b)" "0"
mk91 xsrc92c "(46) other ruling" "-" "$ptr92"$'\n\n'"$sl92"; comp92 xsrc92c; comp92 xdst92c; echo different >> "$root/tester/xdst92c/$rel92"; xrun92 xsrc92c xdst92c
check "9502 f: a successor bucket holding a different companion of that name refuses (exit 1)" "$rc92x" "1"
check "9502 f: that refusal writes no successor doc" "$([ -f "$doc92x" ] && echo yes || echo no)" "no"
mk91 hdr91 "(46) other ruling" "-" "$dir91"
cat > "$root/tester/hdr91/DEMO-nextleg-${today}B-chief-HANDOFF.md" <<'HDR'
# DF → DG handoff state

> **This file wins over the DF Results tail**; use that tail
> only where a section here is empty.

**Head:** `e40b42b195b58c7ec4c0c06a676ed29e0115f7cb` on `main` at `/example/himmel`, remote `https://github.com/example/himmel.git`.
**Bank at write:** unavailable — run usage-preflight.sh
**Operator:** `<at the station / away / asleep>`.

## How DG starts

Run ACTION ZERO from `HIMMEL-nextleg-2026-10-22DG-roadmap-chief.md` unchanged; expect at the root sweep
`<the locks the successor should find>`. Kit: `/example/himmel/scripts/handover/chief-kit`.
HDR
run91 hdr91
check "91 an existing HANDOFF with a placeholder Operator line is reported" "$(printf '%s\n' "$out91" | grep -cF '**Operator:** `<at the station')" "1"
# shellcheck disable=SC2016  # the backticks are literal markdown code spans
check "91 an existing HANDOFF with a placeholder root-sweep line is reported" "$(printf '%s\n' "$out91" | grep -cF '`<the locks the successor should find>`')" "1"
mk91 hdr91b "(46) other ruling" "-" "$dir91"
printf '%s\n' '**Operator:** at the station.' > "$root/tester/hdr91b/DEMO-nextleg-${today}B-chief-HANDOFF.md"; run91 hdr91b
check "91 a filled existing HANDOFF is not reported" "$(printf '%s\n' "$out91" | grep -c 'template placeholders')" "0"

# --- 9838: next seeds only the newest queue: segment. Earlier chiefs' segments open with
# ` || (<LL> <time>; ...)` or ` || prior <LL> queue: (...)` (the live shapes; the words are
# synthetic); the older ones go to the dated history file byte for byte.
# mkq <bucket> <queue value>: an outgoing doc whose Live state carries that queue: line.
mkq() {
    mkdir -p "$root/tester/$1"
    printf '# B — CHIEF — successor to none (fill signal 70 %%)\n\n## Live state\nqueue: %s\ndecisions: (46) other ruling\n\n## Current direction\n\n%s\n\n## Results\n' "$2" "$dir91" > "$root/tester/$1/DEMO-nextleg-${today}B-chief.md"
}
q_new='(ZB 08:1xZ; MERGED this shift none) | 5101 alpha bravo HELD until 9001 | 5102 READY charlie'
q_seg() { if [ $(($1 % 2)) -eq 0 ]; then printf ' || (X%s %02d:1xZ; MERGED %d) %d delta echo foxtrot' "$2" "$1" "$((5000 + $1))" "$((5050 + $1))"; else printf ' || prior V%s queue: (V%s %02d:5xZ; READY %d) %d golf hotel' "$2" "$2" "$1" "$((5000 + $1))" "$((5050 + $1))"; fi; }
q_old3="$(q_seg 0 S)$(q_seg 1 X)"
q_old24=""
for _i in $(seq 0 21); do q_old24="$q_old24$(q_seg "$_i" "$(printf '%s' ABCDEFGHIJKLMNOPQRSTUVW | cut -c$((_i + 1)))")"; done
q_old24="$q_old24 || (WH 07:1xZ) 5053 9689 india at ee673e94"
for _q in q3:"$q_old3" q24:"$q_old24"; do
    _b="${_q%%:*}"; _old="${_q#*:}"
    mkq "$_b" "$q_new$_old"; run91 "$_b"
    check "9838 $_b: next over the queue line exits 0" "$rc91" "0"
    _seeded="$(sed -n 's/^queue: //p' "$root/tester/$_b/DEMO-nextleg-${today}C-chief.md")"
    check "9838 $_b: the seeded queue: line is the newest segment and a pointer to the history file" "$_seeded" "$q_new || older segments of this line: specs/decisions/chief-history-$today.md"
    printf '## queue: older segments, trimmed by chief.sh next from DEMO-nextleg-%sB-chief\n\n%s\n\n' "$today" "$_old" > "$tmp/$_b.want-hist"
    check "9838 $_b: the history file holds every older segment byte for byte" "$(cmp -s "$tmp/$_b.want-hist" "$root/tester/$_b/specs/decisions/chief-history-$today.md" && echo same || echo differs)" "same"
    check "9838 $_b: the HANDOFF's held queue is the seeded line, without the older segments" \
        "$(grep -cxF "**Held queue:** queue: $_seeded" "$root/tester/$_b/DEMO-nextleg-${today}B-chief-HANDOFF.md")/$(grep -cF -- "$_old" "$root/tester/$_b/DEMO-nextleg-${today}B-chief-HANDOFF.md")" "1/0"
done
mkq q1 "$q_new"; run91 q1
check "9838 q1: a one-segment queue: line is seeded whole" "$(sed -n 's/^queue: //p' "$root/tester/q1/DEMO-nextleg-${today}C-chief.md")" "$q_new"

# --- 9846: with a rulings ledger, next renders only the rulings in force into the
# successor's Current direction; a ruling the ledger lacks is carried as today, and the
# full text of every ruling stays in the companion files. Synthetic rulings.
dir9846='OPERATOR 11-11 ZA (BINDING, decision 901): alpha, the full text of 901.

OPERATOR 11-11 ZA (BINDING, decision 902): bravo, the full text of 902.

OPERATOR 11-10 YZ (BINDING, decision 904): charlie, the full text of 904.

OPERATOR 11-10 YZ (BINDING, decision 905): delta, the full text of 905, which no ledger row holds.'
rif="$fixture_repo/scripts/handover/chief-kit/rulings-in-force.sh"
for _b in rif9846 noledger9846; do
    mk91 "$_b" "(46) other ruling" "-" "$dir9846"
    mkdir -p "$root/tester/$_b/specs/decisions"
    for _n in 901 902 904; do printf 'OPERATOR words of %s.\n' "$_n" > "$root/tester/$_b/specs/decisions/verbatim-decision-$_n-x.txt"; done
done
old9846="$(python3 -I -c 'import datetime; print(datetime.date.today() - datetime.timedelta(days=10))')"
for _n in 906 907 908; do printf 'OPERATOR words of %s.\n' "$_n" > "$root/tester/rif9846/specs/decisions/verbatim-decision-$_n-x.txt"; done
printf 'HIMMEL-9001\n' > "$root/tester/rif9846/specs/decisions/closed-keys.txt"
bash "$rif" record --bucket "$root/tester/rif9846" --id 906 --status in-force --date "$old9846" --line 'foxtrot older than 7 days, no topic' --path specs/decisions/verbatim-decision-906-x.txt >/dev/null
_k9846=HIMMEL
printf 'OPERATOR words of 907 on %s-9001.\n' "$_k9846" > "$root/tester/rif9846/specs/decisions/verbatim-decision-907-x.txt"
bash "$rif" record --bucket "$root/tester/rif9846" --id 907 --status in-force --date "$today" --line 'golf on closed HIMMEL-9001 only' --path specs/decisions/verbatim-decision-907-x.txt --kind disposition --tickets "${_k9846}-9001" >/dev/null
bash "$rif" record --bucket "$root/tester/rif9846" --id 908 --status in-force --date "$today" --line 'hotel on open HIMMEL-9002' --path specs/decisions/verbatim-decision-908-x.txt >/dev/null
bash "$rif" record --bucket "$root/tester/rif9846" --id 901 --status in-force --date "$today" --line 'alpha in force' --path specs/decisions/verbatim-decision-901-x.txt >/dev/null
bash "$rif" record --bucket "$root/tester/rif9846" --id 902 --status 'superseded-by 903' --date 2026-11-11 --line 'bravo superseded' --path specs/decisions/verbatim-decision-902-x.txt >/dev/null
bash "$rif" record --bucket "$root/tester/rif9846" --id 904 --status "done" --date 2026-11-10 --line 'charlie done' --path specs/decisions/verbatim-decision-904-x.txt >/dev/null
run91 rif9846
d9846="$(sed -n '/^## Current direction$/,/^## [^C]/p' "$root/tester/rif9846/DEMO-nextleg-${today}C-chief.md")"
check "9846 next with a ledger exits 0" "$rc91" "0"
check "9846 the in-force ruling is indexed from the ledger" "$(printf '%s\n' "$d9846" | grep -cxF "901 $today alpha in force (verbatim 901-x)")" "1"
check "10780 a ruling of the last 7 days stays" "$(printf '%s\n' "$d9846" | grep -c '^908 ')" "1"
check "10780 a ruling whose only key is Done leaves the block" "$(printf '%s\n' "$d9846" | grep -c '^907 ')" "0"
check "10780 no Older in force line" "$(printf '%s\n' "$d9846" | grep -c '^Older in force')" "0"
check "10780 an older unfolded ruling is cut, and the head counts it" "$(printf '%s\n' "$d9846" | grep -c '^906 ')/$(printf '%s\n' "$d9846" | grep -c '^Rulings in force (3; left out: 2 done, 1 superseded, 0 dispositions (find --ticket), 1 rules older than 7 days or past the line cap (find);')" "0/1"
check "9846 the superseded and done rulings leave the block" "$(printf '%s\n' "$d9846" | grep -cE 'decision 90[24]|^90[24] ')" "0"
check "9846 a ruling with no ledger row is carried" "$(printf '%s\n' "$d9846" | grep -c '^OPERATOR 11-10 YZ, decision 905: delta')" "1"
c9846=0; for _r in $(printf '%s\n' "$d9846" | grep -m 1 '^Full original text' | grep -o 'specs/decisions/chief-direction-[A-Za-z0-9._-]*\.md'); do c9846=$((c9846 + $(grep -cxF -e 'OPERATOR 11-11 ZA (BINDING, decision 902): bravo, the full text of 902.' -e 'OPERATOR 11-10 YZ (BINDING, decision 904): charlie, the full text of 904.' "$root/tester/rif9846/$_r"))); done
check "9846 the companions keep the full text of the rulings that left, byte for byte" "$c9846" "2"
body9846() { awk '$0 == "## Current direction" { f = 1; next } f && /^## / { exit } f' "$root/tester/$1/DEMO-nextleg-${today}C-chief.md"; }
mk91 rif9846b "(46) other ruling" "-" "$(body9846 rif9846)"
cp -R "$root/tester/rif9846/specs" "$root/tester/rif9846b/"
run91 rif9846b
check "9846 a second next over the successor doc renders the same index paragraph" \
    "$(body9846 rif9846b | sed -n '/^Rulings in force (/,/^$/p')" "$(body9846 rif9846 | sed -n '/^Rulings in force (/,/^$/p')"
mk91 f2x9846 "(46) other ruling" "-" "Full original text of every ruling, byte for byte, is in 0 files under the bucket ().

Rulings in force (1; left out: 0 done, 0 superseded; year 2026 unless a head shows one):
Other verbatim paths:
OPERATOR 11-12 ZQ (BINDING): a raw ruling typed inside the index paragraph.
901 2026-11-11 alpha in force (verbatim 901-x)
777 2026-11-01 a row whose id the ledger lacks (verbatim 777-x)"
mkdir -p "$root/tester/f2x9846/specs/decisions"
printf 'OPERATOR words of 901.\n' > "$root/tester/f2x9846/specs/decisions/verbatim-decision-901-x.txt"
bash "$rif" record --bucket "$root/tester/f2x9846" --id 901 --status in-force --date "$today" --line 'alpha in force' --path specs/decisions/verbatim-decision-901-x.txt >/dev/null
run91 f2x9846
check "11657 8b a raw OPERATOR line inside the index paragraph absorbs no row below it, the unledgered 777 row is kept after the new index, and the ledger still indexes 901" \
    "$(body9846 f2x9846 | grep -c '^OPERATOR 11-12 ZQ.* / 777 ')/$(body9846 f2x9846 | grep -cxF 'Other verbatim paths 777 2026-11-01 a row whose id the ledger lacks (verbatim 777-x)')/$(body9846 f2x9846 | grep -cxF "901 $today alpha in force (verbatim 901-x)")" "0/1/1"
if [ "$HOST_MODES_STICK" -eq 1 ]; then
    mk91 rc2x9846 "(46) other ruling" "-" "$dir9846"
    mkdir -p "$root/tester/rc2x9846/specs/decisions"
    printf 'OPERATOR words of 902.\n' > "$root/tester/rc2x9846/specs/decisions/verbatim-decision-902-x.txt"
    bash "$rif" record --bucket "$root/tester/rc2x9846" --id 902 --status "done" --date 2026-11-11 --line 'bravo done' --path specs/decisions/verbatim-decision-902-x.txt >/dev/null
    chmod 555 "$root/tester/rc2x9846/specs/decisions"
    run91 rc2x9846
    chmod 755 "$root/tester/rc2x9846/specs/decisions"
    check "9846 a failed companion write with a ledger present exits 0" "$rc91" "0"
    check "9846 a failed companion write with a ledger present carries the block whole" \
        "$(sed -n '/^## Current direction$/,/^## [^C]/p' "$root/tester/rc2x9846/DEMO-nextleg-${today}C-chief.md" | grep -cxF -e 'OPERATOR 11-11 ZA (BINDING, decision 901): alpha, the full text of 901.' -e 'OPERATOR 11-11 ZA (BINDING, decision 902): bravo, the full text of 902.' -e 'OPERATOR 11-10 YZ (BINDING, decision 904): charlie, the full text of 904.' -e 'OPERATOR 11-10 YZ (BINDING, decision 905): delta, the full text of 905, which no ledger row holds.')/$(grep -c '^Rulings in force (' "$root/tester/rc2x9846/DEMO-nextleg-${today}C-chief.md")" "4/0"
else
    echo "ok - SKIPPED: 9846 failed companion write: chmod does not stick on this host"
fi
mk91 cite9846 "(46) other ruling" "-" "OPERATOR 11-11 ZB (BINDING): replaces decision 901 with the golf rule.

$dir9846"
mkdir -p "$root/tester/cite9846/specs/decisions"
printf 'OPERATOR words of 901.\n' > "$root/tester/cite9846/specs/decisions/verbatim-decision-901-x.txt"
bash "$rif" record --bucket "$root/tester/cite9846" --id 901 --status "done" --date 2026-11-11 --line 'alpha done' --path specs/decisions/verbatim-decision-901-x.txt >/dev/null
run91 cite9846
d9846c="$(sed -n '/^## Current direction$/,/^## [^C]/p' "$root/tester/cite9846/DEMO-nextleg-${today}C-chief.md")"
check "9846 an unnumbered ruling that only cites a ledgered number is carried" "$(printf '%s\n' "$d9846c" | grep -c '^OPERATOR 11-11 ZB, decision 901: replaces decision 901')" "1"
check "9846 the ruling numbered 901 itself leaves" "$(printf '%s\n' "$d9846c" | grep -c '^OPERATOR 11-11 ZA, decision 901:')" "0"
check "9846 the read-all-companions duty stays with the unnumbered ruling" "$(printf '%s\n' "$d9846c" | grep '^Full original text' | grep -c 'READ ALL OF those files')" "1"
run91 noledger9846
check "9846 with no ledger the block is carried as today" "$(sed -n '/^## Current direction$/,/^## [^C]/p' "$root/tester/noledger9846/DEMO-nextleg-${today}C-chief.md" | grep -cxF -e 'OPERATOR 11-11 ZA (BINDING, decision 902): bravo, the full text of 902.' -e 'OPERATOR 11-10 YZ (BINDING, decision 904): charlie, the full text of 904.')" "2"

mk91 rep8b "(46) other ruling" "-" "$dir9846"
mkdir -p "$root/tester/rep8b/specs/decisions"
printf 'OPERATOR words of 901.\n' > "$root/tester/rep8b/specs/decisions/verbatim-decision-901-x.txt"
printf 'OPERATOR words of 950, filed and never recorded.\n' > "$root/tester/rep8b/specs/decisions/verbatim-decision-950-x.txt"
bash "$rif" record --bucket "$root/tester/rep8b" --id 901 --status in-force --date "$today" --line 'alpha in force' --path specs/decisions/verbatim-decision-901-x.txt >/dev/null
run91 rep8b
doc8b="$root/tester/rep8b/DEMO-nextleg-${today}C-chief.md"
check "11657 8b next on a bucket with an unrecorded fresh decision file exits 0" "$rc91" "0"
check "11657 8b the report paragraph holds the count and the UNRECORDED line" "$(sed -n '/^Rulings record report: /,/^$/p' "$doc8b")" "Rulings record report: 1 problem (the first 10 lines of \`rulings-in-force.sh report --bucket $root/tester/rep8b\`):
UNRECORDED 950 specs/decisions/verbatim-decision-950-x.txt"
check "11657 8b the report paragraph sits just before ## Current direction" "$(awk '/^Rulings record report: /{ f = 1 } f && /^$/ { getline; print; exit }' "$doc8b")" "## Current direction"
check "11657 8b the report is not inside the direction block" "$(body9846 rep8b | grep -c 'Rulings record report')" "0"
mk91 rep8c "(46) other ruling" "-" "$dir9846"
mkdir -p "$root/tester/rep8c/specs/decisions"
for _n in $(seq 961 972); do printf 'OPERATOR words of %s.\n' "$_n" > "$root/tester/rep8c/specs/decisions/verbatim-decision-$_n-x.txt"; done
run91 rep8c
check "11657 8b the report paragraph holds the count and the first 10 problem lines" "$(sed -n '/^Rulings record report: /,/^$/p' "$root/tester/rep8c/DEMO-nextleg-${today}C-chief.md" | sed -n '1s/ (the first.*//p')/$(sed -n '/^Rulings record report: /,/^$/p' "$root/tester/rep8c/DEMO-nextleg-${today}C-chief.md" | grep -c '^UNRECORDED ')" "Rulings record report: 12 problems/10"
mkdir -p "$root/tester/rep8b2"
cp "$doc8b" "$root/tester/rep8b2/DEMO-nextleg-${today}B-chief.md"
cp -R "$root/tester/rep8b/specs" "$root/tester/rep8b2/"
run91 rep8b2
check "11657 8b a second handover exits 0" "$rc91" "0"
check "11657 8b a second handover holds one report paragraph" "$(grep -c '^Rulings record report: ' "$root/tester/rep8b2/DEMO-nextleg-${today}C-chief.md")" "1"
check "11657 8b next writes no ledger row into the doc" "$(grep -c '^{"id"' "$doc8b")" "0"
check "11657 8b chief.sh names the ledger file only on the path of its existence test" "$(grep -c 'rulings-in-force\.jsonl' "$C")" "1"
# shellcheck disable=SC2016
check "11657 8b chief.sh tests the ledger for existence and reads it only through rulings-in-force.sh" "$(grep -F '$ledger' "$C" | grep -cvF -e 'local ledger=' -e '[ -f "$ledger" ]' -e 'could not render the rulings in force from $ledger')" "0"
mk91 ck8b "(46) other ruling" "-" "$dir9846"
mkdir -p "$root/tester/ck8b/specs/decisions" "$tmp/mirror8b"
printf 'OPERATOR words of 901.\n' > "$root/tester/ck8b/specs/decisions/verbatim-decision-901-x.txt"
k8b="${_k9846}-9003"
printf 'OPERATOR words of 960 on %s.\n' "$k8b" > "$root/tester/ck8b/specs/decisions/verbatim-decision-960-x.txt"
bash "$rif" record --bucket "$root/tester/ck8b" --id 901 --status in-force --date "$today" --line 'alpha in force' --path specs/decisions/verbatim-decision-901-x.txt >/dev/null
bash "$rif" record --bucket "$root/tester/ck8b" --id 960 --status in-force --date "$today" --line "india placed on $k8b" --path specs/decisions/verbatim-decision-960-x.txt --kind disposition --tickets "$k8b" >/dev/null
printf -- '---\nkey: "%s"\nstatus: "Done"\nstatusCategory: "Done"\n---\n' "$k8b" > "$tmp/mirror8b/$k8b.md"
HIMMEL_JIRA_MIRROR="$tmp/mirror8b"; run91 ck8b; HIMMEL_JIRA_MIRROR="$tmp/no-jira-mirror"
check "11657 8b next writes closed-keys.txt from the Jira mirror before it renders" "$(grep -cxF "$k8b" "$root/tester/ck8b/specs/decisions/closed-keys.txt" 2>/dev/null)" "1"
check "11657 8b a disposition whose ticket the mirror shows Done leaves the block as done" "$(body9846 ck8b | grep -c '^Rulings in force (1; left out: 1 done, 0 superseded, 0 dispositions (find --ticket),')" "1"
long8b="signing: $(printf 'the signer rules every open finding past the round cap %.0s' $(seq 1 22))(rulings 1533, 1532, 1531)"
mk91 fold8b "(46) other ruling" "-" "Rulings in force (3; left out: 0 done, 0 superseded, 0 dispositions (find --ticket), 0 rules older than 7 days or past the line cap (find); year 2026 unless a head shows one):
Standing rules:
$long8b

OPERATOR 11-11 ZC (BINDING, decisions 7001, 7002, and 7003): a serial-comma list of three.

$(dirn92 12100)"
run91 fold8b
check "11657 8b an oversize direction with no ledger is shortened" "$(body9846 fold8b | grep -c '^Full original text')" "1"
check "11657 8b compress_direction leaves a long fold line of the earlier index uncut" "$(body9846 fold8b | grep -cxF "$long8b")" "1"
check "11657 8b compress_direction reads the number after a serial comma" "$(body9846 fold8b | grep -c '^OPERATOR 11-11 ZC, decisions 7001, 7002, 7003: a serial-comma list of three\.$')" "1"

# --- 92: a chief is named *-chief; a live *-console predecessor still resolves
out92="$(chief new --bucket chief92)"
token92="$(token_of "$out92")"
doc92A="$root/tester/chief92/DEMO-nextleg-${today}A-chief.md"
check "92 new names the chief doc *-chief" "$([ -f "$doc92A" ] && echo yes)" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$doc92A" "$token92" >/dev/null 2>&1
mkdir -p "$root/tester/chief92b"
stub_doc predecessor > "$root/tester/chief92b/DEMO-nextleg-${today}A-roadmap-console.md"
chief next --bucket chief92b --name roadmap-console >/dev/null 2>&1
doc92bB="$root/tester/chief92b/DEMO-nextleg-${today}B-roadmap-chief.md"
check "92 next from a console-named predecessor arms a chief-named successor" "$([ -f "$doc92bB" ] && echo yes)" "yes"
check "92 the successor's inbox carries the chief name" "$(grep -cF "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}B-roadmap-chief.md" "$doc92bB" 2>/dev/null)" "3"
check "92 the console-named predecessor's inbox still gets the handover marker" "$(cat "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}A-roadmap-console.md.handover" 2>/dev/null)" "DEMO-nextleg-${today}B-roadmap-chief"
mkdir -p "$root/tester/chief92c"
stub_doc predecessor > "$root/tester/chief92c/DEMO-nextleg-${today}A-console.md"
chief next --bucket chief92c >/dev/null 2>&1
check "92 next with the default name finds a console-named predecessor" "$([ -f "$root/tester/chief92c/DEMO-nextleg-${today}B-chief.md" ] && echo yes)" "yes"
mkdir -p "$root/tester/chief92d"
stub_doc predecessor > "$root/tester/chief92d/DEMO-nextleg-${today}A-roadmap-console.md"
chief next --bucket chief92d --doc "$root/tester/chief92d/DEMO-nextleg-${today}A-roadmap-console.md" >/dev/null 2>&1
check "92 next --doc on a console-named doc names the successor *-chief" "$([ -f "$root/tester/chief92d/DEMO-nextleg-${today}B-roadmap-chief.md" ] && echo yes)" "yes"
mkdir -p "$root/tester/chief92e"
: > "$root/tester/chief92e/DEMO-nextleg-${today}A-console.md"
out92e="$(chief new --bucket chief92e)"
token92e="$(token_of "$out92e")"
check "92 new skips a letter a console-named doc already holds" "$([ -f "$root/tester/chief92e/DEMO-nextleg-${today}B-chief.md" ] && echo yes)" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/chief92e/DEMO-nextleg-${today}B-chief.md" "$token92e" >/dev/null 2>&1
mkdir -p "$root/tester/chief92f"
stub_doc predecessor > "$root/tester/chief92f/DEMO-nextleg-${today}A-console.md"
: > "$root/tester/chief92f/DEMO-nextleg-${today}B-console.md"
rc92f=0
chief next --bucket chief92f --doc "$root/tester/chief92f/DEMO-nextleg-${today}A-console.md" >/dev/null 2>&1 || rc92f=$?
check "92 next refuses a successor letter a console-named doc already holds" "$rc92f:$([ -e "$root/tester/chief92f/DEMO-nextleg-${today}B-chief.md" ] && echo dup || echo none)" "1:none"

# --- 93: a bare `next` (no --name/--doc/CHIEF_DOC/--bucket/--prefix) never
# resolves an older doc of the default name when the bucket holds a NEWER
# nextleg doc of another name: the live chain is named roadmap-chief, the
# default name chief matches only the weeks-old bare -chief doc.
root93="$tmp/root93"; mkdir -p "$root93/tester/b93"
stub_doc old > "$root93/tester/b93/ACME-nextleg-2026-10-01AG-chief.md"
stub_doc live > "$root93/tester/b93/ACME-nextleg-2026-10-25FY-roadmap-chief.md"
rc93=0; out93="$(chief_root "$root93" next --dry-run 2>&1)" || rc93=$?
check "93 a bare next refuses when a newer doc of another name exists (rc 1)" "$rc93" "1"
check "93 and never names the weeks-old doc as the predecessor" "$(printf '%s\n' "$out93" | grep -c '^would-doc:')" "0"
check "93 the refusal lists the newer candidate" "$(printf '%s\n' "$out93" | grep -c 'ACME-nextleg-2026-10-25FY-roadmap-chief.md')" "1"
check "93 the refusal says to pass --name or --doc" "$(printf '%s\n' "$out93" | grep -c 'pass --name or --doc')" "1"
rc93n=0; out93n="$(chief_root "$root93" next --name roadmap-chief --dry-run 2>&1)" || rc93n=$?
check "93 --name roadmap-chief still resolves the live doc (rc 0)" "$rc93n" "0"
check "93 --name names a roadmap-chief successor" "$(printf '%s\n' "$out93n" | grep -c '^would-doc: .*-nextleg-.*-roadmap-chief\.md$')" "1"
rc93d=0; chief_root "$root93" next --doc "$root93/tester/b93/ACME-nextleg-2026-10-01AG-chief.md" --dry-run >/dev/null 2>&1 || rc93d=$?
check "93 --doc keeps resolving exactly the doc it names (rc 0)" "$rc93d" "0"
# positive control: the newest doc IS the default name, so a bare next resolves it
root93p="$tmp/root93p"; mkdir -p "$root93p/tester/b93"
stub_doc pred > "$root93p/tester/b93/ACME-nextleg-${today}B-chief.md"
rc93p=0; out93p="$(chief_root "$root93p" next --dry-run 2>&1)" || rc93p=$?
check "93 positive control: a bare next over the default-named newest doc resolves (rc 0)" "$rc93p" "0"
check "93 and names the successor letter C" "$(printf '%s\n' "$out93p" | grep -c "^would-doc: .*-nextleg-${today}C-chief\.md$")" "1"
# letter wrap: AA is later than Z (a raw name sort puts AA first), so the newest is AA and the successor AB
root93w="$tmp/root93w"; mkdir -p "$root93w/tester/b93"
stub_doc old > "$root93w/tester/b93/ACME-nextleg-${today}Z-chief.md"
stub_doc new > "$root93w/tester/b93/ACME-nextleg-${today}AA-chief.md"
rc93w=0; out93w="$(chief_root "$root93w" next --dry-run 2>&1)" || rc93w=$?
check "93 letter wrap: Z then AA resolves the AA doc, successor AB (rc 0)" "$rc93w:$(printf '%s\n' "$out93w" | grep -c "^would-doc: .*-nextleg-${today}AB-chief\.md$")" "0:1"
# fork budget: the discovery loops add no basename exec per doc in the tree
stub93="$tmp/stub93"; mkdir -p "$stub93"
printf '#!/usr/bin/env bash\necho x >> "%s/basename.calls"\nexec /usr/bin/basename "$@"\n' "$stub93" > "$stub93/basename"; chmod +x "$stub93/basename"
root93f2="$tmp/root93f2"; mkdir -p "$root93f2/tester/b93"
stub_doc pred > "$root93f2/tester/b93/ACME-nextleg-${today}B-chief.md"
root93f40="$tmp/root93f40"; mkdir -p "$root93f40/tester/b93"
stub_doc pred > "$root93f40/tester/b93/ACME-nextleg-${today}B-chief.md"
for _n in $(seq 10 49); do : > "$root93f40/tester/b93/ACME-nextleg-2026-09-${_n}A-other.md"; done
rc93fa=0; : > "$stub93/basename.calls"; PATH="$stub93:$PATH" chief_root "$root93f2" next --dry-run >/dev/null 2>&1 || rc93fa=$?; calls93a="$(wc -l < "$stub93/basename.calls")"
rc93fb=0; : > "$stub93/basename.calls"; PATH="$stub93:$PATH" chief_root "$root93f40" next --dry-run >/dev/null 2>&1 || rc93fb=$?; calls93b="$(wc -l < "$stub93/basename.calls")"
check "93 the bare-next discovery forks no basename per doc (2 docs vs 42 docs, both runs rc 0)" "$rc93fa:$rc93fb:$calls93a" "0:0:$calls93b"

# --- 94: `next` seeds the successor Live state with only the OPEN workers (the
# labels the fleet manifest still lists) and the LAST GO. Closed workers' spans, the shift
# prose and the prior-GO chain go verbatim to a history file the HANDOFF names;
# a pool-disposition: line (read by the tick) stays.
out94="$(chief new --bucket trim94)"
token94="$(token_of "$out94")"
doc94A="$root/tester/trim94/DEMO-nextleg-${today}A-chief.md"
doc94B="$root/tester/trim94dst/DEMO-nextleg-${today}B-chief.md"
handoff94A="$root/tester/trim94/DEMO-nextleg-${today}A-chief-HANDOFF.md"
hist94="$root/tester/trim94dst/specs/history/chief-live-state-DEMO-nextleg-${today}A-chief.md"
# shellcheck disable=SC2016  # backtick worker spans are literal fixture text
legs94='workers: `N1:n-one:lock-one:11` `N2:n-two:lock-two:22`'
for i in $(seq 1 20); do legs94="$legs94 \`C$i:nonce-closed-$i:lock-closed-$i:$i\`"; done
legs94="$legs94 (KA 01:4x: SHIFT-NOTE-94 closed workers wrapped and pruned)"
# shellcheck disable=SC2016  # literal fixture text
go94='last GO: `94:aaaa1111` (ordinary), prior `93:bbbb2222` (PRIOR-GO-94) (prior `92:cccc3333` (older))'
awk -v workers="$legs94" -v go="$go94" '
    /^workers:/ { print workers; print "pool-disposition: DEMO-94 question POOL-LINE-94"; next }
    /^last GO:/ { print go; next }
    { print }' "$doc94A" > "$doc94A.new" && mv "$doc94A.new" "$doc94A"
printf '{"schema":1,"workers":[{"label":"N1","doc":"%s/x/N1.md"},{"label":"N2","doc":"%s/x/N2.md"}]}\n' "$root" "$root" > "${doc94A%.md}.fleet.json"
rc94=0
chief next --bucket trim94dst --doc "$doc94A" >/dev/null 2>&1 || rc94=$?
live94="$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f' "$doc94B" 2>/dev/null)"
check "94 next succeeds with 20 closed workers on the workers line" "$rc94" "0"
check "94 the successor Live state carries 0 closed workers" "$(printf '%s\n' "$live94" | grep -c 'C[0-9]*:nonce-closed')" "0"
check "94 the successor Live state keeps open worker N1" "$(printf '%s\n' "$live94" | grep -cF 'N1:n-one:lock-one:11')" "1"
check "94 the successor Live state keeps open worker N2" "$(printf '%s\n' "$live94" | grep -cF 'N2:n-two:lock-two:22')" "1"
check "94 the shift prose is not carried" "$(printf '%s\n' "$live94" | grep -c 'SHIFT-NOTE-94')" "0"
check "94 the pool-disposition: line is still carried" "$(printf '%s\n' "$live94" | grep -c '^pool-disposition: DEMO-94 question POOL-LINE-94$')" "1"
# shellcheck disable=SC2016  # literal fixture text
check "94 the successor keeps the last GO" "$(printf '%s\n' "$live94" | grep -c '^last GO: `94:aaaa1111` (ordinary)$')" "1"
check "94 the prior-GO chain is not carried" "$(printf '%s\n' "$live94" | grep -c 'PRIOR-GO-94')" "0"
check "94 the history file holds a closed span and the shift prose verbatim" "$(grep -F 'C20:nonce-closed-20:lock-closed-20:20' "$hist94" 2>/dev/null | grep -cF 'SHIFT-NOTE-94')" "1"
check "94 the history file holds the prior GOs verbatim" "$(grep -cF "$go94" "$hist94" 2>/dev/null)" "1"
check "94 the HANDOFF names the history file" "$(grep -cF "specs/history/chief-live-state-DEMO-nextleg-${today}A-chief.md" "$handoff94A" 2>/dev/null)" "1"
HANDOVER_DIR="$root" bash "$QL" release "$doc94A" "$token94" >/dev/null 2>&1

# 94b: with no fleet manifest the open set is unknown: the workers block is seeded whole and nothing is spilled.
out94b="$(chief new --bucket trim94b)"
token94b="$(token_of "$out94b")"
doc94bA="$root/tester/trim94b/DEMO-nextleg-${today}A-chief.md"
doc94bB="$root/tester/trim94bdst/DEMO-nextleg-${today}B-chief.md"
awk -v workers="$legs94" '/^workers:/ { print workers; next } { print }' "$doc94bA" > "$doc94bA.new" && mv "$doc94bA.new" "$doc94bA"
rm -f "${doc94bA%.md}.fleet.json"
chief next --bucket trim94bdst --doc "$doc94bA" >/dev/null 2>&1
check "94b with no manifest every worker span is seeded" "$(grep -c 'C20:nonce-closed-20' "$doc94bB" 2>/dev/null)" "1"
check "94b with no manifest no history file is written" "$([ -e "$root/tester/trim94bdst/specs/history" ] && echo yes || echo no)" "no"
HANDOVER_DIR="$root" bash "$QL" release "$doc94bA" "$token94b" >/dev/null 2>&1

# 94c-94e: seed94 <bucket> <workers line> <manifest json, or - for none> [<existing history text>] runs next on a fresh chief doc.
seed94() {
    local b="$1" workers="$2" man="$3" pre="${4:-}" out tok A h
    out="$(chief new --bucket "$b")"; tok="$(token_of "$out")"
    A="$root/tester/$b/DEMO-nextleg-${today}A-chief.md"
    h="$root/tester/${b}dst/specs/history/chief-live-state-DEMO-nextleg-${today}A-chief.md"
    awk -v workers="$workers" '/^workers:/ { print workers; next } { print }' "$A" > "$A.new" && mv "$A.new" "$A"
    if [ "$man" = - ]; then rm -f "${A%.md}.fleet.json"; else printf '%s\n' "$man" > "${A%.md}.fleet.json"; fi
    if [ -n "$pre" ]; then mkdir -p "${h%/*}"; printf '%s\n' "$pre" > "$h"; fi
    if ! chief next --bucket "${b}dst" --doc "$A" >/dev/null 2>&1; then echo "FAIL - seed94 $b: chief next failed"; fails=$((fails+1)); fi
    HANDOVER_DIR="$root" bash "$QL" release "$A" "$tok" >/dev/null 2>&1
}
man94="{\"schema\":1,\"workers\":[{\"label\":\"N1\",\"doc\":\"$root/x/N1.md\"},{\"label\":\"N2\",\"doc\":\"$root/x/N2.md\"}]}"

# 94c: a manifest jq cannot read refuses next and spills nothing.
tok94c="$(token_of "$(chief new --bucket trim94c)")"
A94c="$root/tester/trim94c/DEMO-nextleg-${today}A-chief.md"
printf '%s\n' '{not json' > "${A94c%.md}.fleet.json"
rc94c=0
chief next --bucket trim94cdst --doc "$A94c" >/dev/null 2>&1 || rc94c=$?
HANDOVER_DIR="$root" bash "$QL" release "$A94c" "$tok94c" >/dev/null 2>&1
check "94c a malformed manifest refuses next with exit 10" "$rc94c" "10"
check "94c a malformed manifest writes no successor doc" "$([ -e "$root/tester/trim94cdst/DEMO-nextleg-${today}B-chief.md" ] && echo yes || echo no)" "no"
check "94c a malformed manifest writes no history file" "$([ -e "$root/tester/trim94cdst/specs/history" ] && echo yes || echo no)" "no"

# 94f: a manifest row with no label cannot be matched to its span, so the block stays whole.
seed94 trim94f "$legs94" "{\"schema\":1,\"workers\":[{\"doc\":\"$root/x/DEMO-1-N1-worker.md\"},{\"label\":\"N2\",\"doc\":\"$root/x/N2.md\"}]}"
doc94fB="$root/tester/trim94fdst/DEMO-nextleg-${today}B-chief.md"
check "94f a manifest row with no label seeds the complete workers block" "$(grep -Fxc "$legs94" "$doc94fB" 2>/dev/null)" "1"

# 94d: a malformed span of an open worker is kept (the tick reads MALFORMED), a closed worker's is dropped.
# shellcheck disable=SC2016  # literal fixture text
seed94 trim94d 'workers: `N1:n-one:lock-one:11` `N2:n-two:lock-two` `C1:nonce-closed-1:lock-closed-1:1` (prose) `procs:2`' "$man94"
doc94dB="$root/tester/trim94ddst/DEMO-nextleg-${today}B-chief.md"
# shellcheck disable=SC2016  # literal fixture text
check "94d the malformed span of an open worker is kept" "$(grep -cF '`N2:n-two:lock-two`' "$doc94dB" 2>/dev/null)" "1"
check "94d the well-formed open span is kept" "$(grep -cF 'N1:n-one:lock-one:11' "$doc94dB" 2>/dev/null)" "1"
check "94d the closed worker's span is dropped" "$(grep -c 'C1:nonce-closed-1' "$doc94dB" 2>/dev/null)" "0"

# 94e: a history file that already exists (the tick tells a chief to move shift history there) survives next.
seed94 trim94e "$legs94" "$man94" 'EARLIER-HISTORY-94'
hist94e="$root/tester/trim94edst/specs/history/chief-live-state-DEMO-nextleg-${today}A-chief.md"
check "94e the earlier history survives next" "$(grep -c '^EARLIER-HISTORY-94$' "$hist94e" 2>/dev/null)" "1"
check "94e next appends the trimmed Live state after it" "$(grep -cF 'C20:nonce-closed-20:lock-closed-20:20' "$hist94e" 2>/dev/null)" "1"

# --- 94g: `next` refuses to seed `workers: none` while the fleet
# manifest holds open workers with a held queue lock; it names each worker and the
# live-state.sh command. Nothing is seeded and the predecessor doc is untouched.
# Control rows: an empty or absent manifest, rows without a held lock, lockless
# rows, a `<...>` placeholder and a line that already lists spans seed as before.
# mk94g <bucket> <workers line> <none|empty|locked|unlocked|lockless>: a fresh chief doc
# whose workers: line and fleet manifest are set, then `next` run; rc/stderr in rc94g/err94g.
mk94g() {
    local b="$1" workers="$2" kind="$3" tok A w1 w2 t1="" t2="" rows
    tok="$(token_of "$(chief new --bucket "$b")")"
    A="$root/tester/$b/DEMO-nextleg-${today}A-chief.md"
    w1="$root/tester/$b/DEMO-g94-N1-worker.md"; w2="$root/tester/$b/DEMO-g94-N2-worker.md"
    printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' | tee "$w1" > "$w2"
    awk -v workers="$workers" '/^workers:/ { print workers; next } { print }' "$A" > "$A.new" && mv "$A.new" "$A"
    rows="{\"label\":\"N1\",\"doc\":\"$w1\"},{\"label\":\"N2\",\"doc\":\"$w2\"}"
    case "$kind" in
        none) rm -f "${A%.md}.fleet.json" ;;
        empty) printf '{"schema":1,"workers":[]}\n' > "${A%.md}.fleet.json" ;;
        lockless) printf '{"schema":1,"workers":[{"label":"N1","doc":"%s","lockless":true},{"label":"N2","doc":"%s","lockless":true}]}\n' "$w1" "$w2" > "${A%.md}.fleet.json" ;;
        *) printf '{"schema":1,"workers":[%s]}\n' "$rows" > "${A%.md}.fleet.json" ;;
    esac
    case "$kind" in locked|lockless)
        t1="$(token_of "$(HANDOVER_DIR="$root" bash "$QL" acquire "$w1" 2>/dev/null)")"
        t2="$(token_of "$(HANDOVER_DIR="$root" bash "$QL" acquire "$w2" 2>/dev/null)")" ;;
    esac
    sum94g="$(cksum < "$A")"
    rc94g=0
    err94g="$(chief next --bucket "${b}dst" --doc "$A" 2>&1 >/dev/null)" || rc94g=$?
    sumafter94g="$(cksum < "$A")"
    [ -z "$t1" ] || HANDOVER_DIR="$root" bash "$QL" release "$w1" "$t1" >/dev/null 2>&1
    [ -z "$t2" ] || HANDOVER_DIR="$root" bash "$QL" release "$w2" "$t2" >/dev/null 2>&1
    HANDOVER_DIR="$root" bash "$QL" release "$A" "$tok" >/dev/null 2>&1
}
# shellcheck disable=SC2016  # literal fixture text
mk94g refuse94g 'workers: none' locked
doc94gB="$root/tester/refuse94gdst/DEMO-nextleg-${today}B-chief.md"
check "94g next refuses (non-zero) a workers: none line over two open locked workers" "$([ "$rc94g" -ne 0 ] && echo refused || echo "rc=$rc94g")" "refused"
check "94g the refusal names worker N1 and its doc stem" "$(printf '%s\n' "$err94g" | grep -c 'N1.*DEMO-g94-N1-worker')" "1"
check "94g the refusal names worker N2 and its doc stem" "$(printf '%s\n' "$err94g" | grep -c 'N2.*DEMO-g94-N2-worker')" "1"
check "94g the refusal names the live-state.sh command with --nonce per worker" "$(printf '%s\n' "$err94g" | grep -cE 'live-state\.sh .*--nonce N1=<nonce> --nonce N2=<nonce>')" "1"
check "94g no successor doc is seeded" "$([ -e "$doc94gB" ] && echo yes || echo no)" "no"
check "94g no successor manifest is copied" "$([ -e "${doc94gB%.md}.fleet.json" ] && echo yes || echo no)" "no"
check "94g the predecessor doc is untouched" "$sumafter94g" "$sum94g"
check "94g no HANDOFF is written" "$([ -e "$root/tester/refuse94g/DEMO-nextleg-${today}A-chief-HANDOFF.md" ] && echo yes || echo no)" "no"

# shellcheck disable=SC2016  # literal fixture text
mk94g ctl94gnone 'workers: none' none
check "94g control: no manifest seeds as today" "$rc94g" "0"
# shellcheck disable=SC2016  # literal fixture text
mk94g ctl94gempty 'workers: none' empty
check "94g control: an empty manifest seeds as today" "$rc94g" "0"
# shellcheck disable=SC2016  # literal fixture text
mk94g ctl94gunl 'workers: none' unlocked
check "94g control: open rows holding no lock seed as today" "$rc94g" "0"
# shellcheck disable=SC2016  # literal fixture text
mk94g ctl94gll 'workers: none' lockless
check "94g control: lockless rows seed as today" "$rc94g" "0"
# shellcheck disable=SC2016  # literal fixture text
mk94g ctl94gph 'workers: <none yet — filled by live-state.sh>' locked
check "94g control: the <...> placeholder line seeds as today" "$rc94g" "0"
# shellcheck disable=SC2016  # literal fixture text
mk94g ctl94gpop 'workers: `N1:nonce-g1:lock-g1:11` `N2:nonce-g2:lock-g2:22`' locked
check "94g control: a line that already lists spans seeds as today" "$rc94g" "0"
# a partial entry (label only) is not a worker span: the open workers are still missing
# shellcheck disable=SC2016  # literal fixture text
mk94g refuse94gpart 'workers: `N1:`' locked
check "94g next refuses a line whose only entry is a partial span" "$([ "$rc94g" -ne 0 ] && echo refused || echo "rc=$rc94g")" "refused"
check "94g the partial-span refusal names worker N2" "$(printf '%s\n' "$err94g" | grep -c 'N2.*DEMO-g94-N2-worker')" "1"

# --- 95: the HANDOFF's in-flight section: one pointer line per item from the
# file names under specs/, capped, absent when empty, never a body, fail-open.
hours_ago95() { date -d "$1 hours ago" '+%Y%m%d%H%M' 2>/dev/null || date -v-"$1"H '+%Y%m%d%H%M'; }  # gnu-ok: GNU date -d is paired with BSD date -v on this line
item95() { # <bucket> <path under specs/> [hours old]
    local f="$root/tester/$1/specs/$2"
    mkdir -p "$(dirname "$f")"
    printf '# MARKER95 heading\n\nMARKER95 body\n' > "$f"
    [ -z "${3:-}" ] || touch -t "$(hours_ago95 "$3")" "$f"
}
next95() { chief next --bucket "${1}dst" --doc "$root/tester/$1/DEMO-nextleg-${today}A-chief.md" >/dev/null 2>&1; }
handoff95() { printf '%s' "$root/tester/$1/DEMO-nextleg-${today}A-chief-HANDOFF.md"; }
heading95='^## Start, plan and design in flight$'
stamp95='changed [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}$'

# 95a: two items give two pointer lines, each with its path and status, newest first.
chief new --bucket inf95a >/dev/null
item95 inf95a designs/DEMO-951-alpha-design.md 3
item95 inf95a plan/2026-01-01-beta-plan.md
next95 inf95a
h95="$(handoff95 inf95a)"
check "95a one section heading" "$(grep -c "$heading95" "$h95")" "1"
check "95a two pointer lines" "$(grep -c '^- specs/' "$h95")" "2"
check "95a a design line carries its path, kind and key" "$(grep -cE "^- specs/designs/DEMO-951-alpha-design\.md — design, DEMO-951, $stamp95" "$h95")" "1"
check "95a a name with no key says so" "$(grep -cE "^- specs/plan/2026-01-01-beta-plan\.md — plan, no ticket key, $stamp95" "$h95")" "1"
check "95a the newest item comes first" "$(grep -m 1 '^- specs/' "$h95" | grep -c 'beta-plan')" "1"
check "95a no count line under the cap" "$(grep -c '^+[0-9]* more$' "$h95")" "0"
check "95a the note tells the successor to open an item only when it acts" "$(grep -c 'open an item only when you act on it' "$h95")" "1"

# 95b: an item past the cap is a count, not a line; the oldest is the one dropped.
chief new --bucket inf95b >/dev/null
item95 inf95b proposals/DEMO-952-oldest-grill.md 5
item95 inf95b designs/DEMO-953-middle-design.md 3
item95 inf95b plans/DEMO-954-newest-plan.md
CHIEF_INFLIGHT_CAP=2 next95 inf95b
h95="$(handoff95 inf95b)"
check "95b two pointer lines at a cap of two" "$(grep -c '^- specs/' "$h95")" "2"
check "95b the third item is one count line" "$(grep -c '^+1 more$' "$h95")" "1"
check "95b the third item has no line of its own" "$(grep -c 'DEMO-952-oldest-grill' "$h95")" "0"

# 95c: no items, no section: no specs at all, then only what is not an item.
chief new --bucket inf95c >/dev/null
next95 inf95c
check "95c no specs directory writes no heading" "$(grep -c "$heading95" "$(handoff95 inf95c)")" "0"
chief new --bucket inf95d >/dev/null
item95 inf95d designs/DEMO-955-side.md.critic-plan-r1.md
item95 inf95d designs/DEMO-955-side.estimate.json
item95 inf95d plan/DEMO-956/nested.md
item95 inf95d specs-other/DEMO-957-elsewhere.md
item95 inf95d decisions/DEMO-958-ruling.md
item95 inf95d designs/DEMO-959-stale.md
touch -t 202001010000 "$root/tester/inf95d/specs/designs/DEMO-959-stale.md"
next95 inf95d
h95="$(handoff95 inf95d)"
check "95c sidecars, nested files, other directories and stale items write no heading" "$(grep -c "$heading95" "$h95")" "0"
check "95c and no pointer line" "$(grep -c '^- specs/' "$h95")" "0"
check "95c and no count line" "$(grep -c '^+[0-9]* more$' "$h95")" "0"

# 95d: an item's heading and body never reach the HANDOFF or the successor doc.
h95="$(handoff95 inf95a)"
check "95d the item is listed" "$(grep -c 'DEMO-951-alpha-design' "$h95")" "1"
check "95d no item body or heading in the HANDOFF" "$(grep -c 'MARKER95' "$h95")" "0"
check "95d no item body or heading in the successor doc" "$(grep -c 'MARKER95' "$root/tester/inf95adst/DEMO-nextleg-${today}B-chief.md")" "0"

# 95e: an unreadable source writes nothing and never stops the hand-over.
chief new --bucket inf95e >/dev/null
printf 'not a directory\n' > "$root/tester/inf95e/specs"
rc95=0; next95 inf95e || rc95=$?
check "95e a source that cannot be read: next exits 0" "$rc95" "0"
check "95e and writes no heading" "$(grep -c "$heading95" "$(handoff95 inf95e)")" "0"
chief new --bucket inf95f >/dev/null
item95 inf95f plans/DEMO-960-readable.md
mkdir -p "$root/tester/inf95f/specs/designs"
chmod 000 "$root/tester/inf95f/specs/designs"
rc95=0; next95 inf95f || rc95=$?
chmod 755 "$root/tester/inf95f/specs/designs"
check "95e one unreadable directory: next exits 0" "$rc95" "0"
check "95e and the readable directories are still listed" "$(grep -c 'DEMO-960-readable' "$(handoff95 inf95f)")" "1"

# 95f: the pointer bytes count toward the budget. Same-length buckets; the budget is
# the empty fixture's final size, so only the pointers tip the second one over.
chief new --bucket inf95x >/dev/null
chief new --bucket inf95y >/dev/null
item95 inf95y designs/DEMO-961-budget.md
next95 inf95x
HANDOFF_BUDGET_BYTES="$(wc -c < "$(handoff95 inf95x)")" next95 inf95y
h95="$(handoff95 inf95y)"
check "95f the pointer bytes tip the note into the pointer pass" "$(grep -c 'over the HANDOFF size budget — read the tail of' "$h95")" "1"
check "95f the pointer is still listed" "$(grep -c 'DEMO-961-budget' "$h95")" "1"
check "95f the over-budget note names the pointer bytes" "$(grep -cE '^> HANDOFF over budget: .*in-flight pointers [0-9]+ bytes' "$h95")" "1"

# --- 96. no HANDOFF or chief doc names a script path that does not exist ----
# The predecessor's hand-filled HANDOFF told the operator to run chief-kit/merge-fork-pr.sh;
# the script is scripts/handover/merge-fork-pr.sh. No file in the repo names the wrong path
# (it came from the chief's own prose), so 96a/96b build the fixture from the HANDOFF
# template plus the line a predecessor wrote; 96c scans the real HANDOFF the writer renders
# and the chief docs.
missing_script_paths() {  # <file>... - each script path they name (scripts/..., or a dir/name.sh under scripts/ or scripts/handover/) that is not in this checkout
    local f t
    for f in "$@"; do
        [ -r "$f" ] || { printf 'unreadable: %s\n' "$f"; continue; }  # a missing doc must fail the assertion, not pass it empty
        # shellcheck disable=SC2016  # a literal ERE: the $ { } are characters to match, not expansions
        grep -oE '[A-Za-z0-9_./${}<>-]+\.(sh|mjs)' "$f" 2>/dev/null | sort -u | while IFS= read -r t; do
            t=${t#*>/}  # a <placeholder>/ prefix (<anchor>/scripts/...) is the checkout root
            case "$t" in *[\$\{\<]*|/*|.*|*..*|*/X.sh) continue ;; esac  # a variable, a placeholder, an absolute or dotted path, the X.sh example
            case "$t" in */*) ;; *) continue ;; esac
            [ -e "$REPO_REAL/$t" ] || [ -e "$REPO_REAL/scripts/$t" ] || [ -e "$REPO_REAL/scripts/handover/$t" ] || printf '%s\n' "$t"
        done
    done
}
fix96="$tmp/fix96"; mkdir -p "$fix96"
# shellcheck disable=SC2016  # the backticks are literal HANDOFF text
{ cat "$REPO_REAL/docs/handover/chief-handoff-template.md"
  printf '\n**Fork PR merge:** `bash <anchor>/scripts/handover/chief-kit/merge-fork-pr.sh acme-org/qmd 52 <head>`\n'; } > "$fix96/handoff-wrong.md"
# shellcheck disable=SC2016  # the backticks are literal HANDOFF text
{ cat "$REPO_REAL/docs/handover/chief-handoff-template.md"
  printf '\n**Fork PR merge:** `bash <anchor>/scripts/handover/merge-fork-pr.sh acme-org/qmd 52 <head>`\n'; } > "$fix96/handoff-right.md"
check "96a a HANDOFF that names chief-kit/merge-fork-pr.sh is caught" "$(missing_script_paths "$fix96/handoff-wrong.md")" "scripts/handover/chief-kit/merge-fork-pr.sh"
check "96b the same HANDOFF naming scripts/handover/merge-fork-pr.sh is clean" "$(missing_script_paths "$fix96/handoff-right.md")" ""
check "96b2 an unreadable document fails the scan instead of passing it empty" "$(missing_script_paths "$fix96/no-such.md")" "unreadable: $fix96/no-such.md"
chief new --bucket p96 >/dev/null
next95 p96
check "96c the HANDOFF the writer renders names no missing script path" "$(missing_script_paths "$(handoff95 p96)")" ""
check "96c the chief docs name no missing script path" "$(missing_script_paths "$REPO_REAL/docs/handover/chief-handoff-template.md" "$REPO_REAL/docs/handover/chief-template.md" "$REPO_REAL/docs/handover/running-a-chief.md" "$REPO_REAL/docs/handover/worker-preface.md" "$REPO_REAL/docs/handover/worker-brief-template.md" "$REPO_REAL"/docs/handover/chief-sections/*.md "$HERE/chief.sh")" ""

cfg97="$tmp/cfg97"; sid97="0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
reg97="$cfg97/projects/-fixture/$sid97/subagents"
mkdir -p "$reg97"
: > "$cfg97/projects/-fixture/$sid97.jsonl"
printf '{"agentType":"judge-ro","description":"Judge j9844a on DEMO-9844","toolUseId":"toolu_a"}\n' > "$reg97/agent-a97a.meta.json"
printf '{"agentType":"judge-ro","description":"Judge j9844b on DEMO-9844","toolUseId":"toolu_b"}\n' > "$reg97/agent-a97b.meta.json"
printf '{"agentType":"judge-ro","description":"Delta judge PR 3579","toolUseId":"toolu_c"}\n' > "$reg97/agent-a97c.meta.json"
printf '{"agentType":"Explore","description":"Judge j9844d on DEMO-9844","toolUseId":"toolu_d"}\n' > "$reg97/agent-a97d.meta.json"
printf '{"agentType":"judge-ro","description":"Judge j9844e on DEMO-9844","toolUseId":"toolu_e"}\n' > "$reg97/agent-a97e.meta.json"
mkdir -p "$root/tester/repo/verdicts/j9844b" "$root/tester/repo/verdicts/j9844e"
printf '# VERDICT j9844b - judge\n' > "$root/tester/repo/verdicts/j9844b/judge.md"
printf '# VERDICT j9844e - judge\n' > "$root/tester/repo/verdicts/j9844e/judge.md"
touch -t 202001010000 "$root/tester/repo/verdicts/j9844e/judge.md"
out97="$(chief new --bucket p97)"
CLAUDE_CONFIG_DIR="$cfg97" CLAUDE_CODE_SESSION_ID="$sid97" chief next --bucket p97 >/dev/null 2>&1
doc97B="$root/tester/p97/DEMO-nextleg-${today}B-chief.md"
check "97 a judge qid dispatched with no verdict file is listed JUDGE-OWED" "$(grep -c '^JUDGE-OWED j9844a — Judge j9844a on DEMO-9844 — brief: ' "$doc97B")" "1"
check "97 control: a judge qid with a verdict file is not listed" "$(grep -c 'JUDGE-OWED j9844b' "$doc97B")" "0"
check "97 a reused qid whose only verdict predates the dispatch is still owed" "$(grep -c '^JUDGE-OWED j9844e — ' "$doc97B")" "1"
check "97 a judge-ro child with no qid is listed unknown" "$(grep -c '^JUDGE-OWED unknown (a97c: Delta judge PR 3579)' "$doc97B")" "1"
check "97 a child that is not judge-ro is not listed" "$(grep -c 'j9844d' "$doc97B")" "0"
check "97 the owed list sits inside the pre-computed ACTION ZERO block" \
    "$(awk '/^### Pre-computed by chief.sh next/ {b = NR} /^JUDGE-OWED j9844a / {o = NR} $0 == "## Live state" {c = NR} END {print (b && b < o && o < c) ? "yes" : "no"}' "$doc97B")" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/p97/DEMO-nextleg-${today}A-chief.md" "$(token_of "$out97")" >/dev/null 2>&1
out97n="$(chief new --bucket p97none)"
mkdir -p "$cfg97/projects/-fixture/0a1b2c3d-4e5f-4a6b-8c7d-000000000000"
: > "$cfg97/projects/-fixture/0a1b2c3d-4e5f-4a6b-8c7d-000000000000.jsonl"
CLAUDE_CONFIG_DIR="$cfg97" CLAUDE_CODE_SESSION_ID="0a1b2c3d-4e5f-4a6b-8c7d-000000000000" chief next --bucket p97none >/dev/null 2>&1
check "97 a session with no judge child says none owed" "$(grep -c '^JUDGE-OWED: none$' "$root/tester/p97none/DEMO-nextleg-${today}B-chief.md")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/p97none/DEMO-nextleg-${today}A-chief.md" "$(token_of "$out97n")" >/dev/null 2>&1

owe="$fixture_repo/scripts/handover/chief-kit/owe.sh"
export OWED_SHIFT_SECS=21600
ow_add() { OWE_NOW_EPOCH="$(( $(date +%s) - $2 ))" bash "$owe" add --bucket "$root/tester/$1" --chief ZZ --kind "$3" --text "$4" >/dev/null; }
ow_handoff() { printf '%s' "$root/tester/$1/DEMO-nextleg-${today}B-chief-HANDOFF.md"; }
ow_plain1=' || (XA 02:1xZ; MERGED 5001) 5051 echo foxtrot'
ow_owed=' || (XB 03:1xZ; MERGED 5002) 5052 the lost proof ticket is owed'
ow_hold=' || (XC 04:1xZ; MERGED 5003) 5053 charlie HOLD until 9001'
ow_plain2=' || (XD 05:1xZ; MERGED 5004) 5054 golf hotel'
ow_file=' || prior XE queue: (XE 06:5xZ; READY 5005) 5055 delta to file after the merge'
mkq own10006a "$q_new$ow_plain1$ow_owed$ow_hold$ow_plain2$ow_file"; run91 own10006a
check "10006 a queue with owed, HOLD and to-file segments: next exits 0" "$rc91" "0"
check "10006 the owed, HOLD and to-file segments stay on the live queue: line, the plain ones move" \
    "$(sed -n 's/^queue: //p' "$root/tester/own10006a/DEMO-nextleg-${today}C-chief.md")" "$q_new$ow_owed$ow_hold$ow_file || older segments of this line: specs/decisions/chief-history-$today.md"
printf '## queue: older segments, trimmed by chief.sh next from DEMO-nextleg-%sB-chief\n\n%s\n\n' "$today" "$ow_plain1$ow_plain2" > "$tmp/own10006a.want-hist"
check "10006 the history file holds the plain segments, byte for byte, and no owed one" "$(cmp -s "$tmp/own10006a.want-hist" "$root/tester/own10006a/specs/decisions/chief-history-$today.md" && echo same || echo differs)" "same"
mkq own10006b "$q_new$ow_owed$ow_hold"; run91 own10006b
check "10006 a queue whose older segments are all owed is seeded whole" "$(sed -n 's/^queue: //p' "$root/tester/own10006b/DEMO-nextleg-${today}C-chief.md")" "$q_new$ow_owed$ow_hold"
check "10006 and no history file is written for it" "$([ -f "$root/tester/own10006b/specs/decisions/chief-history-$today.md" ] && echo yes || echo no)" "no"

mkq own10006c "$q_new"
ow_add own10006c 25200 ticket 'file the fold bug'
ow_add own10006c 3600 ticket 'file the young bug'
ow_add own10006c 36000 proof 'run the live succession'
run91 own10006c
check "10006 a ticket row with no key past one shift refuses next (exit 9)" "$rc91" "9"
check "10006 the refusal names the stale row and its text" "$(printf '%s\n' "$out91" | grep -c 'o1 (chief ZZ, 7 h): file the fold bug')" "1"
check "10006 the refusal does not name the young ticket row or the old proof row" "$(printf '%s\n' "$out91" | grep -cE 'young bug|live succession')" "0"
check "10006 the refusal names the close command" "$(printf '%s\n' "$out91" | grep -c 'owe.sh close --bucket .* --id <id> --key <KEY>')" "1"
check "10006 the refusal writes no HANDOFF" "$([ -f "$(ow_handoff own10006c)" ] && echo yes || echo no)" "no"
bash "$owe" close --bucket "$root/tester/own10006c" --id o1 --key DEMO-77 >/dev/null
run91 own10006c
check "10006 closing the stale ticket row with a key lets next through" "$rc91" "0"
check "10006 the HANDOFF has one Owed section" "$(grep -c '^## Owed$' "$(ow_handoff own10006c)")" "1"
check "10006 the HANDOFF lists the open ticket row" "$(grep -c '^- o2 ticket, owed since .* by ZZ: file the young bug$' "$(ow_handoff own10006c)")" "1"
check "10006 the HANDOFF lists the open proof row" "$(grep -c '^- o3 proof, owed since .* by ZZ: run the live succession$' "$(ow_handoff own10006c)")" "1"
check "10006 the HANDOFF does not list the closed row" "$(grep -c 'file the fold bug' "$(ow_handoff own10006c)")" "0"
mkq own10006d "$q_new"
ow_add own10006d 3600 ticket 'file the young bug'
OWED_SHIFT_SECS=60 run91 own10006d
check "10006 OWED_SHIFT_SECS sets the shift: a one-hour row is past a one-minute shift (exit 9)" "$rc91" "9"
OWED_SHIFT_SECS=0090 run91 own10006d
check "10006 a zero-padded OWED_SHIFT_SECS reads as decimal, not octal (exit 9, not an arithmetic error)" "$rc91/$(printf '%s\n' "$out91" | grep -c 'no key after 0 h:')" "9/1"
mkq own10006e "$q_new"; run91 own10006e
check "10006 a bucket with no ledger hands over and has no Owed section" "$rc91/$(grep -c '^## Owed' "$(ow_handoff own10006e)")" "0/0"
mkq own10006f "$q_new"
printf '%s\n' 'not json' > "$root/tester/own10006f/owed.jsonl"; run91 own10006f
check "10006 an unreadable ledger does not refuse next" "$rc91" "0"
check "10006 an unreadable ledger is said on stderr" "$(printf '%s\n' "$out91" | grep -c 'owed ledger .* is unreadable')" "1"
check "10006 an unreadable ledger is said in the HANDOFF" "$(grep -c 'owed.jsonl could not be read' "$(ow_handoff own10006f)")" "1"

sx_live='- 10:10 SILENT-ACT N1 live-silent (pid 4, never ended) owed=o3 last="the hook table is stale; run bash fix.sh" silent=95m signal=capped-waker'
sx_doc() { printf '%s' "$root/tester/$1/DEMO-nextleg-${today}B-chief.md"; }
mkq own11528a "$q_new"; printf '%s\n' "$sx_live" >> "$(sx_doc own11528a)"; run91 own11528a
check "11528 a live-silent worker with no act recorded refuses next (exit 12)" "$rc91" "12"
check "11528 the refusal names the worker and its last words" "$(printf '%s\n' "$out91" | grep -c 'silent-owed N1 .*the hook table is stale; run bash fix.sh')" "1"
check "11528 the refusal names the bullet that records the act" "$(printf '%s\n' "$out91" | grep -cF 'SILENT-ACTED N1 unblocked|relaunched|closed')" "1"
check "11528 the refusal writes no HANDOFF" "$([ -f "$(ow_handoff own11528a)" ] && echo yes || echo no)" "no"
printf '%s\n' '- 10:30 SILENT-ACTED N1 unblocked: ran fix.sh from the chief session' >> "$(sx_doc own11528a)"; run91 own11528a
check "11528 a SILENT-ACTED bullet for the worker lets next through" "$rc91" "0"
mkq own11528b "$q_new"
printf '%s\n' '- 10:10 SILENT-ACT N1 nudged silent=50m signal=capped-waker' '- 10:11 SILENT-ACT N1 relaunched silent=95m signal=capped-waker' >> "$(sx_doc own11528b)"; run91 own11528b
check "11528 a nudge or a relaunch is not a live-silent worker: next is not refused" "$rc91" "0"
mkq own11528c "$q_new"; printf '%s\n' "$sx_live" '- 10:30 SILENT-ACTED N2 unblocked: another worker' >> "$(sx_doc own11528c)"; run91 own11528c
check "11528 another worker's act leaves the refusal in place (exit 12)" "$rc91" "12"

ru_notes="$tmp/open-notes-11794.sh"
printf '#!/usr/bin/env bash\nprintf "NOTE\\tDEMO-9301\\t/x/DEMO-9301-N9-thing-RESUME.md\\t2026-11-20T08:00:00Z\\tstatus=To Do\\torig=-\\n# open-notes: complete n=1 unverified=0 merge_hidden=0 mirror_cursor_age_min=0\\n"\n' > "$ru_notes"
mkq own11794a "$q_new"; printf '{"workers":[]}\n' > "$root/tester/own11794a/DEMO-nextleg-${today}B-chief.fleet.json"
CHIEF_OPEN_NOTES="$ru_notes" run91 own11794a
check "11794 an open RESUME doc with no wake refuses next (exit 13)" "$rc91" "13"
check "11794 the refusal names the key and the resume doc" "$(printf '%s\n' "$out91" | grep -c 'resume-unowned DEMO-9301 /x/DEMO-9301-N9-thing-RESUME.md ')" "1"
check "11794 the refusal writes no HANDOFF" "$([ -f "$(ow_handoff own11794a)" ] && echo yes || echo no)" "no"
printf '%s\n' '- 10:40 pool-disposition: DEMO-9301 hold waits on PR 555 wake=pr:555' >> "$(sx_doc own11794a)"
CHIEF_OPEN_NOTES="$ru_notes" run91 own11794a
check "11794 a pool-disposition line outside the Live state leaves the refusal in place (exit 13)" "$rc91" "13"
awk '{ print } $0 == "decisions: (46) other ruling" { print "pool-disposition: DEMO-9301 hold waits on PR 555 wake=pr:555" }' "$(sx_doc own11794a)" > "$tmp/own11794a.doc" && mv "$tmp/own11794a.doc" "$(sx_doc own11794a)"
CHIEF_OPEN_NOTES="$ru_notes" run91 own11794a
check "11794 a Live state pool-disposition wake for the key lets next through" "$rc91" "0"

sr_template="$fixture_repo/docs/handover/standing-rules-template.md"
sr_file="$root/tester/seedrules/specs/standing-rules.md"
sr_docA="$root/tester/seedrules/DEMO-nextleg-${today}A-chief.md"
sr_out="$(chief new --bucket seedrules 2>&1)"
HANDOVER_DIR="$root" bash "$QL" release "$sr_docA" "$(token_of "$sr_out")" >/dev/null 2>&1
check "standing rules: a first chief start on an empty bucket seeds the file from the template" \
    "$([ -f "$sr_template" ] && cmp -s "$sr_template" "$sr_file" && echo seeded)" "seeded"
check "standing rules: the new chief doc names the station's standing-rules file" \
    "$(grep -cF "$sr_file" "$sr_docA" 2>/dev/null | awk '{ print ($1 > 0) ? "named" : "absent" }')" "named"
printf '%s\n' '# Standing rules' '1. A rule the chief wrote by hand.' > "$sr_file" 2>/dev/null
sr_before="$(cksum < "$sr_file" 2>/dev/null)"
sr_out="$(chief new --bucket seedrules 2>&1)"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/seedrules/DEMO-nextleg-${today}B-chief.md" "$(token_of "$sr_out")" >/dev/null 2>&1
check "standing rules: a second chief start leaves a hand-edited file byte-identical" \
    "$(cksum < "$sr_file" 2>/dev/null)" "$sr_before"
sr_fail_file="$root/tester/seedfail/specs/standing-rules.md"
chmod 000 "$sr_template"
sr_out="$(chief new --bucket seedfail 2>&1)"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/seedfail/DEMO-nextleg-${today}A-chief.md" "$(token_of "$sr_out")" >/dev/null 2>&1
chmod 644 "$sr_template"
check "standing rules: a failed seed leaves no partial file behind" \
    "$([ -e "$sr_fail_file" ] && echo partial || echo absent)" "absent"
sr_out="$(chief new --bucket seedfail 2>&1)"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/seedfail/DEMO-nextleg-${today}B-chief.md" "$(token_of "$sr_out")" >/dev/null 2>&1
check "standing rules: the next chief start after a failed seed seeds the full file" \
    "$(cmp -s "$sr_template" "$sr_fail_file" && echo seeded)" "seeded"
station_private_hits() {
    [ -f "$1" ] || { echo missing; return; }
    { grep -iE '/home/|/Users/|\baccounts? [A-D]\b|\b[A-Z][A-Z0-9]+-[0-9]+\b' "$1"; leak_scan "$1"; } | grep -c .
}
check "standing rules: the shipped template carries no station path, account letter or ticket id" \
    "$(station_private_hits "$REPO_REAL/docs/handover/standing-rules-template.md")" "0"
sr_planted="$tmp/standing-rules-planted.md"
cp "$REPO_REAL/docs/handover/standing-rules-template.md" "$sr_planted" 2>/dev/null || : > "$sr_planted"
printf '%s\n' 'Read /home/fixture/notes.md first.' 'Route paid calls to account A.' >> "$sr_planted"
check "standing rules: control: a planted home path and account letter make the same check fail" \
    "$(station_private_hits "$sr_planted")" "2"

out10906="$(chief new --bucket ren10906 --name recovery-chief)"
tok10906="$(token_of "$out10906")"
pred10906="$root/tester/ren10906/DEMO-nextleg-${today}A-recovery-chief.md"
succ10906="$root/tester/ren10906/DEMO-nextleg-${today}B-v113-chief.md"
printf '{"schema":1,"workers":["/x/worker10906.md"]}\n' > "${pred10906%.md}.fleet.json"
rc10906=0
chief next --bucket ren10906 --name v113-chief --doc "$pred10906" >"$tmp/ren10906.out" 2>&1 || rc10906=$?
check "10906 next --name <new>-chief with an old-name --doc exits 0" "$rc10906" "0"
check "10906 the successor doc takes the new name" "$([ -f "$succ10906" ] && echo yes || echo no)" "yes"
check "10906 the manifest is carried from the predecessor's real path" "$(jq -c 'del(.carried_from, .carried_at)' "${succ10906%.md}.fleet.json" 2>/dev/null)" '{"schema":1,"workers":["/x/worker10906.md"]}'
check "10906 the HANDOFF is written beside the predecessor's real stem" "$([ -f "$root/tester/ren10906/DEMO-nextleg-${today}A-recovery-chief-HANDOFF.md" ] && echo yes || echo no)" "yes"
check "10906 the successor doc names the predecessor's real doc" "$(grep -cF 'DEMO-nextleg-'"${today}"'A-recovery-chief.md' "$succ10906" 2>/dev/null | awk '{print ($1>0)?"yes":"no"}')" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$pred10906" "$tok10906" >/dev/null 2>&1
out10906b="$(chief new --bucket same10906)"
tok10906b="$(token_of "$out10906b")"
chief next --bucket same10906 >/dev/null 2>&1
check "10906 a same-name next still writes the B doc under the same name" "$([ -f "$root/tester/same10906/DEMO-nextleg-${today}B-chief.md" ] && echo yes || echo no)" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/same10906/DEMO-nextleg-${today}A-chief.md" "$tok10906b" >/dev/null 2>&1
out10906c="$(chief new --bucket pfx10906 --name night-chief)"
tok10906c="$(token_of "$out10906c")"
chief next --bucket pfx10906 --prefix OTH69 --doc "$root/tester/pfx10906/DEMO-nextleg-${today}A-night-chief.md" >/dev/null 2>&1
check "10906 no --name and a --doc under another prefix keeps the doc's chain name" "$([ -f "$root/tester/pfx10906/OTH69-nextleg-${today}B-night-chief.md" ] && echo yes || echo no)" "yes"
check "10906 no --name and a --doc under another prefix never mints a bare chief successor" "$([ -f "$root/tester/pfx10906/OTH69-nextleg-${today}B-chief.md" ] && echo yes || echo no)" "no"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/pfx10906/DEMO-nextleg-${today}A-night-chief.md" "$tok10906c" >/dev/null 2>&1

mk10906lean() {
    local b="$1" nm="$2" d
    tok10906lean="$(token_of "$(chief new --bucket "$b" --name "$nm")")"
    d="$root/tester/$b/DEMO-nextleg-${today}A-$nm.md"
    L_dir='In work: the kept ruling.



Second kept ruling.

OPERATOR 2026-11-22 03:20Z (not marked binding): "scale in waves". Wave 1 is about 13 live workers.

RECOVERY ADMINISTRATION ONLY, WITH NAMED EXISTING-WORKER SUPERVISION. The old recovery rule.' \
    L_go='5856:aaaaaaa (CB ordinary, earlier 2 workers approved, earlier 13:00 UTC); earlier 5764:bbbbbbb (BJ trust-reviewed)' \
    awk '
        $0 == "## Current direction" { print; print ""; print ENVIRON["L_dir"]; print ""; skip = 1; next }
        skip && /^## / { skip = 0 }
        skip { next }
        /^last GO: / { print "last GO: " ENVIRON["L_go"]; next }
        { print }' "$d" > "$d.lean" && mv "$d.lean" "$d"
    lean10906doc="$d"
}
mk10906lean lean10906 recovery-chief
lean10906rc=0
chief next --bucket lean10906 --name v113-chief --doc "$lean10906doc" >"$tmp/lean10906.out" 2>&1 || lean10906rc=$?
check "10906 renamed: next exits 0" "$lean10906rc" "0"
lean10906succ="$root/tester/lean10906/DEMO-nextleg-${today}B-v113-chief.md"
lean10906dir="$(awk '$0 == "## Current direction" { f = 1; next } f && /^## / { exit } f' "$lean10906succ" 2>/dev/null)"
check "10906 renamed: the kept ruling stays in the Current direction" "$(printf '%s\n' "$lean10906dir" | grep -cF 'In work: the kept ruling.')" "1"
check "10906 renamed: the blank lines between two kept paragraphs are kept" "$(printf '%s\n' "$lean10906dir" | awk '/^In work: the kept ruling/ { a = NR } /^Second kept ruling/ { b = NR } END { print b - a }')" "4"
check "10906 renamed: the RECOVERY ADMINISTRATION ONLY paragraph is left out of the Current direction" "$(printf '%s\n' "$lean10906dir" | grep -cF 'RECOVERY ADMINISTRATION ONLY')" "0"
check "10906 renamed: the 11-22 wave-scaling paragraph is left out of the Current direction" "$(printf '%s\n' "$lean10906dir" | grep -cF 'OPERATOR 2026-11-22 03:20Z')" "0"
check "10906 renamed: the left-out paragraphs are kept in the history file" "$(cat "$root"/tester/lean10906/specs/decisions/chief-history-*.md 2>/dev/null | grep -cF -e 'RECOVERY ADMINISTRATION ONLY' -e 'OPERATOR 2026-11-22 03:20Z')" "2"
check "10906 renamed: last GO carries only the newest entry" "$(grep -m1 '^last GO: ' "$lean10906succ" 2>/dev/null)" "last GO: 5856:aaaaaaa (CB ordinary, earlier 2 workers approved, earlier 13:00 UTC)"
HANDOVER_DIR="$root" bash "$QL" release "$lean10906doc" "$tok10906lean" >/dev/null 2>&1
mk10906lean same10906lean chief
same10906rc=0
chief next --bucket same10906lean --doc "$lean10906doc" >"$tmp/same10906lean.out" 2>&1 || same10906rc=$?
check "10906 same-name: next exits 0" "$same10906rc" "0"
same10906succ="$root/tester/same10906lean/DEMO-nextleg-${today}B-chief.md"
same10906dir="$(awk '$0 == "## Current direction" { f = 1; next } f && /^## / { exit } f' "$same10906succ" 2>/dev/null)"
check "10906 same-name: both superseded paragraphs are still carried" "$(printf '%s\n' "$same10906dir" | grep -cF -e 'RECOVERY ADMINISTRATION ONLY' -e 'OPERATOR 2026-11-22 03:20Z')" "2"
check "10906 same-name: last GO is carried as written" "$(grep -m1 '^last GO: ' "$same10906succ" 2>/dev/null)" "last GO: 5856:aaaaaaa (CB ordinary, earlier 2 workers approved, earlier 13:00 UTC); earlier 5764:bbbbbbb (BJ trust-reviewed)"
HANDOVER_DIR="$root" bash "$QL" release "$lean10906doc" "$tok10906lean" >/dev/null 2>&1


mk10877() {
    local b="$1" i w rows="" t
    T10877=""
    A10877="$root/tester/$b/DEMO-nextleg-${today}A-chief.md"
    W10877="$root/tester/$b"
    TA10877="$(token_of "$(chief new --bucket "$b")")"
    for i in 1 2 3 4 5 6 7; do
        w="$W10877/DEMO-$i-N$i-worker.md"
        printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' > "$w"
        t="$(token_of "$(HANDOVER_DIR="$root" bash "$QL" acquire "$w" 2>/dev/null)")"
        T10877="$T10877 $w=$t"
        [ "$i" -gt 5 ] || rows="$rows{\"label\":\"N$i\",\"doc\":\"$w\"},"
    done
    printf '%s\n' '# worker' '## Results' '- 09:00 LIVE — fixture' '- 09:30 WRAPPED — PR 77 merged later' > "$W10877/DEMO-9-N9-worker.md"
    printf '%s\n' '# resume brief' > "$W10877/DEMO-9-N9-worker-RESUME.md"
    rows="$rows{\"label\":\"N9\",\"doc\":\"$W10877/DEMO-9-N9-worker.md\"}"
    printf '{"schema":1,"workers":[%s]}\n' "$rows" > "${A10877%.md}.fleet.json"
    awk '/^workers:/ { print "workers: `N1:nonce-1:lock-1:11` `N2:nonce-2:lock-2:22`"; next } { print }' "$A10877" > "$A10877.new" && mv "$A10877.new" "$A10877"
}
rel10877() {
    local pair
    for pair in $T10877; do HANDOVER_DIR="$root" bash "$QL" release "${pair%%=*}" "${pair#*=}" >/dev/null 2>&1; done
    HANDOVER_DIR="$root" bash "$QL" release "$A10877" "$TA10877" >/dev/null 2>&1
}
printf '#!/usr/bin/env bash\necho "#77 [DEMO-9] the wrapped worker pr (fix/demo-9-thing)"\necho "#78 [DEMO-1] the live worker pr (fix/demo-1-thing)"\n' > "$tmp/prs10877.sh"
mk10877 m10877
B10877="$root/tester/m10877dst/DEMO-nextleg-${today}B-chief.md"
rc10877=0
printf '#!/usr/bin/%s\nprintf "NOTE\\tDEMO-9\\t%s\\t2026-11-26T00:00:00Z\\tstatus=To Do\\torig=-\\n"\necho "# open-notes: complete n=1 unverified=0 merge_hidden=0 mirror_cursor_age_min=0"\n' env "$W10877/DEMO-9-N9-worker-RESUME.md" > "$tmp/notes10877.sh"
printf '[{"number":77,"headRefName":"fix/demo-9-thing","headRefOid":"%040d","isDraft":false,"isCrossRepository":false,"baseRefName":"main"},{"number":78,"headRefName":"fix/demo-1-thing","headRefOid":"%040d","isDraft":false,"isCrossRepository":false,"baseRefName":"main"}]\n' 7 8 > "$tmp/prs10877.json"
CHIEF_DUTY_SWEEP_PRS="$tmp/prs10877.json" CHIEF_OPEN_NOTES="$tmp/notes10877.sh" HANDOFF_FACTS_PRS="$tmp/prs10877.sh" chief next --bucket m10877dst --doc "$A10877" >"$tmp/m10877.out" 2>"$tmp/m10877.err" || rc10877=$?
check "10877 next with 2 of 7 workers on the line exits 0" "$rc10877" "0"
live10877="$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f' "$B10877" 2>/dev/null)"
for i in 1 2 3 4 5 6 7; do
    check "10877 the successor workers: line lists N$i" "$(printf '%s\n' "$live10877" | grep -c "^workers:.*\`N$i:")" "1"
done
# shellcheck disable=SC2016  # the backticks are literal span delimiters
check "10877 the predecessor's own spans are kept as written" "$(printf '%s\n' "$live10877" | grep -c '`N1:nonce-1:lock-1:11` `N2:nonce-2:lock-2:22`')" "1"
check "10877 a worker the line lacked is listed with no nonce, never an invented one" "$(printf '%s\n' "$live10877" | grep -c '`N3:NONCE-UNKNOWN:')" "1"
must10877="$(awk '$0 == "## Must disposition" { f = 1; next } f && /^## / { exit } f' "$B10877" 2>/dev/null)"
check "10877 the successor doc has a Must disposition section" "$(grep -c '^## Must disposition$' "$B10877" 2>/dev/null)" "1"
check "10877 Must disposition lists the RESUME doc of the wrapped worker" "$(printf '%s\n' "$must10877" | grep -c 'DEMO-9-N9-worker-RESUME.md')" "1"
check "10877 Must disposition lists the open PR of the wrapped worker" "$(printf '%s\n' "$must10877" | grep -c 'PR #77')" "1"
check "10877 Must disposition leaves out the open PR of a live worker" "$(printf '%s\n' "$must10877" | grep -c 'PR #78')" "0"
check "10877 next retires the dead manifest row from the successor manifest" "$(jq -r '[.workers[].label] | join(",")' "${B10877%.md}.fleet.json" 2>/dev/null)" "N1,N2,N3,N4,N5"
check "10877 next leaves no carried row in the predecessor manifest" "$(jq -er '[.workers[].label] | "labels=" + join(",")' "${A10877%.md}.fleet.json" 2>/dev/null)" "labels="
check "10877 next retires the dead manifest row from the predecessor's moved rows" "$(jq -r '[.workers[].label] | join(",")' "${A10877%.md}.fleet.moved.json" 2>/dev/null)" "N1,N2,N3,N4,N5"
h10877="$root/tester/m10877/DEMO-nextleg-${today}A-chief-HANDOFF.md"
check "10877 the HANDOFF lists the two workers that hold a lock off the manifest" "$(grep -cE '^- N[67]: .*lock only' "$h10877")" "2"
rel10877
mk10877 d10877
rcd10877=0
CHIEF_SEED_TEST_DROP=N4 HANDOFF_FACTS_PRS="$tmp/prs10877.sh" chief next --bucket d10877dst --doc "$A10877" >"$tmp/d10877.out" 2>"$tmp/d10877.err" || rcd10877=$?
check "10877 a forced drop of a live worker exits non-zero" "$([ "$rcd10877" -ne 0 ] && echo refused || echo "rc=$rcd10877")" "refused"
check "10877 the forced-drop refusal names the worker" "$(grep -c 'N4' "$tmp/d10877.err")" "1"
check "10877 a forced drop leaves no successor doc" "$([ -e "$root/tester/d10877dst/DEMO-nextleg-${today}B-chief.md" ] && echo yes || echo no)" "no"
check "10877 a forced drop retires no manifest row" "$(jq -r '[.workers[].label] | join(",")' "${A10877%.md}.fleet.json" 2>/dev/null)" "N1,N2,N3,N4,N5,N9"
rel10877
mk10877 o10877
HANDOFF_BUDGET_BYTES=1000 HANDOFF_FACTS_PRS="$tmp/prs10877.sh" chief next --bucket o10877dst --doc "$A10877" >/dev/null 2>&1
ho10877="$root/tester/o10877/DEMO-nextleg-${today}A-chief-HANDOFF.md"
check "10877 an over-budget HANDOFF still prints every worker row" "$(grep -cE '^- N[1-5]: ' "$ho10877")" "5"
check "10877 an over-budget HANDOFF still prints every open-PR row" "$(grep -cE '^#7[78] ' "$ho10877")" "2"
check "10877 an over-budget HANDOFF no longer points the worker rows at a command" "$(grep -c 'over the HANDOFF size budget — run: bash .*handoff-facts.sh workers' "$ho10877")" "0"
rel10877

mir10877="$tmp/mirror10877"; mkdir -p "$mir10877"
printf '{"lastSync":"2026-11-24T00:00:00.000Z"}\n' > "$mir10877/.cursor.json"
mk_mirror10877() {
    printf '%s\n' '---' "key: \"$1\"" 'type: "Task"' 'status: "To Do"' 'statusCategory: "To Do"' 'priority: "High"' "labels: $3" 'fixVersions: ["v1.1.3"]' "created: \"$2T10:00:00.000+0100\"" '---' '' "# $1: the $1 ticket" > "$mir10877/$1.md"
}
mk_mirror10877 DEMO-31 "$today" '["operator-directed","standalone"]'
mk_mirror10877 DEMO-32 2020-01-01 '["operator-directed"]'
mk_mirror10877 DEMO-33 "$today" '["standalone"]'
printf '#!/usr/bin/env bash\nprintf "RESUME\\tDEMO-40\\tIn Progress, no worker\\n"\n' > "$tmp/resume-rows10877.sh"
tokq10877="$(token_of "$(chief new --bucket q10877)")"
Aq10877="$root/tester/q10877/DEMO-nextleg-${today}A-chief.md"
awk '/^priority:/ { next } /^board:/ { print "priority: DEMO-5"; print "focus-version: v1.1.3" } { print }' "$Aq10877" > "$Aq10877.new" && mv "$Aq10877.new" "$Aq10877"
NEXT_DISPATCH_MIRROR="$mir10877" CHIEF_MUST_RESUME_ROWS="$tmp/resume-rows10877.sh" chief next --bucket q10877dst --doc "$Aq10877" >/dev/null 2>&1
Bq10877="$root/tester/q10877dst/DEMO-nextleg-${today}B-chief.md"
mustq10877="$(awk '$0 == "## Must disposition" { f = 1; next } f && /^## / { exit } f' "$Bq10877" 2>/dev/null)"
check "10877 the priority: line starts with the operator-directed ticket filed this shift" "$(grep -c '^priority: DEMO-31 | DEMO-5$' "$Bq10877")" "1"
check "10877 an operator-directed ticket filed long ago and never named is not put on the priority: line" "$(grep '^priority:' "$Bq10877" | grep -c 'DEMO-32')" "0"
check "10877 Must disposition lists the operator-directed To Do ticket with no worker" "$(printf '%s\n' "$mustq10877" | grep -c 'operator-directed DEMO-31 ')" "1"
check "10877 Must disposition lists every operator-directed To Do ticket of the focus version" "$(printf '%s\n' "$mustq10877" | grep -c 'operator-directed DEMO-32 ')" "1"
check "10877 Must disposition leaves out a ticket without the operator-directed label" "$(printf '%s\n' "$mustq10877" | grep -c 'DEMO-33')" "0"
check "10877 Must disposition lists the RESUME row of a ticket with no worker" "$(printf '%s\n' "$mustq10877" | grep -c 'RESUME row DEMO-40 In Progress, no worker')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$Aq10877" "$tokq10877" >/dev/null 2>&1
tokk10877="$(token_of "$(chief new --bucket k10877)")"
Ak10877="$root/tester/k10877/DEMO-nextleg-${today}A-chief.md"
printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' '- 10:30 BLOCKED — waits on the chief' > "$root/tester/k10877/DEMO-51-N51-worker.md"
printf '{"schema":1,"workers":[{"label":"N51","doc":"%s"}]}\n' "$root/tester/k10877/DEMO-51-N51-worker.md" > "${Ak10877%.md}.fleet.json"
chief next --bucket k10877dst --doc "$Ak10877" >/dev/null 2>&1
check "10877 a worker with a BLOCKED bullet and no lock keeps its manifest row" "$(jq -r '[.workers[].label] | join(",")' "$root/tester/k10877dst/DEMO-nextleg-${today}B-chief.fleet.json" 2>/dev/null)" "N51"
HANDOVER_DIR="$root" bash "$QL" release "$Ak10877" "$tokk10877" >/dev/null 2>&1

check "10877 Must disposition no longer promises a tick listing" "$(grep -c 'The tick lists a row' "$B10877")" "0"
check "10877 Must disposition says the Jira mirror is unavailable when it holds no file" "$(printf '%s\n' "$must10877" | grep -c 'operator-directed tickets unavailable')" "1"
tokc10877="$(token_of "$(chief new --bucket c10877)")"
Ac10877="$root/tester/c10877/DEMO-nextleg-${today}A-chief.md"
Wc10877="$root/tester/c10877"
for i in 1 2; do
    printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' > "$Wc10877/DEMO-$i-N$i-worker.md"
    tokw10877[i]="$(token_of "$(HANDOVER_DIR="$root" bash "$QL" acquire "$Wc10877/DEMO-$i-N$i-worker.md" 2>/dev/null)")"
done
awk '/^workers:/ { print "workers: `N1:nonce-1:lock-1:11`"; next } { print }' "$Ac10877" > "$Ac10877.new" && mv "$Ac10877.new" "$Ac10877"
printf '#!/usr/bin/env bash\nexit 3\n' > "$tmp/resume-fail10877.sh"
mkdir -p "$root/.locks/queue/zz-bad10877.lock"
printf '{not json\n' > "$root/.locks/queue/zz-bad10877.lock/owner.json"
printf '%s\n' '# resume brief' > "$Wc10877/DEMO-7-N7-worker-RESUME.md"
printf '#!/usr/bin/env bash\nprintf "NOTE\\tDEMO-7\\t%s\\t2026-11-26T00:00:00Z\\tstatus=To Do\\torig=-\\n"\necho "# open-notes: incomplete locks-unknown n=1 unverified=0 merge_hidden=0 mirror_cursor_age_min=0"\n' "$Wc10877/DEMO-7-N7-worker-RESUME.md" > "$tmp/notes-locks10877.sh"
CHIEF_OPEN_NOTES="$tmp/notes-locks10877.sh" CHIEF_MUST_RESUME_ROWS="$tmp/resume-fail10877.sh" chief next --bucket c10877dst --doc "$root/tester/c10877/../c10877/DEMO-nextleg-${today}A-chief.md" >/dev/null 2>&1
rm -rf "$root/.locks/queue/zz-bad10877.lock"
Bc10877="$root/tester/c10877dst/DEMO-nextleg-${today}B-chief.md"
livec10877="$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f' "$Bc10877" 2>/dev/null)"
mustc10877="$(awk '$0 == "## Must disposition" { f = 1; next } f && /^## / { exit } f' "$Bc10877" 2>/dev/null)"
check "10877 a doc named by a path with a dot-dot segment still sweeps the bucket's locks" "$(printf '%s\n' "$livec10877" | grep -c '`N2:NONCE-UNKNOWN:')" "1"
check "10877 a failed RESUME-row read puts a row naming the failure in Must disposition" "$(printf '%s\n' "$mustc10877" | grep -c 'RESUME rows unavailable.*exited 3')" "1"
check "10877 the unavailable RESUME rows row names the command to re-run" "$(printf '%s\n' "$mustc10877" | grep -c 'next-dispatchable.sh --resume-only')" "1"
check "10877 an unreadable lock owner file puts a row in Must disposition" "$(printf '%s\n' "$mustc10877" | grep -c 'zz-bad10877 has no readable owner file')" "1"
check "10877 an unknown lock state is said as an incomplete read, never as a doc with no worker" "$(printf '%s\n' "$mustc10877" | grep -c 'RESUME docs incomplete (locks-unknown)')" "1"
check "10877 an unknown lock state tells the chief not to relaunch until a complete read" "$(printf '%s\n' "$mustc10877" | grep -c 'do not relaunch until a complete read')" "1"
for i in 1 2; do HANDOVER_DIR="$root" bash "$QL" release "$Wc10877/DEMO-$i-N$i-worker.md" "${tokw10877[i]}" >/dev/null 2>&1; done
HANDOVER_DIR="$root" bash "$QL" release "$Ac10877" "$tokc10877" >/dev/null 2>&1

tab11333="$(printf '\t')"
iso_ago11333() { date -u -d "$1 hours ago" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -v-"$1"H '+%Y-%m-%dT%H:%M:%SZ'; }  # gnu-ok: GNU date -d is paired with BSD date -v on this line
seam11333() { { printf '#!/usr/bin/env bash\ncat <<'"'"'SEAM_EOF'"'"'\n'; printf '%b\n' "$2"; printf 'SEAM_EOF\n'; } > "$1"; }
must11333() {
    local tag="$1" seam="$2" tok A B
    mkdir -p "$root/tester/$tag"
    tok="$(token_of "$(chief new --bucket "$tag")")"
    A="$root/tester/$tag/DEMO-nextleg-${today}A-chief.md"
    CHIEF_OPEN_NOTES="$seam" chief next --bucket "${tag}dst" --doc "$A" >/dev/null 2>&1
    B="$root/tester/${tag}dst/DEMO-nextleg-${today}B-chief.md"
    check "11333 $tag chief next wrote the successor doc" "$([ -f "$B" ] && echo yes || echo no)" "yes"
    MUST11333="$(awk '$0 == "## Must disposition" { f = 1; next } f && /^## / { exit } f' "$B" 2>/dev/null)"
    HANDOVER_DIR="$root" bash "$QL" release "$A" "$tok" >/dev/null 2>&1
}
trailer11333() { printf '# open-notes: complete n=%s unverified=%s merge_hidden=0 mirror_cursor_age_min=0' "$1" "$2"; }
t3h11333="$(iso_ago11333 3)"; t1h11333="$(iso_ago11333 1)"; t5h11333="$(iso_ago11333 5)"

bk11333="$root/tester/r1-11333"; mkdir -p "$bk11333"; printf '%s\n' '# resume brief' > "$bk11333/DEMO-41-N41-w-RESUME.md"
seam11333 "$tmp/n1-11333.sh" "NOTE\tDEMO-41\t$bk11333/DEMO-41-N41-w-RESUME.md\t$t3h11333\tstatus=In Progress\torig=-\n$(trailer11333 1 0)"
must11333 r1-11333 "$tmp/n1-11333.sh"
check "11333 an open note prints a RESUME doc row with its age from note_at" "$(printf '%s\n' "$MUST11333" | grep -c 'RESUME doc .*DEMO-41-N41-w-RESUME.md.*open 3 h')" "1"

bk11333="$root/tester/r2-11333"; mkdir -p "$bk11333"
seam11333 "$tmp/n2-11333.sh" "NOTE\tDEMO-42a\t$bk11333/DEMO-42a-N1-w-RESUME.md\t$t1h11333\tstatus=To Do\torig=-\nNOTE\tDEMO-42b\t$bk11333/DEMO-42b-N1-w-RESUME.md\t$t5h11333\tstatus=To Do\torig=-\n$(trailer11333 2 0)"
must11333 r2-11333 "$tmp/n2-11333.sh"
# shellcheck disable=SC2016  # the backticks are literal characters of the markdown code span
check "11333 two open notes print newest first" "$(printf '%s\n' "$MUST11333" | sed -n 's/^- RESUME doc `[^`]*\/\(DEMO-42[ab]\)-.*/\1/p' | tr '\n' ' ')" "DEMO-42a DEMO-42b "

bk11333="$root/tester/r3-11333"; mkdir -p "$bk11333"; printf '%s\n' '# resume brief' > "$bk11333/DEMO-43-N43-w-RESUME.md"
must11333 r3-11333 "$tmp/open-notes-none.sh"
check "11333 a bucket RESUME note the owner does not list prints no row" "$(printf '%s\n' "$MUST11333" | grep -c 'DEMO-43')" "0"

bk11333="$root/tester/r4-11333"; mkdir -p "$bk11333"
seam11333 "$tmp/n4-11333.sh" "NOTE\tDEMO-45a\t$bk11333/DEMO-45a-N1-w-RESUME.md\t$t1h11333\tstatus=To Do\torig=-\nNOTE\tDEMO-45b\t$bk11333/DEMO-45b-N1-w-RESUME.md\t$t3h11333\tstatus=To Do\torig=-\nNOTE\tDEMO-45c\t$bk11333/DEMO-45c-N1-w-RESUME.md\t$t5h11333\tstatus=To Do\torig=-\n# open-notes: incomplete locks-unknown n=3 unverified=0 merge_hidden=2 mirror_cursor_age_min=0"
CHIEF_MUST_CAP=1 must11333 r4-11333 "$tmp/n4-11333.sh"
rows4_11333="$(printf '%s\n' "$MUST11333" | grep '^- ')"
check "11333 the incomplete row is the first Must row" "$(printf '%s\n' "$rows4_11333" | sed -n 1p | grep -c 'RESUME docs incomplete (locks-unknown)')" "1"
check "11333 the incomplete row says not to relaunch until a complete read" "$(printf '%s\n' "$rows4_11333" | sed -n 1p | grep -c 'do not relaunch until a complete read')" "1"
check "11333 the incomplete row carries merge_hidden" "$(printf '%s\n' "$rows4_11333" | sed -n 1p | grep -c 'merge_hidden=2')" "1"
check "11333 one NOTE row follows under the cap" "$(printf '%s\n' "$rows4_11333" | sed -n 2p | grep -c 'RESUME doc .*DEMO-45a-N1-w-RESUME.md')" "1"
check "11333 the +N more row names the owner command with --mirror" "$(printf '%s\n' "$rows4_11333" | sed -n 3p | grep -c '+2 more open RESUME docs: list them with bash .*open-resume-notes.sh --bucket .* --mirror ')" "1"
check "11333 the +N more row carries merge_hidden" "$(printf '%s\n' "$rows4_11333" | sed -n 3p | grep -c 'merge_hidden=2')" "1"

bk11333="$root/tester/r5-11333"; mkdir -p "$bk11333"
seam11333 "$tmp/n5-11333.sh" "NOTE\tDEMO-46a\t$bk11333/DEMO-46a-N1-w-RESUME.md\t$t1h11333\tstatus=To Do\torig=-\nNOTE\tDEMO-46b\t$bk11333/DEMO-46b-N1-w-RESUME.md\t$t3h11333\tstatus=To Do\torig=-\nUNVERIFIED\tDEMO-44\t$bk11333/DEMO-44-N1-w-RESUME.md\t$t5h11333\treason=no-mirror-file\n$(trailer11333 2 1)"
CHIEF_MUST_CAP=1 must11333 r5-11333 "$tmp/n5-11333.sh"
check "11333 an UNVERIFIED row is printed outside the cap" "$(printf '%s\n' "$MUST11333" | grep -c 'ticket DEMO-44 not checked (no-mirror-file), check before relaunch')" "1"
check "11333 the cap still holds the NOTE rows to one" "$(printf '%s\n' "$MUST11333" | grep -c 'RESUME doc .*DEMO-46[ab]-N1-w-RESUME.md.*open')" "1"

vi11333=0
while IFS="$tab11333" read -r vname vexp vout; do
    [ -n "$vname" ] || continue
    vi11333=$((vi11333 + 1))
    bk11333="$root/tester/v$vi11333-11333"; mkdir -p "$bk11333"
    { printf '#!/usr/bin/env bash\ncat <<'"'"'SEAM_EOF'"'"'\n'; printf '%s\n' "${vout//\\n/$'\n'}"; printf 'SEAM_EOF\n'; } > "$tmp/v$vi11333-11333.sh"
    must11333 "v$vi11333-11333" "$tmp/v$vi11333-11333.sh"
    case "$vexp" in
        complete) check "11333 vector $vname reads as complete" "$(printf '%s\n' "$MUST11333" | grep -c 'RESUME docs incomplete')" "0" ;;
        incomplete:*) check "11333 vector $vname reads as incomplete (${vexp#incomplete:})" "$(printf '%s\n' "$MUST11333" | grep -c "RESUME docs incomplete (${vexp#incomplete:})")" "1" ;;
    esac
done < "$REPO_REAL/scripts/handover/chief-kit/fixtures/open-notes-trailers.tsv"
check "11333 the shared vector file holds eight vectors" "$vi11333" "8"

bk11333="$root/tester/r7-11333"; mkdir -p "$bk11333"
seam11333 "$tmp/n7-11333.sh" "NOTE\tDEMO-47\t$bk11333/DEMO-47-N1-w-RESUME.md\t$t1h11333\tstatus=To Do\torig=SEAMMARKER11333\n$(trailer11333 1 0)"
HIMMEL_TEST_FIXTURE='' must11333 r7-11333 "$tmp/n7-11333.sh"
check "11333 the CHIEF_OPEN_NOTES seam is ignored without HIMMEL_TEST_FIXTURE" "$(printf '%s\n' "$MUST11333" | grep -c 'DEMO-47')" "0"
check "11333 the real owner ran instead and said its read is incomplete" "$(printf '%s\n' "$MUST11333" | grep -c 'RESUME docs incomplete (mirror-unreadable)')" "1"

bk11333="$root/tester/r8-11333"; mkdir -p "$bk11333"
seam11333 "$tmp/n8-11333.sh" "NOTE\tDEMO-48\t$bk11333/DEMO-48-N1-w-RESUME.md\t$t1h11333\tstatus=To Do\torig=-\n# open-notes: incomplete mirror-stale n=1 unverified=0 merge_hidden=0 mirror_cursor_age_min=2000"
must11333 r8-11333 "$tmp/n8-11333.sh"
check "11333 a stale mirror tells the chief not to relaunch until a complete read" "$(printf '%s\n' "$MUST11333" | grep -c 'RESUME docs incomplete (mirror-stale).*do not relaunch until a complete read')" "1"

mirstale10877="$tmp/mirror-stale10877"; mkdir -p "$mirstale10877"
cp "$mir10877/DEMO-31.md" "$mirstale10877/DEMO-31.md"
printf '{"lastSync":"2026-11-20T00:00:00.000Z"}\n' > "$mirstale10877/.cursor.json"
touch -t "$(hours_ago95 72)" "$mirstale10877/.cursor.json"
tokm10877="$(token_of "$(chief new --bucket m2-10877)")"
Am210877="$root/tester/m2-10877/DEMO-nextleg-${today}A-chief.md"
NEXT_DISPATCH_MIRROR="$mirstale10877" chief next --bucket m2-10877dst --doc "$Am210877" >/dev/null 2>&1
mustm210877="$(awk '$0 == "## Must disposition" { f = 1; next } f && /^## / { exit } f' "$root/tester/m2-10877dst/DEMO-nextleg-${today}B-chief.md" 2>/dev/null)"
check "10877 a mirror whose sync stamp is old reads as unavailable although a ticket file is fresh" "$(printf '%s\n' "$mustm210877" | grep -c 'operator-directed tickets unavailable')" "1"
check "10877 a stale mirror lists no operator-directed ticket" "$(printf '%s\n' "$mustm210877" | grep -c 'operator-directed DEMO-31')" "0"
HANDOVER_DIR="$root" bash "$QL" release "$Am210877" "$tokm10877" >/dev/null 2>&1

tokl10877="$(token_of "$(chief new --bucket l10877)")"
Al10877="$root/tester/l10877/DEMO-nextleg-${today}A-chief.md"
wl10877="$root/tester/l10877/DEMO-21-N21-worker.md"
printf '%s\n' '# worker' '## Results' > "$wl10877"
printf '{"schema":1,"workers":[]}\n' > "${Al10877%.md}.fleet.json"
# shellcheck disable=SC2016
bash -c 'sleep 3; bash "$3" add "$2" "$4" --lane native >/dev/null 2>&1; :' headed-arm-worker.sh --fleet "${Al10877%.md}.fleet.json" "$REPO_REAL/scripts/handover/chief-kit/fleet-manifest.sh" "$wl10877" &
pidl10877=$!
rcl10877=0
CHIEF_NEXT_LAUNCH_WAIT=30 chief next --bucket l10877dst --doc "$Al10877" >"$tmp/l10877.out" 2>"$tmp/l10877.err" || rcl10877=$?
wait "$pidl10877" 2>/dev/null
Bl10877="$root/tester/l10877dst/DEMO-nextleg-${today}B-chief.md"
check "10877 next waits for a launch writing to the predecessor's manifest, then exits 0" "$rcl10877" "0"
check "10877 a row a launch adds while next runs is in the successor's manifest" "$(jq -r --arg d "$wl10877" '[.workers[] | select(.doc == $d)] | length' "${Bl10877%.md}.fleet.json" 2>/dev/null)" "1"
check "10877 the successor's manifest names the predecessor's it was copied from" "$(jq -r '.carried_from // ""' "${Bl10877%.md}.fleet.json" 2>/dev/null)" "${Al10877%.md}.fleet.json"
HANDOVER_DIR="$root" bash "$QL" release "$Al10877" "$tokl10877" >/dev/null 2>&1

tokr10877="$(token_of "$(chief new --bucket r10877)")"
Ar10877="$root/tester/r10877/DEMO-nextleg-${today}A-chief.md"
printf '{"schema":1,"workers":[]}\n' > "${Ar10877%.md}.fleet.json"
bash -c 'sleep 60; :' headed-arm-worker.sh --fleet "${Ar10877%.md}.fleet.json" &
pidr10877=$!
rcr10877=0
CHIEF_NEXT_LAUNCH_WAIT=1 chief next --bucket r10877dst --doc "$Ar10877" >/dev/null 2>"$tmp/r10877.err" || rcr10877=$?
kill "$pidr10877" 2>/dev/null; wait "$pidr10877" 2>/dev/null
check "10877 a launch still in flight past the wait refuses next with exit 10" "$rcr10877" "10"
check "10877 the refusal names the launcher's pid" "$(grep -c "launcher pid $pidr10877" "$tmp/r10877.err")" "1"
check "10877 a refused next leaves no successor doc" "$([ -e "$root/tester/r10877dst/DEMO-nextleg-${today}B-chief.md" ] && echo yes || echo no)" "no"
printf '{"schema":1,"workers":[{"label":"N22","doc":"%s/tester/r10877/DEMO-22-N22-worker.md","attempt":{"attempt_id":"a22","phase":"pending"}}]}\n' "$root" > "${Ar10877%.md}.fleet.json"
rcp10877=0
CHIEF_NEXT_LAUNCH_WAIT=1 chief next --bucket r10877dst --doc "$Ar10877" >/dev/null 2>"$tmp/p10877.err" || rcp10877=$?
check "10877 a manifest row with a pending launch attempt refuses next with exit 10" "$rcp10877" "10"
check "10877 the refusal names the pending row" "$(grep -c 'attempt pending: N22' "$tmp/p10877.err")" "1"
check "10877 the refusal points a dead launcher at the fleet-manifest.sh header" "$(grep -c "a dead launcher's attempt is settled by hand, see the fleet-manifest.sh header" "$tmp/p10877.err")" "1"
printf 'not json\n' > "${Ar10877%.md}.fleet.json"
rcu10877=0
CHIEF_NEXT_LAUNCH_WAIT=30 chief next --bucket r10877dst --doc "$Ar10877" >/dev/null 2>"$tmp/u10877.err" || rcu10877=$?
check "10877 an unreadable predecessor manifest refuses next with exit 10" "$rcu10877" "10"
check "10877 the refusal names the unreadable manifest" "$(grep -c "cannot read the fleet manifest ${Ar10877%.md}.fleet.json" "$tmp/u10877.err")" "1"
check "10877 an unreadable manifest refuses without waiting" "$(grep -c 'waiting up to' "$tmp/u10877.err")" "0"
HANDOVER_DIR="$root" bash "$QL" release "$Ar10877" "$tokr10877" >/dev/null 2>&1

tok11266="$(token_of "$(chief new --bucket load11266)")"
A11266="$root/tester/load11266/DEMO-nextleg-${today}A-chief.md"
sid11266=11266aaa-0000-4000-8000-000000000001
cfg11266="$tmp/cfg11266"; mkdir -p "$cfg11266/projects/p"
{
    printf '{"type":"custom-title","customTitle":"DEMO-nextleg-%sA-chief","sessionId":"%s"}\n' "$today" "$sid11266"
    printf '{"type":"user","timestamp":"2026-01-01T00:00:00Z","message":{"role":"user","content":"load the doc and continue"}}\n'
    printf '{"type":"assistant","timestamp":"2026-01-01T00:00:30Z","message":{"id":"m1","usage":{"input_tokens":10,"cache_read_input_tokens":90000,"cache_creation_input_tokens":9990},"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"bash scripts/handover/chief-kit/chief-wait.sh x"}}]}}\n'
    printf '{"type":"user","timestamp":"2026-01-01T00:01:00Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"PreToolUse:Bash hook timed out after 30s"}]}}\n'
    printf '{"type":"user","timestamp":"2026-01-01T00:10:00Z","message":{"role":"user","content":"<task-notification>waiter woke</task-notification>"}}\n'
    printf '{"type":"assistant","timestamp":"2026-01-01T00:10:30Z","message":{"id":"m2","usage":{"input_tokens":10,"cache_read_input_tokens":149990,"cache_creation_input_tokens":0},"content":[{"type":"text","text":"ok"}]}}\n'
    printf '{"type":"user","timestamp":"2026-01-01T00:20:00Z","message":{"role":"user","content":"<cross-session-message from=\\"N1\\" from-mode=\\"worker\\">JUDGE-REQUEST 4242 abc</cross-session-message>"}}\n'
    printf '{"type":"assistant","timestamp":"2026-01-01T00:26:00Z","message":{"id":"m3","usage":{"input_tokens":10,"cache_read_input_tokens":199990,"cache_creation_input_tokens":0},"content":[{"type":"tool_use","id":"t3","name":"Agent","input":{"subagent_type":"judge-ro","description":"Judge q1 on HIMMEL-1"}}]}}\n'
    printf '{"type":"user","timestamp":"2026-01-01T00:30:00Z","message":{"role":"user","content":"status?"}}\n'
    printf '{"type":"assistant","timestamp":"2026-01-01T00:31:00Z","message":{"id":"m4","usage":{"input_tokens":10,"cache_read_input_tokens":249990,"cache_creation_input_tokens":0},"content":[{"type":"text","text":"ok"}]}}\n'
    printf '{"type":"assistant","timestamp":"2026-01-01T02:00:00Z","message":{"id":"m5","usage":{"input_tokens":10,"cache_read_input_tokens":299990,"cache_creation_input_tokens":0},"content":[{"type":"text","text":"handing over"}]}}\n'
} > "$cfg11266/projects/p/$sid11266.jsonl"
mkdir -p "$HIMMELCTL_CACHE_DIR/launch-logs"
printf 'headed-arm: role=chief session=DEMO-nextleg-%sA-chief context=standard source=explicit autocompact=0 launched=x lane=native\n' "$today" > "$HIMMELCTL_CACHE_DIR/launch-logs/DEMO-nextleg-${today}A-chief.log"
rc11266=0
CLAUDE_CONFIG_DIR="$cfg11266" CLAUDE_CODE_SESSION_ID="$sid11266" chief next --bucket load11266 --doc "$A11266" --reason operator-asked >/dev/null 2>"$tmp/11266.err" || rc11266=$?
check "11266 next with a fixture transcript exits 0" "$rc11266" "0"
L11266="$root/tester/load11266/chief-load.jsonl"
check "11266 the handover appends exactly one load row to the bucket" "$(wc -l < "$L11266" 2>/dev/null | tr -d ' ')" "1"
check "11266 the row carries every field of the record" \
    "$(jq -r '[has("shift","next_shift","started_at","ended_at","hours","workers_start","workers_end","workers_mean","workers_peak","ctx_window","ctx_start","ctx_end","wakes_waiter","wakes_worker","wakes_subagent","wakes_other","operator_lines","operator_turns","judge_requests","judge_dispatches","judge_wait_min","rulings","spans_unknown","hook_timeouts","host_load","reason")] | all' "$L11266" 2>/dev/null)" "true"
check "11266 the row names the outgoing and the next shift" "$(jq -r '.shift + " " + .next_shift' "$L11266" 2>/dev/null)" "DEMO-nextleg-${today}A-chief DEMO-nextleg-${today}B-chief"
check "11266 the row reads context at the first waiter arm and at the end" "$(jq -r '"\(.ctx_start) \(.ctx_end)"' "$L11266" 2>/dev/null)" "100000 300000"
check "11266 the row reads the shift's hours" "$(jq -r '.hours == 2' "$L11266" 2>/dev/null)" "true"
check "11266 the row counts wakes by kind and operator lines" "$(jq -r '"\(.wakes_waiter) \(.wakes_worker) \(.operator_lines)"' "$L11266" 2>/dev/null)" "1 1 1"
check "11266 the row counts the model calls an operator line triggers" "$(jq -r '.operator_turns' "$L11266" 2>/dev/null)" "2"
check "11266 the row counts judge requests, dispatches and the wait" "$(jq -r '"\(.judge_requests) \(.judge_dispatches) \(.judge_wait_min == 6)"' "$L11266" 2>/dev/null)" "1 1 true"
check "11266 the row counts hook-timeout refusals" "$(jq -r '.hook_timeouts' "$L11266" 2>/dev/null)" "1"
check "11266 the row carries the handover reason given to next" "$(jq -r '.reason' "$L11266" 2>/dev/null)" "operator-asked"
check "11266 the row carries a host load" "$(jq -r '.host_load | type' "$L11266" 2>/dev/null)" "number"
check "11266 the row's context window is the outgoing chief's launch mode" "$(jq -r '.ctx_window' "$L11266" 2>/dev/null)" "200000"
rc11266b=0
CLAUDE_CONFIG_DIR="$cfg11266" CLAUDE_CODE_SESSION_ID="$sid11266" chief next --bucket load11266 --doc "$A11266" >/dev/null 2>&1 || rc11266b=$?
check "11266 a second next for the same shift is refused" "$rc11266b" "1"
check "11266 a refused second next for the same shift appends no second row" "$(wc -l < "$L11266" 2>/dev/null | tr -d ' ')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$A11266" "$tok11266" >/dev/null 2>&1

tokf11266="$(token_of "$(chief new --bucket loadfail11266)")"
Af11266="$root/tester/loadfail11266/DEMO-nextleg-${today}A-chief.md"
check "11266 the fixture puts a FIFO in the record's place" "$(mkfifo "$root/tester/loadfail11266/chief-load.jsonl" && echo made)" "made"
logf11266="$HIMMELCTL_CACHE_DIR/launch-logs/DEMO-nextleg-${today}A-chief.log"
chmod 000 "$logf11266"
rcf11266=0
outf11266="$(chief next --bucket loadfail11266 --doc "$Af11266" 2>"$tmp/f11266.err")" || rcf11266=$?
check "11266 next warns that the load row was not appended" "$(grep -c 'could not append the shift' "$tmp/f11266.err")" "1"
check "11266 next exits 0 when the load row cannot be written" "$rcf11266" "0"
check "11266 next still prints the launch line when the load row cannot be written" "$(printf '%s\n' "$outf11266" | grep -c '^launch: ')" "1"
if [ -r "$logf11266" ]; then
    echo "SKIP - 11266 an unreadable launch log: chmod 000 did not deny reads (root or filesystem permissions)"
fi
chmod 644 "$logf11266"
HANDOVER_DIR="$root" bash "$QL" release "$Af11266" "$tokf11266" >/dev/null 2>&1

fm10728="$fixture_repo/scripts/handover/chief-kit/fleet-manifest.sh"
cp "$fm10728" "$fm10728.real"
cat > "$fm10728" <<'STUB'
#!/usr/bin/env bash
state() {
    local s=no both=0
    if [ -f "$FM10728_S" ]; then
        s=yes
        both="$(jq -s '[.[0].workers[].doc] as $p | [.[1].workers[].doc | select(. as $d | any($p[]; . == $d))] | length' "$FM10728_P" "$FM10728_S")"
    fi
    echo "$1 $2 $3 succ=$s both=$both" >> "$FM10728_LOG"
}
[ -z "${FM10728_LOG:-}" ] || state before "$1" "$2"
if [ -n "${FM10728_PAUSE:-}" ] && [ "$1" = remove ] && [ "$2" = "$FM10728_PAUSE_ON" ] && [ ! -e "$FM10728_PAUSE.ran" ]; then
    pause="$FM10728_PAUSE"
    : > "$pause.ran"
    unset FM10728_PAUSE
    # hold this removal until the second next either waits on the hand-over lock or has finished
    bash "$pause" >/dev/null 2>&1 &
    tries=0
    while [ ! -e "$pause.waiting" ] && [ ! -e "$pause.done" ] && [ "$tries" -lt 600 ]; do sleep 0.2; tries=$((tries + 1)); done
fi
bash "$0.real" "$@"; rc=$?
[ -z "${FM10728_LOG:-}" ] || state after "$1" "$2"
if [ -n "${FM10728_NEWER:-}" ] && [ "$1" = remove ]; then bash "$0.real" add "$2" "$FM10728_NEWER" --lane native --arm 400k >/dev/null 2>&1; fi
exit "$rc"
STUB
mk10877 mv10728
B10728="$root/tester/mv10728dst/DEMO-nextleg-${today}B-chief.md"
late10728="$W10877/DEMO-30-N30-late.md"
printf '%s\n' '# worker' '## Results' > "$late10728"
printf '#!/usr/bin/env bash\nbash "%s" add "%s" "%s" --lane native --pending >/dev/null 2>&1\nbash "%s" add "%s" "%s" --lane unknown --arm 200k >/dev/null 2>&1\necho "== STUB action-zero"\n' \
    "$REPO_REAL/scripts/handover/chief-kit/fleet-manifest.sh" "${A10877%.md}.fleet.json" "$late10728" \
    "$REPO_REAL/scripts/handover/chief-kit/fleet-manifest.sh" "${A10877%.md}.fleet.json" "$W10877/DEMO-1-N1-worker.md" > "$tmp/az10728.sh"
rc10728=0
FM10728_P="${A10877%.md}.fleet.json" FM10728_S="${B10728%.md}.fleet.json" FM10728_LOG="$tmp/fm10728.log" \
    ACTION_ZERO_SCRIPT="$tmp/az10728.sh" chief next --bucket mv10728dst --doc "$A10877" >/dev/null 2>"$tmp/10728.err" || rc10728=$?
check "10728 next with live workers exits 0" "$rc10728" "0"
check "10728 the successor's manifest lists every carried live worker" "$(jq -r '[.workers[].label] | join(",")' "${B10728%.md}.fleet.json" 2>/dev/null)" "N1,N2,N3,N4,N5"
check "10728 the outgoing manifest lists no carried worker, and keeps the row the successor does not carry" "$(jq -r '[.workers[].label] | join(",")' "${A10877%.md}.fleet.json" 2>/dev/null)" "N30"
check "10728 the outgoing rows are removed while the successor's manifest does not exist yet" \
    "$(grep -m 1 "^before remove ${A10877%.md}.fleet.json " "$tmp/fm10728.log" 2>/dev/null | grep -c ' succ=no ')" "1"
check "10728 no recorded instant holds a worker in both manifests" "$(grep -vc ' both=0$' "$tmp/fm10728.log" 2>/dev/null)" "0"
check "10728 a row updated while next runs is published as updated" "$(jq -r '.workers[] | select(.label == "N1") | .arm' "${B10728%.md}.fleet.json" 2>/dev/null)" "200k"
rel10877
mk10877 again10728
G10728="$root/tester/again10728dst/DEMO-nextleg-${today}B-chief.md"
mkdir -p "$(dirname "$G10728")"
printf '{"schema":1,"carried_from":"%s","workers":[{"doc":"/x/DEMO-60-N60.md","label":"N60"}]}\n' "${A10877%.md}.fleet.json" > "${G10728%.md}.fleet.json"
printf '{"schema":1,"workers":[{"doc":"/x/DEMO-60-N60.md","label":"N60"}]}\n' > "${A10877%.md}.fleet.moved.json"
printf '{"schema":1,"legs":[{"doc":"%s","label":"N1"}]}\n' "$W10877/DEMO-1-N1-worker.md" > "${A10877%.md}.fleet.json"
CHIEF_SEED_TEST_DROP='' chief next --bucket again10728dst --doc "$A10877" >/dev/null 2>"$tmp/again10728.err"
check "10728 a second hand-over into the same successor keeps the rows of both, from a legs manifest too" "$(jq -r '[.workers[].label] | sort | join(",")' "${G10728%.md}.fleet.json" 2>/dev/null)" "N1,N60"
check "10728 a second hand-over keeps the earlier moved rows" "$(jq -r '[.workers[].label] | sort | join(",")' "${A10877%.md}.fleet.moved.json" 2>/dev/null)" "N1,N60"
rel10877
mk10877 killed10728
printf '{"schema":1,"workers":[]}\n' > "${A10877%.md}.fleet.json"
printf '{"schema":1,"workers":[{"doc":"/x/DEMO-61-N61.md","label":"N61"}]}\n' > "${A10877%.md}.fleet.moved.json.pending"
chief next --bucket killed10728dst --doc "$A10877" >/dev/null 2>"$tmp/killed10728.err"
check "10728 a next killed between the removal and the publish: the retry publishes the pending rows" "$(jq -r '[.workers[].label] | join(",")' "$root/tester/killed10728dst/DEMO-nextleg-${today}B-chief.fleet.json" 2>/dev/null)" "N61"
check "10728 a published hand-over leaves no pending rows" "$([ -e "${A10877%.md}.fleet.moved.json.pending" ] && echo yes || echo no)" "no"
rel10877
mk10877 fail10728
mkdir -p "$root/tester/fail10728dst/DEMO-nextleg-${today}B-chief.fleet.json"
before10728="$(jq -cS '.workers' "${A10877%.md}.fleet.json")"
rcf10728=0
chief next --bucket fail10728dst --doc "$A10877" >/dev/null 2>"$tmp/f10728.err" || rcf10728=$?
check "10728 a failed successor-manifest write exits non-zero" "$([ "$rcf10728" -ne 0 ] && echo refused || echo "rc=$rcf10728")" "refused"
check "10728 a failed successor-manifest write leaves every row in the outgoing manifest" "$(jq -cS '.workers' "${A10877%.md}.fleet.json")" "$before10728"
check "10728 a restored row leaves the moved rows" "$(jq -r '.workers | length' "${A10877%.md}.fleet.moved.json" 2>/dev/null)" "0"
rel10877
mk10877 noremove10728
printf '{"workers":[{"doc":"%s","label":"N1"}]}\n' "$W10877/DEMO-1-N1-worker.md" > "${A10877%.md}.fleet.json"
rcn10728=0
chief next --bucket noremove10728dst --doc "$A10877" >/dev/null 2>"$tmp/n10728.err" || rcn10728=$?
check "10728 a refused removal refuses the hand-over" "$([ "$rcn10728" -ne 0 ] && echo refused || echo "rc=$rcn10728")" "refused"
check "10728 a refused removal leaves no row pending that the outgoing manifest still lists" "$([ -e "${A10877%.md}.fleet.moved.json.pending" ] && echo yes || echo no)" "no"
check "10728 a refused removal leaves no saved copy of a row the outgoing manifest still lists" "$(jq -r '.workers | length' "${A10877%.md}.fleet.moved.json" 2>/dev/null)" "0"
rel10877
mk10877 newer10728
mkdir -p "$root/tester/newer10728dst/DEMO-nextleg-${today}B-chief.fleet.json"
FM10728_NEWER="$W10877/DEMO-1-N1-worker.md" chief next --bucket newer10728dst --doc "$A10877" >/dev/null 2>"$tmp/newer10728.err"
check "10728 a restore keeps a row written since the removal" "$(jq -r '[.workers[] | select(.label == "N1") | .arm // "-"] | join(",")' "${A10877%.md}.fleet.json")" "400k"
check "10728 a restore still puts the other rows back" "$(jq -r '[.workers[].label] | sort | join(",")' "${A10877%.md}.fleet.json")" "N1,N2,N3,N4,N5,N9"
rel10877
mk10877 twice10728
printf '#!/usr/bin/env bash\nbash "%s" remove "%s" N2 >/dev/null 2>&1\necho "== STUB action-zero"\n' \
    "$REPO_REAL/scripts/handover/chief-kit/fleet-manifest.sh" "${A10877%.md}.fleet.json" > "$tmp/az-twice10728.sh"
ACTION_ZERO_SCRIPT="$tmp/az-twice10728.sh" chief next --bucket twice10728dst --doc "$A10877" >/dev/null 2>"$tmp/twice10728.err"
check "10728 a row that left the outgoing manifest after it was staged is not published" "$(jq -r '[.workers[].label] | join(",")' "$root/tester/twice10728dst/DEMO-nextleg-${today}B-chief.fleet.json" 2>/dev/null)" "N1,N3,N4,N5"
rel10877
mk10877 latedead10728
printf '%s\n' '# worker' '## Results' '- 09:00 LIVE — fixture' '- 09:30 WRAPPED — done' > "$W10877/DEMO-8-N8-late-dead.md"
ql10728="$fixture_repo/scripts/handover/queue-lock.sh"
cp "$ql10728" "$ql10728.real"
cat > "$ql10728" <<'STUB'
#!/usr/bin/env bash
if [ -n "${QL10728_ADD:-}" ] && [ ! -e "$QL10728_FLAG" ]; then
    : > "$QL10728_FLAG"
    bash "$QL10728_FM" add "$QL10728_ADD" "$QL10728_DOC" --lane native >/dev/null 2>&1
fi
exec bash "$0.real" "$@"
STUB
QL10728_ADD="${A10877%.md}.fleet.json" QL10728_DOC="$W10877/DEMO-8-N8-late-dead.md" QL10728_FLAG="$tmp/ql10728.flag" \
    QL10728_FM="$REPO_REAL/scripts/handover/chief-kit/fleet-manifest.sh" \
    chief next --bucket latedead10728dst --doc "$A10877" >/dev/null 2>"$tmp/latedead10728.err"
mv "$ql10728.real" "$ql10728"
check "10728 the late dead row was added while next ran (control)" "$([ -e "$tmp/ql10728.flag" ] && echo yes || echo no)" "yes"
check "10728 a dead row added after the staging is still retired from the outgoing manifest" "$(jq -r '[.workers[] | select(.label == "N8")] | length' "${A10877%.md}.fleet.json")" "0"
rel10877
mk10877 two10728
res10728="$W10877/DEMO-70-N70-worker-RESUME.md"
sib10728="${res10728%-RESUME.md}.md"
printf '# RESUME brief\n' > "$res10728"
printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' > "$sib10728"
touch -d '1 hour ago' "$res10728"  # gnu-ok: Linux-only kit
bash "$REPO_REAL/scripts/handover/chief-kit/fleet-manifest.sh" add "${A10877%.md}.fleet.json" "$res10728" --lane native --pending >/dev/null 2>&1
fk10728="$tmp/flock10728"; mkdir -p "$fk10728"
printf '#!/bin/sh\n[ "$*" != "-x 9" ] || : > "%s"\nexec %s "$@"\n' "$tmp/second10728.sh.waiting" "$(command -v flock)" > "$fk10728/flock"
chmod +x "$fk10728/flock"
{
    printf '#!/usr/bin/env bash\ncd %q || exit 1\n' "$fixture_repo"
    # shellcheck disable=SC2016 # $PATH expands in the generated script
    printf 'PATH=%q:"$PATH" HANDOVER_DIR=%q USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR=%q bash %q next --bucket two10728dstb --doc %q > %q 2>&1\n' \
        "$fk10728" "$root" "$tmp/defaultwork" "$C" "$A10877" "$tmp/second10728.out"
    printf 'echo "$?" > %q\n' "$tmp/second10728.sh.done"
} > "$tmp/second10728.sh"
rct10728=0
FM10728_PAUSE="$tmp/second10728.sh" FM10728_PAUSE_ON="${A10877%.md}.fleet.json" \
    chief next --bucket two10728dsta --doc "$A10877" >/dev/null 2>"$tmp/two10728.err" || rct10728=$?
tries10728=0
while [ ! -e "$tmp/second10728.sh.done" ] && [ "$tries10728" -lt 600 ]; do sleep 0.2; tries10728=$((tries10728 + 1)); done
both10728="$(cat "$root/tester/two10728dsta/DEMO-nextleg-${today}B-chief.fleet.json" "$root/tester/two10728dstb/DEMO-nextleg-${today}B-chief.fleet.json" 2>/dev/null)"
check "10728 two nexts: the second one ran while the first held its removal (control)" "$([ -e "$tmp/second10728.sh.ran" ] && echo yes || echo no)" "yes"
check "10728 two nexts: both finish with exit 0 (control)" "$rct10728 $(cat "$tmp/second10728.sh.done" 2>/dev/null)" "0 0"
check "10728 two nexts: no worker is listed in both successor manifests" "$(printf '%s\n' "$both10728" | jq -rs '[.[].workers[].label] | sort | join(",")')" "N1,N2,N3,N4,N5,N70"
rel10877
mv "$fm10728.real" "$fm10728"

tok11277=CJ-N9-0a1b2c3d
mk11277() {
    local w="$root/tester/$1" rows
    D11277="$w"; T11277=()
    A11277="$w/DEMO-nextleg-${today}A-chief.md"
    TA11277="$(token_of "$(chief new --bucket "$1")")"
    N9doc11277="$w/DEMO-9-N9-worker.md"
    printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' > "$w/DEMO-1-N1-worker.md"
    {
        printf '%s\n' '# worker'
        # shellcheck disable=SC2016  # the backticks are the RETASK line's literal markers
        [ -z "$3" ] || printf '> **RETASK:** your nonce is `%s`.\n' "$3"
        printf '%s\n' '## Results' '- 10:00 LIVE — fixture'
        [ -z "${5:-}" ] || printf '%s\n' "$5"
    } > "$N9doc11277"
    lock11277 "$w/DEMO-1-N1-worker.md"; lock11277 "$N9doc11277"
    rows="{\"label\":\"N1\",\"doc\":\"$w/DEMO-1-N1-worker.md\"}"
    [ "$2" = off ] || rows="$rows,{\"label\":\"N9\",\"doc\":\"$N9doc11277\"}"
    printf '{"schema":1,"workers":[%s]}\n' "$rows" > "${A11277%.md}.fleet.json"
    # shellcheck disable=SC2016  # the backticks are literal span delimiters
    W11277='workers: `N1:nonce-1:lock-1:11`'"${4:+ $4}" awk '/^workers:/ { print ENVIRON["W11277"]; next } { print }' "$A11277" > "$A11277.new" && mv "$A11277.new" "$A11277"
}
lock11277() {
    T11277+=("$1=$(token_of "$(HANDOVER_DIR="$root" bash "$QL" acquire "$1" 2>/dev/null)")")
}
add11277() {
    # shellcheck disable=SC2016  # the backticks are the RETASK line's literal markers
    printf '%s\n' '# worker' "> **RETASK:** your nonce is \`$3\`." '## Results' '- 10:00 LIVE — fixture' > "$D11277/$1"
    lock11277 "$D11277/$1"
    jq --arg d "$D11277/$1" --arg l "$2" '.workers += [{label: $l, doc: $d}]' "${A11277%.md}.fleet.json" > "$tmp/add.fleet11277" \
        && cp "$tmp/add.fleet11277" "${A11277%.md}.fleet.json"
}
nx11277() {
    OUT11277="$tmp/$1.out"; ERR11277="$tmp/$1.err"; RC11277=0
    chief next --bucket "$3" --doc "$2" >"$OUT11277" 2>"$ERR11277" || RC11277=$?
    S11277="$root/tester/$3/DEMO-nextleg-${today}${4:-B}-chief.md"
}
live11277() { awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f' "$1" 2>/dev/null; }
# shellcheck disable=SC2016  # the backticks are literal span delimiters
spans11277() { live11277 "$1" | grep -oE '`'"$2"':[^`]*`' | tr '\n' ' ' | sed 's/ $//'; }
# shellcheck disable=SC2016  # the backticks are literal span delimiters
shape11277() { spans11277 "$1" "$2" | sed -E 's/`([^:`]*:[^:`]*):[^`]*`/\1/g'; }
rel11277() {
    local pair
    for pair in "${T11277[@]}"; do HANDOVER_DIR="$root" bash "$QL" release "${pair%%=*}" "${pair#*=}" >/dev/null 2>&1; done
    HANDOVER_DIR="$root" bash "$QL" release "$A11277" "$TA11277" >/dev/null 2>&1
}
tokgrep11277() {
    local tok="$1" dirs=() f
    shift
    while [ "$1" != -- ]; do dirs+=("$1"); shift; done
    shift
    { find "${dirs[@]}" -type f ! -name 'DEMO-*-N*-worker*.md' 2>/dev/null; printf '%s\n' "$@"; } | while IFS= read -r f; do
        awk -v f="$f" '
            /^workers:/ { b = 1; next }
            b && (/^[[:space:]]*$/ || /^[A-Za-z][A-Za-z ]*:/ || /^[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]/ || /^[[:space:]]*[>#]/) { b = 0 }
            !b { print f ": " $0 }
        ' "$f" | grep -F -- "$tok"
    done
}
clean11277() { check "11277 $1 no token outside a workers: block" "$(tokgrep11277 "${2:-$tok11277}" "$D11277" "$(dirname "$S11277")" -- "$OUT11277" "$ERR11277")" ""; }
warn11277='next: warning: go-deliver.sh failed; workers without a usable span are carried as NONCE-UNKNOWN'
seeded11277="next: seeded N9 from its brief's RETASK line"
relayed11277='next: N9 kept NONCE-UNKNOWN: its doc records a SUCCESSION accepted'

mkdir -p "$tmp/self11277"
printf 'a note naming %s\n' "$tok11277" > "$tmp/self11277/note.md"
# shellcheck disable=SC2016  # the backticks are literal span delimiters
printf 'workers: `N9:%s:a:1`\n  `N8:x-%s:a:1`\n\nafter\n' "$tok11277" "$tok11277" > "$tmp/self11277/doc.md"
check "11277 the token grep prints a planted note and skips a whole workers: block" "$(tokgrep11277 "$tok11277" "$tmp/self11277" -- /dev/null)" "$tmp/self11277/note.md: a note naming $tok11277"

mk11277 cn1-11277 on "$tok11277" ""
nx11277 cn1-11277 "$A11277" cn1dst-11277
check "11277 CN1 next exits 0" "$RC11277" "0"
check "11277 CN1 a never-relayed worker with no span is seeded with its brief token" "$(shape11277 "$S11277" N9)" "N9:$tok11277"
check "11277 CN1 the seed note names the worker" "$(grep -cxF "$seeded11277" "$ERR11277")" "1"
clean11277 CN1
first11277="$(spans11277 "$S11277" N9)"
nx11277 cn1b-11277 "$S11277" cn1bdst-11277 C
check "11277 CN1b the next hand-over keeps the seeded span byte for byte" "$RC11277 $(shape11277 "$S11277" N9) $([ "$(spans11277 "$S11277" N9)" = "$first11277" ] && echo same)" "0 N9:$tok11277 same"
clean11277 CN1b
rel11277

mk11277 cn1c-11277 on "" ""
nx11277 cn1c-11277 "$A11277" cn1cdst-11277
check "11277 CN1c no RETASK line: NONCE-UNKNOWN" "$RC11277 $(shape11277 "$S11277" N9)" "0 N9:NONCE-UNKNOWN"
rel11277
mk11277 cn1d-11277 on '<nonce>' ""
nx11277 cn1d-11277 "$A11277" cn1ddst-11277
check "11277 CN1d a placeholder RETASK value: NONCE-UNKNOWN" "$RC11277 $(shape11277 "$S11277" N9)" "0 N9:NONCE-UNKNOWN"
rel11277

# shellcheck disable=SC2016  # the backticks are literal span delimiters
mk11277 cn2-11277 off "$tok11277" '`N9:NONCE-UNKNOWN:sessA:77`'
nx11277 cn2-11277 "$A11277" cn2dst-11277
check "11277 CN2 a predecessor-only NONCE-UNKNOWN span has only its token replaced" "$(spans11277 "$S11277" N9)" "\`N9:$tok11277:sessA:77\`"
clean11277 CN2
rel11277

for p11277 in off on; do
    # shellcheck disable=SC2016  # the backticks are literal span delimiters
    mk11277 "cn2c$p11277-11277" "$p11277" "$tok11277" '`N9:CJ-N9-feedbeef:sessA:77`'
    nx11277 "cn2c$p11277" "$A11277" "cn2c${p11277}dst-11277"
    # shellcheck disable=SC2016  # the backticks are literal span delimiters
    check "11277 CN2c a usable span is kept byte for byte (N9 $p11277 the manifest)" "$(spans11277 "$S11277" N9)" '`N9:CJ-N9-feedbeef:sessA:77`'
    clean11277 "CN2c $p11277"
    rel11277
done

# shellcheck disable=SC2016  # the backticks are literal span delimiters
mk11277 cn3-11277 on "$tok11277" '`N9:NONCE-UNKNOWN:lock-9:99`'
nx11277 cn3-11277 "$A11277" cn3dst-11277
check "11277 CN3 a seeded-block NONCE-UNKNOWN span changes only its token field" "$(live11277 "$S11277" | grep '^workers:')" "workers: \`N1:nonce-1:lock-1:11\` \`N9:$tok11277:lock-9:99\`"
clean11277 CN3
rel11277

# shellcheck disable=SC2016  # the backticks are literal span delimiters
for c11277 in 'three|on|`N9:NONCE-UNKNOWN:lock-9`|`N9:NONCE-UNKNOWN:lock-9`' \
    'placeholder|on|`N9:<nonce>:lock-9:99`|`N9:<nonce>:lock-9:99`' \
    'longer|on|`N9:NONCE-UNKNOWNX:lock-9:99`|`N9:NONCE-UNKNOWNX:lock-9:99`' \
    'two|on|`N9:NONCE-UNKNOWN:lock-9:99` `N9:CJ-N9-feedbeef:lock-8:88`|`N9:NONCE-UNKNOWN:lock-9:99` `N9:CJ-N9-feedbeef:lock-8:88`' \
    'usablefirst|off|`N9:CJ-N9-feedbeef:lock-9:99` `N9:NONCE-UNKNOWN:lock-8:88`|`N9:CJ-N9-feedbeef:lock-9:99`' \
    'unknownfirst|off|`N9:NONCE-UNKNOWN:lock-9:99` `N9:CJ-N9-feedbeef:lock-8:88`|`N9:NONCE-UNKNOWN:lock-9:99`'; do
    IFS='|' read -r n11277 p11277 s11277 e11277 <<< "$c11277"
    mk11277 "cn3c$n11277-11277" "$p11277" "$tok11277" "$s11277"
    nx11277 "cn3c$n11277" "$A11277" "cn3c${n11277}dst-11277"
    check "11277 CN3c nothing is seeded over this: $n11277" "$RC11277 $(spans11277 "$S11277" N9)" "0 $e11277"
    clean11277 "CN3c $n11277"
    rel11277
done

mk11277 cn4-11277 on "$tok11277" "" '- 10:05 SUCCESSION accepted: X-chief replaces W-chief'
nx11277 cn4-11277 "$A11277" cn4dst-11277
check "11277 CN4c a relayed worker keeps NONCE-UNKNOWN" "$RC11277 $(shape11277 "$S11277" N9)" "0 N9:NONCE-UNKNOWN"
check "11277 CN4 the note says why the relayed worker kept NONCE-UNKNOWN" "$(grep -cxF "$relayed11277" "$ERR11277")" "1"
clean11277 CN4
rel11277

mk11277 cn5-11277 on "$tok11277" ""
awk '$0 == "## Results" { print "> The worker writes SUCCESSION accepted: X replaces W." } { print }' "$N9doc11277" > "$tmp/cn5.doc11277" && cp "$tmp/cn5.doc11277" "$N9doc11277"
nx11277 cn5-11277 "$A11277" cn5dst-11277
check "11277 CN5 a quote of the bullet above ## Results is not a relay" "$(shape11277 "$S11277" N9)" "N9:$tok11277"
clean11277 CN5
rel11277
i11277=0
for l11277 in '- 10:05 SUCCESSION accepted — relay from W-chief, new console X-chief' '- 10:05 LIVE — SUCCESSION accepted: X-chief replaces W-chief'; do
    i11277=$((i11277 + 1))
    mk11277 "cn5c$i11277-11277" on "$tok11277" "" "$l11277"
    nx11277 "cn5c$i11277" "$A11277" "cn5c${i11277}dst-11277"
    check "11277 CN5c every acceptance form counts as a relay ($i11277)" "$RC11277 $(shape11277 "$S11277" N9)" "0 N9:NONCE-UNKNOWN"
    rel11277
done

d11277="$tmp/relayed11277"; mkdir -p "$d11277"
printf '%s\n' '# worker' '## Results' '- 10:05 SUCCESSION accepted: X-chief replaces W-chief' > "$d11277/cn4.md"
printf '%s\n' '# worker' '> SUCCESSION accepted: X replaces W.' '## Results' '- 10:00 LIVE — fixture' > "$d11277/cn5.md"
cp "$d11277/cn5.md" "$d11277/locked.md"; chmod 000 "$d11277/locked.md"
relayed_rc11277() (
    eval "$(sed -n '/^worker_ever_relayed() {/,/^}/p' "$C")"
    rc=0; worker_ever_relayed "$1" || rc=$?; echo "$rc"
)
check "11277 CN5d worker_ever_relayed on a relayed doc" "$(relayed_rc11277 "$d11277/cn4.md")" "0"
check "11277 CN5d worker_ever_relayed on a quote above ## Results" "$(relayed_rc11277 "$d11277/cn5.md")" "1"
if [ -r "$d11277/locked.md" ]; then
    echo "SKIP - 11277 CN5d unreadable doc: chmod 000 does not deny reads here"
else
    check "11277 CN5d an unreadable doc counts as relayed" "$(relayed_rc11277 "$d11277/locked.md")" "0"
fi
chmod 600 "$d11277/locked.md"

gdl11277="$fixture_repo/scripts/handover/chief-kit/go-deliver.sh"
cp "$gdl11277" "$tmp/go-deliver.saved11277"
unset UNSET_11277
for v11277 in unsetvar exit3 removed exit0; do
    mk11277 "cn6$v11277-11277" on "$tok11277" ""
    # shellcheck disable=SC2016  # the unset variable is expanded by the library copy
    case "$v11277" in
        unsetvar) { printf ': "$UNSET_11277"\n'; cat "$tmp/go-deliver.saved11277"; } > "$gdl11277" ;;
        exit3) printf 'gd_brief_token() { exit 3; }\n' >> "$gdl11277" ;;
        removed) rm -f "$gdl11277" ;;
        exit0) { printf 'exit 0\n'; cat "$tmp/go-deliver.saved11277"; } > "$gdl11277" ;;
    esac
    nx11277 "cn6$v11277" "$A11277" "cn6${v11277}dst-11277"
    check "11277 CN6 library $v11277: next exits 0 with NONCE-UNKNOWN and one warning" "$RC11277 $(shape11277 "$S11277" N9) $(grep -cxF "$warn11277" "$ERR11277")" "0 N9:NONCE-UNKNOWN 1"
    clean11277 "CN6 $v11277"
    cp "$tmp/go-deliver.saved11277" "$gdl11277"
    rel11277
done

mk11277 cn8-11277 on "$tok11277" ""
add11277 DEMO-8-N8-worker.md N8 CJ-N8-1a2b3c4d
cat >> "$gdl11277" <<'LIB11277'
gd_brief_token() { case "$1" in *-N9-*) echo SN-N9-5e5e5e5e ;; *-N8-*) echo CJ-N8-1a2b3c4d ;; *) return 1 ;; esac; }
gd_token_usable() { [ "$1" != CJ-N8-1a2b3c4d ]; }
LIB11277
nx11277 cn8 "$A11277" cn8dst-11277
check "11277 CN8 the seeded token and its usability come from the library" "$(shape11277 "$S11277" N9) $(shape11277 "$S11277" N8)" "N9:SN-N9-5e5e5e5e N8:NONCE-UNKNOWN"
clean11277 CN8 SN-N9-5e5e5e5e
cp "$tmp/go-deliver.saved11277" "$gdl11277"
rel11277

mk11277 cn9-11277 on B-N9-0a1b2c3d ""
nx11277 cn9 "$A11277" cn9dst-11277
check "11277 CN9 a token carrying the successor's letter is not seeded" "$RC11277 $(shape11277 "$S11277" N9)" "0 N9:NONCE-UNKNOWN"
clean11277 CN9 B-N9-0a1b2c3d
rel11277

mk11277 cn10-11277 off "$tok11277" ""
printf '%s\n' '- 10:30 WRAPPED — done' >> "$N9doc11277"
for pair11277 in "${T11277[@]}"; do
    [ "${pair11277%%=*}" != "$N9doc11277" ] || HANDOVER_DIR="$root" bash "$QL" release "$N9doc11277" "${pair11277#*=}" >/dev/null 2>&1
done
nx11277 cn10 "$A11277" cn10dst-11277
check "11277 CN10 a worker that holds no lock gets no span" "$RC11277 [$(spans11277 "$S11277" N9)]" "0 []"
rel11277

mk11277 cn11-11277 on "" ""
add11277 DEMO-8-N8-worker.md N8 CJ-N8-1a2b3c4d
nx11277 cn11 "$A11277" cn11dst-11277
check "11277 CN11 a worker with no token costs another no seed and is no failure" "$(shape11277 "$S11277" N8) $(shape11277 "$S11277" N9) $(grep -cF 'next: warning: go-deliver.sh' "$ERR11277")" "N8:CJ-N8-1a2b3c4d N9:NONCE-UNKNOWN 0"
rel11277

mk11277 cn12-11277 on "$tok11277" ""
CHIEF_LOCK_STATE_TEST_UNKNOWN="$N9doc11277" nx11277 cn12 "$A11277" cn12dst-11277
check "11277 CN12 an unknown lock state is not seeded" "$RC11277 $(shape11277 "$S11277" N9) $(grep -cF 'next: seeded' "$ERR11277")" "0 N9:NONCE-UNKNOWN 0"
rel11277

mk11277 cn13-11277 on "$tok11277" ""
add11277 DEMO-10-N9-worker.md N9 CJ-N9-0f0f0f0f
nx11277 cn13 "$A11277" cn13dst-11277
check "11277 CN13 two docs with one label each carry their own token" "$(spans11277 "$S11277" N9 | grep -oE 'N9:[^:]*' | LC_ALL=C sort | tr '\n' ' ')" "N9:$tok11277 N9:CJ-N9-0f0f0f0f "
clean11277 CN13
clean11277 "CN13 second" CJ-N9-0f0f0f0f
rel11277

for p11277 in on off; do
    # shellcheck disable=SC2016  # the backticks are literal span delimiters
    mk11277 "cn14$p11277-11277" "$p11277" "$tok11277" '`N9:NONCE-UNKNOWN:lock-9:99`'
    if [ "$p11277" = on ]; then
        add11277 DEMO-10-N9-worker.md N9 CJ-N9-0f0f0f0f
    else
        # shellcheck disable=SC2016  # the backticks are the RETASK line's literal markers
        printf '%s\n' '# worker' '> **RETASK:** your nonce is `CJ-N9-0f0f0f0f`.' '## Results' '- 10:00 LIVE — fixture' > "$D11277/DEMO-10-N9-worker.md"
        lock11277 "$D11277/DEMO-10-N9-worker.md"
    fi
    nx11277 "cn14$p11277" "$A11277" "cn14${p11277}dst-11277"
    check "11277 CN14 one span and two live docs under its label: kept as written, once (N9 $p11277 the manifest)" "$RC11277 $(live11277 "$S11277" | grep '^workers:')" "0 workers: \`N1:nonce-1:lock-1:11\` \`N9:NONCE-UNKNOWN:lock-9:99\`"
    clean11277 "CN14 $p11277"
    clean11277 "CN14 $p11277 second" CJ-N9-0f0f0f0f
    rel11277
done

WT11407="$REPO_REAL/scripts/handover/chief-kit/worker-token.sh"
wt11407() { HANDOVER_DIR="$root" bash "$WT11407" "$@" 2>/dev/null; }
relayed11407='- 10:05 SUCCESSION accepted: X-chief replaces W-chief'
mk11407() {
    local w="$root/tester/$1" i n d rows="" spans=""
    D11277="$w"; T11277=()
    A11277="$w/DEMO-nextleg-${today}A-chief.md"
    TA11277="$(token_of "$(chief new --bucket "$1")")"
    for i in $(seq 1 "$2"); do
        n=$((100 + i)); d="$w/DEMO-$n-N$n-worker.md"
        R11407[n]="$(wt11407 mint "$d" "CJ-N$n")"
        printf '%s\n' '# worker' "> **RETASK:** your nonce is \`CJ-N$n-stale\`." '## Results' '- 10:00 LIVE — fixture' "$relayed11407" > "$d"
        lock11277 "$d"
        rows="$rows${rows:+,}{\"label\":\"N$n\",\"doc\":\"$d\"}"
        spans="$spans \`N$n:NONCE-UNKNOWN:lock-$n:$n\`"
    done
    printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' "$relayed11407" > "$w/DEMO-118-N118-worker.md"
    lock11277 "$w/DEMO-118-N118-worker.md"
    printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' > "$w/DEMO-119-N119-worker.md"
    wt11407 mint "$w/DEMO-119-N119-worker.md" CJ-N119 >/dev/null
    lock11277 "$w/DEMO-119-N119-worker.md"
    rows="$rows,{\"label\":\"N118\",\"doc\":\"$w/DEMO-118-N118-worker.md\"},{\"label\":\"N119\",\"doc\":\"$w/DEMO-119-N119-worker.md\"}"
    printf '{"schema":1,"workers":[%s]}\n' "$rows" > "${A11277%.md}.fleet.json"
    # shellcheck disable=SC2016  # the backticks are literal span delimiters
    W11277="workers:$spans"' `N118:NONCE-UNKNOWN:lock-118:118` `N119:CJ-N119-feedbeef:lock-119:119`' awk '/^workers:/ { print ENVIRON["W11277"]; next } { print }' "$A11277" > "$A11277.new" && mv "$A11277.new" "$A11277"
}
R11407=()
mk11407 tr1-11407 17
nx11277 tr1-11407 "$A11277" tr1dst-11407
check "11407 TR1 next exits 0" "$RC11277" "0"
check "11407 TR1 17 carried relayed workers each with a dispatch row: 17 @record, zero NONCE-UNKNOWN among them" \
    "$(for n in $(seq 101 117); do shape11277 "$S11277" "N$n"; echo; done | sort -u)" "$(for n in $(seq 101 117); do echo "N$n:@record"; done | sort -u)"
check "11407 TR1 no record token is written into the successor doc" "$(for n in $(seq 101 117); do grep -cF -- "${R11407[n]}" "$S11277"; done | sort -u)" "0"
check "11407 TR1c a worker with no row stays NONCE-UNKNOWN" "$(shape11277 "$S11277" N118)" "N118:NONCE-UNKNOWN"
# shellcheck disable=SC2016  # the backticks are literal span delimiters
check "11407 TR1c a usable span with a record is kept byte for byte" "$(spans11277 "$S11277" N119)" '`N119:CJ-N119-feedbeef:lock-119:119`'
check "11407 TR1 the span keeps its session fields" "$(spans11277 "$S11277" N101)" "\`N101:@record:lock-101:101\`"
ROT11407="$(wt11407 rotate "$D11277/DEMO-101-N101-worker.md" --to Y-chief)"
printf '%s\n' '- 11:00 SUCCESSION accepted: Y-chief replaces X-chief' >> "$D11277/DEMO-101-N101-worker.md"
gd11407() ( HANDOVER_DIR="$root"; export HANDOVER_DIR; . "$fixture_repo/scripts/handover/chief-kit/go-deliver.sh" || exit 9; gd_worker_token "$S11277" "$1" "$D11277/DEMO-${1#N}-$1-worker.md" )
check "11407 TR2 a rotated and confirmed worker: the successor's GO reader quotes its gen-2 token" "$(gd11407 N101)|$([ -n "$ROT11407" ] && [ "$ROT11407" != "${R11407[101]}" ] && echo fresh)" "$ROT11407|fresh"
check "11407 TR2c an unrotated worker: its gen-1 token" "$(gd11407 N102)|$([ -n "${R11407[102]}" ] && echo minted)" "${R11407[102]}|minted"
rel11277

mk11277 tr3km-11407 on "$tok11277" "" "$relayed11407"
mkdir -p "$tmp/home2-11407"
HOME="$tmp/home2-11407" wt11407 mint "$N9doc11277" CJ-N9 >/dev/null
check "11407 TR3 fixture: the other-key record reads keymismatch" "$(wt11407 gen "$N9doc11277")" "current=1 pending=-:- state=keymismatch"
nx11277 tr3km-11407 "$A11277" tr3kmdst-11407
check "11407 TR3 state=keymismatch: NONCE-UNKNOWN as today" "$RC11277 $(shape11277 "$S11277" N9)" "0 N9:NONCE-UNKNOWN"
rel11277
mk11277 tr3bad-11407 on "$tok11277" "" "$relayed11407"
wt11407 mint "$N9doc11277" CJ-N9 >/dev/null
for BAD11407 in "$D11277"/*.jsonl; do rm -f "$BAD11407"; mkdir "$BAD11407"; done
check "11407 TR3 fixture: the replaced record reads bad" "$(wt11407 gen "$N9doc11277")" "current=- pending=-:- state=bad"
nx11277 tr3bad-11407 "$A11277" tr3baddst-11407
check "11407 TR3 state=bad: NONCE-UNKNOWN as today" "$RC11277 $(shape11277 "$S11277" N9)" "0 N9:NONCE-UNKNOWN"
rel11277
[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
