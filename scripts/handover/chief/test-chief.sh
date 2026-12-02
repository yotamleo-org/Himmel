#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2154,SC2034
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
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=testlib-chief.sh
. "$HERE/testlib-chief.sh"

# --- 0: the date pin. chief.sh re-reads `date +%F` on every call while $today
# is read once above, so a suite that crosses UTC midnight (run
# 40604087236 shard 2: docs named 2026-10-28, expected 2026-10-27) fails every
# later row that names a doc. $flip0 is a clock already past midnight.
flip0="$tmp/flipdate"; mkdir -p "$flip0"
printf '#!/bin/sh\nif [ "$*" = "+%%F" ]; then echo 2099-01-01; else exec %s "$@"; fi\n' "$(command -v date)" > "$flip0/date"; chmod +x "$flip0/date"
check "0 the date pin leads the PATH every child process of the suite inherits" "$(bash -c 'printf %s "${PATH%%:*}"')" "$datepin"
check "0 the date pin holds the suite's day against a clock past midnight" "$(PATH="${datepin:-/nonexistent}:$flip0:$PATH" date +%F)" "$today"
root0="$tmp/root0"; mkdir -p "$root0"
rc0=0
PATH="${datepin:-/nonexistent}:$flip0:$PATH" chief_root "$root0" new --bucket midnight >/dev/null 2>&1 || rc0=$?
check "0 chief new succeeds" "$rc0" "0"
check "0 chief new names its doc for the suite's day against a clock past midnight" "$([ -f "$root0/tester/midnight/DEMO-nextleg-${today}A-chief.md" ] && echo yes)" "yes"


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
check "2b doc names the BRIDGE_ROOT override inbox literally" "$(grep -cF "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}A-chief.md" "$docA" 2>/dev/null)" "2"
docInboxDefault="$root/tester/inboxdefault/DEMO-nextleg-${today}A-chief.md"
outInbox="$( unset BRIDGE_ROOT; HOME="$tmp/inboxhome" chief new --bucket inboxdefault 2>&1 )"
tokenInbox="$(token_of "$outInbox")"
# Release now: a held lock's owner files carry the host name (case 8 leak scan).
HANDOVER_DIR="$root" bash "$QL" release "$docInboxDefault" "$tokenInbox" >/dev/null 2>&1
check "2c unset BRIDGE_ROOT renders the HOME default inbox literally" "$(grep -cF "$tmp/inboxhome/.claude/handover/bridge/consoles/DEMO-nextleg-${today}A-chief.md" "$docInboxDefault" 2>/dev/null)" "2"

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
    "$(printf '%s\n' "$out5b" | grep -c -E '^(would-)?launch: cd [^;]* && \{ bash [^;]*record-launch.sh [^;]*; (if \[ -f [^;]*chief-bus-exec.sh \]; then bash [^;]*chief-bus-exec.sh [^;]* -- )?env( -u [A-Z_]+)+ CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=[0-9]+ CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS=[0-9]+ CLAUDE_CODE_SUBAGENT_MODEL=[a-z]+ CLAUDE_CODE_SUBAGENT_EFFORT=[a-z]+( TMPDIR=[^ ]+ CLAUDE_CODE_TMPDIR=[^ ]+)? CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 claude ')" "1"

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
# The outgoing chief is told, once, what its tail is: relay, send RELAYED, wrap, stop.
check "6 next without --arm prints no after-next line: an unarmed successor never reports LIVE" \
    "$(printf '%s\n' "$out6next" | grep -c '^after-next:')" "0"
check "6 next still arms the relay and the handover mode (control)" \
    "$(printf '%s\n' "$out6next" | grep -c '^\(relay-on-live\|handover-mode\): ')" "2"
