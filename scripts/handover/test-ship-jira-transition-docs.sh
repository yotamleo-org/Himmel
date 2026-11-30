#!/usr/bin/env bash
# test-ship-jira-transition-docs.sh — Pins that the worker-facing ship
# sequence names `--jira-transition` and states BOTH halves of the rule.
#
# `merge-on-green.sh` makes the Jira auto-transition opt-in, so a
# worker whose PR completes its ticket must ask for it; a worker whose ticket spans
# further PRs must NOT (closing a sliced ticket on its first slice is the
# regression to avoid). A doc that only says "pass the flag" recreates
# it, so every assertion set below checks the omit branch too.
#
# The rule is prose read by a model, so what can be pinned is that it is there,
# in every site a worker or a chief reads the ship sequence, and that the sites
# agree on the `completes-ticket:` vocabulary. RED first: against a tree
# without the rule every assertion below fails, none of them vacuously.
#
# Docs-only reads, no network, no live state. PLATFORM GUARD:
# Bash 3.2, grep/awk/sed/tr only.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
DOCS="${DOCS:-$HERE/../../docs}"
PREFACE="$DOCS/handover/worker-preface.md"
BRIEF="$DOCS/handover/worker-brief-template.md"
CHIEF="$DOCS/handover/chief-template.md"
RUNNING="$DOCS/handover/running-a-chief.md"
CLAUDEX="$DOCS/handover/worker-preface-claudex.md"
fails=0

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
flat() { tr '\n' ' ' | tr -s ' '; }
contains() {  # contains <label> <haystack> <needle>  (case-insensitive, fixed, whitespace-flattened)
    if printf '%s\n' "$2" | flat | grep -iF -- "$3" > /dev/null; then pass "$1"; else fail "$1 (missing '$3')"; fi
}
absent() {  # absent <label> <haystack> <needle>
    if printf '%s\n' "$2" | flat | grep -iF -- "$3" > /dev/null; then fail "$1 (found '$3')"; else pass "$1"; fi
}
# section <file> <heading-regex> -- the body under a heading, up to the next heading of any level
section() {
    awk -v re="$2" '
        $0 ~ re { f = 1; next }
        f && /^#+ / { exit }
        f { print }
    ' "$1"
}

for f in "$PREFACE" "$BRIEF" "$CHIEF" "$RUNNING" "$CLAUDEX"; do
    [ -r "$f" ] || { printf 'FAIL - unreadable %s\n' "$f"; exit 1; }
done

# --- 1. worker-preface.md § Shipping: the rule, both branches -------------------
ship="$(section "$PREFACE" '^## Shipping')"
[ -n "$ship" ] || fail 'worker-preface.md has a "## Shipping" section'
contains 'preface Shipping names the merge script the flag belongs to' "$ship" 'merge-on-green.sh'
contains 'preface Shipping names --jira-transition' "$ship" '--jira-transition'
contains 'preface Shipping says the transition is opt-in, so a bare merge closes nothing' "$ship" 'opt-in'
contains 'preface Shipping: completes-ticket: yes -> pass the flag' "$ship" 'completes-ticket: yes'
contains 'preface Shipping: completes-ticket: no -> omit the flag' "$ship" 'completes-ticket: no'
contains 'preface Shipping states the omit branch in words' "$ship" 'omit the flag'
contains 'preface Shipping says never to turn the flag on by default' "$ship" 'never turn it on by default'
contains 'brief template names the sliced-ticket regression a default would recreate' "$(cat "$BRIEF")" 'a default closes multi-PR tickets early'
contains 'preface Shipping: the flag closes only the FIRST [KEY] of the PR title' "$ship" "\`[KEY]\` of the PR title"
contains 'preface Shipping keeps the post-merge re-read' "$ship" 're-read the ticket after merge'
contains 'preface Shipping tells a worker with no completes-ticket line to decide it itself' "$ship" 'decide it yourself'

