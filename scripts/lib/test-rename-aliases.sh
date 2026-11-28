#!/usr/bin/env bash
# scripts/lib/test-rename-aliases.sh -- shape test for the R1 seed rows in
# scripts/lib/rename-aliases.tsv: every seed row is present, byte for byte, in
# the registry's own vocabulary; no old name is listed twice; an exact name sits
# above the prefix that would swallow it (first match wins); HIMMEL_WORKER
# stays do-not-rename.
#
# RENAME_ALIASES_FILE points the rows at another copy of the registry, so a
# mutant (the HIMMEL_WORKER row deleted) can be shown to turn a row red.
#
# Platform guard: pure awk and bash 3.2-safe.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REG="${RENAME_ALIASES_FILE:-$HERE/rename-aliases.tsv}"
[ -f "$REG" ] || { echo "FAIL: registry missing: $REG" >&2; exit 1; }

# The R1 seed rows, '|' separated: old|new|kind|direction|slice|remove-at.
# kind prose|env|env-prefix|marker|do-not-rename; direction warn|fail for prose,
# restrict|permit|value|cap for env and env-prefix (the read-both mode),
# old-to-new for a marker, keep for do-not-rename. A prefix ends in '_'.
SEED='console|chief|prose|fail|V5|never
leg|worker|prose|fail|V4a|never
supervisor session|chief|prose|fail|D|never
worker session|worker|prose|fail|D|never
ticket sequence|dependency chain|prose|fail|R2|never
batch of workers|parallel wave|prose|fail|R2|never
wave|parallel wave|prose|fail|R2|never
HIMMEL_OVERNIGHT|HIMMEL_AFK|env|permit|V3|X
HIMMEL_INITIATIVE_OVERNIGHT|HIMMEL_INITIATIVE_AFK|env|value|V3|X
CADENCE_BANK_MAX_PCT|CADENCE_USAGE_MAX_PCT|env|cap|V1|X
CONSOLE_FG_OK|CHIEF_FG_OK|env|permit|V5|X
CONSOLE_DISPATCH_OK|CHIEF_DISPATCH_OK|env|permit|V5|X
CONSOLE_DISPATCH_DISABLE|CHIEF_DISPATCH_DISABLE|env|permit|V5|X
LEG_CONTEXT_HANDOFF_OK|WORKER_SESSION_CONTEXT_HANDOFF_OK|env|permit|V4a|X
HIMMEL_LEAN_LEG|HIMMEL_LEAN_WORKER_SESSION|env|value|V4a|X
PARKED-BANK|PARKED-USAGE|marker|old-to-new|V1|never
OVERNIGHT_|AFK_|env-prefix|value|V3|X
CADENCE_BANK_|CADENCE_USAGE_|env-prefix|value|V1|X
BANK_LIFT_|USAGE_LIFT_|env-prefix|value|V1|X
CODEX_BANK_|CODEX_USAGE_|env-prefix|value|V1|X
CLAUDEX_BANK_|CLAUDEX_USAGE_|env-prefix|value|V1|X
CR_MARKER_|REVIEW_MARKER_|env-prefix|value|V2|X
CONSOLE_|CHIEF_|env-prefix|value|V5|pending-N2892
HIMMEL_LEG_|HIMMEL_WORKER_SESSION_|env-prefix|value|V4a|X
HEADED_ARM_LEG_|HEADED_ARM_WORKER_|env-prefix|value|V4a|X
LEG_|WORKER_SESSION_|env-prefix|value|V4a|X
HIMMEL_WORKER|HIMMEL_WORKER|do-not-rename|keep|none|never
HIMMEL_CONSOLE_|HIMMEL_CONSOLE_|do-not-rename|keep|none|never'

FAIL=0
PASS=0
check() {
  local label="$1" want="$2" got="$3"
  if [ "$want" = "$got" ]; then
    PASS=$((PASS + 1))
  else
    echo "FAIL: $label -- want '$want' got '$got'" >&2
    FAIL=$((FAIL + 1))
  fi
}

retired() {
    case "$1" in *'|X') ;; *) printf '%s' "$2"; return ;; esac
    _r_old=${1%%|*}
    _r_rest=${1#*|}; _r_rest=${_r_rest#*|}
    _r_kind=${_r_rest%%|*}
    _r_rest=${_r_rest#*|}; _r_rest=${_r_rest#*|}
    _r_slice=${_r_rest%%|*}
    case "$_r_slice|$_r_kind" in 'W|path'|'W|env') printf '%s' "$2"; return ;; esac
    case "$_r_kind|$_r_old" in identifier\|*.sh|identifier\|*.ts|identifier\|*.mjs|identifier\|*.js|identifier\|*.py) printf '%s' "$2" ;; esac
}
# rows: the registry's data lines (no comment, blank line or header) with their line number.
ROWS="$(awk -F'\t' '/^[[:space:]]*(#|$)/ || $1 == "old" { next } { print NR "\t" $0 }' "$REG")"

# --- every row has six columns ---
BAD="$(printf '%s\n' "$ROWS" | awk -F'\t' 'NF != 7 { print $1 }' | tr '\n' ' ')"
check "every row has six columns (bad lines: $BAD)" "" "$BAD"

# --- no old name twice: first match wins, a second row is dead ---
DUP="$(printf '%s\n' "$ROWS" | awk -F'\t' '{ n[$2]++ } END { for (k in n) if (n[k] > 1) print k }' | sort | tr '\n' ' ')"
check "no old name listed twice ($DUP)" "" "$DUP"

# --- each seed row is present, byte for byte ---
n=0
while IFS= read -r want; do
  n=$((n + 1))
  tabbed="$(printf '%s' "$want" | tr '|' '\t')"
  old="${want%%|*}"
  got="$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o { sub(/^[0-9]+\t/, ""); print; exit }')"
  check "seed row \'$old\'" "$(retired "$want" "$tabbed")" "$got"
done <<EOF
$SEED
EOF
check "seed table was read (not vacuous)" "yes" "$([ "$n" -ge 28 ] && echo yes || echo no)"

# --- slice V3: every old name of the overnight family names its afk successor ---
V3_ROWS='IL_OVERNIGHT_ALL|IL_AFK_ALL|identifier|old-to-new|V3|X
OVERNIGHT|AFK|identifier|old-to-new|V3|X
OVERNIGHT_DOC|AFK_DOC|identifier|old-to-new|V3|X
OVERNIGHT_LIMIT|AFK_LIMIT|identifier|old-to-new|V3|X
OVERNIGHT_PRIORITY|AFK_PRIORITY|identifier|old-to-new|V3|X
OVERNIGHT_PROJECT|AFK_PROJECT|identifier|old-to-new|V3|X
OVERNIGHT_STATUS|AFK_STATUS|identifier|old-to-new|V3|X
OVERNIGHT_STOP_DIR|AFK_STOP_DIR|identifier|old-to-new|V3|X
overnight-mode.md|afk-mode.md|identifier|old-to-new|V3|X
overnight-shift|afk-shift|identifier|old-to-new|V3|X'
while IFS= read -r want; do
  tabbed="$(printf '%s' "$want" | tr '|' '\t')"
  old="${want%%|*}"
  got="$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o { sub(/^[0-9]+\t/, ""); print; exit }')"
  check "V3 row \'$old\'" "$(retired "$want" "$tabbed")" "$got"
done <<EOF
$V3_ROWS
EOF
LEFT="$(printf '%s\n' "$ROWS" | awk -F'\t' 'toupper($2) ~ /OVERNIGHT/ && $6 != "V3" && $4 != "directory" { print $2 }' | tr '\n' ' ')"
check "no overnight name left outside slice V3 ($LEFT)" "" "$LEFT"