check "6 Telegram metadata records the successor bucket" "$(grep -c '"bucket":' "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}B-chief.md.meta.json" 2>/dev/null || true)" "1"
check "6 next writes predecessor HANDOFF" "$([ -f "$handoff6A" ] && echo yes)" "yes"
check "6 successor stub names the predecessor" "$(grep -c "DEMO-nextleg-${today}A-chief.md" "$doc6B")" "1"
check "6 successor has no surviving placeholder" "$(grep -c '{{' "$doc6B" 2>/dev/null)" "0"
check "6 successor has no BRIDGE_ROOT expansion" "$(grep -c 'BRIDGE_ROOT' "$doc6B" 2>/dev/null)" "0"
check "6 successor names its inbox literally" "$(grep -cF "$BRIDGE_ROOT/consoles/DEMO-nextleg-${today}B-chief.md" "$doc6B" 2>/dev/null)" "2"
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
check "7 next --arm tells the outgoing chief to relay, send RELAYED, then wrap and stop" \
    "$(printf '%s\n' "$out7b" | grep -c '^after-next: .*relay.*send RELAYED naming any worker not relayed, then run chief\.sh wrap and stop$')" "1"
check "7 next --arm's after-next line has no re-arm and no wait for LIVE" \
    "$(printf '%s\n' "$out7b" | grep '^after-next:' | grep -c 're-arm\|LIVE')" "0"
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
temp_root_leaks() {
    local prefix_re
    prefix_re="$(printf '%s' "$1" | sed 's/[][\.*^$|(){}+?/#]/\\&/g')"
    local strip="s#(^|[[:space:]\"'\`*(])$prefix_re(/|\$|[[:space:]\"'\`*)])#\1\2#g"
    sed -E -e "$strip" -e "$strip" | leak_scan
}
leak_lines="$(grep -rhEi "$BANNED" "$root" 2>/dev/null | temp_root_leaks "$tmp")"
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
pfx8='/srv/over''lord/himmel_tmp/x'
check "8 control: the temp-root prefix alone is not a leak" \
    "$(printf '%s/doc.md note\n' "$pfx8" | temp_root_leaks "$pfx8" | grep -c .)" "0"
check "8 control: a banned word beside the temp-root prefix on the same line still fails" \
    "$(printf '%s/doc.md and over''lord\n' "$pfx8" | temp_root_leaks "$pfx8" | grep -c .)" "1"
check "8 control: a path beside the temp root still fails" \
    "$(printf '/srv/over''lord/other/doc.md\n' | temp_root_leaks "$pfx8" | grep -c .)" "1"
check "8 control: a sibling directory that only starts with the temp-root path still fails" \
    "$(printf '%s-other/doc.md\n' "$pfx8" | temp_root_leaks "$pfx8" | grep -c .)" "1"
check "8 control: a sibling directory that adds a plus to the temp-root path still fails" \
    "$(printf '%s+other/doc.md\n' "$pfx8" | temp_root_leaks "$pfx8" | grep -c .)" "1"
check "8 control: the temp-root path inside a longer absolute path still fails" \
    "$(printf '/mnt/mirror%s/doc.md\n' "$pfx8" | temp_root_leaks "$pfx8" | grep -c .)" "1"
check "8 control: the temp-root path inside quotes is not a leak" \
    "$(printf '"path":"%s/doc.md"\n' "$pfx8" | temp_root_leaks "$pfx8" | grep -c .)" "0"
check "8 control: a sibling that adds an at sign or a colon to the temp-root path still fails" \
    "$(printf '%s@x/doc.md\n%s:x/doc.md\n/mnt/mirror@%s/doc.md\n' "$pfx8" "$pfx8" "$pfx8" | temp_root_leaks "$pfx8" | grep -c .)" "3"
check "8 control: three temp-root paths one space apart are not a leak" \
    "$(printf '%s %s %s\n' "$pfx8" "$pfx8" "$pfx8" | temp_root_leaks "$pfx8" | grep -c .)" "0"
check "8 control: the temp-root path in markdown bold is not a leak" \
    "$(printf '**%s/doc.md** and **%s**\n' "$pfx8" "$pfx8" | temp_root_leaks "$pfx8" | grep -c .)" "0"
check "8 control: the temp-root path in parentheses is not a leak" \
    "$(printf '(%s/doc.md) and (%s)\n' "$pfx8" "$pfx8" | temp_root_leaks "$pfx8" | grep -c .)" "0"
check "8 control: an equals sign before or a bracket after the temp-root path still fails" \
    "$(printf '/mnt/mirror=%s/doc.md\n%s]other/doc.md\n' "$pfx8" "$pfx8" | temp_root_leaks "$pfx8" | grep -c .)" "2"
