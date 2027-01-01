#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# scripts/cr/test-critic-panel.sh -- TDD tests for critic-panel.sh.
# Bash 3.2 safe.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

unset HIMMEL_REPO CR_PROFILE CRITIC_PANEL_TIERS CRITIC_LEDGER_APPEND CR_LEDGER \
    CRITIC_FIRST_PASS CRITICS_JSON CRITIC_PARALLEL CRITIC_TIMEOUT_SECS \
    CRITIC_PANEL_TOTAL_TIMEOUT_SECS CRITIC_PANEL_STARTED_AT \
    CR_TRIVIALITY_OVERRIDE CRITICS_LOCAL_JSON CRITICS_BASE_JSON 2>/dev/null || true

HERE="$(cd "$(dirname "$0")" && pwd)"
PANEL="$HERE/critic-panel.sh"
# shellcheck source=scripts/lib/timeout-bin.sh
# shellcheck disable=SC1091
. "$HERE/../lib/timeout-bin.sh"
tmp="$(mktemp -d -t critic-panel-test.XXXXXX)"
# shellcheck disable=SC2064
trap "rm -rf $tmp" EXIT
mkdir -p "$tmp/home"
export HOME="$tmp/home" HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$tmp/himmelctl-cache"
export HIMMELCTL_CACHE_DIR="$tmp/himmelctl-cache"
export HIMMEL_FLOW_RUNS_LEDGER="$tmp/flow-runs.jsonl"
fails=0

LEDGER_NOOP="$tmp/ledger-noop.sh"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$LEDGER_NOOP"
chmod +x "$LEDGER_NOOP"
export CRITIC_LEDGER_APPEND="$LEDGER_NOOP"
printf '#!/bin/sh\nexit 97\n' > "$tmp/codex-default"; chmod +x "$tmp/codex-default"
export CFP_CODEX_DISPATCH="$tmp/codex-default" CRITIC_CODEX_DISPATCH="$tmp/codex-default"
_skips=0

check() {
    if [ "$2" = "$3" ]; then
        echo "ok - $1"
    else
        echo "FAIL - $1: got [$2] want [$3]"
        fails=$((fails + 1))
    fi
}

check_contains() {
    if grepq "$2" -F -- "$3"; then
        echo "ok - $1"
    else
        echo "FAIL - $1: expected to contain [$3]"
        fails=$((fails + 1))
    fi
}

skip() {
    echo "SKIP - $1"
    _skips=$((_skips + 1))
}

STUB_PY="$HERE/testdata/stub-cfp.py"

STUB="$tmp/stub-cfp.sh"
printf '%s\n' '#!/usr/bin/env bash' > "$STUB"
printf 'exec python3 "%s" "$@"\n' "$STUB_PY" >> "$STUB"
chmod +x "$STUB"

python3 - "$tmp" <<'PYEOF'
import sys, json, os
tmp = sys.argv[1]
data_all = {'panel': [
    {'slug': 'qwen3coder', 'model': 'qwen/qwen3-coder-480b-a35b-instruct', 'provider': 'nvidia', 'tier': 'free'},
    {'slug': 'gptoss',     'model': 'openai/gpt-oss-120b',                 'provider': 'nvidia', 'tier': 'free'},
    {'slug': 'kimi',       'model': 'moonshotai/kimi-k2.6',                'provider': 'nvidia', 'tier': 'free'},
]}
data_paid = {'panel': [
    {'slug': 'qwen3coder', 'model': 'qwen/qwen3-coder-480b-a35b-instruct', 'provider': 'nvidia', 'tier': 'free'},
    {'slug': 'gptoss',     'model': 'openai/gpt-oss-120b',                 'provider': 'nvidia', 'tier': 'free'},
    {'slug': 'kimi',       'model': 'moonshotai/kimi-k2.6',                'provider': 'nvidia', 'tier': 'paid'},
]}
data_fail = {'panel': [{'slug': 'kimi', 'model': 'moonshotai/kimi-k2.6', 'provider': 'nvidia', 'tier': 'free'}]}
for nm, d in [('critics-all', data_all), ('critics-paid', data_paid), ('critics-allfail', data_fail)]:
    open(os.path.join(tmp, nm + '.json'), 'w').write(__import__('json').dumps(d))
PYEOF

DIFF='diff --git a/foo.sh b/foo.sh
index 0000000..1111111 100644
--- a/foo.sh
+++ b/foo.sh
@@ -1,2 +1,8 @@
 line
+null check missing
+another line
+x = 1
+unused
+rename me
+bar
+baz'

ANCHOR_SLUG="$(sed -n 's/^ANCHOR_SLUG="\(.*\)"$/\1/p' "$PANEL")"
ANCHOR_MODEL="$(sed -n 's/^ANCHOR_MODEL="\(.*\)"$/\1/p' "$PANEL")"
ANCHOR_PROVIDER="$(sed -n 's/^ANCHOR_PROVIDER="\(.*\)"$/\1/p' "$PANEL")"
check "R: ANCHOR_SLUG extracted from critic-panel.sh" "$([ -n "$ANCHOR_SLUG" ] && echo yes)" "yes"
check "R: ANCHOR_MODEL extracted from critic-panel.sh" "$([ -n "$ANCHOR_MODEL" ] && echo yes)" "yes"
check "R: ANCHOR_PROVIDER extracted from critic-panel.sh" "$([ -n "$ANCHOR_PROVIDER" ] && echo yes)" "yes"
reg_valid="$(python3 - "$HERE/../handover/critics.json" <<'PYEOF'
import sys, json
d = json.load(open(sys.argv[1]))
ok = any(e.get("slug") and e.get("model") and e.get("tier") in ("free", "paid")
         for e in d.get("panel", []))
print("yes" if ok else "no")
PYEOF
)"
check "R: registry has >=1 valid critic" "$reg_valid" "yes"
reg_anchor="$(python3 - "$HERE/../handover/critics.json" "$ANCHOR_SLUG" <<'PYEOF'
import sys, json
d = json.load(open(sys.argv[1]))
for e in d.get("panel", []):
    if e.get("slug") == sys.argv[2]:
        prov = e.get("route_provider") or e.get("provider") or ""
        print(e.get("tier", "") + " " + e.get("model", "") + " " + prov); break
PYEOF
)"
check "R: anchor slug $ANCHOR_SLUG is in the registry + pinned to the panel's ANCHOR_MODEL + ANCHOR_PROVIDER" "$reg_anchor" "paid $ANCHOR_MODEL $ANCHOR_PROVIDER"

out_a="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>/dev/null)"
check "A: qwen3coder-1 present" "$(printf '%s\n' "$out_a" | grep -cF '[qwen3coder-1]:')" "1"
check "A: qwen3coder-2 present" "$(printf '%s\n' "$out_a" | grep -cF '[qwen3coder-2]:')" "1"
check "A: qwen3coder-3 present" "$(printf '%s\n' "$out_a" | grep -cF '[qwen3coder-3]:')" "1"
check "A: gptoss renumbered to gptoss-4" "$(printf '%s\n' "$out_a" | grep -cF '[gptoss-4]:')" "1"
check "A: no bare gptoss-1" "$(printf '%s\n' "$out_a" | grep -cF '[gptoss-1]:')" "0"

stderr_b="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>&1 >/dev/null)"
out_b="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>/dev/null)"
check "B: kimi unavailable" "$(printf '%s\n' "$stderr_b" | grep -cF 'panel-availability: kimi unavailable')" "1"
check "B: qwen3coder ok" "$(printf '%s\n' "$stderr_b" | grep -cF 'panel-availability: qwen3coder ok')" "1"
check "B: gptoss ok" "$(printf '%s\n' "$stderr_b" | grep -cF 'panel-availability: gptoss ok')" "1"
check "B: header 2/3" "$(printf '%s\n' "$out_b" | grep -cF '(2/3 critics responded)')" "1"

printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-allfail.json" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" >/dev/null 2>&1
check "C: all-fail -> exit 1" "$?" "1"

printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" >/dev/null 2>&1
check "D: stdin shape + >=1 responds -> exit 0" "$?" "0"

AD_JSON="$tmp/critics-all-dropped.json"
printf '%s' '{"panel":[{"slug":"all-drop","model":"fake/reviewer","provider":"test","tier":"free","effort":"medium"}]}' > "$AD_JSON"
AD_STUB_PY="$tmp/all-dropped.py"
cat > "$AD_STUB_PY" <<'PYEOF'
print("## Critical Issues (1 found)")
print("- [CRITIC-1]: missing rollback guard [foo-script.sh:3]")
print("## Important Issues (1 found)")
print("- [CRITIC-2]: unbounded retry [foo.sh:999]")
print("## Suggestions (0 found)")
PYEOF
AD_PY="$tmp/all-dropped-py.sh"
cat > "$AD_PY" <<PYEOF
#!/usr/bin/env bash
exec python3 "$AD_STUB_PY"
PYEOF
chmod +x "$AD_PY"
AD_LEDGER="$tmp/all-dropped-ledger.jsonl"; : > "$AD_LEDGER"
ad_rc=0
HERMES_PY="$AD_PY" CR_LEDGER="$AD_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/ad-out" 2> "$tmp/ad-err" || ad_rc=$?
ad_out="$(cat "$tmp/ad-out")"
check "citation guard: all-dropped member remains a responded critic" "$ad_rc" "0"
check_contains "citation guard: panel as a whole emits a blocking Critical" "$ad_out" "## Critical Issues (1 found)"
check_contains "citation guard: blocking Critical names citation validation" "$ad_out" "[citation-guard-"
check_contains "citation guard: merged review counts both dropped findings" "$ad_out" "## Dropped Citations (2 dropped)"
check_contains "citation guard: first dropped finding is recoverable" "$ad_out" "missing rollback guard"
check_contains "citation guard: second dropped finding is recoverable" "$ad_out" "unbounded retry"
ad_ledger="$(python3 - "$AD_LEDGER" <<'PYEOF'
import json, re, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
findings = [r for r in rows if r.get('kind') == 'finding']
def blocking(r):
    if r.get('severity') not in ('crit', 'imp'):
        return False
    if r.get('verdict') == 'disproved':
        return False
    if r.get('verdict') == 'deferred':
        ticket = str(r.get('deferred_to') or '').strip()
        why = str(r.get('reason') or '').strip()
        if re.match(r'^[A-Z][A-Z0-9]*-[0-9]+$', ticket) and why:
            return False
    return True
member = [r for r in findings if r.get('model') == 'all-drop']
guard = [r for r in findings
         if r.get('model') == 'citation-guard'
         and str(r.get('finding_id', '')).startswith('citation-guard-')
         and r.get('severity') == 'crit'
         and blocking(r)]
print('member-findings=' + str(len(member)))
print('guard-blockers=' + str(len(guard)))
print('avail-ok=' + str(sum(r.get('kind') == 'avail' and r.get('status') == 'ok' for r in rows)))
PYEOF
)"
check "citation guard: dropped findings do not inflate member accuracy (no all-drop finding rows)" "$(printf '%s\n' "$ad_ledger" | sed -n 's/^member-findings=//p')" "0"
check "citation guard: citation guard reaches the ledger as exactly one blocking finding" "$(printf '%s\n' "$ad_ledger" | sed -n 's/^guard-blockers=//p')" "1"
check "citation guard: responding member still records availability" "$(printf '%s\n' "$ad_ledger" | sed -n 's/^avail-ok=//p')" "1"

ad_guard="$(python3 - "$AD_LEDGER" <<'PYEOF'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
g = [r for r in rows if r.get('kind') == 'finding' and r.get('model') == 'citation-guard']
print('n=' + str(len(g)))
print('id=' + (g[0].get('finding_id', '') if g else ''))
print('sev=' + (g[0].get('severity', '') if g else ''))
print('has-text=' + ('yes' if g and g[0].get('text') else 'no'))
print('text=' + (g[0].get('text', '') if g else ''))
PYEOF
)"
ad_guard_text="$(printf '%s\n' "$ad_guard" | sed -n 's/^text=//p')"
check "citation guard text: guard row still exactly one" "$(printf '%s\n' "$ad_guard" | sed -n 's/^n=//p')" "1"
check "citation guard text: guard severity stays crit (fail-closed unchanged)" "$(printf '%s\n' "$ad_guard" | sed -n 's/^sev=//p')" "crit"
check "citation guard text: guard finding_id UNCHANGED (dedup key must not move)" "$(printf '%s\n' "$ad_guard" | sed -n 's/^id=//p')" "citation-guard-6bd86d6b048c3229"
check "citation guard text: guard row carries a text field" "$(printf '%s\n' "$ad_guard" | sed -n 's/^has-text=//p')" "yes"
check_contains "citation guard text: guard text has the first dropped citation verbatim" "$ad_guard_text" "missing rollback guard [foo-script.sh:3]"
check_contains "citation guard text: guard text has the second dropped citation verbatim" "$ad_guard_text" "unbounded retry [foo.sh:999]"

cat > "$AD_STUB_PY" <<'PYEOF'
print("## Critical Issues (1 found)")
print("- [CRITIC-1]: hardcoded secret=abcdefghij0123456789 and Bearer abcdefghijklmnopqrstuv in probe env [foo-script.sh:3]")  # gitleaks:allow (synthetic fixture value)
print("## Important Issues (0 found)")
print("## Suggestions (0 found)")
PYEOF
SCRUB_LEDGER="$tmp/guard-scrub-ledger.jsonl"; : > "$SCRUB_LEDGER"
scrub_rc=0
HERMES_PY="$AD_PY" CR_LEDGER="$SCRUB_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/scrub-out" 2> "$tmp/scrub-err" || scrub_rc=$?
check "citation guard text: credential-quoting drop still exits 0" "$scrub_rc" "0"
scrub_text="$(python3 - "$SCRUB_LEDGER" <<'PYEOF'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
g = [r for r in rows if r.get('kind') == 'finding' and r.get('model') == 'citation-guard']
print(g[0].get('text', '') if g else '')
PYEOF
)"
check_contains "citation guard text: guard text still names the dropped finding" "$scrub_text" "hardcoded"
check_contains "citation guard text: guard text has secret= value redacted" "$scrub_text" "secret=[REDACTED]"
check_contains "citation guard text: guard text has Bearer value redacted" "$scrub_text" "Bearer [REDACTED]"
check "citation guard text: guard text does not leak the raw secret= value" "$(grepq "$scrub_text" -F -- 'abcdefghij0123456789' && echo leaked || echo clean)" "clean"
check "citation guard text: guard text does not leak the raw Bearer value" "$(grepq "$scrub_text" -F -- 'abcdefghijklmnopqrstuv' && echo leaked || echo clean)" "clean"

cat > "$AD_STUB_PY" <<'PYEOF'
print("## Critical Issues (1 found)")
print("- [CRITIC-1]: missing rollback guard [foo-script.sh:3]")
print("## Important Issues (0 found)")
print("## Suggestions (1 found)")
print("- [CRITIC-2]: simplify the loop [foo.sh:3]")
PYEOF
MIXED_LEDGER="$tmp/mixed-drop-ledger.jsonl"; : > "$MIXED_LEDGER"
mixed_rc=0
HERMES_PY="$AD_PY" CR_LEDGER="$MIXED_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/mixed-out" 2> "$tmp/mixed-err" || mixed_rc=$?
mixed_out="$(cat "$tmp/mixed-out")"
check "citation guard: mixed-severity member remains a responded critic" "$mixed_rc" "0"
check_contains "citation guard: rendered report keeps a blocking Critical" "$mixed_out" "## Critical Issues (1 found)"
check_contains "citation guard: rendered blocker keeps the citation-guard id" "$mixed_out" "[citation-guard-"
check_contains "citation guard: guard message remains true for partial drops" "$mixed_out" "were rejected because their citations were unverifiable"
check_contains "citation guard: valid Suggestion survives" "$mixed_out" "## Suggestions (1 found)"
check_contains "citation guard: invalid Critical remains recoverable" "$mixed_out" "## Dropped Citations (1 dropped)"
mixed_ledger="$(python3 - "$MIXED_LEDGER" <<'PYEOF'
import json, re, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
findings = [r for r in rows if r.get('kind') == 'finding']
def blocking(r):
    if r.get('severity') not in ('crit', 'imp'):
        return False
    if r.get('verdict') == 'disproved':
        return False
    if r.get('verdict') == 'deferred':
        ticket = str(r.get('deferred_to') or '').strip()
        why = str(r.get('reason') or '').strip()
        if re.match(r'^[A-Z][A-Z0-9]*-[0-9]+$', ticket) and why:
            return False
    return True
member = [r for r in findings if r.get('model') == 'all-drop']
member_blockers = [r for r in member if blocking(r)]
member_suggestions = [r for r in member if r.get('severity') == 'sug']
guard = [r for r in findings
         if r.get('model') == 'citation-guard'
         and str(r.get('finding_id', '')).startswith('citation-guard-')
         and r.get('severity') == 'crit'
         and blocking(r)]
print('member-blockers=' + str(len(member_blockers)))
print('member-suggestions=' + str(len(member_suggestions)))
print('guard-blockers=' + str(len(guard)))
PYEOF
)"
check "citation guard: rejected Critical creates no member-attributed blocker row" "$(printf '%s\n' "$mixed_ledger" | sed -n 's/^member-blockers=//p')" "0"
check "citation guard: validated Suggestion remains one member finding row" "$(printf '%s\n' "$mixed_ledger" | sed -n 's/^member-suggestions=//p')" "1"
check "citation guard: ledger has exactly one blocking citation guard" "$(printf '%s\n' "$mixed_ledger" | sed -n 's/^guard-blockers=//p')" "1"

cat > "$AD_STUB_PY" <<'PYEOF'
print("## Critical Issues (0 found)")
print("## Important Issues (0 found)")
print("## Suggestions (0 found)")
PYEOF
CLEAN_LEDGER="$tmp/clean-ledger.jsonl"; : > "$CLEAN_LEDGER"
clean_rc=0
HERMES_PY="$AD_PY" CR_LEDGER="$CLEAN_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/ad-clean-out" 2> "$tmp/ad-clean-err" || clean_rc=$?
ad_clean_out="$(cat "$tmp/ad-clean-out")"
clean_ledger="$(python3 - "$CLEAN_LEDGER" <<'PYEOF'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
findings = [r for r in rows if r.get('kind') == 'finding']
print('findings=' + str(len(findings)))
print('guard-rows=' + str(sum(r.get('model') == 'citation-guard' for r in findings)))
PYEOF
)"
check "citation guard: genuinely clean panel still exits completed" "$clean_rc" "0"
check_contains "citation guard: genuinely clean panel stays Critical=0" "$ad_clean_out" "## Critical Issues (0 found)"
check "citation guard: genuinely clean panel has no Dropped Citations" "$(printf '%s\n' "$ad_clean_out" | grep -c '^## Dropped Citations')" "0"
check "citation guard: genuinely clean panel records zero finding rows (any model)" "$(printf '%s\n' "$clean_ledger" | sed -n 's/^findings=//p')" "0"
check "citation guard: genuinely clean panel records no citation-guard row" "$(printf '%s\n' "$clean_ledger" | sed -n 's/^guard-rows=//p')" "0"

cat > "$AD_STUB_PY" <<'PYEOF'
print("## Critical Issues (1 found)")
print("- [CRITIC-1]: valid blocker [foo.sh:3]")
print("## Important Issues (1 found)")
print("- [CRITIC-2]: dropped important [foo.sh:999]")
print("## Suggestions (0 found)")
PYEOF
SEAM1_LEDGER="$tmp/seam1-ledger.jsonl"; : > "$SEAM1_LEDGER"
seam1_rc=0
HERMES_PY="$AD_PY" CR_LEDGER="$SEAM1_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/seam1-out" 2> "$tmp/seam1-err" || seam1_rc=$?
seam1_out="$(cat "$tmp/seam1-out")"
check "citation guard seam 1: partial-drop member remains a responded critic" "$seam1_rc" "0"
check_contains "citation guard seam 1: surviving Critical plus guard both render" "$seam1_out" "## Critical Issues (2 found)"
check_contains "citation guard seam 1: dropped Important stays recoverable" "$seam1_out" "## Dropped Citations (1 dropped)"
check_contains "citation guard seam 1: dropped Important text present" "$seam1_out" "dropped important"
seam1_ledger="$(python3 - "$SEAM1_LEDGER" <<'PYEOF'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
findings = [r for r in rows if r.get('kind') == 'finding']
member = [r for r in findings if r.get('model') == 'all-drop']
guard = [r for r in findings if r.get('model') == 'citation-guard'
         and r.get('severity') == 'crit' and not r.get('verdict')]
print('member-findings=' + str(len(member)))
print('guard-blockers=' + str(len(guard)))
PYEOF
)"
check "citation guard seam 1: surviving Critical is one member row" "$(printf '%s\n' "$seam1_ledger" | sed -n 's/^member-findings=//p')" "1"
check "citation guard seam 1: dropped Important still blocks in the LEDGER" "$(printf '%s\n' "$seam1_ledger" | sed -n 's/^guard-blockers=//p')" "1"

cat > "$AD_STUB_PY" <<'PYEOF'
print("## Critical Issues (0 found)")
print("## Important Issues (0 found)")
print("## Suggestions (2 found)")
print("- [CRITIC-1]: bogus cleanup [foo.sh:999]")
print("- [CRITIC-2]: bogus rename [foo-script.sh:3]")
PYEOF
SUGD_LEDGER="$tmp/sug-drop-ledger.jsonl"; : > "$SUGD_LEDGER"
sugd_rc=0
HERMES_PY="$AD_PY" CR_LEDGER="$SUGD_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/sugd-out" 2> "$tmp/sugd-err" || sugd_rc=$?
sugd_out="$(cat "$tmp/sugd-out")"
check "citation guard: suggestion-only drops keep panel rc 0" "$sugd_rc" "0"
check_contains "citation guard: suggestion-only drops add no synthetic Critical" "$sugd_out" "## Critical Issues (0 found)"
check_contains "citation guard: suggestion-only drops stay readable" "$sugd_out" "## Dropped Citations (2 dropped)"
check "citation guard: suggestion-only drops queue no guard row" \
    "$(grep -c '"model":"citation-guard"' "$SUGD_LEDGER" || true)" "0"

cat > "$AD_STUB_PY" <<'PYEOF'
print("## Critical Issues (1 found)")
print("- [CRITIC-1]: evidence alpha [nope.sh:999]")
print("## Important Issues (0 found)")
print("## Suggestions (0 found)")
PYEOF
SEAM2_LEDGER="$tmp/seam2-ledger.jsonl"; : > "$SEAM2_LEDGER"
HERMES_PY="$AD_PY" CR_LEDGER="$SEAM2_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/seam2-out-a" 2>/dev/null || true
cat > "$AD_STUB_PY" <<'PYEOF'
print("## Critical Issues (1 found)")
print("- [CRITIC-1]: evidence beta [nope.sh:999]")
print("## Important Issues (0 found)")
print("## Suggestions (0 found)")
PYEOF
seam2b_rc=0
HERMES_PY="$AD_PY" CR_LEDGER="$SEAM2_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/seam2-out-b" 2>/dev/null || seam2b_rc=$?
check "citation guard seam 2: rerun with new evidence completes" "$seam2b_rc" "0"
seam2c_rc=0
HERMES_PY="$AD_PY" CR_LEDGER="$SEAM2_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/seam2-out-c" 2>/dev/null || seam2c_rc=$?
check "citation guard seam 2: identical rerun stays idempotent (rc 0)" "$seam2c_rc" "0"
seam2_ledger="$(python3 - "$SEAM2_LEDGER" <<'PYEOF'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
guards = [r for r in rows if r.get('kind') == 'finding'
          and r.get('model') == 'citation-guard']
ids = sorted(set(str(r.get('finding_id')) for r in guards))
pairs = [(r.get('head'), r.get('finding_id')) for r in guards]
print('distinct-ids=' + str(len(ids)))
print('dup-pairs=' + str(len(pairs) - len(set(pairs))))
print('all-verdictless=' + ('yes' if guards and all(not r.get('verdict') for r in guards) else 'no'))
PYEOF
)"
check "citation guard seam 2: alpha and beta evidence mint exactly two distinct ids" "$(printf '%s\n' "$seam2_ledger" | sed -n 's/^distinct-ids=//p')" "2"
check "citation guard seam 2: identical rerun never duplicates a (head, finding_id) pair" "$(printf '%s\n' "$seam2_ledger" | sed -n 's/^dup-pairs=//p')" "0"
check "citation guard seam 2: every guard row blocks (no inherited verdict)" "$(printf '%s\n' "$seam2_ledger" | sed -n 's/^all-verdictless=//p')" "yes"

