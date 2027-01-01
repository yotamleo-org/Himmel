#!/usr/bin/env bash
# evidence: in review-family mode the review panel starts no reviewer and ends with exit 9 when the base registry of reviewers cannot be read, and picks its reviewer as before when it can.
# not-shown: a real reviewer (https://github.com/yotamleo-org/Himmel; a stand-in records the call), a head that needs two reviewers, and the live registry
# verify: fix
# mutate: scripts/cr/critic-panel.sh::fs.writeSync(1, String(err.message)); process.exit(3);
set -u
root="$PWD"
. scripts/lib/prim.sh
w="$(tmpdir)" || exit 2
trap 'rm -rf "$w"' EXIT
for v in $(git rev-parse --local-env-vars); do unset "$v"; done
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset HIMMEL_REPO CRITICS_JSON CRITICS_BASE_JSON CRITICS_LOCAL_JSON HIMMELCTL_CACHE_DIR BASH_ENV CR_LEDGER CR_PROFILE
export HOME="$w/home" HIMMEL_POLICY_FOLLOWS_HOME=1 TMPDIR="$w/tmp"
mkdir -p "$HOME/.config/himmel" "$TMPDIR" "$w/tree/scripts" "$w/anchor/scripts" "$w/repo"
printf '%064d\n' 1 > "$HOME/.config/himmel/go-hmac.key"
for to in tree anchor; do
    cp -R "$root/scripts/cr" "$root/scripts/lib" "$root/scripts/guardrails" "$w/$to/scripts/" || { echo "setup: the scripts were not copied"; exit 2; }
    mkdir -p "$w/$to/scripts/handover" || { echo "setup: the shared folder was not copied"; exit 2; }; find "$root/scripts/handover" -maxdepth 1 -type f ! -name 'test-*' -exec cp {} "$w/$to/scripts/handover/" \;
done
printf '\nload_policy() { export CR_IMPL_FAMILY_SINCE=2020-01-01; }\n' >> "$w/tree/scripts/lib/load-dotenv.sh"
printf '{"panel":[{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","route_provider":"openai-codex","tier":"paid","effort":"high","mode":"hard","required":true}],"standby":[]}\n' > "$w/registry.json"
cat > "$w/reviewer.sh" <<'EOF'
#!/usr/bin/env bash
echo started >> "$CALLS"
printf '# codex First-Pass Review\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n'
EOF
r="$w/repo"
git -C "$r" init -q -b main && git -C "$r" remote add origin https://example.com/a/b.git
git -C "$r" config user.name fixture && git -C "$r" config user.email fixture
echo one > "$r/a.md" && git -C "$r" add a.md && git -C "$r" commit -q -m one
{ git -C "$r" update-ref refs/remotes/origin/main HEAD && git -C "$r" checkout -q -b feat/x; } || { echo "setup: no fixture branch"; exit 2; }
echo two > "$r/a.md"
git -C "$r" commit -q -a -m two || { echo "setup: no fixture repository"; exit 2; }
ledger="$r/.git/cr-critic-scores.jsonl"
(cd "$r" && CR_LEDGER="$ledger" bash "$w/tree/scripts/cr/ledger-append.sh" lineage --branch feat/x --kind-of model --family anthropic --model claude-opus-5-5 --source t3:fixture --actor launcher) >/dev/null 2>&1 || { echo "setup: no author entry"; exit 2; }
panel() {
    : > "$w/calls"
    git -C "$r" diff HEAD~1 HEAD > "$w/diff" || { echo "setup: no fixture diff"; exit 2; }
    (cd "$r" && CALLS="$w/calls" HIMMEL_REPO="$w/anchor" CRITIC_PANEL_TIERS=paid CR_TRIVIALITY_OVERRIDE=full \
        CRITIC_FIRST_PASS="$w/reviewer.sh" CRITICS_BASE_JSON="$w/registry.json" CRITICS_LOCAL_JSON="$w/none.json" \
        bash "$w/tree/scripts/cr/critic-panel.sh" < "$w/diff") > "$w/out" 2> "$w/err"
    rc=$?
    calls="$(grep -c started "$w/calls")"
    echo "$1: exit $rc, reviewers started: $calls"
}
panel "readable registry"
[ "$rc/$calls" = 0/1 ] || { sed "s|$w|<scratch>|g" "$w/err"; echo "EVIDENCE-CLAIM fails: the panel does not work with a readable registry"; exit 1; }
printf 'critics_config_resolve() { return 1; }\n' >> "$w/anchor/scripts/lib/critics-config.sh"
panel "unreadable registry"
grep 'reason=' "$w/err" | sed "s|$w|<scratch>|g"
if [ "$rc/$calls" != 9/0 ] || ! grep -q 'reason=registry-unreadable' "$w/err"; then
    echo "EVIDENCE-CLAIM fails: the panel went on without the registry"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
