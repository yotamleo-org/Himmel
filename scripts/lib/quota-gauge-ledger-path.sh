#!/usr/bin/env bash
# Quota-gauge ledger path resolver.
quota_gauge_ledger_path() {
    if [ -n "${HIMMEL_QUOTA_GAUGE_LEDGER:-}" ]; then
        printf '%s\n' "$HIMMEL_QUOTA_GAUGE_LEDGER"
        return 0
    fi
    local home="${HOME:-}"
    printf '%s/.himmel/quota-gauge.jsonl\n' "$home"
}