cat > "$AD_STUB_PY" <<'PYEOF'
print("## Critical Issues (1 found)")
print("- [CRITIC-1]: shared prefix\ttail-alpha [nope.sh:999]")
print("## Important Issues (0 found)")
print("## Suggestions (0 found)")
PYEOF
TABI_LEDGER="$tmp/tab-inject-ledger.jsonl"; : > "$TABI_LEDGER"
HERMES_PY="$AD_PY" CR_LEDGER="$TABI_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/tabi-out-a" 2>/dev/null || true
cat > "$AD_STUB_PY" <<'PYEOF'
print("## Critical Issues (1 found)")
print("- [CRITIC-1]: shared prefix\ttail-beta [nope.sh:999]")
print("## Important Issues (0 found)")
print("## Suggestions (0 found)")
PYEOF
tabi_rc=0
HERMES_PY="$AD_PY" CR_LEDGER="$TABI_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/tabi-out-b" 2>/dev/null || tabi_rc=$?
cat > "$AD_STUB_PY" <<'PYEOF'
print("## Critical Issues (1 found)")
print("- [CRITIC-1]: shared prefix tail-alpha [nope.sh:999]")
print("## Important Issues (0 found)")
print("## Suggestions (0 found)")
PYEOF
HERMES_PY="$AD_PY" CR_LEDGER="$TABI_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/tabi-out-c" 2>/dev/null || true
tabi_out_a="$(cat "$tmp/tabi-out-a")"
check "citation guard: tab-bearing rejected blocker completes" "$tabi_rc" "0"
check_contains "citation guard: tab evidence reaches Dropped Citations byte-exact" "$tabi_out_a" $'prefix\ttail-alpha'
tabi_ledger="$(python3 - "$TABI_LEDGER" <<'PYEOF'
import json, re, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
guards = [r for r in rows if r.get('kind') == 'finding'
          and r.get('model') == 'citation-guard']
ids = sorted(set(str(r.get('finding_id')) for r in guards))
print('guard-rows=' + str(len(guards)))
print('distinct-ids=' + str(len(ids)))
print('verdictless=' + str(sum(not r.get('verdict') for r in guards)))
print('id-shape=' + ('yes' if ids and all(re.fullmatch(r'citation-guard-[0-9a-f]{16}', i) for i in ids) else 'no'))
PYEOF
)"
check "citation guard: tab-alpha, tab-beta, space-alpha each mint a guard row" "$(printf '%s\n' "$tabi_ledger" | sed -n 's/^guard-rows=//p')" "3"
check "citation guard: all three guard ids are distinct (incl. tab-vs-space)" "$(printf '%s\n' "$tabi_ledger" | sed -n 's/^distinct-ids=//p')" "3"
check "citation guard: all three guard rows block (no inherited verdict)" "$(printf '%s\n' "$tabi_ledger" | sed -n 's/^verdictless=//p')" "3"
check "citation guard: guard ids are 16-hex sha256 digests" "$(printf '%s\n' "$tabi_ledger" | sed -n 's/^id-shape=//p')" "yes"

cat > "$AD_STUB_PY" <<'PYEOF'
import sys
sys.stdout.buffer.write(b"## Critical Issues (1 found)\n")
sys.stdout.buffer.write(b"- [CRITIC-1]: clipped multibyte \x80 evidence [nope.sh:999]\n")
sys.stdout.buffer.write(b"## Important Issues (0 found)\n")
sys.stdout.buffer.write(b"## Suggestions (0 found)\n")
PYEOF
BINB_LEDGER="$tmp/bin-byte-ledger.jsonl"; : > "$BINB_LEDGER"
binb_rc=0
HERMES_PY="$AD_PY" CR_LEDGER="$BINB_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/binb-out" 2>/dev/null || binb_rc=$?
binb_out="$(cat "$tmp/binb-out")"
check "citation guard: binary-byte rejected blocker completes" "$binb_rc" "0"
check_contains "citation guard: binary-byte evidence still fires the guard on stdout" "$binb_out" "[citation-guard-"
binb_guards="$(python3 - "$BINB_LEDGER" <<'PYEOF'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
print(sum(r.get('kind') == 'finding' and r.get('model') == 'citation-guard'
          and r.get('severity') == 'crit' and not r.get('verdict') for r in rows))
PYEOF
)"
check "citation guard: binary-byte evidence blocks in the ledger" "$binb_guards" "1"

SLASH_JSON="$tmp/critics-slash.json"
printf '%s' '{"panel":[{"slug":"openai/gpt","model":"fake/reviewer","provider":"test","tier":"free","effort":"medium"}]}' > "$SLASH_JSON"
cat > "$AD_STUB_PY" <<'PYEOF'
print("## Critical Issues (1 found)")
print("- [CRITIC-1]: slash slug evidence [nope.sh:999]")
print("## Important Issues (0 found)")
print("## Suggestions (0 found)")
PYEOF
SLASH_LEDGER="$tmp/slash-ledger.jsonl"; : > "$SLASH_LEDGER"
slash_rc=0
HERMES_PY="$AD_PY" CR_LEDGER="$SLASH_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$SLASH_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/slash-out" 2>/dev/null || slash_rc=$?
slash_out="$(cat "$tmp/slash-out")"
check "citation guard: slash-slug member remains a responded critic" "$slash_rc" "0"
check_contains "citation guard: slash-slug dropped blocker still fires the guard" "$slash_out" "[citation-guard-"
check_contains "citation guard: slash-slug rejected evidence stays recoverable" "$slash_out" "## Dropped Citations (1 dropped)"
slash_ledger="$(python3 - "$SLASH_LEDGER" <<'PYEOF'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
print('guard-blockers=' + str(sum(r.get('kind') == 'finding' and r.get('model') == 'citation-guard'
      and r.get('severity') == 'crit' and not r.get('verdict') for r in rows)))
print('avail-ok=' + str(sum(r.get('kind') == 'avail' and r.get('status') == 'ok'
      and r.get('model') == 'openai/gpt' for r in rows)))
PYEOF
)"
check "citation guard: slash-slug dropped blocker blocks in the ledger" "$(printf '%s\n' "$slash_ledger" | sed -n 's/^guard-blockers=//p')" "1"
check "citation guard: slash-slug avail row survives the spool (exact slug)" "$(printf '%s\n' "$slash_ledger" | sed -n 's/^avail-ok=//p')" "1"
cat > "$AD_STUB_PY" <<'PYEOF'
print("## Critical Issues (0 found)")
print("## Important Issues (0 found)")
print("## Suggestions (1 found)")
print("- [CRITIC-1]: bogus tidy-up [nope.sh:999]")
PYEOF
SLASHS_LEDGER="$tmp/slash-sug-ledger.jsonl"; : > "$SLASHS_LEDGER"
slashs_rc=0
HERMES_PY="$AD_PY" CR_LEDGER="$SLASHS_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$SLASH_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/slash-sug-out" 2>/dev/null || slashs_rc=$?
slashs_out="$(cat "$tmp/slash-sug-out")"
check "citation guard: slash-slug suggestion-only drop keeps rc 0" "$slashs_rc" "0"
check_contains "citation guard: slash-slug suggestion-only drop adds no synthetic Critical" "$slashs_out" "## Critical Issues (0 found)"
check "citation guard: slash-slug suggestion-only drop queues no guard row" \
    "$(grep -c '"model":"citation-guard"' "$SLASHS_LEDGER" || true)" "0"

FAKEBIN="$tmp/fakebin"
mkdir -p "$FAKEBIN"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$FAKEBIN/sha256sum"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$FAKEBIN/shasum"
chmod +x "$FAKEBIN/sha256sum" "$FAKEBIN/shasum"
cat > "$AD_STUB_PY" <<'PYEOF'
print("## Critical Issues (1 found)")
print("- [CRITIC-1]: digestless evidence one [nope.sh:999]")
print("## Important Issues (0 found)")
print("## Suggestions (0 found)")
PYEOF
DIGF_LEDGER="$tmp/digest-fail-ledger.jsonl"; : > "$DIGF_LEDGER"
DIGF_REPO="$tmp/digf-repo"; mkdir -p "$DIGF_REPO"; git init -q "$DIGF_REPO"
git -C "$DIGF_REPO" config user.name test
git -C "$DIGF_REPO" config user.email t@e.invalid
printf 'x\n' > "$DIGF_REPO/README"; git -C "$DIGF_REPO" add README; git -C "$DIGF_REPO" commit -q -m init
digf_rc=0
( cd "$DIGF_REPO" && PATH="$FAKEBIN:$PATH" HERMES_PY="$AD_PY" CR_LEDGER="$DIGF_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/digf-out-a" 2> "$tmp/digf-err-a" ) || digf_rc=$?
check "citation guard: digest failure refuses the run (exit 6)" "$digf_rc" "6"
check_contains "citation guard: refusal is loud on stderr" "$(cat "$tmp/digf-err-a")" "refusing to certify"
check "citation guard: no review body is emitted on refusal" \
    "$(grep -c '^## Critical Issues' "$tmp/digf-out-a" || true)" "0"
cat > "$AD_STUB_PY" <<'PYEOF'
print("## Critical Issues (1 found)")
print("- [CRITIC-1]: digestless evidence two [nope.sh:999]")
print("## Important Issues (0 found)")
print("## Suggestions (0 found)")
PYEOF
digf_rc_b=0
( cd "$DIGF_REPO" && PATH="$FAKEBIN:$PATH" HERMES_PY="$AD_PY" CR_LEDGER="$DIGF_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/digf-out-b" 2> "$tmp/digf-err-b" ) || digf_rc_b=$?
check "citation guard: second distinct-evidence run also refuses (exit 6)" "$digf_rc_b" "6"
check "citation guard: distinct same-head drops share NO ledger key (no guard rows)" \
    "$(grep -c '"model":"citation-guard"' "$DIGF_LEDGER" || true)" "0"
check "citation guard: refused runs append NOTHING to the ledger but score rows and the refusal avail row" \
    "$(grep -vc '"kind":"score"\|"kind":"avail"' "$DIGF_LEDGER" || true)" "0"
check "certify refusal: the refusal is recorded as exactly one avail unavailable certify-refused row" \
    "$(grep -c '"kind":"avail".*"status":"unavailable".*"reason":"certify-refused"' "$DIGF_LEDGER" || true)" "1"
check "certify refusal: the refusal is also recorded on the fixed git-common-dir ledger" \
    "$(grep -c '"kind":"avail".*"status":"unavailable".*"reason":"certify-refused"' "$DIGF_REPO/.git/cr-critic-scores.jsonl" 2>/dev/null || true)" "1"
check "certify refusal: the refusal row is an avail row, not a finding (no finding row, no guard id)" \
    "$(grep -c '"kind":"finding"\|citation-guard-' "$DIGF_LEDGER" || true)" "0"
check "score rows: each refused run that got an answer records one score row" \
    "$(grep -c '"kind":"score"' "$DIGF_LEDGER" || true)" "2"

FBD_JSON="$tmp/critics-fb-drop.json"
printf '%s' '{"panel":[{"slug":"fbdrop","model":"fake/primary","provider":"test","tier":"free","effort":"medium","fallback_models":["fake/fb1","fake/fb2"],"fallback_trigger":"any"}]}' > "$FBD_JSON"
FBD_COUNT="$tmp/fbd-count"
printf '0' > "$FBD_COUNT"
FBD_DROP_PY="$tmp/fbd-drop.py"
cat > "$FBD_DROP_PY" <<'PYEOF'
print("## Critical Issues (1 found)")
print("- [CRITIC-1]: fallback dropped blocker [nope.sh:999]")
print("## Important Issues (0 found)")
print("## Suggestions (0 found)")
PYEOF
FBD_CLEAN_PY="$tmp/fbd-clean.py"
cat > "$FBD_CLEAN_PY" <<'PYEOF'
print("## Critical Issues (0 found)")
print("## Important Issues (0 found)")
print("## Suggestions (0 found)")
PYEOF
FBD_STUB="$tmp/fbd-stub.sh"
cat > "$FBD_STUB" <<SHEOF
#!/usr/bin/env bash
c=\$(cat "$FBD_COUNT" 2>/dev/null || echo 0)
c=\$((c+1))
printf '%s' "\$c" > "$FBD_COUNT"
case "\$c" in
  1) echo "HTTP 403: The free quota has been exhausted" ;;
  2) python3 "$FBD_DROP_PY" ;;
  *) python3 "$FBD_CLEAN_PY" ;;
esac
SHEOF
chmod +x "$FBD_STUB"
FBD_LEDGER="$tmp/fb-drop-ledger.jsonl"; : > "$FBD_LEDGER"
fbd_rc=0
HERMES_PY="$FBD_STUB" CR_LEDGER="$FBD_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$FBD_JSON" CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/fbd-out" 2> "$tmp/fbd-err" || fbd_rc=$?
fbd_out="$(cat "$tmp/fbd-out")"
check "citation guard: rc-4 fallback keeps the panel responding (rc 0)" "$fbd_rc" "0"
check_contains "citation guard: rc-4 fallback still fires the guard on stdout" "$fbd_out" "[citation-guard-"
check_contains "citation guard: fallback's rejected blocker stays recoverable" "$fbd_out" "## Dropped Citations (1 dropped)"
check "citation guard: chain STOPPED at the rc-4 candidate (fb2 never consulted)" "$(cat "$FBD_COUNT")" "2"
fbd_ledger="$(python3 - "$FBD_LEDGER" <<'PYEOF'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
print('guard-blockers=' + str(sum(r.get('kind') == 'finding' and r.get('model') == 'citation-guard'
      and r.get('severity') == 'crit' and not r.get('verdict') for r in rows)))
print('avail-ok-fb1=' + str(sum(r.get('kind') == 'avail' and r.get('status') == 'ok'
      and r.get('model') == 'fbdrop' and r.get('responding_model') == 'fake/fb1' for r in rows)))
print('member-findings=' + str(sum(r.get('kind') == 'finding' and r.get('model') == 'fbdrop' for r in rows)))
PYEOF
)"
check "citation guard: fallback's dropped blocker blocks in the LEDGER" "$(printf '%s\n' "$fbd_ledger" | sed -n 's/^guard-blockers=//p')" "1"
check "citation guard: availability is truthful (ok via responding-model fb1)" "$(printf '%s\n' "$fbd_ledger" | sed -n 's/^avail-ok-fb1=//p')" "1"
check "citation guard: rejected fallback bullets stay out of member accuracy" "$(printf '%s\n' "$fbd_ledger" | sed -n 's/^member-findings=//p')" "0"

SK_JSON="$tmp/critics-skipped.json"
printf '%s' '{"panel":[{"slug":"skipper","model":"fake/primary","provider":"test","tier":"free","effort":"medium","fallback_models":["fake/fb1"],"fallback_trigger":"any"}]}' > "$SK_JSON"
SK_COUNT="$tmp/sk-count"; printf '0' > "$SK_COUNT"
SK_STUB="$tmp/sk-stub.sh"
cat > "$SK_STUB" <<SHEOF
#!/usr/bin/env bash
c=\$(cat "$SK_COUNT" 2>/dev/null || echo 0)
printf '%s' \$((c+1)) > "$SK_COUNT"
echo "critic-first-pass.sh: claude critic SKIPPED (api lane is OFF (set HIMMEL_API_LANE=on)) — clean no-op" >&2
exit 5
SHEOF
chmod +x "$SK_STUB"
SK_LEDGER="$tmp/sk-ledger.jsonl"; : > "$SK_LEDGER"
CR_LEDGER="$SK_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$SK_JSON" CRITIC_FIRST_PASS="$SK_STUB" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/sk-out" 2> "$tmp/sk-err" || true
sk_summary="$(python3 - "$SK_LEDGER" <<'PYEOF'
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
av = [r for r in rows if r.get('kind') == 'avail' and r.get('model') == 'skipper']
print('reason=' + ','.join(r.get('reason', '') for r in av))
print('detail-skipped=' + ('yes' if av and all('api lane is OFF' in r.get('detail', '') for r in av) else 'no'))
print('attempt-errors=' + str(sum(r.get('kind') == 'attempt' and r.get('status') == 'error' for r in rows)))
PYEOF
)"
check "skipped critic: rc-5 member records reason critic-skipped, never generic-rc-5" "$(printf '%s\n' "$sk_summary" | sed -n 's/^reason=//p')" "critic-skipped"
check "skipped critic: critic-skipped avail row carries the captured stderr, not the default detail" "$(printf '%s\n' "$sk_summary" | sed -n 's/^detail-skipped=//p')" "yes"
check "skipped critic: rc-5 member writes no attempt error row" "$(printf '%s\n' "$sk_summary" | sed -n 's/^attempt-errors=//p')" "0"
check "skipped critic: rc-5 member runs no fallback (stub called once)" "$(cat "$SK_COUNT")" "1"

SK2_STUB="$tmp/sk2-stub.sh"
printf '%s\n' '#!/bin/bash' 'exit 5' > "$SK2_STUB"; chmod +x "$SK2_STUB"
SK2_LEDGER="$tmp/sk2-ledger.jsonl"; : > "$SK2_LEDGER"
CR_LEDGER="$SK2_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$SK_JSON" CRITIC_FIRST_PASS="$SK2_STUB" \
    bash "$PANEL" <<< "$DIFF" > /dev/null 2> /dev/null || true
check "skipped critic: rc-5 with empty stderr still carries a detail" "$(grep -c '"reason":"critic-skipped".*"detail":"critic SKIPPED' "$SK2_LEDGER" || true)" "1"
check "skip vs broke: a skipped primary writes one attempt row" "$(grep -c '"kind":"attempt".*"model":"skipper"' "$SK_LEDGER" || true)" "1"
check "skip vs broke: the skipped attempt row has status skipped" "$(grep -c '"kind":"attempt".*"status":"skipped"' "$SK_LEDGER" || true)" "1"
check "skip vs broke: the skipped attempt row carries the SKIPPED stderr" "$(grep -c '"status":"skipped".*api lane is OFF' "$SK_LEDGER" || true)" "1"
check "skip vs broke: a skipped primary with empty stderr still writes its attempt row" "$(grep -c '"kind":"attempt".*"status":"skipped"' "$SK2_LEDGER" || true)" "1"

R10_LINE="claude-api: fleet launch refused: stub reason"
R10_STUB="$tmp/r10-stub.sh"
printf '%s\n' '#!/usr/bin/env bash' "echo '$R10_LINE' >&2" 'exit 10' > "$R10_STUB"; chmod +x "$R10_STUB"
printf '%s' '{"panel":[{"slug":"refuser","model":"fake/primary","provider":"test","tier":"free","effort":"medium"}]}' > "$tmp/critics-r10-plain.json"
printf '%s' '{"panel":[{"slug":"refuser","model":"fake/primary","provider":"test","tier":"free","effort":"medium","fallback_models":["fake/fb1"],"fallback_trigger":"any"}]}' > "$tmp/critics-r10-chain.json"
for r10_case in plain chain; do
    R10_LEDGER="$tmp/r10-$r10_case-ledger.jsonl"; : > "$R10_LEDGER"
    CR_LEDGER="$R10_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
        CRITICS_JSON="$tmp/critics-r10-$r10_case.json" CRITIC_FIRST_PASS="$R10_STUB" \
        bash "$PANEL" <<< "$DIFF" > /dev/null 2> "$tmp/r10-$r10_case-err" || true
    check "H10993 $r10_case: the avail row's detail names the member's stderr line" "$(grep -c '"kind":"avail".*"detail":"[^"]*stub reason' "$R10_LEDGER" || true)" "1"
done

BK_STUB="$tmp/bk-stub.sh"
printf '%s\n' '#!/bin/bash' 'echo "critic-first-pass.sh: claude critic BROKE (api bank gate said BANK-UNKNOWN) — not a clean no-op" >&2' 'exit 1' > "$BK_STUB"; chmod +x "$BK_STUB"
BK_JSON="$tmp/critics-broke.json"
printf '%s' '{"panel":[{"slug":"broker","model":"fake/primary","provider":"test","tier":"free","effort":"medium"}]}' > "$BK_JSON"
BK_LEDGER="$tmp/bk-ledger.jsonl"; : > "$BK_LEDGER"
CR_LEDGER="$BK_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$BK_JSON" CRITIC_FIRST_PASS="$BK_STUB" \
    bash "$PANEL" <<< "$DIFF" > /dev/null 2> /dev/null || true
check "skip vs broke: a crashed bank preflight records reason critic-broke" "$(grep -c '"kind":"avail".*"reason":"critic-broke"' "$BK_LEDGER" || true)" "1"
check "skip vs broke: a crashed bank preflight never records critic-skipped" "$(grep -c 'critic-skipped' "$BK_LEDGER" || true)" "0"
check "skip vs broke: a crashed bank preflight writes an error attempt row" "$(grep -c '"kind":"attempt".*"status":"error"' "$BK_LEDGER" || true)" "1"

AE_JSON="$tmp/critics-avail-effort.json"
printf '%s' '{"panel":[{"slug":"qwen3coder","model":"qwen/qwen3-coder-480b-a35b-instruct","provider":"nvidia","tier":"free","effort":"high"},{"slug":"gptoss","model":"openai/gpt-oss-120b","provider":"nvidia","tier":"free"}]}' > "$AE_JSON"
AE_LEDGER="$tmp/avail-effort-ledger.jsonl"; : > "$AE_LEDGER"
CR_LEDGER="$AE_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$AE_JSON" CRITIC_FIRST_PASS="$STUB" \
    bash "$PANEL" <<< "$DIFF" > /dev/null 2> /dev/null || true
ae_effort() {
    python3 - "$AE_LEDGER" "$1" <<'PYEOF'
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
av = [r for r in rows if r.get('kind') == 'avail' and r.get('model') == sys.argv[2] and r.get('status') == 'ok']
print(av[0].get('effort', 'none') if av else 'norow')
PYEOF
}
check "avail effort: a member whose row names an effort records it on its ok avail row" "$(ae_effort qwen3coder)" "high"
check "avail effort: a member whose row names none records no effort" "$(ae_effort gptoss)" "none"

LEDGER_CASE="$tmp/panel-ledger.jsonl"
: > "$LEDGER_CASE"
CR_LEDGER="$LEDGER_CASE" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/ledger-out" 2> "$tmp/ledger-err"
ledger_rc=$?
reviewed_head="$(git rev-parse HEAD)"
ledger_summary="$(python3 - "$LEDGER_CASE" "$reviewed_head" <<'PYEOF'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
head = sys.argv[2]
avail = [r for r in rows if r.get('kind') == 'avail']
findings = [r for r in rows if r.get('kind') == 'finding']
print('avail=' + str(len(avail)))
print('ok=' + str(sum(r.get('status') == 'ok' for r in avail)))
print('unavailable=' + str(sum(r.get('status') == 'unavailable' for r in avail)))
print('unavailable-reason=' + ('yes' if any(r.get('model') == 'kimi' and r.get('reason') == 'generic-rc-1' for r in avail) else 'no'))
print('all-head=' + ('yes' if rows and all(r.get('head') == head for r in rows) else 'no'))
print('findings=' + str(len(findings)))
print('empty-verdicts=' + ('yes' if findings and all(r.get('verdict') == '' for r in findings) else 'no'))
print('models=' + ','.join(sorted(r.get('model', '') for r in avail)))
PYEOF
)"
check "LA: panel succeeds while self-appending" "$ledger_rc" "0"
check "LA: one availability row per member" "$(printf '%s\n' "$ledger_summary" | sed -n 's/^avail=//p')" "3"
check "LA: responder availability rows are ok" "$(printf '%s\n' "$ledger_summary" | sed -n 's/^ok=//p')" "2"
check "LA: failed member availability row is unavailable" "$(printf '%s\n' "$ledger_summary" | sed -n 's/^unavailable=//p')" "1"
check "LA: unavailable row includes its classified reason" "$(printf '%s\n' "$ledger_summary" | sed -n 's/^unavailable-reason=//p')" "yes"
check "LA: availability models are the registry slugs" "$(printf '%s\n' "$ledger_summary" | sed -n 's/^models=//p')" "gptoss,kimi,qwen3coder"
check "LA: every row is stamped with the reviewed head" "$(printf '%s\n' "$ledger_summary" | sed -n 's/^all-head=//p')" "yes"
check "LA: every emitted finding self-appended" "$(printf '%s\n' "$ledger_summary" | sed -n 's/^findings=//p')" "4"
check "LA: raw finding verdicts are empty" "$(printf '%s\n' "$ledger_summary" | sed -n 's/^empty-verdicts=//p')" "yes"

LAC_LEDGER="$tmp/panel-copy-fail-ledger.jsonl"
: > "$LAC_LEDGER"
LAC_BIN="$tmp/panel-copy-fail-bin"
mkdir -p "$LAC_BIN"
LAC_CP_LOG="$tmp/panel-copy-fail.log"
REAL_CP="$(command -v cp)"
cat > "$LAC_BIN/cp" <<CPEOF
#!/usr/bin/env bash
printf '%s|%s\n' "\${1:-}" "\${2:-}" >> "$LAC_CP_LOG"
case "\${1:-}" in
    */.finding-enriched.jsonl) exit 73 ;;
esac
exec "$REAL_CP" "\$@"
CPEOF
chmod +x "$LAC_BIN/cp"
lac_rc=0
PATH="$LAC_BIN:$PATH" CR_LEDGER="$LAC_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/lac-out" 2> "$tmp/lac-err" || lac_rc=$?
lac_out="$(cat "$tmp/lac-out")"
lac_log="$(cat "$LAC_CP_LOG" 2>/dev/null)"
check "LAC: enriched finding copy failure makes panel uncertified" "$lac_rc" "5"
check_contains "LAC: critic produced a raw finding before persistence" "$lac_out" "[qwen3coder-1]:"
check_contains "LAC: injected failure reached the enriched JSONL source" "$lac_log" "/.finding-enriched.jsonl|"
check_contains "LAC: injected failure targeted the finding batch destination" "$lac_log" "/.finding-batch.jsonl"
check_contains "LAC: panel reports failed ledger certification" "$(cat "$tmp/lac-err")" "CR-ledger append failed"
check "LAC: failed copy writes no finding rows" "$(grep -c '\"kind\":\"finding\"' "$LAC_LEDGER" || true)" "0"
ledger_rows() {
    python3 - "$@" <<'PYEOF'
import json, sys
p, kind = sys.argv[1], sys.argv[2]
status = sys.argv[3] if len(sys.argv) > 3 else ''
reason = sys.argv[4] if len(sys.argv) > 4 else ''
n = 0
for l in open(p):
    if not l.strip():
        continue
    r = json.loads(l)
    if r.get('kind') == kind and (not status or r.get('status') == status) and (not reason or r.get('reason') == reason):
        n += 1
print(n)
PYEOF
}
check "unrecorded findings LAC: failed copy leaves no passing avail row" "$(ledger_rows "$LAC_LEDGER" avail ok)" "0"
check "unrecorded findings LAC: the responders are recorded unavailable (record-failed)" "$(ledger_rows "$LAC_LEDGER" avail unavailable record-failed)" "2"

