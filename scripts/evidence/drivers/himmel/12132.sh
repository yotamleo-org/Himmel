#!/usr/bin/env bash
# evidence: on a guard-change head with pair_scope set, the reviewer gate holds and the marker clear refuses with one reviewer family, and both pass with two non-author families.
# not-shown: the critic panel that writes the ledger rows (the rows here are written by the driver), a live pull request (gh is a stand-in, the sandbox has no network), the policy loader (a stand-in in the fixture sets the review-family cutover date), CodeRabbit, the degraded and refused scopes, and the two full gate suites
set -u

root="$PWD"
[ -f "$root/scripts/lib/pair-scope.sh" ] || { echo "setup: pair-scope.sh is absent"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node is absent"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-12132.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
unset HIMMEL_REPO CRITICS_JSON CRITICS_BASE_JSON CRITICS_LOCAL_JSON HIMMELCTL_CACHE_DIR BASH_ENV
unset CR_LEDGER CR_MERGE_GATE_OK CR_PROFILE CR_IMPL_FAMILY_SINCE CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK ARMAUTOMERGE
export HOME="$w/home" HIMMEL_POLICY_FOLLOWS_HOME=1 GH_READ_ENV_ROOT="$w/home" GH_READ_QUIET=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
mkdir -p "$HOME/.config/himmel" "$w/bin"
printf '%064d\n' 1 > "$HOME/.config/himmel/go-hmac.key"

cat > "$w/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$*" in
    *--head*) exit 0 ;;
    "pr view"*) printf '{"headRefName":"feat/x","author":{"login":"t"}}\n' ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$w/bin/gh"
export PATH="$w/bin:$PATH"

r="$w/repo"
mkdir -p "$r/scripts/hooks" "$r/scripts/ci"
for d in cr lib guardrails lint; do
    cp -R "$root/scripts/$d" "$r/scripts/" || { echo "setup: cannot copy scripts/$d"; exit 2; }
