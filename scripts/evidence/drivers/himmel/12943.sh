#!/usr/bin/env bash
# evidence: himmelctl no longer offers Hermes: with an old saved profile, status, ensure and config set of the retired names exit 0 printing nothing, and status and --with-hermes name no Hermes and run none; the review launchers still skip an unknown provider; and himmel's own hermes scripts are gone and the hook line in a user's hermes profile still runs both of its hooks
# verify: fix
# mutate: scripts/himmelctl/bin.js::args.items = args.items.filter((id) => RETIRED_ITEM_IDS.indexOf(id) === -1);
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

echo "4. himmelctl with an old saved profile in a scratch home"
root="$PWD"
h="$work/home"
bin="$work/bin"
old="$h/.hermes/hermes-agent"
mkdir -p "$old/.git" "$old/.hermes/bin" "$h/cache" "$bin" "$work/target"
printf '[remote "origin"]\n\turl = https://github.com/NousResearch/hermes-agent.git\n' > "$old/.git/config"
cp "$work/trip.sh" "$old/.hermes/bin/hermes"
cp "$work/trip.sh" "$bin/hermes"
git -C "$work/target" init -q || fail "no scratch target repository"
printf '%s' '{"role":"adopter","tier":"standard","scope":"user","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":["hermes"],"lanesMeaningful":true,"alwaysOn":false}' > "$h/cache/install-profile.json"
ctl() {
    (cd "$work/target" && env -u HERMES_PY -u HERMES_BIN -u LANES_REGISTRY HOME="$h" USERPROFILE="$h" HERMES_HOME="$h/.hermes" \
        HIMMELCTL_CACHE_DIR="$h/cache" HIMMELCTL_BIN_DIR="$h/ctl-bin" HIMMEL_POLICY_FOLLOWS_HOME=1 \
        HIMMELCTL_INTERACTIVE=0 PATH="$bin:$PATH" node "$root/scripts/himmelctl/bin.js" "$@" </dev/null 2>&1)
}
quiet() {
    rc=0
    out="$(ctl "$@")" || rc=$?
    echo "   $* -> exit $rc"
    [ "$rc" = 0 ] || { printf '%s\n' "$out"; fail "'$*' did not exit 0"; }
    [ -z "$out" ] || { printf '%s\n' "$out"; fail "'$*' printed something"; }
}
quiet status --items hermes-lanes
quiet ensure --items hermes-checkout,hermes-lanes --yes
quiet config set lanes.hermes-oneshot on
rc=0
out="$(ctl status --json --items hermes-checkout)" || rc=$?
echo "   status --json --items hermes-checkout -> exit $rc"
[ "$rc" = 0 ] || { printf '%s\n' "$out"; fail "a JSON status of a retired item did not exit 0"; }
printf '%s' "$out" | node -e 'process.exit(JSON.parse(require("fs").readFileSync(0,"utf8")).items.length === 0 ? 0 : 1)' \
    || { printf '%s\n' "$out"; fail "a JSON status of a retired item is not JSON with an empty item list"; }
unnamed() {
    rc=0
    out="$(ctl "$@")" || rc=$?
    echo "   $* -> exit $rc"
    if printf '%s\n' "${out//hermes-artifact-design/}" | grep -i hermes; then fail "'$*' names the old tool"; fi
    [ ! -e "$trip" ] || fail "'$*' ran the old tool"
}
unnamed status
unnamed install --dry-run --scope user --with-hermes
[ "$rc" = 0 ] || { printf '%s\n' "$out"; fail "--with-hermes did not exit 0"; }

echo "5. the removed scripts and a user's own copy"
left="$([ ! -d scripts/hermes ] || find scripts/hermes -type f ! -name '*.pyc')" || fail "scripts/hermes cannot be read"
[ -z "$left" ] || { printf '%s\n' "$left"; fail "scripts/hermes still has files"; }
out="$(bash scripts/hooks/test-user-config-hook-runs.sh 2>&1)" || { printf '%s\n' "$out"; fail "the hook line in a user's profile no longer works"; }
printf '%s\n' "$out" | sed 's/^/   /'
advice="$(. scripts/lib/coderabbit-trigger-ledger.sh >/dev/null 2>&1; printf '%s' "${CR_TRIGGER_FOREIGN_ADVISORY:-}")"
echo "   $advice"
case "$advice" in *hermes*) fail "the advice for a foreign repository names the old tool" ;; *"codex critic"*) ;; *) fail "the advice for a foreign repository is lost" ;; esac

echo "EVIDENCE-CLAIM holds"