LAW_APPEND="$tmp/law-append.sh"
cat > "$LAW_APPEND" <<LAWEOF
#!/usr/bin/env bash
[ "\${1:-}" = "finding" ] && [ -n "\${LAW_FAIL:-}" ] && exit 74
exec bash "$HERE/ledger-append.sh" "\$@"
LAWEOF
chmod +x "$LAW_APPEND"
LAW_LEDGER="$tmp/law-ledger.jsonl"; : > "$LAW_LEDGER"
law_rc=0
LAW_FAIL=1 CR_LEDGER="$LAW_LEDGER" CRITIC_LEDGER_APPEND="$LAW_APPEND" \
    CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/law-out" 2> "$tmp/law-err" || law_rc=$?
check "unrecorded findings LAW: a failed finding batch makes the panel uncertified" "$law_rc" "5"
check "unrecorded findings LAW: a failed finding batch leaves no passing avail row" "$(ledger_rows "$LAW_LEDGER" avail ok)" "0"
check "unrecorded findings LAW: the responders are recorded unavailable (record-failed)" "$(ledger_rows "$LAW_LEDGER" avail unavailable record-failed)" "2"
check "unrecorded findings LAW: the failing member keeps its own unavailable reason" "$(ledger_rows "$LAW_LEDGER" avail unavailable)" "3"
LAW2_LEDGER="$tmp/law2-ledger.jsonl"; : > "$LAW2_LEDGER"
law2_rc=0
LAW_FAIL='' CR_LEDGER="$LAW2_LEDGER" CRITIC_LEDGER_APPEND="$LAW_APPEND" \
    CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/law2-out" 2> "$tmp/law2-err" || law2_rc=$?
check "unrecorded findings LAW control: a recorded run is certified" "$law2_rc" "0"
check "unrecorded findings LAW control: a recorded run still writes avail ok" "$(ledger_rows "$LAW2_LEDGER" avail ok)" "2"
check "unrecorded findings LAW control: a recorded run still writes its findings" "$(ledger_rows "$LAW2_LEDGER" finding)" "4"

LAP_SEQ="$tmp/lap-seq.jsonl"; : > "$LAP_SEQ"
LAP_PAR="$tmp/lap-par.jsonl"; : > "$LAP_PAR"
CR_LEDGER="$LAP_SEQ" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/lap-seq-out" 2> "$tmp/lap-seq-err"
CR_LEDGER="$LAP_PAR" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" \
    CRITIC_PARALLEL=1 \
    bash "$PANEL" <<< "$DIFF" > "$tmp/lap-par-out" 2> "$tmp/lap-par-err"
lap_summary="$(python3 - "$LAP_SEQ" "$LAP_PAR" <<'PYEOF'
import json, sys
def shape(p):
    rows = [json.loads(l) for l in open(p) if l.strip()]
    a = [r for r in rows if r.get('kind') == 'avail']
    f = [r for r in rows if r.get('kind') == 'finding']
    return (len(a), len(f),
            ','.join(sorted(r.get('model', '') for r in a)),
            ','.join(sorted(r.get('model', '') for r in f)))
sa, sf, sm, sfm = shape(sys.argv[1]); pa, pf, pm, pfm = shape(sys.argv[2])
print('seq_avail=%d' % sa); print('seq_find=%d' % sf)
print('par_avail=%d' % pa); print('par_find=%d' % pf)
print('avail_same=%s' % (sa == pa)); print('find_same=%s' % (sf == pf))
print('models_same=%s' % (sm == pm)); print('seq_models=%s' % sm)
print('find_models_same=%s' % (sfm == pfm)); print('seq_find_models=%s' % sfm)
PYEOF
)"
check "LAP: sequential avail rows (3)" "$(printf '%s\n' "$lap_summary" | sed -n 's/^seq_avail=//p')" "3"
check "LAP: sequential finding rows (4)" "$(printf '%s\n' "$lap_summary" | sed -n 's/^seq_find=//p')" "4"
check "LAP: parallel avail rows == sequential" "$(printf '%s\n' "$lap_summary" | sed -n 's/^avail_same=//p')" "True"
check "LAP: parallel finding rows == sequential" "$(printf '%s\n' "$lap_summary" | sed -n 's/^find_same=//p')" "True"
check "LAP: parallel avail model set == sequential" "$(printf '%s\n' "$lap_summary" | sed -n 's/^models_same=//p')" "True"
check "LAP: parallel finding model set == sequential" "$(printf '%s\n' "$lap_summary" | sed -n 's/^find_models_same=//p')" "True"
check "LAP: avail model set is the registry slugs" "$(printf '%s\n' "$lap_summary" | sed -n 's/^seq_models=//p')" "gptoss,kimi,qwen3coder"

WT_REPO="$tmp/review-worktree"
git init -q "$WT_REPO"
git -C "$WT_REPO" checkout -q -b main
git -C "$WT_REPO" config user.name test
git -C "$WT_REPO" config user.email test@example.invalid
printf 'base\n' > "$WT_REPO/review.txt"
git -C "$WT_REPO" add review.txt
git -C "$WT_REPO" commit -q -m base
git -C "$WT_REPO" checkout -q -b feature
printf 'changed\n' >> "$WT_REPO/review.txt"
git -C "$WT_REPO" add review.txt
git -C "$WT_REPO" commit -q -m feature
wt_head="$(git -C "$WT_REPO" rev-parse HEAD)"
WT_LEDGER="$tmp/worktree-ledger.jsonl"
: > "$WT_LEDGER"
CR_LEDGER="$WT_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" \
    bash "$PANEL" --worktree "$WT_REPO" > "$tmp/wt-out" 2> "$tmp/wt-err"
wt_rc=$?
check "WT1: --worktree real main...HEAD diff runs" "$wt_rc" "0"
check_contains "WT1: --worktree still emits panel output" "$(cat "$tmp/wt-out")" "# Critic Panel Review"
check "WT1: ledger rows use the reviewed worktree head" \
    "$(python3 - "$WT_LEDGER" "$wt_head" <<'PYEOF'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
print('yes' if rows and all(r.get('head') == sys.argv[2] for r in rows) else 'no')
PYEOF
)" "yes"

git -C "$WT_REPO" checkout -q main
wt_empty_rc=0
CR_LEDGER="$tmp/wt-empty-ledger.jsonl" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" \
    bash "$PANEL" --worktree "$WT_REPO" > "$tmp/wt-empty-out" 2> "$tmp/wt-empty-err" || wt_empty_rc=$?
check "WT2: empty --worktree diff uses distinct exit" "$wt_empty_rc" "4"
check_contains "WT2: empty --worktree diff refusal is loud" "$(cat "$tmp/wt-empty-err")" "REFUSING empty --worktree diff"

mkdir -p "$tmp/not-a-worktree"
wt_bad_rc=0
bash "$PANEL" --worktree "$tmp/not-a-worktree" > "$tmp/wt-bad-out" 2> "$tmp/wt-bad-err" || wt_bad_rc=$?
check "WT3: non-worktree path uses distinct exit" "$wt_bad_rc" "3"
check_contains "WT3: non-worktree refusal is explicit" "$(cat "$tmp/wt-bad-err")" "is not a git worktree"

FK_REPO="$tmp/fork-review"
FK_HIMMEL="$tmp/fork-himmel"
mkdir -p "$FK_HIMMEL/scripts/guardrails"
cp "$HERE/../guardrails/himmel-adapters.json" "$FK_HIMMEL/scripts/guardrails/himmel-adapters.json"
git init -q "$FK_REPO"
git -C "$FK_REPO" config commit.gpgsign false
git -C "$FK_REPO" config core.hooksPath .git/hooks
git -C "$FK_REPO" checkout -q -b main
git -C "$FK_REPO" config user.name test
git -C "$FK_REPO" config user.email test@example.invalid
git -C "$FK_REPO" remote add origin https://github.com/yotamleo-org/graphify.git
git -C "$FK_REPO" remote add upstream https://github.com/Graphify-Labs/graphify.git
printf 'base\n' > "$FK_REPO/base.txt"
git -C "$FK_REPO" add base.txt
git -C "$FK_REPO" commit -q -m base
printf 'upstream code\n' > "$FK_REPO/upstream-authored.txt"
git -C "$FK_REPO" add upstream-authored.txt
git -C "$FK_REPO" commit -q -m upstream
git -C "$FK_REPO" update-ref refs/remotes/upstream/v8 HEAD
git -C "$FK_REPO" symbolic-ref refs/remotes/upstream/HEAD refs/remotes/upstream/v8
git -C "$FK_REPO" reset -q --hard HEAD~1
git -C "$FK_REPO" checkout -q -b feature refs/remotes/upstream/v8
printf 'ours\n' > "$FK_REPO/our-carried.txt"
git -C "$FK_REPO" add our-carried.txt
git -C "$FK_REPO" commit -q -m ours
FK_CAPTURE="$tmp/fork-panel-input"
FK_STUB="$tmp/stub-cfp-capture.sh"
printf '%s\n' '#!/usr/bin/env bash' "tee -a \"$FK_CAPTURE\" | python3 \"$STUB_PY\" \"\$@\"" > "$FK_STUB"
chmod +x "$FK_STUB"
: > "$FK_CAPTURE"
HIMMEL_REPO="$FK_HIMMEL" CR_LEDGER="$tmp/fork-ledger.jsonl" CRITIC_LEDGER_APPEND="$LEDGER_NOOP" \
    CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$FK_STUB" \
    bash "$PANEL" --worktree "$FK_REPO" > "$tmp/fork-out" 2> "$tmp/fork-err"
check "FORK1: fork --worktree review runs" "$?" "0"
check_contains "FORK1: our carried file reaches the critics" "$(cat "$FK_CAPTURE")" "our-carried.txt"
if grepq "$(cat "$FK_CAPTURE")" -F "upstream-authored.txt"; then
    echo "FAIL - FORK1: upstream-authored commit reached the panel input"; fails=$((fails + 1))
else
    echo "ok - FORK1: upstream-authored commit is excluded from the panel input"
fi
check_contains "FORK1: the exclusion is announced" "$(cat "$tmp/fork-err")" "1 upstream-authored commit(s) excluded"

git -C "$FK_REPO" update-ref refs/remotes/upstream/side HEAD
: > "$FK_CAPTURE"
HIMMEL_REPO="$FK_HIMMEL" CR_LEDGER="$tmp/fork-ledger.jsonl" CRITIC_LEDGER_APPEND="$LEDGER_NOOP" \
    CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$FK_STUB" \
    bash "$PANEL" --worktree "$FK_REPO" > "$tmp/fork2-out" 2> "$tmp/fork2-err"
check "FORK2: fork review with an extra upstream branch runs" "$?" "0"
check_contains "FORK2: our carried file still reaches the critics" "$(cat "$FK_CAPTURE")" "our-carried.txt"

git -C "$FK_REPO" checkout -q -b onlyup refs/remotes/upstream/v8
HIMMEL_REPO="$FK_HIMMEL" CR_LEDGER="$tmp/fork-ledger.jsonl" CRITIC_LEDGER_APPEND="$LEDGER_NOOP" \
    CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$FK_STUB" \
    bash "$PANEL" --worktree "$FK_REPO" > "$tmp/fork3-out" 2> "$tmp/fork3-err"
check "FORK3: an upstream-only fork branch refuses the empty diff" "$?" "4"
if grepq "$(cat "$tmp/fork3-err")" -F "...HEAD"; then
    echo "FAIL - FORK3: the refusal names main...HEAD, not the narrowed range: $(cat "$tmp/fork3-err")"; fails=$((fails + 1))
else
    echo "ok - FORK3: the refusal names the narrowed range"
fi
git -C "$FK_REPO" checkout -q feature

PIN_STUB="$tmp/stub-dump-diff.sh"
cat > "$PIN_STUB" <<'EOS'
#!/usr/bin/env bash
# Dumps the diff it was handed, then answers with a clean review.
if [ -n "${PIN_DIFF_DUMP:-}" ]; then cat > "$PIN_DIFF_DUMP"; else cat > /dev/null; fi
printf '# pin First-Pass Review\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n'
EOS
chmod +x "$PIN_STUB"
python3 - "$tmp" <<'PYEOF'
import sys, json, os
tmp = sys.argv[1]
with open(os.path.join(tmp, 'critics-pin.json'), 'w') as fh:
    json.dump({'panel': [{'slug': 'pin', 'model': 'pin-model', 'provider': 'nvidia', 'tier': 'free'}]}, fh)
PYEOF

git -C "$WT_REPO" checkout -q feature
PIN_LEDGER="$tmp/pin-ledger.jsonl"
: > "$PIN_LEDGER"
PIN_DUMP="$tmp/pin-diff.txt"
rm -f "$PIN_DUMP"
pin_rc=0
CR_LEDGER="$PIN_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PIN_STUB" \
    PIN_DIFF_DUMP="$PIN_DUMP" \
    bash "$PANEL" --worktree "$WT_REPO" --head "$wt_head" --branch feature > "$tmp/pin-out" 2> "$tmp/pin-err" || pin_rc=$?
check "PIN1: --head matching the checkout runs" "$pin_rc" "0"
check "PIN1: ledger rows stamp the PINNED branch (not a fresh resolution)" \
    "$(python3 - "$PIN_LEDGER" <<'PYEOF'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
print('yes' if rows and all(r.get('branch') == 'feature' for r in rows) else 'no')
PYEOF
)" "yes"
PR_STUB="$tmp/stub-dump-pr.sh"
cat > "$PR_STUB" <<'EOS'
#!/usr/bin/env bash
cat > /dev/null
printf '%s\n' "${CR_TARGET_PR:-}" > "$PR_DUMP"
printf '# pr First-Pass Review\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n'
EOS
chmod +x "$PR_STUB"
PR_BIN="$tmp/pr-bin"; mkdir -p "$PR_BIN"
printf '#!/bin/sh\necho 4242\n' > "$PR_BIN/gh"; chmod +x "$PR_BIN/gh"
PR_DUMP="$tmp/pr-dump.txt"; export PR_DUMP
PATH="$PR_BIN:$PATH" CR_LEDGER="$tmp/pr-ledger.jsonl" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PR_STUB" \
    bash "$PANEL" --worktree "$WT_REPO" --head "$wt_head" --branch feature > /dev/null 2>&1 || true  # swallow-ok: asserted on the dump below
check "launch record: the critic receives the branch's open PR number" "$(cat "$PR_DUMP" 2>/dev/null)" "4242"
check "PIN1: the critic saw the diff of the PINNED range" \
    "$(cat "$PIN_DUMP" 2>/dev/null)" "$(git -C "$WT_REPO" diff "main...$wt_head")"
check "PIN1: ledger rows stamp the pinned head" \
    "$(python3 - "$PIN_LEDGER" "$wt_head" <<'PYEOF'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
print('yes' if rows and all(r.get('head') == sys.argv[2] for r in rows) else 'no')
PYEOF
)" "yes"

printf 'moved after capture\n' >> "$WT_REPO/review.txt"
git -C "$WT_REPO" add review.txt
git -C "$WT_REPO" commit -q -m moved
PIN2_LEDGER="$tmp/pin2-ledger.jsonl"
: > "$PIN2_LEDGER"
PIN2_DUMP="$tmp/pin2-diff.txt"
rm -f "$PIN2_DUMP"
pin2_rc=0
CR_LEDGER="$PIN2_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PIN_STUB" \
    PIN_DIFF_DUMP="$PIN2_DUMP" \
    bash "$PANEL" --worktree "$WT_REPO" --head "$wt_head" > "$tmp/pin2-out" 2> "$tmp/pin2-err" || pin2_rc=$?
check "PIN2: --worktree stale pin uses the distinct exit" "$pin2_rc" "7"
check_contains "PIN2: refusal names the moved checkout" "$(cat "$tmp/pin2-err")" \
    "the checkout moved since the caller captured its inputs"
check "PIN2: NO ledger rows stamped on a refused run" "$(wc -l < "$PIN2_LEDGER" | tr -d ' ')" "0"
check "PIN2: no critic ran (the diff was never handed out)" \
    "$([ -f "$PIN2_DUMP" ] && echo yes || echo no)" "no"