# --- slice V1a: every old name of the lift family names its usage successor ---
V1A_ROWS='BANK_LIFT_BIN|USAGE_LIFT_BIN|identifier|old-to-new|V1|X
BANK_LIFT_FILE|USAGE_LIFT_FILE|identifier|old-to-new|V1|X
BANK_LIFT_REASON|USAGE_LIFT_REASON|identifier|old-to-new|V1|X
BANK_LIFT_STANDING|USAGE_LIFT_STANDING|identifier|old-to-new|V1|X
BANK_LIFT_STUB_OUT|USAGE_LIFT_STUB_OUT|identifier|old-to-new|V1|X
BOARD_BANK_LIFT|BOARD_USAGE_LIFT|identifier|old-to-new|V1|X
bank-lift.json|usage-lift.json|identifier|old-to-new|V1|X
bank-lift.sh|usage-lift.sh|identifier|old-to-new|V1|X'
while IFS= read -r want; do
  tabbed="$(printf '%s' "$want" | tr '|' '\t')"
  old="${want%%|*}"
  got="$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o { sub(/^[0-9]+\t/, ""); print; exit }')"
  check "V1a row \'$old\'" "$(retired "$want" "$tabbed")" "$got"
done <<EOF
$V1A_ROWS
EOF
LEFT="$(printf '%s\n' "$ROWS" | awk -F'\t' 'toupper($2) ~ /BANK[-_]LIFT/ && $6 != "V1" { print $2 }' | tr '\n' ' ')"
check "no lift name left outside slice V1 ($LEFT)" "" "$LEFT"

# --- slice V1b: every old usage env name the code reads both ways names its successor ---
V1B_ROWS='CLAUDEX_BANK_OK|CLAUDEX_USAGE_OK|env|permit|V1|X
CLAUDEX_BANK_REFUSE_PCT|CLAUDEX_USAGE_REFUSE_PCT|env|cap|V1|X
CLAUDEX_BANK_WARN_PCT|CLAUDEX_USAGE_WARN_PCT|env|cap|V1|X
BANK_CACHE_FILE|USAGE_MONITOR_CACHE_FILE|identifier|old-to-new|V1|X
BANK_SAMPLES_FILE|USAGE_MONITOR_SAMPLES_FILE|identifier|old-to-new|V1|X
BANK_STATE_FILE|USAGE_MONITOR_STATE_FILE|identifier|old-to-new|V1|X
CADENCE_BANK_CACHE|CADENCE_USAGE_CACHE|identifier|old-to-new|V1|X
CADENCE_BANK_CALLER_PID|CADENCE_USAGE_CALLER_PID|identifier|old-to-new|V1|X
CADENCE_BANK_CODEX_TIMEOUT|CADENCE_USAGE_CODEX_TIMEOUT|identifier|old-to-new|V1|X
CADENCE_BANK_LANE|CADENCE_USAGE_LANE|identifier|old-to-new|V1|X
CADENCE_BANK_LAUNCH|CADENCE_USAGE_LAUNCH|identifier|old-to-new|V1|X
CADENCE_BANK_LEDGER|CADENCE_USAGE_LEDGER|identifier|old-to-new|V1|X
CADENCE_BANK_LEG|CADENCE_USAGE_WORKER|env|value|W|X
CADENCE_BANK_MAX_AGE|CADENCE_USAGE_MAX_AGE|identifier|old-to-new|V1|X
CADENCE_BANK_PRODUCER|CADENCE_USAGE_PRODUCER|identifier|old-to-new|V1|X
CADENCE_BANK_SKIP_REFRESH|CADENCE_USAGE_SKIP_REFRESH|identifier|old-to-new|V1|X
CADENCE_BANK_STATUS_CMD|CADENCE_USAGE_STATUS_CMD|identifier|old-to-new|V1|X
CODEX_BANK_CACHE|CODEX_USAGE_CACHE|identifier|old-to-new|V1|X
CODEX_BANK_CACHE_TTL_SECONDS|CODEX_USAGE_CACHE_TTL_SECONDS|identifier|old-to-new|V1|X
CODEX_BANK_PROBE_CMD|CODEX_USAGE_PROBE_CMD|identifier|old-to-new|V1|X
CODEX_BANK_PROBE_TIMEOUT_MS|CODEX_USAGE_PROBE_TIMEOUT_MS|identifier|old-to-new|V1|X
CODEX_BANK_REFRESH_BACKOFF_MS|CODEX_USAGE_REFRESH_BACKOFF_MS|identifier|old-to-new|V1|X
CODEX_BANK_REFRESH_BOX_MS|CODEX_USAGE_REFRESH_BOX_MS|identifier|old-to-new|V1|X
HIMMEL_STOP_GUARD_BANK_PREFLIGHT|HIMMEL_STOP_GUARD_USAGE_PREFLIGHT|identifier|old-to-new|V1|X
IMPL_GUARD_BANK_BUDGET_SECS|IMPL_GUARD_USAGE_BUDGET_SECS|identifier|old-to-new|V1|X
IMPL_GUARD_BANK_STATUS_CMD|IMPL_GUARD_USAGE_STATUS_CMD|identifier|old-to-new|V1|X'
while IFS= read -r want; do
  tabbed="$(printf '%s' "$want" | tr '|' '\t')"
  old="${want%%|*}"
  got="$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o { sub(/^[0-9]+\t/, ""); print; exit }')"
  check "V1b row \'$old\'" "$(retired "$want" "$tabbed")" "$got"
done <<EOF
$V1B_ROWS
EOF

# --- slice V3: the old command and doc are removed, the new file stays ---
ROOT="$HERE/../.."
gone_stub() {
  local old="$1" new="$2"
  check "$new exists" "yes" "$([ -f "$ROOT/$new" ] && echo yes || echo no)"
  check "$old is gone" "no" "$([ -e "$ROOT/$old" ] && echo yes || echo no)"
}
gone_stub .claude/commands/overnight-shift.md .claude/commands/afk-shift.md
gone_stub docs/handover/overnight-mode.md docs/handover/afk-mode.md

# --- slice V1c: the usage scripts; every bank-* forwarder is removed ---
V1C_ROWS='bank-attribution.sh|usage-attribution.sh|identifier|old-to-new|V1|X
bank-monitor.sh|usage-monitor.sh|identifier|old-to-new|V1|X
bank-preflight.sh|usage-preflight.sh|identifier|old-to-new|V1|X
bank-status.ts|usage-status.ts|identifier|old-to-new|V1|X
codex-bank-probe.ts|codex-usage-probe.ts|identifier|old-to-new|V1|X'
while IFS= read -r want; do
  tabbed="$(printf '%s' "$want" | tr '|' '\t')"
  old="${want%%|*}"
  got="$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o { sub(/^[0-9]+\t/, ""); print; exit }')"
  check "V1c row \'$old\'" "$(retired "$want" "$tabbed")" "$got"
