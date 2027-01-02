#!/usr/bin/env bash
# Tests for scripts/lib/review-high-risk-diff.sh.
# Hermetic: GH_CMD is a PATH-independent stub; the suite never talks to GitHub.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/review-high-risk-diff.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/review-high-risk-diff.sh"

PASS=0; FAIL=0; TMP=""
pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; [ $# -lt 2 ] || printf '    %s\n' "$2"; FAIL=$((FAIL+1)); }
# shellcheck disable=SC2329,SC2317
cleanup() { [ -z "$TMP" ] || rm -rf "$TMP" 2>/dev/null || true; }
trap cleanup EXIT

TMP=$(mktemp -d) || { echo "FATAL: mktemp -d failed"; exit 1; }
cat > "$TMP/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_STUB_ARGS"
if [ "$1" = "pr" ] && [ "$2" = "view" ]; then
    [ "${GH_STUB_TOTAL_RC:-0}" -eq 0 ] || exit "$GH_STUB_TOTAL_RC"
    printf '%s\n' "${GH_STUB_TOTAL_JSON:-}"
elif [ "$1" = "api" ]; then
    [ "${GH_STUB_FILES_RC:-0}" -eq 0 ] || exit "$GH_STUB_FILES_RC"
    printf '%s\n' "${GH_STUB_FILES_PAGES:-}"
else
    exit 1
fi
EOF
chmod +x "$TMP/gh" || { echo "FATAL: chmod failed"; exit 1; }
export GH_CMD="$TMP/gh"
export GH_STUB_ARGS="$TMP/args"

probe() {
    local total_json="$1" files_pages="$2" total_rc="${3:-0}" files_rc="${4:-0}"
    : > "$GH_STUB_ARGS"
    OUT=""; RC=0
    OUT=$(GH_STUB_TOTAL_JSON="$total_json" GH_STUB_FILES_PAGES="$files_pages" \
          GH_STUB_TOTAL_RC="$total_rc" GH_STUB_FILES_RC="$files_rc" \
          cr_diff_is_high_risk octo demo 42) || RC=$?
}
expect() {
    local want_rc="$1" want_out="$2" label="$3"
    if [ "$RC" -eq "$want_rc" ] && [ "$OUT" = "$want_out" ]; then
        pass "$label"
    else
        fail "$label" "rc=$RC want=$want_rc; out='$OUT' want='$want_out'"
    fi
}
total_json() { printf '{"changedFiles":%s}' "$1"; }
risk_page() { printf '[{"filename":"%s","status":"modified"}]' "$1"; }

echo "test-cr-high-risk-diff.sh"

probe "$(total_json 1)" "$(risk_page README.md)"
expect 1 "" "ordinary README diff -> rc 1"
if grep -Fxq 'pr view 42 --repo octo/demo --json changedFiles' "$GH_STUB_ARGS" \
   && grep -Fxq 'api --paginate repos/octo/demo/pulls/42/files' "$GH_STUB_ARGS"; then
    pass "total (pr view) and paginated file list are both requested"
else
    fail "total (pr view) and paginated file list are both requested" "args: $(cat "$GH_STUB_ARGS")"
fi

for path in \
    scripts/hooks/pre-tool.sh \
    .claude/settings.json \
    .claude/settings.local.json \
    .codex/hooks.json \
    .codex/hook-chains.conf \
    scripts/guardrails/lib.sh \
    tools/nightly-cadence-runner.sh \
    scripts/luna/pipeline-cadence.sh \
    scripts/check-ci.sh \
    scripts/cr/clear-review-marker.sh \
    scripts/cr/pr-merge.sh \
    scripts/cr/critic-panel.sh \
    scripts/cr/ledger-append.sh \
    .claude/commands/pr-check.md \
    .agents/skills/pr-check/SKILL.md \
    marketplace/plugins/himmel-ops/hooks/hooks.json \
    .codex/run-hook.cmd \
    .codex/run-hook.sh \
    .codex/codex-hook-adapter.sh \
    .codex/verify-hooks.js \
    scripts/lib/coderabbit-signal.sh \
    scripts/lib/review-merge-gate.sh \
    .pre-commit-config.yaml
do
    probe "$(total_json 1)" "$(risk_page "$path")"
    expect 0 "$path" "high-risk path classified: $path"
done

probe "$(total_json 1)" "$(risk_page scripts/handover/merge-on-green.sh)"
expect 0 "scripts/handover/merge-on-green.sh" "post-gate merge driver is HIGH-RISK (merge-on-green.sh)"

for path in cr-scores.sh cr-tune.sh coderabbit-count.mjs standards-cadence.sh known-findings.sh \
    known-findings.json critics.json perspectives/evidence-claim.md perspectives/outside-security.md \
    install-cr-gate.sh set-impl-family.sh blast-scope.cjs critic-pair.cjs single-family.sh \
    claude-floor.mjs; do
    probe "$(total_json 1)" "$(risk_page "scripts/handover/$path")"
    expect 0 "scripts/handover/$path" "high-risk path classified: scripts/handover/$path"
done
case "$(declare -f cr_paths_are_high_risk)" in
    *scripts/handover/standards-cadence.sh*) pass "standards-cadence.sh is named at its new place, not only matched by its base name" ;;
    *) fail "standards-cadence.sh is named at its new place, not only matched by its base name" ;;