PIN3_LEDGER="$tmp/pin3-ledger.jsonl"
: > "$PIN3_LEDGER"
pin3_rc=0
( cd "$WT_REPO" && printf '%s' "$DIFF" \
    | CR_LEDGER="$PIN3_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
      CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PIN_STUB" \
      bash "$PANEL" --head "$wt_head" > "$tmp/pin3-out" 2> "$tmp/pin3-err" ) || pin3_rc=$?
check "PIN3: stdin lane stale pin uses the distinct exit" "$pin3_rc" "7"
check "PIN3: NO ledger rows stamped on a refused stdin run" "$(wc -l < "$PIN3_LEDGER" | tr -d ' ')" "0"

pin4_rc=0
( cd "$WT_REPO" && printf '%s' "$DIFF" | bash "$PANEL" --head HEAD > "$tmp/pin4-out" 2> "$tmp/pin4-err" ) || pin4_rc=$?
check "PIN4: --head HEAD rejected as a usage error" "$pin4_rc" "2"
check_contains "PIN4: rejection says why" "$(cat "$tmp/pin4-err")" "not a revision expression"

wt_moved_head="$(git -C "$WT_REPO" rev-parse HEAD)"
git -C "$WT_REPO" checkout -q -b feature-alias
PIN5_LEDGER="$tmp/pin5-ledger.jsonl"
: > "$PIN5_LEDGER"
pin5_rc=0
CR_LEDGER="$PIN5_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PIN_STUB" \
    bash "$PANEL" --worktree "$WT_REPO" --head "$wt_moved_head" --branch feature \
    > "$tmp/pin5-out" 2> "$tmp/pin5-err" || pin5_rc=$?
check "PIN5: same-SHA branch switch refuses" "$pin5_rc" "7"
check_contains "PIN5: refusal names the branch mismatch" "$(cat "$tmp/pin5-err")" \
    "is on branch feature-alias but the review was pinned to feature"
check "PIN5: NO ledger rows stamped on a refused run" "$(wc -l < "$PIN5_LEDGER" | tr -d ' ')" "0"
git -C "$WT_REPO" checkout -q main

git -C "$WT_REPO" checkout -q feature
pin_base="$(git -C "$WT_REPO" rev-parse main)"
PIN6_LEDGER="$tmp/pin6-ledger.jsonl"
: > "$PIN6_LEDGER"
PIN6_DUMP="$tmp/pin6-diff.txt"
rm -f "$PIN6_DUMP"
pin6_rc=0
CR_LEDGER="$PIN6_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PIN_STUB" \
    PIN_DIFF_DUMP="$PIN6_DUMP" \
    bash "$PANEL" --worktree "$WT_REPO" --head "$wt_moved_head" --branch feature \
    --base-sha "$pin_base" > "$tmp/pin6-out" 2> "$tmp/pin6-err" || pin6_rc=$?
check "PIN6: --base-sha matching the live base runs" "$pin6_rc" "0"
check "PIN6: the critic saw the diff of the PINNED base range" \
    "$(cat "$PIN6_DUMP" 2>/dev/null)" "$(git -C "$WT_REPO" diff "$pin_base...$wt_moved_head")"

git -C "$WT_REPO" checkout -q main
git -C "$WT_REPO" merge -q --no-ff -m "base moved" "$wt_head"
git -C "$WT_REPO" checkout -q feature
PIN7_LEDGER="$tmp/pin7-ledger.jsonl"
: > "$PIN7_LEDGER"
PIN7_DUMP="$tmp/pin7-diff.txt"
rm -f "$PIN7_DUMP"
pin7_rc=0
CR_LEDGER="$PIN7_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PIN_STUB" \
    PIN_DIFF_DUMP="$PIN7_DUMP" \
    bash "$PANEL" --worktree "$WT_REPO" --head "$wt_moved_head" --branch feature \
    --base-sha "$pin_base" > "$tmp/pin7-out" 2> "$tmp/pin7-err" || pin7_rc=$?
check "PIN7: --worktree runs against a base that advanced past the pin" "$pin7_rc" "0"
check "PIN7: the critic saw the diff of the PINNED base range" \
    "$(cat "$PIN7_DUMP" 2>/dev/null)" "$(git -C "$WT_REPO" diff "$pin_base...$wt_moved_head")"
check "PIN7: that range differs from the live base's" \
    "$([ "$(cat "$PIN7_DUMP" 2>/dev/null)" = "$(git -C "$WT_REPO" diff "main...$wt_moved_head")" ] && echo same || echo differs)" "differs"

PIN8_LEDGER="$tmp/pin8-ledger.jsonl"
: > "$PIN8_LEDGER"
pin8_rc=0
( cd "$WT_REPO" && printf '%s' "$DIFF" \
    | CR_LEDGER="$PIN8_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
      CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PIN_STUB" \
      bash "$PANEL" --base-sha "$pin_base" > "$tmp/pin8-out" 2> "$tmp/pin8-err" ) || pin8_rc=$?
check "PIN8: stdin lane runs against a base that advanced past the pin" "$pin8_rc" "0"

PIN12_LEDGER="$tmp/pin12-ledger.jsonl"
: > "$PIN12_LEDGER"
pin12_rc=0
( cd "$WT_REPO" && printf '%s' "$DIFF" \
    | CR_LEDGER="$PIN12_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
      CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PIN_STUB" \
      bash "$PANEL" --base main --base-sha "$wt_moved_head" > "$tmp/pin12-out" 2> "$tmp/pin12-err" ) || pin12_rc=$?
check "PIN12: a pin on the feature branch only refuses" "$pin12_rc" "7"
check_contains "PIN12: the refusal names the pin" "$(cat "$tmp/pin12-err")" "$wt_moved_head"
check "PIN12: NO ledger rows stamped on a refused run" "$(wc -l < "$PIN12_LEDGER" | tr -d ' ')" "0"

pin13_pin="$(git -C "$WT_REPO" rev-parse main)"
git -C "$WT_REPO" branch -q -f main "$pin_base"
PIN13_LEDGER="$tmp/pin13-ledger.jsonl"
: > "$PIN13_LEDGER"
pin13_rc=0
( cd "$WT_REPO" && printf '%s' "$DIFF" \
    | CR_LEDGER="$PIN13_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
      CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PIN_STUB" \
      bash "$PANEL" --base main --base-sha "$pin13_pin" > "$tmp/pin13-out" 2> "$tmp/pin13-err" ) || pin13_rc=$?
git -C "$WT_REPO" branch -q -f main "$pin13_pin"
check "PIN13: a base reset below the pin refuses" "$pin13_rc" "7"
check "PIN13: NO ledger rows stamped on a refused run" "$(wc -l < "$PIN13_LEDGER" | tr -d ' ')" "0"

pin9_rc=0
( cd "$WT_REPO" && printf '%s' "$DIFF" | bash "$PANEL" --base-sha main > "$tmp/pin9-out" 2> "$tmp/pin9-err" ) || pin9_rc=$?
check "PIN9: --base-sha main rejected as a usage error" "$pin9_rc" "2"
check_contains "PIN9: rejection says why" "$(cat "$tmp/pin9-err")" "not a revision expression"
git -C "$WT_REPO" checkout -q main

MASTER_REPO="$tmp/master-only"
git init -q "$MASTER_REPO"
git -C "$MASTER_REPO" checkout -q -b master
git -C "$MASTER_REPO" config user.name test
git -C "$MASTER_REPO" config user.email test@example.invalid
printf 'base\n' > "$MASTER_REPO/f.txt"
git -C "$MASTER_REPO" add f.txt
git -C "$MASTER_REPO" commit -q -m base
master_base="$(git -C "$MASTER_REPO" rev-parse master)"
git -C "$MASTER_REPO" checkout -q -b work
printf 'changed\n' >> "$MASTER_REPO/f.txt"
git -C "$MASTER_REPO" add f.txt
git -C "$MASTER_REPO" commit -q -m work
PIN10_LEDGER="$tmp/pin10-ledger.jsonl"
: > "$PIN10_LEDGER"
pin10_rc=0
( cd "$MASTER_REPO" && printf '%s' "$DIFF" \
    | CR_LEDGER="$PIN10_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
      CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PIN_STUB" \
      bash "$PANEL" --base master --base-sha "$master_base" > "$tmp/pin10-out" 2> "$tmp/pin10-err" ) || pin10_rc=$?
check "PIN10: --base master lets a master-only repo verify its unmoved base" "$pin10_rc" "0"
pin10b_rc=0
( cd "$MASTER_REPO" && printf '%s' "$DIFF"     | CR_LEDGER="$tmp/pin10b-ledger.jsonl" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh"       CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PIN_STUB"       bash "$PANEL" --base-sha "$master_base" > "$tmp/pin10b-out" 2> "$tmp/pin10b-err" ) || pin10b_rc=$?
check "PIN10: control — an unnamed base cannot be verified on a master-only repo" "$pin10b_rc" "7"

PIN11_LEDGER="$tmp/pin11-ledger.jsonl"
: > "$PIN11_LEDGER"
git -C "$MASTER_REPO" checkout -q --orphan elsewhere
printf 'divergent\n' >> "$MASTER_REPO/f.txt"
git -C "$MASTER_REPO" add f.txt
git -C "$MASTER_REPO" commit -q -m elsewhere
git -C "$MASTER_REPO" checkout -q work
pin11_rc=0
( cd "$MASTER_REPO" && printf '%s' "$DIFF" \
    | CR_BASE_BRANCH=elsewhere CR_LEDGER="$PIN11_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
      CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PIN_STUB" \
      bash "$PANEL" --base master --base-sha "$master_base" > "$tmp/pin11-out" 2> "$tmp/pin11-err" ) || pin11_rc=$?
check "PIN11: --base beats CR_BASE_BRANCH when verifying the pin" "$pin11_rc" "0"
pin11b_rc=0
( cd "$MASTER_REPO" && printf '%s' "$DIFF" \
    | CR_BASE_BRANCH=elsewhere CR_LEDGER="$tmp/pin11b-ledger.jsonl" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
      CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PIN_STUB" \
      bash "$PANEL" --base-sha "$master_base" > "$tmp/pin11b-out" 2> "$tmp/pin11b-err" ) || pin11b_rc=$?
check "PIN11: control — without --base the env-resolved base refuses" "$pin11b_rc" "7"

PR_REPO="$tmp/pinref-repo"
git init -q "$PR_REPO"
git -C "$PR_REPO" checkout -q -b main
git -C "$PR_REPO" config user.name test
git -C "$PR_REPO" config user.email test@example.invalid
printf 'base\n' > "$PR_REPO/f.txt"
git -C "$PR_REPO" add f.txt
git -C "$PR_REPO" commit -q -m base
git -C "$PR_REPO" checkout -q -b prside
printf 'outside change\n' >> "$PR_REPO/f.txt"
git -C "$PR_REPO" add f.txt
git -C "$PR_REPO" commit -q -m pr-change
pr_oid="$(git -C "$PR_REPO" rev-parse HEAD)"
git -C "$PR_REPO" update-ref refs/himmel/outside/7 "$pr_oid"
git -C "$PR_REPO" checkout -q main
git -C "$PR_REPO" branch -q -D prside
git -C "$PR_REPO" checkout -q -b elsewhere
printf 'live checkout only\n' > "$PR_REPO/live.txt"
git -C "$PR_REPO" add live.txt
git -C "$PR_REPO" commit -q -m live
pr_live="$(git -C "$PR_REPO" rev-parse HEAD)"
PINREF_STUB="$tmp/stub-pinref-env.sh"
cat > "$PINREF_STUB" <<'EOS'
#!/usr/bin/env bash
cat > "$PINREF_DIFF_DUMP"
printf '%s %s\n' "${CR_TARGET_HEAD:-}" "${CR_TARGET_BRANCH:-}" > "$PINREF_ENV_DUMP"
printf '%s\n' "${REVIEW_ROOT:-}" > "$PINREF_ENV_DUMP.root"
printf '# pinref First-Pass Review\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n'
EOS
chmod +x "$PINREF_STUB"
pinref_run() {
    local label="$1" lane="$2"; shift 2
    PINREF_LEDGER="$tmp/pinref-$label-ledger.jsonl"; : > "$PINREF_LEDGER"
    PINREF_DIFF_DUMP="$tmp/pinref-$label-diff.txt"; PINREF_ENV_DUMP="$tmp/pinref-$label-env.txt"
    rm -f "$PINREF_DIFF_DUMP" "$PINREF_ENV_DUMP"
    export PINREF_DIFF_DUMP PINREF_ENV_DUMP
    pinref_rc=0
    if [ "$lane" = worktree ]; then
        CR_TARGET_PR=7 CR_LEDGER="$PINREF_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
            CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PINREF_STUB" \
            bash "$PANEL" --worktree "$PR_REPO" "$@" > "$tmp/pinref-$label-out" 2> "$tmp/pinref-$label-err" || pinref_rc=$?
    else
        ( cd "$PR_REPO" && git diff "main...$pr_oid" \
            | CR_TARGET_PR=7 CR_LEDGER="$PINREF_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
              CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PINREF_STUB" \
              bash "$PANEL" "$@" > "$tmp/pinref-$label-out" 2> "$tmp/pinref-$label-err" ) || pinref_rc=$?
    fi
}
pinref_ledger_is() {
    python3 - "$PINREF_LEDGER" "$1" "$2" <<'PYEOF'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
print('yes' if rows and all(r.get('head') == sys.argv[2] and r.get('branch') == sys.argv[3] for r in rows) else 'no')
PYEOF
}
pinref_ran() { [ -f "$PINREF_DIFF_DUMP" ] && echo yes || echo no; }

pinref_run 1 worktree --head "$pr_oid" --branch feat/outside-thing --pin-ref refs/himmel/outside/7
check "PINREF1: a ref at --head runs from a checkout on another branch and commit (--worktree)" "$pinref_rc" "0"
check "PINREF1: the critic saw the diff of the REF, not the live checkout" \
    "$(cat "$PINREF_DIFF_DUMP" 2>/dev/null)" "$(git -C "$PR_REPO" diff "main...$pr_oid")"
check "PINREF1: ledger rows stamp the ref's head and the --branch name, never the live ones" \
    "$(pinref_ledger_is "$pr_oid" feat/outside-thing)" "yes"
pinref_stamp="$(cat "$PINREF_ENV_DUMP" 2>/dev/null)"  # read-sink-ok: reads the test's own fixture output under its mktemp dir
check "PINREF1: the member sees the ref's head and the --branch name in CR_TARGET_HEAD and CR_TARGET_BRANCH" \
    "$pinref_stamp" "$pr_oid feat/outside-thing"
check "PINREF1: and the reviewed folder in REVIEW_ROOT, so an alert it raises names the reviewed repository" \
    "$(cat "$PINREF_ENV_DUMP.root" 2>/dev/null)" "$(git -C "$PR_REPO" rev-parse --show-toplevel)"
pinref_run 2 stdin --head "$pr_oid" --branch feat/outside-thing --pin-ref refs/himmel/outside/7
check "PINREF2: a ref at --head runs from a checkout on another branch and commit (stdin)" "$pinref_rc" "0"
check "PINREF2: the critic saw the piped diff of the REF (stdin)" \
    "$(cat "$PINREF_DIFF_DUMP" 2>/dev/null)" "$(git -C "$PR_REPO" diff "main...$pr_oid")"
check "PINREF2: ledger rows stamp the ref's head and the --branch name (stdin)" \
    "$(pinref_ledger_is "$pr_oid" feat/outside-thing)" "yes"
pinref_stamp="$(cat "$PINREF_ENV_DUMP" 2>/dev/null)"  # read-sink-ok: reads the test's own fixture output under its mktemp dir
check "PINREF2: the member sees the ref's head and the --branch name (stdin)" \
    "$pinref_stamp" "$pr_oid feat/outside-thing"

pinref_run 3 worktree --head "$pr_oid" --branch feat/outside-thing --pin-ref refs/himmel/outside/999
check "PINREF3: a ref that resolves to no commit refuses (exit 7)" "$pinref_rc" "7"
check_contains "PINREF3: the refusal names --pin-ref" "$(cat "$tmp/pinref-3-err")" "REFUSING --pin-ref refs/himmel/outside/999"
check "PINREF3: no ledger rows stamped, no critic ran" "$(wc -l < "$PINREF_LEDGER" | tr -d ' ')$(pinref_ran)" "0no"

pinref_run 4 worktree --head "$pr_live" --branch feat/outside-thing --pin-ref refs/himmel/outside/7
check "PINREF4: a ref at a commit other than --head refuses (exit 7)" "$pinref_rc" "7"
check_contains "PINREF4: the refusal names the pinned ref's commit" "$(cat "$tmp/pinref-4-err")" "$pr_oid"
check "PINREF4: no ledger rows stamped, no critic ran" "$(wc -l < "$PINREF_LEDGER" | tr -d ' ')$(pinref_ran)" "0no"
pinref_run 4b stdin --head "$pr_live" --branch feat/outside-thing --pin-ref refs/himmel/outside/7
check "PINREF4: a mismatched ref refuses in the stdin lane too" "$pinref_rc" "7"
check "PINREF4: stdin lane stamps nothing and runs no critic" "$(wc -l < "$PINREF_LEDGER" | tr -d ' ')$(pinref_ran)" "0no"

pinref5_rc=0
mkdir -p "$tmp/pinref-nogit"
( cd "$tmp/pinref-nogit" && printf '%s' "$DIFF" \
    | CRITICS_JSON="$tmp/critics-pin.json" CRITIC_FIRST_PASS="$PINREF_STUB" \
      bash "$PANEL" --head "$pr_oid" --branch feat/outside-thing --pin-ref refs/himmel/outside/7 > "$tmp/pinref-5-out" 2> "$tmp/pinref-5-err" ) || pinref5_rc=$?
check "PINREF5: --pin-ref with no git worktree refuses (exit 7)" "$pinref5_rc" "7"
check_contains "PINREF5: the refusal says there is no worktree" "$(cat "$tmp/pinref-5-err")" "REFUSING --pin-ref refs/himmel/outside/7 — no git worktree"

pinref_run 6a worktree --head "$pr_oid" --branch feat/outside-thing --pin-ref
check "PINREF6: --pin-ref with no value is a usage error" "$pinref_rc" "2"
check_contains "PINREF6: the error says the ref is missing" "$(cat "$tmp/pinref-6a-err")" "--pin-ref requires a ref name"
pinref_run 6b worktree --pin-ref --head "$pr_oid" --branch feat/outside-thing
check "PINREF6: --pin-ref followed by an option is a usage error" "$pinref_rc" "2"
check_contains "PINREF6: the error says an option is not a ref" "$(cat "$tmp/pinref-6b-err")" "--pin-ref must be a plain ref name"
pinref_run 6c worktree --head "$pr_oid" --branch feat/outside-thing --pin-ref 'HEAD~1'
check "PINREF6: --pin-ref with a revision expression is a usage error" "$pinref_rc" "2"
check_contains "PINREF6: the error says a revision expression is not a ref" "$(cat "$tmp/pinref-6c-err")" "--pin-ref must be a plain ref name"
pinref_run 6d worktree --head "$pr_oid" --pin-ref refs/himmel/outside/7
check "PINREF6: --pin-ref without --branch is a usage error (the live branch must never be stamped)" "$pinref_rc" "2"
check_contains "PINREF6: the error names --branch" "$(cat "$tmp/pinref-6d-err")" "--pin-ref requires --branch"
check "PINREF6: a usage error runs no critic" "$(pinref_ran)" "no"

pinref_run 7 worktree --head "$pr_oid" --branch feat/outside-thing
check "PINREF7: control — without --pin-ref the same --head refuses on a checkout elsewhere" "$pinref_rc" "7"
pinref_run 7b worktree --head "$pr_live" --branch feat/outside-thing
check "PINREF7: control — without --pin-ref the live --head with another --branch refuses" "$pinref_rc" "7"
check_contains "PINREF7: control — the refusal is the live-branch check" "$(cat "$tmp/pinref-7b-err")" \
    "is on branch elsewhere but the review was pinned to feat/outside-thing"
pinref_run 7c worktree --head "$pr_live" --branch elsewhere
check "PINREF7: control — without --pin-ref the live head and branch still run" "$pinref_rc" "0"

NWS_DIR="$tmp/non-worktree-cwd"
mkdir -p "$NWS_DIR"
NWS_LEDGER="$tmp/nws-ledger.jsonl"
: > "$NWS_LEDGER"
nws_rc=0
( cd "$NWS_DIR" && printf '%s' "$DIFF" \
    | CR_LEDGER="$NWS_LEDGER" CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" \
      bash "$PANEL" > "$tmp/nws-out" 2> "$tmp/nws-err" ) || nws_rc=$?
check "NWS: review runs from a non-worktree cwd (exit 0, was 5)" "$nws_rc" "0"
check_contains "NWS: loud self-append-skipped warning" "$(cat "$tmp/nws-err")" "stdin review outside a git worktree"
check_contains "NWS: warning names the skipped self-append" "$(cat "$tmp/nws-err")" "CR-ledger self-append skipped"
check "NWS: merged review output still emitted" "$(grep -cF '# Critic Panel Review' "$tmp/nws-out")" "1"
check "NWS: NO ledger rows written (self-append skipped)" "$(wc -l < "$NWS_LEDGER" | tr -d ' ')" "0"

REAL_NODE="$(command -v node)"
NODE_SHIM_DIR="$tmp/node-shim"
NODE_SHIM_LOG="$tmp/node-shim.log"
mkdir -p "$NODE_SHIM_DIR"
# shellcheck disable=SC2016
printf '%s\n' '#!/usr/bin/env bash' \
    'case "${1:-}" in *finding-reraise.js) echo called >> "$NODE_SHIM_LOG" ;; esac' \
    "exec \"$REAL_NODE\" \"\$@\"" > "$NODE_SHIM_DIR/node"
chmod +x "$NODE_SHIM_DIR/node"
export NODE_SHIM_LOG
: > "$NODE_SHIM_LOG"
nws2_rc=0
( cd "$NWS_DIR" && printf '%s' "$DIFF" \
    | PATH="$NODE_SHIM_DIR:$PATH" CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" \
      bash "$PANEL" > "$tmp/nws2-out" 2> "$tmp/nws2-err" ) || nws2_rc=$?
check "NWS2: stdin review outside a worktree still exits 0" "$nws2_rc" "0"
check "NWS2: stderr carries no unbound-variable error" "$(grep -cF 'unbound variable' "$tmp/nws2-err")" "0"
check "NWS2: no 'disposition lookup failed' notice" "$(grep -cF 'disposition lookup failed' "$tmp/nws2-err")" "0"
check "NWS2: the disposition lookup is not run without a ledger" "$(wc -l < "$NODE_SHIM_LOG" | tr -d ' ')" "0"
check "NWS2: findings stay active in the merged review" "$(grep -cE '\[[a-z0-9]+-1\]:' "$tmp/nws2-out")" "1"

BR_TEMPLATE="$tmp/br-template"
git init -q "$BR_TEMPLATE"
git -C "$BR_TEMPLATE" checkout -q -b master
git -C "$BR_TEMPLATE" config user.name test
git -C "$BR_TEMPLATE" config user.email test@example.invalid
printf 'base\n' > "$BR_TEMPLATE/r.txt"
git -C "$BR_TEMPLATE" add r.txt
git -C "$BR_TEMPLATE" commit -q -m base

br_from_template() {
    local dest="$1" branch="$2"
    cp -R "$BR_TEMPLATE" "$dest"
    if [ "$branch" != "master" ]; then
        git -C "$dest" branch -q -m master "$branch"
    fi
}

BR_REPO="$tmp/base-resolve-repo"
br_from_template "$BR_REPO" master
git -C "$BR_REPO" update-ref refs/remotes/origin/master "$(git -C "$BR_REPO" rev-parse master)"
git -C "$BR_REPO" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
git -C "$BR_REPO" checkout -q -b feature
printf 'change\n' >> "$BR_REPO/r.txt"
git -C "$BR_REPO" add r.txt
git -C "$BR_REPO" commit -q -m feature
b1_rc=0
CR_BASE_BRANCH=zzz-nope-override CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" \
    bash "$PANEL" --worktree "$BR_REPO" > "$tmp/b1-out" 2> "$tmp/b1-err" || b1_rc=$?
check "B1: CR_BASE_BRANCH override is honored (diff fails on the override, exit 5)" "$b1_rc" "5"
check_contains "B1: failed diff names the OVERRIDE base, not origin/HEAD's master" "$(cat "$tmp/b1-err")" "diff zzz-nope-override...HEAD"

b2_rc=0
CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" \
    bash "$PANEL" --worktree "$BR_REPO" > "$tmp/b2-out" 2> "$tmp/b2-err" || b2_rc=$?
check "B2: origin/HEAD fallback resolves master and the diff runs (exit 0)" "$b2_rc" "0"
check_contains "B2: panel output emitted (diff against master ran)" "$(cat "$tmp/b2-out")" "# Critic Panel Review"

: > "$NODE_SHIM_LOG"
b2c_rc=0
PATH="$NODE_SHIM_DIR:$PATH" CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" \
    bash "$PANEL" --worktree "$BR_REPO" > "$tmp/b2c-out" 2> "$tmp/b2c-err" || b2c_rc=$?
check "B2c: worktree review with the ledger on exits 0" "$b2c_rc" "0"
check "B2c: the disposition lookup still runs once" "$(wc -l < "$NODE_SHIM_LOG" | tr -d ' ')" "1"
check "B2c: the lookup succeeds (no failure notice)" "$(grep -cF 'disposition lookup failed' "$tmp/b2c-err")" "0"

BR3_REPO="$tmp/base-resolve-main-fallback"
br_from_template "$BR3_REPO" trunk
git -C "$BR3_REPO" checkout -q -b feature
printf 'change\n' >> "$BR3_REPO/r.txt"
git -C "$BR3_REPO" add r.txt
git -C "$BR3_REPO" commit -q -m feature
b3_rc=0
CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" \
    bash "$PANEL" --worktree "$BR3_REPO" > "$tmp/b3-out" 2> "$tmp/b3-err" || b3_rc=$?
check "B3: no override + no origin/HEAD falls back to main (diff fails, exit 5)" "$b3_rc" "5"
check_contains "B3: failed diff names the FINAL fallback base main" "$(cat "$tmp/b3-err")" "diff main...HEAD"

BR4_REPO="$tmp/base-resolve-origin-only"
br_from_template "$BR4_REPO" develop
git -C "$BR4_REPO" update-ref refs/remotes/origin/develop "$(git -C "$BR4_REPO" rev-parse develop)"
git -C "$BR4_REPO" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/develop
git -C "$BR4_REPO" checkout -q -b feature
printf 'change\n' >> "$BR4_REPO/r.txt"
git -C "$BR4_REPO" add r.txt
git -C "$BR4_REPO" commit -q -m feature
git -C "$BR4_REPO" branch -D develop
b4_rc=0
CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" \
    bash "$PANEL" --worktree "$BR4_REPO" > "$tmp/b4-out" 2> "$tmp/b4-err" || b4_rc=$?
check "B4: origin-only base diffs origin/<name> and runs (exit 0)" "$b4_rc" "0"
check_contains "B4: panel output emitted (diff against origin/develop ran)" "$(cat "$tmp/b4-out")" "# Critic Panel Review"

BR5_REPO="$tmp/base-resolve-local-verifies"
br_from_template "$BR5_REPO" develop
git -C "$BR5_REPO" update-ref refs/remotes/origin/develop "$(git -C "$BR5_REPO" rev-parse develop)"
git -C "$BR5_REPO" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/develop
printf 'origin-only-ancestral-marker\n' >> "$BR5_REPO/r.txt"
git -C "$BR5_REPO" add r.txt
git -C "$BR5_REPO" commit -q -m advance-local-develop
git -C "$BR5_REPO" checkout -q -b feature
printf 'feature-change\n' >> "$BR5_REPO/r.txt"
git -C "$BR5_REPO" add r.txt
git -C "$BR5_REPO" commit -q -m feature
B5_STUB="$tmp/b5-cfp.sh"
cat > "$B5_STUB" <<'STUBEOF'
#!/usr/bin/env bash
# Discriminate which base ref was diffed. The ancestral marker is ADDED only
# when origin/develop (C0) is the base; when bare local develop (C0a, which
# already contains the marker) is the base the marker is mere context, so the
# unified-diff ADDITION prefix '+origin-only-ancestral-marker' is present in the
# origin/ diff and absent from the bare-local diff.
input="$(cat)"
if grep -qF '+origin-only-ancestral-marker' <<<"$input"; then
    ref='ORIGIN-REF-USED'
else
    ref='LOCAL-REF-USED'
fi
printf '# gptoss First-Pass Review\n\n## Critical Issues (1 found)\n- [gptoss-1]: %s [r.txt:3]\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n' "$ref"
STUBEOF
chmod +x "$B5_STUB"
b5_remote_base="$(git -C "$BR5_REPO" rev-parse refs/remotes/origin/develop)"
b5_rc=0
CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$B5_STUB" \
    bash "$PANEL" --worktree "$BR5_REPO" --base develop --base-sha "$b5_remote_base" \
    > "$tmp/b5-out" 2> "$tmp/b5-err" || b5_rc=$?
check "B5: remote base pin ignores the stale local branch instead of false exit 7" "$b5_rc" "0"
check_contains "B5: REMOTE-TRACKING ref used despite a verifying local branch" "$(cat "$tmp/b5-out")" "ORIGIN-REF-USED"

BR6_REPO="$tmp/base-resolve-tag-shadow"
br_from_template "$BR6_REPO" develop
_b6_c0="$(git -C "$BR6_REPO" rev-parse HEAD)"
printf 'tag-only-ancestral-marker\n' >> "$BR6_REPO/r.txt"
git -C "$BR6_REPO" add r.txt
git -C "$BR6_REPO" commit -q -m tagpoint
git -C "$BR6_REPO" tag develop
git -C "$BR6_REPO" update-ref refs/remotes/origin/develop "$_b6_c0"
git -C "$BR6_REPO" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/develop
git -C "$BR6_REPO" checkout -q -b feature
printf 'feature-change\n' >> "$BR6_REPO/r.txt"
git -C "$BR6_REPO" add r.txt
git -C "$BR6_REPO" commit -q -m feature
git -C "$BR6_REPO" branch -D develop
B6_STUB="$tmp/b6-cfp.sh"
cat > "$B6_STUB" <<'STUBEOF'
#!/usr/bin/env bash
# Discriminate which base ref was diffed. origin/develop (C0) as the base
# includes the marker as an ADDITION (the marker is in C1, between C0 and
# HEAD); the tag develop (C1) as the base is HEAD's ancestor, so the marker is
# mere context and the '+...' addition is absent.
input="$(cat)"
if grep -qF '+tag-only-ancestral-marker' <<<"$input"; then
    ref='ORIGIN-REF-USED'
else
    ref='TAG-REF-USED'
fi
printf '# gptoss First-Pass Review\n\n## Critical Issues (1 found)\n- [gptoss-1]: %s [r.txt:3]\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n' "$ref"
STUBEOF
chmod +x "$B6_STUB"
b6_rc=0
CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$B6_STUB" \
    bash "$PANEL" --worktree "$BR6_REPO" > "$tmp/b6-out" 2> "$tmp/b6-err" || b6_rc=$?
check "B6: tag-shadowed base diffs origin/<name> and runs (exit 0)" "$b6_rc" "0"
check_contains "B6: origin/<name> used (not the shadowing tag)" "$(cat "$tmp/b6-out")" "ORIGIN-REF-USED"

NC_STUB="$tmp/nc-cfp.sh"
cat > "$NC_STUB" <<'EOS'
#!/usr/bin/env bash
cat >/dev/null
echo "# nc First-Pass Review"
echo ""
echo "## Critical Issues (1 found)"
echo "- [nc-1]: global concern with no code location"
echo ""
echo "## Important Issues (0 found)"
echo ""
echo "## Suggestions (0 found)"
EOS
chmod +x "$NC_STUB"
NC_JSON="$tmp/critics-nc.json"
printf '%s' '{"panel":[{"slug":"nc","model":"fake/nc","provider":"test","tier":"free","effort":"medium"}]}' > "$NC_JSON"
NC_LEDGER="$tmp/nc-ledger.jsonl"
: > "$NC_LEDGER"
printf '%s' "$DIFF" | CR_LEDGER="$NC_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$NC_JSON" CRITIC_FIRST_PASS="$NC_STUB" bash "$PANEL" > "$tmp/nc-out" 2> "$tmp/nc-err"
nc_fields="$(python3 - "$NC_LEDGER" <<'PYEOF'
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
f = [r for r in rows if r.get('kind') == 'finding']
print('findings=' + str(len(f)))
if f:
    print('file=' + repr(f[0].get('file', '<MISSING>')))
    print('line=' + repr(f[0].get('line', '<MISSING>')))
else:
    print('file=<no-finding>')
    print('line=<no-finding>')
PYEOF
)"
check "NC: citation-less finding self-appends (one finding row)" "$(printf '%s\n' "$nc_fields" | sed -n 's/^findings=//p')" "1"
check "NC: citation-less finding has EMPTY file" "$(printf '%s\n' "$nc_fields" | sed -n 's/^file=//p')" "''"
check "NC: citation-less finding has EMPTY line" "$(printf '%s\n' "$nc_fields" | sed -n 's/^line=//p')" "''"

stderr_e="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/does-not-exist.json" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>&1 >/dev/null)"
out_e="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/does-not-exist.json" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>/dev/null)"
check "E: warning on missing registry" "$(printf '%s\n' "$stderr_e" | grep -cF 'anchor-only')" "1"
check "E: anchor used (1/1)" "$(printf '%s\n' "$out_e" | grep -cF '(1/1 critics responded)')" "1"
check_contains "E: anchor finding present" "$out_e" "[$ANCHOR_SLUG-"
check_contains "E: codex anchor branch ran" "$out_e" "[codex-1]:"

printf '{}' > "$tmp/critics-empty.json"
stderr_e2="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-empty.json" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>&1 >/dev/null)"
check "E2: empty JSON -> anchor warning" "$(printf '%s\n' "$stderr_e2" | grep -cF 'anchor-only')" "1"

out_f="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-paid.json" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>/dev/null)"
stderr_f="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-paid.json" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>&1 >/dev/null)"
check "F: paid kimi skipped -> 2/2" "$(printf '%s\n' "$out_f" | grep -cF '(2/2 critics responded)')" "1"
check_contains "F: paid kimi reported tier-excluded" "$stderr_f" \
    "panel-availability: kimi unavailable (tier=paid not in filter(free)) reason=tier-excluded"
check "F: kimi never actually consulted (no ok line)" \
    "$(printf '%s\n' "$stderr_f" | grep -cF 'panel-availability: kimi ok')" "0"

FL_LEDGER="$tmp/fl-ledger.jsonl"
: > "$FL_LEDGER"
CR_LEDGER="$FL_LEDGER" CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" \
    CRITICS_JSON="$tmp/critics-paid.json" CRITIC_FIRST_PASS="$STUB" \
    bash "$PANEL" <<< "$DIFF" > "$tmp/fl-out" 2> "$tmp/fl-err"
fl_rc=$?
fl_summary="$(python3 - "$FL_LEDGER" <<'PYEOF'
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
avail = [r for r in rows if r.get('kind') == 'avail']
kimi = [r for r in avail if r.get('model') == 'kimi']
print('avail=' + str(len(avail)))
print('ok=' + str(sum(r.get('status') == 'ok' for r in avail)))
print('kimi-count=' + str(len(kimi)))
print('kimi-status=' + (kimi[0].get('status', '') if kimi else 'MISSING'))
print('kimi-reason=' + (kimi[0].get('reason', '') if kimi else 'MISSING'))
PYEOF
)"
check "FL: panel exit code unaffected" "$fl_rc" "0"
check "FL: 3 avail rows (2 real responders + 1 tier-excluded)" \
    "$(printf '%s\n' "$fl_summary" | sed -n 's/^avail=//p')" "3"
check "FL: the 2 real responders are still ok" "$(printf '%s\n' "$fl_summary" | sed -n 's/^ok=//p')" "2"
check "FL: exactly one kimi avail row (not double-counted)" \
    "$(printf '%s\n' "$fl_summary" | sed -n 's/^kimi-count=//p')" "1"
check "FL: kimi row is unavailable" "$(printf '%s\n' "$fl_summary" | sed -n 's/^kimi-status=//p')" "unavailable"
check "FL: kimi reason is tier-excluded (NOT an exhaustion class)" \
    "$(printf '%s\n' "$fl_summary" | sed -n 's/^kimi-reason=//p')" "tier-excluded"

check "G: Critic Panel Review header" "$(printf '%s\n' "$out_b" | grep -cF '# Critic Panel Review')" "1"

check "H: Critical Issues heading" "$(printf '%s\n' "$out_b" | grep -cF '## Critical Issues')" "1"
check "H: Important Issues heading" "$(printf '%s\n' "$out_b" | grep -cF '## Important Issues')" "1"
check "H: Suggestions heading" "$(printf '%s\n' "$out_b" | grep -cF '## Suggestions')" "1"

check_contains "I1: Critical Issues (1 found)" "$out_a" "## Critical Issues (1 found)"
check_contains "I1: Important Issues (2 found)" "$out_a" "## Important Issues (2 found)"
check_contains "I1: Suggestions (1 found)" "$out_a" "## Suggestions (1 found)"

printf '{not json}' > "$tmp/critics-bad.json"
stderr_i2="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-bad.json" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>&1 >/dev/null)"
out_i2="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-bad.json" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>/dev/null)"
check "I2: malformed JSON -> anchor warning" "$(printf '%s\n' "$stderr_i2" | grep -cF 'anchor-only')" "1"
check_contains "I2: malformed JSON -> anchor finding present" "$out_i2" "[$ANCHOR_SLUG-"
check_contains "I2: codex anchor branch ran" "$out_i2" "[codex-1]:"

STUB_HANG="$tmp/stub-hang.sh"
printf '%s\n' '#!/usr/bin/env bash' > "$STUB_HANG"
printf '%s\n' 'sleep 999' >> "$STUB_HANG"
chmod +x "$STUB_HANG"

HANG_JSON="$tmp/critics-hang.json"
printf '%s\n' '{"panel":[{"slug":"hang-critic","model":"fake/hang","provider":"test","tier":"free","effort":"medium"}]}' > "$HANG_JSON"

retry_once() {
    "$1" && return 0
    echo "note - $1: probe failed once, retrying (loaded-runner tolerance)"
    "$1" || true
}

if [ -n "$_TIMEOUT_BIN" ]; then
    j1_case() {
        j_rc=0
        stderr_j="$(printf '%s' "$DIFF" | CRITIC_TIMEOUT_SECS=2 CRITICS_JSON="$HANG_JSON" CRITIC_FIRST_PASS="$STUB_HANG" \
            "$_TIMEOUT_BIN" 20 bash "$PANEL" 2>&1 >/dev/null)" || j_rc=$?
        grepq "$stderr_j" -F "unavailable (timeout 2s)" \
            && grepq "$stderr_j" -F "hang-critic" \
            && [ "$j_rc" = "1" ]
    }
    retry_once j1_case

    check_contains "J1: hung member timeout in stderr" "$stderr_j" "unavailable (timeout 2s)"
    check_contains "J1: hung member slug in stderr" "$stderr_j" "hang-critic"
    check "J1: all-hang -> exit 1" "$j_rc" "1"

    HANG_OVERRIDE_JSON="$tmp/critics-hang-override.json"
    printf '%s\n' '{"panel":[{"slug":"hang-critic2","model":"fake/hang2","provider":"test","tier":"free","effort":"medium","timeout_secs":1}]}' > "$HANG_OVERRIDE_JSON"

    j2_case() {
        j2_rc=0
        stderr_j2="$(printf '%s' "$DIFF" | CRITIC_TIMEOUT_SECS=20 CRITICS_JSON="$HANG_OVERRIDE_JSON" CRITIC_FIRST_PASS="$STUB_HANG" \
            "$_TIMEOUT_BIN" 20 bash "$PANEL" 2>&1 >/dev/null)" || j2_rc=$?
        grepq "$stderr_j2" -F "unavailable (timeout 1s)" \
            && grepq "$stderr_j2" -F "hang-critic2" \
            && [ "$j2_rc" = "1" ]
    }
    retry_once j2_case

    check_contains "J2: row timeout_secs overrides shared default (1s, not 20s)" "$stderr_j2" "unavailable (timeout 1s)"
    check_contains "J2: overridden member slug in stderr" "$stderr_j2" "hang-critic2"
    check "J2: all-hang (override) -> exit 1" "$j2_rc" "1"

    HANG_BAD_JSON="$tmp/critics-hang-bad.json"
    printf '%s\n' '{"panel":[{"slug":"hang-critic3","model":"fake/hang3","provider":"test","tier":"free","effort":"medium","timeout_secs":"nope"}]}' > "$HANG_BAD_JSON"

    j3_case() {
        j3_rc=0
        stderr_j3="$(printf '%s' "$DIFF" | CRITIC_TIMEOUT_SECS=2 CRITICS_JSON="$HANG_BAD_JSON" CRITIC_FIRST_PASS="$STUB_HANG" \
            "$_TIMEOUT_BIN" 20 bash "$PANEL" 2>&1 >/dev/null)" || j3_rc=$?
        grepq "$stderr_j3" -F "unavailable (timeout 2s)" \
            && grepq "$stderr_j3" -F "hang-critic3" \
            && [ "$j3_rc" = "1" ]
    }
    retry_once j3_case

    check_contains "J3: invalid timeout_secs falls back to shared default (2s)" "$stderr_j3" "unavailable (timeout 2s)"
    check_contains "J3: invalid timeout_secs logs a warning" "$stderr_j3" "timeout_secs=nope invalid, using shared default"
    check "J3: all-hang (invalid override) -> exit 1" "$j3_rc" "1"
else
    skip "J1: no timeout binary"
    skip "J1: no timeout binary"
    skip "J1: no timeout binary"
    skip "J2: no timeout binary"
    skip "J2: no timeout binary"
    skip "J2: no timeout binary"
    skip "J3: no timeout binary"
    skip "J3: no timeout binary"
    skip "J3: no timeout binary"
fi

if command -v timeout > /dev/null 2>&1; then

    STUB_SLOW="$tmp/stub-cfp-slow.sh"
    python3 - "$tmp" <<'PYEOF'
import sys, os
src = os.path.join(sys.argv[1], "stub-cfp-slow.py")
open(src, "w").write("""\
#!/usr/bin/env python3
import sys, time

model = ""
slug = ""
args = sys.argv[1:]
i = 0
while i < len(args):
    if args[i] == "--model" and i+1 < len(args):
        model = args[i+1]; i += 2
    elif args[i] == "--slug" and i+1 < len(args):
        slug = args[i+1]; i += 2
    else:
        i += 1

sys.stdin.read()

if model == "qwen/qwen3-coder-480b-a35b-instruct":
    time.sleep(2)  # slow: finishes AFTER gptoss in parallel mode
    print("# qwen3coder First-Pass Review")
    print("")
    print("## Critical Issues (1 found)")
    print("- [qwen3coder-1]: null dereference in handler [foo.sh:3]")
    print("")
    print("## Important Issues (1 found)")
    print("- [qwen3coder-2]: unused variable x [foo.sh:5]")
    print("")
    print("## Suggestions (1 found)")
    print("- [qwen3coder-3]: rename for clarity [foo.sh:7]")
    sys.exit(0)
elif model == "openai/gpt-oss-120b":
    # instant: finishes BEFORE qwen3coder in parallel mode
    print("# gptoss First-Pass Review")
    print("")
    print("## Critical Issues (0 found)")
    print("")
    print("## Important Issues (1 found)")
    print("- [gptoss-1]: missing error check [bar.sh:2]")
    print("")
    print("## Suggestions (0 found)")
    sys.exit(0)
else:
    print("stub-cfp-slow: unknown model:", model, file=sys.stderr)
    sys.exit(1)
""")
PYEOF
    printf '%s\n' '#!/usr/bin/env bash' > "$STUB_SLOW"
    printf 'exec python3 "%s/stub-cfp-slow.py" "$@"\n' "$tmp" >> "$STUB_SLOW"
    chmod +x "$STUB_SLOW"

    DATA_2='{"panel":[
  {"slug":"qwen3coder","model":"qwen/qwen3-coder-480b-a35b-instruct","provider":"test","tier":"free","effort":"medium"},
  {"slug":"gptoss","model":"openai/gpt-oss-120b","provider":"test","tier":"free","effort":"medium"}
]}'
    printf '%s' "$DATA_2" > "$tmp/critics-2.json"

    k1_case() {
        out_seq="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-2.json" CRITIC_FIRST_PASS="$STUB_SLOW" CRITIC_PARALLEL=0 timeout 60 bash "$PANEL" 2>/dev/null)"
        out_par="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-2.json" CRITIC_FIRST_PASS="$STUB_SLOW" CRITIC_PARALLEL=1 timeout 60 bash "$PANEL" 2>/dev/null)"
        [ -n "$out_seq" ] && [ "$out_seq" = "$out_par" ]
    }
    retry_once k1_case
    check "K1: parallel output identical to sequential (slow critic-0)" "$out_seq" "$out_par"

    qwen_line="$(printf '%s\n' "$out_par" | grep -n '\[qwen3coder-1\]:' | head -1 | cut -d: -f1)"
    gptoss_line="$(printf '%s\n' "$out_par" | grep -n '\[gptoss-' | head -1 | cut -d: -f1)"
    if [ -n "$qwen_line" ] && [ -n "$gptoss_line" ] && [ "$qwen_line" -lt "$gptoss_line" ]; then
        echo "ok - K1: qwen3coder-* before gptoss-* in merged output (registry order)"
    else
        echo "FAIL - K1: registry order not preserved (qwen3coder line=$qwen_line gptoss line=$gptoss_line)"
        fails=$((fails + 1))
    fi

    k2_case() {
        stderr_k2="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" CRITIC_PARALLEL=1 timeout 60 bash "$PANEL" 2>&1 >/dev/null)"
        out_k2="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$STUB" CRITIC_PARALLEL=1 timeout 60 bash "$PANEL" 2>/dev/null)"
        grepq "$stderr_k2" -F 'panel-availability: kimi unavailable' \
            && grepq "$out_k2" -F '(2/3 critics responded)'
    }
    retry_once k2_case
    check "K2: parallel kimi unavailable" "$(printf '%s\n' "$stderr_k2" | grep -cF 'panel-availability: kimi unavailable')" "1"
    check "K2: parallel header 2/3" "$(printf '%s\n' "$out_k2" | grep -cF '(2/3 critics responded)')" "1"

