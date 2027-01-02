#!/usr/bin/env bash
# verify: feature
# evidence: with the two-family rule on, a guard change reviewed by two families still clears both gates after main is merged in cleanly, and is held again once a real edit follows the merge.
# mutate: scripts/lib/review-merge-gate.sh::_crg_pair "$head" "$(
set -u
# not-shown: the critic panel that writes the ledger rows (recorded through ledger-append.sh), a live pull request (gh is a stand-in), the policy loader (a stand-in in the fixture sets the review-family cutover date), CodeRabbit, the judge's GO path, which the suite shows (driver contract: https://github.com/yotamleo-org/Himmel)

root="$PWD"
[ -f "$root/scripts/lib/pair-scope.sh" ] || { echo "setup: pair-scope.sh is absent"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node is absent"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-13509.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
unset HIMMEL_REPO CRITICS_JSON CRITICS_BASE_JSON CRITICS_LOCAL_JSON HIMMELCTL_CACHE_DIR BASH_ENV
unset CR_LEDGER CR_MERGE_GATE_OK CR_PROFILE CR_IMPL_FAMILY_SINCE CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK ARMAUTOMERGE
export HOME="$w/home" HIMMEL_POLICY_FOLLOWS_HOME=1 GH_READ_ENV_ROOT="$w/home" GH_READ_QUIET=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z"
mkdir -p "$HOME/.config/himmel" "$w/bin"
printf '%064d\n' 1 > "$HOME/.config/himmel/go-hmac.key"

cat > "$w/bin/gh" <<'EOF' || exit 2
#!/usr/bin/env bash
case "$*" in
    *--head*) exit 0 ;;
    "pr view"*) printf '{"headRefName":"feat/x","author":{"login":"t"},"baseRefOid":"%s"}\n' "$(git rev-parse origin/main)" ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$w/bin/gh" || exit 2
export PATH="$w/bin:$PATH"
[ "$(command -v gh)" = "$w/bin/gh" ] || { echo "setup: gh stub unavailable"; exit 2; }

reg() { jq -er --arg s "$1" --arg f "$2" '[(.standby + .panel)[] | select(.slug == $s) | .[$f] | select(type == "string" and . != "")] | if length == 1 then .[0] else error("not exactly one") end' "$root/scripts/handover/critics.json" 2>/dev/null; }
nwo="$(reg gemini-api origin_nwo)" || { echo "setup: no single gemini-api repository in the registry"; exit 2; }
codex_model="$(reg codex model)" || { echo "setup: no single codex model in the registry"; exit 2; }
gemini_model="$(reg gemini-api model)" || { echo "setup: no single gemini-api model in the registry"; exit 2; }
origin_url="https://github.com/$nwo.git"
r="$w/repo"
mkdir -p "$r/scripts/hooks" "$r/scripts/ci" "$r/scripts/handover"
cp "$root"/scripts/handover/{blast-scope.cjs,critic-pair.cjs,critics.json} "$r/scripts/handover/" || { echo "setup: cannot copy the pair scripts and the reviewer list"; exit 2; }
for d in cr lib guardrails lint models; do
    cp -R "$root/scripts/$d" "$r/scripts/" || { echo "setup: cannot copy scripts/$d"; exit 2; }
done
mkdir -p "$r/scripts/handover" || { echo "setup: no shared folder"; exit 2; }
cp "$root/scripts/handover/single-family.sh" "$r/scripts/handover/" || { echo "setup: no single family program"; exit 2; }
printf '\nload_policy() { export CR_IMPL_FAMILY_SINCE=2020-01-01 CR_REQUIRE_CROSS_MODEL=1; }\n' >> "$r/scripts/lib/load-dotenv.sh"
cp "$root/scripts/ci/ci-trust-paths.txt" "$r/scripts/ci/" || { echo "setup: no trust path list"; exit 2; }
printf 'guard_one() { return 0; }\n' > "$r/scripts/hooks/guard.sh"
git init -q -b main "$r" || { echo "setup: no fixture repository"; exit 2; }
cd "$r" || exit 2
{ git add -A && git commit -q -m base; } || { echo "setup: no base commit"; exit 2; }
git init -q --bare .git/test-origin.git || { echo "setup: no push endpoint"; exit 2; }
{ git remote add origin "$origin_url" && git remote set-url --push origin .git/test-origin.git; } || { echo "setup: no remote"; exit 2; }
{ git update-ref refs/remotes/origin/main HEAD && git push -q origin main; } || { echo "setup: cannot push main"; exit 2; }
base="$(git rev-parse HEAD)"
git checkout -q -b feat/x || { echo "setup: no branch"; exit 2; }
printf 'guard_two() { return 1; }\n' >> scripts/hooks/guard.sh
{ git commit -q -a -m guard && git push -q origin feat/x; } || { echo "setup: no guard commit"; exit 2; }
head="$(git rev-parse HEAD)"
ledger="$r/.git/cr-critic-scores.jsonl"
run="$(printf '%032d' 1)"
zero="$(printf '%064d' 0)"