esac
probe "$(total_json 1)" "$(risk_page scripts/handover/perspectives/not-moved.md)"
expect 1 "" "a page that did not move stays ordinary"

probe "" "" 1 0
expect 2 "query-failed" "gh total (pr view) query failure -> rc 2"
probe "$(total_json 1)" "" 0 1
expect 2 "query-failed" "gh paginated file-list query failure -> rc 2"
probe '{not-json' "$(risk_page README.md)"
expect 2 "malformed-response" "malformed total JSON -> rc 2"
probe '{"changedFiles":"1"}' "$(risk_page README.md)"
expect 2 "malformed-response" "non-numeric changedFiles -> rc 2"
probe "$(total_json 1)" '{}'
expect 2 "malformed-response" "non-array files -> rc 2"
probe "$(total_json 101)" "$(risk_page README.md)"
expect 2 "truncated-files:1/101" "truncated files list -> rc 2"

MULTI_PAGE=$(printf '%s\n%s' "$(risk_page README.md)" "$(risk_page scripts/hooks/deep.sh)")
probe "$(total_json 2)" "$MULTI_PAGE"
expect 0 "scripts/hooks/deep.sh" "protected path visible only on page 2 of a paginated response -> HIGH RISK"

probe "$(total_json 3)" "$MULTI_PAGE"
expect 2 "truncated-files:2/3" "flattened multi-page count is still checked against changedFiles"

probe "$(total_json 2)" '[{"filename":"scripts/hooks/one.sh","status":"modified"},{"filename":"scripts/lib/cr-two.sh","status":"added"}]'
expect 0 "scripts/hooks/one.sh,scripts/lib/cr-two.sh" "multiple matches are comma-joined"

probe "$(total_json 1)" '[{"filename":"docs/moved.sh","status":"renamed","previous_filename":"scripts/hooks/old.sh"}]'
expect 2 "renamed-file:docs/moved.sh" "rename-out of a protected path fails closed"
probe "$(total_json 1)" '[{"filename":"scripts/hooks/in.sh","status":"renamed","previous_filename":"docs/old.sh"}]'
expect 2 "renamed-file:scripts/hooks/in.sh" "rename-in is also cannot-determine"
probe "$(total_json 1)" "$(risk_page README.md)"
expect 1 "" "a non-rename status stays ordinary"

probe "$(total_json 1)" '[{"filename":"scripts/hooks/x.sh"}]'
expect 2 "malformed-response" "absent status field fails closed, not open"

probe "$(total_json 1)" '[{"filename":"docs/moved.sh","status":"renamed"}]'
expect 2 "malformed-response" "renamed entry missing previous_filename fails closed, not open"

probe_paths() {
    OUT=""; RC=0
    OUT=$(printf '%s\n' "$1" | cr_paths_are_high_risk) || RC=$?
}

probe_paths "scripts/hooks/foo.sh"
expect 0 "scripts/hooks/foo.sh" "cr_paths_are_high_risk: hooks path on stdin -> rc 0, matched"

probe_paths "docs/internals/enforcement.md"
expect 1 "" "cr_paths_are_high_risk: docs-only path on stdin -> rc 1, empty"

probe_paths "tools/nightly-cadence-runner.sh"
expect 0 "tools/nightly-cadence-runner.sh" "cr_paths_are_high_risk: *cadence* basename outside listed dirs -> rc 0"

probe_paths ""
expect 1 "" "cr_paths_are_high_risk: empty stdin -> rc 1"

probe_paths "scripts/hooks/stdin-fix.sh"
expect 0 "scripts/hooks/stdin-fix.sh" "cr_paths_are_high_risk: RED control -- stdin fix is load-bearing (a high-risk path on stdin must reach rc 0, not the pre-fix always-rc-1)"

echo
echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
