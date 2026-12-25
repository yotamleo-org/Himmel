#!/usr/bin/env bash
# evidence: rules.yaml has zero noDataState: NoData rules and defines himmel_observability_dark_data matching alerts.rules.yml HimmelObservabilityDarkData, with promtool unit tests passing when promtool is available.
# verify: fix
# mutate: scripts/observability/provisioning/alerting/rules.yaml::              expr: (absent(session_dead_total) or absent(hook_chain_skip_log_unreadable)) and on() (up{job="flow-exporter"} == 1)
# not-shown: live Grafana API readback after restart-stack.sh grafana on main, which runs on the station after merge (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
rules="scripts/observability/provisioning/alerting/rules.yaml"
prom="scripts/observability/alerts.rules.yml"
[ -f "$rules" ] && [ -f "$prom" ] || fail "alert rule files missing"

nodata="$(grep -cE '^[[:space:]]*noDataState:[[:space:]]*NoData([[:space:]]*#.*)?$' "$rules" || true)"
[ "$nodata" -eq 0 ] || fail "rules.yaml still has $nodata noDataState: NoData rule(s)"

want_expr='(absent(session_dead_total) or absent(hook_chain_skip_log_unreadable)) and on() (up{job="flow-exporter"} == 1)'
grep -qF -- "- uid: himmel_observability_dark_data" "$rules" || fail "himmel_observability_dark_data missing from rules.yaml"
grep -qF -- "$want_expr" "$rules" || fail "dark-data expr missing from rules.yaml"
grep -qF -- "- alert: HimmelObservabilityDarkData" "$prom" || fail "HimmelObservabilityDarkData missing from alerts.rules.yml"
grep -qF -- "$want_expr" "$prom" || fail "dark-data expr missing from alerts.rules.yml"

bash scripts/observability/test-promtool-validation.sh >/dev/null || fail "test-promtool-validation.sh failed"
echo "EVIDENCE-CLAIM holds"