done <<EOF
$V1C_ROWS
EOF
# shellcheck source=fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HERE/fixture-tempdir.sh"
FT=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$FT"' EXIT
# Every V1 old path is removed; their registry rows stay and the new file is the only one.
for pair in scripts/lib/bank-preflight.sh:scripts/lib/usage-preflight.sh \
            scripts/lib/bank-lift.sh:scripts/lib/usage-lift.sh \
            scripts/lib/bank-attribution.sh:scripts/lib/usage-attribution.sh \
            scripts/lib/bank-monitor.sh:scripts/lib/usage-monitor.sh \
            scripts/lanes/bank-status.ts:scripts/lanes/usage-status.ts \
            scripts/lanes/codex-bank-probe.ts:scripts/lanes/codex-usage-probe.ts; do
  check "${pair#*:} exists" "yes" "$([ -f "$ROOT/${pair#*:}" ] && echo yes || echo no)"
  check "${pair%%:*} is gone" "no" "$([ -e "$ROOT/${pair%%:*}" ] && echo yes || echo no)"
done

# --- slice V2a: the review marker clearer, its old path a forwarder ---
V2A_ROWS='CLEAR_CR_MARKER_BUDGET_WAIT|CLEAR_REVIEW_MARKER_BUDGET_WAIT|env|value|V2|X
clear-cr-marker.sh|clear-review-marker.sh|identifier|old-to-new|V2|X'
while IFS= read -r want; do
  tabbed="$(printf '%s' "$want" | tr '|' '\t')"
  old="${want%%|*}"
  got="$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o { sub(/^[0-9]+\t/, ""); print; exit }')"
  check "V2a row \'$old\'" "$(retired "$want" "$tabbed")" "$got"
done <<EOF
$V2A_ROWS
EOF
check "scripts/cr/clear-review-marker.sh exists" "yes" "$([ -f "$ROOT/scripts/cr/clear-review-marker.sh" ] && echo yes || echo no)"
check "scripts/cr/clear-cr-marker.sh is gone" "no" "$([ -e "$ROOT/scripts/cr/clear-cr-marker.sh" ] && echo yes || echo no)"

# --- slice V2b: the CodeRabbit and review libs, each old path removed ---
V2B_ROWS='cr-available.sh|coderabbit-available.sh|identifier|old-to-new|V2|X
cr-body-findings.sh|coderabbit-body-findings.sh|identifier|old-to-new|V2|X
cr-ledger-evidence.sh|review-ledger-evidence.sh|identifier|old-to-new|V2|X
cr-merge-gate.sh|review-merge-gate.sh|identifier|old-to-new|V2|X
cr-signal.sh|coderabbit-signal.sh|identifier|old-to-new|V2|X'
# These three aliases are removed; their registry rows stay and the new file is the only one.
V2B_GONE_ROWS='cr-default-base.sh|review-default-base.sh|identifier|old-to-new|V2|X
cr-high-risk-diff.sh|review-high-risk-diff.sh|identifier|old-to-new|V2|X
cr-trigger-ledger.sh|coderabbit-trigger-ledger.sh|identifier|old-to-new|V2|X'
while IFS= read -r want; do
  tabbed="$(printf '%s' "$want" | tr '|' '\t')"
  old="${want%%|*}"
  got="$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o { sub(/^[0-9]+\t/, ""); print; exit }')"
  check "V2b row \'$old\'" "$(retired "$want" "$tabbed")" "$got"
  new="$(printf '%s' "$want" | cut -d'|' -f2)"
  check "scripts/lib/$new exists" "yes" "$([ -f "$ROOT/scripts/lib/$new" ] && echo yes || echo no)"
done <<EOF
$V2B_GONE_ROWS
EOF
while IFS= read -r want; do
  tabbed="$(printf '%s' "$want" | tr '|' '\t')"
  old="${want%%|*}"
  got="$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o { sub(/^[0-9]+\t/, ""); print; exit }')"
  check "V2b row \'$old\'" "$(retired "$want" "$tabbed")" "$got"
  new="$(printf '%s' "$want" | cut -d'|' -f2)"
  check "scripts/lib/$new exists" "yes" "$([ -f "$ROOT/scripts/lib/$new" ] && echo yes || echo no)"
  check "scripts/lib/$old is gone" "no" "$([ -e "$ROOT/scripts/lib/$old" ] && echo yes || echo no)"
done <<EOF
$V2B_ROWS
EOF

# --- slice V2c: the sweep gate's refusal reason, read in both spellings ---
V2C_ROWS='missing-class-sweep|missing-variant-sweep|marker|old-to-new|V2|X'
while IFS= read -r want; do
  tabbed="$(printf '%s' "$want" | tr '|' '\t')"
  old="${want%%|*}"
  got="$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o { sub(/^[0-9]+\t/, ""); print; exit }')"
  check "V2c row \'$old\'" "$(retired "$want" "$tabbed")" "$got"
done <<EOF
$V2C_ROWS
EOF
check "clear-review-marker.sh refuses with reason=missing-variant-sweep" yes \
  "$(grep -q 'REFUSED reason=missing-variant-sweep ' "$ROOT/scripts/cr/clear-review-marker.sh" && echo yes || echo no)"
for spelling in missing-class-sweep missing-variant-sweep; do
  got="$(python3 -I -c 'import re, sys
sys.path.insert(0, sys.argv[1])
import friction
print(" ".join(r[2] for r in friction.DOC_RULES if re.search(r[0], sys.argv[2])))' "$ROOT/scripts/eval/friction" "clear-cr-marker refused: $spelling" 2>&1)"
  check "friction reads $spelling as missing-variant-sweep" "missing-variant-sweep" "$got"
done

# --- slice V5a: the chief script and its context lib, /chief the canonical command ---
V5A_ROWS='console.sh|chief.sh|identifier|old-to-new|V5|X'
while IFS= read -r want; do
  tabbed="$(printf '%s' "$want" | tr '|' '\t')"
  old="${want%%|*}"
  got="$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o { sub(/^[0-9]+\t/, ""); print; exit }')"
  check "V5a row \'$old\'" "$(retired "$want" "$tabbed")" "$got"
done <<EOF
$V5A_ROWS
EOF
# The old lib path is gone: no forwarder file, no registry row.
check "scripts/lib/chief-context.sh exists" "yes" "$([ -f "$ROOT/scripts/lib/chief-context.sh" ] && echo yes || echo no)"
check "scripts/lib/console-context.sh is gone" "no" "$([ -e "$ROOT/scripts/lib/console-context.sh" ] && echo yes || echo no)"
check "the registry has no console-context.sh row" "0" "$(printf '%s\n' "$ROWS" | awk -F'\t' '$2 == "console-context.sh"' | wc -l | tr -d ' ')"
check "the supervisor-session command alias is gone" no "$([ -e "$ROOT/.claude/commands/supervisor-session.md" ] && echo yes || echo no)"
check "the console command alias is gone" no "$([ -e "$ROOT/.claude/commands/console.md" ] && echo yes || echo no)"

# --- slice V4b: the worker scripts, each old name a registry row ---
V4B_ROWS='close-wrapped-leg.sh|close-wrapped-worker.sh|identifier|old-to-new|V4b|X
headed-arm-leg.sh|headed-arm-worker.sh|identifier|old-to-new|V4b|X
leg-digest-step.sh|worker-digest-step.sh|identifier|old-to-new|V4b|X
leg-doc-lock.sh|worker-doc-lock.sh|identifier|old-to-new|V4b|X
leg-event.sh|worker-event.sh|identifier|old-to-new|V4b|X
leg-graph.sh|worker-graph.sh|identifier|old-to-new|V4b|X
leg-identity.sh|worker-identity.sh|identifier|old-to-new|V4b|X
leg-jira-status.sh|worker-jira-status.sh|identifier|old-to-new|V4b|X
leg-pretrust.sh|worker-pretrust.sh|identifier|old-to-new|V4b|X
leg-transcripts.sh|worker-transcripts.sh|identifier|old-to-new|V4b|X'
while IFS= read -r want; do
  tabbed="$(printf '%s' "$want" | tr '|' '\t')"
  old="${want%%|*}"
  got="$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o { sub(/^[0-9]+\t/, ""); print; exit }')"
  check "V4b row \'$old\'" "$(retired "$want" "$tabbed")" "$got"
done <<EOF
$V4B_ROWS
EOF
# The V4b and V5 script forwarders are removed; their registry rows stay.
for gone in scripts/handover/chief/console.sh \
  scripts/handover/chief-kit/headed-arm-leg.sh \
  scripts/handover/chief-kit/leg-digest-step.sh scripts/handover/chief-kit/leg-doc-lock.sh \
  scripts/handover/chief-kit/leg-event.sh scripts/handover/chief-kit/leg-jira-status.sh \
  scripts/handover/chief-kit/leg-pretrust.sh scripts/handover/chief-kit/leg-transcripts.sh \
  scripts/graphify/leg-graph.sh scripts/lib/leg-identity.sh \
  scripts/lib/cr-default-base.sh scripts/lib/cr-high-risk-diff.sh scripts/lib/cr-trigger-ledger.sh; do
  check "$gone is gone" "no" "$([ -e "$ROOT/$gone" ] && echo yes || echo no)"
done
# Removal release X: the forwarders with no live caller are deleted; their registry rows stay.
for gone in scripts/handover/chief-kit/close-wrapped-legs.sh scripts/handover/chief-kit/console-budget.sh \
  scripts/handover/chief-kit/leg-budget.sh scripts/handover/leg-resume-brief.sh \
  scripts/lib/initiative-legs.sh scripts/eval/console-load-inventory.py scripts/telegram/console-route.ts \
  scripts/handover/chief-kit/close-wrapped-leg.sh docs/handover/console-template.md \
  docs/handover/leg-brief-template.md docs/handover/leg-preface.md; do
  check "$gone is gone" "no" "$([ -e "$ROOT/$gone" ] && echo yes || echo no)"
done
check "the plugin supervisor-session command alias is gone" no "$([ -e "$ROOT/marketplace/plugins/himmel-ops/commands/supervisor-session.md" ] && echo yes || echo no)"
check "the plugin console command alias is gone" no "$([ -e "$ROOT/marketplace/plugins/himmel-ops/commands/console.md" ] && echo yes || echo no)"
check ".claude/commands/chief.md runs chief.sh" "yes" "$(grep -qxF -- "bash scripts/handover/chief/chief.sh \$ARGUMENTS" "$ROOT/.claude/commands/chief.md" && [ -f "$ROOT/scripts/handover/chief/chief.sh" ] && echo yes || echo no)"
check "himmel-ops chief command dispatches with arguments" "yes" "$(grep -qxF -- "    bash \"\$REPO/scripts/handover/chief/chief.sh\" \$ARGUMENTS" "$ROOT/marketplace/plugins/himmel-ops/commands/chief.md" && echo yes || echo no)"