# --- 2. worker-preface.md § Wrapping up agrees ---------------------------------
wrap="$(section "$PREFACE" '^## Wrapping up')"
contains 'preface Wrapping up: a ticket --jira-transition already closed is not closed twice' "$wrap" '--jira-transition'
absent 'preface Wrapping up no longer tells every worker to close the ticket out unconditionally' "$wrap" 'close the ticket out with the PR number'
# merge-on-green.sh skips an Epic on purpose (skip=never-touch-type) and
# when it cannot verify the type (skip=cannot-verify-type); a worker that treated
# "result was not ok" as "transition it by hand" would override the standing
# never-touch-Epic invariant.
contains 'preface Wrapping up: a skip=never-touch-type result is never closed by hand' "$wrap" 'skip=never-touch-type'
contains 'preface Wrapping up: a skip=cannot-verify-type result is never closed by hand' "$wrap" 'skip=cannot-verify-type'
contains 'preface Wrapping up: those deliberate skips go to the chief' "$wrap" 'report it to the chief'

# --- 3. worker-brief-template.md: the chief fills the decision in ------------
brief="$(cat "$BRIEF")"
contains 'brief template Ship contract carries a completes-ticket: yes|no line' "$brief" 'completes-ticket: yes|no'
contains 'brief template: yes means the worker passes --jira-transition' "$brief" '--jira-transition'
contains 'brief template: no means the ticket spans further PRs' "$brief" 'further PRs'
contains 'brief template explains why the line is load-bearing' "$brief" 'five were closed by hand'

# --- 4. the chief docs restate the merge: keep them in step ---------------
for pair in "chief-sections/merge-go.md Merges:$DOCS/handover/chief-sections/merge-go.md" "running-a-chief.md Merges:$RUNNING"; do
    label="${pair%%:*}"; file="${pair#*:}"
    case "$file" in
        */merge-go.md) merges="$(cat "$file")" ;;
        *) merges="$(section "$file" '^## Merges')" ;;
    esac
    contains "$label names completes-ticket" "$merges" 'completes-ticket'
    contains "$label names --jira-transition" "$merges" '--jira-transition'
    contains "$label keeps the post-merge re-read of a multi-key PR" "$merges" 're-read'
    # The MERGED hand-off sentence just above the rule must not tell the worker to
    # close its ticket unconditionally, or it contradicts completes-ticket: no.
    absent "$label does not tell the worker to close out its ticket unconditionally" "$merges" 'close out its ticket'
    absent "$label does not say the worker closes out its ticket unconditionally" "$merges" 'closes out its ticket'
done

# --- 5. the initiative runbook's merge step (a fifth site, chief ruling) ---
# It says to run merge-on-green.sh "exactly, to match the standing allow-rule",
# so it asserts the runbook mirrors the standing invocation; silent on the
# conditional flag it would be a false equivalence. A .md, so hook-integrity
# (scripts/hooks/*.sh only) does not pin it.
RUNBOOK="$HERE/../hooks/initiative-runbook.md"
[ -r "$RUNBOOK" ] || { printf 'FAIL - unreadable %s\n' "$RUNBOOK"; exit 1; }
runbook="$(cat "$RUNBOOK")"
contains 'initiative runbook names --jira-transition' "$runbook" '--jira-transition'
contains 'initiative runbook: completes-ticket: yes -> pass the flag' "$runbook" 'completes-ticket: yes'
contains 'initiative runbook: completes-ticket: no -> omit the flag' "$runbook" 'completes-ticket: no'
contains 'initiative runbook says which mechanism applies when (the ticket step stays for what the flag cannot serve)' "$runbook" 'what the flag cannot serve'

# --- 6. sweep: the claudex preface must not fork the rule -------------------
# It is concatenated after worker-preface.md (headed-arm-worker.sh), overriding only
# the coordination channel, so it must neither restate nor contradict the rule.
absent 'claudex preface does not restate the flag (worker-preface.md is the one site)' "$(cat "$CLAUDEX")" '--jira-transition'

if [ "$fails" -eq 0 ]; then
    printf '%s\n' 'PASS - test-ship-jira-transition-docs.sh'
    exit 0
fi
printf 'FAIL - test-ship-jira-transition-docs.sh (%s failure(s))\n' "$fails"
exit 1