check "8 control: the temp-root path as the whole line is not a leak" \
    "$(printf '%s\n' "$pfx8" | temp_root_leaks "$pfx8" | grep -c .)" "0"
seed8="$tmp/leakseed8"; mkdir -p "$seed8"
printf 'doc under %s says over''lord\n' "$tmp" > "$seed8/doc.md"
check "8 control: a banned word seeded in a fixture doc under the suite temp root still fails" \
    "$(grep -rhEi "$BANNED" "$seed8" | temp_root_leaks "$tmp" | grep -c .)" "1"
check "8 no leak in chief.sh" "$(leak_free "$C")" "yes"
check "8 no leak in test-chief.sh" "$(leak_free "$HERE/test-chief.sh")" "yes"
check "8 no leak in test-chief-b.sh" "$(leak_free "$HERE/test-chief-b.sh")" "yes"
check "8 no leak in test-chief-c.sh" "$(leak_free "$HERE/test-chief-c.sh")" "yes"
check "8 no leak in testlib-chief.sh" "$(leak_free "$HERE/testlib-chief.sh")" "yes"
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
noroute61="$tmp/noroute61"; mkdir -p "$noroute61"
printf '#!/usr/bin/env bash\ncase "$*" in *route.mjs*) exit 127 ;; esac\nexec %q "$@"\n' "$(command -v node)" > "$noroute61/node"; chmod +x "$noroute61/node"
out61r="$( ( cd "$fixture_repo" && unset CHIEF_MODEL && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO HIMMEL_ROUTE_LEDGER="$tmp/route-ledger-61.jsonl" \
    PATH="$noroute61:$PATH" CHIEF_WORK_DIR="$tmp/work" bash "$C" new --bucket modelnoroute --dry-run --arm ) 2>&1; echo "rc=$?" )"
check "61r the chief model comes from the router: with no route an unpinned chief is refused" \
    "$(printf '%s\n' "$out61r" | grep -c '^rc=2$')" "1"
check "61r the refusal names --model" "$(printf '%s\n' "$out61r" | grep -c 'pass --model')" "1"
out61s="$( ( cd "$fixture_repo" && unset CHIEF_MODEL && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO HIMMEL_ROUTE_LEDGER="$tmp/route-ledger-61.jsonl" \
    PATH="$noroute61:$PATH" CHIEF_WORK_DIR="$tmp/work" bash "$C" new --bucket modelnoroutefable --dry-run --arm --model claude-fable-5-2 ) 2>&1; echo "rc=$?" )"
check "61r a chief pinned to Fable launches without asking the router" \
    "$(printf '%s\n' "$out61s" | grep -c '^rc=0$')" "1"
check "61r and carries the pinned Fable" "$(printf '%s\n' "$out61s" | grep -cF -- '--model claude-fable-5-2')" "1"
check "61r no ledger row is written by a chief launch" "$( [ -s "$tmp/route-ledger-61.jsonl" ] && echo written || echo none)" "none"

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
ln -s "$REPO_REAL/scripts/guardrails" "$own65/scripts/guardrails"
ln -s "$REPO_REAL/scripts/hooks" "$own65/scripts/hooks"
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

