#!/usr/bin/env bash
# Smoke test for the luna template's graphify-out ignore block + RETASK-nonce
# gitleaks allowlist.
#
# Asserts:
#   1. `git check-ignore` matches graphify-out/graph.json under the template
#      .gitignore.
#   2. Baseline (RED): the same RETASK nonce leaks under the template's
#      ruleset WITHOUT the new allowlist regex — proves the nonce would
#      otherwise trip the generic-api-key rule, not that gitleaks silently
#      no-ops on this fixture.
#   3. A RETASK nonce alone (e.g. `token="Y-N204-a68d71"`) does NOT leak  # gitleaks:allow
#      against the template .gitleaks.toml (GREEN — the new allowlist entry
#      is what suppresses the baseline finding above).
#   4. RED-preserving control: the same nonce SUFFIXED with a real-looking
#      credential still leaks — the allowlist regex is anchored to the exact
#      nonce shape, not a prefix match. The finding's own `.Secret` field
#      (not the whole report) is checked for the nonce prefix, so an
#      unrelated rule matching only the suffix does not count as proof the
#      allowlist anchor still holds.
#   5-7. The same baseline / allowlisted / anchor-control shape
#      for the 16-hex nonce (`B-N44-<16 hex>`): allowlisted, while a 17-hex
#      tail and a credential-suffixed 16-hex nonce still leak.
#
# `run_gitleaks` classifies gitleaks' own exit code rather than treating any
# nonzero as "leak found": 0 = clean, 1 = leak found (gitleaks' documented
# --exit-code default), anything else = a scanner/config error, which fails
# the assertion regardless of which outcome was expected.
#
# Skips (with an explicit SKIP verdict, never a silent pass) if gitleaks is
# not on PATH.
#
# Platform guard: Git Bash on Windows / any POSIX bash 3.2+.
#
# Usage: bash scripts/test-template-graphify-ignore.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMPL="$ROOT/templates/luna-second-brain"
fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }
skip() { echo "SKIP - $1"; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/template-graphify-ignore.XXXXXX")" || {
    echo "FAIL - mktemp -d failed" >&2
    exit 1
}
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/repo"
git init -q "$WORK/repo"
git -C "$WORK/repo" config core.excludesFile /dev/null
cp "$TMPL/.gitignore" "$WORK/repo/.gitignore"
if git -C "$WORK/repo" check-ignore -q graphify-out/graph.json; then
    ok "template .gitignore matches graphify-out/graph.json"
else
    bad "template .gitignore does NOT match graphify-out/graph.json"
fi

if git -C "$WORK/repo" check-ignore -q handovers/u/b/verdicts/J1/scratch/x.sh; then
    ok "template .gitignore matches handovers/**/verdicts/*/scratch/"
else
    bad "template .gitignore does NOT match handovers/**/verdicts/*/scratch/"
fi
if git -C "$WORK/repo" check-ignore -q handovers/u/b/verdicts/J1/verdict.md; then
    bad "template .gitignore wrongly ignores a verdict file (handovers/**/verdicts/*/verdict.md)"
else
    ok "template .gitignore does not ignore verdict files"
fi

EV=handovers/u/b/specs/audits/2026-11-16-recovery-evidence
for f in "$EV/t5-predicate/station-copy/mirror/X.md" "$EV/station-copy/state/run.log"; do
    if git -C "$WORK/repo" check-ignore -v "$f" >"$WORK/ci.out"; then
        ok "template .gitignore matches bulk evidence $f ($(cut -f1 "$WORK/ci.out"))"
    else
        bad "template .gitignore does NOT match bulk evidence $f"
    fi
done
for f in "$EV/RESULT.md" "$EV/README.md" "$EV/t5-core-acceptance/DISPOSITIONS.md" "$EV/station-copy.md" "$EV/my-station-copy/X.md"; do
    if git -C "$WORK/repo" check-ignore -q "$f"; then
        bad "template .gitignore wrongly ignores curated evidence $f"
    else
        ok "template .gitignore does not ignore curated evidence $f"
    fi
done

if ! command -v gitleaks >/dev/null 2>&1; then
    skip "gitleaks not on PATH — nonce-allowlist rows not run"
elif ! command -v jq >/dev/null 2>&1; then
    skip "jq not on PATH — nonce-allowlist rows not run"
else
    FIX="$WORK/fixtures"
    mkdir -p "$FIX"
    printf 'token="Y-N204-a68d71"\n' > "$FIX/nonce-alone.txt" # gitleaks:allow
    fx_a='Y-N204-a68d71-sk_'
    fx_b='live_'
    fx_c='4eC39HqLyj'
    fx_d='WDarjtT1zdp7dc'
    printf 'token="%s%s%s%s"\n' "$fx_a" "$fx_b" "$fx_c" "$fx_d" > "$FIX/nonce-suffixed.txt"

    BASELINE_CFG="$WORK/gitleaks-baseline.toml"
    grep -vF '[A-Z]{1,3}-' "$TMPL/.gitleaks.toml" > "$BASELINE_CFG"

    run_gitleaks() {
        gitleaks detect --no-git --source "$1" \
            --config "$2" --no-banner \
            --report-path "$3" --report-format json >/dev/null 2>&1
        GITLEAKS_RC=$?
    }

    BASELINE_REPORT="$WORK/report-baseline.json"
    run_gitleaks "$FIX/nonce-alone.txt" "$BASELINE_CFG" "$BASELINE_REPORT"
    case "$GITLEAKS_RC" in
        1)
            if jq -e --arg nonce 'Y-N204-a68d71' \
                'any(.[]; .RuleID == "generic-api-key" and (.Secret // "") == $nonce)' \
                "$BASELINE_REPORT" >/dev/null 2>&1; then
                ok "baseline (no new allowlist entry): bare RETASK nonce leaks"
            else
                bad "baseline leaked but no generic-api-key finding's Secret is the bare nonce — not proof the RED control is real, not a scanner/config error"
            fi
            ;;
        0) bad "baseline: bare RETASK nonce does NOT leak even without the new allowlist entry — the RED control is vacuous" ;;
        *) bad "baseline: gitleaks scanner error (rc=$GITLEAKS_RC), not a leak verdict" ;;
    esac

    run_gitleaks "$FIX/nonce-alone.txt" "$TMPL/.gitleaks.toml" /dev/null
    case "$GITLEAKS_RC" in
        0) ok "bare RETASK nonce does not leak (allowlisted)" ;;
        1) bad "bare RETASK nonce still leaks — allowlist regex not matching" ;;
        *) bad "nonce-alone: gitleaks scanner error (rc=$GITLEAKS_RC), not a leak verdict" ;;
    esac

    SUFFIX_REPORT="$WORK/report-suffixed.json"
    run_gitleaks "$FIX/nonce-suffixed.txt" "$TMPL/.gitleaks.toml" "$SUFFIX_REPORT"
    case "$GITLEAKS_RC" in
        1)
            if jq -e --arg nonce 'Y-N204-a68d71' \
                'any(.[]; (.Secret // "") | contains($nonce))' \
                "$SUFFIX_REPORT" >/dev/null 2>&1; then
                ok "nonce-suffixed real-looking credential still leaks, detected secret covers the nonce prefix (control)"
            else
                bad "nonce-suffixed leaked but no finding's Secret field covers the nonce prefix — an unrelated rule matched the suffix alone, not proof the allowlist anchor still holds"
            fi
            ;;
        0) bad "nonce-suffixed real-looking credential did NOT leak — allowlist regex over-matches" ;;
        *) bad "nonce-suffixed: gitleaks scanner error (rc=$GITLEAKS_RC), not a leak verdict" ;;
    esac

    NONCE16='B-N44-b5c0792bbc9bdc03'
    printf 'token="B-N44-b5c0792bbc9bdc03"\n' > "$FIX/nonce16-alone.txt" # gitleaks:allow
    printf 'token="B-N44-b5c0792bbc9bdc035"\n' > "$FIX/nonce17-alone.txt" # gitleaks:allow
    printf 'token="B-N44-b5c0792bbc9bdc03-x9Kq2mZ7vLp4Rt8w"\n' > "$FIX/nonce16-suffixed.txt" # gitleaks:allow

    leaks_with_secret() {
        run_gitleaks "$1" "$2" "$3"
        [ "$GITLEAKS_RC" -eq 1 ] || return 1
        jq -e --arg nonce "$NONCE16" --arg mode "$4" \
            'any(.[]; .RuleID == "generic-api-key" and ((.Secret // "") | if $mode == "eq" then . == $nonce else startswith($nonce) end))' \
            "$3" >/dev/null 2>&1
    }

    if leaks_with_secret "$FIX/nonce16-alone.txt" "$BASELINE_CFG" "$WORK/report-16-baseline.json" eq; then
        ok "baseline (no new allowlist entry): bare 16-hex RETASK nonce leaks"
    else
        bad "baseline: bare 16-hex RETASK nonce does not leak under the stripped config (rc=$GITLEAKS_RC) — the RED control is vacuous"
    fi

    run_gitleaks "$FIX/nonce16-alone.txt" "$TMPL/.gitleaks.toml" /dev/null
    case "$GITLEAKS_RC" in
        0) ok "bare 16-hex RETASK nonce does not leak (allowlisted)" ;;
        1) bad "bare 16-hex RETASK nonce still leaks — allowlist hex bound is narrower than 16" ;;
        *) bad "nonce16-alone: gitleaks scanner error (rc=$GITLEAKS_RC), not a leak verdict" ;;
    esac

    if leaks_with_secret "$FIX/nonce17-alone.txt" "$TMPL/.gitleaks.toml" "$WORK/report-17.json" prefix; then
        ok "17-hex tail still leaks — allowlist hex bound stops at 16 (control)"
    else
        bad "17-hex tail did NOT leak with the nonce in .Secret (rc=$GITLEAKS_RC) — allowlist over-matches past 16 hex"
    fi
    if leaks_with_secret "$FIX/nonce16-suffixed.txt" "$TMPL/.gitleaks.toml" "$WORK/report-16-suffixed.json" prefix; then
        ok "16-hex nonce + credential suffix still leaks, detected secret covers the nonce prefix (control)"
    else
        bad "16-hex nonce + credential suffix did NOT leak with the nonce in .Secret (rc=$GITLEAKS_RC) — allowlist anchor lost"
    fi
fi

echo "----"
if [ "$fails" -eq 0 ]; then
    echo "PASS: template-graphify-ignore ($0)"
    exit 0
else
    echo "FAIL: $fails failure(s) in template-graphify-ignore ($0)" >&2
    exit 1
fi
