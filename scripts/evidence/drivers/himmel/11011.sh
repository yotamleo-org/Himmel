#!/usr/bin/env bash
# evidence: an apply takes the compaction sizes himmel wrote out of T3 Claude instances, keeps a number set by hand and adds none, and the Codex argument filter sets no window without a tier.
# verify: fix
# mutate: scripts/t3/provider-instances.sh::and (.value | IN("400000", "200000", "180000"))) | not))
# not-shown: a live thread or worker summarising at the provider's own point
# not-shown: the terminal launchers and the Codex dispatcher (their suites cover them)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
[ -f "$tree/scripts/t3/provider-instances.sh" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-11011.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
export HIMMEL_TMP_ROOT="$w/disk"
mkdir -p "$HOME" || fail "fixture folders"

r="$w/repo"
mkdir -p "$r/scripts/himmelctl" || fail "fixture checkout"
for d in lib lanes t3 codex guardrails antigravity himmelctl/lib; do
    cp -R "$tree/scripts/$d" "$r/scripts/$d" || fail "fixture checkout: scripts/$d"
done
cp "$tree/scripts/chokepoints.json" "$r/scripts/chokepoints.json" || fail "fixture checkout: chokepoints.json"
cat > "$r/scripts/lanes/profile-settings.sh" <<'RES'
#!/usr/bin/env bash
[ "${2:-}" = --mcp-config ] && exit 0
echo "/stable/h1/$1.json"
RES
chmod +x "$r/scripts/lanes/profile-settings.sh" || fail "fixture resolver"
git -C "$r" init -q || fail "fixture checkout: git init"

jq -n 'def inst($v): {driver: "claudeAgent", enabled: true, environment: [{name: "CLAUDE_CODE_AUTO_COMPACT_WINDOW", value: $v}]};
    {providerInstances: {"claudeAgent_chief": inst("400000"), "claudeAgent_worker-impl": inst("200000"), "claudeAgent_worker-docs": inst("300000"), "claudeAgent_worker-eval": {driver: "claudeAgent", enabled: true}}}' \
    > "$w/s.json" || fail "fixture settings"
env -i PATH="$PATH" HOME="$HOME" TMPDIR="$TMPDIR" HIMMEL_TMP_ROOT="$HIMMEL_TMP_ROOT" T3_PI_PROFILES=chief,worker-impl,worker-docs \
    bash "$r/scripts/t3/provider-instances.sh" --apply --settings-file "$w/s.json" > "$w/out" 2>&1 \
    || { cat "$w/out"; fail "provider-instances.sh --apply refused"; }

win() { jq -r --arg id "claudeAgent_$1" 'if .providerInstances[$id] == null then "gone" else [.providerInstances[$id].environment // [] | .[] | select(.name == "CLAUDE_CODE_AUTO_COMPACT_WINDOW") | .value] | if length == 0 then "none" else join(",") end end' "$w/s.json"; }
got="$(win chief) $(win worker-impl) $(win worker-docs) $(win worker-eval)"
echo "chief, worker, set by hand, new: $got"
[ "$got" = "none none 300000 none" ] || fail "not the wanted sizes"

codex="$(bash -c '. "$1" || exit 2; codex_filter_passthrough_args do-it >/dev/null || exit 2; echo "window=[$CAF_CONTEXT_WINDOW]"' _ "$tree/scripts/codex/codex-arg-filter.sh")" || fail "the Codex argument filter did not load or refused"
echo "Codex without a tier: $codex"
[ "$codex" = "window=[]" ] || fail "Codex still gets a window of himmel's"
echo "EVIDENCE-CLAIM holds"