fx120="$tmp/fx11658"; mkdir -p "$fx120"
sid120="0a1b2c3d-4e5f-4a6b-8c7d-000000011658"
FIXB="$REPO_REAL/scripts/handover/chief/fixtures/doc-budget/build-fixture.py"
next120() {
    # shellcheck disable=SC2016
    env HIMMEL_TEST_FIXTURE=1 CHIEF_OPEN_NOTES="$fx120/open-notes.sh" CHIEF_MUST_RESUME_ROWS="$fx120/resume-rows.sh" NEXT_DISPATCH_MIRROR="$fx120/mirror" \
        ORPHAN_PR_CHECK_PRS="$fx120/prs.json" ORPHAN_PR_CHECK_PRS_ALL="$fx120/prs.json" HANDOFF_FACTS_PRS="$fx120/facts-prs.sh" \
        ACTION_ZERO_SCRIPT="$fx120/az-stub.sh" CLAUDE_CONFIG_DIR="$fx120/cfg" CLAUDE_CODE_SESSION_ID="$sid120" \
        bash -c 'cd "$1" && HANDOVER_DIR="$2" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR="$3" bash "$4" next --bucket "$5" ${6:+--doc "$6"}' _ "$fixture_repo" "$root" "$tmp/work120" "$C" "$1" "${2:-}"
}
doc_outside() { LC_ALL=C awk '{ b = length($0) + 1; w += b } $0 == "## Current direction" { d = 1; db += b; next } d && /^## / { d = 0 } d { db += b } END { print w - db }' "$1"; }
doc_whole() { wc -c "$1" | awk '{ print $1 }'; }
section_of() { awk -v h="## $2" '$0 == h { f = 1; next } f && /^## / { exit } f' "$1"; }
seg_of() { printf '%s\n' "$1" | sed -n 's/^queue: //p' | tr '|' '\n' | grep -F -- "$2" | head -n 1 | sed 's/^ *//; s/ *$//'; }

out120="$(chief new --bucket b120)"
docA120="$root/tester/b120/DEMO-nextleg-${today}A-chief.md"
docB120="$root/tester/b120/DEMO-nextleg-${today}B-chief.md"
docC120="$root/tester/b120/DEMO-nextleg-${today}C-chief.md"
python3 -I "$FIXB" "$docA120" "$fx120" "$root" "$sid120"
predq120="$(grep '^queue:' "$docA120")"
rc120=0; next120 b120 >"$tmp/next120.out" 2>"$tmp/next120.err" || rc120=$?
check "120 next on the 28 November shape writes the successor" "$rc120" "0"
outside120="$(doc_outside "$docB120")"; whole120="$(doc_whole "$docB120")"
echo "# 120 measure: predecessor=$(doc_whole "$docA120") successor=$whole120 outside-direction=$outside120"
check "120 T1 the bytes outside ## Current direction are at most 26000" "$([ "$outside120" -le 26000 ] && echo yes)" "yes"
check "120 T1 the block names the full ACTION ZERO output file beside the doc" "$(grep -cF "DEMO-nextleg-${today}B-chief.action-zero.txt" "$docB120")" "1"
check "120 T1 the full output file holds the raw lock rows the doc leaves out" "$(grep -c '^slug=sl' "${docB120%.md}.action-zero.txt")" "26"
check "120 T1 no raw lock or process row is in the doc" "$(grep -c -e '^slug=' -e '^[0-9]* claude N' "$docB120")" "0"

check "120 T2 doc_budget_check is a function of chief.sh" "$(grep -c '^doc_budget_check() {' "$C")" "1"
check "120 T2 26000 outside and 30720 whole pass" "$( eval "$(sed -n '/^doc_budget_check() {/,/^}/p' "$C")"; doc_budget_check 30720 26000 && echo pass || echo fail )" "pass"
check "120 T2 26001 outside fails" "$( eval "$(sed -n '/^doc_budget_check() {/,/^}/p' "$C")"; doc_budget_check 30000 26001 && echo pass || echo fail )" "fail"
check "120 T2 30721 whole fails" "$( eval "$(sed -n '/^doc_budget_check() {/,/^}/p' "$C")"; doc_budget_check 30721 20000 && echo pass || echo fail )" "fail"
check "120 T2 CHIEF_DOC_OUTSIDE_BYTES moves the outside bound" "$( eval "$(sed -n '/^doc_budget_check() {/,/^}/p' "$C")"; CHIEF_DOC_OUTSIDE_BYTES=100 doc_budget_check 200 101 && echo pass || echo fail )" "fail"

