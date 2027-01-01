#!/usr/bin/env bash
# scripts/guardrails/test-gitleaks-long-app-token.sh: every gitleaks config Himmel ships stops the long form of a
# GitHub App token (ghs_ and 100 or more characters) and leaves the prefix alone in a sentence.
# Promise: without this, a long GitHub App token could be committed here, in an adopted project or in a vault unseen.
set -uo pipefail

REPO_ROOT="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)" || exit 2
if ! command -v gitleaks >/dev/null 2>&1; then
    echo "SKIP: gitleaks not installed on this host"
    exit 0
fi
WS="$(mktemp -d -t gitleaks-long-app-token.XXXXXX)" || exit 2
trap 'rm -rf "$WS"' EXIT

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

part='Ab3dE6gH9kLmN2pQ5rS8tUvW1xYz4aBc7'
mkdir "$WS/token" "$WS/words"
printf 'value: ghs%s_%s_%s-%s.%s\n' '' HIMMELFIXTURE_1234567 "$part" "$part" "${part:0:15}" > "$WS/token/f.txt"
printf 'the ghs_ prefix of an app, see ghs_installation_notes.for-every-worker\n' > "$WS/words/f.txt"

for config in .gitleaks.toml scripts/precommit-packs/gitleaks-default.toml templates/fork-precommit/gitleaks.toml \
              templates/luna-second-brain/.gitleaks.toml; do
    rm -f "$WS/report.json"
    gitleaks dir "$WS/token" --no-banner -c "$REPO_ROOT/$config" --report-format json --report-path "$WS/report.json" >/dev/null 2>&1
    rc=$?
    if [ "$rc" = 1 ] && grep -q '"RuleID": *"himmel-github-app-token-long"' "$WS/report.json"; then
        pass "$config stops the long token"
    else
        fail "$config stops the long token (rc=$rc)"
    fi
    if gitleaks dir "$WS/words" --no-banner -c "$REPO_ROOT/$config" >/dev/null 2>&1; then
        pass "$config leaves the prefix in a sentence alone"
    else
        fail "$config leaves the prefix in a sentence alone"
    fi
done

[ "$failures" -eq 0 ] || { echo "$failures FAILURE(S)"; exit 1; }
echo "ALL PASS"