# --- slice V5b-1: the chief launcher, waiter and budget env names, each old name still read ---
V5B1_ROWS='CONSOLE_ARM_FOREGROUND|CHIEF_ARM_FOREGROUND|identifier|old-to-new|V5|X
CONSOLE_BUCKET|CHIEF_BUCKET|identifier|old-to-new|V5|X
CONSOLE_BUS_CLI|CHIEF_BUS_CLI|identifier|old-to-new|V5|X
CONSOLE_BUS_PREDECESSOR|CHIEF_BUS_PREDECESSOR|identifier|old-to-new|V5|X
CONSOLE_BUS_PROFILES_MJS|CHIEF_BUS_PROFILES_MJS|identifier|old-to-new|V5|X
CONSOLE_CACHE_READ_BUDGET_M|CHIEF_CACHE_READ_BUDGET_M|identifier|old-to-new|V5|X
CONSOLE_CONTEXT|CHIEF_CONTEXT|env|value|W|X
CONSOLE_CONTEXT_|CHIEF_CONTEXT_|identifier|old-to-new|V5|X
CONSOLE_CONTEXT_RECORD_DIR|CHIEF_CONTEXT_RECORD_DIR|identifier|old-to-new|V5|X
CONSOLE_CONTEXT_RESOLVED_MODE|CHIEF_CONTEXT_RESOLVED_MODE|identifier|old-to-new|V5|X
CONSOLE_CONTEXT_RESOLVED_SOURCE|CHIEF_CONTEXT_RESOLVED_SOURCE|identifier|old-to-new|V5|X
CONSOLE_DOC|CHIEF_DOC|identifier|old-to-new|V5|X
CONSOLE_ENV|CHIEF_ENV|identifier|old-to-new|V5|X
CONSOLE_FILL_PERCENT|CHIEF_FILL_PERCENT|identifier|old-to-new|V5|X
CONSOLE_FLAG|CHIEF_FLAG|identifier|old-to-new|V5|X
CONSOLE_HEADED_ARM|CHIEF_HEADED_ARM|identifier|old-to-new|V5|X
CONSOLE_LAUNCH_ENV|CHIEF_LAUNCH_ENV|identifier|old-to-new|V5|X
CONSOLE_MODE|CHIEF_MODE|identifier|old-to-new|V5|X
CONSOLE_MODEL|CHIEF_MODEL|env|value|W|X
CONSOLE_NAME|CHIEF_NAME|identifier|old-to-new|V5|X
CONSOLE_PRECOMPACT_DOC|CHIEF_PRECOMPACT_DOC|identifier|old-to-new|V5|X
CONSOLE_PRECOMPACT_WORKDIR|CHIEF_PRECOMPACT_WORKDIR|identifier|old-to-new|V5|X
CONSOLE_TEMPLATE_DIR|CHIEF_TEMPLATE_DIR|identifier|old-to-new|V5|X
CONSOLE_TURN_BUDGET|CHIEF_TURN_BUDGET|identifier|old-to-new|V5|X
CONSOLE_WAIT|CHIEF_WAIT|identifier|old-to-new|V5|X
CONSOLE_WAIT_BANK|CHIEF_WAIT_USAGE|identifier|old-to-new|V5|X
CONSOLE_WAIT_BUDGET|CHIEF_WAIT_BUDGET|identifier|old-to-new|V5|X
CONSOLE_WAIT_BUDGET_TIMEOUT|CHIEF_WAIT_BUDGET_TIMEOUT|identifier|old-to-new|V5|X
CONSOLE_WAIT_CLOSE|CHIEF_WAIT_CLOSE|identifier|old-to-new|V5|X
CONSOLE_WAIT_CLOSE_HANGS|CHIEF_WAIT_CLOSE_HANGS|identifier|old-to-new|V5|X
CONSOLE_WAIT_CLOSE_TIMEOUT|CHIEF_WAIT_CLOSE_TIMEOUT|identifier|old-to-new|V5|X
CONSOLE_WAIT_DISPATCH|CHIEF_WAIT_DISPATCH|identifier|old-to-new|V5|X
CONSOLE_WAIT_DISPATCH_TIMEOUT|CHIEF_WAIT_DISPATCH_TIMEOUT|identifier|old-to-new|V5|X
CONSOLE_WAIT_FAIL_WAKE|CHIEF_WAIT_FAIL_WAKE|identifier|old-to-new|V5|X
CONSOLE_WAIT_HANDOVER_MIN|CHIEF_WAIT_HANDOVER_MIN|identifier|old-to-new|V5|X
CONSOLE_WAIT_INTERVAL|CHIEF_WAIT_INTERVAL|env|value|W|X
CONSOLE_WAIT_LEG_EVENT|CHIEF_WAIT_WORKER_EVENT|identifier|old-to-new|V5|X
CONSOLE_WAIT_LOCK_STATUS|CHIEF_WAIT_LOCK_STATUS|identifier|old-to-new|V5|X
CONSOLE_WAIT_PAGE_CMD|CHIEF_WAIT_PAGE_CMD|identifier|old-to-new|V5|X
CONSOLE_WAIT_PAGE_TIMEOUT|CHIEF_WAIT_PAGE_TIMEOUT|env|value|W|X
CONSOLE_WAIT_POLL_SEC|CHIEF_WAIT_POLL_SEC|identifier|old-to-new|V5|X
CONSOLE_WAIT_RELAY|CHIEF_WAIT_RELAY|identifier|old-to-new|V5|X
CONSOLE_WAIT_SUCCESSION_SEC|CHIEF_WAIT_SUCCESSION_SEC|identifier|old-to-new|V5|X
CONSOLE_WAIT_TICK|CHIEF_WAIT_TICK|identifier|old-to-new|V5|X
CONSOLE_WAIT_TICK_TIMEOUT|CHIEF_WAIT_TICK_TIMEOUT|identifier|old-to-new|V5|X
CONSOLE_WAIT_TRACKER|CHIEF_WAIT_TRACKER|identifier|old-to-new|V5|X
CONSOLE_WAIT_TRACKER_STALE_MIN|CHIEF_WAIT_TRACKER_STALE_MIN|identifier|old-to-new|V5|X
CONSOLE_WAIT_UNOWNED_REWAKE_MIN|CHIEF_WAIT_UNOWNED_REWAKE_MIN|identifier|old-to-new|V5|X
CONSOLE_WORK_DIR|CHIEF_WORK_DIR|env|value|W|X'
while IFS= read -r want; do
  tabbed="$(printf '%s' "$want" | tr '|' '\t')"
  old="${want%%|*}"
  got="$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o { sub(/^[0-9]+\t/, ""); print; exit }')"
  check "V5b-1 row \'$old\'" "$(retired "$want" "$tabbed")" "$got"