out120n="$(chief new --bucket b120n)"
mkdir -p "$tmp/fresh-mirror120"; echo '{"lastSync":"x"}' > "$tmp/fresh-mirror120/.cursor.json"
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/no-prs120.sh"
rc120n=0; CHIEF_DOC_BUDGET_BYTES=1000 CHIEF_DOC_OUTSIDE_BYTES=1000 NEXT_DISPATCH_MIRROR="$tmp/fresh-mirror120" HANDOFF_FACTS_PRS="$tmp/no-prs120.sh" chief next --bucket b120n >/dev/null 2>"$tmp/t3.err" || rc120n=$?
docN120="$root/tester/b120n/DEMO-nextleg-${today}B-chief.md"
check "120 T3 over budget, next still exits 0 and writes the doc" "$rc120n:$([ -f "$docN120" ] && echo yes)" "0:yes"
check "120 T3 the stderr line names both bounds and three parts" "$(grep -cE '^chief.sh: doc-over-budget [0-9]+/1000 outside-direction [0-9]+/1000: .+ [0-9]+, .+ [0-9]+, .+ [0-9]+$' "$tmp/t3.err")" "1"
check "120 T3 with no other Must row the section is created, with the row" "$(section_of "$docN120" 'Must disposition' | grep -c '^- doc over budget: ')" "1"
rep120="$(sed -n 's#^chief.sh: doc-over-budget \([0-9]*\)/1000 .*#\1#p' "$tmp/t3.err")"
check "120 T3 the reported size is the doc's size after the row is inserted" "$rep120" "$(doc_whole "$docN120")"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/b120n/DEMO-nextleg-${today}A-chief.md" "$(token_of "$out120n")" >/dev/null 2>&1

hist120="$(find "$root/tester/b120/specs/decisions" -name 'chief-history-*.md' | head -n 1)"
q120="$(grep '^queue:' "$docB120")"
ovf120="$(chief overflow --doc "$docB120")"
nshort="$(grep -c '^shortened: ' "$hist120")"; nmoved="$(grep -c '^moved: ' "$hist120")"
check "120 T4 the line carries one overflow pointer with the counts the history file holds" "$(printf '%s' "$q120" | grep -c "chief.sh next queue overflow: older 0, shortened $nshort, moved $nmoved; list: chief.sh overflow --doc $docB120\$")" "1"
check "120 T4 something was shortened and something moved" "$([ "$nshort" -gt 0 ] && [ "$nmoved" -gt 0 ] && echo yes)" "yes"
check "120 T4 every shortened or moved segment is byte for byte in chief.sh overflow" \
    "$(diff <(grep -E '^(shortened|moved): ' "$hist120" | sort -u) <(printf '%s\n' "$ovf120" | grep -E '^(shortened|moved): ' | sort -u) >/dev/null && echo same)" "same"
for k120 in DEMO-7500 DEMO-7501 DEMO-7502 DEMO-7503; do
    s120="$(seg_of "$predq120" "$k120")"
    check "120 T4 the $k120 segment (owed, unbalanced or already short) is on the line unchanged" "$(printf '%s' "$q120" | grep -cF -- "$s120")" "1"
