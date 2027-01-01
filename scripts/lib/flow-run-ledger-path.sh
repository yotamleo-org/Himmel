#!/usr/bin/env bash
# Flow-run ledger path resolver.
flow_run_ledger_path() {
    if [ -n "${HIMMEL_FLOW_RUNS_LEDGER:-}" ]; then
        printf '%s\n' "$HIMMEL_FLOW_RUNS_LEDGER"
        return 0
    fi
    local home="${HOME:-}"
    printf '%s/.himmel/flow-runs.jsonl\n' "$home"
}