done <<EOF
$V5B1_ROWS
EOF

# --- slice V5b-2: the hook-side env names and test locals, each old env name still read;
# three retired or foreign names are kept ---
V5B2_ROWS='CONSOLE_DISPATCH_LOG|CHIEF_DISPATCH_LOG|env|value|W|X
CONSOLE_DISPATCH_TRANSCRIPT_HEAD_LINES|CHIEF_DISPATCH_TRANSCRIPT_HEAD_LINES|env|value|W|X
CONSOLE_FG_LIST|CHIEF_FG_LIST|env|value|W|X
CONSOLE_KIT_FIXTURE|CONSOLE_KIT_FIXTURE|identifier|keep|none|never
CONSOLE_PAYLOAD|CHIEF_PAYLOAD|identifier|old-to-new|V5|X
CONSOLE_PAYLOAD_ACTIVE|CHIEF_PAYLOAD_ACTIVE|identifier|old-to-new|V5|X
CONSOLE_ROLE|CONSOLE_ROLE|identifier|keep|none|never
CONSOLE_SESSION_NAME|CHIEF_SESSION_NAME|env|value|W|X
CONSOLE_TRANSCRIPT|CHIEF_TRANSCRIPT|identifier|old-to-new|V5|X
CONSOLE_VERB|CONSOLE_VERB|identifier|keep|none|never'
while IFS= read -r want; do
  tabbed="$(printf '%s' "$want" | tr '|' '\t')"
  old="${want%%|*}"
  got="$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o { sub(/^[0-9]+\t/, ""); print; exit }')"
  check "V5b-2 row \'$old\'" "$(retired "$want" "$tabbed")" "$got"
done <<EOF
$V5B2_ROWS
EOF

# --- slice V4a-1: the worker-session env names the launcher and its named readers
# take, each old name still read ---
V4A1_ROWS='HIMMEL_LEG_AUTOCOMPACT|HIMMEL_WORKER_SESSION_AUTOCOMPACT|env|value|W|X
HIMMEL_LEG_CONTEXT_MODE|HIMMEL_WORKER_SESSION_CONTEXT_MODE|env|value|W|X
HIMMEL_LEG_CONTEXT_SHARE|HIMMEL_WORKER_SESSION_CONTEXT_SHARE|env|value|W|X
HIMMEL_LEG_FAILURES_LEDGER|HIMMEL_WORKER_SESSION_FAILURES_LEDGER|env|value|W|X
HIMMEL_LEG_PROFILE|HIMMEL_WORKER_SESSION_PROFILE|env|value|W|X
LEG_CLAUDE_BIN|WORKER_SESSION_CLAUDE_BIN|env|value|W|X
LEG_EFFORT|WORKER_SESSION_EFFORT|env|value|W|X
LEG_LANE|WORKER_SESSION_LANE|env|value|W|X
LEG_PROFILE_MCP_CONFIG|WORKER_SESSION_PROFILE_MCP_CONFIG|env|value|W|X
LEG_PROFILE_NO_SETTING_SOURCES|WORKER_SESSION_PROFILE_NO_SETTING_SOURCES|env|value|W|X
LEG_PROFILE_PREFACE|WORKER_SESSION_PROFILE_PREFACE|env|value|W|X
LEG_PROFILE_SETTINGS|WORKER_SESSION_PROFILE_SETTINGS|env|value|W|X
LEG_SESSION_ID|WORKER_SESSION_ID|env|value|W|X'
while IFS= read -r want; do
  tabbed="$(printf '%s' "$want" | tr '|' '\t')"
  old="${want%%|*}"
  got="$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o { sub(/^[0-9]+\t/, ""); print; exit }')"
  check "V4a-1 row \'$old\'" "$(retired "$want" "$tabbed")" "$got"
done <<EOF
$V4A1_ROWS
EOF