done
check "120 T4 the printed overflow names the older history file section" "$(printf '%s\n' "$ovf120" | grep -c '^## queue: segments shortened or moved by chief.sh next from ')" "1"
rc120c=0; next120 b120 "$docB120" >"$tmp/next120c.out" 2>"$tmp/next120c.err" || rc120c=$?
check "120 T4 a second next on the successor exits 0" "$rc120c" "0"
qc120="$(grep '^queue:' "$docC120")"
check "120 T4 the second successor has exactly one overflow pointer" "$(printf '%s' "$qc120" | grep -o 'chief.sh next queue overflow:' | wc -l | tr -d ' ')" "1"
check "120 T4 the second next re-shortens nothing" "$(printf '%s' "$qc120" | grep -o 'shortened [0-9]*, moved [0-9]*')" "shortened $nshort, moved $nmoved"
check "120 T4 a pointer written for another bucket is kept as earlier:" "$( eval "$(sed -n '/^capq_awk() {/,/^CAPQ_AWK_END$/p' "$C"; echo '}')"; printf '%s\n' 'a HELD x || chief.sh next queue overflow: older 0, shortened 2, moved 1; list: chief.sh overflow --doc /old/bucket/DOC.md' | QSEG=160 QOTH=400 QOLDER=0 QDOC=/new/bucket/DOC2.md QHIST=/dev/null QCNT=/dev/null awk -f <(capq_awk) | grep -o 'earlier: chief.sh overflow --doc [^ ;]*' )" "earlier: chief.sh overflow --doc /old/bucket/DOC.md"
check "120 T4 a second move keeps both earlier buckets" "$( eval "$(sed -n '/^capq_awk() {/,/^CAPQ_AWK_END$/p' "$C"; echo '}')"; printf '%s\n' 'a HELD x || chief.sh next queue overflow: older 0, shortened 2, moved 1; list: chief.sh overflow --doc /b/DOC.md; earlier: chief.sh overflow --doc /a/DOC.md' | QSEG=160 QOTH=400 QOLDER=0 QDOC=/c/DOC2.md QHIST=/dev/null QCNT=/dev/null awk -f <(capq_awk) | grep -o 'earlier: chief.sh overflow --doc [^ ;]*' | tr '\n' ' ' )" "earlier: chief.sh overflow --doc /a/DOC.md earlier: chief.sh overflow --doc /b/DOC.md "
check "120 T4 a pointer written for this bucket gets no earlier:" "$( eval "$(sed -n '/^capq_awk() {/,/^CAPQ_AWK_END$/p' "$C"; echo '}')"; printf '%s\n' 'a HELD x || chief.sh next queue overflow: older 0, shortened 2, moved 1; list: chief.sh overflow --doc /new/bucket/DOC.md' | QSEG=160 QOTH=400 QOLDER=0 QDOC=/new/bucket/DOC2.md QHIST=/dev/null QCNT=/dev/null awk -f <(capq_awk) | grep -c 'earlier:' )" "0"
HANDOVER_DIR="$root" bash "$QL" release "$docA120" "$(token_of "$out120")" >/dev/null 2>&1

held_cols() { bash "$fixture_repo/scripts/handover/chief-kit/orphan-pr-check.sh" --held --doc "$1" | awk -F'\t' '{ print $1 "\t" $2 "\t" $3 "\t" $4 }'; }
check "120 T6 the held segments of the successor read the same subject, trigger, resume and names as the predecessor's" "$(diff <(held_cols "$docA120") <(held_cols "$docB120") >/dev/null && echo same)" "same"
check "120 T6 the three PR-owning held segments are on the successor's head" "$(held_cols "$docB120" | grep -cE '^(#4101|FIX-4102|4103)	')" "3"

check "120 T7a every never-capped Live-state field is byte for byte the predecessor's" "$(while IFS= read -r l; do grep -Fxq -- "$l" "$docB120" || echo "missing: $l"; done < "$fx120/expected-live.txt" | wc -l | tr -d ' ')" "0"
mut120="$tmp/mut120.md"; grep -v '^epics:' "$docB120" > "$mut120"
check "120 T7a control: a doc that lost epics: fails the same check" "$(while IFS= read -r l; do grep -Fxq -- "$l" "$mut120" || echo "missing: $l"; done < "$fx120/expected-live.txt" | wc -l | tr -d ' ')" "1"
prio120="$(grep '^priority:' "$docB120")"
check "120 T7b a key named only past the Must cap is not added to priority:" "$(printf '%s' "$prio120" | grep -cw 'DEMO-20300')" "0"
check "120 T7b a key created after the predecessor's date is added" "$(printf '%s' "$prio120" | grep -cw 'DEMO-29999')" "1"
check "120 T7b the keys of the operator-directed rows next prints are added" "$(printf '%s' "$prio120" | grep -cw 'DEMO-20000')" "1"
check "120 T7c the closed-priority Must row reads 120/400" "$(section_of "$docB120" 'Must disposition' | grep -c '^- priority: 120/400 keys closed; prune with an operator OK: bash .*priority-prune.sh --doc "<this file>" --apply$')" "1"

