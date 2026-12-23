#!/usr/bin/env bash
# evidence: the CR critic launcher skips an unknown provider with exit 5 naming it instead of routing it to hermes, and the panel --check reports a row with no launcher dead without running hermes
# verify: fix
# mutate: scripts/cr/critic-first-pass.sh::unknown provider '$provider' - no launcher for it
set -u
# not-shown: a live codex, claude or gemini launch and the floor-alert label (suites in https://github.com/yotamleo-org/Himmel scripts/cr cover them)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

[ -f scripts/cr/critic-first-pass.sh ] || fail "run this driver from the repository root"
[ -f scripts/cr/critic-panel.sh ] || fail "no critic-panel.sh at this ref"
command -v node >/dev/null 2>&1 || fail "node is missing"
work="$(mktemp -d -t ev12943.XXXXXX)" || fail "no scratch directory" # prim-ok: a throwaway scratch directory for the tripwires
trap 'rm -rf -- "$work"' EXIT

trip="$work/hermes-called"
printf '#!/bin/sh\ntouch "%s"\nexit 0\n' "$trip" > "$work/trip.sh"
chmod +x "$work/trip.sh"
diff_in='diff --git a/foo.sh b/foo.sh
--- a/foo.sh
+++ b/foo.sh
@@ -1,1 +1,2 @@
 line
+another line'

echo "1. first-pass with an unknown provider"
rc=0
err="$(printf '%s\n' "$diff_in" | HERMES_PY="$work/trip.sh" CRITIC_INVOKE="$work/trip.sh" CFP_CODEX_DISPATCH="$work/trip.sh" \
    bash scripts/cr/critic-first-pass.sh --model vendor/some-model --slug evrow --provider openrouter 2>&1 >/dev/null)" || rc=$?
echo "   exit $rc"
printf '%s\n' "$err" | sed 's/^/   /'
[ "$rc" = 5 ] || fail "an unknown provider did not skip with exit 5 (got $rc)"
case "$err" in *"unknown provider 'openrouter'"*) ;; *) fail "the refusal does not name the provider" ;; esac
[ ! -e "$trip" ] || fail "an unknown provider ran a launcher"

echo "2. first-pass with no provider and no registry row"
rc=0
printf '%s\n' "$diff_in" | CRITICS_BASE_JSON="$work/none.json" CRITICS_JSON="$work/none.json" HERMES_PY="$work/trip.sh" CFP_CODEX_DISPATCH="$work/trip.sh" \
    bash scripts/cr/critic-first-pass.sh --model vendor/some-model --slug evrow >/dev/null 2>&1 || rc=$?
echo "   exit $rc"
[ "$rc" = 2 ] || fail "a run with no provider did not exit 2 (got $rc)"
[ ! -e "$trip" ] || fail "a run with no provider ran a launcher"

echo "3. panel --check over rows with no launcher"
printf '%s' '{"panel":[{"slug":"evopen","model":"vendor/open","provider":"openrouter","route_provider":"openrouter","tier":"free","effort":"medium"}]}' > "$work/reg.json"
out="$(CRITICS_JSON="$work/reg.json" CRITIC_INVOKE="$work/trip.sh" CRITIC_CODEX_DISPATCH="$work/trip.sh" bash scripts/cr/critic-panel.sh --check </dev/null 2>&1)"
printf '%s\n' "$out" | grep '^row ' | sed 's/^/   /'
case "$out" in *"row evopen: dead (no launcher"*) ;; *) fail "--check did not report the row that has no launcher as dead" ;; esac
[ ! -e "$trip" ] || fail "--check ran a launcher for a row that has none"

echo "EVIDENCE-CLAIM holds"