else
    skip "K1: no timeout binary"
    skip "K1: no timeout binary"
    skip "K1: no timeout binary"
    skip "K2: no timeout binary"
    skip "K2: no timeout binary"
fi

CRP_JSON="$tmp/critics-crprofile.json"
printf '%s' '{"panel":[
  {"slug":"qwen3coder","model":"qwen/qwen3-coder-480b-a35b-instruct","provider":"test","tier":"paid","effort":"medium"},
  {"slug":"gptoss","model":"openai/gpt-oss-120b","provider":"test","tier":"free","effort":"medium"}
]}' > "$CRP_JSON"

out_l1="$(printf '%s' "$DIFF"    | CR_PROFILE=paid CRITICS_JSON="$CRP_JSON" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>/dev/null)"
stderr_l1="$(printf '%s' "$DIFF" | CR_PROFILE=paid CRITICS_JSON="$CRP_JSON" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>&1 >/dev/null)"
check_contains "L1: tiers resolved from CR_PROFILE" "$stderr_l1" "tiers=paid (from CR_PROFILE=paid)"
check "L1: paid-only -> 1/1 responded" "$(printf '%s\n' "$out_l1" | grep -cF '(1/1 critics responded)')" "1"
check_contains "L1: free row gptoss reported tier-excluded" "$stderr_l1" \
    "panel-availability: gptoss unavailable (tier=free not in filter(paid)) reason=tier-excluded"
check "L1: gptoss never actually consulted (no ok line)" \
    "$(printf '%s\n' "$stderr_l1" | grep -cF 'panel-availability: gptoss ok')" "0"
check "L1: no anchor fallback (real paid selection, not fallback)" "$(printf '%s\n' "$stderr_l1" | grep -cF 'anchor-only')" "0"

out_l2="$(printf '%s' "$DIFF" | CR_PROFILE="free,paid" CRITICS_JSON="$CRP_JSON" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>/dev/null)"
check "L2: free,paid -> 2/2 responded" "$(printf '%s\n' "$out_l2" | grep -cF '(2/2 critics responded)')" "1"

out_l3="$(printf '%s' "$DIFF" | CRITIC_PANEL_TIERS=free CR_PROFILE="free,paid" CRITICS_JSON="$CRP_JSON" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>/dev/null)"
check "L3: CR_PROFILE wins over CRITIC_PANEL_TIERS=free -> 2/2 (not free-only 1/1)" "$(printf '%s\n' "$out_l3" | grep -cF '(2/2 critics responded)')" "1"

out_l4="$(printf '%s' "$DIFF"    | CR_PROFILE=thorough CRITICS_JSON="$CRP_JSON" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>/dev/null)"
stderr_l4="$(printf '%s' "$DIFF" | CR_PROFILE=thorough CRITICS_JSON="$CRP_JSON" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>&1 >/dev/null)"
check_contains "L4: thorough maps to free,thorough" "$stderr_l4" "tiers=free,thorough (from CR_PROFILE=thorough)"
check "L4: thorough selects only the free row -> 1/1" "$(printf '%s\n' "$out_l4" | grep -cF '(1/1 critics responded)')" "1"
check "L4: no anchor fallback" "$(printf '%s\n' "$stderr_l4" | grep -cF 'anchor-only')" "0"

out_l5="$(printf '%s' "$DIFF"    | CRITIC_PANEL_TIERS=free CRITICS_JSON="$CRP_JSON" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>/dev/null)"
stderr_l5="$(printf '%s' "$DIFF" | CRITIC_PANEL_TIERS=free CRITICS_JSON="$CRP_JSON" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>&1 >/dev/null)"
check "L5: unset CR_PROFILE + CRITIC_PANEL_TIERS=free -> free-only 1/1" "$(printf '%s\n' "$out_l5" | grep -cF '(1/1 critics responded)')" "1"
check "L5: no CR_PROFILE resolution line when unset" "$(printf '%s\n' "$stderr_l5" | grep -cF 'from CR_PROFILE')" "0"

out_l6="$(printf '%s' "$DIFF"    | CR_PROFILE=none CRITIC_PANEL_TIERS=free CRITICS_JSON="$CRP_JSON" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>/dev/null)"
stderr_l6="$(printf '%s' "$DIFF" | CR_PROFILE=none CRITIC_PANEL_TIERS=free CRITICS_JSON="$CRP_JSON" CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>&1 >/dev/null)"
check "L6: none falls through to free panel -> 1/1" "$(printf '%s\n' "$out_l6" | grep -cF '(1/1 critics responded)')" "1"
check "L6: none does NOT resolve via CR_PROFILE path" "$(printf '%s\n' "$stderr_l6" | grep -cF 'from CR_PROFILE')" "0"
check "L6: none does NOT trigger anchor-only fallback" "$(printf '%s\n' "$stderr_l6" | grep -cF 'anchor-only')" "0"

CHK_INVOKE="$tmp/chk-invoke.sh"
cat > "$CHK_INVOKE" <<'EOS'
#!/usr/bin/env bash
m=""
while [ $# -gt 0 ]; do case "$1" in --model) m="$2"; shift 2;; --prompt-file) shift 2;; *) shift;; esac; done
case "$m" in
  *deadmodel*) exit 1;;
  *) printf 'ok\n'; exit 0;;
esac
EOS
chmod +x "$CHK_INVOKE"

CHK_JSON="$tmp/critics-check.json"
printf '%s' '{"panel":[
  {"slug":"okrow","model":"vendor/okmodel","provider":"openai-codex","route_provider":"openai-codex","tier":"free","effort":"medium"},
  {"slug":"deadrow","model":"vendor/deadmodel","provider":"openai-codex","route_provider":"openai-codex","tier":"free","effort":"medium"},
  {"slug":"paidrow","model":"vendor/paidmodel","provider":"openai-codex","route_provider":"openai-codex","tier":"paid","effort":"medium"}
]}' > "$CHK_JSON"

if [ -n "$_TIMEOUT_BIN" ]; then
chk_out="$(CRITICS_JSON="$CHK_JSON" CRITIC_CODEX_DISPATCH="$CHK_INVOKE" "$_TIMEOUT_BIN" 15 bash "$PANEL" --check </dev/null 2>&1)"; chk_rc=$?
check "M1: --check terminates (not 124 timeout)" "$([ "$chk_rc" != "124" ] && echo ok)" "ok"
check_contains "M2: okrow ok" "$chk_out" "row okrow: ok"
check_contains "M3: deadrow dead" "$chk_out" "row deadrow: dead (rc=1)"
check_contains "M4: paidrow skipped (paid)" "$chk_out" "row paidrow: skipped (paid)"
check "M5: dead row -> exit 1" "$chk_rc" "1"

OK_JSON="$tmp/critics-check-ok.json"
printf '%s' '{"panel":[{"slug":"okrow","model":"vendor/okmodel","provider":"openai-codex","route_provider":"openai-codex","tier":"free","effort":"medium"}]}' > "$OK_JSON"
CRITICS_JSON="$OK_JSON" CRITIC_CODEX_DISPATCH="$CHK_INVOKE" "$_TIMEOUT_BIN" 15 bash "$PANEL" --check </dev/null >/dev/null 2>&1
check "M6: all-ok -> exit 0" "$?" "0"

ALLTIER_OUT="$(CRITICS_JSON="$CHK_JSON" CRITIC_CODEX_DISPATCH="$CHK_INVOKE" "$_TIMEOUT_BIN" 15 bash "$PANEL" --check --all-tiers </dev/null 2>&1)"
check_contains "M7: --all-tiers probes paid row" "$ALLTIER_OUT" "row paidrow: ok"
else
    for _m in M1 M2 M3 M4 M5 M6 M7; do skip "$_m: no timeout binary"; done
fi

HC_TRIP="$tmp/hc-tripwire"; HC_BIN="$tmp/hc-invoke.sh"
printf '#!/usr/bin/env bash\ntouch "%s"\nexit 0\n' "$HC_TRIP" > "$HC_BIN"; chmod +x "$HC_BIN"
HC_JSON="$tmp/critics-check-nolauncher.json"
printf '%s' '{"panel":[
  {"slug":"openrow","model":"vendor/openmodel","provider":"openrouter","route_provider":"openrouter","tier":"free","effort":"medium"},
  {"slug":"bareow","model":"vendor/baremodel","provider":"test","tier":"free","effort":"medium"}
]}' > "$HC_JSON"
rm -f "$HC_TRIP"
hc_out="$(CRITICS_JSON="$HC_JSON" CRITIC_INVOKE="$HC_BIN" CRITIC_CODEX_DISPATCH="$HC_BIN" bash "$PANEL" --check </dev/null 2>&1)"; hc_rc=$?
check "H7: --check never runs the hermes seam for a row with no launcher" "$([ -e "$HC_TRIP" ] && echo ran || echo clean)" "clean"
check_contains "H7: a row with an unknown provider is dead" "$hc_out" "row openrow: dead (no launcher for provider 'openrouter')"
check_contains "H7: a row whose descriptive provider has no launcher is dead" "$hc_out" "row bareow: dead (no launcher for provider 'test')"
check "H7: a dead row fails --check" "$hc_rc" "1"
check "H7: no hermes seam is left in the panel script" "$(grep -c -i 'hermes' "$PANEL" | tr -d ' ')" "0"
printf "#!/usr/bin/env bash\ncat >/dev/null\nexit \"\${H8_RC:-0}\"\n" > "$tmp/h8-cfp.sh"; chmod +x "$tmp/h8-cfp.sh"
printf '%s' '{"panel":[{"slug":"clrow","model":"claude-x","provider":"claude-subscription","tier":"free","effort":"medium"},{"slug":"apprw","model":"app","provider":"github-app","tier":"free"}]}' > "$tmp/h8.json"
h8() { H8_RC="$1" CRITICS_JSON="$tmp/h8.json" CRITIC_FIRST_PASS="$tmp/h8-cfp.sh" bash "$PANEL" --check </dev/null 2>&1; }
h8_out="$(h8 0)"; h8_rc=$?
check_contains "H8: a claude row is probed through the first pass" "$h8_out" "row clrow: ok"
check_contains "H8: the GitHub app row is skipped" "$h8_out" "row apprw: skipped (GitHub app"
check "H8: exit 0" "$h8_rc" "0"
check_contains "H8: a launcher that declines is skipped" "$(h8 5)" "row clrow: skipped (its launcher declined"
check_contains "H8: a failing launcher is dead" "$(h8 1)" "row clrow: dead (rc=1)"
check_contains "H8: a completed review with every citation dropped is alive" "$(h8 4)" "row clrow: ok"
printf '%s' '{"panel":[{"slug":"clrow","model":"claude-x","provider":"claude-subscription","route_provider":"claude-subscription","effort":"medium"}]}' > "$tmp/h12.json"
h12_out="$(H8_RC=0 CRITICS_JSON="$tmp/h12.json" CRITIC_FIRST_PASS="$tmp/h8-cfp.sh" bash "$PANEL" --check </dev/null 2>&1)"; h12_rc=$?
check_contains "H12: a row with no tier keeps its provider" "$h12_out" "row clrow: ok"
check "H12: and passes --check" "$h12_rc" "0"
printf '%s' '{"panel":[{"slug":"paidgone","model":"vendor/x","provider":"openrouter","tier":"paid"}]}' > "$tmp/h10.json"
h10_out="$(CRITICS_JSON="$tmp/h10.json" bash "$PANEL" --check </dev/null 2>&1)"; h10_rc=$?
check_contains "H10: a paid row with no launcher is dead without --all-tiers" "$h10_out" "row paidgone: dead (no launcher"
check "H10: and fails --check" "$h10_rc" "1"
printf '%s' '{"panel":[{"slug":"openrow","model":"vendor/openmodel","provider":"openrouter","route_provider":"openrouter","tier":"free","effort":"medium"}]}' > "$tmp/h9.json"
h9_out="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/h9.json" bash "$PANEL" 2>/dev/null)"; h9_rc=$?
check_contains "H9: a panel with no usable critic says so" "$h9_out" "REVIEW NOT PERFORMED"
check "H9: and never counts as a pass" "$h9_rc" "1"

CRITICS_JSON="$CHK_JSON" bash "$PANEL" --bogus </dev/null >/dev/null 2>&1
check "M8: unknown flag -> exit 2" "$?" "2"

if command -v timeout > /dev/null 2>&1; then
    CAP_P="$tmp/persp-argv-par"; PSTUB_P="$tmp/pstub-par.sh"
    cat > "$PSTUB_P" <<EOS
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$CAP_P"
echo "# s First-Pass Review"; echo ""; echo "## Critical Issues (0 found)"; echo ""; echo "## Important Issues (0 found)"; echo ""; echo "## Suggestions (0 found)"
EOS
    chmod +x "$PSTUB_P"
    PJSON="$tmp/critics-persp.json"
    printf '%s' '{"panel":[{"slug":"skept","model":"vendor/m","provider":"test","tier":"free","effort":"medium","perspective":"perspectives/skeptic.md"}]}' > "$PJSON"
    printf '%s' "$DIFF" | CRITICS_JSON="$PJSON" CRITIC_FIRST_PASS="$PSTUB_P" CRITIC_PARALLEL=1 timeout 20 bash "$PANEL" >/dev/null 2>&1
    check_contains "P4: parallel path threads --perspective-file" "$(cat "$CAP_P" 2>/dev/null)" "--perspective-file"