must120="${docB120%.md}.must.txt"
cp "$must120" "$tmp/must120.first"; cp "$docB120" "$tmp/docB120.first"
rm -f "$docB120" "${docB120%.md}".must.txt "${docB120%.md}".action-zero.txt "${docB120%.md}".fleet.json "$root/tester/b120/specs/decisions/"chief-history-*.md
rc120s=0; CHIEF_MUST_CAP=100000 CHIEF_MUST_CUT=0 next120 b120 "$docA120" >/dev/null 2>"$tmp/next120s.err" || rc120s=$?
check "120 T5 the second run with the cap and the cut off exits 0" "$rc120s" "0"
trimblank() { awk 'NF { for (i = 0; i < n; i++) print ""; n = 0; print; started = 1; next } started { n++ }'; }
check "120 T5 <stem>.must.txt is byte for byte the section of a run with the cap and the cut off" \
    "$(diff <(section_of "$docB120" 'Must disposition' | grep -v -e '^- doc over budget: ' -e '^- priority: ' | trimblank) <(sed '1d' "$tmp/must120.first" | trimblank) >/dev/null && echo same || echo differs)" "same"
check "120 T5 the second run wrote the same .must.txt" "$(cmp -s "$tmp/must120.first" "${docB120%.md}.must.txt" && echo same || echo differs)" "same"
check "120 T5 the lead line says where every row is" "$(grep -c '^Rule on each row (relaunch, GO, park or close) before dispatching. Every row, uncut, beside this doc: DEMO-nextleg-.*-chief.must.txt$' "$tmp/must120.first")" "1"
cut120=0; bad120=0
while IFS= read -r l; do
    case "$l" in *" …") cut120=$((cut120 + 1)); pre="${l% …}"; grep -qF -- "$pre" "$tmp/must120.first" || bad120=$((bad120 + 1)) ;; esac
done < <(section_of "$tmp/docB120.first" 'Must disposition')
check "120 T5 rows were cut, and each cut row's prefix starts a .must.txt row" "$([ "$cut120" -gt 0 ] && [ "$bad120" -eq 0 ] && echo yes)" "yes"
check "120 T5 the unavailable row is never cut" "$(section_of "$tmp/docB120.first" 'Must disposition' | grep -c 'DEMO-9200 In Progress, no worker, unavailable: re-run: bash next-dispatchable.sh --resume-only check it: .*[a-z]$')" "1"
check "120 T5 a row past the cap is one +n more line per kind" "$(section_of "$tmp/docB120.first" 'Must disposition' | grep -c '^- +[0-9]* more .* rows (.must.txt)$')" "3"

cp "$tmp/docB120.first" "$docB120"; cp "$tmp/must120.first" "${docB120%.md}.must.txt"

