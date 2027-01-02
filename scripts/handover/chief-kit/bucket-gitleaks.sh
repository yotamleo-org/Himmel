#!/usr/bin/env bash
# bucket-gitleaks.sh — gitleaks pre-check of a handover-bucket file before it is written or committed.
set -u
case "${1:-}" in
-h|--help)
  cat <<'EOF'
bucket-gitleaks.sh: run gitleaks on a handover-bucket file before it is written or committed.
Usage: bucket-gitleaks.sh [--lines] [--config <toml>] <file>
Prints one line, "GITLEAKS ok" or "GITLEAKS FINDING <rule>[,<rule>]" (never the matched text).
--lines adds " line <n>[,<n>]" to a finding.
Config: --config, else the vault's .gitleaks.toml, else the vault template's, else gitleaks' defaults.
Exit: 0 clean, 1 findings, 2 usage, missing file or unusable gitleaks.
EOF
  exit 2 ;;
esac
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
lines=0
if [ "${1:-}" = "--lines" ]; then lines=1; shift; fi
cfg=""
if [ "${1:-}" = "--config" ]; then cfg="${2:-}"; shift 2 2>/dev/null || shift; fi
file="${1:-}"
if [ -z "$file" ] || [ ! -f "$file" ]; then printf 'GITLEAKS error: no such file: %s\n' "$file"; exit 2; fi
command -v gitleaks >/dev/null 2>&1 || { printf 'GITLEAKS error: gitleaks not installed\n'; exit 2; }
if [ -z "$cfg" ]; then
    vault="$(bash "$HERE/vault-status.sh" --path 2>/dev/null)"
    [ -n "$vault" ] && [ -f "$vault/.gitleaks.toml" ] && cfg="$vault/.gitleaks.toml"
fi
template="$HERE/../../../templates/luna-second-brain/.gitleaks.toml"
[ -z "$cfg" ] && [ -f "$template" ] && cfg="$template"
report="$(mktemp "${TMPDIR:-/tmp}/bucket-gitleaks.XXXXXX")" || { printf 'GITLEAKS error: mktemp failed\n'; exit 2; }
trap 'rm -f "$report"' EXIT
gitleaks detect --no-git --no-banner --redact -f json -r "$report" ${cfg:+--config "$cfg"} --source "$file" >/dev/null 2>&1
rc=$?
case "$rc" in
    0) printf 'GITLEAKS ok\n'; exit 0 ;;
    1)
        rules="$(grep -o '"RuleID": *"[^"]*"' "$report" 2>/dev/null | sed 's/.*"\([^"]*\)"$/\1/' | sort -u | paste -sd, -)"
        at=""
        [ "$lines" -eq 0 ] || at=" line $(sed -n 's/^ *"StartLine": *\([0-9][0-9]*\).*/\1/p' "$report" | sort -nu | paste -sd, -)"
        printf 'GITLEAKS FINDING %s%s\n' "${rules:-unknown}" "$at"
        exit 1 ;;
    *) printf 'GITLEAKS error: gitleaks exited %s\n' "$rc"; exit 2 ;;
esac