else
    skip "P4: no timeout binary"
fi
CAPTURE_STUB="$tmp/capture-cfp.sh"
CAPTURE_FILE="$tmp/capture-args.txt"
cat > "$CAPTURE_STUB" <<EOS
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$CAPTURE_FILE"
cat >/dev/null
printf '%s\n' '## Critical Issues (1 found)'
printf '%s\n' '- [x-1]: y [foo.sh:2]'
printf '%s\n' '## Important Issues (0 found)'
printf '%s\n' '## Suggestions (0 found)'
EOS
chmod +x "$CAPTURE_STUB"

PERSPECTIVE_JSON="$tmp/critics-perspective.json"
printf '%s' '{"panel":[{"slug":"skeptic","model":"fake/perspective","provider":"test","tier":"free","effort":"medium","perspective":"perspectives/skeptic.md"}]}' > "$PERSPECTIVE_JSON"
PLAIN_JSON="$tmp/critics-plain.json"
printf '%s' '{"panel":[{"slug":"plain","model":"fake/plain","provider":"test","tier":"free","effort":"medium"}]}' > "$PLAIN_JSON"

: > "$CAPTURE_FILE"
out_p1="$(printf '%s' "$DIFF" | CRITICS_JSON="$PERSPECTIVE_JSON" CRITIC_FIRST_PASS="$CAPTURE_STUB" bash "$PANEL" 2>/dev/null)"
check "P1: perspective flag passed to first-pass" "$(grep -c -- '--perspective-file' "$CAPTURE_FILE")" "1"
check "P1: perspective path passed to first-pass" "$(grep -c 'perspectives/skeptic.md' "$CAPTURE_FILE")" "1"
check "P3: merged stdout keeps pr-check bullet contract" "$(grepq "$out_p1" -E '^- \[[a-z0-9]+-[0-9]+\]: .*\[[^]]+:[0-9]+\]$' && echo yes || echo no)" "yes"

: > "$CAPTURE_FILE"
printf '%s' "$DIFF" | CRITICS_JSON="$PLAIN_JSON" CRITIC_FIRST_PASS="$CAPTURE_STUB" bash "$PANEL" >/dev/null 2>&1
check "P2: row without perspective omits flag" "$(grep -c -- '--perspective-file' "$CAPTURE_FILE")" "0"

PROV_JSON="$tmp/critics-provider.json"
printf '%s' '{"panel":[{"slug":"routed","model":"fake/newid:free","provider":"openrouter","route_provider":"openrouter","tier":"free","effort":"medium"}]}' > "$PROV_JSON"
: > "$CAPTURE_FILE"
printf '%s' "$DIFF" | CRITICS_JSON="$PROV_JSON" CRITIC_FIRST_PASS="$CAPTURE_STUB" bash "$PANEL" >/dev/null 2>&1
check "PV1: --provider openrouter passed to first-pass" "$(grep -c -- '--provider openrouter' "$CAPTURE_FILE")" "1"
PROVMETA_JSON="$tmp/critics-provider-meta.json"
printf '%s' '{"panel":[{"slug":"meta","model":"fake/meta","provider":"openrouter","tier":"free","effort":"medium"}]}' > "$PROVMETA_JSON"
: > "$CAPTURE_FILE"
printf '%s' "$DIFF" | CRITICS_JSON="$PROVMETA_JSON" CRITIC_FIRST_PASS="$CAPTURE_STUB" bash "$PANEL" >/dev/null 2>&1
check "PV2: provider metadata alone does NOT thread --provider <name>" "$(grep -c -- '--provider openrouter' "$CAPTURE_FILE")" "0"
: > "$CAPTURE_FILE"
printf '%s' "$DIFF" | CRITICS_JSON="$tmp/does-not-exist.json" CRITIC_FIRST_PASS="$CAPTURE_STUB" bash "$PANEL" >/dev/null 2>&1
check "PV3: anchor-only fallback threads --provider ANCHOR_PROVIDER" "$(grep -c -- "--provider $ANCHOR_PROVIDER" "$CAPTURE_FILE")" "1"

mkdir -p "$tmp/panelcopy" "$tmp/lib" "$tmp/handover"
cp "$HERE/../lib/prim.sh" "$tmp/lib/prim.sh"
cp "$HERE/../lib/critics-config.sh" "$tmp/lib/critics-config.sh"
cp "$PANEL" "$tmp/panelcopy/critic-panel.sh"
printf '%s' '{"panel":[{"slug":"repodefault","model":"fake/repo","provider":"test","tier":"free","effort":"medium"}]}' > "$tmp/handover/critics.json"
printf '%s' '{"panel":[{"slug":"localoverlay","model":"fake/local","provider":"test","tier":"free","effort":"medium"}]}' > "$tmp/panelcopy/critics.local.json"
mkdir -p "$HOME/.claude/himmel"
printf '%s' '{"panel":[{"slug":"stationdecoy","model":"fake/station","provider":"test","tier":"free","effort":"medium"}]}' > "$HOME/.claude/himmel/critics.local.json" || { echo "FAIL - O0: could not write station overlay"; exit 1; }
stderr_l="$(printf '%s' "$DIFF" | CRITIC_FIRST_PASS="$CAPTURE_STUB" bash "$tmp/panelcopy/critic-panel.sh" 2>&1 >/dev/null)"
check "O0: panel completed with the station file present" "$?" "0"
check "O0: a station critics.local.json outside the suite's cache dir is not read" "$(printf '%s\n' "$stderr_l" | grep -cF 'panel-availability: stationdecoy')" "0"
check "O0: the panel ran and read the suite's own overlay with the station file present" "$(printf '%s\n' "$stderr_l" | grep -cF 'panel-availability: localoverlay')" "1"
rm -f "$HOME/.claude/himmel/critics.local.json"
stderr_l="$(printf '%s' "$DIFF" | CRITIC_FIRST_PASS="$CAPTURE_STUB" bash "$tmp/panelcopy/critic-panel.sh" 2>&1 >/dev/null)"
check "O1: local overlay used when present" "$(printf '%s\n' "$stderr_l" | grep -cF 'panel-availability: localoverlay')" "1"
check "O1: base row also merged in" "$(printf '%s\n' "$stderr_l" | grep -cF 'panel-availability: repodefault')" "1"
check "O1: overlay merge announced on stderr" "$(printf '%s\n' "$stderr_l" | grep -cF 'critics.local.json')" "1"
rm -f "$tmp/panelcopy/critics.local.json"
stderr_l3="$(printf '%s' "$DIFF" | CRITIC_FIRST_PASS="$CAPTURE_STUB" bash "$tmp/panelcopy/critic-panel.sh" 2>&1 >/dev/null)"
check "O3: no overlay -> repo registry" "$(printf '%s\n' "$stderr_l3" | grep -cF 'panel-availability: repodefault')" "1"

beacon_out="$(printf '%s' "$DIFF" | CRITIC_FIRST_PASS="$CAPTURE_STUB" bash "$tmp/panelcopy/critic-panel.sh" 2>&1 >/dev/null)"
check_contains "W1: beacon is emitted" "$beacon_out" "critic-panel.sh: START pid="
check "W1: beacon is the FIRST stderr line" "$(printf '%s
' "$beacon_out" | head -1 | grep -c 'critic-panel.sh: START pid=')" "1"

bad_reg_out="$(printf '%s' "$DIFF" | CRITICS_JSON=/nonexistent/nope.json CRITIC_FIRST_PASS="$CAPTURE_STUB" bash "$tmp/panelcopy/critic-panel.sh" 2>&1 >/dev/null)"
check_contains "W2: beacon precedes even a registry failure" "$bad_reg_out" "critic-panel.sh: START pid="

SLOW_STUB="$tmp/slow-cfp.sh"
cat > "$SLOW_STUB" <<'SLOW'
#!/usr/bin/env bash
sleep 2
echo "## Critical Issues (0 found)"
echo "## Important Issues (0 found)"
echo "## Suggestions (0 found)"
SLOW
chmod +x "$SLOW_STUB"
printf '%s' '{"panel":[{"slug":"dl1","model":"fake/one","provider":"test","tier":"free","effort":"medium"},{"slug":"dl2","model":"fake/two","provider":"test","tier":"free","effort":"medium"}]}' > "$tmp/dl-critics.json"
dl_out="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/dl-critics.json" CRITIC_PANEL_TOTAL_TIMEOUT_SECS=1 CRITIC_FIRST_PASS="$SLOW_STUB" bash "$tmp/panelcopy/critic-panel.sh" 2>&1 >/dev/null)"
check_contains "W3: total deadline announces itself" "$dl_out" "TOTAL panel deadline"
check_contains "W3: skipped member is reported unavailable, not silently dropped" "$dl_out" "reason=panel-deadline"
check_contains "W3: it is the SECOND member that was skipped" "$dl_out" "panel-availability: dl2 unavailable (panel-deadline)"

off_out="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/dl-critics.json" CRITIC_PANEL_TOTAL_TIMEOUT_SECS=0 CRITIC_FIRST_PASS="$SLOW_STUB" bash "$tmp/panelcopy/critic-panel.sh" 2>&1 >/dev/null)"
check "W4: 0 disables the cap (no deadline line) under the SAME load that tripped W3" "$(printf '%s
' "$off_out" | grep -c 'TOTAL panel deadline')" "0"
check_contains "W4: first member still ran" "$off_out" "panel-availability: dl1"
check_contains "W4: second member ran too (not skipped)" "$off_out" "panel-availability: dl2"
check "W4: no member was reported panel-deadline" "$(printf '%s
' "$off_out" | grep -c 'reason=panel-deadline')" "0"

inv_out="$(printf '%s' "$DIFF" | CRITIC_PANEL_TOTAL_TIMEOUT_SECS=abc CRITIC_FIRST_PASS="$CAPTURE_STUB" bash "$tmp/panelcopy/critic-panel.sh" 2>&1 >/dev/null)"
check_contains "W5: invalid total timeout warns and uses the default" "$inv_out" "CRITIC_PANEL_TOTAL_TIMEOUT_SECS=abc invalid, using 900"

_lz_backdated=$(( $(date +%s) - 5000 ))
lz_out="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/dl-critics.json" CRITIC_PANEL_TOTAL_TIMEOUT_SECS=08 CRITIC_PANEL_STARTED_AT="$_lz_backdated" CRITIC_FIRST_PASS="$SLOW_STUB" bash "$tmp/panelcopy/critic-panel.sh" 2>&1 >/dev/null)"
check_contains "W5b: a leading-zero total timeout is honoured, not silently disabled" "$lz_out" "reason=panel-deadline"
if grepq "$lz_out" 'value too great for base'; then
    fails=$((fails+1)); echo "  FAIL: W5b: no octal arithmetic error leaked to stderr"
else
    echo "  ok: W5b: no octal arithmetic error leaked to stderr"
fi

_backdated=$(( $(date +%s) - 5000 ))
par_out="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/dl-critics.json" CRITIC_PARALLEL=1 CRITIC_PANEL_TOTAL_TIMEOUT_SECS=1     CRITIC_PANEL_STARTED_AT="$_backdated"     CRITIC_FIRST_PASS="$SLOW_STUB" bash "$tmp/panelcopy/critic-panel.sh" 2>&1 >/dev/null)"
check_contains "W6: parallel path announces the deadline" "$par_out" "TOTAL panel deadline"
check_contains "W6: parallel path reports the un-launched member unavailable" "$par_out" "reason=panel-deadline"
check "W6: both members reported, none launched" "$(printf '%s
' "$par_out" | grep -c 'reason=panel-deadline')" "2"
seq_out="$(printf '%s' "$DIFF" | CRITICS_JSON="$tmp/dl-critics.json" CRITIC_PANEL_TOTAL_TIMEOUT_SECS=1     CRITIC_PANEL_STARTED_AT="$_backdated"     CRITIC_FIRST_PASS="$SLOW_STUB" bash "$tmp/panelcopy/critic-panel.sh" 2>&1 >/dev/null)"
check "W6: sequential path agrees (both reported, none run)" "$(printf '%s
' "$seq_out" | grep -c 'reason=panel-deadline')" "2"

mkdir -p "$tmp/bin"
cat > "$tmp/bin/timeout" <<'FAKETO'
#!/usr/bin/env bash
# invoked as: timeout -k <grace> <secs> <cmd...>
_left=NA
if [ -n "${CRITIC_PANEL_STARTED_AT:-}" ] && [ "${CRITIC_PANEL_TOTAL_TIMEOUT_SECS:-0}" -gt 0 ] 2>/dev/null; then
    _left=$(( CRITIC_PANEL_TOTAL_TIMEOUT_SECS - ( $(date +%s) - CRITIC_PANEL_STARTED_AT ) ))
fi
printf 'k=%s secs=%s left=%s\n' "$2" "$3" "$_left" >> "$TO_LOG"
shift 3
exec "$@"
FAKETO
chmod +x "$tmp/bin/timeout"

_to_field() {
    awk -v k="$2" 'NR==1{for(i=1;i<=NF;i++) if(index($i, k "=")==1){sub("^" k "=","",$i); print $i; exit}}' "$1"
}

_to_noclamp="$tmp/to-noclamp.log"
: > "$_to_noclamp"
PATH="$tmp/bin:$PATH" TO_LOG="$_to_noclamp" bash -c 'printf "%s" "$1" | CRITICS_JSON="$2" CRITIC_TIMEOUT_SECS=240 CRITIC_PANEL_TOTAL_TIMEOUT_SECS=900 CRITIC_FIRST_PASS="$3" bash "$4" >/dev/null 2>&1' _ "$DIFF" "$tmp/dl-critics.json" "$CAPTURE_STUB" "$tmp/panelcopy/critic-panel.sh"
check "W7a: runner passes the named grace, not a drifting literal" "$(_to_field "$_to_noclamp" k)" "5"
check "W7a: an unspent budget leaves the nominal timeout untouched" "$(_to_field "$_to_noclamp" secs)" "240"

_to_clamped="$tmp/to-clamped.log"
: > "$_to_clamped"
_bd60=$(( $(date +%s) - 840 ))
PATH="$tmp/bin:$PATH" TO_LOG="$_to_clamped" bash -c 'printf "%s" "$1" | CRITICS_JSON="$2" CRITIC_TIMEOUT_SECS=240 CRITIC_PANEL_TOTAL_TIMEOUT_SECS=900 CRITIC_PANEL_STARTED_AT="$5" CRITIC_FIRST_PASS="$3" bash "$4" >/dev/null 2>&1' _ "$DIFF" "$tmp/dl-critics.json" "$CAPTURE_STUB" "$tmp/panelcopy/critic-panel.sh" "$_bd60"
_secs="$(_to_field "$_to_clamped" secs)"
_left="$(_to_field "$_to_clamped" left)"
_reserved=""
case "$_secs$_left" in
    ''|*[!0-9]*) ;;
    *) _reserved=$(( _left - _secs )) ;;
esac
check "W7b: the clamp actually bound (nominal 240 was reduced)" \
    "$( [ -n "$_secs" ] && [ "$_secs" -lt 240 ] 2>/dev/null && echo bound || echo "unbound(secs=$_secs)" )" "bound"
if [ -n "$_reserved" ] && [ "$_reserved" -ge 4 ] && [ "$_reserved" -le 6 ]; then
    check "W7b: clamp reserves the grace (left=${_left} secs=${_secs}, reserved ${_reserved}s)" "reserved" "reserved"
else
    check "W7b: clamp reserves the grace (0 = the unfixed value; left=${_left} secs=${_secs})" \
        "reserved=${_reserved:-<unparsed>}" "4..6"
fi

_to_floor="$tmp/to-floor.log"
: > "$_to_floor"
_bd_tight=$(( $(date +%s) - 896 ))
PATH="$tmp/bin:$PATH" TO_LOG="$_to_floor" bash -c 'printf "%s" "$1" | CRITICS_JSON="$2" CRITIC_TIMEOUT_SECS=240 CRITIC_PANEL_TOTAL_TIMEOUT_SECS=900 CRITIC_PANEL_STARTED_AT="$5" CRITIC_FIRST_PASS="$3" bash "$4" >/dev/null 2>&1' _ "$DIFF" "$tmp/dl-critics.json" "$CAPTURE_STUB" "$tmp/panelcopy/critic-panel.sh" "$_bd_tight"
check "W7c: the clamp never emits a 0 or negative timeout" \
    "$(cat "$tmp"/to-*.log 2>/dev/null | awk '{for(i=1;i<=NF;i++) if(index($i,"secs=")==1){v=$i; sub(/^secs=/,"",v); if(v+0 < 1) n++}} END{print n+0}')" "0"

P1065_ROOT="$tmp/p1065-root"; mkdir -p "$P1065_ROOT/scripts/cr" "$P1065_ROOT/scripts/lib"
cp "$PANEL" "$P1065_ROOT/scripts/cr/critic-panel.sh"
cp "$HERE/../lib/load-dotenv.sh" "$P1065_ROOT/scripts/lib/load-dotenv.sh"
cp "$HERE/../lib/prim.sh" "$P1065_ROOT/scripts/lib/prim.sh"
printf 'CLIPROXY_API_KEY=cpx-himmel-root\n' > "$P1065_ROOT/.env"
P1065_CWX="$tmp/p1065-cwd"; mkdir -p "$P1065_CWX"; git init -q "$P1065_CWX"
git -C "$P1065_CWX" config user.name test
git -C "$P1065_CWX" config user.email t@e.invalid
printf 'x\n' > "$P1065_CWX/README"; git -C "$P1065_CWX" add README; git -C "$P1065_CWX" commit -q -m init
printf 'CLIPROXY_API_KEY=DECOY-cwd-value\n' > "$P1065_CWX/.env"
P1065_JSON="$tmp/p1065-reg.json"
printf '%s' '{"panel":[{"slug":"codex","model":"gpt-5.5","provider":"openai-codex","tier":"paid","effort":"medium"}]}' > "$P1065_JSON"
P1065_KEY="$tmp/p1065-key"
P1065_STUB="$tmp/p1065-cfp.sh"
cat > "$P1065_STUB" <<EOS
#!/usr/bin/env bash
printf '%s' "\${CLIPROXY_API_KEY:-}" > "$P1065_KEY"
echo "# codex First-Pass Review"
echo ""
echo "## Critical Issues (0 found)"
echo ""
echo "## Important Issues (0 found)"
echo ""
echo "## Suggestions (0 found)"
EOS
chmod +x "$P1065_STUB"
: > "$P1065_KEY"
( cd "$P1065_CWX" && unset CLIPROXY_API_KEY \
    && printf '%s' "$DIFF" | CR_PROFILE=paid CRITICS_JSON="$P1065_JSON" CRITIC_FIRST_PASS="$P1065_STUB" \
       bash "$P1065_ROOT/scripts/cr/critic-panel.sh" >/dev/null 2>&1 )
check "the panel no longer loads a codex proxy credential from any .env" "$(cat "$P1065_KEY" 2>/dev/null)" ""
: > "$P1065_KEY"
( cd "$P1065_CWX" && export CLIPROXY_API_KEY=process-key \
    && printf '%s' "$DIFF" | CR_PROFILE=paid CRITICS_JSON="$P1065_JSON" CRITIC_FIRST_PASS="$P1065_STUB" \
       bash "$P1065_ROOT/scripts/cr/critic-panel.sh" >/dev/null 2>&1 )
check "worktree fail-open: live process CLIPROXY_API_KEY wins over the .env value" "$(cat "$P1065_KEY" 2>/dev/null)" "process-key"

P1065_ZJSON="$tmp/p1065-zero-reg.json"
printf '%s' '{"panel":[{"slug":"codex","model":"gpt-5.5","provider":"openai-codex","tier":"paid","effort":"medium"}]}' > "$P1065_ZJSON"
P1065_FAIL_STUB="$tmp/p1065-fail.sh"
cat > "$P1065_FAIL_STUB" <<'EOS'
#!/usr/bin/env bash
echo "stub: critic unreachable" >&2
exit 1
EOS
chmod +x "$P1065_FAIL_STUB"
P1065_ZRC=0
P1065_ZOUT="$(printf '%s' "$DIFF" | CR_PROFILE=paid CRITICS_JSON="$P1065_ZJSON" CRITIC_FIRST_PASS="$P1065_FAIL_STUB" bash "$PANEL" 2>/dev/null)" || P1065_ZRC=$?
check "worktree fail-open: zero responders -> non-zero exit (regression)" "$([ "$P1065_ZRC" -ne 0 ] && echo nonzero || echo zero)" "nonzero"
check "worktree fail-open: zero responders -> NO '## Critical Issues' section" "$(printf '%s\n' "$P1065_ZOUT" | grep -cF '## Critical Issues')" "0"
check "worktree fail-open: zero responders -> NO '## Important Issues' section" "$(printf '%s\n' "$P1065_ZOUT" | grep -cF '## Important Issues')" "0"
check "worktree fail-open: zero responders -> NO '## Suggestions' section" "$(printf '%s\n' "$P1065_ZOUT" | grep -cF '## Suggestions')" "0"
check_contains "worktree fail-open: zero responders -> unmistakable REVIEW NOT PERFORMED block" "$P1065_ZOUT" "REVIEW NOT PERFORMED"
check_contains "worktree fail-open: zero responders -> names the unavailable critic" "$P1065_ZOUT" "- codex: unavailable"
check_contains "worktree fail-open: zero responders -> header reports 0/1" "$P1065_ZOUT" "(0/1 critics responded)"

P2052_JSON="$tmp/p2052-batch.json"
printf '%s' '{"panel":[{"slug":"batchy","model":"fake/reviewer","provider":"test","tier":"free","effort":"medium"},{"slug":"batchy2","model":"fake/reviewer2","provider":"test","tier":"free","effort":"medium"}]}' > "$P2052_JSON"
P2052_STUB_PY="$tmp/p2052.py"
cat > "$P2052_STUB_PY" <<'PYEOF'
print("## Critical Issues (1 found)")
print("- [CRITIC-1]: missing null guard [foo.sh:2]")
print("## Important Issues (1 found)")
print("- [CRITIC-2]: unbounded retry [foo.sh:3]")
print("## Suggestions (0 found)")
PYEOF
P2052_PY="$tmp/p2052-py.sh"
cat > "$P2052_PY" <<PYEOF
#!/usr/bin/env bash
exec python3 "$P2052_STUB_PY"
PYEOF
chmod +x "$P2052_PY"
P2052_LEDGER="$tmp/p2052-ledger.jsonl"; : > "$P2052_LEDGER"
printf '%s' "$DIFF" | HERMES_PY="$P2052_PY" CR_LEDGER="$P2052_LEDGER" \
    CRITIC_LEDGER_APPEND="$HERE/ledger-append.sh" CRITICS_JSON="$P2052_JSON" \
    CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" bash "$PANEL" >/dev/null 2>&1 || true

check "batch ledger path: multi-critic batch path writes EVERY finding row to the ledger" \
    "$(grep -c '"kind":"finding"' "$P2052_LEDGER" 2>/dev/null || echo 0)" "4"
check "batch ledger path: batch rows keep per-finding severity (crit + imp, not one blanket value)" \
    "$(node -e 'const fs=require("fs");const rs=fs.readFileSync(process.argv[1],"utf8").trim().split("\n").filter(Boolean).map(JSON.parse).filter(r=>r.kind==="finding");console.log(rs.map(r=>r.severity).sort().join(","))' "$P2052_LEDGER" 2>/dev/null)" \
    "crit,crit,imp,imp"
check "batch ledger path: batch rows carry the citation file+line through the \\034 split" \
    "$(node -e 'const fs=require("fs");const rs=fs.readFileSync(process.argv[1],"utf8").trim().split("\n").filter(Boolean).map(JSON.parse).filter(r=>r.kind==="finding"&&r.severity==="crit");console.log(rs[0]&&(rs[0].file+":"+rs[0].line))' "$P2052_LEDGER" 2>/dev/null)" \
    "foo.sh:2"
check "batch ledger path: EVERY critic's spool reaches the ledger, not just the first" \
    "$(node -e 'const fs=require("fs");const rs=fs.readFileSync(process.argv[1],"utf8").trim().split("\n").filter(Boolean).map(JSON.parse).filter(r=>r.kind==="finding");console.log([...new Set(rs.map(r=>r.model))].sort().join(","))' "$P2052_LEDGER" 2>/dev/null)" \
    "batchy,batchy2"

M3492_BIN="$tmp/m3492-bin"; mkdir -p "$M3492_BIN"
M3492_REAL="$(command -v mktemp)"
cat > "$M3492_BIN/mktemp" <<STUBEOF
#!/usr/bin/env bash
case "\$*" in *prim.*) exit 1 ;; esac
exec "$M3492_REAL" "\$@"
STUBEOF
chmod +x "$M3492_BIN/mktemp"
m3492_err="$(printf '%s' "$DIFF" | PATH="$M3492_BIN:$PATH" CRITICS_JSON="$tmp/critics-all.json" \
    CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>&1 >/dev/null)"
m3492_rc=$?
check "failed spool mktemp exits 2" "$m3492_rc" "2"
check_contains "failed spool mktemp names the failure" "$m3492_err" "critic-panel: mktemp failed"