# --- slice V4a-2: the remaining worker-session env names, script-local and test-local,
# each old name registered with its new one (read both where it crosses a process) ---
V4A2_ROWS='HEADED_ARM_LEG_CLAUDE_BIN|HEADED_ARM_WORKER_CLAUDE_BIN|env|value|W|X
HEADED_ARM_LEG_CLAUDEX_BIN|HEADED_ARM_WORKER_CLAUDEX_BIN|identifier|old-to-new|V4a|X
HEADED_ARM_LEG_DEEPSEEK_BIN|HEADED_ARM_WORKER_DEEPSEEK_BIN|identifier|old-to-new|V4a|X
HEADED_ARM_LEG_LANES_JSON|HEADED_ARM_WORKER_LANES_JSON|env|value|W|X
HEADED_ARM_LEG_OPENROUTER_BIN|HEADED_ARM_WORKER_OPENROUTER_BIN|identifier|old-to-new|V4a|X
HEADED_ARM_LEG_PREFACE|HEADED_ARM_WORKER_PREFACE|identifier|old-to-new|V4a|X
HEADED_ARM_LEG_PREFLIGHT|HEADED_ARM_WORKER_PREFLIGHT|env|value|W|X
HEADED_ARM_LEG_PROFILES|HEADED_ARM_WORKER_PROFILES|env|value|W|X
HEADED_ARM_LEG_REPO_MAP|HEADED_ARM_WORKER_REPO_MAP|identifier|old-to-new|V4a|X
HEADED_ARM_LEG_SHIM|HEADED_ARM_WORKER_SHIM|identifier|old-to-new|V4a|X
HEADED_ARM_LEG_SYSTEMD_RUN|HEADED_ARM_WORKER_SYSTEMD_RUN|env|value|W|X
HEADED_ARM_LEG_TARGET|HEADED_ARM_WORKER_TARGET|env|value|W|X
HEADED_ARM_LEG_VMS_JSON|HEADED_ARM_WORKER_VMS_JSON|identifier|old-to-new|V4a|X
HEADED_ARM_LEG_WAKER|HEADED_ARM_WORKER_WAKER|identifier|old-to-new|V4a|X
HIMMEL_LEG_CACHE_KEEPALIVE_SECS|HIMMEL_WORKER_SESSION_CACHE_KEEPALIVE_SECS|env|value|W|X
HIMMEL_LEG_DOC|HIMMEL_WORKER_SESSION_DOC|identifier|old-to-new|V4a|X
HIMMEL_LEG_MEMORY_MAX|HIMMEL_WORKER_SESSION_MEMORY_MAX|identifier|old-to-new|V4a|X
LEG_ALLOW|WORKER_SESSION_ALLOW|identifier|old-to-new|V4a|X
LEG_API_LANE|WORKER_SESSION_API_LANE|env|value|W|X
LEG_AUTOCOMPACT_AB|WORKER_SESSION_AUTOCOMPACT_AB|env|value|W|X
LEG_BURN_BIN|WORKER_SESSION_BURN_BIN|identifier|old-to-new|V4a|X
LEG_BURN_HERE|WORKER_SESSION_BURN_HERE|identifier|old-to-new|V4a|X
LEG_BURN_PROJECTS_DIR|WORKER_SESSION_BURN_PROJECTS_DIR|identifier|old-to-new|V4a|X
LEG_BURN_RAW|WORKER_SESSION_BURN_RAW|identifier|old-to-new|V4a|X
LEG_BURN_W_CACHE_CREATE|WORKER_SESSION_BURN_W_CACHE_CREATE|identifier|old-to-new|V4a|X
LEG_BURN_W_CACHE_READ|WORKER_SESSION_BURN_W_CACHE_READ|identifier|old-to-new|V4a|X
LEG_BURN_W_INPUT|WORKER_SESSION_BURN_W_INPUT|identifier|old-to-new|V4a|X
LEG_BURN|WORKER_SESSION_BURN|identifier|old-to-new|V4a|X
LEG_BURN_W_OUTPUT|WORKER_SESSION_BURN_W_OUTPUT|identifier|old-to-new|V4a|X
LEG_BURN_W_|WORKER_SESSION_BURN_W_|identifier|old-to-new|V4a|X
LEG_BUS_PAIR|WORKER_SESSION_BUS_PAIR|identifier|old-to-new|V4a|X
LEG_CALLS|WORKER_SESSION_CALLS|identifier|old-to-new|V4a|X
LEG_CONFIG_DIR|WORKER_SESSION_CONFIG_DIR|identifier|old-to-new|V4a|X
LEG_CONTEXT|WORKER_SESSION_CONTEXT|env|value|W|X
LEG_COST_LEDGER|WORKER_SESSION_COST_LEDGER|identifier|old-to-new|V4a|X
LEG_DIGEST_BIN|WORKER_SESSION_DIGEST_BIN|identifier|old-to-new|V4a|X
LEG_DIGEST_CHAIN_SLACK_MIN|WORKER_SESSION_DIGEST_CHAIN_SLACK_MIN|identifier|old-to-new|V4a|X
LEG_DIGEST_SETTLE_MAX|WORKER_SESSION_DIGEST_SETTLE_MAX|identifier|old-to-new|V4a|X
LEG_DIGEST_SETTLE_QUIET|WORKER_SESSION_DIGEST_SETTLE_QUIET|identifier|old-to-new|V4a|X
LEG_DIGEST_STATE_DIR|WORKER_SESSION_DIGEST_STATE_DIR|identifier|old-to-new|V4a|X
LEG_DIGEST_STEP_BIN|WORKER_SESSION_DIGEST_STEP_BIN|identifier|old-to-new|V4a|X
LEG_DIGEST_TIMEOUT|WORKER_SESSION_DIGEST_TIMEOUT|identifier|old-to-new|V4a|X
LEG_DOC_AFTER_DRYRUN|WORKER_SESSION_DOC_AFTER_DRYRUN|identifier|old-to-new|V4a|X
LEG_DOC_BEFORE_DRYRUN|WORKER_SESSION_DOC_BEFORE_DRYRUN|identifier|old-to-new|V4a|X
LEG_DOC|WORKER_SESSION_DOC|identifier|old-to-new|V4a|X
LEG_DONE_MARKER|WORKER_SESSION_DONE_MARKER|identifier|old-to-new|V4a|X
LEG_DRIFT|WORKER_SESSION_DRIFT|identifier|old-to-new|V4a|X
LEG_ENV_SCRUB|WORKER_SESSION_ENV_SCRUB|identifier|old-to-new|V4a|X
LEG_EXPLORATION_FLAG_TOKENS|WORKER_SESSION_EXPLORATION_FLAG_TOKENS|identifier|old-to-new|V4a|X
LEG_FAILED_MARKER|WORKER_SESSION_FAILED_MARKER|identifier|old-to-new|V4a|X
LEG_HEADLESS|WORKER_SESSION_HEADLESS|env|value|W|X
LEG_IDENTITY|WORKER_SESSION_IDENTITY|identifier|old-to-new|V4a|X
LEG_JIRA_CLI|WORKER_SESSION_JIRA_CLI|identifier|old-to-new|V4a|X
LEG_JIRA_STATUS|WORKER_SESSION_JIRA_STATUS|identifier|old-to-new|V4a|X
LEG_LABEL_CLASS|WORKER_SESSION_LABEL_CLASS|identifier|old-to-new|V4a|X
LEG_LIST|WORKER_SESSION_LIST|identifier|old-to-new|V4a|X
LEG_LOCKDIR|WORKER_SESSION_LOCKDIR|identifier|old-to-new|V4a|X
LEG_LOG|WORKER_SESSION_LOG|identifier|old-to-new|V4a|X
LEG_MEMORY_MAX|WORKER_SESSION_MEMORY_MAX|identifier|old-to-new|V4a|X
LEG_MODE|WORKER_SESSION_MODE|identifier|old-to-new|V4a|X
LEG_NAME|WORKER_SESSION_NAME|identifier|old-to-new|V4a|X
LEG_OPERATOR_SPLIT_RE|WORKER_SESSION_OPERATOR_SPLIT_RE|identifier|old-to-new|V4a|X
LEG_ORDER|WORKER_SESSION_ORDER|identifier|old-to-new|V4a|X
LEG_PAYLOAD|WORKER_SESSION_PAYLOAD|identifier|old-to-new|V4a|X
LEG_PIDS|WORKER_SESSION_PIDS|identifier|old-to-new|V4a|X
LEG_PID|WORKER_SESSION_PID|identifier|old-to-new|V4a|X
LEG_PREFACE|WORKER_SESSION_PREFACE|identifier|old-to-new|V4a|X
LEG_PRETRUST_CONFIG|WORKER_SESSION_PRETRUST_CONFIG|identifier|old-to-new|V4a|X
LEG_PRETRUST_HOME|WORKER_SESSION_PRETRUST_HOME|identifier|old-to-new|V4a|X
LEG_PRETRUST_KEY|WORKER_SESSION_PRETRUST_KEY|identifier|old-to-new|V4a|X
LEG_PRETRUST_LOCK_TRIES|WORKER_SESSION_PRETRUST_LOCK_TRIES|identifier|old-to-new|V4a|X
LEG_PROFILES|WORKER_SESSION_PROFILES|identifier|old-to-new|V4a|X
LEG_PROFILE|WORKER_SESSION_PROFILE|env|value|W|X
LEG_PROFILE_|WORKER_SESSION_PROFILE_|identifier|old-to-new|V4a|X
LEG_RELEASE_TOKEN|WORKER_SESSION_RELEASE_TOKEN|identifier|old-to-new|V4a|X
LEG_REPO_MAP_TIMEOUT|WORKER_SESSION_REPO_MAP_TIMEOUT|env|value|W|X
LEG_REPO_MAP_TOKENS|WORKER_SESSION_REPO_MAP_TOKENS|env|value|W|X
LEG_REPO_MAP|WORKER_SESSION_REPO_MAP|env|value|W|X
LEG_REPO|WORKER_SESSION_REPO|env|value|W|X
LEG_RESYNC|WORKER_SESSION_RESYNC|identifier|old-to-new|V4a|X
LEG_RE|WORKER_SESSION_RE|identifier|old-to-new|V4a|X
LEG_SANCTIONED|WORKER_SESSION_SANCTIONED|identifier|old-to-new|V4a|X
LEG_SCOPE_WARN|WORKER_SESSION_SCOPE_WARN|identifier|old-to-new|V4a|X
LEG_SCOPE|WORKER_SESSION_SCOPE|identifier|old-to-new|V4a|X
LEG_SCRATCH_OK|WORKER_SESSION_SCRATCH_OK|identifier|old-to-new|V4a|X
LEG_SHIM|WORKER_SESSION_SHIM|identifier|old-to-new|V4a|X
LEG_SH|WORKER_SESSION_SH|identifier|old-to-new|V4a|X
LEG_SKIPPED_MARKER|WORKER_SESSION_SKIPPED_MARKER|identifier|old-to-new|V4a|X
LEG_STALE_MARK|WORKER_SESSION_STALE_MARK|identifier|old-to-new|V4a|X
LEG_STATUSES|WORKER_SESSION_STATUSES|identifier|old-to-new|V4a|X
LEG_SUPPRESS_CR_TRIGGER|WORKER_SESSION_SUPPRESS_CR_TRIGGER|env|value|W|X
LEG_SYSTEMD_RUN|WORKER_SESSION_SYSTEMD_RUN|identifier|old-to-new|V4a|X
LEG_TIMELINE_CHAIN_LEDGER|WORKER_SESSION_TIMELINE_CHAIN_LEDGER|identifier|old-to-new|V4a|X
LEG_TIMELINE_CR_LEDGER|WORKER_SESSION_TIMELINE_CR_LEDGER|identifier|old-to-new|V4a|X
LEG_TIMELINE_WORKER_CLAUDEX|WORKER_SESSION_TIMELINE_WORKER_CLAUDEX|identifier|old-to-new|V4a|X
LEG_TIMELINE_WORKER_GLM|WORKER_SESSION_TIMELINE_WORKER_GLM|identifier|old-to-new|V4a|X
LEG_TIMEOUT|WORKER_SESSION_TIMEOUT|identifier|old-to-new|V4a|X
LEG_TRANSCRIPT|WORKER_SESSION_TRANSCRIPT|identifier|old-to-new|V4a|X
LEG_TURN_CAP|WORKER_SESSION_TURN_CAP|identifier|old-to-new|V4a|X'
while IFS= read -r want; do
  tabbed="$(printf '%s' "$want" | tr '|' '\t')"
  old="${want%%|*}"
  got="$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o { sub(/^[0-9]+\t/, ""); print; exit }')"
  check "V4a-2 row \'$old\'" "$(retired "$want" "$tabbed")" "$got"
