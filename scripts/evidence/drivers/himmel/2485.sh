#!/usr/bin/env bash
# evidence: rules.yaml has zero noDataState: NoData rules and defines himmel_observability_dark_data matching alerts.rules.yml HimmelObservabilityDarkData, with promtool unit tests passing when promtool is available.
# verify: data
# not-shown: live Grafana API readback after restart-stack.sh grafana on main, which runs on the station after merge (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
rules="scripts/observability/provisioning/alerting/rules.yaml"
prom="scripts/observability/alerts.rules.yml"
[ -f "$rules" ] && [ -f "$prom" ] || fail "alert rule files missing"

nodata="$(grep -cE '^[[:space:]]*noDataState:[[:space:]]*NoData[[:space:]]*(#.*)?$' "$rules" || true)"
[ "$nodata" -eq 0 ] || fail "rules.yaml still has $nodata noDataState: NoData rule(s)"

extract_expr() {
  awk -v marker="$2" '
    $0 ~ ("^[[:space:]]*" marker "[[:space:]]*$") { found=1; next }
    found && /^[[:space:]]*- (uid|alert):/ { exit }
    found && /^[[:space:]]*expr:[[:space:]]*/ {
      sub(/^[[:space:]]*expr:[[:space:]]*/, "")
      sub(/[[:space:]]*$/, "")
      print
      exit
    }
  ' "$1"
}

want_expr='max(absent(up{job="flow-exporter"}) or ((absent(session_dead_total) or absent(hook_chain_skip_log_unreadable) or ((absent(hook_chain_budget_events_recent{action="skip"}) or absent(hook_chain_budget_events_recent{action="deny"})) and on() (hook_chain_skip_log_unreadable == 0))) and on() (up{job="flow-exporter"} == 1)))'
got_rules_expr="$(extract_expr "$rules" "- uid: himmel_observability_dark_data")"
got_prom_expr="$(extract_expr "$prom" "- alert: HimmelObservabilityDarkData")"
[ "$got_rules_expr" = "$want_expr" ] || fail "rules.yaml himmel_observability_dark_data expr mismatch: '$got_rules_expr'"
[ "$got_prom_expr" = "$want_expr" ] || fail "alerts.rules.yml HimmelObservabilityDarkData expr mismatch: '$got_prom_expr'"

grep -qF '"kind": "cadence:grafana-Observability_scrape_target_or_expected_metrics_absent"' scripts/telegram/message-classes.json \
  || fail "message-classes.json has no class for the rule's alert"

bash scripts/observability/test-promtool-validation.sh >/dev/null || fail "test-promtool-validation.sh failed"
echo "EVIDENCE-CLAIM holds"