M5830_BIN="$tmp/m5830-bin"; mkdir -p "$M5830_BIN"
cat > "$M5830_BIN/mktemp" <<STUBEOF
#!/usr/bin/env bash
case "\$*" in *critic-panel.XXXXXX*) exit 1 ;; esac
exec "$M3492_REAL" "\$@"
STUBEOF
chmod +x "$M5830_BIN/mktemp"
m5830_err="$(printf '%s' "$DIFF" | PATH="$M5830_BIN:$PATH" CRITICS_JSON="$tmp/critics-all.json" \
    CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>&1 >/dev/null)"
m5830_rc=$?
check "failed diff temp mktemp exits 2" "$m5830_rc" "2"
check_contains "failed diff temp mktemp names the failure" "$m5830_err" "critic-panel: mktemp failed"

check_contains "header documents the temp-file exit 2" "$(sed -n 1,20p "$PANEL")" "mktemp temp-file failure"
check_contains "usage() documents the temp-file exit 2" "$(bash "$PANEL" --bogus-flag 2>&1 >/dev/null)" "mktemp temp-file failure"

m5866_stub() {
    local glob="$2" bin="$tmp/m5866-$1-bin"
    mkdir -p "$bin"
    cat > "$bin/mktemp" <<STUBEOF
#!/usr/bin/env bash
case "\$*" in $glob) exit 1 ;; esac
exec "$M3492_REAL" "\$@"
STUBEOF
    chmod +x "$bin/mktemp"
    printf '%s' "$bin"
}
m5866_assert() {
    local label="$1" rc="$2" err="$3"
    check "failed $label mktemp exits 2" "$rc" "2"
    check_contains "failed $label mktemp names the failure" "$err" "critic-panel: mktemp failed"
}

m5866_bin="$(m5866_stub check '*critic-panel-check.*')"
m5866_err="$(PATH="$m5866_bin:$PATH" CRITICS_JSON="$tmp/critics-check.json" CRITIC_CODEX_DISPATCH="$tmp/chk-invoke.sh" \
    bash "$PANEL" --check </dev/null 2>&1 >/dev/null)"
m5866_assert "check prompt" "$?" "$m5866_err"

m5866_bin="$(m5866_stub seq '*critic-panel-seq.*')"
m5866_err="$(printf '%s' "$DIFF" | PATH="$m5866_bin:$PATH" CRITICS_JSON="$tmp/critics-all.json" \
    CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>&1 >/dev/null)"
m5866_assert "sequential out" "$?" "$m5866_err"

m5866_bin="$(m5866_stub seqerr '*critic-panel-seq-err.*')"
m5866_err="$(printf '%s' "$DIFF" | PATH="$m5866_bin:$PATH" CRITICS_JSON="$tmp/critics-all.json" \
    CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>&1 >/dev/null)"
m5866_assert "sequential err" "$?" "$m5866_err"

m5866_bin="$tmp/m5866-par-bin"; mkdir -p "$m5866_bin"
rm -f "$tmp/m5866-par-count"
cat > "$m5866_bin/mktemp" <<STUBEOF
#!/usr/bin/env bash
case "\$*" in *prim.*)
    printf x >> "$tmp/m5866-par-count"
    [ "\$(wc -c < "$tmp/m5866-par-count")" -ge 2 ] && exit 1 ;;
esac
exec "$M3492_REAL" "\$@"
STUBEOF
chmod +x "$m5866_bin/mktemp"
m5866_err="$(printf '%s' "$DIFF" | PATH="$m5866_bin:$PATH" CRITICS_JSON="$tmp/critics-all.json" \
    CRITIC_FIRST_PASS="$STUB" CRITIC_PARALLEL=1 bash "$PANEL" 2>&1 >/dev/null)"
m5866_assert "parallel outdir" "$?" "$m5866_err"

printf '0' > "$FBD_COUNT"
m5866_bin="$(m5866_stub fb '*critic-panel-fb.*')"
m5866_err="$(PATH="$m5866_bin:$PATH" HERMES_PY="$FBD_STUB" CRITICS_JSON="$FBD_JSON" \
    CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" bash "$PANEL" <<< "$DIFF" 2>&1 >/dev/null)"
m5866_assert "fallback out" "$?" "$m5866_err"

printf '0' > "$FBD_COUNT"
m5866_bin="$(m5866_stub fberr '*critic-panel-fb-err.*')"
m5866_err="$(PATH="$m5866_bin:$PATH" HERMES_PY="$FBD_STUB" CRITICS_JSON="$FBD_JSON" \
    CRITIC_FIRST_PASS="$HERE/testdata/cfp-codex-adapter.sh" bash "$PANEL" <<< "$DIFF" 2>&1 >/dev/null)"
m5866_assert "fallback err" "$?" "$m5866_err"

m5866_bin="$(m5866_stub none '*no-such-template*')"
m5866_err="$(printf '%s' "$DIFF" | PATH="$m5866_bin:$PATH" CRITICS_JSON="$tmp/critics-all.json" \
    CRITIC_FIRST_PASS="$STUB" bash "$PANEL" 2>&1 >/dev/null)"
check "pass-through mktemp leaves the panel running (rc 0)" "$?" "0"

H1505_JSON="$tmp/critics-1505.json"
printf '%s' '{"panel":[{"slug":"a/b","model":"fake/one","provider":"test","tier":"free","effort":"medium"},{"slug":"a_b","model":"fake/two","provider":"test","tier":"free","effort":"medium"}]}' > "$H1505_JSON"
H1505_APPEND="$tmp/append-drain-stdin.sh"
H1505_CALLS="$tmp/h1505-calls"; : > "$H1505_CALLS"
cat > "$H1505_APPEND" <<EOSTUB
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' "\$1" >> "$H1505_CALLS"
EOSTUB
CRITIC_LEDGER_APPEND="$H1505_APPEND" CRITICS_JSON="$H1505_JSON" CRITIC_FIRST_PASS="$STUB" \
    bash "$PANEL" <<< "$DIFF" > /dev/null 2>&1
check "stdin-draining ledger helper is called once per spooled avail row" \
    "$(grep -c '^avail$' "$H1505_CALLS" || true)" "2"

CTX_STUB="$tmp/stub-ctx.sh"
CTX_SEEN="$tmp/ctx-seen.txt"
cat > "$CTX_STUB" <<EOF
#!/usr/bin/env bash
args=("\$@")
slug=""; ctx="none"
while [ \$# -gt 0 ]; do
    case "\$1" in
        --slug) slug="\$2"; shift 2 ;;
        --context-file) ctx="\$2"; shift 2 ;;
        *) shift ;;
    esac
