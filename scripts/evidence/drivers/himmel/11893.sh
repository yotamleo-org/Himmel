#!/usr/bin/env bash
# evidence: with no open PR a defer to the ticket that the branch name holds exits 6 and writes no ledger row, also behind another word and number and with a leading zero, while a defer to another ticket is written
# verify: fix
# mutate: scripts/cr/review-round.sh::    own_keys="$own_keys"
set -u
export HIMMEL_SECRETS_KEYRING=off
# not-shown: the key from the PR title, the review marker and CR_DEFER_TO, which test-review-round.sh runs, the real ledger, and macOS; gh is a stub that answers no open PR (https://cli.github.com/manual/gh_pr_list)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$PWD"
src="$repo/scripts/cr/review-round.sh"
[ -f "$src" ] || fail "review-round.sh is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-11893.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/hm" "$w/handover" "$w/bin" "$w/fx" || fail "no scratch tree"

export HOME="$w/hm" HANDOVER_DIR="$w/handover" USER_SLUG=tuser
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_NAMESPACE CR_DEFER_TO CR_LEDGER HIMMEL_REPO
export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z"
at=@
export GIT_AUTHOR_NAME=fixture GIT_COMMITTER_NAME=fixture GIT_AUTHOR_EMAIL="fixture${at}fixture.invalid" GIT_COMMITTER_EMAIL="fixture${at}fixture.invalid"

fx="$w/fx"
br=fix/pr-7570-acme-7001
(
    cd "$fx" \
        && git -c init.defaultBranch=main init -q \
        && git config commit.gpgsign false \
        && git remote add origin https://example.test/org/himmel.git \
        && printf 'base\n' > app.sh \
        && git add app.sh \
        && git commit -qm "chore: base" \
        && git checkout -q -b "$br"
) || fail "no fixture repository"
cp -R "$repo/scripts" "$fx/scripts" || fail "no harness copy in the fixture"
B="$(git -C "$fx" rev-parse HEAD)"

cat > "$w/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "pr list" ] || exit 1
exit 0
EOF
chmod +x "$w/bin/gh"
export PATH="$w/bin:$PATH" GH_CMD="$w/bin/gh" GH="$w/bin/gh"

ledger="$fx/.git/cr-critic-scores.jsonl"
defer() {
    printf '{"kind":"finding","ts":"2026-01-01T00:00:00Z","branch":"%s","head":"%s","model":"stub","finding_id":"s1","severity":"sug","file":"app.sh","line":"1","verdict":"","artifact":"diff","perspective":"off"}\n' "$br" "$B" > "$ledger"
    mkdir -p "$fx/.git/cr-review-rounds/fix"
    printf '4\n' > "$fx/.git/cr-review-rounds/$br.round"
    (cd "$fx" && env -u HIMMEL_ROOT TRACKER=local \
        bash "$fx/scripts/cr/review-round.sh" defer --branch "$br" --head "$B" --defer-to "$1" > "$w/defer.out" 2>&1)
}
bad=""
for key in ACME-7001 ACME-07001; do
    defer "$key"; rc=$?
    rows="$(grep -c "\"deferred_to\":\"$key\"" "$ledger")"
    echo "== $key on $br, no open PR: refused $([ "$rc" -eq 6 ] && echo yes || echo no), rows naming it $rows"
    [ "$rc" -eq 6 ] && [ "$rows" -eq 0 ] || bad="$bad own-key-accepted"
done
defer ACME-9001
rows="$(grep -c '"deferred_to":"ACME-9001"' "$ledger")"
echo "== another ticket: rows naming it $rows"
[ "$rows" -eq 1 ] || bad="$bad other-key-not-written"
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