done <<EOF
$V4A2_ROWS
EOF

# --- slice V5d: the old judge agent ids are gone ---
for old in console-judge console-judge-ro; do
  check "the registry has no '$old' row" "0" "$(printf '%s\n' "$ROWS" | awk -F'\t' -v o="$old" '$2 == o' | wc -l | tr -d ' ')"
done

I1_NAMES='env-alias|env_alias|legacy-names|legacy_names_on|deprecated-forwarder|cr-merge-gate|cr-signal|bank-preflight\.sh|headed-arm-leg|close-wrapped-leg|clear-cr-marker|leg-pr-open|onsole-kit|onsole-wait|onsole\|chief\)-kit' # old-term-ok: the retired name is the input under test
H1_FILES='scripts/hooks/chief-precompact-snapshot.sh
scripts/hooks/guard-chief-foreground.sh
scripts/hooks/guard-judge-writes.sh
scripts/hooks/guard-rm-writes.sh
scripts/hooks/guard-chief-dispatch.sh
scripts/hooks/block-chokepoint-env-prefix.sh
scripts/hooks/block-read-secrets.sh
scripts/hooks/guard-worker-context-handoff.sh
marketplace/plugins/himmel-ops/hooks/guard-judge-writes.sh
marketplace/plugins/himmel-ops/hooks/guard-rm-writes.sh'
h1_read=0
set --
while IFS= read -r f; do
  [ -f "$ROOT/$f" ] && h1_read=$((h1_read + 1))
  set -- "$@" "$f"
done <<EOF
$H1_FILES
EOF
check "H1 reads all ten files (not vacuous)" 10 "$h1_read"
H1_HITS="$(git -C "$ROOT" grep -n -E "$I1_NAMES" -- "$@")"
h1_rc=$?
check "H1 the swept hooks name no retired path ($H1_HITS)" "1:" "$h1_rc:$H1_HITS"
# shellcheck disable=SC2016
H1_CONTROL='case "$1" in *[cC]onsole-kit/go*) rc=0 ;; esac' # old-term-ok: the retired name is the input under test
check "H1 control: the pattern matches a retired-path arm" yes \
  "$(grep -qE "$I1_NAMES" <<< "$H1_CONTROL" && echo yes || echo no)"
for gone in scripts/handover/console-kit scripts/handover/chief-kit/console-wait.sh scripts/lanes/leg-pr-open.sh; do # old-term-ok: the retired name is the input under test
  check "$gone is gone" "no" "$([ -e "$ROOT/$gone" ] && echo yes || echo no)"
done

# --- an exact seed name sits above every prefix row that would swallow it ---
ORDER="$(printf '%s\n' "$ROWS" | awk -F'\t' '
  { line[NR] = $1; old[NR] = $2; kind[NR] = $4; n = NR }
  END {
    for (p = 1; p <= n; p++) {
      if (kind[p] != "env-prefix" && kind[p] != "do-not-rename") continue
      if (old[p] !~ /_$/) continue
      for (e = p + 1; e <= n; e++) {
        if (kind[e] != "env" && kind[e] != "marker" && kind[e] != "do-not-rename") continue
        if (old[e] ~ /_$/) continue
        if (index(old[e], old[p]) == 1) print old[e] " below " old[p]
      }
    }
  }' | tr '\n' ' ')"
check "exact names above the prefixes that swallow them ($ORDER)" "" "$ORDER"

# --- the dispatched-lane security marker prefix stays out of the rename ---
check "HIMMEL_WORKER is do-not-rename" "do-not-rename keep" "$(awk -F'\t' '$1 == "HIMMEL_WORKER" { print $3 " " $4 }' "$REG")"
check "HIMMEL_CONSOLE_ is do-not-rename" "do-not-rename keep" "$(awk -F'\t' '$1 == "HIMMEL_CONSOLE_" { print $3 " " $4 }' "$REG")"

# Missing required arguments keep these parser probes before any external action.
reject_old_flag() {
  local script="$1" old="$2" want_rc="$3" out rc accepted
  local runner=(bash)
  case "$script" in *.py) runner=(python3 -I) ;; *.mjs) runner=(node) ;; esac
  shift 3
  out="$(bash "$HERE/clean-sandbox.sh" --scratch "$FT/old-flags" -- \
    env "${runner[@]}" "$ROOT/$script" "$@" 2>&1)"
  rc=$?
  check "$script rejects $old with its usage status" "$want_rc" "$rc"
  accepted=no
  case "$out" in *"is deprecated: use"*|*"unbound variable"*) accepted=yes ;; esac
  check "$script does not accept the old $old parser arm" no "$accepted"
}
reject_old_flag scripts/eval/cache-health-cadence.sh --console 64 run --console
reject_old_flag scripts/eval/lane-quality/pilot-4869/pilot.sh --console 1 init --console
reject_old_flag scripts/handover/chief-kit/board.mjs --legs 2 --doc "$FT/missing" --legs unused
reject_old_flag scripts/handover/chief-kit/close-wrapped-worker.sh --console 2 --console
reject_old_flag scripts/handover/chief-kit/headed-arm-worker.sh --console 2 --console
reject_old_flag scripts/handover/chief-kit/worker-digest-step.sh --console 2 --console unused
reject_old_flag scripts/handover/chief-kit/version-status-audit.sh --legs-from 2 --legs-from
reject_old_flag scripts/handover/merge-on-green.sh --leg-doc 10 --leg-doc
reject_old_flag scripts/cleanup/steering-cull-cadence.sh --console 64 run --console
reject_old_flag scripts/cleanup/steering-cull-cadence.sh --console 1 arm --console
reject_old_flag scripts/eval/handover-cost.py --legs-after 2 --legs-after 2026-10-28 --dir "$FT/missing"
reject_old_flag scripts/handover/chief-kit/gen-judge-brief.py --console 2 "$FT/missing.json" --console unused --bucket "$FT/bucket" --handover-root "$FT/root"
reject_old_flag scripts/handover/chief-kit/verdict-go.sh --leg 2 unused NO-GO unused --leg
reject_old_flag scripts/lanes/srt-poc/push-wrapper.sh --leg-branch 20 --leg-branch
reject_old_flag scripts/eval/worker-digest/worker_ledger.py --leg 2 record --digest "$FT/missing.json" --leg N1
reject_old_flag scripts/eval/worker-digest/worker_ledger.py --console 2 record --digest "$FT/missing.json" --console unused