done
printf '%s %s\n' "\$slug" "\$ctx" >> "$CTX_SEEN"
exec python3 "$STUB_PY" "\${args[@]}"
EOF
chmod +x "$CTX_STUB"
printf '%s\n' '{"range": ["lib/util.sh", 1, 3]}' '' 'text' > "$tmp/ctx.txt"
for par in 0 1; do
    : > "$CTX_SEEN"
    ( cd "$tmp" && printf '%s' "$DIFF" | CRITIC_PARALLEL="$par" CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$CTX_STUB" bash "$PANEL" --context-file ctx.txt > /dev/null 2>&1 )
    check "RL4 (parallel=$par): every member receives the context file by absolute path" \
        "$(sort "$CTX_SEEN" | tr '\n' ' ')" "gptoss $tmp/ctx.txt kimi $tmp/ctx.txt qwen3coder $tmp/ctx.txt "
done
: > "$CTX_SEEN"
printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$CTX_STUB" bash "$PANEL" --context-file '' > /dev/null 2>&1
check "RL4: an empty --context-file passes no flag to any member" \
    "$(sort "$CTX_SEEN" | tr '\n' ' ')" "gptoss none kimi none qwen3coder none "
printf '%s' "$DIFF" | CRITICS_JSON="$tmp/critics-all.json" CRITIC_FIRST_PASS="$CTX_STUB" bash "$PANEL" --context-file "$tmp/no-such-ctx" > /dev/null 2>&1
check "RL4: an unreadable --context-file is a usage error (exit 2)" "$?" "2"

fm="$tmp/fm"
mkdir -p "$fm/scripts/cr" "$fm/scripts/lib" "$fm/scripts/guardrails" "$fm/scripts/handover" "$fm/home/.himmel" "$fm/home/.config/himmel" "$fm/bridge/consoles"
cp "$HERE"/*.sh "$HERE"/*.js "$HERE"/*.cjs "$HERE"/*.json "$fm/scripts/cr/"
cp "$HERE"/../lib/*.sh "$HERE"/../lib/*.cjs "$fm/scripts/lib/"
find "$HERE/../handover" -maxdepth 1 -type f ! -name 'test-*' -exec cp {} "$fm/scripts/handover/" \;
cp "$HERE/../guardrails/lib.sh" "$fm/scripts/guardrails/lib.sh"
printf '%064d\n' 1 > "$fm/home/.config/himmel/go-hmac.key"
cat > "$fm/cfp.sh" <<'EOS'
#!/usr/bin/env bash
slug=""; model=""
while [ $# -gt 0 ]; do
    case "$1" in
        --slug) slug="$2"; shift 2 ;;
        --model) model="$2"; shift 2 ;;
        *) shift ;;
    esac
done
cat >/dev/null
printf '%s %s\n' "$slug" "$model" >> "$FM_CAP"
mode=ok
for kv in ${FM_BEHAV:-}; do
    case "${kv%%=*}" in "$slug"|"$slug@$model") mode="${kv#*=}" ;; esac
done
case "$mode" in
    quota) echo "Error: Usage limit reached for the past 5 hours" >&2; exit 1 ;;
    exhaust) echo "Error: You exceeded your current quota" >&2; exit 1 ;;
    timeout) exit 124 ;;
    auth) echo "Error: 401 Unauthorized: not logged in, run codex login" >&2; exit 1 ;;
    fail) exit 1 ;;
esac
printf '# %s First-Pass Review\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n' "$slug"
EOS
chmod +x "$fm/cfp.sh"
cat > "$fm/alert.sh" <<'EOS'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$TG_NOTIFICATION_TYPE" "$TG_KIND" "$(printf '%s' "$TG_MESSAGE" | tr '\n' ' ')" >> "$FM_ALERTS"
EOS
chmod +x "$fm/alert.sh"

FM_FLOOR='"claude_floor":{"slug":"claude","model":"claude-opus-5-5","provider":"claude-subscription","effort":"medium","when":"codex-exhausted"}'
FM_CODEX='{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","route_provider":"openai-codex","tier":"paid","effort":"high","mode":"hard","required":true}'
FM_CR='{"slug":"coderabbit","provider":"github-app","mode":"best-effort"}'
FM_HARDB='{"slug":"hard-b","model":"claude-sonnet-5-5","provider":"test","tier":"paid","mode":"hard"}'
FM_STDA='{"slug":"std-a","model":"claude-haiku-5-5","provider":"test"}'
FM_STDG='{"slug":"std-g","model":"gemini-4-carbon","provider":"test"}'
FM_STDO='{"slug":"std-o","model":"gemini-4-carbon","provider":"test","origin_nwo":"yotamleo-org/himmel"}'
fm_reg() {
    printf '{%s,"panel":[%s],"standby":[%s]}\n' "$FM_FLOOR" "$2" "$3" > "$fm/reg-$1.json"
}
fm_reg shipped "$FM_CODEX,$FM_CR" ""
fm_reg hardb "$FM_CODEX,$FM_HARDB,$FM_CR" ""
fm_reg stda "$FM_CODEX,$FM_CR" "$FM_STDA"
fm_reg stdg "$FM_CODEX,$FM_CR" "$FM_STDG"
fm_reg stdo "$FM_CODEX,$FM_CR" "$FM_STDO"
fm_reg p8 "$FM_CODEX,$FM_HARDB,$FM_CR" "$FM_STDA"
printf '{%s,"panel":[{"slug":"codex","model":"gpt-6.2-sol","fallback_models":["gemini-4-carbon"],"provider":"openai-codex","route_provider":"openai-codex","tier":"paid","effort":"high","mode":"hard"},%s],"standby":[%s]}\n' \
    "$FM_FLOOR" "$FM_CR" "$FM_STDA" > "$fm/reg-p7.json"

fm_policy() {
    if [ -n "${1:-}" ]; then
        printf '{"policy":{"CR_IMPL_FAMILY_SINCE":"%s"}}\n' "$1" > "$fm/home/.himmel/config.json"
    else
        printf '{"policy":{}}\n' > "$fm/home/.himmel/config.json"
    fi
}
fm_n=0
fm_repo() {
    fm_n=$((fm_n + 1))
    fm_r="$fm/r$fm_n"
    mkdir -p "$fm_r"
    git -C "$fm_r" -c init.defaultBranch=main init -q
    git -C "$fm_r" config user.email t@t.test
    git -C "$fm_r" config user.name tester
    git -C "$fm_r" config commit.gpgsign false
    printf 'line\n' > "$fm_r/foo.sh"
    git -C "$fm_r" add foo.sh
    git -C "$fm_r" commit -q -m init
    fm_base="$(git -C "$fm_r" rev-parse HEAD)"
    git -C "$fm_r" checkout -q -b feat/x
    printf 'line\nnull check missing\n' > "$fm_r/foo.sh"
    git -C "$fm_r" commit -q -am change
    [ -z "${1:-}" ] || git -C "$fm_r" remote add origin "$1"
}
fm_ledger_append() {
    HOME="$fm/home" HIMMEL_POLICY_FOLLOWS_HOME=1 CR_LEDGER="$fm_r/.git/cr-critic-scores.jsonl" \
        bash "$fm/scripts/cr/ledger-append.sh" "$@" >/dev/null 2>&1 || { echo "FAIL - fixture ledger-append $1"; fails=$((fails + 1)); }
}
fm_stamp() {
    local fam
    fam="$(node "$fm/scripts/lib/model-family.cjs" family "$1" 2>/dev/null)" || fam=unknown
    fm_ledger_append lineage --branch feat/x --kind-of model --family "$fam" --model "$1" --source "${2:-t3:fixture}" --actor launcher
}
fm_accepted() {
    fm_ledger_append avail --branch feat/x --head "$fm_base" --model "$1" --status ok --responding-model "$2"
}
fm_run() {
    local name="$1"; shift
    local envs=() args=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --) shift; args=("$@"); break ;;
            *) envs[${#envs[@]}]="$1"; shift ;;
        esac
    done
    : > "$fm/cap-$name"; : > "$fm/alerts-$name"
    ( cd "${FM_CWD:-$fm_r}" && env -u HIMMEL_API_LANE -u CR_LEDGER -u CRITICS_JSON HOME="$fm/home" HIMMEL_POLICY_FOLLOWS_HOME=1 \
        CRITIC_PANEL_TIERS=paid CR_TRIVIALITY_OVERRIDE=full CR_TARGET_PR=4242 \
        CRITIC_FIRST_PASS="$fm/cfp.sh" CRITIC_LEDGER_APPEND="$fm/scripts/cr/ledger-append.sh" \
        FM_CAP="$fm/cap-$name" FM_ALERTS="$fm/alerts-$name" CR_CRITIC_ALERT_CMD="$fm/alert.sh" \
        BRIDGE_ROOT="$fm/bridge" HIMMEL_CONSOLE_NAME=fm-chief ${envs[@]+"${envs[@]}"} \
        bash "$fm/scripts/cr/critic-panel.sh" ${args[@]+"${args[@]}"} <<< "$DIFF" > "$fm/out-$name" 2> "$fm/err-$name" )
    fm_rc=$?
}
fm_count() { if [ -s "$1" ]; then grep -cF -- "$2" "$1"; else echo 0; fi; }
fm_lines() { if [ -s "$1" ]; then grep -c . "$1"; else echo 0; fi; }
fm_avail() {
    node -e '
      const rows = require("fs").readFileSync(process.argv[1], "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l));
      for (const r of rows) if (r.kind === "avail" && r.head !== process.argv[2])
        console.log([r.model, r.status, r.reason || "", r.detail || "", r.responding_model || ""].join("|"));' \
      "$fm_r/.git/cr-critic-scores.jsonl" "$fm_base" 2>/dev/null
}

fm_policy 2020-01-01; fm_repo
fm_stamp gpt-6.2-sol
fm_run p1 CRITICS_JSON="$fm/reg-shipped.json"
check "P1: exit 9 (no cross-family critic)" "$fm_rc" "9"
check "P1: nothing dispatched" "$(fm_lines "$fm/cap-p1")" "0"
check_contains "P1: codex is same-family-skipped" "$(cat "$fm/err-p1")" "codex unavailable (not started) reason=same-family-skipped"
check "P1: one alert" "$(fm_lines "$fm/alerts-p1")" "1"
check_contains "P1: the alert asks for a standby row" "$(cat "$fm/alerts-p1")" "no cross-family critic for author openai: add a standby row of another family"

fm_repo; fm_stamp gemini-4-neon; fm_accepted hard-b claude-sonnet-5-5
fm_run p2 CRITICS_JSON="$fm/reg-hardb.json"
check "P2: exit 0" "$fm_rc" "0"
check "P2: the sticky hard-b runs first" "$(awk 'NR == 1 { print $1 }' "$fm/cap-p2")" "hard-b"
check "P2: codex is never called" "$(fm_count "$fm/cap-p2" codex)" "0"
check_contains "P2: codex is standby-skipped" "$(cat "$fm/err-p2")" "codex unavailable (not started) reason=standby-skipped"

fm_repo; fm_stamp gemini-4-neon; fm_accepted std-a claude-haiku-5-5
fm_run p2b CRITICS_JSON="$fm/reg-stda.json"
check "P2b: exit 0" "$fm_rc" "0"
check "P2b: codex runs first" "$(awk 'NR == 1 { print $1 }' "$fm/cap-p2b")" "codex"
check "P2b: std-a is never called" "$(fm_count "$fm/cap-p2b" std-a)" "0"
check_contains "P2b: std-a is standby-skipped" "$(cat "$fm/err-p2b")" "std-a unavailable (not started) reason=standby-skipped"

fm_repo https://github.com/acme/widgets.git; fm_stamp gemini-4-neon
fm_run p3 CRITICS_JSON="$fm/reg-stda.json" FM_BEHAV=codex=quota
check "P3: exit 0" "$fm_rc" "0"
check "P3: codex then std-a" "$(awk '{print $1}' "$fm/cap-p3" | tr '\n' ' ')" "codex std-a "
check "P3: no alert" "$(fm_lines "$fm/alerts-p3")" "0"

fm_repo; fm_stamp claude-opus-5-5
fm_run p4 CRITICS_JSON="$fm/reg-shipped.json" FM_BEHAV=codex=quota
check "P4: exit 0" "$fm_rc" "0"
check "P4: the floor ran" "$(fm_count "$fm/cap-p4" claude)" "1"
check "P4: one alert" "$(fm_lines "$fm/alerts-p4")" "1"
check_contains "P4: it is the floor's alert" "$(cat "$fm/alerts-p4")" "critic codex-exhausted|critic-floor-only|"

fm_repo; fm_stamp claude-opus-5-5
fm_run p4b CRITICS_JSON="$fm/reg-stda.json" FM_BEHAV=codex=quota
check "P4b: exit 0" "$fm_rc" "0"
check "P4b: the floor ran" "$(fm_count "$fm/cap-p4b" claude)" "1"
check "P4b: std-a is never called" "$(fm_count "$fm/cap-p4b" std-a)" "0"
check_contains "P4b: std-a is same-family-skipped" "$(cat "$fm/err-p4b")" "std-a unavailable (not started) reason=same-family-skipped"

fm_repo; fm_stamp claude-opus-5-5
fm_run p4c CRITICS_JSON="$fm/reg-shipped.json" "FM_BEHAV=codex=quota claude=fail"
check "P4c: exit 9" "$fm_rc" "9"
check "P4c: one alert" "$(fm_lines "$fm/alerts-p4c")" "1"
check_contains "P4c: it is the floor's alert" "$(cat "$fm/alerts-p4c")" "critic codex-exhausted|critic-no-review|"

fm_repo; fm_stamp claude-opus-5-5
printf '{"policy":{"CR_IMPL_FAMILY_SINCE":"2020-01-01","CR_SINGLE_FAMILY":"gemini"}}\n' > "$fm/home/.himmel/config.json"
fm_run p4d CRITICS_JSON="$fm/reg-shipped.json" "FM_BEHAV=codex=quota claude=fail"
check "P4d: gemini declared, floor fails: exit 9" "$fm_rc" "9"
check "P4d: gemini declared: the floor was not skipped" "$(fm_count "$fm/cap-p4d" claude)" "1"
check "P4d: gemini declared: the no-review alert still fires" "$(fm_lines "$fm/alerts-p4d")" "1"
check_contains "P4d: it is the no-review alert" "$(cat "$fm/alerts-p4d")" "critic-no-review|"

fm_repo; fm_stamp claude-opus-5-5
printf '{"policy":{"CR_IMPL_FAMILY_SINCE":"2020-01-01","CR_SINGLE_FAMILY":"claude"}}\n' > "$fm/home/.himmel/config.json"
fm_run p4e CRITICS_JSON="$fm/reg-shipped.json" "FM_BEHAV=codex=quota claude=fail"
check "P4e: claude declared: the unsigned floor is skipped" "$(fm_count "$fm/cap-p4e" claude)" "0"
fm_policy 2020-01-01

fm_repo; fm_stamp claude-opus-5-5 headed-arm; fm_stamp gpt-6.2-sol t3:fixture
fm_run p5 CRITICS_JSON="$fm/reg-shipped.json"
check "P5: exit 9" "$fm_rc" "9"
check "P5: no floor" "$(fm_count "$fm/cap-p5" claude)" "0"
check_contains "P5: the alert names both families" "$(cat "$fm/alerts-p5")" "no cross-family critic for author anthropic,openai: add a standby row of another family"

fm_repo; fm_stamp gemini-4-neon
fm_run p6 CRITICS_JSON="$fm/reg-hardb.json" FM_BEHAV=codex=timeout
check "P6: exit 0" "$fm_rc" "0"
check "P6: codex then hard-b" "$(awk '{print $1}' "$fm/cap-p6" | tr '\n' ' ')" "codex hard-b "

fm_repo; fm_stamp gemini-4-neon
fm_run p6b CRITICS_JSON="$fm/reg-stda.json" FM_BEHAV=codex=timeout
check "P6b: exit 9" "$fm_rc" "9"
check "P6b: std-a is never called" "$(fm_count "$fm/cap-p6b" std-a)" "0"
check_contains "P6b: std-a is standby-skipped" "$(cat "$fm/err-p6b")" "std-a unavailable (not started) reason=standby-skipped"
check_contains "P6b: the transient text" "$(cat "$fm/alerts-p6b")" "no cross-family critic answered (transient: codex timeout); retry"

fm_p6c() {
    : > "$fm/to-$1.log"
    fm_repo; fm_stamp "$2"
    fm_run "$1" CRITICS_JSON="$fm/reg-$3.json" PATH="$tmp/bin:$PATH" TO_LOG="$fm/to-$1.log" \
        CRITIC_TIMEOUT_SECS=240 CRITIC_PANEL_TOTAL_TIMEOUT_SECS=900 CRITIC_PANEL_STARTED_AT=$(( $(date +%s) - $4 ))
}
for fm_auth in gemini-4-neon claude-opus-5-5; do
    fm_p6c "p6c-$fm_auth" "$fm_auth" shipped 840
    fm_secs="$(_to_field "$fm/to-p6c-$fm_auth.log" secs)"; fm_left="$(_to_field "$fm/to-p6c-$fm_auth.log" left)"
    fm_d=""; case "$fm_secs$fm_left" in ''|*[!0-9]*) ;; *) fm_d=$(( fm_left - fm_secs )) ;; esac
    check "P6c: one member, author $fm_auth, 840 s ago: left - secs is 5 +-1 (left=$fm_left secs=$fm_secs)" \
        "$( [ -n "$fm_d" ] && [ "$fm_d" -ge 4 ] && [ "$fm_d" -le 6 ] && echo yes || echo no)" "yes"
done
fm_p6c p6c-now gemini-4-neon shipped 0
check "P6c: one member, started now: secs is 240" "$(_to_field "$fm/to-p6c-now.log" secs)" "240"
fm_p6c p6c-two gemini-4-neon hardb 500
fm_secs="$(_to_field "$fm/to-p6c-two.log" secs)"; fm_left="$(_to_field "$fm/to-p6c-two.log" left)"
fm_d=""; case "$fm_secs$fm_left" in ''|*[!0-9]*) ;; *) fm_d=$(( fm_left - 2 * fm_secs )) ;; esac
check "P6c: two hard members, 500 s ago: left - 2 * secs is 4..7 (left=$fm_left secs=$fm_secs)" \
    "$( [ -n "$fm_d" ] && [ "$fm_d" -ge 4 ] && [ "$fm_d" -le 7 ] && echo yes || echo no)" "yes"

fm_repo; fm_stamp gemini-4-neon
fm_run p7 CRITICS_JSON="$fm/reg-p7.json" FM_BEHAV=codex@gpt-6.2-sol=exhaust
check "P7: exit 0" "$fm_rc" "0"
check "P7: codex, its fallback, then std-a" "$(awk '{print $1}' "$fm/cap-p7" | tr '\n' ' ')" "codex codex std-a "
check "P7: codex's row is not-accepted, so it is never sticky" "$(fm_avail | grep -c '^codex|unavailable|not-accepted|')" "1"
check "P7: a not-accepted answer holds no header slot" "$(grep -cF '(1/1 critics responded)' "$fm/out-p7")" "1"

fm_policy; fm_repo; fm_stamp gemini-4-neon
fm_run p8 CRITICS_JSON="$fm/reg-p8.json" FM_BEHAV=codex=quota
fm_p8_golden() {
    cat <<'GOLDEN'
claude|ok|||claude-opus-5-5
codex|unavailable|quota-5h|Error: Usage limit reached for the past 5 hours|
hard-b|ok|||claude-sonnet-5-5
GOLDEN
}
check "P8: key unset: avail rows match the base golden" "$(fm_avail)" "$(fm_p8_golden)"
check "P8: key unset: exit as base" "$fm_rc" "0"
fm_policy 2020-01-01

fm_repo; fm_stamp claude-opus-5-5
fm_run p9 CRITICS_JSON="$fm/reg-stdg.json" FM_BEHAV=codex=quota
check "P9: exit 0" "$fm_rc" "0"
check "P9: std-g ran" "$(fm_count "$fm/cap-p9" std-g)" "1"
check "P9: no floor" "$(fm_count "$fm/cap-p9" claude)" "0"
check "P9: no alert" "$(fm_lines "$fm/alerts-p9")" "0"

fm_repo; fm_stamp auto
fm_run p10-unknown CRITICS_JSON="$fm/reg-shipped.json"
check "P10: unknown lineage: exit 9" "$fm_rc" "9"
check "P10: unknown lineage: nothing dispatched" "$(fm_lines "$fm/cap-p10-unknown")" "0"
check_contains "P10: unknown lineage: the reason" "$(cat "$fm/err-p10-unknown")" "reason=impl-family-unknown source=t3:fixture"
check "P10: unknown lineage: no alert" "$(fm_lines "$fm/alerts-p10-unknown")" "0"
fm_repo
fm_run p10-cut CRITICS_JSON="$fm/reg-shipped.json"
check "P10: no merge-base: exit 9" "$fm_rc" "9"
check "P10: no merge-base: nothing dispatched" "$(fm_lines "$fm/cap-p10-cut")" "0"
check_contains "P10: no merge-base: the reason" "$(cat "$fm/err-p10-cut")" "reason=cut-date-unknown"
fm_policy 2026-12-1; fm_repo; fm_stamp gemini-4-neon
fm_run p10-key CRITICS_JSON="$fm/reg-shipped.json"
check "P10: an invalid key: exit 9" "$fm_rc" "9"
check_contains "P10: an invalid key: the reason" "$(cat "$fm/err-p10-key")" "reason=cutover-key-invalid"
check "P10: an invalid key: no alert" "$(fm_lines "$fm/alerts-p10-key")" "0"
fm_policy 2020-01-01

fm_repo; fm_stamp gemini-4-neon
fm_run p11 CRITICS_JSON="$fm/reg-shipped.json" FM_BEHAV=codex=timeout
check "P11: exit 9" "$fm_rc" "9"
check_contains "P11: the transient text" "$(cat "$fm/alerts-p11")" "no cross-family critic answered (transient: codex timeout); retry"

fm_repo; fm_stamp gemini-4-neon
fm_run p12 CRITICS_JSON="$fm/reg-hardb.json" CRITIC_PANEL_TOTAL_TIMEOUT_SECS=900 CRITIC_PANEL_STARTED_AT=$(( $(date +%s) - 880 ))
check "P12: exit 9" "$fm_rc" "9"
check "P12: nothing dispatched" "$(fm_lines "$fm/cap-p12")" "0"
check_contains "P12: codex skipped for the deadline" "$(cat "$fm/err-p12")" "codex unavailable (not started) reason=standby-skipped detail=deadline"
check "P12: one alert" "$(fm_lines "$fm/alerts-p12")" "1"

fm_repo; fm_stamp gemini-4-neon
fm_run p13 CRITICS_JSON="$fm/reg-hardb.json" CR_TRIVIALITY_OVERRIDE=trivial FM_BEHAV=codex=quota
check "P13: exit 0" "$fm_rc" "0"
check "P13: codex then hard-b" "$(awk '{print $1}' "$fm/cap-p13" | tr '\n' ' ')" "codex hard-b "

fm_p14_stamp() { fm_stamp claude-opus-5-5 headed-arm; fm_stamp gpt-6.2-sol t3:fixture; }
for fm_url in https://github.com/yotamleo-org/Himmel.git git@github.com:yotamleo-org/himmel.git ssh://git@github.com/YOTAMLEO-ORG/himmel; do
    fm_repo "$fm_url"; fm_p14_stamp
    fm_run p14-ok CRITICS_JSON="$fm/reg-stdo.json"
    check "P14: origin $fm_url: std-o runs" "$(fm_count "$fm/cap-p14-ok" std-o)" "1"
    check "P14: origin $fm_url: exit 0" "$fm_rc" "0"
done
for fm_url in https://github.com/acme/widgets.git git@github.com:someone/Himmel.git none "$fm/a-local-path" https://gitlab.com/yotamleo-org/himmel.git github.com:yotamleo-org; do
    if [ "$fm_url" = none ]; then fm_repo; else fm_repo "$fm_url"; fi
    fm_p14_stamp
    fm_run p14-no CRITICS_JSON="$fm/reg-stdo.json"
    check "P14: origin $fm_url: std-o is never called" "$(fm_count "$fm/cap-p14-no" std-o)" "0"
    check_contains "P14: origin $fm_url: std-o is standby-skipped for its origin" "$(cat "$fm/err-p14-no")" "std-o unavailable (not started) reason=standby-skipped detail=origin"
    check "P14: origin $fm_url: exit 9" "$fm_rc" "9"
    check_contains "P14: origin $fm_url: the origin alert" "$(cat "$fm/alerts-p14-no")" "no cross-family critic for author anthropic,openai: the Gemini standby reviews only the himmel repo"
    fm_run p14-free CRITICS_JSON="$fm/reg-stdg.json"
    check "P14: origin $fm_url: the field-less std-g still runs" "$(fm_count "$fm/cap-p14-free" std-g)" "1"
done
fm_repo https://github.com/acme/widgets.git; fm_cwd_repo="$fm_r"
fm_repo https://github.com/yotamleo-org/Himmel.git; fm_p14_stamp
FM_CWD="$fm_cwd_repo" fm_run p14-wt CRITICS_JSON="$fm/reg-stdo.json" -- --worktree "$fm_r"
check "P14: --worktree: the worktree's origin decides, so std-o runs" "$(fm_count "$fm/cap-p14-wt" std-o)" "1"
fm_repo https://github.com/yotamleo-org/Himmel.git; fm_cwd_repo="$fm_r"
fm_repo https://github.com/acme/widgets.git; fm_p14_stamp
FM_CWD="$fm_cwd_repo" fm_run p14-wt2 CRITICS_JSON="$fm/reg-stdo.json" -- --worktree "$fm_r"
check "P14: --worktree: a foreign worktree under a himmel cwd refuses std-o" "$(fm_count "$fm/cap-p14-wt2" std-o)" "0"

fm_gem_json="$(node -e '
  const s = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).standby || [];
  process.stdout.write(s.map((r) => JSON.stringify(r)).join(","));' "$HERE/../handover/critics.json")"
fm_gem_model="$(node -e '
  const r = (JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).standby || []).find((x) => x.slug === "gemini-api");
  process.stdout.write(r ? r.model : "");' "$HERE/../handover/critics.json")"
fm_reg gem "$FM_CODEX,$FM_CR" "$fm_gem_json"
cat > "$fm/cfp-v.sh" <<'EOS'
#!/usr/bin/env bash
case " $* " in
    *" --slug gemini-api "*)
        _e="$(mktemp -t cfp-v-err.XXXXXX)" || exit 70
        bash "$FM_REAL_CFP" "$@" 2>"$_e"; _rc=$?
        cat "$_e" >&2
        cat "$_e" >> "$FM_CFP_ERRLOG"
        rm -f "$_e"
        exit "$_rc" ;;
esac
exec bash "$FM_CFP_STUB" "$@"
EOS
cat > "$fm/gem-stub.mjs" <<'EOS'
import { appendFileSync, readFileSync } from 'node:fs';
appendFileSync(process.env.FM_GEM_LOG, `${process.argv.slice(2).join(' ')}\n`);
readFileSync(0, 'utf8');
const want = ['-p', '--model', process.env.FM_GEM_MODEL, '--max-budget-usd', process.env.FM_GEM_BUDGET,
    '--corpus', 'himmel-code', '--purpose', 'inference'];
const got = process.argv.slice(2);
if (got.length !== want.length || got.some((a, i) => a !== want[i])) {
    process.stderr.write(`gemini-stub: unexpected launcher arguments: ${got.join(' ')}\n`);
    process.exit(64);
}
if (process.env.FM_GEM_MODE === 'refuse') {
    process.stderr.write('gemini-api: refused: reservation refused: the spend would have exceeded the quota\n');
    process.exit(2);
}
if (process.env.FM_GEM_MODE === 'reject') {
    process.stderr.write('gemini-api: account A rejected the key\n');
    process.exit(6);
}
if (process.env.FM_GEM_MODE === 'timeout') process.exit(124);
process.stdout.write('## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n');
EOS
cat > "$fm/api-trap.sh" <<'EOS'
#!/usr/bin/env bash
echo "$*" >> "$FM_TRAP_LOG"
exit 1
EOS
chmod +x "$fm/cfp-v.sh" "$fm/api-trap.sh"
fm_vrun() {
    local n="$1"; shift
    : > "$fm/gem-$n.log"; : > "$fm/trap-$n.log"; : > "$fm/cfperr-$n.log"
    fm_run "$n" CRITIC_FIRST_PASS="$fm/cfp-v.sh" FM_REAL_CFP="$fm/scripts/cr/critic-first-pass.sh" FM_CFP_STUB="$fm/cfp.sh" \
        FM_GEM_MODEL="$fm_gem_model" FM_GEM_BUDGET=1.00 CFP_GEMINI_API_LAUNCHER="$fm/gem-stub.mjs" CFP_CLAUDE_API_LAUNCHER="$fm/api-trap.sh" \
        FM_GEM_LOG="$fm/gem-$n.log" FM_TRAP_LOG="$fm/trap-$n.log" FM_CFP_ERRLOG="$fm/cfperr-$n.log" CRITICS_JSON="$fm/reg-gem.json" FM_GEM_MODE=ok "$@"
}
fm_himmel=https://github.com/yotamleo-org/Himmel.git

fm_repo "$fm_himmel"; fm_p14_stamp
fm_vrun v1
check "V1: an {anthropic, openai} author is reviewed, exit 0" "$fm_rc" "0"
check "V1: the Gemini critic runs once" "$(fm_lines "$fm/gem-v1.log")" "1"
check "V1: its avail row is ok and names the row's model" "$(fm_avail | grep '^gemini-api|')" "gemini-api|ok|||$fm_gem_model"
check "V1: that responding model maps to google" "$(node "$fm/scripts/lib/model-family.cjs" family "$fm_gem_model")" "google"
check_contains "V1: the panel accepted the answer" "$(cat "$fm/err-v1")" "gemini-api ok responding-model($fm_gem_model)"
check "V1: the answer is not refused as not-accepted" "$(fm_count "$fm/err-v1" not-accepted)" "0"

fm_repo "$fm_himmel"; fm_stamp gemini-4-neon
fm_vrun v1g FM_BEHAV=codex=quota
check "V1: a {google} author never gets the Gemini critic" "$(fm_lines "$fm/gem-v1g.log")" "0"
check_contains "V1: the row is same-family-skipped" "$(cat "$fm/err-v1g")" "gemini-api unavailable (not started) reason=same-family-skipped"

fm_repo "$fm_himmel"; fm_p14_stamp
fm_vrun v2 FM_GEM_MODE=refuse
check "V2: exit 9" "$fm_rc" "9"
check "V2: the launcher is called once, never retried" "$(fm_lines "$fm/gem-v2.log")" "1"
check_contains "V2: a refusal reads quota-long" "$(cat "$fm/err-v2")" "gemini-api unavailable (rc=1) reason=quota-long"
check "V2: no other API lane starts" "$(fm_lines "$fm/trap-v2.log")" "0"
check "V2: no other critic is dispatched" "$(fm_lines "$fm/cap-v2")" "0"

fm_repo "$fm_himmel"; fm_stamp claude-opus-5-5
fm_vrun v3
check "V3: exit 0" "$fm_rc" "0"
check "V3: codex answers" "$(fm_count "$fm/cap-v3" codex)" "1"
check "V3: the Gemini stub is never called" "$(fm_lines "$fm/gem-v3.log")" "0"
check_contains "V3: the row is standby-skipped" "$(cat "$fm/err-v3")" "gemini-api unavailable (not started) reason=standby-skipped"

fm_repo "$fm_himmel"; fm_stamp claude-opus-5-5
fm_vrun v4 FM_BEHAV=codex=quota
check "V4: exit 0" "$fm_rc" "0"
check "V4: the Gemini critic runs once" "$(fm_lines "$fm/gem-v4.log")" "1"
check "V4: the call is exactly -p, the row's model, its 1.00 cap, the himmel-code corpus and the inference purpose" "$(cat "$fm/gem-v4.log")" "-p --model $fm_gem_model --max-budget-usd 1.00 --corpus himmel-code --purpose inference"
check "V4: the launcher accepted those arguments" "$(fm_count "$fm/err-v4" 'unexpected launcher arguments')" "0"

fm_shipped() {
    node -e 'const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); process.stdout.write(String(eval(process.argv[2])));' "$HERE/../handover/critics.json" "$1"
}
check "V5: exactly one row with the standby role, gemini-api with its cap and repo" "$(fm_shipped '
  const s = r.standby.filter((x) => !x.roles || x.roles.includes("standby"));
  const g = s[0] || {};
  [s.length, g.slug, g.provider, g.route_provider, g.max_budget_usd, g.origin_nwo].join("|")')" "1|gemini-api|gemini-api|gemini-api|1|yotamleo-org/himmel"
check "V5: no OpenAI or Claude row with the standby role" "$(fm_shipped '
  r.standby.filter((x) => (!x.roles || x.roles.includes("standby")) && /openai|claude|anthropic|gpt/i.test([x.slug, x.provider, x.model].join(" "))).length')" "0"
check "QC1: the shipped pair_scope is blast (decision 1997, R2)" "$(fm_shipped 'r.pair_scope')" "blast"
check "QC2: gemini-api carries the pair role and its reserve (R1a)" "$(fm_shipped '
  const g = r.standby.find((x) => x.slug === "gemini-api"); [(g.roles || []).join(","), g.standby_reserve_usd].join("|")')" "standby,pair|25"
check "QC3: exactly one claude-pair row, pair role only, subscription (R1b)" "$(fm_shipped '
  const c = r.standby.filter((x) => x.slug === "claude-pair"); const x = c[0] || {};
  [c.length, (x.roles || []).join(","), x.provider, x.route_provider, x.model, x.effort].join("|")')" "1|pair|claude-subscription|claude-subscription|claude-opus-5-6|medium"
check "QC5: critic-pair reads the shipped registry: pair roles and every paid row reserved" "$(node -e '
  const P = require(process.argv[1]), reg = JSON.parse(require("fs").readFileSync(process.argv[2], "utf8"));
  const pair = reg.standby.filter((x) => P.roles(x, reg).includes("pair"));
  const bad = pair.filter((x) => x.provider === "gemini-api" && !(x.standby_reserve_usd > 0));
  process.stdout.write([reg.pair_scope, pair.map((x) => x.slug).join(","), bad.length].join("|"));' "$HERE/../handover/critic-pair.cjs" "$HERE/../handover/critics.json" 2>&1)" "blast|gemini-api,claude-pair|0"

for fm_url in https://github.com/acme/widgets.git git@github.com:someone/Himmel.git none "$fm/a-local-path"; do
    if [ "$fm_url" = none ]; then fm_repo; else fm_repo "$fm_url"; fi
    fm_stamp claude-opus-5-5
    fm_vrun v6 FM_BEHAV=codex=quota
    check "V6: origin $fm_url: the Gemini stub is never called" "$(fm_lines "$fm/gem-v6.log")" "0"
    check_contains "V6: origin $fm_url: the row reads standby-skipped detail=origin" "$(cat "$fm/err-v6")" "gemini-api unavailable (not started) reason=standby-skipped detail=origin"
done

fm_repo "$fm_himmel"; fm_p14_stamp
fm_vrun v7 FM_GEM_MODE=reject
check "V7: a rejected key calls the launcher once" "$(fm_lines "$fm/gem-v7.log")" "1"
check_contains "V7: a rejected key reads auth" "$(cat "$fm/err-v7")" "gemini-api unavailable (rc=1) reason=auth"

fm_repo "$fm_himmel"; fm_p14_stamp
fm_vrun v8 FM_GEM_MODE=timeout
check "V8: a launcher timeout calls it once, never retried" "$(fm_lines "$fm/gem-v8.log")" "1"
check_contains "V8: a launcher timeout reads timeout" "$(cat "$fm/err-v8")" "reason=timeout"

node -e '
  const s = JSON.parse("[" + process.argv[1] + "]");
  for (const r of s) delete r.max_budget_usd;
  process.stdout.write(s.map((r) => JSON.stringify(r)).join(","));' "$fm_gem_json" > "$fm/gem-nobudget.json"
check "V9: the no-cap fixture was written and the gemini-api row has no cap" "$(node -e '
  const s = JSON.parse("[" + require("fs").readFileSync(process.argv[1], "utf8") + "]");
  const r = s.find((x) => x.slug === "gemini-api");
  process.stdout.write(r && !("max_budget_usd" in r) ? "no-cap" : "bad-fixture");' "$fm/gem-nobudget.json" 2>/dev/null)" "no-cap"
fm_reg gemnb "$FM_CODEX,$FM_CR" "$(cat "$fm/gem-nobudget.json")"
fm_repo "$fm_himmel"; fm_p14_stamp
fm_vrun v9 CRITICS_JSON="$fm/reg-gemnb.json"
check "V9: a row with no cap never reaches the launcher" "$(fm_lines "$fm/gem-v9.log")" "0"
check_contains "V9: the row reads unavailable" "$(cat "$fm/err-v9")" "gemini-api unavailable"
check_contains "V9: the diagnostic names the missing cap" "$(cat "$fm/cfperr-v9.log")" "critics row 'gemini-api' has no positive max_budget_usd"

node -e '
  const s = JSON.parse("[" + process.argv[1] + "]");
  for (const r of s) r.max_budget_usd = 0.005;
  process.stdout.write(s.map((r) => JSON.stringify(r)).join(","));' "$fm_gem_json" > "$fm/gem-subcent.json"
check "V10: the sub-cent fixture was written and the gemini-api row carries cap 0.005" "$(node -e '
  const s = JSON.parse("[" + require("fs").readFileSync(process.argv[1], "utf8") + "]");
  const r = s.find((x) => x.slug === "gemini-api");
  process.stdout.write(r && r.max_budget_usd === 0.005 ? "cap-0.005" : "bad-fixture");' "$fm/gem-subcent.json" 2>/dev/null)" "cap-0.005"
fm_reg gemsc "$FM_CODEX,$FM_CR" "$(cat "$fm/gem-subcent.json")"
fm_repo "$fm_himmel"; fm_p14_stamp
fm_vrun v10 CRITICS_JSON="$fm/reg-gemsc.json"
check "V10: a cap finer than a cent never reaches the launcher" "$(fm_lines "$fm/gem-v10.log")" "0"
check_contains "V10: the diagnostic names the rejected cap" "$(cat "$fm/cfperr-v10.log")" "critics row 'gemini-api' has no positive max_budget_usd"

fm_rcpt_spawned() {
    node -e '
      const fs = require("fs"), d = process.argv[1];
      const f = fs.readdirSync(d).filter((n) => /^gemini-api\.\d+\.\d+\.json$/.test(n));
      process.stdout.write(f.map((n) => { const r = JSON.parse(fs.readFileSync(d + "/" + n, "utf8")); return r.path + ":" + r.spawned + ":" + (r.asked && r.asked.model); }).join(","));' "$1" 2>/dev/null
}
fm_repo "$fm_himmel"; fm_p14_stamp
rm -rf "$fm/rcpt-v11"; mkdir -p "$fm/rcpt-v11"
fm_vrun v11 CRITIC_LAUNCH_RECEIPTS="$fm/rcpt-v11"
check "V11: a Gemini call leaves a spawned receipt for the row's model" "$(fm_rcpt_spawned "$fm/rcpt-v11")" "gemini-api:true:$fm_gem_model"
check "V11: the launch receipt names the model it passed" "$(node -e '
  const fs = require("fs"), d = process.argv[1];
  const f = fs.readdirSync(d).find((n) => /^gemini-api\.\d+\.\d+\.launch\.json$/.test(n));
  const r = f ? JSON.parse(fs.readFileSync(d + "/" + f, "utf8")) : {};
  process.stdout.write(String(r.spawned) + ":" + (r.passed && r.passed.model));' "$fm/rcpt-v11" 2>/dev/null)" "true:$fm_gem_model"
fm_repo "$fm_himmel"; fm_p14_stamp
rm -rf "$fm/rcpt-v11r"; mkdir -p "$fm/rcpt-v11r"
fm_vrun v11r CRITIC_LAUNCH_RECEIPTS="$fm/rcpt-v11r" FM_GEM_MODE=refuse
check "V11: a refused Gemini call records spawned false" "$(fm_rcpt_spawned "$fm/rcpt-v11r")" "gemini-api:false:$fm_gem_model"
fm_repo "$fm_himmel"; fm_p14_stamp
rm -rf "$fm/rcpt-v11n"; mkdir -p "$fm/rcpt-v11n"
fm_vrun v11n CRITIC_LAUNCH_RECEIPTS="$fm/rcpt-v11n" CRITICS_JSON="$fm/reg-gemnb.json"
check "V11: a pre-invocation refusal (no cap) records spawned false" "$(fm_rcpt_spawned "$fm/rcpt-v11n")" "gemini-api:false:$fm_gem_model"

T24_STUB="$tmp/t24-dispatch.sh"
cat > "$T24_STUB" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$T24_LOG.argv"
cat > "$T24_LOG.stdin"
printf '%s' "$2" > "$T24_LOG.dir"
exit "${T24_RC:-0}"
EOS
chmod +x "$T24_STUB"
T24_JSON="$tmp/t24.json"
printf '%s' '{"panel":[{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","route_provider":"openai-codex","tier":"paid","effort":"high"},{"slug":"okrow","model":"vendor/okmodel","provider":"test","tier":"free","effort":"medium"}]}' > "$T24_JSON"
t24="$(T24_LOG="$tmp/t24" CRITICS_JSON="$T24_JSON" CRITIC_CODEX_DISPATCH="$T24_STUB" bash "$PANEL" --check --all-tiers </dev/null 2>&1)"
check_contains "T24: the codex row is probed through the wrapper" "$t24" "row codex: ok"
check_contains "T24: a row with no launcher is dead, never probed" "$t24" "row okrow: dead (no launcher for provider 'test')"
check "T24: review-mode argv with closed stdin, and the dir is removed" \
    "$(sed -n '1p;3,4p' "$tmp/t24.argv" 2>/dev/null | tr '\n' ' ')$(wc -c < "$tmp/t24.stdin" 2>/dev/null | tr -d ' '):$([ -s "$tmp/t24.dir" ] && [ ! -e "$(cat "$tmp/t24.dir")" ] && echo gone || echo left)" \
    "--review-scratch --model gpt-6.2-sol 0:gone"
t24="$(T24_LOG="$tmp/t24" T24_RC=2 CRITICS_JSON="$T24_JSON" CRITIC_CODEX_DISPATCH="$T24_STUB" bash "$PANEL" --check --all-tiers </dev/null 2>&1)"
check_contains "T24: a refused probe reads dead" "$t24" "row codex: dead (rc=2)"

T25_STUB="$tmp/t25-cfp.sh"
cat > "$T25_STUB" <<'EOS'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' "${CRITIC_MEMBER_BUDGET_SECS:-unset}" >> "$T25_LOG"
printf '# x First-Pass Review\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n'
EOS
chmod +x "$T25_STUB"
T25_JSON="$tmp/t25.json"
printf '%s' '{"panel":[{"slug":"a","model":"vendor/a","provider":"test","tier":"free","effort":"medium","timeout_secs":111},{"slug":"b","model":"vendor/b","provider":"test","tier":"free","effort":"medium","timeout_secs":111}]}' > "$T25_JSON"
for t25_par in 0 1; do
    : > "$tmp/t25.log"
    printf '%s' "$DIFF" | T25_LOG="$tmp/t25.log" CRITICS_JSON="$T25_JSON" CRITIC_FIRST_PASS="$T25_STUB" CRITIC_PARALLEL="$t25_par" bash "$PANEL" >/dev/null 2>&1
    check "T25: parallel=$t25_par members are handed their budget" "$(tr '\n' ' ' < "$tmp/t25.log")" "111 111 "
done
check "T25: every critic-first-pass call line carries the member budget" \
    "$(grep -F "bash \"\$CFP\"" "$PANEL" | grep -v '^[[:space:]]*#' | grep -vcF 'CRITIC_MEMBER_BUDGET_SECS=')" "0"

if [ "$fails" -eq 0 ]; then
    if [ "$_skips" -gt 0 ]; then
        echo "ALL PASS ($_skips skipped)"
    else
        echo "ALL PASS"
    fi
else
    echo "$fails FAILED"
    exit 1
fi