done
printf '\nload_policy() { export CR_IMPL_FAMILY_SINCE=2020-01-01; }\n' >> "$r/scripts/lib/load-dotenv.sh"
cp "$root/scripts/ci/ci-trust-paths.txt" "$r/scripts/ci/" || { echo "setup: no trust path list"; exit 2; }
printf '%s\n' '{"pair_scope":"blast","panel":[{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","route_provider":"openai-codex","mode":"hard","required":true}],"standby":[{"slug":"gemini-api","model":"gemini-4-neon","provider":"gemini-api","route_provider":"gemini-api","max_budget_usd":1,"origin_nwo":"o/r","standby_reserve_usd":25,"roles":["standby","pair"]}]}' > "$r/scripts/cr/critics.json"
printf 'guard_one() { return 0; }\n' > "$r/scripts/hooks/guard.sh"
git init -q -b main "$r" || { echo "setup: no fixture repository"; exit 2; }
cd "$r" || exit 2
{ git add -A && git commit -q -m base; } || { echo "setup: no base commit"; exit 2; }
git init -q --bare .git/test-origin.git || { echo "setup: no push endpoint"; exit 2; }
{ git remote add origin https://github.com/o/r.git && git remote set-url --push origin .git/test-origin.git; } || { echo "setup: no remote"; exit 2; }
{ git update-ref refs/remotes/origin/main HEAD && git push -q origin main; } || { echo "setup: cannot push main"; exit 2; }
base="$(git rev-parse HEAD)"
git checkout -q -b feat/x || { echo "setup: no branch"; exit 2; }
printf 'guard_two() { return 1; }\n' >> scripts/hooks/guard.sh
{ git commit -q -a -m guard && git push -q origin feat/x; } || { echo "setup: no guard commit"; exit 2; }
head="$(git rev-parse HEAD)"
ledger="$r/.git/cr-critic-scores.jsonl"

cat > "$w/rows.js" <<'EOF'
const fs = require("fs");
const [ctxFile, ledger, variant, head, base] = process.argv.slice(2);
const ctx = JSON.parse(fs.readFileSync(ctxFile, "utf8"));
const MODEL = { codex: ["gpt-6.2-sol", "openai"], "gemini-api": ["gemini-4-neon", "google"] };
const rows = [];
const row = (o) => rows.push(Object.assign({ branch: "feat/x", head, run: "r1" }, o));
const ok = (s) => {
    const dispatch = ctx.base_rows.find((x) => x.slug === s).dispatch.sha256;
    row({ kind: "attempt", model: s, attempt: 1, dispatch, responding_model: MODEL[s][0], status: "ok" });
    row({ kind: "avail", model: s, status: "ok", responding_model: MODEL[s][0] });
};
const member = (s) => ({ slug: s, responding_model: MODEL[s][0], family: MODEL[s][1] });
ok("codex");
if (variant === "pair") {
    ok("gemini-api");
    row({ kind: "pair", base, authors: ctx.authors, slot_sha256: ctx.slot_sha256, candidates: [], result: "met", first: member("codex"), second: member("gemini-api") });
}
fs.appendFileSync(ledger, rows.map((o) => JSON.stringify(o)).join("\n") + "\n");
EOF

append() {
    bash "$r/scripts/cr/ledger-append.sh" "$@" --branch feat/x >"$w/append.out" 2>&1 || {
        cat "$w/append.out" # read-sink-ok: the ledger append's own error on the fixture
        echo "setup: ledger append failed"
        exit 2
    }
}
reviews() {
    : > "$ledger"
    append lineage --kind-of model --family anthropic --model claude-opus-5-5 --source t3:evidence --actor launcher
    append preflight --head "$head" --duration-secs 1
    append blast --head "$head" --duration-secs 1
    # shellcheck source=/dev/null
    (. scripts/lib/critics-config.sh && critics_config_resolve scripts/cr) > "$w/slot.json" 2>/dev/null || { echo "setup: no critic slot"; exit 2; }
    node scripts/cr/critic-pair.cjs context --root "$r" --branch feat/x --head "$head" --slot-json "$w/slot.json" \
        --families anthropic --origin https://github.com/o/r.git --anchor "$r" > "$w/ctx.json" || { echo "setup: no pair context"; exit 2; }
    node "$w/rows.js" "$w/ctx.json" "$ledger" "$1" "$head" "$base" || { echo "setup: no ledger rows"; exit 2; }
}
gate() {
    # shellcheck source=/dev/null
    out="$( (. scripts/lib/review-merge-gate.sh && cr_reviewer_gate 42 "$head" o/r) 2>"$w/gate.err")"
    rc=$?
    printf '%s\n' "$out" | sed 's/^/   /'
    echo "   gate exit: $rc"
}
clear_marker() {
    mkdir -p .git/cr-pending/feat
    printf '2026-01-01T00:00:00+00:00 | %s | full | origin | refs/heads/feat/x | .git/test-origin.git | %s\n' "$head" "$base" > .git/cr-pending/feat/x
    out="$(bash "$r/scripts/cr/clear-review-marker.sh" 2>&1)"
    rc=$?
    printf '%s\n' "$out" | grep -E 'pair|CLEARED|marker cleared|refusing' | sed 's/^/   /'
    echo "   clear exit: $rc"
}
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }

bad=""
echo "fixture: a change to scripts/hooks/guard.sh, author family anthropic, pair_scope blast"
echo "== 1. one reviewer family at head (openai)"
reviews single
gate
has "$out" "HOLD: k=2 pair not met" || bad="$bad one-family-gate-does-not-hold"
[ "$rc" -eq 1 ] || bad="$bad one-family-gate-exit-$rc"
clear_marker
has "$out" "reason=pair-missing" || bad="$bad one-family-marker-not-refused"
[ "$rc" -eq 14 ] || bad="$bad one-family-clear-exit-$rc"

echo "== 2. two reviewers from two non-author families (openai, google)"
reviews pair
gate
has "$out" "NOTE: k=2 met (google,openai)" || bad="$bad pair-not-noted"
[ "$rc" -eq 0 ] || bad="$bad pair-gate-exit-$rc"
clear_marker
has "$out" "marker cleared for feat/x" || bad="$bad pair-marker-not-cleared"
[ "$rc" -eq 0 ] || bad="$bad pair-clear-exit-$rc"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