na_check() {
    local doc="$1" repo="$2" line id rest kind val when
    while IFS= read -r line; do
        id="${line%% | *}"; rest="${line#* | }"; kind="${rest%% | *}"; val="${rest#* | }"; when=""
        case "$val" in *" | when: "*) when="${val##* | when: }"; val="${val%% | when: *}" ;; esac
        case "$when" in
            moved) grep -q 'chief.sh overflow --doc ' "$doc" || continue ;;
            over) grep -q '^- doc over budget: ' "$doc" || continue ;;
            closed) grep -q '^- priority: ' "$doc" || continue ;;
        esac
        case "$kind" in
            doc-fixed) grep -qF -- "$val" "$doc" || echo "$id" ;;
            doc-pattern) grep -qE -- "$val" "$doc" || echo "$id" ;;
            section) { [ -f "$repo/$val" ] && grep -qF -- "${val#docs/handover/}" "$doc"; } || echo "$id" ;;
            doc-file) { [ -f "${doc%.md}$val" ] && grep -qF -- "$val" "$doc"; } || echo "$id" ;;
        esac
    done < <(sed -n '/^<!-- needed-to-act$/,/^-->$/p' "$REPO_REAL/docs/handover/chief-template.md" | sed '1d;$d')
}
na_ids="$(sed -n '/^<!-- needed-to-act$/,/^-->$/p' "$REPO_REAL/docs/handover/chief-template.md" | sed '1d;$d' | sed 's/ |.*//' | tr '\n' ' ')"
check "120 T9 the list has exactly the 32 act ids, 1 to 11 and 13 to 33" "$na_ids" "$(seq 1 33 | grep -vx 12 | tr '\n' ' ')"
check "120 T9 every row holds on the successor doc" "$(na_check "$docB120" "$REPO_REAL" | tr '\n' ' ')" ""
check "120 T9 the block itself is not in the doc" "$(grep -c 'needed-to-act' "$docB120")" "0"
cp "$docB120" "$tmp/mut-fixed.md"; cp "${docB120%.md}.must.txt" "${tmp}/mut-fixed.must.txt"; cp "${docB120%.md}.action-zero.txt" "${tmp}/mut-fixed.action-zero.txt"
grep -vF '**No board step.**' "$docB120" > "$tmp/mut-fixed.md"
check "120 T9 a doc without one doc-fixed string fails its row" "$(na_check "$tmp/mut-fixed.md" "$REPO_REAL")" "19"
mkdir -p "$tmp/mut-repo/docs/handover/chief-sections"; cp "$REPO_REAL"/docs/handover/chief-sections/*.md "$tmp/mut-repo/docs/handover/chief-sections/"; rm "$tmp/mut-repo/docs/handover/chief-sections/dispatch.md"
check "120 T9 a missing section file fails its row" "$(na_check "$docB120" "$tmp/mut-repo")" "29"
mv "${docB120%.md}.must.txt" "${docB120%.md}.must.txt.gone"
check "120 T9 a missing .must.txt fails its row" "$(na_check "$docB120" "$REPO_REAL")" "23"
mv "${docB120%.md}.must.txt.gone" "${docB120%.md}.must.txt"

sect120="$REPO_REAL/docs/handover/chief-sections"
check "120 T10 the rule-tag lint is clean on the template and the new section files" "$(bash "$REPO_REAL/scripts/lint/check-rule-tags.sh" "$REPO_REAL/docs/handover/chief-template.md" "$sect120/action-zero.md" "$sect120/dispatch.md" "$sect120/merge-go.md" "$sect120/handing-over.md" >/dev/null 2>&1; echo $?)" "0"
check "120 T11 the doc's headings are in the order the readers parse" "$(grep '^## ' "$docB120" | tr '\n' '|')" "## ACTION ZERO — before anything else|## Live state|## Must disposition|## Current direction|## Compact instructions|## On demand|## Rulings — the RETASK channel|## Standing rules|## Results (newest at the bottom)|"
check "120 T11 the card keeps the step numbers the readers parse, in order" "$(grep -oE '^(1|2|8|9|10|11|12|13)\. \*\*' "$docB120" | tr '\n' ' ')" "1. ** 2. ** 8. ** 9. ** 10. ** 11. ** 12. ** 13. ** "
out120c="$(chief new --bucket b120card)"
check "120 T11b a new doc's step-1 call carries --acquire --render-workers --summary" "$(grep -c 'action-zero.sh" --doc "<this document>" .* --acquire --render-workers --summary ".*chief.action-zero.txt"' "$root/tester/b120card/DEMO-nextleg-${today}A-chief.md")" "1"
check "120 T11b a next doc's step-1 call carries --acquire --lock-only" "$(grep -c 'action-zero.sh" --doc "<this document>" .* --acquire --lock-only' "$docB120")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/b120card/DEMO-nextleg-${today}A-chief.md" "$(token_of "$out120c")" >/dev/null 2>&1
dir120="$(section_of "$docB120" 'Current direction' | sed '/./,$!d' | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"
check "120 T13 the Current direction is byte for byte the predecessor's" "$(printf '%s\n' "$dir120" | cmp -s - "$fx120/expected-direction.txt" && echo same || echo differs)" "same"
prose120="$(LC_ALL=C awk 'NR == FNR { if ($0 != "" && index($0, "{{") == 0) s[$0] = 1; next } $0 != "" && ($0 in s) { n += length($0) + 1 } END { print n + 0 }' "$REPO_REAL/docs/handover/chief-template.md" "$docB120")"
echo "# 120 T14 measure: template prose $prose120 of $(doc_whole "$docB120") bytes; line share against the predecessor: $(comm -12 <(sort -u "$tmp/docB120.first") <(sort -u "$docA120") | grep -c .) of $(grep -c . "$tmp/docB120.first") non-blank lines"
check "120 T14 template prose is within its bound" "$([ "$prose120" -le 7200 ] && [ $((prose120 * 100 / $(doc_whole "$docB120"))) -le 20 ] && echo yes)" "yes"

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
