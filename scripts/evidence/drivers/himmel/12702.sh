#!/usr/bin/env bash
# evidence: the named bash 3.2 traps (case patterns without a leading paren inside a substitution, a heredoc inside one, unguarded empty-array expansions) are gone from the six suites and tier-replay.sh
# not-shown: any run under bash 3.2; this Linux sandbox only reads the source shapes, the Mac mini BEFORE and AFTER logs are the run proof
# not-shown: the changed suites' own assertions, which the unit suites cover
# shellcheck disable=SC2016
set -u

bad=0

site() {
    local f="$1" label="$2" old="$3" new="$4" n_old n_new
    [ -f "$f" ] && [ -r "$f" ] ||{ echo "$label: file missing or unreadable"; bad=$((bad + 1)); return; }
    n_old="$(grep -cE -e "$old" "$f")"
    n_new="$(grep -cF -e "$new" "$f")"
    echo "$label: old shape lines=$n_old, portable shape lines=$n_new"
    if [ "$n_old" -ne 0 ] || [ "$n_new" -eq 0 ]; then bad=$((bad + 1)); fi
}

sub="$(mktemp -d "${TMPDIR:?}/ev-12702.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$sub"' EXIT
awk '/^ *got="\$\($/ { f = 1 } f; f && /esac/ { f = 0 }' scripts/guardrails/test-phi-list-paths.sh > "$sub/phi"
grep -F 'r="$(' scripts/lib/test-worker-state.sh > "$sub/worker"
awk '/^ *out="\$\(while/ { f = 1 } f; f && /done <<<.*\)"$/ { f = 0 }' scripts/models/test-supported-models.sh > "$sub/models"

site "$sub/phi" "case in substitution (phi-list-paths)" \
    '^[[:space:]]*(bash|cjs|py)\) with_deadline' '(bash) with_deadline'
site "$sub/worker" "case in substitution (worker-state)" \
    "(in |;; )(''|\*swept\*|\*'<doc>'\*|\*) *\)" "in ('') echo none"
site "$sub/models" "case in substitution (supported-models)" \
    '(in |;; |^[[:space:]]*)(\*\.\*|\*|\[0-9\]\*|claude-\*\|gpt-\*|gemini-\*)\)' '(claude-*|gpt-*)'
site scripts/hooks/test-guard-worker-context-handoff.sh "heredoc in substitution (context-handoff)" \
    '^GOLDEN="\$\(sed .*<<' "read -r -d '' GOLDEN_RAW <<'GOLD'"
site scripts/ci/tier-replay.sh "empty array (tier-replay)" \
    '^  for pid in "\$\{pids\[@\]\}"' '${pids[@]+"${pids[@]}"}'
site scripts/handover/chief-kit/test-worker-token.sh "empty array (worker-token)" \
    ' "\$\{args\[@\]\}"\)' '${args[@]+"${args[@]}"}'
site scripts/handover/chief-kit/test-relay-batch.sh "empty array (relay-batch)" \
    ' "\$\{args11\[@\]\}"\)' '${args11[@]+"${args11[@]}"}'

if [ "$bad" -eq 0 ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: $bad of 7 sites did not verify as free of the bash 3.2 trap shape"
exit 1