append() {
    bash "$r/scripts/cr/ledger-append.sh" "$@" --branch feat/x >"$w/append.out" 2>&1 || {
        cat "$w/append.out" # read-sink-ok: the ledger append's own error on the fixture
        echo "setup: ledger append failed"
        exit 2
    }
}
dispatch_of() {
    jq -r --arg s "$1" '.base_rows[] | select(.slug == $s) | .dispatch.sha256' "$w/ctx.json"
}
accepted() {
    append attempt --head "$head" --model "$1" --status ok --attempt 1 --run "$run" --dispatch "$(dispatch_of "$1")" --responding-model "$2"
    append avail --head "$head" --model "$1" --status ok --responding-model "$2"
}
reviews() {
    : > "$ledger"
    append lineage --kind-of model --family anthropic --model claude-opus-5-5 --source t3:evidence --actor launcher
    append preflight --head "$head" --duration-secs 1
    append blast --head "$head" --duration-secs 1
    # shellcheck source=/dev/null
    (. scripts/lib/critics-config.sh && critics_config_resolve scripts/cr) > "$w/slot.json" 2>/dev/null || { echo "setup: no critic slot"; exit 2; }
    node scripts/handover/critic-pair.cjs context --root "$r" --branch feat/x --head "$head" --slot-json "$w/slot.json" \
        --families anthropic --origin "$origin_url" --anchor "$r" > "$w/ctx.json" || { echo "setup: no pair context"; exit 2; }
    accepted codex "$codex_model"
    [ "$1" = pair ] || return 0
    accepted gemini-api "$gemini_model"
    append pair --head "$head" --run "$run" --scope blast --result met --base "$base" --hit scripts/hooks/guard.sh \
        --diff-sha256 "$zero" --context-sha256 "$zero" --slot-sha256 "$(jq -r .slot_sha256 "$w/ctx.json")" \
        --authors anthropic --candidates '[]' --verify '{}' --paid-calls '{}' \
        --first '{"slug":"codex","responding_model":"'"$codex_model"'","family":"openai"}' \
        --second '{"slug":"gemini-api","responding_model":"'"$gemini_model"'","family":"google"}'
}
gate() {
    # shellcheck source=/dev/null
    out="$( (. scripts/lib/review-merge-gate.sh && cr_reviewer_gate 42 "$head" o/r) 2>"$w/gate.err")"
    rc=$?
    printf '%s\n' "$out" | sed -E 's/[0-9a-f]{32,}/<sha>/g; s/^/   /'
    echo "   gate exit: $rc"
}
masked() { sed -E 's/[0-9a-f]{32,}/<sha>/g; s/\([0-9a-f]{8}\)/(<sha8>)/g; s/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]+Z/<time>/g; s/^/   /'; }
clear_marker() {
    mkdir -p .git/cr-pending/feat
    printf '2026-01-01T00:00:00+00:00 | %s | full | origin | refs/heads/feat/x | .git/test-origin.git | %s\n' "$head" "$base" > .git/cr-pending/feat/x
    out="$(bash "$r/scripts/cr/clear-review-marker.sh" 2>&1)"
    rc=$?
    printf '%s\n' "$out" | grep -E 'pair|CLEARED|marker cleared|refusing' | masked
    echo "   clear exit: $rc"
}
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }

bad=""
echo "fixture: a change to scripts/hooks/guard.sh, author family anthropic, the shipped critics.json"
echo "== 1. two reviewers from two families at the reviewed head"
reviews pair
mkdir -p .git/cr-review-rounds/feat
printf '%s\n' "$head" > .git/cr-review-rounds/feat/x.head
gate
has "$out" "NOTE: k=2 met (google,openai)" || bad="$bad pair-not-noted"
[ "$rc" -eq 0 ] || bad="$bad reviewed-gate-exit-$rc"

echo "== 2. main moves and is merged in without a hand edit"
{ git checkout -q main && printf 'moved\n' > moved.txt && git add moved.txt && git commit -q -m moved \
    && git push -q origin main && git update-ref refs/remotes/origin/main HEAD && git checkout -q feat/x \
    && git merge -q --no-ff --no-edit main && git push -q origin feat/x; } || { echo "setup: no merge"; exit 2; }
head="$(git rev-parse HEAD)"
base="$(git rev-parse origin/main)"
gate
has "$out" "NOTE: k=2 met (google,openai)" || bad="$bad merged-pair-not-kept"
[ "$rc" -eq 0 ] || bad="$bad merged-gate-exit-$rc"
clear_marker
has "$out" "marker cleared for feat/x" || bad="$bad merged-marker-not-cleared"
[ "$rc" -eq 0 ] || bad="$bad merged-clear-exit-$rc"

echo "== 3. control: a real edit after the merge"
printf 'guard_three() { return 1; }\n' >> scripts/hooks/guard.sh
{ git commit -q -a -m edit && git push -q origin feat/x; } || { echo "setup: no edit"; exit 2; }
head="$(git rev-parse HEAD)"
gate
has "$out" "HOLD: k=2 pair not met" || bad="$bad edit-carried-old-pair"
[ "$rc" -eq 1 ] || bad="$bad unreviewed-edit-gate-exit-$rc"
accepted codex "$codex_model"
gate
has "$out" "HOLD: k=2 pair not met" || bad="$bad edit-gate-does-not-hold"
[ "$rc" -eq 1 ] || bad="$bad edit-gate-exit-$rc"
clear_marker
has "$out" "reason=pair-missing" || bad="$bad edit-marker-not-refused"
[ "$rc" -eq 14 ] || bad="$bad edit-clear-exit-$rc"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