# The last filename aliases must not dispatch even with compatibility enabled.
# Empty argv keeps the waiter and PR publisher before any external action;
# the UI and plugin read only the private handover root / explicit initiative.
mkdir -p "$FT/forwarders/root"
while IFS='|' read -r old new want_rc want_output; do
  out="$(bash "$HERE/clean-sandbox.sh" --scratch "$FT/forwarders" -- \
    env HANDOVER_DIR="$FT/forwarders/root" HIMMEL_REPO="$ROOT" HIMMEL_INITIATIVE=prcheck,pr \
    bash "$ROOT/$old" 2>&1)"
  rc=$?
  check "$old never dispatches" 127 "$rc"
  out="$(bash "$HERE/clean-sandbox.sh" --scratch "$FT/forwarders" -- \
    env HANDOVER_DIR="$FT/forwarders/root" HIMMEL_REPO="$ROOT" HIMMEL_INITIATIVE=prcheck,pr \
    bash "$ROOT/$new" 2>&1)"
  rc=$?
  check "$new retains its canonical status" "$want_rc" "$rc"
  case "$out" in *"$want_output"*) canonical=yes ;; *) canonical=no ;; esac
  check "$new retains its canonical output" yes "$canonical"
done <<'FORWARDERS'
scripts/config-ui/legs.sh|scripts/config-ui/workers.sh|0|{"manifest": null, "workers": []}
marketplace/plugins/himmel-ops/scripts/legs.sh|marketplace/plugins/himmel-ops/scripts/workers.sh|0|prcheck pr
scripts/handover/chief-kit/console-wait.sh|scripts/handover/chief-kit/chief-wait.sh|2|usage: chief-wait.sh
scripts/lanes/leg-burn.sh|scripts/lanes/worker-burn.sh|2|usage: worker-burn.sh
scripts/lanes/leg-pr-open.sh|scripts/lanes/worker-pr-open.sh|1|Usage: worker-pr-open.sh
FORWARDERS

# Valid required arguments distinguish refusal from a silently re-accepted flag.
# --lock-only prevents probes/rendering, and the real lock status reads only
# this scratch doc/root. The mutant changes only the removed parser arm.
mkdir -p "$FT/action-zero/root"
az_doc="$FT/action-zero/root/chief.md"
printf '# chief\n\n## Live state\nlegs: none\n' > "$az_doc"
python3 -I - "$ROOT/scripts/handover/chief-kit/action-zero.sh" "$FT/action-zero/mutant.sh" <<'PY'
import pathlib
import sys
source = pathlib.Path(sys.argv[1]).read_text()
arm = '        --render-workers) render=1; shift ;;'
assert source.count(arm) == 1
pathlib.Path(sys.argv[2]).write_text(source.replace(arm, '        --render-workers|--render-legs) render=1; shift ;;'))
PY
check "action-zero silent-alias mutant was built" 0 "$?"
action_zero_rejects() {
  local script="$1"
  bash "$HERE/clean-sandbox.sh" --scratch "$FT/action-zero/sandbox" -- \
    env bash "$script" --doc "$az_doc" --root "$FT/action-zero/root" \
    --repo "$ROOT" --lock-only --render-legs >"$FT/action-zero/out" 2>&1
  az_probe_rc=$?
  [ "$az_probe_rc" -eq 2 ]
}
action_zero_rejects "$ROOT/scripts/handover/chief-kit/action-zero.sh"
check "action-zero rejects --render-legs with valid doc/root" 0 "$?"
action_zero_rejects "$FT/action-zero/mutant.sh"
check "the full-argv action-zero probe detects silent alias re-acceptance" 1 "$?"
check "the silent-alias mutant succeeds rather than failing to start" 0 "${az_probe_rc:-not-recorded}"
case "$(<"$FT/action-zero/out")" in *"== LOCK (this document)"*free*) reached=yes ;; *) reached=no ;; esac
check "the silent-alias mutant reaches the real lock reader" yes "$reached"
out="$(bash "$HERE/clean-sandbox.sh" --scratch "$FT/action-zero/sandbox" -- \
  env bash "$ROOT/scripts/handover/chief-kit/action-zero.sh" \
  --doc "$az_doc" --root "$FT/action-zero/root" --repo "$ROOT" --lock-only --render-workers 2>&1)"
rc=$?
check "action-zero accepts canonical --render-workers with valid doc/root" 0 "$rc"
case "$out" in *"== LOCK (this document)"*free*) canonical=yes ;; *) canonical=no ;; esac
check "action-zero canonical lock-only control reaches the real lock reader" yes "$canonical"
check "action-zero parser probes leave the scratch doc unchanged" "$(printf '# chief\n\n## Live state\nlegs: none')" "$(<"$az_doc")"

# A full argv must not turn the removed option into the session name.
out="$(bash "$HERE/clean-sandbox.sh" --scratch "$FT/old-flags" -- \
  env bash "$ROOT/scripts/handover/chief-kit/headed-arm-worker.sh" \
  --dry-run --no-profile --console test-chief test-worker "$FT/brief.md" "$FT/signal" 4102444800 "$FT/launch.log" 2>&1)"
rc=$?
check "headed-arm rejects --console with a full launch argv" 2 "$rc"
case "$out" in *"--console was renamed to --chief"*) refused=yes ;; *) refused=no ;; esac
check "headed-arm diagnoses the removed flag before positional parsing" yes "$refused"
case "$out" in *"would exec:"*) launched=yes ;; *) launched=no ;; esac
check "headed-arm never forwards the removed flag as a session name" no "$launched"
check "headed-arm refusal leaves the signal and log untouched" yes "$([ ! -e "$FT/signal" ] && [ ! -e "$FT/launch.log" ] && echo yes || echo no)"
out="$(bash "$HERE/clean-sandbox.sh" --scratch "$FT/old-flags" -- \
  env bash "$ROOT/scripts/handover/chief-kit/headed-arm-worker.sh" \
  --dry-run --no-profile --chief test-chief test-worker "$FT/brief.md" "$FT/signal" 4102444800 "$FT/launch.log" claude-sonnet-5-5 2>&1)"
rc=$?
check "headed-arm still accepts --chief with a full launch argv" 0 "$rc"
case "$out" in *" test-worker $FT/brief.md $FT/signal 4102444800 $FT/launch.log claude-sonnet-5-5 "*) aligned=yes ;; *) aligned=no ;; esac
check "headed-arm canonical launch keeps positional arguments aligned" yes "$aligned"
case "$out" in *"HIMMEL_CONSOLE_NAME=test-chief "*) routed=yes ;; *) routed=no ;; esac
check "headed-arm canonical chief retains the bus wire identity" yes "$routed"

# The old Telegram auto-action op names are plain unknown tokens: they enable nothing,
# and the renamed op still enables itself (negative control).
if command -v bun >/dev/null 2>&1; then
  ops="$(env AUTO_ACTION_TS="$ROOT/scripts/telegram/auto-action.ts" bun -e '
    const { parseEnabledOps, KNOWN_OPS } = await import(process.env.AUTO_ACTION_TS);
    const on = (v) => [...parseEnabledOps(v, KNOWN_OPS)].join(",");
    console.log(["launch-leg", "launch-bypass-leg", "relaunch-console", "launch-worker", "relaunch-chief"].map(on).join("|"));
  ' 2>&1)"
  check "auto-action.ts enables the renamed ops only, never the old op names" "|||launch-worker|relaunch-chief" "$ops"
else
  echo "SKIP: bun absent, auto-action.ts old-op rows not run" >&2
fi

if [ "$FAIL" -ne 0 ]; then
  echo "test-rename-aliases: $FAIL failed, $PASS passed" >&2
  exit 1
fi
echo "test-rename-aliases: $PASS passed"
